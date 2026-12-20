---
summary: "Proposal for showing selected Codex OAuth accounts side by side in the macOS menu bar."
read_when:
  - Reviewing account selection and refresh ownership for Codex status items
---

# Choose which Codex accounts appear in the menu bar

**Proposal for [#5616](https://github.com/steipete/CodexBar/issues/5616).** This needs product and privacy review.
It applies the [account icon design](claude-multi-account-and-status-items.md#per-account-status-item-behavior)
to one case from [#4772](https://github.com/steipete/CodexBar/issues/4772).

## What the user sees

In Settings → Providers → Codex → Accounts, keep **One provider icon** as the default.
Offer **Selected account icons** with checkboxes for up to four accounts. With A and B checked,
the closed menu bar could show `A 72%   B 31%`. Each item uses the existing Codex layout and
its own quota windows. Clicking B opens B's details. It never switches the active account.

- Replace the single Codex item while selections exist. Clearing the last selection restores it in its old position.
- Merge Icons suspends the selection and disables the checkboxes. Turning it off restores the choices.
- Use short aliases or ordinals. With Hide Personal Info on, use ordinals everywhere, including tooltips and
  accessibility labels. Keep the numbers stable when the active account or sort order changes.

## How a selection stays attached

The Codex adapter must resolve a unique, stable provider user ID and workspace ID from the same authorized
OAuth account before offering its checkbox. A workspace can have several members. A login can have several
workspaces. The current visible row alone cannot prove both IDs. Exposing a verified pair inside the adapter
is a prerequisite. Leave unverified rows, ambiguous matches and ambient PAT usage ineligible.

Store a versioned, local list of opaque bindings, separate from the existing provider layout. Each binding holds
a random item UUID, an ordinal and a device-local keyed digest of the namespaced, length-delimited user/workspace
pair. Use the UUID for the macOS autosave name. Keep raw IDs, email, aliases, credentials and profile paths out
of this preference and logs. A missing key or unknown version disables the bindings until the user reselects.
Older builds can ignore the preference and keep using the provider item.

Reconcile each binding against the fresh account list before displaying usage. Project the matched row through
`ProviderAccountUsageSnapshot` with a Codex-specific source and the opaque binding ID. Reordering, renaming or
rotating credentials preserves the selection only when the verified pair still matches. Never follow a slot,
the current system login or a reused profile path.

## Refresh and failure behavior

Use the existing Codex refresh schedule. Resolve selected bindings to current row IDs for that cycle only.
Deduplicate them with active and Overview requests. Keep the active account first, then rotate the remaining
slots among pending rows within the existing batch and concurrency limits. A pin adds no timer, extra batch
or login prompt. With the setting off, leave refresh demand unchanged.

Accept a result only if its refresh generation, account guard and binding still match. Feed each item's
existing layout renderer from that account's reconciled `CodexAccountUsageSnapshot` alone. Show a dash for
a missing window, stale reading or expired login. Show the reason and last update when the user clicks.
Never substitute another window or account. Keep unresolved pins removable in Settings.

## Checks with synthetic accounts

| Action | Expected result |
| --- | --- |
| Select A and B, hide the menu, then make B active | Both readings remain visible in their original positions |
| Rename A, restart, then enable privacy mode | Same two owners, ordinal labels only |
| Replace B's profile with C while B refreshes | B shows a dash. Neither C nor B's late response fills it |
| Reauthenticate B in its original workspace | B recovers on a fresh matching reading |
| Explicitly remove B, then add it again | Delete B's binding and autosave entry on removal. Adding it requires a new selection |
| Enable Merge Icons, then turn it off | One merged item, then the selected accounts again |
| Clear the last checkbox | Original provider item, layout and refresh behavior return |
