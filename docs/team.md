# チーム運用記録

## 現在の体制（2026-11-27 以降）

- 職務分掌を見直すため、Leader（`bot:Leader`、旧 New bot）1 体で運用する。
- Reviewer（`bot:76f6f3b6-9e89-42cb-8539-2d0667e144a9`）と Maintainer（`bot:f7ebb274-7353-4b11-91b7-6f8075270ace`、定時タスク `168f16b1` 毎日 08:00）は履歴を残して一時停止している。
- Maintainer の `SOUL.md` には既定の Never 規則が残っている。オーナーが変更を許可するまで、Maintainer は読み取りと報告だけをする。
- 独立レビューは実装者と別の Codex worker が担当する。
- 利用枠を節約するときは worker を Codex で起動し、spec の 1 行目に `~/.codex/plugins/cache/pstack-codex/pstack/<版>/skills/poteto-mode/worker.md` を読む文を入れる（2026-11-26 オーナー依頼）。
- 各 bot の `.claude/settings.json` フックは、すべてこのリポジトリ内の `bots/leader/team/poteto-context.sh` の 1 ファイルだけを参照する（テンプレートは `config/bot-claude-settings.json.example`）。

## 運用判断の履歴

- 2026-11-23: オーナーが Leader の自律マージを許可した。許可条件と禁止事項は `bots/leader/SOUL.md`、自動判定の条件は `bots/leader/team/merge-gate.sh` に記載している。
- 2026-11-23: オーナーが Reviewer に PR コメントとコメントレビューの投稿を許可した。Approve、Request changes、マージは禁止のままとする。
- 2026-11-25: `.github/workflows` がないリポジトリ（HTTP 404）をデプロイなしとみなす変更を、オーナー承認のうえ `bots/leader/team/merge-gate.sh` に反映した。
