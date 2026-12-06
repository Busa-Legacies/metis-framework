# Design Rules Checklist — /qa-ui

Authoritative source: `docs/design-guidelines.md` **§0** (canonical; it supersedes the legacy
§§1-9 dark "command surface" identity). Every rule below cites the §0 subsection it comes from.
If this file and §0 diverge, §0 wins and this file is the bug: fix it in the same pass.
`scripts/test-qa-ui-rubric.py` fails when this file cites a §0 heading that no longer exists or
brings back a retired legacy rule (monospace-only UI, `#0b0d14` canvas, "never Inter").

Retired with the legacy identity (do NOT score these): monospace for all UI text, near-black
`#0b0d14` canvas, top-edge `border-hi` elevation, gradient primary buttons, staggered card entry,
the 9px T1 label, 4-accent budget.

## Category A — Static scan (checkable from source text)

Run the two scanners first, then check the rest by reading the source.

| Rule (§0 source) | How to check | FAIL signal |
|---|---|---|
| Design-lint clean (§0.1, §0.3, §0.6) | `python3 scripts/design-lint.py` | Any `ERROR` line: raw hex in color classes or inline styles, flat black, retired amber/cyan, white-on-ink in dark, leading Roboto/Arial/Helvetica, `window.confirm` |
| Contained text padding is one of three sizes (§0.4b) | `python3 scripts/contained-text-padding-scan.py <dir> --list --strict` | Filled or bordered text that is not Small `px-2 py-1`, Regular `px-3 py-2` or Box `p-3`. Tighter and roomier both fail. Exception: a count on an icon |
| Colors through tokens (§0.1) | `bg-[#…]`, `text-[#…]`, inline hex | Raw hex instead of `var(--blue)` etc., so it will not flip in dark theme |
| Gray is never an accent (§0.1) | `gray-`, `zinc-`, `neutral-`, `stone-` on fills, dots, bars, badges | A gray fill or indicator. Neutrals are blue-slate (`--ink-2`, `--ink-3`, `--line`) and only for text and hairlines |
| Primary action is blue; violet only for Claude identity or Approve (§0.1, §0.2) | Primary button classes | A violet or other-hue generic CTA |
| UI text is system/Inter sans; mono only for code, terminals, task IDs, lane/model names (§0.3) | `font-mono`, `font-family: …mono` on general UI text | Monospace on labels, body, buttons or headings |
| Type floor (§0.3) | `font-size` values, `text-[Npx]`, `text-xs` on body | Anything below 11px; body or functional text below 14px; 12px used for anything but uppercase tracked eyebrows and tab labels |
| Light shadows only (§0.6) | `box-shadow`, `shadow-md`/`lg`/`xl` | Anything heavier than `0 1px 2px rgba(0,0,0,.03)` on cards and rows |
| Radius (§0.1) | `rounded-*`, `border-radius` | Cards not 14-16px, buttons not 8px, pills/badges not 6px |
| At most one filled button per row (§0.6) | Sibling buttons | Two or more filled buttons side by side |
| Icons, never emoji (§0.8e, `.claude/rules/design.md`) | Emoji code points in JSX/strings | Any emoji; icons are `lucide-react` or inline `<svg stroke="currentColor">` |
| Icon-only controls carry a label (§0.8b-i) | Icon buttons | Missing `aria-label` (and `title`) |
| Back affordance (§0.6) | Drill-in headers | Not the shared `<BackButton>`, or a bare arrow with no named destination |
| Loading is never blank (§0.8d) | Data-fetching components | No skeleton, or a skeleton gated on bare `loading` instead of `loading && !data` |
| Motion (§0.7) | Motion scan from the `motion` skill | `transition-all`, `ease-in` on UI, `scale(0)`, layout-property transitions, small controls over 150ms, dialogs over 250ms, an ambient animation with no Reduce Motion branch |

## Category B — Runtime (needs a render)

Render at **390px** in **both themes**, plus desktop when the surface has one. Under
`reducedMotion: 'reduce'` for anything that moves.

| Rule (§0 source) | Check method | FAIL signal |
|---|---|---|
| Both themes render (§0.1) | Render with light and dark | Text vanishes, a hairline glares, or a color does not flip |
| No sideways overflow at 390px (§0.8) | `document.documentElement.scrollWidth <= clientWidth` | Horizontal page scroll, a header cluster running off the edge |
| Boxes use the full width (§0.4c) | Right edge of each bordered or filled box at 390px | Blank space to the right of a box that does not share its row; orphan chips on a second line; space reserved for a hidden control |
| Contained text band (§0.4b) | Look at each chip, button and callout | The edge touches or nearly touches a letter |
| Touch targets (§0.8, §0.6) | Bounding boxes of controls | Anything tappable under 44px |
| Primary action reachable without scrolling (§0.8e) | First viewport at 390px | The main Save/Confirm only reachable by scrolling and not sticky |
| Drill-in (§0.6) | Tap each summary card or tile | A card with a richer view that is not clickable as a whole |
| Contrast | Contrast ratio | Text below WCAG AA (4.5:1) on its surface |
| Preview pane (§0.8f, preview surfaces only) | Capture at 525px and 390px | Content under 85% of the pane, header `scrollWidth > clientWidth` |

## Color tokens (reference, §0.1)
- Primary action / Review: `--blue` `#2563eb` (soft `--blue-soft`)
- Decide / waiting: `--amber` `#b45309`
- Needs-you / Blocked: `--rose` `#be123c`
- System-healthy: `--green` `#15803d`
- Neutrals: `--ink` `#0f1b2d` / `--ink-2` `#465a76` / `--ink-3` `#8494b0`, `--line` `#e4eaf3`, `--canvas` `#f5f7fb`, `--card` `#ffffff`, dark rail `--rail` `#0f172a`
- Violet (`--violet`) only for Claude agent identity and the Approve action type.

## Type scale (reference, §0.3)
- Body and functional text: 14px, line-height 1.5 (the floor)
- Briefing H1: 22px, `-.01em`
- Uppercase `.1em`-tracked eyebrows and tab labels: 12px, `--ink-3`
- Micro-badges and counts: 11px (hard minimum)
- Font: system/Inter sans; mono (`ui-monospace`, `SFMono`, `Menlo`) only for code, terminals, task IDs, lane/model names

## Category C — AI-slop anti-pattern rules (#979, from Impeccable CLI v3.3.0)
Source: `github.com/pbakaus/impeccable`, diffed `cli-v3.2.0` → `cli-v3.3.0`
(`cli/engine/registry/antipatterns.mjs`). These are general AI-generated-UI tells,
not metis-specific — they apply on top of Category A/B above, on any target.

### C1 — static-checkable (fold into Step 1 grep pass)
| Rule | How to grep/check | FAIL signal |
|---|---|---|
| Decorative blinking cursor | `@keyframes` named blink/caret/cursor + hero/landing markup | Animated fake text-cursor outside a real input field (advisory) |
| Off-ramp font size | Literal `font-size` values vs the §0.3 scale | A size not in the §0.3 scale (22 / 14 / 12 / 11px, see Type scale above) |
| Auto-scrolling marquee | `<marquee>`, `animation: scroll`/`marquee`, infinite-loop keyframes on a logo/text strip | Continuously auto-scrolling content with no user control |
| Decorative pulsing status dot | `@keyframes pulse` on a small dot element | Pulse animation on an indicator not wired to genuinely live/changing data |
| Radial-gradient background halo | `radial-gradient(` in a background | Saturated-center-to-transparent chromatic wash used as ambient glow |
| Repeated container text | Same literal string 3+ times inside one card/panel block | Redundant label/status baked into every slot of a template |
| Shape-assembled illustration | Large inline `<svg>` with many `<circle>/<rect>/<path>` primitives in a hero | Hero-scale "illustration" built from primitive shapes instead of real artwork |
| Heading rhythm | Compare heading `margin-top` vs `margin-bottom` in CSS | Space above a heading ≤ space below it — section reads as captioning the block above |

### C2 — render-confirm (Step 2 category B, opt-in)
| Rule | Check method | FAIL signal |
|---|---|---|
| Content invisible at rest | Compute visibility after reveal handlers settle | Text stuck at `opacity:0`/`visibility:hidden` — failed-reveal signature |
| Cards flush against scroller edge | Rendered inset on both sides of a horizontal scroller | Cards flush on one edge, gutter on the other — panel wider than its clip box |
| First-viewport column overflow | Rendered height of sibling columns in the opening section | One column runs far past the fold while its sibling fits in one viewport |
| Uncaught script error on load | Console/page-error listener during render | Any uncaught JS exception — fix before judging anything else, can hide most of the page |
| Text occluded by overlap | Rendered bounding-box overlap between text and an opaque layer | Text partially painted under a box/second text run |

### Diversity check — adapted from Impeccable v4's direction-by-dice (not installed as a tool)
Impeccable v4 (`skill-v4.0.2`) forces design-space diversity for *generation* by rolling a
seed against 188 reviewed "worlds" and dealing 6 challengers, so a single model pass can't
converge on the same three fonts and a cream background. We don't run the actual seed+roll
CLI here (`/qa-ui` is a scorer, not a generator) — the transferable principle is: **a Tier 2
subjective/taste call from a single pass is a converged opinion, not a verdict.** When a
category-B item is genuinely a judgment call (not a hard rule), note in the scorecard that it
reflects one read and, where feasible, sanity-check it against at least one alternative
treatment before marking `DEFERRED (human)` or PASS — don't let a single-pass read stand in
for taste-diversity the way a seeded challenger set would.
