defineProvider({
  id: "morse",
  name: "Morse",
  endpoints: ["https://inference.trymorse.ai"],
  auth: { type: "bearer", secret: "MORSE_API_KEY" },
  settings: [
    { key: "MORSE_API_KEY", title: "API key", type: "secure" },
    { key: "MESSAGES", title: "Morse", type: "plain" },
  ],
  capabilities: ["http-status"],
  async fetchUsage(ctx) {
    const messages: Record<string, string> = JSON.parse(ctx.settings.get("MESSAGES") || "{}");
    const message = (key: string): string => messages[key] || key;
    const response = await ctx.http.get("https://inference.trymorse.ai/v1/key");
    if (response.status === 401) throw ctx.fail.authenticationExpired(message("Check your API key in Settings."));
    if (response.status === 403) throw ctx.fail.permissionDenied(message("Check your API key in Settings."));
    if (response.status === 429)
      throw ctx.fail.rateLimited(message("Morse is rate limiting requests. Try again later."));
    if (response.status >= 500)
      throw ctx.fail.providerUnavailable(message("Morse request failed. Try refreshing later."));
    if (response.status !== 200) throw ctx.fail.apiFailure(message("Morse request failed. Try refreshing later."));
    const fail = (): never => {
      throw ctx.fail.parseFailure(message("Morse returned an unrecognized response. Update CodexBar and try again."));
    };
    const record = (value: unknown): Record<string, unknown> | undefined =>
      value && typeof value === "object" && !Array.isArray(value) ? (value as Record<string, unknown>) : undefined;
    let decoded: unknown;
    try {
      decoded = JSON.parse(response.bodyText);
    } catch (error) {
      void error;
      return fail();
    }
    const key = record(decoded);
    if (!key) return fail();
    // Money fields are integer micro-dollars (1 USD = 1,000,000); the credit fields are display copies.
    const dollars = (value: unknown): number =>
      typeof value === "number" && Number.isSafeInteger(value) && value >= 0 ? value / 1000000 : fail();
    const optionalDollars = (value: unknown): number | undefined =>
      value === undefined || value === null ? undefined : dollars(value);
    // A key without a spend limit reads the account balance; a key with one reads only its own remaining spend.
    const balance = optionalDollars(record(key.account)?.balance_micros);
    const spendLimit =
      key.spend_limit === undefined || key.spend_limit === null ? undefined : (record(key.spend_limit) ?? fail());
    let keyLimit: { limit: number; spent: number; remaining: number; resetsAt?: Date } | undefined;
    if (spendLimit) {
      const limit = dollars(spendLimit.limit_micros);
      const spent = dollars(spendLimit.spent_micros);
      const remaining = optionalDollars(record(key.spend_remaining)?.micros) ?? Math.max(0, limit - spent);
      const resetsAt =
        spendLimit.reset !== "never" && typeof spendLimit.resets_at === "string"
          ? new Date(spendLimit.resets_at)
          : undefined;
      keyLimit = {
        limit,
        spent,
        remaining,
        resetsAt: resetsAt && Number.isFinite(resetsAt.getTime()) ? resetsAt : undefined,
      };
    }
    if (balance === undefined && !keyLimit) return fail();
    return {
      primary:
        keyLimit && keyLimit.limit > 0
          ? {
              usedPercent: ctx.pct(keyLimit.spent, keyLimit.limit),
              resetsAt: keyLimit.resetsAt,
              resetDescription: `${ctx.format.usd(keyLimit.spent)} / ${ctx.format.usd(keyLimit.limit)}`,
            }
          : undefined,
      details: [
        {
          title: "Credits",
          rows: [
            ...(balance !== undefined ? [{ label: "Balance", value: ctx.format.usd(balance) }] : []),
            ...(keyLimit
              ? [
                  { label: "Remaining", value: ctx.format.usd(keyLimit.remaining) },
                  { label: "Limit", value: ctx.format.usd(keyLimit.limit) },
                ]
              : []),
          ],
        },
      ],
      dataConfidence: "exact",
    };
  },
});
