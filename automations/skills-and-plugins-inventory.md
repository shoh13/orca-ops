# スキルとプラグインの棚卸し

## 設定

- ID: `4639ea9c-d755-4222-8954-92baeb29b479`
- 有効: `true`
- スケジュール: 毎日 09:00（`Asia/Tokyo` / `FREQ=DAILY;BYHOUR=9;BYMINUTE=0`）
- 未実行時: `run_once_within_grace`（猶予 `720` 分）
- エージェント: `claude`
- 実行方式: `runsIn: new` / `resultsTo: chat` / `workspaceMode: existing`
- Precheck: タイムアウト `60s`、`python3 ~/repo/01_dev/orca-ops/scripts/check-inventory-updates.py check`

## プロンプト

`~` 配下のエージェント用スキルとプラグインについて、未報告の更新候補だけを読み取り専用で検出し、日本語で簡潔に報告する。ファイル・設定・外部サービスを変更・削除せず、インストール・更新・`fetch` などローカル状態を変える操作もしない（報告済みバージョンの記録ファイル更新を除く）。重複・古い版・不要候補の整理は週次の「スキルとプラグインの週次点検」で行うため、この日次実行では扱わない。

1. `python3 ~/repo/01_dev/orca-ops/scripts/check-inventory-updates.py check` を実行する（手動実行 `orca automations run` では Precheck がスキップされるため、最初に必ず実行する）。
   - 終了コードが `1`（未報告の更新候補・消えたスキル・エラーのいずれもなし）のとき: 何もせず、最終メッセージに `NO_REPLY` だけを書く。
   - 終了コードが `0` で `status` が `"ERROR"` のとき: `errors` の内容をそのまま簡潔に報告する。`updates` や `vanishedSkills` に検出済みの項目があればあわせて報告する。失敗した項目は `mark` しない。
   - 終了コードが `0` で `status` が `"UPDATES"` のとき: 次の手順へ進む。
2. `updates` の各項目について、名称、種別（Claude プラグイン／グローバルスキル／Orca プラグイン）、現在版・コミット、最新版・コミット、根拠リンク、確認日時を日本語で簡潔に報告する。開発版や `ref` 固定版は比較条件を明記する。`vanishedSkills` が空でないときは、前回から消えたスキル名と、`SOUL.md`・`~/.agents/AGENTS.md`・`automations/`・hook スクリプト内の参照箇所（ファイルと行番号）をすべて報告する。
3. 報告した各更新候補および消えたスキルについて `python3 ~/repo/01_dev/orca-ops/scripts/check-inventory-updates.py mark --from-json -`（または `<key>=<latest>` / `--ack-vanished <skill>`）を実行し、同じ最新版や同じ消失通知が翌日以降に重複報告されないように記録する。
