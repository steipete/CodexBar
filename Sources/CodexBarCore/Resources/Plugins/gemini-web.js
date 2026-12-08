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
  id: "gemini",
  name: "Gemini app",
  endpoints: ["https://gemini.google.com"],
  settings: [],
  capabilities: ["browser-cookies", "http-status"],
  cookieDomains: ["gemini.google.com", "google.com"],
  cookiePolicy: { selection: "request-url", cache: "nonpersistent", imports: "access-gated" },
  async fetchUsage(ctx) {
    const domain = "gemini.google.com";
    if (ctx.browser.availability(domain) === "off")
      throw ctx.fail.missingCredential("Gemini app cookies are disabled.");
    // UsagePageQuery from the public UsagePageSurface bundle; separate from Gemini CLI quotas.
    const signature = "2/5lDNmBrHIZkSoin7wYb4bP/STTnKMgWgTsrorauoKeg=";
    const variables = JSON.stringify({
      g1Request: { entrypoints: ["GEMINI_USAGE_SETTINGS_UPGRADE_BANNER"] },
      workspaceRequest: { recommendationsForSurfaceRequests: [] },
      includeUsageLimits: true,
    });
    const invalid = () => {
      throw ctx.fail.parseFailure("Gemini app usage response changed. Update CodexBar or report this.");
    };
    // Normalize object reads; required fields are validated where they are consumed.
    const object = (value) => (value !== null && typeof value === "object" && !Array.isArray(value) ? value : {});
    // Later @defer chunks can carry the usage field, so locate quota before choosing the response entry.
    const locatedUsage = (viewer) => {
      const fields = object(viewer);
      const limits = fields.if_can_see_usage_limits;
      if (limits !== null && typeof limits === "object" && !Array.isArray(limits)) {
        const value = object(object(limits).rpcs).getUsageInfo;
        if (value !== undefined) return { location: "nested", value };
      }
      const value = object(fields.rpcs).getUsageInfo;
      return value === undefined ? undefined : { location: "legacy", value };
    };
    // A denied default account can report an explicitly null container with 7/16 errors under that path, so a
    // deferred denial must be selectable before the plugin decides the reply is query drift.
    const deniedNullContainer = (entry) => {
      const viewer = object(object(entry.data).viewer);
      const limits = viewer.if_can_see_usage_limits;
      if (!Object.hasOwn(viewer, "if_can_see_usage_limits") || limits !== null) return false;
      const errors = Array.isArray(entry.errors) ? entry.errors.map(object) : [];
      const denied = errors.filter(
        (error) =>
          Array.isArray(error.path) && error.path[0] === "viewer" && error.path[1] === "if_can_see_usage_limits",
      );
      return (
        denied.length > 0 &&
        denied.every((error) => [7, 16].some((code) => code === object(object(error.extensions).status).code))
      );
    };
    let attempted = false;
    for await (const session of ctx.browser.sessions(domain)) {
      attempted = true;
      // A denied default account and a dead cookie have the same 7/16 response. Try this profile first.
      for (const prefix of ["", "/u/1", "/u/2", "/u/3"]) {
        const url =
          `https://${domain}${prefix}/_/BardChatUi/graphql/schemas/GEMINI_WEB_GRAPHQL/executeQuery` +
          `?query_signature=${encodeURIComponent(signature)}&variables=${encodeURIComponent(variables)}`;
        const response = await ctx.http.get(url, {
          cookieSession: session.id,
          headers: { Referer: `https://${domain}/usage` },
          retryPolicy: "transientIdempotent",
        });
        const location = [301, 302, 303, 307, 308].includes(response.status) ? response.headers.location || "" : "";
        if (/^https:\/\/(?:www\.)?google\.com\/sorry(?:\/|[?#]|$)/i.test(location)) {
          throw ctx.fail.providerUnavailable(
            "Google requires browser verification. Open gemini.google.com/usage in your signed-in browser, then refresh.",
          );
        }
        if (
          /^https:\/\/accounts\.google\.com(?:\/|$)/i.test(location) ||
          response.status === 401 ||
          response.status === 403 ||
          (response.status === 200 && response.bodyText.trimStart().startsWith("<"))
        )
          break;
        if (response.status === 429) throw ctx.fail.rateLimited("Gemini app usage is rate limited.");
        if (response.status >= 500) throw ctx.fail.providerUnavailable("Gemini app usage is temporarily unavailable.");
        if (response.status !== 200) throw ctx.fail.apiFailure(`Gemini app returned HTTP ${response.status}.`);
        let results;
        try {
          results = JSON.parse(response.bodyText.trim().replace(/^\)\]\}'\s*/, ""));
        } catch (error) {
          void error;
          return invalid();
        }
        if (!Array.isArray(results)) return invalid();
        const viewerEntries = results.map(object).filter((entry) => Object.hasOwn(object(entry.data), "viewer"));
        if (viewerEntries.length === 0) return invalid();
        const entry = _nullishCoalesce(
          _nullishCoalesce(
            viewerEntries.find((entry) => locatedUsage(object(entry.data).viewer) !== undefined),
            () => viewerEntries.find((entry) => deniedNullContainer(entry)),
          ),
          () => viewerEntries[0],
        );
        const viewer = object(entry.data).viewer;
        if (viewer === null) break;
        const usageLocation = locatedUsage(viewer);
        const rawUsage = _optionalChain([usageLocation, "optionalAccess", (_) => _.value]);
        if (rawUsage === undefined) {
          // Errors stay scoped to the selected entry; selection and handling share the denial predicate.
          if (deniedNullContainer(entry)) continue;
          return invalid();
        }
        if (rawUsage === null) {
          const errors = Array.isArray(entry.errors) ? entry.errors.map(object) : [];
          const expectedPath =
            _optionalChain([usageLocation, "optionalAccess", (_2) => _2.location]) === "nested"
              ? '["viewer","if_can_see_usage_limits","rpcs","getUsageInfo"]'
              : '["viewer","rpcs","getUsageInfo"]';
          const usageErrors = errors.filter((error) => JSON.stringify(error.path) === expectedPath);
          if (
            usageErrors.length === 0 ||
            !usageErrors.every((error) => [7, 16].some((code) => code === object(object(error.extensions).status).code))
          )
            return invalid();
          continue;
        }
        const usage = object(rawUsage);
        if (!Array.isArray(usage.pools)) return invalid();
        const pools = usage.pools.map(object);
        const window = (type, minutes) => {
          const pool = object(pools.find((pool) => pool.poolType === type));
          const percent = pool.percentageUsed;
          if (typeof percent !== "number" || !Number.isFinite(percent) || percent < 0) return undefined;
          const rawReset = object(pool.gxu).windowRefreshesAt;
          let resetsAt;
          if (typeof rawReset === "string" && /^\d{4}-\d{2}-\d{2}T/.test(rawReset)) {
            try {
              resetsAt = ctx.date.iso(rawReset);
            } catch (error) {
              void error; // Invalid resets do not hide valid usage.
            }
          }
          return { usedPercent: Math.min(100, percent * 100), windowMinutes: minutes, resetsAt };
        };
        const primary = window("GXU_FIVE_HOURLY", 300);
        const secondary = window("GXU_WEEKLY", 10080);
        if (!primary && !secondary) {
          throw ctx.fail.providerUnavailable("This Google account reports no Gemini app usage windows.");
        }
        return {
          primary,
          secondary,
          identity: { loginMethod: usage.subscriptionTier === "TIER1" ? "Pro" : undefined },
          dataConfidence: "exact",
        };
      }
      ctx.browser.rejectCookie(domain, session);
    }
    if (attempted) throw ctx.fail.authenticationExpired("Sign in again at gemini.google.com/usage.");
    throw ctx.fail.missingCredential(
      `Sign in at gemini.google.com/usage. Supported browsers: ${ctx.browser.supportedBrowsers}. Or paste its Cookie header.`,
    );
  },
});
