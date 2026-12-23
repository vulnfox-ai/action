#!/usr/bin/env bash
# Runs `vulnfox scan` with the action inputs (all passed as environment variables, never
# interpolated into the script) and publishes the counts as outputs.
set -uo pipefail

args=(scan --fail-on "$VF_FAIL_ON" --lang "$VF_LANG" --json)
[[ -n "${VF_API:-}" ]] && export VULNFOX_API="$VF_API"

read -r -a files <<<"$(tr '\n' ' ' <<<"${VF_FILES:-}")"
read -r -a images <<<"$(tr '\n' ' ' <<<"${VF_IMAGES:-}")"
if [[ ${#files[@]} -eq 0 && ${#images[@]} -eq 0 ]]; then
  echo "::error::give at least one of 'files' or 'image'"
  exit 2
fi
# ${a[@]+"${a[@]}"}: empty arrays are fine with set -u, also in bash 3.2 (macOS).
for i in ${images[@]+"${images[@]}"}; do args+=(--image "$i"); done
[[ -n "${VF_PLATFORM:-}" ]] && args+=(--platform "$VF_PLATFORM")
[[ "${VF_IGNORE_UNFIXED:-false}" == "true" ]] && args+=(--ignore-unfixed)

out_dir="${RUNNER_TEMP:-/tmp}/vulnfox"
mkdir -p "$out_dir"
json="$out_dir/result.json"
if [[ "${VF_SARIF:-false}" == "true" ]]; then
  args+=(--sarif-out "$out_dir/vulnfox.sarif")
  echo "sarif-file=$out_dir/vulnfox.sarif" >>"$GITHUB_OUTPUT"
fi
if [[ "${VF_SUMMARY:-true}" == "true" && -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
  args+=(--summary-out "$GITHUB_STEP_SUMMARY")
fi
args+=(-- ${files[@]+"${files[@]}"})

# The CLI's stderr goes on to the log as it comes (its own wording, untouched) and is kept to
# tell a spent quota from other errors. PIPESTATUS also works in bash 3.2.
err="$out_dir/stderr.log"
"$VF_BIN" "${args[@]}" 2>&1 >"$json" | tee "$err" >&2
code=${PIPESTATUS[0]}
echo "json-file=$json" >>"$GITHUB_OUTPUT"

# A spent quota is an HTTP 429 from the API. Exit 2 alone does not say it: every other error
# (key, network, bad file) exits 2 too. The CLI's last error line is
# "vulnfox: <target>: HTTP 429: rate_limited: <why>", so the API status must come right after
# the target's name: a target named "HTTP 429" that fails another way is not a quota. When the
# target is not one we gave (a file found in a directory), the line must carry the backend's
# "HTTP 429: rate_limited" with no other HTTP status after it.
# Old CLIs (0.3.0, 0.4.0) end with "rate limited, retry in N s"; newer ones say which quota
# ran out and when it resets. Either way the line is shown as the CLI wrote it.
# quota-scope tells the account's daily scan quota (429 scope=scan, CLI 0.5.0+: its reason
# starts with the CLI's own wording, in en or es) from a request limit (per minute or per day,
# or an old CLI that does not say).
quota=false
scope=""
reason=""
cli_line=""
if [[ "$code" == 2 ]]; then
  cli_line="$(grep '^vulnfox: ' "$err" | tail -n 1 | LC_ALL=C tr -d '\000-\037\177' | cut -c 1-500)"
  rest="${cli_line#vulnfox: }"
  known=false
  best=0
  for t in ${files[@]+"${files[@]}"} ${images[@]+"${images[@]}"}; do
    p="vulnfox: $t: " # the longest target name that starts the line wins
    if [[ "$cli_line" == "$p"* && ${#p} -gt $best ]]; then
      best=${#p}
      rest="${cli_line#"$p"}"
      known=true
    fi
  done
  if [[ "$known" == true ]]; then
    if [[ "$rest" =~ ^HTTP\ 429(:\ |$) ]]; then
      quota=true
      reason="${rest#HTTP 429}"
      reason="${reason#: rate_limited}"
    fi
  elif [[ "$rest" =~ (^|:\ )HTTP\ 429:\ rate_limited(:\ |$) ]]; then
    after="${rest##*HTTP 429: rate_limited}"
    if [[ ! "$after" =~ HTTP\ [0-9]{3} ]]; then
      quota=true
      reason="$after"
    fi
  fi
fi
if [[ "$quota" == true ]]; then
  scope=request
  case "${reason#: }" in
    "daily scan quota of the account reached"* | "se agotó el cupo diario de escaneos de la cuenta"*) scope=scan ;;
  esac
fi
echo "quota-reached=$quota" >>"$GITHUB_OUTPUT"
echo "quota-scope=$scope" >>"$GITHUB_OUTPUT"

# Only a result with the real shape counts (scripts/result.jq): one JSON document, one result
# per target or a directory scan, valid counts, at least one target scanned. Counts are
# published only on exit 0 or 1; after an error (even with a partial result) they are not.
walk=false
for f in ${files[@]+"${files[@]}"}; do [[ -d "$f" ]] && walk=true; done
targets="$(printf '%s\n' ${files[@]+"${files[@]}"} ${images[@]+"${images[@]}"} | jq -R . | jq -cs .)"
check="$(jq -cs --argjson targets "$targets" --argjson walk "$walk" -f "$(dirname "$0")/result.jq" "$json" 2>/dev/null)" ||
  check='{"ok":false,"why":"not valid JSON"}'
[[ -n "$check" ]] || check='{"ok":false,"why":"no result"}'

complete=false
if [[ "$code" == 0 || "$code" == 1 ]]; then
  if [[ "$(jq -r .ok <<<"$check")" != true ]]; then
    echo "::error::vulnfox scan exited $code without a valid result ($(jq -r .why <<<"$check"))"
    echo "complete=false" >>"$GITHUB_OUTPUT"
    exit 2
  fi
  jq -r '.lines[]' <<<"$check"
  for k in total critical high kev malicious; do
    echo "$k=$(jq -r --arg k "$k" '.counts[$k]' <<<"$check")" >>"$GITHUB_OUTPUT"
  done
  complete="$(jq -r .complete <<<"$check")"
  if [[ "$complete" != true ]]; then
    echo "::warning::VulnFox did not check every dependency file in full: the counts are not complete (see the job summary)"
  fi
fi
echo "complete=$complete" >>"$GITHUB_OUTPUT"

case "$code" in
  0) ;;
  1) echo "::error::VulnFox found vulnerabilities at or above '$VF_FAIL_ON' (see the job summary)" ;;
  *)
    if [[ "$scope" == scan ]]; then
      # Workflow command data: % first, then line breaks (already removed above).
      echo "::error title=VulnFox daily scan quota reached::The account's daily scan quota is spent. It is shared by every key of the account (CLI, Action, MCP and web) and resets at 00:00 UTC. The action does not retry: run the job again after the reset. ${cli_line//\%/%25}"
    elif [[ "$quota" == true ]]; then
      echo "::error title=VulnFox quota reached::${cli_line//\%/%25}"
    else
      echo "::error::vulnfox scan failed (exit $code)"
    fi
    ;;
esac
exit "$code"
