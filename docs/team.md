# Team (2026-11-22)

- Leader (bot:Leader, formerly New bot): leader. Reviewer (bot:76f6f3b6-9e89-42cb-8539-2d0667e144a9): PR comment reviews. Maintainer (bot:f7ebb274-7353-4b11-91b7-6f8075270ace): CI, sync workflow, upstream watch.
- Hook source: ~/.orca/bots/new-bot/team/poteto-context.sh, registered in each bot's .claude/settings.json (UserPromptSubmit). Verified in all three folders with claude -p on 2026-11-22.
- 2026-11-23: owner allowed Reviewer to post PR comment reviews and PR comments; approve, request changes and merge stay forbidden.
- Maintainer SOUL.md still has the default Never rule: read and report only until the owner allows changes.
- Claude sign-in on this Mac expires between 2026-11-25 and 2026-11-28 (CLI warning seen 2026-11-22).
- 2026-11-23: owner asked for maximum autonomy. Leader merges without asking when team/merge-gate.sh prints MERGE_OK (open, mergeable, checks green, no changes requested, no deploy/release workflow on push to base). Hard stops kept: deploys, force-push to shared branches, deletes, secrets, messages outside the team.
- 2026-11-23: merge-gate deploy detection checked on merged PRs: kataribe none; chikubi-dokoda deploy.yml+release.yml; cad-practice pages.yml; discord-gemini-bot deploy.yml. MERGE_OK path not yet exercised on an open PR.
- Maintainer automation 168f16b1 runs daily 08:00 in Maintainer's chat.
- 2026-11-25: オーナー承認で merge-gate.sh を変更。.github/workflows がないリポジトリ(HTTP 404)は「デプロイなし」と判定する。ほかの読めない状態は NEEDS_OWNER のまま。
- 2026-11-26: 利用枠を節約したいときは worker を Codex で起動する。Codex worker の spec の1行目は ~/.codex/plugins/cache/pstack-codex/pstack/<版>/skills/poteto-mode/worker.md を読む文にする(オーナーの『codexを駆使して節約』の依頼による)。
- 2026-11-27 オーナーの希望: botの職務分掌を見直すため一度Leader 1体で運用する。ReviewerとMaintainerは履歴を残して一時停止。レビューは実装者と別のCodex workerが担当。 · from: another agent
