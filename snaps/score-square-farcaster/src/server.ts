import { serve } from "@hono/node-server";
import app from "./index.js";

// Local development only. Excluded when deploying (Node-only adapter).
const port = Number(process.env.PORT ?? "3011");

serve({ fetch: app.fetch, port });

console.log(`Score Square snap listening on http://localhost:${port}`);
console.log(`GET the board: curl -sS -H 'Accept: application/vnd.farcaster.snap+json' http://localhost:${port}/`);
console.log(`Reset the board: curl -sS http://localhost:${port}/reset`);
