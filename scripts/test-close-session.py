#!/usr/bin/env python3
"""Tests for the explicit session-close path (close-session.py + the
session-lifecycle.py marker helpers). Runs under a sandboxed $HOME so it never
touches a real ~/.openclaw."""
from __future__ import annotations

import importlib.util
import json
import os
import subprocess
import sys
import tempfile
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parent


def _load_lifecycle():
    spec = importlib.util.spec_from_file_location(
        "session_lifecycle", SCRIPTS / "session-lifecycle.py"
    )
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def main() -> int:
    # Both scripts must at least compile.
    for f in ("close-session.py", "session-lifecycle.py"):
        subprocess.run([sys.executable, "-m", "py_compile", str(SCRIPTS / f)], check=True)

    with tempfile.TemporaryDirectory() as home:
        env = dict(os.environ, HOME=home)
        env.pop("CLAUDE_SESSION_ID", None)
        marker_dir = Path(home) / ".openclaw" / "state" / "session-close"
        sid = "11111111-2222-3333-4444-555555555555"

        def run(*args):
            return subprocess.run(
                [sys.executable, str(SCRIPTS / "close-session.py"), *args],
                env=env, capture_output=True, text=True,
            )

        # No session id and no env -> clean error, exit 2.
        r = run()
        assert r.returncode == 2, f"expected exit 2 with no sid, got {r.returncode}"

        # Write a marker.
        r = run("--session", sid, "--reason", "done: work banked")
        assert r.returncode == 0, r.stderr
        mpath = marker_dir / f"{sid}.json"
        assert mpath.exists(), "marker file not written"
        payload = json.loads(mpath.read_text())
        assert payload["session_id"] == sid
        assert payload["reason"] == "done: work banked"
        assert payload["requestedAt"] and payload["requestedBy"]

        # --list shows it.
        r = run("--list")
        assert sid in r.stdout, r.stdout

        # The daemon helpers see / clear the same marker (HOME-sandboxed import).
        os.environ["HOME"] = home  # so the module-level CLOSE_MARKER_DIR resolves here
        try:
            life = _load_lifecycle()
            assert str(life.CLOSE_MARKER_DIR) == str(marker_dir), life.CLOSE_MARKER_DIR
            assert life._has_close_marker(sid) is True
            assert life._has_close_marker("") is False
            assert life._has_close_marker("no-such-session") is False
            life._clear_close_marker(sid)
            assert life._has_close_marker(sid) is False
            assert not mpath.exists()
        finally:
            os.environ.pop("HOME", None)

        # Re-create, then clear via the CLI.
        run("--session", sid)
        assert mpath.exists()
        r = run("--clear", sid)
        assert r.returncode == 0 and not mpath.exists(), r.stdout

    print("test-close-session: OK")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
