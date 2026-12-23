// pcd-pay: PCD's plug into the payment service. Logic and rules: handler.ts.
import { handler } from "./handler.ts";

Deno.serve(handler);
