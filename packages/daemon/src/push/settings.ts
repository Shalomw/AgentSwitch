/** How this Mac pushes to the paired iPhones (docs/push-v0.md §0): not at all — the phone's app does what it can while
 *  it runs (`phone`, the default) — or through a relay (`relay`), whose address the user gives. In `<home>/push.json`;
 *  the relay's address is kept while the mode is `phone`. */

import { mkdirSync, readFileSync, renameSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";

export type PushMode = "phone" | "relay";
export type PushChoice = { readonly mode: PushMode; readonly relay: string | null };

export class PushSettingsError extends Error {}

const LOOPBACK = new Set(["127.0.0.1", "localhost", "[::1]"]);

/** The relay's address as kept: `https://` (`http://` only on this machine, for trying one out), no user, query or
 *  fragment, no trailing slash. Why not, in words for the user. */
export function relayAddress(text: string): string {
  let url: URL;
  try { url = new URL(text.trim()); } catch { throw new PushSettingsError("中转服务器地址不是一个网址。"); }
  if (url.protocol !== "https:" && !(url.protocol === "http:" && LOOPBACK.has(url.hostname))) throw new PushSettingsError("中转服务器地址必须以 https:// 开头（只有本机调试可以用 http://）。");
  if (url.username || url.password) throw new PushSettingsError("中转服务器地址里不能带用户名或密码。");
  if (url.search || url.hash || text.includes("?") || text.includes("#")) throw new PushSettingsError("中转服务器地址里不能带 ? 或 #。");
  return `${url.origin}${url.pathname.replace(/\/+$/, "")}`;
}

export class PushSettings {
  private readonly file: string;
  private choice: PushChoice;
  private readonly listeners = new Set<(now: PushChoice, was: PushChoice) => void>();

  constructor(home: string, log: (line: string) => void = console.error) {
    this.file = join(home, "push.json");
    this.choice = { mode: "phone", relay: null };
    try {
      const kept = JSON.parse(readFileSync(this.file, "utf8")) as { mode?: unknown; relay?: unknown };
      const relay = typeof kept.relay === "string" ? relayAddress(kept.relay) : null;
      this.choice = { mode: kept.mode === "relay" && relay ? "relay" : "phone", relay };
    } catch (err) {
      if ((err as NodeJS.ErrnoException).code !== "ENOENT") log(`push: ${this.file} could not be read (${(err as Error).message}); pushing to the phones is off`);
    }
  }

  get(): PushChoice { return this.choice; }

  /** The mode and, given, the relay's address; `relay` mode needs one, given now or kept. */
  set(wanted: { readonly mode: PushMode; readonly relay?: string | undefined }): PushChoice {
    const relay = wanted.relay !== undefined ? relayAddress(wanted.relay) : this.choice.relay;
    if (wanted.mode === "relay" && !relay) throw new PushSettingsError("选中转推送时要填中转服务器地址。");
    const was = this.choice;
    const next: PushChoice = { mode: wanted.mode, relay };
    // Kept on disk first: one that could not be written is not taken up either (review #1615: it was, and pushing
    // changed until the service started again).
    mkdirSync(dirname(this.file), { recursive: true });
    const tmp = `${this.file}.${process.pid}.tmp`;
    writeFileSync(tmp, `${JSON.stringify(next)}\n`, { mode: 0o600 });
    renameSync(tmp, this.file);
    this.choice = next;
    if (was.mode !== this.choice.mode || was.relay !== this.choice.relay) for (const l of this.listeners) { try { l(this.choice, was); } catch { /* a listener's own trouble */ } }
    return this.choice;
  }

  watch(listener: (now: PushChoice, was: PushChoice) => void): () => void {
    this.listeners.add(listener);
    return () => this.listeners.delete(listener);
  }
}
