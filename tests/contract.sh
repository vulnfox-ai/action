#!/usr/bin/env bash
# Contract tests for scripts/scan.sh against a simulated CLI (tests/fake-vulnfox): exit codes,
# outputs, annotations, result checks and the CLI's own message. No network, no API key,
# synthetic data only. Run: bash tests/contract.sh
set -uo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
scan="$here/../scripts/scan.sh"
fails=0
runs=0

# run MODE [VAR=value...]: runs scan.sh in a clean temp dir; sets $code, $out, $err, $outputs,
# $summary. "@repo" in a value becomes a real directory (a folder target).
run() {
  local mode="$1" a extra=()
  shift
  t="$(mktemp -d "${TMPDIR:-/tmp}/vf-contract.XXXXXX")"
  # An executable copy, so the test does not depend on the file mode in git.
  mkdir "$t/bin" "$t/repo"
  cp "$here/fake-vulnfox" "$t/bin/vulnfox"
  chmod +x "$t/bin/vulnfox"
  : >"$t/output"
  : >"$t/summary"
  for a in "$@"; do extra+=("${a//@repo/$t/repo}"); done
  env -i PATH="$PATH" HOME="${HOME:-/tmp}" \
    FAKE_MODE="$mode" VF_BIN="$t/bin/vulnfox" RUNNER_TEMP="$t" \
    GITHUB_OUTPUT="$t/output" GITHUB_STEP_SUMMARY="$t/summary" \
    VF_FILES="package-lock.json" VF_FAIL_ON=high VF_LANG=en ${extra[@]+"${extra[@]}"} \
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
line() { grep -qxF -- "$2" <<<"$1"; } # a whole line, e.g. an empty output "quota-scope="

# No counts at all, not complete (an error or no valid result).
no_counts() {
  local m="$1"
  check "$m: no counts" hasnt "$outputs" "total="
  check "$m: complete=false" has "$outputs" "complete=false"
}
# A stop that is not a quota.
generic() {
  local m="$1" c="${2:-2}"
  check "$m: exit $c" is "$code" "$c"
  check "$m: quota-reached=false" has "$outputs" "quota-reached=false"
  check "$m: quota-scope empty" line "$outputs" "quota-scope="
  check "$m: generic annotation" has "$out" "::error::vulnfox scan failed (exit $c)"
  check "$m: no quota annotation" hasnt "$out" "quota reached"
  no_counts "$m"
}
# A valid run did not pass: exit 0 or 1 without a real result.
invalid() {
  local m="$1" why="$2"
  check "$m: fails" is "$code" 2
  check "$m: says why" has "$out" "without a valid result ($why"
  check "$m: not a quota" has "$outputs" "quota-reached=false"
  no_counts "$m"
}

# --- success (0), clean real results -----------------------------------------------------
run ok
check "ok: exit 0" is "$code" 0
check "ok: total=0" has "$outputs" "total=0"
check "ok: critical=0" has "$outputs" "critical=0"
check "ok: complete=true" has "$outputs" "complete=true"
check "ok: quota-reached=false" has "$outputs" "quota-reached=false"
check "ok: quota-scope empty" line "$outputs" "quota-scope="
check "ok: no annotation" hasnt "$out" "::"

run multi-ok VF_FILES="package-lock.json go.mod" VF_IMAGES="nginx:1.27"
check "3 clean targets: exit 0" is "$code" 0
check "3 clean targets: total=0" has "$outputs" "total=0"
check "3 clean targets: complete=true" has "$outputs" "complete=true"

# --- findings (1) -------------------------------------------------------------------------
run findings
check "findings: exit 1" is "$code" 1
check "findings: counts" has "$outputs" "critical=1"
check "findings: total" has "$outputs" "total=1"
check "findings: finding in the log" has "$out" "GHSA-test-0001"
check "findings: findings annotation" has "$out" "::error::VulnFox found vulnerabilities at or above 'high'"
check "findings: complete=true" has "$outputs" "complete=true"
check "findings: not a quota" has "$outputs" "quota-reached=false"

run multi-findings VF_FILES="package-lock.json go.mod" VF_IMAGES="nginx:1.27"
check "3 targets with findings: exit 1" is "$code" 1
check "3 targets: total summed" has "$outputs" "total=2"
check "3 targets: kev summed" has "$outputs" "kev=1"
check "3 targets: high summed" has "$outputs" "high=1"
check "3 targets: findings with their file" has "$out" "fixed: 1.0.1  go.mod"

# A real-looking mix (kev, malicious, unfixed, a finding with no severity), counted like the CLI.
run real-mix VF_FILES="package-lock.json go.mod" VF_IMAGES="nginx:1.27"
check "real mix: exit 1" is "$code" 1
check "real mix: total" has "$outputs" "total=6"
check "real mix: critical" has "$outputs" "critical=2"
check "real mix: high (target + image)" has "$outputs" "high=2"
check "real mix: kev (target + image)" has "$outputs" "kev=2"
check "real mix: malicious" has "$outputs" "malicious=1"
check "real mix: complete=true" has "$outputs" "complete=true"
check "real mix: finding with no severity shown" has "$out" "GHSA-test-0014"

run real-mix
check "real mix, one target: exit 1" is "$code" 1
check "real mix, one target: critical=2" has "$outputs" "critical=2"
check "real mix, one target: total=5" has "$outputs" "total=5"

# --- quota (2 + HTTP 429) -----------------------------------------------------------------
msg_scan="vulnfox: package-lock.json: HTTP 429: rate_limited: daily scan quota of the account reached: 50 per day, shared by all its keys (CLI, Action, MCP and web). It resets at 2026-12-23 00:00 UTC (in 3 h 05 min). Not retried automatically: run it again then."
own_scan="::error title=VulnFox daily scan quota reached::The account's daily scan quota is spent. It is shared by every key of the account (CLI, Action, MCP and web) and resets at 00:00 UTC. The action does not retry: run the job again after the reset."
run quota-scan
check "quota-scan: exit 2" is "$code" 2
check "quota-scan: quota-reached=true" has "$outputs" "quota-reached=true"
check "quota-scan: quota-scope=scan" has "$outputs" "quota-scope=scan"
check "quota-scan: CLI message kept as is in the log" has "$err" "$msg_scan"
check "quota-scan: own message with the CLI line" has "$out" "$own_scan $msg_scan"
check "quota-scan: not the generic quota title" hasnt "$out" "title=VulnFox quota reached"
check "quota-scan: no generic failure text" hasnt "$out" "vulnfox scan failed"
check "quota-scan: CLI summary kept" has "$summary" "daily scan quota of the account reached"
no_counts "quota-scan"

run quota-minute VF_LANG=es
check "quota-minute (es): quota-reached=true" has "$outputs" "quota-reached=true"
check "quota-minute (es): Spanish CLI text kept" has "$out" "límite de pedidos alcanzado (60 por minuto). Reintenta en 45 s."
check "quota-minute (es): quota-scope=request" has "$outputs" "quota-scope=request"
check "quota-minute (es): generic quota title" has "$out" "::error title=VulnFox quota reached::"
check "quota-minute (es): no scan message" hasnt "$out" "daily scan quota reached"

run quota-minute-en
check "quota-minute (en): quota-scope=request" has "$outputs" "quota-scope=request"
check "quota-minute (en): generic quota title" has "$out" "::error title=VulnFox quota reached::vulnfox: package-lock.json: HTTP 429: rate_limited: request limit reached (60 per minute). Retry in 45 s."

run quota-scan-es VF_LANG=es
check "quota-scan (es): quota-scope=scan" has "$outputs" "quota-scope=scan"
check "quota-scan (es): own message" has "$out" "$own_scan"
check "quota-scan (es): Spanish CLI text kept" has "$out" "se agotó el cupo diario de escaneos de la cuenta: 50 por día"

run quota-scan-nolimit
check "quota-scan without limit: quota-scope=scan" has "$outputs" "quota-scope=scan"
check "quota-scan without limit: own message" has "$out" "$own_scan"

run scan-words-500 VF_FILES="daily scan quota of the account reached.lock"
generic "scan quota words in a file name, then HTTP 500"
check "scan quota words in a file name: quota-scope empty" line "$outputs" "quota-scope="

run quota-old
check "quota-old (CLI 0.3.0/0.4.0): exit 2" is "$code" 2
check "quota-old: quota-reached=true" has "$outputs" "quota-reached=true"
check "quota-old: old CLI text kept" has "$out" "::error title=VulnFox quota reached::vulnfox: package-lock.json: HTTP 429: rate_limited: rate limited, retry in 45 s"
check "quota-old: quota-scope=request" has "$outputs" "quota-scope=request"

run quota-nocode
check "429 without error code: quota-reached=true" has "$outputs" "quota-reached=true"

run quota-old VF_FILES="package-lock.json go.mod" VF_IMAGES="nginx:1.27"
check "quota with several targets: quota-reached=true" has "$outputs" "quota-reached=true"

run quota-old VF_FILES="" VF_IMAGES="registry:ghcr.io/example/app:1"
check "quota on an image (colons in the name): quota-reached=true" has "$outputs" "quota-reached=true"

run "quota-100%"
check "quota %: percent escaped in the annotation" has "$out" "rate_limited: 100%25 of the quota used"
check "quota %: log keeps the raw text" has "$err" "100% of the quota used"

# --- generic errors (2, not a quota) ------------------------------------------------------
for mode in server-error bad-key network open-error file-named-429 name-429-then-500 \
  name-429-then-network quota-then-other; do
  run "$mode"
  generic "$mode"
  check "$mode: CLI error kept in the log" has "$err" "vulnfox: "
done

run crash
generic crash 3

run quota-exit1
check "429 text with exit 1: not a quota" has "$outputs" "quota-reached=false"
check "429 text with exit 1: fails (no result)" is "$code" 2

# --- exit 2 with a partial result: no counts ----------------------------------------------
run error-partial
generic "exit 2 + partial JSON"
check "exit 2 + partial JSON: findings not shown as a result" hasnt "$out" "GHSA-test-0001"

run quota-partial
check "quota + partial JSON: quota-reached=true" has "$outputs" "quota-reached=true"
no_counts "quota + partial JSON"

# --- no false success: exit 0/1 without a real result -------------------------------------
run ok-no-json; invalid "exit 0, no output" "expected one JSON document, got 0"
run ok-bad-json; invalid "exit 0, not JSON" "not valid JSON"
run ok-empty-object; invalid "exit 0, {}" "not a scan result"
run ok-empty-list; invalid "exit 0, []" "not a scan result"
run ok-error-doc; invalid 'exit 0, {"error":"internal"}' "not a scan result"
run ok-null; invalid "exit 0, null" "not a scan result"
run ok-two-docs; invalid "exit 0, two documents" "expected one JSON document, got 2"
run ok-negative; invalid "exit 0, negative count" "not a scan result"
run ok-float; invalid "exit 0, fractional count" "not a scan result"
run ok-string-count; invalid "exit 0, count as text" "not a scan result"
run ok-no-counts; invalid "exit 0, no counts" "not a scan result"
run ok-mismatch; invalid "exit 0, total differs from findings" "not a scan result"
run ok-no-findings; invalid "exit 0, findings key missing" "not a scan result"
run ok-no-distros; invalid "exit 0, distros key missing" "not a scan result"
run ok-no-components; invalid "exit 0, n_components missing" "not a scan result"
run ok-zero-key; invalid "exit 0, a zero key the CLI never writes" "not a scan result"
run findings-sev-uncounted; invalid "exit 1, critical finding not counted" "not a scan result"
check "critical finding not counted: no critical=0" hasnt "$outputs" "critical=0"
run findings-kev-uncounted; invalid "exit 1, KEV finding not counted" "not a scan result"
run findings-wrong-sev; invalid "exit 1, finding counted under another severity" "not a scan result"
run findings-no-json; invalid "exit 1, no output" "expected one JSON document, got 0"
run findings-error-doc; invalid "exit 1, error document" "not a scan result"

# --- incomplete batch (several targets) ---------------------------------------------------
two=(VF_FILES="package-lock.json go.mod")
run batch-short "${two[@]}"; invalid "batch: 1 result for 2 targets" "incomplete batch: 1 results for 2 targets"
run batch-object "${two[@]}"; invalid "batch: one object for 2 targets" "expected one result per target (2)"
run ok-empty-list "${two[@]}"; invalid "batch: [] for 2 targets" "incomplete batch: 0 results for 2 targets"
run batch-renamed "${two[@]}"; invalid "batch: results for other targets" "results do not match the targets"
run batch-bad-counts "${two[@]}"; invalid "batch: a target's critical finding not counted" "a target has no valid result"
run batch-bad-entry "${two[@]}"; invalid "batch: one entry without a result" "a target has no valid result"

# --- directory scans (newer CLIs) ---------------------------------------------------------
run disc-complete VF_FILES=@repo
check "folder, complete: exit 0" is "$code" 0
check "folder, complete: total=0" has "$outputs" "total=0"
check "folder, complete: complete=true" has "$outputs" "complete=true"
check "folder, complete: no warning" hasnt "$out" "::warning"

run disc-findings VF_FILES=@repo
check "folder, findings: exit 1" is "$code" 1
check "folder, findings: counts" has "$outputs" "critical=1"
check "folder, findings: finding with its file" has "$out" "repo/go.mod"

for mode in disc-skipped disc-truncated; do
  run "$mode" VF_FILES=@repo
  check "$mode: exit 0 (the CLI's call)" is "$code" 0
  check "$mode: counts kept" has "$outputs" "total=0"
  check "$mode: complete=false" has "$outputs" "complete=false"
  check "$mode: warning says not complete" has "$out" "::warning::VulnFox did not check every dependency file in full"
done

run disc-partial VF_FILES=@repo
check "folder, partial file: exit 0" is "$code" 0
check "folder, partial file: complete=false" has "$outputs" "complete=false"
check "folder, partial file: warning" has "$out" "::warning::VulnFox did not check every dependency file in full"

run disc-real VF_FILES=@repo
check "folder, real mix: exit 1" is "$code" 1
check "folder, real mix: total" has "$outputs" "total=6"
check "folder, real mix: critical aggregated" has "$outputs" "critical=3"
check "folder, real mix: kev" has "$outputs" "kev=1"
check "folder, real mix: malicious" has "$outputs" "malicious=1"
check "folder, real mix: complete=true (only no_deps skipped)" has "$outputs" "complete=true"

run disc-partial-complete VF_FILES=@repo; invalid "folder, complete with a partial file" "marked complete with a partial file"
run disc-skipped-complete VF_FILES=@repo; invalid "folder, complete with an unsupported file" "marked complete with files not scanned"
run disc-no-partial-flag VF_FILES=@repo; invalid "folder, file without partial flag" "a scanned file has no valid result"
run disc-agg-uncounted VF_FILES=@repo; invalid "folder, critical not in the aggregate" "counts do not match the findings"
run disc-file-uncounted VF_FILES=@repo; invalid "folder, critical not in a file's counts" "a scanned file has no valid result"

run disc-errors VF_FILES=@repo
generic "folder with a failed file (exit 2 + full JSON)"

run disc-nothing VF_FILES=@repo; invalid "folder, nothing scanned" "nothing was scanned"
run disc-lying VF_FILES=@repo; invalid "folder, complete with errors" "marked complete with errors"
run disc-bad-counts VF_FILES=@repo; invalid "folder, counts differ" "counts do not match the findings"
run ok VF_FILES=@repo; invalid "folder, single result shape" "not a directory scan result"
run disc-complete; invalid "directory shape for a file" "not a scan result"

run disc-quota VF_FILES=@repo
check "folder, found file hit the quota: quota-reached=true" has "$outputs" "quota-reached=true"
check "folder, found file hit the scan quota: quota-scope=scan" has "$outputs" "quota-scope=scan"
for mode in disc-429-name-network disc-429-name-500; do
  run "$mode" VF_FILES=@repo
  generic "$mode"
done

# --- inputs -------------------------------------------------------------------------------
run ok VF_FILES=""
check "no files or image: exit 2" is "$code" 2
check "no files or image: says so" has "$out" "give at least one of 'files' or 'image'"

echo
echo "$((runs - fails))/$runs passed"
[[ "$fails" -eq 0 ]]
