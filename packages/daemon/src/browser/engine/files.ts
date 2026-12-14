/** Getting an engine archive and unpacking it (docs/browser-v0.md §7.2 第 6 条), with the system's own tools. */

import { spawn } from "node:child_process";
import { createHash } from "node:crypto";
import { createWriteStream, type Dirent, existsSync, mkdirSync, readdirSync, readFileSync, renameSync, rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { Readable } from "node:stream";
import { pipeline } from "node:stream/promises";
import type { EnginePart } from "./store.js";
import type { EngineSource } from "./update.js";

/** Streams `source.url` to `file`. The service's own request: not through the credential gateway's proxy (a public
 *  file, checked against its published digest afterwards). */
export async function downloadArchive(source: EngineSource, file: string, progress: (received: number, total: number) => void, signal: AbortSignal,
                                      fetcher: typeof fetch = fetch): Promise<void> {
  const res = await fetcher(source.url, { signal, redirect: "follow" });
  if (!res.ok || !res.body) throw new Error(`下载失败（HTTP ${res.status}）。`);
  const total = Number(res.headers.get("content-length")) || source.bytes;
  let received = 0;
  const counted = Readable.fromWeb(res.body as Parameters<typeof Readable.fromWeb>[0]);
  counted.on("data", (chunk: Buffer) => { received += chunk.length; progress(received, total); });
  await pipeline(counted, createWriteStream(file), { signal });
}

function run(file: string, args: readonly string[], signal: AbortSignal): Promise<void> {
  return new Promise((resolve, reject) => {
    const child = spawn(file, args, { stdio: ["ignore", "ignore", "pipe"], signal });
    let stderr = "";
    child.stderr.on("data", (d: Buffer) => { stderr = (stderr + d.toString()).slice(-400); });
    child.on("error", reject);
    child.on("exit", (code) => code === 0 ? resolve() : reject(new Error(`解包失败（${file} 退出码 ${code}）：${stderr.trim()}`)));
  });
}

/** Camoufox's archive is a zip of the app (`Camoufox.app` on a Mac); playwright-core's is npm's tarball, whose
 *  `package/` becomes `node_modules/playwright-core`. */
export async function unpackArchive(part: EnginePart, archive: string, into: string, signal: AbortSignal, platform: string = process.platform): Promise<void> {
  if (part === "camoufox") {
    // ditto keeps the app's links, modes and signature as zipped; unzip elsewhere.
    await (platform === "darwin" ? run("/usr/bin/ditto", ["-x", "-k", archive, into], signal) : run("unzip", ["-q", "-o", archive, "-d", into], signal));
    return;
  }
  const modules = join(into, "node_modules");
  mkdirSync(modules, { recursive: true });
  await run("tar", ["-xzf", archive, "-C", modules], signal);
  if (!existsSync(join(modules, "package", "package.json"))) throw new Error("解包失败：不是 npm 的包。");
  rmSync(join(modules, "playwright-core"), { recursive: true, force: true });
  renameSync(join(modules, "package"), join(modules, "playwright-core"));
  fitPlaywrightToCamoufox(join(modules, "playwright-core"));
}

/** What a Playwright sends that Camoufox's Juggler does not know yet, and is refused for — with what it is to send
 *  instead (the same, unless asked for), where, in which versions, how many times (review #1069 §8: a rewrite only
 *  of a layout it was checked against; anything else is refused, not rewritten).
 *  - Playwright 1.65 gives `Browser.setDownloadOptions` a `legacyInterceptor` (false unless
 *    `PLAYWRIGHT_FIREFOX_LEGACY_DOWNLOADS` is set); Camoufox 159.0-beta.43/44 takes `behavior` and `downloadsDir`
 *    alone, and no browser starts (2026-12-12, user #483). Checked on npm's 1.65.0, 1.65.2 and 1.66.0 (once, in
 *    `lib/coreBundle.js`) and 1.64.1 (nowhere), 2026-12-14. */
type CamoufoxFit = { readonly from: string; readonly to: string; readonly file: string; readonly count: number;
  /** The versions it is made in: at least the first, below the second. */
  readonly versions: readonly [string, string] };
const CAMOUFOX_FITS: readonly CamoufoxFit[] = [{
  from: "legacyInterceptor: !!process.env.PLAYWRIGHT_FIREFOX_LEGACY_DOWNLOADS",
  to: "...(process.env.PLAYWRIGHT_FIREFOX_LEGACY_DOWNLOADS ? { legacyInterceptor: true } : {})",
  file: "lib/coreBundle.js", count: 1, versions: ["1.65.0", "1.67.0"],
}];
/** What is written beside the package: each file rewritten, with its digest before and after. */
export const FIT_RECORD = "agentswitch-fit.json";

function versionAt(version: string): number[] {
  return (version.match(/^(\d+)\.(\d+)\.(\d+)/)?.slice(1) ?? ["0", "0", "0"]).map(Number);
}
function before(a: string, b: string): boolean {
  const x = versionAt(a), y = versionAt(b);
  for (let i = 0; i < 3; i++) if (x[i] !== y[i]) return x[i]! < y[i]!;
  return false;
}
/** A version as npm's stable releases are numbered: a pre-release (`1.66.0-next.2`) is not one any fit was checked on. */
const STABLE = /^\d+\.\d+\.\d+$/;
/** What the package's code is in: every one is read, wherever it is, for the text (review #1218). */
const SCRIPT = /\.(?:js|mjs|cjs)$/;
const times = (text: string, part: string): number => text.split(part).length - 1;
const digest = (text: string): string => `sha256:${createHash("sha256").update(text).digest("hex")}`;

/** Rewrites an unpacked playwright-core's own code for Camoufox; how many rewrites were made (0: none needed, or
 *  made already). Throws, rewriting nothing, when the code is not as it was checked: the text in a version it is not
 *  made in (a pre-release included), elsewhere than in its file, or not there the times it should be; or when the
 *  package cannot all be read (a folder or file that cannot, a link). */
export function fitPlaywrightToCamoufox(pkg: string): number {
  let version = "";
  try { version = String((JSON.parse(readFileSync(join(pkg, "package.json"), "utf8")) as { version?: unknown }).version ?? ""); } catch { /* none */ }
  const refuse = (why: string): never => {
    throw new Error(`playwright-core ${version || "?"} 的代码和核对过的不同（${why}），不能确定 Camoufox 能用，没有安装。`);
  };
  const found = new Map<string, number>();
  // The whole package, by what each entry is (a folder's name may have a dot, a file's may not): the text anywhere but
  // its file is a layout nobody checked.
  const walk = (dir: string, rel: string): void => {
    let entries: Dirent[];
    try { entries = readdirSync(dir, { withFileTypes: true }); } catch { return refuse(`读不了 ${rel || "包的文件夹"}`); }
    for (const entry of entries) {
      const path = join(dir, entry.name), at = rel ? `${rel}/${entry.name}` : entry.name;
      if (entry.isSymbolicLink()) refuse(`${at} 是链接`);
      if (entry.isDirectory()) { walk(path, at); continue; }
      if (!entry.isFile() || !SCRIPT.test(entry.name)) continue;
      let text: string;
      try { text = readFileSync(path, "utf8"); } catch { return refuse(`读不了 ${at}`); }
      for (const fit of CAMOUFOX_FITS) {
        const n = times(text, fit.from);
        if (n) found.set(`${fit.from}\n${at}`, n);
      }
    }
  };
  walk(pkg, "");
  const plan: { fit: CamoufoxFit; text: string }[] = [];
  for (const fit of CAMOUFOX_FITS) {
    const where = [...found].filter(([key]) => key.startsWith(`${fit.from}\n`)).map(([key, n]) => [key.slice(fit.from.length + 1), n] as const);
    const stable = STABLE.test(version);
    const made = stable && !before(version, fit.versions[0]) && before(version, fit.versions[1]);
    if (!made) {
      if (where.length) refuse(stable ? "这一版不在要改的版本里，却有要改的内容" : `${version || "没有版本号"} 不是正式版，却有要改的内容`);
      continue;
    }
    if (where.some(([file]) => file !== fit.file)) refuse(`要改的内容出现在 ${where.map(([file]) => file).join("、")}`);
    let text: string;
    try { text = readFileSync(join(pkg, fit.file), "utf8"); } catch { return refuse(`没有 ${fit.file}`); }
    const from = times(text, fit.from), to = times(text, fit.to);
    if (from === 0 && to === fit.count) continue;   // made already
    if (from !== fit.count || to !== 0) refuse(`${fit.file} 里找到 ${from} 处，应为 ${fit.count} 处`);
    plan.push({ fit, text });
  }
  const record: { file: string; before: string; after: string }[] = [];
  for (const { fit, text } of plan) {
    const next = text.split(fit.from).join(fit.to);
    if (times(next, fit.from) !== 0 || times(next, fit.to) !== fit.count) refuse(`${fit.file} 改完不对`);
    writeFileSync(join(pkg, fit.file), next);
    record.push({ file: fit.file, before: digest(text), after: digest(next) });
  }
  if (record.length) writeFileSync(join(pkg, FIT_RECORD), JSON.stringify({ version, files: record }));
  return record.length;
}

/** The program to start in an unpacked Camoufox, or null when it is not there. */
export function camoufoxExecutable(dir: string, platform: string = process.platform): string | null {
  const file = platform === "darwin" ? join(dir, "Camoufox.app", "Contents", "MacOS", "camoufox")
    : platform === "win32" ? join(dir, "camoufox.exe") : join(dir, "camoufox-bin");
  return existsSync(file) ? file : null;
}
