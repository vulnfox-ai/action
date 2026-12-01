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
      - uses: actions/checkout@v4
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
      - uses: actions/checkout@v4
      - uses: vulnfox-ai/action@v1
        id: vulnfox
        with:
          api-key: ${{ secrets.VULNFOX_KEY }}
          files: go.mod
          sarif: true
          fail-on: none
      - uses: github/codeql-action/upload-sarif@v3
        if: always()
        with:
          sarif_file: ${{ steps.vulnfox.outputs.sarif-file }}
          category: vulnfox
```

## Inputs

| Input | Default | |
|---|---|---|
| `api-key` | (required) | VulnFox API key. |
| `files` | | Lockfiles or SBOMs, separated by spaces or new lines. |
| `image` | | Container images, separated by spaces or new lines. |
| `platform` | | Image platform, e.g. `linux/arm64`. |
| `fail-on` | `high` | `none`, `kev`, `critical` (includes KEV), `high`, `medium`, `low` or `any`. |
| `ignore-unfixed` | `false` | Hide findings with no fixed version yet. |
| `sarif` | `false` | Write a SARIF file (see `sarif-file`). |
| `summary` | `true` | Add the findings table to the job summary. |
| `lang` | `en` | Summary language: `en` or `es`. |
| `version` | `0.3.0` | VulnFox CLI version. |

"Possible" findings (the version could not be compared) never fail the build.

## Outputs

`total`, `critical`, `high`, `kev`, `malicious`, `sarif-file` and `json-file` (the full result).

## How it works

The action downloads the [VulnFox CLI](https://github.com/vulnfox-ai/cli) release for the
runner, checks its SHA-256 against the release's `checksums.txt` and runs `vulnfox scan`. Inputs
reach the scripts as environment variables, never interpolated into them. Each run counts as API
requests against your key's quota (60 per minute and 5,000 per day during the beta).

## License

Apache-2.0
