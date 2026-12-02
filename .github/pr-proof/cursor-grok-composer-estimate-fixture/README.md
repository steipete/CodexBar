# Cursor Grok/Composer estimate CLI fixture

Synthetic Tokscale-compatible `usage.json` for no-credential CLI proof.

## Events
- `grok-4.6`, `grok-4.7`, `composer-2.5`, `composer-2.5-fast`: omitted `totalCents` (estimate path)
- `grok-4.5`: reported `totalCents: 0` (must stay zero)
- `gpt-5.1`: reported `totalCents: 42.5` and `chargedCents: 12` (vendor + Cursor-metered)
- `claude-4.5-sonnet`: omitted cents (existing Claude estimate path)

## How to run (no Keychain / no live Cursor credentials)

Live Safari cookies can satisfy Auto mode without a Keychain prompt, so the web
fetch must be blocked for the local Tokscale fallback to run. On this host:

```bash
FIX=/tmp/cb-cursor-cli-proof
mkdir -p "$FIX/tokscale/cursor-cache" "$FIX/home" "$FIX/config"
cp .github/pr-proof/cursor-grok-composer-estimate-fixture/usage.json \
  "$FIX/tokscale/cursor-cache/usage.json"
printf '%s\n' '{"version":1,"providers":[]}' > "$FIX/config/config.json"

cat > /tmp/cb-no-network.sb <<'SB'
(version 1)
(deny default)
(allow file-read*)
(allow file-write*)
(allow process-exec)
(allow process-fork)
(allow sysctl-read)
(allow mach-lookup)
(allow mach-register)
(allow signal)
(allow iokit-open)
(allow ipc-posix*)
(deny network*)
SB

export HOME="$FIX/home"
export TOKSCALE_CONFIG_DIR="$FIX/tokscale"
export CODEXBAR_CONFIG="$FIX/config/config.json"

sandbox-exec -f /tmp/cb-no-network.sb \
  /path/to/CodexBarCLI cost --provider cursor --format json --pretty --days 2
```

`TOKSCALE_CONFIG_DIR` replaces `~/.config/tokscale`. Network denial makes the
dashboard fetch fail closed so Auto mode falls back to this cache.

## Caveat
Cursor CLI JSON still labels `source` as `web` for Cursor even when the local Tokscale fallback is used (`CLICostCommand` hardcode).
