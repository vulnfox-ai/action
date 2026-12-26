# VulnFox scan

GitHub Action that checks your lockfiles, SBOMs and container images against OSV, CISA KEV and
EPSS with [VulnFox](https://vulnfox.ai), and fails the build on what matters.

- Lockfiles and SBOMs: `package-lock.json`, `requirements.txt`, `poetry.lock`, `go.mod`,
  `Gemfile.lock`, `Cargo.lock`, `composer.lock`, CycloneDX and SPDX (JSON).
- Container images are read on the runner with Syft: only the package list is sent. OS packages
  are checked for Debian 11-13, Ubuntu 20.04-26.04 LTS, Alpine 3.19+ and Red Hat 8-10 (UBI).
- Known malicious packages (OSV `MAL-`) always fail the build.
- Findings land in the job summary and, optionally, in GitHub code scanning (SARIF).

## Usage

Create an API key at <https://vulnfox.ai/app/> and save it as the `VULNFOX_KEY` secret.

```yaml
name: vulnfox
on: [push, pull_request]

permissions:
  contents: read

jobs:
  scan:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v7
      - uses: vulnfox-ai/action@v1
        with:
          api-key: ${{ secrets.VULNFOX_KEY }}
          files: package-lock.json
          fail-on: high
```

### A container image

```yaml
      - run: docker build -t app:${{ github.sha }} .
      - uses: vulnfox-ai/action@v1
        with:
          api-key: ${{ secrets.VULNFOX_KEY }}
          image: app:${{ github.sha }}
          fail-on: critical
          ignore-unfixed: true
```

`image` also takes `registry:ghcr.io/org/app:tag` (pulled without Docker) and
`docker-archive:app.tar`.

### GitHub code scanning

```yaml
permissions:
  contents: read
  security-events: write

    steps:
      - uses: actions/checkout@v7
      - uses: vulnfox-ai/action@v1
        id: vulnfox
        with:
          api-key: ${{ secrets.VULNFOX_KEY }}
          files: go.mod
          sarif: true
          fail-on: none
      - uses: github/codeql-action/upload-sarif@v4
        if: always() && steps.vulnfox.outputs.sarif-file != ''
        with:
          sarif_file: ${{ steps.vulnfox.outputs.sarif-file }}
          category: vulnfox
```

## Inputs

| Input | Default | |
|---|---|---|
| `api-key` | (required) | VulnFox API key. |
| `files` | | Lockfiles, SBOMs or folders, separated by spaces or new lines. A folder (for example `.`) is walked like `vulnfox scan`: it also finds `pom.xml`, `yarn.lock`, `pnpm-lock.yaml`, `uv.lock`, `Pipfile.lock` and `gradle.lockfile`. Set `files`, `image` or both. |
| `image` | | Container images, separated by spaces or new lines. |
| `platform` | | Image platform, e.g. `linux/arm64`. |
| `fail-on` | `high` | `none`, `kev`, `critical` (includes KEV), `high`, `medium`, `low` or `any`. |
| `ignore-unfixed` | `false` | Hide findings with no fixed version yet. |
| `sarif` | `false` | Write a SARIF file (see `sarif-file`). |
| `summary` | `true` | Add the findings table to the job summary. |
| `lang` | `en` | Summary language: `en` or `es`. |
| `version` | `0.5.0` | VulnFox CLI version. |
| `api-url` | | API base URL, only to test against another environment. |
| `token` | `github.token` | Token used to download the CLI release from GitHub. |

"Possible" findings (the version could not be compared) never fail the build.

## Outputs

`total`, `critical`, `high`, `kev`, `malicious`, `sarif-file`, `json-file` (the full result),
`complete` (`true` when every target was checked in full), `quota-reached` (`true` when an API
quota stopped the scan) and `quota-scope` (`scan` for the account's daily scan quota, `request`
for a request limit or an older CLI, empty when no quota ran out).

## Exit codes and quotas

| CLI exit | Step | Annotation |
|---|---|---|
| `0` | passes | none |
| `1` | fails | findings at or above `fail-on` |
| `2` with an HTTP 429 for the daily scan quota | fails, `quota-reached=true`, `quota-scope=scan` | "VulnFox daily scan quota reached": shared by the whole account, resets at 00:00 UTC, no retry, then the CLI's own message |
| `2` with any other HTTP 429 | fails, `quota-reached=true`, `quota-scope=request` | "VulnFox quota reached" with the CLI's own message |
| `2` (any other error) | fails, `quota-reached=false` | "vulnfox scan failed (exit 2)" |

The step never passes without a real result. On exit `0` or `1` the CLI's JSON must be one
document with the shape a compatible CLI writes: one result for one target, one per target (in
order) for several, or a folder scan with at least one file scanned. Each result needs its
`findings` (`null` when there are none), and its counts must be exactly what the CLI counts from
those findings (total, each severity, KEV, malicious, unfixed), also the totals of a folder scan.
A folder scan marked complete must have no partial file, no error and no skipped file other than
one with no dependencies. Anything else (an error document, `{}`, `[]`, a short batch, a critical
finding not counted as critical) fails the step with exit `2` and says why.

Counts (`total`, `critical`, ...) are only set on exit `0` or `1` with a valid result. After an
error they are not set, even when the CLI wrote part of a result, so a stopped scan never
reports `total=0`. When a folder scan skipped files or stopped early, the counts are set but
`complete` is `false` and the step shows a warning.

A spent quota is told apart from other errors by the CLI's last error line, not by the exit
code: key, network and file errors also exit `2`. The API's `HTTP 429` must come right after the
target's name, so a file whose name holds "HTTP 429" and fails another way is not a quota. The
message is shown as the CLI wrote it.
The CLI never retries on its own, and neither does the action.

- **Which quota.** By default each key has 60 requests per minute and 5,000 per day during the
  beta.
- **Shared account quota.** When VulnFox turns on account-wide quotas (`QUOTA_SCOPE=account` on
  the API), those 60 requests per minute and 5,000 per day belong to the account: every key of
  the account shares them, whether it is used by the action, the CLI or the MCP server. A busy CI
  can then leave your terminal and your AI agents without quota, and the other way around. If
  the daily scan quota is also on (`SCAN_QUOTA` on the API), the account gets 50 scans per UTC
  day on top of that, shared the same way (action, CLI, MCP and web). Each scan request counts:
  one per file (a folder with 10 dependency files uses 10) and one per batch of up to 5,000
  packages of an image. Neither is on by
  default: check your plan before you rely on it.
- **Which message.** With the daily scan quota spent, the step says "VulnFox daily scan quota
  reached", that the quota is shared by the account and resets at 00:00 UTC, and that the action
  does not retry, followed by the CLI's line (quota size and reset time). Other 429s keep "VulnFox
  quota reached" with the CLI's line. CLI 0.3.0 and 0.4.0 only say `HTTP 429: rate_limited:
  rate limited, retry in N s`, so with them `quota-scope` is always `request`. `quota-reached`
  works with every version.

```yaml
      - uses: vulnfox-ai/action@v1
        id: vulnfox
        continue-on-error: true
        with:
          api-key: ${{ secrets.VULNFOX_KEY }}
          files: package-lock.json
      # Do not block the merge when only the quota ran out; any other failure still fails.
      - if: steps.vulnfox.outcome == 'failure' && steps.vulnfox.outputs.quota-reached != 'true'
        run: exit 1
```

## How it works

The action downloads the [VulnFox CLI](https://github.com/vulnfox-ai/cli) release for the
runner, checks its SHA-256 against the release's `checksums.txt` and runs `vulnfox scan`. Inputs
reach the scripts as environment variables, never interpolated into them. Each run counts as API
requests against your quota (see [Exit codes and quotas](#exit-codes-and-quotas)).

## Tests

`tests/contract.sh` runs `scripts/scan.sh` against a simulated CLI (`tests/fake-vulnfox`): success,
findings, folder scans, spent quotas (old and new CLI wording), generic errors, partial and
invalid results, incomplete batches. No network and no API key. CI runs it on Linux and macOS.

## License

Apache-2.0
