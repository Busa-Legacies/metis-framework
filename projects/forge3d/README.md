# Forge3D: code-first 3D design for the Bambu X1C

For someone who prints well but doesn't model well. The agent triages each part
to the cheapest path to the right result:

- **Just build it**: trivially simple parts (spacer, bracket, peg, hook). Faster
  to model than to search, and exactly to spec.
- **Source it**: common objects others have already made well: check
  **MakerWorld** (Bambu's library; profiles open straight in Bambu Studio), then
  **Printables** / **Thingiverse**. The agent searches and recommends.
- **Custom design**: detailed, particular, or parametric parts. You describe it
  in plain English; an agent writes it as **parametric OpenSCAD** (text-based
  CAD), renders it to images so we can *look at it together*, and exports a
  print-ready STL. No mouse-driven modeling required.

```
describe  →  agent writes/edits .scad  →  render PNGs  →  review & refine  →  export STL  →  slice in Bambu Studio  →  print
                         ↑___________________________________|
```

## Why this approach
- **Text is editable by an agent.** "make it 20% taller, add a 4th slot, round
  the corners" → a one-line parameter change, not a remodel.
- **It's reviewable.** Every change renders to PNGs (4 angles) so we both see the
  result before any filament is spent.
- **It's bed-aware.** Every model `include`s `lib/x1c.scad` (256×256×256 build
  volume, 0.4 nozzle, fit clearances) and every export is checked against the bed.
- **Parameters, not files.** One `.scad` makes a whole family of parts by
  changing numbers.

## Layout
```
projects/forge3d/
├── lib/x1c.scad              # X1C build constants + helpers (rbox, bed_report)
├── lib/joinery.scad          # in-house joints: snaps, screws/inserts, twist-lock, buckles (JOINERY.md)
├── lib/joinery-threads.scad  # printed threads (wraps pinned BOSL2)
├── JOINERY.md                # which joint when, fits, calibration, coupon results
├── models/<name>/<name>.scad # one parametric model per folder
│   └── renders/              # committed PNGs — the visual history of the design
├── scripts/
│   ├── stl-bbox.py           # STL bounding-box + bed-fit check (pure stdlib)
│   ├── print-queue.py        # cross-project queue of print-ready models + plate planner
│   └── forge3d-selftest.py   # verify the toolchain + example end-to-end
├── viewer.html               # browser STL viewer with orbit/zoom + bed-fit stats
└── README.md
```
STLs land in `models/<name>/stl/` and are **git-ignored**: they regenerate from
source. PNG renders are committed.

## Quickstart
```bash
# Render an existing model (4 angles + STL + bed-fit check)
scripts/forge3d-render.sh projects/forge3d/models/rivian-ballmount/rivian-ballmount.scad

# Override parameters without editing the file — try a 20mm ball on a 15mm neck
scripts/forge3d-render.sh projects/forge3d/models/rivian-ballmount/rivian-ballmount.scad \
    -D ball_dia=20 -D neck_height=15

# Just preview, skip the STL export
scripts/forge3d-render.sh .../model.scad --no-stl

# Add a turntable fallback for chat/mobile review.
# Writes renders/<name>-turntable/frame-000.png... plus a GIF when ffmpeg or
# ImageMagick is installed.
scripts/forge3d-render.sh projects/forge3d/models/rivian-ballmount/rivian-ballmount.scad --turntable

# Split a too-big model: assembled preview + one STL per piece + a fit report.
# The model must expose a `piece` var (-1 = assembled, 0..N-1 = a printable piece,
# the lib/segment.scad convention). Exits non-zero if any piece exceeds the bed.
scripts/forge3d-render.sh projects/forge3d/models/garden-lantern/roof-pieces.scad --pieces 3
#   --piece-var NAME   if the model names its split variable something other than `piece`
```
Renders go to `models/<name>/renders/`; the STL to `models/<name>/stl/`. In split
mode each piece is `stl/<name>-piece<i>.stl` with a `<name>-fit-report.txt` listing
every piece's bbox against the 256³ bed.

## Interactive STL viewer

After rendering an STL, serve the Forge3D folder and open `viewer.html` with a
repo-relative model path:

```bash
python3 -m http.server 8765 --directory projects/forge3d
open 'http://127.0.0.1:8765/viewer.html?model=models/rivian-ballmount/stl/rivian-ballmount.stl'
```

The viewer supports orbit, zoom, pan, drag-and-drop, and local file selection.
Opening `viewer.html` directly from Finder still works for local file selection,
but browser security blocks `?model=...` fetches from `file://` URLs.

## The print handoff (Bambu Studio)
1. Open the exported STL in **Bambu Studio**, select the **X1C** profile.
2. Orient so flat faces sit on the bed; minimize overhangs/supports.
3. Slice, sanity-check the preview, send to the printer.

The model is designed in millimeters at 1:1: no scaling needed on import.

## Print queue (plan every plate across projects)
`print-queue.jsonl` is one list of everything that is sliced, checked and waiting for
the printer, across all model folders. Before any plate is sent, run the plan: it groups
the ready items that can share a plate (same material, colour, AMS tray, temperatures and
layer height), packs them onto the 256 mm bed, and reports fill, grams and time per plate.

```bash
python3 projects/forge3d/scripts/print-queue.py list                      # what is queued
python3 projects/forge3d/scripts/print-queue.py plan --spool-grams 250    # plates to print next
python3 projects/forge3d/scripts/print-queue.py add --id <project>/<part> --title "..." \
    --material PETG --colour black --tray 2 --grams 20 --minutes 45 --footprint 120x80
python3 projects/forge3d/scripts/print-queue.py mark <project>/<part> printed
```

When the plan puts several items on one plate, slice them together, then name that staged
plate on each item with `set <id> --shared-plate <path>`. The plan then reports the plate
"as staged together" instead of "needs a combined slice + QA". A part from another model
folder joins an aquarium plate through `xsrc()` in `stage-print-campaign.sh` (a link, not a
copy), so the same preflight and send path covers it.

- **When a part is staged** (sliced + QA passed), `add` it with its real grams, minutes
  and bed footprint. `--status waiting --gate "..."` for a part that is ready but blocked
  on something (a fit test, a spool, a decision).
- **Before each send**, run `plan`. A plate marked "as staged" goes out as is. A plate
  marked "needs a combined slice + QA" means several parts would fit together: slice them
  as one plate and run the usual checks before sending.
- **After the print**, `mark ... printed` (or `dropped`).

### Coordinating sessions on one printer (#14130)
Several sessions share the one X1C, so a combined plate is claimed, sent and closed through
the queue, never by hand:

```bash
# 1. claim + build the plate (packs one 3mf, slices it; items must be ready + compatible)
python3 projects/forge3d/scripts/print-queue.py compose <name> --items a/x,b/y --by <session> [--dry-run]
python3 projects/forge3d/scripts/print-queue.py plates            # live plates + who holds the printer
# 2. send, only after the owner confirms the bed is clear and the spool (dry run first, then --go)
python3 projects/forge3d/scripts/print-queue.py send <name> --by <session> --bed-clear "the owner <when>"
python3 projects/forge3d/scripts/print-queue.py send <name> --by <session> --bed-clear "the owner <when>" --go
# 3. watch it; the watcher closes the plate itself when the print ends
WATCH_PLATE=<name> python3 projects/forge3d/scripts/bambu-watch.py      # run_in_background
```

- `compose` claims its items for 3 hours (`--ttl-min`); other sessions' `list`/`plan` skip
  claimed items, and a second compose of the same item is refused. `release` gives them back.
- `send` refuses a busy printer, a tray holding the wrong material, a slice-qa FAIL, a missing
  bed-clear line, or a printer lock held by another plate. `--go` takes the lock
  (`~/.openclaw/locks/forge3d-printer.lock`), uploads, starts, and marks the items `printing`.
- On FINISH, `bambu-watch.py` runs `finish` (items `printed`, lock freed; on FAILED they go back
  to `ready`), prints one `task #N: ...` line per owning task for the sending session to
  relay, and posts the same to Discord. `finish <name> --by <session>` by hand does the same.

Nothing auto-sends: the owner's go per plate, with his bed-clear confirmation, stays the gate.
The ledger is append-only (`merge=union`), so sessions can write to it at once.

## Tooling
- **OpenSCAD**: `brew install openscad` (mac/<<MACHINE_1_ID>>) or `apt install openscad`.
- **BOSL2** (pinned `v2.0.784`, BSD-2-Clause): `bash scripts/forge3d-setup-libs.sh` installs it
  into OpenSCAD's user library path. `forge3d-render.sh` runs it automatically when a model or
  `lib/*.scad` references `BOSL2/`. It is a reference and a source; our own joinery lives in
  `lib/joinery.scad` (see `JOINERY.md`).
- `xvfb-run` is used automatically for headless rendering when there's no display
  (cloud sessions); on a desktop it renders directly.
- Optional: **ImageMagick** (`montage`) produces a 2×2 contact sheet per render.
- Optional: **ffmpeg** or **ImageMagick** encodes `--turntable` frames into GIFs.

## Verify
```bash
python3 projects/forge3d/scripts/forge3d-selftest.py
```
Checks the library constants, renders the example if OpenSCAD is present, and
asserts the STL parses and fits the bed.

Full process + how to drive the loop with an agent: `docs/process/3d-design-workflow.md`.
