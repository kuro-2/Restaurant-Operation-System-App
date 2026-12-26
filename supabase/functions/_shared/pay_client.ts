// The plug: everything an app's server needs to use the payment service. Four calls (take a payment,
// get its status, cancel, refund) and one check for the signed updates the service sends.
// It has no dependency on PCD; the demo shop and the PCD app both use it. Keep the access key on a server.
import { httpFetch } from "./http.ts";
import { verifySignature } from "./stripe.ts";

export type PayStatus = "waiting" | "paid" | "failed" | "expired" | "refunded";
export type PayRefund = { refund_id: string; reference: string; amount: number; status: "pending" | "succeeded" | "failed"; source: string; error?: string | null };
export type Payment = {
  payment_id: string;
  status: PayStatus;
  pay_url: string | null;
  restaurant: string;
  amount: number;
  currency: string;
  reference: string;
  mode: "test" | "live";
  reason?: string | null;
  paid_amount?: number | null;
  refunded_amount: number;
  late?: boolean;
  card?: { brand?: string; last4?: string; label?: string } | null;
  metadata?: Record<string, unknown>;
  refunds?: PayRefund[];
  /** set once the guest has disputed the payment; status ends as won, lost, warning_closed or prevented */
  dispute?: { status?: string; reason?: string; amount?: number; due_by?: string | null } | null;
};
export type PaymentRequest = {
  restaurant: string;
  amount: number;
  currency?: string;
  reference: string;
  return_url: string;
  cancel_url?: string;
  description?: string;
  email?: string;
  expires_at?: string;
  metadata?: Record<string, unknown>;
};

/** The service answered with an error; `code` is one of the codes in docs/PAYMENTS.md. */
export class PayError extends Error {
  constructor(message: string, readonly code: string, readonly status: number) {
    super(message);
    this.name = "PayError";
  }
}

export class PayClient {
  constructor(private readonly url: string, private readonly accessKey: string) {}

  private async call<T>(method: string, path: string, body?: unknown): Promise<T> {
    // every write carries the app's reference, so the service gives the same answer to a repeat
    const r = await httpFetch(this.url.replace(/\/+$/, "") + path, {
      method,
      headers: { authorization: `Bearer ${this.accessKey}`, "content-type": "application/json" },
      body: body === undefined ? undefined : JSON.stringify(body),
    }, { timeoutMs: 25000, providerDedupes: true, maxAttempts: 2 });
    const d = await r.json().catch(() => ({})) as Record<string, unknown>;
    if (!r.ok) throw new PayError(String(d.error ?? `The payment service answered ${r.status}.`), String(d.code ?? "error"), r.status);
    return d as T;
  }

  take = (p: PaymentRequest) => this.call<Payment>("POST", "", p);
  status = (id: string) => this.call<Payment>("GET", `/${encodeURIComponent(id)}`);
  cancel = (id: string) => this.call<Payment>("POST", `/${encodeURIComponent(id)}/cancel`, {});
  /** Leave amount out to refund everything that is left. */
  refund = (id: string, p: { reference: string; amount?: number; reason?: string }) =>
    this.call<PayRefund & { payment: Payment }>("POST", `/${encodeURIComponent(id)}/refund`, p);
}

export type PayUpdate = { id: string; type: string; created_at: string; payment: Payment };

/** Checks the `pay-signature` header against the raw body. Null = don't trust it. */
export async function readUpdate(rawBody: string, signature: string | null, signingSecret: string): Promise<PayUpdate | null> {
  if (!(await verifySignature(signature, rawBody, signingSecret))) return null;
  try {
    return JSON.parse(rawBody) as PayUpdate;
  } catch {
    return null;
  }
}
