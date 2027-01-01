// not Bend: CodexBar bundled provider scripts implement the upstream JavaScript plugin contract.
defineProvider({
  id: "venice",
  name: "Venice",
  endpoints: ["https://api.venice.ai"],
  auth: { type: "bearer", secret: "VENICE_API_KEY" },
  settings: [
    {
      key: "VENICE_API_KEY",
      title: "API key",
      subtitle: "Venice API key used for the billing balance endpoint.",
      type: "secure",
    },
  ],

  async fetchUsage(ctx) {
    const response = await ctx.http.getJSON("https://api.venice.ai/api/v1/billing/balance");
    let payload;
    if (response.status === 200) {
      payload = response.json;
    } else if (response.status === 401 || response.status === 403) {
      // The billing endpoint requires an Admin key. Inference keys can still read
      // their balance from the key rate-limits endpoint.
      payload = await fetchKeyBalance(response.status);
    } else {
      throw new Error(`Venice API error: HTTP ${response.status}`);
    }

    async function fetchKeyBalance(billingStatus) {
      const fallback = await ctx.http.getJSON("https://api.venice.ai/api/v1/api_keys/rate_limits");
      if (fallback.status === 401 || fallback.status === 403) {
        throw new Error(`Venice API error: HTTP ${billingStatus}`);
      }
      if (fallback.status !== 200) throw new Error(`Venice API error: HTTP ${fallback.status}`);
      const data = fallback.json && fallback.json.data;
      if (!data || typeof data !== "object" || Array.isArray(data)) {
        throw new Error("Failed to parse Venice response: data must be an object");
      }
      if (!data.balances || typeof data.balances !== "object" || Array.isArray(data.balances)) {
        throw new Error("Failed to parse Venice response: balances must be an object");
      }
      // rate_limits omits the active currency. Keep the existing DIEM/USD fallback
      // when there is no subscription balance.
      const diem = ctx.finiteNumber(data.balances.DIEM);
      const hasUSD = ctx.finiteNumber(data.balances.USD) !== undefined;
      const consumptionCurrency = diem > 0 ? "DIEM" : hasUSD ? "USD" : null;
      return {
        canConsume: data.accessPermitted,
        consumptionCurrency: data.balances.BUNDLED_CREDITS > 0 ? "BUNDLED_CREDITS" : consumptionCurrency,
        balances: {
          diem: data.balances.DIEM,
          usd: data.balances.USD,
          bundledCredits: data.balances.BUNDLED_CREDITS,
        },
        diemEpochAllocation: null,
      };
    }

    if (!payload || typeof payload !== "object" || Array.isArray(payload)) {
      throw new Error("Failed to parse Venice response: expected an object");
    }
    if (typeof payload.canConsume !== "boolean") {
      throw new Error("Failed to parse Venice response: canConsume must be a boolean");
    }
    if (!payload.balances || typeof payload.balances !== "object" || Array.isArray(payload.balances)) {
      throw new Error("Failed to parse Venice response: balances must be an object");
    }

    function optionalNumber(value, field) {
      if (value == null || (typeof value === "string" && !value.trim())) return null;
      const number = ctx.finiteNumber(value);
      if (number === undefined) throw new Error(`Failed to parse Venice response: ${field} must be numeric`);
      return number;
    }

    if (
      payload.consumptionCurrency !== null &&
      payload.consumptionCurrency !== undefined &&
      typeof payload.consumptionCurrency !== "string"
    ) {
      throw new Error("Failed to parse Venice response: consumptionCurrency must be a string");
    }
    const currency = payload.consumptionCurrency ? payload.consumptionCurrency.toUpperCase() : null;
    const diem = optionalNumber(payload.balances.diem, "balances.diem");
    const usd = optionalNumber(payload.balances.usd, "balances.usd");
    const allocation = optionalNumber(payload.diemEpochAllocation, "diemEpochAllocation");

    const bundled = optionalNumber(payload.balances.bundledCredits, "balances.bundledCredits");
    // The API reports USD-equivalent amounts; Venice's subscription UI counts 100 credits per USD.
    // No refill or cycle usage is included, so don't synthesize a percentage or a reset date.
    const details =
      bundled > 0
        ? [
            {
              title: "Credits",
              rows: [
                {
                  label: "Subscription credits available",
                  value: ctx.format.number(bundled * 100, { maximumFractionDigits: 2 }),
                },
              ],
            },
          ]
        : [];
    if (payload.canConsume && details.length && currency === "BUNDLED_CREDITS") {
      return { details, identity: {} };
    }

    let usedPercent = 0;
    let resetDescription;
    if (!payload.canConsume) {
      usedPercent = 100;
      const knownUSD = usd !== null && (currency === "USD" || diem === null);
      resetDescription = knownUSD
        ? ctx.format.usd(usd)
        : diem !== null
          ? `DIEM ${diem.toFixed(2)}`
          : "Balance unavailable for API calls";
    } else if (currency === "USD" && usd !== null && usd > 0) {
      resetDescription = `$${usd.toFixed(2)} USD remaining`;
    } else if (currency !== "USD" && diem !== null && allocation !== null && allocation > 0) {
      usedPercent = ctx.pct(allocation - diem, allocation);
      resetDescription = `DIEM ${diem.toFixed(2)} / ${allocation.toFixed(2)} epoch allocation`;
    } else if (diem !== null && diem > 0) {
      resetDescription = `DIEM ${diem.toFixed(2)} remaining`;
    } else if (usd !== null && usd > 0) {
      resetDescription = `$${usd.toFixed(2)} USD remaining`;
    } else {
      usedPercent = 100;
      resetDescription = "No Venice API balance available";
    }

    return {
      primary: { usedPercent, resetDescription },
      details,
      identity: {},
    };
  },
});
