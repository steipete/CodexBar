#!/usr/bin/env bash

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/codexbar-test-sharding.XXXXXX")"
trap 'rm -rf "${TEMP_DIR}"' EXIT

IFS= read -r -d '' FAKE_SWIFT_SCRIPT <<'EOF' || true
set -euo pipefail

printf '%s\n' "$*" >> "${FAKE_SWIFT_LOG}"
if [[ -n "${FAKE_SWIFT_DISCOVERY_HOMES:-}" && ( "$*" == "test list" || "$*" == "build --show-bin-path" ) ]]; then
  home_state=missing
  if [[ -d "${HOME}" ]]; then
    home_state=present
  fi
  printf '%s|%s|%s|%s\n' "$*" "${HOME}" "${CFFIXED_USER_HOME:-}" "${home_state}" >> "${FAKE_SWIFT_DISCOVERY_HOMES}"
fi
if [[ "$*" == "build --show-bin-path" ]]; then
  printf '%s\n' "${FAKE_SWIFT_BIN_PATH:?}"
  exit 0
fi
if [[ "$*" == "test list" ]]; then
  if [[ "${FAKE_SWIFT_MODE:-success}" == "list_fail" ]]; then
    sleep "${FAKE_SWIFT_LIST_DELAY:?}"
    printf 'test-list stdout marker\n'
    printf 'test-list stderr marker\n' >&2
    exit 42
  fi
  if [[ "${FAKE_SWIFT_MODE:-success}" == "list_sparkle_fail_once" && ! -f "${FAKE_SWIFT_STATE}" ]]; then
    printf 'failed\n' > "${FAKE_SWIFT_STATE}"
    printf 'Library not loaded: @rpath/Sparkle.framework/Versions/B/Sparkle\n' >&2
    printf 'tried: %s/PackageFrameworks/Sparkle.framework/Versions/B/Sparkle\n' \
      "${FAKE_SWIFT_BIN_PATH:?}" >&2
    exit 1
  fi
  printf '%s\n' \
    "CodexBarTests.Alpha/test_one()" \
    "CodexBarTests.Alpha/test_two(argument:)" \
    "CodexBarTests.Beta/test_two" \
    "CodexBarTests.Gamma/test_three" \
    "CodexBarTests.Delta/test_four" \
    "CodexBarTests.Epsilon/test_five" \
    "CodexBarTests.Zeta/test_six" \
    "CodexBarTests.Eta/test_seven" \
    "CodexBarTests.Theta/test_eight" \
    'CodexBarTests.`top level works`()' \
    'CodexBarTests.`top/level slash works`()'
  exit 0
fi

is_group=0
if [[ "$*" == *"|"* ]]; then
  is_group=1
fi

next_group_attempt() {
  local attempt=0
  if [[ -f "${FAKE_SWIFT_STATE}" ]]; then
    read -r attempt < "${FAKE_SWIFT_STATE}"
  fi
  attempt=$((attempt + 1))
  printf '%s\n' "${attempt}" > "${FAKE_SWIFT_STATE}"
  printf '%s\n' "${attempt}"
}

case "${FAKE_SWIFT_MODE:-success}" in
  group_fail_once)
    if [[ "${is_group}" == "1" && "$(next_group_attempt)" == "1" ]]; then
      exit 1
    fi
    ;;
  group_always_fail)
    if [[ "${is_group}" == "1" ]]; then
      exit 1
    fi
    ;;
  group_timeout)
    if [[ "${is_group}" == "1" ]]; then
      sleep 2
    fi
    ;;
  singleton_timeout)
    if [[ "${is_group}" == "0" ]]; then
      sleep 2
    fi
    ;;
  group_fail_then_timeout)
    if [[ "${is_group}" == "1" ]]; then
      attempt="$(next_group_attempt)"
      if [[ "${attempt}" == "1" ]]; then
        exit 1
      fi
      sleep 2
    fi
    ;;
  record_home)
    [[ -d "${HOME}" ]] || exit 1
    printf '%s|%s\n' "${HOME}" "${CFFIXED_USER_HOME:-}" >> "${FAKE_SWIFT_HOMES:?}"
    ;;
esac
echo '◇ Test run started.'
echo '✔ Test run with 1 test in 1 suite passed after 0.001 seconds.'
EOF

reset_case() {
  local name="$1"
  export FAKE_SWIFT_LOG="${TEMP_DIR}/${name}-swift.log"
  export FAKE_SWIFT_STATE="${TEMP_DIR}/${name}-state"
  export GITHUB_STEP_SUMMARY="${TEMP_DIR}/${name}-summary.md"
  rm -f "${FAKE_SWIFT_LOG}" "${FAKE_SWIFT_STATE}" "${GITHUB_STEP_SUMMARY}"
}

run_harness() {
  python3 "${ROOT_DIR}/Scripts/ci_swift_test_by_suite.py" \
    "$@" \
    --swift-command /bin/bash \
    --swift-command-arg=-c \
    --swift-command-arg="${FAKE_SWIFT_SCRIPT}" \
    --swift-command-arg=fake-swift
}

python3 - "${ROOT_DIR}/.github/workflows/ci.yml" <<'PY'
import pathlib
import re
import sys

workflow = pathlib.Path(sys.argv[1]).read_text()
if "types: [opened, synchronize, reopened, ready_for_review, converted_to_draft]" not in workflow:
    raise SystemExit("CI must rerun when a pull request becomes ready or draft")
if "CI_PULL_REQUEST_DRAFT: ${{ github.event.pull_request.draft || false }}" not in workflow:
    raise SystemExit("CI must pass draft state to the macOS test gate")
if "macos-tests-deferred: ${{ steps.macos-tests.outputs.macos-tests-deferred }}" not in workflow:
    raise SystemExit("CI must expose whether macOS tests were deferred")
job_match = re.search(r"(?ms)^  swift-test-macos:\n(?P<body>.*?)(?=^  [a-zA-Z0-9_-]+:|\Z)", workflow)
if not job_match:
    raise SystemExit("swift-test-macos job not found in CI workflow")

job = job_match.group("body")
required_not_deferred = (
    "if: ${{ needs.changes.outputs.macos-tests == 'true' && "
    "needs.changes.outputs.macos-tests-deferred != 'true' }}"
)
if required_not_deferred not in job:
    raise SystemExit("swift-test-macos must skip only required tests explicitly deferred for drafts")
if re.search(r"(?m)^\s+(matrix|shard-index|shard-count):", job):
    raise SystemExit("swift-test-macos must run the complete inventory on one runner")
job_timeout = re.search(r"(?m)^    timeout-minutes: (\d+)$", job)
test_step = re.search(r"(?ms)^      - name: Swift Test\n(.*?)(?=^      - |\Z)", job)
command = "./Scripts/test.sh --direct-workers 4 --swift-command ./Scripts/ci_swift.sh"
if not test_step or command not in [line.strip() for line in test_step.group(1).splitlines()]:
    raise SystemExit("required hosted tests must use the verified four-worker direct runner and CI build flags")
if "run: ./Scripts/test-plugin-engines.sh ./Scripts/ci_swift.sh" not in job:
    raise SystemExit("plugin goldens must use the same SwiftPM build as discovery")
if "continue-on-error" in test_step.group(1) or re.search(r"(?m)^\s+if:", test_step.group(1)):
    raise SystemExit("required full-inventory tests must remain gating")
if any(value in job for value in ["--limit-groups", "--shard-index", "--shard-count", "CODEXBAR_TEST_SHARD_"]):
    raise SystemExit("required hosted tests must not limit or shard the full inventory")
if any(value not in test_step.group(1) for value in [
    "CODEXBAR_TEST_GROUP_SIZE=8", "CODEXBAR_TEST_SUITE_TIMEOUT=120",
    "CODEXBAR_TEST_RETRY_NON_TIMEOUT_FAILURES=0",
]):
    raise SystemExit("required hosted tests must retain group size, deadlines and failure policy")
diagnostics = re.search(r"(?ms)^      - name: Collect crash reports on failure\n(.*?)(?=^      - |\Z)", job)
if not diagnostics or "if: ${{ failure() }}" not in diagnostics.group(1):
    raise SystemExit("crash diagnostics must run for required test failures")
if 'swift_test_diagnostics.py --since "$RUNNER_TEMP/codexbar-tests-started"' not in job:
    raise SystemExit("crash diagnostics must use the explicit test-start timestamp")
step_timeout = re.search(r"(?m)^        timeout-minutes: (\d+)$", test_step.group(1)) if test_step else None
if not step_timeout or int(step_timeout.group(1)) < 75:
    raise SystemExit("Swift Test must allow at least 75 minutes for discovery and execution")
if not job_timeout or int(job_timeout.group(1)) < int(step_timeout.group(1)) + 15:
    raise SystemExit("macOS job must leave at least 15 minutes outside Swift Test")
PY

reset_case retry
export FAKE_SWIFT_MODE=group_fail_once
run_harness --group-size 4 --timeout 10 > "${TEMP_DIR}/retry.log"
grep -Fq "failed with exit code 1; retrying group once" "${TEMP_DIR}/retry.log"
grep -Fq "Swift test timing summary:" "${TEMP_DIR}/retry.log"
grep -Fq '| Discovered selections | `10` |' "${GITHUB_STEP_SUMMARY}"
grep -Fq '| Selected selections | `10` |' "${GITHUB_STEP_SUMMARY}"
grep -Fq '| Selected groups | `3` |' "${GITHUB_STEP_SUMMARY}"
grep -Fq '| First-pass successful groups | `2` |' "${GITHUB_STEP_SUMMARY}"
grep -Fq '| First-pass failed groups | `1` |' "${GITHUB_STEP_SUMMARY}"
grep -Fq '| Full-group retries | `1` |' "${GITHUB_STEP_SUMMARY}"
grep -Fq '| Recovered groups | `1` |' "${GITHUB_STEP_SUMMARY}"
[[ "$(grep -c '^test --skip-build --no-parallel' "${FAKE_SWIFT_LOG}")" -eq 4 ]]
grep -Fq "CodexBarTests\\.Alpha" "${FAKE_SWIFT_LOG}"
grep -Fq "CodexBarTests\\.Beta" "${FAKE_SWIFT_LOG}"
grep -Fq "CodexBarTests\\..*top\\ level\\ works" "${FAKE_SWIFT_LOG}"
grep -Fq "CodexBarTests\\..*top/level\\ slash\\ works" "${FAKE_SWIFT_LOG}"
[[ "$(wc -l < "${FAKE_SWIFT_LOG}")" -eq 5 ]]

reset_case strict
export FAKE_SWIFT_MODE=group_fail_once
set +e
CODEXBAR_TEST_GROUP_SIZE=4 \
  CODEXBAR_TEST_SUITE_TIMEOUT=10 \
  CODEXBAR_TEST_RETRY_NON_TIMEOUT_FAILURES=0 \
  "${ROOT_DIR}/Scripts/test.sh" \
    --limit-groups 1 \
    --swift-command /bin/bash \
    --swift-command-arg=-c \
    --swift-command-arg="${FAKE_SWIFT_SCRIPT}" \
    --swift-command-arg=fake-swift \
    > "${TEMP_DIR}/strict.log" 2>&1
strict_status=$?
set -e
[[ "${strict_status}" -eq 1 ]]
grep -Fq '| First-pass failed groups | `1` |' "${GITHUB_STEP_SUMMARY}"
grep -Fq '| Full-group retries | `0` |' "${GITHUB_STEP_SUMMARY}"
grep -Fq '| Isolated selection retries | `0` |' "${GITHUB_STEP_SUMMARY}"
[[ "$(wc -l < "${FAKE_SWIFT_LOG}")" -eq 2 ]]

reset_case shard-0
export FAKE_SWIFT_MODE=success
run_harness --group-size 4 --timeout 10 --shard-index 0 --shard-count 2 > "${TEMP_DIR}/shard-0.log"
grep -Fq '| Shard | `1/2` |' "${GITHUB_STEP_SUMMARY}"
grep -Fq '| Selected selections | `6` |' "${GITHUB_STEP_SUMMARY}"
grep -Fq '| Selected groups | `2` |' "${GITHUB_STEP_SUMMARY}"

reset_case shard-1
run_harness --group-size 4 --timeout 10 --shard-index 1 --shard-count 2 > "${TEMP_DIR}/shard-1.log"
grep -Fq '| Shard | `2/2` |' "${GITHUB_STEP_SUMMARY}"
grep -Fq '| Selected selections | `4` |' "${GITHUB_STEP_SUMMARY}"
grep -Fq '| Selected groups | `1` |' "${GITHUB_STEP_SUMMARY}"

reset_case shard-list-all
run_harness --group-size 4 --timeout 10 --list-only \
  | grep -v '^Discovered ' \
  | sort > "${TEMP_DIR}/shards-expected.log"
for shard_count in 2 3; do
  for ((shard_index = 0; shard_index < shard_count; shard_index++)); do
    reset_case "shard-list-${shard_count}-${shard_index}"
    CODEXBAR_TEST_SHARD_INDEX="$shard_index" CODEXBAR_TEST_SHARD_COUNT="$shard_count" \
      "${ROOT_DIR}/Scripts/test.sh" --group-size 4 --timeout 10 --list-only \
        --swift-command /bin/bash \
        --swift-command-arg=-c \
        --swift-command-arg="${FAKE_SWIFT_SCRIPT}" \
        --swift-command-arg=fake-swift \
        > "${TEMP_DIR}/shard-list-${shard_count}-${shard_index}.log"
    for workers in 2 3; do
      run_harness --group-size 4 --timeout 10 --list-only --direct-workers "$workers" \
        --shard-index "$shard_index" --shard-count "$shard_count" \
        > "${TEMP_DIR}/direct-list.log"
      diff -u "${TEMP_DIR}/shard-list-${shard_count}-${shard_index}.log" "${TEMP_DIR}/direct-list.log"
    done
  done
  cat "${TEMP_DIR}"/shard-list-"${shard_count}"-?.log \
    | grep -v '^Discovered ' \
    | sort > "${TEMP_DIR}/shards-combined.log"
  diff -u "${TEMP_DIR}/shards-expected.log" "${TEMP_DIR}/shards-combined.log"
done

reset_case group-timeout
export FAKE_SWIFT_MODE=group_timeout
run_harness --group-size 4 --limit-groups 1 --timeout 1 > "${TEMP_DIR}/group-timeout.log"
grep -Fq "timed out; retrying selections one at a time" "${TEMP_DIR}/group-timeout.log"
grep -Fq '| Timed out groups | `1` |' "${GITHUB_STEP_SUMMARY}"
grep -Fq '| Recovered groups | `1` |' "${GITHUB_STEP_SUMMARY}"
grep -Fq '| Isolated selection retries | `4` |' "${GITHUB_STEP_SUMMARY}"

reset_case singleton-timeout
export FAKE_SWIFT_MODE=singleton_timeout
set +e
run_harness --group-size 1 --limit-groups 1 --timeout 1 > "${TEMP_DIR}/singleton-timeout.log" 2>&1
singleton_timeout_status=$?
set -e
[[ "${singleton_timeout_status}" -eq 124 ]]
grep -Fq '| Timed out groups | `1` |' "${GITHUB_STEP_SUMMARY}"
grep -Fq '| Recovered groups | `0` |' "${GITHUB_STEP_SUMMARY}"
grep -Fq '| Isolated selection retries | `0` |' "${GITHUB_STEP_SUMMARY}"

reset_case retry-timeout
export FAKE_SWIFT_MODE=group_fail_then_timeout
run_harness --group-size 4 --limit-groups 1 --timeout 1 > "${TEMP_DIR}/retry-timeout.log"
grep -Fq '| Full-group retries | `1` |' "${GITHUB_STEP_SUMMARY}"
grep -Fq '| Timed out groups | `1` |' "${GITHUB_STEP_SUMMARY}"
grep -Fq '| Recovered groups | `1` |' "${GITHUB_STEP_SUMMARY}"
grep -Fq '| Isolated selection retries | `4` |' "${GITHUB_STEP_SUMMARY}"

reset_case group-home
export FAKE_SWIFT_MODE=record_home
export FAKE_SWIFT_HOMES="${TEMP_DIR}/group-homes.txt"
run_harness --group-size 4 --limit-groups 2 --timeout 10 > "${TEMP_DIR}/group-home.log"
# Each serial group runs in its own removed home, never the caller's.
[[ "$(sort -u "${FAKE_SWIFT_HOMES}" | wc -l)" -eq 2 ]] || exit 1
while IFS='|' read -r group_home fixed_home; do
  [[ "${group_home}" == "${fixed_home}" && "${group_home}" != "${HOME}" && ! -e "${group_home}" ]] || exit 1
done < "${FAKE_SWIFT_HOMES}"
unset FAKE_SWIFT_HOMES

reset_case repeated-failure
export FAKE_SWIFT_MODE=group_always_fail
set +e
run_harness --group-size 4 --limit-groups 1 --timeout 10 > "${TEMP_DIR}/failure.log" 2>&1
failure_status=$?
set -e
[[ "${failure_status}" -eq 1 ]]
grep -Fq '| Full-group retries | `1` |' "${GITHUB_STEP_SUMMARY}"
grep -Fq '| Recovered groups | `0` |' "${GITHUB_STEP_SUMMARY}"

for list_delay in 0.25 1.1; do
  reset_case list-failure
  export FAKE_SWIFT_MODE=list_fail
  export FAKE_SWIFT_LIST_DELAY="$list_delay"
  set +e
  run_harness --group-size 1 --timeout 10 > "${TEMP_DIR}/list-failure.log" 2>&1
  list_failure_status=$?
  set -e
  [[ "${list_failure_status}" -ne 0 ]]
  grep -Fq "test-list stdout marker" "${TEMP_DIR}/list-failure.log"
  grep -Fq "test-list stderr marker" "${TEMP_DIR}/list-failure.log"
  [[ "$(wc -l < "${FAKE_SWIFT_LOG}")" -eq 1 ]]
  # Scheduling can push discovery past one second; only a positive duration is required.
  awk '/- Discovery seconds:/ { positive = ($4 + 0) > 0 } END { exit !positive }' \
    "${TEMP_DIR}/list-failure.log"
  grep -Fq '| Discovered selections | `0` |' "${GITHUB_STEP_SUMMARY}"
done
unset FAKE_SWIFT_LIST_DELAY

reset_case sparkle-recovery
export FAKE_SWIFT_MODE=list_sparkle_fail_once
export FAKE_SWIFT_BIN_PATH="${TEMP_DIR}/sparkle-bin"
mkdir -p \
  "${FAKE_SWIFT_BIN_PATH}/Sparkle.framework/Versions/B" \
  "${FAKE_SWIFT_BIN_PATH}/Wrong.framework" \
  "${FAKE_SWIFT_BIN_PATH}/PackageFrameworks"
touch "${FAKE_SWIFT_BIN_PATH}/Sparkle.framework/Versions/B/Sparkle"
ln -s ../Wrong.framework "${FAKE_SWIFT_BIN_PATH}/PackageFrameworks/Sparkle.framework"
export FAKE_SWIFT_DISCOVERY_HOMES="${TEMP_DIR}/discovery-homes.txt"
run_harness --group-size 1 --limit-groups 1 --timeout 10 > "${TEMP_DIR}/sparkle-recovery.log"
[[ "$(readlink "${FAKE_SWIFT_BIN_PATH}/PackageFrameworks/Sparkle.framework")" == "../Sparkle.framework" ]]
[[ "$(grep -c '^test list$' "${FAKE_SWIFT_LOG}")" -eq 2 ]]
[[ "$(grep -c '^build --show-bin-path$' "${FAKE_SWIFT_LOG}")" -eq 1 ]]
grep -Fq "Recovered SwiftPM Sparkle test runtime; retrying discovery once." \
  "${TEMP_DIR}/sparkle-recovery.log"
# Discovery, the Sparkle repair query and the retried discovery share one removed private home.
[[ "$(cut -d'|' -f1 "${FAKE_SWIFT_DISCOVERY_HOMES}" | tr '\n' ',')" == "test list,build --show-bin-path,test list," ]] || exit 1
[[ "$(cut -d'|' -f2 "${FAKE_SWIFT_DISCOVERY_HOMES}" | sort -u | wc -l)" -eq 1 ]] || exit 1
while IFS='|' read -r command discovery_home fixed_home home_state; do
  [[ "${discovery_home}" == "${fixed_home}" && "${discovery_home}" != "${HOME}" ]] || exit 1
  [[ "${home_state}" == "present" && ! -e "${discovery_home}" ]] || exit 1
done < "${FAKE_SWIFT_DISCOVERY_HOMES}"
unset FAKE_SWIFT_BIN_PATH FAKE_SWIFT_DISCOVERY_HOMES

python3 "${ROOT_DIR}/Scripts/test_fast_runner.py"
python3 "${ROOT_DIR}/Scripts/test_swift_test_process_cleanup.py"

echo "Swift test sharding tests passed."
