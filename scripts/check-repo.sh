#!/bin/sh
# Repository policy checks:
# 1. No forbidden files (secrets, credentials, bot runtime/memory files).
# 2. Shell scripts in bots/leader/team/ and scripts/ are executable and pass syntax checks.
# 3. config/keybindings.json is valid JSON.
# 4. automations/README.md links match automations/*.md with no broken links or unlisted files.

set -eu

REPO_ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
errors=0

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  errors=$((errors + 1))
}

inspect_forbidden_path() {
  path=$1
  rel=${path#"$REPO_ROOT/"}
  base=$(basename -- "$path")
  base_lc=$(printf '%s' "$base" | tr '[:upper:]' '[:lower:]')
  rel_lc=$(printf '%s' "$rel" | tr '[:upper:]' '[:lower:]')

  reason=""
  case "$base" in
    MEMORY.md) reason="bot memory file" ;;
    bot.json) reason="bot runtime config" ;;
    .env|.env.*) reason="environment secret file" ;;
  esac

  if [ -z "$reason" ]; then
    case "$rel_lc" in
      *journal*) reason="journal path" ;;
      *bot-tool-credentials*) reason="bot credentials path" ;;
    esac
  fi

  if [ -z "$reason" ]; then
    case "$base_lc" in
      *credential*|*secret*|*.pem|*.key|*.p12|*.pfx|id_rsa|id_rsa.*|id_ed25519|id_ed25519.*|.netrc)
        reason="credential or secret file"
        ;;
    esac
  fi

  if [ -n "$reason" ]; then
    printf 'FAIL: forbidden file present: %s (%s)\n' "$rel" "$reason" >&2
    printf '1\n'
  fi
}

check_forbidden_files() {
  hits=$(
    find "$REPO_ROOT" -path "$REPO_ROOT/.git" -prune -o -mindepth 1 -print | while IFS= read -r path; do
      [ -n "$path" ] || continue
      inspect_forbidden_path "$path"
    done
  )
  if [ -n "$hits" ]; then
    count=$(printf '%s\n' "$hits" | wc -l | tr -d ' ')
    errors=$((errors + count))
  fi
}

check_scripts() {
  for dir in "bots/leader/team" "scripts"; do
    full_dir="$REPO_ROOT/$dir"
    if [ ! -d "$full_dir" ]; then
      fail "required script directory missing: $dir"
      continue
    fi
    found_any=0
    for script in "$full_dir"/*.sh; do
      [ -e "$script" ] || continue
      found_any=1
      rel=${script#"$REPO_ROOT/"}
      if [ ! -x "$script" ]; then
        fail "script is not executable (run chmod +x $rel): $rel"
      fi
      shebang=$(head -n 1 "$script" 2>/dev/null || true)
      case "$shebang" in
        *bash*)
          if ! err=$(bash -n "$script" 2>&1); then
            fail "bash syntax error in $rel: $err"
          fi
          ;;
        *)
          if ! err=$(sh -n "$script" 2>&1); then
            fail "sh syntax error in $rel: $err"
          fi
          ;;
      esac
    done
    if [ "$found_any" -eq 0 ]; then
      fail "no .sh scripts found in $dir"
    fi
  done
}

check_keybindings_json() {
  kb="$REPO_ROOT/config/keybindings.json"
  if [ ! -f "$kb" ]; then
    fail "missing config/keybindings.json"
    return
  fi
  if command -v jq >/dev/null 2>&1; then
    if ! err=$(jq empty "$kb" 2>&1); then
      fail "invalid JSON in config/keybindings.json: $err"
    fi
  elif command -v python3 >/dev/null 2>&1; then
    if ! err=$(python3 -m json.tool "$kb" 2>&1 >/dev/null); then
      fail "invalid JSON in config/keybindings.json: $err"
    fi
  else
    fail "neither jq nor python3 is available to validate config/keybindings.json"
  fi
}

check_automation_links() {
  if ! command -v python3 >/dev/null 2>&1; then
    fail "python3 is required to validate automations/README.md links"
    return
  fi
  if ! python3 - "$REPO_ROOT/automations" <<'PY'
import os
import re
import sys

auto_dir = sys.argv[1]
readme = os.path.join(auto_dir, "README.md")
if not os.path.isfile(readme):
    print("FAIL: missing automations/README.md", file=sys.stderr)
    sys.exit(1)

with open(readme, "r", encoding="utf-8") as f:
    content = f.read()

links = re.findall(r'\[[^\]]*\]\(([^)]+)\)', content)
linked_md = set()
errors = 0

for raw in links:
    token = raw.strip().split()[0] if raw.strip() else ""
    target = token.split("#", 1)[0]
    if not target or target.startswith(("http://", "https://", "mailto:")):
        continue
    resolved = os.path.normpath(os.path.join(auto_dir, target))
    if not os.path.exists(resolved):
        print(f"FAIL: broken link in automations/README.md: {raw}", file=sys.stderr)
        errors += 1
    else:
        rel = os.path.relpath(resolved, auto_dir)
        if os.path.dirname(rel) == "" and rel.endswith(".md"):
            linked_md.add(rel)

for name in sorted(os.listdir(auto_dir)):
    if not name.endswith(".md") or name == "README.md":
        continue
    if name not in linked_md:
        print(f"FAIL: unregistered automation in automations/README.md: automations/{name}", file=sys.stderr)
        errors += 1

sys.exit(1 if errors else 0)
PY
  then
    errors=$((errors + 1))
  fi
}

check_forbidden_files
check_scripts
check_keybindings_json
check_automation_links

if [ "$errors" -gt 0 ]; then
  printf 'Repository check failed with %d error(s).\n' "$errors" >&2
  exit 1
fi

printf 'OK: all repository checks passed.\n'
