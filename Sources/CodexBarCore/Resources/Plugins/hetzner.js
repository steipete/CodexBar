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
  id: "hetzner",
  name: "Hetzner",
  endpoints: ["https://api.hetzner.com", "https://api.hetzner.cloud"],
  auth: { type: "bearer", secret: "HETZNER_PROJECT_API_TOKEN" },
  settings: [{ key: "HETZNER_PROJECT_API_TOKEN", title: "Project API token", type: "secure" }],
  capabilities: ["http-status"],

  async fetchUsage(ctx) {
    const invalid = (resource) => {
      throw ctx.fail.parseFailure(`Hetzner returned an invalid ${resource} response.`);
    };

    async function get(url, resource) {
      const response = await ctx.http.get(url);
      const message = `Hetzner returned HTTP ${response.status} for ${resource}.`;
      if (response.status === 401) throw ctx.fail.authenticationExpired(message);
      if (response.status === 403) throw ctx.fail.permissionDenied(message);
      if (response.status === 429) throw ctx.fail.rateLimited(message);
      if (response.status >= 500) throw ctx.fail.providerUnavailable(message);
      if (response.status !== 200) throw ctx.fail.apiFailure(message);

      try {
        return JSON.parse(response.bodyText);
      } catch (error) {
        void error;
        return invalid(resource);
      }
    }

    function amount(value) {
      if (typeof value !== "string" || !/^\d+(?:\.\d+)?$/.test(value)) invalid("inference token");
      const parsed = Number(value);
      return Number.isFinite(parsed) ? parsed : invalid("inference token");
    }

    async function listSpend() {
      const tokenIDs = new Set();
      let total = 0;
      let page = 1;
      while (true) {
        const body = await get(
          `https://api.hetzner.com/v1/inference_tokens?per_page=50&page=${page}`,
          "inference token",
        );
        const pagination = _optionalChain([
          body,
          "optionalAccess",
          (_) => _.meta,
          "optionalAccess",
          (_2) => _2.pagination,
        ]);
        if (
          !Array.isArray(_optionalChain([body, "optionalAccess", (_3) => _3.inference_tokens])) ||
          _optionalChain([pagination, "optionalAccess", (_4) => _4.page]) !== page
        )
          invalid("inference token");

        for (const token of body.inference_tokens) {
          if (
            !Number.isSafeInteger(_optionalChain([token, "optionalAccess", (_5) => _5.id])) ||
            token.id <= 0 ||
            tokenIDs.has(token.id)
          ) {
            invalid("inference token");
          }
          tokenIDs.add(token.id);
          total += amount(_optionalChain([token, "access", (_6) => _6.usage, "optionalAccess", (_7) => _7.net]));
        }

        if (pagination.next_page === null) {
          if (pagination.total_entries !== null && pagination.total_entries !== tokenIDs.size) {
            invalid("inference token");
          }
          break;
        }
        if (pagination.next_page !== page + 1 || body.inference_tokens.length === 0) invalid("inference token");
        page = pagination.next_page;
      }
      if (!Number.isFinite(total)) invalid("inference token");
      return total;
    }

    const pricing = await get("https://api.hetzner.cloud/v1/pricing", "pricing");
    const currency = _optionalChain([
      pricing,
      "optionalAccess",
      (_8) => _8.pricing,
      "optionalAccess",
      (_9) => _9.currency,
    ]);
    if (currency !== "EUR" && currency !== "USD") return invalid("pricing");

    // The figures are scoped to the current UTC month. Don't combine pages across a month boundary.
    const utcMonth = () => new Date(Date.now()).toISOString().slice(0, 7);
    let month = utcMonth();
    let spend = await listSpend();
    if (month !== utcMonth()) {
      month = utcMonth();
      spend = await listSpend();
      if (month !== utcMonth()) {
        throw ctx.fail.providerUnavailable("Hetzner's reporting month changed during refresh.");
      }
    }

    const period = "This month (UTC, excl. VAT)";
    return {
      cost: { used: spend, currency, period },
      details: [{ title: "Spend", rows: [{ label: period, value: ctx.format.currency(spend, currency) }] }],
      dataConfidence: "exact",
    };
  },
});
