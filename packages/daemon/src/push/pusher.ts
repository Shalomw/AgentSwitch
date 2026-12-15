/** What this Mac pushes to the paired iPhones through the relay (docs/push-v0.md §2.8): the state of the Live Activity
 *  the app started (none is started here, user #2144: A) as the phone would make it, and a notification for what waits
 *  for the user and for what a room says to the user — each sealed for that phone alone (seal.ts) and handed to the
 *  relay with the handle the phone made for it. The island alerts (lights up, expands, rings or vibrates as the phone
 *  is set) only for what is the user's to see: their own terminal's answer, a room's message to them or in a topic they
 *  follow; a terminal waiting rings as its notification. The rest changes the card without a sound (user #2235; Apple:
 *  alert only for essential updates — a silent sound still vibrates, user #2223).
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
/** The card is pushed at priority 10 alone: at 5 it never came while the app was behind (the simulator, user #2144: A).
 *  Apple allows a phone about 240 of those an hour (liveactivitiesd, with NSSupportsLiveActivitiesFrequentUpdates; its
 *  hour from the first): kept under it — `BURST` at once, then one each `REFILL_MS`, 20 + 180 in an hour at most. */
export const BURST = 20;
export const REFILL_MS = 20_000;
/** Kept back for what matters (something new on the card, its end): a step or a count waits while no more than these
 *  are left. */
export const RESERVE = 5;
/** What does not matter (a step, a room's line) goes with the next push, or by itself this long after the last. */
export const QUIET_MS = 30_000;
/** The island alerts once in so long at most: what comes in between is on the card without one (one alert for a few
 *  at once, user #2236). */
export const ALERT_GAP_MS = 15_000;
const TITLE = 40, BODY = 180;
/** What a card not yet pushed to shows, as far as this Mac knows: not any state, nor the end. */
const UNKNOWN = "?";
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
  /** `result`: the user's own terminal's turn ended with no card to show it on (review #2260). */
  readonly kind: "needsYou" | "mention" | "result";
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
  /** The Live Activity it was pushed to. */
  readonly activity: string;
  /** The state last pushed: null, the end; `UNKNOWN`, none yet. */
  readonly json: string | null; readonly at: number;
  /** What mattered on it (`marks`): something not among it goes at once. */
  readonly marks: ReadonlySet<string>;
  /** The next push goes at once, whatever it says: the card shows something by itself for a while, or what it shows is
   *  not known here. */
  readonly owed: boolean;
  /** When the island last alerted for one of its pushes. */
  readonly lit: number;
};

/** What a phone is pushed to by: the relay and the key, as changed so many times. Its queue, its waiting out the relay
 *  and its card belong to one such; an answer to a push made for another touches nothing of this one's (review #1622),
 *  even after going back to the same relay and key (#1643). A new handle with the same relay and key is the same. */
/** A turn's end to be on show by itself: the terminal, when it ended (as `/live` has it), whether it went well, whether a
 *  room's message started it (shown without an alert). */
type Pop = { readonly made: string; readonly id: string; readonly at: number; readonly ok: boolean; readonly byRoom: boolean; readonly title: string; readonly line: string };

/** This node's terminals' turns' ends in a snapshot, and each by terminal and when (`id.at`). */
const terminalEnds = (snap: LiveSnapshot) => (snap.ended ?? []).filter((e) => !e.node && e.kind === "terminal");
const endsIn = (snap: LiveSnapshot): ReadonlySet<string> => new Set(terminalEnds(snap).map((e) => `${e.id}.${e.at}`));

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
   *  #1941), or a turn's end: the card is left so until `until`, unless a terminal newly waits. */
  private readonly showing = new Map<string, { readonly made: string; readonly activity: string; readonly until: number }>();
  /** The turns' ends new since one was last on show on a phone's card by itself (user #2012, as on the Mac's card): one
   *  of them chosen by the next push of the card, as things are then; tried once — taken out as that push goes. */
  private readonly pops = new Map<string, readonly Pop[]>();
  /** A phone's card pushes Apple allows, as last counted (`allowed`): kept past the pushing turned off and on again —
   *  Apple's count goes on. */
  private readonly allowance = new Map<string, { readonly left: number; readonly at: number }>();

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
      return;
    }
    let snap: LiveSnapshot;
    try { snap = this.o.snapshot(); } catch (err) { this.log(`push: the snapshot: ${(err as Error).message}`); return; }
    const fresh = this.fresh(snap);
    const ended = this.newEnds(snap);
    const stillEnded = endsIn(snap);
    const sends: Promise<void>[] = [];
    const targets = this.o.targets.all();
    // A phone no longer paired: nothing kept for it.
    const paired = new Set(targets.map((t) => t.deviceId));
    for (const m of [this.queued, this.cards, this.cardWaits, this.held, this.ended, this.showing, this.pops, this.allowance]) for (const id of m.keys()) if (!paired.has(id)) m.delete(id);
    const mac = this.o.mac?.() ?? null;
    const answers = ended.filter((e) => !e.byRoom);
    for (const t of targets) {
      if (!t.key || t.relay !== choice.relay) continue;
      this.queue(t, fresh);
      // The user's own terminal's answer with no card to show it on (none the app opened and told of, or the one this
      // Mac ended — the app opens the next) and the app behind: its notification, as the island would have alerted for
      // it (review #2260, user #2235) — and not on a card the app tells of meanwhile as well (review #2270: rang twice).
      // With the app in front, the app shows it.
      const told = answers.length && t.alert && t.alerts.needsYou !== false && !this.cardOf(t) && !this.o.targets.inFront(t.deviceId) ? answers : [];
      if (told.length) this.queue(t, told.map((e) => resultAlert(e, mac)));
      // Turns' ends new since: one on show at the next push of the card, chosen then among those come before it (review
      // #2168, #2182, #2185: two in one look, the one chosen then closed, and the other was never on show) — those still
      // among the ended, as many as `/live` has (#2186: cut to a number, one gone wrong left out was never on show).
      const made = madeFor(t);
      const pops = [...(this.pops.get(t.deviceId) ?? []), ...ended.filter((e) => !told.includes(e)).map((e): Pop => ({ made, ...e }))].filter((p) => p.made === made && stillEnded.has(`${p.id}.${p.at}`));
      if (pops.length) this.pops.set(t.deviceId, pops.sort((a, b) => a.at - b.at)); else this.pops.delete(t.deviceId);
      // One push at a time a phone; none while the relay said to come back later (what is new stays queued).
      if (this.busy.has(t.deviceId) || this.waits(this.held, t)) continue;
      sends.push(this.pushTo(t, choice.relay, snap));
    }
    await Promise.all(sends);
  }

  /** What came since the last look: a terminal newly waiting for the user, a room's message to the user (named in it, or
   *  in a topic the user follows). The first look only takes note. */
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
      for (const m of got) {
        if (m.deleted || m.from === "you") continue;
        if (this.o.rooms!.forYou(room.id, m)) out.push(mentionAlert(room, m, mac));
      }
    }
    return out;
  }

  /** The terminals' turns' ends come since the last look; none on the first look. A turn a room's message started and
   *  that went well is not among them: the room's reply tells of it. */
  private newEnds(snap: LiveSnapshot): readonly { readonly id: string; readonly at: number; readonly ok: boolean; readonly byRoom: boolean; readonly title: string; readonly line: string }[] {
    const ends = terminalEnds(snap);
    const seen = this.endsSeen;
    this.endsSeen = new Set(ends.map((e) => `${e.id}.${e.at}`));
    if (seen === null) return [];
    return ends.filter((e) => !seen.has(`${e.id}.${e.at}`)).map((e) => ({ id: e.id, at: e.at, ok: e.ok, byRoom: e.byRoom === true, title: e.title, line: e.line }));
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
        // A terminal's answer with the app come to the front meanwhile: the app shows it (review #2271).
        const shown = (a: Alert) => a.kind === "result" && this.o.targets.inFront(now.deviceId);
        for (let i = q.length - 1; i >= 0; i--) if (q[i]!.made !== made || !wants(now, q[i]!.alert) || shown(q[i]!.alert) || q[i]!.came <= late) q.splice(i, 1);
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
          const shown = await this.onCard(now, relay, current(), a);
          if (shown !== "skipped") sent = true;
          if (shown === "changed") return;
          if (shown === "sent") {
            const at = q.indexOf(item);
            if (at >= 0) q.splice(at, 1);
          } else n--;
          continue;
        }
        // At once, both (user #2124: a message to the user at 5 waited on the phone's power; Apple counts no budget for
        // notifications).
        const r = await this.deliver(now, relay, "alert", now.alert!, alertPush(now.key!.secret, a, 10));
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
    // Apple counts what it took, whatever changed meanwhile.
    if (r === "sent" && push.priority === 10) this.allowance.set(t.deviceId, { left: this.allowed(t) - 1, at: this.now() });
    if (r === "changed" || !this.still(t)) return r;
    const made = madeFor(t), was = this.cardWaits.get(t.deviceId);
    if (r !== "again") { if (was?.made === made) this.cardWaits.delete(t.deviceId); return r; }
    const tries = (was?.made === made ? was.tries : 0) + 1;
    this.cardWaits.set(t.deviceId, { made, at: this.now() + BACKOFF_MS[Math.min(tries, BACKOFF_MS.length) - 1]!, tries });
    return r;
  }

  /** The phone's card — the one the app started: none is started here (user #2144, A: one a push started got no token
   *  the phone could hand on, so it stayed as it began, beside the app's own). Pushed at priority 10 alone, within what
   *  Apple allows (`allowed`): something new on it — a terminal at work, waiting or gone, the counts, a turn's end — at
   *  once; a step or a room's line with the next push, or by itself `QUIET_MS` after the last; the same again after
   *  eight minutes. A turn's end new on show by itself for a while — the island alerting for one of the user's own
   *  terminals; ended when there is nothing (a minute after the last turn ended). */
  private async card(t: PushTarget, relay: string, snap: LiveSnapshot): Promise<void> {
    const activity = this.cardOf(t);
    if (!activity) {
      // Turns' ends that waited for a card no more there (taken away while one went out, review #2279): the user's own,
      // still among the ended, are its notifications instead — once, as the phone wants them told.
      const ends = endsIn(snap), made = madeFor(t);
      const left = (this.pops.get(t.deviceId) ?? []).filter((p) => p.made === made && !p.byRoom && ends.has(`${p.id}.${p.at}`));
      if (left.length && !this.o.targets.inFront(t.deviceId)) this.queue(t, left.map((p) => resultAlert(p, this.o.mac?.() ?? null)));
      this.cards.delete(t.deviceId);
      this.pops.delete(t.deviceId);
      return;
    }
    const key = t.key!.secret;
    const now = this.now();
    const made = madeFor(t);
    const kept = this.cards.get(t.deviceId);
    // One not pushed to yet — new, or told of before this Mac started again — shows what is not known here: it is told
    // the state at once, or ended when there is nothing (user #2144: one left as it was after a restart stayed).
    const was: Card = kept && kept.made === made && kept.activity === activity.id ? kept
      : { made, activity: activity.id, json: UNKNOWN, at: 0, marks: new Set<string>(), owed: true, lit: Number.NEGATIVE_INFINITY };
    const keep = (c: Omit<Card, "made" | "activity">): void => { if (this.still(t)) this.cards.set(t.deviceId, { ...c, made, activity: activity.id }); };
    const fitted = fit(key, snap, t, now);
    // Too much to fit even cut down to its bones (not seen): the card stays as it was rather than ended.
    if (fitted === undefined) return;
    const json = fitted ? JSON.stringify(fitted.state) : null;
    const on = marks(snap, fitted?.state ?? null);
    const newlyWaits = [...on].some((k) => k.startsWith("w ") && !was.marks.has(k));
    // What is on show stays its while — a terminal newly waiting comes first.
    const show = this.showing.get(t.deviceId);
    if (show) {
      if (show.made === made && show.activity === activity.id && now < show.until && !newlyWaits) return;
      this.showing.delete(t.deviceId);
    }
    // A turn's end new since: by itself (not over a terminal waiting) — tried once; with
    // nothing left of what Apple allows, among the ended only. Of those come since one was last on show, the user's own
    // first (review #2254: a room's gone wrong chosen over the user's own, and the user was told nothing), the latest
    // gone wrong, else the latest — of those still among the ended (review #2182: one closed since is not there).
    const ends = endsIn(snap);
    // (Kept by when each ended: the last is the latest.)
    const all = (this.pops.get(t.deviceId) ?? []).filter((p) => p.made === made && ends.has(`${p.id}.${p.at}`));
    const own = all.filter((p) => !p.byRoom);
    const pops = own.length ? own : all;
    const pop = pops.filter((p) => !p.ok).at(-1) ?? pops.at(-1);
    const told = pop && snap.waiting === 0 && this.allowed(t) >= 1 ? fit(key, snap, t, now, null, pop.id) : null;
    const result = told?.state.result ? told : null;
    if (result) {
      // Taken out as it goes, with those it was chosen over: one that comes meanwhile is the next on show (review #2168:
      // deleted as this one's answer came, it was never told). Put back when the relay says to try again, with what came
      // meanwhile, to be chosen among then (#2183).
      const taken = this.pops.get(t.deviceId) ?? [];
      this.pops.delete(t.deviceId);
      // The island alerts for the user's own terminal's answer, gone well or wrong (user #2235) — not for one a room's
      // message started (the room's reply tells of it), nor within `ALERT_GAP_MS` of the last, nor with the app in front.
      // By the terminals' switch, as their notifications (review #2271).
      const alerts = !pop!.byRoom && t.alerts.needsYou !== false && this.mayAlert(t, was);
      const sent = await this.cardPush(t, relay, "activity", activity.handle, result.push(10, alerts ? RESULT_ALERT : undefined));
      if ((sent === "again" || sent === "changed") && this.still(t)) this.pops.set(t.deviceId, [...taken, ...(this.pops.get(t.deviceId) ?? [])].sort((a, b) => a.at - b.at));
      // The card gone with its handle, or this push refused: the user's own answer is its notification instead, at the
      // next look — not lost (review #2270).
      const now = (sent === "gone" || sent === "refused") && !pop!.byRoom ? this.current(t, relay) : null;
      if (now && !this.o.targets.inFront(now.deviceId)) this.queue(now, [resultAlert(pop!, this.o.mac?.() ?? null)]);
      if (sent === "sent" && this.still(t)) {
        // Its while from when the relay took it, as a message's (review #1955); the card as it is goes after it.
        const at = this.now();
        keep({ json: JSON.stringify(result.state), at, marks: on, owed: true, lit: alerts ? at : was.lit });
        this.showing.set(t.deviceId, { made, activity: activity.id, until: at + MESSAGE_MS });
      }
      return;
    }
    this.pops.delete(t.deviceId);
    if (json === null) {
      if (was.json === null || this.allowed(t) < 1) return;
      const ended = await this.cardPush(t, relay, "activity", activity.handle, livePush(key, "end", { rows: [], running: 0, waiting: 0 }, now, 10));
      if (ended === "again" || ended === "changed") return;
      // Ended (or its handle no more): that activity is done with, whatever comes next. Refused: not ended — the next
      // state goes to it again; the end is not tried again (review #1644).
      if (ended !== "refused" && this.still(t)) this.ended.set(t.deviceId, activity.id);
      keep({ json: null, at: now, marks: on, owed: false, lit: was.lit });
      return;
    }
    // Something new on it, a terminal gone from it, or the card not as last pushed (new, or with something on show by
    // itself): at once. A step, a room's line: with the next, or `QUIET_MS` after the last, while more than `RESERVE`
    // are left. The same: again after eight minutes, its stale date moved on. Never with an alert (user #2235).
    const moved = was.owed || [...on].some((k) => !was.marks.has(k)) || [...was.marks].some((k) => !k.startsWith("e ") && !on.has(k));
    const due = moved || now - was.at >= (json === was.json ? REFRESH_MS : QUIET_MS);
    if (!due || this.allowed(t) < (moved ? 1 : RESERVE + 1)) return;
    const sent = await this.cardPush(t, relay, "activity", activity.handle, fitted!.push(10));
    if (sent !== "sent") return;
    keep({ json, at: now, marks: on, owed: false, lit: was.lit });
  }

  /** The phone's card this Mac pushes to: the one the app opened and told of — not one this Mac ended (review #1610:
   *  update, end, then update again to the one ended): the next is the one the app opens. */
  private cardOf(t: PushTarget): PushTarget["activity"] {
    return t.activity && t.activity.id !== this.ended.get(t.deviceId) ? t.activity : null;
  }

  /** Whether a push to the phone's card may alert now: not with its app in front (its island shows nothing of it), nor
   *  within `ALERT_GAP_MS` of the last one the relay took (`lit`, of the card as last pushed). */
  private mayAlert(t: PushTarget, card: Pick<Card, "lit"> | undefined): boolean {
    return !this.o.targets.inFront(t.deviceId) && this.now() - (card?.lit ?? Number.NEGATIVE_INFINITY) >= ALERT_GAP_MS;
  }

  /** How many card pushes Apple allows the phone now: `BURST` at most, one more each `REFILL_MS`. */
  private allowed(t: PushTarget): number {
    const a = this.allowance.get(t.deviceId);
    return a ? Math.min(BURST, a.left + (this.now() - a.at) / REFILL_MS) : BURST;
  }

  /** A room's message for the user (named in it, or in a topic they follow) pushed to the phone's card on show by itself,
   *  with an alert, so that the island expands for it as it does when the app itself has one to show (user #1941) —
   *  over what is on show; within `ALERT_GAP_MS` of the last alert, without one: one alert for a few at once (user
   *  #2236). `skipped`: no card the phone told of (or the one this Mac ended), the app in front (its island shows
   *  nothing of it: the app shows the notification as it sees fit), a terminal waits for the user, the room has said
   *  something else since, the card's pushes wait out the relay, or Apple allows none now — the notification goes
   *  instead, as it does when this answers anything but `sent`. */
  private async onCard(t: PushTarget, relay: string, snap: LiveSnapshot | null, a: Alert): Promise<Delivered | "skipped"> {
    const activity = this.cardOf(t);
    if (!activity || !a.room || this.waits(this.cardWaits, t) || this.allowed(t) < 1 || this.o.targets.inFront(t.deviceId)) return "skipped";
    const made = madeFor(t);
    // As things are now — a push before this one in the same look may have taken a while (review #1955); not known, the
    // notification (review #1967).
    if (!snap) return "skipped";
    const room = snap.rooms?.find((r) => r.id === a.room && !r.node);
    if (room?.last?.seq === undefined || room.last.seq !== a.seq) return "skipped";
    const fitted = fit(t.key!.secret, snap, t, this.now(), room.id);
    if (!fitted?.state.message) return "skipped";
    const kept = this.cards.get(t.deviceId);
    const card = kept && kept.made === made && kept.activity === activity.id ? kept : undefined;
    const alerts = this.mayAlert(t, card);
    const sent = await this.cardPush(t, relay, "activity", activity.handle, fitted.push(10, alerts ? MESSAGE_ALERT : undefined));
    if (sent === "sent" && this.still(t)) {
      // Its while, and the gap to the next alert, from when the relay took it (review #1955: an answer late by more than
      // that, and the card went back in the same look).
      const at = this.now();
      this.cards.set(t.deviceId, { made, activity: activity.id, json: JSON.stringify(fitted.state), at, marks: marks(snap, fitted.state), owed: true, lit: alerts ? at : card?.lit ?? Number.NEGATIVE_INFINITY });
      this.showing.set(t.deviceId, { made, activity: activity.id, until: at + MESSAGE_MS });
    }
    return sent;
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

/** A terminal's answer goes by the terminals' switch, as what waits for the user. */
const wants = (t: PushTarget, a: Alert): boolean => a.kind === "mention" ? t.alerts.mentions !== false : t.alerts.needsYou !== false;

function needsAlert(r: LiveRow, key: string, mac: string | null): Alert {
  return {
    kind: "needsYou", title: clip(r.title, TITLE), ...(r.model ? { subtitle: clip(r.model, TITLE) } : {}), body: clip(r.step, BODY),
    terminal: r.id, ...(mac ? { mac } : {}), at: r.startedAt, thread: `thread.${r.id}`, collapse: `needs.${key}`,
  };
}

/** The user's own terminal's turn ended: its name, gone well or wrong, what it said last. */
function resultAlert(e: { readonly id: string; readonly at: number; readonly ok: boolean; readonly title: string; readonly line: string }, mac: string | null): Alert {
  return {
    kind: "result", title: clip(e.title, TITLE), subtitle: e.ok ? "完成了" : "出错了", body: clip(e.line, BODY),
    terminal: e.id, ...(mac ? { mac } : {}), at: e.at, thread: `thread.${e.id}`, collapse: `result.${e.id}.${e.at}`,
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
 *  opened on the phone, says the rest. The phone's own sound, as its ring and silent switch have it (user #2235: as
 *  Apple sets it out) — a sound of silence still vibrated (user #2223). */
const MESSAGE_ALERT = { title: "AgentSwitch", body: "有新消息", sound: "default" } as const;
const RESULT_ALERT = { title: "AgentSwitch", body: "有新结果", sound: "default" } as const;

/** What matters on a card, each by what makes it new (review #2030; nothing that counts the time): a terminal by its
 *  turn, one waiting by what it asks, how many work and wait, a turn's end by when. */
function marks(snap: LiveSnapshot, state: PushState | null): Set<string> {
  if (!state) return new Set();
  const rows = new Map(snap.rows.filter((r) => !r.node).map((r) => [r.id, r] as const));
  return new Set([
    ...state.rows.map((r) => r.needsYou ? `w ${r.id} ${rows.get(r.id)?.ask?.id ?? r.startedAt}` : `t ${r.id} ${r.startedAt}`),
    `n ${state.running} ${state.waiting}`,
    ...(state.ended ?? []).map((e) => `e ${e.id} ${e.at}`),
  ]);
}

/** A Live Activity's push: `update` or `end` of the card the phone has. `alert`: an update the island expands for (and a
 *  lit lock screen shows). */
function livePush(key: Buffer, event: "update" | "end", state: PushState, now: number, priority: 5 | 10, alert?: object): { readonly priority: 5 | 10; readonly payload: object } {
  const s = Math.floor(now / 1000);
  const aps: Record<string, unknown> = { event, timestamp: s, "content-state": seal(key, "live", JSON.stringify(state)) };
  if (event === "end") aps["dismissal-date"] = s;
  else aps["stale-date"] = s + STALE_S;
  if (alert && event === "update") aps.alert = alert;
  return { priority, payload: { aps } };
}

/** The state for this phone, cut until its push fits in Apple's 4 KB; null when there is nothing to show, undefined
 *  when no cut fits. */
function fit(key: Buffer, snap: LiveSnapshot, t: PushTarget, now: number, message: string | null = null, result: string | null = null): { readonly state: PushState; readonly push: (priority: 5 | 10, alert?: object) => { readonly priority: 5 | 10; readonly payload: object } } | null | undefined {
  for (const budget of BUDGETS) {
    const state = liveState(snap, t.look, budget, message, result);
    if (!state) return null;
    const make = (priority: 5 | 10, alert?: object) => livePush(key, "update", state, now, priority, alert);
    // Room kept for the alert an update may carry.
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
