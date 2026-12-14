/** The phones' ids given up (docs/push-v0.md §2.5): the one thing the relay keeps. Each until the longest handle made
 *  for it could have lasted; in `<STATE_DIR>/revoked.json`, written whole and renamed into place, or in memory only
 *  without a directory. */

import { mkdirSync, readFileSync, renameSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { HANDLE_MAX_S } from "./handles.ts";

/** At most this many kept (a few MB written whole): past it, permissions are not given up but expire. */
export const MAX_REVOKED = 100_000;

export class Revoked {
  private readonly ids = new Map<string, number>();
  private readonly file: string | null;
  private readonly now: () => number;
  private readonly max: number;

  constructor(dir: string | null, now: () => number = Date.now, max = MAX_REVOKED) {
    this.file = dir ? join(dir, "revoked.json") : null;
    this.now = now;
    this.max = max;
    if (!this.file) return;
    mkdirSync(dir!, { recursive: true, mode: 0o700 });
    let kept: unknown = {};
    try { kept = JSON.parse(readFileSync(this.file, "utf8")); } catch (err) {
      if ((err as NodeJS.ErrnoException).code !== "ENOENT") throw new Error(`${this.file}: ${(err as Error).message}`);
    }
    for (const [id, until] of Object.entries(kept as Record<string, unknown>)) if (typeof until === "number") this.ids.set(id, until);
    this.prune();
  }

  has(id: string): boolean {
    const until = this.ids.get(id);
    return until !== undefined && until > this.now();
  }

  /** Whether there is room for one more (anyone may make permissions and give them up: the list is kept bounded). */
  get full(): boolean { return this.ids.size >= this.max; }

  add(id: string): void {
    this.ids.set(id, this.now() + HANDLE_MAX_S * 1000);
    this.prune();
    this.save();
  }

  get size(): number { return this.ids.size; }

  /** Those past their time let go; saved when any was. */
  prune(): void {
    const now = this.now();
    let gone = false;
    for (const [id, until] of this.ids) if (until <= now) { this.ids.delete(id); gone = true; }
    if (gone) this.save();
  }

  private save(): void {
    if (!this.file) return;
    const tmp = `${this.file}.${process.pid}.tmp`;
    writeFileSync(tmp, JSON.stringify(Object.fromEntries(this.ids)), { mode: 0o600 });
    renameSync(tmp, this.file);
  }
}
