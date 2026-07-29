#!/usr/bin/env bash

# 同一worktreeからの外装evidence publishを直列化する共有lock。
# macOS shlockのlink(2)によるatomic作成とkill(0) stale判定を使う。
# SIGKILL自体のbatch atomicityは保証せず、通常失敗・割り込みは呼び出し側の
# rollbackと組み合わせて扱う。

TITLE_EXTERIOR_EVIDENCE_LOCK_DIR="${TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR:-/private/tmp/tsuri_title_exterior_evidence_publish.lock}"
TITLE_EXTERIOR_EVIDENCE_LOCK_MUTEX_PATH="${TITLE_EXTERIOR_EVIDENCE_LOCK_DIR}.mutex"
TITLE_EXTERIOR_EVIDENCE_LOCK_ACQUIRED=0
TITLE_EXTERIOR_EVIDENCE_LOCK_ACQUIRE_PENDING=0
TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_PATH=""
TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_TOKEN_PATH=""
TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_MUTEX_PATH=""
TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_NONCE=""
TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_STAGING_PATH=""
TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_STAGING_ANCHOR=""
TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_STAGING_ANCHOR_INODE=""
TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_PID=""
TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_TOKEN=""
TITLE_EXTERIOR_EVIDENCE_LOCK_TOKEN_FILE="${TITLE_EXTERIOR_EVIDENCE_LOCK_DIR}.owner_token"
TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_PID=""
TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_TOKEN=""
TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_INODE=""
TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_TOKEN_INODE=""
TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_SUPERVISOR_PID=""
TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_SUPERVISOR_IDENTITY=""
TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_SUPERVISOR_STATE=""
TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_SUPERVISOR_WAIT_CONSUMED=0
TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_SUPERVISOR_WAIT_STATE="pending"
TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_SUPERVISOR_WAIT_RESULT=125
TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_SUPERVISOR_ACKNOWLEDGED=0
TITLE_EXTERIOR_EVIDENCE_LOCK_SUPERVISOR_PUBLICATION_DEPTH=0
TITLE_EXTERIOR_EVIDENCE_LOCK_HELPER_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"

title_exterior_is_owned_fixture_root() {
	local requested="$1" canonical
	[[ "${TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE:-0}" == "1" ]] || return 1
	[[ -d "$requested" && ! -L "$requested" ]] || return 1
	canonical="$(cd "$requested" 2>/dev/null && pwd -P)" || return 1
	[[ "$requested" == "$canonical" ]] || return 1
	case "$canonical" in /private/tmp/tsuri_title_*) ;; *) return 1;; esac
	[[ "$(dirname "$canonical")" == "/private/tmp" ]] || return 1
	[[ "$(stat -f '%Su' "$canonical" 2>/dev/null || true)" == "$(id -un)" ]]
}

# An alternate lock is safe only when the helper itself is running from the
# disposable physical worktree owned by the fixture.  Merely pointing a real
# checkout at an owned /private/tmp root would otherwise permit a second lock
# to publish into the canonical repository evidence.
title_exterior_is_owned_fixture_worktree() {
	local worktree="$1" fixture_root="$2" canonical_worktree canonical_fixture
	title_exterior_is_owned_fixture_root "$fixture_root" || return 1
	[[ -d "$worktree" && ! -L "$worktree" ]] || return 1
	canonical_worktree="$(cd "$worktree" 2>/dev/null && pwd -P)" || return 1
	canonical_fixture="$(cd "$fixture_root" 2>/dev/null && pwd -P)" || return 1
	[[ "$worktree" == "$canonical_worktree" && "$fixture_root" == "$canonical_fixture" ]] || return 1
	case "$canonical_worktree/" in
		"$canonical_fixture/"*) return 0 ;;
		*) return 1 ;;
	esac
}

title_exterior_create_durable_anchor_into() {
	local destination="$1" anchor="$2" record="$3" root_path="${4:-}" root_reservation="${5:-}" root_destination="${6:-}" uid supervisor_pid ready_path ack_path ack_nonce ack_inode parent_inode
	local ready_inode verified_anchor_inode supervisor_status wait_try root_binding="" supervisor_previous_identity=""
	[[ "$destination" =~ ^[a-zA-Z_][a-zA-Z0-9_]*$ ]] || return 125
	[[ -n "$anchor" && ! -e "$anchor" && ! -L "$anchor" ]] || return 125
	uid="$(id -u)" || return 125
	ready_path="${anchor}.supervisor.$$.$RANDOM"
	[[ ! -e "$ready_path" && ! -L "$ready_path" ]] || return 125
	ack_path="${ready_path}.ack"
	[[ ! -e "$ack_path" && ! -L "$ack_path" ]] || return 125
	ack_nonce="$(python3 -c 'import secrets; print(secrets.token_hex(16))')" || return 125
	[[ "$ack_nonce" =~ ^[0-9a-f]{32}$ ]] || return 125
	[[ -z "$root_path" || -n "$root_destination" ]] || root_destination="${destination}_root_inode"
	# Bash 3 on macOS has no coproc.  The background Python watchdog therefore
	# exposes READY through a caller-selected O_EXCL sidecar and receives only a
	# wake signal.  The caller-created nonce sidecar is the actual capability;
	# raw SIGUSR1 from another process can never complete this transaction.
	title_exterior_begin_supervisor_publication || return 125
	python3 - "$anchor" "$record" "$uid" "$$" "$ready_path" "$ack_path" "$root_path" "$root_reservation" 3< <(printf '%s\n' "$ack_nonce") <<'PY' &
import errno
import os
import re
import signal
import stat
import subprocess
import sys
import time
from pathlib import Path

try:
    os.setsid()
except OSError:
    raise SystemExit(125)
supervisor_session_pid = os.getpid()
if (os.getpgrp() != supervisor_session_pid
        or os.getsid(0) != supervisor_session_pid):
    raise SystemExit(125)

anchor_path = Path(sys.argv[1])
expected = sys.argv[2]
uid = int(sys.argv[3])
caller_pid = int(sys.argv[4])
ready_path = Path(sys.argv[5])
ack_path = Path(sys.argv[6])
root_path = Path(sys.argv[7]) if sys.argv[7] else None
reservation_path = Path(sys.argv[8]) if sys.argv[8] else None
ack_nonce = os.read(3, 128).decode("ascii").strip()
os.close(3)
directory_flag = getattr(os, "O_DIRECTORY", 0)
nofollow = getattr(os, "O_NOFOLLOW", 0)
nonblock = getattr(os, "O_NONBLOCK", 0)
cloexec = getattr(os, "O_CLOEXEC", 0)
root_enabled = root_path is not None or reservation_path is not None
if (anchor_path.parent != ready_path.parent or ack_path.parent != anchor_path.parent
        or (root_enabled and (root_path is None or reservation_path is None
                              or root_path.parent != anchor_path.parent
                              or reservation_path.parent != anchor_path.parent))
        or not re.fullmatch(r"[A-Za-z0-9._-]+", ack_path.name)
        or not re.fullmatch(r"[0-9a-f]{32}", ack_nonce)):
    raise SystemExit(125)
if not anchor_path.name or not ready_path.name:
    raise SystemExit(125)

parent_fd = -1
parent_chain = ()
anchor_fd = -1
ready_fd = -1
ack_fd = -1
reservation_fd = -1
root_fd = -1
anchor_content = expected
reservation_content = ""
root_identity = ""
ready_payload = b""
ack_payload = ""
transferred = False
acknowledged = False
aborted = False

def request_ack(_signum, _frame):
    global acknowledged
    acknowledged = True

def request_abort(_signum, _frame):
    global aborted
    aborted = True

signal.signal(signal.SIGUSR1, request_ack)
for signum in (signal.SIGTERM, signal.SIGHUP, signal.SIGINT):
    signal.signal(signum, request_abort)

def identity(value):
    return (value.st_dev, value.st_ino)

def exact_regular(fd, name, expected_identity, expected_content):
    value = os.fstat(fd)
    path_value = os.stat(name, dir_fd=parent_fd, follow_symlinks=False)
    if (identity(value) != expected_identity or identity(path_value) != expected_identity
            or not stat.S_ISREG(value.st_mode) or value.st_uid != uid
            or stat.S_IMODE(value.st_mode) != 0o600 or value.st_nlink != 1
            or path_value.st_nlink != 1):
        return False
    try:
        content = os.pread(fd, 4096, 0).decode("ascii").rstrip("\n")
    except (OSError, UnicodeDecodeError):
        return False
    return content == expected_content

def exact_remove(fd, name, expected_identity, expected_content):
    try:
        if not exact_regular(fd, name, expected_identity, expected_content):
            return False
        os.unlink(name, dir_fd=parent_fd)
        os.fsync(parent_fd)
        return True
    except (FileNotFoundError, OSError):
        return False

def remove_named_exact(name, expected_content):
    fd = -1
    try:
        fd = os.open(name, os.O_RDONLY | nofollow | nonblock | cloexec, dir_fd=parent_fd)
        value = os.fstat(fd)
        return exact_remove(fd, name, identity(value), expected_content)
    except (FileNotFoundError, OSError):
        return False
    finally:
        if fd >= 0:
            os.close(fd)

def write_anchor(content):
    global anchor_content
    os.ftruncate(anchor_fd, 0)
    os.lseek(anchor_fd, 0, os.SEEK_SET)
    payload = (content + "\n").encode("ascii")
    written = 0
    while written < len(payload):
        written += os.write(anchor_fd, payload[written:])
    os.fsync(anchor_fd)
    os.fsync(parent_fd)
    anchor_content = content

def write_reservation(content):
    global reservation_content
    os.ftruncate(reservation_fd, 0)
    os.lseek(reservation_fd, 0, os.SEEK_SET)
    payload = (content + "\n").encode("ascii")
    written = 0
    while written < len(payload):
        written += os.write(reservation_fd, payload[written:])
    os.fsync(reservation_fd)
    os.fsync(parent_fd)
    reservation_content = content

def wait_gate(env_name):
    gate_name = os.environ.get(env_name, "")
    if not gate_name:
        return
    gate = Path(gate_name)
    if gate.parent != anchor_path.parent or not re.fullmatch(r"[A-Za-z0-9._-]+", gate.name):
        raise SystemExit(125)
    gate_fd = -1
    try:
        gate_fd = os.open(gate.name, os.O_RDWR | nofollow | nonblock | cloexec, dir_fd=parent_fd)
        gate_stat = os.fstat(gate_fd)
        gate_path_stat = os.stat(gate.name, dir_fd=parent_fd, follow_symlinks=False)
        if (not stat.S_ISREG(gate_stat.st_mode) or gate_stat.st_uid != uid
                or stat.S_IMODE(gate_stat.st_mode) & 0o022 or gate_stat.st_nlink != 1
                or identity(gate_stat) != identity(gate_path_stat)):
            raise SystemExit(125)
        os.ftruncate(gate_fd, 0)
        os.write(gate_fd, f"{os.getpid()}\n".encode("ascii"))
        os.fsync(gate_fd)
    finally:
        if gate_fd >= 0:
            os.close(gate_fd)
    while True:
        if aborted:
            raise SystemExit(125)
        assert_original_parent()
        try:
            os.stat(gate.name, dir_fd=parent_fd, follow_symlinks=False)
        except FileNotFoundError:
            return
        time.sleep(0.02)

def exact_root():
    if root_fd < 0 or not root_identity:
        return False
    value = os.fstat(root_fd)
    path_value = os.stat(root_path.name, dir_fd=parent_fd, follow_symlinks=False)
    return (stat.S_ISDIR(value.st_mode) and value.st_uid == uid
            and stat.S_IMODE(value.st_mode) == 0o700 and value.st_nlink >= 2
            and identity(value) == root_identity and identity(path_value) == root_identity
            and path_value.st_nlink >= 2 and not os.listdir(root_fd))

def cleanup_partial():
    if transferred:
        return False
    if ack_fd >= 0:
        if not exact_remove(ack_fd, ack_path.name, identity(os.fstat(ack_fd)), ack_payload):
            return False
    if ready_fd >= 0:
        if not exact_remove(ready_fd, ready_path.name, ready_identity, ready_payload.decode("ascii").rstrip("\n")):
            return False
    if root_fd >= 0:
        if not exact_root():
            return False
        os.rmdir(root_path.name, dir_fd=parent_fd)
    if reservation_fd >= 0:
        value = os.fstat(reservation_fd)
        path_value = os.stat(reservation_path.name, dir_fd=parent_fd, follow_symlinks=False)
        if (not stat.S_ISREG(value.st_mode) or value.st_uid != uid
                or stat.S_IMODE(value.st_mode) != 0o600 or value.st_nlink != 1
                or identity(value) != identity(path_value)
                or path_value.st_nlink != 1
                or os.pread(reservation_fd, 4096, 0).decode("ascii").rstrip("\n") != reservation_content):
            return False
        os.unlink(reservation_path.name, dir_fd=parent_fd)
    if anchor_fd >= 0:
        value = os.fstat(anchor_fd)
        path_value = os.stat(anchor_path.name, dir_fd=parent_fd, follow_symlinks=False)
        if (not exact_regular(anchor_fd, anchor_path.name, identity(value), anchor_content)
                or identity(path_value) != identity(value)):
            return False
        os.unlink(anchor_path.name, dir_fd=parent_fd)
    os.fsync(parent_fd)
    return True

def process_identity(pid):
    try:
        value = subprocess.check_output(
            ["ps", "-o", "pid=,lstart=,ppid=,pgid=,sess=,state=,command=", "-p", str(pid)],
            text=True,
            stderr=subprocess.DEVNULL,
        )
    except (OSError, subprocess.SubprocessError):
        return None
    fields = value.strip().split(None, 10)
    if len(fields) != 11:
        return None
    observed_pid = int(fields[0]) if fields[0].isdigit() else 0
    start = " ".join(fields[1:6])
    ppid, pgid, sid = fields[6:9]
    state, command = fields[9:11]
    if (observed_pid != pid or not ppid.isdigit() or not pgid.isdigit() or not sid.isdigit()
            or not start or not command or state.startswith("Z")):
        return None
    return (observed_pid, start, int(ppid), int(pgid), int(sid), command)

def reopen_parent_chain(path):
    if not path.is_absolute():
        raise SystemExit(125)
    current_fd = os.open(os.sep, os.O_RDONLY | directory_flag | nofollow | nonblock | cloexec)
    chain = []
    try:
        prefix = Path(os.sep)
        for component in path.parts[1:]:
            next_fd = os.open(component, os.O_RDONLY | directory_flag | nofollow | nonblock | cloexec, dir_fd=current_fd)
            next_stat = os.fstat(next_fd)
            if not stat.S_ISDIR(next_stat.st_mode):
                os.close(next_fd)
                raise SystemExit(125)
            os.close(current_fd)
            current_fd = next_fd
            prefix /= component
            chain.append((str(prefix), identity(next_stat)))
        return current_fd, tuple(chain)
    except BaseException:
        if current_fd >= 0:
            os.close(current_fd)
        raise

caller_identity = process_identity(caller_pid)
if caller_identity is None:
    raise SystemExit(125)

def original_parent_alive():
    return process_identity(caller_pid) == caller_identity

def assert_original_parent():
    if not original_parent_alive():
        raise SystemExit(125)

def verify_transfer_boundary():
    """Rebind the final ownership transfer to the original parent generation.

    The held descriptor is the cleanup authority, while the pathname traversal
    is only accepted when every component still denotes the same chain.  The
    caller is checked again immediately before the TRANSFERRED write; a
    mismatch fails closed and leaves the held-FD cleanup path in control.
    """
    assert_original_parent()
    probe_fd, chain = reopen_parent_chain(anchor_path.parent)
    try:
        if chain != parent_chain or identity(os.fstat(probe_fd)) != parent_identity:
            raise SystemExit(125)
    finally:
        os.close(probe_fd)
    assert_original_parent()

def transfer_root_ownership():
    global transferred
    if not root_enabled:
        return
    wait_gate("TSURI_TITLE_EXTERIOR_ROOT_BEFORE_TRANSFER_GATE")
    if not exact_root():
        raise SystemExit(125)
    reservation_value = os.fstat(reservation_fd)
    reservation_path_value = os.stat(reservation_path.name, dir_fd=parent_fd, follow_symlinks=False)
    if (identity(reservation_value) != reservation_identity
            or identity(reservation_path_value) != reservation_identity
            or reservation_value.st_nlink != 1 or reservation_path_value.st_nlink != 1
            or os.pread(reservation_fd, 4096, 0).decode("ascii").rstrip("\n") != reservation_content):
        raise SystemExit(125)
    verify_transfer_boundary()
    root_value = os.fstat(root_fd)
    write_anchor(
        f"TRANSFERRED\t{root_nonce}\t{root_path.name}\t{root_identity[0]}:{root_identity[1]}\t"
        f"{reservation_identity[0]}:{reservation_identity[1]}\t{uid}\t0700\t{root_value.st_nlink}\t"
        f"{parent_identity[0]}:{parent_identity[1]}"
    )
    transferred = True

def decoded_wait_status(status):
    if os.WIFEXITED(status):
        return os.WEXITSTATUS(status)
    if os.WIFSIGNALED(status):
        return 128 + os.WTERMSIG(status)
    return 125

def terminate_and_reap_pre_ack_worker(worker_pid):
    """Consume the supervisor's direct-child wait exactly once."""
    waited_pid, reaped_status = os.waitpid(worker_pid, os.WNOHANG)
    if waited_pid == worker_pid:
        return decoded_wait_status(reaped_status)
    reaped_status = None
    try:
        os.kill(worker_pid, signal.SIGTERM)
    except ProcessLookupError:
        pass
    deadline = time.monotonic() + 2.0
    while time.monotonic() < deadline:
        waited_pid, status = os.waitpid(worker_pid, os.WNOHANG)
        if waited_pid == worker_pid:
            reaped_status = status
            break
        time.sleep(0.02)
    if reaped_status is None:
        try:
            os.kill(worker_pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        waited_pid, reaped_status = os.waitpid(worker_pid, 0)
        if waited_pid != worker_pid:
            raise SystemExit(125)
    return decoded_wait_status(reaped_status)

def supervise_pre_ack_worker(worker_pid):
    """Monitor the original shell identity until the worker is reaped.

    The ACK signal is only forwarded while the original PID/start/ppid/pgid/
    session/command tuple is still live.  Before that forwarding, parent loss,
    identity replacement, abort, or timeout terminates and reaps the worker.
    """
    ack_forwarded = False
    deadline = time.monotonic() + 300.0
    while time.monotonic() < deadline:
        waited_pid, status = os.waitpid(worker_pid, os.WNOHANG)
        if waited_pid == worker_pid:
            return decoded_wait_status(status)
        if aborted or not original_parent_alive():
            if not ack_forwarded:
                terminate_and_reap_pre_ack_worker(worker_pid)
                return 125
            terminate_and_reap_pre_ack_worker(worker_pid)
            return 125
        if acknowledged and not ack_forwarded:
            if not original_parent_alive():
                terminate_and_reap_pre_ack_worker(worker_pid)
                return 125
            try:
                os.kill(worker_pid, signal.SIGUSR1)
            except ProcessLookupError:
                terminate_and_reap_pre_ack_worker(worker_pid)
                return 125
            ack_forwarded = True
        time.sleep(0.02)
    terminate_and_reap_pre_ack_worker(worker_pid)
    return 125

supervised_worker_pid = os.fork()
if supervised_worker_pid != 0:
    raise SystemExit(supervise_pre_ack_worker(supervised_worker_pid))
worker_supervisor_pid = os.getppid()
acknowledged = False
aborted = False

try:
    parent_fd, parent_chain = reopen_parent_chain(anchor_path.parent)
    parent_identity = identity(os.fstat(parent_fd))
    anchor_fd = os.open(anchor_path.name, os.O_RDWR | os.O_CREAT | os.O_EXCL | nofollow | nonblock | cloexec, 0o600, dir_fd=parent_fd)
    payload = (expected + "\n").encode("ascii")
    written = 0
    while written < len(payload):
        written += os.write(anchor_fd, payload[written:])
    anchor_value = os.fstat(anchor_fd)
    anchor_identity = identity(anchor_value)
    if not exact_regular(anchor_fd, anchor_path.name, anchor_identity, expected):
        raise SystemExit(125)
    os.fsync(anchor_fd)
    os.fsync(parent_fd)
    if root_enabled:
        anchor_fields = expected.split("\t")
        if len(anchor_fields) != 3 or anchor_fields[0] != "PENDING" or not re.fullmatch(r"[0-9a-f]{32}", anchor_fields[1]):
            raise SystemExit(125)
        root_nonce = anchor_fields[1]
        reservation_fd = os.open(
            reservation_path.name,
            os.O_RDWR | os.O_CREAT | os.O_EXCL | nofollow | nonblock | cloexec,
            0o600,
            dir_fd=parent_fd,
        )
        reservation_value = os.fstat(reservation_fd)
        reservation_identity = identity(reservation_value)
        if (not stat.S_ISREG(reservation_value.st_mode) or reservation_value.st_uid != uid
                or stat.S_IMODE(reservation_value.st_mode) != 0o600 or reservation_value.st_nlink != 1):
            raise SystemExit(125)
        write_reservation(f"PENDING\t{root_path.name}\t{uid}")
        write_anchor(f"RESERVED\t{root_nonce}\t{root_path.name}\t{reservation_identity[0]}:{reservation_identity[1]}\t{uid}")
        wait_gate("TSURI_TITLE_EXTERIOR_ROOT_AFTER_RESERVATION_GATE")
        os.mkdir(root_path.name, 0o700, dir_fd=parent_fd)
        root_fd = os.open(root_path.name, os.O_RDONLY | directory_flag | nofollow | nonblock | cloexec, dir_fd=parent_fd)
        root_value = os.fstat(root_fd)
        root_path_value = os.stat(root_path.name, dir_fd=parent_fd, follow_symlinks=False)
        root_identity = identity(root_value)
        if (not stat.S_ISDIR(root_value.st_mode) or root_value.st_uid != uid
                or stat.S_IMODE(root_value.st_mode) != 0o700 or root_value.st_nlink < 2
                or identity(root_path_value) != root_identity or root_path_value.st_nlink < 2):
            raise SystemExit(125)
        write_anchor(
            f"ROOT\t{root_nonce}\t{root_path.name}\t{root_identity[0]}:{root_identity[1]}\t"
            f"{reservation_identity[0]}:{reservation_identity[1]}\t{uid}\t0700\t{root_value.st_nlink}"
        )
        wait_gate("TSURI_TITLE_EXTERIOR_ROOT_AFTER_MKDIR_GATE")
        write_reservation(
            f"READY\t{root_path.name}\t{root_identity[0]}:{root_identity[1]}\t{uid}\t0700\t{root_value.st_nlink}\t1"
        )
    ready_fd = os.open(ready_path.name, os.O_RDWR | os.O_CREAT | os.O_EXCL | nofollow | nonblock | cloexec, 0o600, dir_fd=parent_fd)
    parent_value = os.fstat(parent_fd)
    parent_identity = identity(parent_value)
    if parent_identity != identity(os.fstat(parent_fd)):
        raise SystemExit(125)
    ready_fields = ["READY", f"{anchor_identity[0]}:{anchor_identity[1]}", f"{parent_identity[0]}:{parent_identity[1]}"]
    if root_enabled:
        ready_fields.append(f"{root_identity[0]}:{root_identity[1]}")
    ready_payload = ("\t".join(ready_fields) + "\n").encode("ascii")
    written = 0
    while written < len(ready_payload):
        written += os.write(ready_fd, ready_payload[written:])
    ready_value = os.fstat(ready_fd)
    ready_identity = identity(ready_value)
    if not exact_regular(ready_fd, ready_path.name, ready_identity, ready_payload.decode("ascii").rstrip("\n")):
        raise SystemExit(125)
    os.fsync(ready_fd)
    os.fsync(parent_fd)
    ack_payload = f"ACK\t{ack_nonce}\t{anchor_identity[0]}:{anchor_identity[1]}"
    if root_enabled:
        ack_payload += f"\t{root_identity[0]}:{root_identity[1]}"
    while True:
        if os.getppid() != worker_supervisor_pid or aborted:
            raise SystemExit(125)
        assert_original_parent()
        if acknowledged:
            assert_original_parent()
            if not exact_regular(anchor_fd, anchor_path.name, anchor_identity, anchor_content):
                raise SystemExit(125)
            if root_enabled:
                if not exact_root():
                    raise SystemExit(125)
                reservation_value = os.fstat(reservation_fd)
                reservation_path_value = os.stat(reservation_path.name, dir_fd=parent_fd, follow_symlinks=False)
                if (identity(reservation_value) != reservation_identity
                        or identity(reservation_path_value) != reservation_identity
                        or os.pread(reservation_fd, 4096, 0).decode("ascii").rstrip("\n") != reservation_content):
                    raise SystemExit(125)
                ack_fd = os.open(ack_path.name, os.O_RDONLY | nofollow | nonblock | cloexec, dir_fd=parent_fd)
                ack_value = os.fstat(ack_fd)
                ack_identity = identity(ack_value)
                if not exact_regular(ack_fd, ack_path.name, ack_identity, ack_payload):
                    raise SystemExit(125)
                transfer_root_ownership()
            if ack_fd < 0:
                ack_fd = os.open(ack_path.name, os.O_RDONLY | nofollow | nonblock | cloexec, dir_fd=parent_fd)
            ack_value = os.fstat(ack_fd)
            ack_identity = identity(ack_value)
            if not exact_regular(ack_fd, ack_path.name, ack_identity, ack_payload):
                raise SystemExit(125)
            if not exact_remove(ack_fd, ack_path.name, ack_identity, ack_payload):
                raise SystemExit(125)
            os.close(ack_fd)
            ack_fd = -1
            if not exact_remove(ready_fd, ready_path.name, ready_identity, ready_payload.decode("ascii").rstrip("\n")):
                raise SystemExit(125)
            os.close(ready_fd)
            ready_fd = -1
            raise SystemExit(0)
        time.sleep(0.02)
except SystemExit as exc:
    status = int(exc.code or 0)
    if status != 0:
        try:
            if parent_fd >= 0:
                cleanup_partial()
        except OSError:
            pass
    raise
except Exception:
    try:
        if parent_fd >= 0:
            cleanup_partial()
    except OSError:
        pass
    raise SystemExit(125)
finally:
    for fd in (ack_fd, ready_fd, root_fd, reservation_fd, anchor_fd, parent_fd):
        if fd >= 0:
            try:
                os.close(fd)
            except OSError:
                pass
PY
	supervisor_pid=$!
	TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_SUPERVISOR_PID="$supervisor_pid"
	TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_SUPERVISOR_STATE="pid"
	TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_SUPERVISOR_WAIT_CONSUMED=0
	TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_SUPERVISOR_WAIT_STATE="pending"
	TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_SUPERVISOR_WAIT_RESULT=125
	TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_SUPERVISOR_ACKNOWLEDGED=0
	supervisor_identity=""
	for wait_try in $(seq 1 50); do
		if title_exterior_capture_process_identity_into supervisor_identity "$supervisor_pid"; then
			if [[ "$supervisor_identity" == "$supervisor_previous_identity" ]]; then
				break
			fi
			supervisor_previous_identity="$supervisor_identity"
		fi
		sleep 0.01
	done
	if [[ "$supervisor_identity" != "$supervisor_pid|"* \
		|| "$supervisor_identity" != "$supervisor_previous_identity" ]] \
		|| ! title_exterior_parse_expected_process_identity "$supervisor_pid" "$supervisor_identity" \
		|| [[ "$TITLE_EXTERIOR_EXPECTED_PPID" != "$$" \
			|| "$TITLE_EXTERIOR_EXPECTED_PGID" != "$supervisor_pid" \
			|| "$TITLE_EXTERIOR_EXPECTED_SID" != "$supervisor_pid" ]]; then
		title_exterior_finish_supervisor_publication || return 125
		title_exterior_cleanup_pending_supervisor_authority || return 125
		title_exterior_cleanup_durable_anchor_on_failure "$anchor" "$record" || true
		return 125
	fi
	TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_SUPERVISOR_IDENTITY="$supervisor_identity"
	TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_SUPERVISOR_STATE="complete"
	title_exterior_finish_supervisor_publication || {
		title_exterior_cleanup_pending_supervisor_authority || true
		title_exterior_cleanup_durable_anchor_on_failure "$anchor" "$record" || true
		return 125
	}
	ready_inode=""
	for wait_try in $(seq 1 250); do
		if [[ -e "$ready_path" || -L "$ready_path" ]]; then
			if ! title_exterior_read_ready_inode_into ready_inode "$ready_path" "${destination}_parent_inode" "$root_destination"; then
				title_exterior_signal_owned "$supervisor_pid" "$supervisor_identity" TERM || true
				title_exterior_wait_bounded "$supervisor_pid" "$supervisor_identity"
				title_exterior_cleanup_durable_anchor_on_failure "$anchor" "$record" || true
				return 125
			fi
			break
		fi
		if ! kill -0 "$supervisor_pid" 2>/dev/null; then
			title_exterior_wait_bounded "$supervisor_pid" "$supervisor_identity"
			title_exterior_cleanup_durable_anchor_on_failure "$anchor" "$record" || true
			return 125
		fi
		sleep 0.01
	done
	if [[ ! "$ready_inode" =~ ^[0-9]+:[0-9]+$ ]]; then
		title_exterior_signal_owned "$supervisor_pid" "$supervisor_identity" TERM || true
		title_exterior_wait_bounded "$supervisor_pid" "$supervisor_identity"
		title_exterior_cleanup_durable_anchor_on_failure "$anchor" "$record" || true
		return 125
	fi
	local parent_destination="${destination}_parent_inode"
	parent_inode="${!parent_destination}"
	if [[ ! "$parent_inode" =~ ^[0-9]+:[0-9]+$ ]]; then
		title_exterior_signal_owned "$supervisor_pid" "$supervisor_identity" TERM || true
		title_exterior_wait_bounded "$supervisor_pid" "$supervisor_identity"
		title_exterior_cleanup_durable_anchor_on_failure "$anchor" "$record" || true
		return 125
	fi
	if [[ -n "$root_destination" ]]; then
		local root_value="${!root_destination}"
		if [[ ! "$root_value" =~ ^[0-9]+:[0-9]+$ ]]; then
			title_exterior_signal_owned "$supervisor_pid" "$supervisor_identity" TERM || true
			title_exterior_wait_bounded "$supervisor_pid" "$supervisor_identity"
			title_exterior_cleanup_durable_anchor_on_failure "$anchor" "$record" || true
			return 125
		fi
		root_binding="$root_value"
	fi
	verified_anchor_inode="$(python3 - "$anchor" "$(id -u)" "$record" "$root_path" <<'PY'
import os
import stat
import sys
from pathlib import Path

path = Path(sys.argv[1])
uid = int(sys.argv[2])
expected_record = sys.argv[3]
root_name = Path(sys.argv[4]).name if sys.argv[4] else ""
nofollow = getattr(os, "O_NOFOLLOW", 0)
nonblock = getattr(os, "O_NONBLOCK", 0)
cloexec = getattr(os, "O_CLOEXEC", 0)
directory_flag = getattr(os, "O_DIRECTORY", 0)
parent_fd = os.open(path.parent, os.O_RDONLY | directory_flag | nofollow | nonblock | cloexec)
fd = -1
try:
    fd = os.open(path.name, os.O_RDONLY | nofollow | nonblock | cloexec, dir_fd=parent_fd)
    value = os.fstat(fd)
    path_value = os.stat(path.name, dir_fd=parent_fd, follow_symlinks=False)
    if (not stat.S_ISREG(value.st_mode) or value.st_uid != uid
            or stat.S_IMODE(value.st_mode) != 0o600 or value.st_nlink != 1
            or path_value.st_nlink != 1
            or (value.st_dev, value.st_ino) != (path_value.st_dev, path_value.st_ino)):
        raise SystemExit(125)
    content = os.pread(fd, 4096, 0).decode("ascii").rstrip("\n")
    if root_name:
        fields = content.split("\t")
        expected_fields = expected_record.split("\t")
        if (len(fields) < 3 or fields[1] != expected_fields[1]
                or fields[2] != root_name
                or fields[0] not in {"RESERVED", "ROOT", "READY", "TRANSFERRED"}):
            raise SystemExit(125)
    elif content != expected_record:
        raise SystemExit(125)
    print(f"{value.st_dev}:{value.st_ino}")
finally:
    if fd >= 0:
        os.close(fd)
    os.close(parent_fd)
PY
	)" || {
		title_exterior_signal_owned "$supervisor_pid" "$supervisor_identity" TERM || true
		title_exterior_wait_bounded "$supervisor_pid" "$supervisor_identity"
		title_exterior_cleanup_durable_anchor_on_failure "$anchor" "$record" || true
		return 125
	}
	if [[ ! "$verified_anchor_inode" =~ ^[0-9]+:[0-9]+$ ]]; then
		title_exterior_cleanup_pending_supervisor_authority || true
		title_exterior_cleanup_durable_anchor_on_failure "$anchor" "$record" || true
		return 125
	fi
	printf -v "$destination" '%s' "$verified_anchor_inode"
	local ack_gate="${TSURI_TITLE_EXTERIOR_ACK_BEFORE_CREATE_GATE:-}"
	if [[ -n "$ack_gate" ]]; then
		if [[ ! -f "$ack_gate" || -L "$ack_gate" ]]; then
			title_exterior_signal_owned "$supervisor_pid" "$supervisor_identity" TERM || true
			title_exterior_wait_bounded "$supervisor_pid" "$supervisor_identity"
			title_exterior_cleanup_durable_anchor_on_failure "$anchor" "$record" || true
			return 125
		fi
		printf '%s\n' "$supervisor_pid" >"$ack_gate"
		for wait_try in $(seq 1 30000); do
			[[ -e "$ack_gate" || -L "$ack_gate" ]] || break
			title_exterior_process_identity_matches "$supervisor_pid" "$supervisor_identity" || break
			sleep 0.01
		done
		if [[ -e "$ack_gate" || -L "$ack_gate" ]]; then
			title_exterior_cleanup_pending_supervisor_authority || true
			title_exterior_cleanup_durable_anchor_on_failure "$anchor" "$record" || true
			return 125
		fi
	fi
	title_exterior_create_ack_sidecar_into ack_inode "$ack_path" "$ack_nonce" "$verified_anchor_inode" "$root_binding" || {
		title_exterior_signal_owned "$supervisor_pid" "$supervisor_identity" TERM || true
		title_exterior_wait_bounded "$supervisor_pid" "$supervisor_identity"
		title_exterior_cleanup_durable_anchor_on_failure "$anchor" "$record" || true
		return 125
	}
	title_exterior_signal_owned "$supervisor_pid" "$supervisor_identity" USR1 || {
		title_exterior_signal_owned "$supervisor_pid" "$supervisor_identity" TERM || true
		title_exterior_wait_bounded "$supervisor_pid" "$supervisor_identity"
			title_exterior_remove_ack_sidecar "$ack_path" "$ack_inode" "$ack_nonce" "$verified_anchor_inode" "$root_binding" || true
			title_exterior_cleanup_durable_anchor_on_failure "$anchor" "$record" || true
		return 125
	}
	TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_SUPERVISOR_ACKNOWLEDGED=1
	title_exterior_wait_bounded "$supervisor_pid" "$supervisor_identity"
	supervisor_status="$TITLE_EXTERIOR_WAIT_STATUS"
	if [[ "$supervisor_status" != "0" ]] || ! title_exterior_pending_supervisor_ledger_clear; then
			title_exterior_cleanup_pending_supervisor_authority || true
			title_exterior_remove_ack_sidecar "$ack_path" "$ack_inode" "$ack_nonce" "$verified_anchor_inode" "$root_binding" || true
			title_exterior_cleanup_durable_anchor_on_failure "$anchor" "$record" || true
		return 125
	fi
}

title_exterior_read_ready_inode_into() {
	local destination="$1" ready_path="$2" destination_parent="${3:-}" destination_root="${4:-}" output ready_identity parent_identity root_identity extra
	[[ "$destination" =~ ^[a-zA-Z_][a-zA-Z0-9_]*$ ]] || return 125
	[[ -z "$destination_parent" || "$destination_parent" =~ ^[a-zA-Z_][a-zA-Z0-9_]*$ ]] || return 125
	[[ -z "$destination_root" || "$destination_root" =~ ^[a-zA-Z_][a-zA-Z0-9_]*$ ]] || return 125
	[[ -n "$ready_path" ]] || return 125
	output="$(python3 - "$ready_path" "$(id -u)" <<'PY'
import os
import re
import stat
import sys
import time
from pathlib import Path

path = Path(sys.argv[1])
uid = int(sys.argv[2])
nofollow = getattr(os, "O_NOFOLLOW", 0)
nonblock = getattr(os, "O_NONBLOCK", 0)
cloexec = getattr(os, "O_CLOEXEC", 0)
directory_flag = getattr(os, "O_DIRECTORY", 0)
if not re.fullmatch(r"[A-Za-z0-9._-]+", path.name):
    raise SystemExit(125)
parent_fd = os.open(path.parent, os.O_RDONLY | directory_flag | nofollow | nonblock | cloexec)
fd = -1
try:
    fd = os.open(path.name, os.O_RDONLY | nofollow | nonblock | cloexec, dir_fd=parent_fd)
    value = os.fstat(fd)
    path_value = os.stat(path.name, dir_fd=parent_fd, follow_symlinks=False)
    if (not stat.S_ISREG(value.st_mode) or value.st_uid != uid
            or stat.S_IMODE(value.st_mode) != 0o600 or value.st_nlink != 1
            or path_value.st_nlink != 1
            or (value.st_dev, value.st_ino) != (path_value.st_dev, path_value.st_ino)):
        raise SystemExit(125)
    fields = os.pread(fd, 4096, 0).decode("ascii").rstrip("\n").split("\t")
    if len(fields) not in {2, 3, 4} or fields[0] != "READY" or not re.fullmatch(r"[0-9]+:[0-9]+", fields[1]):
        raise SystemExit(125)
    for field in fields[2:]:
        if not re.fullmatch(r"[0-9]+:[0-9]+", field):
            raise SystemExit(125)
    print("\t".join(fields[1:]))
finally:
    if fd >= 0:
        os.close(fd)
    os.close(parent_fd)
PY
)" || return 125
	IFS=$'\t' read -r ready_identity parent_identity root_identity extra <<<"$output"
	[[ -z "$extra" ]] || return 125
	[[ "$ready_identity" =~ ^[0-9]+:[0-9]+$ ]] || return 125
	printf -v "$destination" '%s' "$ready_identity"
	if [[ -n "$destination_parent" ]]; then
		[[ "$parent_identity" =~ ^[0-9]+:[0-9]+$ ]] || return 125
		printf -v "$destination_parent" '%s' "$parent_identity"
	fi
	if [[ -n "$destination_root" ]]; then
		[[ "$root_identity" =~ ^[0-9]+:[0-9]+$ ]] || return 125
		printf -v "$destination_root" '%s' "$root_identity"
	fi
}

TITLE_EXTERIOR_WAIT_STATUS=125
TITLE_EXTERIOR_PROCESS_CLASS=""

title_exterior_capture_process_identity_into() {
	local destination="$1" pid="$2" output
	[[ "$destination" =~ ^[a-zA-Z_][a-zA-Z0-9_]*$ ]] || return 125
	[[ "$pid" =~ ^[1-9][0-9]*$ ]] || return 125
	output="$(ps -o pid=,lstart=,ppid=,pgid=,sess=,state=,command= -p "$pid" 2>/dev/null | awk '
		NF >= 10 {
			pid=$1; start=$2 " " $3 " " $4 " " $5 " " $6
			ppid=$7; pgid=$8; sid=$9; state=$10; command=""
			for (index=11; index<=NF; index++) command=command (command ? " " : "") $index
			if (state !~ /^Z/) print pid "|" start "|" ppid "|" pgid "|" sid "|" command
			exit
		}')" || return 125
	[[ -n "$output" && "$output" != *$'\n'* ]] || return 125
	[[ "$output" =~ ^[1-9][0-9]*\|[^|]+\|[1-9][0-9]*\|[1-9][0-9]*\|[1-9][0-9]*\|.+$ ]] || return 125
	printf -v "$destination" '%s' "$output"
}

title_exterior_parse_expected_process_identity() {
	local pid="$1" expected="$2"
	[[ "$expected" =~ ^([1-9][0-9]*)\|([^|]+)\|([1-9][0-9]*)\|([1-9][0-9]*)\|([1-9][0-9]*)\|(.+)$ ]] || return 1
	[[ "${BASH_REMATCH[1]}" == "$pid" ]] || return 1
	TITLE_EXTERIOR_EXPECTED_START="${BASH_REMATCH[2]}"
	TITLE_EXTERIOR_EXPECTED_PPID="${BASH_REMATCH[3]}"
	TITLE_EXTERIOR_EXPECTED_PGID="${BASH_REMATCH[4]}"
	TITLE_EXTERIOR_EXPECTED_SID="${BASH_REMATCH[5]}"
	TITLE_EXTERIOR_EXPECTED_COMMAND="${BASH_REMATCH[6]}"
}

title_exterior_capture_process_snapshot_into() {
	local destination="$1" pid="$2" output
	[[ "$destination" =~ ^[a-zA-Z_][a-zA-Z0-9_]*$ ]] || return 125
	[[ "$pid" =~ ^[1-9][0-9]*$ ]] || return 125
	output="$(ps -o pid=,lstart=,ppid=,pgid=,sess=,state=,command= -p "$pid" 2>/dev/null | awk '
		NF >= 10 {
			pid=$1; start=$2 " " $3 " " $4 " " $5 " " $6
			ppid=$7; pgid=$8; sid=$9; state=$10; command=""
			for (index=11; index<=NF; index++) command=command (command ? " " : "") $index
			print pid "|" state "|" start "|" ppid "|" pgid "|" sid "|" command
			exit
		}')" || return 125
	[[ -n "$output" && "$output" != *$'\n'* ]] || return 125
	printf -v "$destination" '%s' "$output"
}

title_exterior_parse_process_snapshot() {
	local snapshot="$1"
	[[ "$snapshot" =~ ^([1-9][0-9]*)\|([^|[:space:]]+)\|([^|]+)\|([1-9][0-9]*)\|([1-9][0-9]*)\|([1-9][0-9]*)\|(.+)$ ]] || return 1
	TITLE_EXTERIOR_OBSERVED_PID="${BASH_REMATCH[1]}"
	TITLE_EXTERIOR_OBSERVED_STATE="${BASH_REMATCH[2]}"
	TITLE_EXTERIOR_OBSERVED_START="${BASH_REMATCH[3]}"
	TITLE_EXTERIOR_OBSERVED_PPID="${BASH_REMATCH[4]}"
	TITLE_EXTERIOR_OBSERVED_PGID="${BASH_REMATCH[5]}"
	TITLE_EXTERIOR_OBSERVED_SID="${BASH_REMATCH[6]}"
	TITLE_EXTERIOR_OBSERVED_COMMAND="${BASH_REMATCH[7]}"
}

title_exterior_process_identity_matches() {
	local pid="$1" expected="$2" observed
	title_exterior_parse_expected_process_identity "$pid" "$expected" || return 1
	[[ "$expected" == "$pid|"* ]] || return 1
	title_exterior_capture_process_identity_into observed "$pid" || return 1
	[[ "$observed" == "$expected" ]]
}

title_exterior_classify_process() {
	local pid="$1" expected="$2" first_kill0=1 snapshot=""
	TITLE_EXTERIOR_PROCESS_CLASS="unknown"
	if ! title_exterior_parse_expected_process_identity "$pid" "$expected"; then
		TITLE_EXTERIOR_PROCESS_CLASS="mismatch"
		return 0
	fi
	if ! kill -0 "$pid" 2>/dev/null; then
		first_kill0=0
	fi
	if title_exterior_capture_process_snapshot_into snapshot "$pid"; then
		if ! title_exterior_parse_process_snapshot "$snapshot"; then
			TITLE_EXTERIOR_PROCESS_CLASS="mismatch"
			return 0
		fi
		if [[ "$TITLE_EXTERIOR_OBSERVED_PID" != "$pid" \
			|| "$TITLE_EXTERIOR_OBSERVED_PPID" != "$TITLE_EXTERIOR_EXPECTED_PPID" \
			|| "$TITLE_EXTERIOR_OBSERVED_PGID" != "$TITLE_EXTERIOR_EXPECTED_PGID" \
			|| "$TITLE_EXTERIOR_OBSERVED_SID" != "$TITLE_EXTERIOR_EXPECTED_SID" \
			|| "$TITLE_EXTERIOR_OBSERVED_START" != "$TITLE_EXTERIOR_EXPECTED_START" \
			|| "$TITLE_EXTERIOR_OBSERVED_COMMAND" != "$TITLE_EXTERIOR_EXPECTED_COMMAND" ]]; then
			TITLE_EXTERIOR_PROCESS_CLASS="mismatch"
			return 0
		fi
		if [[ "$TITLE_EXTERIOR_OBSERVED_STATE" == Z* ]]; then
			TITLE_EXTERIOR_PROCESS_CLASS="zombie"
		elif [[ "$first_kill0" == "1" ]] && kill -0 "$pid" 2>/dev/null; then
			TITLE_EXTERIOR_PROCESS_CLASS="live"
		fi
		return 0
	fi
	if [[ "$first_kill0" == "0" ]] && ! kill -0 "$pid" 2>/dev/null; then
		TITLE_EXTERIOR_PROCESS_CLASS="gone"
	fi
}

title_exterior_signal_owned() {
	local pid="$1" expected="$2" signal_name="$3"
	title_exterior_process_identity_matches "$pid" "$expected" || return 125
	kill "-$signal_name" "$pid" 2>/dev/null
}

title_exterior_finalize_waited_child() {
	local pid="$1" expected="$2"
	if [[ "${TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_SUPERVISOR_PID:-}" == "$pid" ]]; then
		[[ -z "${TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_SUPERVISOR_IDENTITY:-}" \
			|| "$expected" == "$TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_SUPERVISOR_IDENTITY" ]] || return 125
		TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_SUPERVISOR_PID=""
		TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_SUPERVISOR_IDENTITY=""
		TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_SUPERVISOR_STATE=""
		TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_SUPERVISOR_ACKNOWLEDGED=0
	fi
}

title_exterior_wait_direct_child_once() {
	local pid="$1" expected="${2:-}" wait_status retry_interrupted=0
	[[ "$pid" =~ ^[1-9][0-9]*$ ]] || return 125
	if [[ "${TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_SUPERVISOR_PID:-}" == "$pid" ]]; then
		[[ "$TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_SUPERVISOR_WAIT_CONSUMED" == "0" ]] || return 125
		[[ "$TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_SUPERVISOR_WAIT_STATE" == "pending" \
			|| "$TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_SUPERVISOR_WAIT_STATE" == "in_progress" ]] || return 125
		[[ "$TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_SUPERVISOR_STATE" == "pid" \
			|| "$TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_SUPERVISOR_STATE" == "complete" ]] || return 125
		TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_SUPERVISOR_WAIT_STATE="in_progress"
	fi
	while :; do
		if wait "$pid" 2>/dev/null; then
			wait_status=0
		else
			wait_status=$?
		fi
		retry_interrupted=0
		case "$wait_status" in
			129|130|143)
				if [[ "$title_exterior_barrier_marker_deferred_signal_status" == "$wait_status" ]] \
					&& kill -0 "$pid" 2>/dev/null; then
					if [[ -n "$expected" ]]; then
						title_exterior_classify_process "$pid" "$expected"
						[[ "$TITLE_EXTERIOR_PROCESS_CLASS" == "live" \
							|| "$TITLE_EXTERIOR_PROCESS_CLASS" == "zombie" ]] || return 125
					else
						[[ "$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')" == "$$" ]] || return 125
					fi
					retry_interrupted=1
				fi
				;;
		esac
		[[ "$retry_interrupted" == "1" ]] || break
	done
	[[ "$wait_status" != "127" ]] || return 125
	if [[ "${TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_SUPERVISOR_PID:-}" == "$pid" ]]; then
		TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_SUPERVISOR_WAIT_STATE="completed"
		TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_SUPERVISOR_WAIT_RESULT="$wait_status"
		TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_SUPERVISOR_WAIT_CONSUMED=1
	fi
	TITLE_EXTERIOR_WAIT_STATUS="$wait_status"
	title_exterior_finalize_waited_child "$pid" "$expected" || return 125
	title_exterior_drain_deferred_signal_if_ready
}

title_exterior_wait_bounded() {
	local pid="$1" expected="$2" wait_try
	TITLE_EXTERIOR_WAIT_STATUS=125
	[[ "$expected" == "$pid|"* ]] || return 0
	for wait_try in $(seq 1 250); do
		title_exterior_classify_process "$pid" "$expected"
		case "$TITLE_EXTERIOR_PROCESS_CLASS" in
			gone|zombie)
				title_exterior_wait_direct_child_once "$pid" "$expected" || return 125
				return 0
				;;
			mismatch) return 0 ;;
			unknown) ;;
		esac
		sleep 0.01
	done
	[[ "$TITLE_EXTERIOR_PROCESS_CLASS" == "live" ]] || return 0
	if ! title_exterior_signal_owned "$pid" "$expected" TERM; then
		return 0
	fi
	for wait_try in $(seq 1 100); do
		title_exterior_classify_process "$pid" "$expected"
		case "$TITLE_EXTERIOR_PROCESS_CLASS" in
			gone|zombie)
				title_exterior_wait_direct_child_once "$pid" "$expected" || return 125
				return 0
				;;
			mismatch) return 0 ;;
			unknown) ;;
		esac
		sleep 0.01
	done
	[[ "$TITLE_EXTERIOR_PROCESS_CLASS" == "live" ]] || return 0
	if ! title_exterior_signal_owned "$pid" "$expected" KILL; then
		return 0
	fi
	for wait_try in $(seq 1 100); do
		title_exterior_classify_process "$pid" "$expected"
		case "$TITLE_EXTERIOR_PROCESS_CLASS" in
			gone|zombie)
				title_exterior_wait_direct_child_once "$pid" "$expected" || return 125
				return 0
				;;
			mismatch) return 0 ;;
			unknown) ;;
		esac
		sleep 0.01
	done
}

title_exterior_reap_direct_child_capability() {
	local pid="$1" parent state wait_try
	[[ "$pid" =~ ^[1-9][0-9]*$ ]] || return 125
	if [[ "${TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_SUPERVISOR_PID:-}" == "$pid" ]]; then
		[[ "$TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_SUPERVISOR_STATE" == "pid" \
			&& -z "$TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_SUPERVISOR_IDENTITY" \
			&& "$TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_SUPERVISOR_WAIT_CONSUMED" == "0" \
			&& "$TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_SUPERVISOR_WAIT_STATE" == "pending" ]] || return 125
	fi
	if kill -0 "$pid" 2>/dev/null; then
		parent="$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')"
		state="$(ps -o state= -p "$pid" 2>/dev/null | tr -d ' ')"
		[[ "$parent" == "$$" && -n "$state" ]] || return 125
		if [[ "$state" != Z* ]]; then
			kill -TERM "$pid" 2>/dev/null || return 125
		fi
		for wait_try in $(seq 1 100); do
			if ! kill -0 "$pid" 2>/dev/null; then
				break
			fi
			parent="$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')"
			state="$(ps -o state= -p "$pid" 2>/dev/null | tr -d ' ')"
			[[ "$parent" == "$$" && -n "$state" ]] || return 125
			[[ "$state" != Z* ]] || break
			sleep 0.01
		done
		if kill -0 "$pid" 2>/dev/null; then
			parent="$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')"
			state="$(ps -o state= -p "$pid" 2>/dev/null | tr -d ' ')"
			[[ "$parent" == "$$" && -n "$state" ]] || return 125
			if [[ "$state" != Z* ]]; then
				kill -KILL "$pid" 2>/dev/null || return 125
				for wait_try in $(seq 1 100); do
					if ! kill -0 "$pid" 2>/dev/null; then
						break
					fi
					state="$(ps -o state= -p "$pid" 2>/dev/null | tr -d ' ')"
					[[ -n "$state" ]] || break
					[[ "$state" != Z* ]] || break
					sleep 0.01
				done
			fi
		fi
	fi
	if kill -0 "$pid" 2>/dev/null; then
		state="$(ps -o state= -p "$pid" 2>/dev/null | tr -d ' ')"
		[[ "$state" == Z* ]] || return 125
	fi
	title_exterior_wait_direct_child_once "$pid" ""
}

title_exterior_pending_supervisor_ledger_clear() {
	[[ -z "$TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_SUPERVISOR_PID" \
		&& -z "$TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_SUPERVISOR_IDENTITY" \
		&& -z "$TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_SUPERVISOR_STATE" ]]
}

title_exterior_cleanup_pending_supervisor_authority() {
	local pid="$TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_SUPERVISOR_PID"
	[[ -n "$pid" ]] || {
		title_exterior_pending_supervisor_ledger_clear
		return $?
	}
	case "$TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_SUPERVISOR_STATE" in
		pid)
			[[ -z "$TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_SUPERVISOR_IDENTITY" ]] || return 125
			title_exterior_reap_direct_child_capability "$pid" || return 125
			;;
		complete)
			[[ "$TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_SUPERVISOR_IDENTITY" == "$pid|"* ]] || return 125
			title_exterior_signal_owned "$pid" "$TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_SUPERVISOR_IDENTITY" TERM || true
			title_exterior_wait_bounded "$pid" "$TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_SUPERVISOR_IDENTITY"
			[[ "$TITLE_EXTERIOR_WAIT_STATUS" != "125" ]] || return 125
			;;
		*) return 125 ;;
	esac
	title_exterior_pending_supervisor_ledger_clear
}

title_exterior_create_ack_sidecar_into() {
	local destination="$1" ack_path="$2" nonce="$3" binding_inode="$4" root_binding="${5:-}" output ack_base
	[[ "$destination" =~ ^[a-zA-Z_][a-zA-Z0-9_]*$ ]] || return 125
	ack_base="$(basename "$ack_path")"
	[[ "$ack_base" =~ ^[A-Za-z0-9._-]+$ ]] || return 125
	[[ "$nonce" =~ ^[0-9a-f]{32}$ && "$binding_inode" =~ ^[0-9]+:[0-9]+$ ]] || return 125
	[[ -z "$root_binding" || "$root_binding" =~ ^[0-9]+:[0-9]+$ ]] || return 125
	[[ ! -e "$ack_path" && ! -L "$ack_path" ]] || return 125
	output="$(python3 - "$ack_path" "$binding_inode" "$(id -u)" "$root_binding" 3< <(printf '%s\n' "$nonce") <<'PY'
import os
import re
import stat
import sys
from pathlib import Path

path = Path(sys.argv[1])
binding = sys.argv[2]
uid = int(sys.argv[3])
root_binding = sys.argv[4]
nonce = os.read(3, 128).decode("ascii").strip()
os.close(3)
nofollow = getattr(os, "O_NOFOLLOW", 0)
nonblock = getattr(os, "O_NONBLOCK", 0)
cloexec = getattr(os, "O_CLOEXEC", 0)
directory_flag = getattr(os, "O_DIRECTORY", 0)
if (not re.fullmatch(r"[A-Za-z0-9._-]+", path.name)
        or not re.fullmatch(r"[0-9a-f]{32}", nonce)
        or not re.fullmatch(r"[0-9]+:[0-9]+", binding)
        or (root_binding and not re.fullmatch(r"[0-9]+:[0-9]+", root_binding))):
    raise SystemExit(125)
parent_fd = -1
fd = -1
created = False
payload = f"ACK\t{nonce}\t{binding}" + (f"\t{root_binding}" if root_binding else "")
payload = (payload + "\n").encode("ascii")
try:
    parent_fd = os.open(path.parent, os.O_RDONLY | directory_flag | nofollow | nonblock | cloexec)
    fd = os.open(path.name, os.O_RDWR | os.O_CREAT | os.O_EXCL | nofollow | nonblock | cloexec, 0o600, dir_fd=parent_fd)
    created = True
    written = 0
    while written < len(payload):
        written += os.write(fd, payload[written:])
    os.fsync(fd)
    value = os.fstat(fd)
    path_value = os.stat(path.name, dir_fd=parent_fd, follow_symlinks=False)
    if (not stat.S_ISREG(value.st_mode) or value.st_uid != uid
            or stat.S_IMODE(value.st_mode) != 0o600 or value.st_nlink != 1
            or (value.st_dev, value.st_ino) != (path_value.st_dev, path_value.st_ino)
            or path_value.st_nlink != 1 or os.pread(fd, 4096, 0) != payload):
        raise SystemExit(125)
    os.fsync(parent_fd)
    print(f"{value.st_dev}:{value.st_ino}")
except BaseException:
    if created and fd >= 0 and parent_fd >= 0:
        try:
            value = os.fstat(fd)
            path_value = os.stat(path.name, dir_fd=parent_fd, follow_symlinks=False)
            if ((value.st_dev, value.st_ino) == (path_value.st_dev, path_value.st_ino)
                    and stat.S_ISREG(value.st_mode) and value.st_uid == uid
                    and stat.S_IMODE(value.st_mode) == 0o600 and value.st_nlink == 1
                    and path_value.st_nlink == 1 and os.pread(fd, 4096, 0) == payload):
                os.unlink(path.name, dir_fd=parent_fd)
                os.fsync(parent_fd)
        except OSError:
            pass
    raise
finally:
    if fd >= 0:
        os.close(fd)
    if parent_fd >= 0:
        os.close(parent_fd)
PY
)" || return 125
	[[ "$output" =~ ^[0-9]+:[0-9]+$ ]] || return 125
	printf -v "$destination" '%s' "$output"
}

title_exterior_remove_ack_sidecar() {
	local ack_path="$1" expected_inode="$2" nonce="$3" binding_inode="$4" root_binding="${5:-}"
	[[ "$expected_inode" =~ ^[0-9]+:[0-9]+$ && "$nonce" =~ ^[0-9a-f]{32}$ && "$binding_inode" =~ ^[0-9]+:[0-9]+$ ]] || return 125
	[[ -z "$root_binding" || "$root_binding" =~ ^[0-9]+:[0-9]+$ ]] || return 125
	[[ ! -e "$ack_path" && ! -L "$ack_path" ]] && return 0
python3 - "$ack_path" "$expected_inode" "$nonce" "$binding_inode" "$(id -u)" "$root_binding" <<'PY'
import os
import re
import stat
import sys
from pathlib import Path

path = Path(sys.argv[1])
expected = tuple(int(part) for part in sys.argv[2].split(":", 1))
nonce = sys.argv[3]
binding = sys.argv[4]
uid = int(sys.argv[5])
root_binding = sys.argv[6]
nofollow = getattr(os, "O_NOFOLLOW", 0)
nonblock = getattr(os, "O_NONBLOCK", 0)
cloexec = getattr(os, "O_CLOEXEC", 0)
directory_flag = getattr(os, "O_DIRECTORY", 0)
parent_fd = -1
fd = -1
try:
    parent_fd = os.open(path.parent, os.O_RDONLY | directory_flag | nofollow | nonblock | cloexec)
    fd = os.open(path.name, os.O_RDONLY | nofollow | nonblock | cloexec, dir_fd=parent_fd)
    value = os.fstat(fd)
    path_value = os.stat(path.name, dir_fd=parent_fd, follow_symlinks=False)
    payload = (f"ACK\t{nonce}\t{binding}" + (f"\t{root_binding}" if root_binding else "") + "\n").encode("ascii")
    if ((value.st_dev, value.st_ino) != expected
            or (path_value.st_dev, path_value.st_ino) != expected
            or not stat.S_ISREG(value.st_mode) or value.st_uid != uid
            or stat.S_IMODE(value.st_mode) != 0o600 or value.st_nlink != 1
            or path_value.st_nlink != 1 or os.pread(fd, 4096, 0) != payload):
        raise SystemExit(125)
    os.unlink(path.name, dir_fd=parent_fd)
    os.fsync(parent_fd)
except FileNotFoundError:
    pass
finally:
    if fd >= 0:
        os.close(fd)
    if parent_fd >= 0:
        os.close(parent_fd)
PY
}

title_exterior_remove_durable_anchor() {
	local anchor="$1" expected_inode="$2" record="$3"
	[[ -n "$anchor" && "$expected_inode" =~ ^[0-9]+:[0-9]+$ ]] || return 125
	python3 - "$anchor" "$expected_inode" "$record" "$(id -u)" <<'PY'
import os
import stat
import sys
from pathlib import Path

path = Path(sys.argv[1])
expected = tuple(int(part) for part in sys.argv[2].split(":", 1))
record = sys.argv[3]
uid = int(sys.argv[4])
parent_fd = os.open(path.parent, os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_CLOEXEC", 0))
fd = -1
try:
    fd = os.open(path.name, os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_CLOEXEC", 0), dir_fd=parent_fd)
    value = os.fstat(fd)
    path_value = os.stat(path.name, dir_fd=parent_fd, follow_symlinks=False)
    if ((value.st_dev, value.st_ino) != expected or (path_value.st_dev, path_value.st_ino) != expected
            or not stat.S_ISREG(value.st_mode) or value.st_uid != uid or stat.S_IMODE(value.st_mode) != 0o600
            or value.st_nlink != 1 or path_value.st_nlink != 1
            or os.pread(fd, 4096, 0).decode("ascii").rstrip("\n") != record):
        raise SystemExit(125)
    os.unlink(path.name, dir_fd=parent_fd)
    os.fsync(parent_fd)
finally:
    if fd >= 0:
        os.close(fd)
    os.close(parent_fd)
PY
}

title_exterior_cleanup_durable_anchor_on_failure() {
	local anchor="$1" record="$2"
	python3 - "$anchor" "$record" "$(id -u)" <<'PY'
import os
import stat
import sys
from pathlib import Path

path = Path(sys.argv[1])
record = sys.argv[2]
uid = int(sys.argv[3])
nofollow = getattr(os, "O_NOFOLLOW", 0)
nonblock = getattr(os, "O_NONBLOCK", 0)
cloexec = getattr(os, "O_CLOEXEC", 0)
directory_flag = getattr(os, "O_DIRECTORY", 0)
parent_fd = -1
fd = -1
try:
    parent_fd = os.open(path.parent, os.O_RDONLY | directory_flag | nofollow | nonblock | cloexec)
    try:
        fd = os.open(path.name, os.O_RDONLY | nofollow | nonblock | cloexec, dir_fd=parent_fd)
    except FileNotFoundError:
        raise SystemExit(0)
    value = os.fstat(fd)
    path_value = os.stat(path.name, dir_fd=parent_fd, follow_symlinks=False)
    if (not stat.S_ISREG(value.st_mode) or value.st_uid != uid
            or stat.S_IMODE(value.st_mode) != 0o600 or value.st_nlink != 1
            or path_value.st_nlink != 1
            or (value.st_dev, value.st_ino) != (path_value.st_dev, path_value.st_ino)
            or os.pread(fd, 4096, 0).decode("ascii").rstrip("\n") != record):
        raise SystemExit(125)
    os.unlink(path.name, dir_fd=parent_fd)
    os.fsync(parent_fd)
finally:
    if fd >= 0:
        os.close(fd)
    if parent_fd >= 0:
        os.close(parent_fd)
PY
}

title_exterior_barrier_marker_inode=""
title_exterior_barrier_marker_owner=""
title_exterior_barrier_marker_content=""
title_exterior_barrier_marker_pending=0
title_exterior_barrier_marker_path=""
title_exterior_barrier_marker_tmp=""
title_exterior_barrier_marker_anchor=""
title_exterior_barrier_marker_anchor_inode=""
title_exterior_barrier_marker_nonce=""
title_exterior_barrier_marker_retired=0
title_exterior_barrier_marker_keep=0
title_exterior_barrier_marker_hook_owned=0
title_exterior_barrier_marker_hook_path=""
title_exterior_barrier_marker_hook_tmp=""
title_exterior_barrier_marker_hook_anchor=""
title_exterior_barrier_marker_hook_anchor_inode=""
title_exterior_barrier_marker_hook_nonce=""
title_exterior_barrier_marker_hook_inode=""
title_exterior_barrier_marker_hook_owner=""
title_exterior_barrier_marker_hook_content=""
title_exterior_barrier_marker_generic_clear_depth=0
title_exterior_barrier_marker_hook_clear_depth=0
title_exterior_barrier_marker_generic_cleanup_deferred=0
title_exterior_barrier_marker_hook_cleanup_deferred=0
title_exterior_barrier_marker_cleanup_draining=0
title_exterior_barrier_marker_deferred_signal_status=""
title_exterior_barrier_marker_signal_draining=0

title_exterior_begin_supervisor_publication() {
	TITLE_EXTERIOR_EVIDENCE_LOCK_SUPERVISOR_PUBLICATION_DEPTH=$((TITLE_EXTERIOR_EVIDENCE_LOCK_SUPERVISOR_PUBLICATION_DEPTH + 1))
}

title_exterior_finish_supervisor_publication() {
	[[ "$TITLE_EXTERIOR_EVIDENCE_LOCK_SUPERVISOR_PUBLICATION_DEPTH" -gt 0 ]] || return 125
	TITLE_EXTERIOR_EVIDENCE_LOCK_SUPERVISOR_PUBLICATION_DEPTH=$((TITLE_EXTERIOR_EVIDENCE_LOCK_SUPERVISOR_PUBLICATION_DEPTH - 1))
	title_exterior_drain_deferred_signal_if_ready
}

title_exterior_record_deferred_signal() {
	local signal_status="$1"
	[[ "$signal_status" =~ ^[0-9]+$ && "$signal_status" -gt 0 ]] || return 125
	if [[ -z "$title_exterior_barrier_marker_deferred_signal_status" ]]; then
		title_exterior_barrier_marker_deferred_signal_status="$signal_status"
	fi
}

title_exterior_signal_delivery_is_deferred() {
	[[ "$title_exterior_barrier_marker_generic_clear_depth" != "0" \
		|| "$title_exterior_barrier_marker_hook_clear_depth" != "0" \
		|| "$title_exterior_barrier_marker_cleanup_draining" != "0" \
		|| "$title_exterior_barrier_marker_signal_draining" != "0" \
		|| "${TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_SUPERVISOR_WAIT_STATE:-pending}" == "in_progress" \
		|| "${active_stage_wait_state:-pending}" == "in_progress" \
		|| "$TITLE_EXTERIOR_EVIDENCE_LOCK_SUPERVISOR_PUBLICATION_DEPTH" != "0" ]]
}

title_exterior_drain_deferred_signal_if_ready() {
	local signal_status cleanup_status=0
	[[ -n "$title_exterior_barrier_marker_deferred_signal_status" ]] || return 0
	title_exterior_signal_delivery_is_deferred && return 0
	[[ "$(type -t title_exterior_deliver_deferred_signal 2>/dev/null || true)" == "function" ]] || return 0
	if [[ "$(type -t title_exterior_deferred_signal_delivery_permitted 2>/dev/null || true)" == "function" ]] \
		&& ! title_exterior_deferred_signal_delivery_permitted; then
		return 0
	fi
	title_exterior_barrier_marker_signal_draining=1
	title_exterior_cleanup_pending_supervisor_authority || cleanup_status=125
	if [[ "$cleanup_status" == "0" ]]; then
		title_exterior_cleanup_barrier_marker_authority || cleanup_status=125
	fi
	if [[ "$cleanup_status" == "0" ]]; then
		title_exterior_pending_supervisor_ledger_clear || cleanup_status=125
		title_exterior_barrier_marker_ledgers_clear || cleanup_status=125
	fi
	signal_status="$title_exterior_barrier_marker_deferred_signal_status"
	title_exterior_barrier_marker_signal_draining=0
	[[ "$cleanup_status" == "0" ]] || return 125
	title_exterior_barrier_marker_deferred_signal_status=""
	title_exterior_deliver_deferred_signal "$signal_status"
}

title_exterior_begin_barrier_marker_clear() {
	local kind="$1"
	case "$kind" in
		generic) title_exterior_barrier_marker_generic_clear_depth=$((title_exterior_barrier_marker_generic_clear_depth + 1)) ;;
		hook) title_exterior_barrier_marker_hook_clear_depth=$((title_exterior_barrier_marker_hook_clear_depth + 1)) ;;
		*) return 125 ;;
	esac
}

title_exterior_finish_barrier_marker_clear() {
	local kind="$1"
	case "$kind" in
		generic)
			[[ "$title_exterior_barrier_marker_generic_clear_depth" -gt 0 ]] || return 125
			title_exterior_barrier_marker_generic_clear_depth=$((title_exterior_barrier_marker_generic_clear_depth - 1))
			;;
		hook)
			[[ "$title_exterior_barrier_marker_hook_clear_depth" -gt 0 ]] || return 125
			title_exterior_barrier_marker_hook_clear_depth=$((title_exterior_barrier_marker_hook_clear_depth - 1))
			;;
		*) return 125 ;;
	esac
	if [[ "$title_exterior_barrier_marker_generic_clear_depth" == "0" \
		&& "$title_exterior_barrier_marker_hook_clear_depth" == "0" \
		&& "$title_exterior_barrier_marker_cleanup_draining" == "0" \
		&& ( "$title_exterior_barrier_marker_generic_cleanup_deferred" == "1" \
			|| "$title_exterior_barrier_marker_hook_cleanup_deferred" == "1" ) ]]; then
		local deferred_rc=0
		title_exterior_barrier_marker_cleanup_draining=1
		title_exterior_barrier_marker_generic_cleanup_deferred=0
		title_exterior_barrier_marker_hook_cleanup_deferred=0
		title_exterior_cleanup_barrier_marker_authority || deferred_rc=$?
		title_exterior_barrier_marker_cleanup_draining=0
		if [[ "$deferred_rc" != "0" ]]; then
			title_exterior_barrier_marker_generic_cleanup_deferred=1
			title_exterior_barrier_marker_hook_cleanup_deferred=1
			return 125
		fi
	fi
	title_exterior_drain_deferred_signal_if_ready
}

title_exterior_clear_barrier_marker_ledger() {
	local outer=0
	[[ "$title_exterior_barrier_marker_generic_clear_depth" == "0" ]] && outer=1
	title_exterior_begin_barrier_marker_clear generic || return 125
	if [[ "$outer" == "1" ]]; then
		title_exterior_barrier_marker_pending=0
		title_exterior_barrier_marker_path=""
		title_exterior_barrier_marker_tmp=""
		title_exterior_barrier_marker_anchor=""
		title_exterior_barrier_marker_anchor_inode=""
		title_exterior_barrier_marker_nonce=""
		title_exterior_barrier_marker_retired=0
		title_exterior_barrier_marker_keep=0
		title_exterior_barrier_marker_inode=""
		title_exterior_barrier_marker_owner=""
		title_exterior_barrier_marker_content=""
	fi
	title_exterior_finish_barrier_marker_clear generic || return 125
}

title_exterior_clear_barrier_marker_hook_ledger() {
	local outer=0
	[[ "$title_exterior_barrier_marker_hook_clear_depth" == "0" ]] && outer=1
	title_exterior_begin_barrier_marker_clear hook || return 125
	if [[ "$outer" == "1" ]]; then
		title_exterior_barrier_marker_hook_owned=0
		title_exterior_barrier_marker_hook_path=""
		title_exterior_barrier_marker_hook_tmp=""
		title_exterior_barrier_marker_hook_anchor=""
		title_exterior_barrier_marker_hook_anchor_inode=""
		title_exterior_barrier_marker_hook_nonce=""
		title_exterior_barrier_marker_hook_inode=""
		title_exterior_barrier_marker_hook_owner=""
		title_exterior_barrier_marker_hook_content=""
	fi
	title_exterior_finish_barrier_marker_clear hook || return 125
}

title_exterior_copy_barrier_marker_to_hook_ledger() {
	[[ "$title_exterior_barrier_marker_hook_owned" == "0" ]] || return 125
	[[ "$title_exterior_barrier_marker_pending" == "1" \
		&& "$title_exterior_barrier_marker_retired" == "0" \
		&& "$title_exterior_barrier_marker_keep" == "0" \
		&& -n "$title_exterior_barrier_marker_path" \
		&& -n "$title_exterior_barrier_marker_tmp" \
		&& -n "$title_exterior_barrier_marker_anchor" \
		&& "$title_exterior_barrier_marker_anchor_inode" =~ ^[0-9]+:[0-9]+$ \
		&& "$title_exterior_barrier_marker_nonce" =~ ^[0-9a-f]{32}$ \
		&& "$title_exterior_barrier_marker_inode" =~ ^[0-9]+:[0-9]+$ \
		&& -n "$title_exterior_barrier_marker_owner" \
		&& -n "$title_exterior_barrier_marker_content" ]] || return 125
	title_exterior_barrier_marker_hook_owned=2
	printf -v title_exterior_barrier_marker_hook_path '%s' "$title_exterior_barrier_marker_path"
	printf -v title_exterior_barrier_marker_hook_tmp '%s' "$title_exterior_barrier_marker_tmp"
	printf -v title_exterior_barrier_marker_hook_anchor '%s' "$title_exterior_barrier_marker_anchor"
	printf -v title_exterior_barrier_marker_hook_anchor_inode '%s' "$title_exterior_barrier_marker_anchor_inode"
	printf -v title_exterior_barrier_marker_hook_nonce '%s' "$title_exterior_barrier_marker_nonce"
	printf -v title_exterior_barrier_marker_hook_inode '%s' "$title_exterior_barrier_marker_inode"
	printf -v title_exterior_barrier_marker_hook_owner '%s' "$title_exterior_barrier_marker_owner"
	printf -v title_exterior_barrier_marker_hook_content '%s' "$title_exterior_barrier_marker_content"
	title_exterior_wait_barrier_creation_gate TSURI_TITLE_EXTERIOR_BARRIER_AFTER_COPY_GATE || return 125
	title_exterior_barrier_marker_hook_owned=1
}

title_exterior_remove_pending_barrier_path() {
	local marker="$1" expected_uid="$2" helper_path
	helper_path="$TITLE_EXTERIOR_EVIDENCE_LOCK_HELPER_DIR/title_exterior_atomic_publish.py"
	[[ -n "$marker" ]] || return 0
	[[ -e "$marker" && ! -L "$marker" ]] || return 125
	python3 - "$helper_path" "$marker" "$expected_uid" <<'PY'
import importlib.util
import os
import pathlib
import stat
import sys

helper_path, marker_name, expected_uid = sys.argv[1:]
expected_uid = int(expected_uid)
marker = pathlib.Path(marker_name)
nofollow = getattr(os, "O_NOFOLLOW", 0)
directory_flag = getattr(os, "O_DIRECTORY", 0)
parent_fd = -1
marker_fd = -1
try:
    parent_fd = os.open(marker.parent, os.O_RDONLY | directory_flag | nofollow | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_CLOEXEC", 0))
    marker_fd = os.open(marker.name, os.O_RDONLY | nofollow | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_CLOEXEC", 0), dir_fd=parent_fd)
    fd_stat = os.fstat(marker_fd)
    path_stat = os.stat(marker.name, dir_fd=parent_fd, follow_symlinks=False)
    if (
        not stat.S_ISREG(fd_stat.st_mode)
        or fd_stat.st_uid != expected_uid
        or stat.S_IMODE(fd_stat.st_mode) != 0o600
        or fd_stat.st_nlink < 1
        or path_stat.st_nlink < 1
        or (fd_stat.st_dev, fd_stat.st_ino) != (path_stat.st_dev, path_stat.st_ino)
    ):
        raise RuntimeError("pending barrier entry identity is not owned")
    content = bytearray()
    while True:
        chunk = os.read(marker_fd, 65536)
        if not chunk:
            break
        content.extend(chunk)
    identity = f"{fd_stat.st_dev}:{fd_stat.st_ino}"
finally:
    if marker_fd >= 0:
        os.close(marker_fd)
    if parent_fd >= 0:
        os.close(parent_fd)
if not marker.exists() and not marker.is_symlink():
    raise SystemExit(0)
spec = importlib.util.spec_from_file_location("title_exterior_atomic_publish", helper_path)
module = importlib.util.module_from_spec(spec)
assert spec.loader is not None
spec.loader.exec_module(module)
module.safe_remove_marker(marker, identity, expected_uid, bytes(content))
PY
}

title_exterior_cleanup_pending_barrier_marker() {
	local expected_uid
	[[ "$title_exterior_barrier_marker_pending" == "1" ]] || return 0
	expected_uid="$(id -u)"
	if [[ "$title_exterior_barrier_marker_retired" == "1" ]]; then
		if [[ -L "$title_exterior_barrier_marker_path" ]]; then
			return 125
		fi
		if [[ -e "$title_exterior_barrier_marker_path" ]]; then
			title_exterior_remove_barrier_marker "$title_exterior_barrier_marker_path" || return 125
		fi
		title_exterior_clear_barrier_marker_ledger || return 125
		return 0
	fi
	if [[ -n "$title_exterior_barrier_marker_anchor" ]]; then
		if [[ -z "$title_exterior_barrier_marker_anchor_inode" ]]; then
			if [[ -e "$title_exterior_barrier_marker_path" || -L "$title_exterior_barrier_marker_path" || -e "$title_exterior_barrier_marker_tmp" || -L "$title_exterior_barrier_marker_tmp" ]]; then
				return 125
			fi
			[[ "$title_exterior_barrier_marker_nonce" =~ ^[0-9a-f]{32}$ ]] || return 125
			[[ "$title_exterior_barrier_marker_tmp" == "" || "$(basename "$title_exterior_barrier_marker_tmp")" =~ ^[A-Za-z0-9._-]+$ ]] || return 125
			[[ ! -L "$title_exterior_barrier_marker_anchor" ]] || return 125
			local pending_record
			printf -v pending_record 'PENDING\t%s\t%s' "$title_exterior_barrier_marker_nonce" "$(basename "$title_exterior_barrier_marker_tmp")"
			if title_exterior_cleanup_durable_anchor_on_failure "$title_exterior_barrier_marker_anchor" "$pending_record"; then
			title_exterior_clear_barrier_marker_ledger || return 125
				return 0
			fi
			return 125
		fi
		if [[ ! "$title_exterior_barrier_marker_anchor_inode" =~ ^[0-9]+:[0-9]+$ ]]; then
			return 125
		fi
		if [[ ! -e "$title_exterior_barrier_marker_anchor" && ! -L "$title_exterior_barrier_marker_anchor" ]]; then
			# The anchor can disappear just before the helper publishes retired=1.
			# Only the already-bound marker nlink=1 may be completed here; an
			# unbound temp or any replacement is retained and fails closed.
			if [[ -n "$title_exterior_barrier_marker_tmp" && ( -e "$title_exterior_barrier_marker_tmp" || -L "$title_exterior_barrier_marker_tmp" ) ]]; then
				return 125
			fi
			if [[ -e "$title_exterior_barrier_marker_path" && ! -L "$title_exterior_barrier_marker_path" ]]; then
				title_exterior_remove_barrier_marker "$title_exterior_barrier_marker_path" || return 125
			elif [[ -L "$title_exterior_barrier_marker_path" ]]; then
				return 125
			fi
			title_exterior_clear_barrier_marker_ledger || return 125
			return 0
		fi
		if ! title_exterior_remove_barrier_entries_from_anchor \
			"$title_exterior_barrier_marker_anchor" "$title_exterior_barrier_marker_anchor_inode" \
			"$title_exterior_barrier_marker_nonce" "$title_exterior_barrier_marker_tmp" "$title_exterior_barrier_marker_path" "$expected_uid" "$title_exterior_barrier_marker_content" 0; then
			return 125
		fi
				title_exterior_clear_barrier_marker_ledger || return 125
		return 0
	fi
	if [[ -n "$title_exterior_barrier_marker_anchor_inode" || -n "$title_exterior_barrier_marker_anchor" ]]; then
		return 125
	fi
	if [[ -e "$title_exterior_barrier_marker_path" || -L "$title_exterior_barrier_marker_path" || -e "$title_exterior_barrier_marker_tmp" || -L "$title_exterior_barrier_marker_tmp" ]]; then
		return 125
	fi
	# A pending ledger with no anchor identity and no side effect is safe to
	# retire: there is no pathname-derived object to adopt or remove.
			title_exterior_clear_barrier_marker_ledger || return 125
	return 0
}

title_exterior_generic_barrier_marker_ledger_clear() {
	[[ "$title_exterior_barrier_marker_pending" == "0" \
		&& "$title_exterior_barrier_marker_retired" == "0" \
		&& "$title_exterior_barrier_marker_keep" == "0" \
		&& -z "$title_exterior_barrier_marker_path" \
		&& -z "$title_exterior_barrier_marker_tmp" \
		&& -z "$title_exterior_barrier_marker_anchor" \
		&& -z "$title_exterior_barrier_marker_anchor_inode" \
		&& -z "$title_exterior_barrier_marker_nonce" \
		&& -z "$title_exterior_barrier_marker_inode" \
		&& -z "$title_exterior_barrier_marker_owner" \
		&& -z "$title_exterior_barrier_marker_content" ]]
}

title_exterior_barrier_marker_ledgers_clear() {
	[[ "$title_exterior_barrier_marker_generic_clear_depth" == "0" \
		&& "$title_exterior_barrier_marker_hook_clear_depth" == "0" ]] || return 125
	title_exterior_generic_barrier_marker_ledger_clear \
		&& [[ "$title_exterior_barrier_marker_hook_owned" == "0" \
		&& -z "$title_exterior_barrier_marker_hook_path" \
		&& -z "$title_exterior_barrier_marker_hook_tmp" \
		&& -z "$title_exterior_barrier_marker_hook_anchor" \
		&& -z "$title_exterior_barrier_marker_hook_anchor_inode" \
		&& -z "$title_exterior_barrier_marker_hook_nonce" \
		&& -z "$title_exterior_barrier_marker_hook_inode" \
		&& -z "$title_exterior_barrier_marker_hook_owner" \
		&& -z "$title_exterior_barrier_marker_hook_content" ]]
}

# The generic ledger is the first authority during every failure/EXIT path.
# A complete hook tuple is only a second owner after the caller has copied it
# and acknowledged it.  Partial copies and mismatches remain diagnostic and
# fail closed; pathname guesses are never adopted or deleted.
title_exterior_cleanup_barrier_marker_authority_once() {
	local generic_hook_owned=0
	if [[ "$title_exterior_barrier_marker_generic_clear_depth" != "0" \
		|| "$title_exterior_barrier_marker_hook_clear_depth" != "0" ]]; then
		[[ "$title_exterior_barrier_marker_pending" == "1" \
			|| "$title_exterior_barrier_marker_hook_owned" != "0" ]] || return 125
		[[ "$title_exterior_barrier_marker_pending" == "0" \
			|| "$title_exterior_barrier_marker_generic_cleanup_deferred" == "0" ]] && \
			title_exterior_barrier_marker_generic_cleanup_deferred=1
		[[ "$title_exterior_barrier_marker_hook_owned" == "0" \
			|| "$title_exterior_barrier_marker_hook_cleanup_deferred" == "0" ]] && \
			title_exterior_barrier_marker_hook_cleanup_deferred=1
		return 0
	fi
	if [[ "$title_exterior_barrier_marker_hook_owned" == "2" ]]; then
		# The copy is not yet caller-owned.  The generic pending ledger is the
		# only authority and must be retired first; the partial hook tuple is
		# never used as a pathname source.  Only a successful generic retirement
		# permits force-finalizing the in-memory partial copy.
		[[ "$title_exterior_barrier_marker_pending" == "1" ]] || return 125
		title_exterior_cleanup_pending_barrier_marker || return 125
		title_exterior_generic_barrier_marker_ledger_clear || return 125
		title_exterior_clear_barrier_marker_hook_ledger || return 125
		title_exterior_barrier_marker_ledgers_clear || return 125
		return 0
	fi
	if [[ "$title_exterior_barrier_marker_pending" == "1" ]]; then
		if [[ "$title_exterior_barrier_marker_hook_owned" == "1" ]]; then
			[[ "$title_exterior_barrier_marker_hook_path" == "$title_exterior_barrier_marker_path" \
				&& "$title_exterior_barrier_marker_hook_tmp" == "$title_exterior_barrier_marker_tmp" \
				&& "$title_exterior_barrier_marker_hook_anchor" == "$title_exterior_barrier_marker_anchor" \
				&& "$title_exterior_barrier_marker_hook_anchor_inode" == "$title_exterior_barrier_marker_anchor_inode" \
				&& "$title_exterior_barrier_marker_hook_nonce" == "$title_exterior_barrier_marker_nonce" \
				&& "$title_exterior_barrier_marker_hook_inode" == "$title_exterior_barrier_marker_inode" \
				&& "$title_exterior_barrier_marker_hook_owner" == "$title_exterior_barrier_marker_owner" \
				&& "$title_exterior_barrier_marker_hook_content" == "$title_exterior_barrier_marker_content" ]] || return 125
			generic_hook_owned=1
		fi
		title_exterior_cleanup_pending_barrier_marker || return 125
		[[ "$title_exterior_barrier_marker_pending" == "0" ]] || return 125
		if [[ "$generic_hook_owned" == "1" ]]; then
			title_exterior_clear_barrier_marker_hook_ledger || return 125
		fi
	elif [[ "$title_exterior_barrier_marker_hook_owned" == "1" ]]; then
		# ACK has retired the generic lease but deliberately leaves the published
		# marker with the hook owner.  Remove only that exact hook tuple now.
		title_exterior_remove_barrier_marker "$title_exterior_barrier_marker_hook_path" || return 125
	fi
	title_exterior_barrier_marker_ledgers_clear || return 125
	title_exterior_barrier_marker_generic_cleanup_deferred=0
	title_exterior_barrier_marker_hook_cleanup_deferred=0
}

title_exterior_cleanup_barrier_marker_authority() {
	local cleanup_status=0
	if [[ "$title_exterior_barrier_marker_cleanup_draining" != "0" ]]; then
		title_exterior_cleanup_barrier_marker_authority_once
		return $?
	fi
	title_exterior_barrier_marker_cleanup_draining=1
	title_exterior_cleanup_pending_supervisor_authority || cleanup_status=125
	if [[ "$cleanup_status" == "0" ]]; then
		title_exterior_cleanup_barrier_marker_authority_once || cleanup_status=125
	fi
	title_exterior_barrier_marker_cleanup_draining=0
	if [[ "$cleanup_status" == "0" ]]; then
		title_exterior_drain_deferred_signal_if_ready || cleanup_status=125
	fi
	return "$cleanup_status"
}

title_exterior_remove_barrier_entries_from_anchor() {
	local anchor="$1" anchor_inode="$2" nonce="$3" temp="$4" marker="$5" uid="$6" expected_content="$7" keep_marker="${8:-0}"
	python3 - "$anchor" "$anchor_inode" "$nonce" "$temp" "$marker" "$uid" "$expected_content" "$keep_marker" <<'PY'
import os
import re
import stat
import sys
from pathlib import Path

anchor, expected_anchor, nonce, temp, marker, uid_text, expected_content, keep_marker = sys.argv[1:]
keep_marker = keep_marker == "1"
uid = int(uid_text)
anchor_path = Path(anchor)
if not re.fullmatch(r"[0-9]+:[0-9]+", expected_anchor):
    raise SystemExit(125)
expected_anchor = tuple(int(part) for part in expected_anchor.split(":", 1))
if not re.fullmatch(r"[0-9a-f]{32}", nonce):
    raise SystemExit(125)
if not temp or "/" in Path(temp).name or not re.fullmatch(r"[A-Za-z0-9._-]+", Path(temp).name):
    raise SystemExit(125)
directory_flag = getattr(os, "O_DIRECTORY", 0)
nofollow = getattr(os, "O_NOFOLLOW", 0)
nonblock = getattr(os, "O_NONBLOCK", 0)
cloexec = getattr(os, "O_CLOEXEC", 0)
try:
    parent_fd = os.open(anchor_path.parent, os.O_RDONLY | directory_flag | nofollow | nonblock | cloexec)
except OSError:
    raise SystemExit(125)
anchor_fd = -1

class BarrierStateError(Exception):
    pass

def lstat_entry(name):
    if not name:
        return False
    try:
        os.lstat(name, dir_fd=parent_fd)
        return True
    except FileNotFoundError:
        return False

def read_entry(name, identity, expected_nlink, content):
    if not name:
        return None
    fd = -1
    try:
        try:
            fd = os.open(name, os.O_RDONLY | nofollow | nonblock | cloexec, dir_fd=parent_fd)
        except FileNotFoundError:
            return None
        value = os.fstat(fd)
        path_value = os.stat(name, dir_fd=parent_fd, follow_symlinks=False)
        actual_identity = (value.st_dev, value.st_ino)
        if (actual_identity != identity or (path_value.st_dev, path_value.st_ino) != identity
                or not stat.S_ISREG(value.st_mode) or value.st_uid != uid
                or stat.S_IMODE(value.st_mode) != 0o600
                or (expected_nlink and value.st_nlink != expected_nlink)
                or (expected_nlink and path_value.st_nlink != expected_nlink)
                or (not expected_nlink and value.st_nlink not in {1, 2})
                or (not expected_nlink and path_value.st_nlink not in {1, 2})
                or os.pread(fd, 4096, 0).decode("ascii").rstrip("\n") != content):
            raise BarrierStateError("barrier entry identity/state mismatch")
        return value
    except (FileNotFoundError, OSError) as exc:
        if isinstance(exc, FileNotFoundError):
            return None
        raise BarrierStateError("barrier entry could not be verified") from exc
    finally:
        if fd >= 0:
            os.close(fd)

def unlink_entry(name, identity, expected_nlink, content):
    if read_entry(name, identity, expected_nlink, content) is None:
        return False
    os.unlink(name, dir_fd=parent_fd)
    os.fsync(parent_fd)
    return True

try:
    try:
        anchor_fd = os.open(anchor_path.name, os.O_RDONLY | nofollow | nonblock | cloexec, dir_fd=parent_fd)
    except FileNotFoundError:
        raise SystemExit(125)
    a = os.fstat(anchor_fd)
    ap = os.stat(anchor_path.name, dir_fd=parent_fd, follow_symlinks=False)
    if ((a.st_dev, a.st_ino) != expected_anchor or (ap.st_dev, ap.st_ino) != expected_anchor
            or not stat.S_ISREG(a.st_mode) or a.st_uid != uid or stat.S_IMODE(a.st_mode) != 0o600
            or a.st_nlink != 1 or ap.st_nlink != 1):
        raise BarrierStateError("barrier anchor identity/mode mismatch")
    anchor_record = os.pread(anchor_fd, 4096, 0).decode("ascii").rstrip("\n")
    fields = anchor_record.split("\t")
    if not fields or fields[1:3] != [nonce, Path(temp).name]:
        raise BarrierStateError("barrier anchor schema mismatch")

    def remove_anchor():
        current = os.fstat(anchor_fd)
        current_path = os.stat(anchor_path.name, dir_fd=parent_fd, follow_symlinks=False)
        if ((current.st_dev, current.st_ino) != expected_anchor
                or (current_path.st_dev, current_path.st_ino) != expected_anchor
                or current.st_nlink != 1 or current_path.st_nlink != 1
                or os.pread(anchor_fd, 4096, 0).decode("ascii").rstrip("\n") != anchor_record):
            raise BarrierStateError("barrier anchor changed before retirement")
        os.unlink(anchor_path.name, dir_fd=parent_fd)
        os.fsync(parent_fd)

    def identity_from_field(value):
        if not re.fullmatch(r"[0-9]+:[0-9]+", value):
            raise BarrierStateError("barrier entry identity schema mismatch")
        return tuple(int(part) for part in value.split(":", 1))

    if fields[0] == "PENDING":
        if len(fields) not in {3, 7}:
            raise BarrierStateError("PENDING anchor schema mismatch")
        if marker and lstat_entry(Path(marker).name):
            raise BarrierStateError("PENDING marker must remain absent")
        if len(fields) == 3:
            if lstat_entry(Path(temp).name):
                raise BarrierStateError("PENDING3 temp identity is not bound")
            remove_anchor()
            raise SystemExit(0)
        expected_entry = identity_from_field(fields[3])
        if fields[4] != expected_content or fields[5] != str(uid) or fields[6] != "1":
            raise BarrierStateError("PENDING7 anchor metadata mismatch")
        temp_info = read_entry(Path(temp).name, expected_entry, 1, expected_content)
        if temp_info is not None:
            unlink_entry(Path(temp).name, expected_entry, 1, expected_content)
        remove_anchor()
        raise SystemExit(0)

    if len(fields) != 7 or fields[0] not in {"READY", "LINKED"}:
        raise BarrierStateError("barrier anchor state/schema mismatch")
    expected_entry = identity_from_field(fields[3])
    expected_state_nlink = "1" if fields[0] == "READY" else "2"
    if (fields[4] != expected_content or fields[5] != str(uid)
            or fields[6] != expected_state_nlink):
        raise BarrierStateError("barrier anchor metadata mismatch")

    marker_name = Path(marker).name if marker else ""
    marker_info = read_entry(marker_name, expected_entry, 0, expected_content) if marker_name and lstat_entry(marker_name) else None
    temp_info = read_entry(Path(temp).name, expected_entry, 0, expected_content)
    if fields[0] == "READY":
        if marker_name and marker_info is not None:
            if temp_info is not None:
                # A link was published before the READY->LINKED anchor update.
                # Both names are the same exact inode and must be retired as a pair.
                if marker_info.st_nlink != 2:
                    raise BarrierStateError("READY marker nlink mismatch")
                unlink_entry(Path(temp).name, expected_entry, 2, expected_content)
                unlink_entry(marker_name, expected_entry, 1, expected_content)
            else:
                # A prior exact pass may already have retired the temp.
                if marker_info.st_nlink != 1:
                    raise BarrierStateError("READY partial marker nlink mismatch")
                unlink_entry(marker_name, expected_entry, 1, expected_content)
        elif temp_info is not None:
            if temp_info.st_nlink != 1:
                raise BarrierStateError("READY temp nlink mismatch")
            unlink_entry(Path(temp).name, expected_entry, 1, expected_content)
        remove_anchor()
        raise SystemExit(0)

    if keep_marker:
        if not marker_name or marker_info is None:
            raise BarrierStateError("normal retirement marker identity is unavailable")
        if temp_info is None:
            if marker_info.st_nlink != 1:
                raise BarrierStateError("normal retirement marker nlink mismatch")
            remove_anchor()
            raise SystemExit(0)
        if temp_info.st_nlink != 2 or marker_info.st_nlink != 2:
            raise BarrierStateError("normal retirement pair nlink mismatch")
        unlink_entry(Path(temp).name, expected_entry, 2, expected_content)
        if read_entry(marker_name, expected_entry, 1, expected_content) is None:
            raise BarrierStateError("normal retirement marker changed")
        remove_anchor()
        raise SystemExit(0)

    if not marker_name:
        # Recovery without a marker path is not allowed: normal retirement
        # must use keep_marker=1 so the published marker is still verified.
        raise BarrierStateError("marker identity is required for recovery")

    if marker_info is None and temp_info is None:
        # Both entries were already retired; only the exact lease remains.
        remove_anchor()
        raise SystemExit(0)
    if temp_info is None and marker_info is not None:
        if marker_info.st_nlink != 1:
            raise BarrierStateError("LINKED marker partial nlink mismatch")
        unlink_entry(marker_name, expected_entry, 1, expected_content)
        remove_anchor()
        raise SystemExit(0)
    if temp_info is None or marker_info is None:
        raise BarrierStateError("LINKED partial retirement state mismatch")
    if temp_info.st_nlink != 2 or marker_info.st_nlink != 2:
        raise BarrierStateError("LINKED pair nlink mismatch")
    unlink_entry(Path(temp).name, expected_entry, 2, expected_content)
    unlink_entry(marker_name, expected_entry, 1, expected_content)
    remove_anchor()
    raise SystemExit(0)
except BarrierStateError:
    raise SystemExit(125)
except (FileNotFoundError, OSError):
    raise SystemExit(125)
finally:
    if anchor_fd >= 0:
        os.close(anchor_fd)
    os.close(parent_fd)
PY
}

title_exterior_acknowledge_barrier_marker() {
	local path="$1" tmp="$2" anchor="$3" anchor_inode="$4" nonce="$5" inode="$6" owner="$7" content="$8" expected_uid
	[[ "$title_exterior_barrier_marker_hook_owned" == "1" ]] || return 125
	[[ "$path" == "$title_exterior_barrier_marker_hook_path" \
		&& "$tmp" == "$title_exterior_barrier_marker_hook_tmp" \
		&& "$anchor" == "$title_exterior_barrier_marker_hook_anchor" \
		&& "$anchor_inode" == "$title_exterior_barrier_marker_hook_anchor_inode" \
		&& "$nonce" == "$title_exterior_barrier_marker_hook_nonce" \
		&& "$inode" == "$title_exterior_barrier_marker_hook_inode" \
		&& "$owner" == "$title_exterior_barrier_marker_hook_owner" \
		&& "$content" == "$title_exterior_barrier_marker_hook_content" ]] || return 125
	[[ "$path" == "$title_exterior_barrier_marker_path" \
		&& "$tmp" == "$title_exterior_barrier_marker_tmp" \
		&& "$anchor" == "$title_exterior_barrier_marker_anchor" \
		&& "$anchor_inode" == "$title_exterior_barrier_marker_anchor_inode" \
		&& "$nonce" == "$title_exterior_barrier_marker_nonce" \
		&& "$inode" == "$title_exterior_barrier_marker_inode" \
		&& "$owner" == "$title_exterior_barrier_marker_owner" \
		&& "$content" == "$title_exterior_barrier_marker_content" ]] || return 125
	expected_uid="$(id -u "$owner" 2>/dev/null || true)"
	[[ "$expected_uid" =~ ^[0-9]+$ ]] || return 125
	title_exterior_remove_barrier_entries_from_anchor \
		"$anchor" "$anchor_inode" "$nonce" "$tmp" "$path" "$expected_uid" "$content" 1 || return 125
	title_exterior_barrier_marker_retired=1
	title_exterior_wait_barrier_creation_gate TSURI_TITLE_EXTERIOR_BARRIER_AFTER_RETIRE_GATE || return 125
	title_exterior_wait_barrier_creation_gate TSURI_TITLE_EXTERIOR_BARRIER_AFTER_ACK_GATE || return 125
	# Generic cleanup authority is released only after the exact LINKED -> retired
	# transition and its optional retirement gate have completed.
			title_exterior_clear_barrier_marker_ledger || return 125
}

title_exterior_wait_barrier_creation_gate() {
	local gate_env="$1" gate fixture_root
	gate="${!gate_env:-}"
	[[ -n "$gate" ]] || return 0
	fixture_root="${TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT:-}"
	title_exterior_is_owned_fixture_root "$fixture_root" || return 125
	[[ "$(dirname "$gate")" == "$fixture_root" && -f "$gate" && ! -L "$gate" ]] || return 125
	printf '%s\n' "$$" >"$gate" || return 125
	while [[ -e "$gate" || -L "$gate" ]]; do
		sleep 0.05
	done
}

title_exterior_create_barrier_temp() {
	local temp_path="$1" content="$2" anchor_path="$3" nonce="$4" anchor_inode="$5" output
	output="$(python3 - "$temp_path" "$content" "$anchor_path" "$nonce" "$anchor_inode" <<'PY'
import os
import stat
import sys
import time
from pathlib import Path

path = Path(sys.argv[1])
content = sys.argv[2]
anchor = Path(sys.argv[3])
nonce = sys.argv[4]
expected_anchor = tuple(int(part) for part in sys.argv[5].split(":", 1))
directory_flag = getattr(os, "O_DIRECTORY", 0)
nofollow = getattr(os, "O_NOFOLLOW", 0)
nonblock = getattr(os, "O_NONBLOCK", 0)
cloexec = getattr(os, "O_CLOEXEC", 0)
parent_fd = os.open(path.parent, os.O_RDONLY | directory_flag | nofollow | nonblock | cloexec)
fd = -1
anchor_fd = -1
try:
    anchor_fd = os.open(anchor.name, os.O_RDWR | nofollow | nonblock | cloexec, dir_fd=parent_fd)
    anchor_stat = os.fstat(anchor_fd)
    anchor_path_stat = os.stat(anchor.name, dir_fd=parent_fd, follow_symlinks=False)
    if ((anchor_stat.st_dev, anchor_stat.st_ino) != expected_anchor
            or (anchor_path_stat.st_dev, anchor_path_stat.st_ino) != expected_anchor
            or os.pread(anchor_fd, 4096, 0).decode("ascii").rstrip("\n") != f"PENDING\t{nonce}\t{path.name}"):
        raise SystemExit(125)
    fd = os.open(
        path.name,
        os.O_WRONLY | os.O_CREAT | os.O_EXCL | nofollow | nonblock | cloexec,
        0o600,
        dir_fd=parent_fd,
    )
    fd_stat = os.fstat(fd)
    path_stat = os.stat(path.name, dir_fd=parent_fd, follow_symlinks=False)
    if (
        not stat.S_ISREG(fd_stat.st_mode)
        or stat.S_IMODE(fd_stat.st_mode) != 0o600
        or (fd_stat.st_dev, fd_stat.st_ino) != (path_stat.st_dev, path_stat.st_ino)
        or fd_stat.st_nlink != 1 or path_stat.st_nlink != 1
    ):
        raise SystemExit(125)
    os.write(fd, (content + "\n").encode("ascii"))
    os.fsync(fd)
    os.fsync(parent_fd)
    fd_identity = f"{fd_stat.st_dev}:{fd_stat.st_ino}"
    os.ftruncate(anchor_fd, 0)
    os.lseek(anchor_fd, 0, os.SEEK_SET)
    os.write(anchor_fd, f"PENDING\t{nonce}\t{path.name}\t{fd_identity}\t{content}\t{os.getuid()}\t1".encode("ascii"))
    os.fsync(anchor_fd)
    os.fsync(parent_fd)
    gate_name = os.environ.get("TSURI_TITLE_EXTERIOR_BARRIER_AFTER_TEMP_GATE", "")
    if gate_name:
        gate = Path(gate_name)
        if gate.parent != path.parent or not gate.name or "/" in gate.name:
            raise SystemExit(125)
        gate_fd = os.open(gate.name, os.O_RDWR | nofollow | nonblock | cloexec, dir_fd=parent_fd)
        try:
            gate_stat = os.fstat(gate_fd)
            gate_path_stat = os.stat(gate.name, dir_fd=parent_fd, follow_symlinks=False)
            if (not stat.S_ISREG(gate_stat.st_mode) or gate_stat.st_uid != os.getuid()
                    or stat.S_IMODE(gate_stat.st_mode) & 0o022 or gate_stat.st_nlink != 1
                    or gate_path_stat.st_nlink != 1
                    or (gate_stat.st_dev, gate_stat.st_ino) != (gate_path_stat.st_dev, gate_path_stat.st_ino)):
                raise SystemExit(125)
            os.ftruncate(gate_fd, 0)
            os.write(gate_fd, f"{os.getpid()}\n".encode("ascii"))
            os.fsync(gate_fd)
        finally:
            os.close(gate_fd)
        while gate.exists() or gate.is_symlink():
            time.sleep(0.05)
    os.ftruncate(anchor_fd, 0)
    os.lseek(anchor_fd, 0, os.SEEK_SET)
    os.write(anchor_fd, f"READY\t{nonce}\t{path.name}\t{fd_stat.st_dev}:{fd_stat.st_ino}\t{content}\t{os.getuid()}\t1".encode("ascii"))
    os.fsync(anchor_fd)
    os.fsync(parent_fd)
    print(fd_identity)
finally:
    if fd >= 0:
        os.close(fd)
    if anchor_fd >= 0:
        os.close(anchor_fd)
    os.close(parent_fd)
PY
)" || return 125
	[[ "$output" =~ ^[0-9]+:[0-9]+$ ]] || return 125
		title_exterior_barrier_marker_inode="$output"
}

title_exterior_bind_barrier_linked() {
	local anchor="$1" anchor_inode="$2" nonce="$3" temp="$4" marker="$5" output
	output="$(python3 - "$anchor" "$anchor_inode" "$nonce" "$temp" "$marker" "$(id -u)" <<'PY'
import os
import re
import stat
import sys
import time
from pathlib import Path

anchor, expected_anchor, nonce, temp, marker, uid_text = sys.argv[1:]
uid = int(uid_text)
pair = tuple(int(part) for part in expected_anchor.split(":", 1))
parent = Path(anchor).parent
nofollow = getattr(os, "O_NOFOLLOW", 0)
nonblock = getattr(os, "O_NONBLOCK", 0)
directory_flag = getattr(os, "O_DIRECTORY", 0)
cloexec = getattr(os, "O_CLOEXEC", 0)
parent_fd = os.open(parent, os.O_RDONLY | directory_flag | nofollow | nonblock | cloexec)
anchor_fd = temp_fd = marker_fd = -1
try:
    anchor_fd = os.open(Path(anchor).name, os.O_RDWR | nofollow | nonblock | cloexec, dir_fd=parent_fd)
    anchor_stat = os.fstat(anchor_fd)
    anchor_path = os.stat(Path(anchor).name, dir_fd=parent_fd, follow_symlinks=False)
    fields = os.pread(anchor_fd, 4096, 0).decode("ascii").rstrip("\n").split("\t")
    if ((anchor_stat.st_dev, anchor_stat.st_ino) != pair or (anchor_path.st_dev, anchor_path.st_ino) != pair
            or not stat.S_ISREG(anchor_stat.st_mode) or anchor_stat.st_uid != uid
            or stat.S_IMODE(anchor_stat.st_mode) != 0o600 or anchor_stat.st_nlink != 1
            or len(fields) != 7 or fields[0] != "READY" or fields[1] != nonce
            or fields[2] != Path(temp).name or fields[5] != str(uid) or fields[6] != "1"):
        raise SystemExit(125)
    temp_fd = os.open(Path(temp).name, os.O_RDONLY | nofollow | nonblock | cloexec, dir_fd=parent_fd)
    temp_stat = os.fstat(temp_fd)
    temp_path = os.stat(Path(temp).name, dir_fd=parent_fd, follow_symlinks=False)
    identity = (temp_stat.st_dev, temp_stat.st_ino)
    if (identity != (temp_path.st_dev, temp_path.st_ino)
            or not stat.S_ISREG(temp_stat.st_mode) or temp_stat.st_uid != uid
            or temp_stat.st_nlink != 1 or temp_path.st_nlink != 1
            or os.read(temp_fd, 4096).decode("ascii").rstrip("\n") != fields[4]):
        raise SystemExit(125)
    os.link(Path(temp).name, Path(marker).name, src_dir_fd=parent_fd, dst_dir_fd=parent_fd, follow_symlinks=False)
    os.fsync(parent_fd)
    temp_stat = os.fstat(temp_fd)
    marker_fd = os.open(Path(marker).name, os.O_RDONLY | nofollow | nonblock | cloexec, dir_fd=parent_fd)
    marker_stat = os.fstat(marker_fd)
    temp_path = os.stat(Path(temp).name, dir_fd=parent_fd, follow_symlinks=False)
    marker_path = os.stat(Path(marker).name, dir_fd=parent_fd, follow_symlinks=False)
    if ((temp_stat.st_dev, temp_stat.st_ino) != (marker_stat.st_dev, marker_stat.st_ino)
            or temp_stat.st_nlink != 2 or marker_stat.st_nlink != 2
            or temp_path.st_nlink != 2 or marker_path.st_nlink != 2):
        raise SystemExit(125)
    gate_name = os.environ.get("TSURI_TITLE_EXTERIOR_BARRIER_AFTER_LINK_BEFORE_LINKED_GATE", "")
    if gate_name:
        gate = Path(gate_name)
        if gate.parent != parent or not re.fullmatch(r"[A-Za-z0-9._-]+", gate.name):
            raise SystemExit(125)
        gate_fd = os.open(gate.name, os.O_RDWR | nofollow | nonblock | cloexec, dir_fd=parent_fd)
        try:
            gate_stat = os.fstat(gate_fd)
            gate_path = os.stat(gate.name, dir_fd=parent_fd, follow_symlinks=False)
            if (not stat.S_ISREG(gate_stat.st_mode) or gate_stat.st_uid != uid
                    or stat.S_IMODE(gate_stat.st_mode) != 0o600 or gate_stat.st_nlink != 1
                    or gate_path.st_nlink != 1
                    or (gate_stat.st_dev, gate_stat.st_ino) != (gate_path.st_dev, gate_path.st_ino)):
                raise SystemExit(125)
            os.ftruncate(gate_fd, 0)
            os.write(gate_fd, f"{os.getpid()}\n".encode("ascii"))
            os.fsync(gate_fd)
        finally:
            os.close(gate_fd)
        while gate.exists() or gate.is_symlink():
            time.sleep(0.05)
    os.ftruncate(anchor_fd, 0)
    os.lseek(anchor_fd, 0, os.SEEK_SET)
    os.write(anchor_fd, f"LINKED\t{nonce}\t{Path(temp).name}\t{identity[0]}:{identity[1]}\t{fields[4]}\t{uid}\t2".encode("ascii"))
    os.fsync(anchor_fd)
    os.fsync(parent_fd)
    print(f"{identity[0]}:{identity[1]}")
finally:
    for fd in (marker_fd, temp_fd, anchor_fd):
        if fd >= 0:
            os.close(fd)
    os.close(parent_fd)
PY
	)" || return 125
	[[ "$output" =~ ^[0-9]+:[0-9]+$ ]] || return 125
	title_exterior_barrier_marker_inode="$output"
}

title_exterior_prepare_barrier_marker() {
	local marker="$1" gate="$2" fixture_root parent gate_parent marker_base gate_base
	# Do this before even normalizing keep=0: a stale or partially copied
	# ledger is an occupied single slot and cannot be silently overwritten.
	title_exterior_barrier_marker_ledgers_clear || return 125
	fixture_root="${TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT:-}"
	title_exterior_is_owned_fixture_root "$fixture_root" || return 1
	parent="$(dirname "$marker")"
	gate_parent="$(dirname "$gate")"
	marker_base="$(basename "$marker")"
	gate_base="$(basename "$gate")"
	[[ "$parent" == "$fixture_root" ]] || return 1
	if [[ -z "$gate" ]]; then
		gate_parent="$fixture_root"
		gate_base="barrier-gate-unused"
	else
		[[ "$gate_parent" == "$fixture_root" ]] || return 1
	fi
	[[ "$(cd "$parent" 2>/dev/null && pwd -P)" == "$fixture_root" ]] || return 1
	[[ "$marker_base" =~ ^[A-Za-z0-9._-]+$ && "$gate_base" =~ ^[A-Za-z0-9._-]+$ ]] || return 1
	[[ ! -e "$marker" && ! -L "$marker" ]] || return 1
	if [[ -n "$gate" ]]; then
		[[ -f "$gate" && ! -L "$gate" ]] || return 1
	fi
	title_exterior_barrier_marker_path="$marker"
	title_exterior_barrier_marker_tmp="${TSURI_TITLE_EXTERIOR_BARRIER_TEMP_PATH:-$fixture_root/.u04_lock_barrier_marker.$$.$RANDOM}"
	[[ "$(dirname "$title_exterior_barrier_marker_tmp")" == "$fixture_root" && "$(basename "$title_exterior_barrier_marker_tmp")" =~ ^[A-Za-z0-9._-]+$ ]] || return 1
	while [[ -e "$title_exterior_barrier_marker_tmp" || -L "$title_exterior_barrier_marker_tmp" ]]; do
		[[ -n "${TSURI_TITLE_EXTERIOR_BARRIER_TEMP_PATH:-}" ]] && return 1
		title_exterior_barrier_marker_tmp="$fixture_root/.u04_lock_barrier_marker.$$.$RANDOM"
	done
	title_exterior_barrier_marker_pending=1
	title_exterior_barrier_marker_retired=0
	title_exterior_barrier_marker_content="$$"
	title_exterior_barrier_marker_nonce="$(python3 -c 'import secrets; print(secrets.token_hex(16))')" || return 125
	[[ "$title_exterior_barrier_marker_nonce" =~ ^[0-9a-f]{32}$ ]] || return 125
	title_exterior_barrier_marker_anchor="${title_exterior_barrier_marker_tmp}.anchor"
	local anchor_record
	printf -v anchor_record 'PENDING\t%s\t%s' "$title_exterior_barrier_marker_nonce" "$(basename "$title_exterior_barrier_marker_tmp")"
	title_exterior_create_durable_anchor_into \
		title_exterior_barrier_marker_anchor_inode \
		"$title_exterior_barrier_marker_anchor" "$anchor_record" || return 125
	title_exterior_create_barrier_temp "$title_exterior_barrier_marker_tmp" "$title_exterior_barrier_marker_content" \
		"$title_exterior_barrier_marker_anchor" "$title_exterior_barrier_marker_nonce" "$title_exterior_barrier_marker_anchor_inode" || return 125
	title_exterior_barrier_marker_owner="$(stat -f '%Su' "$title_exterior_barrier_marker_tmp" 2>/dev/null || true)"
	[[ -n "$title_exterior_barrier_marker_inode" && "$title_exterior_barrier_marker_owner" == "$(id -un)" ]] || return 1
	title_exterior_bind_barrier_linked \
		"$title_exterior_barrier_marker_anchor" "$title_exterior_barrier_marker_anchor_inode" \
		"$title_exterior_barrier_marker_nonce" "$title_exterior_barrier_marker_tmp" "$marker" || return 125
	title_exterior_wait_barrier_creation_gate TSURI_TITLE_EXTERIOR_BARRIER_AFTER_LINK_GATE || return 1
	# Ownership is still generic/pending here.  The caller must copy this complete
	# tuple into its hook ledger and invoke acknowledge_barrier_marker explicitly.
}

title_exterior_remove_barrier_marker() {
	local marker="$1"
	[[ "$title_exterior_barrier_marker_hook_owned" == "1" ]] || return 125
	[[ "$marker" == "$title_exterior_barrier_marker_hook_path" ]] || return 125
	title_exterior_remove_barrier_marker_with_identity \
		"$marker" \
		"$title_exterior_barrier_marker_hook_inode" \
		"$title_exterior_barrier_marker_hook_owner" \
		"$title_exterior_barrier_marker_hook_content" || return 1
		title_exterior_clear_barrier_marker_hook_ledger || return 125
}

title_exterior_remove_barrier_marker_with_identity() {
	local marker="$1" expected_inode="$2" expected_owner="$3" expected_content="$4"
	local expected_uid helper_path
	helper_path="$TITLE_EXTERIOR_EVIDENCE_LOCK_HELPER_DIR/title_exterior_atomic_publish.py"
	expected_uid="$(id -u "$expected_owner" 2>/dev/null || true)"
	[[ "$expected_uid" =~ ^[0-9]+$ ]] || return 1
	python3 - "$helper_path" "$marker" "$expected_inode" "$expected_uid" "$expected_content" <<'PY'
import importlib.util
import pathlib
import sys

helper_path, marker, expected_inode, expected_uid, expected_content = sys.argv[1:]
spec = importlib.util.spec_from_file_location("title_exterior_atomic_publish", helper_path)
module = importlib.util.module_from_spec(spec)
assert spec.loader is not None
spec.loader.exec_module(module)
module.safe_remove_marker(pathlib.Path(marker), expected_inode, int(expected_uid), (expected_content + "\n").encode())
PY
}

title_exterior_wait_barrier_gate() {
	local marker="$1" gate="$2" attempt
	for attempt in $(seq 1 600); do
		if [[ ! -e "$gate" && ! -L "$gate" ]]; then
			title_exterior_remove_barrier_marker "$marker"
			return $?
		fi
		sleep 0.05
	done
	title_exterior_remove_barrier_marker "$marker" || true
	return 1
}

trace_title_exterior_evidence_lock() {
	if [[ -n "${TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_TRACE:-}" ]]; then
		printf '%s pid=%s event=%s\n' "$(date +%s)" "$$" "$1" >>"$TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_TRACE"
	fi
}

validate_title_exterior_evidence_lock_path() {
	local parent canonical_parent base mutex_parent mutex_base
	parent="$(dirname "$TITLE_EXTERIOR_EVIDENCE_LOCK_DIR")"
	base="$(basename "$TITLE_EXTERIOR_EVIDENCE_LOCK_DIR")"
	if [[ "$base" != "tsuri_title_exterior_evidence_publish.lock" || -L "$TITLE_EXTERIOR_EVIDENCE_LOCK_DIR" ]]; then
		echo "外装evidence lock pathが専用名ではありません: $TITLE_EXTERIOR_EVIDENCE_LOCK_DIR" >&2
		return 1
	fi
	canonical_parent="$(cd "$parent" 2>/dev/null && pwd -P)" || {
		echo "外装evidence lock parentを解決できません: $parent" >&2
		return 1
	}
	if [[ "$canonical_parent" != "/private/tmp" && "$canonical_parent" != /private/tmp/tsuri_title_* ]]; then
		echo "外装evidence lock parentがprivate tmp専用範囲外です: $canonical_parent" >&2
		return 1
	fi
	mutex_parent="$(dirname "$TITLE_EXTERIOR_EVIDENCE_LOCK_MUTEX_PATH")"
	mutex_base="$(basename "$TITLE_EXTERIOR_EVIDENCE_LOCK_MUTEX_PATH")"
	[[ "$mutex_base" == "${base}.mutex" && "$mutex_parent" == "$parent" && ! -L "$TITLE_EXTERIOR_EVIDENCE_LOCK_MUTEX_PATH" ]] || {
		echo "外装evidence companion mutex pathがlockと同一の物理parentではありません" >&2
		return 1
	}
}

lock_owner_is_process_ancestor() {
	local owner_pid="$1" current_pid parent_pid
	[[ "$owner_pid" =~ ^[0-9]+$ ]] || return 1
	current_pid="$$"
	while [[ "$current_pid" =~ ^[0-9]+$ && "$current_pid" -gt 1 ]]; do
		[[ "$current_pid" == "$owner_pid" ]] && return 0
		parent_pid="$(ps -o ppid= -p "$current_pid" 2>/dev/null | tr -d ' ' || true)"
		[[ "$parent_pid" =~ ^[0-9]+$ && "$parent_pid" != "$current_pid" ]] || break
		current_pid="$parent_pid"
	done
	return 1
}

lock_matches_owner() {
	local lock_owner_pid
	[[ -f "$TITLE_EXTERIOR_EVIDENCE_LOCK_DIR" && ! -L "$TITLE_EXTERIOR_EVIDENCE_LOCK_DIR" ]] || return 1
	[[ -f "$TITLE_EXTERIOR_EVIDENCE_LOCK_TOKEN_FILE" && ! -L "$TITLE_EXTERIOR_EVIDENCE_LOCK_TOKEN_FILE" ]] || return 1
	/usr/bin/shlock -f "$TITLE_EXTERIOR_EVIDENCE_LOCK_DIR" >/dev/null 2>&1 || return 1
	lock_owner_pid="$(<"$TITLE_EXTERIOR_EVIDENCE_LOCK_DIR")"
	[[ "${TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_PID:-}" == "$lock_owner_pid" ]] || return 1
	[[ "${TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_TOKEN:-}" == "$(<"$TITLE_EXTERIOR_EVIDENCE_LOCK_TOKEN_FILE")" ]] || return 1
	[[ "${TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_TOKEN:-}" =~ ^[0-9a-f]{32}$ ]] || return 1
	# The inherited owner token is valid only for the owner or a descendant
	# process. A separate process cannot spoof HELD/PID/token environment values.
	lock_owner_is_process_ancestor "$lock_owner_pid"
}

snapshot_title_exterior_evidence_lock() {
	TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_PID="${TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_PID:-}"
	TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_TOKEN="${TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_TOKEN:-}"
	TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_INODE="$(stat -f '%d:%i' "$TITLE_EXTERIOR_EVIDENCE_LOCK_DIR" 2>/dev/null || true)"
	TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_TOKEN_INODE="$(stat -f '%d:%i' "$TITLE_EXTERIOR_EVIDENCE_LOCK_TOKEN_FILE" 2>/dev/null || true)"
	[[ -n "$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_PID" && -n "$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_TOKEN" ]] || return 1
	[[ -n "$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_INODE" && -n "$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_TOKEN_INODE" ]] || return 1
}

rollback_title_exterior_evidence_lock_acquire() {
	local helper_path
	helper_path="$TITLE_EXTERIOR_EVIDENCE_LOCK_HELPER_DIR/title_exterior_atomic_publish.py"
	[[ "$TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_NONCE" =~ ^[0-9a-f]{32}$ ]] || return 1
	if python3 "$helper_path" rollback-acquire \
			--lock-path "$TITLE_EXTERIOR_EVIDENCE_LOCK_DIR" \
			--token-path "$TITLE_EXTERIOR_EVIDENCE_LOCK_TOKEN_FILE" \
				--mutex-path "$TITLE_EXTERIOR_EVIDENCE_LOCK_MUTEX_PATH" \
				--owner-pid "$$" \
				--owner-nonce "$TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_NONCE" \
				--staging-anchor "$TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_STAGING_ANCHOR" \
				--staging-anchor-identity "$TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_STAGING_ANCHOR_INODE" >/dev/null; then
			TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_NONCE=""
			TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_STAGING_PATH=""
			TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_STAGING_ANCHOR=""
			TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_STAGING_ANCHOR_INODE=""
		return 0
	fi
	echo "外装evidence lock取得結果のhelper rollbackに失敗しました。lock/tokenを残してrc125にします" >&2
	return 1
}

lock_matches_snapshot() {
	local current_inode current_token_inode
	lock_matches_owner || return 1
	[[ "${TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_PID:-}" == "$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_PID" ]] || return 1
	[[ "${TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_TOKEN:-}" == "$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_TOKEN" ]] || return 1
	current_inode="$(stat -f '%d:%i' "$TITLE_EXTERIOR_EVIDENCE_LOCK_DIR" 2>/dev/null || true)"
	current_token_inode="$(stat -f '%d:%i' "$TITLE_EXTERIOR_EVIDENCE_LOCK_TOKEN_FILE" 2>/dev/null || true)"
	[[ "$current_inode" == "$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_INODE" ]] || return 1
	[[ "$current_token_inode" == "$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_TOKEN_INODE" ]] || return 1
}

acquire_title_exterior_evidence_lock() {
	local attempts=0 acquire_status helper_path acquire_output
	local acquired_first_line acquired_pid acquired_token acquired_inode acquired_token_inode acquired_extra parsed_output staging_anchor_record
	helper_path="$TITLE_EXTERIOR_EVIDENCE_LOCK_HELPER_DIR/title_exterior_atomic_publish.py"
	validate_title_exterior_evidence_lock_path
	if [[ "${TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_HELD:-0}" == "1" ]] && lock_matches_owner; then
		return 0
	fi
	while true; do
		TITLE_EXTERIOR_EVIDENCE_LOCK_ACQUIRE_PENDING=1
		TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_PATH="$TITLE_EXTERIOR_EVIDENCE_LOCK_DIR"
		TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_TOKEN_PATH="$TITLE_EXTERIOR_EVIDENCE_LOCK_TOKEN_FILE"
		TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_MUTEX_PATH="$TITLE_EXTERIOR_EVIDENCE_LOCK_MUTEX_PATH"
			TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_NONCE="$(python3 -c 'import secrets; print(secrets.token_hex(16))')" || return 125
			[[ "$TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_NONCE" =~ ^[0-9a-f]{32}$ ]] || return 125
			TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_STAGING_PATH="$(dirname "$TITLE_EXTERIOR_EVIDENCE_LOCK_TOKEN_FILE")/.${TITLE_EXTERIOR_EVIDENCE_LOCK_TOKEN_FILE##*/}.${TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_NONCE}.pending"
			TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_STAGING_ANCHOR="${TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_STAGING_PATH}.anchor"
			printf -v staging_anchor_record 'PENDING\t%s\t%s' "$TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_NONCE" "${TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_STAGING_PATH##*/}"
			title_exterior_create_durable_anchor_into \
				TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_STAGING_ANCHOR_INODE \
				"$TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_STAGING_ANCHOR" \
				"$staging_anchor_record" || return 125
			[[ "$TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_STAGING_ANCHOR_INODE" =~ ^[0-9]+:[0-9]+$ ]] || return 125
		set +e
		acquire_output="$(python3 "$helper_path" try-acquire \
			--lock-path "$TITLE_EXTERIOR_EVIDENCE_LOCK_DIR" \
				--token-path "$TITLE_EXTERIOR_EVIDENCE_LOCK_TOKEN_FILE" \
				--mutex-path "$TITLE_EXTERIOR_EVIDENCE_LOCK_MUTEX_PATH" \
				--owner-pid "$$" \
				--owner-nonce "$TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_NONCE" \
				--staging-anchor "$TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_STAGING_ANCHOR" \
				--staging-anchor-identity "$TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_STAGING_ANCHOR_INODE")"
		acquire_status=$?
		set -e
		if [[ "$acquire_status" == "0" ]]; then
			break
		fi
		if [[ "$acquire_status" != "75" ]]; then
			echo "外装evidence publish lockのatomic取得に失敗しました: $TITLE_EXTERIOR_EVIDENCE_LOCK_DIR" >&2
			if rollback_title_exterior_evidence_lock_acquire; then
				TITLE_EXTERIOR_EVIDENCE_LOCK_ACQUIRE_PENDING=0
			fi
			return 125
		fi
		TITLE_EXTERIOR_EVIDENCE_LOCK_ACQUIRE_PENDING=0
		printf -v staging_anchor_record 'PENDING\t%s\t%s' "$TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_NONCE" "${TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_STAGING_PATH##*/}"
		if ! title_exterior_remove_durable_anchor \
			"$TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_STAGING_ANCHOR" \
			"$TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_STAGING_ANCHOR_INODE" \
			"$staging_anchor_record"; then
			echo "外装evidence lock競合後のstaging leaseを安全に回収できません" >&2
			return 125
		fi
		TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_NONCE=""
			TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_STAGING_PATH=""
			TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_STAGING_ANCHOR=""
			TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_STAGING_ANCHOR_INODE=""
		attempts=$((attempts + 1))
		if [[ "$attempts" -ge 600 ]]; then
			echo "外装evidence publish lockを取得できませんでした: $TITLE_EXTERIOR_EVIDENCE_LOCK_DIR" >&2
			return 1
		fi
		sleep 0.1
	done
	acquired_first_line="${acquire_output%%$'\n'*}"
	IFS=$'\t' read -r acquired_pid acquired_token acquired_inode acquired_token_inode acquired_extra <<<"$acquired_first_line"
	parsed_output="${acquired_pid}"$'\t'"${acquired_token}"$'\t'"${acquired_inode}"$'\t'"${acquired_token_inode}"
	if [[ "$acquired_pid" != "$$" || "$acquired_token" != "$TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_NONCE" || ! "$acquired_token" =~ ^[0-9a-f]{32}$ || ! "$acquired_inode" =~ ^[0-9]+:[0-9]+$ || ! "$acquired_token_inode" =~ ^[0-9]+:[0-9]+$ || -n "$acquired_extra" || "$parsed_output" != "$acquire_output" ]]; then
		echo "外装evidence lock取得結果のowner/token/inodeが不正です。helper rollbackを実行します" >&2
		if rollback_title_exterior_evidence_lock_acquire; then
			TITLE_EXTERIOR_EVIDENCE_LOCK_ACQUIRE_PENDING=0
		fi
		return 125
	fi
	TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_PID="$acquired_pid"
	TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_TOKEN="$acquired_token"
	TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_PID="$acquired_pid"
	TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_TOKEN="$acquired_token"
	TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_INODE="$acquired_inode"
	TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_TOKEN_INODE="$acquired_token_inode"
	export TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_PID="$TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_PID"
	export TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_TOKEN="$TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_TOKEN"
	if ! lock_matches_snapshot; then
		echo "外装evidence lock取得後のsnapshotが不正です。helper rollbackを実行します" >&2
		if rollback_title_exterior_evidence_lock_acquire; then
			TITLE_EXTERIOR_EVIDENCE_LOCK_ACQUIRE_PENDING=0
		fi
		return 125
	fi
	TITLE_EXTERIOR_EVIDENCE_LOCK_ACQUIRED=1
	TITLE_EXTERIOR_EVIDENCE_LOCK_ACQUIRE_PENDING=0
		TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_NONCE=""
		TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_STAGING_PATH=""
		TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_STAGING_ANCHOR=""
		TITLE_EXTERIOR_EVIDENCE_LOCK_PENDING_STAGING_ANCHOR_INODE=""
	# A standalone helper may arrive with stale inherited lock variables from a
	# caller that previously owned this path.  Once shlock has granted this
	# process the lock, publish-time checks must use the new local owner/token.
	# Do not overwrite these variables on the valid inherited-owner fast path
	# above: descendants must continue to authenticate the parent owner.
	export TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_HELD=1
	export TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_PID="$TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_PID"
	export TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_TOKEN="$TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_TOKEN"
	if ! trace_title_exterior_evidence_lock acquired; then
		echo "外装evidence lock取得後のtraceに失敗しました。helper経由でreleaseします" >&2
		release_title_exterior_evidence_lock || true
		return 125
	fi
}

release_title_exterior_evidence_lock() {
	local helper_path
	trace_title_exterior_evidence_lock release_attempt
	if [[ "$TITLE_EXTERIOR_EVIDENCE_LOCK_ACQUIRED" != "1" ]]; then
		if [[ "$TITLE_EXTERIOR_EVIDENCE_LOCK_ACQUIRE_PENDING" == "1" ]]; then
			if ! rollback_title_exterior_evidence_lock_acquire; then
				return 1
			fi
			TITLE_EXTERIOR_EVIDENCE_LOCK_ACQUIRE_PENDING=0
		fi
		return 0
	fi
	if [[ -z "$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_PID" || -z "$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_INODE" ]]; then
		snapshot_title_exterior_evidence_lock || {
			echo "外装evidence lock release refused: could not snapshot current owner" >&2
			TITLE_EXTERIOR_EVIDENCE_LOCK_ACQUIRED=0
			return 1
		}
	fi
	if [[ -n "${TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_TRACE:-}" ]]; then
		printf '%s release_snapshot_pid=%s\n' "$(date +%s)" "${TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_PID:-<empty>}" >>"$TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_TRACE"
	fi
	helper_path="$TITLE_EXTERIOR_EVIDENCE_LOCK_HELPER_DIR/title_exterior_atomic_publish.py"
	if ! python3 "$helper_path" release \
			--lock-path "$TITLE_EXTERIOR_EVIDENCE_LOCK_DIR" \
			--token-path "$TITLE_EXTERIOR_EVIDENCE_LOCK_TOKEN_FILE" \
			--mutex-path "$TITLE_EXTERIOR_EVIDENCE_LOCK_MUTEX_PATH" \
			--expected-pid "$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_PID" \
			--expected-token "$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_TOKEN" \
			--expected-inode "$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_INODE" \
			--expected-token-inode "$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_TOKEN_INODE"; then
			echo "外装evidence lock release refused: owner changed before atomic release" >&2
			TITLE_EXTERIOR_EVIDENCE_LOCK_ACQUIRED=0
			return 1
		fi
	trace_title_exterior_evidence_lock released
	TITLE_EXTERIOR_EVIDENCE_LOCK_ACQUIRED=0
	TITLE_EXTERIOR_EVIDENCE_LOCK_ACQUIRE_PENDING=0
}
