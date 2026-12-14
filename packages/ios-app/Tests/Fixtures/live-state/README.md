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
- `input.terminals`: `GET /terminals`' `terminals`, as the service sends them.
- `input.live`: `GET /live` as the service sends it, or null.
- `bytes`: what the budget counts — the state's JSON as Swift's `JSONEncoder` writes it, in UTF-8.
- `state`: that JSON, with its keys sorted; null where there is no state.

## Where a port goes wrong

- Dates are seconds since 2001-01-01: `ms / 1000 - 978307200`, in that order, as doubles. Swift and JavaScript write a
  double the same way here (shortest form; no exponent at these sizes).
- `JSONEncoder` writes `/` as `\/`; other characters, emoji and CJK included, are written as they are.
- Lengths are in characters as Swift counts them — grapheme clusters (`Intl.Segmenter`), not UTF-16 units: an emoji of
  several joined is one (`texts.json`).
- Optional fields that are nil are left out, not written as null.
- A member's picture name is `LiveSummary.picture` — FNV-1a of `"v3|" + what is drawn`, 12 hex digits — and is
  named only when it is in `input.drawn`.
- Keys: `Avatar` writes `h`, `b`, `c`, `p`; everything else its full name.
