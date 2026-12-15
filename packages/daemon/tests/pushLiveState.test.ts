/** The iPhone's Live Activity state made here to be pushed (src/push/liveState.ts): what the phone's LiveSummary makes
 *  of the same snapshot — the rows and rooms it shows, the limits, the faces and the pictures' names (checked against
 *  Swift's own hash), dates as Swift writes them, and a state over the budget cut down as the phone cuts it. */

import { describe, expect, it } from "vitest";
import type { LiveEnd, LiveRoom, LiveRow, LiveSnapshot } from "../src/api/live.js";
import { avatar, clip, liveState, pictureName, stateBytes, swiftDate } from "../src/push/liveState.js";

const NOW = Date.UTC(2026, 11, 14, 8, 0, 0);
const FACE = { rows: ["#.#.#", ".###.", "##.##", ".###.", "#.#.#"], color: 3 };

function row(id: string, over: Partial<LiveRow> = {}): LiveRow {
  return { id, kind: "terminal", title: `term ${id}`, step: "运行 npm test", doing: "Run", model: "Codex", agent: "codex", startedAt: NOW - 60_000, needsYou: false, ask: null, ...over };
}
function room(id: string, over: Partial<LiveRoom> = {}): LiveRoom {
  return { id, name: `room ${id}`, unread: 1, forYou: false, questions: 0, working: 0, last: { seq: 1, from: "lead", text: "hello", at: NOW - 1000, toYou: false, face: FACE, avatar: null },
    faces: [{ handle: "lead", face: FACE, avatar: null, working: true }], ...over };
}
function snap(rows: LiveRow[], rooms: LiveRoom[] = [], ended: LiveEnd[] = []): LiveSnapshot {
  return { rows, running: rows.filter((r) => !r.needsYou).length, waiting: rows.filter((r) => r.needsYou).length, ended, open: rows.length, now: NOW, rooms };
}
function end(id: string, ago: number, over: Partial<LiveEnd> = {}): LiveEnd {
  return { kind: "terminal", id, title: `term ${id}`, line: "改好了，测试都过了", ok: true, at: NOW - ago, ...over };
}

describe("the Live Activity state for a push", () => {
  it("is the first three rows, the counts of all, and the rooms with something going on; dates as Swift writes them", () => {
    const rows = [row("a", { needsYou: true, step: "Bash: npm test", doing: "Allow?" }), row("b"), row("c"), row("d")];
    const quiet = room("q", { unread: 0, last: { seq: 1, from: "lead", text: "old", at: NOW - 3_600_000, toYou: true, face: null, avatar: null }, forYou: true });
    const s = liveState(snap(rows, [room("r1"), quiet, room("r2", { working: 2 })]))!;
    expect(s.rows.map((r) => r.id)).toEqual(["a", "b", "c"]);
    expect([s.running, s.waiting]).toEqual([3, 1]);
    expect(s.rooms!.map((r) => r.id)).toEqual(["r1", "r2"]);
    expect(s.rows[0]).toEqual({ id: "a", title: "term a", step: "Bash: npm test", model: "Codex", startedAt: swiftDate(NOW - 60_000), needsYou: true, doing: "Allow?" });
    expect(swiftDate(Date.UTC(2001, 0, 1))).toBe(0);
    expect(s.rooms![0]!.last).toEqual({ from: "lead", text: "hello", at: swiftDate(NOW - 1000), face: { h: "l", b: avatar("lead", FACE, null, { classic: false, drawn: new Set(), shorter: 0 }, true).b, c: 3 } });
    expect("classic" in s).toBe(false);
    expect(liveState(snap([]))).toBeNull();
    expect(liveState(snap([], [room("r", { unread: 0 })]))).toBeNull();
  });

  it("a member at work for a room is the room's line, not a row; the user's own and one waiting for the user are rows; those at work counted as listed (user #2235)", () => {
    const rows = [row("w", { needsYou: true, doing: "Allow?", forRoom: "r1" }), row("own"), row("byRoom", { forRoom: "r1" }), row("other", { forRoom: "r2" })];
    const s = liveState(snap(rows, [room("r1", { working: 2 })]))!;
    expect(s.rows.map((r) => r.id)).toEqual(["w", "own"]);
    expect([s.running, s.waiting]).toEqual([1, 1]);
    expect(s.rooms).toEqual([expect.objectContaining({ id: "r1", working: 2 })]);
    // Only a room's work going on: no row, nothing counted at work — the turns ended still on the card.
    const only = liveState(snap([row("byRoom", { forRoom: "r1" })], [room("r1", { working: 1 })], [end("own", 1_000)]))!;
    expect([only.rows, only.running, only.ended?.map((e) => e.id)]).toEqual([[], 0, ["own"]]);
    expect(liveState(snap([row("byRoom", { forRoom: "r1" })]))).toBeNull();
  });

  it("other nodes' rows and rooms are not this node's to push", () => {
    const s = liveState(snap([row("a", { node: { id: "n2", name: "other" } }), row("b")], [room("r", { node: { id: "n2", name: "other" } })]))!;
    expect(s.rows.map((r) => r.id)).toEqual(["b"]);
    expect(s.rooms).toBeUndefined();
  });

  it("a face is its 25 bits and colour; none, the handle's letter on the colour its handle picks; the user says no face", () => {
    const look = { classic: false, drawn: new Set<string>(), shorter: 0 };
    expect(avatar("lead", FACE, null, look, false)).toEqual({ h: "lead", b: 22_506_965, c: 3 });
    // Swift: "lead".unicodeScalars summed % 10 = 6 (checked with swift).
    expect(avatar("lead", null, null, look, true)).toEqual({ h: "l", c: 6 });
    const s = liveState(snap([], [room("r", { last: { seq: 1, from: "you", text: "hi", at: NOW, toYou: false, face: null, avatar: null } })]))!;
    expect(s.rooms![0]!.last).toEqual({ from: "you", text: "hi", at: swiftDate(NOW) });
  });

  it("names a member's picture only where the phone has drawn it; its names are Swift's (FNV-1a, checked with swift)", () => {
    expect(pictureName("x", null, { pixel: { kind: "face", rows: FACE.rows, color: 3 }, classic: null }, false)).toBe("615cc1ef4617");
    expect(pictureName("x", null, { pixel: null, classic: { kind: "emoji", emoji: "🦊", bg: 4 } }, true)).toBe("74a273e7226a");
    expect(pictureName("ab", null, null, true)).toBe("140034c874a6");
    expect(pictureName("you", null, null, false)).toBe("3ee9d7850ef2");
    expect(pictureName("x", null, { pixel: { kind: "grid", id: "g", palette: ["ff0000", "00ff00"], rows: ["0.1", "1.0"] }, classic: null }, false)).toBe("3180d12ac3c4");
    const seated = row("a", { seat: { room: "r", roomName: "AgentSwitch 开发组", handle: "lead", face: FACE, avatar: null } });
    const pic = pictureName("lead", FACE, null, false);
    expect(liveState(snap([seated]))!.rows[0]!.seat).toEqual({ room: "r", roomName: "AgentSwit…", face: { h: "lead", b: avatar("lead", FACE, null, { classic: false, drawn: new Set(), shorter: 0 }, false).b, c: 3 } });
    expect(liveState(snap([seated]), { pictures: [pic] })!.rows[0]!.seat!.face.p).toBe(pic);
    const classic = liveState(snap([seated]), { classic: true, pictures: [pictureName("lead", FACE, null, true)] })!;
    expect(classic.classic).toBe(true);
    expect(classic.rows[0]!.seat!.face.p).toBe(pictureName("lead", FACE, null, true));
  });

  it("clips as the phone does: control characters out, a line break a space, an ellipsis, three bytes a character on average", () => {
    expect(clip("  a\nb\u0007c  ", 10)).toBe("a bc");
    expect(clip("abcdefghij", 5)).toBe("abcd…");
    expect(clip("👨‍👩‍👧‍👦👨‍👩‍👧‍👦", 2)).toBe("…");
    expect(clip("中文中文", 4)).toBe("中文中文");
    expect(clip("a enc:v1:AAAAAAAAAAAAAAAAAAAA b", 60)).toBe("a enc:v1:AAAAAAAAAAAAAAAAAAAA b");
  });

  it("the turns ended in the last minute, while nothing is at work or waits: this node's, three at most, as listed (user #2012)", () => {
    const ends = [end("a", 1_000), end("b", 59_999, { ok: false, line: "出错了" }), end("o", 2_000, { node: { id: "n2", name: "other" } }), end("c", 60_000), end("d", 60_001), end("e", 3_000)];
    expect(liveState(snap([], [], ends))).toEqual({
      rows: [], running: 0, waiting: 0,
      ended: [
        { id: "a", title: "term a", line: "改好了，测试都过了", ok: true, at: swiftDate(NOW - 1_000) },
        { id: "b", title: "term b", line: "出错了", ok: false, at: swiftDate(NOW - 59_999) },
        { id: "c", title: "term c", line: "改好了，测试都过了", ok: true, at: swiftDate(NOW - 60_000) },
      ],
    });
    expect(liveState(snap([], [], [end("d", 60_001)]))).toBeNull();
    expect(liveState(snap([row("x")], [], ends))!.ended).toBeUndefined();
    expect(liveState(snap([], [room("r")], ends))).toMatchObject({ rooms: [{ id: "r" }], ended: [{ id: "a" }, { id: "b" }, { id: "c" }] });
  });

  it("a turn's end on show by itself, as a message is: the rooms their counts under it; not while a terminal waits, nor with a message (user #2012)", () => {
    const ends = [end("a", 1_000, { line: "x".repeat(200) })];
    const s = liveState(snap([row("b")], [room("r")], ends), {}, 3_500, null, "a")!;
    expect(s.result).toEqual({ id: "a", title: "term a", line: `${"x".repeat(99)}…`, ok: true, at: swiftDate(NOW - 1_000) });
    expect(s.rows.map((r) => r.id)).toEqual(["b"]);
    expect(s.rooms).toEqual([{ id: "r", name: "", unread: 1, forYou: false, questions: 0, working: 0, faces: [] }]);
    expect(liveState(snap([row("b")], [], ends), {}, 3_500, null, "nobody")!.result).toBeUndefined();
    expect(liveState(snap([row("b", { needsYou: true })], [], ends), {}, 3_500, null, "a")!.result).toBeUndefined();
    expect(liveState(snap([], [room("r")], ends), {}, 3_500, "r", "a")).toMatchObject({ message: { id: "r" } });
    expect(liveState(snap([], [room("r")], ends), {}, 3_500, "r", "a")!.result).toBeUndefined();
    // Nothing but the end on show still makes a card.
    expect(liveState(snap([], [], [end("a", 1_000)]), {}, 3_500, null, "a")).toMatchObject({ result: { id: "a" }, ended: [{ id: "a" }] });
  });

  it("over the budget, the turns ended go as the rows do: their words first, then one at a time; what is on show goes at the least", () => {
    const ends = [end("a", 1_000, { title: "t".repeat(40), line: "l".repeat(90) }), end("b", 2_000, { line: "l".repeat(90) }), end("c", 3_000, { line: "l".repeat(90) })];
    const least = liveState(snap([], [room("r")], ends), {}, 300, null, "a")!;
    expect(least.result).toBeUndefined();
    expect(stateBytes(least)).toBeLessThanOrEqual(300);
    expect((least.ended ?? []).every((e) => e.line === "")).toBe(true);
    const at = (budget: number) => liveState(snap([], [], ends), {}, budget)!.ended!.map((e) => [e.title, e.line.length]);
    expect(at(400)).toEqual([[`${"t".repeat(13)}…`, 30], ["term b", 30], ["term c", 30]]);
    expect(at(330)).toEqual([[`${"t".repeat(6)}…`, 15], ["term b", 15], ["term c", 15]]);
    expect(at(260)).toEqual([["ttt…", 0], ["ter…", 0], ["ter…", 0]]);
    expect(at(220)).toEqual([["ttt…", 0], ["ter…", 0]]);
    expect(at(150)).toEqual([["ttt…", 0]]);
  });

  it("over the budget: without the pictures' names first, then shorter texts, then bare, then fewer rows and rooms", () => {
    const long = "很长的说明".repeat(30);
    const rows = [0, 1, 2].map((i) => row(`r${i}`, { title: long, step: long, seat: { room: "x", roomName: long, handle: "lead", face: FACE, avatar: null } }));
    const rooms = [0, 1, 2].map((i) => room(`m${i}`, { name: long, last: { seq: 1, from: "lead", text: long, at: NOW, toYou: false, face: FACE, avatar: null } }));
    const pic = pictureName("lead", FACE, null, false);
    const full = liveState(snap(rows, rooms), { pictures: [pic] }, 100_000)!;
    expect(full.rows[0]!.seat!.face.p).toBe(pic);
    const fit = liveState(snap(rows, rooms), { pictures: [pic] }, 2_000)!;
    expect(stateBytes(fit)).toBeLessThanOrEqual(2_000);
    expect(fit.rows[0]!.seat!.face.p).toBeUndefined();
    expect(fit.rows).toHaveLength(3);
    const least = liveState(snap(rows, rooms), {}, 300)!;
    expect(stateBytes(least)).toBeLessThanOrEqual(300);
    expect(least.rows.every((r) => r.step === "")).toBe(true);
    expect(liveState(snap(rows, rooms))!.rows).toHaveLength(3);
    expect(stateBytes(liveState(snap(rows, rooms))!)).toBeLessThanOrEqual(3_500);
  });
});
