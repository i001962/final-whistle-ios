import { Hono } from "hono";
import { SPEC_VERSION, type SnapFunction, type SnapHandlerResult } from "@farcaster/snap";
import { registerSnapHandler } from "@farcaster/snap-hono";

// Score Square as a Farcaster Snap (local testing only).
//
// The snap is the CLAIM interface. A 5x5 grid: home score digits down
// one side, away digits across the top, one claimable cell per
// (home digit, away digit) pair. Tap a cell and the client POSTs to
// this server with a JFS signature; the server verifies it (see the
// JFS note below), records the claim, and returns the updated board.
//
// Deliberately NOT here: shuffle, score-setting, finalize, winners.
// Those stay in the Final Whistle iOS app. This server only claims.

const MATCH = { home: "BHA", away: "CRY", creator: 4294967327 };

type Claim = { row: number; col: number; fid: number; claimedAt: string };

// In-memory claim store (local testing only — a restart resets the
// board to the seed below). Production would persist this.
const claims: Claim[] = [
  { row: 1, col: 2, fid: 4294967342, claimedAt: "2026-12-01T23:00:00Z" },
  { row: 3, col: 0, fid: 4163, claimedAt: "2026-12-01T23:05:00Z" },
];

const DIGITS = ["0", "1", "2", "3", "4+"] as const;

function shortFid(fid: number): string {
  return String(fid).slice(-4);
}

function viewerFid(ctx: Parameters<SnapFunction>[0]): number | undefined {
  // POST always carries the verified user. GET carries it best-effort
  // (anonymous when the client does not send X-Snap-Payload).
  if (ctx.action.type === "post") return ctx.action.user.fid;
  if (ctx.action.type === "get") return ctx.action.user?.fid;
  return undefined;
}

function boardPage(base: string, viewer: number | undefined, notice: string): SnapHandlerResult {
  const claimed = claims.length;
  const full = claimed >= 25;
  const mine = viewer !== undefined
    ? claims.find((c) => c.fid === viewer)
    : undefined;

  const cells = [];
  for (let r = 0; r < 5; r++) {
    for (let c = 0; c < 5; c++) {
      const claim = claims.find((x) => x.row === r && x.col === c);
      if (claim === undefined) {
        cells.push({ row: r, col: c, value: `${r},${c}` });
      } else if (viewer !== undefined && claim.fid === viewer) {
        cells.push({
          row: r, col: c, value: `${r},${c}`,
          content: "YOU", color: "#a2e634", textColor: "#050712",
        });
      } else {
        cells.push({
          row: r, col: c, value: `${r},${c}`,
          content: shortFid(claim.fid), color: "#262c52",
        });
      }
    }
  }

  let counts = `${claimed} / 25 claimed`;
  if (mine !== undefined) {
    counts += ` · My square: ${DIGITS[mine.row]}–${DIGITS[mine.col]}`;
  }
  const status = full
    ? "Board full, waiting for the creator."
    : "";

  return {
    version: SPEC_VERSION,
    theme: { accent: "purple" },
    ui: {
      root: "page",
      elements: {
        page: {
          type: "stack",
          props: {},
          children: ["title", "matchLine", "axisLine", "board", "counts", "statusLine", "noticeLine"],
        },
        title: {
          type: "text",
          props: { content: "Score Square", weight: "bold", align: "center" },
        },
        matchLine: {
          type: "text",
          props: { content: `${MATCH.home} vs ${MATCH.away}`, align: "center" },
        },
        axisLine: {
          type: "text",
          props: {
            content: "Columns: away 0 · 1 · 2 · 3 · 4+  —  Rows: home 0 · 1 · 2 · 3 · 4+",
            size: "sm",
            align: "center",
          },
        },
        board: {
          type: "cell_grid",
          props: {
            name: "grid_tap",
            cols: 5,
            rows: 5,
            cells,
            cellAspectRatio: "square",
            gap: "sm",
          },
          on: {
            press: { action: "submit", params: { target: `${base}/` } },
          },
        },
        counts: {
          type: "text",
          props: { content: counts, align: "center" },
        },
        statusLine: {
          type: "text",
          props: { content: status === "" ? " " : status, align: "center" },
        },
        noticeLine: {
          type: "text",
          props: { content: notice === "" ? " " : notice, align: "center" },
        },
      },
    },
  };
}

function snapBaseUrlFromRequest(request: Request): string {
  const fromEnv = process.env.SNAP_PUBLIC_BASE_URL?.trim();
  if (fromEnv) return fromEnv.replace(/\/$/, "");
  const forwardedHost = request.headers.get("x-forwarded-host");
  const hostHeader = request.headers.get("host");
  const host = (forwardedHost ?? hostHeader)?.split(",")[0].trim();
  const isLoopback =
    host !== undefined &&
    /^(localhost|127\.0\.0\.1|\[::1\]|::1)(:\d+)?$/.test(host);
  const forwardedProto = request.headers.get("x-forwarded-proto");
  const proto = forwardedProto
    ? forwardedProto.split(",")[0].trim().toLowerCase()
    : isLoopback
      ? "http"
      : "https";
  if (host) return `${proto}://${host}`.replace(/\/$/, "");
  return `http://localhost:${process.env.PORT ?? "3011"}`.replace(/\/$/, "");
}

const snap: SnapFunction = async (ctx) => {
  const base = snapBaseUrlFromRequest(ctx.request);
  const viewer = viewerFid(ctx);

  if (ctx.action.type === "post") {
    // A cell tap. The client POSTs the pressed cell's value in
    // inputs["grid_tap"] as "row,col" (see the cell_grid spec: press
    // to act writes the cell value, or "row,col" when no value is set).
    //
    // JFS: registerSnapHandler already verified this POST before the
    // handler runs — Ed25519 signature over the JFS envelope, plus a
    // hub check that the signing key is still active for the FID.
    // ctx.action.user.fid is the verified signer. In local dev the
    // signature check is skipped (SKIP_JFS_VERIFICATION=true in
    // `npm run dev`) because the emulator sends dev signatures, but
    // the body must still be a JFS envelope and the FID still comes
    // from that envelope. Never trust a FID from anywhere else.
    const fid = ctx.action.user.fid;
    const raw = ctx.action.inputs["grid_tap"];
    const tap = typeof raw === "string" ? raw : Array.isArray(raw) ? raw[0] : undefined;
    console.log(`[snap] tap from FID ${fid}: grid_tap=${tap}`);

    let notice = "";
    if (tap !== undefined) {
      const [rowS, colS] = tap.split(",");
      const row = Number(rowS);
      const col = Number(colS);
      if (Number.isInteger(row) && Number.isInteger(col) && row >= 0 && row < 5 && col >= 0 && col < 5) {
        const taken = claims.find((c) => c.row === row && c.col === col);
        if (taken !== undefined) {
          notice = "That square was just taken. Pick another.";
          console.log(`[snap] cell ${row},${col} already claimed by ${taken.fid}; no change`);
        } else if (claims.length >= 25) {
          notice = "Board full, waiting for the creator.";
        } else {
          claims.push({ row, col, fid, claimedAt: new Date().toISOString() });
          notice = "Square claimed!";
          console.log(`[snap] claim recorded: FID ${fid} -> ${row},${col} (${claims.length}/25)`);
        }
      }
    }
    return boardPage(base, fid, notice);
  }

  return boardPage(base, viewer, "");
};

const app = new Hono();

registerSnapHandler(app, snap, {
  og: {},
});

// Dev-only reset: clear claims back to the 2-claim seed.
// GET http://localhost:3011/reset
app.get("/reset", (c) => {
  claims.length = 0;
  claims.push(
    { row: 1, col: 2, fid: 4294967342, claimedAt: "2026-12-01T23:00:00Z" },
    { row: 3, col: 0, fid: 4163, claimedAt: "2026-12-01T23:05:00Z" },
  );
  return c.text("Board reset to the 2-claim seed (BHA vs CRY).\n");
});

export default app;
