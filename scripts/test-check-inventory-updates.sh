#!/bin/sh
# End-to-end behavior tests for scripts/check-inventory-updates.py.

set -eu

REPO_ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
SCRIPT="$REPO_ROOT/scripts/check-inventory-updates.py"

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

# Build synthetic fixtures for Claude plugins, global skills, and Orca plugins.
mkdir -p "$tmpdir/skills/demo-skill" "$tmpdir/skills/pinned-skill" "$tmpdir/skills/behind-skill"
mkdir -p "$tmpdir/marketplaces/ext-mkt/.claude-plugin"

cat >"$tmpdir/marketplaces/ext-mkt/.claude-plugin/marketplace.json" <<'EOF'
{
  "name": "ext-mkt",
  "plugins": [
    {
      "name": "ext-plugin",
      "source": {
        "source": "url",
        "url": "https://github.com/example/ext-plugin.git"
      }
    }
  ]
}
EOF

cat >"$tmpdir/installed_plugins.json" <<'EOF'
{
  "version": 2,
  "plugins": {
    "subpath-plugin@main-mkt": [
      {
        "scope": "user",
        "version": "1.0.0",
        "gitCommitSha": "1111111111111111111111111111111111111111",
        "entryDeclarations": {
          "strict": true,
          "relativeSource": "./plugins/subpath"
        }
      }
    ],
    "ext-plugin@ext-mkt": [
      {
        "scope": "user",
        "version": "2.0.0",
        "gitCommitSha": "2222222222222222222222222222222222222222"
      }
    ]
  }
}
EOF

cat >"$tmpdir/settings.json" <<'EOF'
{
  "extraKnownMarketplaces": {
    "main-mkt": {
      "source": {
        "source": "github",
        "repo": "example/main-mkt"
      }
    }
  }
}
EOF

cat >"$tmpdir/known_marketplaces.json" <<EOF
{
  "ext-mkt": {
    "source": {
      "source": "github",
      "repo": "example/ext-mkt"
    },
    "installLocation": "$tmpdir/marketplaces/ext-mkt"
  }
}
EOF

cat >"$tmpdir/skill-lock.json" <<'EOF'
{
  "version": 3,
  "skills": {
    "demo-skill": {
      "commit": "3333333333333333333333333333333333333333",
      "skillPath": "skills/demo-skill/SKILL.md",
      "source": "example/demo-skills",
      "sourceType": "github"
    },
    "absent-skill": {
      "commit": "4444444444444444444444444444444444444444",
      "skillPath": "skills/absent-skill/SKILL.md",
      "source": "example/absent-skills",
      "sourceType": "github"
    },
    "pinned-skill": {
      "commit": "5555555555555555555555555555555555555555",
      "ref": "v1.0.0",
      "skillPath": "skills/pinned-skill/SKILL.md",
      "source": "example/pinned-skills",
      "sourceType": "github"
    },
    "behind-skill": {
      "commit": "6666666666666666666666666666666666666666",
      "skillPath": "skills/behind-skill/SKILL.md",
      "source": "example/behind-skills",
      "sourceType": "github"
    }
  }
}
EOF

cat >"$tmpdir/orca_plugins.json" <<'EOF'
{
  "ok": true,
  "result": {
    "plugins": [
      {
        "pluginKey": "example.bundled",
        "version": "1.0.0",
        "bundled": true,
        "source": {
          "kind": "bundled",
          "resolvedCommit": null
        }
      },
      {
        "pluginKey": "example.orca-ext",
        "version": "0.2.0",
        "bundled": false,
        "source": {
          "kind": "marketplace",
          "url": "https://github.com/example/orca-ext.git",
          "path": "plugins/ext",
          "resolvedCommit": "7777777777777777777777777777777777777777"
        }
      }
    ]
  }
}
EOF

cat >"$tmpdir/upstream_v1.json" <<'EOF'
{
  "example/main-mkt:plugins/subpath": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
  "example/ext-plugin": "2222222222222222222222222222222222222222",
  "example/demo-skills:skills/demo-skill": "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
  "example/pinned-skills@v1.0.0:skills/pinned-skill": "5555555555555555555555555555555555555555",
  "example/behind-skills:skills/behind-skill": {
    "sha": "0000000000000000000000000000000000000001",
    "compareStatus": "behind"
  },
  "example/orca-ext:plugins/ext": "cccccccccccccccccccccccccccccccccccccccc"
}
EOF

STATE="$tmpdir/state/reported.json"

run_check() {
  fixture=$1
  out_file=$2
  shift 2
  set +e
  python3 "$SCRIPT" check \
    --state-file "$STATE" \
    --claude-plugins "$tmpdir/installed_plugins.json" \
    --claude-settings "$tmpdir/settings.json" \
    --claude-marketplaces "$tmpdir/known_marketplaces.json" \
    --skill-lock "$tmpdir/skill-lock.json" \
    --skills-dir "$tmpdir/skills" \
    --orca-plugins-json "$tmpdir/orca_plugins.json" \
    --upstream-fixture "$fixture" \
    "$@" >"$out_file"
  rc=$?
  set -e
  printf '%d' "$rc"
}

# 1. Unreported updates -> exit 0 + JSON contains exactly the 3 updated items.
rc=$(run_check "$tmpdir/upstream_v1.json" "$tmpdir/out1.json")
assert_eq "$rc" "0" "Test 1: unreported updates should exit 0"
python3 - "$tmpdir/out1.json" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["status"] == "UPDATES", data
assert data["errors"] == [], data
keys = sorted(item["key"] for item in data["updates"])
expected = [
    "claude-plugin:subpath-plugin@main-mkt",
    "orca-plugin:example.orca-ext",
    "skill:demo-skill",
]
assert keys == expected, f"Expected {expected}, got {keys}"
PY

# 2. Mark reported via --from-json -, then re-check -> exit 1 with empty stdout.
python3 "$SCRIPT" mark --state-file "$STATE" --from-json - <"$tmpdir/out1.json"

rc=$(run_check "$tmpdir/upstream_v1.json" "$tmpdir/out2.json")
assert_eq "$rc" "1" "Test 2: already-reported updates should exit 1"
if [ -s "$tmpdir/out2.json" ]; then
  fail "Test 2: expected empty stdout on exit 1 without --verbose"
fi

rc=$(run_check "$tmpdir/upstream_v1.json" "$tmpdir/out2v.json" --verbose)
assert_eq "$rc" "1" "Test 2b: --verbose with no updates should still exit 1"
python3 - "$tmpdir/out2v.json" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data == {"status": "NO_UPDATES", "updates": [], "vanishedSkills": [], "errors": []}, data
PY

# 3. Newer upstream version after mark -> exit 0 with only the newly updated item.
cat >"$tmpdir/upstream_v2.json" <<'EOF'
{
  "example/main-mkt:plugins/subpath": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
  "example/ext-plugin": "2222222222222222222222222222222222222222",
  "example/demo-skills:skills/demo-skill": "dddddddddddddddddddddddddddddddddddddddd",
  "example/pinned-skills@v1.0.0:skills/pinned-skill": "5555555555555555555555555555555555555555",
  "example/behind-skills:skills/behind-skill": {
    "sha": "0000000000000000000000000000000000000001",
    "compareStatus": "behind"
  },
  "example/orca-ext:plugins/ext": "cccccccccccccccccccccccccccccccccccccccc"
}
EOF

rc=$(run_check "$tmpdir/upstream_v2.json" "$tmpdir/out3.json")
assert_eq "$rc" "0" "Test 3: newer upstream version should exit 0"
python3 - "$tmpdir/out3.json" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["status"] == "UPDATES", data
assert len(data["updates"]) == 1, data
assert data["updates"][0]["key"] == "skill:demo-skill", data
assert data["updates"][0]["latest"] == "dddddddddddddddddddddddddddddddddddddddd", data
PY

# Mark via positional KEY=LATEST pair and verify exit 1 again.
python3 "$SCRIPT" mark --state-file "$STATE" \
  "skill:demo-skill=dddddddddddddddddddddddddddddddddddddddd"
rc=$(run_check "$tmpdir/upstream_v2.json" "$tmpdir/out3b.json")
assert_eq "$rc" "1" "Test 3b: re-check after positional mark should exit 1"

# 4a. Upstream fetch error -> records lastError in state file and exits 0 with status ERROR.
cat >"$tmpdir/upstream_err.json" <<'EOF'
{
  "example/main-mkt:plugins/subpath": {"error": "API rate limit exceeded"},
  "example/ext-plugin": "2222222222222222222222222222222222222222",
  "example/demo-skills:skills/demo-skill": "dddddddddddddddddddddddddddddddddddddddd",
  "example/pinned-skills@v1.0.0:skills/pinned-skill": "5555555555555555555555555555555555555555",
  "example/behind-skills:skills/behind-skill": {
    "sha": "0000000000000000000000000000000000000001",
    "compareStatus": "behind"
  },
  "example/orca-ext:plugins/ext": "cccccccccccccccccccccccccccccccccccccccc"
}
EOF

rc=$(run_check "$tmpdir/upstream_err.json" "$tmpdir/out4a.json")
assert_eq "$rc" "0" "Test 4a: fetch failure must exit 0 to wake agent"
python3 - "$tmpdir/out4a.json" "$STATE" <<'PY'
import json, sys
out = json.load(open(sys.argv[1], encoding="utf-8"))
state = json.load(open(sys.argv[2], encoding="utf-8"))
assert out["status"] == "ERROR", out
assert any("API rate limit exceeded" in e for e in out["errors"]), out
assert state["lastError"] is not None, state
assert state["lastError"]["at"].endswith("Z"), state
assert state["lastError"]["errors"] == out["errors"], state
PY

# 4b. Invalid JSON input -> records lastError and exits 0 with status ERROR.
printf '{invalid json' >"$tmpdir/bad_plugins.json"
set +e
python3 "$SCRIPT" check \
  --state-file "$STATE" \
  --claude-plugins "$tmpdir/bad_plugins.json" \
  --claude-settings "$tmpdir/settings.json" \
  --claude-marketplaces "$tmpdir/known_marketplaces.json" \
  --skill-lock "$tmpdir/skill-lock.json" \
  --skills-dir "$tmpdir/skills" \
  --orca-plugins-json "$tmpdir/orca_plugins.json" \
  --upstream-fixture "$tmpdir/upstream_v2.json" >"$tmpdir/out4b.json"
rc=$?
set -e
assert_eq "$rc" "0" "Test 4b: invalid JSON must exit 0 with ERROR"
python3 - "$tmpdir/out4b.json" "$STATE" <<'PY'
import json, sys
out = json.load(open(sys.argv[1], encoding="utf-8"))
state = json.load(open(sys.argv[2], encoding="utf-8"))
assert out["status"] == "ERROR", out
assert any("claude-plugins" in e for e in out["errors"]), out
assert state["lastError"]["errors"] == out["errors"], state
PY

# 4c. Unexpected top-level exception (missing fixture path) -> records lastError and exits 0.
set +e
python3 "$SCRIPT" check \
  --state-file "$STATE" \
  --upstream-fixture "$tmpdir/does-not-exist.json" >"$tmpdir/out4c.json"
rc=$?
set -e
assert_eq "$rc" "0" "Test 4c: top-level exception must exit 0 with ERROR"
python3 - "$tmpdir/out4c.json" "$STATE" <<'PY'
import json, sys
out = json.load(open(sys.argv[1], encoding="utf-8"))
state = json.load(open(sys.argv[2], encoding="utf-8"))
assert out["status"] == "ERROR", out
assert any("FileNotFoundError" in e for e in out["errors"]), out
assert state["lastError"]["errors"] == out["errors"], state
PY

# 4d. Failing gh command in PATH (without --upstream-fixture) -> records lastError and exits 0.
mkdir -p "$tmpdir/fakebin"
cat >"$tmpdir/fakebin/gh" <<'EOF'
#!/bin/sh
echo "gh: authentication failed" >&2
exit 1
EOF
chmod +x "$tmpdir/fakebin/gh"

set +e
PATH="$tmpdir/fakebin:$PATH" python3 "$SCRIPT" check \
  --state-file "$STATE" \
  --claude-plugins "$tmpdir/installed_plugins.json" \
  --claude-settings "$tmpdir/settings.json" \
  --claude-marketplaces "$tmpdir/known_marketplaces.json" \
  --skill-lock "$tmpdir/skill-lock.json" \
  --skills-dir "$tmpdir/skills" \
  --orca-plugins-json "$tmpdir/orca_plugins.json" >"$tmpdir/out4d.json"
rc=$?
set -e
assert_eq "$rc" "0" "Test 4d: failing gh CLI must exit 0 with ERROR"
python3 - "$tmpdir/out4d.json" "$STATE" <<'PY'
import json, sys
out = json.load(open(sys.argv[1], encoding="utf-8"))
state = json.load(open(sys.argv[2], encoding="utf-8"))
assert out["status"] == "ERROR", out
assert any("authentication failed" in e for e in out["errors"]), out
assert state["lastError"]["errors"] == out["errors"], state
PY

# 4e. Recovery after error clears lastError and exits 1 when no unreported updates remain.
rc=$(run_check "$tmpdir/upstream_v2.json" "$tmpdir/out4e.json")
assert_eq "$rc" "1" "Test 4e: clean recovery with no updates should exit 1"
python3 - "$STATE" <<'PY'
import json, sys
state = json.load(open(sys.argv[1], encoding="utf-8"))
assert state["lastError"] is None, state
PY

# 5. Version helpers: numeric semver order, non X.Y.Z tags skipped.
python3 - "$SCRIPT" <<'PY'
import importlib.util, sys
sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("inv", sys.argv[1])
inv = importlib.util.module_from_spec(spec)
sys.modules["inv"] = inv
spec.loader.exec_module(inv)
assert inv.latest_version(["0.9.0", "0.10.0", "1.0.0-rc1", "junk"]) == "0.10.0"
assert inv.latest_version(["junk"]) is None
assert inv.is_newer_version("0.10.0", "0.9.0")
assert not inv.is_newer_version("0.9.0", "0.10.0")
assert not inv.is_newer_version("0.1.0", "0.1.0")
PY

# 6. Community-mirror Orca plugins compare lowercase mirror tags, not branch commits.
#    A marketplace plugin served from its author repo keeps commit comparison.
printf '{"plugins": {}}' >"$tmpdir/no_plugins.json"
printf '{"skills": {}}' >"$tmpdir/no_skills.json"
cat >"$tmpdir/mirror_plugins.json" <<'EOF'
{
  "ok": true,
  "result": {
    "plugins": [
      {
        "pluginKey": "author.mirrored",
        "version": "0.9.0",
        "bundled": false,
        "source": {
          "kind": "marketplace",
          "url": "https://github.com/stablyai/orca-community-mirror.git",
          "authorRepository": "https://github.com/Author/Orca-Mirrored",
          "resolvedCommit": "8888888888888888888888888888888888888888"
        }
      },
      {
        "pluginKey": "author.direct",
        "version": "1.0.0",
        "bundled": false,
        "source": {
          "kind": "marketplace",
          "url": "https://github.com/author/orca-direct",
          "authorRepository": "https://github.com/author/orca-direct",
          "ref": "v1.0.0",
          "resolvedCommit": "9999999999999999999999999999999999999999"
        }
      }
    ]
  }
}
EOF

MIRROR_STATE="$tmpdir/mirror-state.json"

run_mirror_check() {
  out_file=$1
  shift
  set +e
  PATH="$tmpdir/tagbin:$PATH" python3 "$SCRIPT" check \
    --state-file "$MIRROR_STATE" \
    --claude-plugins "$tmpdir/no_plugins.json" \
    --claude-settings "$tmpdir/settings.json" \
    --claude-marketplaces "$tmpdir/known_marketplaces.json" \
    --skill-lock "$tmpdir/no_skills.json" \
    --skills-dir "$tmpdir/skills" \
    --orca-plugins-json "$tmpdir/mirror_plugins.json" \
    "$@" >"$out_file"
  rc=$?
  set -e
  printf '%d' "$rc"
}

# Fake gh: the mirror has lowercase tags only; the direct plugin's commit is unchanged.
mkdir -p "$tmpdir/tagbin"
cat >"$tmpdir/tagbin/gh" <<'EOF'
#!/bin/sh
case "$*" in
  *"repos/stablyai/orca-community-mirror/git/matching-refs/tags/author/orca-mirrored/ "*)
    printf '%s\n' \
      refs/tags/author/orca-mirrored/0.9.0 \
      refs/tags/author/orca-mirrored/0.10.0 \
      refs/tags/author/orca-mirrored/1.0.0-rc1
    ;;
  *"repos/author/orca-direct/commits?"*"sha=v1.0.0"*)
    echo '[{"sha": "9999999999999999999999999999999999999999"}]'
    ;;
  *) echo "gh: Not Found (HTTP 404)" >&2; exit 1 ;;
esac
EOF
chmod +x "$tmpdir/tagbin/gh"

# 6a. Live path picks the newest tag by semver and links the author repository.
rc=$(run_mirror_check "$tmpdir/out6a.json")
assert_eq "$rc" "0" "Test 6a: newer mirror tag should exit 0"
python3 - "$tmpdir/out6a.json" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["status"] == "UPDATES", data
assert data["errors"] == [], data
[item] = data["updates"]
assert item["key"] == "orca-plugin:author.mirrored", item
assert item["installed"] == "0.9.0", item
assert item["latest"] == "0.10.0", item
assert item["url"] == "https://github.com/author/orca-mirrored", item
PY

# 6b. After mark, the same tag is not reported again.
python3 "$SCRIPT" mark --state-file "$MIRROR_STATE" --from-json "$tmpdir/out6a.json"
rc=$(run_mirror_check "$tmpdir/out6b.json")
assert_eq "$rc" "1" "Test 6b: reported mirror tag should exit 1"

# 6c. Fixture mode: a version list keyed by plugin key; installed is newest -> no update.
rm -f "$MIRROR_STATE"
printf '{"orca-plugin:author.mirrored": ["0.1.0", "0.9.0"], "orca-plugin:author.direct": "9999999999999999999999999999999999999999"}' >"$tmpdir/mirror_fixture.json"
rc=$(run_mirror_check "$tmpdir/out6c.json" --upstream-fixture "$tmpdir/mirror_fixture.json")
assert_eq "$rc" "1" "Test 6c: installed newest mirror tag should exit 1"

# 7. Vanished skills detection and reference reporting (orthogonal to .skill-lock.json).
V_ROOT="$tmpdir/vanished"
mkdir -p \
  "$V_ROOT/home/.agents/skills/keep-skill" \
  "$V_ROOT/home/.agents/skills/vanish-global" \
  "$V_ROOT/home/.claude/plugins/cache/mkt/plug/1.0.0/skills/vanish-plugin" \
  "$V_ROOT/home/.claude/skills" \
  "$V_ROOT/home/.gemini/config/plugins" \
  "$V_ROOT/home/.gemini/config/skills" \
  "$V_ROOT/home/.claude/hooks" \
  "$V_ROOT/home/.orca/bots/helper/team" \
  "$V_ROOT/repo/bots/leader/team" \
  "$V_ROOT/repo/automations"

printf '# keep-skill\n' >"$V_ROOT/home/.agents/skills/keep-skill/SKILL.md"
printf '# vanish-global\n' >"$V_ROOT/home/.agents/skills/vanish-global/SKILL.md"
printf '# vanish-plugin\n' >"$V_ROOT/home/.claude/plugins/cache/mkt/plug/1.0.0/skills/vanish-plugin/SKILL.md"

cat >"$V_ROOT/home/.claude/plugins/installed_plugins.json" <<EOF
{
  "version": 2,
  "plugins": {
    "plug@mkt": [
      {
        "scope": "user",
        "version": "1.0.0",
        "installPath": "$V_ROOT/home/.claude/plugins/cache/mkt/plug/1.0.0",
        "gitCommitSha": "1111111111111111111111111111111111111111"
      }
    ]
  }
}
EOF
printf '{}\n' >"$V_ROOT/home/.claude/settings.json"
printf '{}\n' >"$V_ROOT/home/.claude/plugins/known_marketplaces.json"
# Include a missing skill in .skill-lock.json that was never installed: must NOT trigger vanishedSkills.
cat >"$V_ROOT/home/.agents/.skill-lock.json" <<'EOF'
{
  "version": 3,
  "skills": {
    "never-installed-lock-entry": {
      "commit": "1111111111111111111111111111111111111111",
      "skillPath": "skills/never-installed-lock-entry/SKILL.md",
      "source": "example/repo",
      "sourceType": "github"
    }
  }
}
EOF
printf '{"ok": true, "result": {"plugins": []}}\n' >"$V_ROOT/orca_plugins.json"
printf '{}\n' >"$V_ROOT/upstream.json"

# Populate reference files across SOUL.md, AGENTS.md, automations/, and hook scripts.
printf '# Leader\nRun /vanish-global here.\nNot vanish-global-extra.\n' >"$V_ROOT/repo/bots/leader/SOUL.md"
printf '# Agents\nUse vanish-plugin daily.\n' >"$V_ROOT/home/.agents/AGENTS.md"
printf '# Auto\nCheck vanish-global weekly.\n' >"$V_ROOT/repo/automations/check.md"
printf '#!/bin/sh\n# calls vanish-plugin\n' >"$V_ROOT/home/.claude/hooks/my-hook.sh"
printf '#!/bin/sh\n# team ref vanish-global\n' >"$V_ROOT/repo/bots/leader/team/hook.sh"

V_STATE="$V_ROOT/state.json"

run_vanished_check() {
  out_file=$1
  shift
  set +e
  python3 "$SCRIPT" check \
    --state-file "$V_STATE" \
    --home-dir "$V_ROOT/home" \
    --orca-ops-dir "$V_ROOT/repo" \
    --orca-plugins-json "$V_ROOT/orca_plugins.json" \
    --upstream-fixture "$V_ROOT/upstream.json" \
    "$@" >"$out_file"
  rc=$?
  set -e
  printf '%d' "$rc"
}

# 7a. Bootstrap run records knownSkills and exits 1 (no false vanished alert, ignores .skill-lock mismatch).
rc=$(run_vanished_check "$tmpdir/out7a.json" --verbose)
assert_eq "$rc" "1" "Test 7a: bootstrap run should exit 1"
python3 - "$V_STATE" <<'PY'
import json, sys
st = json.load(open(sys.argv[1], encoding="utf-8"))
assert st["knownSkills"] == ["keep-skill", "vanish-global", "vanish-plugin"], st
PY

# 7b. Adding a new skill updates knownSkills silently without alert.
mkdir -p "$V_ROOT/home/.agents/skills/added-skill"
printf '# added-skill\n' >"$V_ROOT/home/.agents/skills/added-skill/SKILL.md"
rc=$(run_vanished_check "$tmpdir/out7b.json")
assert_eq "$rc" "1" "Test 7b: added skill should not alert"
python3 - "$V_STATE" <<'PY'
import json, sys
st = json.load(open(sys.argv[1], encoding="utf-8"))
assert "added-skill" in st["knownSkills"], st
PY

# 7c. Removing skills triggers exit 0 with exact file:line references (respecting word boundaries).
rm -rf "$V_ROOT/home/.agents/skills/vanish-global"
rm -rf "$V_ROOT/home/.claude/plugins/cache/mkt/plug/1.0.0/skills/vanish-plugin"

rc=$(run_vanished_check "$tmpdir/out7c.json")
assert_eq "$rc" "0" "Test 7c: vanished skills should exit 0"
python3 - "$tmpdir/out7c.json" "$V_ROOT" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
root = sys.argv[2]
assert data["status"] == "UPDATES", data
assert data["updates"] == [], data
assert data["errors"] == [], data
by_skill = {item["skill"]: item["references"] for item in data["vanishedSkills"]}
assert sorted(by_skill.keys()) == ["vanish-global", "vanish-plugin"], by_skill

vg_refs = [(r["file"], r["line"]) for r in by_skill["vanish-global"]]
assert (f"{root}/repo/bots/leader/SOUL.md", 2) in vg_refs, vg_refs
# Line 3 has vanish-global-extra, must NOT match due to word boundary.
assert (f"{root}/repo/bots/leader/SOUL.md", 3) not in vg_refs, vg_refs
assert (f"{root}/repo/automations/check.md", 2) in vg_refs, vg_refs
assert (f"{root}/repo/bots/leader/team/hook.sh", 2) in vg_refs, vg_refs

vp_refs = [(r["file"], r["line"]) for r in by_skill["vanish-plugin"]]
assert (f"{root}/home/.agents/AGENTS.md", 2) in vp_refs, vp_refs
assert (f"{root}/home/.claude/hooks/my-hook.sh", 2) in vp_refs, vp_refs
PY

# 7d. Re-running check before mark still reports vanished skills (precheck -> agent safe).
rc=$(run_vanished_check "$tmpdir/out7d.json")
assert_eq "$rc" "0" "Test 7d: unacknowledged vanished skills must persist across re-check"

# 7e. mark --ack-vanished acknowledges one skill, then mark --from-json acknowledges the rest.
python3 "$SCRIPT" mark --state-file "$V_STATE" --ack-vanished vanish-plugin
rc=$(run_vanished_check "$tmpdir/out7e1.json")
assert_eq "$rc" "0" "Test 7e1: remaining unacknowledged skill should still exit 0"
python3 - "$tmpdir/out7e1.json" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
assert [v["skill"] for v in data["vanishedSkills"]] == ["vanish-global"], data
PY

python3 "$SCRIPT" mark --state-file "$V_STATE" --from-json - <"$tmpdir/out7e1.json"
rc=$(run_vanished_check "$tmpdir/out7e2.json")
assert_eq "$rc" "1" "Test 7e2: after acknowledging all vanished skills, check should exit 1"
python3 - "$V_STATE" <<'PY'
import json, sys
st = json.load(open(sys.argv[1], encoding="utf-8"))
assert st["knownSkills"] == ["added-skill", "keep-skill"], st
PY

printf 'OK: all check-inventory-updates tests passed.\n'
