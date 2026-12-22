defineProvider({
  id: "ollama",
  name: "Ollama",
  endpoints: ["https://ollama.com"],
  auth: { type: "bearer", secret: "OLLAMA_API_KEY" },
  settings: [{ key: "OLLAMA_API_KEY", title: "Ollama API key", type: "secure" }],
  capabilities: ["http-status"],
  async fetchUsage(ctx) {
    const [response, recent] = await Promise.all([
      ctx.http.getWithOptional(
        "https://ollama.com/api/balance",
        "https://ollama.com/api/usage?range=30d&group_by=model",
        { optionalBudgetSeconds: 1 },
      ),
      ctx.http.get("https://ollama.com/api/usage?range=24h&group_by=model", { timeoutSeconds: 1 }).catch((error) => {
        if (error?.transportClass === "cancelled") throw error;
        return null;
      }),
    ]);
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
    // Activity is optional: an unavailable report must not hide the balance.
    for (const [activity, title] of [
      [response.optional, "Models (last 30 days)"],
      [recent, "Models (last 24 hours)"],
    ] as const) {
      try {
        if (activity && activity.status === 200) {
          const report = JSON.parse(activity.bodyText);
          const groups = report?.totals?.groups;
          if (Array.isArray(groups)) {
            function activityCost(value: number): string {
              if (value > 0 && value < 0.000001) return "<$0.000001";
              if (value >= 0.01 || value === 0) return `$${value.toFixed(2)}`;
              return `$${value.toFixed(6).replace(/0+$/, "")}`;
            }
            function compactCount(value: number): string {
              const scales = [
                { divisor: 1e12, suffix: "T" },
                { divisor: 1e9, suffix: "B" },
                { divisor: 1e6, suffix: "M" },
                { divisor: 1e3, suffix: "K" },
              ];
              for (const scale of scales) {
                if (value >= scale.divisor) {
                  const rounded = Math.round((value / scale.divisor) * 10) / 10;
                  if (rounded >= 1000 && scale.divisor < 1e12) return compactCount(scale.divisor * 1000);
                  return `${rounded}${scale.suffix}`;
                }
              }
              return String(value);
            }
            function tokenDetails(group: Record<string, unknown>): string | undefined {
              const parts: string[] = [];
              if (Number.isSafeInteger(group.input_tokens) && (group.input_tokens as number) >= 0)
                parts.push(`${compactCount(group.input_tokens as number)} input`);
              if (Number.isSafeInteger(group.cached_input_tokens) && (group.cached_input_tokens as number) >= 0)
                parts.push(`${compactCount(group.cached_input_tokens as number)} cached`);
              if (Number.isSafeInteger(group.output_tokens) && (group.output_tokens as number) >= 0)
                parts.push(`${compactCount(group.output_tokens as number)} output`);
              return parts.length ? parts.join(" · ") + " tokens" : undefined;
            }
            const modelRows: CodexBarDetailRow[] = [];
            for (const group of groups.slice(0, 10)) {
              if (
                !group ||
                typeof group.model !== "string" ||
                !group.model.trim() ||
                group.model.length > 120 ||
                !Number.isSafeInteger(group.request_count) ||
                group.request_count < 0
              )
                continue;
              const parts = [`${compactCount(group.request_count)} requests`];
              if (typeof group.usage_usd === "number" && Number.isFinite(group.usage_usd) && group.usage_usd >= 0)
                parts.push(activityCost(group.usage_usd));
              modelRows.push({ label: group.model, value: parts.join(" · "), secondaryValue: tokenDetails(group) });
            }
            const remainder = report.totals.remainder;
            if (remainder && Number.isSafeInteger(remainder.request_count) && remainder.request_count > 0) {
              const parts = [`${compactCount(remainder.request_count)} requests`];
              if (
                typeof remainder.usage_usd === "number" &&
                Number.isFinite(remainder.usage_usd) &&
                remainder.usage_usd >= 0
              )
                parts.push(activityCost(remainder.usage_usd));
              modelRows.push({
                label: "Other models",
                value: parts.join(" · "),
                secondaryValue: tokenDetails(remainder),
              });
            }
            if (modelRows.length) details.push({ title, rows: modelRows });
          }
          if (title === "Models (last 30 days)" && Array.isArray(report?.buckets)) {
            const points: Array<{ label: string; value: number }> = [];
            for (const bucket of report.buckets.slice(0, 31)) {
              if (
                typeof bucket?.from !== "string" ||
                !/^\d{4}-\d{2}-\d{2}T00:00:00Z$/.test(bucket.from) ||
                !Number.isSafeInteger(bucket.request_count) ||
                bucket.request_count < 0
              )
                continue;
              points.push({ label: bucket.from.slice(0, 10), value: bucket.request_count });
            }
            if (points.length)
              details.push({
                title: "Daily requests (UTC)",
                rows: [],
                chart: { kind: "bars", unit: "requests", points },
              });
          }
        }
      } catch (error) {
        if (error instanceof Error && error.name === "AbortError") throw error;
      }
    }
    return {
      primary,
      secondary,
      details: details.length ? details : undefined,
      identity: { loginMethod: "API key" },
    };
  },
});
