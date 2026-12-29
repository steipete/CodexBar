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
  id: "routerplus",
  name: "RouterPlus",
  endpoints: ["https://api.routerplus.com"],
  auth: { type: "bearer", secret: "ROUTERPLUS_API_KEY" },
  settings: [
    { key: "ROUTERPLUS_API_KEY", title: "API key", type: "secure" },
    { key: "MESSAGES", title: "RouterPlus", type: "plain" },
  ],
  capabilities: ["http-status"],
  async fetchUsage(ctx) {
    const messages = JSON.parse(ctx.settings.get("MESSAGES") || "{}");
    const message = (key) => messages[key] || key;
    const response = await ctx.http.get("https://api.routerplus.com/v1/usage");
    if (response.status === 401) throw ctx.fail.authenticationExpired(message("Check your API key in Settings."));
    if (response.status === 403) {
      // A valid key can be refused for its region, an IP allowlist, an unverified email, or restricted usage.
      let wrongRegion = false;
      try {
        const error = _optionalChain([
          JSON,
          "access",
          (_) => _.parse,
          "call",
          (_2) => _2(response.bodyText),
          "optionalAccess",
          (_3) => _3.error,
        ]);
        wrongRegion =
          _optionalChain([error, "optionalAccess", (_4) => _4.metadata, "optionalAccess", (_5) => _5.error_type]) ===
            "wrong_region" || _optionalChain([error, "optionalAccess", (_6) => _6.code]) === "wrong_region";
      } catch (error) {
        void error;
      }
      throw ctx.fail.permissionDenied(
        message(
          wrongRegion
            ? "RouterPlus serves this account from another region that CodexBar does not support yet."
            : "RouterPlus refused access. Check the key and account restrictions in the RouterPlus console.",
        ),
      );
    }
    if (response.status === 429)
      throw ctx.fail.rateLimited(message("RouterPlus is rate limiting requests. Try again later."));
    if (response.status >= 500)
      throw ctx.fail.providerUnavailable(message("RouterPlus request failed. Try refreshing later."));
    if (response.status !== 200) throw ctx.fail.apiFailure(message("RouterPlus request failed. Try refreshing later."));
    const fail = () => {
      throw ctx.fail.parseFailure(
        message("RouterPlus returned an unrecognized response. Update CodexBar and try again."),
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
    const root = record(decoded);
    if (!root) return fail();
    if (!Array.isArray(root.recent_attempts)) return fail();
    // A Pass attempt bills the prepaid ledger $0 and draws its list price from the monthly allowance instead.
    let passUsage = 0;
    let passAttempts = 0;
    for (const entry of root.recent_attempts) {
      const attempt = record(entry);
      if (!attempt) return fail();
      const snapshot = typeof attempt.price_snapshot_id === "string" ? attempt.price_snapshot_id : "";
      const draw = attempt.inference_cost_usd;
      const isPass =
        snapshot.startsWith("pass:") ||
        (attempt.cost_usd === 0 &&
          attempt.billing_source === "house" &&
          typeof draw === "number" &&
          Number.isFinite(draw) &&
          draw > 0);
      if (!isPass) continue;
      if (typeof draw !== "number" || !Number.isFinite(draw) || draw < 0) return fail();
      passUsage += draw;
      passAttempts += 1;
    }
    // Balance fields are USD numbers, or null for a key bound to an explicit workspace or principal.
    const optionalAmount = (value, allowNegative) => {
      if (value === null) return null;
      if (typeof value !== "number" || !Number.isFinite(value) || (!allowNegative && value < 0)) return fail();
      return value;
    };
    const balance = optionalAmount(root.balance_usd, true);
    const credited = optionalAmount(root.credited_usd, false);
    const spent = optionalAmount(root.spent_usd, false);
    const allNull = balance === null && credited === null && spent === null;
    if (allNull && passAttempts === 0) {
      throw ctx.fail.parseFailure(
        message("RouterPlus did not report an account balance for this key. Use a key from the default workspace."),
      );
    }
    if (!allNull && (balance === null || credited === null || spent === null)) return fail();
    const details = [];
    if (balance !== null && credited !== null && spent !== null) {
      details.push({
        title: "Credits",
        rows: [
          { label: "Balance", value: ctx.format.usd(balance) },
          { label: "Spent", value: ctx.format.usd(spent) },
          { label: "Credited", value: ctx.format.usd(credited) },
        ],
      });
    }
    if (passAttempts > 0) {
      details.push({
        title: "RouterPlus Pass (last 20)",
        rows: [
          { label: "Usage", value: ctx.format.usd(passUsage) },
          { label: "Attempts", value: ctx.format.number(passAttempts) },
        ],
      });
    }
    return { details, dataConfidence: "exact" };
  },
});
