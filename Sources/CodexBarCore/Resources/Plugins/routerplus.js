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
const PASS_MODEL = "deepseek/deepseek-v4.1-flash-1214";
const PASS_PRICES = { input: 0.3, cachedInput: 0.006, output: 1.2 };
const PASS_PLANS = {
  pass: { id: "pass", name: "Pass", allowanceUsd: 125 },
  plus: { id: "plus", name: "Pass Plus", allowanceUsd: 260 },
  max: { id: "max", name: "Pass Max", allowanceUsd: 1500 },
};

function daysInMonth(year, month) {
  return new Date(Date.UTC(year, month + 1, 0)).getUTCDate();
}

function passPeriodStart(now, renewalDay) {
  const year = now.getUTCFullYear();
  const month = now.getUTCMonth();
  const day = now.getUTCDate();
  const current = Math.min(renewalDay, daysInMonth(year, month));
  if (day >= current) return new Date(Date.UTC(year, month, current));
  const previousYear = month === 0 ? year - 1 : year;
  const previousMonth = month === 0 ? 11 : month - 1;
  return new Date(
    Date.UTC(previousYear, previousMonth, Math.min(renewalDay, daysInMonth(previousYear, previousMonth))),
  );
}

function nextRenewalDate(now, renewalDay) {
  const year = now.getUTCFullYear();
  const month = now.getUTCMonth();
  const day = now.getUTCDate();
  const current = Math.min(renewalDay, daysInMonth(year, month));
  if (day < current) return new Date(Date.UTC(year, month, current));
  const nextYear = month === 11 ? year + 1 : year;
  const nextMonth = month === 11 ? 0 : month + 1;
  return new Date(Date.UTC(nextYear, nextMonth, Math.min(renewalDay, daysInMonth(nextYear, nextMonth))));
}

function isoDay(date) {
  return date.toISOString().slice(0, 10);
}

function renewalDateFromLabel(label, now) {
  const match = label.match(/([A-Za-z]+)\s+(\d{1,2})/);
  if (!match) return undefined;
  const months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"];
  const month = months.indexOf(match[1].slice(0, 3).toLowerCase());
  const day = Number(match[2]);
  if (month < 0 || !Number.isInteger(day) || day < 1) return undefined;
  let year = now.getUTCFullYear();
  if (jsDaysIn(year, month) < day) return undefined;
  const today = Date.UTC(year, now.getUTCMonth(), now.getUTCDate());
  if (Date.UTC(year, month, day) < today) year += 1;
  if (jsDaysIn(year, month) < day) return undefined;
  return new Date(Date.UTC(year, month, day));
}

function jsDaysIn(year, month) {
  return new Date(Date.UTC(year, month + 1, 0)).getUTCDate();
}

function parseDollarAmount(raw) {
  const cleaned = raw.replace(/,/g, "");
  if (!/^[0-9]+(?:\.[0-9]+)?$/.test(cleaned)) return undefined;
  const amount = Number(cleaned);
  return Number.isFinite(amount) ? amount : undefined;
}

function parsePassPage(html, now) {
  if (!html || /data-auth="out"/.test(html)) return undefined;
  const used = html.match(
    /<h2>([^<]+)<\/h2>\s*<div class="ps-used">\s*(?:Under\s+)?\$([0-9][0-9,]*(?:\.[0-9]+)?)\s*<small>of \$([0-9][0-9,]*(?:\.[0-9]+)?) used<\/small>/,
  );
  if (!used) return undefined;
  const planName = used[1].trim().replace(/^RouterPlus\s+/i, "");
  const usedUsd = parseDollarAmount(used[2]);
  const allowanceUsd = parseDollarAmount(used[3]);
  if (!planName || usedUsd === undefined || allowanceUsd === undefined || allowanceUsd <= 0) return undefined;
  const renewsMatch = html.match(/<div class="ps-facts">[\s\S]*?<span>(?:Renews|Ends|Cancels|Expires) ([^<]+)<\/span>/);
  const renews = renewsMatch ? renewsMatch[1].trim() : undefined;
  const resetsAt = renews ? renewalDateFromLabel(renews, now) : undefined;
  return { planName, usedUsd, allowanceUsd, ...(renews ? { renews } : {}), ...(resetsAt ? { resetsAt } : {}) };
}

async function fetchActivityPassUsage(ctx, now, renewalDay, planName, allowanceUsd) {
  const managementKey = (ctx.settings.getSecret("ROUTERPLUS_MANAGEMENT_KEY") || "").trim();
  if (!managementKey) return undefined;
  const from = isoDay(passPeriodStart(now, renewalDay));
  const to = isoDay(now);
  const url =
    `https://api.routerplus.com/v1/activity?group_by=day&from=${from}&to=${to}` +
    `&model=${encodeURIComponent(PASS_MODEL)}`;
  const record = (value) => (value && typeof value === "object" && !Array.isArray(value) ? value : undefined);
  try {
    const response = await ctx.http.get(url, {
      headers: { Authorization: `Bearer ${managementKey}` },
      omitAuth: true,
      timeoutSeconds: 10,
    });
    if (response.status !== 200) return undefined;
    const body = record(JSON.parse(response.bodyText));
    if (!body || !Array.isArray(body.data)) return undefined;
    let inputTokens = 0;
    let cachedTokens = 0;
    let outputTokens = 0;
    for (const entry of body.data) {
      const row = record(entry);
      if (!row) return undefined;
      const amount = (value) => {
        if (value === null || value === undefined) return 0;
        return typeof value === "number" && Number.isFinite(value) && value >= 0 ? value : undefined;
      };
      const input = amount(row.input_tokens);
      const cached = amount(row.cached_input_tokens);
      const output = amount(row.output_tokens);
      if (input === undefined || cached === undefined || output === undefined) return undefined;
      inputTokens += input;
      cachedTokens += cached;
      outputTokens += output;
    }
    const nonCached = Math.max(0, inputTokens - cachedTokens);
    const usedUsd =
      (nonCached * PASS_PRICES.input + cachedTokens * PASS_PRICES.cachedInput + outputTokens * PASS_PRICES.output) /
      1000000;
    return { planName, usedUsd, allowanceUsd, resetsAt: nextRenewalDate(now, renewalDay) };
  } catch (error) {
    void error;
    return undefined;
  }
}

async function fetchConsolePassUsage(ctx, now) {
  let cookie = (ctx.settings.getSecret("ROUTERPLUS_SESSION_COOKIE") || "").trim();
  if (!cookie) return undefined;
  cookie = cookie.replace(/^cookie:\s*/i, "").trim();
  if (!cookie) return undefined;
  try {
    const response = await ctx.http.get("https://app.routerplus.com/console/pass", {
      headers: { Cookie: cookie, Accept: "text/html" },
      omitAuth: true,
      timeoutSeconds: 10,
    });
    if (response.status !== 200) return undefined;
    return parsePassPage(response.bodyText, now);
  } catch (error) {
    void error;
    return undefined;
  }
}

defineProvider({
  id: "routerplus",
  name: "RouterPlus",
  endpoints: ["https://api.routerplus.com", "https://app.routerplus.com"],
  auth: { type: "x-api-key", secret: "ROUTERPLUS_API_KEY" },
  settings: [
    { key: "ROUTERPLUS_API_KEY", title: "API key", type: "secure" },
    { key: "ROUTERPLUS_MANAGEMENT_KEY", title: "Management API key", type: "secure" },
    { key: "ROUTERPLUS_SESSION_COOKIE", title: "Console session cookie", type: "secure" },
    { key: "ROUTERPLUS_PASS_PLAN", title: "Pass plan", type: "plain" },
    { key: "ROUTERPLUS_PASS_RENEWAL_DAY", title: "Pass renewal day", type: "plain" },
    { key: "ROUTERPLUS_PASS_ALLOWANCE_USD", title: "Pass allowance (USD)", type: "plain" },
    { key: "MESSAGES", title: "RouterPlus", type: "plain" },
  ],
  capabilities: ["http-status"],
  async fetchUsage(ctx) {
    const messages = JSON.parse(ctx.settings.get("MESSAGES") || "{}");
    const message = (key) => messages[key] || key;
    const setting = (key) => (ctx.settings.get(key) || "").trim();
    const fail = () => {
      throw ctx.fail.parseFailure(
        message("RouterPlus returned an unrecognized response. Update CodexBar and try again."),
      );
    };
    const record = (value) => (value && typeof value === "object" && !Array.isArray(value) ? value : undefined);

    const planKey = setting("ROUTERPLUS_PASS_PLAN").toLowerCase();
    const plan = PASS_PLANS[planKey];
    if (planKey && !plan) throw ctx.fail.parseFailure(message("RouterPlus Pass plan must be pass, plus, or max."));
    let allowance = _nullishCoalesce(
      _optionalChain([plan, "optionalAccess", (_) => _.allowanceUsd]),
      () => PASS_PLANS.pass.allowanceUsd,
    );
    const allowanceRaw = setting("ROUTERPLUS_PASS_ALLOWANCE_USD");
    if (allowanceRaw) {
      const value = Number(allowanceRaw);
      if (!/^\d+(?:\.\d+)?$/.test(allowanceRaw) || !Number.isFinite(value) || value <= 0) {
        throw ctx.fail.parseFailure(message("RouterPlus Pass allowance must be a positive USD amount."));
      }
      allowance = value;
    }
    let renewalDay = 1;
    const renewalRaw = setting("ROUTERPLUS_PASS_RENEWAL_DAY");
    if (renewalRaw) {
      const value = Number(renewalRaw);
      if (!/^\d{1,2}$/.test(renewalRaw) || !Number.isInteger(value) || value < 1 || value > 31) {
        throw ctx.fail.parseFailure(message("RouterPlus Pass renewal day must be 1–31."));
      }
      renewalDay = value;
    }
    const planConfigured = Boolean(planKey || allowanceRaw || renewalRaw);
    const now = ctx.date.now();

    const response = await ctx.http.get("https://api.routerplus.com/v1/usage");
    if (response.status === 401) {
      throw ctx.fail.authenticationExpired(message("Check your RouterPlus API key in the console and try again."));
    }
    if (response.status === 403) {
      // A valid key can be refused for its region, an IP allowlist, an unverified email, or restricted usage.
      let wrongRegion = false;
      try {
        const error = _optionalChain([
          JSON,
          "access",
          (_2) => _2.parse,
          "call",
          (_3) => _3(response.bodyText),
          "optionalAccess",
          (_4) => _4.error,
        ]);
        wrongRegion =
          _optionalChain([error, "optionalAccess", (_5) => _5.metadata, "optionalAccess", (_6) => _6.error_type]) ===
            "wrong_region" || _optionalChain([error, "optionalAccess", (_7) => _7.code]) === "wrong_region";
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
    let recentPassUsage = 0;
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
      recentPassUsage += draw;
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
    if (!allNull && (balance === null || credited === null || spent === null)) return fail();

    const hasPassCredential = Boolean(
      (ctx.settings.getSecret("ROUTERPLUS_MANAGEMENT_KEY") || "").trim() ||
      (ctx.settings.getSecret("ROUTERPLUS_SESSION_COOKIE") || "").trim(),
    );
    const maybePass =
      passAttempts > 0 ||
      (balance === 0 && credited === 0 && spent === 0) ||
      allNull ||
      planConfigured ||
      hasPassCredential;
    let passUsage;
    if (maybePass) {
      const resolvedPlan = _nullishCoalesce(
        _optionalChain([plan, "optionalAccess", (_8) => _8.name]),
        () => PASS_PLANS.pass.name,
      );
      passUsage = await fetchActivityPassUsage(ctx, now, renewalDay, resolvedPlan, allowance);
      if (!passUsage) passUsage = await fetchConsolePassUsage(ctx, now);
      if (passUsage && !passUsage.resetsAt) {
        passUsage = { ...passUsage, resetsAt: nextRenewalDate(now, renewalDay) };
      }
    }
    if (allNull && passAttempts === 0 && !passUsage) {
      throw ctx.fail.parseFailure(
        message("RouterPlus did not report an account balance for this key. Use a key from the default workspace."),
      );
    }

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
    let primary;
    if (passUsage) {
      const remaining = Math.max(0, passUsage.allowanceUsd - passUsage.usedUsd);
      primary = {
        title: "RouterPlus Pass",
        usedPercent: ctx.pct(passUsage.usedUsd, passUsage.allowanceUsd),
        windowMinutes: 43200,
        resetDescription: `${ctx.format.usd(passUsage.usedUsd)} / ${ctx.format.usd(passUsage.allowanceUsd)}`,
        ...(passUsage.resetsAt ? { resetsAt: passUsage.resetsAt } : {}),
      };
      details.push({
        title: "RouterPlus Pass",
        rows: [
          { label: "Usage", value: ctx.format.usd(passUsage.usedUsd) },
          { label: "Limit", value: ctx.format.usd(passUsage.allowanceUsd) },
          { label: "Remaining", value: ctx.format.usd(remaining) },
          { label: "Plan", value: passUsage.planName },
        ],
      });
    } else if (passAttempts > 0) {
      details.push({
        title: "RouterPlus Pass (last 20)",
        rows: [
          { label: "Usage", value: ctx.format.usd(recentPassUsage) },
          { label: "Attempts", value: ctx.format.number(passAttempts) },
        ],
      });
    }
    return { primary, details, dataConfidence: "exact" };
  },
});
