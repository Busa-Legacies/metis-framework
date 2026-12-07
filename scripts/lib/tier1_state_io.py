"""Path resolution + IO/lock/git base layer extracted from update-tier1-state.py (#6460 Slice 3).

The lowest layer of the tier-1 state mutator: it locates the repo root (location-independently,
via a marker-walk), derives the state-file paths, and performs all atomic reads/writes, the
tasks-file lock, and git-under-the-sync-lock. Byte-faithful move via scripts/extract-symbols.py;
update-tier1-state.py re-imports these names so every caller is unchanged. Depends only on the
stdlib -- fcntl/tempfile/subprocess/time/shutil are imported locally inside the functions that
use them, so they travel with the code.
"""
from __future__ import annotations

import contextlib  # noqa: F401  (used by moved functions)
import json  # noqa: F401  (used by moved functions)
import os
from pathlib import Path


# Portable repo root: REPO_ROOT (per-invocation/worktree) -> METIS_HOME (canonical)
# -> a marker-walk up from this file for the state dir (or .git). Marker-walk is
# LOCATION-INDEPENDENT: it resolves the same repo root no matter how deep the calling
# module sits (scripts/ or scripts/lib/), which is what lets the IO/paths layer be
# extracted into scripts/lib/ without breaking path resolution (#6460 Slice 3). It is
# also rename- and symlink-proof, surviving removal of any compat symlink.
def _find_repo_root() -> Path:
    env = os.environ.get("REPO_ROOT") or os.environ.get("METIS_HOME")
    if env:
        return Path(env)
    here = Path(__file__).resolve()
    for cand in (here, *here.parents):
        if (cand / "docs/process/state/tasks.json").exists() or (cand / ".git").exists():
            return cand
    return here.parents[1]  # last-resort: the pre-#6460 behavior


ROOT = _find_repo_root()


TASKS_PATH = ROOT / "docs/process/state/tasks.json"


FOCUS_PATH = ROOT / "docs/process/state/live-focus.json"


AREAS_PATH = ROOT / "docs/process/state/task-areas.json"


PROJECTS_PATH = ROOT / "docs/process/state/projects.json"


TAXONOMY_PATH = ROOT / "docs/process/taxonomy.yaml"


def load_json(path: Path):
    return json.loads(path.read_text())


def dump_json(path: Path, data):
    # ensure_ascii=False preserves raw UTF-8 (en/em dashes, etc.) so governed
    # writes don't churn unrelated lines into \uXXXX escapes in the diff.
    #
    # Atomic write (#511): serialize to a temp file in the SAME directory, fsync,
    # then os.replace onto the target. os.replace is an atomic same-filesystem
    # rename, so a reader (or a mid-write kill) sees either the complete old file
    # or the complete new one — never a torn tasks.json. The same-dir tmp
    # guarantees the rename stays on one filesystem.
    #
    # Never land an empty or short board (#14320): 2026-11-09 the board was found at 0 bytes and
    # every governed update failed until it was restored by hand. The temp file's on-disk size
    # must equal the serialized payload before the rename, and tasks.json must hold a tasks list.
    import tempfile
    if path.name == "tasks.json" and not (isinstance(data, dict) and isinstance(data.get("tasks"), list)):
        raise ValueError(f"refusing to write {path}: payload has no 'tasks' list (#14320)")
    payload = json.dumps(data, indent=2, ensure_ascii=False) + "\n"
    expected = len(payload.encode("utf-8"))
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=str(path.parent), prefix=path.name + ".", suffix=".tmp")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            f.write(payload)
            f.flush()
            os.fsync(f.fileno())
            written = os.fstat(f.fileno()).st_size
        if written != expected:
            raise OSError(f"refusing to replace {path}: temp file holds {written} of {expected} bytes (#14320)")
        os.replace(tmp, path)
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


@contextlib.contextmanager
def tasks_lock(path: Path = None):
    """Exclusive inter-process lock over a mutator's load->validate->dump window (#511).

    The four mutators (create_task/update_task/correct_state/dismiss_task) each do
    load -> mutate -> dump. Revision-CAS only guards the SAME task, so two processes
    editing DIFFERENT tasks would both load the file, both mutate their own task, and
    the second dump would silently clobber the first. An flock on a '<file>.lock'
    sidecar serializes the whole window across processes (mirrors agent-work.py
    locked_state + restamp_lease_on_transition). Together with the atomic dump_json,
    concurrent mutations of different tasks both survive and no kill leaves a torn
    file. On a platform without fcntl the lock degrades to a no-op rather than
    crashing (single-writer assumption)."""
    path = path or TASKS_PATH
    lock_path = path.with_suffix(path.suffix + ".lock")
    try:
        import fcntl
    except ImportError:
        yield
        return
    lock_path.parent.mkdir(parents=True, exist_ok=True)
    with lock_path.open("w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        try:
            yield
        finally:
            fcntl.flock(lock, fcntl.LOCK_UN)


# --- atomic governed-state commit (clobber-prevention) ------------------------
# A governed mutation written to tasks.json but left UNCOMMITTED can be silently
# lost. The auto-sync daemon (scripts/openclaw-git-sync.sh) has several paths that
# discard uncommitted working-tree changes: the bulk-deletion guard's `git reset`
# (when unrelated churn trips the delete limit), a pre-pull stash whose pop conflicts
# (`git reset --hard HEAD`), and stash pruning. The registered `taskstate` merge
# driver only protects COMMITTED blobs. So we commit the mutation the instant it is
# written, under the SAME mkdir lock the daemon uses — a committed change survives
# every daemon path (it's in HEAD / PRE_PULL_HEAD) and the merge driver unions it
# through any divergent pull. Best-effort: the canonical write already succeeded, so
# any git failure only falls back to (racy) daemon pickup and never fails the mutation.
_LOCK_DIR = Path(os.environ.get("OPENCLAW_LOCK_DIR") or (Path(os.environ.get("HOME", str(Path.home()))) / ".openclaw" / "locks"))  # override: isolate the lock for tests (#452)


_SYNC_LOCK = _LOCK_DIR / "git-sync.lock.d"


# The lock protocol (atomic owner-stamped acquire, holder-bound reclaim, owner-only release) has
# ONE implementation, scripts/lib/git-sync-lock.sh, reached through the git-lock.sh CLI (#14595).
# This used to be a Python copy of the mkdir protocol that read an ownerless lock as dead (so it
# stole a lock another acquirer was still creating), reclaimed whatever lock was there at rename
# time, and released with an unconditional rmtree.
_GIT_LOCK_SH = Path(__file__).resolve().parents[1] / "git-lock.sh"
_SYNC_LOCK_HELD = None  # the owner key git-lock.sh issued for the lock this process holds


def _git_lock_cli(*args, timeout):
    import subprocess
    env = dict(os.environ, OPENCLAW_LOCK_DIR=str(_SYNC_LOCK.parent))
    return subprocess.run(["bash", str(_GIT_LOCK_SH), *args], capture_output=True, text=True,
                          env=env, timeout=timeout)


def _acquire_sync_lock(timeout=30):
    """Acquire the git-sync lock for THIS process (the lock records os.getpid() as its holder,
    so a crash here is reclaimed like any dead holder). Returns True on success, False if it
    couldn't be taken within `timeout`s; the caller then skips the commit and relies on daemon
    pickup, so task creation never hangs on a wedged lock."""
    import subprocess
    import sys
    global _SYNC_LOCK_HELD
    wait = max(0, int(timeout))
    try:
        r = _git_lock_cli("try-acquire", "--owner-pid", str(os.getpid()),
                          "--timeout", str(wait), timeout=wait + 60)
    except (OSError, subprocess.TimeoutExpired):
        return False
    if r.stderr.strip():
        print(r.stderr.strip(), file=sys.stderr)  # reclaim notices
    out = r.stdout.strip()
    if r.returncode != 0 or not out:
        return False
    _SYNC_LOCK_HELD = out.splitlines()[-1]
    return True


def _release_sync_lock():
    """Release the lock only if this process holds it; a lock that was reclaimed from us and
    re-acquired by someone else is left alone."""
    import subprocess
    global _SYNC_LOCK_HELD
    held, _SYNC_LOCK_HELD = _SYNC_LOCK_HELD, None
    if not held:
        return
    try:
        _git_lock_cli("release", "--token", held, timeout=60)
    except (OSError, subprocess.TimeoutExpired):
        pass  # never fails the mutation; a lock we still hold is reclaimed once we exit


def _git(*args):
    import subprocess
    return subprocess.run(["git", *args], cwd=str(ROOT), capture_output=True, text=True)


def _heal_stale_index_lock():
    """Remove .git/index.lock IFF no live process owns it (mirrors git-lock.sh). A
    crashed git leaves this behind and blocks every later git op; a live holder is
    left alone (we retry instead). Returns True if a stale lock was cleared."""
    import subprocess
    r = _git("rev-parse", "--git-dir")
    if r.returncode != 0:
        return False
    lock = (ROOT / r.stdout.strip() / "index.lock") if not os.path.isabs(r.stdout.strip()) \
        else Path(r.stdout.strip()) / "index.lock"
    if not lock.exists():
        return False
    owner = subprocess.run(["lsof", str(lock)], capture_output=True, text=True)
    # lsof prints a header + a row per owning process; no rows => no live owner.
    if owner.returncode == 0 and len(owner.stdout.strip().splitlines()) > 1:
        return False  # a live process owns it — don't steal
    try:
        lock.unlink()
        return True
    except OSError:
        return False


def _git_locked(*args, retries=6):
    """Run a mutating git op, resilient to a concurrent process holding .git/index.lock.
    A different session/hook (which doesn't take our sync lock) can hold index.lock; we
    heal it if stale, else wait and retry. Returns the final CompletedProcess."""
    import time
    r = _git(*args)
    attempt = 0
    while r.returncode != 0 and "index.lock" in (r.stderr or "") and attempt < retries:
        if not _heal_stale_index_lock():
            time.sleep(0.5)  # live holder — let it finish, then retry
        attempt += 1
        r = _git(*args)
    return r
