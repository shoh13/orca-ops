#!/bin/sh
# End-to-end behavior tests for scripts/check_open_prs.py using a fake gh CLI.

set -eu

REPO_ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
SCRIPT="$REPO_ROOT/scripts/check_open_prs.py"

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

FAKE_BIN="$tmpdir/bin"
mkdir -p "$FAKE_BIN"
STATE="$tmpdir/state/seen.json"

write_fake_gh() {
  cat >"$FAKE_BIN/gh"
  chmod +x "$FAKE_BIN/gh"
}

run_check() {
  out_file=$1
  shift
  set +e
  PATH="$FAKE_BIN:$PATH" python3 "$SCRIPT" check --state-file "$STATE" "$@" >"$out_file"
  rc=$?
  set -e
  printf '%d' "$rc"
}

# 1. Pending non-draft owner PR -> exit 0 + status PENDING (draft and other-author PRs filtered).
write_fake_gh <<'EOF'
#!/bin/sh
cat <<'JSON'
[
  {
    "number": 10,
    "isDraft": false,
    "headRefOid": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
    "author": {"login": "shoh13"},
    "title": "Ready owner PR",
    "url": "https://github.com/shoh13/oboro-skills/pull/10"
  },
  {
    "number": 11,
    "isDraft": true,
    "headRefOid": "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
    "author": {"login": "shoh13"},
    "title": "Draft owner PR",
    "url": "https://github.com/shoh13/oboro-skills/pull/11"
  },
  {
    "number": 12,
    "isDraft": false,
    "headRefOid": "cccccccccccccccccccccccccccccccccccccccc",
    "author": {"login": "someone-else"},
    "title": "Other author PR",
    "url": "https://github.com/shoh13/oboro-skills/pull/12"
  }
]
JSON
EOF

rc=$(run_check "$tmpdir/out1.json")
assert_eq "$rc" "0" "Test 1: pending PR should exit 0"
python3 - "$tmpdir/out1.json" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["status"] == "PENDING", data
assert data["errors"] == [], data
assert len(data["prs"]) == 1, data
assert data["prs"][0]["number"] == 10, data
assert data["prs"][0]["headRefOid"] == "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", data
PY

# 2. Mark PR seen -> re-check exits 1 with empty stdout.
python3 "$SCRIPT" mark --state-file "$STATE" 10 "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
rc=$(run_check "$tmpdir/out2.json")
assert_eq "$rc" "1" "Test 2: already-seen PR should exit 1"
if [ -s "$tmpdir/out2.json" ]; then
  fail "Test 2: expected empty stdout on exit 1"
fi

# 3. New headRefOid on the same PR -> exit 0 with status PENDING.
write_fake_gh <<'EOF'
#!/bin/sh
cat <<'JSON'
[
  {
    "number": 10,
    "isDraft": false,
    "headRefOid": "dddddddddddddddddddddddddddddddddddddddd",
    "author": {"login": "shoh13"},
    "title": "Ready owner PR",
    "url": "https://github.com/shoh13/oboro-skills/pull/10"
  }
]
JSON
EOF

rc=$(run_check "$tmpdir/out3.json")
assert_eq "$rc" "0" "Test 3: updated headRefOid should exit 0"
python3 - "$tmpdir/out3.json" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["status"] == "PENDING", data
assert data["prs"][0]["headRefOid"] == "dddddddddddddddddddddddddddddddddddddddd", data
PY

# 4. Failing fake gh -> exit 0 + status ERROR with stderr message in errors.
write_fake_gh <<'EOF'
#!/bin/sh
echo "gh: authentication failed" >&2
exit 1
EOF

rc=$(run_check "$tmpdir/out4.json")
assert_eq "$rc" "0" "Test 4: failing gh must exit 0 to wake Orca precheck"
python3 - "$tmpdir/out4.json" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["status"] == "ERROR", data
assert data["prs"] == [], data
assert any("authentication failed" in e for e in data["errors"]), data
PY

# 5. Fake gh returning invalid JSON -> exit 0 + status ERROR.
write_fake_gh <<'EOF'
#!/bin/sh
echo "{not valid json"
EOF

rc=$(run_check "$tmpdir/out5.json")
assert_eq "$rc" "0" "Test 5: invalid JSON from gh must exit 0 with ERROR"
python3 - "$tmpdir/out5.json" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["status"] == "ERROR", data
assert data["prs"] == [], data
assert len(data["errors"]) >= 1, data
PY

# 6. Missing gh in PATH -> exit 0 + status ERROR.
PYTHON_BIN=$(command -v python3)
EMPTY_BIN="$tmpdir/empty-bin"
mkdir -p "$EMPTY_BIN"
set +e
PATH="$EMPTY_BIN" "$PYTHON_BIN" "$SCRIPT" check --state-file "$STATE" >"$tmpdir/out6.json"
rc=$?
set -e
assert_eq "$rc" "0" "Test 6: missing gh must exit 0 with ERROR"
python3 - "$tmpdir/out6.json" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["status"] == "ERROR", data
assert data["prs"] == [], data
assert any("gh CLI not found in PATH" in e for e in data["errors"]), data
PY

# 7. Missing --input-json file -> exit 0 + status ERROR.
rc=$(run_check "$tmpdir/out7.json" --input-json "$tmpdir/does-not-exist.json")
assert_eq "$rc" "0" "Test 7: missing --input-json must exit 0 with ERROR"
python3 - "$tmpdir/out7.json" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["status"] == "ERROR", data
assert data["prs"] == [], data
assert len(data["errors"]) >= 1, data
PY

printf 'OK: all check_open_prs tests passed.\n'
