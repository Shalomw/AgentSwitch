/** The AgentSwitch push relay (docs/push-v0.md §3): `node src/main.ts`, configured by its environment; on HOST:PORT,
 *  HTTP behind a proxy that does HTTPS, or HTTPS itself with a certificate of its own (listen.ts, deploy/). Logs a line
 *  a minute of what happened, by outcome: no addresses, ids, tokens or contents. */

import { readFileSync } from "node:fs";
import { ApnsClient, type ApnsKey } from "./apns.ts";
import { parseSecrets } from "./handles.ts";
import { listener } from "./listen.ts";
import { Revoked } from "./revoked.ts";
import { relay } from "./server.ts";

const VERSION = (JSON.parse(readFileSync(new URL("../package.json", import.meta.url), "utf8")) as { version: string }).version;

function apnsKey(env: NodeJS.ProcessEnv): ApnsKey | null {
  const file = env.APNS_KEY_FILE;
  if (!file && !env.APNS_KEY_ID && !env.APNS_TEAM_ID) return null;
  if (!file || !env.APNS_KEY_ID || !env.APNS_TEAM_ID) throw new Error("APNS_KEY_FILE, APNS_KEY_ID and APNS_TEAM_ID go together");
  return { keyId: env.APNS_KEY_ID, teamId: env.APNS_TEAM_ID, key: readFileSync(file, "utf8") };
}

function main(): void {
  const env = process.env;
  const secrets = parseSecrets(env.RELAY_SECRETS, env.RELAY_EPOCH);
  const key = apnsKey(env);
  const apns = key ? new ApnsClient({ key }) : null;
  const topic = env.APNS_TOPIC ?? "com.agentswitch.ios";
  if (!/^[A-Za-z0-9.-]+$/.test(topic)) throw new Error("APNS_TOPIC: a bundle id");
  const revoked = new Revoked(env.STATE_DIR || null);
  const r = relay({ secrets, topic, apns, revoked, trustProxy: env.TRUST_PROXY === "1", version: VERSION });
  const port = Number(env.PORT ?? 8787);
  const host = env.HOST ?? "127.0.0.1";

  const { server, fingerprint } = listener(env, r.handle);
  server.requestTimeout = 15_000;
  server.headersTimeout = 10_000;
  server.keepAliveTimeout = 30_000;
  server.listen(port, host, () => {
    console.error(`relay ${VERSION}: on ${host}:${port} (${fingerprint ? `HTTPS, certificate ${fingerprint}` : "HTTP"}), for ${topic}; epochs ${[...secrets.byEpoch.keys()].join(",")} (new phones: ${secrets.epoch}); `
      + `${apns ? `pushing with key ${key!.keyId}` : "no APNs key: pushes refused"}; ${env.STATE_DIR ? "revocations kept" : "revocations in memory only (no STATE_DIR)"}`);
  });
  const tick = setInterval(() => {
    const line = r.counts();
    if (line) console.error(`relay: ${line}`);
    r.sweep();
  }, 60_000);
  tick.unref();

  const stop = () => {
    clearInterval(tick);
    server.close(() => process.exit(0));
    apns?.close();
    server.closeIdleConnections();
    setTimeout(() => process.exit(0), 5_000).unref();
  };
  process.on("SIGTERM", stop);
  process.on("SIGINT", stop);
}

try {
  main();
} catch (err) {
  console.error(`relay: ${(err as Error).message}`);
  process.exit(1);
}
