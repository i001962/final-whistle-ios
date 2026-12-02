# Randomness Snap — Score Square shuffle

A Snap Compute snap that takes a caller-supplied seed string and returns a
deterministic shuffle of the 25 Score Square positions (0–24). Same seed in,
same permutation out, so anyone can verify the shuffle. This is a standalone
piece for local testing. It does not touch the Final Whistle iOS app, the
Declare snap, or the Farcaster Snap server.

## The design

The caller supplies a seed. The snap derives randomness from it with a
Fisher-Yates (selection) shuffle: for each step, hash `seed + ":" + counter`,
take the first 4 bytes as a u32, and pick `j = u32 % remaining`.

**Seed commitment.** The seed is committed when the board is created,
before anyone claims squares. The shuffle is derived from that seed when the
board fills. Because the seed is fixed before claims exist, the caller cannot
grind it after seeing who claimed what. The caller is at the center of how
random it is, and the commitment is what makes that fair instead of
exploitable.

## Two entropy paths (both deterministic)

The snap tries SHA256 first, then falls back. The UI shows which path ran.

- **SHA256 path (primary).** `@sha256(seed + ":" + counter)` — the
  `CRYPTO_SHA256` syscall. This is the design the task specifies. It runs
  wherever the host implements the syscall (the real SnapVM, and this
  project's headless test).
- **Pure-SnapScript fallback.** The Farcaster emulator's syscall handler
  does **not** implement `CRYPTO_SHA256` (it returns null for it), so when
  `@sha256` returns null the snap falls back to a polynomial rolling hash
  of the same input string, implemented entirely in SnapScript. Same
  determinism, weaker hash. The two paths give *different* permutations
  for the same seed, and that is expected and documented: each path is
  deterministic within itself.

There is no native `RANDOM` or VRF syscall in Snap Compute. `SESSION_SEED`
exists but is continuous-sessions only and is session-state-derived, not a
VRF. A future VRF would be a separate snap called via `SNAP_CALL`, or a
proof verified with `CRYPTO_VERIFY_ED25519`.

## Run it locally, step by step

You need Node 20+ and `tsx` (plain `node` cannot resolve the
snap-compute package's extensionless imports). Two terminals. All
commands run from this directory
(`final-whistle-ios/snaps/randomness-snap/`), except the emulator step.

The snap server imports the Snap Compute compiler with a relative path
(`../../snap/pkgs/snap-compute/src/index.ts`), which resolves to the
`farcasterxyz/snap` checkout next to this repo (`~/Documents/snap` on a
Mac, `~/workspace/snap` in the sandbox). Make sure that checkout exists.

Run the server with `tsx`. If you do not have it, `npx -y tsx` fetches it:

```bash
npx -y tsx server.mts
```

### 1. Start the snap server

```bash
cd ~/Documents/final-whistle-ios/snaps/randomness-snap
npx -y tsx server.mts
```

It compiles `randomness.snap` to bytecode at startup and serves the snap on
**http://localhost:4446**. You should see:

```
Compiled randomness.snap to 2619 bytes of bytecode
Randomness snap server running on http://localhost:4446
```

Check the snap JSON directly:

```bash
curl -sS -H 'Accept: application/vnd.farcaster.snap+json' http://localhost:4446/
```

You should get a JSON page with `"version": "2.1"` and a `compute` section
carrying the bytecode. If you open http://localhost:4446/ in a plain
browser instead, you get a short HTML hint.

### 2. Start the emulator

The emulator lives in the `farcasterxyz/snap` repo checkout at
`~/Documents/snap/apps/emulator`. It is a Next.js app. In a second terminal:

```bash
cd ~/Documents/snap/apps/emulator
./node_modules/.bin/next dev -p 3000 --webpack
```

It listens on **http://localhost:3000** and redirects `/` to `/emulator`.

### 3. Load the snap in the emulator

Open **http://localhost:3000/emulator** in a browser.

- In the **Snap URL** field, type `http://localhost:4446/` and press Enter
  (or click **Load**).
- In the **FID** field, type a FID to act as, for example `999`.
- The snap renders: "Randomness Snap — Score Square shuffle", a Seed input
  prefilled with `score-square-bha-cry-2026-12-02`, and a **Shuffle**
  button. The banner says "Snap Compute enabled — interactions execute
  locally via SnapVM".

### 4. Shuffle

Click **Shuffle**. The emulator runs the VM locally (no server round-trip;
the log gains a `VM EXECUTE (LOCAL)` entry, about 47k gas). The board
shows "Shuffled positions (0-24):" followed by the permutation, and the
entropy path used.

Try a different seed: type a new seed in the input and click Shuffle again.
The permutation changes. Type the original seed back and it returns to the
original permutation.

## Headless test (no emulator needed)

```bash
npx -y tsx test-shuffle.mts [seed]
```

This compiles the snap, runs it in a SnapVM whose syscall handler
implements `CRYPTO_SHA256` for real, and checks:

- the permutation is a valid shuffle of 0–24 (each exactly once),
- the entropy path is SHA256,
- the same seed run twice gives a byte-identical permutation,
- a different seed gives a different permutation.

To exercise the fallback path (what the emulator does), run:

```bash
NO_SHA256=1 npx -y tsx test-shuffle.mts [seed]
```

That makes the handler return null for `CRYPTO_SHA256`, emulating the
emulator. All checks should still pass, with the path reported as the
pure-SnapScript fallback.

## Emulator test (headless Chrome)

The headless-Chrome emulator test (`test-emulator.mjs`) is sandbox-only:
it hardcodes the sandbox Chrome and puppeteer paths. It is not included
in this repo copy. Use the manual emulator steps above instead.

## Verified locally

Fixed seed `score-square-bha-cry-2026-12-02`:

- **SHA256 path** (headless, `test-shuffle.mts`):
  `24, 20, 18, 7, 12, 14, 17, 2, 19, 5, 3, 21, 11, 1, 4, 9, 10, 15, 23, 6, 0, 16, 13, 8, 22`
- **Fallback path** (headless `NO_SHA256=1`, and the emulator):
  `15, 13, 24, 7, 4, 6, 1, 19, 20, 21, 22, 18, 12, 17, 2, 16, 9, 14, 11, 10, 23, 8, 3, 5, 0`

Both paths: valid shuffle, same seed twice gives a byte-identical
permutation, different seed (`...-12-03`) gives a different permutation.
The emulator's fallback permutation is byte-identical to the headless
fallback permutation for the same seed, which cross-validates the two
environments.

## What did not work / notes

- The emulator's syscall handlers (`apps/emulator/.../page.tsx`, both the
  load and submit handlers, and `useContinuousSession.ts`) do not implement
  `CRYPTO_SHA256`, `SESSION_SEED`, `SNAP_CALL`, or HTTP. They return null
  for those. That is why the snap has the pure-SnapScript fallback, and why
  the emulator always reports the fallback path. The SHA256 path is verified
  headlessly only. This is a limitation of the emulator, not of the snap.
- The button's submit `target` must be a valid URL: the snap validator
  rejects the empty-string target (`""`) the compute-hello and kitchen-sink
  examples use (`Invalid URL: ""`). This snap sets the target to its own
  dev URL, `http://localhost:4446/`. For a public deploy, set it to the
  snap's public URL.
- Arrays in SnapScript are append-only (`@array_push` returns a new array);
  there is no in-place index assignment. The shuffle is therefore a
  selection shuffle (pick a random remaining element, rebuild the remaining
  array without it) rather than an in-place Fisher-Yates swap. Same result,
  same determinism.
- The shuffle uses the first 4 bytes of each hash as a u32 and takes
  `u32 % remaining`, which has a negligible modulo bias (2^32 is not a
  multiple of 25). Fine for a board shuffle; not a cryptographic
  construction.

## Files

- `randomness.snap` — the SnapScript source (shuffle, both entropy paths,
  UI).
- `server.mts` — snap server, port 4446 (compute-hello pattern).
- `test-shuffle.mts` — headless VM test (SHA256 path, and fallback with
  `NO_SHA256=1`).
