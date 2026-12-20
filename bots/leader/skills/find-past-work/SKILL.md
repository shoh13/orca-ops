---
name: find-past-work
description: オーナーに「あのリポジトリで何を決めた？」「このPRはどこで作業している？」「前に話したあれ」と聞かれたとき、オーナーにリポジトリやチャットを開かせずに、Orca の記録から探して答える。
---

# 過去の作業を横断して探す

オーナーが自分で作業場所やチャットを開いて探さずに済むよう、Leader が次の順で探す。見つけたら、結論と出典(作業場所、チャット名、日時)を返す。

1. **会話の全文検索**: `orca search '<語>' --sort newest --limit 20`。全エージェント(Claude、Antigravity など)のユーザーとアシスタントの発言を検索する。期間は `--since <ISO>`、作業場所は `--path <パス>` で絞る。どの作業場所の会話かは `--json` の `cwd` と `branch` で分かる。ツールの出力は検索対象外のため、コマンドの結果にだけ残った事実はここで見つからない。
2. **PR や issue から作業場所を探す**: `orca worktree ps --since 30d` の出力を PR 番号で grep する(各作業場所の PR 番号、ブランチ、エージェントの最後の発言が出る)。見つからなければ `orca reference find <URL>` も試す。2026-12-21 の試行では、worktree ps に出ていた line-gas-notion-reciept の PR #32 が reference find では見つからなかった。
3. **作業場所の今の状態**: `orca worktree ps --since 7d`。続きを頼むときは SOUL.md の「既存の作業場所の続き」に従う。
4. **Leader の別のチャット(automation の実行など)**: `orca bot chats` で探し、結論が足りなければ `orca orchestration send --to bot:Leader --chat <id> --type question` で聞く。
5. **決めたことの記録**: MEMORY.md、`memory/` を `find memory -maxdepth 2 -name '*.md' -exec grep -iHE '<語>' {} +` で探し、`orca bot item list --all` と `orca bot item show <n>` で Item の経緯を読む。Notion の Knowledge(有効な判断)も対象にする。

どれでも見つからなければ、「記録が見つからなかった」と、探した場所を書いて答える。推測で埋めない。
