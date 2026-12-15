/** Automatic one-shot retry when a turn ends on a transient API drop (user #2753):
 *  classifier coverage (every transient and non-transient kind), Codex screen error parsing, focus/mouse filtering,
 *  and TerminalHost + Live Activity + Room Seat integration across Claude Code, Codex, Antigravity, OpenCode, Grok,
 *  ACP, and native pi. Uses fakeTerminalAgent and synthetic hooks only; never calls a real model. */

import { tmpdir } from "node:os";
import { resolve } from "node:path";
import { afterEach, describe, expect, it } from "vitest";
import { liveSnapshot } from "../src/api/live.js";
import { seatView } from "../src/api/rooms.js";
import type { Seat } from "../src/rooms/store.js";
import { AUTO_RETRY_NOTICE_ID, AUTO_RETRY_NOTICE_TEXT, AUTO_RETRY_TEXT, codexErrorOnScreen, isTransientTurnError, isUserTyping } from "../src/terminals/autoRetry.js";
import { TerminalHost, type Companion, type CompanionLink, type Launcher, type TerminalEvent } from "../src/terminals/host.js";
import { HOOK_SCRIPT } from "../src/terminals/launch.js";

const FAKE = resolve(import.meta.dirname, "fixtures", "fakeTerminalAgent.mjs");
const A = "a351c1cc-b89b-4864-b864-b3cdb46bafa8";
const closers: (() => void)[] = [];
afterEach(() => { for (const c of closers.splice(0)) c(); });

const fakeLauncher = (opts?: { acp?: true; companion?: Companion }): Launcher => (req) => ({
  file: process.execPath,
  args: [FAKE],
  env: { ...(process.env as Record<string, string>), FAKE_HOOK_SCRIPT: HOOK_SCRIPT, AGENTSWITCH_TERMINAL_ID: req.id, AGENTSWITCH_TERMINAL_URL: "http://127.0.0.1:9", AGENTSWITCH_TERMINAL_HOOK_TOKEN: req.hookToken },
  hooks: true,
  ...(opts?.acp ? { acp: true as const } : {}),
  ...(opts?.companion ? { companion: opts.companion } : {}),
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
const outText = (events: TerminalEvent[]): string => events.map((e) => (e.type === "snapshot" || e.type === "output" ? e.data : "")).join("");
const hookTokenOf = (host: TerminalHost, id: string): string =>
  (host as unknown as { sessions: Map<string, { hookToken: string }> }).sessions.get(id)!.hookToken;

function seatFor(terminal: string): Seat {
  return { handle: "worker", kind: "session", terminal, joinedAt: 1, addedBy: "you", canAdd: false, byAgent: false, face: null };
}

describe("auto-retry error classifier, Codex screen error parser, and user typing detector", () => {
  it("accepts every transient API/network/5xx/overload error kind", () => {
    const transient = [
      "API Error: Connection error.",
      "Error: read ECONNRESET",
      "Error: socket hang up",
      "TypeError: fetch failed",
      "Error: network error while streaming",
      "Error: Request timed out",
      "Error: context deadline exceeded",
      "Error: 500 Internal Server Error",
      "Error: 502 Bad Gateway",
      "Error: 503 Service Unavailable",
      "Error: 504 Gateway Timeout",
      'API Error: 529 {"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}',
      "Error: 500 Internal error encountered",
      "Error: Internal error encountered",
      "Error: 503.",
      "stream disconnected before completion: error decoding response body",
      "Error: 500 upstream failed after 400ms",
    ];
    for (const msg of transient) expect(isTransientTurnError(msg), msg).toBe(true);
  });

  it("rejects every non-transient error kind (even when mixed with transient words)", () => {
    const nonTransient = [
      "",
      "这一轮出错结束",
      "Error: 这一轮出错结束",
      "API Error: 400 bench: request refused (E400)",
      "API Error: 400.",
      "Error: 400 Bad Request: connection timeout",
      "API Error: 401 Unauthorized",
      "API Error: 403 Forbidden",
      "Error: authentication_failed",
      "Error: invalid_api_key",
      "Error: 429 Too Many Requests",
      "Error: 429 RESOURCE_EXHAUSTED",
      "rate_limit: You have hit your limit, resets at 3pm",
      "Error: usage limit reached, resets in 2h (connection closed)",
      "Error: insufficient_quota",
      "Error: context_length_exceeded",
      "Error: prompt is too long: 210000 tokens > 200000 maximum",
      "Interrupted",
      "API error (attempt 1): context canceled by user",
      "Error: Step interrupted",
      "Error: turn_aborted",
      "Error: permission denied on Bash",
      "在 AgentSwitch 上被拒绝。",
      "the model refused",
      "Error: failed on id_500",
    ];
    for (const msg of nonTransient) expect(isTransientTurnError(msg), msg).toBe(false);
  });

  it("reads Codex's trailing error block above its input prompt and rejects older errors or plain replies", () => {
    expect(codexErrorOnScreen([
      "› fix the bug",
      "■ stream disconnected before completion:",
      "  error decoding response body",
      "",
      "› ",
      "  ? for shortcuts",
    ])).toBe("stream disconnected before completion: error decoding response body");

    expect(codexErrorOnScreen([
      "Error: 503 Service Unavailable",
      "────────────",
      "› ",
      "────────────",
      "gpt-6-sol high",
    ])).toBe("503 Service Unavailable");

    // Trailing error when bottom prompt has not drawn yet still matches.
    expect(codexErrorOnScreen([
      "› fix the bug",
      "■ 503 Service Unavailable",
    ])).toBe("503 Service Unavailable");

    // Old error above a newer turn / answer must NOT match (with or without bottom prompt).
    expect(codexErrorOnScreen([
      "■ stream disconnected before completion",
      "› next question",
      "Here is the answer.",
      "› ",
    ])).toBeNull();
    expect(codexErrorOnScreen([
      "■ stream disconnected before completion",
      "› next question",
      "Here is the answer.",
    ])).toBeNull();

    // Blank line between error and indented answer must NOT merge.
    expect(codexErrorOnScreen([
      "■ stream disconnected",
      "",
      "  indented reply",
      "› ",
    ])).toBeNull();

    // Plain prose mentioning 502 or empty screen must NOT match.
    expect(codexErrorOnScreen(["The log had 502 Bad Gateway", "› "])).toBeNull();
    expect(codexErrorOnScreen(["fake agent ready"])).toBeNull();
    expect(codexErrorOnScreen([])).toBeNull();
  });

  it("ignores terminal focus and mouse tracking reports while catching real keyboard input", () => {
    expect(isUserTyping("\x1b[I")).toBe(false);
    expect(isUserTyping("\x1b[O")).toBe(false);
    expect(isUserTyping("\x1b[<35;10;5M")).toBe(false);
    expect(isUserTyping("\x1b[<0;1;1m\x1b[I")).toBe(false);
    expect(isUserTyping("\x1b[M !#")).toBe(false);
    expect(isUserTyping("a")).toBe(true);
    expect(isUserTyping("\x1b")).toBe(true);
    expect(isUserTyping("\x03")).toBe(true);
    expect(isUserTyping("\r")).toBe(true);
    expect(isUserTyping("\x1b[Ix")).toBe(true);
  });
});

describe("TerminalHost automatic one-shot retry", () => {
  it("retries once on every transient Claude Code StopFailure, posts the notice, suppresses Live Activity/room failed while retrying, stops on 2nd failure, and resets after a successful turn", async () => {
    const failedCalls: string[] = [];
    const host = new TerminalHost({
      launcher: fakeLauncher(),
      choiceLookMs: 20,
      autoRetryDelayMs: 90,
      failed: (id) => failedCalls.push(id),
    });
    closers.push(() => host.closeAll());
    const info = await host.spawn({ harness: "claude-code", cwd: tmpdir() });
    const events: TerminalEvent[] = [];
    host.subscribe(info.id, null, (e) => events.push(e));
    await until(() => host.get(info.id)!.title === "fake agent");
    const token = hookTokenOf(host, info.id);
    const hook = (event: string, payload: Record<string, unknown> = {}) => host.hook(info.id, token, { event, payload });
    const retryCount = () => (outText(events).match(new RegExp(`got: (?:\\x1b\\[[IO]|\\x1b\\[<[\\d;]+[Mm])*${AUTO_RETRY_TEXT}`, "g")) ?? []).length;

    // Empty `❯ ` prompt on screen so inputClear() passes.
    host.write(info.id, "setup-done\r");
    await until(() => host.screen(info.id).rows.some((r) => r.includes("❯")));

    // 1. First transient failure (503): pending -> suppresses opts.failed, Live Activity, and room seat failed.
    await hook("UserPromptSubmit", { prompt: "hi" });
    await hook("StopFailure", { last_assistant_message: "API Error: 503 Service Unavailable" });
    expect(failedCalls).toEqual([]);
    expect(host.lastTurn(info.id)).toMatchObject({ ok: false, retrying: true });
    expect(liveSnapshot(host, Date.now()).ended).toEqual([]);
    expect(seatView(seatFor(info.id), host).failed).toBeNull();

    // Focus/mouse noise during the settle delay must NOT cancel auto-retry.
    host.write(info.id, "\x1b[I\x1b[<35;10;5M");

    // After autoRetryDelayMs: types `继续` once and emits the exact notice without Chinese full stop.
    await until(() => retryCount() === 1);
    const notice = host.get(info.id)!.notices.find((n) => n.id === AUTO_RETRY_NOTICE_ID);
    expect(notice?.text).toBe(AUTO_RETRY_NOTICE_TEXT);
    expect(notice?.text).toBe("连接断了，已自动重试一次");
    expect(notice?.text).not.toContain("。");
    expect(failedCalls).toEqual([]);

    // 2. Retried turn starts and fails a SECOND time -> stops, surfaces failure, calls opts.failed, alerts Live Activity & room seat.
    await hook("UserPromptSubmit", { prompt: AUTO_RETRY_TEXT });
    await hook("StopFailure", { last_assistant_message: "API Error: 502 Bad Gateway" });
    expect(failedCalls).toEqual([info.id]);
    expect(host.lastTurn(info.id)?.ok).toBe(false);
    expect(host.lastTurn(info.id)?.retrying).toBeUndefined();
    expect(liveSnapshot(host, Date.now()).ended.some((e) => e.id === info.id && !e.ok)).toBe(true);
    expect(seatView(seatFor(info.id), host).failed).not.toBeNull();
    await sleep(160);
    expect(retryCount()).toBe(1);

    // 3. A turn that succeeds resets the retry counter -> subsequent transient kinds each retry once.
    const kinds = [
      "API Error: Connection error.",
      "API Error: read ECONNRESET",
      "API Error: socket hang up",
      "API Error: fetch failed",
      "API Error: network timeout",
      "API Error: 500 Internal Server Error",
      "API Error: 504 Gateway Timeout",
      "API Error: 529 overloaded_error",
      'API Error: {"type":"error","error":{"type":"overloaded_error","message":"please try again"}}',
      "API Error: Internal error encountered",
    ];
    let expected = 1;
    for (const msg of kinds) {
      await hook("UserPromptSubmit", { prompt: "ok" });
      await hook("Stop", { last_assistant_message: "done" });
      await hook("UserPromptSubmit", { prompt: "next" });
      await hook("StopFailure", { last_assistant_message: msg });
      expected += 1;
      await until(() => retryCount() === expected);
    }
  });

  it("never retries non-transient StopFailure kinds and calls opts.failed right away", async () => {
    const failedCalls: string[] = [];
    const host = new TerminalHost({ launcher: fakeLauncher(), choiceLookMs: 20, autoRetryDelayMs: 60, failed: (id) => failedCalls.push(id) });
    closers.push(() => host.closeAll());
    const info = await host.spawn({ harness: "claude-code", cwd: tmpdir() });
    const events: TerminalEvent[] = [];
    host.subscribe(info.id, null, (e) => events.push(e));
    await until(() => host.get(info.id)!.title === "fake agent");
    host.write(info.id, "setup-done\r");
    await until(() => host.screen(info.id).rows.some((r) => r.includes("❯")));
    const token = hookTokenOf(host, info.id);
    const hook = (event: string, payload: Record<string, unknown> = {}) => host.hook(info.id, token, { event, payload });

    const cases = [
      { error: "unknown", last_assistant_message: "API Error: 400 bench: request refused (E400)" },
      { error: "authentication_error", last_assistant_message: "API Error: 401 Unauthorized" },
      { error: "permission_error", last_assistant_message: "API Error: 403 Forbidden" },
      { error: "rate_limit", error_details: "You have hit your limit, resets at 3pm" },
      { error: "invalid_request", last_assistant_message: "API Error: context_length_exceeded" },
      { error: "cancelled", last_assistant_message: "context canceled by user" },
      { error: "permission", last_assistant_message: "permission denied" },
    ];
    for (const payload of cases) {
      const before = failedCalls.length;
      await hook("UserPromptSubmit", { prompt: "hi" });
      await hook("StopFailure", payload);
      expect(failedCalls.length).toBe(before + 1);
      expect(host.lastTurn(info.id)?.retrying).toBeUndefined();
    }
    await sleep(140);
    expect(outText(events)).not.toContain(`got: ${AUTO_RETRY_TEXT}`);
    expect(host.get(info.id)!.notices.find((n) => n.id === AUTO_RETRY_NOTICE_ID)).toBeUndefined();
  });

  it("cancels or blocks auto-retry on user typing, non-empty input, a list on screen, agent's own retry line, or autoRetry: false", async () => {
    const failedCalls: string[] = [];
    const host = new TerminalHost({ launcher: fakeLauncher(), choiceLookMs: 20, autoRetryDelayMs: 110, failed: (id) => failedCalls.push(id) });
    closers.push(() => host.closeAll());
    const info = await host.spawn({ harness: "claude-code", cwd: tmpdir() });
    const events: TerminalEvent[] = [];
    host.subscribe(info.id, null, (e) => events.push(e));
    await until(() => host.get(info.id)!.title === "fake agent");
    const token = hookTokenOf(host, info.id);
    const hook = (event: string, payload: Record<string, unknown> = {}) => host.hook(info.id, token, { event, payload });

    // 1. User types during settle delay -> cancels immediately and triggers deferred opts.failed.
    host.write(info.id, "setup-done\r");
    await until(() => host.screen(info.id).rows.some((r) => r.includes("❯")));
    await hook("UserPromptSubmit", { prompt: "a" });
    await hook("StopFailure", { last_assistant_message: "API Error: 503 Service Unavailable" });
    expect(failedCalls).toHaveLength(0);
    expect(host.lastTurn(info.id)?.retrying).toBe(true);
    host.write(info.id, "wait");
    expect(failedCalls).toHaveLength(1);
    expect(host.lastTurn(info.id)?.retrying).toBeUndefined();
    await sleep(160);
    expect(outText(events)).not.toContain(`got: ${AUTO_RETRY_TEXT}`);

    // 2. Non-empty input already in box -> blocked at timer fire, deferred opts.failed called.
    host.write(info.id, "\rtyped half a draft\r");
    await until(() => host.screen(info.id).rows.some((r) => r.includes("half a draft")));
    await hook("UserPromptSubmit", { prompt: "b" });
    await hook("StopFailure", { last_assistant_message: "API Error: ECONNRESET" });
    expect(failedCalls).toHaveLength(1);
    await until(() => failedCalls.length === 2);
    expect(host.lastTurn(info.id)?.retrying).toBeUndefined();
    expect(outText(events)).not.toContain(`got: ${AUTO_RETRY_TEXT}`);

    // 3. List pops up on screen during settle delay (without user typing) -> blocked, deferred opts.failed called.
    host.write(info.id, "setup-done\r");
    await until(() => !host.screen(info.id).rows.some((r) => r.includes("half a draft")));
    host.write(info.id, "menu-in 30\r");
    await hook("UserPromptSubmit", { prompt: "c" });
    await hook("StopFailure", { last_assistant_message: "API Error: 502 Bad Gateway" });
    await until(() => failedCalls.length === 3);
    expect(host.lastTurn(info.id)?.retrying).toBeUndefined();
    expect(outText(events)).not.toContain(`got: ${AUTO_RETRY_TEXT}`);

    // 4. Agent's own retry line on screen -> does not schedule auto-retry.
    host.write(info.id, "\x1b\rretry\r");
    await until(() => host.screen(info.id).rows.some((r) => r.includes("Retrying in 5 seconds")));
    await hook("UserPromptSubmit", { prompt: "d" });
    await hook("StopFailure", { last_assistant_message: "API Error: Connection error." });
    expect(failedCalls).toHaveLength(4);
    expect(host.lastTurn(info.id)?.retrying).toBeUndefined();
    await sleep(150);
    expect(outText(events)).not.toContain(`got: ${AUTO_RETRY_TEXT}`);

    // 5. `autoRetry: false` disables automatic retry entirely.
    const offFailed: string[] = [];
    const offHost = new TerminalHost({ launcher: fakeLauncher(), choiceLookMs: 20, autoRetry: false, autoRetryDelayMs: 40, failed: (id) => offFailed.push(id) });
    closers.push(() => offHost.closeAll());
    const offInfo = await offHost.spawn({ harness: "claude-code", cwd: tmpdir() });
    const offEvents: TerminalEvent[] = [];
    offHost.subscribe(offInfo.id, null, (e) => offEvents.push(e));
    await until(() => offHost.get(offInfo.id)!.title === "fake agent");
    offHost.write(offInfo.id, "setup-done\r");
    await until(() => offHost.screen(offInfo.id).rows.some((r) => r.includes("❯")));
    const offToken = hookTokenOf(offHost, offInfo.id);
    await offHost.hook(offInfo.id, offToken, { event: "UserPromptSubmit", payload: { prompt: "e" } });
    await offHost.hook(offInfo.id, offToken, { event: "StopFailure", payload: { last_assistant_message: "API Error: 503 Service Unavailable" } });
    expect(offFailed).toEqual([offInfo.id]);
    await sleep(120);
    expect(outText(offEvents)).not.toContain(`got: ${AUTO_RETRY_TEXT}`);
  });

  it("handles Codex screen errors (immediate and delayed after OSC 7501), and skips bare or 400 errors", async () => {
    const host = new TerminalHost({ launcher: fakeLauncher(), choiceLookMs: 20, autoRetryDelayMs: 80, codexErrorLookMs: 60 });
    closers.push(() => host.closeAll());
    const info = await host.spawn({ harness: "codex", cwd: tmpdir() });
    const events: TerminalEvent[] = [];
    host.subscribe(info.id, null, (e) => events.push(e));
    await until(() => host.get(info.id)!.title === "fake agent");
    const token = hookTokenOf(host, info.id);
    const hook = (event: string, payload: Record<string, unknown> = {}) => host.hook(info.id, token, { event, payload });
    const retryCount = () => (outText(events).match(new RegExp(`got: (?:\\x1b\\[[IO]|\\x1b\\[<[\\d;]+[Mm])*${AUTO_RETRY_TEXT}`, "g")) ?? []).length;

    // Bare `state error` with no error block on screen -> does NOT retry.
    await hook("UserPromptSubmit");
    host.write(info.id, "state error\r");
    await until(() => host.get(info.id)!.status === "idle");
    await sleep(180);
    expect(retryCount()).toBe(0);

    // Non-transient `■ 400 Bad Request` -> does NOT retry.
    await hook("UserPromptSubmit");
    host.write(info.id, "codex-err 400 Bad Request\r");
    await until(() => host.get(info.id)!.status === "idle");
    await sleep(180);
    expect(retryCount()).toBe(0);

    // Transient `■ stream disconnected before completion` -> retries once.
    await hook("UserPromptSubmit");
    host.write(info.id, "codex-err stream disconnected before completion\r");
    await until(() => retryCount() === 1);
    expect(host.get(info.id)!.notices.find((n) => n.id === AUTO_RETRY_NOTICE_ID)?.text).toBe(AUTO_RETRY_NOTICE_TEXT);

    // Success resets -> delayed screen error after OSC 7501 (`codex-err-late`) also retries once.
    await hook("UserPromptSubmit");
    await hook("Stop", { last_assistant_message: "ok" });
    await hook("UserPromptSubmit");
    host.write(info.id, "codex-err-late 502 Bad Gateway\r");
    await until(() => retryCount() === 2);
  });

  it("handles Antigravity Internal error encountered (including late 2nd error step without looping) and suppresses opts.failed during retry", async () => {
    let agyErr: { at: number; text: string } | null = null;
    const failedCalls: string[] = [];
    const host = new TerminalHost({
      launcher: fakeLauncher(),
      choiceLookMs: 20,
      autoRetryDelayMs: 80,
      agyErrorLookMs: 60,
      agyError: () => agyErr,
      failed: (id) => failedCalls.push(id),
    });
    closers.push(() => host.closeAll());
    const info = await host.spawn({ harness: "agy", cwd: tmpdir() });
    const events: TerminalEvent[] = [];
    host.subscribe(info.id, null, (e) => events.push(e));
    await until(() => host.get(info.id)!.title === "fake agent");
    host.write(info.id, "agy-answer\r");
    await until(() => host.screen(info.id).rows.some((r) => r.trim() === ">"));
    const token = hookTokenOf(host, info.id);
    let at = 1;
    const says = (agent_state: string) => host.hook(info.id, token, { event: "AgyStatus", payload: { at: ++at, agent_state, session_id: A } });
    const retryCount = () => (outText(events).match(new RegExp(`got: (?:\\x1b\\[[IO]|\\x1b\\[<[\\d;]+[Mm])*${AUTO_RETRY_TEXT}`, "g")) ?? []).length;

    // 1. User #2616 case: agy status says `error`, agyError has `Error: 500 Internal error encountered`.
    await says("working");
    agyErr = { at: Date.now() + 10, text: "Error: 500 Internal error encountered" };
    await says("error");
    expect(failedCalls).toEqual([]);
    await until(() => retryCount() === 1);
    expect(host.get(info.id)!.notices.find((n) => n.id === AUTO_RETRY_NOTICE_ID)?.text).toBe(AUTO_RETRY_NOTICE_TEXT);

    // 2. Retried turn fails a 2nd time with status `idle` and a LATE error step -> must NOT retry a 2nd time!
    await says("working");
    await says("idle");
    agyErr = { at: Date.now() + 20, text: "Error: 500 Internal error encountered" };
    await until(() => host.lastTurn(info.id)?.ok === false && host.lastTurn(info.id)?.retrying === undefined);
    await sleep(160);
    expect(retryCount()).toBe(1);

    // 3. A clean turn (no new error step) resets after agyErrorLookMs -> next 500 retries once again.
    await says("working");
    await says("idle");
    await sleep(100);
    await says("working");
    agyErr = { at: Date.now() + 30, text: "Error: 500 Internal error encountered" };
    await says("idle");
    await until(() => retryCount() === 2);
  });

  it("handles OpenCode companion, Grok StopFailure, ACP AcpTurnEnd (skipping start/cancelled), and skips native pi", async () => {
    // 1. OpenCode companion `failed` -> calls `companion.say("继续")`.
    let link!: CompanionLink;
    const said: string[] = [];
    const companion: Companion = {
      start: async () => null,
      attach: (l) => { link = l; },
      stop: () => undefined,
      say: async (text) => { said.push(text); return true; },
    };
    // Make start() return args/env so host attaches the companion.
    const ocHost = new TerminalHost({
      launcher: (req) => ({
        file: process.execPath,
        args: [FAKE],
        env: { ...(process.env as Record<string, string>), FAKE_HOOK_SCRIPT: HOOK_SCRIPT, AGENTSWITCH_TERMINAL_ID: req.id, AGENTSWITCH_TERMINAL_URL: "http://127.0.0.1:9", AGENTSWITCH_TERMINAL_HOOK_TOKEN: req.hookToken },
        hooks: false,
        companion: { ...companion, start: async () => ({ args: [FAKE], env: { ...(process.env as Record<string, string>), FAKE_HOOK_SCRIPT: HOOK_SCRIPT } }) },
      }),
      autoRetryDelayMs: 60,
    });
    closers.push(() => ocHost.closeAll());
    const oc = await ocHost.spawn({ harness: "opencode", cwd: tmpdir() });
    link.status("working");
    link.failed!("Error: ECONNRESET");
    // Room delivery (`say`) waits while auto-retry is pending.
    expect(await ocHost.say(oc.id, "from room")).toBe(false);
    await until(() => said.length === 1);
    expect(said).toEqual([AUTO_RETRY_TEXT]);
    expect(ocHost.get(oc.id)!.notices.find((n) => n.id === AUTO_RETRY_NOTICE_ID)?.text).toBe(AUTO_RETRY_NOTICE_TEXT);
    // 2nd failure stops; success resets.
    link.status("working");
    link.failed!("Error: 503 Service Unavailable");
    await sleep(120);
    expect(said).toHaveLength(1);
    link.status("working");
    link.status("idle");
    link.status("working");
    link.failed!("Error: 503 Service Unavailable");
    await until(() => said.length === 2);

    // 2. Grok StopFailure -> retries once.
    const grokHost = new TerminalHost({ launcher: fakeLauncher(), choiceLookMs: 20, autoRetryDelayMs: 60 });
    closers.push(() => grokHost.closeAll());
    const grok = await grokHost.spawn({ harness: "grok", cwd: tmpdir() });
    const grokEvents: TerminalEvent[] = [];
    grokHost.subscribe(grok.id, null, (e) => grokEvents.push(e));
    await until(() => grokHost.get(grok.id)!.title === "fake agent");
    grokHost.write(grok.id, "setup-done\r");
    await until(() => grokHost.screen(grok.id).rows.some((r) => r.includes("❯")));
    const gTok = hookTokenOf(grokHost, grok.id);
    await grokHost.hook(grok.id, gTok, { event: "UserPromptSubmit", payload: {} });
    await grokHost.hook(grok.id, gTok, { event: "StopFailure", payload: { error: "connection_error", error_details: "socket hang up" } });
    await until(() => outText(grokEvents).includes(`got: ${AUTO_RETRY_TEXT}`));

    // 3. ACP terminal (including pi over ACP) retries on transient AcpTurnEnd, skips `start: true` and `cancelled: true`.
    const acpHost = new TerminalHost({ launcher: fakeLauncher({ acp: true }), autoRetryDelayMs: 60 });
    closers.push(() => acpHost.closeAll());
    const acp = await acpHost.spawn({ harness: "pi", cwd: tmpdir() });
    const acpEvents: TerminalEvent[] = [];
    acpHost.subscribe(acp.id, null, (e) => acpEvents.push(e));
    await until(() => outText(acpEvents).includes("fake agent ready"));
    const aTok = hookTokenOf(acpHost, acp.id);
    await acpHost.hook(acp.id, aTok, { event: "AcpTurnStart", payload: {} });
    await acpHost.hook(acp.id, aTok, { event: "AcpTurnEnd", payload: { error: "503 Service Unavailable", start: true } });
    await acpHost.hook(acp.id, aTok, { event: "AcpTurnStart", payload: {} });
    await acpHost.hook(acp.id, aTok, { event: "AcpTurnEnd", payload: { error: "503 Service Unavailable", cancelled: true } });
    await sleep(120);
    expect(outText(acpEvents)).not.toContain(AUTO_RETRY_TEXT);
    await acpHost.hook(acp.id, aTok, { event: "AcpTurnStart", payload: {} });
    await acpHost.hook(acp.id, aTok, { event: "AcpTurnEnd", payload: { error: "503 Service Unavailable" } });
    await until(() => outText(acpEvents).includes(AUTO_RETRY_TEXT));
    expect(acpHost.get(acp.id)!.notices.find((n) => n.id === AUTO_RETRY_NOTICE_ID)?.text).toBe(AUTO_RETRY_NOTICE_TEXT);

    // 4. Native pi (non-ACP) is skipped for now.
    const piHost = new TerminalHost({ launcher: fakeLauncher(), autoRetryDelayMs: 60 });
    closers.push(() => piHost.closeAll());
    const pi = await piHost.spawn({ harness: "pi", cwd: tmpdir() });
    const piEvents: TerminalEvent[] = [];
    piHost.subscribe(pi.id, null, (e) => piEvents.push(e));
    await until(() => piHost.get(pi.id)!.title === "fake agent");
    const pTok = hookTokenOf(piHost, pi.id);
    await piHost.hook(pi.id, pTok, { event: "PiAgentStart", payload: {} });
    await piHost.hook(pi.id, pTok, { event: "PiAgentEnd", payload: { error: "503 Service Unavailable" } });
    await sleep(140);
    expect(outText(piEvents)).not.toContain(`got: ${AUTO_RETRY_TEXT}`);
  });
});
