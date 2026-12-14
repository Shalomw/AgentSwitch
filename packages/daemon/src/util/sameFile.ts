/** The same picture again (user #1708): in a terminal's attachments and in the rooms' shared folders. */

import { lstatSync, readdirSync, readFileSync } from "node:fs";
import { extname, join } from "node:path";

/** Only pictures are taken for the one already there: two documents of the same bytes under two names (two empty
 *  notes) are two files the user named (review #1731). */
const PICTURES = new Set([".png", ".jpg", ".jpeg", ".gif", ".webp", ".heic", ".heif", ".tif", ".tiff", ".bmp"]);
/** A folder with more entries than this is not looked through: a new copy beside it rather than a long wait. */
const MAX_ENTRIES = 2_000;

/** A picture in `dir` itself with these very bytes and the same extension: the one there is, rather than a copy beside
 *  it (user #1708: the same picture pasted again and again stacked up pasted-2, pasted-3…). Only those of the same size
 *  are read, and only names `fits` takes (a terminal's: one word, review #1731). Its name, or null. */
export function sameIn(dir: string, bytes: Uint8Array, ext: string, fits: (name: string) => boolean = () => true): string | null {
  const want = ext.toLowerCase();
  if (!PICTURES.has(want)) return null;
  let names: string[];
  try { names = readdirSync(dir); } catch { return null; }
  if (names.length > MAX_ENTRIES) return null;
  for (const name of names.sort()) {
    if (name.startsWith(".") || extname(name).toLowerCase() !== want || !fits(name)) continue;
    try {
      const at = join(dir, name), st = lstatSync(at);
      if (st.isFile() && st.size === bytes.length && readFileSync(at).equals(bytes)) return name;
    } catch { /* gone meanwhile */ }
  }
  return null;
}
