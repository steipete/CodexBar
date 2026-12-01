defineProvider({
  id: "venice",
  name: "Venice",
  endpoints: ["https://api.venice.ai"],
  auth: { type: "bearer", secret: "VENICE_API_KEY" },
  settings: [
    {
      key: "VENICE_API_KEY",
      title: "API key",
      subtitle: "Venice API key. Admin keys read the billing balance; inference keys fall back to the key balance.",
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
      // rate_limits does not report the consumption currency. Venice spends DIEM
      // before USD, so the currency is DIEM while DIEM remains and USD otherwise,
      // including a zero or negative USD balance.
      const diem = Number(data.balances.DIEM);
      const rawUSD = data.balances.USD;
      const hasUSD = rawUSD !== null && rawUSD !== undefined && rawUSD !== "" && Number.isFinite(Number(rawUSD));
      const consumptionCurrency = diem > 0 ? "DIEM" : hasUSD ? "USD" : null;
      return {
        canConsume: data.accessPermitted,
        consumptionCurrency,
        balances: { diem: data.balances.DIEM, usd: data.balances.USD },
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
      if (value === null || value === undefined || value === "") return null;
      const number = typeof value === "number" ? value : typeof value === "string" ? Number(value.trim()) : Number.NaN;
      if (!Number.isFinite(number)) throw new Error(`Failed to parse Venice response: ${field} must be numeric`);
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
      identity: {},
    };
  },
});
