# Score Square as a Farcaster Snap

A Farcaster Snap server that serves the Score Square board as snap JSON,
so it can be tested locally in the Farcaster snap emulator. This is a
standalone piece for local testing. It does not touch the Final Whistle
iOS app or the Declare snap.

The snap is the **claim interface only**: a 5x5 grid, home score digits
down one side, away digits across the top. Tap an unclaimed cell to claim
it. The board is BHA vs CRY, creator FID 4294967327, seeded with 2 claims
(FID 4294967342 at row 1 col 2, FID 4163 at row 3 col 0) so it matches the
other Score Square versions.

## What is deliberately NOT in this snap

Shuffle, score-setting, finalize, and winners. Those stay in the Final
Whistle iOS app. This server only records claims and returns the board.

## How it works

- The server is Hono + `@farcaster/snap-hono`, copied from the template
  in `farcasterxyz/snap` (`template/`). It serves the board as a
  `cell_grid` (5x5) snap page.
- Tap a cell and the client POSTs to the server. The POST carries a
  JFS (JSON Farcaster Signature) envelope: the header names the FID
  and the Ed25519 key, the payload carries the tap (`inputs.grid_tap`
  = `"row,col"`), and the signature covers both. The server verifies
  it before the handler runs: the Ed25519 signature must check out,
  and the signing key must still be active for that FID on the hub
  (`registerSnapHandler` → `parseRequest` → `verifyJFS`). The FID the
  claim is recorded under comes from that verified JFS, nowhere else.
- Claims live in an in-memory store on the server. A restart resets
  the board to the 2-claim seed.
- If a cell is already taken, the server returns the board unchanged
  with the notice "That square was just taken. Pick another."
- When the board fills (25 claims) it shows "Board full, waiting for
  the creator."

## Run it locally, step by step

You need Node 20+ and npm. Two terminals (or one terminal and two
background jobs). The snap server lives in this repo under
`snaps/score-square-farcaster/`; the emulator lives in a separate
clone of `farcasterxyz/snap` (see step 3).

### 1. Install dependencies

```bash
cd ~/Documents/final-whistle-ios/snaps/score-square-farcaster
npm install
```

### 2. Start the snap server

```bash
npm run dev
```

It listens on **http://localhost:3011**. You should see:

```
Score Square snap listening on http://localhost:3011
```

Check the board JSON directly:

```bash
curl -sS -H 'Accept: application/vnd.farcaster.snap+json' http://localhost:3011/
```

You should get a JSON page with `"version": "2.0"`, a `cell_grid`
with 25 cells, and `"2 / 25 claimed"` in the counts. If you open
http://localhost:3011/ in a plain browser instead, you get a short
plain-text hint (the snap JSON needs the `Accept` header).

`npm run dev` sets `SKIP_JFS_VERIFICATION=true`. That skips the
signature check in local dev because the emulator sends dev JFS
signatures, but the POST body must still be a JFS envelope and the
FID still comes from that envelope. Do not ship with verification
skipped. In production `registerSnapHandler` verifies JFS fully.

### 3. Start the emulator

The emulator lives in the `farcasterxyz/snap` repo. Clone it once if
you do not have it:

```bash
git clone https://github.com/farcasterxyz/snap.git ~/Documents/snap
cd ~/Documents/snap
pnpm install
```

It is a Next.js app. In a second terminal:

```bash
cd ~/Documents/snap/apps/emulator
./node_modules/.bin/next dev -p 3000 --webpack
```

It listens on **http://localhost:3000** and redirects `/` to
`/emulator`. (Use the local `next` binary as above; if you have pnpm,
`pnpm dev` does the same thing.)

### 4. Point the emulator at the snap

Open **http://localhost:3000/emulator** in a browser.

- In the **Snap URL** field, type `http://localhost:3011/` and press
  Enter (or click **Load**).
- In the **FID** field, type a FID to act as, for example `999`.
  That FID is the one your taps will be signed as.
- The board renders on the left: "Score Square", "BHA vs CRY", the
  5x5 grid with `7342` and `4163` already claimed, "2 / 25 claimed".
  The snap JSON and a request log appear on the right.

### 5. Tap a cell

Click any light-grey (unclaimed) cell. The emulator POSTs the tap to
the snap server, the server records the claim under your FID, and the
board re-renders: the cell turns lime green with `YOU`, and the count
goes to `3 / 25 claimed`. The log gains a `POST /API/SNAP · 200`
entry, and the server terminal logs the tap and the claim.

Try tapping an already-claimed cell (for example `7342`): the board
comes back unchanged with the notice "That square was just taken.
Pick another." and the count does not move.

### 6. Reset the board

Either restart the snap server (the in-memory store resets to the
2-claim seed), or, while it is running:

```bash
curl -sS http://localhost:3011/reset
```

That returns the board to the 2-claim seed (BHA vs CRY).

## Files

- `src/index.ts` — the Hono app + Score Square snap handler (the board,
  the claim logic, the JFS note, the `/reset` route).
- `src/server.ts` — local dev server, port 3011.
- `package.json`, `tsconfig.json` — deps and TypeScript config.
- `test-emulator.mjs` — loads the snap in the emulator in headless
  Chrome and screenshots the board.
- `test-tap.mjs` — loads the snap, taps the top-left cell, and checks
  the count goes 2 → 3. Needs a Chrome binary; see the file header.
- `emulator-board.png`, `emulator-board-after-tap.png` — screenshots
  from the verified local run (phone width, 390px).

## Verified locally

GET returns the board JSON (25 cells, 2 seeded claims). A POST tap
records a claim and the board re-renders at 3/25. A second tap on a
taken cell returns the board unchanged with the taken notice. The
emulator renders the board and a tap updates it (see the screenshots).
