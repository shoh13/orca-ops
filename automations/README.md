# Automations

Orca で定期実行するオートメーションの一覧です。単発の一時リマインダーは対象外とします。

| 名前 | スケジュール (`Asia/Tokyo`) | エージェント | Precheck | ファイル |
| --- | --- | --- | --- | --- |
| Antigravity 本家 pstack 定期追従 | 毎週月曜 09:00 | `antigravity` (`gemini-pro-orchestrator-neon`) | なし | [antigravity-pstack-sync.md](./antigravity-pstack-sync.md) |
| oboro-skills の PR 点検 | 毎時 15 分 | `claude` | あり | [oboro-skills-pr-inspect.md](./oboro-skills-pr-inspect.md) |
| スキルとプラグインの棚卸し | 毎日 09:00 | `claude` | あり | [skills-and-plugins-inventory.md](./skills-and-plugins-inventory.md) |
| スキルとプラグインの週次点検 | 毎週日曜 09:00 | `claude` | なし | [skills-and-plugins-weekly-audit.md](./skills-and-plugins-weekly-audit.md) |
| プラグイン定期更新（pstack・mattpocock・ponytail・agy・orca） | 毎日 04:00 | `claude` | なし | [plugin-daily-update.md](./plugin-daily-update.md) |
