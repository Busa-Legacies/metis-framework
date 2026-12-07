#!/usr/bin/env bash
# Manual git-sync lock wrapper, and the CLI for the ONE git-sync mutex (#14595).
#
# Usage:
#   source scripts/git-lock.sh acquire   - hold the lock for this shell's lifetime
#                                          (blocks auto-sync until you release or the shell exits)
#   scripts/git-lock.sh release [--force] [--token T]
#                                        - release the lock. The acquiring shell (or a caller
#                                          passing its token) releases its own lock; a lock whose
#                                          holder is dead is always safe to drop; a live holder's
#                                          lock needs --force
#   scripts/git-lock.sh run <cmd>        - run a command while holding the lock (auto-releases on exit)
#   scripts/git-lock.sh try-acquire --owner-pid PID [--timeout SECS]
#                                        - take the lock on behalf of another process (the Python
#                                          state writers); prints the token to release it with
#
# The lock itself (protocol, reclaim, ownership) lives in scripts/lib/git-sync-lock.sh; this file,
# the auto-sync daemon, git-sync-unwedge.sh and tier1_state_io.py all go through it:
#   ~/.openclaw/locks/git-sync.lock.d   (a directory; contains `owner` and `pid`)
# A lock whose holder PID is dead (or a leaked orphan `sleep`, #452) is reclaimed, so a leaked
# lock (shell killed without release) self-heals on the next acquire.
#
# Examples:
#   source scripts/git-lock.sh acquire   # hold for a shell session of manual git ops
#   scripts/git-lock.sh run git rebase -i HEAD~3

LOCK_DIR="${OPENCLAW_LOCK_DIR:-$HOME/.openclaw/locks}"   # override: isolate the lock for tests (#452)
LOCK="$LOCK_DIR/git-sync.lock.d"
mkdir -p "$LOCK_DIR"
SYNC_LOCK="$LOCK"

# Find the lib next to this file. `source` from zsh (agents' Bash tool shell) has no BASH_SOURCE.
_gl_self="${BASH_SOURCE[0]:-}"
if [ -z "$_gl_self" ] && [ -n "${ZSH_VERSION:-}" ]; then eval '_gl_self="${(%):-%x}"'; fi
[ -n "$_gl_self" ] || _gl_self="$0"
_LOCK_LIB="$(cd "$(dirname "$_gl_self")" && pwd)/lib/git-sync-lock.sh"
if [ ! -f "$_LOCK_LIB" ]; then
  echo "[git-lock] cannot find the lock library at $_LOCK_LIB" >&2
  return 1 2>/dev/null || exit 1
fi
. "$_LOCK_LIB"
sync_lock_log() { echo "[git-lock] $*" >&2; }
SYNC_LOCK_WHO="git-lock.sh ${1:-}"

case "${1:-}" in
  acquire)
    # Holder = $$: when sourced, that is the interactive shell, so the lock lives as long as it.
    sync_lock_acquire "$$"
    export GIT_SYNC_LOCK_TOKEN="$SYNC_LOCK_TOKEN"   # lets `git-lock.sh release` from this shell prove ownership
    echo "Lock acquired (holder pid $$). Auto-sync will skip until you run: scripts/git-lock.sh release"
    echo "Or close this shell — the auto-sync reclaims the lock once this pid exits."
    ;;
  release)
    # #516: release used to be an unconditional rm -rf, so any caller in any unrelated shell
    # could rip the lock out from under a live holder. #14595: ownership is the token (exported
    # by a sourced acquire, or passed with --token); a dead or leaked holder's lock is always
    # safe to drop; anything else needs --force.
    shift
    _gl_force=0; _gl_tok="${GIT_SYNC_LOCK_TOKEN:-}"
    while [ $# -gt 0 ]; do
      case "$1" in
        --force) _gl_force=1 ;;
        --token) _gl_tok="${2:-}"; shift ;;
      esac
      shift
    done
    if ! sync_lock_release "$_gl_tok" "$_gl_force"; then
      echo "Refusing to release: lock is held by a LIVE process (pid ${_SL_PID:-unknown})." >&2
      echo "If you are certain that holder should be overridden, run: scripts/git-lock.sh release --force" >&2
      exit 1
    fi
    echo "Lock released."
    ;;
  try-acquire)
    shift
    _gl_owner=""; _gl_timeout=""
    while [ $# -gt 0 ]; do
      case "$1" in
        --owner-pid) _gl_owner="${2:-}"; shift ;;
        --timeout) _gl_timeout="${2:-}"; shift ;;
      esac
      shift
    done
    case "$_gl_owner" in ''|*[!0-9]*) echo "Usage: scripts/git-lock.sh try-acquire --owner-pid PID [--timeout SECS]" >&2; exit 2 ;; esac
    case "$_gl_timeout" in *[!0-9]*) echo "[git-lock] --timeout takes whole seconds" >&2; exit 2 ;; esac
    kill -0 "$_gl_owner" 2>/dev/null || { echo "[git-lock] owner pid $_gl_owner is not running" >&2; exit 2; }
    sync_lock_acquire "$_gl_owner" "$_gl_timeout" || exit 1
    printf '%s\n' "$SYNC_LOCK_TOKEN"
    ;;
  run)
    shift
    if [ $# -eq 0 ]; then
      echo "Usage: scripts/git-lock.sh run <command> [args...]" >&2
      exit 1
    fi
    sync_lock_acquire "$$"
    # Release on every exit, and only while the lock is still ours. A signal exits (which runs
    # the EXIT trap) instead of releasing and then carrying on to run the command unlocked.
    trap 'sync_lock_release_mine' EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    # Heal a stale .git/index.lock before running: a crashed git leaves it behind and every later
    # git command fails with "Unable to create index.lock".
    # A lock is stale ONLY when it is old AND no git process is working in this repository.
    # "No process has the file open" is NOT evidence: `git commit` writes the lock, closes it, runs
    # its hooks, and only then renames it into place, so for the whole hook chain a live lock has no
    # open handle. Removing it there made the in-flight commit fail to write the index and left a
    # 0-byte .git/index on 2026-11-12 (task 15335 notes). Same rule as the sync daemon's
    # heal_index_lock. When the process check cannot answer, the lock is left alone.
    index_lock=$(git rev-parse --git-path index.lock 2>/dev/null)
    if [ -n "$index_lock" ] && [ -f "$index_lock" ]; then
      grace="${GIT_LOCK_INDEXLOCK_GRACE:-60}"
      # GNU form first: on Linux `stat -f` means "file system" and succeeds with the wrong answer.
      mtime=$(stat -c %Y "$index_lock" 2>/dev/null || stat -f %m "$index_lock" 2>/dev/null || echo "")
      case "$mtime" in ''|*[!0-9]*) mtime=$(date +%s) ;; esac   # unreadable age counts as fresh
      age=$(( $(date +%s) - mtime ))
      if [ "$age" -ge "$grace" ]; then
        top=$(git rev-parse --show-toplevel 2>/dev/null)
        live=""
        # Hook and agent shells often carry a PATH without /usr/sbin, where lsof lives.
        lsof_bin=$(command -v lsof 2>/dev/null || true); [ -n "$lsof_bin" ] || lsof_bin=/usr/sbin/lsof
        pgrep_bin=$(command -v pgrep 2>/dev/null || true); [ -n "$pgrep_bin" ] || pgrep_bin=/usr/bin/pgrep
        if [ -z "$top" ] || [ ! -x "$pgrep_bin" ] || { [ ! -x "$lsof_bin" ] && [ ! -d /proc/self ]; }; then
          live="unknown"
        else
          for gp in $("$pgrep_bin" -x git 2>/dev/null); do
            if [ -d /proc/self ]; then cwd=$(readlink "/proc/$gp/cwd" 2>/dev/null)
            else cwd=$("$lsof_bin" -a -p "$gp" -d cwd -Fn 2>/dev/null | sed -n 's/^n//p' | head -1); fi
            if [ -z "$cwd" ]; then
              # Gone between the listing and the read (git processes are short-lived): not a holder.
              kill -0 "$gp" 2>/dev/null || continue
              # Still running but unreadable: treat it as possibly ours.
              live="unknown"; break
            fi
            case "$cwd/" in "$top"/*) live="$gp"; break ;; esac
          done
        fi
        if [ -z "$live" ]; then
          rm -f "$index_lock"
          echo "[git-lock] removed stale index.lock (${age}s old, no git process in this repository)" >&2
        else
          echo "[git-lock] index.lock is ${age}s old but git is active here ($live); leaving it" >&2
        fi
      fi
    fi
    # Divergence guard: warn before pushing if remote is significantly ahead.
    # Fetches quietly so the check reflects actual remote state, not a stale local ref.
    if printf '%s ' "$@" | grep -q 'git push'; then
      git fetch --quiet origin 2>/dev/null
      behind=$(git rev-list HEAD..origin/main --count 2>/dev/null || echo 0)
      if [ "$behind" -gt 20 ]; then
        echo "[git-lock] ⚠️  Remote is ${behind} commits ahead of HEAD. Consider pulling before pushing to avoid conflict." >&2
      fi
    fi
    "$@"
    ;;
  *)
    echo "Usage: scripts/git-lock.sh acquire|release [--force]|run <cmd>|try-acquire --owner-pid PID [--timeout SECS]" >&2
    exit 1
    ;;
esac
