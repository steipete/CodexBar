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
  id: "hetzner",
  name: "Hetzner",
  endpoints: ["https://api.hetzner.com", "https://api.hetzner.cloud"],
  auth: { type: "bearer", secret: "HETZNER_PROJECT_API_TOKEN" },
  settings: [{ key: "HETZNER_PROJECT_API_TOKEN", title: "Project API token", type: "secure" }],
  capabilities: ["http-status", "persistent-storage"],

  async fetchUsage(ctx) {
    const invalid = (resource) => {
      throw ctx.fail.parseFailure(`Hetzner returned an invalid ${resource} response.`);
    };

    async function get(url, resource) {
      const response = await ctx.http.get(url);
      const message = `Hetzner returned HTTP ${response.status} for ${resource}.`;
      if (response.status === 401) {
        throw ctx.fail.authenticationExpired(
          "Hetzner rejected the project API token. Replace it in Settings or HETZNER_PROJECT_API_TOKEN.",
        );
      }
      if (response.status === 403) {
        throw ctx.fail.permissionDenied("Hetzner denied access. Use a read-only project token for this project.");
      }
      if (response.status === 429) {
        throw ctx.fail.rateLimited("Hetzner is rate limiting requests. Wait and try again.");
      }
      if (response.status >= 500) throw ctx.fail.providerUnavailable(message);
      if (response.status !== 200) throw ctx.fail.apiFailure(message);

      try {
        return JSON.parse(response.bodyText);
      } catch (error) {
        void error;
        return invalid(resource);
      }
    }

    function decimal(value, resource) {
      if (typeof value !== "string" || !/^\d+(?:\.\d+)?$/.test(value)) return invalid(resource);
      return value;
    }

    function amount(value, resource) {
      const parsed = Number(decimal(value, resource));
      return Number.isFinite(parsed) ? parsed : invalid(resource);
    }

    function hasPositiveDecimal(value) {
      return /[1-9]/.test(value);
    }

    function ceilCents(net) {
      const match = /^(\d+)(?:\.(\d+))?$/.exec(net);
      if (!match) return invalid("usage");
      const whole = Number(match[1]);
      if (!Number.isSafeInteger(whole) || whole > Number.MAX_SAFE_INTEGER / 100) return invalid("usage");
      const fraction = _nullishCoalesce(match[2], () => "");
      let cents = whole * 100 + Number((fraction + "00").slice(0, 2));
      if (/[1-9]/.test(fraction.slice(2))) cents += 1;
      return cents;
    }

    function billedLineCents(amountText, net) {
      if (!hasPositiveDecimal(amountText) && !hasPositiveDecimal(net)) return 0;
      return Math.max(ceilCents(net), 1);
    }

    const maxPages = 20;
    const maxLedgerScopes = 16;
    const maxLedgerHistoryMonths = 36;

    function isValidMonth(value) {
      return typeof value === "string" && /^\d{4}-(0[1-9]|1[0-2])$/.test(value);
    }

    function monthIndex(month) {
      return Number(month.slice(0, 4)) * 12 + Number(month.slice(5, 7)) - 1;
    }

    function ledgerScope(secret) {
      let h1 = 0x811c9dc5;
      let h2 = 0x27d4eb2d;
      for (let index = 0; index < secret.length; index += 1) {
        const code = secret.charCodeAt(index);
        h1 = Math.imul(h1 ^ code, 0x01000193) >>> 0;
        h2 = Math.imul(h2 ^ (code + index), 0x85ebca6b) >>> 0;
      }
      return `${h1.toString(16).padStart(8, "0")}${h2.toString(16).padStart(8, "0")}`;
    }

    function nextMonth(month) {
      const year = Number(month.slice(0, 4));
      const index = Number(month.slice(5, 7));
      const next = index === 12 ? `${year + 1}-01` : `${year}-${String(index + 1).padStart(2, "0")}`;
      return next;
    }

    function compareMonth(left, right) {
      return left < right ? -1 : left > right ? 1 : 0;
    }

    async function listTokens() {
      const tokenIDs = new Set();
      const tokens = [];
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
          if (typeof _optionalChain([token, "optionalAccess", (_6) => _6.name]) !== "string")
            invalid("inference token");
          tokenIDs.add(token.id);
          const usedText = decimal(
            _optionalChain([token, "access", (_7) => _7.usage, "optionalAccess", (_8) => _8.net]),
            "inference token",
          );
          let cap = null;
          let capText = null;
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
        if (pagination.next_page !== page + 1 || body.inference_tokens.length === 0 || page >= maxPages) {
          invalid("inference token");
        }
        page = pagination.next_page;
      }
      return tokens;
    }

    function usageBucket(value) {
      if (value == null) return null;
      if (typeof value !== "object" || Array.isArray(value)) invalid("inference token model");
      const bucket = value;
      return {
        amount: decimal(bucket.amount, "inference token model"),
        net: decimal(
          _optionalChain([bucket, "access", (_9) => _9.usage, "optionalAccess", (_10) => _10.net]),
          "inference token model",
        ),
      };
    }

    function modelLineCents(model) {
      const usages = _optionalChain([model, "optionalAccess", (_11) => _11.usages]);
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

    async function modelRoundedCents(tokenID) {
      const modelIDs = new Set();
      let cents = 0;
      let page = 1;
      while (true) {
        const url = `https://api.hetzner.com/v1/inference_tokens/${tokenID}/models?per_page=50&page=${page}`;
        let response;
        try {
          response = await ctx.http.get(url);
        } catch (error) {
          void error;
          return null;
        }
        if (response.status === 401) {
          throw ctx.fail.authenticationExpired(
            "Hetzner rejected the project API token. Replace it in Settings or HETZNER_PROJECT_API_TOKEN.",
          );
        }
        if (response.status === 403) {
          throw ctx.fail.permissionDenied("Hetzner denied access. Use a read-only project token for this project.");
        }
        if (response.status === 429) {
          throw ctx.fail.rateLimited("Hetzner is rate limiting requests. Wait and try again.");
        }
        if (response.status !== 200) return null;

        let body;
        try {
          body = JSON.parse(response.bodyText);
        } catch (error) {
          void error;
          return null;
        }
        const pagination = _optionalChain([
          body,
          "optionalAccess",
          (_12) => _12.meta,
          "optionalAccess",
          (_13) => _13.pagination,
        ]);
        if (
          !Array.isArray(_optionalChain([body, "optionalAccess", (_14) => _14.models])) ||
          _optionalChain([pagination, "optionalAccess", (_15) => _15.page]) !== page
        )
          return null;

        for (const model of body.models) {
          if (
            !Number.isSafeInteger(_optionalChain([model, "optionalAccess", (_16) => _16.id])) ||
            model.id <= 0 ||
            modelIDs.has(model.id)
          )
            return null;
          modelIDs.add(model.id);
          try {
            cents += modelLineCents(model);
          } catch (error) {
            void error;
            return null;
          }
        }

        if (pagination.next_page === null) {
          if (pagination.total_entries !== null && pagination.total_entries !== modelIDs.size) return null;
          break;
        }
        if (pagination.next_page !== page + 1 || body.models.length === 0 || page >= maxPages) return null;
        page = pagination.next_page;
      }
      return cents;
    }

    async function collect() {
      const listed = await listTokens();
      const tokens = [];
      let modelsComplete = true;
      for (const token of listed) {
        const meteredCents = ceilCents(token.usedText);
        // usage.net can stay 0.0000 while a model line still has billable amount, so always read /models.
        let billedCents = meteredCents;
        if (modelsComplete) {
          const rounded = await modelRoundedCents(token.id);
          if (rounded == null) {
            modelsComplete = false;
          } else {
            billedCents = Math.max(rounded, meteredCents);
          }
        }
        tokens.push({ ...token, billedCents });
      }
      return { tokens, modelsComplete };
    }

    function parseStoredLedger(candidate) {
      if (candidate == null || typeof candidate !== "object" || Array.isArray(candidate)) return null;
      const parsed = candidate;
      if ((parsed.currency !== "EUR" && parsed.currency !== "USD") || !Array.isArray(parsed.months)) return null;
      const months = [];
      const seen = new Set();
      for (const entry of parsed.months) {
        if (
          !isValidMonth(_optionalChain([entry, "optionalAccess", (_17) => _17.month])) ||
          !Number.isSafeInteger(entry.cents) ||
          entry.cents < 0 ||
          seen.has(entry.month)
        ) {
          return null;
        }
        seen.add(entry.month);
        months.push({ month: entry.month, cents: entry.cents });
      }
      return { currency: parsed.currency, months };
    }

    function parseLedgers() {
      const raw = withStorageRetry(() => ctx.storage.get("invoiceLedger"));
      if (raw == null) return [];
      try {
        const parsed = JSON.parse(raw);
        if (!Array.isArray(_optionalChain([parsed, "optionalAccess", (_18) => _18.accounts]))) return [];
        const accounts = [];
        const seen = new Set();
        for (const item of parsed.accounts) {
          if (!Array.isArray(item) || item.length !== 2) continue;
          const [scope, value] = item;
          if (typeof scope !== "string" || !/^[0-9a-f]{16}$/.test(scope) || seen.has(scope)) continue;
          const ledger = parseStoredLedger(value);
          if (!ledger) continue;
          seen.add(scope);
          accounts.push([scope, ledger]);
        }
        return accounts.slice(-maxLedgerScopes);
      } catch (error) {
        void error;
        return [];
      }
    }

    function ledgerKey(scope) {
      return `invoiceLedger:${scope}`;
    }

    function withStorageRetry(body) {
      let lastError;
      for (let attempt = 0; attempt < 40; attempt += 1) {
        try {
          return body();
        } catch (error) {
          lastError = error;
        }
      }
      throw lastError;
    }

    function readScopeLedger(scope) {
      const raw = withStorageRetry(() => ctx.storage.get(ledgerKey(scope)));
      if (raw != null) {
        let parsed;
        try {
          parsed = JSON.parse(raw);
        } catch (error) {
          void error;
          throw new Error("invoice ledger is unreadable");
        }
        const ledger = parseStoredLedger(parsed);
        if (ledger == null) {
          throw new Error("invoice ledger is unreadable");
        }
        return ledger;
      }
      return _nullishCoalesce(
        _optionalChain([
          parseLedgers,
          "call",
          (_19) => _19(),
          "access",
          (_20) => _20.find,
          "call",
          (_21) => _21(([entryScope]) => entryScope === scope),
          "optionalAccess",
          (_22) => _22[1],
        ]),
        () => null,
      );
    }

    function settleInvoice(scope, currency, currentMonth, currentCents) {
      const existing = readScopeLedger(scope);
      const currentIndex = monthIndex(currentMonth);
      const minIndex = currentIndex - maxLedgerHistoryMonths;
      const months =
        _optionalChain([existing, "optionalAccess", (_23) => _23.currency]) === currency
          ? existing.months.filter((entry) => {
              const index = monthIndex(entry.month);
              return index >= minIndex && index <= currentIndex;
            })
          : [];
      const byMonth = new Map(months.map((entry) => [entry.month, entry.cents]));
      byMonth.set(currentMonth, currentCents);
      const storedMonths = [...byMonth.keys()].sort(compareMonth);
      const start = _nullishCoalesce(storedMonths[0], () => currentMonth);
      let month = start;
      let carryoverCents = 0;
      let span = 0;
      const kept = [];
      while (compareMonth(month, currentMonth) <= 0) {
        const cents = _nullishCoalesce(byMonth.get(month), () => 0);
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

      if (kept.length > 0) {
        withStorageRetry(() => ctx.storage.set(ledgerKey(scope), JSON.stringify({ currency, months: kept })));
      } else {
        withStorageRetry(() => ctx.storage.remove(ledgerKey(scope)));
      }
      const nextInvoiceCents = carryoverCents + currentCents;
      const cycleMonths = nextInvoiceCents > 0 ? span + 1 : 0;
      return { carryoverCents, nextInvoiceCents, cycleMonths };
    }

    function tokenLabel(name, id) {
      const trimmed = name.trim();
      const fallback = `token-${id}`;
      const candidate = (trimmed.length > 0 ? trimmed : fallback).slice(0, 120);
      return ctx.isDetailLabel(candidate) ? candidate : fallback;
    }

    const pricing = await get("https://api.hetzner.cloud/v1/pricing", "pricing");
    const currency = _optionalChain([
      pricing,
      "optionalAccess",
      (_24) => _24.pricing,
      "optionalAccess",
      (_25) => _25.currency,
    ]);
    if (currency !== "EUR" && currency !== "USD") return invalid("pricing");

    // The figures are scoped to the current UTC month. Don't combine pages across a month boundary.
    const utcMonth = () => new Date(Date.now()).toISOString().slice(0, 7);
    let month = utcMonth();
    let collected = await collect();
    if (month !== utcMonth()) {
      month = utcMonth();
      collected = await collect();
      if (month !== utcMonth()) {
        throw ctx.fail.providerUnavailable("Hetzner's reporting month changed during refresh.");
      }
    }
    const tokens = collected.tokens;
    const modelsComplete = collected.modelsComplete;

    const currentMonthCents = tokens.reduce((sum, token) => sum + token.billedCents, 0);
    const meteredUsed = tokens.reduce((sum, token) => sum + token.used, 0);
    if (!Number.isFinite(meteredUsed) || !Number.isSafeInteger(currentMonthCents)) invalid("inference token");

    const capped = tokens.filter((token) => token.cap != null && token.cap > 0);
    const totalCap = capped.reduce((sum, token) => sum + _nullishCoalesce(token.cap, () => 0), 0);
    const cappedUsedNet = capped.reduce((sum, token) => sum + token.used, 0);
    const scope = ledgerScope(_nullishCoalesce(ctx.settings.getSecret("HETZNER_PROJECT_API_TOKEN"), () => ""));
    let invoice;
    let carryoverUnavailable = !modelsComplete;
    if (modelsComplete) {
      try {
        invoice = settleInvoice(scope, currency, month, currentMonthCents);
      } catch (error) {
        void error;
        carryoverUnavailable = true;
        invoice = {
          carryoverCents: 0,
          nextInvoiceCents: currentMonthCents,
          cycleMonths: currentMonthCents > 0 ? 1 : 0,
        };
      }
    } else {
      invoice = {
        carryoverCents: 0,
        nextInvoiceCents: currentMonthCents,
        cycleMonths: currentMonthCents > 0 ? 1 : 0,
      };
    }
    const nextInvoice = invoice.nextInvoiceCents / 100;
    const currentMonthInvoice = currentMonthCents / 100;
    const carryover = invoice.carryoverCents / 100;
    const fmt = (value) => ctx.format.currency(value, currency);
    const minimum = currency === "EUR" ? "€10" : "$10";
    const period = modelsComplete ? "Est. project invoice (excl. VAT)" : "Consumed this month";
    const [year, monthNumber] = month.split("-").map(Number);
    const resetsAt = new Date(Date.UTC(year, monthNumber, 1)).toISOString();

    let timing = `No charges (${minimum} min or 3 mo)`;
    let timingProgress;
    if (carryoverUnavailable) {
      timing = "Unavailable";
    } else if (invoice.nextInvoiceCents >= 1000) {
      timing = "End of month (min met)";
    } else if (invoice.nextInvoiceCents > 0 && invoice.cycleMonths >= 3) {
      timing = "End of month (3-mo cycle)";
    } else if (invoice.nextInvoiceCents > 0) {
      timing = `Deferred under ${minimum}`;
      timingProgress = invoice.nextInvoiceCents / 1000;
    }

    const spendRows = modelsComplete
      ? [
          { label: period, value: fmt(nextInvoice) },
          {
            label: "Consumed this month",
            value: fmt(meteredUsed),
            ...(currentMonthInvoice > meteredUsed + 1e-9 ? { secondaryValue: fmt(currentMonthInvoice) } : {}),
          },
        ]
      : [{ label: "Consumed this month", value: fmt(meteredUsed) }];
    if (carryoverUnavailable) {
      spendRows.push({ label: "Carried over", value: "Unavailable" });
    } else if (invoice.carryoverCents > 0) {
      spendRows.push({ label: "Carried over", value: fmt(carryover) });
    }
    spendRows.push({
      label: "Estimate timing",
      value: timing,
      ...(timingProgress != null ? { progress: timingProgress } : {}),
    });

    const details = [{ title: "Spend", rows: spendRows }];
    if (tokens.length > 0) {
      const visible = tokens.slice(0, 20);
      const rows = visible.map((token) => {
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
      cost: { used: modelsComplete ? nextInvoice : meteredUsed, limit: 0, currency, period, resetsAt },
      identity: {
        loginMethod: modelsComplete ? `Est. invoice: ${fmt(nextInvoice)}` : `Spend: ${fmt(meteredUsed)}`,
      },
      details,
      dataConfidence: "exact",
    };
  },
});
