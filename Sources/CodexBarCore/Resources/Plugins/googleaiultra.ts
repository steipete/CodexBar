defineProvider({
  id: "googleaiultra",
  name: "Google AI Ultra",
  endpoints: [],
  settings: [{ key: "REPORT", title: "Hermes usage report", type: "plain" }],
  async fetchUsage(ctx) {
    const invalid = () =>
      ctx.fail.parseFailure("Invalid Google AI Ultra report. Export usage from Hermes Agent again.");
    let report;
    try {
      report = JSON.parse(ctx.settings.get("REPORT") || "");
    } catch (error) {
      void error;
      throw invalid();
    }
    if (!report || report.provider !== "google-ai-ultra" || report.source !== "google") throw invalid();
    if (report.unavailable_reason)
      throw ctx.fail.providerUnavailable("Google AI Ultra usage is unavailable in Hermes Agent.");
    if (!Array.isArray(report.windows)) throw invalid();
    const monthly = report.windows.filter(
      (item: { label?: string } | null) => item && item.label === "Monthly allowance",
    );
    if (monthly.length !== 1) throw invalid();
    const { used_percent: used, resets_at: reset } = monthly[0];
    if (!Number.isFinite(used) || used < 0 || used > 100) throw invalid();

    let resetsAt = null;
    let windowMinutes = null;
    if (reset != null) {
      if (typeof reset !== "string" || !/(?:Z|[+-]\d{2}:\d{2})$/.test(reset)) throw invalid();
      try {
        resetsAt = ctx.date.iso(reset);
      } catch (error) {
        void error;
        throw invalid();
      }
      // The plugin clock is the export time. Reject a cycle that has since ended.
      if (resetsAt.getTime() <= Date.now()) {
        throw ctx.fail.providerUnavailable("This allowance has reset. Export usage from Hermes Agent again.");
      }
      windowMinutes = Math.trunc((resetsAt.getTime() - ctx.date.addMonths(resetsAt, -1, "UTC").getTime()) / 60000);
    }
    return {
      primary: { title: "Monthly allowance", usedPercent: used, windowMinutes, resetsAt },
      dataConfidence: "exact",
    };
  },
});
