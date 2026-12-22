// toast-orders: WRITE a paid order to Toast (Orders API v2). Logic and its rules live in handler.ts.
import { handler } from "./handler.ts";

Deno.serve(handler);
