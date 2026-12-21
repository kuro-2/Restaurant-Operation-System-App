// HTTP with a timeout and a retry policy that never duplicates a write.
//
// The rule (AGENTS.md invariant 5, .agents/rules/toast-pos-protocol.md "Rate limits"):
//   • Safe calls (GET / HEAD / PUT / DELETE / OPTIONS, or a POST the provider is known to de-duplicate on
//     the idempotency key we send) are retried on timeouts, network errors, 5xx and 429.
//   • Other POSTs (Toast order create, OpenTable slot lock / reservation, checkout session create) are
//     retried ONLY when we know the provider did not act on them:
//       – HTTP 429 (the provider refused the call before processing it), honouring Retry-After;
//       – a connection error raised before the request left this machine (DNS failure, connection refused).
//     A timeout, a dropped connection or a 5xx after sending is an UNKNOWN outcome: the caller gets an
//     UncertainRequestError (or the 5xx response) and must look the write up before trying again.
// Pure apart from fetch and timers, which can be swapped in tests (see setHttpRuntime).

export type HttpRuntime = {
  fetch: typeof fetch;
  sleep: (ms: number) => Promise<void>;
  random: () => number;
};

const defaultRuntime: HttpRuntime = {
  fetch: (input, init) => globalThis.fetch(input, init),
  sleep: (ms) => new Promise((res) => setTimeout(res, ms)),
  random: Math.random,
};
let rt: HttpRuntime = { ...defaultRuntime };

/** Tests swap fetch / sleep here; call with no argument to restore the defaults. */
export function setHttpRuntime(patch?: Partial<HttpRuntime>) {
  rt = patch ? { ...rt, ...patch } : { ...defaultRuntime };
}

/** The request outcome is not known: it may or may not have been applied by the provider. */
export class UncertainRequestError extends Error {
  readonly uncertain = true;
  constructor(message: string, override readonly cause?: unknown) {
    super(message);
    this.name = "UncertainRequestError";
  }
}

export const isUncertain = (e: unknown): e is UncertainRequestError =>
  e instanceof UncertainRequestError || (typeof e === "object" && e !== null && (e as { uncertain?: boolean }).uncertain === true);

const IDEMPOTENT = new Set(["GET", "HEAD", "PUT", "DELETE", "OPTIONS"]);
export const isIdempotentMethod = (method?: string) => IDEMPOTENT.has(String(method ?? "GET").toUpperCase());

/**
 * True when a fetch error happened before any byte of the request was sent, so even a write can be
 * retried. Deno reports these as TypeError with the OS error text; we match the connect-phase ones only.
 */
export function isPreSendError(e: unknown): boolean {
  if (!(e instanceof Error)) return false;
  if (e.name === "AbortError" || e.name === "TimeoutError") return false;
  const msg = `${e.message} ${(e as { cause?: unknown }).cause ?? ""}`.toLowerCase();
  return /connection refused|econnrefused|dns error|failed to lookup address|name or service not known|no such host|getaddrinfo|tcp connect error|network is unreachable|enetunreach|ehostunreach|certificate|invalid url/
    .test(msg);
}

export type RetryPolicy = {
  method: string;
  /** The provider de-duplicates repeated writes carrying the same idempotency key / external id. */
  providerDedupes?: boolean;
  maxAttempts?: number;
};

export type Outcome = { status: number } | { error: unknown };

/** Decide whether attempt number `attempt` (0-based) may be followed by another one. */
export function shouldRetry(p: RetryPolicy, attempt: number, outcome: Outcome): boolean {
  const safe = isIdempotentMethod(p.method) || p.providerDedupes === true;
  const max = p.maxAttempts ?? (safe ? 3 : 2);
  if (attempt + 1 >= max) return false;
  if ("status" in outcome) {
    if (outcome.status === 429) return true; // refused before processing
    if (outcome.status >= 500 || outcome.status === 408) return safe;
    return false;
  }
  if (isPreSendError(outcome.error)) return true;
  return safe;
}

/** Back-off before the next attempt: Retry-After when given (capped), otherwise exponential with jitter. */
export function backoffMs(attempt: number, retryAfter: string | null, random = Math.random, capMs = 5000): number {
  if (retryAfter) {
    const secs = Number(retryAfter);
    if (Number.isFinite(secs) && secs >= 0) return Math.min(secs * 1000, capMs);
    const at = Date.parse(retryAfter);
    if (Number.isFinite(at)) return Math.max(0, Math.min(at - Date.now(), capMs));
  }
  const base = 400 * 2 ** attempt;
  return Math.min(base + Math.floor(random() * base * 0.5), capMs);
}

export type FetchOptions = {
  timeoutMs?: number;
  providerDedupes?: boolean;
  maxAttempts?: number;
};

/**
 * fetch with a timeout and the retry policy above. Returns the last Response (any status) or throws:
 * UncertainRequestError when a write may have reached the provider, a plain Error otherwise.
 */
export async function httpFetch(url: string, init: RequestInit = {}, opts: FetchOptions = {}): Promise<Response> {
  const method = String(init.method ?? "GET").toUpperCase();
  const policy: RetryPolicy = { method, providerDedupes: opts.providerDedupes, maxAttempts: opts.maxAttempts };
  const timeoutMs = opts.timeoutMs ?? 20000;
  for (let attempt = 0;; attempt++) {
    const ctl = new AbortController();
    const timer = setTimeout(() => ctl.abort(new DOMException("timed out", "TimeoutError")), timeoutMs);
    let outcome: Outcome;
    let res: Response | null = null;
    try {
      res = await rt.fetch(url, { ...init, method, signal: ctl.signal });
      outcome = { status: res.status };
    } catch (e) {
      outcome = { error: e };
    } finally {
      clearTimeout(timer);
    }
    if (shouldRetry(policy, attempt, outcome)) {
      if (res) await res.body?.cancel().catch(() => {});
      await rt.sleep(backoffMs(attempt, res?.headers.get("retry-after") ?? null, rt.random));
      continue;
    }
    if (res) return res;
    const err = (outcome as { error: unknown }).error;
    const text = err instanceof Error ? err.message : String(err);
    const safe = isIdempotentMethod(method) || opts.providerDedupes === true;
    if (!safe && !isPreSendError(err)) {
      throw new UncertainRequestError(`No answer to ${method} ${new URL(url).pathname} (${text}); it may have gone through.`, err);
    }
    throw err instanceof Error ? err : new Error(text);
  }
}
