/** The browser engine on disk (docs/browser-v0.md §7.3 引擎目录): Camoufox and, when one newer than the bundled copy was
 *  installed, playwright-core. Each copy in a folder of its own that never changes once it is in use, and one list of
 *  the pair in use (review #1069 §2, §3):
 *
 *    <root>/active.json            which folder of each part is in use and what that copy is; written whole, at once
 *    <root>/camoufox/<folder>/     a copy of the app (and its `installed.json`, for a look)
 *    <root>/playwright/<folder>/   `node_modules/playwright-core` (no entry in the list: the bundled one is used)
 *    <root>/incoming-<part>-<id>/  an update under way: its archive and the copy being unpacked
 *
 *  A pair is switched to by one write of the list: both new copies are in use, or neither is — never a new Camoufox
 *  with the old Playwright. A copy the list no longer names goes: Camoufox's at once (the browsers were stopped for the
 *  switch: nothing runs from it), Playwright's when the service next starts (its code may be loaded in this process).
 *  A new copy is at a new place, so it is loaded anew, not taken from Node's cache of the copy before it at the same
 *  path. What an interrupted update left is cleared when the service starts (`sweep`).
 *
 *  A store from before the list (`<part>/current/` with its own `installed.json`) is read as it is, and gets its list
 *  at the first switch. */

import { lstatSync, mkdirSync, readdirSync, readFileSync, renameSync, rmSync, writeFileSync } from "node:fs";
import { randomBytes } from "node:crypto";
import { join } from "node:path";

export type EnginePart = "camoufox" | "playwright";
export const ENGINE_PARTS: readonly EnginePart[] = ["camoufox", "playwright"];

/** What a copy says of itself. `digest`: of the archive it came from, as published. */
export type Installed = { readonly version: string; readonly digest: string; readonly bytes: number; readonly installedAt: number };

/** A new copy for `switchTo`: the unpacked folder and what it is. */
export type EngineChange = { readonly part: EnginePart; readonly from: string; readonly note: Installed };

/** A folder kept for a part. `installed` null: a copy from before the list that does not say what it is — not in use,
 *  but not taken for leftovers either (review #1144); it goes when the part is switched or removed. */
type Entry = { readonly folder: string; readonly installed: Installed | null };
type Active = Partial<Record<EnginePart, Entry>>;

const LIST = "active.json";
const LEGACY = "current";
const NOTE = "installed.json";
const INCOMING = "incoming-";
const RM = { recursive: true, force: true } as const;
/** A folder name the list may name: its own, under the part's folder, nothing above it. */
const FOLDER = /^[A-Za-z0-9._-]{1,120}$/;

function installedOf(value: unknown): Installed | null {
  const note = value as Partial<Installed> | null;
  if (!note || typeof note.version !== "string" || !note.version) return null;
  return { version: note.version, digest: String(note.digest ?? ""), bytes: Number(note.bytes ?? 0), installedAt: Number(note.installedAt ?? 0) };
}

export class EngineStore {
  constructor(readonly root: string) {}

  /** The pair in use. `null`: what is in use cannot be told — the list is there and cannot be read, or is not as it is
   *  written, or the store from before the list cannot be looked at. Nothing is taken as in use then, nothing is
   *  swept and nothing switched (review #1144). The store from before the list only when there is no list at all. */
  private read(): Active | null {
    let text: string;
    try { text = readFileSync(join(this.root, LIST), "utf8"); } catch (err) {
      return (err as NodeJS.ErrnoException).code === "ENOENT" ? this.legacy() : null;
    }
    let raw: unknown;
    try { raw = JSON.parse(text); } catch { return null; }
    if (!raw || typeof raw !== "object" || Array.isArray(raw)) return null;
    // A key it does not know (a part's name misspelt) is not passed over: that part's copy would be taken for leftovers.
    if (Object.keys(raw).some((key) => !(ENGINE_PARTS as readonly string[]).includes(key))) return null;
    const out: { -readonly [P in EnginePart]?: Entry } = {};
    for (const part of ENGINE_PARTS) {
      const entry = (raw as Record<string, unknown>)[part];
      if (entry === undefined) continue;
      if (!entry || typeof entry !== "object" || Array.isArray(entry)) return null;
      const { folder, installed: note } = entry as { folder?: unknown; installed?: unknown };
      if (typeof folder !== "string" || !FOLDER.test(folder) || folder === "." || folder === "..") return null;
      const installed = note === null ? null : installedOf(note);
      if (note !== null && !installed) return null;
      out[part] = { folder, installed };
    }
    return out;
  }

  private active(): Active {
    return this.read() ?? {};
  }

  /** The store as it was before the list: each part's `current` with its own note. A `current` whose note cannot be
   *  read is kept, as not in use; null when whether there is one cannot be told. */
  private legacy(): Active | null {
    const out: { -readonly [P in EnginePart]?: Entry } = {};
    for (const part of ENGINE_PARTS) {
      try { lstatSync(join(this.root, part, LEGACY)); } catch (err) {
        if ((err as NodeJS.ErrnoException).code === "ENOENT" || (err as NodeJS.ErrnoException).code === "ENOTDIR") continue;
        return null;
      }
      let installed: Installed | null = null;
      try { installed = installedOf(JSON.parse(readFileSync(join(this.root, part, LEGACY, NOTE), "utf8"))); } catch { /* says nothing */ }
      out[part] = { folder: LEGACY, installed };
    }
    return out;
  }

  /** Why nothing may be switched now (the list cannot be read), or null. Asked before an update downloads anything. */
  problem(): string | null {
    return this.read() === null ? `引擎目录的记录读不出来（${join(this.root, LIST)}）。为了不误删在用的版本，没有更新；可以删掉 ${this.root} 后重新下载。` : null;
  }

  /** Where the copy in use is (whether or not there is one). */
  dir(part: EnginePart): string {
    return join(this.root, part, this.active()[part]?.folder ?? LEGACY);
  }

  /** What the copy in use is; null when there is none, or its folder is not there (it is installed anew then). */
  installed(part: EnginePart): Installed | null {
    const entry = this.active()[part];
    return entry?.installed && this.present(part, entry.folder) ? entry.installed : null;
  }

  /** Whether the list names a copy of `part`, there or not. */
  listed(part: EnginePart): boolean {
    return this.active()[part] !== undefined;
  }

  /** The folder is there, spelt as the list spells it: on a disk that does not tell case apart, `Beta` would be
   *  found for `beta` by its path, and then taken for another folder by its name (review #1195). */
  private present(part: EnginePart, folder: string): boolean {
    if (!list(join(this.root, part)).includes(folder)) return false;
    try { return lstatSync(join(this.root, part, folder)).isDirectory(); } catch { return false; }
  }

  /** A new, empty folder for an update of `part`. */
  incoming(part: EnginePart): string {
    const dir = join(this.root, `${INCOMING}${part}-${randomBytes(4).toString("hex")}`);
    mkdirSync(dir, { recursive: true, mode: 0o700 });
    return dir;
  }

  /** The unpacked copies become the ones in use, all together or none: each is moved to a folder of its own, then the
   *  list is written once. Anything failing before that leaves the pair in use as it was (the copies moved are
   *  removed). After, the Camoufox replaced goes; a Playwright replaced stays until the service next starts. */
  switchTo(changes: readonly EngineChange[]): void {
    const before = this.read();
    if (before === null) throw new Error(this.problem() ?? "引擎目录的记录读不出来，没有切换。");
    const placed: string[] = [];
    const next: { -readonly [P in EnginePart]?: Entry } = { ...before };
    try {
      for (const change of changes) {
        const home = join(this.root, change.part);
        mkdirSync(home, { recursive: true, mode: 0o700 });
        const folder = `${change.note.version.replace(/[^A-Za-z0-9._-]/g, "_").slice(0, 80)}-${randomBytes(4).toString("hex")}`;
        writeFileSync(join(change.from, NOTE), JSON.stringify(change.note));
        renameSync(change.from, join(home, folder));
        placed.push(join(home, folder));
        next[change.part] = { folder, installed: change.note };
      }
      this.write(next);
    } catch (err) {
      for (const dir of placed) try { rmSync(dir, RM); } catch { /* swept at the next start */ }
      throw err;
    }
    const old = before.camoufox;
    if (old && next.camoufox && old.folder !== next.camoufox.folder) {
      try { rmSync(join(this.root, "camoufox", old.folder), RM); } catch { /* the switch is done; swept at the next start */ }
    }
  }

  /** `part` no longer in use (Playwright back to the bundled copy). Its folder goes when the service next starts. */
  remove(part: EnginePart): void {
    const before = this.read();
    if (before === null) throw new Error(this.problem() ?? "引擎目录的记录读不出来，没有改动。");
    const { [part]: _gone, ...rest } = before;
    this.write(rest);
  }

  /** The list, whole: written beside and renamed over the one before, so it is the old one or the new one. */
  private write(active: Active): void {
    mkdirSync(this.root, { recursive: true, mode: 0o700 });
    const tmp = join(this.root, `${LIST}.${randomBytes(4).toString("hex")}.tmp`);
    try {
      writeFileSync(tmp, JSON.stringify(active), { mode: 0o600 });
      renameSync(tmp, join(this.root, LIST));
    } finally {
      rmSync(tmp, { force: true });
    }
  }

  /** Clears what is not a copy in use: updates that never finished, copies replaced, stray files. Nothing when the
   *  list cannot be read (what is in use is not known then). Answers what went. */
  sweep(): string[] {
    const active = this.read();
    if (active === null) return [];
    // A copy the list names that is not there: the list may be wrong about the others too (review #1179). Nothing is
    // swept until that part is installed anew (or, for Playwright, set back to the bundled one).
    for (const part of ENGINE_PARTS) {
      const entry = active[part];
      if (entry && !this.present(part, entry.folder)) return [];
    }
    // What goes is told by name: a name that is one to keep but for its case (`ACTIVE.JSON`, `CAMOUFOX`, a copy's
    // folder) is the same file on a disk that does not tell case apart. Then nothing is swept (review #1195).
    const twin = (name: string, kept: readonly string[]): boolean => kept.some((k) => k !== name && k.toLowerCase() === name.toLowerCase());
    const going: string[] = [];
    const top = list(this.root);
    for (const name of top) {
      if (name === LIST) continue;
      if (twin(name, [LIST, ...ENGINE_PARTS])) return [];
      if (!(ENGINE_PARTS as readonly string[]).includes(name)) { going.push(join(this.root, name)); continue; }
      const keep = active[name as EnginePart]?.folder;
      for (const inner of list(join(this.root, name))) {
        if (inner === keep) continue;
        // Where no copy is listed, a `Current` may be the old `current` in use: on a disk that tells case apart it was
        // not found by that name, so whether it is cannot be told (review #1218).
        if (twin(inner, keep !== undefined ? [keep] : [LEGACY])) return [];
        going.push(join(this.root, name, inner));
      }
    }
    const removed: string[] = [];
    for (const path of going) { rmSync(path, RM); removed.push(path); }
    return removed;
  }
}

function list(dir: string): string[] {
  try { return readdirSync(dir); } catch { return []; }
}
