# 設定のずれ週次検知

## 設定

- ID: `未登録（マージ後に orca automations create で登録）`
- 有効: `true`
- スケジュール: 毎週日曜 09:30（`Asia/Tokyo` / `FREQ=WEEKLY;BYDAY=SU;BYHOUR=9;BYMINUTE=30`）
- 未実行時: `run_once_within_grace`（猶予 `720` 分）
- エージェント: `claude`
- 実行方式: `runsIn: new` / `resultsTo: chat` / `workspaceMode: existing`
- Precheck: タイムアウト `30s`、`python3 ~/repo/01_dev/orca-ops/scripts/check-config-drift.py`

## プロンプト

実機の設定ファイル・Leader フォルダ・稼働中の Orca オートメーションと `orca-ops` リポジトリのずれを読み取り専用で検知し、日本語で簡潔に報告する。ファイル・設定・リポジトリ・オートメーションは変更しない。

1. `python3 ~/repo/01_dev/orca-ops/scripts/check-config-drift.py` を実行する（手動実行 `orca automations run` では Precheck がスキップされるため、最初に必ず実行する）。
   - 終了コードが `1`（ずれもエラーもなし）のとき: 「設定のずれはありません。」と 1 行だけ書いて終える。
   - 終了コードが `0` で `status` が `"ERROR"` のとき: `errors` の内容をそのまま簡潔に報告する。`drifts` に検出済みの項目があればあわせて報告する。
   - 終了コードが `0` で `status` が `"DRIFT"` のとき: 次の手順へ進む。
2. `drifts` の各項目について、種別（`claude-orca-md`／`claude-settings`／`bot-claude-settings`／`leader-soul`／`leader-team-script`／`leader-skill`／`automation`）、対象パスまたは ID、ずれの内容、想定される同期方法（`python3 ~/repo/01_dev/orca-ops/scripts/merge-claude-settings.py --dry-run` の確認、`orca-ops` への同期 PR、`orca automations edit` など）を日本語で簡潔に報告する。
