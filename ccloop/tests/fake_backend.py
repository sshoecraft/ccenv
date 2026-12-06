"""A session backend for the backend tests, registered as ``fake``.

Its sessions run ``fake_claude.py``, which already writes a Claude-shaped
transcript to ``$CCLOOP_TRANSCRIPT_PATH`` and honors the ``FAKE_*`` controls,
so the relay sees exactly what a real external backend must produce.
``FAKE_BACKEND_MISSING=1`` makes ``executable()`` report the program absent.
"""

import os
import sys
from pathlib import Path

FAKE_CLAUDE = Path(__file__).resolve().parent / "fake_claude.py"


def executable():
    if os.environ.get("FAKE_BACKEND_MISSING"):
        raise RuntimeError("fake executable not found: fake-agent")
    return sys.executable


def command(prompt_file, model, effort):
    argv = [executable(), str(FAKE_CLAUDE), "--prompt", prompt_file]
    if model:
        argv += ["--model", model]
    if effort:
        argv += ["--effort", effort]
    return argv


def preamble(iteration, criteria, marker):
    return f"FAKE-PREAMBLE session={iteration} criteria={criteria!r} marker={marker}\n\n"
