const { test } = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const vm = require("node:vm");
const path = require("node:path");

const pluginPath = path.join(__dirname, "../Sources/CodexBarCore/Resources/Plugins/ollama-api.js");
function load() {
  let plugin;
  vm.runInNewContext(fs.readFileSync(pluginPath, "utf8"), { defineProvider: value => { plugin = value; } });
  return plugin;
}
const balance = JSON.stringify({ included: { allowance_usd: 60, balance_usd: 45 } });
async function fetchUsage(response, reject = false, daily = null) {
  const calls = [];
  const ctx = {
    http: { getWithOptional: async (url, optional) => {
      calls.push(url, optional);
      return { status: 200, bodyText: balance, optional: reject ? null : response };
    }, get: async url => { calls.push(url); return daily || { status: 503, bodyText: "" }; } },
    format: { usd: amount => `$${amount.toFixed(2)}` },
    fail: new Proxy({}, { get: (_, type) => message => new Error(`${String(type)}: ${message}`) }),
  };
  return { result: await load().fetchUsage(ctx), calls };
}
test("model usage is presented separately from the monthly quota", async () => {
  const response = { status: 200, bodyText: JSON.stringify({ totals: { groups: [
    { model: "model-a", request_count: 4, usage_usd: 1.25, input_tokens: 500, output_tokens: 200 },
  ] } }) };
  const { result, calls } = await fetchUsage(response);
  assert.equal(result.primary.usedPercent, 25);
  assert.ok(calls.includes("https://ollama.com/api/usage?range=30d&group_by=model"));
  const section = result.details.find(section => section.title === "Models (last 30 days)");
  assert.ok(section);
  assert.equal(section.rows[0].label, "model-a");
  assert.match(section.rows[0].value, /4/);
  assert.match(section.rows[0].value, /\$1\.25/);
});
test("optional usage failures preserve the balance", async () => {
  for (const response of [{ status: 429, bodyText: "" }, { status: 200, bodyText: "bad-json" }]) {
    const { result } = await fetchUsage(response);
    assert.equal(result.primary.usedPercent, 25);
    assert.equal(result.details.length, 1);
  }
  assert.equal((await fetchUsage(null, true)).result.primary.usedPercent, 25);
});
test("legacy request-only models and remainder remain distinct", async () => {
  const { result } = await fetchUsage({ status: 200, bodyText: JSON.stringify({ totals: {
    groups: [{ model: "model-b", request_count: 2 }],
    remainder: { request_count: 3 },
  } }) });
  const section = result.details.find(section => section.title === "Models (last 30 days)");
  assert.equal(section.rows.length, 2);
  assert.equal(section.rows[0].value, "2 requests");
  assert.equal(section.rows[1].label, "Other models");
});
test("cache and remainder token counts are preserved separately", async () => {
  const { result } = await fetchUsage({ status: 200, bodyText: JSON.stringify({ totals: {
    groups: [{ model: "model-a", request_count: 2, input_tokens: 100, cached_input_tokens: 70, output_tokens: 10 }],
    remainder: { request_count: 3, input_tokens: 200, cached_input_tokens: 50, output_tokens: 20, usage_usd: 0.1 },
  } }) });
  const section = result.details.find(section => section.title === "Models (last 30 days)");
  assert.match(section.rows[0].secondaryValue, /70 cached/);
  assert.match(section.rows[1].secondaryValue, /200 input/);
  assert.match(section.rows[1].secondaryValue, /50 cached/);
  assert.match(section.rows[1].secondaryValue, /20 output/);
});
test("daily activity uses provider-reported buckets without fabricating missing days", async () => {
  const { result } = await fetchUsage({ status: 200, bodyText: JSON.stringify({
    totals: { request_count: 3, groups: [] },
    buckets: [{ from: "2026-12-17T00:00:00Z", request_count: 3 }],
  }) });
  const section = result.details.find(section => section.title === "Daily requests (UTC)");
  assert.equal(section.chart.points[0].label, "2026-12-17");
  assert.equal(section.chart.points[0].value, 3);
});
test("24-hour model costs are separate from the 30-day view", async () => {
  const monthly = { status: 200, bodyText: JSON.stringify({ totals: { groups: [{ model: "old", request_count: 8 }] } }) };
  const daily = { status: 200, bodyText: JSON.stringify({ totals: { groups: [
    { model: "new", request_count: 2, usage_usd: 0.125, input_tokens: 42, cached_input_tokens: 10, output_tokens: 8 },
  ] } }) };
  const { result, calls } = await fetchUsage(monthly, false, daily);
  assert.ok(calls.includes("https://ollama.com/api/usage?range=24h&group_by=model"));
  const section = result.details.find(x => x.title === "Models (last 24 hours)");
  assert.ok(section);
  assert.equal(section.rows[0].label, "new");
  assert.match(section.rows[0].value, /\$0\.13/);
  assert.match(section.rows[0].secondaryValue, /10 cached/);
  assert.ok(result.details.find(x => x.title === "Models (last 30 days)"));
});
test("model counts and costs use readable compact formatting", async () => {
  const recent = { status: 200, bodyText: JSON.stringify({ totals: { groups: [
    { model: "model-large", request_count: 12345, usage_usd: 1.2196,
      input_tokens: 55137620, cached_input_tokens: 52061312, output_tokens: 397487 },
    { model: "model-small", request_count: 5, usage_usd: 0.001234, input_tokens: 999, output_tokens: 1000 },
    { model: "model-tiny", request_count: 1, usage_usd: 0.0000001 },
  ] } }) };
  const { result } = await fetchUsage(null, false, recent);
  const rows = result.details.find(x => x.title === "Models (last 24 hours)").rows;
  assert.equal(rows[0].value, "12.3K requests · $1.22");
  assert.equal(rows[0].secondaryValue, "55.1M input · 52.1M cached · 397.5K output tokens");
  assert.equal(rows[1].value, "5 requests · $0.001234");
  assert.equal(rows[1].secondaryValue, "999 input · 1K output tokens");
  assert.equal(rows[2].value, "1 requests · <$0.000001");
});
