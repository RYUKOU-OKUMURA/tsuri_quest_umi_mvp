#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
source "$ROOT/tools/title_exterior_evidence_lock.sh"
fixture_lock_root="${TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT:-$ROOT}"
RESOURCE_PROBE="${TSURI_TITLE_EXTERIOR_RESOURCE_PROBE:-}"
RESOURCE_PROBE_ROOT_IDENTITY=""
RESOURCE_PROBE_PARENT_IDENTITY=""
RESOURCE_PROBE_PRIVATE_IDENTITY=""
RESOURCE_PROBE_ANCESTOR_IDENTITY=""
RESOURCE_PROBE_ROOT_SIGNATURE=""
RESOURCE_PROBE_PARENT_SIGNATURE=""
RESOURCE_PROBE_PRIVATE_SIGNATURE=""
RESOURCE_PROBE_ANCESTOR_SIGNATURE=""
unset \
	TSURI_TITLE_EXTERIOR_RESOURCE_PROBE_ROOT_FD \
	TSURI_TITLE_EXTERIOR_RESOURCE_PROBE_PARENT_FD \
	TSURI_TITLE_EXTERIOR_RESOURCE_PROBE_ANCESTOR_FD \
	TSURI_TITLE_EXTERIOR_RESOURCE_PROBE_ROOT_IDENTITY \
	TSURI_TITLE_EXTERIOR_RESOURCE_PROBE_PARENT_IDENTITY \
	TSURI_TITLE_EXTERIOR_RESOURCE_PROBE_PRIVATE_IDENTITY \
	TSURI_TITLE_EXTERIOR_RESOURCE_PROBE_ANCESTOR_IDENTITY \
	TSURI_TITLE_EXTERIOR_RESOURCE_PROBE_ROOT_SIGNATURE \
	TSURI_TITLE_EXTERIOR_RESOURCE_PROBE_PARENT_SIGNATURE \
	TSURI_TITLE_EXTERIOR_RESOURCE_PROBE_PRIVATE_SIGNATURE \
	TSURI_TITLE_EXTERIOR_RESOURCE_PROBE_ANCESTOR_SIGNATURE
if [[ -n "$RESOURCE_PROBE" ]]; then
	case "$RESOURCE_PROBE" in
		reserve-root|reserve-home|cleanup-root|precreate|cleanup-precreate|home-retire) ;;
		*)
			echo "same-state resource probe is not allowlisted: $RESOURCE_PROBE" >&2
			exit 125
			;;
	esac
	[[ "${TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE:-0}" == "1" ]] || {
		echo "same-state resource probe requires isolated fixture authority" >&2
		exit 125
	}
	resource_probe_root="${TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT:-}"
	title_exterior_is_owned_fixture_root "$resource_probe_root" || {
		echo "same-state resource probe requires an owned physical fixture root" >&2
		exit 125
	}
	resource_probe_authority="$(
		python3 - \
			"$resource_probe_root" "$RESOURCE_PROBE" "$@" <<'PY'
import os
import re
import stat
import sys
from pathlib import Path

root = Path(sys.argv[1])
probe = sys.argv[2]
arguments = sys.argv[3:]
uid = os.getuid()
directory_flags = (
    os.O_RDONLY
    | getattr(os, "O_DIRECTORY", 0)
    | getattr(os, "O_NOFOLLOW", 0)
    | getattr(os, "O_NONBLOCK", 0)
    | getattr(os, "O_CLOEXEC", 0)
)


def fail(message: str) -> None:
    print(f"same-state resource probe refused: {message}", file=sys.stderr)
    raise SystemExit(125)


def identity(value: os.stat_result) -> tuple[int, int]:
    return value.st_dev, value.st_ino


def signature(value: os.stat_result) -> str:
    return (
        f"{value.st_dev}:{value.st_ino}:{value.st_uid}:"
        f"{stat.S_IMODE(value.st_mode):04o}"
    )


def direct_child(value: str, label: str) -> Path:
    path = Path(value)
    if (not path.is_absolute() or path.parent != root
            or not re.fullmatch(r"[A-Za-z0-9._ -]+", path.name)
            or path.name in {".", ".."}):
        fail(f"{label} is outside the held fixture root")
    return path


ancestor_fd = private_fd = parent_fd = root_fd = -1
try:
    ancestor_fd = os.open("/", directory_flags)
    private_fd = os.open(
        "private",
        directory_flags,
        dir_fd=ancestor_fd,
    )
    parent_fd = os.open("tmp", directory_flags, dir_fd=private_fd)
    root_fd = os.open(root.name, directory_flags, dir_fd=parent_fd)
    ancestor_value = os.fstat(ancestor_fd)
    private_value = os.fstat(private_fd)
    parent_value = os.fstat(parent_fd)
    root_value = os.fstat(root_fd)
    ancestor_path_value = os.stat("/", follow_symlinks=False)
    private_path_value = os.stat("private", dir_fd=ancestor_fd, follow_symlinks=False)
    parent_path_value = os.stat("tmp", dir_fd=private_fd, follow_symlinks=False)
    root_path_value = os.stat(root.name, dir_fd=parent_fd, follow_symlinks=False)
except OSError as error:
    fail(f"fixture root pathname is unavailable: {error}")
try:
    ancestor_mode = stat.S_IMODE(ancestor_value.st_mode)
    private_mode = stat.S_IMODE(private_value.st_mode)
    parent_mode = stat.S_IMODE(parent_value.st_mode)
    if (root != Path(os.path.realpath(root)) or root.parent != Path("/private/tmp")
            or not root.name.startswith("tsuri_title_")
            or not all(stat.S_ISDIR(value.st_mode) for value in (
                ancestor_value, private_value, parent_value, root_value,
            ))
            or ancestor_value.st_uid not in {0, uid}
            or private_value.st_uid not in {0, uid}
            or parent_value.st_uid not in {0, uid}
            or ancestor_mode & 0o022
            or private_mode & 0o022
            or (parent_mode & 0o002 and not parent_mode & stat.S_ISVTX)
            or stat.S_IMODE(root_value.st_mode) != 0o700
            or root_value.st_uid != uid
            or identity(ancestor_value) != identity(ancestor_path_value)
            or identity(private_value) != identity(private_path_value)
            or identity(parent_value) != identity(parent_path_value)
            or identity(root_value) != identity(root_path_value)):
        fail("fixture root fd/path/dev:ino/uid/mode binding changed")

    if probe in {"reserve-root", "reserve-home"}:
        if arguments:
            fail("reserve-root accepts no argv capability")
        for env_name in (
            "TSURI_TITLE_EXTERIOR_ROOT_AFTER_RESERVATION_GATE",
            "TSURI_TITLE_EXTERIOR_ROOT_AFTER_MKDIR_GATE",
            "TSURI_TITLE_EXTERIOR_ROOT_BEFORE_TRANSFER_GATE",
        ):
            requested = os.environ.get(env_name, "")
            if requested:
                direct_child(requested, env_name)
    elif probe == "cleanup-root":
        if len(arguments) != 6:
            fail("cleanup-root capability is incomplete")
        child = direct_child(arguments[0], "reserved root")
        direct_child(arguments[2], "reservation")
        direct_child(arguments[3], "anchor")
        if not child.name.startswith((
            "tsuri_title_exterior_probe.",
            "tsuri_title_exterior_baseline_home.",
            "tsuri_title_exterior_after_home.",
        )):
            fail("cleanup-root target is not a probe reservation")
    elif probe == "precreate":
        if len(arguments) != 2:
            fail("precreate capability is incomplete")
        direct_child(arguments[0], "precreate source")
        direct_child(arguments[1], "precreate target")
        if not os.environ.get("TSURI_TITLE_EXTERIOR_STAGE_TEMP_MANIFEST", ""):
            fail("precreate requires an explicit fixture manifest")
        if (os.environ.get("TSURI_TITLE_EXTERIOR_STAGE_PRECREATE_ASSIGNMENT_MARKER", "")
                or os.environ.get("TSURI_TITLE_EXTERIOR_STAGE_PRECREATE_ASSIGNMENT_GATE", "")):
            fail("precreate resource probe does not accept path-based assignment hooks")
        for env_name in (
            "TSURI_TITLE_EXTERIOR_STAGE_TEMP_MANIFEST",
            "TSURI_TITLE_EXTERIOR_STAGE_PRECREATE_ANCHOR_GATE",
            "TSURI_TITLE_EXTERIOR_STAGE_PRECREATE_TEMP_GATE",
            "TSURI_TITLE_EXTERIOR_STAGE_PRECREATE_MANIFEST_GATE",
            "TSURI_TITLE_EXTERIOR_STAGE_PRECREATE_COMPLETE_GATE",
        ):
            requested = os.environ.get(env_name, "")
            if requested:
                direct_child(requested, env_name)
    elif probe == "cleanup-precreate":
        if len(arguments) != 9 or arguments[1] != str(root):
            fail("cleanup-precreate parent/capability is invalid")
        if not re.fullmatch(r"[A-Za-z0-9._-]+", arguments[0]):
            fail("cleanup-precreate temp basename is invalid")
        for index, label in ((3, "manifest"), (5, "identity manifest"), (6, "anchor")):
            direct_child(arguments[index], label)
    elif probe == "home-retire":
        if len(arguments) != 6:
            fail("home-retire capability is incomplete")
        child = direct_child(arguments[0], "HOME root")
        direct_child(arguments[2], "HOME reservation")
        direct_child(arguments[3], "HOME anchor")
        if not child.name.startswith(("tsuri_title_exterior_baseline_home.", "tsuri_title_exterior_after_home.")):
            fail("home-retire target is not an allowlisted HOME root")
    print(
        f"{root_value.st_dev}:{root_value.st_ino}\t{signature(root_value)}\t"
        f"{parent_value.st_dev}:{parent_value.st_ino}\t{signature(parent_value)}\t"
        f"{private_value.st_dev}:{private_value.st_ino}\t{signature(private_value)}\t"
        f"{ancestor_value.st_dev}:{ancestor_value.st_ino}\t{signature(ancestor_value)}"
    )
finally:
    for descriptor in (root_fd, parent_fd, private_fd, ancestor_fd):
        if descriptor >= 0:
            os.close(descriptor)
PY
	)" || exit 125
	IFS=$'\t' read -r \
		RESOURCE_PROBE_ROOT_IDENTITY \
		RESOURCE_PROBE_ROOT_SIGNATURE \
		RESOURCE_PROBE_PARENT_IDENTITY \
		RESOURCE_PROBE_PARENT_SIGNATURE \
		RESOURCE_PROBE_PRIVATE_IDENTITY \
		RESOURCE_PROBE_PRIVATE_SIGNATURE \
		RESOURCE_PROBE_ANCESTOR_IDENTITY \
		RESOURCE_PROBE_ANCESTOR_SIGNATURE \
		_resource_probe_extra <<<"$resource_probe_authority"
	[[ "$RESOURCE_PROBE_ROOT_IDENTITY" =~ ^[0-9]+:[0-9]+$ \
		&& "$RESOURCE_PROBE_PARENT_IDENTITY" =~ ^[0-9]+:[0-9]+$ \
		&& "$RESOURCE_PROBE_PRIVATE_IDENTITY" =~ ^[0-9]+:[0-9]+$ \
		&& "$RESOURCE_PROBE_ANCESTOR_IDENTITY" =~ ^[0-9]+:[0-9]+$ \
		&& "$RESOURCE_PROBE_ROOT_SIGNATURE" =~ ^[0-9]+:[0-9]+:[0-9]+:[0-7]{4}$ \
		&& "$RESOURCE_PROBE_PARENT_SIGNATURE" =~ ^[0-9]+:[0-9]+:[0-9]+:[0-7]{4}$ \
		&& "$RESOURCE_PROBE_PRIVATE_SIGNATURE" =~ ^[0-9]+:[0-9]+:[0-9]+:[0-7]{4}$ \
		&& "$RESOURCE_PROBE_ANCESTOR_SIGNATURE" =~ ^[0-9]+:[0-9]+:[0-9]+:[0-7]{4}$ \
		&& -z "${_resource_probe_extra:-}" ]] || exit 125
	export \
		TSURI_TITLE_EXTERIOR_RESOURCE_PROBE_ROOT_IDENTITY="$RESOURCE_PROBE_ROOT_IDENTITY" \
		TSURI_TITLE_EXTERIOR_RESOURCE_PROBE_PARENT_IDENTITY="$RESOURCE_PROBE_PARENT_IDENTITY" \
		TSURI_TITLE_EXTERIOR_RESOURCE_PROBE_PRIVATE_IDENTITY="$RESOURCE_PROBE_PRIVATE_IDENTITY" \
		TSURI_TITLE_EXTERIOR_RESOURCE_PROBE_ANCESTOR_IDENTITY="$RESOURCE_PROBE_ANCESTOR_IDENTITY" \
		TSURI_TITLE_EXTERIOR_RESOURCE_PROBE_ROOT_SIGNATURE="$RESOURCE_PROBE_ROOT_SIGNATURE" \
		TSURI_TITLE_EXTERIOR_RESOURCE_PROBE_PARENT_SIGNATURE="$RESOURCE_PROBE_PARENT_SIGNATURE" \
		TSURI_TITLE_EXTERIOR_RESOURCE_PROBE_PRIVATE_SIGNATURE="$RESOURCE_PROBE_PRIVATE_SIGNATURE" \
		TSURI_TITLE_EXTERIOR_RESOURCE_PROBE_ANCESTOR_SIGNATURE="$RESOURCE_PROBE_ANCESTOR_SIGNATURE"
fi

resource_probe_python() {
	python3 -c '
import ctypes
import errno
import os
import stat
import subprocess
import sys
from pathlib import Path

root_path = Path(sys.argv[1])
probe_mode = sys.argv[2]
target_args = sys.argv[3:]
source = sys.stdin.buffer.read()
directory_flags = (
    os.O_RDONLY
    | getattr(os, "O_DIRECTORY", 0)
    | getattr(os, "O_NOFOLLOW", 0)
    | getattr(os, "O_NONBLOCK", 0)
    | getattr(os, "O_CLOEXEC", 0)
)

atomic_prelude = b"""import ctypes as _same_state_ctypes
import errno as _same_state_errno
import os as _same_state_os
import secrets as _same_state_secrets
import stat as _same_state_stat
import sys as _same_state_sys


class SameStateIsolationRefused(SystemExit):
    def __init__(self, message):
        print(f\"same-state atomic isolation refused: {message}\", file=_same_state_sys.stderr)
        super().__init__(125)


def _same_state_refuse(label, message):
    raise SameStateIsolationRefused(f\"{label}: {message}\")


def same_state_identity(value):
    return f\"{value.st_dev}:{value.st_ino}\"


def _same_state_identity_pair(value):
    return value.st_dev, value.st_ino


def _same_state_signature(value):
    return (
        value.st_dev,
        value.st_ino,
        value.st_uid,
        _same_state_stat.S_IFMT(value.st_mode),
        _same_state_stat.S_IMODE(value.st_mode),
    )


def _same_state_expected_pair(expected, label):
    if isinstance(expected, str):
        fields = expected.split(\":\")
        if len(fields) != 2:
            _same_state_refuse(label, \"expected identity is invalid\")
        try:
            return int(fields[0]), int(fields[1])
        except ValueError:
            _same_state_refuse(label, \"expected identity is invalid\")
    if isinstance(expected, (tuple, list)) and len(expected) == 2:
        try:
            return int(expected[0]), int(expected[1])
        except (TypeError, ValueError):
            _same_state_refuse(label, \"expected identity is invalid\")
    if hasattr(expected, \"st_dev\") and hasattr(expected, \"st_ino\"):
        return expected.st_dev, expected.st_ino
    _same_state_refuse(label, \"expected identity is invalid\")


def _same_state_require_simple_name(name, label):
    if (not isinstance(name, str) or not name or name in {\".\", \"..\"}
            or \"/\" in name or \"\\x00\" in name):
        _same_state_refuse(label, \"basename is invalid\")


_SAME_STATE_LIBC = _same_state_ctypes.CDLL(None, use_errno=True)
_SAME_STATE_RENAME_OPERATION = None
_SAME_STATE_RENAME_FLAG = 0


def same_state_require_atomic_noreplace():
    global _SAME_STATE_RENAME_OPERATION, _SAME_STATE_RENAME_FLAG
    if _SAME_STATE_RENAME_OPERATION is not None:
        return
    if _same_state_sys.platform == \"darwin\":
        operation = getattr(_SAME_STATE_LIBC, \"renameatx_np\", None)
        flag = 0x00000004
    elif _same_state_sys.platform.startswith(\"linux\"):
        operation = getattr(_SAME_STATE_LIBC, \"renameat2\", None)
        flag = 0x00000001
    else:
        operation = None
        flag = 0
    if operation is None:
        _same_state_refuse(
            \"platform\",
            \"atomic no-replace rename symbol is unavailable before mutation\",
        )
    operation.argtypes = [
        _same_state_ctypes.c_int,
        _same_state_ctypes.c_char_p,
        _same_state_ctypes.c_int,
        _same_state_ctypes.c_char_p,
        _same_state_ctypes.c_uint,
    ]
    operation.restype = _same_state_ctypes.c_int
    # Invalid dirfds make this a side-effect-free kernel capability probe.  A
    # loaded libc symbol backed by an older kernel must fail before any
    # quarantine directory or target-side artifact is created.
    _same_state_ctypes.set_errno(0)
    probe_result = operation(
        -1,
        b\"tsuri-same-state-probe-source\",
        -1,
        b\"tsuri-same-state-probe-target\",
        _same_state_ctypes.c_uint(flag),
    )
    probe_errno = _same_state_ctypes.get_errno()
    if probe_result != -1 or probe_errno != _same_state_errno.EBADF:
        _same_state_refuse(
            \"platform\",
            f\"atomic no-replace rename kernel support is unavailable \"
            f\"before mutation (probe_result={probe_result}, errno={probe_errno})\",
        )
    _SAME_STATE_RENAME_OPERATION = operation
    _SAME_STATE_RENAME_FLAG = flag


def _same_state_rename_noreplace(
    source_fd,
    source_name,
    target_fd,
    target_name,
    label,
):
    same_state_require_atomic_noreplace()
    _same_state_require_simple_name(source_name, label)
    _same_state_require_simple_name(target_name, label)
    _same_state_ctypes.set_errno(0)
    result = _SAME_STATE_RENAME_OPERATION(
        source_fd,
        _same_state_os.fsencode(source_name),
        target_fd,
        _same_state_os.fsencode(target_name),
        _same_state_ctypes.c_uint(_SAME_STATE_RENAME_FLAG),
    )
    if result != 0:
        error_number = _same_state_ctypes.get_errno()
        raise OSError(
            error_number,
            _same_state_os.strerror(error_number),
            source_name,
            target_name,
        )


# Security contract: ownership linearizes at the atomic no-replace move of the
# expected inode into an unadvertised owned 0700 quarantine.  Matching held-fd
# and private-path fstats protect later deletion.  Independently, the original
# public basename follows the generic root_guard policy: only ENOENT is absence,
# and reoccupation fails closed through the final post-delete observation.
# Deliberate same-UID mutation of the private binding remains outside this
# boundary; POSIX has no inode-conditional unlink.
class SameStatePrivateQuarantine:
    def __init__(self, parent_fd, label, authority=None):
        same_state_require_atomic_noreplace()
        self.parent_fd = parent_fd
        self.label = label
        self.authority = authority
        self.fd = -1
        self.name = \"\"
        self.signature = ()
        try:
            if self.authority is not None:
                self.authority()
            self.parent_signature = _same_state_signature(
                _same_state_os.fstat(parent_fd)
            )
            directory_flags = (
                _same_state_os.O_RDONLY
                | getattr(_same_state_os, \"O_DIRECTORY\", 0)
                | getattr(_same_state_os, \"O_NOFOLLOW\", 0)
                | getattr(_same_state_os, \"O_NONBLOCK\", 0)
                | getattr(_same_state_os, \"O_CLOEXEC\", 0)
            )
            for _attempt in range(256):
                name = (
                    \".tsuri-owned-quarantine-\"
                    f\"{_same_state_secrets.token_hex(16)}\"
                )
                try:
                    _same_state_os.mkdir(name, 0o700, dir_fd=parent_fd)
                except FileExistsError:
                    continue
                quarantine_fd = _same_state_os.open(
                    name,
                    directory_flags,
                    dir_fd=parent_fd,
                )
                held = _same_state_os.fstat(quarantine_fd)
                current = _same_state_os.stat(
                    name,
                    dir_fd=parent_fd,
                    follow_symlinks=False,
                )
                if (not _same_state_stat.S_ISDIR(held.st_mode)
                        or held.st_uid != _same_state_os.getuid()
                        or _same_state_stat.S_IMODE(held.st_mode) != 0o700
                        or _same_state_signature(held)
                        != _same_state_signature(current)):
                    _same_state_os.close(quarantine_fd)
                    _same_state_refuse(
                        label,
                        f\"private quarantine authority is invalid at {name}\",
                    )
                self.fd = quarantine_fd
                self.name = name
                self.signature = _same_state_signature(held)
                self.verify()
                return
            _same_state_refuse(label, \"private quarantine allocation failed\")
        except SameStateIsolationRefused:
            raise
        except OSError as error:
            _same_state_refuse(
                label,
                f\"private quarantine creation failed: {error}\",
            )

    def release(self):
        if self.fd >= 0:
            _same_state_os.close(self.fd)
            self.fd = -1

    def verify(self):
        if self.fd < 0 or not self.name:
            _same_state_refuse(self.label, \"private quarantine is unavailable\")
        try:
            if self.authority is not None:
                self.authority()
            parent = _same_state_os.fstat(self.parent_fd)
            held = _same_state_os.fstat(self.fd)
            current = _same_state_os.stat(
                self.name,
                dir_fd=self.parent_fd,
                follow_symlinks=False,
            )
        except SameStateIsolationRefused:
            raise
        except (OSError, RuntimeError) as error:
            _same_state_refuse(
                self.label,
                f\"private quarantine authority changed: {error}\",
            )
        if (self.parent_signature != _same_state_signature(parent)
                or self.signature != _same_state_signature(held)
                or self.signature != _same_state_signature(current)
                or not _same_state_stat.S_ISDIR(held.st_mode)
                or held.st_uid != _same_state_os.getuid()
                or _same_state_stat.S_IMODE(held.st_mode) != 0o700):
            _same_state_refuse(
                self.label,
                f\"private quarantine binding changed at {self.name}\",
            )

    def _rollback_or_retain(
        self,
        slot,
        source_fd,
        source_name,
        moved_pair,
        label,
    ):
        residue = f\"{self.name}/{slot}\"
        identity_text = f\"{moved_pair[0]}:{moved_pair[1]}\"
        quarantine_identity = (
            f\"{self.signature[0]}:{self.signature[1]}\"
            if len(self.signature) >= 2
            else \"unknown\"
        )
        try:
            self.verify()
        except (SameStateIsolationRefused, OSError, RuntimeError) as error:
            _same_state_refuse(
                label,
                f\"rollback authority unavailable: {error}; no deletion attempted; \"
                f\"retained last-known={residue} identity={identity_text} \"
                f\"quarantine_identity={quarantine_identity}\",
            )
        try:
            current = _same_state_os.stat(
                slot,
                dir_fd=self.fd,
                follow_symlinks=False,
            )
        except OSError as error:
            _same_state_refuse(
                label,
                f\"rollback source unavailable: {error}; no deletion attempted; \"
                f\"retained last-known={residue} identity={identity_text} \"
                f\"quarantine_identity={quarantine_identity}\",
            )
        current_pair = _same_state_identity_pair(current)
        if current_pair != moved_pair:
            current_text = f\"{current_pair[0]}:{current_pair[1]}\"
            _same_state_refuse(
                label,
                f\"rollback source was replaced; no deletion attempted; \"
                f\"last-known={residue} current_identity={current_text} \"
                f\"isolated_identity={identity_text} \"
                f\"quarantine_identity={quarantine_identity}\",
            )
        try:
            _same_state_rename_noreplace(
                self.fd,
                slot,
                source_fd,
                source_name,
                label,
            )
        except OSError as error:
            _same_state_refuse(
                label,
                f\"rollback unavailable: {error}; no deletion attempted; \"
                f\"retained {residue} identity={identity_text} \"
                f\"quarantine_identity={quarantine_identity}\",
            )
        try:
            restored = _same_state_os.stat(
                source_name,
                dir_fd=source_fd,
                follow_symlinks=False,
            )
        except OSError as error:
            _same_state_refuse(
                label,
                f\"rollback post-check failed: {error}; no deletion attempted; \"
                f\"restored last-known={source_name} identity={identity_text}\",
            )
        restored_pair = _same_state_identity_pair(restored)
        if restored_pair != moved_pair:
            restored_text = f\"{restored_pair[0]}:{restored_pair[1]}\"
            _same_state_refuse(
                label,
                f\"rollback completed with unexpected source identity={restored_text}; \"
                f\"no deletion attempted; isolated identity={identity_text}\",
            )
        _same_state_refuse(
            label,
            f\"source replacement was rolled back to {source_name} \"
            f\"identity={identity_text} without deletion\",
        )

    def isolate(self, source_fd, source_name, held_fd, expected, label):
        expected_pair = _same_state_expected_pair(expected, label)
        _same_state_require_simple_name(source_name, label)
        try:
            self.verify()
            source_parent_signature = _same_state_signature(
                _same_state_os.fstat(source_fd)
            )
            held = _same_state_os.fstat(held_fd)
            source = _same_state_os.stat(
                source_name,
                dir_fd=source_fd,
                follow_symlinks=False,
            )
        except SameStateIsolationRefused:
            raise
        except OSError as error:
            _same_state_refuse(label, f\"source binding is unavailable: {error}\")
        if (_same_state_identity_pair(held) != expected_pair
                or _same_state_identity_pair(source) != expected_pair):
            _same_state_refuse(
                label,
                \"source fd/path identity changed before quarantine\",
            )
        for _attempt in range(256):
            slot = f\"entry-{_same_state_secrets.token_hex(16)}\"
            try:
                self.verify()
                source_parent_before = _same_state_os.fstat(source_fd)
                held_before = _same_state_os.fstat(held_fd)
                source_before = _same_state_os.stat(
                    source_name,
                    dir_fd=source_fd,
                    follow_symlinks=False,
                )
                if (_same_state_signature(source_parent_before)
                        != source_parent_signature
                        or _same_state_identity_pair(held_before) != expected_pair
                        or _same_state_identity_pair(source_before)
                        != expected_pair):
                    _same_state_refuse(
                        label,
                        \"source parent or identity changed immediately before quarantine\",
                    )
                _same_state_rename_noreplace(
                    source_fd,
                    source_name,
                    self.fd,
                    slot,
                    label,
                )
            except OSError as error:
                if error.errno == _same_state_errno.EEXIST:
                    continue
                _same_state_refuse(
                    label,
                    f\"atomic quarantine transition failed: {error}\",
                )
            binding = SameStateQuarantineBinding(
                self,
                slot,
                held_fd,
                expected_pair,
                label,
                source_fd,
                source_name,
                source_parent_signature,
            )
            # The public boundary is checked immediately after the ownership
            # move.  A new occupant is never a rollback or deletion target.
            binding.verify_source_absent()
            try:
                moved = _same_state_os.stat(
                    slot,
                    dir_fd=self.fd,
                    follow_symlinks=False,
                )
                held_after = _same_state_os.fstat(held_fd)
            except OSError as error:
                _same_state_refuse(
                    label,
                    f\"quarantine post-check failed: {error}; no deletion attempted; \"
                    f\"retained last-known={self.name}/{slot} \"
                    f\"held_identity={expected_pair[0]}:{expected_pair[1]}\",
                )
            moved_pair = _same_state_identity_pair(moved)
            if (moved_pair != expected_pair
                    or _same_state_identity_pair(held_after) != expected_pair):
                self._rollback_or_retain(
                    slot,
                    source_fd,
                    source_name,
                    moved_pair,
                    label,
                )
            binding.verify()
            return binding
        _same_state_refuse(label, \"quarantine slot allocation failed\")

    def finish(self):
        self.verify()
        try:
            if _same_state_os.listdir(self.fd):
                _same_state_refuse(
                    self.label,
                    f\"private quarantine is not empty at {self.name}\",
                )
            old_name = self.name
            for _attempt in range(256):
                rebound = (
                    \".tsuri-owned-quarantine-final-\"
                    f\"{_same_state_secrets.token_hex(16)}\"
                )
                self.verify()
                try:
                    _same_state_rename_noreplace(
                        self.parent_fd,
                        old_name,
                        self.parent_fd,
                        rebound,
                        self.label,
                    )
                except OSError as error:
                    if error.errno == _same_state_errno.EEXIST:
                        continue
                    _same_state_refuse(
                        self.label,
                        f\"private quarantine rebind failed: {error}\",
                    )
                self.name = rebound
                current = _same_state_os.stat(
                    rebound,
                    dir_fd=self.parent_fd,
                    follow_symlinks=False,
                )
                held = _same_state_os.fstat(self.fd)
                if (self.signature != _same_state_signature(current)
                        or self.signature != _same_state_signature(held)):
                    try:
                        _same_state_rename_noreplace(
                            self.parent_fd,
                            rebound,
                            self.parent_fd,
                            old_name,
                            self.label,
                        )
                        restored = _same_state_os.stat(
                            old_name,
                            dir_fd=self.parent_fd,
                            follow_symlinks=False,
                        )
                        if self.signature != _same_state_signature(restored):
                            restored_pair = _same_state_identity_pair(restored)
                            _same_state_refuse(
                                self.label,
                                f\"private quarantine rollback identity changed; \"
                                f\"no deletion attempted; last-known={old_name} \"
                                f\"current_identity={restored_pair[0]}:{restored_pair[1]} \"
                                f\"held_identity={self.signature[0]}:{self.signature[1]}\",
                            )
                        self.name = old_name
                        _same_state_refuse(
                            self.label,
                            f\"private quarantine mismatch was rolled back to {old_name} \"
                            f\"identity={self.signature[0]}:{self.signature[1]} \"
                            f\"without deletion\",
                        )
                    except SameStateIsolationRefused:
                        raise
                    except OSError as error:
                        current_pair = _same_state_identity_pair(current)
                        _same_state_refuse(
                            self.label,
                            f\"private quarantine rollback unavailable: {error}; \"
                            f\"no deletion attempted; retained last-known={rebound} \"
                            f\"current_identity={current_pair[0]}:{current_pair[1]} \"
                            f\"held_identity={self.signature[0]}:{self.signature[1]}\",
                        )
                self.verify()
                _same_state_os.rmdir(self.name, dir_fd=self.parent_fd)
                try:
                    _same_state_os.stat(
                        self.name,
                        dir_fd=self.parent_fd,
                        follow_symlinks=False,
                    )
                except FileNotFoundError:
                    _same_state_os.fsync(self.parent_fd)
                    self.name = \"\"
                    self.release()
                    return
                _same_state_refuse(
                    self.label,
                    \"private quarantine basename survived final retirement\",
                )
            _same_state_refuse(
                self.label,
                \"private quarantine final rebind allocation failed\",
            )
        except SameStateIsolationRefused:
            raise
        except OSError as error:
            _same_state_refuse(
                self.label,
                f\"private quarantine retirement failed: {error}\",
            )


class SameStateQuarantineBinding:
    def __init__(
        self,
        manager,
        slot,
        held_fd,
        expected_pair,
        label,
        source_fd,
        source_name,
        source_parent_signature,
    ):
        self.manager = manager
        self.slot = slot
        self.held_fd = held_fd
        self.expected_pair = expected_pair
        self.label = label
        # Borrowed capabilities remain owned by the cleanup caller.
        self.source_fd = source_fd
        self.source_name = source_name
        self.source_parent_signature = source_parent_signature
        self.active = True

    def verify_source_absent(self):
        try:
            source_parent = _same_state_os.fstat(self.source_fd)
        except OSError as error:
            _same_state_refuse(
                self.label,
                f\"public source parent fd is unavailable: {error}; \"
                f\"refusing further cleanup\",
            )
        if (_same_state_signature(source_parent)
                != self.source_parent_signature):
            _same_state_refuse(
                self.label,
                \"public source parent fd identity changed; \"
                \"refusing further cleanup\",
            )
        try:
            replacement = _same_state_os.stat(
                self.source_name,
                dir_fd=self.source_fd,
                follow_symlinks=False,
            )
        except FileNotFoundError:
            return
        except OSError as error:
            _same_state_refuse(
                self.label,
                f\"public source basename absence is indeterminate: {error}; \"
                f\"refusing further cleanup\",
            )
        replacement_pair = _same_state_identity_pair(replacement)
        _same_state_refuse(
            self.label,
            f\"public source basename was reoccupied at {self.source_name}; \"
            f\"replacement_identity={replacement_pair[0]}:{replacement_pair[1]}; \"
            f\"replacement was not renamed or deleted\",
        )

    def verify(self):
        self.verify_source_absent()
        if not self.active:
            _same_state_refuse(self.label, \"quarantine binding is retired\")
        self.manager.verify()
        try:
            held = _same_state_os.fstat(self.held_fd)
            current = _same_state_os.stat(
                self.slot,
                dir_fd=self.manager.fd,
                follow_symlinks=False,
            )
        except OSError as error:
            _same_state_refuse(
                self.label,
                f\"quarantine basename binding is unavailable: {error}\",
            )
        if (_same_state_identity_pair(held) != self.expected_pair
                or _same_state_identity_pair(current) != self.expected_pair):
            _same_state_refuse(
                self.label,
                f\"quarantine basename no longer binds held fd at {self.manager.name}/{self.slot}\",
            )

    def rebind(self):
        self.verify()
        old_slot = self.slot
        for _attempt in range(256):
            rebound = f\"retire-{_same_state_secrets.token_hex(16)}\"
            self.verify()
            try:
                _same_state_rename_noreplace(
                    self.manager.fd,
                    old_slot,
                    self.manager.fd,
                    rebound,
                    self.label,
                )
            except OSError as error:
                if error.errno == _same_state_errno.EEXIST:
                    continue
                _same_state_refuse(
                    self.label,
                    f\"quarantine basename rebind failed: {error}\",
                )
            try:
                moved = _same_state_os.stat(
                    rebound,
                    dir_fd=self.manager.fd,
                    follow_symlinks=False,
                )
                held = _same_state_os.fstat(self.held_fd)
            except OSError as error:
                _same_state_refuse(
                    self.label,
                    f\"rebound quarantine post-check failed: {error}; \"
                    f\"no deletion attempted; retained last-known=\"
                    f\"{self.manager.name}/{rebound} \"
                    f\"held_identity={self.expected_pair[0]}:{self.expected_pair[1]}\",
                )
            moved_pair = _same_state_identity_pair(moved)
            if (moved_pair != self.expected_pair
                    or _same_state_identity_pair(held) != self.expected_pair):
                self.manager._rollback_or_retain(
                    rebound,
                    self.manager.fd,
                    old_slot,
                    moved_pair,
                    self.label,
                )
            self.slot = rebound
            self.verify()
            return
        _same_state_refuse(self.label, \"quarantine rebind allocation failed\")

    def unlink(self):
        self.rebind()
        self.verify()
        slot = self.slot
        try:
            _same_state_os.unlink(slot, dir_fd=self.manager.fd)
        except OSError as error:
            _same_state_refuse(
                self.label,
                f\"private quarantine unlink failed: {error}\",
            )
        self.active = False
        # This is the success linearization for this public basename.  A later
        # external creation is a new event and is intentionally not tracked.
        self.verify_source_absent()

    def rmdir(self):
        self.rebind()
        self.verify()
        try:
            if _same_state_os.listdir(self.held_fd):
                _same_state_refuse(
                    self.label,
                    \"quarantined directory is not empty\",
                )
            self.verify()
            slot = self.slot
            _same_state_os.rmdir(slot, dir_fd=self.manager.fd)
        except SameStateIsolationRefused:
            raise
        except OSError as error:
            _same_state_refuse(
                self.label,
                f\"private quarantine rmdir failed: {error}\",
            )
        self.active = False
        # This is the success linearization for this public basename.  A later
        # external creation is a new event and is intentionally not tracked.
        self.verify_source_absent()


def same_state_retire_exact_file(
    parent_fd,
    name,
    held_fd,
    expected,
    label,
    authority=None,
):
    manager = SameStatePrivateQuarantine(parent_fd, label, authority)
    try:
        binding = manager.isolate(
            parent_fd,
            name,
            held_fd,
            expected,
            label,
        )
        binding.unlink()
        binding.verify_source_absent()
        manager.finish()
        binding.verify_source_absent()
    finally:
        manager.release()


same_state_require_atomic_noreplace()
"""

def signature(value):
    return (
        f"{value.st_dev}:{value.st_ino}:{value.st_uid}:"
        f"{stat.S_IMODE(value.st_mode):04o}"
    )

if not probe_mode:
    result = subprocess.run(
        [sys.executable, "-", *target_args],
        input=atomic_prelude + source,
        check=False,
    )
    status = result.returncode if result.returncode >= 0 else 128 - result.returncode
    raise SystemExit(status)

expected = {
    "root": os.environ["TSURI_TITLE_EXTERIOR_RESOURCE_PROBE_ROOT_SIGNATURE"],
    "parent": os.environ["TSURI_TITLE_EXTERIOR_RESOURCE_PROBE_PARENT_SIGNATURE"],
    "private": os.environ["TSURI_TITLE_EXTERIOR_RESOURCE_PROBE_PRIVATE_SIGNATURE"],
    "ancestor": os.environ["TSURI_TITLE_EXTERIOR_RESOURCE_PROBE_ANCESTOR_SIGNATURE"],
}
ancestor_fd = private_fd = parent_fd = root_fd = -1

def assert_authority():
    values = {
        "ancestor": os.fstat(ancestor_fd),
        "private": os.fstat(private_fd),
        "parent": os.fstat(parent_fd),
        "root": os.fstat(root_fd),
    }
    paths = {
        "ancestor": os.stat("/", follow_symlinks=False),
        "private": os.stat("private", dir_fd=ancestor_fd, follow_symlinks=False),
        "parent": os.stat("tmp", dir_fd=private_fd, follow_symlinks=False),
        "root": os.stat(root_path.name, dir_fd=parent_fd, follow_symlinks=False),
    }
    if any(
        not stat.S_ISDIR(values[name].st_mode)
        or signature(values[name]) != expected[name]
        or signature(paths[name]) != expected[name]
        for name in expected
    ):
        raise RuntimeError("resource probe held authority changed")

status = 125
post_ok = False
try:
    ancestor_fd = os.open("/", directory_flags)
    private_fd = os.open("private", directory_flags, dir_fd=ancestor_fd)
    parent_fd = os.open("tmp", directory_flags, dir_fd=private_fd)
    root_fd = os.open(root_path.name, directory_flags, dir_fd=parent_fd)
    assert_authority()
    fd_prelude = b"""import os as _resource_probe_os
import sys as _resource_probe_sys
if (_resource_probe_sys.argv[1:2] != [\"--tsuri-resource-probe-fds\"]
        or len(_resource_probe_sys.argv) < 5):
    raise SystemExit(125)
_RESOURCE_PROBE_FDS = tuple(
    int(_resource_probe_value)
    for _resource_probe_value in _resource_probe_sys.argv[2:5]
)
del _resource_probe_sys.argv[1:5]
for _resource_probe_fd in _RESOURCE_PROBE_FDS:
    _resource_probe_os.set_inheritable(_resource_probe_fd, False)
del _resource_probe_fd
"""
    result = subprocess.run(
        [
            sys.executable,
            "-",
            "--tsuri-resource-probe-fds",
            str(root_fd),
            str(parent_fd),
            str(ancestor_fd),
            *target_args,
        ],
        input=atomic_prelude + fd_prelude + source,
        pass_fds=(root_fd, parent_fd, ancestor_fd),
        check=False,
    )
    status = result.returncode if result.returncode >= 0 else 128 - result.returncode
except Exception as error:
    print(f"same-state resource probe broker failed: {error}", file=sys.stderr)
    status = 125
finally:
    try:
        if min(ancestor_fd, private_fd, parent_fd, root_fd) >= 0:
            assert_authority()
            post_ok = True
    except Exception:
        post_ok = False
    for descriptor in (root_fd, parent_fd, private_fd, ancestor_fd):
        if descriptor >= 0:
            os.close(descriptor)
if not post_ok:
    raise SystemExit(125)
raise SystemExit(status)
' "${resource_probe_root:-}" "$RESOURCE_PROBE" "$@"
}

resource_probe_assert_held_authority() {
	[[ -n "$RESOURCE_PROBE" ]] || return 0
	resource_probe_python "$resource_probe_root" <<'PY'
import os
import stat
import sys
from pathlib import Path

root_path = Path(sys.argv[1])
root_fd, parent_fd, ancestor_fd = _RESOURCE_PROBE_FDS
expected_root = os.environ["TSURI_TITLE_EXTERIOR_RESOURCE_PROBE_ROOT_IDENTITY"]
expected_parent = os.environ["TSURI_TITLE_EXTERIOR_RESOURCE_PROBE_PARENT_IDENTITY"]
expected_ancestor = os.environ["TSURI_TITLE_EXTERIOR_RESOURCE_PROBE_ANCESTOR_IDENTITY"]
directory_flag = getattr(os, "O_DIRECTORY", 0)
nofollow = getattr(os, "O_NOFOLLOW", 0)
nonblock = getattr(os, "O_NONBLOCK", 0)
cloexec = getattr(os, "O_CLOEXEC", 0)
private_fd = -1


def identity(value):
    return f"{value.st_dev}:{value.st_ino}"


try:
    root_value = os.fstat(root_fd)
    parent_value = os.fstat(parent_fd)
    ancestor_value = os.fstat(ancestor_fd)
    private_fd = os.open(
        "private",
        os.O_RDONLY | directory_flag | nofollow | nonblock | cloexec,
        dir_fd=ancestor_fd,
    )
    parent_path_value = os.stat("tmp", dir_fd=private_fd, follow_symlinks=False)
    root_path_value = os.stat(root_path.name, dir_fd=parent_fd, follow_symlinks=False)
    if (identity(root_value) != expected_root
            or identity(parent_value) != expected_parent
            or identity(ancestor_value) != expected_ancestor
            or identity(parent_path_value) != expected_parent
            or identity(root_path_value) != expected_root
            or not stat.S_ISDIR(root_value.st_mode)
            or root_value.st_uid != os.getuid()
            or stat.S_IMODE(root_value.st_mode) != 0o700):
        raise SystemExit(125)
finally:
    if private_fd >= 0:
        os.close(private_fd)
PY
}

if [[ -z "$RESOURCE_PROBE" && "$TITLE_EXTERIOR_EVIDENCE_LOCK_DIR" != "/private/tmp/tsuri_title_exterior_evidence_publish.lock" ]] && ! title_exterior_is_owned_fixture_worktree "$ROOT" "$fixture_lock_root"; then
	echo "canonical repository same-state capture cannot override the production evidence lock path" >&2
	exit 125
fi
BASELINE_REF="7d3f159e70bcfea4f94d54871afe7c140c766007"
GODOT_BIN="${GODOT_BIN:-/Applications/Godot.app/Contents/MacOS/Godot}"
EVIDENCE_DIR="$ROOT/docs/qa/evidence/title"
CAPTURE_HARNESS_PATH="tools/title_preview.gd"
SAME_STATE_FOCUSED="${TSURI_TITLE_EXTERIOR_SAME_STATE_FOCUSED:-0}"
WORKTREE_STATUS=""
if [[ "$SAME_STATE_FOCUSED" == "1" && -z "$RESOURCE_PROBE" ]]; then
	focused_fixture_root="${TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT:-}"
	title_exterior_is_owned_fixture_worktree "$ROOT" "$focused_fixture_root" || {
		echo "same-state focused mode requires an owned fixture worktree" >&2
		exit 125
	}
fi
if [[ "$SAME_STATE_FOCUSED" != "1" && -z "$RESOURCE_PROBE" ]]; then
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
stage_precreate_complete_gate="${TSURI_TITLE_EXTERIOR_STAGE_PRECREATE_COMPLETE_GATE:-}"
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
active_stage_sid=""
active_stage_command=""
active_stage_wait_consumed=0
active_stage_wait_state="pending"
active_stage_wait_status=125

cleanup_reserved_directory() {
	local path="$1" expected_identity="${2:-}" reservation="${3:-}" anchor="${4:-}" anchor_inode="${5:-}" nonce="${6:-}"
	[[ -n "$path" ]] || return 0
	[[ -n "$reservation" ]] || reservation="$path.reservation"
	resource_probe_python "$path" "$reservation" "$(id -u)" "$expected_identity" "$anchor" "$anchor_inode" "$nonce" <<'PY'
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
probe_enabled = "_RESOURCE_PROBE_FDS" in globals()
probe_root = Path(os.environ.get("TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT", "")) if probe_enabled else None
probe_root_fd, probe_parent_fd, probe_ancestor_fd = (
    _RESOURCE_PROBE_FDS if probe_enabled else (-1, -1, -1)
)
probe_root_identity = os.environ.get("TSURI_TITLE_EXTERIOR_RESOURCE_PROBE_ROOT_IDENTITY", "")
probe_parent_identity = os.environ.get("TSURI_TITLE_EXTERIOR_RESOURCE_PROBE_PARENT_IDENTITY", "")
probe_ancestor_identity = os.environ.get("TSURI_TITLE_EXTERIOR_RESOURCE_PROBE_ANCESTOR_IDENTITY", "")
nofollow = getattr(os, "O_NOFOLLOW", 0)
directory_flag = getattr(os, "O_DIRECTORY", 0)
nonblock = getattr(os, "O_NONBLOCK", 0)
cloexec = getattr(os, "O_CLOEXEC", 0)
cleanup_public_parent_fd = -1
retired_public_bindings = []

def ident(value: os.stat_result) -> str:
    return f"{value.st_dev}:{value.st_ino}"

def fail(message: str) -> None:
    print(f"same-state reserved directory cleanup refused: {message}", file=sys.stderr)
    raise SystemExit(125)


def assert_probe_authority() -> None:
    if not probe_enabled:
        return
    private_fd = -1
    try:
        root_value = os.fstat(probe_root_fd)
        parent_value = os.fstat(probe_parent_fd)
        ancestor_value = os.fstat(probe_ancestor_fd)
        private_fd = os.open(
            "private",
            os.O_RDONLY | directory_flag | nofollow | nonblock | cloexec,
            dir_fd=probe_ancestor_fd,
        )
        parent_path_value = os.stat("tmp", dir_fd=private_fd, follow_symlinks=False)
        root_path_value = os.stat(probe_root.name, dir_fd=probe_parent_fd, follow_symlinks=False)
    except OSError as error:
        fail(f"held probe authority is unavailable: {error}")
    finally:
        if private_fd >= 0:
            os.close(private_fd)
    if (root.parent != probe_root
            or ident(root_value) != probe_root_identity
            or ident(parent_value) != probe_parent_identity
            or ident(ancestor_value) != probe_ancestor_identity
            or ident(parent_path_value) != probe_parent_identity
            or ident(root_path_value) != probe_root_identity
            or not stat.S_ISDIR(root_value.st_mode)
            or root_value.st_uid != expected_uid
            or stat.S_IMODE(root_value.st_mode) != 0o700):
        fail("held probe root/ancestor binding changed")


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


def retire_exact_file(
    parent_fd: int,
    name: str,
    fd: int,
    expected: str,
    label: str,
    directory_binding=None,
) -> None:
    if directory_binding is not None:
        directory_binding.verify()
    binding = get_quarantine_manager().isolate(
        parent_fd,
        name,
        fd,
        expected,
        label,
    )
    binding.unlink()
    binding.verify_source_absent()
    if parent_fd == cleanup_public_parent_fd:
        retired_public_bindings.append(binding)
    os.fsync(parent_fd)


def remove_tree(dir_fd: int, directory_binding) -> None:
    directory_binding.verify()
    for name in sorted(os.listdir(dir_fd)):
        directory_binding.verify()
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
                directory_binding.verify()
                child_binding = get_quarantine_manager().isolate(
                    dir_fd,
                    name,
                    child_fd,
                    ident(child),
                    f"child directory {name!r}",
                )
                child_binding.verify()
                remove_tree(child_fd, child_binding)
                child_binding.verify()
                if os.listdir(child_fd):
                    fail(f"child directory {name!r} is not empty")
                child_binding.verify()
                child_binding.rmdir()
                os.fsync(dir_fd)
            elif stat.S_ISREG(child.st_mode):
                if child.st_nlink != 1 or path_child.st_nlink != 1:
                    fail(f"child regular {name!r} has an unexpected hardlink")
                retire_exact_file(
                    dir_fd,
                    name,
                    child_fd,
                    ident(child),
                    f"child regular {name!r}",
                    directory_binding,
                )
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
assert_probe_authority()
parent_fd = (
    os.dup(probe_root_fd)
    if probe_enabled
    else os.open(root.parent, os.O_RDONLY | directory_flag | nofollow | nonblock | cloexec)
)
cleanup_public_parent_fd = parent_fd
quarantine_manager = None


def get_quarantine_manager():
    global quarantine_manager
    if quarantine_manager is None:
        quarantine_manager = SameStatePrivateQuarantine(
            parent_fd,
            "reserved directory cleanup",
            assert_probe_authority,
        )
    return quarantine_manager


def finish_quarantine_after_public_absence() -> None:
    if quarantine_manager is None:
        return
    for retired_binding in retired_public_bindings:
        retired_binding.verify_source_absent()
    quarantine_manager.finish()
    # This final observation is the cleanup rc=0 linearization.  An external
    # creation after it is a new event and remains untouched.
    for retired_binding in retired_public_bindings:
        retired_binding.verify_source_absent()


root_fd = -1
reservation_fd = -1
anchor_fd = -1
try:
    parent_stat = os.fstat(parent_fd)
    anchor_state = ""
    anchor_root_identity = ""
    anchor_reservation_identity = ""
    anchor_parent_identity = ""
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
        elif anchor_state == "TRANSFERRED" and len(fields) == 9:
            anchor_root_identity = fields[3]
            anchor_reservation_identity = fields[4]
            anchor_parent_identity = fields[8]
            if not re.fullmatch(r"[0-9]+:[0-9]+", anchor_parent_identity):
                fail("transferred anchor parent identity is invalid")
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
            retire_exact_file(
                parent_fd,
                anchor.name,
                anchor_fd,
                anchor_identity_text,
                "pending anchor",
            )
            finish_quarantine_after_public_absence()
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
        if anchor_state == "PENDING":
            if root_fd >= 0:
                fail("pending anchor unexpectedly has a root side effect")
            if reservation_fd >= 0:
                if fields[0] != "PENDING":
                    fail("pending anchor reservation record is invalid")
                current_reservation = os.fstat(reservation_fd)
                current_reservation_path = os.stat(reservation.name, dir_fd=parent_fd, follow_symlinks=False)
                if ident(current_reservation) != ident(current_reservation_path) or current_reservation.st_nlink != 1:
                    fail("pending reservation identity changed")
                retire_exact_file(
                    parent_fd,
                    reservation.name,
                    reservation_fd,
                    ident(current_reservation),
                    "pending reservation",
                )
                os.close(reservation_fd)
                reservation_fd = -1
        if anchor_state == "RESERVED":
            if root_fd >= 0 or reservation_fd < 0 or ident(os.fstat(reservation_fd)) != anchor_reservation_identity:
                fail("reserved anchor is not bound to the reservation")
        if anchor_state in {"ROOT", "TRANSFERRED"}:
            if (root_fd < 0 or reservation_fd < 0
                    or ident(os.fstat(root_fd)) != anchor_root_identity
                    or ident(os.fstat(reservation_fd)) != anchor_reservation_identity):
                fail("root anchor is not bound to the root side effect")
            if anchor_parent_identity and ident(os.fstat(parent_fd)) != anchor_parent_identity:
                fail("transferred anchor parent identity changed")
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
        root_binding = get_quarantine_manager().isolate(
            parent_fd,
            root.name,
            root_fd,
            actual_identity,
            "reserved root",
        )
        root_binding.verify()
        remove_tree(root_fd, root_binding)
        root_binding.verify()
        if os.listdir(root_fd):
            fail("root is not empty after fd-relative cleanup")
        current_parent = os.fstat(parent_fd)
        if ((current_parent.st_dev, current_parent.st_ino)
                != (parent_stat.st_dev, parent_stat.st_ino)):
            fail("parent changed before rmdir")
        root_binding.verify()
        root_binding.rmdir()
        root_binding.verify_source_absent()
        retired_public_bindings.append(root_binding)
        os.fsync(parent_fd)
    if reservation_fd >= 0:
        current_reservation = os.fstat(reservation_fd)
        current_reservation_path = os.stat(reservation.name, dir_fd=parent_fd, follow_symlinks=False)
        if ident(current_reservation) != ident(current_reservation_path):
            fail("reservation changed before retirement")
        retire_exact_file(
            parent_fd,
            reservation.name,
            reservation_fd,
            ident(current_reservation),
            "reservation",
        )
    if anchor_fd >= 0:
        current_anchor = os.fstat(anchor_fd)
        current_anchor_path = os.stat(anchor.name, dir_fd=parent_fd, follow_symlinks=False)
        if ident(current_anchor) != anchor_identity_text or ident(current_anchor_path) != anchor_identity_text:
            fail("anchor changed before retirement")
        retire_exact_file(
            parent_fd,
            anchor.name,
            anchor_fd,
            anchor_identity_text,
            "anchor",
        )
    finish_quarantine_after_public_absence()
finally:
    if quarantine_manager is not None:
        quarantine_manager.release()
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

cleanup_early_phase_pending_barrier_marker() {
	title_exterior_cleanup_barrier_marker_authority
}

assert_barrier_marker_ledger_clear() {
	title_exterior_barrier_marker_ledgers_clear
}

sync_barrier_created_flags_after_authority() {
	title_exterior_barrier_marker_ledgers_clear || return 125
	if [[ "$early_phase_marker_created" == "1" && -n "$early_phase_marker" && ! -e "$early_phase_marker" && ! -L "$early_phase_marker" ]]; then
		early_phase_marker_created=0
	fi
	if [[ "$early_cleanup_marker_created" == "1" && -n "$early_cleanup_marker" && ! -e "$early_cleanup_marker" && ! -L "$early_cleanup_marker" ]]; then
		early_cleanup_marker_created=0
	fi
	if [[ "$resource_root_marker_created" == "1" && -n "$resource_root_marker" && ! -e "$resource_root_marker" && ! -L "$resource_root_marker" ]]; then
		resource_root_marker_created=0
	fi
	if [[ "$stage_spawn_marker_created" == "1" && -n "$stage_spawn_marker" && ! -e "$stage_spawn_marker" && ! -L "$stage_spawn_marker" ]]; then
		stage_spawn_marker_created=0
	fi
	if [[ "$pause_marker_created" == "1" && -n "$pause_marker" && ! -e "$pause_marker" && ! -L "$pause_marker" ]]; then
		pause_marker_created=0
		pause_marker=""
	fi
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
	if ! cleanup_early_phase_pending_barrier_marker; then
		cleanup_failed=1
	elif ! assert_barrier_marker_ledger_clear; then
		cleanup_failed=1
	else
		sync_barrier_created_flags_after_authority || cleanup_failed=1
	fi
	if [[ "$cleanup_failed" == "0" && ( "$title_exterior_barrier_marker_pending" == "1" \
		|| -n "$title_exterior_barrier_marker_path" \
		|| -n "$title_exterior_barrier_marker_tmp" \
		|| -n "$title_exterior_barrier_marker_anchor" ) ]]; then
		cleanup_failed=1
	fi
	# The after-link gate belongs only to the early-phase helper.  Do not let
	# the diagnostic cleanup marker inherit that one-shot gate and wait forever.
	unset TSURI_TITLE_EXTERIOR_BARRIER_AFTER_LINK_GATE
	if [[ "$cleanup_failed" == "0" && -n "$early_cleanup_marker" ]]; then
		if title_exterior_prepare_barrier_marker "$early_cleanup_marker" "$early_cleanup_gate"; then
			title_exterior_copy_barrier_marker_to_hook_ledger || cleanup_failed=1
			early_cleanup_marker_device_inode="$title_exterior_barrier_marker_inode"
			early_cleanup_marker_owner="$title_exterior_barrier_marker_owner"
			early_cleanup_marker_content="$title_exterior_barrier_marker_content"
			if [[ "$cleanup_failed" == "0" ]]; then
				early_cleanup_marker_created=1
				title_exterior_acknowledge_barrier_marker \
					"$title_exterior_barrier_marker_hook_path" \
					"$title_exterior_barrier_marker_hook_tmp" \
					"$title_exterior_barrier_marker_hook_anchor" \
					"$title_exterior_barrier_marker_hook_anchor_inode" \
					"$title_exterior_barrier_marker_hook_nonce" \
					"$title_exterior_barrier_marker_hook_inode" \
					"$title_exterior_barrier_marker_hook_owner" \
					"$title_exterior_barrier_marker_hook_content" || cleanup_failed=1
			fi
			if [[ "$cleanup_failed" == "0" ]]; then
				while [[ -e "$early_cleanup_gate" || -L "$early_cleanup_gate" ]]; do
					sleep 0.05
				done
			fi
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
		if [[ ! -e "$early_phase_marker" && ! -L "$early_phase_marker" && "$title_exterior_barrier_marker_hook_owned" == "0" ]]; then
			early_phase_marker_created=0
		elif [[ -e "$early_phase_marker" && ! -L "$early_phase_marker" ]]; then
			if ! title_exterior_remove_barrier_marker_with_identity \
				"$early_phase_marker" "$early_phase_marker_device_inode" "$early_phase_marker_owner" "$early_phase_marker_content";
			then
				cleanup_failed=1
			else
				title_exterior_clear_barrier_marker_hook_ledger
				early_phase_marker_created=0
			fi
		else
			cleanup_failed=1
		fi
	fi
	if [[ "$early_cleanup_marker_created" == "1" ]]; then
		if [[ ! -e "$early_cleanup_marker" && ! -L "$early_cleanup_marker" && "$title_exterior_barrier_marker_hook_owned" == "0" ]]; then
			early_cleanup_marker_created=0
		elif ! title_exterior_remove_barrier_marker_with_identity \
			"$early_cleanup_marker" "$early_cleanup_marker_device_inode" "$early_cleanup_marker_owner" "$early_cleanup_marker_content";
		then
			cleanup_failed=1
		else
			title_exterior_clear_barrier_marker_hook_ledger
			early_cleanup_marker_created=0
		fi
	fi
	if [[ "$resource_root_marker_created" == "1" && -e "$resource_root_marker" && ! -L "$resource_root_marker" ]]; then
		if ! title_exterior_remove_barrier_marker_with_identity \
			"$resource_root_marker" "$resource_root_marker_device_inode" "$resource_root_marker_owner" "$resource_root_marker_content"; then
			cleanup_failed=1
		else
			resource_root_marker_created=0
			title_exterior_clear_barrier_marker_hook_ledger
		fi
	elif [[ "$resource_root_marker_created" == "1" && ! -e "$resource_root_marker" && ! -L "$resource_root_marker" && "$title_exterior_barrier_marker_hook_owned" == "0" ]]; then
		resource_root_marker_created=0
	fi
	if ! cleanup_early_phase_pending_barrier_marker; then
		cleanup_failed=1
	fi
	if ! title_exterior_pending_supervisor_ledger_clear \
		|| ! title_exterior_barrier_marker_ledgers_clear; then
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
	title_exterior_record_deferred_signal "$signal_status" || {
		title_exterior_deliver_deferred_signal 125
		return
	}
	if title_exterior_signal_delivery_is_deferred; then
		return
	fi
	if [[ "$stage_spawn_registering" == "1" || "$stage_precreate_assigning" == "1" || "$stage_signal_delivery" == "1" ]]; then
		return
	fi
	if ! title_exterior_drain_deferred_signal_if_ready; then
		title_exterior_deliver_deferred_signal 125
	fi
}

title_exterior_deliver_deferred_signal() {
	local signal_status="$1"
	stage_signal_delivery=1
	if [[ "$stage_cleanup_ready" == "1" ]]; then
		cleanup_capture "$signal_status"
	else
		early_cleanup_capture "$signal_status"
	fi
}

title_exterior_deferred_signal_delivery_permitted() {
	[[ "$stage_spawn_registering" == "0" \
		&& "$stage_precreate_assigning" == "0" \
		&& "$stage_signal_delivery" == "0" \
		&& "$active_stage_wait_state" != "in_progress" ]]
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
validate_pause_path gate "$stage_precreate_complete_gate"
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

resource_probe_reserve_owned_directory() {
	local destination="$1" prefix="$2" prefix_base nonce output
	local candidate_name candidate_inode reservation_name anchor_name anchor_inode
	[[ -n "$RESOURCE_PROBE" ]] || return 125
	prefix_base="$(basename "$prefix")"
	[[ "$prefix" == "$resource_probe_root/$prefix_base" \
		&& "$prefix_base" =~ ^[A-Za-z0-9._-]+$ ]] || return 125
	nonce="$(python3 -c 'import secrets; print(secrets.token_hex(16))')" || return 125
	[[ "$nonce" =~ ^[0-9a-f]{32}$ ]] || return 125
	output="$(
		resource_probe_python "$prefix_base" "$nonce" <<'PY'
import os
import re
import secrets
import stat
import sys
import time
from pathlib import Path

prefix, nonce = sys.argv[1:]
uid = os.getuid()
root_path = Path(os.environ["TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT"])
root_fd, parent_fd, ancestor_fd = _RESOURCE_PROBE_FDS
expected_root = os.environ["TSURI_TITLE_EXTERIOR_RESOURCE_PROBE_ROOT_IDENTITY"]
expected_parent = os.environ["TSURI_TITLE_EXTERIOR_RESOURCE_PROBE_PARENT_IDENTITY"]
expected_ancestor = os.environ["TSURI_TITLE_EXTERIOR_RESOURCE_PROBE_ANCESTOR_IDENTITY"]
directory_flag = getattr(os, "O_DIRECTORY", 0)
nofollow = getattr(os, "O_NOFOLLOW", 0)
nonblock = getattr(os, "O_NONBLOCK", 0)
cloexec = getattr(os, "O_CLOEXEC", 0)
read_flags = os.O_RDONLY | nofollow | nonblock | cloexec


def identity(value):
    return f"{value.st_dev}:{value.st_ino}"


def fail(message):
    print(f"same-state resource reserve refused: {message}", file=sys.stderr)
    raise RuntimeError(message)


def assert_authority():
    private_fd = -1
    try:
        root_value = os.fstat(root_fd)
        parent_value = os.fstat(parent_fd)
        ancestor_value = os.fstat(ancestor_fd)
        private_fd = os.open(
            "private",
            os.O_RDONLY | directory_flag | nofollow | nonblock | cloexec,
            dir_fd=ancestor_fd,
        )
        parent_path_value = os.stat("tmp", dir_fd=private_fd, follow_symlinks=False)
        root_path_value = os.stat(root_path.name, dir_fd=parent_fd, follow_symlinks=False)
    except OSError as error:
        fail(f"held authority is unavailable: {error}")
    finally:
        if private_fd >= 0:
            os.close(private_fd)
    if (identity(root_value) != expected_root
            or identity(parent_value) != expected_parent
            or identity(ancestor_value) != expected_ancestor
            or identity(parent_path_value) != expected_parent
            or identity(root_path_value) != expected_root
            or not stat.S_ISDIR(root_value.st_mode)
            or root_value.st_uid != uid
            or stat.S_IMODE(root_value.st_mode) != 0o700):
        fail("held root/ancestor pathname binding changed")


def exact_file(fd, name, expected_identity):
    value = os.fstat(fd)
    path_value = os.stat(name, dir_fd=root_fd, follow_symlinks=False)
    return (
        stat.S_ISREG(value.st_mode)
        and value.st_uid == uid
        and stat.S_IMODE(value.st_mode) == 0o600
        and value.st_nlink == 1
        and path_value.st_nlink == 1
        and identity(value) == expected_identity
        and identity(path_value) == expected_identity
    )


def write_record(fd, name, expected_identity, record):
    assert_authority()
    if not exact_file(fd, name, expected_identity):
        fail(f"{name} identity changed before write")
    os.ftruncate(fd, 0)
    os.lseek(fd, 0, os.SEEK_SET)
    os.write(fd, (record + "\n").encode("ascii"))
    os.fsync(fd)
    os.fsync(root_fd)


def wait_gate(env_name):
    requested = os.environ.get(env_name, "")
    if not requested:
        return
    gate = Path(requested)
    if (gate.parent != root_path
            or not re.fullmatch(r"[A-Za-z0-9._-]+", gate.name)):
        fail(f"{env_name} is outside the held root")
    assert_authority()
    gate_fd = os.open(gate.name, os.O_WRONLY | nofollow | nonblock | cloexec, dir_fd=root_fd)
    try:
        gate_value = os.fstat(gate_fd)
        gate_path_value = os.stat(gate.name, dir_fd=root_fd, follow_symlinks=False)
        gate_identity = identity(gate_value)
        if (not stat.S_ISREG(gate_value.st_mode)
                or gate_value.st_uid != uid
                or gate_value.st_nlink != 1
                or gate_path_value.st_nlink != 1
                or identity(gate_path_value) != gate_identity):
            fail(f"{env_name} identity is invalid")
        assert_authority()
        os.ftruncate(gate_fd, 0)
        os.write(gate_fd, f"{os.getpid()}\n".encode("ascii"))
        os.fsync(gate_fd)
        os.fsync(root_fd)
    finally:
        os.close(gate_fd)
    while True:
        try:
            current = os.stat(gate.name, dir_fd=root_fd, follow_symlinks=False)
        except FileNotFoundError:
            break
        if identity(current) != gate_identity or not stat.S_ISREG(current.st_mode):
            fail(f"{env_name} was replaced")
        time.sleep(0.05)


if not re.fullmatch(r"[A-Za-z0-9._-]+", prefix):
    raise SystemExit(125)
if not re.fullmatch(r"[0-9a-f]{32}", nonce):
    raise SystemExit(125)

anchor_fd = reservation_fd = candidate_fd = -1
anchor_identity = reservation_identity = candidate_identity = ""
success = False
candidate_name = reservation_name = anchor_name = ""
try:
    assert_authority()
    for _attempt in range(256):
        candidate_name = f"{prefix}.{os.getppid()}.{secrets.token_hex(8)}"
        reservation_name = f"{candidate_name}.reservation"
        anchor_name = f"{candidate_name}.anchor"
        try:
            assert_authority()
            anchor_fd = os.open(
                anchor_name,
                os.O_RDWR | os.O_CREAT | os.O_EXCL | nofollow | nonblock | cloexec,
                0o600,
                dir_fd=root_fd,
            )
            break
        except FileExistsError:
            anchor_fd = -1
    else:
        fail("could not allocate an exact candidate")
    anchor_value = os.fstat(anchor_fd)
    anchor_identity = identity(anchor_value)
    if not exact_file(anchor_fd, anchor_name, anchor_identity):
        fail("new anchor identity is invalid")
    write_record(anchor_fd, anchor_name, anchor_identity, f"PENDING\t{nonce}\t{candidate_name}")

    assert_authority()
    reservation_fd = os.open(
        reservation_name,
        os.O_RDWR | os.O_CREAT | os.O_EXCL | nofollow | nonblock | cloexec,
        0o600,
        dir_fd=root_fd,
    )
    reservation_identity = identity(os.fstat(reservation_fd))
    if not exact_file(reservation_fd, reservation_name, reservation_identity):
        fail("new reservation identity is invalid")
    write_record(reservation_fd, reservation_name, reservation_identity, f"PENDING\t{candidate_name}\t{uid}")
    write_record(
        anchor_fd,
        anchor_name,
        anchor_identity,
        f"RESERVED\t{nonce}\t{candidate_name}\t{reservation_identity}\t{uid}",
    )
    wait_gate("TSURI_TITLE_EXTERIOR_ROOT_AFTER_RESERVATION_GATE")

    assert_authority()
    os.mkdir(candidate_name, 0o700, dir_fd=root_fd)
    candidate_fd = os.open(
        candidate_name,
        os.O_RDONLY | directory_flag | nofollow | nonblock | cloexec,
        dir_fd=root_fd,
    )
    candidate_value = os.fstat(candidate_fd)
    candidate_path_value = os.stat(candidate_name, dir_fd=root_fd, follow_symlinks=False)
    candidate_identity = identity(candidate_value)
    if (not stat.S_ISDIR(candidate_value.st_mode)
            or candidate_value.st_uid != uid
            or stat.S_IMODE(candidate_value.st_mode) != 0o700
            or candidate_value.st_nlink < 2
            or identity(candidate_path_value) != candidate_identity):
        fail("new reserved root identity is invalid")
    write_record(
        anchor_fd,
        anchor_name,
        anchor_identity,
        f"ROOT\t{nonce}\t{candidate_name}\t{candidate_identity}\t"
        f"{reservation_identity}\t{uid}\t0700\t{candidate_value.st_nlink}",
    )
    wait_gate("TSURI_TITLE_EXTERIOR_ROOT_AFTER_MKDIR_GATE")
    write_record(
        reservation_fd,
        reservation_name,
        reservation_identity,
        f"READY\t{candidate_name}\t{candidate_identity}\t{uid}\t"
        f"0700\t{candidate_value.st_nlink}\t1",
    )
    wait_gate("TSURI_TITLE_EXTERIOR_ROOT_BEFORE_TRANSFER_GATE")
    assert_authority()
    current_candidate = os.fstat(candidate_fd)
    current_candidate_path = os.stat(candidate_name, dir_fd=root_fd, follow_symlinks=False)
    if (identity(current_candidate) != candidate_identity
            or identity(current_candidate_path) != candidate_identity):
        fail("reserved root changed before transfer")
    write_record(
        anchor_fd,
        anchor_name,
        anchor_identity,
        f"TRANSFERRED\t{nonce}\t{candidate_name}\t{candidate_identity}\t"
        f"{reservation_identity}\t{uid}\t0700\t{current_candidate.st_nlink}\t"
        f"{identity(os.fstat(root_fd))}",
    )
    assert_authority()
    print(
        f"{candidate_name}\t{candidate_identity}\t{reservation_name}\t"
        f"{anchor_name}\t{anchor_identity}"
    )
    success = True
finally:
    for descriptor in (candidate_fd, reservation_fd, anchor_fd):
        if descriptor >= 0:
            os.close(descriptor)
    if not success:
        raise SystemExit(125)
PY
	)" || return 125
	IFS=$'\t' read -r \
		candidate_name candidate_inode reservation_name anchor_name anchor_inode \
		_resource_probe_reserve_extra <<<"$output"
	[[ "$candidate_name" =~ ^[A-Za-z0-9._-]+$ \
		&& "$candidate_inode" =~ ^[0-9]+:[0-9]+$ \
		&& "$reservation_name" == "$candidate_name.reservation" \
		&& "$anchor_name" == "$candidate_name.anchor" \
		&& "$anchor_inode" =~ ^[0-9]+:[0-9]+$ \
		&& -z "${_resource_probe_reserve_extra:-}" ]] || return 125
	printf -v "$destination" '%s' "$resource_probe_root/$candidate_name"
	printf -v "${destination}_inode" '%s' "$candidate_inode"
	printf -v "${destination}_reservation" '%s' "$resource_probe_root/$reservation_name"
	printf -v "${destination}_anchor" '%s' "$resource_probe_root/$anchor_name"
	printf -v "${destination}_anchor_inode" '%s' "$anchor_inode"
	printf -v "${destination}_nonce" '%s' "$nonce"
	printf -v "${destination}_parent_inode" '%s' "$RESOURCE_PROBE_ROOT_IDENTITY"
}

reserve_owned_directory() {
	local destination="$1" prefix="$2" candidate reservation anchor nonce anchor_inode candidate_inode candidate_parent_inode parent_destination
	if [[ -n "$RESOURCE_PROBE" ]]; then
		resource_probe_reserve_owned_directory "$destination" "$prefix"
		return $?
	fi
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
	if ! title_exterior_create_durable_anchor_into anchor_inode "$anchor" "$anchor_record" "$candidate" "$reservation" "${destination}_inode"; then
		return 125
	fi
	printf -v "${destination}_anchor_inode" '%s' "$anchor_inode"
	parent_destination="anchor_inode_parent_inode"
	candidate_parent_inode="${!parent_destination}"
	[[ "$candidate_parent_inode" =~ ^[0-9]+:[0-9]+$ ]] || return 125
	local root_destination="${destination}_inode"
	candidate_inode="${!root_destination}"
	[[ "$candidate_inode" =~ ^[0-9]+:[0-9]+$ ]] || return 125
	printf -v "${destination}_inode" '%s' "$candidate_inode"
	return 0
	# reserve-root mode is completed by the single durable-anchor supervisor above.
}

if [[ "${TSURI_TITLE_EXTERIOR_RESOURCE_PROBE:-}" == "reserve-root" ]]; then
	fixture_root_path="${TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT:-}"
	title_exterior_is_owned_fixture_root "$fixture_root_path" || exit 125
	resource_probe_assert_held_authority || exit 125
	if reserve_owned_directory capture_root "$fixture_root_path/tsuri_title_exterior_probe"; then
		_resource_probe_helper_status=0
	else
		_resource_probe_helper_status=$?
	fi
	if ! resource_probe_assert_held_authority; then
		exit 125
	fi
	[[ "$_resource_probe_helper_status" == "0" ]] || exit "$_resource_probe_helper_status"
	printf '%s\t%s\t%s\t%s\t%s\n' "$capture_root" "$capture_root_reservation" "$capture_root_anchor" "$capture_root_anchor_inode" "$capture_root_nonce"
	exit 0
fi
if [[ "${TSURI_TITLE_EXTERIOR_RESOURCE_PROBE:-}" == "reserve-home" ]]; then
	fixture_root_path="${TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT:-}"
	title_exterior_is_owned_fixture_root "$fixture_root_path" || exit 125
	resource_probe_assert_held_authority || exit 125
	if reserve_owned_directory baseline_home "$fixture_root_path/tsuri_title_exterior_baseline_home"; then
		_resource_probe_helper_status=0
	else
		_resource_probe_helper_status=$?
	fi
	if ! resource_probe_assert_held_authority; then
		exit 125
	fi
	[[ "$_resource_probe_helper_status" == "0" ]] || exit "$_resource_probe_helper_status"
	printf '%s\t%s\t%s\t%s\t%s\t%s\n' \
		"$baseline_home" "$baseline_home_inode" "$baseline_home_reservation" \
		"$baseline_home_anchor" "$baseline_home_anchor_inode" "$baseline_home_nonce"
	exit 0
fi
if [[ "${TSURI_TITLE_EXTERIOR_RESOURCE_PROBE:-}" == "cleanup-root" ]]; then
	resource_probe_assert_held_authority || exit 125
	if cleanup_reserved_directory "$1" "$2" "$3" "$4" "$5" "$6"; then
		_resource_probe_helper_status=0
	else
		_resource_probe_helper_status=$?
	fi
	if ! resource_probe_assert_held_authority; then
		exit 125
	fi
	exit "$_resource_probe_helper_status"
fi

prepare_resource_root_hook() {
	[[ -n "$resource_root_marker" ]] || return 0
	title_exterior_prepare_barrier_marker "$resource_root_marker" "$resource_root_gate" || return 125
	title_exterior_copy_barrier_marker_to_hook_ledger || return 125
	resource_root_marker_device_inode="$title_exterior_barrier_marker_inode"
	resource_root_marker_owner="$title_exterior_barrier_marker_owner"
	resource_root_marker_content="$title_exterior_barrier_marker_content"
	resource_root_marker_created=1
	title_exterior_acknowledge_barrier_marker \
		"$title_exterior_barrier_marker_hook_path" \
		"$title_exterior_barrier_marker_hook_tmp" \
		"$title_exterior_barrier_marker_hook_anchor" \
		"$title_exterior_barrier_marker_hook_anchor_inode" \
		"$title_exterior_barrier_marker_hook_nonce" \
		"$title_exterior_barrier_marker_hook_inode" \
		"$title_exterior_barrier_marker_hook_owner" \
		"$title_exterior_barrier_marker_hook_content"
}

wait_resource_root_hook() {
	local attempt
	[[ "$resource_root_marker_created" == "1" ]] || return 0
	if [[ ! -e "$resource_root_marker" && ! -L "$resource_root_marker" ]] && title_exterior_barrier_marker_ledgers_clear; then
		resource_root_marker_created=0
		return 0
	fi
	for attempt in $(seq 1 600); do
		if [[ ! -e "$resource_root_gate" && ! -L "$resource_root_gate" ]]; then
			if ! title_exterior_remove_barrier_marker_with_identity \
				"$resource_root_marker" "$resource_root_marker_device_inode" "$resource_root_marker_owner" "$resource_root_marker_content"; then
				return 125
			fi
				resource_root_marker_created=0
				title_exterior_clear_barrier_marker_hook_ledger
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
	# Early phase uses the common pending -> retired -> acknowledged state
	# machine.  While the helper owns the pending ledger, signal cleanup removes
	# only the exact temp/marker/anchor pair; after return the marker is nlink=1.
	title_exterior_prepare_barrier_marker "$early_phase_marker" "$early_phase_gate" || return 125
	title_exterior_copy_barrier_marker_to_hook_ledger || return 125
	early_phase_marker_device_inode="$title_exterior_barrier_marker_inode"
	early_phase_marker_owner="$title_exterior_barrier_marker_owner"
	early_phase_marker_content="$title_exterior_barrier_marker_content"
	early_phase_marker_created=1
	title_exterior_acknowledge_barrier_marker \
		"$title_exterior_barrier_marker_hook_path" \
		"$title_exterior_barrier_marker_hook_tmp" \
		"$title_exterior_barrier_marker_hook_anchor" \
		"$title_exterior_barrier_marker_hook_anchor_inode" \
		"$title_exterior_barrier_marker_hook_nonce" \
		"$title_exterior_barrier_marker_hook_inode" \
		"$title_exterior_barrier_marker_hook_owner" \
		"$title_exterior_barrier_marker_hook_content"
}

wait_early_phase_hook() {
	local attempt
	[[ "$early_phase_marker_created" == "1" ]] || return 0
	if [[ ! -e "$early_phase_marker" && ! -L "$early_phase_marker" ]] && title_exterior_barrier_marker_ledgers_clear; then
		early_phase_marker_created=0
		return 0
	fi
	for attempt in $(seq 1 600); do
		if [[ ! -e "$early_phase_gate" && ! -L "$early_phase_gate" ]]; then
			if ! title_exterior_remove_barrier_marker_with_identity \
				"$early_phase_marker" "$early_phase_marker_device_inode" "$early_phase_marker_owner" "$early_phase_marker_content";
			then
				return 125
			fi
				early_phase_marker_created=0
				title_exterior_clear_barrier_marker_hook_ledger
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
	if ! title_exterior_cleanup_barrier_marker_authority; then
		cleanup_failed=1
	elif ! assert_barrier_marker_ledger_clear; then
		cleanup_failed=1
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
	if [[ "$early_phase_marker_created" == "1" && -e "$early_phase_marker" && ! -L "$early_phase_marker" ]]; then
		if ! title_exterior_remove_barrier_marker_with_identity \
			"$early_phase_marker" "$early_phase_marker_device_inode" "$early_phase_marker_owner" "$early_phase_marker_content";
		then
			cleanup_failed=1
		fi
	fi
	[[ "$cleanup_failed" == "0" ]]
}

prepare_stage_spawn_hook() {
	[[ -n "$stage_spawn_marker" ]] || return 0
	title_exterior_prepare_barrier_marker "$stage_spawn_marker" "$stage_spawn_gate" || return 125
	title_exterior_copy_barrier_marker_to_hook_ledger || return 125
	stage_spawn_marker_device_inode="$title_exterior_barrier_marker_inode"
	stage_spawn_marker_owner="$title_exterior_barrier_marker_owner"
	stage_spawn_marker_content="$title_exterior_barrier_marker_content"
	stage_spawn_marker_created=1
	title_exterior_acknowledge_barrier_marker \
		"$title_exterior_barrier_marker_hook_path" \
		"$title_exterior_barrier_marker_hook_tmp" \
		"$title_exterior_barrier_marker_hook_anchor" \
		"$title_exterior_barrier_marker_hook_anchor_inode" \
		"$title_exterior_barrier_marker_hook_nonce" \
		"$title_exterior_barrier_marker_hook_inode" \
		"$title_exterior_barrier_marker_hook_owner" \
		"$title_exterior_barrier_marker_hook_content"
}

cleanup_stage_spawn_hook() {
	[[ "$stage_spawn_marker_created" == "1" ]] || return 0
	if [[ ! -e "$stage_spawn_marker" && ! -L "$stage_spawn_marker" ]] && title_exterior_barrier_marker_ledgers_clear; then
		stage_spawn_marker_created=0
		return 0
	fi
	if ! title_exterior_remove_barrier_marker_with_identity \
		"$stage_spawn_marker" "$stage_spawn_marker_device_inode" "$stage_spawn_marker_owner" "$stage_spawn_marker_content";
	then
		return 125
	fi
	stage_spawn_marker_created=0
	title_exterior_clear_barrier_marker_hook_ledger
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
nonblock = getattr(os, "O_NONBLOCK", 0)
cloexec = getattr(os, "O_CLOEXEC", 0)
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
	resource_probe_python "$identity_path" "$temp_name" "$temp_identity" "$(id -u)" <<'PY'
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
    same_state_retire_exact_file(
        parent_fd,
        path.name,
        fd,
        (fd_stat.st_dev, fd_stat.st_ino),
        "stage identity manifest",
    )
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
	resource_probe_python "$anchor" "$anchor_inode" "$nonce" "$temp_parent" "$temp_name" "$temp_identity" "$(id -u)" <<'PY'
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


def retire_exact(parent_fd: int, name: str, fd: int, expected: tuple[int, int]) -> None:
    same_state_retire_exact_file(
        parent_fd,
        name,
        fd,
        expected,
        f"stage anchor cleanup {name}",
    )
    os.fsync(parent_fd)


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
            temp_fd = os.open(Path(temp_name).name, os.O_RDONLY | nofollow | nonblock | cloexec, dir_fd=temp_parent_fd)
        except FileNotFoundError:
            current = os.fstat(anchor_fd)
            current_path = os.stat(Path(anchor).name, dir_fd=parent_fd, follow_symlinks=False)
            if (current.st_dev, current.st_ino) != expected_anchor or (current_path.st_dev, current_path.st_ino) != expected_anchor:
                raise SystemExit(125)
            retire_exact(parent_fd, Path(anchor).name, anchor_fd, expected_anchor)
            raise SystemExit(0)
        try:
            temp_stat = os.fstat(temp_fd)
            temp_path = os.stat(Path(temp_name).name, dir_fd=temp_parent_fd, follow_symlinks=False)
            expected_temp_tuple = tuple(int(part) for part in expected_temp.split(":", 1)) if expected_temp else None
            if (expected_temp_tuple is None
                    or not stat.S_ISREG(temp_stat.st_mode)
                    or temp_stat.st_uid != uid
                    or stat.S_IMODE(temp_stat.st_mode) != 0o600
                    or temp_stat.st_nlink != 1
                    or temp_path.st_nlink != 1
                    or (temp_stat.st_dev, temp_stat.st_ino) != (temp_path.st_dev, temp_path.st_ino)
                    or (temp_stat.st_dev, temp_stat.st_ino) != expected_temp_tuple):
                raise SystemExit(125)
            retire_exact(
                temp_parent_fd,
                Path(temp_name).name,
                temp_fd,
                expected_temp_tuple,
            )
        finally:
            if temp_fd >= 0:
                os.close(temp_fd)
                temp_fd = -1
            if temp_parent_fd >= 0:
                os.close(temp_parent_fd)
                temp_parent_fd = -1
        retire_exact(parent_fd, Path(anchor).name, anchor_fd, expected_anchor)
        raise SystemExit(0)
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
        retire_exact(parent_fd, Path(anchor).name, anchor_fd, expected_anchor)
        raise SystemExit(0)
    try:
        temp = os.fstat(temp_fd)
        temp_path = os.stat(temp_name, dir_fd=temp_parent_fd, follow_symlinks=False)
        expected_temp_tuple = tuple(int(part) for part in expected_temp.split(":", 1))
        if ((temp.st_dev, temp.st_ino) != expected_temp_tuple or (temp_path.st_dev, temp_path.st_ino) != expected_temp_tuple
                or temp.st_uid != uid or stat.S_IMODE(temp.st_mode) != 0o600 or temp.st_nlink != 1 or temp_path.st_nlink != 1):
            raise SystemExit(125)
        retire_exact(temp_parent_fd, temp_name, temp_fd, expected_temp_tuple)
    finally:
        if temp_fd >= 0:
            os.close(temp_fd)
            temp_fd = -1
        if temp_parent_fd >= 0:
            os.close(temp_parent_fd)
            temp_parent_fd = -1
    retire_exact(parent_fd, Path(anchor).name, anchor_fd, expected_anchor)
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
			resource_probe_python "$temp_parent" "$temp_name" "$temp_identity" "$(id -u)" <<'PY' || return 125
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
except FileNotFoundError:
    os.close(parent_fd)
    raise SystemExit(0)
try:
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
    same_state_retire_exact_file(
        parent_fd,
        entry_name,
        entry_fd,
        (expected_dev, expected_ino),
        "stage temp without manifest",
    )
    os.fsync(parent_fd)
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
	resource_probe_python "$manifest_path" "$manifest_inode" "$temp_parent" "$temp_name" "$temp_identity" "$target_name" "$(id -u)" "$active_stage_temp_child_pid" <<'PY'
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
            os.O_RDONLY | nofollow | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_CLOEXEC", 0),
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
        same_state_retire_exact_file(
            parent_fd,
            entry_name,
            temp_fd,
            expected_identity,
            "temp",
        )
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
            os.O_RDONLY | nofollow | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_CLOEXEC", 0),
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
    same_state_retire_exact_file(
        manifest_parent_fd,
        manifest_name,
        manifest_fd,
        expected_manifest_inode,
        "manifest",
    )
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

resource_probe_create_direct_anchor_into() {
	local destination="$1" anchor_path="$2" record="$3" anchor_inode
	[[ -n "$RESOURCE_PROBE" && "$anchor_path" == "$resource_probe_root/"* ]] || return 125
	anchor_inode="$(
		resource_probe_python "$anchor_path" "$record" <<'PY'
import os
import re
import stat
import sys
from pathlib import Path

anchor = Path(sys.argv[1])
record = sys.argv[2]
root_path = Path(os.environ["TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT"])
root_fd, parent_fd, ancestor_fd = _RESOURCE_PROBE_FDS
expected_root = os.environ["TSURI_TITLE_EXTERIOR_RESOURCE_PROBE_ROOT_IDENTITY"]
expected_parent = os.environ["TSURI_TITLE_EXTERIOR_RESOURCE_PROBE_PARENT_IDENTITY"]
expected_ancestor = os.environ["TSURI_TITLE_EXTERIOR_RESOURCE_PROBE_ANCESTOR_IDENTITY"]
uid = os.getuid()
directory_flag = getattr(os, "O_DIRECTORY", 0)
nofollow = getattr(os, "O_NOFOLLOW", 0)
nonblock = getattr(os, "O_NONBLOCK", 0)
cloexec = getattr(os, "O_CLOEXEC", 0)


def identity(value):
    return f"{value.st_dev}:{value.st_ino}"


def assert_authority():
    private_fd = -1
    try:
        root_value = os.fstat(root_fd)
        parent_value = os.fstat(parent_fd)
        ancestor_value = os.fstat(ancestor_fd)
        private_fd = os.open(
            "private",
            os.O_RDONLY | directory_flag | nofollow | nonblock | cloexec,
            dir_fd=ancestor_fd,
        )
        parent_path_value = os.stat("tmp", dir_fd=private_fd, follow_symlinks=False)
        root_path_value = os.stat(root_path.name, dir_fd=parent_fd, follow_symlinks=False)
    finally:
        if private_fd >= 0:
            os.close(private_fd)
    if (identity(root_value) != expected_root
            or identity(parent_value) != expected_parent
            or identity(ancestor_value) != expected_ancestor
            or identity(parent_path_value) != expected_parent
            or identity(root_path_value) != expected_root
            or not stat.S_ISDIR(root_value.st_mode)
            or root_value.st_uid != uid
            or stat.S_IMODE(root_value.st_mode) != 0o700):
        raise SystemExit(125)


if (anchor.parent != root_path
        or not re.fullmatch(r"[A-Za-z0-9._-]+", anchor.name)
        or "\n" in record):
    raise SystemExit(125)
fd = -1
created_identity = ""
success = False
try:
    assert_authority()
    fd = os.open(
        anchor.name,
        os.O_RDWR | os.O_CREAT | os.O_EXCL | nofollow | nonblock | cloexec,
        0o600,
        dir_fd=root_fd,
    )
    value = os.fstat(fd)
    path_value = os.stat(anchor.name, dir_fd=root_fd, follow_symlinks=False)
    created_identity = identity(value)
    if (not stat.S_ISREG(value.st_mode)
            or value.st_uid != uid
            or stat.S_IMODE(value.st_mode) != 0o600
            or value.st_nlink != 1
            or path_value.st_nlink != 1
            or identity(path_value) != created_identity):
        raise SystemExit(125)
    assert_authority()
    os.write(fd, (record + "\n").encode("ascii"))
    os.fsync(fd)
    os.fsync(root_fd)
    assert_authority()
    print(created_identity)
    success = True
finally:
    if fd >= 0:
        os.close(fd)
PY
	)" || return 125
	[[ "$anchor_inode" =~ ^[0-9]+:[0-9]+$ ]] || return 125
	printf -v "$destination" '%s' "$anchor_inode"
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
	if [[ -n "$RESOURCE_PROBE" ]]; then
		resource_probe_create_direct_anchor_into anchor_inode "$anchor_path" "$anchor_record" || return 125
	else
		title_exterior_create_durable_anchor_into anchor_inode "$anchor_path" "$anchor_record" || return 125
	fi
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
	precreate_output="$(resource_probe_python "$manifest_path" "$temp_parent" "$temp_name" "$identity_manifest_path" "$anchor_path" "$nonce" "$anchor_inode" <<'PY'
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
probe_enabled = "_RESOURCE_PROBE_FDS" in globals()
probe_root = Path(os.environ.get("TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT", "")) if probe_enabled else None
probe_root_fd, probe_parent_fd, probe_ancestor_fd = (
    _RESOURCE_PROBE_FDS if probe_enabled else (-1, -1, -1)
)
expected_probe_root = os.environ.get("TSURI_TITLE_EXTERIOR_RESOURCE_PROBE_ROOT_IDENTITY", "")
expected_probe_parent = os.environ.get("TSURI_TITLE_EXTERIOR_RESOURCE_PROBE_PARENT_IDENTITY", "")
expected_probe_ancestor = os.environ.get("TSURI_TITLE_EXTERIOR_RESOURCE_PROBE_ANCESTOR_IDENTITY", "")
nofollow = getattr(os, "O_NOFOLLOW", 0)
nonblock = getattr(os, "O_NONBLOCK", 0)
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


def identity(value: os.stat_result) -> str:
    return f"{value.st_dev}:{value.st_ino}"


def assert_probe_authority() -> None:
    if not probe_enabled:
        return
    private_fd = -1
    try:
        root_value = os.fstat(probe_root_fd)
        parent_value = os.fstat(probe_parent_fd)
        ancestor_value = os.fstat(probe_ancestor_fd)
        private_fd = os.open(
            "private",
            os.O_RDONLY | directory_flag | nofollow | nonblock | cloexec,
            dir_fd=probe_ancestor_fd,
        )
        parent_path_value = os.stat("tmp", dir_fd=private_fd, follow_symlinks=False)
        root_path_value = os.stat(probe_root.name, dir_fd=probe_parent_fd, follow_symlinks=False)
    finally:
        if private_fd >= 0:
            os.close(private_fd)
    if (temp_parent != probe_root or manifest_parent != probe_root
            or anchor.parent != probe_root or identity_manifest.parent != probe_root
            or identity(root_value) != expected_probe_root
            or identity(parent_value) != expected_probe_parent
            or identity(ancestor_value) != expected_probe_ancestor
            or identity(parent_path_value) != expected_probe_parent
            or identity(root_path_value) != expected_probe_root
            or not stat.S_ISDIR(root_value.st_mode)
            or root_value.st_uid != os.getuid()
            or stat.S_IMODE(root_value.st_mode) != 0o700):
        raise RuntimeError("same-state precreate held probe authority changed")


def wait_precreate_gate(env_name: str) -> None:
    gate_name = os.environ.get(env_name, "")
    if not gate_name:
        return
    gate = Path(gate_name)
    if probe_enabled:
        if gate.parent != probe_root or not re.fullmatch(r"[A-Za-z0-9._-]+", gate.name):
            raise RuntimeError("same-state precreate gate is outside held root")
        assert_probe_authority()
        gate_fd = os.open(
            gate.name,
            os.O_WRONLY | nofollow | nonblock | cloexec,
            dir_fd=probe_root_fd,
        )
    else:
        gate_fd = os.open(gate, os.O_WRONLY | nofollow | nonblock | cloexec)
    try:
        gate_value = os.fstat(gate_fd)
        gate_path_value = os.stat(
            gate.name if probe_enabled else gate,
            dir_fd=probe_root_fd if probe_enabled else None,
            follow_symlinks=False,
        )
        gate_identity = identity(gate_value)
        if (not stat.S_ISREG(gate_value.st_mode)
                or gate_value.st_uid != os.getuid()
                or gate_value.st_nlink != 1
                or gate_path_value.st_nlink != 1
                or identity(gate_path_value) != gate_identity):
            raise RuntimeError("same-state precreate gate identity changed")
        assert_probe_authority()
        os.ftruncate(gate_fd, 0)
        os.write(gate_fd, f"{os.getpid()}\n".encode("ascii"))
        os.fsync(gate_fd)
    finally:
        os.close(gate_fd)
    while True:
        try:
            current = os.stat(
                gate.name if probe_enabled else gate,
                dir_fd=probe_root_fd if probe_enabled else None,
                follow_symlinks=False,
            )
        except FileNotFoundError:
            break
        if identity(current) != gate_identity or not stat.S_ISREG(current.st_mode):
            raise RuntimeError("same-state precreate gate was replaced")
        time.sleep(0.05)


def retire_owned_file(fd: int, name: str, expected: str, parent_fd: int) -> None:
    current = os.fstat(fd)
    current_path = os.stat(name, dir_fd=parent_fd, follow_symlinks=False)
    if (not stat.S_ISREG(current.st_mode)
            or current.st_uid != os.getuid()
            or current.st_nlink != 1
            or identity(current) != expected
            or identity(current_path) != expected):
        raise RuntimeError(f"{name} cannot be safely quarantined")
    same_state_retire_exact_file(
        parent_fd,
        name,
        fd,
        expected,
        f"precreate file {name}",
        assert_probe_authority,
    )


try:
    assert_probe_authority()
    temp_parent_fd = (
        os.dup(probe_root_fd)
        if probe_enabled
        else os.open(temp_parent, os.O_RDONLY | directory_flag | nofollow | getattr(os, "O_NONBLOCK", 0) | cloexec)
    )
    manifest_parent_fd = (
        os.dup(probe_root_fd)
        if probe_enabled
        else os.open(manifest_parent, os.O_RDONLY | directory_flag | nofollow | getattr(os, "O_NONBLOCK", 0) | cloexec)
    )
    anchor_fd = os.open(anchor.name, os.O_RDWR | nofollow | nonblock | cloexec, dir_fd=manifest_parent_fd)
    anchor_stat = os.fstat(anchor_fd)
    anchor_path_stat = os.stat(anchor.name, dir_fd=manifest_parent_fd, follow_symlinks=False)
    if ((anchor_stat.st_dev, anchor_stat.st_ino) != expected_anchor
            or (anchor_path_stat.st_dev, anchor_path_stat.st_ino) != expected_anchor
            or os.pread(anchor_fd, 4096, 0).decode("ascii").rstrip("\n") != f"PENDING\t{nonce}\t{temp_name}"):
        raise RuntimeError("same-state precreate durable anchor changed")
    assert_probe_authority()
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
    assert_probe_authority()
    os.ftruncate(anchor_fd, 0)
    os.lseek(anchor_fd, 0, os.SEEK_SET)
    os.write(anchor_fd, f"READY\t{nonce}\t{temp_name}\t{temp_identity}\t{os.getuid()}\t0600\t1".encode("ascii"))
    os.fsync(anchor_fd)
    os.fsync(manifest_parent_fd)
    wait_precreate_gate("TSURI_TITLE_EXTERIOR_STAGE_PRECREATE_ANCHOR_GATE")
    assert_probe_authority()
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
    assert_probe_authority()
    os.write(identity_fd, identity_payload)
    os.fsync(identity_fd)
    os.fsync(manifest_parent_fd)
    os.ftruncate(anchor_fd, 0)
    os.lseek(anchor_fd, 0, os.SEEK_SET)
    os.write(anchor_fd, f"IDENTITY\t{nonce}\t{temp_name}\t{temp_identity}\t{os.getuid()}\t0600\t1\t{identity_manifest_name}\t{identity(identity_stat)}\t0600\t1".encode("ascii"))
    os.fsync(anchor_fd)
    os.fsync(manifest_parent_fd)
    wait_precreate_gate("TSURI_TITLE_EXTERIOR_STAGE_PRECREATE_TEMP_GATE")
    assert_probe_authority()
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
        assert_probe_authority()
        os.write(manifest_fd, partial_payload)
        os.fsync(manifest_fd)
        wait_precreate_gate("TSURI_TITLE_EXTERIOR_STAGE_PRECREATE_MANIFEST_GATE")
    elif partial_mode == "manifest-only":
        written = 0
        assert_probe_authority()
        while written < len(payload):
            written += os.write(manifest_fd, payload[written:])
        os.fsync(manifest_fd)
        retire_owned_file(temp_fd, temp_name, temp_identity, temp_parent_fd)
        wait_precreate_gate("TSURI_TITLE_EXTERIOR_STAGE_PRECREATE_MANIFEST_GATE")
    else:
        wait_precreate_gate("TSURI_TITLE_EXTERIOR_STAGE_PRECREATE_MANIFEST_GATE")
    if partial_mode in {"empty-manifest", "partial-manifest"}:
        if partial_mode == "partial-manifest":
            pass
    else:
        written = 0
        assert_probe_authority()
        while written < len(payload) and partial_mode != "manifest-only":
            written += os.write(manifest_fd, payload[written:])
    os.fsync(manifest_fd)
    os.fsync(temp_parent_fd)
    os.fsync(manifest_parent_fd)
    assert_probe_authority()
    os.ftruncate(anchor_fd, 0)
    os.lseek(anchor_fd, 0, os.SEEK_SET)
    os.write(anchor_fd, f"COMPLETE\t{nonce}\t{temp_name}\t{temp_identity}\t{os.getuid()}\t0600\t1\t{identity_manifest_name}\t{identity(identity_stat)}\t0600\t1\t{manifest_name}\t{manifest_identity}\t0600\t1".encode("ascii"))
    os.fsync(anchor_fd)
    os.fsync(manifest_parent_fd)
    wait_precreate_gate("TSURI_TITLE_EXTERIOR_STAGE_PRECREATE_COMPLETE_GATE")
    assert_probe_authority()
    print(f"{temp_identity}\t{manifest_identity}")
finally:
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
PY
)"
	precreate_status=$?
	set -e
	if [[ "$precreate_status" != "0" || ! "$precreate_output" =~ ^[0-9]+:[0-9]+$'\t'[0-9]+:[0-9]+$ ]]; then
		if [[ -z "$RESOURCE_PROBE" ]] \
			&& recover_stage_pending_identity "$manifest_path" "$temp_parent" "$temp_name" "$identity_manifest_path"; then
			temp_identity="$pending_stage_temp_inode"
			manifest_identity="$pending_stage_temp_manifest_inode"
			cleanup_stage_temp_manifest || return 125
		fi
		echo "same-state precreate helper failed before parent identity assignment: rc=$precreate_status" >&2
		return 125
	fi
	temp_identity="${precreate_output%%$'\t'*}"
	manifest_identity="${precreate_output#*$'\t'}"
	if [[ -n "$RESOURCE_PROBE" && ( -n "$stage_precreate_assignment_marker" || -n "$stage_precreate_assignment_gate" ) ]]; then
		return 125
	fi
	if [[ -z "$RESOURCE_PROBE" ]] && ! prepare_stage_precreate_assignment_hook; then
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
	if [[ -z "$RESOURCE_PROBE" ]] && ! wait_stage_precreate_assignment_hook; then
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

cleanup_resource_probe_stage_temp_manifest() {
	[[ "$#" == "9" && -n "$RESOURCE_PROBE" ]] || return 125
	resource_probe_python "$@" <<'PY'
import os
import re
import stat
import sys
from pathlib import Path

(
    temp_name,
    temp_parent_text,
    expected_temp,
    manifest_text,
    expected_manifest,
    identity_text,
    anchor_text,
    expected_anchor,
    nonce,
) = sys.argv[1:]
root_path = Path(os.environ["TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT"])
root_fd, parent_fd, ancestor_fd = _RESOURCE_PROBE_FDS
expected_root = os.environ["TSURI_TITLE_EXTERIOR_RESOURCE_PROBE_ROOT_IDENTITY"]
expected_parent = os.environ["TSURI_TITLE_EXTERIOR_RESOURCE_PROBE_PARENT_IDENTITY"]
expected_ancestor = os.environ["TSURI_TITLE_EXTERIOR_RESOURCE_PROBE_ANCESTOR_IDENTITY"]
uid = os.getuid()
directory_flag = getattr(os, "O_DIRECTORY", 0)
nofollow = getattr(os, "O_NOFOLLOW", 0)
nonblock = getattr(os, "O_NONBLOCK", 0)
cloexec = getattr(os, "O_CLOEXEC", 0)
read_flags = os.O_RDONLY | nofollow | nonblock | cloexec
manifest = Path(manifest_text)
identity_manifest = Path(identity_text)
anchor = Path(anchor_text)


def ident(value):
    return f"{value.st_dev}:{value.st_ino}"


def fail(message):
    print(f"same-state resource precreate cleanup refused: {message}", file=sys.stderr)
    raise SystemExit(125)


def valid_identity(value):
    return bool(re.fullmatch(r"[0-9]+:[0-9]+", value))


def assert_authority():
    private_fd = -1
    try:
        root_value = os.fstat(root_fd)
        parent_value = os.fstat(parent_fd)
        ancestor_value = os.fstat(ancestor_fd)
        private_fd = os.open(
            "private",
            os.O_RDONLY | directory_flag | nofollow | nonblock | cloexec,
            dir_fd=ancestor_fd,
        )
        parent_path_value = os.stat("tmp", dir_fd=private_fd, follow_symlinks=False)
        root_path_value = os.stat(root_path.name, dir_fd=parent_fd, follow_symlinks=False)
    except OSError as error:
        fail(f"held authority is unavailable: {error}")
    finally:
        if private_fd >= 0:
            os.close(private_fd)
    if (ident(root_value) != expected_root
            or ident(parent_value) != expected_parent
            or ident(ancestor_value) != expected_ancestor
            or ident(parent_path_value) != expected_parent
            or ident(root_path_value) != expected_root
            or not stat.S_ISDIR(root_value.st_mode)
            or root_value.st_uid != uid
            or stat.S_IMODE(root_value.st_mode) != 0o700):
        fail("held root/ancestor pathname binding changed")


def open_exact(name, expected, label):
    if not valid_identity(expected):
        fail(f"{label} expected identity is invalid")
    fd = -1
    try:
        fd = os.open(name, read_flags, dir_fd=root_fd)
        value = os.fstat(fd)
        path_value = os.stat(name, dir_fd=root_fd, follow_symlinks=False)
    except OSError as error:
        if fd >= 0:
            os.close(fd)
        fail(f"{label} is unavailable: {error}")
    if (not stat.S_ISREG(value.st_mode)
            or value.st_uid != uid
            or stat.S_IMODE(value.st_mode) != 0o600
            or value.st_nlink != 1
            or path_value.st_nlink != 1
            or ident(value) != expected
            or ident(path_value) != expected):
        os.close(fd)
        fail(f"{label} identity/owner/mode/nlink changed")
    return fd


def assert_absent(name, label):
    try:
        os.stat(name, dir_fd=root_fd, follow_symlinks=False)
    except FileNotFoundError:
        return
    fail(f"unexpected {label} is present")


def unlink_exact(fd, name, expected, label):
    value = os.fstat(fd)
    path_value = os.stat(name, dir_fd=root_fd, follow_symlinks=False)
    if (ident(value) != expected
            or ident(path_value) != expected
            or value.st_nlink != 1
            or path_value.st_nlink != 1):
        fail(f"{label} changed before retirement")
    same_state_retire_exact_file(
        root_fd,
        name,
        fd,
        expected,
        label,
        assert_authority,
    )


if (temp_parent_text != str(root_path)
        or not re.fullmatch(r"[A-Za-z0-9._-]+", temp_name)
        or manifest.parent != root_path
        or identity_manifest.parent != root_path
        or anchor.parent != root_path
        or not all(re.fullmatch(r"[A-Za-z0-9._-]+", value.name)
                   for value in (manifest, identity_manifest, anchor))
        or not valid_identity(expected_anchor)
        or not re.fullmatch(r"[0-9a-f]{32}", nonce)):
    fail("cleanup capability is outside the held fixture root")

assert_authority()
anchor_fd = temp_fd = identity_fd = manifest_fd = -1
try:
    anchor_fd = open_exact(anchor.name, expected_anchor, "anchor")
    try:
        fields = os.pread(anchor_fd, 4096, 0).decode("ascii").rstrip("\n").split("\t")
    except (OSError, UnicodeError) as error:
        fail(f"anchor record is unreadable: {error}")
    if len(fields) < 3 or fields[1] != nonce or fields[2] != temp_name:
        fail("anchor capability does not match the temp")
    state = fields[0]
    if state == "PENDING":
        if len(fields) != 3 or expected_temp:
            fail("pending anchor schema is invalid")
        assert_absent(temp_name, "pending temp")
        assert_absent(identity_manifest.name, "identity manifest")
        assert_absent(manifest.name, "manifest")
    elif state == "READY":
        if len(fields) != 7 or fields[4:7] != [str(uid), "0600", "1"]:
            fail("ready anchor schema is invalid")
        anchor_temp = fields[3]
        if expected_temp and expected_temp != anchor_temp:
            fail("ready temp identity differs from the capability")
        expected_temp = anchor_temp
        temp_fd = open_exact(temp_name, expected_temp, "temp")
        assert_absent(identity_manifest.name, "identity manifest")
        assert_absent(manifest.name, "manifest")
    elif state in {"IDENTITY", "COMPLETE"}:
        expected_length = 11 if state == "IDENTITY" else 15
        if (len(fields) != expected_length
                or fields[4:7] != [str(uid), "0600", "1"]
                or fields[9:11] != ["0600", "1"]
                or fields[7] != identity_manifest.name):
            fail(f"{state.lower()} anchor schema is invalid")
        anchor_temp = fields[3]
        if expected_temp and expected_temp != anchor_temp:
            fail("temp identity differs from the anchor")
        expected_temp = anchor_temp
        temp_fd = open_exact(temp_name, expected_temp, "temp")
        identity_fd = open_exact(identity_manifest.name, fields[8], "identity manifest")
        identity_fields = os.pread(identity_fd, 4096, 0).decode("ascii").rstrip("\n").split("\t")
        if (identity_fields !=
                ["PENDING", temp_name, expected_temp, str(uid), "0600", "1"]):
            fail("identity manifest record changed")
        if state == "IDENTITY":
            assert_absent(manifest.name, "manifest")
        else:
            if (fields[13:15] != ["0600", "1"]
                    or fields[11] != manifest.name
                    or expected_manifest and expected_manifest != fields[12]):
                fail("complete manifest capability changed")
            expected_manifest = fields[12]
            manifest_fd = open_exact(manifest.name, expected_manifest, "manifest")
            manifest_fields = os.pread(manifest_fd, 4096, 0).decode("ascii").splitlines()
            if len(manifest_fields) != 1:
                fail("manifest record is not complete")
            manifest_record = manifest_fields[0].split("\t")
            if (manifest_record !=
                    ["PENDING", temp_name, expected_temp, str(uid), "0600", "1"]):
                fail("manifest record changed")
    else:
        fail("anchor state is invalid")

    # Complete validation precedes every retirement so replacement/hardlink/FIFO
    # evidence is retained without partial cleanup.
    if temp_fd >= 0:
        unlink_exact(temp_fd, temp_name, expected_temp, "temp")
    if manifest_fd >= 0:
        unlink_exact(manifest_fd, manifest.name, expected_manifest, "manifest")
    if identity_fd >= 0:
        unlink_exact(identity_fd, identity_manifest.name, fields[8], "identity manifest")
    unlink_exact(anchor_fd, anchor.name, expected_anchor, "anchor")
finally:
    for descriptor in (manifest_fd, identity_fd, temp_fd, anchor_fd):
        if descriptor >= 0:
            os.close(descriptor)
PY
}

if [[ "${TSURI_TITLE_EXTERIOR_RESOURCE_PROBE:-}" == "precreate" ]]; then
	resource_probe_assert_held_authority || exit 125
	if prepare_stage_temp_manifest "$1" "$2"; then
		_resource_probe_helper_status=0
	else
		_resource_probe_helper_status=$?
	fi
	if ! resource_probe_assert_held_authority; then
		exit 125
	fi
	exit "$_resource_probe_helper_status"
fi
if [[ "${TSURI_TITLE_EXTERIOR_RESOURCE_PROBE:-}" == "cleanup-precreate" ]]; then
	resource_probe_assert_held_authority || exit 125
	if cleanup_resource_probe_stage_temp_manifest "$@"; then
		_resource_probe_helper_status=0
	else
		_resource_probe_helper_status=$?
	fi
	if ! resource_probe_assert_held_authority; then
		exit 125
	fi
	exit "$_resource_probe_helper_status"
fi

stage_child_process_snapshot() {
	local pid="$1" record
	[[ "$pid" =~ ^[1-9][0-9]*$ ]] || return 125
	record="$(ps -o pid=,lstart=,ppid=,pgid=,sess=,state=,command= -p "$pid" 2>/dev/null | awk '
		NF >= 10 {
			pid=$1; start=$2 " " $3 " " $4 " " $5 " " $6
			ppid=$7; pgid=$8; sid=$9; state=$10; command=""
			for (index=11; index<=NF; index++) command=command (command ? " " : "") $index
			print pid "\t" start "\t" ppid "\t" pgid "\t" sid "\t" state "\t" command
			exit
		}')"
	[[ "$record" != *$'\n'* && -n "$record" ]] || return 125
	printf '%s\n' "$record"
}

register_stage_child() {
	local pid="$1" record current_pid current_start current_parent current_pgid current_sid current_command current_state
	local previous_start="" previous_parent="" previous_pgid="" previous_sid="" previous_command=""
	[[ "$pid" =~ ^[1-9][0-9]*$ ]] || return 125
	active_stage_launch_pid="$pid"
	active_stage_pid=""
	active_stage_start=""
	active_stage_parent=""
	active_stage_pgid=""
	active_stage_sid=""
	active_stage_command=""
	for _register_try in $(seq 1 20); do
		if kill -0 "$pid" 2>/dev/null; then
			record="$(stage_child_process_snapshot "$pid" 2>/dev/null || true)"
			IFS=$'\t' read -r current_pid current_start current_parent current_pgid current_sid current_state current_command <<<"$record"
			if [[ "$current_pid" == "$pid" && -n "$current_start" && "$current_parent" == "$$" && "$current_pgid" =~ ^[1-9][0-9]*$ \
				&& "$current_sid" =~ ^[1-9][0-9]*$ && -n "$current_command" && -n "$current_state" && "$current_state" != Z* \
				&& "$current_start" == "$previous_start" && "$current_parent" == "$previous_parent" \
				&& "$current_pgid" == "$previous_pgid" && "$current_sid" == "$previous_sid" && "$current_command" == "$previous_command" ]]; then
				active_stage_pid="$pid"
				active_stage_start="$current_start"
				active_stage_parent="$current_parent"
				active_stage_pgid="$current_pgid"
				active_stage_sid="$current_sid"
				active_stage_command="$current_command"
				return 0
			fi
			previous_start="$current_start"
			previous_parent="$current_parent"
			previous_pgid="$current_pgid"
			previous_sid="$current_sid"
			previous_command="$current_command"
		fi
		sleep 0.01
	done
	return 125
}

wait_stage_child_once() {
	local pid="$1" wait_status retry_interrupted=0 wait_reentered=0
	[[ "$pid" =~ ^[1-9][0-9]*$ \
		&& "$active_stage_wait_consumed" == "0" \
		&& ( "$active_stage_wait_state" == "pending" || "$active_stage_wait_state" == "in_progress" ) \
		&& ( "$active_stage_launch_pid" == "$pid" || "$active_stage_pid" == "$pid" ) ]] || return 125
	active_stage_wait_state="in_progress"
	while :; do
		if wait "$pid" 2>/dev/null; then
			wait_status=0
		else
			wait_status=$?
		fi
		retry_interrupted=0
		case "$wait_status" in
			129|130|143)
				if [[ -n "$deferred_stage_signal" && "$deferred_stage_signal" == "$wait_status" ]] \
					&& kill -0 "$pid" 2>/dev/null; then
					if [[ -n "$active_stage_pid" ]]; then
						stage_child_identity_matches 1 || stage_child_zombie_identity_matches || return 125
					else
						[[ "$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')" == "$$" ]] || return 125
					fi
					retry_interrupted=1
					wait_reentered=1
				fi
				;;
		esac
		[[ "$retry_interrupted" == "1" ]] || break
	done
	[[ "$wait_status" != "127" ]] || return 125
	active_stage_wait_state="completed"
	active_stage_wait_consumed=1
	active_stage_wait_status="$wait_status"
	clear_stage_child
	if [[ -n "$deferred_stage_signal" ]]; then
		printf 'same-state-stage-wait: deferred=%s rewait=%s reaped=1 state=completed ledger=clear result=%s\n' \
			"$deferred_stage_signal" "$wait_reentered" "$wait_status"
		title_exterior_drain_deferred_signal_if_ready || title_exterior_deliver_deferred_signal 125
	fi
}

cleanup_launch_pending_stage_child() {
	local pid="$active_stage_launch_pid" current_parent current_state
	[[ -n "$pid" ]] || return 0
	[[ "$pid" =~ ^[1-9][0-9]*$ ]] || return 125
	if ! kill -0 "$pid" 2>/dev/null; then
		wait_stage_child_once "$pid"
		return $?
	fi
	current_parent="$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')"
	current_state="$(ps -o stat= -p "$pid" 2>/dev/null | tr -d ' ')"
	[[ "$current_parent" == "$$" && -n "$current_state" ]] || return 125
	if [[ "$current_state" == *Z* ]]; then
		wait_stage_child_once "$pid"
		return $?
	fi
	kill -TERM "$pid" 2>/dev/null || true
	for _wait in $(seq 1 100); do
		if ! kill -0 "$pid" 2>/dev/null; then
			wait_stage_child_once "$pid"
			return $?
		fi
		current_parent="$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')"
		current_state="$(ps -o stat= -p "$pid" 2>/dev/null | tr -d ' ')"
		[[ "$current_parent" == "$$" && -n "$current_state" ]] || return 125
		if [[ "$current_state" == *Z* ]]; then
			wait_stage_child_once "$pid"
			return $?
		fi
		sleep 0.02
	done
	current_parent="$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')"
	current_state="$(ps -o stat= -p "$pid" 2>/dev/null | tr -d ' ')"
	[[ "$current_parent" == "$$" && "$current_state" != *Z* && -n "$current_state" ]] || return 125
	kill -KILL "$pid" 2>/dev/null || true
	wait_stage_child_once "$pid" || return 125
	return 0
}

stage_child_identity_matches() {
	local allow_zombie="${1:-0}" record current_pid current_start current_parent current_pgid current_sid current_state current_command
	[[ -n "$active_stage_pid" ]] || return 1
	kill -0 "$active_stage_pid" 2>/dev/null || return 1
	record="$(stage_child_process_snapshot "$active_stage_pid" 2>/dev/null || true)"
	IFS=$'\t' read -r current_pid current_start current_parent current_pgid current_sid current_state current_command <<<"$record"
	[[ "$current_pid" == "$active_stage_pid" && "$current_start" == "$active_stage_start" && "$current_parent" == "$active_stage_parent" && "$current_parent" == "$$" \
		&& "$current_pgid" == "$active_stage_pgid" && "$current_sid" == "$active_stage_sid" \
		&& "$current_command" == "$active_stage_command" && -n "$current_state" \
		&& ( "$allow_zombie" == "1" || "$current_state" != *Z* ) ]]
}

stage_child_is_zombie() {
	local current_state
	[[ -n "$active_stage_pid" ]] || return 1
	kill -0 "$active_stage_pid" 2>/dev/null || return 1
	current_state="$(ps -o stat= -p "$active_stage_pid" 2>/dev/null | tr -d ' ')"
	[[ "$current_state" == *Z* ]]
}

stage_child_zombie_identity_matches() {
	local record current_pid current_start current_pgid current_sid current_state current_command
	[[ -n "$active_stage_pid" ]] || return 1
	kill -0 "$active_stage_pid" 2>/dev/null || return 1
	record="$(stage_child_process_snapshot "$active_stage_pid" 2>/dev/null || true)"
	IFS=$'\t' read -r current_pid current_start _current_parent current_pgid current_sid current_state current_command <<<"$record"
	[[ "$current_pid" == "$active_stage_pid" && "$current_start" == "$active_stage_start" && "$current_pgid" == "$active_stage_pgid" \
		&& "$current_sid" == "$active_stage_sid" && "$current_command" == "$active_stage_command" \
		&& "$current_state" == *Z* ]]
}

clear_stage_child() {
	active_stage_pid=""
	active_stage_launch_pid=""
	active_stage_start=""
	active_stage_parent=""
	active_stage_pgid=""
	active_stage_sid=""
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
		wait_stage_child_once "$pid"
		return $?
	fi
	if stage_child_is_zombie; then
		if stage_child_identity_matches 1 || stage_child_zombie_identity_matches; then
			wait_stage_child_once "$pid"
			return $?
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
			wait_stage_child_once "$pid"
			return $?
		fi
		if stage_child_is_zombie; then
			if stage_child_identity_matches 1 || stage_child_zombie_identity_matches; then
				wait_stage_child_once "$pid"
				return $?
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
	wait_stage_child_once "$pid" || return 125
	return 0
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
			title_exterior_drain_deferred_signal_if_ready || title_exterior_deliver_deferred_signal 125
		fi
		return 125
	fi
	stage_precreate_assigning=0
	if [[ -n "$deferred_stage_signal" ]]; then
		title_exterior_drain_deferred_signal_if_ready || title_exterior_deliver_deferred_signal 125
	fi
	stage_spawn_registering=1
	active_stage_wait_consumed=0
	active_stage_wait_state="pending"
	active_stage_wait_status=125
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
        or fd_stat.st_nlink != 1
        or not stat.S_ISREG(path_stat.st_mode)
        or path_stat.st_nlink != 1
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
    nonblock = getattr(os, "O_NONBLOCK", 0)
    cloexec = getattr(os, "O_CLOEXEC", 0)
    fd = -1
    try:
        fd = os.open(path, os.O_WRONLY | nofollow | nonblock | cloexec)
        fd_stat = os.fstat(fd)
        path_stat = os.stat(path, follow_symlinks=False)
        if (
            not stat.S_ISREG(fd_stat.st_mode)
            or fd_stat.st_uid != os.getuid()
            or stat.S_IMODE(fd_stat.st_mode) != 0o600
            or fd_stat.st_nlink != 1
            or not stat.S_ISREG(path_stat.st_mode)
            or path_stat.st_nlink != 1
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
            os.O_RDWR | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_CLOEXEC", 0),
            0o600,
        )
        os.fsync(marker_fd)
        marker_stat = os.fstat(marker_fd)
        _assert_hook_entry(marker_fd, marker, marker_stat, 0o600, "stage marker")
        gate_fd = os.open(
            gate,
            os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_CLOEXEC", 0),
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
    nonblock = getattr(os, "O_NONBLOCK", 0)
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
            or source_stat.st_nlink != 1
            or source_path_stat.st_nlink != 1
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
            os.O_WRONLY | nofollow | nonblock | cloexec,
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
		[[ -z "$deferred_stage_signal" ]] || title_exterior_drain_deferred_signal_if_ready || title_exterior_deliver_deferred_signal 125
		return 125
	fi
	wait_stage_spawn_hook || {
		stage_spawn_registering=0
		install_full_stage_signal_traps
		cleanup_active_stage_child || true
		[[ -z "$deferred_stage_signal" ]] || title_exterior_drain_deferred_signal_if_ready || title_exterior_deliver_deferred_signal 125
		return 125
	}
	if ! register_stage_child "$stage_pid"; then
		stage_spawn_registering=0
		install_full_stage_signal_traps
		cleanup_active_stage_child || true
		[[ -z "$deferred_stage_signal" ]] || title_exterior_drain_deferred_signal_if_ready || title_exterior_deliver_deferred_signal 125
		return 125
	fi
	if [[ -n "$stage_child_pid_file" ]]; then
		printf '%s\n' "$stage_pid" >"$stage_child_pid_file" || {
			stage_spawn_registering=0
			cleanup_active_stage_child || true
			[[ -z "$deferred_stage_signal" ]] || title_exterior_drain_deferred_signal_if_ready || title_exterior_deliver_deferred_signal 125
			return 125
		}
	fi
	if [[ -n "$deferred_stage_signal" ]]; then
		stage_spawn_registering=0
		title_exterior_drain_deferred_signal_if_ready || title_exterior_deliver_deferred_signal 125
	fi
	stage_spawn_registering=0
	install_full_stage_signal_traps
	wait_stage_child_once "$stage_pid" || return 125
	stage_status="$active_stage_wait_status"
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
		fi
		if ! atomic_replace_locked "$restore_tmp" "$target" "$barrier_gate"; then
			mkdir -p "$transaction_root/recovery"
			recovery_tmp="$transaction_root/recovery/${target_base}.$$.restore"
			mv -f "$restore_tmp" "$recovery_tmp" || return 1
			title_exterior_cleanup_barrier_marker_authority || true
			echo "same-state rollback refused at atomic restore boundary; retained staged recovery: $recovery_tmp" >&2
			return 1
		fi
		if [[ -n "$barrier_marker" ]]; then
			title_exterior_remove_barrier_marker "$barrier_marker" || return 1
			title_exterior_cleanup_barrier_marker_authority || return 125
		fi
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
	if ! title_exterior_cleanup_barrier_marker_authority; then
		exit_status=125
		pre_cleanup_failed=1
	elif ! assert_barrier_marker_ledger_clear; then
		exit_status=125
		pre_cleanup_failed=1
		echo "same-state barrier marker ledger was not completely retired" >&2
	else
		sync_barrier_created_flags_after_authority || {
			pre_cleanup_failed=1
			exit_status=125
		}
	fi
	if ! cleanup_active_stage_child; then
		child_cleanup_failed=1
		exit_status=125
		echo "same-state active stage child cleanup failed; preserving diagnostic root: $capture_root" >&2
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
	if ! title_exterior_cleanup_barrier_marker_authority; then
		pre_cleanup_failed=1
		exit_status=125
		echo "same-state final barrier authority cleanup failed; preserving diagnostic root: $capture_root" >&2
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
		if [[ ! -e "$pause_marker" && ! -L "$pause_marker" ]] && title_exterior_barrier_marker_ledgers_clear; then
			pause_marker_created=0
			pause_marker=""
		elif ! title_exterior_remove_barrier_marker_with_identity \
			"$pause_marker" "$pause_marker_device_inode" "$pause_marker_owner" "$pause_marker_content";
		then
			exit_status=125
			echo "same-state pause marker ownership/content changed; refusing cleanup: $pause_marker" >&2
		else
				title_exterior_clear_barrier_marker_hook_ledger
				pause_marker_created=0
			fi
	fi
	if ! title_exterior_cleanup_barrier_marker_authority \
		|| ! title_exterior_pending_supervisor_ledger_clear \
		|| ! title_exterior_barrier_marker_ledgers_clear; then
		exit_status=125
		echo "same-state cleanup retained durable authority; refusing successful exit" >&2
	elif [[ -n "$deferred_stage_signal" && "$exit_status" != "125" ]]; then
		exit_status="$deferred_stage_signal"
	fi
	release_title_exterior_evidence_lock
	trap - HUP INT TERM
	exit "$exit_status"
}
if [[ "$RESOURCE_PROBE" != "home-retire" ]]; then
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
fi

retire_same_state_home_exact() {
	local home="$1" expected_identity="$2" reservation="$3" anchor="$4" anchor_identity="$5" nonce="$6"
	[[ -n "$home" && -d "$home" && ! -L "$home" \
		&& "$expected_identity" =~ ^[0-9]+:[0-9]+$ \
		&& "$anchor_identity" =~ ^[0-9]+:[0-9]+$ \
		&& "$nonce" =~ ^[0-9a-f]{32}$ ]] || return 125
	resource_probe_python "$home" "$expected_identity" "$reservation" "$anchor" "$anchor_identity" "$nonce" <<'PY'
import os
import re
import stat
import sys
from pathlib import Path

root = Path(sys.argv[1])
expected_identity = sys.argv[2]
reservation = Path(sys.argv[3])
anchor = Path(sys.argv[4])
expected_anchor_identity = sys.argv[5]
expected_nonce = sys.argv[6]
expected_uid = os.getuid()
probe_enabled = "_RESOURCE_PROBE_FDS" in globals()
probe_root = Path(os.environ.get("TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT", "")) if probe_enabled else None
probe_root_fd, probe_parent_fd, probe_ancestor_fd = (
    _RESOURCE_PROBE_FDS if probe_enabled else (-1, -1, -1)
)
expected_probe_root = os.environ.get("TSURI_TITLE_EXTERIOR_RESOURCE_PROBE_ROOT_IDENTITY", "")
expected_probe_parent = os.environ.get("TSURI_TITLE_EXTERIOR_RESOURCE_PROBE_PARENT_IDENTITY", "")
expected_probe_ancestor = os.environ.get("TSURI_TITLE_EXTERIOR_RESOURCE_PROBE_ANCESTOR_IDENTITY", "")
directory_flag = getattr(os, "O_DIRECTORY", 0)
nofollow = getattr(os, "O_NOFOLLOW", 0)
nonblock = getattr(os, "O_NONBLOCK", 0)
cloexec = getattr(os, "O_CLOEXEC", 0)
allowed_root_entries = {"Library"}


def fail(message: str) -> None:
    print(f"same-state HOME retirement refused: {message}", file=sys.stderr)
    raise SystemExit(125)


def identity(value: os.stat_result) -> str:
    return f"{value.st_dev}:{value.st_ino}"


def assert_probe_authority() -> None:
    if not probe_enabled:
        return
    private_fd = -1
    try:
        root_value = os.fstat(probe_root_fd)
        parent_value = os.fstat(probe_parent_fd)
        ancestor_value = os.fstat(probe_ancestor_fd)
        private_fd = os.open(
            "private",
            os.O_RDONLY | directory_flag | nofollow | nonblock | cloexec,
            dir_fd=probe_ancestor_fd,
        )
        parent_path_value = os.stat("tmp", dir_fd=private_fd, follow_symlinks=False)
        root_path_value = os.stat(probe_root.name, dir_fd=probe_parent_fd, follow_symlinks=False)
    except OSError as error:
        fail(f"held probe authority is unavailable: {error}")
    finally:
        if private_fd >= 0:
            os.close(private_fd)
    if (root.parent != probe_root
            or identity(root_value) != expected_probe_root
            or identity(parent_value) != expected_probe_parent
            or identity(ancestor_value) != expected_probe_ancestor
            or identity(parent_path_value) != expected_probe_parent
            or identity(root_path_value) != expected_probe_root
            or not stat.S_ISDIR(root_value.st_mode)
            or root_value.st_uid != expected_uid
            or stat.S_IMODE(root_value.st_mode) != 0o700):
        fail("held probe root/ancestor pathname binding changed")


def read_ascii(fd: int) -> str:
    try:
        return os.pread(fd, 4096, 0).decode("ascii").rstrip("\n")
    except (OSError, UnicodeError) as error:
        fail(f"authority record is unreadable: {error}")


def root_path_is_bound(parent_fd: int, root_fd: int) -> os.stat_result:
    assert_probe_authority()
    root_value = os.fstat(root_fd)
    try:
        path_value = os.stat(root.name, dir_fd=parent_fd, follow_symlinks=False)
    except OSError as error:
        fail(f"HOME pathname changed: {error}")
    if (identity(root_value) != expected_identity
            or identity(path_value) != expected_identity
            or not stat.S_ISDIR(root_value.st_mode)
            or not stat.S_ISDIR(path_value.st_mode)
            or root_value.st_uid != expected_uid
            or path_value.st_uid != expected_uid
            or stat.S_IMODE(root_value.st_mode) != 0o700
            or stat.S_IMODE(path_value.st_mode) != 0o700
            or root_value.st_nlink < 2 or path_value.st_nlink < 2):
        fail("HOME root fd/path/dev:ino/uid/mode binding changed")
    return root_value


def open_child(parent_fd: int, name: str) -> tuple[int, os.stat_result]:
    try:
        child_fd = os.open(
            name,
            os.O_RDONLY | nofollow | nonblock | cloexec,
            dir_fd=parent_fd,
        )
    except OSError as error:
        fail(f"HOME entry {name!r} is not an openable non-symlink: {error}")
    value = os.fstat(child_fd)
    try:
        path_value = os.stat(name, dir_fd=parent_fd, follow_symlinks=False)
    except OSError as error:
        os.close(child_fd)
        fail(f"HOME entry {name!r} pathname changed: {error}")
    if (identity(value) != identity(path_value)
            or value.st_uid != expected_uid
            or path_value.st_uid != expected_uid
            or value.st_nlink < 1 or path_value.st_nlink < 1):
        os.close(child_fd)
        fail(f"HOME entry {name!r} identity changed")
    return child_fd, value


def validate_tree(directory_fd: int) -> dict[str, tuple[str, object]]:
    snapshot: dict[str, tuple[str, object]] = {}
    for name in sorted(os.listdir(directory_fd)):
        if not name or "/" in name or name in {".", ".."}:
            fail("HOME entry basename is invalid")
        child_fd, value = open_child(directory_fd, name)
        try:
            if stat.S_ISDIR(value.st_mode):
                if stat.S_IMODE(value.st_mode) & 0o022 or value.st_nlink < 2:
                    fail(f"HOME directory {name!r} mode/link count is unsafe")
                snapshot[name] = ("directory", (identity(value), validate_tree(child_fd)))
            elif stat.S_ISREG(value.st_mode):
                if value.st_nlink != 1:
                    fail(f"HOME regular file {name!r} has an extra hardlink")
                snapshot[name] = ("regular", identity(value))
            else:
                fail(f"HOME entry {name!r} has an unsupported or symlink type")
        finally:
            os.close(child_fd)
    return snapshot


def retire_tree(
    root_parent_fd: int,
    root_fd: int,
    directory_fd: int,
    snapshot: dict[str, tuple[str, object]],
    directory_binding,
    retired_top_level_bindings: list,
) -> None:
    root_path_is_bound(root_parent_fd, root_fd)
    if directory_binding is not None:
        directory_binding.verify()
    for name in sorted(snapshot):
        root_path_is_bound(root_parent_fd, root_fd)
        if directory_binding is not None:
            directory_binding.verify()
        kind, saved = snapshot[name]
        child_fd, value = open_child(directory_fd, name)
        try:
            if kind == "directory":
                saved_identity, children = saved
                if not stat.S_ISDIR(value.st_mode) or identity(value) != saved_identity:
                    fail(f"HOME directory {name!r} changed before retirement")
                root_path_is_bound(root_parent_fd, root_fd)
                if directory_binding is not None:
                    directory_binding.verify()
                child_binding = quarantine_manager.isolate(
                    directory_fd,
                    name,
                    child_fd,
                    saved_identity,
                    f"HOME directory {name!r}",
                )
                child_binding.verify()
                retire_tree(
                    root_parent_fd,
                    root_fd,
                    child_fd,
                    children,
                    child_binding,
                    retired_top_level_bindings,
                )
                child_binding.verify()
                if os.listdir(child_fd):
                    fail(f"HOME directory {name!r} is not empty after exact retirement")
                child_binding.verify()
                child_binding.rmdir()
                if directory_binding is None:
                    child_binding.verify_source_absent()
                    retired_top_level_bindings.append(child_binding)
                os.fsync(directory_fd)
            else:
                if (not stat.S_ISREG(value.st_mode)
                        or value.st_nlink != 1
                        or identity(value) != saved):
                    fail(f"HOME regular file {name!r} changed before retirement")
                root_path_is_bound(root_parent_fd, root_fd)
                if directory_binding is not None:
                    directory_binding.verify()
                child_binding = quarantine_manager.isolate(
                    directory_fd,
                    name,
                    child_fd,
                    saved,
                    f"HOME regular file {name!r}",
                )
                child_binding.unlink()
                if directory_binding is None:
                    child_binding.verify_source_absent()
                    retired_top_level_bindings.append(child_binding)
                os.fsync(directory_fd)
        finally:
            os.close(child_fd)
    root_path_is_bound(root_parent_fd, root_fd)
    if directory_binding is not None:
        directory_binding.verify()
    os.fsync(directory_fd)


if (not root.is_absolute() or root.parent != reservation.parent
        or root.parent != anchor.parent
        or not re.fullmatch(r"[A-Za-z0-9._-]+", root.name)
        or not re.fullmatch(r"[A-Za-z0-9._-]+", reservation.name)
        or not re.fullmatch(r"[A-Za-z0-9._-]+", anchor.name)):
    fail("HOME authority paths are not sibling simple names")

assert_probe_authority()
parent_fd = (
    os.dup(probe_root_fd)
    if probe_enabled
    else os.open(
        root.parent,
        os.O_RDONLY | directory_flag | nofollow | nonblock | cloexec,
    )
)
root_fd = reservation_fd = anchor_fd = -1
quarantine_manager = None
retired_top_level_bindings = []


def assert_retirement_authority() -> None:
    root_path_is_bound(parent_fd, root_fd)


def verify_retired_top_level_absence() -> None:
    root_path_is_bound(parent_fd, root_fd)
    for retired_binding in retired_top_level_bindings:
        retired_binding.verify_source_absent()


def verify_final_home_root_top_level_empty() -> None:
    root_path_is_bound(parent_fd, root_fd)
    try:
        top_names = set(os.listdir(root_fd))
    except OSError as error:
        fail(f"HOME root top-level enumeration failed: {error}")
    if top_names:
        fail(
            "HOME root has top-level entries after final retirement: "
            f"{sorted(top_names)}"
        )


def finish_home_quarantine_after_public_absence() -> None:
    verify_retired_top_level_absence()
    quarantine_manager.finish()
    # This final finite observation is the HOME retirement rc=0 linearization.
    # A later external creation is a new event and remains untouched.
    verify_retired_top_level_absence()
    verify_final_home_root_top_level_empty()


try:
    root_fd = os.open(
        root.name,
        os.O_RDONLY | directory_flag | nofollow | nonblock | cloexec,
        dir_fd=parent_fd,
    )
    reservation_fd = os.open(
        reservation.name,
        os.O_RDONLY | nofollow | nonblock | cloexec,
        dir_fd=parent_fd,
    )
    anchor_fd = os.open(
        anchor.name,
        os.O_RDONLY | nofollow | nonblock | cloexec,
        dir_fd=parent_fd,
    )
    root_value = root_path_is_bound(parent_fd, root_fd)
    parent_identity = identity(os.fstat(parent_fd))
    reservation_value = os.fstat(reservation_fd)
    reservation_path_value = os.stat(
        reservation.name, dir_fd=parent_fd, follow_symlinks=False
    )
    anchor_value = os.fstat(anchor_fd)
    anchor_path_value = os.stat(anchor.name, dir_fd=parent_fd, follow_symlinks=False)
    if (not stat.S_ISREG(reservation_value.st_mode)
            or reservation_value.st_uid != expected_uid
            or stat.S_IMODE(reservation_value.st_mode) != 0o600
            or reservation_value.st_nlink != 1
            or identity(reservation_value) != identity(reservation_path_value)):
        fail("HOME reservation identity/owner/mode changed")
    if (not stat.S_ISREG(anchor_value.st_mode)
            or anchor_value.st_uid != expected_uid
            or stat.S_IMODE(anchor_value.st_mode) != 0o600
            or anchor_value.st_nlink != 1
            or identity(anchor_value) != expected_anchor_identity
            or identity(anchor_path_value) != expected_anchor_identity):
        fail("HOME anchor identity/owner/mode changed")
    reservation_fields = read_ascii(reservation_fd).split("\t")
    if (len(reservation_fields) != 7
            or reservation_fields[0] != "READY"
            or reservation_fields[1] != root.name
            or reservation_fields[2] != expected_identity
            or reservation_fields[3] != str(expected_uid)
            or reservation_fields[4] != "0700"):
        fail("HOME reservation record is not bound to the root")
    anchor_fields = read_ascii(anchor_fd).split("\t")
    if (len(anchor_fields) != 9
            or anchor_fields[0] != "TRANSFERRED"
            or anchor_fields[1] != expected_nonce
            or anchor_fields[2] != root.name
            or anchor_fields[3] != expected_identity
            or anchor_fields[4] != identity(reservation_value)
            or anchor_fields[5] != str(expected_uid)
            or anchor_fields[6] != "0700"
            or anchor_fields[8] != parent_identity):
        fail("HOME transferred anchor is not bound to the held root")
    root_path_is_bound(parent_fd, root_fd)
    top_names = set(os.listdir(root_fd))
    if not top_names.issubset(allowed_root_entries):
        fail(f"HOME contains non-allowlisted top-level entries: {sorted(top_names)}")
    root_path_is_bound(parent_fd, root_fd)
    snapshot = validate_tree(root_fd)
    root_path_is_bound(parent_fd, root_fd)
    quarantine_manager = SameStatePrivateQuarantine(
        parent_fd,
        "HOME retirement",
        assert_retirement_authority,
    )
    retire_tree(
        parent_fd,
        root_fd,
        root_fd,
        snapshot,
        None,
        retired_top_level_bindings,
    )
    root_path_is_bound(parent_fd, root_fd)
    if os.listdir(root_fd):
        fail("HOME root is not empty after exact child retirement")
    final_root = root_path_is_bound(parent_fd, root_fd)
    if (identity(final_root) != expected_identity
            or stat.S_IMODE(final_root.st_mode) != stat.S_IMODE(root_value.st_mode)
            or final_root.st_uid != root_value.st_uid):
        fail("HOME root inode/mode/uid changed during retirement")
    finish_home_quarantine_after_public_absence()
finally:
    if quarantine_manager is not None:
        quarantine_manager.release()
    for descriptor in (anchor_fd, reservation_fd, root_fd, parent_fd):
        if descriptor >= 0:
            os.close(descriptor)
PY
}

if [[ "$RESOURCE_PROBE" == "home-retire" ]]; then
	resource_probe_assert_held_authority || exit 125
	if retire_same_state_home_exact "$1" "$2" "$3" "$4" "$5" "$6"; then
		_resource_probe_helper_status=0
	else
		_resource_probe_helper_status=$?
	fi
	if ! resource_probe_assert_held_authority; then
		exit 125
	fi
	exit "$_resource_probe_helper_status"
fi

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
	local home_identity="$5"
	local home_reservation="$6"
	local home_anchor="$7"
	local home_anchor_identity="$8"
	local home_nonce="$9"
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
	retire_same_state_home_exact \
		"$home_root" "$home_identity" "$home_reservation" \
		"$home_anchor" "$home_anchor_identity" "$home_nonce"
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
	capture_state "$baseline_root" "$baseline_home" "$state" "$capture_root/baseline/$state.png" \
		"$baseline_home_inode" "$baseline_home_reservation" "$baseline_home_anchor" \
		"$baseline_home_anchor_inode" "$baseline_home_nonce"
	capture_state "$ROOT" "$after_home" "$state" "$capture_root/after/$state.png" \
		"$after_home_inode" "$after_home_reservation" "$after_home_anchor" \
		"$after_home_anchor_inode" "$after_home_nonce"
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
	title_exterior_copy_barrier_marker_to_hook_ledger || exit 125
	pause_marker_device_inode="$title_exterior_barrier_marker_inode"
	pause_marker_owner="$title_exterior_barrier_marker_owner"
	pause_marker_content="$title_exterior_barrier_marker_content"
	pause_marker_created=1
	title_exterior_acknowledge_barrier_marker \
		"$title_exterior_barrier_marker_hook_path" \
		"$title_exterior_barrier_marker_hook_tmp" \
		"$title_exterior_barrier_marker_hook_anchor" \
		"$title_exterior_barrier_marker_hook_anchor_inode" \
		"$title_exterior_barrier_marker_hook_nonce" \
		"$title_exterior_barrier_marker_hook_inode" \
		"$title_exterior_barrier_marker_hook_owner" \
		"$title_exterior_barrier_marker_hook_content" || exit 125
	while [[ -e "$pause_gate" || -L "$pause_gate" ]]; do
		sleep 0.05
	done
	title_exterior_remove_barrier_marker "$pause_marker" || exit 125
	title_exterior_cleanup_barrier_marker_authority || exit 125
	pause_marker_created=0
	pause_marker=""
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
		title_exterior_copy_barrier_marker_to_hook_ledger || exit 125
		title_exterior_acknowledge_barrier_marker \
			"$title_exterior_barrier_marker_hook_path" \
			"$title_exterior_barrier_marker_hook_tmp" \
			"$title_exterior_barrier_marker_hook_anchor" \
			"$title_exterior_barrier_marker_hook_anchor_inode" \
			"$title_exterior_barrier_marker_hook_nonce" \
			"$title_exterior_barrier_marker_hook_inode" \
			"$title_exterior_barrier_marker_hook_owner" \
			"$title_exterior_barrier_marker_hook_content" || exit 125
	fi
	if ! stage_and_atomic_replace_locked "$transaction_root/stage/${target##*/}" "$target" "$barrier_gate"; then
		title_exterior_cleanup_barrier_marker_authority || true
		[[ -z "$barrier_marker" ]] || title_exterior_remove_barrier_marker "$barrier_marker" || true
		echo "same-state publish refused at atomic replace boundary" >&2
		exit 125
	fi
	if [[ -n "$barrier_marker" ]]; then
		title_exterior_remove_barrier_marker "$barrier_marker" || exit 125
		title_exterior_cleanup_barrier_marker_authority || exit 125
	fi
	publish_move_count=$((publish_move_count + 1))
	if [[ "${TSURI_TITLE_EXTERIOR_FAIL_AFTER_PUBLISH_MOVES:-}" == "$publish_move_count" ]]; then
		echo "injected same-state publish failure after move $publish_move_count" >&2
		exit 91
	fi
done
transaction_committed=1
echo "title_exterior_same_state_capture: 8 fresh baseline/after pairs from $BASELINE_REF"
