#!/usr/bin/env bash
# Contract tests for scripts/scan.sh against a simulated CLI (tests/fake-vulnfox): exit codes,
# outputs, annotations and the CLI's own message. No network, no API key. Run: tests/contract.sh
set -uo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
scan="$here/../scripts/scan.sh"
fails=0
runs=0

# run MODE [extra env...]: runs scan.sh in a clean temp dir; sets $code, $out, $err, $outputs, $summary.
run() {
  local mode="$1"
  shift
  t="$(mktemp -d "${TMPDIR:-/tmp}/vf-contract.XXXXXX")"
  # An executable copy, so the test does not depend on the file mode in git.
  mkdir "$t/bin"
  cp "$here/fake-vulnfox" "$t/bin/vulnfox"
  chmod +x "$t/bin/vulnfox"
  : >"$t/output"
  : >"$t/summary"
  env -i PATH="$PATH" HOME="${HOME:-/tmp}" \
    FAKE_MODE="$mode" VF_BIN="$t/bin/vulnfox" RUNNER_TEMP="$t" \
    GITHUB_OUTPUT="$t/output" GITHUB_STEP_SUMMARY="$t/summary" \
    VF_FILES="package-lock.json" VF_FAIL_ON=high VF_LANG=en "$@" \
    bash "$scan" >"$t/stdout" 2>"$t/stderr"
  code=$?
  out="$(cat "$t/stdout")"
  err="$(cat "$t/stderr")"
  outputs="$(cat "$t/output")"
  summary="$(cat "$t/summary")"
  rm -rf "$t"
}

check() { # name condition...
  local name="$1"
  shift
  runs=$((runs + 1))
  if "$@"; then
    echo "ok   $name"
  else
    echo "FAIL $name"
    echo "     exit=$code"
    sed 's/^/     stdout| /' <<<"$out"
    sed 's/^/     stderr| /' <<<"$err"
    sed 's/^/     output| /' <<<"$outputs"
    fails=$((fails + 1))
  fi
}

has() { grep -qF -- "$2" <<<"$1"; }
hasnt() { ! grep -qF -- "$2" <<<"$1"; }
is() { [[ "$1" == "$2" ]]; }

# --- success (0) --------------------------------------------------------------------------
run ok
check "ok: exit 0" is "$code" 0
check "ok: total=0 output" has "$outputs" "total=0"
check "ok: quota-reached=false" has "$outputs" "quota-reached=false"
check "ok: no error annotation" hasnt "$out" "::error"

# --- findings (1) -------------------------------------------------------------------------
run findings
check "findings: exit 1" is "$code" 1
check "findings: counts" has "$outputs" "critical=1"
check "findings: finding in the log" has "$out" "GHSA-test-0001"
check "findings: findings annotation" has "$out" "::error::VulnFox found vulnerabilities at or above 'high'"
check "findings: not a quota" has "$outputs" "quota-reached=false"
check "findings: no quota annotation" hasnt "$out" "quota reached"

# --- quota (2 + HTTP 429) -----------------------------------------------------------------
msg_scan="vulnfox: package-lock.json: HTTP 429: rate_limited: daily scan quota of the account reached: 50 per day, shared by all its keys (CLI, Action, MCP and web). Resets at 2026-12-23 00:00 UTC (in 3 h 05 min)."
run quota-scan
check "quota-scan: exit 2" is "$code" 2
check "quota-scan: quota-reached=true" has "$outputs" "quota-reached=true"
check "quota-scan: CLI message kept as is in the log" has "$err" "$msg_scan"
check "quota-scan: CLI message in the annotation" has "$out" "::error title=VulnFox quota reached::$msg_scan"
check "quota-scan: no generic failure text" hasnt "$out" "vulnfox scan failed"
check "quota-scan: no counts (no false zero)" hasnt "$outputs" "total="
check "quota-scan: CLI summary kept" has "$summary" "daily scan quota of the account reached"

run quota-minute VF_LANG=es
check "quota-minute (es): exit 2" is "$code" 2
check "quota-minute (es): quota-reached=true" has "$outputs" "quota-reached=true"
check "quota-minute (es): Spanish CLI text kept" has "$out" "límite de pedidos alcanzado (60 por minuto). Reintenta en 45 s."

run quota-old
check "quota-old (CLI 0.3.0/0.4.0): exit 2" is "$code" 2
check "quota-old: quota-reached=true" has "$outputs" "quota-reached=true"
check "quota-old: old CLI text kept" has "$out" "::error title=VulnFox quota reached::vulnfox: package-lock.json: HTTP 429: rate_limited: rate limited, retry in 45 s"

run "quota-100%"
check "quota %: percent escaped in the annotation" has "$out" "rate_limited: 100%25 of the quota used"
check "quota %: log keeps the raw text" has "$err" "100% of the quota used"

# --- generic errors (2, not a quota) ------------------------------------------------------
for mode in server-error bad-key network file-named-429 quota-then-other; do
  run "$mode"
  check "$mode: exit 2" is "$code" 2
  check "$mode: quota-reached=false" has "$outputs" "quota-reached=false"
  check "$mode: generic annotation" has "$out" "::error::vulnfox scan failed (exit 2)"
  check "$mode: no quota annotation" hasnt "$out" "quota reached"
  check "$mode: CLI error kept in the log" has "$err" "vulnfox: "
done

run crash
check "crash: exit code passed through" is "$code" 3
check "crash: generic annotation" has "$out" "::error::vulnfox scan failed (exit 3)"
check "crash: not a quota" has "$outputs" "quota-reached=false"

run quota-exit1
check "429 text with exit 1: not a quota" has "$outputs" "quota-reached=false"
check "429 text with exit 1: fails (no result)" is "$code" 2

# --- no false success ---------------------------------------------------------------------
for mode in ok-no-json ok-bad-json findings-no-json; do
  run "$mode"
  check "$mode: fails" is "$code" 2
  check "$mode: says why" has "$out" "without a valid JSON result"
  check "$mode: no counts" hasnt "$outputs" "total="
done

# --- inputs -------------------------------------------------------------------------------
run ok VF_FILES=""
check "no files or image: exit 2" is "$code" 2
check "no files or image: says so" has "$out" "give at least one of 'files' or 'image'"

echo
echo "$((runs - fails))/$runs passed"
[[ "$fails" -eq 0 ]]
