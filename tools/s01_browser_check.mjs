// S01 browser check (independent review, 30 Dec 2026).
//
// Drives a real headless Chromium over the DevTools protocol against the
// loopback replay viewer: banner, fixture list, cursor commands, withdrawal,
// gap/stale handling, last-known history, two sessions, disconnect/reconnect.
// Synthetic material only; nothing is written into the repository.
//
//   node tools/s01_browser_check.mjs <app-dir>
//
// Host tools only (chromium and node with a global WebSocket); no project
// dependency is added. Starts, restarts and stops the viewer and the browser
// itself, and leaves nothing running. Exit status 0 means every check passed.
import { spawn } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

const appDir = process.argv[2];
if (!appDir) {
  console.error("usage: node s01-browser.mjs <app-dir>");
  process.exit(2);
}
const debug = "http://127.0.0.1:9333";
const page = "http://127.0.0.1:4100/observer";
const profile = mkdtempSync(join(tmpdir(), "scm-s01-chrome-"));
// The committed stream-application fixture puts a withdrawal between the
// displayed value and the gap, so the stale path needs its own synthetic
// construction: a documented example followed directly by a gap marker.
const staleDir = mkdtempSync(join(tmpdir(), "scm-s01-fixtures-"));
const committed = JSON.parse(readFileSync(join(appDir, "test/fixtures/stream-application.json"), "utf8"));
writeFileSync(
  join(staleDir, "stale-after-value.json"),
  JSON.stringify(
    {
      schema_version: 1,
      session: "synthetic-stale-check-1",
      scope:
        "SYNTHETIC construction for the S01 browser check (not committed): a documented example followed directly by a recording gap. Not captured from any machine.",
      records: [committed.records[0], committed.records[2]],
    },
    null,
    2
  )
);
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const results = [];
const check = (name, ok, detail) => {
  results.push({ name, ok, detail });
  console.log(`${ok ? "PASS" : "FAIL"}  ${name}  ${detail ?? ""}`);
};

const children = [];
const viewers = [];
const stop = (child) => {
  try {
    process.kill(-child.pid, "SIGKILL");
  } catch {}
};
const startViewer = async (fixtureDir) => {
  const args = fixtureDir
    ? ["develop", "--no-write-lock-file", "-c", "mix", "run", "--no-halt", "-e",
       `Application.put_env(:scm_record, :fixture_dir, ${JSON.stringify(fixtureDir)})`]
    : ["develop", "--no-write-lock-file", "-c", "mix", "phx.server"];
  const child = spawn("nix", args, {
    cwd: appDir,
    detached: true,
    stdio: "ignore",
  });
  children.push(child);
  viewers.push(child);
  const until = Date.now() + 90000;
  while (Date.now() < until) {
    try {
      if ((await fetch(page)).status === 200) return true;
    } catch {}
    await sleep(250);
  }
  return false;
};

rmSync(profile, { recursive: true, force: true });
const chrome = spawn(
  "chromium",
  ["--headless=new", "--disable-gpu", "--no-first-run", `--remote-debugging-port=9333`, `--user-data-dir=${profile}`, "about:blank"],
  { detached: true, stdio: "ignore" }
);
children.push(chrome);

let exitCode = 1;
try {
  check("local viewer starts on loopback", await startViewer());
  for (let i = 0; i < 40 && !(await fetch(`${debug}/json/version`).then(() => true, () => false)); i++) await sleep(250);

  const target = await (await fetch(`${debug}/json/new?${page}`, { method: "PUT" })).json();
  const ws = new WebSocket(target.webSocketDebuggerUrl);
  await new Promise((resolve, reject) => {
    ws.onopen = resolve;
    ws.onerror = reject;
  });
  let nextId = 0;
  const pending = new Map();
  ws.onmessage = (event) => {
    const message = JSON.parse(event.data);
    if (message.id && pending.has(message.id)) {
      pending.get(message.id)(message);
      pending.delete(message.id);
    }
  };
  const send = (method, params = {}) =>
    new Promise((resolve, reject) => {
      const id = ++nextId;
      const timer = setTimeout(() => {
        pending.delete(id);
        reject(new Error(`CDP timeout: ${method}`));
      }, 20000);
      pending.set(id, (reply) => {
        clearTimeout(timer);
        resolve(reply);
      });
      ws.send(JSON.stringify({ id, method, params }));
    });
  const evaluate = async (expression) => {
    const reply = await send("Runtime.evaluate", { expression, awaitPromise: true, returnByValue: true });
    if (reply.result.exceptionDetails) throw new Error(reply.result.exceptionDetails.text);
    return reply.result.result.value;
  };
  const waitFor = async (expression, timeout = 6000) => {
    const until = Date.now() + timeout;
    while (Date.now() < until) {
      if (await evaluate(expression)) return true;
      await sleep(100);
    }
    return false;
  };
  const cursor = () => evaluate("document.querySelector('#cursor-counter').textContent.trim()");
  const row = (selector) =>
    evaluate(`(() => { const r = document.querySelector('${selector}'); if (!r) return null; return [...r.querySelectorAll('td')].map((c) => c.textContent.trim()); })()`);
  const current = () => row("#observations-card table.obs tbody tr");
  const lastKnown = () => row("#last-known-table tbody tr");
  const banner = "document.body.innerText.includes('REPLAY ONLY — NOT CONNECTED TO ANY MACHINE.')";
  const connected = () =>
    evaluate("window.liveSocket && window.liveSocket.main ? window.liveSocket.main.isConnected() : 'no-live-socket'");
  const click = async (id, expected) => {
    await evaluate(`document.querySelector('#${id}').click()`);
    return waitFor(`document.querySelector('#cursor-counter').textContent.trim() === '${expected}'`);
  };
  const load = async (fixture) => {
    await evaluate(`document.querySelector('#fixture-select').value = '${fixture}'; document.querySelector('#fixture-form').requestSubmit();`);
  };

  await send("Page.enable");
  await send("Runtime.enable");
  await waitFor("document.readyState === 'complete'");
  check("page loads with the replay banner", await waitFor(banner), page);
  check(
    "LiveView socket connects",
    await waitFor("window.liveSocket && window.liveSocket.main && window.liveSocket.main.isConnected() === true", 15000)
  );
  const external = Object.values((await import("node:os")).networkInterfaces())
    .flat()
    .find((i) => i && i.family === "IPv4" && !i.internal)?.address;
  let externalRefused = false;
  if (external) {
    try {
      await fetch(`http://${external}:4100/observer`, { signal: AbortSignal.timeout(2500) });
    } catch {
      externalRefused = true;
    }
  }
  check("the viewer is not reachable on a non-loopback address", externalRefused, external ?? "no external address");

  const fixtures = await evaluate("[...document.querySelectorAll('#fixture-select option')].map((o) => o.value)");
  check(
    "only synthetic fixtures are listed",
    JSON.stringify(fixtures) === JSON.stringify(["stream-application", "stream-damaged", "stream-link"]),
    JSON.stringify(fixtures)
  );

  await load("stream-application");
  check("session opens after Load replay", await waitFor("!!document.querySelector('#session-meta')"));
  check("cursor starts at 0 / 4", (await cursor()) === "0 / 4", await cursor());
  check("nothing is current or last-known before any event", (await current()) === null && (await lastKnown()) === null);

  check("Next moves the cursor forward", await click("btn-next", "1 / 4"), await cursor());
  let currentRow = await current();
  check(
    "illustrative value is displayed as current",
    currentRow && currentRow[0] === "programme_number" && currentRow[1] === "83" && currentRow[2] === "illustrative",
    JSON.stringify(currentRow)
  );

  // Seeking straight to the gap row applies the events before it too.
  await evaluate("document.querySelectorAll('[phx-click=\"seek\"]')[2].click()");
  check("seek applies the events up to the gap row", await waitFor("document.querySelector('#cursor-counter').textContent.trim() === '3 / 4'"));

  check("Reset returns to 0 / 4", await click("btn-reset", "0 / 4"));
  check("Reset leaves nothing displayed and no last-known history", (await lastKnown()) === null);
  check("Next reaches the uncorrelated reply", await click("btn-next", "1 / 4") && (await click("btn-next", "2 / 4")));
  currentRow = await current();
  let last = await lastKnown();
  check("an uncorrelated reply withdraws the current value", currentRow && currentRow[2] === "unknown", JSON.stringify(currentRow));
  check("the withdrawn value survives only as last-known", last && last[1] === "83", JSON.stringify(last));
  check("Next applies the gap after the withdrawal", await click("btn-next", "3 / 4"));
  currentRow = await current();
  check(
    "an already unknown value stays unknown across the gap (nothing invented)",
    currentRow && currentRow[2] === "unknown" && currentRow[6].includes("recording gap"),
    JSON.stringify(currentRow)
  );

  check("End jumps to the last event", await click("btn-last", "4 / 4"));
  check("Back moves the cursor back", await click("btn-back", "3 / 4"));
  check("Reset returns to 0 / 4 again", await click("btn-reset", "0 / 4"));
  await evaluate("document.querySelectorAll('[phx-click=\"seek\"]')[1].click()");
  check("seek from the timeline moves the cursor", await waitFor("document.querySelector('#cursor-counter').textContent.trim() === '2 / 4'"));

  await load("stream-link");
  check(
    "a second, independent session can be opened",
    await waitFor("document.querySelectorAll('button[id^=\"switch-\"]').length === 2"),
    await evaluate("[...document.querySelectorAll('button[id^=\"switch-\"]')].map((b) => b.id).join(',')")
  );
  await evaluate("document.querySelector('#switch-stream-application').click()");
  await sleep(400);
  check(
    "switching returns to the first session with its own cursor",
    (await cursor()) === "2 / 4" && (await evaluate("document.querySelector('#session-meta code').textContent.trim()")) === "stream-application",
    await cursor()
  );
  await evaluate("document.querySelector('#switch-stream-link').click()");
  await sleep(400);
  check(
    "the second session keeps its own fixture",
    (await evaluate("document.querySelector('#session-meta code').textContent.trim()")) === "stream-link" &&
      (await evaluate("document.querySelector('#session-meta dd').textContent.trim()")) === "stream-link.json",
    await cursor()
  );

  // Reconnect: stop the viewer process group, watch the socket drop, start
  // it again and confirm the same page reconnects and still responds.
  check("cursor is 5 / 5 before the interruption", await click("btn-last", "5 / 5"), await cursor());
  stop(viewers[viewers.length - 1]);
  const dropped = await waitFor("window.liveSocket.main.isConnected() === false", 15000);
  check("socket disconnects when the viewer stops", dropped, String(await connected()));
  check("the replay banner is still shown while disconnected", await evaluate(banner));
  check("viewer restarts on loopback", await startViewer());
  check(
    "socket reconnects when the viewer returns",
    await waitFor("window.liveSocket.main.isConnected() === true", 60000)
  );
  // The restarted viewer is a new process: its supervised sessions are gone,
  // so the reconnected page must come back at the empty state, not show a
  // value that no live session backs any more.
  check("reconnected page returns to the empty state", await waitFor("!!document.querySelector('#empty-state') && !document.querySelector('#session-meta')", 10000));
  check("no stale session value is shown after reconnect", (await current()) === null);
  await load("stream-link");
  check("a session can be opened after reconnect", await waitFor("!!document.querySelector('#session-meta')", 10000));
  check("commands work after reconnect", await click("btn-last", "5 / 5"), await cursor());
  check("the replay banner persists after reconnect", await evaluate(banner));
  check("no error card appeared during the session", (await evaluate("!!document.querySelector('#error-card')")) === false);

  // The stale path needs a gap directly after a displayed value, which the
  // committed fixture does not contain (a withdrawal sits between). Use a
  // labelled synthetic construction outside the repository for this check.
  stop(viewers[viewers.length - 1]);
  await sleep(1500);
  check("viewer restarts with the synthetic stale-check fixture", await startViewer(staleDir));
  await send("Page.navigate", { url: page });
  await waitFor("document.readyState === 'complete'");
  check("socket connects again", await waitFor("window.liveSocket && window.liveSocket.main && window.liveSocket.main.isConnected() === true", 20000));
  const staleFixtures = await evaluate("[...document.querySelectorAll('#fixture-select option')].map((o) => o.value)");
  check("the configured synthetic fixture directory is used", JSON.stringify(staleFixtures) === JSON.stringify(["stale-after-value"]), JSON.stringify(staleFixtures));
  await load("stale-after-value");
  check("stale-check session opens", await waitFor("!!document.querySelector('#session-meta')"));
  check("value is displayed before the gap", await click("btn-next", "1 / 2") && (await current())[2] === "illustrative");
  check("the gap immediately after a displayed value marks it stale", await click("btn-next", "2 / 2") && (await current())[2] === "stale" && (await current())[6].includes("recording gap"), JSON.stringify(await current()));
  check("the stale value is kept as last-known history", (await lastKnown())[1] === "83", JSON.stringify(await lastKnown()));
  check("the stale value is never shown as current", (await current())[1] === "83" && (await current())[2] !== "illustrative");

  ws.close();
  await fetch(`${debug}/json/close/${target.id}`);
  const failed = results.filter((r) => !r.ok).length;
  console.log(`\n${results.length - failed}/${results.length} browser checks passed`);
  exitCode = failed ? 1 : 0;
} catch (error) {
  console.error("script error:", error);
} finally {
  for (const child of children) stop(child);
  await sleep(500);
  rmSync(staleDir, { recursive: true, force: true });
  rmSync(profile, { recursive: true, force: true });
}
process.exit(exitCode);
