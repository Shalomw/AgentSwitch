import { chmodSync, existsSync, mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, expect, it } from "vitest";
import { attachmentsMayGo, forgetTerminalFiles, heldTerminal, PICTURES_NOT_KEPT, sweepAttachments, sweepTerminalFiles } from "../src/terminals/stateFiles.js";

const roots: string[] = [];
afterEach(() => { for (const r of roots.splice(0)) rmSync(r, { recursive: true, force: true }); });
function terminals(): string {
  const root = mkdtempSync(join(tmpdir(), "agentswitch-state-files-"));
  roots.push(root);
  for (const id of ["aaaaaaaa", "bbbbbbbb", "cccccccc", "not-an-id"]) { mkdirSync(join(root, id)); writeFileSync(join(root, id, "settings.json"), "{}"); }
  writeFileSync(join(root, "bbbbbbbb", "meta.json"), "{}");
  writeFileSync(join(root, "audit.jsonl"), "");
  return root;
}

it("sweeps the folders of ended terminals, keeping live ones, held ones and everything that is not a terminal's", () => {
  const dir = terminals();
  expect(sweepTerminalFiles(dir, new Set(["cccccccc"]))).toBe(1);
  expect(existsSync(join(dir, "aaaaaaaa"))).toBe(false);
  for (const kept of ["bbbbbbbb", "cccccccc", "not-an-id", "audit.jsonl"]) expect(existsSync(join(dir, kept))).toBe(true);
  expect(sweepTerminalFiles(join(dir, "missing"), new Set())).toBe(0);
});

it("forgets one terminal's folder when its program ended, and nothing a terminal id does not name", () => {
  const dir = terminals();
  forgetTerminalFiles(dir, "aaaaaaaa");
  forgetTerminalFiles(dir, "../aaaaaaaa");
  forgetTerminalFiles(dir, "not-an-id");
  expect(existsSync(join(dir, "aaaaaaaa"))).toBe(false);
  expect(existsSync(join(dir, "not-an-id"))).toBe(true);
});

it("sweeps what was sent to terminals that are no more, after its pictures are kept; a folder that could not be kept stays", () => {
  const dir = terminals();
  const kept: string[] = [];
  expect(sweepAttachments(dir, new Set(["cccccccc"]), { keep: (folder) => { if (folder.endsWith("bbbbbbbb")) throw new Error("no"); kept.push(folder); return true; } })).toBe(1);
  expect(kept).toEqual([join(dir, "aaaaaaaa")]);
  expect(existsSync(join(dir, "aaaaaaaa"))).toBe(false);
  for (const stays of ["bbbbbbbb", "cccccccc", "not-an-id"]) expect(existsSync(join(dir, stays))).toBe(true);
});

it("leaves an attachment folder whose pictures could not be kept, for the next time", () => {
  const dir = terminals();
  expect(sweepAttachments(dir, new Set(["cccccccc"]), { keep: (folder) => !folder.endsWith("aaaaaaaa") })).toBe(1);
  expect(existsSync(join(dir, "aaaaaaaa"))).toBe(true);
  expect(existsSync(join(dir, "bbbbbbbb"))).toBe(false);
});

it("leaves the attachments of a terminal held for a daemon to take up (review #1129)", () => {
  const dir = terminals();
  const kept: string[] = [];
  expect(sweepAttachments(dir, new Set(), { held: (id) => id === "aaaaaaaa", keep: (folder) => { kept.push(folder); return true; } })).toBe(2);
  expect(existsSync(join(dir, "aaaaaaaa"))).toBe(true);
  expect(kept).not.toContain(join(dir, "aaaaaaaa"));
});

it("a terminal whose hold cannot be told is taken as held: its folder and attachments stay (review #1165)", () => {
  const dir = terminals();
  chmodSync(join(dir, "bbbbbbbb"), 0o000);   // meta.json there, not to be looked at now
  try {
    expect(heldTerminal(dir, "bbbbbbbb")).toBe(true);
    expect(heldTerminal(dir, "aaaaaaaa")).toBe(false);
    expect(sweepTerminalFiles(dir, new Set(["cccccccc"]))).toBe(1);
    const attach = terminals();
    expect(sweepAttachments(attach, new Set(["cccccccc"]), { held: (id) => heldTerminal(dir, id) })).toBe(1);   // aaaaaaaa's only
    expect(existsSync(join(attach, "bbbbbbbb"))).toBe(true);
  } finally {
    chmodSync(join(dir, "bbbbbbbb"), 0o755);
  }
  expect(existsSync(join(dir, "bbbbbbbb", "meta.json"))).toBe(true);
});

it("a folder whose pictures could not be kept is marked, and with no copies made any more goes only when asked for (review #1165)", () => {
  const dir = terminals();
  expect(sweepAttachments(dir, new Set(["bbbbbbbb", "cccccccc"]), { keep: () => false })).toBe(0);
  expect(existsSync(join(dir, "aaaaaaaa", PICTURES_NOT_KEPT))).toBe(true);
  // The next start, the service reading no sessions: it stays.
  expect(sweepAttachments(dir, new Set(["bbbbbbbb", "cccccccc"]))).toBe(0);
  expect(existsSync(join(dir, "aaaaaaaa"))).toBe(true);
  // Kept at last: it goes.
  expect(sweepAttachments(dir, new Set(["bbbbbbbb", "cccccccc"]), { keep: () => true })).toBe(1);
  // Settings › Storage, asked for by the person.
  mkdirSync(join(dir, "dddddddd"));
  writeFileSync(join(dir, "dddddddd", PICTURES_NOT_KEPT), "");
  expect(attachmentsMayGo(join(dir, "dddddddd"), undefined)).toBe(false);
  expect(attachmentsMayGo(join(dir, "dddddddd"), undefined, true)).toBe(true);
  expect(attachmentsMayGo(join(dir, "bbbbbbbb"), undefined)).toBe(true);
});
