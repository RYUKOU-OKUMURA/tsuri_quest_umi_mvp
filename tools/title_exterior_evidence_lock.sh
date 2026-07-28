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
	local destination="$1" anchor="$2" record="$3" uid supervisor_pid ready_path ack_path ack_nonce ack_inode
	local ready_inode supervisor_status wait_try
	[[ "$destination" =~ ^[a-zA-Z_][a-zA-Z0-9_]*$ ]] || return 125
	[[ -n "$anchor" && ! -e "$anchor" && ! -L "$anchor" ]] || return 125
	uid="$(id -u)" || return 125
	ready_path="${anchor}.supervisor.$$.$RANDOM"
	[[ ! -e "$ready_path" && ! -L "$ready_path" ]] || return 125
	ack_path="${ready_path}.ack"
	[[ ! -e "$ack_path" && ! -L "$ack_path" ]] || return 125
	ack_nonce="$(python3 -c 'import secrets; print(secrets.token_hex(16))')" || return 125
	[[ "$ack_nonce" =~ ^[0-9a-f]{32}$ ]] || return 125
	# Bash 3 on macOS has no coproc.  The background Python watchdog therefore
	# exposes READY through a caller-selected O_EXCL sidecar and receives only a
	# wake signal.  The caller-created nonce sidecar is the actual capability;
	# raw SIGUSR1 from another process can never complete this transaction.
	python3 - "$anchor" "$record" "$uid" "$$" "$ready_path" "$ack_path" 3< <(printf '%s\n' "$ack_nonce") <<'PY' &
import errno
import os
import re
import signal
import stat
import sys
import time
from pathlib import Path

anchor_path = Path(sys.argv[1])
expected = sys.argv[2]
uid = int(sys.argv[3])
caller_pid = int(sys.argv[4])
ready_path = Path(sys.argv[5])
ack_path = Path(sys.argv[6])
ack_nonce = os.read(3, 128).decode("ascii").strip()
os.close(3)
directory_flag = getattr(os, "O_DIRECTORY", 0)
nofollow = getattr(os, "O_NOFOLLOW", 0)
nonblock = getattr(os, "O_NONBLOCK", 0)
cloexec = getattr(os, "O_CLOEXEC", 0)
if (anchor_path.parent != ready_path.parent or ack_path.parent != anchor_path.parent
        or not re.fullmatch(r"[A-Za-z0-9._-]+", ack_path.name)
        or not re.fullmatch(r"[0-9a-f]{32}", ack_nonce)):
    raise SystemExit(125)
if not anchor_path.name or not ready_path.name:
    raise SystemExit(125)

parent_fd = -1
anchor_fd = -1
ready_fd = -1
ack_fd = -1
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

try:
    parent_fd = os.open(anchor_path.parent, os.O_RDONLY | directory_flag | nofollow | nonblock | cloexec)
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
    ready_fd = os.open(ready_path.name, os.O_RDWR | os.O_CREAT | os.O_EXCL | nofollow | nonblock | cloexec, 0o600, dir_fd=parent_fd)
    ready_payload = f"READY\t{anchor_identity[0]}:{anchor_identity[1]}\n".encode("ascii")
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
    while True:
        if os.getppid() != caller_pid or aborted:
            raise SystemExit(125)
        if acknowledged:
            if not exact_regular(anchor_fd, anchor_path.name, anchor_identity, expected):
                raise SystemExit(125)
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
            os.close(anchor_fd)
            anchor_fd = -1
            os.close(parent_fd)
            parent_fd = -1
            raise SystemExit(0)
        time.sleep(0.02)
except SystemExit as exc:
    status = int(exc.code or 0)
    if status != 0:
        if anchor_fd >= 0:
            exact_remove(anchor_fd, anchor_path.name, locals().get("anchor_identity", (-1, -1)), expected)
        if ready_fd >= 0:
            exact_remove(ready_fd, ready_path.name, locals().get("ready_identity", (-1, -1)), locals().get("ready_payload", b"").decode("ascii").rstrip("\n"))
        if parent_fd >= 0:
            remove_named_exact(ack_path.name, locals().get("ack_payload", ""))
    raise
except Exception:
    if anchor_fd >= 0:
        exact_remove(anchor_fd, anchor_path.name, locals().get("anchor_identity", (-1, -1)), expected)
    if ready_fd >= 0:
        exact_remove(ready_fd, ready_path.name, locals().get("ready_identity", (-1, -1)), locals().get("ready_payload", b"").decode("ascii").rstrip("\n"))
    if parent_fd >= 0:
        remove_named_exact(ack_path.name, locals().get("ack_payload", ""))
    raise SystemExit(125)
finally:
    for fd in (ack_fd, ready_fd, anchor_fd, parent_fd):
        if fd >= 0:
            try:
                os.close(fd)
            except OSError:
                pass
PY
	supervisor_pid=$!
	supervisor_identity=""
	for wait_try in $(seq 1 50); do
		if title_exterior_capture_process_identity_into supervisor_identity "$supervisor_pid"; then
			break
		fi
		sleep 0.01
	done
	[[ "$supervisor_identity" == "$supervisor_pid|"* ]] || return 125
	ready_inode=""
	for wait_try in $(seq 1 250); do
		if [[ -e "$ready_path" || -L "$ready_path" ]]; then
			if ! title_exterior_read_ready_inode_into ready_inode "$ready_path"; then
				title_exterior_signal_owned "$supervisor_pid" "$supervisor_identity" TERM || true
				title_exterior_wait_bounded "$supervisor_pid" "$supervisor_identity"
				return 125
			fi
			break
		fi
		if ! kill -0 "$supervisor_pid" 2>/dev/null; then
			title_exterior_wait_bounded "$supervisor_pid" "$supervisor_identity"
			return 125
		fi
		sleep 0.01
	done
	if [[ ! "$ready_inode" =~ ^[0-9]+:[0-9]+$ ]]; then
		title_exterior_signal_owned "$supervisor_pid" "$supervisor_identity" TERM || true
		title_exterior_wait_bounded "$supervisor_pid" "$supervisor_identity"
		return 125
	fi
	printf -v "$destination" '%s' "$ready_inode"
	local ack_gate="${TSURI_TITLE_EXTERIOR_ACK_BEFORE_CREATE_GATE:-}"
	if [[ -n "$ack_gate" ]]; then
		[[ -f "$ack_gate" && ! -L "$ack_gate" ]] || return 125
		printf '%s\n' "$supervisor_pid" >"$ack_gate"
		while [[ -e "$ack_gate" || -L "$ack_gate" ]]; do
			sleep 0.01
		done
	fi
	title_exterior_create_ack_sidecar_into ack_inode "$ack_path" "$ack_nonce" "$ready_inode" || {
		title_exterior_signal_owned "$supervisor_pid" "$supervisor_identity" TERM || true
		title_exterior_wait_bounded "$supervisor_pid" "$supervisor_identity"
		return 125
	}
	title_exterior_signal_owned "$supervisor_pid" "$supervisor_identity" USR1 || {
		title_exterior_signal_owned "$supervisor_pid" "$supervisor_identity" TERM || true
		title_exterior_wait_bounded "$supervisor_pid" "$supervisor_identity"
		title_exterior_remove_ack_sidecar "$ack_path" "$ack_inode" "$ack_nonce" "$ready_inode" || true
		return 125
	}
	title_exterior_wait_bounded "$supervisor_pid" "$supervisor_identity"
	supervisor_status="$TITLE_EXTERIOR_WAIT_STATUS"
	if [[ "$supervisor_status" != "0" ]]; then
		title_exterior_remove_ack_sidecar "$ack_path" "$ack_inode" "$ack_nonce" "$ready_inode" || true
		return 125
	fi
}

title_exterior_read_ready_inode_into() {
	local destination="$1" ready_path="$2" output
	[[ "$destination" =~ ^[a-zA-Z_][a-zA-Z0-9_]*$ ]] || return 125
	[[ -n "$ready_path" ]] || return 125
	output="$(python3 - "$ready_path" "$(id -u)" <<'PY'
import os
import re
import stat
import sys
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
    if len(fields) != 2 or fields[0] != "READY" or not re.fullmatch(r"[0-9]+:[0-9]+", fields[1]):
        raise SystemExit(125)
    print(fields[1])
finally:
    if fd >= 0:
        os.close(fd)
    os.close(parent_fd)
PY
)" || return 125
	[[ "$output" =~ ^[0-9]+:[0-9]+$ ]] || return 125
	printf -v "$destination" '%s' "$output"
}

TITLE_EXTERIOR_WAIT_STATUS=125
TITLE_EXTERIOR_PROCESS_CLASS=""

title_exterior_capture_process_identity_into() {
	local destination="$1" pid="$2" output
	[[ "$destination" =~ ^[a-zA-Z_][a-zA-Z0-9_]*$ ]] || return 125
	[[ "$pid" =~ ^[0-9]+$ ]] || return 125
	output="$(ps -o ppid= -o lstart= -p "$pid" 2>/dev/null | awk '{$1=$1; print}')" || return 125
	[[ -n "$output" && "$output" != *$'\n'* ]] || return 125
	printf -v "$destination" '%s|%s' "$pid" "$output"
}

title_exterior_process_identity_matches() {
	local pid="$1" expected="$2" observed
	[[ "$expected" == "$pid|"* ]] || return 1
	title_exterior_capture_process_identity_into observed "$pid" || return 1
	[[ "$observed" == "$expected" ]]
}

title_exterior_classify_process() {
	local pid="$1" expected="$2" process_state
	TITLE_EXTERIOR_PROCESS_CLASS="mismatch"
	if ! kill -0 "$pid" 2>/dev/null; then
		TITLE_EXTERIOR_PROCESS_CLASS="gone"
		return 0
	fi
	if ! title_exterior_process_identity_matches "$pid" "$expected"; then
		return 0
	fi
	process_state="$(ps -o stat= -p "$pid" 2>/dev/null | awk 'NF {print $1; exit}' || true)"
	if [[ "$process_state" == Z* ]]; then
		TITLE_EXTERIOR_PROCESS_CLASS="zombie"
	else
		TITLE_EXTERIOR_PROCESS_CLASS="live"
	fi
}

title_exterior_signal_owned() {
	local pid="$1" expected="$2" signal_name="$3"
	title_exterior_process_identity_matches "$pid" "$expected" || return 125
	kill "-$signal_name" "$pid" 2>/dev/null
}

title_exterior_wait_bounded() {
	local pid="$1" expected="$2" wait_try
	TITLE_EXTERIOR_WAIT_STATUS=125
	[[ "$expected" == "$pid|"* ]] || return 0
	for wait_try in $(seq 1 250); do
		title_exterior_classify_process "$pid" "$expected"
		case "$TITLE_EXTERIOR_PROCESS_CLASS" in
			gone|zombie)
				if wait "$pid" 2>/dev/null; then
					TITLE_EXTERIOR_WAIT_STATUS=0
				else
					TITLE_EXTERIOR_WAIT_STATUS=$?
				fi
				return 0
				;;
			mismatch) return 0 ;;
		esac
		sleep 0.01
	done
	if ! title_exterior_signal_owned "$pid" "$expected" TERM; then
		return 0
	fi
	for wait_try in $(seq 1 100); do
		title_exterior_classify_process "$pid" "$expected"
		case "$TITLE_EXTERIOR_PROCESS_CLASS" in
			gone|zombie)
				if wait "$pid" 2>/dev/null; then
					TITLE_EXTERIOR_WAIT_STATUS=0
				else
					TITLE_EXTERIOR_WAIT_STATUS=$?
				fi
				return 0
				;;
			mismatch) return 0 ;;
		esac
		sleep 0.01
	done
	if ! title_exterior_signal_owned "$pid" "$expected" KILL; then
		return 0
	fi
	for wait_try in $(seq 1 100); do
		title_exterior_classify_process "$pid" "$expected"
		case "$TITLE_EXTERIOR_PROCESS_CLASS" in
			gone|zombie)
				if wait "$pid" 2>/dev/null; then
					TITLE_EXTERIOR_WAIT_STATUS=0
				else
					TITLE_EXTERIOR_WAIT_STATUS=$?
				fi
				return 0
				;;
			mismatch) return 0 ;;
		esac
		sleep 0.01
	done
}

title_exterior_create_ack_sidecar_into() {
	local destination="$1" ack_path="$2" nonce="$3" binding_inode="$4" output ack_base
	[[ "$destination" =~ ^[a-zA-Z_][a-zA-Z0-9_]*$ ]] || return 125
	ack_base="$(basename "$ack_path")"
	[[ "$ack_base" =~ ^[A-Za-z0-9._-]+$ ]] || return 125
	[[ "$nonce" =~ ^[0-9a-f]{32}$ && "$binding_inode" =~ ^[0-9]+:[0-9]+$ ]] || return 125
	[[ ! -e "$ack_path" && ! -L "$ack_path" ]] || return 125
	output="$(python3 - "$ack_path" "$binding_inode" "$(id -u)" 3< <(printf '%s\n' "$nonce") <<'PY'
import os
import re
import stat
import sys
from pathlib import Path

path = Path(sys.argv[1])
binding = sys.argv[2]
uid = int(sys.argv[3])
nonce = os.read(3, 128).decode("ascii").strip()
os.close(3)
nofollow = getattr(os, "O_NOFOLLOW", 0)
nonblock = getattr(os, "O_NONBLOCK", 0)
cloexec = getattr(os, "O_CLOEXEC", 0)
directory_flag = getattr(os, "O_DIRECTORY", 0)
if (not re.fullmatch(r"[A-Za-z0-9._-]+", path.name)
        or not re.fullmatch(r"[0-9a-f]{32}", nonce)
        or not re.fullmatch(r"[0-9]+:[0-9]+", binding)):
    raise SystemExit(125)
parent_fd = -1
fd = -1
created = False
payload = f"ACK\t{nonce}\t{binding}\n".encode("ascii")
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
	local ack_path="$1" expected_inode="$2" nonce="$3" binding_inode="$4"
	[[ "$expected_inode" =~ ^[0-9]+:[0-9]+$ && "$nonce" =~ ^[0-9a-f]{32}$ && "$binding_inode" =~ ^[0-9]+:[0-9]+$ ]] || return 125
	[[ ! -e "$ack_path" && ! -L "$ack_path" ]] && return 0
	python3 - "$ack_path" "$expected_inode" "$nonce" "$binding_inode" "$(id -u)" <<'PY'
import os
import stat
import sys
from pathlib import Path

path = Path(sys.argv[1])
expected = tuple(int(part) for part in sys.argv[2].split(":", 1))
nonce = sys.argv[3]
binding = sys.argv[4]
uid = int(sys.argv[5])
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
    payload = f"ACK\t{nonce}\t{binding}\n".encode("ascii")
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
	local cleanup_failed=0 expected_uid
	[[ "$title_exterior_barrier_marker_pending" == "1" ]] || return 0
	expected_uid="$(id -u)"
	if [[ "$title_exterior_barrier_marker_retired" == "1" ]]; then
		title_exterior_remove_barrier_marker "$title_exterior_barrier_marker_path" || return 125
		title_exterior_acknowledge_barrier_marker
		return 0
	fi
	if [[ -n "$title_exterior_barrier_marker_anchor" ]]; then
		if ! title_exterior_remove_barrier_entries_from_anchor \
			"$title_exterior_barrier_marker_anchor" "$title_exterior_barrier_marker_anchor_inode" \
			"$title_exterior_barrier_marker_nonce" "$title_exterior_barrier_marker_tmp" "$title_exterior_barrier_marker_path" "$expected_uid" "$title_exterior_barrier_marker_content"; then
			return 125
		fi
		title_exterior_barrier_marker_pending=0
		title_exterior_barrier_marker_path=""
		title_exterior_barrier_marker_tmp=""
		title_exterior_barrier_marker_anchor=""
		title_exterior_barrier_marker_anchor_inode=""
		title_exterior_barrier_marker_nonce=""
		return 0
	fi
	if [[ -n "$title_exterior_barrier_marker_path" ]]; then
		if [[ -L "$title_exterior_barrier_marker_path" || ! -e "$title_exterior_barrier_marker_path" ]]; then
			cleanup_failed=1
		else
			title_exterior_remove_pending_barrier_path "$title_exterior_barrier_marker_path" "$expected_uid" || cleanup_failed=1
		fi
	fi
	if [[ -n "$title_exterior_barrier_marker_tmp" ]]; then
		if [[ -L "$title_exterior_barrier_marker_tmp" || ! -e "$title_exterior_barrier_marker_tmp" ]]; then
			cleanup_failed=1
		else
			title_exterior_remove_pending_barrier_path "$title_exterior_barrier_marker_tmp" "$expected_uid" || cleanup_failed=1
		fi
	fi
	if [[ "$cleanup_failed" == "0" ]]; then
		title_exterior_barrier_marker_pending=0
		title_exterior_barrier_marker_path=""
		title_exterior_barrier_marker_tmp=""
	fi
	[[ "$cleanup_failed" == "0" ]]
}

title_exterior_remove_barrier_entries_from_anchor() {
	local anchor="$1" anchor_inode="$2" nonce="$3" temp="$4" marker="$5" uid="$6" expected_content="$7"
	python3 - "$anchor" "$anchor_inode" "$nonce" "$temp" "$marker" "$uid" "$expected_content" <<'PY'
import os
import stat
import sys
from pathlib import Path

anchor, expected_anchor, nonce, temp, marker, uid_text, expected_content = sys.argv[1:]
uid = int(uid_text)
anchor_path = Path(anchor)
expected_anchor = tuple(int(part) for part in expected_anchor.split(":", 1))
directory_flag = getattr(os, "O_DIRECTORY", 0)
nofollow = getattr(os, "O_NOFOLLOW", 0)
nonblock = getattr(os, "O_NONBLOCK", 0)
cloexec = getattr(os, "O_CLOEXEC", 0)
parent_fd = os.open(anchor_path.parent, os.O_RDONLY | directory_flag | nofollow | nonblock | cloexec)
anchor_fd = -1
try:
    anchor_fd = os.open(anchor_path.name, os.O_RDONLY | nofollow | nonblock | cloexec, dir_fd=parent_fd)
    a = os.fstat(anchor_fd)
    ap = os.stat(anchor_path.name, dir_fd=parent_fd, follow_symlinks=False)
    if ((a.st_dev, a.st_ino) != expected_anchor or (ap.st_dev, ap.st_ino) != expected_anchor
            or not stat.S_ISREG(a.st_mode) or a.st_uid != uid or stat.S_IMODE(a.st_mode) != 0o600
            or a.st_nlink != 1 or ap.st_nlink != 1):
        raise SystemExit(125)
    fields = os.pread(anchor_fd, 4096, 0).decode("ascii").rstrip("\n").split("\t")
    if len(fields) == 3 and fields[0] == "PENDING":
        if fields[1] != nonce or fields[2] != Path(temp).name or marker:
            raise SystemExit(125)
        temp_fd = -1
        try:
            try:
                temp_fd = os.open(Path(temp).name, os.O_RDONLY | nofollow | nonblock | cloexec, dir_fd=parent_fd)
            except FileNotFoundError:
                temp_fd = -1
            if temp_fd >= 0:
                temp_stat = os.fstat(temp_fd)
                temp_path = os.stat(Path(temp).name, dir_fd=parent_fd, follow_symlinks=False)
                content = os.pread(temp_fd, 4096).decode("ascii").rstrip("\n")
                if (not stat.S_ISREG(temp_stat.st_mode) or temp_stat.st_uid != uid
                        or stat.S_IMODE(temp_stat.st_mode) != 0o600 or temp_stat.st_nlink != 1
                        or temp_path.st_nlink != 1
                        or (temp_stat.st_dev, temp_stat.st_ino) != (temp_path.st_dev, temp_path.st_ino)
                        or content != expected_content):
                    raise SystemExit(125)
                os.unlink(Path(temp).name, dir_fd=parent_fd)
                os.fsync(parent_fd)
        finally:
            if temp_fd >= 0:
                os.close(temp_fd)
        os.unlink(anchor_path.name, dir_fd=parent_fd)
        os.fsync(parent_fd)
        raise SystemExit(0)
    if len(fields) != 7 or fields[0] not in {"READY", "LINKED"} or fields[1] != nonce or fields[2] != Path(temp).name:
        raise SystemExit(125)
    expected_entry = tuple(int(part) for part in fields[3].split(":", 1))
    expected_content = fields[4]
    if fields[5] != str(uid) or fields[6] not in {"1", "2"}:
        raise SystemExit(125)
    entries = (temp, marker) if fields[0] == "LINKED" else (marker, temp)
    removed = 0
    for entry in entries:
        if not entry:
            continue
        path = Path(entry)
        fd = -1
        try:
            fd = os.open(path.name, os.O_RDONLY | nofollow | nonblock | cloexec, dir_fd=parent_fd)
            value = os.fstat(fd)
            path_value = os.stat(path.name, dir_fd=parent_fd, follow_symlinks=False)
            expected_nlink = int(fields[6]) - removed
            if fields[0] == "READY" and marker and temp and removed == 0:
                expected_nlink = 2
            if ((value.st_dev, value.st_ino) != expected_entry or (path_value.st_dev, path_value.st_ino) != expected_entry
                    or not stat.S_ISREG(value.st_mode) or value.st_uid != uid or value.st_nlink != expected_nlink
                    or path_value.st_nlink != expected_nlink):
                raise SystemExit(125)
            content = os.read(fd, 4096).decode("ascii").rstrip("\n")
            if content != expected_content:
                raise SystemExit(125)
            os.unlink(path.name, dir_fd=parent_fd)
            removed += 1
        except FileNotFoundError:
            pass
        finally:
            if fd >= 0:
                os.close(fd)
    os.unlink(anchor_path.name, dir_fd=parent_fd)
    os.fsync(parent_fd)
finally:
    if anchor_fd >= 0:
        os.close(anchor_fd)
    os.close(parent_fd)
PY
}

title_exterior_acknowledge_barrier_marker() {
	title_exterior_barrier_marker_pending=0
	title_exterior_barrier_marker_retired=0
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
    gate_name = os.environ.get("TSURI_TITLE_EXTERIOR_BARRIER_AFTER_TEMP_GATE", "")
    if gate_name:
        gate = Path(gate_name)
        if gate.parent != path.parent or gate.is_symlink() or not gate.is_file():
            raise SystemExit(125)
        gate_fd = os.open(gate.name, os.O_WRONLY | nofollow | nonblock | cloexec, dir_fd=parent_fd)
        try:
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
    print(f"{fd_stat.st_dev}:{fd_stat.st_ino}")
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
import stat
import sys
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
    marker_fd = os.open(Path(marker).name, os.O_RDONLY | nofollow | nonblock | cloexec, dir_fd=parent_fd)
    marker_stat = os.fstat(marker_fd)
    temp_path = os.stat(Path(temp).name, dir_fd=parent_fd, follow_symlinks=False)
    marker_path = os.stat(Path(marker).name, dir_fd=parent_fd, follow_symlinks=False)
    if ((temp_stat.st_dev, temp_stat.st_ino) != (marker_stat.st_dev, marker_stat.st_ino)
            or temp_stat.st_nlink != 2 or marker_stat.st_nlink != 2
            or temp_path.st_nlink != 2 or marker_path.st_nlink != 2):
        raise SystemExit(125)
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
	title_exterior_remove_barrier_entries_from_anchor \
		"$title_exterior_barrier_marker_anchor" "$title_exterior_barrier_marker_anchor_inode" \
		"$title_exterior_barrier_marker_nonce" "$title_exterior_barrier_marker_tmp" "" "$(id -u)" "$title_exterior_barrier_marker_content" || return 125
	title_exterior_barrier_marker_retired=1
	title_exterior_wait_barrier_creation_gate TSURI_TITLE_EXTERIOR_BARRIER_AFTER_RETIRE_GATE || return 1
	# The marker remains published; the helper above only retires the temporary
	# hardlink and its lease, after verifying the exact shared inode.
	title_exterior_barrier_marker_tmp=""
	title_exterior_barrier_marker_anchor=""
	title_exterior_barrier_marker_anchor_inode=""
	title_exterior_barrier_marker_nonce=""
}

title_exterior_remove_barrier_marker() {
	if title_exterior_remove_barrier_marker_with_identity \
		"$1" \
		"$title_exterior_barrier_marker_inode" \
		"$title_exterior_barrier_marker_owner" \
		"$title_exterior_barrier_marker_content"; then
		title_exterior_acknowledge_barrier_marker
	else
		return 1
	fi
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
