# Snap Compute prep — for later, do not implement yet

**Status:** Notes only. The app stays as is until the Snap Compute FIPs land.
These adjustments are recorded here so they are not forgotten. Do not build
them now.

**Context:** Dec 2, 2026. Read FIP discussion #21 (Snap Compute, FIP-21) in
full, plus the snap-compute code in farcasterorg/snap (branch
fip-21-snap-compute). Findings below are from that reading, not from the
Farcaster (non-Hypersnap) snap spec.

## What we learned about Snap Compute

- Bytecode travels inline in the snap response. There is no registration step
  in the execution lifecycles. Storing bytecode on the node (SNAP_REGISTER in
  the hyper trie, or IPFS/Arweave) is Open Question 1, undecided.
- Bytecode is content-addressed by SHA-256 of the full byte sequence, max
  256 KiB. A continuous session pins `bytecode_hash` for its lifetime and
  rejects a mid-chain change. Author-update semantics are Open Question 2.
- State is keyed by `snap_cast_hash` in the hyper trie. User state is
  RootPrefix 56, key `[56][snap_cast_hash:20][fid:8][key_hash:8]`, max 100
  keys / 4 KiB per value / 256 KiB per user per instance. Shared state is
  RootPrefix 55, key `[55][snap_cast_hash:20][key_hash:8][fid:8]`, CRDT
  last-write-wins per (snap_cast_hash, key, fid, timestamp), max 50 keys /
  1 KiB per value / 1 MiB per instance / 100 writes per user per day /
  32 writes per checkpoint. Sessions are RootPrefix 57.
- State changes require the declared capability, a user-signed
  SnapCapabilityApproval, a unique nonce, and exact node re-execution.
  Snaps using `http.get`/`http.post` cannot produce state writes or message
  emissions.
- `snap.call(url, fn, args)` references the callee by URL only. There is no
  hash, cast hash, or version argument. The callee is fetched and executed
  fresh at call time, so a callee code update is invisible to the system.
  Version pinning is Open Question 7, undecided. CryptoExplor proposed
  pinning the callee bytecode hash at call time. A cast hash would pin the
  version and the instance, which is what a leaderboard needs.
- Max gas is 2,000,000 per execution. Syscall prices: SELF_FID 100,
  STATE_GET 100, STATE_SET 200, SHARED_GET 500, SHARED_SET 1000,
  SHARED_GET_ALL 2000, CRYPTO_SHA256 500, CRYPTO_KECCAK256 500,
  CRYPTO_VERIFY_ED25519 2000, SESSION_SEED 500, SNAP_CALL 5000,
  SNAP_EXISTS 500, HTTP_GET 10000, HTTP_POST 10000, UI_RENDER 1000,
  EMIT_CAST 2000. Measured: randomness V1 shuffle 47,090 gas, V2 uniform
  values 36,602 gas.
- No registration cost and no storage rent on Hypersnap. (Farcaster
  Snapchain's $0.20/unit/year rent does not apply here.)
- The emulator is a partial mock. It runs the SnapVM locally but does not
  simulate `snap.call` (returns null in all handlers), does not implement
  CRYPTO_SHA256 (returns null), and its shared state is in-memory only, in
  the interaction path only, keyed by URL. Do not rely on it to test
  cross-snap calls or shared state.

## Adjustments to make when the FIPs land

These are the gaps between the current app implementation
(SnapCompute.swift, subset SnapScript interpreter) and the FIP. In priority
order.

### 1. Key state by cast hash, not URL

`SnapStateStore` keys shared and user state by the snap's URL. The FIP keys
state by `snap_cast_hash`. The same snap URL in two different casts should
have separate state. Two Score Square boards from the same snap URL are two
different games, and today they would share state in the app. Pass the cast
hash as the snap ID where the app has it.

### 2. Add `crypto_sha256`

The app has no SHA256 syscall. Any snap that uses it, including our
randomness snap's primary path, falls back or fails. CryptoKit has SHA256
built in. Add it, and `crypto_keccak256` and `crypto_verify_ed25519` for
completeness.

### 3. Add the missing state syscalls, especially `shared_get`

The app has `shared_get_all`, `shared_count`, and `shared_get_by_fid`, but
no plain `shared_get`, the FIP's `shared.get`, the caller's own value for a
key. A snap calling `@shared_get("key")` throws "unknown syscall" today.
Add it (it is the caller's own entry), plus `shared_del`, `shared_keys`,
`state_del`, and `state_keys`.

### 4. Add `snap_call` and `snap_exists`

Any snap using `@snap_call` throws "unknown syscall" today. For the
leaderboard use case, a game calling the leaderboard, the app needs this.
Implementing it means fetching the callee's snap JSON from its URL, running
it in a fresh VM context, and returning the result. The app already fetches
snap JSON, so the pieces are there. Note the caveat: the URL-only reference
is weak and version pinning is Open Question 7. Implement the call as
specified, but do not treat it as a guarantee the callee has not changed.

### 5. Enforce capabilities

The FIP requires a snap to declare `user_state` or `shared_state` before it
can write state, and the user signs an approval for those capabilities. The
app does not check capabilities at all. Add a check: if a snap calls
`shared_set` without declaring `shared_state`, reject it.

### 6. Gas metering with the FIP's prices

The app has a gas limit (default 1,000,000) but does not meter per syscall
with the FIP's prices. Add the FIP's syscall gas table and the 2,000,000
cap, so a runaway snap cannot hang the app.

## What to defer

A full SnapVM that executes bytecode instead of interpreting SnapScript
source. That is the big lift, and it is the only way to run real Snap
Compute snaps as the FIP defines them. Worth doing eventually, not a
preparation step. The six items above align the app with the FIP's state
model, syscalls, and constraints without rewriting the execution engine.

## Related work

- `snaps/randomness-snap/` — randomness snap, V2 returns N uniform values
  in [0, 1). Needs `crypto_sha256` (item 2) to run its primary path in the
  app.
- `snaps/score-square-farcaster/` — Farcaster Snap server, local only.
- `docs/snap-json-format.md` — Snap JSON v1, the app's snap format.
- FIP discussion #21: https://github.com/orgs/farcasterorg/discussions/21
- A comment on `snap.call` URL-only referencing is drafted (Dec 2, 2026),
  not yet posted. It proposes pinning by bytecode hash or cast hash.
