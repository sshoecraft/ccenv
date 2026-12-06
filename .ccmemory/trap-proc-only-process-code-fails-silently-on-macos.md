---
name: trap-proc-only-process-code-fails-silently-on-macos
description: Process code that reads only /proc returns "gone"/empty on macOS with no error: ccdirector's stop, stall-kill and resource locks all broke silently.
metadata:
  type: project
tags: [macos, processes, ccdirector, ccloop, trap]
---

The ccenv dev machine is macOS (Darwin), and macOS has no `/proc`. Code that wraps `/proc/<pid>/stat` in `try/except OSError: return None` does not crash there. It answers "no such process" for every pid, and listing `/proc` returns nothing.

What it broke in ccdirector, before procs.py gained a `ps` fallback (ccdirector 0.17.3):
- `Pool.stop()` and hung-worker kills signalled an empty tree, then blocked in `proc.wait()` until the worker exited by itself.
- `work` resource locks: `procs.alive(holder)` was always False, so every holder counted as dead and another worker could take a held resource.
- 12 tests failed and the suite took 7 minutes instead of 25 s. Nobody noticed, because ccdirector's tests had last been run on Linux.

**How to apply:**
- Treat any `/proc` read in this repo as Linux-only. Give it a non-`/proc` path: `ps -o pid=,ppid=,stat=,lstart=` with `LC_ALL=C` (lstart parses with `%a %b %d %H:%M:%S %Y` after collapsing whitespace). On macOS, `lsof` tells whether a process holds a file open.
- ccloop's `runner._descendants` / `_proc_identity` are still `/proc`-only. On macOS the interactive relay cannot kill the claude process behind a shell wrapper, and the matching tests are skipped rather than failing.
- When a suite is slow on macOS, suspect a wait on a process the code thinks it signalled.
