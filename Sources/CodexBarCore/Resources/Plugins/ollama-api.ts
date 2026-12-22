defineProvider({
  id: "ollama",
  name: "Ollama",
  endpoints: ["https://ollama.com"],
  auth: { type: "bearer", secret: "OLLAMA_API_KEY" },
  settings: [
    { key: "OLLAMA_API_KEY", title: "Ollama API key", type: "secure" },
    { key: "OPTIONAL_USAGE", title: "Usage", type: "plain" },
  ],
  capabilities: ["http-status"],
  async fetchUsage(ctx) {
    const balanceURL = "https://ollama.com/api/balance";
    const usageURL = "https://ollama.com/api/usage";
    const [response, recent] =
      ctx.settings.get("OPTIONAL_USAGE") === "true"
        ? await Promise.all([
            ctx.http.getWithOptional(balanceURL, `${usageURL}?range=30d&group_by=model`, { optionalBudgetSeconds: 1 }),
            ctx.http.get(`${usageURL}?range=24h&group_by=model`, { timeoutSeconds: 1 }).catch(() => null),
          ])
        : ([{ ...(await ctx.http.get(balanceURL)), optional: null }, null] as const);
    const message = `Ollama returned HTTP ${response.status}.`;
    if (response.status === 401 || response.status === 403)
      throw ctx.fail.authenticationExpired("Ollama API key is invalid or expired.");
    if (response.status === 429) throw ctx.fail.rateLimited(message);
    if (response.status >= 500) throw ctx.fail.providerUnavailable(message);
    if (response.status !== 200) throw ctx.fail.apiFailure(message);
    function fail(): never {
      throw ctx.fail.parseFailure("Ollama returned an unrecognized credit balance response.");
    }
    let data;
    try {
      data = JSON.parse(response.bodyText);
    } catch (error) {
      void error;
      return fail();
    }
    if (!data || typeof data !== "object" || Array.isArray(data)) return fail();
    function amount(value: unknown): number {
      if (typeof value === "string" && /^-?\d+(?:\.\d+)?$/.test(value.trim())) value = Number(value);
      if (typeof value !== "number" || !Number.isFinite(value)) return fail();
      return value;
    }
    function resetDate(value: unknown): string | undefined {
      if (value == null) return;
      if (
        typeof value !== "string" ||
        !/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?(?:Z|[+-]\d{2}:\d{2})$/.test(value)
      )
        return fail();
      const date = new Date(value);
      const [year, month, day] = value.slice(0, 10).split("-").map(Number);
      if (!Number.isFinite(date.getTime()) || day > new Date(Date.UTC(year, month, 0)).getUTCDate()) return fail();
      return date.toISOString();
    }
    function legacyWindow(value: unknown, windowMinutes: number): CodexBarRateWindow | undefined {
      if (value == null) return;
      if (typeof value !== "object" || Array.isArray(value)) return fail();
      const entry = value as Record<string, unknown>;
      const remaining = amount(entry.remaining_percent);
      if (remaining < 0 || remaining > 100) return fail();
      return { usedPercent: 100 - remaining, windowMinutes, resetsAt: resetDate(entry.resets_at) };
    }
    const rows: CodexBarDetailRow[] = [];
    if (data.purchased != null) {
      rows.push({ label: "Credit balance", value: ctx.format.usd(amount(data.purchased.balance_usd)) });
    }
    const included = data.included;
    let primary: CodexBarRateWindow | undefined;
    let secondary: CodexBarRateWindow | undefined;
    if (included?.session != null || included?.weekly != null) {
      primary = legacyWindow(included.session, 300);
      secondary = legacyWindow(included.weekly, 10080);
    } else if (included != null) {
      const allowance = amount(included.allowance_usd);
      const balance = amount(included.balance_usd);
      if (allowance < 0) return fail();
      const used = Math.max(0, allowance - balance);
      if (!Number.isFinite(used)) return fail();
      rows.push({ label: "Monthly credits used", value: ctx.format.usd(used) });
      const period = included.period;
      if (period != null && (typeof period !== "object" || Array.isArray(period))) return fail();
      const resetsAt = resetDate(period?.until);
      // Match the cookie path's monthly classification and calendar-based pace.
      if (allowance > 0)
        primary = { usedPercent: Math.min(100, (used / allowance) * 100), windowMinutes: 43200, resetsAt };
    }
    if (!rows.length && !primary && !secondary) return fail();
    const details: CodexBarDetailSection[] = rows.length ? [{ title: "Credits", rows }] : [];

    function count(value: unknown): value is number {
      return typeof value === "number" && Number.isSafeInteger(value) && value >= 0;
    }
    const units = ["", "K", "M", "B", "T"];
    function compact(value: number): string {
      let scale = 0;
      while (value >= 999.95 && scale < units.length - 1) {
        value /= 1000;
        scale++;
      }
      return Math.round(value * 10) / 10 + units[scale];
    }
    function modelRow(label: string, group: Record<string, unknown>): CodexBarDetailRow | undefined {
      if (!count(group?.request_count) || !group.request_count) return;
      let value = group.request_count === 1 ? "1 request" : `${compact(group.request_count)} requests`;
      const cost = group.usage_usd;
      if (typeof cost === "number" && Number.isFinite(cost) && cost >= 0) {
        const usd =
          cost === 0 || cost >= 0.01
            ? `$${cost.toFixed(2)}`
            : cost < 0.000001
              ? "<$0.000001"
              : `$${cost.toFixed(6).replace(/0+$/, "")}`;
        value += ` · ${usd}`;
      }
      const tokens = [];
      if (count(group.input_tokens)) tokens.push(`${compact(group.input_tokens)} in`);
      if (count(group.cached_input_tokens)) tokens.push(`${compact(group.cached_input_tokens)} cached`);
      if (count(group.output_tokens)) tokens.push(`${compact(group.output_tokens)} out`);
      return { label, value, secondaryValue: tokens.length ? tokens.join(" · ") : undefined };
    }

    function addActivity(activity: CodexBarHTTPTextResponse | null, range: "24h" | "30d") {
      if (activity?.status !== 200) return;
      let report;
      try {
        report = JSON.parse(activity.bodyText);
      } catch (error) {
        void error;
        return;
      }
      if (
        !report ||
        (report.range != null && report.range !== range) ||
        (report.scope != null && report.scope !== "self") ||
        (report.group_by != null && report.group_by !== "model")
      )
        return;
      const groups = report.totals?.groups;
      if (Array.isArray(groups)) {
        const modelRows: CodexBarDetailRow[] = [];
        for (const group of groups.slice(0, 10)) {
          // Model IDs must not alias the wallet's "Credit balance" row or inject CLI controls.
          if (typeof group?.model !== "string" || !/^[a-zA-Z0-9._:/-]{1,120}$/.test(group.model)) continue;
          const row = modelRow(group.model, group);
          if (row) modelRows.push(row);
        }
        const remainder = modelRow("Other models", report.totals.remainder);
        if (remainder) modelRows.push(remainder);
        if (modelRows.length)
          details.push({
            title: range === "24h" ? "Models (last 24 hours)" : "Models (last 30 days)",
            rows: modelRows,
          });
      }
      if (
        range !== "30d" ||
        !Array.isArray(report.buckets) ||
        (report.granularity != null && report.granularity !== "day")
      )
        return;
      const points = [];
      for (const bucket of report.buckets.slice(0, 31)) {
        if (
          typeof bucket?.from !== "string" ||
          !/^\d{4}-\d{2}-\d{2}T00:00:00Z$/.test(bucket.from) ||
          !count(bucket.request_count)
        )
          continue;
        const date = new Date(bucket.from);
        if (Number.isFinite(date.getTime()) && date.toISOString().slice(0, 10) === bucket.from.slice(0, 10))
          points.push({ label: bucket.from.slice(0, 10), value: bucket.request_count });
      }
      if (points.length)
        details.push({ title: "Daily requests (UTC)", rows: [], chart: { kind: "bars", unit: "requests", points } });
    }
    addActivity(recent, "24h");
    addActivity(response.optional, "30d");
    return {
      primary,
      secondary,
      details: details.length ? details : undefined,
      identity: { loginMethod: "API key" },
    };
  },
});
