#!/usr/bin/env bash
# Pull the latest shared Metis framework into metis-core/. Run by {{admin}} or the assistant, not by hand.
set -euo pipefail
cd "$(dirname "$0")/.."
git diff --quiet && git diff --cached --quiet || { echo "Save (commit) your work first."; exit 1; }
git subtree pull --prefix metis-core {{framework_url}}.git main --squash \
  -m "metis-core: pull latest framework"
echo "metis-core updated to $(cat metis-core/VERSION 2>/dev/null || echo 'latest')."
