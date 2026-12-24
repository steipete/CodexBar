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
  id: "architectinference",
  name: "Architect Inference",
  endpoints: ["https://router.inference.ai.exchange"],
  auth: { type: "bearer", secret: "ARCHITECT_INFERENCE_API_KEY" },
  settings: [{ key: "ARCHITECT_INFERENCE_API_KEY", title: "Architect Inference API key", type: "secure" }],
  capabilities: ["http-status"],
  async fetchUsage(ctx) {
    const base = "https://router.inference.ai.exchange/v1/exchange";
    const message = (status, label) => `Architect Inference returned HTTP ${status} for ${label}.`;
    const get = async (url, label) => {
      const response = await ctx.http.get(url, { retryPolicy: "transientIdempotent" });
      if (response.status === 401) {
        throw ctx.fail.authenticationExpired(message(response.status, label));
      }
      if (response.status === 403) {
        throw ctx.fail.permissionDenied(`${message(response.status, label)} Check that the key has read scope.`);
      }
      // The native transientIdempotent retry already honors Retry-After; an explicit retry hint
      // here would schedule a second, outer retry cycle (docs/plugins.md plugin retry contract).
      if (response.status === 429) throw ctx.fail.rateLimited(message(response.status, label));
      if (response.status >= 500) throw ctx.fail.providerUnavailable(message(response.status, label));
      if (response.status !== 200) throw ctx.fail.apiFailure(message(response.status, label));
      return response;
    };
    const fail = (detail) => {
      throw ctx.fail.parseFailure(`Architect Inference returned ${detail}.`);
    };
    const record = (value) => value !== null && typeof value === "object" && !Array.isArray(value);
    const decoded = (bodyText, label) => {
      let root;
      try {
        root = JSON.parse(bodyText);
      } catch (error) {
        void error;
        return fail(`invalid JSON for ${label}`);
      }
      if (!record(root)) return fail(`an unrecognized ${label}`);
      return root;
    };
    const money = (value, field) => {
      if (typeof value !== "number" || !Number.isFinite(value)) return fail(`an unusable ${field}`);
      return value;
    };
    const nonnegativeInteger = (value, field) => {
      if (typeof value !== "number" || !Number.isInteger(value) || value < 0) {
        return fail(`an unusable ${field}`);
      }
      return value;
    };
    const timestamp = (value, field) => {
      if (typeof value !== "string") return fail(`an unusable ${field}`);
      const match = /^(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2})(?:\.(\d{1,9}))?(Z|[+-]\d{2}:\d{2})$/.exec(value);
      if (!match) return fail(`an unusable ${field}`);
      const millis = _nullishCoalesce(match[2], () => "")
        .padEnd(3, "0")
        .slice(0, 3);
      const normalized = `${match[1]}.${millis}${match[3]}`;
      try {
        const date = ctx.date.iso(normalized);
        if (!Number.isFinite(date.getTime())) return fail(`an unusable ${field}`);
        return date;
      } catch (error) {
        void error;
        return fail(`an unusable ${field}`);
      }
    };
    const balanceResponse = await get(`${base}/balance`, "the balance request");
    const balanceBody = decoded(balanceResponse.bodyText, "balance response");
    const available = money(balanceBody.available, "available balance");
    const optionalBalance = (key, field) => {
      if (balanceBody[key] == null) return undefined;
      return money(balanceBody[key], field);
    };
    const held = optionalBalance("held", "held balance");
    const deposited = optionalBalance("deposited", "deposited balance");
    const credited = optionalBalance("credited", "credited balance");
    const spent = optionalBalance("spent", "spent balance");
    const withdrawn = optionalBalance("withdrawn", "withdrawn balance");
    const now = ctx.date.now();
    const pad = (value) => String(value).padStart(2, "0");
    const localToday = `${now.getFullYear()}-${pad(now.getMonth() + 1)}-${pad(now.getDate())}`;
    const localMidnight = new Date(now.getFullYear(), now.getMonth(), now.getDate()).getTime();
    const maximumPages = 10;
    let receiptsToday = 0;
    let paidReceipts = 0;
    let pendingReceipts = 0;
    let spentToday = 0;
    let inputTokens = 0;
    let outputTokens = 0;
    let cacheReadTokens = 0;
    let cacheWriteTokens = 0;
    let reasoningTokens = 0;
    let partial = false;
    let reachedStart = false;
    const processPage = (body) => {
      const entries = body.receipts;
      if (!Array.isArray(entries)) return fail("an unrecognized receipts response");
      for (const raw of entries) {
        if (!record(raw)) return fail("an unrecognized receipt");
        const createdAt = timestamp(raw.created_at, "receipt created_at");
        if (createdAt.getTime() < localMidnight) {
          reachedStart = true;
          return null;
        }
        const status = raw.settlement_status;
        if (
          typeof status !== "string" ||
          !["reserved", "settled", "credited", "pending", "released"].includes(status)
        ) {
          return fail("an unknown receipt settlement status");
        }
        if (status === "reserved" || status === "pending") {
          if (raw.buyer_charge_usd != null) money(raw.buyer_charge_usd, "receipt charge");
          pendingReceipts += 1;
          continue;
        }
        receiptsToday += 1;
        if (status === "released") {
          if (raw.buyer_charge_usd != null) money(raw.buyer_charge_usd, "receipt charge");
          continue;
        }
        const charge = money(raw.buyer_charge_usd, "receipt charge");
        if (charge < 0) return fail("a negative receipt charge");
        paidReceipts += 1;
        spentToday += charge;
        let meters;
        if (raw.meters != null) {
          if (!record(raw.meters)) return fail("unusable receipt meters");
          meters = raw.meters;
        }
        const meter = (key) => {
          if (_optionalChain([meters, "optionalAccess", (_) => _[key]]) == null) return 0;
          return nonnegativeInteger(meters[key], `receipt meter ${key}`);
        };
        const uncached = meter("uncached_input");
        const cacheRead = meter("cache_read");
        const cacheWriteShort = meter("cache_write_short");
        const cacheWriteLong = meter("cache_write_long");
        const generation = meter("generation");
        inputTokens += uncached + cacheRead + cacheWriteShort + cacheWriteLong;
        cacheReadTokens += cacheRead;
        cacheWriteTokens += cacheWriteShort + cacheWriteLong;
        outputTokens += generation;
        if (raw.reasoning_tokens != null) {
          reasoningTokens += nonnegativeInteger(raw.reasoning_tokens, "receipt reasoning tokens");
        }
      }
      const next = body.next_cursor;
      if (next == null || next === "") return null;
      if (typeof next !== "string") return fail("an unusable receipts cursor");
      return next;
    };
    let cursor = null;
    for (let pages = 0; pages < maximumPages; pages += 1) {
      const url =
        cursor === null
          ? `${base}/receipts?limit=500`
          : `${base}/receipts?limit=500&cursor=${encodeURIComponent(cursor)}`;
      const response = await get(url, "the receipts request");
      const body = decoded(response.bodyText, "receipts response");
      const next = processPage(body);
      if (reachedStart || next === null) break;
      if (pages === maximumPages - 1) {
        partial = true;
        break;
      }
      cursor = next;
    }
    const balanceRows = [{ label: "Balance", value: ctx.format.usd(available) }];
    const appendBalanceRow = (label, amount) => {
      if (amount !== undefined) balanceRows.push({ label, value: ctx.format.usd(amount) });
    };
    appendBalanceRow("Held", held);
    appendBalanceRow("Deposited", deposited);
    appendBalanceRow("Credited", credited);
    appendBalanceRow("Spent", spent);
    appendBalanceRow("Withdrawn", withdrawn);
    const spendRows = [
      { label: "Spent today", value: ctx.format.usd(spentToday) },
      { label: "Receipts today", value: String(receiptsToday) },
    ];
    if (pendingReceipts > 0) {
      spendRows.push({ label: "Pending receipts", value: String(pendingReceipts) });
    }
    if (partial) {
      spendRows.push({ label: "Receipt scan", value: "Partial (page limit)" });
    }
    return {
      details: [
        { title: "Balance", rows: balanceRows },
        { title: "Spend", rows: spendRows },
      ],
      costUsage: {
        currency: "USD",
        historyDays: 1,
        windowEnd: localToday,
        entries: [
          {
            date: localToday,
            inputTokens,
            outputTokens,
            cacheReadTokens,
            cacheWriteTokens,
            reasoningTokens,
            requests: paidReceipts,
            cost: spentToday,
          },
        ],
      },
      identity: { loginMethod: "API key" },
      dataConfidence: "exact",
    };
  },
});
