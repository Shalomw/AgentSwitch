/** The engine kit as the running service makes it: on its own folder, with the real check, run in a process of its
 *  own (worker/check.ts). */

import { selfCheckApart } from "../worker/check.js";
import { EngineKit, engineRoot } from "./kit.js";

/** The engine looks after itself as browsers start (kit.ts `ensure`) unless `AGENTSWITCH_ENGINE_AUTO=0`. */
export function newEngineKit(home: string, env: NodeJS.ProcessEnv = process.env): EngineKit {
  const root = engineRoot(home);
  return new EngineKit({ root, selfCheck: selfCheckApart(root), auto: env.AGENTSWITCH_ENGINE_AUTO !== "0" });
}
