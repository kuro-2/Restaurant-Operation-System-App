// Toast OAuth client-credentials token cache (master plan: "cache 24h tokens, refresh in the final 60s").
// - One token per (clientId, restaurant scope) cached in memory.
// - Refresh happens when < 60s of validity remain (never use a token in its last minute).
// - Single-flight: concurrent callers share one in-flight refresh (prevents a thundering herd on Toast /authentication).
// - invalidate() after a 401; a login that was already running when the token was invalidated is not cached.
// The Edge Functions use the same rules through supabase/functions/_shared/token_cache.ts (keyed per host +
// client id, plus withAuthRetry: on 401 invalidate and retry once); this module is the reference implementation.

export interface ToastTokenResponse {
  token: { accessToken: string; expiresIn: number; tokenType: string };
}

export type FetchToken = () => Promise<ToastTokenResponse>;

export const REFRESH_WINDOW_MS = 60_000;

interface CachedToken {
  accessToken: string;
  expiresAt: number; // epoch ms
}

export class ToastTokenCache {
  private cached: CachedToken | null = null;
  private inflight: Promise<string> | null = null;
  private generation = 0;
  private readonly fetchToken: FetchToken;
  private readonly now: () => number;
  fetchCount = 0;

  constructor(fetchToken: FetchToken, now: () => number = Date.now) {
    this.fetchToken = fetchToken;
    this.now = now;
  }

  /** True when the cached token is missing or inside its final 60 seconds. */
  needsRefresh(): boolean {
    return !this.cached || this.cached.expiresAt - this.now() <= REFRESH_WINDOW_MS;
  }

  async getAccessToken(): Promise<string> {
    if (!this.needsRefresh()) return this.cached!.accessToken;
    if (this.inflight) return this.inflight;
    const generation = this.generation;
    this.inflight = (async () => {
      try {
        this.fetchCount++;
        const res = await this.fetchToken();
        if (!res?.token?.accessToken) throw new Error("Toast login returned no token");
        const secs = Number.isFinite(res.token.expiresIn) && res.token.expiresIn > 0 ? res.token.expiresIn : 3600;
        if (generation === this.generation) {
          this.cached = { accessToken: res.token.accessToken, expiresAt: this.now() + secs * 1000 };
        }
        return res.token.accessToken;
      } finally {
        this.inflight = null;
      }
    })();
    return this.inflight;
  }

  /** Call after a 401 from Toast: drop the token so the next call re-authenticates. */
  invalidate(): void {
    this.cached = null;
    this.generation++;
  }
}
