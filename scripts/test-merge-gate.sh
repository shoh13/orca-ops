#!/bin/sh
# Behavioral test suite for bots/leader/team/merge-gate.sh using a fake gh CLI.

set -eu

REPO_ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
MERGE_GATE="$REPO_ROOT/bots/leader/team/merge-gate.sh"

TMPDIR_ROOT=$(mktemp -d)
trap 'rm -rf "$TMPDIR_ROOT"' EXIT INT TERM

FAKE_BIN="$TMPDIR_ROOT/bin"
FAKE_GH_DIR="$TMPDIR_ROOT/state"
mkdir -p "$FAKE_BIN" "$FAKE_GH_DIR"

cat >"$FAKE_BIN/gh" <<'EOF'
#!/bin/sh
set -eu

state_dir=${FAKE_GH_DIR:?FAKE_GH_DIR not set}
cmd=${1:-}
shift || true

case "$cmd" in
  pr)
    sub=${1:-}
    [ "$sub" = "view" ] || exit 1
    [ -f "$state_dir/pr.json" ] || exit 1
    cat "$state_dir/pr.json"
    ;;
  api)
    include_headers=0
    jq_filter=""
    endpoint=""
    while [ "$#" -gt 0 ]; do
      case "$1" in
        -i) include_headers=1; shift ;;
        --silent) shift ;;
        --jq) jq_filter=$2; shift 2 ;;
        -*) shift ;;
        *) endpoint=$1; shift ;;
      esac
    done

    path_only=${endpoint%%\?*}
    if [ "$include_headers" -eq 1 ]; then
      status=$(cat "$state_dir/wf_status")
      printf 'HTTP/2 %s\r\ncontent-type: application/json\r\n\r\n' "$status"
      exit 0
    fi

    case "$path_only" in
      */contents/.github/workflows)
        body_file="$state_dir/wf_list.json"
        ;;
      */contents/.github/workflows/*)
        encoded_name=${path_only#*/contents/.github/workflows/}
        decoded_name=$(python3 -c 'import sys, urllib.parse; print(urllib.parse.unquote(sys.argv[1]))' "$encoded_name")
        body_file="$state_dir/files/$decoded_name"
        ;;
      *)
        exit 1
        ;;
    esac

    [ -f "$body_file" ] || exit 1
    if [ -n "$jq_filter" ]; then
      jq -r "$jq_filter" "$body_file"
    else
      cat "$body_file"
    fi
    ;;
  *)
    exit 1
    ;;
esac
EOF
chmod +x "$FAKE_BIN/gh"

PATH="$FAKE_BIN:$PATH"
export PATH FAKE_GH_DIR

passed=0
failed=0

reset_case() {
  rm -rf "$FAKE_GH_DIR"
  mkdir -p "$FAKE_GH_DIR/files"
  printf '200\n' >"$FAKE_GH_DIR/wf_status"
  printf '[]\n' >"$FAKE_GH_DIR/wf_list.json"
  cat >"$FAKE_GH_DIR/pr.json" <<'EOF'
{
  "state": "OPEN",
  "mergeable": "MERGEABLE",
  "baseRefName": "main",
  "reviewDecision": "APPROVED",
  "statusCheckRollup": [
    {"name": "ci", "conclusion": "SUCCESS"}
  ]
}
EOF
}

set_pr_json() {
  printf '%s\n' "$1" >"$FAKE_GH_DIR/pr.json"
}

set_wf_status() {
  printf '%s\n' "$1" >"$FAKE_GH_DIR/wf_status"
}

add_list_entry() {
  entry_type=$1
  entry_path=$2
  python3 - "$FAKE_GH_DIR/wf_list.json" "$entry_type" "$entry_path" <<'PY'
import json, sys
list_path, entry_type, entry_path = sys.argv[1:4]
with open(list_path, "r", encoding="utf-8") as f:
    items = json.load(f)
items.append({"type": entry_type, "path": entry_path})
with open(list_path, "w", encoding="utf-8") as f:
    json.dump(items, f)
PY
}

add_workflow() {
  wf_name=$1
  wf_body=$2
  add_list_entry "file" ".github/workflows/$wf_name"
  python3 - "$FAKE_GH_DIR/files/$wf_name" "$wf_body" <<'PY'
import base64, json, sys
out_path, body = sys.argv[1:3]
encoded = base64.b64encode(body.encode("utf-8")).decode("ascii")
wrapped = "\n".join(encoded[i:i+60] for i in range(0, len(encoded), 60)) + "\n"
with open(out_path, "w", encoding="utf-8") as f:
    json.dump({"content": wrapped}, f)
PY
}

run_case() {
  label=$1
  expected=$2
  extra_substr=${3:-}
  out=$("$MERGE_GATE" example/repo 42)
  verdict=$(printf '%s\n' "$out" | tail -n 1)

  ok=0
  case "$expected" in
    MERGE_OK)
      [ "$verdict" = "MERGE_OK" ] && ok=1
      ;;
    NEEDS_OWNER)
      case "$verdict" in
        NEEDS_OWNER:*) ok=1 ;;
      esac
      ;;
  esac

  if [ "$ok" -eq 1 ] && [ -n "$extra_substr" ]; then
    case "$out" in
      *"$extra_substr"*) ;;
      *) ok=0 ;;
    esac
  fi

  if [ "$ok" -eq 1 ]; then
    passed=$((passed + 1))
    printf 'PASS: %s -> %s\n' "$label" "$verdict"
  else
    failed=$((failed + 1))
    printf 'FAIL: %s (expected %s%s)\n' "$label" "$expected" "${extra_substr:+ containing '$extra_substr'}" >&2
    printf '%s\n' "$out" | sed 's/^/  /' >&2
  fi
}

reset_case
add_workflow "ship.yml" "name: Ship
on: push
jobs:
  run:
    runs-on: ubuntu-latest
    steps:
      - run: echo deploy
"
run_case "single-line on: push with deploy" "NEEDS_OWNER"

reset_case
add_workflow "ship.yml" "name: Ship
on: [push, pull_request]
jobs:
  run:
    runs-on: ubuntu-latest
    steps:
      - run: echo release
"
run_case "inline list on: [push, pull_request] with deploy" "NEEDS_OWNER"

reset_case
add_workflow "after-ci.yaml" "name: After CI
on:
  workflow_run:
    workflows: [CI]
    types: [completed]
jobs:
  run:
    runs-on: ubuntu-latest
    steps:
      - run: echo publish
"
run_case "on: workflow_run (.yaml) with deploy" "NEEDS_OWNER"

reset_case
add_workflow "pr-closed.yml" "name: PR Closed
on:
  pull_request:
    types: [closed]
jobs:
  run:
    runs-on: ubuntu-latest
    steps:
      - run: echo deploy
"
run_case "on: pull_request types [closed] with deploy" "NEEDS_OWNER"

reset_case
add_workflow "prt-closed.yml" "name: PRT Closed
on:
  pull_request_target:
    types: [opened, closed]
jobs:
  run:
    runs-on: ubuntu-latest
    steps:
      - run: echo pages
"
run_case "on: pull_request_target types [closed] with deploy" "NEEDS_OWNER"

reset_case
add_workflow "unknown.yml" "name: Mystery
on: mystery_event
jobs:
  run:
    runs-on: ubuntu-latest
    steps:
      - run: echo hello
"
run_case "unknown trigger fails closed" "NEEDS_OWNER"

reset_case
add_workflow "broken.yml" "on: [push
  bad: : yaml:
"
run_case "invalid YAML fails closed" "NEEDS_OWNER"

reset_case
set_pr_json '{
  "state": "OPEN",
  "mergeable": "MERGEABLE",
  "baseRefName": "main",
  "reviewDecision": "",
  "statusCheckRollup": []
}'
add_workflow "ci.yml" "name: CI
on: pull_request
jobs:
  test:
    runs-on: ubuntu-latest
    steps:
      - run: echo ok
"
run_case "0 checks allowed with MERGE_OK" "MERGE_OK" "total_checks=0 failing_or_pending_checks=0"

reset_case
add_workflow "deploy.yml" "name: Deploy
on:
  push:
    branches: [main]
jobs:
  deploy:
    runs-on: ubuntu-latest
    steps:
      - run: echo deploy
"
run_case "standard on.push.branches [main] with deploy" "NEEDS_OWNER"

reset_case
add_workflow "ci.yml" "name: CI
on: push
jobs:
  test:
    runs-on: ubuntu-latest
    steps:
      - run: npm test
"
run_case "on: push CI-only workflow" "MERGE_OK"

reset_case
add_workflow "preview.yml" "name: Preview
on:
  pull_request:
    branches: [main]
jobs:
  preview:
    runs-on: ubuntu-latest
    steps:
      - run: echo deploy preview
"
run_case "on: pull_request without closed type" "MERGE_OK"

reset_case
add_workflow "manual-deploy.yml" "name: Manual Deploy
on: workflow_dispatch
jobs:
  deploy:
    runs-on: ubuntu-latest
    steps:
      - run: echo deploy
"
run_case "on: workflow_dispatch with deploy" "MERGE_OK"

reset_case
set_wf_status 404
run_case "HTTP 404 no workflows folder" "MERGE_OK"

reset_case
set_pr_json '{
  "state": "OPEN",
  "mergeable": "MERGEABLE",
  "baseRefName": "main",
  "reviewDecision": "APPROVED",
  "statusCheckRollup": [
    {"name": "ci", "conclusion": "FAILURE"}
  ]
}'
run_case "failing check blocks merge" "NEEDS_OWNER"

reset_case
set_pr_json '{
  "state": "OPEN",
  "mergeable": "MERGEABLE",
  "baseRefName": "main",
  "reviewDecision": "APPROVED",
  "statusCheckRollup": [
    {"name": "ci", "conclusion": null, "state": "PENDING"}
  ]
}'
run_case "pending check blocks merge" "NEEDS_OWNER"

reset_case
set_pr_json '{
  "state": "OPEN",
  "mergeable": "MERGEABLE",
  "baseRefName": "main",
  "reviewDecision": "CHANGES_REQUESTED",
  "statusCheckRollup": [
    {"name": "ci", "conclusion": "SUCCESS"}
  ]
}'
run_case "CHANGES_REQUESTED blocks merge" "NEEDS_OWNER"

reset_case
set_pr_json '{
  "state": "OPEN",
  "mergeable": "CONFLICTING",
  "baseRefName": "main",
  "reviewDecision": "APPROVED",
  "statusCheckRollup": [
    {"name": "ci", "conclusion": "SUCCESS"}
  ]
}'
run_case "CONFLICTING blocks merge" "NEEDS_OWNER"

reset_case
set_pr_json '{
  "state": "CLOSED",
  "mergeable": "MERGEABLE",
  "baseRefName": "main",
  "reviewDecision": "APPROVED",
  "statusCheckRollup": [
    {"name": "ci", "conclusion": "SUCCESS"}
  ]
}'
run_case "CLOSED PR blocks merge" "NEEDS_OWNER"

reset_case
set_wf_status 500
run_case "HTTP 500 on workflows blocks merge" "NEEDS_OWNER"

reset_case
add_workflow "queue.yml" "name: Queue
on: merge_group
jobs:
  ship:
    runs-on: ubuntu-latest
    steps:
      - run: echo release
"
run_case "on: merge_group with deploy" "NEEDS_OWNER"

reset_case
add_workflow "quoted.yml" 'name: Quoted
"on": push
jobs:
  ship:
    runs-on: ubuntu-latest
    steps:
      - run: echo deploy
'
run_case "quoted on key with push deploy" "NEEDS_OWNER"

reset_case
add_workflow "tag-release.yml" "name: Tag Release
on:
  push:
    tags:
      - 'v*'
jobs:
  release:
    runs-on: ubuntu-latest
    steps:
      - run: echo release
"
run_case "push tags-only with deploy" "MERGE_OK"

reset_case
add_workflow "release-branch.yml" "name: Release Branch
on:
  push:
    branches: [release]
jobs:
  deploy:
    runs-on: ubuntu-latest
    steps:
      - run: echo deploy
"
run_case "push concrete non-base branch with deploy" "MERGE_OK"

reset_case
add_workflow "wildcard-branch.yml" "name: Wildcard Branch
on:
  push:
    branches: ['*']
jobs:
  deploy:
    runs-on: ubuntu-latest
    steps:
      - run: echo deploy
"
run_case "push wildcard branch with deploy" "NEEDS_OWNER"

reset_case
add_workflow "ignore-main.yml" "name: Ignore Main
on:
  push:
    branches-ignore: [main]
jobs:
  deploy:
    runs-on: ubuntu-latest
    steps:
      - run: echo deploy
"
run_case "push branches-ignore matching base" "MERGE_OK"

reset_case
add_workflow "ignore-negation.yml" "name: Ignore Negation
on:
  push:
    branches-ignore: [main, '!main']
jobs:
  deploy:
    runs-on: ubuntu-latest
    steps:
      - run: echo deploy
"
run_case "push branches-ignore with negation wildcard" "NEEDS_OWNER"

reset_case
add_workflow "pr-sync.yml" "name: PR Sync
on:
  pull_request:
    types: [opened, synchronize, reopened]
jobs:
  preview:
    runs-on: ubuntu-latest
    steps:
      - run: echo deploy
"
run_case "pull_request non-closed types with deploy" "MERGE_OK"

reset_case
add_workflow "pr-bad-types.yml" "name: PR Bad Types
on:
  pull_request:
    types:
      bad: 1
jobs:
  test:
    runs-on: ubuntu-latest
    steps:
      - run: echo ok
"
run_case "pull_request malformed types fails closed" "NEEDS_OWNER"

reset_case
add_workflow "deploy.yml" "name: Ship
on: push
jobs:
  run:
    runs-on: ubuntu-latest
    steps:
      - run: echo ok
"
run_case "deploy keyword in filename only" "NEEDS_OWNER"

reset_case
add_list_entry "dir" ".github/workflows/nested"
add_list_entry "file" ".github/workflows/README.md"
add_workflow "my deploy.yml" "name: Spaces
on: push
jobs:
  run:
    runs-on: ubuntu-latest
    steps:
      - run: echo ok
"
run_case "workflow filename with space + non-YAML + subdir" "NEEDS_OWNER"

reset_case
add_list_entry "dir" ".github/workflows/nested"
add_list_entry "file" ".github/workflows/README.md"
run_case "only non-YAML and subdir in workflows" "MERGE_OK"

reset_case
add_workflow "no-on.yml" "name: Missing On
jobs:
  run:
    runs-on: ubuntu-latest
    steps:
      - run: echo ok
"
run_case "missing on key fails closed" "NEEDS_OWNER"

reset_case
add_workflow "ci.yml" "name: CI
on: push
jobs:
  run:
    runs-on: ubuntu-latest
    steps:
      - run: echo ok
"
NO_YAML_BIN="$TMPDIR_ROOT/no-yaml-bin"
mkdir -p "$NO_YAML_BIN"
cat >"$NO_YAML_BIN/python3" <<'EOF'
#!/bin/sh
exit 1
EOF
chmod +x "$NO_YAML_BIN/python3"
out=$(PATH="$NO_YAML_BIN:$PATH" "$MERGE_GATE" example/repo 42)
verdict=$(printf '%s\n' "$out" | tail -n 1)
case "$verdict" in
  NEEDS_OWNER:*)
    passed=$((passed + 1))
    printf 'PASS: %s -> %s\n' "missing python3/PyYAML fails closed" "$verdict"
    ;;
  *)
    failed=$((failed + 1))
    printf 'FAIL: missing python3/PyYAML fails closed (got %s)\n' "$verdict" >&2
    ;;
esac

printf '\nSummary: %d passed, %d failed\n' "$passed" "$failed"
[ "$failed" -eq 0 ]
