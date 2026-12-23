# Automations

Orca で定期実行するオートメーションの一覧です。単発の一時リマインダーは対象外とします。

| 名前 | スケジュール (`Asia/Tokyo`) | エージェント | Precheck | ファイル |
| --- | --- | --- | --- | --- |
| Antigravity 本家 pstack 定期追従 | 毎週月曜 09:00 | `antigravity` (`gemini-pro-orchestrator-neon`) | なし | [antigravity-pstack-sync.md](./antigravity-pstack-sync.md) |
| oboro-skills の PR 点検 | 毎時 15 分、PR を開いたとき（自分）、draft が ready になったとき | `claude` | あり | [oboro-skills-pr-inspect.md](./oboro-skills-pr-inspect.md) |
| スキルとプラグインの棚卸し | 毎日 09:00 | `claude` | あり | [skills-and-plugins-inventory.md](./skills-and-plugins-inventory.md) |
| スキルとプラグインの週次点検 | 毎週日曜 09:00 | `claude` | なし | [skills-and-plugins-weekly-audit.md](./skills-and-plugins-weekly-audit.md) |
| 設定のずれ週次検知 | 毎週日曜 09:30 | `claude` | あり | [config-drift-weekly-check.md](./config-drift-weekly-check.md) |
