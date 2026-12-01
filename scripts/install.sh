#!/usr/bin/env bash
# Downloads the VulnFox CLI release for this runner, checks its SHA-256 against checksums.txt
# and keeps it in the tool cache (reused by later steps and self-hosted runners).
set -euo pipefail

version="${VF_VERSION#v}"
if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+([-.][0-9A-Za-z.]+)?$ ]]; then
  echo "::error::version must look like 0.3.0 (got '$VF_VERSION')"
  exit 2
fi

case "${RUNNER_OS:-$(uname -s)}" in
  Linux) os=linux ;;
  macOS | Darwin) os=darwin ;;
  Windows) os=windows ;;
  *) echo "::error::unsupported OS ${RUNNER_OS:-}"; exit 2 ;;
esac
case "${RUNNER_ARCH:-$(uname -m)}" in
  X64 | x86_64 | amd64) arch=amd64 ;;
  ARM64 | arm64 | aarch64) arch=arm64 ;;
  *) echo "::error::unsupported architecture ${RUNNER_ARCH:-}"; exit 2 ;;
esac

ext=tar.gz
exe=vulnfox
if [[ "$os" == windows ]]; then
  ext=zip
  exe=vulnfox.exe
fi
asset="vulnfox_${version}_${os}_${arch}.${ext}"
dir="${RUNNER_TOOL_CACHE:-${RUNNER_TEMP:-/tmp}}/vulnfox/${version}/${os}_${arch}"

if [[ ! -x "$dir/$exe" ]]; then
  tmp="$(mktemp -d "${RUNNER_TEMP:-/tmp}/vulnfox.XXXXXX")"
  gh release download "v${version}" --repo vulnfox-ai/cli --dir "$tmp" \
    --pattern "$asset" --pattern checksums.txt
  want="$(awk -v f="$asset" '$2 == f { print $1 }' "$tmp/checksums.txt")"
  if command -v sha256sum >/dev/null; then
    got="$(sha256sum "$tmp/$asset" | awk '{ print $1 }')"
  else
    got="$(shasum -a 256 "$tmp/$asset" | awk '{ print $1 }')"
  fi
  if [[ -z "$want" || "$want" != "$got" ]]; then
    echo "::error::checksum mismatch for $asset (want '$want', got '$got')"
    exit 2
  fi
  mkdir -p "$dir"
  if [[ "$ext" == zip ]]; then
    unzip -q -o "$tmp/$asset" "$exe" -d "$dir"
  else
    tar -xzf "$tmp/$asset" -C "$dir" "$exe"
  fi
  rm -rf "$tmp"
fi

"$dir/$exe" --version
echo "bin=$dir/$exe" >>"$GITHUB_OUTPUT"
