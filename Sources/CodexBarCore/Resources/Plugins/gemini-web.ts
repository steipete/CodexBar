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
    const signature = "2/dWbCvkVB0X16r9NPnxifeOAAqdCqMf0xeWvau9yPy7g=";
    const variables = JSON.stringify({
      g1Request: { entrypoints: ["GEMINI_USAGE_SETTINGS_UPGRADE_BANNER"] },
      workspaceRequest: { recommendationsForSurfaceRequests: [] },
    });
    const invalid = (): never => {
      throw ctx.fail.parseFailure("Gemini app usage response changed. Update CodexBar or report this.");
    };
    // Normalize object reads; required fields are validated where they are consumed.
    const object = (value: unknown): Record<string, unknown> =>
      value !== null && typeof value === "object" && !Array.isArray(value) ? (value as Record<string, unknown>) : {};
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
        let results: unknown;
        try {
          results = JSON.parse(response.bodyText.trim().replace(/^\)\]\}'\s*/, ""));
        } catch (error) {
          void error;
          return invalid();
        }
        if (!Array.isArray(results)) return invalid();
        const entry = results.map(object).find((entry) => Object.hasOwn(object(entry.data), "viewer"));
        if (!entry) return invalid();
        const viewer = object(entry.data).viewer;
        if (viewer === null) break;
        const rawUsage = object(object(viewer).rpcs).getUsageInfo;
        if (rawUsage === null) {
          const errors = Array.isArray(entry.errors) ? entry.errors.map(object) : [];
          const usageErrors = errors.filter(
            (error) => JSON.stringify(error.path) === '["viewer","rpcs","getUsageInfo"]',
          );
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
        const window = (type: string, minutes: number) => {
          const pool = object(pools.find((pool) => pool.poolType === type));
          const percent = pool.percentageUsed;
          if (typeof percent !== "number" || !Number.isFinite(percent) || percent < 0) return undefined;
          const rawReset = object(pool.gxu).windowRefreshesAt;
          let resetsAt: Date | undefined;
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
