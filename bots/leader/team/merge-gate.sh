#!/bin/sh
# Usage: merge-gate.sh <owner/repo> <pr-number>
# Last line is the verdict: "MERGE_OK" or "NEEDS_OWNER: <reason>".
# MERGE_OK only when the PR is open, mergeable, every check passed (0 checks allowed),
# no review asks changes, and merging into its base branch would not run a
# deploy/release/publish/pages workflow or hit an unknown/unparseable workflow trigger.
# Any error or unknown state ends in NEEDS_OWNER.

repo=$1 n=$2
[ -n "$repo" ] && [ -n "$n" ] || { echo "NEEDS_OWNER: usage merge-gate.sh <owner/repo> <pr-number>"; exit 0; }
command -v jq >/dev/null 2>&1 || { echo "NEEDS_OWNER: jq is required"; exit 0; }

pr=$(gh pr view "$n" -R "$repo" --json state,mergeable,baseRefName,reviewDecision,statusCheckRollup 2>/dev/null) \
  || { echo "NEEDS_OWNER: could not read $repo#$n"; exit 0; }
printf '%s' "$pr" | jq -e 'type == "object"' >/dev/null 2>&1 \
  || { echo "NEEDS_OWNER: invalid PR metadata for $repo#$n"; exit 0; }

state=$(printf '%s' "$pr" | jq -r '.state // ""')
mergeable=$(printf '%s' "$pr" | jq -r '.mergeable // ""')
base=$(printf '%s' "$pr" | jq -r '.baseRefName // ""')
review=$(printf '%s' "$pr" | jq -r '.reviewDecision // ""')
total_checks=$(printf '%s' "$pr" | jq -r '[.statusCheckRollup[]?] | length')
bad_checks=$(printf '%s' "$pr" | jq -r '[.statusCheckRollup[]? | ((.conclusion | select(. != null and . != "")) // (.state | select(. != null and . != "")) // "PENDING") | ascii_upcase
  | select(. != "SUCCESS" and . != "SKIPPED" and . != "NEUTRAL")] | length')
[ -n "$base" ] || { echo "NEEDS_OWNER: missing base branch for $repo#$n"; exit 0; }

classify_workflow() {
  python3 -c '
import base64
import enum
import re
import sys
import yaml


class TriggerVerdict(enum.Enum):
    MERGE_TRIGGER = "MERGE_TRIGGER"
    NON_MERGE_TRIGGER = "NON_MERGE_TRIGGER"
    UNKNOWN_TRIGGER = "UNKNOWN_TRIGGER"


ALWAYS_MERGE_EVENTS = frozenset({
    "workflow_run",
    "merge_group",
})

PR_EVENTS = frozenset({
    "pull_request",
    "pull_request_target",
})

NON_MERGE_EVENTS = frozenset({
    "workflow_dispatch",
    "workflow_call",
    "schedule",
    "issues",
    "issue_comment",
    "discussion",
    "discussion_comment",
    "pull_request_review",
    "pull_request_review_comment",
    "label",
    "milestone",
    "project",
    "release",
    "repository_dispatch",
    "watch",
    "fork",
    "star",
    "check_run",
    "check_suite",
    "status",
    "public",
    "gollum",
    "page_build",
    "deployment",
    "deployment_status",
    "branch_protection_rule",
    "create",
    "delete",
    "registry_package",
})

PUSH_FILTER_KEYS = frozenset({
    "branches",
    "branches-ignore",
    "tags",
    "tags-ignore",
    "paths",
    "paths-ignore",
})

TAG_ONLY_KEYS = frozenset({"tags", "tags-ignore"})
GLOB_CHARS = "*?[!"
DEPLOY_RE = re.compile(r"deploy|release|publish|pages", re.IGNORECASE)


def has_glob(pattern):
    return any(ch in pattern for ch in GLOB_CHARS)


def is_nonempty_str_or_str_list(val):
    if isinstance(val, str):
        return bool(val)
    if isinstance(val, list) and val:
        return all(isinstance(item, str) and bool(item) for item in val)
    return False


def is_concrete_branch_list(val):
    return (
        isinstance(val, list)
        and bool(val)
        and all(isinstance(item, str) and bool(item) and not has_glob(item) for item in val)
    )


def classify_push(config, base_branch):
    if config is None:
        return TriggerVerdict.MERGE_TRIGGER
    if not isinstance(config, dict):
        return TriggerVerdict.UNKNOWN_TRIGGER
    if not config:
        return TriggerVerdict.MERGE_TRIGGER
    if any(not isinstance(k, str) or k not in PUSH_FILTER_KEYS for k in config):
        return TriggerVerdict.MERGE_TRIGGER
    keys = set(config.keys())
    if keys <= TAG_ONLY_KEYS and all(is_nonempty_str_or_str_list(config[k]) for k in keys):
        return TriggerVerdict.NON_MERGE_TRIGGER
    if "branches" in config and "branches-ignore" in config:
        return TriggerVerdict.MERGE_TRIGGER
    if "branches" in config:
        branches = config["branches"]
        if is_concrete_branch_list(branches) and base_branch not in branches:
            return TriggerVerdict.NON_MERGE_TRIGGER
    if "branches-ignore" in config:
        ignored = config["branches-ignore"]
        if is_concrete_branch_list(ignored) and base_branch in ignored:
            return TriggerVerdict.NON_MERGE_TRIGGER
    return TriggerVerdict.MERGE_TRIGGER


def classify_pr_event(config):
    if config is None:
        return TriggerVerdict.NON_MERGE_TRIGGER
    if not isinstance(config, dict):
        return TriggerVerdict.UNKNOWN_TRIGGER
    if "types" not in config:
        return TriggerVerdict.NON_MERGE_TRIGGER
    types = config["types"]
    if isinstance(types, str):
        if not types:
            return TriggerVerdict.UNKNOWN_TRIGGER
        return TriggerVerdict.MERGE_TRIGGER if types == "closed" else TriggerVerdict.NON_MERGE_TRIGGER
    if isinstance(types, list):
        if not types or not all(isinstance(t, str) and bool(t) for t in types):
            return TriggerVerdict.UNKNOWN_TRIGGER
        return TriggerVerdict.MERGE_TRIGGER if "closed" in types else TriggerVerdict.NON_MERGE_TRIGGER
    return TriggerVerdict.UNKNOWN_TRIGGER


def classify_event(name, config, base_branch):
    if name == "push":
        return classify_push(config, base_branch)
    if name in ALWAYS_MERGE_EVENTS:
        return TriggerVerdict.MERGE_TRIGGER
    if name in PR_EVENTS:
        return classify_pr_event(config)
    if name in NON_MERGE_EVENTS:
        return TriggerVerdict.NON_MERGE_TRIGGER
    return TriggerVerdict.UNKNOWN_TRIGGER


def extract_triggers(doc):
    if not isinstance(doc, dict):
        return None
    has_bool_on = any(k is True for k in doc)
    has_str_on = "on" in doc
    if has_bool_on == has_str_on:
        return None
    on_spec = doc[True] if has_bool_on else doc["on"]
    if isinstance(on_spec, str):
        return [(on_spec, None)] if on_spec else None
    if isinstance(on_spec, list):
        if not on_spec or not all(isinstance(item, str) and bool(item) for item in on_spec):
            return None
        return [(item, None) for item in on_spec]
    if isinstance(on_spec, dict):
        if not on_spec or not all(isinstance(k, str) and bool(k) for k in on_spec):
            return None
        return list(on_spec.items())
    return None


def classify_workflow(body, base_branch):
    try:
        doc = yaml.safe_load(body)
    except yaml.YAMLError:
        return TriggerVerdict.UNKNOWN_TRIGGER
    triggers = extract_triggers(doc)
    if triggers is None:
        return TriggerVerdict.UNKNOWN_TRIGGER
    verdict = TriggerVerdict.NON_MERGE_TRIGGER
    for name, config in triggers:
        event_verdict = classify_event(name, config, base_branch)
        if event_verdict is TriggerVerdict.UNKNOWN_TRIGGER:
            return TriggerVerdict.UNKNOWN_TRIGGER
        if event_verdict is TriggerVerdict.MERGE_TRIGGER:
            verdict = TriggerVerdict.MERGE_TRIGGER
    return verdict


base_branch = sys.argv[1]
wf_name = sys.argv[2]
raw_b64 = "".join(sys.stdin.read().split())
try:
    body = base64.b64decode(raw_b64, validate=True).decode("utf-8")
except Exception:
    print("UNKNOWN")
    sys.exit(0)

verdict = classify_workflow(body, base_branch)
if verdict is TriggerVerdict.UNKNOWN_TRIGGER:
    print("UNKNOWN")
elif verdict is TriggerVerdict.MERGE_TRIGGER and DEPLOY_RE.search(wf_name + "\n" + body):
    print("DEPLOY_ON_MERGE")
else:
    print("SAFE")
' "$1" "$2"
}

deploys=""
unknowns=""
wf_list_file=""
cleanup() {
  [ -z "$wf_list_file" ] || rm -f "$wf_list_file"
}
trap cleanup EXIT INT TERM

wf_status=$(gh api -i --silent "repos/$repo/contents/.github/workflows?ref=$base" 2>/dev/null | awk 'NR==1 {print $2}' | tr -d '\r')
case "$wf_status" in
  200)
    wf_json=$(gh api "repos/$repo/contents/.github/workflows?ref=$base" 2>/dev/null) \
      || { echo "NEEDS_OWNER: could not list workflows"; exit 0; }
    printf '%s' "$wf_json" | jq -e 'type == "array" and all(.[]; type == "object" and (.path | type == "string"))' >/dev/null 2>&1 \
      || { echo "NEEDS_OWNER: could not list workflows"; exit 0; }
    files=$(printf '%s' "$wf_json" | jq -r '.[] | select((.type // "file") == "file") | .path' 2>/dev/null) \
      || { echo "NEEDS_OWNER: could not list workflows"; exit 0; }
    ;;
  404) files="" ;;
  *) echo "NEEDS_OWNER: could not list workflows (HTTP ${wf_status:-none})"; exit 0 ;;
esac

if [ -n "$files" ]; then
  wf_list_file=$(mktemp) || { echo "NEEDS_OWNER: could not create temp file"; exit 0; }
  printf '%s\n' "$files" >"$wf_list_file"
  python_checked=0
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    case "$f" in
      *.yml|*.yaml|*.YML|*.YAML) ;;
      *) continue ;;
    esac
    if [ "$python_checked" -eq 0 ]; then
      if ! command -v python3 >/dev/null 2>&1 || ! python3 -c "import yaml" >/dev/null 2>&1; then
        echo "NEEDS_OWNER: python3 with PyYAML is required to inspect workflows"
        exit 0
      fi
      python_checked=1
    fi
    wf_path=$(python3 -c "import sys, urllib.parse; print(urllib.parse.quote(sys.argv[1], safe='/'))" "$f") \
      || { echo "NEEDS_OWNER: could not encode workflow path $f"; exit 0; }
    encoded=$(gh api "repos/$repo/contents/$wf_path?ref=$base" --jq '.content // empty' 2>/dev/null) \
      || { echo "NEEDS_OWNER: could not read workflow $f"; exit 0; }
    [ -n "$encoded" ] || { echo "NEEDS_OWNER: empty workflow $f"; exit 0; }
    wf_name=${f##*/}
    verdict=$(printf '%s' "$encoded" | classify_workflow "$base" "$wf_name" 2>/dev/null) \
      || { echo "NEEDS_OWNER: could not inspect workflow $wf_name"; exit 0; }
    case "$verdict" in
      SAFE) ;;
      DEPLOY_ON_MERGE) deploys="$deploys $wf_name" ;;
      UNKNOWN) unknowns="$unknowns $wf_name" ;;
      *) echo "NEEDS_OWNER: unexpected workflow verdict for $wf_name"; exit 0 ;;
    esac
  done <"$wf_list_file"
fi

echo "state=$state mergeable=$mergeable base=$base review=${review:-none} total_checks=$total_checks failing_or_pending_checks=$bad_checks"
echo "deploy_on_merge=${deploys:- none}"
[ -z "$unknowns" ] || echo "unknown_workflows=$unknowns"

[ "$state" = OPEN ] || { echo "NEEDS_OWNER: PR is $state"; exit 0; }
[ "$mergeable" = MERGEABLE ] || { echo "NEEDS_OWNER: mergeable is $mergeable"; exit 0; }
[ "$bad_checks" = 0 ] || { echo "NEEDS_OWNER: $bad_checks checks not green"; exit 0; }
[ "$review" != CHANGES_REQUESTED ] || { echo "NEEDS_OWNER: changes requested"; exit 0; }
[ -z "$deploys" ] || { echo "NEEDS_OWNER: merging deploys via$deploys"; exit 0; }
[ -z "$unknowns" ] || { echo "NEEDS_OWNER: unknown or unparseable workflow trigger in$unknowns"; exit 0; }
echo "MERGE_OK"
