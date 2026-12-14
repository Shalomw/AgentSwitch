# CellRenderer, forked from Termux's TerminalRenderer

`CellRenderer.kt` is Termux's `TerminalRenderer` rewritten in Kotlin, with the changes listed here. The rest of the
terminal is not forked: the emulator (`com.termux.terminal`) and the rest of `terminal-view` come as published
dependencies, at the same version (`termux` in `gradle/libs.versions.toml`).

## Upstream

- Repository: https://github.com/termux/termux-app
- Version: tag `v0.118.3`, commit `5b657c6adf4304e5198951ce815fe0205dcac29c`. This is the version the app depends on
  (`com.github.termux.termux-app:terminal-view` and `terminal-emulator`, through JitPack).
- File: `terminal-view/src/main/java/com/termux/view/TerminalRenderer.java` (249 lines at that tag).
- License: Apache License 2.0. The termux-app repository as a whole is GPLv3, but its `LICENSE.md` says the
  `terminal-view` and `terminal-emulator` libraries are Apache 2.0, because they come from jackpal's Android Terminal
  Emulator. Nothing else is taken from the GPLv3 parts of the repository. The file's own header says it is Termux's
  renderer and what was changed, as Apache 2.0 §4(b) asks for a modified file.

## Changes

### Wide characters keep their shape (2026-11-23, 5d6962b6)

docs/terminal-v0.md §0. Upstream draws a character whose measured width is not its cells' width (wcwidth × the width of
`X`) on a horizontally scaled canvas, so it fills its cells exactly. In the monospace font used here, a Chinese
character is one em wide and its two cells are about 1.2 em, so every CJK character was stretched sideways and looked
flat. The Mac and iPhone terminals (SwiftTerm) keep the glyph's shape and centre it.

- `drawRun` (upstream `drawTextRun`):
  - A run narrower than its cells is drawn at its own width, moved right by half the spare space. It is not scaled.
  - A run wider than its cells by more than 1 % of a cell is scaled down to fit, as before.
  - The background and the cursor are always drawn on the unscaled canvas, over the run's cells. Upstream draws them
    under the scale with `left` and `right` adjusted, which covers the same area.
- Runs are split as in upstream: a code point whose width does not match its cells is a run of its own, and so is the
  one after it.

### Kept smaller (same commit)

- No selection. The app's terminal screen is read-only and has no text selection. `render(emulator, canvas, topRow)`
  drops upstream's `selectionY1/Y2/X1/X2` parameters and the `insideSelection` run splitting and inversion.
- Kotlin names. The class is `CellRenderer` in `com.agentswitch.android.terminal`. `fontWidth` and `fontLineSpacing`
  are properties instead of getters. Upstream's `mTextSize` and `mTypeface` fields are not kept.
- The loop's last run is drawn through the same local `draw(untilColumn)` as the others. It does nothing when no run
  was started. Upstream repeats the drawing code after the loop.

Everything else is upstream's logic, unchanged: run splitting by style and cursor, eating combining characters,
the bright colour for bold in the first eight, dim at two thirds, reverse video from the screen, the cell or the
block cursor, the cursor shapes (block, underline at a quarter height, bar at a quarter width), invisible text, fake
bold, underline, italic skew −0.35 and strike-through.

## Upgrading Termux

When `termux` in `gradle/libs.versions.toml` moves to a newer tag:

1. Diff upstream's `TerminalRenderer.java` between the old tag and the new one:
   `git diff v0.118.3 <new> -- terminal-view/src/main/java/com/termux/view/TerminalRenderer.java`
   in a clone of termux-app.
2. Port each change to `CellRenderer.kt`, except changes to selection and to the scaled drawing of mismatched runs,
   which are replaced above. Write here what was ported or left out, and update the tag and commit under Upstream.
3. Build (`:app:assembleDebug`). The renderer reads the emulator's internals (`mColors.mCurrentColors`, `mRows`,
   `mColumns`, `TerminalRow.mText`, `getStyle`, `allocateFullLineIfNecessary`, `externalToInternalRow`,
   `TextStyle` and `WcWidth`), so a renamed or removed member fails the build here.
4. Look at a terminal with CJK text, emoji, bold/dim/inverse colours, and each cursor shape, in the `terminal` demo
   screen and on a real Mac session. Compare it with the iPhone. There is no automated pixel test for the renderer.
