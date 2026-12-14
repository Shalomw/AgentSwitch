/** Settings › Storage (files/storage.ts, user #1031, #1034): how much each room's shared folder holds, and the caches
 *  and orphans this node keeps, with what may go — for the Mac and the phone alike. */

import type { Hono } from "hono";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { z } from "zod";
import { sizeOf, STORAGE_KEYS, storagePlaces, StorageRefusal, type StorageKey } from "../files/storage.js";
import { parseBody, type ApiDeps } from "./shared.js";

export function mountStorage(app: Hono, deps: ApiDeps, o: { readonly releaseBusy: () => boolean }): void {
  const home = deps.home;
  if (!home) return;
  const rooms = deps.rooms;
  const sessions = deps.sessions;
  const pictures = sessions?.picturesDir;
  const places = storagePlaces({
    home,
    releaseBusy: o.releaseBusy,
    terminalIds: () => new Set((deps.terminals?.host.list() ?? []).map((t) => t.id)),
    attachRoot: deps.terminals?.attachDir ?? join(tmpdir(), "agentswitch-attach"),
    keepPicturesIn: (folder) => sessions?.keepPicturesIn(folder),
    ...(sessions && pictures ? { pictures: { dir: pictures, clear: () => sessions.clearPictures() } } : {}),
    ...(rooms ? { orphanRoomFolders: () => rooms.orphanFolders(), sweepRoomFolders: () => rooms.sweep() } : {}),
  });
  let clearing = false;

  const report = async () => {
    const roomUsage = rooms
      ? await Promise.all(rooms.list().map(async (r) => {
        const got = await sizeOf(rooms.folderPath(r.id));
        return { id: r.id, name: r.name, bytes: got.bytes, files: got.files };
      }))
      : [];
    const measured = await Promise.all(places.map(async (p) => ({
      key: p.key, group: p.group, label: p.label, note: p.note, ...(await p.measure()),
      ...(p.key === "release-update" && o.releaseBusy() ? { busy: "更新正在下载或等待安装" } : {}),
    })));
    return { rooms: roomUsage.sort((a, b) => b.bytes - a.bytes), places: measured };
  };

  app.get("/storage", async (c) => c.json(await report()));

  // One clearing at a time: what one measures, the other is removing.
  app.post("/storage/clear", async (c) => {
    const body = await parseBody(c, z.object({ keys: z.array(z.enum(STORAGE_KEYS as [StorageKey, ...StorageKey[]])).min(1).max(STORAGE_KEYS.length) }));
    if (!body.ok) return c.json({ error: body.error }, 400);
    if (clearing) return c.json({ error: "正在清理，请稍后再试" }, 409);
    clearing = true;
    try {
      const results: { key: StorageKey; bytes: number; items: number; error?: string }[] = [];
      for (const key of new Set(body.data.keys)) {
        const place = places.find((p) => p.key === key);
        if (!place) { results.push({ key, bytes: 0, items: 0, error: "这台节点没有这一项" }); continue; }
        try { results.push({ key, ...(await place.clear()) }); }
        catch (err) { results.push({ key, bytes: 0, items: 0, error: err instanceof StorageRefusal ? err.message : "清理失败" }); }
      }
      return c.json({ results, report: await report() });
    } finally {
      clearing = false;
    }
  });
}
