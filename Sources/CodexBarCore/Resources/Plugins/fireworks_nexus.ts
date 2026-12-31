defineProvider({
  id: "fireworks_nexus",
  name: "Fireworks Nexus",
  endpoints: ["https://api.fireworks.ai"],
  auth: { type: "bearer", secret: "FIREWORKS_NEXUS_API_KEY" },
  settings: [
    { key: "FIREWORKS_NEXUS_API_KEY", title: "API key", type: "secure" },
    { key: "MESSAGES", title: "Fireworks Nexus", type: "plain" },
  ],
  capabilities: ["http-status"],
  async fetchUsage(ctx) {
    const messages: Record<string, string> = JSON.parse(ctx.settings.get("MESSAGES") || "{}");
    const message = (key: string): string => messages[key] || key;
    const base = "https://api.fireworks.ai";
    const requestOptions = { timeoutSeconds: 15, retryPolicy: "transientIdempotent" as const };
    const isRecord = (value: unknown): value is Record<string, unknown> =>
      !!value && typeof value === "object" && !Array.isArray(value);
    const failParse = (): never => {
      throw ctx.fail.parseFailure(
        message("Fireworks Nexus returned an unrecognized response. Update CodexBar and try again."),
      );
    };
    const failKey = (): never => {
      throw ctx.fail.permissionDenied(
        message(
          "Fireworks Nexus rejected this API key. Use a Nexus API key from nexus.fireworks.ai/settings/api-keys.",
        ),
      );
    };
    const noPlanMessage = (): string =>
      message("Fireworks found no active Nexus plan for this key. Check your plan at nexus.fireworks.ai/plans.");
    const classify = (response: CodexBarHTTPTextResponse): void => {
      if (response.status === 401) {
        throw ctx.fail.authenticationExpired(
          message(
            "Fireworks Nexus rejected this API key. Replace it in Settings or the environment variable you used.",
          ),
        );
      }
      if (response.status === 403) failKey();
      if (response.status === 429) {
        throw ctx.fail.rateLimited(message("Fireworks Nexus is rate limiting requests. Try again later."));
      }
      if (response.status >= 500) {
        throw ctx.fail.providerUnavailable(message("Fireworks Nexus request failed. Try refreshing later."));
      }
      if (response.status !== 200) {
        throw ctx.fail.apiFailure(
          message("Fireworks Nexus could not process this request. Check your Nexus API key and plan, then try again."),
        );
      }
    };
    const parseWindow = (value: unknown): { usedPercent: number; windowMinutes: number; resetsAt: Date } => {
      if (!isRecord(value)) return failParse();
      const usedPercent = value.usedPercent;
      if (typeof usedPercent !== "number" || !Number.isFinite(usedPercent) || usedPercent < 0) return failParse();
      if (typeof value.startTime !== "string" || typeof value.endTime !== "string") return failParse();
      let start: Date;
      let end: Date;
      try {
        start = ctx.date.iso(value.startTime);
        end = ctx.date.iso(value.endTime);
      } catch (error) {
        void error;
        return failParse();
      }
      if (!Number.isFinite(start.getTime()) || !Number.isFinite(end.getTime()) || end.getTime() <= start.getTime()) {
        return failParse();
      }
      const windowMinutes = Math.round((end.getTime() - start.getTime()) / 60000);
      if (!Number.isFinite(windowMinutes) || windowMinutes <= 0) return failParse();
      return { usedPercent: Math.min(100, usedPercent), windowMinutes, resetsAt: end };
    };

    // Resolve the key's account and user without showing the account email or IDs.
    const verify = await ctx.http.get(`${base}/verifyApiKey`, requestOptions);
    classify(verify);
    const account = (verify.headers["x-fireworks-account-id"] || "").trim().replace(/^accounts\//, "");
    const email = (verify.headers["x-fireworks-developer-email"] || "").trim();
    if (
      !/^[A-Za-z0-9._-]{1,256}$/.test(account) ||
      account === "." ||
      account === ".." ||
      !/^[^\s"\\]{1,320}$/.test(email) ||
      !email.includes("@")
    ) {
      return failParse();
    }
    const encodedAccount = encodeURIComponent(account);
    const usersQuery = encodeURIComponent(`email="${email}"`);
    const usersResponse = await ctx.http.get(
      `${base}/v1/accounts/${encodedAccount}/users?filter=${usersQuery}&pageSize=2`,
      requestOptions,
    );
    classify(usersResponse);
    let usersBody: unknown;
    try {
      usersBody = JSON.parse(usersResponse.bodyText);
    } catch (error) {
      void error;
      return failParse();
    }
    if (!isRecord(usersBody) || (usersBody.users !== undefined && !Array.isArray(usersBody.users))) return failParse();
    const segment = "[A-Za-z0-9._-]{1,256}";
    const userResource = new RegExp(`^accounts/(${segment})/users/(${segment})$`);
    const validSegment = (value: string): boolean => value !== "." && value !== "..";
    const names = (Array.isArray(usersBody.users) ? usersBody.users : [])
      .map((user) => (isRecord(user) && typeof user.name === "string" ? user.name.trim() : ""))
      .filter((name) => userResource.test(name));
    if (names.length !== 1) return failParse();
    const match = userResource.exec(names[0]);
    if (!match || match[1] !== account || !validSegment(match[2])) return failParse();
    const userId = match[2];

    const usageURL = `${base}/v1/accounts/${encodedAccount}/users/${encodeURIComponent(userId)}/nexusPlanUsage`;
    const plansURL = `${base}/v1/accounts/${encodedAccount}/nexusPlans?pageSize=10`;
    const response = await ctx.http.getWithOptional(usageURL, plansURL, {
      ...requestOptions,
      optionalBudgetSeconds: 0.5,
    });
    if (response.status === 403) throw ctx.fail.permissionDenied(noPlanMessage());
    if (response.status === 404) throw ctx.fail.apiFailure(noPlanMessage());
    classify(response);
    let body: unknown;
    try {
      body = JSON.parse(response.bodyText);
    } catch (error) {
      void error;
      return failParse();
    }
    if (!isRecord(body) || !isRecord(body.monthly)) return failParse();
    const monthly = parseWindow(body.monthly);
    let session: { usedPercent: number; windowMinutes: number; resetsAt: Date } | undefined;
    if (!Object.prototype.hasOwnProperty.call(body, "rollingWindow")) return failParse();
    if (body.rollingWindow != null) {
      if (!isRecord(body.rollingWindow)) return failParse();
      session = parseWindow(body.rollingWindow);
    }
    let overage: string | undefined;
    if (body.overageStatus === "OVERAGE_STATUS_ACTIVE") overage = "On";
    else if (body.overageStatus === "OVERAGE_STATUS_DISABLED") overage = "Off";
    else if (body.overageStatus != null && typeof body.overageStatus !== "string") return failParse();

    let plan: string | undefined;
    let trialEnd: Date | undefined;
    let periodEnd: Date | undefined;
    let canceling = false;
    const optional = response.optional;
    if (optional && optional.status === 200) {
      try {
        const plansBody = JSON.parse(optional.bodyText);
        if (isRecord(plansBody) && Array.isArray(plansBody.nexusPlans)) {
          const plans = plansBody.nexusPlans.filter(isRecord);
          const inForce = plans.find((entry) => entry.state === "ACTIVE" || entry.state === "CANCELING");
          if (inForce) {
            canceling = inForce.state === "CANCELING";
            const optionalDate = (value: unknown): Date | undefined => {
              if (typeof value !== "string") return undefined;
              try {
                const date = ctx.date.iso(value);
                return Number.isFinite(date.getTime()) ? date : undefined;
              } catch (error) {
                void error;
                return undefined;
              }
            };
            const passEnd = optionalDate(inForce.passEndTime);
            if (passEnd && passEnd.getTime() > ctx.date.now().getTime()) trialEnd = passEnd;
            periodEnd = optionalDate(inForce.currentPeriodEndTime);
            if (typeof inForce.tier === "string") {
              const tierLabel = (tier: string): string | undefined => {
                switch (tier) {
                  case "PRO":
                    return "Pro";
                  case "MAX":
                    return "Max";
                  case "ULTRA":
                    return "Ultra";
                  case "TEAMS":
                  case "TEAM":
                    return "Team";
                  case "ENTERPRISE":
                    return "Enterprise";
                  default:
                    return undefined;
                }
              };
              const levelLabel = (level: string): string | undefined => {
                switch (level) {
                  case "MAX":
                    return "Max";
                  case "ULTRA":
                    return "Ultra";
                  default:
                    return undefined;
                }
              };
              const tier = inForce.tier.trim();
              const level = typeof inForce.level === "string" ? inForce.level.trim() : "";
              plan = tier === "PRO" ? (levelLabel(level) ?? "Pro") : tierLabel(tier);
            }
          }
        }
      } catch (error) {
        void error;
      }
    }

    const details: CodexBarDetailSection[] = [];
    if (plan) details.push({ title: "Nexus plan", rows: [{ label: "Plan", value: plan }] });
    if (overage) details.push({ title: "Extra usage", rows: [{ label: "Status", value: overage }] });
    const snapshot: CodexBarUsageSnapshot = {
      primary: session ? { title: "Session", ...session } : null,
      secondary: { title: trialEnd ? "Trial" : "Monthly", ...monthly },
      details: details.length ? details : undefined,
      dataConfidence: "percentOnly",
    };
    if (trialEnd) snapshot.subscriptionExpiresAt = trialEnd;
    else if (periodEnd) {
      if (canceling) snapshot.subscriptionExpiresAt = periodEnd;
      else snapshot.subscriptionRenewsAt = periodEnd;
    }
    return snapshot;
  },
});
