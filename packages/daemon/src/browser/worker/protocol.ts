/** What the service and the browser's own process say to each other (docs/browser-v0.md §10 浏览器进程): plain data
 *  only. A page, a browser, a focused field and an agent's connection are known on both sides by a number; pages are
 *  numbered by the browser's process (it sees them first), the rest by the service. */

import type { ForwarderAddress } from "../forwarder.js";
import { bundledPlaywright, playwrightIn, type PlaywrightCopy } from "../engine/loader.js";
import { dirname } from "node:path";

/** The optional parts of a page (driver.ts `DriverPage`) the browser's own page has. */
export const PAGE_FEATURES = ["focusedField", "windowed", "restoreSize", "show", "picture", "watchTouches"] as const;
export type PageFeature = (typeof PAGE_FEATURES)[number];

/** A page as the service is told of it: its number, where it is now, and what it can do. */
export type PageRef = {
  readonly id: number;
  readonly url: string;
  readonly title: string;
  readonly windowed: boolean;
  readonly can: readonly PageFeature[];
};

/** A page call's answer, with where the page is once it is done (`url()` and `title()` are read without asking); a
 *  page that has closed says nothing of where it is. */
export type PageAnswer = { readonly value: unknown; readonly url?: string; readonly title?: string };

/** The calls a page takes over the channel (the rest of `DriverPage` is events, or answered from what is known). */
export const PAGE_CALLS = ["navigate", "history", "close", "setViewport", "input", "startScreencast", "stopScreencast", "ackFrame",
  "opener", "focusedField", "restoreSize", "show", "picture"] as const;
export type PageCall = (typeof PAGE_CALLS)[number];

/** A focused field (driver.ts `FocusedField`) as the service is told of it. */
export type FieldRef = { readonly id: number; readonly frames: readonly string[]; readonly secret: boolean };

/** Which Playwright drives the browser: the bundled one, or one an engine update installed (its package folder). */
export type CopyRef = { readonly from: "bundled" } | { readonly from: "installed"; readonly dir: string };

/** Which browser to start, and how: everything the service decides (the engine, the forwarder's address, the
 *  fingerprint) is decided before, and sent as it is. */
export type DriverSpec =
  | { readonly kind: "chrome"; readonly playwright: CopyRef; readonly proxy?: ForwarderAddress; readonly window?: boolean }
  | { readonly kind: "camoufox"; readonly playwright: CopyRef; readonly executable: string; readonly headless: boolean;
      readonly config?: Readonly<Record<string, unknown>>; readonly proxy?: ForwarderAddress };

/** What a browser that started has besides the essentials (driver.ts `DriverBrowser`). */
export type Launched = { readonly cookies: boolean; readonly pages: boolean };

/** A guard question (driver.ts `GuardRequest`) as the service is asked it. */
export type GuardAsk = { readonly url: string; readonly page: PageRef | null; readonly navigation: boolean };

export function copyRef(copy: PlaywrightCopy): CopyRef {
  return copy.from === "bundled" ? { from: "bundled" } : { from: "installed", dir: copy.dir };
}

/** The copy a reference names, in this process; null when an installed one no longer loads. Its package folder is
 *  `<folder>/node_modules/playwright-core` (store.ts). */
export function copyOf(ref: CopyRef): PlaywrightCopy | null {
  return ref.from === "bundled" ? bundledPlaywright() : playwrightIn(dirname(dirname(ref.dir)));
}
