---
title: Correction Protocol
type: process
tags: [process, protocol]
related: []
code: []
---
# Correction Protocol

When a correction surfaces (the owner flags a wrong behavior, a verify skill finds a gap, or a retrospective uncovers a pattern), route the fix UP to the governing artifact, not sideways into memory.

## The loop

1. **Fix it at the highest level that holds (the ladder, #17435).** Assume the next session sees only the files it opens, copies the nearest example, and skips any rule that fails nothing. Try each level in order and record why the one above did not work:
   1. **Structural**: make the mistake impossible to write (one owner per piece of state, one supported way per task, delete the old way and every existing copy an agent could imitate).
   2. **Check**: a hook, lint, gate or type that fails, with an error message that names what to do instead (`ClaudeCode/hooks/`, `ClaudeCode/git-hooks/`, `scripts/*-gate*`). If the bad pattern is already common, fail only when a change adds more (ratchet).
   3. **Test**: a regression test that fails on the old behavior.
   4. **Verify**: a runtime proof the session produces (screenshot, recording, harness run).
   5. **Prose**, last and only for judgment calls: a skill step, CLAUDE.md section or process doc. Nothing fails when a session skips it.

   A correction counts as a class once it has happened twice; the first time, fix the instance and log it (`scripts/fix-capture.py record`). **Prove each new check fails on the real past mistake** before trusting it (a failing-first test or a replay of the bad input).

1b. **Register it.** Add or update the row in `docs/process/state/rule-enforcement.json` (level + enforcer paths). A prose row needs a `reason` no cheaper level holds it and a `revisitBy` date; `scripts/rule-enforcement.py check` fails once that date passes, so "accept as advisory" is never permanent. **A correction on a rule that already has a prose row is a repeat: move it up the ladder in the same change**, never add a second sentence. Then `scripts/rule-enforcement.py render` refreshes the table in `lessons-enforcement-audit.md`.

2. **Find the offending line first.** grep the rule files (skills, CLAUDE.md, the process doc, the hook) for the line that allowed or caused the behavior. If one exists, edit THAT line in place; never add a second rule beside a wrong one. Report `fixed: <path:line>`. If none exists, report `checked: <files searched>, no line covers it` and add one where the step lives.

3. **Delta-edit the artifact** (ACE principle: structured incremental update, never a compressing rewrite). Preserve the *why*: context collapse happens when edits strip rationale to save space.

4. **Convert the memory entry to a breadcrumb.** The memory file becomes ≤3 lines pointing at the fix:
   ```
   Corrected in: <artifact path> (commit <short-SHA>)
   Context: <one-line why this correction happened>
   ```
   The artifact carries the fix; the breadcrumb is a map, not a copy.

5. **Log the correction** in the checkpoint/end commit message body so the git roll-up surfaces it.

## Graduation policy

| Layer | Promote when |
|---|---|
| Episodic (git log / daily log) | One-off event, debugging artifact, incident record |
| Semantic memory (`ClaudeCode/memory/`) | Durable + cross-session + non-obvious + not in code/docs |
| Procedural playbook (skills / CLAUDE.md) | The lesson should *change behavior*, not just inform it |

A lesson that belongs in a skill must reach the skill: a memory entry that only influences recall is insufficient for behavioral change.

## What NOT to do

- Never write a memory file as the *primary* fix for a behavioral correction. Memory is recall; skills drive behavior, and checks drive it harder.
- Never leave a workaround with a comment or note justifying it (the next session reads the justification as permission and copies it; 1 timer became 183 at Cursor in five weeks). Fix it, or turn the justification into a check with an expiry.
- Never do a monolithic rewrite of a skill or CLAUDE.md section to incorporate a correction: always a targeted delta. Rewrites cause "context collapse" and "brevity bias" (ACE, arXiv 2510.04618).
- Never leave a correction as a chat note or ephemeral observation: it will not survive context compaction.
