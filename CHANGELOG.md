# ccenv changelog

patch = fix, minor = feature, major = breaking.

## 2026-12-23 — v0.58.0

**The installer's settings step.**

- `install.sh` now also seeds `autoCompactEnabled: false` and
  `autoMemoryEnabled: false` in `~/.claude/settings.json`, next to the
  `switchModelsOnFlag: false` it already seeded.
  - Auto-compaction swaps a full conversation for a summary and keeps going.
    ccloop's answer to a full context is a relay to a fresh session, and a
    compacted session works on from a lossy summary with no record of what it
    lost.
  - Claude Code's built-in auto memory writes notes of its own and edits
    `MEMORY.md` by hand. ccmemory generates that file and replaces the
    built-in memory, so leaving both on has two writers on one file.
- As with the other keys, only a missing key is written. A value already in
  the file is left as it is and reported.
- `tests/test_settings_step.sh` covers both new keys: seeded when absent, kept
  when present.
- The README's Install section opens with a warning that the installer turns
  off auto-compaction, the built-in auto memory and model switching for every
  Claude Code session on the machine. For each one it gives why ccenv turns
  it off and what turning it off costs, and it says how to keep any of them
  on.

## 2026-12-15 — v0.57.1

**CLAUDE.md rules: messages between Claude sessions.**

- A new rule: a session that sends another Claude session a message waits
  for that session's reply. A session that receives one always replies, if
  only to acknowledge it arrived. A message that gets no reply looks the same
  to its sender as one that was lost, so the sender either acts on something
  that never happened or waits forever.

## 2026-12-05 — v0.57.0

**ccloop: session backends (ccloop 0.21.0); ccdirector: process tracking on
macOS (ccdirector 0.17.3).**

- ccloop can run its sessions with a program other than Claude Code.
  Claude Code stays the default. A separately installed package registers a
  backend in the `ccloop.backends` entry-point group, and
  `CCLOOP_BACKEND=<name>` selects it.
  - The backend provides `executable()`, `command(prompt_file, model,
    effort)` and `preamble(iteration, criteria, marker)`. The docstring of
    `ccloop/backends.py` is the contract.
  - Until now, a package wanting this had to patch `runner.py` at install
    time and install a second copy of ccloop. Any change in ccloop to the
    lines that patch anchored on broke its installer, and nothing in this
    repo would have shown it.
- The relay treats a backend's sessions the same as Claude's. That covers
  handoff prompts, summaries, launch-failure retries, the no-progress
  guard, convergence, `--model` and `--effort`. Its transcripts are kept in
  `.ccloop/runs/<run-id>/<backend>/`.
- Another backend runs headless only and never under ccdirector. ccloop
  refuses `--interactive` and `CCDIRECTOR_ROLE` for it: the guard, keepgoing
  and delegate hooks are Claude Code hooks, so its sessions relay only when
  their process exits.
  - Claude's hooks are not registered for such a run.
  - Its session gets no Claude-only environment (`DISABLE_AUTO_COMPACT`,
    `CLAUDE_CODE_STOP_HOOK_BLOCK_CAP`, `CCLOOP_INTERACTIVE`).
  - Its first session is not pointed at the project's newest Claude Code
    transcript.
- A run records its backend in `.ccloop/runs/<run-id>/backend` and keeps it.
  Resuming under another backend is refused, with the setting that would
  resume it. A run without the record that already has sessions is a Claude
  run.
- An unknown backend name, a package that fails to import or lacks one of
  the three callables, or a missing executable stops a new run before its
  run directory is created.
- A launch-failure message names the backend and the executable it ran.
- `ccloop/tests/test_backends.py` runs whole relays through a test backend,
  and covers each refusal and the rule that a run keeps its backend.
- ccdirector now tracks processes on macOS. It read process state only from
  `/proc`, which macOS does not have, so there every process looked gone.
  - Stopping the pool or ending a hung worker signalled nothing. The pool
    then waited for the worker to exit by itself, and claude and its tools
    outlived ccdirector.
  - Every resource holder counted as dead, so another worker could take a
    resource that was still held.
  - Where there is no `/proc`, ccdirector now asks `ps`, and a process's
    identity is its pid plus its `lstart` start time. Linux still reads
    `/proc`.
  - Twelve ccdirector tests failed on macOS this way, and the suite took 7
    minutes waiting on workers it could not stop. All 217 now pass, in 25
    seconds.
- In the README and DESIGN, the handoff document's removal is now credited
  to ccenv 0.21.0. It was previously given as plain "0.21.0", which ccloop's
  own version number now also is.

## 2026-11-25 — v0.56.3

**ccloop: resuming a run without its id (ccloop 0.20.3).**

- `ccloop --resume-run` with no id now resumes the newest unconverged run and
  prints which one it chose, with how many other unconverged runs it left
  alone. It still exits 2 when there are none.
  - "Newest" is the latest change to the run's `resume.md`, `sessions.log`
    or folder.
  - 0.20.0 refused whenever there was more than one. In a project where
    ccdirector had run, that was always: it leaves an unconverged run behind
    for every worker it relaunches and every steering run it replaces. One
    project listed 74, so the run last worked on could only be resumed by
    copying its id out of the list.

## 2026-11-25 — v0.56.2

**ccloop: how the Stop hook tells running background agents from finished
ones (ccloop 0.20.2).**

- A background agent now counts as finished as soon as the session transcript
  holds any task-notification for it, whatever the shape of the record.
  - 0.20.1 accepted only a delivered `user` or `attachment` record. Claude Code
    also delivers a notification that arrives during a turn into that turn and
    logs it only as `queue-operation` `remove` with reason `absorbed_mid_turn`.
    Those agents counted as running for good.
  - In one session, every Stop was let through on seven agents that had
    finished, and the session sat idle at its prompt. Its keepgoing hook ran
    each time and left no trace, because an allowed stop writes nothing.
  - The notification is created only once the task has stopped, so its
    presence answers whether the task is running. Whether the session has
    read it is a different question, and it is not the one the hook asks.
- `ccloop/tests/probe_keepgoing_stops.py` shows, for a session id, each Stop
  in its transcript with whether keepgoing blocked it, and what keepgoing
  concludes about each of its background tasks now, with the evidence.

## 2026-11-24 — v0.56.1

**ccloop: how the Stop hook tells running background work from finished work
(ccloop 0.20.1).**

- An interactive ccloop session no longer sits idle at its prompt after its
  last background task finishes.
  - On macOS the Stop hook counted any task `.output` written in the last 90
    seconds as still running, because there is no `/proc` to check whether a
    process holds it open. A task's last write is the moment it finishes. A
    session that ended its turn within 90 seconds of reading a result was
    allowed to stop on the promise of a notification that had already come,
    and nothing woke it again.
  - One session sat idle this way for 7 hours, and repeatedly before that.
    Its final stop came 51 seconds after its last task finished.
- A Bash background command now counts as running only while a process holds
  its `.output` open. Linux reads `/proc` as before, and macOS now asks
  `lsof`. With neither available, nothing counts.
- A background agent now counts as running until its completion notification
  is delivered in the session transcript. Agents run inside the claude
  process and hold no file open.
  - Before, on macOS, an agent that had just finished counted for 90 seconds
    more, the same way as a Bash task. On Linux, a running agent never counted.
  - An agent whose own transcript has been silent for 30 minutes stops
    counting, so one that died without a notification cannot hold a session.
- The hook's open-file check is now tested on macOS. Before, it was skipped
  there.

## 2026-11-22 — v0.56.0

**ccloop: resuming a run without its id (ccloop 0.20.0).**

- `ccloop --resume-run` with no id resumes the current project's only
  unconverged run, meaning one whose `--list` status is `active`.
  - With none, it exits 2 with `no unconverged runs` (or `no runs` when
    `.ccloop/runs/` does not exist).
  - With several, it exits 2 and lists each one's id, last activity and task,
    newest first. It does not pick one, because a second live run in a project
    is usually an abandoned one, and ccloop cannot tell which.
  - Before, the id was required, and finding it meant running `--list` and
    copying a full UUID.
- `--resume-run <id> <anything>` now exits 2. It used to ignore the extra
  argument.

## 2026-11-18 — v0.55.2

**ccdirector: worker MCP server health and the resource queue (ccdirector 0.17.2).**

- The worker pool now relaunches a worker whose ccdirector MCP server has
  frozen.
  - Each server touches `workers/worker-N.alive` every minute from its only
    thread. An alive file that has stopped moving for 10 minutes, after the
    server came up in this launch, means none of that worker's ccdirector tools
    answer. This applies under `--worker-stall 0` too.
  - In one project, a worker's server sat for hours in uninterruptible sleep
    inside an NFS open on `.ccdirector/`. Claude Code aborted its `acquire`,
    then an instant `resources` call, after 30 minutes of silence each. The
    worker carried on without `acquire`, `run` or `item_done`, and nothing
    noticed: its log kept moving.
  - The frozen process itself cannot be killed until the file operation
    returns. The relaunched worker gets a new server.
- A queued resource request whose caller has stopped asking is dropped after 2
  minutes, logged as `abandoned` in `resources.log`.
  - A waiting `acquire` asks every 2 seconds. When its call is gone without
    withdrawing (a frozen server, or a call dropped without a cancel) but its
    claude still runs, the dead-holder check cannot see it.
  - The request would then never take its units, and every request it fits
    ahead of would wait for it forever.
- Measured with the new `tests/probe_mcp_timeout.py`:
  - Claude Code sends a `progressToken` with each call, and progress resets its
    30-minute silence limit.
  - A per-server `"timeout"` in an MCP config is a hard wall-clock limit that
    progress does not reset, so ccdirector sets none.

## 2026-11-18 — v0.55.1

**ccdirector: the work state and the resource queue (ccdirector 0.17.1).**

- Only a change to an item's work, its `what` or `check`, counts as a revision.
  - A revision is what sends a done, parked or waiting item back to pending and
    tells the worker holding it. Changes to priority, paths, size, section,
    dependencies or `check_timeout`, or the removal of a field the plan format
    dropped, now change nothing.
  - Before, every field counted. The plan repair that 0.17.0's validation forced
    only removed item `resources`, yet it reopened 122 finished items in one
    project, each to be claimed and checked again. The 0.16.0 resource-id repair
    had done the same.
  - State recorded before this version is compared the old way once, then
    switches over, so the upgrade itself reopens nothing.
  - Items that 0.17.0's repair already reopened stay pending.
- A request for a shared resource that fits in the free units now goes ahead of
  earlier requests that do not fit (backfill).
  - Of several requests that fit, the earliest goes first.
  - Once the head of the queue has waited 2 hours, nothing passes it any more,
    and the units drain to it.
  - Before, the queue was strictly in order. One worker's 3-unit request waited
    behind another's whole-pool request with 30 of 32 units free, while the
    whole-pool request itself waited for a 2-hour run to end. Two of four
    workers sat idle on that one queue.
- `ccdirector start` clears a `consult_required` flag on any item without 3
  failed checks in a row. Those flags came from 0.16's rule of a consult after
  3 parks, and would make the next worker consult before its first check.

## 2026-11-16 — v0.55.0

**ccdirector: each worker owns a goal until it is done (ccdirector 0.17.0, ccmemory 0.24.0).**

- An item is now a goal that one worker carries from start to finish. The
  worker keeps it until its check passes, and the director stays out of it
  unless new information changes the goal.
  - ccdirector exists to split a goal into pieces that run side by side. Two
    plain sessions on two unrelated problems finish about twice as fast as one,
    and N workers must match that.
  - It had drifted to items that were steps, handed back and forth. In one
    project, four workers ran at about 1.2 times one session, at about twice the
    tokens per defect. Each hand-off meant a fresh worker relearning the code
    (about 390k tokens to start) and a round trip through the director (a median
    of 55 minutes).
- A failed check never takes the item away. After 3 failed checks in a row, the
  worker must ask an advisor before its next check, then carries on with the
  item.
  - Before, 3 failed checks parked the item for the director, and the next
    worker started on it cold.
  - Parking no longer counts toward a consult, because parking is now only a
    deliberate report that the goal is wrong.
- Checks can prove a whole goal. There is no 540 s cap any more:
  `check_timeout` is optional, and 0 or absent means no limit.
  - The worker's MCP server has a new `item_done` tool. It runs the check to
    its end with progress reports, can be cancelled (which ends the check's
    process tree and records nothing), and returns PASSED, FAILED or REFUSED
    with the log.
  - The cap existed because `item done` ran inside one Bash call. It made
    directors write checks that proved only a step, and items shrank to steps.
    Plans on file with a `check_timeout` stay valid.
- Items no longer hold a resource or the whole tree. An item that names
  `resources`, or sets `interface: true`, fails validation, and a plan on file
  with either goes back to the director to repair.
  - With goal-sized items lasting hours, holding a resource for a whole run
    made every other item naming it wait, and an interface item stopped every
    worker.
  - Workers share resources unit by unit through `acquire`. A shared change
    becomes its own item that others list in `depends_on`.
- `ccdirector item park ID --after OTHER` parks a goal that turns out to need
  another item done first. The item waits, the worker takes other work, and the
  item comes back to that worker, marked `RESUMED`, once OTHER is done.
  - The general form is `--until CMD`, a quick command that succeeds when what
    the item waits for is there. Either form checks once a minute, from the
    worker pool.
  - An item still waiting after `--hours` (24 by default) goes to the director.
  - `--after` refuses an unknown item, the item itself and an item already
    done. `--until` refuses a command that already succeeds, one that cannot
    run, and one slower than 30 s.
  - Workers wait for their own tests, including ones queued on the project's
    run queue, with `run`, as a single session would. Parking to wait for a
    result is gone.
- `plan submit` prints a `PARALLEL` line: how many items can be worked now,
  against the number of workers. When there are fewer items, it says to split
  further or explain why in `risks`. It never refuses on this count.
- The director's planning and steering instructions and the worker's
  instructions are rewritten around goal ownership.
- A worker's MCP server now inherits the pool's `PYTHONPATH`, so it always
  imports the same ccdirector as the pool.
- `tests/e2e_director.py --source` runs this tree and reports ownership. On
  its 4-function project with 4 workers, all 4 items were claimed within 2 s,
  each was finished by the worker that claimed it, and none was parked.
- To move a running project's step-sized plan to goal-sized items, start it
  with `ccdirector start --replan`.
- A worker's run now ends only when every item in the plan is done. Short of
  that, `item_next` keeps waiting at no cost, through parked items, dependencies
  and replans, and the worker takes the next item in the same session.
  - Before, a worker ended its run whenever nothing was ready for it at that
    moment, and was relaunched cold for the next item.
  - In one project that was 122 worker sessions in 46 hours, each paying about
    390k tokens to start, and the main reason a defect cost about twice what a
    single plain session spent on one.
- PROGRESS warns `WORKERS IDLE` when workers have nothing ready while the plan
  is unfinished. The director's instructions then say to answer every parked
  item and add independent work in one submission until every worker has an
  item.
  - Before, the director freed parked items one revision at a time, and workers
    sat out while independent defects were still open.
  - Workers on different defects test on separate units of a shared pool at
    the same time.
- Workers no longer spend their quota compacting the project's memory.
  - Every worker relaunch is a new session. Each took ccmemory's session-start
    nudge and dispatched compactor agents on the project's store. In one 2-hour
    run, two workers made about 400 memory reads, deletes and plan calls this
    way.
  - ccmemory 0.24.0 adds `CCMEMORY_NO_COMPACTION=1`. A session with it set is
    never asked to compact, either by the nudge or by the `memory_list` note,
    including the feedback-overflow case.
  - ccdirector sets it for workers. The director and ordinary sessions still
    compact the store.

## 2026-11-15 — v0.54.0

**ccdirector: shared resources workers wait on (ccdirector 0.16.0, ccenvmcp 0.2.0).**

- Each worker gets its own MCP server, `ccdirector mcp`, through
  `--mcp-config`. Its tools block at no cost until their answer is ready:
  - `item_next`: the next item;
  - `acquire`: units of a shared resource, served first come first served per
    resource;
  - `release`: give units back;
  - `run`: a command of any length, returning its exit code, output tail and
    full log;
  - `resources`: who holds and who waits.

  Waiting used to cost tokens. A Bash call ends at 10 minutes, so long runs went
  to the background and ccloop's Stop hook re-fed the session until they ended.
  In one project 19% of all worker requests were such re-feeds, plus poll loops
  and sleeps.
- The plan declares shared resources once, in a `resources` registry of short
  ids with capacities, for example `rig` with capacity 1 and `vm-pool` with
  capacity 32. Items and workers may name only those ids, and `plan submit`
  refuses anything else.
  - Resources were free text, and the director described one VM pool in about
    20 different sentences, so items needing it never waited for each other.
  - A plan on file that still names resources in prose fails validation, which
    sends it back to the director to repair.
- An item that names a resource holds all of it while in progress. It is
  handed out only when nothing holds any of it, and its own worker's `acquire`
  on that resource returns at once.
- A lease belongs to the worker's claude process. It is dropped when that
  process is gone, when the pool sees the worker exit, and at `ccdirector
  start`. Routine leases are logged to `resources.log`, not to the event log,
  so they never wake the director. PROGRESS and `status` show each resource in
  use, with its holders and waiters.
- A worker waiting inside one of its ccdirector tools is not treated as hung.
  The server touches a per-worker beat file every minute, and the pool counts
  that as activity. Before, a wait in line longer than four times the stall
  limit would have been killed.
- The worker instructions say to wait only through these tools and never by
  `sleep`, polling, backgrounding or ending the turn. They also say to acquire
  a resource before using it, release it as soon as the run ends, and run long
  commands with `run`. The director's instructions cover the registry and say
  a check must not use a shared resource its item does not name.
- The /proc process helpers moved from the worker pool to `procs.py`, shared by
  the pool and the lease table.
- ccenvmcp 0.2.0, the shim every MCP server here is built on:
  - Each `tools/call` runs in its own task, so a long call no longer stalls
    pings or other calls. Sync tools still run one at a time, in order, on one
    thread, so ccmemory and ccusage behave exactly as before.
  - A tool with a `ctx` parameter can send progress notifications, which keep
    Claude Code from aborting a call that stays silent for 1800 s.
  - A tool registered with `cancellable=True` stops when its call is cancelled
    or stdin closes. Every other tool still runs to completion.

## 2026-11-15 — v0.53.1

**The installer and uninstaller: ccenv leaves packages it no longer owns alone (ccdirector 0.15.1).**

- `install.sh` no longer treats a package that left ccenv to become its own
  project as a retired component. Before, every ccenv install found that
  package's MCP registration, binaries or dist and ran the uninstaller on it,
  deleting the user's own separate install. Retirement now covers only
  ccprospect and ccinsight, the components ccenv itself shipped and dropped.
- `uninstall.sh` no longer lists that package either, so a full uninstall no
  longer removes it or archives and deletes its per-project state.
- `uninstall.sh` keeps the ccenvmcp shim while any installed `--user` package
  imports it, found by scanning top-level modules for `import ccenvmcp`. A
  fixed list of ccenv's own servers was checked before, so the shim was
  removed from under any outside package built on it.
- ccdirector no longer refuses to start where that package is configured. In
  its shared-filesystem mode it neither replays edits nor blocks them, and
  ccdirector's own edit lock keeps workers' writes apart either way.
- Project state ccdirector wrote before 0.12.0 under `.ccteam/director/` is
  still moved to `.ccdirector/` on first use, so a project that has not run
  ccdirector since keeps its plan.
- Docs, README, the shim's docs and `.gitignore` no longer name the package.

## 2026-11-13 — v0.53.0

**ccdirector: the worker pool (ccdirector 0.15.0).**

- Workers now run in a pool of slots, each idle, starting, running or backing
  off. Slot state, quick-failure count, relaunch count and retry time are kept
  in `state.json`.
- No count stops relaunching any more. Before this, three workers that died
  within a minute stopped all launches for good. A Cloudflare 403 that lasted a
  few minutes left a run with no workers for hours, and only restarting
  `ccdirector start` brought them back. Now a slot whose worker dies fast waits
  15 seconds, doubling each time up to 15 minutes, and tries again for as long
  as the run lasts.
- Three quick deaths in a row across the pool count as an outage
  (`workers_failing`). During one, one worker is tried at a time. The first that
  stays up raises `workers_resumed` and brings every slot back at once.
- A hung worker is ended and relaunched. Hung means its log was silent for
  `--worker-stall` minutes (default 30, four times that while a tool call is
  open, 0 to turn it off). That raises `worker_stalled`.
- Ending a worker, at a stall or at shutdown, now kills its whole process tree,
  found through `/proc`. Before, only the worker's process group was killed,
  and ccloop starts claude in a session of its own, outside that group.
- PROGRESS shows a `pool:` line, and a `WORKERS PAUSED` line naming the next
  try during an outage. `status` lists slots that are backing off. The
  director's instructions say a worker death, hang or outage needs no restart
  and is no reason to stop.

## 2026-11-11 — v0.52.0

**ccdirector: when a run may stop short of its gate (ccdirector 0.14.0).**

- `goal-stuck` now needs `--probe CMD`: a command that succeeds when the
  dependency the work needs is working. ccdirector runs it in the project root,
  refuses to stop while it succeeds, and records the command and its output with
  the reason. A director ended a run with every criterion still reachable by
  more work, citing an advisor's advice to stop, a paper run it wanted approved,
  a bar it wanted the user to change, and a data source the project never had.
  The command took the reason on trust.
- The director's instructions drop "no replan can fix it" and "a decision only
  the user can make" as reasons to stop. Running out of ideas, an advisor saying
  stop, a call that feels like the user's, and data the project has never had
  are now named as not reasons: the director decides and records it in
  `risks`, plans the work to get missing data, or tries a different kind of
  change. Only a dependency that is down ends the run early.

## 2026-11-11 — v0.51.1

**ccdirector: recognizing a delivered consult answer (ccdirector 0.13.1).**

- A backgrounded advisor answer now counts as soon as it reaches the session.
  Claude Code 2.1.322 logs that delivery as an `attachment` record, not a `user`
  message, and only `user` was recognized. The director got the answer within
  minutes but `plan submit` kept refusing for 30 minutes, until the wait gave up
  on it, and the consult it had made was never counted.

## 2026-11-10 — v0.51.0

**ccdirector: director options before the subcommand (ccdirector 0.13.0).**

- `--model`, `--effort` and `--cutoff` can be given to `ccdirector` itself, before
  `start`, as well as after it. Only `--cutoff` was accepted there, so
  `ccdirector --model=fable start …` failed with an unrecognized-argument error
  while `ccdirector --cutoff=500 start …` worked. A value given after `start` wins.
- `ccdirector --model M goal` sets the goal-finder's model, the same as
  `ccdirector goal --model M`.

## 2026-11-09 — v0.50.0

**ccdirector: items that cannot be finished (ccdirector 0.12.0).**

- After 3 failed checks in a row an item is parked automatically. A worker was told
  to fix what the check showed and try again with no limit, so it could grind on one
  item indefinitely.
- An item parked 3 times with nobody asking for help makes its next worker consult
  an advisor about it, and `item done` is refused until the answer is back. Any
  consult by the worker holding the item resets its count, so one made on its own
  costs no second call. An item could otherwise go round park and revise forever.
- Worker consults and director consults are now counted apart. A worker asking for
  help with its item is not the director asking for a new direction, but a worker's
  consult was resetting the director's replan count and satisfying its required
  consult.

## 2026-11-09 — v0.49.0

**ccdirector: when a replan must consult (ccdirector 0.11.0).**

- A consult is now required every third replan, not every one, because advisor
  calls are expensive. Each time every item is done with the gate red, the
  director replans; on the third it must consult first, and any consult resets
  the count.
- `plan submit` is refused while the director's consult has not been answered.
  Claude Code moves a long call to the background after two minutes and hands
  control back, so a plan could go in before the advice existed, and the hook
  was counting that handoff as the consult. A backgrounded call now counts only
  when its answer has reached the director, read from the session transcript.

## 2026-11-09 — v0.48.0

**ccdirector: when every item is done and the gate is still red (ccdirector 0.10.0).**

- That moment is now a checkpoint: the director must consult an advisor and rework
  the plan around the diagnosis, and `plan submit` refuses until a consult is
  recorded. It used to append the next idea, and consulting was optional, so a
  run could keep trying variants of an approach that had already failed. Where no
  advisor is available, `plan submit --no-consult REASON` records why.

- By default a run keeps trying until the gate passes. `--round-limit N` ends it
  after N rounds with nothing gained, for a run someone wants bounded. A round is
  every item done, the gate refused, and no new criterion green. Worker retries
  and session relays never count, and any new green criterion resets the count.
- At the limit `goal-done` records why, naming the rounds, the extensions and
  what the gate still says, and ccdirector stops the workers and exits. Starting
  again allows one more round, because a restart is the user asking for it.
- The PROGRESS block shows `rounds without gain N`, with the limit when one is set.

## 2026-11-09 — v0.47.0

**ccdirector: consults and mid-item changes (ccdirector 0.9.0).**

- A worker now learns about a change to its item on its next tool call. Before,
  it saw the new text only when it asked for its next item, so a worker kept
  following instructions the director had already withdrawn: one sat in a wait
  the director had removed. A dropped item is reported the same way.
- Every consult of an `ask_*` advisor, by the director or a worker, is recorded
  (`consulted` in `events.jsonl`) and counted in the PROGRESS block, in total and
  since the last criterion gained. Nothing recorded them, so asking for advice
  repeatedly without result could not be seen.
- After two consults with no new criterion green, the block adds `STUCK` and the
  director is told to try something structurally different. It stops nothing.

## 2026-11-08 — v0.46.0

**ccdirector: seeing a run from the director's screen (ccdirector 0.8.0).**

- `ccdirector wait` and `status` open with a PROGRESS block: items done and
  running, criteria green and how long since one was gained, how many times the
  gate has refused and the plan has been extended, and what each worker last
  said it was doing. The director's screen is the only one the user watches,
  and workers run headless, so nothing there showed whether work was moving.
- The director repeats that block to the user as plain text after every `wait`,
  because the screen collapses tool output.
- `goal-done` records every gate refusal (`gate_refused` in `events.jsonl`). It
  used to print the refusal only to the director, leaving no record of it.
- After two refusals with no new criterion green, the block adds a `LIKELY
  LOOPING` line. It is only a warning: nothing stops the run.

## 2026-11-08 — v0.45.0

**ccdirector: reusing the plan (ccdirector 0.7.0).**

- `ccdirector start` uses the plan on file. A usable plan goes straight to the
  workers and the steering run, with no planning session and no goal-finder
  spend, because every start used to open a planning session that treated the
  existing plan as something to get past.
- `--replan` is the only way to write a new plan. The old one is kept as
  `plan.json.backup` and `plan.md.backup`. A different `--goal` alone keeps the
  plan and says so on stderr.
- A plan that no longer validates still gets a planning session, but only to
  repair the listed problems and keep everything else.
- The director prompt forbids asking the user a question or waiting for a
  decision: the director makes the call and records it in the plan's `risks`.
  Nobody is at the terminal to answer, and a run left waiting makes no progress.

## 2026-11-08 — v0.44.1

**ccdirector: starting and stopping a run.**

- Answering `n` at ccloop's relaunch prompt now exits ccloop 3 instead of 0
  (ccloop 0.19.1). Exit 0 also means a run finished, so ccdirector read the
  user's stop as a run that ended without a plan and reopened it, and the only
  way out was Ctrl-C. Where a valid plan was on file, the same `n` was read as
  "planning finished" and started the workers.
- On that status or Ctrl-C, `ccdirector start` reopens nothing, starts no later
  stage, stops any workers and exits with the same status.
- `ccdirector plan submit` records on the plan the goal `ccdirector start` was
  running (`written_for`). The plan's own `goal` is the director's wording, so
  comparing it with `--goal` called nearly every plan "written for a different
  goal", and the planning task then told the director to replace it, throwing
  away items that were still right.
- `ccdirector plan done` compares that record with the current goal instead of
  comparing file times. `ccdirector start` rewrites `goal.json` every time, so
  the file-time check refused every plan on file, even one written for exactly
  this goal. A plan for the same goal now ends the planning run without being
  submitted again.
- When the goal really is different, or a plan has no record of its goal, the
  planning task tells the director to keep the items that still serve the goal
  under the same ids and with the same text, so their recorded progress
  survives, and to submit the result.

## 2026-11-08 — v0.44.0

**ccdirector joins the bundle.**

- `ccdirector/` (package `ccdirector` 0.6.0): a director session works out a
  project's goal, plans the work as items, and steers worker sessions through
  it in one shared tree until the project's `ccproject_criteria.py --gate`
  passes. It was built inside ccteam (0.4.0–0.5.1 there) to use ccteam's lock
  layer, and moved here once it no longer used any of ccteam: every session it
  starts is a ccloop run and it reads the project's board and queue through
  the ccproject tools, so it ships and versions with them. ccenv's installer
  also removes ccteam as a retired component, which would have taken the
  `ccdirector` command with it. Design: `docs/ccdirector.md`.
- Its project state moved from `.ccteam/director/` to `.ccdirector/`, and its
  session environment from `CCTEAM_*` to `CCDIRECTOR_*`: the uninstaller
  purges `.ccteam/` when it removes ccteam, which would have deleted a
  project's work plan and work state. Existing `.ccteam/director/` state is
  moved the first time ccdirector meets the project.
- `ccdirector start` refuses to run where ccteam is configured (an MCP server
  named `ccteam`, a ccteam plugin, or a `ccteam` hook) and names where: ccteam's
  plugin would run in the director's and every worker's session, replaying
  every edit onto the shared tree and locking it a second time.
- `install.sh` installs it after ccloop and lists it with the core subdirs, so
  the overlay scan does not also register it as an MCP server; the verify step
  checks the `ccdirector` command. `uninstall.sh` removes the package and lists
  `.ccdirector/` directories without deleting them.

## 2026-11-07 — v0.43.0

**ccproject: projects that keep their release state their own way.**

- `.ccproject/config.json` can name where a project's files are (`"store"`) and
  which of its own tools hold its release state (`"external"`). Both are read
  by both tools.
- `"external"`: `ccproject_criteria.py` or `ccproject_defects.py` refuses to run
  in such a project and names the project's own tool, `import` included. A
  project whose release state lived in its own tools had a skill pointing
  sessions at ccproject, and an `import` left a frozen second copy that looked
  current and was not. Removing the line switches the project over.
- `"store"`: the data files can live elsewhere in the repository, so a project
  with tooling of its own that reads them in place moves to ccproject without
  moving its files.
- Each data file now has a lock of its own beside it, `.<file>.lock`, instead of
  one `.ccproject/.lock`. A project tool that writes the same file under the
  same lock name now excludes ccproject's writes; with one shared lock, the two
  writers could each save over the other.
- The board takes `--cell VALUE` (also `--at`, `--<axis>`): each row graded at
  that one value, and only the rows that apply to it.
- `"failing"` on the board names the statuses that make a matrix row FAIL
  (default `FAIL`). A project whose INCOMPLETE run is a failure says so, and its
  rows stop reading PARTIAL.
- `show` grades each cell the way the board does, instead of printing the
  status as recorded.
- New driver hooks:
  - criteria: `before_result` can rewrite a result before it is checked and
    written. `roll_up` decides a matrix row's status from its cells.
  - defects: `on_write` and `on_remove` see an add, an update and a removal
    before the queue is saved. `unrated` decides what the gate's NOTE counts as
    passed unrated.
  - A driver subcommand can declare itself read-only (`driver_readonly`) and run
    without the lock.

## 2026-11-07 — v0.42.0

**CLAUDE.md rules as procedures.**

- Every rule in `CLAUDE.md` is rewritten as a procedure: a bold trigger naming
  the moment it applies, worded as the action about to be taken, then numbered
  steps of one action each. Rules written as prose principles drifted as the
  context filled; steps with a trigger are what sessions kept following. The
  evidence and reasons under each rule carry over word for word.
- The preamble's "one decision per bullet" becomes "every rule is a
  procedure". The one-action, one-test requirement moves to the step, which is
  still the unit a hook can check.
- The troubleshooting loop gains a noise check before each run: when the last
  three runs on a hypothesis did not clear the noise, the hypothesis is
  disproven and a new one is written. Without it, tuning that moved results
  only within noise went on indefinitely.
- The versioning rule splits its trigger. Reading the top `CHANGELOG.md` entry
  and checking whether that version is closed happen before the first source
  change of a session; the join-or-bump decision happens before every source
  change.
- The delegation rule splits into the separate moments it governs: before a
  Bash call, while background work runs, before ending a turn to wait, before
  the session ends, when a task exits, before delegating, and when the
  `ccloop delegate` hook refuses.
- Whether Read/Edit/Write/Grep/Glob can do the job is checked before a shell
  command is added to the allowlist.
- Reaches `~/.claude/CLAUDE.md` at the next `install.sh`, which rebuilds its
  managed block from this file.

## 2026-11-03 — v0.41.0

**ccproject: defects and criteria scripts.**

- `ccproject_defects.py` and `ccproject_criteria.py` replace the per-project
  copies of `tools/defects.py` and `tools/criteria.py` that mxfs and smartbot
  each carry. Data lives in the project: `.ccproject/defects.json` and
  `.ccproject/criteria.json`, found by walking up from the cwd to the nearest
  existing `.ccproject/`. The store carries its own `.gitignore` for the lock
  and temp files, so only the data is committed.
- The record shapes are the ones both projects already use, and unknown fields
  survive a load and save, so an existing `defects.json` or `criteria.json`
  imports unchanged (`import PATH`).
- Criteria can be a matrix over one project-declared axis (`per_class`,
  `per_config`, …); a matrix row is green only when every cell is.
- `--gate` on both. By default any defect blocks; `gate_exclude` and
  `gate_require` filters on defect fields narrow that. The board gates on every
  criterion being green.
- Results can record the build they were measured on, and `--build B` grades
  the board against B: a green from any other build reads STALE, because it is
  not evidence about this one.
- `--at` and the axis name (e.g. `--class`) are spellings of `--cell`, so
  existing harness calls keep their shape.
- When the project keeps a defect queue, "no blocking defects" is a line of the
  board's verdict. `ccproject_criteria.py --gate` is then the whole release
  check.
- Project drivers: `.ccproject/driver.py` (`API = 1`) can supply `applies`,
  `grade`, `on_result`, `blocks`, `options` and `commands` hooks. A project's
  harness-specific logic (pass counts, run logs, per-configuration rules) lives
  there and never in the generic tools.
- The key `"project"` at every level of both files is reserved for the
  project's own data and is never read or rewritten.
- The installer copies both scripts straight into the user bin dir
  (`${PYTHONUSERBASE:-~/.local}/bin`), the dir ccenv's pip installs use. They
  are commands, not something the skill runs, so nothing of them lives in the
  skill directory. A box that an earlier build linked them on gets the links
  and the skill-dir copies replaced. A file of that name the installer did not
  put there is left alone.

## 2026-10-23 — v0.40.2

**Versioning rule: a local commit no longer closes the open version.**

- Only a commit that is pushed, an install, or the owner saying so closes it.
  Some dev cycles commit locally as checkpoints, and each one used to close the
  version and force a bump on the next change.
- An install still closes it, so the installed number always names one build
  and shows whether the latest one is what's running.

## 2026-10-22 — v0.40.1

**ccmemory v0.23.1: fixes from the first live article-merge run, on mxfs.**

Only 10 of the run's 27 planned merges ran. The session launched compactors
in waves and stopped after 13 once it went back to the user's work. Every
merge also reshuffled the recomputed plan: two agents were told `done`
before doing anything, and two groups listed the same article.

- The compaction plan is stored for the whole run, and compactors claim
  groups from it themselves. The session dispatches 6 agents once, and they
  drain the plan with nothing left for it to relaunch. On a copy of mxfs's
  store, 6 agents took the remaining 18 merge groups, 3 each, with every group
  handed out once.
- The 24 KiB size ceiling now applies to every compiled article, and
  `memory_write` enforces it. An article over the ceiling is refused, and the
  writer is told to split it. Before this, only a merge's inputs were bounded:
  two merges landed at 25.8 and 26.7 KB, and other compaction had no bound.
  The knob is renamed `CCMEMORY_ARTICLE_MAX_BYTES`. Articles already over the
  ceiling are handed out as `split` groups. mxfs's two oversized articles are
  split by its next compaction run.
- `memory-compactor` claims and works groups in a loop. `compile-memories`
  claims too, so it never lands on a group a background agent holds.
- New `scripts/relink_dangling_memory_links.py` turns links to memories that
  no longer exist into plain `slug` provenance, the way `memory_delete` does.
  The audit after the run found 63 such links in 6 mxfs articles, written
  about ten days before the merges. It also found 2 descriptions over the
  150-character cap. All of these were repaired in mxfs's store.

## 2026-10-22 — v0.40.0

**ccmemory v0.23.0: compiled feedback articles can be merged, so the first
listing tier has a way to shrink.**

Compaction turned feedback notes into feedback articles and never touched an
article again. Those articles stay in the first listing tier, so once every
note was compiled that tier only grew. mxfs reached 120 feedback articles,
8,339 tokens against a 4,925-token share. The `memory_list` note then said
compaction could not help and told the user to raise the budget.

- While the first tier costs more than its share of the budget, the
  compaction plan emits `merge` groups. Each keeps one article, folds
  topic-mates into it, and stops once the excess is covered. A group's
  combined size is capped at 24 KiB. On mxfs at the default budget that is 33
  groups absorbing 64 articles.
- `memory_delete` takes a compiled article only as the absorbed half of a
  merge: another article must cite it, and its content hash must still match
  what the merge read. Otherwise a merge racing another compactor could delete
  an article that compactor had just grown.
- The note tells the user to raise the budget only when nothing is left to
  compile and nothing is left to merge.
- The `memory-compactor` agent and the `compile-memories` skill handle the
  new group kind.

## 2026-10-22 — v0.39.1

**ccmemory v0.22.1: `memory_list` withholding feedback on a fully compacted
store.**

mxfs has no raw notes left to compact: 120 `compiled-` feedback articles,
27 project articles and one raw feedback note. The whole store lists for
10,107 tokens, against a 20,000 budget (19,700 after the envelope). The
listing still withheld 49 feedback articles. The `memory_list` note then told
the session to have the user raise `CCMEMORY_LIST_TOKEN_BUDGET`.

The first tier's 25% share worked as a hard ceiling. Unspent budget only ever
flowed down to lower tiers, so the 75% the other tiers did not need was
stranded. Once every tier has had its share, `list_all` now gives what is
left back to the withheld entries, tier 1 first. mxfs lists all 148 entries
with the budget unchanged.

## 2026-10-12 — v0.39.0

**ccmemory v0.22.0: compaction deletes what it compacted.**

Compaction only ever added files. Each pass wrote a `compiled-` article and
left every note it folded on disk, so the store grew with every pass. On mxfs,
638 of 650 raw notes were already folded into one of 101 articles and were
all still there, so most of its knowledge was stored twice. The notes were
kept because an article was a dense summary, not trusted to replace its
sources.

An article is now a lossless merge that replaces its sources. The compactor
keeps every concrete fact (quotes, numbers, paths, commands, measured
results), re-reads the written article against each source, and deletes each
source it has verified with the new `memory_delete` tool. A source that does
not verify stays. Existing articles are handled by a backfill: the compaction
plan hands out each article that still has sources on disk, and its compactor
folds back anything the summary dropped before deleting.

`memory_get` also failed on every note whose index row was written on another
host. The index stored absolute paths and never refreshed a row whose content
had not changed, so on this box 43 of 51 rows still pointed at the macOS
`/System/Volumes/Data/...` path.

## 2026-10-11 — v0.38.2

**Base rules: the versioning rule let each defect count as its own problem.**

v0.38.1 tied a version to a `CHANGELOG.md` entry and told the session to name
the entry for "the problem". A defect is a problem, so a session doing 16-node
mpath testing named its entry for the hang it was fixing. The next session
found a second hang, saw that it did not match the entry, and opened another
version: 0.90.123 and 0.90.124 for one piece of work.

The unit is now the work being done ("mpath", "DRBD", "the installer"), never
each defect, fix or test failure found while doing it. The entry names the
work, and a new bug found during it joins the open version. Closing is
unchanged: a commit, push or install of the open version, or the owner saying
so.

## 2026-10-11 — v0.38.1

**Base rules: the version bump was triggered by sessions instead of by problems.**

The versioning rule bumped once per session, before its first change. A
ccloop run restarts the session every time a context window fills, so one
problem worked across several sessions got a new version in each of them:
0.90.31 became 0.90.122 in twelve days with six releases among them.

A version now corresponds to one `CHANGELOG.md` entry. Before its first change,
a session reads the top entry; a change that belongs in it joins that version,
and only a change that needs an entry of its own bumps. The entry is written
at the bump and names the problem, so a later session can tell what the open
version is for. This works in projects that have never been committed, where
there is no commit to mark a boundary. A commit, push or install still closes
the open version, as does the owner saying so.

## 2026-10-08 — v0.38.0

**ccmemory v0.21.0: memory compaction is automatic again.**

When the backlog is over threshold, the SessionStart nudge and the
`memory_list` note ask the session to dispatch one background
`memory-compactor` agent per plan group and carry on without waiting, as they
did before v0.37.0. v0.37.0 removed that on the claim that sessions waited
on the agents and lost their first turn. No transcript or measurement backed
the claim, and the user observed the agents running in the background
without blocking anything. With nothing dispatching them, a store's
backlog grew to 165 notes and its feedback memories overflowed even a
feedback-only listing.

That overflow was reported to the user as "CCMEMORY_LIST_TOKEN_BUDGET is too
small", when the fix was to compact the uncompiled corrections, which the
session could dispatch itself. The session now handles the overflow itself
while behavior notes remain to compact: it recovers the entries, puts the
behavior groups first in the compactor wave, and stays quiet about it. The user
is told only when everything is already compiled and the budget really is too
small. The default listing budget goes from 6000 to 16384 tokens.

**The `claude -p` billing claim is corrected.**

Bundle v0.1.5 removed the `claude -p` compile path and gated ccloop's headless
mode, both because Anthropic had announced that `claude -p` and Agent SDK usage
would move onto a separate API-rate credit pool on 2026-06-15. Anthropic paused
that change on the day it was due, and it never took effect: `claude -p` draws
from subscription usage limits. The v0.1.5 and v0.24.0 entries below state the
change as fact; it was not.

- ccloop v0.19.0: `--headless` alone selects headless mode. `--accept-api-cost`
  is still accepted and does nothing, so existing invocations keep working. With
  no TTY and no `--headless`, ccloop still errors out, because the TUI cannot
  run without a terminal; the message no longer claims API billing.
- The claim is removed from ccloop's help text, README and DESIGN, from
  ccmemory's `compile.py`, `compile-memories` skill, docs and README, and from
  the `install.sh` comment on the skill.

## 2026-10-02 — v0.37.1

**ccproject: the awareness bootstrap tells the user to restart Claude.**

The bootstrap writes the project's CLAUDE.md, but CLAUDE.md is read once, at
session start. The session that ran the bootstrap kept running on the old file:
no [AWARENESS] section, no routing table. It still reported the work as done,
so nothing indicated that the new protocol was not in effect until the next
session. The final report in both the skill's bootstrap protocol and
`/project:bootstrap-awareness` now ends by saying that Claude must be restarted
for the changes to take effect.

## 2026-09-20 — v0.37.0

**ccmemory v0.20.0: withheld corrections are recoverable, and session start
stops doing housekeeping.**

Two failures seen in the field on a 331-memory store. First, `memory_list`
reported 37 withheld memories, all of them `user`/`feedback` — behavioral
corrections with no topic to search for. Those types had first claim on the
listing budget but no way out of it: nothing in the system could compile one,
so they accumulated until they overflowed their own 25% tier and then reported
`load_bearing_withheld` on every listing from then on. The remedy the warning
printed, `memory_list(type="feedback")`, applied the same tier share to the
filtered result and returned the identical truncated set.

A filtered listing now spends the whole budget, and every type is compilable.
Behavior notes fold only into an article that is itself always-listed, so a
correction is never retired in favour of a representative the budget can drop;
the compaction plan keeps behavior and knowledge notes in separate groups and
tells the compactor which `article_type` to write.

Found while validating the above, and worse than either: `/src` is an NFS
mount, SQLite's WAL mode needs a shared memory mapping that NFS does not
provide, and the index was in WAL mode. Every ccmemory tool in every project on
that volume failed to open its index — and failed invisibly, because the hooks
fail open and a session with unreachable memory reads as a session with no
memories. The store now falls back to a journal mode the filesystem supports
and rebuilds an index it cannot open, which is free: the index is derived from
the markdown.

Second, both backlog nudges told the session to fan out one compactor agent per
group. They fire before the user's first message, where there is no task to run
them alongside, so the session dispatched four agents and then waited on them —
~90 seconds and the whole opening turn spent on maintenance nobody requested.
Both now report the count and leave the decision to the user; the fan-out
recipe stays, labelled for when it is asked for.

## 2026-09-19 — v0.36.1

**Shipped subagent definitions can be updated again.**

The installer counted any difference between an installed agent in `~/.claude/agents/` and the
source as a hand edit, and left the file alone. As a result, an agent could never be updated after
its first install: every change ccenv shipped looked like a user edit. `memory-compactor.md` stayed
on its pre-0.35.0 definition across installs. That definition ignores the group seed it is given, so
the one-agent-per-group fan-out from 0.35.0 never actually reached the agents doing the work.

- The installer now keeps a copy of each agent it installs in
  `~/.config/ccenv/agents-installed/`. A file that still matches that copy has not been touched, so
  it is updated. A file that differs from it was edited, so it is left alone. The copy lives in the
  user's home directory, because an install must never write into the source tree.
- If an installed agent differs from the source and there is no recorded copy (it was installed
  before the record existed), it is saved as `<name>.backup` and then replaced, so a genuine edit
  can still be recovered.
- Base rules: an install or a push seen during a session closes the version it shipped. The next
  change opens a new version instead of joining one that has already been released.

## 2026-09-19 — v0.36.0

**The version is bumped once per session, before the first change, instead of on every edit.**

The base rules said the version was revved "as part of the change, not after," and every
`CHANGELOG.md` entry had to carry a version. Taken literally, every edit got its own bump: one
uninterrupted bug-fixing session revved the version seven times before anything was released.

Bumping at release time instead would not work, because a session never sees a release. Installs
run as a different user from the one doing the coding, or from someone else's clone, and an install
must never write back into the source tree, so there is nowhere a release could be recorded for the
session to read. Bumping before the first change means the number is already new by the time
anyone installs, whoever does it and wherever.

- New base rule: the version is bumped once per session, before the first change to the tree.
  Later changes in that session go under the same version. The number moves again only to raise
  its size (patch to minor, minor to major), never to add another step.
- Removed the base-rule lines requiring a version on every changelog entry and a bump as part of
  every change. The section that listed places to write now lists three.
## 2026-09-14 — v0.35.0

**Compaction fans out: one agent per group, and the groups are computed for it.**

Compaction was automated but not self-draining. The SessionStart nudge asked for
exactly one background compactor, and the compactor was defined to fold in one
cluster and stop — about nine notes on the store measured here. A busy session
writes several new notes, so the drain rate sat at or below the fill rate: a
store that fell behind never caught up. One project reached 227 uncompiled notes
against a threshold of 20, and the partitioning had to be done by hand — the
notes were split into 18 disjoint groups manually before any fan-out was
possible.

Hand-splitting was necessary because nothing else could do it. Each compactor
picked its own cluster out of `memory_list()`, so two started together would see
the same listing and converge on the same obvious cluster, writing two articles
about the same notes. That capped the system at one agent at a time.

- `compile.compaction_plan()` partitions the whole uncompiled backlog into
  disjoint groups — greedy clustering over the existing BM25 index, no LLM. Two
  properties make concurrent agents safe: no note is in two groups, and every
  note is in some group.
- Groups are addressed by **seed slug, not index**. The plan is recomputed from
  whatever is still uncompiled, so indices shift as agents retire notes; a seed
  does not. A seed that is no longer in the plan means that group is already
  compiled, and its agent is told to write nothing rather than take another
  group.
- Clusters too small to be a topic are pooled into `assorted` groups instead of
  being skipped. A note in no group can never be cited, never retires from the
  listing and never leaves the backlog — that is how a backlog acquires a floor
  it can never get under, which is the failure `COMPILABLE_TYPES` already
  documents.
- `CLUSTER_FLOOR` keeps a group a topic rather than "the dozen notes with the
  most words in common": a candidate must match the seed at 15% of the seed's
  own BM25 self-score, and recency weighting is switched off for the similarity
  query. Without it, groups were just the newest notes wearing a topic label.
- New `memory_compaction_plan` MCP tool and `ccmemory compile --plan`
  (`--seed`, `--group-size`).
- The SessionStart nudge and the `memory_list` in-band note now ask for one
  agent per group, `wave` at a time, and name the group seeds (capped at 24,
  then deferring to the plan tool so the nudge cannot grow without bound).
- `agents/memory-compactor.md` takes an assigned seed, fetches its own group,
  and compiles that group and nothing else — including the loose ones.
- New knobs: `CCMEMORY_COMPILE_GROUP_SIZE` (default 12, and the ceiling on how
  many memory bodies one subagent reads) and `CCMEMORY_COMPILE_WAVE` (default 6).

ccmemory 0.18.0 → 0.19.0. 126 tests pass.

## 2026-09-11 — v0.34.1

**A converged interactive run no longer leaves its session resident forever.**

Observed live: a run met its criteria at 11:39 and its Claude session was still
resident, idle at its prompt, at 18:16 — seven hours later and drifted to 510k
tokens, past a 500k cutoff. It was neither re-fed nor ended.

`keepgoing` returns 0 on legitimate completion, which permits the stop. That is
sufficient for headless `-p`, where the process exits on its own. It is not
sufficient for the interactive TUI: a permitted stop returns the session to its
prompt and leaves it running. The only thing that terminates a TUI is the
watcher in `run_session_interactive` seeing `<run-dir>/halt-<session_id>`, and
the completion path never wrote one.

What made it unrecoverable is the ordering. The completion check sits above the
cutoff gate, and the cutoff gate is the code that writes that sentinel. Once
`criteria-met` started matching, the only remaining route to a sentinel was
unreachable, so no amount of further token growth could end the session. The
`fired` entries piling up in `hook-events.log` came from `guard`, a separate
PostToolUse cutoff check that reports the crossing but cannot end anything —
which is why the cutoff looked like it was working and being ignored at once.

Both completion paths now write the sentinel before returning, via
`_signal_converged`, logging `converged` rather than `halt` so a finished run is
distinguishable from a cutoff relay in the event log. Completion still wins over
the cutoff; it simply now ends the session instead of only permitting it to end.

Two tests asserted the sentinel's *absence* on completion, using that as a proxy
for "no relay happened". They were encoding the defect. They now assert the
sentinel is present and that the logged event is `converged`, which is what
actually distinguishes a clean finish from a relay.

## 2026-09-10 — v0.34.0

**RULE EIGHTEEN: `.ccmemory` is lessons, not sessions.**

One project's memory directory had reached 2801 files and 44 MB. The census is
what makes the case: 1056 named `ccloop-<runid>-sess<N>-…` and 987 carrying a
`sess<N>` in the filename — the same files, mostly — against 76 `trap-`, 14
`feedback-` and 7 `technique-` entries. Roughly 38% of the store was a record
of which session did what, and 97 files were the durable material the store
exists for. Nothing was malformed; exactly one file of 2801 lacked frontmatter.
`memory_write` worked perfectly and was handed the wrong things.

The discriminator was already visible in the data and needs no judgment. A
durable memory is named for what it teaches and cites its session in the
description if at all — `trap-a-silent-instrument-and-a-clean-system-are-the-
same-observation`, described as "TRAP (sess571): …". A record is named for when
it happened or what to do next — `sole-survivor-sweep-queue-how-to-continue-it`,
described as "sess574: …". So the rule tests the NAME and never the body or the
description, which keeps session provenance legal where it belongs.

This was already stated, as a bullet inside RULE SEVEN saying `.ccmemory` is the
lessons. That bullet is the control group, and it lost 1056 to nothing. Promoting
it to its own heading is the same correction the rules file itself received when
sixty buried imperatives became sixteen named rules: a requirement written as a
clause inside an established structure gets ignored, and the identical
requirement given its own top-level step gets obeyed. RULE SEVEN keeps saying
what `.ccmemory` is; EIGHTEEN says what it is not.

A validation gate inside `memory_write` was considered and passed over. A regex
catches only the shapes someone thought to enumerate, and the failure here is a
habit rather than a typo.

## 2026-09-10 — v0.33.0

**ccproject's three awareness hooks are removed. Nothing runs automatically.**

The `.state/` ledger directory in one project had reached 810 files. Each was
`touched-<session-id>.json`, written by the PostToolUse hook to record which
source files a session edited, so the Stop hook could tell at the end whether a
subsystem doc had gone stale. Nothing ever deleted one — there was no retention
window and no cleanup path anywhere in the module. 141 KB of JSON occupying
3.3 MB of disk, since each ~170-byte file burns a 4 KB block. The directory was
not in the project's `.gitignore` either, so 810 session identifiers were
sitting in the tree as commit candidates.

The pile-up is what surfaced this, but it is not why the hooks are gone. The
ledger existed to feed the Stop hook, and the Stop hook did not work. It blocked
the session from ending until a subsystem doc was edited, and it could only
check *whether the doc file had been written* — not whether the edit said
anything true. A no-op write satisfied it. Worse, it demanded prose at the exact
moment a session is winding down and least able to write any. The record over
those 810 sessions: 189 were blocked at least once, and 32 exhausted the
three-block cap — blocked, refused, blocked, refused, blocked, then let through
anyway with no doc update. That is roughly 96 re-fed turns that bought nothing.

The SessionStart drift report went with it. Its output was injected into the
model's context, never shown to the user, and its signal was file mtime — which
a checkout or a reformat bumps across every source file at once, flagging
everything. An unreliable signal producing a vague suggestion, paid for on every
session start.

`awareness_hooks.py` is deleted along with its design doc. The three analysis
scripts stay; regenerate a structural map when you actually want one:

    python3 ~/.claude/skills/project-awareness/scripts/generate_structural_map.py <project>

Step 5 of ccproject's installer is now an unregister step rather than a register
step, because a box that installed an earlier version still has these hooks in
`~/.claude/settings.json` pointing at a script that no longer ships — left
alone, every edit would spawn a python3 that fails. It strips only hooks whose
command names `awareness_hooks.py`, drops an entry whole when that was its only
hook so no empty matcher stubs remain, and deletes the stale script from the
skill directory. Verified against a copy of a real settings.json carrying nine
unrelated ccloop and ccmemory hooks: three removed, nine untouched.

## 2026-09-10 — v0.32.0

**The installer turns off commit attribution, session link included.**

Left at their defaults, Claude Code appends two things to any commit message
it writes: a `Co-Authored-By: Claude …` trailer, and a `Claude-Session:
https://claude.ai/code/session_…` URL. The second one is the problem. It puts
a session identifier into git history, where it is permanent and travels to
whatever remote the repository pushes to, public ones included. The base rules
have forbidden Claude-authored attribution in commit messages for some time,
so on every box the harness default and the rules were pulling opposite ways,
silently, and the rules only won when a session happened to notice.

These are TWO independent controls, which is the part worth writing down:
turning off the co-author trailer does NOT turn off the session link. That was
measured, not assumed — with `includeCoAuthoredBy: false` alone, the harness
kept instructing sessions to append the `Claude-Session:` line. The session
link lives in `attribution.sessionUrl`, which defaults to true.

The `settings` step now seeds four keys instead of two: `includeCoAuthoredBy`
false, and `attribution.commit` / `attribution.pr` blank with
`attribution.sessionUrl` false. Note that `includeCoAuthoredBy` is the key
that works despite the schema marking it deprecated in favour of
`attribution` — CLI 2.1.267 rejects the shorter `coAuthoredBy` spelling that
various guides recommend as an unrecognized field, and the write fails
validation.

Seeding rules are unchanged: each key is written only when absent, and the
`attribution` object is filled in per sub-key rather than replaced, so a
commit trailer someone set deliberately survives. `tests/test_settings_step.sh`
covers the new keys, including a partial `attribution` object.

## 2026-09-10 — v0.31.0

**Two harness behaviours the base rules did not cover.**

An audit of the MXFS project's own CLAUDE.md found about 128 lines restating
rules the base file already carries, and two things it genuinely does not.
Both are properties of the harness rather than of any one project, so they
belong in the file that installs everywhere.

RULE SEVENTEEN — never run a command that can trigger a permission prompt.
The dangerous-`rm` check is shape-based: `rm -f $D/*` prompts because of how
it is written, not because of what it would delete, and an allowlist entry of
`Bash(rm:*)` does not suppress it. Under ccloop that prompt is not a pause,
it is a stall — the loop waits until a human happens to look at the terminal.
The rule asks for a fresh `mktemp -d` over cleaning a directory, for the
allowlist entry to be added before the command is run, and for the file tools
in place of shelling out.

RULE FOUR gains a bullet on what subagents can see: CLAUDE.md is read at
session start and `.claude/agents/*.md` is registered then, so a rule written
mid-session never reaches a delegated task. Measured 2026-08-15 — a subagent
making no tool calls quoted the file as of session start and nothing added
after it. Any rule a delegated task could violate has to be embedded verbatim
in the agent definition.

A third candidate, on batching independent tool calls into one response, was
rejected: RULE FOUR already establishes the request as the billing unit and
the delegate hook already enforces it, so the rule would have been paid on
every turn to repeat what the file says twice.

## v0.30.0

**The base rules are sixteen named rules now, not sixty bullets.**

The old file was nine headings — "Development Guidelines", "CODING STYLE",
"BEHAVIOR" — over about sixty unnumbered imperatives, and the user reported that
its rules were routinely ignored while another project's rules file was followed
without exception by every model tried. That file is longer (250 lines, 14
rules), so neither length nor rule count is the variable.

What differs is that each of its rules is a named, bounded unit. The same
project had already measured this one scale down, for text its engine feeds a
model at runtime: a requirement written as a clause inside an established
structure is ignored, and the identical requirement promoted to its own
top-level step is obeyed — proven twice in one day, against 498 prose
instructions that changed nothing. A bullet buried mid-list is that clause. A
heading is that step.

So the base rules are now `## RULE N — TITLE`, each followed by bullets: one
decision per bullet, plus the evidence or scope that makes the rule
reconstructible when it is half-remembered. Headings that hedged ("Guidelines",
"STYLE") are gone, and so is the escalating all-caps emphasis, which saturated
to the point of carrying no signal.

Content changes beyond the restructure:

- **Rules from another project's file that were never project-specific** — the
  no-self-authored-rules rule, inspect-with-the-right-tool, the four places to
  write, and the troubleshooting loop — now ship in the base.
- **A new rule forbidding any citation of these rules outside this file.** No
  rule number in a changelog entry, a design doc, a commit message or a comment;
  state the reason in that artifact's own terms. A citation points at a file the
  reader may not have, and it goes stale silently the moment a rule is reworded
  or renumbered — the same project has over a thousand such citations that now
  resolve to the wrong rule.
- **The underscore prohibition is scoped and given its origin.** It applies to
  names introduced into the project's own code and exempts what the model does
  not get to name — language-mandated, inherited, external, generated — while
  stating that matching surrounding style is not an exemption. It exists because
  the Python `_private` convention kept being applied in C++, where it is not a
  convention at all.
- **"Don't give up and offer alternatives" now has a stopping condition.** As
  written it had none, which rewards grinding and hides blockers. It keeps its
  teeth — no bailing after one failure, no menu of alternatives instead of a
  solution — and adds that a genuine blocker is named precisely, as a report.
- **The no-fake-work rule is split by what it governs.** Fabricated data,
  hardcoded fallbacks, unimplemented paths and stand-in troubleshooting
  functions are separate bullets, and the rule now says it governs what ships
  and what is claimed, not what is explained — read literally, the old "no
  examples" banned showing the user an example command.
- **"Never overrule the instrumentation" is no longer an absolute.** Instruments
  can be wrong, incomplete, or perturb what they measure. Evidence still
  outranks intuition, but a suspect instrument gets proven wrong rather than
  ignored.
- Dropped: the per-module `docs/*.md` maintenance rule, which the awareness
  system supersedes, and the `ask_*` budget rule.

Awareness deliberately stays out of the base rules: it only exists in a project
that has been bootstrapped, and a rule whose first step is checking whether its
subject exists is a lookup, not a rule. `ccproject` continues to append that
section outside the managed markers.

`install.sh` needs no change — it cats this file verbatim into the managed
region of the global `CLAUDE.md`.

Also adds `scripts/reflow_md_bullets.py`. Editing a rules file by
search-and-replace leaves bullets wrapped at whatever column the previous text
ended on; this rejoins and rewraps list items without touching headings or
prose.

## v0.28.0

**A safeguard-flag wedge now produces a different handoff instead of pointing
the next session at the transcript that caused it.**

ccloop already detected the wedge — it prints `API-error wedge (...) — ending
session`. What it did next was the problem: relay to a fresh session and hand it
the standard pointer at the previous transcript, which holds every tool call and
result that was in the flagged request. The "fresh" session re-imports the same
material and trips again. Detection without a different action.

Anthropic's server-side cyber classifier stepped up ~110x on 2026-08-22
(0.13 -> ~15 flags per 1k requests) and scores the WHOLE assembled request, not
any single message. Nothing in ccenv caused it; the flags predate the delegation
changes by 12 hours.

Two changes, both gated on `relay_reason["kind"] == "wedge"`:

- **`prior_session_block(wedged=True)`** replaces the read-the-transcript
  pointer with a notice that names the path but forbids reading it here, and
  instead instructs the session to dispatch a `miner` subagent to digest it —
  running on a different model, with the raw material landing in the subagent's
  context rather than the parent's. The dispatch prompt explicitly bans verbatim
  tool output, kernel logs and forensic dumps: a digest that pastes the raw
  material back in recreates the problem. This is on-subscription, unlike a
  headless `claude -p` summarizer.
- **`summarize(wedged=True)`** withholds the flagged session's last text turn,
  which is precisely the material that was in the flagged request.

Also: **`CCLOOP_WEDGE_RETRIES` now defaults to 0** — in-place `--resume` is off.
It was added in v0.25.0 on the theory that the flag was response-sampling noise
and a retry would usually pass. It is not: replaying the session replays the
same assembled request, and with retries on the user measured 16 flags in under
an hour, one flag becoming 2-4 dead sessions. The storm brake stays on.

ccloop 0.17.1 -> 0.18.0. 241 tests pass.

## v0.27.1

`CCLOOP_INTERACTIVE` is now cleared as well as set. `_session_env` builds from
`dict(os.environ)`, so a stray value in the wrapper's own environment would have
leaked into a **headless** session and sent it down the free-wait path — where an
allowed stop exits the process and loses the running task. The flag is ccloop's
to declare from the same boolean that chooses `-p` vs `begin`, never the ambient
environment's. ccloop 0.17.0 → 0.17.1. 237 tests pass.

## v0.27.0

**An interactive session with live background work is now allowed to simply
wait. No block, no re-feed, no sleep — zero requests.**

This is the fix v0.26.0 should have been. v0.26.0 made the Stop hook re-feed
*less often*; it never questioned why the hook was re-feeding at all.

The harness already implements the wanted behaviour: a background Bash task
re-invokes the model when it exits, and a subagent completion arrives as a
notification. A session that fires background work and ends its turn is
**correct**, and costs nothing while it waits.

`keepgoing` was blocking that unconditionally, on the reasoning in its own
docstring: "ccloop relays on session-end, so allowing the stop loses the running
task." That holds for headless `-p`, where an allowed stop exits the process.
It does **not** hold for the interactive TUI — the stop returns to the prompt,
the process stays alive, the watcher sees no halt file and no wall, and nothing
relays. The hook was applying a headless constraint to interactive sessions,
charging a request per cycle to re-feed a model whose only honest answer was
"still waiting". Observed: ~20 one-word turns across a ten-minute build.

- `runner._session_env` now exports **`CCLOOP_INTERACTIVE=1`** for TUI sessions.
- `keepgoing` returns 0 — allowing the stop — when that is set and live local
  background work exists. The session idles for free until the notification
  wakes it.
- Headless keeps the v0.26.0 behaviour (block, absorbing the wait by sleeping),
  because there a stop really does exit the process.
- The free-wait path is reachable only while a local process genuinely holds the
  task's output open, so an interactive session can never stop for good and
  stall the run.

Residual risk, stated plainly: if a completion notification never arrives, the
session idles until the user or the run's watchdog intervenes. That is strictly
better than burning the request pool on no-op turns.

ccloop 0.16.0 → 0.17.0. 235 tests pass.

## v0.26.0

**The Stop hook now absorbs the wait for background work instead of charging a
request per cycle.**

Observed live: a session fired a background build, ended its turn as v0.25.1
invited, and the wait gate blocked the stop — correctly. But `_emit_wait`
returned instantly, so the session was re-fed at once, emitted one word
("Waiting.", "Holding.", "Holding for the link stage."), and stopped again.
About twenty such turns over a ten-minute build. Twenty requests, no work.

The old blocking `until` loop that this whole design replaced cost **one**
request for the same wait, so the uncapped re-feed was strictly worse than what
it replaced. That is a regression introduced by v0.25.1's guidance, and it is
fixed here rather than by walking the guidance back.

- **`keepgoing` sleeps inside the hook** while background work is live,
  re-checking liveness every 5s. If the work finishes inside the budget it
  unblocks into a real turn ("Background work finished. Read its output and
  continue.") so the model's next request has the result in front of it.
- **`CCLOOP_WAIT_SLEEP`** (default 50) is the per-cycle budget; `0` restores the
  old immediate re-feed.
- **`install.py` registers the Stop hook with `timeout: 600`** (new
  `HOOK_TIMEOUTS` table) and treats a registration with the wrong timeout as
  stale, so upgrades self-heal. The default budget stays conservative — safe
  under Claude Code's 60s default even against a stale registration — because a
  hook killed mid-sleep emits nothing, the stop is not blocked, and the session
  ends at the cost of a full rebuild. On a current install `CCLOOP_WAIT_SLEEP=540`
  makes a ten-minute wait cost about two requests instead of twenty.
- The completion path deliberately does **not** bump the keepgoing counter: a
  wait is bounded by external work, not model pathology, and must not consume
  the `CCLOOP_MAX_CONTINUES` budget that exists to catch a spinning model.

ccloop 0.15.1 → 0.16.0. 232 tests pass.

## v0.25.2

**Corrects v0.25.1: "end the turn while background work runs" is only safe for
LOCALLY LIVE work, and rig work is not that.**

Observed within an hour of shipping v0.25.1 (mxfs sess395): the session
announced it was holding for a ~35-minute 32-node rig series, ended its turn as
the new rule invited, and was re-fed "continue" three times in a row.

The Stop gate was behaving correctly. `_pending_background_task_count` counts
only an `.output` file **held open by a live local process**; the session's
tasks dir had eight `.output` files and not one live writer, because the work
was running on 32 nodes over ssh. A local submitter that fires remote work and
returns leaves nothing for the gate to see. For this project that is not an
edge case — it is the normal shape of every long run.

GPT's review of the v0.25.1 draft listed this exact false negative ("a local
submitter exits after starting work in another process namespace, machine,
scheduler, or service"). It was under-weighted: verifying that the tasks-dir
glob resolves proved the path shape, not that rig work ever registers there.

Guidance corrected in the managed `CLAUDE.md` and in mxfs's `CLAUDE.md` +
`feedback-never-background-wait-poll` memory:

- lead with **find independent work** while it runs — needs no gate, and is
  almost always right;
- ending the turn is a narrow exception, valid only when `CCLOOP_RUN_ID` is set
  AND the pending task is locally live;
- **rig/ssh/nohup work explicitly does not qualify** — keep working, or block in
  the foreground with a derived timeout.

No code change; the hook and gate were both correct.

## v0.25.1

**The "wait in the foreground" rule was manufacturing the exact chains the
delegation hook refuses. Rule replaced, hook stops punishing waits.**

mxfs's `CLAUDE.md` carried a sess10/sess47 user correction: foreground
everything, and "if a run is longer than 10 min, split into per-iteration
foreground calls (~5 min each)". That instruction generates long runs of
consecutive blocking Bash calls — which is precisely the shape v0.23.0's
`delegate` hook refuses at 8. Sessions were observed firing a subagent and then
writing `until [ -f tasks/<id>.output ]` waiters to poll for it, paying
requests to wait for a notification already in flight, and getting refused for
it.

Both failures behind the original rule are fixed in code, verified on the live
run:

- orphaned `*.output` files no longer wedge the Stop gate —
  `keepgoing._pending_background_task_count` counts only files held open by a
  live process (procfs, mtime fallback);
- a session with live background work no longer stalls on the user — that gate
  emits `decision: block` ("Wait. Background command still running."), uncapped
  by `CCLOOP_MAX_CONTINUES`.

Changes:

- **`delegate` hook: blocking waits are neutral.** `until`/`while ... sleep`
  loops and reads of `tasks/*.output` neither advance nor reset the streak.
  Telling a session that already delegated to "hand this to a subagent" is
  worse than saying nothing, and a genuinely undelegatable wait (a long rig lap
  watched from the parent) must not accumulate toward a refusal.
- **ccenv `## Delegation` rewritten** — never poll, never block; after firing an
  Agent carry on with independent work; end the turn only when nothing else can
  proceed **and `CCLOOP_RUN_ID` is set**, because outside a loop run there is no
  Stop gate and ending the turn hands control back to the user. Nothing required
  may be in flight when a session ends, and a task exiting is not a task
  succeeding.

The `CCLOOP_RUN_ID` condition came out of a GPT review of the draft: the
original wording said "end the turn" unconditionally, which would have
reintroduced the exact sess10 stall in any non-ccloop session.

ccloop 0.15.0 → 0.15.1. 228 ccloop tests pass.

## v0.25.0

**API-error wedges recover by resuming the session, not rebuilding it — with a
brake so a recurring wedge cannot drain the request pool.**

A turn that aborts on a model-safeguard error (`[cyber]` and friends) commits a
synthetic error turn and then idles: no Stop event, so ccloop's `keepgoing`
re-feed never fires. The existing recovery was to relay into a fresh session,
which costs a full startup-context rebuild — ~65k tokens on a mature project —
and throws away the working context, in one observed case 210k tokens of it.

- **Tier 1, new: resume in place.** `claude --resume <session-id>` with
  `continue`, up to `CCLOOP_WEDGE_RETRIES` (default 2) per session number. Same
  session, context intact, one request instead of a 65k rebuild.
- **Tier 2: the previous fresh relay,** once the budget is spent.

The budget is bounded on purpose. The failure may be content-driven rather than
sampling noise — if the classifier is reacting to what is already in context, a
resume replays the same state and re-trips, and the fresh relay works precisely
*because* `resume.md` drops the offending raw output. Cheap tier first,
expensive tier as fallback.

- **New storm brake.** Consecutive wedges back off exponentially
  (`CCLOOP_WEDGE_BACKOFF`, 30s, doubling, capped by `CCLOOP_WEDGE_BACKOFF_MAX`)
  and abort the run at `CCLOOP_WEDGE_STORM_LIMIT` (default 5). The existing
  no-progress guard does not cover this: a wedged session produces assistant
  turns before wedging, so `stuck` never increments. Without the brake a wedge
  that reproduces immediately on a fresh session is an unbounded loop that
  rebuilds startup context every cycle.

`run_session_interactive` gained an optional `relay_reason` out-param carrying
`wedge` / `wall` / `halt`; the `(exit_code, relayed)` return contract is
unchanged.

ccloop 0.14.0 → 0.15.0. 225 ccloop tests pass, 112 ccmemory.

## v0.24.0

**Memory compaction is automated again — via a background subagent, not
`claude -p`.**

`ccmemory` v0.10.0 removed the automatic compaction path because it shelled out
to a headless `claude -p`, which Anthropic was moving onto a separate metered
credit pool. Nothing replaced the automation: what shipped instead was a
SessionStart nudge asking the session to run the `compile-memories` skill
itself. That ask never had a chance — it requires stopping the user's task to
read twenty memory bodies inline and synthesize an article.

The measurement, taken across every `.ccmemory` directory on the dev box:

| project | compiled articles |
|---|---:|
| `/src/mxfs` (runs unattended under ccloop) | 138 |
| the other 29 memory dirs, all interactive | 0 each |

Compaction only ever happened where nobody was waiting. This is the same
failure mode as the delegation rule in v0.23.0: discretionary maintenance
requested via prose loses to whatever the session is actually doing.

The fix makes compliance cheap rather than asking harder:

- **New `memory-compactor` agent** (ccenv `agents/`, installed to
  `~/.claude/agents/`) — sonnet, runs in the background, fetches everything it
  needs itself, and reads the memory bodies into its own context rather than
  the caller's. It inherits full tools, because compaction needs the ccmemory
  MCP tools and the `ccmemory` CLI has no read/write surface.
- **Both nudge sites now dispatch it** (`hooks.py` SessionStart and the
  `memory_list` note in `mcp_server.py`): "Do not stop what you are doing —
  make one background Agent call and carry on." One tool call instead of a
  stop-the-world synthesis.
- **New `CCMEMORY_COMPILE_COOLDOWN`** (default 900s, `compile.py`) — a compile
  pass on a large store may not push the backlog under the threshold, so
  backlog alone cannot gate the nudge or every concurrent session would
  dispatch a compactor for the same notes. `count_backlog` now also returns
  `since_compiled`.
- The `compile-memories` skill remains, documented as the fallback for when the
  agent is unavailable.

This does not reintroduce metered billing: a subagent spawned by the Agent tool
inside a live session bills the subscription, verified from transcripts —
it is not the Agent SDK / `claude -p` / GitHub Actions path that v0.10.0 was
written to avoid.

ccmemory 0.17.1 → 0.18.0. 112 tests pass.

## v0.23.0

**Sessions now delegate mechanical work instead of spending premium requests
on it — enforced, not suggested.**

The problem, measured over five audited loop sessions (721 requests,
`scripts/delegate_chain_distribution.py`): 65% of requests were purely
mechanical — grep/sed/ls sweeps, fleet ssh polls, harness runs, build+deploy,
JSONL parsing — 50% sat inside chains of >= 3 consecutive mechanical requests,
and the `Agent` tool was called **zero** times. A written rule telling sessions
to delegate had been in place for a week with no effect. Every behaviour change
that ever stuck in this tree was mechanical, so this one is too.

Three parts, all installed by `./install.sh`:

- **New `agents` install step** — seeds `~/.claude/agents/` with three generic
  sonnet workers available in every project: `grind` (multi-step shell work),
  `scout` (locate things, returns `file:line`), `miner` (parse bulk structured
  data). Each is instructed to return raw evidence with the exact commands run
  and pre-truncation totals, never a summary that hides its own truncation. A
  project's own `.claude/agents/` still wins; a hand-edited user file is left
  alone.
- **New ccloop `PreToolUse` hook (`ccloop delegate`, ccloop 0.14.0)** — tracks
  consecutive parent `Bash` calls with no `Read`/`Edit`/`Write`/`Agent`
  between them. At 3 it injects a non-blocking nudge naming the available
  subagents; inside a ccloop run only, at 8 it refuses the call. Subagent tool
  calls pass through untouched, gated on `agent_id` (the CLI's schema is
  explicit that `agent_type` is the wrong field — it is also present on the
  main thread of an `--agent` session). `CCLOOP_DELEGATE=off` disables it;
  `CCLOOP_DELEGATE_ADVISE` / `CCLOOP_DELEGATE_DENY` move the thresholds.
- **A `## Delegation` section in the managed `CLAUDE.md` region** — states the
  rule that actually matters (delegate chains, not calls) and removes the
  conflict that was blocking delegation: an `Agent` call is the sanctioned way
  to wait, and the standing prohibition on backgrounding + polling does not
  apply to it.

Why 3-and-8 rather than a single hard threshold: a denied call has already
cost its request, so denying at position N and forcing an `Agent` call saves
`max(0, L - (N+1))` on a chain of length L and *loses* when the chain would
have ended on its own. Advice is free — it rides on a call that runs anyway —
so advice goes early and refusal goes late, where the measured chain
distribution is fat-tailed (95 chains, but 6 of length 11-38 carrying 166
requests). The streak resets after a refusal, so one chain earns one refusal
and never a refusal loop.

Also in this release:

- `docs/context-economics.md` — how quota is actually metered (a separate
  weekly Fable bucket the statusline cannot see; cost weighted by context
  size, not flat per request), why lowering ccloop's `--cutoff` is settled as
  a permanent no, and the measured attribution of session startup context.
- `scripts/startup_context_audit.py` and `scripts/delegate_chain_distribution.py`.

## v0.22.0

**New `settings` install step: the harness no longer swaps models out from
under a session on a fresh box.**

Claude Code has two paths that change the model mid-session. The *refusal
fallback* re-runs a turn on a different model when the selected one refuses,
and the flag-driven switch does the same on a model flag. Both are silent: the
session you started is not the session you are talking to, and nothing in the
transcript says so. Every new box had to be hand-fixed after install.

`install_ccenv_settings()` now runs right after the base `CLAUDE.md` is
assembled and seeds `~/.claude/settings.json`:

- `env.CLAUDE_CODE_DISABLE_REFUSAL_FALLBACK = "1"` — the env block is what
  Claude Code applies to *every* session regardless of how it was launched.
- `switchModelsOnFlag = false` — belt and braces. If the env var ever fails to
  propagate (a launcher that scrubs env, a context that doesn't inherit the
  shell), this still blocks the switch, at the cost of a dialog.

**Seeded, not owned.** A key already present in `settings.json` is the user's
deliberate choice and is left exactly as it is, whatever its value — the run
reports `already set, left alone: <key>=<value>` and does not rewrite the
file at all when both keys exist. Only a missing key is written. Everything
else in the file survives, including the hook registrations written by the
component steps that run afterwards.

Skippable like any other core component (`--skip settings` / `--only
settings`). Tests: `tests/test_settings_step.sh` lifts the function out of
`install.sh` by name and runs it against throwaway `/tmp` HOME fixtures — 19
assertions, no installer side effects.

## v0.21.0

**The handoff document is gone. Sessions are pointed at the previous session's
transcript instead.**

v0.20.0 added a session-maintained handoff document under `<project>/.ccloop/`,
and every session's prompt opened by instructing it to keep that file current
*as it worked* — "rewrite the whole file whenever your understanding changes". That
is a continuous write tax, paid in output tokens, on every session of every
run, to produce from memory a worse copy of a document Claude Code was already
writing to disk for free: the session transcript.

The transcript is strictly better on every axis that mattered:

| | handoff document | transcript |
|---|---|---|
| cost to produce | rewritten by the model, repeatedly, all run | free — the harness writes it |
| can go stale | yes, silently (0.20.0 needed mtime checks and a STALE marker) | no — it *is* the session |
| completeness | whatever the model remembered to write | every prompt, tool call, result and reply |
| survives a crash | only what was flushed before the crash | same, and it is written continuously |

So the wrapper's job is to name the file, and the session's job is to read it.
Each prompt now opens with the previous session's transcript path, its size,
its line count, and a suggested `Read` offset near the tail (reading a
multi-megabyte JSONL from line 1 is how you spend the context you were just
handed), plus a `grep` example for going deeper. It states plainly that no
handoff document, state file, or parting summary is wanted.

**The pointer is deterministic, in two tiers** (`runner.prior_session_block`):

1. `sessions.log` holds this run's session-ids in order, so the last one whose
   transcript is still on disk is exactly the session that just ended. Walked
   backwards, so a missing transcript falls through instead of blanking the
   block.
2. Session 1 has no predecessor in the run, so it falls back to the newest
   non-empty transcript in `~/.claude/projects/<cwd-slug>/`, excluding this
   run's own ids — the session you were in when you set the run up. It is
   labelled as background, not as instructions.

Neither tier finding a file omits the block entirely. A session told to read a
path that does not exist burns a tool call and learns to distrust the preamble.

This also resolves a contradiction shipped in 0.20.0: the relay `WRAP_UP`
message told the session "no need to write any handoff document" at the exact
moment the preamble was telling it to maintain one.

Removed: `handoff.py`, `CCLOOP_HANDOFF_FILE`, `CCLOOP_HANDOFF_MAX_BYTES`, the
freshness/STALE machinery, and the `## Handoff from the previous session`
resume section. Any such file left in a project's `.ccloop/` is now inert —
nothing reads it, and its name appears nowhere in this tree, so no session can
read the name and go looking for the file. Delete it or keep it as personal
notes. With the
handoff tier gone, `## Last text from previous session` is unconditional again
(it was suppressed when a fresh handoff existed).

New: `transcript.project_dir`, `transcript.latest_transcript`,
`transcript.line_count`. `summarize.summarize` drops its `run_dir` and
`session_started` parameters, which existed only to feed the handoff tier.

## v0.20.1

**`--version` lied in two components, and the test that covered it could not
have noticed.**

`__version__` was a hardcoded string in each package's `__init__.py` while
`pyproject.toml` carried the real number. Both drifted two minor versions:

| | `--version` printed | installed dist |
|---|---|---|
| ccloop | 0.10.1 | 0.12.0 |
| ccmemory | 0.15.0 | 0.17.0 |

The drift predates v0.20.0 — both were already one release stale before that
bump made it two. It surfaced while verifying an install, which is the worst
moment for a version command to be wrong: a stale number reads as "the install
did not take", and sends you debugging an install that already succeeded.

`__version__` now derives from `importlib.metadata.version()` in ccloop,
ccmemory and ccenvmcp, falling back to `0+unknown` when running from a source
checkout with no installed distribution. Deleting the second source of truth is
the fix; remembering to bump both places is not — that is what failed twice.

ccenvmcp had not drifted (it has only ever been 0.1.0) but got the same
treatment: the defect is the duplicated source, not the number in it.
`importlib.metadata` is stdlib from 3.8, so this holds under ccenvmcp's 3.9
floor and adds no dependency.

Note that `--version` now reports what is **installed**, not what is in the
source tree — the two differ until you reinstall, and installed is the one you
want when you are verifying a deploy.

The old ccloop test imported `__version__` and asserted it appeared in the
command's output, which passes no matter how far the constant has drifted.
Replaced in all three components with tests that pin the actual property:
`__init__.py` must not hardcode a version, and `__version__` must equal the
installed distribution's.

## v0.20.0

**ccloop: the resume document spent 83% of its tokens on scraped session
exhaust, and had nothing at all to hand off when a session crashed.**

Measured across mxfs's run history, a resume ran ~1,900–2,100 tokens:
`Last 20 bash commands` cost 465–803 (a third of the document, for 20 commands
clipped to 160 chars), and `Last text from previous session` hit its 4,000-char
cap on essentially every session — meaning it was never a summary, just
whatever fell in the last 4k chars of assistant output, usually tool-result
commentary. `Files written or edited` cost ~40 tokens, 2%.

- **`Last 20 bash commands` removed.** Nothing downstream used it; the
  transcript path is in the document for anyone who wants detail.
- **New handoff tier.** The session maintains a handoff document under
  `<project>/.ccloop/` as it works, and ccloop concatenates it. (Reverted in
  v0.21.0; the filename is not repeated here, so nothing goes looking for it.) Its own account of where it got to
  beats anything a scraper can reconstruct — and because it is on disk *before*
  the session stops, it survives the case a scraper cannot: a session that dies
  with zero assistant turns now still hands off what it wrote along the way.
- **Freshness is checked, not assumed.** `state.py` already recorded why the
  forward-looking half became a computed hook: "a document the outgoing model
  has to remember to update eventually stops being updated, and a stale one is
  worse than none". That held up on inspection — mxfs's hand-maintained
  `state.md` had gone 7 days without a write across 36 ccloop runs while the
  `state.sh` beside it ran fresh every session. So a handoff whose mtime
  predates the session that just ended is rendered under an explicit STALE
  marker naming its age, and does **not** suppress the scraped fallback. A
  stale handoff is byte-identical to a fresh one; only the mtime separates
  them, and the reader must be told which it is.
- **`Last text from previous session` is now the fallback**, used whenever
  there is no fresh handoff. It is not dropped: it is the only thing that works
  when a session crashes without writing one.
- **`Files written or edited` kept**, and capped at 60 (`transcript.py`). It
  was the only unbounded scraper — `bash_commands` caps at 20×160 and
  `last_text` at 4,000 chars — so a session touching a thousand files put all
  thousand into every later prompt of the run.

Measured on a real mxfs transcript, against the 2,074-token resume ccloop
actually produced for it:

| | tokens | saving |
|---|---|---|
| before | 2,074 | — |
| after, no handoff file | 1,284 | 38% |
| after, fresh handoff | 396 | 80% |

Config: `CCLOOP_HANDOFF_FILE` relocates the file, `CCLOOP_HANDOFF_MAX_BYTES`
(default 6000) caps what is embedded — truncation is marked in-band, as with
the state hook. No handoff file means no section and the previous behavior
minus the bash block, so this costs nothing to a project that ignores it.

Note for anyone reading the original proposal: there is no "cutoff hook" that
generates the resume. `summarize()` runs in the runner after a session exits
(`runner.py`), and the relay is event-driven on the wall event — the token
cutoff is only an early-relay knob.

## v0.19.0

**ccmemory: `memory_list` could not bind its own budget, and `reference`
memories could never be retired from it.**

Measured on the mxfs store (1,848 memories): `memory_list` shipped ~14.9k
tokens against a 6,000-token budget while reporting 10,490, and the listing
contained **zero** project notes and **zero** compiled articles — 180 entries,
all `reference`/`feedback`/`user`. As the mandatory first call of every
session, that cost was paid before the user's first message, and again on
every ccloop relay, to deliver nothing current.

Four interacting defects:

- `Store.list_all` seeded `spent` with the entire always-listed set and then
  trimmed only the remainder. Once those types alone exceeded the budget the
  trim loop broke on the first project note, so the budget both failed to cap
  the payload and starved every other tier. The budget is now spent across
  three tiers with cumulative caps (`LIST_TIER_SHARES`) and **every** tier is
  trimmable, including the first.
- `reference` was in `ALWAYS_LIST_TYPES` — exempt from folding — while
  `compile._select` would only ingest `type='project'`. Nothing in the system
  could retire a reference memory at any point, ever; mxfs had accumulated 160.
  `reference` is now foldable and compilable. It remains fully reachable via
  `memory_search`/`memory_get`, which is what durable facts are suited to.
- `compiled-` articles competed with raw notes on mtime alone, so 2 of mxfs's
  132 articles made the listing: 1,494 notes were folded away in favour of
  articles that were then withheld, and the session saw neither. Articles now
  hold their own budget tier (45 listed on mxfs).
- `_entry_tokens` modelled `name + description + 30` while the server shipped
  `json.dumps(indent=2)`, under-counting the real payload by 1.42x, and
  `memory_stats.list_tokens_actual` inherited the error. The estimator now
  models the wire format, the listing serializes compactly with `age_days`
  rounded to 1 decimal, and the note/counts envelope is budgeted
  (`LIST_ENVELOPE_TOKENS`) instead of shipping unmodelled.

Also: `count_backlog` counted every type while only `project` was actionable,
so mxfs carried a backlog floor of 144 against a threshold of 20 — the
compaction nudge fired every session and no amount of compacting could silence
it. It now counts only `COMPILABLE_TYPES`, which is asserted complementary to
`ALWAYS_LIST_TYPES` so the two cannot drift apart again.

New count `load_bearing_withheld` reports `user`/`feedback` memories that did
not fit even in the first tier — the one loss `memory_search` cannot recover,
since a behavioral correction has no topic to search for.

Measured after, same stores, full serialized payload against a 6,000 budget:

| store | before | after |
|---|---|---|
| mxfs (1,848) | 180 shown, ~14.9k tok, 0 project, 0 articles | 90 shown, 5,935 tok, 45 articles |
| wowbot (142) | 77 shown, ~5.9k tok | 87 shown, 5,886 tok |
| ccenv (28) | 28 shown, ~2.0k tok | 28 shown, 1,792 tok |

Existing stores need one compaction pass to fully benefit: `reference` notes
have never been compile candidates, so they are uncited until a pass folds
them. mxfs's backlog reads 167 actionable (was 186 counted / 42 actionable).

## v0.18.1

**Bundled temp-file rule: split on kind, not on predicted lifetime.**

v0.13.3 phrased the rule as "anything that might be used again goes in
`tests/`, truly temporary files go in /tmp". That put the decision on a
judgment call the model reliably got wrong — every script arrived with a story
about why *this* one was throwaway, and it went to /tmp, which is wiped on
reboot.

The rule no longer asks for that prediction. Scripts are categorically not temp
files: test harnesses, debug probes and repro cases go in the project's
`tests/`; utilities and ops helpers go in `tools/` or `scripts/`. /tmp is for
*data* only — scratch output, downloaded blobs, throwaway fixtures, intermediate
dumps.

Edited in `/src/ccenv/CLAUDE.md`, the verbatim source of the `[CCENV MANAGED]`
region, and mirrored into the installed `~/.claude/CLAUDE.md` so it takes effect
before the next install run.

## v0.18.0

**ccmemory: `memory_list` is bounded, and compaction finally reduces
something.**

`memory_list()` is the mandatory first call of every session and had no cap.
Measured on a 1,695-memory store: **≈171,000 tokens — 85.6% of a 200k context
window** — spent before the user's first message, and again on every ccloop
relay.

Compaction was making it worse, not better. That store had 120 `compiled-*`
articles citing 1,144 of its 1,575 raw memories, and listed every one of them
anyway: compiled articles are additive by design, so 120 passes added 120
entries and retired zero. The retirement record already existed and went
unread — each pass wikilinks its inputs, and those links are recorded in
`mem_edges`.

`memory_list` now omits raw memories already cited by a compiled article, drops
the unusable `path` field (43% of the payload), and fills a token budget
newest-first. `user`/`feedback`/`reference` and untyped memories are never
folded and never trimmed. Truncation is never silent: the response carries
explicit `total`/`shown`/`folded`/`withheld` counts plus a `note` saying what
was withheld and how to reach it — and, when the backlog is over threshold, the
compaction directive itself, in-band where the model must read it.

Net: **1,695 entries / 171,101 tokens → 123 entries / 5,961 tokens**, all 90
load-bearing memories retained. No memory file is created, modified, moved or
deleted; folded memories stay fully searchable.

Also: `count_backlog` counted raw memories newer than the newest compiled
article, reporting 249 where 432 had never been cited — 183 invisible to the
nudge forever. It now counts citations.

ccmemory 0.15.0 → 0.16.0. See `ccmemory/docs/list-budget.md`.

## v0.17.0

**ccloop generates the forward-looking half of a handoff too: an optional
project state hook injects current project state into every session's
prompt.**

Everything `summarize.py` puts in `resume.md` is backward-looking, and five
of its six sections are derived from the previous session's transcript:
original task, previous-session metadata, files edited, last 20 bash
commands, last text turn, continue. Nothing in it describes what the project
looks like *now* — not a defect ledger, not a board, not a version. So a
fresh session's entire answer to "what should I work on" was *here is what
the last session was doing, continue it*.

The intended fix was a hand-maintained state document referenced from the
task text. That doesn't hold: a document the outgoing model has to remember
to update eventually isn't updated, and a stale one is worse than none. One
observed run's state document froze at v0.11.302 while the tree ran on to
v0.11.397 — every session after that was steered by a month-old snapshot.

ccloop now generates the forward half the same way it already generates the
backward half:

- Drop an executable at `<project>/.ccloop/state.sh` (override with
  `CCLOOP_STATE_HOOK`). ccloop runs it at the start of **every** session —
  including session 1 of a run and every launch retry — and appends its
  stdout as a `## Current project state` section, explicitly marked as
  superseding the backward-looking digest above it.
- The hook runs with cwd = project root and gets `CCLOOP_RUN_ID`,
  `CCLOOP_RUN_DIR`, `CCLOOP_SESSION_NUM` and `CCLOOP_PROJECT_ROOT`.
- No hook means no section and a byte-identical prompt — nothing changes for
  projects that don't opt in.
- Runs at prompt-build time, not at summarize time, so the block is computed
  seconds before the session reads it and can never be a stale leftover.
  `summarize.py` stays a pure transcript transform.
- A broken hook can never stop a run. Not-executable, nonzero exit, timeout
  and empty output each render into the block (visible in the session
  transcript) and log one warning to ccloop's stderr; a nonzero exit still
  keeps whatever stdout it produced, flagged as possibly incomplete.
- Output past `CCLOOP_STATE_HOOK_MAX_BYTES` (8000) is truncated with a
  visible marker naming the knob — a silent cap reads as "that's the whole
  ledger" when it isn't. Timeout is `CCLOOP_STATE_HOOK_TIMEOUT` (30s).
- `tests/render_prompt_preview.py` prints the exact prompt a session would
  receive, so a hook can be checked without spending a session.

ccloop 0.10.1 → 0.11.0.

## v0.16.0

**install.sh removes retired-component residue by itself; the
uninstall-everything-then-install upgrade dance is no longer needed.**

ccprospect, ccinsight and ccteam were retired in v0.13.0, but retiring them
only stopped new installs — a box set up before that release still carries
their MCP registrations, hooks, skills and pip dists, and nothing in the
install path cleaned any of it up. The workaround was to run the full
uninstaller before every install, tearing down a working box to fix residue
that usually is not there.

install.sh now detects it and scopes the fix:

- `retired_residue()` checks four independent signals per retired component —
  console script in the `--user` bin, hook entry in `settings.json`, MCP
  registration in `~/.claude.json` (user scope and per project), and a
  `dist-info` in the `--user` site. They rot independently, so one signal is
  not enough.
- When something is found, `run_retired_cleanup()` runs `./uninstall.sh` with
  one `--only <comp>` per detected component. The scope is the safety
  property: a component ccenv currently ships can never be handed to the
  uninstaller.
- Project state dirs (`.ccprospect/`, `.ccinsight/`, `.ccteam/`) are kept
  unless `--purge-retired-state` is passed. An upgrade does not delete user
  data as a side effect.
- Runs before the `[CCENV MANAGED]` CLAUDE.md region is reassembled, since the
  uninstaller strips the retired components' own sections.
- A clean box does zero work.

New flags: `--check-retired` (report and exit, changing nothing — the
standalone answer to "do I need to run the uninstaller?"),
`--no-retired-cleanup`, `--purge-retired-state`.

`tests/test_retired_detection.sh`: 17 assertions over throwaway /tmp HOME
fixtures. The cleanup path is exercised against a fake `uninstall.sh` that
records its argv, so the suite can never remove anything from the box it runs
on. Verified read-only against both live boxes here: no residue on either.

## v0.15.0

**ccmemory 0.15.0: the settle stall announces itself before it is felt.**
v0.14.0 printed its notice from inside the stalling hook, where nothing could
show it — a launch with `CCMEMORY_MCP_SETTLE_SECONDS=10` simply froze for ten
seconds with no explanation.

A hook cannot describe its own stall: stdout is read only after the process
exits, hook stderr is never rendered anywhere in the UI (it goes to the
transcript JSONL alone), and a `/dev/tty` write is overdrawn by the TUI
repaint. Verified in a live transcript — `durationMs: 10246`, stderr
recorded, nothing on screen and nothing under ctrl+o. The stalling hook is
now silent; `systemMessage` from the notice hook is the only announcement.

The notice is now its own SessionStart hook — `ccmemory hook notice` — which
emits `systemMessage` and returns immediately while `ccmemory hook session`
sleeps. Silent whenever no stall is planned. Requires a reinstall: the entry
is new in `~/.claude/settings.json`.

Verified on 2.1.220 with a 10s stall: Claude Code runs both SessionStart
entries in parallel and flushes each `systemMessage` on its own hook's
completion — `notice` returned in 416 ms, `session` in 10132 ms, so the pane
showed `SessionStart:startup says: ccmemory: holding session start 10s …`
about 0.4s in, ahead of the wait it describes.

## v0.14.0

**ccmemory 0.14.0: opt-in MCP settle stall at SessionStart.**
`CCMEMORY_MCP_SETTLE_SECONDS=12` makes the SessionStart hook announce
`[ccmemory] waiting 12s for MCPs to settle…` and hold Claude Code that long
before returning, giving background MCP connects time to land before turn 1.

Unset by default, which is the point. The stall is a blind wall-clock wait —
no hook can gate on MCP status (SessionStart completes before the `init`
event that reports `mcp_servers`; no post-connect hook phase exists;
`alwaysLoad`, removed in v0.13.2, was a deadline that proceeds anyway). It
buys a probability while charging every fresh session on the box, so the
operator opts in per box rather than the bundle deciding for them.

Stalls only on `startup`/`resume`; `compact`/`clear` reuse the live process
and never wait. Unparseable or non-positive values are no-ops. See
`ccmemory/docs/mcp-settle.md`.

## v0.13.3

**Bundled temp-file rule rewritten: test scripts and debug harnesses go in the
project's `tests/` directory, not /tmp.** The old rule sent every test script
to /tmp, which is wiped on reboot — sessions kept reporting the scripts lost
and rebuilding them. /tmp remains the place only for genuinely one-shot files
that will never be used again.

The installed `~/.claude/CLAUDE.md` was already edited in place, but the
managed block is reassembled from the bundled `CLAUDE.md` on every install
(`assemble_ccenv_base_claude_md`), so without this source change the next
install run would have reverted the edit.

## v0.13.2

**`alwaysLoad` is removed.** `install.sh` set it on ccmemory from v0.6.0; it now
strips the field instead. `strip_always_load()` replaces `enable_always_load()`
and must actively rewrite the entry, not merely stop setting it — every box
installed since v0.6.0 already carries `"alwaysLoad": true` in `~/.claude.json`,
so dropping the call alone would have healed nothing.

Two independent reasons:

**It was never a barrier.** Decompiled from 2.1.219, the flag splits servers
into two tiers launched in one `Promise.all`; the flagged tier gets a shared
5000 ms deadline and on expiry Claude Code starts the session anyway
(`... not ready after 5000ms — proceeding; background connection continues`).
It never guaranteed the tools were registered, which was the entire point of
setting it. This was already known and recorded — it was not acted on.

**On non-Anthropic models it removed the tools entirely.** Measured on a box
running Claude Code against `google/gemma-4-26B-A4B-it` via an
OpenAI-compatible proxy, over 172 sessions and three weeks:

- ccmemory (`alwaysLoad: true`) — **0** successful `memory_list` calls, ever;
  122 transcripts carrying `No such tool available: mcp__ccmemory__memory_list`
- ccusage (same bundle, same installer, same box, flag unset) — used in 16
  sessions, **0** rejections
- broker / journal / scheduler / searxng (flag unset) — 353-495 calls each

The tools were not deferred behind `ToolSearch`; no deferred-tool reminder ever
named them. They were absent from the tool surface while the server itself was
healthy — `claude mcp list` showed ✔ Connected and the handshake measured
0.18 s. The SessionStart hook fired normally, which is why the model knew the
tool's name from the injected protocol text and called a tool it had never been
offered.

Upside: a best-effort 5 s wait that guarantees nothing. Downside: total tool
loss on a whole class of setup. Nothing replaces it at the installer level —
ccmemory's `SESSION_PROTOCOL` already handles an absent tool by stopping and
telling the user, and a project needing the tools at turn 1 should assert that
in its own startup steps where it can be checked and reported.

## v0.13.1

ccmemory v0.13.1: the "what to do when `memory_list` is unavailable" guidance
added in v0.13.0 told the model to call `ToolSearch` — a tool that only exists
when the harness has tool-search enabled, and so is frequently absent itself.
A model that correctly detected the missing `memory_list` then dead-ended
hunting for the tool with which to find a tool; one observed session spent a
turn running `bash` with its own reasoning pasted in as comments.

The step is now explicitly conditional, its absence is called out as normal
with an instruction to skip rather than search, shell hunting for MCP tools is
forbidden outright, and the terminal stop-and-tell-the-user state is reachable
from either branch.

## v0.13.0

**Breaking: three components leave the bundle.** `ccprospect` and `ccinsight`
are retired; `ccteam` moves to its own repository. `install.sh` no longer
builds, registers or hooks any of them.

Taken out of `install.sh`: the three component blocks, their entries in
`CORE_SUBDIRS`, `ccteam`'s `SessionStart` registration and NATS warning, the
`ccenvmcp` install gate (now `ccmemory || ccusage`), and the console-script
verify loop. 1108 -> 991 lines.

**`uninstall.sh` deliberately keeps all three.** An install only ever adds —
it cannot remove a hook, MCP registration, skill or state directory for a
component the bundle no longer knows about. Upgrading in place would leave
ccprospect/ccinsight/ccteam fully wired into every session, hooks firing,
against binaries that are still installed and so fail silently rather than
loudly. The upgrade path is therefore uninstall-then-install, run from the NEW
checkout:

    git pull && ./uninstall.sh && ./install.sh

Documented in README's new Upgrading section. A component removed from
`install.sh` must never be mirrored out of `uninstall.sh`.

**Fixed: `uninstall.sh` truncated its own documentation.** `docs/uninstall.md`
quotes both opening integration markers inside a ``` fence to show what they
look like. The stripper matched the first one, found no closing marker, and
applied its remove-to-EOF rule — deleting 52 of 112 lines. Two guards:

- Markers inside a fenced code block are documentation and are ignored. (Both
  `SKILL.md`s quote them the same way.)
- An opening marker with no close now leaves the file **untouched** and warns.
  The extent of such a block is unknowable; guessing at it is how a cleanup
  script destroys a file it was only supposed to trim.

Also in `install.sh`: comments that described ccteam's claim-before-edit as an
`alwaysLoad` justification, and ccinsight's sibling-library import convention,
are gone. `heal_stale_compiled_exts` stays — the hazard is the shared
`--user` site, which did not leave with ccteam.

## v0.12.1

Three `uninstall.sh` fixes found by running it for real, twice.

**The backup could hold the intermediate state, not the original.**
`backup_file()` copied unconditionally, so a file rewritten more than once in
a single run ended up with a "backup" of a partially-uninstalled state. Seen
on `~/.claude/CLAUDE.md`: the ccproject step strips the `[AWARENESS PROTOCOL]`
section, the global step then strips the `[CCENV MANAGED]` region, and the
second `backup_file` overwrote the first — leaving a backup with no awareness
section in it. (`~/.claude.json` and `settings.json` have the same shape,
touched once per component.) `backup_file()` is now a no-op once the backup
exists, so `<file>.uninstall-bak.<stamp>` is always the pre-uninstall state.
The now-redundant `backup_claude_json_once` helper is gone.

**Every idempotent re-run littered `$HOME` with identical backups.** The
backup fired on the ATTEMPT to modify a file, not on an actual change, so a
second full run — which correctly no-ops everything — still produced fresh
copies of `settings.json`, `~/.claude.json` and `.bashrc`. The shell callers
already grep-gate before backing up (which is why `CLAUDE.md` was exempt);
the three Python writers now call `bak()` themselves immediately before
`os.replace`, where the decision to write has actually been made. A no-op run
now writes nothing at all.

**`~/.claude/hooks/` was left behind empty** after `check_sync_status.sh` came
out. gitsync now `rmdir`s it — which fails harmlessly, by design, if anything
else put a hook there.

## v0.12.0

`uninstall.sh` — the exact inverse of `install.sh`. Until now ccenv could
only be added to a machine; backing it out meant hand-editing four JSON
files, hunting skill directories, and remembering which `pip` dists exist.

For each component in scope it removes the pip distribution, its hook
entries in `~/.claude/settings.json`, its user-scope MCP registration in
`~/.claude.json`, its skill directory, its managed region in
`~/.claude/CLAUDE.md`, and its per-project state.

Same component vocabulary and `--only` / `--skip` flags as `install.sh`:
`ccproject gitsync ccmemory ccprospect ccinsight ccusage ccloop ccteam
ccenvmcp`.

Three things it does that a naive script would get wrong:

- **Hook removal matches on the EXECUTABLE, not a substring.** The first
  token of the command must be the component's console script (for
  ccproject, `awareness_hooks.py` must be the script argument). A foreign
  hook that merely mentions the word is never touched, and when one of ours
  shares a settings entry with a foreign hook, only our hook object is
  dropped.
- **Injected project blocks are found without a filesystem scan.**
  `prospect-integrate` / `ccinsight-integrate` land marker-fenced blocks in
  arbitrary project files (a CLAUDE.md, a ccloop criteria file, a custom
  loop's constitution fragment). Candidates come from `~/.claude.json`'s
  `projects` map — the bounded, authoritative list of directories a session
  ever ran in — searched at depth <= 2 for markdown, plus the exact
  `binding_file` each `integration.json` recorded, which may sit deeper.
  `--project DIR` adds a repo that was integrated but never opened here.
- **Nothing is deleted without a copy first.** Rewritten files are copied to
  `<file>.uninstall-bak.<stamp>`; every per-project state directory is
  tarred into `~/ccenv-uninstall-<stamp>/` before removal.

Project-data policy: `.ccprospect/`, `.ccinsight/` and `.ccteam/` are
archived then deleted (`--keep-project-data` opts out). `.ccmemory/` is
NEVER touched — it is committed repo content that travels with the repo.
`.ccloop/` run state is left in place and merely listed.

`ccenvmcp`, the shared shim every other component imports, is uninstalled
last and only once no dependent dist remains.

Also: `--dry-run` prints every action and changes nothing, a confirmation
prompt guards the project-level work (`-y` to skip), the global artifacts
(the `[CCENV MANAGED]` CLAUDE.md region, `~/.config/ccenv`, the shell
exports) come out only on a fully unscoped run, and the `# [ccenv]`
`~/.local/bin` PATH guard is kept by default since unrelated `pip --user`
tools depend on it (`--remove-path` drops it).

## v0.11.1

ccloop v0.10.1: the interactive relay now terminates the session's whole
process tree, fixing `claude` processes that accumulated one per relay.

Observed in production under one `ccloop --resume-run`: four live `claude
... begin` processes for sessions 10, 11, 12 and 13 — elapsed 3h17m, 2h50m,
1h21m and 47m — i.e. every session the run had ever relayed was still
running, all pointed at the same run state.

Cause: `CCLOOP_CLAUDE_BIN` is commonly a shell wrapper that exports env (base
URL, model, token budget) and then runs `claude "$@"`, so the PID ccloop
tracks is bash, not claude. The relay's `proc.terminate()` went to bash, and
a non-interactive bash does not forward SIGTERM to the foreground job it is
waiting on — bash exited, and claude was reparented to systemd and left
running forever. Runs that invoke `claude` directly were never affected,
which is why this survived the earlier orphan fix (v0.6.1's
`PR_SET_PDEATHSIG`, which likewise only protects the *tracked* child).

Fix: on relay, `run_session_interactive` snapshots the child's descendants
from `/proc` *before* signalling — a wrapper's worker stops being a
descendant the moment the wrapper dies — then escalates SIGTERM → SIGKILL
across the whole tree, deepest-first. Each PID is pinned to its `/proc` start
time, so a recycled PID can never be signalled. The headless path already
covered this via `start_new_session=True` + `killpg`; the interactive path
can't use that without costing the TUI its controlling terminal.

Also fixes a pre-existing flake in the PDEATHSIG regression test: the autouse
`no_sleep` fixture made its counted retry loop wait no wall-clock time at
all, and it read `/proc/<pid>` existence as liveness when an unreaped zombie
still has an entry.

## v0.11.0

ccmemory v0.13.0: the SessionStart protocol now handles `memory_list` being
**unavailable**, not just present-and-working.

MCP servers connect in the background as a session starts, so ccmemory's
tools may not be registered by turn 1. Claude Code offers no mechanical gate
for this — verified against 2.1.219: SessionStart hooks complete *before* the
`init` event that reports MCP status (so a hook cannot observe it), and
`alwaysLoad:true` is a timeout rather than a barrier — its tier waits
`MCP_CONNECT_TIMEOUT_MS` (default 5000, shared across the tier) and then
proceeds degraded. Upstream has no post-MCP-connect hook phase
(anthropics/claude-code#26112).

The hole: an unregistered MCP tool raises no error, it is simply absent from
the tool list — identical in appearance to a project with no ccmemory. The
session proceeds, and every "no prior memory on this" conclusion is silently
wrong. The protocol now distinguishes call-errors (retry 3x) from
tool-absent (`ToolSearch` once, then STOP and tell the user).

## v0.10.0

New component: **ccinsight 0.1.0** — observation-to-hypothesis memory (the
EMERGING store, third sibling alongside ccmemory's TIMELESS and
ccprospect's FUTURE). Built after checking ccprospect against the exact
complaint that motivated it (an agent that narrates events but never forms
a higher-level pattern) and finding it didn't solve it: an audit of one
trading agent's 374-entry journal found heavy price-action language but
zero pattern-recognition hypotheses, because nothing in its loop ever
forced synthesis — ccprospect, a flawless mechanical store, had nothing
pattern-shaped to catch. Two independent model consultations (`ask_fable`,
`ask_gpt`) converged: the storage is the easy part; the forcing function is
the load-bearing 80%.

An append-only, uncapped observation buffer (`.ccinsight/observations.jsonl`)
feeds versioned DERIVED views — symbolic-key, temporal-window, metric-
correlation, and motif-candidate (the last exists specifically because a
same-key-recurrence trigger is circular for a perception domain: a chart
wedge has no repeated discrete event to key by before it's recognized).
Six pluggable mechanical trigger families decide WHEN synthesis is
required; every fired trigger gets a schema-gated forced response — a
falsifiable candidate hypothesis (preregistered test, cited evidence), a
no-actionable-pattern disposition (must prune the cluster, not merely
decline), or a bounded insufficient-coverage disposition (must name a
concrete next-observation requirement) — no fourth option. Hypotheses are
immutable (`.ccinsight/hypotheses/*.md`); epistemic status AND confidence
are both derived by folding an append-only evidence ledger
(`events.jsonl`) — there is no field anywhere for a model to self-assert a
confidence score, and `mark_supported`/`mark_refuted` are mechanically
refused without the matching outcome already on record. Graduation into
ccmemory is gated (supported status only), owns dedup, carries provenance,
and auto-spawns a ccprospect re-verification contract — never automatic,
since a confabulated pattern laundered into the one store with no expiry
and auto-injection was the single biggest risk both consultations flagged.

Reuses ccprospect's predicate engine and ccmemory's store as sibling
libraries (install-order dependencies, same convention as ccenvmcp — never
declared pip dependencies, since this repo installs from local source).
MCP tools: insight_observe/survey/hypothesize/ledger/dispose/amend/
graduate/list/get/report; hooks (SessionStart evaluate+inject, PostToolUse
mechanical observation harvest, Stop INSIGHT.md regen, PreToolUse guard)
autoinstall on MCP boot. 119 tests plus three independent end-to-end
verifications (in-process lifecycle, cross-store graduation writing a real
ccmemory file + ccprospect contract, and a full stdio JSON-RPC drive of the
actual MCP server subprocess).

install.sh: ccinsight added to core components (pip install, MCP register
— deliberately without alwaysLoad, same reasoning as ccprospect), added to
the ccenvmcp foundation gate (it also imports ccmemory + ccprospect
directly), CORE_SUBDIRS, and the verify loop; installed after both ccmemory
and ccprospect so its sibling-library imports resolve.

Also ships the `ccinsight-integrate` skill (installed to
`~/.claude/skills/ccinsight-integrate/`, `prospect-integrate` pattern):
one-time per-project wiring of the pending-synthesis binding, landed
adjacent to (never merged with) an existing ccprospect integration since
the two answer different questions. Same deterministic classify tree
(interactive / ccloop / custom-loop with owner-confirmed diffs against
constitution SOURCE, never hot-edited). Decision recorded in
`.ccinsight/integration.json`.

**Also this release — two ccprospect 0.2.0 fixes**, root-caused from the
same investigation: itrader's real `.ccprospect/events.jsonl` showed 8
contracts filed between 00:33–06:20 UTC, exhausting the daily budget almost
7 hours before market open because the reset boundary is UTC midnight,
which splits a 24-hour trading agent's overnight session in half. Added
`CCPROSPECT_DAY_RESET_TZ` (realign the reset to a project's actual
operating day; default UTC behavior unchanged) and raised
`DEFAULT_DAILY_BUDGET` 8 → 20. See `ccprospect/CHANGELOG.md` v0.2.0.

## v0.9.1

**ccprospect 0.1.1** — removed dead design-archive path references from
ccprospect's `CHANGELOG.md` and `docs/ccprospect.md`: the archive lives
outside this repo, so a hardcoded path can never resolve for a clone. No
functional change. See `ccprospect/CHANGELOG.md` v0.1.1.

## v0.9.0

**ccmemory 0.12.0** — fixes unbounded context growth from the `PreToolUse:Read`
inject hook re-surfacing the same memory teaser on every Read with no memory
of what it had already shown (measured: 55% of one long ccloop session's
context on `/src/aitrader`'s memory store). Adds a session-scoped injection
ledger (atomic per-Read claim against a new `injection_ledger` table in the
existing `index.db`), a hard per-session cap (20 unique slugs / ~4000 est.
tokens, both env-tunable), fail-shut behavior on any ledger error or missing
`session_id`, and ledger reset on SessionStart `compact`/`clear`. `Store` now
runs in WAL mode. Verified this resets for free on every ccloop relay (fresh
`session_id` per relay, never `--resume`) with no ccloop-specific code
needed. See `ccmemory/CHANGELOG.md` v0.12.0 for full detail.

## v0.8.0

New component: **ccprospect 0.1.0** — prospective memory (the FUTURE store,
sibling of ccmemory's TIMELESS store), implementing Part IV of the design
archived in `prospect.md` / `prospective-memory-ledger-design.md`.

Immutable intention/forecast contracts (`.ccprospect/contracts/*.md`, YAML
frontmatter) + an append-only `events.jsonl`; all state (attention ×
resolution) is derived by folding the log, so outcomes cannot be rewritten.
Typed predicates v1 (`at`, `session_start`, `path_exists`, `path_changed`,
`cmd_ok`, `cmd_fail`, `cmd_match`) are evaluated at wake boundaries — the
SessionStart hook injects a PROSPECT INBOX of fired/due items with
mechanically observed values; no daemon. Creation refuses already-true
predicates (probes baseline once at creation), enforces attention budgets
(~20 active, 8/day, env-tunable), and is gated while fired items sit
unacknowledged. `prospect_amend` supersedes; cancelled/superseded contracts
still resolve counterfactually at their original expiry (final evaluation at
the boundary). Optional `expect` + probability bucket (20/40/60/80) upgrade
an intention to a forecast feeding the factual `prospect_report`
(denominators always; no adjectives, thresholds, or advice). MCP tools:
prospect_file/inbox/ack/amend/list/get/report; hooks (SessionStart evaluate+
inject, Stop PROSPECT.md regen, PreToolUse guard on contracts/ +
events.jsonl + PROSPECT.md) autoinstall on MCP boot. 72 tests plus an
end-to-end stdio MCP drive.

install.sh: ccprospect added to core components (pip install, MCP register —
deliberately without alwaysLoad since the SessionStart hook does the
wake-time work independently of MCP; hooks registered at install so the
first session already gets the inbox), added to the ccenvmcp foundation
gate, CORE_SUBDIRS, and the verify loop.

Also ships the `prospect-integrate` skill (installed to
`~/.claude/skills/prospect-integrate/`, ccmemory/compile-memories pattern):
one-time per-project wiring of the inbox binding. Deterministic decision
tree — interactive projects get a short managed block in project CLAUDE.md;
ccloop projects get the forced-step block (NOT-DONE grammar,
`pending_count == 0` completion, NO_CONTRACT always legal) in the criteria
file; custom-loop projects (own constitution) are never guessed at: the
skill locates the prompt artifact via project docs/memory, confirms the
target with the user, and for built constitutions produces a diff against
the source rather than editing a generated file. The decision is recorded in
`.ccprospect/integration.json` (committed with the repo) so re-runs refresh
the managed block in place.

## v0.7.0

ccloop 0.10.0: added `--effort=LEVEL` CLI flag, mirroring the existing
`--model=NAME` flag. Previously the reasoning-effort level for spawned
`claude` sessions could only be set via the `CCLOOP_EFFORT` env var; now
it can also be passed directly on the command line (e.g.
`ccloop --effort=max ...`), and the flag wins over `CCLOOP_EFFORT` just
like `--model` wins over `CCLOOP_MODEL`. Threaded through
`cli.py` (`_extract_effort`, following the `_extract_model` pattern) into
`runner.cmd_run`/`cmd_resume`/`loop`, which override `cfg["effort"]`
before `_build_command` appends `--effort` to the spawned `claude`
invocation. Added matching CLI-parsing and end-to-end (`fake_claude`
argv-capture) tests.

## v0.6.1

ccloop 0.9.1: fixed orphaned `claude` processes surviving after ccloop
itself dies.

The `claude` child that `run_session()`/`run_session_interactive()` spawn
now sets `PR_SET_PDEATHSIG` (via `preexec_fn`) so the kernel SIGTERMs it
automatically if the ccloop process that spawned it dies for any reason —
crash, `kill -9`, OOM-kill — not just ccloop's own graceful relay/interrupt
handling. Previously, a `claude` child spawned with inherited (non-piped)
std fds had no death-of-parent protection: if ccloop died outside its own
signal handling, the child was simply reparented to init and kept running
indefinitely — the actual mechanism behind long-lived orphaned
`claude ... begin` processes with PPID 1 seen in the wild. Confirmed and
regression-tested by killing the ccloop process directly and asserting its
child process dies with it. (The in-run relay path itself — halt sentinel
/ context wall triggering `proc.terminate()` — was verified separately to
already clean up its own child correctly across 5 live relay cycles
against a real `claude` binary; that was not the source of the leak.)

## v0.6.0

install.sh: mark the ccmemory and ccteam MCP servers `alwaysLoad: true` at
registration so Claude Code blocks session startup until they connect, instead
of letting the model's first turn begin while they are still connecting in the
background.

Claude Code loads MCP servers **non-blocking by default**: with tool-search on
(the default) each server's tools are deferred behind `ToolSearch` and the
server connects in the background, so the first turn can start before
ccmemory/ccteam register. In a ccloop TUI session that meant the required first
actions — ccmemory's `memory_list()` and ccteam's claim-before-edit — silently
ran without their tools. `alwaysLoad: true` forces those two servers to load
eagerly and gates startup on their connection (~5s/server cap). It fixes the
race in both the TUI and headless, with no ccloop code and no reliance on the
model obeying a prompt instruction — it is a claude-native startup gate.

There is no `claude mcp add` flag for this (alwaysLoad is a field on the
server's JSON entry), so the new `enable_always_load()` helper re-registers each
server through `claude mcp add-json`, carrying its existing command/args/env
untouched (`add-json` refuses to overwrite, so it does `remove` + `add-json`, the
same heal pattern `register_mcp` uses). It runs after `register_mcp` so a
heal-triggered re-register re-applies the flag, is idempotent, and only touches
ccmemory/ccteam — `ask_*` stay deferred so their tool schemas don't cost prompt
tokens on every turn. Existing installs pick it up on the next `install.sh` run.

## v0.5.0

ccloop v0.9.0: `--model=NAME` flag. The model for a run's spawned claude
sessions could previously only be set via the `CCLOOP_MODEL` env var; the
natural `ccloop --model=opus ...` invocation failed with `unknown option`.
The flag takes an alias (`opus`, `sonnet`, `haiku`) or a full model id,
accepts both `--model=NAME` and `--model NAME` forms, works with
`--resume-run` too, and wins over `CCLOOP_MODEL` when both are set. Like the
env var, it applies to the ccloop invocation at hand — a resume does not
remember the model the run was started with.

Internals: `--cutoff` and `--model` now share one generic value-flag
extractor in `cli.py`; the model threads `cli → cmd_run/cmd_resume → loop`
as an explicit parameter (no env mutation). The `fake_claude` test shim
gained `FAKE_ARGS_FILE`, which records each invocation's argv so tests can
assert what actually reaches the claude command line.

## v0.4.1

install.sh: handle PEP 668 "externally-managed-environment" (Debian 12+, Ubuntu
23.04+, Fedora 38+, Arch, Homebrew Python). Those distros drop an
EXTERNALLY-MANAGED marker beside the stdlib that makes `pip install` refuse —
including `pip install --user` — so the installer aborted on `set -e` with
`error: externally-managed-environment` before installing anything.

The installer now probes for that marker and, only when it is present AND this
pip supports the flag (pip 23.x+, the same pip that enforces PEP 668), exports
`PIP_BREAK_SYSTEM_PACKAGES=1` for its own subshell — so every `pip install
--user` call (component installs, the PEP 621 toolchain upgrade, native-ext
force-reinstalls) proceeds. Overriding the marker is safe here because ccenv
installs exclusively with `--user` into `~/.local` and never writes to the
system site-packages the marker protects. pipx (the usual PEP 668 fallback) is
deliberately NOT used: all five components share one `--user` site so the
`ccenvmcp` shim is importable across them, which pipx's per-app venvs would
break. Older pip (no marker, no enforcement) is untouched and never sees the
flag.

## v0.4.0

ccloop v0.8.0: keep an autonomous run alive across a model endpoint that isn't
ready yet — retry a failed **session launch** with increasing backoff instead
of stopping to ask.

**The bug.** ccloop's resilience work so far (v0.2.0 context wall, v0.3.0
API-error wedge) all watches the transcript, which assumes a session that
*started*. But when `claude` (or a `CCLOOP_CLAUDE_BIN` gateway) can't reach its
model **at launch** — `failed to fetch model list from … Connection refused`, a
local model server still booting, an auth blip — the child dies in ~0s **before
writing any transcript**. There is nothing to watch. ccloop mislabeled that as a
*no-progress* session: it burned one of `CCLOOP_STUCK_LIMIT` (default 3) strikes
and, in interactive mode, dropped to a blocking `Relaunch a fresh session? [Y/n]`
prompt — the opposite of autonomous. Three quick endpoint blips aborted the whole
run.

**The fix.** A launch failure is now its own class — `exit≠0` **and** no
transcript **and** no watcher relay — handled by retrying the *same* session
number with exponential backoff: `CCLOOP_LAUNCH_BACKOFF` seconds (default 5),
doubling, capped at `CCLOOP_LAUNCH_BACKOFF_MAX` (default 120), forever by default
(`CCLOOP_LAUNCH_RETRY_LIMIT` = 0). It never counts toward the no-progress limit
and never prompts; a watching human can Ctrl-C, and the run self-heals the moment
the endpoint returns. Absorbed retries don't advance the session count — only a
session that actually ran is logged — and the old "session 1 died fast → abort"
special case is subsumed (a cold endpoint at the start of a run is now waited out,
not fatal). New `launchfail` mode in the fake-claude test harness with
retry-then-abort and retry-then-recover tests; documented in ccloop `README.md`
and `DESIGN.md`.

## v0.3.0

ccloop v0.7.0: extend the "relay instead of wedge" guarantee from the context
wall to **transient API-error wedges**.

**The bug.** v0.2.0 made a full context window relay deterministically instead
of wedging at Claude Code's hard wall. But that wall is only *one* way a turn
ends in a committed `isApiErrorMessage` turn that then idles at the prompt. A
transient transport/API error — `API Error: The operation timed out.`, an
overload, a 5xx (common when `claude` points at a flaky or local model
endpoint) — aborts the turn, commits a *non-wall* `isApiErrorMessage` turn, and
sits there. It relayed neither (the wall detector matches only `Prompt is too
long`) nor fired the keepgoing Stop hook (the turn *aborted*, it did not
*end*). Confirmed in a real run: an interactive session wedged 21 minutes after
a model-endpoint timeout until a human typed into the TUI.

**The fix.** New `transcript.last_api_error()` returns the error text only when
a non-wall `isApiErrorMessage` turn is the *last real turn* (a newer
assistant/user/tool turn ⇒ ignored, so an error Claude Code retried past never
triggers a relay). The `run_session_interactive` watcher tracks how long the
same error has persisted at the tail and relays once it exceeds
`CCLOOP_API_ERROR_GRACE` seconds (default 60; 0 disables), giving Claude Code's
own retry first crack. Recovery reuses the proven relay path — `_build_prompt`
reads the resume file with no model call — so a fresh session restarts from
last-good state even while the endpoint is still degraded (it cycles and
recovers rather than dead-wedging). New tests in `tests/test_transcript.py`;
documented in ccloop `README.md` + `DESIGN.md`.

## v0.2.1

ccusage statusline: render the context-window size in whichever unit reads
cleanly. Local-model windows are powers-of-two multiples (262144 = 256*1024)
and were showing as the decimal "262.1k"; they now render in binary units as
"256k" (trailing ".0" stripped). Windows that aren't 1024-aligned — the
Anthropic 200000 / 1000000 windows — stay decimal so they read "200.0k" /
"1.0M" rather than an ugly binary "195.3k". The `used` token counter is
unchanged (still decimal). New `fmt_window()` in `ccusage/statusline.py`,
covered by `WindowFormatTests`.

## v0.2.0

ccloop v0.6.0 + ccusage v0.3.0: make "relay when the context fills" an actual
guarantee, and stop concurrent sessions from clobbering each other's usage
cache.

**The bug.** ccloop's entire reason for existing is that when a session's
context fills, it summarizes and restarts in a fresh session. In practice a
run could sail straight into Claude Code's hard wall ("Context limit reached ·
/compact or /clear to continue") and wedge there — in interactive mode with no
human to type `/compact`, forever. Two independent, each-sufficient causes,
both confirmed in a real wedged run:

1. The relay was driven *only* by a token `cutoff` compared against a usage
   reading. The cutoff is an absolute token count with no relationship to the
   model's real context window — set it at/above the window (or to a 1M-window
   default on a 200K model, or disable it) and `tokens >= cutoff` can never
   trip before the wall. Nothing clamped it.
2. The usage reading came from a single shared per-UID cache
   (`/tmp/ccusage-<uid>.json`). Any concurrent same-UID Claude Code session
   clobbered it, so a reader saw a foreign `session_id` and silently skipped
   the gate (fail-open) — no relay at all.

**The fix — react to the real wall event, not a predicted threshold.** When
the window fills with auto-compact disabled (ccloop always sets
`DISABLE_AUTO_COMPACT=1`), Claude Code injects a synthetic assistant turn into
the transcript flagged `isApiErrorMessage` with the text `Prompt is too long`.
That deterministic event is now what triggers the relay:

- Interactive: the watcher tails the transcript (`transcript.hit_context_wall`)
  and relays the moment that event appears — it previously watched only the
  hook's halt sentinel and could not see the wall at all.
- Headless `-p`: "Prompt is too long" *after* real work now relays (summarize +
  fresh session) instead of fatally aborting; it still aborts only when the fed
  handoff prompt itself is too big to start (no real assistant turn).
- Synthetic error turns are excluded from `assistant_turns` / `last_text` /
  `context_tokens` so they can't read as work or zero out the token figure.

The `cutoff` remains as a knob to relay *early*; it is no longer the only thing
standing between a session and the wall.

**Cache redesign (ccusage v0.3.0).** The statusline now writes a *per-session*
cache, `$XDG_STATE_HOME/ccusage/<session-id>.json` (default
`~/.local/state/ccusage/`), pruned after 2 days. Concurrent sessions can no
longer clobber each other; a reader keyed by its own `session_id` always finds
its own data. The MCP server reads the most-recently-written file. ccloop reads
its own session's file, with the legacy `/tmp/ccusage-<uid>.json` honored as a
transition fallback for sessions already in flight across the upgrade.

## v0.1.7

ccloop v0.5.1: fix the Stop-hook background-work wait gate wedging a session
forever.

The gate (`keepgoing._pending_background_task_count`) decided "a background
command is still running" by counting `*.output` files in the session's
`/tmp/claude-<uid>/<slug>/<sid>/tasks/` dir, on the assumption that the harness
deletes each file once it consumes the result. It does not — Claude Code never
reaps `tasks/*.output`; the files persist for the whole session (and beyond).
So once any background command had ever run, its orphaned `.output` re-fired
the gate on every subsequent Stop: the session could neither relay nor exit,
emitting "N background command(s) still running" until the context wall.

The gate now requires writer *liveness*, not file presence: an `.output`
counts only when a live process holds it open, read from `/proc/<pid>/fd`
(no subprocess, only on Stop, short-circuited once all paths match). Platforms
without procfs (macOS) fall back to an mtime freshness window
(`STALE_OUTPUT_SECONDS=90`) so a stale file can never fire the gate
indefinitely. Verified against the real wedged session: 5 leftover files
present → 0 counted.

## v0.1.6

ccmemory v0.11.0: memory anchors to the directory Claude Code was started in
(CWD) — nothing else. `project_root()` no longer walks up the tree and no
longer hunts for `.git/` or build-system markers (`pyproject.toml` /
`package.json` / `Makefile` / `Cargo.toml` / `go.mod`).

The old resolver walked up from CWD for those markers and only fell back to
CWD if it found none. That silently broke the autonomous-runner case: a ccloop
run dir (e.g. aitrader's `<data_dir>/run`, which holds `CLAUDE.md` +
`.claude/settings.json` but no `.git` and no build files) matched nothing, so
the walk ran off the top of `$HOME`, `project_root()` returned `None`, and
`memory_write` failed with "no memory dir resolvable" — never creating
`.ccmemory/` anywhere. It also meant a session started in a subdirectory had
its memory captured by a parent repo root instead of staying local.

What changed in ccmemory:

  - The anchor is now just CWD. A ccloop/autonomous run dir gets its own
    `.ccmemory/` right where it runs; a session started in a subdirectory keeps
    its memories local to that subdir (re-launching there finds them, and they
    never leak up to a parent). `project_root()`/`project_memory_dir()` are
    renamed `startup_dir()`/`startup_memory_dir()` to kill the misleading
    "go find the project" framing.
  - `PROJECT_MARKERS` and the walk-up loop are gone.
  - Both directory-relocation env vars — `CCMEMORY_PROJECT_ROOT` and
    `CCMEMORY_DIR` — are removed entirely. The store location is CWD, period;
    nothing overrides it. (`CCMEMORY_NO_AUTOMIGRATE` /
    `CCMEMORY_COMPILE_THRESHOLD` are behavior toggles, not store relocation,
    and are unaffected.)

## v0.1.5

ccmemory v0.10.0: memory compaction no longer uses `claude -p`. Anthropic is
moving the Claude Agent SDK, `claude -p`, and Claude Code GitHub Actions off
subscription usage onto a separate metered monthly credit pool (full API
rates, no rollover, capped per plan). The old `ccmemory compile` path shelled
out to a headless `claude -p` subprocess, so once that change lands every
compile run would burn metered credit. Compaction now runs in the LIVE
interactive session, which is unaffected by the billing change — zero
`claude -p`, zero credit, full LLM-quality synthesis.

What changed in ccmemory:

  - New `compile-memories` skill, installed to
    `~/.claude/skills/compile-memories/` by `install.sh`. It reads raw
    memories via the ccmemory MCP tools (`memory_list`/`search`/`get`),
    synthesizes one dense deduplicated `compiled-<topic>` article using the
    same compiler prompt as before, and writes it with `memory_write`. Its
    description carries trigger conditions so it auto-activates when relevant.
  - SessionStart hook appends a one-line compaction nudge when the
    *uncompiled backlog* — raw memories newer than the most recent
    `compiled-*` article — reaches `CCMEMORY_COMPILE_THRESHOLD` (default 20).
    Counting the backlog rather than the total keeps the nudge from firing
    forever, since compiled articles are additive and never delete raw notes.
    A skill with no trigger never gets invoked; this is its active trigger.
  - `compile.py` no longer calls any LLM. It exposes `count_backlog()` (hook)
    and `compile_status()` (CLI) plus the shared `COMPILER_PROMPT`. The
    `claude -p` subprocess, `_resolve_claude_bin`, and `CCMEMORY_CLAUDE_BIN`
    are gone.
  - `ccmemory compile` is now read-only: it reports the backlog, threshold,
    and candidate input names and points at the skill. `--dry-run` removed.

`install.sh` now heals native (compiled) dependencies stranded by a Python
version bump. Fixes the ccteam MCP failing to connect with
`ModuleNotFoundError: No module named 'watchfiles._rust_notify'` after the
system Python moved 3.9 → 3.14.

Root cause: with `PYTHONUSERBASE` set, Homebrew's `osx_framework_user`
scheme collapses the `--user` site to a SINGLE version-agnostic directory,
`$PYTHONUSERBASE/lib/python/site-packages`, shared verbatim by every Python
minor version (`python3 -c 'import site;print(site.getusersitepackages())'`
returns the same path under 3.13 and 3.14). Pure-Python packages survive a
Python upgrade there, but compiled extensions are ABI-tagged
(`watchfiles/_rust_notify.cpython-314-darwin.so`) and only load under the
matching interpreter. After a bump the old `cpython-39` `.so` lingers; the
new interpreter can't import it; and pip — seeing the distribution already
"present" in the shared dir — never refetches the right-ABI wheel.

New `heal_stale_compiled_exts()` runs after all components/overlays install:
it walks the shared user-site for `.so`/`.pyd`/`.dylib` files whose ABI tag
doesn't match the running interpreter's `EXT_SUFFIX` (`.abi3.so` and
untagged files are left alone), maps each stale file back to its owning pip
distribution via that dist's `RECORD`, and force-reinstalls the EXACT
installed version (`name==version`, `--force-reinstall --no-deps`, no
`--upgrade`) so the correct-ABI wheel lands without surprise upgrades of
packages ccenv doesn't own (the `--user` site is shared with the user's own
installs). Generic by construction — heals any compiled dep, self-heals an
already-broken box, near-instant no-op when every extension matches.

Also records the Python ABI cache tag (`sys.implementation.cache_tag`) in
`~/.config/ccenv/python-tag` so the next install can detect and announce a
Python bump. The actual heal keys off the on-disk `.so` files, not this
marker, so it still fixes a fresh checkout (no marker) or a box whose bump
predates this feature.

ccloop v0.5.0: headless `claude -p` now requires explicit, acknowledged
opt-in. Same billing driver as the ccmemory change — headless / Agent SDK
usage is moving onto a metered credit pool at API rates — but ccloop's
headless mode is intentional (autonomous unattended runs genuinely need
non-interactive `-p`), so it can't just be removed. Instead it can no longer
be entered *silently*:

  - `--headless` now requires `--accept-api-cost` as well; passing
    `--headless` alone is a usage error that explains the billing.
  - The old TTY auto-detect used to fall back to headless `-p` whenever
    ccloop ran without a terminal (cron, `nohup`, piped, backgrounded). That
    silent fallback is gone: no TTY + no `--headless --accept-api-cost` now
    **errors out** instead of quietly spending API credit. Interactive on a
    real TTY (subscription-billed) is unchanged and remains the default.
  - Mode resolution moved into `cli._resolve_interactive()` and is applied
    only to `run`/`resume`; `--list`/`--prune`/`install`/`--help` still work
    with no TTY.

## v0.1.4

`install.sh` auto-appends `PYTHONUSERBASE` (where needed) and a
runtime-guarded PATH-prepend for `~/.local/bin` to the shell's env file —
no more "REQUIRED: shell environment setup" copy-paste banner. Picks the
file sourced for non-interactive shells:

  - zsh  → `~/.zshenv` (sourced for ALL zsh invocations)
  - bash → `~/.bashrc` (no bash equivalent of zshenv; works for terminal-
                        launched claude since env inherits to subprocesses)

Two helpers: `ensure_env_var VAR VALUE` (skips if any existing
`export VAR=` line is present — never overrides the user's own setting),
and `ensure_env_path DIR` (writes a `case ":$PATH:" in *":$dir:"*) ;; *) export PATH="$dir:$PATH" ;; esac`
block so even when the env file is sourced repeatedly — nested subshells,
fresh terminals over a long session — `~/.local/bin` doesn't accumulate
in PATH). Each appended block is preceded by a `# [ccenv]` marker so
future install.sh runs (and humans) can identify what we put there.

Removed: the `rc_has` helper added earlier this version cycle (obsoleted
by the auto-append approach), the entire "REQUIRED: shell environment
setup" banner including the `need_pythonuserbase` / `need_path` gating
and the copy-paste one-liner generation, and the redundant
"USER_BIN is NOT on your shell PATH" warning in the verify step.

Per the [pythonuserbase-in-zshenv] memory: Windsurf writes its PATH
export to `~/.zshrc` — sourced only for interactive shells — and the
Claude Code hooks then fail with `ModuleNotFoundError`. ccenv 0.1.4 does
NOT repeat that mistake.

## v0.1.3

ccmemory v0.9.0: SessionStart protocol now MANDATES `memory_list()` as
the REQUIRED first action of every session, before responding to the
user's first message. v0.7.0 had steered the model toward it via
decision rules ("inventory? → list. topic? → search. body? → get."), but
concept/behavior memories (user preferences, conventions,
cross-cutting invariants) are not tied to any file path. The
PreToolUse-on-Read auto-injection that surfaces file-tied memories
never fires for them, so the model only learned of their existence if
it independently decided to query — which it usually didn't, because
it had no signal that anything was worth querying for. Result: lessons
captured into memory were re-derived from scratch in subsequent
sessions, and corrections the user had already applied got
re-litigated. Fixed in the SESSION_PROTOCOL text.

Also in 0.1.3: moved ccmemory's version history out of
`ccmemory/CLAUDE.md` and into a proper `ccmemory/CHANGELOG.md`, then
deleted `ccmemory/CLAUDE.md` entirely. Per-module `CLAUDE.md` files in
this repo are deprecated — only the top-level `/src/ccenv/CLAUDE.md`
(installed as the global `~/.claude/CLAUDE.md` rules file) should
exist; subdirectory architecture/install/test info belongs in that
subdirectory's `README.md`.

## v0.1.2

`install.sh` writes the bundle version to
`~/.config/ccenv/installed-version` on successful completion;
`instenv.prompt` reads it as the per-machine "what's actually installed
here" signal. Fixes a cross-machine version-check false positive
surfaced on the first multi-system update (0.1.0 → 0.1.1):

  $ <fire instenv.prompt>
  → "All six systems are current at v0.1.1 — no updates needed."

Reality: none of those six had actually re-run `install.sh`. They all
saw `/src/ccenv/VERSION` = 0.1.1 because `/src` is NFS-shared across
the cluster and the master's push updated the shared file in-place.
Their installed bits (pip packages, hooks, `~/.local/bin/...`) were
still at 0.1.0.

Root cause: confused "source code version" with "installed version."
The source tree is shared; the installed state is per-machine. Checking
the source `VERSION` file to decide "is this machine current?" is wrong
by construction in an NFS setup. Fix: write a per-machine marker only
`install.sh` updates.

## v0.1.1

ccloop wait gate fix. The previous "background-work wait gate" in
`ccloop/src/ccloop/keepgoing.py` was broken two ways that, together,
hung interactive sessions at the relay boundary:

  1. `return 0` is the wrong semantic in ccloop. In pure Claude Code a
     Stop hook returning 0 is a benign no-op. But ccloop's runner
     actively drives the session: when claude stops, the loop
     summarizes and relays. `return 0` = let the session END, which
     loses the running task.

  2. The wait gate ran BEFORE the cutoff gate, so the wait's `return 0`
     short-circuited the cutoff check. With a stale `.output` file
     in the tasks dir (harness reaps eventually, but not instantly),
     the wait gate would fire at the relay boundary, the cutoff gate
     never ran, the halt sentinel never got written, and the
     interactive watcher never SIGTERMed the TUI. Observed live:
     session hung at 270k/250k tokens with the model saying "I'm at
     the relay boundary — wrapping up." and then nothing.

Fix:
- Moved the wait gate to AFTER the cutoff gate. Cutoff always wins.
- Replaced `return 0` with `_emit_wait(n)` that emits
  `decision: block` with a minimal "Wait. Background command still
  running." re-feed. Session stays alive without the keepgoing
  CONTINUE_MSG "pick a new angle" push.
- Wait re-feeds intentionally do NOT bump the keepgoing counter and
  are NOT capped by `CCLOOP_MAX_CONTINUES` — that cap protects
  against model pathology, not external work.

New regression-guarding tests:
`test_cutoff_wins_over_pending_background`,
`test_pending_background_blocks_with_wait_message`,
`test_pending_background_does_not_bump_keepgoing_counter`,
`test_done_wins_over_pending_background`,
`test_pending_background_task_count_real_glob`.

## v0.1.0

Initial bundle VERSION. ccenv as a whole had no formal version string
until this — each component had its own pyproject version (ccloop
0.3.x, ccmemory 0.6.x, ccusage 0.1.x, ccteam 0.3.x, ccenvmcp 0.1.x)
but there was nothing at the umbrella level. Bare-semver one-line
file at `/src/ccenv/VERSION`, matching `ccteam/VERSION`'s format.
Read by `instenv.prompt` (locally via `cat`, remotely via
`raw.githubusercontent.com`) as the single source of truth for
cross-machine "is ccenv current?" checks.
