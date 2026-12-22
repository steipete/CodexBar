defineProvider({
  id: "omppass",
  name: "OMP Pass",
  endpoints: ["https://cloud.stencil.so"],
  auth: { type: "bearer", secret: "STENCIL_API_KEY" },
  settings: [
    { key: "STENCIL_API_KEY", title: "API key", type: "secure" },
    { key: "MESSAGES", title: "OMP Pass", type: "plain" },
  ],
  capabilities: ["http-status"],
  async fetchUsage(ctx) {
    const messages: Record<string, string> = JSON.parse(ctx.settings.get("MESSAGES") || "{}");
    const message = (key: string): string => messages[key] || key;
    const response = await ctx.http.get("https://cloud.stencil.so/v1/usage");
    if (response.status === 401) throw ctx.fail.authenticationExpired(message("Check your API key in Settings."));
    if (response.status === 403) throw ctx.fail.permissionDenied(message("Check your API key in Settings."));
    if (response.status === 429)
      throw ctx.fail.rateLimited(message("OMP Pass is rate limiting requests. Try again later."));
    if (response.status >= 500)
      throw ctx.fail.providerUnavailable(message("OMP Pass request failed. Try refreshing later."));
    if (response.status !== 200) throw ctx.fail.apiFailure(message("OMP Pass request failed. Try refreshing later."));

    const fail = (): never => {
      throw ctx.fail.parseFailure(
        message("OMP Pass returned an unrecognized response. Update CodexBar and try again."),
      );
    };
    const object = (value: unknown): Record<string, unknown> =>
      value && typeof value === "object" && !Array.isArray(value) ? (value as Record<string, unknown>) : fail();
    // Timestamps are Unix seconds.
    const date = (value: unknown): Date | undefined => {
      if (value === undefined || value === null) return undefined;
      if (typeof value !== "number" || !Number.isFinite(value)) return fail();
      return value > 0 ? new Date(value * 1000) : undefined;
    };

    let parsed: unknown;
    try {
      parsed = JSON.parse(response.bodyText);
    } catch (error) {
      void error;
      return fail();
    }
    const body = object(parsed);
    const plan = object(body.plan);
    if (plan.status === "none") throw ctx.fail.apiFailure(message("No active OMP Pass on this account."));

    const available = object(body.resets ?? {}).available;
    const resets = typeof available === "number" && Number.isSafeInteger(available) && available > 0 ? available : 0;
    const windows = object(body.windows ?? {});
    const rateWindow = (name: string, windowMinutes: number): CodexBarRateWindow | undefined => {
      const value = windows[name];
      if (value === undefined || value === null) return undefined;
      const { usedFraction, resetsAt } = object(value);
      if (typeof usedFraction !== "number" || !Number.isFinite(usedFraction) || usedFraction < 0) return fail();
      const current = { usedPercent: usedFraction * 100, windowMinutes, resetsAt: date(resetsAt) };
      if (typeof body.workspaceId !== "string") return current;

      // Cloud can report an active window as 0 with no reset time for hours, then restore it. Only its reset time
      // or a spent reset credit really clears a window, so keep the last reading until one of those happens.
      const key = JSON.stringify([body.workspaceId, plan.name, name]);
      if (current.resetsAt) {
        ctx.cache.set(key, { usedPercent: current.usedPercent, resetsAt, resets }, 86400);
        return current;
      }
      const last = ctx.cache.get<{ usedPercent: number; resetsAt: number; resets: number }>(key);
      if (!last || usedFraction > 0) return current;
      if (resets < last.resets || last.resetsAt * 1000 <= ctx.date.now().getTime()) {
        ctx.cache.set(key, null, 1);
        return current;
      }
      ctx.cache.set(key, last, 86400);
      return { usedPercent: last.usedPercent, windowMinutes, resetsAt: date(last.resetsAt) };
    };
    const primary = rateWindow("rolling5h", 5 * 60);
    const secondary = rateWindow("weekly7d", 7 * 24 * 60);
    // Unmetered accounts may omit both windows.
    if (!primary && !secondary && plan.exempt !== true) return fail();

    return {
      primary,
      secondary,
      identity: { loginMethod: typeof plan.name === "string" ? plan.name : "OMP Pass" },
      subscriptionRenewsAt: plan.status === "active" ? date(plan.periodEnd) : undefined,
      details:
        resets > 0 ? [{ rows: [{ label: "Limit Reset Credits", value: ctx.format.number(resets) }] }] : undefined,
      dataConfidence: "exact",
    };
  },
});
