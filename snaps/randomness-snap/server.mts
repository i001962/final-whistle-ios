/**
 * Randomness snap server (Snap Compute).
 *
 * Serves the Score Square randomness snap as a SnapResponse with an inline
 * compute section, so the Farcaster emulator can load it and run the VM
 * client-side. Follows the compute-hello example pattern.
 *
 * Run:   npx -y tsx server.mts
 *   (plain node cannot resolve the snap-compute package's extensionless imports).
 * Then:  open http://localhost:3000/emulator and enter http://localhost:4446
 *         (see README.md for the full steps).
 */
import { readFileSync } from "node:fs";
import { compile } from "../../../snap/pkgs/snap-compute/src/index.ts";
import http from "node:http";

const SNAP_SCRIPT = readFileSync("./randomness.snap", "utf8");
const bytecode = compile(SNAP_SCRIPT);
const bytecodeBase64 = Buffer.from(bytecode).toString("base64url");
console.log(`Compiled randomness.snap to ${bytecode.length} bytes of bytecode`);

const SNAP_MEDIA_TYPE = "application/vnd.farcaster.snap+json";

const snapResponse = JSON.stringify({
  version: "2.1",
  theme: { accent: "purple" },
  compute: {
    bytecode: bytecodeBase64,
    entrypoint: "main",
    gas_limit: 500000,
    capabilities: ["user_state"],
  },
  ui: {
    root: "fallback",
    elements: {
      fallback: {
        type: "text",
        props: {
          content: "This snap requires Snap Compute support.",
        },
      },
    },
  },
});

const server = http.createServer((req, res) => {
  console.log(`${req.method} ${req.url} Accept: ${req.headers.accept}`);

  res.setHeader("Access-Control-Allow-Origin", "*");
  res.setHeader("Access-Control-Allow-Methods", "GET, POST, OPTIONS");
  res.setHeader("Access-Control-Allow-Headers", "Content-Type, Accept");

  if (req.method === "OPTIONS") {
    res.writeHead(204);
    res.end();
    return;
  }

  const accept = req.headers.accept ?? "";
  if (accept.includes(SNAP_MEDIA_TYPE) || accept.includes("application/json")) {
    res.writeHead(200, {
      "Content-Type": `${SNAP_MEDIA_TYPE}; charset=utf-8`,
      Vary: "Accept",
    });
    res.end(snapResponse);
    return;
  }

  res.writeHead(200, { "Content-Type": "text/html" });
  res.end(
    `<html><body><h1>Randomness Snap</h1><p>Open this URL in the <a href="http://localhost:3000/emulator">Snap Emulator</a>.</p></body></html>`,
  );
});

server.listen(4446, () => {
  console.log("Randomness snap server running on http://localhost:4446");
});
