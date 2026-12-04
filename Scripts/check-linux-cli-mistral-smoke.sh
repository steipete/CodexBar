#!/usr/bin/env bash
set -euo pipefail

bin="${1:?Usage: check-linux-cli-mistral-smoke.sh <codexbar-cli>}"
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT

config="$work_dir/config.json"

expect_usage_failure() {
  local key="$1" expected="$2" status=0
  shift 2
  env -i PATH="$PATH" HOME="$work_dir" CODEXBAR_CONFIG="$config" \
    CODEXBAR_DISABLE_KEYCHAIN_ACCESS=1 MISTRAL_API_KEY="$key" \
    "$bin" usage --provider mistral "$@" >"$work_dir/stdout" 2>"$work_dir/stderr" || status=$?
  if [[ "$status" -ne 1 ]] || ! grep -Fq -- "$expected" "$work_dir/stderr" ||
    grep -Fq 'Error: Error:' "$work_dir/stderr"; then
    printf 'Unexpected Mistral CLI result (exit %s); expected %s\n' "$status" "$expected" >&2
    cat "$work_dir/stderr" >&2
    return 1
  fi
}

expect_usage_failure '' 'Set MISTRAL_API_KEY'
expect_usage_failure '' 'Set a Mistral API key' --source api

# A configured but malformed key passes the Auto gate and fails before any HTTP request.
# Disable cookies so Auto cannot attempt a fallback.
printf '%s\n' '{"version":1,"providers":[{"id":"mistral","enabled":true,"cookieSource":"off"}]}' > "$config"
expect_usage_failure 'invalid key with spaces' 'The Mistral API key is malformed'

printf 'Mistral CLI setup smoke test passed.\n'
