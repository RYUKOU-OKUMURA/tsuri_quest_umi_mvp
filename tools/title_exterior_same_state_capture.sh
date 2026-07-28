#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
source "$ROOT/tools/title_exterior_evidence_lock.sh"
fixture_lock_root="${TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT:-$ROOT}"
if [[ -z "${TSURI_TITLE_EXTERIOR_RESOURCE_PROBE:-}" && "$TITLE_EXTERIOR_EVIDENCE_LOCK_DIR" != "/private/tmp/tsuri_title_exterior_evidence_publish.lock" ]] && ! title_exterior_is_owned_fixture_worktree "$ROOT" "$fixture_lock_root"; then
	echo "canonical repository same-state capture cannot override the production evidence lock path" >&2
	exit 125
fi
BASELINE_REF="7d3f159e70bcfea4f94d54871afe7c140c766007"
GODOT_BIN="${GODOT_BIN:-/Applications/Godot.app/Contents/MacOS/Godot}"
EVIDENCE_DIR="$ROOT/docs/qa/evidence/title"
CAPTURE_HARNESS_PATH="tools/title_preview.gd"
SAME_STATE_FOCUSED="${TSURI_TITLE_EXTERIOR_SAME_STATE_FOCUSED:-0}"
WORKTREE_STATUS=""
if [[ "$SAME_STATE_FOCUSED" == "1" && -z "${TSURI_TITLE_EXTERIOR_RESOURCE_PROBE:-}" ]]; then
	focused_fixture_root="${TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT:-}"
	title_exterior_is_owned_fixture_worktree "$ROOT" "$focused_fixture_root" || {
		echo "same-state focused mode requires an owned fixture worktree" >&2
		exit 125
	}
fi
if [[ "$SAME_STATE_FOCUSED" != "1" ]]; then
	WORKTREE_STATUS="$(git -C "$ROOT" status --porcelain=v1 --untracked-files=all)"
	if [[ -n "$WORKTREE_STATUS" ]]; then
		echo "same-state capture requires a clean after worktree before evidence publish:" >&2
		echo "$WORKTREE_STATUS" >&2
		exit 1
	fi
	AFTER_HEAD="$(git -C "$ROOT" rev-parse --verify HEAD^{commit})"
	AFTER_TREE="$(git -C "$ROOT" rev-parse --verify HEAD^{tree})"
	CAPTURE_HARNESS_BLOB="$(git -C "$ROOT" hash-object -- "$ROOT/$CAPTURE_HARNESS_PATH")"
else
	WORKTREE_STATUS=""
	AFTER_HEAD=""
	AFTER_TREE=""
	CAPTURE_HARNESS_BLOB=""
fi
capture_temp_parent="${TSURI_TITLE_EXTERIOR_CAPTURE_TEMP_PARENT:-/private/tmp}"
[[ -d "$capture_temp_parent" && ! -L "$capture_temp_parent" ]] || {
	echo "same-state capture temp parent must be a physical directory: $capture_temp_parent" >&2
	exit 1
}
capture_temp_parent="$(cd "$capture_temp_parent" && pwd -P)"
case "$capture_temp_parent" in
	/private/tmp|/private/tmp/tsuri_title_*) ;;
	*)
		echo "same-state capture temp parent is outside private tmp: $capture_temp_parent" >&2
		exit 1
		;;
esac
pause_marker="${TSURI_TITLE_EXTERIOR_PAUSE_BEFORE_PUBLISH_MARKER:-}"
pause_gate="${TSURI_TITLE_EXTERIOR_PAUSE_BEFORE_PUBLISH_GATE:-}"
stage_spawn_marker="${TSURI_TITLE_EXTERIOR_STAGE_SPAWN_MARKER:-}"
stage_spawn_gate="${TSURI_TITLE_EXTERIOR_STAGE_SPAWN_GATE:-}"
stage_precreate_marker="${TSURI_TITLE_EXTERIOR_STAGE_AFTER_PRECREATE_MARKER:-}"
stage_precreate_gate="${TSURI_TITLE_EXTERIOR_STAGE_AFTER_PRECREATE_GATE:-}"
stage_precreate_assignment_marker="${TSURI_TITLE_EXTERIOR_STAGE_PRECREATE_ASSIGNMENT_MARKER:-}"
stage_precreate_assignment_gate="${TSURI_TITLE_EXTERIOR_STAGE_PRECREATE_ASSIGNMENT_GATE:-}"
stage_precreate_temp_gate="${TSURI_TITLE_EXTERIOR_STAGE_PRECREATE_TEMP_GATE:-}"
stage_precreate_manifest_gate="${TSURI_TITLE_EXTERIOR_STAGE_PRECREATE_MANIFEST_GATE:-}"
stage_after_capture_marker="${TSURI_TITLE_EXTERIOR_STAGE_AFTER_CAPTURE_MARKER:-}"
stage_after_capture_gate="${TSURI_TITLE_EXTERIOR_STAGE_AFTER_CAPTURE_GATE:-}"
stage_manifest_marker="${TSURI_TITLE_EXTERIOR_STAGE_AFTER_MANIFEST_MARKER:-}"
stage_manifest_gate="${TSURI_TITLE_EXTERIOR_STAGE_AFTER_MANIFEST_GATE:-}"
stage_before_atomic_marker="${TSURI_TITLE_EXTERIOR_STAGE_BEFORE_ATOMIC_MARKER:-}"
stage_before_atomic_gate="${TSURI_TITLE_EXTERIOR_STAGE_BEFORE_ATOMIC_GATE:-}"
stage_after_atomic_marker="${TSURI_TITLE_EXTERIOR_STAGE_AFTER_ATOMIC_MARKER:-}"
stage_after_atomic_gate="${TSURI_TITLE_EXTERIOR_STAGE_AFTER_ATOMIC_GATE:-}"
early_phase_marker="${TSURI_TITLE_EXTERIOR_EARLY_PHASE_MARKER:-}"
early_phase_gate="${TSURI_TITLE_EXTERIOR_EARLY_PHASE_GATE:-}"
early_cleanup_marker="${TSURI_TITLE_EXTERIOR_EARLY_CLEANUP_MARKER:-}"
early_cleanup_gate="${TSURI_TITLE_EXTERIOR_EARLY_CLEANUP_GATE:-}"
resource_root_marker="${TSURI_TITLE_EXTERIOR_RESOURCE_ROOT_MARKER:-}"
resource_root_gate="${TSURI_TITLE_EXTERIOR_RESOURCE_ROOT_GATE:-}"
pause_marker_created=0
pause_marker_device_inode=""
pause_marker_owner=""
pause_marker_content=""
capture_root=""
capture_root_inode=""
capture_root_reservation=""
capture_root_anchor=""
capture_root_anchor_inode=""
capture_root_nonce=""
baseline_home=""
baseline_home_inode=""
baseline_home_reservation=""
baseline_home_anchor=""
baseline_home_anchor_inode=""
baseline_home_nonce=""
after_home=""
after_home_inode=""
after_home_reservation=""
after_home_anchor=""
after_home_anchor_inode=""
after_home_nonce=""
transaction_root=""
transaction_root_inode=""
transaction_root_reservation=""
transaction_root_anchor=""
transaction_root_anchor_inode=""
transaction_root_nonce=""
transaction_committed=0
stage_spawn_marker_created=0
stage_spawn_marker_device_inode=""
stage_spawn_marker_owner=""
stage_spawn_marker_content=""
stage_spawn_registering=0
stage_precreate_assigning=0
deferred_stage_signal=""
stage_signal_delivery=0
stage_cleanup_ready=0
early_cleanup_running=0
early_cleanup_marker_created=0
early_cleanup_marker_device_inode=""
early_cleanup_marker_owner=""
early_cleanup_marker_content=""
early_phase_marker_created=0
early_phase_marker_device_inode=""
early_phase_marker_owner=""
early_phase_marker_content=""
early_phase_marker_tmp=""
early_phase_marker_tmp_inode=""
resource_root_marker_created=0
resource_root_marker_device_inode=""
resource_root_marker_owner=""
resource_root_marker_content=""
stage_precreate_assignment_marker_created=0
stage_precreate_assignment_marker_device_inode=""
stage_precreate_assignment_marker_owner=""
stage_precreate_assignment_marker_content=""
stage_precreate_assignment_tmp=""
stage_precreate_assignment_tmp_inode=""
active_stage_temp_name=""
active_stage_temp_parent=""
active_stage_temp_inode=""
active_stage_temp_target_name=""
active_stage_temp_manifest=""
active_stage_temp_manifest_inode=""
active_stage_temp_identity_manifest=""
active_stage_temp_anchor=""
active_stage_temp_anchor_inode=""
active_stage_temp_nonce=""
active_stage_temp_child_pid=""
pending_stage_temp_name=""
pending_stage_temp_parent=""
pending_stage_temp_inode=""
pending_stage_temp_target_name=""
pending_stage_temp_manifest=""
pending_stage_temp_manifest_inode=""
pending_stage_temp_identity_manifest=""
pending_stage_temp_anchor=""
pending_stage_temp_anchor_inode=""
pending_stage_temp_nonce=""
stage_temp_cleanup_failed=0
active_stage_pid=""
active_stage_launch_pid=""
active_stage_start=""
active_stage_parent=""
active_stage_pgid=""
active_stage_command=""

cleanup_reserved_directory() {
	local path="$1" expected_identity="${2:-}" reservation="${3:-}" anchor="${4:-}" anchor_inode="${5:-}" nonce="${6:-}"
	[[ -n "$path" ]] || return 0
	[[ -n "$reservation" ]] || reservation="$path.reservation"
	python3 - "$path" "$reservation" "$(id -u)" "$expected_identity" "$anchor" "$anchor_inode" "$nonce" <<'PY'
import os
import re
import stat
import sys
from pathlib import Path

root_path, reservation_path, expected_uid_text, expected_identity, anchor_path_text, anchor_identity_text, expected_nonce = sys.argv[1:]
expected_uid = int(expected_uid_text)
root = Path(root_path)
reservation = Path(reservation_path)
anchor = Path(anchor_path_text) if anchor_path_text else None
nofollow = getattr(os, "O_NOFOLLOW", 0)
directory_flag = getattr(os, "O_DIRECTORY", 0)
nonblock = getattr(os, "O_NONBLOCK", 0)
cloexec = getattr(os, "O_CLOEXEC", 0)

def ident(value: os.stat_result) -> str:
    return f"{value.st_dev}:{value.st_ino}"

def fail(message: str) -> None:
    print(f"same-state reserved directory cleanup refused: {message}", file=sys.stderr)
    raise SystemExit(125)

def validate_entry(fd: int, name: str, parent_fd: int, kind: str) -> os.stat_result:
    value = os.fstat(fd)
    path_value = os.stat(name, dir_fd=parent_fd, follow_symlinks=False)
    if (fd == parent_fd or ident(value) != ident(path_value) or value.st_uid != expected_uid
            or value.st_nlink < 1 or path_value.st_nlink < 1):
        fail(f"{kind} fd/path identity changed")
    if kind == "anchor" and (not stat.S_ISREG(value.st_mode)
            or stat.S_IMODE(value.st_mode) != 0o600 or value.st_nlink != 1):
        fail("anchor is not an owned 0600 regular file")
    if kind == "root" and (not stat.S_ISDIR(value.st_mode)
            or stat.S_IMODE(value.st_mode) != 0o700 or value.st_nlink < 2):
        fail("root is not an owned 0700 directory")
    return value

def remove_tree(dir_fd: int) -> None:
    for name in sorted(os.listdir(dir_fd)):
        child_fd = -1
        try:
            child_fd = os.open(name, os.O_RDONLY | nofollow | nonblock | cloexec, dir_fd=dir_fd)
            child = os.fstat(child_fd)
            path_child = os.stat(name, dir_fd=dir_fd, follow_symlinks=False)
            if (ident(child) != ident(path_child) or child.st_uid != expected_uid
                    or child.st_nlink < 1 or path_child.st_nlink < 1):
                fail(f"child {name!r} identity changed")
            if stat.S_ISDIR(child.st_mode):
                if child.st_nlink < 2 or path_child.st_nlink < 2:
                    fail(f"child directory {name!r} link count is invalid")
                remove_tree(child_fd)
                if os.listdir(child_fd):
                    fail(f"child directory {name!r} is not empty")
                os.rmdir(name, dir_fd=dir_fd)
            elif stat.S_ISREG(child.st_mode):
                if child.st_nlink != 1 or path_child.st_nlink != 1:
                    fail(f"child regular {name!r} has an unexpected hardlink")
                os.unlink(name, dir_fd=dir_fd)
            else:
                fail(f"unsupported child type {name!r}")
        except FileNotFoundError:
            fail(f"child {name!r} disappeared")
        finally:
            if child_fd >= 0:
                os.close(child_fd)

if (anchor is None or not anchor_identity_text or not expected_nonce
        or root.parent != reservation.parent or anchor.parent != root.parent
        or not re.fullmatch(r"[A-Za-z0-9._-]+", root.name)
        or not re.fullmatch(r"[A-Za-z0-9._-]+", anchor.name)
        or not re.fullmatch(r"[0-9a-f]{32}", expected_nonce)):
    fail("root/reservation parent or basename is invalid")
parent_fd = os.open(root.parent, os.O_RDONLY | directory_flag | nofollow | nonblock | cloexec)
root_fd = -1
reservation_fd = -1
anchor_fd = -1
try:
    parent_stat = os.fstat(parent_fd)
    anchor_state = ""
    anchor_root_identity = ""
    anchor_reservation_identity = ""
    if anchor is not None:
        if anchor.parent != root.parent or not re.fullmatch(r"[A-Za-z0-9._-]+", anchor.name):
            fail("anchor parent or basename is invalid")
        if not re.fullmatch(r"[0-9]+:[0-9]+", anchor_identity_text) or not re.fullmatch(r"[0-9a-f]{32}", expected_nonce):
            fail("anchor identity or nonce is invalid")
        anchor_fd = os.open(anchor.name, os.O_RDONLY | nofollow | nonblock | cloexec, dir_fd=parent_fd)
        anchor_stat = validate_entry(anchor_fd, anchor.name, parent_fd, "anchor")
        if ident(anchor_stat) != anchor_identity_text:
            fail("anchor identity changed")
        fields = os.pread(anchor_fd, 4096, 0).decode("ascii").rstrip("\n").split("\t")
        if len(fields) < 3 or fields[1] != expected_nonce or fields[2] != root.name:
            fail("anchor record is invalid")
        anchor_state = fields[0]
        if anchor_state == "RESERVED" and len(fields) == 5:
            anchor_reservation_identity = fields[3]
        elif anchor_state == "ROOT" and len(fields) == 8:
            anchor_root_identity = fields[3]
            anchor_reservation_identity = fields[4]
        elif anchor_state == "READY" and len(fields) == 6:
            anchor_root_identity = fields[3]
            anchor_reservation_identity = fields[4]
        elif anchor_state != "PENDING":
            fail("anchor state is invalid")
    try:
        reservation_fd = os.open(reservation.name, os.O_RDONLY | nofollow | nonblock | cloexec, dir_fd=parent_fd)
    except FileNotFoundError:
        reservation_fd = -1
    try:
        root_fd = os.open(root.name, os.O_RDONLY | directory_flag | nofollow | nonblock | cloexec, dir_fd=parent_fd)
    except FileNotFoundError:
        root_fd = -1
    if root_fd < 0 and reservation_fd < 0:
        if anchor_fd >= 0 and anchor_state == "PENDING":
            os.unlink(anchor.name, dir_fd=parent_fd)
            os.fsync(parent_fd)
        elif anchor_fd >= 0:
            fail("durable anchor records a missing side effect")
        raise SystemExit(0)
    record_identity = ""
    if reservation_fd >= 0:
        reservation_stat = os.fstat(reservation_fd)
        reservation_path_stat = os.stat(reservation.name, dir_fd=parent_fd, follow_symlinks=False)
        if (not stat.S_ISREG(reservation_stat.st_mode) or reservation_stat.st_uid != expected_uid
                or stat.S_IMODE(reservation_stat.st_mode) != 0o600 or reservation_stat.st_nlink != 1
                or ident(reservation_stat) != ident(reservation_path_stat)):
            fail("reservation identity/owner/mode changed")
        os.lseek(reservation_fd, 0, os.SEEK_SET)
        record = os.read(reservation_fd, 4096).decode("ascii")
        fields = record.rstrip("\n").split("\t")
        if len(fields) not in {3, 7} or fields[1] != root.name or fields[0] not in {"PENDING", "READY"}:
            fail("reservation record is invalid")
        if fields[0] == "READY":
            record_identity = fields[2]
        if not re.fullmatch(r"[0-9]+:[0-9]+", record_identity or "") and fields[0] == "READY":
            fail("ready reservation identity is invalid")
    if anchor_fd >= 0:
        if anchor_state == "PENDING" and (root_fd >= 0 or reservation_fd >= 0):
            fail("pending anchor unexpectedly has a side effect")
        if anchor_state == "RESERVED":
            if root_fd >= 0 or reservation_fd < 0 or ident(os.fstat(reservation_fd)) != anchor_reservation_identity:
                fail("reserved anchor is not bound to the reservation")
        if anchor_state == "ROOT":
            if (root_fd < 0 or reservation_fd < 0
                    or ident(os.fstat(root_fd)) != anchor_root_identity
                    or ident(os.fstat(reservation_fd)) != anchor_reservation_identity):
                fail("root anchor is not bound to the root side effect")
        if anchor_state == "READY":
            if root_fd < 0 or reservation_fd < 0:
                fail("ready anchor lost a bound side effect")
            if ident(os.fstat(root_fd)) != anchor_root_identity or ident(os.fstat(reservation_fd)) != anchor_reservation_identity:
                fail("ready anchor identity differs from the side effects")
    if root_fd >= 0:
        root_stat = validate_entry(root_fd, root.name, parent_fd, "root")
        actual_identity = ident(root_stat)
        if expected_identity and expected_identity != actual_identity:
            fail("root identity differs from the published identity")
        if record_identity and record_identity != actual_identity:
            fail("root identity differs from the durable reservation")
        if anchor_root_identity and anchor_root_identity != actual_identity:
            fail("root identity differs from the durable anchor")
        remove_tree(root_fd)
        if os.listdir(root_fd):
            fail("root is not empty after fd-relative cleanup")
        current_parent = os.fstat(parent_fd)
        current_root_path = os.stat(root.name, dir_fd=parent_fd, follow_symlinks=False)
        if ((current_parent.st_dev, current_parent.st_ino) != (parent_stat.st_dev, parent_stat.st_ino)
                or ident(current_root_path) != actual_identity):
            fail("parent or root changed before rmdir")
        os.rmdir(root.name, dir_fd=parent_fd)
        os.fsync(parent_fd)
    if reservation_fd >= 0:
        current_reservation = os.fstat(reservation_fd)
        current_reservation_path = os.stat(reservation.name, dir_fd=parent_fd, follow_symlinks=False)
        if ident(current_reservation) != ident(current_reservation_path):
            fail("reservation changed before retirement")
        os.unlink(reservation.name, dir_fd=parent_fd)
        os.fsync(parent_fd)
    if anchor_fd >= 0:
        current_anchor = os.fstat(anchor_fd)
        current_anchor_path = os.stat(anchor.name, dir_fd=parent_fd, follow_symlinks=False)
        if ident(current_anchor) != anchor_identity_text or ident(current_anchor_path) != anchor_identity_text:
            fail("anchor changed before retirement")
        os.unlink(anchor.name, dir_fd=parent_fd)
        os.fsync(parent_fd)
finally:
    if root_fd >= 0:
        os.close(root_fd)
    if reservation_fd >= 0:
        os.close(reservation_fd)
    if anchor_fd >= 0:
        os.close(anchor_fd)
    os.close(parent_fd)
PY
}

reserve_owned_marker_temp() {
	local destination="$1" fixture_root="$2" candidate
	candidate="$fixture_root/.u04_lock_barrier_marker.$$.$RANDOM"
	while [[ -e "$candidate" || -L "$candidate" ]]; do
		candidate="$fixture_root/.u04_lock_barrier_marker.$$.$RANDOM"
	done
	# Publish the exact candidate before the O_EXCL creation side effect.
	printf -v "$destination" '%s' "$candidate"
	local candidate_inode
	candidate_inode="$(python3 - "$candidate" "$(id -u)" <<'PY'
import os
import stat
import sys
from pathlib import Path

path = Path(sys.argv[1])
uid = int(sys.argv[2])
parent_fd = os.open(path.parent, os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_CLOEXEC", 0))
fd = -1
try:
    fd = os.open(path.name, os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_CLOEXEC", 0), 0o600, dir_fd=parent_fd)
    fd_stat = os.fstat(fd)
    path_stat = os.stat(path.name, dir_fd=parent_fd, follow_symlinks=False)
    if (not stat.S_ISREG(fd_stat.st_mode) or fd_stat.st_uid != uid
            or stat.S_IMODE(fd_stat.st_mode) != 0o600 or fd_stat.st_nlink != 1
            or path_stat.st_nlink != 1
            or (fd_stat.st_dev, fd_stat.st_ino) != (path_stat.st_dev, path_stat.st_ino)):
        raise SystemExit(125)
    os.fsync(fd)
    os.fsync(parent_fd)
    print(f"{fd_stat.st_dev}:{fd_stat.st_ino}")
finally:
    if fd >= 0:
        os.close(fd)
    os.close(parent_fd)
PY
 )" || return 125
	printf -v "${destination}_inode" '%s' "$candidate_inode"
	[[ "$candidate_inode" =~ ^[0-9]+:[0-9]+$ ]] || return 125
}

cleanup_owned_marker_temp() {
	local path="$1" inode="$2" owner="$3" content="$4"
	if [[ -z "$inode" ]]; then
		[[ -n "$path" && -e "$path" && ! -L "$path" ]] || return 125
		title_exterior_remove_pending_barrier_path "$path" "$(id -u)"
	else
		[[ -n "$path" && -e "$path" && ! -L "$path" ]] || return 125
		title_exterior_remove_barrier_marker_with_identity "$path" "$inode" "$owner" "$content"
	fi
}

cleanup_known_stage_pause_markers() {
	local cleanup_failed=0 marker
	for marker in \
		"$stage_precreate_marker" \
		"$stage_manifest_marker" \
		"$stage_before_atomic_marker" \
		"$stage_after_capture_marker" \
		"$stage_after_atomic_marker"; do
		if [[ -n "$marker" && -e "$marker" && ! -L "$marker" ]]; then
			if ! title_exterior_remove_pending_barrier_path "$marker" "$(id -u)"; then
				cleanup_failed=1
			fi
		fi
	done
	[[ "$cleanup_failed" == "0" ]]
}

early_cleanup_capture() {
	local exit_status="${1:-$?}"
	local cleanup_failed=0
	if [[ "$early_cleanup_running" == "1" ]]; then
		return 0
	fi
	early_cleanup_running=1
	trap '' HUP INT TERM
	trap - EXIT ERR
	set +e
	if ! title_exterior_cleanup_pending_barrier_marker; then
		cleanup_failed=1
	fi
	if [[ -n "$early_cleanup_marker" ]]; then
		if title_exterior_prepare_barrier_marker "$early_cleanup_marker" "$early_cleanup_gate"; then
			early_cleanup_marker_created=1
			early_cleanup_marker_device_inode="$title_exterior_barrier_marker_inode"
			early_cleanup_marker_owner="$title_exterior_barrier_marker_owner"
			early_cleanup_marker_content="$title_exterior_barrier_marker_content"
			title_exterior_acknowledge_barrier_marker
			while [[ -e "$early_cleanup_gate" || -L "$early_cleanup_gate" ]]; do
				sleep 0.05
			done
		else
			cleanup_failed=1
			echo "same-state early cleanup marker preparation failed" >&2
		fi
	fi
	for _early_path in "$capture_root" "$baseline_home" "$after_home"; do
		case "$_early_path" in
			"$capture_root") _early_identity="$capture_root_inode"; _early_reservation="$capture_root_reservation"; _early_anchor="$capture_root_anchor"; _early_anchor_inode="$capture_root_anchor_inode"; _early_nonce="$capture_root_nonce" ;;
			"$baseline_home") _early_identity="$baseline_home_inode"; _early_reservation="$baseline_home_reservation"; _early_anchor="$baseline_home_anchor"; _early_anchor_inode="$baseline_home_anchor_inode"; _early_nonce="$baseline_home_nonce" ;;
			"$after_home") _early_identity="$after_home_inode"; _early_reservation="$after_home_reservation"; _early_anchor="$after_home_anchor"; _early_anchor_inode="$after_home_anchor_inode"; _early_nonce="$after_home_nonce" ;;
			*) _early_identity=""; _early_reservation=""; _early_anchor=""; _early_anchor_inode=""; _early_nonce="" ;;
		esac
		if ! cleanup_reserved_directory "$_early_path" "$_early_identity" "$_early_reservation" "$_early_anchor" "$_early_anchor_inode" "$_early_nonce"; then
			cleanup_failed=1
		fi
	done
	if [[ "$early_phase_marker_created" == "1" ]]; then
		if [[ -e "$early_phase_marker" && ! -L "$early_phase_marker" ]]; then
			if ! title_exterior_remove_barrier_marker_with_identity \
				"$early_phase_marker" "$early_phase_marker_device_inode" "$early_phase_marker_owner" "$early_phase_marker_content";
			then
				cleanup_failed=1
			fi
		fi
		early_phase_marker_created=0
	fi
	if [[ -n "$early_phase_marker_tmp" ]]; then
		if ! cleanup_owned_marker_temp \
			"$early_phase_marker_tmp" "$early_phase_marker_tmp_inode" "$early_phase_marker_owner" "$early_phase_marker_content"; then
			cleanup_failed=1
		fi
	fi
	early_phase_marker_tmp=""
	early_phase_marker_tmp_inode=""
	if [[ "$early_cleanup_marker_created" == "1" ]]; then
		if ! title_exterior_remove_barrier_marker_with_identity \
			"$early_cleanup_marker" "$early_cleanup_marker_device_inode" "$early_cleanup_marker_owner" "$early_cleanup_marker_content";
		then
			cleanup_failed=1
		fi
		early_cleanup_marker_created=0
	fi
	if [[ "$resource_root_marker_created" == "1" && -e "$resource_root_marker" && ! -L "$resource_root_marker" ]]; then
		if ! title_exterior_remove_barrier_marker_with_identity \
			"$resource_root_marker" "$resource_root_marker_device_inode" "$resource_root_marker_owner" "$resource_root_marker_content"; then
			cleanup_failed=1
		fi
		resource_root_marker_created=0
	fi
	if ! title_exterior_cleanup_pending_barrier_marker; then
		cleanup_failed=1
	fi
	[[ "$cleanup_failed" == "0" ]] || exit_status=125
	if [[ "$cleanup_failed" == "0" && -n "$deferred_stage_signal" ]]; then
		exit_status="$deferred_stage_signal"
	fi
	exit "$exit_status"
}
handle_stage_signal() {
	local signal_status="$1"
	if [[ -z "$deferred_stage_signal" ]]; then
		deferred_stage_signal="$signal_status"
	fi
	if [[ "$stage_cleanup_ready" != "1" ]]; then
		early_cleanup_capture "$signal_status"
		return
	fi
	if [[ "$stage_spawn_registering" == "1" || "$stage_precreate_assigning" == "1" || "$stage_signal_delivery" == "1" ]]; then
		return
	fi
	stage_signal_delivery=1
	cleanup_capture "$deferred_stage_signal"
}
trap 'handle_stage_signal 129' HUP
trap 'handle_stage_signal 130' INT
trap 'handle_stage_signal 143' TERM
validate_pause_path() {
	local kind="$1" requested="$2" parent base canonical pause_root
	[[ -n "$requested" ]] || return 0
	pause_root="${TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT:-}"
	[[ -n "$pause_root" ]] && title_exterior_is_owned_fixture_root "$pause_root" || {
		echo "same-state pause $kind requires an owned physical fixture root" >&2
		exit 125
	}
	pause_root="$(cd "$pause_root" && pwd -P)"
	parent="$(dirname "$requested")"
	base="$(basename "$requested")"
	[[ "$base" != "." && "$base" != ".." && "$base" != "/" && "$base" != *"/"* ]] || {
		echo "same-state pause $kind must be a simple file path: $requested" >&2
		exit 1
	}
	[[ -d "$parent" && ! -L "$parent" ]] || {
		echo "same-state pause $kind parent must be a physical directory: $parent" >&2
		exit 1
	}
	canonical="$(cd "$parent" && pwd -P)"
	case "$canonical" in
		/private/tmp/tsuri_title_*) ;;
		*)
			echo "same-state pause $kind path is outside private tmp: $canonical" >&2
			exit 1
			;;
	 esac
	[[ "$parent" == "$pause_root" && "$canonical" == "$pause_root" ]] || {
		echo "same-state pause $kind must be a direct child of its owned fixture root: $requested" >&2
		exit 125
	}
	if [[ "$kind" == marker ]]; then
		[[ ! -e "$requested" && ! -L "$requested" ]] || {
			echo "same-state pause marker must start absent and non-symlink: $requested" >&2
			exit 1
		}
	else
		[[ -f "$requested" && ! -L "$requested" ]] || {
			echo "same-state pause gate must be a regular non-symlink file: $requested" >&2
			exit 1
		}
	fi
}
validate_pause_path marker "$pause_marker"
validate_pause_path gate "$pause_gate"
validate_pause_path marker "$stage_spawn_marker"
validate_pause_path gate "$stage_spawn_gate"
validate_pause_path marker "$stage_precreate_marker"
validate_pause_path gate "$stage_precreate_gate"
validate_pause_path marker "$stage_precreate_assignment_marker"
validate_pause_path gate "$stage_precreate_assignment_gate"
validate_pause_path gate "$stage_precreate_temp_gate"
validate_pause_path gate "$stage_precreate_manifest_gate"
validate_pause_path marker "$stage_after_capture_marker"
validate_pause_path gate "$stage_after_capture_gate"
validate_pause_path marker "$stage_manifest_marker"
validate_pause_path gate "$stage_manifest_gate"
validate_pause_path marker "$stage_before_atomic_marker"
validate_pause_path gate "$stage_before_atomic_gate"
validate_pause_path marker "$stage_after_atomic_marker"
validate_pause_path gate "$stage_after_atomic_gate"
validate_pause_path marker "$early_phase_marker"
validate_pause_path gate "$early_phase_gate"
validate_pause_path marker "$early_cleanup_marker"
validate_pause_path gate "$early_cleanup_gate"
validate_pause_path marker "$resource_root_marker"
validate_pause_path gate "$resource_root_gate"
reserve_owned_directory() {
	local destination="$1" prefix="$2" candidate reservation anchor nonce anchor_inode candidate_inode
	local root_ready_path root_ack_path root_ack_nonce root_ack_inode root_helper_pid root_ready_state root_ready_inode root_helper_status wait_try
	while :; do
		candidate="$prefix.$$.$RANDOM"
		[[ ! -e "$candidate" && ! -L "$candidate" ]] && break
	done
	reservation="$candidate.reservation"
	anchor="$candidate.anchor"
	nonce="$(python3 -c 'import secrets; print(secrets.token_hex(16))')" || return 125
	[[ "$nonce" =~ ^[0-9a-f]{32}$ ]] || return 125
	printf -v "$destination" '%s' "$candidate"
	printf -v "${destination}_reservation" '%s' "$reservation"
	printf -v "${destination}_anchor" '%s' "$anchor"
	printf -v "${destination}_nonce" '%s' "$nonce"
	local anchor_record
	printf -v anchor_record 'PENDING\t%s\t%s' "$nonce" "$(basename "$candidate")"
	title_exterior_create_durable_anchor_into anchor_inode "$anchor" "$anchor_record" || return 125
	printf -v "${destination}_anchor_inode" '%s' "$anchor_inode"
	root_ready_path="${candidate}.supervisor.$$.$RANDOM"
	[[ ! -e "$root_ready_path" && ! -L "$root_ready_path" ]] || return 125
	root_ack_path="${root_ready_path}.ack"
	[[ ! -e "$root_ack_path" && ! -L "$root_ack_path" ]] || return 125
	root_ack_nonce="$(python3 -c 'import secrets; print(secrets.token_hex(16))')" || return 125
	[[ "$root_ack_nonce" =~ ^[0-9a-f]{32}$ ]] || return 125
	TSURI_TITLE_EXTERIOR_ROOT_AFTER_CREATE_GATE="${TSURI_TITLE_EXTERIOR_ROOT_AFTER_CREATE_GATE:-}" python3 - "$candidate" "$reservation" "$anchor" "$nonce" "$(id -u)" "$root_ready_path" "$$" "$root_ack_path" "$anchor_inode" 3< <(printf '%s\n' "$root_ack_nonce") <<'PY' &
import os
import re
import signal
import stat
import sys
import time
from pathlib import Path

root = Path(sys.argv[1])
reservation = Path(sys.argv[2])
anchor = Path(sys.argv[3])
nonce = sys.argv[4]
uid = int(sys.argv[5])
ready_path = Path(sys.argv[6])
caller_pid = int(sys.argv[7])
ack_path = Path(sys.argv[8])
expected_anchor_text = sys.argv[9]
ack_nonce = os.read(3, 128).decode("ascii").strip()
os.close(3)
nofollow = getattr(os, "O_NOFOLLOW", 0)
nonblock = getattr(os, "O_NONBLOCK", 0)
cloexec = getattr(os, "O_CLOEXEC", 0)
directory_flag = getattr(os, "O_DIRECTORY", 0)
nonblock = getattr(os, "O_NONBLOCK", 0)
cloexec = getattr(os, "O_CLOEXEC", 0)
if (root.parent != reservation.parent or anchor.parent != root.parent
        or not re.fullmatch(r"[A-Za-z0-9._-]+", root.name)
        or not re.fullmatch(r"[A-Za-z0-9._-]+", anchor.name)
        or not re.fullmatch(r"[A-Za-z0-9._-]+", reservation.name)
        or ready_path.parent != root.parent
        or ack_path.parent != root.parent
        or not re.fullmatch(r"[A-Za-z0-9._-]+", ready_path.name)
        or not re.fullmatch(r"[A-Za-z0-9._-]+", ack_path.name)
        or not re.fullmatch(r"[0-9]+:[0-9]+", expected_anchor_text)
        or not re.fullmatch(r"[0-9a-f]{32}", ack_nonce)
        or not re.fullmatch(r"[0-9a-f]{32}", nonce)):
    raise SystemExit(125)
parent_fd = os.open(root.parent, os.O_RDONLY | directory_flag | nofollow | nonblock | cloexec)
reservation_fd = -1
root_fd = -1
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

def ident(value):
    return f"{value.st_dev}:{value.st_ino}"

def write_anchor(state, root_identity="", reservation_identity=""):
    fields = [state, nonce, root.name]
    if state == "RESERVED":
        fields.extend([reservation_identity, str(uid)])
    elif state == "ROOT":
        fields.extend([root_identity, reservation_identity, str(uid), "0700", "2"])
    elif state == "READY":
        fields.extend([root_identity, reservation_identity, str(uid)])
    os.ftruncate(anchor_fd, 0)
    os.lseek(anchor_fd, 0, os.SEEK_SET)
    os.write(anchor_fd, ("\t".join(fields) + "\n").encode("ascii"))
    os.fsync(anchor_fd)
    os.fsync(parent_fd)

def same_entry(fd, name, expected_identity, mode, nlink=None):
    value = os.fstat(fd)
    path_value = os.stat(name, dir_fd=parent_fd, follow_symlinks=False)
    return (f"{value.st_dev}:{value.st_ino}" == expected_identity
            and f"{path_value.st_dev}:{path_value.st_ino}" == expected_identity
            and value.st_uid == uid and path_value.st_uid == uid
            and stat.S_IMODE(value.st_mode) == mode and stat.S_IMODE(path_value.st_mode) == mode
            and (nlink is None or value.st_nlink == nlink)
            and (nlink is None or path_value.st_nlink == nlink))

def exact_regular(fd, name, expected_identity, expected_content):
    value = os.fstat(fd)
    path_value = os.stat(name, dir_fd=parent_fd, follow_symlinks=False)
    if (f"{value.st_dev}:{value.st_ino}" != expected_identity
            or f"{path_value.st_dev}:{path_value.st_ino}" != expected_identity
            or not stat.S_ISREG(value.st_mode) or value.st_uid != uid
            or stat.S_IMODE(value.st_mode) != 0o600 or value.st_nlink != 1
            or path_value.st_nlink != 1):
        return False
    try:
        content = os.pread(fd, 4096, 0).decode("ascii").rstrip("\n")
    except (OSError, UnicodeDecodeError):
        return False
    return content == expected_content

def remove_named_exact(name, expected_content):
    fd = -1
    try:
        fd = os.open(name, os.O_RDONLY | nofollow | nonblock | cloexec, dir_fd=parent_fd)
        value = os.fstat(fd)
        expected_identity = f"{value.st_dev}:{value.st_ino}"
        if not exact_regular(fd, name, expected_identity, expected_content):
            return False
        os.unlink(name, dir_fd=parent_fd)
        os.fsync(parent_fd)
        return True
    except (FileNotFoundError, OSError):
        return False
    finally:
        if fd >= 0:
            os.close(fd)

def cleanup_partial():
    root_identity = ""
    reservation_identity = ""
    anchor_identity = ""
    if root_fd >= 0:
        value = os.fstat(root_fd)
        root_identity = f"{value.st_dev}:{value.st_ino}"
        if not same_entry(root_fd, root.name, root_identity, 0o700) or os.listdir(root_fd):
            return False
    if reservation_fd >= 0:
        value = os.fstat(reservation_fd)
        reservation_identity = f"{value.st_dev}:{value.st_ino}"
        if not same_entry(reservation_fd, reservation.name, reservation_identity, 0o600, 1):
            return False
    if anchor_fd >= 0:
        value = os.fstat(anchor_fd)
        anchor_identity = f"{value.st_dev}:{value.st_ino}"
        if not same_entry(anchor_fd, anchor.name, anchor_identity, 0o600, 1):
            return False
    if root_fd >= 0:
        os.rmdir(root.name, dir_fd=parent_fd)
    if reservation_fd >= 0:
        os.unlink(reservation.name, dir_fd=parent_fd)
    if anchor_fd >= 0:
        os.unlink(anchor.name, dir_fd=parent_fd)
    if ready_fd >= 0:
        value = os.fstat(ready_fd)
        ready_identity = f"{value.st_dev}:{value.st_ino}"
        if not same_entry(ready_fd, ready_path.name, ready_identity, 0o600, 1):
            return False
        os.unlink(ready_path.name, dir_fd=parent_fd)
    if not remove_named_exact(ack_path.name, globals().get("ack_payload", "")):
        try:
            os.stat(ack_path.name, dir_fd=parent_fd, follow_symlinks=False)
        except FileNotFoundError:
            pass
        else:
            return False
    os.fsync(parent_fd)
    return True

def wait_gate(env_name):
    gate_name = os.environ.get(env_name, "")
    if not gate_name:
        return
    gate = Path(gate_name)
    if gate.parent != root.parent or gate.is_symlink() or not gate.is_file():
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
try:
    anchor_fd = os.open(anchor.name, os.O_RDWR | nofollow | cloexec, dir_fd=parent_fd)
    anchor_stat = os.fstat(anchor_fd)
    anchor_path_stat = os.stat(anchor.name, dir_fd=parent_fd, follow_symlinks=False)
    if (not stat.S_ISREG(anchor_stat.st_mode) or anchor_stat.st_uid != uid
            or stat.S_IMODE(anchor_stat.st_mode) != 0o600 or anchor_stat.st_nlink != 1
            or ident(anchor_stat) != ident(anchor_path_stat)
            or ident(anchor_stat) != expected_anchor_text
            or os.pread(anchor_fd, 4096, 0).decode("ascii").rstrip("\n") != f"PENDING\t{nonce}\t{root.name}"):
        raise SystemExit(125)
    reservation_fd = os.open(reservation.name, os.O_WRONLY | os.O_CREAT | os.O_EXCL | nofollow | cloexec, 0o600, dir_fd=parent_fd)
    os.write(reservation_fd, f"PENDING\t{root.name}\t{uid}\n".encode("ascii"))
    os.fsync(reservation_fd)
    os.fsync(parent_fd)
    reservation_identity = ident(os.fstat(reservation_fd))
    write_anchor("RESERVED", reservation_identity=reservation_identity)
    wait_gate("TSURI_TITLE_EXTERIOR_ROOT_AFTER_RESERVATION_GATE")
    os.mkdir(root.name, 0o700, dir_fd=parent_fd)
    root_fd = os.open(root.name, os.O_RDONLY | directory_flag | nofollow | nonblock | cloexec, dir_fd=parent_fd)
    root_stat = os.fstat(root_fd)
    root_path_stat = os.stat(root.name, dir_fd=parent_fd, follow_symlinks=False)
    identity = f"{root_stat.st_dev}:{root_stat.st_ino}"
    if (not stat.S_ISDIR(root_stat.st_mode) or root_stat.st_uid != uid
            or stat.S_IMODE(root_stat.st_mode) != 0o700 or root_stat.st_nlink < 2
            or identity != f"{root_path_stat.st_dev}:{root_path_stat.st_ino}"
            or root_path_stat.st_nlink < 2):
        raise SystemExit(125)
    write_anchor("ROOT", root_identity=identity, reservation_identity=reservation_identity)
    wait_gate("TSURI_TITLE_EXTERIOR_ROOT_AFTER_MKDIR_GATE")
    write_anchor("READY", root_identity=identity, reservation_identity=reservation_identity)
    gate_name = os.environ.get("TSURI_TITLE_EXTERIOR_ROOT_AFTER_CREATE_GATE", "")
    if gate_name:
        gate = Path(gate_name)
        if gate.parent != root.parent or gate.is_symlink() or not gate.is_file():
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
    os.ftruncate(reservation_fd, 0)
    os.lseek(reservation_fd, 0, os.SEEK_SET)
    os.write(reservation_fd, f"READY\t{root.name}\t{identity}\t{uid}\t0700\t{root_stat.st_nlink}\t1\n".encode("ascii"))
    os.fsync(reservation_fd)
    os.fsync(parent_fd)
    ready_fd = os.open(ready_path.name, os.O_RDWR | os.O_CREAT | os.O_EXCL | nofollow | nonblock | cloexec, 0o600, dir_fd=parent_fd)
    ready_payload = f"READY\t{identity}\n".encode("ascii")
    os.write(ready_fd, ready_payload)
    ready_value = os.fstat(ready_fd)
    ready_identity = f"{ready_value.st_dev}:{ready_value.st_ino}"
    if not same_entry(ready_fd, ready_path.name, ready_identity, 0o600, 1):
        raise SystemExit(125)
    os.fsync(ready_fd)
    os.fsync(parent_fd)
    ack_payload = f"ACK\t{ack_nonce}\t{identity}"
    while True:
        if os.getppid() != caller_pid or aborted:
            if not cleanup_partial():
                raise SystemExit(125)
            raise SystemExit(125)
        if acknowledged:
            if not (same_entry(anchor_fd, anchor.name, f"{os.fstat(anchor_fd).st_dev}:{os.fstat(anchor_fd).st_ino}", 0o600, 1)
                    and same_entry(reservation_fd, reservation.name, f"{os.fstat(reservation_fd).st_dev}:{os.fstat(reservation_fd).st_ino}", 0o600, 1)
                    and same_entry(root_fd, root.name, identity, 0o700)):
                raise SystemExit(125)
            if not same_entry(ready_fd, ready_path.name, ready_identity, 0o600, 1):
                raise SystemExit(125)
            ack_fd = os.open(ack_path.name, os.O_RDONLY | nofollow | nonblock | cloexec, dir_fd=parent_fd)
            ack_value = os.fstat(ack_fd)
            ack_identity = f"{ack_value.st_dev}:{ack_value.st_ino}"
            if not exact_regular(ack_fd, ack_path.name, ack_identity, ack_payload):
                raise SystemExit(125)
            if not remove_named_exact(ack_path.name, ack_payload):
                raise SystemExit(125)
            os.close(ack_fd)
            ack_fd = -1
            os.unlink(ready_path.name, dir_fd=parent_fd)
            os.fsync(parent_fd)
            raise SystemExit(0)
        time.sleep(0.02)
except SystemExit as exc:
    status = int(exc.code or 0)
    if status != 0:
        try:
            cleanup_partial()
        except OSError:
            pass
    raise
finally:
    if root_fd >= 0:
        os.close(root_fd)
    if reservation_fd >= 0:
        os.close(reservation_fd)
    if anchor_fd >= 0:
        os.close(anchor_fd)
    if ready_fd >= 0:
        os.close(ready_fd)
    if ack_fd >= 0:
        os.close(ack_fd)
    os.close(parent_fd)
PY
	root_helper_pid=$!
	root_helper_identity=""
	for wait_try in $(seq 1 50); do
		if title_exterior_capture_process_identity_into root_helper_identity "$root_helper_pid"; then
			break
		fi
		sleep 0.01
	done
	[[ "$root_helper_identity" == "$root_helper_pid|"* ]] || return 125
	root_ready_inode=""
	for wait_try in $(seq 1 600); do
		if [[ -e "$root_ready_path" || -L "$root_ready_path" ]]; then
			if ! title_exterior_read_ready_inode_into root_ready_inode "$root_ready_path"; then
				title_exterior_signal_owned "$root_helper_pid" "$root_helper_identity" TERM || true
				title_exterior_wait_bounded "$root_helper_pid" "$root_helper_identity"
				return 125
			fi
			break
		fi
		if ! kill -0 "$root_helper_pid" 2>/dev/null; then
			title_exterior_wait_bounded "$root_helper_pid" "$root_helper_identity"
			return 125
		fi
		sleep 0.01
	done
	if [[ ! "$root_ready_inode" =~ ^[0-9]+:[0-9]+$ ]]; then
		title_exterior_signal_owned "$root_helper_pid" "$root_helper_identity" TERM || true
		title_exterior_wait_bounded "$root_helper_pid" "$root_helper_identity"
		return 125
	fi
	candidate_inode="$root_ready_inode"
	printf -v "${destination}_inode" '%s' "$candidate_inode"
	title_exterior_create_ack_sidecar_into root_ack_inode "$root_ack_path" "$root_ack_nonce" "$root_ready_inode" || {
		title_exterior_signal_owned "$root_helper_pid" "$root_helper_identity" TERM || true
		title_exterior_wait_bounded "$root_helper_pid" "$root_helper_identity"
		return 125
	}
	title_exterior_signal_owned "$root_helper_pid" "$root_helper_identity" USR1 || {
		title_exterior_signal_owned "$root_helper_pid" "$root_helper_identity" TERM || true
		title_exterior_wait_bounded "$root_helper_pid" "$root_helper_identity"
		title_exterior_remove_ack_sidecar "$root_ack_path" "$root_ack_inode" "$root_ack_nonce" "$root_ready_inode" || true
		return 125
	}
	title_exterior_wait_bounded "$root_helper_pid" "$root_helper_identity"
	root_helper_status="$TITLE_EXTERIOR_WAIT_STATUS"
	if [[ "$root_helper_status" != "0" ]]; then
		title_exterior_remove_ack_sidecar "$root_ack_path" "$root_ack_inode" "$root_ack_nonce" "$root_ready_inode" || true
		return 125
	fi
}

if [[ "${TSURI_TITLE_EXTERIOR_RESOURCE_PROBE:-}" == "reserve-root" ]]; then
	fixture_root_path="${TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT:-}"
	title_exterior_is_owned_fixture_root "$fixture_root_path" || exit 125
	reserve_owned_directory capture_root "$fixture_root_path/tsuri_title_exterior_probe" || exit 125
	printf '%s\t%s\t%s\t%s\t%s\n' "$capture_root" "$capture_root_reservation" "$capture_root_anchor" "$capture_root_anchor_inode" "$capture_root_nonce"
	exit 0
fi
if [[ "${TSURI_TITLE_EXTERIOR_RESOURCE_PROBE:-}" == "cleanup-root" ]]; then
	cleanup_reserved_directory "$1" "$2" "$3" "$4" "$5" "$6"
	exit $?
fi

prepare_resource_root_hook() {
	[[ -n "$resource_root_marker" ]] || return 0
	title_exterior_prepare_barrier_marker "$resource_root_marker" "$resource_root_gate" || return 125
	resource_root_marker_created=1
	resource_root_marker_device_inode="$title_exterior_barrier_marker_inode"
	resource_root_marker_owner="$title_exterior_barrier_marker_owner"
	resource_root_marker_content="$title_exterior_barrier_marker_content"
	title_exterior_acknowledge_barrier_marker
}

wait_resource_root_hook() {
	local attempt
	[[ "$resource_root_marker_created" == "1" ]] || return 0
	for attempt in $(seq 1 600); do
		if [[ ! -e "$resource_root_gate" && ! -L "$resource_root_gate" ]]; then
			if ! title_exterior_remove_barrier_marker_with_identity \
				"$resource_root_marker" "$resource_root_marker_device_inode" "$resource_root_marker_owner" "$resource_root_marker_content"; then
				return 125
			fi
			resource_root_marker_created=0
			title_exterior_acknowledge_barrier_marker
			return 0
		fi
		sleep 0.05
	done
	return 125
}

if [[ -z "${TSURI_TITLE_EXTERIOR_RESOURCE_PROBE:-}" ]]; then
	if ! reserve_owned_directory capture_root "$capture_temp_parent/tsuri_title_exterior_same_state_capture"; then
		early_cleanup_capture 125
	fi
	baseline_root="$capture_root/baseline"
	after_root="$capture_root/after"
	if ! reserve_owned_directory baseline_home "$capture_temp_parent/tsuri_title_exterior_baseline_home"; then
		early_cleanup_capture 125
	fi
	if ! reserve_owned_directory after_home "$capture_temp_parent/tsuri_title_exterior_after_home"; then
		early_cleanup_capture 125
	fi
	if ! prepare_resource_root_hook; then
		early_cleanup_capture 125
	fi
	if ! wait_resource_root_hook; then
		early_cleanup_capture 125
	fi
fi
transaction_parent="${TSURI_TITLE_EXTERIOR_TRANSACTION_PARENT:-/private/tmp}"
transaction_targets=()
for state in normal empty occupied 3slot difficulty overwrite storage_blocked invalid_artifact; do
	transaction_targets+=(
		"$EVIDENCE_DIR/2026-07-27_u04_before_${state}.png"
		"$EVIDENCE_DIR/2026-07-27_u04_after_${state}.png"
		"$EVIDENCE_DIR/2026-07-27_u04_before_after_${state}.png"
		"$EVIDENCE_DIR/2026-07-27_u04_shrink_${state}.png"
	)
done
transaction_targets+=(
	"$EVIDENCE_DIR/2026-07-27_u04_same_state_capture_manifest.txt"
)

atomic_replace_locked() {
	local source_path="$1" target_path="$2" gate_path="${3:-}" helper="$ROOT/tools/title_exterior_atomic_publish.py"
	local -a args=(replace
		--source "$source_path" --target "$target_path"
		--lock-path "$TITLE_EXTERIOR_EVIDENCE_LOCK_DIR"
		--token-path "$TITLE_EXTERIOR_EVIDENCE_LOCK_TOKEN_FILE"
		--mutex-path "$TITLE_EXTERIOR_EVIDENCE_LOCK_MUTEX_PATH"
		--expected-pid "$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_PID"
		--expected-token "$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_TOKEN"
		--expected-inode "$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_INODE"
		--expected-token-inode "$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_TOKEN_INODE")
	if [[ -n "$gate_path" ]]; then
		args+=(--gate "$gate_path")
	fi
	python3 "$helper" "${args[@]}"
}

install_full_stage_signal_traps() {
	:
}

prepare_early_phase_hook() {
	[[ -n "$early_phase_marker" ]] || return 0
	local fixture_root_path="${TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT:-}" marker_parent gate_parent marker_base gate_base
	title_exterior_is_owned_fixture_root "$fixture_root_path" || return 125
	marker_parent="$(dirname "$early_phase_marker")"
	gate_parent="$(dirname "$early_phase_gate")"
	marker_base="$(basename "$early_phase_marker")"
	gate_base="$(basename "$early_phase_gate")"
	[[ "$marker_parent" == "$fixture_root_path" && "$gate_parent" == "$fixture_root_path" ]] || return 125
	[[ "$marker_base" =~ ^[A-Za-z0-9._-]+$ && "$gate_base" =~ ^[A-Za-z0-9._-]+$ ]] || return 125
	[[ ! -e "$early_phase_marker" && ! -L "$early_phase_marker" && -f "$early_phase_gate" && ! -L "$early_phase_gate" ]] || return 125
	reserve_owned_marker_temp early_phase_marker_tmp "$fixture_root_path" || return 125
	early_phase_marker_tmp_inode="$(stat -f '%d:%i' "$early_phase_marker_tmp" 2>/dev/null || true)"
	early_phase_marker_device_inode="$early_phase_marker_tmp_inode"
	early_phase_marker_owner="$(stat -f '%Su' "$early_phase_marker_tmp" 2>/dev/null || true)"
	early_phase_marker_content="$$"
	[[ -n "$early_phase_marker_tmp_inode" && "$early_phase_marker_owner" == "$(id -un)" ]] || return 125
	printf '%s\n' "$early_phase_marker_content" >"$early_phase_marker_tmp" || return 125
	# Publish the marker only after ownership state is committed, so early cleanup
	# can recover the exact entry even if a signal arrives at the link boundary.
	early_phase_marker_created=1
	ln "$early_phase_marker_tmp" "$early_phase_marker" || return 125
	[[ "$(stat -f '%d:%i' "$early_phase_marker" 2>/dev/null || true)" == "$early_phase_marker_tmp_inode" ]] || return 125
	unlink "$early_phase_marker_tmp" || return 125
	early_phase_marker_tmp=""
	early_phase_marker_tmp_inode=""
}

wait_early_phase_hook() {
	local attempt
	[[ "$early_phase_marker_created" == "1" ]] || return 0
	for attempt in $(seq 1 600); do
		if [[ ! -e "$early_phase_gate" && ! -L "$early_phase_gate" ]]; then
			if ! title_exterior_remove_barrier_marker_with_identity \
				"$early_phase_marker" "$early_phase_marker_device_inode" "$early_phase_marker_owner" "$early_phase_marker_content";
			then
				return 125
			fi
			early_phase_marker_created=0
			return 0
		fi
		sleep 0.05
	done
	return 125
}

cleanup_early_phase_setup_failure() {
	local cleanup_failed=0
	trap '' HUP INT TERM
	trap - EXIT ERR
	set +e
	for _early_path in "$capture_root" "$baseline_home" "$after_home"; do
		case "$_early_path" in
			"$capture_root") _early_identity="$capture_root_inode"; _early_reservation="$capture_root_reservation"; _early_anchor="$capture_root_anchor"; _early_anchor_inode="$capture_root_anchor_inode"; _early_nonce="$capture_root_nonce" ;;
			"$baseline_home") _early_identity="$baseline_home_inode"; _early_reservation="$baseline_home_reservation"; _early_anchor="$baseline_home_anchor"; _early_anchor_inode="$baseline_home_anchor_inode"; _early_nonce="$baseline_home_nonce" ;;
			"$after_home") _early_identity="$after_home_inode"; _early_reservation="$after_home_reservation"; _early_anchor="$after_home_anchor"; _early_anchor_inode="$after_home_anchor_inode"; _early_nonce="$after_home_nonce" ;;
			*) _early_identity=""; _early_reservation=""; _early_anchor=""; _early_anchor_inode=""; _early_nonce="" ;;
		esac
		if ! cleanup_reserved_directory "$_early_path" "$_early_identity" "$_early_reservation" "$_early_anchor" "$_early_anchor_inode" "$_early_nonce"; then
			cleanup_failed=1
		fi
	done
	if [[ "$early_phase_marker_created" == "1" && -e "$early_phase_marker" && ! -L "$early_phase_marker" ]]; then
		if ! title_exterior_remove_barrier_marker_with_identity \
			"$early_phase_marker" "$early_phase_marker_device_inode" "$early_phase_marker_owner" "$early_phase_marker_content";
		then
			cleanup_failed=1
		fi
	fi
	if [[ -n "$early_phase_marker_tmp" ]]; then
		if ! cleanup_owned_marker_temp \
			"$early_phase_marker_tmp" "$early_phase_marker_tmp_inode" "$early_phase_marker_owner" "$early_phase_marker_content"; then
			cleanup_failed=1
		fi
	fi
	[[ "$cleanup_failed" == "0" ]]
}

prepare_stage_spawn_hook() {
	[[ -n "$stage_spawn_marker" ]] || return 0
	title_exterior_prepare_barrier_marker "$stage_spawn_marker" "$stage_spawn_gate" || return 125
	stage_spawn_marker_created=1
	stage_spawn_marker_device_inode="$title_exterior_barrier_marker_inode"
	stage_spawn_marker_owner="$title_exterior_barrier_marker_owner"
	stage_spawn_marker_content="$title_exterior_barrier_marker_content"
	title_exterior_acknowledge_barrier_marker
}

cleanup_stage_spawn_hook() {
	[[ "$stage_spawn_marker_created" == "1" ]] || return 0
	if ! title_exterior_remove_barrier_marker_with_identity \
		"$stage_spawn_marker" "$stage_spawn_marker_device_inode" "$stage_spawn_marker_owner" "$stage_spawn_marker_content";
	then
		return 125
	fi
	stage_spawn_marker_created=0
}

wait_stage_spawn_hook() {
	local attempt
	[[ "$stage_spawn_marker_created" == "1" ]] || return 0
	for attempt in $(seq 1 600); do
		[[ -n "$deferred_stage_signal" ]] && return 0
		if [[ ! -e "$stage_spawn_gate" && ! -L "$stage_spawn_gate" ]]; then
			cleanup_stage_spawn_hook
			return $?
		fi
		sleep 0.05
	done
	cleanup_stage_spawn_hook || true
	return 125
}

prepare_stage_precreate_assignment_hook() {
	[[ -n "$stage_precreate_assignment_marker" ]] || return 0
	local fixture_root_path="${TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT:-}" marker_parent gate_parent marker_base gate_base
	title_exterior_is_owned_fixture_root "$fixture_root_path" || return 125
	marker_parent="$(dirname "$stage_precreate_assignment_marker")"
	gate_parent="$(dirname "$stage_precreate_assignment_gate")"
	marker_base="$(basename "$stage_precreate_assignment_marker")"
	gate_base="$(basename "$stage_precreate_assignment_gate")"
	[[ "$marker_parent" == "$fixture_root_path" && "$gate_parent" == "$fixture_root_path" ]] || return 125
	[[ "$marker_base" =~ ^[A-Za-z0-9._-]+$ && "$gate_base" =~ ^[A-Za-z0-9._-]+$ ]] || return 125
	[[ ! -e "$stage_precreate_assignment_marker" && ! -L "$stage_precreate_assignment_marker" && -f "$stage_precreate_assignment_gate" && ! -L "$stage_precreate_assignment_gate" ]] || return 125
	reserve_owned_marker_temp stage_precreate_assignment_tmp "$fixture_root_path" || return 125
	stage_precreate_assignment_tmp_inode="$(stat -f '%d:%i' "$stage_precreate_assignment_tmp" 2>/dev/null || true)"
	stage_precreate_assignment_marker_device_inode="$stage_precreate_assignment_tmp_inode"
	stage_precreate_assignment_marker_owner="$(stat -f '%Su' "$stage_precreate_assignment_tmp" 2>/dev/null || true)"
	stage_precreate_assignment_marker_content="$$"
	[[ -n "$stage_precreate_assignment_tmp_inode" && "$stage_precreate_assignment_marker_owner" == "$(id -un)" ]] || return 125
	printf '%s\n' "$stage_precreate_assignment_marker_content" >"$stage_precreate_assignment_tmp" || return 125
	stage_precreate_assignment_marker_created=1
	ln "$stage_precreate_assignment_tmp" "$stage_precreate_assignment_marker" || return 125
	[[ "$(stat -f '%d:%i' "$stage_precreate_assignment_marker" 2>/dev/null || true)" == "$stage_precreate_assignment_tmp_inode" ]] || return 125
	unlink "$stage_precreate_assignment_tmp" || return 125
	stage_precreate_assignment_tmp=""
	stage_precreate_assignment_tmp_inode=""
}

cleanup_stage_precreate_assignment_hook() {
	local cleanup_failed=0
	if [[ "$stage_precreate_assignment_marker_created" == "1" && -e "$stage_precreate_assignment_marker" && ! -L "$stage_precreate_assignment_marker" ]]; then
		if ! title_exterior_remove_barrier_marker_with_identity \
			"$stage_precreate_assignment_marker" "$stage_precreate_assignment_marker_device_inode" \
			"$stage_precreate_assignment_marker_owner" "$stage_precreate_assignment_marker_content";
		then
			cleanup_failed=1
		fi
	fi
	if [[ -n "$stage_precreate_assignment_tmp" ]]; then
		if ! cleanup_owned_marker_temp \
			"$stage_precreate_assignment_tmp" "$stage_precreate_assignment_tmp_inode" \
			"$stage_precreate_assignment_marker_owner" "$stage_precreate_assignment_marker_content"; then
			cleanup_failed=1
		fi
	fi
	stage_precreate_assignment_marker_created=0
	[[ "$cleanup_failed" == "0" ]]
}

wait_stage_precreate_assignment_hook() {
	local attempt
	[[ "$stage_precreate_assignment_marker_created" == "1" ]] || return 0
	for attempt in $(seq 1 600); do
		[[ -n "$deferred_stage_signal" ]] && return 0
		if [[ ! -e "$stage_precreate_assignment_gate" && ! -L "$stage_precreate_assignment_gate" ]]; then
			cleanup_stage_precreate_assignment_hook
			return $?
		fi
		sleep 0.05
	done
	return 125
}

recover_stage_pending_identity() {
	local manifest_path="$1" temp_parent="$2" temp_name="$3" identity_manifest_path="${4:-$1.identity}" output status
	set +e
	output="$(python3 - "$manifest_path" "$temp_parent" "$temp_name" "$identity_manifest_path" "$(id -u)" <<'PY'
import os
import stat
import sys

manifest_path, temp_parent, temp_name, identity_manifest_path, expected_uid = sys.argv[1:]
expected_uid = int(expected_uid)
nofollow = getattr(os, "O_NOFOLLOW", 0)
directory_flag = getattr(os, "O_DIRECTORY", 0)


def inspect(path: str, parent_fd: int | None = None, name: str | None = None) -> str:
    try:
        fd = os.open(name if parent_fd is not None else path, os.O_RDONLY | nofollow | nonblock | cloexec, dir_fd=parent_fd)
    except FileNotFoundError:
        return "-"
    try:
        fd_stat = os.fstat(fd)
        path_stat = os.stat(name if parent_fd is not None else path, dir_fd=parent_fd, follow_symlinks=False)
        if (
            not stat.S_ISREG(fd_stat.st_mode)
            or fd_stat.st_uid != expected_uid
            or stat.S_IMODE(fd_stat.st_mode) != 0o600
            or fd_stat.st_nlink != 1
            or path_stat.st_nlink != 1
            or (fd_stat.st_dev, fd_stat.st_ino) != (path_stat.st_dev, path_stat.st_ino)
        ):
            raise SystemExit(125)
        return f"{fd_stat.st_dev}:{fd_stat.st_ino}"
    finally:
        os.close(fd)


identity_identity = inspect(identity_manifest_path)
if identity_identity == "-":
    raise SystemExit(125)
identity_fd = os.open(identity_manifest_path, os.O_RDONLY | nofollow | nonblock | cloexec)
try:
    identity_record = os.read(identity_fd, 4096).decode("ascii").rstrip("\n").split("\t")
finally:
    os.close(identity_fd)
if (len(identity_record) != 6 or identity_record[0] != "PENDING" or identity_record[1] != temp_name
        or not identity_record[2].count(":") == 1 or int(identity_record[3]) != expected_uid
        or identity_record[4] != "0600" or identity_record[5] != "1"):
    raise SystemExit(125)
manifest_identity = inspect(manifest_path)
parent_fd = os.open(temp_parent, os.O_RDONLY | directory_flag | nofollow | nonblock | cloexec)
try:
    temp_identity = inspect(temp_parent, parent_fd, temp_name)
finally:
    os.close(parent_fd)
if temp_identity != identity_record[2] and temp_identity != "-":
    raise SystemExit(125)
if temp_identity == "-":
    temp_identity = identity_record[2]
print(f"{temp_identity}\t{manifest_identity}")
PY
 )"
	status=$?
	set -e
	[[ "$status" == "0" && "$output" =~ ^(-|[0-9]+:[0-9]+)$'\t'(-|[0-9]+:[0-9]+)$ ]] || return 125
	local recovered_temp="${output%%$'\t'*}" recovered_manifest="${output#*$'\t'}"
	[[ "$recovered_temp" == "-" ]] || pending_stage_temp_inode="$recovered_temp"
	[[ "$recovered_manifest" == "-" ]] || pending_stage_temp_manifest_inode="$recovered_manifest"
}

cleanup_stage_identity_manifest() {
	local identity_path="$1" temp_name="$2" temp_identity="$3"
	[[ -n "$identity_path" ]] || return 0
	[[ -e "$identity_path" && ! -L "$identity_path" ]] || return 0
	python3 - "$identity_path" "$temp_name" "$temp_identity" "$(id -u)" <<'PY'
import os
import re
import stat
import sys
from pathlib import Path

identity_path, temp_name, temp_identity, uid_text = sys.argv[1:]
uid = int(uid_text)
path = Path(identity_path)
parent_fd = os.open(path.parent, os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_CLOEXEC", 0))
fd = -1
try:
    fd = os.open(path.name, os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_CLOEXEC", 0), dir_fd=parent_fd)
    fd_stat = os.fstat(fd)
    path_stat = os.stat(path.name, dir_fd=parent_fd, follow_symlinks=False)
    if (not stat.S_ISREG(fd_stat.st_mode) or fd_stat.st_uid != uid
            or stat.S_IMODE(fd_stat.st_mode) != 0o600 or fd_stat.st_nlink != 1
            or path_stat.st_nlink != 1
            or (fd_stat.st_dev, fd_stat.st_ino) != (path_stat.st_dev, path_stat.st_ino)):
        raise SystemExit(125)
    record = os.read(fd, 4096).decode("ascii").rstrip("\n").split("\t")
    if (len(record) != 6 or record[0] != "PENDING" or record[1] != temp_name
            or record[2] != temp_identity or not re.fullmatch(r"[0-9]+", record[3])
            or int(record[3]) != uid or record[4] != "0600" or record[5] != "1"):
        raise SystemExit(125)
    os.unlink(path.name, dir_fd=parent_fd)
    os.fsync(parent_fd)
finally:
    if fd >= 0:
        os.close(fd)
    os.close(parent_fd)
PY
}

read_stage_anchor_temp_identity() {
	local anchor="$1" anchor_inode="$2" nonce="$3" temp_name="$4"
	python3 - "$anchor" "$anchor_inode" "$nonce" "$temp_name" "$(id -u)" <<'PY'
import os
import re
import stat
import sys
from pathlib import Path

anchor, expected, nonce, temp_name, uid_text = sys.argv[1:]
uid = int(uid_text)
expected_pair = tuple(int(part) for part in expected.split(":", 1))
parent = Path(anchor).parent
nofollow = getattr(os, "O_NOFOLLOW", 0)
nonblock = getattr(os, "O_NONBLOCK", 0)
directory_flag = getattr(os, "O_DIRECTORY", 0)
cloexec = getattr(os, "O_CLOEXEC", 0)
parent_fd = os.open(parent, os.O_RDONLY | directory_flag | nofollow | nonblock | cloexec)
fd = -1
try:
    fd = os.open(Path(anchor).name, os.O_RDONLY | nofollow | nonblock | cloexec, dir_fd=parent_fd)
    value = os.fstat(fd)
    path_value = os.stat(Path(anchor).name, dir_fd=parent_fd, follow_symlinks=False)
    if ((value.st_dev, value.st_ino) != expected_pair or (path_value.st_dev, path_value.st_ino) != expected_pair
            or not stat.S_ISREG(value.st_mode) or value.st_uid != uid or stat.S_IMODE(value.st_mode) != 0o600
            or value.st_nlink != 1 or path_value.st_nlink != 1):
        raise SystemExit(125)
    fields = os.pread(fd, 4096, 0).decode("ascii").rstrip("\n").split("\t")
    if len(fields) < 3 or fields[1] != nonce or fields[2] != Path(temp_name).name:
        raise SystemExit(125)
    if fields[0] == "PENDING":
        print("-")
    elif fields[0] in {"READY", "IDENTITY", "COMPLETE"} and len(fields) in {7, 11, 15} and re.fullmatch(r"[0-9]+:[0-9]+", fields[3]):
        print(fields[3])
    else:
        raise SystemExit(125)
finally:
    if fd >= 0:
        os.close(fd)
    os.close(parent_fd)
PY
}

cleanup_stage_anchor() {
	local anchor="$1" anchor_inode="$2" nonce="$3" temp_parent="$4" temp_name="$5" temp_identity="$6"
	[[ -n "$anchor" ]] || return 0
	python3 - "$anchor" "$anchor_inode" "$nonce" "$temp_parent" "$temp_name" "$temp_identity" "$(id -u)" <<'PY'
import os
import stat
import sys
from pathlib import Path

anchor, expected_anchor, nonce, temp_parent, temp_name, expected_temp, uid_text = sys.argv[1:]
uid = int(uid_text)
expected_anchor = tuple(int(part) for part in expected_anchor.split(":", 1))
parent = Path(anchor).parent
nofollow = getattr(os, "O_NOFOLLOW", 0)
nonblock = getattr(os, "O_NONBLOCK", 0)
directory_flag = getattr(os, "O_DIRECTORY", 0)
cloexec = getattr(os, "O_CLOEXEC", 0)
parent_fd = os.open(parent, os.O_RDONLY | directory_flag | nofollow | nonblock | cloexec)
anchor_fd = -1
temp_parent_fd = -1
temp_fd = -1
try:
    anchor_fd = os.open(Path(anchor).name, os.O_RDONLY | nofollow | nonblock | cloexec, dir_fd=parent_fd)
    value = os.fstat(anchor_fd)
    path_value = os.stat(Path(anchor).name, dir_fd=parent_fd, follow_symlinks=False)
    if ((value.st_dev, value.st_ino) != expected_anchor or (path_value.st_dev, path_value.st_ino) != expected_anchor
            or not stat.S_ISREG(value.st_mode) or value.st_uid != uid or stat.S_IMODE(value.st_mode) != 0o600
            or value.st_nlink != 1 or path_value.st_nlink != 1):
        raise SystemExit(125)
    fields = os.pread(anchor_fd, 4096, 0).decode("ascii").rstrip("\n").split("\t")
    if len(fields) < 3 or fields[1] != nonce or fields[2] != Path(temp_name).name:
        raise SystemExit(125)
    if fields[0] == "PENDING":
        try:
            temp_parent_fd = os.open(temp_parent, os.O_RDONLY | directory_flag | nofollow | nonblock | cloexec)
            os.stat(Path(temp_name).name, dir_fd=temp_parent_fd, follow_symlinks=False)
        except FileNotFoundError:
            current = os.fstat(anchor_fd)
            current_path = os.stat(Path(anchor).name, dir_fd=parent_fd, follow_symlinks=False)
            if (current.st_dev, current.st_ino) != expected_anchor or (current_path.st_dev, current_path.st_ino) != expected_anchor:
                raise SystemExit(125)
            os.unlink(Path(anchor).name, dir_fd=parent_fd)
            os.fsync(parent_fd)
            raise SystemExit(0)
        raise SystemExit(125)
    if fields[0] not in {"READY", "IDENTITY", "COMPLETE"} or len(fields) not in {7, 11, 15}:
        raise SystemExit(125)
    if fields[4:7] != [str(uid), "0600", "1"]:
        raise SystemExit(125)
    if fields[0] == "IDENTITY" and len(fields) != 11:
        raise SystemExit(125)
    if fields[0] == "COMPLETE" and len(fields) != 15:
        raise SystemExit(125)
    if not expected_temp:
        expected_temp = fields[3]
    if fields[3] != expected_temp:
        raise SystemExit(125)
    temp_parent_fd = os.open(temp_parent, os.O_RDONLY | directory_flag | nofollow | nonblock | cloexec)
    try:
        temp_fd = os.open(Path(temp_name).name, os.O_RDONLY | nofollow | nonblock | cloexec, dir_fd=temp_parent_fd)
    except FileNotFoundError:
        current = os.fstat(anchor_fd)
        current_path = os.stat(Path(anchor).name, dir_fd=parent_fd, follow_symlinks=False)
        if (current.st_dev, current.st_ino) != expected_anchor or (current_path.st_dev, current_path.st_ino) != expected_anchor:
            raise SystemExit(125)
        os.unlink(Path(anchor).name, dir_fd=parent_fd)
        os.fsync(parent_fd)
        raise SystemExit(0)
    try:
        temp = os.fstat(temp_fd)
        temp_path = os.stat(temp_name, dir_fd=temp_parent_fd, follow_symlinks=False)
        expected_temp_tuple = tuple(int(part) for part in expected_temp.split(":", 1))
        if ((temp.st_dev, temp.st_ino) != expected_temp_tuple or (temp_path.st_dev, temp_path.st_ino) != expected_temp_tuple
                or temp.st_uid != uid or stat.S_IMODE(temp.st_mode) != 0o600 or temp.st_nlink != 1 or temp_path.st_nlink != 1):
            raise SystemExit(125)
        os.unlink(temp_name, dir_fd=temp_parent_fd)
        os.fsync(temp_parent_fd)
    finally:
        if temp_fd >= 0:
            os.close(temp_fd)
            temp_fd = -1
        if temp_parent_fd >= 0:
            os.close(temp_parent_fd)
            temp_parent_fd = -1
    os.unlink(Path(anchor).name, dir_fd=parent_fd)
    os.fsync(parent_fd)
finally:
    if anchor_fd >= 0:
        os.close(anchor_fd)
    if temp_fd >= 0:
        os.close(temp_fd)
    if temp_parent_fd >= 0:
        os.close(temp_parent_fd)
    os.close(parent_fd)
PY
}

cleanup_stage_temp_manifest() {
	local manifest_path="$active_stage_temp_manifest" manifest_inode="$active_stage_temp_manifest_inode"
	local temp_name="$active_stage_temp_name" temp_parent="$active_stage_temp_parent"
	local temp_identity="$active_stage_temp_inode" target_name="$active_stage_temp_target_name"
	local identity_manifest_path="$active_stage_temp_identity_manifest"
	local anchor_path="$active_stage_temp_anchor" anchor_inode="$active_stage_temp_anchor_inode" anchor_nonce="$active_stage_temp_nonce"
	local anchor_temp_identity=""
	if [[ -z "$manifest_path" && -n "$pending_stage_temp_manifest" ]]; then
		manifest_path="$pending_stage_temp_manifest"
		manifest_inode="$pending_stage_temp_manifest_inode"
		temp_name="$pending_stage_temp_name"
		temp_parent="$pending_stage_temp_parent"
		temp_identity="$pending_stage_temp_inode"
		target_name="$pending_stage_temp_target_name"
			identity_manifest_path="$pending_stage_temp_identity_manifest"
			anchor_path="$pending_stage_temp_anchor"
			anchor_inode="$pending_stage_temp_anchor_inode"
			anchor_nonce="$pending_stage_temp_nonce"
	fi
	[[ -n "$manifest_path" ]] || return 0
	[[ -n "$temp_name" && -n "$temp_parent" ]] || return 125
	if [[ -z "$anchor_path" || -z "$anchor_inode" || -z "$anchor_nonce" ]]; then
		return 125
	fi
	anchor_temp_identity="$(read_stage_anchor_temp_identity "$anchor_path" "$anchor_inode" "$anchor_nonce" "$temp_name")" || return 125
	if [[ "$anchor_temp_identity" != "-" ]]; then
		if [[ -n "$temp_identity" && "$temp_identity" != "$anchor_temp_identity" ]]; then
			return 125
		fi
		temp_identity="$anchor_temp_identity"
	fi
	[[ -n "$manifest_inode" || -n "$temp_identity" ]] || {
		active_stage_temp_name=""
		active_stage_temp_parent=""
		active_stage_temp_inode=""
		active_stage_temp_target_name=""
		active_stage_temp_manifest=""
		active_stage_temp_manifest_inode=""
		active_stage_temp_child_pid=""
		pending_stage_temp_name=""
		pending_stage_temp_parent=""
		pending_stage_temp_inode=""
		pending_stage_temp_target_name=""
		pending_stage_temp_manifest=""
		pending_stage_temp_manifest_inode=""
		return 0
	}
	if [[ ! -e "$manifest_path" && ! -L "$manifest_path" ]]; then
		if [[ -e "$temp_parent/$temp_name" || -L "$temp_parent/$temp_name" ]]; then
			python3 - "$temp_parent" "$temp_name" "$temp_identity" "$(id -u)" <<'PY' || return 125
import os
import re
import stat
import sys

parent_path, entry_name, expected_identity, expected_uid = sys.argv[1:]
expected_uid = int(expected_uid)
if not re.fullmatch(r"[0-9]+:[0-9]+", expected_identity):
    raise SystemExit(125)
expected_dev, expected_ino = (int(part) for part in expected_identity.split(":", 1))
nofollow = getattr(os, "O_NOFOLLOW", 0)
directory_flag = getattr(os, "O_DIRECTORY", 0)
parent_fd = os.open(parent_path, os.O_RDONLY | directory_flag | nofollow | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_CLOEXEC", 0))
entry_fd = -1
try:
    entry_fd = os.open(entry_name, os.O_RDONLY | nofollow | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_CLOEXEC", 0), dir_fd=parent_fd)
    fd_stat = os.fstat(entry_fd)
    path_stat = os.stat(entry_name, dir_fd=parent_fd, follow_symlinks=False)
    if (
        not stat.S_ISREG(fd_stat.st_mode)
        or fd_stat.st_uid != expected_uid
        or stat.S_IMODE(fd_stat.st_mode) != 0o600
        or fd_stat.st_nlink != 1
        or path_stat.st_nlink != 1
        or (fd_stat.st_dev, fd_stat.st_ino) != (expected_dev, expected_ino)
        or (path_stat.st_dev, path_stat.st_ino) != (expected_dev, expected_ino)
    ):
        raise SystemExit(125)
    os.unlink(entry_name, dir_fd=parent_fd)
    os.fsync(parent_fd)
except FileNotFoundError:
    pass
finally:
    if entry_fd >= 0:
        os.close(entry_fd)
    os.close(parent_fd)
PY
		fi
		cleanup_stage_identity_manifest "$identity_manifest_path" "$temp_name" "$temp_identity" || return 125
		cleanup_stage_anchor "$anchor_path" "$anchor_inode" "$anchor_nonce" "$temp_parent" "$temp_name" "$temp_identity" || return 125
		active_stage_temp_name=""
		active_stage_temp_parent=""
		active_stage_temp_inode=""
		active_stage_temp_target_name=""
		active_stage_temp_manifest=""
		active_stage_temp_manifest_inode=""
		active_stage_temp_identity_manifest=""
		active_stage_temp_anchor=""
		active_stage_temp_anchor_inode=""
		active_stage_temp_nonce=""
		active_stage_temp_child_pid=""
		pending_stage_temp_name=""
		pending_stage_temp_parent=""
		pending_stage_temp_inode=""
		pending_stage_temp_target_name=""
		pending_stage_temp_manifest=""
		pending_stage_temp_manifest_inode=""
		pending_stage_temp_identity_manifest=""
		pending_stage_temp_anchor=""
		pending_stage_temp_anchor_inode=""
		pending_stage_temp_nonce=""
		return 0
	fi
	[[ -f "$manifest_path" && ! -L "$manifest_path" ]] || return 125
    python3 - "$manifest_path" "$manifest_inode" "$temp_parent" "$temp_name" "$temp_identity" "$target_name" "$(id -u)" "$active_stage_temp_child_pid" <<'PY'
import os
import re
import stat
import sys
import time
from pathlib import Path


manifest_path = Path(sys.argv[1])
expected_manifest_inode = sys.argv[2]
temp_parent = Path(sys.argv[3])
expected_temp_name = sys.argv[4]
expected_temp_identity = sys.argv[5]
expected_target_name = sys.argv[6]
expected_uid = int(sys.argv[7])
expected_child_pid = sys.argv[8]
nofollow = getattr(os, "O_NOFOLLOW", 0)
directory_flag = getattr(os, "O_DIRECTORY", 0)


def identity(value: os.stat_result) -> str:
    return f"{value.st_dev}:{value.st_ino}"


def fail(message: str) -> None:
    print(f"same-state stage manifest cleanup refused: {message}", file=sys.stderr)
    raise SystemExit(125)


def parse_identity(value: str) -> tuple[int, int]:
    if not re.fullmatch(r"[0-9]+:[0-9]+", value):
        fail("temp identity is invalid")
    device, inode = value.split(":", 1)
    return int(device), int(inode)


def unlink_exact_temp(
    parent_fd: int,
    entry_name: str,
    allowed_modes: set[int],
    expected_identity: str,
    expected_nlink: int,
) -> None:
    temp_fd = -1
    try:
        temp_fd = os.open(
            entry_name,
            os.O_RDONLY | nofollow | getattr(os, "O_CLOEXEC", 0),
            dir_fd=parent_fd,
        )
        temp_stat = os.fstat(temp_fd)
        temp_path_stat = os.stat(entry_name, dir_fd=parent_fd, follow_symlinks=False)
        current_mode = stat.S_IMODE(temp_stat.st_mode)
        if (
            not stat.S_ISREG(temp_stat.st_mode)
            or temp_stat.st_uid != expected_uid
            or temp_stat.st_nlink != expected_nlink
            or temp_path_stat.st_nlink != expected_nlink
            or current_mode not in allowed_modes
            or (temp_stat.st_dev, temp_stat.st_ino) != tuple(parse_identity(expected_identity))
            or (temp_path_stat.st_dev, temp_path_stat.st_ino) != tuple(parse_identity(expected_identity))
        ):
            fail("temp identity/owner/mode/nlink changed")
        os.unlink(entry_name, dir_fd=parent_fd)
        os.fsync(parent_fd)
    finally:
        if temp_fd >= 0:
            os.close(temp_fd)


def remove_unique_internal_capture(
    parent_fd: int,
    expected_identity: str,
    expected_mode: int,
    expected_nlink: int,
) -> bool:
    capture_pattern = re.compile(
        rf"\.{re.escape(expected_temp_name)}\.atomic\.[0-9]+\.[0-9a-f]{{16}}"
    )
    candidates = sorted(
        entry
        for entry in os.listdir(parent_fd)
        if capture_pattern.fullmatch(entry)
    )
    if len(candidates) > 1:
        fail("multiple internal capture candidates exist")
    if not candidates:
        return False
    unlink_exact_temp(
        parent_fd,
        candidates[0],
        {expected_mode},
        expected_identity,
        expected_nlink,
    )
    return True


def target_has_published_identity(parent_fd: int, expected_identity: str, expected_mode: int, expected_nlink: int) -> bool:
    target_fd = -1
    try:
        target_fd = os.open(
            expected_target_name,
            os.O_RDONLY | nofollow | getattr(os, "O_CLOEXEC", 0),
            dir_fd=parent_fd,
        )
        target_stat = os.fstat(target_fd)
        target_path_stat = os.stat(expected_target_name, dir_fd=parent_fd, follow_symlinks=False)
        return (
            stat.S_ISREG(target_stat.st_mode)
            and target_stat.st_uid == expected_uid
            and stat.S_IMODE(target_stat.st_mode) == expected_mode
            and target_stat.st_nlink == expected_nlink
            and identity(target_stat) == expected_identity
            and identity(target_path_stat) == expected_identity
            and target_path_stat.st_nlink == expected_nlink
        )
    except FileNotFoundError:
        return False
    finally:
        if target_fd >= 0:
            os.close(target_fd)


if not re.fullmatch(r"[A-Za-z0-9._-]+", expected_temp_name):
    fail("temp basename is invalid")
if not expected_target_name or expected_target_name in {".", ".."} or "/" in expected_target_name:
    fail("target basename is invalid")
manifest_parent = manifest_path.parent
manifest_name = manifest_path.name
if not re.fullmatch(r"[A-Za-z0-9._-]+", manifest_name):
    fail("manifest basename is invalid")
manifest_parent_fd = -1
manifest_fd = -1
temp_parent_fd = -1
try:
    manifest_parent_fd = os.open(manifest_parent, os.O_RDONLY | directory_flag | nofollow | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_CLOEXEC", 0))
    manifest_fd = os.open(manifest_name, os.O_RDONLY | nofollow | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_CLOEXEC", 0), dir_fd=manifest_parent_fd)
    manifest_stat = os.fstat(manifest_fd)
    manifest_path_stat = os.stat(manifest_name, dir_fd=manifest_parent_fd, follow_symlinks=False)
    if (
        not stat.S_ISREG(manifest_stat.st_mode)
        or manifest_stat.st_uid != expected_uid
        or stat.S_IMODE(manifest_stat.st_mode) != 0o600
        or identity(manifest_stat) != expected_manifest_inode
        or identity(manifest_path_stat) != expected_manifest_inode
    ):
        fail("manifest identity/owner/mode changed")
    os.lseek(manifest_fd, 0, os.SEEK_SET)
    data = b""
    while True:
        chunk = os.read(manifest_fd, 65536)
        if not chunk:
            break
        data += chunk
    try:
        fields = data.decode("ascii").splitlines()
    except UnicodeDecodeError:
        fields = []
    candidate_record = fields[0].split("\t") if len(fields) == 1 else []
    record = candidate_record
    if (
        len(fields) != 1
        or (record and record[0] == "PENDING" and len(record) != 6)
        or (record and record[0] == "READY" and len(record) != 7)
        or not record
        or record[0] not in {"PENDING", "READY"}
    ):
        record = ["PARTIAL"]
    if record[0] == "PARTIAL":
        temp_parent_fd = os.open(temp_parent, os.O_RDONLY | directory_flag | nofollow | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_CLOEXEC", 0))
        try:
            try:
                os.stat(expected_temp_name, dir_fd=temp_parent_fd, follow_symlinks=False)
            except FileNotFoundError:
                pass
            else:
                if not expected_temp_identity:
                    fail("partial manifest temp identity is unavailable")
                unlink_exact_temp(
                    temp_parent_fd,
                    expected_temp_name,
                    {0o600},
                    expected_temp_identity,
                    1,
                )
        finally:
            os.close(temp_parent_fd)
            temp_parent_fd = -1
    elif record[0] == "PENDING":
        if len(record) != 6 or record[1] != expected_temp_name or (expected_temp_identity and record[2] != expected_temp_identity):
            fail("pending manifest record changed")
        expected_pending_identity = record[2]
        if not expected_temp_identity:
            expected_temp_identity = expected_pending_identity
        try:
            expected_pending_uid = int(record[3])
            expected_pending_mode = int(record[4], 8)
            expected_pending_nlink = int(record[5])
        except ValueError:
            fail("pending temp metadata is invalid")
        if (
            expected_pending_uid != expected_uid
            or expected_pending_mode != 0o600
            or expected_pending_nlink != 1
        ):
            fail("pending temp owner/mode/nlink is invalid")
        temp_parent_fd = os.open(temp_parent, os.O_RDONLY | directory_flag | nofollow | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_CLOEXEC", 0))
        try:
            try:
                pending_stat = os.stat(expected_temp_name, dir_fd=temp_parent_fd, follow_symlinks=False)
            except FileNotFoundError:
                pass
            else:
                pending_mode = stat.S_IMODE(pending_stat.st_mode)
                if pending_mode & 0o022:
                    fail("pending temp became writable")
                unlink_exact_temp(
                    temp_parent_fd,
                    expected_temp_name,
                    {expected_pending_mode, pending_mode},
                    expected_pending_identity,
                    expected_pending_nlink,
                )
        finally:
            os.close(temp_parent_fd)
            temp_parent_fd = -1
    elif record[0] == "READY":
        if len(record) != 7 or record[1] != expected_temp_name or record[6] != expected_child_pid:
            fail("ready manifest record changed")
        expected_temp_inode = record[2]
        try:
            expected_temp_uid = int(record[3])
            expected_temp_mode = int(record[4], 8)
            expected_temp_nlink = int(record[5])
            int(record[6])
        except ValueError:
            fail("ready temp metadata is invalid")
        if (
            expected_temp_uid != expected_uid
            or expected_temp_mode & 0o022
            or expected_temp_nlink != 1
            or (expected_temp_identity and expected_temp_inode != expected_temp_identity)
        ):
            fail("ready temp owner/mode/nlink is invalid")
        if not expected_temp_identity:
            expected_temp_identity = expected_temp_inode
        temp_parent_fd = os.open(temp_parent, os.O_RDONLY | directory_flag | nofollow | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_CLOEXEC", 0))
        try:
            try:
                os.stat(expected_temp_name, dir_fd=temp_parent_fd, follow_symlinks=False)
            except FileNotFoundError:
                if not remove_unique_internal_capture(
                    temp_parent_fd,
                    expected_temp_inode,
                    expected_temp_mode,
                    expected_temp_nlink,
                ) and not target_has_published_identity(
                    temp_parent_fd,
                    expected_temp_inode,
                    expected_temp_mode,
                    expected_temp_nlink,
                ):
                    fail("ready temp basename is absent without a published target or exact capture")
            else:
                unlink_exact_temp(
                    temp_parent_fd,
                    expected_temp_name,
                    {expected_temp_mode},
                    expected_temp_inode,
                    expected_temp_nlink,
            )
        finally:
            os.close(temp_parent_fd)
            temp_parent_fd = -1
    else:
        fail("manifest state is invalid")
    current_manifest = os.fstat(manifest_fd)
    current_manifest_path = os.stat(manifest_name, dir_fd=manifest_parent_fd, follow_symlinks=False)
    if identity(current_manifest) != expected_manifest_inode or identity(current_manifest_path) != expected_manifest_inode:
        fail("manifest identity changed before retirement")
    os.unlink(manifest_name, dir_fd=manifest_parent_fd)
    os.fsync(manifest_parent_fd)
finally:
    if temp_parent_fd >= 0:
        os.close(temp_parent_fd)
    if manifest_fd >= 0:
        os.close(manifest_fd)
    if manifest_parent_fd >= 0:
        os.close(manifest_parent_fd)
PY
	cleanup_stage_identity_manifest "$identity_manifest_path" "$temp_name" "$temp_identity" || return 125
	cleanup_stage_anchor "$anchor_path" "$anchor_inode" "$anchor_nonce" "$temp_parent" "$temp_name" "$temp_identity" || return 125
	active_stage_temp_name=""
	active_stage_temp_parent=""
	active_stage_temp_inode=""
	active_stage_temp_target_name=""
	active_stage_temp_manifest=""
	active_stage_temp_manifest_inode=""
	active_stage_temp_identity_manifest=""
	active_stage_temp_anchor=""
	active_stage_temp_anchor_inode=""
	active_stage_temp_nonce=""
	active_stage_temp_child_pid=""
	pending_stage_temp_name=""
	pending_stage_temp_parent=""
	pending_stage_temp_inode=""
	pending_stage_temp_target_name=""
	pending_stage_temp_manifest=""
	pending_stage_temp_manifest_inode=""
	pending_stage_temp_identity_manifest=""
	pending_stage_temp_anchor=""
	pending_stage_temp_anchor_inode=""
	pending_stage_temp_nonce=""
}

prepare_stage_temp_manifest() {
	local manifest_parent manifest_base temp_parent temp_name target_name manifest_path identity_manifest_path anchor_path anchor_inode nonce anchor_record
	temp_parent="$(dirname "$2")"
	temp_name=".u04_same_state_stage.$$.$RANDOM"
	target_name="$(basename "$2")"
	[[ -n "$target_name" && "$target_name" != "." && "$target_name" != ".." && "$target_name" != *"/"* ]] || return 125
	while [[ -e "$temp_parent/$temp_name" || -L "$temp_parent/$temp_name" ]]; do
		temp_name=".u04_same_state_stage.$$.$RANDOM"
	done
	manifest_path="${TSURI_TITLE_EXTERIOR_STAGE_TEMP_MANIFEST:-$capture_root/.u04_same_state_stage_manifest.$$.$RANDOM}"
	identity_manifest_path="$manifest_path.identity"
	anchor_path="$identity_manifest_path.anchor"
	nonce="$(python3 -c 'import secrets; print(secrets.token_hex(16))')" || return 125
	[[ "$nonce" =~ ^[0-9a-f]{32}$ ]] || return 125
	manifest_parent="$(dirname "$manifest_path")"
	manifest_base="$(basename "$manifest_path")"
	[[ "$manifest_base" =~ ^[A-Za-z0-9._-]+$ && -d "$manifest_parent" && ! -L "$manifest_parent" ]] || return 125
	if [[ -n "${TSURI_TITLE_EXTERIOR_STAGE_TEMP_MANIFEST:-}" ]]; then
		local fixture_root_path="${TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT:-}"
		title_exterior_is_owned_fixture_root "$fixture_root_path" || return 125
		[[ "$manifest_parent" == "$fixture_root_path" ]] || return 125
	else
		[[ "$manifest_parent" == "$capture_root" ]] || return 125
	fi
	[[ ! -e "$manifest_path" && ! -L "$manifest_path" && ! -e "$identity_manifest_path" && ! -L "$identity_manifest_path" && ! -e "$anchor_path" && ! -L "$anchor_path" ]] || return 125
	printf -v anchor_record 'PENDING\t%s\t%s' "$nonce" "$temp_name"
	title_exterior_create_durable_anchor_into anchor_inode "$anchor_path" "$anchor_record" || return 125
	local precreate_output precreate_status temp_identity manifest_identity
	# Publish every basename and parent before the helper can create either
	# artifact.  A signal or helper KILL can therefore recover temp-only,
	# manifest-only, or both-partial states without guessing a pathname.
	pending_stage_temp_name="$temp_name"
	pending_stage_temp_parent="$temp_parent"
	pending_stage_temp_inode=""
	pending_stage_temp_target_name="$target_name"
	pending_stage_temp_manifest="$manifest_path"
	pending_stage_temp_manifest_inode=""
	pending_stage_temp_identity_manifest="$identity_manifest_path"
	pending_stage_temp_anchor="$anchor_path"
	pending_stage_temp_anchor_inode="$anchor_inode"
	pending_stage_temp_nonce="$nonce"
	set +e
	precreate_output="$(python3 - "$manifest_path" "$temp_parent" "$temp_name" "$identity_manifest_path" "$anchor_path" "$nonce" "$anchor_inode" <<'PY'
import os
import re
import stat
import sys
from pathlib import Path

manifest = Path(sys.argv[1])
temp_parent = Path(sys.argv[2])
temp_name = sys.argv[3]
identity_manifest = Path(sys.argv[4])
anchor = Path(sys.argv[5])
nonce = sys.argv[6]
expected_anchor = tuple(int(part) for part in sys.argv[7].split(":", 1))
import time
nofollow = getattr(os, "O_NOFOLLOW", 0)
directory_flag = getattr(os, "O_DIRECTORY", 0)
cloexec = getattr(os, "O_CLOEXEC", 0)
manifest_parent = manifest.parent
manifest_name = manifest.name
identity_manifest_name = identity_manifest.name
if (not re.fullmatch(r"[A-Za-z0-9._-]+", temp_name)
        or not re.fullmatch(r"[A-Za-z0-9._-]+", manifest_name)
        or identity_manifest.parent != manifest_parent
        or not re.fullmatch(r"[A-Za-z0-9._-]+", identity_manifest_name)):
    raise SystemExit(125)
temp_parent_fd = -1
manifest_parent_fd = -1
temp_fd = -1
manifest_fd = -1
identity_fd = -1
anchor_fd = -1
temp_identity = None
manifest_identity = None
success = False
cleanup_error = None


def identity(value: os.stat_result) -> str:
    return f"{value.st_dev}:{value.st_ino}"


def wait_precreate_gate(env_name: str) -> None:
    gate_name = os.environ.get(env_name, "")
    if not gate_name:
        return
    gate = Path(gate_name)
    gate_fd = os.open(gate, os.O_WRONLY | nofollow | nonblock | cloexec)
    try:
        os.ftruncate(gate_fd, 0)
        os.write(gate_fd, f"{os.getpid()}\n".encode("ascii"))
        os.fsync(gate_fd)
    finally:
        os.close(gate_fd)
    while gate.exists() or gate.is_symlink():
        time.sleep(0.05)


def unlink_if_owned(fd: int, name: str, expected: str, parent_fd: int) -> bool:
    if fd < 0:
        return True
    current = os.fstat(fd)
    current_path = os.stat(name, dir_fd=parent_fd, follow_symlinks=False)
    if (
        stat.S_ISREG(current.st_mode)
        and current.st_uid == os.getuid()
        and current.st_nlink == 1
        and identity(current) == expected
        and identity(current_path) == expected
    ):
        os.unlink(name, dir_fd=parent_fd)
        return True
    return False


try:
    temp_parent_fd = os.open(temp_parent, os.O_RDONLY | directory_flag | nofollow | getattr(os, "O_NONBLOCK", 0) | cloexec)
    manifest_parent_fd = os.open(manifest_parent, os.O_RDONLY | directory_flag | nofollow | getattr(os, "O_NONBLOCK", 0) | cloexec)
    anchor_fd = os.open(anchor.name, os.O_RDWR | nofollow | nonblock | cloexec, dir_fd=manifest_parent_fd)
    anchor_stat = os.fstat(anchor_fd)
    anchor_path_stat = os.stat(anchor.name, dir_fd=manifest_parent_fd, follow_symlinks=False)
    if ((anchor_stat.st_dev, anchor_stat.st_ino) != expected_anchor
            or (anchor_path_stat.st_dev, anchor_path_stat.st_ino) != expected_anchor
            or os.pread(anchor_fd, 4096, 0).decode("ascii").rstrip("\n") != f"PENDING\t{nonce}\t{temp_name}"):
        raise RuntimeError("same-state precreate durable anchor changed")
    temp_fd = os.open(
        temp_name,
        os.O_RDWR | os.O_CREAT | os.O_EXCL | nofollow | nonblock | cloexec,
        0o600,
        dir_fd=temp_parent_fd,
    )
    temp_stat = os.fstat(temp_fd)
    temp_identity = identity(temp_stat)
    if (
        not stat.S_ISREG(temp_stat.st_mode)
        or temp_stat.st_uid != os.getuid()
        or stat.S_IMODE(temp_stat.st_mode) != 0o600
        or temp_stat.st_nlink != 1
    ):
        raise RuntimeError("same-state precreated temp identity is invalid")
    os.ftruncate(anchor_fd, 0)
    os.lseek(anchor_fd, 0, os.SEEK_SET)
    os.write(anchor_fd, f"READY\t{nonce}\t{temp_name}\t{temp_identity}\t{os.getuid()}\t0600\t1".encode("ascii"))
    os.fsync(anchor_fd)
    os.fsync(manifest_parent_fd)
    wait_precreate_gate("TSURI_TITLE_EXTERIOR_STAGE_PRECREATE_ANCHOR_GATE")
    identity_fd = os.open(
        identity_manifest_name,
        os.O_RDWR | os.O_CREAT | os.O_EXCL | nofollow | nonblock | cloexec,
        0o600,
        dir_fd=manifest_parent_fd,
    )
    identity_stat = os.fstat(identity_fd)
    identity_path_stat = os.stat(identity_manifest_name, dir_fd=manifest_parent_fd, follow_symlinks=False)
    if (
        not stat.S_ISREG(identity_stat.st_mode)
        or identity_stat.st_uid != os.getuid()
        or stat.S_IMODE(identity_stat.st_mode) != 0o600
        or identity_stat.st_nlink != 1
        or identity_path_stat.st_nlink != 1
        or identity(identity_stat) != identity(identity_path_stat)
    ):
        raise RuntimeError("same-state precreate identity manifest is invalid")
    identity_payload = (
        f"PENDING{chr(9)}{temp_name}{chr(9)}{temp_identity}{chr(9)}"
        f"{os.getuid()}{chr(9)}0600{chr(9)}1{chr(10)}"
    ).encode("ascii")
    os.write(identity_fd, identity_payload)
    os.fsync(identity_fd)
    os.fsync(manifest_parent_fd)
    os.ftruncate(anchor_fd, 0)
    os.lseek(anchor_fd, 0, os.SEEK_SET)
    os.write(anchor_fd, f"IDENTITY\t{nonce}\t{temp_name}\t{temp_identity}\t{os.getuid()}\t0600\t1\t{identity_manifest_name}\t{identity(identity_stat)}\t0600\t1".encode("ascii"))
    os.fsync(anchor_fd)
    os.fsync(manifest_parent_fd)
    wait_precreate_gate("TSURI_TITLE_EXTERIOR_STAGE_PRECREATE_TEMP_GATE")
    manifest_fd = os.open(
        manifest_name,
        os.O_WRONLY | os.O_CREAT | os.O_EXCL | nofollow | nonblock | cloexec,
        0o600,
        dir_fd=manifest_parent_fd,
    )
    manifest_stat = os.fstat(manifest_fd)
    manifest_identity = identity(manifest_stat)
    if (
        not stat.S_ISREG(manifest_stat.st_mode)
        or manifest_stat.st_uid != os.getuid()
        or stat.S_IMODE(manifest_stat.st_mode) != 0o600
        or manifest_stat.st_nlink != 1
    ):
        raise RuntimeError("same-state temp manifest identity is invalid")
    payload = (
        f"PENDING{chr(9)}{temp_name}{chr(9)}{temp_identity}{chr(9)}"
        f"{os.getuid()}{chr(9)}0600{chr(9)}1{chr(10)}"
    ).encode("ascii")
    partial_mode = os.environ.get("TSURI_TITLE_EXTERIOR_STAGE_PRECREATE_PARTIAL_MODE", "")
    if partial_mode == "empty-manifest":
        wait_precreate_gate("TSURI_TITLE_EXTERIOR_STAGE_PRECREATE_MANIFEST_GATE")
    elif partial_mode == "partial-manifest":
        partial_payload = payload[: max(1, len(payload) // 2)]
        os.write(manifest_fd, partial_payload)
        os.fsync(manifest_fd)
        wait_precreate_gate("TSURI_TITLE_EXTERIOR_STAGE_PRECREATE_MANIFEST_GATE")
    elif partial_mode == "manifest-only":
        written = 0
        while written < len(payload):
            written += os.write(manifest_fd, payload[written:])
        os.fsync(manifest_fd)
        os.unlink(temp_name, dir_fd=temp_parent_fd)
        os.fsync(temp_parent_fd)
        wait_precreate_gate("TSURI_TITLE_EXTERIOR_STAGE_PRECREATE_MANIFEST_GATE")
    else:
        wait_precreate_gate("TSURI_TITLE_EXTERIOR_STAGE_PRECREATE_MANIFEST_GATE")
    if partial_mode in {"empty-manifest", "partial-manifest"}:
        if partial_mode == "partial-manifest":
            pass
    else:
        written = 0
        while written < len(payload) and partial_mode != "manifest-only":
            written += os.write(manifest_fd, payload[written:])
    os.fsync(manifest_fd)
    os.fsync(temp_parent_fd)
    os.fsync(manifest_parent_fd)
    os.ftruncate(anchor_fd, 0)
    os.lseek(anchor_fd, 0, os.SEEK_SET)
    os.write(anchor_fd, f"COMPLETE\t{nonce}\t{temp_name}\t{temp_identity}\t{os.getuid()}\t0600\t1\t{identity_manifest_name}\t{identity(identity_stat)}\t0600\t1\t{manifest_name}\t{manifest_identity}\t0600\t1".encode("ascii"))
    os.fsync(anchor_fd)
    os.fsync(manifest_parent_fd)
    print(f"{temp_identity}\t{manifest_identity}")
    success = True
finally:
    if not success:
        try:
            if manifest_fd >= 0 and manifest_identity is not None:
                if not unlink_if_owned(manifest_fd, manifest_name, manifest_identity, manifest_parent_fd):
                    raise RuntimeError("same-state precreate manifest cleanup identity mismatch")
                os.fsync(manifest_parent_fd)
        except Exception as error:
            cleanup_error = error
        try:
            if temp_fd >= 0 and temp_identity is not None:
                if not unlink_if_owned(temp_fd, temp_name, temp_identity, temp_parent_fd):
                    raise RuntimeError("same-state precreate temp cleanup identity mismatch")
                os.fsync(temp_parent_fd)
        except Exception as error:
            if cleanup_error is None:
                cleanup_error = error
    if manifest_fd >= 0:
        os.close(manifest_fd)
    if identity_fd >= 0:
        os.close(identity_fd)
    if temp_fd >= 0:
        os.close(temp_fd)
    if anchor_fd >= 0:
        os.close(anchor_fd)
    if manifest_parent_fd >= 0:
        os.close(manifest_parent_fd)
    if temp_parent_fd >= 0:
        os.close(temp_parent_fd)
    if cleanup_error is not None:
        raise RuntimeError("same-state precreate cleanup failed") from cleanup_error
PY
)"
	precreate_status=$?
	set -e
	if [[ "$precreate_status" != "0" || ! "$precreate_output" =~ ^[0-9]+:[0-9]+$'\t'[0-9]+:[0-9]+$ ]]; then
		if recover_stage_pending_identity "$manifest_path" "$temp_parent" "$temp_name" "$identity_manifest_path"; then
			temp_identity="$pending_stage_temp_inode"
			manifest_identity="$pending_stage_temp_manifest_inode"
		fi
		echo "same-state precreate helper failed before parent identity assignment: rc=$precreate_status" >&2
		return 125
	fi
	temp_identity="${precreate_output%%$'\t'*}"
	manifest_identity="${precreate_output#*$'\t'}"
	if ! prepare_stage_precreate_assignment_hook; then
		pending_stage_temp_name="$temp_name"
		pending_stage_temp_parent="$temp_parent"
		pending_stage_temp_inode="$temp_identity"
		pending_stage_temp_target_name="$target_name"
		pending_stage_temp_manifest="$manifest_path"
			pending_stage_temp_manifest_inode="$manifest_identity"
			pending_stage_temp_identity_manifest="$identity_manifest_path"
			pending_stage_temp_anchor="$anchor_path"
			pending_stage_temp_anchor_inode="$anchor_inode"
			pending_stage_temp_nonce="$nonce"
		return 125
	fi
	if ! wait_stage_precreate_assignment_hook; then
		pending_stage_temp_name="$temp_name"
		pending_stage_temp_parent="$temp_parent"
		pending_stage_temp_inode="$temp_identity"
		pending_stage_temp_target_name="$target_name"
		pending_stage_temp_manifest="$manifest_path"
			pending_stage_temp_manifest_inode="$manifest_identity"
			pending_stage_temp_identity_manifest="$identity_manifest_path"
			pending_stage_temp_anchor="$anchor_path"
			pending_stage_temp_anchor_inode="$anchor_inode"
			pending_stage_temp_nonce="$nonce"
		return 125
	fi
	pending_stage_temp_name="$temp_name"
	pending_stage_temp_parent="$temp_parent"
	pending_stage_temp_inode="$temp_identity"
	pending_stage_temp_target_name="$target_name"
	pending_stage_temp_manifest="$manifest_path"
	pending_stage_temp_manifest_inode="$manifest_identity"
	pending_stage_temp_identity_manifest="$identity_manifest_path"
	pending_stage_temp_anchor="$anchor_path"
	pending_stage_temp_anchor_inode="$anchor_inode"
	pending_stage_temp_nonce="$nonce"
	active_stage_temp_name="$pending_stage_temp_name"
	active_stage_temp_parent="$pending_stage_temp_parent"
	active_stage_temp_inode="$pending_stage_temp_inode"
	active_stage_temp_target_name="$pending_stage_temp_target_name"
	active_stage_temp_manifest="$pending_stage_temp_manifest"
	active_stage_temp_manifest_inode="$pending_stage_temp_manifest_inode"
	active_stage_temp_identity_manifest="$pending_stage_temp_identity_manifest"
	active_stage_temp_anchor="$pending_stage_temp_anchor"
	active_stage_temp_anchor_inode="$pending_stage_temp_anchor_inode"
	active_stage_temp_nonce="$pending_stage_temp_nonce"
	pending_stage_temp_name=""
	pending_stage_temp_parent=""
	pending_stage_temp_inode=""
	pending_stage_temp_target_name=""
	pending_stage_temp_manifest=""
	pending_stage_temp_manifest_inode=""
	pending_stage_temp_identity_manifest=""
	pending_stage_temp_anchor=""
	pending_stage_temp_anchor_inode=""
	pending_stage_temp_nonce=""
}

if [[ "${TSURI_TITLE_EXTERIOR_RESOURCE_PROBE:-}" == "precreate" ]]; then
	prepare_stage_temp_manifest "$1" "$2"
	exit $?
fi
if [[ "${TSURI_TITLE_EXTERIOR_RESOURCE_PROBE:-}" == "cleanup-precreate" ]]; then
	active_stage_temp_name="$1"
	active_stage_temp_parent="$2"
	active_stage_temp_inode="$3"
	active_stage_temp_manifest="$4"
	active_stage_temp_manifest_inode="$5"
	active_stage_temp_identity_manifest="$6"
	active_stage_temp_anchor="$7"
	active_stage_temp_anchor_inode="$8"
	active_stage_temp_nonce="$9"
	cleanup_stage_temp_manifest
	exit $?
fi

register_stage_child() {
	local pid="$1" current_start current_parent current_pgid current_command previous_start="" previous_parent="" previous_pgid=""
	[[ "$pid" =~ ^[0-9]+$ ]] || return 125
	active_stage_launch_pid="$pid"
	active_stage_pid=""
	active_stage_start=""
	active_stage_parent=""
	active_stage_pgid=""
	active_stage_command=""
	for _register_try in $(seq 1 20); do
		if kill -0 "$pid" 2>/dev/null; then
			current_start="$(ps -o lstart= -p "$pid" 2>/dev/null | sed 's/[[:space:]][[:space:]]*/ /g;s/^ *//;s/ *$//')"
			current_parent="$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')"
			current_pgid="$(ps -o pgid= -p "$pid" 2>/dev/null | tr -d ' ')"
			current_command="$(ps -o command= -p "$pid" 2>/dev/null | sed 's/^ *//;s/ *$//')"
			if [[ -n "$current_start" && "$current_parent" == "$$" && -n "$current_pgid" && -n "$current_command" && "$current_start" == "$previous_start" && "$current_parent" == "$previous_parent" && "$current_pgid" == "$previous_pgid" ]]; then
				active_stage_pid="$pid"
				active_stage_start="$current_start"
				active_stage_parent="$current_parent"
				active_stage_pgid="$current_pgid"
				active_stage_command="$current_command"
				return 0
			fi
			previous_start="$current_start"
			previous_parent="$current_parent"
			previous_pgid="$current_pgid"
		fi
		sleep 0.01
	done
	return 125
}

cleanup_launch_pending_stage_child() {
	local pid="$active_stage_launch_pid" current_parent current_state
	[[ -n "$pid" ]] || return 0
	[[ "$pid" =~ ^[0-9]+$ ]] || return 125
	if ! kill -0 "$pid" 2>/dev/null; then
		wait "$pid" 2>/dev/null || true
		clear_stage_child
		return 0
	fi
	current_parent="$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')"
	current_state="$(ps -o stat= -p "$pid" 2>/dev/null | tr -d ' ')"
	[[ "$current_parent" == "$$" && -n "$current_state" ]] || return 125
	if [[ "$current_state" == *Z* ]]; then
		wait "$pid" 2>/dev/null || true
		clear_stage_child
		return 0
	fi
	kill -TERM "$pid" 2>/dev/null || true
	for _wait in $(seq 1 100); do
		if ! kill -0 "$pid" 2>/dev/null; then
			wait "$pid" 2>/dev/null || true
			clear_stage_child
			return 0
		fi
		current_parent="$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')"
		current_state="$(ps -o stat= -p "$pid" 2>/dev/null | tr -d ' ')"
		[[ "$current_parent" == "$$" && -n "$current_state" ]] || return 125
		if [[ "$current_state" == *Z* ]]; then
			wait "$pid" 2>/dev/null || true
			clear_stage_child
			return 0
		fi
		sleep 0.02
	done
	current_parent="$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')"
	current_state="$(ps -o stat= -p "$pid" 2>/dev/null | tr -d ' ')"
	[[ "$current_parent" == "$$" && "$current_state" != *Z* && -n "$current_state" ]] || return 125
	kill -KILL "$pid" 2>/dev/null || true
	wait "$pid" 2>/dev/null || true
	if kill -0 "$pid" 2>/dev/null; then
		echo "same-state launch-pending child remained live; preserving diagnostics: pid=$pid" >&2
		return 125
	fi
	clear_stage_child
}

stage_child_identity_matches() {
	local allow_zombie="${1:-0}" current_start current_parent current_pgid current_state
	[[ -n "$active_stage_pid" ]] || return 1
	kill -0 "$active_stage_pid" 2>/dev/null || return 1
	current_start="$(ps -o lstart= -p "$active_stage_pid" 2>/dev/null | sed 's/[[:space:]][[:space:]]*/ /g;s/^ *//;s/ *$//')"
	current_parent="$(ps -o ppid= -p "$active_stage_pid" 2>/dev/null | tr -d ' ')"
	current_pgid="$(ps -o pgid= -p "$active_stage_pid" 2>/dev/null | tr -d ' ')"
	current_state="$(ps -o stat= -p "$active_stage_pid" 2>/dev/null | tr -d ' ')"
	[[ "$current_start" == "$active_stage_start" && "$current_parent" == "$active_stage_parent" && "$current_parent" == "$$" && "$current_pgid" == "$active_stage_pgid" && ( "$allow_zombie" == "1" || "$current_state" != *Z* ) ]]
}

stage_child_is_zombie() {
	local current_state
	[[ -n "$active_stage_pid" ]] || return 1
	kill -0 "$active_stage_pid" 2>/dev/null || return 1
	current_state="$(ps -o stat= -p "$active_stage_pid" 2>/dev/null | tr -d ' ')"
	[[ "$current_state" == *Z* ]]
}

stage_child_zombie_identity_matches() {
	local current_start current_pgid current_state
	[[ -n "$active_stage_pid" ]] || return 1
	kill -0 "$active_stage_pid" 2>/dev/null || return 1
	current_start="$(ps -o lstart= -p "$active_stage_pid" 2>/dev/null | sed 's/[[:space:]][[:space:]]*/ /g;s/^ *//;s/ *$//')"
	current_pgid="$(ps -o pgid= -p "$active_stage_pid" 2>/dev/null | tr -d ' ')"
	current_state="$(ps -o stat= -p "$active_stage_pid" 2>/dev/null | tr -d ' ')"
	[[ "$current_start" == "$active_stage_start" && "$current_pgid" == "$active_stage_pgid" && "$current_state" == *Z* ]]
}

clear_stage_child() {
	active_stage_pid=""
	active_stage_launch_pid=""
	active_stage_start=""
	active_stage_parent=""
	active_stage_pgid=""
	active_stage_command=""
}

cleanup_active_stage_child() {
	local pid="$active_stage_pid" current_command
	if [[ -z "$pid" && -n "$active_stage_launch_pid" ]]; then
		cleanup_launch_pending_stage_child
		return $?
	fi
	[[ -n "$pid" ]] || return 0
	if ! kill -0 "$pid" 2>/dev/null; then
		wait "$pid" 2>/dev/null || true
		clear_stage_child
		return 0
	fi
	if stage_child_is_zombie; then
		if stage_child_identity_matches 1 || stage_child_zombie_identity_matches; then
			wait "$pid" 2>/dev/null || true
			clear_stage_child
			return 0
		fi
		current_command="$(ps -o command= -p "$pid" 2>/dev/null | sed 's/^ *//;s/ *$//')"
		echo "same-state active stage zombie identity mismatch; preserving diagnostics: pid=$pid command=$current_command" >&2
		return 125
	fi
	if ! stage_child_identity_matches; then
		current_command="$(ps -o command= -p "$pid" 2>/dev/null | sed 's/^ *//;s/ *$//')"
		echo "same-state active stage child identity mismatch; preserving diagnostics: pid=$pid start=$active_stage_start ppid=$active_stage_parent pgid=$active_stage_pgid command=$current_command" >&2
		return 125
	fi
	kill -TERM "$pid" 2>/dev/null || true
	for _wait in $(seq 1 100); do
		if ! kill -0 "$pid" 2>/dev/null; then
			wait "$pid" 2>/dev/null || true
			clear_stage_child
			return 0
		fi
		if stage_child_is_zombie; then
			if stage_child_identity_matches 1 || stage_child_zombie_identity_matches; then
				wait "$pid" 2>/dev/null || true
				clear_stage_child
				return 0
			fi
			current_command="$(ps -o command= -p "$pid" 2>/dev/null | sed 's/^ *//;s/ *$//')"
			echo "same-state active stage zombie changed identity; preserving diagnostics: pid=$pid command=$current_command" >&2
			return 125
		fi
		sleep 0.02
	done
	if ! stage_child_identity_matches; then
		echo "same-state active stage child changed while terminating; preserving diagnostics: pid=$pid" >&2
		return 125
	fi
	kill -KILL "$pid" 2>/dev/null || true
	wait "$pid" 2>/dev/null || true
	if kill -0 "$pid" 2>/dev/null; then
		echo "same-state active stage child remained live; preserving diagnostics: pid=$pid" >&2
		return 125
	fi
	clear_stage_child
}

cleanup_stage_child_pid_file() {
	local pid_file="${TSURI_TITLE_EXTERIOR_STAGE_CHILD_PID_FILE:-}" fixture_root_path pid_parent pid_base
	[[ -n "$pid_file" ]] || return 0
	fixture_root_path="${TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT:-}"
	title_exterior_is_owned_fixture_root "$fixture_root_path" || return 125
	pid_parent="$(dirname "$pid_file")"
	pid_base="$(basename "$pid_file")"
	[[ "$pid_parent" == "$fixture_root_path" && "$pid_base" =~ ^[A-Za-z0-9._-]+$ ]] || return 125
	[[ ! -e "$pid_file" && ! -L "$pid_file" ]] && return 0
	[[ -f "$pid_file" && ! -L "$pid_file" ]] || return 125
	unlink "$pid_file"
}

stage_and_atomic_replace_locked() {
	local source_path="$1" target_path="$2" gate_path="${3:-}" helper="$ROOT/tools/title_exterior_atomic_publish.py"
	local stage_child_pid_file="${TSURI_TITLE_EXTERIOR_STAGE_CHILD_PID_FILE:-}" stage_pid stage_status=0
	# This background Python child is owned by this cooperative helper; arbitrary
	# same-UID mutators are outside the contract. Its PID/start/ppid/pgid identity
	# remains globally tracked until wait/reap completes.
	if [[ -n "$stage_child_pid_file" ]]; then
		local stage_fixture_root="${TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT:-}" stage_pid_parent stage_pid_base
		stage_pid_parent="$(dirname "$stage_child_pid_file")"
		stage_pid_base="$(basename "$stage_child_pid_file")"
		title_exterior_is_owned_fixture_root "$stage_fixture_root" || return 125
		[[ "$stage_pid_parent" == "$stage_fixture_root" && "$stage_pid_base" =~ ^[A-Za-z0-9._-]+$ && ! -e "$stage_child_pid_file" && ! -L "$stage_child_pid_file" ]] || return 125
	fi
	deferred_stage_signal=""
	stage_signal_delivery=0
	stage_precreate_assigning=1
	if ! prepare_stage_temp_manifest "$source_path" "$target_path"; then
		stage_precreate_assigning=0
		if [[ -n "$deferred_stage_signal" ]]; then
			stage_signal_delivery=1
			cleanup_capture "$deferred_stage_signal"
		fi
		return 125
	fi
	stage_precreate_assigning=0
	if [[ -n "$deferred_stage_signal" ]]; then
		stage_signal_delivery=1
		cleanup_capture "$deferred_stage_signal"
	fi
	stage_spawn_registering=1
	python3 - \
		"$source_path" "$target_path" "$gate_path" \
		"$TITLE_EXTERIOR_EVIDENCE_LOCK_DIR" \
		"$TITLE_EXTERIOR_EVIDENCE_LOCK_TOKEN_FILE" \
		"$TITLE_EXTERIOR_EVIDENCE_LOCK_MUTEX_PATH" \
		"$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_PID" \
		"$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_TOKEN" \
		"$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_INODE" \
		"$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_TOKEN_INODE" \
		"$helper" \
		"$active_stage_temp_name" \
		"$active_stage_temp_inode" \
		"$active_stage_temp_manifest" \
		"$active_stage_temp_manifest_inode" <<'PY' &
import importlib.util
import os
import re
import signal
import stat
import sys
import time
from pathlib import Path


class _Interrupted(Exception):
    def __init__(self, signum: int) -> None:
        super().__init__(f"same-state staging interrupted ({signum})")
        self.code = 128 + signum


_pending_signum: int | None = None


def _handle_signal(signum: int, _frame: object) -> None:
    global _pending_signum
    if (
        signum == signal.SIGTERM
        and os.environ.get("TSURI_TITLE_EXTERIOR_STAGE_IGNORE_TERM") == "1"
        and os.environ.get("TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE") == "1"
    ):
        return
    if _pending_signum is None:
        _pending_signum = signum


def _checkpoint() -> None:
    global _pending_signum
    if _pending_signum is not None:
        signum = _pending_signum
        _pending_signum = None
        raise _Interrupted(signum)


def _discard_pending_after_commit() -> None:
    global _pending_signum
    _pending_signum = None


def _load_helper(path: Path):
    spec = importlib.util.spec_from_file_location("title_exterior_atomic_publish", path.resolve())
    module = importlib.util.module_from_spec(spec)
    assert spec.loader is not None
    spec.loader.exec_module(module)
    return module


def _assert_hook_entry(
    fd: int,
    path: Path,
    expected: os.stat_result,
    expected_mode: int,
    label: str,
) -> None:
    fd_stat = os.fstat(fd)
    path_stat = os.stat(path, follow_symlinks=False)
    if (
        not stat.S_ISREG(fd_stat.st_mode)
        or fd_stat.st_uid != os.getuid()
        or stat.S_IMODE(fd_stat.st_mode) != expected_mode
        or (fd_stat.st_dev, fd_stat.st_ino) != (expected.st_dev, expected.st_ino)
        or (path_stat.st_dev, path_stat.st_ino) != (expected.st_dev, expected.st_ino)
        or stat.S_IMODE(path_stat.st_mode) != expected_mode
    ):
        raise RuntimeError(f"same-state {label} identity changed")


def _write_stage_manifest(
    path: Path,
    expected_identity: str,
    temp_name: str,
    temp_identity: tuple[int, int],
    temp_mode: int,
    temp_nlink: int,
) -> None:
    nofollow = getattr(os, "O_NOFOLLOW", 0)
    cloexec = getattr(os, "O_CLOEXEC", 0)
    fd = -1
    try:
        fd = os.open(path, os.O_WRONLY | nofollow | cloexec)
        fd_stat = os.fstat(fd)
        path_stat = os.stat(path, follow_symlinks=False)
        if (
            not stat.S_ISREG(fd_stat.st_mode)
            or fd_stat.st_uid != os.getuid()
            or stat.S_IMODE(fd_stat.st_mode) != 0o600
            or (fd_stat.st_dev, fd_stat.st_ino) != (path_stat.st_dev, path_stat.st_ino)
            or f"{fd_stat.st_dev}:{fd_stat.st_ino}" != expected_identity
        ):
            raise RuntimeError("same-state stage manifest identity changed")
        payload = (
            f"READY\t{temp_name}\t{temp_identity[0]}:{temp_identity[1]}\t"
            f"{os.getuid()}\t{temp_mode:o}\t{temp_nlink}\t{os.getpid()}\n"
        ).encode("ascii")
        os.ftruncate(fd, 0)
        written = 0
        while written < len(payload):
            written += os.write(fd, payload[written:])
        os.fsync(fd)
    finally:
        if fd >= 0:
            os.close(fd)


def _create_stage_pause(
    marker_env: str,
    gate_env: str,
) -> tuple[Path, os.stat_result, int, Path, int, os.stat_result] | None:
    marker_name = os.environ.get(marker_env, "")
    if not marker_name:
        return None
    marker = Path(os.path.abspath(marker_name))
    gate = Path(os.path.abspath(os.environ.get(gate_env, "")))
    fixture_name = os.environ.get("TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT", "")
    fixture_root = Path(os.path.abspath(fixture_name))
    try:
        fixture_stat = os.stat(fixture_root, follow_symlinks=False)
    except OSError:
        fixture_stat = None
    if (
        os.environ.get("TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE") != "1"
        or not fixture_root.is_dir()
        or fixture_root.is_symlink()
        or fixture_root.parent != Path("/private/tmp")
        or not fixture_root.name.startswith("tsuri_title_")
        or fixture_stat is None
        or not stat.S_ISDIR(fixture_stat.st_mode)
        or fixture_stat.st_uid != os.getuid()
        or stat.S_IMODE(fixture_stat.st_mode) != 0o700
        or marker.parent != fixture_root
        or gate.parent != fixture_root
        or not re.fullmatch(r"[A-Za-z0-9._-]+", marker.name)
        or not re.fullmatch(r"[A-Za-z0-9._-]+", gate.name)
        or marker.exists()
        or marker.is_symlink()
        or not gate.is_file()
        or gate.is_symlink()
    ):
        raise RuntimeError("same-state staging pause files are invalid")
    marker_fd = -1
    gate_fd = -1
    try:
        marker_fd = os.open(
            marker,
            os.O_RDWR | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_CLOEXEC", 0),
            0o600,
        )
        os.fsync(marker_fd)
        marker_stat = os.fstat(marker_fd)
        _assert_hook_entry(marker_fd, marker, marker_stat, 0o600, "stage marker")
        gate_fd = os.open(
            gate,
            os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_CLOEXEC", 0),
        )
        gate_stat = os.fstat(gate_fd)
        if stat.S_IMODE(gate_stat.st_mode) & 0o022:
            raise RuntimeError("same-state stage gate is group/other writable")
        _assert_hook_entry(gate_fd, gate, gate_stat, stat.S_IMODE(gate_stat.st_mode), "stage gate")
        return marker, marker_stat, marker_fd, gate, gate_fd, gate_stat
    except Exception:
        if gate_fd >= 0:
            os.close(gate_fd)
        if marker_fd >= 0:
            os.close(marker_fd)
        raise


def _wait_stage_pause(
    pause_info: tuple[Path, os.stat_result, int, Path, int, os.stat_result] | None,
    interruptible: bool = True,
) -> None:
    if pause_info is None:
        if interruptible:
            _checkpoint()
        return
    marker, marker_stat, marker_fd, gate, gate_fd, gate_stat = pause_info
    for _ in range(600):
        if interruptible:
            _checkpoint()
        _assert_hook_entry(marker_fd, marker, marker_stat, 0o600, "stage marker")
        if not gate.exists() and not gate.is_symlink():
            return
        _assert_hook_entry(gate_fd, gate, gate_stat, stat.S_IMODE(gate_stat.st_mode), "stage gate")
        time.sleep(0.05)
    raise RuntimeError("same-state staging pause gate timed out")


def main() -> int:
    source_path = Path(sys.argv[1])
    target_path = Path(sys.argv[2])
    gate = Path(sys.argv[3]) if sys.argv[3] else None
    lock_path = Path(sys.argv[4])
    token_path = Path(sys.argv[5])
    mutex_path = Path(sys.argv[6])
    expected_pid = sys.argv[7]
    expected_token = sys.argv[8]
    expected_inode = sys.argv[9]
    expected_token_inode = sys.argv[10]
    helper_path = Path(sys.argv[11])
    stage_temp_name = sys.argv[12]
    stage_temp_identity = sys.argv[13]
    stage_temp_manifest = Path(sys.argv[14])
    stage_temp_manifest_inode = sys.argv[15]
    after_capture_gate_name = os.environ.get("TSURI_TITLE_EXTERIOR_STAGE_AFTER_CAPTURE_GATE", "")
    after_capture_ready_name = os.environ.get("TSURI_TITLE_EXTERIOR_STAGE_AFTER_CAPTURE_MARKER", "")
    after_capture_gate = Path(after_capture_gate_name) if after_capture_gate_name else None
    after_capture_ready = Path(after_capture_ready_name) if after_capture_ready_name else None
    module = _load_helper(helper_path)
    nofollow = getattr(os, "O_NOFOLLOW", 0)
    cloexec = getattr(os, "O_CLOEXEC", 0)
    source_parent_fd = -1
    source_fd = -1
    evidence_fd = -1
    temp_fd = -1
    temp_name = ""
    temp_identity: tuple[int, int] | None = None
    pause_info: tuple[Path, os.stat_result, int, Path, int, os.stat_result] | None = None
    precreate_pause_info: tuple[Path, os.stat_result, int, Path, int, os.stat_result] | None = None
    manifest_pause_info: tuple[Path, os.stat_result, int, Path, int, os.stat_result] | None = None
    post_pause_info: tuple[Path, os.stat_result, int, Path, int, os.stat_result] | None = None
    published = False

    try:
        source_parent_fd, source_chain = module._open_stable_directory_chain(source_path.parent)
        source_fd = os.open(source_path.name, os.O_RDONLY | nofollow | nonblock | cloexec, dir_fd=source_parent_fd)
        source_stat = os.fstat(source_fd)
        source_path_stat = os.stat(source_path.name, dir_fd=source_parent_fd, follow_symlinks=False)
        source_mode = stat.S_IMODE(source_stat.st_mode)
        if (
            not stat.S_ISREG(source_stat.st_mode)
            or source_stat.st_uid != os.getuid()
            or source_mode & 0o022
            or (source_stat.st_dev, source_stat.st_ino)
            != (source_path_stat.st_dev, source_path_stat.st_ino)
        ):
            raise RuntimeError("same-state stage source must be an owned non-writable regular file")
        module._assert_stable_directory_chain(source_parent_fd, source_path.parent, source_chain)

        evidence_fd, target_chain = module._open_stable_directory_chain(target_path.parent)
        target_stat = os.fstat(evidence_fd)
        target_path_stat = os.stat(target_path.parent, follow_symlinks=False)
        if (
            not stat.S_ISDIR(target_stat.st_mode)
            or target_stat.st_uid != os.getuid()
            or (target_stat.st_dev, target_stat.st_ino)
            != (target_path_stat.st_dev, target_path_stat.st_ino)
        ):
            raise RuntimeError("same-state evidence directory identity changed before staging")
        module._assert_stable_directory_chain(evidence_fd, target_path.parent, target_chain)

        if not re.fullmatch(r"[A-Za-z0-9._-]+", stage_temp_name):
            raise RuntimeError("same-state evidence staging temp name is invalid")
        if not re.fullmatch(r"[0-9]+:[0-9]+", stage_temp_identity):
            raise RuntimeError("same-state evidence staging temp identity is invalid")
        temp_fd = os.open(
            stage_temp_name,
            os.O_WRONLY | nofollow | cloexec,
            dir_fd=evidence_fd,
        )
        temp_name = stage_temp_name

        temp_stat = os.fstat(temp_fd)
        temp_path_stat = os.stat(stage_temp_name, dir_fd=evidence_fd, follow_symlinks=False)
        temp_identity = (temp_stat.st_dev, temp_stat.st_ino)
        if (
            not stat.S_ISREG(temp_stat.st_mode)
            or temp_stat.st_uid != os.getuid()
            or stat.S_IMODE(temp_stat.st_mode) != 0o600
            or temp_stat.st_nlink != 1
            or (temp_stat.st_dev, temp_stat.st_ino) != tuple(int(part) for part in stage_temp_identity.split(":"))
            or (temp_path_stat.st_dev, temp_path_stat.st_ino) != temp_identity
            or temp_path_stat.st_nlink != 1
        ):
            raise RuntimeError("same-state precreated temp identity/owner/mode/nlink changed")
        precreate_pause_info = _create_stage_pause(
            "TSURI_TITLE_EXTERIOR_STAGE_AFTER_PRECREATE_MARKER",
            "TSURI_TITLE_EXTERIOR_STAGE_AFTER_PRECREATE_GATE",
        )
        _wait_stage_pause(precreate_pause_info)
        copied_size = 0
        with os.fdopen(temp_fd, "wb") as destination:
            temp_fd = -1
            with os.fdopen(os.dup(source_fd), "rb") as source:
                while True:
                    chunk = source.read(1024 * 1024)
                    if not chunk:
                        break
                    destination.write(chunk)
                    copied_size += len(chunk)
                    _checkpoint()
            destination.flush()
            os.fsync(destination.fileno())
            os.fchmod(destination.fileno(), source_mode)
            os.fsync(destination.fileno())
        temp_stat = os.stat(temp_name, dir_fd=evidence_fd, follow_symlinks=False)
        _write_stage_manifest(
            stage_temp_manifest,
            stage_temp_manifest_inode,
            temp_name,
            temp_identity,
            stat.S_IMODE(temp_stat.st_mode),
            temp_stat.st_nlink,
        )
        manifest_pause_info = _create_stage_pause(
            "TSURI_TITLE_EXTERIOR_STAGE_AFTER_MANIFEST_MARKER",
            "TSURI_TITLE_EXTERIOR_STAGE_AFTER_MANIFEST_GATE",
        )
        _wait_stage_pause(manifest_pause_info)
        current_source_stat = os.fstat(source_fd)
        current_source_path_stat = os.stat(source_path.name, dir_fd=source_parent_fd, follow_symlinks=False)
        if (
            not stat.S_ISREG(temp_stat.st_mode)
            or temp_stat.st_uid != os.getuid()
            or stat.S_IMODE(temp_stat.st_mode) != source_mode
            or temp_stat.st_size != copied_size
            or copied_size != source_stat.st_size
            or (temp_stat.st_dev, temp_stat.st_ino) != temp_identity
            or (current_source_stat.st_dev, current_source_stat.st_ino)
            != (source_stat.st_dev, source_stat.st_ino)
            or current_source_stat.st_size != source_stat.st_size
            or (current_source_path_stat.st_dev, current_source_path_stat.st_ino)
            != (source_stat.st_dev, source_stat.st_ino)
        ):
            raise RuntimeError("same-state evidence staging temp identity/owner/mode/size changed")
        module._assert_stable_directory_chain(source_parent_fd, source_path.parent, source_chain)
        os.fsync(evidence_fd)
        module._assert_stable_directory_chain(evidence_fd, target_path.parent, target_chain)
        _checkpoint()

        pause_info = _create_stage_pause(
            "TSURI_TITLE_EXTERIOR_STAGE_BEFORE_ATOMIC_MARKER",
            "TSURI_TITLE_EXTERIOR_STAGE_BEFORE_ATOMIC_GATE",
        )
        _wait_stage_pause(pause_info)
        module._assert_stable_directory_chain(evidence_fd, target_path.parent, target_chain)
        _checkpoint()

        module.atomic_replace(
            target_path.parent / temp_name,
            target_path,
            lock_path,
            token_path,
            expected_pid,
            expected_token,
            expected_inode,
            expected_token_inode,
            gate,
            mutex_path,
            source_dir_fd=evidence_fd,
            target_dir_fd=evidence_fd,
            source_name=temp_name,
            target_name=target_path.name,
            target_dir_path=target_path.parent,
            expected_target_dir_inode=target_chain[-1][1],
            expected_target_dir_chain=target_chain,
            after_capture_gate=after_capture_gate,
            after_capture_ready=after_capture_ready,
        )
        # atomic_replace's return is the publication linearization point:
        # pending signals after this assignment are commit-wins and cannot turn
        # a changed target into a nonzero child result.
        published = True
        post_pause_info = _create_stage_pause(
            "TSURI_TITLE_EXTERIOR_STAGE_AFTER_ATOMIC_MARKER",
            "TSURI_TITLE_EXTERIOR_STAGE_AFTER_ATOMIC_GATE",
        )
        _wait_stage_pause(post_pause_info, interruptible=False)
        _discard_pending_after_commit()
        return 0
    finally:
        cleanup_errors: list[Exception] = []
        try:
            for current_pause in (pause_info, precreate_pause_info, manifest_pause_info, post_pause_info):
                if current_pause is not None:
                    try:
                        module.safe_remove_marker(
                            current_pause[0],
                            f"{current_pause[1].st_dev}:{current_pause[1].st_ino}",
                            os.getuid(),
                            b"",
                        )
                    except Exception as error:
                        cleanup_errors.append(error)
            if cleanup_errors:
                raise RuntimeError("same-state staging cleanup failed") from cleanup_errors[0]
        finally:
            if temp_fd >= 0:
                os.close(temp_fd)
            if source_fd >= 0:
                os.close(source_fd)
            if source_parent_fd >= 0:
                os.close(source_parent_fd)
            if evidence_fd >= 0:
                os.close(evidence_fd)
            for current_pause in (pause_info, precreate_pause_info, manifest_pause_info, post_pause_info):
                if current_pause is not None:
                    os.close(current_pause[4])
                    os.close(current_pause[2])


for _signal in (signal.SIGHUP, signal.SIGINT, signal.SIGTERM):
    signal.signal(_signal, _handle_signal)
try:
    result = main()
    raise SystemExit(result)
except _Interrupted as error:
    print(str(error), file=sys.stderr)
    raise SystemExit(error.code)
except Exception as error:
    print(f"same-state staging/publish failed: {error}", file=sys.stderr)
    raise SystemExit(125)
PY
	stage_pid=$!
	active_stage_temp_child_pid="$stage_pid"
	active_stage_launch_pid="$stage_pid"
	if ! prepare_stage_spawn_hook; then
		stage_spawn_registering=0
		install_full_stage_signal_traps
		cleanup_active_stage_child || true
		return 125
	fi
	wait_stage_spawn_hook || {
		stage_spawn_registering=0
		install_full_stage_signal_traps
		cleanup_active_stage_child || true
		return 125
	}
	if ! register_stage_child "$stage_pid"; then
		stage_spawn_registering=0
		install_full_stage_signal_traps
		cleanup_active_stage_child || true
		return 125
	fi
	if [[ -n "$stage_child_pid_file" ]]; then
		printf '%s\n' "$stage_pid" >"$stage_child_pid_file" || {
			cleanup_active_stage_child || true
			return 125
		}
	fi
	if [[ -n "$deferred_stage_signal" ]]; then
		stage_signal_delivery=1
		stage_spawn_registering=0
		cleanup_capture "$deferred_stage_signal"
	fi
	stage_spawn_registering=0
	install_full_stage_signal_traps
	wait "$stage_pid" || stage_status=$?
	clear_stage_child
	if [[ -n "$stage_child_pid_file" ]]; then
		unlink "$stage_child_pid_file" 2>/dev/null || true
	fi
	if ! cleanup_stage_temp_manifest; then
		stage_temp_cleanup_failed=1
		return 125
	fi
	return "$stage_status"
}

rollback_transaction() {
	local target target_base restore_tmp recovery_tmp barrier_marker barrier_gate
	if [[ -z "$transaction_root" || ! -d "$transaction_root/backup" ]]; then
		return 0
	fi
	if ! lock_matches_snapshot; then
		echo "same-state rollback refused: evidence lock owner/token/inode changed; preserving recovery transaction root: $transaction_root" >&2
		return 1
	fi
	if [[ "${TSURI_TITLE_EXTERIOR_ROLLBACK_FAIL:-0}" == "1" ]]; then
		echo "injected same-state rollback failure" >&2
		return 1
	fi
	for target in "${transaction_targets[@]}"; do
		lock_matches_snapshot || {
			echo "same-state rollback refused before target restore: $target" >&2
			return 1
		}
		target_base="${target##*/}"
		restore_tmp="$(mktemp "${target%/*}/.u04_same_state_restore.XXXXXX")" || return 1
		cp "$transaction_root/backup/$target_base" "$restore_tmp" || return 1
		if ! lock_matches_snapshot; then
			mkdir -p "$transaction_root/recovery"
			recovery_tmp="$transaction_root/recovery/${target_base}.$$.restore"
			if ! mv -f "$restore_tmp" "$recovery_tmp"; then
				echo "same-state rollback lost staged recovery copy: $target" >&2
				return 1
			fi
			echo "same-state rollback refused immediately before restore; retained staged recovery: $recovery_tmp" >&2
			return 1
		fi
		barrier_marker=""
		barrier_gate=""
		if [[ "$target" == "${transaction_targets[0]}" && -n "${TSURI_TITLE_EXTERIOR_ROLLBACK_AFTER_CHECK_MARKER:-}" ]]; then
			barrier_marker="$TSURI_TITLE_EXTERIOR_ROLLBACK_AFTER_CHECK_MARKER"
			barrier_gate="${TSURI_TITLE_EXTERIOR_ROLLBACK_AFTER_CHECK_GATE:-}"
			title_exterior_prepare_barrier_marker "$barrier_marker" "$barrier_gate" || return 1
		fi
		if ! atomic_replace_locked "$restore_tmp" "$target" "$barrier_gate"; then
			mkdir -p "$transaction_root/recovery"
			recovery_tmp="$transaction_root/recovery/${target_base}.$$.restore"
			mv -f "$restore_tmp" "$recovery_tmp" || return 1
			[[ -z "$barrier_marker" ]] || title_exterior_remove_barrier_marker "$barrier_marker" || true
			echo "same-state rollback refused at atomic restore boundary; retained staged recovery: $recovery_tmp" >&2
			return 1
		fi
		[[ -z "$barrier_marker" ]] || title_exterior_remove_barrier_marker "$barrier_marker" || return 1
	done
}

cleanup_capture() {
	local exit_status="${1:-$?}"
	local rollback_failed=0
	local child_cleanup_failed=0
	local pre_cleanup_failed=0
	trap - EXIT ERR
	trap '' HUP INT TERM
	set +e
	if ! title_exterior_cleanup_pending_barrier_marker; then
		exit_status=125
		pre_cleanup_failed=1
	fi
	if ! cleanup_active_stage_child; then
		child_cleanup_failed=1
		exit_status=125
		echo "same-state active stage child cleanup failed; preserving diagnostic root: $capture_root" >&2
	fi
	if [[ "$child_cleanup_failed" == "1" ]]; then
		trap - HUP INT TERM
		exit "$exit_status"
	fi
	if ! cleanup_stage_child_pid_file; then
		exit_status=125
		echo "same-state active stage child pid file cleanup failed; preserving diagnostic root: $capture_root" >&2
	fi
	if ! cleanup_known_stage_pause_markers; then
		pre_cleanup_failed=1
		exit_status=125
		echo "same-state stage pause marker cleanup failed; preserving diagnostic root: $capture_root" >&2
	fi
	if ! cleanup_stage_spawn_hook; then
		pre_cleanup_failed=1
		exit_status=125
		echo "same-state spawn hook cleanup failed; preserving diagnostic root: $capture_root" >&2
	fi
	if ! cleanup_stage_precreate_assignment_hook; then
		pre_cleanup_failed=1
		exit_status=125
		echo "same-state precreate assignment hook cleanup failed; preserving diagnostic root: $capture_root" >&2
	fi
	if ! cleanup_stage_temp_manifest; then
		pre_cleanup_failed=1
		stage_temp_cleanup_failed=1
		exit_status=125
		echo "same-state stage temp manifest cleanup failed; preserving diagnostic root: $capture_root" >&2
	fi
	if [[ "$pre_cleanup_failed" == "1" ]]; then
		trap - HUP INT TERM
		exit "$exit_status"
	fi
	if [[ "$transaction_committed" != "1" ]]; then
		if ! rollback_transaction; then
			exit_status=125
			rollback_failed=1
			echo "same-state rollback failed; preserving recovery transaction root: $transaction_root" >&2
		fi
	fi
	if ! cleanup_reserved_directory "$capture_root" "$capture_root_inode" "$capture_root_reservation" "$capture_root_anchor" "$capture_root_anchor_inode" "$capture_root_nonce"; then
		exit_status=125
	fi
	if ! cleanup_reserved_directory "$baseline_home" "$baseline_home_inode" "$baseline_home_reservation" "$baseline_home_anchor" "$baseline_home_anchor_inode" "$baseline_home_nonce"; then
		exit_status=125
	fi
	if ! cleanup_reserved_directory "$after_home" "$after_home_inode" "$after_home_reservation" "$after_home_anchor" "$after_home_anchor_inode" "$after_home_nonce"; then
		exit_status=125
	fi
	if [[ "$rollback_failed" != "1" && -n "$transaction_root" ]]; then
		if ! cleanup_reserved_directory "$transaction_root" "$transaction_root_inode" "$transaction_root_reservation" "$transaction_root_anchor" "$transaction_root_anchor_inode" "$transaction_root_nonce"; then
			exit_status=125
		fi
	fi
	if [[ "$pause_marker_created" == "1" && -n "$pause_marker" ]]; then
		if ! title_exterior_remove_barrier_marker_with_identity \
			"$pause_marker" "$pause_marker_device_inode" "$pause_marker_owner" "$pause_marker_content";
		then
			exit_status=125
			echo "same-state pause marker ownership/content changed; refusing cleanup: $pause_marker" >&2
		fi
	fi
	release_title_exterior_evidence_lock
	trap - HUP INT TERM
	exit "$exit_status"
}
if ! prepare_early_phase_hook; then
	cleanup_early_phase_setup_failure || true
	exit 125
fi
if ! wait_early_phase_hook; then
	cleanup_early_phase_setup_failure || true
	exit 125
fi
stage_cleanup_ready=1
trap cleanup_capture EXIT
trap 'exit 1' ERR
trap 'handle_stage_signal 129' HUP
trap 'handle_stage_signal 130' INT
trap 'handle_stage_signal 143' TERM
acquire_title_exterior_evidence_lock
snapshot_title_exterior_evidence_lock || {
	echo "same-state capture could not snapshot evidence lock identity" >&2
	exit 125
}

if [[ "${TSURI_TITLE_EXTERIOR_SAME_STATE_FOCUSED:-0}" == "1" ]]; then
	focused_stage_root="$capture_root"
	focused_source="$focused_stage_root/stage 日本語 file.png"
	focused_target="$EVIDENCE_DIR/published 日本語 target.png"
	[[ "$focused_stage_root" != "$EVIDENCE_DIR" ]] || exit 125
	printf 'same-state focused payload\n' >"$focused_source"
	chmod 644 "$focused_source"
	if ! stage_and_atomic_replace_locked "$focused_source" "$focused_target"; then
		echo "same-state focused publish refused at atomic replace boundary" >&2
		exit 125
	fi
	cmp -s "$focused_source" "$focused_target"
	[[ ! -e "$EVIDENCE_DIR/.u04_same_state_stage."* ]]
	transaction_committed=1
	echo "same-state-focused: rc=0 stage-parent-separate=1 target=published residue=0 process=0"
	exit 0
fi

assert_clean_after_source() {
	local status head tree harness_blob
	status="$(git -C "$ROOT" status --porcelain=v1 --untracked-files=all)"
	if [[ -n "$status" ]]; then
		echo "same-state capture requires a clean after worktree before evidence publish:" >&2
		echo "$status" >&2
		return 1
	fi
	head="$(git -C "$ROOT" rev-parse --verify HEAD^{commit})"
	tree="$(git -C "$ROOT" rev-parse --verify HEAD^{tree})"
	if [[ "$head" != "$AFTER_HEAD" || "$tree" != "$AFTER_TREE" ]]; then
		echo "same-state capture source changed during capture: expected $AFTER_HEAD/$AFTER_TREE, got $head/$tree" >&2
		return 1
	fi
	harness_blob="$(git -C "$ROOT" hash-object -- "$ROOT/$CAPTURE_HARNESS_PATH")"
	if [[ "$harness_blob" != "$CAPTURE_HARNESS_BLOB" ]]; then
		echo "same-state capture harness changed during capture: $CAPTURE_HARNESS_PATH" >&2
		return 1
	fi
}

assert_publish_lock_owner() {
	if ! lock_matches_snapshot; then
		echo "same-state publish refused: evidence lock owner/token/inode is no longer valid" >&2
		return 1
	fi
}

[[ -x "$GODOT_BIN" ]] || { echo "Godot not found: $GODOT_BIN" >&2; exit 1; }
[[ -d "$transaction_parent" && ! -L "$transaction_parent" ]] || {
	echo "same-state transaction parent must be a physical directory: $transaction_parent" >&2
	exit 1
}
transaction_parent="$(cd "$transaction_parent" && pwd -P)"
case "$transaction_parent" in
	/private/tmp|/private/tmp/tsuri_title_*) ;;
	*)
		echo "same-state transaction parent is outside private tmp: $transaction_parent" >&2
		exit 1
		;;
esac
mkdir -p "$baseline_root" "$after_root"
git -C "$ROOT" archive "$BASELINE_REF" | tar -x -C "$baseline_root"
# The QA harness is shared by both sides; the project/runtime source remains exactly BASELINE_REF.
cp "$ROOT/tools/title_preview.gd" "$baseline_root/tools/title_preview.gd"

run_bounded_import() {
	local project_root="$1"
	local home_root="$2"
	local log_path="$3"
	if ! HOME="$home_root" python3 "$ROOT/tools/export_command_runner.py" run \
		--timeout-seconds 60 --term-grace-seconds 1 --log "$log_path" -- \
		"$GODOT_BIN" --headless --editor --path "$project_root" --import --quit; then
		echo "Godot import did not complete for $project_root; log follows:" >&2
		cat "$log_path" >&2
		return 1
	fi
}

# A fresh archive has no Godot import/class cache. Complete that scan before the
# first visible capture so the baseline run cannot race project initialization.
mkdir -p "$baseline_home/Library/Application Support/tsuri_quest_umi/shader_cache"
mkdir -p "$after_home/Library/Application Support/tsuri_quest_umi/shader_cache"
run_bounded_import "$baseline_root" "$baseline_home" "$capture_root/baseline_import.log"
run_bounded_import "$ROOT" "$after_home" "$capture_root/after_import.log"

capture_state() {
	local project_root="$1"
	local home_root="$2"
	local state="$3"
	local output="$4"
	local capture_log="$capture_root/$(basename "$project_root")_${state}.log"
	local -a capture_env=(
		TSURI_QA_SANDBOX=1
		TSURI_QA_DETERMINISTIC=1
		TSURI_TITLE_PREVIEW_DETERMINISTIC_MTIME=1
		TSURI_TITLE_PREVIEW_ALLOW_MUTATION=1
		TSURI_TITLE_PREVIEW_OUT="$output"
		HOME="$home_root"
	)
	if [[ "$state" != "normal" ]]; then
		capture_env+=(TSURI_TITLE_PREVIEW_MODE="$state")
	fi
	rm -rf "$home_root"
	mkdir -p "$home_root/Library/Application Support/tsuri_quest_umi/shader_cache"
	if ! python3 "$ROOT/tools/export_command_runner.py" run \
		--timeout-seconds 60 --term-grace-seconds 1 --log "$capture_log" -- \
		env "${capture_env[@]}" "$GODOT_BIN" --path "$project_root" \
		"res://tools/title_preview.tscn"; then
		echo "title capture failed for state=$state project=$project_root; log follows:" >&2
		cat "$capture_log" >&2
		return 1
	fi
	test -s "$output"
}

for state in normal empty occupied 3slot difficulty overwrite storage_blocked invalid_artifact; do
	capture_state "$baseline_root" "$baseline_home" "$state" "$capture_root/baseline/$state.png"
	capture_state "$ROOT" "$after_home" "$state" "$capture_root/after/$state.png"
done

# No tracked evidence is touched until all 16 captures, comparisons, and
# manifest validation have completed in a private transaction directory.
for state in normal empty occupied 3slot difficulty overwrite storage_blocked invalid_artifact; do
	test -s "$capture_root/baseline/$state.png"
	test -s "$capture_root/after/$state.png"
done
assert_clean_after_source
reserve_owned_directory transaction_root "$transaction_parent/tsuri_title_exterior_same_state_transaction"
mkdir -p "$transaction_root/backup" "$transaction_root/stage"
for target in "${transaction_targets[@]}"; do
	test -f "$target" && [[ ! -L "$target" ]]
	cp "$target" "$transaction_root/backup/${target##*/}"
done
for state in normal empty occupied 3slot difficulty overwrite storage_blocked invalid_artifact; do
	cp "$capture_root/baseline/$state.png" "$transaction_root/stage/2026-07-27_u04_before_${state}.png"
	cp "$capture_root/after/$state.png" "$transaction_root/stage/2026-07-27_u04_after_${state}.png"
done
python3 "$ROOT/tools/build_title_exterior_comparison.py" "$transaction_root/stage"
{
	printf 'baseline_ref=%s\n' "$BASELINE_REF"
	printf 'after_head=%s\n' "$AFTER_HEAD"
	printf 'after_tree=%s\n' "$AFTER_TREE"
	printf 'after_worktree=clean\n'
	printf 'capture_harness_path=%s\n' "$CAPTURE_HARNESS_PATH"
	printf 'capture_harness_blob=%s\n' "$CAPTURE_HARNESS_BLOB"
	printf 'fixture=TSURI_TITLE_PREVIEW_DETERMINISTIC_MTIME=1; mtime=2026-07-27 09:00:00\n'
	printf 'states=normal,empty,occupied,3slot,difficulty,overwrite,storage_blocked,invalid_artifact\n'
	printf 'capture_source=git archive baseline plus clean after commit tree/runtime; no prior evidence image reused\n'
	printf 'capture_harness_rationale=after_head and after_tree identify the tracked runtime; capture_harness_blob identifies the shared title preview script, while bounded import rebuilds generated cache\n'
	printf 'import_guard=export_command_runner.py run --timeout-seconds 60 --term-grace-seconds 1 --headless --editor --import --quit; failure replays baseline_import.log/after_import.log and reaps process group\n'
	printf 'render_determinism=runtime raster byte/pixel determinism is not guaranteed; source/procedure/harness/mtime are fixed and exact saved bytes are bound below\n'
	printf 'saved_png_sha256_begin\n'
	for state in normal empty occupied 3slot difficulty overwrite storage_blocked invalid_artifact; do
		for kind in before after before_after shrink; do
			filename="2026-07-27_u04_${kind}_${state}.png"
			hash="$(shasum -a 256 "$transaction_root/stage/$filename" | awk '{print $1}')"
			printf '%s=%s\n' "$filename" "$hash"
		done
	done
	printf 'saved_png_sha256_end\n'
} > "$transaction_root/stage/2026-07-27_u04_same_state_capture_manifest.txt"
for target in "${transaction_targets[@]}"; do
	test -s "$transaction_root/stage/${target##*/}"
done
assert_clean_after_source
if [[ -n "$pause_marker" ]]; then
	title_exterior_prepare_barrier_marker "$pause_marker" "$pause_gate" || exit 125
	pause_marker_created=1
	pause_marker_device_inode="$title_exterior_barrier_marker_inode"
	pause_marker_owner="$title_exterior_barrier_marker_owner"
	pause_marker_content="$title_exterior_barrier_marker_content"
	title_exterior_acknowledge_barrier_marker
	while [[ -e "$pause_gate" || -L "$pause_gate" ]]; do
		sleep 0.05
	done
fi
publish_move_count=0
for target in "${transaction_targets[@]}"; do
	assert_publish_lock_owner
	barrier_marker=""
	barrier_gate=""
	if [[ "$publish_move_count" == "0" && -n "${TSURI_TITLE_EXTERIOR_PUBLISH_AFTER_CHECK_MARKER:-}" ]]; then
		barrier_marker="$TSURI_TITLE_EXTERIOR_PUBLISH_AFTER_CHECK_MARKER"
		barrier_gate="${TSURI_TITLE_EXTERIOR_PUBLISH_AFTER_CHECK_GATE:-}"
		title_exterior_prepare_barrier_marker "$barrier_marker" "$barrier_gate" || exit 125
	fi
	if ! stage_and_atomic_replace_locked "$transaction_root/stage/${target##*/}" "$target" "$barrier_gate"; then
		[[ -z "$barrier_marker" ]] || title_exterior_remove_barrier_marker "$barrier_marker" || true
		echo "same-state publish refused at atomic replace boundary" >&2
		exit 125
	fi
	[[ -z "$barrier_marker" ]] || title_exterior_remove_barrier_marker "$barrier_marker" || exit 125
	publish_move_count=$((publish_move_count + 1))
	if [[ "${TSURI_TITLE_EXTERIOR_FAIL_AFTER_PUBLISH_MOVES:-}" == "$publish_move_count" ]]; then
		echo "injected same-state publish failure after move $publish_move_count" >&2
		exit 91
	fi
done
transaction_committed=1
echo "title_exterior_same_state_capture: 8 fresh baseline/after pairs from $BASELINE_REF"
