/** Settings › Storage (user #1031: 群里的文件和缓存应该有个清理入口; #1034: 历史上的孤儿缓存也要支持删): how much each
 *  room's shared folder holds, and what else this node keeps that may go — caches it can make again or do without, and
 *  what is left over from things that are no more (orphans). Only these fixed places are measured or emptied: nothing
 *  of the vault, the gate, the agents' profiles and records, the browser's sessions or anyone's own folders. Links are
 *  never followed: a link is counted and removed as itself. */

import { lstat, readdir } from "node:fs/promises";
import { rmSync } from "node:fs";
import { join } from "node:path";
import { TERMINAL_ID } from "../terminals/stateFiles.js";

export type StorageKey = "release-update" | "kept-pictures" | "attachments" | "uploads" | "room-folders" | "terminal-files";
export const STORAGE_KEYS: readonly StorageKey[] = ["release-update", "kept-pictures", "attachments", "uploads", "room-folders", "terminal-files"];

/** `cache`: made again when wanted, or only a convenience; `orphan`: left by something that is gone. */
export type StorageGroup = "cache" | "orphan";

export type Measured = { readonly bytes: number; readonly items: number };

export type StoragePlace = {
  readonly key: StorageKey;
  readonly group: StorageGroup;
  readonly label: string;
  /** What going costs, in a line. */
  readonly note: string;
  /** What is there now, by the files in it (`items`: the things the list would name: folders, packages, files). */
  measure(): Promise<Measured>;
  /** Removed; what went. Throws a StorageRefusal when it may not go now. */
  clear(): Promise<Measured>;
};

export class StorageRefusal extends Error {}

export type RoomUsage = { readonly id: string; readonly name: string; readonly bytes: number; readonly files: number };

export type StorageReport = {
  readonly rooms: readonly RoomUsage[];
  readonly places: readonly (Measured & { readonly key: StorageKey; readonly group: StorageGroup; readonly label: string; readonly note: string; readonly busy?: string })[];
};

/** How many entries one measure walks at most: a folder past it is counted so far. */
const MAX_ENTRIES = 200_000;

/** Bytes and files under `path` (itself when it is a file or a link), links not followed. */
export async function sizeOf(path: string, budget = { left: MAX_ENTRIES }): Promise<{ bytes: number; files: number }> {
  let st;
  try { st = await lstat(path); } catch { return { bytes: 0, files: 0 }; }
  if (!st.isDirectory()) return { bytes: st.size, files: 1 };
  let names: string[];
  try { names = await readdir(path); } catch { return { bytes: 0, files: 0 }; }
  let bytes = 0, files = 0;
  for (const name of names) {
    if (--budget.left < 0) break;
    const got = await sizeOf(join(path, name), budget);
    bytes += got.bytes; files += got.files;
  }
  return { bytes, files };
}

/** The folders (or files) directly in `dir` whose names `wanted` says go, as paths. */
async function entries(dir: string, wanted: (name: string) => boolean | Promise<boolean>): Promise<string[]> {
  let names: string[];
  try { names = await readdir(dir); } catch { return []; }
  const out: string[] = [];
  for (const name of names) if (await wanted(name)) out.push(join(dir, name));
  return out;
}

async function measureAll(paths: readonly string[]): Promise<Measured> {
  let bytes = 0;
  for (const p of paths) bytes += (await sizeOf(p)).bytes;
  return { bytes, items: paths.length };
}

/** Each removed whole; what went (one that could not be is not counted). */
async function removeAll(paths: readonly string[]): Promise<Measured> {
  let bytes = 0, items = 0;
  for (const p of paths) {
    const size = (await sizeOf(p)).bytes;
    try { rmSync(p, { recursive: true, force: true }); bytes += size; items += 1; } catch { /* left */ }
  }
  return { bytes, items };
}

export type StorageDeps = {
  readonly home: string;
  /** Whether a release is being downloaded, waits to be installed or is being installed (its files are in use). */
  readonly releaseBusy: () => boolean;
  /** The terminals this service has (any state): what was sent to them and their folders stay. */
  readonly terminalIds: () => ReadonlySet<string>;
  /** `$TMPDIR/agentswitch-attach` (api/terminals.ts `attachDir`). */
  readonly attachRoot: string;
  /** Given each attachment folder before it goes (Codex's record names a picture by its place there). */
  readonly keepPicturesIn?: (folder: string) => void;
  /** The copies of the pictures records name (sessions/pictures.ts), when kept. */
  readonly pictures?: { readonly dir: string; clear(): Measured };
  /** Shared folders no room has any more, and putting them in the Trash (rooms/store.ts `sweep`). */
  readonly orphanRoomFolders?: () => string[];
  readonly sweepRoomFolders?: () => void;
  readonly now?: () => number;
};

/** An upload not sent on within a day was given up on. */
export const STALE_UPLOAD_MS = 24 * 3600_000;
const UPLOAD_ID = /^[0-9a-f-]{12}$/;

export function storagePlaces(d: StorageDeps): StoragePlace[] {
  const now = d.now ?? Date.now;
  const releaseDir = join(d.home, "release-update");
  // The outcome of the last install is said from here: it stays.
  const releaseFiles = (): Promise<string[]> => entries(releaseDir, (name) => name !== "result.json");
  const attachments = (): Promise<string[]> => {
    const live = d.terminalIds();
    return entries(d.attachRoot, (name) => TERMINAL_ID.test(name) && !live.has(name));
  };
  const terminalsDir = join(d.home, "terminals");
  const terminalFiles = (): Promise<string[]> => {
    const live = d.terminalIds();
    // A folder with meta.json is a terminal held to be taken up again (stateFiles.ts): not an orphan.
    return entries(terminalsDir, async (name) => TERMINAL_ID.test(name) && !live.has(name) && !(await lstat(join(terminalsDir, name, "meta.json")).then(() => true, () => false)));
  };
  const uploadsDir = join(d.home, "uploads");
  const staleUploads = (): Promise<string[]> => entries(uploadsDir, async (name) => {
    if (!UPLOAD_ID.test(name)) return false;
    try { return now() - (await lstat(join(uploadsDir, name))).mtimeMs > STALE_UPLOAD_MS; } catch { return false; }
  });

  const places: StoragePlace[] = [
    {
      key: "release-update", group: "cache", label: "下载的更新包", note: "安装完成后就用不到了；下次更新会重新下载。",
      measure: async () => measureAll(await releaseFiles()),
      clear: async () => {
        if (d.releaseBusy()) throw new StorageRefusal("更新正在下载或等待安装，装好后再清理。");
        return removeAll(await releaseFiles());
      },
    },
  ];
  if (d.pictures) {
    const pictures = d.pictures;
    places.push({
      key: "kept-pictures", group: "cache", label: "会话图片的副本", note: "原图已经不在的旧会话，里面的图片会显示不出来。",
      measure: async () => { const got = await sizeOf(pictures.dir); return { bytes: got.bytes, items: got.files }; },
      clear: async () => pictures.clear(),
    });
  }
  places.push(
    {
      key: "attachments", group: "orphan", label: "已结束终端收到的附件", note: "终端已经不在了，发给它的图片和文件没人再用。",
      measure: async () => measureAll(await attachments()),
      clear: async () => {
        const folders = await attachments();
        for (const folder of folders) { try { d.keepPicturesIn?.(folder); } catch { /* copies are a convenience */ } }
        return removeAll(folders);
      },
    },
    {
      key: "uploads", group: "orphan", label: "没发出去的上传", note: "选了文件但一天内没有发出去。",
      measure: async () => measureAll(await staleUploads()),
      clear: async () => removeAll(await staleUploads()),
    },
    {
      key: "terminal-files", group: "orphan", label: "已结束终端的设置文件", note: "终端已经不在了。",
      measure: async () => measureAll(await terminalFiles()),
      clear: async () => removeAll(await terminalFiles()),
    },
  );
  if (d.orphanRoomFolders && d.sweepRoomFolders) {
    const orphans = d.orphanRoomFolders, sweep = d.sweepRoomFolders;
    places.push({
      key: "room-folders", group: "orphan", label: "已删除群留下的共享文件夹", note: "移到废纸篓，需要时还能从那里找回。",
      measure: async () => measureAll(orphans()),
      clear: async () => {
        const before = orphans();
        const was = await measureAll(before);
        sweep();
        // What went is what was there less what is still there (one the Trash could not take stays).
        const left = orphans();
        const still = await measureAll(left);
        return { bytes: Math.max(0, was.bytes - still.bytes), items: before.filter((p) => !left.includes(p)).length };
      },
    });
  }
  return places;
}
