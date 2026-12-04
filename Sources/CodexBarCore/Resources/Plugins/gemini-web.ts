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
    // UsagePageQuery from the public UsagePageSurface bundle; this is separate from Gemini CLI quotas.
    const signature = "2/dWbCvkVB0X16r9NPnxifeOAAqdCqMf0xeWvau9yPy7g=";
    const variables = JSON.stringify({
      g1Request: { entrypoints: ["GEMINI_USAGE_SETTINGS_UPGRADE_BANNER"] },
      workspaceRequest: { recommendationsForSurfaceRequests: [] },
    });
    // One Cookie header carries every Google account signed into the browser profile, but only the
    // unprefixed URL resolves to that profile's default account. The web app reaches the other
    // accounts through a `/u/N` prefix, so the same profile has to be asked under those prefixes as
    // well. Enumeration stays inside the profile that authenticated first.
    const accountPaths = ["", "/u/1", "/u/2", "/u/3"];
    const urlFor = (prefix: string) =>
      `https://${domain}${prefix}/_/BardChatUi/graphql/schemas/GEMINI_WEB_GRAPHQL/executeQuery` +
      `?query_signature=${encodeURIComponent(signature)}&variables=${encodeURIComponent(variables)}`;
    const invalid = (): never => {
      throw ctx.fail.parseFailure("Gemini app usage response changed. Update CodexBar or report this.");
    };
    const object = (value: unknown): Record<string, unknown> | undefined =>
      value !== null && typeof value === "object" && !Array.isArray(value)
        ? (value as Record<string, unknown>)
        : undefined;
    const has = (value: Record<string, unknown>, key: string) => Object.prototype.hasOwnProperty.call(value, key);
    const hasPath = (error: Record<string, unknown>, expected: readonly string[]): boolean => {
      const path = error.path;
      return Array.isArray(path) && path.length === expected.length && expected.every((part, i) => path[i] === part);
    };
    // gRPC 7 (permission denied) and 16 (unauthenticated) on the usage RPC are how Google answers an
    // account index that has no Gemini app quota; they are not evidence that the cookie is dead.
    const isAccessAnswer = (error: Record<string, unknown>): boolean => {
      const status = object(object(error.extensions)?.status);
      if (status?.code === 7 || status?.code === 16) return true;
      const details = status?.details;
      if (!Array.isArray(details)) return false;
      return details.some((detail) => {
        const item = object(detail);
        return (
          item?.code === "UNAUTHENTICATED" ||
          item?.reason === "UNAUTHENTICATED" ||
          item?.code === "PERMISSION_DENIED" ||
          item?.reason === "PERMISSION_DENIED"
        );
      });
    };
    let rejected = false;
    for await (const session of ctx.browser.sessions(domain)) {
      let authenticated = false;
      let emptyAccount = false;
      for (const prefix of accountPaths) {
        const response = await ctx.http.get(urlFor(prefix), {
          cookieSession: session.id,
          headers: { Accept: "application/json", Referer: `https://${domain}/usage` },
          retryPolicy: "transientIdempotent",
        });
        const signIn =
          response.status === 401 ||
          response.status === 403 ||
          (response.status === 200 && response.bodyText.trimStart().startsWith("<"));
        // After an account in this profile answered, a sign-in response means the profile has no such
        // account index. Keep the proven-valid cookie and stop enumerating this profile.
        if (signIn) {
          if (authenticated) break;
          ctx.browser.rejectCookie(domain, session);
          rejected = true;
          break;
        }
        if (response.status === 302) {
          if (authenticated) break;
          throw ctx.fail.apiFailure("Gemini app returned HTTP 302.");
        }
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
        const entry = results
          .map(object)
          .find((result) => {
            const data = object(result?.data);
            return data !== undefined && has(data, "viewer");
          });
        if (!entry) return invalid();
        const result = object(entry.data);
        if (!result) return invalid();
        const errors = Array.isArray(entry.errors)
          ? entry.errors.map(object).filter((error) => error !== undefined)
          : [];
        if (result.viewer === null) {
          if (authenticated) break;
          ctx.browser.rejectCookie(domain, session);
          rejected = true;
          break;
        }
        authenticated = true;
        const viewer = object(result.viewer);
        if (!viewer) return invalid();
        const rpcs = object(viewer.rpcs);
        if (!rpcs) return invalid();
        if (!has(rpcs, "getUsageInfo")) return invalid();
        const rawUsage = rpcs.getUsageInfo;
        // A literal null is the account's answer for "no Gemini app quota"; anything else has to be
        // the documented object, so schema drift keeps failing as drift instead of probing accounts.
        if (rawUsage === null) {
          // Google answers a quota-less account index with gRPC 7/16 on the usage RPC, which is an
          // access answer rather than a dead cookie. Any other usage error stays real drift.
          const usageErrors = errors.filter((error) => hasPath(error, ["viewer", "rpcs", "getUsageInfo"]));
          if (!usageErrors.every(isAccessAnswer)) return invalid();
          authenticated = true;
          emptyAccount = true;
          continue;
        }
        const usage = object(rawUsage);
        if (!usage || !Array.isArray(usage.pools)) return invalid();
        const pools = usage.pools;
        const window = (type: string, minutes: number) => {
          const pool = pools.map(object).find((pool) => pool?.poolType === type);
          const percent = pool?.percentageUsed;
          if (typeof percent !== "number" || !Number.isFinite(percent) || percent < 0) return undefined;
          const rawReset = object(pool?.gxu)?.windowRefreshesAt;
          let resetsAt: Date | undefined;
          if (typeof rawReset === "string" && /^\d{4}-\d{2}-\d{2}T/.test(rawReset)) {
            try {
              const date = ctx.date.iso(rawReset);
              if (Number.isFinite(date.getTime())) resetsAt = date;
            } catch (error) {
              void error;
            }
          }
          // The field is served as a 0–1 fraction, but accounts also return a 0–100 percentage;
          // multiplying that again clipped every bar to 100 %.
          const usedPercent = Math.min(100, percent > 1 ? percent : percent * 100);
          return { usedPercent, windowMinutes: minutes, resetsAt };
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
      // The first profile that authenticated owns the answer; never read quotas from another profile.
      if (emptyAccount) {
        throw ctx.fail.providerUnavailable("This Google account reports no Gemini app usage windows.");
      }
    }
    if (rejected) throw ctx.fail.authenticationExpired("Sign in again at gemini.google.com/usage.");
    throw ctx.fail.missingCredential(
      `Sign in at gemini.google.com/usage. Supported browsers: ${ctx.browser.supportedBrowsers}. Or paste its Cookie header.`,
    );
  },
});
