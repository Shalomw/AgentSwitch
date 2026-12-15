# Live Activity state samples

What the phone makes for the Live Activity from what the service sends, one case a file, for the service's port of
`LiveSummary.state` (apns-push-plan.md): given `input`, it must make `state` byte for byte. Written by
`Tests/AgentSwitchKitTests/LiveStateFixtureTests.swift`; after a change to the phone's side, run
`LIVE_STATE_FIXTURES=write swift test --filter LiveStateFixtureTests` and commit what changed.

## A file

- `about`: what the case is for.
- `input.now`: the clock, ms since 1970.
- `input.classic`: the look.
- `input.drawn`: the pictures the phone has drawn (`look.pictures` of `POST /push/register`), by name.
- `input.budget`: the bytes a state may take (3800 unless a case makes it smaller to reach the cuts).
- `input.message`: the room whose message is on show, or null.
- `input.result`: the terminal whose turn's end is on show by itself (looked up among the ends kept, below), or null.
- `input.terminals`: `GET /terminals`' `terminals`: what the phone makes its rows of.
- `input.live`: `GET /live` whole — its `rows` made of the same terminals as the service makes them (`liveSnapshot`,
  `terminalRow`: the waiting first, then the newest; the clock from the permission's time, else `statusSince`, else
  the last output; the agent as the service names it), each with its `seat`, another node's rows passed on; `running`,
  `waiting`, `ended` (this Mac's and another node's turns that ended, as the service sends them), `open`, `now`, `rooms`. The phone reads only `seat` of a row; the rest of it is for the service's port.
- `bytes`: what the budget counts — the state's JSON as Swift's `JSONEncoder` writes it, in UTF-8.
- `state`: that JSON, with its keys sorted; null where there is no state.

## Where a port goes wrong

- A row's `model` is the agent as the phone names it: an agent neither knows goes by its id capitalized
  (`some-agent` → `Some-agent`, `question-and-tools.json`), where the service's row says the id as it is.
- A message on show (`input.message`) and an end on show (`input.result`) are pushed by the Mac too (lead #1947,
  #2017): never while a terminal waits; the end not with a message (`result-under-message.json`), and only one of the
  ends kept (one past the minute is not on show, `result-gone.json`), its line cut as a message's (100); the rooms
  under either are counts only; at the shortest cut both go.
- The ends (`ended`, lead #2019) are this Mac's terminals' only (no `node`, `kind` terminal), and listed only where no
  terminal is at work or waits; kept
  by the service's clock `live.now`, not `input.now`: while `!(at < now - 60000)` (`ended-edge.json`, `ended-gone.json`);
  the latest first, three at most; a title cut as a row's (28), a line as a step (60, after the same `readable` as a
  step); `bare` empties each line.
- Dates are seconds since 2001-01-01: `ms / 1000 - 978307200`, in that order, as doubles. Swift and JavaScript write a
  double the same way here (shortest form; no exponent at these sizes).
- `JSONEncoder` writes `/` as `\/`; other characters, emoji and CJK included, are written as they are.
- Lengths are in characters as Swift counts them — grapheme clusters (`Intl.Segmenter`), not UTF-16 units: an emoji of
  several joined is one (`texts.json`).
- Optional fields that are nil are left out, not written as null.
- A member's picture name is `LiveSummary.picture` — FNV-1a of `"v3|" + what is drawn`, 12 hex digits — and is
  named only when it is in `input.drawn`.
- Keys: `Avatar` writes `h`, `b`, `c`, `p`; everything else its full name.
