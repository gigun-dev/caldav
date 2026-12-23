# Claude Code / Codex の共有設定

`AGENTS.md` は `CLAUDE.md`、`.agents/skills/*` は `.claude/skills/*`、パス別 `AGENTS.md` は
`.claude/rules/*.md` への symlink で共有する。共有元だけを編集する。

作業開始時は todo スキルで `todo ready` を読み、該当 ADR・modeling・RFC 原文・project skill を確認する。
タスクは `todo.txt` / `done.txt`、設計判断は `docs/adr/`、知識・検証結果は専門 docs に置く。
過去の作業経緯は Git 履歴を参照する。

SessionStart の設定とスクリプトは撤去済み。`.codex/config.toml` の Proxyman / Xcode MCP 設定は維持する。
push 前の git hook は置かない。検査は CI と、配備の先頭の `bun run check` で行う。

Claude の個人権限設定・memory・session JSONL は共有しない。
移行対応は [harness-migration.md](../docs/harness-migration.md) を参照する。
