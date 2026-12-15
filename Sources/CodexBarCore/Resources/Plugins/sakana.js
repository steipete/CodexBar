defineProvider({
  id: "sakana",
  name: "Sakana AI",
  endpoints: ["https://api.sakana.ai", "https://console.sakana.ai"],
  capabilities: ["http-status"],
  settings: [
    { key: "SAKANA_API_KEY", title: "API key", type: "secure" },
    { key: "SAKANA_COOKIE", title: "Cookie header", type: "secure" },
    { key: "SOURCE_MODE", title: "Source", type: "plain" },
    { key: "OPTIONAL_USAGE", title: "Optional usage", type: "plain" },
    { key: "TIMEOUT", title: "Request timeout", type: "plain" },
  ],
  async fetchUsage(ctx) {
    if (ctx.settings.get("SOURCE_MODE") !== "web") {
      const sourceMode = ctx.settings.get("SOURCE_MODE");
      const key = ctx.settings.getSecret("SAKANA_API_KEY");
      if (!key)
        throw ctx.fail.missingCredential(
          sourceMode === "cli"
            ? "Run `sakana login` to save a Sakana Code CLI credential."
            : "Configure the Sakana API key in CodexBar Settings or set SAKANA_API_KEY.",
        );
      const response = await ctx.http.get("https://api.sakana.ai/v1/usage", {
        headers: { Accept: "application/json", Authorization: `Bearer ${key}` },
        timeoutSeconds: 15,
      });
      if (response.status === 401 || response.status === 403) {
        const remedy =
          sourceMode === "cli"
            ? "Run `sakana login` again to refresh the saved CLI credential."
            : "Replace the API key in CodexBar Settings or update SAKANA_API_KEY.";
        throw ctx.fail.authenticationExpired(`Sakana API credentials were rejected. ${remedy}`);
      }
      if (response.status === 429) throw ctx.fail.rateLimited("Sakana usage API rate limit reached.");
      if (response.status >= 500)
        throw ctx.fail.providerUnavailable(`Sakana usage API is unavailable (HTTP ${response.status}).`);
      if (response.status !== 200) throw ctx.fail.apiFailure(`Sakana usage API failed (HTTP ${response.status}).`);
      let quota;
      try {
        quota = JSON.parse(response.bodyText);
      } catch (error) {
        void error;
        throw ctx.fail.parseFailure("Sakana usage API returned invalid JSON.");
      }
      if (!quota || typeof quota !== "object" || Array.isArray(quota))
        throw ctx.fail.parseFailure("Sakana usage API returned a non-object response.");
      const billingMode = typeof quota.billing_mode === "string" ? quota.billing_mode : "unknown";
      const subscribed = billingMode === "subscription" || billingMode === "subscription_then_payasyougo";
      const plan = {
        subscription: "Subscription",
        subscription_then_payasyougo: "Subscription, then pay-as-you-go",
        payasyougo: "Pay-as-you-go",
        postpaid_invoice: "Postpaid invoice",
      }[billingMode];
      const window = (value, windowMinutes, label) => {
        if (value === null || value === undefined) return undefined;
        if (typeof value !== "object" || Array.isArray(value))
          throw ctx.fail.parseFailure(`Sakana ${label} usage must be an object.`);
        const usedPercent = value.usage_percent;
        if (typeof usedPercent !== "number" || !Number.isFinite(usedPercent) || usedPercent < 0)
          throw ctx.fail.parseFailure(`Sakana ${label} usage percentage is invalid.`);
        return { usedPercent, windowMinutes, resetsAt: value.reset_at || undefined };
      };
      const details = [];
      const payg = quota.pay_as_you_go;
      if (ctx.settings.get("OPTIONAL_USAGE") !== "false" && payg !== null && payg !== undefined) {
        if (typeof payg !== "object" || Array.isArray(payg))
          throw ctx.fail.parseFailure("Sakana pay-as-you-go balance must be an object.");
        const microUSD = payg.available_amount_micro_usd;
        if (typeof microUSD !== "number" || !Number.isFinite(microUSD) || microUSD < 0)
          throw ctx.fail.parseFailure("Sakana pay-as-you-go balance is invalid.");
        const balance = microUSD / 1_000_000;
        details.push({
          title: "Extra usage",
          rows: [{ label: "Balance", value: ctx.format.currency(balance, "USD"), usageValue: balance }],
        });
      }
      return {
        primary: subscribed ? window(quota.window_usage, 300, "5-hour") : undefined,
        secondary: subscribed ? window(quota.weekly_usage, 10080, "weekly") : undefined,
        details,
        identity: plan ? { loginMethod: plan } : undefined,
        empty: !plan && details.length === 0,
      };
    }
    const url = "https://console.sakana.ai/billing";
    const cookie = ctx.settings.getSecret("SAKANA_COOKIE");
    if (!cookie) throw ctx.fail.missingCredential("Sakana Cookie header is not configured.");
    const options = {
      headers: {
        Accept: "text/html,application/xhtml+xml",
        "Accept-Language": "en-US,en;q=0.9",
        Cookie: cookie,
      },
      timeoutSeconds: Number(ctx.settings.get("TIMEOUT") || 15),
    };
    const response =
      ctx.settings.get("OPTIONAL_USAGE") === "false"
        ? await ctx.http.get(url, options)
        : await ctx.http.getWithOptional(url, url + "?tab=payAsYouGo", options);
    const sameOrigin = (response) => /^https:\/\/console\.sakana\.ai(?::443)?\//i.test(response.url);
    if (
      [401, 403].includes(response.status) ||
      (response.status >= 300 && response.status < 400) ||
      !sameOrigin(response)
    ) {
      throw ctx.fail.authenticationExpired("Sakana login is required.");
    }
    if (response.status !== 200) throw ctx.fail.apiFailure(`Sakana billing fetch failed (HTTP ${response.status}).`);
    const fail = (message) => {
      throw ctx.fail.parseFailure(`Failed to parse Sakana billing page: ${message}`);
    };
    const html = response.bodyText;
    if (!html) fail("Billing page response was empty.");
    const capture = (pattern, text) => new RegExp(pattern, "i").exec(text)?.[1]?.trim() || undefined;
    const resetDate = (text) => {
      const match = /^(\w+) (\d{1,2}), (\d{4}) at (\d{1,2}):(\d{2}) (AM|PM)$/i.exec(text || "");
      if (!match) return undefined;
      const month = [
        "january",
        "february",
        "march",
        "april",
        "may",
        "june",
        "july",
        "august",
        "september",
        "october",
        "november",
        "december",
      ].indexOf(match[1].toLowerCase());
      const hour = Number(match[4]);
      const minute = Number(match[5]);
      if (month < 0 || hour < 1 || hour > 12 || minute > 59) return undefined;
      const date = new Date(
        Date.UTC(
          Number(match[3]),
          month,
          Number(match[2]),
          (hour % 12) + (match[6].toUpperCase() === "PM" ? 12 : 0),
          minute,
        ),
      );
      return date.getUTCMonth() === month && date.getUTCDate() === Number(match[2]) ? date : undefined;
    };
    const window = (label, windowMinutes) => {
      const match = new RegExp(`<p[^>]*>\\s*${label}\\s*</p>`, "i").exec(html);
      if (!match) return undefined;
      const rest = html.slice(match.index + match[0].length);
      const boundary =
        /<p[^>]*>\s*(?:5-hour|Weekly)\s*<\/p>|<div[^>]*data-slot=(?:"card"|'card'|"card-title"|'card-title')[^>]*>/i.exec(
          rest,
        );
      const body = rest.slice(0, boundary ? boundary.index : rest.length).trim();
      if (!body) return undefined;
      const percent = capture("<p[^>]*>\\s*([0-9]+(?:\\.[0-9]+)?)% used\\s*</p>", body);
      const usedPercent = Number(percent);
      if (percent === undefined || !Number.isFinite(usedPercent) || usedPercent < 0 || usedPercent > 100)
        fail(`Invalid ${label} usage percentage.`);
      return {
        usedPercent,
        windowMinutes,
        resetsAt: resetDate(capture("<p[^>]*>\\s*Resets on ([^<]+?)\\s*</p>", body)),
      };
    };
    const primary = window("5-hour", 300);
    const secondary = window("Weekly", 10080);
    if (!primary && !secondary) fail("Usage limit windows were not found.");
    const plan = capture('<div[^>]*data-slot="card-title"[^>]*>[\\s\\S]*?<span>\\s*([^<]+?)\\s*</span>', html);
    const price = capture(
      '<div[^>]*data-slot="card-title"[^>]*>[\\s\\S]*?<span>[^<]+</span>\\s*<span[^>]*>\\s*([^<]+?)\\s*</span>',
      html,
    );
    const details = [];
    const optional = response.optional;
    if (optional?.status === 200 && sameOrigin(optional)) {
      const payg = optional.bodyText;
      const amount = (value) => (value === undefined ? undefined : Number(value.replace(/,/g, "")));
      const balance = amount(
        capture(
          '<h2[^>]*>\\s*Credit balance\\s*</h2>[\\s\\S]{0,900}?<p[^>]*tabular-nums[^"]*"[^>]*>\\$?([0-9][0-9,]*(?:\\.[0-9]+)?)</p>',
          payg,
        ),
      );
      if (Number.isFinite(balance)) {
        const usage = amount(
          capture(
            "<h2[^>]*>\\s*Usage\\s*</h2>\\s*<span[^>]*>\\s*Total(?:<!--\\s*-->)?:\\s*(?:<!--\\s*-->)?\\$?([0-9][0-9,]*(?:\\.[0-9]+)?)\\s*</span>",
            payg,
          ),
        );
        const period = capture('aria-label="Usage date range"[^>]*>([\\s\\S]*?)</button>', payg)
          ?.replace(/<!--.*?-->/g, "")
          .replace(/\s+/g, " ")
          .trim();
        const money = (amount) => ctx.format.currency(amount, "USD").slice(0, 120);
        const rows = [{ label: "Balance", value: money(balance) }];
        if (Number.isFinite(usage))
          rows.push({
            label: "Usage",
            value: money(usage),
            secondaryValue: period ? Array.from(period).slice(0, 120).join("") : undefined,
          });
        details.push({ title: "Extra usage", rows });
      }
    }
    return {
      primary,
      secondary,
      details,
      identity: { loginMethod: [plan, price].filter(Boolean).join(" ") || undefined },
    };
  },
});
