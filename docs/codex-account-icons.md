---
summary: "Show weekly usage for selected Codex OAuth accounts side by side in the macOS menu bar."
read_when:
  - Choosing Codex accounts for the menu bar
  - Reviewing account selection and refresh ownership for Codex status items
---

# Choose which Codex accounts appear in the menu bar

In **Settings → Providers → Codex**, select **OAuth API** as the source and turn off **Merge Icons**.
With two or more eligible accounts, check up to four accounts under **Menu bar · Weekly usage**.

For example, with usage set to show the percentage used, two items might read `1· 72%` and `2· 31%`.
Each number stays with its account when the active login changes or the account list moves.
Click either item to see that account's session and weekly percentages. The Codex submenu opens the
usual provider controls. Inspecting the numbers leaves the active login alone.

- Clearing the last checkbox restores the original Codex item and its layout.
- Merge Icons and other sources suspend the separate items while preserving the choices.
- Hide Personal Info replaces account names in the menu and tooltip with numbered labels.
- A missing or ambiguous account stays unchecked or unavailable until it can be identified.
  You can uncheck an unavailable pin. Removing a saved account in Settings clears its selection.

## How the binding works

The selection uses the same local digest as a Codex account name, based on the normalized login and
workspace. Both must be present and the combination must be unique. A different login at the same
profile path, or a different workspace with the same email, cannot inherit the selection.
This identifies a login and workspace pair, not an immutable person if the provider reassigns both.
The versioned local preference stores only that digest, a display number and a random UUID for
macOS placement. It does not store raw labels or credentials.

The regular Codex refresh includes the selected rows alongside the active one within the existing
six-account limit. Explicit refresh requests keep their original scope. The menu bar uses cached
account rows with a matching login, workspace and account source, even after OAuth token rotation.
The stacked menu and widgets use the same six-account selection. Expired windows show a dash.
Missing and failed readings never fall back to the active account. The compact items use the shared weekly percentage renderer,
independently of the layout saved for the single provider item.

Related discussions: [#5616](https://github.com/steipete/CodexBar/issues/5616) and
[account icon design](claude-multi-account-and-status-items.md#per-account-status-item-behavior).
