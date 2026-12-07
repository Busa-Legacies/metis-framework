#!/usr/bin/env bash
# Git merge driver for docs/process/state/active-checkouts.json (agent lease state).
#
# Why a driver at all: two machines bump this file every ~5 min (updatedAt + fenceCounter). A
# normal 3-way merge conflicts on those lines every tick, and the auto-sync daemon's
# abort-on-conflict policy then never pushes (T-SYNC-07, 2026-06-04: <<MACHINE_1_ID>> reached
# 156-ahead/175-behind).
#
# History of the rule:
#   - 2026-06: pick a whole side by fenceCounter (a Kleppmann fencing token), tie by updatedAt.
#   - #3725 (2026-08-18): also re-add the losing side's ACTIVE leases, because the #1605 push
#     gate refuses any push where an active lease vanished, so a wholesale pick wedged the node.
#   - #14570 (2026-12-02): merge PER RECORD. A lease on both sides was still copied from the
#     winning side as-is, so a release made on the losing side came back as live
#     (resurrection) and a renewal made there was rolled back to the older expiry. The merge
#     now lives in scripts/merge_lease_state.py: terminal beats live, the higher record fence
#     wins between live copies, expiry and renewal take the later value, a live lease is never
#     dropped, a prune of a terminal lease stands, presence merges per session, and the
#     top-level counter takes the max. The rules are documented there.
#
# Safety: either side unparseable -> exit 1 and the conflict is left for a human. The result is
# written atomically into %A.
#
# Registered via .gitattributes (merge=leasestate) + per-repo git config
# (merge.leasestate.driver), which openclaw-git-sync.sh self-registers idempotently.
# Invoked by git as: merge-lease-state.sh %O %A %B %P
#   %O ancestor  %A ours -> RESULT goes here  %B theirs  %P path
set -euo pipefail

BASE="${1:-}"
OURS="${2:?ours path required}"
THEIRS="${3:?theirs path required}"

exec python3 "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/merge_lease_state.py" "${BASE:-/dev/null}" "$OURS" "$THEIRS"
