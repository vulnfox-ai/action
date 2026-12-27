#!/usr/bin/env bash
# Verifies a published action release as any user would (docs/RELEASING.md). Read-only.
# Usage: bash scripts/release_verify.sh vX.Y.Z <full sha>    (needs git, gh 2.67+, sha256sum)
# REPO defaults to vulnfox-ai/action.
set -euo pipefail

tag="${1:?usage: release_verify.sh vX.Y.Z SHA}"
sha="${2:?usage: release_verify.sh vX.Y.Z SHA}"
repo="${REPO:-vulnfox-ai/action}"
[[ "$tag" =~ ^v1\.[0-9]+\.[0-9]+$ ]] || { echo "tag must be v1.Y.Z" >&2; exit 2; }
[[ "$sha" =~ ^[0-9a-f]{40}$ ]] || { echo "sha must be 40 hex characters" >&2; exit 2; }
fail() { echo "FAIL: $*" >&2; exit 1; }

refs="$(git ls-remote "https://github.com/$repo.git" "refs/tags/$tag" "refs/tags/$tag^{}" "refs/tags/v1" "refs/tags/v1^{}")"
peeled() { awk -v r="refs/tags/$1" '$2 == r "^{}" { p = $1 } $2 == r { d = $1 } END { print (p != "" ? p : d) }' <<<"$refs"; }
[[ "$(peeled "$tag")" == "$sha" ]] || fail "$tag does not point to $sha"
echo "ok   $tag -> $sha"

rel="$(gh api "repos/$repo/releases/tags/$tag")"
[[ "$(jq -r .draft <<<"$rel")" == false ]] || fail "release $tag is still a draft"
[[ "$(jq -r '.immutable // false' <<<"$rel")" == true ]] || fail "release $tag is not immutable"
echo "ok   release published and immutable"

dir="$(mktemp -d)"
trap 'rm -rf "$dir"' EXIT
gh release download "$tag" --repo "$repo" --dir "$dir"
(cd "$dir" && sha256sum --quiet -c checksums.txt) || fail "checksums do not match"
gh attestation verify "$dir/action-$tag.tar.gz" --repo "$repo" \
  --signer-workflow "$repo/.github/workflows/release.yml" --source-ref refs/heads/main \
  --source-digest "$sha" --deny-self-hosted-runners >/dev/null || fail "provenance does not verify"
echo "ok   archive checksum and provenance"

# The archive is exactly the tagged source (what `uses: vulnfox-ai/action@$tag` runs).
git clone -q --bare --filter=blob:none "https://github.com/$repo.git" "$dir/src.git"
git -C "$dir/src.git" archive --format=tar --prefix="action-$tag/" "$sha" | sha256sum >"$dir/want"
gzip -dc "$dir/action-$tag.tar.gz" | sha256sum >"$dir/got"
cmp -s "$dir/want" "$dir/got" || fail "archive content differs from the tagged source"
echo "ok   archive equals the source of $sha"

v1="$(peeled v1)"
if [[ "$v1" == "$sha" ]]; then
  echo "ok   v1 -> $sha"
else
  echo "info v1 -> $v1 (v1 stays frozen; to get $tag, pin @$tag or its SHA)"
fi
