/** The Chatroom Kit's server carrying the shared browser for agy and Grok (user #712: agy could not use AgentSwitch's
 *  browser): in a terminal of ours it is given the terminal's browser session by the service, lists the browser's
 *  tools beside the room's and carries their calls through the agent bridge; for the others it carries none. Run as
 *  the agent runs it, a process on stdio, against a made-up service. */

import { spawn, type ChildProcessWithoutNullStreams } from "node:child_process";
import { createServer, type ServerResponse } from "node:http";
import type { AddressInfo } from "node:net";
import { createInterface } from "node:readline";
import { afterEach, describe, expect, it } from "vitest";
import { ROOM_KIT_SCRIPT } from "../src/terminals/launch.js";

const closers: (() => void)[] = [];
afterEach(() => { for (const c of closers.splice(0)) c(); });

type Rpc = { id?: string | number; method?: string; params?: any; result?: any; error?: any };

/** The service: `/terminals/room` (the room's one tool, the browser session or none) and the agent bridge's wire. */
async function service(browser: unknown) {
  const seen: { bridge: Rpc[]; auth: string[] } = { bridge: [], auth: [] };
  let stream: ServerResponse | null = null;
  const send = (m: unknown) => stream?.write(`event: message\ndata: ${JSON.stringify(m)}\n\n`);
  const server = createServer((req, res) => {
    const parts: Buffer[] = [];
    req.on("data", (c: Buffer) => parts.push(c));
    req.on("end", () => {
      const body = Buffer.concat(parts).toString("utf8");
      if (req.url === "/terminals/room") {
        const asked = JSON.parse(body) as { op: string; name?: string };
        res.setHeader("content-type", "application/json");
        if (asked.op === "tools") return res.end(JSON.stringify({ tools: [{ name: "room_post", description: "post", inputSchema: { type: "object" } }], version: "v1" }));
        if (asked.op === "browser") return res.end(JSON.stringify({ browser }));
        if (asked.op === "call") return res.end(JSON.stringify({ text: `room: ${asked.name}` }));
        if (asked.op === "watch") return void setTimeout(() => res.end(JSON.stringify({ version: "v1" })), 60_000);
        return res.end("{}");
      }
      seen.auth.push(`${req.headers.authorization} ${req.headers["x-agentswitch-browser-session"]} ${req.url}`);
      if (req.method === "GET" && req.url?.endsWith("/browser/agent/mcp")) {
        res.writeHead(200, { "content-type": "text/event-stream" });
        res.write(`event: endpoint\ndata: ${JSON.stringify({ connection: "c1" })}\n\n`);
        stream = res;
        return;
      }
      const m = JSON.parse(body) as Rpc;
      seen.bridge.push(m);
      res.end("");
      if (m.method === "initialize") send({ jsonrpc: "2.0", id: m.id, result: { protocolVersion: m.params.protocolVersion, capabilities: { tools: {} }, serverInfo: { name: "playwright" } } });
      else if (m.method === "tools/list") send({ jsonrpc: "2.0", id: m.id, result: { tools: [{ name: "browser_navigate", inputSchema: { type: "object" } }, { name: "browser_snapshot", inputSchema: { type: "object" } }] } });
      else if (m.method === "tools/call") send({ jsonrpc: "2.0", id: m.id, result: { content: [{ type: "text", text: `went to ${m.params.arguments.url}` }] } });
    });
  });
  await new Promise<void>((r) => server.listen(0, "127.0.0.1", () => r()));
  closers.push(() => { stream?.destroy(); server.closeAllConnections(); server.close(); });
  return { url: `http://127.0.0.1:${(server.address() as AddressInfo).port}`, seen };
}

/** The Kit's server as the agent starts it, and a way to ask it something. */
function kit(url: string) {
  const child: ChildProcessWithoutNullStreams = spawn(process.execPath, [ROOM_KIT_SCRIPT, "--quiet-outside"], {
    env: { PATH: process.env.PATH ?? "", AGENTSWITCH_TERMINAL_URL: url, AGENTSWITCH_TERMINAL_ID: "a1", AGENTSWITCH_TERMINAL_HOOK_TOKEN: "hook-a1" },
  });
  closers.push(() => child.kill());
  const waiting = new Map<number, (m: Rpc) => void>();
  createInterface({ input: child.stdout }).on("line", (line) => { const m = JSON.parse(line) as Rpc; if (typeof m.id === "number") waiting.get(m.id)?.(m); });
  let n = 0;
  const ask = (method: string, params: unknown = {}) => new Promise<Rpc>((resolve) => { const id = ++n; waiting.set(id, resolve); child.stdin.write(`${JSON.stringify({ jsonrpc: "2.0", id, method, params })}\n`); });
  return { ask };
}

describe("the Chatroom Kit's server with the browser", () => {
  it("lists the browser's tools beside the room's and carries their calls through the terminal's session", async () => {
    const svc = await service({ session: "s-a1", token: "browser-token" });
    const { ask } = kit(svc.url);
    const hello = await ask("initialize", { protocolVersion: "2025-06-18", capabilities: {} });
    expect(hello.result.instructions).toContain("browser_navigate");
    const listed = await ask("tools/list");
    expect(listed.result.tools.map((t: { name: string }) => t.name)).toEqual(["room_post", "browser_navigate", "browser_snapshot"]);
    const went = await ask("tools/call", { name: "browser_navigate", arguments: { url: "https://example.test/" } });
    expect(went.result).toEqual({ content: [{ type: "text", text: "went to https://example.test/" }] });
    // The room's tools still go to the room.
    expect((await ask("tools/call", { name: "room_post", arguments: { text: "hi" } })).result.content[0].text).toBe("room: room_post");
    // The bridge spoke with the session's own token, once greeted.
    expect(svc.seen.bridge.map((m) => m.method)).toEqual(["initialize", "notifications/initialized", "tools/list", "tools/call"]);
    expect(svc.seen.auth.every((line) => line.startsWith("Bearer browser-token s-a1 /browser/agent/mcp"))).toBe(true);
    // Listed again (the room's tools changed): the same link, not a second one.
    expect((await ask("tools/list")).result.tools).toHaveLength(3);
    expect(svc.seen.bridge.filter((m) => m.method === "initialize")).toHaveLength(1);
  }, 20_000);

  it("a profile's own browser is reached at its own address", async () => {
    const svc = await service({ session: "s-a1", token: "browser-token", key: "work" });
    const { ask } = kit(svc.url);
    await ask("initialize", { protocolVersion: "2025-06-18", capabilities: {} });
    expect((await ask("tools/list")).result.tools).toHaveLength(3);
    expect(svc.seen.auth[0]).toBe("Bearer browser-token s-a1 /profile-browser/work/browser/agent/mcp");
  }, 20_000);

  it("carries none where the service gives none", async () => {
    const svc = await service(null);
    const { ask } = kit(svc.url);
    expect((await ask("initialize", { protocolVersion: "2025-06-18", capabilities: {} })).result.instructions).toBeUndefined();
    expect((await ask("tools/list")).result.tools.map((t: { name: string }) => t.name)).toEqual(["room_post"]);
    expect(svc.seen.auth).toEqual([]);
  }, 20_000);
});
