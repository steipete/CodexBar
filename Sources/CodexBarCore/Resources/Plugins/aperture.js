function _nullishCoalesce(lhs, rhsFn) {
  if (lhs != null) {
    return lhs;
  } else {
    return rhsFn();
  }
}
function _optionalChain(ops) {
  let lastAccessLHS = undefined;
  let value = ops[0];
  let i = 1;
  while (i < ops.length) {
    const op = ops[i];
    const fn = ops[i + 1];
    i += 2;
    if ((op === "optionalAccess" || op === "optionalCall") && value == null) {
      return undefined;
    }
    if (op === "access" || op === "optionalAccess") {
      lastAccessLHS = value;
      value = fn(value);
    } else if (op === "call" || op === "optionalCall") {
      value = fn((...args) => value.call(lastAccessLHS, ...args));
      lastAccessLHS = undefined;
    }
  }
  return value;
}

const apertureDayMS = 86400000;

function apertureDailySpend(ctx, daily) {
  const toDay = (date) => Date.parse(`${ctx.date.localDate(date, ctx.env.timeZone)}T00:00:00Z`) / apertureDayMS;
  const dayLabel = (day) => new Date(day * apertureDayMS).toISOString().slice(0, 10);
  const today = toDay(ctx.date.now());
  const costs = new Map();
  for (const row of Array.isArray(daily) ? daily : []) {
    const text = _optionalChain([row, "optionalAccess", (_) => _.date]);
    if (
      typeof text !== "string" ||
      !/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?(?:Z|[+-]\d{2}:\d{2})$/.test(text)
    ) {
      costs.clear();
      break;
    }
    const date = new Date(text);
    const midnight = new Date(`${text.slice(0, 10)}T00:00:00Z`);
    if (
      !Number.isFinite(date.getTime()) ||
      !Number.isFinite(midnight.getTime()) ||
      midnight.toISOString().slice(0, 10) !== text.slice(0, 10)
    ) {
      costs.clear();
      break;
    }
    const day = toDay(date);
    const cost = row.estimatedCostDollars === undefined ? 0 : row.estimatedCostDollars;
    costs.set(day, !costs.has(day) && Number.isFinite(cost) ? cost : null);
  }

  const period = (start, end) => {
    let total = 0;
    for (let day = start; day <= end; day++) {
      const cost = costs.get(day);
      if (cost == null) return null;
      total += cost;
    }
    return Number.isFinite(total) ? total : null;
  };
  const range = (start, end) => `${dayLabel(start)} to ${dayLabel(end)}`;
  const last7 = period(today - 7, today - 1);
  const prior7 = period(today - 14, today - 8);
  const current = costs.get(today);
  const rows = [
    {
      label: "Today so far",
      value: current == null ? "Unavailable" : ctx.format.usd(current),
      secondaryValue: ctx.env.timeZone,
    },
    {
      label: "Last 7 full days",
      value: last7 == null ? "History incomplete" : ctx.format.usd(last7),
      secondaryValue: range(today - 7, today - 1),
    },
    {
      label: "Daily average",
      value: last7 == null ? "History incomplete" : ctx.format.usd(last7 / 7),
      secondaryValue: "7 completed days",
    },
  ];
  if (last7 != null && prior7 != null) {
    const delta = last7 - prior7;
    const currency = `${delta < 0 ? "-" : "+"}${ctx.format.usd(Math.abs(delta))}`;
    const percent = prior7 === 0 ? null : (delta / prior7) * 100;
    const change =
      percent == null
        ? delta === 0
          ? "No change"
          : `${currency} from $0`
        : `${currency} (${percent < 0 ? "-" : "+"}${Math.abs(percent).toFixed(1)}%)`;
    rows.push({ label: "vs prior 7 days", value: change, secondaryValue: range(today - 14, today - 8) });
  }
  const sections = [{ title: "Estimated personal spend", rows }];
  const points = [...costs.entries()]
    .filter((entry) => entry[0] > today - 30 && entry[0] <= today && entry[1] != null)
    .sort(([a], [b]) => a - b)
    .map(([day, value]) => ({ label: dayLabel(day), value }));
  if (points.length) {
    sections.push({
      title: "Daily spend (last 30d)",
      chart: { kind: "bars", unit: "USD", points },
      rows: points
        .slice(-24)
        .reverse()
        .map(({ label, value }) => ({ label, value: ctx.format.usd(value) })),
    });
  }
  return sections;
}

function apertureProviderSpend(ctx, models, buckets) {
  const providers = new Map();
  for (const bucket of buckets) {
    for (const id of Array.isArray(bucket.modelIds) ? bucket.modelIds : []) {
      if (typeof id !== "string") continue;
      const slash = id.indexOf("/");
      if (slash <= 0 || slash === id.length - 1) continue;
      const key = id.slice(slash + 1);
      const provider = id.slice(0, slash);
      providers.set(key, !providers.has(key) || providers.get(key) === provider ? provider : null);
    }
  }
  const labels = new Map([
    ["openai", "OpenAI"],
    ["anthropic", "Anthropic"],
    ["gemini", "Gemini"],
  ]);
  const totals = new Map();
  for (const model of Array.isArray(models) ? models : []) {
    if (!model) continue;
    const provider = providers.get(model.key);
    const label = provider
      ? _nullishCoalesce(labels.get(provider), () => provider[0].toUpperCase() + provider.slice(1))
      : "other";
    if (!ctx.isDetailLabel(label)) continue;
    const total = _nullishCoalesce(totals.get(label), () => ({ cost: 0, requests: 0 }));
    const cost = _nullishCoalesce(model.estimatedCostDollars, () => 0);
    const requests = _nullishCoalesce(model.requestCount, () => 0);
    total.cost += Number.isFinite(cost) ? cost : 0;
    total.requests += Number.isFinite(requests) ? requests : 0;
    totals.set(label, total);
  }
  return [...totals.entries()]
    .filter(([, { cost, requests }]) => Number.isFinite(cost) && cost > 0 && Number.isFinite(requests))
    .sort(([, a], [, b]) => b.cost - a.cost)
    .slice(0, 24)
    .map(([label, { cost, requests }]) => ({
      label,
      value: ctx.format.usd(cost),
      secondaryValue: `${ctx.format.number(requests)} req`,
    }));
}

function apertureQuota(ctx, buckets) {
  const dollars = (value) => {
    if (typeof value !== "number" && !(typeof value === "string" && /^-?\d+$/.test(value))) return null;
    const amount = Number(value);
    return Number.isInteger(amount) ? amount / 1e9 : null;
  };
  const rows = [];
  let primary = null;
  for (const bucket of buckets) {
    const name = bucket.name && ctx.isDetailLabel(bucket.name) ? bucket.name : "Quota";
    const backups =
      Array.isArray(bucket.backupSources) && bucket.backupSources.length
        ? bucket.backupSources
        : Array.isArray(bucket.overdrafts)
          ? bucket.overdrafts
          : [];
    const remaining = dollars(bucket.currentNanodollars);
    const capacity = dollars(bucket.capacityNanodollars);
    if (remaining != null && capacity != null && capacity >= 0) {
      const used = Math.max(0, capacity - remaining);
      const usedPercent = capacity === 0 ? 100 : ctx.pct(used, capacity);
      if (!primary || usedPercent > primary.usedPercent) {
        const amount = `${ctx.format.usd(used)} / ${ctx.format.usd(capacity)} used`;
        primary = { usedPercent, resetDescription: buckets.length === 1 ? amount : `${name} · ${amount}` };
      }
    }
    for (const [index, source] of [bucket, ...backups].entries()) {
      if (!source) continue;
      const label = index === 0 ? name : `Backup · ${typeof source === "string" ? source : source.name || index}`;
      if (!ctx.isDetailLabel(label)) continue;
      if (typeof source === "string") {
        rows.push({ label, value: "Unknown", secondaryValue: "Ownership unknown" });
        continue;
      }
      const left = dollars(source.currentNanodollars);
      const limit = dollars(source.capacityNanodollars);
      const ownership =
        source.scope === "user" ? "Personal" : source.scope === "shared" ? "Shared" : "Ownership unknown";
      const refill = source.paused ? "Refill paused" : source.rate ? `Refills ${source.rate}` : "";
      const secondaryValue = [ownership, ctx.isDetailLabel(refill) ? refill : "", source.active ? "In use" : ""]
        .filter(Boolean)
        .join(" · ");
      rows.push({
        label,
        value: left == null || limit == null ? "Unknown" : `${ctx.format.usd(left)} left / ${ctx.format.usd(limit)}`,
        secondaryValue: ctx.isDetailLabel(secondaryValue) ? secondaryValue : ownership,
      });
    }
  }
  return { primary, rows: rows.slice(0, 24) };
}

async function apertureRPC(ctx, base, method, body) {
  let response;
  try {
    response = await ctx.http.post(`${base}/aperture.chat.v1.ChatService/${method}`, {
      body,
      headers: { "Connect-Protocol-Version": "1", "X-Timezone": ctx.env.timeZone },
      timeoutSeconds: 20,
    });
  } catch (error) {
    if (error.transportClass === "cancelled") throw error;
    throw ctx.fail.networkFailure(
      "Could not connect to Aperture. Check your Tailscale connection and the Aperture URL.",
    );
  }
  const status = response.status;
  const message = `Aperture returned HTTP ${status}.`;
  if (status === 401) throw ctx.fail.authenticationExpired(message);
  if (status === 403) throw ctx.fail.permissionDenied(message);
  if (status === 429) throw ctx.fail.rateLimited(message);
  if (status >= 500) throw ctx.fail.providerUnavailable(message);
  if (status < 200 || status >= 300) throw ctx.fail.apiFailure(message);
  let decoded;
  try {
    decoded = JSON.parse(response.bodyText);
  } catch (error) {
    if (!(error instanceof SyntaxError)) throw error;
    throw ctx.fail.parseFailure("Aperture returned an invalid response.");
  }
  if (!decoded || typeof decoded !== "object" || Array.isArray(decoded)) {
    throw ctx.fail.parseFailure("Aperture returned an invalid response.");
  }
  return decoded;
}

defineProvider({
  id: "aperture",
  name: "Tailscale Aperture",
  endpoints: [{ setting: "APERTURE_BASE_URL", policy: "https" }],
  settings: [{ key: "APERTURE_BASE_URL", title: "Aperture HTTPS URL", type: "plain" }],
  capabilities: ["http-status"],
  async fetchUsage(ctx) {
    const configured = ctx.settings.get("APERTURE_BASE_URL");
    if (!configured) throw ctx.fail.missingCredential("Set the Aperture HTTPS URL in Settings.");
    const base = configured.replace(/\/+$/, "").replace(/\/v1$/, "");
    const me = await apertureRPC(ctx, base, "GetMe", {});
    const usage = await apertureRPC(ctx, base, "GetPersonalUsage", {
      days: 365,
      metric: "PERSONAL_USAGE_METRIC_TOKENS",
    });
    const quotas = await apertureRPC(ctx, base, "GetMyQuotas", {});
    const buckets = Array.isArray(quotas.buckets) ? quotas.buckets.filter(Boolean) : [];
    const { primary, rows } = apertureQuota(ctx, buckets);
    const details = apertureDailySpend(ctx, usage.daily);
    if (rows.length) details.unshift({ title: "Quota buckets", rows });
    const providers = apertureProviderSpend(ctx, usage.models, buckets);
    if (providers.length) details.push({ title: "Estimated spend by provider", rows: providers });
    const login = typeof me.loginName === "string" && ctx.isDetailLabel(me.loginName) ? me.loginName : null;
    return {
      primary,
      identity: {
        organization: login ? `Aperture (${login})` : "Aperture",
        email: _optionalChain([login, "optionalAccess", (_2) => _2.includes, "call", (_3) => _3("@")]) ? login : null,
        loginMethod: "Tailscale",
      },
      details,
      dataConfidence: "estimated",
    };
  },
});
