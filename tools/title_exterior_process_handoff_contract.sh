#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
fixture_root="$(mktemp -d /private/tmp/tsuri_title_process_handoff_contract.XXXXXX)"
log="$fixture_root/runner.log"
record="$fixture_root/handoff.json"
lease_path="$fixture_root/owner.lease"
lease_identity=""
handoff_expected="$fixture_root/expected_identity.json"
preexisting_regular_root=""
preexisting_symlink_root=""
isolation_root=""
transition_root=""
transition_runner_pid=""
transition_runner_start=""
transition_runner_parent=""
transition_runner_group=""
transition_runner_command=""
transition_target_pid=""
transition_target_start=""
transition_target_parent=""
transition_target_group=""
transition_target_command=""
transition_cleanup_failed=0
generation_root=""
generation_baseline_pid=""
generation_baseline_start=""
generation_baseline_group=""
generation_baseline_command=""
generation_baseline_parent=""
generation_baseline_signal=""
generation_new_pid=""
generation_new_start=""
generation_new_group=""
generation_new_command=""
generation_new_parent=""
generation_new_term=""
generation_cleanup_failed=0
lease_generation_focus=0
if [[ "${1:-}" == "--lease-generation-focus" && "$#" -eq 1 ]]; then
    lease_generation_focus=1
fi
baseline_scan_failure_focus=0
if [[ "${1:-}" == "--baseline-scan-failure-focus" && "$#" -eq 1 ]]; then
    baseline_scan_failure_focus=1
fi
short_lived_identity_focus=0
if [[ "${1:-}" == "--short-lived-identity-focus" && "$#" -eq 1 ]]; then
    short_lived_identity_focus=1
fi
cleanup() {
    local exit_status="$?"
    trap - EXIT HUP INT TERM
    [[ "$exit_status" == "0" ]] || transition_cleanup_failed=1
    if [[ "$generation_baseline_pid" =~ ^[0-9]+$ ]] && kill -0 "$generation_baseline_pid" 2>/dev/null; then
        generation_current_start="$(ps -o lstart= -p "$generation_baseline_pid" 2>/dev/null | sed 's/^ *//; s/ *$//' || true)"
        generation_current_group="$(ps -o pgid= -p "$generation_baseline_pid" 2>/dev/null | tr -d ' ' || true)"
        generation_current_command="$(ps -o command= -p "$generation_baseline_pid" 2>/dev/null | sed 's/^ *//; s/ *$//' || true)"
        if [[ "$generation_current_start" == "$generation_baseline_start" && "$generation_current_group" == "$generation_baseline_group" && "$generation_current_command" == "$generation_baseline_command" ]]; then
            kill -KILL "$generation_baseline_pid" 2>/dev/null || true
            wait "$generation_baseline_pid" 2>/dev/null || true
        else
            generation_cleanup_failed=1
        fi
    fi
    if [[ "$generation_new_pid" =~ ^[0-9]+$ ]] && kill -0 "$generation_new_pid" 2>/dev/null; then
        generation_current_start="$(ps -o lstart= -p "$generation_new_pid" 2>/dev/null | sed 's/^ *//; s/ *$//' || true)"
        generation_current_group="$(ps -o pgid= -p "$generation_new_pid" 2>/dev/null | tr -d ' ' || true)"
        generation_current_command="$(ps -o command= -p "$generation_new_pid" 2>/dev/null | sed 's/^ *//; s/ *$//' || true)"
        if [[ "$generation_current_start" == "$generation_new_start" && "$generation_current_group" == "$generation_new_group" && "$generation_current_command" == "$generation_new_command" ]]; then
            kill -KILL "$generation_new_pid" 2>/dev/null || true
            for _generation_attempt in $(seq 1 100); do
                generation_new_state="$(ps -o stat= -p "$generation_new_pid" 2>/dev/null | tr -d ' ' || true)"
                [[ -z "$generation_new_state" || "$generation_new_state" == Z* ]] && break
                sleep 0.01
            done
        else
            generation_cleanup_failed=1
        fi
    fi
    if [[ "$transition_target_pid" =~ ^[0-9]+$ && -n "$transition_target_start" && -n "$transition_target_group" ]] && kill -0 "$transition_target_pid" 2>/dev/null; then
        current_transition_target_start="$(ps -o lstart= -p "$transition_target_pid" 2>/dev/null | sed 's/^ *//; s/ *$//' || true)"
        current_transition_target_parent="$(ps -o ppid= -p "$transition_target_pid" 2>/dev/null | tr -d ' ' || true)"
        current_transition_target_group="$(ps -o pgid= -p "$transition_target_pid" 2>/dev/null | tr -d ' ' || true)"
        current_transition_target_command="$(ps -o command= -p "$transition_target_pid" 2>/dev/null | sed 's/^ *//; s/ *$//' || true)"
        current_transition_runner_start="$(ps -o lstart= -p "$transition_runner_pid" 2>/dev/null | sed 's/^ *//; s/ *$//' || true)"
        current_transition_runner_parent="$(ps -o ppid= -p "$transition_runner_pid" 2>/dev/null | tr -d ' ' || true)"
        current_transition_runner_group="$(ps -o pgid= -p "$transition_runner_pid" 2>/dev/null | tr -d ' ' || true)"
        current_transition_runner_command="$(ps -o command= -p "$transition_runner_pid" 2>/dev/null | sed 's/^ *//; s/ *$//' || true)"
        if [[ "$current_transition_target_start" == "$transition_target_start" && "$current_transition_target_parent" == "$transition_target_parent" && "$current_transition_target_group" == "$transition_target_group" && "$current_transition_target_command" == "$transition_target_command" && "$current_transition_runner_start" == "$transition_runner_start" && "$current_transition_runner_parent" == "$transition_runner_parent" && "$current_transition_runner_group" == "$transition_runner_group" && "$current_transition_runner_command" == "$transition_runner_command" ]]; then
            kill -KILL "$transition_target_pid" 2>/dev/null || true
        else
            transition_cleanup_failed=1
        fi
    fi
    if [[ "$transition_runner_pid" =~ ^[0-9]+$ && -n "$transition_runner_start" && -n "$transition_runner_group" ]] && kill -0 "$transition_runner_pid" 2>/dev/null; then
        current_transition_start="$(ps -o lstart= -p "$transition_runner_pid" 2>/dev/null | sed 's/^ *//; s/ *$//' || true)"
        current_transition_parent="$(ps -o ppid= -p "$transition_runner_pid" 2>/dev/null | tr -d ' ' || true)"
        current_transition_group="$(ps -o pgid= -p "$transition_runner_pid" 2>/dev/null | tr -d ' ' || true)"
        current_transition_command="$(ps -o command= -p "$transition_runner_pid" 2>/dev/null | sed 's/^ *//; s/ *$//' || true)"
        if [[ "$current_transition_start" == "$transition_runner_start" && "$current_transition_parent" == "$transition_runner_parent" && "$current_transition_group" == "$transition_runner_group" && "$current_transition_command" == "$transition_runner_command" ]]; then
            kill -KILL "$transition_runner_pid" 2>/dev/null || true
        else
            transition_cleanup_failed=1
        fi
        wait "$transition_runner_pid" 2>/dev/null || true
    fi
    [[ "$transition_cleanup_failed" == "0" ]] || exit_status=125
    [[ "$generation_cleanup_failed" == "0" ]] || exit_status=125
    if [[ "$exit_status" != "0" ]]; then
        cat "$log" >&2 2>/dev/null || true
    fi
	if [[ "$exit_status" == "0" && ! -e "$fixture_root/retain-root" ]]; then
		[[ -d "$fixture_root" && ! -L "$fixture_root" ]] && find "$fixture_root" -depth -delete
	else
		echo "handoff fixture failure root: $fixture_root" >&2
	fi
	for extra_root in "$preexisting_regular_root" "$preexisting_symlink_root"; do
		[[ -n "$extra_root" && -d "$extra_root" && ! -L "$extra_root" ]] || continue
		extra_real="$(cd "$extra_root" 2>/dev/null && pwd -P || true)"
		case "$(basename "$extra_real")" in
			tsuri_title_process_handoff_existing_regular.*|tsuri_title_process_handoff_existing_symlink.*) ;;
			*) continue ;;
		esac
		[[ "$extra_real" == "$extra_root" && "$(dirname "$extra_real")" == "/private/tmp" && "$(stat -f '%Su' "$extra_real" 2>/dev/null || true)" == "$(id -un)" ]] || continue
		find "$extra_real" -depth -delete
	done
    if [[ "$transition_cleanup_failed" == "0" && "$generation_cleanup_failed" == "0" ]]; then
        for extra_root in "$isolation_root" "$transition_root" "$generation_root"; do
			[[ -n "$extra_root" && -d "$extra_root" && ! -L "$extra_root" ]] || continue
			extra_real="$(cd "$extra_root" 2>/dev/null && pwd -P || true)"
            case "$(basename "$extra_real")" in
                tsuri_title_process_handoff_nested.*|tsuri_title_process_handoff_transition.*|tsuri_title_process_handoff_generation.*) ;;
				*) continue ;;
			esac
			[[ "$extra_real" == "$extra_root" && "$(dirname "$extra_real")" == "/private/tmp" && "$(stat -f '%Su' "$extra_real" 2>/dev/null || true)" == "$(id -un)" ]] || continue
			find "$extra_real" -depth -delete
		done
    else
        echo "handoff fixture cleanup identity mismatch; retaining owned roots: $isolation_root $transition_root $generation_root" >&2
    fi
	exit "$exit_status"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

lease_identity="$(python3 - "$lease_path" <<'PY'
import os
import stat
import sys

path = sys.argv[1]
flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0)
fd = os.open(path, flags, 0o600)
try:
    value = os.fstat(fd)
    assert value.st_uid == os.getuid() and stat.S_ISREG(value.st_mode)
    print(f"{value.st_dev}:{value.st_ino}")
finally:
    os.close(fd)
PY
)"

run_runner() {
    local record_path="$1" log_path="$2" runner_status
    set +e
    TSURI_EXPORT_COMMAND_RUNNER_HANDOFF_RECORD="$record_path" \
        TSURI_TITLE_GUARD_OWNER_LEASE_PATH="$lease_path" \
        TSURI_TITLE_GUARD_OWNER_LEASE_ID="$lease_identity" \
        TSURI_HANDOFF_EXPECTED="$handoff_expected" \
        python3 "$ROOT/tools/export_command_runner.py" run \
        --timeout-seconds 3 --term-grace-seconds 0.5 --log "$log_path" -- \
        python3 -c 'import json, os, pathlib, subprocess; pid=os.getpid(); expected={"pid":pid,"pgid":os.getpgid(pid),"start":subprocess.check_output(["ps","-o","lstart=","-p",str(pid)],text=True).strip(),"command":subprocess.check_output(["ps","-o","command=","-p",str(pid)],text=True).strip()}; pathlib.Path(os.environ["TSURI_HANDOFF_EXPECTED"]).write_text(json.dumps(expected, sort_keys=True)+chr(10))'
    runner_status=$?
    set -e
    return "$runner_status"
}

if [[ "$baseline_scan_failure_focus" == "1" ]]; then
    baseline_scan_failure_fixture="$fixture_root/baseline_scan_failure.py"
    baseline_scan_failure_result="$fixture_root/baseline_scan_failure.result"
    baseline_scan_failure_calls="$fixture_root/baseline_scan_failure.calls"
    baseline_scan_failure_popen="$fixture_root/baseline_scan_failure.popen"
    cat >"$baseline_scan_failure_fixture" <<'PY'
import importlib.util
import os
from pathlib import Path
import sys

root_value, runner_value, lease_value, lease_id, result_value, calls_value, popen_value = sys.argv[1:]
root = Path(root_value)
runner_path = Path(runner_value)
lease_path = Path(lease_value)
result_path = Path(result_value)
calls_path = Path(calls_value)
popen_path = Path(popen_value)
spec = importlib.util.spec_from_file_location("export_command_runner_fixture", runner_path)
assert spec is not None and spec.loader is not None
runner = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = runner
spec.loader.exec_module(runner)
os.environ[runner.OWNER_LEASE_PATH_ENV] = str(lease_path)
os.environ[runner.OWNER_LEASE_ID_ENV] = lease_id
os.environ.pop(runner.HANDOFF_RECORD_ENV, None)
calls = {"count": 0}

def fail_before_spawn(*_args, **_kwargs):
    calls["count"] += 1
    calls_path.write_text(str(calls["count"]), encoding="utf-8")
    raise runner.OwnerLeaseError("injected baseline lease scan failure")

def forbidden_popen(*_args, **_kwargs):
    popen_path.write_text("called", encoding="utf-8")
    raise AssertionError("Popen was reached after baseline scan failure")

runner.scan_owner_lease_holders = fail_before_spawn
runner.subprocess.Popen = forbidden_popen
status = runner.main([
    "run",
    "--timeout-seconds",
    "1",
    "--term-grace-seconds",
    "0.1",
    "--log",
    str(root / "unreachable.log"),
    "--",
    sys.executable,
    "-c",
    "raise SystemExit(99)",
])
result_path.write_text(str(status), encoding="utf-8")
assert status == runner.PROCESS_GROUP_CLEANUP_EXIT_CODE
assert calls["count"] == 1
assert not popen_path.exists()
PY
    if python3 "$baseline_scan_failure_fixture" "$fixture_root" "$ROOT/tools/export_command_runner.py" "$lease_path" "$lease_identity" "$baseline_scan_failure_result" "$baseline_scan_failure_calls" "$baseline_scan_failure_popen"; then
        baseline_scan_failure_status=0
    else
        baseline_scan_failure_status=$?
    fi
    if [[ "$baseline_scan_failure_status" != "0" || ! -s "$baseline_scan_failure_result" || "$(<"$baseline_scan_failure_result")" != "125" || ! -s "$baseline_scan_failure_calls" || "$(<"$baseline_scan_failure_calls")" != "1" || -e "$baseline_scan_failure_popen" || -e "$fixture_root/unreachable.log" ]]; then
        echo "baseline lease scan failure was not fail-closed before Popen" >&2
        exit 125
    fi
    if ! rg -q "\(holder\.pid, holder\.start\) not in baseline_exclusions" "$ROOT/tools/export_command_runner.py"; then
        echo "baseline lease exclusion is not keyed by pid/start" >&2
        exit 125
    fi
    echo "title_exterior_process_handoff_contract: baseline scan failure fail-closed rc125, Popen=0"
    exit 0
fi

if [[ "$short_lived_identity_focus" == "1" ]]; then
    short_lived_identity_fixture="$fixture_root/short_lived_identity.py"
    cat >"$short_lived_identity_fixture" <<'PY'
import importlib.util
import atexit
import json
import os
from pathlib import Path
import stat
import subprocess
import sys
import time

root_value, runner_value, lease_value, lease_id = sys.argv[1:]
root = Path(root_value)
runner_path = Path(runner_value)
lease_path = Path(lease_value)
fd = os.open(lease_path, os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0))
if fd != 9:
    os.dup2(fd, 9)
    os.close(fd)
lease_stat = os.fstat(9)
expected_device, expected_inode = (int(part) for part in lease_id.split(":", 1))
assert lease_stat.st_uid == os.getuid() and stat.S_ISREG(lease_stat.st_mode)
assert (lease_stat.st_dev, lease_stat.st_ino) == (expected_device, expected_inode)
os.environ["TSURI_TITLE_GUARD_OWNER_LEASE_PATH"] = str(lease_path)
os.environ["TSURI_TITLE_GUARD_OWNER_LEASE_ID"] = lease_id
os.environ.pop("TSURI_EXPORT_COMMAND_RUNNER_HANDOFF_RECORD", None)
spec = importlib.util.spec_from_file_location("short_lived_runner", runner_path)
assert spec is not None and spec.loader is not None
runner = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = runner
spec.loader.exec_module(runner)
fixture_original_kill = os.kill

def retire_verified_pair(pid, saved_identity, child=None):
    if not isinstance(pid, int) or not saved_identity:
        return False
    current = runner._process_identity(pid)
    if current is None:
        if child is not None:
            try:
                child.wait(timeout=2)
            except (subprocess.TimeoutExpired, ChildProcessError):
                return False
        return True
    if current["start"] != saved_identity["start"]:
        return False
    try:
        os.kill(pid, runner.signal.SIGKILL)
    except ProcessLookupError:
        pass
    for _attempt in range(200):
        state = runner._process_field(pid, "stat")
        if not state or state.startswith("Z"):
            break
        time.sleep(0.01)
    else:
        return False
    if child is not None:
        try:
            child.wait(timeout=2)
        except (subprocess.TimeoutExpired, ChildProcessError):
            return False
    return True

def reap_direct_child_exact(pid, saved_start):
    for _attempt in range(200):
        try:
            waited_pid, _status = os.waitpid(pid, os.WNOHANG)
        except ChildProcessError:
            return True
        if waited_pid == pid:
            return True
        current = runner._process_identity(pid)
        if current is not None and current["start"] == saved_start:
            if not runner._process_field(pid, "stat").startswith("Z"):
                fixture_original_kill(pid, runner.signal.SIGKILL)
        time.sleep(0.01)
    return False

holder_ready = root / "short-lived-baseline.ready"
holder_term = root / "short-lived-baseline.term"
holder_code = (
    "import pathlib, signal, sys, time; "
    "ready=pathlib.Path(sys.argv[1]); term=pathlib.Path(sys.argv[2]); "
    "signal.signal(signal.SIGTERM, lambda *_: term.write_text('unexpected')); "
    "signal.signal(signal.SIGHUP, lambda *_: term.write_text('unexpected')); "
    "ready.write_text(str(__import__('os').getpid())); time.sleep(30)"
)
baseline_holder = subprocess.Popen(
    [sys.executable, "-c", holder_code, str(holder_ready), str(holder_term)],
    pass_fds=(9,),
    start_new_session=True,
)
baseline_identity = runner._process_identity(baseline_holder.pid)
assert baseline_identity is not None
for _attempt in range(200):
    if holder_ready.exists():
        break
    time.sleep(0.01)
assert holder_ready.exists()

def cleanup_baseline_holder():
    if baseline_holder.poll() is None:
        retire_verified_pair(baseline_holder.pid, baseline_identity, baseline_holder)

atexit.register(cleanup_baseline_holder)

wait_counts = []
coordinators = []
detached_holder_pid = None
detached_holder_identity = None
detached_holder_record = root / "detached.identity.json"
original_wait_once = runner._CleanupCoordinator.wait_once
original_init = runner._CleanupCoordinator.__init__
original_reserve = runner._reserve_process_identity
original_group_members = runner._process_group_members
original_killpg = runner.os.killpg

def tracked_init(coordinator):
    original_init(coordinator)
    coordinators.append(coordinator)

def tracked_wait_once(coordinator, callback):
    wait_counts.append(1)
    return original_wait_once(coordinator, callback)

runner._CleanupCoordinator.__init__ = tracked_init
runner._CleanupCoordinator.wait_once = tracked_wait_once

def cleanup_detached_holder():
    identity = detached_holder_identity
    pid = detached_holder_pid
    if identity is None and detached_holder_record.exists():
        try:
            record = json.loads(detached_holder_record.read_text(encoding="utf-8"))
            pid = int(record["pid"])
            identity = {"start": record["start"], "pgid": record["pgid"]}
        except (OSError, ValueError, KeyError, json.JSONDecodeError):
            return
    if pid is not None and identity is not None:
        retire_verified_pair(pid, identity)

atexit.register(cleanup_detached_holder)

def wait_for_zombie(process_id):
    deadline = time.monotonic() + 2.0
    while time.monotonic() < deadline:
        if runner._process_is_zombie(process_id):
            return
        time.sleep(0.01)
    raise AssertionError(f"child did not reach zombie boundary: {process_id}")

def reserve_after_exit(process_id, _initial):
    wait_for_zombie(process_id)
    raise runner.ProcessIdentityReservationError("fixture immediate exit", None)

def reserve_while_live(_process_id, _initial):
    raise runner.ProcessIdentityReservationError("fixture live child", None)

phase_ready_log_path = None
phase_ready_ack = root / "phase-ready.ack"
phase_trace_target_checker = None

def reserve_phase_when_ready(process_id, _initial):
    """Publish the phase fixture's ownership boundary before injecting failure."""
    deadline = time.monotonic() + 2.0
    while time.monotonic() < deadline:
        try:
            direct_value = int(phase_direct_pid.read_text(encoding="utf-8").strip())
            holder_value = int(phase_holder_pid.read_text(encoding="utf-8").strip())
        except (OSError, ValueError):
            time.sleep(0.01)
            continue
        if direct_value != process_id:
            raise AssertionError(
                f"phase direct marker identity mismatch: {direct_value} != {process_id}"
            )
        if holder_value <= 0 or holder_value == direct_value:
            raise AssertionError(f"phase holder marker is invalid: {holder_value}")
        direct_state = runner._process_field(direct_value, "stat")
        holder_state = runner._process_field(holder_value, "stat")
        if (
            not direct_state
            or direct_state.startswith("Z")
            or not holder_state
            or holder_state.startswith("Z")
        ):
            time.sleep(0.01)
            continue
        if runner._process_field(direct_value, "pgid") != str(process_id):
            raise AssertionError("phase direct child did not reserve its own PGID")
        direct_start = runner._process_field(direct_value, "lstart")
        holder_start = runner._process_field(holder_value, "lstart")
        if not direct_start or not holder_start:
            time.sleep(0.01)
            continue
        if phase_trace_target_checker is None:
            raise AssertionError("phase signal tracer was not installed before readiness")
        if phase_trace_target_checker() != {direct_value, holder_value}:
            raise AssertionError("phase signal tracer did not recognize both holders")
        if phase_ready_log_path is None:
            raise AssertionError("phase log path was not registered before readiness")
        try:
            log_stat = os.stat(phase_ready_log_path, follow_symlinks=False)
        except OSError as error:
            raise AssertionError("phase log was not available before readiness") from error
        if log_stat.st_uid != os.getuid() or not stat.S_ISREG(log_stat.st_mode):
            raise AssertionError("phase log ownership/type is invalid")
        log_identity = f"{log_stat.st_dev}:{log_stat.st_ino}"
        lease_holders = runner.scan_owner_lease_holders(str(lease_path), lease_id)
        if not any(
            holder.pid == holder_value and holder.start == holder_start
            for holder in lease_holders
        ):
            time.sleep(0.01)
            continue
        secondary_holders = runner.scan_secondary_lease_holders(
            str(phase_ready_log_path), log_identity
        )
        if not any(
            holder.pid == holder_value and holder.start == holder_start
            for holder in secondary_holders
        ):
            time.sleep(0.01)
            continue
        phase_ready_ack.write_text(
            f"{process_id}:{direct_value}:{holder_value}\n", encoding="utf-8"
        )
        raise runner.ProcessIdentityReservationError("fixture phase ready", None)
    raise AssertionError("phase readiness timeout or identity mismatch")

def run_case(label, code, expected_status, reserve, scan_error=False, transient_term_scan=False):
    global phase_ready_log_path
    wait_counts.clear()
    case_log_path = root / f"{label}.log"
    if reserve is reserve_phase_when_ready:
        for ready_path in (phase_direct_pid, phase_holder_pid, phase_ready_ack):
            try:
                ready_path.unlink()
            except FileNotFoundError:
                pass
        phase_ready_log_path = case_log_path
    runner._reserve_process_identity = reserve
    original_owned_pgid_scan = runner._owned_pgid_has_live_members
    term_scan_calls = [0]
    if scan_error:
        def failed_group_scan(_group):
            raise runner.OwnerLeaseError("fixture group scan failure")
        runner._process_group_members = failed_group_scan
    else:
        runner._process_group_members = original_group_members
    if transient_term_scan:
        def fail_first_term_scan(_group):
            term_scan_calls[0] += 1
            if term_scan_calls[0] == 1:
                raise runner.OwnerLeaseError("fixture transient TERM scan failure")
            return original_owned_pgid_scan(_group)
        runner._owned_pgid_has_live_members = fail_first_term_scan
    try:
        status = runner.main([
            "run", "--timeout-seconds", "2", "--term-grace-seconds", "0.1",
            "--log", str(case_log_path), "--", sys.executable, "-c", code,
        ])
    finally:
        runner._reserve_process_identity = original_reserve
        runner._process_group_members = original_group_members
        runner._owned_pgid_has_live_members = original_owned_pgid_scan
    observation = {
        "label": label,
        "status": status,
        "coordinator": {
            "completed": coordinators[-1].completed,
            "result": coordinators[-1].result,
            "failure": coordinators[-1].failure,
            "wait_count": coordinators[-1].wait_count,
            "wait_completed": coordinators[-1].wait_completed,
            "term_group_ledger": sorted(coordinators[-1].term_group_ledger),
            "kill_group_ledger": sorted(coordinators[-1].kill_group_ledger),
            "term_process_ledger": sorted(coordinators[-1].term_process_ledger),
            "kill_process_ledger": sorted(coordinators[-1].kill_process_ledger),
            "term_direct_ledger": sorted(coordinators[-1].term_direct_ledger),
            "kill_direct_ledger": sorted(coordinators[-1].kill_direct_ledger),
            "group_unverified": {
                str(signum): sorted(groups)
                for signum, groups in coordinators[-1].group_unverified.items()
            },
        },
        "log": str(root / f"{label}.log"),
    }
    (root / f"{label}.observation.json").write_text(
        json.dumps(observation, sort_keys=True) + "\n", encoding="utf-8"
    )
    assert status == expected_status, (label, status)
    assert coordinators[-1].wait_count == 1, (label, coordinators[-1].wait_count)
    assert coordinators[-1].wait_completed, label
    assert coordinators[-1].completed and coordinators[-1].result, label
    if transient_term_scan:
        assert term_scan_calls[0] >= 2, (label, term_scan_calls[0])
    if expected_status != 125:
        assert not coordinators[-1].term_group_ledger, label
        assert not coordinators[-1].kill_group_ledger, label
        assert not coordinators[-1].term_process_ledger, label
        assert not coordinators[-1].kill_process_ledger, label
    return status
PY
    cat >>"$short_lived_identity_fixture" <<'PY'
immediate_exit_0_code="import sys; sys.exit(0)"
immediate_exit_7_code="import sys; sys.exit(7)"
killpg_calls=[]
def forbidden_killpg(*_args):
    killpg_calls.append(1)
    raise AssertionError("identity-less waitable child attempted group signal")
runner.os.killpg = forbidden_killpg
run_case("immediate-exit-0", immediate_exit_0_code, 0, reserve_after_exit)
run_case("immediate-exit-7", immediate_exit_7_code, 7, reserve_after_exit)
assert not killpg_calls
assert len(wait_counts) == 1
assert not holder_term.exists(), "baseline holder received signal during short-lived reap"

original_completion_state = runner._unreaped_child_completion_state
pending_calls = [0]
def interrupt_between_scans(process):
    pending_calls[0] += 1
    state = original_completion_state(process)
    if pending_calls[0] == 2:
        os.kill(os.getpid(), runner.signal.SIGTERM)
    return state
runner._reserve_process_identity = reserve_after_exit
runner._unreaped_child_completion_state = interrupt_between_scans
try:
    pending_status = runner.main([
        "run", "--timeout-seconds", "2", "--term-grace-seconds", "0.1",
        "--log", str(root / "pending-interrupt.log"), "--", sys.executable,
        "-c", immediate_exit_0_code,
    ])
finally:
    runner._reserve_process_identity = original_reserve
    runner._unreaped_child_completion_state = original_completion_state
runner.os.killpg = original_killpg
assert pending_status == 143
assert pending_calls[0] >= 2
assert coordinators[-1].wait_count == 1
assert coordinators[-1].wait_completed
assert coordinators[-1].completed and coordinators[-1].result
assert not coordinators[-1].term_group_ledger
assert not coordinators[-1].kill_group_ledger
assert not coordinators[-1].term_process_ledger
assert not coordinators[-1].kill_process_ledger
pending_log = (root / "pending-interrupt.log").read_text(encoding="utf-8")
assert "completion-short-lived status=0" in pending_log
assert "identity reservation fallback" not in pending_log
assert "cleanup coordinator failed" not in pending_log
assert not holder_term.exists(), "baseline holder received signal during pending interrupt cleanup"

live_pid = root / "live.pid"
live_code = f"import pathlib, os, time; pathlib.Path({str(live_pid)!r}).write_text(str(os.getpid())); time.sleep(30)"
phase_direct_pid = root / "phase-direct.pid"
phase_holder_pid = root / "phase-holder.pid"
phase_holder_code = (
    "import pathlib, signal, sys, time; "
    "path=pathlib.Path(sys.argv[1]); signal.signal(signal.SIGTERM, signal.SIG_IGN); "
    "path.write_text(str(__import__('os').getpid())); time.sleep(30)"
)
phase_direct_code = (
    f"import os, pathlib, signal, subprocess, sys, time; "
    f"direct=pathlib.Path({str(phase_direct_pid)!r}); "
    f"holder=pathlib.Path({str(phase_holder_pid)!r}); "
    "signal.signal(signal.SIGTERM, signal.SIG_IGN); direct.write_text(str(os.getpid())); "
    f"subprocess.Popen([sys.executable, '-c', {phase_holder_code!r}, str(holder)], pass_fds=(9,), start_new_session=True); "
    "time.sleep(0.2); "
    "time.sleep(30)"
)

def install_phase_signal_trace():
    global phase_trace_target_checker
    events = []
    original_kill = runner.os.kill
    original_killpg = runner.os.killpg
    def target_pids():
        values = set()
        for path in (phase_direct_pid, phase_holder_pid):
            try:
                values.add(int(path.read_text(encoding="utf-8")))
            except (OSError, ValueError):
                pass
        return values
    def traced_kill(pid, signum):
        if pid in target_pids():
            events.append(("pid", pid, signum, runner._process_field(pid, "lstart")))
        return original_kill(pid, signum)
    def traced_killpg(pgid, signum):
        events.append(("pgid", pgid, signum, ""))
        return original_killpg(pgid, signum)
    phase_trace_target_checker = target_pids
    runner.os.kill = traced_kill
    runner.os.killpg = traced_killpg
    return events, original_kill, original_killpg

phase_events, phase_original_kill, phase_original_killpg = install_phase_signal_trace()
run_case(
    "phase-group-scan-failure",
    phase_direct_code,
    125,
    reserve_phase_when_ready,
    scan_error=True,
)
runner.os.kill = phase_original_kill
runner.os.killpg = phase_original_killpg
assert not [event for event in phase_events if event[0] == "pgid"]
for phase_signum in (runner.signal.SIGTERM, runner.signal.SIGKILL):
    phase_pids = [event[1] for event in phase_events if event[2] == phase_signum]
    assert len(phase_pids) == 2, (phase_signum, phase_events)
    assert len(set(phase_pids)) == 2, (phase_signum, phase_events)
assert coordinators[-1].term_direct_ledger and coordinators[-1].kill_direct_ledger

phase_events, phase_original_kill, phase_original_killpg = install_phase_signal_trace()
run_case("phase-group-scan-success", phase_direct_code, 125, reserve_phase_when_ready)
runner.os.kill = phase_original_kill
runner.os.killpg = phase_original_killpg
for phase_signum in (runner.signal.SIGTERM, runner.signal.SIGKILL):
    assert len([event for event in phase_events if event[0] == "pgid" and event[2] == phase_signum]) == 1
    assert not [
        event for event in phase_events
        if event[0] == "pid" and event[1] == int(phase_direct_pid.read_text()) and event[2] == phase_signum
    ]

failure_events, failure_original_kill, failure_original_killpg = install_phase_signal_trace()
original_owned_pgid_scan = runner._owned_pgid_has_live_members
def persistent_final_scan_failure(_group):
    raise runner.OwnerLeaseError("fixture persistent final scan failure")
for ready_path in (phase_direct_pid, phase_holder_pid, phase_ready_ack):
    try:
        ready_path.unlink()
    except FileNotFoundError:
        pass
phase_ready_log_path = root / "persistent-final-scan-failure.log"
runner._reserve_process_identity = reserve_phase_when_ready
runner._process_group_members = original_group_members
runner._owned_pgid_has_live_members = persistent_final_scan_failure
try:
    failure_status = runner.main([
        "run", "--timeout-seconds", "2", "--term-grace-seconds", "0.1",
        "--log", str(root / "persistent-final-scan-failure.log"), "--",
        sys.executable, "-c", phase_direct_code,
    ])
finally:
    runner._reserve_process_identity = original_reserve
    runner._process_group_members = original_group_members
    runner._owned_pgid_has_live_members = original_owned_pgid_scan
    runner.os.kill = failure_original_kill
    runner.os.killpg = failure_original_killpg
failure_coordinator = coordinators[-1]
failure_observation = {
    "label": "persistent-final-scan-failure",
    "status": failure_status,
    "coordinator": {
        "completed": failure_coordinator.completed,
        "result": failure_coordinator.result,
        "failure": failure_coordinator.failure,
        "wait_count": failure_coordinator.wait_count,
        "wait_completed": failure_coordinator.wait_completed,
        "term_group_ledger": sorted(failure_coordinator.term_group_ledger),
        "kill_group_ledger": sorted(failure_coordinator.kill_group_ledger),
        "term_direct_ledger": sorted(failure_coordinator.term_direct_ledger),
        "kill_direct_ledger": sorted(failure_coordinator.kill_direct_ledger),
    },
    "log": str(root / "persistent-final-scan-failure.log"),
}
(root / "persistent-final-scan-failure.observation.json").write_text(
    json.dumps(failure_observation, sort_keys=True) + "\n", encoding="utf-8"
)
(root / "retain-root").write_text("persistent final scan evidence\n", encoding="utf-8")
assert failure_status == 125
assert failure_coordinator.completed and not failure_coordinator.result
assert failure_coordinator.failure and failure_coordinator.wait_count == 0
for event in failure_events:
    assert failure_events.count(event) == 1, (event, failure_events)
failure_direct_value = int(phase_direct_pid.read_text(encoding="utf-8"))
failure_direct_start = runner._process_field(failure_direct_value, "lstart")
assert failure_direct_start
assert reap_direct_child_exact(failure_direct_value, failure_direct_start)
failure_holder_value = int(phase_holder_pid.read_text(encoding="utf-8"))
failure_holder_start = runner._process_field(failure_holder_value, "lstart")
if failure_holder_start:
    assert retire_verified_pair(failure_holder_value, {"start": failure_holder_start})

original_popen = runner.subprocess.Popen
def is_managed_spawn(args, kwargs):
    return (
        kwargs.get("start_new_session") is True
        and kwargs.get("preexec_fn") is runner._unblock_handled_signals_in_child
    )

def assert_regular_log(path):
    log_stat = os.stat(path, follow_symlinks=False)
    assert stat.S_ISREG(log_stat.st_mode), path

previous_handlers = {
    signum: runner.signal.getsignal(signum) for signum in runner.HANDLED_SIGNALS
}
previous_mask = runner.signal.pthread_sigmask(runner.signal.SIG_BLOCK, [])
pending_popen_calls = [0]
def pending_popen_failure(*args, **kwargs):
    if not is_managed_spawn(args, kwargs):
        return original_popen(*args, **kwargs)
    pending_popen_calls[0] += 1
    fixture_original_kill(os.getpid(), runner.signal.SIGTERM)
    raise OSError("fixture Popen failure with pending signal")
runner.subprocess.Popen = pending_popen_failure
pending_log_path = root / "popen-pending.log"
try:
    pending_popen_status = runner.main([
        "run", "--timeout-seconds", "1", "--term-grace-seconds", "0.1",
        "--log", str(pending_log_path), "--", sys.executable,
        "-c", immediate_exit_0_code,
    ])
finally:
    runner.subprocess.Popen = original_popen
assert pending_popen_status == 143
assert pending_popen_calls[0] == 1
assert_regular_log(pending_log_path)
pending_popen_coordinator = coordinators[-1]
assert pending_popen_coordinator.interrupt_dispatched
assert pending_popen_coordinator.wait_count == 0
assert pending_popen_coordinator.completed and pending_popen_coordinator.result
assert runner.signal.pthread_sigmask(runner.signal.SIG_BLOCK, []) == previous_mask
assert all(runner.signal.getsignal(signum) == handler for signum, handler in previous_handlers.items())

ordinary_popen_calls = [0]
def ordinary_popen_failure(*args, **kwargs):
    if not is_managed_spawn(args, kwargs):
        return original_popen(*args, **kwargs)
    ordinary_popen_calls[0] += 1
    raise OSError("fixture ordinary Popen failure")
runner.subprocess.Popen = ordinary_popen_failure
ordinary_log_path = root / "popen-ordinary.log"
try:
    ordinary_popen_status = runner.main([
        "run", "--timeout-seconds", "1", "--term-grace-seconds", "0.1",
        "--log", str(ordinary_log_path), "--", sys.executable,
        "-c", immediate_exit_0_code,
    ])
finally:
    runner.subprocess.Popen = original_popen
assert ordinary_popen_status == 2
assert ordinary_popen_calls[0] == 1
assert_regular_log(ordinary_log_path)
assert coordinators[-1].wait_count == 0
assert runner.signal.pthread_sigmask(runner.signal.SIG_BLOCK, []) == previous_mask
assert all(runner.signal.getsignal(signum) == handler for signum, handler in previous_handlers.items())

run_case(
    "emergency-transient-term-scan",
    live_code,
    125,
    reserve_while_live,
    transient_term_scan=True,
)
assert not holder_term.exists(), "baseline holder received signal during transient scan"

run_case("identity-live-fallback", live_code, 125, reserve_while_live)
assert live_pid.exists()

scan_pid = root / "scan.pid"
scan_code = f"import pathlib, os, time; pathlib.Path({str(scan_pid)!r}).write_text(str(os.getpid())); time.sleep(30)"
run_case("identity-scan-error", scan_code, 125, reserve_while_live, scan_error=True)

detached_pid = root / "detached.pid"
detached_ready = root / "detached.ready"
detached_term = root / "detached.term"
detached_holder_code = (
    "import pathlib, signal, sys, time; "
    "ready=pathlib.Path(sys.argv[1]); term=pathlib.Path(sys.argv[2]); "
    "signal.signal(signal.SIGTERM, lambda *_: term.write_text('term')); "
    "ready.write_text(str(__import__('os').getpid())); time.sleep(30)"
)
detached_code = (
    f"import json, os, pathlib, subprocess, sys, time; "
    f"pid=pathlib.Path({str(detached_pid)!r}); "
    f"record=pathlib.Path({str(detached_holder_record)!r}); "
    f"child=subprocess.Popen([sys.executable, '-c', {detached_holder_code!r}, {str(detached_ready)!r}, {str(detached_term)!r}], pass_fds=(9,), start_new_session=True); "
    "pid.write_text(str(child.pid)); "
    "record.write_text(json.dumps({'pid': child.pid, 'start': subprocess.check_output(['ps', '-o', 'lstart=', '-p', str(child.pid)], text=True).strip(), 'pgid': os.getpgid(child.pid)}) + chr(10)); "
    "time.sleep(0.1)"
)
run_case("identity-detached-holder", detached_code, 125, reserve_after_exit)
detached_record = json.loads(detached_holder_record.read_text(encoding="utf-8"))
detached_holder_pid = int(detached_record["pid"])
detached_holder_identity = {
    "start": detached_record["start"],
    "pgid": detached_record["pgid"],
}
assert detached_pid.exists() and detached_term.exists()
detached_pid_value = int(detached_pid.read_text())
state = ""
for _attempt in range(200):
    state = subprocess.run(
        ["ps", "-o", "stat=", "-p", str(detached_pid_value)],
        text=True,
        capture_output=True,
        check=False,
    ).stdout.strip()
    if not state:
        break
    time.sleep(0.01)
assert not state, f"detached holder residue: {state}"

baseline_holder.kill()
baseline_holder.wait()
assert not holder_term.exists()
PY
    if python3 "$short_lived_identity_fixture" "$fixture_root" "$ROOT/tools/export_command_runner.py" "$lease_path" "$lease_identity"; then
        short_lived_identity_status=0
    else
        short_lived_identity_status=$?
    fi
    if [[ "$short_lived_identity_status" != "0" ]]; then
        echo "short-lived identity focus failed rc=$short_lived_identity_status" >&2
        exit 125
    fi
    echo "title_exterior_process_handoff_contract: short-lived identity completion/fallback focus pass"
    exit 0
fi

run_runner "$record" "$log"
[[ -s "$record" ]]
python3 - "$record" "$lease_path" "$lease_identity" <<'PY'
import json
import sys

record = json.loads(open(sys.argv[1], encoding="utf-8").read())
expected = json.loads(open(sys.argv[1].replace("handoff.json", "expected_identity.json"), encoding="utf-8").read())
assert set(record) == {"command", "lease", "lease_id", "pgid", "pid", "ppid", "start"}
assert all(isinstance(record[key], int) and record[key] > 0 for key in ("pid", "pgid", "ppid"))
assert record["start"] and record["command"]
assert {key: record[key] for key in ("pid", "pgid", "start", "command")} == expected
assert record["lease"] == sys.argv[2]
assert record["lease_id"] == sys.argv[3]
PY

isolation_root="$(mktemp -d /private/tmp/tsuri_title_process_handoff_nested.XXXXXX)"
isolation_record="$isolation_root/handoff.json"
isolation_outer_log="$isolation_root/outer.log"
isolation_nested_log="$isolation_root/nested.log"
isolation_env_marker="$isolation_root/child-handoff-env"
isolation_nested_status="$isolation_root/nested.status"
isolation_nested_stderr="$isolation_root/nested.stderr"
isolation_child="$isolation_root/child.py"
cat >"$isolation_child" <<'PY'
import os
import pathlib
import stat
import subprocess
import sys

marker, nested_status, nested_stderr, nested_log, runner = map(pathlib.Path, sys.argv[1:])
handoff_key = "TSURI_EXPORT_COMMAND_RUNNER_HANDOFF_RECORD"
lease_path = os.environ.get("TSURI_TITLE_GUARD_OWNER_LEASE_PATH", "")
lease_id = os.environ.get("TSURI_TITLE_GUARD_OWNER_LEASE_ID", "")
if handoff_key in os.environ or not lease_path or not lease_id:
    marker.write_text("invalid", encoding="utf-8")
    raise SystemExit(21)
try:
    expected_device, expected_inode = (int(part) for part in lease_id.split(":", 1))
    path_stat = os.stat(lease_path, follow_symlinks=False)
    fd_stat = os.fstat(9)
except (OSError, ValueError):
    marker.write_text("lease-fd9-invalid", encoding="utf-8")
    raise SystemExit(22)
if (
    path_stat.st_uid != os.getuid()
    or fd_stat.st_uid != os.getuid()
    or not stat.S_ISREG(path_stat.st_mode)
    or not stat.S_ISREG(fd_stat.st_mode)
    or (path_stat.st_dev, path_stat.st_ino) != (expected_device, expected_inode)
    or (fd_stat.st_dev, fd_stat.st_ino) != (expected_device, expected_inode)
):
    marker.write_text("lease-fd9-mismatch", encoding="utf-8")
    raise SystemExit(23)
nested_environment = os.environ.copy()
nested = subprocess.run(
    [
        sys.executable,
        str(runner),
        "run",
        "--timeout-seconds",
        "3",
        "--term-grace-seconds",
        "0.5",
        "--log",
        str(nested_log),
        "--",
        sys.executable,
        "-c",
        "import sys; sys.exit(0)",
    ],
    stdout=subprocess.PIPE,
    stderr=subprocess.PIPE,
    check=False,
    env=nested_environment,
)
nested_status.write_text(str(nested.returncode), encoding="utf-8")
nested_stderr.write_bytes(nested.stderr)
if nested.returncode != 0:
    marker.write_text("nested-failed", encoding="utf-8")
    raise SystemExit(nested.returncode)
marker.write_text("nested-complete-with-lease", encoding="utf-8")
raise SystemExit(nested.returncode)
PY
set +e
TSURI_EXPORT_COMMAND_RUNNER_HANDOFF_RECORD="$isolation_record" \
    TSURI_TITLE_GUARD_OWNER_LEASE_PATH="$lease_path" \
    TSURI_TITLE_GUARD_OWNER_LEASE_ID="$lease_identity" \
    python3 "$ROOT/tools/export_command_runner.py" run \
    --timeout-seconds 5 --term-grace-seconds 0.5 --log "$isolation_outer_log" -- \
    python3 "$isolation_child" "$isolation_env_marker" "$isolation_nested_status" "$isolation_nested_stderr" "$isolation_nested_log" "$ROOT/tools/export_command_runner.py"
isolation_status=$?
set -e
if [[ "$isolation_status" != "0" ]]; then
    echo "handoff nested isolation outer runner failed rc=$isolation_status; retaining $isolation_root" >&2
    cat "$isolation_outer_log" >&2 2>/dev/null || true
    exit 125
fi
if [[ ! -s "$isolation_env_marker" || "$(<"$isolation_env_marker")" != "nested-complete-with-lease" || ! -s "$isolation_nested_status" || "$(<"$isolation_nested_status")" != "0" || ! -e "$isolation_outer_log" || ! -e "$isolation_nested_log" || ! -e "$isolation_nested_stderr" || -s "$isolation_nested_stderr" ]]; then
    echo "handoff nested isolation evidence incomplete; retaining $isolation_root" >&2
    for isolation_evidence in "$isolation_env_marker" "$isolation_nested_status" "$isolation_nested_stderr" "$isolation_outer_log" "$isolation_nested_log"; do
        if [[ -e "$isolation_evidence" ]]; then
            echo "[$isolation_evidence]" >&2
            sed -n '1,80p' "$isolation_evidence" >&2 || true
        else
            echo "[$isolation_evidence] MISSING" >&2
        fi
    done
    exit 125
fi
if rg -q 'handoff record already exists' "$isolation_outer_log" "$isolation_nested_log" "$isolation_nested_stderr"; then
    echo "nested runner republished the outer handoff record; retaining $isolation_root" >&2
    exit 125
fi
if [[ "$(find "$isolation_root" -type f -name handoff.json -print | wc -l | tr -d ' ')" != "1" ]]; then
    echo "nested isolation handoff count was not exactly one; retaining $isolation_root" >&2
    exit 125
fi
echo "title_exterior_process_handoff_contract: nested handoff env isolated"

if [[ "$lease_generation_focus" == "1" ]]; then
generation_root="$(mktemp -d /private/tmp/tsuri_title_process_handoff_generation.XXXXXX)"
generation_baseline_script="$generation_root/baseline.py"
generation_holder_script="$generation_root/holder.py"
generation_child_script="$generation_root/spawn_holder.py"
generation_baseline_ready="$generation_root/baseline.ready"
generation_baseline_signal="$generation_root/baseline.term"
generation_new_ready="$generation_root/new.ready"
generation_new_pid_file="$generation_root/new.pid"
generation_new_identity="$generation_root/new.identity"
generation_new_term="$generation_root/new.term"
generation_log="$generation_root/runner.log"
cat >"$generation_baseline_script" <<'PY'
import os
import pathlib
import signal
import stat
import sys
import time

lease_path_value, lease_id, ready_value, term_marker_value = sys.argv[1:]
lease_path = pathlib.Path(lease_path_value)
ready = pathlib.Path(ready_value)
term_marker = pathlib.Path(term_marker_value)
expected_device, expected_inode = (int(part) for part in lease_id.split(":", 1))
fd = os.open(lease_path, os.O_RDONLY)
if fd != 9:
    os.dup2(fd, 9)
    os.close(fd)
path_stat = os.stat(lease_path, follow_symlinks=False)
fd_stat = os.fstat(9)
if (
    path_stat.st_uid != os.getuid()
    or fd_stat.st_uid != os.getuid()
    or not stat.S_ISREG(path_stat.st_mode)
    or not stat.S_ISREG(fd_stat.st_mode)
    or (fd_stat.st_dev, fd_stat.st_ino) != (expected_device, expected_inode)
):
    raise SystemExit(31)
signal.signal(signal.SIGTERM, lambda _signum, _frame: term_marker.write_text("unexpected", encoding="utf-8"))
signal.signal(signal.SIGHUP, lambda _signum, _frame: term_marker.write_text("unexpected", encoding="utf-8"))
ready.write_text(str(os.getpid()), encoding="utf-8")
while True:
    time.sleep(0.05)
PY
cat >"$generation_holder_script" <<'PY'
import os
import pathlib
import signal
import sys
import time

ready, term_marker = map(pathlib.Path, sys.argv[1:])
signal.signal(signal.SIGTERM, lambda _signum, _frame: term_marker.write_text("term", encoding="utf-8"))
ready.write_text(str(os.getpid()), encoding="utf-8")
while True:
    time.sleep(0.05)
PY
cat >"$generation_child_script" <<'PY'
import json
import pathlib
import subprocess
import sys
import time

holder, ready, pid_file, identity_file, new_term = map(pathlib.Path, sys.argv[1:])
child = subprocess.Popen(
    [sys.executable, str(holder), str(ready), str(new_term)],
    close_fds=True,
    pass_fds=(9,),
    start_new_session=True,
)
pid = child.pid
fields = {
    "pid": pid,
    "start": subprocess.check_output(["ps", "-o", "lstart=", "-p", str(pid)], text=True).strip(),
    "parent": subprocess.check_output(["ps", "-o", "ppid=", "-p", str(pid)], text=True).strip(),
    "group": subprocess.check_output(["ps", "-o", "pgid=", "-p", str(pid)], text=True).strip(),
    "command": subprocess.check_output(["ps", "-o", "command=", "-p", str(pid)], text=True).strip(),
}
pid_file.write_text(str(pid), encoding="utf-8")
identity_file.write_text(json.dumps(fields, sort_keys=True) + "\n", encoding="utf-8")
for _attempt in range(200):
    if ready.exists():
        break
    time.sleep(0.01)
if not ready.exists():
    raise SystemExit(32)
PY
set +e
python3 "$generation_baseline_script" "$lease_path" "$lease_identity" "$generation_baseline_ready" "$generation_baseline_signal" &
generation_baseline_pid=$!
set -e
for _generation_attempt in $(seq 1 200); do
    [[ -s "$generation_baseline_ready" ]] && break
    kill -0 "$generation_baseline_pid" 2>/dev/null || break
    sleep 0.01
done
if [[ ! -s "$generation_baseline_ready" ]]; then
    echo "lease generation baseline did not become ready" >&2
    exit 125
fi
generation_baseline_start="$(ps -o lstart= -p "$generation_baseline_pid" 2>/dev/null | sed 's/^ *//; s/ *$//' || true)"
generation_baseline_parent="$(ps -o ppid= -p "$generation_baseline_pid" 2>/dev/null | tr -d ' ' || true)"
generation_baseline_group="$(ps -o pgid= -p "$generation_baseline_pid" 2>/dev/null | tr -d ' ' || true)"
generation_baseline_command="$(ps -o command= -p "$generation_baseline_pid" 2>/dev/null | sed 's/^ *//; s/ *$//' || true)"
if [[ -z "$generation_baseline_start" || "$generation_baseline_parent" != "$$" || -z "$generation_baseline_group" || -z "$generation_baseline_command" ]]; then
    echo "lease generation baseline identity reservation failed" >&2
    exit 125
fi
set +e
TSURI_TITLE_GUARD_OWNER_LEASE_PATH="$lease_path" \
    TSURI_TITLE_GUARD_OWNER_LEASE_ID="$lease_identity" \
    python3 "$ROOT/tools/export_command_runner.py" run \
    --timeout-seconds 5 --term-grace-seconds 0.2 --log "$generation_log" -- \
    python3 "$generation_child_script" "$generation_holder_script" "$generation_new_ready" "$generation_new_pid_file" "$generation_new_identity" "$generation_new_term"
generation_status=$?
set -e
if [[ ! -s "$generation_new_identity" || ! -s "$generation_new_pid_file" ]]; then
    echo "lease generation detached holder identity was not recorded" >&2
    exit 125
fi
IFS=$'\t' read -r generation_new_pid generation_new_start generation_new_parent generation_new_group generation_new_command < <(
    python3 - "$generation_new_identity" <<'PY'
import json
import sys

fields = json.load(open(sys.argv[1], encoding="utf-8"))
print("\t".join(str(fields[key]) for key in ("pid", "start", "parent", "group", "command")))
PY
)
if [[ "$generation_status" != "125" ]]; then
    echo "lease generation expected survivor cleanup rc=125, got rc=$generation_status" >&2
    exit 125
fi
if [[ ! -s "$generation_new_term" ]]; then
    echo "lease generation detached holder did not receive TERM" >&2
    exit 125
fi
generation_current_start="$(ps -o lstart= -p "$generation_baseline_pid" 2>/dev/null | sed 's/^ *//; s/ *$//' || true)"
generation_current_group="$(ps -o pgid= -p "$generation_baseline_pid" 2>/dev/null | tr -d ' ' || true)"
generation_current_command="$(ps -o command= -p "$generation_baseline_pid" 2>/dev/null | sed 's/^ *//; s/ *$//' || true)"
if ! kill -0 "$generation_baseline_pid" 2>/dev/null || [[ "$generation_current_start" != "$generation_baseline_start" || "$generation_current_group" != "$generation_baseline_group" || "$generation_current_command" != "$generation_baseline_command" || -e "$generation_baseline_signal" ]]; then
    echo "lease generation baseline holder was not preserved without signal" >&2
    exit 125
fi
for _generation_attempt in $(seq 1 200); do
    generation_new_state="$(ps -o stat= -p "$generation_new_pid" 2>/dev/null | tr -d ' ' || true)"
    [[ -z "$generation_new_state" ]] && break
    sleep 0.01
done
if [[ -n "$generation_new_state" ]]; then
    echo "lease generation detached holder remained: $generation_new_state" >&2
    exit 125
fi
echo "title_exterior_process_handoff_contract: lease generation baseline preserved, new holder cleaned"
fi
if [[ "$lease_generation_focus" == "1" ]]; then
    exit 0
fi

transition_root="$(mktemp -d /private/tmp/tsuri_title_process_handoff_transition.XXXXXX)"
transition_record="$transition_root/handoff.json"
transition_gate="$transition_root/release"
transition_ready="$transition_root/ready"
transition_target="$transition_root/target.py"
transition_shell="$transition_root/target.sh"
transition_log="$transition_root/runner.log"
cat >"$transition_target" <<'PY'
import pathlib
import sys
import time

pathlib.Path(sys.argv[1]).write_text("exec-reached", encoding="utf-8")
time.sleep(1)
PY
cat >"$transition_shell" <<'SH'
#!/bin/sh
while [ ! -e "$1" ]; do sleep 0.01; done
exec python3 "$2" "$3"
SH
chmod 700 "$transition_shell"
set +e
TSURI_EXPORT_COMMAND_RUNNER_HANDOFF_RECORD="$transition_record" \
    TSURI_TITLE_GUARD_OWNER_LEASE_PATH="$lease_path" \
    TSURI_TITLE_GUARD_OWNER_LEASE_ID="$lease_identity" \
    python3 "$ROOT/tools/export_command_runner.py" run \
    --timeout-seconds 5 --term-grace-seconds 0.5 --log "$transition_log" -- \
    sh "$transition_shell" "$transition_gate" "$transition_target" "$transition_ready" &
transition_runner_pid=$!
set -e
transition_runner_start="$(ps -o lstart= -p "$transition_runner_pid" 2>/dev/null | sed 's/^ *//; s/ *$//' || true)"
transition_runner_parent="$(ps -o ppid= -p "$transition_runner_pid" 2>/dev/null | tr -d ' ' || true)"
transition_runner_group="$(ps -o pgid= -p "$transition_runner_pid" 2>/dev/null | tr -d ' ' || true)"
transition_runner_command="$(ps -o command= -p "$transition_runner_pid" 2>/dev/null | sed 's/^ *//; s/ *$//' || true)"
for _attempt in $(seq 1 200); do
    [[ -s "$transition_record" ]] && break
    kill -0 "$transition_runner_pid" 2>/dev/null || break
    sleep 0.01
done
[[ -s "$transition_record" && -n "$transition_runner_start" && -n "$transition_runner_group" ]]
transition_fields="$(python3 -c 'import json,sys; r=json.load(open(sys.argv[1], encoding="utf-8")); assert r["lease"] == sys.argv[2] and r["pid"] > 0 and r["pgid"] > 0 and r["ppid"] > 0; print("\t".join(str(r[k]) for k in ("pid", "start", "ppid", "pgid", "command")))' "$transition_record" "$lease_path")"
IFS=$'\t' read -r transition_target_pid transition_target_start transition_target_parent transition_target_group transition_saved_command <<<"$transition_fields"
transition_target_command="$transition_saved_command"
[[ "$transition_target_pid" =~ ^[0-9]+$ && -n "$transition_target_start" && "$transition_target_parent" =~ ^[0-9]+$ && "$transition_target_group" =~ ^[0-9]+$ && -n "$transition_saved_command" ]]
: >"$transition_gate"
for _attempt in $(seq 1 200); do
    [[ -s "$transition_ready" ]] && break
    kill -0 "$transition_target_pid" 2>/dev/null || break
    sleep 0.01
done
[[ -s "$transition_ready" ]]
transition_current_start="$(ps -o lstart= -p "$transition_target_pid" 2>/dev/null | sed 's/^ *//; s/ *$//' || true)"
transition_current_parent="$(ps -o ppid= -p "$transition_target_pid" 2>/dev/null | tr -d ' ' || true)"
transition_current_group="$(ps -o pgid= -p "$transition_target_pid" 2>/dev/null | tr -d ' ' || true)"
transition_current_command="$(ps -o command= -p "$transition_target_pid" 2>/dev/null | sed 's/^ *//; s/ *$//' || true)"
[[ "$transition_current_start" == "$transition_target_start" ]]
[[ "$transition_current_parent" == "$transition_target_parent" ]]
[[ "$transition_current_group" == "$transition_target_group" ]]
[[ "$transition_current_command" != "$transition_saved_command" && "$transition_current_command" == *"target.py"* ]]
set +e
wait "$transition_runner_pid"
transition_status=$?
set -e
transition_runner_pid=""
[[ "$transition_status" == "0" ]]
! rg -q 'handoff record already exists' "$transition_log"
echo "title_exterior_process_handoff_contract: shebang transition verified"

preexisting_regular_root="$(mktemp -d /private/tmp/tsuri_title_process_handoff_existing_regular.XXXXXX)"
preexisting="$preexisting_regular_root/handoff.json"
printf '%s\n' sentinel >"$preexisting"
if run_runner "$preexisting" "$fixture_root/preexisting.log"; then
    preexisting_status=0
else
    preexisting_status=$?
fi
[[ "$preexisting_status" != "0" ]]
[[ "$(<"$preexisting")" == sentinel ]]

external_root="$(mktemp -d /private/tmp/tsuri_handoff_external.XXXXXX)"
external_record="$external_root/handoff.json"
set +e
TSURI_EXPORT_COMMAND_RUNNER_HANDOFF_RECORD="$external_record" \
    python3 "$ROOT/tools/export_command_runner.py" run --timeout-seconds 3 --term-grace-seconds 0.5 --log "$fixture_root/external.log" -- \
    python3 -c 'import time; time.sleep(0.2)'
external_status=$?
set -e
[[ "$external_status" != "0" ]]
[[ ! -e "$external_record" && ! -L "$external_record" ]]
find "$external_root" -depth -delete

preexisting_symlink_root="$(mktemp -d /private/tmp/tsuri_title_process_handoff_existing_symlink.XXXXXX)"
symlink_target="$preexisting_symlink_root/target"
symlink_record="$preexisting_symlink_root/handoff.json"
printf '%s\n' protected >"$symlink_target"
ln -s "$symlink_target" "$symlink_record"
if run_runner "$symlink_record" "$fixture_root/symlink.log"; then
    symlink_status=0
else
    symlink_status=$?
fi
[[ "$symlink_status" != "0" ]]
[[ -L "$symlink_record" && "$(<"$symlink_target")" == protected ]]

echo "title_exterior_process_handoff_contract: pass"
