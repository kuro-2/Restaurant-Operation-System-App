// Fixed-window-with-carry (sliding approximation) rate limiter, in memory per Edge isolate.
// Used to keep the public OpenTable availability call from burning the restaurant's OpenTable quota:
// per caller IP and per brand. Best effort (each isolate counts on its own), which is enough to stop one
// client hammering it; OpenTable's own 429 is still honoured by http.ts.

export type Limit = { limit: number; windowMs: number };
type Bucket = { windowStart: number; current: number; previous: number };

export class RateLimiter {
  private buckets = new Map<string, Bucket>();
  constructor(private readonly now: () => number = Date.now, private readonly maxKeys = 10_000) {}

  /** Count one call for `key`; returns whether it is allowed and, if not, how long to wait. */
  hit(key: string, l: Limit): { ok: boolean; retryAfterSeconds: number; remaining: number } {
    const t = this.now();
    let b = this.buckets.get(key);
    if (!b) {
      if (this.buckets.size >= this.maxKeys) this.evict(t, l.windowMs);
      b = { windowStart: t - (t % l.windowMs), current: 0, previous: 0 };
      this.buckets.set(key, b);
    }
    const start = t - (t % l.windowMs);
    if (start !== b.windowStart) {
      b.previous = start - b.windowStart === l.windowMs ? b.current : 0;
      b.current = 0;
      b.windowStart = start;
    }
    const weight = 1 - (t - start) / l.windowMs;
    const used = b.previous * weight + b.current;
    if (used + 1 > l.limit) {
      return { ok: false, retryAfterSeconds: Math.max(1, Math.ceil((start + l.windowMs - t) / 1000)), remaining: 0 };
    }
    b.current++;
    return { ok: true, retryAfterSeconds: 0, remaining: Math.max(0, Math.floor(l.limit - used - 1)) };
  }

  private evict(t: number, windowMs: number) {
    for (const [k, b] of this.buckets) if (t - b.windowStart > 2 * windowMs) this.buckets.delete(k);
    if (this.buckets.size >= this.maxKeys) this.buckets.clear();
  }

  reset() {
    this.buckets.clear();
  }
}
