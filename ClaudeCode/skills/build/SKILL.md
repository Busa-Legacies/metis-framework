---
name: Build
slug: build
version: 1.0.0
description: "Research-first build gate — scout best practices first, then route to smith for implementation. Enforces the plan gate for non-trivial work."
effort: xhigh
argument-hint: "[feature]"
triggers: ["build a", "build the", "build out", "implement a", "implement the", "add a feature", "integrate", "refactor", "wire up", "built out", "should also allow", "add updated"]
phase: 4
---

TRIGGER when: building any non-trivial feature, integration, config change, or refactor.
DO NOT trigger for: mechanical one-file edits (just route to smith directly).

## Pre-flight
If `$ARGUMENTS` is empty, stop: `Usage: /build <feature or task description>`.

## Step 0 — Plan gate (non-trivial work)
Check for an approved plan first:
```bash
ls docs/plans/PLAN-*.md 2>/dev/null | xargs grep -l "Status:.*approved" 2>/dev/null
```
- **Approved plan matches this task** → read it; its Approach + Phases drive the smith prompt in Step 3. Build one phase at a time: start at the first unchecked box, tick each box in the plan file as its check passes, and do not start the next phase until every Automated check of the current one passes. Skip the redundant scout pass. **Premortem check:** if this task qualifies under `docs/process/premortem-standard.md` (tier≥T1, blast-radius, or a buildout/migration/integration), the plan must contain a filled `## Premortem` block — if it's missing, treat the plan as not-yet-approved and add the premortem before building.
- **No approved plan + feature/integration/non-trivial refactor** → STOP; recommend `/plan <task>` first (the #065 "guessed the stack, build failed" guard). For **qualifying big work**, the scout pass in Step 2 runs as a **premortem pass** ("assume it shipped and failed — what killed it?") whose output fills the `## Premortem` block. Proceed without a plan only if the user explicitly says to.
- **Mechanical edits** → skip this gate entirely.

## Step 1 — Classify the task
- **Mechanical edit** (rename, format, add a flag, one-line fix, boilerplate, a config block, a test or doc from a clear spec) → print `→ Routing directly to smith (mechanical task)` and jump to Step 3. This is the direct smith path that the old `/forge` skill gave.
- **Non-trivial** (new feature, integration, config change, refactor, anything where approach matters) → run scout first. Unless Step 0 already supplied an approved plan — in that case, go to Step 3.

## Step 2 — Scout research pass
Frame a targeted research question (approach, patterns, library choices, gotchas — not implementation detail):
```bash
scripts/dispatch --agent scout --work-type research --timeout 600 --message "<research question from $ARGUMENTS>"
```
Show findings under `**scout →**`.

Write a short decision summary (key findings in 1-3 bullets, the chosen approach, significant tradeoffs or gotchas) as visible text, then keep going: no `Proceed?` pause (question-first doctrine; the plan approval in Step 0 was the human gate). If the findings contradict the approved plan or surface a one-way door, that is a direction call: stop and ask it as one `AskUserQuestion` with a recommended default.

**Scout gate (always, attended or not):** the arbiter verifies the scout artifact before smith consumes it (#5460). Save the scout output to a file and run:
```bash
python3 scripts/hop-verify.py --stage scout --goal "<the research question>" --artifact /tmp/scout-out.md --hop-id "<task id>:scout"
```
- exit `0` → proceed to Step 3.
- exit `2` → re-run scout ONCE with the printed `ITERATE_PROMPT` appended, re-verify; a second `2` stops the chain.
- exit `3` (reject) or `4` (arbiter unreachable, fail-closed) → stop; report the artifact + verdict. Never build on an unverified intermediate.
The same gate applies to any fork→fork handoff in unattended work: `--stage fork --artifact <the on-disk output the next fork would read>`.

## Step 3 — Smith implementation
Construct a precise smith prompt incorporating `$ARGUMENTS` + the recommended approach + relevant constraints/file paths:
```bash
scripts/dispatch --agent smith --work-type implementation --files <comma-separated target files> --timeout 600 --message "<implementation prompt>"
```
Show output under `**smith →**`.

## Step 4 — Apply and verify
- **File content or code** → apply it in the task's worktree without asking. Run the quick checks (the touched module's tests, a lint or type check) after each change, and the full suite once before you claim done. Revert and report if the full suite goes red and the cause is not obvious.
- **Plan or prose** → write it where it belongs and continue.
- **Plan does not match the repo** (a file, function or behaviour the plan assumes is not there or works differently) → stop that phase and report in this fixed shape, then decide or ask:
  ```
  Issue in Phase <N>:
  Expected: <what the plan says>
  Found: <what the repo actually has, path:line>
  Why this matters: <what breaks if we follow the plan as written>
  ```
  A reversible, in-scope adjustment is your call: make it, note it in the plan file, continue. A change to scope or approach is a direction call: ask (from humanlayer's implement_plan).
- **Error** → report clearly; route to `/fix`. A lane error or empty reply → `/syscheck lanes smith` before retrying.
- Stop only for the doctrine's real stops (irreversible, money, external-facing, secrets, prod deploy), asked as one `AskUserQuestion`.

## Notes
- Run scout and smith **sequentially** — never in parallel (single Ollama model).
- Large context: write a handoff file first: `cat <files> > ~/metis-os/workspace/HANDOFF-$(date +%Y%m%d).md` and reference the path in the message.
