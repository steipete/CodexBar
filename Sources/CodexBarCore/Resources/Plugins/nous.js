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
  id: "nous",
  name: "Nous Portal",
  capabilities: ["http-status"],
  endpoints: [{ setting: "PORTAL_URL", policy: "https" }],
  auth: { type: "bearer", secret: "NOUS_PORTAL_ACCESS_TOKEN" },
  settings: [
    { key: "PORTAL_URL", title: "Portal URL", type: "plain" },
    { key: "NOUS_PORTAL_ACCESS_TOKEN", title: "Access token", type: "secure" },
  ],
  async fetchUsage(ctx) {
    const portal = ctx.settings.get("PORTAL_URL");
    const response = await ctx.http.get(`${portal}/api/oauth/account`, { timeoutSeconds: 15 });
    if (response.status === 401) {
      throw ctx.fail.authenticationExpired(
        "Nous Portal rejected the access token. Run `hermes` to refresh your Hermes Agent login.",
      );
    }
    if (response.status === 403) throw ctx.fail.permissionDenied("Nous Portal denied account access.");
    if (response.status === 429) throw ctx.fail.rateLimited("Nous Portal account requests are rate limited.");
    if (response.status >= 500) throw ctx.fail.providerUnavailable(`Nous Portal API error: HTTP ${response.status}`);
    if (response.status !== 200) throw ctx.fail.apiFailure(`Nous Portal API error: HTTP ${response.status}`);

    const fail = (field) => {
      throw ctx.fail.parseFailure(`Invalid Nous Portal account response: ${field}`);
    };
    const object = (value, field) => {
      if (value === undefined || value === null) return {};
      if (typeof value !== "object" || Array.isArray(value)) return fail(field);
      return value;
    };
    const number = (value, field) => {
      if (value === undefined || value === null) return undefined;
      if (typeof value !== "number" && typeof value !== "string") return fail(field);
      if (typeof value === "string" && !/^[+-]?(?:\d+(?:\.\d*)?|\.\d+)(?:[eE][+-]?\d+)?$/.test(value.trim())) {
        return fail(field);
      }
      const parsed = Number(value);
      return Number.isFinite(parsed) ? parsed : fail(field);
    };
    const text = (value) => (typeof value === "string" ? value.trim() || undefined : undefined);
    // Subscription allowances (`usage_window.gauges`), parsed with Hermes Agent's rules (agent/usage_gauges.py):
    // `used_bp` is an integer 0...10000 (basis points), `scope` is `all` or `top_tier`, and an entry with an
    // unknown scope, repeated id or bad percent is dropped rather than failing the whole account.
    const usageWindows = (value) => {
      if (typeof value !== "object" || value === null || Array.isArray(value)) return undefined;
      const gauges = value.gauges;
      if (!Array.isArray(gauges)) return undefined;
      const minutes = new Map([
        ["day", 24 * 60],
        ["week", 7 * 24 * 60],
        ["month", 30 * 24 * 60],
      ]);
      const titles = { day: "Daily", week: "Weekly", month: "Monthly" };
      const seen = new Set();
      const all = new Map();
      const extra = [];
      for (const item of gauges) {
        if (typeof item !== "object" || item === null || Array.isArray(item)) continue;
        const gauge = item;
        const id = typeof gauge.id === "string" ? gauge.id.trim() : "";
        const scope = gauge.scope;
        const usedBP = gauge.used_bp;
        if (!id || seen.has(id) || (scope !== "all" && scope !== "top_tier")) continue;
        if (typeof usedBP !== "number" || !Number.isInteger(usedBP) || usedBP < 0 || usedBP > 10000) continue;
        seen.add(id);
        const resetsAtMS = gauge.resets_at_ms;
        const window = {
          usedPercent: usedBP / 100,
          windowMinutes: _nullishCoalesce(minutes.get(id), () => null),
          resetsAt:
            typeof resetsAtMS === "number" &&
            Number.isInteger(resetsAtMS) &&
            resetsAtMS > 0 &&
            resetsAtMS <= ctx.date.now().getTime() + 366 * 86400000
              ? ctx.date.unixMillis(resetsAtMS)
              : null,
        };
        const label = text(gauge.label);
        if (scope === "all" && minutes.has(id)) {
          all.set(id, { ...window, title: titles[id] });
        } else {
          const title = id === "top_tier" ? "Large models (monthly)" : _nullishCoalesce(label, () => id);
          extra.push({ ...window, id: `nous-${id}`.slice(0, 64), title });
        }
      }
      if (all.size === 0 && extra.length === 0) return undefined;
      return { day: all.get("day"), week: all.get("week"), month: all.get("month"), extra };
    };
    let decoded;
    try {
      decoded = JSON.parse(response.bodyText);
    } catch (error) {
      void error;
      return fail("expected JSON");
    }
    const root = object(decoded, "expected an object");
    if (root.error) throw ctx.fail.apiFailure("Nous Portal account endpoint reported an error.");
    const subscription = object(root.subscription, "subscription");
    const access = object(root.paid_service_access, "paid_service_access");
    const user = object(root.user, "user");
    const organization = object(root.organisation, "organisation");
    const monthly = number(subscription.monthly_credits, "monthly_credits");
    if (monthly !== undefined && monthly < 0) return fail("monthly_credits");
    const remaining = _nullishCoalesce(number(subscription.credits_remaining, "credits_remaining"), () =>
      number(access.subscription_credits_remaining, "subscription_credits_remaining"),
    );
    const rollover = number(subscription.rollover_credits, "rollover_credits");
    const purchased = _nullishCoalesce(number(root.purchased_credits_remaining, "purchased_credits_remaining"), () =>
      number(access.purchased_credits_remaining, "paid_service_access.purchased_credits_remaining"),
    );
    const total = number(access.total_usable_credits, "total_usable_credits");
    const windows = usageWindows(root.usage_window);
    if (!windows && [monthly, remaining, rollover, purchased, total].every((value) => value === undefined)) {
      return fail("no credit amounts");
    }
    let renewal;
    if (subscription.current_period_end !== undefined && subscription.current_period_end !== null) {
      if (typeof subscription.current_period_end !== "string") return fail("current_period_end");
      try {
        renewal = ctx.date.iso(subscription.current_period_end);
      } catch (error) {
        void error;
        return fail("current_period_end");
      }
    }
    const subscriptionRows = [];
    // Plans billed by usage windows report a zero legacy credit grant; "$0.00 left" would misread as exhausted.
    const showsLegacyCredits = windows === undefined || (monthly !== undefined && monthly > 0);
    if (showsLegacyCredits && remaining !== undefined) {
      const grant = monthly !== undefined && monthly > 0 ? ` of ${ctx.format.usd(monthly)}` : "";
      subscriptionRows.push({
        label: "Subscription credits",
        value: `${ctx.format.usd(Math.max(0, remaining))}${grant} left`,
      });
    } else if (showsLegacyCredits && monthly !== undefined) {
      subscriptionRows.push({ label: "Monthly grant", value: ctx.format.usd(monthly) });
    }
    if (rollover !== undefined && rollover > 0) {
      subscriptionRows.push({ label: "Rollover credits", value: ctx.format.usd(rollover) });
    }
    if (renewal) subscriptionRows.push({ label: "Renews", value: ctx.format.monthDay(renewal) });
    const creditRows = [];
    if (purchased !== undefined) creditRows.push({ label: "Top-up credits", value: ctx.format.usd(purchased) });
    if (total !== undefined) creditRows.push({ label: "Total usable", value: ctx.format.usd(total) });
    const details = [];
    if (subscriptionRows.length) details.push({ title: "Subscription", rows: subscriptionRows });
    if (creditRows.length) details.push({ title: "Credits", rows: creditRows });
    const legacyPrimary =
      monthly !== undefined && monthly > 0 && remaining !== undefined
        ? { usedPercent: ctx.pct(Math.max(0, monthly - Math.max(0, remaining)), monthly), resetsAt: renewal }
        : undefined;
    return {
      primary: windows ? windows.day : legacyPrimary,
      secondary: _optionalChain([windows, "optionalAccess", (_) => _.week]),
      tertiary: _optionalChain([windows, "optionalAccess", (_2) => _2.month]),
      extraWindows: windows && windows.extra.length ? windows.extra : undefined,
      details,
      subscriptionRenewsAt: renewal,
      identity: {
        email: text(user.email),
        organization: text(organization.name),
        loginMethod: _nullishCoalesce(text(subscription.plan), () =>
          access.has_active_subscription === true ? "Subscription" : undefined,
        ),
      },
      dataConfidence: "exact",
    };
  },
});
