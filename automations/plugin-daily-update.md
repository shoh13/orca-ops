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

1. `/Users/taguchishoh/repo/01_dev/orca-ops/scripts/update-plugins.sh` を実行する。Claude Code（`pstack`、`mattpocock-skills`、`ponytail`）、Antigravity（`agy plugin import claude --force`）、Orca（`shoh13.ponytail-board`）の各更新コマンドの終了コードと前後の版の差分が出力される。
2. 出力された `STATUS` に応じて報告する。
   - `STATUS=NO_CHANGE`: 「変更なし」と 1 行だけ書いて終える。
   - `STATUS=UPDATED` または `STATUS=FAILED`: 各コマンドの終了コード、前後の版の差分、失敗したエラー内容をそのまま報告する。`orca plugin update` が承認待ち（`approval_required`、終了コード 3）で失敗したときは、自動で `--approve` を実行せず、要確認として報告する。
