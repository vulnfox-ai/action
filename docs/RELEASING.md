# Releasing the action

Users write `uses: vulnfox-ai/action@v1` today. This flow publishes **immutable versions**
`v1.Y.Z`: releases whose tag and files never change. Users who want a release pin `@v1.Y.Z` or,
safest, its full commit SHA.

The `v1` tag **stays frozen** where it is (see "The `v1` tag"): moving it would need a ruleset
bypass, and this flow uses none.

A release is started **by hand, by the owner, from `main`, on a commit whose files CI tested**.
Tags do not trigger anything: `.github/workflows/release.yml` only has `workflow_dispatch`.

CI runs only on `pull_request` (the "PR events only" policy), so commits on `main` have no checks
of their own. The guard therefore takes its evidence from the CI run on the **head of the merged
PR** and proves that the release commit has exactly those files (below).

## Flow

```mermaid
flowchart LR
  A[PR merged into main<br/>CI green on its head] --> B[Owner runs release<br/>version, sha, publish=false]
  B --> C[verify: release_guard.sh]
  C --> D[package: contract tests +<br/>source archive, no token]
  D --> E[Owner runs again<br/>publish=true]
  E --> E2[approve environment release]
  E2 --> F[draft: guard again,<br/>provenance, DRAFT release v1.Y.Z]
  F --> G[Owner publishes<br/>immutable v1.Y.Z]
  G --> H[release_verify.sh]
```

| Job | Runs when | Permissions | What it does |
|---|---|---|---|
| `verify` | always | `contents`, `checks`, `pull-requests`, `actions`: read | `scripts/release_guard.sh` |
| `package` | after `verify` | `contents: read`, no token in steps | contract tests, `git archive` of the commit, `checksums.txt`, artifact for 3 days |
| `draft` | only with `publish=true`, environment `release` | `contents`, `id-token`, `attestations`: write; `checks`, `pull-requests`, `actions`: read | **after the approval** runs the guard again and refuses an existing release or draft for the tag, checks the artifact, signs provenance of the archive, creates a **draft** release on the SHA and checks its target |

Top-level `permissions` is `{}`; actions are pinned to full SHAs; inputs reach scripts only
through `env`; checkouts do not keep the token.

### What `release_guard.sh` refuses

- A version that is not `1.Y.Z` (no `v`, no pre-release, no other major: a `v2` needs its own
  alias and a migration plan) or a SHA that is not 40 hex characters.
- Any event other than `workflow_dispatch`, any ref other than `refs/heads/main`, any actor other
  than the owner (numeric actor id), and a re-run by someone else.
- A SHA that is not the run commit, not the current head of `main`, or not the merge commit of
  exactly one merged pull request into `main`.
- **Different files from what CI tested:** the SHA's git tree must equal the PR head's tree, and
  the previous `main` (first parent of the SHA) must already be in the PR head (`behind_by == 0`).
- **CI not proven on that head:** the latest run of `.github/workflows/test.yml` for that head must
  be a `pull_request` run, completed and successful, and each required check
  (`contract (ubuntu-latest)`, `contract (macos-latest)`) must be in **that run's check suite**,
  from the GitHub Actions app. A job with the same name elsewhere does not count.
- A required check list in `release.yml` that misses a check the `main` ruleset requires.
- An existing tag or release for the version, or a version not higher than the latest `v1.Y.Z`
  (the `v1` alias is ignored).
- A default CLI `version` in `action.yml` that is not a published `vulnfox-ai/cli` release with
  `checksums.txt` (the action would fail for every user).
- A missing or empty `docs/releases/vX.Y.Z.md`.

`tests/release_guard_test.sh` covers these cases offline with a fake `gh` (48 cases) and runs in
the required `contract` checks. Checked read-only against the real API with today's `main`
(`e1a61d8`, PR #3) and version `1.0.0`: it passes (same tree as the PR head, `test.yml` run and both checks
green, CLI `v0.5.0` published with checksums); a wrong workflow path, a list shorter than the
ruleset and version `2.0.0` are refused.

## Steps

1. Merge the PR with `docs/releases/v1.Y.Z.md` (and the CLI `version` bump, if any) through the
   normal PR flow (merge or squash; the branch must be up to date with `main`).
2. Dry run: Actions, `release`, Run workflow on `main` with `version=1.Y.Z`,
   `sha=<head of main>`, `publish=false`:

   ```sh
   gh workflow run release.yml -R vulnfox-ai/action --ref main \
     -f version=1.Y.Z -f sha="$(gh api repos/vulnfox-ai/action/commits/main --jq .sha)" -f publish=false
   ```

3. Same inputs with `publish=true`; approve the `release` environment. The draft job checks
   everything again after the approval; if `main` moved or the tag appeared, it stops.
4. Review the draft and publish it by hand. Publishing creates the immutable tag `v1.Y.Z`.
5. Verify (gh 2.67 or newer): `bash scripts/release_verify.sh v1.Y.Z <sha>`. It checks the tag,
   that the release is published and immutable, the checksum, the provenance (this repository's
   `release.yml`, `refs/heads/main`, the SHA, GitHub-hosted runner) and that the archive is
   exactly the tagged source.
   Its last line reports where `v1` points; that is information, not a step.

## The `v1` tag

- **Today:** `v1` is a lightweight tag on the head of `main`, and the release "v1.0" sits on that
  tag. There is no `v1.0.0`.
- **With this flow `v1` stays frozen.** Moving it is a tag update; without a bypass nobody can do
  it, and this flow adds no bypass (not even a temporary admin one). Users of `@v1` keep today's
  code, which this change does not touch (`action.yml`, `scripts/install.sh`, `scripts/scan.sh`).
- **First release of this flow:** `v1.0.0` on the merge commit of a PR, once this change is
  merged. Announce it in the README and the release notes: pin `@v1.0.0` or its SHA.
- **The "v1.0" release on `v1`:** leave it. Nothing is deleted. Immutable releases apply only to
  releases published after they are turned on, so it does not change; `v1` is frozen anyway.
- **Never** create a release on `v1` again.
- **If the owner later wants a moving `v1`:** that is a separate decision with its own risk. A
  tag that can move is a supply-chain target for every `@v1` user, and rulesets offer no
  single-user bypass (only roles, teams and apps). Not part of this change.

## Turning it on safely (owner, not done by this change)

Today the repository blocks this flow on purpose, and nothing here changes that:

- The **"PR events only"** workflow execution policy (Settings, Actions, Policies) allows only
  `pull_request` for `~ALL` workflows, so `workflow_dispatch` is refused.
- **"Freeze tags"** blocks creating, updating and deleting every tag, with no bypass, so publishing
  a release (which creates its tag) is expected to be refused.

Suggested changes, in this order. None adds a bypass, none opens `push`, none deletes anything.

1. **Environment `release`:** required reviewer the owner, deployment branches `main` only, no
   secrets.
2. **Immutable releases** (Settings, General, Releases): on, before the first release of this
   flow. Future releases only: tag locked, files locked, tag name never reused.
3. **Execution policies, one per workflow file, so no rule depends on how policies combine**
   (the docs do not define it):
   - edit "PR events only": keep `include: ~ALL`, add `exclude: .github/workflows/release.yml`;
   - add "Release by owner": `include: .github/workflows/release.yml`, rules
     `restrict_action_events: [workflow_dispatch]` and `restrict_actions_actors: [User 4028336]`.

   `push` stays blocked for every workflow. `evaluate` mode needs GitHub Enterprise; `active` is
   safe here because `publish` defaults to `false` and the guard refuses anything else. Check the
   result read-only:

   ```sh
   for id in $(gh api repos/vulnfox-ai/action/actions/policies --jq '.policies[].id'); do
     gh api "repos/vulnfox-ai/action/actions/policies/$id" --jq '{name, enforcement, conditions, rules}'
   done
   ```

4. **Tags without any bypass:**
   - edit "Freeze tags": add `exclude: refs/tags/v1.*.*` (fnmatch, `*` does not cross `/`). `v1`
     and every other tag stay frozen;
   - add a tag ruleset "Release tags" on `refs/tags/v1.*.*` with "Restrict updates" and
     "Restrict deletions" only, **no** "Restrict creations" and an empty bypass list.

   Publishing the draft can then create its tag; nobody can move or delete it, and immutable
   releases lock it too. Trade-off: anyone with write access can create a `v1.Y.Z` tag first. The
   guard refuses a version whose tag exists, so the worst case is a burned version number (use the
   next patch); nothing builds or publishes from a tag. Users pinning a squatted tag would get
   that commit, so the release notes give the SHA and `release_verify.sh` checks tag, release and
   provenance together.
5. Keep "Main via tested PR" as it is: the guard relies on it.

Checked against the official docs on 2026-12-27:
[workflow execution](https://docs.github.com/en/actions/how-tos/administer/control-workflow-execution),
[policies API](https://docs.github.com/en/rest/actions/policies),
[rulesets](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-rulesets/creating-rulesets-for-a-repository),
[immutable releases](https://docs.github.com/en/code-security/supply-chain-security/understanding-your-software-supply-chain/immutable-releases).
Not stated in the docs: how two policies on the same workflow combine (avoided by the exclude),
and whether publishing a release is checked against "Restrict creations" (avoided by not using
it). Not tried live: changing settings is out of scope for this change.

**Rollback of the setup:** remove the `exclude` from both, delete the "Release tags" ruleset and
the "Release by owner" policy. Everything is refused and frozen again.

## Limits

- The action runs from source: the archive and its provenance prove what the tag contained at
  release time; GitHub itself serves `uses:` from the tag, which immutable releases lock.
- `@v1` users do not get new versions (the tag stays frozen); they must pin `@v1.Y.Z`.
- The evidence is the PR's CI on the PR head: merge and squash pass, a rebase merge of several
  commits is refused. What CI runs comes from the PR itself, so review changes to `test.yml`.
- `main` today (`e1a61d8`) has CLI `version` default `0.5.0`; the guard also requires that CLI
  release to exist with `checksums.txt`.
- The CLI binary the action installs is checked against `checksums.txt` of the same CLI release.
  CLI releases from the CLI's new flow also carry provenance; older ones (`v0.5.0` and before) do
  not.

## Rolling back

- **This change:** revert the PR.
- **A bad draft:** leave it unpublished (no tag exists) and release the next patch version. The
  guard refuses a second draft for the same tag. Nothing is deleted.
- **A bad published version:** it cannot be changed or reused. Publish a fixed `v1.Y.Z+1` and mark
  the bad one in its notes; do not delete it.
