defineProvider({
  id: "raycast",
  name: "Raycast",
  endpoints: ["https://backend.raycast.com"],
  auth: { type: "bearer", secret: "RAYCAST_OAUTH_ACCESS_TOKEN" },
  settings: [
    { key: "RAYCAST_OAUTH_ACCESS_TOKEN", title: "Raycast OAuth access token", type: "secure" },
    { key: "webTimeoutSeconds", title: "Web timeout", type: "plain" },
  ],
  capabilities: ["http-status"],
  async fetchUsage(ctx) {
    const timeoutRaw = Number(ctx.settings.get("webTimeoutSeconds") ?? "15");
    const timeoutSeconds = Number.isFinite(timeoutRaw) ? Math.min(30, Math.max(1, Math.round(timeoutRaw))) : 15;
    // The host injects Authorization: Bearer. Plugins may not set that header.
    const response = await ctx.http.get("https://backend.raycast.com/api/v1/ai/credits", {
      timeoutSeconds,
      headers: { Accept: "application/json" },
    });
    if (response.status === 401) {
      throw ctx.fail.authenticationExpired("Raycast sign-in expired. Sign in again in Settings → Providers → Raycast.");
    }
    if (response.status === 403) {
      throw ctx.fail.permissionDenied("Raycast denied access to AI credits for this account.");
    }
    if (response.status === 429) throw ctx.fail.rateLimited("Raycast credits requests are rate limited.");
    if (response.status >= 500) {
      throw ctx.fail.providerUnavailable(`Raycast credits API returned HTTP ${response.status}.`);
    }
    if (response.status !== 200) {
      throw ctx.fail.apiFailure(`Raycast credits API returned HTTP ${response.status}.`);
    }

    const fail = (field: string): never => {
      throw ctx.fail.parseFailure(`Invalid Raycast credits response: ${field}`);
    };
    const object = (value: unknown, field: string): Record<string, unknown> => {
      if (value === undefined || value === null) return {};
      if (typeof value !== "object" || Array.isArray(value)) return fail(field);
      return value as Record<string, unknown>;
    };
    const number = (value: unknown, field: string): number | undefined => {
      if (value === undefined || value === null) return undefined;
      if (typeof value === "boolean") return fail(field);
      if (typeof value === "number") {
        return Number.isFinite(value) ? value : fail(field);
      }
      if (typeof value !== "string") return fail(field);
      const trimmed = value.trim();
      if (trimmed === "") return fail(field);
      if (!/^[+-]?(?:\d+(?:\.\d*)?|\.\d+)(?:[eE][+-]?\d+)?$/.test(trimmed)) return fail(field);
      const parsed = Number(trimmed);
      return Number.isFinite(parsed) ? parsed : fail(field);
    };
    const text = (value: unknown): string | undefined =>
      typeof value === "string" ? value.trim() || undefined : undefined;
    // No thousands grouping. The meter footnote is this text, and a grouped number would not match the source amount.
    const amount = (value: number): string => {
      if (Number.isInteger(value)) return String(value);
      let text = value.toFixed(2);
      while (text.endsWith("0")) text = text.slice(0, -1);
      if (text.endsWith(".")) text = text.slice(0, -1);
      return text;
    };
    const planLabel = (tier: string | undefined): string | undefined => {
      switch (tier) {
        case "pro":
          return "Pro";
        case "pro_plus":
          return "Pro+";
        case "max":
          return "Max";
        default:
          return tier;
      }
    };

    let decoded: unknown;
    try {
      decoded = JSON.parse(response.bodyText);
    } catch (error) {
      void error;
      return fail("expected JSON");
    }
    const root = object(decoded, "expected an object");
    const remaining = number(root.remaining_balance_credits, "remaining_balance_credits");
    const total = number(root.total_balance_credits, "total_balance_credits");
    if (remaining === undefined && total === undefined) return fail("no credit amounts");
    if (remaining !== undefined && remaining < 0) return fail("remaining_balance_credits");
    if (total !== undefined && total < 0) return fail("total_balance_credits");

    let renewal: Date | undefined;
    if (root.next_credits_at !== undefined && root.next_credits_at !== null) {
      if (typeof root.next_credits_at !== "string") return fail("next_credits_at");
      try {
        renewal = ctx.date.iso(root.next_credits_at);
      } catch (error) {
        void error;
        return fail("next_credits_at");
      }
    }
    const funding = object(root.funding_subscription, "funding_subscription");
    const plan = planLabel(text(funding.tier));
    const rows: CodexBarDetailRow[] = [];
    if (remaining !== undefined) rows.push({ label: "Left", value: amount(remaining) });
    if (total !== undefined) rows.push({ label: "Total", value: amount(total) });
    // A positive total is one Credits meter. The balance lives in resetDescription, which the shared
    // card already prints under the bar. Left and Total rows stay only when that meter is absent,
    // so a zero allowance still has something to show.
    const meter = remaining !== undefined && total !== undefined && total > 0 ? { remaining, total } : undefined;

    return {
      primary: meter
        ? {
            usedPercent: ctx.pct(Math.max(0, meter.total - meter.remaining), meter.total),
            resetsAt: renewal,
            resetDescription: `${amount(meter.remaining)} / ${amount(meter.total)} credits left`,
          }
        : undefined,
      details: meter || !rows.length ? undefined : [{ title: "Credits", rows }],
      subscriptionRenewsAt: meter ? undefined : renewal,
      identity: plan ? { loginMethod: plan } : undefined,
      dataConfidence: "exact",
    };
  },
});
