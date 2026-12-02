# Randomness Snap — uniform values in [0, 1)

A Snap Compute snap that takes a caller-supplied seed string and a count N,
and returns N uniform random values in [0, 1), one per counter. Same seed +
same N in, same N values out, byte-identical, so anyone can verify the
output. This is a standalone piece for local testing. It does not touch the
Final Whistle iOS app, the Declare snap, or the Farcaster Snap server.

## The design

The snap is a primitive, not a game. It does not shuffle, pick, or range.
The calling snap decides how to use the values.

Each value is derived as `u = u32 / 2^32`, where `u32` is the first 4 bytes
of the hash of `seed + ":" + counter`, counter 0..N-1. That gives a value in
[0, 1). The count N is supplied by the caller (default 25, clamped to
1..100; a missing or invalid count falls back to 25).

**Caller example — Score Square shuffle (Fisher-Yates).** The caller takes
the N values and shuffles its own list:

```
for i from len-1 down to 1:
  j = floor(u[i] * (i + 1))
  swap(a[i], a[j])
```

With u in [0, 1), j is uniform in [0, i]. For Score Square, N=25 values
shuffle the 25 board positions.

**Seed commitment.** The seed is committed when the board is created,
before anyone claims squares. The values are derived from that seed when the
board fills. Because the seed is fixed before claims exist, the caller cannot
grind it after seeing who claimed what. The caller is at the center of how
random it is, and the commitment is what makes that fair instead of
exploitable.

## Two entropy paths (both deterministic)

The snap tries SHA256 first, then falls back. The UI shows which path ran.

- **SHA256 path (primary).** `@sha256(seed + ":" + counter)` — the
  `CRYPTO_SHA256` syscall. It runs wherever the host implements the syscall
  (the real SnapVM, and this project's headless test).
- **Pure-SnapScript fallback.** The Farcaster emulator's syscall handler
  does **not** implement `CRYPTO_SHA256` (it returns null for it), so when
  `@sha256` returns null the snap falls back to a pure-SnapScript hash,
  implemented entirely in SnapScript. Same determinism, weaker hash. The
  two paths give *different* values for the same seed, and that is expected
  and documented: each path is deterministic within itself.

  The fallback hash is a polynomial rolling hash over the seed with a
  counter-dependent multiplier (`31 + 2*counter`), plus a multiplicative
  finalizer (`x 1103515245 mod 2^32`). Both parts are needed. A plain
  rolling hash is linear in its input: a counter in the message only
  produced an arithmetic progression of nearly identical values, and two
  seeds differing only in the last character gave hashes differing by 1.
  The counter-dependent multiplier makes the hash a polynomial in the
  counter (nonlinear, so consecutive counters give unrelated hashes), and
  the finalizer turns a difference of 1 into a large one. The multiplier
  must stay odd, or its high powers vanish mod 2^32; the finalizer's
  product stays below 2^63, so i64 never wraps negative. SnapScript has no
  bitwise operators (the VM has the opcodes, the language does not expose
  them), so there is no xor-shift finalizer available — arithmetic only.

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
(`../../../snap/pkgs/snap-compute/src/index.ts`), which resolves to the
`farcasterxyz/snap` checkout next to this repo (`~/Documents/snap` on a
Mac, `~/workspace/snap` in the sandbox). Make sure that checkout exists.
Note: Snap Compute lives on the `fip-21-snap-compute` branch of
`farcasterorg/snap`, not on `farcasterxyz/snap` main — the emulator that
can run compute snaps also comes from that branch.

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
Compiled randomness.snap to 2602 bytes of bytecode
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
- The snap renders: "Randomness Snap — uniform values in [0, 1)", a Seed
  input prefilled with `score-square-bha-cry-2026-12-02`, a Count input
  prefilled with `25`, and a **Generate** button. The banner says "Snap
  Compute enabled — interactions execute locally via SnapVM".

### 4. Generate

Click **Generate**. The emulator runs the VM locally (no server round-trip;
the log gains a `VM EXECUTE (LOCAL)` entry). The snap shows "Uniform
values in [0, 1):" followed by the N values, and the entropy path used.

Try a different seed: type a new seed in the input and click Generate
again. The values change. Type the original seed back and they return to
the original values. Try a different count: type `5` and Generate gives 5
values, the first 5 of the 25 (each value depends only on seed + counter).

## Headless test (no emulator needed)

```bash
npx -y tsx test-shuffle.mts [seed] [count]
```

This compiles the snap, runs it in a SnapVM whose syscall handler
implements `CRYPTO_SHA256` for real, and checks:

- the count of values is N (default 25),
- all values are in [0, 1),
- the entropy path is SHA256,
- the same seed + N run twice gives byte-identical values,
- a different seed gives different values,
- N=5 gives 5 values, all in [0, 1),
- count "0" falls back to the default N=25.

To exercise the fallback path (what the emulator does), run:

```bash
NO_SHA256=1 npx -y tsx test-shuffle.mts [seed] [count]
```

That makes the handler return null for `CRYPTO_SHA256`, emulating the
emulator. All checks should still pass, with the path reported as the
pure-SnapScript fallback.

## Emulator test (headless Chrome)

The headless-Chrome emulator test (`test-emulator.mjs`) is sandbox-only:
it hardcodes the sandbox Chrome and puppeteer paths. It is not included
in this repo copy. Use the manual emulator steps above instead.

## Verified locally

Fixed seed `score-square-bha-cry-2026-12-02`, N=25:

- **SHA256 path** (headless, `test-shuffle.mts`):
  `0.6901486366987228, 0.2834594128653407, 0.14940676954574883, 0.056195785058662295, 0.6777568848337978, 0.7154616881161928, 0.2017020487692207, 0.2695949808694422, 0.05977069679647684, 0.6048191348090768, 0.09026497416198254, 0.6743724707048386, 0.6329649903345853, 0.2533538418356329, 0.7050021886825562, 0.9984938737470657, 0.8121975206304342, 0.7148799719288945, 0.4739879658445716, 0.5548083775211126, 0.5960445664823055, 0.8491370682604611, 0.7645772893447429, 0.9799548434093595, 0.5655543790198863`
- **Fallback path** (headless `NO_SHA256=1`, and the emulator):
  `0.17266513034701347, 0.05641336552798748, 0.9212732333689928, 0.015856731683015823, 0.6057330518960953, 0.05645892210304737, 0.7129332032054663, 0.702129952609539, 0.12546705082058907, 0.8422512020915747, 0.026841292157769203, 0.13528182730078697, 0.14607053250074387, 0.8409845624119043, 0.21934339217841625, 0.26852676272392273, 0.06988319382071495, 0.14099380187690258, 0.14462627656757832, 0.8916956819593906, 0.26040348410606384, 0.6615539658814669, 0.015435373410582542, 0.7473248913884163, 0.8766391910612583`

Both paths: 25 values, all in [0, 1), same seed + N twice gives
byte-identical values, different seed (`...-12-03`) gives different
values. The emulator's fallback values are byte-identical to the headless
fallback values for the same seed, which cross-validates the two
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
- `u = u32 / 2^32` has no modulo bias: it is a division, not a remainder,
  and every u32 maps to a distinct value in [0, 1). The values are printed
  with `to_str`, which uses ECMAScript `Number::toString` (shortest
  round-tripping decimal), so the printed values round-trip exactly.
- The fallback hash went through two fixes, both found by the headless
  test. First, a seed-first rolling hash made consecutive counters return
  nearly identical values (a difference in the last character is never
  amplified). Then a counter-first message plus a multiplicative finalizer
  fixed the counters but left the values in an arithmetic progression, and
  two seeds differing only in the last character gave values differing only
  in the 9th decimal. The final form — a counter-dependent odd multiplier
  plus a multiplicative finalizer — spreads both counters and seeds.

## Files

- `randomness.snap` — the SnapScript source (uniform [0, 1) values, both
  entropy paths, UI).
- `server.mts` — snap server, port 4446 (compute-hello pattern).
- `test-shuffle.mts` — headless VM test (SHA256 path, and fallback with
  `NO_SHA256=1`).
- `emulator-before.png`, `emulator-after.png` — screenshots from the
  verified emulator run (phone width, 390px), default seed, N=25, fallback
  path. (Binary files; the GitHub push tool cannot push them, so they live
  in the local copy only.)
