#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
b3_reservation_focus_root=""
cleanup_b3_reservation_focus() {
    if [[ -n "$b3_reservation_focus_root" && -d "$b3_reservation_focus_root" && ! -L "$b3_reservation_focus_root" ]]; then
        find "$b3_reservation_focus_root" -depth -delete 2>/dev/null || true
    fi
}

run_b3_reservation_signal_focus() {
    local focus_status
    b3_reservation_focus_root="$(mktemp -d /private/tmp/tsuri_title_lease_b3_reservation.XXXXXX)"
    trap cleanup_b3_reservation_focus EXIT
    set +e
    python3 - "$ROOT/tools/export_command_runner.py" "$b3_reservation_focus_root" <<'PY'
import importlib.util
import os
from pathlib import Path
import signal
import stat
import subprocess
import sys
import time

module_path, raw_root = sys.argv[1:]
root = Path(raw_root)
spec = importlib.util.spec_from_file_location("b3_reservation_runner", module_path)
assert spec is not None and spec.loader is not None
module = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = module
spec.loader.exec_module(module)

lease_path = root / "owner.lease"
fd = os.open(
    lease_path,
    os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0),
    0o600,
)
try:
    lease_stat = os.fstat(fd)
    assert lease_stat.st_uid == os.getuid() and stat.S_ISREG(lease_stat.st_mode)
    lease_identity = f"{lease_stat.st_dev}:{lease_stat.st_ino}"
finally:
    os.close(fd)

ready = root / "ready"
inner_pid = root / "inner.pid"
child_script = root / "child.py"
child_script.write_text(
    "import os, pathlib, signal, subprocess, sys, time\n"
    "signal.signal(signal.SIGTERM, signal.SIG_IGN)\n"
    "inner = subprocess.Popen([sys.executable, '-c', "
    "'import signal,time; signal.signal(signal.SIGTERM, signal.SIG_IGN); time.sleep(30)'"
    "], pass_fds=(9,))\n"
    f"pathlib.Path({str(inner_pid)!r}).write_text(str(inner.pid))\n"
    f"pathlib.Path({str(ready)!r}).write_text('ready')\n"
    "os.kill(os.getppid(), signal.SIGTERM)\n"
    "time.sleep(30)\n",
    encoding="utf-8",
)
module.os.environ[module.OWNER_LEASE_PATH_ENV] = str(lease_path)
module.os.environ[module.OWNER_LEASE_ID_ENV] = lease_identity

trace = []
counts = {"individual_term": 0, "individual_kill": 0, "wait": 0, "emergency": 0, "dispatch": 0, "covered": 0}
original_killpg = module.os.killpg
original_reserve = module._reserve_process_identity
original_lease_signal = module._signal_one_lease_holder
original_secondary_signal = module._signal_one_secondary_holder
original_begin = module._CleanupCoordinator.begin
original_wait_once = module._CleanupCoordinator.wait_once
original_record_signal = module._CleanupCoordinator.record_signal
original_reserved_group = module._signal_reserved_group_once

def traced_killpg(process_group, signum):
    trace.append((process_group, signum))
    return original_killpg(process_group, signum)

def traced_lease_signal(*args, **kwargs):
    if args[2] == signal.SIGTERM:
        counts["individual_term"] += 1
    else:
        counts["individual_kill"] += 1
    return original_lease_signal(*args, **kwargs)

def traced_secondary_signal(*args, **kwargs):
    if args[2] == signal.SIGTERM:
        counts["individual_term"] += 1
    else:
        counts["individual_kill"] += 1
    return original_secondary_signal(*args, **kwargs)

def traced_begin(self, owner):
    if owner == "emergency":
        counts["emergency"] += 1
    return original_begin(self, owner)

def traced_wait_once(self, callback):
    counts["wait"] += 1
    return original_wait_once(self, callback)

def traced_record_signal(self, signum):
    counts["dispatch"] += 1
    return original_record_signal(self, signum)

def traced_reserved_group(process_group, signum, coordinator=None):
    result = original_reserved_group(process_group, signum, coordinator)
    if coordinator is not None:
        counts["covered"] += len(coordinator.group_covered.get(signum, set()))
    return result

def blocked_reservation(process_id, initial_identity):
    deadline = time.monotonic() + 3.0
    while not ready.exists() and time.monotonic() < deadline:
        time.sleep(0.01)
    assert ready.exists()
    # The fixture has sent the real SIGTERM while the parent mask is active.
    time.sleep(0.12)
    raise module.ProcessIdentityReservationError("B3 blocked reservation", initial_identity)

module.os.killpg = traced_killpg
module._signal_one_lease_holder = traced_lease_signal
module._signal_one_secondary_holder = traced_secondary_signal
module._CleanupCoordinator.begin = traced_begin
module._CleanupCoordinator.wait_once = traced_wait_once
module._CleanupCoordinator.record_signal = traced_record_signal
module._signal_reserved_group_once = traced_reserved_group
module._reserve_process_identity = blocked_reservation
try:
    result = module.run_command(
        [sys.executable, str(child_script)],
        timeout_seconds=5.0,
        grace_seconds=0.1,
        log_path=root / "runner.log",
        echo=False,
    )
finally:
    module.os.killpg = original_killpg
    module._signal_one_lease_holder = original_lease_signal
    module._signal_one_secondary_holder = original_secondary_signal
    module._CleanupCoordinator.begin = original_begin
    module._CleanupCoordinator.wait_once = original_wait_once
    module._CleanupCoordinator.record_signal = original_record_signal
    module._signal_reserved_group_once = original_reserved_group
    module._reserve_process_identity = original_reserve

assert result == 128 + signal.SIGTERM, result
assert counts["individual_term"] == 0 and counts["individual_kill"] == 0, counts
assert counts["wait"] == 1 and counts["emergency"] == 1 and counts["dispatch"] == 1, counts
assert counts["covered"] > 0, counts
assert [signum for _group, signum in trace] == [signal.SIGTERM, signal.SIGKILL], trace
assert len({(group, signum) for group, signum in trace}) == 2

def assert_retired(pid):
    deadline = time.monotonic() + 3.0
    while time.monotonic() < deadline:
        try:
            os.kill(pid, 0)
        except ProcessLookupError:
            return
        state = module._process_field(pid, "stat")
        if state.startswith("Z"):
            return
        time.sleep(0.02)
    raise AssertionError(f"B3 reservation child survived: {pid}")

assert inner_pid.is_file()
assert_retired(int(inner_pid.read_text(encoding="utf-8")))
holders = [holder for holder in module.scan_owner_lease_holders(str(lease_path), lease_identity) if holder.pid != os.getpid()]
assert holders == holders[:0], holders
lease_path.unlink()
print("title_exterior_lease_negative_contract: B3 reservation signal pass rc=143 emergency=1 dispatch=1 covered>0 group_term=1 group_kill=1 individual=0 wait=1 residue=0")
PY
    focus_status=$?
    set -e
    [[ "$focus_status" == "0" ]] || return 125
    trap - EXIT
    cleanup_b3_reservation_focus
    b3_reservation_focus_root=""
}

if [[ "${1:-}" == "--b3-reservation-signal-focus" ]]; then
    run_b3_reservation_signal_focus
    exit $?
fi

b3_duplicate_focus_root=""
cleanup_b3_duplicate_focus() {
    if [[ -n "$b3_duplicate_focus_root" && -d "$b3_duplicate_focus_root" && ! -L "$b3_duplicate_focus_root" ]]; then
        find "$b3_duplicate_focus_root" -depth -delete 2>/dev/null || true
    fi
}

run_b3_duplicate_cleanup_focus() {
    local focus_status
    b3_duplicate_focus_root="$(mktemp -d /private/tmp/tsuri_title_lease_b3_duplicate.XXXXXX)"
    trap cleanup_b3_duplicate_focus EXIT
    set +e
    python3 - "$ROOT/tools/export_command_runner.py" "$b3_duplicate_focus_root" <<'PY'
import importlib.util
import os
from pathlib import Path
import signal
import stat
import sys
import time

module_path, raw_root = sys.argv[1:]
root = Path(raw_root)
spec = importlib.util.spec_from_file_location("b3_duplicate_runner", module_path)
assert spec is not None and spec.loader is not None
module = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = module
spec.loader.exec_module(module)

lease_path = root / "owner.lease"
fd = os.open(lease_path, os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0), 0o600)
try:
    value = os.fstat(fd)
    assert value.st_uid == os.getuid() and stat.S_ISREG(value.st_mode)
    lease_identity = f"{value.st_dev}:{value.st_ino}"
finally:
    os.close(fd)

descendant_pid = root / "descendant.pid"
child_script = root / "child.py"
child_script.write_text(
    "import pathlib, signal, subprocess, sys, time\n"
    "descendant = subprocess.Popen([sys.executable, '-c', "
    "'import signal,time; signal.signal(signal.SIGTERM, signal.SIG_IGN); time.sleep(30)'"
    "], pass_fds=(9,))\n"
    f"pathlib.Path({str(descendant_pid)!r}).write_text(str(descendant.pid))\n"
    "time.sleep(0.05)\n",
    encoding="utf-8",
)
module.os.environ[module.OWNER_LEASE_PATH_ENV] = str(lease_path)
module.os.environ[module.OWNER_LEASE_ID_ENV] = lease_identity

trace = []
counts = {"wait": 0, "duplicate_emergency": 0}
original_killpg = module.os.killpg
original_terminate = module.terminate_process_group
original_emergency = module._emergency_cleanup_reserved_child
original_wait_once = module._CleanupCoordinator.wait_once

def traced_killpg(process_group, signum):
    trace.append((process_group, signum))
    return original_killpg(process_group, signum)

def traced_wait_once(self, callback):
    counts["wait"] += 1
    return original_wait_once(self, callback)

def duplicate_request(*args, **kwargs):
    result = original_terminate(*args, **kwargs)
    duplicate = original_terminate(*args, **kwargs)
    assert duplicate == result
    process, grace, _saved_identity, lease_config, _members, secondary_config = args
    coordinator = kwargs["coordinator"]
    emergency = original_emergency(
        process,
        grace,
        lease_config,
        secondary_config,
        coordinator=coordinator,
        reap_callback=lambda: 0,
    )
    assert emergency == result
    counts["duplicate_emergency"] += 1
    return result

module.os.killpg = traced_killpg
module.terminate_process_group = duplicate_request
module._CleanupCoordinator.wait_once = traced_wait_once
try:
    result = module.run_command(
        [sys.executable, str(child_script)],
        timeout_seconds=5.0,
        grace_seconds=0.1,
        log_path=root / "runner.log",
        echo=False,
    )
finally:
    module.os.killpg = original_killpg
    module.terminate_process_group = original_terminate
    module._CleanupCoordinator.wait_once = original_wait_once

assert result == 125, result
assert [signum for _group, signum in trace] == [signal.SIGTERM, signal.SIGKILL], trace
assert counts == {"wait": 1, "duplicate_emergency": 1}, counts
assert descendant_pid.is_file()
pid = int(descendant_pid.read_text(encoding="utf-8"))
deadline = time.monotonic() + 3.0
while time.monotonic() < deadline:
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        break
    if module._process_field(pid, "stat").startswith("Z"):
        break
    time.sleep(0.02)
else:
    raise AssertionError(f"B3 duplicate descendant survived: {pid}")
holders = [holder for holder in module.scan_owner_lease_holders(str(lease_path), lease_identity) if holder.pid != os.getpid()]
assert not holders, holders
lease_path.unlink()
print("title_exterior_lease_negative_contract: B3 duplicate cleanup pass rc=125 group_term=1 group_kill=1 emergency_extra=0 wait=1 residue=0")
PY
    focus_status=$?
    set -e
    [[ "$focus_status" == "0" ]] || return 125
    trap - EXIT
    cleanup_b3_duplicate_focus
    b3_duplicate_focus_root=""
}

if [[ "${1:-}" == "--b3-duplicate-cleanup-focus" ]]; then
    run_b3_duplicate_cleanup_focus
    exit $?
fi

b3_group_esrch_focus_root=""
cleanup_b3_group_esrch_focus() {
    if [[ -n "$b3_group_esrch_focus_root" && -d "$b3_group_esrch_focus_root" && ! -L "$b3_group_esrch_focus_root" ]]; then
        find "$b3_group_esrch_focus_root" -depth -delete 2>/dev/null || true
    fi
}

run_b3_group_esrch_focus() {
    local focus_status
    b3_group_esrch_focus_root="$(mktemp -d /private/tmp/tsuri_title_lease_b3_group_esrch.XXXXXX)"
    trap cleanup_b3_group_esrch_focus EXIT
    set +e
    python3 - "$ROOT/tools/export_command_runner.py" "$b3_group_esrch_focus_root" <<'PY'
import importlib.util
import os
from pathlib import Path
import signal
import sys
import time

module_path, raw_root = sys.argv[1:]
root = Path(raw_root)
spec = importlib.util.spec_from_file_location("b3_group_esrch_runner", module_path)
assert spec is not None and spec.loader is not None
module = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = module
spec.loader.exec_module(module)
module.os.environ.pop(module.OWNER_LEASE_PATH_ENV, None)
module.os.environ.pop(module.OWNER_LEASE_ID_ENV, None)

direct_term = root / "direct.term"
inner_term = root / "inner.term"
inner_pid = root / "inner.pid"
child_script = root / "child.py"
inner_code = (
    "import pathlib, signal, time\n"
    f"marker = pathlib.Path({str(inner_term)!r})\n"
    "def on_term(_signum, _frame):\n"
    "    marker.write_text('term', encoding='utf-8')\n"
    "    signal.signal(signal.SIGTERM, signal.SIG_IGN)\n"
    "signal.signal(signal.SIGTERM, on_term)\n"
    "time.sleep(30)\n"
)
child_script.write_text(
    "import pathlib, signal, subprocess, sys, time\n"
    f"marker = pathlib.Path({str(direct_term)!r})\n"
    "def on_term(_signum, _frame):\n"
    "    marker.write_text('term', encoding='utf-8')\n"
    "    signal.signal(signal.SIGTERM, signal.SIG_IGN)\n"
    "signal.signal(signal.SIGTERM, on_term)\n"
    f"inner = subprocess.Popen([sys.executable, '-c', {inner_code!r}], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)\n"
    f"pathlib.Path({str(inner_pid)!r}).write_text(str(inner.pid), encoding='utf-8')\n"
    "time.sleep(30)\n",
    encoding="utf-8",
)

trace = []
coverage = []
individual = []
group_wait_calls = 0
original_killpg = module.os.killpg
original_group_signal = module._signal_verified_group_once
original_process_signal = module._signal_saved_process
original_wait_for_process = module._wait_for_process_exit
original_wait_for_group = module._wait_for_group_exit

def fail_group_signal(process_group, signum):
    trace.append(signum)
    raise ProcessLookupError(process_group)

def traced_group_signal(process_group, saved_members, saved_identity, signum, coordinator=None):
    result = original_group_signal(process_group, saved_members, saved_identity, signum, coordinator)
    if coordinator is not None:
        coverage.append((signum, set(coordinator.group_covered.get(signum, set()))))
    return result

def traced_process_signal(identity, signum, signaled_keys=None):
    result = original_process_signal(identity, signum, signaled_keys)
    if result:
        individual.append((int(identity["pid"]), identity["start"], signum))
    return result

def fail_wait_for_process(*_args, **_kwargs):
    raise module.OwnerLeaseError("B3 post-ESRCH scanner failure")

def staged_group_wait(*_args, **_kwargs):
    global group_wait_calls
    group_wait_calls += 1
    if group_wait_calls == 1:
        return False
    raise module.OwnerLeaseError("B3 post-ESRCH group scanner failure")

module.os.killpg = fail_group_signal
module._signal_verified_group_once = traced_group_signal
module._signal_saved_process = traced_process_signal
module._wait_for_process_exit = fail_wait_for_process
module._wait_for_group_exit = staged_group_wait
try:
    result = module.run_command(
        [sys.executable, str(child_script)],
        timeout_seconds=0.2,
        grace_seconds=0.1,
        log_path=root / "runner.log",
        echo=False,
    )
finally:
    module.os.killpg = original_killpg
    module._signal_verified_group_once = original_group_signal
    module._signal_saved_process = original_process_signal
    module._wait_for_process_exit = original_wait_for_process
    module._wait_for_group_exit = original_wait_for_group

assert result == 125, result
assert trace == [signal.SIGTERM, signal.SIGKILL], trace
assert coverage == [(signal.SIGTERM, set()), (signal.SIGKILL, set())], coverage
assert group_wait_calls == 2, group_wait_calls
assert len(individual) == 4, individual
assert [signum for _pid, _start, signum in individual] == [
    signal.SIGTERM,
    signal.SIGTERM,
    signal.SIGKILL,
    signal.SIGKILL,
], individual
assert len({(pid, start) for pid, start, _signum in individual if _signum == signal.SIGTERM}) == 2
assert len({(pid, start) for pid, start, _signum in individual if _signum == signal.SIGKILL}) == 2
assert direct_term.is_file() and inner_term.is_file()
assert inner_pid.is_file()
pid = int(inner_pid.read_text(encoding="utf-8"))
deadline = time.monotonic() + 3.0
while time.monotonic() < deadline:
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        break
    if module._process_field(pid, "stat").startswith("Z"):
        break
    time.sleep(0.02)
else:
    raise AssertionError(f"B3 group ESRCH descendant survived: {pid}")
print("title_exterior_lease_negative_contract: B3 group ESRCH emergency handoff pass rc=125 group_term=1 group_kill=1 individual_phase_each=2 wait=1 coverage=empty residue=0")
PY
    focus_status=$?
    set -e
    [[ "$focus_status" == "0" ]] || return 125
    trap - EXIT
    cleanup_b3_group_esrch_focus
    b3_group_esrch_focus_root=""
}

if [[ "${1:-}" == "--b3-group-esrch-focus" ]]; then
    run_b3_group_esrch_focus
    exit $?
fi

b3_emergency_snapshot_focus_root=""
cleanup_b3_emergency_snapshot_focus() {
    if [[ -n "$b3_emergency_snapshot_focus_root" && -d "$b3_emergency_snapshot_focus_root" && ! -L "$b3_emergency_snapshot_focus_root" ]]; then
        find "$b3_emergency_snapshot_focus_root" -depth -delete 2>/dev/null || true
    fi
}

run_b3_emergency_snapshot_focus() {
    local focus_status
    b3_emergency_snapshot_focus_root="$(mktemp -d /private/tmp/tsuri_title_lease_b3_emergency_snapshot.XXXXXX)"
    trap cleanup_b3_emergency_snapshot_focus EXIT
    set +e
    python3 - "$ROOT/tools/export_command_runner.py" "$b3_emergency_snapshot_focus_root" <<'PY'
import importlib.util
import os
from pathlib import Path
import signal
import stat
import sys
import time

module_path, raw_root = sys.argv[1:]
root = Path(raw_root)
spec = importlib.util.spec_from_file_location("b3_emergency_snapshot_runner", module_path)
assert spec is not None and spec.loader is not None
module = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = module
spec.loader.exec_module(module)

lease_path = root / "owner.lease"
fd = os.open(
    lease_path,
    os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0),
    0o600,
)
try:
    lease_stat = os.fstat(fd)
    assert lease_stat.st_uid == os.getuid() and stat.S_ISREG(lease_stat.st_mode)
    lease_identity = f"{lease_stat.st_dev}:{lease_stat.st_ino}"
finally:
    os.close(fd)
module.os.environ[module.OWNER_LEASE_PATH_ENV] = str(lease_path)
module.os.environ[module.OWNER_LEASE_ID_ENV] = lease_identity

ready = root / "ready"
outer_term = root / "outer.term"
inner_term = root / "inner.term"
inner_pid = root / "inner.pid"
child_script = root / "child.py"
inner_code = (
    "import pathlib, signal, time\n"
    f"marker = pathlib.Path({str(inner_term)!r})\n"
    "signal.signal(signal.SIGTERM, signal.SIG_IGN)\n"
    "time.sleep(30)\n"
)
child_script.write_text(
    "import pathlib, signal, subprocess, sys, time\n"
    f"marker = pathlib.Path({str(outer_term)!r})\n"
    "def on_term(_signum, _frame):\n"
    "    marker.write_text('term', encoding='utf-8')\n"
    "    raise SystemExit(0)\n"
    "signal.signal(signal.SIGTERM, on_term)\n"
    f"inner = subprocess.Popen([sys.executable, '-c', {inner_code!r}], pass_fds=(9,))\n"
    f"pathlib.Path({str(inner_pid)!r}).write_text(str(inner.pid), encoding='utf-8')\n"
    f"pathlib.Path({str(ready)!r}).write_text('ready', encoding='utf-8')\n"
    "time.sleep(30)\n",
    encoding="utf-8",
)

trace = []
coverage = {}
individual = []
counts = {"wait": 0}
leader_pid = {"value": None}
original_reserve = module._reserve_process_identity
original_killpg = module.os.killpg
original_getpgid = module.os.getpgid
original_reserved_group = module._signal_reserved_group_once
original_wait_once = module._CleanupCoordinator.wait_once
original_lease_signal = module._signal_one_lease_holder
original_secondary_signal = module._signal_one_secondary_holder

def blocked_reservation(process_id, initial_identity):
    leader_pid["value"] = process_id
    deadline = time.monotonic() + 3.0
    while not ready.exists() and time.monotonic() < deadline:
        time.sleep(0.01)
    assert ready.exists()
    raise module.ProcessIdentityReservationError("B3 successful snapshot reservation", initial_identity)

def traced_killpg(process_group, signum):
    trace.append((process_group, signum))
    return original_killpg(process_group, signum)

def esrch_getpgid(process_id):
    if process_id == leader_pid["value"]:
        raise ProcessLookupError(process_id)
    return original_getpgid(process_id)

def traced_reserved_group(process_group, signum, coordinator=None):
    module.os.getpgid = esrch_getpgid
    if signum == signal.SIGKILL:
        try:
            result = original_reserved_group(process_group, signum, coordinator)
        finally:
            module.os.getpgid = original_getpgid
    else:
        module.os.getpgid = original_getpgid
        result = original_reserved_group(process_group, signum, coordinator)
    if coordinator is not None:
        coverage[signum] = set(coordinator.group_covered.get(signum, set()))
    return result

def traced_lease_signal(*args, **kwargs):
    holder = args[1]
    signum = args[2]
    result = original_lease_signal(*args, **kwargs)
    if result:
        individual.append((holder.pid, holder.start, signum, "lease"))
    return result

def traced_secondary_signal(*args, **kwargs):
    holder = args[1]
    signum = args[2]
    result = original_secondary_signal(*args, **kwargs)
    if result:
        individual.append((holder.pid, holder.start, signum, "stdio"))
    return result

def traced_wait_once(self, callback):
    counts["wait"] += 1
    return original_wait_once(self, callback)

module._reserve_process_identity = blocked_reservation
module.os.killpg = traced_killpg
module._signal_reserved_group_once = traced_reserved_group
module._CleanupCoordinator.wait_once = traced_wait_once
module._signal_one_lease_holder = traced_lease_signal
module._signal_one_secondary_holder = traced_secondary_signal
try:
    result = module.run_command(
        [sys.executable, str(child_script)],
        timeout_seconds=5.0,
        grace_seconds=0.1,
        log_path=root / "runner.log",
        echo=False,
    )
finally:
    module._reserve_process_identity = original_reserve
    module.os.killpg = original_killpg
    module.os.getpgid = original_getpgid
    module._signal_reserved_group_once = original_reserved_group
    module._CleanupCoordinator.wait_once = original_wait_once
    module._signal_one_lease_holder = original_lease_signal
    module._signal_one_secondary_holder = original_secondary_signal

assert result == 125, result
assert [signum for _group, signum in trace] == [signal.SIGTERM, signal.SIGKILL], trace
assert counts["wait"] == 1, counts
assert set(coverage) == {signal.SIGTERM, signal.SIGKILL}, coverage
assert coverage[signal.SIGKILL], coverage
assert individual == [], individual
assert outer_term.is_file() and not inner_term.exists()
assert inner_pid.is_file()
pid = int(inner_pid.read_text(encoding="utf-8"))
assert any(pid == int(raw_pid) for raw_pid, _start in coverage[signal.SIGKILL]), coverage
deadline = time.monotonic() + 3.0
while time.monotonic() < deadline:
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        break
    if module._process_field(pid, "stat").startswith("Z"):
        break
    time.sleep(0.02)
else:
    raise AssertionError(f"B3 emergency snapshot descendant survived: {pid}")
holders = [holder for holder in module.scan_owner_lease_holders(str(lease_path), lease_identity) if holder.pid != os.getpid()]
assert holders == holders[:0], holders
lease_path.unlink()
print("title_exterior_lease_negative_contract: B3 emergency successful snapshot pass rc=125 TERM/KILL=1 coverage_nonempty=1 individual=0 wait=1 residue=0")
PY
    focus_status=$?
    set -e
    [[ "$focus_status" == "0" ]] || return 125
    trap - EXIT
    cleanup_b3_emergency_snapshot_focus
    b3_emergency_snapshot_focus_root=""
}

if [[ "${1:-}" == "--b3-emergency-snapshot-focus" ]]; then
    run_b3_emergency_snapshot_focus
    exit $?
fi

b3_emergency_esrch_focus_root=""
cleanup_b3_emergency_esrch_focus() {
    if [[ -n "$b3_emergency_esrch_focus_root" && -d "$b3_emergency_esrch_focus_root" && ! -L "$b3_emergency_esrch_focus_root" ]]; then
        find "$b3_emergency_esrch_focus_root" -depth -delete 2>/dev/null || true
    fi
}

run_b3_emergency_esrch_focus() {
    local focus_status
    b3_emergency_esrch_focus_root="$(mktemp -d /private/tmp/tsuri_title_lease_b3_emergency_esrch.XXXXXX)"
    trap cleanup_b3_emergency_esrch_focus EXIT
    set +e
    python3 - "$ROOT/tools/export_command_runner.py" "$b3_emergency_esrch_focus_root" <<'PY'
import importlib.util
import os
from pathlib import Path
import signal
import sys
import time

module_path, raw_root = sys.argv[1:]
root = Path(raw_root)
spec = importlib.util.spec_from_file_location("b3_emergency_esrch_runner", module_path)
assert spec is not None and spec.loader is not None
module = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = module
spec.loader.exec_module(module)
import stat
lease_path = root / "owner.lease"
fd = os.open(
    lease_path,
    os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0),
    0o600,
)
try:
    lease_stat = os.fstat(fd)
    assert lease_stat.st_uid == os.getuid() and stat.S_ISREG(lease_stat.st_mode)
    lease_identity = f"{lease_stat.st_dev}:{lease_stat.st_ino}"
finally:
    os.close(fd)
module.os.environ[module.OWNER_LEASE_PATH_ENV] = str(lease_path)
module.os.environ[module.OWNER_LEASE_ID_ENV] = lease_identity

ready = root / "ready"
outer_term = root / "outer.term"
inner_term = root / "inner.term"
inner_pid = root / "inner.pid"
child_script = root / "child.py"
inner_code = (
    "import pathlib, signal, time\n"
    f"marker = pathlib.Path({str(inner_term)!r})\n"
    "signal.signal(signal.SIGTERM, signal.SIG_IGN)\n"
    "time.sleep(30)\n"
)
child_script.write_text(
    "import pathlib, signal, subprocess, sys, time\n"
    f"marker = pathlib.Path({str(outer_term)!r})\n"
    "def on_term(_signum, _frame):\n"
    "    marker.write_text('term', encoding='utf-8')\n"
    "    raise SystemExit(0)\n"
    "signal.signal(signal.SIGTERM, on_term)\n"
    f"inner = subprocess.Popen([sys.executable, '-c', {inner_code!r}], pass_fds=(9,))\n"
    f"pathlib.Path({str(inner_pid)!r}).write_text(str(inner.pid), encoding='utf-8')\n"
    f"pathlib.Path({str(ready)!r}).write_text('ready', encoding='utf-8')\n"
    "time.sleep(30)\n",
    encoding="utf-8",
)

trace = []
coverage = {}
individual = []
counts = {"wait": 0, "emergency_requests": 0}
leader_pid = {"value": None}
original_reserve = module._reserve_process_identity
original_killpg = module.os.killpg
original_getpgid = module.os.getpgid
original_reserved_group = module._signal_reserved_group_once
original_wait_once = module._CleanupCoordinator.wait_once
original_lease_signal = module._signal_one_lease_holder
original_secondary_signal = module._signal_one_secondary_holder
original_emergency = module._emergency_cleanup_reserved_child

def blocked_reservation(process_id, initial_identity):
    leader_pid["value"] = process_id
    deadline = time.monotonic() + 3.0
    while not ready.exists() and time.monotonic() < deadline:
        time.sleep(0.01)
    assert ready.exists()
    raise module.ProcessIdentityReservationError("B3 emergency ESRCH reservation", initial_identity)

def traced_killpg(process_group, signum):
    trace.append((process_group, signum))
    raise ProcessLookupError(process_group)

def esrch_getpgid(process_id):
    if process_id == leader_pid["value"]:
        raise ProcessLookupError(process_id)
    return original_getpgid(process_id)

def traced_reserved_group(process_group, signum, coordinator=None):
    module.os.getpgid = esrch_getpgid
    try:
        result = original_reserved_group(process_group, signum, coordinator)
    finally:
        module.os.getpgid = original_getpgid
    if coordinator is not None:
        coverage.setdefault(signum, []).append(set(coordinator.group_covered.get(signum, set())))
        duplicate = original_reserved_group(process_group, signum, coordinator)
        assert duplicate is True, (signum, duplicate)
    return result

def traced_lease_signal(*args, **kwargs):
    holder = args[1]
    signum = args[2]
    result = original_lease_signal(*args, **kwargs)
    if result:
        individual.append((holder.pid, holder.start, signum, "lease"))
    return result

def traced_secondary_signal(*args, **kwargs):
    holder = args[1]
    signum = args[2]
    result = original_secondary_signal(*args, **kwargs)
    if result:
        individual.append((holder.pid, holder.start, signum, "stdio"))
    return result

def traced_wait_once(self, callback):
    counts["wait"] += 1
    return original_wait_once(self, callback)

def traced_emergency(*args, **kwargs):
    counts["emergency_requests"] += 1
    result = original_emergency(*args, **kwargs)
    if counts["emergency_requests"] == 1:
        counts["emergency_requests"] += 1
        duplicate = original_emergency(*args, **kwargs)
        assert duplicate is True, duplicate
    return result

module._reserve_process_identity = blocked_reservation
module.os.killpg = traced_killpg
module._signal_reserved_group_once = traced_reserved_group
module._CleanupCoordinator.wait_once = traced_wait_once
module._signal_one_lease_holder = traced_lease_signal
module._signal_one_secondary_holder = traced_secondary_signal
module._emergency_cleanup_reserved_child = traced_emergency
try:
    result = module.run_command(
        [sys.executable, str(child_script)],
        timeout_seconds=5.0,
        grace_seconds=0.1,
        log_path=root / "runner.log",
        echo=False,
    )
finally:
    module._reserve_process_identity = original_reserve
    module.os.killpg = original_killpg
    module.os.getpgid = original_getpgid
    module._signal_reserved_group_once = original_reserved_group
    module._CleanupCoordinator.wait_once = original_wait_once
    module._signal_one_lease_holder = original_lease_signal
    module._signal_one_secondary_holder = original_secondary_signal
    module._emergency_cleanup_reserved_child = original_emergency

assert result == 125, result
assert [signum for _group, signum in trace] == [signal.SIGTERM, signal.SIGKILL], trace
assert counts == {"wait": 1, "emergency_requests": 2}, counts
assert set(coverage) == {signal.SIGTERM, signal.SIGKILL}, coverage
assert all(not pairs for phase_pairs in coverage.values() for pairs in phase_pairs), coverage
assert len(individual) >= 2, individual
assert len({(pid, start, signum) for pid, start, signum, _kind in individual}) == len(individual), individual
assert outer_term.is_file() and not inner_term.exists()
assert inner_pid.is_file()
pid = int(inner_pid.read_text(encoding="utf-8"))
deadline = time.monotonic() + 3.0
while time.monotonic() < deadline:
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        break
    if module._process_field(pid, "stat").startswith("Z"):
        break
    time.sleep(0.02)
else:
    raise AssertionError(f"B3 emergency ESRCH descendant survived: {pid}")
holders = [holder for holder in module.scan_owner_lease_holders(str(lease_path), lease_identity) if holder.pid != os.getpid()]
assert holders == holders[:0], holders
lease_path.unlink()
print("title_exterior_lease_negative_contract: B3 emergency ESRCH duplicate-request pass rc=125 TERM/KILL=1 coverage=empty individual_unique=1 emergency_requests=2 wait=1 residue=0")
PY
    focus_status=$?
    set -e
    [[ "$focus_status" == "0" ]] || return 125
    trap - EXIT
    cleanup_b3_emergency_esrch_focus
    b3_emergency_esrch_focus_root=""
}

if [[ "${1:-}" == "--b3-emergency-esrch-focus" ]]; then
    run_b3_emergency_esrch_focus
    exit $?
fi

b3_pgid_detach_focus_root=""
cleanup_b3_pgid_detach_focus() {
    if [[ -n "$b3_pgid_detach_focus_root" && -d "$b3_pgid_detach_focus_root" && ! -L "$b3_pgid_detach_focus_root" ]]; then
        find "$b3_pgid_detach_focus_root" -depth -delete 2>/dev/null || true
    fi
}

run_b3_pgid_detach_focus() {
    local focus_status
    b3_pgid_detach_focus_root="$(mktemp -d /private/tmp/tsuri_title_lease_b3_pgid_detach.XXXXXX)"
    trap cleanup_b3_pgid_detach_focus EXIT
    set +e
    python3 - "$ROOT/tools/export_command_runner.py" "$b3_pgid_detach_focus_root" <<'PY'
import importlib.util
import os
from pathlib import Path
import signal
import stat
import sys
import time

module_path, raw_root = sys.argv[1:]
root = Path(raw_root)
spec = importlib.util.spec_from_file_location("b3_pgid_detach_runner", module_path)
assert spec is not None and spec.loader is not None
module = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = module
spec.loader.exec_module(module)

lease_path = root / "owner.lease"
fd = os.open(
    lease_path,
    os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0),
    0o600,
)
try:
    lease_stat = os.fstat(fd)
    assert lease_stat.st_uid == os.getuid() and stat.S_ISREG(lease_stat.st_mode)
    lease_identity = f"{lease_stat.st_dev}:{lease_stat.st_ino}"
finally:
    os.close(fd)
module.os.environ[module.OWNER_LEASE_PATH_ENV] = str(lease_path)
module.os.environ[module.OWNER_LEASE_ID_ENV] = lease_identity

detach_request = root / "detach.request"
detached = root / "detached"
inner_term = root / "inner.term"
inner_pid = root / "inner.pid"
child_script = root / "child.py"
inner_code = (
    "import os, pathlib, signal, time\n"
    f"request = pathlib.Path({str(detach_request)!r})\n"
    f"marker = pathlib.Path({str(inner_term)!r})\n"
    "def on_term(_signum, _frame):\n"
    "    marker.write_text('term', encoding='utf-8')\n"
    "    signal.signal(signal.SIGTERM, signal.SIG_IGN)\n"
    "signal.signal(signal.SIGTERM, on_term)\n"
    "while not request.exists():\n"
    "    time.sleep(0.005)\n"
    "os.setsid()\n"
    f"pathlib.Path({str(detached)!r}).write_text('setsid', encoding='utf-8')\n"
    "time.sleep(30)\n"
)
child_script.write_text(
    "import pathlib, signal, subprocess, sys, time\n"
    "signal.signal(signal.SIGTERM, signal.SIG_IGN)\n"
    f"inner = subprocess.Popen([sys.executable, '-c', {inner_code!r}], pass_fds=(9,))\n"
    f"pathlib.Path({str(inner_pid)!r}).write_text(str(inner.pid), encoding='utf-8')\n"
    "time.sleep(30)\n",
    encoding="utf-8",
)

trace = []
lease_trace = []
secondary_trace = []
saved_trace = []
inner_pid_value = {"value": None}
original_killpg = module.os.killpg
original_saved_signal = module._signal_saved_process
original_lease_signal = module._signal_one_lease_holder
original_secondary_signal = module._signal_one_secondary_holder

def fail_after_detach(process_group, signum):
    trace.append(signum)
    if signum == signal.SIGTERM:
        detach_request.write_text("detach", encoding="utf-8")
        deadline = time.monotonic() + 2.0
        while not detached.exists() and time.monotonic() < deadline:
            time.sleep(0.01)
        assert detached.exists()
        raise ProcessLookupError(process_group)
    return original_killpg(process_group, signum)

def traced_saved_signal(identity, signum, signaled_keys=None):
    result = original_saved_signal(identity, signum, signaled_keys)
    saved_trace.append((int(identity["pid"]), identity["start"], signum, bool(result)))
    return result

def traced_lease_signal(*args, **kwargs):
    holder = args[1]
    signum = args[2]
    result = original_lease_signal(*args, **kwargs)
    if result:
        lease_trace.append((holder.pid, holder.start, signum))
    return result

def traced_secondary_signal(*args, **kwargs):
    holder = args[1]
    signum = args[2]
    result = original_secondary_signal(*args, **kwargs)
    if result:
        secondary_trace.append((holder.pid, holder.start, signum))
    return result

module.os.killpg = fail_after_detach
module._signal_saved_process = traced_saved_signal
module._signal_one_lease_holder = traced_lease_signal
module._signal_one_secondary_holder = traced_secondary_signal
try:
    result = module.run_command(
        [sys.executable, str(child_script)],
        timeout_seconds=0.2,
        grace_seconds=0.1,
        log_path=root / "runner.log",
        echo=False,
    )
finally:
    module.os.killpg = original_killpg
    module._signal_saved_process = original_saved_signal
    module._signal_one_lease_holder = original_lease_signal
    module._signal_one_secondary_holder = original_secondary_signal

assert result == 124, result
assert trace == [signal.SIGTERM, signal.SIGKILL], trace
assert detached.is_file() and inner_pid.is_file()
inner_pid_value["value"] = int(inner_pid.read_text(encoding="utf-8"))
assert any(pid == inner_pid_value["value"] and signum == signal.SIGTERM and not delivered for pid, _start, signum, delivered in saved_trace), saved_trace
assert any(pid == inner_pid_value["value"] and signum == signal.SIGKILL and not delivered for pid, _start, signum, delivered in saved_trace) is False, saved_trace
inner_lease_signals = [signum for pid, _start, signum in lease_trace if pid == inner_pid_value["value"]]
assert inner_lease_signals == [signal.SIGTERM, signal.SIGKILL], lease_trace
assert secondary_trace == [], secondary_trace
assert inner_term.is_file()
pid = inner_pid_value["value"]
deadline = time.monotonic() + 3.0
while time.monotonic() < deadline:
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        break
    if module._process_field(pid, "stat").startswith("Z"):
        break
    time.sleep(0.02)
else:
    raise AssertionError(f"B3 PGID-detached lease holder survived: {pid}")
holders = [holder for holder in module.scan_owner_lease_holders(str(lease_path), lease_identity) if holder.pid != os.getpid()]
assert holders == holders[:0], holders
lease_path.unlink()
print("title_exterior_lease_negative_contract: B3 PGID detach ESRCH lease fallback pass rc=124 group_term=1 group_kill=1 saved_detached=0 lease_term=1 lease_kill=1 secondary=0 residue=0")
PY
    focus_status=$?
    set -e
    [[ "$focus_status" == "0" ]] || return 125
    trap - EXIT
    cleanup_b3_pgid_detach_focus
    b3_pgid_detach_focus_root=""
}

if [[ "${1:-}" == "--b3-pgid-detach-focus" ]]; then
    run_b3_pgid_detach_focus
    exit $?
fi

duplicate_signal_focus_root=""
cleanup_duplicate_signal_focus() {
    if [[ -n "$duplicate_signal_focus_root" && -d "$duplicate_signal_focus_root" && ! -L "$duplicate_signal_focus_root" ]]; then
        find "$duplicate_signal_focus_root" -depth -delete 2>/dev/null || true
    fi
}

run_duplicate_signal_focus() {
    local focus_root focus_lease focus_log focus_count focus_script lease_identity focus_status
    focus_root="$(mktemp -d /private/tmp/tsuri_title_lease_duplicate_signal.XXXXXX)"
    duplicate_signal_focus_root="$focus_root"
    focus_lease="$focus_root/owner.lease"
    focus_log="$focus_root/runner.log"
    focus_count="$focus_root/term.count"
    focus_script="$focus_root/child.py"
    trap cleanup_duplicate_signal_focus EXIT
    lease_identity="$(python3 - "$focus_lease" <<'PY'
import os
import stat
import sys

fd = os.open(sys.argv[1], os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0), 0o600)
try:
    value = os.fstat(fd)
    assert value.st_uid == os.getuid() and stat.S_ISREG(value.st_mode)
    print(f"{value.st_dev}:{value.st_ino}")
finally:
    os.close(fd)
PY
    )"
    cat >"$focus_script" <<'PY'
import os
import signal
import time
from pathlib import Path

count_path = Path(os.environ["TSURI_DUPLICATE_SIGNAL_COUNT"])
def on_term(_signum, _frame):
    with count_path.open("a", encoding="utf-8") as stream:
        stream.write("TERM\n")
        stream.flush()

signal.signal(signal.SIGTERM, on_term)
time.sleep(30)
PY
    set +e
    TSURI_TITLE_GUARD_OWNER_LEASE_PATH="$focus_lease" \
        TSURI_TITLE_GUARD_OWNER_LEASE_ID="$lease_identity" \
        TSURI_DUPLICATE_SIGNAL_COUNT="$focus_count" \
        python3 "$ROOT/tools/export_command_runner.py" run \
        --timeout-seconds 0.2 --term-grace-seconds 0.1 --log "$focus_log" -- \
        python3 "$focus_script"
    focus_status=$?
    set -e
    [[ "$focus_status" == "124" ]] || return 125
    [[ -s "$focus_count" ]] || return 125
    [[ "$(wc -l <"$focus_count" | tr -d ' ')" == "1" ]] || {
        echo "title_exterior_lease_negative_contract: duplicate TERM signal count was not one" >&2
        cat "$focus_count" >&2
        return 125
    }
    echo "title_exterior_lease_negative_contract: TERM/KILL identity dedup pass count=1 rc=124"
    trap - EXIT
    cleanup_duplicate_signal_focus
    duplicate_signal_focus_root=""
}

if [[ "${1:-}" == "--duplicate-signal-focus" ]]; then
    run_duplicate_signal_focus
    exit $?
fi

term_ownership_focus_log=""
cleanup_term_ownership_focus() {
    if [[ -n "$term_ownership_focus_log" && -e "$term_ownership_focus_log" && ! -L "$term_ownership_focus_log" ]]; then
        unlink "$term_ownership_focus_log" 2>/dev/null || true
    fi
}

run_term_ownership_focus() {
    local focus_status
    if rg -n 'signal_managed_lease_processes' "$ROOT/tools/title_exterior_visual_qa_persist.sh" >/dev/null 2>&1; then
        echo "title_exterior_lease_negative_contract: obsolete lease signal path remains" >&2
        return 125
    fi
    term_ownership_focus_log="$(mktemp /private/tmp/tsuri_title_lease_term_ownership.XXXXXX)"
    trap cleanup_term_ownership_focus EXIT
    set +e
    "$ROOT/tools/title_exterior_visual_qa_persist.sh" --term-ownership-focus >"$term_ownership_focus_log" 2>&1
    focus_status="$?"
    set -e
    cat "$term_ownership_focus_log"
    [[ "$focus_status" == "0" ]] || return 125
    rg -q '^title_exterior_visual_qa_persist: term ownership focus pass graceful=143 fallback=0 trace=exact$' "$term_ownership_focus_log" || return 125
    trap - EXIT
    cleanup_term_ownership_focus
    term_ownership_focus_log=""
    echo "title_exterior_lease_negative_contract: term ownership focus pass rc=0"
}

if [[ "${1:-}" == "--term-ownership-focus" ]]; then
    run_term_ownership_focus
    exit $?
fi

identity_immutable_focus_root=""
identity_immutable_focus_trace=""
cleanup_identity_immutable_focus() {
    if [[ -n "$identity_immutable_focus_trace" && -e "$identity_immutable_focus_trace" && ! -L "$identity_immutable_focus_trace" ]]; then
        unlink "$identity_immutable_focus_trace" 2>/dev/null || true
    fi
    if [[ -n "$identity_immutable_focus_root" && -d "$identity_immutable_focus_root" && ! -L "$identity_immutable_focus_root" ]]; then
        find "$identity_immutable_focus_root" -depth -delete 2>/dev/null || true
    fi
}

run_identity_immutable_focus() {
    local focus_status
    identity_immutable_focus_root="$(mktemp -d /private/tmp/tsuri_title_lease_identity_immutable.XXXXXX)"
    identity_immutable_focus_trace="$(mktemp /private/tmp/tsuri_title_b2_signal_trace.XXXXXX)"
    unlink "$identity_immutable_focus_trace"
    trap cleanup_identity_immutable_focus EXIT
    set +e
    "$ROOT/tools/title_exterior_visual_qa_persist.sh" --term-ownership-fallback-worker "$identity_immutable_focus_root" "$identity_immutable_focus_trace" immutable >"$identity_immutable_focus_root/worker.log" 2>&1
    focus_status="$?"
    set -e
    cat "$identity_immutable_focus_root/worker.log"
    [[ "$focus_status" == "0" ]] || return 125
    rg -q '^title_exterior_visual_qa_persist: identity immutable focus pass replaced=1 signal=0$' "$identity_immutable_focus_root/worker.log" || return 125
    [[ -f "$identity_immutable_focus_root/fallback/identity.replaced" && ! -L "$identity_immutable_focus_root/fallback/identity.replaced" ]] || return 125
    [[ "$(<"$identity_immutable_focus_root/fallback/identity.replaced")" == "outer-record-replaced-with-decoy" ]] || return 125
    trap - EXIT
    cleanup_identity_immutable_focus
    identity_immutable_focus_root=""
    identity_immutable_focus_trace=""
    echo "title_exterior_lease_negative_contract: identity immutable focus pass rc=0 signal=0 roots=0"
}

if [[ "${1:-}" == "--term-ownership-identity-focus" ]]; then
    run_identity_immutable_focus
    exit $?
fi

term_ownership_negative_focus_log=""
term_ownership_negative_focus_result=""
cleanup_term_ownership_negative_focus() {
    if [[ -n "$term_ownership_negative_focus_log" && -e "$term_ownership_negative_focus_log" && ! -L "$term_ownership_negative_focus_log" ]]; then
        unlink "$term_ownership_negative_focus_log" 2>/dev/null || true
    fi
    if [[ -n "$term_ownership_negative_focus_result" && -e "$term_ownership_negative_focus_result" && ! -L "$term_ownership_negative_focus_result" ]]; then
        unlink "$term_ownership_negative_focus_result" 2>/dev/null || true
    fi
}

run_term_ownership_negative_focus() {
    local focus_status recorded_root
    rg -q -- '--term-ownership-negative-focus' "$ROOT/tools/title_exterior_visual_qa_persist.sh" || return 125
    term_ownership_negative_focus_log="$(mktemp /private/tmp/tsuri_title_lease_term_ownership_negative.XXXXXX)"
    term_ownership_negative_focus_result="$(mktemp /private/tmp/tsuri_title_lease_negative_root.XXXXXX)"
    trap cleanup_term_ownership_negative_focus EXIT
    set +e
    "$ROOT/tools/title_exterior_visual_qa_persist.sh" --term-ownership-negative-focus "$term_ownership_negative_focus_result" >"$term_ownership_negative_focus_log" 2>&1
    focus_status="$?"
    set -e
    cat "$term_ownership_negative_focus_log"
    [[ "$focus_status" == "0" ]] || return 125
    rg -q '^title_exterior_visual_qa_persist: term ownership negative focus pass ppid1=reaped reclass=unregistered\(rc125\)=no-signal trace-preserved signal_failure=125 ledger=reset$' "$term_ownership_negative_focus_log" || return 125
    [[ -f "$term_ownership_negative_focus_result" && ! -L "$term_ownership_negative_focus_result" ]] || return 125
    recorded_root="$(<"$term_ownership_negative_focus_result")"
    [[ "$recorded_root" == /private/tmp/tsuri_title_persist_term_negative_focus.* && "$(dirname "$recorded_root")" == /private/tmp ]] || return 125
    [[ ! -e "$recorded_root" && ! -L "$recorded_root" ]] || return 125
    trap - EXIT
    cleanup_term_ownership_negative_focus
    term_ownership_negative_focus_log=""
    term_ownership_negative_focus_result=""
    echo "title_exterior_lease_negative_contract: term ownership negative focus pass rc=0 roots=0"
}

if [[ "${1:-}" == "--term-ownership-negative-focus" ]]; then
    run_term_ownership_negative_focus
    exit $?
fi

unsaved_reservation_focus_root=""
cleanup_unsaved_reservation_focus() {
    if [[ -n "$unsaved_reservation_focus_root" && -d "$unsaved_reservation_focus_root" && ! -L "$unsaved_reservation_focus_root" ]]; then
        find "$unsaved_reservation_focus_root" -depth -delete 2>/dev/null || true
    fi
}
run_unsaved_reservation_cleanup_focus() {
    local focus_root
    focus_root="$(mktemp -d /private/tmp/tsuri_title_lease_unsaved_reservation.XXXXXX)"
    unsaved_reservation_focus_root="$focus_root"
    trap cleanup_unsaved_reservation_focus EXIT
    cat >"$focus_root/child.py" <<'PY'
import os
import signal
import subprocess
import sys
import time
from pathlib import Path

signal.signal(signal.SIGTERM, signal.SIG_IGN)
descendant = subprocess.Popen(
    [sys.executable, "-c", "import signal,time; signal.signal(signal.SIGTERM,signal.SIG_IGN); time.sleep(30)"]
)
Path(os.environ["UNSAVED_RESERVATION_CHILD_PID"]).write_text(str(descendant.pid), encoding="utf-8")
time.sleep(30)
PY
    python3 - "$ROOT/tools/export_command_runner.py" "$focus_root" <<'PY'
import importlib.util
import os
from pathlib import Path
import signal
import sys
import time

module_path, root = sys.argv[1:]
root = Path(root)
spec = importlib.util.spec_from_file_location("unsaved_reservation_runner", module_path)
assert spec is not None and spec.loader is not None
module = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = module
spec.loader.exec_module(module)
module.os.environ.pop(module.OWNER_LEASE_PATH_ENV, None)
module.os.environ.pop(module.OWNER_LEASE_ID_ENV, None)
original_reserve = module._reserve_process_identity
original_identity = module._process_identity

def wait_child_gone(pid_path):
    child_pid = int(pid_path.read_text())
    for _ in range(100):
        try:
            module.os.kill(child_pid, 0)
        except ProcessLookupError:
            return
        if module._process_field(child_pid, "stat").startswith("Z"):
            return
        time.sleep(0.02)
    raise AssertionError(f"unsaved reservation descendant remained: {child_pid}")

def run_case(name, reserve_failure, identity_failure=False):
    case_root = root / name
    case_root.mkdir()
    pid_path = case_root / "child.pid"
    log_path = case_root / "runner.log"
    module.os.environ["UNSAVED_RESERVATION_CHILD_PID"] = str(pid_path)
    module._reserve_process_identity = reserve_failure
    if identity_failure:
        module._process_identity = lambda _pid: None
    result = module.run_command(
        ["python3", str(root / "child.py")],
        timeout_seconds=5.0,
        grace_seconds=0.1,
        log_path=log_path,
        echo=False,
    )
    assert pid_path.is_file()
    wait_child_gone(pid_path)
    return result

def fail_owner(_pid, _initial):
    pid_path = Path(os.environ["UNSAVED_RESERVATION_CHILD_PID"])
    for _ in range(100):
        if pid_path.exists():
            break
        time.sleep(0.01)
    raise module.OwnerLeaseError("synthetic unsaved reservation failure")

def fail_interrupt(_pid, _initial):
    pid_path = Path(os.environ["UNSAVED_RESERVATION_CHILD_PID"])
    for _ in range(100):
        if pid_path.exists():
            break
        time.sleep(0.01)
    raise module.CommandInterrupted(signal.SIGTERM)

assert run_case("owner", fail_owner, identity_failure=True) == 125
module._process_identity = original_identity
assert run_case("pending", fail_interrupt) == 128 + signal.SIGTERM
module._reserve_process_identity = original_reserve
print("title_exterior_lease_negative_contract: unsaved reservation/pending emergency reap pass rc125/143")
PY
    trap - EXIT
    cleanup_unsaved_reservation_focus
    unsaved_reservation_focus_root=""
}
if [[ "${1:-}" == "--unsaved-reservation-cleanup-focus" ]]; then
    run_unsaved_reservation_cleanup_focus
    exit $?
fi

run_post_spawn_inspection_focus() {
    local post_spawn_root post_spawn_pid_path post_spawn_log post_spawn_script
    local post_spawn_status post_spawn_pid post_spawn_state
    post_spawn_root="$(mktemp -d /private/tmp/tsuri_title_lease_post_spawn_error.XXXXXX)"
    post_spawn_cleanup() {
        [[ -d "$post_spawn_root" && ! -L "$post_spawn_root" ]] && find "$post_spawn_root" -depth -delete
    }
    trap post_spawn_cleanup EXIT
    post_spawn_pid_path="$post_spawn_root/child.pid"
    post_spawn_log="$post_spawn_root/runner.log"
    post_spawn_script="$post_spawn_root/child.py"
    cat >"$post_spawn_script" <<'PY'
import os
import signal
import subprocess
import sys
import time
from pathlib import Path

signal.signal(signal.SIGTERM, signal.SIG_IGN)
descendant = subprocess.Popen(
    [sys.executable, "-c", "import signal,time; signal.signal(signal.SIGTERM, signal.SIG_IGN); time.sleep(30)"],
    close_fds=True,
)
Path(os.environ["TSURI_POST_SPAWN_CHILD_PID_PATH"]).write_text(str(descendant.pid), encoding="utf-8")
time.sleep(30)
PY
    set +e
    TSURI_POST_SPAWN_CHILD_PID_PATH="$post_spawn_pid_path" \
        python3 - "$ROOT/tools/export_command_runner.py" "$post_spawn_log" "$post_spawn_script" <<'PY'
import importlib.util
from pathlib import Path
import sys

module_path, log_path, script_path = sys.argv[1:]
spec = importlib.util.spec_from_file_location("post_spawn_owner_error_runner", module_path)
assert spec is not None and spec.loader is not None
module = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = module
spec.loader.exec_module(module)

original_verified_group_members = module._verified_group_members
state = {"raised": False}

def fail_once(process_group_id, saved_members, saved_identity):
    if not state["raised"]:
        state["raised"] = True
        raise module.OwnerLeaseError("synthetic post-spawn inspection failure")
    return original_verified_group_members(process_group_id, saved_members, saved_identity)

module._verified_group_members = fail_once
result = module.run_command(
    ["python3", script_path],
    timeout_seconds=5.0,
    grace_seconds=0.1,
    log_path=Path(log_path),
    echo=False,
)
assert state["raised"]
raise SystemExit(result)
PY
    post_spawn_status=$?
    set -e
    cat "$post_spawn_log"
    [[ "$post_spawn_status" == "125" ]]
    [[ -s "$post_spawn_pid_path" ]]
    post_spawn_pid="$(<"$post_spawn_pid_path")"
    for _post_spawn_attempt in $(seq 1 100); do
        if ! kill -0 "$post_spawn_pid" 2>/dev/null; then
            break
        fi
        sleep 0.02
    done
    if kill -0 "$post_spawn_pid" 2>/dev/null; then
        post_spawn_state="$(ps -o stat= -p "$post_spawn_pid" 2>/dev/null | tr -d ' ' || true)"
        [[ "$post_spawn_state" == Z* ]] || {
            echo "title_exterior_lease_negative_contract: post-spawn child residue: $post_spawn_pid" >&2
            return 125
        }
    fi
    echo "title_exterior_lease_negative_contract: post-spawn inspection emergency cleanup pass rc=125"
    post_spawn_cleanup
    trap - EXIT
}

if [[ "${1:-}" == "--post-spawn-inspection-focus" ]]; then
    run_post_spawn_inspection_focus
    exit $?
fi

python3 - "$ROOT/tools/export_command_runner.py" <<'PY'
import importlib.util
import os
from types import SimpleNamespace
import sys

module_path = sys.argv[1]
spec = importlib.util.spec_from_file_location("export_command_runner_under_test", module_path)
module = importlib.util.module_from_spec(spec)
assert spec.loader is not None
sys.modules[spec.name] = module
spec.loader.exec_module(module)

class FakePath:
    def __init__(self, *parts):
        self.path = os.path.join(*parts)

    def read_text(self, encoding=None):
        assert self.path.endswith("/status")
        return f"Uid:\t{os.getuid()}\t{os.getuid()}\t{os.getuid()}\t{os.getuid()}\n"

original_listdir = module.os.listdir
original_stat = module.os.stat
original_readlink = module.os.readlink
original_path = module.Path
original_churn = module._candidate_churn
try:
    module.os.listdir = lambda path: ["424242"] if path == "/proc" else original_listdir(path)
    module.os.stat = lambda path, follow_symlinks=False: SimpleNamespace(st_uid=os.getuid()) if path == "/proc/424242" else original_stat(path, follow_symlinks=follow_symlinks)
    module.Path = FakePath
    module.os.readlink = lambda path: (_ for _ in ()).throw(FileNotFoundError(path))
    module._candidate_churn = lambda pid: False
    assert module._scan_linux_lease_holders("/private/tmp/lease", (1, 2)) == []
finally:
    module.os.listdir = original_listdir
    module.os.stat = original_stat
    module.os.readlink = original_readlink
    module.Path = original_path
    module._candidate_churn = original_churn

print("title_exterior_lease_negative_contract: linux fd-missing non-holder pass")
PY

python3 - "$ROOT/tools/export_command_runner.py" <<'PY'
import importlib.util
import sys

module_path = sys.argv[1]
spec = importlib.util.spec_from_file_location("export_command_runner_signal_under_test", module_path)
module = importlib.util.module_from_spec(spec)
assert spec.loader is not None
sys.modules[spec.name] = module
spec.loader.exec_module(module)

holder = module.OwnerLeaseHolder(pid=424242, start="old-start")
configuration = ("/private/tmp/lease", "1:2")
original_platform = module.sys.platform
original_current = module._lease_holder_is_current
original_kill = module.os.kill
try:
    module.sys.platform = "darwin"
    module._lease_holder_is_current = lambda config, candidate: False
    module.os.kill = lambda *args: (_ for _ in ()).throw(AssertionError("stale holder was signaled"))
    assert module._signal_one_lease_holder(configuration, holder, module.signal.SIGKILL) is False
finally:
    module.sys.platform = original_platform
    module._lease_holder_is_current = original_current
    module.os.kill = original_kill

print("title_exterior_lease_negative_contract: stale holder start mismatch refused signal")
PY

same_session_log="$(mktemp /private/tmp/tsuri_title_lease_same_session_contract.XXXXXX)"
rg -q 'close_fds=True' "$ROOT/tools/title_exterior_visual_qa_persist.sh"
rg -q 'start_new_session=True' "$ROOT/tools/title_exterior_visual_qa_persist.sh"
trusted_stdio_callees=(
    "$ROOT/tools/process_title_exterior_assets.py"
    "$ROOT/tools/title_exterior_same_state_capture.sh"
    "$ROOT/tools/title_exterior_boot_capture.sh"
    "$ROOT/tools/title_exterior_boot_publish.sh"
    "$ROOT/tools/build_title_exterior_product_evidence.py"
)
for trusted_callee in "${trusted_stdio_callees[@]}"; do
    [[ -f "$trusted_callee" ]] || {
        echo "missing trusted run_managed callee: $trusted_callee" >&2
        exit 125
    }
    if rg -n 'close_fds[[:space:]]*=|start_new_session[[:space:]]*=|os\.setsid\(|(^|[[:space:]])setsid([[:space:]]|$)' "$trusted_callee"; then
        echo "trusted run_managed callee closes stdio or creates a detached session: $trusted_callee" >&2
        exit 125
    fi
done
echo "title_exterior_lease_negative_contract: trusted run_managed stdio allowlist pass"
set +e
"$ROOT/tools/title_exterior_visual_qa_persist.sh" --same-session-close-fds-focus >"$same_session_log" 2>&1
same_session_status=$?
set -e
cat "$same_session_log"
rg -q '^title_exterior_visual_qa_persist: same-session close_fds path pass rc=125$' "$same_session_log"
[[ "$same_session_status" == "0" ]]
unlink "$same_session_log"
echo "title_exterior_lease_negative_contract: production stdio secondary lease pass"

no_lease_root="$(mktemp -d /private/tmp/tsuri_title_lease_no_lease_contract.XXXXXX)"
no_lease_pid_path="$no_lease_root/child.pid"
no_lease_log="$no_lease_root/runner.log"
set +e
env -u TSURI_TITLE_GUARD_OWNER_LEASE_PATH -u TSURI_TITLE_GUARD_OWNER_LEASE_ID \
    CHILD_PID_PATH="$no_lease_pid_path" \
    python3 "$ROOT/tools/export_command_runner.py" run \
    --timeout-seconds 5 --term-grace-seconds 0.1 --log "$no_lease_log" -- \
    python3 -c 'import os,signal,subprocess,sys,time; from pathlib import Path; child=subprocess.Popen([sys.executable,"-c","import signal,time; signal.signal(signal.SIGTERM,signal.SIG_IGN); time.sleep(30)"], close_fds=True); Path(os.environ["CHILD_PID_PATH"]).write_text(str(child.pid), encoding="utf-8"); time.sleep(2.5)'
no_lease_status=$?
set -e
cat "$no_lease_log"
[[ "$no_lease_status" == "125" ]]
rg -q 'cleaned surviving owned process after command exit 0' "$no_lease_log"
no_lease_pid="$(<"$no_lease_pid_path")"
for _no_lease_attempt in $(seq 1 100); do
    if ! kill -0 "$no_lease_pid" 2>/dev/null; then
        break
    fi
    sleep 0.02
done
if kill -0 "$no_lease_pid" 2>/dev/null; then
    echo "title_exterior_lease_negative_contract: no-lease child residue: $no_lease_pid" >&2
    exit 125
fi
find "$no_lease_root" -depth -delete
echo "title_exterior_lease_negative_contract: leader-exit no-lease boundary pass"

run_post_spawn_inspection_focus
