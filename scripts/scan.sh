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

"$VF_BIN" "${args[@]}" >"$json"
code=$?
echo "json-file=$json" >>"$GITHUB_OUTPUT"

# One target gives an object; several, a list of {file, result}.
if [[ -s "$json" ]] && jq -e . "$json" >/dev/null 2>&1; then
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

case "$code" in
  0) ;;
  1) echo "::error::VulnFox found vulnerabilities at or above '$VF_FAIL_ON' (see the job summary)" ;;
  *) echo "::error::vulnfox scan failed (exit $code)" ;;
esac
exit "$code"
