// Headless test for the randomness snap (SnapScript -> SnapVM).
//
// Run:  node <tsx> test-shuffle.mts [seed]
//   tsx is at ~/workspace/snap/node_modules/.pnpm/tsx@4.21.0/node_modules/tsx/dist/cli.mjs
//   (plain node cannot resolve the snap-compute package's extensionless imports).
//
// What it does:
//   1. Compiles randomness.snap to bytecode.
//   2. Runs main("get") then main("post", {seed}) in a SnapVM whose
//      syscallHandler implements CRYPTO_SHA256 for real (the Farcaster
//      emulator's handler returns null for it, so the emulator exercises
//      the pure-SnapScript fallback path instead).
//   3. Extracts the permutation from the rendered UI and checks it is a
//      valid shuffle of 0..24.
//   4. Runs the same seed a second time (fresh VM, fresh state) and checks
//      the permutation is byte-identical (determinism).
//   5. Runs a different seed and checks the permutation differs.
//
// Exit 0 when all checks pass, 1 otherwise.
import { readFileSync } from "node:fs";
import {
  compile,
  SnapVM,
  loadComputeModule,
  SYSCALL,
  sha256,
} from "../../../snap/pkgs/snap-compute/src/index.ts";

const FIXED_SEED = process.argv[2] ?? "score-square-bha-cry-2026-12-02";
const OTHER_SEED = "score-square-bha-cry-2026-12-03";

const src = readFileSync("./randomness.snap", "utf8");
const bytecode = compile(src);
console.log("compiled randomness.snap ->", bytecode.length, "bytes of bytecode");
const bytecodeBase64 = Buffer.from(bytecode).toString("base64url");

const compute = {
  bytecode: bytecodeBase64,
  entrypoint: "main",
  gas_limit: 500000,
  capabilities: ["user_state"],
};

// Set NO_SHA256=1 to make the handler return null for CRYPTO_SHA256,
// emulating the Farcaster emulator (whose syscall handler does not
// implement it). The snap then takes the pure-SnapScript fallback path.
const NO_SHA256 = process.env.NO_SHA256 === "1";

function makeVM() {
  const store: Record<string, unknown> = {};
  const { module: mod } = loadComputeModule(compute);
  return new SnapVM(mod, {
    gasLimit: compute.gas_limit,
    syscallHandler: (index: number, args: any[]) => {
      if (index === SYSCALL.SELF_FID) return { type: "i64", value: BigInt(4163) };
      if (index === SYSCALL.STATE_GET) return (store[args[0]?.value] as any) ?? { type: "null" };
      if (index === SYSCALL.STATE_SET) {
        store[args[0]?.value] = args[1];
        return { type: "null" };
      }
      if (index === SYSCALL.UI_RENDER) return { type: "null" };
      if (index === SYSCALL.FARCASTER_TIMESTAMP)
        return { type: "i64", value: BigInt(Math.floor(Date.now() / 1000) - 1609459200) };
      if (index === SYSCALL.CRYPTO_SHA256) {
        if (NO_SHA256) return { type: "null" };
        const a = args[0];
        let bytes: Uint8Array;
        if (a?.type === "bytes") bytes = a.value;
        else if (a?.type === "string") bytes = new TextEncoder().encode(a.value);
        else bytes = new TextEncoder().encode(String(a?.value ?? ""));
        return { type: "bytes", value: sha256(bytes) };
      }
      return { type: "null" };
    },
  });
}

async function runShuffle(seed: string): Promise<{ perm: number[]; path: string; ui: any }> {
  const vm = makeVM();
  const get = await vm.execute("main", [
    { type: "string", value: "get" },
    { type: "map", value: new Map() },
    { type: "i64", value: BigInt(0) },
  ]);
  if (!get.success) throw new Error("get failed: " + (get.error ?? "unknown"));

  const post = await vm.execute("main", [
    { type: "string", value: "post" },
    {
      type: "map",
      value: new Map([["seed", { type: "string", value: seed }]]),
    },
    { type: "i64", value: BigInt(0) },
  ]);
  if (!post.success) throw new Error("post failed: " + (post.error ?? "unknown"));
  if (!post.renderedUi) throw new Error("post produced no UI");

  const ui = post.renderedUi as any;
  const permText = ui?.elements?.perm_text?.props?.content as string | undefined;
  const pathText = ui?.elements?.path_text?.props?.content as string | undefined;
  if (typeof permText !== "string" || permText.length === 0)
    throw new Error("no permutation in rendered UI: " + JSON.stringify(ui).slice(0, 300));
  const perm = permText.split(",").map((s) => Number(s.trim()));
  return { perm, path: pathText ?? "", ui };
}

function isValidPermutation(perm: number[]): boolean {
  if (perm.length !== 25) return false;
  const sorted = [...perm].sort((a, b) => a - b);
  for (let i = 0; i < 25; i++) if (sorted[i] !== i) return false;
  return true;
}

let failures = 0;
function check(name: string, ok: boolean, detail = "") {
  console.log((ok ? "PASS" : "FAIL") + "  " + name + (detail ? "  — " + detail : ""));
  if (!ok) failures++;
}

// 1. Fixed seed, SHA256 path (this handler implements CRYPTO_SHA256).
const run1 = await runShuffle(FIXED_SEED);
console.log("\nseed:", FIXED_SEED);
console.log("path:", run1.path);
console.log("permutation:", run1.perm.join(", "));
check("permutation is a valid shuffle of 0..24", isValidPermutation(run1.perm));
check(
  NO_SHA256 ? "entropy path is the pure-SnapScript fallback" : "entropy path is SHA256",
  NO_SHA256 ? run1.path.includes("fallback") : run1.path.includes("SHA256"),
);

// 2. Same seed again, fresh VM -> byte-identical (determinism).
const run2 = await runShuffle(FIXED_SEED);
check(
  "same seed -> byte-identical permutation",
  run1.perm.join(",") === run2.perm.join(","),
  run2.perm.join(", "),
);

// 3. Different seed -> different permutation.
const run3 = await runShuffle(OTHER_SEED);
console.log("\nother seed:", OTHER_SEED);
console.log("permutation:", run3.perm.join(", "));
check("different seed -> different permutation", run1.perm.join(",") !== run3.perm.join(","));
check("other-seed permutation is valid", isValidPermutation(run3.perm));

console.log(failures === 0 ? "\nALL CHECKS PASSED" : `\n${failures} CHECK(S) FAILED`);
process.exit(failures === 0 ? 0 : 1);
