---
name: Plan
slug: plan
version: 1.0.0
description: "Produce a durable, reviewable build plan (docs/plans/PLAN-<slug>.md) — inspect the repo FIRST, scout best practices, write the ordered plan that /build gates on."
effort: xhigh
argument-hint: "[task]"
triggers: ["plan the build", "plan the buildout", "plan the feature", "plan the migration", "plan the integration", "plan the refactor", "write a plan", "build plan", "implementation plan", "lets plan the", "architecture", "buildout", "migration", "how should we build", "spec this", "design doc"]
phase: 2
---

<!-- public-skill: plan/plan -->
Prevents: building on a guessed picture of the system (the plan says one framework, the repo uses another) and finding the failure you could already have seen after the code is written.

Use when: the work is bigger than one session, touches shared or user-facing code, moves data, or spans several files with an order that matters.
Not for: one-file mechanical edits, config one-liners, pure research with nothing to build.

## Step 1: Read the repo first
- Open the code and config the work touches. Find the real stack, entry points and the patterns already in use. Never guess them.
- List what exists that the plan can reuse or extend, and any file the request names that does not exist.
- This becomes the plan's **Current state** section. Every claim there points at a path.
- Current state only describes. Write what exists and how it works today; keep every proposal, critique and "should" out of it, for Approach. A current state mixed with opinions hides what is actually there. Where two sources disagree (a task marked done, code that lacks it), state both facts side by side with no verdict; the verdict and what follows from it go in Approach.

## Step 2: Check the approach
Name the one or two facts that decide the approach (an API's limits, a library's behaviour, how the repo already solves a neighbour problem). Check each (read the docs or the code, or use the `research` skill) and note the answer with its source. Unknown after checking: say so and plan a spike for it.

## Step 3: Write the plan
Create `docs/plans/PLAN-<slug>.md`:

```markdown
# Plan: <title>
Status: draft            # draft | approved | done
## Goal              one sentence a stranger could test
## Current state     what exists today, each point with a path
## Approach          the chosen shape, and the alternative rejected with its why
## Phases            ordered; each one:
### Phase 1: <name>
- [ ] <change>, in <files>
Automated checks: `<command>` (tests, type check, a probe) that exit 0 when the phase is done
Manual checks: <what a person must look at>, or none
## Risks             or the premortem (Step 4) for risky work
## Verification      the tests, probes or renders that prove done
## Out of scope      what this plan will not do
```

Keep it a decision record, not an essay. A section with nothing to say gets one line saying so.

Every phase needs at least one automated check a builder can run without asking. The checks are how a build resumes: it starts at the first phase whose checks do not pass, ticks the boxes as it goes, and does not start the next phase while a check is red.

## Step 4: Premortem (risky work only)
Run it when the work moves data, changes a schema, touches auth or money, is hard to roll back, or spans more than three phases.
1. Assume it is three months later and this shipped and failed. Write the three most likely reasons, each specific enough to test.
2. For each: the earliest signal it is happening, and the mitigation now in the plan (a test, a phase reorder, a flag, a backup).
3. A failure with no mitigation is either accepted in writing with its why, or the plan changes.

## Step 5: Four-lens review
One pass per lens, one line each, against the written plan:
- **Owner:** is this the right problem, and the smallest version that solves it?
- **Engineer:** does the approach fit what exists; what breaks under load, failure or concurrency?
- **User:** what do they see first, and where do they get stuck?
- **Operator:** how is it verified, rolled back, and noticed when it breaks at night?

A lens that finds nothing says so in one line. A finding edits the plan; it does not become a footnote.

## Step 6: Approve and link
- Share the plan file for review and ask one question: approve, adjust, or discard (AskUserQuestion in Claude Code, approve first).
- Approved: set `Status: approved`. The plan is now the contract for `decompose` and the build.
- Add the plan path to the task's `notes` in the task store.

## Done when
- `docs/plans/PLAN-<slug>.md` exists with every section, and Current state cites real paths and holds no proposals.
- Every phase has a runnable automated check.
- Risky work has a premortem with a signal and a mitigation per failure.
- All four lenses ran, and their findings are in the plan.
- The human approved it, and the task links to it.

The lens pass draws on garrytan/gstack plan reviews (MIT). The describe-only current state and per-phase checks draw on humanlayer's create_plan and implement_plan commands (Apache-2.0).
<!-- /public-skill -->

## In Metis

Where a step above is generic, this section says how it runs here; on any conflict this section wins.

- Pre-flight: no argument means stop with `Usage: /plan <task description or #NNN>`. Resolve a kebab `<slug>` from the task title.
- Step 1b, current-state doc (premortem-qualifying work, tier T1+, or more than ~5 files): write the Step 1 findings to `docs/research/<date>-<slug>-current-state.md` BEFORE deciding anything. Fan the reading out to `readonly` or `Explore` subagents, one per area, told to describe only (what exists, where as path:line, how it connects): no critique, no plan. Judging happens in later steps from the doc. From humanlayer research_codebase.
- Step 2: the check runs on the scout lane: `scripts/dispatch --agent scout --work-type research --timeout 600 --message "<question + Step 1 findings>"`, shown under `**scout →**`. If scout errors, flag the research gap and continue.
- Step 3: use `plan-template.md` in this skill folder (it adds per-phase Automated checkboxes that `/build` resumes from) instead of the inline template.
- Step 3, metric: the template's `## Success metric` is the quantify-over-text check (`docs/process/quantify-over-text-standard.md`). Fill it for a loop, framework, eval, or lane before Step 6; a plan with it empty does not get `approved`.
- Step 6: publish anything longer than a screen to Studio Previews with `scripts/metis-artifact-publish.py`, then ONE `AskUserQuestion` with the goal, phases and open decisions written into it. Link the plan on a governed task with `python3 scripts/update-tier1-state.py task-update` adding the plan to `mainFiles`, plus `verificationMethod` and `doneWhen.criteria` from the plan.
- `/plan` never builds: hand the build to `/build`. Do not commit here; `/checkpoint` does. Plans live in `docs/plans/`, never `docs/process/`; a plan whose task is done is a RETIRE candidate for `/file`.
