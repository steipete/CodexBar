defineProvider({
  id: "fireworks_nexus",
  name: "Fireworks Nexus",
  endpoints: ["https://api.fireworks.ai"],
  auth: { type: "bearer", secret: "FIREWORKS_NEXUS_API_KEY" },
  settings: [{ key: "FIREWORKS_NEXUS_API_KEY", title: "API key", type: "secure" }],
  capabilities: ["http-status"],
  async fetchUsage(ctx) {
    const validSlug = (slug) =>
      typeof slug === "string" && /^[A-Za-z0-9._-]{1,256}$/.test(slug) && slug !== "." && slug !== "..";
    const object = (value) => value && typeof value === "object" && !Array.isArray(value);
    function parse(message) {
      throw ctx.fail.parseFailure("Could not parse Fireworks Nexus usage: " + message);
    }
    const keyHelp =
      "Check your personal Nexus key and plan at https://nexus.fireworks.ai/home. " +
      "Replace the key in Settings → Providers → Fireworks Nexus or set FIREWORKS_NEXUS_API_KEY for the CLI.";
    async function get(path) {
      const response = await ctx.http.get("https://api.fireworks.ai/v1/accounts" + path, { timeoutSeconds: 15 });
      if (response.status === 401) throw ctx.fail.authenticationExpired("Nexus rejected the key. " + keyHelp);
      if (response.status === 403) throw ctx.fail.permissionDenied("The key cannot read personal usage. " + keyHelp);
      if (response.status === 429) throw ctx.fail.rateLimited("Nexus is rate limiting requests. Try again later.");
      if (response.status !== 200) throw ctx.fail.apiFailure("Nexus returned HTTP " + response.status + ".");
      try {
        return JSON.parse(response.bodyText);
      } catch {
        return parse("invalid JSON");
      }
    }

    async function nexusUsage(slug) {
      const base = "/" + slug;
      const plans = await get(base + "/nexusPlans");
      const list = plans?.nexusPlans ?? [];
      if (!Array.isArray(list)) parse("invalid Nexus plans");
      const plan = list.find((p) => p?.tier === "PRO" && (p.state === "ACTIVE" || p.state === "CANCELING"));
      if (!plan) return null;

      // Personal Nexus plans have one seat. Never pick an arbitrary team member.
      const page = await get(base + "/users?pageSize=2&readMask=name%2CserviceAccount");
      const prefix = "accounts/" + slug + "/users/";
      if (
        !Array.isArray(page?.users) ||
        page.users.length !== 1 ||
        page.nextPageToken ||
        page.totalSize > 1 ||
        page.users[0]?.serviceAccount ||
        typeof page.users[0]?.name !== "string" ||
        !page.users[0].name.startsWith(prefix)
      )
        throw ctx.fail.apiFailure("Could not identify a single personal Nexus seat. " + keyHelp);
      const user = page.users[0].name.slice(prefix.length);
      if (!validSlug(user)) parse("invalid Nexus user ID");
      const data = await get(base + "/users/" + user + "/nexusPlanUsage");
      if (!object(data) || data.name !== prefix + user + "/nexusPlanUsage") parse("unexpected Nexus seat usage");

      const trial = Date.parse(plan.passEndTime) > ctx.date.now().getTime();
      const levels = new Map([
        ["STANDARD", "Pro"],
        ["LEVEL_UNSPECIFIED", "Pro"],
        ["MAX", "Max"],
        ["ULTRA", "Ultra"],
      ]);
      const level = levels.get(plan.level ?? "STANDARD");
      const label = ["Nexus", level, trial ? "trial" : null].filter(Boolean).join(" ");
      const session = nexusWindow(data.rollingWindow, "5-hour", 300);
      const monthly = nexusWindow(data.monthly, trial ? "Trial" : "Monthly");
      if (!session && !monthly) parse("missing Nexus usage windows");
      const usage = {
        primary: session ?? monthly,
        secondary: session ? monthly : null,
        identity: { loginMethod: label },
        dataConfidence: "percentOnly",
      };
      const end = plan.currentPeriodEndTime;
      if (Number.isFinite(Date.parse(end))) {
        if (plan.state === "CANCELING") usage.subscriptionExpiresAt = end;
        else usage.subscriptionRenewsAt = end;
      }
      return usage;
    }
    function nexusWindow(raw, title, minutes) {
      if (raw == null) return null;
      if (!object(raw) || !Number.isFinite(raw.usedPercent) || raw.usedPercent < 0) parse("invalid Nexus percentage");
      const start = Date.parse(raw.startTime);
      const end = Date.parse(raw.endTime);
      if (!Number.isFinite(start) || !Number.isFinite(end) || end <= start) parse("invalid Nexus window");
      return {
        title,
        usedPercent: Math.min(raw.usedPercent, 100),
        windowMinutes: minutes ?? Math.max(1, Math.round((end - start) / 60000)),
        resetsAt: raw.endTime,
      };
    }

    const page = await get("?readMask=name%2CproductivityOnly");
    if (!Array.isArray(page?.accounts)) parse("invalid accounts response");
    const accounts = page.accounts.filter((account) => account?.productivityOnly === true);
    if (accounts.length !== 1 || page.nextPageToken)
      throw ctx.fail.apiFailure("A single personal Nexus account is required. " + keyHelp);
    const name = accounts[0].name;
    const slug = typeof name === "string" && name.startsWith("accounts/") ? name.slice("accounts/".length) : "";
    if (!validSlug(slug)) parse("invalid Nexus account ID");
    const usage = await nexusUsage(slug);
    if (!usage) throw ctx.fail.apiFailure("No active personal Nexus plan found. " + keyHelp);
    return usage;
  },
});
