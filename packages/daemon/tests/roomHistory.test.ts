import { mkdtempSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { describe, expect, it } from "vitest";
import { RoomDelivery } from "../src/rooms/delivery.js";
import { RoomKit } from "../src/rooms/kit.js";
import type { SeatLive } from "../src/rooms/state.js";
import { RoomStore } from "../src/rooms/store.js";
import { when } from "../src/rooms/when.js";

const was = (name: string) => ({ agent: "claude-code", name, cwd: `/work/${name}`, model: "fable", profile: null });

/** A room of three sessions (lead is an admin) and a clock moved by hand. */
function made() {
  let now = new Date(2026, 11, 13, 9, 0).getTime();
  const store = new RoomStore(mkdtempSync(join(tmpdir(), "as-roomh-")), () => now);
  const room = store.create({ name: "r" });
  store.seat(room.id, { terminal: "t1", was: was("lead"), canAdd: true });
  store.seat(room.id, { terminal: "t2", was: was("web") });
  store.seat(room.id, { terminal: "t3", was: was("mac") });
  const seat = (terminal: string): SeatLive | null => ({ state: "idle", card: { agent: "claude-code", name: terminal, cwd: "/w", model: null, profile: null, mode: "default", node: null } });
  const kit = new RoomKit({ store, seat, delivery: new RoomDelivery({ store, seat }) });
  const at = (h: number, m: number) => { now = new Date(2026, 11, 13, h, m).getTime(); };
  return { store, room, kit, at };
}

describe("answering one's own message (user #554)", () => {
  it("goes to whom the first was for and the admins, not to nobody", () => {
    const { store, room } = made();
    store.post(room.id, { from: "you", text: "@web 看一下登录页" });
    const again = store.post(room.id, { from: "you", text: "补充：是跳转的问题", replyTo: 1 });
    expect(new Set(again.to)).toEqual(new Set(["web", "lead"]));
    // Naming someone still sends it to that one alone.
    expect(store.post(room.id, { from: "you", text: "@mac 你也看看", replyTo: 1 }).to).toEqual(["mac"]);
    // A session answering itself goes on to whom its first was for.
    store.post(room.id, { from: "web", text: "@mac 接口变了" });
    expect(store.post(room.id, { from: "web", text: "还有一处", replyTo: 4 }).to).toEqual(["mac"]);
  });
});

describe("reading a room's history narrowed (user #554)", () => {
  it("finds by member, time, words and answers together, and counts what answers each message", () => {
    const { store, room, at } = made();
    at(9, 0); store.post(room.id, { from: "you", text: "@web 登录跳转坏了" });
    at(9, 30); store.post(room.id, { from: "web", text: "查到了，是回调地址", replyTo: 1 });
    at(10, 0); store.post(room.id, { from: "lead", text: "回调地址我来改", replyTo: 2 });
    at(11, 0); store.post(room.id, { from: "web", text: "复测通过", replyTo: 2 });
    at(12, 0); store.post(room.id, { from: "web", text: "下午再看别的" });
    const t = (h: number, m = 0) => new Date(2026, 11, 13, h, m).getTime();
    expect(store.find(room.id, { from: "web" }, 10).messages.map((m) => m.seq)).toEqual([2, 4, 5]);
    expect(store.find(room.id, { from: "web", since: t(9, 15), until: t(11) }, 10).messages.map((m) => m.seq)).toEqual([2, 4]);
    // #2, #3 and #4 are one conversation that begins at #1 (user #1497): asked for any of it, it is all of it.
    expect(store.find(room.id, { replyTo: 2 }, 10).messages.map((m) => m.seq)).toEqual([2, 3, 4]);
    expect(store.find(room.id, { words: "回调地址", from: "lead" }, 10).messages.map((m) => m.seq)).toEqual([3]);
    expect(store.find(room.id, { words: "复测" }, 10).messages.map((m) => m.seq)).toEqual([4]);
    const page = store.find(room.id, {}, 2);
    expect(page.messages.map((m) => m.seq)).toEqual([4, 5]);
    expect(page.total).toBe(5);
    expect(Object.fromEntries(store.replyCounts(room.id, [1, 2, 3]))).toEqual({ 1: 3 });
  });

  it("room_read takes since, until and replies, and every line says what it answers and how many answer it", async () => {
    const { store, room, kit, at } = made();
    at(9, 0); store.post(room.id, { from: "you", text: "@web 登录跳转坏了" });
    at(9, 30); store.post(room.id, { from: "web", text: "查到了，是回调地址", replyTo: 1 });
    at(10, 0); store.post(room.id, { from: "lead", text: "回调地址我来改", replyTo: 2 });
    at(11, 0); store.post(room.id, { from: "web", text: "复测通过", replyTo: 2 });

    const replies = (await kit.call("t3", "room_read", { replies: 2 })).text;
    expect(replies).toContain("3 of 3 messages in #1's conversation");
    expect(replies).toContain("Answered: #1 12-13 09:00 @you");
    expect(replies).toContain("#2 12-13 09:30 @web → @you (re #1): 查到了，是回调地址");
    expect(replies).toContain("#3 12-13 10:00 @lead → @web (re #2): 回调地址我来改");
    expect((await kit.call("t3", "room_read", { replies: 1 })).text).toContain("3 of 3 messages answering #1");

    const span = (await kit.call("t3", "room_read", { since: "2026-12-13 09:15", until: "2026-12-13T10:30" })).text;
    expect(span).toContain("2 of 2 messages from 12-13 09:15 until 12-13 10:30");
    expect(span).not.toContain("replies: 2");

    const one = (await kit.call("t3", "room_read", { seq: 2 })).text;
    expect(one).toContain("(said in #1's conversation: room_read { replies: 1 })");
    expect((await kit.call("t3", "room_read", { seq: 1 })).text).toContain("(3 replies to it: room_read { replies: 1 })");
    expect((await kit.call("t3", "room_read", { since: "yesterday-ish" }))).toMatchObject({ isError: true });
  });

  it("says to narrow or hand a long history to a small model", async () => {
    const { store, room, kit } = made();
    for (let i = 0; i < 40; i++) store.post(room.id, { from: "web", text: `第 ${i} 条` });
    const read = (await kit.call("t3", "room_read", { from: "web", limit: 10 })).text;
    expect(read).toContain("10 of 40 messages from @web");
    expect(read).toContain("have a small, cheap subagent read them with these filters and summarize");
  });
});

describe("a time as it is written for room_read", () => {
  const now = new Date(2026, 11, 13, 13, 45).getTime();
  it("reads clocks, days, the room's own stamp, ISO and spans back", () => {
    expect(when("13:40", now)).toBe(new Date(2026, 11, 13, 13, 40).getTime());
    expect(when("23:00", now)).toBe(new Date(2026, 11, 12, 23, 0).getTime());
    expect(when("12-13 09:15", now)).toBe(new Date(2026, 11, 13, 9, 15).getTime());
    expect(when("2026-12-12", now)).toBe(new Date(2026, 11, 12).getTime());
    expect(when("2026-12-12", now, true)).toBe(new Date(2026, 11, 12, 23, 59, 59, 999).getTime());
    expect(when("2h", now)).toBe(now - 2 * 3_600_000);
    expect(when("-30m", now)).toBe(now - 30 * 60_000);
    expect(when(1_700_000_000, now)).toBe(1_700_000_000_000);
    expect(when("soon", now)).toBeUndefined();
  });
});
