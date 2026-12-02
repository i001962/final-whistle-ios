// Tap test for the Score Square Farcaster snap in the emulator.
// Loads the snap, taps the top-left cell (row 0, col 0), and confirms the
// board updates. Screenshots before and after.
// Usage: node test-tap.mjs [snapUrl] [fid]
import puppeteer from "/home/hatch/workspace/declarelang/node_modules/puppeteer-core/lib/esm/puppeteer/puppeteer-core.js";

const CHROME = process.env.PUPPETEER_EXECUTABLE_PATH ??
  "/home/hatch/workspace/declarelang/chrome/linux-158.0.8127.91/chrome-linux64/chrome";
const EMULATOR = "http://localhost:3000/emulator";
const SNAP_URL = process.argv[2] ?? "http://localhost:3011/";
const FID = process.argv[3] ?? "999";
const DIR = "/home/hatch/workspace/final-whistle-snaps/score-square-farcaster";

const browser = await puppeteer.launch({
  executablePath: CHROME, headless: true, args: ["--no-sandbox", "--disable-gpu"],
});
const page = await browser.newPage();
await page.setViewport({ width: 390, height: 844, isMobile: true, hasTouch: true });
await page.goto(EMULATOR, { waitUntil: "networkidle0", timeout: 60000 });
await page.type("#snap-url", SNAP_URL);
await page.type("#snap-fid", FID);
await page.evaluate(() => {
  [...document.querySelectorAll("button")].find((b) => b.textContent.trim() === "Load")?.click();
});
await page.waitForFunction(() => document.body.innerText.includes("Score Square"), { timeout: 30000 });
await new Promise((r) => setTimeout(r, 1200));
await page.screenshot({ path: `${DIR}/emulator-board.png` });
console.log("before: ", await page.evaluate(() => {
  const m = document.body.innerText.match(/\d+ \/ 25 claimed/);
  return m ? m[0] : "counts not found";
}));

// Click the top-left cell (row 0, col 0): the first child of the grid div.
await page.evaluate(() => {
  const grids = [...document.querySelectorAll("div")].filter((el) => {
    const s = getComputedStyle(el);
    return s.display === "grid" && el.children.length >= 20;
  });
  if (grids.length === 0) throw new Error("grid not found");
  const first = grids[0].children[0];
  first.dispatchEvent(new MouseEvent("click", { bubbles: true, cancelable: true }));
});
// Wait for the board to show the new claim.
await page.waitForFunction(() => document.body.innerText.includes("3 / 25 claimed"), { timeout: 30000 });
await new Promise((r) => setTimeout(r, 1200));
console.log("after: ", await page.evaluate(() => {
  const m = document.body.innerText.match(/\d+ \/ 25 claimed/);
  return m ? m[0] : "counts not found";
}));
await page.screenshot({ path: `${DIR}/emulator-board-after-tap.png` });
console.log("screenshots: emulator-board.png, emulator-board-after-tap.png");
await browser.close();
