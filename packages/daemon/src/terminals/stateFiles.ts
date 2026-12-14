/** A terminal's own folder (`$AGENTSWITCH_HOME/terminals/<id>`: the settings, mcp.json, `open` shim and sockets the
 *  launcher and the holder make for it) is of use only while its program runs. It is removed when the program has
 *  ended, and what earlier daemons left (terminals that ended with a daemon, or before this was done: 241 folders on
 *  one Mac in five weeks) is swept once at start. A held terminal waiting to be taken up (`meta.json`) is never touched. */

import { existsSync, lstatSync, readdirSync, rmSync } from "node:fs";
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
    if (live.has(id) || existsSync(join(dir, id, "meta.json"))) continue;
    try { rmSync(join(dir, id), { recursive: true, force: true }); removed += 1; } catch { /* left for the next start */ }
  }
  return removed;
}

/** Whether terminal `id` is held for a daemon to take up (its folder under `terminals` has `meta.json`). */
export function heldTerminal(terminals: string, id: string): boolean {
  try { return lstatSync(join(terminals, id, "meta.json")).isFile(); } catch { return false; }
}

/** Whether a terminal's attachments folder may go now. Codex's record names a picture sent to it by its place there,
 *  so `keep` (session monitor's `keepPicturesIn`) copies them first; false from it, or a throw, keeps the folder for
 *  another time. No `keep` (the service reads no sessions: there are no copies to make): it may go. The one rule for
 *  a terminal deleted, the sweep at start and Settings › Storage (review #1129). */
export function attachmentsMayGo(folder: string, keep: ((folder: string) => boolean) | undefined): boolean {
  if (!keep) return true;
  try { return keep(folder); } catch { return false; }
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
