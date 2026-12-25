# Cost reporting periods

Usage & Spend creates chart, ledger, and activity views as they approach the visible part of the scrolling pane. This reduces opening work without changing reporting windows, retained source data, or exported records.

The **Models** view ranks models across providers within each displayed currency. Percentages use
estimated spend when every named model is priced, or tracked tokens within a single provider when
pricing is unavailable. Partial model history keeps the recorded values visible without percentages;
unpriced models from different providers are not compared by token share.

Share-card previews and exported images follow the app's current light or dark appearance. Their
subscription amounts, coverage, separate currencies, and aggregate-only content are unchanged.
Subscription and model rows identify each provider by its bundled mark, which stays legible on
both the light and dark card.

## Prompt-cache counterfactual

The Usage & Spend summary shows **Cache savings at API list prices** when native Claude or Codex request
records have priced cache usage in the selected period/day. It estimates the same prompts billed as plain
input, less their request-level cache-read charges and cache-write premiums. Output stays in both prices.
This is an API-list-price comparison, separate from subscription charges or an authoritative bill.

Pricing follows each reconciled request's model, context threshold, date, and supported tier; daily/model
aggregates are never repriced into a savings estimate. Claude retains five-minute writes, one-hour writes,
and the unknown-duration remainder. Unknown write duration uses the conservative one-hour rate only for
those tokens. Missing cache tariffs, incomplete requests, vendor-recorded amounts, subscription-included
requests, and custom-priced Codex requests stay outside the API-priced cohort. Pi/OMP and other sources
without this accounting also stay outside it. Exclusions and incomplete scans mark the summary **Partial estimate**.

Negative net savings remain negative. The tooltip's ratio uses the API-estimated cost of exactly the same
priced requests, including the same unknown-duration assumption, and is omitted at zero cost. It never
divides by combined provider spend or subscription fees. The line hides if no priced cache usage exists;
no extra menus, model columns, data sources, or settings are added. Currency conversion follows the summary.
Ordinary cost totals and the combined **This Mac** scan are unchanged.

## Conversation usage details

In a cost submenu with session records, click a conversation to open the shared Sessions inspector in
Usage & Spend and inspect its input, cached input, uncached input, output,
reasoning, requests, estimated cost, and per-model breakdown. The search icon next to Conversations opens
the same inspector for all conversations retained in that menu's current account and history window.
The Sessions section in Usage & Spend reuses this component and selects providers/accounts separately;
identical session IDs from different sources remain isolated. Sources provide `CostUsageSessionBreakdown`
records with normalized token buckets; absent session data, turn records, and prices stay unavailable.
A provider appearing in the app does not by itself mean its backend supplies session records.
Search matches conversation names or IDs. Sort by recent activity, token count, or cost in either
direction; unknown values stay last.

Expand a turn to inspect the input, cache hits, output, reasoning, request count, and estimated spend
recorded during that turn in the selected history window. Model requests expand into individual
de-duplicated usage records with their recorded or estimated prices. Local native tool activity can
also be expanded for that turn, including names, outcomes, durations, and available input/output.
Tools have no separate token or monetary cost in this log; their content can contribute to later
model requests. This view does not estimate a tool's price from its duration or output length.

Messages sharing a turn cannot be priced separately. Missing turn ownership or older history without
request records appears as unattributed usage; unavailable prices remain unknown. Requests outside the
selected period and usage belonging to separate subagent sessions are not added to a parent's turn.
Selected-day tool activity ends at the next local day boundary, including when daylight saving skips midnight.
For the Codex adapter, automatic approval-review sessions can appear alongside user-created
conversations because its scanner reads local Codex session logs. A recorded zero-dollar amount does not imply zero tokens.

The inspector uses the existing cost snapshot and preferred currency. Cached input is a subset of input;
reasoning is a subset of output. Unavailable counters or prices remain unavailable rather than becoming
zero. Hide personal information also masks the browser's names and prevents search from revealing them.

Ordinary refreshes retain session summaries and a source handle, without building request-detail arrays.
Selecting a native Codex session reads only that session's existing SQLite rows. The read is limited to
5,000 requests, 8 MiB of request payload, 1 MiB of file metadata, and 5,000 day/model aggregates with
1 MiB of model names. Persisted pricing metadata has a separate 1 MiB limit. If a limit is exceeded or
the source or its catch-up checkpoint has changed, the summary stays visible and request details are unavailable; totals are never
silently truncated. Changing selection cancels the previous read, and closing the inspector releases its
request details. Session accounting keeps the source snapshot's reporting period even when a chart day
is selected. No additional history store is created.

## Overview token chart

With **Merge icons** on and **Cost summary** set to **Inline only** or **Inline + submenu**, open **Overview** to see tracked tokens above the provider limits. The **Usage & Spend** summary below the providers keeps its configured reporting period. Each bar stacks the included accounts by provider, using the same source exclusions as Usage & Spend. The total can include enabled providers whose cards are hidden from Overview. Providers without token history support, including spend-only feeds, do not count as missing.

- **24H** shows the current hour so far and the preceding 23 hourly buckets. Providers with only daily history cannot contribute hourly counts.
- **7D** (default) and **30D** include today. A dash marks unavailable data. A tilde (~) marks a recorded subtotal when the local scan is incomplete. Days the scan has not reached stay unknown, including days before the first or after the last recorded request. **Partial data** warns of a gap in the selected range, such as a missing provider or an incomplete day. Hover over the range label for details by provider.
- Hover over a bar for its breakdown. Click to pin it, then click again to release it. The legend shows provider counts and their total for the selected bar, or for the whole range when no bar is selected.

Switching ranges uses cached history and leaves the reporting period for spend and sharing unchanged.

## History windows

Long model breakdowns in cost-history submenus use a scrollable list whose scrollbar stays aligned with the menu edge.

Usage & Spend captures daily/hourly summaries and conversation/project details without retaining exact quota-window events or an unused native accounting alternative. This lets obsolete quota payloads be released after their source publication is replaced or cleared. The source publication and regular menu quota data keep their own lifetimes; dashboard totals, Overview, and stale last-known details are unchanged.

The menu's **History window** supports rolling days, **Month to date**, and **All**. Usage & Spend uses the same period model and keeps its own range selection. Existing saved day counts retain their rolling windows; the dashboard's former All selection migrates to All available history.

Usage & Spend prepares its detailed display model on demand and reuses it until the source, period, or selection changes. Background publications keep Overview current without eagerly preparing an unused dashboard model. Underlying source history remains available; a dashboard view that still observes updates can continue to request the model.

Usage & Spend groups ranges longer than 45 reporting days by week, and ranges longer than 180 days by month. Select a bucket to inspect its days, then a day with hourly records to inspect individual hours. Daily scrolling keeps whole reporting days visible across daylight-saving changes. Hour labels use a shared 24-hour clock and include UTC offsets in the inspector to distinguish repeated hours. The legend can isolate an account without changing dashboard totals. It shows sources with recorded amounts in the displayed range, drilled interval, or hourly day, including recorded zero-dollar amounts. Sources without priced records in that scope are omitted; account labels and colors stay stable. Legend chips and inspector amounts wrap in narrow windows. Daily inspection only selects existing buckets, so plot padding cannot produce an adjacent date with an empty inspector.

Chart summaries describe **recorded spend**, not an authoritative bill. A priced day alongside an unpriced day keeps the source and period totals unavailable. Missing hours remain distinct from recorded zero, incomplete sources retain their lower-bound marker, and an empty daily chart shows no usage only when coverage proves zero spend for the selected sources and interval. Aggregates that cannot be represented remain unavailable; valid individual records stay in the accounting model.

Month to date starts at midnight on the first day of the current month and includes today. It uses the pinned cost-bucketing time zone from Settings, falling back to the current local zone. Calendar arithmetic handles leap years and 23/25-hour daylight-saving days. Local log scans reuse Gregorian calendars and the latest day interval for up to eight time zones; crossing a day boundary or changing zones resolves the day again without changing stored cost-cache identities. Each operation resolves its window again, and cache identities include the selection, dates, and time zone.

Daily-backed provider reports also narrow their dated rows and totals when a shorter rolling history window is selected. Equal or wider selections retain the source's original window, including OpenRouter's default 30 completed UTC days. A shorter selection drops wider billing-cycle labels and aggregate metered amounts, preserves unavailable counters, and never expands the source's established history coverage. A positive aggregate without dated rows stays unavailable in a shorter window and cannot establish zero-filled daily coverage. A mixed-source report becomes unknown provenance after narrowing when its daily rows do not retain the metered/estimated spend split. Partial source coverage remains qualified with the selected window's label and in shorter comparison rows.

Codex cached reports project retained history onto the requested period before building daily, hourly, and quota-window entries. A shorter selection preserves the wider cached history while reporting only its own tokens and spend.

Inline menu cost and token charts retain one slot for every calendar day in the selected window. A missing day is zero only after the history scan covers that window; incomplete scans and recorded unpriced costs remain unknown. OpenAI, Mistral, OpenRouter, and xAI use their UTC billing-day calendars for selection, charts, and comparison totals. DeepSeek retains the calendar supplied by each native feed; local history follows the selected bucket time zone. Narrowed provider windows and projected cached reports carry their own end date and billing calendar without changing the source observation timestamp. A shorter selection never reuses a previous billing day's session values as Today.

The menu selection also supplies the default for `codexbar cost`, the HTTP `/cost` endpoint, and widget cost summaries. The widget metric is named **Cost**; its displayed period comes from the app's snapshot. Explicit CLI options override the saved selection:

```sh
codexbar cost --period month-to-date --json
codexbar cost --period all --json
codexbar cost --days 7 --json
```

`--days N` always selects a rolling window, even alongside `--period`. Rolling windows accept 1–365 days and default to 30 on installations without a saved selection. JSON includes `reportingPeriod`, `historyLabel`, and period totals under `totals`; the existing `last30DaysTokens` and `last30DaysCostUSD` compatibility fields retain their documented meaning.

An explicit `--days` value must be an integer; malformed, fractional, or overflowing values fail with an argument error. Valid integers are clamped to 1–365 days.

The existing host-summary protocol (`--remote` and `--summary-only`) remains limited to 1–365 days. When All is selected, use an explicit `--days N` for those modes.

All reads the available source history, including local logs older than a year. Missing or deleted logs cannot be recovered, provider APIs can impose their own history limits, and incomplete scans remain marked as incomplete. Local priority metadata is reconciled only for recorded days, without a fixed earliest-year cutoff or empty-day cache entries. This is not a permanent ledger or a lifetime bill since installation. The separate token-activity heatmap still covers one year.

Cursor's quota bars keep the billing-cycle dates reported by Cursor. Calendar-month cost is a complementary view of dated usage events; it does not reinterpret a mid-month billing-cycle allowance as a calendar-month quota.

Claude cache updates reconcile transcript rows once per load and reuse that ordered result for cached daily totals and the report. Duplicate winners reference the existing transcript rows until the final ordered result is assembled, reducing temporary memory use for large histories. Winner precedence, report ordering, and cache invalidation remain unchanged; separate reporting windows still retain their own rows.

Within each transcript scan or cache decode, repeated session IDs and model names share string storage without changing their UTF-8 spelling or the saved JSON.

Claude and Vertex reserve the final transcript row count during cache decoding and parsed-row assembly, reducing retained spare capacity without changing cache bytes or report ordering.

Claude and Vertex cache saves reuse encoded transcript fragments when their metadata bytes and row contents are unchanged. The bounded memo retains byte ranges in the previous artifact instead of encoded values; saves stream those ranges and newly encoded files into a replacement artifact. Reuse requires the same device, inode, size, and nanosecond modification time. Each cache URL has independent fragments; removed files are discarded and the memo can be evicted without changing saved JSON or report results. Transcript-cache loads use mapped input that is released after decoding. Transcript rows are stored in a packed binary form behind the JSON file records.

The Models lens withholds spend shares when the selected period or day contains unpriced requests, even when known
model subtotals add up. It keeps the known amounts and marks the breakdown as partial. A fully priced selected day
retains its shares even when another day in the wider reporting period has unpriced requests.
Snapshot-backed sources reuse Usage & Spend data when same-day refreshes publish identical history. Changes to
amounts, pricing, completeness, model details, source ownership, or the source coverage day still reload it.
A successful refresh can also recover a prior load failure. Snapshot timestamps remain the actual fetch times.
