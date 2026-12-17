/** Claude Code background-running recovery notices & actions (#2939, #2940):
 *  - Detects Claude Code's "That session is running in the background (<id>)" exit message on non-forked resume,
 *    strictly validating `<id>` as hex or UUID and attaching fixed `bg-running` notice + 3 actions.
 *  - `POST /terminals/:id/notice-action` supports `attach` (plain `claude attach <bgId>`, no hooks, `openTerminalView`,
 *    simple-view notice, never joins/follows room seats), `stop-resume` (`claude stop <bgId>` via argv array then
 *    resume, keeping old terminal + error notice on failure), and `fork` (`--resume --fork-session`).
 *  - Room seats belonging to the exited terminal are explicitly rebound across all rooms on `stop-resume` and `fork`,
 *    without relaxing normal `follow()` exclusion of forked terminals; `attach` is excluded from both `follow()` and
 *    manual room add/rebind endpoints. */

import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, describe, expect, it } from "vitest";
import { createApp } from "../src/api/app.js";
import { runningOf, seatLive } from "../src/api/rooms.js";
import { roomOrg } from "../src/api/roomOrg.js";
import { defaultCwdRules } from "../src/api/cwdPolicy.js";
import { loadTargets } from "../src/models/targets.js";
import { RoomDelivery } from "../src/rooms/delivery.js";
import { follow } from "../src/rooms/follow.js";
import { RoomKit } from "../src/rooms/kit.js";
import { RoomStore } from "../src/rooms/store.js";
import { TerminalAudit } from "../src/terminals/audit.js";
import {
  BG_ATTACH_NOTICE,
  BG_ATTACH_TEXT,
  BG_RUNNING_ACTIONS,
  BG_RUNNING_NOTICE,
  BG_RUNNING_TEXT,
  BG_STOPPED_ACTIONS,
  CLAUDE_BG_ID,
  TerminalHost,
  claudeBgRunningId,
  type LaunchRequest,
  type Launcher,
} from "../src/terminals/host.js";
import { agentLauncher } from "../src/terminals/launch.js";
import { DEFAULT_STYLE } from "../src/terminals/style.js";
import { Uploads } from "../src/files/uploads.js";

const FAKE = join(import.meta.dirname, "fixtures", "fakeTerminalAgent.mjs");
const SLEEP_MS = (ms: number) => new Promise((r) => setTimeout(r, ms));
const until = async (ok: () => boolean, ms = 5000) => {
  const end = Date.now() + ms;
  while (!ok()) {
    if (Date.now() > end) throw new Error("timed out");
    await SLEEP_MS(15);
  }
};

function hookTokenOf(host: TerminalHost, id: string): string {
  return (host as unknown as { sessions: Map<string, { hookToken: string }> }).sessions.get(id)!.hookToken;
}

describe("Claude Code background-running recovery (#2939, #2940)", () => {
  const closers: (() => void)[] = [];
  afterEach(() => { for (const c of closers.splice(0)) c(); });

  it("strictly validates bgId (hex/UUID only) and rejects malformed or injected output", () => {
    const ansiMsg = "\x1b[31mThat session is running in the background (6b39acd7). Run `claude attach 6b39acd7` to open it, or `claude stop 6b39acd7` first to resume it here. Add --fork-session to branch off a copy instead.\x1b[0m\r\n";
    expect(claudeBgRunningId(ansiMsg)).toBe("6b39acd7");

    const uuid = "6b39acd7-1111-4222-8333-abcdef012345";
    expect(claudeBgRunningId(`That session is running in the background (${uuid}). Run \`claude attach ${uuid}\` to open it, or \`claude stop ${uuid}\` first to resume it here. Add --fork-session to branch off a copy instead.`)).toBe(uuid);

    // Reject shell injection / non-hex / trailing junk / mismatched ids / missing --fork-session.
    expect(claudeBgRunningId("That session is running in the background (6b39acd7;id). Run `claude attach 6b39acd7;id` or `claude stop 6b39acd7;id`. Add --fork-session")).toBeNull();
    expect(claudeBgRunningId("That session is running in the background (6b39acd7). Run `claude attach 6b39acd7XYZ` to open it, or `claude stop 6b39acd7` first to resume it here. Add --fork-session to branch off a copy instead.")).toBeNull();
    expect(claudeBgRunningId("That session is running in the background (6b39acd7). Run `claude attach 11111111` or `claude stop 6b39acd7`. Add --fork-session")).toBeNull();
    expect(claudeBgRunningId("That session is running in the background (6b39acd7). Run `claude attach 6b39acd7` or `claude stop 6b39acd7`.")).toBeNull();
    expect(CLAUDE_BG_ID.test("6b39acd7")).toBe(true);
    expect(CLAUDE_BG_ID.test("--help")).toBe(false);
    expect(CLAUDE_BG_ID.test("6b39acd7; rm -rf /")).toBe(false);
  });

  it("agentLauncher builds plain argv `claude attach <bgId>` with hooks=false and no --settings/--resume", () => {
    const dir = mkdtempSync(join(tmpdir(), "as-bg-launch-"));
    closers.push(() => rmSync(dir, { recursive: true, force: true }));
    const launcher = agentLauncher({
      binaries: { "claude-code": "/usr/local/bin/claude" },
      hookUrl: () => "http://127.0.0.1:4711",
      stateDir: dir,
    });
    const plan = launcher({
      id: "t1",
      harness: "claude-code",
      cwd: dir,
      mode: "manual",
      attachedBg: "6b39acd7",
      configHome: join(dir, "claude-profile"),
      hookToken: "tok",
    });
    expect(plan.file).toBe("/usr/local/bin/claude");
    expect(plan.args).toEqual(["attach", "6b39acd7"]);
    expect(plan.hooks).toBe(false);
    expect(plan.env.CLAUDE_CONFIG_DIR).toBe(join(dir, "claude-profile"));

    expect(() => launcher({
      id: "t2",
      harness: "claude-code",
      cwd: dir,
      mode: "manual",
      attachedBg: "6b39acd7;echo",
      hookToken: "tok",
    })).toThrow(/invalid Claude background session id/);
  });

  function makeEnv(opts: {
    failResumeBg?: boolean;
    fastFail?: boolean;
    slowFailMs?: number;
    intro?: string;
    hangMs?: number;
    recoverWaitMs?: number;
    stopResult?: { ok: boolean; error?: string };
    onSpawn?: (req: LaunchRequest) => void;
    failNextSpawn?: () => boolean;
  } = {}) {
    const dir = mkdtempSync(join(tmpdir(), opts.fastFail ? "review-fastfail-" : "as-bg-recover-"));
    closers.push(() => rmSync(dir, { recursive: true, force: true }));
    const stopped: { bgId: string; cwd: string; configHome?: string }[] = [];
    const requests: LaunchRequest[] = [];
    const launcher: Launcher = (req) => {
      requests.push(req);
      opts.onSpawn?.(req);
      if (opts.failNextSpawn?.()) throw new Error("spawn failed");
      if (opts.slowFailMs && requests.length > 1) {
        const pre = opts.intro ? `process.stdout.write(${JSON.stringify(opts.intro)});` : "";
        return { file: process.execPath, args: ["-e", `${pre}setTimeout(() => process.exit(1), ${opts.slowFailMs})`], env: { PATH: "/usr/bin" }, hooks: !req.attachedBg };
      }
      if (opts.hangMs && requests.length > 1) {
        return { file: process.execPath, args: ["-e", `process.on("SIGHUP", () => {}); setTimeout(() => {}, ${opts.hangMs})`], env: { PATH: "/usr/bin" }, hooks: !req.attachedBg };
      }
      if (opts.fastFail && requests.length > 1) {
        return { file: process.execPath, args: ["-e", "process.exit(1)"], env: { PATH: "/usr/bin" }, hooks: !req.attachedBg };
      }
      if (req.harness === "claude-code" && req.resume && !req.fork && opts.failResumeBg) {
        // Print exact Claude Code background-running error and exit 1.
        const script = `process.stdout.write("\\x1b[31mThat session is running in the background (6b39acd7). Run \`claude attach 6b39acd7\` to open it, or \`claude stop 6b39acd7\` first to resume it here. Add --fork-session to branch off a copy instead.\\x1b[0m\\r\\n"); setTimeout(() => process.exit(1), 20);`;
        return { file: process.execPath, args: ["-e", script], env: { ...(process.env as Record<string, string>) }, hooks: true };
      }
      if (req.attachedBg) {
        // Real `claude attach` draws an interactive prompt (`❯ `); emit it explicitly for readiness (#3692).
        const script = `process.stdout.write("\\x1b[2J\\x1b[H❯ \\r\\n"); setInterval(() => {}, 1000);`;
        return { file: process.execPath, args: ["-e", script], env: { ...(process.env as Record<string, string>), AGENTSWITCH_TERMINAL_ID: req.id }, hooks: false };
      }
      return { file: process.execPath, args: [FAKE], env: { ...(process.env as Record<string, string>), AGENTSWITCH_TERMINAL_ID: req.id }, hooks: true };
    };
    const host = new TerminalHost({ launcher, choiceLookMs: 20, killGraceMs: 200 });
    closers.push(() => host.closeAll());
    const rooms = new RoomStore(dir);
    const app = createApp({
      targets: loadTargets(join(import.meta.dirname, "..", "config", "targets.yaml")),
      uploads: new Uploads(join(dir, "uploads")),
      version: "0.0.0-test",
      cwdRules: defaultCwdRules({}, dir),
      rooms,
      terminals: {
        host,
        audit: new TerminalAudit(join(dir, "audit.jsonl")),
        agents: ["claude-code"],
        style: () => DEFAULT_STYLE,
        elsewhere: async () => null,
        stopClaudeBg: async (bgId, o) => {
          stopped.push({ bgId, ...o });
          return opts.stopResult ?? { ok: true };
        },
        ...(opts.recoverWaitMs !== undefined ? { recoverWaitMs: opts.recoverWaitMs } : {}),
      },
    });
    return { dir, host, rooms, app, stopped, requests };
  }

  it("attaches bg-running notice with 3 buttons on exited resume, handles stop-resume failure & success, and rebinds seats across two rooms (#2939, #2940)", async () => {
    let failResumeBg = true;
    const stopState = { ok: false };
    const env = makeEnv({
      failResumeBg: true,
      stopResult: stopState,
      onSpawn: () => {},
    });
    // Allow second resume (after stop) to stay alive by toggling launcher behavior via closure:
    // Re-create with controllable launcher:
    const dir = mkdtempSync(join(tmpdir(), "as-bg-stop-"));
    closers.push(() => rmSync(dir, { recursive: true, force: true }));
    const stopped: { bgId: string; cwd: string }[] = [];
    const requests: LaunchRequest[] = [];
    const launcher: Launcher = (req) => {
      requests.push(req);
      if (req.harness === "claude-code" && req.resume && !req.fork && failResumeBg) {
        const script = `process.stdout.write("\\x1b[31mThat session is running in the background (6b39acd7). Run \`claude attach 6b39acd7\` to open it, or \`claude stop 6b39acd7\` first to resume it here. Add --fork-session to branch off a copy instead.\\x1b[0m\\r\\n"); setTimeout(() => process.exit(1), 20);`;
        return { file: process.execPath, args: ["-e", script], env: { ...(process.env as Record<string, string>) }, hooks: true };
      }
      return { file: process.execPath, args: [FAKE], env: { ...(process.env as Record<string, string>), AGENTSWITCH_TERMINAL_ID: req.id }, hooks: !req.attachedBg };
    };
    const host = new TerminalHost({ launcher, choiceLookMs: 20, killGraceMs: 200 });
    closers.push(() => host.closeAll());
    const rooms = new RoomStore(dir);
    const app = createApp({
      targets: loadTargets(join(import.meta.dirname, "..", "config", "targets.yaml")),
      uploads: new Uploads(join(dir, "uploads")),
      version: "0.0.0-test",
      cwdRules: defaultCwdRules({}, dir),
      rooms,
      terminals: {
        host,
        audit: new TerminalAudit(join(dir, "audit.jsonl")),
        agents: ["claude-code"],
        style: () => DEFAULT_STYLE,
        elsewhere: async () => null,
        stopClaudeBg: async (bgId, o) => {
          stopped.push({ bgId, cwd: o.cwd });
          return { ok: stopState.ok };
        },
      },
    });
    void env;

    const sessionId = "6b39acd7-1111-4222-8333-abcdef012345";
    const old = await host.spawn({ harness: "claude-code", cwd: dir, resume: sessionId, mode: "auto", name: "lead" });
    await until(() => host.get(old.id)?.status === "exited");

    const exitedInfo = host.get(old.id)!;
    const notice = exitedInfo.notices.find((n) => n.id === BG_RUNNING_NOTICE);
    expect(notice).toBeDefined();
    expect(notice?.text).toBe(BG_RUNNING_TEXT);
    expect(notice?.text).not.toContain("6b39acd7");
    expect(notice?.actions).toEqual(BG_RUNNING_ACTIONS);
    expect(notice?.actions?.find((a) => a.id === "stop-resume")?.confirm).toBe("会停掉它手上正在干的活，对话保留");

    // Seat the exited terminal in TWO rooms (room1 with session id, room2 WITHOUT session id).
    const r1 = rooms.create({ name: "群一" });
    const r2 = rooms.create({ name: "群二" });
    const s1 = rooms.seat(r1.id, { terminal: old.id, was: { agent: "claude-code", name: "lead", cwd: dir, model: null, profile: null } });
    rooms.note(r1.id, s1.handle, { id: sessionId, cwd: dir });
    const s2 = rooms.seat(r2.id, { terminal: old.id, was: { agent: "claude-code", name: "lead", cwd: dir, model: null, profile: null } });

    // 1. Failure path: stopClaudeBg fails -> 502, old terminal KEPT with failure notice + 3 buttons.
    const failRes = await app.request(`/terminals/${old.id}/notice-action`, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ noticeId: BG_RUNNING_NOTICE, action: "stop-resume", confirmed: true }),
    });
    expect(failRes.status).toBe(502);
    expect(stopped).toEqual([{ bgId: "6b39acd7", cwd: dir }]);
    expect(host.get(old.id)).not.toBeNull();
    expect(host.get(old.id)!.notices.find((n) => n.id === BG_RUNNING_NOTICE)?.text).toContain("失败");
    expect(host.get(old.id)!.notices.find((n) => n.id === BG_RUNNING_NOTICE)?.actions).toEqual(BG_RUNNING_ACTIONS);

    // 2. Success path: stopClaudeBg succeeds -> resumes, receives main SessionStart, rebinds BOTH rooms' seats, removes old terminal.
    stopState.ok = true;
    failResumeBg = false;
    const okPending = app.request(`/terminals/${old.id}/notice-action`, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ noticeId: BG_RUNNING_NOTICE, action: "stop-resume", confirmed: true }),
    });
    await until(() => host.list().some((x) => Boolean(x.startingRecover)));
    const freshResume = host.list().find((x) => x.startingRecover)!;
    await host.hook(freshResume.id, hookTokenOf(host, freshResume.id), { event: "SessionStart", payload: { session_id: sessionId } });
    const okRes = await okPending;
    expect(okRes.status).toBe(201);
    const body = (await okRes.json()) as { terminal: { id: string; resumedFrom: string; forked: boolean }; openTerminalView?: boolean };
    expect(body.openTerminalView).toBeUndefined();
    expect(body.terminal.resumedFrom).toBe(sessionId);
    expect(body.terminal.forked).toBe(false);
    expect(host.get(old.id)).toBeNull();

    // Both rooms rebound to the new terminal.
    expect(rooms.get(r1.id).seats.find((s) => s.handle === s1.handle)?.terminal).toBe(body.terminal.id);
    expect(rooms.get(r2.id).seats.find((s) => s.handle === s2.handle)?.terminal).toBe(body.terminal.id);
  });

  it("attach opens terminal view with fixed notice, no hooks, never follows/joins rooms; fork rebinds two rooms and notes new session (#2939, #2940)", async () => {
    const { dir, host, rooms, app } = makeEnv({ failResumeBg: true });
    const sessionId = "6b39acd7-2222-4333-8444-abcdef012345";

    // Spawn exited resumed terminal seated in two rooms (one without session id, same name "lead").
    const oldAttach = await host.spawn({ harness: "claude-code", cwd: dir, resume: sessionId, name: "lead" });
    await until(() => host.get(oldAttach.id)?.status === "exited");
    const r1 = rooms.create({ name: "群A" });
    const r2 = rooms.create({ name: "群B" });
    const a1 = rooms.seat(r1.id, { terminal: oldAttach.id, was: { agent: "claude-code", name: "lead", cwd: dir, model: null, profile: null } });
    const a2 = rooms.seat(r2.id, { terminal: oldAttach.id, was: { agent: "claude-code", name: "lead", cwd: dir, model: null, profile: null } });

    // Action: attach
    const attachRes = await app.request(`/terminals/${oldAttach.id}/notice-action`, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ noticeId: BG_RUNNING_NOTICE, action: "attach" }),
    });
    expect(attachRes.status).toBe(201);
    const attached = (await attachRes.json()) as { terminal: { id: string; hooks: boolean; attachedBg?: boolean; notices: { id: string; text: string }[] }; openTerminalView?: boolean };
    expect(attached.openTerminalView).toBe(true);
    expect(attached.terminal.hooks).toBe(false);
    expect(attached.terminal.attachedBg).toBe(true);
    expect(attached.terminal.notices).toEqual([expect.objectContaining({ id: BG_ATTACH_NOTICE, text: BG_ATTACH_TEXT })]);
    expect(host.get(oldAttach.id)).toBeNull();

    // Neither room followed the attach terminal, even after follow() runs with matching name "lead" and no session id!
    follow(rooms, host.list().map(runningOf));
    expect(rooms.get(r1.id).seats.find((s) => s.handle === a1.handle)?.terminal).toBe(oldAttach.id);
    expect(rooms.get(r2.id).seats.find((s) => s.handle === a2.handle)?.terminal).toBe(oldAttach.id);

    // Manual add and manual rebind both reject the attach terminal with 409.
    const addRes = await app.request(`/rooms/${r1.id}/seats`, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ terminal: attached.terminal.id }),
    });
    expect(addRes.status).toBe(409);
    const takeRes = await app.request(`/rooms/${r1.id}/seats/${a1.handle}/terminal`, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ terminal: attached.terminal.id }),
    });
    expect(takeRes.status).toBe(409);

    // Now test `fork` on a fresh exited terminal seated in two rooms (one without session id):
    const oldFork = await host.spawn({ harness: "claude-code", cwd: dir, resume: sessionId, name: "worker" });
    await until(() => host.get(oldFork.id)?.status === "exited");
    const f1 = rooms.seat(r1.id, { terminal: oldFork.id, was: { agent: "claude-code", name: "worker", cwd: dir, model: null, profile: null } });
    rooms.note(r1.id, f1.handle, { id: sessionId, cwd: dir });
    const f2 = rooms.seat(r2.id, { terminal: oldFork.id, was: { agent: "claude-code", name: "worker", cwd: dir, model: null, profile: null } });

    const forkPending = app.request(`/terminals/${oldFork.id}/notice-action`, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ noticeId: BG_RUNNING_NOTICE, action: "fork" }),
    });
    await until(() => host.list().some((x) => Boolean(x.startingRecover)));
    const freshFork = host.list().find((x) => x.startingRecover)!;
    const newSessionId = "99999999-aaaa-4bbb-8ccc-1234567890ab";
    await host.hook(freshFork.id, hookTokenOf(host, freshFork.id), {
      event: "SessionStart",
      payload: { session_id: newSessionId },
    });
    const forkRes = await forkPending;
    expect(forkRes.status).toBe(201);
    const forked = (await forkRes.json()) as { terminal: { id: string; forked: boolean; resumedFrom: string } };
    expect(forked.terminal.forked).toBe(true);
    expect(forked.terminal.resumedFrom).toBe(sessionId);
    expect(host.get(oldFork.id)).toBeNull();

    // Both rooms rebound to the forked terminal and noted with the new session id.
    follow(rooms, host.list().map(runningOf));
    expect(rooms.get(r1.id).seats.find((s) => s.handle === f1.handle)?.terminal).toBe(forked.terminal.id);
    expect(rooms.get(r2.id).seats.find((s) => s.handle === f2.handle)?.terminal).toBe(forked.terminal.id);
    expect(rooms.get(r1.id).seats.find((s) => s.handle === f1.handle)?.session?.id).toBe(newSessionId);
    expect(rooms.get(r2.id).seats.find((s) => s.handle === f2.handle)?.session?.id).toBe(newSessionId);

    // Normal forked terminal (not via notice-action) still does NOT steal an ended seat via follow().
    const normalFork = await host.spawn({ harness: "claude-code", cwd: dir, resume: sessionId, fork: true, name: "normal-fork" });
    const endedRoom = rooms.create({ name: "群C" });
    const endedSeat = rooms.seat(endedRoom.id, { terminal: "dead9999", was: { agent: "claude-code", name: "orig", cwd: dir, model: null, profile: null } });
    rooms.note(endedRoom.id, endedSeat.handle, { id: sessionId, cwd: dir });
    follow(rooms, host.list().map(runningOf));
    expect(rooms.get(endedRoom.id).seats.find((s) => s.handle === endedSeat.handle)?.terminal).toBe("dead9999");
    void normalFork;
  });

  it("attach remains plain terminal even when ACP is enabled, and RoomKit add/sessions exclude it (#3682 ②③)", async () => {
    const dir = mkdtempSync(join(tmpdir(), "review-bg-acp-"));
    closers.push(() => rmSync(dir, { recursive: true, force: true }));
    const launch = agentLauncher({
      binaries: { "claude-code": "/mock/claude" },
      env: { HOME: dir, PATH: "/usr/bin" },
      stateDir: dir,
      hookUrl: () => "http://127.0.0.1:1",
      acp: () => ["/mock/node", "/mock/claude-acp.js"],
    });
    const plan = launch({ id: "t1", harness: "claude-code", cwd: dir, mode: "manual", attachedBg: "6b39acd7", hookToken: "dummy" });
    expect({ args: plan.args, hooks: plan.hooks, acp: Boolean(plan.acp) }).toEqual({ args: ["attach", "6b39acd7"], hooks: false, acp: false });

    const env = makeEnv({ failResumeBg: true });
    const sid = "6b39acd7-2222-4333-8444-abcdef012345";
    const old = await env.host.spawn({ harness: "claude-code", cwd: env.dir, resume: sid });
    await until(() => env.host.get(old.id)?.status === "exited");
    const response = await env.app.request(`/terminals/${old.id}/notice-action`, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ noticeId: BG_RUNNING_NOTICE, action: "attach" }),
    });
    expect(response.status).toBe(201);
    const { terminal } = (await response.json()) as { terminal: { id: string } };

    // RoomKit room_admin add rejects the attach viewer terminal.
    const admin = await env.host.spawn({ harness: "claude-code", cwd: env.dir });
    const room = env.rooms.create({ name: "testroom" });
    env.rooms.seat(room.id, { terminal: admin.id, canAdd: true, was: { agent: "claude-code", name: "admin", cwd: env.dir, model: null, profile: null } });
    const seat = (id: string) => seatLive(env.host.get(id));
    const delivery = new RoomDelivery({ store: env.rooms, seat, push: (id, text) => env.host.say(id, text) });
    const kit = new RoomKit({ store: env.rooms, seat, delivery, org: () => ({} as never) });
    const result = await kit.call(admin.id, "room_admin", { action: "add", room: room.id, terminal: terminal.id });
    expect(result).toMatchObject({ isError: true });
    expect(env.rooms.roomsOf(terminal.id)).toHaveLength(0);

    // roomOrg.sessions() excludes attach viewer terminals from selectable running sessions.
    const org = roomOrg(async (method, path) => {
      const r = await env.app.request(path, { method });
      return { status: r.status, body: await r.json().catch(() => ({})) };
    });
    const listed = await org.sessions(20);
    expect(listed.running.some((r) => r.terminal === terminal.id)).toBe(false);
    expect(listed.running.some((r) => r.terminal === admin.id)).toBe(true);
  });

  it.each([undefined, false] as const)("rejects unconfirmed stop-resume with 400 and confirm text without calling stop: %s (#3684, #3685)", async (confirmed) => {
    const env = makeEnv({ failResumeBg: true, stopResult: { ok: false } });
    const sid = "6b39acd7-2222-4333-8444-abcdef012345";
    const old = await env.host.spawn({ harness: "claude-code", cwd: env.dir, resume: sid });
    await until(() => env.host.get(old.id)?.status === "exited");
    const response = await env.app.request(`/terminals/${old.id}/notice-action`, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ noticeId: BG_RUNNING_NOTICE, action: "stop-resume", ...(confirmed === undefined ? {} : { confirmed }) }),
    });
    expect(response.status).toBe(400);
    expect(await response.text()).toContain("会停掉它手上正在干的活，对话保留");
    expect(env.stopped).toHaveLength(0);
    expect(env.requests).toHaveLength(1);
    expect(env.host.bgRunningOf(old.id)?.sessionId).toBe(sid);
  });

  it("does not trigger bg-running recovery after a resumed session has already started and quotes the error (#3683 ④)", async () => {
    const env = makeEnv();
    const sid = "6b39acd7-2222-4333-8444-abcdef012345";
    const sample = "That session is running in the background (6b39acd7). Run `claude attach 6b39acd7` to open it, or `claude stop 6b39acd7` first to resume it here. Add --fork-session to branch off a copy instead.";
    const old = await env.host.spawn({ harness: "claude-code", cwd: env.dir, resume: sid });
    await until(() => env.host.get(old.id)?.title === "fake agent");
    await env.host.hook(old.id, hookTokenOf(env.host, old.id), { event: "SessionStart", payload: { session_id: sid } });
    await env.host.hook(old.id, hookTokenOf(env.host, old.id), { event: "UserPromptSubmit", payload: { session_id: sid, prompt: "explain an error" } });
    env.host.write(old.id, `Example: ${sample}\r`);
    env.host.write(old.id, "unrelated failure\rexit\r");
    await until(() => env.host.get(old.id)?.status === "exited");
    expect(env.host.bgRunningOf(old.id)).toBeNull();
  });

  it.each(["attach", "fork", "stop-resume"] as const)("keeps original terminal, notice, and seat if new CLI exits 1 after 500ms without readiness: %s (#3687, #3688)", async (action) => {
    const env = makeEnv({ failResumeBg: true, slowFailMs: 500 });
    const sid = "6b39acd7-2222-4333-8444-abcdef012345";
    const old = await env.host.spawn({ harness: "claude-code", cwd: env.dir, resume: sid });
    await until(() => env.host.get(old.id)?.status === "exited");
    const room = env.rooms.create({ name: "testroom" });
    env.rooms.seat(room.id, { terminal: old.id, was: { agent: "claude-code", name: "admin", cwd: env.dir, model: null, profile: null } });

    const response = await env.app.request(`/terminals/${old.id}/notice-action`, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ noticeId: BG_RUNNING_NOTICE, action, ...(action === "stop-resume" ? { confirmed: true } : {}) }),
    });
    expect(env.stopped).toHaveLength(action === "stop-resume" ? 1 : 0);
    expect(env.requests).toHaveLength(2);
    expect(response.status).toBe(502);
    expect(env.host.get(old.id)?.notices.find((n) => n.id === BG_RUNNING_NOTICE)?.text).toContain("失败");
    expect(env.host.get(old.id)?.notices.find((n) => n.id === BG_RUNNING_NOTICE)?.actions).toEqual(action === "stop-resume" ? BG_STOPPED_ACTIONS : BG_RUNNING_ACTIONS);
    expect(env.rooms.roomsOf(old.id)).toHaveLength(1);
    expect(env.host.list().map((t) => t.id)).toEqual([old.id]);
  });

  it("handles timeout and concurrent removal of new or old terminal idempotently without 500 (#3688)", async () => {
    const sid = "6b39acd7-2222-4333-8444-abcdef012345";

    // 1. Timeout when new CLI hangs without emitting any readiness signal.
    {
      const env = makeEnv({ failResumeBg: true, hangMs: 5000, recoverWaitMs: 150 });
      const old = await env.host.spawn({ harness: "claude-code", cwd: env.dir, resume: sid });
      await until(() => env.host.get(old.id)?.status === "exited");
      const room = env.rooms.create({ name: "timeout-room" });
      env.rooms.seat(room.id, { terminal: old.id, was: { agent: "claude-code", name: "admin", cwd: env.dir, model: null, profile: null } });
      const resp = await env.app.request(`/terminals/${old.id}/notice-action`, {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify({ noticeId: BG_RUNNING_NOTICE, action: "fork" }),
      });
      expect(resp.status).toBe(504);
      expect(env.host.get(old.id)?.notices.find((n) => n.id === BG_RUNNING_NOTICE)?.text).toContain("超时");
      expect(env.rooms.roomsOf(old.id)).toHaveLength(1);
      expect(env.host.list().map((t) => t.id)).toEqual([old.id]);
    }

    // 2. New terminal removed while startup is pending -> 502 (not 500) and old terminal gets failure notice.
    {
      const env = makeEnv({ failResumeBg: true, hangMs: 5000, recoverWaitMs: 2000 });
      const old = await env.host.spawn({ harness: "claude-code", cwd: env.dir, resume: sid });
      await until(() => env.host.get(old.id)?.status === "exited");
      const pending = env.app.request(`/terminals/${old.id}/notice-action`, {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify({ noticeId: BG_RUNNING_NOTICE, action: "fork" }),
      });
      await until(() => env.host.list().some((x) => x.id !== old.id && Boolean(x.startingRecover)));
      const next = env.host.list().find((x) => x.id !== old.id)!;
      env.host.remove(next.id);
      const resp = await pending;
      expect(resp.status).toBe(502);
      expect(env.host.get(old.id)?.notices.find((n) => n.id === BG_RUNNING_NOTICE)?.text).toContain("失败");
    }

    // 3. Old terminal removed while startup is pending -> 201 (not 500) once SessionStart arrives.
    {
      const env = makeEnv({ failResumeBg: true, hangMs: 5000 });
      const old = await env.host.spawn({ harness: "claude-code", cwd: env.dir, resume: sid });
      await until(() => env.host.get(old.id)?.status === "exited");
      const pending = env.app.request(`/terminals/${old.id}/notice-action`, {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify({ noticeId: BG_RUNNING_NOTICE, action: "fork" }),
      });
      await until(() => env.host.list().some((x) => x.id !== old.id && Boolean(x.startingRecover)));
      const fresh = env.host.list().find((x) => x.id !== old.id)!;
      env.host.remove(old.id);
      await env.host.hook(fresh.id, hookTokenOf(env.host, fresh.id), { event: "SessionStart", payload: { session_id: "55555555-2222-4333-8444-abcdef012345" } });
      const resp = await pending;
      expect(resp.status).toBe(201);
    }

    // 4. stop-resume timeout after stop succeeded: waits for SIGHUP-ignoring process to exit, updates notice to
    //    BG_STOPPED_ACTIONS, and retrying stop-resume does NOT call stopClaudeBg a second time (#3691 ②, #3693).
    {
      const stopResult = { ok: true };
      const env = makeEnv({ failResumeBg: true, hangMs: 15_000, recoverWaitMs: 150, stopResult });
      const old = await env.host.spawn({ harness: "claude-code", cwd: env.dir, resume: sid });
      await until(() => env.host.get(old.id)?.status === "exited");
      const pending = env.app.request(`/terminals/${old.id}/notice-action`, {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify({ noticeId: BG_RUNNING_NOTICE, action: "stop-resume", confirmed: true }),
      });
      await until(() => env.host.list().some((x) => Boolean(x.startingRecover) && Boolean(x.pid)));
      const freshPid = env.host.list().find((x) => Boolean(x.startingRecover))!.pid!;
      const pidAlive = () => { try { process.kill(freshPid, 0); return true; } catch { return false; } };
      const resp = await pending;
      expect(resp.status).toBe(504);
      expect(pidAlive()).toBe(false);
      expect(env.host.list().map((t) => t.id)).toEqual([old.id]);
      const notice = env.host.get(old.id)?.notices.find((n) => n.id === BG_RUNNING_NOTICE);
      expect(notice?.text).toContain("后台已停");
      expect(notice?.text).toContain("对话保留");
      expect(notice?.text).toContain("可再点恢复");
      expect(notice?.actions).toEqual(BG_STOPPED_ACTIONS);

      // Even if stopClaudeBg would now fail (background already gone), retrying stop-resume skips stop entirely!
      stopResult.ok = false;
      const retryResp = await env.app.request(`/terminals/${old.id}/notice-action`, {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify({ noticeId: BG_RUNNING_NOTICE, action: "stop-resume" }),
      });
      expect(retryResp.status).toBe(504);
      expect(env.stopped).toHaveLength(1);
    }
  });

  it.each([
    ["attach", "alternate", "\x1b[?1049h"],
    ["fork", "mouse", "\x1b[?1006h"],
    ["stop-resume", "title", "\x1b]0;Claude Code\x07"],
    ["fork", "kitty", "\x1b[>1u"],
  ] as const)("does not commit %s on %s control sequence before exit 1 (#3691 ①, #3692)", async (action, _signal, intro) => {
    const env = makeEnv({ failResumeBg: true, slowFailMs: 500, intro });
    const sid = "6b39acd7-2222-4333-8444-abcdef012345";
    const old = await env.host.spawn({ harness: "claude-code", cwd: env.dir, resume: sid });
    await until(() => env.host.get(old.id)?.status === "exited");
    const room = env.rooms.create({ name: "testroom" });
    env.rooms.seat(room.id, { terminal: old.id, was: { agent: "claude-code", name: "admin", cwd: env.dir, model: null, profile: null } });

    const resp = await env.app.request(`/terminals/${old.id}/notice-action`, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ noticeId: BG_RUNNING_NOTICE, action, ...(action === "stop-resume" ? { confirmed: true } : {}) }),
    });
    expect(resp.status).toBe(502);
    expect(env.host.get(old.id)?.notices.find((n) => n.id === BG_RUNNING_NOTICE)?.text).toContain("失败");
    expect(env.rooms.roomsOf(old.id)).toHaveLength(1);
    expect(env.host.list().map((t) => t.id)).toEqual([old.id]);
  });

  it.each([
    ["StopFailure", { error: "invalid_request", error_details: "400 bad request" }],
    ["Notification", { notification_type: "auth_success" }],
    ["SessionStart", { agent_id: "sub", source: "startup" }],
    ["SessionStart", { source: "compact" }],
  ] as const)("does not commit stop-resume on %s %j followed by exit 1 (#3696)", async (event, extra) => {
    const env = makeEnv({ failResumeBg: true, slowFailMs: 500 });
    const sid = "6b39acd7-2222-4333-8444-abcdef012345";
    const old = await env.host.spawn({ harness: "claude-code", cwd: env.dir, resume: sid });
    await until(() => env.host.get(old.id)?.status === "exited");
    const room = env.rooms.create({ name: "testroom" });
    env.rooms.seat(room.id, { terminal: old.id, was: { agent: "claude-code", name: "admin", cwd: env.dir, model: null, profile: null } });

    const pending = env.app.request(`/terminals/${old.id}/notice-action`, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ noticeId: BG_RUNNING_NOTICE, action: "stop-resume", confirmed: true }),
    });
    await until(() => env.host.list().some((x) => Boolean(x.startingRecover) && Boolean(x.pid)));
    const fresh = env.host.list().find((x) => Boolean(x.startingRecover))!;
    await env.host.hook(fresh.id, hookTokenOf(env.host, fresh.id), { event, payload: { session_id: sid, ...extra } });
    const resp = await pending;
    await until(() => env.host.list().every((x) => x.status === "exited"));
    expect(resp.status).toBe(502);
    expect(env.host.get(old.id)?.notices.find((n) => n.id === BG_RUNNING_NOTICE)?.text ?? "").toContain("后台已停");
    expect(env.rooms.roomsOf(old.id)).toHaveLength(1);
    expect(env.host.list().map((t) => t.id)).toEqual([old.id]);
  });
});
