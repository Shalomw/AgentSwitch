/** Starting the browser's own process (docs/browser-v0.md §10 浏览器进程): this service's node on `main.js` beside this
 *  file (`main.ts` under tsx, whose loader the child inherits with the service's own flags), over node's IPC channel
 *  with the structured clone (a picture's bytes go as they are). Its output is the service's log. Stopped with SIGTERM,
 *  and SIGKILL if it is still there a moment later; stopping it resolves once it has exited. */

import { fork, type ChildProcess } from "node:child_process";
import { dirname, extname, join } from "node:path";
import { fileURLToPath } from "node:url";
import type { Channel, Wire } from "./peer.js";

/** How long a process asked to end is given before it is killed. */
const KILL_AFTER_MS = 3_000;

export type BrowserProcessMode = "browser" | "check";

export type ForkOptions = {
  /** Node's flags for it (default: this process's own: under tsx, its loader). */
  readonly execArgv?: readonly string[];
  readonly log?: (line: string) => void;
  readonly killAfterMs?: number;
};

/** The way to the process, and its id (none when it did not start). */
export type ProcessChannel = Channel & { readonly pid: number | undefined };

/** The process's program: `main.js` in dist/, `main.ts` in src/. */
export function browserProcessEntry(): string {
  const here = fileURLToPath(import.meta.url);
  return join(dirname(here), `main${extname(here)}`);
}

export function forkBrowserProcess(mode: BrowserProcessMode, opts: ForkOptions = {}): ProcessChannel {
  const child = fork(browserProcessEntry(), [mode], {
    serialization: "advanced",
    stdio: ["ignore", "inherit", "inherit", "ipc"],
    execArgv: [...(opts.execArgv ?? process.execArgv)],
  });
  return childChannel(child, mode, opts.log ?? console.error, opts.killAfterMs ?? KILL_AFTER_MS);
}

function childChannel(child: ChildProcess, mode: BrowserProcessMode, log: (line: string) => void, killAfterMs: number): ProcessChannel {
  const closers: (() => void)[] = [];
  let ended = false, asked = false;
  let gone: () => void = () => undefined;
  const exited = new Promise<void>((resolve) => { gone = resolve; });
  const end = (why: string): void => {
    if (ended) return;
    ended = true;
    gone();
    if (!asked) log(`browser: its ${mode === "check" ? "engine check's " : ""}process ${why}`);
    for (const closer of closers.splice(0)) closer();
  };
  child.on("exit", (code, signal) => end(signal ? `ended on ${signal}` : `exited with ${code}`));
  child.on("error", (err) => {
    log(`browser: its process: ${err.message}`);
    if (child.pid === undefined) end("did not start");
  });
  return {
    pid: child.pid,
    send(message: Wire): void {
      if (ended || !child.connected) throw new Error("the browser's process is not there");
      // A send that fails because the process just went is the exit's to report.
      child.send(message, (err) => { if (err && !ended) log(`browser: a message to its process: ${err.message}`); });
    },
    onMessage(listener: (message: Wire) => void): void { child.on("message", (message) => listener(message as Wire)); },
    onClose(listener: () => void): void { if (ended) listener(); else closers.push(listener); },
    close(): Promise<void> {
      asked = true;
      if (ended || child.exitCode !== null || child.signalCode !== null) return exited;
      child.kill("SIGTERM");
      // Not unref'd: a service on its way out waits for this rather than leave the process behind.
      const timer = setTimeout(() => { if (!ended) child.kill("SIGKILL"); }, killAfterMs);
      void exited.then(() => clearTimeout(timer));
      return exited;
    },
  };
}
