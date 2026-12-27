#!/usr/bin/env bash
# Offline tests of scripts/release_guard.sh with a fake gh (no network, no token, synthetic
# data). Run: bash tests/release_guard_test.sh   (CI runs it in the contract job)
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
guard="$root/scripts/release_guard.sh"
work="$(mktemp -d "${TMPDIR:-/tmp}/vf-guard.XXXXXX")"
trap 'rm -rf "$work"' EXIT

SHA_OK=1111111111111111111111111111111111111111
SHA_OLD=2222222222222222222222222222222222222222
PR_HEAD=3333333333333333333333333333333333333333
PARENT=4444444444444444444444444444444444444444
CHECKS=$'contract (ubuntu-latest)\ncontract (macos-latest)'

cat >"$work/gh" <<'FAKE_GH'
#!/usr/bin/env bash
# Fake gh: answers `gh api <endpoint>` from the JSON files in $FAKE.
[[ "$1" == api ]] || { echo "fake gh: only api" >&2; exit 2; }
case "$2" in
  repos/vulnfox-ai/cli/releases/tags/*) f=cli_release.json ;;
  */commits/main) f=head.json ;;
  */pulls) f=pulls.json ;;
  */check-runs*) f=checks.json ;;
  */compare/*) f=compare.json; echo "$2" >>"$FAKE/calls" ;;
  */actions/runs\?*) f=runs.json; echo "$2" >>"$FAKE/calls" ;;
  */rules/branches/main) f=rules.json ;;
  */commits/3333333333333333333333333333333333333333) f=headcommit.json ;;
  */commits/*) f=commit.json ;;
  */git/matching-refs/tags/v) f=tags.json ;;
  */releases/tags/*) f=release.json ;;
  *) echo "fake gh: unexpected $2" >&2; exit 2 ;;
esac
[[ -f "$FAKE/$f" ]] || { echo '{"message":"Not Found"}'; exit 1; }
cat "$FAKE/$f"
FAKE_GH
chmod +x "$work/gh"

check() { # name status conclusion [app] [suite]
  printf '{"name":"%s","status":"%s","conclusion":%s,"app":{"id":%s},"check_suite":{"id":%s}}' \
    "$1" "$2" "$3" "${4:-15368}" "${5:-77}"
}
rule() { printf '{"context":"%s","integration_id":15368}' "$1"; }

reset() {
  rm -rf "$work/fake" "$work/notes"
  mkdir -p "$work/fake" "$work/notes"
  echo "notes" >"$work/notes/v1.1.0.md"
  printf 'inputs:\n  version:\n    description: CLI\n    required: false\n    default: 0.5.0\n  api-url:\n    default: ""\n' \
    >"$work/action.yml"
  echo "{\"sha\":\"$SHA_OK\"}" >"$work/fake/head.json"
  echo "[{\"number\":4,\"merged_at\":\"2026-12-26T00:00:00Z\",\"base\":{\"ref\":\"main\"},\"merge_commit_sha\":\"$SHA_OK\",\"head\":{\"sha\":\"$PR_HEAD\"}}]" \
    >"$work/fake/pulls.json"
  echo "{\"sha\":\"$SHA_OK\",\"commit\":{\"tree\":{\"sha\":\"tree-a\"}},\"parents\":[{\"sha\":\"$PARENT\"},{\"sha\":\"$PR_HEAD\"}]}" \
    >"$work/fake/commit.json"
  echo '{"commit":{"tree":{"sha":"tree-a"}}}' >"$work/fake/headcommit.json"
  echo '{"status":"ahead","behind_by":0}' >"$work/fake/compare.json"
  # An older failed run of the same workflow on the head: only the newest counts.
  echo "{\"workflow_runs\":[{\"id\":5,\"path\":\".github/workflows/test.yml\",\"event\":\"pull_request\",\"head_sha\":\"$PR_HEAD\",\"status\":\"completed\",\"conclusion\":\"failure\",\"check_suite_id\":66},{\"id\":9,\"path\":\".github/workflows/test.yml\",\"event\":\"pull_request\",\"head_sha\":\"$PR_HEAD\",\"status\":\"completed\",\"conclusion\":\"success\",\"check_suite_id\":77}]}" \
    >"$work/fake/runs.json"
  {
    printf '[{"type":"pull_request"},{"type":"required_status_checks","parameters":{"required_status_checks":['
    rule 'contract (ubuntu-latest)'; printf ','; rule 'contract (macos-latest)'
    printf ']}}]'
  } >"$work/fake/rules.json"
  {
    printf '{"check_runs":['
    check 'contract (ubuntu-latest)' completed '"success"'; printf ','
    check 'contract (macos-latest)' completed '"success"'
    printf ']}'
  } >"$work/fake/checks.json"
  # v1 is the moving alias: it must not count as a version.
  echo '[{"ref":"refs/tags/v1"},{"ref":"refs/tags/v1.0.0"}]' >"$work/fake/tags.json"
  echo '{"draft":false,"assets":[{"name":"vulnfox_0.5.0_linux_amd64.tar.gz"},{"name":"checksums.txt"}]}' \
    >"$work/fake/cli_release.json"
}

run_guard() {
  env -i PATH="$PATH" HOME="$HOME" GH="$work/gh" FAKE="$work/fake" NOTES_DIR="$work/notes" \
    ACTION_YML="$work/action.yml" \
    VERSION="${VERSION:-1.1.0}" SHA="${SHA:-$SHA_OK}" GITHUB_REPOSITORY=vulnfox-ai/action \
    GITHUB_EVENT_NAME="${EVENT:-workflow_dispatch}" GITHUB_REF="${REF:-refs/heads/main}" \
    GITHUB_SHA="${RUN_SHA:-$SHA_OK}" GITHUB_ACTOR_ID="${ACTOR:-4028336}" OWNER_ACTOR_ID=4028336 \
    GITHUB_ACTOR=owner GITHUB_TRIGGERING_ACTOR="${TRIGGER:-owner}" \
    CI_WORKFLOW=.github/workflows/test.yml \
    REQUIRED_CHECKS="${REQ:-$CHECKS}" REQUIRED_MAJOR=1 GITHUB_OUTPUT="$work/output" \
    bash "$guard"
}

runs=0
expect_ok() { # name
  runs=$((runs + 1))
  : >"$work/output"
  if ! out="$(run_guard 2>&1)"; then echo "FAIL $1: $out"; exit 1; fi
  echo "ok   $1"
}
expect_fail() { # name message
  runs=$((runs + 1))
  if out="$(run_guard 2>&1)"; then echo "FAIL $1: passed"; exit 1; fi
  if ! grep -qF -- "$2" <<<"$out"; then echo "FAIL $1: want '$2', got: $out"; exit 1; fi
  echo "ok   $1"
}

reset; expect_ok "all good"
grep -qx 'tag=v1.1.0' "$work/output" || { echo "FAIL output"; exit 1; }
VERSION=v1.1.0 expect_fail "v prefix" "version must be X.Y.Z"
VERSION=1.1.0-rc.1 expect_fail "pre-release" "version must be X.Y.Z"
VERSION='1.1.0;id' expect_fail "injection" "version must be X.Y.Z"
VERSION=2.0.0 expect_fail "new major" "version must be 1.y.z"
VERSION=0.9.0 expect_fail "old major" "version must be 1.y.z"
SHA=abc expect_fail "short sha" "full 40-character"
EVENT=push expect_fail "push" "only workflow_dispatch"
EVENT=pull_request expect_fail "pull request" "only workflow_dispatch"
REF=refs/heads/dev expect_fail "other branch" "dispatch it from main"
REF=refs/tags/v1 expect_fail "tag ref" "dispatch it from main"
ACTOR=1 expect_fail "not the owner" "only the owner"
TRIGGER=someone expect_fail "re-run by someone else" "only the owner can run or re-run"
RUN_SHA=$SHA_OLD expect_fail "run on another commit" "main moved"
echo "{\"sha\":\"$SHA_OLD\"}" >"$work/fake/head.json"; expect_fail "not the head of main" "is not the head of main"
reset; echo '[]' >"$work/fake/pulls.json"; expect_fail "direct push" "merge commit of a pull request"
reset; sed -i.bak 's/"merged_at":"[^"]*"/"merged_at":null/' "$work/fake/pulls.json"; expect_fail "PR not merged" "merge commit of a pull request"
reset; sed -i.bak 's/"ref":"main"/"ref":"dev"/' "$work/fake/pulls.json"; expect_fail "PR into another branch" "merge commit of a pull request"
reset; sed -i.bak "s/\"merge_commit_sha\":\"$SHA_OK\"/\"merge_commit_sha\":\"$SHA_OLD\"/" "$work/fake/pulls.json"; expect_fail "PR merged elsewhere" "merge commit of a pull request"
reset; sed -i.bak 's/macos-latest)","status":"completed","conclusion":"success"/macos-latest)","status":"completed","conclusion":"failure"/' "$work/fake/checks.json"; expect_fail "failed check" "did not pass"
reset; sed -i.bak 's/macos-latest)","status":"completed","conclusion":"success"/macos-latest)","status":"in_progress","conclusion":null/' "$work/fake/checks.json"; expect_fail "running check" "did not pass"
reset; sed -i.bak 's/"name":"contract (macos-latest)"/"name":"other"/' "$work/fake/checks.json"; expect_fail "missing check" "check 'contract (macos-latest)' did not run"
reset; sed -i.bak 's/"app":{"id":15368},"check_suite":{"id":77}}]/"app":{"id":99},"check_suite":{"id":77}}]/' "$work/fake/checks.json"; expect_fail "check from another app" "did not run"
reset; sed -i.bak 's/"app":{"id":15368},"check_suite":{"id":77}}]/"app":{"id":15368},"check_suite":{"id":66}}]/' "$work/fake/checks.json"; expect_fail "same name, other workflow run" "did not run in .github/workflows/test.yml"
reset; run_guard >/dev/null; grep -Fq "actions/runs?head_sha=$PR_HEAD&event=pull_request" "$work/fake/calls" || { echo "FAIL: runs not asked for the PR head"; exit 1; }
grep -Fq "compare/$PARENT...$PR_HEAD" "$work/fake/calls" || { echo "FAIL: compare not parent...head"; exit 1; }; runs=$((runs + 1)); echo "ok   asks for the PR head"
reset; echo '{"commit":{"tree":{"sha":"tree-b"}}}' >"$work/fake/headcommit.json"; expect_fail "main differs from the tested head" "does not have the same files as the tested head of PR #4"
reset; echo '{"status":"diverged","behind_by":3}' >"$work/fake/compare.json"; expect_fail "head not up to date with main" "was not up to date with main"
reset; sed -i.bak 's/"parents":\[[^]]*\]/"parents":[]/' "$work/fake/commit.json"; expect_fail "root commit" "has no parent"
reset; sed -i.bak 's/,"head":{"sha":"[0-9]*"}//' "$work/fake/pulls.json"; expect_fail "PR without head" "has no head SHA"
reset; sed -i.bak 's/\(.*\)}\]/\1},{"number":5,"merged_at":"x","base":{"ref":"main"},"merge_commit_sha":"'"$SHA_OK"'","head":{"sha":"'"$PR_HEAD"'"}}]/' "$work/fake/pulls.json"; expect_fail "two PRs claim the commit" "merge commit of a pull request"
reset; echo '{"workflow_runs":[]}' >"$work/fake/runs.json"; expect_fail "CI never ran on the head" "did not run on the head of PR #4"
reset; sed -i.bak 's/"id":9,"path":".github\/workflows\/test.yml"/"id":9,"path":".github\/workflows\/other.yml"/' "$work/fake/runs.json"; expect_fail "green run from another file" "did not pass on the head"
reset; sed -i.bak 's/"id":9,\(.*\)"event":"pull_request"/"id":9,\1"event":"workflow_dispatch"/' "$work/fake/runs.json"; expect_fail "green run was a dispatch" "did not pass on the head"
reset; sed -i.bak 's/"id":5,/"id":15,/' "$work/fake/runs.json"; expect_fail "newest run failed" "did not pass on the head"
reset; sed -i.bak 's/"conclusion":"success","check_suite_id":77/"conclusion":null,"status":"in_progress","check_suite_id":77/' "$work/fake/runs.json"; expect_fail "run in progress" "did not pass on the head"
reset; REQ='contract (ubuntu-latest)' expect_fail "list behind the ruleset" "main requires 'contract (macos-latest)'"
reset; echo '[]' >"$work/fake/rules.json"; expect_fail "rules empty" "main has no required checks"
reset; echo '[{"ref":"refs/tags/v1"},{"ref":"refs/tags/v1.0.0"},{"ref":"refs/tags/v1.1.0"}]' >"$work/fake/tags.json"; expect_fail "tag exists" "already exists"
reset; echo '{"id":1}' >"$work/fake/release.json"; expect_fail "release exists" "a release for v1.1.0 already exists"
reset; echo '[{"ref":"refs/tags/v1"},{"ref":"refs/tags/v1.2.0"}]' >"$work/fake/tags.json"; expect_fail "lower version" "not higher than the latest"
reset; echo '[{"ref":"refs/tags/v1"}]' >"$work/fake/tags.json"; VERSION=1.0.0 expect_fail "first version without notes" "missing release notes"
reset; echo '[{"ref":"refs/tags/v1"}]' >"$work/fake/tags.json"; echo notes >"$work/notes/v1.0.0.md"; VERSION=1.0.0 expect_ok "first version next to the v1 alias"
reset; echo '[{"ref":"refs/tags/v1.9.0"}]' >"$work/fake/tags.json"; echo notes >"$work/notes/v1.10.0.md"; VERSION=1.10.0 expect_ok "numeric order 1.10.0 > 1.9.0"
reset; rm "$work/fake/cli_release.json"; expect_fail "CLI release missing" "CLI release v0.5.0 does not exist"
reset; echo '{"draft":true,"assets":[{"name":"checksums.txt"}]}' >"$work/fake/cli_release.json"; expect_fail "CLI release draft" "still a draft"
reset; echo '{"draft":false,"assets":[{"name":"vulnfox_0.5.0_linux_amd64.tar.gz"}]}' >"$work/fake/cli_release.json"; expect_fail "CLI release without checksums" "no checksums.txt"
reset; sed -i.bak 's/default: 0.5.0/default: latest/' "$work/action.yml"; expect_fail "CLI version not pinned" "cannot read the default CLI version"
reset; : >"$work/notes/v1.1.0.md"; expect_fail "empty notes" "missing release notes"

echo "release_guard: $runs cases passed"
