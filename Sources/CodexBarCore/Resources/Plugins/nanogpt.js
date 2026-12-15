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

function parseBodyOrNull(text) {
  try {
    const decoded = JSON.parse(text);
    return decoded && typeof decoded === "object" && !Array.isArray(decoded) ? decoded : null;
  } catch (error) {
    void error;
    return null;
  }
}

defineProvider({
  id: "nanogpt",
  name: "NanoGPT",
  endpoints: ["https://nano-gpt.com", "https://api.nano-gpt.com"],
  dashboardURL: "https://nano-gpt.com/usage",
  auth: { type: "bearer", secret: "NANOGPT_API_KEY" },
  settings: [
    {
      key: "NANOGPT_API_KEY",
      title: "Management token or API key",
      subtitle: "Usage-only management token recommended. An inference API key also tries to show balance.",
      type: "secure",
    },
  ],
  capabilities: ["http-status"],
  snapshotPolicy: { percent: "preserve-overage" },
  async fetchUsage(ctx) {
    // The host enforces a 20 s whole-fetch deadline that starts before fetchUsage runs.
    const startedAt = Date.now();
    const HOST_DEADLINE_MS = 20000;
    const SAFETY_MARGIN_MS = 3000;

    const MGMT_URL = "https://nano-gpt.com/api/management/v1/subscription/usage";
    const INFER_URL = "https://api.nano-gpt.com/api/subscription/v1/usage";
    const BALANCE_URL = "https://api.nano-gpt.com/api/check-balance";

    const secret = (ctx.settings.getSecret("NANOGPT_API_KEY") || "").trim();
    if (!secret) throw ctx.fail.missingCredential("Set a NanoGPT management token or API key in Settings.");
    const isManagement = secret.indexOf("sk-nano-mgmt-") === 0;

    const header = (res, name) => {
      for (const key of Object.keys(res.headers)) {
        if (key.toLowerCase() === name) return res.headers[key];
      }
      return null;
    };
    const parseFail = () => {
      throw ctx.fail.parseFailure("NanoGPT returned an unrecognized response. Update CodexBar and try again.");
    };
    const parseBody = (text) => _nullishCoalesce(parseBodyOrNull(text), () => parseFail());
    // Absent and null stay unknown; a present wrong-typed number is a malformed payload.
    const strictNum = (value) => {
      if (value === undefined || value === null) return null;
      if (typeof value !== "number" || !Number.isFinite(value)) return parseFail();
      return value;
    };
    const fmt = (value) => ctx.format.number(value, { maximumFractionDigits: 0 });
    const record = (value) => (value && typeof value === "object" && !Array.isArray(value) ? value : null);

    // Quota GET gets most of the shared 20 s budget; the optional balance POST only runs if budget remains.
    const res = await ctx.http.get(isManagement ? MGMT_URL : INFER_URL, {
      timeoutSeconds: 12,
      retryPolicy: "transientIdempotent",
    });
    if (res.status === 401) {
      throw ctx.fail.authenticationExpired("NanoGPT rejected the token. Check it in Settings.");
    }
    if (res.status === 403) {
      const failure = parseBodyOrNull(res.bodyText);
      const nested = record(_optionalChain([failure, "optionalAccess", (_) => _.error]));
      const code =
        typeof _optionalChain([nested, "optionalAccess", (_2) => _2.code]) === "string"
          ? nested.code
          : _optionalChain([failure, "optionalAccess", (_3) => _3.code]);
      throw ctx.fail.permissionDenied(
        code === "insufficient_scope"
          ? "This NanoGPT management token lacks the usage:read scope. Create a Usage-only token."
          : "NanoGPT denied access. Check the token in Settings.",
      );
    }
    if (res.status === 429) {
      const delay = Number(header(res, "retry-after"));
      throw ctx.fail.rateLimited("NanoGPT is rate limiting requests. Try again later.", {
        retryAfterSeconds: Number.isFinite(delay) && delay > 0 ? Math.min(delay, 10) : 1,
      });
    }
    if (res.status >= 500) throw ctx.fail.providerUnavailable("NanoGPT is unavailable. Try refreshing later.");
    if (res.status !== 200) throw ctx.fail.apiFailure("NanoGPT request failed. Try refreshing later.");

    const body = parseBody(res.bodyText);
    const state = body.state;
    const limits = record(body.limits);
    if (
      typeof body.active !== "boolean" ||
      (state !== "active" && state !== "grace" && state !== "inactive") ||
      !limits
    ) {
      return parseFail();
    }

    const quota = (field) => {
      const value = body[field];
      const limit = strictNum(limits[field]);
      if (value === undefined || value === null) {
        return { configured: false, degraded: false, pct: null, used: null, remaining: null, limit, resetsAt: null };
      }
      const entry = record(value);
      if (!entry) return parseFail();
      if (entry.degraded !== undefined && entry.degraded !== null && typeof entry.degraded !== "boolean") {
        return parseFail();
      }
      const used = strictNum(entry.used);
      const remaining = strictNum(entry.remaining);
      const reported = strictNum(entry.percentUsed);
      let pct = reported !== null ? reported * 100 : null;
      if (pct === null && used !== null && limit !== null && limit > 0) pct = ctx.pct(used, limit);
      const resetMs = strictNum(entry.resetAt);
      return {
        configured: true,
        degraded: entry.degraded === true || pct === null,
        pct: pct !== null && pct >= 0 ? pct : null,
        used,
        remaining,
        limit,
        resetsAt: resetMs !== null && resetMs > 0 ? ctx.date.unixMillis(resetMs) : null,
      };
    };

    const daily = quota("dailyInputTokens");
    const weekly = quota("weeklyInputTokens");
    const images = quota("dailyImages");

    const win = (q, title, minutes) =>
      q.configured && !q.degraded && q.pct !== null
        ? { title, usedPercent: q.pct, windowMinutes: minutes, resetsAt: q.resetsAt }
        : null;

    const rows = [];
    rows.push({
      label: "Subscription",
      value: state === "active" ? "Active" : state === "grace" ? "Grace period" : "Inactive",
      severity: state === "grace" ? "warning" : null,
    });
    const quotaRow = (q, label) => {
      if (!q.configured) return;
      if (q.degraded || q.pct === null) {
        rows.push({ label, value: "Temporarily unavailable", severity: "warning" });
        return;
      }
      rows.push({
        label,
        value: q.used !== null && q.limit !== null ? `${fmt(q.used)} / ${fmt(q.limit)}` : `${fmt(q.pct)}%`,
        secondaryValue: q.remaining !== null ? `${fmt(Math.max(0, q.remaining))} left` : null,
        progress: Math.min(1, Math.max(0, q.pct / 100)),
        severity: q.pct >= 100 ? "critical" : q.pct >= 80 ? "warning" : "normal",
        usageValue: q.used,
      });
    };
    quotaRow(daily, "Daily input tokens");
    quotaRow(weekly, "Weekly input tokens");
    quotaRow(images, "Daily images");

    let renews = null;
    const period = record(body.period);
    const periodEndValue = _optionalChain([period, "optionalAccess", (_4) => _4.currentPeriodEnd]);
    if (periodEndValue !== undefined && periodEndValue !== null && typeof periodEndValue !== "string") {
      return parseFail();
    }
    const periodEnd = typeof periodEndValue === "string" ? periodEndValue : null;
    if (periodEnd && (state === "active" || state === "grace")) {
      try {
        const date = ctx.date.iso(periodEnd);
        renews = date;
        rows.push({ label: "Renews", value: ctx.format.monthDay(date) });
      } catch (error) {
        void error;
        renews = null;
      }
    }
    const routing = record(body.routing);
    if (!isManagement && typeof _optionalChain([routing, "optionalAccess", (_5) => _5.recommendedMode]) === "string") {
      rows.push({ label: "Routing", value: routing.recommendedMode });
    }

    const sections = [{ title: "Subscription", rows }];

    // Best-effort balance (inference keys only). Skipped when the remaining host budget is too small,
    // so a slow quota GET or a stalled POST can never cost us the quota data. Any failure omits the section.
    if (!isManagement) {
      const remainingMs = HOST_DEADLINE_MS - SAFETY_MARGIN_MS - (Date.now() - startedAt);
      const balanceTimeout = Math.min(4, Math.floor(remainingMs / 1000));
      if (balanceTimeout >= 2) {
        try {
          const b = await ctx.http.post(BALANCE_URL, {
            headers: { "x-api-key": secret },
            body: {},
            timeoutSeconds: balanceTimeout,
          });
          if (b.status === 200) {
            const balance = parseBodyOrNull(b.bodyText);
            const usd = parseFloat(
              typeof _optionalChain([balance, "optionalAccess", (_6) => _6.usd_balance]) === "string"
                ? balance.usd_balance
                : "",
            );
            const nano = parseFloat(
              typeof _optionalChain([balance, "optionalAccess", (_7) => _7.nano_balance]) === "string"
                ? balance.nano_balance
                : "",
            );
            const balRows = [];
            if (Number.isFinite(usd)) balRows.push({ label: "USD", value: ctx.format.usd(usd) });
            if (Number.isFinite(nano)) {
              balRows.push({ label: "NANO", value: ctx.format.number(nano, { maximumFractionDigits: 4 }) });
            }
            if (balRows.length) sections.push({ title: "Balance", rows: balRows });
          }
        } catch (error) {
          void error;
        }
      }
    }

    const configured = [daily, weekly, images].filter((q) => q.configured);
    const allDegraded = configured.length > 0 && configured.every((q) => q.degraded);
    // Degraded extra windows are omitted: the detail row carries the unavailable state.
    const extra =
      images.configured && !images.degraded && images.pct !== null
        ? [
            {
              id: "daily-images",
              title: "Daily images",
              usedPercent: images.pct,
              windowMinutes: 1440,
              resetsAt: images.resetsAt,
            },
          ]
        : null;

    return {
      primary: win(daily, "Daily input tokens", 1440),
      secondary: win(weekly, "Weekly input tokens", 10080),
      extraWindows: extra,
      subscriptionRenewsAt: renews,
      details: sections,
      dataConfidence: allDegraded ? "unknown" : "exact",
    };
  },
});
