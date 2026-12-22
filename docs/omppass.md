---
summary: "OMP Pass API-key setup, multiple accounts, and five-hour and weekly limits."
provider_id: omppass
provider_name: OMP Pass
provider_source: API key for the pass's five-hour and weekly limits, plan renewal, and limit reset credits.
plugin_scope: Fixed-origin bearer GET for rolling five-hour and weekly fractions, plan, and reset credits, on both engines.
read_when:
  - Configuring OMP Pass usage tracking
  - Debugging Stencil Cloud usage responses
---

# OMP Pass

[OMP Pass](https://pass.omp.sh/) is the Stencil Cloud subscription used by the oh-my-pi coding agent. Create a
personal `sk-omp-…` key at [cloud.stencil.so](https://cloud.stencil.so/), then enable OMP Pass in Settings → Providers
and save the key, or use the CLI:

```bash
printf '%s' "$STENCIL_API_KEY" | codexbar config set-api-key --provider omppass --stdin
codexbar usage --provider omppass
```

`STENCIL_API_KEY` is the same variable omp reads. The provider is disabled by default. CodexBar does not read omp's or
Tern's saved sign-in: omp encrypts it with a Keychain-held key, and both apps rotate their own refresh tokens.

## Multiple accounts

Settings → Providers → OMP Pass stores labeled API keys, one per account. The selected key overrides the configured
API key and `STENCIL_API_KEY` for that fetch.

## Usage

Each refresh makes one read-only bearer-authenticated request:

```text
GET https://cloud.stencil.so/v1/usage
```

- `windows.rolling5h` and `windows.weekly7d` provide the used fraction and reset time. A window without a reset time
  shows its percentage without a countdown.
- The endpoint can report an active window as 0% with no reset time for hours, then restore it. CodexBar keeps the
  last reading in memory until its reset time passes or the reset credit count drops. After a restart, or in a
  one-shot CLI run, there is no earlier reading, so a false 0% cannot be detected.
- `plan.name` is shown as the plan, and `plan.periodEnd` as the renewal date while the plan is active.
- `resets.available` is shown as **Limit Reset Credits**. CodexBar never spends one.

The endpoint reports fractions, not dollars, so CodexBar shows no spend. An account without a pass reports an error
instead of an unused quota.
