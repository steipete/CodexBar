function _optionalChain(ops) {
  let lastAccessLHS = undefined;
  let value = ops[0];
  let i = 1;
  while (i < ops.length) {
    const op = ops[i];
    const fn = ops[i + 1];
    i += 2;
    if ((op === "optionalAccess" || op === "optionalCall") && value == null) {
      return undefined;
    }
    if (op === "access" || op === "optionalAccess") {
      lastAccessLHS = value;
      value = fn(value);
    } else if (op === "call" || op === "optionalCall") {
      value = fn((...args) => value.call(lastAccessLHS, ...args));
      lastAccessLHS = undefined;
    }
  }
  return value;
}
defineProvider({
  id: "uncensoredlabs",
  name: "UncensoredLabs",
  endpoints: ["https://uncensoredlabs.dev"],
  auth: { type: "bearer", secret: "UNCENSOREDLABS_API_KEY" },
  settings: [
    { key: "UNCENSOREDLABS_API_KEY", title: "API key", type: "secure" },
    { key: "MESSAGES", title: "UncensoredLabs", type: "plain" },
  ],
  capabilities: ["http-status"],
  async fetchUsage(ctx) {
    const messages = JSON.parse(ctx.settings.get("MESSAGES") || "{}");
    const message = (key) => messages[key] || key;
    const response = await ctx.http.get("https://uncensoredlabs.dev/v1/key");
    if (response.status === 401) throw ctx.fail.authenticationExpired(message("Check your API key in Settings."));
    if (response.status === 403) throw ctx.fail.permissionDenied(message("Check your API key in Settings."));
    if (response.status === 429)
      throw ctx.fail.rateLimited(message("UncensoredLabs is rate limiting requests. Try again later."));
    if (response.status >= 500)
      throw ctx.fail.providerUnavailable(message("UncensoredLabs request failed. Try refreshing later."));
    if (response.status !== 200)
      throw ctx.fail.apiFailure(message("UncensoredLabs request failed. Try refreshing later."));
    const fail = () => {
      throw ctx.fail.parseFailure(
        message("UncensoredLabs returned an unrecognized response. Update CodexBar and try again."),
      );
    };
    const record = (value) => (value && typeof value === "object" && !Array.isArray(value) ? value : undefined);
    let decoded;
    try {
      decoded = JSON.parse(response.bodyText);
    } catch (error) {
      void error;
      return fail();
    }
    const data = record(_optionalChain([record, "call", (_) => _(decoded), "optionalAccess", (_2) => _2.data]));
    if (!data) return fail();
    // Money fields are integer nanodollar strings (1 USD = 1,000,000,000); float *_usd fields are display copies.
    const nanoDollars = (value) => {
      if (typeof value !== "string" || !/^\d+$/.test(value)) return fail();
      const nano = Number(value);
      return Number.isSafeInteger(nano) && nano >= 0 ? nano / 1000000000 : fail();
    };
    const optionalNanoDollars = (value) => (value === null ? undefined : nanoDollars(value));
    nanoDollars(data.balance_nano);
    const available = nanoDollars(data.available_nano);
    const reserved = nanoDollars(data.reserved_nano);
    const spent = nanoDollars(data.spent_nano);
    const limit = optionalNanoDollars(data.spend_limit_nano);
    const remaining = optionalNanoDollars(data.remaining_spend_limit_nano);
    if ((limit === undefined) !== (remaining === undefined)) return fail();
    const keyLimit = limit !== undefined && remaining !== undefined ? { limit, remaining } : undefined;
    // The remaining limit already excludes in-flight key holds, so it is not recomputed from spent_nano.
    const limitUsed = keyLimit ? Math.max(0, keyLimit.limit - keyLimit.remaining) : 0;
    return {
      primary:
        keyLimit && keyLimit.limit > 0
          ? {
              usedPercent: ctx.pct(limitUsed, keyLimit.limit),
              resetDescription: `${ctx.format.usd(limitUsed)} / ${ctx.format.usd(keyLimit.limit)}`,
            }
          : undefined,
      details: [
        {
          title: "Credits",
          rows: [
            // available_nano already excludes in-flight reservations, so reserved_nano is not subtracted again.
            { label: "Balance", value: ctx.format.usd(available) },
            ...(reserved > 0 ? [{ label: "Reserved", value: ctx.format.usd(reserved) }] : []),
          ],
        },
        {
          title: "API key",
          rows: [
            ...(keyLimit
              ? [
                  { label: "Remaining", value: ctx.format.usd(keyLimit.remaining) },
                  { label: "Limit", value: ctx.format.usd(keyLimit.limit) },
                ]
              : []),
            { label: "Total usage", value: ctx.format.usd(spent) },
          ],
        },
      ],
      dataConfidence: "exact",
    };
  },
});
