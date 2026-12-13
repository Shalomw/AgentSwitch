import { mkdtempSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { describe, expect, it } from "vitest";
import { RoomDelivery } from "../src/rooms/delivery.js";
import type { SeatLive } from "../src/rooms/state.js";
import { RoomStore } from "../src/rooms/store.js";

const was = (name: string) => ({ agent: "claude-code", name, cwd: `/work/${name}`, model: "fable", profile: null });

describe("the name the user goes by (user #591: \"You\" 要支持改名)", () => {
  it("is one for every room, kept; the handle stays you; @name reaches the user; agents are told it", () => {
    const home = mkdtempSync(join(tmpdir(), "as-uname-"));
    const store = new RoomStore(home, () => Date.now());
    const room = store.create({ name: "r" });
    store.seat(room.id, { terminal: "t1", was: was("web") });
    expect(store.userName()).toBeNull();
    expect(store.setUserName("  Ada  Lane ")).toBe("Ada Lane");
    expect(new RoomStore(home, () => Date.now()).userName()).toBe("Ada Lane");
    expect(store.userHandle()).toBe("ada-lane");
    // A session writing @ada-lane addresses the user.
    expect(store.post(room.id, { from: "web", text: "@ada-lane 好了" }).to).toEqual(["you"]);
    const seat = (terminal: string): SeatLive | null => ({ state: "busy", card: { agent: "claude-code", name: terminal, cwd: "/w", model: null, profile: null, mode: "default", node: null } });
    const delivery = new RoomDelivery({ store, seat });
    const m = store.post(room.id, { from: "you", text: "@web 看下" });
    expect(delivery.envelope(store.get(room.id), m, store.get(room.id).seats.find((s) => s.handle === "web")!)).toContain("From: @you (the user, Ada Lane)");
    // Refused: too long, odd characters, a reserved word; blank is "You" again.
    expect(() => store.setUserName("x".repeat(30))).toThrow(/最多/);
    expect(() => store.setUserName("a@b")).toThrow(/只能/);
    expect(() => store.setUserName("All")).toThrow(/保留/);
    expect(store.setUserName("")).toBeNull();
    expect(store.userName()).toBeNull();
  });

  it("does not take a member's name: a seat called so keeps it", () => {
    const store = new RoomStore(mkdtempSync(join(tmpdir(), "as-uname-")), () => Date.now());
    const room = store.create({ name: "r" });
    store.seat(room.id, { terminal: "t1", was: was("web") });
    store.seat(room.id, { terminal: "t2", was: was("ada") });
    store.setUserName("Ada");
    expect(store.post(room.id, { from: "web", text: "@ada 看下" }).to).toEqual(["ada"]);
  });
});
