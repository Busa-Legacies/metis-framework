#!/usr/bin/env python3
"""
M0: Session registry bootstrap.

Reads live state (ps + tmux + JSONL transcripts + metrics files) and writes
~/.openclaw/sessions.json — the single source of truth for the session supervisor.

Run standalone to inspect, or import get_registry() for programmatic use.
"""
from __future__ import annotations

import glob
import json
import re
import subprocess
from datetime import datetime, timezone
from pathlib import Path

REGISTRY_PATH = Path.home() / ".openclaw" / "sessions.json"
PROJECTS_DIR = Path.home() / ".claude" / "projects"
METRICS_GLOB = "/tmp/claude-session-*.metrics"

# How old a JSONL last_ts can be (seconds) before we consider the session stale
STALE_THRESHOLD_S = 86400 * 4  # 4 days — matches RETIRE_TTL from the plan


def _run(argv: list) -> str:
    """Run a fixed argv (never a shell string — #6500: the three call sites are constant
    commands, so there is nothing a shell adds except an injection surface). stderr is
    dropped (tmux prints 'no server running' when idle), a missing binary is an empty
    result rather than a raise, matching the old `2>/dev/null` behaviour."""
    try:
        return subprocess.run(argv, capture_output=True, text=True).stdout.strip()
    except (FileNotFoundError, OSError):
        return ""


def _parse_etime(etime: str) -> int:
    """Convert ps etime (DD-HH:MM:SS or HH:MM:SS or MM:SS) to seconds."""
    try:
        if "-" in etime:
            days, rest = etime.split("-", 1)
            base = int(days) * 86400
        else:
            rest = etime
            base = 0
        parts = rest.split(":")
        if len(parts) == 3:
            base += int(parts[0]) * 3600 + int(parts[1]) * 60 + int(parts[2])
        elif len(parts) == 2:
            base += int(parts[0]) * 60 + int(parts[1])
        return base
    except Exception:
        return 0


def get_process_tree() -> dict[int, dict]:
    proc_tree: dict[int, dict] = {}
    for line in _run(["ps", "-eo", "pid,ppid,etime,command"]).splitlines()[1:]:
        parts = line.split(None, 3)
        if len(parts) == 4:
            try:
                pid, ppid = int(parts[0]), int(parts[1])
            except ValueError:
                continue
            proc_tree[pid] = {
                "ppid": ppid,
                "etime_str": parts[2],
                "etime_s": _parse_etime(parts[2]),
                "cmd": parts[3].strip(),
            }
    return proc_tree


def get_tmux_pane_map() -> dict[int, dict]:
    """Map pane shell PID -> tmux metadata."""
    pane_map: dict[int, dict] = {}
    fmt = "#{session_name}|#{window_name}|#{pane_pid}|#{pane_current_path}|#{window_active}"
    for line in _run(["tmux", "list-windows", "-a", "-F", fmt]).splitlines():
        parts = line.split("|", 4)
        if len(parts) == 5:
            sess, win, ppid_str, path, active = parts
            try:
                pane_map[int(ppid_str)] = {
                    "tmux_session": sess,
                    "tmux_window": win,
                    "tmux_label": f"{sess}:{win}",
                    "pane_cwd": path,
                    "active": active == "1",
                }
            except ValueError:
                pass
    return pane_map


def find_tmux(pid: int, proc_tree: dict, pane_map: dict, depth: int = 0) -> dict | None:
    if depth > 6 or pid <= 1:
        return None
    if pid in pane_map:
        return pane_map[pid]
    parent = proc_tree.get(pid, {}).get("ppid")
    if parent:
        return find_tmux(parent, proc_tree, pane_map, depth + 1)
    return None


def get_metrics_sessions() -> dict[str, dict]:
    sessions: dict[str, dict] = {}
    for f in glob.glob(METRICS_GLOB):
        m = re.search(r"claude-session-([a-f0-9-]+)\.metrics", f)
        if not m:
            continue
        sid = m.group(1)
        data: dict[str, str] = {}
        try:
            for line in Path(f).read_text().splitlines():
                if "=" in line:
                    k, v = line.split("=", 1)
                    data[k] = v.strip()
        except Exception:
            pass
        data["_mtime"] = str(int(Path(f).stat().st_mtime))
        sessions[sid] = data
    return sessions


# Per-file metadata memo keyed by (size, mtime): a long-lived caller (the dashboard's usage
# snapshot, every ~45s) re-parses only transcripts that changed instead of all ~2k (1.8 GB),
# which kept the dashboard's CPU pinned and every request waiting. A one-shot CLI run is unaffected.
_JSONL_META_CACHE: dict[str, tuple[tuple[int, float], dict]] = {}


def _iter_lines(path: Path):
    """Yield a transcript's lines without holding the whole file. A whole-file read of ~2k
    transcripts (up to ~300 MB each) peaked the dashboard usage worker near 6 GB (#15610)."""
    try:
        with open(path, errors="replace") as fh:
            yield from fh
    except OSError:
        return


def get_jsonl_sessions() -> dict[str, dict]:
    """Scan all JSONL transcripts, return session metadata keyed by session_id."""
    sessions: dict[str, dict] = {}
    if not PROJECTS_DIR.exists():
        return sessions

    for proj_dir in PROJECTS_DIR.iterdir():
        if not proj_dir.is_dir():
            continue
        for f in proj_dir.glob("*.jsonl"):
            sid = f.stem
            try:
                st = f.stat()
            except OSError:
                continue
            key = (st.st_size, st.st_mtime)
            hit = _JSONL_META_CACHE.get(str(f))
            if hit and hit[0] == key:
                sessions[sid] = dict(hit[1])
                continue
            cwd = ""
            last_ts = ""
            last_human_ts = ""
            last_tool_ts = ""
            first_ts = ""
            slug = ""
            try:
                lines = _iter_lines(f)
            except Exception:
                continue
            for line in lines:
                try:
                    o = json.loads(line)
                except Exception:
                    continue
                t = o.get("timestamp", "")
                if t:
                    if not first_ts or t < first_ts:
                        first_ts = t
                    if t > last_ts:
                        last_ts = t
                if not cwd and o.get("cwd"):
                    cwd = o["cwd"]
                if not slug and o.get("slug"):
                    slug = o["slug"]
                typ = o.get("type") or o.get("role", "")
                if typ == "user" and t and t > last_human_ts:
                    last_human_ts = t
                if typ == "assistant":
                    msg = o.get("message") or {}
                    if isinstance(msg, dict):
                        for item in msg.get("content") or []:
                            if isinstance(item, dict) and item.get("type") == "tool_use":
                                if t > last_tool_ts:
                                    last_tool_ts = t

            sessions[sid] = {
                "session_id": sid,
                "cwd": cwd,
                "slug": slug,
                "first_ts": first_ts,
                "last_ts": last_ts,
                "last_human_ts": last_human_ts,
                "last_tool_ts": last_tool_ts,
                "jsonl_path": str(f),
            }
            _JSONL_META_CACHE[str(f)] = (key, dict(sessions[sid]))
    return sessions


def infer_state(entry: dict) -> str:
    """Infer session lifecycle state from available signals.

    This is an approximation for M0 — the supervisor daemon will maintain
    authoritative state once it's running.
    """
    pid = entry.get("pid")
    last_ts_str = entry.get("last_ts", "")
    last_human_str = entry.get("last_human_ts", "")
    last_tool_str = entry.get("last_tool_ts", "")

    if not last_ts_str:
        return "never-engaged" if not pid else "orphan"

    try:
        last_ts = datetime.fromisoformat(last_ts_str.replace("Z", "+00:00"))
        age_s = (datetime.now(timezone.utc) - last_ts).total_seconds()
    except Exception:
        age_s = 999999

    # Uptime-floored idle (#2040): a live process cannot have been idle longer than it
    # has existed. A young PID that resumed an OLD transcript reads a stale last_ts, which
    # would otherwise over-report idle and wrongly retire a busy unattended session. Cap
    # the idle age at the process uptime so recency reflects the PID, not the transcript.
    etime_s = entry.get("etime_s")
    if pid and isinstance(etime_s, (int, float)) and etime_s > 0:
        age_s = min(age_s, etime_s)

    if age_s > STALE_THRESHOLD_S:
        return "D"  # retired — very old

    if not pid:
        # No live process — session is committed/paused or should be retired
        return "C" if age_s < STALE_THRESHOLD_S else "D"

    # Live process exists
    # Check if there's recent tool activity (A2: active unattended)
    if last_tool_str and last_tool_str > last_human_str:
        try:
            last_tool = datetime.fromisoformat(last_tool_str.replace("Z", "+00:00"))
            tool_age_s = (datetime.now(timezone.utc) - last_tool).total_seconds()
            if tool_age_s < 3600:  # tool call within last hour
                return "A2"
        except Exception:
            pass

    # Check recency of any activity
    if age_s < 300:  # active in last 5 min
        return "A"
    if age_s < 3600:  # active in last hour
        return "B"  # idle but likely resumable
    # Older but process still alive
    return "B"  # could be C — supervisor will refine with IDLE_TTL


def get_attached_tmux_sessions() -> set:
    """tmux session names that currently have an ATTACHED client — the "true attach"
    signal (#2040). A session with no client is running unattended. Empty on any error
    (tmux absent / no server) so this never fails the registry build."""
    attached = set()
    for line in _run(["tmux", "list-clients", "-F", "#{client_session}"]).splitlines():
        line = line.strip()
        if line:
            attached.add(line)
    return attached


def _iso_to_epoch(ts: str):
    """ISO8601 (…Z or +00:00) -> epoch seconds, or None if unparseable/empty."""
    if not ts:
        return None
    try:
        return datetime.fromisoformat(ts.replace("Z", "+00:00")).timestamp()
    except Exception:
        return None


def match_pids_by_starttime(pid_starts: dict, session_firsts: dict, tol_s: int = 240) -> dict:
    """#2040 fallback match: pair a live claude PID to a JSONL session when their START
    times agree within tol_s. cwd-match collides because most sessions share one cwd
    ($HOME), so ~a third of live PIDs went unmatched and fell back to
    uptime-as-idle. A process's start (now - etime) closely tracks its session's first
    transcript timestamp, so start-time proximity re-attributes those.

    PURE: pid_starts {pid: start_epoch}, session_firsts {sid: first_ts_epoch} for the
    STILL-UNMATCHED pids/sessions only. Greedy nearest-first, each session used once.
    Deterministic: candidates sorted by |delta| then (pid, sid). Returns {pid: sid}."""
    candidates = []
    for pid, pstart in pid_starts.items():
        if pstart is None:
            continue
        for sid, fts in session_firsts.items():
            if fts is None:
                continue
            delta = abs(pstart - fts)
            if delta <= tol_s:
                candidates.append((delta, pid, sid))
    candidates.sort(key=lambda c: (c[0], c[1], c[2]))
    used_sessions, used_pids, matched = set(), set(), {}
    for _delta, pid, sid in candidates:
        if pid in used_pids or sid in used_sessions:
            continue
        matched[pid] = sid
        used_pids.add(pid)
        used_sessions.add(sid)
    return matched


def build_registry() -> dict:
    proc_tree = get_process_tree()
    pane_map = get_tmux_pane_map()
    metrics = get_metrics_sessions()
    jsonl = get_jsonl_sessions()
    attached_tmux = get_attached_tmux_sessions()
    now_epoch = datetime.now(timezone.utc).timestamp()

    # Claude PIDs
    claude_pids = {
        pid: info
        for pid, info in proc_tree.items()
        if info["cmd"].endswith(" claude") or info["cmd"] == "claude"
    }

    # Build entries: start from JSONL sessions, overlay with live process info
    entries: dict[str, dict] = {}

    for sid, js in jsonl.items():
        entry = {**js, "pid": None, "tmux_label": None, "pane_cwd": None,
                 "metrics": metrics.get(sid, {})}
        entries[sid] = entry

    # Overlay live PIDs: match by cwd (best-effort — PID env not accessible on macOS)
    # Group JSONL sessions by cwd, prefer most-recent last_ts per cwd
    cwd_to_best_session: dict[str, str] = {}
    for sid, entry in entries.items():
        cwd = entry.get("cwd", "")
        if not cwd:
            continue
        existing = cwd_to_best_session.get(cwd)
        if not existing or entry.get("last_ts", "") > entries[existing].get("last_ts", ""):
            cwd_to_best_session[cwd] = sid

    def _apply_pid(sid: str, pid: int, info: dict, tmux_info):
        pane_cwd = tmux_info["pane_cwd"] if tmux_info else ""
        tmux_session = tmux_info["tmux_session"] if tmux_info else ""
        entries[sid]["pid"] = pid
        entries[sid]["etime_s"] = info["etime_s"]
        entries[sid]["etime_str"] = info["etime_str"]
        entries[sid]["tmux_label"] = tmux_info["tmux_label"] if tmux_info else "detached"
        entries[sid]["pane_cwd"] = pane_cwd
        entries[sid]["session_attached"] = bool(tmux_session and tmux_session in attached_tmux)

    # Pass 1 — cwd match (best-effort; collides when sessions share one cwd).
    pid_tmux = {pid: find_tmux(pid, proc_tree, pane_map) for pid in claude_pids}
    matched_pids = set()
    for pid, info in claude_pids.items():
        tmux_info = pid_tmux[pid]
        pane_cwd = tmux_info["pane_cwd"] if tmux_info else ""
        matched_sid = cwd_to_best_session.get(pane_cwd)
        if matched_sid and matched_sid in entries and entries[matched_sid].get("pid") is None:
            _apply_pid(matched_sid, pid, info, tmux_info)
            matched_pids.add(pid)

    # Pass 2 — #2040 start-time fallback for the PIDs cwd-match missed. A live PID's
    # start (now - etime) tracks its session's first transcript ts within ~240s.
    unmatched_pids = {pid: info for pid, info in claude_pids.items() if pid not in matched_pids}
    pid_starts = {pid: now_epoch - info["etime_s"] for pid, info in unmatched_pids.items()}
    session_firsts = {sid: _iso_to_epoch(e.get("first_ts", ""))
                      for sid, e in entries.items() if e.get("pid") is None}
    for pid, sid in match_pids_by_starttime(pid_starts, session_firsts).items():
        _apply_pid(sid, pid, unmatched_pids[pid], pid_tmux[pid])
        matched_pids.add(pid)

    # Pass 3 — anything still unmatched becomes a placeholder (an orphan PID with no
    # discoverable transcript).
    for pid, info in claude_pids.items():
        if pid in matched_pids:
            continue
        tmux_info = pid_tmux[pid]
        pane_cwd = tmux_info["pane_cwd"] if tmux_info else ""
        tmux_session = tmux_info["tmux_session"] if tmux_info else ""
        placeholder_sid = f"pid-{pid}"
        entries[placeholder_sid] = {
            "session_id": placeholder_sid,
            "pid": pid,
            "etime_s": info["etime_s"],
            "etime_str": info["etime_str"],
            "tmux_label": tmux_info["tmux_label"] if tmux_info else "detached",
            "pane_cwd": pane_cwd,
            "cwd": pane_cwd,
            "slug": "",
            "first_ts": "",
            "last_ts": "",
            "last_human_ts": "",
            "last_tool_ts": "",
            "jsonl_path": "",
            "session_attached": bool(tmux_session and tmux_session in attached_tmux),
            "metrics": {},
        }

    # Infer state and finalize
    now_iso = datetime.now(timezone.utc).isoformat()
    result = []
    for sid, entry in entries.items():
        entry["state"] = infer_state(entry)
        entry["as_of"] = now_iso
        # Trim metrics blob — keep just the key numbers
        m = entry.get("metrics", {})
        entry["rate_5h_pct"] = int(m.get("RATE_5H_PCT", 0) or 0)
        entry["rate_7d_pct"] = int(m.get("RATE_7D_PCT", 0) or 0)
        entry["account"] = m.get("ACCOUNT") or "unknown"  # which seat these rates belong to (12480)
        entry["ctx_pct"] = int(m.get("CTX_PCT", 0) or 0)
        entry.pop("metrics", None)
        result.append(entry)

    result.sort(key=lambda e: e.get("last_ts") or "", reverse=True)
    return {
        "generated_at": now_iso,
        "live_pids": len(claude_pids),
        "sessions": result,
    }


def write_registry(reg: dict) -> None:
    REGISTRY_PATH.parent.mkdir(parents=True, exist_ok=True)
    REGISTRY_PATH.write_text(json.dumps(reg, indent=2))


def print_registry(reg: dict) -> None:
    live = sum(1 for s in reg["sessions"] if s.get("pid"))
    print(f"\nSession Registry  [{reg['generated_at'][:19]}]")
    print(f"  Live PIDs: {reg['live_pids']}  |  Tracked sessions: {len(reg['sessions'])}  |  With live PID: {live}")
    print()
    state_order = {"A": 0, "A2": 1, "B": 2, "C": 3, "D": 4, "orphan": 5, "never-engaged": 6}
    sorted_sessions = sorted(reg["sessions"], key=lambda s: (state_order.get(s["state"], 9), s.get("last_ts", "") or ""))
    header = f"  {'state':6} {'pid':>7} {'uptime':>10} {'5h%':>4} {'7d%':>4} {'ctx%':>5}  {'last_ts':16}  {'label':22} {'cwd'}"
    print(header)
    print("  " + "-" * (len(header) - 2))
    for s in sorted_sessions:
        pid = str(s.get("pid") or "—")
        uptime = s.get("etime_str") or "—"
        last = (s.get("last_human_ts") or s.get("last_ts") or "")[:16].replace("T", " ").replace("+00:00","")
        label = (s.get("tmux_label") or s.get("slug") or s["session_id"][:8])[:22]
        cwd = (s.get("cwd") or s.get("pane_cwd") or "")[-35:]
        r5 = s.get("rate_5h_pct", "")
        r7 = s.get("rate_7d_pct", "")
        ctx = s.get("ctx_pct", "")
        print(f"  {s['state']:6} {pid:>7} {uptime:>10} {str(r5):>4} {str(r7):>4} {str(ctx):>5}  {last:16}  {label:22} {cwd}")


if __name__ == "__main__":
    import sys
    reg = build_registry()
    print_registry(reg)
    if "--write" in sys.argv:
        write_registry(reg)
        print(f"\n  Written to {REGISTRY_PATH}")
