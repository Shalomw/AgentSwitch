/** The same file again (user #1708): in the files and in the rooms' shared folders. */

import { lstatSync, readdirSync, readFileSync } from "node:fs";
import { extname, join } from "node:path";

/** A file in `dir` itself with these very bytes and the same extension: the one there is, rather than a copy beside it
 *  (user #1708: the same picture pasted again and again stacked up pasted-2, pasted-3…). Only those of the same size
 *  are read. Its name, or null. */
export function sameIn(dir: string, bytes: Uint8Array, ext: string): string | null {
  let names: string[];
  try { names = readdirSync(dir); } catch { return null; }
  const want = ext.toLowerCase();
  for (const name of names.sort()) {
    if (name.startsWith(".") || extname(name).toLowerCase() !== want) continue;
    try {
      const at = join(dir, name), st = lstatSync(at);
      if (st.isFile() && st.size === bytes.length && readFileSync(at).equals(bytes)) return name;
    } catch { /* gone meanwhile */ }
  }
  return null;
}
