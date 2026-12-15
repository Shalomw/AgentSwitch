/** The iPhone's Live Activity state, made here to be pushed (docs/push-v0.md): what the phone's own
 *  `LiveSummary.state` (packages/ios-app, AgentSwitchKit) makes of the same terminals and rooms, in the JSON its
 *  `LiveState` decodes — so a card updated by a push reads as one the app updated. From this node's `GET /live` (whose
 *  rows follow the phone's rules already); the phone's look (classic, the pictures it has drawn) is what it told
 *  (`POST /push/register`). A room's message for the user on show by itself (`message`) is the Mac's pick when it pushes
 *  one to the island in place of a notification (user #1941); the phone picks its own while it runs.
 *
 *  Kept in step with LiveSummary.swift: the limits, the faces, the pictures' names, the budget and how a state over it
 *  is cut down. */

import type { Avatar } from "../rooms/avatars.js";
import type { Face } from "../rooms/face.js";

/** `GET /live` (api/live.ts) as far as the card and the notifications read it. */
export type LiveRow = {
  readonly node?: unknown; readonly id: string; readonly kind: string; readonly title: string; readonly step: string; readonly doing: string;
  readonly model: string | null; readonly agent: string | null; readonly startedAt: number; readonly needsYou: boolean;
  readonly ask: { readonly id: string } | null;
  readonly seat?: { readonly room: string; readonly roomName: string; readonly handle: string; readonly face: Face | null; readonly avatar: Avatar | null };
};
export type LiveRoom = {
  readonly node?: unknown; readonly id: string; readonly name: string; readonly unread: number; readonly forYou: boolean;
  readonly questions: number; readonly working: number;
  readonly last: { readonly seq?: number; readonly from: string; readonly text: string; readonly at: number; readonly face: Face | null; readonly avatar: Avatar | null } | null;
  readonly faces: readonly { readonly handle: string; readonly face: Face | null; readonly avatar: Avatar | null }[];
};
export type LiveSnapshot = { readonly rows: readonly LiveRow[]; readonly running: number; readonly waiting: number; readonly now: number; readonly rooms?: readonly LiveRoom[] };

export const MAX_ROWS = 3;
export const MAX_ROOMS = 3;
const ROOM_FACES = 4;
const TITLE = 28, STEP = 60, NAME = 20, TAG = 10, HANDLE = 12, LAST = 40, MESSAGE = 100;
/** A room keeps its place for a message to the user this long once nothing else does (LiveFeed `forYouFor`). */
const FOR_YOU_MS = 30 * 60_000;
/** The phone keeps a state to 3800 bytes; a push carries it inside `aps` (Apple takes 4096 in all), and Swift writes a
 *  few characters longer (`\/`): a little less here. */
export const PUSH_STATE_BYTES = 3_500;
/** Swift's `Date` in JSON: seconds since 2001-01-01. */
const SWIFT_EPOCH_S = 978_307_200;
const YOU = "you";

export type PushAvatar = { readonly h: string; readonly b?: number; readonly c: number; readonly p?: string };
export type PushSeat = { readonly room: string; readonly roomName: string; readonly face: PushAvatar };
export type PushRow = {
  readonly id: string; readonly title: string; readonly step: string; readonly model?: string; readonly startedAt: number;
  readonly needsYou: boolean; readonly doing?: string; readonly seat?: PushSeat;
};
export type PushSaid = { readonly from: string; readonly text: string; readonly at: number; readonly face?: PushAvatar };
export type PushRoom = {
  readonly id: string; readonly name: string; readonly unread: number; readonly forYou: boolean; readonly questions: number;
  readonly working: number; readonly last?: PushSaid; readonly faces: readonly PushAvatar[];
};
export type PushState = {
  readonly rows: readonly PushRow[]; readonly running: number; readonly waiting: number;
  readonly classic?: true; readonly rooms?: readonly PushRoom[];
  /** A room's new message for the user on show by itself: the rooms under it are their counts only. */
  readonly message?: PushRoom;
};

export type PhoneLook = { readonly classic?: boolean; readonly pictures?: readonly string[] };

type Look = { readonly classic: boolean; drawn: ReadonlySet<string>; shorter: number };

export const swiftDate = (ms: number): number => ms / 1000 - SWIFT_EPOCH_S;
export const stateBytes = (s: PushState): number => Buffer.byteLength(JSON.stringify(s), "utf8");

/** The state for this node's snapshot in the phone's look; null when nothing is at work, waits, or goes on in a room
 *  (the phone then ends its card). `budget`: bytes at most. `message`: the room whose new message for the user is on
 *  show by itself — not while a terminal waits for the user. */
export function liveState(snap: LiveSnapshot, phone: PhoneLook = {}, budget = PUSH_STATE_BYTES, message: string | null = null): PushState | null {
  const look: Look = { classic: phone.classic === true, drawn: new Set(phone.pictures ?? []), shorter: 0 };
  for (;;) {
    const state = made(snap, look, message);
    if (!state) return null;
    if (stateBytes(state) <= budget) return state;
    if (look.shorter >= 3) {
      // At its least the rooms are named again (under a message they were counts only); the message goes.
      let least = bare(state.message ? made(snap, look, null) ?? state : state);
      while (stateBytes(least) > budget && (least.rows.length || least.rooms?.length)) {
        const rooms = least.rooms ?? [];
        least = rooms.length >= least.rows.length && rooms.length
          ? withRooms({ rows: least.rows, running: least.running, waiting: least.waiting, ...(look.classic ? { classic: true as const } : {}) }, rooms.slice(0, -1))
          : withRooms({ rows: least.rows.slice(0, -1), running: least.running, waiting: least.waiting, ...(look.classic ? { classic: true as const } : {}) }, rooms);
      }
      return least;
    }
    if (look.drawn.size) look.drawn = new Set();
    else look.shorter += 1;
  }
}

function withRooms(s: PushState, rooms: readonly PushRoom[]): PushState {
  const { rooms: _, ...rest } = s;
  return rooms.length ? { ...rest, rooms } : rest;
}

/** The least a state says: each terminal's name and whether it waits, each room's counts. */
function bare(s: PushState): PushState {
  return withRooms(
    { rows: s.rows.map((r) => ({ id: r.id, title: r.title, step: "", startedAt: r.startedAt, needsYou: r.needsYou })), running: s.running, waiting: s.waiting, ...(s.classic ? { classic: true as const } : {}) },
    (s.rooms ?? []).map((r) => ({ id: r.id, name: r.name, unread: r.unread, forYou: r.forYou, questions: r.questions, working: r.working, faces: [] })),
  );
}

function made(snap: LiveSnapshot, look: Look, message: string | null): PushState | null {
  const own = snap.rows.filter((r) => !r.node && r.kind === "terminal");
  const said = message === null ? undefined : (snap.rooms ?? []).find((r) => r.id === message);
  const shown = snap.waiting === 0 && said ? room(said, look, MESSAGE) : undefined;
  // Under a message on show only the rooms' counts are drawn: what they said waits for the next update.
  const rooms = (snap.rooms ?? []).filter((r) => !r.node && onIsland(r, snap.now)).slice(0, MAX_ROOMS).map((r) => shown ? counts(r) : room(r, look, LAST));
  if (!own.length && !rooms.length && !shown) return null;
  const state = withRooms(
    { rows: own.slice(0, MAX_ROWS).map((r) => row(r, look)), running: snap.running, waiting: snap.waiting, ...(look.classic ? { classic: true as const } : {}) },
    rooms,
  );
  return shown ? { ...state, message: shown } : state;
}

/** A room under a message on show: its counts only. */
function counts(r: LiveRoom): PushRoom {
  return { id: r.id, name: "", unread: r.unread, forYou: r.forYou, questions: r.questions, working: r.working, faces: [] };
}

/** LiveFeed.Room `onIsland`: a question for the user, members at work, something unread, or a message for the user
 *  lately. */
function onIsland(r: LiveRoom, now: number): boolean {
  return r.questions > 0 || r.working > 0 || r.unread > 0 || (r.forYou && now - (r.last?.at ?? -Infinity) < FOR_YOU_MS);
}

const chars = (look: Look, limit: number): number => Math.max(4, limit >> look.shorter);

function row(r: LiveRow, look: Look): PushRow {
  return {
    id: r.id, title: clip(r.title, chars(look, TITLE)), step: clip(r.step, chars(look, STEP)),
    ...(r.agent ? { model: harnessName(r.agent) } : r.model ? { model: r.model } : {}),
    startedAt: swiftDate(r.startedAt), needsYou: r.needsYou,
    ...(r.doing ? { doing: r.doing } : {}),
    ...(r.seat ? { seat: { room: r.seat.room, roomName: clip(r.seat.roomName, chars(look, TAG)), face: avatar(r.seat.handle, r.seat.face, r.seat.avatar, look, false) } } : {}),
  };
}

/** A room with what it said last in `text` characters at most (shorter as the look is). */
function room(r: LiveRoom, look: Look, text: number): PushRoom {
  const last = r.last;
  return {
    id: r.id, name: clip(r.name, chars(look, NAME)), unread: r.unread, forYou: r.forYou, questions: r.questions, working: r.working,
    ...(last ? { last: {
      from: clip(last.from, chars(look, HANDLE)), text: clip(readable(last.text), chars(look, text)), at: swiftDate(last.at),
      ...(last.from === YOU ? {} : { face: avatar(last.from, last.face, last.avatar, look, true) }),
    } } : {}),
    faces: r.faces.slice(0, ROOM_FACES).map((f) => avatar(f.handle, f.face, f.avatar, look, true)),
  };
}

/** ModelName `harness`: the agent as the phone names it — one it does not know, by its id with the first letter
 *  upper case. */
export function harnessName(id: string): string {
  const known: Readonly<Record<string, string>> = {
    "claude-code": "Claude Code", codex: "Codex", opencode: "OpenCode", pi: "pi", grok: "Grok", agy: "Antigravity", echo: "Echo",
  };
  return known[id] ?? (id.slice(0, 1).toUpperCase() + id.slice(1));
}

/** A face as 25 bits and its colour; a member without one, its letter on the colour its handle picks; the picture the
 *  phone drew of it, named when the phone has it. `letter`: the handle's first letter only. */
export function avatar(handle: string, face: Face | null, chosen: Avatar | null, look: Pick<Look, "classic" | "drawn" | "shorter">, letter: boolean): PushAvatar {
  const name = letter ? (graphemes(handle)[0] ?? "") : clip(handle, chars(look as Look, HANDLE));
  const pic = pictureName(handle, face, chosen, look.classic);
  const p = look.drawn.has(pic) ? { p: pic } : {};
  const drawn = !look.classic && chosen?.pixel?.kind === "face" ? { rows: chosen.pixel.rows, color: chosen.pixel.color } : face;
  if (!drawn) return { h: name, c: [...handle].reduce((n, ch) => n + ch.codePointAt(0)!, 0) % 10, ...p };
  let bits = 0;
  drawn.rows.forEach((line, y) => { [...line].forEach((cell, x) => { if (cell === "#" && x < 5 && y < 5) bits |= 1 << (y * 5 + x); }); });
  return { h: name, b: bits, c: drawn.color, ...p };
}

/** The name of the picture the phone draws of a member in this look (LiveSummary `picture`, LivePictures `name`). */
export function pictureName(handle: string, face: Face | null, chosen: Avatar | null, classic: boolean): string {
  let what: string;
  if (classic) {
    if (chosen?.classic) what = `c|${chosen.classic.emoji}|${chosen.classic.bg}`;
    else if (handle === YOU) what = "y|c";
    else what = `i|${initials(handle)}|${face?.color ?? -1}`;
  } else {
    const px = chosen?.pixel;
    if (px?.kind === "grid") what = `g|${px.palette.join(",")}|${px.rows.join("/")}`;
    else if (px?.kind === "face") what = `f|${px.color}|${px.rows.join("/")}`;
    else what = handle === YOU ? "y|p" : `f|${face?.color ?? -1}|${face?.rows.join("/") ?? "-"}`;
  }
  return fnv1a(`v3|${what}`);
}

/** FNV-1a, 64 bits, as 16 hex digits, the first 12. */
function fnv1a(text: string): string {
  let hash = 0xcbf29ce484222325n;
  for (const byte of Buffer.from(text, "utf8")) hash = BigInt.asUintN(64, (hash ^ BigInt(byte)) * 0x100000001b3n);
  return hash.toString(16).padStart(16, "0").slice(0, 12);
}

/** RoomAvatar `initials`: the first two letters or digits of the handle (the handle's own first two without any),
 *  upper case. */
function initials(handle: string): string {
  const all = graphemes(handle);
  const letters = all.filter((g) => /^[\p{L}\p{N}]/u.test(g));
  return (letters.length ? letters : all).slice(0, 2).join("").toUpperCase();
}

const segmenter = new Intl.Segmenter(undefined, { granularity: "grapheme" });
const graphemes = (text: string): string[] => [...segmenter.segment(text)].map((s) => s.segment);

/** MessageDisplay `readable`: the sealer's legend cut off, a ciphertext shown as a lock. */
export function readable(text: string): string {
  const at = text.indexOf("\n\n[AgentSwitch sealed the credentials");
  return (at >= 0 ? text.slice(0, at) : text).replace(/enc:v1:[A-Za-z0-9_-]{16,}={0,2}/g, "🔒密文");
}

/** LiveSummary `clip`: no control characters (a line break or a tab a space), at most `limit` characters, and at most
 *  three bytes each on average. */
export function clip(text: string, limit: number): string {
  // eslint-disable-next-line no-control-regex
  const spaced = text.replace(/[\n\t\r]/g, " ").replace(/\p{Cc}/gu, "");
  const one = spaced.replace(/^[ \t]+|[ \t]+$/g, "");
  const all = graphemes(one);
  const cut = all.length > limit ? `${all.slice(0, limit - 1).join("")}…` : one;
  if (Buffer.byteLength(cut, "utf8") <= limit * 3) return cut;
  let kept = "", bytes = 3;
  for (const g of all) {
    bytes += Buffer.byteLength(g, "utf8");
    if (bytes > limit * 3) break;
    kept += g;
  }
  return `${kept}…`;
}
