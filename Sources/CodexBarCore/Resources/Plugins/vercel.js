defineProvider({
  id: "vercel",
  name: "Vercel AI Gateway",
  endpoints: ["https://ai-gateway.vercel.sh"],
  auth: { type: "bearer", secret: "AI_GATEWAY_API_KEY" },
  settings: [{ key: "AI_GATEWAY_API_KEY", title: "AI Gateway API key", type: "secure" }],
  capabilities: ["http-status"],
  async fetchUsage(ctx) {
    const response = await ctx.http.get("https://ai-gateway.vercel.sh/v1/credits");
    const message = `Vercel AI Gateway returned HTTP ${response.status}.`;
    if (response.status === 401) throw ctx.fail.authenticationExpired(message);
    if (response.status === 403) {
      throw ctx.fail.permissionDenied(`${message} Use a team AI Gateway API key to read credits and Token Pass usage.`);
    }
    if (response.status === 429) {
      const delay = Number(response.headers["retry-after"] ?? 1);
      throw ctx.fail.rateLimited(message, {
        retryAfterSeconds: Number.isFinite(delay) && delay >= 0 ? Math.min(delay, 10) : 1,
      });
    }
    if (response.status >= 500) throw ctx.fail.providerUnavailable(message);
    if (response.status !== 200) throw ctx.fail.apiFailure(message);
    function fail() {
      throw ctx.fail.parseFailure("Vercel AI Gateway returned an unrecognized credits response.");
    }
    function record(value) {
      return value !== null && typeof value === "object" && !Array.isArray(value);
    }
    let data;
    try {
      data = JSON.parse(response.bodyText);
    } catch {
      return fail();
    }
    if (!record(data)) return fail();
    function money(value) {
      if (typeof value !== "string" || !/^-?\d+(?:\.\d+)?$/.test(value)) return fail();
      const amount = Number(value);
      if (!Number.isFinite(amount)) return fail();
      return amount;
    }
    function credit(value) {
      const amount = money(value);
      if (amount < 0) return fail();
      return amount;
    }
    function optionalCredit(value) {
      if (typeof value !== "string" || !/^\d+(?:\.\d+)?$/.test(value)) return null;
      const amount = Number(value);
      if (!Number.isFinite(amount) || amount < 0) return null;
      return amount;
    }
    function timestamp(value) {
      if (
        typeof value !== "string" ||
        !/^\d{4}-\d\d-\d\dT(?:[01]\d|2[0-3]):[0-5]\d:[0-5]\d(?:\.\d+)?(?:Z|[+-]\d\d:\d\d)$/.test(value)
      ) {
        return fail();
      }
      try {
        // Date can roll February 30 into March. Check the calendar day before applying the offset.
        const day = value.slice(0, 10);
        const midnight = ctx.date.iso(day + "T00:00:00Z");
        if (midnight.toISOString().slice(0, 10) !== day) return fail();
        return ctx.date.iso(value);
      } catch {
        return fail();
      }
    }
    const balance = money(data.balance);
    const spent = credit(data.total_used);
    const details = [
      {
        title: "Team credits",
        rows: [
          { label: "Available balance", value: ctx.format.usd(balance) },
          { label: "Lifetime spend", value: ctx.format.usd(spent) },
        ],
      },
    ];
    const snapshot = { details, identity: { loginMethod: "API" }, dataConfidence: "exact" };
    const pass = data.token_pass;
    if (pass == null) return snapshot;
    if (!record(pass)) return fail();
    const grantedPresent = pass.granted != null;
    const granted = grantedPresent ? optionalCredit(pass.granted) : null;
    const remaining = pass.remaining == null ? null : credit(pass.remaining);
    const monthlyUsed = granted != null && remaining != null ? Math.max(0, granted - remaining) : null;
    const monthlyReset = timestamp(pass.resets_at);
    const monthlyAmounts = monthlyUsed == null ? null : `${ctx.format.usd(monthlyUsed)} / ${ctx.format.usd(granted)}`;
    const rows = [{ label: "Remaining credit", value: remaining == null ? "Unavailable" : ctx.format.usd(remaining) }];
    if (grantedPresent) {
      rows.push({ label: "Monthly usage", value: monthlyAmounts ?? "Unavailable" });
    }
    rows.push({ label: "Monthly reset", value: ctx.format.monthDay(monthlyReset) });
    details.push({ title: "Token Pass", rows });
    if (monthlyAmounts != null && granted > 0) {
      snapshot.extraWindows = [
        {
          id: "token-pass-monthly",
          title: "Token Pass monthly",
          window: {
            usedPercent: ctx.pct(monthlyUsed, granted),
            resetsAt: monthlyReset,
            resetDescription: monthlyAmounts,
          },
        },
      ];
    }

    const window = pass.window;
    if (window == null) return snapshot;
    if (!record(window)) return fail();
    const limit = credit(window.limit);
    const used = credit(window.used);
    if (window.started_at != null) timestamp(window.started_at);
    const windowReset = window.resets_at == null ? undefined : timestamp(window.resets_at);
    const amounts = `${ctx.format.usd(used)} / ${ctx.format.usd(limit)}`;
    rows.push({ label: "5-hour window", value: amounts });
    if (limit > 0) {
      const monthlyLimited = remaining != null && remaining < limit && remaining <= Math.max(0, limit - used);
      snapshot.primary = {
        title: "Token Pass 5-hour",
        usedPercent: ctx.pct(monthlyLimited ? limit - remaining : used, limit),
        windowMinutes: 300,
        resetsAt: monthlyLimited ? monthlyReset : windowReset,
        resetDescription: !monthlyLimited && windowReset ? amounts : undefined,
      };
    }
    return snapshot;
  },
});
