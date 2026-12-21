// OAuth client-credentials token cache shared by the Toast and OpenTable clients.
// Same rules as services/core_api/src/toast/toast_auth.ts (the reference implementation, tested there):
//   • one token per key (host + client id), kept until it has ≤ 60 s left (Toast tokens live 24 h);
//   • single-flight: concurrent callers share one login instead of a thundering herd;
//   • invalidate on a 401 so the next call logs in again (the caller retries once).
// A login that fails is not cached, and an invalidate during a login does not resurrect the old token.

export const REFRESH_WINDOW_MS = 60_000;

export type IssuedToken = { accessToken: string; expiresInSeconds: number };

type Entry = { accessToken: string; expiresAt: number; generation: number };

export class TokenCache {
  private entries = new Map<string, Entry>();
  private inflight = new Map<string, Promise<string>>();
  private generations = new Map<string, number>();
  logins = 0;

  constructor(private readonly now: () => number = Date.now) {}

  private gen(key: string) {
    return this.generations.get(key) ?? 0;
  }

  needsRefresh(key: string): boolean {
    const e = this.entries.get(key);
    return !e || e.generation !== this.gen(key) || e.expiresAt - this.now() <= REFRESH_WINDOW_MS;
  }

  get(key: string, login: () => Promise<IssuedToken>): Promise<string> {
    if (!this.needsRefresh(key)) return Promise.resolve(this.entries.get(key)!.accessToken);
    const running = this.inflight.get(key);
    if (running) return running;
    const generation = this.gen(key);
    const p = (async () => {
      try {
        this.logins++;
        const t = await login();
        if (!t.accessToken) throw new Error("Login returned no token.");
        const secs = Number.isFinite(t.expiresInSeconds) && t.expiresInSeconds > 0 ? t.expiresInSeconds : 3600;
        if (generation === this.gen(key)) {
          this.entries.set(key, { accessToken: t.accessToken, expiresAt: this.now() + secs * 1000, generation });
        }
        return t.accessToken;
      } finally {
        this.inflight.delete(key);
      }
    })();
    this.inflight.set(key, p);
    return p;
  }

  /** After a 401: forget the token so the next call logs in again. */
  invalidate(key: string, staleToken?: string) {
    const e = this.entries.get(key);
    if (staleToken && e && e.accessToken !== staleToken) return; // someone already refreshed it
    this.entries.delete(key);
    this.generations.set(key, this.gen(key) + 1);
  }

  clear() {
    this.entries.clear();
    this.inflight.clear();
    this.generations.clear();
    this.logins = 0;
  }
}

/**
 * Run an authenticated call; on 401 invalidate the token and try once more with a fresh login.
 * A 401 means the provider rejected the call before acting on it, so repeating a write is safe.
 */
export async function withAuthRetry<T extends { status: number }>(
  cache: TokenCache,
  key: string,
  login: () => Promise<IssuedToken>,
  call: (token: string) => Promise<T>,
): Promise<T> {
  const tok = await cache.get(key, login);
  const first = await call(tok);
  if (first.status !== 401) return first;
  cache.invalidate(key, tok);
  const fresh = await cache.get(key, login);
  return call(fresh);
}
