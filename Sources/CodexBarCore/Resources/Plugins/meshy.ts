defineProvider({
  id: "meshy",
  name: "Meshy",
  endpoints: ["https://api.meshy.ai"],
  auth: { type: "bearer", secret: "MESHY_API_KEY" },
  settings: [
    { key: "MESHY_API_KEY", title: "API key", type: "secure" },
    { key: "MESSAGES", title: "Meshy", type: "plain" },
    { key: "CLIENT_VERSION", title: "Client version", type: "plain" },
  ],
  capabilities: ["http-status"],
  async fetchUsage(ctx) {
    const messages: Record<string, string> = JSON.parse(ctx.settings.get("MESSAGES") || "{}");
    const message = (key: string): string => messages[key] || key;
    const version = ctx.settings.get("CLIENT_VERSION") || "0.0.0";
    const response = await ctx.http.get("https://api.meshy.ai/openapi/v1/balance", {
      headers: { "User-Agent": `CodexBar/${version}` },
    });
    if (response.status === 401) throw ctx.fail.authenticationExpired(message("Check your API key in Settings."));
    if (response.status === 403) throw ctx.fail.permissionDenied(message("Check your API key in Settings."));
    if (response.status === 429)
      throw ctx.fail.rateLimited(message("Meshy is rate limiting requests. Try again later."));
    if (response.status >= 500)
      throw ctx.fail.providerUnavailable(message("Meshy request failed. Try refreshing later."));
    if (response.status !== 200) throw ctx.fail.apiFailure(message("Meshy request failed. Try refreshing later."));
    const fail = (): never => {
      throw ctx.fail.parseFailure(message("Meshy returned an unrecognized response. Update CodexBar and try again."));
    };
    let body;
    try {
      body = JSON.parse(response.bodyText);
    } catch (error) {
      void error;
      return fail();
    }
    if (!body || typeof body !== "object" || Array.isArray(body)) return fail();
    const balance: unknown = body.balance;
    if (typeof balance !== "number" || !Number.isSafeInteger(balance) || balance < 0) return fail();
    return {
      details: [
        {
          title: "Credits",
          rows: [{ label: "Balance", value: ctx.format.number(balance) }],
        },
      ],
      dataConfidence: "exact",
    };
  },
});
