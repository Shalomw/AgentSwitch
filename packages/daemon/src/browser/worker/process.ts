/** Starting the browser's own process (docs/browser-v0.md §10 浏览器进程): this service's node on `main.js` beside this
 *  file (`main.ts` under tsx, whose loader the child inherits with the service's own flags), over node's IPC channel
 *  with the structured clone (a picture's bytes go as they are). Its output is the service's log. Stopped with SIGTERM,
 *  and SIGKILL if it is still there a moment later; stopping it resolves once it has exited. The channel is over when
 *  the process exits or lets go of it: what was asked of it is given up then, and a process that lets go of its
 *  channel without exiting is ended a moment later. */

import { fork, type ChildProcess } from "node:child_process";
import { dirname, extname, join } from "node:path";
import { fileURLToPath } from "node:url";
import type { Channel, Wire } from "./peer.js";

/** How long a process asked to end is given before it is killed. */
const KILL_AFTER_MS = 3_000;
/** How long a process that let go of its channel is given to exit by itself before it is asked to. */
const LET_GO_MS = 1_000;

export type BrowserProcessMode = "browser" | "check";

export type ForkOptions = {
  /** Node's flags for it (default: this process's own: under tsx, its loader). */
  readonly execArgv?: readonly string[];
  readonly log?: (line: string) => void;
  readonly killAfterMs?: number;
  /** Tests: `LET_GO_MS`. */
  readonly letGoMs?: number;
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
  return processChannel(child, mode, opts);
}

/** The channel to a process started with an IPC channel (exported for tests). */
export function processChannel(child: ChildProcess, mode: BrowserProcessMode, opts: Omit<ForkOptions, "execArgv"> = {}): ProcessChannel {
  const log = opts.log ?? console.error;
  const closers: (() => void)[] = [];
  let ended = false, asked = false, told = false, out = false;
  let gone: () => void = () => undefined;
  const exited = new Promise<void>((resolve) => { gone = resolve; });
  const tell = (why: string): void => {
    if (told || asked) return;
    told = true;
    log(`browser: its ${mode === "check" ? "engine check's " : ""}process ${why}`);
  };
  const end = (): void => {
    if (ended) return;
    ended = true;
    for (const closer of closers.splice(0)) closer();
  };
  let killer: NodeJS.Timeout | undefined;
  /** SIGTERM, and SIGKILL if it is still there a moment later. Not unref'd: a service on its way out waits for this
   *  rather than leave the process behind. */
  const stop = (): void => {
    if (out || killer) return;
    child.kill("SIGTERM");
    killer = setTimeout(() => { if (!out) child.kill("SIGKILL"); }, opts.killAfterMs ?? KILL_AFTER_MS);
  };
  child.on("exit", (code, signal) => {
    out = true;
    clearTimeout(killer);
    tell(signal ? `ended on ${signal}` : `exited with ${code}`);
    end();
    gone();
  });
  // A process that exits lets go of its channel first; one that lets go and stays is ended.
  child.on("disconnect", () => {
    end();
    const grace = setTimeout(() => {
      if (out) return;
      tell("let go of its channel; it is ended");
      stop();
    }, opts.letGoMs ?? LET_GO_MS);
    grace.unref();
  });
  child.on("error", (err) => {
    log(`browser: its process: ${err.message}`);
    if (child.pid !== undefined) return;
    out = true;
    tell("did not start");
    end();
    gone();
  });
  return {
    pid: child.pid,
    exited,
    send(message: Wire): void {
      if (ended || !child.connected) throw new Error("the browser's process is not there");
      // A send that fails because the process just went is the exit's to report.
      child.send(message, (err) => { if (err && !ended) log(`browser: a message to its process: ${err.message}`); });
    },
    onMessage(listener: (message: Wire) => void): void { child.on("message", (message) => listener(message as Wire)); },
    onClose(listener: () => void): void { if (ended) listener(); else closers.push(listener); },
    close(): Promise<void> {
      asked = true;
      if (!out && child.exitCode === null && child.signalCode === null) stop();
      return exited;
    },
  };
}
