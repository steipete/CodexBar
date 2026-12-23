// Adapted from L-K-M/LLimit's LumoSession and LumoQuotaClient (Unlicense).
defineProvider({
  id: "lumo",
  name: "Proton Lumo",
  endpoints: ["https://lumo.proton.me"],
  settings: [
    { key: "UID", title: "Session UID", type: "secure" },
    { key: "TOKEN", title: "Session token", type: "secure" },
    { key: "CLIENT_ID", title: "Lumo Code client", type: "plain" },
  ],
  capabilities: ["http-status"],
  async fetchUsage(ctx) {
    const uid = ctx.settings.getSecret("UID");
    const token = ctx.settings.getSecret("TOKEN");
    const client = ctx.settings.get("CLIENT_ID");
    if (!uid || !token)
      throw ctx.fail.missingCredential(
        "Use a Lumo Code file login or set LUMO_COOKIE to one AUTH-<UID>=<value> cookie.",
      );

    const url = "https://lumo.proton.me/api/payments/v5/products/lumo-credit";
    const response = await ctx.http.get(url, {
      headers: {
        Accept: "application/vnd.protonmail.v1+json",
        "x-pm-uid": uid,
        "x-pm-appversion": client ? `${client}@0.6.8` : "web-lumo@2.1.2.4",
        ...(client ? { Authorization: `Bearer ${token}` } : { Cookie: `AUTH-${uid}=${token}` }),
      },
    });
    const { status, bodyText } = response;
    let body: { Code?: number; Balance?: unknown } = {};
    try {
      body = JSON.parse(bodyText) || {};
    } catch (error) {
      // Proton can also return an HTML error page. Never surface its text.
      void error;
    }
    if (body.Code === 5003 || status === 505)
      throw ctx.fail.apiFailure("Proton rejected the Lumo client version. Update CodexBar and try again.");
    if (status === 401 || (status >= 300 && status < 400) || response.url !== url)
      throw ctx.fail.authenticationExpired(
        client
          ? "Lumo Code session expired. Run lumo keys to renew it, or lumo login to sign in again."
          : "Lumo session expired. Replace the AUTH cookie from lumo.proton.me.",
      );
    if (status === 403) throw ctx.fail.permissionDenied("Check that your account can view the Lumo API balance.");
    if (status === 429) {
      const retry = (response.headers["retry-after"] || "").trim();
      const seconds = /^\d+$/.test(retry)
        ? Number(retry)
        : Math.ceil((Date.parse(retry) - ctx.date.now().getTime()) / 1000);
      if (!Number.isSafeInteger(seconds) || seconds <= 0)
        throw ctx.fail.rateLimited("Lumo is rate limiting requests. Try again later.");
      // The host caps automatic retries at ten seconds. Never retry earlier than Proton permits.
      throw ctx.fail.rateLimited(
        `Lumo is rate limiting requests. Try again in ${seconds} ${seconds === 1 ? "second" : "seconds"}.`,
        seconds <= 10 ? { retryAfterSeconds: seconds } : undefined,
      );
    }
    if (status !== 200) throw ctx.fail.apiFailure("Lumo could not report the API credit balance. Try again later.");

    // AutoTopUp.SpendingLimit caps purchases. It is not a quota.
    const raw = body.Balance;
    if (body.Code !== 1000 || typeof raw !== "string" || raw.length > 64 || !/^-?[0-9]+(?:\.[0-9]+)?$/.test(raw))
      throw ctx.fail.parseFailure("Lumo returned an invalid credit balance. Update CodexBar and try again.");
    const amount = Number(raw) <= 0 ? "0" : raw.replace(/(\.[0-9]*[1-9])0+$|\.0+$/, "$1");
    const value = `${amount} ${amount === "1" ? "credit" : "credits"}`;
    return {
      sourceLabel: client ? "Lumo Code" : "cookie",
      usage: {
        details: [{ title: "API balance", rows: [{ label: "Balance", value }] }],
        dataConfidence: "exact",
      },
    };
  },
});
