// pay: the payment service. Logic and rules: handler.ts. How to use it: docs/PAYMENTS.md.
import { handler } from "./handler.ts";

Deno.serve(handler);
