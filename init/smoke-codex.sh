#!/usr/bin/env bash
# Release gate: a freshly built workspace must answer "good morning" by following its own
# start-day playbook, in a clean Codex home (no user config or skills leaking in).
#   init/smoke-codex.sh <workspace-dir>
# Needs a signed-in Codex on this Mac (its auth.json is copied 0600 and deleted after).
set -euo pipefail
ws="$(cd "$1" && pwd)"
[[ -f "$HOME/.codex/auth.json" ]] || { echo "sign in to Codex first"; exit 2; }
ch="$(mktemp -d)"; trap 'rm -rf "$ch"' EXIT
install -m 600 "$HOME/.codex/auth.json" "$ch/auth.json"
out="$(cd "$ws" && CODEX_HOME="$ch" codex exec --skip-git-repo-check --sandbox read-only "good morning" 2>/dev/null || true)"
echo "$out" | tail -25
if echo "$out" | grep -qiE "task|board|top 3|today"; then echo "smoke passed: start-day brief produced"
else echo "smoke FAILED: no start-day brief"; exit 1; fi
