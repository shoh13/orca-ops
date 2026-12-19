#!/usr/bin/env bash
set -euo pipefail

# Sync upstream pstack (shared with Claude Code marketplace) and check whether
# Antigravity's thin adapter files need updates.

MARKETPLACE_DIR="${PSTACK_MARKETPLACE_DIR:-$HOME/.claude/plugins/marketplaces/cursor-plugins}"
PSTACK_DIR="$MARKETPLACE_DIR/pstack"
STATE_DIR="${PSTACK_STATE_DIR:-$HOME/.gemini/config/scripts}"
STATE_FILE="$STATE_DIR/.pstack-sync-state.json"
SNAPSHOT_DIR="$STATE_DIR/.pstack-last-synced"
ADAPTER_RULE="$HOME/.gemini/config/rules/pstack-antigravity.md"
ADAPTER_AGENT="$HOME/.gemini/config/agents/poteto-agent.md"
PLUGINS_JSON="$HOME/.gemini/config/plugins.json"

DO_UPDATE=1
DO_SMOKE="auto"   # auto | always | never
MARK_SYNCED=0

usage() {
  cat <<'EOF'
Usage: pstack-sync-check.sh [options]
  --no-update     Skip `claude plugin marketplace update` and `claude plugin update`
  --smoke         Force running the Antigravity CLI smoke test even on NO_CHANGE
  --no-smoke      Skip the Antigravity CLI smoke test
  --mark-synced   Record current upstream hashes/snapshots as synced (use after updating adapter files)
  -h, --help      Show this help
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --no-update) DO_UPDATE=0 ;;
    --smoke) DO_SMOKE="always" ;;
    --no-smoke) DO_SMOKE="never" ;;
    --mark-synced) MARK_SYNCED=1 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done

for cmd in jq shasum git agy; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "ERROR: required command not found: $cmd" >&2
    exit 1
  fi
done

if [ "$DO_UPDATE" -eq 1 ]; then
  if ! command -v claude >/dev/null 2>&1; then
    echo "ERROR: claude command not found (pass --no-update to inspect only)" >&2
    exit 1
  fi
  echo "Updating cursor-plugins marketplace and pstack plugin..."
  claude plugin marketplace update cursor-plugins
  claude plugin update pstack@cursor-plugins || true
fi

if [ ! -d "$PSTACK_DIR" ] || [ ! -f "$PSTACK_DIR/plugin.json" ]; then
  echo "ERROR: upstream pstack not found at $PSTACK_DIR" >&2
  exit 1
fi

for f in "$PLUGINS_JSON" "$ADAPTER_RULE" "$ADAPTER_AGENT"; do
  if [ ! -f "$f" ]; then
    echo "ERROR: Antigravity adapter file missing: $f" >&2
    exit 1
  fi
done

CURRENT_COMMIT="$(git -C "$MARKETPLACE_DIR" rev-parse HEAD)"
CURRENT_VERSION="$(jq -r '.version // "unknown"' "$PSTACK_DIR/plugin.json")"
HARNESS_FILE="$PSTACK_DIR/docs/harness/claude-code.md"
if [ -f "$HARNESS_FILE" ]; then
  CURRENT_HARNESS_SHA="$(shasum -a 256 "$HARNESS_FILE" | awk '{print $1}')"
else
  CURRENT_HARNESS_SHA="MISSING"
fi

# Build sorted JSON object of agents/*.md -> sha256
AGENTS_JSON="{}"
if [ -d "$PSTACK_DIR/agents" ]; then
  while IFS= read -r agent_path; do
    [ -z "$agent_path" ] && continue
    agent_name="$(basename "$agent_path")"
    agent_sha="$(shasum -a 256 "$agent_path" | awk '{print $1}')"
    AGENTS_JSON="$(jq -c --arg k "$agent_name" --arg v "$agent_sha" '. + {($k): $v}' <<<"$AGENTS_JSON")"
  done < <(find "$PSTACK_DIR/agents" -maxdepth 1 -type f -name '*.md' | sort)
fi

# Run `agy plugin validate --json` (stderr stripped because known poteto-agent error prints non-JSON to stderr)
VALIDATE_RAW="$(agy plugin validate --json "$PSTACK_DIR" 2>/dev/null || true)"
if ! jq -e . >/dev/null 2>&1 <<<"$VALIDATE_RAW"; then
  echo "ERROR: failed to parse JSON from agy plugin validate" >&2
  exit 1
fi

UNEXPECTED_FINDINGS="$(jq -c '
  [(.findings // [])[]
   | select(.severity == "error" or .severity == "warning")
   | select((.file == "agents/poteto-agent.md" and (.message | contains("Invalid model tier"))) | not)
  ]' <<<"$VALIDATE_RAW")"
UNEXPECTED_COUNT="$(jq 'length' <<<"$UNEXPECTED_FINDINGS")"

POTETO_AGENT_SKIPPED="$(jq -r '
  [(.findings // [])[]
   | select(.file == "agents/poteto-agent.md" and .severity == "error" and (.message | contains("Invalid model tier")))
  ] | length > 0' <<<"$VALIDATE_RAW")"

SKILLS_COUNT="$(jq -r '.components.skills // 0' <<<"$VALIDATE_RAW")"
AGENTS_COUNT="$(jq -r '.components.agents // 0' <<<"$VALIDATE_RAW")"

REASONS_STR=""
add_reason() {
  if [ -z "$REASONS_STR" ]; then
    REASONS_STR="$1"
  else
    REASONS_STR="$REASONS_STR $1"
  fi
}
PREV_VERSION="none"
PREV_COMMIT="none"

if [ ! -f "$STATE_FILE" ]; then
  add_reason "initial_baseline"
else
  PREV_VERSION="$(jq -r '.version // "none"' "$STATE_FILE")"
  PREV_COMMIT="$(jq -r '.commit // "none"' "$STATE_FILE")"
  PREV_HARNESS_SHA="$(jq -r '.harnessSha256 // ""' "$STATE_FILE")"
  PREV_AGENTS_JSON="$(jq -c '.agents // {}' "$STATE_FILE")"
  PREV_POTETO_SKIPPED="$(jq -r '.potetoAgentSkipped // true' "$STATE_FILE")"

  if [ "$CURRENT_HARNESS_SHA" != "$PREV_HARNESS_SHA" ]; then
    add_reason "harness_changed"
  fi
  if [ "$AGENTS_JSON" != "$PREV_AGENTS_JSON" ]; then
    add_reason "agents_changed"
  fi
  if [ "$POTETO_AGENT_SKIPPED" != "$PREV_POTETO_SKIPPED" ]; then
    add_reason "poteto_agent_loader_status_changed"
  fi
fi

if [ "$UNEXPECTED_COUNT" -gt 0 ]; then
  add_reason "unexpected_validate_findings:$UNEXPECTED_COUNT"
fi

if [ -n "$REASONS_STR" ]; then
  STATUS="NEEDS_ADAPTER_REVIEW"
elif [ "$CURRENT_COMMIT" != "$PREV_COMMIT" ] || [ "$CURRENT_VERSION" != "$PREV_VERSION" ]; then
  STATUS="SYNCED_CLEAN"
else
  STATUS="NO_CHANGE"
fi

echo "STATUS=$STATUS"
echo "VERSION_PREV=$PREV_VERSION"
echo "VERSION_NOW=$CURRENT_VERSION"
echo "COMMIT_PREV=$PREV_COMMIT"
echo "COMMIT_NOW=$CURRENT_COMMIT"
echo "VALIDATE_SKILLS=$SKILLS_COUNT"
echo "VALIDATE_AGENTS=$AGENTS_COUNT"
echo "POTETO_AGENT_SKIPPED=$POTETO_AGENT_SKIPPED"
echo "UNEXPECTED_FINDINGS=$UNEXPECTED_FINDINGS"

if [ -n "$REASONS_STR" ]; then
  echo "REASONS=$REASONS_STR"
fi

# Print diffs against saved snapshots when harness or agents changed
if [ -d "$SNAPSHOT_DIR" ] && [ -n "$REASONS_STR" ]; then
  for r in $REASONS_STR; do
    case "$r" in
      harness_changed)
        echo "=== DIFF: docs/harness/claude-code.md ==="
        if [ -f "$SNAPSHOT_DIR/claude-code.md" ] && [ -f "$HARNESS_FILE" ]; then
          diff -u "$SNAPSHOT_DIR/claude-code.md" "$HARNESS_FILE" || true
        else
          echo "(snapshot or current file missing; inspect $HARNESS_FILE)"
        fi
        ;;
      agents_changed)
        echo "=== DIFF: agents/ ==="
        if [ -d "$SNAPSHOT_DIR/agents" ] && [ -d "$PSTACK_DIR/agents" ]; then
          diff -ru "$SNAPSHOT_DIR/agents" "$PSTACK_DIR/agents" || true
        else
          echo "(snapshot or current dir missing; inspect $PSTACK_DIR/agents)"
        fi
        ;;
    esac
  done
fi

# Smoke test
RUN_SMOKE=0
if [ "$DO_SMOKE" = "always" ]; then
  RUN_SMOKE=1
elif [ "$DO_SMOKE" = "auto" ] && [ "$STATUS" != "NO_CHANGE" ]; then
  RUN_SMOKE=1
fi

SMOKE_STATUS="SKIPPED"
if [ "$RUN_SMOKE" -eq 1 ]; then
  SMOKE_OUT="$(agy --model gemini-4-carbon-low --print-timeout 60s \
    -p="/pstack:poteto-mode Do not call any tools. Reply with exactly four lines in this format:
EXPANDED=<yes|no> (whether Poteto mode skill body is expanded in this turn)
POTETO_AGENT=<yes|no> (whether poteto-agent is in Available subagents)
COMMENT_SICKO=<yes|no> (whether comment-sicko is in Available subagents)
RULE=<yes|no> (whether pstack-antigravity.md is listed in conditional rules)" 2>&1 || true)"
  echo "=== SMOKE OUTPUT ==="
  echo "$SMOKE_OUT"
  if grep -q "EXPANDED=yes" <<<"$SMOKE_OUT" \
     && grep -q "POTETO_AGENT=yes" <<<"$SMOKE_OUT" \
     && grep -q "COMMENT_SICKO=yes" <<<"$SMOKE_OUT" \
     && grep -q "RULE=yes" <<<"$SMOKE_OUT"; then
    SMOKE_STATUS="PASS"
  else
    SMOKE_STATUS="FAIL"
  fi
fi
echo "SMOKE=$SMOKE_STATUS"

save_state() {
  mkdir -p "$SNAPSHOT_DIR/agents"
  if [ -f "$HARNESS_FILE" ]; then
    cp "$HARNESS_FILE" "$SNAPSHOT_DIR/claude-code.md"
  fi
  rm -f "$SNAPSHOT_DIR/agents/"*.md
  if [ -d "$PSTACK_DIR/agents" ]; then
    cp "$PSTACK_DIR/agents/"*.md "$SNAPSHOT_DIR/agents/" 2>/dev/null || true
  fi
  jq -n \
    --arg version "$CURRENT_VERSION" \
    --arg commit "$CURRENT_COMMIT" \
    --arg harnessSha256 "$CURRENT_HARNESS_SHA" \
    --argjson agents "$AGENTS_JSON" \
    --argjson potetoAgentSkipped "$POTETO_AGENT_SKIPPED" \
    --arg checkedAt "$(date -Iseconds)" \
    '{
      version: $version,
      commit: $commit,
      harnessSha256: $harnessSha256,
      agents: $agents,
      potetoAgentSkipped: $potetoAgentSkipped,
      checkedAt: $checkedAt
    }' > "$STATE_FILE"
  echo "STATE_SAVED=$STATE_FILE"
}

if [ "$MARK_SYNCED" -eq 1 ]; then
  if [ "$SMOKE_STATUS" = "FAIL" ]; then
    echo "ERROR: refusing --mark-synced because SMOKE=FAIL" >&2
    exit 1
  fi
  save_state
elif [ "$STATUS" = "SYNCED_CLEAN" ] && [ "$SMOKE_STATUS" = "PASS" ]; then
  save_state
fi

if [ "$SMOKE_STATUS" = "FAIL" ]; then
  exit 1
fi
