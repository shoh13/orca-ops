# Antigravity 本家 pstack 定期追従

## 設定

- ID: `042102e1-a36d-4414-887d-86caa8bef200`
- 有効: `true`
- スケジュール: 毎週月曜 09:00（`Asia/Tokyo` / `FREQ=WEEKLY;BYDAY=MO;BYHOUR=9;BYMINUTE=0`）
- 未実行時: `run_once_within_grace`（猶予 `720` 分）
- エージェント: `antigravity` (`gemini-pro-orchestrator-neon`)
- 実行方式: `runsIn: new` / `resultsTo: chat` / `workspaceMode: existing`
- Precheck: なし

## プロンプト

1. `~/repo/01_dev/orca-ops/scripts/pstack-sync-check.sh` を実行する。
2. 出力された `STATUS` と `SMOKE` に応じて分岐する。
   - `STATUS=NO_CHANGE`: 何もせず、最終メッセージに `NO_REPLY` だけを書く。
   - `STATUS=SYNCED_CLEAN` かつ `SMOKE=PASS`: 本家 pstack の版更新（`VERSION_PREV` → `VERSION_NOW`）、接着剤への影響なし、`agy plugin validate` とスモークテストの通過を 2〜3 行で報告する。
   - `STATUS=NEEDS_ADAPTER_REVIEW` または `SMOKE=FAIL`:
     a) 出力された diff（`docs/harness/claude-code.md`、`agents/`）と `UNEXPECTED_FINDINGS` / `POTETO_AGENT_SKIPPED` / `SMOKE OUTPUT` を読む。
     b) `~/.gemini/config/rules/pstack-antigravity.md`、`~/.gemini/config/agents/poteto-agent.md`、`~/.gemini/config/plugins.json` を必要最小限だけ更新する。
     c) `~/repo/01_dev/orca-ops/scripts/pstack-sync-check.sh --no-update --smoke --mark-synced` を実行し、`SMOKE=PASS` と `STATE_SAVED` を確認する。
     d) 変更内容と実測結果を短く報告する。方針判断が要る変更や自動で直せないエラーが残るときは、Item を作って Needs you に置き、その旨を報告する。
3. コマンド自体が異常終了したとき（ネットワークエラーなど）は、エラー内容と次の対処を 2 行以内で報告する。
