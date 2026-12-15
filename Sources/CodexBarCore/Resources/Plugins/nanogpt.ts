// NanoGPT: subscription quotas (management token or inference key) + optional balance (inference key only).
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
    const MGMT_URL = "https://nano-gpt.com/api/management/v1/subscription/usage";
    const INFER_URL = "https://api.nano-gpt.com/api/subscription/v1/usage";
    const BALANCE_URL = "https://api.nano-gpt.com/api/check-balance";

    const secret = (ctx.settings.getSecret("NANOGPT_API_KEY") || "").trim();
    if (!secret) throw ctx.fail.missingCredential("Set a NanoGPT management token or API key in Settings.");
    const isManagement = secret.indexOf("sk-nano-mgmt-") === 0;

    const header = (res, name) => {
      const headers = res.headers || {};
      for (const k of Object.keys(headers)) if (k.toLowerCase() === name) return headers[k];
      return null;
    };
    const parseFail = () => {
      throw ctx.fail.parseFailure("NanoGPT returned an unrecognized response. Update CodexBar and try again.");
    };
    const parseBody = (text) => {
      try {
        const v = JSON.parse(text);
        return v && typeof v === "object" && !Array.isArray(v) ? v : parseFail();
      } catch (e) {
        void e;
        return parseFail();
      }
    };

    const res = await ctx.http.get(isManagement ? MGMT_URL : INFER_URL, {
      timeoutSeconds: 20,
      retryPolicy: "transientIdempotent",
    });
    if (res.status === 401) throw ctx.fail.authenticationExpired("NanoGPT rejected the token. Check it in Settings.");
    if (res.status === 403) {
      let code = "";
      try {
        const b = JSON.parse(res.bodyText);
        code = (b && (b.code || (b.error && b.error.code))) || "";
      } catch (e) {
        void e;
      }
      throw ctx.fail.permissionDenied(
        code === "insufficient_scope"
          ? "This NanoGPT management token lacks the usage:read scope. Create a Usage-only token."
          : "NanoGPT denied access. Check the token in Settings.",
      );
    }
    if (res.status === 429) {
      const ra = Number(header(res, "retry-after"));
      throw ctx.fail.rateLimited(
        "NanoGPT is rate limiting requests. Try again later.",
        Number.isFinite(ra) && ra > 0 ? { retryAfterSeconds: ra } : undefined,
      );
    }
    if (res.status >= 500) throw ctx.fail.providerUnavailable("NanoGPT is unavailable. Try refreshing later.");
    if (res.status !== 200) throw ctx.fail.apiFailure("NanoGPT request failed. Try refreshing later.");
    const body = parseBody(res.bodyText);
    const state = body.state;
    if (
      typeof body.active !== "boolean" ||
      (state !== "active" && state !== "grace" && state !== "inactive") ||
      !body.limits ||
      typeof body.limits !== "object" ||
      Array.isArray(body.limits)
    )
      return parseFail();

    const num = (v) => (typeof v === "number" && Number.isFinite(v) ? v : null);
    const fmt = (v) => ctx.format.number(v, { maximumFractionDigits: 0 });
    const limits = body.limits;

    const quota = (field) => {
      const v = body[field];
      const limit = num(limits[field]);
      if (v === undefined || v === null) {
        return { configured: false, degraded: false, pct: null, used: null, remaining: null, limit, resetsAt: null };
      }
      if (typeof v !== "object" || Array.isArray(v)) return parseFail();
      const used = num(v.used);
      const remaining = num(v.remaining);
      let pct = num(v.percentUsed) !== null ? v.percentUsed * 100 : null;
      if (pct === null && used !== null && limit !== null && limit > 0) pct = ctx.pct(used, limit);
      const resetMs = num(v.resetAt);
      return {
        configured: true,
        degraded: v.degraded === true || pct === null,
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
      if (q.degraded) {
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
    const pe = body.period && typeof body.period.currentPeriodEnd === "string" ? body.period.currentPeriodEnd : null;
    if (pe && (state === "active" || state === "grace")) {
      try {
        renews = ctx.date.iso(pe);
        rows.push({ label: "Renews", value: ctx.format.monthDay(renews) });
      } catch (e) {
        void e;
        renews = null;
      }
    }
    if (!isManagement && body.routing && typeof body.routing.recommendedMode === "string")
      rows.push({ label: "Routing", value: body.routing.recommendedMode });

    const sections = [{ title: "Subscription", rows }];

    // Best-effort balance (inference keys only). Any failure just omits the section.
    if (!isManagement) {
      try {
        const b = await ctx.http.post(BALANCE_URL, {
          headers: { "x-api-key": secret },
          body: {},
          timeoutSeconds: 15,
        });
        if (b.status === 200) {
          const bal = JSON.parse(b.bodyText);
          const usd = parseFloat(bal && bal.usd_balance);
          const nano = parseFloat(bal && bal.nano_balance);
          const balRows = [];
          if (Number.isFinite(usd)) balRows.push({ label: "USD", value: ctx.format.usd(usd) });
          if (Number.isFinite(nano))
            balRows.push({ label: "NANO", value: ctx.format.number(nano, { maximumFractionDigits: 4 }) });
          if (balRows.length) sections.push({ title: "Balance", rows: balRows });
        }
      } catch (e) {
        void e;
      }
    }

    const configured = [daily, weekly, images].filter((q) => q.configured);
    const allDegraded = configured.length > 0 && configured.every((q) => q.degraded);
    const extra = images.configured
      ? [
          images.degraded
            ? {
                id: "daily-images",
                title: "Daily images",
                usageKnown: false,
                usedPercent: 0,
                windowMinutes: 1440,
                resetsAt: images.resetsAt,
              }
            : {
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
