# Automations

Orca で定期実行しているオートメーションの定義一覧です（単発の一時リマインダーは除外）。

| 名前 | スケジュール (`Asia/Tokyo`) | エージェント | precheck有無 | ファイル |
| --- | --- | --- | --- | --- |
| Antigravity 本家 pstack 定期追従 | 毎週月曜 09:00 (`FREQ=WEEKLY;BYDAY=MO;BYHOUR=9;BYMINUTE=0`) | `antigravity` (`gemini-pro-orchestrator-neon`) | なし | [antigravity-pstack-sync.md](./antigravity-pstack-sync.md) |
| oboro-skills の PR 点検 | 毎時 15 分 (`FREQ=HOURLY;BYMINUTE=15`) | `claude` | あり | [oboro-skills-pr-inspect.md](./oboro-skills-pr-inspect.md) |
| スキルとプラグインの棚卸し | 毎日 09:00 (`FREQ=DAILY;BYHOUR=9;BYMINUTE=0`) | `claude` | なし | [skills-and-plugins-inventory.md](./skills-and-plugins-inventory.md) |
| プラグイン定期更新（pstack・mattpocock・agy） | 毎日 04:00 (`FREQ=DAILY;BYHOUR=4;BYMINUTE=0`) | `claude` | なし | [plugin-daily-update.md](./plugin-daily-update.md) |
