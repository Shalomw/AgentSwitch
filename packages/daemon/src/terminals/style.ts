/** How terminal screens look (docs/terminal-v0.md §1): AgentSwitch's own font and colors on a black ground, the same on
 *  every Mac. Not another program's: the iTerm2 profile was read until 2026-12-14 (user #1753: 不能依赖iterm2，默认纯黑就行
 *  — a Mac whose profile had a blue-grey ground drew its terminals so). The screens (web page, SwiftTerm, the phones)
 *  apply it as they are; nothing here is secret. */

export type TerminalTheme = {
  readonly background: string; readonly foreground: string; readonly cursor: string; readonly cursorAccent: string;
  readonly selectionBackground: string; readonly selectionForeground?: string;
  readonly black: string; readonly red: string; readonly green: string; readonly yellow: string;
  readonly blue: string; readonly magenta: string; readonly cyan: string; readonly white: string;
  readonly brightBlack: string; readonly brightRed: string; readonly brightGreen: string; readonly brightYellow: string;
  readonly brightBlue: string; readonly brightMagenta: string; readonly brightCyan: string; readonly brightWhite: string;
};

export type TerminalStyle = {
  /** Always `default` now (`iterm` was the iTerm2 profile's). */
  readonly source: "default";
  /** CSS font-family list: the profile's font first, then fallbacks (CJK falls back to PingFang, as in iTerm). */
  readonly fontFamily: string;
  readonly fontSize: number;
  readonly lineHeight: number;
  readonly letterSpacing: number;
  readonly theme: TerminalTheme;
};

const FALLBACK_FONTS = ['"SF Mono"', "Menlo", "Monaco", '"PingFang SC"', "monospace"];

export const DEFAULT_STYLE: TerminalStyle = {
  source: "default",
  fontFamily: FALLBACK_FONTS.join(", "),
  fontSize: 13,
  lineHeight: 1.2,
  letterSpacing: 0,
  theme: {
    background: "#000000", foreground: "#e6e6e6", cursor: "#e6e6e6", cursorAccent: "#000000", selectionBackground: "rgba(109,139,255,0.35)",
    black: "#1c1c1f", red: "#ff6b62", green: "#5fd38d", yellow: "#f5c451", blue: "#6d8bff", magenta: "#c792ea", cyan: "#58c7d8", white: "#d7d7db",
    brightBlack: "#6b6b73", brightRed: "#ff8a82", brightGreen: "#7ee2a5", brightYellow: "#ffd772", brightBlue: "#93a9ff", brightMagenta: "#dab0f5", brightCyan: "#7fd9e6", brightWhite: "#ffffff",
  },
};
