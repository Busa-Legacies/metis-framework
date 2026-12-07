#!/usr/bin/env bash
# The git-sync mutex: the ONE implementation of ~/.openclaw/locks/git-sync.lock.d (#14595).
#
# Every holder goes through these functions:
#   - scripts/openclaw-git-sync.sh   (the auto-sync daemon, sources this lib)
#   - scripts/git-lock.sh            (manual git ops; also the CLI for non-bash callers)
#   - scripts/git-sync-unwedge.sh    (sources this lib)
#   - scripts/lib/tier1_state_io.py  (calls `git-lock.sh try-acquire` / `release --token`)
# Before #14595 each of those carried its own copy of a mkdir protocol with three holes, each of
# which put two writers inside the lock:
#   1. mkdir, THEN write the pid: for a moment the lock had no owner, and git-lock.sh and
#      tier1_state_io read an ownerless lock as dead and stole it on the spot.
#   2. reclaim renamed away whatever lock was there at rename time, not the dead one it had
#      looked at, so a lock re-acquired between the look and the rename was stolen.
#   3. release removed the lock without checking it was still the caller's.
#
# ON-DISK PROTOCOL (readers of the old format keep working):
#   git-sync.lock.d/            the lock (a directory; it exists = held)
#     owner                     "token <t>" / "pid <p>" / "start <ps lstart, UTC>" / "who <x>"
#                               / "acquired <epoch>"
#     pid                       the holder pid alone, as before (sync-triage.sh and any daemon
#                               still running pre-#14595 code read only this)
#   Acquire builds the complete lock in a private stage dir next to it, then renames it into
#   place, so a new lock is never visible without its owner. A lock with no `owner` file was
#   made by older code; its identity is its pid file plus the directory inode.
#   Release removes the lock only when its token is the caller's (or the holder is dead, or
#   --force). Reclaim renames the lock aside, then checks the renamed lock is the SAME one it
#   judged dead; if not, it puts it back and the caller keeps waiting.
#
# Public functions (bash 3.2 and zsh compatible: sourced acquire runs in agents' zsh shells):
#   sync_lock_try_acquire [owner_pid]          one attempt (with reclaim): 0 = acquired
#   sync_lock_acquire [owner_pid] [timeout_s]  retry with jittered backoff; no timeout = wait
#   sync_lock_release_mine                     release iff the lock still carries our token
#   sync_lock_release <token> <force 0|1>      CLI policy: 0 released, 1 refused
#   holder_is_leaked <pid>                     leaked-orphan probe (#452), unchanged
# On success SYNC_LOCK_TOKEN holds this caller's token. Lock path: $SYNC_LOCK, else
# ${OPENCLAW_LOCK_DIR:-$HOME/.openclaw/locks}/git-sync.lock.d. Override sync_lock_log to route
# reclaim notices (default: stderr).

# --- #452: leaked-orphan holder ---------------------------------------------------------------
# THE FAILURE (live 2026-06-27, holders 66980 then 24703 = `sleep 3000`): a session held the lock
# ad hoc and was SIGKILLed; SIGKILL bypasses the EXIT trap, so the lock leaks AND the backgrounded
# `sleep` child reparents to init and keeps running. `kill -0 holder` then succeeds, so pid
# liveness never reclaims it. holder_is_leaked returns 0 only when CERTAIN the holder is a leaked
# bare `sleep` (PPID 1); a legit interactive holder shows comm=zsh/bash and is never stolen.
# macOS note: launchd is PID 1, so the real daemon also has PPID 1; the bare-`sleep` command match
# is what makes acting on PPID 1 safe.
holder_is_leaked() {
  local pid="${1:-}" info ppid cmd
  [ -n "$pid" ] || return 1
  # ps prints nothing for a dead pid; the caller's dead-pid path handles that.
  info=$(ps -o ppid=,comm= -p "$pid" 2>/dev/null) || return 1
  [ -n "$info" ] || return 1
  ppid=$(printf '%s\n' "$info" | awk '{print $1}')
  cmd=$(printf '%s\n'  "$info" | awk '{print $2}')
  [ "$ppid" = "1" ] || return 1            # has a live parent -> genuine holder
  case "$cmd" in
    sleep|*/sleep) return 0 ;;             # orphaned bare sleep -> leaked, reclaim it
    *) return 1 ;;                          # anything else -> stay conservative
  esac
}

# --- internals --------------------------------------------------------------------------------
sync_lock_log() { printf '[git-sync-lock] %s\n' "$*" >&2; }

_sl_path() { printf '%s\n' "${SYNC_LOCK:-${OPENCLAW_LOCK_DIR:-$HOME/.openclaw/locks}/git-sync.lock.d}"; }

# Process start time, fixed format: TZ and locale pinned so the daemon (launchd env) and an
# interactive shell print the same string for the same process. Empty when ps cannot answer.
_sl_proc_start() {
  TZ=UTC LC_ALL=C ps -o lstart= -p "$1" 2>/dev/null | tr -s ' ' | sed 's/^ //; s/ $//'
}

_sl_mtime() {  # GNU form first: on Linux `stat -f` is "file system status" and can print junk
  local m
  m=$(stat -c %Y "$1" 2>/dev/null)
  case "$m" in ''|*[!0-9]*) m=$(stat -f %m "$1" 2>/dev/null) ;; esac
  case "$m" in ''|*[!0-9]*) return 1 ;; esac
  printf '%s\n' "$m"
}

_SL_SEQ=0
_sl_mint_token() {  # sets _SL_NEWTOK; no subshell, so $RANDOM advances in this process
  _SL_SEQ=$((_SL_SEQ + 1))
  _SL_NEWTOK="$1.$$.$(date +%s).$RANDOM$RANDOM.$_SL_SEQ"
}

# Read one lock dir. Sets _SL_ID (identity: "token:<t>", "legacy:<pid or none>@<inode>", or
# "absent"), _SL_TOKEN, _SL_PID, _SL_START. Returns 1 when there is no lock.
_sl_snapshot() {
  local d="${1:-}" line ino
  _SL_ID="absent"; _SL_TOKEN=""; _SL_PID=""; _SL_START=""
  [ -d "$d" ] || return 1
  if [ -f "$d/owner" ]; then
    while IFS= read -r line; do
      case "$line" in
        "token "*) _SL_TOKEN="${line#token }" ;;
        "pid "*)   _SL_PID="${line#pid }" ;;
        "start "*) _SL_START="${line#start }" ;;
      esac
    done 2>/dev/null < "$d/owner"
  fi
  if [ -n "$_SL_TOKEN" ]; then _SL_ID="token:$_SL_TOKEN"; return 0; fi
  _SL_PID=$(cat "$d/pid" 2>/dev/null | tr -d '[:space:]')
  ino=$(ls -di "$d" 2>/dev/null | awk '{print $1}')
  [ -n "$ino" ] || { _SL_ID="absent"; _SL_PID=""; return 1; }
  _SL_ID="legacy:${_SL_PID:-none}@$ino"
  return 0
}

# Classify the snapshot just taken of lock dir $1. Sets _SL_STATE to alive | creating (an older
# acquirer between its mkdir and its pid write) | dead | leaked | stale | absent, and _SL_REASON.
_sl_classify() {
  local d="${1:-}" cur mt now ttl
  _SL_REASON=""
  if [ "$_SL_ID" = "absent" ]; then _SL_STATE=absent; return 0; fi
  if [ -n "$_SL_PID" ]; then
    case "$_SL_PID" in
      *[!0-9]*) _SL_STATE=dead; _SL_REASON="stale lock (holder pid '$_SL_PID' is not a pid)"; return 0 ;;
    esac
    if kill -0 "$_SL_PID" 2>/dev/null || ps -p "$_SL_PID" >/dev/null 2>&1; then
      if [ -n "$_SL_START" ]; then
        cur=$(_sl_proc_start "$_SL_PID")
        if [ -n "$cur" ] && [ "$cur" != "$_SL_START" ]; then
          _SL_STATE=dead
          _SL_REASON="stale lock (holder pid $_SL_PID exited and the pid was reused)"
          return 0
        fi
      fi
      if holder_is_leaked "$_SL_PID"; then
        _SL_STATE=leaked
        _SL_REASON="leaked orphan lock holder $_SL_PID (bare sleep, PPID=1)"
        return 0
      fi
      _SL_STATE=alive; return 0
    fi
    _SL_STATE=dead; _SL_REASON="stale lock (holder pid $_SL_PID is dead)"; return 0
  fi
  ttl="${SYNC_LOCK_TTL:-${OPENCLAW_SYNC_LOCK_TTL:-120}}"
  mt=$(_sl_mtime "$d") || mt=0
  now=$(date +%s)
  if [ $((now - mt)) -lt "$ttl" ]; then _SL_STATE=creating; return 0; fi
  _SL_STATE=stale; _SL_REASON="pid-less lock older than ${ttl}s (age $((now - mt))s)"
  return 0
}

# Remove lock $1 only if it is still the lock identified as $2. Renames it aside, then checks the
# renamed lock is that same one; a lock that changed hands in between is put back. $3 is the
# notice to log (empty = quiet). 0 = removed, 1 = not removed (changed hands or already gone).
_sl_reclaim() {
  local L="$1" observed="$2" reason="$3" aside base displaced
  _sl_snapshot "$L"
  [ "$_SL_ID" = "$observed" ] || return 1
  aside="$L.reclaim.$$.$RANDOM$RANDOM"
  mv "$L" "$aside" 2>/dev/null || return 1
  [ -d "$aside" ] || return 1
  _sl_snapshot "$aside"
  if [ "$_SL_ID" = "$observed" ]; then
    rm -rf "$aside"
    [ -n "$reason" ] && sync_lock_log "reclaimed $reason"
    return 0
  fi
  displaced="$_SL_ID"; base="${aside##*/}"
  if [ ! -e "$L" ] && mv "$aside" "$L" 2>/dev/null && [ ! -e "$L/$base" ]; then
    sync_lock_log "reclaim of $observed aborted: the lock changed hands to $displaced; put it back"
  else
    [ -d "$L/$base" ] && mv "$L/$base" "$aside" 2>/dev/null
    sync_lock_log "WARNING: reclaim race: displaced lock $displaced could not be put back (a newer lock took its place); left at $aside"
  fi
  return 1
}

# Rename the complete stage dir $1 into place as lock $2. `mv` onto an existing directory moves
# INTO it instead of failing, so the result is verified by token, and a stage that landed inside
# a winner's lock is taken back out. 0 = the lock is ours.
_sl_place() {
  [ -e "$2" ] && return 1
  mv "$1" "$2" 2>/dev/null || return 1
  _sl_snapshot "$2"
  [ "$_SL_TOKEN" = "$3" ] && return 0
  [ -d "$2/${1##*/}" ] && rm -rf "$2/${1##*/}"
  return 1
}

# --- public -----------------------------------------------------------------------------------
sync_lock_try_acquire() {
  local owner="${1:-$$}" L stage start tok tries=0
  L=$(_sl_path)
  mkdir -p "${L%/*}" 2>/dev/null
  _sl_mint_token "$owner"; tok="$_SL_NEWTOK"
  stage="${L%/*}/.${L##*/}.stage.$tok"
  start=$(_sl_proc_start "$owner")
  while [ "$tries" -lt 4 ]; do
    tries=$((tries + 1))
    rm -rf "$stage"
    mkdir "$stage" 2>/dev/null || return 1
    if ! printf 'token %s\npid %s\nstart %s\nwho %s\nacquired %s\n' \
           "$tok" "$owner" "$start" "${SYNC_LOCK_WHO:-${0##*/}}" "$(date +%s)" > "$stage/owner" \
       || ! printf '%s\n' "$owner" > "$stage/pid"; then
      rm -rf "$stage"; return 1
    fi
    if _sl_place "$stage" "$L" "$tok"; then SYNC_LOCK_TOKEN="$tok"; return 0; fi
    rm -rf "$stage"
    _sl_snapshot "$L"; _sl_classify "$L"
    case "$_SL_STATE" in
      absent) ;;                                  # released between our look and now: retry
      alive|creating) return 1 ;;
      *) _sl_reclaim "$L" "$_SL_ID" "$_SL_REASON" ;;
    esac
  done
  return 1
}

sync_lock_acquire() {
  local owner="${1:-$$}" timeout="${2:-}" t0="$SECONDS" d=250 j
  while :; do
    sync_lock_try_acquire "$owner" && return 0
    if [ -n "$timeout" ] && [ $((SECONDS - t0)) -ge "$timeout" ]; then return 1; fi
    # Jittered exponential backoff (250ms doubling to a 2s cap, +-50%) so a burst of waiters
    # does not retry in lockstep (#6475).
    j=$(( d / 2 + RANDOM % (d + 1) ))
    sleep "$((j / 1000)).$(printf '%03d' $((j % 1000)))"
    d=$((d * 2)); [ "$d" -gt 2000 ] && d=2000
  done
}

sync_lock_release_mine() {
  local L tok="${SYNC_LOCK_TOKEN:-}"
  [ -n "$tok" ] || return 0
  SYNC_LOCK_TOKEN=""
  L=$(_sl_path)
  _sl_snapshot "$L" || return 0
  if [ "$_SL_TOKEN" = "$tok" ]; then
    _sl_reclaim "$L" "token:$tok" ""
    return 0
  fi
  sync_lock_log "not releasing: the lock is no longer ours (now $_SL_ID); leaving it to its holder"
  return 0
}

sync_lock_release() {
  local tok="${1:-}" force="${2:-0}" L
  L=$(_sl_path)
  _sl_snapshot "$L" || return 0
  # Ownership is the token alone. A pid match is not proof: a child of the holder shares nothing
  # with it but the pid it can see.
  if [ -n "$tok" ] && [ "$_SL_TOKEN" = "$tok" ]; then
    _sl_reclaim "$L" "$_SL_ID" ""
    return 0
  fi
  _sl_classify "$L"
  case "$_SL_STATE" in
    alive|creating)
      [ "$force" = 1 ] || return 1
      _sl_reclaim "$L" "$_SL_ID" "lock by --force (holder pid ${_SL_PID:-none} was $_SL_STATE)" ;;
    absent) ;;
    *) _sl_reclaim "$L" "$_SL_ID" "$_SL_REASON" ;;
  esac
  return 0
}
