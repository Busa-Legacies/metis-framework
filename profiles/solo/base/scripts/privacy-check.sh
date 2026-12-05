#!/usr/bin/env bash
# Fails if a committed file looks like it holds private numbers, if files in a permission-gated project are committed
# before permission is recorded, or if the two copies of the assistant skills differ.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
fail=0
files=$(git ls-files | grep -v -E '^metis-core/|^scripts/privacy-check\.sh$')
# Social Security numbers, card numbers, routing+account style strings
if echo "$files" | xargs grep -n -I -E '\b[0-9]{3}-[0-9]{2}-[0-9]{4}\b|\b(4[0-9]{3}|5[1-5][0-9]{2})[ -]?[0-9]{4}[ -]?[0-9]{4}[ -]?[0-9]{4}\b|(account|acct|routing)( number| no\.?| #)?:? *[0-9]{6,}' 2>/dev/null; then
  echo "PRIVATE NUMBER: the lines above look like an SSN, card, or account number. Remove them."; fail=1
fi
# A project with a PERMISSION.template.md is gated: until its PERMISSION.md exists, only the
# README, the permission template and templates/ may be committed there.
for gate in $(echo "$files" | grep -E '^projects/[^/]+/PERMISSION\.template\.md$'); do
  dir=$(dirname "$gate")
  [[ -f "$dir/PERMISSION.md" ]] && continue
  extra=$(echo "$files" | grep "^$dir/" | grep -v -E "^$dir/(README\.md|PERMISSION\.template\.md|templates/)")
  [[ -n "$extra" ]] && { echo "GATED ($dir): these files were saved before permission was recorded:"; echo "$extra"; fail=1; }
done
diff -r .claude/skills .agents/skills >/dev/null || { echo "SKILLS: .claude/skills and .agents/skills differ; copy one over the other."; fail=1; }
[[ $fail == 0 ]] && echo "privacy check passed"
exit $fail
