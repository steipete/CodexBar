defineProvider({
  id: "sakana",
  name: "Sakana AI",
  endpoints: ["https://api.sakana.ai"],
  auth: { type: "bearer", secret: "CODEXBAR_SAKANA_API_KEY" },
  capabilities: ["http-status"],
  settings: [
    { key: "CODEXBAR_SAKANA_API_KEY", title: "API key", type: "secure" },
    { key: "OPTIONAL_USAGE", title: "Optional usage", type: "plain" },
  ],
  async fetchUsage(ctx) {
    const response = await ctx.http.get("https://api.sakana.ai/v1/usage", {
      headers: { Accept: "application/json" },
      timeoutSeconds: 15,
    });
    if (response.status === 401 || response.status === 403)
      throw ctx.fail.authenticationExpired(
        "Replace the Sakana API key in CodexBar Settings or update CODEXBAR_SAKANA_API_KEY.",
      );
    if (response.status === 429) throw ctx.fail.rateLimited("Sakana usage API rate limit reached.");
    if (response.status >= 500)
      throw ctx.fail.providerUnavailable(`Sakana usage API is unavailable (HTTP ${response.status}).`);
    if (response.status !== 200) throw ctx.fail.apiFailure(`Sakana usage API failed (HTTP ${response.status}).`);
    let quota;
    try {
      quota = JSON.parse(response.bodyText);
    } catch (error) {
      void error;
      throw ctx.fail.parseFailure("Sakana usage API returned invalid JSON.");
    }
    if (!quota || typeof quota !== "object" || Array.isArray(quota))
      throw ctx.fail.parseFailure("Sakana usage API returned a non-object response.");
    const billingMode = typeof quota.billing_mode === "string" ? quota.billing_mode : "unknown";
    const subscribed = billingMode === "subscription" || billingMode === "subscription_then_payasyougo";
    const plans = {
      subscription: "Subscription",
      subscription_then_payasyougo: "Subscription, then pay-as-you-go",
      payasyougo: "Pay-as-you-go",
      postpaid_invoice: "Postpaid invoice",
    };
    const plan = Object.prototype.hasOwnProperty.call(plans, billingMode) ? plans[billingMode] : undefined;
    const window = (value, windowMinutes, label) => {
      if (value === null || value === undefined) return undefined;
      if (typeof value !== "object" || Array.isArray(value))
        throw ctx.fail.parseFailure(`Sakana ${label} usage must be an object.`);
      const usedPercent = value.usage_percent;
      if (typeof usedPercent !== "number" || !Number.isFinite(usedPercent) || usedPercent < 0)
        throw ctx.fail.parseFailure(`Sakana ${label} usage percentage is invalid.`);
      return { usedPercent, windowMinutes, resetsAt: value.reset_at || undefined };
    };
    const details = [];
    const payg = quota.pay_as_you_go;
    if (ctx.settings.get("OPTIONAL_USAGE") !== "false" && payg !== null && payg !== undefined) {
      if (typeof payg !== "object" || Array.isArray(payg))
        throw ctx.fail.parseFailure("Sakana pay-as-you-go balance must be an object.");
      const microUSD = payg.available_amount_micro_usd;
      if (!Number.isSafeInteger(microUSD) || microUSD < 0)
        throw ctx.fail.parseFailure("Sakana pay-as-you-go balance is invalid.");
      const balance = microUSD / 1_000_000;
      details.push({
        title: "Extra usage",
        rows: [{ label: "Balance", value: ctx.format.currency(balance, "USD"), usageValue: balance }],
      });
    }
    return {
      primary: subscribed ? window(quota.window_usage, 300, "5-hour") : undefined,
      secondary: subscribed ? window(quota.weekly_usage, 10080, "weekly") : undefined,
      details,
      identity: plan ? { loginMethod: plan } : undefined,
      empty: !plan && details.length === 0,
    };
  },
});
