/** Settings › Storage (files/storage.ts, api/storage.ts; user #1031, #1034): what is measured and what goes — only the
 *  fixed places, links as themselves, what is in use left. */

import { existsSync, mkdirSync, mkdtempSync, readdirSync, realpathSync, rmSync, symlinkSync, utimesSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { Hono } from "hono";
import { afterEach, describe, expect, it } from "vitest";
import { mountRooms } from "../src/api/rooms.js";
import type { ApiDeps } from "../src/api/shared.js";
import { mountStorage } from "../src/api/storage.js";
import { sizeOf, STALE_UPLOAD_MS, storagePlaces, StorageRefusal, type StorageDeps, type StorageKey } from "../src/files/storage.js";
import { RoomStore } from "../src/rooms/store.js";
import { KeptPictures } from "../src/sessions/pictures.js";

const roots: string[] = [];
afterEach(() => { for (const r of roots.splice(0)) rmSync(r, { recursive: true, force: true }); });

function base(): string {
  const dir = realpathSync(mkdtempSync(join(tmpdir(), "as-storage-")));
  roots.push(dir);
  return dir;
}

function file(path: string, bytes: number): void {
  mkdirSync(join(path, ".."), { recursive: true });
  writeFileSync(path, "x".repeat(bytes));
}

function setUp(o: Partial<StorageDeps> = {}) {
  const dir = base();
  const home = join(dir, "home"), attachRoot = join(dir, "attach"), outside = join(dir, "outside");
  file(join(outside, "keep.bin"), 500);
  // A downloaded release, and the outcome of the last install.
  file(join(home, "release-update", "AgentSwitch-mac-arm64.zip"), 100);
  file(join(home, "release-update", "unpack", "AgentSwitch.app", "Contents", "x"), 50);
  file(join(home, "release-update", "result.json"), 7);
  // What was sent to terminals: a live one, an ended one, something that is not a terminal's, a link out.
  file(join(attachRoot, "aaaaaaaa", "a.png"), 10);
  file(join(attachRoot, "bbbbbbbb", "b.png"), 20);
  file(join(attachRoot, "not-an-id", "c.png"), 30);
  symlinkSync(outside, join(attachRoot, "cccccccc"));
  // Uploads: one given up on, one just made, one that is not an upload's.
  file(join(home, "uploads", "0123456789ab", "old.txt"), 40);
  const old = new Date(Date.now() - STALE_UPLOAD_MS - 60_000);
  utimesSync(join(home, "uploads", "0123456789ab"), old, old);
  file(join(home, "uploads", "ba9876543210", "new.txt"), 41);
  file(join(home, "uploads", "README", "x"), 42);
  // Terminals' folders: an ended one, a held one, a live one.
  file(join(home, "terminals", "dddddddd", "settings.json"), 3);
  file(join(home, "terminals", "eeeeeeee", "meta.json"), 4);
  file(join(home, "terminals", "aaaaaaaa", "settings.json"), 5);
  const kept: string[] = [];
  const deps: StorageDeps = {
    home, attachRoot,
    releaseBusy: () => false,
    terminalIds: () => new Set(["aaaaaaaa"]),
    keepPicturesIn: (folder) => { kept.push(folder); },
    ...o,
  };
  const places = storagePlaces(deps);
  const place = (key: StorageKey) => places.find((p) => p.key === key)!;
  return { dir, home, attachRoot, outside, kept, places, place };
}

describe("what may go", () => {
  it("measures a downloaded release without the last install's outcome, and leaves it while an update uses it", async () => {
    let busy = true;
    const { home, place } = setUp({ releaseBusy: () => busy });
    expect(await place("release-update").measure()).toEqual({ bytes: 150, items: 2 });
    await expect(place("release-update").clear()).rejects.toBeInstanceOf(StorageRefusal);
    expect(existsSync(join(home, "release-update", "AgentSwitch-mac-arm64.zip"))).toBe(true);
    busy = false;
    expect(await place("release-update").clear()).toEqual({ bytes: 150, items: 2 });
    expect(readdirSync(join(home, "release-update"))).toEqual(["result.json"]);
  });

  it("removes what was sent to terminals that are gone, keeps the live one's and anything else, and a link goes as itself", async () => {
    const { attachRoot, outside, kept, place } = setUp();
    // The link is counted as itself, not as what it points at.
    const measured = await place("attachments").measure();
    expect(measured.items).toBe(2);
    expect(measured.bytes).toBeLessThan(500);
    const cleared = await place("attachments").clear();
    expect(cleared.items).toBe(2);
    expect(readdirSync(attachRoot).sort()).toEqual(["aaaaaaaa", "not-an-id"]);
    expect(existsSync(join(outside, "keep.bin"))).toBe(true);
    expect(kept.map((k) => k.split("/").pop()).sort()).toEqual(["bbbbbbbb", "cccccccc"]);
  });

  it("removes uploads not sent on within a day, and nothing else there", async () => {
    const { home, place } = setUp();
    expect(await place("uploads").measure()).toEqual({ bytes: 40, items: 1 });
    await place("uploads").clear();
    expect(readdirSync(join(home, "uploads")).sort()).toEqual(["README", "ba9876543210"]);
  });

  it("removes the folders of ended terminals, not a held one's nor a live one's", async () => {
    const { home, place } = setUp();
    expect(await place("terminal-files").measure()).toEqual({ bytes: 3, items: 1 });
    await place("terminal-files").clear();
    expect(readdirSync(join(home, "terminals")).sort()).toEqual(["aaaaaaaa", "eeeeeeee"]);
  });

  it("empties the kept copies of pictures through their keeper", async () => {
    const dir = base();
    file(join(dir, "pictures", "a.png"), 9);
    let cleared = 0;
    const { place } = setUp({ pictures: { dir: join(dir, "pictures"), clear: () => { cleared += 1; return { bytes: 9, items: 1 }; } } });
    expect(await place("kept-pictures").measure()).toEqual({ bytes: 9, items: 1 });
    expect(await place("kept-pictures").clear()).toEqual({ bytes: 9, items: 1 });
    expect(cleared).toBe(1);
  });

  it("has the keeper of pictures empty its folder, and say what went", () => {
    const dir = base();
    file(join(dir, "pictures", "a.png"), 9);
    file(join(dir, "pictures", "b.jpg"), 6);
    const keeper = new KeptPictures(join(dir, "pictures"));
    expect(keeper.clear()).toEqual({ bytes: 15, items: 2 });
    expect(readdirSync(join(dir, "pictures"))).toEqual([]);
    expect(new KeptPictures(join(dir, "missing")).clear()).toEqual({ bytes: 0, items: 0 });
  });

  it("says what of the orphaned shared folders went to the Trash", async () => {
    const dir = base();
    file(join(dir, "room-files", "aaaaaa", "a.txt"), 11);
    file(join(dir, "room-files", "bbbbbb", "b.txt"), 12);
    let orphans = [join(dir, "room-files", "aaaaaa"), join(dir, "room-files", "bbbbbb")];
    const { place } = setUp({
      orphanRoomFolders: () => orphans,
      // One the Trash could not take stays.
      sweepRoomFolders: () => { rmSync(orphans[0]!, { recursive: true }); orphans = [orphans[1]!]; },
    });
    expect(await place("room-folders").measure()).toEqual({ bytes: 23, items: 2 });
    expect(await place("room-folders").clear()).toEqual({ bytes: 11, items: 1 });
  });

  it("counts a link as itself", async () => {
    const dir = base();
    file(join(dir, "big"), 1000);
    symlinkSync(join(dir, "big"), join(dir, "link"));
    expect((await sizeOf(join(dir, "link"))).bytes).toBeLessThan(1000);
  });
});

describe("a room's shared folder", () => {
  function room() {
    const dir = base();
    const home = join(dir, "home");
    mkdirSync(home);
    const store = new RoomStore(home, () => Date.now());
    const made = store.create({ name: "files" });
    const folder = store.folder(made.id);
    file(join(folder, "a.png"), 10);
    file(join(folder, "shots", "deep", "b.png"), 20);
    file(join(folder, "_room", "README.md"), 5);
    file(join(dir, "outside", "secret.txt"), 30);
    symlinkSync(join(dir, "outside", "secret.txt"), join(folder, "link.txt"));
    symlinkSync(join(dir, "outside"), join(folder, "out"));
    return { dir, store, id: made.id, folder };
  }

  it("deletes the files asked for, and folders left empty by it, nothing else", () => {
    const { dir, store, id, folder } = room();
    const results = store.removeFiles(id, ["a.png", "shots/deep/b.png", "_room/README.md", "link.txt", "out/secret.txt", "../home", "missing.png"]);
    expect(results.map((r) => r.size ?? r.error)).toEqual([10, 20, "房间自己的记录不能在这里删", "不是文件", "bad path", "bad path", "这个文件不在共享文件夹里了"]);
    expect(existsSync(join(folder, "a.png"))).toBe(false);
    expect(existsSync(join(folder, "shots"))).toBe(false);
    expect(existsSync(join(folder, "_room", "README.md"))).toBe(true);
    expect(existsSync(join(dir, "outside", "secret.txt"))).toBe(true);
  });

  it("is deleted from over the API, and the freed bytes said", async () => {
    const { store, id } = room();
    const app = new Hono();
    mountRooms(app, { rooms: store, terminals: { host: { get: () => null, list: () => [] } } } as unknown as ApiDeps);
    const res = await app.request(`/rooms/${id}/files/remove`, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ paths: ["a.png"] }) });
    expect(res.status).toBe(200);
    expect(await res.json()).toMatchObject({ freed: 10, results: [{ path: "a.png", size: 10 }] });
  });
});

describe("over the API", () => {
  it("reports each room and each place, and clears what is asked for", async () => {
    const dir = base();
    const home = join(dir, "home");
    mkdirSync(home);
    const store = new RoomStore(home, () => Date.now());
    const made = store.create({ name: "big" });
    file(join(store.folder(made.id), "a.bin"), 64);
    file(join(home, "release-update", "x.zip"), 100);
    const app = new Hono();
    mountStorage(app, { home, rooms: store, terminals: { host: { list: () => [] }, attachDir: join(dir, "attach") } } as unknown as ApiDeps, { releaseBusy: () => false });
    const report = await (await app.request("/storage")).json() as { rooms: { id: string; bytes: number }[]; places: { key: string; bytes: number }[] };
    expect(report.rooms.find((r) => r.id === made.id)?.bytes).toBeGreaterThanOrEqual(64);
    expect(report.places.find((p) => p.key === "release-update")?.bytes).toBe(100);
    const res = await app.request("/storage/clear", { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ keys: ["release-update"] }) });
    expect(res.status).toBe(200);
    const done = await res.json() as { results: { key: string; bytes: number }[] };
    expect(done.results).toEqual([{ key: "release-update", bytes: 100, items: 1 }]);
    const bad = await app.request("/storage/clear", { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ keys: ["vault"] }) });
    expect(bad.status).toBe(400);
  });
});
