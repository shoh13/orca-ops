#!/bin/sh
# Usage: merge-gate.sh <owner/repo> <pr-number>
# Last line is the verdict: "MERGE_OK" or "NEEDS_OWNER: <reason>".
# MERGE_OK only when the PR is open, mergeable, every check passed, no review asks changes,
# and merging into its base branch would not run a deploy/release/publish workflow.
# Any error or unknown state ends in NEEDS_OWNER.
repo=$1 n=$2
[ -n "$repo" ] && [ -n "$n" ] || { echo "NEEDS_OWNER: usage merge-gate.sh <owner/repo> <pr-number>"; exit 0; }

pr=$(gh pr view "$n" -R "$repo" --json state,mergeable,baseRefName,reviewDecision,statusCheckRollup 2>/dev/null) \
  || { echo "NEEDS_OWNER: could not read $repo#$n"; exit 0; }
state=$(printf '%s' "$pr" | jq -r .state)
mergeable=$(printf '%s' "$pr" | jq -r .mergeable)
base=$(printf '%s' "$pr" | jq -r .baseRefName)
review=$(printf '%s' "$pr" | jq -r '.reviewDecision // ""')
bad_checks=$(printf '%s' "$pr" | jq -r '[.statusCheckRollup[]? | (.conclusion // .state // "PENDING") | ascii_upcase
  | select(. != "SUCCESS" and . != "SKIPPED" and . != "NEUTRAL")] | length')

# Deploy detection: a workflow on the base branch that runs on push and mentions deploy/release/publish/pages.
deploys=""
# A repo with no .github/workflows folder (HTTP 404) has no deploy workflow. Any other non-200 is unknown.
wf_status=$(gh api -i --silent "repos/$repo/contents/.github/workflows?ref=$base" 2>/dev/null | head -1 | awk '{print $2}')
case "$wf_status" in
  200) files=$(gh api "repos/$repo/contents/.github/workflows?ref=$base" --jq '.[].path' 2>/dev/null) \
         || { echo "NEEDS_OWNER: could not list workflows"; exit 0; } ;;
  404) files="" ;;
  *) echo "NEEDS_OWNER: could not list workflows (HTTP ${wf_status:-none})"; exit 0 ;;
esac
for f in $files; do
  body=$(gh api "repos/$repo/contents/$f?ref=$base" --jq .content 2>/dev/null | base64 -d 2>/dev/null) \
    || { echo "NEEDS_OWNER: could not read workflow $f"; exit 0; }
  if printf '%s' "$body" | grep -qE '^[[:space:]]*push:' \
     && printf '%s' "$body" | grep -qiE 'deploy|release|publish|pages'; then
    deploys="$deploys ${f##*/}"
  fi
done

echo "state=$state mergeable=$mergeable base=$base review=${review:-none} failing_or_pending_checks=$bad_checks"
echo "deploy_on_merge=${deploys:- none}"

[ "$state" = OPEN ] || { echo "NEEDS_OWNER: PR is $state"; exit 0; }
[ "$mergeable" = MERGEABLE ] || { echo "NEEDS_OWNER: mergeable is $mergeable"; exit 0; }
[ "$bad_checks" = 0 ] || { echo "NEEDS_OWNER: $bad_checks checks not green"; exit 0; }
[ "$review" != CHANGES_REQUESTED ] || { echo "NEEDS_OWNER: changes requested"; exit 0; }
[ -z "$deploys" ] || { echo "NEEDS_OWNER: merging deploys via$deploys"; exit 0; }
echo "MERGE_OK"
