// Headless test for the randomness snap (SnapScript -> SnapVM).
//
// Run:  npx -y tsx test-shuffle.mts [seed] [count]
//   (plain node cannot resolve the snap-compute package's extensionless imports).
//
// What it does:
//   1. Compiles randomness.snap to bytecode.
//   2. Runs main("get") then main("post", {seed, count}) in a SnapVM whose
//      syscallHandler implements CRYPTO_SHA256 for real (the Farcaster
//      emulator's handler returns null for it, so the emulator exercises
//      the pure-SnapScript fallback path instead).
//   3. Extracts the N uniform values from the rendered UI and checks they
//      are all in [0, 1) and that the count is N.
//   4. Runs the same seed + N a second time (fresh VM, fresh state) and
//      checks the values are byte-identical (determinism).
//   5. Runs a different seed and checks the values differ.
//   6. Runs N=5 and checks 5 values, all in [0, 1).
//   7. Runs count "0" and checks it falls back to the default N=25.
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
const FIXED_N = process.argv[3] ? Number(process.argv[3]) : 25;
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

async function runGenerate(
  seed: string,
  count: string,
): Promise<{ values: number[]; raw: string; path: string; ui: any }> {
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
      value: new Map([
        ["seed", { type: "string", value: seed }],
        ["count", { type: "string", value: count }],
      ]),
    },
    { type: "i64", value: BigInt(0) },
  ]);
  if (!post.success) throw new Error("post failed: " + (post.error ?? "unknown"));
  if (!post.renderedUi) throw new Error("post produced no UI");

  const ui = post.renderedUi as any;
  const valuesText = ui?.elements?.values_text?.props?.content as string | undefined;
  const pathText = ui?.elements?.path_text?.props?.content as string | undefined;
  if (typeof valuesText !== "string" || valuesText.length === 0)
    throw new Error("no values in rendered UI: " + JSON.stringify(ui).slice(0, 300));
  const values = valuesText.split(",").map((s) => Number(s.trim()));
  return { values, raw: valuesText, path: pathText ?? "", ui };
}

function allInUnitInterval(values: number[]): boolean {
  return values.every((v) => Number.isFinite(v) && v >= 0 && v < 1);
}

let failures = 0;
function check(name: string, ok: boolean, detail = "") {
  console.log((ok ? "PASS" : "FAIL") + "  " + name + (detail ? "  — " + detail : ""));
  if (!ok) failures++;
}

// 1. Fixed seed, N values, SHA256 path (this handler implements CRYPTO_SHA256).
const run1 = await runGenerate(FIXED_SEED, String(FIXED_N));
console.log("\nseed:", FIXED_SEED, " N:", FIXED_N);
console.log("path:", run1.path);
console.log("values:", run1.values.join(", "));
check(`count is ${FIXED_N}`, run1.values.length === FIXED_N, `${run1.values.length} values`);
check("all values in [0, 1)", allInUnitInterval(run1.values));
check(
  NO_SHA256 ? "entropy path is the pure-SnapScript fallback" : "entropy path is SHA256",
  NO_SHA256 ? run1.path.includes("fallback") : run1.path.includes("SHA256"),
);

// 2. Same seed + N again, fresh VM -> byte-identical (determinism).
const run2 = await runGenerate(FIXED_SEED, String(FIXED_N));
check("same seed + N -> byte-identical values", run1.raw === run2.raw, run2.raw.slice(0, 80));

// 3. Different seed -> different values.
const run3 = await runGenerate(OTHER_SEED, String(FIXED_N));
console.log("\nother seed:", OTHER_SEED);
console.log("values:", run3.values.join(", "));
check("different seed -> different values", run1.raw !== run3.raw);
check("other-seed values all in [0, 1)", allInUnitInterval(run3.values));

// 4. N=5 -> 5 values, all in [0, 1).
const run5 = await runGenerate(FIXED_SEED, "5");
check("N=5 -> 5 values", run5.values.length === 5, run5.values.join(", "));
check("N=5 values all in [0, 1)", allInUnitInterval(run5.values));

// 5. Count "0" -> falls back to the default N=25.
const run0 = await runGenerate(FIXED_SEED, "0");
check('count "0" -> default N=25', run0.values.length === 25, `${run0.values.length} values`);
check('count "0" values all in [0, 1)', allInUnitInterval(run0.values));

console.log(failures === 0 ? "\nALL CHECKS PASSED" : `\n${failures} CHECK(S) FAILED`);
process.exit(failures === 0 ? 0 : 1);
