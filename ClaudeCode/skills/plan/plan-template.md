# Plan Template — docs/plans/PLAN-<slug>.md

```markdown
# Plan — <task title>  (<#NNN if governed>)

**Status:** draft
**Created:** <YYYY-MM-DD> by <agent>@<machine>
**Task:** <#NNN or "ad-hoc">

## Goal (what + why)
<one-paragraph: the outcome and the reason it matters>

## Current state (READ, not guessed — Step 1)
<what the repo actually does today: real stack, entry points, existing patterns to reuse. Cite file paths.>

## Approach (chosen + alternatives weighed)
<the path you'll take, and the 1-2 alternatives you rejected and why — grounded in scout research>

## Phases (ordered; each one shippable on its own)
Single-phase work keeps one phase. `/build` ticks the boxes in this file as it goes and resumes from the first unchecked box.

### Phase 1: <name> → <lane/owner: smith/scout/warden/claude>
Changes: <files and what changes>
- [ ] Automated: <command an agent runs, with the expected result, e.g. `pytest tests/test_x.py` passes>
- [ ] Automated: <...>
- [ ] Manual: <what only a person can confirm, e.g. the chart reads correctly on a phone; omit if none>

### Phase 2: <name>
...

## Out of scope
- <what this plan deliberately does NOT do, so the build and the review don't drift into it>

## Agreed test points
- <the seams where behaviour is checked: which interface, which inputs, which observable result>

## Acceptance stories
- As <who>, when <situation>, I <can/see> <observable outcome>.
<!-- Each story becomes one doneWhen.criteria entry on the task (Step 5); the arbiter judges against them. -->

## Files touched
- <path> — <create/edit, what changes>

## Verification / done-when
<the concrete check that proves it works — feeds the task's verificationMethod>

## Success metric
<one number, the command that reads it, and the value that means it works, e.g. `scripts/reasoning-metrics.py` approval rate >= 80% over 30 rated decisions. Required for a loop, framework, eval, or lane; `n/a (qualitative)` with the reason for creative or taste work>

## Risks & open questions
- <risk or unknown that could change the plan>

<!-- For QUALIFYING work (tier>=T1, blast-radius, or a buildout/migration/integration —
     see docs/process/premortem-standard.md) REPLACE the line above with a full ## Premortem
     block. A qualifying plan is not `approved` until the premortem is filled. -->
```

## Notes on the template
- **Current state must be read, not guessed.** Cite actual file paths. A plan with "I assume the stack is X" in this section is invalid.
- **Approach must weigh alternatives.** "I chose X" with no rejected alternatives is a decision with no reasoning — future sessions can't tell if the alternative was considered or missed.
- **Success metric before building.** A loop, framework, eval, or lane names the number that tells us it works before it ships (`docs/process/quantify-over-text-standard.md`); a plan for one with that line empty is not `approved`. Creative and taste work writes `n/a (qualitative)` and why.
- **Verification must be concrete.** "It works" is not verifiable. "curl http://localhost:8080/api/all returns `system.cpu_pct` field" is.
- **Premortem for big work.** If the task qualifies under `docs/process/premortem-standard.md` (tier≥T1, blast-radius, or buildout/migration/integration), the `## Risks & open questions` line is upgraded to a full `## Premortem` block — a 10-min "assume it shipped and failed, what killed it?" pass. The plan gate and premortem gate clear together.
- **Out of scope is a fence.** Name the tempting adjacent work you are not doing; reviews check the diff against it.
- **Phases split automated from manual checks.** Automated checks are commands an agent runs and must pass before the next phase. Manual checks are only what a person must see; keep them few. Checkboxes live in this file so a fresh session resumes mid-plan (from humanlayer's create_plan/implement_plan).
- **Test points before code.** Agree where behaviour is observed (the interface is the test surface); red-first writes its failing tests at these seams.
- **Stories are the done-when.** Each acceptance story is copied verbatim into the task's `doneWhen.criteria`, so "done" is judged against what was agreed, not what was built.
- **Keep it tight.** A plan is a decision record, not a design doc. Each section should be scannable in 30 seconds.
