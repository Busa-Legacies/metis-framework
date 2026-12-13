#!/usr/bin/env bash
# One-command setup for {{first_name}}'s workspace on a Mac.
# Safe to run more than once: every step checks first and skips what is already done.
#
# Run it from Terminal:
#   curl -fsSL https://raw.githubusercontent.com/{{owner}}/{{repo}}/main/setup/bootstrap.sh | bash
# (private repo: that link works only after you sign in; {{admin}} can also AirDrop this file)
# or, if the repo is already on this Mac:
#   bash ~/{{repo}}/setup/bootstrap.sh
set -euo pipefail

REPO="{{owner}}/{{repo}}"
DEST="$HOME/{{repo}}"

say()  { printf '\n\033[1m%s\033[0m\n' "$*"; }
ok()   { printf '  done: %s\n' "$*"; }
todo() { printf '  YOUR TURN: %s\n' "$*"; }

[[ "$(uname)" == "Darwin" ]] || { echo "This script is for a Mac."; exit 1; }

say "1/6  Apple developer tools (gives the Mac git)"
if xcode-select -p >/dev/null 2>&1; then ok "already installed"
else
  xcode-select --install || true
  todo "A window opened. Click Install. This script waits and carries on by itself."
  until xcode-select -p >/dev/null 2>&1; do sleep 10; done
  ok "installed"
fi

say "2/6  Homebrew (installs the other apps)"
if ! command -v brew >/dev/null 2>&1; then
  todo "Type your Mac password if asked (nothing shows while you type), then press Return."
  sudo -v
  NONINTERACTIVE=1 /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
fi
[[ -x /opt/homebrew/bin/brew ]] && eval "$(/opt/homebrew/bin/brew shellenv)"
grep -q 'brew shellenv' "$HOME/.zprofile" 2>/dev/null || echo 'eval "$(/opt/homebrew/bin/brew shellenv)"' >> "$HOME/.zprofile"
ok "Homebrew ready"

say "3/6  Apps: ChatGPT (with Codex inside), Claude, GitHub command line"
brew list gh >/dev/null 2>&1 || brew install gh
install_app() {  # $1 = Homebrew cask, $2 = app name in /Applications
  if [[ -d "/Applications/$2.app" ]]; then ok "$2 already installed"
  else brew install --cask "$1" && ok "$2 installed"; fi
}
install_app chatgpt ChatGPT
install_app claude Claude

say "4/6  Sign in to GitHub"
if gh auth status >/dev/null 2>&1; then ok "already signed in as $(gh api user --jq .login)"
else
  todo "A browser opens and your sign-in code is already copied. Press Return here, then in the browser press Command+V, click Continue, and click Authorize."
  gh auth login --hostname github.com --git-protocol https --web --clipboard
fi
gh auth setup-git

say "5/6  Download your workspace"
if [[ -d "$DEST/.git" ]]; then
  if git -C "$DEST" pull --rebase --autostash --quiet; then ok "already downloaded, now up to date ($DEST)"
  else printf '  NOTE: could not fetch the latest version right now. Your files are fine; ask the assistant to "sync with GitHub".\n'; fi
else
  gh repo clone "$REPO" "$DEST" && ok "downloaded to $DEST"
fi
git -C "$DEST" config user.name >/dev/null || git -C "$DEST" config user.name "{{full_name}}"
git -C "$DEST" config user.email >/dev/null || \
  git -C "$DEST" config user.email "$(gh api user --jq '"\(.id)+\(.login)@users.noreply.github.com"')"
if grep -q '<<set by setup/bootstrap.sh>>' "$DEST/config/infrastructure.json"; then
  /usr/bin/sed -i '' "s|<<set by setup/bootstrap.sh>>|$USER|" "$DEST/config/infrastructure.json"
  git -C "$DEST" commit --quiet -m "setup: record this Mac's user name" config/infrastructure.json
  git -C "$DEST" push --quiet || true
fi

say "6/6  Check"
pass=0; total=5
check() { if eval "$1" >/dev/null 2>&1; then ok "$2"; pass=$((pass+1)); else printf '  MISSING: %s\n' "$2"; fi; }
check 'command -v git'                 "git works"
check 'gh auth status'                 "GitHub signed in"
check '[[ -d /Applications/ChatGPT.app ]]'  "ChatGPT app installed"
check '[[ -d /Applications/Claude.app ]]' "Claude app installed"
check "[[ -f '$DEST/AGENTS.md' ]]"     "workspace in place"
printf '\n%s of %s checks passed.\n' "$pass" "$total"

say "Last steps (in the apps, not here)"
todo "In the ChatGPT app: switch to Codex, click New chat, choose the folder $DEST, and pick Local (not Cloud)."
todo "When you have a Claude plan: open Claude, sign in, go to the Code tab, and open the same folder."
todo "In either app, type: good morning"
if [[ -d /Applications/ChatGPT.app ]]; then open -a ChatGPT; fi
