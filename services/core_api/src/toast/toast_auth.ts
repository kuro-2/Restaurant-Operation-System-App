// Toast OAuth client-credentials token cache (master plan: "cache 24h tokens, refresh in the final 60s").
// - One token per (clientId, restaurant scope) cached in memory.
// - Refresh happens when < 60s of validity remain (never use a token in its last minute).
// - Single-flight: concurrent callers share one in-flight refresh (prevents a thundering herd on Toast /authentication).
// In the Supabase deployment the same logic runs inside an Edge Function; this module is the reference implementation.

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
    this.inflight = (async () => {
      try {
        this.fetchCount++;
        const res = await this.fetchToken();
        this.cached = {
          accessToken: res.token.accessToken,
          expiresAt: this.now() + res.token.expiresIn * 1000,
        };
        return this.cached.accessToken;
      } finally {
        this.inflight = null;
      }
    })();
    return this.inflight;
  }

  /** Call after a 401 from Toast: drop the token so the next call re-authenticates. */
  invalidate(): void {
    this.cached = null;
  }
}
