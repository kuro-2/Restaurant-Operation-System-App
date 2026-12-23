// demo-shop: another app using the payment service. See handler.ts.
import { handler } from "./handler.ts";

Deno.serve(handler);
