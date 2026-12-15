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
defineProvider({
  id: "fluence",
  name: "Fluence",
  endpoints: ["https://api.fluence.cloud", { setting: "FLUENCE_API_URL", policy: "https" }],
  auth: { type: "bearer", secret: "FLUENCE_API_KEY" },
  capabilities: ["http-status"],
  settings: [
    { key: "FLUENCE_API_KEY", title: "API key", subtitle: "Required. Enter your Fluence API key.", type: "secure" },
    { key: "FLUENCE_API_URL", title: "API URL", type: "plain" },
  ],
  async fetchUsage(ctx) {
    function object(value) {
      if (!value || typeof value !== "object" || Array.isArray(value)) throw new TypeError("Expected object");
      return value;
    }
    function number(value, strings = false) {
      const parsed = strings && typeof value === "string" && value.trim() ? Number(value) : value;
      if (typeof parsed !== "number" || !Number.isFinite(parsed) || parsed < 0) throw new TypeError("Invalid number");
      return parsed;
    }
    const optionalNumber = (value, strings = false) => (value == null ? null : number(value, strings));
    function count(value, strings = true) {
      const result = number(value, strings);
      if (!Number.isSafeInteger(result)) throw new TypeError("Invalid count");
      return result;
    }
    function text(value) {
      if (
        typeof value !== "string" ||
        !value.trim() ||
        encodeURIComponent(value).replace(/%[0-9A-F]{2}/g, "_").length > 128
      )
        throw new TypeError("Invalid text");
      return value;
    }
    function day(value) {
      if (typeof value !== "string" || !/^\d{4}-\d{2}-\d{2}$/.test(value)) throw new TypeError("Invalid day");
      const date = new Date(`${value}T00:00:00Z`);
      if (!Number.isFinite(date.getTime()) || date.toISOString().slice(0, 10) !== value)
        throw new TypeError("Invalid day");
      return value;
    }
    function plan(value) {
      if (value == null) return null;
      const result = object(value);
      if (result.id != null) text(result.id);
      if (result.interval != null && !["month", "year"].includes(text(result.interval)))
        throw new TypeError("Invalid plan interval");
      if (result.status != null && !["active", "past_due", "ending"].includes(text(result.status)))
        throw new TypeError("Invalid plan status");
      if (
        `${_nullishCoalesce(result.id, () => "")} (${_nullishCoalesce(result.interval, () => "")}, ${_nullishCoalesce(result.status, () => "")})`
          .length > 120
      )
        throw new TypeError("Invalid plan label");
      for (const key of ["included_nano", "granted_nano", "spent_nano", "left_nano"]) optionalNumber(result[key], true);
      optionalNumber(result.used_percent);
      for (const key of ["resets_at", "renews_at", "ends_at"]) if (result[key] != null) text(result[key]);
      return result;
    }
    function keyPayload(value) {
      const data = object(object(value).data);
      if (data.limit === undefined || data.usage === undefined) throw new TypeError("Invalid key counters");
      for (const key of ["limit", "limit_remaining", "usage"]) optionalNumber(data[key]);
      if (data.limit_reset != null && typeof data.limit_reset !== "string") throw new TypeError("Invalid reset");
      if (typeof data.limit_reset === "string" && data.limit_reset.trim()) {
        text(data.limit_reset);
        if (data.limit_reset.length > 120) throw new TypeError("Invalid reset label");
      }
      const keyPlan = plan(data.plan);
      let rate = null;
      if (data.rate_limit != null) {
        const raw = object(data.rate_limit);
        if (raw.requests !== -1) number(raw.requests);
        const interval = text(raw.interval);
        if (typeof raw.requests === "number" && raw.requests > 0) rate = `${raw.requests}/${interval}`;
      }
      if (rate && rate.length > 120) throw new TypeError("Invalid rate label");
      return { data, plan: keyPlan, rate };
    }
    function accountPayload(value) {
      const data = object(value);
      const balance = number(data.balance_nano, true) / 1e9;
      for (const key of [
        "reserved_nano",
        "run_reserved_nano",
        "bonus_balance_nano",
        "paid_balance_nano",
        "plan_balance_nano",
      ])
        optionalNumber(data[key], true);
      return { data, balance, plan: plan(data.plan) };
    }
    const now = ctx.date.now();
    const today = now.toISOString().slice(0, 10);
    const cutoff = new Date(Date.UTC(now.getUTCFullYear(), now.getUTCMonth(), now.getUTCDate() - 29))
      .toISOString()
      .slice(0, 10);
    function summaryPayload(value) {
      const stats = object(object(value).stats);
      if (!Array.isArray(stats.days) || stats.days.length > 400) throw new TypeError("Invalid days");
      const models = new Set();
      let modelsKnown = true;
      const seen = new Set();
      const entries = [];
      for (const raw of stats.days) {
        const row = object(raw);
        const date = day(row.day);
        if (seen.has(date) || date > today) throw new TypeError("Invalid day sequence");
        seen.add(date);
        const inputTokens = count(row.input_tokens);
        const outputTokens = count(row.output_tokens);
        count(inputTokens + outputTokens);
        const cached = row.cached_tokens == null ? null : count(row.cached_tokens);
        if (cached !== null && cached > inputTokens) throw new TypeError("Invalid cached count");
        const entry = {
          date,
          inputTokens,
          outputTokens,
          cacheReadTokens: cached,
          reasoningTokens: row.reasoning_tokens == null ? null : count(row.reasoning_tokens),
          requests: count(row.requests, false),
          cost: number(row.charged_nano, true) / 1e9,
          estimatedCost: 0,
        };
        if (date >= cutoff && row.models == null) modelsKnown = false;
        if (row.models != null) {
          if (!Array.isArray(row.models) || row.models.length > 10000) throw new TypeError("Invalid models");
          for (const rawModel of row.models) {
            const model = object(rawModel);
            const id = text(model.model_id);
            if (date >= cutoff) models.add(id);
          }
        }
        if (date >= cutoff) entries.push(entry);
      }
      entries.sort((a, b) => (a.date < b.date ? -1 : a.date > b.date ? 1 : 0));
      count(entries.reduce((sum, entry) => sum + entry.inputTokens + entry.outputTokens, 0));
      count(entries.reduce((sum, entry) => sum + entry.requests, 0));
      count(entries.reduce((sum, entry) => sum + _nullishCoalesce(entry.reasoningTokens, () => 0), 0));
      count(entries.reduce((sum, entry) => sum + _nullishCoalesce(entry.cacheReadTokens, () => 0), 0));
      number(entries.reduce((sum, entry) => sum + entry.cost, 0));
      for (const field of ["input_tokens", "output_tokens", "cached_tokens", "reasoning_tokens"])
        if (stats[field] != null) count(stats[field]);
      if (
        stats.cached_tokens != null &&
        stats.input_tokens != null &&
        count(stats.cached_tokens) > count(stats.input_tokens)
      )
        throw new TypeError("Invalid cached total");
      if (stats.requests != null) count(stats.requests, false);
      if (stats.charged_nano != null) number(stats.charged_nano, true);
      return {
        entries,
        models: modelsKnown ? models.size : null,
        saved: optionalNumber(stats.saved_nano, true),
        ttft: optionalNumber(stats.average_ttft_ms),
      };
    }
    const base = (ctx.settings.get("FLUENCE_API_URL") || "https://api.fluence.cloud/v1").replace(/\/+$/, "");
    const injected = ctx.__codexbarOptionalRequestTimeoutSeconds;
    const timeoutSeconds = typeof injected === "number" && Number.isFinite(injected) && injected > 0 ? injected : 4;
    async function request(path, parse, scope) {
      try {
        const response = await ctx.http.get(`${base}/${path}`, { timeoutSeconds });
        if (response.status !== 200)
          return {
            data: null,
            diagnostic:
              response.status === 403 && scope ? `Requires ${scope}` : `Request returned HTTP ${response.status}`,
          };
        try {
          return { data: parse(JSON.parse(response.bodyText)), diagnostic: "" };
        } catch (error) {
          void error;
          return { data: null, diagnostic: "Response was invalid" };
        }
      } catch (error) {
        const message =
          error && typeof error === "object" && "message" in error && typeof error.message === "string"
            ? error.message
            : String(error);
        const failure = error && typeof error === "object" ? error : null;
        const timedOut =
          _optionalChain([failure, "optionalAccess", (_) => _.transportClass]) === "timeout" ||
          _optionalChain([failure, "optionalAccess", (_2) => _2.transportCode]) === -1001 ||
          /timed out|-1001/i.test(message);
        return { data: null, diagnostic: timedOut ? "Request timed out" : "Request failed" };
      }
    }
    const [key, account, summary] = await Promise.all([
      request("key", keyPayload),
      request("account", accountPayload, "account:read"),
      request("usage/summary", summaryPayload, "usage:read"),
    ]);
    if (!key.data && !account.data && !summary.data)
      throw ctx.fail.apiFailure(`Fluence API error: ${key.diagnostic}; ${account.diagnostic}; ${summary.diagnostic}`);
    const currency = (value) => `$${value.toFixed(2)}`;
    const unavailable = (label, diagnostic) => ({
      label,
      value: "Unavailable right now",
      secondaryValue: diagnostic,
    });
    const details = [];
    const balanceRows = [];
    if (account.data) {
      balanceRows.push({ label: "Available", value: currency(account.data.balance) });
      for (const [label, field] of [
        ["Included (plan)", "plan_balance_nano"],
        ["Bonus", "bonus_balance_nano"],
        ["Paid", "paid_balance_nano"],
      ]) {
        const value = optionalNumber(account.data.data[field], true);
        if (value !== null && value > 0) balanceRows.push({ label, value: currency(value / 1e9) });
      }
    } else balanceRows.push(unavailable("Available", account.diagnostic));
    details.push({ title: "Balance", rows: balanceRows });
    const selectedPlan = _nullishCoalesce(
      _optionalChain([key, "access", (_3) => _3.data, "optionalAccess", (_4) => _4.plan]),
      () => _optionalChain([account, "access", (_5) => _5.data, "optionalAccess", (_6) => _6.plan]),
    );
    let primary = null;
    const keyRows = [];
    if (selectedPlan) {
      const percent = optionalNumber(selectedPlan.used_percent);
      if (percent !== null && percent <= 100) primary = { usedPercent: percent };
      const reset = typeof selectedPlan.resets_at === "string" ? new Date(selectedPlan.resets_at) : null;
      if (primary && reset && Number.isFinite(reset.getTime())) {
        primary.resetsAt = reset;
        const minutes = Math.ceil((reset.getTime() - now.getTime()) / 60000);
        if (minutes > 0) primary.windowMinutes = minutes;
      }
      if (
        typeof selectedPlan.id === "string" &&
        typeof selectedPlan.interval === "string" &&
        typeof selectedPlan.status === "string"
      )
        keyRows.push({ label: "Plan", value: `${selectedPlan.id} (${selectedPlan.interval}, ${selectedPlan.status})` });
      for (const [label, field] of [
        ["Included usage", "included_nano"],
        ["Spent this month", "spent_nano"],
        ["Left", "left_nano"],
      ]) {
        const value = optionalNumber(selectedPlan[field], true);
        if (value !== null) keyRows.push({ label, value: currency(value / 1e9) });
      }
      if (reset && Number.isFinite(reset.getTime()))
        keyRows.push({ label: "Resets", value: reset.toISOString().slice(0, 10) });
      if (percent !== null) keyRows.push({ label: "Plan used", value: `${percent}%` });
    } else if (
      _optionalChain([key, "access", (_7) => _7.data, "optionalAccess", (_8) => _8.data, "access", (_9) => _9.plan]) ===
      null
    )
      keyRows.push({ label: "Plan", value: "No plan" });
    if (key.data) {
      const data = key.data.data;
      const limit = optionalNumber(data.limit);
      const usage = optionalNumber(data.usage);
      const remaining = optionalNumber(data.limit_remaining);
      const used = limit !== null && remaining !== null ? limit - Math.min(limit, remaining) : usage;
      if (!primary && limit !== null && limit > 0 && used !== null)
        primary = { usedPercent: Math.min(100, Math.max(0, (used / limit) * 100)) };
      keyRows.push({
        label: "API key limit",
        value: limit !== null && limit > 0 ? currency(limit) : "No limit configured",
      });
      if (usage !== null) keyRows.push({ label: "API key used", value: currency(usage) });
      if (remaining !== null) keyRows.push({ label: "API key remaining", value: currency(remaining) });
      else if (limit !== null && limit > 0 && used !== null)
        keyRows.push({ label: "API key remaining", value: currency(Math.max(0, limit - used)) });
      if (typeof data.limit_reset === "string" && data.limit_reset.trim())
        keyRows.push({ label: "Reset window", value: data.limit_reset.trim() });
      if (key.data.rate) keyRows.push({ label: "Rate limit", value: key.data.rate });
    } else keyRows.push(unavailable("API key", key.diagnostic));
    details.push({ title: "Plan & key", rows: keyRows });
    let costUsage = null;
    let cost = null;
    if (summary.data) {
      const { entries, models, saved, ttft } = summary.data;
      const rows = [
        {
          label: "Tokens",
          value: String(entries.reduce((sum, entry) => sum + entry.inputTokens + entry.outputTokens, 0)),
        },
        { label: "Requests", value: String(entries.reduce((sum, entry) => sum + entry.requests, 0)) },
      ];
      if (models !== null) rows.push({ label: "Models", value: String(models) });
      if (saved !== null && saved > 0) rows.push({ label: "Cache saved", value: currency(saved / 1e9) });
      if (ttft !== null) rows.push({ label: "Avg TTFT", value: `${ttft} ms` });
      details.push({ title: "Usage (last 30 days)", rows });
      if (entries.length)
        costUsage = {
          currency: "USD",
          historyDays: 30,
          historyLabel: "Last 30 days (UTC)",
          windowEnd: entries[entries.length - 1].date,
          entries,
        };
      const weekStart = new Date(
        Date.UTC(now.getUTCFullYear(), now.getUTCMonth(), now.getUTCDate() - ((now.getUTCDay() + 6) % 7)),
      )
        .toISOString()
        .slice(0, 10);
      const monthStart = `${today.slice(0, 7)}-01`;
      const spendRows = [];
      let monthly = null;
      for (const [label, start] of [
        ["Today", today],
        ["This week", weekStart],
        ["This month", monthStart],
      ]) {
        // A rolling 30-day source cannot cover a full month on the 31st.
        if (start < cutoff || !entries.some((entry) => entry.date >= start)) continue;
        const value = entries.filter((entry) => entry.date >= start).reduce((sum, entry) => sum + entry.cost, 0);
        spendRows.push({ label, value: currency(value) });
        if (label === "This month") monthly = value;
      }
      if (spendRows.length)
        details.push({
          title: "Spend",
          rows: spendRows,
          chart: {
            kind: "bars",
            title: "Spend",
            unit: "USD",
            points: entries.map((entry) => ({ label: entry.date, value: entry.cost })),
          },
        });
      if (!primary && monthly !== null)
        cost = {
          used: monthly,
          limit: 0,
          currency: "USD",
          balance: _nullishCoalesce(
            _optionalChain([account, "access", (_10) => _10.data, "optionalAccess", (_11) => _11.balance]),
            () => null,
          ),
          period: "This month (Fluence)",
        };
    } else details.push({ title: "Usage (last 30 days)", rows: [unavailable("Last 30 days", summary.diagnostic)] });
    return {
      primary,
      cost,
      costUsage,
      details,
      identity: account.data ? { loginMethod: `Balance: ${currency(account.data.balance)}` } : null,
    };
  },
});
