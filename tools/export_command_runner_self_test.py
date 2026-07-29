#!/usr/bin/env python3
"""Focused contract tests for export_command_runner.py."""

from __future__ import annotations

import errno
import importlib.util
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tempfile
import time


RUNNER = Path(__file__).with_name("export_command_runner.py").resolve()
RUNNER_SPEC = importlib.util.spec_from_file_location("export_command_runner_pure_fixture", RUNNER)
assert RUNNER_SPEC is not None and RUNNER_SPEC.loader is not None
sys.modules[RUNNER_SPEC.name] = importlib.util.module_from_spec(RUNNER_SPEC)
runner = sys.modules[RUNNER_SPEC.name]
RUNNER_SPEC.loader.exec_module(runner)
NEGATIVE_LOG_CONTRACT = Path(__file__).with_name("export_negative_log_contract.py").resolve()
EXPORT_SCRIPT = Path(__file__).with_name("export_launch_verify.sh").resolve()
GUARD_SCRIPT = Path(__file__).with_name("title_visual_qa_guard_check.sh").resolve()
PERSIST_CONTRACT_SCRIPT = Path(__file__).with_name("title_exterior_visual_qa_persist_contract.sh").resolve()
PERSIST_SCRIPT = Path(__file__).with_name("title_exterior_visual_qa_persist.sh").resolve()


def assert_precise_generation_boundary_fixtures() -> None:
    """Exercise Darwin/Linux generation retirement and group-census boundaries."""
    original_generation = runner._precise_generation_token
    original_field = runner._process_field
    original_kill = runner.os.kill
    original_candidate_churn = runner._candidate_churn
    original_getpgid = runner.os.getpgid
    original_check_output = runner.subprocess.check_output
    original_cdll = runner.ctypes.CDLL
    original_platform = runner.sys.platform
    original_verified_members = runner._verified_group_members
    original_signal_saved_process = runner._signal_saved_process
    original_killpg = runner.os.killpg
    try:
        def failed_generation(_process_id: int) -> str:
            raise runner.OwnerLeaseError("fixture proc_pidinfo returned an unexpected size")

        def boundary_field(process_id: int, field: str) -> str:
            if field != "stat":
                return "fixture"
            states = {101: "Z", 102: "", 103: "S", 104: "", 105: "", 107: ""}
            if process_id == 105:
                raise runner.OwnerLeaseError("fixture state inspection failure")
            return states[process_id]

        kill_calls: list[tuple[int, int]] = []

        def boundary_kill(process_id: int, signum: int) -> None:
            kill_calls.append((process_id, signum))
            if process_id == 101:
                raise AssertionError("zombie generation failure probed kill(pid, 0)")
            if process_id == 102:
                raise ProcessLookupError
            if process_id == 104:
                raise PermissionError
            if process_id == 107:
                raise OSError("fixture unknown liveness result")

        runner._precise_generation_token = failed_generation
        runner._process_field = boundary_field
        runner.os.kill = boundary_kill
        runner._candidate_churn = lambda _pid: (_ for _ in ()).throw(
            AssertionError("precise generation snapshot used kill0-only churn")
        )

        assert runner._precise_generation_snapshot(101) is None
        assert runner._precise_generation_snapshot(102) is None
        for process_id in (103, 104, 105, 107):
            try:
                runner._precise_generation_snapshot(process_id)
            except runner.OwnerLeaseError:
                pass
            else:
                raise AssertionError(f"uninspectable live PID was retired: {process_id}")
        assert kill_calls == [(102, 0), (104, 0), (107, 0)]

        class ProcPidInfoFixture:
            argtypes = None
            restype = None

            def __call__(self, *_args):
                runner.ctypes.set_errno(errno.ESRCH)
                return 0

        class LibprocFixture:
            proc_pidinfo = ProcPidInfoFixture()

        runner.ctypes.CDLL = lambda *_args, **_kwargs: LibprocFixture()
        try:
            runner._darwin_generation_token(106)
        except runner.OwnerLeaseError:
            pass
        else:
            raise AssertionError("Darwin returned_size=0/ESRCH was accepted")

        group_fields = {
            100: {"stat": "Z", "lstart": "leader", "command": "zombie-leader"},
            101: {"stat": "S", "lstart": "descendant-a", "command": "live-a"},
            102: {"stat": "S", "lstart": "descendant-b", "command": "live-b"},
        }

        def group_field(process_id: int, field: str) -> str:
            return group_fields[process_id][field]

        def group_generation(process_id: int) -> str:
            if process_id == 100:
                raise runner.OwnerLeaseError("fixture zombie leader proc_pidinfo failure")
            return f"linux:{process_id}"

        runner._process_field = group_field
        runner._precise_generation_token = group_generation
        runner.os.getpgid = lambda _pid: 700
        runner.subprocess.check_output = lambda *_args, **_kwargs: "100 700\n101 700\n102 700\n"
        members = runner._process_group_members(700)
        assert [identity["pid"] for identity in members] == ["101", "102"]
        assert [identity["generation"] for identity in members] == ["linux:101", "linux:102"]

        saved_leader = {
            "pid": "100", "start": "leader", "generation": "linux:100",
            "command": "zombie-leader", "pgid": "700",
        }
        assert runner._leader_boundary_is_reserved(saved_leader) == "zombie"

        runner.sys.platform = "darwin"
        runner._verified_group_members = lambda *_args: []
        runner._signal_saved_process = lambda *_args, **_kwargs: None
        killpg_calls: list[tuple[int, int]] = []
        runner.os.killpg = lambda process_group_id, signum: killpg_calls.append(
            (process_group_id, signum)
        )
        untrusted_leader = {
            "pid": "701", "start": "leader", "generation": "darwin:1:1",
            "command": "leader", "pgid": "700",
        }
        try:
            runner._signal_verified_group_once(
                700, [], untrusted_leader, runner.signal.SIGTERM
            )
        except runner.OwnerLeaseError:
            pass
        else:
            raise AssertionError("Darwin group signal accepted a non-PGID leader")
        assert not killpg_calls
    finally:
        runner._precise_generation_token = original_generation
        runner._process_field = original_field
        runner.os.kill = original_kill
        runner._candidate_churn = original_candidate_churn
        runner.os.getpgid = original_getpgid
        runner.subprocess.check_output = original_check_output
        runner.ctypes.CDLL = original_cdll
        runner.sys.platform = original_platform
        runner._verified_group_members = original_verified_members
        runner._signal_saved_process = original_signal_saved_process
        runner.os.killpg = original_killpg


if len(sys.argv) == 2 and sys.argv[1] == "--pure-generation-focus":
    assert_precise_generation_boundary_fixtures()
    print("export command runner pure generation fixtures: ok")
    raise SystemExit(0)

assert_precise_generation_boundary_fixtures()


# 負fixtureのERRORは個別ログで検証し、正式exportの集約stdoutへreplayしない。
# ここはwrapperの個別呼び出し契約を固定するため、負fixtureのログ名とreplay引数を
# 同じ行で確認する。ERRORを広いallowlistで握り潰す回帰を防ぐ境界である。
export_script = EXPORT_SCRIPT.read_text(encoding="utf-8")
for negative_log in ("user_dir_mismatch.log", "unknown_phase.log"):
    calls = [line for line in export_script.splitlines() if f'"$LOG_DIR/{negative_log}"' in line and "run_export_command" in line]
    assert len(calls) == 1, f"負fixtureのrunner呼び出しが一意ではありません: {negative_log}"
    assert calls[0].split()[-2:] == ["no", "\\"], f"負fixtureのERRORを集約stdoutへreplayしています: {negative_log}"


# Policy and consumer ownership are source-level contracts.  The wrapper focus
# below exercises the production lifecycle; it must not be replaced by a
# hand-copied function fixture with incomplete set -u state.
runner_source = RUNNER.read_text(encoding="utf-8")
guard_source = GUARD_SCRIPT.read_text(encoding="utf-8")
assert 'DEFAULT_SURVIVOR_EXIT_POLICY = "strict"' in runner_source
assert 'PRESERVE_SURVIVOR_EXIT_POLICY = "preserve-original-on-verified-cleanup"' in runner_source
assert "unknown survivor exit policy" in runner_source
assert "--survivor-exit-policy preserve-original-on-verified-cleanup" in guard_source
assert "--survivor-exit-policy" not in export_script
assert "--runner-wrapper-focus" in export_script


def run_negative_log_contract(log_path: Path, expected_error: str) -> subprocess.CompletedProcess[bytes]:
    return subprocess.run(
        [sys.executable, str(NEGATIVE_LOG_CONTRACT), "--log", str(log_path), "--expected-error", expected_error],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        check=False,
    )


with tempfile.TemporaryDirectory(prefix="export-negative-log-contract-") as temporary:
    contract_root = Path(temporary)
    expected = "ERROR: EXPORT_LAUNCH_PREFLIGHT_FAILED: phase=create expected=/tmp/expected actual=/tmp/actual"
    valid_log = contract_root / "valid.log"
    valid_log.write_text(
        "normal output\n"
        f"{expected}\n"
        "WARNING: 2 ObjectDB instances were leaked at exit (run with `--verbose` for details).\n"
        "ERROR: 1 resources still in use at exit (run with --verbose for details).\n",
        encoding="utf-8",
    )
    assert run_negative_log_contract(valid_log, expected).returncode == 0
    invalid_fixtures = {
        "similar": valid_log.read_text(encoding="utf-8").replace("phase=create", "phase=created"),
        "extra-error": valid_log.read_text(encoding="utf-8") + "ERROR: injected unknown failure\n",
        "duplicate": valid_log.read_text(encoding="utf-8").replace(expected, f"{expected}\n{expected}"),
        "duplicate-resource-variants": valid_log.read_text(encoding="utf-8") + "ERROR: 1 resources still in use at exit.\n",
        "duplicate-objectdb": valid_log.read_text(encoding="utf-8") + "WARNING: 2 ObjectDB instances were leaked at exit (run with `--verbose` for details).\n",
        "unknown-warning": valid_log.read_text(encoding="utf-8") + "WARNING: injected unknown warning\n",
    }
    for name, content in invalid_fixtures.items():
        invalid_log = contract_root / f"{name}.log"
        invalid_log.write_text(content, encoding="utf-8")
        assert run_negative_log_contract(invalid_log, expected).returncode != 0, name


def invoke(
    log_path: Path,
    command: list[str],
    timeout: str = "2",
    grace: str = "0.1",
    echo: bool = False,
    survivor_exit_policy: str | None = None,
    environment: dict[str, str] | None = None,
) -> subprocess.CompletedProcess[bytes]:
    arguments = [
        sys.executable,
        str(RUNNER),
        "run",
        "--timeout-seconds",
        timeout,
        "--term-grace-seconds",
        grace,
        "--log",
        str(log_path),
    ]
    if echo:
        arguments.append("--echo")
    if survivor_exit_policy is not None:
        arguments.extend(["--survivor-exit-policy", survivor_exit_policy])
    arguments.extend(["--", *command])
    return subprocess.run(
        arguments,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        check=False,
        env=environment,
    )


def assert_process_gone(process_id: int) -> None:
    deadline = time.monotonic() + 3.0
    while time.monotonic() < deadline:
        try:
            os.kill(process_id, 0)
        except ProcessLookupError:
            return
        process_state = subprocess.run(
            ["ps", "-o", "stat=", "-p", str(process_id)],
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
            check=False,
        ).stdout.strip()
        if process_state.startswith("Z"):
            return
        time.sleep(0.02)
    raise AssertionError(f"descendant process survived cleanup: {process_id}")


def wait_for_active_runner(wrapper_id: int) -> None:
    deadline = time.monotonic() + 2.0
    while time.monotonic() < deadline:
        rows: list[tuple[int, int, str]] = []
        output = subprocess.run(
            ["ps", "-axo", "pid=,ppid=,command="],
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
            check=False,
        ).stdout
        for line in output.splitlines():
            fields = line.split(None, 2)
            if len(fields) != 3:
                continue
            try:
                rows.append((int(fields[0]), int(fields[1]), fields[2]))
            except ValueError:
                continue
        descendants = {wrapper_id}
        changed = True
        while changed:
            changed = False
            for process_id, parent_id, _command in rows:
                if parent_id in descendants and process_id not in descendants:
                    descendants.add(process_id)
                    changed = True
        if any(
            process_id in descendants
            and "export_command_runner.py run" in command
            for process_id, _parent_id, command in rows
        ):
            return
        time.sleep(0.02)
    raise AssertionError("active export command runner was not observed")


def descendant_command(ready: Path, marker: Path, pid_path: Path) -> list[str]:
    child_code = (
        "import os, pathlib, signal, time; "
        "signal.signal(signal.SIGTERM, signal.SIG_IGN); "
        f"pathlib.Path({str(pid_path)!r}).write_text(str(os.getpid())); "
        f"pathlib.Path({str(ready)!r}).write_text('ready'); "
        "time.sleep(10.0); "
        f"pathlib.Path({str(marker)!r}).write_text('orphan')"
    )
    parent_code = (
        "import subprocess, sys, time; "
        f"subprocess.Popen([sys.executable, '-c', {child_code!r}]); "
        "time.sleep(10)"
    )
    return [sys.executable, "-c", parent_code]


def early_exit_descendant_command(
    ready: Path,
    marker: Path,
    pid_path: Path,
    return_code: int,
) -> list[str]:
    child_code = (
        "import os, pathlib, signal, time; "
        "signal.signal(signal.SIGTERM, signal.SIG_IGN); "
        f"pathlib.Path({str(pid_path)!r}).write_text(str(os.getpid())); "
        f"pathlib.Path({str(ready)!r}).write_text('ready'); "
        "time.sleep(10.0); "
        f"pathlib.Path({str(marker)!r}).write_text('orphan')"
    )
    parent_code = (
        "import pathlib, subprocess, sys, time\n"
        f"ready = pathlib.Path({str(ready)!r})\n"
        f"subprocess.Popen([sys.executable, '-c', {child_code!r}])\n"
        "deadline = time.monotonic() + 2.0\n"
        "while not ready.exists() and time.monotonic() < deadline:\n"
        "    time.sleep(0.01)\n"
        f"raise SystemExit({return_code})\n"
    )
    return [sys.executable, "-c", parent_code]


def short_lived_descendant_command(ready: Path, marker: Path, pid_path: Path) -> list[str]:
    child_code = (
        "import os, pathlib, time; "
        f"pathlib.Path({str(pid_path)!r}).write_text(str(os.getpid())); "
        f"pathlib.Path({str(ready)!r}).write_text('ready'); "
        "time.sleep(0.05)"
    )
    parent_code = (
        "import subprocess, sys; "
        f"child = subprocess.Popen([sys.executable, '-c', {child_code!r}]); "
        "child.wait(); "
        "raise SystemExit(0)"
    )
    return [sys.executable, "-c", parent_code]


with tempfile.TemporaryDirectory(prefix="export-command-runner-test-") as temporary:
    root = Path(temporary)

    invalid_policy = invoke(
        root / "invalid-policy.log",
        [sys.executable, "-c", "raise SystemExit(0)"],
        survivor_exit_policy="unknown-policy",
    )
    assert invalid_policy.returncode == 125

    focus_parent = Path(tempfile.mkdtemp(prefix="tsuri_export_focus_parent.", dir="/private/tmp"))
    try:
        assert not list(focus_parent.iterdir())
        wrapper_focus = invoke(
            root / "wrapper_focus.log",
            ["bash", str(EXPORT_SCRIPT), "--runner-wrapper-focus"],
            timeout="30",
            grace="1",
            environment={**os.environ, "TSURI_EXPORT_FOCUS_PARENT": str(focus_parent)},
        )
        assert wrapper_focus.returncode == 0, wrapper_focus
        assert not list(focus_parent.iterdir())
        lifecycle_focus = invoke(
            root / "lifecycle_focus.log",
            ["bash", str(EXPORT_SCRIPT), "--spawn-window-focus"],
            timeout="30",
            grace="1",
            environment={**os.environ, "TSURI_EXPORT_FOCUS_PARENT": str(focus_parent)},
        )
        assert lifecycle_focus.returncode == 0, lifecycle_focus
        assert not list(focus_parent.iterdir())
    finally:
        shutil.rmtree(focus_parent, ignore_errors=True)

    success_log = root / "success.log"
    success = invoke(
        success_log,
        [sys.executable, "-c", "import sys; print('stdout'); print('stderr', file=sys.stderr)"],
        echo=True,
    )
    assert success.returncode == 0
    assert success_log.read_text().splitlines() == ["stderr", "stdout"] or set(success_log.read_text().splitlines()) == {"stdout", "stderr"}
    assert b"stdout" in success.stdout and b"stderr" in success.stdout

    silent_log = root / "silent.log"
    silent = invoke(
        silent_log,
        [sys.executable, "-c", "import sys; print('stdout'); print('stderr', file=sys.stderr)"],
    )
    assert silent.returncode == 0 and silent.stdout == b""
    assert set(silent_log.read_text().splitlines()) == {"stdout", "stderr"}

    nonzero_log = root / "nonzero.log"
    nonzero = invoke(nonzero_log, [sys.executable, "-c", "raise SystemExit(7)"])
    assert nonzero.returncode == 7 and nonzero_log.is_file()

    for label, parent_exit in (("early_success", 0), ("early_nonzero", 7)):
        early_ready = root / f"{label}_ready"
        early_marker = root / f"{label}_marker"
        early_pid_path = root / f"{label}.pid"
        early_log = root / f"{label}.log"
        early_result = invoke(
            early_log,
            early_exit_descendant_command(early_ready, early_marker, early_pid_path, parent_exit),
        )
        assert early_result.returncode == 125
        assert early_ready.is_file() and early_pid_path.is_file()
        assert "cleaned surviving owned process after command exit" in early_log.read_text()
        assert_process_gone(int(early_pid_path.read_text()))
        assert not early_marker.exists(), f"親exit {parent_exit}後のdescendantがmarkerを書きました"

    preserve_ready = root / "preserve_ready"
    preserve_marker = root / "preserve_marker"
    preserve_pid_path = root / "preserve.pid"
    preserve_log = root / "preserve.log"
    preserved = invoke(
        preserve_log,
        early_exit_descendant_command(preserve_ready, preserve_marker, preserve_pid_path, 0),
        survivor_exit_policy="preserve-original-on-verified-cleanup",
    )
    assert preserved.returncode == 0
    assert preserve_ready.is_file() and preserve_pid_path.is_file()
    assert "verified survivor cleanup; preserving command exit 0" in preserve_log.read_text()
    assert_process_gone(int(preserve_pid_path.read_text()))
    assert not preserve_marker.exists()

    short_ready = root / "short_lived_ready"
    short_marker = root / "short_lived_marker"
    short_pid_path = root / "short_lived.pid"
    short_log = root / "short_lived.log"
    short_result = invoke(
        short_log,
        short_lived_descendant_command(short_ready, short_marker, short_pid_path),
    )
    assert short_result.returncode == 0
    assert short_ready.is_file() and short_pid_path.is_file()
    assert_process_gone(int(short_pid_path.read_text()))
    assert not short_marker.exists()
    assert "surviving process group" not in short_log.read_text()

    binary_log = root / "binary.log"
    binary = invoke(
        binary_log,
        [sys.executable, "-c", "import os; os.write(1, b'partial\\xff')"],
        echo=True,
    )
    assert binary.returncode == 0
    assert binary_log.read_bytes() == b"partial\xff"
    assert "partial�" in binary.stdout.decode("utf-8")

    timeout_log = root / "timeout.log"
    timed_out = invoke(timeout_log, [sys.executable, "-c", "import time; time.sleep(10)"], timeout="0.1")
    assert timed_out.returncode == 124
    assert "timeout after 0.1s" in timeout_log.read_text()

    ready = root / "ready"
    marker = root / "orphan_marker"
    pid_path = root / "descendant.pid"
    descendant_log = root / "descendant.log"
    descendant = invoke(descendant_log, descendant_command(ready, marker, pid_path), timeout="0.3")
    assert descendant.returncode == 124 and ready.is_file() and pid_path.is_file()
    descendant_pid = int(pid_path.read_text())
    assert_process_gone(descendant_pid)
    assert not marker.exists(), "TERMを無視したdescendantがtimeout後にmarkerを書きました"

    interrupt_ready = root / "interrupt_ready"
    interrupt_marker = root / "interrupt_marker"
    interrupt_pid_path = root / "interrupt_descendant.pid"
    interrupt_log = root / "interrupt.log"
    runner_process = subprocess.Popen(
        [
            sys.executable,
            str(RUNNER),
            "run",
            "--timeout-seconds",
            "10",
            "--term-grace-seconds",
            "0.1",
            "--log",
            str(interrupt_log),
            "--",
            *descendant_command(interrupt_ready, interrupt_marker, interrupt_pid_path),
        ]
    )
    deadline = time.monotonic() + 2.0
    while not interrupt_ready.exists() and time.monotonic() < deadline:
        time.sleep(0.02)
    assert interrupt_ready.exists() and interrupt_pid_path.exists()
    runner_process.send_signal(signal.SIGTERM)
    assert runner_process.wait(timeout=5.0) == 128 + signal.SIGTERM
    assert_process_gone(int(interrupt_pid_path.read_text()))
    assert not interrupt_marker.exists(), "中断後にdescendantがmarkerを書きました"
    assert "interrupted by SIGTERM" in interrupt_log.read_text()

    for invalid in ("0", "-1", "nan", "inf"):
        invalid_result = subprocess.run(
            [sys.executable, str(RUNNER), "validate", f"fixture={invalid}"],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            check=False,
        )
        assert invalid_result.returncode == 2
    assert subprocess.run(
        [sys.executable, str(RUNNER), "validate", "setup=30", "export=900", "smoke=30", "grace=0.1"],
        check=False,
    ).returncode == 0

    # export wrapperへTERMをpid指定しても、active runnerへ転送してchild sessionを掃除する。
    wrapper_ready = root / "wrapper_ready"
    wrapper_marker = root / "wrapper_marker"
    wrapper_pid_path = root / "wrapper_descendant.pid"
    fake_godot = root / "fake_godot.py"
    fake_child_code = (
        "import os, pathlib, signal, time; "
        "signal.signal(signal.SIGTERM, signal.SIG_IGN); "
        f"pathlib.Path({str(wrapper_pid_path)!r}).write_text(str(os.getpid())); "
        f"pathlib.Path({str(wrapper_ready)!r}).write_text('ready'); "
        "time.sleep(10.0); "
        f"pathlib.Path({str(wrapper_marker)!r}).write_text('orphan')"
    )
    fake_godot.write_text(
        "#!/usr/bin/env python3\n"
        "import subprocess, sys, time\n"
        "if '--version' in sys.argv:\n"
        "    print('4.3.0.official.1')\n"
        "    raise SystemExit(0)\n"
        f"subprocess.Popen([sys.executable, '-c', {fake_child_code!r}])\n"
        "time.sleep(10)\n"
    )
    fake_godot.chmod(0o755)
    godot_home = root / "godot_home"
    (godot_home / "Library/Application Support/Godot/export_templates/4.3.0").mkdir(parents=True)
    (godot_home / "Library/Application Support/Godot/export_templates/4.3.0/macos.zip").write_bytes(b"fixture")
    build_root = Path(tempfile.mkdtemp(prefix="tsuri_quest_umi_export_runner_test_", dir="/tmp"))
    shutil.rmtree(build_root, ignore_errors=True)
    wrapper = subprocess.Popen(
        ["bash", str(EXPORT_SCRIPT)],
        env={
            **os.environ,
            "GODOT_BIN": str(fake_godot),
            "HOME": str(godot_home),
            "TSURI_EXPORT_BUILD_ROOT": str(build_root),
            "TSURI_EXPORT_SETUP_TIMEOUT_SECONDS": "10",
            "TSURI_EXPORT_TERM_GRACE_SECONDS": "0.1",
        },
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
    )
    deadline = time.monotonic() + 10.0
    while not wrapper_ready.exists() and time.monotonic() < deadline:
        time.sleep(0.02)
    assert wrapper_ready.exists() and wrapper_pid_path.exists()
    wait_for_active_runner(wrapper.pid)
    wrapper.send_signal(signal.SIGTERM)
    wrapper_output = wrapper.communicate(timeout=6.0)
    assert wrapper.returncode == 128 + signal.SIGTERM, wrapper_output
    assert_process_gone(int(wrapper_pid_path.read_text()))
    assert not wrapper_marker.exists(), "export wrapper中断後にdescendantがmarkerを書きました"
    shutil.rmtree(build_root, ignore_errors=True)

    # wrapperのsetup timeoutもrunnerの124を失わず、同じcleanup契約を通る。
    timeout_ready = root / "wrapper_timeout_ready"
    timeout_marker = root / "wrapper_timeout_marker"
    timeout_pid_path = root / "wrapper_timeout_descendant.pid"
    timeout_child_code = (
        "import os, pathlib, signal, time; "
        "signal.signal(signal.SIGTERM, signal.SIG_IGN); "
        f"pathlib.Path({str(timeout_pid_path)!r}).write_text(str(os.getpid())); "
        f"pathlib.Path({str(timeout_ready)!r}).write_text('ready'); "
        "time.sleep(10.0); "
        f"pathlib.Path({str(timeout_marker)!r}).write_text('orphan')"
    )
    fake_godot.write_text(
        "#!/usr/bin/env python3\n"
        "import subprocess, sys, time\n"
        f"subprocess.Popen([sys.executable, '-c', {timeout_child_code!r}])\n"
        "time.sleep(10)\n"
    )
    with tempfile.TemporaryDirectory(prefix="tsuri_quest_umi_export_timeout_", dir="/tmp") as timeout_build:
        timed_wrapper = subprocess.run(
            ["bash", str(EXPORT_SCRIPT)],
            env={
                **os.environ,
                "GODOT_BIN": str(fake_godot),
                "TSURI_EXPORT_BUILD_ROOT": timeout_build,
                "TSURI_EXPORT_SETUP_TIMEOUT_SECONDS": "0.3",
                "TSURI_EXPORT_TERM_GRACE_SECONDS": "0.1",
            },
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            check=False,
        )
    assert timed_wrapper.returncode == 124, timed_wrapper
    assert timeout_ready.exists() and timeout_pid_path.exists()
    assert_process_gone(int(timeout_pid_path.read_text()))
    assert not timeout_marker.exists(), "export wrapper timeout後にdescendantがmarkerを書きました"

process_contract = subprocess.run(
    ["bash", str(PERSIST_CONTRACT_SCRIPT), "--process-contract-focus"],
    stdout=subprocess.PIPE,
    stderr=subprocess.PIPE,
    check=False,
)
assert process_contract.returncode == 0, process_contract
assert b"process-contract-focus pass prefix-residue=0" in process_contract.stdout, process_contract.stdout
assert b"process focus consumer-cleanup-authority rc=0" in process_contract.stdout, process_contract.stdout
assert b"process focus runner-identity-negative rc=0" in process_contract.stdout, process_contract.stdout
assert b"title_exterior_process_handoff_contract: nested handoff env isolated" in process_contract.stdout, process_contract.stdout
assert b"title_exterior_process_handoff_contract: shebang transition verified" in process_contract.stdout, process_contract.stdout
assert b"persist signal refused TERM for an unverified outer runner identity" in PERSIST_SCRIPT.read_bytes()
expected_process_contract_diagnostics = (
    b"export_command_runner: handoff record already exists:",
    b"export_command_runner: handoff record parent contains a symlink:",
    b"export_command_runner: handoff record path is not a local regular-file target:",
    b"export_command_runner: fixture ordinary Popen failure",
)
for diagnostic in expected_process_contract_diagnostics:
    assert diagnostic in process_contract.stderr, (diagnostic, process_contract.stderr)
assert all(
    any(line.startswith(prefix) for prefix in expected_process_contract_diagnostics)
    for line in process_contract.stderr.splitlines()
), process_contract.stderr

print("export command runner self-test: ok")
