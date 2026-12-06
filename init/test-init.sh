#!/usr/bin/env bash
# End-to-end test of metis-init against a throwaway local remote: no GitHub calls.
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
git init -q -b main --bare "$tmp/remote.git"
git config user.name >/dev/null || export GIT_AUTHOR_NAME=ci GIT_AUTHOR_EMAIL=ci@example.com GIT_COMMITTER_NAME=ci GIT_COMMITTER_EMAIL=ci@example.com
# Snapshot the framework into its own repo with a main branch: CI checkouts are shallow
# and detached, so they have no local main to vendor from.
mkdir "$tmp/fw" && git -C "$here" archive HEAD | tar -x -C "$tmp/fw"
git -C "$tmp/fw" init -q -b main && git -C "$tmp/fw" add -A && git -C "$tmp/fw" commit -q -m snapshot
for prof in "$here"/profiles/*/; do
  name="$(basename "$prof")"
  "$here/init/metis-init" --profile "$name" --answers "$prof/answers.example.json" \
    --dest "$tmp/ws-$name" --remote "$tmp/remote.git" --framework "$tmp/fw" >/dev/null
  git clone -q "$tmp/remote.git" "$tmp/clone-$name"
  for f in AGENTS.md CLAUDE.md setup/bootstrap.sh setup/answers.json metis-core/VERSION; do
    [[ -f "$tmp/clone-$name/$f" ]] || { echo "FAIL $name: $f missing after push"; exit 1; }
  done
  rm -rf "$tmp/remote.git"; git init -q -b main --bare "$tmp/remote.git"
done
echo "init tests passed"
