/** What this Mac pushes to the paired iPhones through the relay (docs/push-v0.md §2.8): their Live Activity's state as
 *  the phone would make it, and a notification for what waits for the user and for what a room says to the user —
 *  each sealed for that phone alone (seal.ts) and handed to the relay with the handle the phone made for it.
 *
 *  Looks every two seconds (what it looks at is in memory); nothing is pushed unless the user chose the relay
 *  (settings.ts), and what was there when it started, or while it was off, is not told again. */

import type { Message } from "../rooms/store.js";
import { plain } from "../util/plainText.js";
import { clip, liveState, readable, type LiveRow, type LiveSnapshot, type PushState } from "./liveState.js";
import { pinnedPost } from "./relayTls.js";
import { opaque, seal } from "./seal.js";
import type { PushSettings } from "./settings.js";
import type { HandleKind, PushTarget, PushTargets } from "./targets.js";

/** Apple takes 4 KB a push. */
export const PAYLOAD_MAX_BYTES = 4096;
/** The budgets a state is tried at, the phone's own first, until its push fits. */
const BUDGETS = [3_800, 3_000, 2_200, 1_500, 1_000, 600];
const LOOK_MS = 2_000;
/** A card's state unchanged is pushed again this often, its stale date moved on. */
export const REFRESH_MS = 8 * 60_000;
const STALE_S = 10 * 60;
/** A card started by a push is not started again this soon while the phone has not told of it (it registers its handle
 *  meanwhile); once it has, the next may be started as soon as there is something new for it (review #2011). */
const START_AGAIN_MS = 10 * 60_000;
const TITLE = 40, BODY = 180;
/** What was on a card since the last went, kept to this many (the latest): a phone that never tells of a card started. */
const SEEN_MAX = 500;
/** What a card started by a push shows once the phone tells of it: something, not the same as any state. */
const UNTOLD = "";
/** Notifications told at most this many at once a phone; more waiting are told as they come. */
const ALERTS_AT_ONCE = 5;
/** Notifications waiting to be told a phone, at most (while the relay is out of reach). */
const QUEUED = 20;
/** A notification not told this long after it came is let go (its handle waited for, the relay out of reach). */
const QUEUED_MS = 10 * 60_000;
const BACKOFF_MS = [2_000, 10_000, 60_000];
/** A room's message for the user, or a turn's end, on the island by itself this long (the phone's `LiveMessages.shown`),
 *  then the card as before. */
export const MESSAGE_MS = 6_000;
const SEND_MS = 10_000;

/** The relay's answer (its status, its JSON). */
export type RelayAnswer = { readonly status: number; readonly body: Record<string, unknown> | null; readonly retryAfterMs?: number };
/** `pin`: the relay's certificate must be this one (it has one of its own, relayTls.ts); null: the system's trust. */
export type RelaySend = (relay: string, request: object, pin: string | null) => Promise<RelayAnswer>;

/** The rooms as far as notifications go. */
export type PushRooms = {
  list(): readonly { readonly id: string; readonly name: string }[];
  messages(id: string, o: { readonly after?: number; readonly limit?: number }): readonly Message[];
  forYou(id: string, m: Message): boolean;
};

export type PusherOptions = {
  readonly settings: PushSettings;
  readonly targets: PushTargets;
  /** This node's own `GET /live` (no other node's: each pushes its own). */
  readonly snapshot: () => LiveSnapshot;
  readonly rooms?: PushRooms;
  /** This Mac as its phones know it (its certificate's fingerprint): told in each notification, so that one from a Mac
   *  not the current is opened on its own Mac (review #1616). */
  readonly mac?: () => string | null;
  readonly send?: RelaySend;
  readonly now?: () => number;
  readonly log?: (line: string) => void;
  /** Tests: look when told (`look()`), not on a timer. */
  readonly manual?: boolean;
};

/** A notification as the phone's extension reads it once opened. */
type Alert = {
  readonly kind: "needsYou" | "mention";
  readonly title: string;
  readonly subtitle?: string;
  readonly body: string;
  readonly terminal?: string;
  readonly room?: string;
  readonly seq?: number;
  /** The topic the message is in (the number it hangs from): opened there (review #1616). */
  readonly topic?: number;
  /** The Mac it is from (its fingerprint). */
  readonly mac?: string;
  readonly at: number;
  /** What the thread and the replacing go by (opaque outside). */
  readonly thread: string;
  readonly collapse: string;
};

/** A notification waiting to be told a phone: how often the relay has put it off, and when it is tried again (review
 *  #1634: its own count and wait, not the phone's — the next one starts afresh). */
type Queued = {
  readonly alert: Alert; readonly made: string; readonly came: number; tries: number; at: number;
  /** A room's message tried on the card once already (user #1941): what is left is its notification. */
  carded: boolean;
};

/** How long something is waited for, for a relay and key (`made`). */
type Wait = { readonly made: string; readonly at: number; readonly tries: number };

/** What was last pushed to a phone's card, and when. */
type Card = {
  readonly made: string;
  /** The Live Activity it was pushed to (null: none yet, a start pushed). */
  readonly activity: string | null;
  readonly json: string | null; readonly at: number; readonly needs: ReadonlySet<string>;
  /** What was on the card as last looked at (`onIt`) — with no card, all that was since it went: something not among it
   *  starts one. */
  readonly shows: ReadonlySet<string>;
  /** When a card was started by a push not yet told of by the phone; 0: none such. */
  readonly startedAt: number;
};

/** What a phone is pushed to by: the relay and the key, as changed so many times. Its queue, its waiting out the relay
 *  and its card belong to one such; an answer to a push made for another touches nothing of this one's (review #1622),
 *  even after going back to the same relay and key (#1643). A new handle with the same relay and key is the same. */
const madeFor = (t: PushTarget): string => `${t.generation} ${t.relay ?? ""} ${t.key?.id ?? ""}`;

export class Pusher {
  private readonly o: PusherOptions;
  private readonly now: () => number;
  private readonly log: (line: string) => void;
  private readonly send: RelaySend;
  private timer: NodeJS.Timeout | null = null;
  /** Stopped for good (the service closing): an answer still out touches nothing — the database is closed after. */
  private stopped = false;
  /** The waits and the rooms' last messages already seen: only what comes after is told. */
  private needsSeen: Set<string> | null = null;
  /** The turns' ends already seen, as the waits are. */
  private endsSeen: Set<string> | null = null;
  private readonly lastSeq = new Map<string, number>();
  private readonly cards = new Map<string, Card>();
  private readonly queued = new Map<string, Queued[]>();
  private readonly busy = new Set<string>();
  /** The card put off by the relay: tried again after 2, 10, then every 60 s, apart from the notifications. */
  private readonly cardWaits = new Map<string, Wait>();
  /** The relay's own `Retry-After`: nothing goes to that phone through it before then. */
  private readonly held = new Map<string, Wait>();
  /** The Live Activity a phone's card was ended in, by the push that ended it: not pushed to again (review #1610). */
  private readonly ended = new Map<string, string>();
  /** A room's message for the user on show on a phone's card by itself, pushed in place of its notification (user
   *  #1941), or a turn's end: the card is left so until `until`, unless a terminal newly waits. `activity` null: on a
   *  card started by a push, whichever the phone tells of first (review #2029). */
  private readonly showing = new Map<string, { readonly made: string; readonly activity: string | null; readonly until: number }>();
  /** A turn's end new since it was looked at, to be on show on a phone's card by itself (user #2012, as on the Mac's
   *  card): tried once, by the next push of the card. */
  private readonly pops = new Map<string, { readonly made: string; readonly id: string }>();
  /** How many cards the phone had told of when a push started one: the next it tells of is that one (review #2044). */
  private readonly startTold = new Map<string, number>();

  constructor(o: PusherOptions) {
    this.o = o;
    this.now = o.now ?? Date.now;
    this.log = o.log ?? console.error;
    this.send = o.send ?? relaySend;
  }

  start(): void {
    if (this.o.manual || this.timer) return;
    this.timer = setInterval(() => { void this.look(); }, LOOK_MS);
    this.timer.unref();
  }

  /** For good: what is out when it comes back is let be (review #1615: an answer after the service closed its database
   *  wrote to it, and threw). */
  stop(): void {
    this.stopped = true;
    if (this.timer) clearInterval(this.timer);
    this.timer = null;
  }

  /** One look: what is new, and for each phone that may be pushed to, what to push. Resolves when those are sent. */
  async look(): Promise<void> {
    if (this.stopped) return;
    const choice = this.o.settings.get();
    if (choice.mode !== "relay" || !choice.relay) {
      // Off: nothing looked at; turned on again, the first look only takes note of what there is.
      this.needsSeen = null;
      this.endsSeen = null;
      this.lastSeq.clear();
      this.cards.clear();
      this.queued.clear();
      this.cardWaits.clear();
      this.held.clear();
      this.showing.clear();
      this.pops.clear();
      this.startTold.clear();
      return;
    }
    let snap: LiveSnapshot;
    try { snap = this.o.snapshot(); } catch (err) { this.log(`push: the snapshot: ${(err as Error).message}`); return; }
    const fresh = this.fresh(snap);
    const ended = this.newEnd(snap);
    const sends: Promise<void>[] = [];
    const targets = this.o.targets.all();
    // A phone no longer paired: nothing kept for it.
    const paired = new Set(targets.map((t) => t.deviceId));
    for (const m of [this.queued, this.cards, this.cardWaits, this.held, this.ended, this.showing, this.pops, this.startTold]) for (const id of m.keys()) if (!paired.has(id)) m.delete(id);
    for (const t of targets) {
      if (!t.key || t.relay !== choice.relay) continue;
      this.queue(t, fresh);
      if (ended) this.pops.set(t.deviceId, { made: madeFor(t), id: ended });
      // One push at a time a phone; none while the relay said to come back later (what is new stays queued).
      if (this.busy.has(t.deviceId) || this.waits(this.held, t)) continue;
      sends.push(this.pushTo(t, choice.relay, snap));
    }
    await Promise.all(sends);
  }

  /** What came since the last look: a terminal newly waiting for the user, a room's message to the user. The first
   *  look only takes note. */
  private fresh(snap: LiveSnapshot): Alert[] {
    const out: Alert[] = [];
    const first = this.needsSeen === null;
    const mac = this.o.mac?.() ?? null;
    const waits = new Map(snap.rows.filter((r) => r.needsYou && !r.node).map((r) => [`${r.id}.${r.ask?.id ?? r.startedAt}`, r] as const));
    if (!first) for (const [k, r] of waits) if (!this.needsSeen!.has(k)) out.push(needsAlert(r, k, mac));
    this.needsSeen = new Set(waits.keys());
    for (const room of this.o.rooms?.list() ?? []) {
      const after = this.lastSeq.get(room.id);
      const got = this.o.rooms!.messages(room.id, after === undefined ? { limit: 1 } : { after, limit: 50 });
      const last = got.at(-1)?.seq;
      if (last !== undefined) this.lastSeq.set(room.id, Math.max(after ?? 0, last));
      else if (after === undefined) this.lastSeq.set(room.id, 0);
      if (after === undefined) continue;
      for (const m of got) if (!m.deleted && m.from !== "you" && this.o.rooms!.forYou(room.id, m)) out.push(mentionAlert(room, m, mac));
    }
    return out;
  }

  /** The terminal whose turn's end came since the last look: the latest that went wrong, else the latest (`/live` lists
   *  them so; review #2030); none on the first look. A turn a room's message started and that went well is not among
   *  them: the room's reply tells of it. */
  private newEnd(snap: LiveSnapshot): string | null {
    const ends = (snap.ended ?? []).filter((e) => !e.node && e.kind === "terminal");
    const seen = this.endsSeen;
    this.endsSeen = new Set(ends.map((e) => `${e.id}.${e.at}`));
    if (seen === null) return null;
    const fresh = ends.filter((e) => !seen.has(`${e.id}.${e.at}`));
    return (fresh.find((e) => !e.ok) ?? fresh[0])?.id ?? null;
  }

  /** What is new for this phone, after what waits to be told already (the oldest let go past QUEUED). */
  private queue(t: PushTarget, fresh: readonly Alert[]): void {
    const wanted = t.alert ? fresh.filter((a) => wants(t, a)) : [];
    if (!wanted.length) return;
    const q = this.queued.get(t.deviceId) ?? [];
    q.push(...wanted.map((alert) => ({ alert, made: madeFor(t), came: this.now(), tries: 0, at: 0, carded: false })));
    q.splice(0, Math.max(0, q.length - QUEUED));
    this.queued.set(t.deviceId, q);
  }

  private async pushTo(t: PushTarget, relay: string, snap: LiveSnapshot): Promise<void> {
    this.busy.add(t.deviceId);
    // The look's snapshot until a push went out; after one, as things are then (review #1955) — none when it can not be
    // taken (review #1967: the old one was taken for it).
    let sent = false;
    const current = (): LiveSnapshot | null => sent ? this.latest() : snap;
    try {
      for (let n = 0; n < ALERTS_AT_ONCE; n++) {
        // The phone and the choice looked at again before each push: what changed while the last was out holds.
        const now = this.current(t, relay);
        if (!now) return;
        const q = this.queued.get(t.deviceId) ?? [];
        // What was queued for another relay or key, what the phone no longer wants told, what waited too long: let go.
        const made = madeFor(now), late = this.now() - QUEUED_MS;
        for (let i = q.length - 1; i >= 0; i--) if (q[i]!.made !== made || !wants(now, q[i]!.alert) || q[i]!.came <= late) q.splice(i, 1);
        if (!q.length) { this.queued.delete(t.deviceId); break; }
        // Its handle given up: what was queued waits for the one the phone registers next, rather than being lost
        // (review #1643: between the two steps of a registration, and the phone told nothing of them meanwhile).
        if (!now.alert) break;
        const item = q[0]!, a = item.alert;
        // The oldest waiting out the relay: those after it wait with it, to come in order; the card does not.
        if (item.at > this.now() || this.waits(this.held, now)) break;
        // A room's message for the user: on the card by itself, the island expanding for it, in place of the
        // notification (user #1941) — tried once. No card to show it on, or not taken there: the notification, as
        // before, looked at again from the top — the phone, its handle, what it wants told and the relay's wait as they
        // are once the card's push is answered (review #1954: the old handle was pushed to, and a Retry-After not waited).
        if (a.kind === "mention" && !item.carded) {
          item.carded = true;
          // Told of, on the card or as a notification: no card started for it after (review #2041: a start refused,
          // the notification, then a card started for the same message).
          this.told(now, `r ${a.room} ${a.seq}`);
          const shown = await this.onCard(now, relay, current(), a);
          if (shown !== "skipped") sent = true;
          if (shown === "changed") return;
          if (shown === "sent") {
            const at = q.indexOf(item);
            if (at >= 0) q.splice(at, 1);
          } else n--;
          continue;
        }
        const r = await this.deliver(now, relay, "alert", now.alert!, alertPush(now.key!.secret, a, a.kind === "needsYou" ? 10 : 5));
        sent = true;
        if (r === "changed") return;
        // Put off: tried again after 2, 10 and 60 s, then given up, so that one the relay keeps refusing holds back
        // neither those after it nor the card (review #1610, docs/push-v0.md §2.6); its waits are its own (#1634).
        if (r === "again" && ++item.tries <= BACKOFF_MS.length) { item.at = this.now() + BACKOFF_MS[item.tries - 1]!; break; }
        // Taken out by what it is: while it was out, more may have come and the oldest gone (review #1615).
        const at = q.indexOf(item);
        if (at >= 0) q.splice(at, 1);
        // Given up: the next is tried now, as if the one before had been sent.
        if (r === "again") { this.log(`push: a notification given up after ${item.tries} tries`); continue; }
        // Its handle is no more: the rest waits for the phone's next.
        if (r === "gone") break;
      }
      const now = this.current(t, relay);
      // The card as things are now, not as they were before the pushes above went out (review #1955); not known now, at
      // the next look.
      const latest = now && !this.waits(this.held, now) && !this.waits(this.cardWaits, now) ? current() : null;
      if (now && latest) await this.card(now, relay, latest);
    } finally {
      this.busy.delete(t.deviceId);
    }
  }

  /** The phone as it is now, if it is still pushed to through `relay` with the key it had when the look began: the relay
   *  still chosen, the phone still paired, its key and relay the same. Else nothing: the rest of this round is not
   *  sent (review #1609: a phone unpaired, the relay turned off or changed while a push was out, and the rest of the
   *  batch and the card still went to the old relay with the old handles). What waits for its new relay or key stays. */
  private current(was: PushTarget, relay: string): PushTarget | null {
    if (this.stopped) return null;
    const choice = this.o.settings.get();
    const t = choice.mode === "relay" && choice.relay === relay ? this.o.targets.get(was.deviceId) : null;
    return t?.key && was.key && t.key.secret.equals(was.key.secret) && madeFor(t) === madeFor(was) ? t : null;
  }

  /** Whether what was pushed for `t` is still for the phone as it is: answers to pushes for another relay or key change
   *  nothing of this one's. */
  private still(t: PushTarget): boolean {
    if (this.stopped) return false;
    const choice = this.o.settings.get();
    const now = this.o.targets.get(t.deviceId);
    return choice.mode === "relay" && choice.relay === t.relay && !!now && madeFor(now) === madeFor(t);
  }

  /** Whether `t` waits in `m` still, for the relay and key it is pushed by now. */
  private waits(m: ReadonlyMap<string, Wait>, t: PushTarget): boolean {
    const w = m.get(t.deviceId);
    return !!w && w.made === madeFor(t) && w.at > this.now();
  }

  /** A push of the card: put off, it is tried again after 2, 10, then every 60 s, whatever the notifications do;
   *  answered otherwise, it waits no more. */
  private async cardPush(t: PushTarget, relay: string, kind: HandleKind, handle: string, push: Parameters<Pusher["deliver"]>[4]): Promise<Delivered> {
    const r = await this.deliver(t, relay, kind, handle, push);
    if (r === "changed" || !this.still(t)) return r;
    const made = madeFor(t), was = this.cardWaits.get(t.deviceId);
    if (r !== "again") { if (was?.made === made) this.cardWaits.delete(t.deviceId); return r; }
    const tries = (was?.made === made ? was.tries : 0) + 1;
    this.cardWaits.set(t.deviceId, { made, at: this.now() + BACKOFF_MS[Math.min(tries, BACKOFF_MS.length) - 1]!, tries });
    return r;
  }

  /** The phone's card: updated when its state changed (now, or 8 minutes on), a turn's end new on show by itself for a
   *  while, ended when there is nothing (a minute after the last turn ended), started by a push when there is none and
   *  something new is on it (user #2008: a terminal set to work, one waiting, a turn ended, a room astir). */
  private async card(t: PushTarget, relay: string, snap: LiveSnapshot): Promise<void> {
    // A Live Activity this Mac ended is not pushed to again: the next is started, or the phone tells of a new one
    // (review #1610: update, end, then update again to the one ended).
    const activity = t.activity && t.activity.id !== this.ended.get(t.deviceId) ? t.activity : null;
    if (!activity && !t.start) { this.cards.delete(t.deviceId); this.pops.delete(t.deviceId); return; }
    const key = t.key!.secret;
    const now = this.now();
    const made = madeFor(t);
    const kept = this.cards.get(t.deviceId);
    // What was pushed is of the activity it went to: a new one is told its state now, not after eight minutes. The
    // next the phone tells of within a while after a push started one is that one, showing something — bound to it at
    // once (review #2039: one told of after it was not taken for it; #2044: nor one told of after it between two looks)
    // and ended once there is nothing to show (#2034: told of only after all was over, it stayed as it was — the phone
    // leaves ending it to the Mac). What was on the card stays known: one the user swiped away is not started again for
    // what it showed.
    const started = !!activity && kept?.made === made && kept.activity === null && kept.startedAt !== 0 && now - kept.startedAt < START_AGAIN_MS
      && t.cardsTold === (this.startTold.get(t.deviceId) ?? Number.NaN) + 1;
    const was: Card = kept && kept.made === made && kept.activity === (activity?.id ?? null) ? kept
      : { made, activity: activity?.id ?? null, json: started ? UNTOLD : null, at: 0, needs: new Set<string>(), shows: kept?.made === made ? kept.shows : new Set<string>(), startedAt: started ? 0 : kept?.made === made ? kept.startedAt : 0 };
    const keep = (c: Omit<Card, "made" | "activity">): void => { if (this.still(t)) this.cards.set(t.deviceId, { ...c, made, activity: activity?.id ?? null }); };
    if (activity) {
      this.startTold.delete(t.deviceId);
      // What was on show on the card started goes with it: on this one if it is that one, else nowhere.
      const show = this.showing.get(t.deviceId);
      if (show?.made === made && show.activity === null) {
        if (started) this.showing.set(t.deviceId, { ...show, activity: activity.id });
        else this.showing.delete(t.deviceId);
      }
      if (started) keep(was);
    }
    const fitted = fit(key, snap, t, now);
    // Too much to fit even cut down to its bones (not seen): the card stays as it was rather than ended.
    if (fitted === undefined) return;
    const json = fitted ? JSON.stringify(fitted.state) : null;
    const needs = new Set(fitted?.state.rows.filter((r) => r.needsYou).map((r) => r.id) ?? []);
    const newlyWaits = [...needs].some((id) => !was.needs.has(id));
    const shows = onIt(snap, fitted?.state ?? null);
    const newly = [...shows].some((k) => !was.shows.has(k));
    // What is on show stays its while, on the card it was pushed to (one started for it: the first the phone tells of)
    // — a terminal newly waiting comes first.
    const show = this.showing.get(t.deviceId);
    if (show) {
      if (show.made === made && (show.activity === null || show.activity === activity?.id) && now < show.until && !newlyWaits) return;
      this.showing.delete(t.deviceId);
    }
    // A turn's end new since: by itself, the island expanding for it (not over a terminal waiting) — tried once.
    const pop = this.pops.get(t.deviceId);
    const told = pop && pop.made === made && snap.waiting === 0 ? fit(key, snap, t, now, null, pop.id) : null;
    const result = told?.state.result ? told : null;
    if (activity) {
      if (result) {
        const sent = await this.cardPush(t, relay, "activity", activity.handle, result.push(10, RESULT_ALERT));
        if (sent !== "again") this.pops.delete(t.deviceId);
        if (sent === "sent" && this.still(t)) {
          // Its while from when the relay took it, as a message's (review #1955).
          const at = this.now();
          keep({ json: JSON.stringify(result.state), at, needs, shows, startedAt: 0 });
          this.showing.set(t.deviceId, { made, activity: activity.id, until: at + MESSAGE_MS });
        }
        return;
      }
      this.pops.delete(t.deviceId);
      if (json === null) {
        if (was.json === null) return;
        const ended = await this.cardPush(t, relay, "activity", activity.handle, livePush(key, "end", { rows: [], running: 0, waiting: 0 }, now, 5));
        if (ended === "again" || ended === "changed") return;
        // Ended (or its handle no more): that activity is done with, whatever comes next. Refused: not ended — the
        // next state goes to it again, no card started beside it; the end is not tried again (review #1644).
        if (ended !== "refused" && this.still(t)) this.ended.set(t.deviceId, activity.id);
        keep({ json: null, at: now, needs, shows, startedAt: 0 });
        return;
      }
      if (json === was.json && now - was.at < REFRESH_MS) return;
      const sent = await this.cardPush(t, relay, "activity", activity.handle, fitted!.push(newlyWaits ? 10 : 5));
      // The phone has told of a card: one started before is no longer waited for (review #2011).
      if (sent === "sent") keep({ json, at: now, needs, shows, startedAt: 0 });
      return;
    }
    // No card the phone told of: one is started for something not on a card since the last went (review #2029: one
    // the user swiped away is not started again for the same) — not while one started is yet to be told of.
    const since = new Set([...was.shows, ...shows].slice(-SEEN_MAX));
    if (json === null || !newly || (was.startedAt !== 0 && now - was.startedAt < START_AGAIN_MS)) {
      this.pops.delete(t.deviceId);
      keep({ json: was.json, at: was.at, needs, shows: since, startedAt: was.startedAt });
      return;
    }
    const state = (result ?? fitted!).state;
    const sent = await this.cardPush(t, relay, "start", t.start!, livePush(key, "start", state, now, 10));
    if (sent !== "again") this.pops.delete(t.deviceId);
    if (sent === "sent" && this.still(t)) {
      const at = this.now();
      keep({ json: JSON.stringify(state), at, needs, shows, startedAt: at });
      this.startTold.set(t.deviceId, t.cardsTold);
      // A turn's end it was started for: its while on the card the phone tells of first (review #2029).
      if (result) this.showing.set(t.deviceId, { made, activity: null, until: at + MESSAGE_MS });
    }
  }

  /** A room's message for the user pushed to the phone's card on show by itself, with an alert, so that the island
   *  expands for it as it does when the app itself has one to show (priority 10; user #1941). `skipped`: no card the
   *  phone told of (or the one this Mac ended), another message on show on it, a terminal waits for the user, the room
   *  has said something else since, or the card's pushes wait out the relay — the notification goes instead, as it does when this answers anything but
   *  `sent`. */
  private async onCard(t: PushTarget, relay: string, snap: LiveSnapshot | null, a: Alert): Promise<Delivered | "skipped"> {
    const activity = t.activity && t.activity.id !== this.ended.get(t.deviceId) ? t.activity : null;
    // No card the phone told of: one started with it on show, where one may be (review #2035: the notification, then a
    // card started for the same room — told twice).
    if ((!activity && !t.start) || !a.room || this.waits(this.cardWaits, t)) return "skipped";
    const made = madeFor(t);
    const kept = this.cards.get(t.deviceId);
    if (!activity && kept?.made === made && kept.startedAt !== 0 && this.now() - kept.startedAt < START_AGAIN_MS) return "skipped";
    // One on show already: this one is told as a notification, not over it — each has its while (review #1956).
    const show = this.showing.get(t.deviceId);
    if (show && show.made === made && (show.activity === null || show.activity === activity?.id) && this.now() < show.until) return "skipped";
    // As things are now — a push before this one in the same look may have taken a while (review #1955); not known, the
    // notification (review #1967).
    if (!snap) return "skipped";
    const room = snap.rooms?.find((r) => r.id === a.room && !r.node);
    if (room?.last?.seq === undefined || room.last.seq !== a.seq) return "skipped";
    const fitted = fit(t.key!.secret, snap, t, this.now(), room.id);
    if (!fitted?.state.message) return "skipped";
    const sent = activity
      ? await this.cardPush(t, relay, "activity", activity.handle, fitted.push(10, MESSAGE_ALERT))
      : await this.cardPush(t, relay, "start", t.start!, livePush(t.key!.secret, "start", fitted.state, this.now(), 10));
    if (sent === "sent" && this.still(t)) {
      // Its while from when the relay took it (review #1955: an answer late by more than that, and the card went back
      // in the same look); on a card started for it, on the one the phone tells of first.
      const at = this.now();
      const shows = onIt(snap, fitted.state);
      this.cards.set(t.deviceId, {
        made, activity: activity?.id ?? null, json: JSON.stringify(fitted.state), at,
        needs: new Set(fitted.state.rows.filter((r) => r.needsYou).map((r) => r.id)),
        shows: activity || kept?.made !== made ? shows : new Set([...kept.shows, ...shows].slice(-SEEN_MAX)), startedAt: activity ? 0 : at,
      });
      this.showing.set(t.deviceId, { made, activity: activity?.id ?? null, until: at + MESSAGE_MS });
      if (!activity) this.startTold.set(t.deviceId, t.cardsTold);
    }
    return sent;
  }

  /** `key` (as `onIt` names it) taken as on a card already: no card is started for it. */
  private told(t: PushTarget, key: string): void {
    const made = madeFor(t), kept = this.cards.get(t.deviceId);
    this.cards.set(t.deviceId, kept?.made === made ? { ...kept, shows: new Set([...kept.shows, key].slice(-SEEN_MAX)) }
      : { made, activity: null, json: null, at: 0, needs: new Set<string>(), shows: new Set([key]), startedAt: 0 });
  }

  /** This node's snapshot now; none when it can not be taken. */
  private latest(): LiveSnapshot | null {
    try { return this.o.snapshot(); } catch (err) { this.log(`push: the snapshot: ${(err as Error).message}`); return null; }
  }

  /** Handed to the relay: `sent`; `gone` — the handle is no more (dropped: the phone registers a new one); `changed` —
   *  the handle is no more but the phone has registered another since: this push goes with that one at the next look
   *  (or the pusher was stopped while it was out: nothing more is done);
   *  `refused` — this push was wrong, not sent again; `again` — later (the relay or Apple busy, or out of reach). */
  private async deliver(t: PushTarget, relay: string, kind: HandleKind, handle: string, push: { readonly priority: 5 | 10; readonly payload: object; readonly collapseId?: string }): Promise<Delivered> {
    let answer: RelayAnswer;
    try {
      const choice = this.o.settings.get();
      answer = await this.send(relay, { handle, ...push }, choice.relay === relay ? choice.pin : null);
    } catch (err) {
      if (this.stopped) return "changed";
      return this.later(t, `连不上中转服务器：${(err as Error).message}`);
    }
    if (this.stopped) return "changed";
    const body = answer.body ?? {};
    if (answer.status === 200 && body.sent === true) {
      if (this.still(t)) this.o.targets.noted(t.deviceId, { at: this.now() });
      return "sent";
    }
    if (answer.status === 200 && body.gone === true) return this.dropped(t, kind, handle, "苹果说这个令牌已失效，等手机重新登记");
    const error = typeof body.error === "string" ? body.error : null;
    // Not taken at all: most likely made with a permit from before the relay's keys changed — the phone is told to get
    // a new one when it next registers (review #1615).
    if (answer.status === 400 && error === "bad-handle") return this.dropped(t, kind, handle, "中转不认这张推送许可，等手机领新许可后重新登记", true);
    if (answer.status === 410) return this.dropped(t, kind, handle, error === "revoked" ? "这台手机已收回推送许可" : "推送许可过期了，等手机重新登记");
    if (answer.status === 429 || answer.status >= 500) return this.later(t, `中转服务器暂时不能推送（${answer.status}${typeof body.reason === "string" ? ` ${body.reason}` : error ? ` ${error}` : ""}）`, answer.retryAfterMs);
    // The push itself was wrong (this service's mistake): said, and not sent again.
    this.log(`push: the relay refused a ${kind} push: ${answer.status} ${error ?? ""}`);
    if (this.still(t)) this.o.targets.noted(t.deviceId, { error: `中转拒绝了推送（${answer.status} ${error ?? ""}）` });
    return "refused";
  }

  /** Only the handle this push went with goes: one the phone registered while it was out stays (review #1609). */
  private dropped(t: PushTarget, kind: HandleKind, handle: string, why: string, newPermit = false): "gone" | "changed" {
    if (!this.o.targets.drop(t.deviceId, kind, handle, { newPermit })) return "changed";
    this.o.targets.noted(t.deviceId, { error: why });
    return "gone";
  }

  /** The relay's trouble said; how long what was put off waits is its own (the notification's, the card's). The relay's
   *  own `Retry-After` holds everything for that phone — that relay's, with that key: a phone moved to another
   *  meanwhile does not wait. */
  private later(t: PushTarget, why: string, afterMs?: number): "again" {
    if (!this.still(t)) return "again";
    if (afterMs) this.held.set(t.deviceId, { made: madeFor(t), at: this.now() + afterMs, tries: 0 });
    this.o.targets.noted(t.deviceId, { error: why });
    return "again";
  }
}

type Delivered = "sent" | "gone" | "changed" | "refused" | "again";

const wants = (t: PushTarget, a: Alert): boolean => a.kind === "needsYou" ? t.alerts.needsYou !== false : t.alerts.mentions !== false;

function needsAlert(r: LiveRow, key: string, mac: string | null): Alert {
  return {
    kind: "needsYou", title: clip(r.title, TITLE), ...(r.model ? { subtitle: clip(r.model, TITLE) } : {}), body: clip(r.step, BODY),
    terminal: r.id, ...(mac ? { mac } : {}), at: r.startedAt, thread: `thread.${r.id}`, collapse: `needs.${key}`,
  };
}

function mentionAlert(room: { readonly id: string; readonly name: string }, m: Message, mac: string | null): Alert {
  const text = m.deleted ? "" : clip(readable(plain(m.text)), BODY);
  return {
    kind: "mention", title: clip(room.name, TITLE), subtitle: `@${m.from}`, body: text || (m.files?.length ? "[文件]" : ""),
    room: room.id, seq: m.seq, ...(m.topic !== undefined ? { topic: m.topic } : {}), ...(mac ? { mac } : {}), at: m.at, thread: `thread.${room.id}`, collapse: `mention.${room.id}.${m.seq}`,
  };
}

/** A notification as it goes to the relay: what shows outside is the same for all; what it says is sealed. */
function alertPush(key: Buffer, a: Alert, priority: 5 | 10): { readonly priority: 5 | 10; readonly payload: object; readonly collapseId: string } {
  const { thread, collapse, ...said } = a;
  return {
    priority,
    collapseId: opaque(key, collapse),
    payload: {
      aps: {
        alert: { title: "AgentSwitch", body: "有新提醒" }, sound: "default", "mutable-content": 1,
        "interruption-level": a.kind === "needsYou" ? "time-sensitive" : "active", "thread-id": opaque(key, thread),
      },
      e2e: seal(key, "alert", JSON.stringify(said)),
    },
  };
}

/** What the island's alert says outside the seal (Apple and the relay read it; the watch shows it): the card itself,
 *  opened on the phone, says the rest. */
const MESSAGE_ALERT = { title: "AgentSwitch", body: "有新消息", sound: "default" } as const;
const RESULT_ALERT = { title: "AgentSwitch", body: "有新结果", sound: "default" } as const;

/** What is on a card, each by what makes it new (review #2030; nothing that counts the time): a terminal by its turn,
 *  one waiting by what it asks, a room by what it said last, a turn's end by when. */
function onIt(snap: LiveSnapshot, state: PushState | null): Set<string> {
  if (!state) return new Set();
  const rows = new Map(snap.rows.filter((r) => !r.node).map((r) => [r.id, r] as const));
  const rooms = new Map((snap.rooms ?? []).filter((r) => !r.node).map((r) => [r.id, r] as const));
  return new Set([
    ...state.rows.map((r) => r.needsYou ? `w ${r.id} ${rows.get(r.id)?.ask?.id ?? r.startedAt}` : `t ${r.id} ${r.startedAt}`),
    ...(state.rooms ?? []).map((r) => `r ${r.id} ${rooms.get(r.id)?.last?.seq ?? ""}`),
    ...[...(state.ended ?? []), ...(state.result ? [state.result] : [])].map((e) => `e ${e.id} ${e.at}`),
  ]);
}

/** What a card started by a push says outside the seal as it comes (the card says the rest). */
function startAlert(state: PushState): object {
  if (state.message) return MESSAGE_ALERT;
  if (state.result) return RESULT_ALERT;
  const body = state.waiting > 0 ? "有终端等你处理" : !state.rows.length && state.ended?.length ? "有新结果" : state.rows.length ? "有终端在工作" : "群聊有新动静";
  return { title: "AgentSwitch", body };
}

/** A Live Activity's push: `update` or `end` of the card the phone has, `start` of one. `alert`: an update the island
 *  expands for (and a lit lock screen shows). */
function livePush(key: Buffer, event: "update" | "end" | "start", state: PushState, now: number, priority: 5 | 10, alert?: object): { readonly priority: 5 | 10; readonly payload: object } {
  const s = Math.floor(now / 1000);
  const aps: Record<string, unknown> = { event, timestamp: s, "content-state": seal(key, "live", JSON.stringify(state)) };
  if (event === "end") aps["dismissal-date"] = s;
  else aps["stale-date"] = s + STALE_S;
  if (alert && event === "update") aps.alert = alert;
  if (event === "start") {
    // The Mac's name stays here: what is outside the sealed state is read by Apple and the relay.
    aps["attributes-type"] = "AgentActivityAttributes";
    aps.attributes = { macName: "" };
    aps.alert = startAlert(state);
    aps["input-push-token"] = 1;
  }
  return { priority, payload: { aps } };
}

/** The state for this phone, cut until its push fits in Apple's 4 KB; null when there is nothing to show, undefined
 *  when no cut fits. */
function fit(key: Buffer, snap: LiveSnapshot, t: PushTarget, now: number, message: string | null = null, result: string | null = null): { readonly state: PushState; readonly push: (priority: 5 | 10, alert?: object) => { readonly priority: 5 | 10; readonly payload: object } } | null | undefined {
  for (const budget of BUDGETS) {
    const state = liveState(snap, t.look, budget, message, result);
    if (!state) return null;
    const make = (priority: 5 | 10, alert?: object) => livePush(key, "update", state, now, priority, alert);
    // Room kept for what a start adds (its attributes and alert).
    if (Buffer.byteLength(JSON.stringify(make(10).payload), "utf8") <= PAYLOAD_MAX_BYTES - 256) return { state, push: make };
  }
  return undefined;
}

/** POST `<relay>/v1/push`: no redirect followed, 10 s at most; to the pinned certificate only, when there is one. */
export const relaySend: RelaySend = async (relay, request, pin) => {
  const url = `${relay}/v1/push`, json = JSON.stringify(request), signal = AbortSignal.timeout(SEND_MS);
  let status: number, text: string, retryAfter: string | null;
  if (pin) {
    const res = await pinnedPost(url, json, pin, signal);
    status = res.status; text = res.body;
    const h = res.headers["retry-after"];
    retryAfter = Array.isArray(h) ? h[0] ?? null : h ?? null;
  } else {
    const res = await fetch(url, { method: "POST", headers: { "content-type": "application/json" }, body: json, redirect: "error", signal });
    status = res.status; text = await res.text().catch(() => "");
    retryAfter = res.headers.get("retry-after");
  }
  let body: Record<string, unknown> | null = null;
  try { const v = JSON.parse(text) as unknown; body = v && typeof v === "object" && !Array.isArray(v) ? v as Record<string, unknown> : null; } catch { /* none */ }
  const after = Number(retryAfter);
  return { status, body, ...(Number.isFinite(after) && after > 0 ? { retryAfterMs: after * 1000 } : {}) };
};
