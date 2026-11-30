// End-to-end check of the encrypted family feed in real browsers.
//
//   cd web && npm run e2e
//
// Starts the in-memory fake of the Supabase endpoints (e2e/fake-supabase.mjs),
// runs `next dev` against it, and drives two Chromium contexts (two family
// members, Avi and Bina) with Playwright:
//
//   1. Avi signs in, creates the family, sets up encryption (recovery code
//      screen), and his browser founds the family's MLS group. He posts once.
//   2. Bina signs in, joins with an invite code, sets up encryption and
//      waits until Avi's browser adds hers (she cannot read Avi's earlier
//      post: new members see the feed from the day they join).
//   3. Avi posts text and a photo; Bina's browser decrypts both. Bina replies
//      and Avi reads it.
//   4. A second browser of Avi's is approved from the first one (pasted link
//      request, matching 6-digit codes on both screens) and reads new posts.
//   5. Joint event: Avi creates one and shares a link code; Chaim, in
//      another family and another browser, links his family with the code,
//      joins, is added to the event's encrypted feed group by Avi's browser,
//      and reads Avi's post and photo; both see the schedule with Hebrew
//      dates; the event is shown with both families' names; Chaim, an admin
//      of a linked family, removes one of Avi's event posts. Bina (Avi's
//      family, not joined) sees the event but no feed.
//   6. Good-terms tracker: off until Avi (admin) turns it on; his "whole
//      family" entry is read by Bina; the circle option shows its warning.
//   7. The fake server's stored messages, entries and files never contain
//      the plaintext; the old posts table and family-media bucket stay unused.
//
// Requirements: Playwright with Chromium (require('playwright') must work).
// Environment: E2E_PORT (default 3210), E2E_HEADED=1 to watch.

import { spawn } from "node:child_process";
import { createRequire } from "node:module";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { deflateSync } from "node:zlib";
import { byteaToBuffer, startFakeSupabase } from "./fake-supabase.mjs";

const require = createRequire(import.meta.url);
const { chromium } = require("playwright");

const web = join(dirname(fileURLToPath(import.meta.url)), "..");
const PORT = Number(process.env.E2E_PORT ?? 3210);
const APP = `http://localhost:${PORT}`;
const OTP = "123456";
const LONG = 90_000;

function log(msg) {
  console.log(`[e2e] ${msg}`);
}

function assert(cond, msg) {
  if (!cond) throw new Error(`assertion failed: ${msg}`);
}

/** A small valid PNG (solid color with a stripe), so the browser can decode and re-encode it. */
function png(width, height) {
  const crcTable = Array.from({ length: 256 }, (_, n) => {
    let c = n;
    for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
    return c >>> 0;
  });
  const crc = (buf) => {
    let c = 0xffffffff;
    for (const b of buf) c = crcTable[(c ^ b) & 0xff] ^ (c >>> 8);
    return (c ^ 0xffffffff) >>> 0;
  };
  const chunk = (type, data) => {
    const len = Buffer.alloc(4);
    len.writeUInt32BE(data.length);
    const td = Buffer.concat([Buffer.from(type), data]);
    const c = Buffer.alloc(4);
    c.writeUInt32BE(crc(td));
    return Buffer.concat([len, td, c]);
  };
  const ihdr = Buffer.alloc(13);
  ihdr.writeUInt32BE(width, 0);
  ihdr.writeUInt32BE(height, 4);
  ihdr[8] = 8; // bit depth
  ihdr[9] = 2; // RGB
  const rows = [];
  for (let y = 0; y < height; y++) {
    const row = Buffer.alloc(1 + width * 3);
    for (let x = 0; x < width; x++) {
      const stripe = Math.abs(x - y) < 20;
      row[1 + x * 3] = stripe ? 250 : 47;
      row[2 + x * 3] = stripe ? 240 : 93;
      row[3 + x * 3] = stripe ? 200 : 80;
    }
    rows.push(row);
  }
  return Buffer.concat([
    Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]),
    chunk("IHDR", ihdr),
    chunk("IDAT", deflateSync(Buffer.concat(rows))),
    chunk("IEND", Buffer.alloc(0)),
  ]);
}

async function waitForServer(url, timeoutMs) {
  const start = Date.now();
  while (Date.now() - start < timeoutMs) {
    try {
      const r = await fetch(url);
      if (r.status < 500) return;
    } catch {
      /* not up yet */
    }
    await new Promise((r) => setTimeout(r, 500));
  }
  throw new Error(`${url} did not start`);
}

async function signIn(page, email) {
  await page.goto(`${APP}/login`);
  await page.fill('input[type="email"]', email);
  await page.getByRole("button", { name: "Send me a code" }).click();
  await page.fill('input[autocomplete="one-time-code"]', OTP);
  await page.getByRole("button", { name: "Sign in" }).click();
}

async function setUpFirstDevice(page) {
  await page.waitForURL(/\/setup$/, { timeout: LONG });
  await page.getByRole("button", { name: "Create my keys" }).click();
  const words = page.locator('[data-testid="recovery-code"] li');
  await words.first().waitFor({ timeout: LONG });
  assert((await words.count()) === 24, "recovery code has 24 words");
  const continueButton = page.getByRole("button", { name: "Continue" });
  assert(await continueButton.isDisabled(), "Continue is disabled until the code is confirmed");
  await page.getByLabel("I wrote it down").check();
  await continueButton.click();
  await page.waitForURL(/\/feed$/, { timeout: LONG });
}

async function post(page, text, photo) {
  const box = page.getByLabel("Write a post");
  await box.waitFor({ timeout: LONG });
  await box.fill(text);
  if (photo) {
    await page.locator('input[type="file"]').setInputFiles({ name: "photo.png", mimeType: "image/png", buffer: photo });
  }
  await page.getByRole("button", { name: "Post", exact: true }).click();
  await page.locator('[data-testid="post-body"]', { hasText: text }).waitFor({ timeout: LONG });
}

async function main() {
  try {
    await fetch(APP);
    throw new Error(`port ${PORT} is already in use; stop that server or set E2E_PORT`);
  } catch (e) {
    if (String(e.message).startsWith("port ")) throw e;
  }
  const fake = await startFakeSupabase({ otp: OTP });
  log(`fake Supabase at ${fake.url}`);

  const dev = spawn("npx", ["next", "dev", "-p", String(PORT)], {
    cwd: web,
    env: {
      ...process.env,
      NEXT_PUBLIC_SUPABASE_URL: fake.url,
      NEXT_PUBLIC_SUPABASE_ANON_KEY: "fake-anon-key",
      NEXT_PUBLIC_BREUER_FAST_SYNC: "1",
      NEXT_TELEMETRY_DISABLED: "1",
    },
    stdio: ["ignore", "pipe", "pipe"],
    detached: true, // own process group, so the whole dev server stops at the end
  });
  const stopDev = () => {
    try {
      process.kill(-dev.pid, "SIGTERM");
    } catch {
      /* already gone */
    }
  };
  process.on("exit", stopDev);
  let devOutput = "";
  dev.stdout.on("data", (d) => (devOutput += d));
  dev.stderr.on("data", (d) => (devOutput += d));

  const browser = await chromium.launch({ headless: process.env.E2E_HEADED !== "1" });
  const pageErrors = [];
  const newPage = async (name) => {
    const ctx = await browser.newContext({ locale: "en-US" });
    const page = await ctx.newPage();
    page.setDefaultTimeout(LONG);
    page.on("pageerror", (e) => pageErrors.push(`${name}: ${e.message}`));
    return page;
  };

  try {
    await waitForServer(`${APP}/login`, 120_000);
    log("next dev is up");

    // 1. Avi: sign in, create the family, set up encryption, found the group.
    const avi = await newPage("avi");
    await signIn(avi, "avi@example.com");
    await avi.waitForURL(/\/onboarding$/, { timeout: LONG });
    await avi.getByLabel("Your name").fill("Avi");
    await avi.getByLabel("Family name").fill("Test Family");
    await avi.getByRole("button", { name: "Create family" }).click();
    await setUpFirstDevice(avi);
    await avi.locator('[data-testid="header-lock"]').waitFor();
    const early = "Before Bina joined 31aa";
    await post(avi, early);
    log("Avi set up encryption, founded the family group and posted");
    const group = fake.db.mls_groups.find((g) => g.kind === "family");
    assert(group && group.epoch === 1, "the family group was founded (epoch 1)");

    // Invite code for Bina.
    await avi.goto(`${APP}/family`);
    await avi.getByRole("button", { name: "Create code" }).click();
    const code = (await avi.locator("p.font-mono").first().textContent()).trim();
    assert(/^[A-Z0-9]{8}$/.test(code), "invite code shown");

    // 2. Bina: join, set up encryption, wait to be added by Avi's browser.
    const bina = await newPage("bina");
    await signIn(bina, "bina@example.com");
    await bina.waitForURL(/\/onboarding$/, { timeout: LONG });
    await bina.getByLabel("Your name").fill("Bina");
    await bina.getByLabel("Invite code").fill(code);
    await bina.getByRole("button", { name: "Join family" }).click();
    await setUpFirstDevice(bina);
    log("Bina set up encryption; waiting for Avi's browser to add hers");
    // Avi's open page reconciles membership and adds Bina's browser.
    await bina.getByLabel("Write a post").waitFor({ timeout: LONG });
    log("Bina's browser joined the family group from Avi's welcome");
    await bina.getByText("No posts yet").waitFor();
    assert((await bina.locator('[data-testid="post-body"]', { hasText: early }).count()) === 0, "posts from before Bina joined stay unreadable to her");

    // 3. Avi posts text and a photo; Bina reads both; Bina replies; Avi reads it.
    await avi.goto(`${APP}/feed`);
    const secret = "Secret hello from Avi 9b2e";
    await post(avi, secret, png(640, 480));
    await avi.locator('[data-testid="post-photo"]').first().waitFor();
    log("Avi posted an encrypted post with a photo");

    await bina.locator('[data-testid="post-body"]', { hasText: secret }).waitFor({ timeout: LONG });
    const photo = bina.locator('[data-testid="post-photo"]').first();
    await photo.waitFor({ timeout: LONG });
    await bina.waitForFunction(
      () => {
        const img = document.querySelector('[data-testid="post-photo"]');
        return img && img.complete && img.naturalWidth > 0 && img.src.startsWith("blob:");
      },
      null,
      { timeout: LONG },
    );
    // The thumbnail is shown first; tapping opens the full image.
    const thumbWidth = await photo.evaluate((img) => img.naturalWidth);
    assert(thumbWidth === 400, `thumbnail is 400 px wide (got ${thumbWidth})`);
    await photo.click();
    await bina.waitForFunction(
      () => document.querySelector('[data-testid="post-photo"]')?.naturalWidth === 640,
      null,
      { timeout: LONG },
    );
    log("Bina decrypted Avi's post, thumbnail and full photo");

    const reply = "Reply from Bina 5d7a";
    await post(bina, reply);
    await avi.locator('[data-testid="post-body"]', { hasText: reply }).waitFor({ timeout: LONG });
    log("Avi decrypted Bina's reply");

    // 4. A second browser of Avi's, approved from the first (pasted request, codes compared).
    const avi2 = await newPage("avi2");
    await signIn(avi2, "avi@example.com");
    await avi2.waitForURL(/\/setup$/, { timeout: LONG });
    await avi2.getByRole("button", { name: "Approve from another device" }).click();
    const linkText = (await avi2.locator('[data-testid="link-text"]').textContent()).trim();
    await avi.goto(`${APP}/family`);
    await avi.getByRole("button", { name: "Add a device" }).click();
    await avi.getByLabel("Or paste the text shown on the new device").fill(linkText);
    await avi.getByRole("button", { name: "Approve", exact: true }).click();
    const codeOnOld = (await avi.locator('[data-testid="approve-code"]').textContent()).trim();
    const codeOnNew = (await avi2.locator('[data-testid="link-code"]').textContent({ timeout: LONG })).trim();
    assert(/^\d{6}$/.test(codeOnOld) && codeOnOld === codeOnNew, "both browsers show the same 6-digit code");
    await avi.getByRole("button", { name: "The codes match" }).click();
    await avi2.getByRole("button", { name: "The codes match" }).click();
    await avi2.waitForURL(/\/feed$/, { timeout: LONG });
    log("Avi's second browser was approved by the first");
    // History from the backup, then joining the group to read new posts.
    await avi2.locator('[data-testid="post-body"]', { hasText: reply }).waitFor({ timeout: LONG });
    await avi2.getByLabel("Write a post").waitFor({ timeout: LONG });
    const after = "After the second browser joined 77c0";
    await post(bina, after);
    await avi2.locator('[data-testid="post-body"]', { hasText: after }).waitFor({ timeout: LONG });
    log("Avi's second browser joined the group and reads new posts");
    await avi.goto(`${APP}/family`);
    await avi.locator('[data-testid="device-row"]').nth(1).waitFor();
    assert((await avi.locator('[data-testid="device-row"]').count()) === 2, "Avi has two devices");

    // 5. Joint event across two families, in two browser contexts.
    await avi.goto(`${APP}/events`);
    await avi.getByRole("button", { name: "New joint event" }).click();
    await avi.getByLabel("Name of the event").fill("Avi and Chaim wedding");
    await avi.getByRole("button", { name: "Create event" }).click();
    await avi.waitForURL(/\/events\?id=/, { timeout: LONG });
    const eventUrl = avi.url();
    await avi.getByRole("button", { name: "Create code" }).click();
    const eventCode = (await avi.locator('[data-testid="event-link-code"]').textContent()).trim();
    assert(/^[A-Z0-9]{8}$/.test(eventCode), "event link code shown");
    const early2 = "Event post before Chaim 2b9c";
    await post(avi, early2);
    log("Avi created a joint event, founded its feed group and posted");

    const chaim = await newPage("chaim");
    await signIn(chaim, "chaim@example.com");
    await chaim.waitForURL(/\/onboarding$/, { timeout: LONG });
    await chaim.getByLabel("Your name").fill("Chaim");
    await chaim.getByLabel("Family name").fill("Chaim Family");
    await chaim.getByRole("button", { name: "Create family" }).click();
    await setUpFirstDevice(chaim);
    await chaim.goto(`${APP}/events`);
    await chaim.getByRole("button", { name: "Link with a code" }).click();
    await chaim.getByLabel("Event code").fill(eventCode);
    await chaim.getByRole("button", { name: "Link family" }).click();
    await chaim.waitForURL(/\/events\?id=/, { timeout: LONG });
    await chaim.getByText("Join to see the event").first().waitFor();
    await chaim.getByRole("button", { name: "Join", exact: true }).click();
    log("Chaim linked his family with the code and joined; waiting for Avi's browser to add his");
    await chaim.getByLabel("Write a post").waitFor({ timeout: LONG });
    await chaim.getByText("No posts yet.").waitFor({ timeout: LONG });
    assert((await chaim.locator('[data-testid="post-body"]', { hasText: early2 }).count()) === 0, "event posts from before joining stay unreadable");

    const eventSecret = "Event photo from Avi 6f3a";
    await post(avi, eventSecret, png(480, 360));
    await chaim.locator('[data-testid="post-body"]', { hasText: eventSecret }).waitFor({ timeout: LONG });
    await chaim.waitForFunction(
      () => {
        const img = document.querySelector('[data-testid="post-photo"]');
        return img && img.complete && img.naturalWidth > 0 && img.src.startsWith("blob:");
      },
      null,
      { timeout: LONG },
    );
    const eventReply = "Mazel tov from Chaim 0d4e";
    await post(chaim, eventReply);
    await avi.locator('[data-testid="post-body"]', { hasText: eventReply }).waitFor({ timeout: LONG });
    log("Chaim (another family) decrypted Avi's event post and photo; Avi read Chaim's reply");

    // Both families are named on the event page and in the list (not just counted).
    await chaim.locator('[data-testid="event-families"]', { hasText: "Test Family and Chaim Family" }).waitFor({ timeout: LONG });
    await chaim.goto(`${APP}/events`);
    await chaim.locator('[data-testid="event-row"]', { hasText: "Test Family and Chaim Family" }).waitFor({ timeout: LONG });
    await chaim.goto(eventUrl);
    log("the event shows the linked families by name");

    // Chaim is an admin of a linked family: he may remove Avi's event post.
    const toRemove = "Event post for the admin to remove 3e1d";
    await post(avi, toRemove);
    const removable = chaim.locator('[data-testid="post"]', { hasText: toRemove });
    await removable.waitFor({ timeout: LONG });
    chaim.once("dialog", (d) => d.accept());
    await removable.getByRole("button", { name: "Delete" }).click();
    await removable.waitFor({ state: "detached", timeout: LONG });
    await avi.reload();
    await avi.locator('[data-testid="post-body"]', { hasText: eventReply }).waitFor({ timeout: LONG });
    await avi.locator('[data-testid="post-body"]', { hasText: toRemove }).waitFor({ state: "detached", timeout: LONG });
    log("an admin of a linked family removed another family's event post");

    await avi.getByRole("button", { name: "Add to schedule" }).click();
    await avi.getByLabel("What").fill("Chuppah");
    await avi.getByLabel("Where (optional)").fill("Main hall");
    await avi.getByRole("button", { name: "Save", exact: true }).click();
    await avi.locator('[data-testid="schedule-item"]', { hasText: "Chuppah" }).waitFor();
    await chaim.reload();
    await chaim.locator('[data-testid="schedule-item"]', { hasText: "Main hall" }).waitFor({ timeout: LONG });
    const heading = await chaim.locator('[data-testid="schedule-item"]').first().locator("xpath=..").locator("h4").textContent();
    assert(/\d+ [A-Za-z ]+ 5\d{3}/.test(heading), `schedule day shows a Hebrew date (${heading})`);
    log("both families see the schedule with Hebrew dates");

    await bina.goto(eventUrl);
    await bina.locator('[data-testid="event-title"]').waitFor({ timeout: LONG });
    await bina.getByText("Join to see the event").first().waitFor();
    assert((await bina.locator('[data-testid="post-body"]').count()) === 0, "a linked-family member who did not join sees no posts");
    log("Bina (not joined) sees the event but not its feed");

    // 6. Good-terms tracker.
    await avi.goto(`${APP}/family`);
    const trackerSwitch = avi.getByRole("switch");
    await trackerSwitch.waitFor();
    assert(!(await trackerSwitch.isChecked()), "the tracker is off by default");
    await trackerSwitch.check();
    await avi.getByRole("link", { name: "Open Good terms" }).click();
    await avi.waitForURL(/\/family\/terms$/, { timeout: LONG });
    await avi.getByRole("button", { name: "Add an entry" }).click();
    await avi.getByLabel("About").selectOption({ label: "Bina" });
    await avi.getByRole("radio", { name: "Fine", exact: true }).click();
    const termsNote = "Tracker note from Avi 6a1b";
    await avi.getByLabel("Note (optional)").fill(termsNote);
    await avi.getByRole("radio", { name: /People I.m on good terms with/ }).check();
    await avi.locator('[data-testid="circle-warning"]').waitFor();
    await avi.getByRole("radio", { name: /Whole family/ }).check();
    assert((await avi.locator('[data-testid="circle-warning"]').count()) === 0, "the circle warning shows only for that option");
    await avi.getByRole("button", { name: "Save", exact: true }).click();
    await avi.locator('[data-testid="terms-mine"]', { hasText: termsNote }).waitFor({ timeout: LONG });
    await bina.goto(`${APP}/family/terms`);
    await bina.locator('[data-testid="terms-shared"]', { hasText: termsNote }).waitFor({ timeout: LONG });
    log("tracker: Avi turned it on; Bina decrypted his whole-family entry");

    // Yiddish: the whole page mirrors.
    await avi.goto(`${APP}/family`);
    await avi.getByRole("radio", { name: "אידיש" }).click();
    await avi.getByRole("heading", { name: "מכשירים" }).waitFor();
    assert((await avi.evaluate(() => document.documentElement.dir)) === "rtl", "Yiddish is right-to-left");

    // 5. The server never saw plaintext.
    const texts = [early, secret, reply, after, early2, eventSecret, eventReply, termsNote, "Event post for the admin"].map((s) => Buffer.from(s));
    assert(fake.db.mls_messages.length > 0, "messages were stored");
    for (const m of fake.db.mls_messages) {
      const ct = byteaToBuffer(m.ciphertext);
      for (const t of texts) assert(!ct.includes(t), `message ${m.id} does not contain plaintext`);
    }
    for (const t of fake.db.terms_entries) {
      const ct = byteaToBuffer(t.ciphertext);
      for (const x of texts) assert(!ct.includes(x), `tracker entry ${t.id} does not contain plaintext`);
    }
    assert(fake.db.terms_entries.length === 1, "one tracker entry was stored");
    assert(fake.db.storage.size >= 4, "encrypted photos and thumbnails were uploaded");
    for (const [key, obj] of fake.db.storage) {
      assert(key.startsWith("encrypted-media/"), `${key} is in encrypted-media`);
      assert(!(obj.bytes[0] === 0xff && obj.bytes[1] === 0xd8), `${key} is not a plain JPEG`);
      assert(!obj.bytes.includes(Buffer.from("JFIF")), `${key} has no JPEG header`);
    }
    assert(fake.db.posts.length === 0, "the old posts table is not used");
    assert(fake.db.mls_welcomes.length === 0, "welcomes were consumed");
    assert(pageErrors.length === 0, `no uncaught page errors (${pageErrors.join("; ")})`);
    log(`server holds ${fake.db.mls_messages.length} MLS messages and ${fake.db.storage.size} files, none readable`);
    log("PASS");
  } catch (e) {
    console.error(devOutput.split("\n").slice(-40).join("\n"));
    throw e;
  } finally {
    await browser.close();
    stopDev();
    await fake.close();
  }
}

main().then(
  () => process.exit(0),
  (e) => {
    console.error(`[e2e] FAIL: ${e.stack ?? e}`);
    process.exit(1);
  },
);
