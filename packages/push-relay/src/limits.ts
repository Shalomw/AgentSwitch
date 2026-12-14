/** How often one caller may ask: a bucket of `burst` that fills again at `perSecond`. Kept in memory; the buckets of
 *  callers not seen for a while are let go. */

export class Limits {
  private readonly buckets = new Map<string, { tokens: number; at: number }>();
  private readonly burst: number;
  private readonly perSecond: number;
  private readonly now: () => number;

  constructor(burst: number, perSecond: number, now: () => number = Date.now) {
    this.burst = burst;
    this.perSecond = perSecond;
    this.now = now;
  }

  /** Whether `who` may now; if not, in how many ms it may. */
  take(who: string): { readonly ok: true } | { readonly ok: false; readonly afterMs: number } {
    const now = this.now();
    const b = this.buckets.get(who) ?? { tokens: this.burst, at: now };
    b.tokens = Math.min(this.burst, b.tokens + ((now - b.at) / 1000) * this.perSecond);
    b.at = now;
    this.buckets.set(who, b);
    if (b.tokens >= 1) { b.tokens -= 1; return { ok: true }; }
    return { ok: false, afterMs: Math.ceil(((1 - b.tokens) / this.perSecond) * 1000) };
  }

  /** Buckets full again are the same as none. */
  sweep(): void {
    const now = this.now();
    for (const [who, b] of this.buckets) if (b.tokens + ((now - b.at) / 1000) * this.perSecond >= this.burst) this.buckets.delete(who);
  }

  get size(): number { return this.buckets.size; }
}
