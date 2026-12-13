#!/bin/bash
set -euo pipefail

source version.env
helpers="${1:?Expected verified app bundle}/Contents/Helpers"
assets="${2:?Expected release assets directory}"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export HOME="$work/home" CFFIXED_USER_HOME="$work/home" COPYFILE_DISABLE=1
mkdir -p "$HOME"

for architecture in arm64 x86_64; do
  stage="$work/$architecture"
  mkdir "$stage"
  binary="$stage/CodexBarCLI"
  lipo "$helpers/CodexBarCLI" -thin "$architecture" -output "$binary"
  test "$(lipo -archs "$binary")" = "$architecture"
  codesign --verify --strict --check-notarization -R '=anchor apple generic and certificate leaf[subject.OU] = "Y5PE65HELJ" and notarized' "$binary"
  otool -arch "$architecture" -l "$binary" | grep -A3 LC_BUILD_VERSION
  cp -R "$helpers/CodexBar_CodexBarCore.bundle" "$stage/"
  ln -s CodexBarCLI "$stage/codexbar"
  printf '%s\n' "$MARKETING_VERSION" > "$stage/VERSION"
  python3 Scripts/acknowledgements.py --text-output "$stage/THIRD_PARTY_NOTICES"
  arch "-$architecture" "$binary" --version | grep -Fx "CodexBar $MARKETING_VERSION"
  arch "-$architecture" "$binary" config validate --format json
  for entry in CodexBarCLI codexbar; do
    CODEXBAR_RESOURCE_SMOKE=1 arch "-$architecture" "$stage/$entry" | grep -Fx CODEXBAR_RESOURCE_SMOKE_OK
  done
  tar -czf "$assets/CodexBarCLI-v$MARKETING_VERSION-macos-$architecture.tar.gz" -C "$stage"     CodexBarCLI codexbar VERSION THIRD_PARTY_NOTICES CodexBar_CodexBarCore.bundle
done
