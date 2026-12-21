// opentable: availability (public, rate-limited) and booking writes. Logic and rules: handler.ts.
import { handler } from "./handler.ts";

Deno.serve(handler);
