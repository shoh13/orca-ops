# Antigravity 本家 pstack 定期追従

## 設定

- **ID**: `042102e1-a36d-4414-887d-86caa8bef200`
- **有効**: `true`
- **スケジュール**: 毎週月曜 09:00 (`Asia/Tokyo`)
- **RRULE**: `FREQ=WEEKLY;BYDAY=MO;BYHOUR=9;BYMINUTE=0`
- **タイムゾーン**: `Asia/Tokyo`
- **未実行時の扱い**: `run_once_within_grace`（猶予 `720` 分）
- **エージェント**: `antigravity` (`gemini-pro-orchestrator-neon`)
- **実行方式**: `runsIn: new` / `resultsTo: chat` / `workspaceMode: existing`
- **Precheck**: なし

## プロンプト

毎週月曜 9:00 の本家 pstack（Antigravity 用）継続追従チェックです。

1. `~/.gemini/config/scripts/pstack-sync-check.sh` を実行する。
2. 出力された `STATUS` と `SMOKE` に応じて分岐する:
   - `STATUS=NO_CHANGE`: 何もせず、最終メッセージは `NO_REPLY` のみにする。
   - `STATUS=SYNCED_CLEAN` かつ `SMOKE=PASS`: 本家 pstack の版が上がったこと（`VERSION_PREV` → `VERSION_NOW`）、接着剤への影響なし、`agy plugin validate` とスモークテスト通過を 2〜3 行で短く報告する。
   - `STATUS=NEEDS_ADAPTER_REVIEW` または `SMOKE=FAIL`:
     a) スクリプトが出した diff（`docs/harness/claude-code.md`, `agents/`）と `UNEXPECTED_FINDINGS` / `POTETO_AGENT_SKIPPED` / `SMOKE OUTPUT` を読む。
     b) Antigravity の接着剤ファイル（`~/.gemini/config/rules/pstack-antigravity.md`, `~/.gemini/config/agents/poteto-agent.md`, `~/.gemini/config/plugins.json`）を必要最小限で更新する。
     c) 更新後、`~/.gemini/config/scripts/pstack-sync-check.sh --no-update --smoke --mark-synced` を実行し、`SMOKE=PASS` と `STATE_SAVED` を確認する。
     d) 変更した内容と実測結果を短く報告する。方針判断が必要な変更や、自動で直せないエラーが残る場合は Item を作成して Needs you に置き、その旨を報告する。
3. コマンド自体が異常終了した場合（ネットワークエラー等）は、エラー内容と次の対処を 2 行以内で報告する。
