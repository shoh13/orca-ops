# プラグイン定期更新（pstack・mattpocock・ponytail・agy・orca）

## 設定

- ID: `c7fd7cf3-b09f-48a1-a745-44a6002b9d19`
- 有効: `true`
- スケジュール: 毎日 04:00（`Asia/Tokyo` / `FREQ=DAILY;BYHOUR=4;BYMINUTE=0`）
- 未実行時: `run_once_within_grace`（猶予 `720` 分）
- エージェント: `claude`
- 実行方式: `runsIn: new` / `resultsTo: chat` / `workspaceMode: existing`
- Precheck: なし

## プロンプト

1. `~/repo/01_dev/orca-ops/scripts/update-plugins.sh` を実行する。Claude Code（`mattpocock-skills`、`ponytail`）、Antigravity（`agy plugin import claude --force`）、Orca（`shoh13.ponytail-board`）を自動更新し、`pstack@cursor-plugins` については自動更新せず上流の更新有無だけを読み取り専用で確認する。あわせて更新前後のスキル一覧を比較し、消滅・改名されたスキル名と参照箇所を検出する。
2. 出力された `STATUS` に応じて報告する。
   - `STATUS=NO_CHANGE`: 何もせず、最終メッセージに `NO_REPLY` だけを書く。
   - `STATUS=UPDATED` または `STATUS=FAILED`: 各コマンドの終了コード、前後の版の差分、失敗したエラー内容をそのまま報告する。さらに該当する項目があれば次を必ず含める。
     - `PSTACK_UPDATE=available`: `pstack@cursor-plugins` は自動更新しない（Leader の毎ターンフックと Antigravity が直接参照するため）。現在の版・コミットと上流の版・コミット、変更コミット一覧・変更ファイル一覧を報告し、オーナーの承認を待つ。承認後に実行する手動コマンドとして `claude plugin marketplace update cursor-plugins && claude plugin update pstack@cursor-plugins && agy plugin import claude --force` を併記する。
     - `VANISHED_SKILLS_COUNT > 0`: 消滅・改名されたすべてのスキル名（`VANISHED_SKILLS`）と、`SOUL.md`・`~/.agents/AGENTS.md`・`automations/`・フックスクリプト内で検出されたすべての `VANISHED_SKILL_REF`（`file:line`）を報告する。
     - `orca plugin update` が承認待ち（`approval_required`、終了コード 3）で失敗したときは、自動で `--approve` を実行せず、要確認として報告する。
