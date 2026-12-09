defineProvider({
  id: "perplexity",
  name: "Perplexity",
  endpoints: ["https://www.perplexity.ai", "https://console.perplexity.ai"],
  settings: [{ key: "SESSION_COOKIE", title: "Environment session", type: "secure" }],
  capabilities: ["browser-cookies", "http-status"],
  cookieDomains: ["www.perplexity.ai", "console.perplexity.ai"],
  async fetchUsage(ctx) {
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
        const parsed = JSON.parse(bodyText);
        return isRecord(parsed) && isRecord(parsed.detail) && parsed.detail.error_code === "no_ubb_customer";
      } catch (error) {
        void error;
        return false;
      }
    };
    const fetchConsoleBalances = async () => {
      const parseConsoleJSON = (bodyText, message) => {
        try {
          return JSON.parse(bodyText);
        } catch (error) {
          void error;
          throw ctx.fail.parseFailure(message);
        }
      };
      const classifyConsoleStatus = (status, isDetail) => {
        if (status === 429) {
          throw ctx.fail.rateLimited("Perplexity API Console rate limit reached. Try again later.");
        }
        if (status >= 500) {
          throw ctx.fail.providerUnavailable("Perplexity API Console is unavailable. Try again later.");
        }
        if (isDetail && status === 403) {
          throw ctx.fail.permissionDenied("Perplexity API Console access to this organization was denied.");
        }
        if (status !== 200) throw ctx.fail.apiFailure(`Perplexity API Console error: HTTP ${status}`);
      };
      const trimmedString = (value) => (typeof value === "string" && value.trim() ? value.trim() : undefined);
      let consoleRejected = false;
      const consoleAttempted = new Set();
      for await (const session of ctx.browser.sessions(consoleDomain)) {
        for (const cookie of cookies(session.header)) {
          if (consoleAttempted.has(cookie)) continue;
          consoleAttempted.add(cookie);
          const consoleHeaders = {
            Cookie: cookie,
            Accept: "application/json",
            Origin: `https://${consoleDomain}`,
            Referer: `https://${consoleDomain}/`,
            "User-Agent": userAgent,
          };
          const listResponse = await ctx.http.get(
            `https://${consoleDomain}/rest/pplx-api/v2/groups?version=2.18&source=default`,
            { timeoutSeconds: 10, headers: consoleHeaders },
          );
          if (listResponse.status === 401 || listResponse.status === 403) {
            consoleRejected = true;
            continue;
          }
          classifyConsoleStatus(listResponse.status, false);
          const listPayload = parseConsoleJSON(
            listResponse.bodyText,
            "Failed to parse Perplexity API Console organizations: invalid JSON",
          );
          if (!isRecord(listPayload) || !Array.isArray(listPayload.orgs)) {
            throw ctx.fail.parseFailure("Failed to parse Perplexity API Console organizations: missing orgs list");
          }
          const orgs = [];
          const seenOrgIDs = new Map();
          for (const entry of listPayload.orgs) {
            if (!isRecord(entry)) {
              throw ctx.fail.parseFailure("Failed to parse Perplexity API Console organizations: invalid entry");
            }
            const orgID = trimmedString(entry.api_org_id);
            if (!orgID || !/^[A-Za-z0-9_-]{1,128}$/.test(orgID)) {
              throw ctx.fail.parseFailure("Failed to parse Perplexity API Console organizations: invalid api_org_id");
            }
            if (
              entry.display_name !== undefined &&
              entry.display_name !== null &&
              typeof entry.display_name !== "string"
            ) {
              throw ctx.fail.parseFailure("Failed to parse Perplexity API Console organizations: invalid display_name");
            }
            if (
              entry.is_default_org !== undefined &&
              entry.is_default_org !== null &&
              typeof entry.is_default_org !== "boolean"
            ) {
              throw ctx.fail.parseFailure(
                "Failed to parse Perplexity API Console organizations: invalid is_default_org",
              );
            }
            const existing = seenOrgIDs.get(orgID);
            if (existing) {
              if (!existing.displayName) existing.displayName = trimmedString(entry.display_name);
              if (entry.is_default_org === true) existing.isDefault = true;
              continue;
            }
            const normalizedOrg = {
              id: orgID,
              displayName: trimmedString(entry.display_name),
              isDefault: entry.is_default_org === true,
            };
            seenOrgIDs.set(orgID, normalizedOrg);
            orgs.push(normalizedOrg);
          }
          if (orgs.length === 0) {
            throw ctx.fail.apiFailure("Perplexity API Console returned no API organizations.");
          }
          const ordered = [...orgs]
            .sort((lhs, rhs) => Number(rhs.isDefault) - Number(lhs.isDefault))
            .slice(0, maxConsoleOrganizations);
          const fetchOrgDetail = async (org, index) => {
            const detailResponse = await ctx.http.get(
              `https://${consoleDomain}/rest/pplx-api/v2/groups/${encodeURIComponent(org.id)}?version=2.18&source=default`,
              { timeoutSeconds: 10, headers: consoleHeaders },
            );
            if (detailResponse.status === 401) {
              throw ctx.fail.authenticationExpired(
                "Perplexity API Console session is invalid or expired. Sign in at console.perplexity.ai and refresh.",
              );
            }
            classifyConsoleStatus(detailResponse.status, true);
            const detailPayload = parseConsoleJSON(
              detailResponse.bodyText,
              "Failed to parse Perplexity API Console balance: invalid JSON",
            );
            if (!isRecord(detailPayload) || !isRecord(detailPayload.customerInfo)) {
              throw ctx.fail.parseFailure("Failed to parse Perplexity API Console balance: missing customerInfo");
            }
            const orgBalance = detailPayload.customerInfo.balance;
            if (typeof orgBalance !== "number" || !Number.isFinite(orgBalance)) {
              throw ctx.fail.parseFailure("Failed to parse Perplexity API Console balance: invalid balance");
            }
            const apiOrg = isRecord(detailPayload.apiOrganization) ? detailPayload.apiOrganization : undefined;
            const resolvedName = org.displayName ?? trimmedString(apiOrg?.display_name);
            return {
              resolvedName,
              row: {
                label: resolvedName ?? (ordered.length === 1 ? "Balance" : `Organization ${index + 1}`),
                value: ctx.format.usd(orgBalance),
              },
            };
          };
          const orgResults = [];
          for (let offset = 0; offset < ordered.length; offset += consoleDetailConcurrency) {
            const batch = ordered.slice(offset, offset + consoleDetailConcurrency);
            const batchResults = await Promise.all(
              batch.map((org, batchIndex) => fetchOrgDetail(org, offset + batchIndex)),
            );
            orgResults.push(...batchResults);
          }
          const rows = orgResults.map((result) => result.row);
          const resolvedNames = orgResults.map((result) => result.resolvedName);
          return {
            details: [{ title: "API balance", rows }],
            identity:
              ordered.length === 1 && resolvedNames[0]
                ? { organization: resolvedNames[0], loginMethod: "API Console" }
                : { loginMethod: "API Console" },
            dataConfidence: "exact",
          };
        }
        ctx.browser.rejectCookie(consoleDomain, session);
      }
      if (consoleRejected) {
        throw ctx.fail.authenticationExpired(
          "Perplexity API Console session is invalid or expired. Sign in at console.perplexity.ai and refresh.",
        );
      }
      const browsers = ctx.browser.supportedBrowsers;
      const hasAutomaticBrowsers =
        typeof browsers === "string" && browsers.length > 0 && browsers !== "none on this platform";
      if (policy === "manual") {
        if (hasAutomaticBrowsers) {
          throw ctx.fail.missingCredential(
            `Perplexity account has no consumer credits. Manual cookie headers only apply to www.perplexity.ai; switch Cookie source to Automatic (supported browsers: ${browsers}) or check API balances at console.perplexity.ai.`,
          );
        }
        throw ctx.fail.missingCredential(
          "Perplexity account has no consumer credits. Manual cookie headers only apply to www.perplexity.ai and automatic browser import is unavailable on this platform; check API balances at console.perplexity.ai.",
        );
      }
      if (!hasAutomaticBrowsers) {
        throw ctx.fail.missingCredential(
          "Perplexity account has no consumer credits. Automatic browser import for console.perplexity.ai is unavailable on this platform; check API balances at console.perplexity.ai.",
        );
      }
      throw ctx.fail.missingCredential(
        "Perplexity account has no consumer credits. Sign in at console.perplexity.ai to read API organization balances.",
      );
    };
    let rejected = false;
    let noUBBCustomer = false;
    const attempted = new Set();
    const attempt = async (header) => {
      for (const cookie of cookies(header)) {
        if (attempted.has(cookie)) continue;
        attempted.add(cookie);
        const response = await ctx.http.get(`https://${domain}/rest/billing/credits?version=2.18&source=default`, {
          timeoutSeconds: 15,
          headers: {
            Cookie: cookie,
            Origin: `https://${domain}`,
            Referer: `https://${domain}/account/usage`,
            "User-Agent": userAgent,
          },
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
