@AGENTS.md

## Claude Code specifics
- Subagent `qsr-reviewer` (.claude/agents/qsr-reviewer.md) reviews money, RLS and Toast changes.
- The PreToolUse hook `.claude/hooks/guard_qsr_invariants.sh` blocks deprecated Flutter imports, raw colors in feature code and UPDATE/DELETE on immutable ledgers.
- Sprint workflow: `.agents/skills/build-qsr-sprint/SKILL.md`.
