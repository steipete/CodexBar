defineProvider({
  id: "googleaiultra",
  name: "Google AI Ultra",
  capabilities: ["http-status"],
  endpoints: ["https://generativelanguage.googleapis.com"],
  auth: { type: "bearer", secret: "GOOGLE_AI_ULTRA_ACCESS_TOKEN" },
  settings: [
    { key: "GOOGLE_AI_ULTRA_ACCESS_TOKEN", title: "Access token", type: "secure" },
    { key: "ACCOUNT_EMAIL", title: "Account email", type: "plain" },
    { key: "TOKEN_SOURCE", title: "Token source", type: "plain" },
  ],
  async fetchUsage(ctx) {
    // The monthly Google AI Ultra allowance for coding agents is one pool per Google account, shared by every
    // eligible app and model. Hermes Agent reads the same endpoint for its /usage block.
    const response = await ctx.http.get("https://generativelanguage.googleapis.com/v1alpha:getUsagePerUserQuota", {
      timeoutSeconds: 15,
    });
    if (response.status === 401) {
      // An override token wins over the Hermes sign-in, so renewing that sign-in would not change the request.
      throw ctx.fail.authenticationExpired(
        ctx.settings.get("TOKEN_SOURCE") === "env"
          ? "Google rejected GOOGLE_AI_ULTRA_ACCESS_TOKEN. Export a fresh token, or unset it to use the Hermes Agent sign-in."
          : "Google rejected the access token. Run `hermes auth refresh google-ai-ultra` so Hermes Agent renews it.",
      );
    }
    if (response.status === 403) {
      throw ctx.fail.permissionDenied(
        "Google denied access to the Google AI Ultra allowance. Check that the signed-in account has Google AI Ultra.",
      );
    }
    if (response.status === 429) throw ctx.fail.rateLimited("Google is rate limiting allowance requests.");
    if (response.status >= 500) throw ctx.fail.providerUnavailable(`Google API error: HTTP ${response.status}`);
    if (response.status !== 200) throw ctx.fail.apiFailure(`Google API error: HTTP ${response.status}`);

    const fail = (field: string): never => {
      throw ctx.fail.parseFailure(`Invalid Google AI Ultra allowance response: ${field}`);
    };
    // Percentages are clamped to 0...100 and rounded to one decimal, as Hermes Agent does.
    const percent = (value: unknown): number | undefined =>
      typeof value === "number" && Number.isFinite(value)
        ? Math.round(Math.min(100, Math.max(0, value)) * 10) / 10
        : undefined;
    let decoded: unknown;
    try {
      decoded = JSON.parse(response.bodyText);
    } catch (error) {
      void error;
      return fail("expected JSON");
    }
    if (typeof decoded !== "object" || decoded === null || Array.isArray(decoded)) return fail("expected an object");
    const root = decoded as Record<string, unknown>;
    const remaining = percent(root.remainingPercentage);
    if (remaining === undefined) return fail("remainingPercentage");
    const used = Math.round((100 - remaining) * 10) / 10;

    // A reset time without a zone, or one that already passed, is left out rather than guessed.
    let resetsAt: Date | null = null;
    if (typeof root.resetTime === "string" && /(?:Z|[+-]\d{2}:?\d{2})$/i.test(root.resetTime.trim())) {
      try {
        const parsed = ctx.date.iso(root.resetTime.trim());
        if (parsed.getTime() > ctx.date.now().getTime()) resetsAt = parsed;
      } catch (error) {
        void error;
      }
    }

    // The allowance runs for one month up to the reset; without a usable reset time, assume 30 days.
    let windowMinutes = 30 * 24 * 60;
    if (resetsAt) {
      const minutes = Math.trunc((resetsAt.getTime() - ctx.date.addMonths(resetsAt, -1, "UTC").getTime()) / 60000);
      if (minutes >= 28 * 24 * 60 && minutes <= 31 * 24 * 60) windowMinutes = minutes;
    }

    // Each model's share of the usage so far. Shares describe the split of what was used; they are not
    // per-model limits.
    const shares: [string, number][] = [];
    if (used > 0 && Array.isArray(root.modelUsages)) {
      for (const item of root.modelUsages) {
        if (typeof item !== "object" || item === null || Array.isArray(item)) continue;
        const usage = item as Record<string, unknown>;
        const model = usage.modelId;
        const share = percent(usage.usedPercentage);
        if (typeof model !== "string" || !/^[A-Za-z0-9._/-]{1,160}$/.test(model) || !share) continue;
        shares.push([model, share]);
      }
      shares.sort((left, right) => right[1] - left[1]);
    }

    const email = (ctx.settings.get("ACCOUNT_EMAIL") || "").trim();
    return {
      primary: { title: "Monthly allowance", usedPercent: used, windowMinutes, resetsAt },
      details:
        shares.length > 0
          ? [
              {
                title: "Share of usage by model",
                rows: shares.map(([model, share]) => ({
                  label: model,
                  value: `${ctx.format.number(share, { maximumFractionDigits: 1 })}%`,
                })),
              },
            ]
          : undefined,
      // The endpoint reports no plan name, so only the signed-in account is shown.
      identity: email ? { email } : undefined,
      dataConfidence: "exact",
    };
  },
});
