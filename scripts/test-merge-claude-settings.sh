#!/bin/sh
# Unit tests for scripts/merge-claude-settings.py.

set -eu

REPO_ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
SCRIPT="$REPO_ROOT/scripts/merge-claude-settings.py"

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

cat >"$tmpdir/overlay.json" <<'EOF'
{
  "model": "opus",
  "language": "Japanese",
  "permissions": {
    "defaultMode": "auto",
    "deny": [
      "Bash(rm -rf *)",
      "Bash(wget *)"
    ]
  },
  "hooks": {
    "SessionStart": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "cat \"$HOME/.claude/orca.md\"",
            "timeout": 10
          }
        ]
      }
    ]
  }
}
EOF

cat >"$tmpdir/target.json" <<'EOF'
{
  "env": {
    "LOCAL_FLAG": "1"
  },
  "statusLine": {
    "type": "command",
    "command": "orca-statusline"
  },
  "model": "sonnet",
  "permissions": {
    "deny": [
      "Bash(rm -rf *)",
      "Bash(custom-deny *)"
    ]
  },
  "hooks": {
    "SessionStart": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "/bin/sh ~/.orca/agent-hooks/claude-hook.sh",
            "timeout": 30
          }
        ]
      }
    ],
    "Stop": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "/bin/sh ~/.orca/agent-hooks/claude-hook.sh",
            "timeout": 30
          }
        ]
      }
    ]
  }
}
EOF

BACKUP_DIR="$tmpdir/backups"

# 1. --check exits 1 before merge; --dry-run does not modify target or create backups.
set +e
python3 "$SCRIPT" --source "$tmpdir/overlay.json" --target "$tmpdir/target.json" --check >"$tmpdir/check1.out"
rc=$?
set -e
assert_eq "$rc" "1" "Test 1a: --check should exit 1 before merge"

before_hash=$(shasum "$tmpdir/target.json" | awk '{print $1}')
python3 "$SCRIPT" --source "$tmpdir/overlay.json" --target "$tmpdir/target.json" --backup-dir "$BACKUP_DIR" --dry-run >"$tmpdir/dry.out"
after_dry_hash=$(shasum "$tmpdir/target.json" | awk '{print $1}')
assert_eq "$after_dry_hash" "$before_hash" "Test 1b: --dry-run must not modify target"
if [ -d "$BACKUP_DIR" ]; then
  fail "Test 1b: --dry-run must not create backup directory"
fi
grep -Fq '+  "language": "Japanese"' "$tmpdir/dry.out" || fail "Test 1b: dry-run diff missing expected addition"

# 2. Apply merge: preserves env/statusLine/Orca hooks, unions arrays, creates backup with 0600.
python3 "$SCRIPT" --source "$tmpdir/overlay.json" --target "$tmpdir/target.json" --backup-dir "$BACKUP_DIR" >"$tmpdir/apply1.out"
grep -Fq 'UPDATED:' "$tmpdir/apply1.out" || fail "Test 2: expected UPDATED output"

python3 - "$tmpdir/target.json" "$BACKUP_DIR" <<'PY'
import json, os, stat, sys
from pathlib import Path

merged = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
assert merged["env"] == {"LOCAL_FLAG": "1"}, merged
assert merged["statusLine"]["command"] == "orca-statusline", merged
assert merged["model"] == "opus", merged
assert merged["language"] == "Japanese", merged
assert merged["permissions"]["defaultMode"] == "auto", merged
# Array set union: existing order kept, no duplicate rm -rf, new wget appended.
assert merged["permissions"]["deny"] == [
    "Bash(rm -rf *)",
    "Bash(custom-deny *)",
    "Bash(wget *)",
], merged["permissions"]["deny"]
# Orca hooks preserved alongside owner SessionStart hook.
ss = merged["hooks"]["SessionStart"]
assert len(ss) == 2, ss
assert ss[0]["hooks"][0]["command"] == "/bin/sh ~/.orca/agent-hooks/claude-hook.sh", ss
assert ss[1]["hooks"][0]["command"] == 'cat "$HOME/.claude/orca.md"', ss
assert len(merged["hooks"]["Stop"]) == 1, merged["hooks"]

backups = list(Path(sys.argv[2]).glob("target.*.json"))
assert len(backups) == 1, backups
mode = stat.S_IMODE(os.stat(backups[0]).st_mode)
assert mode == 0o600, oct(mode)
old_backup = json.loads(backups[0].read_text(encoding="utf-8"))
assert old_backup["model"] == "sonnet", old_backup
PY

# 3. Re-running merge is idempotent: NO_CHANGE, no extra backup, --check exits 0.
python3 "$SCRIPT" --source "$tmpdir/overlay.json" --target "$tmpdir/target.json" --check >"$tmpdir/check2.out"
python3 "$SCRIPT" --source "$tmpdir/overlay.json" --target "$tmpdir/target.json" --backup-dir "$BACKUP_DIR" >"$tmpdir/apply2.out"
grep -Fq 'NO_CHANGE:' "$tmpdir/apply2.out" || fail "Test 3: expected NO_CHANGE on second run"
backup_count=$(ls -1 "$BACKUP_DIR" | wc -l | tr -d ' ')
assert_eq "$backup_count" "1" "Test 3: idempotent run must not create extra backup"

# 4. Refuses symlink target.
ln -s "$tmpdir/target.json" "$tmpdir/link-settings.json"
set +e
python3 "$SCRIPT" --source "$tmpdir/overlay.json" --target "$tmpdir/link-settings.json" --backup-dir "$BACKUP_DIR" 2>"$tmpdir/sym.err"
rc=$?
set -e
assert_eq "$rc" "2" "Test 4: symlink target must fail with exit 2"
grep -Fq 'symlink' "$tmpdir/sym.err" || fail "Test 4: expected symlink error message"

# 5. Rejects forbidden overlay keys (env, headers, mcpServers, token) and URL query/userinfo.
AT='@'
for bad_case in \
  '{"env": {"FOO": "bar"}}' \
  '{"mcpServers": {"demo": {"url": "https://example.com"}}}' \
  '{"headers": {"X-Test": "1"}}' \
  '{"customToken": "abc"}' \
  '{"endpoint": "https://example.com/api?key=123"}' \
  "{\"endpoint\": \"https://user:pass${AT}example.com/api\"}"
do
  printf '%s\n' "$bad_case" >"$tmpdir/bad_overlay.json"
  set +e
  python3 "$SCRIPT" --source "$tmpdir/bad_overlay.json" --target "$tmpdir/target.json" --dry-run 2>"$tmpdir/bad.err"
  rc=$?
  set -e
  assert_eq "$rc" "2" "Test 5: bad overlay '$bad_case' must fail with exit 2"
done

# 6. Fresh creation when target does not exist yet.
python3 "$SCRIPT" --source "$tmpdir/overlay.json" --target "$tmpdir/fresh/settings.json" --backup-dir "$BACKUP_DIR" >"$tmpdir/fresh.out"
grep -Fq 'CREATED:' "$tmpdir/fresh.out" || fail "Test 6: expected CREATED output"
[ -f "$tmpdir/fresh/settings.json" ] || fail "Test 6: fresh target should be created"
[ ! -L "$tmpdir/fresh/settings.json" ] || fail "Test 6: fresh target must not be a symlink"

# 7. Real repository config/claude-settings.json validates cleanly.
python3 "$SCRIPT" --source "$REPO_ROOT/config/claude-settings.json" --target "$tmpdir/repo_fresh/settings.json" >/dev/null
python3 "$SCRIPT" --source "$REPO_ROOT/config/claude-settings.json" --target "$tmpdir/repo_fresh/settings.json" --check >/dev/null

printf 'OK: all merge-claude-settings tests passed.\n'
