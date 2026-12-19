#!/bin/sh
# End-to-end behavior tests for scripts/update-plugins.sh using fake CLIs and temp fixtures.

set -eu

REPO_ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
SCRIPT="$REPO_ROOT/scripts/update-plugins.sh"

tmpdir=$(mktemp -d)
trap 'rm -rf "$tmpdir"' EXIT INT TERM

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  exit 1
}

assert_eq() {
  actual=$1
  expected=$2
  msg=$3
  if [ "$actual" != "$expected" ]; then
    fail "$msg (expected '$expected', got '$actual')"
  fi
}

assert_contains() {
  file=$1
  needle=$2
  msg=$3
  if ! grep -Fq -- "$needle" "$file"; then
    printf '--- output (%s) ---\n' "$file" >&2
    cat "$file" >&2
    fail "$msg (missing '$needle')"
  fi
}

assert_not_contains() {
  file=$1
  needle=$2
  msg=$3
  if grep -Fq -- "$needle" "$file"; then
    printf '--- output (%s) ---\n' "$file" >&2
    cat "$file" >&2
    fail "$msg (unexpected '$needle')"
  fi
}

setup_case() {
  case_dir=$1
  mkdir -p \
    "$case_dir/bin" \
    "$case_dir/home/.claude/plugins/cache/ponytail/ponytail/1.0.0/skills/old-skill" \
    "$case_dir/home/.claude/plugins/cache/ponytail/ponytail/1.0.0/skills/keep-skill" \
    "$case_dir/home/.claude/plugins/cache/cursor-plugins/pstack/0.15.51/skills/poteto-mode" \
    "$case_dir/home/.gemini/config/plugins/ponytail/skills/old-skill" \
    "$case_dir/home/.gemini/config/plugins/ponytail/skills/keep-skill" \
    "$case_dir/home/.gemini/config/plugins/pstack/skills/poteto-mode" \
    "$case_dir/home/.agents" \
    "$case_dir/home/.orca/bots/helper/team" \
    "$case_dir/home/.claude/hooks" \
    "$case_dir/repo/bots/leader/team" \
    "$case_dir/repo/automations"

  printf '# old-skill\n' >"$case_dir/home/.claude/plugins/cache/ponytail/ponytail/1.0.0/skills/old-skill/SKILL.md"
  printf '# keep-skill\n' >"$case_dir/home/.claude/plugins/cache/ponytail/ponytail/1.0.0/skills/keep-skill/SKILL.md"
  printf '# poteto-mode\n' >"$case_dir/home/.claude/plugins/cache/cursor-plugins/pstack/0.15.51/skills/poteto-mode/SKILL.md"
  printf '# old-skill\n' >"$case_dir/home/.gemini/config/plugins/ponytail/skills/old-skill/SKILL.md"
  printf '# keep-skill\n' >"$case_dir/home/.gemini/config/plugins/ponytail/skills/keep-skill/SKILL.md"
  printf '# poteto-mode\n' >"$case_dir/home/.gemini/config/plugins/pstack/skills/poteto-mode/SKILL.md"

  cat >"$case_dir/home/.claude/plugins/installed_plugins.json" <<EOF
{
  "version": 2,
  "plugins": {
    "pstack@cursor-plugins": [
      {
        "scope": "user",
        "installPath": "$case_dir/home/.claude/plugins/cache/cursor-plugins/pstack/0.15.51",
        "version": "0.15.51",
        "gitCommitSha": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
      }
    ],
    "ponytail@ponytail": [
      {
        "scope": "user",
        "installPath": "$case_dir/home/.claude/plugins/cache/ponytail/ponytail/1.0.0",
        "version": "1.0.0",
        "gitCommitSha": "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
      }
    ]
  }
}
EOF

  printf 'ponytail@ponytail 1.0.0\npstack@cursor-plugins 0.15.51\n' >"$case_dir/claude.list"
  printf 'ponytail 1.0.0\npstack 0.15.51\n' >"$case_dir/agy.list"
  printf 'shoh13.ponytail-board 1.0.0\n' >"$case_dir/orca.list"

  cat >"$case_dir/bin/claude" <<'EOF'
#!/bin/sh
printf 'claude %s\n' "$*" >>"$FAKE_LOG"
if [ "$1" = "plugin" ] && [ "$2" = "list" ]; then
  cat "$CASE_DIR/claude.list"
  exit 0
fi
if [ "$1" = "plugin" ] && [ "$2" = "update" ] && [ "${3:-}" = "ponytail@ponytail" ] && [ "${FAKE_MUTATE_SKILL:-0}" = "1" ]; then
  mkdir -p "$CASE_DIR/home/.claude/plugins/cache/ponytail/ponytail/2.0.0/skills/new-skill"
  mkdir -p "$CASE_DIR/home/.claude/plugins/cache/ponytail/ponytail/2.0.0/skills/keep-skill"
  printf '# new-skill\n' >"$CASE_DIR/home/.claude/plugins/cache/ponytail/ponytail/2.0.0/skills/new-skill/SKILL.md"
  printf '# keep-skill\n' >"$CASE_DIR/home/.claude/plugins/cache/ponytail/ponytail/2.0.0/skills/keep-skill/SKILL.md"
  cat >"$CASE_DIR/home/.claude/plugins/installed_plugins.json" <<JSON
{
  "version": 2,
  "plugins": {
    "pstack@cursor-plugins": [
      {
        "scope": "user",
        "installPath": "$CASE_DIR/home/.claude/plugins/cache/cursor-plugins/pstack/0.15.51",
        "version": "0.15.51",
        "gitCommitSha": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
      }
    ],
    "ponytail@ponytail": [
      {
        "scope": "user",
        "installPath": "$CASE_DIR/home/.claude/plugins/cache/ponytail/ponytail/2.0.0",
        "version": "2.0.0",
        "gitCommitSha": "cccccccccccccccccccccccccccccccccccccccc"
      }
    ]
  }
}
JSON
  printf 'ponytail@ponytail 2.0.0\npstack@cursor-plugins 0.15.51\n' >"$CASE_DIR/claude.list"
  printf 'updated ponytail@ponytail to 2.0.0\n'
  exit 0
fi
exit 0
EOF

  cat >"$case_dir/bin/agy" <<'EOF'
#!/bin/sh
printf 'agy %s\n' "$*" >>"$FAKE_LOG"
if [ "$1" = "plugin" ] && [ "$2" = "list" ]; then
  cat "$CASE_DIR/agy.list"
  exit 0
fi
if [ "$1" = "plugin" ] && [ "$2" = "import" ] && [ "${FAKE_MUTATE_SKILL:-0}" = "1" ]; then
  rm -rf "$CASE_DIR/home/.gemini/config/plugins/ponytail/skills/old-skill"
  mkdir -p "$CASE_DIR/home/.gemini/config/plugins/ponytail/skills/new-skill"
  printf '# new-skill\n' >"$CASE_DIR/home/.gemini/config/plugins/ponytail/skills/new-skill/SKILL.md"
  printf 'ponytail 2.0.0\npstack 0.15.51\n' >"$CASE_DIR/agy.list"
  exit 0
fi
exit 0
EOF

  cat >"$case_dir/bin/orca" <<'EOF'
#!/bin/sh
printf 'orca %s\n' "$*" >>"$FAKE_LOG"
if [ "$1" = "plugin" ] && [ "$2" = "list" ]; then
  cat "$CASE_DIR/orca.list"
  exit 0
fi
if [ "$1" = "plugin" ] && [ "$2" = "update" ] && [ "${FAKE_ORCA_APPROVAL:-0}" = "1" ]; then
  printf 'approval_required: plugin requests new permissions\n' >&2
  exit 3
fi
exit 0
EOF

  cat >"$case_dir/bin/gh" <<'EOF'
#!/bin/sh
printf 'gh %s\n' "$*" >>"$FAKE_LOG"
if [ "${FAKE_GH_FAIL:-0}" = "1" ]; then
  printf 'HTTP 500: upstream API failure\n' >&2
  exit 1
fi
endpoint=${2:-}
case "$endpoint" in
  "repos/cursor/plugins/commits?path=pstack&per_page=1")
    case "${FAKE_PSTACK_MODE:-same}" in
      same)
        printf '[{"sha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","commit":{"message":"chore(pstack): current"}}]\n'
        ;;
      behind)
        printf '[{"sha":"9999999999999999999999999999999999999999","commit":{"message":"chore(pstack): older pstack commit"}}]\n'
        ;;
      available)
        printf '[{"sha":"dddddddddddddddddddddddddddddddddddddddd","commit":{"message":"feat(pstack): bump to 0.16.0\\n\\nDetails"}}]\n'
        ;;
    esac
    exit 0
    ;;
  "repos/cursor/plugins/compare/"*)
    case "${FAKE_PSTACK_MODE:-same}" in
      behind)
        printf '{"status":"behind","ahead_by":0,"behind_by":3,"commits":[],"files":[]}\n'
        ;;
      available)
        printf '{"status":"ahead","ahead_by":2,"behind_by":0,"commits":[{"sha":"11111112222222","commit":{"message":"fix(pstack): adjust hook\\n\\nbody"}},{"sha":"ddddddd3333333","commit":{"message":"feat(pstack): bump to 0.16.0"}}],"files":[{"filename":"pstack/plugin.json"},{"filename":"pstack/skills/poteto-mode/SKILL.md"},{"filename":"other-plugin/README.md"}]}\n'
        ;;
    esac
    exit 0
    ;;
  "repos/cursor/plugins/contents/pstack/plugin.json")
    # {"name":"pstack","version":"0.16.0"} base64-encoded
    printf '{"content":"eyJuYW1lIjoicHN0YWNrIiwidmVyc2lvbiI6IjAuMTYuMCJ9\\n"}\n'
    exit 0
    ;;
esac
printf 'unexpected gh api endpoint: %s\n' "$endpoint" >&2
exit 1
EOF

  chmod +x "$case_dir/bin/claude" "$case_dir/bin/agy" "$case_dir/bin/orca" "$case_dir/bin/gh"
}

run_case() {
  case_dir=$1
  out_file="$case_dir/run.out"
  rc=0
  env \
    PATH="$case_dir/bin:$PATH" \
    HOME="$case_dir/home" \
    ORCA_OPS_ROOT="$case_dir/repo" \
    CLAUDE_INSTALLED_PLUGINS="$case_dir/home/.claude/plugins/installed_plugins.json" \
    AGY_PLUGINS_DIR="$case_dir/home/.gemini/config/plugins" \
    CASE_DIR="$case_dir" \
    FAKE_LOG="$case_dir/fake.log" \
    FAKE_PSTACK_MODE="${FAKE_PSTACK_MODE:-same}" \
    FAKE_MUTATE_SKILL="${FAKE_MUTATE_SKILL:-0}" \
    FAKE_ORCA_APPROVAL="${FAKE_ORCA_APPROVAL:-0}" \
    FAKE_GH_FAIL="${FAKE_GH_FAIL:-0}" \
    "$SCRIPT" >"$out_file" 2>&1 || rc=$?
  printf '%d\n' "$rc"
}

# Case 1a: No updates, no vanished skills, pstack up to date (exact SHA match).
case1a="$tmpdir/case1a"
setup_case "$case1a"
rc=$(FAKE_PSTACK_MODE=same run_case "$case1a")
assert_eq "$rc" "0" "case1a exit code"
assert_contains "$case1a/run.out" "STATUS=NO_CHANGE" "case1a status"
assert_contains "$case1a/run.out" "CHANGED=no" "case1a changed"
assert_contains "$case1a/run.out" "PSTACK_UPDATE=none" "case1a pstack status"
assert_contains "$case1a/run.out" "VANISHED_SKILLS=none" "case1a vanished skills"
assert_contains "$case1a/run.out" "VANISHED_SKILLS_COUNT=0" "case1a vanished count"
assert_not_contains "$case1a/fake.log" "claude plugin update pstack@cursor-plugins" "case1a must not auto-update pstack"
assert_not_contains "$case1a/fake.log" "claude plugin marketplace update cursor-plugins" "case1a must not update cursor-plugins marketplace"
assert_contains "$case1a/fake.log" "claude plugin update mattpocock-skills@claude-plugins-official" "case1a updates mattpocock-skills"
assert_contains "$case1a/fake.log" "claude plugin update ponytail@ponytail" "case1a updates ponytail"
assert_contains "$case1a/fake.log" "agy plugin import claude --force" "case1a imports claude plugins to agy"
assert_contains "$case1a/fake.log" "orca plugin update shoh13.ponytail-board" "case1a updates orca plugin"
printf 'PASS: case1a (no change, exact pstack SHA, pstack not mutated)\n'

# Case 1b: No updates, pstack installed SHA is newer than latest pstack-touching commit (compare status=behind).
case1b="$tmpdir/case1b"
setup_case "$case1b"
rc=$(FAKE_PSTACK_MODE=behind run_case "$case1b")
assert_eq "$rc" "0" "case1b exit code"
assert_contains "$case1b/run.out" "STATUS=NO_CHANGE" "case1b status"
assert_contains "$case1b/run.out" "PSTACK_UPDATE=none" "case1b pstack status behind treated as none"
printf 'PASS: case1b (no change when compare status is behind)\n'

# Case 2: Plugin update removes/renames a skill referenced across SOUL.md, AGENTS.md, automations/, and hooks.
case2="$tmpdir/case2"
setup_case "$case2"
cat >"$case2/repo/bots/leader/SOUL.md" <<'EOF'
# Leader SOUL
Use old-skill for triage.
Do not confuse with old-skill-extra or my_old-skill.
EOF
mkdir -p "$case2/home/.orca/bots/leader-link"
ln -s "$case2/repo/bots/leader/SOUL.md" "$case2/home/.orca/bots/leader-link/SOUL.md"
cat >"$case2/home/.orca/bots/helper/SOUL.md" <<'EOF'
Invoke /old-skill when asked.
EOF
cat >"$case2/home/.agents/AGENTS.md" <<'EOF'
# Global agents
- Prefer `old-skill` over manual checks.
EOF
cat >"$case2/repo/automations/sample.md" <<'EOF'
Run old-skill daily.
EOF
cat >"$case2/repo/bots/leader/team/hook.sh" <<'EOF'
#!/bin/sh
echo "checking old-skill"
EOF
cat >"$case2/home/.claude/hooks/custom-hook.sh" <<'EOF'
#!/bin/sh
# guard for old-skill
EOF

rc=$(FAKE_PSTACK_MODE=same FAKE_MUTATE_SKILL=1 run_case "$case2")
assert_eq "$rc" "0" "case2 exit code"
assert_contains "$case2/run.out" "STATUS=UPDATED" "case2 status"
assert_contains "$case2/run.out" "VANISHED_SKILLS=old-skill" "case2 vanished skill name"
assert_contains "$case2/run.out" "VANISHED_SKILLS_COUNT=1" "case2 vanished count"
assert_contains "$case2/run.out" "VANISHED_SKILL_REF skill=old-skill $case2/repo/bots/leader/SOUL.md:2: Use old-skill for triage." "case2 leader SOUL match"
assert_contains "$case2/run.out" "VANISHED_SKILL_REF skill=old-skill $case2/home/.orca/bots/helper/SOUL.md:1: Invoke /old-skill when asked." "case2 helper SOUL match"
assert_contains "$case2/run.out" "VANISHED_SKILL_REF skill=old-skill $case2/home/.agents/AGENTS.md:2: - Prefer \`old-skill\` over manual checks." "case2 AGENTS.md match"
assert_contains "$case2/run.out" "VANISHED_SKILL_REF skill=old-skill $case2/repo/automations/sample.md:1: Run old-skill daily." "case2 automation match"
assert_contains "$case2/run.out" "VANISHED_SKILL_REF skill=old-skill $case2/repo/bots/leader/team/hook.sh:2: echo \"checking old-skill\"" "case2 leader team hook match"
assert_contains "$case2/run.out" "VANISHED_SKILL_REF skill=old-skill $case2/home/.claude/hooks/custom-hook.sh:2: # guard for old-skill" "case2 claude hook match"
assert_not_contains "$case2/run.out" "old-skill-extra" "case2 must not false-match old-skill-extra"
assert_not_contains "$case2/run.out" "my_old-skill" "case2 must not false-match my_old-skill"
assert_not_contains "$case2/run.out" "leader-link/SOUL.md" "case2 must deduplicate symlinked targets"
ref_count=$(grep -c '^VANISHED_SKILL_REF ' "$case2/run.out")
assert_eq "$ref_count" "6" "case2 exact vanished reference count"
printf 'PASS: case2 (vanished skill detected with exact file:line refs, boundary matching, symlink dedup)\n'

# Case 3: Upstream pstack has a new commit/version while other plugins have no change.
case3="$tmpdir/case3"
setup_case "$case3"
rc=$(FAKE_PSTACK_MODE=available run_case "$case3")
assert_eq "$rc" "0" "case3 exit code"
assert_contains "$case3/run.out" "STATUS=UPDATED" "case3 status"
assert_contains "$case3/run.out" "CHANGED=no" "case3 no automatic plugin list change"
assert_contains "$case3/run.out" "PSTACK_UPDATE=available" "case3 pstack available"
assert_contains "$case3/run.out" "PSTACK_INSTALLED_VERSION=0.15.51" "case3 installed version"
assert_contains "$case3/run.out" "PSTACK_UPSTREAM_VERSION=0.16.0" "case3 upstream version"
assert_contains "$case3/run.out" "PSTACK_INSTALLED_SHA=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" "case3 installed sha"
assert_contains "$case3/run.out" "PSTACK_UPSTREAM_SHA=dddddddddddddddddddddddddddddddddddddddd" "case3 upstream sha"
assert_contains "$case3/run.out" "fix(pstack): adjust hook" "case3 commit summary"
assert_contains "$case3/run.out" "feat(pstack): bump to 0.16.0" "case3 second commit summary"
assert_contains "$case3/run.out" "pstack/skills/poteto-mode/SKILL.md" "case3 pstack file summary"
assert_not_contains "$case3/run.out" "other-plugin/README.md" "case3 filters out non-pstack files"
assert_not_contains "$case3/fake.log" "claude plugin update pstack@cursor-plugins" "case3 must not auto-update pstack"
assert_not_contains "$case3/fake.log" "claude plugin marketplace update cursor-plugins" "case3 must not update cursor-plugins marketplace"
printf 'PASS: case3 (pstack upstream update reported without auto-updating)\n'

# Case 4: orca plugin update exits 3 (approval_required) -> FAILED, never passes --approve.
case4="$tmpdir/case4"
setup_case "$case4"
rc=$(FAKE_PSTACK_MODE=same FAKE_ORCA_APPROVAL=1 run_case "$case4")
assert_eq "$rc" "1" "case4 exit code"
assert_contains "$case4/run.out" "STATUS=FAILED" "case4 status"
assert_contains "$case4/run.out" "STEP exit=3 cmd=orca plugin update shoh13.ponytail-board" "case4 exit 3 recorded"
assert_contains "$case4/run.out" "approval_required" "case4 approval_required message preserved"
assert_not_contains "$case4/fake.log" "--approve" "case4 must never pass --approve"
printf 'PASS: case4 (orca approval_required fails safely without --approve)\n'

# Case 5: gh api fails during pstack check -> FAILED, PSTACK_UPDATE=error.
case5="$tmpdir/case5"
setup_case "$case5"
rc=$(FAKE_GH_FAIL=1 run_case "$case5")
assert_eq "$rc" "1" "case5 exit code"
assert_contains "$case5/run.out" "STATUS=FAILED" "case5 status"
assert_contains "$case5/run.out" "PSTACK_UPDATE=error" "case5 pstack error"
assert_contains "$case5/run.out" "FAILED_STEPS=1" "case5 failed steps"
printf 'PASS: case5 (gh api failure reports PSTACK_UPDATE=error and STATUS=FAILED)\n'

printf 'OK: all update-plugins.sh tests passed.\n'
