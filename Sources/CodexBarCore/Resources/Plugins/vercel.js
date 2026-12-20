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
    function timestamp(value) {
      if (typeof value !== "string" || !value.trim()) return fail();
      try {
        const date = ctx.date.iso(value);
        if (!Number.isFinite(date.getTime())) return fail();
        return date;
      } catch (error) {
        void error;
        return fail();
      }
    }
    const balance = money(data.balance);
    const spent = money(data.total_used);
    if (spent < 0) return fail();

    // Token Pass is a separate monthly allowance from AI Gateway credits. An absent or null
    // token_pass means the team has no active pass, so the existing balance view stays unchanged.
    let tokenPass;
    if (data.token_pass !== undefined && data.token_pass !== null) {
      const pass = data.token_pass;
      if (!record(pass)) return fail();
      const remaining = pass.remaining === null || pass.remaining === undefined ? null : credit(pass.remaining);
      const resetsAt = timestamp(pass.resets_at);
      let window = null;
      if (pass.window !== null && pass.window !== undefined) {
        const raw = pass.window;
        if (!record(raw)) return fail();
        const limit = credit(raw.limit);
        const used = credit(raw.used);
        // The 5-hour cadence is fixed; validate the documented timestamps without deriving it.
        if (raw.started_at !== null && raw.started_at !== undefined) timestamp(raw.started_at);
        const windowResetsAt = raw.resets_at === null || raw.resets_at === undefined ? null : timestamp(raw.resets_at);
        window = { limit, used, resetsAt: windowResetsAt };
      }
      tokenPass = { remaining, resetsAt, window };
    }

    const details = [
      {
        title: "Team credits",
        rows: [
          { label: "Available balance", value: ctx.format.usd(balance) },
          { label: "Lifetime spend", value: ctx.format.usd(spent) },
        ],
      },
    ];
    let primary;
    if (tokenPass) {
      const rows = [
        {
          label: "Remaining credit",
          value: tokenPass.remaining === null ? "Unavailable" : ctx.format.usd(tokenPass.remaining),
        },
        { label: "Monthly reset", value: ctx.format.monthDay(tokenPass.resetsAt) },
      ];
      if (tokenPass.window) {
        const window = tokenPass.window;
        const amounts = `${ctx.format.usd(window.used)} / ${ctx.format.usd(window.limit)}`;
        rows.push({ label: "5-hour window", value: amounts });
        if (window.limit > 0) {
          primary = {
            title: "Token Pass 5-hour",
            usedPercent: ctx.pct(window.used, window.limit),
            windowMinutes: 300,
            resetsAt: window.resetsAt === null ? undefined : window.resetsAt,
            resetDescription: window.resetsAt === null ? undefined : amounts,
          };
        }
      }
      details.push({ title: "Token Pass", rows });
    }
    const snapshot = {
      details,
      identity: { loginMethod: "API" },
      dataConfidence: "exact",
    };
    if (primary) snapshot.primary = primary;
    return snapshot;
  },
});
