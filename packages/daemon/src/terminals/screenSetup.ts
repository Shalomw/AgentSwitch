/** An agent's first run in a folder of its own (an isolated profile's, made empty) is a setup of several screens, drawn
 *  on its screen alone before it has a session. A screen that shows the record had nothing to show and turned
 *  (2026-12-12, user #486/#487, #490: say so and offer the terminal). Read off the rows the screen shows now: once it
 *  is through, they are gone.
 *  - Claude Code: the text style, how to sign in, the code from the browser, the security notes.
 *  - Antigravity CLI (read off 1.5.26 and 1.5.31 in a pty, 2026-12-16, user #2535): the colour scheme, the terms of service and
 *    data use (a box to tick, Previous and Done), and, signed in to nothing, the way to sign in.
 *  - Codex (read off the installed one in a pty, 2026-12-16): signed in to nothing, its welcome and the ways to sign in,
 *    the same heading over each of them. */

const SETUP: ReadonlyMap<string, { readonly looks: readonly RegExp[]; readonly says: string }> = new Map([
  ["claude-code", {
    looks: [
      /Choose the text style that looks best with your terminal/i,
      /Select login method/i,
      /Paste code here if prompted/i,
      /Browser didn't open\? Use the url below to sign in/i,
      /^\s*Security notes:/im,
      /Use Claude Code's terminal setup\?/i,
    ],
    says: "Claude Code 在做首次设置（选外观、登录），这几步只能在终端视图里完成",
  }],
  ["agy", {
    looks: [
      /Welcome to Antigravity CLI!/i,
      /Choose your color scheme:/i,
      /Terms of Service & Data Use/i,
      /You are currently not signed in\./i,
    ],
    says: "Antigravity 在做首次设置（选配色、同意条款、登录），这几步只能在终端视图里完成",
  }],
  ["codex", {
    looks: [
      /Welcome to Codex, OpenAI's command-line coding agent/i,
      /Choose how you want to use Codex\./i,
    ],
    says: "Codex 还没有登录，选登录方式和登录只能在终端视图里完成",
  }],
]);

/** What a screen that shows the record says while the agent sets itself up; null when its screen shows no setup. */
export function setupOnScreen(lines: readonly string[], harness: string | undefined): string | null {
  const setup = harness === undefined ? undefined : SETUP.get(harness);
  if (!setup) return null;
  const text = lines.join("\n");
  return setup.looks.some((r) => r.test(text)) ? setup.says : null;
}
