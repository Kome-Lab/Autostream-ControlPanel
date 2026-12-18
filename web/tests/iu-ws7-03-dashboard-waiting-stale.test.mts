import assert from "node:assert/strict";
import { after, before, test } from "node:test";
import { createServer } from "node:net";
import { BrowserHarness, ensureWebServer } from "./helpers/browser-harness.mts";
import { waitForMinimumMapCount } from "./helpers/browser-response-count.mts";
import { createBrowserRouteFixture, currentUser, webRoot } from "./ui-browser-fixture.mts";

const waitingName = "WS7-03 synthetic scheduled stream";
const stream = { id: "ws7-03-synthetic", name: waitingName, status: "scheduled" };
const nameExpr = JSON.stringify(waitingName);
const snapshot = `(() => {
  const notice = document.getElementById("dashboard-remote-state");
  const waiting = document.getElementById("dashboard-waiting");
  const layout = document.querySelector('[data-screen-family="dashboard"]');
  const visibleText = (el) => el instanceof HTMLElement && el.checkVisibility({
    visibilityProperty: true, opacityProperty: true
  }) ? el.innerText : "";
  return {
    kind: notice?.dataset.remoteState,
    freshness: notice?.dataset.freshness,
    liveRole: notice?.getAttribute("role"),
    notice: visibleText(notice),
    waiting: visibleText(waiting),
    rows: waiting ? [...waiting.querySelectorAll("tbody tr")].filter((el) => el.querySelector("a") && visibleText(el)).length : -1,
    matches: waiting ? [...waiting.querySelectorAll("tbody a")].filter((el) => visibleText(el).trim() === ${nameExpr}).length : -1,
    dashboard: Boolean(layout),
  };
})()`;

type DashboardSnapshot = {
  kind?: string; freshness?: string; liveRole: string | null;
  notice: string; waiting: string; rows: number; matches: number; dashboard: boolean;
};

let server: Awaited<ReturnType<typeof ensureWebServer>> | undefined;
before(async () => {
  // Deliberately ignore the shared fixture's environment override: this file only
  // supports an explicitly assigned loopback port in the isolated test copy.
  const port = process.env.AUTOSTREAM_WS7_TEST_PORT;
  assert.ok(port && /^\d{4,5}$/.test(port) && Number(port) >= 1024 && Number(port) <= 65535,
    "SETUP: supply a preflight-checked, dedicated loopback port");
  // The shared helper can reuse a responding server. Reject an occupied port
  // before calling it; this test may never attach to a pre-existing server.
  const guard = createServer();
  await new Promise<void>((resolve, reject) => {
    guard.once("error", reject);
    guard.listen({ host: "127.0.0.1", port: Number(port), exclusive: true }, resolve);
  });
  await new Promise<void>((resolve, reject) => guard.close((error) => error ? reject(error) : resolve()));
  server = await ensureWebServer(webRoot, `http://127.0.0.1:${port}`);
});
after(async () => { await server?.close(); });

async function completedGET(browser: BrowserHarness, phase: "initial" | "refresh", path: string, previous: number, status: number) {
  // Multiple equivalent Dashboard reads are valid in both fixture phases.
  await waitForMinimumMapCount(browser.responses, path, previous + 1,
    `SETUP: ${phase} GET ${path} settled response minimum`, 15_000, () => browser.assertNoFatalError());
  await browser.waitForRequestHandlersIdle({ pathname: path, method: "GET", timeoutMs: 15_000 });
  const additional = (browser.responseStatuses.get(path) ?? []).slice(previous);
  assert.ok(additional.length && additional.every((value) => value === status),
    `SETUP: ${phase} GET ${path} expected only new HTTP ${status} responses, got ${additional.join(",")}`);
  return additional;
}

for (const [id, expectedRows] of [["WS7-Q01", 0], ["WS7-Q02", 1]] as const) {
  test(`${id}: Dashboard identifies the previous waiting list when node status is unavailable`, { timeout: 90_000 }, async (t) => {
    assert.ok(server, "SETUP: dedicated local server did not start");
    const browser = await BrowserHarness.launch();
    t.after(async () => { await browser.close(); });
    const fixture = createBrowserRouteFixture(browser);
    fixture.authResponse = { body: currentUser };
    fixture.streamsResponse = { body: expectedRows ? [stream] : [] };
    fixture.healthResponse = { status: 503, body: { code: "service_health_unavailable" } };
    await browser.setViewport(1440, 900);
    await browser.navigate(`${server.baseUrl}/admin/`);
    const initialStreams = await completedGET(browser, "initial", "/streams", 0, 200);
    const initialHealth = await completedGET(browser, "initial", "/service-health", 0, 503);
    t.diagnostic(JSON.stringify({ phase: "initial", streamsHTTP: initialStreams, healthHTTP: initialHealth }));
    const beforeRefresh = await browser.waitFor<DashboardSnapshot>(snapshot,
      (s) => s.dashboard && s.kind === "partial" && s.freshness === "fresh" &&
        s.waiting.length > 0 && s.rows === expectedRows && s.matches === expectedRows,
      "SETUP: initial prior value did not render with unavailable health", 15_000);
    assert.ok(beforeRefresh.notice, "SETUP: initial partial status must be visible");

    const refresh = `[...document.querySelectorAll('[data-screen-family="dashboard"] button')].find(
      (button) => /^(最新状態に更新|Refresh)$/.test(button.textContent?.trim() ?? ""))`;
    await browser.waitFor<boolean>(`Boolean((${refresh}) && !(${refresh}).disabled)`,
      Boolean, "SETUP: Dashboard refresh button did not become available", 15_000);
    await browser.waitForRequestHandlersIdle({ method: "GET", timeoutMs: 15_000 });
    const streamsBefore = browser.responses.get("/streams") ?? 0;
    const healthBefore = browser.responses.get("/service-health") ?? 0;
    fixture.streamsResponse = { status: 503, body: { code: "streams_unavailable" } };
    await browser.evaluate(`(() => { const button = ${refresh}; if (!button || button.disabled) return false;
      button.click(); return true; })()`).then((clicked) => assert.equal(clicked, true));
    const refreshStreams = await completedGET(browser, "refresh", "/streams", streamsBefore, 503);
    const refreshHealth = await completedGET(browser, "refresh", "/service-health", healthBefore, 503);
    t.diagnostic(JSON.stringify({ phase: "refresh", streamsHTTP: refreshStreams, healthHTTP: refreshHealth }));

    // Attributes establish natural product state, never the user-visible result.
    const observed = await browser.waitFor<DashboardSnapshot>(snapshot,
      (s) => s.dashboard && s.kind === "partial" && s.freshness === "stale" && s.waiting.length > 0,
      "SETUP: real query refresh did not reach partial + stale", 15_000);
    t.diagnostic(JSON.stringify({ ...observed, spokenOutput: "NOT_RUN" }));
    assert.equal(observed.rows, expectedRows, "BEHAVIOR: preserve the prior waiting-list snapshot");
    assert.equal(observed.matches, expectedRows, "BEHAVIOR: only the scheduled fixture is retained");
    assert.match(observed.notice, /(?:一部未取得[^。]*Node状態|Unavailable sections[^.]*node health)/i,
      "BEHAVIOR: identify unavailable node status");
    assert.match(`${observed.notice}\n${observed.waiting}`,
      /(?:前回|取得済みの古いデータ|更新に失敗|stale data|previously (?:loaded|retrieved)|last (?:successful|known)|refresh failed)/i,
      "BEHAVIOR: visibly distinguish the previous waiting list from current data");
  });
}
