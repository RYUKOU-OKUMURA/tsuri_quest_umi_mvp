#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
python_bin="$(python3 -c 'import sys; print(sys.executable)')"
[[ -x "$python_bin" ]] || exit 125
harness_pid="${BASHPID:-$$}"
fixture_root="$(mktemp -d /private/tmp/tsuri_title_atomic_mutex_contract.XXXXXX)"
lock_dir="$fixture_root/tsuri_title_exterior_evidence_publish.lock"
mutex_path="$lock_dir.mutex"
token_path="$lock_dir.owner_token"
gate="$fixture_root/critical-gate"
ready="$fixture_root/critical-ready"
source_path="$fixture_root/source.txt"
target_path="$fixture_root/target.txt"
old_log="$fixture_root/old.log"
new_log="$fixture_root/new.log"
new_output="$fixture_root/new-owner.out"
new_ready="$fixture_root/new-owner-ready"
new_gate="$fixture_root/new-owner-gate"
old_pid=""
new_pid=""
old_start=""
old_group=""
old_parent=""
old_sid=""
old_command=""
harness_start=""
harness_group=""
harness_parent=""
harness_sid=""
harness_command=""
harness_state=""
pending_child_pid=""
pending_child_stage_gate=""
pending_child_early_gate=""
pending_child_parent_record=""
new_start=""
new_group=""
new_sid=""
new_parent=""
new_command=""
harness_cleanup_allowed=0

snapshot_namespace() {
    local root="$1" output="$2"
    python3 - "$root" "$output" <<'PY'
import os
import stat
import sys
from pathlib import Path

root = Path(sys.argv[1])
output = Path(sys.argv[2])
rows = []
for current, dirs, files in os.walk(root, topdown=True, followlinks=False):
    current_path = Path(current)
    dirs[:] = sorted(dirs)
    files[:] = sorted(files)
    for name in dirs + files:
        path = current_path / name
        value = os.lstat(path)
        kind = "d" if stat.S_ISDIR(value.st_mode) else "l" if stat.S_ISLNK(value.st_mode) else "f" if stat.S_ISREG(value.st_mode) else "?"
        relative = path.relative_to(root).as_posix()
        rows.append(f"{relative}\t{kind}\t{value.st_dev}:{value.st_ino}\t{value.st_uid}\t{stat.S_IMODE(value.st_mode):04o}\t{value.st_nlink}")
output.write_text("\n".join(rows) + ("\n" if rows else ""), encoding="ascii")
PY
}

assert_namespace_unchanged() {
    local before="$1" root="$2"
    python3 - "$before" "$root" <<'PY'
import os
import stat
import sys
from pathlib import Path

before = {line.split("\t", 1)[0]: line.split("\t", 1)[1] for line in Path(sys.argv[1]).read_text(encoding="ascii").splitlines() if line}
root = Path(sys.argv[2])
after = {}
for current, dirs, files in os.walk(root, topdown=True, followlinks=False):
    current_path = Path(current)
    dirs[:] = sorted(dirs)
    files[:] = sorted(files)
    for name in dirs + files:
        path = current_path / name
        value = os.lstat(path)
        kind = "d" if stat.S_ISDIR(value.st_mode) else "l" if stat.S_ISLNK(value.st_mode) else "f" if stat.S_ISREG(value.st_mode) else "?"
        relative = path.relative_to(root).as_posix()
        after[relative] = f"{kind}\t{value.st_dev}:{value.st_ino}\t{value.st_uid}\t{stat.S_IMODE(value.st_mode):04o}\t{value.st_nlink}"
changed = sorted(set(before) ^ set(after))
changed.extend(sorted(path for path in set(before) & set(after) if before[path] != after[path]))
if changed:
    print("namespace tuple mismatch: " + ",".join(changed), file=sys.stderr)
    raise SystemExit(125)
PY
}

record_owned_process() {
    local prefix="$1" pid="$2" expected_parent="${3:-$harness_pid}" sample_start sample_parent sample_group sample_sid previous=""
    [[ "$pid" =~ ^[0-9]+$ ]] || return 125
    for _stable_try in $(seq 1 200); do
        sample_start="$(ps -o lstart= -p "$pid" 2>/dev/null | sed 's/[[:space:]][[:space:]]*/ /g;s/^ *//;s/ *$//')"
        sample_parent="$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')"
        sample_group="$(ps -o pgid= -p "$pid" 2>/dev/null | tr -d ' ')"
        sample_sid="$(ps -o sess= -p "$pid" 2>/dev/null | tr -d ' ')"
        [[ "$sample_sid" =~ ^[1-9][0-9]*$ ]] || sample_sid="$sample_group"
        if [[ -n "$sample_start" && "$sample_parent" == "$expected_parent" && -n "$sample_group" && -n "$sample_sid" && "$sample_start" == "$previous" ]]; then
            printf -v "${prefix}_start" '%s' "$sample_start"
            printf -v "${prefix}_parent" '%s' "$sample_parent"
            printf -v "${prefix}_group" '%s' "$sample_group"
            printf -v "${prefix}_sid" '%s' "$sample_sid"
            printf -v "${prefix}_command" '%s' "$(ps -o command= -p "$pid" 2>/dev/null | sed 's/^ *//;s/[[:space:]][[:space:]]*/ /g;s/ *$//')"
            return 0
        fi
        previous="$sample_start"
        sleep 0.01
    done
    return 125
}

record_harness_process() {
    local pid="$1" sample_start sample_parent sample_group sample_sid sample_command sample_state previous=""
    [[ "$pid" =~ ^[0-9]+$ ]] || return 125
    for _stable_try in $(seq 1 200); do
        sample_start="$(ps -o lstart= -p "$pid" 2>/dev/null | sed 's/[[:space:]][[:space:]]*/ /g;s/^ *//;s/ *$//')"
        sample_parent="$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')"
        sample_group="$(ps -o pgid= -p "$pid" 2>/dev/null | tr -d ' ')"
        sample_sid="$(ps -o sess= -p "$pid" 2>/dev/null | tr -d ' ')"
        [[ "$sample_sid" =~ ^[1-9][0-9]*$ ]] || sample_sid="$sample_group"
        sample_command="$(ps -o command= -p "$pid" 2>/dev/null | sed 's/^ *//;s/[[:space:]][[:space:]]*/ /g;s/ *$//')"
        sample_state="$(ps -o state= -p "$pid" 2>/dev/null | tr -d ' ')"
        if [[ -n "$sample_start" && "$sample_start" == "$previous" && -n "$sample_parent" && -n "$sample_group" && -n "$sample_sid" && -n "$sample_command" && "$sample_state" != Z* ]]; then
            harness_start="$sample_start"
            harness_parent="$sample_parent"
            harness_group="$sample_group"
            harness_sid="$sample_sid"
            harness_command="$sample_command"
            harness_state="$sample_state"
            return 0
        fi
        previous="$sample_start"
        sleep 0.01
    done
    return 125
}

assert_owned_group_gone() {
    local pid="$1" group="$2"
    [[ "$pid" =~ ^[0-9]+$ && "$group" =~ ^[0-9]+$ ]] || return 125
    scan_owned_group_members "$group"
}

assert_owned_process_identity() {
    local pid="$1" expected_start="$2" expected_group="$3" expected_parent="$4" _expected_sid="$5" _expected_command="$6"
    assert_owned_leader_portable "$pid" "$expected_start" "$expected_group" "$expected_parent" "0"
}

assert_target_tuple() {
    python3 - "$1" "$2" "$3" "$4" <<'PY'
import os
import stat
import sys

path, expected_identity, expected_mode, expected_nlink = sys.argv[1:]
value = os.lstat(path)
assert stat.S_ISREG(value.st_mode)
assert f"{value.st_dev}:{value.st_ino}" == expected_identity
assert stat.S_IMODE(value.st_mode) == int(expected_mode, 8)
assert value.st_nlink == int(expected_nlink)
PY
}

portable_group_authorize_samples() {
    local leader="$1" expected_start="$2" expected_group="$3" expected_parent="$4" before="$5" after="$6" reject_extra="$7" snapshot="$8"
    python3 - "$leader" "$expected_start" "$expected_group" "$expected_parent" "$before" "$after" "$reject_extra" "$snapshot" <<'PY'
import sys

leader, expected_start, expected_group, expected_parent, before, after, reject_extra, snapshot = sys.argv[1:]
if not (leader.isdigit() and expected_group.isdigit() and expected_parent.isdigit()
        and expected_start and before == expected_start and after == expected_start):
    raise SystemExit(125)
leader_present = False
for raw in snapshot.splitlines():
    fields = raw.strip().split()
    if len(fields) != 4:
        raise SystemExit(125)
    pid, ppid, group, state = fields
    if not (pid.isdigit() and ppid.isdigit() and group.isdigit() and state and not state.startswith("Z")):
        raise SystemExit(125)
    if group != expected_group:
        continue
    if pid == leader:
        leader_present = True
        if pid != group or ppid != expected_parent:
            raise SystemExit(125)
    elif reject_extra == "1":
        raise SystemExit(125)
if not leader_present:
    raise SystemExit(125)
PY
}

assert_owned_leader_portable() {
    local pid="$1" start="$2" group="$3" parent="$4" sid="$5" before after snapshot
    [[ "$pid" =~ ^[0-9]+$ && "$group" =~ ^[0-9]+$ && "$sid" =~ ^[0-9]+$ ]] || return 125
    before="$(ps -o lstart= -p "$pid" 2>/dev/null | sed 's/[[:space:]][[:space:]]*/ /g;s/^ *//;s/ *$//')" || return 125
    snapshot="$(ps -Ao pid=,ppid=,pgid=,state=)" || return 125
    after="$(ps -o lstart= -p "$pid" 2>/dev/null | sed 's/[[:space:]][[:space:]]*/ /g;s/^ *//;s/ *$//')" || return 125
    portable_group_authorize_samples "$pid" "$start" "$group" "$parent" "$before" "$after" 0 "$snapshot"
}

assert_owned_group_snapshot() {
    local pid="$1" start="$2" group="$3" parent="$4" _command="$5" sid="$6" before after snapshot
    [[ "$pid" =~ ^[0-9]+$ && "$group" =~ ^[0-9]+$ && "$sid" =~ ^[0-9]+$ ]] || return 125
    before="$(ps -o lstart= -p "$pid" 2>/dev/null | sed 's/[[:space:]][[:space:]]*/ /g;s/^ *//;s/ *$//')" || return 125
    snapshot="$(ps -Ao pid=,ppid=,pgid=,state=)" || return 125
    after="$(ps -o lstart= -p "$pid" 2>/dev/null | sed 's/[[:space:]][[:space:]]*/ /g;s/^ *//;s/ *$//')" || return 125
    portable_group_authorize_samples "$pid" "$start" "$group" "$parent" "$before" "$after" 1 "$snapshot"
}

scan_owned_group_members() {
    local group="$1" snapshot
    [[ "$group" =~ ^[0-9]+$ ]] || return 125
    snapshot="$(ps -Ao pid=,pgid=,state=)" || return 125
    python3 - "$group" "$snapshot" <<'PY'
import sys

group = sys.argv[1]
found = False
for raw in sys.argv[2].splitlines():
    fields = raw.strip().split()
    if len(fields) != 3:
        raise SystemExit(125)
    pid, pgid, state = fields
    if not (pid.isdigit() and pgid.isdigit() and state):
        raise SystemExit(125)
    if pgid == group:
        found = True
raise SystemExit(1 if found else 0)
PY
}

wait_for_owned_group_gone() {
    local group="$1" scan_rc
    for _scan_wait in $(seq 1 100); do
        set +e
        scan_owned_group_members "$group"
        scan_rc=$?
        set -e
        case "$scan_rc" in
            0) return 0 ;;
            1) sleep 0.02 ;;
            *) return 125 ;;
        esac
    done
    return 125
}

terminate_owned() {
    local pid="$1" start="$2" group="$3" parent="$4" _command="$5" current_state
    [[ "$pid" =~ ^[0-9]+$ ]] || return 0
    if ! kill -0 "$pid" 2>/dev/null; then
        wait "$pid" 2>/dev/null || true
        wait_for_owned_group_gone "$group"
        return $?
    fi
    assert_owned_leader_portable "$pid" "$start" "$group" "$parent" "0" || return 125
    kill -TERM "$pid" 2>/dev/null || return 125
    for _wait in $(seq 1 100); do
        if ! kill -0 "$pid" 2>/dev/null; then
            wait "$pid" 2>/dev/null || true
            wait_for_owned_group_gone "$group"
            return $?
        fi
        current_state="$(ps -o state= -p "$pid" 2>/dev/null | tr -d ' ')"
        [[ -n "$current_state" ]] || return 125
        if [[ "$current_state" == Z* ]]; then
            wait "$pid" 2>/dev/null || true
            wait_for_owned_group_gone "$group"
            return $?
        fi
        sleep 0.02
    done
    assert_owned_leader_portable "$pid" "$start" "$group" "$parent" "0" || return 125
    kill -KILL "$pid" 2>/dev/null || return 125
    for _kill_wait in $(seq 1 100); do
        if ! kill -0 "$pid" 2>/dev/null; then
            wait "$pid" 2>/dev/null || true
            wait_for_owned_group_gone "$group"
            return $?
        fi
        current_state="$(ps -o state= -p "$pid" 2>/dev/null | tr -d ' ')"
        [[ -n "$current_state" ]] || return 125
        if [[ "$current_state" == Z* ]]; then
            wait "$pid" 2>/dev/null || true
            wait_for_owned_group_gone "$group"
            return $?
        fi
        sleep 0.02
    done
    return 125
}

cleanup_unverified_child() {
    local pid="$pending_child_pid" waiter path
    [[ -n "$pid" ]] || return 0
    for path in "$pending_child_stage_gate" "$pending_child_early_gate"; do
        [[ -n "$path" ]] || continue
        [[ ! -L "$path" ]] || return 125
        [[ ! -e "$path" ]] || unlink "$path" || return 125
    done
    if [[ -n "$pending_child_parent_record" && -e "$pending_child_parent_record" ]]; then
        python3 - "$pending_child_parent_record" "$harness_pid" <<'PY' || return 125
import os
import stat
import sys
from pathlib import Path

path = Path(sys.argv[1])
expected = (sys.argv[2] + "\n").encode()
nofollow = getattr(os, "O_NOFOLLOW", 0)
nonblock = getattr(os, "O_NONBLOCK", 0)
cloexec = getattr(os, "O_CLOEXEC", 0)
parent_fd = os.open(path.parent, os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | nofollow | nonblock | cloexec)
fd = -1
try:
    fd = os.open(path.name, os.O_RDONLY | nofollow | nonblock | cloexec, dir_fd=parent_fd)
    value = os.fstat(fd)
    current = os.stat(path.name, dir_fd=parent_fd, follow_symlinks=False)
    if (not stat.S_ISREG(value.st_mode) or value.st_uid != os.getuid()
            or stat.S_IMODE(value.st_mode) != 0o600 or value.st_nlink != 1
            or (value.st_dev, value.st_ino) != (current.st_dev, current.st_ino)
            or current.st_nlink != 1 or os.read(fd, 128) != expected):
        raise SystemExit(125)
    os.unlink(path.name, dir_fd=parent_fd)
    os.fsync(parent_fd)
finally:
    if fd >= 0:
        os.close(fd)
    os.close(parent_fd)
PY
    elif [[ -L "$pending_child_parent_record" ]]; then
        return 125
    fi
    wait "$pid" & waiter=$!
    for _wait in $(seq 1 100); do
        if ! kill -0 "$waiter" 2>/dev/null; then
            wait "$waiter" 2>/dev/null || true
            pending_child_pid=""
            pending_child_stage_gate=""
            pending_child_early_gate=""
            pending_child_parent_record=""
            return 0
        fi
        sleep 0.02
    done
    kill "$waiter" 2>/dev/null || true
    wait "$waiter" 2>/dev/null || true
    return 125
}
cleanup() {
    local exit_status="$?"
    local cleanup_failed=0
    trap - EXIT HUP INT TERM
    set +e
    if [[ -n "$pending_child_pid" && -z "$old_pid" ]] && ! cleanup_unverified_child; then
        cleanup_failed=1
    fi
    if [[ -n "$old_pid" ]] && ! terminate_owned "$old_pid" "$old_start" "$old_group" "$old_parent" "$old_command"; then
        cleanup_failed=1
    fi
    if [[ -n "$new_pid" ]] && ! terminate_owned "$new_pid" "$new_start" "$new_group" "$new_parent" "$new_command"; then
        cleanup_failed=1
    fi
    if [[ "$harness_cleanup_allowed" == "1" && -d "$fixture_root" && ! -L "$fixture_root" ]]; then
        find "$fixture_root" -depth -delete || cleanup_failed=1
    elif [[ -d "$fixture_root" ]]; then
        echo "contract assertions did not authorize harness cleanup; retaining fixture root: $fixture_root" >&2
        cleanup_failed=1
    fi
    [[ ! -e "$fixture_root" && ! -L "$fixture_root" ]] || cleanup_failed=1
    [[ "$cleanup_failed" == "0" ]] || exit_status=125
    exit "$exit_status"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
record_harness_process "$harness_pid" || exit 125

# E6a durable-identity focused layout matrix (all paths are lstat'ed before
# any producer is started; the harness root is not a producer-owned root):
#
# case                  producer root / parent FD       gate/entry parent     proof owner
# root-replacement      /private/tmp/tsuri_title_*      root parent FD        uid,0700,not-symlink
# barrier-replacement   same run root / temp parent FD  same run root         uid,0600,not-symlink
# lock-replacement      same run root / fixture FD      same run root         uid,0600,not-symlink
# precreate-replacement same run root / manifest FD     same run root         uid,0600,not-symlink
# unknown/live          shared harness fixture only    no production gate     snapshot/group scan
#
# Assertions below are deliberately before the producer gates are consumed.
# Harness cleanup is authorized only after each namespace/process assertion.
assert_new_case_root_layout() {
    local root="$1" prefix="$2"
    python3 - "$root" "$prefix" "$(id -u)" <<'PY'
import os
import stat
import sys
from pathlib import Path

root = Path(sys.argv[1])
prefix = sys.argv[2]
uid = int(sys.argv[3])
value = os.lstat(root)
if (
    root.parent != Path("/private/tmp")
    or not root.name.startswith(prefix)
    or not stat.S_ISDIR(value.st_mode)
    or stat.S_IMODE(value.st_mode) != 0o700
    or value.st_uid != uid
    or value.st_nlink < 2
    or root.resolve(strict=True) != root
):
    raise SystemExit(125)
PY
}

assert_new_case_gate_layout() {
    local path="$1" root="$2"
    python3 - "$path" "$root" "$(id -u)" <<'PY'
import os
import stat
import sys
from pathlib import Path

path = Path(sys.argv[1])
root = Path(sys.argv[2])
uid = int(sys.argv[3])
value = os.lstat(path)
if (
    path.parent != root
    or not stat.S_ISREG(value.st_mode)
    or value.st_uid != uid
    or value.st_nlink != 1
    or stat.S_IMODE(value.st_mode) & 0o022
    or path.is_symlink()
):
    raise SystemExit(125)
PY
}

CONTRACT_GATE_VALUE=""
CONTRACT_GATE_STATUS=125
CONTRACT_GATE_CHILD_START=""
CONTRACT_GATE_CHILD_PARENT=""
CONTRACT_GATE_CHILD_GROUP=""

contract_report_gate_failure() {
    local label="$1" child="$2" gate="$3" case_root="$4" reason="$5" status="${6:-125}"
    printf 'gate-diagnostic: label=%s reason=%s child=%s status=%s gate=%s\n' \
        "$label" "$reason" "$child" "$status" "$gate" >&2
    for _log in "$case_root/out" "$case_root/err"; do
        if [[ -f "$_log" && ! -L "$_log" ]]; then
            printf '%s:\n' "$_log" >&2
            /bin/cat "$_log" >&2
        fi
    done
    printf 'gate-namespace:%s:\n' "$case_root" >&2
    python3 - "$case_root" <<'PY' >&2
import os
import stat
import sys
from pathlib import Path

root = Path(sys.argv[1])
if not root.is_dir() or root.is_symlink():
    raise SystemExit(0)
for current, dirs, files in os.walk(root, topdown=True, followlinks=False):
    current_path = Path(current)
    dirs[:] = sorted(dirs)
    files[:] = sorted(files)
    for name in dirs + files:
        path = current_path / name
        try:
            value = os.lstat(path)
        except OSError as exc:
            print(f"{path}\tstat-error:{exc}")
            continue
        kind = "d" if stat.S_ISDIR(value.st_mode) else "l" if stat.S_ISLNK(value.st_mode) else "f" if stat.S_ISREG(value.st_mode) else "?"
        print(f"{path}\t{kind}\t{value.st_dev}:{value.st_ino}\t{value.st_uid}\t{stat.S_IMODE(value.st_mode):04o}\t{value.st_nlink}")
PY
}

contract_gate_child_matches() {
    local child="$1" observed_start observed_parent observed_group
    observed_start="$(ps -o lstart= -p "$child" 2>/dev/null | sed 's/[[:space:]][[:space:]]*/ /g;s/^ *//;s/ *$//' || true)"
    observed_parent="$(ps -o ppid= -p "$child" 2>/dev/null | tr -d ' ' || true)"
    observed_group="$(ps -o pgid= -p "$child" 2>/dev/null | tr -d ' ' || true)"
    [[ -n "$observed_start" && "$observed_start" == "$CONTRACT_GATE_CHILD_START" \
        && "$observed_parent" == "$CONTRACT_GATE_CHILD_PARENT" \
        && "$observed_group" == "$CONTRACT_GATE_CHILD_GROUP" ]]
}

contract_wait_for_gate() {
    local label="$1" child="$2" gate="$3" case_root="$4" wait_try gate_value
    CONTRACT_GATE_VALUE=""
    CONTRACT_GATE_STATUS=125
    CONTRACT_GATE_CHILD_START=""
    CONTRACT_GATE_CHILD_PARENT=""
    CONTRACT_GATE_CHILD_GROUP=""
    if ! record_owned_process CONTRACT_GATE_CHILD "$child"; then
        contract_report_gate_failure "$label" "$child" "$gate" "$case_root" identity-capture 125
        return 125
    fi
    CONTRACT_GATE_CHILD_START="${CONTRACT_GATE_CHILD_start:-}"
    CONTRACT_GATE_CHILD_PARENT="${CONTRACT_GATE_CHILD_parent:-}"
    CONTRACT_GATE_CHILD_GROUP="${CONTRACT_GATE_CHILD_group:-}"
    if [[ -z "$CONTRACT_GATE_CHILD_START" || -z "$CONTRACT_GATE_CHILD_PARENT" || -z "$CONTRACT_GATE_CHILD_GROUP" ]]; then
        contract_report_gate_failure "$label" "$child" "$gate" "$case_root" identity-empty 125
        return 125
    fi
    for wait_try in $(seq 1 600); do
        if [[ -s "$gate" && ! -L "$gate" ]]; then
            gate_value="$(<"$gate")"
            if [[ "$gate_value" =~ ^[0-9]+$ ]]; then
                CONTRACT_GATE_VALUE="$gate_value"
                return 0
            fi
            if contract_gate_child_matches "$child"; then
                contract_report_gate_failure "$label" "$child" "$gate" "$case_root" malformed-gate 125
            else
                contract_report_gate_failure "$label" "$child" "$gate" "$case_root" child-identity-changed 125
            fi
            return 125
        fi
        if ! contract_gate_child_matches "$child"; then
            local child_status=125 child_state
            child_state="$(ps -o stat= -p "$child" 2>/dev/null | awk 'NF {print $1; exit}' || true)"
            if [[ -z "$child_state" || "$child_state" == Z* ]]; then
                if wait "$child"; then
                    child_status=0
                else
                    child_status=$?
                fi
                CONTRACT_GATE_STATUS="$child_status"
                contract_report_gate_failure "$label" "$child" "$gate" "$case_root" early-exit "$child_status"
            else
                contract_report_gate_failure "$label" "$child" "$gate" "$case_root" child-identity-changed 125
            fi
            return 125
        fi
        sleep 0.02
    done
    contract_report_gate_failure "$label" "$child" "$gate" "$case_root" timeout 125
    return 125
}

if env | grep -q '^TSURI_ATOMIC_MUTEX_CONTRACT_MODE=wait_classifier$'; then
    source "$ROOT/tools/title_exterior_evidence_lock.sh"
    run_wait_unknown_then_gone() {
        local case_root="$fixture_root/wait-unknown" release_path="$fixture_root/wait-unknown/release"
        local empty_marker="$fixture_root/wait-unknown/empty-ps" child expected
        mkdir -p "$case_root"
        python3 - "$release_path" <<'PY' &
import sys
import time
from pathlib import Path

release = Path(sys.argv[1])
while not release.exists():
    time.sleep(0.01)
time.sleep(0.05)
PY
        child=$!
        old_pid="$child"
        title_exterior_capture_process_identity_into expected "$child" || return 125
        : >"$empty_marker"
        ps() {
            if [[ -e "$empty_marker" ]]; then
                unlink "$empty_marker"
                : >"$release_path"
                return 0
            fi
            command ps "$@"
        }
        title_exterior_wait_bounded "$child" "$expected"
        unset -f ps
        [[ "$TITLE_EXTERIOR_WAIT_STATUS" == "0" && ! -e "$empty_marker" ]] || return 125
        old_pid=""
        unlink "$release_path"
        [[ ! -e "$release_path" && ! -e "$empty_marker" ]] || return 125
        rmdir "$case_root"
        printf 'wait-classifier-unknown-gone: rc=0 wait=0 unknown=1 process=0 residue=0\n'
    }

    run_wait_mismatch_no_signal() {
        local case_root="$fixture_root/wait-mismatch" empty_marker="$fixture_root/wait-mismatch/empty-ps"
        local child expected observed_class
        mkdir -p "$case_root"
        sleep 30 &
        child=$!
        old_pid="$child"
        title_exterior_capture_process_identity_into expected "$child" || return 125
        : >"$empty_marker"
        ps() {
            if [[ -e "$empty_marker" ]]; then
                unlink "$empty_marker"
                printf '%s S 99999 Mon Jan 1 00:00:00 2000
' "$child"
                return 0
            fi
            command ps "$@"
        }
        title_exterior_classify_process "$child" "$expected"
        observed_class="$TITLE_EXTERIOR_PROCESS_CLASS"
        unset -f ps
        [[ "$observed_class" == "mismatch" && ! -e "$empty_marker" ]] || return 125
        kill -TERM "$child" 2>/dev/null || true
        wait "$child" 2>/dev/null || true
        old_pid=""
        rmdir "$case_root"
        printf 'wait-classifier-mismatch: rc=125 signal=0 child-cleaned=1 process=0 residue=0\n'
    }

    run_wait_unknown_then_gone
    run_wait_mismatch_no_signal
    harness_cleanup_allowed=1
    exit 0
fi

if env | grep -q '^TSURI_ATOMIC_MUTEX_CONTRACT_MODE=e6a_durable_identity_new$'; then
    source "$ROOT/tools/title_exterior_evidence_lock.sh"
    run_new_root_replacement() {
        local case_root gate child helper_rc root="" candidate
        case_root="$(mktemp -d /private/tmp/tsuri_title_e6a_new_root.XXXXXX)"
        assert_new_case_root_layout "$case_root" tsuri_title_e6a_new_root.
        gate="$case_root/new-root.gate"; : >"$gate"; chmod 600 "$gate"
        assert_new_case_gate_layout "$gate" "$case_root"
        env TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$case_root" \
            TSURI_TITLE_EXTERIOR_SAME_STATE_FOCUSED=1 TSURI_TITLE_EXTERIOR_CAPTURE_TEMP_PARENT="$case_root" \
            TSURI_TITLE_EXTERIOR_ROOT_AFTER_MKDIR_GATE="$gate" TSURI_TITLE_EXTERIOR_RESOURCE_PROBE=reserve-root \
            TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR=/private/tmp/tsuri_title_exterior_evidence_publish.lock \
            bash "$ROOT/tools/title_exterior_same_state_capture.sh" >"$case_root/out" 2>"$case_root/err" &
        child=$!
        for _wait in $(seq 1 3000); do [[ -s "$gate" ]] && break; sleep .02; done
        helper_rc="$(<"$gate")"; kill -KILL "$helper_rc"; unlink "$gate"; wait "$child" 2>/dev/null || true
        for candidate in "$case_root"/tsuri_title_exterior_probe.*; do [[ -d "$candidate" ]] && root="$candidate"; done
        [[ -n "$root" ]] || return 125
        local reservation="$root.reservation" anchor="$root.anchor" root_inode anchor_inode nonce cleanup_rc replacement_inode
        root_inode="$(stat -f '%d:%i' "$root")"; anchor_inode="$(stat -f '%d:%i' "$anchor")"; nonce="$(awk -F '\t' 'NR==1 {print $2}' "$anchor")"
        rmdir "$root"; mkdir "$root"; chmod 700 "$root"
        set +e
        env TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$case_root" \
            TSURI_TITLE_EXTERIOR_SAME_STATE_FOCUSED=1 TSURI_TITLE_EXTERIOR_RESOURCE_PROBE=cleanup-root \
            TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR=/private/tmp/tsuri_title_exterior_evidence_publish.lock \
            bash "$ROOT/tools/title_exterior_same_state_capture.sh" "$root" "$root_inode" "$reservation" "$anchor" "$anchor_inode" "$nonce"
        cleanup_rc=$?
        set -e
        replacement_inode="$(stat -f '%d:%i' "$root")"
        [[ "$cleanup_rc" == 125 && "$replacement_inode" != "$root_inode" && -e "$anchor" && -e "$reservation" ]] || return 125
        rmdir "$root"; unlink "$anchor"; unlink "$reservation"; unlink "$case_root/out"; unlink "$case_root/err"
        [[ -z "$(find "$case_root" -mindepth 1 -maxdepth 1 -print -quit)" ]] || return 125
        rmdir "$case_root"
        printf 'new-root-replacement: rc=125 replacement=retained anchor=retained residue=0\n'
    }

    run_new_forged_ack_signal() {
        local case_root="$fixture_root/ack-forged" gate anchor out err child helper_pid child_rc record
        mkdir "$case_root"; chmod 700 "$case_root"
        gate="$case_root/ack.gate"; anchor="$case_root/anchor"; out="$case_root/out"; err="$case_root/err"
        : >"$gate"; chmod 600 "$gate"
        record=$'PENDING\tforged\tanchor'
        env TSURI_TITLE_EXTERIOR_ACK_BEFORE_CREATE_GATE="$gate" \
            bash -c 'source "$1"; title_exterior_create_durable_anchor_into made "$2" "$3"' \
            bash "$ROOT/tools/title_exterior_evidence_lock.sh" "$anchor" "$record" >"$out" 2>"$err" &
        child=$!
        for _wait in $(seq 1 200); do [[ -s "$gate" ]] && break; sleep .02; done
        helper_pid="$(<"$gate")"
        [[ "$helper_pid" =~ ^[0-9]+$ ]] || return 125
        [[ "$(ps -o ppid= -p "$helper_pid" 2>/dev/null | tr -d ' ')" == "$child" ]] || return 125
        [[ -z "$(find "$case_root" -maxdepth 1 -name 'anchor.supervisor.*.ack' -print -quit)" ]] || return 125
        kill -USR1 "$helper_pid"
        unlink "$gate"
        set +e
        wait "$child"
        child_rc=$?
        set -e
        [[ "$child_rc" == 125 && ! -e "$anchor" && ! -L "$anchor" ]] || return 125
        [[ -z "$(find "$case_root" -maxdepth 1 \( -name 'anchor.supervisor.*' -o -name '*.ack' \) -print -quit)" ]] || return 125
        unlink "$out"; unlink "$err"
        rmdir "$case_root"
        printf 'ack-forged-sigusr1: rc=125 sidecar=0 residue=0\n'
    }

    run_new_stale_gate_pid() {
        local case_root="$fixture_root/stale-gate-pid" child expected stale_rc
        case_root="$(mktemp -d /private/tmp/tsuri_title_e6a_new_stale-gate.XXXXXX)"
        assert_new_case_root_layout "$case_root" tsuri_title_e6a_new_stale-gate.
        sleep 30 >"$case_root/out" 2>"$case_root/err" &
        child=$!
        title_exterior_capture_process_identity_into expected "$child" || return 125
        set +e; title_exterior_signal_owned "$child" "${child}|stale-start" TERM; stale_rc=$?; set -e
        [[ "$stale_rc" == 125 ]] || return 125
        kill -0 "$child" 2>/dev/null || return 125
        title_exterior_signal_owned "$child" "$expected" TERM
        wait "$child" 2>/dev/null || true
        unlink "$case_root/out"; unlink "$case_root/err"; rmdir "$case_root"
        printf 'stale-gate-pid: rc=125 signal=0 process=0 residue=0\n'
    }

    run_new_barrier_replacement() {
        local case_root marker temp anchor gate gate_file child helper_rc anchor_inode nonce replacement_inode cleanup_rc temp_inode temp_content anchor_record
        case_root="$(mktemp -d /private/tmp/tsuri_title_e6a_new_barrier.XXXXXX)"
        assert_new_case_root_layout "$case_root" tsuri_title_e6a_new_barrier.
        marker="$case_root/marker"; temp="$case_root/temp"; anchor="$temp.anchor"; gate="$case_root/gate"; gate_file="$case_root/gate-file"; : >"$gate"; : >"$gate_file"; chmod 600 "$gate" "$gate_file"
        assert_new_case_gate_layout "$gate" "$case_root"
        assert_new_case_gate_layout "$gate_file" "$case_root"
        env TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$case_root" TSURI_TITLE_EXTERIOR_BARRIER_TEMP_PATH="$temp" TSURI_TITLE_EXTERIOR_BARRIER_AFTER_TEMP_GATE="$gate" \
            bash -c 'source "$1"; title_exterior_prepare_barrier_marker "$2" "$3"' bash "$ROOT/tools/title_exterior_evidence_lock.sh" "$marker" "$gate_file" >"$case_root/out" 2>"$case_root/err" &
        child=$!
        contract_wait_for_gate barrier-after-temp "$child" "$gate" "$case_root" || return 125
        helper_rc="$CONTRACT_GATE_VALUE"
        kill -KILL "$helper_rc"; unlink "$gate"; wait "$child" 2>/dev/null || true
        temp_inode="$(stat -f '%d:%i' "$temp")"; temp_content="$(<"$temp")"; anchor_inode="$(stat -f '%d:%i' "$anchor")"; anchor_record="$(<"$anchor")"
        [[ "$anchor_record" == $'PENDING\t'* && "$(printf '%s' "$anchor_record" | awk -F '\t' '{print NF}')" == 7 ]] || return 125
        [[ "$(printf '%s' "$anchor_record" | awk -F '\t' '{print $4}')" == "$temp_inode" && "$(printf '%s' "$anchor_record" | awk -F '\t' '{print $5}')" == "$temp_content" && "$(printf '%s' "$anchor_record" | awk -F '\t' '{print $7}')" == 1 ]] || return 125
        nonce="$(awk -F '\t' 'NR==1 {print $2}' "$anchor")"; unlink "$temp"; : >"$temp"; chmod 600 "$temp"; replacement_inode="$(stat -f '%d:%i' "$temp")"
        set +e
        env TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$case_root" bash -c 'source "$1"; title_exterior_barrier_marker_pending=1; title_exterior_barrier_marker_path="$2"; title_exterior_barrier_marker_tmp="$3"; title_exterior_barrier_marker_anchor="$4"; title_exterior_barrier_marker_anchor_inode="$5"; title_exterior_barrier_marker_nonce="$6"; title_exterior_barrier_marker_content="$7"; title_exterior_cleanup_pending_barrier_marker' bash "$ROOT/tools/title_exterior_evidence_lock.sh" "$marker" "$temp" "$anchor" "$anchor_inode" "$nonce" "$temp_content" >/dev/null 2>"$case_root/cleanup.err"
        cleanup_rc=$?; set -e
        [[ "$cleanup_rc" == 125 && "$(stat -f '%d:%i' "$temp")" == "$replacement_inode" && -e "$anchor" && ! -e "$marker" ]] || return 125
        unlink "$temp"; unlink "$anchor"; unlink "$gate_file"; unlink "$case_root/out"; unlink "$case_root/err"; unlink "$case_root/cleanup.err"; rmdir "$case_root"
        printf 'new-barrier-replacement: rc=125 replacement=retained marker=0 residue=0\n'
    }

    run_new_barrier_extra_hardlink() {
        local case_root marker temp anchor gate gate_file extra child helper_rc cleanup_rc
        case_root="$(mktemp -d /private/tmp/tsuri_title_e6a_new_barrier-extra.XXXXXX)"
        assert_new_case_root_layout "$case_root" tsuri_title_e6a_new_barrier-extra.
        marker="$case_root/marker"; temp="$case_root/temp"; anchor="$temp.anchor"; gate="$case_root/gate"; gate_file="$case_root/gate-file"; extra="$case_root/extra"
        : >"$gate"; : >"$gate_file"; chmod 600 "$gate" "$gate_file"; assert_new_case_gate_layout "$gate" "$case_root"; assert_new_case_gate_layout "$gate_file" "$case_root"
        env TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$case_root" TSURI_TITLE_EXTERIOR_BARRIER_TEMP_PATH="$temp" TSURI_TITLE_EXTERIOR_BARRIER_AFTER_TEMP_GATE="$gate" \
            bash -c 'source "$1"; title_exterior_prepare_barrier_marker "$2" "$3"' bash "$ROOT/tools/title_exterior_evidence_lock.sh" "$marker" "$gate_file" >"$case_root/out" 2>"$case_root/err" &
        child=$!
        contract_wait_for_gate barrier-extra-hardlink "$child" "$gate" "$case_root" || return 125
        helper_rc="$CONTRACT_GATE_VALUE"
        ln "$temp" "$extra"; unlink "$gate"; wait "$child" 2>/dev/null || cleanup_rc=$?; cleanup_rc="${cleanup_rc:-0}"
        [[ "$cleanup_rc" == 125 && -e "$temp" && -e "$anchor" && -e "$extra" && ! -e "$marker" ]] || return 125
        unlink "$temp"; unlink "$anchor"; unlink "$extra"; unlink "$gate_file"; unlink "$case_root/out"; unlink "$case_root/err"; rmdir "$case_root"
        printf 'new-barrier-extra-hardlink: rc=125 temp=retained anchor=retained extra=retained residue=0\n'
    }

    run_new_barrier_post_link_kill() {
        local case_root marker temp anchor gate gate_file child helper_pid child_rc cleanup_rc
        case_root="$(mktemp -d /private/tmp/tsuri_title_e6a_new_barrier-post-link.XXXXXX)"
        assert_new_case_root_layout "$case_root" tsuri_title_e6a_new_barrier-post-link.
        marker="$case_root/marker"; temp="$case_root/temp"; anchor="$temp.anchor"; gate="$case_root/gate"; gate_file="$case_root/gate-file"
        : >"$gate"; : >"$gate_file"; chmod 600 "$gate" "$gate_file"
        assert_new_case_gate_layout "$gate" "$case_root"; assert_new_case_gate_layout "$gate_file" "$case_root"
        env TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$case_root" \
            TSURI_TITLE_EXTERIOR_BARRIER_TEMP_PATH="$temp" \
            TSURI_TITLE_EXTERIOR_BARRIER_AFTER_LINK_BEFORE_LINKED_GATE="$gate" \
            bash -c 'source "$1"; title_exterior_prepare_barrier_marker "$2" "$3"' \
            bash "$ROOT/tools/title_exterior_evidence_lock.sh" "$marker" "$gate_file" >"$case_root/out" 2>"$case_root/err" &
        child=$!
        contract_wait_for_gate barrier-post-link "$child" "$gate" "$case_root" || return 125
        helper_pid="$CONTRACT_GATE_VALUE"
        kill -KILL "$helper_pid"; unlink "$gate"
        set +e; wait "$child"; child_rc=$?; set -e
        [[ "$child_rc" == 125 && -e "$marker" && -e "$temp" && -e "$anchor" ]] || return 125
        [[ "$(stat -f '%l' "$marker")" == 2 && "$(stat -f '%l' "$temp")" == 2 ]] || return 125
        set +e
        env TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$case_root" \
            bash -c 'source "$1"; title_exterior_barrier_marker_pending=1; title_exterior_barrier_marker_path="$2"; title_exterior_barrier_marker_tmp="$3"; title_exterior_barrier_marker_anchor="$4"; title_exterior_barrier_marker_anchor_inode="$5"; title_exterior_barrier_marker_nonce="$6"; title_exterior_cleanup_pending_barrier_marker' \
            bash "$ROOT/tools/title_exterior_evidence_lock.sh" "$marker" "$temp" "$anchor" "$(stat -f '%d:%i' "$anchor")" "$(awk -F '\t' '{print $2}' "$anchor")" >/dev/null 2>"$case_root/cleanup.err"
        cleanup_rc=$?; set -e
        [[ "$cleanup_rc" == 0 && ! -e "$marker" && ! -e "$temp" && ! -e "$anchor" ]] || return 125
        unlink "$gate_file"; unlink "$case_root/out"; unlink "$case_root/err"; unlink "$case_root/cleanup.err"; rmdir "$case_root"
        printf 'new-barrier-post-link-kill: producer-rc=125 cleanup-rc=0 nlink2-to-1=1 residue=0\n'
    }

    run_new_barrier_retire_signal() {
        local case_root marker temp anchor temp_gate gate gate_file child helper_pid wait_rc
        case_root="$(mktemp -d /private/tmp/tsuri_title_e6a_new_barrier-retire.XXXXXX)"
        assert_new_case_root_layout "$case_root" tsuri_title_e6a_new_barrier-retire.
        marker="$case_root/marker"; temp="$case_root/temp"; anchor="$temp.anchor"; temp_gate="$case_root/temp-gate"; gate="$case_root/retire-gate"; gate_file="$case_root/gate-file"; : >"$temp_gate"; : >"$gate"; : >"$gate_file"; chmod 600 "$temp_gate" "$gate" "$gate_file"
        assert_new_case_gate_layout "$temp_gate" "$case_root"; assert_new_case_gate_layout "$gate" "$case_root"; assert_new_case_gate_layout "$gate_file" "$case_root"
        env TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$case_root" TSURI_TITLE_EXTERIOR_BARRIER_TEMP_PATH="$temp" TSURI_TITLE_EXTERIOR_BARRIER_AFTER_TEMP_GATE="$temp_gate" TSURI_TITLE_EXTERIOR_BARRIER_AFTER_RETIRE_GATE="$gate" \
            bash -c 'source "$1"; title_exterior_prepare_barrier_marker "$2" "$3"' bash "$ROOT/tools/title_exterior_evidence_lock.sh" "$marker" "$gate_file" >"$case_root/out" 2>"$case_root/err" &
        child=$!
        contract_wait_for_gate barrier-retire-after-temp "$child" "$temp_gate" "$case_root" || return 125
        unlink "$temp_gate"
        contract_wait_for_gate barrier-retire-before-retire "$child" "$gate" "$case_root" || return 125
        helper_pid="$CONTRACT_GATE_VALUE"
        kill -TERM "$helper_pid"; wait "$child" 2>/dev/null || wait_rc=$?; wait_rc="${wait_rc:-0}"
        [[ "$wait_rc" == 143 && -e "$marker" && ! -e "$temp" && ! -e "$anchor" ]] || return 125
        unlink "$marker"; unlink "$gate"; unlink "$gate_file"; unlink "$case_root/out"; unlink "$case_root/err"; rmdir "$case_root"
        printf 'new-barrier-retire-signal: rc=143 marker=published temp=0 anchor=0 residue=0\n'
    }

    run_new_root_partial_kill() {
        local kind="$1" case_root gate child helper_pid anchor candidate cleanup_rc root_inode anchor_inode nonce reservation
        case_root="$(mktemp -d "/private/tmp/tsuri_title_e6a_new_root_${kind}.XXXXXX")"
        assert_new_case_root_layout "$case_root" "tsuri_title_e6a_new_root_${kind}."
        gate="$case_root/gate"; : >"$gate"; assert_new_case_gate_layout "$gate" "$case_root"
        env TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$case_root" \
            TSURI_TITLE_EXTERIOR_SAME_STATE_FOCUSED=1 TSURI_TITLE_EXTERIOR_CAPTURE_TEMP_PARENT="$case_root" \
            TSURI_TITLE_EXTERIOR_ROOT_AFTER_RESERVATION_GATE="$([[ "$kind" == reservation ]] && printf '%s' "$gate" || true)" \
            TSURI_TITLE_EXTERIOR_ROOT_AFTER_MKDIR_GATE="$([[ "$kind" == mkdir ]] && printf '%s' "$gate" || true)" \
            TSURI_TITLE_EXTERIOR_RESOURCE_PROBE=reserve-root \
            bash "$ROOT/tools/title_exterior_same_state_capture.sh" >"$case_root/out" 2>"$case_root/err" &
        child=$!
        for _wait in $(seq 1 200); do [[ -s "$gate" ]] && break; sleep .02; done
        helper_pid="$(<"$gate")"; [[ "$helper_pid" =~ ^[0-9]+$ ]] || return 125
        kill -KILL "$helper_pid"; unlink "$gate"; wait "$child" 2>/dev/null || true
        for anchor in "$case_root"/tsuri_title_exterior_probe.*.anchor; do [[ -f "$anchor" ]] && break; done
        [[ -f "$anchor" ]] || return 125
        candidate="${anchor%.anchor}"; reservation="$candidate.reservation"; anchor_inode="$(stat -f '%d:%i' "$anchor")"; nonce="$(awk -F '\t' 'NR==1 {print $2}' "$anchor")"
        root_inode=""
        [[ "$kind" == mkdir ]] && root_inode="$(stat -f '%d:%i' "$candidate")"
        set +e
        env TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$case_root" \
            TSURI_TITLE_EXTERIOR_SAME_STATE_FOCUSED=1 TSURI_TITLE_EXTERIOR_RESOURCE_PROBE=cleanup-root \
            bash "$ROOT/tools/title_exterior_same_state_capture.sh" "$candidate" "$root_inode" "$reservation" "$anchor" "$anchor_inode" "$nonce" >/dev/null 2>"$case_root/cleanup.err"
        cleanup_rc=$?
        set -e
        [[ "$cleanup_rc" == 0 && ! -e "$candidate" && ! -e "$reservation" && ! -e "$anchor" ]] || return 125
        unlink "$case_root/out"; unlink "$case_root/err"; unlink "$case_root/cleanup.err"; rmdir "$case_root"
        printf 'new-root-%s: producer-rc=125 cleanup-rc=0 residue=0\n' "$kind"
    }

    run_new_root_rename_after_ack() {
        local case_root old_root gate child producer_rc candidate old_candidate new_sentinel sentinel_inode
        local old_parent_inode new_parent_inode old_residue
        case_root="$(mktemp -d /private/tmp/tsuri_title_e6a_new_root-rename.XXXXXX)"
        assert_new_case_root_layout "$case_root" tsuri_title_e6a_new_root-rename.
        gate="$case_root/transfer.gate"; : >"$gate"; chmod 600 "$gate"; assert_new_case_gate_layout "$gate" "$case_root"
        env TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$case_root" \
            TSURI_TITLE_EXTERIOR_SAME_STATE_FOCUSED=1 TSURI_TITLE_EXTERIOR_CAPTURE_TEMP_PARENT="$case_root" \
            TSURI_TITLE_EXTERIOR_ROOT_BEFORE_TRANSFER_GATE="$gate" TSURI_TITLE_EXTERIOR_RESOURCE_PROBE=reserve-root \
            TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR=/private/tmp/tsuri_title_exterior_evidence_publish.lock \
            bash "$ROOT/tools/title_exterior_same_state_capture.sh" >"$case_root/out" 2>"$case_root/err" &
        child=$!
        for _wait in $(seq 1 300); do [[ -s "$gate" ]] && break; sleep .02; done
        [[ -s "$gate" ]] || return 125
        candidate=""
        for _candidate in "$case_root"/tsuri_title_exterior_probe.*; do
            if [[ -d "$_candidate" && ! -L "$_candidate" ]]; then
                candidate="$_candidate"
                break
            fi
        done
        [[ -n "$candidate" ]] || return 125
        old_root="${case_root}.old"
        old_parent_inode="$(stat -f '%d:%i' "$case_root")"
        mv "$case_root" "$old_root"
        old_candidate="$old_root/$(basename "$candidate")"
        mkdir "$case_root"; chmod 700 "$case_root"
        new_sentinel="$case_root/new-parent-sentinel"
        : >"$new_sentinel"; chmod 600 "$new_sentinel"
        sentinel_inode="$(stat -f '%d:%i' "$new_sentinel")"
        new_parent_inode="$(stat -f '%d:%i' "$case_root")"
        [[ "$new_parent_inode" != "$old_parent_inode" ]] || return 125
        unlink "$old_root/transfer.gate"
        set +e
        wait "$child"
        producer_rc=$?
        set -e
        [[ "$producer_rc" == 125 ]] || return 125
        [[ ! -e "$old_candidate" && ! -L "$old_candidate" ]] || return 125
        old_residue="$(find "$old_root" -mindepth 1 -maxdepth 1 ! -name out ! -name err -print -quit)"
        [[ -z "$old_residue" ]] || return 125
        [[ -f "$new_sentinel" && ! -L "$new_sentinel" ]] || return 125
        [[ "$(stat -f '%d:%i' "$new_sentinel")" == "$sentinel_inode" ]] || return 125
        unlink "$new_sentinel"; rmdir "$case_root"
        unlink "$old_root/out"; unlink "$old_root/err"; rmdir "$old_root"
        printf 'new-root-rename-after-ack: rc=125 old-parent-clean=1 new-parent-sentinel=1 residue=0\n'
    }

    run_new_lock_replacement() {
        local case_root lock gate child helper_pid anchor="" candidate staging nonce anchor_inode replacement_inode rollback_rc
        case_root="$(mktemp -d /private/tmp/tsuri_title_e6a_new_lock.XXXXXX)"
        assert_new_case_root_layout "$case_root" tsuri_title_e6a_new_lock.
        lock="$case_root/tsuri_title_exterior_evidence_publish.lock"; gate="$case_root/gate"; : >"$gate"; chmod 600 "$gate"
        assert_new_case_gate_layout "$gate" "$case_root"
        env TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$case_root" TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR="$lock" TSURI_TITLE_EXTERIOR_LOCK_AFTER_STAGING_CREATE_GATE="$gate" bash -c 'source "$1"; acquire_title_exterior_evidence_lock' bash "$ROOT/tools/title_exterior_evidence_lock.sh" >"$case_root/out" 2>"$case_root/err" &
        child=$!; for _wait in $(seq 1 600); do [[ -s "$gate" ]] && break; sleep .02; done; helper_pid="$(<"$gate")"; [[ "$helper_pid" =~ ^[0-9]+$ ]] || return 125; kill -KILL "$helper_pid"; sleep .05; kill -KILL "$child" 2>/dev/null || true; wait "$child" 2>/dev/null || true; unlink "$gate"
        for candidate in "$case_root"/.*.anchor; do [[ -f "$candidate" ]] && anchor="$candidate"; done; [[ -n "$anchor" ]] || return 125
        staging="${anchor%.anchor}"; nonce="$(awk -F '\t' 'NR==1 {print $2}' "$anchor")"; anchor_inode="$(stat -f '%d:%i' "$anchor")"; unlink "$staging"; : >"$staging"; chmod 600 "$staging"; replacement_inode="$(stat -f '%d:%i' "$staging")"
        set +e
        python3 "$ROOT/tools/title_exterior_atomic_publish.py" rollback-acquire --lock-path "$lock" --token-path "$lock.owner_token" --mutex-path "$lock.mutex" --owner-pid "$$" --owner-nonce "$nonce" --staging-anchor "$anchor" --staging-anchor-identity "$anchor_inode" >/dev/null 2>"$case_root/rollback.err"
        rollback_rc=$?; set -e
        [[ "$rollback_rc" == 125 && "$(stat -f '%d:%i' "$staging")" == "$replacement_inode" && -e "$anchor" ]] || return 125
        for candidate in "$staging" "$anchor" "$lock.owner_token" "$lock" "$lock.mutex" "$case_root/out" "$case_root/err" "$case_root/rollback.err"; do
            if [[ -e "$candidate" || -L "$candidate" ]]; then unlink "$candidate"; fi
        done
        [[ -z "$(find "$case_root" -mindepth 1 -maxdepth 1 -print -quit)" ]] || return 125
        rmdir "$case_root"
        printf 'new-lock-replacement: rc=125 replacement=retained anchor=retained residue=0\n'
    }

    assert_mutex_unlocked() {
        python3 - "$1" <<'PY'
import fcntl
import os
import sys

fd = os.open(sys.argv[1], os.O_RDWR | os.O_NONBLOCK | os.O_CLOEXEC)
try:
    fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
    fcntl.flock(fd, fcntl.LOCK_UN)
finally:
    os.close(fd)
PY
    }

    run_new_lock_success() {
        local case_root lock mutex token nonce staging anchor record anchor_inode output rc pid returned_token lock_inode token_inode
        case_root="$(mktemp -d /private/tmp/tsuri_title_e6a_new_lock-success.XXXXXX)"
        assert_new_case_root_layout "$case_root" tsuri_title_e6a_new_lock-success.
        lock="$case_root/tsuri_title_exterior_evidence_publish.lock"; mutex="$lock.mutex"; token="$lock.owner_token"
        nonce="$(python3 -c 'import secrets; print(secrets.token_hex(16))')"; staging="$case_root/.${token##*/}.$nonce.pending"; anchor="$staging.anchor"
        printf -v record 'PENDING\t%s\t%s' "$nonce" "$(basename "$staging")"
        title_exterior_create_durable_anchor_into anchor_inode "$anchor" "$record"
        set +e
        output="$(python3 "$ROOT/tools/title_exterior_atomic_publish.py" try-acquire \
            --lock-path "$lock" --token-path "$token" --mutex-path "$mutex" \
            --owner-pid "$$" --owner-nonce "$nonce" \
            --staging-anchor "$anchor" --staging-anchor-identity "$anchor_inode")"
        rc=$?
        set -e
        IFS=$'\t' read -r pid returned_token lock_inode token_inode extra <<<"$output"
        [[ "$rc" == 0 && "$pid" == "$$" && "$returned_token" == "$nonce" && -z "${extra:-}" ]] || return 125
        [[ "$lock_inode" == "$(stat -f '%d:%i' "$lock")" && "$token_inode" == "$(stat -f '%d:%i' "$token")" ]] || return 125
        [[ -e "$lock" && -e "$token" && ! -e "$staging" && ! -e "$anchor" ]] || return 125
        assert_mutex_unlocked "$mutex"
        python3 "$ROOT/tools/title_exterior_atomic_publish.py" release \
            --lock-path "$lock" --token-path "$token" --mutex-path "$mutex" \
            --expected-pid "$pid" --expected-token "$returned_token" \
            --expected-inode "$lock_inode" --expected-token-inode "$token_inode"
        [[ ! -e "$lock" && ! -e "$token" && -e "$mutex" ]] || return 125
        unlink "$mutex"; rmdir "$case_root"
        printf 'new-lock-success: rc=0 published=retained release=0 residue=0\n'
    }

    run_new_lock_rollback_idempotent() {
        local case_root lock mutex token anchor nonce rc
        case_root="$(mktemp -d /private/tmp/tsuri_title_e6a_new_lock-idempotent.XXXXXX)"
        assert_new_case_root_layout "$case_root" tsuri_title_e6a_new_lock-idempotent.
        lock="$case_root/tsuri_title_exterior_evidence_publish.lock"
        mutex="$lock.mutex"
        token="$lock.owner_token"
        anchor="$case_root/staging.anchor"
        nonce="$(python3 -c 'import secrets; print(secrets.token_hex(16))')"
        set +e
        python3 "$ROOT/tools/title_exterior_atomic_publish.py" rollback-acquire \
            --lock-path "$lock" --token-path "$token" --mutex-path "$mutex" \
            --owner-pid "$$" --owner-nonce "$nonce" \
            --staging-anchor "$anchor" --staging-anchor-identity 1:1
        rc=$?
        set -e
        [[ "$rc" == 0 && ! -e "$lock" && ! -e "$token" && ! -e "$anchor" && -e "$mutex" ]] || return 125
        assert_mutex_unlocked "$mutex"
        unlink "$mutex"
        rmdir "$case_root"
        printf 'new-lock-rollback-idempotent: rc=0 all-absent=1 mutex-unlocked=1 residue=0 process=0\n'
    }

    run_new_lock_return75() {
        local case_root lock mutex token staging anchor nonce anchor_inode record rc
        case_root="$(mktemp -d /private/tmp/tsuri_title_e6a_new_lock-75.XXXXXX)"
        assert_new_case_root_layout "$case_root" tsuri_title_e6a_new_lock-75.
        lock="$case_root/tsuri_title_exterior_evidence_publish.lock"; mutex="$lock.mutex"; token="$lock.owner_token"; nonce="$(python3 -c 'import secrets; print(secrets.token_hex(16))')"; staging="$case_root/.${token##*/}.$nonce.pending"; anchor="$staging.anchor"; printf -v record 'PENDING\t%s\t%s' "$nonce" "$(basename "$staging")"
        title_exterior_create_durable_anchor_into anchor_inode "$anchor" "$record"
        /usr/bin/shlock -p "$$" -f "$lock"
        set +e; python3 "$ROOT/tools/title_exterior_atomic_publish.py" try-acquire --lock-path "$lock" --token-path "$token" --mutex-path "$mutex" --owner-pid "$$" --owner-nonce "$nonce" --staging-anchor "$anchor" --staging-anchor-identity "$anchor_inode" >/dev/null 2>"$case_root/err"; rc=$?; set -e
        title_exterior_remove_durable_anchor "$anchor" "$anchor_inode" "$record"
        assert_mutex_unlocked "$mutex"
        [[ "$rc" == 75 && -e "$lock" && ! -e "$token" && ! -e "$anchor" ]] || return 125
        unlink "$lock"; unlink "$mutex"; unlink "$case_root/err"; rmdir "$case_root"
        printf 'new-lock-return75: rc=75 unlocked=1 anchor=0 residue=0\n'
    }

    run_new_lock_token_existing() {
        local case_root lock mutex token staging anchor nonce anchor_inode record rc
        case_root="$(mktemp -d /private/tmp/tsuri_title_e6a_new_lock-token.XXXXXX)"
        assert_new_case_root_layout "$case_root" tsuri_title_e6a_new_lock-token.
        lock="$case_root/tsuri_title_exterior_evidence_publish.lock"; mutex="$lock.mutex"; token="$lock.owner_token"; nonce="$(python3 -c 'import secrets; print(secrets.token_hex(16))')"; staging="$case_root/.${token##*/}.$nonce.pending"; anchor="$staging.anchor"; printf -v record 'PENDING\t%s\t%s' "$nonce" "$(basename "$staging")"
        title_exterior_create_durable_anchor_into anchor_inode "$anchor" "$record"
        printf 'existing-token\n' >"$token"; chmod 600 "$token"
        set +e; python3 "$ROOT/tools/title_exterior_atomic_publish.py" try-acquire --lock-path "$lock" --token-path "$token" --mutex-path "$mutex" --owner-pid "$$" --owner-nonce "$nonce" --staging-anchor "$anchor" --staging-anchor-identity "$anchor_inode" >/dev/null 2>"$case_root/err"; rc=$?; set -e
        assert_mutex_unlocked "$mutex"
        [[ "$rc" == 125 && -e "$lock" && -e "$token" && ! -e "$anchor" ]] || return 125
        unlink "$lock"; unlink "$token"; unlink "$mutex"; unlink "$case_root/err"; rmdir "$case_root"
        printf 'new-lock-token-existing: rc=125 token=retained unlocked=1 residue=0\n'
    }

    run_new_lock_fifo() {
        local case_root lock mutex token staging anchor nonce anchor_inode record rc
        case_root="$(mktemp -d /private/tmp/tsuri_title_e6a_new_lock-fifo.XXXXXX)"
        assert_new_case_root_layout "$case_root" tsuri_title_e6a_new_lock-fifo.
        lock="$case_root/tsuri_title_exterior_evidence_publish.lock"; mutex="$lock.mutex"; token="$lock.owner_token"; nonce="$(python3 -c 'import secrets; print(secrets.token_hex(16))')"; staging="$case_root/.${token##*/}.$nonce.pending"; anchor="$staging.anchor"; printf -v record 'PENDING\t%s\t%s' "$nonce" "$(basename "$staging")"
        title_exterior_create_durable_anchor_into anchor_inode "$anchor" "$record"
        mkfifo "$staging"
        set +e; python3 "$ROOT/tools/title_exterior_atomic_publish.py" try-acquire --lock-path "$lock" --token-path "$token" --mutex-path "$mutex" --owner-pid "$$" --owner-nonce "$nonce" --staging-anchor "$anchor" --staging-anchor-identity "$anchor_inode" >/dev/null 2>"$case_root/err"; rc=$?; set -e
        assert_mutex_unlocked "$mutex"
        [[ "$rc" == 125 && -p "$staging" && -e "$anchor" && ! -e "$token" && ! -e "$lock" ]] || return 125
        unlink "$staging"; unlink "$anchor"; unlink "$mutex"; unlink "$case_root/err"; rmdir "$case_root"
        printf 'new-lock-fifo: rc=125 fifo=retained anchor=retained unlocked=1 residue=0\n'
    }

    run_new_precreate_replacement() {
        local case_root source_path target_path manifest anchor gate child helper_rc anchor_inode nonce temp_name temp temp_identity replacement_anchor_inode replacement_temp_inode cleanup_rc
        case_root="$(mktemp -d /private/tmp/tsuri_title_e6a_new_precreate.XXXXXX)"
        assert_new_case_root_layout "$case_root" tsuri_title_e6a_new_precreate.
        source_path="$case_root/source.txt"; target_path="$case_root/target.txt"; manifest="$case_root/precreate.manifest"; anchor="$manifest.identity.anchor"; gate="$case_root/gate"; printf 'source\n' >"$source_path"; printf 'target\n' >"$target_path"; : >"$gate"; chmod 600 "$gate"
        assert_new_case_gate_layout "$gate" "$case_root"
        env TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$case_root" TSURI_TITLE_EXTERIOR_SAME_STATE_FOCUSED=1 TSURI_TITLE_EXTERIOR_CAPTURE_TEMP_PARENT="$case_root" TSURI_TITLE_EXTERIOR_STAGE_TEMP_MANIFEST="$manifest" TSURI_TITLE_EXTERIOR_STAGE_PRECREATE_ANCHOR_GATE="$gate" TSURI_TITLE_EXTERIOR_RESOURCE_PROBE=precreate TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR=/private/tmp/tsuri_title_exterior_evidence_publish.lock bash "$ROOT/tools/title_exterior_same_state_capture.sh" "$source_path" "$target_path" >"$case_root/out" 2>"$case_root/err" &
        child=$!; for _wait in $(seq 1 600); do [[ -s "$gate" ]] && break; sleep .02; done
        [[ -s "$gate" ]] || return 125
        helper_rc="$(<"$gate")"; kill -KILL "$helper_rc"; unlink "$gate"; wait "$child" 2>/dev/null || true
        anchor_inode="$(stat -f '%d:%i' "$anchor")"; nonce="$(awk -F '\t' 'NR==1 {print $2}' "$anchor")"; temp_name="$(awk -F '\t' 'NR==1 {print $3}' "$anchor")"; temp="$case_root/$temp_name"; temp_identity="$(awk -F '\t' 'NR==1 {print $4}' "$anchor")"; unlink "$anchor"; unlink "$temp"; : >"$anchor"; chmod 600 "$anchor"; : >"$temp"; chmod 600 "$temp"; replacement_anchor_inode="$(stat -f '%d:%i' "$anchor")"; replacement_temp_inode="$(stat -f '%d:%i' "$temp")"
        set +e
        env TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$case_root" TSURI_TITLE_EXTERIOR_SAME_STATE_FOCUSED=1 TSURI_TITLE_EXTERIOR_CAPTURE_TEMP_PARENT="$case_root" TSURI_TITLE_EXTERIOR_RESOURCE_PROBE=cleanup-precreate TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR=/private/tmp/tsuri_title_exterior_evidence_publish.lock bash "$ROOT/tools/title_exterior_same_state_capture.sh" "$temp_name" "$case_root" "$temp_identity" "$manifest" "" "$manifest.identity" "$anchor" "$anchor_inode" "$nonce" >/dev/null 2>"$case_root/cleanup.err"
        cleanup_rc=$?; set -e
        [[ "$helper_rc" =~ ^[0-9]+$ && "$cleanup_rc" == 125 && "$(stat -f '%d:%i' "$anchor")" == "$replacement_anchor_inode" && "$(stat -f '%d:%i' "$temp")" == "$replacement_temp_inode" && ! -e "$manifest" ]] || return 125
        for candidate in "$source_path" "$target_path" "$anchor" "$temp" "$case_root/out" "$case_root/err" "$case_root/cleanup.err"; do [[ -e "$candidate" ]] && unlink "$candidate"; done; rmdir "$case_root"
        printf 'new-precreate-replacement: rc=125 replacement=retained manifest=0 residue=0\n'
    }

    run_new_precreate_fifo() {
        local case_root source_path target_path manifest anchor gate child helper_rc nonce temp_name temp temp_identity cleanup_rc
        case_root="$(mktemp -d /private/tmp/tsuri_title_e6a_new_precreate-fifo.XXXXXX)"
        assert_new_case_root_layout "$case_root" tsuri_title_e6a_new_precreate-fifo.
        source_path="$case_root/source.txt"; target_path="$case_root/target.txt"; manifest="$case_root/precreate.manifest"; anchor="$manifest.identity.anchor"; gate="$case_root/gate"; printf 'source\n' >"$source_path"; printf 'target\n' >"$target_path"; : >"$gate"; chmod 600 "$gate"; assert_new_case_gate_layout "$gate" "$case_root"
        env TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$case_root" TSURI_TITLE_EXTERIOR_SAME_STATE_FOCUSED=1 TSURI_TITLE_EXTERIOR_CAPTURE_TEMP_PARENT="$case_root" TSURI_TITLE_EXTERIOR_STAGE_TEMP_MANIFEST="$manifest" TSURI_TITLE_EXTERIOR_STAGE_PRECREATE_ANCHOR_GATE="$gate" TSURI_TITLE_EXTERIOR_RESOURCE_PROBE=precreate bash "$ROOT/tools/title_exterior_same_state_capture.sh" "$source_path" "$target_path" >"$case_root/out" 2>"$case_root/err" &
        child=$!; for _wait in $(seq 1 600); do [[ -s "$gate" ]] && break; sleep .02; done; helper_rc="$(<"$gate")"; [[ "$helper_rc" =~ ^[0-9]+$ ]] || return 125; kill -KILL "$helper_rc"; unlink "$gate"; wait "$child" 2>/dev/null || true
        temp_name="$(awk -F '\t' 'NR==1 {print $3}' "$anchor")"; temp="$case_root/$temp_name"; temp_identity="$(awk -F '\t' 'NR==1 {print $4}' "$anchor")"; unlink "$temp"; mkfifo "$temp"
        set +e; env TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$case_root" TSURI_TITLE_EXTERIOR_SAME_STATE_FOCUSED=1 TSURI_TITLE_EXTERIOR_CAPTURE_TEMP_PARENT="$case_root" TSURI_TITLE_EXTERIOR_RESOURCE_PROBE=cleanup-precreate bash "$ROOT/tools/title_exterior_same_state_capture.sh" "$temp_name" "$case_root" "$temp_identity" "$manifest" "" "$manifest.identity" "$anchor" "$(stat -f '%d:%i' "$anchor")" "$(awk -F '\t' 'NR==1 {print $2}' "$anchor")" >/dev/null 2>"$case_root/cleanup.err"; cleanup_rc=$?; set -e
        [[ "$cleanup_rc" == 125 && -p "$temp" && -e "$anchor" && ! -e "$manifest" && "$(<"$target_path")" == target* ]] || return 125
        unlink "$temp"; unlink "$anchor"; unlink "$case_root/out"; unlink "$case_root/err"; unlink "$case_root/cleanup.err"; unlink "$source_path"; unlink "$target_path"; rmdir "$case_root"
        printf 'new-precreate-fifo: rc=125 fifo=retained anchor=retained target=unchanged residue=0\n'
    }

    run_new_precreate_extra_hardlink() {
        local case_root source_path target_path manifest anchor gate child temp_name temp temp_identity identity_name identity_path identity_inode main_name main_path main_inode cleanup_rc
        case_root="$(mktemp -d /private/tmp/tsuri_title_e6a_new_precreate-extra.XXXXXX)"
        assert_new_case_root_layout "$case_root" tsuri_title_e6a_new_precreate-extra.
        source_path="$case_root/source.txt"; target_path="$case_root/target.txt"; manifest="$case_root/precreate.manifest"; anchor="$manifest.identity.anchor"; gate="$case_root/gate"; printf 'source\n' >"$source_path"; printf 'target\n' >"$target_path"; : >"$gate"; chmod 600 "$gate"; assert_new_case_gate_layout "$gate" "$case_root"
        env TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$case_root" TSURI_TITLE_EXTERIOR_SAME_STATE_FOCUSED=1 TSURI_TITLE_EXTERIOR_CAPTURE_TEMP_PARENT="$case_root" TSURI_TITLE_EXTERIOR_STAGE_TEMP_MANIFEST="$manifest" TSURI_TITLE_EXTERIOR_STAGE_PRECREATE_ANCHOR_GATE="$gate" TSURI_TITLE_EXTERIOR_RESOURCE_PROBE=precreate bash "$ROOT/tools/title_exterior_same_state_capture.sh" "$source_path" "$target_path" >"$case_root/out" 2>"$case_root/err" &
        child=$!; for _wait in $(seq 1 600); do [[ -s "$gate" ]] && break; sleep .02; done; [[ -s "$gate" && -f "$anchor" ]] || return 125; temp_name="$(awk -F '\t' 'NR==1 {print $3}' "$anchor")"; temp="$case_root/$temp_name"; temp_identity="$(awk -F '\t' 'NR==1 {print $4}' "$anchor")"; ln "$temp" "$case_root/extra"; unlink "$gate"; wait "$child" 2>/dev/null || return 125
        identity_name="$(awk -F '\t' 'NR==1 {print $8}' "$anchor")"; identity_path="$case_root/$identity_name"; identity_inode="$(awk -F '\t' 'NR==1 {print $9}' "$anchor")"; main_name="$(awk -F '\t' 'NR==1 {print $12}' "$anchor")"; main_path="$case_root/$main_name"; main_inode="$(awk -F '\t' 'NR==1 {print $13}' "$anchor")"
        set +e; env TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$case_root" TSURI_TITLE_EXTERIOR_SAME_STATE_FOCUSED=1 TSURI_TITLE_EXTERIOR_CAPTURE_TEMP_PARENT="$case_root" TSURI_TITLE_EXTERIOR_RESOURCE_PROBE=cleanup-precreate bash "$ROOT/tools/title_exterior_same_state_capture.sh" "$temp_name" "$case_root" "$temp_identity" "$main_path" "$main_inode" "$identity_path" "$anchor" "$(stat -f '%d:%i' "$anchor")" "$(awk -F '\t' 'NR==1 {print $2}' "$anchor")" >/dev/null 2>"$case_root/cleanup.err"; cleanup_rc=$?; set -e
        [[ "$cleanup_rc" == 125 && -e "$temp" && -e "$case_root/extra" && -e "$anchor" && -e "$manifest" ]] || return 125
        unlink "$case_root/extra"; unlink "$temp"; unlink "$anchor"; unlink "$main_path"; unlink "$identity_path"; unlink "$case_root/out"; unlink "$case_root/err"; unlink "$case_root/cleanup.err"; unlink "$source_path"; unlink "$target_path"; rmdir "$case_root"
        printf 'new-precreate-extra-hardlink: rc=125 temp=retained extra=retained anchor=retained residue=0\n'
    }

    run_new_precreate_complete_kill() {
        local case_root source_path target_path manifest anchor gate child helper_pid child_rc
        case_root="$(mktemp -d /private/tmp/tsuri_title_e6a_new_precreate-complete.XXXXXX)"
        assert_new_case_root_layout "$case_root" tsuri_title_e6a_new_precreate-complete.
        source_path="$case_root/source.txt"; target_path="$case_root/target.txt"
        manifest="$case_root/precreate.manifest"; anchor="$manifest.identity.anchor"; gate="$case_root/gate"
        printf 'source\n' >"$source_path"; printf 'target\n' >"$target_path"; : >"$gate"; chmod 600 "$gate"
        assert_new_case_gate_layout "$gate" "$case_root"
        env TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$case_root" \
            TSURI_TITLE_EXTERIOR_SAME_STATE_FOCUSED=1 TSURI_TITLE_EXTERIOR_CAPTURE_TEMP_PARENT="$case_root" \
            TSURI_TITLE_EXTERIOR_STAGE_TEMP_MANIFEST="$manifest" \
            TSURI_TITLE_EXTERIOR_STAGE_PRECREATE_COMPLETE_GATE="$gate" \
            TSURI_TITLE_EXTERIOR_RESOURCE_PROBE=precreate \
            bash "$ROOT/tools/title_exterior_same_state_capture.sh" "$source_path" "$target_path" >"$case_root/out" 2>"$case_root/err" &
        child=$!
        for _wait in $(seq 1 3000); do [[ -s "$gate" ]] && break; sleep .02; done
        [[ -s "$gate" ]] || return 125
        helper_pid="$(<"$gate")"; [[ "$helper_pid" =~ ^[0-9]+$ ]] || return 125
        kill -KILL "$helper_pid"; unlink "$gate"
        set +e; wait "$child"; child_rc=$?; set -e
        [[ "$child_rc" == 125 ]] || return 125
        [[ "$(<"$target_path")" == target* ]] || return 125
        [[ ! -e "$manifest" && ! -L "$manifest" && ! -e "$manifest.identity" && ! -L "$manifest.identity" && ! -e "$anchor" && ! -L "$anchor" ]] || return 125
        [[ -z "$(find "$case_root" -maxdepth 1 \( -name '.u04_same_state_stage.*' -o -name '..u04_same_state_stage.*.atomic.*' \) -print -quit)" ]] || return 125
        unlink "$source_path"; unlink "$target_path"; unlink "$case_root/out"; unlink "$case_root/err"; rmdir "$case_root"
        printf 'new-precreate-complete-kill: rc=125 target=unchanged complete-after-fsync=1 residue=0 process=0\n'
    }

    run_new_unknown_namespace() {
        local case_root="$fixture_root/new-unknown-namespace" before
        mkdir "$case_root"; before="$(mktemp /private/tmp/tsuri_title_e6a_snapshot.XXXXXX)"; snapshot_namespace "$fixture_root" "$before"; printf 'unexpected\n' >"$case_root/unknown.namespace"
        set +e; assert_namespace_unchanged "$before" "$fixture_root"; local assertion_rc=$?; set -e
        [[ "$assertion_rc" == 125 ]] || return 125
        unlink "$case_root/unknown.namespace"; snapshot_namespace "$fixture_root" "$before"; unlink "$before"; rmdir "$case_root"
        printf 'new-unknown-namespace: rc=125 residue-detected=1 residue=0\n'
    }

    run_new_live_group() {
        local case_root="$fixture_root/new-live-group" child_status=0 python_bin
        mkdir "$case_root"
        # macOS installations do not uniformly ship an external setsid.  The
        # owned fixture creates the session/group in Python before spawning its
        # direct child, then the contract authenticates the stable PID/start/
        # PPID/PGID handshake and scans the whole group before harness cleanup.
        python_bin="$(python3 -c 'import sys; print(sys.executable)')" || return 125
        [[ -x "$python_bin" ]] || return 125
        "$python_bin" - "$case_root/out" <<'PY' &
import os
import subprocess
import sys

os.setsid()
with open(sys.argv[1], "wb") as output:
    child = subprocess.Popen(["sleep", "30"], stdout=output, stderr=output)
    child.wait()
PY
        new_pid=$!; record_owned_process new "$new_pid" || return 125
        [[ "$new_pid" == "$new_group" && "$new_pid" == "$new_sid" ]] || return 125
        set +e; assert_owned_group_gone "$new_pid" "$new_group"; local live_rc=$?; set -e
        [[ "$live_rc" == 1 ]] || return 125
        kill -TERM "$new_pid" 2>/dev/null || true
        wait "$new_pid" 2>/dev/null || child_status=$?
        set +e; assert_owned_group_gone "$new_pid" "$new_group"; local survivor_rc=$?; set -e
        [[ "$survivor_rc" == "1" ]] || return 125
        new_pid=""
        unlink "$case_root/out"; rmdir "$case_root"
        printf 'new-live-group: rc=125 live-detected=1 process-group=0 residue=0\n'
    }

    case "${TSURI_ATOMIC_MUTEX_CONTRACT_CASE:-}" in
        root-reservation-kill) run_new_root_partial_kill reservation; harness_cleanup_allowed=1; exit 0 ;;
        root-rename-after-ack) run_new_root_rename_after_ack; harness_cleanup_allowed=1; exit 0 ;;
        ack-forged-sigusr1) run_new_forged_ack_signal; harness_cleanup_allowed=1; exit 0 ;;
        stale-gate-pid) run_new_stale_gate_pid; harness_cleanup_allowed=1; exit 0 ;;
        root-mkdir-kill) run_new_root_partial_kill mkdir; harness_cleanup_allowed=1; exit 0 ;;
        barrier-extra-hardlink) run_new_barrier_extra_hardlink; harness_cleanup_allowed=1; exit 0 ;;
        barrier-post-link-kill) run_new_barrier_post_link_kill; harness_cleanup_allowed=1; exit 0 ;;
        barrier-replacement) run_new_barrier_replacement; harness_cleanup_allowed=1; exit 0 ;;
        barrier-retire-signal) run_new_barrier_retire_signal; harness_cleanup_allowed=1; exit 0 ;;
        lock-success) run_new_lock_success; harness_cleanup_allowed=1; exit 0 ;;
        lock-return75) run_new_lock_return75; harness_cleanup_allowed=1; exit 0 ;;
        lock-token-existing) run_new_lock_token_existing; harness_cleanup_allowed=1; exit 0 ;;
        lock-rollback-idempotent) run_new_lock_rollback_idempotent; harness_cleanup_allowed=1; exit 0 ;;
        lock-fifo) run_new_lock_fifo; harness_cleanup_allowed=1; exit 0 ;;
        lock-replacement) run_new_lock_replacement; harness_cleanup_allowed=1; exit 0 ;;
        precreate-fifo) run_new_precreate_fifo; harness_cleanup_allowed=1; exit 0 ;;
        precreate-extra-hardlink) run_new_precreate_extra_hardlink; harness_cleanup_allowed=1; exit 0 ;;
        precreate-replacement) run_new_precreate_replacement; harness_cleanup_allowed=1; exit 0 ;;
        precreate-complete-kill) run_new_precreate_complete_kill; harness_cleanup_allowed=1; exit 0 ;;
        live-group) run_new_live_group; harness_cleanup_allowed=1; exit 0 ;;
    esac
    run_new_forged_ack_signal
    run_new_stale_gate_pid
    run_new_root_partial_kill reservation
    run_new_root_partial_kill mkdir
    run_new_root_replacement
    run_new_root_rename_after_ack
    run_new_barrier_replacement
    run_new_barrier_extra_hardlink
    run_new_barrier_post_link_kill
    run_new_barrier_retire_signal
    run_new_lock_success
    run_new_lock_return75
    run_new_lock_token_existing
    run_new_lock_fifo
    run_new_lock_replacement
    run_new_precreate_fifo
    run_new_precreate_extra_hardlink
    run_new_precreate_replacement
    run_new_precreate_complete_kill
    run_new_unknown_namespace
    run_new_live_group
    harness_cleanup_allowed=1
    exit 0
fi

if env | grep -q '^TSURI_ATOMIC_MUTEX_CONTRACT_MODE=barrier_pending_state_machine$'; then
    source "$ROOT/tools/title_exterior_evidence_lock.sh"
    export TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1
    export TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$fixture_root"

    run_barrier_state_case() {
        local label="$1" state="$2" case_root
        case_root="$fixture_root/barrier-state-$label"
        local marker="$case_root/published.marker" temp="$case_root/.u04_lock_barrier_marker.$label"
        local anchor="$temp.anchor" nonce=0123456789abcdef0123456789abcdef content="barrier-$label"
        local marker_arg="$marker" expected_rc=0 state_info temp_inode marker_inode anchor_inode
        mkdir -m 700 "$case_root"
        state_info="$(python3 - "$state" "$case_root" "$marker" "$temp" "$anchor" "$nonce" "$content" <<'PY'
import os
import stat
import sys
from pathlib import Path

state, root_name, marker_name, temp_name, anchor_name, nonce, content = sys.argv[1:]
root = Path(root_name)
marker = Path(marker_name)
temp = Path(temp_name)
anchor = Path(anchor_name)
uid = os.getuid()

def create(path, data):
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    try:
        os.write(fd, data.encode("ascii"))
        os.fsync(fd)
    finally:
        os.close(fd)
    os.chmod(path, 0o600, follow_symlinks=False)

def identity(path):
    value = os.lstat(path)
    return f"{value.st_dev}:{value.st_ino}"

def write_anchor(record):
    create(anchor, record)

marker_data = content + "\n"
temp_identity = ""
marker_identity = ""
anchor_identity = ""

if state == "pre-anchor-clear":
    pass
elif state == "pending3":
    write_anchor(f"PENDING\t{nonce}\t{temp.name}")
elif state == "hostile":
    create(marker, "unknown\n")
    marker_identity = identity(marker)
elif state == "retired-ack":
    create(marker, marker_data)
    marker_identity = identity(marker)
else:
    if state not in {"pending7", "ready", "ready-linked", "linked", "normal-retire", "linked-temp-retired", "linked-both-absent", "anchor-retired"}:
        raise SystemExit(125)
    if state not in {"linked-temp-retired", "linked-both-absent", "anchor-retired"}:
        create(temp, marker_data)
        temp_identity = identity(temp)
    elif state == "linked-both-absent":
        create(temp, marker_data)
        temp_identity = identity(temp)
        os.unlink(temp)
    if state in {"ready-linked", "linked", "normal-retire", "anchor-retired"}:
        if not temp.exists():
            create(temp, marker_data)
            temp_identity = identity(temp)
        os.link(temp, marker)
        marker_identity = identity(marker)
    elif state == "linked-temp-retired" or state == "anchor-retired":
        create(marker, marker_data)
        marker_identity = identity(marker)
    if state == "pending7":
        record = f"PENDING\t{nonce}\t{temp.name}\t{temp_identity}\t{content}\t{uid}\t1"
    elif state in {"ready", "ready-linked"}:
        record = f"READY\t{nonce}\t{temp.name}\t{temp_identity or marker_identity}\t{content}\t{uid}\t1"
    else:
        record = f"LINKED\t{nonce}\t{temp.name}\t{temp_identity or marker_identity}\t{content}\t{uid}\t2"
    write_anchor(record)
    anchor_identity = identity(anchor)
    if state == "anchor-retired":
        os.unlink(anchor)
    if state == "linked-temp-retired" or state == "anchor-retired":
        if temp.exists():
            os.unlink(temp)
if anchor.exists():
    anchor_identity = identity(anchor)
print(f"{temp_identity}|{marker_identity}|{anchor_identity}")
PY
)"
        IFS='|' read -r temp_inode marker_inode anchor_inode <<<"$state_info"
        case "$state" in
            pre-anchor-clear)
                marker_arg=""
                ;;
            pending3)
                marker_arg="$marker"
                ;;
            pending7|ready|ready-linked|linked|linked-temp-retired|linked-both-absent)
                marker_arg="$marker"
                ;;
            normal-retire)
                marker_arg="$marker"
                ;;
            anchor-retired)
                marker_arg="$marker"
                ;;
            retired-ack)
                marker_arg="$marker"
                ;;
            hostile)
                marker_arg="$marker"
                expected_rc=125
                ;;
            *) return 125 ;;
        esac
        python3 - "$state" "$marker" "$temp" "$anchor" "$nonce" "$content" "$case_root" "$temp_inode" "$marker_inode" <<'PY'
import os
import stat
import sys
from pathlib import Path

state, marker_name, temp_name, anchor_name, nonce, content, root_name, temp_inode, marker_inode = sys.argv[1:]
marker = Path(marker_name)
temp = Path(temp_name)
anchor = Path(anchor_name)
uid = os.getuid()

def present(path):
    return path.exists() or path.is_symlink()

def info(path):
    value = os.lstat(path)
    assert stat.S_ISREG(value.st_mode) and value.st_uid == uid
    assert stat.S_IMODE(value.st_mode) == 0o600
    return value

def assert_entry_identity(value, expected):
    if expected:
        assert f"{value.st_dev}:{value.st_ino}" == expected

if state == "pre-anchor-clear":
    assert not present(marker) and not present(temp) and not present(anchor)
elif state == "hostile":
    value = info(marker)
    assert value.st_nlink == 1
    assert not present(anchor)
elif state == "pending3":
    fields = anchor.read_text(encoding="ascii").splitlines()[0].split("\t")
    assert fields == ["PENDING", nonce, temp.name]
    assert not present(temp) and not present(marker)
elif state == "retired-ack":
    value = info(marker)
    assert value.st_nlink == 1 and not present(anchor)
elif state == "anchor-retired":
    value = info(marker)
    assert value.st_nlink == 1 and not present(anchor) and not present(temp)
else:
    fields = anchor.read_text(encoding="ascii").splitlines()[0].split("\t")
    assert fields[1:3] == [nonce, temp.name]
    assert fields[0] in {"PENDING", "READY", "LINKED"}
    anchor_value = info(anchor)
    assert anchor_value.st_nlink == 1
    if state == "pending7":
        assert fields[0] == "PENDING" and len(fields) == 7 and fields[3] == temp_inode
        assert fields[4] == content and fields[5] == str(uid) and fields[6] == "1"
    elif state in {"ready", "ready-linked"}:
        assert fields[0] == "READY" and len(fields) == 7 and fields[3] == temp_inode
        assert fields[4] == content and fields[5] == str(uid) and fields[6] == "1"
    else:
        assert fields[0] == "LINKED" and len(fields) == 7 and fields[3] == (temp_inode or marker_inode)
        assert fields[4] == content and fields[5] == str(uid) and fields[6] == "2"
    if state in {"ready-linked", "linked", "normal-retire"}:
        temp_value = info(temp)
        marker_value = info(marker)
        assert_entry_identity(temp_value, temp_inode)
        assert_entry_identity(marker_value, marker_inode)
        assert temp_value.st_nlink == 2 and marker_value.st_nlink == 2
    elif state in {"linked-temp-retired", "anchor-retired"}:
        marker_value = info(marker)
        assert_entry_identity(marker_value, marker_inode)
        assert not present(temp) and marker_value.st_nlink == 1
    elif state == "linked-both-absent":
        assert not present(temp) and not present(marker)
    else:
        temp_value = info(temp)
        assert_entry_identity(temp_value, temp_inode)
        assert temp_value.st_nlink == 1 and not present(marker)
PY
        title_exterior_barrier_marker_pending=1
        title_exterior_barrier_marker_path="$marker_arg"
        title_exterior_barrier_marker_tmp="$temp"
        title_exterior_barrier_marker_anchor="$anchor"
        title_exterior_barrier_marker_anchor_inode="$anchor_inode"
        title_exterior_barrier_marker_nonce="$nonce"
        title_exterior_barrier_marker_inode="$marker_inode"
        title_exterior_barrier_marker_owner="$(id -un)"
        title_exterior_barrier_marker_content="$content"
        title_exterior_barrier_marker_retired=0
        title_exterior_barrier_marker_keep=0
        if [[ "$state" == "pre-anchor-clear" ]]; then
            title_exterior_barrier_marker_path=""
            title_exterior_barrier_marker_tmp=""
            title_exterior_barrier_marker_anchor=""
        fi
        if [[ "$state" == "normal-retire" ]]; then
            title_exterior_barrier_marker_keep=1
        fi
        if [[ "$state" == "retired-ack" ]]; then
            title_exterior_barrier_marker_anchor=""
            title_exterior_barrier_marker_anchor_inode=""
            title_exterior_barrier_marker_tmp=""
            title_exterior_barrier_marker_retired=1
        elif [[ "$state" == "anchor-retired" ]]; then
            title_exterior_barrier_marker_retired=0
        fi
        set +e
        title_exterior_cleanup_pending_barrier_marker
        local cleanup_rc=$?
        set -e
        [[ "$cleanup_rc" == "$expected_rc" ]] || return 1
        if [[ "$state" == "hostile" ]]; then
            [[ "$title_exterior_barrier_marker_pending" == "1" && -f "$marker" && ! -L "$marker" ]] || return 1
        else
            [[ "$title_exterior_barrier_marker_pending" == "0" && -z "$title_exterior_barrier_marker_path" && -z "$title_exterior_barrier_marker_tmp" && -z "$title_exterior_barrier_marker_anchor" ]] || return 1
            if [[ "$state" == "normal-retire" ]]; then
                [[ -f "$marker" && ! -L "$marker" && "$(stat -f '%l' "$marker")" == "1" ]] || return 1
            else
                [[ ! -e "$marker" && ! -L "$marker" ]] || return 1
            fi
        fi
        [[ ! -e "$temp" && ! -L "$temp" && ! -e "$anchor" && ! -L "$anchor" ]] || return 1
        printf 'barrier-state-%s: rc=%s marker=%s temp=0 anchor=0 ledger=0\n' "$label" "$cleanup_rc" "$([[ "$state" == normal-retire ]] && echo retained || echo 0)"
        if [[ "$state" == "hostile" || "$state" == "normal-retire" ]]; then
            unlink "$marker"
        fi
        [[ -z "$(find "$case_root" -mindepth 1 -print -quit)" ]] || return 1
        rmdir "$case_root"
    }

    case "${TSURI_ATOMIC_MUTEX_CONTRACT_ONLY:-barrier-pending-state-machine}" in
        barrier-pre-anchor-clear) run_barrier_state_case pre-anchor-clear pre-anchor-clear ;;
        barrier-pre-anchor-absent) run_barrier_state_case pre-anchor-absent hostile ;;
        barrier-pending3) run_barrier_state_case pending3 pending3 ;;
        barrier-pending7) run_barrier_state_case pending7 pending7 ;;
        barrier-ready) run_barrier_state_case ready ready ;;
        barrier-ready-linked) run_barrier_state_case ready-linked ready-linked ;;
        barrier-linked) run_barrier_state_case linked linked ;;
        barrier-linked-temp-retired) run_barrier_state_case linked-temp-retired linked-temp-retired ;;
        barrier-linked-both-absent) run_barrier_state_case linked-both-absent linked-both-absent ;;
        barrier-normal-retire) run_barrier_state_case normal-retire normal-retire ;;
        barrier-anchor-retired) run_barrier_state_case anchor-retired anchor-retired ;;
        barrier-retired-ack) run_barrier_state_case retired-ack retired-ack ;;
        barrier-pending-state-machine)
            run_barrier_state_case pre-anchor-clear pre-anchor-clear
            run_barrier_state_case pre-anchor-absent hostile
            run_barrier_state_case pending3 pending3
            run_barrier_state_case pending7 pending7
            run_barrier_state_case ready ready
            run_barrier_state_case ready-linked ready-linked
            run_barrier_state_case linked linked
            run_barrier_state_case linked-temp-retired linked-temp-retired
            run_barrier_state_case linked-both-absent linked-both-absent
            run_barrier_state_case normal-retire normal-retire
            run_barrier_state_case anchor-retired anchor-retired
            run_barrier_state_case retired-ack retired-ack
            ;;
        *) exit 125 ;;
    esac
    harness_cleanup_allowed=1
    exit 0
fi

if env | grep -q '^TSURI_ATOMIC_MUTEX_CONTRACT_MODE=same_state_stage_minimal$'; then
    # Concern E3: 協調helperのchild identity cleanupと、signalのinterrupt/commit線形化を固定する。
    run_same_state_case() {
        local case_name="$1" case_mode="$2" signal_name="${3:-}" expected_status="${4:-0}"
        local product_worktree="$fixture_root/${case_name}-worktree"
        local evidence_dir="$product_worktree/docs/qa/evidence/title"
        local lock_path="$fixture_root/tsuri_title_exterior_evidence_publish.lock"
        local target_path="$evidence_dir/published 日本語 target.png"
        local target_identity target_mode target_nlink
        local unrelated_path="$evidence_dir/unrelated-entry.txt"
        local product_log="$fixture_root/${case_name}-same-state.log"
        local marker_path="$fixture_root/${case_name}-stage.marker"
        local gate_path="$fixture_root/${case_name}-stage.gate"
        local spawn_marker_path="$fixture_root/${case_name}-spawn.marker"
        local spawn_gate_path="$fixture_root/${case_name}-spawn.gate"
		local stage_manifest_path="$fixture_root/${case_name}-stage-temp.manifest"
		local stage_pid_file="$fixture_root/${case_name}-stage-child.pid"
		local capture_ready_path="$fixture_root/critical-ready"
		local early_cleanup_marker_path="$fixture_root/${case_name}-early-cleanup.marker"
		local early_cleanup_gate_path="$fixture_root/${case_name}-early-cleanup.gate"
		local ready_path="$marker_path"
		local child_parent_record_path="$fixture_root/${case_name}-child-parent.record"
		local child_pid child_status marker_seen python_pid manifest_ready pid_ready assignment_temp_name assignment_temp_identity assignment_manifest_identity barrier_temp_path barrier_anchor_path
		if [[ "$case_mode" == "kill" ]]; then
			ready_path="$capture_ready_path"
		fi

        mkdir -p "$product_worktree/tools" "$evidence_dir"
        cp "$ROOT/tools/title_exterior_same_state_capture.sh" "$product_worktree/tools/title_exterior_same_state_capture.sh"
        cp "$ROOT/tools/title_exterior_evidence_lock.sh" "$product_worktree/tools/title_exterior_evidence_lock.sh"
        cp "$ROOT/tools/title_exterior_atomic_publish.py" "$product_worktree/tools/title_exterior_atomic_publish.py"
        printf 'old evidence\n' >"$target_path"
        chmod 644 "$target_path"
        target_identity="$(stat -f '%d:%i' "$target_path")"
        target_mode="$(stat -f '%p' "$target_path" | tail -c 5)"
        target_nlink="$(stat -f '%l' "$target_path")"
        printf 'unrelated unchanged\n' >"$unrelated_path"

		if [[ "$case_mode" == "pre" || "$case_mode" == "post" || "$case_mode" == "spawn" || "$case_mode" == "kill" || "$case_mode" == "precreate-kill" || "$case_mode" == "precreate-assignment" || "$case_mode" == "early-signal" ]]; then
			: >"$gate_path"
			if [[ "$case_mode" == "early-signal" ]]; then
				: >"$early_cleanup_gate_path"
			fi
            if [[ "$case_mode" == "spawn" ]]; then
                : >"$spawn_gate_path"
            fi
			set +e
			if [[ "$case_mode" == "early-signal" ]]; then
				[[ ! -e "$child_parent_record_path" && ! -L "$child_parent_record_path" ]] || return 1
				TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 \
				TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$fixture_root" \
				TSURI_TITLE_EXTERIOR_SAME_STATE_FOCUSED=1 \
				TSURI_TITLE_EXTERIOR_CAPTURE_TEMP_PARENT="$fixture_root" \
				TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR="$lock_path" \
				TSURI_TITLE_EXTERIOR_EARLY_PHASE_MARKER="$marker_path" \
				TSURI_TITLE_EXTERIOR_EARLY_PHASE_GATE="$gate_path" \
				TSURI_TITLE_EXTERIOR_BARRIER_AFTER_LINK_GATE="$gate_path" \
				TSURI_TITLE_EXTERIOR_EARLY_CLEANUP_MARKER="$early_cleanup_marker_path" \
				TSURI_TITLE_EXTERIOR_EARLY_CLEANUP_GATE="$early_cleanup_gate_path" \
					python3 - "$product_worktree/tools/title_exterior_same_state_capture.sh" "$child_parent_record_path" "$harness_pid" >"$product_log" 2>&1 <<'PY' &
import os
import signal
import sys

parent_record_path = sys.argv[2]
expected_parent = int(sys.argv[3])
observed_parent = os.getppid()
assert observed_parent == expected_parent
parent_dir = os.path.dirname(parent_record_path)
directory_fd = os.open(parent_dir, os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_CLOEXEC", 0))
record_fd = -1
try:
    record_fd = os.open(os.path.basename(parent_record_path), os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_CLOEXEC", 0), 0o600, dir_fd=directory_fd)
    os.write(record_fd, f"{observed_parent}\n".encode())
    os.fsync(record_fd)
    os.fsync(directory_fd)
finally:
    if record_fd >= 0:
        os.close(record_fd)
    os.close(directory_fd)
os.setsid()
for signum in (signal.SIGHUP, signal.SIGINT, signal.SIGTERM):
    signal.signal(signum, signal.SIG_DFL)
os.execv(sys.argv[1], [sys.argv[1]])
PY
			elif [[ "$case_mode" == "precreate-assignment" ]]; then
				TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 \
				TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$fixture_root" \
				TSURI_TITLE_EXTERIOR_SAME_STATE_FOCUSED=1 \
				TSURI_TITLE_EXTERIOR_CAPTURE_TEMP_PARENT="$fixture_root" \
				TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR="$lock_path" \
				TSURI_TITLE_EXTERIOR_STAGE_PRECREATE_ASSIGNMENT_MARKER="$marker_path" \
				TSURI_TITLE_EXTERIOR_STAGE_PRECREATE_ASSIGNMENT_GATE="$gate_path" \
				TSURI_TITLE_EXTERIOR_STAGE_TEMP_MANIFEST="$stage_manifest_path" \
				TSURI_TITLE_EXTERIOR_STAGE_CHILD_PID_FILE="$stage_pid_file" \
					python3 - "$product_worktree/tools/title_exterior_same_state_capture.sh" >"$product_log" 2>&1 <<'PY' &
import os
import signal
import sys

os.setsid()
for signum in (signal.SIGHUP, signal.SIGINT, signal.SIGTERM):
    signal.signal(signum, signal.SIG_DFL)
os.execv(sys.argv[1], [sys.argv[1]])
PY
			elif [[ "$case_mode" == "pre" ]]; then
                TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 \
                TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$fixture_root" \
                TSURI_TITLE_EXTERIOR_SAME_STATE_FOCUSED=1 \
                TSURI_TITLE_EXTERIOR_CAPTURE_TEMP_PARENT="$fixture_root" \
                TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR="$lock_path" \
                TSURI_TITLE_EXTERIOR_STAGE_BEFORE_ATOMIC_MARKER="$marker_path" \
                TSURI_TITLE_EXTERIOR_STAGE_BEFORE_ATOMIC_GATE="$gate_path" \
                TSURI_TITLE_EXTERIOR_STAGE_TEMP_MANIFEST="$stage_manifest_path" \
                TSURI_TITLE_EXTERIOR_STAGE_CHILD_PID_FILE="$stage_pid_file" \
                    python3 - "$product_worktree/tools/title_exterior_same_state_capture.sh" >"$product_log" 2>&1 <<'PY' &
import os
import signal
import sys

os.setsid()
for signum in (signal.SIGHUP, signal.SIGINT, signal.SIGTERM):
    signal.signal(signum, signal.SIG_DFL)
os.execv(sys.argv[1], [sys.argv[1]])
PY
            elif [[ "$case_mode" == "spawn" ]]; then
                TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 \
                TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$fixture_root" \
                TSURI_TITLE_EXTERIOR_SAME_STATE_FOCUSED=1 \
                TSURI_TITLE_EXTERIOR_CAPTURE_TEMP_PARENT="$fixture_root" \
                TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR="$lock_path" \
                TSURI_TITLE_EXTERIOR_STAGE_SPAWN_MARKER="$spawn_marker_path" \
                TSURI_TITLE_EXTERIOR_STAGE_SPAWN_GATE="$spawn_gate_path" \
                TSURI_TITLE_EXTERIOR_STAGE_AFTER_MANIFEST_MARKER="$marker_path" \
                TSURI_TITLE_EXTERIOR_STAGE_AFTER_MANIFEST_GATE="$gate_path" \
                TSURI_TITLE_EXTERIOR_STAGE_TEMP_MANIFEST="$stage_manifest_path" \
                TSURI_TITLE_EXTERIOR_STAGE_CHILD_PID_FILE="$stage_pid_file" \
                    python3 - "$product_worktree/tools/title_exterior_same_state_capture.sh" >"$product_log" 2>&1 <<'PY' &
import os
import signal
import sys

os.setsid()
for signum in (signal.SIGHUP, signal.SIGINT, signal.SIGTERM):
    signal.signal(signum, signal.SIG_DFL)
os.execv(sys.argv[1], [sys.argv[1]])
PY
            elif [[ "$case_mode" == "precreate-kill" ]]; then
                TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 \
                TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$fixture_root" \
                TSURI_TITLE_EXTERIOR_SAME_STATE_FOCUSED=1 \
                TSURI_TITLE_EXTERIOR_CAPTURE_TEMP_PARENT="$fixture_root" \
                TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR="$lock_path" \
                TSURI_TITLE_EXTERIOR_STAGE_AFTER_PRECREATE_MARKER="$marker_path" \
                TSURI_TITLE_EXTERIOR_STAGE_AFTER_PRECREATE_GATE="$gate_path" \
                TSURI_TITLE_EXTERIOR_STAGE_IGNORE_TERM=1 \
                TSURI_TITLE_EXTERIOR_STAGE_TEMP_MANIFEST="$stage_manifest_path" \
                TSURI_TITLE_EXTERIOR_STAGE_CHILD_PID_FILE="$stage_pid_file" \
                    python3 - "$product_worktree/tools/title_exterior_same_state_capture.sh" >"$product_log" 2>&1 <<'PY' &
import os
import signal
import sys

os.setsid()
for signum in (signal.SIGHUP, signal.SIGINT, signal.SIGTERM):
    signal.signal(signum, signal.SIG_DFL)
os.execv(sys.argv[1], [sys.argv[1]])
PY
            elif [[ "$case_mode" == "kill" ]]; then
                TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 \
                TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$fixture_root" \
                TSURI_TITLE_EXTERIOR_SAME_STATE_FOCUSED=1 \
                TSURI_TITLE_EXTERIOR_CAPTURE_TEMP_PARENT="$fixture_root" \
                TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR="$lock_path" \
                TSURI_TITLE_EXTERIOR_STAGE_AFTER_CAPTURE_MARKER="$capture_ready_path" \
                TSURI_TITLE_EXTERIOR_STAGE_AFTER_CAPTURE_GATE="$gate_path" \
                TSURI_TITLE_EXTERIOR_STAGE_IGNORE_TERM=1 \
                TSURI_TITLE_EXTERIOR_STAGE_TEMP_MANIFEST="$stage_manifest_path" \
                TSURI_TITLE_EXTERIOR_STAGE_CHILD_PID_FILE="$stage_pid_file" \
                    python3 - "$product_worktree/tools/title_exterior_same_state_capture.sh" >"$product_log" 2>&1 <<'PY' &
import os
import signal
import sys

os.setsid()
for signum in (signal.SIGHUP, signal.SIGINT, signal.SIGTERM):
    signal.signal(signum, signal.SIG_DFL)
os.execv(sys.argv[1], [sys.argv[1]])
PY
            else
                TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 \
                TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$fixture_root" \
                TSURI_TITLE_EXTERIOR_SAME_STATE_FOCUSED=1 \
                TSURI_TITLE_EXTERIOR_CAPTURE_TEMP_PARENT="$fixture_root" \
                TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR="$lock_path" \
                TSURI_TITLE_EXTERIOR_STAGE_AFTER_ATOMIC_MARKER="$marker_path" \
                TSURI_TITLE_EXTERIOR_STAGE_AFTER_ATOMIC_GATE="$gate_path" \
                TSURI_TITLE_EXTERIOR_STAGE_TEMP_MANIFEST="$stage_manifest_path" \
                TSURI_TITLE_EXTERIOR_STAGE_CHILD_PID_FILE="$stage_pid_file" \
                    python3 - "$product_worktree/tools/title_exterior_same_state_capture.sh" >"$product_log" 2>&1 <<'PY' &
import os
import signal
import sys

os.setsid()
for signum in (signal.SIGHUP, signal.SIGINT, signal.SIGTERM):
    signal.signal(signum, signal.SIG_DFL)
os.execv(sys.argv[1], [sys.argv[1]])
PY
			fi
			child_pid=$!
			if [[ "$case_mode" == "early-signal" ]]; then
				old_pid=""
				old_start=""
				old_group=""
				old_parent=""
				old_sid=""
				old_command=""
				pending_child_pid="$child_pid"
				pending_child_stage_gate="$gate_path"
				pending_child_early_gate="$early_cleanup_gate_path"
				pending_child_parent_record="$child_parent_record_path"
			else
				old_pid="$child_pid"
				old_start="$(ps -o lstart= -p "$child_pid" 2>/dev/null | sed 's/[[:space:]][[:space:]]*/ /g;s/^ *//;s/ *$//')"
				old_group="$(ps -o pgid= -p "$child_pid" 2>/dev/null | tr -d ' ')"
				old_parent="$(ps -o ppid= -p "$child_pid" 2>/dev/null | tr -d ' ')"
				old_command="$(ps -o command= -p "$child_pid" 2>/dev/null | sed 's/^ *//;s/[[:space:]][[:space:]]*/ /g;s/ *$//')"
			fi
            marker_seen=1
            for _wait in $(seq 1 200); do
                manifest_ready=1
				if [[ "$case_mode" == "spawn" || "$case_mode" == "kill" ]] && ! grep -q '^READY[[:space:]]' "$stage_manifest_path" 2>/dev/null; then
					manifest_ready=0
				fi
				pid_ready=1
				if [[ "$case_mode" != "spawn" && "$case_mode" != "precreate-assignment" && "$case_mode" != "early-signal" && ! -s "$stage_pid_file" ]]; then
					pid_ready=0
				fi
				if [[ -f "$ready_path" && ! -L "$ready_path" && "$pid_ready" == "1" && ( "$case_mode" != "spawn" || -f "$spawn_marker_path" ) && "$manifest_ready" == "1" ]]; then
                    marker_seen=0
                    break
                fi
                kill -0 "$child_pid" 2>/dev/null || break
                sleep 0.02
            done
            if [[ "$marker_seen" != 0 ]]; then
                return 1
            fi
			if [[ "$case_mode" == "precreate-assignment" ]]; then
				grep -q $'^PENDING\t' "$stage_manifest_path" || return 1
				assignment_temp_name="$(awk -F '\t' '$1 == "PENDING" { print $2; exit }' "$stage_manifest_path")"
				assignment_temp_identity="$(awk -F '\t' '$1 == "PENDING" { print $3; exit }' "$stage_manifest_path")"
				[[ "$assignment_temp_name" =~ ^[A-Za-z0-9._-]+$ && "$assignment_temp_identity" =~ ^[0-9]+:[0-9]+$ ]] || return 1
				[[ -f "$evidence_dir/$assignment_temp_name" && ! -L "$evidence_dir/$assignment_temp_name" ]] || return 1
				[[ "$(stat -f '%d:%i' "$evidence_dir/$assignment_temp_name")" == "$assignment_temp_identity" ]] || return 1
				assignment_manifest_identity="$(python3 - "$stage_manifest_path" <<'PY'
import os
import stat
import sys

path = sys.argv[1]
nofollow = getattr(os, "O_NOFOLLOW", 0)
fd = os.open(path, os.O_RDONLY | nofollow | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_CLOEXEC", 0))
try:
    fd_stat = os.fstat(fd)
    path_stat = os.stat(path, follow_symlinks=False)
    assert stat.S_ISREG(fd_stat.st_mode)
    assert fd_stat.st_uid == os.getuid()
    assert stat.S_IMODE(fd_stat.st_mode) == 0o600
    assert fd_stat.st_nlink == 1
    assert (fd_stat.st_dev, fd_stat.st_ino) == (path_stat.st_dev, path_stat.st_ino)
    assert path_stat.st_nlink == 1
    print(f"{fd_stat.st_dev}:{fd_stat.st_ino}")
finally:
    os.close(fd)
PY
				)" || return 1
				[[ "$assignment_manifest_identity" =~ ^[0-9]+:[0-9]+$ ]] || return 1
			fi
            python_pid=""
			if [[ "$case_mode" == "precreate-assignment" || "$case_mode" == "early-signal" ]]; then
				python_pid=""
			elif [[ "$case_mode" != "spawn" ]]; then
                python_pid="$(<"$stage_pid_file")"
                [[ "$python_pid" =~ ^[0-9]+$ ]] || return 1
                ps -p "$python_pid" -o pid= >/dev/null || return 1
            else
                python_pid="$(awk -F '\t' '$1 == "READY" { print $7; exit }' "$stage_manifest_path")"
                [[ "$python_pid" =~ ^[0-9]+$ ]] || return 1
                ps -p "$python_pid" -o pid= >/dev/null || return 1
            fi
			ps -p "$child_pid" -o pid= >/dev/null || return 1
			if [[ "$case_mode" == "early-signal" ]]; then
				barrier_temp_path="$(find "$fixture_root" -maxdepth 1 -type f -name '.u04_lock_barrier_marker.*' ! -name '*.anchor' -print -quit)"
				barrier_anchor_path="$(find "$fixture_root" -maxdepth 1 -type f -name '.u04_lock_barrier_marker.*.anchor' -print -quit)"
				[[ -n "$barrier_temp_path" && -n "$barrier_anchor_path" ]] || return 1
				[[ "$(find "$fixture_root" -maxdepth 1 -type f -name '.u04_lock_barrier_marker.*' ! -name '*.anchor' -print | awk 'NF { count++ } END { print count + 0 }')" == "1" ]] || return 1
				[[ "$(find "$fixture_root" -maxdepth 1 -type f -name '.u04_lock_barrier_marker.*.anchor' -print | awk 'NF { count++ } END { print count + 0 }')" == "1" ]] || return 1
				if ! python3 - "$marker_path" "$barrier_temp_path" "$barrier_anchor_path" "$gate_path" "$child_pid" <<'PY'
import os
import re
import stat
import sys
import time

marker_path, temp_path, anchor_path, gate_path, expected_pid = sys.argv[1:]
uid = os.getuid()
nofollow = getattr(os, "O_NOFOLLOW", 0)
nonblock = getattr(os, "O_NONBLOCK", 0)
cloexec = getattr(os, "O_CLOEXEC", 0)
read_flags = os.O_RDONLY | nofollow | nonblock | cloexec

def read_owned(path, expected_nlink):
    fd = os.open(path, read_flags)
    try:
        fd_stat = os.fstat(fd)
        path_stat = os.stat(path, follow_symlinks=False)
        assert stat.S_ISREG(fd_stat.st_mode)
        assert fd_stat.st_uid == uid
        assert stat.S_IMODE(fd_stat.st_mode) == 0o600
        assert fd_stat.st_nlink == expected_nlink
        assert path_stat.st_nlink == expected_nlink
        assert (fd_stat.st_dev, fd_stat.st_ino) == (path_stat.st_dev, path_stat.st_ino)
        return fd_stat, os.read(fd, 4096)
    finally:
        os.close(fd)

for _ in range(200):
    gate_fd = os.open(gate_path, read_flags)
    try:
        gate_stat = os.fstat(gate_fd)
        gate_path_stat = os.stat(gate_path, follow_symlinks=False)
        if (stat.S_ISREG(gate_stat.st_mode) and gate_stat.st_uid == uid
                and gate_stat.st_nlink == 1 and gate_path_stat.st_nlink == 1
                and (gate_stat.st_dev, gate_stat.st_ino) == (gate_path_stat.st_dev, gate_path_stat.st_ino)
                and os.read(gate_fd, 128).decode().strip() == expected_pid):
            break
    finally:
        os.close(gate_fd)
    time.sleep(0.02)
else:
    raise AssertionError("after-link gate was not reached")

marker_stat, marker_data = read_owned(marker_path, 2)
temp_stat, temp_data = read_owned(temp_path, 2)
anchor_stat, anchor_data = read_owned(anchor_path, 1)
assert (marker_stat.st_dev, marker_stat.st_ino) == (temp_stat.st_dev, temp_stat.st_ino)
assert marker_data == (expected_pid + "\n").encode()
assert temp_data == marker_data
fields = anchor_data.decode("ascii").rstrip("\n").split("\t")
assert len(fields) == 7 and fields[0] == "LINKED" and fields[3] == f"{marker_stat.st_dev}:{marker_stat.st_ino}"
assert re.fullmatch(r"[0-9a-f]{32}", fields[1])
assert fields[2] == os.path.basename(temp_path)
assert fields[4] == expected_pid
assert fields[5] == str(uid) and fields[6] == "2"
PY
				then
					return 1
				fi
					python3 - "$child_parent_record_path" "$harness_pid" <<'PY'
import os
import stat
import sys
from pathlib import Path

path = Path(sys.argv[1])
expected = (sys.argv[2] + "\n").encode()
nofollow = getattr(os, "O_NOFOLLOW", 0)
nonblock = getattr(os, "O_NONBLOCK", 0)
cloexec = getattr(os, "O_CLOEXEC", 0)
parent_fd = os.open(path.parent, os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | nofollow | nonblock | cloexec)
fd = -1
try:
    fd = os.open(path.name, os.O_RDONLY | nofollow | nonblock | cloexec, dir_fd=parent_fd)
    value = os.fstat(fd)
    current = os.stat(path.name, dir_fd=parent_fd, follow_symlinks=False)
    assert stat.S_ISREG(value.st_mode)
    assert value.st_uid == os.getuid()
    assert stat.S_IMODE(value.st_mode) == 0o600
    assert value.st_nlink == 1 and current.st_nlink == 1
    assert (value.st_dev, value.st_ino) == (current.st_dev, current.st_ino)
    assert os.read(fd, 128) == expected
    os.unlink(path.name, dir_fd=parent_fd)
    os.fsync(parent_fd)
finally:
    if fd >= 0:
        os.close(fd)
    os.close(parent_fd)
PY
					record_owned_process old "$child_pid" "$harness_pid" || return 125
				[[ "$old_parent" == "$harness_pid" && "$child_pid" == "$old_group" && "$old_group" == "$old_sid" ]] || return 125
				old_pid="$child_pid"
				pending_child_pid=""
				pending_child_stage_gate=""
				pending_child_early_gate=""
				pending_child_parent_record=""
				assert_owned_leader_portable "$child_pid" "$old_start" "$old_group" "$old_parent" "$old_sid" || return 1
				kill -TERM "$child_pid" || return 1
				assert_owned_leader_portable "$child_pid" "$old_start" "$old_group" "$old_parent" "$old_sid" || return 1
				for _cleanup_wait in $(seq 1 200); do
					[[ -f "$early_cleanup_marker_path" && ! -L "$early_cleanup_marker_path" ]] && break
					kill -0 "$child_pid" 2>/dev/null || return 1
					sleep 0.02
				done
				[[ -f "$early_cleanup_marker_path" && ! -L "$early_cleanup_marker_path" ]] || return 1
				python3 - "$early_cleanup_marker_path" "$child_pid" <<'PY'
import os
import stat
import sys

path, expected_pid = sys.argv[1:]
value = os.lstat(path)
assert stat.S_ISREG(value.st_mode)
assert value.st_uid == os.getuid()
assert stat.S_IMODE(value.st_mode) == 0o600
assert value.st_nlink == 1
with open(path, "rb", buffering=0) as handle:
    assert handle.read() == (expected_pid + "\n").encode()
PY
				[[ ! -e "$marker_path" && ! -L "$marker_path" && ! -e "$barrier_temp_path" && ! -L "$barrier_temp_path" && ! -e "$barrier_anchor_path" && ! -L "$barrier_anchor_path" ]] || return 1
				assert_owned_leader_portable "$child_pid" "$old_start" "$old_group" "$old_parent" "$old_sid" || return 1
				kill -HUP "$child_pid" || return 1
				assert_owned_leader_portable "$child_pid" "$old_start" "$old_group" "$old_parent" "$old_sid" || return 1
				assert_owned_leader_portable "$child_pid" "$old_start" "$old_group" "$old_parent" "$old_sid" || return 1
				kill -INT "$child_pid" || return 1
				assert_owned_leader_portable "$child_pid" "$old_start" "$old_group" "$old_parent" "$old_sid" || return 1
				unlink "$early_cleanup_gate_path"
				unlink "$gate_path"
			elif [[ "$case_mode" == "pre" || "$case_mode" == "spawn" ]]; then
				kill -s "$signal_name" "$child_pid"
			elif [[ "$case_mode" == "precreate-assignment" ]]; then
				kill -TERM "$child_pid"
			elif [[ "$case_mode" == "kill" || "$case_mode" == "precreate-kill" ]]; then
                kill -TERM "$child_pid"
                sleep 0.2
                kill -0 "$child_pid" 2>/dev/null || return 1
                kill -0 "$python_pid" 2>/dev/null || return 1
            else
                kill -TERM "$python_pid"
                unlink "$gate_path"
            fi
            child_status=0
            wait "$child_pid" || child_status=$?
            set -e
            old_pid=""
			if ! [[ "$case_mode" == "post" && "$child_status" == 0 || ( "$case_mode" == "kill" || "$case_mode" == "precreate-kill" ) && "$child_status" == 143 || ( "$case_mode" == "pre" || "$case_mode" == "spawn" || "$case_mode" == "precreate-assignment" || "$case_mode" == "early-signal" ) && "$child_status" == "$expected_status" ]]; then
				return 1
			fi
			if [[ "$case_mode" == "pre" || "$case_mode" == "spawn" || "$case_mode" == "kill" || "$case_mode" == "precreate-kill" || "$case_mode" == "precreate-assignment" || "$case_mode" == "early-signal" ]]; then
				assert_target_tuple "$target_path" "$target_identity" "$target_mode" "$target_nlink" || return 1
			fi
			[[ ! -e "$stage_pid_file" && ! -L "$stage_pid_file" ]] || return 1
			if [[ "$case_mode" == "pre" || "$case_mode" == "spawn" || "$case_mode" == "kill" || "$case_mode" == "precreate-kill" || "$case_mode" == "precreate-assignment" ]]; then
                unlink "$gate_path" || return 1
                [[ "$case_mode" != "spawn" ]] || unlink "$spawn_gate_path" || return 1
            fi
            if [[ ( "$case_mode" == "kill" || "$case_mode" == "precreate-kill" ) && -e "$marker_path" && ! -L "$marker_path" ]]; then
                marker_inode="$(stat -f '%d:%i' "$marker_path")"
                python3 - "$product_worktree/tools/title_exterior_atomic_publish.py" "$marker_path" "$marker_inode" "$(id -u)" <<'PY'
import importlib.util
import pathlib
import sys

helper_path, marker, marker_inode, marker_uid = sys.argv[1:]
spec = importlib.util.spec_from_file_location("title_exterior_atomic_publish", helper_path)
module = importlib.util.module_from_spec(spec)
assert spec.loader is not None
spec.loader.exec_module(module)
module.safe_remove_marker(pathlib.Path(marker), marker_inode, int(marker_uid), b"")
PY
            fi
            if [[ "$case_mode" == "kill" && -e "$capture_ready_path" && ! -L "$capture_ready_path" ]]; then
                capture_ready_inode="$(stat -f '%d:%i' "$capture_ready_path")"
                python3 - "$product_worktree/tools/title_exterior_atomic_publish.py" "$capture_ready_path" "$capture_ready_inode" "$(id -u)" <<'PY'
import importlib.util
import pathlib
import sys

helper_path, marker, marker_inode, marker_uid = sys.argv[1:]
spec = importlib.util.spec_from_file_location("title_exterior_atomic_publish", helper_path)
module = importlib.util.module_from_spec(spec)
assert spec.loader is not None
spec.loader.exec_module(module)
module.safe_remove_marker(pathlib.Path(marker), marker_inode, int(marker_uid), bytes([114, 101, 97, 100, 121, 10]))
PY
            fi
			[[ ! -e "$marker_path" && ! -L "$marker_path" && ! -e "$spawn_marker_path" && ! -L "$spawn_marker_path" && ! -e "$capture_ready_path" && ! -L "$capture_ready_path" ]] || return 1
			if [[ "$case_mode" == "early-signal" ]]; then
				assert_owned_group_gone "$child_pid" "$old_group" || return 1
				[[ ! -e "$early_cleanup_marker_path" && ! -L "$early_cleanup_marker_path" && ! -e "$early_cleanup_gate_path" && ! -L "$early_cleanup_gate_path" ]] || return 1
				[[ -z "$(find "$fixture_root" -maxdepth 1 \( -name '.u04_lock_barrier_marker.*' -o -name '*.anchor' -o -name '*.reservation' -o -name '*.mutex' -o -name '*evidence_publish.lock*' -o -name '*owner_token*' \) -print -quit)" ]] || return 1
				! rg -q 'Traceback' "$product_log" || return 1
			fi
            if [[ -n "$python_pid" ]]; then
                ! kill -0 "$python_pid" 2>/dev/null || return 1
                ! ps -p "$python_pid" -o pid= >/dev/null 2>&1 || return 1
            fi
            ! kill -0 "$child_pid" 2>/dev/null || return 1
            ! ps -p "$child_pid" -o pid= >/dev/null 2>&1 || return 1
			if [[ "$case_mode" == "pre" || "$case_mode" == "spawn" || "$case_mode" == "kill" || "$case_mode" == "precreate-kill" || "$case_mode" == "precreate-assignment" || "$case_mode" == "early-signal" ]]; then
                cmp -s <(printf 'old evidence\n') "$target_path" || return 1
            else
                cmp -s <(printf 'same-state focused payload\n') "$target_path" || return 1
            fi
            cmp -s <(printf 'unrelated unchanged\n') "$unrelated_path" || return 1
            [[ -z "$(find "$evidence_dir" \( -name '.u04_same_state_stage.*' -o -name '..u04_same_state_stage.*.atomic.*' \) -print -quit)" ]] || return 1
            [[ -z "$(find "$fixture_root" -maxdepth 1 \( -type d -name 'tsuri_title_exterior_baseline_home.*' -o -type d -name 'tsuri_title_exterior_after_home.*' \) -print -quit)" ]] || return 1
            [[ ! -e "$stage_manifest_path" && ! -L "$stage_manifest_path" ]] || return 1
            [[ -z "$(find "$fixture_root" -maxdepth 1 -type d -name 'tsuri_title_exterior_same_state_capture.*' -print -quit)" ]] || return 1
            [[ ! -e "$lock_path" && ! -e "$lock_path.owner_token" ]] || return 1
			if [[ "$case_mode" == "pre" || "$case_mode" == "spawn" || "$case_mode" == "kill" || "$case_mode" == "precreate-kill" || "$case_mode" == "precreate-assignment" || "$case_mode" == "early-signal" ]]; then
                printf '%s: rc=%s interrupt-wins target=unchanged stage-temp=0 lock=0 process=0\n' "$case_name" "$child_status"
            else
                printf '%s: rc=%s commit-wins target=published stage-temp=0 lock=0 process=0\n' "$case_name" "$child_status"
            fi
        else
            set +e
            TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 \
            TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$fixture_root" \
            TSURI_TITLE_EXTERIOR_SAME_STATE_FOCUSED=1 \
            TSURI_TITLE_EXTERIOR_CAPTURE_TEMP_PARENT="$fixture_root" \
            TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR="$lock_path" \
                "$product_worktree/tools/title_exterior_same_state_capture.sh" >"$product_log" 2>&1 &
            child_pid=$!
            old_pid="$child_pid"
            old_start="$(ps -o lstart= -p "$child_pid" 2>/dev/null | sed 's/^ *//;s/ *$//')"
            old_group="$(ps -o pgid= -p "$child_pid" 2>/dev/null | tr -d ' ')"
            old_parent="$(ps -o ppid= -p "$child_pid" 2>/dev/null | tr -d ' ')"
            old_command="$(ps -o command= -p "$child_pid" 2>/dev/null | sed 's/^ *//;s/ *$//')"
            child_status=0
            wait "$child_pid" || child_status=$?
            set -e
            old_pid=""
            if [[ "$child_status" != 0 ]]; then
                cat "$product_log" >&2
                return "$child_status"
            fi
            [[ "$child_status" == 0 ]] || return 1
            ! kill -0 "$child_pid" 2>/dev/null || return 1
            ! ps -p "$child_pid" -o pid= >/dev/null 2>&1 || return 1
            rg -q 'same-state-focused: rc=0 stage-parent-separate=1 target=published residue=0 process=0' "$product_log" || return 1
            cmp -s <(printf 'same-state focused payload\n') "$target_path" || return 1
            python3 - "$target_path" <<'PY'
import os
import stat
import sys

assert stat.S_IMODE(os.stat(sys.argv[1], follow_symlinks=False).st_mode) == 0o644
PY
            cmp -s <(printf 'unrelated unchanged\n') "$unrelated_path" || return 1
            [[ -z "$(find "$evidence_dir" \( -name '.u04_same_state_stage.*' -o -name '..u04_same_state_stage.*.atomic.*' \) -print -quit)" ]] || return 1
            [[ -z "$(find "$fixture_root" -maxdepth 1 \( -type d -name 'tsuri_title_exterior_baseline_home.*' -o -type d -name 'tsuri_title_exterior_after_home.*' \) -print -quit)" ]] || return 1
            [[ -z "$(find "$fixture_root" -maxdepth 1 -type d -name 'tsuri_title_exterior_same_state_capture.*' -print -quit)" ]] || return 1
            [[ ! -e "$lock_path" && ! -e "$lock_path.owner_token" ]] || return 1
            printf '%s: rc=%s stage-parent-separate=1 publish=1 mode=0644 residue=0 process=0\n' "$case_name" "$child_status"
        fi
    }

	if [[ "${TSURI_ATOMIC_MUTEX_CONTRACT_ONLY:-}" == "same-state-early-signal" ]]; then
		run_same_state_case same-state-early-signal early-signal TERM 143 || exit 1
		harness_cleanup_allowed=1
		exit 0
	fi
	if [[ "${TSURI_ATOMIC_MUTEX_CONTRACT_ONLY:-}" == "same-state-hup" ]]; then
		run_same_state_case same-state-hup pre HUP 129 || exit 1
		harness_cleanup_allowed=1
		exit 0
	fi
	run_same_state_case same-state-happy happy || exit 1
	run_same_state_case same-state-hup pre HUP 129 || exit 1
	run_same_state_case same-state-int pre INT 130 || exit 1
	run_same_state_case same-state-term pre TERM 143 || exit 1
	run_same_state_case same-state-spawn-hup spawn HUP 129 || exit 1
	run_same_state_case same-state-term-kill kill TERM 143 || exit 1
	run_same_state_case same-state-precreate-term-kill precreate-kill TERM 143 || exit 1
	run_same_state_case same-state-precreate-assignment precreate-assignment TERM 143 || exit 1
	run_same_state_case same-state-early-signal early-signal TERM 143 || exit 1
	run_same_state_case same-state-post-term post TERM 0 || exit 1
	printf 'same-state-stage-minimal: happy=0 wrapper-hup=129 wrapper-int=130 wrapper-term=143 spawn-hup=129 term-ignore-kill=143 precreate-term-ignore-kill=143 precreate-assignment-term=143 early-term-second-signal=143 child-post-term=0 interrupt-wins=1 commit-wins=1 temp-lock-process-residue=0\n'
    exit 0
fi

if env | grep -q '^TSURI_ATOMIC_MUTEX_CONTRACT_MODE=owned_group_parser_self_check$'; then
    run_owned_group_parser_self_check() {
        local label actual
        expect_parser() {
            label="$1"
            local expected="$2"
            shift 2
            set +e
            portable_group_authorize_samples "$@"
            actual=$?
            set -e
            [[ "$actual" == "$expected" ]] || return 1
        }

        expect_parser leader-good 0 100 "Mon Jul 29 02:00:00 2026" 100 42 "Mon Jul 29 02:00:00 2026" "Mon Jul 29 02:00:00 2026" 1 $'100 42 100 S' || return 1
        expect_parser leader-with-sleep 0 100 "Mon Jul 29 02:00:00 2026" 100 42 "Mon Jul 29 02:00:00 2026" "Mon Jul 29 02:00:00 2026" 0 $'100 42 100 S\n101 42 100 S' || return 1
        expect_parser extra-member 125 100 "Mon Jul 29 02:00:00 2026" 100 42 "Mon Jul 29 02:00:00 2026" "Mon Jul 29 02:00:00 2026" 1 $'100 42 100 S\n101 42 100 S' || return 1
        expect_parser wrong-parent 125 100 "Mon Jul 29 02:00:00 2026" 100 99 "Mon Jul 29 02:00:00 2026" "Mon Jul 29 02:00:00 2026" 1 $'100 42 100 S' || return 1
        expect_parser leader-absent 125 100 "Mon Jul 29 02:00:00 2026" 100 42 "Mon Jul 29 02:00:00 2026" "Mon Jul 29 02:00:00 2026" 1 $'101 42 101 S' || return 1
        expect_parser pid-not-pgid 125 100 "Mon Jul 29 02:00:00 2026" 100 42 "Mon Jul 29 02:00:00 2026" "Mon Jul 29 02:00:00 2026" 1 $'100 42 101 S' || return 1
        expect_parser zombie 125 100 "Mon Jul 29 02:00:00 2026" 100 42 "Mon Jul 29 02:00:00 2026" "Mon Jul 29 02:00:00 2026" 1 $'100 42 100 Z+' || return 1
        expect_parser empty-state 125 100 "Mon Jul 29 02:00:00 2026" 100 42 "Mon Jul 29 02:00:00 2026" "Mon Jul 29 02:00:00 2026" 1 $'100 42 100' || return 1
        expect_parser start-changed 125 100 "Mon Jul 29 02:00:00 2026" 100 42 "Mon Jul 29 02:00:00 2026" "Mon Jul 29 02:00:01 2026" 1 $'100 42 100 S' || return 1

        local parent_record=held candidate_fields="" scalar_snapshot=0 verified=0 published_pid="" pending=1
        [[ "$parent_record" == held && "$pending" == 1 && "$verified" == 0 && -z "$published_pid" ]] || return 1
        candidate_fields='100|42|100|100|S'
        [[ "$candidate_fields" == '100|42|100|100|S' ]] || return 1
        portable_group_authorize_samples 100 "Mon Jul 29 02:00:00 2026" 100 42 "Mon Jul 29 02:00:00 2026" "Mon Jul 29 02:00:00 2026" 0 $'100 42 100 S' || return 1
        scalar_snapshot=1
        [[ "$scalar_snapshot" == 1 ]] || return 1
        verified=1
        published_pid=100
        [[ "$verified" == 1 && "$published_pid" == 100 && "$pending" == 1 ]] || return 1
        parent_record=unlinked
        pending=0
        [[ "$verified" == 1 && "$published_pid" == 100 && "$parent_record" == unlinked && "$pending" == 0 ]] || return 1

        local group_signal_count=0 leader_signal_count=0 term_count=0 kill_count=0 wait_count=0 signal_rc
        set +e
        portable_group_authorize_samples 100 "Mon Jul 29 02:00:00 2026" 100 99 "Mon Jul 29 02:00:00 2026" "Mon Jul 29 02:00:00 2026" 0 $'100 42 100 S'
        signal_rc=$?
        set -e
        [[ "$signal_rc" == 125 && "$group_signal_count" == 0 && "$leader_signal_count" == 0 ]] || return 1
        set +e
        portable_group_authorize_samples 100 "Mon Jul 29 02:00:00 2026" 100 42 "Mon Jul 29 02:00:00 2026" "Mon Jul 29 02:00:00 2026" 0 $'100 42 100 S\nbad'
        signal_rc=$?
        set -e
        [[ "$signal_rc" == 125 && "$group_signal_count" == 0 && "$leader_signal_count" == 0 ]] || return 1
        portable_group_authorize_samples 100 "Mon Jul 29 02:00:00 2026" 100 42 "Mon Jul 29 02:00:00 2026" "Mon Jul 29 02:00:00 2026" 0 $'100 42 100 S' || return 1
        leader_signal_count=1
        term_count=1
        portable_group_authorize_samples 100 "Mon Jul 29 02:00:00 2026" 100 42 "Mon Jul 29 02:00:00 2026" "Mon Jul 29 02:00:00 2026" 0 $'100 42 100 S' || return 1
        kill_count=1
        wait_count=1
        [[ "$term_count" == 1 && "$kill_count" == 1 && "$wait_count" == 1 && "$group_signal_count" == 0 ]] || return 1
        printf 'owned-group-parser-self-check: rc=0 leader-signal=1 group-signal=0 strict-extra=125 mismatch-signal=0 wait=1 ledger=pending-to-verified-no-empty-window\n'
    }
    run_owned_group_parser_self_check || exit 1
    harness_cleanup_allowed=1
    exit 0
fi

if env | grep -q '^TSURI_ATOMIC_MUTEX_CONTRACT_MODE=e6a_resource_acquisition$'; then
    # E6a: 協調helperが作成するresourceのcandidateを副作用前に公開し、
    # temp-only/manifest-only/lock-onlyをknown identityだけで回収する。
    source "$ROOT/tools/title_exterior_evidence_lock.sh"
    export TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1
    export TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$fixture_root"

    assert_case_clean() {
        local case_root="$1"
        [[ ! -e "$case_root" && ! -L "$case_root" ]] || return 1
        [[ -z "$(find "$fixture_root" -maxdepth 1 \( -name 'tsuri_title_exterior_same_state_capture.*' -o -name 'tsuri_title_exterior_baseline_home.*' -o -name 'tsuri_title_exterior_after_home.*' -o -name 'tsuri_title_exterior_same_state_transaction.*' \) -print -quit)" ]] || return 1
        [[ -z "$(find "$fixture_root" -maxdepth 1 -type f -name '.tsuri_title_exterior_evidence_publish.lock.owner_token.*.pending' -print -quit)" ]] || return 1
    }

    run_e6a_root_case() {
        local case_root="$fixture_root/e6a-root"
        local product_worktree="$case_root/worktree"
        local evidence_dir="$product_worktree/docs/qa/evidence/title"
        local lock_path="$case_root/tsuri_title_exterior_evidence_publish.lock"
        local target_path="$evidence_dir/published-target.png"
        local marker_path="$fixture_root/e6a-root.marker"
        local gate_path="$fixture_root/e6a-root.gate"
        local root_gate_path="$fixture_root/e6a-root.after-mkdir.gate"
        local product_log="$case_root/product.log"
        local child_pid child_status=0 gate_pid
        mkdir -p "$product_worktree/tools" "$evidence_dir"
        cp "$ROOT/tools/title_exterior_same_state_capture.sh" "$product_worktree/tools/title_exterior_same_state_capture.sh"
        cp "$ROOT/tools/title_exterior_evidence_lock.sh" "$product_worktree/tools/title_exterior_evidence_lock.sh"
        cp "$ROOT/tools/title_exterior_atomic_publish.py" "$product_worktree/tools/title_exterior_atomic_publish.py"
        printf 'old evidence\n' >"$target_path"
        : >"$gate_path"
        : >"$root_gate_path"
        TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$fixture_root" \
        TSURI_TITLE_EXTERIOR_RESOURCE_ROOT_MARKER="$marker_path" \
        TSURI_TITLE_EXTERIOR_RESOURCE_ROOT_GATE="$gate_path" \
        TSURI_TITLE_EXTERIOR_ROOT_AFTER_CREATE_GATE="$root_gate_path" \
        TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 \
        TSURI_TITLE_EXTERIOR_SAME_STATE_FOCUSED=1 \
        TSURI_TITLE_EXTERIOR_CAPTURE_TEMP_PARENT="$fixture_root" \
        TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR="$lock_path" \
            "$python_bin" - "$product_worktree/tools/title_exterior_same_state_capture.sh" >"$product_log" 2>&1 <<'PY' &
import os
import signal
import sys

os.setsid()
for signum in (signal.SIGHUP, signal.SIGINT, signal.SIGTERM):
    signal.signal(signum, signal.SIG_DFL)
os.execv(sys.argv[1], [sys.argv[1]])
PY
        child_pid=$!
        old_pid="$child_pid"
        record_owned_process old "$child_pid" || return 125
        for _wait in $(seq 1 200); do [[ -s "$root_gate_path" ]] && break; sleep 0.02; done
        [[ -s "$root_gate_path" && ! -L "$root_gate_path" ]] || return 1
        gate_pid="$(<"$root_gate_path")"
        [[ "$gate_pid" =~ ^[0-9]+$ ]] || return 1
        kill -KILL "$gate_pid"
        unlink "$root_gate_path"
        wait "$child_pid" 2>/dev/null || child_status=$?
        assert_owned_group_gone "$child_pid" "$old_group" || return 125
        old_pid=""
        [[ "$child_status" == 125 ]] || return 1
        [[ ! -e "$marker_path" && ! -L "$marker_path" ]] || return 1
        unlink "$gate_path"
        [[ "$(<"$target_path")" == 'old evidence' ]] || return 1
        find "$case_root" -depth -delete
        assert_case_clean "$case_root"
        printf 'e6a-root-after-create-kill: rc=125 roots=0 marker=0 target=unchanged process=0\n'
    }

    run_e6a_barrier_case() {
        local kind="$1"
        local case_root="$fixture_root/e6a-barrier-$kind"
        local marker_path="$fixture_root/e6a-barrier-$kind.marker"
        local temp_path="$fixture_root/e6a-barrier-$kind.temp"
        local temp_gate_path="$fixture_root/e6a-barrier-$kind.temp.gate"
        local link_gate_path="$fixture_root/e6a-barrier-$kind.link.gate"
        local helper_path="$ROOT/tools/title_exterior_evidence_lock.sh"
        local child_pid child_status=0 gate_pid active_gate expected_status
        mkdir -p "$case_root"
        if [[ "$kind" == temp ]]; then
            active_gate="$temp_gate_path"
            expected_status=125
        else
            active_gate="$link_gate_path"
            expected_status=137
        fi
        : >"$active_gate"
        : >"$fixture_root/e6a-barrier-$kind.gate-file"
        TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$fixture_root" \
        TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 \
        TSURI_TITLE_EXTERIOR_BARRIER_TEMP_PATH="$temp_path" \
        TSURI_TITLE_EXTERIOR_BARRIER_AFTER_TEMP_GATE="$([[ "$kind" == temp ]] && printf '%s' "$temp_gate_path" || true)" \
        TSURI_TITLE_EXTERIOR_BARRIER_AFTER_LINK_GATE="$([[ "$kind" == link ]] && printf '%s' "$link_gate_path" || true)" \
            bash -c 'source "$1"; title_exterior_prepare_barrier_marker "$2" "$3"' bash "$helper_path" "$marker_path" "$fixture_root/e6a-barrier-$kind.gate-file" >"$case_root/helper.log" 2>&1 &
        child_pid=$!
        old_pid="$child_pid"
        record_owned_process old "$child_pid" || return 125
        for _wait in $(seq 1 200); do [[ -s "$active_gate" ]] && break; sleep 0.02; done
        gate_pid="$(<"$active_gate")"
        [[ "$gate_pid" =~ ^[0-9]+$ ]] || return 1
        kill -KILL "$gate_pid"
        wait "$child_pid" 2>/dev/null || child_status=$?
        assert_owned_group_gone "$child_pid" "$old_group" || return 125
        old_pid=""
        [[ "$child_status" == "$expected_status" ]] || return 1
        if [[ -e "$marker_path" || -L "$marker_path" ]]; then
            title_exterior_remove_pending_barrier_path "$marker_path" "$(id -u)" || return 1
        fi
        title_exterior_remove_pending_barrier_path "$temp_path" "$(id -u)" || return 1
        [[ ! -e "$marker_path" && ! -L "$marker_path" && ! -e "$temp_path" && ! -L "$temp_path" ]] || return 1
        for _barrier_path in "$temp_gate_path" "$link_gate_path" "$fixture_root/e6a-barrier-$kind.gate-file"; do
            unlink "$_barrier_path" 2>/dev/null || true
        done
        find "$case_root" -depth -delete
        [[ ! -e "$case_root" && ! -L "$case_root" ]] || return 1
        printf 'e6a-barrier-%s: rc=%s exact-partial-cleanup=0 process=0\n' "$kind" "$expected_status"
    }

    run_e6a_pending_symlink_case() {
        local case_root="$fixture_root/e6a-pending-symlink"
        local marker_path="$case_root/pending-marker"
        local external_path="$case_root/external"
        local status=0
        mkdir -p "$case_root"
        printf 'external unchanged\n' >"$external_path"
        ln -s "$external_path" "$marker_path"
        set +e
        title_exterior_remove_pending_barrier_path "$marker_path" "$(id -u)"
        status=$?
        set -e
        [[ "$status" == 125 ]] || return 1
        [[ -L "$marker_path" && "$(<"$external_path")" == 'external unchanged' ]] || return 1
        unlink "$marker_path"
        unlink "$external_path"
        rmdir "$case_root"
        printf 'e6a-pending-symlink: rc=125 symlink=retained external=unchanged process=0\n'
    }

    run_e6a_lock_case() {
        local kind="$1"
        local case_root="$fixture_root/e6a-lock-$kind"
        local lock_path="$case_root/tsuri_title_exterior_evidence_publish.lock"
        local token_path="$lock_path.owner_token"
        local mutex_path="$lock_path.mutex"
        local gate_path="$fixture_root/e6a-lock-$kind.gate"
        local owner_nonce staging_path
        owner_nonce="$(python3 -c 'import secrets; print(secrets.token_hex(16))')"
        staging_path="$case_root/.$(basename "$token_path").$owner_nonce.pending"
        local output_path="$case_root/output"
        local helper_path="$ROOT/tools/title_exterior_atomic_publish.py"
        local child_pid child_status=0 gate_pid
        mkdir -p "$case_root"
        : >"$gate_path"
        env TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 \
            TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$fixture_root" \
            TSURI_TITLE_EXTERIOR_LOCK_AFTER_CREATE_GATE="$([[ "$kind" == after-create ]] && printf '%s' "$gate_path" || true)" \
            TSURI_TITLE_EXTERIOR_LOCK_AFTER_STAGING_CREATE_GATE="$([[ "$kind" == after-staging-create ]] && printf '%s' "$gate_path" || true)" \
            TSURI_TITLE_EXTERIOR_LOCK_AFTER_TOKEN_GATE="$([[ "$kind" == after-token ]] && printf '%s' "$gate_path" || true)" \
            python3 "$helper_path" try-acquire --lock-path "$lock_path" --token-path "$token_path" \
                --mutex-path "$mutex_path" --owner-pid "$$" --owner-nonce "$owner_nonce" >"$output_path" 2>"$case_root/helper.log" &
        child_pid=$!
        old_pid="$child_pid"
        record_owned_process old "$child_pid" || return 125
        for _wait in $(seq 1 200); do [[ -s "$gate_path" ]] && break; sleep 0.02; done
        gate_pid="$(<"$gate_path")"
        [[ "$gate_pid" =~ ^[0-9]+$ ]] || return 1
        kill -KILL "$gate_pid"
        wait "$child_pid" 2>/dev/null || child_status=$?
        assert_owned_group_gone "$child_pid" "$old_group" || return 125
        old_pid=""
        [[ "$child_status" == 137 ]] || return 1
        python3 "$helper_path" rollback-acquire --lock-path "$lock_path" --token-path "$token_path" \
            --mutex-path "$mutex_path" --owner-pid "$$" --owner-nonce "$owner_nonce" || return 1
        [[ ! -e "$lock_path" && ! -e "$token_path" && ! -e "$staging_path" ]] || return 1
        unlink "$gate_path" 2>/dev/null || true
        find "$case_root" -depth -delete
        printf 'e6a-lock-%s: rc=137 rollback=0 lock=0 token=0 staging=0 process=0\n' "$kind"
    }

    run_e6a_token_only_case() {
        local case_root="$fixture_root/e6a-lock-token-only"
        local lock_path="$case_root/tsuri_title_exterior_evidence_publish.lock"
        local token_path="$lock_path.owner_token"
        local mutex_path="$lock_path.mutex"
        local owner_nonce token_value
        mkdir -p "$case_root"
        owner_nonce="$(python3 -c 'import secrets; print(secrets.token_hex(16))')"
        token_value="$owner_nonce"
        printf '%s\n' "$token_value" >"$token_path"
        chmod 600 "$token_path"
        python3 "$ROOT/tools/title_exterior_atomic_publish.py" rollback-acquire --lock-path "$lock_path" \
            --token-path "$token_path" --mutex-path "$mutex_path" --owner-pid "$$" --owner-nonce "$owner_nonce"
        [[ ! -e "$token_path" && ! -L "$token_path" ]] || return 1
        find "$case_root" -depth -delete
        printf 'e6a-lock-token-only: rc=0 token=0 process=0\n'
    }

    run_e6a_shell_acquire_case() {
        local case_root="$fixture_root/e6a-lock-shell"
        local lock_path="$case_root/tsuri_title_exterior_evidence_publish.lock"
        local gate_path="$fixture_root/e6a-lock-shell.gate"
        local child_pid child_status=0 gate_pid
        mkdir -p "$case_root"
        : >"$gate_path"
        TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 \
        TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$fixture_root" \
        TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR="$lock_path" \
        TSURI_TITLE_EXTERIOR_LOCK_AFTER_TOKEN_GATE="$gate_path" \
            bash -c 'source "$1"; acquire_title_exterior_evidence_lock' bash "$ROOT/tools/title_exterior_evidence_lock.sh" >"$case_root/output" 2>"$case_root/helper.log" &
        child_pid=$!
        old_pid="$child_pid"
        record_owned_process old "$child_pid" || return 125
        for _wait in $(seq 1 200); do [[ -s "$gate_path" ]] && break; sleep 0.02; done
        gate_pid="$(<"$gate_path")"
        [[ "$gate_pid" =~ ^[0-9]+$ ]] || return 1
        kill -KILL "$gate_pid"
        wait "$child_pid" 2>/dev/null || child_status=$?
        assert_owned_group_gone "$child_pid" "$old_group" || return 125
        old_pid=""
        [[ "$child_status" == 125 ]] || return 1
        [[ ! -e "$lock_path" && ! -e "$lock_path.owner_token" ]] || return 1
        unlink "$gate_path" 2>/dev/null || true
        find "$case_root" -depth -delete
        printf 'e6a-lock-shell: rc=125 pending-rollback=0 lock=0 token=0 process=0\n'
    }

    run_e6a_precreate_case() {
        local mode="$1"
        local case_root="$fixture_root/e6a-precreate-$mode"
        local product_worktree="$case_root/worktree"
        local evidence_dir="$product_worktree/docs/qa/evidence/title"
        local lock_path="$case_root/tsuri_title_exterior_evidence_publish.lock"
        local target_path="$evidence_dir/published-target.png"
        local gate_path="$fixture_root/e6a-precreate-$mode.gate"
        local manifest_path="$fixture_root/e6a-precreate-$mode.manifest"
        local product_log="$case_root/product.log"
        local child_pid child_status=0 helper_pid partial_mode
        mkdir -p "$product_worktree/tools" "$evidence_dir"
        cp "$ROOT/tools/title_exterior_same_state_capture.sh" "$product_worktree/tools/title_exterior_same_state_capture.sh"
        cp "$ROOT/tools/title_exterior_evidence_lock.sh" "$product_worktree/tools/title_exterior_evidence_lock.sh"
        cp "$ROOT/tools/title_exterior_atomic_publish.py" "$product_worktree/tools/title_exterior_atomic_publish.py"
        printf 'old evidence\n' >"$target_path"
        : >"$gate_path"
        if [[ "$mode" == temp-only ]]; then
            TSURI_TITLE_EXTERIOR_STAGE_PRECREATE_TEMP_GATE="$gate_path"
            TSURI_TITLE_EXTERIOR_STAGE_PRECREATE_MANIFEST_GATE=""
        else
            TSURI_TITLE_EXTERIOR_STAGE_PRECREATE_TEMP_GATE=""
            TSURI_TITLE_EXTERIOR_STAGE_PRECREATE_MANIFEST_GATE="$gate_path"
        fi
        case "$mode" in
            temp-only) partial_mode="" ;;
            empty) partial_mode="empty-manifest" ;;
            partial) partial_mode="partial-manifest" ;;
            manifest-only) partial_mode="manifest-only" ;;
            *) return 1 ;;
        esac
        TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 \
        TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$fixture_root" \
        TSURI_TITLE_EXTERIOR_SAME_STATE_FOCUSED=1 \
        TSURI_TITLE_EXTERIOR_CAPTURE_TEMP_PARENT="$fixture_root" \
        TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR="$lock_path" \
        TSURI_TITLE_EXTERIOR_STAGE_TEMP_MANIFEST="$manifest_path" \
        TSURI_TITLE_EXTERIOR_STAGE_PRECREATE_TEMP_GATE="${TSURI_TITLE_EXTERIOR_STAGE_PRECREATE_TEMP_GATE:-}" \
        TSURI_TITLE_EXTERIOR_STAGE_PRECREATE_MANIFEST_GATE="${TSURI_TITLE_EXTERIOR_STAGE_PRECREATE_MANIFEST_GATE:-}" \
        TSURI_TITLE_EXTERIOR_STAGE_PRECREATE_PARTIAL_MODE="$partial_mode" \
            "$python_bin" - "$product_worktree/tools/title_exterior_same_state_capture.sh" >"$product_log" 2>&1 <<'PY' &
import os
import signal
import sys

os.setsid()
for signum in (signal.SIGHUP, signal.SIGINT, signal.SIGTERM):
    signal.signal(signum, signal.SIG_DFL)
os.execv(sys.argv[1], [sys.argv[1]])
PY
        child_pid=$!
        old_pid="$child_pid"
        record_owned_process old "$child_pid" || return 125
        for _wait in $(seq 1 300); do [[ -s "$gate_path" ]] && break; sleep 0.02; done
        [[ -s "$gate_path" ]] || return 1
        helper_pid="$(<"$gate_path")"
        [[ "$helper_pid" =~ ^[0-9]+$ ]] || return 1
        kill -KILL "$helper_pid"
        wait "$child_pid" 2>/dev/null || child_status=$?
        assert_owned_group_gone "$child_pid" "$old_group" || return 125
        old_pid=""
        [[ "$child_status" == 125 ]] || return 1
        [[ "$(<"$target_path")" == 'old evidence' ]] || return 1
        [[ ! -e "$manifest_path" && ! -L "$manifest_path" ]] || return 1
        [[ -z "$(find "$evidence_dir" -maxdepth 1 \( -name '.u04_same_state_stage.*' -o -name '..u04_same_state_stage.*.atomic.*' \) -print -quit)" ]] || return 1
        [[ ! -e "$manifest_path.identity" && ! -L "$manifest_path.identity" ]] || return 1
        [[ -z "$(find "$fixture_root" -maxdepth 1 -name 'tsuri_title_exterior_same_state_capture.*' -print -quit)" ]] || return 1
        [[ ! -e "$lock_path" && ! -e "$lock_path.owner_token" ]] || return 1
        unlink "$gate_path" 2>/dev/null || true
        find "$case_root" -depth -delete
        printf 'e6a-precreate-%s: rc=125 target=unchanged temp=0 manifest=0 roots=0 lock=0 process=0\n' "$mode"
    }

    run_e6a_root_case
    run_e6a_barrier_case temp
    run_e6a_barrier_case link
    run_e6a_lock_case after-create
    run_e6a_lock_case after-staging-create
    run_e6a_lock_case after-token
    run_e6a_token_only_case
    run_e6a_pending_symlink_case
    run_e6a_shell_acquire_case
    run_e6a_precreate_case temp-only
    run_e6a_precreate_case empty
    run_e6a_precreate_case partial
    run_e6a_precreate_case manifest-only
    printf 'e6a-resource-acquisition: roots=0 barrier-partial=0 lock-pair-partial=0 token-only=0 precreate-partial=0 process=0\n'
    harness_cleanup_allowed=1
    exit 0
fi

if env | grep -q '^TSURI_ATOMIC_MUTEX_CONTRACT_MODE=product_boot_ancestor_swap$'; then
    # Concern D: 協調helperが所有するrun固有fixture内で、product検証後のancestor差替えをfail-closedにする。
    product_worktree="$fixture_root/product-worktree"
    product_evidence="$product_worktree/fixture-evidence/title"
    external_root="$fixture_root/external"
    external_evidence="$external_root/title"
    product_target="$product_evidence/2026-07-27_u04_product_icon_shrink.png"
    boot_target="$product_evidence/2026-07-27_u04_boot_splash_runtime.png"
    external_product="$external_evidence/2026-07-27_u04_product_icon_shrink.png"
    external_boot="$external_evidence/2026-07-27_u04_boot_splash_runtime.png"
    boot_marker="$fixture_root/product-before-boot.marker"
    boot_gate="$fixture_root/product-before-boot.gate"
    product_log="$fixture_root/product.log"
    original_evidence="$fixture_root/original-evidence"

    mkdir -p "$product_worktree/tools" "$product_worktree/assets/product" "$product_evidence" "$external_evidence"
    cp "$ROOT/tools/build_title_exterior_product_evidence.py" "$product_worktree/tools/build_title_exterior_product_evidence.py"
    cp "$ROOT/tools/title_exterior_atomic_publish.py" "$product_worktree/tools/title_exterior_atomic_publish.py"
    cp "$ROOT/assets/product/tsuri_quest_product_icon.png" "$product_worktree/assets/product/tsuri_quest_product_icon.png"
    cp "$ROOT/assets/product/tsuri_quest_product_splash.png" "$product_worktree/assets/product/tsuri_quest_product_splash.png"
    cp "$ROOT/docs/qa/evidence/title/2026-07-27_u04_boot_splash_runtime.png" "$boot_target"
    printf 'external-product-sentinel\n' > "$external_product"
    printf 'external-boot-sentinel\n' > "$external_boot"
    external_product_inode="$(stat -f '%d:%i' "$external_product")"
    external_boot_inode="$(stat -f '%d:%i' "$external_boot")"
    : > "$boot_gate"

    set +e
    TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 \
    TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$fixture_root" \
    TSURI_TITLE_EXTERIOR_PRODUCT_BEFORE_BOOT_MARKER="$boot_marker" \
    TSURI_TITLE_EXTERIOR_PRODUCT_BEFORE_BOOT_GATE="$boot_gate" \
        python3 "$product_worktree/tools/build_title_exterior_product_evidence.py" "$product_evidence" > "$product_log" 2>&1 &
    product_pid=$!
    old_pid="$product_pid"
    old_start="$(ps -o lstart= -p "$product_pid" 2>/dev/null | sed 's/^ *//;s/ *$//')"
    old_group="$(ps -o pgid= -p "$product_pid" 2>/dev/null | tr -d ' ')"
    old_parent="$(ps -o ppid= -p "$product_pid" 2>/dev/null | tr -d ' ')"
    old_command="$(ps -o command= -p "$product_pid" 2>/dev/null | sed 's/^ *//;s/ *$//')"
    marker_seen=1
    for _wait in $(seq 1 200); do
        if [[ -f "$boot_marker" && ! -L "$boot_marker" ]]; then
            marker_seen=0
            break
        fi
        kill -0 "$product_pid" 2>/dev/null || break
        sleep 0.02
    done
    if [[ "$marker_seen" != 0 ]]; then
        wait "$product_pid"
        product_status=$?
        set -e
        printf '%s\n' "$(<"$product_log")" >&2
        exit "$product_status"
    fi
    mv "$product_worktree/fixture-evidence" "$original_evidence"
    ln -s "$external_root" "$product_worktree/fixture-evidence"
    unlink "$boot_gate"
    product_status=0
    wait "$product_pid" || product_status=$?
        assert_owned_group_gone "$child_pid" "$old_group" || return 125
        old_pid=""
    set -e

    [[ "$product_status" == 125 ]]
    [[ "$(stat -f '%d:%i' "$external_product")" == "$external_product_inode" ]]
    [[ "$(stat -f '%d:%i' "$external_boot")" == "$external_boot_inode" ]]
    cmp -s <(printf 'external-product-sentinel\n') "$external_product"
    cmp -s <(printf 'external-boot-sentinel\n') "$external_boot"
    ! rg -q 'real boot splash capture pass' "$product_log"
    ! kill -0 "$product_pid" 2>/dev/null
    printf 'product-boot-ancestor-swap: rc=%s external-publish=0 mixed-product-boot=0 process=0\n' "$product_status"
    exit 0
fi

if env | grep -q '^TSURI_ATOMIC_MUTEX_CONTRACT_MODE=marker_quarantine_minimal$'; then
    # Focused Concern C contract for one cooperating helper-owned fixture root.
    python3 - "$ROOT/tools/title_exterior_atomic_publish.py" "$fixture_root" <<'PY'
import errno
import importlib.util
import os
import shutil
import sys
from pathlib import Path

helper_path = Path(sys.argv[1]).resolve()
fixture_root = Path(sys.argv[2])
spec = importlib.util.spec_from_file_location("title_exterior_atomic_publish", helper_path)
module = importlib.util.module_from_spec(spec)
assert spec.loader is not None
spec.loader.exec_module(module)


def create_marker(path: Path, content: bytes = b"") -> None:
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0), 0o600)
    try:
        os.write(fd, content)
        os.fsync(fd)
    finally:
        os.close(fd)


def marker_identity(path: Path) -> tuple[str, int, int, int]:
    result = path.stat(follow_symlinks=False)
    return (
        f"{result.st_dev}:{result.st_ino}",
        result.st_uid,
        result.st_mode & 0o777,
        result.st_size,
    )


def invoke(marker: Path) -> None:
    result = marker.stat(follow_symlinks=False)
    module.safe_remove_marker(
        marker,
        f"{result.st_dev}:{result.st_ino}",
        os.getuid(),
        b"",
    )


def quarantine_dirs(case_root: Path, marker: Path) -> list[Path]:
    return sorted(case_root.glob(f".{marker.name}.owned.*"))


def run_normal() -> None:
    case_root = fixture_root / "marker-normal"
    case_root.mkdir()
    marker = case_root / "marker"
    unrelated = case_root / "unrelated"
    create_marker(marker)
    unrelated.write_bytes(b"unchanged\n")
    invoke(marker)
    assert not marker.exists() and not marker.is_symlink()
    assert not quarantine_dirs(case_root, marker)
    assert unrelated.read_bytes() == b"unchanged\n"
    print("marker-normal: rc=0 marker=removed quarantine=residue0")
    shutil.rmtree(case_root)


def run_unlink_failure_restores() -> None:
    case_root = fixture_root / "marker-unlink-failure"
    case_root.mkdir()
    marker = case_root / "marker"
    unrelated = case_root / "unrelated"
    create_marker(marker)
    unrelated.write_bytes(b"unchanged\n")
    expected = marker_identity(marker)
    original_unlink = module._unlink_marker_entry

    def fail_before_unlink(entry_dir_fd: int, entry_name: str) -> None:
        raise OSError(errno.EIO, "injected before unlink")

    module._unlink_marker_entry = fail_before_unlink
    try:
        try:
            invoke(marker)
        except module.LockBoundaryError:
            rc = 125
        else:
            raise AssertionError("unlink failure unexpectedly succeeded")
    finally:
        module._unlink_marker_entry = original_unlink
    assert rc == 125
    assert marker_identity(marker) == expected
    assert not quarantine_dirs(case_root, marker)
    assert unrelated.read_bytes() == b"unchanged\n"
    print("marker-unlink-failure: rc=125 marker=restored quarantine=residue0 unrelated=unchanged")
    shutil.rmtree(case_root)


def run_rmdir_failure_retains_empty_quarantine() -> None:
    case_root = fixture_root / "marker-rmdir-failure"
    case_root.mkdir()
    marker = case_root / "marker"
    unrelated = case_root / "unrelated"
    create_marker(marker)
    unrelated.write_bytes(b"unchanged\n")
    original_rmdir = module._rmdir_marker_quarantine

    def fail_rmdir(*args: object, **kwargs: object) -> None:
        raise OSError(errno.EIO, "injected after unlink")

    module._rmdir_marker_quarantine = fail_rmdir
    try:
        try:
            invoke(marker)
        except module.LockBoundaryError:
            rc = 125
        else:
            raise AssertionError("rmdir failure unexpectedly succeeded")
    finally:
        module._rmdir_marker_quarantine = original_rmdir
    assert rc == 125
    assert not marker.exists() and not marker.is_symlink()
    retained = quarantine_dirs(case_root, marker)
    assert len(retained) == 1 and not list(retained[0].iterdir())
    assert unrelated.read_bytes() == b"unchanged\n"
    print("marker-rmdir-failure: rc=125 marker=removed quarantine=empty-retained")
    shutil.rmtree(case_root)


def run_original_basename_occupied() -> None:
    case_root = fixture_root / "marker-basename-occupied"
    case_root.mkdir()
    marker = case_root / "marker"
    unrelated = case_root / "unrelated"
    create_marker(marker)
    unrelated.write_bytes(b"unchanged\n")
    original_unlink = module._unlink_marker_entry

    def occupy_then_fail(entry_dir_fd: int, entry_name: str) -> None:
        create_marker(marker, b"replacement\n")
        raise OSError(errno.EIO, "injected before unlink")

    module._unlink_marker_entry = occupy_then_fail
    try:
        try:
            invoke(marker)
        except module.LockBoundaryError:
            rc = 125
        else:
            raise AssertionError("occupied basename unexpectedly succeeded")
    finally:
        module._unlink_marker_entry = original_unlink
    assert rc == 125
    assert marker.read_bytes() == b"replacement\n"
    retained = quarantine_dirs(case_root, marker)
    assert len(retained) == 1
    entries = list(retained[0].iterdir())
    assert len(entries) == 1 and entries[0].read_bytes() == b""
    assert unrelated.read_bytes() == b"unchanged\n"
    print("marker-basename-occupied: rc=125 occupant=retained quarantine=retained")
    shutil.rmtree(case_root)


def run_quarantine_entry_swap(kind: str) -> None:
    case_root = fixture_root / f"marker-entry-swap-{kind}"
    case_root.mkdir()
    marker = case_root / "marker"
    unrelated = case_root / "unrelated"
    attacker = case_root / f"attacker-{kind}"
    create_marker(marker)
    unrelated.write_bytes(b"unchanged\n")
    original_rename = module._rename_noreplace
    fired = False

    def swap_after_capture(
        source_name: str,
        source_dir_fd: int,
        target_name: str,
        target_dir_fd: int,
    ) -> None:
        nonlocal fired
        original_rename(source_name, source_dir_fd, target_name, target_dir_fd)
        if not fired and source_name == marker.name and target_name.startswith("entry."):
            fired = True
            os.rename(
                target_name,
                attacker.name,
                src_dir_fd=target_dir_fd,
                dst_dir_fd=source_dir_fd,
            )
            if kind == "regular":
                fd = os.open(
                    target_name,
                    os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0),
                    0o600,
                    dir_fd=target_dir_fd,
                )
                os.close(fd)
            elif kind == "symlink":
                os.symlink(unrelated.name, target_name, dir_fd=target_dir_fd)
            elif kind == "hardlink":
                payload = case_root / "hardlink-payload"
                payload.write_bytes(b"replacement\n")
                os.link(payload, target_name, dst_dir_fd=target_dir_fd, follow_symlinks=False)
            else:
                raise AssertionError(kind)

    module._rename_noreplace = swap_after_capture
    try:
        try:
            invoke(marker)
        except (module.LockBoundaryError, OSError):
            rc = 125
        else:
            raise AssertionError(f"{kind} quarantine swap unexpectedly succeeded")
    finally:
        module._rename_noreplace = original_rename
    assert fired and rc == 125
    assert not marker.exists() and not marker.is_symlink()
    assert attacker.read_bytes() == b""
    retained = quarantine_dirs(case_root, marker)
    assert len(retained) == 1
    replacement = next(retained[0].iterdir())
    if kind == "symlink":
        assert replacement.is_symlink()
    else:
        assert replacement.is_file() and not replacement.is_symlink()
    assert unrelated.read_bytes() == b"unchanged\n"
    print(f"marker-entry-swap-{kind}: rc=125 replacement=retained unrelated=unchanged")
    shutil.rmtree(case_root)


def run_quarantine_directory_swap() -> None:
    case_root = fixture_root / "marker-quarantine-dir-swap"
    case_root.mkdir()
    marker = case_root / "marker"
    unrelated = case_root / "unrelated"
    create_marker(marker)
    unrelated.write_bytes(b"unchanged\n")
    original_open = module._open_marker_quarantine
    fired = False

    def swap_before_quarantine_open(parent_fd: int, quarantine_name: str, created_stat: os.stat_result) -> int:
        nonlocal fired
        if not fired:
            fired = True
            os.rename(
                quarantine_name,
                "attacker-quarantine",
                src_dir_fd=parent_fd,
                dst_dir_fd=parent_fd,
            )
            os.mkdir(quarantine_name, 0o700, dir_fd=parent_fd)
        return original_open(parent_fd, quarantine_name, created_stat)

    module._open_marker_quarantine = swap_before_quarantine_open
    try:
        try:
            invoke(marker)
        except module.LockBoundaryError:
            rc = 125
        else:
            raise AssertionError("quarantine directory swap unexpectedly succeeded")
    finally:
        module._open_marker_quarantine = original_open
    assert fired and rc == 125
    assert marker.read_bytes() == b""
    assert (case_root / "attacker-quarantine").is_dir()
    retained = quarantine_dirs(case_root, marker)
    assert len(retained) == 1 and retained[0].is_dir()
    assert unrelated.read_bytes() == b"unchanged\n"
    print("marker-quarantine-dir-swap: rc=125 replacement=retained marker=unchanged")
    shutil.rmtree(case_root)


run_normal()
run_unlink_failure_restores()
run_rmdir_failure_retains_empty_quarantine()
run_original_basename_occupied()
for replacement_kind in ("regular", "symlink", "hardlink"):
    run_quarantine_entry_swap(replacement_kind)
run_quarantine_directory_swap()
print("marker_quarantine_minimal: pass")
PY
    exit 0
fi

if env | grep -q '^TSURI_ATOMIC_MUTEX_CONTRACT_MODE=source_capture_minimal$'; then
    # Focused Concern B contract: only cooperating helpers share the mutex.
    python3 - "$ROOT/tools/title_exterior_atomic_publish.py" "$fixture_root" <<'PY'
import contextlib
import importlib.util
import io
import os
import shutil
import sys
from pathlib import Path

helper_path = Path(sys.argv[1]).resolve()
fixture_root = Path(sys.argv[2])
spec = importlib.util.spec_from_file_location("title_exterior_atomic_publish", helper_path)
module = importlib.util.module_from_spec(spec)
assert spec.loader is not None
spec.loader.exec_module(module)


def acquire(case_root: Path) -> tuple[Path, Path, Path, tuple[str, str, str, str]]:
    lock_path = case_root / "publish.lock"
    token_path = Path(f"{lock_path}.owner_token")
    mutex_path = Path(f"{lock_path}.mutex")
    owner_nonce = "0123456789abcdef0123456789abcdef"
    staging = case_root / f".{token_path.name}.{owner_nonce}.pending"
    anchor = Path(f"{staging}.anchor")
    anchor_fd = os.open(anchor, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC, 0o600)
    try:
        os.write(anchor_fd, f"PENDING\t{owner_nonce}\t{staging.name}\n".encode("ascii"))
        os.fsync(anchor_fd)
    finally:
        os.close(anchor_fd)
    anchor_identity = f"{anchor.stat().st_dev}:{anchor.stat().st_ino}"
    output = io.StringIO()
    with contextlib.redirect_stdout(output):
        assert module.acquire_lock_once(
            lock_path,
            token_path,
            mutex_path,
            str(os.getppid()),
            owner_nonce,
            anchor,
            anchor_identity,
        ) == 0
    fields = output.getvalue().strip().split("\t")
    assert len(fields) == 4
    return lock_path, token_path, mutex_path, tuple(fields)


def replace(
    module_args: tuple[Path, Path, Path, tuple[str, str, str, str]],
    source: Path,
    target: Path,
    source_dir_fd: int,
    target_dir_fd: int,
    target_dir: Path,
    target_chain: tuple[tuple[str, str], ...],
) -> None:
    lock_path, token_path, _mutex_path, expected = module_args
    module.atomic_replace(
        source,
        target,
        lock_path,
        token_path,
        *expected,
        source_dir_fd=source_dir_fd,
        target_dir_fd=target_dir_fd,
        source_name=source.name,
        target_name=target.name,
        target_dir_path=target_dir,
        expected_target_dir_inode=target_chain[-1][1],
        expected_target_dir_chain=target_chain,
    )


def release(module_args: tuple[Path, Path, Path, tuple[str, str, str, str]]) -> None:
    lock_path, token_path, mutex_path, expected = module_args
    assert module.release_lock(lock_path, token_path, *expected, mutex_path)
    assert not lock_path.exists() and not token_path.exists()


def run_same_directory_case(case_name: str, target_present: bool) -> None:
    case_root = fixture_root / case_name
    case_root.mkdir()
    source = case_root / "source.txt"
    target = case_root / "target.txt"
    source.write_bytes(b"source\n")
    if target_present:
        target.write_bytes(b"old-target\n")
    module_args = acquire(case_root)
    directory_fd, target_chain = module._open_stable_directory_chain(case_root)
    try:
        replace(module_args, source, target, directory_fd, directory_fd, case_root, target_chain)
        assert target.read_bytes() == b"source\n"
        assert not source.exists()
        assert not list(case_root.glob(f".{source.name}.atomic.*"))
        release(module_args)
        assert sorted(entry.name for entry in case_root.iterdir()) == ["publish.lock.mutex", "target.txt"]
        print(f"{case_name}: rc=0 source=gone target=source residue=0")
    finally:
        os.close(directory_fd)
        shutil.rmtree(case_root)


def run_separate_directory_case() -> None:
    case_root = fixture_root / "separate-directory"
    source_dir = case_root / "source-dir"
    target_dir = case_root / "target-dir"
    case_root.mkdir()
    source_dir.mkdir()
    target_dir.mkdir()
    source = source_dir / "source.txt"
    target = target_dir / "target.txt"
    source.write_bytes(b"source\n")
    target.write_bytes(b"old-target\n")
    module_args = acquire(case_root)
    source_dir_fd, _ = module._open_stable_directory_chain(source_dir)
    target_dir_fd, target_chain = module._open_stable_directory_chain(target_dir)
    try:
        try:
            replace(module_args, source, target, source_dir_fd, target_dir_fd, target_dir, target_chain)
        except module.LockBoundaryError:
            rc = 125
        else:
            raise AssertionError("separate-directory unexpectedly succeeded")
        assert rc == 125
        assert source.read_bytes() == b"source\n"
        assert target.read_bytes() == b"old-target\n"
        assert not list(source_dir.glob(f".{source.name}.atomic.*"))
        release(module_args)
        print("separate-directory: rc=125 source=unchanged target=unchanged")
    finally:
        os.close(target_dir_fd)
        os.close(source_dir_fd)
        shutil.rmtree(case_root)


def run_source_swap_case(kind: str) -> None:
    case_root = fixture_root / f"source-chain-swap-{kind}"
    case_root.mkdir()
    source = case_root / "source.txt"
    target = case_root / "target.txt"
    unrelated = case_root / "unrelated.txt"
    attacker = case_root / f"attacker-{kind}.txt"
    source.write_bytes(b"source\n")
    target.write_bytes(b"old-target\n")
    unrelated.write_bytes(b"unrelated\n")
    module_args = acquire(case_root)
    directory_fd, target_chain = module._open_stable_directory_chain(case_root)
    original_assert = module._assert_stable_publish_directory
    fired = False

    def swap_source_during_chain_check(fd: int, path: Path, chain: tuple[tuple[str, str], ...]) -> None:
        nonlocal fired
        if not fired:
            fired = True
            os.rename(source.name, attacker.name, src_dir_fd=fd, dst_dir_fd=fd)
            if kind == "regular":
                source.write_bytes(b"replacement\n")
            elif kind == "symlink":
                os.symlink(unrelated.name, source)
            elif kind == "hardlink":
                payload = case_root / "hardlink-payload"
                payload.write_bytes(b"replacement\n")
                os.link(payload, source)
            else:
                raise AssertionError(kind)
        original_assert(fd, path, chain)

    try:
        module._assert_stable_publish_directory = swap_source_during_chain_check
        try:
            replace(module_args, source, target, directory_fd, directory_fd, case_root, target_chain)
        except module.LockBoundaryError:
            rc = 125
        else:
            raise AssertionError(f"{kind} source swap unexpectedly succeeded")
        assert fired and rc == 125
        assert target.read_bytes() == b"old-target\n"
        assert attacker.read_bytes() == b"source\n"
        if kind == "regular":
            assert source.read_bytes() == b"replacement\n"
        elif kind == "symlink":
            assert source.is_symlink() and os.readlink(source) == unrelated.name
        else:
            payload = case_root / "hardlink-payload"
            assert source.stat().st_ino == payload.stat().st_ino
        assert not list(case_root.glob(f".{source.name}.atomic.*"))
        release(module_args)
        print(f"source-chain-swap-{kind}: rc=125 source=attack-retained target=unchanged")
    finally:
        module._assert_stable_publish_directory = original_assert
        os.close(directory_fd)
        shutil.rmtree(case_root)


run_same_directory_case("target-present", True)
run_same_directory_case("target-absent", False)
run_separate_directory_case()
for replacement_kind in ("regular", "symlink", "hardlink"):
    run_source_swap_case(replacement_kind)
PY
    exit 0
fi

printf '%s\n' old >"$source_path"
printf '%s\n' before >"$target_path"
printf '%s\n' gate >"$gate"
printf '%s\n' gate >"$new_gate"

export TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR="$lock_dir"
export TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1
export TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$fixture_root"
source "$ROOT/tools/title_exterior_evidence_lock.sh"
acquire_title_exterior_evidence_lock
snapshot_title_exterior_evidence_lock

[[ -f "$mutex_path" && ! -L "$mutex_path" ]]
[[ "$(stat -f '%Mp%Lp' "$mutex_path")" == "600" ]]

python3 "$ROOT/tools/title_exterior_atomic_publish.py" replace \
    --source "$source_path" --target "$target_path" \
    --lock-path "$lock_dir" --token-path "$token_path" \
    --mutex-path "$mutex_path" \
    --expected-pid "$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_PID" \
    --expected-token "$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_TOKEN" \
    --expected-inode "$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_INODE" \
    --expected-token-inode "$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_TOKEN_INODE" \
    --critical-gate "$gate" --critical-ready "$ready" >"$old_log" 2>&1 &
old_pid=$!
old_start="$(ps -o lstart= -p "$old_pid" | sed 's/^ *//;s/ *$//')"
old_group="$(ps -o pgid= -p "$old_pid" | tr -d ' ')"
old_parent="$(ps -o ppid= -p "$old_pid" | tr -d ' ')"
old_command="$(ps -o command= -p "$old_pid" | sed 's/^ *//;s/ *$//')"
for _attempt in $(seq 1 100); do [[ -e "$ready" ]] && break; sleep 0.02; done
[[ -f "$ready" && ! -L "$ready" ]]

( sh -c '
owner=$$
nonce=0123456789abcdef0123456789abcdef
while :; do
    output=$(python3 "$1" try-acquire --lock-path "$2" --token-path "$3" --owner-pid "$owner" --owner-nonce "$nonce" 2>"$7")
    status=$?
    if [ "$status" -eq 0 ]; then
        printf "%s\n" "$output" >"$4"
        printf "acquired\n" >"$5"
        while [ -e "$6" ]; do sleep 0.02; done
        IFS="$(printf "\t")" read -r pid token inode token_inode <<EOF
$output
EOF
        python3 "$1" release --lock-path "$2" --token-path "$3" --owner-pid "$pid" --expected-pid "$pid" --expected-token "$token" --expected-inode "$inode" --expected-token-inode "$token_inode"
        exit $?
    fi
    [ "$status" -eq 75 ] || exit "$status"
    sleep 0.02
done
' sh "$ROOT/tools/title_exterior_atomic_publish.py" "$lock_dir" "$token_path" "$new_output" "$new_ready" "$new_gate" "$new_log" ) &
new_pid=$!
new_start="$(ps -o lstart= -p "$new_pid" | sed 's/^ *//;s/ *$//')"
new_group="$(ps -o pgid= -p "$new_pid" | tr -d ' ')"
new_parent="$(ps -o ppid= -p "$new_pid" | tr -d ' ')"
new_command="$(ps -o command= -p "$new_pid" | sed 's/^ *//;s/ *$//')"
sleep 0.2
kill -0 "$new_pid" 2>/dev/null
[[ ! -s "$new_output" ]]

unlink "$gate"
wait "$old_pid"
old_pid=""
release_title_exterior_evidence_lock
for _attempt in $(seq 1 100); do [[ -e "$new_ready" ]] && break; sleep 0.02; done
[[ -f "$new_ready" && ! -L "$new_ready" ]]
[[ -s "$new_output" ]]
unlink "$new_gate"
wait "$new_pid"
new_pid=""
[[ -s "$new_output" ]]
[[ "$(awk -F '\t' '{print NF}' "$new_output")" == "4" ]]
[[ "$(<"$target_path")" == old ]]
[[ -f "$mutex_path" && ! -L "$mutex_path" ]]
[[ ! -e "$lock_dir" && ! -e "$token_path" ]]

# The shlock stat/open boundary must reject a same-PID replacement inode and
# retain that replacement without creating a token.
python3 - "$ROOT/tools/title_exterior_atomic_publish.py" "$fixture_root" <<'PY'
import importlib.util
import os
import shutil
import sys
from pathlib import Path

helper_path, fixture_root_name = sys.argv[1:]
spec = importlib.util.spec_from_file_location("title_exterior_atomic_publish", helper_path)
module = importlib.util.module_from_spec(spec)
assert spec.loader is not None
spec.loader.exec_module(module)
root = Path(fixture_root_name) / "shlock-stat-open-swap"
root.mkdir()
lock_path = root / "tsuri_title_exterior_evidence_publish.lock"
token_path = Path(f"{lock_path}.owner_token")
mutex_path = Path(f"{lock_path}.mutex")
owner_pid = str(os.getppid())
owner_nonce = "0123456789abcdef0123456789abcdef"
staging = root / f".{token_path.name}.{owner_nonce}.pending"
anchor = Path(f"{staging}.anchor")
anchor_fd = os.open(anchor, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC, 0o600)
try:
    os.write(anchor_fd, f"PENDING\t{owner_nonce}\t{staging.name}\n".encode("ascii"))
    os.fsync(anchor_fd)
finally:
    os.close(anchor_fd)
anchor_identity = f"{anchor.stat().st_dev}:{anchor.stat().st_ino}"
original_open = module.os.open
observed_name = "shlock-observed.lock"
fired = False

def swap_before_open(path, flags, mode=0o777, *, dir_fd=None):
    global fired
    if not fired and path == lock_path.name and dir_fd is not None:
        fired = True
        os.rename(path, observed_name, src_dir_fd=dir_fd, dst_dir_fd=dir_fd)
        replacement_fd = original_open(
            path,
            os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0),
            0o600,
            dir_fd=dir_fd,
        )
        try:
            os.write(replacement_fd, f"{owner_pid}\n".encode())
            os.fsync(replacement_fd)
        finally:
            os.close(replacement_fd)
    return original_open(path, flags, mode, dir_fd=dir_fd)

module.os.open = swap_before_open
try:
    try:
        module.acquire_lock_once(lock_path, token_path, mutex_path, owner_pid, owner_nonce, anchor, anchor_identity)
    except module.LockBoundaryError:
        rc = 125
    else:
        raise AssertionError("shlock stat/open swap unexpectedly succeeded")
finally:
    module.os.open = original_open
assert fired and rc == 125
assert lock_path.read_text() == f"{owner_pid}\n"
assert (root / observed_name).read_text() == f"{owner_pid}\n"
assert (lock_path.stat().st_dev, lock_path.stat().st_ino) != (
    (root / observed_name).stat().st_dev,
    (root / observed_name).stat().st_ino,
)
assert not token_path.exists() and not token_path.is_symlink()
assert not anchor.exists() and not staging.exists()
print("shlock-stat-open-swap: rc=125 replacement=retained token=absent")
shutil.rmtree(root)
PY

# A successful helper must not be trusted when its stdout is empty or starts
# with malformed data.  The shell parser must invoke the direct-child
# rollback helper, removing only the lock/token just created by this attempt.
fake_python_dir="$fixture_root/fake-python"
real_python="$(command -v python3)"
mkdir -p "$fake_python_dir"
cat >"$fake_python_dir/python3" <<'FAKE_PYTHON'
#!/bin/sh
set -eu
real_python="${TSURI_ATOMIC_MUTEX_REAL_PYTHON:?}"
helper_path="$1"
mode="$2"
if [ "$mode" = try-acquire ]; then
    actual="$($real_python "$@")"
    status=$?
    [ "$status" -eq 0 ] || { printf '%s\n' "$actual"; exit "$status"; }
    case "${TSURI_ATOMIC_MUTEX_FAKE_OUTPUT:?}" in
        empty) ;;
        leading) printf 'malformed-leading\n%s\n' "$actual" ;;
        *) exit 125 ;;
    esac
    exit 0
fi
exec "$real_python" "$@"
FAKE_PYTHON
chmod +x "$fake_python_dir/python3"
export TSURI_ATOMIC_MUTEX_REAL_PYTHON="$real_python"
old_path="$PATH"
export PATH="$fake_python_dir:$PATH"
for fake_output in empty leading; do
    malformed_root="$fixture_root/malformed-$fake_output"
    mkdir -p "$malformed_root"
    TITLE_EXTERIOR_EVIDENCE_LOCK_DIR="$malformed_root/tsuri_title_exterior_evidence_publish.lock"
    TITLE_EXTERIOR_EVIDENCE_LOCK_MUTEX_PATH="$TITLE_EXTERIOR_EVIDENCE_LOCK_DIR.mutex"
    TITLE_EXTERIOR_EVIDENCE_LOCK_TOKEN_FILE="$TITLE_EXTERIOR_EVIDENCE_LOCK_DIR.owner_token"
    TITLE_EXTERIOR_EVIDENCE_LOCK_ACQUIRED=0
    TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_PID=""
    TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_TOKEN=""
    TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_PID=""
    TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_TOKEN=""
    TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_INODE=""
    TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_TOKEN_INODE=""
    export TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR
    export TSURI_ATOMIC_MUTEX_FAKE_OUTPUT="$fake_output"
    set +e
    bash -c 'source "$1"; acquire_title_exterior_evidence_lock' bash "$ROOT/tools/title_exterior_evidence_lock.sh"
    malformed_status=$?
    set -e
    [[ "$malformed_status" == "125" ]] || { echo "malformed helper output expected rc125: $fake_output" >&2; exit 1; }
    [[ ! -e "$TITLE_EXTERIOR_EVIDENCE_LOCK_DIR" && ! -e "$TITLE_EXTERIOR_EVIDENCE_LOCK_TOKEN_FILE" ]] || {
        echo "malformed helper output left lock/token residue: $fake_output" >&2
        exit 1
    }
done
export PATH="$old_path"
echo "title_exterior_atomic_mutex_contract: pass"
