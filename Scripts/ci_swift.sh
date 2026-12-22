#!/usr/bin/env bash
set -euo pipefail

# Build and locate the same debug products for discovery, direct launch and plugin goldens.
case "${1:-}" in
  test|build)
    command_name="$1"
    shift
    exec swift "$command_name" --build-system native --disable-index-store -Xswiftc -gnone "$@"
    ;;
  *) exec swift "$@" ;;
esac
