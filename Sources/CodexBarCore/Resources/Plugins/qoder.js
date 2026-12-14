defineProvider({
  id: "qoder",
  name: "Qoder",
  endpoints: ["https://qoder.com", "https://qoder.com.cn"],
  settings: [
    { key: "REQUEST_TIMEOUT", title: "Request timeout", type: "plain" },
    { key: "REQUEST_DEADLINE_MILLIS", title: "Request deadline", type: "plain" },
    { key: "CREDITS_UNIT", title: "Credits", type: "plain" },
  ],
  capabilities: ["browser-cookies", "http-status"],
  cookieDomains: ["qoder.com", "qoder.com.cn"],
  async fetchUsage(ctx) {
    const startedAt = Date.now();
    const creditUnit = ctx.settings.get("CREDITS_UNIT") || "credits";
    const manual = ctx.browser.availability("qoder.com") === "manual";
    const fail = (message) => {
      throw ctx.fail.parseFailure(`Could not parse Qoder usage: ${message}`);
    };
    const field = (object, camel, snake) => object[camel] ?? object[snake];
    const number = (value) =>
      typeof value === "number" && Number.isFinite(value) ? value : fail("invalid quota number");
    const object = (value) => {
      if (!value || typeof value !== "object" || Array.isArray(value)) fail("invalid quota object");
      return value;
    };
    const format = (value) => ctx.format.number(value, { maximumFractionDigits: Number.isInteger(value) ? 0 : 2 });
    const clamp = (value) => Math.max(0, Math.min(100, value));
    const parseDate = (value) => {
      try {
        if (typeof value === "number")
          return value > 10000000000 ? ctx.date.unixMillis(value) : ctx.date.unixSeconds(value);
        if (typeof value === "string") return ctx.date.iso(value);
      } catch (error) {
        void error;
      }
      return undefined;
    };
    const parsePlanDate = (value) => {
      if (typeof value === "number" && (!Number.isFinite(value) || value <= 0)) return undefined;
      return parseDate(value);
    };
    const quota = (summary) => {
      object(summary);
      if (summary.unit != null && typeof summary.unit !== "string") fail("invalid quota unit");
      const used = number(field(summary, "usedValue", "used_value"));
      const total = number(field(summary, "limitValue", "limit_value"));
      const remainingValue = field(summary, "remainingValue", "remaining_value");
      const remaining = remainingValue == null ? Math.max(0, total - used) : number(remainingValue);
      const provided = field(summary, "usagePercentage", "usage_percentage");
      if (provided != null) number(provided);
      if (used < 0 || total < 0 || remaining < 0) fail("quota values must be nonnegative");
      return { used, total, remaining, provided };
    };
    const presentationQuota = (value) => {
      if (!value || typeof value !== "object" || Array.isArray(value)) return null;
      const used = value.used;
      const total = value.cap;
      const remainingValue = value.remaining;
      if (typeof used !== "number" || !Number.isFinite(used)) return null;
      if (typeof total !== "number" || !Number.isFinite(total)) return null;
      let remaining;
      if (remainingValue == null) {
        remaining = undefined;
      } else if (typeof remainingValue === "number" && Number.isFinite(remainingValue)) {
        remaining = remainingValue;
      } else {
        return null;
      }
      if (used < 0 || total < 0 || (remaining != null && remaining < 0)) return null;
      return { used, total, remaining };
    };
    const parseMember = (body, source) => {
      let root;
      try {
        root = JSON.parse(body);
      } catch (error) {
        void error;
        fail("invalid JSON");
      }
      if (!root || typeof root !== "object" || Array.isArray(root)) fail("invalid response");
      const container = object(field(root, "totalQuota", "total_quota"));
      const sharedContainer = field(root, "sharedQuota", "shared_quota");
      if (sharedContainer != null) object(sharedContainer);
      const base = quota(container && field(container, "quotaSummary", "quota_summary"));
      const sharedSummary = sharedContainer && field(sharedContainer, "quotaSummary", "quota_summary");
      const shared = sharedSummary == null ? null : quota(sharedSummary);
      const used = base.used + (shared?.used ?? 0);
      const total = base.total + (shared?.total ?? 0);
      const remaining = base.remaining + (shared?.remaining ?? 0);
      const provided = shared ? null : base.provided;
      if (total === 0 && (used !== 0 || remaining !== 0)) fail("zero total quota must have zero usage and remaining");
      const percentage = provided ?? (total > 0 ? (used / total) * 100 : 100);
      number(percentage);
      const resetsAt = parseDate(field(root, "nextResetAt", "next_reset_at"));
      return {
        snapshot: {
          primary: {
            usedPercent: clamp(percentage),
            resetsAt,
            resetDescription: `${format(used)} / ${format(total)} ${creditUnit}`,
          },
          identity: { loginMethod: source },
        },
        planTotal: total,
      };
    };
    const parseOrganization = (body, member) => {
      let root;
      try {
        root = JSON.parse(body);
      } catch (error) {
        void error;
        return null;
      }
      if (!root || typeof root !== "object" || Array.isArray(root)) return null;
      if (root.displayMode !== "qoder") return null;
      const usage = root.qoderUsage;
      if (!usage || typeof usage !== "object" || Array.isArray(usage)) return null;
      if (usage.usageType != null && usage.usageType !== "credits") return null;
      if (usage.userType !== "teams") return null;
      const orgValue = usage.orgResourcePackage;
      if (!orgValue || typeof orgValue !== "object" || Array.isArray(orgValue)) return null;
      if (orgValue.available === false) return null;
      const org = presentationQuota(orgValue);
      if (org == null || org.total <= 0) return null;

      let usedPercent;
      if (org.remaining != null && org.remaining > 0) {
        usedPercent = (1 - org.remaining / org.total) * 100;
      } else if (org.remaining === 0 || usage.isQuotaExceeded === true) {
        usedPercent = 100;
      } else {
        usedPercent = (org.used / org.total) * 100;
      }
      const refresh = parseDate(usage.refreshAt) ?? parseDate(usage.expiresAt) ?? member.snapshot.primary.resetsAt;
      let displayUsed;
      if (org.remaining != null) {
        displayUsed = Math.max(0, org.total - org.remaining);
      } else if (usage.isQuotaExceeded !== true) {
        displayUsed = org.used;
      }
      const secondary = { usedPercent: clamp(usedPercent) };
      if (displayUsed !== undefined) {
        secondary.resetDescription = `${format(displayUsed)} / ${format(org.total)} ${creditUnit}`;
      }
      return {
        primary: { ...member.snapshot.primary, usedPercent: 100, resetsAt: refresh },
        secondary,
        identity: member.snapshot.identity,
      };
    };
    const parseJSONObject = (body) => {
      try {
        const root = JSON.parse(body);
        if (!root || typeof root !== "object" || Array.isArray(root)) return null;
        return root;
      } catch (error) {
        void error;
        return null;
      }
    };
    const isEnterprisePresentation = (body) => {
      const root = parseJSONObject(body);
      return root != null && root.displayMode === "enterprise";
    };
    const parseSharedOrganization = (body) => {
      const root = parseJSONObject(body);
      if (root == null) return null;
      // `shared_quota` is the member-visible pool; `organization_pool` is organization-wide.
      const shared = field(root, "sharedQuota", "shared_quota");
      if (!shared || typeof shared !== "object" || Array.isArray(shared)) return null;
      const summary = field(shared, "quotaSummary", "quota_summary");
      let org;
      try {
        org = quota(summary);
      } catch (error) {
        void error;
        return null;
      }
      if (org.total <= 0) return null;
      if (org.remaining > org.total) return null;
      return org;
    };
    const parsePlanRefresh = (body) => {
      const root = parseJSONObject(body);
      if (root == null) return undefined;
      return (
        parsePlanDate(field(root, "nextRefreshDate", "next_refresh_date")) ??
        parsePlanDate(field(root, "endDate", "end_date"))
      );
    };
    const organizationSnapshot = (org, member, refresh) => {
      let usedPercent;
      if (org.remaining > 0) usedPercent = (1 - org.remaining / org.total) * 100;
      else usedPercent = 100;
      const displayUsed = Math.max(0, org.total - org.remaining);
      return {
        primary: {
          ...member.snapshot.primary,
          usedPercent: 100,
          resetsAt: refresh ?? member.snapshot.primary.resetsAt,
        },
        secondary: {
          usedPercent: clamp(usedPercent),
          resetDescription: `${format(displayUsed)} / ${format(org.total)} ${creditUnit}`,
        },
        identity: member.snapshot.identity,
      };
    };
    let rejected = false;
    let terminalError;
    const domains = ["qoder.com", "qoder.com.cn"].filter((domain) => ctx.browser.availability(domain) !== "off");
    const cached = [];
    for (const domain of domains) {
      for await (const session of ctx.browser.sessions(domain, { cachedOnly: true })) {
        cached.push({ domain, session });
        break;
      }
    }
    cached.sort((a, b) => (b.session.cachedAt ?? 0) - (a.session.cachedAt ?? 0));
    async function* candidates() {
      yield* cached;
      // Retain global then China profile order across the supported browsers.
      for (const domain of domains) {
        for await (const session of ctx.browser.sessions(domain)) yield { domain, session };
      }
    }
    const timeoutSeconds = Number(ctx.settings.get("REQUEST_TIMEOUT") || 15);
    const deadlineSetting = Number(ctx.settings.get("REQUEST_DEADLINE_MILLIS"));
    const deadlineAt = Number.isFinite(deadlineSetting) && deadlineSetting > 0 ? deadlineSetting : startedAt + 16000;
    const optionalTimeoutSeconds = () => {
      const remainingMs = deadlineAt - Date.now();
      const budgetSeconds = Math.floor((remainingMs - 500) / 1000);
      if (budgetSeconds < 1) return null;
      return Math.max(1, Math.min(3, timeoutSeconds, budgetSeconds));
    };
    for await (const { domain, session } of candidates()) {
      try {
        const headers = {
          Cookie: session.header,
          Accept: "application/json, text/plain, */*",
          "Accept-Language": "en-US,en;q=0.9",
          "User-Agent":
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36",
          Origin: session.origin,
          Referer: `${session.origin}/account/usage`,
          "X-Requested-With": "XMLHttpRequest",
          "Bx-V": "2.5.35",
        };
        const getOptional = async (path) => {
          const optionalTimeout = optionalTimeoutSeconds();
          if (optionalTimeout == null) return null;
          try {
            const response = await ctx.http.get(`${session.origin}${path}`, {
              timeoutSeconds: optionalTimeout,
              headers,
            });
            return response.status >= 200 && response.status < 300 ? response : null;
          } catch (error) {
            if (error.transportClass === "cancelled") throw error;
            return null;
          }
        };
        const response = await ctx.http.get(`${session.origin}/api/v2/me/usages/big_model_credits`, {
          timeoutSeconds,
          headers,
        });
        if (response.status === 401 || response.status === 403) {
          rejected = true;
          ctx.browser.rejectCookie(domain, session);
          if (manual)
            throw ctx.fail.authenticationExpired("Qoder session is invalid or expired. Please sign in to Qoder again.");
          continue;
        }
        if (response.status < 200 || response.status >= 300)
          throw ctx.fail.apiFailure(`Qoder API returned HTTP ${response.status}.`);
        const source = session.source.endsWith(` / ${domain}`) ? session.source : `${session.source} / ${domain}`;
        const member = parseMember(response.bodyText, source);
        if (member.planTotal > 0) return member.snapshot;

        // The supplemental requests are only for empty-member Teams shapes.
        // Keep headroom under the runtime deadline so optional requests cannot discard the member snapshot.
        // Presentation/shared-usage failures return the member snapshot below; a plan failure keeps the parsed balance.
        const presentationResponse = await getOptional("/sash/api/v2/me/usage");
        if (presentationResponse != null) {
          const presentation = parseOrganization(presentationResponse.bodyText, member);
          if (presentation != null) return presentation;
          if (isEnterprisePresentation(presentationResponse.bodyText)) {
            const organizationResponse = await getOptional("/api/v1/me/organization-shared-usages/big_model_credits");
            const organization =
              organizationResponse == null ? null : parseSharedOrganization(organizationResponse.bodyText);
            if (organization != null) {
              const planResponse = await getOptional("/api/v1/me/userplan");
              const refresh = planResponse == null ? undefined : parsePlanRefresh(planResponse.bodyText);
              return organizationSnapshot(organization, member, refresh);
            }
          }
        }
        return member.snapshot;
      } catch (error) {
        if (error.transportClass === "cancelled" || manual) throw error;
        terminalError = error;
      }
    }
    if (terminalError) throw terminalError;
    if (rejected)
      throw ctx.fail.authenticationExpired("Qoder session is invalid or expired. Please sign in to Qoder again.");
    throw ctx.fail.missingCredential(
      `Qoder session cookie not found. Sign in to qoder.com or qoder.com.cn. Supported browsers: ${ctx.browser.supportedBrowsers}. Or paste a Cookie header.`,
    );
  },
});
