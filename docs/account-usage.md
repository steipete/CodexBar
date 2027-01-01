# Compact account usage

A local exporter can supply a read-only account list for Codex and Antigravity. This is optional.
Create `account-usage.json` next to the active CodexBar configuration file, usually in
`~/.config/codexbar/`. Open the menu again to pick up changes. Remove the export to turn it off.

Open **Overview** and choose **Codex · VPS** or **Antigravity · VPS**. The heading counts every
exported account. Expand it to see how many have a live reading, need sign-in, are disabled or
have no usable reading. The list adapts to the screen height and scrolls when necessary.

Read the two columns together. Blue shows the remaining session quota and purple shows the
remaining weekly quota for Codex. Antigravity shows independent Gemini and Claude quotas.
Each average gives equal weight to valid readings for that metric. A dash means no current
reading. A real zero counts and leaves the bar empty. An exhausted weekly limit also blocks a
measured Codex session until the weekly reset. A partial weekly balance leaves the session
unchanged. The averages do not estimate pooled tokens or cost.

Choose an account to see additional windows and reset times inline. The list honors **Hide
personal information**. Choose the same heading again to collapse the list. Reopening the menu
reloads the file and collapses all details. After 15 minutes without an update, the list marks
the data stale and hides the live bars and averages.

## Optional Claude switcher bars

To show both 5-hour and 7-day remaining quota behind local Claude account names, run
`defaults write com.steipete.codexbar claudeSwitcherSessionBars -bool true` and relaunch.
Use `false` to turn this off. This uses the app’s Claude account refresh path independently
of the export. An exhausted account-wide week blocks a measured session. Missing readings
remain blank and do not imply that the account is out of quota.

## Export format

Use Unix seconds for timestamps and percentages remaining from 0 to 100. Use an opaque unique
identifier within each provider. Send one group per provider and at most one window of each kind
per account. Codex accepts `Session`, `Weekly` and `Code review`. Antigravity accepts `Gemini` and
`Claude`. The available states are `ready`, `disabled`, `signIn` and `unavailable`. Only ready accounts
supply live readings. A sign-in or unavailable row may carry historical windows with a Unix
timestamp in `cachedAt`. They appear only in expanded details and never affect the averages. Replace the sample timestamps with current values before trying this example.

```json
{
  "version": 1,
  "updatedAt": 1750000000,
  "groups": [
    {
      "provider": "codex",
      "accounts": [
        {
          "id": "one",
          "label": "Personal",
          "state": "ready",
          "windows": [
            {"title": "Session", "remaining": 54, "resetAt": 1750010000},
            {"title": "Weekly", "remaining": 76, "resetAt": 1750500000}
          ]
        },
        {"id": "two", "label": "Work", "state": "signIn", "windows": []}
      ]
    },
    {
      "provider": "antigravity",
      "accounts": [
        {
          "id": "three",
          "label": "Studio",
          "state": "ready",
          "windows": [{"title": "Gemini", "remaining": 40}, {"title": "Claude", "remaining": 62}]
        }
      ]
    }
  ]
}
```

Write the file atomically with owner-only permissions. Keep credentials, authorization headers and
session identifiers out of the file. The app reads a regular file up to 512 KiB with up to 500 rows
per group. It does not execute exporters, connect to a remote host, switch logins, or add these
readings to local usage history, notifications or spend.
