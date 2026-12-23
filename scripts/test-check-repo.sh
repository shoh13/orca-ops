#!/bin/sh
# Unit tests for scripts/check-repo.sh (PII/company detection, allowlist, and claude-settings validation).

set -eu

REPO_ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
CHECK_REPO="$REPO_ROOT/scripts/check-repo.sh"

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

init_fixture_repo() {
  repo=$1
  rm -rf "$repo"
  mkdir -p "$repo/bots/leader/team" "$repo/scripts" "$repo/config" "$repo/automations"
  git -C "$repo" init -q
  printf '#!/bin/sh\necho ok\n' >"$repo/bots/leader/team/helper.sh"
  chmod +x "$repo/bots/leader/team/helper.sh"
  printf '#!/bin/sh\necho ok\n' >"$repo/scripts/dummy.sh"
  chmod +x "$repo/scripts/dummy.sh"
  printf '{"bindings": []}\n' >"$repo/config/keybindings.json"
  printf '{"model": "opus"}\n' >"$repo/config/claude-settings.json"
  printf '# Automations\n\n- [sample.md](./sample.md)\n' >"$repo/automations/README.md"
  printf '# Sample\n' >"$repo/automations/sample.md"
  printf '# allowlist\n' >"$repo/config/check-repo-allowlist.txt"
}

run_check_repo() {
  repo=$1
  err_file=$2
  set +e
  "$CHECK_REPO" --repo-root "$repo" >"$tmpdir/stdout.log" 2>"$err_file"
  rc=$?
  set -e
  printf '%d' "$rc"
}

# Build synthetic PII/company strings dynamically so this test script itself contains no raw matches.
AT='@'
SAMPLE_EMAIL="alice.demo${AT}sample-domain.invalid"
ALLOWED_EMAIL="git${AT}github.com"
SAMPLE_PHONE_HYPHEN="03""-1234""-5678"
SAMPLE_PHONE_MOBILE="090""1234""5678"
SAMPLE_PHONE_INTL="+81""-90""-1234""-5678"
SAMPLE_CORP_JP="株""式""会""社テスト"
SAMPLE_CORP_EN="Acme ""Inc."

# 1. Clean synthetic repo passes.
init_fixture_repo "$tmpdir/r1"
rc=$(run_check_repo "$tmpdir/r1" "$tmpdir/r1.err")
assert_eq "$rc" "0" "Test 1: clean repo should pass"

# 2. Unallowlisted email fails.
init_fixture_repo "$tmpdir/r2"
printf 'contact: %s\n' "$SAMPLE_EMAIL" >"$tmpdir/r2/notes.md"
rc=$(run_check_repo "$tmpdir/r2" "$tmpdir/r2.err")
assert_eq "$rc" "1" "Test 2: unallowlisted email should fail"
grep -Fq 'possible email content in notes.md' "$tmpdir/r2.err" || fail "Test 2: expected email failure message"

# 3. Unallowlisted phone numbers fail (hyphenated, 11-digit mobile, +81).
for phone in "$SAMPLE_PHONE_HYPHEN" "$SAMPLE_PHONE_MOBILE" "$SAMPLE_PHONE_INTL"; do
  init_fixture_repo "$tmpdir/r3"
  printf 'tel: %s\n' "$phone" >"$tmpdir/r3/notes.md"
  rc=$(run_check_repo "$tmpdir/r3" "$tmpdir/r3.err")
  assert_eq "$rc" "1" "Test 3: phone '$phone' should fail"
  grep -Fq 'possible phone content in notes.md' "$tmpdir/r3.err" || fail "Test 3: expected phone failure for $phone"
done

# 4. Unallowlisted company names (Japanese & English) fail.
for corp in "$SAMPLE_CORP_JP" "$SAMPLE_CORP_EN"; do
  init_fixture_repo "$tmpdir/r4"
  printf 'org: %s\n' "$corp" >"$tmpdir/r4/notes.md"
  rc=$(run_check_repo "$tmpdir/r4" "$tmpdir/r4.err")
  assert_eq "$rc" "1" "Test 4: company '$corp' should fail"
  grep -Fq 'possible company content in notes.md' "$tmpdir/r4.err" || fail "Test 4: expected company failure for $corp"
done

# 5. Global allowlist entry passes anywhere; file-scoped entry passes only in its file.
init_fixture_repo "$tmpdir/r5"
printf '%s\nscripts/dummy.sh:%s\n' "$ALLOWED_EMAIL" "$SAMPLE_EMAIL" >"$tmpdir/r5/config/check-repo-allowlist.txt"
printf 'url: %s\n' "$ALLOWED_EMAIL" >"$tmpdir/r5/notes.md"
printf '# %s\n' "$SAMPLE_EMAIL" >>"$tmpdir/r5/scripts/dummy.sh"
rc=$(run_check_repo "$tmpdir/r5" "$tmpdir/r5.err")
assert_eq "$rc" "0" "Test 5a: allowlisted global and file-scoped entries should pass"

# Same file-scoped email in a different file must still fail.
printf 'leaked: %s\n' "$SAMPLE_EMAIL" >>"$tmpdir/r5/notes.md"
rc=$(run_check_repo "$tmpdir/r5" "$tmpdir/r5b.err")
assert_eq "$rc" "1" "Test 5b: file-scoped allowlist entry must not allow other files"
grep -Fq 'possible email content in notes.md' "$tmpdir/r5b.err" || fail "Test 5b: expected email failure in notes.md"

# 6. Forbidden keys or URL query/userinfo in config/claude-settings.json fail.
init_fixture_repo "$tmpdir/r6"
printf '{"env": {"SECRET_KEY": "x"}}\n' >"$tmpdir/r6/config/claude-settings.json"
rc=$(run_check_repo "$tmpdir/r6" "$tmpdir/r6.err")
assert_eq "$rc" "1" "Test 6a: env in claude-settings.json should fail"
grep -Fq 'forbidden key: env' "$tmpdir/r6.err" || fail "Test 6a: expected forbidden key error"

printf '{"endpoint": "https://example.com/hook?token=123"}\n' >"$tmpdir/r6/config/claude-settings.json"
rc=$(run_check_repo "$tmpdir/r6" "$tmpdir/r6b.err")
assert_eq "$rc" "1" "Test 6b: URL query in claude-settings.json should fail"
grep -Fq 'URL query' "$tmpdir/r6b.err" || fail "Test 6b: expected URL query error"

# 7. Emails followed by trailing punctuation ('.' or '-') must still be detected.
init_fixture_repo "$tmpdir/r7"
printf 'Contact %s.\n' "$SAMPLE_EMAIL" >"$tmpdir/r7/notes.md"
rc=$(run_check_repo "$tmpdir/r7" "$tmpdir/r7a.err")
assert_eq "$rc" "1" "Test 7a: email followed by period should fail"
grep -Fq 'possible email content in notes.md' "$tmpdir/r7a.err" || fail "Test 7a: expected email failure"

printf 'Ref %s-\n' "$SAMPLE_EMAIL" >"$tmpdir/r7/notes.md"
rc=$(run_check_repo "$tmpdir/r7" "$tmpdir/r7b.err")
assert_eq "$rc" "1" "Test 7b: email followed by hyphen should fail"
grep -Fq 'possible email content in notes.md' "$tmpdir/r7b.err" || fail "Test 7b: expected email failure"

# 8. Root-level file-scoped allowlist entry (without '/') applies to that root file only.
init_fixture_repo "$tmpdir/r8"
printf 'ROOT.md:%s\n' "$SAMPLE_EMAIL" >"$tmpdir/r8/config/check-repo-allowlist.txt"
printf 'contact: %s\n' "$SAMPLE_EMAIL" >"$tmpdir/r8/ROOT.md"
rc=$(run_check_repo "$tmpdir/r8" "$tmpdir/r8a.err")
assert_eq "$rc" "0" "Test 8a: root-level file-scoped allowlist entry should pass in ROOT.md"

printf 'leaked: %s\n' "$SAMPLE_EMAIL" >"$tmpdir/r8/OTHER.md"
rc=$(run_check_repo "$tmpdir/r8" "$tmpdir/r8b.err")
assert_eq "$rc" "1" "Test 8b: root-level file-scoped allowlist entry must fail in OTHER.md"
grep -Fq 'possible email content in OTHER.md' "$tmpdir/r8b.err" || fail "Test 8b: expected email failure in OTHER.md"

# 9. Non-ASCII filenames (e.g. Japanese filenames) are inspected for both PII and secrets.
init_fixture_repo "$tmpdir/r9"
printf 'contact: %s\n' "$SAMPLE_EMAIL" >"$tmpdir/r9/日本語.md"
rc=$(run_check_repo "$tmpdir/r9" "$tmpdir/r9a.err")
assert_eq "$rc" "1" "Test 9a: non-ASCII filename with email should fail"
grep -Fq 'possible email content in 日本語.md' "$tmpdir/r9a.err" || fail "Test 9a: expected email failure in 日本語.md"

FAKE_SECRET="ghp""_1234567890abcdef1234567890abcdef1234"
printf 'token=%s\n' "$FAKE_SECRET" >"$tmpdir/r9/日本語.md"
rc=$(run_check_repo "$tmpdir/r9" "$tmpdir/r9b.err")
assert_eq "$rc" "1" "Test 9b: non-ASCII filename with secret should fail"
grep -Fq 'possible secret content in 日本語.md' "$tmpdir/r9b.err" || fail "Test 9b: expected secret failure in 日本語.md"

printf 'OK: all check-repo tests passed.\n'
