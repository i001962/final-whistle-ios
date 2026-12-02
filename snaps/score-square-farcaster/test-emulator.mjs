// Drive the Farcaster snap emulator (http://localhost:3000/emulator) for the
// Score Square snap server (http://localhost:3011/). Loads the snap, dumps
// the rendered grid's DOM so a cell can be targeted, and screenshots.
// Usage: node test-emulator.mjs [snapUrl] [fid]
import puppeteer from "/home/hatch/workspace/declarelang/node_modules/puppeteer-core/lib/esm/puppeteer/puppeteer-core.js";

const CHROME = process.env.PUPPETEER_EXECUTABLE_PATH ??
  "/home/hatch/workspace/declarelang/chrome/linux-158.0.8127.91/chrome-linux64/chrome";
const EMULATOR = "http://localhost:3000/emulator";
const SNAP_URL = process.argv[2] ?? "http://localhost:3011/";
const FID = process.argv[3] ?? "999";
const OUT = process.argv[4] ?? "/home/hatch/workspace/final-whistle-snaps/score-square-farcaster/emulator-board.png";

const browser = await puppeteer.launch({
  executablePath: CHROME,
  headless: true,
  args: ["--no-sandbox", "--disable-gpu"],
});
const page = await browser.newPage();
await page.setViewport({ width: 390, height: 844, isMobile: true, hasTouch: true });
await page.goto(EMULATOR, { waitUntil: "networkidle0", timeout: 60000 });

await page.type("#snap-url", SNAP_URL);
await page.type("#snap-fid", FID);
// Click the Load button (the button whose text is "Load").
await page.evaluate(() => {
  const btns = [...document.querySelectorAll("button")];
  const load = btns.find((b) => b.textContent.trim() === "Load");
  if (!load) throw new Error("Load button not found");
  load.click();
});

// Wait for the snap title to render.
await page.waitForFunction(
  () => document.body.innerText.includes("Score Square"),
  { timeout: 30000 },
);
await new Promise((r) => setTimeout(r, 1500));

const info = await page.evaluate(() => {
  const text = document.body.innerText;
  // Find the grid: look for buttons inside the snap preview.
  const btns = [...document.querySelectorAll("button")].map((b, i) => ({
    i,
    text: b.textContent.trim(),
    disabled: b.disabled,
    aria: b.getAttribute("aria-label"),
  }));
  return { text: text.slice(0, 1200), buttons: btns };
});
console.log("--- page text (first 1200 chars) ---");
console.log(info.text);
console.log("--- buttons ---");
console.log(JSON.stringify(info.buttons, null, 1));

await page.screenshot({ path: OUT });
console.log("screenshot:", OUT);
await browser.close();
