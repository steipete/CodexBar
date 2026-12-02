function _nullishCoalesce(lhs, rhsFn) {
  if (lhs != null) {
    return lhs;
  } else {
    return rhsFn();
  }
}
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
    const messages = JSON.parse(ctx.settings.get("MESSAGES") || "{}");
    const message = (key) => messages[key] || key;
    const response = await ctx.http.get("https://inference.trymorse.ai/v1/key");
    if (response.status === 401) throw ctx.fail.authenticationExpired(message("Check your API key in Settings."));
    if (response.status === 403) throw ctx.fail.permissionDenied(message("Check your API key in Settings."));
    if (response.status === 429)
      throw ctx.fail.rateLimited(message("Morse is rate limiting requests. Try again later."));
    if (response.status >= 500)
      throw ctx.fail.providerUnavailable(message("Morse request failed. Try refreshing later."));
    if (response.status !== 200) throw ctx.fail.apiFailure(message("Morse request failed. Try refreshing later."));
    const fail = () => {
      throw ctx.fail.parseFailure(message("Morse returned an unrecognized response. Update CodexBar and try again."));
    };
    const record = (value) => (value && typeof value === "object" && !Array.isArray(value) ? value : undefined);
    let decoded;
    try {
      decoded = JSON.parse(response.bodyText);
    } catch (error) {
      void error;
      return fail();
    }
    const key = record(decoded);
    if (!key) return fail();
    // Money fields are integer micro-dollars (1 USD = 1,000,000); the credit fields are display copies.
    const dollars = (value) =>
      typeof value === "number" && Number.isSafeInteger(value) && value >= 0 ? value / 1000000 : fail();
    const optionalDollars = (value) => (value === undefined || value === null ? undefined : dollars(value));
    // A key without a spend limit reads the account balance; a key with one reads only its own remaining spend.
    const balance = optionalDollars(
      _optionalChain([record, "call", (_) => _(key.account), "optionalAccess", (_2) => _2.balance_micros]),
    );
    const spendLimit =
      key.spend_limit === undefined || key.spend_limit === null
        ? undefined
        : _nullishCoalesce(record(key.spend_limit), () => fail());
    let keyLimit;
    if (spendLimit) {
      const limit = dollars(spendLimit.limit_micros);
      const spent = dollars(spendLimit.spent_micros);
      const remaining = _nullishCoalesce(
        optionalDollars(
          _optionalChain([record, "call", (_3) => _3(key.spend_remaining), "optionalAccess", (_4) => _4.micros]),
        ),
        () => Math.max(0, limit - spent),
      );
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
