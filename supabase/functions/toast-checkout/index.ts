// toast-checkout: hosted checkout create / verify / refund / webhook. Logic and rules: handler.ts.
import { handler } from "./handler.ts";

Deno.serve(handler);
