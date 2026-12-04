defineProvider({
  id: "splitsignal",
  name: "SplitSignal",
  endpoints: ["https://consumer.splitsignal.ai"],
  auth: { type: "bearer", secret: "SPLITSIGNAL_API_KEY" },
  settings: [
    { key: "SPLITSIGNAL_API_KEY", title: "API key", type: "secure" },
    { key: "MESSAGES", title: "SplitSignal", type: "plain" },
  ],
  capabilities: ["http-status"],
  async fetchUsage(ctx) {
    const messages = JSON.parse(ctx.settings.get("MESSAGES") || "{}");
    const message = (key) => messages[key] || key;
    const response = await ctx.http.get("https://consumer.splitsignal.ai/api/balance");
    if (response.status === 401) throw ctx.fail.authenticationExpired(message("Check your SplitSignal API key in Settings."));
    if (response.status === 403) throw ctx.fail.permissionDenied(message("Check your SplitSignal API key in Settings."));
    if (response.status === 429)
      throw ctx.fail.rateLimited(message("SplitSignal is rate limiting requests. Try again later."));
    if (response.status >= 500)
      throw ctx.fail.providerUnavailable(message("SplitSignal request failed. Try refreshing later."));
    if (response.status !== 200)
      throw ctx.fail.apiFailure(message("SplitSignal request failed. Try refreshing later."));

    let payload;
    try {
      payload = JSON.parse(response.bodyText);
    } catch {
      throw ctx.fail.parseFailure(
        message("SplitSignal returned an unrecognized response. Update CodexBar and try again."),
      );
    }
    if (!payload || typeof payload !== "object" || Array.isArray(payload)) {
      throw ctx.fail.parseFailure(
        message("SplitSignal returned an unrecognized response. Update CodexBar and try again."),
      );
    }

    const remaining = Number(payload.balance_usd ?? 0);
    const limit = Number(payload.limit_usd ?? remaining);
    const used = Number(payload.used_usd ?? Math.max(0, limit - remaining));
    if (!Number.isFinite(remaining) || !Number.isFinite(limit) || !Number.isFinite(used)) {
      throw ctx.fail.parseFailure(
        message("SplitSignal returned an unrecognized response. Update CodexBar and try again."),
      );
    }

    return {
      primary:
        limit > 0
          ? {
              usedPercent: ctx.pct(used, limit),
              resetDescription: `${ctx.format.usd(used)} / ${ctx.format.usd(limit)}`,
            }
          : undefined,
      details: [
        {
          title: "Allowance",
          rows: [
            { label: "Remaining", value: ctx.format.usd(remaining) },
            { label: "Limit", value: ctx.format.usd(limit) },
            { label: "Used", value: ctx.format.usd(used) },
            ...(typeof payload.plan === "string" && payload.plan
              ? [{ label: "Plan", value: payload.plan }]
              : []),
          ],
        },
      ],
      dataConfidence: "exact",
    };
  },
});
