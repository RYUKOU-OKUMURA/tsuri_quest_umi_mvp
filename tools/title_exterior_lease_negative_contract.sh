#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"

run_process_handoff_static_focus() {
    local handoff_contract="$ROOT/tools/title_exterior_process_handoff_contract.sh"
    local runner_self_test="$ROOT/tools/export_command_runner_self_test.py"
    local persist_contract="$ROOT/tools/title_exterior_visual_qa_persist_contract.sh"
    local trusted_callee
    rg -q --fixed-strings -- 'run_managed() {' "$ROOT/tools/title_exterior_visual_qa_persist.sh"
    rg -q --fixed-strings -- 'TSURI_EXPORT_COMMAND_RUNNER_HANDOFF_RECORD' \
        "$ROOT/tools/title_exterior_visual_qa_persist.sh"
    [[ -f "$handoff_contract" && -f "$runner_self_test" ]]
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
            return 125
        }
        if rg -n 'close_fds[[:space:]]*=|start_new_session[[:space:]]*=|os\.setsid\(|(^|[[:space:]])setsid([[:space:]]|$)' "$trusted_callee"; then
            echo "trusted run_managed callee closes stdio or creates a detached session: $trusted_callee" >&2
            return 125
        fi
    done
    python3 - "$persist_contract" "$runner_self_test" "$handoff_contract" <<'PY'
import ast
from pathlib import Path
import re
import sys

persist_contract_source = Path(sys.argv[1]).read_text(encoding="utf-8")
self_test_source = Path(sys.argv[2]).read_text(encoding="utf-8")
handoff_source = Path(sys.argv[3]).read_text(encoding="utf-8")


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def matching_fi_end(source, start, label):
    """Return the end offset of the Bash if block beginning at start."""
    lines = source[start:].splitlines(keepends=True)
    depth = 0
    heredoc = None
    offset = start
    for line in lines:
        stripped = line.strip()
        if heredoc is not None:
            if stripped == heredoc:
                heredoc = None
            offset += len(line)
            continue
        if stripped.startswith("#"):
            offset += len(line)
            continue
        if re.match(r"^if(?:\s|$)", stripped):
            depth += 1
        if re.match(r"^fi(?:\s*;?\s*)$", stripped):
            depth -= 1
            if depth == 0:
                return offset + len(line)
            if depth < 0:
                break
        heredoc_match = re.search(r"<<-?\s*(['\"]?)([A-Za-z_][A-Za-z0-9_]*)\1", line)
        if heredoc_match:
            heredoc = heredoc_match.group(2)
        offset += len(line)
    raise SystemExit(f"{label} has no corresponding Bash fi")


# The self-test must invoke the process-contract focus through its production
# contract path, rather than merely mentioning the selector.
self_test_tree = ast.parse(self_test_source)
process_focus_calls = []
for node in ast.walk(self_test_tree):
    if not isinstance(node, ast.Call):
        continue
    if not (
        isinstance(node.func, ast.Attribute)
        and isinstance(node.func.value, ast.Name)
        and node.func.value.id == "subprocess"
        and node.func.attr == "run"
        and node.args
        and isinstance(node.args[0], ast.List)
    ):
        continue
    args = node.args[0].elts
    has_persist_contract = any(
        isinstance(arg, ast.Call)
        and isinstance(arg.func, ast.Name)
        and arg.func.id == "str"
        and len(arg.args) == 1
        and isinstance(arg.args[0], ast.Name)
        and arg.args[0].id == "PERSIST_CONTRACT_SCRIPT"
        for arg in args
    )
    has_process_focus = any(
        isinstance(arg, ast.Constant) and arg.value == "--process-contract-focus"
        for arg in args
    )
    if has_persist_contract and has_process_focus:
        process_focus_calls.append(node)
require(
    len(process_focus_calls) == 1,
    "self-test process-contract focus is not uniquely wired to persist contract",
)

# The persist contract's process-handoff case must be the bridge to the
# handoff contract.  Keep the check inside the case arm so a dead string or an
# unrelated diagnostic cannot satisfy the interface contract.
case_start = persist_contract_source.find("      process-handoff)\n")
case_end = persist_contract_source.find("      runner-identity-negative)\n", case_start)
require(case_start >= 0 and case_end > case_start, "persist process-handoff case is missing")
handoff_case = persist_contract_source[case_start:case_end]
require(
    'if bash "$ROOT/tools/title_exterior_process_handoff_contract.sh"; then' in handoff_case,
    "persist process-handoff case is not wired to handoff contract",
)

# The handoff selector must have a real implementation: it dispatches from
# the public focus, builds the fixture, runs it, checks its status, and exits
# with the contract result.  This is source-only; no handoff process is run.
dispatch = 'if [[ "${1:-}" == "--short-lived-identity-focus" && "$#" -eq 1 ]]; then'
dispatch_position = handoff_source.find(dispatch)
dispatch_end = matching_fi_end(handoff_source, dispatch_position, "short-lived dispatch") if dispatch_position >= 0 else -1
body_start_marker = 'if [[ "$short_lived_identity_focus" == "1" ]]; then\n'
body_start = handoff_source.find(body_start_marker)
body_end = handoff_source.find(
    "\n# Keep the short-lived completion fixture in the ordinary handoff gate.",
    body_start,
)
require(
    dispatch_position >= 0 and dispatch_end > dispatch_position and body_start >= 0 and body_end > body_start,
    "short-lived handoff focus is incomplete",
)
require(dispatch_end <= body_start, "short-lived handoff dispatch is not bounded before implementation")
dispatch_block = handoff_source[dispatch_position:dispatch_end]
for marker in (
    "short_lived_identity_focus=1",
    "export TSURI_HANDOFF_LIVE_AUTHORITY_FOCUS=1",
):
    require(marker in dispatch_block, f"short-lived handoff dispatch marker missing: {marker}")
handoff_body = handoff_source[body_start:body_end]
for marker in (
    'short_lived_identity_fixture="$fixture_root/short_lived_identity.py"',
    'assert os.environ.get("TSURI_HANDOFF_LIVE_AUTHORITY_FOCUS") == "1"',
    'if python3 "$short_lived_identity_fixture" "$fixture_root" "$ROOT/tools/export_command_runner.py" "$lease_path" "$lease_identity"; then',
    "short_lived_identity_status=$?",
    'echo "short-lived identity focus failed rc=$short_lived_identity_status" >&2',
    'echo "title_exterior_process_handoff_contract: short-lived identity completion/fallback focus pass"',
    "exit 0",
):
    require(marker in handoff_body, f"short-lived handoff implementation marker missing: {marker}")

print("title_exterior_lease_negative_contract: process handoff static chain pass")
PY
    echo "title_exterior_lease_negative_contract: trusted run_managed stdio/session handoff static pass"
}

if [[ "${1:-}" == "--process-handoff-static-focus" ]]; then
    run_process_handoff_static_focus
    exit $?
fi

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

run_persist_static_selector_focus() {
    local selector="$1" expected_line="$2" focus_status focus_output
    case "$selector" in
        --consumer-cleanup-authority-static-fixtures)
            ;;
        *)
            return 125
            ;;
    esac
    set +e
    focus_output="$("$ROOT/tools/title_exterior_visual_qa_persist.sh" "$selector" 2>&1)"
    focus_status="$?"
    set -e
    printf '%s\n' "$focus_output"
    [[ "$focus_status" == "0" ]] || return 125
    rg -q --fixed-strings -- "$expected_line" <<<"$focus_output" || return 125
}

run_consumer_cleanup_authority_focus() {
    if rg -n 'signal_managed_lease_processes' "$ROOT/tools/title_exterior_visual_qa_persist.sh" >/dev/null 2>&1; then
        echo "title_exterior_lease_negative_contract: obsolete producer lease signal path remains" >&2
        return 125
    fi
    run_persist_static_selector_focus \
        --consumer-cleanup-authority-static-fixtures \
        'title_exterior_visual_qa_persist: consumer cleanup authority static fixtures pass' || return 125
    echo "title_exterior_lease_negative_contract: consumer cleanup authority focus pass rc=0"
}

if [[ "${1:-}" == "--consumer-cleanup-authority-focus" ]]; then
    run_consumer_cleanup_authority_focus
    exit $?
fi

run_persist_mode_static_focus() {
    local mode="$1"
    python3 - "$ROOT/tools/title_exterior_visual_qa_persist.sh" "$mode" <<'PY'
import re
from pathlib import Path
import sys

source = Path(sys.argv[1]).read_text(encoding="utf-8")
mode = sys.argv[2]
mode_pattern = re.compile(
    r'^if \[\[ "\$\{TSURI_PERSIST_CONTRACT_MODE:-\}" == "([^"]+)" \]\]; then$',
    re.MULTILINE,
)
matches = list(mode_pattern.finditer(source))
selected = [match for match in matches if match.group(1) == mode]
if len(selected) != 1:
    raise SystemExit(f"expected one {mode} mode branch, found {len(selected)}")


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def matching_fi_end(source, start, label):
    """Return the end offset of the Bash if block beginning at start."""
    lines = source[start:].splitlines(keepends=True)
    depth = 0
    heredoc = None
    offset = start
    for line in lines:
        stripped = line.strip()
        if heredoc is not None:
            if stripped == heredoc:
                heredoc = None
            offset += len(line)
            continue
        if stripped.startswith("#"):
            offset += len(line)
            continue
        if re.match(r"^if(?:\s|$)", stripped):
            depth += 1
        if re.match(r"^fi(?:\s*;?\s*)$", stripped):
            depth -= 1
            if depth == 0:
                return offset + len(line)
            if depth < 0:
                break
        heredoc_match = re.search(r"<<-?\s*(['\"]?)([A-Za-z_][A-Za-z0-9_]*)\1", line)
        if heredoc_match:
            heredoc = heredoc_match.group(2)
        offset += len(line)
    raise SystemExit(f"{label} has no corresponding Bash fi")


start = selected[0].start()
end = matching_fi_end(source, start, f"{mode} mode")
body = source[start:end]


if mode == "runner_identity_negative":
    for marker in (
        'managed_runner_identity_test_pid=""',
        "cleanup_runner_identity_test() {",
        "runner_identity_fixture_signal() {",
        "begin_signal_critical_spawn || exit 125",
        'load_spawn_ledger_identity "$managed_child_pid" "$managed_runner_identity_test_role" || exit 125',
        'managed_child_generation="linux:0"',
        'managed_child_start="runner-start-mismatch"',
        'managed_child_group="runner-group-mismatch"',
        'managed_child_command="runner-command-mismatch"',
        'managed_runner_identity_matches "$managed_child_pid" && { echo "runner generation mismatch was accepted" >&2; exit 1; }',
        'managed_runner_identity_matches "$managed_child_pid" && { echo "runner start mismatch was accepted" >&2; exit 1; }',
        'managed_runner_identity_matches "$managed_child_pid" && { echo "runner group mismatch was accepted" >&2; exit 1; }',
        'managed_runner_identity_matches "$managed_child_pid" && { echo "runner command mismatch was accepted" >&2; exit 1; }',
        'managed_runner_identity_matches "$managed_child_pid" || { echo "saved runner identity was rejected" >&2; exit 1; }',
        "echo \"title_exterior_visual_qa_persist: runner identity mismatch refused TERM/KILL pass\"",
        "exit 0",
    ):
        require(marker in body, f"runner identity mode marker missing: {marker}")
    require(
        body.count('managed_runner_identity_matches "$managed_child_pid"') == 5,
        "runner identity mode does not check all four mismatches and restored identity",
    )
elif mode == "identity_mismatch_cleanup":
    for marker in (
        'identity_cleanup_root="${TSURI_PERSIST_CONTRACT_ROOT:?}"',
        '[[ -d "$identity_cleanup_root" && ! -L "$identity_cleanup_root" ]] || exit 125',
        'register_owned_tree_authority "$boot_home" boot_home_authority',
        'register_owned_tree_authority "$persist_backup_root" persist_backup_root_authority',
        "acquire_title_exterior_evidence_lock",
        "collect_managed_descendants || exit 125",
        "managed_snapshot_generations[0]='linux:0'",
        "export TSURI_TITLE_EXTERIOR_TEST_FORCE_IDENTITY_MISMATCH=1",
        "exit 1",
    ):
        require(marker in body, f"identity cleanup mode marker missing: {marker}")
else:
    raise SystemExit(f"unexpected mode: {mode}")

trap_position = source.find("trap cleanup_persist_qa EXIT")
cleanup_function_position = source.find("cleanup_persist_qa() {")
require(
cleanup_function_position >= 0
and cleanup_function_position < trap_position < start,
"identity mode is not connected to the persist cleanup EXIT trap",
)
cleanup_region = source[cleanup_function_position:trap_position]
require(
"persist cleanup failed; preserving boot capture artifacts for diagnosis" in cleanup_region,
"persist cleanup authority diagnostic is missing from the connected cleanup trap",
)
PY
}

run_runner_identity_focus() {
    run_persist_mode_static_focus runner_identity_negative || return 125
    echo "title_exterior_lease_negative_contract: runner identity focus static pass"
}

if [[ "${1:-}" == "--runner-identity-focus" ]]; then
    run_runner_identity_focus
    exit $?
fi

run_identity_cleanup_focus() {
    run_persist_mode_static_focus identity_mismatch_cleanup || return 125
    rg -q --fixed-strings -- '--identity-mismatch-negative' \
        "$ROOT/tools/title_exterior_visual_qa_persist_contract.sh" || return 125
    echo "title_exterior_lease_negative_contract: identity cleanup focus static pass"
}

if [[ "${1:-}" == "--identity-cleanup-focus" ]]; then
    run_identity_cleanup_focus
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

def run_case(name, reserve_failure):
    case_root = root / name
    case_root.mkdir()
    pid_path = case_root / "child.pid"
    log_path = case_root / "runner.log"
    module.os.environ["UNSAVED_RESERVATION_CHILD_PID"] = str(pid_path)
    module._reserve_process_identity = reserve_failure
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

owner_reservation_reached = {"value": False}

def fail_owner(pid, initial_identity):
    stable = original_reserve(pid, initial_identity)
    owner_reservation_reached["value"] = True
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

assert run_case("owner", fail_owner) == 125
assert owner_reservation_reached["value"], "owner reservation failure injection was not reached"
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
original_open = module._open_individual_pidfd
original_close = module.os.close
original_kill = module.os.kill
had_pidfd_send_signal = hasattr(module.signal, "pidfd_send_signal")
original_pidfd_send_signal = getattr(module.signal, "pidfd_send_signal", None)
signal_attempts = []
close_attempts = []
stale_identity_checks = []

def forbidden_signal(*args, **kwargs):
    signal_attempts.append((args, kwargs))
    raise AssertionError("Darwin no-stable-handle fixture attempted a signal")

def stale_identity(config, candidate, baseline_exclusions=frozenset()):
    stale_identity_checks.append((config, candidate))
    return False

try:
    module.sys.platform = "darwin"
    module.os.kill = forbidden_signal
    module.signal.pidfd_send_signal = forbidden_signal
    try:
        module._signal_one_lease_holder(configuration, holder, module.signal.SIGKILL)
    except module.OwnerLeaseError as error:
        assert str(error) == "Darwin owned lease holder individual signal has no stable kernel handle", error
    else:
        raise AssertionError("Darwin individual signal without a stable kernel handle was accepted")
    assert signal_attempts == [], signal_attempts

    # Preserve stale identity mismatch coverage with a fake pidfd only: no
    # real process is opened, signaled, or closed by this fixture.
    module.sys.platform = "linux"
    module._open_individual_pidfd = lambda process_id, label: 4242
    module._lease_holder_is_current = stale_identity
    module.os.close = lambda pidfd: close_attempts.append(pidfd)
    result = module._signal_one_lease_holder(configuration, holder, module.signal.SIGKILL)
    assert result is False, result
    assert stale_identity_checks == [(configuration, holder)], stale_identity_checks
    assert close_attempts == [4242], close_attempts
    assert signal_attempts == [], signal_attempts
finally:
    module.sys.platform = original_platform
    module._lease_holder_is_current = original_current
    module._open_individual_pidfd = original_open
    module.os.close = original_close
    module.os.kill = original_kill
    if had_pidfd_send_signal:
        module.signal.pidfd_send_signal = original_pidfd_send_signal
    else:
        delattr(module.signal, "pidfd_send_signal")

print("title_exterior_lease_negative_contract: Darwin no-stable-handle refusal and stale identity mismatch no-signal pass")
PY

run_process_handoff_static_focus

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
