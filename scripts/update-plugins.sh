#!/bin/sh
# Update Claude, Antigravity, and Orca plugins (gating pstack on owner confirmation),
# detect vanished skills with reference lookup, and report exit codes and version diffs.

set -u

ORCA_OPS_ROOT=${ORCA_OPS_ROOT:-$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)}
CLAUDE_INSTALLED_PLUGINS=${CLAUDE_INSTALLED_PLUGINS:-$HOME/.claude/plugins/installed_plugins.json}
AGY_PLUGINS_DIR=${AGY_PLUGINS_DIR:-$HOME/.gemini/config/plugins}

tmpdir=$(mktemp -d)
trap 'rm -rf "$tmpdir"' EXIT INT TERM

failed=0
changed=0
pstack_update="none"
vanished_count=0
snapshot_ok=1

capture_list() {
  label=$1
  out_file=$2
  shift 2
  if "$@" >"$out_file" 2>&1; then
    rc=0
  else
    rc=$?
    failed=$((failed + 1))
  fi
  printf 'STEP exit=%d cmd=%s\n' "$rc" "$label"
  if [ "$rc" -ne 0 ]; then
    sed 's/^/  /' "$out_file"
  fi
}

run_step() {
  label=$1
  shift
  step_out="$tmpdir/step.out"
  if "$@" >"$step_out" 2>&1; then
    rc=0
  else
    rc=$?
    failed=$((failed + 1))
  fi
  printf 'STEP exit=%d cmd=%s\n' "$rc" "$label"
  if [ -s "$step_out" ]; then
    sed 's/^/  /' "$step_out"
  fi
}

snapshot_skills() {
  out_file=$1
  err_file="$tmpdir/snapshot.err"
  if python3 - "$CLAUDE_INSTALLED_PLUGINS" "$AGY_PLUGINS_DIR" "$out_file" 2>"$err_file" <<'PY'
import json
import os
import sys

installed_path, agy_dir, out_file = sys.argv[1], sys.argv[2], sys.argv[3]
roots = []

if os.path.isfile(installed_path):
    with open(installed_path, "r", encoding="utf-8") as f:
        data = json.load(f)
    plugins = data.get("plugins", {})
    if isinstance(plugins, dict):
        for entries in plugins.values():
            if not isinstance(entries, list):
                continue
            for entry in entries:
                if isinstance(entry, dict):
                    install_path = entry.get("installPath")
                    if isinstance(install_path, str) and os.path.isdir(install_path):
                        roots.append(install_path)

if os.path.isdir(agy_dir):
    roots.append(agy_dir)

skills = set()
for root_dir in roots:
    visited_dirs = set()
    for dirpath, dirnames, filenames in os.walk(root_dir, followlinks=True):
        real_dir = os.path.realpath(dirpath)
        if real_dir in visited_dirs:
            dirnames[:] = []
            continue
        visited_dirs.add(real_dir)
        if "SKILL.md" in filenames:
            name = os.path.basename(dirpath)
            if name:
                skills.add(name)

with open(out_file, "w", encoding="utf-8") as f:
    for name in sorted(skills):
        f.write(name + "\n")
PY
  then
    return 0
  else
    snapshot_ok=0
    failed=$((failed + 1))
    printf 'STEP exit=1 cmd=snapshot skills (%s)\n' "$out_file"
    if [ -s "$err_file" ]; then
      sed 's/^/  /' "$err_file"
    fi
    return 1
  fi
}

check_pstack_update() {
  out_file=$1
  if python3 - "$CLAUDE_INSTALLED_PLUGINS" >"$out_file" 2>&1 <<'PY'
import base64
import json
import os
import subprocess
import sys

installed_path = sys.argv[1]


def fail(msg):
    print("PSTACK_UPDATE=error")
    print(f"PSTACK_ERROR={msg}")
    sys.exit(1)


def gh_api(endpoint):
    try:
        res = subprocess.run(
            ["gh", "api", endpoint],
            capture_output=True,
            text=True,
        )
    except OSError as exc:
        fail(f"failed to run gh api {endpoint}: {exc}")
    if res.returncode != 0:
        detail = (res.stderr or res.stdout or "").strip().splitlines()
        summary = detail[0] if detail else f"exit {res.returncode}"
        fail(f"gh api {endpoint} failed: {summary}")
    try:
        return json.loads(res.stdout)
    except json.JSONDecodeError as exc:
        fail(f"invalid JSON from gh api {endpoint}: {exc}")


if not os.path.isfile(installed_path):
    fail(f"installed plugins file not found: {installed_path}")

try:
    with open(installed_path, "r", encoding="utf-8") as f:
        data = json.load(f)
except (OSError, json.JSONDecodeError) as exc:
    fail(f"failed to read {installed_path}: {exc}")

entries = data.get("plugins", {}).get("pstack@cursor-plugins")
if not isinstance(entries, list) or not entries or not isinstance(entries[0], dict):
    fail("pstack@cursor-plugins entry not found in installed_plugins.json")

entry = entries[0]
installed_version = str(entry.get("version") or "unknown")
installed_sha = str(entry.get("gitCommitSha") or "").strip()
if not installed_sha:
    fail("pstack@cursor-plugins entry missing gitCommitSha")

commits_resp = gh_api("repos/cursor/plugins/commits?path=pstack&per_page=1")
if not isinstance(commits_resp, list) or not commits_resp or not isinstance(commits_resp[0], dict):
    fail("unexpected commits response for cursor/plugins pstack")

latest_commit = commits_resp[0]
latest_sha = str(latest_commit.get("sha") or "").strip()
latest_subject = str((latest_commit.get("commit") or {}).get("message") or "").splitlines()
latest_subject_line = latest_subject[0] if latest_subject else ""
if not latest_sha:
    fail("missing sha in latest pstack commit")

if installed_sha == latest_sha:
    print("PSTACK_UPDATE=none")
    print(f"PSTACK_INSTALLED_VERSION={installed_version}")
    print(f"PSTACK_INSTALLED_SHA={installed_sha}")
    print(f"PSTACK_UPSTREAM_SHA={latest_sha}")
    sys.exit(0)

compare_resp = gh_api(f"repos/cursor/plugins/compare/{installed_sha}...{latest_sha}")
if not isinstance(compare_resp, dict):
    fail("unexpected compare response for cursor/plugins")

status = str(compare_resp.get("status") or "")
if status in ("behind", "identical"):
    print("PSTACK_UPDATE=none")
    print(f"PSTACK_INSTALLED_VERSION={installed_version}")
    print(f"PSTACK_INSTALLED_SHA={installed_sha}")
    print(f"PSTACK_UPSTREAM_SHA={latest_sha}")
    sys.exit(0)

plugin_json_resp = gh_api("repos/cursor/plugins/contents/pstack/plugin.json")
if not isinstance(plugin_json_resp, dict) or not isinstance(plugin_json_resp.get("content"), str):
    fail("unexpected contents response for pstack/plugin.json")

try:
    decoded = base64.b64decode(plugin_json_resp["content"]).decode("utf-8")
    upstream_meta = json.loads(decoded)
except (ValueError, UnicodeDecodeError, json.JSONDecodeError) as exc:
    fail(f"failed to decode pstack/plugin.json: {exc}")

upstream_version = str(upstream_meta.get("version") or "unknown")

commit_lines = []
for commit in compare_resp.get("commits") or []:
    if not isinstance(commit, dict):
        continue
    sha = str(commit.get("sha") or "")[:7]
    msg_lines = str((commit.get("commit") or {}).get("message") or "").splitlines()
    subject = msg_lines[0] if msg_lines else ""
    if sha or subject:
        commit_lines.append(f"{sha} {subject}".strip())

if not commit_lines and latest_subject_line:
    commit_lines.append(f"{latest_sha[:7]} {latest_subject_line}")

changed_files = []
for fobj in compare_resp.get("files") or []:
    if not isinstance(fobj, dict):
        continue
    fname = str(fobj.get("filename") or "")
    if fname.startswith("pstack/"):
        changed_files.append(fname)

print("PSTACK_UPDATE=available")
print(f"PSTACK_INSTALLED_VERSION={installed_version}")
print(f"PSTACK_UPSTREAM_VERSION={upstream_version}")
print(f"PSTACK_INSTALLED_SHA={installed_sha}")
print(f"PSTACK_UPSTREAM_SHA={latest_sha}")
if commit_lines:
    print("PSTACK_COMMITS:")
    for line in commit_lines[:20]:
        print(f"  - {line}")
    if len(commit_lines) > 20:
        print(f"  - ... (+{len(commit_lines) - 20} more)")
if changed_files:
    print("PSTACK_CHANGED_FILES:")
    for path in changed_files[:50]:
        print(f"  - {path}")
    if len(changed_files) > 50:
        print(f"  - ... (+{len(changed_files) - 50} more)")
PY
  then
    rc=0
  else
    rc=$?
    failed=$((failed + 1))
  fi
  printf 'STEP exit=%d cmd=check pstack upstream (read-only)\n' "$rc"
}

report_vanished_skills() {
  before_file=$1
  after_file=$2
  out_file=$3
  python3 - "$before_file" "$after_file" "$ORCA_OPS_ROOT" "$HOME" >"$out_file" <<'PY'
import glob
import os
import re
import sys

before_file, after_file, orca_ops_root, home_dir = sys.argv[1:5]

with open(before_file, "r", encoding="utf-8") as f:
    before = {line.strip() for line in f if line.strip()}
with open(after_file, "r", encoding="utf-8") as f:
    after = {line.strip() for line in f if line.strip()}

vanished = sorted(before - after)
if not vanished:
    print("VANISHED_SKILLS=none")
    print("VANISHED_SKILLS_COUNT=0")
    sys.exit(0)

print("VANISHED_SKILLS=" + ",".join(vanished))
print(f"VANISHED_SKILLS_COUNT={len(vanished)}")

candidates = [
    os.path.join(orca_ops_root, "bots", "leader", "SOUL.md"),
]
candidates.extend(sorted(glob.glob(os.path.join(home_dir, ".orca", "bots", "*", "SOUL.md"))))
candidates.append(os.path.join(home_dir, ".agents", "AGENTS.md"))
candidates.extend(sorted(glob.glob(os.path.join(orca_ops_root, "automations", "*.md"))))
candidates.extend(sorted(glob.glob(os.path.join(orca_ops_root, "bots", "leader", "team", "*"))))
candidates.extend(sorted(glob.glob(os.path.join(home_dir, ".orca", "bots", "*", "team", "*"))))
candidates.extend(sorted(glob.glob(os.path.join(home_dir, ".claude", "hooks", "*"))))

targets = []
seen_realpaths = set()
for path in candidates:
    if not os.path.isfile(path):
        continue
    real_path = os.path.realpath(path)
    if real_path in seen_realpaths:
        continue
    seen_realpaths.add(real_path)
    targets.append(path)

for skill in vanished:
    pattern = re.compile(r"(?<![A-Za-z0-9_-])" + re.escape(skill) + r"(?![A-Za-z0-9_-])")
    for path in targets:
        try:
            with open(path, "r", encoding="utf-8", errors="replace") as f:
                for lineno, line in enumerate(f, start=1):
                    if pattern.search(line):
                        print(f"VANISHED_SKILL_REF skill={skill} {path}:{lineno}: {line.rstrip()}")
        except OSError:
            continue
PY
}

capture_list "before: claude plugin list" "$tmpdir/claude.before" claude plugin list
capture_list "before: agy plugin list" "$tmpdir/agy.before" agy plugin list
capture_list "before: orca plugin list" "$tmpdir/orca.before" orca plugin list
snapshot_skills "$tmpdir/skills.before"

run_step "claude plugin marketplace update claude-plugins-official" \
  claude plugin marketplace update claude-plugins-official
run_step "claude plugin marketplace update ponytail" \
  claude plugin marketplace update ponytail
run_step "claude plugin update mattpocock-skills@claude-plugins-official" \
  claude plugin update mattpocock-skills@claude-plugins-official
run_step "claude plugin update ponytail@ponytail" \
  claude plugin update ponytail@ponytail
run_step "agy plugin import claude --force" \
  agy plugin import claude --force
run_step "orca plugin update shoh13.ponytail-board" \
  orca plugin update shoh13.ponytail-board

check_pstack_update "$tmpdir/pstack.out"

capture_list "after: claude plugin list" "$tmpdir/claude.after" claude plugin list
capture_list "after: agy plugin list" "$tmpdir/agy.after" agy plugin list
capture_list "after: orca plugin list" "$tmpdir/orca.after" orca plugin list
snapshot_skills "$tmpdir/skills.after"

claude_diff="$tmpdir/claude.diff"
agy_diff="$tmpdir/agy.diff"
orca_diff="$tmpdir/orca.diff"

if ! diff -u "$tmpdir/claude.before" "$tmpdir/claude.after" >"$claude_diff" 2>&1; then
  changed=1
fi
if ! diff -u "$tmpdir/agy.before" "$tmpdir/agy.after" >"$agy_diff" 2>&1; then
  changed=1
fi
if ! diff -u "$tmpdir/orca.before" "$tmpdir/orca.after" >"$orca_diff" 2>&1; then
  changed=1
fi

if [ -s "$claude_diff" ]; then
  printf 'DIFF claude plugin list:\n'
  cat "$claude_diff"
fi
if [ -s "$agy_diff" ]; then
  printf 'DIFF agy plugin list:\n'
  cat "$agy_diff"
fi
if [ -s "$orca_diff" ]; then
  printf 'DIFF orca plugin list:\n'
  cat "$orca_diff"
fi

if [ -s "$tmpdir/pstack.out" ]; then
  cat "$tmpdir/pstack.out"
  parsed_pstack=$(awk -F= '/^PSTACK_UPDATE=/{print $2; exit}' "$tmpdir/pstack.out")
  if [ -n "$parsed_pstack" ]; then
    pstack_update=$parsed_pstack
  else
    pstack_update="error"
  fi
fi

if [ "$snapshot_ok" -eq 1 ]; then
  if report_vanished_skills "$tmpdir/skills.before" "$tmpdir/skills.after" "$tmpdir/vanished.out"; then
    cat "$tmpdir/vanished.out"
    parsed_vanished=$(awk -F= '/^VANISHED_SKILLS_COUNT=/{print $2; exit}' "$tmpdir/vanished.out")
    if [ -n "$parsed_vanished" ]; then
      vanished_count=$parsed_vanished
    fi
  else
    failed=$((failed + 1))
    printf 'VANISHED_SKILLS=error\n'
    printf 'VANISHED_SKILLS_COUNT=0\n'
  fi
else
  printf 'VANISHED_SKILLS=error\n'
  printf 'VANISHED_SKILLS_COUNT=0\n'
fi

if [ "$failed" -gt 0 ]; then
  status="FAILED"
elif [ "$changed" -gt 0 ] || [ "$vanished_count" -gt 0 ] || [ "$pstack_update" = "available" ]; then
  status="UPDATED"
else
  status="NO_CHANGE"
fi

if [ "$changed" -gt 0 ]; then
  changed_str="yes"
else
  changed_str="no"
fi

printf 'STATUS=%s\n' "$status"
printf 'CHANGED=%s\n' "$changed_str"
printf 'FAILED_STEPS=%d\n' "$failed"

[ "$failed" -eq 0 ]
