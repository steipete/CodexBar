---
summary: "Aside weekly plan credits and reset time from the Aside CLI."
provider_id: aside_cli
provider_name: Aside
provider_auth: cli
provider_source: Weekly credits, reset time and separate add-on balance from the Aside CLI.
read_when:
  - Setting up Aside or troubleshooting a missing weekly allowance
---

# Aside

Run `aside usage` to check the account and plan. If needed, run `aside login` or keep Aside Browser
running with the intended account signed in. Enable **Aside** in **Settings → Providers** or run
`codexbar usage --provider aside_cli --source cli`. The provider is off by default.
The underscore in `aside_cli` keeps the native ID outside the user plugin naming rules.
Plugins such as `aside` and `asidecli` keep their settings and approvals.

Both Auto and CLI read `aside usage --json`. CodexBar checks for the command in `aside --help` first
because older versions can interpret positional arguments as prompts. If the command is missing,
update the Aside CLI. Set `ASIDE_CLI_PATH` to the executable if it is outside the normal search path.

The bar tracks the [weekly plan allowance](https://docs.aside.com/help/subscription). The reset time
is the next credit refill. Purchased add-on credits appear separately
when optional credits and extra usage are enabled.
The CLI handles authentication. CodexBar does not import cookies or contact a local billing port.
