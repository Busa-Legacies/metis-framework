#!/usr/bin/env python3
"""
Explicitly close a session: the sanctioned way to END one.

The session supervisor (session-lifecycle.py) PAUSES idle sessions, never kills
them, and never touches an attached session — by design, so you never come back
to an empty window. The one exception the design reserves is an *explicit* close.
This script is that signal: it drops a close marker that the supervisor honours on
its next tick (<= POLL_INTERVAL), syncing the session, ending its process, and
closing its window. The marker is still gated by the supervisor's busy check, so a
close requested mid-turn waits until the turn finishes rather than cutting it off.

Use it at a genuine close-out (work banked, nothing pending, nothing to ask) so a
done session becomes Closed instead of lingering as Idle.

Usage:
    python3 close-session.py [--session <sid>] [--reason "<text>"]
    python3 close-session.py --list
    python3 close-session.py --clear <sid>

With no --session, the current session id is taken from $CLAUDE_SESSION_ID.
"""
from __future__ import annotations

import argparse
import getpass
import json
import os
import socket
import sys
from datetime import datetime, timezone
from pathlib import Path

CLOSE_MARKER_DIR = Path.home() / ".openclaw" / "state" / "session-close"


def _marker_path(sid: str) -> Path:
    return CLOSE_MARKER_DIR / f"{sid}.json"


def _resolve_sid(explicit: str | None) -> str:
    sid = explicit or os.environ.get("CLAUDE_SESSION_ID", "")
    return sid.strip()


def write_marker(sid: str, reason: str) -> Path:
    CLOSE_MARKER_DIR.mkdir(parents=True, exist_ok=True)
    path = _marker_path(sid)
    payload = {
        "session_id": sid,
        "reason": reason or "",
        "requestedAt": datetime.now(timezone.utc).isoformat(),
        "requestedBy": f"{getpass.getuser()}@{socket.gethostname()}",
    }
    path.write_text(json.dumps(payload, indent=2) + "\n")
    return path


def list_markers() -> list[Path]:
    if not CLOSE_MARKER_DIR.exists():
        return []
    return sorted(CLOSE_MARKER_DIR.glob("*.json"))


def clear_marker(sid: str) -> bool:
    path = _marker_path(sid)
    if path.exists():
        path.unlink()
        return True
    return False


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description="Explicitly close a session.")
    ap.add_argument("--session", help="session id (default $CLAUDE_SESSION_ID)")
    ap.add_argument("--reason", default="", help="why it is being closed (for the log)")
    ap.add_argument("--list", action="store_true", help="list pending close markers")
    ap.add_argument("--clear", metavar="SID", help="remove a pending close marker")
    args = ap.parse_args(argv)

    if args.list:
        markers = list_markers()
        if not markers:
            print("no pending close markers")
            return 0
        for p in markers:
            try:
                d = json.loads(p.read_text())
            except Exception:
                d = {}
            print(f"{p.stem}  requestedAt={d.get('requestedAt', '?')}  reason={d.get('reason', '')}")
        return 0

    if args.clear:
        ok = clear_marker(args.clear.strip())
        print("cleared" if ok else "no such marker")
        return 0 if ok else 1

    sid = _resolve_sid(args.session)
    if not sid:
        print("error: no session id (pass --session or set CLAUDE_SESSION_ID)", file=sys.stderr)
        return 2
    path = write_marker(sid, args.reason)
    print(f"close marker written: {path}")
    print("the supervisor will sync, end, and close this session on its next tick "
          "(deferred while a turn is in flight).")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
