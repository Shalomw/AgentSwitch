/** The pictures a record names only by where their file was (docs/simple-view-v0.md §4, 2026-10-11; user: 远程其他mac里
 *  codex的简略模式图片加载不出来). Codex keeps a picture sent with a message as a path: one pasted into it is a
 *  `codex-clipboard-….png` in the system's temporary folder, which macOS empties after about three days; one sent from
 *  another screen sits in the terminal's attach folder, which goes with the terminal. So the service keeps a copy of each,
 *  by the place the record names, and shows the copy once the file itself is gone.
 *
 *  The copies are under the service's home (`sessions/pictures`): no managed executor writes there (the home is a
 *  protected root), and they are as readable as the agents' own records are. Never a file from a folder no agent may
 *  read (the gate's, the other nodes' tokens, the browser's kept sessions), whatever name a record gives it, and never
 *  through a link to a file that is not a picture by its own name. Nothing larger than a picture is shown (12 MB); in all
 *  at most `maxBytes`, none kept longer than `maxAgeMs`. */

import { createHash } from "node:crypto";
import { chmodSync, closeSync, constants, copyFileSync, createReadStream, fstatSync, lstatSync, mkdirSync, openSync, readdirSync, readSync, realpathSync, renameSync, rmSync, statSync, utimesSync } from "node:fs";
import { tmpdir } from "node:os";
import { basename, dirname, isAbsolute, join, relative, sep } from "node:path";
import { canonicalPath, isWithin } from "../core/paths.js";
import { obj } from "./jsonl.js";
import { codexPictureFiles, IMAGE_BYTES, pictureFile, pictureType, type PictureReader, type RecordImage } from "./record.js";

export const KEPT_BYTES = 512 * 1024 * 1024;
/** As long as the list looks back for sessions. */
export const KEPT_AGE_MS = 90 * 24 * 3600_000;
/** A record met for the first time is read whole when it was written this recently: an older one's temporary files are
 *  gone already, and its other pictures are kept when a screen asks for them. */
const FIRST_LOOK_MS = 7 * 24 * 3600_000;
const TIDY_EVERY_MS = 3600_000;
/** A line longer than this is passed over (a record's longest lines are what its tools printed). */
const LINE_BYTES = 64 * 1024 * 1024;
const TEMPORARY = ["/tmp", "/private/tmp", "/var/folders", "/private/var/folders"];

export type KeptPicturesOptions = {
  /** Folders nothing is copied from or shown from, canonical (the executors' read-denied roots). */
  readonly closed?: readonly string[];
  readonly maxBytes?: number;
  readonly maxAgeMs?: number;
  readonly now?: () => number;
  /** The service's home, which `dir` is under: from there on each folder must be one of its own, not a link, for a
   *  copy to be written, read or cleared (review #1128). Absent: `dir` itself is looked at. */
  readonly root?: string;
};

/** A picture to keep: its file, and its copy's name in the folder. */
type Place = { readonly from: string; readonly name: string; readonly type: string };

export class KeptPictures {
  private readonly closed: readonly string[];
  private readonly temporary: readonly string[];
  private readonly maxBytes: number;
  private readonly maxAgeMs: number;
  private readonly now: () => number;
  /** Where `dir` is walked from, and the folders down to it. */
  private readonly walk: { readonly from: string; readonly steps: readonly string[]; readonly rooted: boolean };
  /** How far each record has been read for the pictures it names. */
  private readonly looked = new Map<string, number>();
  private readonly waiting: string[] = [];
  private working: Promise<void> | null = null;
  private tidied = 0;

  constructor(readonly dir: string, o: KeptPicturesOptions = {}) {
    this.closed = [...(o.closed ?? []), canonicalPath(dir)];
    this.temporary = [...new Set([tmpdir(), ...TEMPORARY].map(canonicalPath))];
    this.maxBytes = o.maxBytes ?? KEPT_BYTES;
    this.maxAgeMs = o.maxAgeMs ?? KEPT_AGE_MS;
    this.now = o.now ?? Date.now;
    const steps = o.root ? relative(o.root, dir).split(sep).filter(Boolean) : [];
    this.walk = o.root && steps.length && !steps.includes("..") && !isAbsolute(relative(o.root, dir))
      ? { from: o.root, steps, rooted: true }
      : { from: dirname(dir), steps: [basename(dir)], rooted: false };
  }

  /** The copies' folder as it really is: from the home on, each folder one of its own and not a link; made when
   *  `make` and not there yet. Null when it is not one of its own. */
  folder(make = false): string | null {
    // With no home to walk from, what is above the folder is made as it was before (tests, a keeper of its own).
    if (make && !this.walk.rooted) try { mkdirSync(this.walk.from, { recursive: true, mode: 0o700 }); } catch { /* found below */ }
    let at: string;
    try { at = realpathSync(this.walk.from); } catch { return null; }
    for (const step of this.walk.steps) {
      at = join(at, step);
      let st;
      try { st = lstatSync(at); } catch (err) {
        if (!make || (err as NodeJS.ErrnoException).code !== "ENOENT") return null;
        try { mkdirSync(at, { mode: 0o700 }); st = lstatSync(at); } catch { return null; }
      }
      if (!st.isDirectory()) return null;
    }
    return at;
  }

  /** A picture sent with a message: the file while it is there (a copy is kept then), else the copy. */
  readonly sent: PictureReader = (file) => this.show(file, true);
  /** A picture file a step looked at: the same, but only one from a temporary folder is copied — a project's own
   *  pictures stay where they are, and would crowd the others out. */
  readonly seen: PictureReader = (file) => this.show(file, false);

  /** A copy of `file` as it is now, unless one is held already. False: nothing to keep (not a picture by its name, in
   *  a closed folder, gone, too large). */
  keep(file: string): boolean {
    const at = this.place(file);
    return at !== null && this.copy(at) === "kept";
  }

  /** The picture files in `dir`, kept now: the folder is about to go (a terminal's attached files). `failed`: pictures
   *  that should have been kept and could not be (a full disk, a file that could not be read) — not one too large or
   *  empty, which is never kept, nor a file that is not a picture. A folder that cannot be read is all failed. */
  keepIn(dir: string): { kept: number; failed: number } {
    let kept = 0, failed = 0;
    let names: string[];
    try { names = readdirSync(dir); } catch (err) { return { kept, failed: (err as NodeJS.ErrnoException).code === "ENOENT" ? 0 : 1 }; }
    for (const name of names) {
      const at = this.place(join(dir, name));
      if (!at) continue;
      const done = this.copy(at);
      if (done === "kept") kept += 1; else if (done === "failed") failed += 1;
    }
    return { kept, failed };
  }

  /** A Codex record as the list sees it. What it grew by since it was last read is read for the picture files it
   *  names — in the background, one record at a time — and each is copied while it is still there. */
  noticed(record: string, size: number, mtime: number): void {
    const done = this.looked.get(record);
    if (done === undefined) this.looked.set(record, this.now() - mtime < FIRST_LOOK_MS ? 0 : size);
    else if (size < done) this.looked.set(record, 0);   // written anew
    if (size <= this.looked.get(record)! || this.waiting.includes(record)) return;
    this.waiting.push(record);
    this.working ??= this.work();
  }

  /** Once every record noticed so far has been read (tests, and before the service stops). */
  async settled(): Promise<void> {
    while (this.working) await this.working;
  }

  /** Every copy gone (Settings › Storage, user #1031): a record whose picture's file is gone too shows it no more.
   *  What was there and went. */
  clear(): { bytes: number; items: number } {
    // Its own folder only: not when it, or a folder above it under the home, is a link or not a folder (#1097, #1128).
    const dir = this.folder();
    if (!dir) return { bytes: 0, items: 0 };
    let names: string[];
    try { names = readdirSync(dir); } catch { return { bytes: 0, items: 0 }; }
    let bytes = 0, items = 0;
    for (const name of names) {
      const path = join(dir, name);
      try {
        const st = lstatSync(path);
        rmSync(path, { recursive: true, force: true });
        if (st.isFile()) { bytes += st.size; items += 1; }
      } catch { /* gone meanwhile, or left */ }
    }
    return { bytes, items };
  }

  /** Copies past their time go; then the oldest, until what is left fits. At most once an hour unless `now`. */
  tidy(now = false): void {
    const at = this.now();
    if (!now && at - this.tidied < TIDY_EVERY_MS) return;
    this.tidied = at;
    const dir = this.folder();
    if (!dir) return;
    let names: string[];
    try { names = readdirSync(dir); } catch { return; }
    const held: { path: string; size: number; at: number }[] = [];
    for (const name of names) {
      const path = join(dir, name);
      try {
        const st = lstatSync(path);
        // Only what this class wrote belongs here: a link or a folder someone put in goes.
        if (!st.isFile() || at - st.ctimeMs > this.maxAgeMs || (name.endsWith(".tmp") && at - st.ctimeMs > TIDY_EVERY_MS)) rmSync(path, { recursive: true, force: true });
        else held.push({ path, size: st.size, at: st.ctimeMs });
      } catch { /* gone meanwhile */ }
    }
    let total = held.reduce((n, f) => n + f.size, 0);
    if (total <= this.maxBytes) return;
    for (const f of held.sort((a, b) => a.at - b.at)) {
      if (total <= this.maxBytes * 0.9) break;
      try { rmSync(f.path, { force: true }); total -= f.size; } catch { /* next */ }
    }
  }

  private show(file: string, always: boolean): RecordImage | null {
    const at = this.place(file);
    if (!at) return null;
    const own = pictureFile(at.from);
    if (own) {
      if (always || this.isTemporary(at.from)) this.copy(at);
      return own;
    }
    return this.held(at);
  }

  /** Where `file` is read from and where its copy goes; null for a name that is not a picture's, a link to a file
   *  that is not a picture by its own name, or a place in a closed folder. A file that is gone keeps the spelling the
   *  record gave it, so its copy is found by the same name it was kept under. */
  private place(file: string): Place | null {
    const type = pictureType(file);
    if (!type) return null;
    const from = canonicalPath(file);
    if (!pictureType(from) || this.closed.some((root) => isWithin(from, root))) return null;
    const name = createHash("sha256").update(from).digest("hex").slice(0, 40);
    return { from, name: `${name}.${from.split(".").pop()!.toLowerCase()}`, type };
  }

  private isTemporary(from: string): boolean {
    return this.temporary.some((root) => from.startsWith(`${root}/`));
  }

  /** `kept`: the copy is there; `skipped`: not one to keep (gone, not a file, empty, too large); `failed`: it should
   *  have been and could not be (its file there but not readable now, the copies' folder not one of its own). */
  private copy(at: Place): "kept" | "skipped" | "failed" {
    let st;
    try { st = statSync(at.from); } catch (err) {
      // Gone is nothing to keep; there but not to be read now (review #1129) is a picture not kept.
      const code = (err as NodeJS.ErrnoException).code;
      return code === "ENOENT" || code === "ENOTDIR" ? "skipped" : "failed";
    }
    if (!st.isFile() || st.size <= 0 || st.size > IMAGE_BYTES) return "skipped";
    try {
      const dir = this.folder(true);
      if (!dir) return "failed";
      const to = join(dir, at.name);
      const have = regular(to);
      // The same file as when it was copied: nothing to do (the copy carries the file's own time).
      if (have && have.size === st.size && Math.abs(have.mtimeMs - st.mtimeMs) < 2) return "kept";
      const tmp = `${to}.${process.pid}.tmp`;
      copyFileSync(at.from, tmp);
      if (statSync(tmp).size > IMAGE_BYTES) { rmSync(tmp, { force: true }); return "skipped"; }   // it grew while it was copied
      chmodSync(tmp, 0o600);
      utimesSync(tmp, new Date(this.now()), st.mtime);
      renameSync(tmp, to);
      this.tidy();
      return "kept";
    } catch {
      return "failed";
    }
  }

  private held(at: Place): RecordImage | null {
    const dir = this.folder();
    if (!dir) return null;
    let fd: number;
    try { fd = openSync(join(dir, at.name), constants.O_RDONLY | constants.O_NOFOLLOW); } catch { return null; }
    try {
      const st = fstatSync(fd);
      if (!st.isFile() || st.size <= 0 || st.size > IMAGE_BYTES) return null;
      const data = Buffer.alloc(st.size);
      let n = 0;
      while (n < data.length) { const got = readSync(fd, data, n, data.length - n, n); if (got <= 0) break; n += got; }
      return n === data.length ? { type: at.type, data } : null;
    } catch {
      return null;
    } finally {
      closeSync(fd);
    }
  }

  private async work(): Promise<void> {
    try {
      for (let record = this.waiting.shift(); record !== undefined; record = this.waiting.shift()) {
        try { this.looked.set(record, await this.look(record, this.looked.get(record) ?? 0)); } catch { /* gone or unreadable: the next notice tries again */ }
      }
    } finally {
      this.working = null;
    }
  }

  /** Reads `record` from `from` on, a line at a time, and keeps what its lines name. Returns where the last whole line
   *  ended: a line still being written is read next time. */
  private async look(record: string, from: number): Promise<number> {
    let done = from;
    let parts: Buffer[] = [];
    let held = 0;
    for await (const chunk of createReadStream(record, { start: from, highWaterMark: 1 << 20 }) as AsyncIterable<Buffer>) {
      let i = 0;
      for (;;) {
        const stop = chunk.indexOf(10, i);
        if (stop < 0) {
          held += chunk.length - i;
          if (held > LINE_BYTES) parts = []; else parts.push(chunk.subarray(i));
          break;
        }
        if (held + stop - i <= LINE_BYTES) this.said(parts.length ? Buffer.concat([...parts, chunk.subarray(i, stop)]) : chunk.subarray(i, stop));
        done += held + stop - i + 1;
        parts = [];
        held = 0;
        i = stop + 1;
      }
    }
    return done;
  }

  private said(line: Buffer): void {
    if (line.indexOf("local_image") < 0 && line.indexOf("ImageView") < 0) return;
    let value: unknown;
    try { value = JSON.parse(line.toString("utf8")); } catch { return; }
    const named = codexPictureFiles(obj(value));
    for (const file of named.sent) this.keep(file);
    for (const file of named.seen) { const at = this.place(file); if (at && this.isTemporary(at.from)) this.copy(at); }
  }
}

/** `path` as a file of its own (not a link, not a folder), or null. */
function regular(path: string): { size: number; mtimeMs: number } | null {
  try { const st = lstatSync(path); return st.isFile() ? st : null; } catch { return null; }
}
