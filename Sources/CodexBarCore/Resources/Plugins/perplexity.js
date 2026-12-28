// not Bend: upstream CodexBar runs bundled providers in JavaScriptCore and QuickJS.
defineProvider({
  id: "perplexity",
  name: "Perplexity",
  endpoints: ["https://www.perplexity.ai", "https://console.perplexity.ai"],
  settings: [{ key: "SESSION_COOKIE", title: "Environment session", type: "secure" }],
  capabilities: ["browser-cookies", "http-status"],
  cookieDomains: ["www.perplexity.ai", "console.perplexity.ai", "perplexity.ai"],
  async fetchUsage(ctx) {
    // Include consumer lookup and leave five seconds under the host deadline for scheduling and publishing.
    const refreshDeadline = Date.now() + 55_000;
    const domain = "www.perplexity.ai";
    const consoleDomain = "console.perplexity.ai";
    const maxConsoleOrganizations = 24;
    const consoleDetailConcurrency = 4;
    const userAgent =
      "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36";
    const policy = ctx.browser.availability(domain);
    if (policy === "off") throw ctx.fail.missingCredential("Perplexity cookies are disabled.");
    const names = [
      "__Secure-authjs.session-token",
      "authjs.session-token",
      "__Secure-next-auth.session-token",
      "next-auth.session-token",
    ];
    const cookies = (raw) => {
      if (!raw) return [];
      const text = raw.trim();
      if (!text.includes("=") && !text.includes(";")) return names.map((name) => `${name}=${text}`);
      const pairs = new Map();
      for (const part of text.replace(/^cookie:\s*/i, "").split(";")) {
        const separator = part.indexOf("=");
        if (separator < 1) continue;
        const name = part.slice(0, separator).trim();
        const value = part.slice(separator + 1).trim();
        if (value) pairs.set(name.toLowerCase(), { name, value });
      }
      for (const expected of names) {
        const direct = pairs.get(expected.toLowerCase());
        if (direct) return [`${direct.name}=${direct.value}`];
        const indexed = new Map();
        for (const [name, pair] of pairs) {
          if (!name.startsWith(`${expected.toLowerCase()}.`)) continue;
          const suffix = name.slice(expected.length + 1);
          if (!/^[+-]?\d+$/.test(suffix)) continue;
          const index = Number(suffix);
          if (Number.isSafeInteger(index) && index >= 0) indexed.set(index, { index, ...pair });
        }
        const chunks = [...indexed.values()].sort((a, b) => a.index - b.index);
        if (chunks.length && chunks.every((chunk, index) => chunk.index === index)) {
          return [
            `${chunks[0].name.slice(0, chunks[0].name.lastIndexOf("."))}=${chunks.map((chunk) => chunk.value).join("")}`,
          ];
        }
      }
      return [];
    };
    const isRecord = (value) => value !== null && typeof value === "object" && !Array.isArray(value);
    const isNoUBBCustomer = (bodyText) => {
      try {
        return JSON.parse(bodyText)?.detail?.error_code === "no_ubb_customer";
      } catch {
        return false;
      }
    };
    const fetchConsoleBalances = async () => {
      const json = (text) => {
        try {
          return JSON.parse(text);
        } catch {
          throw ctx.fail.parseFailure("Failed to parse Perplexity API Console response.");
        }
      };
      const checkStatus = (status) => {
        if (status === 429) throw ctx.fail.rateLimited("Perplexity API Console rate limit reached. Try again later.");
        if (status >= 500)
          throw ctx.fail.providerUnavailable("Perplexity API Console is unavailable. Try again later.");
        if (status === 403) throw ctx.fail.permissionDenied("Perplexity API Console organization access was denied.");
        if (status !== 200) throw ctx.fail.apiFailure(`Perplexity API Console error: HTTP ${status}`);
      };
      const name = (value) => (typeof value === "string" ? value.trim() || undefined : undefined);
      let consoleRejected = false;
      const attemptedConsole = new Set();
      for await (const session of ctx.browser.sessions(consoleDomain)) {
        for (const cookie of cookies(session.header)) {
          if (attemptedConsole.has(cookie)) continue;
          attemptedConsole.add(cookie);
          const get = (suffix) => {
            const remaining = (refreshDeadline - Date.now()) / 1000;
            if (remaining < 1) throw ctx.fail.apiFailure("Perplexity API Console refresh budget exhausted. Try again.");
            return ctx.http.get(
              `https://${consoleDomain}/rest/pplx-api/v2/groups${suffix}?version=2.18&source=default`,
              {
                timeoutSeconds: Math.min(10, remaining),
                headers: {
                  Cookie: cookie,
                  Accept: "application/json",
                  Origin: `https://${consoleDomain}`,
                  Referer: `https://${consoleDomain}/`,
                  "User-Agent": userAgent,
                },
              },
            );
          };
          const response = await get("");
          if (response.status === 401 || response.status === 403) {
            consoleRejected = true;
            continue;
          }
          checkStatus(response.status);
          const list = json(response.bodyText);
          if (!isRecord(list) || !Array.isArray(list.orgs)) {
            throw ctx.fail.parseFailure("Perplexity API Console response is missing its organizations.");
          }
          const orgs = new Map();
          for (const org of list.orgs) {
            if (
              !isRecord(org) ||
              typeof org.api_org_id !== "string" ||
              !/^[A-Za-z0-9_-]{1,128}$/.test(org.api_org_id)
            ) {
              throw ctx.fail.parseFailure("Perplexity API Console returned an invalid organization ID.");
            }
            if (!orgs.has(org.api_org_id) || org.is_default_org === true) orgs.set(org.api_org_id, org);
          }
          if (!orgs.size) throw ctx.fail.apiFailure("Perplexity API Console returned no API organizations.");
          if (orgs.size > maxConsoleOrganizations) {
            throw ctx.fail.apiFailure("Perplexity API Console returned too many organizations to refresh together.");
          }
          const ordered = [...orgs.values()].sort(
            (a, b) => Number(b.is_default_org === true) - Number(a.is_default_org === true),
          );
          const rows = [];
          let expired = false;
          let organization;
          const detail = async (org, index) => {
            const response = await get(`/${encodeURIComponent(org.api_org_id)}`);
            if (response.status === 401) {
              expired = true;
              return undefined;
            }
            checkStatus(response.status);
            const data = json(response.bodyText);
            const balance = data?.customerInfo?.balance;
            if (
              !isRecord(data) ||
              !isRecord(data.customerInfo) ||
              typeof balance !== "number" ||
              !Number.isFinite(balance)
            ) {
              throw ctx.fail.parseFailure("Perplexity API Console returned an invalid organization balance.");
            }
            const label = name(org.display_name) ?? name(data.apiOrganization?.display_name);
            if (ordered.length === 1) organization = label;
            return {
              label: label ?? (ordered.length === 1 ? "Balance" : `Organization ${index + 1}`),
              value: ctx.format.usd(balance),
            };
          };
          for (let offset = 0; offset < ordered.length; offset += consoleDetailConcurrency) {
            rows.push(
              ...(await Promise.all(
                ordered
                  .slice(offset, offset + consoleDetailConcurrency)
                  .map((org, index) => detail(org, offset + index)),
              )),
            );
            if (expired) break;
          }
          if (expired) {
            consoleRejected = true;
            continue;
          }
          return {
            details: [{ title: "API balance", rows }],
            identity: { organization, loginMethod: "API Console" },
            dataConfidence: "exact",
          };
        }
        ctx.browser.rejectCookie(consoleDomain, session);
      }
      if (consoleRejected) {
        throw ctx.fail.authenticationExpired(
          "Perplexity API Console session expired. Sign in at console.perplexity.ai and refresh.",
        );
      }
      const browsers = ctx.browser.supportedBrowsers;
      const automatic = browsers && browsers !== "none on this platform";
      if (policy === "manual") {
        throw ctx.fail.missingCredential(
          "Manual cookie headers only apply to www.perplexity.ai; " +
            (automatic ? `switch Cookie source to Automatic (supported browsers: ${browsers}) or ` : "") +
            "check API balances at console.perplexity.ai.",
        );
      }
      throw ctx.fail.missingCredential(
        automatic
          ? "Perplexity account has no consumer credits. Sign in at console.perplexity.ai to read API organization balances."
          : "Automatic browser import is unavailable on this platform; check API balances at console.perplexity.ai.",
      );
    };
    let rejected = false;
    let noUBBCustomer = false;
    let consumerHeaders;
    const attempted = new Set();
    const attempt = async (header) => {
      for (const cookie of cookies(header)) {
        if (attempted.has(cookie)) continue;
        attempted.add(cookie);
        const headers = {
          Cookie: cookie,
          Origin: `https://${domain}`,
          Referer: `https://${domain}/account/usage`,
          "User-Agent": userAgent,
        };
        const response = await ctx.http.get(`https://${domain}/rest/billing/credits?version=2.18&source=default`, {
          timeoutSeconds: 15,
          headers,
        });
        if (response.status === 401 || response.status === 403) {
          rejected = true;
          continue;
        }
        if (response.status === 404 && isNoUBBCustomer(response.bodyText)) {
          noUBBCustomer = true;
          return undefined;
        }
        if (response.status !== 200) throw ctx.fail.apiFailure(`Perplexity API error: HTTP ${response.status}`);
        consumerHeaders = headers;
        try {
          return JSON.parse(response.bodyText);
        } catch (error) {
          void error;
          throw ctx.fail.parseFailure("Failed to parse Perplexity usage data: invalid JSON");
        }
      }
      return undefined;
    };
    let data;
    for await (const session of ctx.browser.sessions(domain)) {
      data = await attempt(session.header);
      if (data !== undefined || noUBBCustomer) break;
      ctx.browser.rejectCookie(domain, session);
    }
    if (noUBBCustomer) return await fetchConsoleBalances();
    if (data === undefined && policy !== "manual") data = await attempt(ctx.settings.getSecret("SESSION_COOKIE"));
    if (noUBBCustomer) return await fetchConsoleBalances();
    if (data === undefined) {
      if (rejected)
        throw ctx.fail.authenticationExpired("Perplexity session token is invalid or expired. Please log in again.");
      throw ctx.fail.missingCredential(
        "Perplexity session token is missing or invalid. Please log into Perplexity in your browser.",
      );
    }
    const fail = () => {
      throw ctx.fail.parseFailure("Failed to parse Perplexity usage data: invalid credit fields");
    };
    const number = (value) => (typeof value === "number" && Number.isFinite(value) ? value : fail());
    if (!data || typeof data !== "object" || Array.isArray(data)) fail();
    const balance = number(data.balance_cents ?? data.balanceCents);
    const renewal = number(data.renewal_date_ts ?? data.renewalDateTs);
    const purchasedField = number(data.current_period_purchased_cents ?? data.currentPeriodPurchasedCents);
    let remaining = number(data.total_usage_cents ?? data.totalUsageCents);
    const grants = data.credit_grants ?? data.creditGrants;
    if (!Array.isArray(grants)) fail();
    for (const grant of grants) {
      if (!grant || typeof grant.type !== "string") fail();
      number(grant.amount_cents ?? grant.amountCents);
      const expiry = grant.expires_at_ts ?? grant.expiresAtTs;
      if (expiry !== undefined && expiry !== null) number(expiry);
    }
    const sum = (values) =>
      Math.max(
        0,
        values.reduce((total, grant) => total + (grant.amount_cents ?? grant.amountCents), 0),
      );
    const recurring = sum(grants.filter((grant) => grant.type === "recurring"));
    const promoGrants = grants.filter(
      (grant) =>
        grant.type === "promotional" &&
        (grant.expires_at_ts ?? grant.expiresAtTs ?? Infinity) > ctx.date.nowMillis() / 1000,
    );
    const promo = sum(promoGrants);
    const purchased = Math.max(sum(grants.filter((grant) => grant.type === "purchased")), purchasedField, 0);
    const recurringUsed = Math.min(remaining, recurring);
    remaining -= recurringUsed;
    const purchasedUsed = Math.min(remaining, purchased);
    remaining -= purchasedUsed;
    const promoUsed = Math.min(remaining, promo);
    const optional = (value) => (value === undefined || value === null ? undefined : number(value));
    const orgDraws = optional(data.org_pool_draws_cents ?? data.orgPoolDrawsCents);
    const orgCap = optional(data.org_user_cap_cents ?? data.orgUserCapCents);
    const orgDepleted = data.is_org_pool_depleted ?? data.isOrgPoolDepleted;
    if (orgDepleted !== undefined && orgDepleted !== null && typeof orgDepleted !== "boolean") fail();
    const promoExpiry = promoGrants
      .map((grant) => grant.expires_at_ts ?? grant.expiresAtTs)
      .filter(Number.isFinite)
      .sort((a, b) => a - b)[0];
    const integer = (value) => BigInt(value).toString();
    const description = (used, total, unit) =>
      Number.isFinite(used) && Number.isFinite(total)
        ? `${integer(Math.sign(used) * Math.round(Math.abs(used)))}/${integer(Math.trunc(total))} ${unit}`
        : undefined;
    const percent = (used, total) => (total > 0 ? Math.max(0, Math.min(100, (used / total) * 100)) : 100);
    const promoDescription = description(promoUsed, promo, "bonus");
    let extraWindows;
    if (orgDraws !== undefined || orgCap !== undefined) {
      // Org members draw on the organization pool after seat credits. balance_cents is the account's total
      // available credits, so the org share is whatever the personal pools do not cover.
      const orgUsed = Math.max(0, orgDraws ?? 0);
      const personalLeft = recurring - recurringUsed + (purchased - purchasedUsed) + (promo - promoUsed);
      const orgAvailable = orgDepleted === true ? 0 : Math.max(0, balance - personalLeft);
      extraWindows = [
        {
          id: "org-credits",
          title: "Organization",
          window: {
            usedPercent: percent(orgUsed, orgUsed + orgAvailable),
            resetDescription: description(orgUsed, orgUsed + orgAvailable, "credits"),
          },
        },
      ];
    }
    // Free usage does not consume any of the paid pools. Never delay those past the refresh budget.
    const timeoutSeconds = Math.min(5, (refreshDeadline - Date.now()) / 1000);
    if (timeoutSeconds >= 1) {
      try {
        const response = await ctx.http.get(
          `https://${domain}/rest/billing/quota/transparent-allowances?version=2.18&source=default`,
          { headers: consumerHeaders, timeoutSeconds },
        );
        const allowances = response.status === 200 ? JSON.parse(response.bodyText)?.allowances : undefined;
        const engineering = Array.isArray(allowances)
          ? allowances.find((entry) => entry?.scope === "perplexity_for_eng")
          : undefined;
        const used = engineering?.used_cents;
        const limit = engineering?.limit_cents;
        if (Number.isFinite(used) && used >= 0 && Number.isFinite(limit) && limit >= 1) {
          extraWindows ??= [];
          extraWindows.push({
            id: "perplexity-for-eng",
            title: "Perplexity for Engineering",
            window: { usedPercent: percent(used, limit), resetDescription: description(used, limit, "credits") },
          });
        }
      } catch {
        // A missing or malformed optional response must not hide the account's credit balance.
      }
    }
    return {
      primary:
        recurring > 0
          ? {
              usedPercent: percent(recurringUsed, recurring),
              resetsAt: ctx.date.unixSeconds(renewal),
              resetDescription: description(recurringUsed, recurring, "credits"),
            }
          : promo > 0 || purchased > 0
            ? undefined
            : { usedPercent: 100, resetsAt: ctx.date.unixSeconds(renewal), resetDescription: "0/0 credits" },
      secondary: {
        usedPercent: percent(promoUsed, promo),
        resetDescription:
          promoExpiry !== undefined && promoDescription !== undefined
            ? `${promoDescription} · exp. ${ctx.format.monthDay(new Date(promoExpiry * 1000))}`
            : promoDescription,
      },
      tertiary: {
        usedPercent: percent(purchasedUsed, purchased),
        resetDescription: description(purchasedUsed, purchased, "credits"),
      },
      extraWindows,
      identity: { loginMethod: recurring <= 0 ? undefined : recurring < 5000 ? "Pro" : "Max" },
    };
  },
});
