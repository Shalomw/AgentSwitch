/** The phone's own Live Activity states (packages/ios-app/Tests/Fixtures/live-state, written by its Swift tests): the
 *  service's port makes the same of the same input. */
import { readdirSync, readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { describe, expect, it } from "vitest";
import type { LiveSnapshot } from "../src/api/live.js";
import { liveState } from "../src/push/liveState.js";

const DIR = join(dirname(fileURLToPath(import.meta.url)), "../../ios-app/Tests/Fixtures/live-state");

type Sample = {
  about: string; bytes: number; state: string | null;
  input: { now: number; classic: boolean; drawn: string[]; budget: number; message: string | null; result?: string | null; live: LiveSnapshot };
};

const samples = readdirSync(DIR).filter((f) => f.endsWith(".json")).sort()
  .map((f) => [f, JSON.parse(readFileSync(join(DIR, f), "utf8")) as Sample] as const);

describe("the phone's Live Activity samples", () => {
  it("are there", () => { expect(samples.length).toBeGreaterThanOrEqual(12); });
  it("show a message by itself", () => { expect(samples.filter(([, s]) => s.input.message !== null).length).toBeGreaterThanOrEqual(3); });
  it("show the turns ended, and one by itself (user #2012)", () => {
    expect(samples.filter(([, s]) => s.state?.includes('"ended"')).length).toBeGreaterThanOrEqual(2);
    expect(samples.filter(([, s]) => (s.input.result ?? null) !== null).length).toBeGreaterThanOrEqual(1);
  });
  for (const [file, s] of samples) {
    it(`${file}: ${s.about}`, () => {
      const made = liveState(s.input.live, { classic: s.input.classic, pictures: s.input.drawn }, s.input.budget, s.input.message, s.input.result ?? null);
      expect(made).toEqual(s.state === null ? null : JSON.parse(s.state));
    });
  }
});
