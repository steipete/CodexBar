defineProvider({
  id: "hetzner",
  name: "Hetzner",
  endpoints: ["https://api.hetzner.com", "https://api.hetzner.cloud"],
  auth: { type: "bearer", secret: "HETZNER_PROJECT_API_TOKEN" },
  settings: [{ key: "HETZNER_PROJECT_API_TOKEN", title: "Project API token", type: "secure" }],
  capabilities: ["http-status", "persistent-storage"],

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

    function decimal(value: unknown, resource: string): string {
      if (typeof value !== "string" || !/^\d+(?:\.\d+)?$/.test(value)) return invalid(resource);
      return value;
    }

    function amount(value: unknown, resource: string): number {
      const parsed = Number(decimal(value, resource));
      return Number.isFinite(parsed) ? parsed : invalid(resource);
    }

    function hasPositiveDecimal(value: string): boolean {
      return /[1-9]/.test(value);
    }

    function ceilCents(net: string): number {
      const match = /^(\d+)(?:\.(\d+))?$/.exec(net);
      if (!match) return invalid("usage");
      const whole = Number(match[1]);
      if (!Number.isSafeInteger(whole) || whole > Number.MAX_SAFE_INTEGER / 100) return invalid("usage");
      const fraction = match[2] ?? "";
      let cents = whole * 100 + Number((fraction + "00").slice(0, 2));
      if (/[1-9]/.test(fraction.slice(2))) cents += 1;
      return cents;
    }

    function billedLineCents(amountText: string, net: string): number {
      if (!hasPositiveDecimal(amountText) && !hasPositiveDecimal(net)) return 0;
      return Math.max(ceilCents(net), 1);
    }

    function nextMonth(month: string): string {
      const year = Number(month.slice(0, 4));
      const index = Number(month.slice(5, 7));
      const next = index === 12 ? `${year + 1}-01` : `${year}-${String(index + 1).padStart(2, "0")}`;
      return next;
    }

    function compareMonth(left: string, right: string): number {
      return left < right ? -1 : left > right ? 1 : 0;
    }

    type TokenSpend = {
      id: number;
      name: string;
      used: number;
      usedText: string;
      cap: number | null;
      capText: string | null;
      billedCents: number;
    };

    type LedgerMonth = { month: string; cents: number };
    type Ledger = { currency: string; months: LedgerMonth[] };

    async function listTokens(): Promise<Omit<TokenSpend, "billedCents">[]> {
      const tokenIDs = new Set<number>();
      const tokens: Omit<TokenSpend, "billedCents">[] = [];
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
          if (typeof token?.name !== "string") invalid("inference token");
          tokenIDs.add(token.id);
          const usedText = decimal(token.usage?.net, "inference token");
          let cap: number | null = null;
          let capText: string | null = null;
          if (token.cost_cap != null) {
            if (typeof token.cost_cap !== "object" || Array.isArray(token.cost_cap)) invalid("inference token");
            capText = decimal(token.cost_cap.net, "inference token");
            cap = amount(capText, "inference token");
          }
          tokens.push({
            id: token.id,
            name: token.name,
            used: amount(usedText, "inference token"),
            usedText,
            cap,
            capText,
          });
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
      return tokens;
    }

    function usageBucket(value: unknown): { amount: string; net: string } | null {
      if (value == null) return null;
      if (typeof value !== "object" || Array.isArray(value)) invalid("inference token model");
      const bucket = value as { amount?: unknown; usage?: { net?: unknown } };
      return {
        amount: decimal(bucket.amount, "inference token model"),
        net: decimal(bucket.usage?.net, "inference token model"),
      };
    }

    function modelLineCents(model: any): number {
      const usages = model?.usages;
      if (usages == null || typeof usages !== "object" || Array.isArray(usages)) invalid("inference token model");
      let cents = 0;
      for (const group of [usages.unbatched, usages.batched]) {
        if (group == null || typeof group !== "object" || Array.isArray(group)) invalid("inference token model");
        for (const key of ["input", "cached", "output", "hours"]) {
          const bucket = usageBucket(group[key]);
          if (!bucket) continue;
          cents += billedLineCents(bucket.amount, bucket.net);
        }
      }
      return cents;
    }

    async function modelRoundedCents(tokenID: number): Promise<number> {
      const modelIDs = new Set<number>();
      let cents = 0;
      let page = 1;
      while (true) {
        const body = await get(
          `https://api.hetzner.com/v1/inference_tokens/${tokenID}/models?per_page=50&page=${page}`,
          "inference token model",
        );
        const pagination = body?.meta?.pagination;
        if (!Array.isArray(body?.models) || pagination?.page !== page) invalid("inference token model");

        for (const model of body.models) {
          if (!Number.isSafeInteger(model?.id) || model.id <= 0 || modelIDs.has(model.id)) {
            invalid("inference token model");
          }
          modelIDs.add(model.id);
          cents += modelLineCents(model);
        }

        if (pagination.next_page === null) {
          if (pagination.total_entries !== null && pagination.total_entries !== modelIDs.size) {
            invalid("inference token model");
          }
          break;
        }
        if (pagination.next_page !== page + 1 || body.models.length === 0) invalid("inference token model");
        page = pagination.next_page;
      }
      return cents;
    }

    async function collect(): Promise<TokenSpend[]> {
      const listed = await listTokens();
      const tokens: TokenSpend[] = [];
      for (const token of listed) {
        const meteredCents = ceilCents(token.usedText);
        const rounded = hasPositiveDecimal(token.usedText) ? await modelRoundedCents(token.id) : 0;
        tokens.push({ ...token, billedCents: Math.max(rounded, meteredCents) });
      }
      return tokens;
    }

    function parseLedger(currency: string): Ledger {
      const raw = ctx.storage.get("invoiceLedger");
      if (raw == null) return { currency, months: [] };
      try {
        const parsed = JSON.parse(raw) as Ledger;
        if (parsed?.currency !== currency || !Array.isArray(parsed.months)) return { currency, months: [] };
        const months: LedgerMonth[] = [];
        const seen = new Set<string>();
        for (const entry of parsed.months) {
          if (
            typeof entry?.month !== "string" ||
            !/^\d{4}-\d{2}$/.test(entry.month) ||
            !Number.isSafeInteger(entry.cents) ||
            entry.cents < 0 ||
            seen.has(entry.month)
          ) {
            return { currency, months: [] };
          }
          seen.add(entry.month);
          months.push({ month: entry.month, cents: entry.cents });
        }
        return { currency, months };
      } catch (error) {
        void error;
        return { currency, months: [] };
      }
    }

    function settleInvoice(currency: string, currentMonth: string, currentCents: number) {
      const ledger = parseLedger(currency);
      const byMonth = new Map(ledger.months.map((entry) => [entry.month, entry.cents]));
      byMonth.set(currentMonth, currentCents);
      const storedMonths = [...byMonth.keys()].sort(compareMonth);
      const start = storedMonths[0] ?? currentMonth;
      let month = start;
      let carryoverCents = 0;
      let span = 0;
      const kept: LedgerMonth[] = [];
      while (compareMonth(month, currentMonth) <= 0) {
        const cents = byMonth.get(month) ?? 0;
        if (month !== currentMonth) {
          if (carryoverCents === 0 && cents === 0) {
            month = nextMonth(month);
            continue;
          }
          carryoverCents += cents;
          span += 1;
          if (carryoverCents >= 1000 || span >= 3) {
            carryoverCents = 0;
            span = 0;
            kept.length = 0;
          } else {
            kept.push({ month, cents });
          }
        } else if (cents > 0 || carryoverCents > 0) {
          kept.push({ month, cents });
        }
        month = nextMonth(month);
      }

      ctx.storage.set("invoiceLedger", JSON.stringify({ currency, months: kept }));
      const nextInvoiceCents = carryoverCents + currentCents;
      const cycleMonths = nextInvoiceCents > 0 ? span + 1 : 0;
      return { carryoverCents, nextInvoiceCents, cycleMonths };
    }

    function tokenLabel(name: string, id: number): string {
      const trimmed = name.trim();
      const fallback = `token-${id}`;
      const candidate = (trimmed.length > 0 ? trimmed : fallback).slice(0, 120);
      return ctx.isDetailLabel(candidate) ? candidate : fallback;
    }

    const pricing = await get("https://api.hetzner.cloud/v1/pricing", "pricing");
    const currency: unknown = pricing?.pricing?.currency;
    if (currency !== "EUR" && currency !== "USD") return invalid("pricing");

    // The figures are scoped to the current UTC month. Don't combine pages across a month boundary.
    const utcMonth = () => new Date(Date.now()).toISOString().slice(0, 7);
    let month = utcMonth();
    let tokens = await collect();
    if (month !== utcMonth()) {
      month = utcMonth();
      tokens = await collect();
      if (month !== utcMonth()) {
        throw ctx.fail.providerUnavailable("Hetzner's reporting month changed during refresh.");
      }
    }

    const currentMonthCents = tokens.reduce((sum, token) => sum + token.billedCents, 0);
    const meteredUsed = tokens.reduce((sum, token) => sum + token.used, 0);
    if (!Number.isFinite(meteredUsed) || !Number.isSafeInteger(currentMonthCents)) invalid("inference token");

    const capped = tokens.filter((token) => token.cap != null && token.cap > 0);
    const totalCap = capped.reduce((sum, token) => sum + (token.cap ?? 0), 0);
    const cappedUsedNet = capped.reduce((sum, token) => sum + token.used, 0);
    const invoice = settleInvoice(currency, month, currentMonthCents);
    const nextInvoice = invoice.nextInvoiceCents / 100;
    const currentMonthInvoice = currentMonthCents / 100;
    const carryover = invoice.carryoverCents / 100;
    const fmt = (value: number) => ctx.format.currency(value, currency);
    const minimum = currency === "EUR" ? "€10" : "$10";
    const period = "Next invoice (excl. VAT)";
    const [year, monthNumber] = month.split("-").map(Number);
    const resetsAt = new Date(Date.UTC(year, monthNumber, 1)).toISOString();

    let timing = `No charges (${minimum} min or 3 mo)`;
    let timingProgress: number | undefined;
    if (invoice.nextInvoiceCents >= 1000) {
      timing = "End of month (min met)";
    } else if (invoice.nextInvoiceCents > 0 && invoice.cycleMonths >= 3) {
      timing = "End of month (3-mo cycle)";
    } else if (invoice.nextInvoiceCents > 0) {
      timing = `Deferred (under ${minimum} min, up to 3 mo)`;
      timingProgress = invoice.nextInvoiceCents / 1000;
    }

    const spendRows: Array<{
      label: string;
      value: string;
      secondaryValue?: string;
      progress?: number;
    }> = [
      { label: period, value: fmt(nextInvoice) },
      {
        label: "Consumed this month",
        value: fmt(meteredUsed),
        ...(currentMonthInvoice > meteredUsed + 1e-9 ? { secondaryValue: fmt(currentMonthInvoice) } : {}),
      },
    ];
    if (invoice.carryoverCents > 0) {
      spendRows.push({ label: "Carried over", value: fmt(carryover) });
    }
    spendRows.push({
      label: "Next invoice timing",
      value: timing,
      ...(timingProgress != null ? { progress: timingProgress } : {}),
    });

    const details: Array<{ title: string; rows: CodexBarDetailRow[] }> = [{ title: "Spend", rows: spendRows }];
    if (tokens.length > 0) {
      const visible = tokens.slice(0, 20);
      const rows: CodexBarDetailRow[] = visible.map((token) => {
        const label = tokenLabel(token.name, token.id);
        if (token.cap != null && token.cap > 0) {
          const progress = Math.min(1, Math.max(0, token.used / token.cap));
          const severity = progress >= 1 ? "critical" : progress >= 0.8 ? "warning" : undefined;
          return {
            label,
            value: `${fmt(token.used)} / ${fmt(token.cap)}`,
            progress,
            ...(severity ? { severity } : {}),
          };
        }
        return { label, value: fmt(token.used), secondaryValue: "No cap" };
      });
      if (tokens.length > 20) {
        rows.push({
          label: "Additional inference tokens",
          value: String(tokens.length - 20),
        });
      }
      details.push({ title: "Inference tokens", rows });
    }

    return {
      ...(totalCap > 0
        ? {
            primary: {
              usedPercent: ctx.pct(cappedUsedNet, totalCap),
              resetsAt,
              resetDescription: `${fmt(cappedUsedNet)} / ${fmt(totalCap)}`,
              quotaLimit: totalCap,
              quotaUnit: currency,
            },
          }
        : {}),
      cost: { used: nextInvoice, limit: 0, currency, period, resetsAt },
      identity: { loginMethod: `Next invoice: ${fmt(nextInvoice)}` },
      details,
      dataConfidence: "exact",
    };
  },
});
