// Toast webhook ingress (signed events → toast_webhook_events, menu/stock refresh). Logic: handler.ts.
import { handler } from "./handler.ts";

Deno.serve(handler);
