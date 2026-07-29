#!/usr/bin/env bash
set -euo pipefail

persist_contract_mode_is_allowed() {
	case "${1:-}" in
		""|runner_identity_negative|identity_mismatch_cleanup)
			return 0
			;;
		*)
			return 125
			;;
	esac
}

persist_contract_mode="${TSURI_PERSIST_CONTRACT_MODE:-}"
if ! persist_contract_mode_is_allowed "$persist_contract_mode"; then
	echo "title_exterior_visual_qa_persist.sh: unsupported TSURI_PERSIST_CONTRACT_MODE; refusing before persist side effects" >&2
	exit 125
fi

if [[ "${1:-}" == "--persist-contract-mode-static-fixtures" && "$#" -eq 1 ]]; then
	# Pure selector fixtures: no process, signal, lock, HOME, or filesystem
	# operation. Keep the production allowlist fixed at its exact accepted states.
	persist_contract_mode_is_allowed "" || exit 1
	persist_contract_mode_is_allowed runner_identity_negative || exit 1
	persist_contract_mode_is_allowed identity_mismatch_cleanup || exit 1
	for rejected_persist_contract_mode in \
		unknown \
		runner_identity_contract \
		runner_identity_negativ \
		' runner_identity_negative' \
		runner_identity; do
		if persist_contract_mode_is_allowed "$rejected_persist_contract_mode"; then
			echo "persist contract mode fixture accepted rejected value: $rejected_persist_contract_mode" >&2
			exit 1
		fi
	done
	echo "title_exterior_visual_qa_persist: persist contract mode static fixtures pass"
	exit 0
fi

ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
source "$ROOT/tools/title_exterior_evidence_lock.sh"
boot_home=""
boot_home_authority=""
boot_output=""
boot_log=""
persist_backup_root=""
persist_backup_root_authority=""
persist_backup_ready=0
persist_committed=0
persist_backup_parent=""
managed_child_pid=""
managed_pending_child_pid=""
managed_pending_child_start=""
managed_pending_child_generation=""
managed_pending_wait_nonce=""
managed_pending_child_diagnostic=""
managed_pending_recovery_state=""
managed_pending_child_parent=""
managed_pending_child_group=""
managed_pending_child_sid=""
managed_pending_child_command=""
managed_child_start=""
managed_child_generation=""
managed_child_parent=""
managed_child_group=""
managed_child_sid=""
managed_child_command=""
managed_snapshot_pids=()
managed_snapshot_generations=()
managed_snapshot_ppids=()
managed_snapshot_pgids=()
managed_snapshot_sids=()
managed_snapshot_states=()
managed_snapshot_starts=()
managed_snapshot_commands=()
managed_process_snapshot=""
managed_collection_pids=()
managed_collection_starts=()
managed_collection_generations=()
managed_collection_ppids=()
managed_collection_pgids=()
managed_collection_sids=()
managed_collection_states=()
managed_collection_commands=()
managed_collection_epoch=0
managed_record_pid=""
managed_record_start=""
managed_record_generation=""
managed_record_ppid=""
managed_record_pgid=""
managed_record_sid=""
managed_record_state=""
managed_record_command=""
managed_verified_handoff_pids=()
managed_verified_handoff_starts=()
managed_verified_handoff_generations=()
managed_verified_handoff_ppids=()
managed_verified_handoff_pgids=()
managed_verified_handoff_sids=()
managed_verified_handoff_commands=()
managed_verified_handoff_adopters=()
managed_handoff_expected=0
managed_handoff_seen=0
managed_handoff_retired_candidate=0
managed_handoff_retired_pid=""
managed_handoff_retired_generation=""
managed_handoff_retired_pgid=""
managed_child_log=""
managed_child_log_identity=""
boot_output_identity=""
boot_log_identity=""
managed_handoff_record=""
managed_handoff_root=""
managed_handoff_root_authority=""
focus_root=""
focus_root_authority=""
managed_direct_root_fixture=0
PERSIST_RUNNER_TERM_GRACE_SECONDS=4
# export_command_runner can spend up to 24s in its serial normal cleanup and
# another 8s in emergency cleanup. Keep 8s of scan margin without transferring
# any target/descendant signal authority to this consumer.
PERSIST_RUNNER_CLEANUP_WAIT_ATTEMPTS=800
PERSIST_RUNNER_CLEANUP_WAIT_INTERVAL_SECONDS=0.05
PERSIST_RUNNER_CLEANUP_WALL_SECONDS=40
PERSIST_PENDING_WAIT_OBSERVATION_ATTEMPTS=3
managed_spawn_in_progress=0
managed_clear_in_progress=0
managed_signal_pending=0
managed_signal_cleanup_authorized=0
managed_wait_in_progress=0
managed_wait_nonce=""
managed_wait_role="visual-persist-runner"
managed_wait_state=none
managed_wait_key=""
managed_wait_count=0
managed_wait_status=""
managed_completion_state=none
managed_spawn_ledger_pids=()
managed_spawn_ledger_roles=()
managed_spawn_ledger_starts=()
managed_spawn_ledger_generations=()
managed_spawn_ledger_ppids=()
managed_spawn_ledger_pgids=()
managed_spawn_ledger_sids=()
managed_spawn_ledger_commands=()
managed_spawn_ledger_states=()
managed_spawn_ledger_wait_states=()
managed_spawn_ledger_wait_statuses=()
managed_spawn_ledger_wait_counts=()
managed_spawn_ledger_wait_nonces=()
managed_spawn_ledger_diagnostics=()
managed_spawn_ledger_recovery_states=()
managed_pending_signal_count=0
managed_pending_fixture_mode=0
managed_pending_observation_mock=""
managed_pending_wait_status_mock=""
managed_pending_observation_state=unknown
managed_pending_observation_attempts=0
managed_outer_term_attempted=0
managed_outer_term_signal_count=0
managed_outer_cleanup_wait_exhausted=0
managed_outer_cleanup_deadline_seconds=0
managed_cleanup_recovery_reason=""
managed_cleanup_fixture_mode=0
managed_cleanup_fixture_signal_state=0
managed_cleanup_fixture_live_observations=0
managed_cleanup_fixture_final_outer_state=1
managed_cleanup_fixture_tree_state=1
managed_cleanup_fixture_late_state=0
managed_cleanup_fixture_wait_status=0
managed_cleanup_fixture_observation_count=0
managed_cleanup_fixture_poll_count=0
managed_cleanup_fixture_late_scan_count=0
managed_cleanup_fixture_tree_scan_count=0
managed_cleanup_required=0
managed_late_unverified=0
managed_late_unverified_pids=()
restore_barrier_marker_created=0
restore_barrier_marker_inode=""
restore_barrier_marker_owner=""
restore_barrier_marker_content=""
owned_tree_authority_paths=()
owned_tree_authority_parents=()
owned_tree_authority_names=()
owned_tree_authority_parent_signatures=()
owned_tree_authority_root_signatures=()
owned_tree_authority_active=()
owned_tree_authority_recovery_paths=()
owned_tree_registration_in_progress=0
owned_tree_registration_signal_status=0
owned_tree_registration_pending_root=""
owned_tree_registration_pending_authority=""
states=(normal empty occupied 3slot difficulty overwrite storage_blocked invalid_artifact)
persist_tracked_paths=()
for state in "${states[@]}"; do
  persist_tracked_paths+=(
    "$ROOT/docs/qa/evidence/title/2026-07-27_u04_before_${state}.png"
    "$ROOT/docs/qa/evidence/title/2026-07-27_u04_after_${state}.png"
    "$ROOT/docs/qa/evidence/title/2026-07-27_u04_before_after_${state}.png"
    "$ROOT/docs/qa/evidence/title/2026-07-27_u04_shrink_${state}.png"
  )
done
persist_tracked_paths+=(
  "$ROOT/docs/qa/evidence/title/2026-07-27_u04_same_state_capture_manifest.txt"
  "$ROOT/docs/qa/evidence/title/2026-07-27_u04_boot_splash_runtime.png"
  "$ROOT/docs/qa/evidence/title/2026-07-27_u04_product_icon_shrink.png"
)

collect_owned_tree_capability_fds() {
	# Owned-tree authorities are durable identities, not long-lived shell FDs.
	# Every operation reopens parent/root with O_NOFOLLOW|O_CLOEXEC and verifies
	# both saved identities in the same Python transaction that mutates data.
	owned_tree_capability_fds=""
}

close_owned_tree_authority_fds_for_child() {
	# Kept at explicit spawn sites as an invariant assertion. There are no
	# persistent authority descriptors to inherit after the transaction refactor.
	return 0
}

run_without_owned_tree_authority() (
	close_owned_tree_authority_fds_for_child || exit 125
	exec "$@"
)

# One source of truth for tree/file cleanup quarantine creation and retirement.
# Callers exec this prelude inside their already-held parent-directory boundary.
private_quarantine_python_source=""
IFS= read -r -d '' private_quarantine_python_source <<'PY' || true
class PrivateQuarantineResidue(Exception):
    def __init__(self, name, identity):
        super().__init__(name, identity)
        self.name = name
        self.identity = identity

def create_private_quarantine(
    directory_fd,
    prefix,
    directory_flags,
    expected_uid,
    signature,
    boundary_error,
    directory_path,
):
    name = f".{prefix}.{secrets.token_hex(16)}"
    try:
        # mkdir success is the creation linearization point and provides
        # O_EXCL-equivalent refusal for every pre-existing entry. There is no
        # inode-conditional mkdir API on Darwin/Linux.
        os.mkdir(name, 0o700, dir_fd=directory_fd)
    except FileExistsError as error:
        raise boundary_error("private quarantine name already exists") from error
    quarantine_fd = -1
    created_identity = "unresolved"
    try:
        # Bind immediately after mkdir; never stat/open and adopt an entry that
        # existed before the linearization point.
        quarantine_fd = os.open(name, directory_flags, dir_fd=directory_fd)
        value = os.fstat(quarantine_fd)
        created_identity = ":".join(str(part) for part in signature(value))
        current = os.stat(name, dir_fd=directory_fd, follow_symlinks=False)
        if (
            not stat.S_ISDIR(value.st_mode)
            or value.st_uid != expected_uid
            or stat.S_IMODE(value.st_mode) != 0o700
            or signature(value) != signature(current)
        ):
            raise boundary_error("private quarantine identity changed")
        # Deliberate replacement by the same UID after this held-FD bind is the
        # documented fixed same-principal boundary.
        return name, quarantine_fd, value, signature(value)
    except BaseException as error:
        if quarantine_fd >= 0:
            os.close(quarantine_fd)
        try:
            residue_value = os.stat(
                name,
                dir_fd=directory_fd,
                follow_symlinks=False,
            )
        except FileNotFoundError:
            raise error
        created_identity = ":".join(
            str(part) for part in signature(residue_value)
        )
        raise PrivateQuarantineResidue(
            os.path.join(os.fspath(directory_path), name),
            created_identity,
        ) from error

def cleanup_empty_private_quarantine(
    directory_fd,
    name,
    quarantine_fd,
    expected_signature,
    signature,
    boundary_error,
):
    value = os.fstat(quarantine_fd)
    current = os.stat(name, dir_fd=directory_fd, follow_symlinks=False)
    if (
        signature(value) != expected_signature
        or signature(current) != expected_signature
        or os.listdir(quarantine_fd)
    ):
        raise boundary_error("private quarantine is not the held empty directory")
    os.rmdir(name, dir_fd=directory_fd)
    try:
        os.stat(name, dir_fd=directory_fd, follow_symlinks=False)
    except FileNotFoundError:
        return
    raise boundary_error("private quarantine name survived rmdir")
PY

deliver_owned_tree_registration_signal() {
	local pending="$owned_tree_registration_signal_status"
	owned_tree_registration_signal_status=0
	case "$pending" in
		0) return 0 ;;
		129) kill -HUP "$$" ;;
		130) kill -INT "$$" ;;
		143) kill -TERM "$$" ;;
		*) return 125 ;;
	esac
	return 125
}

register_owned_tree_authority() {
	local root="$1" authority_variable="$2" requested_parent parent name
	local signatures authority
	[[ "$authority_variable" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || return 125
	[[ "$root" == /* && "$root" != "/" && "$root" != */. && "$root" != */.. ]] || return 125
	requested_parent="${root%/*}"
	[[ -n "$requested_parent" ]] || requested_parent="/"
	parent="$(cd "$requested_parent" 2>/dev/null && pwd -P)" || return 125
	name="${root##*/}"
	[[ -n "$name" && "$name" != "." && "$name" != ".." && "$name" != */* ]] || return 125
	if ! signatures="$(
		python3 - "$root" "$parent" "$name" <<'PY'
import os
import stat
import sys

root_path, parent_path, root_name = sys.argv[1:]
directory_flags = (
    os.O_RDONLY
    | getattr(os, "O_DIRECTORY", 0)
    | getattr(os, "O_NOFOLLOW", 0)
    | getattr(os, "O_NONBLOCK", 0)
    | getattr(os, "O_CLOEXEC", 0)
)

def signature(value):
    return (value.st_dev, value.st_ino, value.st_uid, stat.S_IMODE(value.st_mode))

parent_fd = os.open(parent_path, directory_flags)
root_fd = -1
try:
    root_fd = os.open(root_name, directory_flags, dir_fd=parent_fd)
    parent_value = os.fstat(parent_fd)
    root_value = os.fstat(root_fd)
    parent_path_value = os.stat(parent_path, follow_symlinks=False)
    root_entry_value = os.stat(root_name, dir_fd=parent_fd, follow_symlinks=False)
    root_path_value = os.stat(root_path, follow_symlinks=False)
    if (
        not stat.S_ISDIR(parent_value.st_mode)
        or not stat.S_ISDIR(parent_path_value.st_mode)
        or signature(parent_value) != signature(parent_path_value)
        or not stat.S_ISDIR(root_value.st_mode)
        or not stat.S_ISDIR(root_entry_value.st_mode)
        or not stat.S_ISDIR(root_path_value.st_mode)
        or root_value.st_uid != os.getuid()
        or stat.S_IMODE(root_value.st_mode) != 0o700
        or signature(root_value) != signature(root_entry_value)
        or signature(root_value) != signature(root_path_value)
    ):
        raise SystemExit(125)
    print(
        ":".join(str(value) for value in signature(parent_value)),
        ":".join(str(value) for value in signature(root_value)),
        sep="\t",
    )
finally:
    if root_fd >= 0:
        os.close(root_fd)
    os.close(parent_fd)
PY
	)"; then
		return 125
	fi
	authority="${#owned_tree_authority_paths[@]}"
	owned_tree_authority_paths+=("$root")
	owned_tree_authority_parents+=("$parent")
	owned_tree_authority_names+=("$name")
	owned_tree_authority_parent_signatures+=("${signatures%%$'\t'*}")
	owned_tree_authority_root_signatures+=("${signatures#*$'\t'}")
	owned_tree_authority_active+=("1")
	owned_tree_authority_recovery_paths+=("")
	printf -v "$authority_variable" '%s' "$authority"
}

create_registered_owned_tree() {
	local path_variable="$1" authority_variable="$2" template="$3" registration="" status=0
	local created parent name parent_signature root_signature extra authority
	[[ "$path_variable" =~ ^[A-Za-z_][A-Za-z0-9_]*$ \
		&& "$authority_variable" =~ ^[A-Za-z_][A-Za-z0-9_]*$ \
		&& "$owned_tree_registration_in_progress" == "0" ]] || return 125
	owned_tree_registration_in_progress=1
	owned_tree_registration_signal_status=0
	owned_tree_registration_pending_root=""
	owned_tree_registration_pending_authority=""
	if ! registration="$(python3 - "$template" <<'PY'
import os
import signal
import stat
import sys
import tempfile

template = sys.argv[1]
if not template.startswith("/") or not template.endswith("XXXXXX"):
    raise SystemExit(125)
requested_parent, basename = os.path.split(template)
prefix = basename[:-6]
if not requested_parent or not prefix or "/" in prefix:
    raise SystemExit(125)
created = ""
parent_fd = -1
root_fd = -1
registration_signal = 0

def defer_registration_signal(signum, _frame):
    global registration_signal
    if registration_signal == 0:
        registration_signal = signum

for signum in (signal.SIGHUP, signal.SIGINT, signal.SIGTERM):
    signal.signal(signum, defer_registration_signal)

flags = (
    os.O_RDONLY
    | getattr(os, "O_DIRECTORY", 0)
    | getattr(os, "O_NOFOLLOW", 0)
    | getattr(os, "O_NONBLOCK", 0)
    | getattr(os, "O_CLOEXEC", 0)
)

def signature(value):
    return (value.st_dev, value.st_ino, value.st_uid, stat.S_IMODE(value.st_mode))

try:
    created = tempfile.mkdtemp(prefix=prefix, dir=requested_parent)
    parent = os.path.realpath(requested_parent)
    name = os.path.basename(created)
    parent_fd = os.open(parent, flags)
    created_entry = os.stat(name, dir_fd=parent_fd, follow_symlinks=False)
    root_fd = os.open(name, flags, dir_fd=parent_fd)
    parent_value = os.fstat(parent_fd)
    root_value = os.fstat(root_fd)
    root_current = os.stat(name, dir_fd=parent_fd, follow_symlinks=False)
    root_path_value = os.stat(created, follow_symlinks=False)
    if (
        not stat.S_ISDIR(parent_value.st_mode)
        or not stat.S_ISDIR(root_value.st_mode)
        or root_value.st_uid != os.getuid()
        or stat.S_IMODE(root_value.st_mode) != 0o700
        or signature(created_entry) != signature(root_value)
        or signature(root_value) != signature(root_current)
        or signature(root_value) != signature(root_path_value)
    ):
        raise RuntimeError("created root identity changed before registration")
    print(
        created,
        parent,
        name,
        ":".join(str(value) for value in signature(parent_value)),
        ":".join(str(value) for value in signature(root_value)),
        sep="\t",
    )
except BaseException:
    if created:
        print(f"PENDING\t{created}")
    raise
finally:
    if root_fd >= 0:
        os.close(root_fd)
    if parent_fd >= 0:
        os.close(parent_fd)
PY
		)"; then
		status=125
	else
		IFS=$'\t' read -r created parent name parent_signature root_signature extra <<<"$registration"
		if [[ -n "$extra" \
			|| "$created" != /* \
			|| "$parent" != /* \
			|| -z "$name" \
			|| "$name" == */* \
			|| ! "$parent_signature" =~ ^[0-9]+:[0-9]+:[0-9]+:[0-9]+$ \
			|| ! "$root_signature" =~ ^[0-9]+:[0-9]+:[0-9]+:[0-9]+$ ]]; then
			status=125
		else
			printf -v "$path_variable" '%s' "$created"
			owned_tree_registration_pending_root="$created"
			authority="${#owned_tree_authority_paths[@]}"
			owned_tree_authority_paths+=("$created")
			owned_tree_authority_parents+=("$parent")
			owned_tree_authority_names+=("$name")
			owned_tree_authority_parent_signatures+=("$parent_signature")
			owned_tree_authority_root_signatures+=("$root_signature")
			owned_tree_authority_active+=("1")
			owned_tree_authority_recovery_paths+=("")
			printf -v "$authority_variable" '%s' "$authority"
			owned_tree_registration_pending_authority="$authority"
		fi
	fi
	if [[ "$status" != "0" && "$registration" == PENDING$'\t'* ]]; then
		owned_tree_registration_pending_root="${registration#*$'\t'}"
		echo "owned-tree creation retained unregistered root for manual recovery: $owned_tree_registration_pending_root" >&2
	fi
	if [[ "$status" == "0" ]]; then
		owned_tree_registration_pending_root=""
		owned_tree_registration_pending_authority=""
	fi
	owned_tree_registration_in_progress=0
	if [[ "$owned_tree_registration_signal_status" != "0" ]]; then
		deliver_owned_tree_registration_signal
		return 125
	fi
	return "$status"
}

verify_owned_tree_authority() {
	local root="$1" authority="$2"
	[[ "$authority" =~ ^[0-9]+$ \
		&& "${owned_tree_authority_active[$authority]:-0}" == "1" \
		&& "${owned_tree_authority_paths[$authority]:-}" == "$root" ]] || return 125
	python3 - \
		"$root" \
		"${owned_tree_authority_parents[$authority]}" \
		"${owned_tree_authority_names[$authority]}" \
		"${owned_tree_authority_parent_signatures[$authority]}" \
		"${owned_tree_authority_root_signatures[$authority]}" <<'PY'
import os
import stat
import sys

(
    root_path,
    parent_path,
    root_name,
    raw_parent_signature,
    raw_root_signature,
) = sys.argv[1:]

def parse_signature(raw):
    values = tuple(int(value) for value in raw.split(":"))
    if len(values) != 4:
        raise SystemExit(125)
    return values

def signature(value):
    return (value.st_dev, value.st_ino, value.st_uid, stat.S_IMODE(value.st_mode))

expected_parent = parse_signature(raw_parent_signature)
expected_root = parse_signature(raw_root_signature)
flags = (
    os.O_RDONLY
    | getattr(os, "O_DIRECTORY", 0)
    | getattr(os, "O_NOFOLLOW", 0)
    | getattr(os, "O_NONBLOCK", 0)
    | getattr(os, "O_CLOEXEC", 0)
)
parent_fd = os.open(parent_path, flags)
root_fd = -1
try:
    root_fd = os.open(root_name, flags, dir_fd=parent_fd)
    parent_value = os.fstat(parent_fd)
    root_value = os.fstat(root_fd)
    parent_path_value = os.stat(parent_path, follow_symlinks=False)
    root_entry_value = os.stat(root_name, dir_fd=parent_fd, follow_symlinks=False)
    root_path_value = os.stat(root_path, follow_symlinks=False)
    if (
        not stat.S_ISDIR(parent_value.st_mode)
        or not stat.S_ISDIR(parent_path_value.st_mode)
        or signature(parent_value) != expected_parent
        or signature(parent_path_value) != expected_parent
        or not stat.S_ISDIR(root_value.st_mode)
        or not stat.S_ISDIR(root_entry_value.st_mode)
        or not stat.S_ISDIR(root_path_value.st_mode)
        or root_value.st_uid != os.getuid()
        or signature(root_value) != expected_root
        or signature(root_entry_value) != expected_root
        or signature(root_path_value) != expected_root
    ):
        raise SystemExit(125)
finally:
    if root_fd >= 0:
        os.close(root_fd)
    os.close(parent_fd)
PY
}

retire_owned_tree_exact() {
	local root="$1" authority="$2" effective_root transaction_output transaction_status=0
	[[ "$authority" =~ ^[0-9]+$ \
		&& "${owned_tree_authority_active[$authority]:-0}" == "1" ]] || return 125
	effective_root="${owned_tree_authority_paths[$authority]:-}"
	[[ "$effective_root" == "$root" \
		|| -n "${owned_tree_authority_recovery_paths[$authority]:-}" ]] || return 125
	if transaction_output="$(python3 - \
			"$private_quarantine_python_source" \
			"$effective_root" \
			"${owned_tree_authority_parents[$authority]}" \
			"${owned_tree_authority_names[$authority]}" \
			"${owned_tree_authority_parent_signatures[$authority]}" \
			"${owned_tree_authority_root_signatures[$authority]}" <<'PY'
import ctypes
import fcntl
import os
import secrets
import stat
import sys

(
    private_quarantine_source,
    root_path,
    parent_path,
    root_name,
    raw_parent_signature,
    raw_root_signature,
) = sys.argv[1:]

directory_flags = (
    os.O_RDONLY
    | getattr(os, "O_DIRECTORY", 0)
    | getattr(os, "O_NOFOLLOW", 0)
    | getattr(os, "O_NONBLOCK", 0)
    | getattr(os, "O_CLOEXEC", 0)
)
file_flags = (
    os.O_RDONLY
    | getattr(os, "O_NOFOLLOW", 0)
    | getattr(os, "O_NONBLOCK", 0)
    | getattr(os, "O_CLOEXEC", 0)
)
uid = os.getuid()
libc = ctypes.CDLL(None, use_errno=True)

class Refusal(Exception):
    pass

def refuse():
    raise Refusal()

exec(compile(
    private_quarantine_source,
    "title_exterior_private_quarantine",
    "exec",
), globals())

def parse_signature(raw):
    values = tuple(int(value) for value in raw.split(":"))
    if len(values) != 4:
        refuse()
    return values

def signature(value):
    return (value.st_dev, value.st_ino, value.st_uid, stat.S_IMODE(value.st_mode))

def entry_identity(value):
    return (
        value.st_dev,
        value.st_ino,
        value.st_uid,
        stat.S_IFMT(value.st_mode),
    )

def require_same_entry(expected, current):
    if entry_identity(expected) != entry_identity(current):
        refuse()

def current_entry(directory_fd, name):
    return os.stat(name, dir_fd=directory_fd, follow_symlinks=False)

def require_absent(directory_fd, name):
    try:
        current_entry(directory_fd, name)
    except FileNotFoundError:
        return
    refuse()

def rename_noreplace(source_fd, source_name, target_fd, target_name):
    source = os.fsencode(source_name)
    target = os.fsencode(target_name)
    if sys.platform == "darwin" and hasattr(libc, "renameatx_np"):
        operation = libc.renameatx_np
        operation.argtypes = [
            ctypes.c_int,
            ctypes.c_char_p,
            ctypes.c_int,
            ctypes.c_char_p,
            ctypes.c_uint,
        ]
        operation.restype = ctypes.c_int
        result = operation(source_fd, source, target_fd, target, 0x00000004)
    elif hasattr(libc, "renameat2"):
        operation = libc.renameat2
        operation.argtypes = [
            ctypes.c_int,
            ctypes.c_char_p,
            ctypes.c_int,
            ctypes.c_char_p,
            ctypes.c_uint,
        ]
        operation.restype = ctypes.c_int
        result = operation(source_fd, source, target_fd, target, 0x00000001)
    else:
        refuse()
    if result != 0:
        error = ctypes.get_errno()
        raise OSError(error, os.strerror(error), source_name, target_name)

expected_parent = parse_signature(raw_parent_signature)
expected_root = parse_signature(raw_root_signature)
parent_fd = os.open(parent_path, directory_flags)
root_fd = -1
try:
    root_fd = os.open(root_name, directory_flags, dir_fd=parent_fd)
except BaseException:
    os.close(parent_fd)
    raise

def verify_original_root():
    parent_value = os.fstat(parent_fd)
    root_value = os.fstat(root_fd)
    parent_path_value = os.stat(parent_path, follow_symlinks=False)
    root_entry_value = current_entry(parent_fd, root_name)
    root_path_value = os.stat(root_path, follow_symlinks=False)
    if (
        not stat.S_ISDIR(parent_value.st_mode)
        or not stat.S_ISDIR(parent_path_value.st_mode)
        or signature(parent_value) != expected_parent
        or signature(parent_path_value) != expected_parent
        or not stat.S_ISDIR(root_value.st_mode)
        or not stat.S_ISDIR(root_entry_value.st_mode)
        or not stat.S_ISDIR(root_path_value.st_mode)
        or signature(root_value) != expected_root
        or signature(root_entry_value) != expected_root
        or signature(root_path_value) != expected_root
    ):
        refuse()

def restore_moved_without_deleting(
    quarantine_fd,
    quarantine_name,
    source_fd,
    source_name,
    moved_value,
):
    try:
        require_absent(source_fd, source_name)
        rename_noreplace(
            quarantine_fd,
            quarantine_name,
            source_fd,
            source_name,
        )
        require_same_entry(moved_value, current_entry(source_fd, source_name))
    except (OSError, Refusal):
        pass
    refuse()

outer_name = ""
outer_fd = -1
outer_signature = ()
entries_name = ""
entries_fd = -1
root_isolated = False
held_root_name = f"held-root.{secrets.token_hex(16)}"

def descriptor_path(fd):
    if sys.platform == "darwin":
        raw = fcntl.fcntl(fd, 50, b"\0" * 4096)
        return os.fsdecode(raw.split(b"\0", 1)[0])
    return os.readlink(f"/proc/self/fd/{fd}")

def report_recovery():
    try:
        actual_root = descriptor_path(root_fd)
        actual_value = os.stat(actual_root, follow_symlinks=False)
        held_value = os.fstat(root_fd)
        require_same_entry(held_value, actual_value)
        actual_parent = os.path.dirname(actual_root)
        actual_name = os.path.basename(actual_root)
        recovery_parent = os.stat(actual_parent, follow_symlinks=False)
        if (
            not actual_root.startswith("/")
            or not actual_name
            or actual_name in (".", "..")
            or not stat.S_ISDIR(recovery_parent.st_mode)
        ):
            refuse()
        print(
            "RECOVERY",
            actual_root,
            actual_parent,
            actual_name,
            ":".join(str(value) for value in signature(recovery_parent)),
            ":".join(str(value) for value in signature(held_value)),
            sep="\t",
        )
    except (OSError, Refusal, ValueError):
        print(
            "RECOVERY_UNRESOLVED",
            f"{expected_root[0]}:{expected_root[1]}:{expected_root[2]}:{expected_root[3]}",
            sep="\t",
        )

try:
    verify_original_root()
    outer_name, outer_fd, _, outer_signature = create_private_quarantine(
        parent_fd,
        "tsuri-owned-retire",
        directory_flags,
        uid,
        signature,
        Refusal,
        parent_path,
    )
    verify_original_root()
    rename_noreplace(parent_fd, root_name, outer_fd, held_root_name)
    moved_root = current_entry(outer_fd, held_root_name)
    held_root = os.fstat(root_fd)
    if entry_identity(moved_root) != entry_identity(held_root):
        restore_moved_without_deleting(
            outer_fd,
            held_root_name,
            parent_fd,
            root_name,
            moved_root,
        )
    # Ownership linearizes only after no-replace moved the saved inode into this
    # freshly-created 0700, random, transaction-private quarantine and the held
    # FD/dev:ino check succeeded. Source/destination races before this point
    # refuse without deletion. Deliberate same-UID discovery and mutation of the
    # private quarantine after this point is the same-principal threat boundary.
    root_isolated = True
    require_absent(parent_fd, root_name)

    def verify_outer():
        parent_value = os.fstat(parent_fd)
        outer_value = os.fstat(outer_fd)
        outer_current = current_entry(parent_fd, outer_name)
        if (
            signature(parent_value) != expected_parent
            or signature(outer_value) != outer_signature
            or signature(outer_current) != outer_signature
        ):
            refuse()

    def verify_isolated_root():
        verify_outer()
        root_value = os.fstat(root_fd)
        root_current = current_entry(outer_fd, held_root_name)
        if (
            signature(root_value) != expected_root
            or signature(root_current) != expected_root
        ):
            refuse()
        require_absent(parent_fd, root_name)

    verify_isolated_root()
    entries_name, entries_fd, _, entries_signature = create_private_quarantine(
        root_fd,
        "tsuri-owned-entries",
        directory_flags,
        uid,
        signature,
        Refusal,
        root_path,
    )

    def verify_entries():
        verify_isolated_root()
        entries_value = os.fstat(entries_fd)
        entries_current = current_entry(root_fd, entries_name)
        if (
            signature(entries_value) != entries_signature
            or signature(entries_current) != entries_signature
        ):
            refuse()

    def verify_quarantined_entry(slot, held_fd, expected):
        verify_entries()
        held_value = os.fstat(held_fd)
        current = current_entry(entries_fd, slot)
        require_same_entry(expected, held_value)
        require_same_entry(held_value, current)

    def finalize_quarantined_entry(slot, held_fd, expected):
        verify_quarantined_entry(slot, held_fd, expected)
        final_slot = f"final.{secrets.token_hex(16)}"
        rename_noreplace(entries_fd, slot, entries_fd, final_slot)
        moved = current_entry(entries_fd, final_slot)
        if entry_identity(moved) != entry_identity(expected):
            restore_moved_without_deleting(
                entries_fd,
                final_slot,
                entries_fd,
                slot,
                moved,
            )
        require_absent(entries_fd, slot)
        verify_entries()
        require_same_entry(os.fstat(held_fd), current_entry(entries_fd, final_slot))
        # This validated no-replace move is the per-entry ownership
        # linearization point; only this private random name is deleted.
        return final_slot

    def finalize_quarantined_symlink(slot, expected):
        verify_entries()
        require_same_entry(expected, current_entry(entries_fd, slot))
        final_slot = f"final.{secrets.token_hex(16)}"
        rename_noreplace(entries_fd, slot, entries_fd, final_slot)
        moved = current_entry(entries_fd, final_slot)
        if entry_identity(moved) != entry_identity(expected):
            restore_moved_without_deleting(
                entries_fd,
                final_slot,
                entries_fd,
                slot,
                moved,
            )
        require_absent(entries_fd, slot)
        verify_entries()
        require_same_entry(expected, current_entry(entries_fd, final_slot))
        return final_slot

    def isolate_entry(directory_fd, name):
        if not name or name in (".", "..") or "/" in name:
            refuse()
        verify_entries()
        before = current_entry(directory_fd, name)
        if before.st_uid != uid:
            refuse()
        held_fd = -1
        if stat.S_ISDIR(before.st_mode):
            held_fd = os.open(name, directory_flags, dir_fd=directory_fd)
            held_value = os.fstat(held_fd)
            if not stat.S_ISDIR(held_value.st_mode):
                os.close(held_fd)
                refuse()
            require_same_entry(before, held_value)
        elif stat.S_ISREG(before.st_mode):
            held_fd = os.open(name, file_flags, dir_fd=directory_fd)
            held_value = os.fstat(held_fd)
            if not stat.S_ISREG(held_value.st_mode):
                os.close(held_fd)
                refuse()
            require_same_entry(before, held_value)
        elif stat.S_ISLNK(before.st_mode):
            held_value = before
        else:
            refuse()
        # Recheck the parent name after open and before any recursion/mutation.
        try:
            require_same_entry(held_value, current_entry(directory_fd, name))
            slot = f"entry.{secrets.token_hex(16)}"
            rename_noreplace(directory_fd, name, entries_fd, slot)
            moved = current_entry(entries_fd, slot)
            if entry_identity(moved) != entry_identity(held_value):
                restore_moved_without_deleting(
                    entries_fd,
                    slot,
                    directory_fd,
                    name,
                    moved,
                )
            require_absent(directory_fd, name)
            return slot, held_fd, held_value
        except BaseException:
            if held_fd >= 0:
                os.close(held_fd)
            raise

    def retire(directory_fd, binding=None):
        if binding is not None:
            binding()
        for name in sorted(os.listdir(directory_fd)):
            if directory_fd == root_fd and name == entries_name:
                continue
            if binding is not None:
                binding()
            slot, held_fd, held_value = isolate_entry(directory_fd, name)
            try:
                if stat.S_ISDIR(held_value.st_mode):
                    def child_binding():
                        verify_quarantined_entry(slot, held_fd, held_value)
                    # The held child is rebound through its quarantine name
                    # immediately before descending into its contents.
                    child_binding()
                    retire(held_fd, child_binding)
                    child_binding()
                    if os.listdir(held_fd):
                        refuse()
                    child_binding()
                    final_slot = finalize_quarantined_entry(
                        slot,
                        held_fd,
                        held_value,
                    )
                    os.rmdir(final_slot, dir_fd=entries_fd)
                    require_absent(entries_fd, final_slot)
                elif stat.S_ISREG(held_value.st_mode):
                    final_slot = finalize_quarantined_entry(
                        slot,
                        held_fd,
                        held_value,
                    )
                    os.unlink(final_slot, dir_fd=entries_fd)
                    if os.fstat(held_fd).st_nlink != 0:
                        refuse()
                    require_absent(entries_fd, final_slot)
                else:
                    final_slot = finalize_quarantined_symlink(slot, held_value)
                    os.unlink(final_slot, dir_fd=entries_fd)
                    require_absent(entries_fd, final_slot)
            finally:
                if held_fd >= 0:
                    os.close(held_fd)

    retire(root_fd, verify_isolated_root)
    verify_entries()
    if os.listdir(entries_fd):
        refuse()
    entries_value = os.fstat(entries_fd)
    require_same_entry(entries_value, current_entry(root_fd, entries_name))
    final_entries_name = f"entry-quarantine.{secrets.token_hex(16)}"
    rename_noreplace(root_fd, entries_name, outer_fd, final_entries_name)
    moved_entries = current_entry(outer_fd, final_entries_name)
    if entry_identity(entries_value) != entry_identity(moved_entries):
        restore_moved_without_deleting(
            outer_fd,
            final_entries_name,
            root_fd,
            entries_name,
            moved_entries,
        )
    require_absent(root_fd, entries_name)
    verify_isolated_root()
    verify_isolated_root()
    require_same_entry(entries_value, current_entry(outer_fd, final_entries_name))
    os.rmdir(final_entries_name, dir_fd=outer_fd)
    require_absent(outer_fd, final_entries_name)
    os.close(entries_fd)
    entries_fd = -1

    verify_isolated_root()
    if os.listdir(root_fd):
        refuse()
    # Final root rmdir is against the already-isolated quarantine name, and
    # parent name -> held root is reverified immediately before the mutation.
    verify_isolated_root()
    os.rmdir(held_root_name, dir_fd=outer_fd)
    require_absent(outer_fd, held_root_name)
    root_isolated = False
    verify_outer()
    if os.listdir(outer_fd):
        refuse()
    verify_outer()
    cleanup_empty_private_quarantine(
        parent_fd,
        outer_name,
        outer_fd,
        outer_signature,
        signature,
        Refusal,
    )
    require_absent(parent_fd, outer_name)
except (OSError, Refusal, ValueError, PrivateQuarantineResidue) as error:
    if isinstance(error, PrivateQuarantineResidue):
        print(
            f"owned-tree empty quarantine residue: "
            f"{error.name} ({error.identity})",
            file=sys.stderr,
        )
    if outer_fd >= 0 and root_isolated:
        try:
            moved_root = current_entry(outer_fd, held_root_name)
            require_same_entry(os.fstat(root_fd), moved_root)
            require_absent(parent_fd, root_name)
            rename_noreplace(outer_fd, held_root_name, parent_fd, root_name)
            require_same_entry(os.fstat(root_fd), current_entry(parent_fd, root_name))
            require_same_entry(os.fstat(root_fd), os.stat(root_path, follow_symlinks=False))
            root_isolated = False
        except (OSError, Refusal, ValueError):
            report_recovery()
    if outer_fd >= 0 and not root_isolated:
        try:
            cleanup_empty_private_quarantine(
                parent_fd,
                outer_name,
                outer_fd,
                outer_signature,
                signature,
                Refusal,
            )
        except (OSError, Refusal):
            print(
                f"owned-tree empty quarantine residue: "
                f"{os.path.join(parent_path, outer_name)} "
                f"({':'.join(str(value) for value in outer_signature)})",
                file=sys.stderr,
            )
    raise SystemExit(125)
finally:
    if entries_fd >= 0:
        os.close(entries_fd)
    if outer_fd >= 0:
        os.close(outer_fd)
    if root_fd >= 0:
        os.close(root_fd)
    os.close(parent_fd)
PY
		)"; then
		transaction_status=0
	else
		transaction_status=$?
	fi
	if [[ "$transaction_status" != "0" ]]; then
		if [[ "$transaction_output" == RECOVERY$'\t'* ]]; then
			local _recovery_tag _recovery_root _recovery_parent _recovery_name
			local _recovery_parent_signature _recovery_root_signature _recovery_extra
			IFS=$'\t' read -r \
				_recovery_tag _recovery_root _recovery_parent _recovery_name \
				_recovery_parent_signature _recovery_root_signature _recovery_extra \
				<<<"$transaction_output"
			if [[ -z "$_recovery_extra" \
				&& "$_recovery_root" == /* \
				&& "$_recovery_parent" == /* \
				&& -n "$_recovery_name" \
				&& "$_recovery_name" != */* \
				&& "$_recovery_parent_signature" =~ ^[0-9]+:[0-9]+:[0-9]+:[0-9]+$ \
				&& "$_recovery_root_signature" =~ ^[0-9]+:[0-9]+:[0-9]+:[0-9]+$ ]]; then
				owned_tree_authority_paths[$authority]="$_recovery_root"
				owned_tree_authority_parents[$authority]="$_recovery_parent"
				owned_tree_authority_names[$authority]="$_recovery_name"
				owned_tree_authority_parent_signatures[$authority]="$_recovery_parent_signature"
				owned_tree_authority_root_signatures[$authority]="$_recovery_root_signature"
				owned_tree_authority_recovery_paths[$authority]="$_recovery_root"
				echo "owned-tree cleanup retained recoverable quarantine: $_recovery_root ($_recovery_root_signature)" >&2
			else
				echo "owned-tree cleanup emitted an invalid recovery authority" >&2
			fi
		elif [[ "$transaction_output" == RECOVERY_UNRESOLVED$'\t'* ]]; then
			echo "owned-tree cleanup could not resolve the externally moved root: ${transaction_output#*$'\t'}" >&2
		fi
		return 125
	fi
	owned_tree_authority_active[$authority]="0"
	owned_tree_authority_recovery_paths[$authority]=""
}

early_cleanup_persist() {
  local exit_status="${1:-$?}" _early_owned_kind _early_path _early_identity
  local _early_owned_root="" _early_owned_authority=""
  local pending_cleanup_failed=0
  if [[ "$owned_tree_registration_in_progress" == "1" ]]; then
    [[ "$owned_tree_registration_signal_status" == "0" ]] && \
      owned_tree_registration_signal_status="$exit_status"
    return 0
  fi
  trap - EXIT HUP INT TERM
  if [[ -n "$owned_tree_registration_pending_root" ]]; then
    echo "owned-tree registration failed; preserving unregistered root: $owned_tree_registration_pending_root" >&2
    exit_status=125
  fi
  if ! cleanup_pending_managed_child; then
    exit_status=125
    pending_cleanup_failed=1
  fi
  if ! title_exterior_cleanup_barrier_marker_authority; then
    exit_status=125
  fi
  if [[ "$pending_cleanup_failed" == "1" ]]; then
    echo "persist early cleanup retained all runner recovery artifacts after pending cleanup failure" >&2
    exit 125
  fi
  if [[ -n "$managed_child_log" && ( -e "$managed_child_log" || -L "$managed_child_log" ) ]]; then
    remove_owned_cleanup_file_exact "$managed_child_log" "$managed_child_log_identity" || exit_status=125
  fi
  if [[ -n "$managed_handoff_root" || -n "$managed_handoff_root_authority" ]]; then
    retire_owned_tree_exact "$managed_handoff_root" "$managed_handoff_root_authority" || exit_status=125
  fi
  for _early_path in "$boot_output" "$boot_log"; do
    if [[ "$_early_path" == "$boot_output" ]]; then
      _early_identity="$boot_output_identity"
    else
      _early_identity="$boot_log_identity"
    fi
    if [[ -n "${_early_path:-}" && ( -e "$_early_path" || -L "$_early_path" ) ]]; then
      remove_owned_cleanup_file_exact "$_early_path" "$_early_identity" || exit_status=125
    fi
  done
  for _early_owned_kind in boot focus; do
    case "$_early_owned_kind" in
      boot)
        _early_owned_root="$boot_home"
        _early_owned_authority="$boot_home_authority"
        ;;
      focus)
        _early_owned_root="$focus_root"
        _early_owned_authority="$focus_root_authority"
        ;;
    esac
    if [[ -n "$_early_owned_root" || -n "$_early_owned_authority" ]]; then
      retire_owned_tree_exact \
        "$_early_owned_root" "$_early_owned_authority" || exit_status=125
    fi
  done
  exit "$exit_status"
}
trap 'early_cleanup_persist 129' HUP
trap 'early_cleanup_persist 130' INT
trap 'early_cleanup_persist 143' TERM

capture_process_collection() {
	local snapshot pid start generation ppid pgid sid state command requested_pid="${1:-}"
	local -a python_args=("$ROOT/tools/export_command_runner.py")
	[[ -z "$requested_pid" || "$requested_pid" =~ ^[1-9][0-9]*$ ]] || return 125
	[[ -z "$requested_pid" ]] || python_args+=("$requested_pid")
	managed_collection_pids=()
	managed_collection_starts=()
	managed_collection_generations=()
	managed_collection_ppids=()
	managed_collection_pgids=()
	managed_collection_sids=()
	managed_collection_states=()
	managed_collection_commands=()
	if ! snapshot="$(
		close_owned_tree_authority_fds_for_child || exit 125
		LC_ALL=C python3 - "${python_args[@]}" <<'PY'
import importlib.util
import os
import re
import subprocess
import sys

helper_path = sys.argv[1]
module_name = "_tsuri_export_command_runner_generation"
spec = importlib.util.spec_from_file_location(module_name, helper_path)
if spec is None or spec.loader is None:
    raise SystemExit(125)
module = importlib.util.module_from_spec(spec)
# Dataclasses and other import-time helpers require the module to be published
# before exec_module. Keep this identical to the production consumer import.
sys.modules[module_name] = module
spec.loader.exec_module(module)

generation_pattern = re.compile(r"(?:linux:[0-9]+|darwin:[0-9]+:[0-9]+)\Z")
requested_pid = None
if len(sys.argv) == 3:
    if not re.fullmatch(r"[1-9][0-9]*", sys.argv[2]):
        raise SystemExit(125)
    requested_pid = int(sys.argv[2])
elif len(sys.argv) != 2:
    raise SystemExit(125)
try:
    precise_generation = module._precise_generation_token
    generation_error = module.OwnerLeaseError
    candidate_churn = module._candidate_churn
except AttributeError:
    raise SystemExit(125)

def generation_or_none(pid):
    try:
        token = precise_generation(pid)
    except generation_error:
        if candidate_churn(pid):
            return None
        # A live process without a precise Darwin/Linux token is not safely
        # distinguishable from a reused PID.
        raise
    if not isinstance(token, str) or not generation_pattern.fullmatch(token):
        raise SystemExit(125)
    return token

def session_or_none(pid):
    try:
        sid = os.getsid(pid)
    except ProcessLookupError as error:
        if candidate_churn(pid):
            return None
        raise generation_error("owned lease session is unavailable") from error
    except (PermissionError, OSError) as error:
        raise generation_error("owned lease session cannot be inspected") from error
    if not isinstance(sid, int) or isinstance(sid, bool) or sid <= 0:
        raise generation_error("owned lease session is invalid")
    return sid

if requested_pid is not None:
    try:
        before = generation_or_none(requested_pid)
        if before is None:
            raise SystemExit(0)
        diagnostic_output = subprocess.check_output(
            [
                "ps",
                "-p",
                str(requested_pid),
                "-o",
                "pid=,uid=,lstart=,ppid=,pgid=,sess=,state=,command=",
            ],
            text=True,
            stderr=subprocess.DEVNULL,
            timeout=1.0,
        )
        lines = diagnostic_output.splitlines()
        if len(lines) != 1:
            if not lines and candidate_churn(requested_pid):
                raise SystemExit(0)
            raise SystemExit(125)
        fields = lines[0].split(None, 11)
        if len(fields) != 12:
            raise SystemExit(125)
        (
            raw_pid,
            raw_uid,
            weekday,
            month,
            day,
            clock,
            year,
            raw_ppid,
            raw_pgid,
            raw_sid,
            state,
            command,
        ) = fields
        numeric = (raw_pid, raw_uid, raw_ppid, raw_pgid, raw_sid)
        if not all(field.isdigit() for field in numeric):
            raise SystemExit(125)
        pid, process_uid, ppid, pgid, raw_ps_sid = map(int, numeric)
        if process_uid != os.getuid() or pid != requested_pid:
            if candidate_churn(requested_pid):
                raise SystemExit(0)
            raise SystemExit(125)
        start = " ".join((weekday, month, day, clock, year))
        command = command.replace("\t", " ")
        if pid <= 0 or ppid < 0 or pgid <= 0 or not state or not command:
            raise SystemExit(125)
        sid = session_or_none(requested_pid)
        if sid is None:
            raise SystemExit(0)
        after = generation_or_none(requested_pid)
        if after is None:
            raise SystemExit(0)
        if after != before:
            raise SystemExit(125)
        print("\t".join(map(str, (pid, start, before, ppid, pgid, sid, state, command))))
    except subprocess.CalledProcessError as error:
        if error.returncode == 1:
            try:
                retired = candidate_churn(requested_pid)
            except generation_error:
                raise SystemExit(125)
            if retired:
                raise SystemExit(0)
        raise SystemExit(125)
    except (OSError, subprocess.TimeoutExpired, generation_error):
        raise SystemExit(125)
    raise SystemExit(0)

try:
    pid_output = subprocess.check_output(
        ["ps", "-axo", "pid=,uid="],
        text=True,
        stderr=subprocess.DEVNULL,
        timeout=1.0,
    )
except (OSError, subprocess.CalledProcessError, subprocess.TimeoutExpired):
    raise SystemExit(125)

uid = os.getuid()
candidate_pids = []
for line in pid_output.splitlines():
    fields = line.split()
    if len(fields) != 2 or not all(field.isdigit() for field in fields):
        raise SystemExit(125)
    pid, process_uid = map(int, fields)
    if pid > 0 and process_uid == uid:
        candidate_pids.append(pid)

before = {}
try:
    for pid in candidate_pids:
        token = generation_or_none(pid)
        if token is not None:
            before[pid] = token
    diagnostic_output = subprocess.check_output(
        [
            "ps",
            "-axo",
            "pid=,uid=,lstart=,ppid=,pgid=,sess=,state=,command=",
        ],
        text=True,
        stderr=subprocess.DEVNULL,
        timeout=1.0,
    )
except (
    OSError,
    subprocess.CalledProcessError,
    subprocess.TimeoutExpired,
    generation_error,
):
    raise SystemExit(125)

records = []
for line in diagnostic_output.splitlines():
    fields = line.split(None, 11)
    if len(fields) != 12:
        raise SystemExit(125)
    (
        raw_pid,
        raw_uid,
        weekday,
        month,
        day,
        clock,
        year,
        raw_ppid,
        raw_pgid,
        raw_sid,
        state,
        command,
    ) = fields
    numeric = (raw_pid, raw_uid, raw_ppid, raw_pgid, raw_sid)
    if not all(field.isdigit() for field in numeric):
        raise SystemExit(125)
    pid, process_uid, ppid, pgid, raw_ps_sid = map(int, numeric)
    if process_uid != uid or pid not in before:
        continue
    start = " ".join((weekday, month, day, clock, year))
    command = command.replace("\t", " ")
    if pid <= 0 or ppid < 0 or pgid <= 0 or not state or not command:
        raise SystemExit(125)
    sid = session_or_none(pid)
    if sid is None:
        continue
    records.append((pid, start, before[pid], ppid, pgid, sid, state, command))

stable_records = []
try:
    for record in records:
        pid = record[0]
        after = generation_or_none(pid)
        if after is None:
            continue
        if after != record[2]:
            # The diagnostic tuple was collected across a PID generation
            # boundary. Reject the complete collection instead of mixing it.
            raise SystemExit(125)
        stable_records.append(record)
except generation_error:
    raise SystemExit(125)

if not stable_records:
    raise SystemExit(125)
for record in stable_records:
    print("\t".join(map(str, record)))
PY
	)"; then
		return 125
	fi
	if [[ -z "$snapshot" ]]; then
		[[ -n "$requested_pid" ]] || return 125
		managed_process_snapshot=""
		managed_collection_epoch=$((managed_collection_epoch + 1))
		return 0
	fi
	managed_process_snapshot="$snapshot"
	while IFS=$'\t' read -r pid start generation ppid pgid sid state command; do
		[[ "$pid" =~ ^[1-9][0-9]*$ && "$ppid" =~ ^[0-9]+$ \
			&& "$pgid" =~ ^[1-9][0-9]*$ && "$sid" =~ ^[1-9][0-9]*$ \
			&& "$generation" =~ ^(linux:[0-9]+|darwin:[0-9]+:[0-9]+)$ \
			&& -n "$start" && -n "$state" && -n "$command" ]] || return 125
		managed_collection_pids+=("$pid")
		managed_collection_starts+=("$start")
		managed_collection_generations+=("$generation")
		managed_collection_ppids+=("$ppid")
		managed_collection_pgids+=("$pgid")
		managed_collection_sids+=("$sid")
		managed_collection_states+=("$state")
		managed_collection_commands+=("$command")
	done <<<"$snapshot"
	managed_collection_epoch=$((managed_collection_epoch + 1))
}

load_process_record_from_collection() {
	local sought="$1" index
	[[ "$sought" =~ ^[1-9][0-9]*$ ]] || return 125
	for index in "${!managed_collection_pids[@]}"; do
		if [[ "${managed_collection_pids[$index]}" == "$sought" ]]; then
			managed_record_pid="${managed_collection_pids[$index]}"
			managed_record_start="${managed_collection_starts[$index]}"
			managed_record_generation="${managed_collection_generations[$index]}"
			managed_record_ppid="${managed_collection_ppids[$index]}"
			managed_record_pgid="${managed_collection_pgids[$index]}"
			managed_record_sid="${managed_collection_sids[$index]}"
			managed_record_state="${managed_collection_states[$index]}"
			managed_record_command="${managed_collection_commands[$index]}"
			return 0
		fi
	done
	managed_record_pid=""
	managed_record_start=""
	managed_record_generation=""
	managed_record_ppid=""
	managed_record_pgid=""
	managed_record_sid=""
	managed_record_state=""
	managed_record_command=""
	return 1
}

read_process_identity() {
	local pid="$1"
	capture_process_collection || return 125
	load_process_record_from_collection "$pid"
}

spawn_ledger_index_for() {
	local sought_pid="$1" sought_role="${2:-}" sought_generation="${3:-}" index
	for ((index=${#managed_spawn_ledger_pids[@]} - 1; index >= 0; index--)); do
		if [[ "${managed_spawn_ledger_pids[$index]}" == "$sought_pid" \
			&& ( -z "$sought_role" || "${managed_spawn_ledger_roles[$index]}" == "$sought_role" ) \
			&& ( -z "$sought_generation" \
				|| "${managed_spawn_ledger_generations[$index]}" == "$sought_generation" ) ]]; then
			printf '%s\n' "$index"
			return 0
		fi
	done
	return 1
}

register_pending_spawn_pid() {
	local pid="$1" role="$2" wait_nonce="${3:-}" existing_index
	[[ "$managed_spawn_in_progress" == "1" && "$pid" =~ ^[1-9][0-9]*$ && -n "$role" ]] || return 125
	if [[ -n "$wait_nonce" ]]; then
		[[ "$wait_nonce" =~ ^[0-9a-f]{32}$ \
			&& "$wait_nonce" == "$managed_wait_nonce" \
			&& "$role" == "visual-persist-runner:$wait_nonce" ]] || return 125
	fi
	if existing_index="$(spawn_ledger_index_for "$pid")"; then
		[[ "${managed_spawn_ledger_wait_states[$existing_index]}" == "complete" ]] || return 125
	fi
	managed_spawn_ledger_pids+=("$pid")
	managed_spawn_ledger_roles+=("$role")
	managed_spawn_ledger_starts+=("")
	managed_spawn_ledger_generations+=("")
	managed_spawn_ledger_ppids+=("")
	managed_spawn_ledger_pgids+=("")
	managed_spawn_ledger_sids+=("")
	managed_spawn_ledger_commands+=("")
	managed_spawn_ledger_states+=(pending)
	managed_spawn_ledger_wait_states+=(ready)
	managed_spawn_ledger_wait_statuses+=("")
	managed_spawn_ledger_wait_counts+=(0)
	managed_spawn_ledger_wait_nonces+=("$wait_nonce")
	managed_spawn_ledger_diagnostics+=("")
	managed_spawn_ledger_recovery_states+=(pending-generation)
	managed_pending_child_pid="$pid"
	managed_pending_wait_nonce="$wait_nonce"
	managed_pending_child_diagnostic=""
	managed_pending_recovery_state=pending-generation
}

capture_pending_managed_identity() {
	local pid="$1" role="${2:-visual-persist-runner}" index previous="" tuple
	index="$(spawn_ledger_index_for "$pid" "$role")" || return 125
	[[ "${managed_spawn_ledger_states[$index]}" == "pending" ]] || return 125
	for _pending_try in $(seq 1 100); do
		capture_process_collection "$pid" || return 125
		if ! load_process_record_from_collection "$pid"; then
			return 125
		fi
		tuple="$managed_record_generation|$managed_record_start|$managed_record_ppid|$managed_record_pgid|$managed_record_sid|$managed_record_command"
		if [[ "$managed_record_ppid" =~ ^[1-9][0-9]*$ && -n "$managed_record_state" \
			&& "$managed_record_generation" =~ ^(linux:[0-9]+|darwin:[0-9]+:[0-9]+)$ \
			&& "$tuple" == "$previous" ]]; then
			managed_pending_child_start="$managed_record_start"
			managed_pending_child_generation="$managed_record_generation"
			managed_pending_child_parent="$managed_record_ppid"
			managed_pending_child_group="$managed_record_pgid"
			managed_pending_child_sid="$managed_record_sid"
			managed_pending_child_command="$managed_record_command"
			managed_spawn_ledger_starts[$index]="$managed_record_start"
			managed_spawn_ledger_generations[$index]="$managed_record_generation"
			managed_spawn_ledger_ppids[$index]="$managed_record_ppid"
			managed_spawn_ledger_pgids[$index]="$managed_record_pgid"
			managed_spawn_ledger_sids[$index]="$managed_record_sid"
			managed_spawn_ledger_commands[$index]="$managed_record_command"
			managed_spawn_ledger_states[$index]=published
			return 0
		fi
		previous="$tuple"
		run_without_owned_tree_authority sleep 0.01
	done
	return 125
}

promote_spawn_identity() {
	local pid="$1" role="$2" generation="${3:-}" index
	index="$(spawn_ledger_index_for "$pid" "$role" "$generation")" || return 125
	[[ "${managed_spawn_ledger_states[$index]}" == "published" \
		&& "${managed_spawn_ledger_generations[$index]}" =~ ^(linux:[0-9]+|darwin:[0-9]+:[0-9]+)$ \
		&& -n "${managed_spawn_ledger_starts[$index]}" \
		&& -n "${managed_spawn_ledger_ppids[$index]}" \
		&& -n "${managed_spawn_ledger_pgids[$index]}" \
		&& -n "${managed_spawn_ledger_sids[$index]}" \
		&& -n "${managed_spawn_ledger_commands[$index]}" ]] || return 125
	managed_spawn_ledger_states[$index]=promoted
}

promote_pending_managed_identity() {
	local role="${1:-visual-persist-runner}" index
	[[ -n "$managed_pending_child_pid" \
		&& "$managed_pending_child_generation" =~ ^(linux:[0-9]+|darwin:[0-9]+:[0-9]+)$ ]] || return 125
	promote_spawn_identity \
		"$managed_pending_child_pid" "$role" "$managed_pending_child_generation" || return 125
	index="$(spawn_ledger_index_for \
		"$managed_pending_child_pid" "$role" "$managed_pending_child_generation")" || return 125
	managed_child_pid="$managed_pending_child_pid"
	managed_child_start="${managed_spawn_ledger_starts[$index]}"
	managed_child_generation="${managed_spawn_ledger_generations[$index]}"
	managed_child_parent="${managed_spawn_ledger_ppids[$index]}"
	managed_child_group="${managed_spawn_ledger_pgids[$index]}"
	managed_child_sid="${managed_spawn_ledger_sids[$index]}"
	managed_child_command="${managed_spawn_ledger_commands[$index]}"
	managed_pending_child_pid=""
	managed_pending_child_start=""
	managed_pending_child_generation=""
	managed_pending_wait_nonce=""
	managed_pending_child_diagnostic=""
	managed_pending_recovery_state=""
	managed_pending_child_parent=""
	managed_pending_child_group=""
	managed_pending_child_sid=""
	managed_pending_child_command=""
}

begin_signal_critical_spawn() {
	[[ "$managed_spawn_in_progress" == "0" ]] || return 125
	managed_spawn_in_progress=1
}

finish_signal_critical_spawn() {
	managed_spawn_in_progress=0
}

publish_signal_critical_spawn() {
	local pid="$1" role="$2"
	if ! register_pending_spawn_pid "$pid" "$role" \
		|| ! capture_pending_managed_identity "$pid" "$role" \
		|| ! promote_spawn_identity "$pid" "$role" "$managed_pending_child_generation"; then
		finish_signal_critical_spawn
		return 125
	fi
	clear_pending_managed_identity
	finish_signal_critical_spawn
}

load_spawn_ledger_identity() {
	local pid="$1" role="$2" generation="${3:-}" index
	index="$(spawn_ledger_index_for "$pid" "$role" "$generation")" || return 125
	[[ "${managed_spawn_ledger_states[$index]}" == "promoted" \
		&& "${managed_spawn_ledger_generations[$index]}" =~ ^(linux:[0-9]+|darwin:[0-9]+:[0-9]+)$ ]] || return 125
	managed_record_pid="$pid"
	managed_record_start="${managed_spawn_ledger_starts[$index]}"
	managed_record_generation="${managed_spawn_ledger_generations[$index]}"
	managed_record_ppid="${managed_spawn_ledger_ppids[$index]}"
	managed_record_pgid="${managed_spawn_ledger_pgids[$index]}"
	managed_record_sid="${managed_spawn_ledger_sids[$index]}"
	managed_record_command="${managed_spawn_ledger_commands[$index]}"
}

# CONSUMER_RAW_SIGNAL_FIXTURE_BEGIN
fixture_kill_pid() {
	local pid="$1"
	[[ "$pid" =~ ^[1-9][0-9]*$ ]] || return 125
	kill -KILL "$pid" 2>/dev/null || return 125
}
# CONSUMER_RAW_SIGNAL_FIXTURE_END

# Live contract selectors only. Production evidence cleanup never calls these
# fixture helpers and never acquires their arbitrary-child signal authority.
cleanup_fixture_owned_spawn() {
	local pid="$1" role="$2" requested_generation="${3:-}" index
	local saved_generation saved_start saved_ppid saved_pgid saved_sid saved_command
	load_spawn_ledger_identity "$pid" "$role" "$requested_generation" || return 125
	saved_generation="$managed_record_generation"
	index="$(spawn_ledger_index_for "$pid" "$role" "$saved_generation")" || return 125
	saved_start="$managed_record_start"
	saved_ppid="$managed_record_ppid"
	saved_pgid="$managed_record_pgid"
	saved_sid="$managed_record_sid"
	saved_command="$managed_record_command"
	capture_process_collection "$pid" || return 125
	if load_process_record_from_collection "$pid"; then
		if [[ "$managed_record_state" != Z* ]]; then
			[[ "$managed_record_pid" == "$pid" \
				&& "$managed_record_generation" == "$saved_generation" \
				&& "$managed_record_start" == "$saved_start" \
				&& "$managed_record_pgid" == "$saved_pgid" \
				&& "$managed_record_sid" == "$saved_sid" \
				&& "$managed_record_command" == "$saved_command" \
				&& "$managed_record_ppid" == "$saved_ppid" ]] || return 125
			fixture_kill_pid "$pid" || return 125
		fi
	fi
	wait_owned_child_once "$pid" "$role" "$saved_generation" >/dev/null 2>&1
	[[ "${managed_spawn_ledger_wait_states[$index]}" == "complete" ]]
}

wait_owned_child_once() {
	local pid="$1" role="$2" requested_generation="${3:-}" index status generation
	if [[ -n "$requested_generation" ]]; then
		generation="$requested_generation"
	else
		index="$(spawn_ledger_index_for "$pid" "$role")" || return 125
		generation="${managed_spawn_ledger_generations[$index]}"
	fi
	[[ "$generation" =~ ^(linux:[0-9]+|darwin:[0-9]+:[0-9]+)$ ]] || return 125
	index="$(spawn_ledger_index_for "$pid" "$role" "$generation")" || return 125
	if [[ "${managed_spawn_ledger_wait_states[$index]}" == "complete" ]]; then
		return "${managed_spawn_ledger_wait_statuses[$index]}"
	fi
	[[ "${managed_spawn_ledger_wait_states[$index]}" == "ready" \
		|| "${managed_spawn_ledger_wait_states[$index]}" == "interrupted" ]] || return 125
	while :; do
		managed_spawn_ledger_wait_states[$index]=waiting
		if wait "$pid"; then
			status=0
		else
			status=$?
		fi
		capture_process_collection "$pid" || {
			managed_spawn_ledger_wait_states[$index]=interrupted
			return 125
		}
		if ! load_process_record_from_collection "$pid"; then
			[[ "$status" != "127" ]] || status=125
			managed_spawn_ledger_wait_states[$index]=complete
			managed_spawn_ledger_wait_statuses[$index]="$status"
			managed_spawn_ledger_wait_counts[$index]=$((managed_spawn_ledger_wait_counts[$index] + 1))
			return "$status"
		fi
		[[ "$managed_record_generation" == "$generation" ]] || {
			managed_spawn_ledger_wait_states[$index]=interrupted
			managed_spawn_ledger_wait_statuses[$index]="$status"
			return 125
		}
		if [[ "$managed_record_state" == Z* ]]; then
			# An interrupted wait can leave a direct child as a zombie. Re-enter
			# wait without signaling it; completion is published only after reap.
			managed_spawn_ledger_wait_states[$index]=interrupted
			continue
		fi
		managed_spawn_ledger_wait_states[$index]=interrupted
		managed_spawn_ledger_wait_statuses[$index]="$status"
		return 125
	done
}

clear_pending_managed_identity() {
	managed_pending_child_pid=""
	managed_pending_child_start=""
	managed_pending_child_generation=""
	managed_pending_wait_nonce=""
	managed_pending_child_diagnostic=""
	managed_pending_recovery_state=""
	managed_pending_child_parent=""
	managed_pending_child_group=""
	managed_pending_child_sid=""
	managed_pending_child_command=""
}

observe_pending_direct_child_job_state() {
	local pid="$1" jobs_output job_marker job_pid job_status _job_rest
	managed_pending_observation_state=unknown
	if [[ "$managed_pending_fixture_mode" == "1" ]]; then
		[[ "$managed_pending_observation_mock" =~ ^(absent|zombie|waitable|live|unknown)$ ]] \
			|| return 125
		managed_pending_observation_state="$managed_pending_observation_mock"
		return 0
	fi
	# `jobs` reads Bash's reserved direct-child table without consuming its
	# exactly-once wait status. Only an exact PID with a terminal job state is
	# independently waitable; running/stopped/unknown never authorize wait.
	jobs_output="$(LC_ALL=C jobs -l 2>/dev/null || true)"
	while read -r job_marker job_pid job_status _job_rest; do
		[[ "$job_pid" == "$pid" ]] || continue
		case "$job_status" in
			Done|Exit|Terminated|Killed)
				managed_pending_observation_state=waitable
				;;
			Running|Stopped)
				managed_pending_observation_state=live
				;;
			*)
				managed_pending_observation_state=unknown
				;;
		esac
		return 0
	done <<<"$jobs_output"
}

observe_pending_direct_child_once() {
	local pid="$1" job_state
	observe_pending_direct_child_job_state "$pid" || return 125
	if [[ "$managed_pending_fixture_mode" == "1" ]]; then
		return 0
	fi
	job_state="$managed_pending_observation_state"
	if ! capture_process_collection; then
		managed_pending_observation_state="$job_state"
		return 0
	fi
	if ! load_process_record_from_collection "$pid"; then
		managed_pending_observation_state=absent
	elif [[ "$managed_record_state" == Z* ]]; then
		managed_pending_observation_state=zombie
	else
		# A fresh live ps record dominates a stale terminal jobs line.
		managed_pending_observation_state=live
	fi
}

pending_direct_child_is_bounded_waitable() {
	local pid="$1" attempt
	managed_pending_observation_state=unknown
	for ((attempt = 1; attempt <= PERSIST_PENDING_WAIT_OBSERVATION_ATTEMPTS; attempt++)); do
		observe_pending_direct_child_once "$pid" || \
			managed_pending_observation_state=unknown
		case "$managed_pending_observation_state" in
			absent|zombie|waitable)
				managed_pending_observation_attempts="$attempt"
				return 0
				;;
			live|unknown)
				;;
			*)
				managed_pending_observation_state=unknown
				;;
		esac
	done
	managed_pending_observation_attempts="$PERSIST_PENDING_WAIT_OBSERVATION_ATTEMPTS"
	return 1
}

wait_pending_direct_child_once() {
	local pid="$1" role="$2" nonce="$3" index status
	[[ "$pid" == "$managed_pending_child_pid" \
		&& "$pid" =~ ^[1-9][0-9]*$ \
		&& "$nonce" =~ ^[0-9a-f]{32}$ \
		&& "$nonce" == "$managed_pending_wait_nonce" \
		&& "$nonce" == "$managed_wait_nonce" \
		&& "$role" == "visual-persist-runner:$nonce" ]] || return 125
	index="$(spawn_ledger_index_for "$pid" "$role")" || return 125
	[[ "${managed_spawn_ledger_pids[$index]}" == "$pid" \
		&& "${managed_spawn_ledger_roles[$index]}" == "$role" \
		&& "${managed_spawn_ledger_wait_nonces[$index]}" == "$nonce" \
		&& -z "${managed_spawn_ledger_generations[$index]}" \
		&& "${managed_spawn_ledger_states[$index]}" == "pending" \
		&& "${managed_spawn_ledger_wait_states[$index]}" == "ready" ]] || return 125
	# PID+nonce+role reserve Bash's direct-child wait status, but never authorize
	# a blocking wait. Reap only after bounded ps/jobs observation proves that
	# this exact reservation is absent, zombie, or terminal/waitable.
	if ! pending_direct_child_is_bounded_waitable "$pid"; then
		managed_pending_child_diagnostic="pending-generation-$managed_pending_observation_state-after-$managed_pending_observation_attempts-observations"
		managed_pending_recovery_state="${managed_pending_observation_state}-unverified"
		managed_spawn_ledger_diagnostics[$index]="$managed_pending_child_diagnostic"
		managed_spawn_ledger_recovery_states[$index]="$managed_pending_recovery_state"
		echo "persist runner generation unavailable; retaining pending recovery PID=$pid role=$role nonce=$nonce diagnostic=$managed_pending_child_diagnostic" >&2
		return 125
	fi
	# This authority comes only from Bash's direct-child table. It can reap once;
	# it must never authorize a signal, descendant adoption, or PID identity.
	managed_spawn_ledger_states[$index]=in_progress
	managed_spawn_ledger_wait_states[$index]=waiting
	if [[ "$managed_pending_fixture_mode" == "1" ]]; then
		[[ "$managed_pending_wait_status_mock" =~ ^[0-9]+$ \
			&& "$managed_pending_wait_status_mock" -le 255 ]] || return 125
		status="$managed_pending_wait_status_mock"
	else
		if wait "$pid"; then
			status=0
		else
			status=$?
		fi
	fi
	managed_spawn_ledger_states[$index]=complete
	managed_spawn_ledger_wait_states[$index]=complete
	managed_spawn_ledger_wait_statuses[$index]="$status"
	managed_spawn_ledger_wait_counts[$index]=$((managed_spawn_ledger_wait_counts[$index] + 1))
	managed_spawn_ledger_diagnostics[$index]="reaped-after-$managed_pending_observation_state"
	managed_spawn_ledger_recovery_states[$index]=complete
	return "$status"
}

cleanup_pending_managed_child() {
	local pid="$managed_pending_child_pid" role index expected_generation pending_wait_status
	[[ -n "$pid" ]] || return 0
	index="$(spawn_ledger_index_for "$pid")" || return 125
	role="${managed_spawn_ledger_roles[$index]}"
	expected_generation="${managed_spawn_ledger_generations[$index]}"
	if [[ -z "$expected_generation" ]]; then
		if [[ "${managed_spawn_ledger_wait_states[$index]}" == "complete" ]]; then
			clear_pending_managed_identity
			return 0
		fi
		if wait_pending_direct_child_once \
				"$pid" "$role" "${managed_spawn_ledger_wait_nonces[$index]}"; then
			pending_wait_status=0
		else
			pending_wait_status=$?
		fi
		if [[ "$pending_wait_status" == "125" \
			&& "${managed_spawn_ledger_states[$index]}" == "pending" \
			&& "${managed_spawn_ledger_wait_states[$index]}" == "ready" \
			&& "${managed_spawn_ledger_wait_counts[$index]}" == "0" \
			&& -n "${managed_spawn_ledger_diagnostics[$index]}" \
			&& -n "${managed_spawn_ledger_recovery_states[$index]}" ]]; then
			# Live/unknown pre-generation children retain their exact reservation
			# and recovery diagnostics. EXIT cleanup returns immediately without
			# clearing, signaling, or consuming their Bash wait status.
			return 125
		fi
		[[ "${managed_spawn_ledger_states[$index]}" == "complete" \
			&& "${managed_spawn_ledger_wait_states[$index]}" == "complete" \
			&& "${managed_spawn_ledger_wait_counts[$index]}" == "1" ]] || return 125
		clear_pending_managed_identity
		return 0
	fi
	capture_process_collection || return 125
	if ! load_process_record_from_collection "$pid"; then
		wait_owned_child_once "$pid" "$role" "$expected_generation" >/dev/null 2>&1
		[[ "${managed_spawn_ledger_wait_states[$index]}" == "complete" ]] || return 125
		clear_pending_managed_identity
		return 0
	fi
	if [[ "$managed_record_state" == Z* ]]; then
		wait_owned_child_once "$pid" "$role" "$expected_generation" >/dev/null 2>&1
		[[ "${managed_spawn_ledger_wait_states[$index]}" == "complete" ]] || return 125
		clear_pending_managed_identity
		return 0
	fi
	[[ "$managed_record_ppid" == "$$" ]] || return 125
	[[ "$expected_generation" =~ ^(linux:[0-9]+|darwin:[0-9]+:[0-9]+)$ \
		&& "$managed_record_generation" == "$expected_generation" \
		&& "$managed_record_start" == "${managed_spawn_ledger_starts[$index]}" \
		&& "$managed_record_pgid" == "${managed_spawn_ledger_pgids[$index]}" \
		&& "$managed_record_sid" == "${managed_spawn_ledger_sids[$index]}" \
		&& "$managed_record_command" == "${managed_spawn_ledger_commands[$index]}" ]] || return 125
	# Promotion did not complete, so managed_child_pid authority was never
	# published. Do not signal or block on this live PID. Preserve the direct
	# child reservation and all recovery diagnostics for explicit recovery.
	managed_pending_child_diagnostic=published-generation-live-without-outer-authority
	managed_pending_recovery_state=outer-runner-authority-unpublished
	managed_spawn_ledger_diagnostics[$index]="$managed_pending_child_diagnostic"
	managed_spawn_ledger_recovery_states[$index]="$managed_pending_recovery_state"
	managed_cleanup_required=1
	managed_keep_state=1
	return 125
}

validate_persist_temp_parent() {
  local requested="$1" canonical
  [[ -d "$requested" && ! -L "$requested" ]] || {
    echo "persist temporary parent must be a physical directory: $requested" >&2
    return 1
  }
  canonical="$(cd "$requested" && pwd -P)" || return 1
  case "$canonical" in
    /private/tmp|/private/tmp/tsuri_title_*) printf '%s\n' "$canonical" ;;
    *)
      echo "persist temporary parent is outside private tmp: $canonical" >&2
      return 1
      ;;
  esac
}

validate_owned_fixture_root() {
  local requested="$1" canonical
  [[ -n "$requested" && -d "$requested" && ! -L "$requested" ]] || return 1
  canonical="$(cd "$requested" 2>/dev/null && pwd -P)" || return 1
  [[ "$requested" == "$canonical" ]] || return 1
  case "$canonical" in
    /private/tmp/tsuri_title_*) ;;
    *) return 1 ;;
  esac
  [[ "${canonical%/*}" == "/private/tmp" ]] || return 1
  [[ "$(run_without_owned_tree_authority stat -f '%Su' "$canonical" 2>/dev/null || true)" \
    == "$(run_without_owned_tree_authority id -un)" ]]
}

create_owned_fixture_file() {
  local path="$1" content="$2"
  run_without_owned_tree_authority python3 - "$path" "$content" <<'PY'
import os
import stat
import sys

path, content = sys.argv[1:]
parent, name = os.path.split(path)
if not parent or not name or name in {'.', '..'} or '/' in name:
    raise SystemExit("fixture file must use a simple basename")
directory_flags = (
    os.O_RDONLY
    | getattr(os, "O_DIRECTORY", 0)
    | getattr(os, "O_NOFOLLOW", 0)
    | getattr(os, "O_NONBLOCK", 0)
    | getattr(os, "O_CLOEXEC", 0)
)
directory_fd = os.open(parent, directory_flags)
try:
    flags = (
        os.O_WRONLY
        | os.O_CREAT
        | os.O_EXCL
        | getattr(os, "O_NOFOLLOW", 0)
        | getattr(os, "O_NONBLOCK", 0)
        | getattr(os, "O_CLOEXEC", 0)
    )
    file_fd = os.open(name, flags, 0o600, dir_fd=directory_fd)
    try:
        value = os.fstat(file_fd)
        current = os.stat(name, dir_fd=directory_fd, follow_symlinks=False)
        if (
            not stat.S_ISREG(value.st_mode)
            or value.st_uid != os.getuid()
            or stat.S_IMODE(value.st_mode) != 0o600
            or value.st_nlink != 1
            or current.st_nlink != 1
            or (value.st_dev, value.st_ino) != (current.st_dev, current.st_ino)
        ):
            raise SystemExit(125)
        os.write(file_fd, (content + "\n").encode())
        os.fsync(file_fd)
        after = os.stat(name, dir_fd=directory_fd, follow_symlinks=False)
        if (value.st_dev, value.st_ino) != (after.st_dev, after.st_ino):
            raise SystemExit(125)
        os.fsync(directory_fd)
    finally:
        os.close(file_fd)
finally:
    os.close(directory_fd)
PY
}

write_owned_fixture_file() {
  local path="$1" content="$2" expected_identity="$3"
  [[ "$expected_identity" =~ ^[0-9]+:[0-9]+$ ]] || return 125
  run_without_owned_tree_authority python3 - "$path" "$content" "$expected_identity" <<'PY'
import os
import stat
import sys

path, content, raw_expected_identity = sys.argv[1:]
expected_identity = tuple(int(value) for value in raw_expected_identity.split(":"))
parent, name = os.path.split(path)
directory_flags = (
    os.O_RDONLY
    | getattr(os, "O_DIRECTORY", 0)
    | getattr(os, "O_NOFOLLOW", 0)
    | getattr(os, "O_NONBLOCK", 0)
    | getattr(os, "O_CLOEXEC", 0)
)
file_flags = (
    os.O_WRONLY
    | getattr(os, "O_NOFOLLOW", 0)
    | getattr(os, "O_NONBLOCK", 0)
    | getattr(os, "O_CLOEXEC", 0)
)
directory_fd = os.open(parent, directory_flags)
try:
    file_fd = os.open(name, file_flags, dir_fd=directory_fd)
    try:
        value = os.fstat(file_fd)
        current = os.stat(name, dir_fd=directory_fd, follow_symlinks=False)
        if (
            not stat.S_ISREG(value.st_mode)
            or value.st_uid != os.getuid()
            or stat.S_IMODE(value.st_mode) != 0o600
            or value.st_nlink != 1
            or current.st_nlink != 1
            or (value.st_dev, value.st_ino) != expected_identity
            or (value.st_dev, value.st_ino) != (current.st_dev, current.st_ino)
        ):
            raise SystemExit(125)
        os.ftruncate(file_fd, 0)
        os.lseek(file_fd, 0, os.SEEK_SET)
        os.write(file_fd, (content + "\n").encode())
        os.fsync(file_fd)
        after = os.stat(name, dir_fd=directory_fd, follow_symlinks=False)
        if (value.st_dev, value.st_ino) != (after.st_dev, after.st_ino):
            raise SystemExit(125)
        os.fsync(directory_fd)
    finally:
        os.close(file_fd)
finally:
    os.close(directory_fd)
PY
}

append_owned_fixture_record() {
  local path="$1" content="$2" root="${TSURI_PERSIST_CONTRACT_ROOT:-}" expected_identity=""
  validate_owned_fixture_root "$root" || {
    echo "persist child log record requires an owned physical contract root" >&2
    return 125
  }
  if [[ -e "$path" || -L "$path" ]]; then
    [[ -f "$path" && ! -L "$path" ]] || return 125
    expected_identity="$(run_without_owned_tree_authority stat -f '%d:%i' "$path" 2>/dev/null)" || return 125
  fi
  run_without_owned_tree_authority python3 - "$path" "$root" "$content" "$expected_identity" <<'PY'
import os
import stat
import sys

path, root, content, raw_expected_identity = sys.argv[1:]
parent, name = os.path.split(path)
if parent != root or not name or name in {'.', '..'} or '/' in name:
    raise SystemExit("persist child log record must be a direct child simple basename")
expected_identity = (
    tuple(int(value) for value in raw_expected_identity.split(":"))
    if raw_expected_identity
    else None
)
directory_flags = (
    os.O_RDONLY
    | getattr(os, "O_DIRECTORY", 0)
    | getattr(os, "O_NOFOLLOW", 0)
    | getattr(os, "O_NONBLOCK", 0)
    | getattr(os, "O_CLOEXEC", 0)
)
directory_fd = os.open(parent, directory_flags)
try:
    flags = (
        os.O_WRONLY
        | os.O_APPEND
        | getattr(os, "O_NOFOLLOW", 0)
        | getattr(os, "O_NONBLOCK", 0)
        | getattr(os, "O_CLOEXEC", 0)
    )
    if expected_identity is None:
        flags |= os.O_CREAT | os.O_EXCL
    file_fd = os.open(name, flags, 0o600, dir_fd=directory_fd)
    try:
        value = os.fstat(file_fd)
        current = os.stat(name, dir_fd=directory_fd, follow_symlinks=False)
        if (
            not stat.S_ISREG(value.st_mode)
            or value.st_uid != os.getuid()
            or stat.S_IMODE(value.st_mode) != 0o600
            or value.st_nlink != 1
            or current.st_nlink != 1
            or (value.st_dev, value.st_ino) != (current.st_dev, current.st_ino)
            or (
                expected_identity is not None
                and (value.st_dev, value.st_ino) != expected_identity
            )
        ):
            raise SystemExit(125)
        os.write(file_fd, (content + "\n").encode())
        os.fsync(file_fd)
        after = os.stat(name, dir_fd=directory_fd, follow_symlinks=False)
        if (value.st_dev, value.st_ino) != (after.st_dev, after.st_ino):
            raise SystemExit(125)
        os.fsync(directory_fd)
    finally:
        os.close(file_fd)
finally:
    os.close(directory_fd)
PY
}

capture_owned_cleanup_file_identity() {
	local path="$1" destination="$2" identity
	[[ "$destination" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || return 125
	if ! identity="$(python3 - "$path" <<'PY'
import os
import stat
import sys

path = sys.argv[1]
parent, name = os.path.split(path)
if not path.startswith("/") or not parent or not name or name in (".", ".."):
    raise SystemExit(125)
directory_flags = (
    os.O_RDONLY
    | getattr(os, "O_DIRECTORY", 0)
    | getattr(os, "O_NOFOLLOW", 0)
    | getattr(os, "O_NONBLOCK", 0)
    | getattr(os, "O_CLOEXEC", 0)
)
file_flags = (
    os.O_RDONLY
    | getattr(os, "O_NOFOLLOW", 0)
    | getattr(os, "O_NONBLOCK", 0)
    | getattr(os, "O_CLOEXEC", 0)
)
parent_fd = os.open(parent, directory_flags)
file_fd = -1
try:
    parent_value = os.fstat(parent_fd)
    parent_current = os.stat(parent, follow_symlinks=False)
    file_fd = os.open(name, file_flags, dir_fd=parent_fd)
    value = os.fstat(file_fd)
    current = os.stat(name, dir_fd=parent_fd, follow_symlinks=False)
    if (
        not stat.S_ISDIR(parent_value.st_mode)
        or (parent_value.st_dev, parent_value.st_ino)
        != (parent_current.st_dev, parent_current.st_ino)
        or (
            parent_value.st_uid != os.getuid()
            and not (
                parent == "/private/tmp"
                and parent_value.st_mode & stat.S_ISVTX
            )
        )
        or not stat.S_ISREG(value.st_mode)
        or value.st_uid != os.getuid()
        or value.st_nlink != 1
        or current.st_nlink != 1
        or (value.st_dev, value.st_ino) != (current.st_dev, current.st_ino)
    ):
        raise SystemExit(125)
    print(f"{value.st_dev}:{value.st_ino}:{value.st_uid}")
finally:
    if file_fd >= 0:
        os.close(file_fd)
    os.close(parent_fd)
PY
	)"; then
		return 125
	fi
	[[ "$identity" =~ ^[0-9]+:[0-9]+:[0-9]+$ ]] || return 125
	printf -v "$destination" '%s' "$identity"
}

remove_owned_cleanup_file_exact() {
	local path="$1" expected_identity="$2" expected_nlink="${3:-1}"
	[[ "$path" == /* \
		&& "$expected_identity" =~ ^[0-9]+:[0-9]+:[0-9]+$ \
		&& "$expected_nlink" =~ ^[12]$ ]] || return 125
	python3 - \
		"$ROOT/tools/title_exterior_atomic_publish.py" \
		"$private_quarantine_python_source" \
		"$path" "$expected_identity" "$expected_nlink" <<'PY'
import importlib.util
import os
import secrets
import stat
import sys
from pathlib import Path

(
    helper_path,
    private_quarantine_source,
    raw_path,
    raw_expected,
    raw_expected_nlink,
) = sys.argv[1:]
path = Path(raw_path)
expected_dev, expected_ino, expected_uid = (
    int(value) for value in raw_expected.split(":")
)
expected_nlink = int(raw_expected_nlink)
spec = importlib.util.spec_from_file_location("title_exterior_atomic_publish", helper_path)
module = importlib.util.module_from_spec(spec)
if spec.loader is None:
    raise SystemExit(125)
spec.loader.exec_module(module)
exec(compile(
    private_quarantine_source,
    "title_exterior_private_quarantine",
    "exec",
), globals())
directory_flags = (
    os.O_RDONLY
    | getattr(os, "O_DIRECTORY", 0)
    | getattr(os, "O_NOFOLLOW", 0)
    | getattr(os, "O_NONBLOCK", 0)
    | getattr(os, "O_CLOEXEC", 0)
)
file_flags = (
    os.O_RDONLY
    | getattr(os, "O_NOFOLLOW", 0)
    | getattr(os, "O_NONBLOCK", 0)
    | getattr(os, "O_CLOEXEC", 0)
)
parent_fd = -1
entry_fd = -1
quarantine_fd = -1
held_fd = -1
quarantine_name = ""
quarantine_signature_value = ()
quarantine_retired = False
held_name = f"entry.{secrets.token_hex(16)}"
moved = False

def identity(value):
    return (value.st_dev, value.st_ino)

def quarantine_signature(value):
    return (value.st_dev, value.st_ino, value.st_uid, stat.S_IMODE(value.st_mode))

def validate_entry(fd, directory_fd, name):
    value = os.fstat(fd)
    current = os.stat(name, dir_fd=directory_fd, follow_symlinks=False)
    if (
        not stat.S_ISREG(value.st_mode)
        or value.st_uid != expected_uid
        or value.st_nlink != expected_nlink
        or current.st_nlink != expected_nlink
        or identity(value) != (expected_dev, expected_ino)
        or identity(current) != (expected_dev, expected_ino)
    ):
        raise module.LockBoundaryError("cleanup file identity changed")
    return value

try:
    parent_fd = os.open(path.parent, directory_flags)
    parent_value = os.fstat(parent_fd)
    parent_current = os.stat(path.parent, follow_symlinks=False)
    if (
        not stat.S_ISDIR(parent_value.st_mode)
        or (
            parent_value.st_uid != os.getuid()
            and not (
                path.parent == Path("/private/tmp")
                and parent_value.st_mode & stat.S_ISVTX
            )
        )
        or identity(parent_value) != identity(parent_current)
    ):
        raise module.LockBoundaryError("cleanup parent identity changed")
    entry_fd = os.open(path.name, file_flags, dir_fd=parent_fd)
    validate_entry(entry_fd, parent_fd, path.name)
    (
        quarantine_name,
        quarantine_fd,
        quarantine_value,
        quarantine_signature_value,
    ) = create_private_quarantine(
        parent_fd,
        f"{path.name}.cleanup",
        directory_flags,
        os.getuid(),
        quarantine_signature,
        module.LockBoundaryError,
        path.parent,
    )
    validate_entry(entry_fd, parent_fd, path.name)
    module._rename_noreplace(path.name, parent_fd, held_name, quarantine_fd)
    moved = True
    held_fd = os.open(held_name, file_flags, dir_fd=quarantine_fd)
    validate_entry(held_fd, quarantine_fd, held_name)
    try:
        os.stat(path.name, dir_fd=parent_fd, follow_symlinks=False)
    except FileNotFoundError:
        pass
    else:
        raise module.LockBoundaryError("cleanup source name was replaced")
    validate_entry(held_fd, quarantine_fd, held_name)
    os.unlink(held_name, dir_fd=quarantine_fd)
    if os.fstat(held_fd).st_nlink != expected_nlink - 1:
        raise module.LockBoundaryError("cleanup unlink did not retire held inode")
    moved = False
    cleanup_empty_private_quarantine(
        parent_fd,
        quarantine_name,
        quarantine_fd,
        quarantine_signature_value,
        quarantine_signature,
        module.LockBoundaryError,
    )
    quarantine_retired = True
    os.fsync(parent_fd)
except (OSError, module.LockBoundaryError, PrivateQuarantineResidue) as error:
    residue_path = ""
    residue_identity = ""
    if isinstance(error, PrivateQuarantineResidue):
        residue_path = error.name
        residue_identity = error.identity
    if moved and quarantine_fd >= 0 and held_fd >= 0:
        try:
            validate_entry(held_fd, quarantine_fd, held_name)
            try:
                os.stat(path.name, dir_fd=parent_fd, follow_symlinks=False)
            except FileNotFoundError:
                module._rename_noreplace(held_name, quarantine_fd, path.name, parent_fd)
                validate_entry(entry_fd, parent_fd, path.name)
                moved = False
        except (OSError, module.LockBoundaryError):
            pass
    if not moved and quarantine_fd >= 0 and not quarantine_retired:
        try:
            cleanup_empty_private_quarantine(
                parent_fd,
                quarantine_name,
                quarantine_fd,
                quarantine_signature_value,
                quarantine_signature,
                module.LockBoundaryError,
            )
            quarantine_retired = True
        except (OSError, module.LockBoundaryError):
            residue_path = os.fspath(path.parent / quarantine_name)
            residue_identity = ":".join(
                str(value) for value in quarantine_signature_value
            )
    if moved:
        print(
            f"cleanup file retained in quarantine: "
            f"{path.parent / quarantine_name / held_name} "
            f"({expected_dev}:{expected_ino}:{expected_uid})",
            file=sys.stderr,
        )
    elif residue_path:
        print(
            f"cleanup file empty quarantine residue: "
            f"{residue_path} ({residue_identity})",
            file=sys.stderr,
        )
    raise SystemExit(125)
finally:
    for fd in (held_fd, quarantine_fd, entry_fd, parent_fd):
        if fd >= 0:
            os.close(fd)
PY
}

validate_restore_barrier_files() {
  local root marker gate marker_parent gate_parent marker_base gate_base root_canonical
  root="${TSURI_PERSIST_CONTRACT_ROOT:-}"
  marker="${TSURI_PERSIST_CONTRACT_RESTORE_MARKER:-}"
  gate="${TSURI_PERSIST_CONTRACT_RESTORE_GATE:-}"
  [[ -n "$root" && -d "$root" && ! -L "$root" ]] || {
    echo "persist restore barrier requires an owned physical contract root" >&2
    return 1
  }
  root_canonical="$(cd "$root" && pwd -P)" || return 1
  [[ "$root" == "$root_canonical" ]] || { echo "persist restore barrier root must be a physical path" >&2; return 1; }
  root="$root_canonical"
  case "$root" in /private/tmp/tsuri_title_*) ;; *) echo "persist restore barrier root is outside private tmp" >&2; return 1;; esac
  [[ "${root%/*}" == "/private/tmp" ]] || return 1
  [[ "$(run_without_owned_tree_authority stat -f '%Su' "$root")" \
    == "$(run_without_owned_tree_authority id -un)" ]] || return 1
  marker_parent="$(cd "${marker%/*}" 2>/dev/null && pwd -P)" || return 1
  gate_parent="$(cd "${gate%/*}" 2>/dev/null && pwd -P)" || return 1
  [[ "$marker_parent" == "$root" && "$gate_parent" == "$root" \
    && "${marker%/*}" == "$root" && "${gate%/*}" == "$root" ]] || {
    echo "persist restore barrier marker/gate must be direct children of its contract root" >&2
    return 1
  }
  marker_base="${marker##*/}"
  gate_base="${gate##*/}"
  [[ "$marker_base" =~ ^[A-Za-z0-9._-]+$ && "$gate_base" =~ ^[A-Za-z0-9._-]+$ ]] || {
    echo "persist restore barrier marker/gate must use simple basenames" >&2
    return 1
  }
  [[ ! -e "$marker" && ! -L "$marker" && -f "$gate" && ! -L "$gate" ]] || {
    echo "persist restore barrier marker/gate must have safe initial state" >&2
    return 1
  }
  TSURI_PERSIST_CONTRACT_ROOT="$root"
  barrier_marker="$marker"
  barrier_gate="$gate"
}

create_restore_barrier_marker() {
  local marker_identity marker_extra
  validate_restore_barrier_files || return 1
  if ! marker_identity="$(python3 - "$TSURI_PERSIST_CONTRACT_ROOT" "$barrier_marker" "$$" <<'PY'
import os
import pwd
import secrets
import stat
import sys

root, marker, content = sys.argv[1:]
parent, marker_name = os.path.split(marker)
if parent != root or not marker_name or "/" in marker_name:
    raise SystemExit(125)
directory_flags = (
    os.O_RDONLY
    | getattr(os, "O_DIRECTORY", 0)
    | getattr(os, "O_NOFOLLOW", 0)
    | getattr(os, "O_NONBLOCK", 0)
    | getattr(os, "O_CLOEXEC", 0)
)
file_flags = (
    os.O_RDWR
    | os.O_CREAT
    | os.O_EXCL
    | getattr(os, "O_NOFOLLOW", 0)
    | getattr(os, "O_NONBLOCK", 0)
    | getattr(os, "O_CLOEXEC", 0)
)
root_fd = os.open(root, directory_flags)
temp_fd = -1
marker_fd = -1
temp_name = ""
linked = False
try:
    root_value = os.fstat(root_fd)
    root_current = os.stat(root, follow_symlinks=False)
    root_identity = (root_value.st_dev, root_value.st_ino)
    if (
        not stat.S_ISDIR(root_value.st_mode)
        or root_value.st_uid != os.getuid()
        or root_identity != (root_current.st_dev, root_current.st_ino)
    ):
        raise RuntimeError("barrier root identity changed")
    for _ in range(16):
        candidate = f".u04_restore_barrier_marker.{secrets.token_hex(16)}"
        try:
            temp_fd = os.open(candidate, file_flags, 0o600, dir_fd=root_fd)
        except FileExistsError:
            continue
        temp_name = candidate
        break
    if temp_fd < 0:
        raise RuntimeError("barrier marker namespace exhausted")
    payload = (content + "\n").encode("ascii")
    os.write(temp_fd, payload)
    os.fsync(temp_fd)
    temp_value = os.fstat(temp_fd)
    temp_current = os.stat(temp_name, dir_fd=root_fd, follow_symlinks=False)
    if (
        not stat.S_ISREG(temp_value.st_mode)
        or temp_value.st_uid != os.getuid()
        or stat.S_IMODE(temp_value.st_mode) != 0o600
        or temp_value.st_nlink != 1
        or (temp_value.st_dev, temp_value.st_ino)
        != (temp_current.st_dev, temp_current.st_ino)
    ):
        raise RuntimeError("barrier temp identity changed")
    os.link(
        temp_name,
        marker_name,
        src_dir_fd=root_fd,
        dst_dir_fd=root_fd,
        follow_symlinks=False,
    )
    linked = True
    marker_fd = os.open(
        marker_name,
        os.O_RDONLY
        | getattr(os, "O_NOFOLLOW", 0)
        | getattr(os, "O_NONBLOCK", 0)
        | getattr(os, "O_CLOEXEC", 0),
        dir_fd=root_fd,
    )
    marker_value = os.fstat(marker_fd)
    marker_current = os.stat(marker_name, dir_fd=root_fd, follow_symlinks=False)
    if (
        (marker_value.st_dev, marker_value.st_ino)
        != (temp_value.st_dev, temp_value.st_ino)
        or (marker_current.st_dev, marker_current.st_ino)
        != (temp_value.st_dev, temp_value.st_ino)
        or marker_value.st_nlink != 2
        or marker_current.st_nlink != 2
    ):
        raise RuntimeError("barrier link identity changed")
    os.unlink(temp_name, dir_fd=root_fd)
    temp_name = ""
    linked = False
    marker_after = os.stat(marker_name, dir_fd=root_fd, follow_symlinks=False)
    if (
        (marker_after.st_dev, marker_after.st_ino)
        != (temp_value.st_dev, temp_value.st_ino)
        or marker_after.st_nlink != 1
    ):
        raise RuntimeError("barrier marker identity changed after publication")
    os.fsync(root_fd)
    print(
        f"{marker_after.st_dev}:{marker_after.st_ino}",
        pwd.getpwuid(marker_after.st_uid).pw_name,
        sep="\t",
    )
except (OSError, RuntimeError):
    # Before the identity tuple is returned no caller owns this marker. Remove
    # only entries still bound to the held temp inode; otherwise preserve.
    if linked and marker_fd >= 0:
        try:
            current = os.stat(marker_name, dir_fd=root_fd, follow_symlinks=False)
            held = os.fstat(marker_fd)
            if (current.st_dev, current.st_ino) == (held.st_dev, held.st_ino):
                os.unlink(marker_name, dir_fd=root_fd)
        except OSError:
            pass
    if temp_name and temp_fd >= 0:
        try:
            current = os.stat(temp_name, dir_fd=root_fd, follow_symlinks=False)
            held = os.fstat(temp_fd)
            if (current.st_dev, current.st_ino) == (held.st_dev, held.st_ino):
                os.unlink(temp_name, dir_fd=root_fd)
        except OSError:
            pass
    raise SystemExit(125)
finally:
    for fd in (marker_fd, temp_fd, root_fd):
        if fd >= 0:
            os.close(fd)
PY
  )"; then
    echo "persist restore barrier marker could not be created transactionally" >&2
    return 1
  fi
  IFS=$'\t' read -r restore_barrier_marker_inode restore_barrier_marker_owner marker_extra \
    <<<"$marker_identity"
  [[ -z "$marker_extra" \
    && "$restore_barrier_marker_inode" =~ ^[0-9]+:[0-9]+$ \
    && -n "$restore_barrier_marker_owner" ]] || return 125
  restore_barrier_marker_created=1
  restore_barrier_marker_content="$$"
}

lock_matches_snapshot_without_owned_tree_authority() (
	close_owned_tree_authority_fds_for_child || exit 125
	lock_matches_snapshot
)

cleanup_restore_barrier_marker() {
  [[ "$restore_barrier_marker_created" == "1" && -n "${barrier_marker:-}" ]] || return 0
  if ! title_exterior_remove_barrier_marker_with_identity \
      "$barrier_marker" "$restore_barrier_marker_inode" "$restore_barrier_marker_owner" "$restore_barrier_marker_content"; then
    echo "persist restore barrier marker ownership changed; preserving it: $barrier_marker" >&2
    return 1
  fi
  restore_barrier_marker_created=0
}

copy_file_into_owned_tree() {
	local root="$1" authority="$2" source_path="$3" target_name="$4"
	[[ "$authority" =~ ^[0-9]+$ \
		&& "${owned_tree_authority_active[$authority]:-0}" == "1" \
		&& "${owned_tree_authority_paths[$authority]:-}" == "$root" ]] || return 125
	python3 - \
		"$root" \
		"${owned_tree_authority_parents[$authority]}" \
		"${owned_tree_authority_names[$authority]}" \
		"${owned_tree_authority_parent_signatures[$authority]}" \
		"${owned_tree_authority_root_signatures[$authority]}" \
		"$source_path" "$target_name" <<'PY'
import os
import stat
import sys

(
    root_path,
    parent_path,
    root_name,
    raw_parent_signature,
    raw_root_signature,
    source_path,
    target_name,
) = sys.argv[1:]
if (
    not target_name
    or target_name in (".", "..")
    or "/" in target_name
):
    raise SystemExit(125)
directory_flags = (
    os.O_RDONLY
    | getattr(os, "O_DIRECTORY", 0)
    | getattr(os, "O_NOFOLLOW", 0)
    | getattr(os, "O_NONBLOCK", 0)
    | getattr(os, "O_CLOEXEC", 0)
)
read_flags = (
    os.O_RDONLY
    | getattr(os, "O_NOFOLLOW", 0)
    | getattr(os, "O_NONBLOCK", 0)
    | getattr(os, "O_CLOEXEC", 0)
)
write_flags = (
    os.O_WRONLY
    | os.O_CREAT
    | os.O_EXCL
    | getattr(os, "O_NOFOLLOW", 0)
    | getattr(os, "O_NONBLOCK", 0)
    | getattr(os, "O_CLOEXEC", 0)
)
expected_parent = tuple(int(value) for value in raw_parent_signature.split(":"))
expected_root = tuple(int(value) for value in raw_root_signature.split(":"))
if len(expected_parent) != 4 or len(expected_root) != 4:
    raise SystemExit(125)

def signature(value):
    return (value.st_dev, value.st_ino, value.st_uid, stat.S_IMODE(value.st_mode))

parent_fd = os.open(parent_path, directory_flags)
root_fd = -1
source_fd = -1
target_fd = -1
try:
    root_fd = os.open(root_name, directory_flags, dir_fd=parent_fd)
    def verify_root_binding():
        parent_value = os.fstat(parent_fd)
        root_value = os.fstat(root_fd)
        parent_current = os.stat(parent_path, follow_symlinks=False)
        root_current = os.stat(root_name, dir_fd=parent_fd, follow_symlinks=False)
        root_path_current = os.stat(root_path, follow_symlinks=False)
        if (
            signature(parent_value) != expected_parent
            or signature(parent_current) != expected_parent
            or signature(root_value) != expected_root
            or signature(root_current) != expected_root
            or signature(root_path_current) != expected_root
        ):
            raise SystemExit(125)
    verify_root_binding()
    source_fd = os.open(source_path, read_flags)
    source_value = os.fstat(source_fd)
    source_current = os.stat(source_path, follow_symlinks=False)
    if (
        not stat.S_ISREG(source_value.st_mode)
        or source_value.st_uid != os.getuid()
        or source_value.st_nlink != 1
        or source_current.st_nlink != 1
        or (source_value.st_dev, source_value.st_ino)
        != (source_current.st_dev, source_current.st_ino)
    ):
        raise SystemExit(125)
    verify_root_binding()
    target_fd = os.open(target_name, write_flags, 0o600, dir_fd=root_fd)
    while True:
        chunk = os.read(source_fd, 1024 * 1024)
        if not chunk:
            break
        view = memoryview(chunk)
        while view:
            written = os.write(target_fd, view)
            view = view[written:]
    os.fsync(target_fd)
    source_after = os.stat(source_path, follow_symlinks=False)
    target_value = os.fstat(target_fd)
    target_current = os.stat(
        target_name,
        dir_fd=root_fd,
        follow_symlinks=False,
    )
    if (
        (source_value.st_dev, source_value.st_ino)
        != (source_after.st_dev, source_after.st_ino)
        or not stat.S_ISREG(target_value.st_mode)
        or target_value.st_uid != os.getuid()
        or target_value.st_nlink != 1
        or target_current.st_nlink != 1
        or (target_value.st_dev, target_value.st_ino)
        != (target_current.st_dev, target_current.st_ino)
    ):
        raise SystemExit(125)
    verify_root_binding()
    os.fsync(root_fd)
finally:
    if target_fd >= 0:
        os.close(target_fd)
    if source_fd >= 0:
        os.close(source_fd)
    if root_fd >= 0:
        os.close(root_fd)
    os.close(parent_fd)
PY
}

snapshot_persist_evidence() {
	local test_backup_basename="${TSURI_TITLE_EXTERIOR_TEST_REMOVE_BACKUP_BASENAME:-}"
	local test_backup_seen=0 target_base
	persist_backup_parent="$(validate_persist_temp_parent "${TSURI_TITLE_EXTERIOR_BACKUP_PARENT:-/private/tmp}")"
	[[ -z "$persist_backup_root_authority" ]] || return 125
  if [[ -n "$test_backup_basename" ]]; then
    [[ "$test_backup_basename" != */* \
      && "$test_backup_basename" != "." \
      && "$test_backup_basename" != ".." ]] || {
      echo "test backup basename must be a simple name" >&2
      return 1
    }
  fi
  if ! create_registered_owned_tree \
      persist_backup_root \
      persist_backup_root_authority \
      "$persist_backup_parent/tsuri_title_exterior_visual_qa_persist_backup.XXXXXX"; then
    echo "persist evidence backup root authority could not be retained" >&2
    return 125
  fi
  for target in "${persist_tracked_paths[@]}"; do
    target_base="${target##*/}"
    [[ -f "$target" && ! -L "$target" ]] || {
      echo "persist evidence backup target is missing or symlink: $target" >&2
      return 1
    }
    if [[ -n "$test_backup_basename" && "$target_base" == "$test_backup_basename" ]]; then
      test_backup_seen=1
      continue
    fi
    copy_file_into_owned_tree \
      "$persist_backup_root" \
      "$persist_backup_root_authority" \
      "$target" \
      "$target_base" || return 125
  done
  persist_backup_ready=1
  if [[ -n "$test_backup_basename" && "$test_backup_seen" != "1" ]]; then
    echo "test backup target is missing: $test_backup_basename" >&2
    return 1
  fi
}

restore_owned_tree_file_atomic() {
	local root="$1" authority="$2" source_name="$3" target_path="$4" gate_path="${5:-}"
	local recovery_name="${source_name}.$$.restore"
	[[ "$authority" =~ ^[0-9]+$ \
		&& "${owned_tree_authority_active[$authority]:-0}" == "1" \
		&& "${owned_tree_authority_paths[$authority]:-}" == "$root" ]] || return 125
	python3 - \
		"$ROOT/tools/title_exterior_atomic_publish.py" \
		"$root" \
		"${owned_tree_authority_parents[$authority]}" \
		"${owned_tree_authority_names[$authority]}" \
		"${owned_tree_authority_parent_signatures[$authority]}" \
		"${owned_tree_authority_root_signatures[$authority]}" \
		"$source_name" "$target_path" "$recovery_name" "$gate_path" \
		"$TITLE_EXTERIOR_EVIDENCE_LOCK_DIR" \
		"$TITLE_EXTERIOR_EVIDENCE_LOCK_TOKEN_FILE" \
		"$TITLE_EXTERIOR_EVIDENCE_LOCK_MUTEX_PATH" \
		"$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_PID" \
		"$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_TOKEN" \
		"$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_INODE" \
		"$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_TOKEN_INODE" <<'PY'
import fcntl
import importlib.util
import os
import secrets
import stat
import sys
from pathlib import Path

(
    helper_path,
    root_path,
    parent_path,
    root_name,
    raw_parent_signature,
    raw_root_signature,
    source_name,
    raw_target_path,
    recovery_prefix,
    raw_gate_path,
    raw_lock_path,
    raw_token_path,
    raw_mutex_path,
    expected_pid,
    expected_token,
    expected_inode,
    expected_token_inode,
) = sys.argv[1:]
target_path = Path(raw_target_path)
gate_path = Path(raw_gate_path) if raw_gate_path else None
if (
    not target_path.is_absolute()
    or not source_name
    or source_name in (".", "..")
    or "/" in source_name
    or not recovery_prefix
    or recovery_prefix in (".", "..")
    or "/" in recovery_prefix
):
    raise SystemExit(125)

spec = importlib.util.spec_from_file_location("title_exterior_atomic_publish", helper_path)
module = importlib.util.module_from_spec(spec)
if spec.loader is None:
    raise SystemExit(125)
spec.loader.exec_module(module)

directory_flags = (
    os.O_RDONLY
    | getattr(os, "O_DIRECTORY", 0)
    | getattr(os, "O_NOFOLLOW", 0)
    | getattr(os, "O_NONBLOCK", 0)
    | getattr(os, "O_CLOEXEC", 0)
)
read_flags = (
    os.O_RDONLY
    | getattr(os, "O_NOFOLLOW", 0)
    | getattr(os, "O_NONBLOCK", 0)
    | getattr(os, "O_CLOEXEC", 0)
)
create_flags = (
    os.O_RDWR
    | os.O_CREAT
    | os.O_EXCL
    | getattr(os, "O_NOFOLLOW", 0)
    | getattr(os, "O_NONBLOCK", 0)
    | getattr(os, "O_CLOEXEC", 0)
)
expected_parent = tuple(int(value) for value in raw_parent_signature.split(":"))
expected_root = tuple(int(value) for value in raw_root_signature.split(":"))
if len(expected_parent) != 4 or len(expected_root) != 4:
    raise SystemExit(125)

class Refusal(RuntimeError):
    pass

def signature(value):
    return (value.st_dev, value.st_ino, value.st_uid, stat.S_IMODE(value.st_mode))

def identity(value):
    return (value.st_dev, value.st_ino)

def descriptor_path(fd):
    if sys.platform == "darwin":
        raw = fcntl.fcntl(fd, 50, b"\0" * 4096)
        return os.fsdecode(raw.split(b"\0", 1)[0])
    return os.readlink(f"/proc/self/fd/{fd}")

parent_fd = -1
root_fd = -1
source_fd = -1
target_dir_fd = -1
temp_fd = -1
recovery_fd = -1
recovery_target_fd = -1
temp_name = ""
try:
    parent_fd = os.open(parent_path, directory_flags)
    root_fd = os.open(root_name, directory_flags, dir_fd=parent_fd)

    def verify_root_binding():
        parent_value = os.fstat(parent_fd)
        root_value = os.fstat(root_fd)
        parent_current = os.stat(parent_path, follow_symlinks=False)
        root_current = os.stat(root_name, dir_fd=parent_fd, follow_symlinks=False)
        root_path_current = os.stat(root_path, follow_symlinks=False)
        if (
            signature(parent_value) != expected_parent
            or signature(parent_current) != expected_parent
            or signature(root_value) != expected_root
            or signature(root_current) != expected_root
            or signature(root_path_current) != expected_root
        ):
            raise Refusal("backup root binding changed")

    verify_root_binding()
    source_fd = os.open(source_name, read_flags, dir_fd=root_fd)
    source_value = os.fstat(source_fd)
    source_current = os.stat(source_name, dir_fd=root_fd, follow_symlinks=False)
    if (
        not stat.S_ISREG(source_value.st_mode)
        or source_value.st_uid != os.getuid()
        or source_value.st_nlink != 1
        or source_current.st_nlink != 1
        or identity(source_value) != identity(source_current)
    ):
        raise Refusal("backup source identity changed")

    target_dir_fd, target_dir_chain = module._open_stable_directory_chain(target_path.parent)
    target_dir_inode = target_dir_chain[-1][1]
    for _ in range(16):
        candidate = f".title_exterior_visual_qa_persist_restore.{secrets.token_hex(16)}"
        try:
            temp_fd = os.open(candidate, create_flags, 0o600, dir_fd=target_dir_fd)
        except FileExistsError:
            continue
        temp_name = candidate
        break
    if temp_fd < 0:
        raise Refusal("restore staging namespace exhausted")
    temp_value = os.fstat(temp_fd)
    temp_current = os.stat(temp_name, dir_fd=target_dir_fd, follow_symlinks=False)
    if (
        not stat.S_ISREG(temp_value.st_mode)
        or temp_value.st_uid != os.getuid()
        or stat.S_IMODE(temp_value.st_mode) != 0o600
        or temp_value.st_nlink != 1
        or temp_current.st_nlink != 1
        or identity(temp_value) != identity(temp_current)
    ):
        raise Refusal("restore staging identity changed at creation")

    while True:
        chunk = os.read(source_fd, 1024 * 1024)
        if not chunk:
            break
        view = memoryview(chunk)
        while view:
            written = os.write(temp_fd, view)
            view = view[written:]
    os.fsync(temp_fd)
    verify_root_binding()
    source_after = os.stat(source_name, dir_fd=root_fd, follow_symlinks=False)
    temp_after = os.stat(temp_name, dir_fd=target_dir_fd, follow_symlinks=False)
    if (
        identity(source_after) != identity(source_value)
        or source_after.st_nlink != 1
        or identity(temp_after) != identity(temp_value)
        or temp_after.st_nlink != 1
    ):
        raise Refusal("restore source or staging identity changed after copy")

    try:
        module.atomic_replace(
            target_path.parent / temp_name,
            target_path,
            Path(raw_lock_path),
            Path(raw_token_path),
            expected_pid,
            expected_token,
            expected_inode,
            expected_token_inode,
            gate_path,
            Path(raw_mutex_path),
            source_dir_fd=target_dir_fd,
            target_dir_fd=target_dir_fd,
            source_name=temp_name,
            target_name=target_path.name,
            target_dir_path=target_path.parent,
            expected_target_dir_inode=target_dir_inode,
            expected_target_dir_chain=target_dir_chain,
        )
    except module.LockBoundaryError as error:
        verify_root_binding()
        try:
            os.mkdir("recovery", 0o700, dir_fd=root_fd)
            recovery_created = os.stat("recovery", dir_fd=root_fd, follow_symlinks=False)
        except FileExistsError:
            recovery_created = None
        recovery_fd = os.open("recovery", directory_flags, dir_fd=root_fd)
        recovery_value = os.fstat(recovery_fd)
        recovery_current = os.stat("recovery", dir_fd=root_fd, follow_symlinks=False)
        if (
            not stat.S_ISDIR(recovery_value.st_mode)
            or recovery_value.st_uid != os.getuid()
            or stat.S_IMODE(recovery_value.st_mode) != 0o700
            or identity(recovery_value) != identity(recovery_current)
            or (
                recovery_created is not None
                and identity(recovery_value) != identity(recovery_created)
            )
        ):
            raise Refusal("recovery directory binding changed")
        recovery_name = f"{recovery_prefix}.{secrets.token_hex(8)}"
        matches = []
        for entry in os.listdir(target_dir_fd):
            try:
                value = os.stat(entry, dir_fd=target_dir_fd, follow_symlinks=False)
            except FileNotFoundError:
                continue
            if identity(value) == identity(temp_value):
                matches.append(entry)
        moved = False
        if len(matches) == 1 and os.fstat(temp_fd).st_nlink == 1:
            try:
                module._rename_noreplace(
                    matches[0],
                    target_dir_fd,
                    recovery_name,
                    recovery_fd,
                )
                moved_value = os.stat(recovery_name, dir_fd=recovery_fd, follow_symlinks=False)
                if identity(moved_value) != identity(temp_value):
                    raise Refusal("moved recovery identity changed")
                moved = True
            except OSError:
                moved = False
        if not moved:
            recovery_target_fd = os.open(
                recovery_name,
                create_flags,
                0o600,
                dir_fd=recovery_fd,
            )
            offset = 0
            while True:
                chunk = os.pread(temp_fd, 1024 * 1024, offset)
                if not chunk:
                    break
                offset += len(chunk)
                view = memoryview(chunk)
                while view:
                    written = os.write(recovery_target_fd, view)
                    view = view[written:]
            os.fsync(recovery_target_fd)
            recovery_copy = os.fstat(recovery_target_fd)
            recovery_copy_current = os.stat(
                recovery_name,
                dir_fd=recovery_fd,
                follow_symlinks=False,
            )
            if (
                not stat.S_ISREG(recovery_copy.st_mode)
                or recovery_copy.st_uid != os.getuid()
                or recovery_copy.st_nlink != 1
                or recovery_copy_current.st_nlink != 1
                or identity(recovery_copy) != identity(recovery_copy_current)
            ):
                raise Refusal("copied recovery identity changed")
        os.fsync(recovery_fd)
        verify_root_binding()
        os.fsync(root_fd)
        recovery_path = os.path.join(root_path, "recovery", recovery_name)
        if moved:
            print(f"persist evidence restore refused; retained staged recovery: {recovery_path}", file=sys.stderr)
        else:
            try:
                staged_path = descriptor_path(temp_fd)
            except OSError:
                staged_path = "<externally-moved-held-fd>"
            print(
                f"persist evidence restore refused; retained recovery: {recovery_path}; "
                f"original staged inode preserved at {staged_path}",
                file=sys.stderr,
            )
        raise SystemExit(1) from error

    published = os.stat(target_path.name, dir_fd=target_dir_fd, follow_symlinks=False)
    if (
        identity(published) != identity(temp_value)
        or identity(os.fstat(temp_fd)) != identity(temp_value)
        or published.st_nlink != 1
    ):
        raise Refusal("published target is not the held staging inode")
    verify_root_binding()
except SystemExit:
    raise
except (OSError, Refusal, ValueError) as error:
    if temp_fd >= 0:
        try:
            staged_path = descriptor_path(temp_fd)
        except OSError:
            staged_path = "<externally-moved-held-fd>"
        print(
            f"persist restore transaction failed closed; staged inode preserved at {staged_path}: {error}",
            file=sys.stderr,
        )
    raise SystemExit(125) from error
finally:
    for fd in (
        recovery_target_fd,
        recovery_fd,
        temp_fd,
        target_dir_fd,
        source_fd,
        root_fd,
        parent_fd,
    ):
        if fd >= 0:
            os.close(fd)
PY
}

restore_persist_evidence() {
  local target target_base barrier_gate="" restore_status=0
  verify_owned_tree_authority "$persist_backup_root" "$persist_backup_root_authority" || {
    echo "persist evidence restore backup root authority changed" >&2
    return 125
  }
  if [[ "${TSURI_TITLE_EXTERIOR_RESTORE_FAIL:-0}" == "1" ]]; then
    echo "injected persist evidence restore failure" >&2
    return 1
  fi
  for target in "${persist_tracked_paths[@]}"; do
    target_base="${target##*/}"
		barrier_gate=""
		if [[ "${TSURI_PERSIST_CONTRACT_FIXTURE_MODE:-}" == "restore_barrier" && "$target" == "${persist_tracked_paths[0]}" ]]; then
			create_restore_barrier_marker || return 1
			barrier_gate="${TSURI_PERSIST_CONTRACT_RESTORE_GATE:-}"
		fi
		if [[ "$target" == "${persist_tracked_paths[0]}" && -n "${TSURI_TITLE_EXTERIOR_PERSIST_RESTORE_AFTER_CHECK_MARKER:-}" ]]; then
		title_exterior_prepare_barrier_marker "$TSURI_TITLE_EXTERIOR_PERSIST_RESTORE_AFTER_CHECK_MARKER" "${TSURI_TITLE_EXTERIOR_PERSIST_RESTORE_AFTER_CHECK_GATE:-}" || return 1
		title_exterior_copy_barrier_marker_to_hook_ledger || return 125
		title_exterior_acknowledge_barrier_marker \
			"$title_exterior_barrier_marker_hook_path" \
			"$title_exterior_barrier_marker_hook_tmp" \
			"$title_exterior_barrier_marker_hook_anchor" \
			"$title_exterior_barrier_marker_hook_anchor_inode" \
			"$title_exterior_barrier_marker_hook_nonce" \
			"$title_exterior_barrier_marker_hook_inode" \
			"$title_exterior_barrier_marker_hook_owner" \
			"$title_exterior_barrier_marker_hook_content" || return 125
			barrier_gate="${TSURI_TITLE_EXTERIOR_PERSIST_RESTORE_AFTER_CHECK_GATE:-}"
		fi
		if restore_owned_tree_file_atomic \
				"$persist_backup_root" \
				"$persist_backup_root_authority" \
				"$target_base" \
				"$target" \
				"$barrier_gate"; then
			restore_status=0
		else
			restore_status=$?
			if [[ "$target" == "${persist_tracked_paths[0]}" && -n "${TSURI_TITLE_EXTERIOR_PERSIST_RESTORE_AFTER_CHECK_MARKER:-}" ]]; then
				title_exterior_cleanup_barrier_marker_authority || true
		fi
		if [[ "$target" == "${persist_tracked_paths[0]}" && "${TSURI_PERSIST_CONTRACT_FIXTURE_MODE:-}" == "restore_barrier" ]]; then
				cleanup_restore_barrier_marker || true
				title_exterior_cleanup_barrier_marker_authority || true
			fi
			return "$restore_status"
		fi
	if [[ "$target" == "${persist_tracked_paths[0]}" && -n "${TSURI_TITLE_EXTERIOR_PERSIST_RESTORE_AFTER_CHECK_MARKER:-}" ]]; then
		title_exterior_cleanup_barrier_marker_authority || return 125
	fi
	if [[ "$target" == "${persist_tracked_paths[0]}" && "${TSURI_PERSIST_CONTRACT_FIXTURE_MODE:-}" == "restore_barrier" ]]; then
		cleanup_restore_barrier_marker || return 1
		title_exterior_cleanup_barrier_marker_authority || return 125
	fi
  done
}

snapshot_managed_process() {
	local pid="$1" existing_index
	[[ "$pid" =~ ^[1-9][0-9]*$ ]] || return 125
	if ! load_process_record_from_collection "$pid"; then
		return 125
	fi
	if existing_index="$(snapshot_index_for_pid "$pid" "$managed_record_generation")"; then
		snapshot_basic_identity_is_owned "$existing_index" || return 125
		return 0
	fi
	# A numeric PID already registered under another generation is PID reuse,
	# never a second owned actor.
	if snapshot_index_for_pid "$pid" >/dev/null; then
		return 125
	fi
	[[ "$managed_record_ppid" =~ ^[0-9]+$ && "$managed_record_pgid" =~ ^[1-9][0-9]*$ \
		&& "$managed_record_sid" =~ ^[1-9][0-9]*$ && -n "$managed_record_start" \
		&& "$managed_record_generation" =~ ^(linux:[0-9]+|darwin:[0-9]+:[0-9]+)$ \
		&& -n "$managed_record_command" && -n "$managed_record_state" ]] || return 125
	managed_snapshot_pids+=("$managed_record_pid")
	managed_snapshot_generations+=("$managed_record_generation")
	managed_snapshot_ppids+=("$managed_record_ppid")
	managed_snapshot_pgids+=("$managed_record_pgid")
	managed_snapshot_sids+=("$managed_record_sid")
	managed_snapshot_states+=("$managed_record_state")
	managed_snapshot_starts+=("$managed_record_start")
	managed_snapshot_commands+=("$managed_record_command")
}

verified_handoff_index_for_pid() {
	local sought="$1" sought_generation="${2:-}" index
	for index in "${!managed_verified_handoff_pids[@]}"; do
		if [[ "${managed_verified_handoff_pids[$index]}" == "$sought" \
			&& ( -z "$sought_generation" \
				|| "${managed_verified_handoff_generations[$index]}" == "$sought_generation" ) ]]; then
			printf '%s\n' "$index"
			return 0
		fi
	done
	return 1
}

register_verified_handoff_actor_from_snapshot() {
	local snapshot_index="$1" allowed_adopter="${2:-1}" pid generation existing_index
	[[ "$snapshot_index" =~ ^[0-9]+$ && "$allowed_adopter" == "1" ]] || return 125
	pid="${managed_snapshot_pids[$snapshot_index]}"
	generation="${managed_snapshot_generations[$snapshot_index]}"
	[[ "$generation" =~ ^(linux:[0-9]+|darwin:[0-9]+:[0-9]+)$ ]] || return 125
	if existing_index="$(verified_handoff_index_for_pid "$pid" "$generation")"; then
		[[ "${managed_verified_handoff_generations[$existing_index]}" == "$generation" \
			&& "${managed_verified_handoff_starts[$existing_index]}" == "${managed_snapshot_starts[$snapshot_index]}" \
			&& "${managed_verified_handoff_ppids[$existing_index]}" == "${managed_snapshot_ppids[$snapshot_index]}" \
			&& "${managed_verified_handoff_pgids[$existing_index]}" == "${managed_snapshot_pgids[$snapshot_index]}" \
			&& "${managed_verified_handoff_sids[$existing_index]}" == "${managed_snapshot_sids[$snapshot_index]}" \
			&& "${managed_verified_handoff_commands[$existing_index]}" == "${managed_snapshot_commands[$snapshot_index]}" \
			&& "${managed_verified_handoff_adopters[$existing_index]}" == "$allowed_adopter" ]] || return 125
		return 0
	fi
	if verified_handoff_index_for_pid "$pid" >/dev/null; then
		return 125
	fi
	managed_verified_handoff_pids+=("$pid")
	managed_verified_handoff_starts+=("${managed_snapshot_starts[$snapshot_index]}")
	managed_verified_handoff_generations+=("$generation")
	managed_verified_handoff_ppids+=("${managed_snapshot_ppids[$snapshot_index]}")
	managed_verified_handoff_pgids+=("${managed_snapshot_pgids[$snapshot_index]}")
	managed_verified_handoff_sids+=("${managed_snapshot_sids[$snapshot_index]}")
	managed_verified_handoff_commands+=("${managed_snapshot_commands[$snapshot_index]}")
	managed_verified_handoff_adopters+=("$allowed_adopter")
}

restore_verified_handoff_registry() {
	local index snapshot_index
	for index in "${!managed_verified_handoff_pids[@]}"; do
		if snapshot_index="$(snapshot_index_for_pid \
				"${managed_verified_handoff_pids[$index]}" \
				"${managed_verified_handoff_generations[$index]}")"; then
			[[ "${managed_snapshot_generations[$snapshot_index]}" == "${managed_verified_handoff_generations[$index]}" \
				&& "${managed_snapshot_starts[$snapshot_index]}" == "${managed_verified_handoff_starts[$index]}" \
				&& "${managed_snapshot_ppids[$snapshot_index]}" == "${managed_verified_handoff_ppids[$index]}" \
				&& "${managed_snapshot_pgids[$snapshot_index]}" == "${managed_verified_handoff_pgids[$index]}" \
				&& "${managed_snapshot_sids[$snapshot_index]}" == "${managed_verified_handoff_sids[$index]}" \
				&& "${managed_snapshot_commands[$snapshot_index]}" == "${managed_verified_handoff_commands[$index]}" ]] || return 125
			continue
		fi
		if snapshot_index_for_pid "${managed_verified_handoff_pids[$index]}" >/dev/null; then
			return 125
		fi
		managed_snapshot_pids+=("${managed_verified_handoff_pids[$index]}")
		managed_snapshot_generations+=("${managed_verified_handoff_generations[$index]}")
		managed_snapshot_ppids+=("${managed_verified_handoff_ppids[$index]}")
		managed_snapshot_pgids+=("${managed_verified_handoff_pgids[$index]}")
		managed_snapshot_sids+=("${managed_verified_handoff_sids[$index]}")
		managed_snapshot_states+=("")
		managed_snapshot_starts+=("${managed_verified_handoff_starts[$index]}")
		managed_snapshot_commands+=("${managed_verified_handoff_commands[$index]}")
	done
}

collect_managed_descendants() {
	local parent child collection_index snapshot_index
	local -a frontier=()
	managed_snapshot_pids=()
	managed_snapshot_generations=()
	managed_snapshot_ppids=()
	managed_snapshot_pgids=()
	managed_snapshot_sids=()
	managed_snapshot_states=()
	managed_snapshot_starts=()
	managed_snapshot_commands=()
	managed_process_snapshot=""
	[[ -n "$managed_child_pid" \
		&& "$managed_child_generation" =~ ^(linux:[0-9]+|darwin:[0-9]+:[0-9]+)$ ]] || return 125
	capture_process_collection || return 125
	load_process_record_from_collection "$managed_child_pid" || return 125
	[[ "$managed_record_generation" == "$managed_child_generation" \
		&& "$managed_record_start" == "$managed_child_start" \
		&& "$managed_record_pgid" == "$managed_child_group" \
		&& "$managed_record_sid" == "$managed_child_sid" \
		&& "$managed_record_command" == "$managed_child_command" ]] || return 125
	snapshot_managed_process "$managed_child_pid" || return 125
	restore_verified_handoff_registry || return 125
	frontier=("$managed_child_pid")
	while [[ "${#frontier[@]}" -gt 0 ]]; do
		parent="${frontier[0]}"
		frontier=("${frontier[@]:1}")
		for collection_index in "${!managed_collection_pids[@]}"; do
			[[ "${managed_collection_ppids[$collection_index]}" == "$parent" ]] || continue
			child="${managed_collection_pids[$collection_index]}"
			snapshot_managed_process "$child" || return 125
			snapshot_index="$(snapshot_index_for_pid \
				"$child" "${managed_collection_generations[$collection_index]}")" || return 125
			register_verified_handoff_actor_from_snapshot "$snapshot_index" 1 || return 125
			frontier+=("$child")
		done
	done
}

collect_managed_late_descendants() {
	local pid group current_shell_group existing_index collection_index
	local -a groups=() candidate_groups=("$managed_child_group" "${managed_snapshot_pgids[@]-}")
	managed_late_unverified=0
	managed_late_unverified_pids=()
	[[ -n "$managed_child_pid" ]] || return 0
	capture_process_collection || return 125
	# export_command_runner starts the actual command in a new session, but the
	# runner supervisor itself inherits this wrapper's PGID. Never scan that
	# shared group: it contains the wrapper and parallel sibling runs, not owned
	# late descendants. The command/session PGIDs saved below remain eligible.
	load_process_record_from_collection "$$" || return 125
	current_shell_group="$managed_record_pgid"
	if [[ -n "$managed_handoff_retired_pgid" ]]; then
		candidate_groups+=("$managed_handoff_retired_pgid")
	fi
	for group in "${candidate_groups[@]}"; do
		[[ "$group" =~ ^[1-9][0-9]*$ ]] || return 125
		[[ -n "$current_shell_group" && "$group" == "$current_shell_group" ]] && continue
		case " ${groups[*]-} " in *" $group "*) continue;; esac
		groups+=("$group")
		for collection_index in "${!managed_collection_pids[@]}"; do
			[[ "${managed_collection_pgids[$collection_index]}" == "$group" ]] || continue
			pid="${managed_collection_pids[$collection_index]}"
			# The managed runner can share the wrapper's process group.  Only
			# adopt processes that are still descendants of the managed child;
			# wrapper/ancestor PIDs are never owned by this cleanup.
			if process_is_wrapper_ancestor_from_collection "$pid"; then
				continue
			fi
			if existing_index="$(snapshot_index_for_pid \
					"$pid" "${managed_collection_generations[$collection_index]}")"; then
				if snapshot_process_identity_is_owned "$existing_index"; then
					continue
				fi
				load_process_record_from_collection "$pid" || return 125
				if [[ "$managed_record_state" != Z* ]]; then
					managed_late_unverified=1
					managed_late_unverified_pids+=("$pid")
				fi
				continue
			fi
			if snapshot_index_for_pid "$pid" >/dev/null; then
				managed_late_unverified=1
				managed_late_unverified_pids+=("$pid")
				continue
			fi
			# A process group is not an ownership boundary: unrelated processes
			# can join a permitted command session PGID. Only adopt the managed
			# runner itself or a process whose live PPID chain reaches it. A live
			# non-zombie process without that proof is never signaled, but it must
			# fail closed and retain recovery state rather than being skipped.
			if [[ "$pid" != "$managed_child_pid" ]] && ! process_descends_from_managed_child "$pid"; then
				load_process_record_from_collection "$pid" || return 125
				if [[ "$managed_record_state" != Z* ]]; then
					managed_late_unverified=1
					managed_late_unverified_pids+=("$pid")
				fi
				continue
			fi
			if [[ "$pid" == "$managed_child_pid" \
				&& "${managed_collection_generations[$collection_index]}" != "$managed_child_generation" ]]; then
				managed_late_unverified=1
				managed_late_unverified_pids+=("$pid")
				continue
			fi
			snapshot_managed_process "$pid" || return 125
		done
		# The runner normally shares the wrapper's process group. Do not adopt
		# the wrapper or any of its ancestors merely because they have the same
		# PGID; they are never managed descendants and must not affect cleanup.
	done
	if [[ "$managed_late_unverified" == "1" ]]; then
		echo "persist cleanup found live same-PGID process without managed-child ancestry; refusing signal: ${managed_late_unverified_pids[*]}" >&2
		return 2
	fi
}

process_is_wrapper_ancestor_from_collection() {
	local sought="$1" current="$$" parent depth=0
	[[ "$sought" =~ ^[1-9][0-9]*$ ]] || return 1
	while [[ "$current" =~ ^[1-9][0-9]*$ && "$depth" -lt 64 ]]; do
		[[ "$current" == "$sought" ]] && return 0
		load_process_record_from_collection "$current" || return 1
		parent="$managed_record_ppid"
		[[ "$parent" =~ ^[0-9]+$ && "$parent" != "$current" && "$parent" != "0" ]] || return 1
		current="$parent"
		depth=$((depth + 1))
	done
	return 1
}

process_descends_from_managed_child() {
	local pid="$1" current="$1" parent current_generation current_index depth=0
	[[ "$current" =~ ^[0-9]+$ && "$managed_child_pid" =~ ^[0-9]+$ ]] || return 1
	while [[ "$current" =~ ^[0-9]+$ && "$depth" -lt 64 ]]; do
		load_process_record_from_collection "$current" || return 1
		current_generation="$managed_record_generation"
		if current_index="$(snapshot_index_for_pid "$current" "$current_generation")"; then
			# Every saved node in the live chain must still match its saved
			# generation, PGID, PPID and command. A numeric PPID chain alone is not
			# an ownership proof after PID reuse or executable replacement.
			snapshot_basic_identity_is_owned "$current_index" || return 1
			[[ "$current" == "$managed_child_pid" ]] && return 0
		elif snapshot_index_for_pid "$current" >/dev/null; then
			return 1
		fi
		parent="$managed_record_ppid"
		[[ "$parent" =~ ^[0-9]+$ && "$parent" != "$current" && "$parent" != "1" ]] || return 1
		current="$parent"
		depth=$((depth + 1))
	done
	return 1
}

snapshot_index_for_pid() {
	local sought_pid="$1" sought_generation="${2:-}" index
	for index in "${!managed_snapshot_pids[@]}"; do
		if [[ "${managed_snapshot_pids[$index]}" == "$sought_pid" \
			&& ( -z "$sought_generation" \
				|| "${managed_snapshot_generations[$index]}" == "$sought_generation" ) ]]; then
			printf '%s\n' "$index"
			return 0
		fi
	done
	return 1
}

snapshot_basic_identity_is_owned() {
	local index="$1" pid expected_parent handoff_index
	pid="${managed_snapshot_pids[$index]}"
	load_process_record_from_collection "$pid" || return 1
	expected_parent="${managed_snapshot_ppids[$index]}"
	# Establish immutable identity before considering the mutable PPID.
	[[ "$managed_record_pid" == "$pid" \
		&& "$managed_record_generation" == "${managed_snapshot_generations[$index]}" \
		&& "$managed_record_start" == "${managed_snapshot_starts[$index]}" \
		&& "$managed_record_pgid" == "${managed_snapshot_pgids[$index]}" \
		&& "$managed_record_sid" == "${managed_snapshot_sids[$index]}" \
		&& "$managed_record_command" == "${managed_snapshot_commands[$index]}" ]] || return 1
	if [[ "$managed_record_ppid" == "$expected_parent" ]]; then
		return 0
	fi
	# Reparenting is accepted only for an actor authenticated before its parent
	# exited, and only to the explicit launchd adopter. An empty registry proves
	# nothing and therefore cannot authorize PPID drift.
	if handoff_index="$(verified_handoff_index_for_pid \
			"$pid" "${managed_snapshot_generations[$index]}")"; then
		[[ "${managed_verified_handoff_generations[$handoff_index]}" == "${managed_snapshot_generations[$index]}" \
			&& "${managed_verified_handoff_starts[$handoff_index]}" == "${managed_snapshot_starts[$index]}" \
			&& "${managed_verified_handoff_ppids[$handoff_index]}" == "$expected_parent" \
			&& "${managed_verified_handoff_pgids[$handoff_index]}" == "${managed_snapshot_pgids[$index]}" \
			&& "${managed_verified_handoff_sids[$handoff_index]}" == "${managed_snapshot_sids[$index]}" \
			&& "${managed_verified_handoff_commands[$handoff_index]}" == "${managed_snapshot_commands[$index]}" \
			&& "${managed_verified_handoff_adopters[$handoff_index]}" == "1" \
			&& "$managed_record_ppid" == "1" ]] || return 1
		return 0
	fi
	return 1
}

snapshot_process_identity_is_owned() {
	snapshot_basic_identity_is_owned "$1"
}

managed_process_identity_state_from_collection() {
	local index="$1" pid
	pid="${managed_snapshot_pids[$index]}"
	if ! load_process_record_from_collection "$pid"; then
		return 1
	fi
	if snapshot_process_identity_is_owned "$index"; then
		[[ "$managed_record_state" != Z* ]] || return 1
		return 0
	fi
	return 2
}

managed_process_identity_state() {
	capture_process_collection || return 2
	managed_process_identity_state_from_collection "$1"
}

managed_process_tree_state_from_collection() {
	local index identity_state saw_verified=1
	if [[ "${#managed_snapshot_pids[@]}" -eq 0 ]]; then
		[[ -z "$managed_child_pid" && "${#managed_verified_handoff_pids[@]}" -eq 0 \
			&& "$managed_handoff_expected" == "0" ]] && return 1
		return 2
	fi
	for index in "${!managed_snapshot_pids[@]}"; do
		if managed_process_identity_state_from_collection "$index"; then
			saw_verified=0
		else
			identity_state=$?
			[[ "$identity_state" == "1" ]] || return 2
		fi
	done
	[[ "$saw_verified" == "0" ]] && return 0
	return 1
}

# 0=verified alive, 1=all gone, 2=live/unresolved identity. Every assessment
# consumes exactly one immutable process-table collection.
managed_process_tree_state() {
	capture_process_collection || return 2
	managed_process_tree_state_from_collection
}

managed_process_tree_alive() {
	managed_process_tree_state
}

clear_managed_child_state() {
	if [[ -n "$managed_child_log" && ( -e "$managed_child_log" || -L "$managed_child_log" ) ]]; then
		remove_owned_cleanup_file_exact "$managed_child_log" "$managed_child_log_identity" || return 125
	fi
	if [[ -n "$managed_handoff_root" || -n "$managed_handoff_root_authority" ]]; then
		retire_owned_tree_exact "$managed_handoff_root" "$managed_handoff_root_authority" || return 125
	fi
	managed_child_pid=""
	managed_pending_child_pid=""
	managed_pending_child_start=""
	managed_pending_child_generation=""
	managed_pending_wait_nonce=""
	managed_pending_child_diagnostic=""
	managed_pending_recovery_state=""
	managed_pending_child_parent=""
	managed_pending_child_group=""
	managed_pending_child_sid=""
	managed_pending_child_command=""
	managed_child_start=""
	managed_child_generation=""
	managed_child_parent=""
	managed_child_group=""
	managed_child_sid=""
	managed_child_command=""
	managed_snapshot_pids=()
	managed_snapshot_generations=()
	managed_snapshot_ppids=()
	managed_snapshot_pgids=()
	managed_snapshot_sids=()
	managed_snapshot_states=()
	managed_snapshot_starts=()
	managed_snapshot_commands=()
	managed_process_snapshot=""
	managed_collection_pids=()
	managed_collection_starts=()
	managed_collection_generations=()
	managed_collection_ppids=()
	managed_collection_pgids=()
	managed_collection_sids=()
	managed_collection_states=()
	managed_collection_commands=()
	managed_record_pid=""
	managed_record_start=""
	managed_record_generation=""
	managed_record_ppid=""
	managed_record_pgid=""
	managed_record_sid=""
	managed_record_state=""
	managed_record_command=""
	managed_verified_handoff_pids=()
	managed_verified_handoff_starts=()
	managed_verified_handoff_generations=()
	managed_verified_handoff_ppids=()
	managed_verified_handoff_pgids=()
	managed_verified_handoff_sids=()
	managed_verified_handoff_commands=()
	managed_verified_handoff_adopters=()
	managed_handoff_expected=0
	managed_handoff_seen=0
	managed_handoff_retired_candidate=0
	managed_handoff_retired_pid=""
	managed_handoff_retired_generation=""
	managed_handoff_retired_pgid=""
	managed_child_log=""
	managed_child_log_identity=""
	managed_handoff_record=""
	managed_handoff_root=""
	managed_handoff_root_authority=""
	managed_late_unverified=0
	managed_late_unverified_pids=()
	managed_outer_term_attempted=0
	managed_outer_cleanup_wait_exhausted=0
	managed_outer_cleanup_deadline_seconds=0
}

managed_runner_identity_matches() {
	local pid="$1"
	if [[ -z "$pid" || "$pid" != "$managed_child_pid" ]]; then
		return 1
	fi
	capture_process_collection "$pid" || return 1
	load_process_record_from_collection "$pid" || return 1
	[[ "$managed_record_pid" == "$managed_child_pid" \
		&& "$managed_record_generation" == "$managed_child_generation" \
		&& "$managed_record_start" == "$managed_child_start" \
		&& "$managed_record_pgid" == "$managed_child_group" \
		&& "$managed_record_sid" == "$managed_child_sid" \
		&& "$managed_record_command" == "$managed_child_command" ]] || return 1
	[[ "$managed_record_ppid" == "$managed_child_parent" ]]
}

managed_runner_live() {
	local pid="$1"
	capture_process_collection || return 2
	load_process_record_from_collection "$pid" || return 1
	[[ "$pid" == "$managed_child_pid" \
		&& "$managed_record_generation" == "$managed_child_generation" ]] || return 2
	[[ "$managed_record_state" != Z* ]]
}

managed_outer_runner_state() {
	[[ "$managed_child_pid" =~ ^[1-9][0-9]*$ \
		&& "$managed_child_generation" =~ ^(linux:[0-9]+|darwin:[0-9]+:[0-9]+)$ ]] \
		|| return 2
	capture_process_collection || return 2
	if ! load_process_record_from_collection "$managed_child_pid"; then
		return 1
	fi
	[[ "$managed_record_pid" == "$managed_child_pid" \
		&& "$managed_record_generation" == "$managed_child_generation" \
		&& "$managed_record_start" == "$managed_child_start" \
		&& "$managed_record_ppid" == "$managed_child_parent" \
		&& "$managed_record_pgid" == "$managed_child_group" \
		&& "$managed_record_sid" == "$managed_child_sid" \
		&& "$managed_record_command" == "$managed_child_command" ]] || return 2
	[[ "$managed_record_state" != Z* ]] || return 1
	return 0
}

signal_outer_runner_term_once() {
	if [[ "$managed_outer_term_attempted" == "1" ]]; then
		return 0
	fi
	if [[ "$managed_cleanup_fixture_mode" == "1" ]]; then
		case "$managed_cleanup_fixture_signal_state" in
			0)
				managed_outer_term_attempted=1
				managed_outer_term_signal_count=$((managed_outer_term_signal_count + 1))
				managed_signal_cleanup_authorized=1
				return 0
				;;
			1)
				return 1
				;;
			*)
				return 125
				;;
		esac
	fi
	if managed_outer_runner_state; then
		:
	else
		case "$?" in
			1) return 1 ;;
			*) return 125 ;;
		esac
	fi
	# This is the consumer's only production process signal. The exact direct
	# child generation and full saved identity were freshly verified above.
	managed_outer_term_attempted=1
	managed_outer_term_signal_count=$((managed_outer_term_signal_count + 1))
	if kill -TERM "$managed_child_pid" 2>/dev/null; then
		managed_signal_cleanup_authorized=1
		return 0
	fi
	# A concurrent normal runner exit can make TERM report ESRCH. Never retry a
	# raw numeric PID; the bounded retirement gate below decides gone vs unsafe.
	return 1
}

observe_outer_runner_cleanup_state() {
	if [[ "$managed_cleanup_fixture_mode" == "1" ]]; then
		managed_cleanup_fixture_observation_count=$((managed_cleanup_fixture_observation_count + 1))
		if [[ "$managed_cleanup_fixture_observation_count" \
			-le "$managed_cleanup_fixture_live_observations" ]]; then
			return 0
		fi
		[[ "$managed_cleanup_fixture_final_outer_state" =~ ^[012]$ ]] || return 2
		return "$managed_cleanup_fixture_final_outer_state"
	fi
	managed_outer_runner_state
}

managed_cleanup_poll_pause() {
	if [[ "$managed_cleanup_fixture_mode" == "1" ]]; then
		managed_cleanup_fixture_poll_count=$((managed_cleanup_fixture_poll_count + 1))
		return 0
	fi
	run_without_owned_tree_authority \
		sleep "$PERSIST_RUNNER_CLEANUP_WAIT_INTERVAL_SECONDS"
}

reap_outer_runner_after_cleanup() {
	if [[ "$managed_cleanup_fixture_mode" == "1" ]]; then
		managed_wait_state=complete
		managed_wait_count=1
		managed_wait_status="$managed_cleanup_fixture_wait_status"
		return "$managed_cleanup_fixture_wait_status"
	fi
	wait_managed_child_once
}

managed_outer_cleanup_wait_status_is_safe() {
	[[ "$managed_wait_state" == "complete" \
		&& "$managed_wait_count" == "1" \
		&& "$managed_wait_status" =~ ^[0-9]+$ ]] || return 1
	case "$managed_wait_status" in
		0)
			return 0
			;;
		143)
			[[ "$managed_outer_term_attempted" == "1" \
				&& "$managed_signal_cleanup_authorized" == "1" ]]
			return $?
			;;
		*)
			return 1
			;;
	esac
}

confirm_outer_runner_reaped_and_absent() {
	local state
	reap_outer_runner_after_cleanup >/dev/null 2>&1 || true
	[[ "$managed_wait_state" == "complete" && "$managed_wait_count" == "1" ]] || return 125
	managed_outer_cleanup_wait_status_is_safe || return 125
	if observe_outer_runner_cleanup_state; then
		return 125
	else
		state=$?
	fi
	[[ "$state" == "1" ]] || return 125
	return 0
}

wait_for_outer_runner_cleanup() {
	local attempt state
	[[ "$managed_outer_cleanup_wait_exhausted" == "0" ]] || return 124
	if [[ "$managed_cleanup_fixture_mode" != "1" ]]; then
		[[ "$managed_outer_cleanup_deadline_seconds" =~ ^[0-9]+$ ]] || return 125
		if [[ "$managed_outer_cleanup_deadline_seconds" == "0" ]]; then
			managed_outer_cleanup_deadline_seconds=$((SECONDS + PERSIST_RUNNER_CLEANUP_WALL_SECONDS))
		fi
	fi
	for ((attempt = 1; attempt <= PERSIST_RUNNER_CLEANUP_WAIT_ATTEMPTS; attempt++)); do
		if [[ "$managed_cleanup_fixture_mode" != "1" \
			&& "$SECONDS" -ge "$managed_outer_cleanup_deadline_seconds" ]]; then
			managed_outer_cleanup_wait_exhausted=1
			return 124
		fi
		if observe_outer_runner_cleanup_state; then
			state=0
		else
			state=$?
		fi
		case "$state" in
			0)
				if [[ "$managed_cleanup_fixture_mode" != "1" \
					&& "$SECONDS" -ge "$managed_outer_cleanup_deadline_seconds" ]]; then
					managed_outer_cleanup_wait_exhausted=1
					return 124
				fi
				managed_cleanup_poll_pause || return 125
				;;
			1)
				if [[ "$managed_cleanup_fixture_mode" != "1" \
					&& "$SECONDS" -ge "$managed_outer_cleanup_deadline_seconds" ]]; then
					managed_outer_cleanup_wait_exhausted=1
					return 124
				fi
				confirm_outer_runner_reaped_and_absent
				return $?
				;;
			*)
				return 125
				;;
		esac
	done
	managed_outer_cleanup_wait_exhausted=1
	if [[ "$managed_cleanup_fixture_mode" != "1" ]]; then
		return 124
	fi
	# Fixture mode has no clock. Its final fresh observation keeps the pure
	# 800-poll boundary deterministic without weakening the production cap.
	if observe_outer_runner_cleanup_state; then
		return 124
	else
		state=$?
	fi
	if [[ "$state" == "1" ]]; then
		confirm_outer_runner_reaped_and_absent
		return $?
	fi
	return 125
}

refresh_managed_residual_actors() {
	if [[ "$managed_cleanup_fixture_mode" == "1" ]]; then
		managed_cleanup_fixture_late_scan_count=$((managed_cleanup_fixture_late_scan_count + 1))
		[[ "$managed_cleanup_fixture_late_state" =~ ^[012]$ ]] || return 125
		return "$managed_cleanup_fixture_late_state"
	fi
	collect_managed_late_descendants
}

managed_cleanup_tree_state() {
	if [[ "$managed_cleanup_fixture_mode" == "1" ]]; then
		managed_cleanup_fixture_tree_scan_count=$((managed_cleanup_fixture_tree_scan_count + 1))
		[[ "$managed_cleanup_fixture_tree_state" =~ ^[012]$ ]] || return 2
		return "$managed_cleanup_fixture_tree_state"
	fi
	managed_process_tree_state
}

retain_managed_cleanup_recovery() {
	local reason="$1"
	[[ -n "$reason" ]] || reason=unresolved-cleanup
	managed_cleanup_required=1
	managed_keep_state=1
	managed_cleanup_recovery_reason="$reason"
	if [[ "$managed_cleanup_fixture_mode" != "1" ]]; then
		echo "persist cleanup retained runner-owned recovery evidence: $reason" >&2
	fi
	return 125
}

terminate_managed_child() {
	local state signal_state wait_state tree_state
	local preserve_requested=0
	[[ "$managed_keep_state" == "1" || "$managed_cleanup_required" == "1" ]] \
		&& preserve_requested=1
	if [[ -z "$managed_child_pid" ]]; then
		if [[ "$managed_cleanup_required" == "1" ]]; then
			retain_managed_cleanup_recovery unresolved-managed-child-setup
			return $?
		fi
		return 0
	fi
	# The producer remains the only target/descendant cleanup coordinator after
	# handoff. This consumer may TERM only its exact direct-child outer runner.
	if [[ "${#managed_snapshot_pids[@]}" -eq 0 ]]; then
		collect_managed_descendants || {
			retain_managed_cleanup_recovery missing-outer-runner-snapshot
			return $?
		}
	fi
	if [[ "${#managed_snapshot_pids[@]}" -eq 0 ]]; then
		retain_managed_cleanup_recovery empty-outer-runner-snapshot
		return $?
	fi
	if [[ "${TSURI_TITLE_EXTERIOR_TEST_FORCE_IDENTITY_MISMATCH:-0}" == "1" && "${#managed_snapshot_generations[@]}" -gt 0 ]]; then
		managed_snapshot_generations[0]="linux:0"
		managed_child_generation="linux:0"
	fi
	if signal_outer_runner_term_once; then
		signal_state=0
	else
		signal_state=$?
	fi
	if [[ "$signal_state" == "125" ]]; then
		retain_managed_cleanup_recovery outer-runner-identity-unverified
		return $?
	fi
	# 800×0.05s covers the producer's 24s normal cleanup, 8s emergency
	# cleanup, and an 8s scan margin. It grants no inner signal authority.
	if wait_for_outer_runner_cleanup; then
		wait_state=0
	else
		wait_state=$?
	fi
	case "$wait_state" in
		0)
			;;
		124)
			retain_managed_cleanup_recovery outer-runner-cleanup-timeout
			return $?
			;;
		*)
			retain_managed_cleanup_recovery outer-runner-retirement-unverified
			return $?
			;;
	esac
	# Only after the direct child is wait/reaped and freshly absent may the
	# consumer assess residual actors. It never signals any such actor.
	if ! refresh_managed_residual_actors; then
		retain_managed_cleanup_recovery residual-actor-scan-unverified
		return $?
	fi
	if managed_cleanup_tree_state; then
		tree_state=0
	else
		tree_state=$?
	fi
	case "$tree_state" in
		1)
			;;
		0)
			retain_managed_cleanup_recovery residual-runner-owned-actor
			return $?
			;;
		*)
			retain_managed_cleanup_recovery residual-actor-identity-unverified
			return $?
			;;
	esac
	if [[ "$preserve_requested" == "1" ]]; then
		retain_managed_cleanup_recovery prior-runner-or-handoff-failure
		return $?
	fi
	managed_cleanup_recovery_reason=""
	clear_managed_child_state
}

wait_managed_child_once() {
	local pid="$managed_child_pid" status _wait_index
	[[ "$pid" =~ ^[1-9][0-9]*$ && "$managed_wait_nonce" =~ ^[0-9a-f]{32}$ \
		&& -n "$managed_wait_role" ]] || return 125
	managed_wait_key="$managed_wait_nonce|$managed_wait_role|$pid|$managed_child_generation"
	managed_wait_state=pending
	if wait_owned_child_once "$pid" "$managed_wait_role" "$managed_child_generation"; then
		status=0
	else
		status=$?
	fi
	_wait_index="$(spawn_ledger_index_for \
		"$pid" "$managed_wait_role" "$managed_child_generation")" || return 125
	if [[ "${managed_spawn_ledger_wait_states[$_wait_index]}" != "complete" ]]; then
		managed_wait_state=pending
		managed_wait_status=pending
		return 125
	fi
	managed_wait_state=complete
	managed_wait_count="${managed_spawn_ledger_wait_counts[$_wait_index]}"
	managed_wait_status="$status"
	return "$status"
}

resolve_managed_wait_signal_outcome() {
	local observed="$1" pending="$2" cleanup_authorized="$3"
	local wait_state="$4" wait_status="$5" hard_failure="$6"
	[[ "$observed" =~ ^[0-9]+$ \
		&& "$pending" =~ ^(0|129|130|143)$ \
		&& "$cleanup_authorized" =~ ^[01]$ \
		&& "$wait_state" =~ ^(pending|complete)$ \
		&& "$wait_status" =~ ^(pending|[0-9]+)$ \
		&& "$hard_failure" =~ ^[01]$ ]] || return 125
	if [[ "$hard_failure" == "1" || "$wait_state" != "complete" ]]; then
		printf '125\t0\n'
		return 0
	fi
	[[ "$wait_status" =~ ^[0-9]+$ ]] || return 125
	# A completed exactly-once wait supersedes the synthetic rc125 used while
	# Bash was interrupted to deliver the outer signal.
	observed="$wait_status"
	case "$observed" in
		125|127)
			printf '125\t0\n'
			;;
		137)
			# The consumer never sends KILL to the outer runner. A 137 status is
			# external/unproven cleanup and cannot complete an outer signal.
			printf '125\t0\n'
			;;
		143)
			if [[ "$pending" != "0" && "$cleanup_authorized" == "1" ]]; then
				printf '0\t%s\n' "$pending"
			else
				printf '%s\t%s\n' "$observed" "$pending"
			fi
			;;
		*)
			printf '%s\t%s\n' "$observed" "$pending"
			;;
	esac
}

managed_short_lived_completion_is_valid() {
	local status="$1" pending="$2" wait_state="$3" tree_state="$4"
	local cleanup_required="$5" handoff_seen="$6" ledger_wait_state="$7"
	[[ "$status" =~ ^[0-9]+$ \
		&& "$pending" == "0" \
		&& "$wait_state" == "complete" \
		&& "$tree_state" == "1" \
		&& "$cleanup_required" == "0" \
		&& "$handoff_seen" == "0" \
		&& "$ledger_wait_state" == "complete" ]] || return 1
	[[ "$status" == "0" ]]
}

managed_retired_handoff_actor_is_gone_from_collection() {
	local collection_pid
	[[ "$managed_handoff_retired_candidate" == "1" \
		&& "$managed_handoff_retired_pid" =~ ^[1-9][0-9]*$ \
		&& "$managed_handoff_retired_generation" =~ ^(linux:[0-9]+|darwin:[0-9]+:[0-9]+)$ \
		&& "$managed_handoff_retired_pgid" =~ ^[1-9][0-9]*$ ]] || return 1
	for collection_pid in "${managed_collection_pids[@]}"; do
		[[ "$collection_pid" =~ ^[1-9][0-9]*$ ]] || return 1
		# Any current occupant of the numeric PID is ambiguous at finalization.
		# Same-generation live actors and different-generation PID reuse both
		# reject the candidate; only complete PID absence is gone.
		[[ "$collection_pid" != "$managed_handoff_retired_pid" ]] || return 1
	done
	return 0
}

managed_retired_handoff_actor_is_gone() {
	local collection_epoch_before="$managed_collection_epoch"
	[[ "$managed_handoff_retired_candidate" == "1" \
		&& "$managed_handoff_retired_pid" =~ ^[1-9][0-9]*$ \
		&& "$managed_handoff_retired_generation" =~ ^(linux:[0-9]+|darwin:[0-9]+:[0-9]+)$ \
		&& "$managed_handoff_retired_pgid" =~ ^[1-9][0-9]*$ ]] || return 1
	capture_process_collection || return 1
	[[ "$managed_collection_epoch" -eq $((collection_epoch_before + 1)) ]] || return 1
	managed_retired_handoff_actor_is_gone_from_collection
}

run_managed() {
	local child_status=0 child_log_dir pending_signal=0
	local hard_cleanup_failure=0 short_lived_candidate=0 short_lived_finalize=0
	local bounded_outer_cleanup_attempted=0
	local short_lived_status="" short_lived_ledger_index="" outcome=""
	local short_lived_log_path="" short_lived_handoff_root=""
	local short_lived_handoff_authority="" managed_snapshot_state=2
	managed_cleanup_required=0
	managed_keep_state=0
	managed_signal_cleanup_authorized=0
	managed_outer_term_attempted=0
	managed_outer_term_signal_count=0
	managed_outer_cleanup_wait_exhausted=0
	managed_outer_cleanup_deadline_seconds=0
	managed_cleanup_recovery_reason=""
	managed_cleanup_fixture_observation_count=0
	managed_cleanup_fixture_poll_count=0
	managed_cleanup_fixture_late_scan_count=0
	managed_cleanup_fixture_tree_scan_count=0
	managed_completion_state=none
	managed_wait_nonce="$(run_without_owned_tree_authority \
		python3 -c 'import secrets; print(secrets.token_hex(16))')" || return 125
	managed_wait_role="visual-persist-runner:$managed_wait_nonce"
	managed_wait_state=none
	managed_wait_key=""
	child_log_dir="${TSURI_TITLE_EXTERIOR_CHILD_LOG_DIR:-/private/tmp}"
	[[ -d "$child_log_dir" && ! -L "$child_log_dir" ]] || {
		echo "persist child log directory must be a physical directory: $child_log_dir" >&2
		return 1
	}
	# XXXXXX must be the template terminus. A suffix after it is literal on BSD
	# mktemp and would make every interrupted run reuse one stale log path.
	managed_child_log="$(run_without_owned_tree_authority \
		mktemp "$child_log_dir/tsuri_title_exterior_visual_qa_persist_child.XXXXXX")"
	capture_owned_cleanup_file_identity \
		"$managed_child_log" managed_child_log_identity || return 125
	[[ -z "$managed_handoff_root_authority" ]] || return 125
	if ! create_registered_owned_tree \
			managed_handoff_root \
			managed_handoff_root_authority \
			/private/tmp/tsuri_title_persist_handoff.XXXXXX; then
		echo "persist runner handoff root authority could not be retained" >&2
		managed_cleanup_required=1
		return 125
	fi
	managed_handoff_record="$managed_handoff_root/handoff.json"
	managed_handoff_expected=1
	if [[ -n "${TSURI_TITLE_EXTERIOR_CHILD_LOG_RECORD:-}" ]]; then
		append_owned_fixture_record "$TSURI_TITLE_EXTERIOR_CHILD_LOG_RECORD" "$managed_child_log" || {
			managed_cleanup_required=1
			return 125
		}
	fi
	begin_signal_critical_spawn || return 125
	(
		close_owned_tree_authority_fds_for_child || exit 125
		export TSURI_EXPORT_COMMAND_RUNNER_HANDOFF_RECORD="$managed_handoff_record"
		exec python3 "$ROOT/tools/export_command_runner.py" run \
		    --timeout-seconds "${TSURI_TITLE_EXTERIOR_CHILD_TIMEOUT_SECONDS:-1800}" \
		    --term-grace-seconds "$PERSIST_RUNNER_TERM_GRACE_SECONDS" \
		    --log "$managed_child_log" --echo -- "$@"
	) &
	managed_pending_child_pid=$!
	if ! register_pending_spawn_pid \
			"$managed_pending_child_pid" "$managed_wait_role" "$managed_wait_nonce" \
		|| ! capture_pending_managed_identity "$managed_pending_child_pid" "$managed_wait_role" \
		|| ! promote_pending_managed_identity "$managed_wait_role"; then
		managed_cleanup_required=1
		finish_signal_critical_spawn
		echo "persist runner identity was unavailable immediately after spawn" >&2
		return 125
	fi
	# Save the exact trusted runner generation before the handoff race. This
	# root-only snapshot is sufficient to prove a short-lived supervisor itself
	# retired; its successful status remains the child-session cleanup proof.
	snapshot_managed_process "$managed_child_pid" || {
		managed_cleanup_required=1
		hard_cleanup_failure=1
		finish_signal_critical_spawn
		return 125
	}
	finish_signal_critical_spawn
	managed_handoff_seen=0
	managed_handoff_retired_candidate=0
	managed_handoff_retired_pid=""
	managed_handoff_retired_generation=""
	managed_handoff_retired_pgid=""
	for ((_handoff_attempt = 1; _handoff_attempt <= 100; _handoff_attempt++)); do
		if [[ -s "$managed_handoff_record" ]]; then
			if ! handoff_tuple="$(run_without_owned_tree_authority \
					python3 - \
						"$managed_handoff_record" \
						"$ROOT/tools/export_command_runner.py" \
						"${TSURI_TITLE_GUARD_OWNER_LEASE_PATH:-}" \
						"${TSURI_TITLE_GUARD_OWNER_LEASE_ID:-}" <<'PY'
# requires-process-generation-schema: this consumer and the six-key producer
# must merge simultaneously; the legacy five-key record fails closed below.
import importlib.util
import json
import re
import sys

record_path, helper_path, expected_lease, expected_lease_id = sys.argv[1:]
module_name = "_tsuri_export_command_runner_handoff_consumer"
spec = importlib.util.spec_from_file_location(module_name, helper_path)
if spec is None or spec.loader is None:
    raise SystemExit(125)
module = importlib.util.module_from_spec(spec)
# Register before exec_module so imported dataclasses and type metadata resolve
# exactly as they do when export_command_runner.py is executed directly.
sys.modules[module_name] = module
spec.loader.exec_module(module)

with open(record_path, encoding="utf-8") as stream:
    record = json.load(stream)

core_keys = ("pid", "pgid", "ppid", "start", "generation", "command")
lease_keys = ("lease", "lease_id")
actual_keys = set(record)
if actual_keys not in (set(core_keys), set(core_keys + lease_keys)):
    # The producer and consumer must merge simultaneously. In particular, the
    # former five-key record is intentionally rejected instead of weakening the
    # generation authority during a rolling schema transition.
    raise SystemExit(125)
values = [record[key] for key in core_keys]
pid, pgid, ppid = values[:3]
start, generation, command = values[3:]
if (
    not all(isinstance(value, int) and not isinstance(value, bool) for value in (pid, pgid, ppid))
    or pid <= 0
    or pgid <= 0
    or ppid <= 0
    or not all(
        isinstance(value, str) and value and "\t" not in value and "\n" not in value
        for value in (start, generation, command)
    )
    or re.fullmatch(r"(?:linux:[0-9]+|darwin:[0-9]+:[0-9]+)", generation) is None
):
    raise SystemExit(125)
# ps(1) pads a single-digit day differently across Darwin/Linux. Keep the
# outward `start` field, but normalize it only for its diagnostic comparison.
start = " ".join(start.split())
values[3] = start

has_lease = actual_keys == set(core_keys + lease_keys)
if bool(expected_lease) != bool(expected_lease_id):
    raise SystemExit(125)
# Prevent both downgrade directions: an inherited authority requires the paired
# record, while an authority-free caller must reject an injected lease pair.
if has_lease != bool(expected_lease):
    raise SystemExit(125)
if has_lease:
    lease = record["lease"]
    lease_id = record["lease_id"]
    if (
        not isinstance(lease, str)
        or not isinstance(lease_id, str)
        or not lease
        or not lease_id
        or lease != expected_lease
        or lease_id != expected_lease_id
    ):
        raise SystemExit(125)
    try:
        module._validate_lease_path(lease, lease_id)
    except (AttributeError, module.OwnerLeaseError):
        raise SystemExit(125)

# Only after schema/types/generation syntax and the expected lease pair are
# fully authenticated may an unambiguously reaped actor become a structured
# retired-candidate. Malformed or lease-mismatched records never reach here.
actor_state = "live"
try:
    precise_generation = module._precise_generation_token(pid)
except AttributeError:
    raise SystemExit(125)
except module.OwnerLeaseError:
    try:
        retired = module._candidate_churn(pid)
    except (AttributeError, module.OwnerLeaseError):
        raise SystemExit(125)
    if not retired:
        # A live but uninspectable process cannot be rescued.
        raise SystemExit(125)
    actor_state = "retired-candidate"
else:
    if precise_generation != generation:
        # A reused PID with a different precise generation is always invalid.
        raise SystemExit(125)

print("\t".join(map(str, values + [int(has_lease), actor_state])))
PY
			)"; then
				managed_cleanup_required=1
				child_status=125
				break
			fi
			IFS=$'\t' read -r \
				handoff_pid handoff_pgid handoff_ppid handoff_start \
				handoff_generation handoff_command handoff_has_lease \
				handoff_actor_state <<<"$handoff_tuple"
			if [[ "$handoff_ppid" != "$managed_child_pid" ]]; then
				managed_cleanup_required=1
				child_status=125
				break
			fi
			if [[ "$handoff_actor_state" == "retired-candidate" ]]; then
				managed_handoff_retired_candidate=1
				managed_handoff_retired_pid="$handoff_pid"
				managed_handoff_retired_generation="$handoff_generation"
				managed_handoff_retired_pgid="$handoff_pgid"
				short_lived_candidate=1
				managed_completion_state=completion-short-lived-candidate
				break
			fi
			[[ "$handoff_actor_state" == "live" ]] || {
				managed_cleanup_required=1
				child_status=125
				break
			}
			capture_process_collection || {
				managed_cleanup_required=1
				child_status=125
				break
			}
			if ! load_process_record_from_collection "$handoff_pid"; then
				managed_cleanup_required=1
				child_status=125
				break
			fi
			if [[ "$managed_record_pid" != "$handoff_pid" \
				|| "$managed_record_generation" != "$handoff_generation" \
				|| "$managed_record_start" != "$handoff_start" \
				|| "$managed_record_pgid" != "$handoff_pgid" \
				|| "$managed_record_command" != "$handoff_command" \
				|| "$managed_record_ppid" != "$handoff_ppid" ]]; then
				managed_cleanup_required=1
				child_status=125
				break
			fi
			snapshot_managed_process "$handoff_pid" || {
				managed_cleanup_required=1
				child_status=125
				break
			}
			handoff_snapshot_index="$(snapshot_index_for_pid \
				"$handoff_pid" "$handoff_generation")" || {
				managed_cleanup_required=1
				child_status=125
				break
			}
			register_verified_handoff_actor_from_snapshot "$handoff_snapshot_index" 1 || {
				managed_cleanup_required=1
				child_status=125
				break
			}
			managed_handoff_seen=1
			break
		fi
		if managed_runner_live "$managed_child_pid"; then
			:
		else
			runner_live_status=$?
			if [[ "$runner_live_status" == "2" ]]; then
				child_status=125
				managed_cleanup_required=1
				hard_cleanup_failure=1
			fi
			break
		fi
		run_without_owned_tree_authority sleep 0.02
	done
	if [[ "$managed_handoff_seen" != "1" \
		&& "$child_status" != "125" \
		&& "$managed_signal_pending" == "0" ]]; then
		if managed_runner_live "$managed_child_pid"; then
			:
		else
			runner_live_status=$?
			if [[ "$runner_live_status" == "1" ]]; then
				short_lived_candidate=1
				managed_completion_state=completion-short-lived-candidate
			else
				child_status=125
				managed_cleanup_required=1
				hard_cleanup_failure=1
			fi
		fi
	fi
	if [[ "$managed_signal_pending" != "0" ]]; then
		pending_signal="$managed_signal_pending"
		if signal_outer_runner_term_once; then
			runner_signal_status=0
		else
			runner_signal_status=$?
		fi
		if [[ "$runner_signal_status" == "125" ]]; then
			echo "persist signal refused TERM for an unverified outer runner identity" >&2
			managed_signal_pending=125
			managed_keep_state=1
			hard_cleanup_failure=1
		fi
	fi
	if [[ "$pending_signal" != "0" || "$managed_signal_pending" != "0" ]] && managed_runner_live "$managed_child_pid"; then
		# Snapshot the runner and any late descendants before the supervisor
		# exits. Keep this registry if the runner reports cleanup failure.
			collect_managed_descendants || {
				child_status=125
				managed_cleanup_required=1
				hard_cleanup_failure=1
			}
	fi
	# Keep the wait/reap-to-clear transition inside one signal-critical
	# section. TERM/INT/HUP during the wait still terminate the runner, while
	# the trap defers the outer exit until the PID/log state is cleared.
	managed_wait_in_progress=1
	managed_clear_in_progress=1
	# Snapshot the runner and all currently owned descendants before wait. This
	# preserves a late-cleanup diagnosis even when the runner exits rc125 and
	# cannot be rediscovered after it reparents its children.
	if [[ "$short_lived_candidate" != "1" ]]; then
		collect_managed_descendants || {
			child_status=125
			managed_cleanup_required=1
			hard_cleanup_failure=1
		}
	fi
		if [[ "$pending_signal" != "0" || "$managed_signal_pending" != "0" ]]; then
			bounded_outer_cleanup_attempted=1
			if wait_for_outer_runner_cleanup; then
				wait_status="$managed_wait_status"
			else
				runner_live_status=$?
				wait_status=125
				managed_cleanup_required=1
				managed_keep_state=1
				hard_cleanup_failure=1
				if [[ "$runner_live_status" == "124" ]]; then
					managed_cleanup_recovery_reason=outer-runner-cleanup-timeout
				else
					managed_cleanup_recovery_reason=outer-runner-retirement-unverified
				fi
			fi
		else
			if wait_managed_child_once; then
				wait_status=0
			else
				wait_status=$?
			fi
		fi
		if [[ "$managed_cleanup_required" == "1" ]]; then
			child_status=125
		else
			child_status="$wait_status"
		fi
	# The runner may have exited and reparented a delayed/double-fork child.
	# Re-discover by the saved process groups even when the runner PID is gone;
	# a one-shot parent walk alone cannot provide this late-writer protection.
	if ! collect_managed_late_descendants; then
		child_status=125
		managed_keep_state=1
		hard_cleanup_failure=1
	fi
	# Bash may interrupt wait(2) to run the signal trap while the runner is
	# still alive. Keep the runner PID and identity until its own process-group
	# cleanup has finished; otherwise TERM-ignore descendants can be orphaned.
	if [[ "$pending_signal" != "0" || "$managed_signal_pending" != "0" ]] \
		&& [[ "$managed_wait_state" != "complete" \
			&& "$bounded_outer_cleanup_attempted" == "0" ]]; then
		bounded_outer_cleanup_attempted=1
		if wait_for_outer_runner_cleanup; then
			# The producer has completed its sole cleanup/reap ownership period.
			# Refresh residual actors without ever signaling them.
			if ! collect_managed_late_descendants; then
				managed_cleanup_required=1
				managed_keep_state=1
				child_status=125
				hard_cleanup_failure=1
			fi
		else
			runner_live_status=$?
			managed_cleanup_required=1
			managed_keep_state=1
			child_status=125
			hard_cleanup_failure=1
			if [[ "$runner_live_status" == "124" ]]; then
				managed_cleanup_recovery_reason=outer-runner-cleanup-timeout
			else
				managed_cleanup_recovery_reason=outer-runner-retirement-unverified
			fi
		fi
	fi
	managed_wait_in_progress=0
	managed_clear_in_progress=0
	if [[ "$pending_signal" == "0" && "$managed_signal_pending" != "0" ]]; then
		pending_signal="$managed_signal_pending"
	fi
	managed_signal_pending=0
	if [[ "$managed_handoff_retired_candidate" == "1" ]] \
		&& ! managed_retired_handoff_actor_is_gone; then
		managed_cleanup_required=1
		managed_keep_state=1
		hard_cleanup_failure=1
	fi
	if [[ "${#managed_snapshot_pids[@]}" -gt 0 ]]; then
		if managed_process_tree_state; then
			managed_snapshot_state=0
		else
			managed_snapshot_state=$?
		fi
		[[ "$managed_snapshot_state" == "1" ]] || managed_keep_state=1
	else
		managed_cleanup_required=1
		managed_keep_state=1
		managed_snapshot_state=2
		echo "persist runner completion left no verified process snapshot; retaining cleanup state" >&2
	fi
	if [[ "$managed_cleanup_required" == "1" || "$managed_keep_state" == "1" ]]; then
		hard_cleanup_failure=1
	fi
	if [[ "$pending_signal" == "125" ]]; then
		hard_cleanup_failure=1
		pending_signal=0
	fi
	outcome="$(resolve_managed_wait_signal_outcome \
		"$child_status" \
		"$pending_signal" \
		"$managed_signal_cleanup_authorized" \
		"$managed_wait_state" \
		"$managed_wait_status" \
		"$hard_cleanup_failure")" || {
		child_status=125
		pending_signal=0
		hard_cleanup_failure=1
		outcome=$'125\t0'
	}
	IFS=$'\t' read -r child_status pending_signal <<<"$outcome"
	# Real runner cleanup/exec failures still dominate pending outer signals.
	if [[ "$child_status" == "125" || "$child_status" == "127" ]]; then
		child_status=125
		pending_signal=0
	fi
	if [[ "$managed_handoff_expected" == "1" && "$managed_handoff_seen" != "1" ]]; then
		short_lived_ledger_index="$(spawn_ledger_index_for \
			"$managed_child_pid" "$managed_wait_role" "$managed_child_generation")" || \
			short_lived_ledger_index=""
		if [[ "$pending_signal" =~ ^(129|130|143)$ \
			&& "$child_status" == "0" \
			&& "$managed_wait_state" == "complete" \
			&& "$managed_snapshot_state" == "1" \
			&& "$managed_cleanup_required" == "0" \
			&& "$managed_keep_state" == "0" \
			&& "$managed_late_unverified" == "0" \
			&& "${#managed_verified_handoff_pids[@]}" == "0" \
			&& "${#managed_snapshot_pids[@]}" == "1" \
			&& "${managed_snapshot_pids[0]}" == "$managed_child_pid" \
			&& "${managed_snapshot_generations[0]}" == "$managed_child_generation" ]]; then
			# An outer signal may legitimately win before the handoff publish.
			# This is signal completion, never completion-short-lived.
			managed_completion_state=none
			:
		elif [[ "$short_lived_candidate" == "1" \
			&& -n "$short_lived_ledger_index" \
			&& "$managed_late_unverified" == "0" \
			&& "${#managed_verified_handoff_pids[@]}" == "0" \
			&& "${#managed_snapshot_pids[@]}" == "1" \
			&& "${managed_snapshot_pids[0]}" == "$managed_child_pid" \
			&& "${managed_snapshot_generations[0]}" == "$managed_child_generation" ]] \
			&& managed_short_lived_completion_is_valid \
				"$child_status" \
				"$pending_signal" \
				"$managed_wait_state" \
				"$managed_snapshot_state" \
				"$((managed_cleanup_required || managed_keep_state))" \
				"$managed_handoff_seen" \
				"${managed_spawn_ledger_wait_states[$short_lived_ledger_index]}"; then
			short_lived_finalize=1
			short_lived_status="$child_status"
			short_lived_log_path="$managed_child_log"
			short_lived_handoff_root="$managed_handoff_root"
			short_lived_handoff_authority="$managed_handoff_root_authority"
		else
			child_status=125
			managed_cleanup_required=1
			managed_keep_state=1
			hard_cleanup_failure=1
			echo "persist runner failure did not publish a verified child-session handoff; retaining recovery state" >&2
		fi
	fi
	if [[ "$child_status" == "125" ]]; then
		managed_keep_state=1
	fi
	if [[ "$managed_keep_state" == "0" ]]; then
		clear_managed_child_state || return 125
		if [[ "$short_lived_finalize" == "1" ]]; then
			[[ "$short_lived_ledger_index" =~ ^[0-9]+$ \
				&& "${managed_spawn_ledger_wait_states[$short_lived_ledger_index]}" == "complete" \
				&& -n "$short_lived_log_path" \
				&& ! -e "$short_lived_log_path" && ! -L "$short_lived_log_path" \
				&& -n "$short_lived_handoff_root" \
				&& ! -e "$short_lived_handoff_root" && ! -L "$short_lived_handoff_root" \
				&& "$short_lived_handoff_authority" =~ ^[0-9]+$ \
				&& "${owned_tree_authority_active[$short_lived_handoff_authority]:-1}" == "0" \
				&& -z "$managed_child_pid" \
				&& -z "$managed_child_log" \
				&& -z "$managed_handoff_root" ]] || return 125
			managed_completion_state=completion-short-lived
			child_status="$short_lived_status"
		fi
	fi
	if [[ "$pending_signal" != "0" ]]; then
		return "$pending_signal"
	fi
	return "$child_status"
}

if [[ "${1:-}" == "--pending-before-generation-fixture" && "$#" -eq 1 ]]; then
	# Pure mocks only: no child process, sleep, ps scan, wait, or signal.
	managed_pending_fixture_mode=1
	managed_wait_nonce=0123456789abcdef0123456789abcdef
	managed_wait_role="visual-persist-runner:$managed_wait_nonce"
	managed_pending_signal_count=0
	begin_signal_critical_spawn || exit 125
	pending_fixture_pid=910001
	register_pending_spawn_pid \
		"$pending_fixture_pid" "$managed_wait_role" "$managed_wait_nonce" || exit 125
	pending_fixture_index="$(spawn_ledger_index_for \
		"$pending_fixture_pid" "$managed_wait_role")" || exit 125
	finish_signal_critical_spawn
	managed_pending_observation_mock=absent
	managed_pending_wait_status_mock=0
	cleanup_pending_managed_child || exit 125
	[[ -z "${managed_spawn_ledger_generations[$pending_fixture_index]}" \
		&& "${managed_spawn_ledger_states[$pending_fixture_index]}" == "complete" \
		&& "${managed_spawn_ledger_wait_states[$pending_fixture_index]}" == "complete" \
		&& "${managed_spawn_ledger_wait_counts[$pending_fixture_index]}" == "1" \
		&& "$managed_pending_signal_count" == "0" ]] || exit 1
	if wait_pending_direct_child_once \
		"$pending_fixture_pid" "$managed_wait_role" "$managed_wait_nonce"; then
		echo "pending-before-generation duplicate wait was accepted" >&2
		exit 1
	fi
	managed_wait_nonce=fedcba9876543210fedcba9876543210
	managed_wait_role="visual-persist-runner:$managed_wait_nonce"
	begin_signal_critical_spawn || exit 125
	pending_live_fixture_pid=910002
	register_pending_spawn_pid \
		"$pending_live_fixture_pid" "$managed_wait_role" "$managed_wait_nonce" || exit 125
	pending_live_fixture_index="$(spawn_ledger_index_for \
		"$pending_live_fixture_pid" "$managed_wait_role")" || exit 125
	finish_signal_critical_spawn
	managed_pending_observation_mock=live
	managed_pending_wait_status_mock=0
	if cleanup_pending_managed_child; then
		echo "pending-before-generation live-unverified cleanup was accepted" >&2
		exit 1
	else
		pending_live_fixture_status=$?
	fi
	[[ "$pending_live_fixture_status" == "125" \
		&& "$managed_pending_child_pid" == "$pending_live_fixture_pid" \
		&& "$managed_pending_wait_nonce" == "$managed_wait_nonce" \
		&& "${managed_spawn_ledger_roles[$pending_live_fixture_index]}" == "$managed_wait_role" \
		&& "${managed_spawn_ledger_wait_nonces[$pending_live_fixture_index]}" == "$managed_wait_nonce" \
		&& "${managed_spawn_ledger_states[$pending_live_fixture_index]}" == "pending" \
		&& "${managed_spawn_ledger_wait_states[$pending_live_fixture_index]}" == "ready" \
		&& "${managed_spawn_ledger_wait_counts[$pending_live_fixture_index]}" == "0" \
		&& -n "${managed_spawn_ledger_diagnostics[$pending_live_fixture_index]}" \
		&& "${managed_spawn_ledger_recovery_states[$pending_live_fixture_index]}" == "live-unverified" \
		&& "$managed_pending_child_diagnostic" == "${managed_spawn_ledger_diagnostics[$pending_live_fixture_index]}" \
		&& "$managed_pending_recovery_state" == "live-unverified" \
		&& "$managed_pending_signal_count" == "0" ]] || exit 1
	echo "title_exterior_visual_qa_persist: pending-before-generation wait1 live-wait0 signal0 retained125 pass"
	exit 0
fi

if [[ "${1:-}" == "--retired-candidate-static-fixture" && "$#" -eq 1 ]]; then
	# Pure collection fixture: a different generation still occupies the exact
	# numeric PID, so retired-candidate finalization must fail closed.
	managed_handoff_retired_candidate=1
	managed_handoff_retired_pid=920001
	managed_handoff_retired_generation=linux:101
	managed_handoff_retired_pgid=920001
	managed_collection_pids=(920001)
	managed_collection_generations=(linux:202)
	if managed_retired_handoff_actor_is_gone_from_collection; then
		echo "retired-candidate accepted a reused numeric PID" >&2
		exit 1
	fi
	managed_collection_pids=(920002)
	managed_collection_generations=(linux:303)
	managed_retired_handoff_actor_is_gone_from_collection || exit 1
	echo "title_exterior_visual_qa_persist: retired-candidate reused-pid reject pass"
	exit 0
fi

if [[ "${1:-}" == "--managed-completion-static-fixtures" && "$#" -eq 1 ]]; then
	# Pure state fixtures: no spawn, wait, process scan, signal, or filesystem
	# mutation. These names are static contract selectors for each outer signal.
	for wait_signal_fixture in \
		wait-signal-hup-static:129 \
		wait-signal-int-static:130 \
		wait-signal-term-static:143; do
		wait_signal_name="${wait_signal_fixture%%:*}"
		wait_signal_status="${wait_signal_fixture##*:}"
		wait_signal_outcome="$(resolve_managed_wait_signal_outcome \
			125 "$wait_signal_status" 1 complete 143 0)" || exit 125
		[[ "$wait_signal_outcome" == $'0\t'"$wait_signal_status" ]] || {
			echo "$wait_signal_name failed TERM completion mapping" >&2
			exit 1
		}
		wait_kill_outcome="$(resolve_managed_wait_signal_outcome \
			125 "$wait_signal_status" 1 complete 137 0)" || exit 125
		[[ "$wait_kill_outcome" == $'125\t0' ]] || {
			echo "$wait_signal_name accepted unowned KILL completion" >&2
			exit 1
		}
	done
	[[ "$(resolve_managed_wait_signal_outcome \
		125 143 1 complete 125 0)" == $'125\t0' ]] || exit 1
	[[ "$(resolve_managed_wait_signal_outcome \
		125 143 0 complete 137 0)" == $'125\t0' ]] || exit 1
	managed_short_lived_completion_is_valid \
		0 0 complete 1 0 0 complete || exit 1
	for short_lived_negative_status in 2 143; do
		if managed_short_lived_completion_is_valid \
			"$short_lived_negative_status" 0 complete 1 0 0 complete; then
			echo "completion-short-lived negative status was accepted: $short_lived_negative_status" >&2
			exit 1
		fi
	done
	echo "title_exterior_visual_qa_persist: managed completion static fixtures pass"
	exit 0
fi

if [[ "${1:-}" == "--consumer-cleanup-authority-static-fixtures" && "$#" -eq 1 ]]; then
	# Pure policy mocks only: no child process, ps scan, sleep, wait, signal, or
	# filesystem mutation. The fixture clock advances one 0.05s poll at a time.
	setup_consumer_cleanup_mock() {
		managed_cleanup_fixture_mode=1
		managed_cleanup_fixture_signal_state="$1"
		managed_cleanup_fixture_live_observations="$2"
		managed_cleanup_fixture_final_outer_state="$3"
		managed_cleanup_fixture_tree_state="$4"
		managed_cleanup_fixture_late_state=0
		managed_cleanup_fixture_wait_status=0
		managed_cleanup_fixture_observation_count=0
		managed_cleanup_fixture_poll_count=0
		managed_cleanup_fixture_late_scan_count=0
		managed_cleanup_fixture_tree_scan_count=0
		managed_outer_term_attempted=0
		managed_outer_term_signal_count=0
		managed_outer_cleanup_wait_exhausted=0
		managed_outer_cleanup_deadline_seconds=0
		managed_signal_cleanup_authorized=0
		managed_cleanup_required=0
		managed_keep_state=0
		managed_cleanup_recovery_reason=""
		managed_late_unverified=0
		managed_late_unverified_pids=()
		managed_child_pid=930001
		managed_child_generation=linux:930001
		managed_child_start="fixture outer start"
		managed_child_parent=930000
		managed_child_group=930001
		managed_child_sid=930001
		managed_child_command="fixture outer runner"
		managed_wait_nonce=00112233445566778899aabbccddeeff
		managed_wait_role="visual-persist-runner:$managed_wait_nonce"
		managed_wait_state=none
		managed_wait_count=0
		managed_wait_status=""
		managed_snapshot_pids=("$managed_child_pid")
		managed_snapshot_generations=("$managed_child_generation")
		managed_snapshot_ppids=("$managed_child_parent")
		managed_snapshot_pgids=("$managed_child_group")
		managed_snapshot_sids=("$managed_child_sid")
		managed_snapshot_states=(R)
		managed_snapshot_starts=("$managed_child_start")
		managed_snapshot_commands=("$managed_child_command")
		managed_verified_handoff_pids=()
		managed_verified_handoff_generations=()
		managed_child_log=""
		managed_child_log_identity=""
		managed_handoff_root=""
		managed_handoff_root_authority=""
		managed_spawn_ledger_pids=("$managed_child_pid")
		managed_spawn_ledger_roles=("$managed_wait_role")
		managed_spawn_ledger_generations=("$managed_child_generation")
		managed_spawn_ledger_states=(promoted)
		managed_spawn_ledger_wait_states=(ready)
		managed_spawn_ledger_wait_counts=(0)
		managed_spawn_ledger_wait_nonces=("$managed_wait_nonce")
	}

	retain_consumer_cleanup_mock_evidence() {
		managed_child_log=/mock/recovery/outer.log
		managed_child_log_identity=fixture-log-identity
		managed_handoff_root=/mock/recovery/handoff
		managed_handoff_root_authority=77
	}

	snapshot_consumer_cleanup_mock_evidence() {
		expected_cleanup_pid="$managed_child_pid"
		expected_cleanup_generation="$managed_child_generation"
		expected_cleanup_nonce="$managed_wait_nonce"
		expected_cleanup_role="$managed_wait_role"
		expected_cleanup_log="$managed_child_log"
		expected_cleanup_log_identity="$managed_child_log_identity"
		expected_cleanup_handoff="$managed_handoff_root"
		expected_cleanup_handoff_authority="$managed_handoff_root_authority"
		expected_cleanup_ledger_pid="${managed_spawn_ledger_pids[0]}"
		expected_cleanup_ledger_role="${managed_spawn_ledger_roles[0]}"
		expected_cleanup_ledger_generation="${managed_spawn_ledger_generations[0]}"
		expected_cleanup_ledger_state="${managed_spawn_ledger_states[0]}"
		expected_cleanup_ledger_wait_state="${managed_spawn_ledger_wait_states[0]}"
		expected_cleanup_ledger_wait_count="${managed_spawn_ledger_wait_counts[0]}"
		expected_cleanup_ledger_wait_nonce="${managed_spawn_ledger_wait_nonces[0]}"
	}

	consumer_cleanup_mock_evidence_is_preserved() {
		[[ "$managed_child_pid" == "$expected_cleanup_pid" \
			&& "$managed_child_generation" == "$expected_cleanup_generation" \
			&& "$managed_wait_nonce" == "$expected_cleanup_nonce" \
			&& "$managed_wait_role" == "$expected_cleanup_role" \
			&& "$managed_child_log" == "$expected_cleanup_log" \
			&& "$managed_child_log_identity" == "$expected_cleanup_log_identity" \
			&& "$managed_handoff_root" == "$expected_cleanup_handoff" \
			&& "$managed_handoff_root_authority" == "$expected_cleanup_handoff_authority" \
			&& "${managed_spawn_ledger_pids[0]}" == "$expected_cleanup_ledger_pid" \
			&& "${managed_spawn_ledger_roles[0]}" == "$expected_cleanup_ledger_role" \
			&& "${managed_spawn_ledger_generations[0]}" == "$expected_cleanup_ledger_generation" \
			&& "${managed_spawn_ledger_states[0]}" == "$expected_cleanup_ledger_state" \
			&& "${managed_spawn_ledger_wait_states[0]}" == "$expected_cleanup_ledger_wait_state" \
			&& "${managed_spawn_ledger_wait_counts[0]}" == "$expected_cleanup_ledger_wait_count" \
			&& "${managed_spawn_ledger_wait_nonces[0]}" == "$expected_cleanup_ledger_wait_nonce" ]]
	}

	run_rejected_consumer_wait_status_fixture() {
		local rejected_status="$1" attempted="$2" authorized="$3"
		local initial_signal_count="$4"
		local rejected_result rejected_signal_count
		setup_consumer_cleanup_mock 1 0 1 1
		managed_cleanup_fixture_wait_status="$rejected_status"
		managed_outer_term_attempted="$attempted"
		managed_signal_cleanup_authorized="$authorized"
		managed_outer_term_signal_count="$initial_signal_count"
		retain_consumer_cleanup_mock_evidence
		snapshot_consumer_cleanup_mock_evidence
		rejected_signal_count="$managed_outer_term_signal_count"
		if terminate_managed_child; then
			echo "consumer cleanup accepted rejected wait status: $rejected_status/$attempted/$authorized" >&2
			return 1
		else
			rejected_result=$?
		fi
		[[ "$rejected_result" == "125" \
			&& "$managed_wait_state" == "complete" \
			&& "$managed_wait_status" == "$rejected_status" \
			&& "$managed_cleanup_fixture_late_scan_count" == "0" \
			&& "$managed_cleanup_fixture_tree_scan_count" == "0" \
			&& "$managed_outer_term_signal_count" == "$rejected_signal_count" \
			&& "$managed_cleanup_required" == "1" \
			&& "$managed_keep_state" == "1" \
			&& "$managed_cleanup_recovery_reason" == "outer-runner-retirement-unverified" ]] \
			&& consumer_cleanup_mock_evidence_is_preserved
	}

	# Natural status 0 is sufficient without consumer signal authority.
	setup_consumer_cleanup_mock 1 0 1 1
	terminate_managed_child || exit 1
	[[ -z "$managed_child_pid" \
		&& -z "$managed_child_generation" \
		&& "$managed_outer_term_signal_count" == "0" \
		&& "$managed_wait_state" == "complete" \
		&& "$managed_wait_status" == "0" \
		&& "$managed_cleanup_fixture_late_scan_count" == "1" \
		&& "$managed_cleanup_fixture_tree_scan_count" == "1" ]] || exit 1

	# An authenticated, already-attempted outer TERM permits only status 143
	# and must not emit a second fixture signal.
	setup_consumer_cleanup_mock 1 0 1 1
	managed_outer_term_attempted=1
	managed_signal_cleanup_authorized=1
	managed_outer_term_signal_count=1
	managed_cleanup_fixture_wait_status=143
	terminate_managed_child || exit 1
	[[ -z "$managed_child_pid" \
		&& "$managed_outer_term_signal_count" == "1" \
		&& "$managed_wait_state" == "complete" \
		&& "$managed_wait_status" == "143" \
		&& "$managed_cleanup_fixture_late_scan_count" == "1" \
		&& "$managed_cleanup_fixture_tree_scan_count" == "1" ]] || exit 1

	# Every nonzero status is rejected without authentication. Authentication
	# changes only the exact 143 case; all other 1..255 statuses remain unsafe.
	for rejected_wait_status in {1..255}; do
		run_rejected_consumer_wait_status_fixture \
			"$rejected_wait_status" 0 0 0 || exit 1
		if [[ "$rejected_wait_status" != "143" ]]; then
			run_rejected_consumer_wait_status_fixture \
				"$rejected_wait_status" 1 1 1 || exit 1
		fi
	done
	# Half-authenticated TERM evidence is unauthenticated and cannot explain 143.
	run_rejected_consumer_wait_status_fixture 143 1 0 1 || exit 1
	run_rejected_consumer_wait_status_fixture 143 0 1 0 || exit 1

	# (a) 121 polls model 6.05s: beyond the removed 6s fallback, but well
	# inside the 40s producer-owned cleanup window.
	setup_consumer_cleanup_mock 0 121 1 1
	managed_cleanup_fixture_wait_status=143
	terminate_managed_child || exit 1
	[[ "$PERSIST_RUNNER_CLEANUP_WAIT_ATTEMPTS" == "800" \
		&& "$PERSIST_RUNNER_CLEANUP_WAIT_INTERVAL_SECONDS" == "0.05" \
		&& "$PERSIST_RUNNER_CLEANUP_WALL_SECONDS" == "40" \
		&& "$managed_cleanup_fixture_poll_count" == "121" \
		&& "$managed_cleanup_fixture_poll_count" -gt 120 \
		&& "$managed_outer_term_signal_count" == "1" \
		&& "$managed_wait_state" == "complete" \
		&& "$managed_cleanup_fixture_late_scan_count" == "1" \
		&& "$managed_cleanup_fixture_tree_scan_count" == "1" ]] || exit 1

	# (b) A live outer runner after all 800 polls is never KILLed or waited.
	# PID/nonce/role/log/handoff/ledger/identity remain available for recovery.
	setup_consumer_cleanup_mock 0 800 0 1
	retain_consumer_cleanup_mock_evidence
	timeout_pid="$managed_child_pid"
	timeout_generation="$managed_child_generation"
	timeout_nonce="$managed_wait_nonce"
	timeout_role="$managed_wait_role"
	timeout_log="$managed_child_log"
	timeout_handoff="$managed_handoff_root"
	if terminate_managed_child; then
		echo "consumer cleanup accepted an outer-runner timeout" >&2
		exit 1
	else
		timeout_status=$?
	fi
	[[ "$timeout_status" == "125" \
		&& "$managed_cleanup_fixture_poll_count" == "800" \
		&& "$managed_cleanup_fixture_observation_count" == "801" \
		&& "$managed_outer_term_signal_count" == "1" \
		&& "$managed_outer_cleanup_wait_exhausted" == "1" \
		&& "$managed_wait_state" == "none" \
		&& "$managed_cleanup_required" == "1" \
		&& "$managed_keep_state" == "1" \
		&& "$managed_cleanup_recovery_reason" == "outer-runner-cleanup-timeout" \
		&& "$managed_child_pid" == "$timeout_pid" \
		&& "$managed_child_generation" == "$timeout_generation" \
		&& "$managed_wait_nonce" == "$timeout_nonce" \
		&& "$managed_wait_role" == "$timeout_role" \
		&& "$managed_child_log" == "$timeout_log" \
		&& "$managed_handoff_root" == "$timeout_handoff" \
		&& "${managed_spawn_ledger_pids[0]}" == "$timeout_pid" \
		&& "${managed_spawn_ledger_wait_nonces[0]}" == "$timeout_nonce" ]] || exit 1
	timeout_poll_count="$managed_cleanup_fixture_poll_count"
	timeout_observation_count="$managed_cleanup_fixture_observation_count"
	if terminate_managed_child; then
		echo "consumer cleanup retried an exhausted outer-runner timeout" >&2
		exit 1
	else
		timeout_repeat_status=$?
	fi
	[[ "$timeout_repeat_status" == "125" \
		&& "$managed_cleanup_fixture_poll_count" == "$timeout_poll_count" \
		&& "$managed_cleanup_fixture_observation_count" == "$timeout_observation_count" \
		&& "$managed_outer_term_signal_count" == "1" ]] || exit 1

	# (c) Even after direct-child reap and fresh absence, one verified residual
	# actor (tree state 0) is observation-only and forces retained rc125.
	setup_consumer_cleanup_mock 1 0 1 0
	retain_consumer_cleanup_mock_evidence
	residual_pid="$managed_child_pid"
	residual_nonce="$managed_wait_nonce"
	residual_log="$managed_child_log"
	residual_handoff="$managed_handoff_root"
	if terminate_managed_child; then
		echo "consumer cleanup accepted a residual handoff actor" >&2
		exit 1
	else
		residual_status=$?
	fi
	[[ "$residual_status" == "125" \
		&& "$managed_outer_term_signal_count" == "0" \
		&& "$managed_wait_state" == "complete" \
		&& "$managed_cleanup_fixture_late_scan_count" == "1" \
		&& "$managed_cleanup_fixture_tree_scan_count" == "1" \
		&& "$managed_cleanup_required" == "1" \
		&& "$managed_keep_state" == "1" \
		&& "$managed_cleanup_recovery_reason" == "residual-runner-owned-actor" \
		&& "$managed_child_pid" == "$residual_pid" \
		&& "$managed_wait_nonce" == "$residual_nonce" \
		&& "$managed_child_log" == "$residual_log" \
		&& "$managed_handoff_root" == "$residual_handoff" \
		&& "${managed_spawn_ledger_pids[0]}" == "$residual_pid" ]] || exit 1

	# (c2) An unresolved fresh tree state is equally observation-only.
	setup_consumer_cleanup_mock 1 0 1 2
	retain_consumer_cleanup_mock_evidence
	unknown_pid="$managed_child_pid"
	unknown_nonce="$managed_wait_nonce"
	unknown_log="$managed_child_log"
	unknown_handoff="$managed_handoff_root"
	if terminate_managed_child; then
		echo "consumer cleanup accepted an unresolved residual actor" >&2
		exit 1
	else
		unknown_status=$?
	fi
	[[ "$unknown_status" == "125" \
		&& "$managed_outer_term_signal_count" == "0" \
		&& "$managed_wait_state" == "complete" \
		&& "$managed_cleanup_fixture_late_scan_count" == "1" \
		&& "$managed_cleanup_fixture_tree_scan_count" == "1" \
		&& "$managed_cleanup_required" == "1" \
		&& "$managed_keep_state" == "1" \
		&& "$managed_cleanup_recovery_reason" == "residual-actor-identity-unverified" \
		&& "$managed_child_pid" == "$unknown_pid" \
		&& "$managed_wait_nonce" == "$unknown_nonce" \
		&& "$managed_child_log" == "$unknown_log" \
		&& "$managed_handoff_root" == "$unknown_handoff" \
		&& "${managed_spawn_ledger_pids[0]}" == "$unknown_pid" ]] || exit 1

	# (d) Pure source/state proof: pending cleanup failure crosses the barrier,
	# takes a literal retained rc125, and cannot reach any artifact cleanup.
	early_cleanup_source="$(declare -f early_cleanup_persist)" || exit 125
	early_cleanup_source_state=0
	early_cleanup_artifact_mask=0
	while IFS= read -r early_cleanup_line; do
		early_cleanup_trimmed="${early_cleanup_line#"${early_cleanup_line%%[![:space:]]*}"}"
		case "$early_cleanup_source_state" in
			0)
				[[ "$early_cleanup_trimmed" == "if ! cleanup_pending_managed_child; then" ]] \
					&& early_cleanup_source_state=1
				;;
			1)
				[[ "$early_cleanup_trimmed" == \
					"if ! title_exterior_cleanup_barrier_marker_authority; then" ]] \
					&& early_cleanup_source_state=2
				;;
			2)
				[[ "$early_cleanup_trimmed" == \
					'if [[ "$pending_cleanup_failed" == "1" ]]; then' ]] \
					&& early_cleanup_source_state=3
				;;
			3)
				[[ "$early_cleanup_trimmed" == "exit 125" \
					|| "$early_cleanup_trimmed" == "exit 125;" ]] \
					&& early_cleanup_source_state=4
				;;
		esac
		if [[ "$early_cleanup_source_state" -lt 4 \
			&& ( "$early_cleanup_trimmed" == *"remove_owned_cleanup_file_exact"* \
				|| "$early_cleanup_trimmed" == *"retire_owned_tree_exact"* ) ]]; then
			echo "early cleanup can mutate artifacts before retained rc125" >&2
			exit 1
		fi
		if [[ "$early_cleanup_source_state" == "4" ]]; then
			[[ "$early_cleanup_trimmed" == *'$managed_child_log'* ]] \
				&& early_cleanup_artifact_mask=$((early_cleanup_artifact_mask | 1))
			[[ "$early_cleanup_trimmed" == *'$managed_handoff_root'* ]] \
				&& early_cleanup_artifact_mask=$((early_cleanup_artifact_mask | 2))
			[[ "$early_cleanup_trimmed" == *'$boot_output'* ]] \
				&& early_cleanup_artifact_mask=$((early_cleanup_artifact_mask | 4))
			[[ "$early_cleanup_trimmed" == *'$boot_log'* ]] \
				&& early_cleanup_artifact_mask=$((early_cleanup_artifact_mask | 8))
			[[ "$early_cleanup_trimmed" == *'$boot_home'* ]] \
				&& early_cleanup_artifact_mask=$((early_cleanup_artifact_mask | 16))
			[[ "$early_cleanup_trimmed" == *'$focus_root'* ]] \
				&& early_cleanup_artifact_mask=$((early_cleanup_artifact_mask | 32))
		fi
	done <<<"$early_cleanup_source"
	[[ "$early_cleanup_source_state" == "4" \
		&& "$early_cleanup_artifact_mask" == "63" ]] || exit 1

	# The pure fixture clock remains independent of SECONDS, while production
	# source must carry both the 800-poll and persistent 40-second gates.
	wait_cleanup_source="$(declare -f wait_for_outer_runner_cleanup)" || exit 125
	[[ "$wait_cleanup_source" == *'PERSIST_RUNNER_CLEANUP_WAIT_ATTEMPTS'* \
		&& "$wait_cleanup_source" == *'managed_outer_cleanup_deadline_seconds'* \
		&& "$wait_cleanup_source" == *'PERSIST_RUNNER_CLEANUP_WALL_SECONDS'* \
		&& "$wait_cleanup_source" == *'$SECONDS'* \
		&& "$wait_cleanup_source" == *'managed_cleanup_fixture_mode'* ]] || exit 1

	# All process-table subprocesses have an explicit finite timeout, and all
	# timeout exceptions map the collection to rc125.
	process_collection_source="$(declare -f capture_process_collection)" || exit 125
	ps_timeout_argument='timeout=1.0,'
	ps_timeout_exception='subprocess.TimeoutExpired'
	ps_timeout_argument_count=0
	ps_timeout_exception_count=0
	while [[ "$process_collection_source" == *"$ps_timeout_argument"* ]]; do
		process_collection_source="${process_collection_source#*"$ps_timeout_argument"}"
		ps_timeout_argument_count=$((ps_timeout_argument_count + 1))
	done
	process_collection_source="$(declare -f capture_process_collection)" || exit 125
	while [[ "$process_collection_source" == *"$ps_timeout_exception"* ]]; do
		process_collection_source="${process_collection_source#*"$ps_timeout_exception"}"
		ps_timeout_exception_count=$((ps_timeout_exception_count + 1))
	done
	[[ "$ps_timeout_argument_count" == "3" \
		&& "$ps_timeout_exception_count" == "3" ]] || exit 1

	# (e) Exact source allowlist for every raw HUP/INT/TERM/KILL statement.
	# The only fixture raw-signal permission is the explicit narrow marker.
	signal_command=kill
	expected_outer_term='if '"$signal_command"' -TERM "$managed_child_pid" 2>/dev/null; then'
	expected_self_hup='129) '"$signal_command"' -HUP "$$" ;;'
	expected_self_int='130) '"$signal_command"' -INT "$$" ;;'
	expected_self_term='143) '"$signal_command"' -TERM "$$" ;;'
	expected_fixture_kill="$signal_command"' -KILL "$pid" 2>/dev/null || return 125'
	python_signal_module=os
	python_signal_method=kill
	expected_fixture_python_term="$python_signal_module.$python_signal_method"'(os.getppid(), signal.SIGTERM)'
	fixture_kill_helper="fixture_""kill_pid"
	fixture_cleanup_helper="cleanup_fixture_""owned_spawn"
	removed_descendant_helper="kill_verified_""managed_processes"
	production_outer_term_lines=0
	control_plane_self_signal_lines=0
	fixture_raw_kill_lines=0
	fixture_python_term_lines=0
	fixture_raw_signal_region=0
	fixture_raw_signal_begin_count=0
	fixture_raw_signal_end_count=0
	production_cleanup_function=""
	descendant_signal_helper_found=0
	while IFS= read -r production_cleanup_line; do
		production_cleanup_trimmed="${production_cleanup_line#"${production_cleanup_line%%[![:space:]]*}"}"
		case "$production_cleanup_trimmed" in
			"# CONSUMER_RAW_SIGNAL_FIXTURE_BEGIN")
				[[ "$fixture_raw_signal_region" == "0" ]] || exit 1
				fixture_raw_signal_region=1
				fixture_raw_signal_begin_count=$((fixture_raw_signal_begin_count + 1))
				continue
				;;
			"# CONSUMER_RAW_SIGNAL_FIXTURE_END")
				[[ "$fixture_raw_signal_region" == "1" ]] || exit 1
				fixture_raw_signal_region=0
				fixture_raw_signal_end_count=$((fixture_raw_signal_end_count + 1))
				continue
				;;
		esac
		if [[ "$production_cleanup_line" == "}" ]]; then
			production_cleanup_function=""
			continue
		fi
		if [[ "$production_cleanup_line" =~ ^([A-Za-z_][A-Za-z0-9_]*)[(][)][[:space:]]*[{] ]]; then
			production_cleanup_function="${BASH_REMATCH[1]}"
			[[ "$production_cleanup_function" != "$removed_descendant_helper" ]] \
				|| descendant_signal_helper_found=1
		fi
		case "$production_cleanup_function" in
			early_cleanup_persist|cleanup_pending_managed_child|\
			signal_outer_runner_term_once|wait_for_outer_runner_cleanup|\
			terminate_managed_child|run_managed|cleanup_persist_qa|persist_signal)
				if [[ "$production_cleanup_line" == *"$fixture_kill_helper"* \
					|| "$production_cleanup_line" == *"$fixture_cleanup_helper"* \
					|| "$production_cleanup_line" == *"$removed_descendant_helper"* ]]; then
					echo "fixture/descendant signal helper reached production cleanup source" >&2
					exit 1
				fi
				;;
		esac
		raw_signal_kind=""
		if [[ "$production_cleanup_line" =~ (^|[[:space:]])kill[[:space:]]+-(HUP|INT|TERM|KILL)([[:space:]]|$) ]]; then
			raw_signal_kind=shell
		elif [[ "$production_cleanup_line" =~ os[.]kill[(].*signal[.]SIG(HUP|INT|TERM|KILL)[)] ]]; then
			raw_signal_kind=python
		else
			continue
		fi
		if [[ "$raw_signal_kind" == "python" ]]; then
			[[ "$fixture_raw_signal_region" == "1" \
				&& "$production_cleanup_trimmed" == "$expected_fixture_python_term" ]] || {
				echo "Python fixture raw signal escaped its exact marked statement" >&2
				exit 1
			}
			fixture_python_term_lines=$((fixture_python_term_lines + 1))
			continue
		fi
		case "$production_cleanup_function" in
			signal_outer_runner_term_once)
				[[ "$fixture_raw_signal_region" == "0" \
					&& "$production_cleanup_trimmed" == "$expected_outer_term" ]] || {
					echo "outer TERM source is not the exact approved statement" >&2
					exit 1
				}
				production_outer_term_lines=$((production_outer_term_lines + 1))
				;;
			deliver_owned_tree_registration_signal)
				[[ "$fixture_raw_signal_region" == "0" ]] || exit 1
				case "$production_cleanup_trimmed" in
					"$expected_self_hup"|"$expected_self_int"|"$expected_self_term")
						control_plane_self_signal_lines=$((control_plane_self_signal_lines + 1))
						;;
					*)
						echo "control-plane signal is not exact self re-delivery" >&2
						exit 1
						;;
				esac
				;;
			fixture_kill_pid)
				[[ "$fixture_raw_signal_region" == "1" \
					&& "$production_cleanup_trimmed" == "$expected_fixture_kill" ]] || {
					echo "fixture raw signal escaped its exact marked helper" >&2
					exit 1
				}
				fixture_raw_kill_lines=$((fixture_raw_kill_lines + 1))
				;;
			*)
				echo "raw signal outside exact source allowlist: $production_cleanup_function" >&2
				exit 1
				;;
		esac
	done < "${BASH_SOURCE[0]}"
	[[ "$production_outer_term_lines" == "1" \
		&& "$control_plane_self_signal_lines" == "3" \
		&& "$fixture_raw_kill_lines" == "1" \
		&& "$fixture_python_term_lines" == "1" \
		&& "$fixture_raw_signal_region" == "0" \
		&& "$fixture_raw_signal_begin_count" == "2" \
		&& "$fixture_raw_signal_end_count" == "2" \
		&& "$descendant_signal_helper_found" == "0" ]] || exit 1
	echo "title_exterior_visual_qa_persist: consumer cleanup authority static fixtures pass"
	exit 0
fi

if [[ "${1:-}" == "--late-descendant-focus" && "$#" -eq 1 ]]; then
	# Narrow test-only selector. It never enters evidence publish and uses only
	# its own /private/tmp sandbox to exercise owned ancestry, live same-PGID
	# unverified failure, and an already-gone process.
	if ! create_registered_owned_tree \
			focus_root \
			focus_root_authority \
			/private/tmp/tsuri_title_persist_late_focus.XXXXXX; then
		echo "late-descendant focus root authority could not be retained" >&2
		exit 125
	fi
	trap 'early_cleanup_persist "$?"' EXIT
	focus_root_record="${TSURI_TITLE_EXTERIOR_FOCUS_ROOT_RECORD:-}"
	[[ -n "$focus_root_record" && -f "$focus_root_record" && ! -L "$focus_root_record" ]] || {
		echo "late-descendant focus requires an owned regular root record" >&2
		exit 125
	}
	focus_record_parent="$(cd "${focus_root_record%/*}" 2>/dev/null && pwd -P)"
	focus_record_base="${focus_root_record##*/}"
	[[ "$focus_record_parent" == "/private/tmp" \
		&& "$focus_record_base" =~ ^tsuri_title_[A-Za-z0-9._-]+$ \
		&& "$(run_without_owned_tree_authority stat -f '%Su' "$focus_root_record" 2>/dev/null || true)" \
			== "$(run_without_owned_tree_authority id -un)" ]] || {
		echo "late-descendant focus root record is not an owned /private/tmp regular file" >&2
		exit 125
	}
	focus_record_inode="$(run_without_owned_tree_authority stat -f '%d:%i' "$focus_root_record")"
	run_without_owned_tree_authority \
		python3 - "$focus_root_record" "$focus_record_inode" "$focus_root" <<'PY'
import os
import stat
import sys

path, expected_inode, root = sys.argv[1:]
expected_identity = tuple(int(value) for value in expected_inode.split(":"))
flags = (
    os.O_WRONLY
    | getattr(os, "O_NOFOLLOW", 0)
    | getattr(os, "O_NONBLOCK", 0)
    | getattr(os, "O_CLOEXEC", 0)
)
fd = os.open(path, flags)
try:
    current = os.fstat(fd)
    path_current = os.stat(path, follow_symlinks=False)
    if (
        not stat.S_ISREG(current.st_mode)
        or current.st_uid != os.getuid()
        or current.st_nlink != 1
        or path_current.st_nlink != 1
        or (current.st_dev, current.st_ino) != expected_identity
        or (current.st_dev, current.st_ino)
        != (path_current.st_dev, path_current.st_ino)
    ):
        raise SystemExit("focus root record identity changed")
    os.ftruncate(fd, 0)
    os.write(fd, (root + "\n").encode())
    os.fsync(fd)
    path_after = os.stat(path, follow_symlinks=False)
    if (current.st_dev, current.st_ino) != (path_after.st_dev, path_after.st_ino):
        raise SystemExit("focus root record identity changed after write")
finally:
    os.close(fd)
PY
		focus_pids=()
		focus_starts=()
		focus_generations=()
		focus_groups=()
		focus_sids=()
		focus_parents=()
		focus_commands=()
		focus_roles=()
		focus_direct=()
		focus_register_owned() {
			local pid="$1" role="${2:-}" direct="${3:-0}"
			if [[ "$direct" == "1" ]]; then
				load_spawn_ledger_identity "$pid" "$role" || return 125
			else
				read_process_identity "$pid" || return 125
			fi
			focus_pids+=("$pid")
			focus_starts+=("$managed_record_start")
			focus_generations+=("$managed_record_generation")
			focus_groups+=("$managed_record_pgid")
			focus_sids+=("$managed_record_sid")
			focus_parents+=("$managed_record_ppid")
			focus_commands+=("$managed_record_command")
			focus_roles+=("$role")
			focus_direct+=("$direct")
		}
		focus_cleanup() {
			local saved="${1:-$?}" pid index
			trap - EXIT HUP INT TERM
			for index in "${!focus_pids[@]}"; do
				pid="${focus_pids[$index]}"
				if [[ "${focus_direct[$index]}" == "1" ]]; then
					cleanup_fixture_owned_spawn \
						"$pid" "${focus_roles[$index]}" "${focus_generations[$index]}" || saved=125
					continue
				fi
				capture_process_collection || { saved=125; continue; }
				if load_process_record_from_collection "$pid"; then
					if [[ "$managed_record_generation" != "${focus_generations[$index]}" \
						|| "$managed_record_start" != "${focus_starts[$index]}" \
						|| "$managed_record_pgid" != "${focus_groups[$index]}" \
						|| "$managed_record_sid" != "${focus_sids[$index]}" \
						|| "$managed_record_ppid" != "${focus_parents[$index]}" \
						|| "$managed_record_command" != "${focus_commands[$index]}" ]]; then
						echo "focused cleanup refused PID reuse signal: $pid" >&2
						saved=125
						continue
					fi
					[[ "$managed_record_state" == Z* ]] || fixture_kill_pid "$pid" || saved=125
				fi
			done
		if [[ "$saved" == "0" ]]; then
			retire_owned_tree_exact "$focus_root" "$focus_root_authority" || saved=125
		else
			echo "focused cleanup retained sandbox for diagnosis: $focus_root" >&2
		fi
		exit "$saved"
	}
		focus_fixture_signal() {
			case "$1" in HUP) managed_signal_pending=129;; INT) managed_signal_pending=130;; TERM) managed_signal_pending=143;; *) managed_signal_pending=125;; esac
			[[ "$managed_spawn_in_progress" == "1" ]] && return 0
			focus_cleanup "$managed_signal_pending"
		}
		focus_deliver_deferred_signal() {
			[[ "$managed_signal_pending" == "0" ]] || focus_cleanup "$managed_signal_pending"
		}
		trap 'focus_fixture_signal HUP' HUP
		trap 'focus_fixture_signal INT' INT
		trap 'focus_fixture_signal TERM' TERM
		trap focus_cleanup EXIT
		printf 'focus-root=%s\n' "$focus_root"
		focus_kill_owned() {
			cleanup_fixture_owned_spawn "$1" "$2" "$3"
		}
	focus_kill_saved_snapshot() {
		local index="$1" pid="${managed_snapshot_pids[$1]}"
		snapshot_process_identity_is_owned "$index" || return 1
		fixture_kill_pid "$pid" || true
		for ((_focus_kill_wait = 1; _focus_kill_wait <= 100; _focus_kill_wait++)); do
			kill -0 "$pid" 2>/dev/null || return 0
			run_without_owned_tree_authority sleep 0.01
		done
		return 1
	}
		focus_script_content="$(cat <<'PY'
import os, sys, time
def write_new(path, value):
    flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_CLOEXEC", 0)
    fd = os.open(path, flags, 0o600)
    try:
        os.write(fd, value.encode("ascii"))
        os.fsync(fd)
    finally:
        os.close(fd)
os.setpgid(0, os.getpid())
child = os.fork()
if child == 0:
    write_new(sys.argv[1], str(os.getpid()))
    time.sleep(30)
else:
    write_new(sys.argv[1] + ".parent", str(os.getpid()))
    time.sleep(30)
PY
		)"
		create_owned_fixture_file \
			"$focus_root/owned_tree.py" "$focus_script_content" || exit 125
		focus_script_content="$(cat <<'PY'
import os, sys, time
os.setpgid(0, os.getpid())
flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_CLOEXEC", 0)
fd = os.open(sys.argv[1], flags, 0o600)
try:
    os.write(fd, str(os.getpid()).encode("ascii"))
    os.fsync(fd)
finally:
    os.close(fd)
time.sleep(float(sys.argv[2]) if len(sys.argv) > 2 else 30)
PY
		)"
		create_owned_fixture_file \
			"$focus_root/group_leader.py" "$focus_script_content" || exit 125
		focus_script_content="$(cat <<'PY'
import os, sys, time
os.setpgid(0, int(sys.argv[1]))
time.sleep(30)
PY
		)"
		create_owned_fixture_file \
			"$focus_root/group_sibling.py" "$focus_script_content" || exit 125

		# (a) Saved parent/child ancestry is collected and safely reaped.
		owned_parent_role="focus-owned-parent"
		begin_signal_critical_spawn || exit 125
			(
				close_owned_tree_authority_fds_for_child || exit 125
				exec python3 "$focus_root/owned_tree.py" "$focus_root/owned_child.pid"
			) &
			owned_parent=$!
			publish_signal_critical_spawn "$owned_parent" "$owned_parent_role" || exit 125
			focus_deliver_deferred_signal
			focus_register_owned "$owned_parent" "$owned_parent_role" 1 || exit 125
			owned_parent_generation="$managed_record_generation"
		for ((_focus_wait = 1; _focus_wait <= 100; _focus_wait++)); do
			[[ -s "$focus_root/owned_child.pid" ]] && break
			run_without_owned_tree_authority sleep 0.01
		done
		owned_child="$(<"$focus_root/owned_child.pid")"
		focus_register_owned "$owned_child" "" 0 || exit 125
		owned_child_generation="$managed_record_generation"
		managed_child_pid="$owned_parent"
		load_spawn_ledger_identity "$owned_parent" "$owned_parent_role" || exit 125
		managed_child_start="$managed_record_start"
		managed_child_generation="$managed_record_generation"
		managed_child_parent="$managed_record_ppid"
		managed_child_group="$managed_record_pgid"
		managed_child_sid="$managed_record_sid"
		managed_child_command="$managed_record_command"
		collect_managed_descendants || exit 125
	[[ "${#managed_snapshot_pids[@]}" -ge 2 ]] || { echo "focused owned ancestry was not collected" >&2; exit 1; }
		owned_child_index="$(snapshot_index_for_pid \
			"$owned_child" "$owned_child_generation")" || { echo "focused owned child was not snapshotted" >&2; exit 125; }
		focus_kill_owned \
			"$owned_parent" "$owned_parent_role" "$owned_parent_generation" || { echo "focused owned parent identity changed" >&2; exit 1; }
		for ((_focus_wait = 1; _focus_wait <= 100; _focus_wait++)); do
			capture_process_collection || exit 125
			if load_process_record_from_collection "$owned_child" && [[ "$managed_record_ppid" == "1" ]]; then
				break
			fi
			run_without_owned_tree_authority sleep 0.01
		done
		load_process_record_from_collection "$owned_child" || exit 125
		[[ "$managed_record_ppid" == "1" ]] || { echo "focused owned child did not reparent" >&2; exit 1; }
	set +e
	collect_managed_late_descendants
	late_reparent_status=$?
	set -e
	[[ "$late_reparent_status" == "0" ]] || { echo "focused registered reparented child became unverified" >&2; exit 1; }
	snapshot_process_identity_is_owned "$owned_child_index" || { echo "focused registered reparented child lost saved identity proof" >&2; exit 1; }
	focus_kill_saved_snapshot "$owned_child_index" || { echo "focused owned descendant identity-safe reap failed" >&2; exit 1; }
	clear_managed_child_state
		focus_pids=()
		focus_starts=()
		focus_generations=()
		focus_groups=()
		focus_sids=()
		focus_parents=()
		focus_commands=()
		focus_roles=()
		focus_direct=()

		# (b) A live sibling in the permitted command PGID is not owned. It must
		# remain alive and un-signaled while cleanup becomes rc125/fail-closed.
		group_leader_role="focus-group-leader"
		begin_signal_critical_spawn || exit 125
		(
			close_owned_tree_authority_fds_for_child || exit 125
			exec python3 "$focus_root/group_leader.py" "$focus_root/group_ready"
		) &
		group_leader_pid=$!
		if ! register_pending_spawn_pid "$group_leader_pid" "$group_leader_role" \
			|| ! capture_pending_managed_identity "$group_leader_pid" "$group_leader_role" \
			|| ! promote_pending_managed_identity "$group_leader_role"; then
			finish_signal_critical_spawn
			exit 125
			fi
			finish_signal_critical_spawn
			focus_deliver_deferred_signal
		focus_register_owned "$managed_child_pid" "$group_leader_role" 1 || exit 125
		group_leader_generation="$managed_record_generation"
		for ((_focus_wait = 1; _focus_wait <= 100; _focus_wait++)); do
			[[ -s "$focus_root/group_ready" ]] && break
			run_without_owned_tree_authority sleep 0.01
		done
		sibling_role="focus-group-sibling"
		begin_signal_critical_spawn || exit 125
		(
			close_owned_tree_authority_fds_for_child || exit 125
			exec python3 "$focus_root/group_sibling.py" "$managed_child_group"
		) &
			sibling_pid=$!
			publish_signal_critical_spawn "$sibling_pid" "$sibling_role" || exit 125
			focus_deliver_deferred_signal
		focus_register_owned "$sibling_pid" "$sibling_role" 1 || exit 125
		sibling_generation="$managed_record_generation"
		load_spawn_ledger_identity "$sibling_pid" "$sibling_role" || exit 125
		sibling_start="$managed_record_start"
		sibling_parent="$managed_record_ppid"
		sibling_group="$managed_record_pgid"
		sibling_command="$managed_record_command"
	set +e
	collect_managed_late_descendants
	late_status=$?
	set -e
	[[ "$late_status" == "2" && "$managed_late_unverified" == "1" ]] || { echo "focused same-PGID unverified process was not fail-closed" >&2; exit 1; }
	[[ "${#managed_snapshot_pids[@]}" == "1" && "${managed_snapshot_pids[0]}" == "$managed_child_pid" ]] || { echo "focused unverified process entered registry" >&2; exit 1; }
	kill -0 "$sibling_pid" 2>/dev/null || { echo "focused sibling vanished before no-signal check" >&2; exit 1; }
	set +e
	terminate_managed_child
	terminate_status=$?
	set -e
	echo "focused unverified cleanup rc=$terminate_status"
	[[ "$terminate_status" != "0" ]] || { echo "focused unverified cleanup unexpectedly succeeded" >&2; exit 1; }
	kill -0 "$sibling_pid" 2>/dev/null || { echo "focused unverified sibling was signaled" >&2; exit 1; }
		focus_kill_owned \
			"$managed_child_pid" "$group_leader_role" "$group_leader_generation" || { echo "focused managed leader identity changed" >&2; exit 1; }
		focus_kill_owned \
			"$sibling_pid" "$sibling_role" "$sibling_generation" || { echo "focused sibling identity changed" >&2; exit 1; }
	clear_managed_child_state
		focus_pids=()
		focus_starts=()
		focus_generations=()
		focus_groups=()
		focus_sids=()
		focus_parents=()
		focus_commands=()
		focus_roles=()
		focus_direct=()

		# (c) A saved process group with no live members is success, not unverified.
		gone_role="focus-gone-leader"
		begin_signal_critical_spawn || exit 125
		(
			close_owned_tree_authority_fds_for_child || exit 125
			exec python3 "$focus_root/group_leader.py" "$focus_root/gone_ready" 0.05
		) &
			gone_pid=$!
			publish_signal_critical_spawn "$gone_pid" "$gone_role" || exit 125
			focus_deliver_deferred_signal
		focus_register_owned "$gone_pid" "$gone_role" 1 || exit 125
		for ((_focus_wait = 1; _focus_wait <= 100; _focus_wait++)); do
			[[ -s "$focus_root/gone_ready" ]] && break
			run_without_owned_tree_authority sleep 0.01
		done
		managed_child_pid="$gone_pid"
		load_spawn_ledger_identity "$gone_pid" "$gone_role" || exit 125
		managed_child_start="$managed_record_start"
		managed_child_generation="$managed_record_generation"
		managed_child_parent="$managed_record_ppid"
		managed_child_group="$managed_record_pgid"
		managed_child_sid="$managed_record_sid"
		managed_child_command="$managed_record_command"
		wait_owned_child_once \
			"$gone_pid" "$gone_role" "$managed_child_generation" >/dev/null 2>&1
	set +e
	collect_managed_late_descendants
	gone_status=$?
	set -e
	[[ "$gone_status" == "0" && "$managed_late_unverified" == "0" ]] || { echo "focused gone process was misclassified" >&2; exit 1; }
		focus_pids=()
		focus_starts=()
		focus_generations=()
		focus_groups=()
		focus_sids=()
		focus_parents=()
		focus_commands=()
		focus_roles=()
		focus_direct=()
	echo "title_exterior_visual_qa_persist: focused late-descendant tri-state pass"
	exit 0
fi

if [[ "${1:-}" == "--pid-reuse-negative" ]]; then
	reuse_test_dir="${TSURI_TITLE_EXTERIOR_PID_REUSE_TEST_DIR:-$(mktemp -d /private/tmp/tsuri_title_persist_pid_reuse_run.XXXXXX)}"
	validate_owned_fixture_root "$reuse_test_dir" || {
		echo "PID reuse fixture test directory must be an owned physical /private/tmp/tsuri_* root: $reuse_test_dir" >&2
		exit 125
	}
	reuse_marker="$(mktemp "$reuse_test_dir/tsuri_title_persist_pid_reuse_marker.XXXXXX")"
	reuse_pid_file="$(mktemp "$reuse_test_dir/tsuri_title_persist_pid_reuse_pid.XXXXXX")"
	reuse_script="$(mktemp "$reuse_test_dir/tsuri_title_persist_pid_reuse_script.XXXXXX")"
	capture_owned_cleanup_file_identity "$reuse_marker" reuse_marker_identity || exit 125
	capture_owned_cleanup_file_identity "$reuse_pid_file" reuse_pid_file_identity || exit 125
	capture_owned_cleanup_file_identity "$reuse_script" reuse_script_identity || exit 125
	reuse_test_dir_canonical="$(cd "$reuse_test_dir" && pwd -P)"
	reuse_identity_ready="$reuse_test_dir_canonical/.${reuse_script##*/}.identity_ready"
	reuse_identity_ready_created=0
	reuse_identity_ready_inode=""
	reuse_identity_ready_owner=""
	reuse_identity_ready_identity=""
	reuse_identity_ready_pending=""
	reuse_python_executable="$(python3 -c 'import sys; print(sys.executable)')"
	[[ -x "$reuse_python_executable" ]] || {
		echo "PID reuse fixture Python executable is unavailable" >&2
		exit 125
	}
	reuse_child_pid=""
	reuse_child_start=""
	reuse_child_generation=""
	reuse_child_command=""
	reuse_child_group=""
		reuse_child_parent=""
		reuse_child_sid=""
		reuse_child_role="pid-reuse-fixture"
	reuse_previous_identity=""
	reuse_identity_tuple=""
	reuse_early_term="${TSURI_TITLE_EXTERIOR_PID_REUSE_EARLY_TERM:-0}"
	if [[ "${TSURI_TITLE_EXTERIOR_PID_REUSE_PREEXISTING_GATE:-0}" == "regular" ]]; then
		create_owned_fixture_file "$reuse_identity_ready" 'preexisting gate fixture'
	elif [[ "${TSURI_TITLE_EXTERIOR_PID_REUSE_PREEXISTING_GATE:-0}" == "symlink" ]]; then
		reuse_gate_target="$reuse_test_dir_canonical/preexisting_gate_target"
		create_owned_fixture_file "$reuse_gate_target" 'preexisting gate target'
		ln -s "$reuse_gate_target" "$reuse_identity_ready"
	fi
		reuse_script_content="$(cat <<'PY'
import os
import signal
import stat
import sys
import time

marker_path = sys.argv[1]
identity_ready_path = sys.argv[3]
early_term = sys.argv[4] == "1"
expected_marker = tuple(int(value) for value in sys.argv[5].split(":"))
marker_flags = (
    os.O_WRONLY
    | os.O_APPEND
    | getattr(os, "O_NOFOLLOW", 0)
    | getattr(os, "O_NONBLOCK", 0)
    | getattr(os, "O_CLOEXEC", 0)
)
marker_fd = os.open(marker_path, marker_flags)
marker_value = os.fstat(marker_fd)
marker_current = os.stat(marker_path, follow_symlinks=False)
if (
    not stat.S_ISREG(marker_value.st_mode)
    or marker_value.st_uid != os.getuid()
    or marker_value.st_nlink != 1
    or marker_current.st_nlink != 1
    or (marker_value.st_dev, marker_value.st_ino) != expected_marker
    or (marker_value.st_dev, marker_value.st_ino)
    != (marker_current.st_dev, marker_current.st_ino)
):
    raise SystemExit(125)
signal.signal(signal.SIGTERM, signal.SIG_IGN)
signal.signal(signal.SIGINT, signal.SIG_IGN)
if early_term:
	# Exercise the PID-file-before-write window only after the parent has
	# atomically published its generation authority and diagnostic tuple.
	while not identity_ready_path.exists():
		time.sleep(0.01)
# CONSUMER_RAW_SIGNAL_FIXTURE_BEGIN
	os.kill(os.getppid(), signal.SIGTERM)
# CONSUMER_RAW_SIGNAL_FIXTURE_END
	time.sleep(0.2)
while True:
	os.write(marker_fd, b"marker")
	os.fsync(marker_fd)
	time.sleep(0.05)
PY
		)"
		write_owned_fixture_file \
			"$reuse_script" "$reuse_script_content" "${reuse_script_identity%:*}" || exit 125
		cleanup_pid_reuse_fixture() {
			local exit_status="$?"
			local cleanup_failed=0 ledger_index
			trap - EXIT
			trap '' INT TERM
			set +e
			if [[ -n "$reuse_child_pid" ]]; then
				if ledger_index="$(spawn_ledger_index_for \
						"$reuse_child_pid" "$reuse_child_role" "$reuse_child_generation")" \
					&& [[ "${managed_spawn_ledger_states[$ledger_index]}" == "promoted" ]]; then
					cleanup_fixture_owned_spawn \
						"$reuse_child_pid" "$reuse_child_role" "$reuse_child_generation" || cleanup_failed=1
				elif [[ "$managed_pending_child_pid" == "$reuse_child_pid" ]]; then
					cleanup_pending_managed_child || cleanup_failed=1
				else
					echo "PID reuse fixture could not verify the direct child identity; preserving test files" >&2
					cleanup_failed=1
				fi
		fi
			if [[ "$cleanup_failed" == "0" ]]; then
				for reuse_tmp in "$reuse_marker" "$reuse_pid_file" "$reuse_script"; do
					case "$reuse_tmp" in
						"$reuse_marker") reuse_tmp_identity="$reuse_marker_identity" ;;
						"$reuse_pid_file") reuse_tmp_identity="$reuse_pid_file_identity" ;;
						"$reuse_script") reuse_tmp_identity="$reuse_script_identity" ;;
						*) reuse_tmp_identity="" ;;
					esac
					if [[ "$reuse_tmp" != "$reuse_identity_ready" && ( -e "$reuse_tmp" || -L "$reuse_tmp" ) ]]; then
						remove_owned_cleanup_file_exact "$reuse_tmp" "$reuse_tmp_identity" || cleanup_failed=1
					fi
				 done
				for reuse_gate in "$reuse_identity_ready" "$reuse_identity_ready_pending"; do
					if [[ "$reuse_identity_ready_created" == "1" && -n "$reuse_gate" && ( -e "$reuse_gate" || -L "$reuse_gate" ) ]]; then
						remove_owned_cleanup_file_exact \
							"$reuse_gate" "$reuse_identity_ready_identity" || cleanup_failed=1
					fi
				done
		else
			exit_status=125
		fi
		trap - INT TERM
		exit "$exit_status"
		}
		trap cleanup_pid_reuse_fixture EXIT
			reuse_fixture_signal() {
				case "$1" in HUP) managed_signal_pending=129;; INT) managed_signal_pending=130;; TERM) managed_signal_pending=143;; *) managed_signal_pending=125;; esac
				[[ "$managed_spawn_in_progress" == "1" ]] && return 0
				exit "$managed_signal_pending"
			}
			trap 'reuse_fixture_signal HUP' HUP
			trap 'reuse_fixture_signal INT' INT
		trap 'reuse_fixture_signal TERM' TERM
	if [[ "$reuse_early_term" == "1" && ( -e "$reuse_identity_ready" || -L "$reuse_identity_ready" ) ]]; then
		echo "PID reuse identity gate was pre-existing; refusing to adopt or remove it" >&2
		exit 125
	fi
		# Publish PID+generation -> diagnostic tuple -> promoted cleanup authority before
		# delivering any signal observed in the critical spawn window.
		begin_signal_critical_spawn || exit 125
		(
			close_owned_tree_authority_fds_for_child || exit 125
			exec "$reuse_python_executable" \
				"$reuse_script" \
				"$reuse_marker" \
					"$reuse_pid_file" \
					"$reuse_identity_ready" \
					"$reuse_early_term" \
					"${reuse_marker_identity%:*}"
		) &
		reuse_child_pid=$!
		publish_signal_critical_spawn "$reuse_child_pid" "$reuse_child_role" || {
			echo "PID reuse fixture child identity was unavailable" >&2
			exit 125
		}
		load_spawn_ledger_identity "$reuse_child_pid" "$reuse_child_role" || exit 125
		reuse_child_start="$managed_record_start"
		reuse_child_generation="$managed_record_generation"
		reuse_child_command="$managed_record_command"
		reuse_child_group="$managed_record_pgid"
		reuse_child_parent="$managed_record_ppid"
		reuse_child_sid="$managed_record_sid"
		if [[ "$managed_signal_pending" != "0" ]]; then
			exit "$managed_signal_pending"
		fi
	if [[ "$reuse_early_term" == "1" ]]; then
		[[ ! -e "$reuse_identity_ready" && ! -L "$reuse_identity_ready" ]] || {
			echo "PID reuse identity gate unexpectedly exists before snapshot" >&2
			exit 125
		}
		reuse_identity_ready_pending="$(mktemp "$reuse_test_dir_canonical/.${reuse_script##*/}.identity_ready_pending.XXXXXX")"
			reuse_identity_ready_inode="$(stat -f '%i' "$reuse_identity_ready_pending")"
			reuse_identity_ready_owner="$(stat -f '%Su' "$reuse_identity_ready_pending")"
			capture_owned_cleanup_file_identity \
				"$reuse_identity_ready_pending" reuse_identity_ready_identity || exit 125
			reuse_identity_ready_created=1
		if ! ln "$reuse_identity_ready_pending" "$reuse_identity_ready" 2>/dev/null; then
			echo "PID reuse identity gate could not be published exclusively" >&2
			exit 125
		fi
			remove_owned_cleanup_file_exact \
				"$reuse_identity_ready_pending" "$reuse_identity_ready_identity" 2 || exit 125
		while kill -0 "$reuse_child_pid" 2>/dev/null; do
			run_without_owned_tree_authority sleep 0.05
		done
		echo "PID reuse identity negative early TERM unexpectedly returned" >&2
		exit 1
	fi
	write_owned_fixture_file "$reuse_pid_file" "$reuse_child_pid" "${reuse_pid_file_identity%:*}"
	for _attempt in $(seq 1 80); do
		[[ -s "$reuse_marker" && -s "$reuse_pid_file" ]] && break
		run_without_owned_tree_authority sleep 0.05
	done
	[[ "$(<"$reuse_pid_file")" == "$reuse_child_pid" ]] || {
		echo "PID reuse fixture PID file did not identify the direct child" >&2
		exit 1
	}
		reuse_marker_before="$(wc -c <"$reuse_marker" | tr -d ' ')"
		reuse_saved_generation="$reuse_child_generation"
		reuse_child_generation="linux:0"
		if cleanup_fixture_owned_spawn \
				"$reuse_child_pid" "$reuse_child_role" "$reuse_child_generation"; then
			echo "PID reuse negative fixture unexpectedly accepted the reused generation identity" >&2
			exit 1
		fi
	run_without_owned_tree_authority sleep 0.2
	reuse_marker_after="$(wc -c <"$reuse_marker" | tr -d ' ')"
	if ! kill -0 "$reuse_child_pid" 2>/dev/null || [[ "$reuse_marker_after" -le "$reuse_marker_before" ]]; then
		echo "PID reuse negative fixture did not prove the reused PID was left alive" >&2
		exit 1
		fi
		reuse_child_generation="$reuse_saved_generation"
		read_process_identity "$reuse_child_pid" || exit 125
		[[ "$managed_record_generation" == "$reuse_child_generation" ]] || {
			echo "PID reuse fixture direct child generation changed unexpectedly" >&2
			exit 1
		}
		cleanup_fixture_owned_spawn \
			"$reuse_child_pid" "$reuse_child_role" "$reuse_child_generation" || exit 125
		if kill -0 "$reuse_child_pid" 2>/dev/null; then
		echo "PID reuse fixture left the owned direct child alive" >&2
		exit 1
	fi
	reuse_child_pid=""
	trap - EXIT INT TERM
	for reuse_tmp in "$reuse_marker" "$reuse_pid_file" "$reuse_script"; do
		case "$reuse_tmp" in
			"$reuse_marker") reuse_tmp_identity="$reuse_marker_identity" ;;
			"$reuse_pid_file") reuse_tmp_identity="$reuse_pid_file_identity" ;;
			"$reuse_script") reuse_tmp_identity="$reuse_script_identity" ;;
			*) reuse_tmp_identity="" ;;
		esac
		[[ ! -e "$reuse_tmp" && ! -L "$reuse_tmp" ]] || \
			remove_owned_cleanup_file_exact "$reuse_tmp" "$reuse_tmp_identity" || exit 125
	done
	echo "title_exterior_visual_qa_persist: PID reuse identity negative pass"
	exit 0
fi

if [[ "${1:-}" == "--identity-mismatch-negative" ]]; then
	identity_test_root="${TSURI_TITLE_EXTERIOR_IDENTITY_MISMATCH_TEST_DIR:-$(mktemp -d /private/tmp/tsuri_title_exterior_identity_mismatch.XXXXXX)}"
	validate_owned_fixture_root "$identity_test_root" || {
		echo "identity mismatch fixture root must be an owned physical /private/tmp/tsuri_* root: $identity_test_root" >&2
		exit 125
	}
	identity_recovery_root="$identity_test_root/recovery"
	mkdir "$identity_recovery_root"
	identity_child_log="$identity_recovery_root/child.log"
	identity_backup_marker="$identity_recovery_root/backup.marker"
	create_owned_fixture_file "$identity_child_log" 'child diagnostic retained'
	create_owned_fixture_file "$identity_backup_marker" 'recovery backup retained'
	identity_test_child_pid=""
	identity_test_child_start=""
	identity_test_child_generation=""
	identity_test_child_command=""
		identity_test_child_group=""
		identity_test_child_parent=""
		identity_test_child_sid=""
		identity_test_child_role="identity-mismatch-fixture"
		cleanup_identity_mismatch_fixture() {
			local exit_status="$?"
			trap - EXIT
			trap '' INT TERM
			set +e
			if [[ -n "$identity_test_child_pid" ]]; then
				cleanup_fixture_owned_spawn \
					"$identity_test_child_pid" \
					"$identity_test_child_role" \
					"$identity_test_child_generation" || {
					echo "identity mismatch fixture cleanup refused an unverified child" >&2
					exit_status=125
				}
			fi
			exit "$exit_status"
		}
		trap cleanup_identity_mismatch_fixture EXIT
		identity_fixture_signal() {
			case "$1" in HUP) managed_signal_pending=129;; INT) managed_signal_pending=130;; TERM) managed_signal_pending=143;; *) managed_signal_pending=125;; esac
			[[ "$managed_spawn_in_progress" == "1" ]] && return 0
			exit "$managed_signal_pending"
		}
		trap 'identity_fixture_signal HUP' HUP
		trap 'identity_fixture_signal INT' INT
		trap 'identity_fixture_signal TERM' TERM
		managed_direct_root_fixture=1
		begin_signal_critical_spawn || exit 125
		(
			close_owned_tree_authority_fds_for_child || exit 125
			exec /bin/sleep 60
		) &
		managed_pending_child_pid=$!
		if ! register_pending_spawn_pid "$managed_pending_child_pid" "$identity_test_child_role" \
			|| ! capture_pending_managed_identity "$managed_pending_child_pid" "$identity_test_child_role" \
			|| ! promote_pending_managed_identity "$identity_test_child_role"; then
			finish_signal_critical_spawn
			exit 125
		fi
		finish_signal_critical_spawn
		[[ "$managed_signal_pending" == "0" ]] || exit "$managed_signal_pending"
		identity_test_child_pid="$managed_child_pid"
		identity_test_child_start="$managed_child_start"
		identity_test_child_generation="$managed_child_generation"
		identity_test_child_command="$managed_child_command"
		identity_test_child_group="$managed_child_group"
		identity_test_child_parent="$managed_child_parent"
		identity_test_child_sid="$managed_child_sid"
		managed_child_log="$identity_child_log"
		collect_managed_descendants || exit 125
	[[ "${#managed_snapshot_pids[@]}" == "1" && "${managed_snapshot_pids[0]}" == "$managed_child_pid" ]] || {
		echo "identity mismatch fixture could not snapshot direct child" >&2
		exit 125
	}
	identity_saved_generation="${managed_snapshot_generations[0]}"
	managed_snapshot_generations[0]="linux:0"
	export TSURI_TITLE_EXTERIOR_TEST_FORCE_IDENTITY_MISMATCH=1
	if terminate_managed_child; then
		echo "identity mismatch fixture unexpectedly reported cleanup success" >&2
		exit 1
	fi
	unset TSURI_TITLE_EXTERIOR_TEST_FORCE_IDENTITY_MISMATCH
	kill -0 "$identity_test_child_pid" 2>/dev/null || {
		echo "identity mismatch fixture did not preserve the live unverified process" >&2
		exit 1
	}
	[[ -s "$identity_child_log" && -s "$identity_backup_marker" ]] || {
		echo "identity mismatch fixture did not preserve recovery diagnostics" >&2
		exit 1
	}
			create_owned_fixture_file \
				"$identity_recovery_root/observed.marker" \
				'live identity mismatch refused kill' || exit 125
		managed_snapshot_generations[0]="$identity_saved_generation"
		cleanup_fixture_owned_spawn \
			"$managed_child_pid" \
			"$identity_test_child_role" \
			"$identity_test_child_generation" || exit 125
		identity_test_child_pid=""
	managed_child_log=""
	clear_managed_child_state
	managed_direct_root_fixture=0
	trap - EXIT INT TERM
	echo "title_exterior_visual_qa_persist: identity mismatch tri-state refused cleanup (expected rc125)"
	exit 125
fi

cleanup_persist_qa() {
	local exit_status="$?"
	local restore_failed=0 process_cleanup_failed=0
	trap - EXIT
	trap '' HUP INT TERM
	set +e
	if [[ -n "$owned_tree_registration_pending_root" ]]; then
		echo "persist cleanup retained unregistered owned-tree candidate: $owned_tree_registration_pending_root" >&2
		exit_status=125
	fi
	if ! cleanup_pending_managed_child; then
		exit_status=125
		process_cleanup_failed=1
	fi
	if ! title_exterior_cleanup_barrier_marker_authority; then
		exit_status=125
	fi
		if ! terminate_managed_child; then
		exit_status=125
		process_cleanup_failed=1
		fi
		if [[ "$process_cleanup_failed" != "1" ]]; then
				if [[ -n "$boot_home" || -n "$boot_home_authority" ]]; then
					retire_owned_tree_exact "$boot_home" "$boot_home_authority" || { exit_status=125; process_cleanup_failed=1; }
			fi
			if [[ -n "$boot_output" && ( -e "$boot_output" || -L "$boot_output" ) ]]; then
				remove_owned_cleanup_file_exact "$boot_output" "$boot_output_identity" || exit_status=125
			fi
			if [[ -n "$boot_log" && ( -e "$boot_log" || -L "$boot_log" ) ]]; then
				remove_owned_cleanup_file_exact "$boot_log" "$boot_log_identity" || exit_status=125
		fi
	else
		echo "persist cleanup failed; preserving boot capture artifacts for diagnosis" >&2
	fi
		if [[ "$process_cleanup_failed" != "1" && "$persist_committed" != "1" && "$persist_backup_ready" == "1" && -n "$persist_backup_root" && -n "$persist_backup_root_authority" ]]; then
		    if ! restore_persist_evidence; then
	      exit_status=125
	      restore_failed=1
	      echo "persist evidence restore failed; preserving recovery backup root: $persist_backup_root" >&2
	    fi
	fi
		if [[ "$process_cleanup_failed" != "1" && "$restore_failed" != "1" && ( -n "$persist_backup_root" || -n "$persist_backup_root_authority" ) ]]; then
			retire_owned_tree_exact "$persist_backup_root" "$persist_backup_root_authority" || { exit_status=125; restore_failed=1; }
		elif [[ "$process_cleanup_failed" == "1" && ( -n "$persist_backup_root" || -n "$persist_backup_root_authority" ) ]]; then
			echo "persist cleanup failed; preserving recovery backup root: $persist_backup_root" >&2
	fi
	if ! cleanup_restore_barrier_marker; then
		exit_status=125
	fi
	if ! title_exterior_cleanup_barrier_marker_authority; then
		exit_status=125
	fi
	release_title_exterior_evidence_lock
	trap - HUP INT TERM
	exit "$exit_status"
}
trap cleanup_persist_qa EXIT
persist_signal() {
	local signal_name="$1"
	case "$signal_name" in
		HUP) managed_signal_pending=129 ;;
		INT) managed_signal_pending=130 ;;
		TERM) managed_signal_pending=143 ;;
		*) managed_signal_pending=125 ;;
	esac
	if [[ "$owned_tree_registration_in_progress" == "1" ]]; then
		[[ "$owned_tree_registration_signal_status" == "0" ]] && \
			owned_tree_registration_signal_status="$managed_signal_pending"
		return 0
	fi
	if [[ "$managed_wait_in_progress" == "1" ]]; then
		if signal_outer_runner_term_once; then
			runner_signal_status=0
		else
			runner_signal_status=$?
		fi
		if [[ "$runner_signal_status" == "125" ]]; then
			echo "persist signal refused TERM for an unverified outer runner identity" >&2
			managed_signal_pending=125
			managed_keep_state=1
		fi
		return 0
	fi
	if [[ "$managed_spawn_in_progress" == "1" || "$managed_clear_in_progress" == "1" ]]; then
		return 0
	fi
	exit "$managed_signal_pending"
}
trap 'persist_signal HUP' HUP
trap 'persist_signal INT' INT
trap 'persist_signal TERM' TERM

# Contract-only direct-runner identity negative. Every saved identity field is
# checked fail-closed; only after restoring the complete saved identity may the
# owned child be reaped.
if [[ "${TSURI_PERSIST_CONTRACT_MODE:-}" == "runner_identity_negative" ]]; then
	managed_runner_identity_test_pid=""
	managed_runner_identity_test_role="runner-identity-fixture"
	cleanup_runner_identity_test() {
		local status="$?"
		trap - EXIT HUP INT TERM
		if [[ -n "$managed_runner_identity_test_pid" ]]; then
			cleanup_fixture_owned_spawn \
				"$managed_runner_identity_test_pid" \
				"$managed_runner_identity_test_role" \
				"$managed_child_generation" || status=125
		fi
		exit "$status"
	}
	runner_identity_fixture_signal() {
		case "$1" in HUP) managed_signal_pending=129;; INT) managed_signal_pending=130;; TERM) managed_signal_pending=143;; *) managed_signal_pending=125;; esac
		[[ "$managed_spawn_in_progress" == "1" ]] && return 0
		exit "$managed_signal_pending"
	}
	trap cleanup_runner_identity_test EXIT
	trap 'runner_identity_fixture_signal HUP' HUP
	trap 'runner_identity_fixture_signal INT' INT
	trap 'runner_identity_fixture_signal TERM' TERM
	begin_signal_critical_spawn || exit 125
	(
		close_owned_tree_authority_fds_for_child || exit 125
		exec /bin/sleep 60
	) &
	managed_runner_identity_test_pid=$!
	publish_signal_critical_spawn "$managed_runner_identity_test_pid" "$managed_runner_identity_test_role" || exit 125
	[[ "$managed_signal_pending" == "0" ]] || exit "$managed_signal_pending"
	managed_child_pid="$managed_runner_identity_test_pid"
	load_spawn_ledger_identity "$managed_child_pid" "$managed_runner_identity_test_role" || exit 125
	managed_child_start="$managed_record_start"
	managed_child_generation="$managed_record_generation"
	managed_child_parent="$managed_record_ppid"
	managed_child_group="$managed_record_pgid"
	managed_child_sid="$managed_record_sid"
	managed_child_command="$managed_record_command"
	[[ -n "$managed_child_start" \
		&& "$managed_child_generation" =~ ^(linux:[0-9]+|darwin:[0-9]+:[0-9]+)$ \
		&& -n "$managed_child_parent" && -n "$managed_child_group" \
		&& -n "$managed_child_sid" && -n "$managed_child_command" ]] || exit 125
	saved_runner_generation="$managed_child_generation"
	saved_runner_start="$managed_child_start"
	saved_runner_parent="$managed_child_parent"
	saved_runner_group="$managed_child_group"
	saved_runner_command="$managed_child_command"
	managed_child_generation="linux:0"
	managed_runner_identity_matches "$managed_child_pid" && { echo "runner generation mismatch was accepted" >&2; exit 1; }
	managed_child_generation="$saved_runner_generation"
	managed_child_start="runner-start-mismatch"
	managed_runner_identity_matches "$managed_child_pid" && { echo "runner start mismatch was accepted" >&2; exit 1; }
	managed_child_start="$saved_runner_start"
	managed_child_parent="$saved_runner_parent"
	managed_child_group="runner-group-mismatch"
	managed_runner_identity_matches "$managed_child_pid" && { echo "runner group mismatch was accepted" >&2; exit 1; }
	managed_child_group="$saved_runner_group"
	managed_child_command="runner-command-mismatch"
	managed_runner_identity_matches "$managed_child_pid" && { echo "runner command mismatch was accepted" >&2; exit 1; }
	managed_child_command="$saved_runner_command"
	managed_runner_identity_matches "$managed_child_pid" || { echo "saved runner identity was rejected" >&2; exit 1; }
	echo "title_exterior_visual_qa_persist: runner identity mismatch refused TERM/KILL pass"
	exit 0
fi

# Contract-only path: exercise the real persist cleanup trap when a live child
# has an unverifiable identity.  The recovery artifacts are supplied by the
# fixture so the production cleanup must retain them and release only its own
# lock; it must not silently restore or delete canonical evidence.
if [[ "${TSURI_PERSIST_CONTRACT_MODE:-}" == "identity_mismatch_cleanup" ]]; then
	identity_cleanup_root="${TSURI_PERSIST_CONTRACT_ROOT:?}"
	[[ -d "$identity_cleanup_root" && ! -L "$identity_cleanup_root" ]] || exit 125
	identity_cleanup_root="$(cd "$identity_cleanup_root" && pwd -P)"
	case "$identity_cleanup_root" in /private/tmp/tsuri_title_*) ;; *) echo "identity cleanup root is outside private tmp" >&2; exit 125;; esac
	[[ "$(stat -f '%Su' "$identity_cleanup_root")" == "$(id -un)" ]] || exit 125
	identity_cleanup_home="$identity_cleanup_root/boot_home"
	boot_output="$identity_cleanup_root/boot_output"
	boot_log="$identity_cleanup_root/boot_log"
	persist_backup_root="$identity_cleanup_root/backup"
	managed_child_log="$identity_cleanup_root/child.log"
	identity_cleanup_pid_file="$identity_cleanup_root/child.pid"
owned_tree_registration_in_progress=1
owned_tree_registration_signal_status=0
owned_tree_registration_pending_root="$identity_cleanup_home|$persist_backup_root"
if ! python3 - "$identity_cleanup_root" <<'PY'
import os
import sys
from pathlib import Path
root = Path(sys.argv[1])
for dirname in ("boot_home", "backup"):
    path = root / dirname
    if path.exists() or path.is_symlink():
        raise SystemExit(f"identity cleanup fixture path already exists: {path}")
    path.mkdir(mode=0o700)
for name, data in (("boot_output", b"boot output retained\n"), ("boot_log", b"boot log retained\n"), ("child.log", b"child diagnostic retained\n"), ("backup/marker", b"backup retained\n")):
    path = root / name
    flags = (
        os.O_WRONLY
        | os.O_CREAT
        | os.O_EXCL
        | getattr(os, "O_NONBLOCK", 0)
        | getattr(os, "O_CLOEXEC", 0)
    )
    if hasattr(os, "O_NOFOLLOW"):
        flags |= os.O_NOFOLLOW
    fd = os.open(path, flags, 0o600)
    with os.fdopen(fd, "wb") as stream:
        stream.write(data)
PY
	then
		echo "identity cleanup recovery root contains a pre-existing or unsafe entry" >&2
			owned_tree_registration_in_progress=0
			owned_tree_registration_pending_root=""
		# Setup failed before production owned the paths. Do not let the EXIT
		# cleanup interpret a pre-existing entry as a disposable artifact.
			boot_home=""
			boot_home_authority=""
			boot_output=""
			boot_log=""
			persist_backup_root=""
			persist_backup_root_authority=""
			managed_child_log=""
			exit 125
		fi
		identity_cleanup_home="$identity_cleanup_root/boot_home"
		boot_home="$identity_cleanup_home"
		if ! register_owned_tree_authority "$boot_home" boot_home_authority; then
			echo "identity cleanup boot HOME authority could not be retained" >&2
			owned_tree_registration_in_progress=0
			owned_tree_registration_pending_root=""
			exit 125
		fi
		if ! register_owned_tree_authority "$persist_backup_root" persist_backup_root_authority; then
			echo "identity cleanup backup root authority could not be retained" >&2
			owned_tree_registration_in_progress=0
			owned_tree_registration_pending_root=""
			exit 125
		fi
		owned_tree_registration_in_progress=0
		owned_tree_registration_pending_root=""
		deliver_owned_tree_registration_signal || exit 125
		persist_backup_ready=1
	acquire_title_exterior_evidence_lock
	export TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_HELD=1
	export TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_PID="$TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_PID"
	export TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_TOKEN="$TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_TOKEN"
	managed_direct_root_fixture=1
	identity_cleanup_child_role="identity-cleanup-fixture"
	begin_signal_critical_spawn || exit 125
	(
		close_owned_tree_authority_fds_for_child || exit 125
		exec /bin/sleep 60
	) &
	managed_pending_child_pid=$!
	if ! register_pending_spawn_pid "$managed_pending_child_pid" "$identity_cleanup_child_role" \
		|| ! capture_pending_managed_identity "$managed_pending_child_pid" "$identity_cleanup_child_role" \
		|| ! promote_pending_managed_identity "$identity_cleanup_child_role"; then
		finish_signal_critical_spawn
		exit 125
	fi
	finish_signal_critical_spawn
	[[ "$managed_signal_pending" == "0" ]] || exit "$managed_signal_pending"
	run_without_owned_tree_authority \
		python3 - "$identity_cleanup_pid_file" "$managed_child_pid" <<'PY'
import os, sys
path, pid = sys.argv[1:]
flags = (
    os.O_WRONLY
    | os.O_CREAT
    | os.O_EXCL
    | getattr(os, "O_NONBLOCK", 0)
    | getattr(os, "O_CLOEXEC", 0)
)
if hasattr(os, "O_NOFOLLOW"):
    flags |= os.O_NOFOLLOW
fd = os.open(path, flags, 0o600)
with os.fdopen(fd, "w", encoding="utf-8") as stream:
    stream.write(pid + "\n")
PY
	collect_managed_descendants || exit 125
	[[ "${#managed_snapshot_pids[@]}" -ge 1 ]] || exit 125
	managed_snapshot_generations[0]='linux:0'
	export TSURI_TITLE_EXTERIOR_TEST_FORCE_IDENTITY_MISMATCH=1
	exit 1
fi

fixture_lock_root="${TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT:-$ROOT}"
if [[ "$TITLE_EXTERIOR_EVIDENCE_LOCK_DIR" != "/private/tmp/tsuri_title_exterior_evidence_publish.lock" ]] && ! title_exterior_is_owned_fixture_worktree "$ROOT" "$fixture_lock_root"; then
	echo "canonical repository persist cannot override the production evidence lock path" >&2
	exit 125
fi

if [[ "$#" -ne 0 ]]; then
  echo "title_exterior_visual_qa_persist.sh は引数を受け付けません。決定的8状態batchを使用します。" >&2
  exit 2
fi

# 固定日付title evidenceの正規publish経路。通常QAのlive after画像や環境mtimeは使わず、
# baseline 7d3f159e/currentを同じdeterministic harnessで16枚揃えてから一括publishする。
acquire_title_exterior_evidence_lock
export TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_HELD=1
export TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_PID="$TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_PID"
export TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_TOKEN="$TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_TOKEN"
snapshot_title_exterior_evidence_lock || {
	echo "persist could not snapshot evidence lock identity" >&2
	exit 125
}
assert_inherited_publish_lock() {
	lock_matches_snapshot_without_owned_tree_authority || {
		echo "persist publish refused: evidence lock owner/token/inode is no longer valid" >&2
		return 1
	}
}
snapshot_persist_evidence
run_managed python3 "$ROOT/tools/process_title_exterior_assets.py" --check
run_managed "$ROOT/tools/title_exterior_same_state_capture.sh"
if ! create_registered_owned_tree \
		boot_home \
		boot_home_authority \
		/tmp/tsuri_title_exterior_boot_captureXXXXXX; then
	echo "persist boot capture HOME authority could not be retained" >&2
	exit 125
fi
boot_suffix="${boot_home##*/tsuri_title_exterior_boot_capture}"
boot_suffix="${boot_suffix#.}"
boot_output="/private/tmp/tsuri_title_exterior_boot_splash.${boot_suffix}.png"
boot_log="/private/tmp/tsuri_title_exterior_boot_capture.${boot_suffix}.log"
run_managed env TSURI_BOOT_CAPTURE_HOME="$boot_home" TSURI_BOOT_CAPTURE_OUTPUT="$boot_output" \
  "$ROOT/tools/title_exterior_boot_capture.sh"
capture_owned_cleanup_file_identity "$boot_output" boot_output_identity || exit 125
if [[ -e "$boot_log" || -L "$boot_log" ]]; then
	capture_owned_cleanup_file_identity "$boot_log" boot_log_identity || exit 125
fi
assert_inherited_publish_lock
run_managed "$ROOT/tools/title_exterior_boot_publish.sh" \
  "$boot_output" "$ROOT/docs/qa/evidence/title/2026-07-27_u04_boot_splash_runtime.png"
assert_inherited_publish_lock
run_managed python3 "$ROOT/tools/build_title_exterior_product_evidence.py" "$ROOT/docs/qa/evidence/title"
persist_committed=1
