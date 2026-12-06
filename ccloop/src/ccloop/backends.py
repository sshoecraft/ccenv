"""Session backends: the program ccloop runs for each session of a run.

Claude Code is built in and is the default. Any other backend is a separately
installed package that registers an object under the ``ccloop.backends``
entry-point group, and ``CCLOOP_BACKEND=<name>`` selects it::

    [project.entry-points."ccloop.backends"]
    mybackend = "mypackage.backend"

The registered object (a module or an instance) provides three callables:

``executable() -> str``
    Path of the program the backend drives. Raise ``RuntimeError`` when it is
    not installed; ccloop refuses the run with that message.

``command(prompt_file, model, effort) -> list[str]``
    The argv for one headless session. ``prompt_file`` is the handoff prompt
    ccloop wrote; ``model`` and ``effort`` are ``""`` when unset. The session
    runs in the project directory with ccloop's session environment, writes
    its transcript to ``$CCLOOP_TRANSCRIPT_PATH`` in Claude Code's JSONL record
    shape (the summarizer and the no-progress guard read it), and signals
    completion through ``$CCLOOP_RESUME_FILE`` or the criteria marker exactly
    as a Claude session does.

``preamble(iteration, criteria, marker) -> str``
    The text that opens the handoff prompt in place of Claude's preamble.
    ``criteria`` is the run's criteria text (``""`` in DONE-marker mode) and
    ``marker`` the path of the criteria-met file.

An external backend gets none of ccloop's Claude Code hooks (guard, keepgoing,
delegate), so it runs headless only and never under ccdirector, which steers
its workers through those hooks.
"""

import os
import re
from importlib import metadata
from pathlib import Path

from . import transcript as tx

GROUP = "ccloop.backends"
DEFAULT = "claude"
# The run directory file that records which backend the run belongs to.
RECORD = "backend"
REQUIRED = ("executable", "command", "preamble")
# A backend's transcripts live in <run-dir>/<name>/, so the name must be a
# plain directory name that cannot land on one of the run's own entries.
NAME = re.compile(r"[A-Za-z0-9][A-Za-z0-9_.-]*\Z")
RESERVED = {"transcripts"}


class BackendError(Exception):
    """The selected backend cannot run this session."""


def selected():
    """The backend name the environment asks for."""
    return os.environ.get("CCLOOP_BACKEND", "").strip() or DEFAULT


def check_mode(name, interactive):
    """Refuse modes an external backend cannot serve."""
    if name == DEFAULT:
        return
    if interactive:
        raise BackendError(
            f"the {name} backend runs headless only; pass --headless")
    if os.environ.get("CCDIRECTOR_ROLE"):
        raise BackendError(
            f"ccdirector steers its sessions through Claude Code hooks, which "
            f"the {name} backend does not have; unset CCLOOP_BACKEND")


def find(name):
    """The installed entry point registered as ``name``, or None."""
    found = metadata.entry_points()
    if hasattr(found, "select"):
        candidates = found.select(group=GROUP)
    else:  # Python 3.9: a dict of group -> entry points
        candidates = found.get(GROUP, [])
    for entry in candidates:
        if entry.name == name:
            return entry
    return None


def load(name):
    """The backend object for ``name``; None for the built-in Claude backend."""
    if name == DEFAULT:
        return None
    if not NAME.match(name) or name in RESERVED:
        raise BackendError(f"invalid backend name: {name!r}")
    entry = find(name)
    if entry is None:
        raise BackendError(
            f"no ccloop backend named {name!r} is installed (entry-point "
            f"group {GROUP})")
    try:
        backend = entry.load()
    except Exception as exc:
        raise BackendError(
            f"backend {name!r} ({entry.value}) failed to load: {exc}") from exc
    missing = [attr for attr in REQUIRED if not callable(getattr(backend, attr, None))]
    if missing:
        raise BackendError(
            f"backend {name!r} ({entry.value}) does not provide: "
            + ", ".join(missing))
    try:
        backend.executable()
    except (RuntimeError, OSError) as exc:
        raise BackendError(str(exc)) from exc
    return backend


def recorded(run_dir):
    """The backend name recorded in the run directory, or None."""
    try:
        text = (Path(run_dir) / RECORD).read_text(encoding="utf-8", errors="replace")
    except OSError:
        return None
    return text.strip() or None


def run_backend(run_dir):
    """The backend a run belongs to. Runs from before the record are Claude's."""
    return recorded(run_dir) or DEFAULT


def bind(run_dir, name):
    """Record ``name`` as the run's backend, refusing to switch a run over.

    Sessions of one run hand off through each other's transcripts, which live
    in different places and are written by different programs, so a run stays
    on the backend its first session used.
    """
    run_dir = Path(run_dir)
    previous = recorded(run_dir)
    if previous is None and name != DEFAULT:
        try:
            ran = (run_dir / "sessions.log").read_text(
                encoding="utf-8", errors="replace").strip()
        except OSError:
            ran = ""
        if ran:
            previous = DEFAULT
    if previous is not None and previous != name:
        hint = "unset CCLOOP_BACKEND" if previous == DEFAULT else f"set CCLOOP_BACKEND={previous}"
        raise BackendError(
            f"run {run_dir.name} uses the {previous} backend; {hint} to resume it")
    (run_dir / RECORD).write_text(name + "\n", encoding="utf-8")


def transcript_path(run_dir, name, session_id):
    """Where session ``session_id`` of a run on backend ``name`` writes its transcript."""
    if name == DEFAULT:
        return tx.transcript_path(session_id)
    return Path(run_dir) / name / f"{session_id}.jsonl"
