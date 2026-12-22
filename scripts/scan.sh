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
# (key, network, bad file) exits 2 too, so the CLI's last error line must also carry
# "HTTP 429" as its own element ("vulnfox: <target>: HTTP 429: rate_limited: <why>").
# Old CLIs (0.3.0, 0.4.0) end with "rate limited, retry in N s"; newer ones say which quota
# ran out and when it resets. Either way the line is shown as the CLI wrote it.
quota=false
cli_line=""
if [[ "$code" == 2 ]]; then
  cli_line="$(grep '^vulnfox: ' "$err" | tail -n 1 | LC_ALL=C tr -d '\000-\037\177' | cut -c 1-500)"
  if grep -Eq '(^|: )HTTP 429(: |$)' <<<"$cli_line"; then
    quota=true
  fi
fi
echo "quota-reached=$quota" >>"$GITHUB_OUTPUT"

have_result=false
[[ -s "$json" ]] && jq -e . "$json" >/dev/null 2>&1 && have_result=true

# One target gives an object; several, a list of {file, result}.
if [[ "$have_result" == true ]]; then
  # The findings in the log too (only structured fields: no third-party text).
  jq -r '(if type == "array" then .[] else {file: "", result: .} end)
    | .file as $f | .result.findings[]?
    | [(.sev // "?"), (if .kev then "KEV" else "-" end), .id, "\(.ecosystem)/\(.name)@\(.version)",
       ("fixed: " + (.fixed // "-")), $f]
    | map(tostring | explode | map(if . < 32 or . == 127 then 32 else . end) | implode)
    | join("  ")' "$json"
  for k in total critical high kev malicious; do
    n="$(jq --arg k "$k" '[if type == "array" then .[].result else . end | .counts[$k] // 0] | add // 0' "$json")"
    echo "$k=$n" >>"$GITHUB_OUTPUT"
  done
fi

# Never report success without a result: exit 0 or 1 must come with valid JSON.
if [[ "$code" == 0 || "$code" == 1 ]] && [[ "$have_result" != true ]]; then
  echo "::error::vulnfox scan exited $code without a valid JSON result"
  exit 2
fi

case "$code" in
  0) ;;
  1) echo "::error::VulnFox found vulnerabilities at or above '$VF_FAIL_ON' (see the job summary)" ;;
  *)
    if [[ "$quota" == true ]]; then
      # Workflow command data: % first, then line breaks (already removed above).
      echo "::error title=VulnFox quota reached::${cli_line//\%/%25}"
    else
      echo "::error::vulnfox scan failed (exit $code)"
    fi
    ;;
esac
exit "$code"
