// Headless check of out/index.html: loads without console errors, rating, best,
// persistence, reveal summary and JSON export all work.
//   node test_page.js out/ [screenshot.png]
// Needs the "playwright" npm package and its Chromium.
const path = require("path");
const fs = require("fs");
const { chromium } = require("playwright");

(async () => {
  const outDir = path.resolve(process.argv[2] || "out");
  const shot = process.argv[3];
  const url = "file://" + path.join(outDir, "index.html");
  const browser = await chromium.launch({ args: ["--autoplay-policy=no-user-gesture-required"] });
  const context = await browser.newContext({ acceptDownloads: true });
  const page = await context.newPage();
  const errors = [];
  page.on("console", m => { if (m.type() === "error") errors.push(m.text()); });
  page.on("pageerror", e => errors.push(String(e)));
  page.on("dialog", d => d.accept());
  const fail = msg => { console.error("FAIL: " + msg); process.exitCode = 1; };

  await page.goto(url);
  const clips = await page.locator("section.clip").count();
  if (clips < 1) fail("no clips rendered");
  const first = page.locator("section.clip").first();
  const versions = await first.locator("tr").count();
  if (versions < 2) fail("expected at least 2 versions in the first clip");

  await page.waitForTimeout(500);  // let audio metadata load (or fail)
  const errText = await first.locator(".err").allTextContents();
  if (errText.some(t => t.trim())) console.warn("note: audio not playable here: " + errText.join(" "));

  // play, switch version, rate everything in clip 1, pick best
  await first.locator("button.play").click();
  await first.locator("button.vbtn").nth(1).click();
  const current = await first.locator("tr.current button.vbtn").textContent();
  if (current !== "B") fail("switching to B did not make it current (got " + current + ")");
  for (let i = 0; i < versions; i++) {
    await first.locator("tr").nth(i).locator(`.stars button[data-n="${(i % 5) + 1}"]`).click();
  }
  await first.locator("tr").nth(0).locator("input[type=radio]").check();
  await first.locator("textarea").fill("test note");
  const progress = await page.locator("#progress").textContent();
  if (!progress.startsWith(versions + " of")) fail("progress shows '" + progress + "'");

  // persists across reload
  await page.reload();
  const on = await page.locator("section.clip").first().locator(".stars button.on").count();
  if (on !== versions) fail(`ratings did not persist (${on} of ${versions})`);
  if ((await page.locator("section.clip").first().locator("textarea").inputValue()) !== "test note") fail("note did not persist");

  // reveal
  await page.click("#reveal");
  if (!(await page.locator("#summary").isVisible())) fail("summary not visible after reveal");
  const rows = await page.locator("#summary tr").count();
  if (rows < 2) fail("summary has no engine rows");
  const engineShown = await page.locator("section.clip").first().locator(".engine").first().isVisible();
  if (!engineShown) fail("engine names not shown after reveal");

  // export
  const [download] = await Promise.all([page.waitForEvent("download"), page.click("#export")]);
  const file = await download.path();
  const data = JSON.parse(fs.readFileSync(file, "utf8"));
  const c0 = data.clips[0];
  if (!c0 || c0.versions.length !== versions) fail("export: wrong version count");
  if (c0.versions.some(v => v.rating == null)) fail("export: missing ratings");
  if (!c0.best_engine) fail("export: best_engine missing");
  if (!Array.isArray(data.summary) || !data.summary.length) fail("export: summary missing");
  if (c0.note !== "test note") fail("export: note missing");

  if (shot) {
    await page.setViewportSize({ width: 1000, height: 1100 });
    await page.screenshot({ path: shot, fullPage: false });
  }
  if (errors.length) fail("console errors: " + errors.join(" | "));
  await browser.close();
  if (!process.exitCode) console.log(`page OK: ${clips} clips, ${versions} versions in clip 1, export ${data.summary.length} engines`);
})().catch(e => { console.error("FAIL: " + e); process.exit(1); });
