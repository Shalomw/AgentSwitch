/** A terminal's own folder (`$AGENTSWITCH_HOME/terminals/<id>`: the settings, mcp.json, `open` shim and sockets the
 *  launcher and the holder make for it) is of use only while its program runs. It is removed when the program has
 *  ended, and what earlier daemons left (terminals that ended with a daemon, or before this was done: 241 folders on
 *  one Mac in five weeks) is swept once at start. A held terminal waiting to be taken up (`meta.json`) is never touched. */

import { lstatSync, readdirSync, rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";

export const TERMINAL_ID = /^[0-9a-f]{8}$/;

/** The folder of a terminal whose program has ended. */
export function forgetTerminalFiles(dir: string, id: string): void {
  if (!TERMINAL_ID.test(id)) return;
  try { rmSync(join(dir, id), { recursive: true, force: true }); } catch { /* swept at the next start */ }
}

/** Folders of terminals that are neither live here (`live`) nor held for a daemon to take up. Returns how many went. */
export function sweepTerminalFiles(dir: string, live: ReadonlySet<string>): number {
  let names: string[];
  try { names = readdirSync(dir, { withFileTypes: true }).filter((d) => d.isDirectory() && TERMINAL_ID.test(d.name)).map((d) => d.name); } catch { return 0; }
  let removed = 0;
  for (const id of names) {
    if (live.has(id) || heldTerminal(dir, id)) continue;
    try { rmSync(join(dir, id), { recursive: true, force: true }); removed += 1; } catch { /* left for the next start */ }
  }
  return removed;
}

/** Whether terminal `id` is held for a daemon to take up: `held` (its folder under `terminals` has `meta.json`),
 *  `free` (it has none, or there is no such folder), `unknown` (that cannot be told: a folder not to be looked into,
 *  a `meta.json` that is not a file). */
export function terminalHold(terminals: string, id: string): "held" | "free" | "unknown" {
  try { return lstatSync(join(terminals, id, "meta.json")).isFile() ? "held" : "unknown"; } catch (err) {
    const code = (err as NodeJS.ErrnoException).code;
    return code === "ENOENT" || code === "ENOTDIR" ? "free" : "unknown";
  }
}

/** Held, or not known not to be (review #1165): what is a terminal's stays then. */
export function heldTerminal(terminals: string, id: string): boolean {
  return terminalHold(terminals, id) !== "free";
}

/** Left in an attachments folder whose pictures could not be kept. Once no copies are made (the service reads no
 *  sessions), such a folder goes only when the person clears it (Settings › Storage), never by itself (review #1165). */
export const PICTURES_NOT_KEPT = ".agentswitch-pictures-not-kept";

/** Whether a terminal's attachments folder may go now. Codex's record names a picture sent to it by its place there,
 *  so `keep` (session monitor's `keepPicturesIn`) copies them first; false from it, or a throw, keeps the folder for
 *  another time and marks it (`PICTURES_NOT_KEPT`). No `keep` (the service reads no sessions: there are no copies to
 *  make): it may go — unless marked, and the person has not asked for it (`asked`). The one rule for a terminal
 *  deleted, the sweep at start and Settings › Storage (review #1129). */
export function attachmentsMayGo(folder: string, keep: ((folder: string) => boolean) | undefined, asked = false): boolean {
  if (keep) {
    let ok: boolean;
    try { ok = keep(folder); } catch { ok = false; }
    if (!ok) {
      try { if (lstatSync(folder).isDirectory()) writeFileSync(join(folder, PICTURES_NOT_KEPT), "", { flag: "a", mode: 0o600 }); } catch { /* kept all the same */ }
    }
    return ok;
  }
  if (asked) return true;
  try { lstatSync(join(folder, PICTURES_NOT_KEPT)); return false; } catch (err) {
    const code = (err as NodeJS.ErrnoException).code;
    return code === "ENOENT" || code === "ENOTDIR";
  }
}

/** What was sent to terminals that are no more (`$TMPDIR/agentswitch-attach/<id>`: pictures and files of a reply). The
 *  folder goes when its terminal is deleted; one whose terminal ended with a daemon stayed. Not one whose terminal is
 *  live or held for a daemon to take up (`held`), nor one `attachmentsMayGo` keeps. */
export function sweepAttachments(dir: string, live: ReadonlySet<string>, o: { readonly held?: (id: string) => boolean; readonly keep?: (folder: string) => boolean } = {}): number {
  let names: string[];
  try { names = readdirSync(dir, { withFileTypes: true }).filter((d) => d.isDirectory() && TERMINAL_ID.test(d.name)).map((d) => d.name); } catch { return 0; }
  let removed = 0;
  for (const id of names) {
    if (live.has(id) || o.held?.(id)) continue;
    // A picture there that should have been kept and could not be: the folder stays for the next time.
    if (!attachmentsMayGo(join(dir, id), o.keep)) continue;
    try { rmSync(join(dir, id), { recursive: true, force: true }); removed += 1; } catch { /* left for the next start */ }
  }
  return removed;
}
