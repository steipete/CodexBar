defineProvider({
  id: "hetzner",
  name: "Hetzner",
  endpoints: ["https://api.hetzner.com", "https://api.hetzner.cloud"],
  auth: { type: "bearer", secret: "HETZNER_PROJECT_API_TOKEN" },
  settings: [{ key: "HETZNER_PROJECT_API_TOKEN", title: "Project API token", type: "secure" }],
  capabilities: ["http-status"],

  async fetchUsage(ctx) {
    const invalid = (resource: string): never => {
      throw ctx.fail.parseFailure(`Hetzner returned an invalid ${resource} response.`);
    };

    async function get(url: string, resource: string) {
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

    function amount(value: unknown): number {
      if (typeof value !== "string" || !/^\d+(?:\.\d+)?$/.test(value)) invalid("inference token");
      const parsed = Number(value);
      return Number.isFinite(parsed) ? parsed : invalid("inference token");
    }

    async function listSpend() {
      const tokenIDs = new Set<number>();
      let total = 0;
      let page = 1;
      while (true) {
        const body = await get(
          `https://api.hetzner.com/v1/inference_tokens?per_page=50&page=${page}`,
          "inference token",
        );
        const pagination = body?.meta?.pagination;
        if (!Array.isArray(body?.inference_tokens) || pagination?.page !== page) invalid("inference token");

        for (const token of body.inference_tokens) {
          if (!Number.isSafeInteger(token?.id) || token.id <= 0 || tokenIDs.has(token.id)) {
            invalid("inference token");
          }
          tokenIDs.add(token.id);
          total += amount(token.usage?.net);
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
    const currency: unknown = pricing?.pricing?.currency;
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
