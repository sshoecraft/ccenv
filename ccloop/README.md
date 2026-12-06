# ccloop

Run Claude Code in a relay loop. When a session ends — because it
finished a chunk of work, or filled its context — ccloop summarizes its
transcript and hands the work to a fresh session automatically, until the
task converges.

Built for long-running autonomous tasks (large refactors, codebase
audits, multi-file implementation work) that would otherwise overrun a
single session's context window and stall or degrade.

## How it works

```
ccloop "<task>"
   │
   ├─► creates .ccloop/runs/<run-id>/ (task.md, resume.md, sessions.log)
   │
   └─► loop:
         ├─► claude -p --session-id <new-uuid> --output-format stream-json
         │     │     (prompt = preamble + resume.md)
         │     ├─► output streams to your terminal live, raw saved to session-N.out
         │     ├─► Claude works; a PostToolUse guard hook may nudge it to wrap
         │     │     up as context fills (best-effort)
         │     └─► claude exits (chunk done, or context wall)
         │
         ├─► did Claude write DONE to resume.md? → exit 0
         ├─► otherwise summarize the transcript JSONL → new resume.md
         └─► loop
```

The handoff is driven by the **transcript** Claude Code already writes to
disk per session. ccloop extracts what was done, builds the next
session's prompt, and hands off. Claude never has to write a handoff
document; it just works, and optionally writes `DONE` when finished.

### No handoff document

Each session's prompt names the previous session's transcript by absolute
path — with its size, line count, and a suggested read offset near the
tail — and tells the session to read it. The pointer is deterministic:
this run's `sessions.log` gives the exact predecessor, and session 1 falls
back to the newest transcript in `~/.claude/projects/<cwd-slug>/`, i.e.
the session you were in when you set the run up.

Nothing is asked of the session in return. It does not write a handoff
file, a state file, or a parting summary; the transcript already is one,
Claude Code writes it for free, and it cannot go stale. 0.20.0 briefly
shipped a session-maintained handoff document under `.ccloop/` — a
continuous write tax on every session to reproduce, worse, a file that
already existed. It was removed in ccenv 0.21.0, and its filename is left
unwritten here on purpose: name it and some session goes looking for it.

## Requirements

- `claude` CLI on `PATH`
- Python 3.9+
- No third-party Python dependencies (pure standard library)

## Install

ccloop is a Python package with a single `ccloop` console entry point.

```sh
git clone <repo> /src/ccloop
cd /src/ccloop
pip3 install --user .
```

Make sure `~/.local/bin` is on your `PATH` so the `ccloop` command resolves.

If your distro blocks `pip install --user` with a PEP 668
"externally-managed-environment" error, use [pipx](https://pipx.pypa.io)
instead — it sets up an isolated venv and puts `ccloop` on your PATH for
you:

```sh
pipx install /src/ccloop
```

There is **no separate install step for the hooks**. On the first run of
a task, ccloop registers two entries in `~/.claude/settings.json`
automatically (absolute paths to this `ccloop` executable, so they resolve
regardless of Claude Code's `PATH`):

- **PostToolUse → `ccloop guard`** — friendly wrap-up nudge as context fills.
- **Stop → `ccloop keepgoing`** — blocks the model from stopping mid-task
  and re-feeds "continue until DONE." This is what prevents the common
  failure mode where a model emits a final text turn and just sits idle.

Both hooks self-gate on `CCLOOP_RUN_ID` and are no-ops in every session
that isn't a ccloop run. Pass `--no-hook` to skip registration.

`ccloop install` / `ccloop install --uninstall` are available if you want
to (un)register both hooks manually.

## Usage

```sh
cd /path/to/your/project
ccloop "refactor all auth code to use the new session API"
```

### Interactive vs. headless

ccloop picks a mode from whether it's attached to a terminal:

- **Interactive** (a TTY — you ran it in your terminal): launches the real
  Claude Code TUI. You see it, type in it, hit Escape, interrupt — exactly
  like running `claude` yourself. This draws on your **subscription** like
  any normal Claude Code session. When you exit the session, ccloop asks
  whether to relaunch a fresh one carrying the summary forward. A
  background watcher reads your **exact** context % from the ccusage
  statusline cache and, if it crosses the hard threshold, auto-relays to a
  fresh session *before* you hit the context wall.
- **Headless** (`claude -p`, parsed output, fully autonomous): for
  overnight / unattended runs. Selected only by `--headless`. `claude -p`
  also draws on your subscription's usage limits.

> **No silent fallback.** If ccloop is launched with no TTY (piped,
> redirected, cron, `nohup`, backgrounded) and you did *not* pass
> `--headless`, it **errors out** instead of picking a mode for you: the TUI
> cannot run without a terminal, and an unattended job should say which mode
> it wants.

```sh
ccloop "" "task"                                   # in a terminal → interactive
ccloop -i "" "task"                                # force interactive
ccloop --headless "" "task"                        # autonomous
ccloop --headless "" "task" >run.log 2>&1 &        # unattended overnight run
ccloop "" "task" >run.log 2>&1 &                   # no TTY, no --headless → errors out
```

`--accept-api-cost` is still accepted and has no effect.

In **headless** mode, each session's output streams live and Ctrl-C
terminates the whole session process group and stops the loop. In
**interactive** mode the TUI owns the keyboard (Ctrl-C/Escape go to
Claude); to stop the loop, answer `n` at the relaunch prompt or write
`DONE`. Either way `resume.md` is preserved so you can `--resume-run <id>`.
Answering `n` exits 3, so a script or wrapper around ccloop can tell a run you
stopped from one that finished (exit 0); Ctrl-C exits 130.

### Signaling completion (this matters more than it sounds)

When the task is done, Claude (or you) writes `DONE` to the resume file:

```sh
echo DONE > "$CCLOOP_RESUME_FILE"   # from inside a session
```

`DONE` is the only way the model can legitimately exit. The Stop hook
treats any stop without `DONE` as "model got lazy" and re-feeds "keep
going." If the model writes `DONE` falsely, it will exit early — so the
preamble is explicit about only writing it when the task is verifiably
complete.

If you need to bound this (e.g. the model genuinely can't make progress
and you don't want infinite re-feeds), set `CCLOOP_MAX_CONTINUES=N`. The
keepgoing hook gives up after N re-feeds in the same session and lets the
model exit, after which ccloop's normal relay takes over.

### Inspecting, resuming, cleaning up

```sh
ccloop --list                       # list runs in current project
ccloop --resume-run <run-id>        # continue an aborted run
ccloop --resume-run                 # continue the newest unconverged run
ccloop --prune                      # dry-run: show converged runs to delete
ccloop --prune --force              # actually delete converged runs
```

`--resume-run` with no id resumes the run whose status is `active` and whose
`resume.md`, `sessions.log` or folder changed most recently, and prints which
one it chose and how many other active runs it left alone. With no active run
it exits 2. The run keeps its cutoff, but not `--model` or `--effort`: pass
them again, as you would with an id.

`--list` shows each run's ID, session count, status (`done` / `active` /
`empty` / `missing`), and the start of the original task. `--prune`
removes only runs with `DONE` (or empty) resume files. State lives under
`.ccloop/runs/<run-id>/`.

### Current project state (the state hook)

The resume digest ccloop builds between sessions is entirely
**backward-looking**: what the last session did, which files it touched,
what it said last. Nothing in it describes what the project looks like
**now** — no defect ledger, no board, no version. So a fresh session's
whole answer to "what should I work on" is *continue whatever the last
session was doing*.

Hand-maintained state documents don't fix this: a document the outgoing
session has to remember to update eventually stops being updated, and a
stale one is worse than none.

So ccloop generates the forward-looking half too. Drop an executable at
`.ccloop/state.sh` in your project and ccloop runs it at the start of
**every** session — including the first one of a run — and appends its
stdout to the prompt as a `## Current project state` section, marked as
superseding the backward-looking digest above it. No script means no
section and a byte-identical prompt.

The script is yours to write; ccloop only supplies the plumbing. A
version that reads a defect ledger:

```sh
#!/bin/bash
python3 - <<'PY'
import json
d = json.load(open('tests/criteria/OPEN_DEFECTS.json'))
rank = {'critical': 0, 'high': 1, 'major': 2, 'minor': 3}
o = [x for x in d['defects'] if x['status'] == 'OPEN']
o.sort(key=lambda x: rank.get(str(x.get('severity', '')).split()[0], 9))
print(f"OPEN DEFECTS: {len(o)} — work in this order unless you state why not\n")
for i, x in enumerate(o, 1):
    print(f"{i}. [{str(x.get('severity','?')).split()[0]}] {x['id']}")
    print(f"   next: {str(x.get('next') or '—')[:200]}\n")
PY
./showstat.sh 2>/dev/null | tail -3
```

The hook runs with **cwd set to the project root** and gets
`CCLOOP_RUN_ID`, `CCLOOP_RUN_DIR`, `CCLOOP_SESSION_NUM` and
`CCLOOP_PROJECT_ROOT` in its environment.

A broken hook can never stop a run. Not-executable, nonzero exit, timeout
and empty-output all render **into the block** (so they're visible in the
session transcript) and log one warning line to ccloop's stderr; a
nonzero exit still keeps whatever stdout it produced, flagged as possibly
incomplete. Output over `CCLOOP_STATE_HOOK_MAX_BYTES` is truncated with a
visible marker rather than silently cut.

To preview exactly what a session will see:

```sh
python3 tests/render_prompt_preview.py --hook /path/to/state.sh
```

### Safety guards

ccloop will abort with a clear message rather than spin forever if:

- a session fails with **`Prompt is too long`** — the resume prompt has
  outgrown the model's context window; trim it or narrow the task, then
  `--resume-run`.
- **`CCLOOP_STUCK_LIMIT`** consecutive sessions **run but make no progress**
  (a transcript with no assistant turns).

By default there is **no** iteration cap and **no** session timeout — a
run continues until it converges, you interrupt it, or a guard trips. Set
`CCLOOP_MAX_ITERATIONS` / `CCLOOP_SESSION_TIMEOUT` if you want them.

### When the model endpoint isn't ready

If a session can't even **start** — `claude` (or your `CCLOOP_CLAUDE_BIN`
gateway) can't reach its model, e.g. `Connection refused` while a local model
server is still booting — the child exits immediately without writing a
transcript. That's transient infrastructure, not the agent giving up, so ccloop
does **not** count it against `CCLOOP_STUCK_LIMIT` and (interactive) does **not**
stop to ask. It retries the same session with **increasing backoff** —
`CCLOOP_LAUNCH_BACKOFF` seconds (default 5), doubling each try, capped at
`CCLOOP_LAUNCH_BACKOFF_MAX` (default 120) — **forever by default**, so a run left
overnight rides out a server restart and picks up the moment the endpoint
returns. Ctrl-C stops it if you want out; set `CCLOOP_LAUNCH_RETRY_LIMIT=N` to
abort after N failed launches instead.

### Delegation (the `delegate` hook)

ccloop registers a `PreToolUse` hook that keeps a session from burning its
own model's requests on mechanical shell work.

It counts consecutive `Bash` calls with no `Read`/`Edit`/`Write`/`Agent`
between them. At **3** it injects a non-blocking nudge naming the subagents
available in this project (from `<project>/.claude/agents/` and
`~/.claude/agents/`, falling back to `general-purpose` on sonnet). **Inside
a ccloop run only**, at **8** it refuses the call and tells the session to
hand the rest of the chain to a subagent. A subagent's own tool calls are
never braked.

Advice runs in every session; only the refusal is gated on a run. Nothing
per-project needs to be created — no rules file, no config.

| variable | default | effect |
|---|---|---|
| `CCLOOP_DELEGATE` | on | `off`/`0`/`false` disables the hook entirely |
| `CCLOOP_DELEGATE_ADVISE` | `3` | Bash-streak length that triggers the nudge |
| `CCLOOP_DELEGATE_DENY` | `8` | Bash-streak length that is refused (in-run only) |

Denials and nudges are appended to the run's `hook-events.log` as
`delegate-deny` / `delegate-advise`.

### Waiting on background work

When a session has live background work and nothing else to do, ccloop's Stop
hook **absorbs the wait itself** — it sleeps, re-checking liveness, instead of
re-feeding the model immediately. An instant re-feed costs a full request per
cycle for a one-word turn ("Waiting.", "Holding."); on a ten-minute build that
was ~20 requests and no work.

| variable | default | effect |
|---|---|---|
| `CCLOOP_WAIT_SLEEP` | `50` | **headless only** — seconds the hook sleeps per cycle; `0` restores the immediate re-feed |

In an **interactive** run the hook does not block at all while live background
work exists: the session is allowed to stop, the TUI idles at the prompt, and
the harness's completion notification wakes it. That costs zero requests, and is
the normal path for `ccloop --interactive`.

The budget must stay under the Stop hook's timeout — a hook killed mid-sleep
emits nothing, so the stop is not blocked and the session ends, costing a full
rebuild. `ccloop install` registers Stop with `timeout: 600`, so raising this to
~540 is safe on a current install and makes a ten-minute wait cost ~2 requests.

Only *locally live* work counts: a `run_in_background` Bash or `Agent` whose
`tasks/<id>.output` is held open by a running process. Work fired on another
host (ssh, nohup on a remote node) is invisible to the gate.

### API-error wedge recovery

When a turn aborts on a model-safeguard or transport error, the session idles
with no Stop event. ccloop detects it and now recovers cheapest-first: it
resumes the same session in place (context intact, one request) before falling
back to relaying into a fresh one (full startup rebuild).

| variable | default | effect |
|---|---|---|
| `CCLOOP_WEDGE_RETRIES` | `2` | in-place `--resume` attempts before a fresh relay; `0` = old behaviour |
| `CCLOOP_WEDGE_STORM_LIMIT` | `5` | consecutive wedges before the run aborts; `0` = no limit |
| `CCLOOP_WEDGE_BACKOFF` | `30` | seconds before retrying, doubling per consecutive wedge |
| `CCLOOP_WEDGE_BACKOFF_MAX` | `600` | cap on that backoff |

The storm brake matters: a wedged session still produces assistant turns, so
the no-progress guard never catches a wedge loop.

### Configuration

| Env var | Default | What it does |
|---|---|---|
| `CCLOOP_MAX_ITERATIONS` | 0 (unlimited) | Hard cap on sessions per run; 0 disables |
| `CCLOOP_SESSION_TIMEOUT` | 0 (none) | SIGTERM a session after N seconds; 0 disables |
| `CCLOOP_STUCK_LIMIT` | 3 | Consecutive no-progress sessions before abort |
| `CCLOOP_LAUNCH_RETRY_LIMIT` | 0 (unlimited) | Max retries when a session never starts (nonzero exit, no transcript); 0 = retry until the endpoint returns |
| `CCLOOP_LAUNCH_BACKOFF` | 5 | First launch-retry wait (sec); doubles each attempt |
| `CCLOOP_LAUNCH_BACKOFF_MAX` | 120 | Ceiling on the launch-retry wait (sec) |
| `CCLOOP_THRESHOLD_SOFT` | 70 | Guard hook injection threshold % |
| `CCLOOP_THRESHOLD_HARD` | 85 | Interactive auto-relay threshold %; 0 disables the watcher |
| `CCLOOP_WATCH_INTERVAL` | 3 | Interactive context-poll interval (sec) |
| `CCLOOP_API_ERROR_GRACE` | 60 | Interactive: relay to a fresh session when a non-wall API-error turn (e.g. a timeout/overload) has sat idle at the transcript tail this many seconds; 0 disables |
| `CCLOOP_MAX_CONTINUES` | 0 (unlimited) | Cap on `keepgoing` re-feeds per session; 0 disables the cap |
| `CCLOOP_STOP_HOOK_BLOCK_CAP` | -1 (unlimited) | Overrides Claude Code's `CLAUDE_CODE_STOP_HOOK_BLOCK_CAP` (default 9) so the keepgoing hook can re-feed indefinitely; -1 means never cap |
| `CCLOOP_PERMISSION_MODE` | `bypassPermissions` | Passed to `claude --permission-mode` |
| `CCLOOP_MODEL` | (unset) | Passed to `claude --model`; the `--model=NAME` flag overrides it |
| `CCLOOP_EFFORT` | (unset) | Passed to `claude --effort` |
| `CCLOOP_SETTINGS` | (unset) | Passed to `claude --settings` |
| `CCLOOP_MAX_BUDGET_USD` | (unset) | Passed to `claude --max-budget-usd` |
| `CCLOOP_CLAUDE_BIN` | `claude` | Path or name of the claude binary to invoke |
| `CCLOOP_CLAUDE_EXTRA_ARGS` | (unset) | Extra args appended to every claude invocation (whitespace-split) |
| `CCLOOP_BACKEND` | `claude` | Session backend; see *Other session backends* below |
| `CCLOOP_STATE_HOOK` | `<project>/.ccloop/state.sh` | Executable whose stdout becomes the `## Current project state` prompt section; absent = no section |
| `CCLOOP_STATE_HOOK_TIMEOUT` | 30 | SIGKILL the state hook after N seconds; 0 disables the timeout |
| `CCLOOP_STATE_HOOK_MAX_BYTES` | 8000 | Truncate state-hook stdout past this many bytes (with a visible marker); 0 disables |

`CCLOOP_HANDOFF_FILE` and `CCLOOP_HANDOFF_MAX_BYTES` were removed in
ccenv 0.21.0 along with the session-maintained handoff document they configured
— see *No handoff document* above. Any such file left over from ccenv 0.20.x in
a project's `.ccloop/` is inert; delete it or keep it as notes, ccloop
neither reads it nor names it.

ccloop always sets `DISABLE_AUTO_COMPACT=1` on the spawned session —
compaction mid-loop scrambles state in ways that defeat the resume
mechanism. Don't override this.

### Other session backends

Claude Code runs each session by default. A separately installed package can
provide another program by registering it in the `ccloop.backends`
entry-point group; `CCLOOP_BACKEND=<name>` then selects it for new runs:

```toml
[project.entry-points."ccloop.backends"]
mybackend = "mypackage.backend"
```

The registered module or object provides `executable()`, `command(prompt_file,
model, effort)` and `preamble(iteration, criteria, marker)`; the docstring of
`ccloop/backends.py` is the contract. Its sessions must write a transcript in
Claude Code's JSONL shape to `$CCLOOP_TRANSCRIPT_PATH` and signal completion
the same way a Claude session does.

Such a backend runs headless only and never under ccdirector: ccloop's
guard, keepgoing and delegate hooks are Claude Code hooks, so its sessions
relay when their process exits. A run keeps the backend its first session
used, and resuming it under another is refused with the setting that would
resume it. Its transcripts are kept in `.ccloop/runs/<run-id>/<backend>/`.

### Writing effective tasks

- **Be specific about completion criteria.** "Refactor the auth code" is
  ambiguous; "Change every call to `OldAuth.login` to use
  `NewAuth.session()`, then ensure tests pass" gives Claude a clear DONE
  condition it can verify and signal.
- **Decompose serial work into checkpoints.** "Process 15 files, one per
  turn" lets the handoff happen cleanly between files.
- **Trust the transcript.** You don't need to tell Claude to "leave a note
  for the next session" — ccloop extracts that from the transcript
  automatically.

### Multiple concurrent runs in one project

Run IDs and session IDs are independent UUIDs, so multiple `ccloop`
instances in the same project don't collide. State stays under each run's
own `.ccloop/runs/<run-id>/` directory.

## When NOT to use ccloop

- Tasks with no convergence criterion (use a ralph-style loop instead)
- Work requiring human-in-the-loop decisions mid-task

## Testing

```sh
python3 -m pytest    # full suite (no real claude needed)
```

The suite drives the full relay loop against a fake stream-json `claude`
binary, so it runs offline and deterministically.

## See also

- `DESIGN.md` — architecture, hook contract, empirical findings
- `src/ccloop/runner.py` — the relay loop
- `src/ccloop/summarize.py` — transcript → resume.md transform
- `src/ccloop/guard.py` — the PostToolUse guard hook
- `src/ccloop/install.py` — settings.json hook registration
