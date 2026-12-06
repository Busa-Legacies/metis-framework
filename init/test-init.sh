#!/usr/bin/env bash
# End-to-end test of metis-init against a throwaway local remote: no GitHub calls.
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
git init -q -b main --bare "$tmp/remote.git"
git -C "$here" config user.name >/dev/null || export GIT_AUTHOR_NAME=ci GIT_AUTHOR_EMAIL=ci@example.com GIT_COMMITTER_NAME=ci GIT_COMMITTER_EMAIL=ci@example.com
for prof in "$here"/profiles/*/; do
  name="$(basename "$prof")"
  "$here/init/metis-init" --profile "$name" --answers "$prof/answers.example.json" \
    --dest "$tmp/ws-$name" --remote "$tmp/remote.git" --framework "$here" >/dev/null
  git clone -q "$tmp/remote.git" "$tmp/clone-$name"
  for f in AGENTS.md CLAUDE.md setup/bootstrap.sh setup/answers.json metis-core/VERSION; do
    [[ -f "$tmp/clone-$name/$f" ]] || { echo "FAIL $name: $f missing after push"; exit 1; }
  done
  rm -rf "$tmp/remote.git"; git init -q -b main --bare "$tmp/remote.git"
done
echo "init tests passed"
