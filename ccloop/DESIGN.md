# ccloop design

## Problem

Claude Code sessions have a finite context window — 200k tokens for
standard models, 1M for `claude-opus-4-7[1m]`. Long autonomous tasks
routinely exceed this. When they do, auto-compaction degrades the working
state or the session stalls outright.

The `/context-handoff` skill addresses this manually: a human notices
context is low, runs the skill, copies the handoff prompt into a new
session. That is incompatible with overnight or unattended runs.

ccloop automates the entire end-of-session → handoff → resume cycle.

## Approach

A Python CLI runs `claude -p` in a loop. Between sessions, work state is
reconstructed from the **per-session transcript JSONL** that Claude Code
already writes automatically. The wrapper produces the next session's
prompt by summarizing the just-ended session's transcript.

The wrapper handles handoff intelligence. Claude focuses purely on work —
it does not write its own resume file, does not maintain a ledger, does
not need to know it is being relayed. It optionally writes `DONE` when the
task is complete.

Auto-compaction is disabled (`DISABLE_AUTO_COMPACT=1`) so context
exhaustion produces a clean failure instead of silently scrambling session
state mid-loop. A failed session is recoverable from its transcript; a
compacted session is not.

### Why Python (0.2 rewrite)

The original implementation was bash + jq. It was rewritten as a
pip-installable Python package to get:

- **Native stream-json parsing** for live output (the bash `claude -p`
  buffered everything and showed nothing until the session ended).
- **Reliable Ctrl-C** via process groups (`start_new_session=True` +
  `os.killpg`) instead of fragile bash signal forwarding that left
  orphaned `claude` processes.
- **A single entry point** (`ccloop`) with the hook as a subcommand
  (`ccloop guard`), so settings.json registers an absolute path to the
  console script — no dangling source-relative paths, no symlink
  resolution problems.
- **No external dependencies** (jq gone; pure standard library).

The pre-0.2 shell version is archived at `legacy-bash.tar.gz`.

## Identifiers and paths

Each `ccloop` invocation generates a **run-id** (UUID). Each `claude`
session within that run gets a **session-id** (UUID, passed via
`--session-id`). This is what makes multiple concurrent ccloops in the
same project safe.

```
.ccloop/
  ├─ state.sh           ← optional project state hook (see state.py)
  └─ runs/<run-id>/
```

```
.ccloop/runs/<run-id>/
  ├─ task.md            ← original task (written once, never modified)
  ├─ resume.md          ← current handoff (rewritten between sessions)
  ├─ sessions.log       ← append-only list of session-ids for this run
  ├─ session-N.prompt   ← exact prompt fed to session N (debugging)
  ├─ session-N.out      ← raw stream-json output of session N
  ├─ hook-events.log    ← guard-hook firings (if any)
  ├─ backend            ← the session backend the run belongs to (see below)
  ├─ <backend>/         ← transcripts of a non-Claude backend's sessions
  └─ transcripts/       ← symlinks to each session's transcript JSONL
```

Transcript path is deterministic:
```
~/.claude/projects/<cwd with non-alphanumerics → '-'>/<session-id>.jsonl
```

The guard hook reads everything it needs from environment variables
exported by the wrapper.

| Env var | Purpose |
|---|---|
| `CCLOOP_RUN_ID` | Sentinel — hook no-ops if unset. Identifies the run. |
| `CCLOOP_SESSION_ID` | UUID passed to `--session-id` for this session |
| `CCLOOP_RESUME_FILE` | Absolute path to this run's `resume.md` |
| `CCLOOP_TRANSCRIPT_PATH` | Absolute path to this session's transcript |
| `CCLOOP_THRESHOLD_SOFT` | PostToolUse guard trigger % (default 70) |
| `CCLOOP_THRESHOLD_HARD` | Reserved safety-net % (default 85) |
| `DISABLE_AUTO_COMPACT` | Always `1` for spawned sessions |

## Components

All modules live under `src/ccloop/`.

### `cli.py` — entry point and dispatch

Parses args and dispatches. The `guard` no-op path (the common case when
the hook fires outside a ccloop run) returns **before importing any heavy
modules**, keeping per-tool-call overhead to bare interpreter startup.

Surface: bare task (run), `--resume-run [<id>]`, `--list`, `--prune
[--force]`, `install [--uninstall]`, `guard`, `--no-hook`, `--help`,
`--version`.

`--resume-run` with no id resumes the project's newest unconverged run, by
the latest change to its `resume.md`, `sessions.log` or folder, and says
which one it chose. With none it errors. Unconverged does not mean wanted: a
run nobody finished stays unconverged forever, and ccdirector leaves one
behind for every worker it relaunches and every steering run it replaces. A
project it has worked in can hold dozens, so refusing to choose among several
would make the no-id form useless exactly where it is most needed. The newest
is the one last worked on.

### `runner.py` — the relay loop

1. Create or resume `.ccloop/runs/<run-id>/`.
2. Self-register the guard hook (unless `--no-hook`).
3. Loop:
   - Converged? (`resume.md` missing / empty / starts with `DONE`) → exit.
   - Generate session-id; build prompt = preamble + `resume.md`.
   - Spawn `claude -p --session-id ... --output-format stream-json
     --verbose` in its own process group; stream output live; tee raw to
     `session-N.out`.
   - Symlink the transcript into `transcripts/`.
   - Did Claude write `DONE`? → exit.
   - Run death-loop guards (below).
   - Summarize transcript → `resume.md` (atomic).
4. Ctrl-C kills the whole session process group and preserves `resume.md`.

The prompt is passed as the final argv element. `resume.md` is bounded by
summarization, so ARG_MAX is not a concern; and an oversized resume
surfaces as the `Prompt is too long` guard rather than an argv error.

#### Modes: headless vs interactive

The mode is resolved in `cli._resolve_interactive()`. Headless `claude -p`
is selected only by `--headless`; both modes draw on the subscription's usage
limits. Resolution order:

1. `--interactive`/`-i` + `--headless` together → usage error.
2. `--headless` → headless. `--accept-api-cost` is still accepted and ignored,
   so older invocations keep working.
3. `--interactive`/`-i` → interactive.
4. Auto: a real TTY (`sys.stdin.isatty()` **and** `sys.stdout.isatty()`) →
   interactive. **No TTY → usage error**, never a silent headless fallback —
   the TUI cannot run without a terminal, and an unattended job should say
   which mode it wants. Only `cmd_run`/`cmd_resume` resolve the mode;
   `--list`/`--prune`/`install`/`--help` work with no TTY.

- **Headless** (`--headless`): `claude -p --output-format
  stream-json --verbose`, stdout piped and parsed for live output, session in
  its own process group, SIGINT → killpg. Fully autonomous; the loop relays
  on each exit.
- **Interactive** (TTY): the real `claude` TUI with **inherited** std fds
  (no `-p`, no piping — piping would break the TUI). ccloop waits on the
  child and:
  - runs a **background watcher thread** that polls the ccusage cache for
    *this session's* exact `used_percentage` (via `usage.exact_pct`,
    session-gated) every `CCLOOP_WATCH_INTERVAL` seconds; at
    `CCLOOP_THRESHOLD_HARD` it terminates the session so the loop relays a
    fresh one *before* the context wall (`0` disables the watcher);
  - ignores SIGINT in the wrapper (the TUI owns Ctrl-C/Escape in raw
    mode) and restores terminal `termios` settings after the child exits,
    in case it was killed mid-raw-mode;
  - on relay, terminates the child's whole **process tree**, not just the
    PID it tracks. `CCLOOP_CLAUDE_BIN` is routinely a shell wrapper that
    exports env (base URL, model, budget) and then runs `claude "$@"`; a
    SIGTERM to that wrapper kills only the shell, because a
    non-interactive bash does not forward signals to the foreground job it
    is waiting on. The real `claude` would be reparented to init/systemd
    and keep running — one leaked session per relay, all sharing the run's
    state. The interactive path can't use the headless path's
    `start_new_session=True` + `killpg` (setsid would cost the TUI its
    controlling terminal, and killpg on ccloop's own group would kill
    ccloop), so it snapshots descendants from `/proc` *before* signalling
    and escalates SIGTERM → SIGKILL over them. Each PID is pinned to its
    start time so a recycled PID can never be signalled;
  - on a plain user exit (not a watcher relay), asks before relaunching so
    quitting the TUI doesn't trap you in an endless loop. To stop: answer
    `n`, or have Claude write `DONE`.

Detection works in *both* modes (the guard hook and, interactively, the
watcher both read the exact % from the ccusage cache). The real
difference is the exit trigger: headless `-p` exits on a tool-less turn
(auto-relay); the interactive TUI waits for you (you exit, or the watcher
relays at the hard threshold).

### `backends.py` — session backends

The relay — run directories, handoff prompts, summaries, launch retries,
death-loop guards, convergence — does not depend on which program runs a
session, only on what that program leaves behind: a transcript in Claude
Code's JSONL record shape and the completion marker. So the session program
is pluggable. Claude Code is built in and is the default. Any other backend is
a separately installed package registered under the `ccloop.backends`
entry-point group, and `CCLOOP_BACKEND=<name>` selects it:

```toml
[project.entry-points."ccloop.backends"]
mybackend = "mypackage.backend"
```

The registered object provides `executable()`, `command(prompt_file, model,
effort)` and `preamble(iteration, criteria, marker)`; the module docstring
is the contract. ccloop owns everything else: the session environment
(`CCLOOP_TRANSCRIPT_PATH` names where the session must write its
transcript), the transcript location `<run-dir>/<backend>/<session-id>.jsonl`,
the prior-session pointer, and the summary.

Why an entry point and not a patch or a fork: a package that changes
`runner.py` from outside breaks whenever the lines it anchors on change, and
a second installed copy of ccloop drifts from the first. An entry point lets
the one installed ccloop load a backend installed beside it, with a contract
the tests here hold ccloop to.

Decisions:

- **Headless only, never under ccdirector.** The guard, keepgoing and
  delegate hooks are Claude Code hooks. Without them there is no in-session
  cutoff, no Stop-hook re-feed and no way for ccdirector to reach a worker, so
  an external backend's session relays only when its process exits. ccloop
  refuses `--interactive` and `CCDIRECTOR_ROLE` for it rather than running a
  session that silently lacks them.
- **A run keeps its backend.** The first session writes `<run-dir>/backend`;
  resuming under a different `CCLOOP_BACKEND` is refused with the setting
  that would resume it. A run without the file is a Claude run if it has
  sessions — every run made before the file existed — and binds to whichever
  backend runs its first session otherwise. The handoff reads the previous
  session's transcript, and two backends keep theirs in different places, in
  different words.
- **No project fallback for the first session.** A Claude run's first session
  is pointed at the newest Claude Code transcript in the project. Those are
  not another backend's sessions, so its first session gets no pointer.
- **Refused before the run exists.** An unknown name, a package that fails to
  import or lacks a callable, or an `executable()` that raises stops
  `ccloop <task>` before it creates a run directory.
- **Claude-only environment stays Claude's.** `DISABLE_AUTO_COMPACT`,
  `CLAUDE_CODE_STOP_HOOK_BLOCK_CAP` and `CCLOOP_INTERACTIVE` configure Claude
  Code and its hooks; another backend's session gets the four `CCLOOP_*`
  identifiers only.

Open: interactive relay and in-session cutoff for an external backend, which
need that backend to offer something the hooks do for Claude.

### `summarize.py` — transcript → resume.md

Pure data transform, no LLM call. Extracts from the transcript JSONL:
original task (carried verbatim), approximate context tokens at the last
turn, tool-use counts, and files written/edited (capped at 60). Emits
markdown used as the next session's prompt body.

This document is an **index, not the handoff**. The handoff is the
previous session's transcript; the prompt points the next session straight
at it (see *the prior-session pointer* below). Everything here is cheap
orientation — enough to know where the work was, and enough to survive a
session whose transcript never gets read.

The last assistant text turn is included unconditionally. It hits its
4,000-char cap on essentially every session, so it is not a summary — it
is whatever fell in the last 4k chars of output — but it is the cheapest
possible "what was I just saying", and it is the only thing that works
when a session crashes with no readable tail.

The last-20-bash-commands section was removed in 0.20.0: a third of the
document's tokens for 20 commands clipped to 160 chars, which nothing
downstream consumed. The transcript path is in the document for detail.

This is the **backward-looking** half of a handoff — every field except
the original task is derived from what the previous session did. The
forward-looking half (what the project looks like *now*) is `state.py`.

### The prior-session pointer — `runner.prior_session_block`

Ahead of the resume body, every prompt names the previous session's
transcript by absolute path, with its size, its line count, and a
suggested `offset` near the tail.

Located deterministically, in two tiers:

1. **This run.** `sessions.log` holds the run's session-ids in order, so
   the last one whose transcript is still on disk *is* the session that
   just ended. Walked backwards, so a deleted or never-written transcript
   falls through to the one before it rather than killing the block.
2. **The project.** Session 1 has no predecessor in the run, so it falls
   back to the newest non-empty transcript in
   `~/.claude/projects/<cwd-slug>/`, excluding this run's own ids — that
   is the session the user was in when they set the run up. Labelled as
   background, not as instructions.

If neither tier finds a file, the block is omitted entirely. A session
told to read a path that does not exist burns a tool call and learns to
distrust the rest of the preamble.

**Why a pointer and not a document.** 0.20.0 shipped a session-maintained
handoff document under `.ccloop/` that each session was instructed to keep
current *as it worked* — rewrite the whole file whenever your
understanding changes. Removed in ccenv 0.21.0, and its filename is deliberately
not repeated anywhere in this tree: name it and some session goes looking
for it. It charged every session a
continuous write tax to reproduce, from memory and worse, what Claude
Code was already writing to disk for free. The transcript has no staleness
problem (it cannot lag the session that wrote it), no maintenance
problem, and no token cost to produce. The freshness machinery that
0.20.0 needed — mtime vs. session start, STALE markers, a scraped
fallback for when the file went unmaintained — was all overhead for a
document that never had to exist. The wrapper's job is to name the file;
the session's job is to read it.

### `state.py` — project state hook

Runs `<project>/.ccloop/state.sh` (override: `CCLOOP_STATE_HOOK`) and
wraps its stdout as a `## Current project state` section appended to the
prompt after the resume body.

Why it exists: nothing in `resume.md` describes current project state, so
a fresh session's only steer is "continue what the last session was
doing". Projects were expected to close that with a hand-maintained state
document, but a document the outgoing model must remember to update
eventually stops being updated — and a stale one is worse than none. The
fix is to generate the forward half the same way the backward half is
already generated. ccloop supplies the plumbing; the project supplies the
script (typically reading a defect ledger or board).

Executed with cwd = project root and `CCLOOP_RUN_ID` / `CCLOOP_RUN_DIR` /
`CCLOOP_SESSION_NUM` / `CCLOOP_PROJECT_ROOT` in the environment; timeout
`CCLOOP_STATE_HOOK_TIMEOUT` (30s), output capped at
`CCLOOP_STATE_HOOK_MAX_BYTES` (8000) with a **visible** truncation marker.

`state_block()` never raises — it sits on the path that builds every
session's prompt, so a project's broken shell script must not be able to
stop a run. Not-executable / nonzero exit / timeout / empty output each
render *into* the block (diagnosable from the session transcript alone)
and log one warning to ccloop's stderr; a nonzero exit still keeps the
stdout it produced, flagged as possibly incomplete.

### `transcript.py` — transcript helpers

Reproduces Claude Code's project-slug path, and parses the JSONL for
token usage, edited files, bash commands, tool counts, assistant text,
and assistant-turn count. Tolerant of malformed/truncated lines.

### `stream.py` — stream-json → readable output

Stateful translator fed one stdout line at a time. Pairs tool calls with
results, surfaces assistant text, prints a final cost/turns/duration
line, and sets `saw_prompt_too_long` when the context wall is hit (headless
`-p`).

### Context-wall relay — the actual "context full → restart" guarantee

ccloop's reason for existing is that a full context relays to a fresh
session rather than wedging. That guarantee is **event-driven**, not a
predicted token threshold: with auto-compact disabled (ccloop always sets
`DISABLE_AUTO_COMPACT=1`), Claude Code injects a synthetic assistant turn
into the transcript flagged `isApiErrorMessage` whose text is exactly
`Prompt is too long`, then idles on "Context limit reached · /compact or
/clear". `transcript.hit_context_wall` detects that event (tail-scan, cheap
to poll), and:

- **Interactive**: the watcher in `run_session_interactive` polls the
  transcript and relays the moment the event appears (it also still relays
  on the hook's halt sentinel). The wrapper can't read the TUI screen, but
  it can read the transcript — so the wall is no longer invisible.
- **Headless `-p`**: `saw_prompt_too_long` *after* ≥1 real assistant turn
  relays (summarize + fresh session); with zero real turns it means the fed
  handoff prompt was too big to even start, so it aborts with guidance.

### API-error wedge relay (the third interactive signal)

**Recovery is two-tier as of 0.15.0.** A wedge used to go straight to a fresh
session. That costs a full startup-context rebuild — measured at ~65k tokens on
a mature project — and discards the working context the session had already
paid for. So the watcher now reports *why* it ended (`relay_reason["kind"]` is
`wedge` / `wall` / `halt`; the `(exit_code, relayed)` return contract is
unchanged) and the loop picks the cheapest recovery that fits:

1. **Resume in place** — `claude --resume <session-id>` with `continue` as the
   prompt, up to `CCLOOP_WEDGE_RETRIES` (default 2) times per session number.
   Same session, context intact, one request. `--resume` replaces
   `--session-id`, and the handoff prompt is omitted because it is already in
   the resumed context.
2. **Fresh relay** — the previous behaviour, once the retry budget is spent.

The retry budget is bounded because the failure may be content-driven rather
than sampling noise. If the classifier is reacting to what is already in the
context, a resume replays the identical state and re-trips deterministically;
the fresh relay works precisely *because* `resume.md` is a summary that drops
the offending raw output. Neither tier is reliably right, so the cheap one is
tried first and the expensive one is the fallback.

**Storm brake.** `wedge_storm` counts consecutive wedges across both tiers and
resets on any session that ends for another reason. Each consecutive wedge
backs off exponentially (`CCLOOP_WEDGE_BACKOFF`, default 30s, capped at
`CCLOOP_WEDGE_BACKOFF_MAX`) and the run aborts at `CCLOOP_WEDGE_STORM_LIMIT`
(default 5). This is NOT covered by the existing no-progress guard: a wedged
session produces assistant turns before it wedges, so `stuck` never increments.
Without the brake, a wedge that reproduces immediately on a fresh session is an
unbounded loop that rebuilds startup context every cycle and can drain a
request pool in minutes.

The context wall is one way Claude Code commits an `isApiErrorMessage` turn
and then idles. A transient **transport/API error** (e.g. `API Error: The
operation timed out.`, an overload, a 5xx — common when `claude` points at a
flaky or local model endpoint) is another: the turn aborts, Claude Code
commits a *non-wall* `isApiErrorMessage` turn, and the TUI sits at the prompt.
This relays neither (the wall detector matches only `Prompt is too long`) nor
fires the Stop hook (the turn *aborted*, it did not *end*), so the session
wedges until a human nudges it.

`transcript.last_api_error` detects this: it returns the error text only when
a non-wall `isApiErrorMessage` turn is the **last real turn** (no newer
assistant/user/tool event — so an error Claude Code already retried past is
ignored). The interactive watcher tracks how long the *same* error has sat at
the tail and relays once it persists `CCLOOP_API_ERROR_GRACE` seconds
(default 60; 0 disables), letting Claude Code's own retry go first. Recovery
reuses the proven relay path — `_build_prompt` reads `resume.md` with no model
call — so a fresh session restarts from last-good state + broker/journal
reconcile even while the model endpoint is still degraded (it then cycles,
recovering, rather than dead-wedging).

This works regardless of the token `cutoff` — a cutoff at/above the window,
or disabled, can no longer ride into the wall. The `cutoff` is now purely an
*early* relay knob.

### Launch-failure backoff (endpoint not ready)

The wall and API-error relays both watch the transcript — they assume a session
that *started*. When `claude` (or a `CCLOOP_CLAUDE_BIN` gateway) cannot reach its
model **at launch** — `failed to fetch model list … Connection refused`, a model
server still booting, an auth blip — the child dies in ~0s **before writing any
transcript**. There is nothing to watch and nothing to summarize.

ccloop treats that as its own class, distinct from no-progress: a launch failure
is `exit≠0` **and** no transcript **and** no watcher relay. Rather than count it
toward `CCLOOP_STUCK_LIMIT`, or (interactive) drop to a blocking `Relaunch?
[Y/n]` prompt — neither of which is autonomous — the runner retries the **same**
session number with exponential backoff: `CCLOOP_LAUNCH_BACKOFF` seconds
(default 5), doubling each attempt, capped at `CCLOOP_LAUNCH_BACKOFF_MAX`
(default 120), **forever by default** (`CCLOOP_LAUNCH_RETRY_LIMIT` = 0; set it to
bound the retries). A watching human can Ctrl-C during any wait; the run
self-heals the instant the endpoint returns. Absorbed retries never advance the
session count — only a session that actually ran is appended to `sessions.log`,
so resume numbering stays honest. This subsumes the old "session 1 died fast →
abort" guard: a cold endpoint at the very start of a run is now waited out, not
fatal.

### `usage.py` — ccusage cache reader (early cutoff only)

Reads the ccusage statusline's **per-session** cache,
`$XDG_STATE_HOME/ccusage/<session-id>.json` (default
`~/.local/state/ccusage/`), and exposes `exact_pct(session_id)` /
`exact_tokens(session_id)` / `window_size(session_id)`. A legacy
`/tmp/ccusage-<uid>.json` is read as a transition fallback (trusted only
when its `session_id` matches). This feeds the *early* `cutoff` relay; the
hard wall guarantee above does not depend on it. The per-session file
replaces the old single per-UID file, which any concurrent same-UID session
clobbered — making readers see a foreign `session_id` and skip the gate.

### `keepgoing.py` — Stop hook (`ccloop keepgoing`)

Fires the instant the model ends a turn. Treats `$CCLOOP_RESUME_FILE`
as the source of truth: if it starts with `DONE` (or is missing/empty)
the stop is allowed; otherwise returns
``{"decision": "block", "reason": "...continue..."}`` which Claude Code
interprets as **block the stop and re-feed the reason** to the model.

This addresses the most common failure mode in long autonomous runs:
the model emits a final text turn and sits idle waiting for input. The
Stop hook intercepts that exact moment and forces the model to keep
working, regardless of what reason it stopped for.

Self-gates twice:

- ``CCLOOP_RUN_ID`` unset → no-op (registered globally; must be a no-op
  outside a ccloop run).
- Session id on stdin must match ``CCLOOP_SESSION_ID`` if both present →
  never blocks a foreign session's stop in a concurrent ccloop scenario.

Safety cap: ``CCLOOP_MAX_CONTINUES`` (default 0 = unlimited) bounds the
re-feed count per session via a counter file
(``<run-dir>/keepgoing-<sess>.count``). When exceeded the hook lets the
model exit and ccloop's normal relay takes over.

Honest caveat: a model can lie ("DONE without finishing") to escape the
hook. The preamble explicitly tells the model only to signal DONE when
the task is verifiably complete, but this is a behavioral guarantee, not
a mechanical one.

**Token cutoff** (shared by `keepgoing.py` and `guard.py`): each run
stores a token threshold in `<run-dir>/cutoff` (set with `--cutoff=N`
thousands; default 250k). Both hooks read it via `_read_cutoff`, which
compares the session's exact cache token count against the threshold and
relays *early* once it's crossed. Special values: a positive value below
1000 is treated as a thousands-vs-tokens typo and falls back to the
default; **`0` (or any non-positive value) disables the early gate.**

The cutoff is only an *early* relay knob — it is NOT what keeps a run off
the context wall. Because it is an absolute token count with no relation to
the model's real window, a cutoff set at/above the window (or disabled, or
defaulted to a 1M-window value on a 200K model) can never trip before the
wall. The deterministic wall-event relay (see "Context-wall relay" above)
is the actual guarantee; the cutoff just lets a run hand off sooner.

**Background-work wait gate** (`_pending_background_task_count`): a Bash
background command can still be running when the model ends its turn. If
the Stop hook relayed then, the running task would be lost (the fresh
session has no handle on it). So when a task is live the hook blocks with
a *minimal* reason (`"Wait. Background command still running."`) — not the
keepgoing nudge, which would wrongly push the model to "pick a new angle"
instead of waiting — and does **not** bump the keepgoing counter (wait
cycles are bounded by external work, not model pathology). This gate runs
*after* the cutoff gate: at the context wall we relay regardless of
pending tasks (losing a task is recoverable; blowing past the wall is not).

Liveness, not presence: Claude Code stores each task's output at
`/tmp/claude-<uid>/<slug>/<sid>/tasks/<task-id>.output` and does **not**
delete it when the command finishes — the file lingers for the whole
session. Counting bare presence therefore wedged sessions permanently:
once any background command had ever run, its orphaned `.output` re-fired
the gate on every subsequent Stop, so the run could neither relay nor
exit (it just emitted "N background command(s) still running" until the
context wall).

The gate counts only proof that a task is running, and the two kinds of task
give different proof:

- **A Bash background command.** Its `.output` is a regular file that its
  shell holds open while it runs. It counts only while **a live process holds
  it open**. That is read from `/proc/<pid>/fd` on Linux (no subprocess, only
  on Stop), and asked of `lsof` where there is no procfs (macOS). With
  neither, nothing counts.
- **A background agent.** Its `.output` is a symlink to the agent's own
  transcript. The agent runs inside the claude process, which appends to that
  transcript and closes it, so there is no open file to find. It counts until
  the session transcript (`transcript_path` in the hook input) holds any
  task-notification for it. Claude Code creates the notification only once
  the task has stopped, so its existence is the answer, and the record's shape
  is deliberately ignored. The same notification has appeared as a `user`
  message, as an `attachment` with `commandMode: task-notification`, as
  `queue-operation` `enqueue`/`dequeue`, and, when it lands mid-turn, only as
  `queue-operation` `remove` with reason `absorbed_mid_turn`. Whether the
  session has *read* the result is a different question, and not the one this
  gate asks. An agent whose own transcript has been silent for
  `AGENT_SILENT_SECONDS` (30 minutes) stops counting at the next Stop. That
  bound cannot rescue a session that is already idle, since an idle session
  has no next Stop. Only an accurate count can do that.

Every doubt resolves to "not running", because the two mistakes cost very
different amounts. In an interactive session a "running" answer lets the turn
end on the promise that the task's notification will wake it. A finished task
counted as running parks the session at its prompt with nothing left to wake
it, until someone types into it. A running task counted as finished costs one
re-feed. The macOS fallback used to be an mtime window: an `.output` written in
the last 90 seconds counted as running. A task's last write is the moment it
finishes, so a session that ended its turn within 90 seconds of reading a
result sat idle for hours.

### `guard.py` — PostToolUse hook (`ccloop guard`)

Fires after every tool call. Steps:

1. No-op immediately if `CCLOOP_RUN_ID` is unset.
2. Read the hook JSON from stdin for `transcript_path` (falls back to
   `CCLOOP_TRANSCRIPT_PATH`).
3. Get the session's exact token count from the ccusage statusline's
   per-session cache (`$XDG_STATE_HOME/ccusage/<session-id>.json`), trusted
   only when its `session_id` matches this session. There is no transcript
   estimate — when the cache is unavailable the guard simply stays silent.
4. If usage ≥ the run's `cutoff`, emit a collaborative wrap-up via
   `hookSpecificOutput.additionalContext`; else exit silently.

The per-session cache file is what makes this safe under concurrency: a
second same-UID session can no longer clobber the reading. This injection
is **best-effort and advisory, not load-bearing** — it nudges an early
wrap-up near the cutoff. The hard "context full → relay" guarantee is the
wall-event path (see "Context-wall relay"), not this guard; the transcript
is recoverable whether or not the nudge is honored.

### `delegate.py` — PreToolUse hook (`ccloop delegate`)

Keeps a session from spending premium requests on mechanical shell work.

**The measurement that motivated it** (five mxfs Fable loop sessions,
721 requests): 65% of requests were purely mechanical, 50% sat inside
chains of >= 3 consecutive mechanical requests, and `Agent` was called
**zero** times. A written rule saying "delegate" had been in place a week
with no effect. Prose does not change this behaviour; hooks do.

**Mechanism.** Per session, in
`$XDG_STATE_HOME/ccloop/delegate/<session-id>.json`, it tracks the current
streak of consecutive parent `Bash` calls with no
`Read`/`Edit`/`Write`/`Agent` between them (those reset it; other tools are
neutral). At `CCLOOP_DELEGATE_ADVISE` (default 3) it emits
`additionalContext` naming the subagents available to the project — read
from `<cwd>/.claude/agents/` then `~/.claude/agents/`, falling back to
`general-purpose` on sonnet so it never points at an agent that does not
exist. Inside a ccloop run only, at `CCLOOP_DELEGATE_DENY` (default 8) it
returns `permissionDecision: deny`.

**Why two thresholds instead of one.** A denied call has already cost its
request — the turn that emitted it is spent. Denying at position N and
forcing an `Agent` call saves `max(0, L - (N+1))` on a chain of length L
and *loses* `(N+1) - L` when the chain would have ended on its own. Advice
is free: `additionalContext` rides on a call that runs anyway. So advice
goes early, refusal goes late. The measured chain distribution is
fat-tailed — 95 chains, but 6 of length 11-38 carrying 166 requests — so
deny-at-8 catches the chains that actually drain the pool (net +111
requests over the sample) while risking one request of loss, where
deny-at-3 nets more on paper but fires 41 times, i.e. 41 chances to thrash.

**Subagent pass-through is gated on `agent_id`, not `agent_type`.** The
CLI's hook schema says so explicitly: `agent_type` is also present on the
main thread of a session started with `--agent`, so gating on it would
silently disable the brake for those sessions.

**Thrash bound.** The streak resets on a deny, so one chain earns one
refusal; a session that genuinely must continue by hand can.

**Contract exception.** `guard` and `keepgoing` self-gate on
`CCLOOP_RUN_ID` and are no-ops outside a run. `delegate` deliberately does
not — its advice runs in every session on the machine, because the burn it
targets is not unique to loop runs. Only the *refusal* is gated on
`CCLOOP_RUN_ID`, where no human is watching and the tool set is known to
include `Agent`. `CCLOOP_DELEGATE=off` disables it entirely.

### `install.py` — settings.json hook registration


Reads `~/.claude/settings.json` and merges **three** ccloop entries — one
per row in the ``HOOKS`` table at the top of the module:

| event         | subcommand   |
|---------------|--------------|
| PostToolUse   | `guard`      |
| Stop          | `keepgoing`  |

The command for each is the absolute path to this very `ccloop`
executable plus the subcommand. The file is backed up before writing and
written atomically. Idempotent and **self-healing**: a stale ccloop entry
(relocated executable, or the legacy `hooks/context-guard.sh` bash hook)
is removed and replaced with the current one across all events. Foreign
hooks are preserved.

`runner.py` calls this on the first run of a task; `ccloop install`
exposes it manually. There is no longer a separate installer binary.

## Convergence

ccloop exits 0 when, after a session ends:

- `resume.md` is missing, or
- `resume.md` is empty, or
- `resume.md` starts with `DONE` (case-insensitive, leading whitespace
  ignored).

Claude signals completion by writing `DONE` to `$CCLOOP_RESUME_FILE`; the
preamble in every session prompt tells it how.

## Death-loop guards

Because there is no iteration cap by default, the loop must detect
non-progress and abort rather than spin:

- **Prompt too long.** If a session's output contains `Prompt is too
  long`, the resume prompt has exceeded the model window. ccloop aborts
  with guidance to trim `resume.md` or narrow the task, then
  `--resume-run`. This cannot be auto-fixed safely (the partial transcript
  contains no new work).
- **Stuck.** A session that *ran* but did no work — a transcript with zero
  assistant turns, or a clean (exit 0) exit with no transcript — is
  "no-progress." After `CCLOOP_STUCK_LIMIT` (default 3) consecutive
  no-progress sessions, ccloop aborts. A session that never *started*
  (nonzero exit, no transcript) is a **launch failure**, not no-progress: it
  is retried with backoff (see "Launch-failure backoff"), so a flaky endpoint
  can't burn the stuck budget.

Optional caps remain available: `CCLOOP_MAX_ITERATIONS` and
`CCLOOP_SESSION_TIMEOUT` (both default 0 = off). User Ctrl-C always works.

## Empirical findings

Established by direct testing (the local-model context-wall experiment and
earlier design probes):

1. **`claude -p` normal exit**: exits 0 when Claude produces an assistant
   turn with no `tool_use` blocks. There is no `--max-turns`;
   `--max-budget-usd` is an emergency cost cap. For a well-checkpointed
   task, sessions end this way at natural stopping points.

2. **The context wall is an error exit.** With `DISABLE_AUTO_COMPACT=1`,
   a prompt/context that exceeds the model window makes `claude -p` print
   `Prompt is too long` to stdout and exit **non-zero** — clean and
   detectable, not a hang. (Normally, auto-compact would instead compact
   and continue; ccloop disables that on purpose.)

3. **Large tool outputs are truncated.** Cat-ing four ~89k-token files
   grew context only to ~33k — Claude Code clips big tool results. So
   context grows slowly, mainly from accumulated turns, not from large
   reads. The wall is reached rarely in practice; sessions usually end by
   natural completion first.

4. **`--output-format stream-json --verbose`** emits events incrementally
   (assistant text, tool_use, tool_result, result) — the basis for live
   output. Plain `-p` text output buffers until the session ends.

5. **PostToolUse `additionalContext` is soft.** Claude sees it but
   finishes its current chunk first; commanding/threatening wording is
   rejected as a prompt-injection attempt. Wording is collaborative.

6. **`--session-id <uuid>`** yields a deterministic transcript path,
   enabling concurrent ccloops without collision.

## Risks and mitigations

| Risk | Mitigation |
|------|-----------|
| Hook injection ignored mid-loop | Transcript is recoverable regardless; wrapper synthesizes resume even from a failed session |
| Resume prompt exceeds model window | Detected (`Prompt is too long`) and aborted with guidance, not looped |
| Infinite no-progress loop | `CCLOOP_STUCK_LIMIT` aborts after N empty sessions; Ctrl-C always works |
| Model endpoint down at session launch | Retried with increasing backoff (`CCLOOP_LAUNCH_BACKOFF*`), forever by default; never counted as no-progress, never prompts |
| Claude keeps inventing work | Optional `CCLOOP_MAX_ITERATIONS` cap (off by default) |
| Single session hangs | Optional `CCLOOP_SESSION_TIMEOUT` watchdog (off by default) |
| Orphaned child processes on interrupt | Session runs in its own process group; SIGINT kills the group (SIGKILL on second Ctrl-C) |
| Orphaned `claude` when ccloop itself is killed | Child spawned with `PR_SET_PDEATHSIG` (`_pdeathsig_preexec`), so the kernel SIGTERMs it when ccloop's process dies for any reason |
| `claude` surviving a relay behind a `CCLOOP_CLAUDE_BIN` wrapper | Interactive relay snapshots the child's descendants and terminates the whole tree, not just the tracked PID (`_descendants`/`_terminate_tree`) |
| Permission prompts block headless mode | `--permission-mode bypassPermissions` (overridable) |
| Concurrent ccloops collide | Run-id-scoped state; session-id-scoped transcripts; hook gates on env vars |
| ccusage cache unavailable / wrong session | Hook falls back to a transcript-based estimate (per-session accurate) |
| Wrong context % on large-window models | Exact `used_percentage` + real `context_window_size` read from the ccusage cache instead of assuming 200k |
| Summarizer produces garbage | All transcripts preserved under `transcripts/`; manual recovery possible |
| Stale hook path after relocation | `install.py` self-heals on next run/install |

## Resolved decisions

- **Mode**: `-p` (headless print). Interactive mode can't be terminated by
  the loop; `-p` exits on a tool-less assistant turn or the context wall.
- **State channel**: per-session transcript JSONL (automatic, complete)
  rather than a Claude-maintained ledger.
- **Resume file location**: `.ccloop/runs/<run-id>/resume.md` (run-scoped,
  concurrent-safe).
- **Auto-compact**: disabled (`DISABLE_AUTO_COMPACT=1`).
- **Output**: stream-json parsed to live readable lines; raw saved per
  session.
- **Hook delivery**: two subcommands (`ccloop guard` for PostToolUse,
  `ccloop keepgoing` for Stop); registered as absolute paths;
  self-registered on first run; `--no-hook` to skip.
- **Idle-stop defense**: a Stop hook re-feeds the model until `DONE`,
  because models commonly stop mid-task and sit idle. The trade is that
  `DONE` becomes the only legitimate exit, so the wrapper's preamble must
  set the expectation explicitly.
- **Context % source**: exact `used_percentage` from the ccusage
  statusline cache, gated on `session_id`; transcript estimate only as a
  fallback. Do not assume a 200k window.
- **Injection wording**: collaborative, non-threatening; best-effort, not
  load-bearing.
- **Caps**: no iteration cap or session timeout by default; death-loop
  guards (`Prompt is too long`, stuck detection) provide the safety net.
- **Prompt delivery**: final argv element (resume is bounded; oversize
  surfaces as the context-wall guard).
- **State hook runs at prompt build, not at summarize**: `_build_prompt`
  fires before *every* session including session 1 and every launch
  retry, so the block is computed seconds before the session reads it and
  can never be a stale leftover. Building it in `summarize()` would skip
  session 1 entirely and would freeze the last-computed block into
  `resume.md` whenever a transcript is missing — the exact staleness
  failure the hook exists to eliminate. It also keeps `summarize.py` a
  pure transcript transform.
- **State hook is an executable only**, never a static file fallback: a
  hand-written state file is the failure mode being fixed, so ccloop
  declines to make it convenient.

## Testing

`tests/` is a pytest suite covering transcript parsing, the summarizer,
install/self-heal/uninstall (including legacy-bash migration), the guard
hook (gating, thresholds, custom window), the stream formatter, CLI
dispatch, and the full relay loop driven against a fake stream-json
`claude` binary (DONE convergence, `Prompt is too long` abort, stuck
abort, iteration cap, resume numbering, and launch-failure backoff —
retry-then-abort and retry-then-recover). No real `claude` is required;
the suite runs offline and deterministically.

## Non-goals

- Replacing `/loop`, ralph-loop, or `/context-handoff` for their intended
  use cases. ccloop is for unattended long-running tasks where context
  exhaustion is the bottleneck.
- Multi-machine coordination. Single host only.
- Resuming arbitrary historical sessions outside a ccloop run.
