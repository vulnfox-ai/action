# Releasing the action

Users write `uses: vulnfox-ai/action@v1`. A release has two parts:

- an **immutable version** `v1.Y.Z`: a release whose tag and files never change;
- the **moving alias** `v1`: a tag the owner moves to the newest verified `v1.Y.Z`. It never has a
  release of its own.

A release is started **by hand, by the owner, from `main`, on the exact commit that CI tested**.
Tags do not trigger anything: `.github/workflows/release.yml` only has `workflow_dispatch`.

## Flow

```mermaid
flowchart LR
  A[PR merged into main<br/>contract checks green] --> B[Owner runs release<br/>version, sha, publish=false]
  B --> C[verify: release_guard.sh]
  C --> D[package: contract tests +<br/>source archive, no token]
  D --> E[Owner runs again<br/>publish=true]
  E --> F[draft: provenance +<br/>DRAFT release v1.Y.Z]
  F --> G[Owner publishes<br/>immutable v1.Y.Z]
  G --> H[release_verify.sh]
  H --> I[Owner moves v1]
```

| Job | Runs when | Permissions | What it does |
|---|---|---|---|
| `verify` | always | `contents`, `checks`, `pull-requests`: read | `scripts/release_guard.sh` |
| `package` | after `verify` | `contents: read`, no token in steps | contract tests, `git archive` of the commit, `checksums.txt`, artifact for 3 days |
| `draft` | only with `publish=true`, environment `release` | `contents`, `id-token`, `attestations`: write | checks the artifact, signs provenance of the archive, creates a **draft** release on the SHA |

Top-level `permissions` is `{}`; actions are pinned to full SHAs; inputs reach scripts only
through `env`; checkouts do not keep the token.

### What `release_guard.sh` refuses

- A version that is not `1.Y.Z` (no `v`, no pre-release, no other major: a `v2` needs its own
  alias and a migration plan) or a SHA that is not 40 hex characters.
- Any event other than `workflow_dispatch`, any ref other than `refs/heads/main`, any actor other
  than the owner (numeric actor id).
- A SHA that is not the run commit, not the head of `main`, or not the merge commit of a merged
  pull request into `main`.
- A required check (`contract (ubuntu-latest)`, `contract (macos-latest)`) from GitHub Actions
  that is missing, failed, still running or ran more than once on that SHA.
- An existing tag or release for the version, or a version not higher than the latest `v1.Y.Z`
  (the `v1` alias is ignored).
- A default CLI `version` in `action.yml` that is not a published `vulnfox-ai/cli` release with
  `checksums.txt` (the action would fail for every user).
- A missing or empty `docs/releases/vX.Y.Z.md`.

`tests/release_guard_test.sh` covers these cases offline with a fake `gh` (33 cases) and runs in
the required `contract` checks.

## Steps

1. Merge the PR with `docs/releases/v1.Y.Z.md` (and the CLI `version` bump, if any) through the
   normal PR flow. Wait for the contract checks on `main`.
2. Dry run: Actions, `release`, Run workflow on `main` with `version=1.Y.Z`,
   `sha=<head of main>`, `publish=false`:

   ```sh
   gh workflow run release.yml -R vulnfox-ai/action --ref main \
     -f version=1.Y.Z -f sha="$(gh api repos/vulnfox-ai/action/commits/main --jq .sha)" -f publish=false
   ```

3. Same inputs with `publish=true`; approve the `release` environment.
4. Review the draft and publish it by hand. Publishing creates the immutable tag `v1.Y.Z`.
5. Verify (gh 2.67 or newer): `bash scripts/release_verify.sh v1.Y.Z <sha>`. It checks the tag,
   that the release is published and immutable, the checksum, the provenance (this repository's
   `release.yml`, `refs/heads/main`, the SHA, GitHub-hosted runner) and that the archive is
   exactly the tagged source.
6. Move the alias, only after step 5 passes:

   ```sh
   git push --force https://github.com/vulnfox-ai/action.git <sha>:refs/tags/v1
   ```

   Run `release_verify.sh` again: the last line must say `ok v1 -> <sha>`.

## The `v1` alias

- **Today:** `v1` is a lightweight tag on the head of `main`, and the release "v1.0" sits on that
  tag. There is no `v1.0.0`.
- **First release of this flow:** `v1.0.0` on the head of `main` once this change is merged. Then
  `v1` moves from its current commit to `v1.0.0`. Users of `@v1` get the merged changes, which
  only touch CI, docs and release scripts (`action.yml` and `scripts/install.sh`,
  `scripts/scan.sh` are not changed by this flow).
- **The "v1.0" release on `v1`:** before turning on immutable releases, the owner decides what to
  do with it. If it ever became immutable, `v1` could never move again. Recommended: delete the
  release object only (`gh release delete v1 -R vulnfox-ai/action --yes`, **without**
  `--cleanup-tag`, so the tag stays) right after `v1.0.0` is published, so there is always a
  release to show. If the action is listed in the Marketplace, publish `v1.0.0` to it first.
- **Never** create a release on `v1` again. Users who want a fixed version pin `@v1.Y.Z` or,
  safest, the full commit SHA of a release.

## Turning it on safely (owner, not done by this change)

Today the repository blocks this flow on purpose, and nothing here changes that:

- **"PR events only"** allows only `pull_request`, so `workflow_dispatch` is refused.
- **"Freeze tags"** blocks creating, updating and deleting every tag, so publishing a release
  (which creates its tag) and moving `v1` are refused, with no bypass.

Suggested changes, in order, each reversible:

1. **Environment `release`:** required reviewer the owner, deployment branches `main` only, no
   secrets.
2. **Immutable releases:** on, after deciding about the "v1.0" release (above).
3. **Actions execution policy:** keep "PR events only" for every workflow and add one policy
   scoped to `.github/workflows/release.yml` that allows only `workflow_dispatch` by the owner.
4. **Tag rulesets:** keep update and deletion blocked for every tag. Either narrow "Freeze tags"
   to exclude `refs/tags/v1.*.*` and `refs/tags/v1`, and add:
   - "Release tags" on `refs/tags/v1.*.*`: restrict creations, updates and deletions, bypass only
     the repository admin role (creation needs it; updates and deletions stay blocked for
     everyone in practice since the releases are immutable);
   - "Alias v1" on `refs/tags/v1`: restrict updates and deletions, bypass only the repository
     admin role (to move it);

   or add the admin bypass to "Freeze tags" only for the release and remove it afterwards.
   GitHub Actions cannot be a bypass actor, so no workflow token can create or move these tags.
5. Keep "Main via tested PR" as it is: the guard relies on it.

**Rollback of the setup:** remove the policy (step 3) and the bypasses (step 4).

## Limits

- The action runs from source: the archive and its provenance prove what the tag contained at
  release time; GitHub itself serves `uses:` from the tag, which immutable releases lock.
- `v1` is moved by a person after verification; between publishing and moving, `@v1` still runs
  the previous version.
- The CLI binary the action installs is checked against `checksums.txt` of the same CLI release.
  CLI releases from the CLI's new flow also carry provenance; older ones (`v0.5.0` and before) do
  not.

## Rolling back

- **This change:** revert the PR.
- **A bad draft:** delete it; no tag exists yet.
- **A bad published version:** it cannot be changed or reused. Do not move `v1` to it (or move
  `v1` back to the previous good version with the same command), publish a fixed `v1.Y.Z+1`, and
  mark the bad one in its notes.
