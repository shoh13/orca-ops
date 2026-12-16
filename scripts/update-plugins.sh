#!/bin/sh
# Update Claude, Antigravity, and Orca plugins and report exit codes and version diffs.

set -u

tmpdir=$(mktemp -d)
trap 'rm -rf "$tmpdir"' EXIT INT TERM

failed=0
changed=0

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

capture_list "before: claude plugin list" "$tmpdir/claude.before" claude plugin list
capture_list "before: agy plugin list" "$tmpdir/agy.before" agy plugin list
capture_list "before: orca plugin list" "$tmpdir/orca.before" orca plugin list

run_step "claude plugin marketplace update cursor-plugins" \
  claude plugin marketplace update cursor-plugins
run_step "claude plugin marketplace update claude-plugins-official" \
  claude plugin marketplace update claude-plugins-official
run_step "claude plugin marketplace update ponytail" \
  claude plugin marketplace update ponytail
run_step "claude plugin update pstack@cursor-plugins" \
  claude plugin update pstack@cursor-plugins
run_step "claude plugin update mattpocock-skills@claude-plugins-official" \
  claude plugin update mattpocock-skills@claude-plugins-official
run_step "claude plugin update ponytail@ponytail" \
  claude plugin update ponytail@ponytail
run_step "agy plugin import claude --force" \
  agy plugin import claude --force
run_step "orca plugin update shoh13.ponytail-board" \
  orca plugin update shoh13.ponytail-board

capture_list "after: claude plugin list" "$tmpdir/claude.after" claude plugin list
capture_list "after: agy plugin list" "$tmpdir/agy.after" agy plugin list
capture_list "after: orca plugin list" "$tmpdir/orca.after" orca plugin list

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

if [ "$failed" -gt 0 ]; then
  status="FAILED"
elif [ "$changed" -gt 0 ]; then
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
