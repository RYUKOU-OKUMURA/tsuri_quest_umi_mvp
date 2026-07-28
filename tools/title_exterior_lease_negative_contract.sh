#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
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
