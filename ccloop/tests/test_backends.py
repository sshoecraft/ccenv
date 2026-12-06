import json
import sys
from importlib import metadata
from types import SimpleNamespace

import pytest

from ccloop import backends, runner
from ccloop import transcript as tx


@pytest.fixture(autouse=True)
def no_sleep(monkeypatch):
    monkeypatch.setattr(runner.time, "sleep", lambda *a, **k: None)


class Found(list):
    def select(self, group):
        return [entry for entry in self if entry.group == group]


@pytest.fixture
def registry(monkeypatch):
    """The installed ccloop.backends entry points, starting with ``fake``."""
    entries = Found([metadata.EntryPoint(name="fake", value="fake_backend",
                                         group=backends.GROUP)])
    monkeypatch.setattr(backends, "metadata",
                        SimpleNamespace(entry_points=lambda: entries))
    monkeypatch.delenv("CCLOOP_BACKEND", raising=False)
    monkeypatch.delenv("CCDIRECTOR_ROLE", raising=False)
    return entries


@pytest.fixture
def fake(registry, project, isolated_home, monkeypatch):
    monkeypatch.setenv("CCLOOP_BACKEND", "fake")
    monkeypatch.setenv("FAKE_COUNTER", str(project / "counter"))
    return project


def only_run(project):
    runs = list((project / ".ccloop" / "runs").iterdir())
    assert len(runs) == 1
    return runs[0]


def no_runs(project):
    root = project / ".ccloop" / "runs"
    return not root.exists() or not list(root.iterdir())


def session_ids(run):
    return run.joinpath("sessions.log").read_text().split()


# ── default backend ──────────────────────────────────────────────────────


def test_claude_is_the_default_and_is_recorded(registry, project, isolated_home,
                                               fake_claude, monkeypatch):
    monkeypatch.setenv("FAKE_COUNTER", str(project / "counter"))
    monkeypatch.setenv("FAKE_DONE_AFTER", "1")
    assert runner.cmd_run("", "task", ensure_hook=False) == 0
    run = only_run(project)
    assert run.joinpath("backend").read_text() == "claude\n"
    assert tx.transcript_path(session_ids(run)[0]).is_file()


# ── an installed backend runs the sessions ───────────────────────────────


def test_installed_backend_runs_the_sessions(fake, monkeypatch):
    monkeypatch.setenv("FAKE_DONE_AFTER", "2")
    args_file = fake / "argv.jsonl"
    monkeypatch.setenv("FAKE_ARGS_FILE", str(args_file))
    assert runner.cmd_run("", "do the thing", ensure_hook=False) == 0
    run = only_run(fake)
    assert run.joinpath("backend").read_text() == "fake\n"
    ids = session_ids(run)
    assert len(ids) == 2
    # Transcripts live in the run directory, not in Claude Code's.
    for number, session_id in enumerate(ids, 1):
        assert (run / "fake" / f"{session_id}.jsonl").is_file()
        assert not tx.transcript_path(session_id).exists()
        assert (run / "transcripts" / f"session-{number}.jsonl").exists()
    # Each session got its own prompt file, as a string on argv.
    argvs = [json.loads(line) for line in args_file.read_text().splitlines()]
    assert [a[a.index("--prompt") + 1] for a in argvs] == [
        str(run / "session-1.prompt"), str(run / "session-2.prompt")]
    assert run.joinpath("resume.md").read_text().strip() == "DONE"


def test_backend_preamble_opens_the_prompt(fake, monkeypatch):
    monkeypatch.setenv("CCLOOP_MAX_ITERATIONS", "1")
    runner.cmd_run("all tests pass", "do the thing", ensure_hook=False)
    run = only_run(fake)
    prompt = run.joinpath("session-1.prompt").read_text()
    assert prompt.startswith(
        f"FAKE-PREAMBLE session=1 criteria='all tests pass' marker={run / 'criteria-met'}\n")
    assert "do the thing" in prompt
    assert runner.PREAMBLE_LEGACY.format(iter=1) not in prompt


def test_second_session_prompt_points_at_the_backend_transcript(fake, monkeypatch):
    monkeypatch.setenv("CCLOOP_MAX_ITERATIONS", "2")
    runner.cmd_run("", "do the thing", ensure_hook=False)
    run = only_run(fake)
    first = session_ids(run)[0]
    assert str(run / "fake" / f"{first}.jsonl") in run.joinpath("session-2.prompt").read_text()


def test_model_and_effort_reach_the_backend(fake, monkeypatch):
    monkeypatch.setenv("FAKE_DONE_AFTER", "1")
    args_file = fake / "argv.jsonl"
    monkeypatch.setenv("FAKE_ARGS_FILE", str(args_file))
    runner.cmd_run("", "task", ensure_hook=False, model="m1", effort="high")
    argv = json.loads(args_file.read_text().splitlines()[0])
    assert argv[argv.index("--model") + 1] == "m1"
    assert argv[argv.index("--effort") + 1] == "high"


def test_backend_run_registers_no_claude_hooks(fake, isolated_home, monkeypatch):
    monkeypatch.setenv("FAKE_DONE_AFTER", "1")
    assert runner.cmd_run("", "task", ensure_hook=True) == 0
    assert not (isolated_home / ".claude" / "settings.json").exists()


def test_backend_launch_failure_names_its_executable(fake, monkeypatch):
    monkeypatch.setenv("FAKE_MODE", "launchfail")
    monkeypatch.setenv("CCLOOP_LAUNCH_RETRY_LIMIT", "1")
    with pytest.raises(runner.CcloopError) as exc:
        runner.cmd_run("", "task", ensure_hook=False)
    assert f"The fake executable ({sys.executable})" in str(exc.value)


def test_backend_session_env_leaves_out_claude_settings(tmp_path, monkeypatch):
    monkeypatch.setenv("CCLOOP_INTERACTIVE", "1")
    monkeypatch.delenv("CLAUDE_CODE_STOP_HOOK_BLOCK_CAP", raising=False)
    env = runner._session_env(runner._config(), "rid", "sid", tmp_path / "resume.md",
                              tmp_path / "t.jsonl", claude=False)
    assert env["CCLOOP_RUN_ID"] == "rid"
    assert env["CCLOOP_TRANSCRIPT_PATH"] == str(tmp_path / "t.jsonl")
    assert "DISABLE_AUTO_COMPACT" not in env
    assert "CLAUDE_CODE_STOP_HOOK_BLOCK_CAP" not in env
    assert "CCLOOP_INTERACTIVE" not in env


def test_backend_installed_as_a_distribution_is_found(tmp_path, monkeypatch):
    # No stand-in for importlib.metadata: an installed package's entry point,
    # as pip would lay it down, is what ccloop must find.
    site = tmp_path / "site"
    info = site / "fakebackend-1.0.dist-info"
    info.mkdir(parents=True)
    (info / "METADATA").write_text(
        "Metadata-Version: 2.1\nName: fakebackend\nVersion: 1.0\n")
    (info / "entry_points.txt").write_text(
        f"[{backends.GROUP}]\ninstalledfake = fake_backend\n")
    monkeypatch.syspath_prepend(str(site))
    backend = backends.load("installedfake")
    assert backend.executable() == sys.executable


# ── refusals, before any run directory exists ────────────────────────────


@pytest.mark.parametrize("setup, expected", [
    (lambda mp: mp.setenv("CCLOOP_BACKEND", "nosuch"), "no ccloop backend named 'nosuch'"),
    (lambda mp: mp.setenv("CCLOOP_BACKEND", "../x"), "invalid backend name"),
    (lambda mp: mp.setenv("CCLOOP_BACKEND", "transcripts"), "invalid backend name"),
    (lambda mp: mp.setenv("FAKE_BACKEND_MISSING", "1"), "fake executable not found"),
    (lambda mp: mp.setenv("CCDIRECTOR_ROLE", "worker"), "ccdirector"),
])
def test_unusable_backend_is_refused(fake, monkeypatch, setup, expected):
    setup(monkeypatch)
    with pytest.raises(runner.CcloopError) as exc:
        runner.cmd_run("", "task", ensure_hook=False)
    assert expected in str(exc.value)
    assert no_runs(fake)


def test_interactive_is_refused(fake):
    with pytest.raises(runner.CcloopError) as exc:
        runner.cmd_run("", "task", ensure_hook=False, interactive=True)
    assert "headless only" in str(exc.value)
    assert no_runs(fake)


def test_backend_missing_a_callable_is_refused(fake, registry):
    registry.append(metadata.EntryPoint(name="partial", value="os.path",
                                        group=backends.GROUP))
    with pytest.raises(backends.BackendError) as exc:
        backends.load("partial")
    assert "does not provide: executable, command, preamble" in str(exc.value)


def test_backend_that_fails_to_import_is_refused(fake, registry):
    registry.append(metadata.EntryPoint(name="broken", value="no_such_module_ccloop",
                                        group=backends.GROUP))
    with pytest.raises(backends.BackendError) as exc:
        backends.load("broken")
    assert "failed to load" in str(exc.value)


# ── a run keeps its backend ──────────────────────────────────────────────


def test_claude_run_cannot_resume_on_another_backend(registry, project, isolated_home,
                                                     fake_claude, monkeypatch):
    monkeypatch.setenv("FAKE_COUNTER", str(project / "counter"))
    monkeypatch.setenv("CCLOOP_MAX_ITERATIONS", "1")
    runner.cmd_run("", "task", ensure_hook=False)
    run = only_run(project)
    monkeypatch.setenv("CCLOOP_BACKEND", "fake")
    with pytest.raises(runner.CcloopError) as exc:
        runner.cmd_resume(run.name, ensure_hook=False)
    assert "uses the claude backend; unset CCLOOP_BACKEND" in str(exc.value)


def test_claude_run_from_before_the_record_keeps_claude(registry, tmp_path):
    run = tmp_path / "rid"
    run.mkdir()
    (run / "sessions.log").write_text("sid-1\n")
    with pytest.raises(backends.BackendError):
        backends.bind(run, "fake")
    assert not (run / "backend").exists()


def test_backend_run_cannot_resume_on_claude(fake, monkeypatch):
    monkeypatch.setenv("CCLOOP_MAX_ITERATIONS", "1")
    runner.cmd_run("", "task", ensure_hook=False)
    run = only_run(fake)
    monkeypatch.delenv("CCLOOP_BACKEND")
    with pytest.raises(runner.CcloopError) as exc:
        runner.cmd_resume(run.name, ensure_hook=False)
    assert "uses the fake backend; set CCLOOP_BACKEND=fake" in str(exc.value)


def test_backend_run_resumes_on_its_backend(fake, monkeypatch):
    monkeypatch.setenv("CCLOOP_MAX_ITERATIONS", "1")
    runner.cmd_run("", "task", ensure_hook=False)
    run = only_run(fake)
    runner.cmd_resume(run.name, ensure_hook=False)
    assert len(session_ids(run)) == 2


def test_run_without_sessions_log_binds_to_any_backend(tmp_path):
    run = tmp_path / "rid"
    run.mkdir()
    backends.bind(run, "fake")
    assert backends.recorded(run) == "fake"


# ── the prior-session pointer ────────────────────────────────────────────


def test_prior_transcript_of_a_backend_run_is_in_the_run(tmp_path, isolated_home):
    run = tmp_path / "rid"
    (run / "fake").mkdir(parents=True)
    (run / "backend").write_text("fake\n")
    (run / "sessions.log").write_text("sid-a\n")
    path = run / "fake" / "sid-a.jsonl"
    path.write_text("{}\n")
    assert runner.prior_session_transcript(run) == (path, runner.ORIGIN_RUN)


def test_backend_run_never_falls_back_to_claude_transcripts(tmp_path, isolated_home,
                                                            project):
    claude = tx.transcript_path("claude-sid")
    claude.parent.mkdir(parents=True)
    claude.write_text("{}\n")
    run = tmp_path / "rid"
    run.mkdir()
    (run / "backend").write_text("fake\n")
    (run / "sessions.log").write_text("")
    assert runner.prior_session_transcript(run) == (None, "")
    (run / "backend").unlink()
    assert runner.prior_session_transcript(run) == (claude, runner.ORIGIN_PROJECT)
