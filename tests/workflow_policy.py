#!/usr/bin/env python3
"""Offline policy checks for the workflows and action.yml (python3 standard library only, so it
runs on every runner). Run: python3 tests/workflow_policy.py [ROOT]

It reads the YAML as text with a small indentation splitter: enough for these files, and it
fails closed (a block it cannot find is an error).
"""
import glob
import os
import re
import sys

ROOT = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else os.path.join(os.path.dirname(__file__), ".."))
errors = []


def err(msg):
    errors.append(msg)


def read(rel):
    with open(os.path.join(ROOT, rel), encoding="utf-8") as f:
        return f.read()


def strip_comment(line):
    # Comments in these files are full-line or after " # " on a uses: line.
    if line.lstrip().startswith("#"):
        return ""
    return re.sub(r"\s+#\s.*$", "", line)


def block(lines, key, indent):
    """Lines under `key:` at the given indent (until the next line at that indent or less)."""
    out, inside = [], False
    for ln in lines:
        s = strip_comment(ln)
        if not s.strip():
            if inside:
                out.append(s)
            continue
        ind = len(s) - len(s.lstrip())
        if inside:
            if ind <= indent:
                break
            out.append(s)
        elif ind == indent and re.match(r"^\s*" + re.escape(key) + r":(\s|$)", s):
            inside = True
            out.append(s)
    while out and not out[-1].strip():
        out.pop()
    return out


def children(lines, indent):
    """Keys directly at `indent` inside a block."""
    keys = []
    for s in lines[1:]:
        if s.strip() and len(s) - len(s.lstrip()) == indent:
            m = re.match(r"^\s*([A-Za-z0-9_-]+):", s)
            if m:
                keys.append(m.group(1))
    return keys


def perms(job_lines):
    p = block(job_lines, "permissions", 4)
    if not p:
        return None
    inline = p[0].split(":", 1)[1].strip()
    if inline:
        return inline
    return {k.strip(): v.strip() for k, v in (s.strip().split(":", 1) for s in p[1:] if s.strip())}


def run_scripts(lines):
    """Text of every run: value (inline or block scalar)."""
    out, cur, ind0 = [], None, None
    for s in lines:
        if cur is not None:
            if s.strip() and len(s) - len(s.lstrip()) <= ind0:
                out.append("\n".join(cur))
                cur = None
            else:
                cur.append(s)
                continue
        m = re.match(r"^(\s*)(?:- )?run:\s*(.*)$", s)
        if m:
            ind0 = len(m.group(1)) + (2 if s.lstrip().startswith("- ") else 0)
            cur = [m.group(2)]
    if cur is not None:
        out.append("\n".join(cur))
    return out


SHA_PIN = re.compile(r"uses:\s*[^@\s]+@[0-9a-f]{40}\s*$")
BAD_IN_RUN = re.compile(r"\$\{\{\s*(inputs\.|github\.event\.|github\.head_ref)")
DANGEROUS = ["pull_request_target", "workflow_run", "repository_dispatch", "issue_comment",
             "release", "create", "delete", "schedule"]

workflows = sorted(glob.glob(os.path.join(ROOT, ".github", "workflows", "*.y*ml")))
if not workflows:
    err("no workflows found")

for path in workflows:
    name = os.path.basename(path)
    lines = read(os.path.relpath(path, ROOT)).splitlines()
    on = block(lines, "on", 0)
    if not on:
        err(f"{name}: no on: block")
    for ev in children(on, 2):
        if ev in DANGEROUS:
            err(f"{name}: trigger {ev} is not allowed")
    push = block(on, "push", 2)
    if any(re.match(r"^\s*tags(-ignore)?:", s) for s in push):
        err(f"{name}: push on tags must not trigger anything")
    top = block(lines, "permissions", 0)
    if not top:
        err(f"{name}: top-level permissions must be explicit")
    elif "write" in " ".join(top):
        err(f"{name}: top-level write permission")
    jobs = block(lines, "jobs", 0)
    for jn in children(jobs, 2):
        jl = block(jobs, jn, 2)
        p = perms(jl)
        writes = isinstance(p, str) and "write" in p or isinstance(p, dict) and "write" in p.values()
        if writes and not (name == "release.yml" and jn == "draft"):
            err(f"{name}/{jn}: write permission only allowed in release.yml draft")
        for s in jl:
            if re.match(r"^\s*(- )?uses:", s) and "uses: ./" not in s and not SHA_PIN.search(s):
                err(f"{name}/{jn}: not pinned to a full SHA: {s.strip()}")
        checkouts = sum(1 for s in jl if "uses: actions/checkout@" in s)
        no_persist = sum(1 for s in jl if re.match(r"^\s*persist-credentials:\s*false\s*$", s))
        if checkouts != no_persist:
            err(f"{name}/{jn}: every checkout must set persist-credentials: false")
        for r in run_scripts(jl):
            if BAD_IN_RUN.search(r):
                err(f"{name}/{jn}: pass inputs and event data through env, not inside run")
            if "secrets." in r:
                err(f"{name}/{jn}: secrets inside run")

# test.yml: the required checks "contract (ubuntu-latest)" and "contract (macos-latest)".
t = read(".github/workflows/test.yml").splitlines()
ev = children(block(t, "on", 0), 2)
if sorted(ev) != ["pull_request", "push"]:
    err(f"test.yml: want only push and pull_request, got {ev}")
if not any(re.match(r"^\s*branches:\s*\[main\]\s*$", s) for s in block(block(t, "on", 0), "push", 2)):
    err("test.yml: push must be limited to main")
if [s.strip() for s in block(t, "permissions", 0)] != ["permissions:", "contents: read"]:
    err("test.yml: want permissions contents: read")
tj = block(block(t, "jobs", 0), "contract", 2)
if not tj:
    err("test.yml: job contract (required check) missing")
if not any("os: [ubuntu-latest, macos-latest]" in s for s in tj):
    err("test.yml: matrix must keep ubuntu-latest and macos-latest (required check names)")
for script in ["tests/contract.sh", "tests/release_guard_test.sh", "tests/workflow_policy.py"]:
    if not any(script in s for s in tj):
        err(f"test.yml: contract job must run {script}")
if "secrets." in "\n".join(t):
    err("test.yml: pull request jobs must not use secrets")

# release.yml
r = read(".github/workflows/release.yml").splitlines()
on = block(r, "on", 0)
if children(on, 2) != ["workflow_dispatch"]:
    err(f"release.yml: only workflow_dispatch allowed, got {children(on, 2)}")
inputs = block(block(on, "workflow_dispatch", 2), "inputs", 4)
if sorted(children(inputs, 6)) != ["publish", "sha", "version"]:
    err(f"release.yml: inputs must be version, sha, publish; got {children(inputs, 6)}")
pub = [s.strip() for s in block(inputs, "publish", 6)]
if "type: boolean" not in pub or "default: false" not in pub:
    err("release.yml: publish must be boolean and default to false (dry run)")
if [s.strip() for s in block(r, "permissions", 0)] != ["permissions: {}"]:
    err("release.yml: top-level permissions must be {}")
renv = "\n".join(block(r, "env", 0))
if not re.search(r'^\s*OWNER_ACTOR_ID:\s*"?[0-9]+"?\s*$', renv, re.M):
    err("release.yml: OWNER_ACTOR_ID must be a numeric actor id")
# The guard proves CI through test.yml's pull_request run on the PR head; both guard runs read
# these from the workflow env.
for need in ['REQUIRED_MAJOR: "1"', "CI_WORKFLOW: .github/workflows/test.yml",
             "contract (ubuntu-latest)", "contract (macos-latest)"]:
    if need not in renv:
        err(f"release.yml: workflow env needs {need}")
rj = block(r, "jobs", 0)
want = {
    # actions: read lets the guard read the test.yml run on the PR head (CI runs only on PRs).
    "verify": {"contents": "read", "checks": "read", "pull-requests": "read", "actions": "read"},
    "package": {"contents": "read"},
    # The draft job runs the guard again after the approval, so it needs the same reads.
    "draft": {"contents": "write", "id-token": "write", "attestations": "write",
              "checks": "read", "pull-requests": "read", "actions": "read"},
}
if sorted(children(rj, 2)) != sorted(want):
    err(f"release.yml: want jobs {sorted(want)}, got {children(rj, 2)}")
for jn, wp in want.items():
    got = perms(block(rj, jn, 2))
    if got != wp:
        err(f"release.yml/{jn}: permissions {got}, want {wp}")
v = "\n".join(block(rj, "verify", 2))
if "bash scripts/release_guard.sh" not in v:
    err("release.yml/verify: must run scripts/release_guard.sh")
for need in ["GITHUB_ACTOR_ID: ${{ github.actor_id }}", "VERSION: ${{ inputs.version }}",
             "SHA: ${{ inputs.sha }}", "GH_TOKEN: ${{ github.token }}"]:
    if need not in v:
        err(f"release.yml/verify: guard needs {need}")
pk = "\n".join(block(rj, "package", 2))
if "needs: verify" not in pk:
    err("release.yml/package: must need verify")
if "GH_TOKEN" in pk or "GITHUB_TOKEN" in pk or "git push" in pk:
    err("release.yml/package: no token and no push in the package job")
if "bash tests/contract.sh" not in pk:
    err("release.yml/package: must run the contract tests on the release commit")
d = block(rj, "draft", 2)
ds = "\n".join(d)
if "needs: [verify, package]" not in ds:
    err("release.yml/draft: must need verify and package")
if not any(s.strip() == "if: inputs.publish" for s in d):
    err("release.yml/draft: must run only if inputs.publish")
if not any(s.strip() == "environment: release" for s in d):
    err("release.yml/draft: must use environment release")
if "actions/attest-build-provenance@" not in ds:
    err("release.yml/draft: provenance attestation missing")
if not re.search(r'gh release create "\$TAG" .*--draft --target "\$SHA"', ds):
    err("release.yml/draft: release must be a draft targeting the verified SHA")
# After the approval and before anything is written: the guard again, the same tag, no release
# or draft for the tag yet; after creating: the draft targets the SHA.
g = ds.find("bash scripts/release_guard.sh")
writes_at = [i for i in (ds.find("actions/attest-build-provenance@"), ds.find("gh release create")) if i >= 0]
first_write = min(writes_at) if writes_at else -1
if g < 0:
    err("release.yml/draft: must run scripts/release_guard.sh again after the approval")
elif first_write >= 0 and g > first_write:
    err("release.yml/draft: the guard must run again before provenance and the release")
for need, why in [('test "$out" = "tag=$TAG"', "the guard must confirm the same tag as verify"),
                  ("/releases?per_page=100", "must refuse an existing release or draft for the tag"),
                  ('test "$target" = "$SHA"', "must check that the draft targets the verified SHA")]:
    if need not in ds:
        err(f"release.yml/draft: {why}")
for bad in ["gh release edit", "gh release delete", "--draft=false", "git push", "git tag", "refs/tags/v1"]:
    if bad in ds:
        err(f"release.yml/draft: {bad!r} not allowed (the owner publishes by hand; v1 stays frozen)")

# action.yml: user inputs reach scripts only through env; CLI version pinned; token is the
# caller's job token by default (never a secret of this repository).
a = read("action.yml").splitlines()
for rs in run_scripts(a):
    if BAD_IN_RUN.search(rs):
        err("action.yml: inputs must reach scripts through env, not inside run")
ver = [s.strip() for s in block(block(a, "inputs", 0), "version", 2)]
if not any(re.fullmatch(r"default:\s*[0-9]+\.[0-9]+\.[0-9]+", s) for s in ver):
    err("action.yml: the default CLI version must be pinned to X.Y.Z")
tok = [s.strip() for s in block(block(a, "inputs", 0), "token", 2)]
if "default: ${{ github.token }}" not in tok:
    err("action.yml: token must default to github.token")
if "secrets." in "\n".join(a):
    err("action.yml: must not reference secrets")
inst = read("scripts/install.sh")
if "checksum mismatch" not in inst or "--repo vulnfox-ai/cli" not in inst:
    err("scripts/install.sh: must download from vulnfox-ai/cli and check the SHA-256")

if errors:
    for e in errors:
        print("FAIL", e)
    sys.exit(1)
print(f"workflow_policy: {len(workflows)} workflows and action.yml ok")
