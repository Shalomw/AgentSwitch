/** Antigravity under an API-key profile whose relay does not answer (user #2564, #2575, #2581):
 *  when a turn stays on agy's `Loading...` with no retry row, the service probes the relay address once for that turn
 *  and puts up a `relay` notice in the simple view until an answer or retry row appears, the turn ends, or the
 *  terminal exits. Uses fakeTerminalAgent and local TCP/HTTP stand-ins only; no real model is called. */

import { mkdtempSync, realpathSync } from "node:fs";
import { createServer, type IncomingMessage, type ServerResponse } from "node:http";
import type { AddressInfo, Socket } from "node:net";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { afterEach, describe, expect, it } from "vitest";
import { ApiKeys, probeModels, probeReach } from "../src/profiles/apiKeys.js";
import { ProfileStore } from "../src/profiles/store.js";
import { TerminalHost, type Launcher, type TerminalEvent } from "../src/terminals/host.js";
import { HOOK_SCRIPT } from "../src/terminals/launch.js";
import { agyLoadingOnScreen, agyRelayNotice, relayHost, retryOnScreen } from "../src/terminals/screenTrouble.js";
import { fetchVia, requestVia } from "../src/util/viaProxy.js";

const FAKE = resolve(import.meta.dirname, "fixtures", "fakeTerminalAgent.mjs");
const SEALED = "enc:v1:AAAAAAAAAAAAAAAAAAAA";
const SEALED_OTHER = "enc:v1:BBBBBBBBBBBBBBBBBBBB";
const closers: (() => void)[] = [];
afterEach(() => { for (const c of closers.splice(0)) c(); });

const fakeLauncher = (url: () => string): Launcher => (req) => ({
  file: process.execPath,
  args: [FAKE],
  env: { ...(process.env as Record<string, string>), FAKE_HOOK_SCRIPT: HOOK_SCRIPT, AGENTSWITCH_TERMINAL_ID: req.id, AGENTSWITCH_TERMINAL_URL: url(), AGENTSWITCH_TERMINAL_HOOK_TOKEN: req.hookToken },
  hooks: true,
});

async function until<T>(get: () => T | undefined | null | false, ms = 5000): Promise<T> {
  const end = Date.now() + ms;
  for (;;) {
    const v = get();
    if (v) return v;
    if (Date.now() > end) throw new Error("timed out");
    await new Promise((r) => setTimeout(r, 15));
  }
}

const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));

/** Starts a local HTTP server that accepts connections and either hangs forever or delegates to `onReq`. */
async function startRelay(onReq?: (req: IncomingMessage, res: ServerResponse) => void): Promise<{
  readonly url: string;
  readonly host: string;
  readonly seen: { url: string; key: string | undefined }[];
}> {
  const sockets = new Set<Socket>();
  const seen: { url: string; key: string | undefined }[] = [];
  const server = createServer((req, res) => {
    seen.push({ url: req.url ?? "", key: typeof req.headers["x-goog-api-key"] === "string" ? req.headers["x-goog-api-key"] : undefined });
    onReq?.(req, res);
  });
  server.on("connection", (s) => { sockets.add(s); s.on("close", () => sockets.delete(s)); });
  await new Promise<void>((r) => server.listen(0, "127.0.0.1", r));
  closers.push(() => {
    for (const s of sockets) s.destroy();
    server.close();
  });
  const port = (server.address() as AddressInfo).port;
  return { url: `http://127.0.0.1:${port}`, host: `127.0.0.1:${port}`, seen };
}

function makeApiKeys(baseUrl: string, opts?: { onOwn?: () => void }) {
  const home = realpathSync(mkdtempSync(join(tmpdir(), "agentswitch-agy-relay-")));
  const store = new ProfileStore({ home });
  const profile = store.create("agy", "cwork_agy", "api", { key: SEALED, baseUrl });
  const resolveKey = async (token: string, sites: readonly string[]) => {
    if (token === SEALED && sites.includes(`${new URL(baseUrl).origin}/`)) return { value: "AIzaSy-test-relay-key" };
    if (token === SEALED_OTHER && sites.includes("https://other.example/")) return { value: "AIzaSy-other-site-key" };
    throw new Error("wrong site");
  };
  const apiKeys = new ApiKeys({
    store,
    resolve: resolveKey,
    own: async () => { opts?.onOwn?.(); return ["gemini-4-neon-medium"]; },
  });
  return { store, profile, apiKeys };
}

describe("Antigravity stuck Loading screen & notice wording", () => {
  it("recognizes agy's Loading row (including wrapped Tip on narrow screens) and rejects retries, answers, and quoted text", () => {
    // Real agy 1.5.31 screenshot (user #2575).
    expect(agyLoadingOnScreen([
      "─".repeat(60),
      "> ping",
      "⣿  Loading...",
      "─".repeat(60),
      "> ",
      "─".repeat(60),
      "Gemini 4 Neon (Medium)",
    ])).toBe(true);

    // Narrow 40-col screen with wrapped Tip and multi-line draft in input box.
    expect(agyLoadingOnScreen([
      "─".repeat(40),
      "> ping",
      "⣾  Loading...",
      "└ Tip: Use /diff to view uncommitted",
      "  changes in your workspace.",
      "─".repeat(40),
      "> draft line 1",
      "  draft line 2",
      "─".repeat(40),
      "Gemini 4 Neon (Medium)",
    ])).toBe(true);

    // Minimal screen (no input box) and ellipsis / hint variants.
    expect(agyLoadingOnScreen(["> ping", "⠋ Loading…"])).toBe(true);
    expect(agyLoadingOnScreen(["> ping", "⣿  Loading... (esc to cancel)"])).toBe(true);

    // Real agy 1.5.31 retry screenshot (user #2581): not Loading, and retryOnScreen reads it.
    const retryScreen = [
      "─".repeat(60),
      "> ping",
      "⣿  Model unavailable (attempt 1/9), retrying in 2s...",
      "└ Tip: Use /diff to view uncommitted changes in your workspace.",
      "─".repeat(60),
      "> ",
      "─".repeat(60),
      "Gemini 4 Neon (Medium)",
    ];
    expect(agyLoadingOnScreen(retryScreen)).toBe(false);
    expect(retryOnScreen(retryScreen, 1000)).toMatchObject({ attempt: "1/9", retryAt: 3000 });

    // Earlier Tip in conversation history before a new prompt + Loading... must NOT hide Loading... (review #2671).
    expect(agyLoadingOnScreen([
      "─".repeat(60),
      "old answer",
      "Tip: Try this command",
      "> ping",
      "⣿  Loading...",
      "─".repeat(60),
      "> ",
      "─".repeat(60),
      "Gemini 4 Neon (Medium)",
    ])).toBe(true);

    // New prompt/answer or reply bullet after Loading... + Tip must NOT still count as Loading... (review #2671).
    expect(agyLoadingOnScreen([
      "─".repeat(60),
      "⣿  Loading...",
      "└ Tip: Try a command",
      "> ping",
      "pong",
      "─".repeat(60),
      "> ",
      "─".repeat(60),
      "Gemini 4 Neon (Medium)",
    ])).toBe(false);
    expect(agyLoadingOnScreen([
      "─".repeat(60),
      "⣿  Loading...",
      "└ Tip: Try a command",
      "● This is a new reply",
      "─".repeat(60),
      "> ",
      "─".repeat(60),
      "Gemini 4 Neon (Medium)",
    ])).toBe(false);
    expect(agyLoadingOnScreen([
      "─".repeat(60),
      "⣿  Loading...",
      "└ Tip: Try a command",
      "",
      "  done",
      "─".repeat(60),
      "> ",
      "─".repeat(60),
      "Gemini 4 Neon (Medium)",
    ])).toBe(false);

    // Answer arrived, or reply quoted Loading... in the middle, or plain text, or Thinking, or idle prompt.
    expect(agyLoadingOnScreen(["─".repeat(40), "> ping", "pong", "─".repeat(40), "> ", "─".repeat(40), "Gemini 4 Neon (Medium)"])).toBe(false);
    expect(agyLoadingOnScreen(["─".repeat(40), "> what happened", "⣿  Loading...", "It timed out after 30s.", "─".repeat(40), "> ", "─".repeat(40), "Gemini 4 Neon (Medium)"])).toBe(false);
    expect(agyLoadingOnScreen(["> ping", "Loading..."])).toBe(false);
    expect(agyLoadingOnScreen(["> ping", "⣿  Thinking..."])).toBe(false);
    expect(agyLoadingOnScreen(["  done", "────────────", "> Auto mode: edits & safe commands auto-approved", "────────────", "Gemini 4 Hydrogen (High)"])).toBe(false);
    expect(agyLoadingOnScreen([])).toBe(false);
  });

  it("formats relay host and notice text without Chinese full stop (user #1793)", () => {
    expect(relayHost("https://prod.example.com/gemini")).toBe("prod.example.com");
    expect(relayHost("https://user:secret@prod.example.com:8443/v1")).toBe("prod.example.com:8443");
    expect(relayHost("http://127.0.0.1:9000")).toBe("127.0.0.1:9000");
    const msg = agyRelayNotice("https://prod.example.com/v1", "cwork_agy");
    expect(msg).toBe("中转地址 prod.example.com 没有回应，检查 Agents › Antigravity › cwork_agy 里的地址");
    expect(msg).not.toContain("。");
    expect(agyRelayNotice("https://prod.example.com", null)).toBe("中转地址 prod.example.com 没有回应，检查 Agents › Antigravity 里的地址");
  });
});

describe("ApiKeys.reach and viaProxy cancellation", () => {
  it("detects a hung relay within timeoutMs, aborts early on signal, and never leaks a key across a changed profile site", async () => {
    const hung = await startRelay();
    let ownCalls = 0;
    const { store, profile, apiKeys } = makeApiKeys(hung.url, { onOwn: () => { ownCalls++; } });

    // Hung relay times out promptly with reachable: false and sends the profile's key.
    const t0 = Date.now();
    const res = await apiKeys.reach("agy", { profile: profile.id, baseUrl: hung.url }, { timeoutMs: 120 });
    expect(res).toMatchObject({ reachable: false });
    expect(Date.now() - t0).toBeLessThan(1500);
    expect(hung.seen).toEqual([{ url: "/v1beta/models?pageSize=1000", key: "AIzaSy-test-relay-key" }]);

    // Early abort cancels before timeoutMs and returns indeterminate.
    const ac = new AbortController();
    setTimeout(() => ac.abort(), 40);
    const t1 = Date.now();
    const aborted = await apiKeys.reach("agy", { profile: profile.id, baseUrl: hung.url }, { timeoutMs: 5000, signal: ac.signal });
    expect("indeterminate" in aborted).toBe(true);
    expect(Date.now() - t1).toBeLessThan(1500);

    // Profile updated to another site while the old terminal still uses `hung.url`: falls back to keyless reachability check.
    store.setApi("agy", profile.id, { key: SEALED_OTHER, baseUrl: "https://other.example" });
    hung.seen.length = 0;
    const oldStillHung = await apiKeys.reach("agy", { profile: profile.id, baseUrl: hung.url }, { timeoutMs: 120 });
    expect(oldStillHung).toMatchObject({ reachable: false });
    expect(hung.seen).toEqual([{ url: "/v1beta/models?pageSize=1000", key: undefined }]);
    expect(ownCalls).toBe(0);
  });

  it("shares one total deadline across through/resolve preparation, cancels promptly, and never blames the relay on local prep failure (review #2672, #2673)", async () => {
    const relay = await startRelay((_req, res) => { res.writeHead(200); res.end("{}"); });
    const home = realpathSync(mkdtempSync(join(tmpdir(), "agentswitch-agy-prep-")));
    const store = new ProfileStore({ home });
    const profile = store.create("agy", "cwork_agy", "api", { key: SEALED, baseUrl: relay.url });
    const okResolve = async () => ({ value: "AIzaSy-test-relay-key" });

    // Slow `through` exceeding timeoutMs: returns indeterminate promptly and never sends a late request.
    const slowWay = new ApiKeys({
      store,
      resolve: okResolve,
      through: async () => { await sleep(220); return null; },
    });
    const t0 = Date.now();
    const timedOut = await slowWay.reach("agy", { profile: profile.id, baseUrl: relay.url }, { timeoutMs: 40 });
    expect("indeterminate" in timedOut).toBe(true);
    expect(Date.now() - t0).toBeLessThan(130);
    await sleep(230);
    expect(relay.seen).toHaveLength(0);

    // Caller aborts during slow `through`: returns promptly without waiting for `through`, sends 0 requests.
    const ac = new AbortController();
    setTimeout(() => ac.abort(), 30);
    const t1 = Date.now();
    const cancelled = await slowWay.reach("agy", { profile: profile.id, baseUrl: relay.url }, { timeoutMs: 1000, signal: ac.signal });
    expect("indeterminate" in cancelled).toBe(true);
    expect(Date.now() - t1).toBeLessThan(130);
    await sleep(230);
    expect(relay.seen).toHaveLength(0);

    // Slow `resolve` exceeding timeoutMs: returns indeterminate promptly and never sends a late request.
    const slowOpen = new ApiKeys({
      store,
      resolve: async () => { await sleep(220); return { value: "AIzaSy-test-relay-key" }; },
    });
    const t2 = Date.now();
    const openTimedOut = await slowOpen.reach("agy", { profile: profile.id, baseUrl: relay.url }, { timeoutMs: 40 });
    expect("indeterminate" in openTimedOut).toBe(true);
    expect(Date.now() - t2).toBeLessThan(130);
    await sleep(230);
    expect(relay.seen).toHaveLength(0);

    // Local `through` throws: returns indeterminate (NOT reachable: false), sends 0 requests, never bypasses proxy.
    const brokenWay = new ApiKeys({
      store,
      resolve: okResolve,
      through: async () => { throw new Error("local forwarder failed"); },
    });
    const failed = await brokenWay.reach("agy", { profile: profile.id, baseUrl: relay.url }, { timeoutMs: 200 });
    expect("indeterminate" in failed).toBe(true);
    expect(relay.seen).toHaveLength(0);
  });

  it("treats HTTP 200/404/405/401 responses as reachable (including flushed headers with unfinished body, direct and proxied) without invoking agy models or mutating the store (review #2672)", async () => {
    let status = 200;
    const ok = await startRelay((_req, res) => {
      res.writeHead(status, { "content-type": "application/json" });
      res.end(status === 200 ? JSON.stringify({ models: [{ name: "models/gemini-4-neon" }] }) : "{}");
    });
    let ownCalls = 0;
    const { store, profile, apiKeys } = makeApiKeys(ok.url, { onOwn: () => { ownCalls++; } });
    for (const code of [200, 404, 405, 401]) {
      status = code;
      const said = await apiKeys.reach("agy", { profile: profile.id, baseUrl: ok.url }, { timeoutMs: 1000 });
      expect(said).toEqual({ reachable: true, status: code });
    }
    expect(ownCalls).toBe(0);
    expect(store.apiOf("agy", profile.id)?.models).toBeUndefined();

    // Direct server sends 401 or 200 headers (flushHeaders) and never finishes body: reach resolves immediately on headers.
    let flushStatus = 401;
    const flushed = await startRelay((_req, res) => {
      res.writeHead(flushStatus, { "content-type": "text/plain" });
      res.flushHeaders();
    });
    const directKeys = makeApiKeys(flushed.url);
    for (const code of [401, 200]) {
      flushStatus = code;
      const t = Date.now();
      const said = await directKeys.apiKeys.reach("agy", { profile: directKeys.profile.id, baseUrl: flushed.url }, { timeoutMs: 400 });
      expect(said).toEqual({ reachable: true, status: code });
      expect(Date.now() - t).toBeLessThan(200);
    }

    // Local HTTP proxy sends 401 or 200 headers (flushHeaders) and never finishes body: reach resolves immediately on headers too.
    const proxySockets = new Set<Socket>();
    let proxyStatus = 401;
    const flushProxy = createServer((_req, res) => {
      res.writeHead(proxyStatus, { "content-type": "text/plain" });
      res.flushHeaders();
    });
    flushProxy.on("connection", (s) => { proxySockets.add(s); s.on("close", () => proxySockets.delete(s)); });
    await new Promise<void>((r) => flushProxy.listen(0, "127.0.0.1", r));
    closers.push(() => { for (const s of proxySockets) s.destroy(); flushProxy.close(); });
    const way = { server: `http://127.0.0.1:${(flushProxy.address() as AddressInfo).port}`, username: "u", password: "p" };
    const proxiedKeys = new ApiKeys({
      store: directKeys.store,
      resolve: async () => ({ value: "AIzaSy-test-relay-key" }),
      through: async () => way,
    });
    for (const code of [401, 200]) {
      proxyStatus = code;
      const t = Date.now();
      const said = await proxiedKeys.reach("agy", { profile: directKeys.profile.id, baseUrl: flushed.url }, { timeoutMs: 400 });
      expect(said).toEqual({ reachable: true, status: code });
      expect(Date.now() - t).toBeLessThan(200);
    }
    // probeReach directly through proxy also resolves on headers without waiting for body.
    expect(await probeReach("agy", "http://relay.invalid", "k", way, { timeoutMs: 400 })).toEqual({ status: 200 });
  });

  it("viaProxy aborts hung HTTP requests on signal and flushes HTTPS CONNECT tunnels", async () => {
    const sockets = new Set<Socket>();
    const connects: string[] = [];
    const proxy = createServer((_req, _res) => { /* intentionally hang HTTP proxy requests */ });
    proxy.on("connect", (req, socket) => {
      connects.push(req.url ?? "");
      socket.end("HTTP/1.1 502 Bad Gateway\r\n\r\n");
    });
    proxy.on("connection", (s) => { sockets.add(s); s.on("close", () => sockets.delete(s)); });
    await new Promise<void>((r) => proxy.listen(0, "127.0.0.1", r));
    closers.push(() => { for (const s of sockets) s.destroy(); proxy.close(); });
    const way = { server: `http://127.0.0.1:${(proxy.address() as AddressInfo).port}`, username: "u", password: "p" };

    // HTTP proxy request aborted early via AbortSignal.
    const ac = new AbortController();
    setTimeout(() => ac.abort(), 40);
    const t0 = Date.now();
    await expect(fetchVia(way, 5000)("http://relay.invalid/v1beta/models", { signal: ac.signal })).rejects.toThrow(/aborted/i);
    expect(Date.now() - t0).toBeLessThan(1500);

    // HTTPS CONNECT tunnel is actually sent (tunnel.end()) and receives the proxy's 502 instead of timing out.
    const t1 = Date.now();
    await expect(requestVia(new URL("https://relay.invalid/v1beta/models"), way, { timeoutMs: 5000 })).rejects.toThrow(/502/);
    expect(Date.now() - t1).toBeLessThan(1500);
    expect(connects).toEqual(["relay.invalid:443"]);
    // probeModels forwards timeoutMs + signal through fetchVia too.
    const ac2 = new AbortController();
    setTimeout(() => ac2.abort(), 40);
    expect("unreachable" in await probeModels("agy", "http://relay.invalid", "k", way, { timeoutMs: 5000, signal: ac2.signal })).toBe(true);
  });
});

describe("TerminalHost agy relay notice", () => {
  const hookOf = (host: TerminalHost, id: string) =>
    (host as unknown as { sessions: Map<string, { hookToken: string }> }).sessions.get(id)!.hookToken;

  function wireHost(apiKeys: ApiKeys, overrides?: Partial<ConstructorParameters<typeof TerminalHost>[0]>) {
    const host = new TerminalHost({
      launcher: fakeLauncher(() => "http://127.0.0.1:9"),
      choiceLookMs: 20,
      relayWaitMs: 120,
      relayTimeoutMs: 140,
      relayProbe: async ({ profileId, baseUrl, signal, timeoutMs }) => {
        const said = await apiKeys.reach("agy", { ...(profileId ? { profile: profileId } : {}), baseUrl }, { signal, timeoutMs });
        return !("reachable" in said && !said.reachable);
      },
      ...overrides,
    });
    closers.push(() => host.closeAll());
    return host;
  }

  it("probes a hung agy API-key relay once per turn, shows the notice, and clears it on answer, retry, turn end, and exit", async () => {
    const hung = await startRelay();
    const { profile, apiKeys } = makeApiKeys(hung.url);
    const host = wireHost(apiKeys);
    const info = await host.spawn({
      harness: "agy",
      cwd: tmpdir(),
      profile: { id: profile.id, name: profile.name, api: { baseUrl: hung.url } },
    });
    await until(() => host.get(info.id)!.title === "fake agent");
    const token = hookOf(host, info.id);
    let at = 1;
    const says = (agent_state: string) => host.hook(info.id, token, { event: "AgyStatus", payload: { at: ++at, agent_state } });
    const relayNotice = () => host.get(info.id)!.notices.find((n) => n.id === "relay");
    const events: TerminalEvent[] = [];
    host.subscribe(info.id, null, (e) => events.push(e));

    // Turn 1: working + Loading... -> spinner redraws do not reset timer -> probes once -> relay notice appears.
    await says("working");
    host.write(info.id, "agy-loading\r");
    await sleep(50);
    expect(relayNotice()).toBeUndefined();
    host.write(info.id, "agy-loading-spin\r");

    await until(() => relayNotice() !== undefined);
    expect(relayNotice()!.text).toBe(`中转地址 ${hung.host} 没有回应，检查 Agents › Antigravity › cwork_agy 里的地址`);
    expect(relayNotice()!.text).not.toContain("。");
    expect(events.some((e) => e.type === "notices" && e.notices.some((n) => n.id === "relay"))).toBe(true);
    expect(hung.seen).toHaveLength(1);

    // Answer appears on screen -> relay notice disappears immediately.
    host.write(info.id, "agy-answer\r");
    await until(() => relayNotice() === undefined);

    // Loading reappears in the SAME turn -> must NOT probe a second time ("一轮只探一次").
    host.write(info.id, "agy-loading\r");
    await sleep(340);
    expect(hung.seen).toHaveLength(1);
    expect(relayNotice()).toBeUndefined();

    // Turn 1 ends, Turn 2 begins -> probes once again; retry line clears relay notice and shows trouble + retry.
    await says("idle");
    await says("working");
    await until(() => relayNotice() !== undefined);
    expect(hung.seen).toHaveLength(2);

    host.write(info.id, "agy-retry\r");
    await until(() => relayNotice() === undefined && host.get(info.id)!.notices.some((n) => n.id === "trouble"));
    expect(host.get(info.id)!.retry).toMatchObject({ attempt: "1/9" });

    // Turn 2 ends, Turn 3 begins -> notice shown -> turn ends (idle) clears notice immediately.
    await says("idle");
    await says("working");
    host.write(info.id, "agy-loading\r");
    await until(() => relayNotice() !== undefined);
    expect(hung.seen).toHaveLength(3);
    await says("idle");
    expect(relayNotice()).toBeUndefined();

    // Turn 4 begins -> notice shown -> terminal exits -> notice cleared.
    await says("working");
    host.write(info.id, "agy-loading\r");
    await until(() => relayNotice() !== undefined);
    expect(hung.seen).toHaveLength(4);
    host.write(info.id, "exit\r");
    await until(() => host.get(info.id)!.status === "exited");
    expect(relayNotice()).toBeUndefined();
  });

  it("aborts an in-flight probe when an answer arrives or the turn ends before the probe times out", async () => {
    const hung = await startRelay();
    const { profile, apiKeys } = makeApiKeys(hung.url);
    const host = wireHost(apiKeys, { relayWaitMs: 60, relayTimeoutMs: 2000 });
    const info = await host.spawn({
      harness: "agy",
      cwd: tmpdir(),
      profile: { id: profile.id, name: profile.name, api: { baseUrl: hung.url } },
    });
    await until(() => host.get(info.id)!.title === "fake agent");
    const token = hookOf(host, info.id);
    await host.hook(info.id, token, { event: "AgyStatus", payload: { at: 1, agent_state: "working" } });
    host.write(info.id, "agy-loading\r");
    await until(() => hung.seen.length === 1);
    // Answer arrives while the probe is still waiting on the hung socket.
    host.write(info.id, "agy-answer\r");
    await sleep(220);
    expect(host.get(info.id)!.notices.find((n) => n.id === "relay")).toBeUndefined();
  });

  it("posts no notice when the relay answers (even 404), and never probes non-qualifying or idle terminals", async () => {
    const ok = await startRelay((_req, res) => { res.writeHead(404); res.end(); });
    const { profile, apiKeys } = makeApiKeys(ok.url);
    const host = wireHost(apiKeys, { relayWaitMs: 80, relayTimeoutMs: 120 });

    // Reachable relay (404): probes once, no notice.
    const tOk = await host.spawn({ harness: "agy", cwd: tmpdir(), profile: { id: profile.id, name: profile.name, api: { baseUrl: ok.url } } });
    await until(() => host.get(tOk.id)!.title === "fake agent");
    await host.hook(tOk.id, hookOf(host, tOk.id), { event: "AgyStatus", payload: { at: 1, agent_state: "working" } });
    host.write(tOk.id, "agy-loading\r");
    await until(() => ok.seen.length === 1);
    await sleep(160);
    expect(host.get(tOk.id)!.notices.find((n) => n.id === "relay")).toBeUndefined();

    // Local proxy prep failure (through throws): indeterminate, sends 0 requests and posts NO "中转地址没有回应" notice (review #2673).
    const brokenHome = realpathSync(mkdtempSync(join(tmpdir(), "agentswitch-agy-broken-way-")));
    const brokenStore = new ProfileStore({ home: brokenHome });
    const brokenProfile = brokenStore.create("agy", "cwork_agy", "api", { key: SEALED, baseUrl: ok.url });
    let brokenCalls = 0;
    const brokenKeys = new ApiKeys({
      store: brokenStore,
      resolve: async () => ({ value: "AIzaSy-test-relay-key" }),
      through: async () => { brokenCalls++; throw new Error("forwarder down"); },
    });
    const hostBroken = wireHost(brokenKeys, { relayWaitMs: 60, relayTimeoutMs: 100 });
    const tBroken = await hostBroken.spawn({ harness: "agy", cwd: tmpdir(), profile: { id: brokenProfile.id, name: brokenProfile.name, api: { baseUrl: ok.url } } });
    await until(() => hostBroken.get(tBroken.id)!.title === "fake agent");
    await hostBroken.hook(tBroken.id, hookOf(hostBroken, tBroken.id), { event: "AgyStatus", payload: { at: 1, agent_state: "working" } });
    hostBroken.write(tBroken.id, "agy-loading\r");
    await until(() => brokenCalls === 1);
    await sleep(160);
    expect(hostBroken.get(tBroken.id)!.notices.find((n) => n.id === "relay")).toBeUndefined();
    expect(ok.seen).toHaveLength(1);

    // Non-qualifying cases: agy without api.baseUrl, non-agy harness, and idle agy terminal.
    let probeCount = 0;
    const hostCount = wireHost(apiKeys, { relayWaitMs: 60, relayTimeoutMs: 80, relayProbe: async () => { probeCount++; return false; } });
    const noBase = await hostCount.spawn({ harness: "agy", cwd: tmpdir(), profile: { id: profile.id, name: profile.name } });
    const claude = await hostCount.spawn({ harness: "claude-code", cwd: tmpdir(), profile: { id: "p1", name: "c", api: { baseUrl: ok.url } } });
    const idleAgy = await hostCount.spawn({ harness: "agy", cwd: tmpdir(), profile: { id: profile.id, name: profile.name, api: { baseUrl: ok.url } } });
    await until(() => hostCount.get(noBase.id)!.title === "fake agent" && hostCount.get(claude.id)!.title === "fake agent" && hostCount.get(idleAgy.id)!.title === "fake agent");
    await hostCount.hook(noBase.id, hookOf(hostCount, noBase.id), { event: "AgyStatus", payload: { at: 1, agent_state: "working" } });
    await hostCount.hook(claude.id, hookOf(hostCount, claude.id), { event: "UserPromptSubmit", payload: {} });
    hostCount.write(noBase.id, "agy-loading\r");
    hostCount.write(claude.id, "agy-loading\r");
    hostCount.write(idleAgy.id, "agy-loading\r"); // stays idle
    await sleep(220);
    expect(probeCount).toBe(0);
  });
});
