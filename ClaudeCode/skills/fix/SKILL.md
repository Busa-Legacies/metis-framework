---
name: Fix Bug
slug: fix
version: 2.0.0
description: "Fix a bug through a quality-controlled workflow: build a red-capable check, minimise, rank falsifiable hypotheses, instrument, fix the root cause (never a band-aid), verify empirically, route the lesson. Auto-fires when anything is broken, failing, erroring, crashing, slow, flaky or regressed."
effort: xhigh
argument-hint: "[bug]"
triggers:
  - bug
  - keeps failing
  - is failing
  - failed to
  - fails to
  - too slow
  - so slow
  - is slow
  - slow to load
  - an error
  - error when
  - throws an error
  - getting an error
  - is buggy
  - still not working
  - still not showing
  - still not fixed
  - still broken
  - broken
  - failing
  - fails
  - exception
  - traceback
  - crash
  - regression
  - regressed
  - not working
  - stopped working
  - flaky
  - hangs
  - debug
  - diagnose
  - doesnt work
  - isnt working
  - not showing
  - arent showing
  - still seeing
  - keeps getting
  - investigate and fix
  - fix this
  - you said you fixed
  - you said you did
  - command not found
  - not seeing
  - doesnt include
  - fix the
  - is ringing
  - dont appear to be working
  - auto selected
  - getting blocked
  - didnt work
  - didn't work
  - still missing
  - still broken
phase: 4
---

<!-- public-skill: build/fix -->
Prevents: fixing symptoms instead of root causes, reintroducing bugs due to lack of verification.

Use when:  
- A bug is reported with a clear symptom (error, crash, regression, flaky behavior).  
- The issue is reproducible and not a one-off typo.  
- The fix requires root-cause analysis, not just a band-aid.  

Not for:  
- Feature development (use plan then build).  
- Trivial typos (just fix them inline).  
- Flaky tooling artifacts not tied to real defects.  

1. Build a red-capable check  
   - Create a tight, fast, deterministic test or script that fails when the bug is present.  
   - Use the minimal reproduction (curl, CLI, test, harness) that asserts the exact symptom.  
   - Rule out flaky tooling or transport noise before assuming a real defect.  
   - Done when: a command exists that goes red on the bug and can be run unattended.  

2. Minimize the repro  
   - Trim inputs, config, callers, and data until only load-bearing elements remain.  
   - Confirm the trimmed version still triggers the bug.  
   - Use the minimal version as the regression test.  

3. Hypothesize and trace root causes  
   - Generate 3-5 falsifiable hypotheses (e.g., "If X is broken, changing Y will fix it").  
   - Trace the failure path through code, data, and layers, ask "why" past the first answer.  
   - Rank hypotheses by likelihood and testability.  

4. Instrument and test  
   - Use debuggers, targeted logs (tagged so they are easy to remove), or probes to test predictions.  
   - Avoid "log everything", focus on boundaries between hypotheses.  
   - For performance bugs, measure first (timing, profiler), then bisect.  

5. Diagnose out loud  
   - State the root cause: "The bug is X because Y; symptom Z is downstream."  
   - If the mechanism isn't clear, return to tracing.  

6. Fix the root cause (no band-aids)  
   - Apply the fix at the correct layer, never suppress symptoms.  
   - Ensure exit codes, errors, and statuses reflect real outcomes.  
   - Fix all layers identified in tracing, not just the symptom.  

7. Verify empirically  
   - Re-run the red-capable check, watch it pass.  
   - Confirm the original symptom is gone and no regressions exist.  
   - Verify real outputs (response bodies, file contents, app behavior), not just status.  
   - Clean up debug logs and harnesses.  

8. Route the lesson
   - Ask what let this bug in, and put the answer where it will fire next time: the regression test (always, from step 2), a lint or type rule, a line in the project's agent notes (CLAUDE.md or AGENTS.md), or an edit to the skill that should have caught it.
   - A design choice behind the fix gets a decision record in `docs/decisions/`.
   - Write the root cause and the lesson in the commit message body.
   - Skip only for trivial typos.

9. Make it catchable
   - If the bug could return silently in production, add a health check or alert for its symptom.
   - If it cannot be detected automatically, say why in the commit message.

## Done when  
- The bug is fixed at the root cause.  
- The fix is verified with a passing check.  
- The lesson is routed (a test, a rule, a note, or a skill edit).  
- A regression check exists, or the reason it cannot is written down.  

Front half adapted from mattpocock/skills diagnosing-bugs (MIT).
<!-- /public-skill -->

## In Metis

Where a step above is generic, this section says how it runs here; on any conflict this section wins.

- Model-invoked: run it whenever something is broken, without waiting for /fix. Debugging stays inline Claude work (the runtime-debugging exception to <<MACHINE_1_ID>> routing); a research sub-question may go to scout.
- Redact as you go: write `<REDACTED>` for auth headers and tokens in anything you show, and drive loops from env vars.
- Pre-flight: an external-service failure (MS365, Notion, ClickUp, an auth flow) means grep the memory index and archive for the service name before the first live retry.
- Step 1: the full menu of check types with when-to-use is in [CATALOGUE.md](CATALOGUE.md). For a remote-access failure, prove the failing layer from both sides (client to service and host-local to service) before widening a bind address, CORS or auth policy, firewall or LaunchAgent environment. Unreproducible = a logged task with the attempts, never a guessed patch.
- Step 2: show the ranked hypotheses in your visible reply before testing; do not block on them.
- Step 4: tag debug lines with a unique prefix such as `[FIX-a4f2]`; cleanup is `grep -rn '\[FIX-<tag>\]'` returning nothing.
- Step 6: no correct seam for a regression test is a finding (an architecture signal), recorded instead of a shallow test.
- Step 7: a persistence-class fix (codesign prompt, keychain or nightly auth, launchd plist, login or auto-launch) is verified across a fresh reboot or new terminal launch.
- Step 8 destinations: a reusable gotcha goes to a `feedback_*` memory file plus its MEMORY.md line; a design decision goes to a decision record in `docs/process/decisions/`. Always also log to the fixes ledger:
  `python3 scripts/fix-capture.py record --class <kebab-class> --root-cause "<why>" --lesson "<one line>" --prevention "<change applied>" --prevention-kind hook|test|healthcheck|lint|schema|doc-rule|memory|refactor|none --task '#NNN' --files a.py,b.py`
  (`python3 scripts/fix-capture.py report` shows recurrence; a class fixed twice with no prevention is a framework gap).
- Step 9: register the detector with `scripts/add-healthcheck.py <name> --cmd "<test>" --bug-ref "#NNN" --fail-detail "<what>" --action "<how to fix>"` (lands in `docs/process/state/health-checks.json`, run by the daily self-heal harness), or record the gap with `--gap "<why>"`.
- `/fix` does not commit: `/checkpoint` does. Update the governed task's state when done.
