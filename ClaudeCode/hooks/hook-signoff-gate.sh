#!/usr/bin/env bash
# hook-signoff-gate.sh — Stop hook enforcing the session final-output standard (#146 v2).
#
# Every turn that hands control back to the owner must end with the sign-off block
# (docs/process/session-output-standard.md): a `**<area> › <task>**` header plus at
# least one of Done/Verified/Check/Next/Asks. Prose-only compliance measured 2% over
# the standard's first 48h (363 stops audited 2026-06-07), so this gate checks the
# final assistant message mechanically and blocks the stop ONCE with instructions
# when the block is missing.
#
# FLUSH-RACE FIX (2026-06-07): the Stop hook can fire BEFORE the closing assistant
# text line is durably written to the transcript. The naive "last assistant text in
# the tail" then resolves to a stale earlier message and false-blocks a compliant
# turn (observed on this very feature's design-proposal turn). So we (a) skip a
# partial/unparseable final line, (b) evaluate ONLY the current turn's trailing
# assistant text (everything after the last user/tool record), and (c) SETTLE-LOOP:
# wait up to ~2s for that closing text to appear. If it never does, FAIL OPEN —
# blocking is the harmful action (it traps the session); a missed enforcement is not.
#
# Zero-LLM: pure transcript regex. Loop-safe: respects stop_hook_active. Every
# decision is logged to ~/.openclaw/logs/signoff-gate.jsonl for the compliance meter
# / false-positive review (self-heal harness).
#
# DROPPED-REQUEST GATE (#7965, weekly self-review 2026-10-07 Candidates 2-4): the
# "no-closing-text" fail-open below is ALSO the exact shape of a zeroed-out turn — the owner
# asks for something ("check the dashboard logs"), the agent ends the turn with no text
# and no tool call, and the harness renders "No response requested". The prompt-side
# nudge (hook-response-required.sh) is inject-only, so nothing structural stopped it.
# Now, when the turn produced NO tool call AND NO visible text after the settle loop,
# and the owner's last real message classifies as a request (same regexes, via
# `hook-response-required.sh --classify`), the stop is blocked ONCE with the ask quoted
# back. Scoped tightly so the flush race stays fail-open everywhere else: any tool call
# this turn, headless/sdk-cli, stop_hook_active, slash/injected prompts → allow as before.
# Logged as reason=dropped-request (lint_fp_candidate) so the FP meter watches it.
#
# NOTE (feedback_heredoc_stdin_collision): hook payload arrives on stdin; capture it
# first and pass via argv — never pipe stdin into an inline python heredoc.

INPUT=$(cat)
HOOK_DIR="$(dirname "$0")"   # sibling hook-response-required.sh lives here (repo dir or ~/.claude symlink)

# /restart pending → restart-stop-hook.sh is about to respawn the pane; don't fight it.
[[ -f "$HOME/.openclaw/pending-restart" ]] && exit 0

# Headless/lane/cron sessions (claude-task.sh, system-audit, insights, scheduled
# `claude -p`) have no the owner on the other end and often a JSON/markdown-only output
# contract — blocking them burns a turn and corrupts their output (30 headless
# blocks observed, #512). Callers export METIS_HEADLESS=1; hooks inherit the env.
[[ -n "${METIS_HEADLESS:-}" ]] && exit 0

python3 - "$INPUT" "$HOOK_DIR" <<'PYEOF'
import json, re, sys, time, os, datetime, subprocess

LOG = os.environ.get("SIGNOFF_GATE_LOG") or os.path.expanduser("~/.openclaw/logs/signoff-gate.jsonl")  # override so tests never write the prod log (#5100)
# Per-session marker of the LAST block this gate issued (reason + ts). Read on the forced
# continuation (stop_hook_active) so the closing question can be re-checked exactly once
# when the first block was for another reason (diagnostics 2026-10-12: 5 of 12 unanswered
# post-repair stops were "blocked for malformed fields / premature stop, re-stopped, never
# evaluated again"). Tests override the dir so they never touch prod state.
STATE_DIR = os.environ.get("SIGNOFF_GATE_STATE_DIR") or os.path.expanduser("~/.openclaw/state/signoff-gate")

def _marker_path(sess):
    return os.path.join(STATE_DIR, re.sub(r"[^A-Za-z0-9_.-]", "_", sess or "unknown") + ".json")

def log(rec):
    try:
        os.makedirs(os.path.dirname(LOG), exist_ok=True)
        rec["ts"] = datetime.datetime.now().isoformat(timespec="seconds")
        with open(LOG, "a") as fh:
            fh.write(json.dumps(rec) + "\n")
    except Exception:
        pass
    if rec.get("decision") == "block":
        try:
            os.makedirs(STATE_DIR, exist_ok=True)
            with open(_marker_path(rec.get("session")), "w") as fh:
                json.dump({"reason": rec.get("reason"), "ts": time.time()}, fh)
        except Exception:
            pass

try:
    payload = json.loads(sys.argv[1])
except Exception:
    sys.exit(0)  # fail open

path = payload.get("transcript_path") or ""
session = payload.get("session_id", "")

# Loop guard, bounded (the owner 2026-10-12; scoped to this turn's prompt 2026-11-09): a continuation forced by a stop hook used to exit
# here unconditionally, so a stop blocked for malformed fields / premature stop and then
# re-emitted WITHOUT the closing question was never evaluated or logged. Now: if OUR last
# block on this session (<15 min) was for a reason other than the closing question, fall
# through in RECHECK mode and evaluate ONLY the closing question, once. A prior
# missing-closing-question block (or no marker / stale marker / another hook's block)
# still exits silently, so at most two blocks per stop and never a loop.
_STRICT = {}
def _strict_recs(p):
    """Every non-blank line of the transcript parsed, raising if any line is malformed,
    read once per gate run (task 14490). answered_since_last_feedback and
    last_prompt_epoch each parsed the whole transcript on every forced continuation
    (0.9s each on a 146MB transcript); they keep their own fail values via the raise."""
    if p not in _STRICT:
        try:
            with open(p) as fh:
                _STRICT[p] = (True, [json.loads(l) for l in fh if l.strip()])
        except Exception as exc:
            _STRICT[p] = (False, exc)
    ok, val = _STRICT[p]
    if not ok:
        raise val
    return val

def answered_since_last_feedback(p):
    """True when the owner answered an AskUserQuestion AFTER the last stop-hook feedback record.

    Claude Code keeps stop_hook_active=true for the whole continuation a stop hook forced,
    and an answered question is a tool result, not a new prompt, so the flag stays set
    through any work done on the owner's answer. Without this check the loop guard exited silently
    on every later stop of that continuation (2026-10-21: a session asked the gate-forced
    question, the owner answered, it worked 10 more minutes and ended on "Asks: try the push on
    your phone" with no question and no gate log line). A fresh answer is human input, so
    evaluating again cannot loop. Fails toward False (the old silent exit)."""
    try:
        recs = _strict_recs(p)
    except Exception:
        return False
    auq_ids, answered = set(), False
    for r in recs:
        c = (r.get("message") or {}).get("content")
        if r.get("type") == "assistant" and isinstance(c, list):
            auq_ids.update(b.get("id") for b in c if isinstance(b, dict)
                           and b.get("type") == "tool_use" and b.get("name") == "AskUserQuestion")
        elif r.get("type") == "user":
            if r.get("isMeta") and isinstance(c, str) and c.startswith("Stop hook feedback"):
                answered = False
            elif isinstance(c, list) and any(isinstance(b, dict) and b.get("type") == "tool_result"
                                             and b.get("tool_use_id") in auq_ids
                                             and not b.get("is_error") for b in c):
                # is_error = a hook DENIED the question (visible-text gate); nobody answered,
                # so it is not fresh human input and must not reopen evaluation (loop risk).
                answered = True
    return answered

def last_prompt_epoch(p):
    """Epoch of the owner's last real prompt (a typed message, not hook feedback or a tool result).
    Our block marker counts for this continuation only when it is newer than that prompt.
    This replaced a 15-minute window (2026-11-09): a continuation forced by a premature-stop
    block ran 45 minutes of real work, the marker aged out, and the final "done" stop exited
    silently with no closing question and no log line. Fails toward +inf (= no recheck)."""
    try:
        recs = _strict_recs(p)
    except Exception:
        return float("inf")
    last = None
    for r in recs:
        c = (r.get("message") or {}).get("content")
        if (r.get("type") == "user" and not r.get("isMeta") and isinstance(c, str)
                and not c.startswith("Stop hook feedback") and r.get("timestamp")):
            last = r["timestamp"]
    if not last:
        return 0.0
    try:
        return datetime.datetime.fromisoformat(last.replace("Z", "+00:00")).timestamp()
    except Exception:
        return float("inf")

RECHECK = False
if payload.get("stop_hook_active") and not answered_since_last_feedback(path):
    try:
        with open(_marker_path(session)) as fh:
            _mk = json.load(fh)
        # Every closing-question reason ends the recheck: one closing-question block per
        # stop, never a loop (unasked-question-after-answer was missing here 2026-10-21..22).
        if (_mk.get("reason") not in (None, "dropped-request", "missing-closing-question",
                                      "unasked-question-after-answer",
                                      "missing-question-after-answer",
                                      "question-denied-not-reasked")
                and float(_mk.get("ts") or 0) > last_prompt_epoch(path)):
            RECHECK = True
    except Exception:
        RECHECK = False
    if not RECHECK:
        sys.exit(0)
HOOK_DIR = sys.argv[2] if len(sys.argv) > 2 else ""
if not path:
    sys.exit(0)

HEADER = re.compile(r"\*\*[^*\n]+(?:›|»|>)[^*\n]+\*\*")
# Field labels: tolerate plain (`- Next:`), bold (`**Next:**`), or bare (`Next:`).
# Tolerate a decorative prefix before the field label — bullets and arrows like
# "- → Next:" or "• Done:" are valid sign-off lines (a real "- → Next:" block was
# false-blocked 2026-06-07; surfaced by the self-heal signoff FP meter).
FIELDS = re.compile(r"^[\s\-*→›»•]*\*{0,2}(Done|Verified|Check|Next|Asks)\*{0,2}\s*:", re.M)

def is_assistant_text(rec):
    return (rec.get("type") == "assistant" and not rec.get("isSidechain"))

def text_of(rec):
    c = rec.get("message", {}).get("content")
    if isinstance(c, str):
        return c
    if isinstance(c, list):
        return "\n".join(b.get("text", "") for b in c
                         if isinstance(b, dict) and b.get("type") == "text")
    return ""

def session_did_governed_work():
    """True = this session did real project work → sign-off block REQUIRED (work
    session). False = the transcript is readable AND shows none of the work markers
    → pure chat, block relaxed to a plain ending (the owner 2026-08-23, split-by-context
    endings, feedback_response_formatting).

    Markers = a git commit or push, a PR create/merge/edit, a TASK checkout
    (agent-checkout / claim-next), a tasks.json mutation (update-tier1-state), an
    Edit/Write to any file except memory notes and scratch/tmp, or a write-verb MCP call
    (ClickUp/Notion/Gmail create, update, send...). Widened 2026-10-22: commit-only
    detection read whole Example sessions as chat.
    Deliberately NOT counted: a bare `agent-work.py claim` ad-hoc lease — those are
    taken for incidental writes like saving a memory, which is still a chat turn.

    Fails toward True (enforce) on any read/parse trouble: losing the mobile-handoff
    block on a real work session is the harmful miss; an extra block on a chat turn
    is cheap."""
    try:
        with open(path) as fh:
            raw = fh.readlines()
    except Exception:
        return True  # unreadable → enforce
    WORK = re.compile(r'git\s+commit\b|git\s+push\b|gh\s+pr\s+(create|merge|edit)\b|'
                      r'agent-checkout\b|claim-next\b|update-tier1-state\b', re.I)
    # External writes (ClickUp/Notion/Gmail/Calendar/Drive...): the read verbs never match.
    MCP_WRITE = re.compile(r'^mcp__.*__.*(create|update|delete|send|reply|forward|move|merge|'
                           r'add|remove|attach|upload|share|trash|publish|respond)', re.I)
    # File edits count, except memory notes and scratch/tmp files (a chat turn that saves
    # a memory stays chat).
    SCRATCH = re.compile(r'/memory/|/scratchpad/|^/tmp/|^/private/tmp/')
    for line in raw:
        line = line.strip()
        if not line:
            continue
        try:
            rec = json.loads(line)
        except Exception:
            continue
        content = rec.get("message", {}).get("content")
        if not isinstance(content, list):
            continue
        for b in content:
            if not isinstance(b, dict) or b.get("type") != "tool_use":
                continue
            name = b.get("name", "")
            inp = b.get("input", {}) or {}
            if name == "Bash":
                if WORK.search(str(inp.get("command", ""))):
                    return True
            elif name in ("Edit", "Write", "MultiEdit", "NotebookEdit"):
                fp = str(inp.get("file_path") or inp.get("notebook_path") or "")
                if "tasks.json" in fp or (fp and not SCRATCH.search(fp)):
                    return True
            elif MCP_WRITE.search(name):
                return True
    return False  # readable, no work markers → chat session

_PENDING = {}
def pending_background_job(window_s=2 * 3600):
    """Memoized per gate run (task 14490): a stop called it up to three times, each a full
    transcript parse."""
    if window_s not in _PENDING:
        _PENDING[window_s] = _pending_background_job(window_s)
    return _PENDING[window_s]

def _pending_background_job(window_s):
    """True = this session launched a background job (Bash/Agent run_in_background, or a
    Monitor) in the last `window_s` that is plausibly STILL RUNNING and will re-invoke us.

    Why (#7545): 44 of 47 premature-stop blocks from 2026-09-12..10-01 were sessions
    correctly idling on their OWN background build/fork/print monitor ("on build success
    ...", "the export resumes me") — nothing takeable until the harness re-invokes them.
    Blocking those forces a pointless rework turn. Structural, not prose: the exemption
    needs a REAL launched job with no completion notice after it, so saying "waiting"
    without one still blocks. Fails toward False (enforce) on any trouble.

    A job does NOT count as pending when (#12000 follow-up, 2026-10-22 audit of 51
    waiting-on-background allows; every never-notified job had been TaskStop'd):
      - its completion notice arrived, by <tool-use-id> OR by <task-id> (Monitor
        notices carry only the task id);
      - it was stopped with TaskStop / KillShell (stopped jobs never send a notice, so
        one stopped dev server exempted a session 9 times over 5 hours);
      - the launch itself failed (is_error tool_result: nothing ever started);
      - it is a long-lived server (Start/Restart/Run ... server/API): nobody waits on
        it and it never completes, so the harness will not re-invoke us;
      - it is older than `window_s` (2h, was 6h)."""
    # Only lines from this turn's start on can change the answer (launches before it are
    # skipped; stops, results and notices of a launch come after it), so read from the end
    # until the window holds the turn start, the whole file when there is none (task 14490).
    try:
        raw = _tail_until(lambda lines: any('"user"' in l and _is_real_prompt(_loads(l))
                                            for l in lines))
    except Exception:
        return False
    import datetime as _dt
    now = _dt.datetime.now(_dt.timezone.utc)
    # Scope to THIS turn (the owner 2026-10-12): only a job launched after the owner's last real
    # prompt can excuse this stop. A job from an earlier turn in the window exempted
    # every later in-progress stop of a long session (5 of 12 unanswered post-repair
    # stops were print-babysitting turns riding an hours-old Monitor).
    turn_start = -1
    for i, line in enumerate(raw):
        if '"user"' not in line:
            continue
        try:
            rec = json.loads(line)
        except Exception:
            continue
        if _is_real_prompt(rec):
            turn_start = i
    SERVER = re.compile(r"^\s*(re)?(start|run|launch|serve|boot|spin up)\b.*\b(server|api)\b", re.I)
    TASK_ID = re.compile(r"with ID: (\w+)|\(task (\w+)|agentId: (\w+)")
    launches = {}      # tool_use_id -> line index
    task_of = {}       # tool_use_id -> task id
    stopped = set()    # task ids passed to TaskStop / KillShell
    whole = "".join(raw)
    for i, line in enumerate(raw):
        line = line.strip()
        if not line or ('"tool_use"' not in line and '"tool_result"' not in line):
            continue
        try:
            rec = json.loads(line)
        except Exception:
            continue
        content = rec.get("message", {}).get("content")
        if not isinstance(content, list):
            continue
        for b in content:
            if not isinstance(b, dict):
                continue
            if b.get("type") == "tool_result" and b.get("tool_use_id") in launches:
                tid = b["tool_use_id"]
                if b.get("is_error"):
                    launches.pop(tid, None)  # the launch failed: nothing is running
                    continue
                m = TASK_ID.search(json.dumps(b.get("content")))
                if m:
                    task_of[tid] = next(g for g in m.groups() if g)
                continue
            if b.get("type") != "tool_use":
                continue
            inp = b.get("input", {}) or {}
            if b.get("name") in ("TaskStop", "KillShell", "KillBash"):
                stopped.add(str(inp.get("task_id") or inp.get("shell_id") or inp.get("id") or ""))
                continue
            if i <= turn_start:
                continue
            ts = rec.get("timestamp")
            if ts:
                try:
                    t = _dt.datetime.fromisoformat(str(ts).replace("Z", "+00:00"))
                    if t.tzinfo is None:
                        t = t.replace(tzinfo=_dt.timezone.utc)
                    if (now - t).total_seconds() > window_s:
                        continue
                except Exception:
                    pass
            # Real transcripts store the flag as the STRING "true" (verified 2026-10-04), not a bool.
            bg = str(inp.get("run_in_background", "")).strip().lower() == "true"
            if not (bg or b.get("name") == "Monitor") or not b.get("id"):
                continue
            if b.get("name") == "Bash" and SERVER.search(str(inp.get("description") or "")):
                continue  # a long-lived server is not awaited and never completes
            launches[b["id"]] = i
    for tuid, i in launches.items():
        tk = task_of.get(tuid)
        if tk and tk in stopped:
            continue
        later = raw[i + 1:]
        if any(f"<tool-use-id>{tuid}</tool-use-id>" in l for l in later):
            continue
        # A Monitor/Bash notice by task id; a Monitor <event> notice alone does not end it.
        if tk and re.search(r"<task-id>" + re.escape(tk) + r"</task-id>(?:(?!</task-notification>).)*?<status>",
                            whole, re.S):
            continue
        return True
    return False


def _tail_lines(p, nbytes=262144):
    """Last ~256KB of the transcript as lines (first partial line dropped). Latency fix
    (harness audit 2026-10-05, #7608): the settle loop re-read + re-parsed the WHOLE
    transcript every 60ms iteration (1.6MB+ in long sessions)."""
    with open(p, "rb") as fh:
        fh.seek(0, 2)
        size = fh.tell()
        start = max(0, size - nbytes)
        fh.seek(start)
        data = fh.read()
    lines = data.decode("utf-8", "replace").splitlines(True)
    if start > 0 and lines:
        lines = lines[1:]
    return lines, start > 0

def _tail_raw(p, nbytes):
    """Last `nbytes` of the transcript as lines exactly as a text-mode readlines() of the
    whole file yields them (newline-only split, universal newlines, strict UTF-8), the
    partial first line dropped. Returns (lines, truncated)."""
    with open(p, "rb") as fh:
        fh.seek(0, 2)
        size = fh.tell()
        start = max(0, size - nbytes)
        fh.seek(start)
        data = fh.read()
    if start > 0:
        cut = data.find(b"\n")
        data = data[cut + 1:] if cut >= 0 else b""
    text = data.decode("utf-8")
    if "\r" in text:
        text = text.replace("\r\n", "\n").replace("\r", "\n")
    parts = text.split("\n")
    lines = [x + "\n" for x in parts[:-1]] + ([parts[-1]] if parts[-1] else [])
    return lines, start > 0

def _tail_until(enough, nbytes=1 << 20):
    """Smallest window from the end (1MB, x4 each round) whose lines satisfy `enough`, or
    the whole file. Replaces whole-transcript reads whose answer only depends on the
    current turn (task 14490: transcripts reach 146MB, one full parse is ~1s)."""
    while True:
        lines, truncated = _tail_raw(path, nbytes)
        if not truncated or enough(lines):
            return lines
        nbytes *= 4

def _loads(line):
    try:
        return json.loads(line)
    except Exception:
        return {}

def _is_real_prompt(rec):
    """A user record that is the owner's message (not a tool_result, not meta/injected)."""
    if rec.get("type") != "user" or rec.get("isMeta"):
        return False
    c = (rec.get("message") or {}).get("content")
    if isinstance(c, str):
        return True
    if isinstance(c, list):
        kinds = {b.get("type") for b in c if isinstance(b, dict)}
        return "tool_result" not in kinds and bool(kinds & {"text", "image"})
    return False

_TLTP = []
def turn_last_tool_and_prompt():
    """Memoized per gate run (task 14490): dropped_request and closing_question_verdict
    both call it, and its fallback parsed the whole transcript each time."""
    if not _TLTP:
        _TLTP.append(_turn_last_tool_and_prompt())
    return _TLTP[0]

def _turn_last_tool_and_prompt():
    """(name of the LAST tool_use since the owner's last real message, that message's text).
    Name is None when the turn made no tool call; ("?", "") when the boundary can't be found."""
    tail, truncated = _tail_lines(path)
    recs = []
    for line in tail:
        try:
            recs.append(json.loads(line))
        except Exception:
            pass
    start = next((i for i in range(len(recs) - 1, -1, -1) if _is_real_prompt(recs[i])), None)
    if start is None and truncated:
        # Boundary older than the 256KB tail window: a heavy turn (big tool outputs,
        # injected context blocks) pushed the owner's last real prompt out of the tail, so
        # the tail alone has no prompt. Fall back to the full file rather than
        # returning "?" — which would blanket-EXEMPT the closing-question gate on
        # exactly the long working sessions that most need it (the inertness root
        # cause, 2026-10-06). Mirrors read_turn_text's full-file fallback; the tail
        # read itself is the #7608 latency fix, not a correctness boundary.
        # Task 14490: grow the window from the end instead of parsing the whole file. Same
        # answer: the window must hold the last real prompt AND at least 50 records (the
        # sdk-cli check reads the last 50), or be the whole file.
        def _parse(lines):
            out = []
            for line in lines:
                try:
                    out.append(json.loads(line))
                except Exception:
                    pass
            return out
        def _enough(lines):
            r = _parse(lines)
            return len(r) >= 50 and any(_is_real_prompt(x) for x in r)
        try:
            recs = _parse(_tail_until(_enough))
        except Exception:
            return ("?", "")
        start = next((i for i in range(len(recs) - 1, -1, -1) if _is_real_prompt(recs[i])), None)
    if start is None:
        return ("?", "")
    c = (recs[start].get("message") or {}).get("content")
    prompt = c if isinstance(c, str) else " ".join(
        b.get("text", "") for b in c if isinstance(b, dict) and b.get("type") == "text")
    # Headless `claude -p` / SDK runs record entrypoint "sdk-cli" (interactive = "cli"); nobody is
    # there to answer, so the closing question doesn't apply (2026-10-05: 371 of 400 recent
    # transcripts were sdk-cli, none ever asked). Several batch runners don't set METIS_HEADLESS.
    if any(r.get("entrypoint") == "sdk-cli" for r in recs[-50:]):
        return ("?", "")
    last = None
    for r in recs[start + 1:]:
        if r.get("type") == "assistant":
            for b in (r.get("message") or {}).get("content") or []:
                if isinstance(b, dict) and b.get("type") == "tool_use":
                    last = b.get("name")
                    # The close-out path: the owner picked "Close out" on the close-out question
                    # and the turn ran the /end skill, so this stop is the /end advisory.
                    if last == "Skill" and str((b.get("input") or {}).get("skill", "")).lstrip("/") \
                            in ("end", "close", "restart"):
                        global TURN_RAN_END
                        TURN_RAN_END = True
    return (last, prompt)

TURN_RAN_END = False

def read_turn_text():
    """Return (closing_text, partial_final_line) for the CURRENT turn.

    closing_text = concatenation of assistant text blocks AFTER the last user/tool
    record (the turn's visible closing message). None if no assistant text has
    landed yet for this turn. partial_final_line=True if the last physical line
    failed to parse (file mid-write) — caller should keep waiting.
    """
    try:
        raw, truncated = _tail_lines(path)
    except Exception:
        return (None, True)  # treat as not-yet-readable → wait

    recs, partial = [], False
    for i, line in enumerate(raw):
        line = line.strip()
        if not line:
            continue
        try:
            recs.append(json.loads(line))
        except Exception:
            # Only a malformed *final* line signals an in-progress write.
            if i >= len(raw) - 2:
                partial = True
            # otherwise it's some other junk line; ignore it.

    # Find the boundary: the last user-role record (real prompt OR tool_result).
    last_user = -1
    for idx in range(len(recs) - 1, -1, -1):
        if recs[idx].get("type") == "user":
            last_user = idx
            break
    if last_user == -1 and truncated:
        # boundary older than the tail window -> rare; fall back to the full file
        try:
            with open(path) as fh:
                raw = fh.readlines()
        except Exception:
            return (None, True)
        recs = []
        for line in raw:
            line = line.strip()
            if line:
                try:
                    recs.append(json.loads(line))
                except Exception:
                    pass
        for idx in range(len(recs) - 1, -1, -1):
            if recs[idx].get("type") == "user":
                last_user = idx
                break

    parts = [text_of(r) for r in recs[last_user + 1:] if is_assistant_text(r)]
    closing = "\n".join(p for p in parts if p.strip())
    return (closing if closing.strip() else None, partial)

def dropped_request():
    """(tier, prompt) when this turn DROPPED an explicit ask: the owner's last real message
    classifies as a request (hook-response-required.sh --classify -> ask|request|next|
    question) and the turn made NO tool call. Caller has already established there is no
    visible text. None (= allow, the old fail-open) on any doubt: a tool ran, boundary
    unknown or sdk-cli ("?"), slash / injected prompt, classifier missing or erroring."""
    try:
        last_tool, prompt = turn_last_tool_and_prompt()
    except Exception:
        return None
    if last_tool is not None or not prompt:
        return None
    p = prompt.strip()
    if not p or p.startswith("<") or p.startswith("/"):
        return None
    clf = os.path.join(HOOK_DIR, "hook-response-required.sh")
    if not HOOK_DIR or not os.path.exists(clf):
        return None
    try:
        tier = subprocess.run(["bash", clf, "--classify", p[:4000]], capture_output=True,
                              text=True, timeout=5).stdout.strip()
    except Exception:
        return None
    return (tier, p) if tier in ("ask", "request", "next", "question") else None

# --- Settle loop: wait for the closing text to flush (max ~2s) ---
deadline = time.time() + 2.0
closing = None
iters = 0
while time.time() < deadline:
    iters += 1
    closing, partial = read_turn_text()
    if closing is not None and not partial:
        break
    time.sleep(0.06)

if closing is None:
    # No visible text this turn. If the owner asked for something and NO action was taken
    # either, that is the dropped-request zero-out (#7965): block once, quote the ask.
    _dr = dropped_request()
    if _dr:
        _tier, _p = _dr
        log({"session": session, "decision": "block", "reason": "dropped-request",
             "tier": _tier, "lint_fp_candidate": True, "settle_iters": iters,
             "prompt": _p[:200]})
        print(json.dumps({"decision": "block", "reason": (
            "DROPPED-REQUEST GATE (#7965): the owner's last message is an explicit ask (" + _tier
            + "): \"" + _p[:160].replace("\n", " ") + "\" — and this turn produced NO "
            "visible response and NO action. A request never ends as 'no response requested'. "
            "Do the ask now (or answer it directly); if it cannot be done in this turn, say so "
            "explicitly and state what you need. Then close normally (sign-off block + "
            "AskUserQuestion on a work session).")}))
        sys.exit(0)
    # Otherwise the closing text never landed within budget → fail open (do NOT block).
    log({"session": session, "decision": "allow", "reason": "no-closing-text",
         "settle_iters": iters})
    sys.exit(0)

# ── Chat-vs-work split (the owner 2026-08-23) ─────────────────────────────────────
# The sign-off block exists for the mobile-handoff use case on real work. A pure
# conversational session (no commit / task checkout / tasks.json edit) doesn't need
# it — the block is clutter there. Relax for chat; keep full enforcement for work.
# Detection fails toward enforcement, so a real work session never loses its block.
# A closing text that carries the sign-off header is a self-declared work stop: the
# session judged it real work (2026-10-22: a Example session logging ClickUp tickets and
# writing full sign-off blocks never ran `git commit` here, so every stop read as chat and
# the owner typed "ask again" 7 times). session_did_governed_work also counts pushes, PRs,
# external writes and file edits now.
if not HEADER.search(closing) and not session_did_governed_work():
    log({"session": session, "decision": "allow", "reason": "chat-session",
         "settle_iters": iters})
    sys.exit(0)

_NONEISH = re.compile(r"(none|n/?a|nothing|no\b|[-—–])", re.I)

def open_ask(text):
    """True when the text leaves something for the owner to answer: a non-empty Asks: or
    Proposed ...: field, or a final line that ends in a question mark."""
    if not text:
        return False
    for m in re.finditer(r"^[\s\-*→›»•]*\*{0,2}(Asks|Proposed[^:\n]*)\*{0,2}\s*:\s*(.*)$", text, re.I | re.M):
        v = m.group(2).strip().strip(".*_ ")
        if v and not _NONEISH.match(v):
            return True
    lines = [l.strip() for l in text.strip().splitlines() if l.strip() and not l.strip().startswith("```")]
    return bool(lines) and lines[-1].rstrip("*_ ").endswith("?")

def last_question_state():
    """State of the transcript's last AskUserQuestion: "answered" (a normal tool_result,
    i.e. the owner's answer), "denied" (an is_error result: a PreToolUse hook such as the
    visible-text gate refused it, so the question never reached the owner), or "pending"."""
    try:
        tail, _ = _tail_lines(path)
    except Exception:
        return "pending"
    global LAST_ANSWER
    qid, state = None, "pending"
    for line in tail:
        try:
            r = json.loads(line)
        except Exception:
            continue
        c = (r.get("message") or {}).get("content")
        if not isinstance(c, list):
            continue
        for b in c:
            if not isinstance(b, dict):
                continue
            if b.get("type") == "tool_use" and b.get("name") == "AskUserQuestion":
                qid, state = b.get("id"), "pending"
            elif b.get("type") == "tool_result" and qid and b.get("tool_use_id") == qid:
                state = "denied" if b.get("is_error") else "answered"
                LAST_ANSWER = json.dumps(b.get("content"))
    return state

LAST_ANSWER = ""
# the owner's answer DEFERS the thread ("later", "I'll decide"): the reply idles on the sign-off
# with no new question (feedback_no_parked_question_for_later, 2026-10-21: a parked
# question after "I'll answer later" was denied).
DEFERS = re.compile(
    r"=\\?\"[^\"]*\b(later|not now|can'?t right now|hold( off)?|pause|"
    r"i'?ll (answer|decide|get back|do it|handle it|check))\b", re.I)
# the owner's answer CLOSES the thread ("No, all set"): the next question is the close-out one,
# "Close out this session?" (the owner 2026-11-09: a silent stop after "all set" left him
# typing "ask again"; "if we've answered all set the next question should be close out,
# end session"). Checked before DEFERS so "all set, later" still gets the close-out ask.
CLOSES = re.compile(
    r"=\\?\"[^\"]*\b(all set|that'?s (all|it)|nothing (else|more)|no,? thanks|stop here|"
    r"done for (now|today)|wrap (it )?up)\b", re.I)

def session_parked():
    """True while this session has a park marker (scripts/park-session.py, task 16135). A
    `parked` stop is a session idling until its wake date: the wake sweep resumes it, so a
    closing question would only sit in the owner's Waiting list, which is what parking avoids."""
    d = os.environ.get("CLAUDE_SESSION_STATE_DIR") or os.path.expanduser("~/.openclaw/state/claude-sessions")
    try:
        for fn in os.listdir(d):
            if fn.endswith(".parked"):
                try:
                    with open(os.path.join(d, fn)) as fh:
                        if json.load(fh).get("session_id") == session:
                            return True
                except Exception:
                    continue
    except OSError:
        pass
    return False

def closing_question_verdict(status):
    """(block_reason_or_None, allow_reason_or_None, last_tool). The one rule, used by the
    normal end-of-gate path and by the bounded RECHECK on a forced continuation."""
    try:
        last_tool, prompt = turn_last_tool_and_prompt()
    except Exception:
        last_tool, prompt = ("?", "")
    ending = bool(re.search(r"<command-name>/(end|close|restart)</command-name>", prompt or "")) \
        or bool(re.search(r"(?im)^\s*/(end|restart)\b", prompt or ""))
    if ending or TURN_RAN_END:
        return (None, "end-advisory", last_tool)
    if status == "parked":
        return (None, "parked", last_tool) if session_parked() else ("parked-without-marker", None, last_tool)
    if last_tool == "?":
        return (None, "compliant", last_tool)
    if last_tool == "AskUserQuestion":
        # Stop only fires after the question resolves, so last_tool == AskUserQuestion means
        # the text after it is a REPLY to the owner's answer, or the question was DENIED by a hook
        # and never reached him. Either way this stop has no question of its own. The old
        # rule counted it as the close unless the reply had an Asks:/Proposed:/trailing "?"
        # (2026-10-22 audit: replies like "done, the pane opens the hub" after the owner answered,
        # and a visible-text-denied question followed by "Asks: the three decisions above",
        # both ended with no picker and the owner had to type "ask again").
        _qs = last_question_state()
        if _qs == "pending":
            return (None, "compliant", last_tool)
        if _qs == "denied":
            return ("question-denied-not-reasked", None, last_tool)
        if CLOSES.search(LAST_ANSWER):
            return ("close-out-question-missing", None, last_tool)
        if DEFERS.search(LAST_ANSWER):
            return (None, "answer-deferred-thread", last_tool)
        if open_ask(closing):
            return ("unasked-question-after-answer", None, last_tool)
        if not (status in ("banked", "in-progress") and pending_background_job()):
            return ("missing-question-after-answer", None, last_tool)
    # Background exemption: NON-TERMINAL stops only (the owner 2026-10-06), job launched THIS
    # turn only (the owner 2026-10-12).
    if status in ("banked", "in-progress") and pending_background_job():
        return (None, "waiting-on-background", last_tool)
    return ("missing-closing-question", None, last_tool)

CLOSING_QUESTION_TEXT = (
    "CLOSING-QUESTION GATE: this work-session stop ends without an AskUserQuestion. "
    "Every stop, 'done' and 'blocked' included, closes with one "
    "(docs/process/session-output-standard.md § Close every turn with an "
    "AskUserQuestion); the only exception is a /end or /restart advisory. If your "
    "summary/sign-off is already on screen as this turn's final text, that is the expected "
    "order (2026-10-21: turn-final text always shows, text right before a question often "
    "does not). Do NOT redo work or re-emit the sign-off. Call AskUserQuestion now with a "
    "SHORT question (one or two lines, no summary repeated) about the real next-step / "
    "direction choice or the decision that gates further work: 2-4 informed options, "
    "recommended first, Asks:/Proposed: detail in the option descriptions. If the only "
    "question you can think of is 'continue?', the work is not done: do it instead. If "
    "the only step left is dated (a soak or review day) and needs nothing from the owner "
    "before then, park instead of asking: scripts/park-session.py --task '<#id>' --until "
    "<date>, then sign off with status 'parked' (no question).")

CLOSE_OUT_TEXT = (
    "CLOSE-OUT QUESTION GATE: the owner answered that the thread is all set, so this stop's "
    "closing question is the close-out one (the owner 2026-11-09). Do NOT redo work or "
    "re-emit the sign-off. Call AskUserQuestion now: 'Close out this session?' with "
    "options 'Close out (Recommended)' (run the /end close sequence) and 'Keep it open' "
    "(something else to do here). On 'Close out', invoke the end skill.")

PARKED_TEXT = (
    "PARKED-STOP GATE: this sign-off says 'parked' but the session has no park marker. Run "
    "`python3 scripts/park-session.py --task '<#id>' --until <YYYY-MM-DD>` first (it sets the "
    "task waiting with a resume wake and marks this session parked), then stop again. If the "
    "session should not park, use another status and close with an AskUserQuestion.")

def block_text(reason):
    if reason == "parked-without-marker":
        return PARKED_TEXT
    return CLOSE_OUT_TEXT if reason == "close-out-question-missing" else CLOSING_QUESTION_TEXT

if RECHECK:
    _rs = re.search(r'\*\*[^*\n]+(?:›|»|>)[^*\n]+\*\*\s*[—–\-]+\s*\*{0,2}'
                    r'(done|banked|blocked|parked|in[\s-]?progress)', closing, re.I)
    _rstatus = re.sub(r'\s+', '-', _rs.group(1).strip().lower()) if _rs else ""
    _blk, _alw, _lt = closing_question_verdict(_rstatus)
    if _blk:
        log({"session": session, "decision": "block", "reason": _blk, "recheck": True,
             "status": _rstatus, "last_tool": _lt, "settle_iters": iters, "tail": closing[-400:]})
        print(json.dumps({"decision": "block", "reason": block_text(_blk)}))
    else:
        log({"session": session, "decision": "allow", "reason": _alw, "recheck": True,
             "status": _rstatus, "last_tool": _lt, "settle_iters": iters})
    sys.exit(0)

h = bool(HEADER.search(closing))
f = bool(FIELDS.search(closing))

# ── Stop-LEGITIMACY gate (2026-07-12, the owner) ──────────────────────────────────
# The format check above answers "is the sign-off well-formed?" It never asked
# the prior question: "should this turn have stopped at ALL?" A real premature
# stop got past it — a slice was banked mid-multi-step queue, with a Next: action
# and no ask, i.e. "I know the next step and need nothing from the owner." That is not a
# valid hand-back: "work banked" is not a standalone stop reason mid-task (see the
# doctrine — a turn may only end for input-needed / blocked / genuinely all-done).
#
# The pattern is detectable from the block itself: status is banked|in-progress
# (explicitly "continuing"), there IS a Next: action, and there is NO real Asks:
# and NO Check: (nothing the owner must provide or eyeball). done|blocked are terminal
# and always allowed; a real Asks:/Check: means the owner genuinely gates the next step.
# Fail-open on any ambiguity, and stop_hook_active (above) already caps this at one
# nudge per turn — a missed nudge is cheap, a trapped session is not.
def _field(label):
    m = re.search(r'^[\s\-*→›»•]*\*{0,2}' + label + r'\*{0,2}\s*:\s*(.*)$',
                  closing, re.I | re.M)
    return m.group(1).strip() if m else None

def _is_empty_or_none(s):
    if s is None:
        return True
    t = s.strip().lower().strip('.*_ ')
    if not t:
        return True
    # "none", "n/a", "nothing", "no ...", or a bare dash lead → not a real ask/check.
    return bool(re.match(r'(none|n/?a|nothing|no\b|[-—–])', t))

_sm = re.search(
    r'\*\*[^*\n]+(?:›|»|>)[^*\n]+\*\*\s*[—–\-]+\s*\*{0,2}'
    r'(done|banked|blocked|parked|in[\s-]?progress)', closing, re.I)
_status = re.sub(r'\s+', '-', _sm.group(1).strip().lower()) if _sm else ""

_has_next = not _is_empty_or_none(_field("Next"))
_has_asks = not _is_empty_or_none(_field("Asks"))
_has_check = not _is_empty_or_none(_field("Check"))

# The premature-stop tell is status-AGNOSTIC at its core: a takeable Next: with no
# Asks:/Check: means "I know the next step and need nothing from the owner" — not a valid
# hand-back. `blocked` is the SOLE exemption (genuinely cannot proceed; its Next: is the
# planned resumption). `banked`/`in-progress` (explicitly "continuing") trip it, AND so
# does `done`: a `done` carrying a dangling forward Next: is the SAME premature stop
# wearing a terminal label — the loophole the owner hit 2026-07-21 (work marked 'done' with a
# takeable Next: and no ask slipped through as "compliant"). The doctrine already says a
# true `done` DROPS the forward Next:, so enforce that instead of trusting the label.
_dangling_next = _has_next and not _has_asks and not _has_check
_premature_active = _status in ("banked", "in-progress") and _dangling_next
_premature_done = _status == "done" and _dangling_next

if h and f and _premature_active and pending_background_job():
    # Idling on our own tracked background job is a legitimate stop (#7545): the harness
    # re-invokes the session on its notification; there is nothing takeable meanwhile.
    log({"session": session, "decision": "allow", "reason": "waiting-on-background",
         "status": _status, "settle_iters": iters})
    sys.exit(0)

if h and f and (_premature_active or _premature_done):
    _reason_tag = "done-with-dangling-next" if _premature_done else "premature-stop"
    log({"session": session, "decision": "block", "reason": _reason_tag,
         "status": _status, "settle_iters": iters, "tail": closing[-400:]})
    if _premature_done:
        _block_msg = (
            "STOP-LEGITIMACY GATE: you marked this stop 'done' but left a Next: action with "
            "no Asks:/Check: — a takeable next step you need nothing from the owner for. A true "
            "'done' hands back with NO forward-looking Next: (docs/process/"
            "session-output-standard.md § Stop discipline). Either (a) that Next: is in-scope "
            "takeable work — then it is NOT done: DO it now and keep working until you "
            "genuinely hit all-done / blocked / need-the owner; or (b) it is real future-scope — "
            "log it as a task or suggestion (never dangle a path-forward only in chat — "
            "feedback_log_suggestions_always) and DROP the Next: line. Do NOT just re-emit "
            "the same block unchanged."
        )
    else:
        _block_msg = (
            "STOP-LEGITIMACY GATE: your sign-off is status '" + _status + "' with a "
            "Next: action and no Asks:/Check: — you know the next step and need nothing "
            "from the owner. That is NOT a valid stop. 'Work banked' is not a standalone stop "
            "reason mid-task (docs/process/session-output-standard.md § Stop discipline): "
            "a turn may only end for input-needed, blocked, or genuinely-all-done. Banking "
            "(commit/push) is continuous, not a hand-back. Do NOT re-emit the sign-off — "
            "instead DO the Next: action and keep working through the remaining queued work "
            "until you hit a genuine pause: everything is done, you are blocked, or you need "
            "the owner's input (then state it in Asks:/Check:). If you truly are all-done, change "
            "the status to 'done' and drop the forward-looking Next:. If the only step left is dated "
            "(a soak or review day) and needs nothing from the owner before then, park instead: "
            "scripts/park-session.py --task '<#id>' --until <date>, then sign off 'parked'."
        )
    print(json.dumps({"decision": "block", "reason": _block_msg}))
    sys.exit(0)

# ── Substance lints (#519) ──────────────────────────────────────────────────
# The gate above proves the block is well-FORMED; it never checked whether the
# fields carry real SUBSTANCE. the owner corrected substance ~7 times (Asks: listing
# non-asks; bare option letters as the whole Next/Asks; play-by-play) and first-try
# compliance sat ~60%. These two lints are FAIL-OPEN (only high-confidence patterns
# fire; anything ambiguous is allowed) and every decision is logged with
# lint_fp_candidate:true so the self-heal FP meter can watch them for a week before
# they're trusted. Extends #345's enforcement-gap audit (two of its "needs-gate"
# items that were left honor-only). stop_hook_active caps this at one nudge/turn.
def _lint_substance():
    asks = _field("Asks")
    nxt = _field("Next")

    # Lint B — a bare option token as the WHOLE Next:/Asks: content ("2b", "a", "1a").
    # R10 (the owner 2026-07-14): a decide/confirm hand-back must restate the decidable
    # content on a `Proposed <X>:` line, never a bare key the owner can't map on mobile.
    # Token shape only (one letter ± ≤2 digits) → real word-actions never match.
    tok = re.compile(r'^\s*[*_]*\s*([0-9]{1,2}[a-z]?|[a-z][0-9]{0,2})\s*[*_.]*\s*$', re.I)
    for label, val in (("Next", nxt), ("Asks", asks)):
        if val is not None and tok.match(val):
            return ("SUBSTANCE LINT (bare option token): your " + label + ": line is just \""
                    + val.strip() + "\" — a bare option key. On mobile the owner can't map a bare "
                    "letter/number to what it selects. Put the decidable content on a "
                    "`Proposed <X>:` line (the option's real scope/copy) and make " + label
                    + ": a full imperative. See docs/process/session-output-standard.md R10.",
                    "bare-option-token")

    # Lint A — an Asks: line that is really the AGENT's own next action, not a request
    # TO the owner ("I'll…", "proceeding", "FYI…"). Empty/"none" is handled above (allowed);
    # this fires only on non-empty self-directed prose in the Asks slot.
    if asks is not None and asks.strip():
        selfdir = re.compile(
            r"^\s*[*_]*\s*(i['’]?ll\b|i will\b|i['’]?m going\b|i plan\b|proceeding\b|"
            r"continuing\b|moving on\b|will now\b|keep(ing)? going\b|next i\b|going to\b|"
            r"fyi\b|just (a )?not)", re.I)
        if selfdir.match(asks):
            return ("SUBSTANCE LINT (Asks is not an ask): your Asks: line \"" + asks.strip()[:80]
                    + "\" describes YOUR own next action, not something you need FROM the owner. Asks: "
                    "is an explicit blocker/action for the owner — if there is none, OMIT the line; if "
                    "it's your plan, move it to Next:. See docs/process/session-output-standard.md.",
                    "asks-not-an-ask")

    return (None, None)

if h and f:
    try:
        _lint_reason, _lint_tag = _lint_substance()
    except Exception:
        _lint_reason, _lint_tag = (None, None)  # fail open — never trap on a lint bug
    if _lint_reason:
        log({"session": session, "decision": "block", "reason": "substance-lint",
             "lint": _lint_tag, "lint_fp_candidate": True, "status": _status,
             "settle_iters": iters, "tail": closing[-400:]})
        print(json.dumps({"decision": "block", "reason": _lint_reason}))
        sys.exit(0)
    # ── Closing question (the owner 2026-07-27; enforced 2026-10-05) ─────────────────
    # session-output-standard.md: every work-session hand-back ENDS with an
    # AskUserQuestion; the sole exception is a /end or /restart advisory. Nothing
    # enforced it, and two restatements had drifted to "non-terminal" stops, so
    # fleet-wide only ~10-25% of `done` stops asked (audit 2026-10-05: <<MACHINE_1_ID>> 9.7%
    # of 93, <<MACHINE_2_ID>> 14.3% of 77, Air 25% of 12). The check: the LAST tool call of
    # the turn (since the owner's last real message) must be AskUserQuestion. Exempt: an
    # end/restart turn, and idling on our own tracked background job (the harness
    # re-invokes us; a question would block that). Fail open on any parse trouble;
    # stop_hook_active caps it at one nudge per stop.
    _blk, _alw, _last_tool = closing_question_verdict(_status)
    if _blk:
        log({"session": session, "decision": "block", "reason": _blk,
             "status": _status, "last_tool": _last_tool, "settle_iters": iters,
             "tail": closing[-400:]})
        print(json.dumps({"decision": "block", "reason": block_text(_blk)}))
        sys.exit(0)
    # Allow, labeled by the path that produced it (2026-10-12: every allow here used to read
    # "compliant", so background-exempt stops were invisible to the inertness audit).
    log({"session": session, "decision": "allow", "reason": _alw,
         "status": _status, "last_tool": _last_tool, "settle_iters": iters})
    sys.exit(0)

# Non-compliant: block once. Record the tail so the FP meter can spot regex misses, AND a
# `reason` tag (#5245 diagnostics: this fallthrough block logged no reason, so 69% of caught
# sign-off attempts read as "(empty reason)" in the audit — undiagnosable). Tag by what failed.
_fallthrough_reason = ("missing-signoff-block" if not h and not f
                       else "missing-signoff-header" if not h
                       else "malformed-signoff-fields")
log({"session": session, "decision": "block", "reason": _fallthrough_reason,
     "header_match": h, "fields_match": f, "settle_iters": iters, "tail": closing[-400:]})
print(json.dumps({
    "decision": "block",
    "reason": (
        "SIGN-OFF GATE (#146): your final message is missing the required sign-off "
        "block — every stop returns control to the owner and must carry project+task context "
        "(docs/process/session-output-standard.md). Do NOT redo or continue any work. "
        "Emit ONE short message that is just the sign-off block: header "
        "`**<area> › <#id slug | ad-hoc label>** — <done|banked|blocked|parked|in-progress>` "
        "followed by the applicable fields (Done: / Verified: / Check: / Next: / Asks:). "
        "Minimal form (header + Next: or Asks:) is fine for conversational turns."
    ),
}))
sys.exit(0)
PYEOF
exit 0
