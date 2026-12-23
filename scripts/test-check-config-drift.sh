#!/bin/sh
# Unit tests for scripts/check-config-drift.py.

set -eu

REPO_ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
SCRIPT="$REPO_ROOT/scripts/check-config-drift.py"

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

setup_env() {
  base=$1
  rm -rf "$base"
  mkdir -p \
    "$base/repo/config" \
    "$base/repo/bots/leader/team" \
    "$base/repo/bots/leader/skills/sample-skill" \
    "$base/repo/automations" \
    "$base/home/.claude" \
    "$base/home/.orca/bots/new-bot/.claude" \
    "$base/home/.orca/bots/new-bot/team" \
    "$base/home/.orca/bots/new-bot/skills/sample-skill" \
    "$base/home/.orca/bots/reviewer/.claude"

  printf 'orca instructions\n' >"$base/repo/config/claude-orca.md"
  printf 'orca instructions\n' >"$base/home/.claude/orca.md"

  cat >"$base/repo/config/claude-settings.json" <<'EOF'
{
  "model": "opus",
  "permissions": {
    "deny": ["Bash(rm -rf *)"]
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

  # Live settings.json has extra env/statusLine and Orca hook entries (must NOT be flagged).
  cat >"$base/home/.claude/settings.json" <<'EOF'
{
  "env": {"LOCAL_ONLY": "1"},
  "statusLine": {"type": "command", "command": "orca"},
  "model": "opus",
  "permissions": {
    "deny": ["Bash(rm -rf *)", "Bash(extra *)"]
  },
  "hooks": {
    "SessionStart": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "orca-hook.sh",
            "timeout": 30
          }
        ]
      },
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

  cat >"$base/repo/config/bot-claude-settings.json.example" <<'EOF'
{
  "hooks": {
    "UserPromptSubmit": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "<ORCA_OPS_DIR>/bots/leader/team/poteto-context.sh"
          }
        ]
      }
    ]
  }
}
EOF

  sed "s|<ORCA_OPS_DIR>|$base/repo|g" "$base/repo/config/bot-claude-settings.json.example" \
    >"$base/home/.orca/bots/new-bot/.claude/settings.json"
  sed "s|<ORCA_OPS_DIR>|$base/repo|g" "$base/repo/config/bot-claude-settings.json.example" \
    >"$base/home/.orca/bots/reviewer/.claude/settings.json"

  printf '{"id": "leader-id", "name": "Leader"}\n' >"$base/home/.orca/bots/new-bot/bot.json"
  printf '{"id": "rev-id", "name": "Reviewer"}\n' >"$base/home/.orca/bots/reviewer/bot.json"

  printf '# Leader\nRule 1\n' >"$base/repo/bots/leader/SOUL.md"
  printf '# Leader\nRule 1\n' >"$base/home/.orca/bots/new-bot/SOUL.md"

  printf '#!/bin/sh\necho ok\n' >"$base/repo/bots/leader/team/poteto-context.sh"
  printf '#!/bin/sh\necho ok\n' >"$base/home/.orca/bots/new-bot/team/poteto-context.sh"
  # Non-.sh backup file in live team/ should not trigger script drift.
  printf 'backup\n' >"$base/home/.orca/bots/new-bot/team/merge-gate.sh.bak-20261125"

  printf '# sample-skill\n' >"$base/repo/bots/leader/skills/sample-skill/SKILL.md"
  printf '# sample-skill\n' >"$base/home/.orca/bots/new-bot/skills/sample-skill/SKILL.md"

  cat >"$base/repo/automations/daily-job.md" <<'EOF'
# テスト定期ジョブ

## 設定

- ID: `11111111-1111-1111-1111-111111111111`
- 有効: `true`
- スケジュール: 毎日 09:00（`Asia/Tokyo` / `FREQ=DAILY;BYHOUR=9;BYMINUTE=0`）
- GitHub イベント（`example/repo`）:
  - `github.pr_opened`（`from=me`）: PR を開いたとき
- 未実行時: `run_once_within_grace`（猶予 `720` 分）
- エージェント: `claude`
- 実行方式: `runsIn: new` / `resultsTo: chat` / `workspaceMode: existing`
- Precheck: タイムアウト `30s`、`python3 ~/bin/pre.py check`

## プロンプト

テスト
EOF

  cat >"$base/automations.json" <<EOF
{
  "ok": true,
  "result": {
    "automations": [
      {
        "id": "11111111-1111-1111-1111-111111111111",
        "name": "テスト定期ジョブ",
        "enabled": true,
        "timezone": "Asia/Tokyo",
        "rrule": "FREQ=DAILY;BYHOUR=9;BYMINUTE=0",
        "missedRunPolicy": "run_once_within_grace",
        "missedRunGraceMinutes": 720,
        "agentId": "claude",
        "workspaceMode": "existing",
        "bot": {
          "runsIn": "new",
          "resultsTo": "chat",
          "agentSetup": {"agent": "claude"}
        },
        "precheck": {
          "command": "python3 $base/home/bin/pre.py check",
          "timeoutSeconds": 30
        },
        "on": [
          {"source": "github", "event": "pr_opened", "fromOwner": true}
        ]
      },
      {
        "id": "99999999-9999-9999-9999-999999999999",
        "name": "単発リマインダー",
        "enabled": true,
        "rrule": null,
        "once": {"by": 1798243200000}
      }
    ]
  }
}
EOF
}

run_drift() {
  base=$1
  out=$2
  shift 2
  set +e
  python3 "$SCRIPT" \
    --repo-root "$base/repo" \
    --orca-ops-live-dir "$base/repo" \
    --home-dir "$base/home" \
    --automations-json "$base/automations.json" \
    "$@" >"$out"
  rc=$?
  set -e
  printf '%d' "$rc"
}

# 1. Clean baseline -> exit 1 with empty stdout; --verbose prints NO_DRIFT JSON.
setup_env "$tmpdir/case1"
rc=$(run_drift "$tmpdir/case1" "$tmpdir/out1.json")
assert_eq "$rc" "1" "Test 1a: clean baseline must exit 1"
if [ -s "$tmpdir/out1.json" ]; then
  fail "Test 1a: expected empty stdout when clean without --verbose"
fi

rc=$(run_drift "$tmpdir/case1" "$tmpdir/out1v.json" --verbose)
assert_eq "$rc" "1" "Test 1b: clean --verbose must still exit 1"
python3 - "$tmpdir/out1v.json" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data == {"status": "NO_DRIFT", "drifts": [], "errors": []}, data
PY

# 2. Drift across all 5 categories is detected and exits 0 with DRIFT JSON.
setup_env "$tmpdir/case2"
printf 'diverged orca instructions\n' >"$tmpdir/case2/home/.claude/orca.md"
cat >"$tmpdir/case2/home/.claude/settings.json" <<'EOF'
{
  "model": "sonnet",
  "permissions": {"deny": []},
  "hooks": {"SessionStart": []}
}
EOF
cat >"$tmpdir/case2/home/.orca/bots/reviewer/.claude/settings.json" <<'EOF'
{
  "hooks": {
    "UserPromptSubmit": [
      {
        "hooks": [
          {"type": "command", "command": "/old/path/poteto-context.sh"}
        ]
      }
    ]
  }
}
EOF
printf '# Leader\nChanged locally\n' >"$tmpdir/case2/home/.orca/bots/new-bot/SOUL.md"
printf '#!/bin/sh\necho changed\n' >"$tmpdir/case2/home/.orca/bots/new-bot/team/poteto-context.sh"
printf '#!/bin/sh\necho extra\n' >"$tmpdir/case2/home/.orca/bots/new-bot/team/extra.sh"
printf '# modified skill\n' >"$tmpdir/case2/home/.orca/bots/new-bot/skills/sample-skill/SKILL.md"
cat >"$tmpdir/case2/automations.json" <<EOF
{
  "ok": true,
  "result": {
    "automations": [
      {
        "id": "11111111-1111-1111-1111-111111111111",
        "name": "テスト定期ジョブ",
        "enabled": false,
        "timezone": "Asia/Tokyo",
        "rrule": "FREQ=DAILY;BYHOUR=10;BYMINUTE=0",
        "missedRunPolicy": "run_once_within_grace",
        "missedRunGraceMinutes": 720,
        "agentId": "claude",
        "workspaceMode": "existing",
        "bot": {"runsIn": "new", "resultsTo": "chat", "agentSetup": {"agent": "claude"}},
        "precheck": {"command": "python3 $tmpdir/case2/home/bin/pre.py check", "timeoutSeconds": 60},
        "on": []
      },
      {
        "id": "22222222-2222-2222-2222-222222222222",
        "name": "未記録ジョブ",
        "enabled": true,
        "rrule": "FREQ=WEEKLY;BYDAY=MO;BYHOUR=9;BYMINUTE=0"
      }
    ]
  }
}
EOF

rc=$(run_drift "$tmpdir/case2" "$tmpdir/out2.json")
assert_eq "$rc" "0" "Test 2: drift must exit 0"
python3 - "$tmpdir/out2.json" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["status"] == "DRIFT", data
assert data["errors"] == [], data
kinds = {d["kind"] for d in data["drifts"]}
expected_kinds = {
    "claude-orca-md",
    "claude-settings",
    "bot-claude-settings",
    "leader-soul",
    "leader-team-script",
    "leader-skill",
    "automation",
}
assert kinds == expected_kinds, f"expected {expected_kinds}, got {kinds}"
reasons = {(d["kind"], d.get("field"), d["reason"]) for d in data["drifts"]}
assert ("claude-settings", "model", "value_mismatch") in reasons, reasons
assert ("claude-settings", "permissions.deny", "missing_list_item") in reasons, reasons
assert ("bot-claude-settings", "hooks.UserPromptSubmit", "stale_hook_path") in reasons, reasons
assert ("leader-team-script", None, "extra_in_live") in reasons, reasons
assert ("automation", "enabled", "field_mismatch") in reasons, reasons
assert ("automation", "rrule", "field_mismatch") in reasons, reasons
assert ("automation", "precheck", "field_mismatch") in reasons, reasons
assert ("automation", "on", "field_mismatch") in reasons, reasons
assert ("automation", None, "missing_in_repo") in reasons, reasons
PY

# 3. Symlinked ~/.claude/settings.json is flagged as drift.
setup_env "$tmpdir/case3"
mv "$tmpdir/case3/home/.claude/settings.json" "$tmpdir/case3/home/.claude/settings.real.json"
ln -s "$tmpdir/case3/home/.claude/settings.real.json" "$tmpdir/case3/home/.claude/settings.json"
rc=$(run_drift "$tmpdir/case3" "$tmpdir/out3.json")
assert_eq "$rc" "0" "Test 3: symlinked settings.json must exit 0"
python3 - "$tmpdir/out3.json" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["status"] == "DRIFT", data
assert any(d["kind"] == "claude-settings" and d["reason"] == "symlink" for d in data["drifts"]), data
PY

# 4. Invalid JSON triggers ERROR status and exit 0 (precheck wakes agent on error).
setup_env "$tmpdir/case4"
printf '{broken json' >"$tmpdir/case4/home/.claude/settings.json"
rc=$(run_drift "$tmpdir/case4" "$tmpdir/out4.json")
assert_eq "$rc" "0" "Test 4: invalid JSON must exit 0 with ERROR"
python3 - "$tmpdir/out4.json" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["status"] == "ERROR", data
assert any("claude-settings" in e for e in data["errors"]), data
PY

# 5. Minimal PATH resolution via ORCA_CLI_COMMAND and fallback install paths.
setup_env "$tmpdir/case5"
mkdir -p "$tmpdir/case5/orca-bin"
cat >"$tmpdir/case5/orca-bin/orca" <<EOF
#!/bin/sh
cat "$tmpdir/case5/automations.json"
EOF
chmod +x "$tmpdir/case5/orca-bin/orca"

set +e
env -i \
  HOME="$tmpdir/case5/home" \
  PATH="/usr/bin:/bin:/usr/sbin:/sbin" \
  ORCA_CLI_COMMAND="$tmpdir/case5/orca-bin/orca" \
  "$(command -v python3)" "$SCRIPT" \
    --repo-root "$tmpdir/case5/repo" \
    --orca-ops-live-dir "$tmpdir/case5/repo" \
    --home-dir "$tmpdir/case5/home" \
    --verbose >"$tmpdir/out5a.json"
rc=$?
set -e
assert_eq "$rc" "1" "Test 5a: minimal PATH with ORCA_CLI_COMMAND should resolve orca and exit 1"
python3 - "$tmpdir/out5a.json" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data == {"status": "NO_DRIFT", "drifts": [], "errors": []}, data
PY

# 5b. Default fallback path resolution when ORCA_CLI_COMMAND is unset and PATH has no orca.
mkdir -p "$tmpdir/case5/home/.local/bin"
cp "$tmpdir/case5/orca-bin/orca" "$tmpdir/case5/home/.local/bin/orca"
chmod +x "$tmpdir/case5/home/.local/bin/orca"
python3 - "$SCRIPT" "$tmpdir/case5/home" <<'PY'
import importlib.util, os, sys
from pathlib import Path
sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("drift", sys.argv[1])
drift = importlib.util.module_from_spec(spec)
spec.loader.exec_module(drift)
old_path = os.environ.get("PATH")
old_cmd = os.environ.pop("ORCA_CLI_COMMAND", None)
try:
    os.environ["PATH"] = "/usr/bin:/bin"
    resolved = drift.resolve_orca_cli(Path(sys.argv[2]))
    assert os.path.isfile(resolved) and os.access(resolved, os.X_OK), resolved
finally:
    if old_path is not None:
        os.environ["PATH"] = old_path
    if old_cmd is not None:
        os.environ["ORCA_CLI_COMMAND"] = old_cmd
PY

printf 'OK: all check-config-drift tests passed.\n'
