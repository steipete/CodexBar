# Compact account usage

A local exporter can supply a read-only account list for Codex and Antigravity. This is optional.
Create `account-usage.json` next to the active CodexBar configuration file, usually in
`~/.config/codexbar/`. Open the menu again to pick up changes. Remove the export to turn it off.

Open **Overview** and choose **Codex · VPS** or **Antigravity · VPS**. The first number counts
accounts with a current reading for the first metric. The second counts every exported account.
Each average gives equal weight to each valid reading for that metric. Missing values, disabled
accounts, sign-in failures and expired windows contribute no reading. A real zero counts.
The averages describe remaining percentages across accounts and do not estimate pooled tokens or cost.

Select a metric to compare the same window on every row. Choose an account to see its other windows
and reset times. The list honors **Hide personal information**. Everything stays inside the menu.
Choose the same heading again to collapse the list. Reopening the menu reloads the file and collapses all details.
After 15 minutes without an update, the menu marks the data stale and hides the averages.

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
