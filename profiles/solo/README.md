# Profile: solo

One person, one Mac, working with an AI assistant (Codex today; Claude optional) in a private repo. Built from the first real beta install and kept in step with it.

## What it gives the person
- `AGENTS.md`: the one contract every assistant reads (`CLAUDE.md` imports it).
- Plain-English playbooks with skills in both `.agents/skills/` (Codex) and `.claude/skills/` (Claude): start the day, wrap up, add a task, interview me.
- A markdown task list (`board/TASKS.md`) instead of the governed task engine.
- `setup/bootstrap.sh`: idempotent Mac installer with a 5-check self-test.
- `scripts/privacy-check.sh` (also run in CI): blocks SSN, card, and account numbers, keeps the two skill folders identical, and gates any project that ships a `PERMISSION.template.md` until its `PERMISSION.md` exists.

## Packs (pick any)
| Pack | Adds |
|---|---|
| `real-estate` | Deal template (intake, underwriting with a source per number, investor update) and the look-at-a-deal playbook |
| `personal-admin` | Personal admin folder with the no-account-numbers rule |
| `learning` | A first-week guided path |
| `confidential-org` | A permission-gated folder for an employer's confidential work, with a local-only area that never gets committed |

## Create a workspace
```bash
init/metis-init --profile solo --answers answers.json
```
Run the 15-minute intake in [`INTAKE.md`](INTAKE.md) first; `answers.example.json` shows every field. This renders the profile, vendors the framework at `metis-core/`, creates the private repo `<owner>/<repo>` and pushes. It does not invite anyone: it prints the invite command to run once you have the person's GitHub username. Then send them `setup/bootstrap.sh` and `SETUP.md`.

Render only (no git, no GitHub): `python3 init/render-profile.py --profile solo --answers answers.json --out DIR`.

Before a release: `init/smoke-codex.sh <workspace>` checks that a fresh workspace answers "good morning" from its own playbook.
