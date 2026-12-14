/** An engine update's self-check (engine/selfCheck.ts) in a process of its own, started for it and ended after
 *  (docs/browser-v0.md §10 浏览器进程; review #1374): the new Playwright is loaded there, never in the service. A
 *  cancel asks it to stop, and ends it a moment later if it has not; a check that does not end in time is ended. */

import type { CheckResult, UpdateDeps } from "../engine/update.js";
import { Peer, PeerGone, type Channel } from "./peer.js";
import { forkBrowserProcess } from "./process.js";

/** Longer than the check's own launch timeout (60 s) and its steps. */
const CHECK_MS = 180_000;
/** How long a cancelled check is given to close its browser. */
const CANCEL_GRACE_MS = 5_000;

export type CheckApartOptions = {
  readonly start?: () => Channel;
  readonly platform?: string;
  readonly checkMs?: number;
  readonly graceMs?: number;
  readonly log?: (line: string) => void;
};

/** The self-check of the engine at `root`, each run in a process of its own. */
export function selfCheckApart(root: string, opts: CheckApartOptions = {}): UpdateDeps["selfCheck"] {
  const start = opts.start ?? (() => forkBrowserProcess("check"));
  const platform = opts.platform ?? process.platform;
  const fail = (why: string): CheckResult => ({ ok: false, reason: `自检未通过：${why}` });
  return async (candidate, signal) => {
    if (signal.aborted) return fail("已取消。");
    const peer = new Peer(start(), opts.log);
    let late = false;
    const timer = setTimeout(() => { late = true; void peer.close(); }, opts.checkMs ?? CHECK_MS);
    timer.unref?.();
    let grace: NodeJS.Timeout | undefined;
    const cancel = (): void => {
      peer.emit("abort");
      grace = setTimeout(() => { void peer.close(); }, opts.graceMs ?? CANCEL_GRACE_MS);
      grace.unref?.();
    };
    signal.addEventListener("abort", cancel, { once: true });
    try {
      return await peer.call<CheckResult>("check", root, platform, candidate);
    } catch (err) {
      if (signal.aborted) return fail("已取消。");
      if (late) return fail(`${(opts.checkMs ?? CHECK_MS) / 1000} 秒内没有做完。`);
      return fail(err instanceof PeerGone ? "自检的进程意外结束了。" : String((err as Error)?.message ?? err).split("\n")[0]!.slice(0, 300));
    } finally {
      clearTimeout(timer);
      clearTimeout(grace);
      signal.removeEventListener("abort", cancel);
      // The check's process is gone by the time it is answered.
      await peer.close();
    }
  };
}
