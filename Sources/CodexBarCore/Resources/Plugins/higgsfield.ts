defineProvider({
  id: "higgsfield",
  name: "Higgsfield",
  endpoints: ["https://fnf-api-gw.higgsfield.ai"],
  auth: { type: "bearer", secret: "ACCESS_TOKEN" },
  settings: [
    { key: "ACCESS_TOKEN", title: "Access token", type: "secure" },
    { key: "WORKSPACE_ID", title: "Workspace ID", type: "plain" },
    { key: "CYCLE_ALLOWANCE", title: "Monthly credits", type: "plain" },
    { key: "CYCLE_EXTRA", title: "Extra credits", type: "plain" },
    { key: "CYCLE_RESET", title: "Credit reset date", type: "plain" },
    { key: "MESSAGES", title: "Higgsfield", type: "plain" },
  ],
  capabilities: ["http-status"],
  async fetchUsage(ctx) {
    const messages: Record<string, string> = JSON.parse(ctx.settings.get("MESSAGES") || "{}");
    const message = (key: string): string => messages[key] || key;
    const signIn = message("Run higgsfield auth login and select a workspace with higgsfield workspace set <id>.");
    const workspace = ctx.settings.get("WORKSPACE_ID");
    if (!workspace || !/^[\da-f]{8}-(?:[\da-f]{4}-){3}[\da-f]{12}$/i.test(workspace))
      throw ctx.fail.missingCredential(signIn);

    const response = await ctx.http.get("https://fnf-api-gw.higgsfield.ai/fnf/developer/v2alpha/account/balance", {
      headers: { "hf-workspace-id": workspace },
    });
    if (response.status === 401) throw ctx.fail.authenticationExpired(signIn);
    if (response.status === 403) throw ctx.fail.permissionDenied(signIn);
    if (response.status === 429)
      throw ctx.fail.rateLimited(message("Higgsfield is rate limiting requests. Try again later."));
    if (response.status >= 500)
      throw ctx.fail.providerUnavailable(message("Higgsfield request failed. Try refreshing later."));
    if (response.status !== 200) throw ctx.fail.apiFailure(message("Higgsfield request failed. Try refreshing later."));

    const fail = (): never => {
      throw ctx.fail.parseFailure(
        message("Higgsfield returned an unrecognized response. Update CodexBar and try again."),
      );
    };
    let body;
    try {
      body = JSON.parse(response.bodyText);
    } catch (error) {
      void error;
      return fail();
    }
    if (!body || typeof body !== "object" || Array.isArray(body)) return fail();
    const credits = body.credits;
    if (typeof credits !== "number" || !Number.isFinite(credits) || credits < 0) return fail();
    const plan = typeof body.subscription_plan_type === "string" ? body.subscription_plan_type.trim() : "";
    const format = (amount: number) => ctx.format.number(amount, { maximumFractionDigits: 6 });
    const rows = [{ label: "Balance", value: format(credits) }];
    // Only the balance comes from Higgsfield. Never treat purchased credits as subscription allowance.
    const allowance = Number(ctx.settings.get("CYCLE_ALLOWANCE") || NaN);
    const extra = Number(ctx.settings.get("CYCLE_EXTRA") || NaN);
    const reset = Number(ctx.settings.get("CYCLE_RESET") || NaN);
    // Allow for binary rounding at a full fractional allowance (e.g. 0.4 - 0.1).
    const planBalance = credits - extra;
    let primary: CodexBarRateWindow | undefined;
    if (
      Number.isFinite(allowance) &&
      allowance > 0 &&
      Number.isFinite(extra) &&
      extra >= 0 &&
      planBalance >= 0 &&
      planBalance - allowance <= Number.EPSILON * credits &&
      Number.isFinite(reset) &&
      reset * 1000 > ctx.date.now().getTime()
    ) {
      const remaining = Math.min(planBalance, allowance);
      primary = {
        title: message("Estimated plan credits"),
        usedPercent: (1 - remaining / allowance) * 100,
        quotaLimit: allowance,
        quotaUnit: "credits",
        resetsAt: ctx.date.unixSeconds(reset),
      };
      rows.push({ label: message("Plan credits"), value: format(remaining) + " / " + format(allowance) });
      if (extra > 0) rows.push({ label: message("Extra credits"), value: format(extra) });
    }
    return {
      primary,
      details: [{ title: "Credits", rows }],
      identity: plan ? { loginMethod: plan } : undefined,
      dataConfidence: primary ? "estimated" : "exact",
    };
  },
});
