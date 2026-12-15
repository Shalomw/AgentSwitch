/** Where this Mac pushes to (docs/push-v0.md §2.7): what each paired iPhone told it (`POST /push/register`) — the key
 *  its pushes are sealed with, the relay its handles are for, the handles (notifications, starting a Live Activity,
 *  updating the one it has), how its card looks, which notifications it wants — and how the last push went. One row a
 *  device in `agentswitch.db`; the key and the handles sealed with the vault's key, or, without a vault, kept in memory
 *  only (the phone registers again when it next connects). */

import { mkdirSync } from "node:fs";
import { dirname } from "node:path";
import { DatabaseSync } from "node:sqlite";

/** How the phone draws its card: the classic look, and the avatar pictures it has drawn (LiveState `Avatar.p`). */
export type PushLook = { readonly classic?: boolean; readonly pictures?: readonly string[] };
/** Which notifications the phone wants (none said: each). */
export type PushAlerts = { readonly needsYou?: boolean; readonly mentions?: boolean };
export type HandleKind = "alert" | "start" | "activity";

/** What is sealed: what lets this Mac push to the phone. */
type Secret = {
  readonly key: { readonly id: string; readonly secret: Buffer } | null;
  readonly relay: string | null;
  readonly alert: string | null;
  readonly start: string | null;
  readonly activity: { readonly id: string; readonly handle: string } | null;
  /** The permit (a handle's `<phone>`) whose handle the relay did not take at all (400 `bad-handle`: most likely one
   *  from before the relay's keys changed, review #1615): the phone is to get a new one. Kept with the handles, in the
   *  same write (#1654); let go when the phone registers a handle of another permit (#1653), or another relay. */
  readonly refused: string | null;
};

export type PushTarget = Secret & {
  readonly deviceId: string;
  readonly look: PushLook;
  readonly alerts: PushAlerts;
  readonly updatedAt: number;
  readonly lastPushAt: number | null;
  readonly lastError: string | null;
  /** Its relay or key changed this many times (in memory): what was made for one is not for the next — not even when
   *  it comes back to the same relay and key (review #1643). New handles with the same relay and key are the same. */
  readonly generation: number;
  /** `refused`: the phone is to get a new permit before it makes handles again. */
  readonly newPermit: boolean;
};

/** What a phone sends: a field left out stays as it was; null clears it. Handles come with the relay they are for. */
export type PushRegistration = {
  readonly key?: { readonly id: string; readonly secret: Buffer } | null | undefined;
  readonly relay?: string | undefined;
  readonly alert?: string | null | undefined;
  readonly start?: string | null | undefined;
  readonly activity?: { readonly id: string; readonly handle: string } | null | undefined;
  readonly look?: PushLook | undefined;
  readonly alerts?: PushAlerts | undefined;
};

export type Sealer = { readonly seal: (text: string) => string; readonly open: (token: string) => string };

const SCHEMA = `
CREATE TABLE IF NOT EXISTS push_targets (
  device_id TEXT PRIMARY KEY, sealed TEXT, look TEXT NOT NULL DEFAULT '{}', alerts TEXT NOT NULL DEFAULT '{}',
  updated_at INTEGER NOT NULL, last_push_at INTEGER, last_error TEXT
);`;

const NONE: Secret = { key: null, relay: null, alert: null, start: null, activity: null, refused: null };

/** The permit a handle was made with: `h1.<phone>.<sealed>`. */
const permitOf = (handle: string): string => handle.split(".")[1] ?? "";

type Row = Record<string, unknown>;

/** How long a phone's word that its app is in front holds: it says so again every 30 s while it is (user #2235). */
export const FRONT_MS = 60_000;

export class PushTargets {
  private readonly db: DatabaseSync;
  private readonly listeners = new Set<() => void>();
  /** Until when each phone's app is in front, as it last said (in memory). */
  private readonly fronts = new Map<string, number>();
  /** Without a vault: the secrets, here only. */
  private readonly held = new Map<string, Secret>();
  private readonly generations = new Map<string, number>();
  private readonly sealer: Sealer | null;
  private readonly now: () => number;
  private readonly log: (line: string) => void;

  constructor(opts: { readonly dbPath: string; readonly sealer: Sealer | null; readonly now?: () => number; readonly log?: (line: string) => void }) {
    if (opts.dbPath !== ":memory:") mkdirSync(dirname(opts.dbPath), { recursive: true });
    this.db = new DatabaseSync(opts.dbPath);
    this.db.exec("PRAGMA busy_timeout = 5000");
    this.db.exec(SCHEMA);
    this.sealer = opts.sealer;
    this.now = opts.now ?? Date.now;
    this.log = opts.log ?? console.error;
  }

  /** The phone's app came to the front (`true`) or went behind: while it is in front the island shows nothing of it,
   *  so what this Mac pushes to its card alerts for nothing (user #2223: it vibrated and showed nothing). A word that it
   *  is holds `FRONT_MS`: one that it went behind may never come. */
  front(deviceId: string, front: boolean): void {
    if (front) this.fronts.set(deviceId, this.now() + FRONT_MS);
    else this.fronts.delete(deviceId);
  }

  inFront(deviceId: string): boolean {
    const until = this.fronts.get(deviceId);
    return until !== undefined && until > this.now();
  }

  register(deviceId: string, r: PushRegistration): PushTarget {
    const was = this.get(deviceId);
    const old = was ?? { ...NONE, look: {}, alerts: {} };
    // Handles for another relay than the ones kept are not for this one: those kept go.
    const sameRelay = r.relay === undefined || r.relay === old.relay;
    const keep = <T>(given: T | undefined, kept: T | null): T | null => given !== undefined ? given : sameRelay ? kept : null;
    // The permit refused stays refused until a handle of another comes; one made with it again is not kept — it would
    // be refused again, and what waits went with it (review #1672).
    const given = [r.alert, r.start, r.activity?.handle].filter((h): h is string => !!h);
    const refused = !sameRelay || given.some((h) => permitOf(h) !== old.refused) ? null : old.refused;
    const usable = (h: string | null | undefined): boolean => !!h && (refused === null || permitOf(h) !== refused);
    const alert = keep(r.alert, old.alert), start = keep(r.start, old.start), activity = keep(r.activity, old.activity);
    const secret: Secret = {
      key: r.key !== undefined ? r.key : old.key,
      relay: r.relay ?? old.relay,
      alert: usable(alert) ? alert : null,
      start: usable(start) ? start : null,
      activity: usable(activity?.handle) ? activity : null,
      refused,
    };
    const look = r.look ?? old.look;
    const alerts = r.alerts ?? old.alerts;
    const sameKey = secret.key === old.key || (!!secret.key && !!old.key && secret.key.id === old.key.id && secret.key.secret.equals(old.key.secret));
    this.keepSecret(deviceId, secret, (sealed) => this.db.prepare(`INSERT INTO push_targets (device_id, sealed, look, alerts, updated_at) VALUES (?, ?, ?, ?, ?)
      ON CONFLICT(device_id) DO UPDATE SET sealed = excluded.sealed, look = excluded.look, alerts = excluded.alerts, updated_at = excluded.updated_at`)
      .run(deviceId, sealed, JSON.stringify(look), JSON.stringify(alerts), this.now()));
    if (!was || secret.relay !== old.relay || !sameKey) this.moved(deviceId);
    this.changed();
    return this.get(deviceId)!;
  }

  get(deviceId: string): PushTarget | null {
    const r = this.db.prepare("SELECT * FROM push_targets WHERE device_id = ?").get(deviceId) as Row | undefined;
    return r ? this.target(r) : null;
  }

  all(): PushTarget[] {
    return (this.db.prepare("SELECT * FROM push_targets ORDER BY device_id").all() as Row[]).map((r) => this.target(r));
  }

  /** A handle the relay said is no more (the token gone, the handle expired or given up): not pushed with again — only
   *  when it is still the one kept, `sent`. One the phone has since replaced stays (review #1609: an answer to an older
   *  push came back after the phone registered anew, and took the new handle away). Whether it was dropped. `newPermit`:
   *  its permit is refused, and the other handles made with it go too (review #1672). */
  drop(deviceId: string, kind: HandleKind, sent: string, o: { readonly newPermit?: boolean } = {}): boolean {
    const t = this.get(deviceId);
    const kept = kind === "activity" ? t?.activity?.handle : t?.[kind];
    if (!t || kept !== sent) return false;
    const refused = o.newPermit ? permitOf(sent) : null;
    const off = (h: string | null | undefined): boolean => !!h && permitOf(h) === refused;
    const left: Secret = { ...pick(t), [kind]: null };
    const s: Secret = refused === null ? left : { ...left, refused, alert: off(left.alert) ? null : left.alert, start: off(left.start) ? null : left.start, activity: off(left.activity?.handle) ? null : left.activity };
    this.keepSecret(deviceId, s, (sealed) => this.db.prepare("UPDATE push_targets SET sealed = ? WHERE device_id = ?").run(sealed, deviceId));
    this.changed();
    return true;
  }

  /** This Mac's relay changed: the handles made for another are of no use with it. */
  relayIs(relay: string | null): void {
    let any = false;
    for (const t of this.all()) {
      if (t.relay === relay) continue;
      // A permit refused is the relay's: another relay's the phone gets anyway.
      if (t.alert || t.start || t.activity || t.refused) {
        this.keepSecret(t.deviceId, { ...pick(t), alert: null, start: null, activity: null, refused: null }, (sealed) => this.db.prepare("UPDATE push_targets SET sealed = ? WHERE device_id = ?").run(sealed, t.deviceId));
        any = true;
      }
      // With nothing to clear as well: what was made for it before is not for it when it comes back (review #1673).
      this.moved(t.deviceId);
    }
    if (any) this.changed();
  }

  /** How the last push to a device went: when it went, or why not. */
  noted(deviceId: string, outcome: { readonly at: number } | { readonly error: string }): void {
    if ("at" in outcome) this.db.prepare("UPDATE push_targets SET last_push_at = ?, last_error = NULL WHERE device_id = ?").run(outcome.at, deviceId);
    else this.db.prepare("UPDATE push_targets SET last_error = ? WHERE device_id = ?").run(outcome.error.slice(0, 200), deviceId);
  }

  /** The device was unpaired. */
  forget(deviceId: string): void {
    this.db.prepare("DELETE FROM push_targets WHERE device_id = ?").run(deviceId);
    this.held.delete(deviceId);
    this.fronts.delete(deviceId);
    this.changed();
  }

  /** Called after every change (the pusher looks again). */
  watch(listener: () => void): () => void {
    this.listeners.add(listener);
    return () => this.listeners.delete(listener);
  }

  /** Once; again, nothing. */
  close(): void { if (this.db.isOpen) this.db.close(); }

  /** `s` kept for the device: sealed into its row by `write`, or, without a vault, here — only once the row is written
   *  (review #1674: kept here first, a write that failed left it read as if written). */
  private keepSecret(deviceId: string, s: Secret, write: (sealed: string | null) => void): void {
    write(this.sealer ? this.sealer.seal(JSON.stringify({ ...s, key: s.key ? { id: s.key.id, secret: s.key.secret.toString("base64") } : null })) : null);
    if (!this.sealer) this.held.set(deviceId, s);
  }

  private secret(r: Row): Secret {
    const id = String(r.device_id);
    if (!this.sealer || r.sealed === null || r.sealed === undefined) return this.held.get(id) ?? NONE;
    try {
      const s = JSON.parse(this.sealer.open(String(r.sealed))) as Omit<Secret, "key" | "refused"> & { key: { id: string; secret: string } | null; refused?: string | null };
      return { ...s, key: s.key ? { id: s.key.id, secret: Buffer.from(s.key.secret, "base64") } : null, refused: s.refused ?? null };
    } catch (err) {
      // Sealed with a vault key no longer there: as if never told; the phone tells again when it next connects.
      this.log(`push: what device ${id} told could not be opened (${(err as Error).message})`);
      return NONE;
    }
  }

  private target(r: Row): PushTarget {
    const json = <T>(v: unknown): T => { try { return JSON.parse(String(v ?? "{}")) as T; } catch { return {} as T; } };
    const secret = this.secret(r);
    return {
      ...secret, deviceId: String(r.device_id), look: json<PushLook>(r.look), alerts: json<PushAlerts>(r.alerts), updatedAt: Number(r.updated_at),
      lastPushAt: r.last_push_at === null || r.last_push_at === undefined ? null : Number(r.last_push_at),
      lastError: r.last_error === null || r.last_error === undefined ? null : String(r.last_error),
      newPermit: secret.refused !== null,
      generation: this.generations.get(String(r.device_id)) ?? 0,
    };
  }

  private moved(deviceId: string): void { this.generations.set(deviceId, (this.generations.get(deviceId) ?? 0) + 1); }

  private changed(): void {
    for (const l of this.listeners) { try { l(); } catch { /* a listener's own trouble */ } }
  }
}

const pick = (t: PushTarget): Secret => ({ key: t.key, relay: t.relay, alert: t.alert, start: t.start, activity: t.activity, refused: t.refused });
