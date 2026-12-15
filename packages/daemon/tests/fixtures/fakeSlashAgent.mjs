// A stand-in for Claude Code's input line (tests/commandLearning.test.ts, user #2542): keys one at a time, bracketed
// paste asked for, a `/` at the start of the input pops its list of commands (rows `/name   description`, five at a
// time), the arrows move the mark, backspace takes a character out, Enter sends what the input holds — or the marked
// command while the list is up. Every chunk it reads, and what it sent, is logged to `FAKE_LOG` (one JSON a line).
import { appendFileSync } from "node:fs";

const log = (o) => appendFileSync(process.env.FAKE_LOG, JSON.stringify(o) + "\n");
const COMMANDS = Array.from({ length: 40 }, (_, i) => [`cmd${String(i).padStart(2, "0")}`, `command number ${i}`]);
COMMANDS.splice(20, 0, ["model", "Set the AI model for Claude Code"]);
let input = "", mark = 0, paste = null;

const listed = () => (input.startsWith("/") && !/\s/.test(input) ? COMMANDS.filter(([n]) => n.startsWith(input.slice(1))) : []);
function draw() {
  const rows = listed();
  const top = Math.max(0, Math.min(mark - 2, rows.length - 5));
  const shown = rows.slice(top, top + 5).map(([n, d], i) => `${top + i === mark ? "❯ " : "  "}/${n.padEnd(12)}  ${d}`);
  process.stdout.write("\x1b[2J\x1b[H" + shown.map((r) => r + "\r\n").join("") + "❯ " + (input || "\x1b[2mTry something\x1b[22m") + "\r\n");
}

process.stdin.setRawMode(true);
process.stdout.write("\x1b]0;fake slash agent\x07\x1b[?2004h");
draw();
process.stdin.on("data", (d) => {
  const s = String(d);
  log({ got: s });
  for (const key of s.match(/\x1b\[20[01]~|\x1b[\[O][A-D]|[\s\S]/g) ?? []) {
    if (key === "\x1b[200~") { paste = ""; continue; }
    if (key === "\x1b[201~") { input += paste; paste = null; mark = 0; continue; }
    if (paste !== null) { paste += key; continue; }
    const n = listed().length;
    if (/^\x1b[\[O]B$/.test(key)) { if (n) mark = (mark + 1) % n; continue; }
    if (/^\x1b[\[O]A$/.test(key)) { if (n) mark = (mark + n - 1) % n; continue; }
    if (key === "\x7f") { input = input.slice(0, -1); mark = 0; continue; }
    if (key === "\r") {
      const sent = n ? `/${listed()[mark][0]}` : input;
      log({ sent });
      input = ""; mark = 0;
      process.stdout.write(`\x1b[2J\x1b[Hsent: ${sent}\r\n`);
      continue;
    }
    if (key >= " ") { input += key; mark = 0; }
  }
  draw();
});
