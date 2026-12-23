#!/bin/sh
# Repository policy checks:
# 1. No forbidden files, secret content, or unallowlisted PII/company patterns in tracked or unignored files.
# 2. Shell scripts in bots/leader/team/ and scripts/ are executable and pass syntax checks; Python scripts pass AST syntax checks.
# 3. config/keybindings.json and config/claude-settings.json are valid JSON (and claude-settings.json contains no forbidden keys/URLs).
# 4. automations/README.md links match automations/*.md with no broken links or unlisted files.

set -eu

REPO_ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
while [ "$#" -gt 0 ]; do
  case "$1" in
    --repo-root)
      REPO_ROOT=$(CDPATH= cd -- "$2" && pwd)
      shift 2
      ;;
    *)
      printf 'Usage: %s [--repo-root DIR]\n' "$0" >&2
      exit 2
      ;;
  esac
done

errors=0
SECRET_CONTENT_PATTERN='ghp_|github_pat_|sk-[A-Za-z0-9_-]{20,}|AKIA[0-9A-Z]{16}|BEGIN [A-Z ]*PRIVATE KEY' # check-repo:secret-pattern

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  errors=$((errors + 1))
}

list_repo_files() {
  git -C "$REPO_ROOT" -c core.quotepath=false ls-files -co --exclude-standard
}

inspect_forbidden_path() {
  rel=$1
  base=$(basename -- "$rel")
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
      *credential*|*secret*|*token*|*.pem|*.key|*.p12|*.pfx|id_rsa|id_rsa.*|id_ed25519|id_ed25519.*|.netrc)
        reason="credential, secret, or token file"
        ;;
    esac
  fi

  if [ -n "$reason" ]; then
    printf 'FAIL: forbidden file present: %s (%s)\n' "$rel" "$reason" >&2
    printf '1\n'
  fi
}

inspect_secret_content() {
  rel=$1
  full="$REPO_ROOT/$rel"
  [ -f "$full" ] || return 0

  if [ "$rel" = "scripts/check-repo.sh" ] || [ "$rel" = "scripts/merge-claude-settings.py" ]; then
    matches=$(grep -nI -E "$SECRET_CONTENT_PATTERN" "$full" 2>/dev/null | grep -v '# check-repo:secret-pattern' || true)
  else
    matches=$(grep -nI -E "$SECRET_CONTENT_PATTERN" "$full" 2>/dev/null || true)
  fi

  if [ -n "$matches" ]; then
    printf '%s\n' "$matches" | while IFS= read -r line; do
      [ -n "$line" ] || continue
      line_no=${line%%:*}
      printf 'FAIL: possible secret content in %s (line %s)\n' "$rel" "$line_no" >&2
      printf '1\n'
    done
  fi
}

check_forbidden_files_and_secrets() {
  if ! git -C "$REPO_ROOT" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    fail "repository root is not a git working tree: $REPO_ROOT"
    return
  fi

  hits=$(
    list_repo_files | while IFS= read -r rel; do
      [ -n "$rel" ] || continue
      [ -e "$REPO_ROOT/$rel" ] || continue
      inspect_forbidden_path "$rel"
      inspect_secret_content "$rel"
    done
  )
  if [ -n "$hits" ]; then
    count=$(printf '%s\n' "$hits" | wc -l | tr -d ' ')
    errors=$((errors + count))
  fi
}

check_pii_and_company_patterns() {
  if ! command -v python3 >/dev/null 2>&1; then
    fail "python3 is required to run PII and company-name checks"
    return
  fi
  if ! git -C "$REPO_ROOT" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    return
  fi
  if ! python3 - "$REPO_ROOT" <<'PY'
import os
from pathlib import Path
import re
import subprocess
import sys

repo_root = Path(sys.argv[1])
allowlist_path = repo_root / "config/check-repo-allowlist.txt"

raw_files = subprocess.check_output(
    ["git", "-C", str(repo_root), "ls-files", "-co", "--exclude-standard", "-z"]
)
rel_files = [
    item.decode("utf-8", errors="surrogateescape")
    for item in raw_files.split(b"\x00")
    if item
]
rel_file_set = set(rel_files)

global_allowed = set()
scoped_allowed = {}
if allowlist_path.is_file():
    for raw_line in allowlist_path.read_text(encoding="utf-8").splitlines():
        entry = raw_line.strip()
        if not entry or entry.startswith("#"):
            continue
        if ":" in entry:
            path_part, val_part = entry.split(":", 1)
            path_part = path_part.strip()
            val_part = val_part.strip()
            if path_part and val_part and (
                path_part in rel_file_set
                or "/" in path_part
                or (repo_root / path_part).is_file()
            ):
                scoped_allowed.setdefault(path_part, set()).add(val_part)
                continue
        global_allowed.add(entry)

PATTERNS = (
    (
        "email",
        re.compile(
            r"(?<![A-Za-z0-9._%+-])[A-Za-z0-9._%+-]+@(?:[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?\.)+[A-Za-z]{2,}(?![A-Za-z0-9])"
        ),
    ),
    (
        "phone",
        re.compile(
            r"(?<![0-9A-Za-z-])(?:0\d{1,4}-\d{1,4}-\d{3,4}|0\d{1,4}\(\d{1,4}\)\d{3,4}|0[5789]0\d{8}|0120-?\d{3}-?\d{3}|0800-?\d{3}-?\d{4}|\+81[-\s]?\d{1,4}[-\s]?\d{1,4}[-\s]?\d{3,4})(?![0-9A-Za-z-])"
        ),
    ),
    (
        "company",
        re.compile(
            r"(?:株式会社|有限会社|合同会社|合資会社|合名会社|一般社団法人|公益社団法人|一般財団法人|公益財団法人|\(株\)|（株）|\(有\)|（有）|\b[A-Z][A-Za-z0-9&.-]*(?:\s+[A-Z][A-Za-z0-9&.-]*){0,3}\s+(?:Inc\.|Corp\.|Corporation|Ltd\.|LLC|Co\.,?\s*Ltd\.))"  # check-repo:pii-pattern
        ),
    ),
)

found = 0
for rel in rel_files:
    if not rel or rel == "config/check-repo-allowlist.txt":
        continue
    full = repo_root / rel
    if not full.is_file():
        continue
    try:
        raw = full.read_bytes()
    except OSError:
        continue
    if b"\x00" in raw[:8192]:
        continue
    text = raw.decode("utf-8", errors="replace")
    allowed_for_file = scoped_allowed.get(rel, set())

    for lineno, line in enumerate(text.splitlines(), start=1):
        if rel == "scripts/check-repo.sh" and "# check-repo:pii-pattern" in line:
            continue
        for kind, regex in PATTERNS:
            for match in regex.finditer(line):
                val = match.group(0)
                if val in global_allowed or val in allowed_for_file:
                    continue
                print(
                    f"FAIL: possible {kind} content in {rel} (line {lineno}): {val}",
                    file=sys.stderr,
                )
                found += 1

sys.exit(1 if found else 0)
PY
  then
    errors=$((errors + 1))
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

  if command -v python3 >/dev/null 2>&1; then
    for py_script in "$REPO_ROOT"/scripts/*.py; do
      [ -e "$py_script" ] || continue
      rel=${py_script#"$REPO_ROOT/"}
      if ! err=$(python3 -c 'import ast, sys; ast.parse(open(sys.argv[1], encoding="utf-8").read(), sys.argv[1])' "$py_script" 2>&1); then
        fail "python syntax error in $rel: $err"
      fi
    done
  fi
}

check_config_json() {
  kb="$REPO_ROOT/config/keybindings.json"
  if [ ! -f "$kb" ]; then
    fail "missing config/keybindings.json"
  elif command -v jq >/dev/null 2>&1; then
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

  cs="$REPO_ROOT/config/claude-settings.json"
  if [ -f "$cs" ]; then
    if ! command -v python3 >/dev/null 2>&1; then
      fail "python3 is required to validate config/claude-settings.json"
    elif ! python3 - "$cs" <<'PY'
import json
import re
import sys
import urllib.parse

path = sys.argv[1]
try:
    data = json.load(open(path, encoding="utf-8"))
except Exception as exc:
    print(f"FAIL: invalid JSON in config/claude-settings.json: {exc}", file=sys.stderr)
    sys.exit(1)

if not isinstance(data, dict):
    print("FAIL: config/claude-settings.json root must be a JSON object", file=sys.stderr)
    sys.exit(1)

FORBIDDEN_EXACT = {
    "env", "headers", "mcpservers", "authorization", "apikey", "api_key",
    "secret", "secrets", "token", "tokens", "password", "passwd",
    "credential", "credentials", "privatekey", "private_key",
}
FORBIDDEN_SUB = ("secret", "token", "password", "passwd", "apikey", "api_key", "credential", "authorization")
URL_RE = re.compile(r"(?:https?|wss?|ssh)://[^\s\"'<>]+")
bad = []

def walk(obj, prefix=""):
    if isinstance(obj, dict):
        for k, v in obj.items():
            ks = str(k)
            kp = f"{prefix}.{ks}" if prefix else ks
            kl = ks.lower()
            if kl in FORBIDDEN_EXACT or any(sub in kl for sub in FORBIDDEN_SUB):
                bad.append(f"forbidden key: {kp}")
            walk(v, kp)
    elif isinstance(obj, list):
        for i, item in enumerate(obj):
            walk(item, f"{prefix}[{i}]")
    elif isinstance(obj, str):
        for m in URL_RE.finditer(obj):
            u = urllib.parse.urlsplit(m.group(0))
            if u.username or u.password:
                bad.append(f"URL userinfo at {prefix}")
            if u.query:
                bad.append(f"URL query at {prefix}")

walk(data)
if bad:
    for item in bad:
        print(f"FAIL: config/claude-settings.json {item}", file=sys.stderr)
    sys.exit(1)
PY
    then
      errors=$((errors + 1))
    fi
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

check_forbidden_files_and_secrets
check_pii_and_company_patterns
check_scripts
check_config_json
check_automation_links

if [ "$errors" -gt 0 ]; then
  printf 'Repository check failed with %d error(s).\n' "$errors" >&2
  exit 1
fi

printf 'OK: all repository checks passed.\n'
