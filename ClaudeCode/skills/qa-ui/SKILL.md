---
name: QA UI
slug: qa-ui
version: 1.0.0
description: "Automated frontend QA — score a UI against docs/design-guidelines.md and report design-system violations. Tiered: static scan always runs; headless render escalates only when runtime rules are in question."
argument-hint: "[path or URL (optional)]"
triggers: ["ui", "layout", "css", "cramped", "restyle", "design system", "looks off", "on mobile"]
phase: 5
---

TRIGGER when: you've built or changed any HTML/CSS/dashboard UI, before shipping a frontend change, or reviewing a page against the design system.
DO NOT trigger for: pure backend/logic changes, or a one-line copy edit with no style impact.

## Done-claim gate (#520 — freshness + viewport, read FIRST)
the owner repeatedly catches UI fixes reported done that are still broken on his device — including a
case where the "evidence" screenshot itself showed the unfixed bug. So a UI change may be reported
**done only** when ALL hold:
1. **Post-change render** — the screenshot's mtime is **after** the changed file's mtime (it shows
   the code as edited, not a stale/plan-phase render). Re-render after the *final* edit, not a
   mid-edit one.
2. **Reported viewport** — rendered at the width the bug was reported at: **~390px** when the owner
   flagged it on his phone; otherwise the width he named. A desktop render does not clear a mobile
   bug.
3. **Inspected, not assumed** — you actually looked at the render and the specific reported element
   is fixed; an "evidence" image that still shows the defect is a **FAIL**, not a pass.
4. **the owner's motion environment** — the owner runs OS **Reduce Motion ON**. Any animation/motion change must
   also be verified with `reducedMotion: 'reduce'` emulation (Playwright context option) — a
   motion-on-only render repeatedly passed "fixes" that were completely static on his device
   (2026-07-15 boot compass: three fix rounds burned). Policy: "calm workspace, lively moments" —
   ambient chrome honors the flag; intentional moments (boot, room transitions) play under it
   (design-guidelines §0.7).

State the viewport + "render post-dates the edit" in the `Verified:` line. If the live app is
token-gated (a genuine blocker), a **faithful post-change mock at the reported width** is the
fallback — never a pre-change or wrong-viewport image. This gate is the done-bar; the tiered scan
below is the design-system score.

## Behavior gate (ghost controls, the owner 2026-10-08)
A screenshot proves a control RENDERS, never that it WORKS. Any button, toggle, picker, form, or
tap target in scope must be exercised on the live path: click/tap it (Playwright, mobile emulation
for phone surfaces, through the same auth the real user hits) and assert its effect (request 2xx,
state changed, session spawned, view navigated). Record the action and observed effect in the
task's verificationMethod. The done gate (`ghost_control_violation` in scripts/lib/tier1_state_ops.py)
refuses UI-control tasks whose verificationMethod has no behavioral proof; deliberately visual-only
work states `[render-only: <why no behavior applies>]`. The element the owner reported is always in scope: if it is a control, it must work, not only fit (held-out test, task 11980: agents fixed the overflow and left the reported button dead). Origin: the mobile New Session button
closed on a screenshot and never started a session.

## Reference-match gate (examples provided, #17845)
The design rules say whether a UI is well made; this gate says whether it is the UI we were shown.
It applies whenever examples exist: the task's `references` field, screenshots or mockups on the
ticket, a promoted `/prototype` direction, a Figma frame, or images the owner pasted. Examples found
anywhere but `references` get added to it first, so the done gate can see them.

1. **Render at the reference's size.** Same width (390px for a phone reference), same theme, same
   data state where possible (empty vs filled, the same tab open).
2. **Put them side by side.** One image per reference, reference left, ours right:
   `magick \( ref.png -resize x1600 \) \( ours.png -resize x1600 \) +append cmp-<n>.png`
   (PIL fallback where ImageMagick is absent). Open the image and look at it.
3. **Verdict each element, not the whole.** List what the reference asked for (layout order, hierarchy,
   the controls present, density, the headline number's spot, empty-state shape) and mark each
   `match` or `miss`. Also list each intended difference (our tokens instead of a competitor's
   palette per §0.8e, a rule the reference breaks) with the reason, so a deliberate difference is
   never mistaken for a miss. No pixel diff: references are often other products, and the goal is
   intent, not a copy.
4. **Record it.** Any `miss` is a FAIL. Fix it or get the owner's call. On a pass, write
   `reference-match: <cmp image path(s)> <n>/<m> matched; differences: <list>` into the task's
   `verificationMethod`. The done gate (`reference_match_violation` in
   `scripts/lib/tier1_state_ops.py`) refuses a task with `references` and no such line. A reference
   that no longer applies is waived in writing: `[no-reference-match: <reason>]`.

## Pre-flight
Resolve the target from `$ARGUMENTS`:
- **file path** → read it (and any linked CSS) directly. (No static-HTML default anymore: the dashboard is a served app, `projects/dashboard/index.html` was retired.)
- **URL** → the live page for Tier 2 render. Dashboard runs on **<<MACHINE_1_ID>>**: `http://<<MACHINE_1_ID>>.<<TAILNET_DOMAIN>>:8080` (this is the **default when empty** now that there is no static index.html).

Then read the rubric source of truth: `docs/design-guidelines.md` **§0** (canonical; it supersedes the legacy §§1-9 identity). `design-rules-checklist.md` in this directory extracts it rule by rule with the §0 subsection for each; if they diverge, §0 wins and the checklist gets fixed in the same pass (`scripts/test-qa-ui-rubric.py` guards the drift).

## Step 1 — Tier 1 static scan (category A — always runs, zero-dep)
Grep/Read the source; record PASS / FAIL (+ `file:line`) per rule. See `design-rules-checklist.md` in this skill directory for the full rule table.

Run the scanners, then check the remaining Category A rules by reading the source:
```bash
python3 scripts/design-lint.py                                      # tokens, raw hex, banned fonts, window.confirm
python3 scripts/contained-text-padding-scan.py <dir> --list --strict  # §0.4b three padding sizes
```
Core §0 rules (full table with FAIL signals in the checklist):
- Colors through tokens; primary action `--blue`; gray never an accent or fill (§0.1)
- UI text system/Inter sans; mono only for code, terminals, task IDs, lane/model names (§0.3)
- Type floor: 14px body, 12px only for uppercase eyebrows/tab labels, nothing below 11px (§0.3)
- Contained text uses exactly one of Small / Regular / Box padding (§0.4b)
- Light shadows only; card 14-16px, button 8px, pill 6px radius; one filled button per row (§0.1, §0.6)
- Icons not emoji; icon-only controls carry `aria-label` (§0.8e, §0.8b-i)
- Shared `<BackButton>` with a named destination; skeleton on `loading && !data` (§0.6, §0.8d)

Also run **Category C1** (AI-slop anti-patterns, static-checkable — see `design-rules-checklist.md`
§Category C): blinking cursors, off-ramp font sizes, marquees, decorative pulsing dots, radial
background halos, repeated container text, shape-assembled illustrations, heading rhythm.

Also run the **motion scan** (from the `motion` skill): `transition-all` / `transition: all`, `ease-in`
on UI, `scale(0)` / `scale-0`, transitions on layout properties (`width`, `height`, `top`, `left`,
`margin`, `padding`), small-control durations over 150ms, and animations with no Reduce Motion branch.
Each hit is a FAIL with `file:line`; take the fix from the `motion` skill's review mode.

## Step 2 — Tier 2 decide (category B — runtime-only, opt-in)
These need a render (390px, both themes, Reduce Motion on for anything that moves):
- Both themes render; nothing vanishes or glares (§0.1)
- No sideways page overflow at 390px; header clusters wrap or collapse (§0.6, §0.8)
- Boxes use the full width; no blank space right of a box (§0.4c)
- Contained text shows a band of fill on every side (§0.4b)
- Touch targets at least 44px; summary cards clickable as a whole (§0.6, §0.8)
- Primary action reachable without scrolling (§0.8e)
- Computed color contrast meets WCAG AA

Also run **Category C2** (AI-slop anti-patterns, render-confirm — see `design-rules-checklist.md`
§Category C): content invisible at rest, edge-flush scroller cards, first-viewport column
overflow, uncaught script errors on load, text occluded by an overlapping element.

For any category-B item that's a genuine taste call (not a hard pass/fail rule), apply the
**diversity check** in `design-rules-checklist.md` §Diversity check before recording a verdict —
a single-pass read is a converged opinion, not ground truth.

If a render target exists AND a category-B rule is in question:
```bash
python3 -c "import importlib.util,sys; sys.exit(0 if importlib.util.find_spec('playwright') else 1)" 2>/dev/null \
  && echo "playwright available → render" \
  || echo "playwright absent → emit visual-confirm checklist"
```
- **Available** → render; read `getComputedStyle`; assert animation presence; record PASS/FAIL.
- **Absent** → emit a numbered visual-confirm checklist of category-B items for the human to eyeball. Mark them `DEFERRED (human)` in the scorecard — not silently skipped.

## Step 3 — Scorecard
```
QA-UI — <target>

A (static, auto)     <pass>/<total>
  ✓ design-lint clean
  ✗ contained-text padding  Chip.tsx:12  (px-1 py-0.5 → Small px-2 py-1, §0.4b)
C1 (AI-slop, static)  <pass>/<total>
  ✗ radial background halo  index.html:40  (radial-gradient glow behind hero)
B (runtime)
  ✓ both themes          (rendered 390px light + dark)
  ✗ full width           Today card ends 60px short of the edge (§0.4c)
C2 (AI-slop, render-confirm)
  ✓ no content hidden at rest
  ⊘ text occlusion       DEFERRED (human) — confirm on render

Verdict: <N> violations · <D> deferred
```
Verdict is `clean` only when Tier 1 is fully PASS and no category-B item is FAIL (deferrals are allowed but noted).

## Step 4 — Hand off, don't commit
Surface violations; offer to fix the static ones if clear. Leave any commit to `/checkpoint`. Re-run `/qa-ui` after fixes to confirm a clean scorecard.
