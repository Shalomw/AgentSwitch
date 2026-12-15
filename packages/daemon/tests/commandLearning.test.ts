/** An agent's own commands learned off its screen (TerminalHost.learnCommands: `/` typed into its input, its list walked,
 *  the `/` taken out) while a screen sends something: the `/` is taken out first and the list cut short is not kept
 *  (user #2542: `/model` sent in those seconds reached Claude Code as `//model`, a message to it, and the few commands
 *  read so far stood as its list). A fake Claude Code input line; no model is called. */

import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { afterEach, describe, expect, it } from "vitest";
import { inputEmpty, screenRows, TerminalHost } from "../src/terminals/host.js";

const FAKE = resolve(import.meta.dirname, "fixtures", "fakeSlashAgent.mjs");
const closers: (() => void)[] = [];
afterEach(() => { for (const c of closers.splice(0)) c(); });

async function until<T>(get: () => T | undefined | null | false, ms = 8000): Promise<T> {
  const end = Date.now() + ms;
  for (;;) {
    const v = get();
    if (v) return v;
    if (Date.now() > end) throw new Error("timed out");
    await new Promise((r) => setTimeout(r, 20));
  }
}

type Logged = { got?: string; sent?: string };
type Inside = { sessions: Map<string, { hookToken: string; term: Parameters<typeof screenRows>[0] }> };

/** A fake Claude Code at rest with its input empty, and what it logs. */
async function resting() {
  const dir = mkdtempSync(join(tmpdir(), "as-learn-"));
  const log = join(dir, "keys.log");
  writeFileSync(log, "");
  const host = new TerminalHost({
    launcher: () => ({ file: process.execPath, args: [FAKE], env: { PATH: process.env.PATH ?? "", HOME: dir, TERM: "xterm-256color", FAKE_LOG: log }, hooks: true }),
  });
  closers.push(() => { host.closeAll(); rmSync(dir, { recursive: true, force: true }); });
  const info = await host.spawn({ harness: "claude-code", cwd: dir });
  const session = (host as unknown as Inside).sessions.get(info.id)!;
  await until(() => host.get(info.id)!.title === "fake slash agent");
  await until(() => inputEmpty(screenRows(session.term, 30)));
  await host.hook(info.id, session.hookToken, { event: "Stop", payload: {} });
  const logged = (): Logged[] => readFileSync(log, "utf8").split("\n").filter(Boolean).map((l) => JSON.parse(l) as Logged);
  return { host, id: info.id, session, logged };
}

describe("an agent's commands learned off its screen", () => {
  it("a command sent while its list is walked goes in whole, after the `/` is taken out; the list cut short is not kept (user #2542)", async () => {
    const { host, id, session, logged } = await resting();
    const learning = host.learnCommands(id);
    // Its `/` typed, and its list being walked.
    await until(() => logged().some((l) => l.got?.includes("\x1b[B") || l.got?.includes("\x1bOB")));
    await host.command(id, "/model");
    await learning;
    expect.soft(logged().filter((l) => l.sent !== undefined).map((l) => l.sent)).toEqual(["/model"]);
    // Nothing typed after what was sent: no `/` taken out over it.
    const keys = logged().filter((l) => l.got !== undefined).map((l) => l.got!);
    expect.soft(keys.slice(keys.findIndex((k) => k.includes("/model")) + 1)).toEqual([]);
    expect(host.commandsOf(id)?.length ?? null).toBeNull();

    // At rest again: learned whole this time.
    await until(() => inputEmpty(screenRows(session.term, 30)));
    await host.learnCommands(id);
    expect(host.commandsOf(id)!.length).toBe(41);
    expect(host.commandsOf(id)!.find((c) => c.name === "model")!.description).toBe("Set the AI model for Claude Code");
    await until(() => inputEmpty(screenRows(session.term, 30)));
    await host.command(id, "/model");
    await until(() => logged().filter((l) => l.sent !== undefined).length === 2);
    expect(logged().filter((l) => l.sent !== undefined).map((l) => l.sent)).toEqual(["/model", "/model"]);
  }, 20_000);

  it("a poke while its list is walked is given, after the `/` is taken out: the `/` is not something the user left in its input (review #2640)", async () => {
    const { host, id, logged } = await resting();
    const learning = host.learnCommands(id);
    await until(() => logged().some((l) => l.got?.includes("\x1b[B") || l.got?.includes("\x1bOB")));
    expect(await host.poke(id, "hello")).toEqual({ given: true });
    await learning;
    await until(() => logged().some((l) => l.sent !== undefined));
    expect(logged().filter((l) => l.sent !== undefined).map((l) => l.sent)).toEqual(["hello"]);
    expect(host.commandsOf(id)).toBeNull();
  }, 20_000);

  it("typed in just after the `/`, before its list is read: the same", async () => {
    const { host, id, logged } = await resting();
    const learning = host.learnCommands(id);
    await until(() => logged().some((l) => l.got === "/"));
    host.write(id, "hello\r");
    await learning;
    expect(logged().filter((l) => l.sent !== undefined).map((l) => l.sent)).toEqual(["hello"]);
    expect(host.commandsOf(id)).toBeNull();
  }, 20_000);
});
