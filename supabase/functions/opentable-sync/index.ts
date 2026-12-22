// opentable-sync: pull OpenTable changes into the app. Logic and rules: handler.ts.
import { handler } from "./handler.ts";

Deno.serve(handler);
