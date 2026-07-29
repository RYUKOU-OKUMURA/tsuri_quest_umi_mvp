#!/usr/bin/env python3
"""Run one export verification command with a bounded process-group lifetime."""

from __future__ import annotations

import argparse
import ctypes
from dataclasses import dataclass, field
import json
import math
import os
from pathlib import Path
import re
import signal
import secrets
import stat
import subprocess
import sys
import time
from typing import Callable


TIMEOUT_EXIT_CODE = 124
PROCESS_GROUP_CLEANUP_EXIT_CODE = 125
DEFAULT_TERM_GRACE_SECONDS = 1.0
MACOS_LSOF_TIMEOUT_SECONDS = 5.0
DEFAULT_SURVIVOR_EXIT_POLICY = "strict"
PRESERVE_SURVIVOR_EXIT_POLICY = "preserve-original-on-verified-cleanup"
SURVIVOR_EXIT_POLICIES = frozenset(
    {DEFAULT_SURVIVOR_EXIT_POLICY, PRESERVE_SURVIVOR_EXIT_POLICY}
)
HANDLED_SIGNALS = (signal.SIGINT, signal.SIGTERM, signal.SIGHUP)
OWNER_LEASE_PATH_ENV = "TSURI_TITLE_GUARD_OWNER_LEASE_PATH"
OWNER_LEASE_ID_ENV = "TSURI_TITLE_GUARD_OWNER_LEASE_ID"
HANDOFF_RECORD_ENV = "TSURI_EXPORT_COMMAND_RUNNER_HANDOFF_RECORD"
OWNER_LEASE_FD = 9


class OwnerLeaseError(ValueError):
    """The run-owned lease cannot be safely inherited or inspected."""


class ProcessIdentityReservationError(OwnerLeaseError):
    """Identity reservation failed after observing a possible child identity."""

    def __init__(self, message: str, last_identity: dict[str, str] | None) -> None:
        super().__init__(message)
        self.last_identity = last_identity


def validate_survivor_exit_policy(raw_policy: str) -> str:
    """Accept only an explicit, fail-closed survivor result policy."""
    if raw_policy not in SURVIVOR_EXIT_POLICIES:
        raise OwnerLeaseError(f"unknown survivor exit policy: {raw_policy!r}")
    return raw_policy


@dataclass(frozen=True)
class OwnerLeaseHolder:
    pid: int
    # Legacy field name retained for coordinator compatibility; it stores the
    # precise generation token, never display-only lstart.
    start: str

    @property
    def generation(self) -> str:
        """Expose the authority token without changing the legacy field name."""
        return self.start


@dataclass
class _CleanupCoordinator:
    """Own one cleanup attempt across signal, exception, and finally paths."""

    owner: str = "none"
    phase: str = "idle"
    pending_signal: int | None = None
    interrupt_dispatched: bool = False
    invocation_count: int = 0
    emergency_invocations: int = 0
    wait_count: int = 0
    wait_started: bool = False
    wait_pending: bool = False
    wait_completed: bool = False
    wait_result: int | None = None
    completed: bool = False
    result: bool = False
    failure: bool = False
    # Once an exact actor/inspection failure is observed it is monotonic.  A
    # later emergency pass may retire additional actors, but cannot turn the
    # original fail-closed result into success.
    sticky_failure: bool = False
    last_cleanup_result: bool | None = None
    term_group_ledger: set[int] = field(default_factory=set)
    kill_group_ledger: set[int] = field(default_factory=set)
    term_process_ledger: set[tuple[int, str]] = field(default_factory=set)
    kill_process_ledger: set[tuple[int, str]] = field(default_factory=set)
    term_direct_ledger: set[tuple[int, str]] = field(default_factory=set)
    kill_direct_ledger: set[tuple[int, str]] = field(default_factory=set)
    group_covered: dict[int, set[tuple[int, str]]] = field(default_factory=dict)
    group_unverified: dict[int, set[int]] = field(default_factory=dict)
    fallback_failures: set[int] = field(default_factory=set)
    emergency_fallback_failures: set[int] = field(default_factory=set)

    def record_signal(self, signum: int) -> None:
        if self.pending_signal is None:
            self.pending_signal = signum

    def begin(self, owner: str) -> bool:
        if self.completed:
            return False
        if self.owner != "none":
            return False
        if owner not in {"normal", "emergency"}:
            raise ValueError(f"invalid cleanup owner: {owner}")
        self.owner = owner
        self.invocation_count += 1
        if owner == "emergency":
            self.emergency_invocations += 1
        return True

    def begin_emergency_fallback(self) -> bool:
        if self.completed or self.emergency_invocations:
            return False
        self.owner = "emergency"
        self.invocation_count += 1
        self.emergency_invocations += 1
        return True

    def wait_once(self, callback: Callable[[], int]) -> int:
        if self.wait_completed:
            return self.wait_result if self.wait_result is not None else 0
        if self.wait_started:
            raise ChildProcessError("managed child wait callback already started")
        self.wait_started = True
        self.wait_pending = True
        self.wait_count += 1
        result = callback()
        self.wait_pending = False
        self.wait_completed = True
        self.wait_result = result
        return result

    def complete_wait(self, result: int) -> None:
        """Record a callback that reaped before a pending signal was delivered."""
        self.wait_started = True
        self.wait_pending = False
        self.wait_completed = True
        self.wait_result = result

    def finish(self, result: bool) -> None:
        if self.sticky_failure:
            result = False
        self.result = result
        self.failure = self.sticky_failure or not result
        self.phase = "done" if result else "failed"
        self.owner = "completed"
        self.completed = True

    def phase_process_ledger(self, signum: int) -> set[tuple[int, str]]:
        return self.term_process_ledger if signum == signal.SIGTERM else self.kill_process_ledger

    def phase_group_ledger(self, signum: int) -> set[int]:
        return self.term_group_ledger if signum == signal.SIGTERM else self.kill_group_ledger

    def phase_direct_ledger(self, signum: int) -> set[tuple[int, str]]:
        return self.term_direct_ledger if signum == signal.SIGTERM else self.kill_direct_ledger


def _parse_identity(raw_identity: str) -> tuple[int, int]:
    try:
        device, inode = (int(part) for part in raw_identity.split(":", 1))
    except (TypeError, ValueError) as error:
        raise OwnerLeaseError("owned lease identity is invalid") from error
    if device < 0 or inode <= 0:
        raise OwnerLeaseError("owned lease identity is invalid")
    return device, inode


def _validate_lease_path(lease_path: str, raw_identity: str) -> tuple[int, int]:
    if not lease_path or not os.path.isabs(lease_path):
        raise OwnerLeaseError("owned lease path must be absolute")
    expected = _parse_identity(raw_identity)
    try:
        path_stat = os.stat(lease_path, follow_symlinks=False)
    except OSError as error:
        raise OwnerLeaseError(f"owned lease path is unavailable: {error}") from error
    if (
        path_stat.st_uid != os.getuid()
        or not stat.S_ISREG(path_stat.st_mode)
        or (path_stat.st_dev, path_stat.st_ino) != expected
    ):
        raise OwnerLeaseError("owned lease path owner/type/identity is invalid")
    if os.path.realpath(lease_path) != lease_path:
        raise OwnerLeaseError("owned lease path contains a symlink")
    return expected


def _owner_lease_configuration() -> tuple[str, str] | None:
    lease_path = os.environ.get(OWNER_LEASE_PATH_ENV)
    lease_identity = os.environ.get(OWNER_LEASE_ID_ENV)
    if lease_path is None and lease_identity is None:
        return None
    if not lease_path or not lease_identity:
        raise OwnerLeaseError("owned lease path/identity contract is incomplete")
    _validate_lease_path(lease_path, lease_identity)
    return lease_path, lease_identity


def open_owner_lease() -> int | None:
    configuration = _owner_lease_configuration()
    if configuration is None:
        return None
    lease_path, lease_identity = configuration
    expected = _parse_identity(lease_identity)
    opened_fd: int | None = None
    fd_transferred = False
    try:
        opened_fd = os.open(lease_path, os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0))
        fd_stat = os.fstat(opened_fd)
        if (
            fd_stat.st_uid != os.getuid()
            or not stat.S_ISREG(fd_stat.st_mode)
            or (fd_stat.st_dev, fd_stat.st_ino) != expected
        ):
            raise OwnerLeaseError("owned lease fd owner/type/identity is invalid")
        os.dup2(opened_fd, OWNER_LEASE_FD, inheritable=True)
        fd_transferred = True
        if opened_fd != OWNER_LEASE_FD:
            original_fd = opened_fd
            opened_fd = None
            os.close(original_fd)
        return OWNER_LEASE_FD
    except OwnerLeaseError:
        raise
    except OSError as error:
        raise OwnerLeaseError(f"owned lease cannot be opened safely: {error}") from error
    finally:
        if opened_fd is not None and not (fd_transferred and opened_fd == OWNER_LEASE_FD):
            original_fd = opened_fd
            opened_fd = None
            try:
                os.close(original_fd)
            except OSError:
                pass


def _candidate_churn(pid: int) -> bool:
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return True
    except PermissionError as error:
        raise OwnerLeaseError("owned lease candidate cannot be inspected") from error
    except OSError as error:
        raise OwnerLeaseError("owned lease candidate liveness is unknown") from error
    return False


def _owner_lease_holder(pid: int) -> OwnerLeaseHolder | None:
    try:
        generation = _precise_generation_token(pid)
    except OwnerLeaseError:
        if _candidate_churn(pid):
            return None
        raise
    if generation:
        return OwnerLeaseHolder(pid=pid, start=generation)
    if _process_is_zombie(pid) or _candidate_churn(pid):
        return None
    raise OwnerLeaseError("owned lease holder precise generation is unavailable")


def _parse_lsof_records(stdout: str) -> list[dict[str, str]]:
    records: list[dict[str, str]] = []
    current: dict[str, str] | None = None
    allowed = set("pufDitn")
    for line in stdout.splitlines():
        if not line or line[0] not in allowed:
            raise OwnerLeaseError("lsof returned a malformed lease record")
        key, value = line[0], line[1:]
        if key == "p":
            if current is not None:
                records.append(current)
            current = {"p": value}
        elif current is None:
            raise OwnerLeaseError("lsof returned an incomplete lease record")
        elif key in current:
            if key != "f":
                raise OwnerLeaseError("lsof returned an incomplete lease record")
            previous = current
            records.append(previous)
            current = {
                shared_key: previous[shared_key]
                for shared_key in ("p", "u")
                if shared_key in previous
            }
            current["f"] = value
        else:
            current[key] = value
    if current is not None:
        records.append(current)
    return records


def _lsof_device_matches(raw_device: str, expected_device: int) -> bool:
    return raw_device in {str(expected_device), hex(expected_device)}


def _scan_linux_fd_holders(
    lease_path: str,
    expected: tuple[int, int],
    fd_numbers: tuple[int, ...],
) -> list[OwnerLeaseHolder]:
    holders: list[OwnerLeaseHolder] = []
    for entry in sorted(os.listdir("/proc")):
        if not entry.isdigit():
            continue
        pid = int(entry)
        process_root = f"/proc/{entry}"
        try:
            process_stat = os.stat(process_root, follow_symlinks=False)
            if process_stat.st_uid != os.getuid():
                continue
            status_text = Path(process_root, "status").read_text(encoding="utf-8")
            uid_line = next((line for line in status_text.splitlines() if line.startswith("Uid:")), "")
            uid_values = uid_line.split()[1:]
            if len(uid_values) < 2 or any(int(value) != os.getuid() for value in uid_values[:2]):
                continue
            for fd_number in fd_numbers:
                fd_path = f"{process_root}/fd/{fd_number}"
                try:
                    fd_target = os.readlink(fd_path)
                except FileNotFoundError:
                    # A live process without this FD is simply not a holder.
                    # Only a disappearing /proc entry is scan churn; do not
                    # turn every ordinary close_fds process into rc125.
                    if _candidate_churn(pid):
                        continue
                    continue
                if fd_target != lease_path:
                    continue
                fd_stat = os.stat(fd_path, follow_symlinks=True)
                if (
                    fd_stat.st_uid != os.getuid()
                    or not stat.S_ISREG(fd_stat.st_mode)
                    or (fd_stat.st_dev, fd_stat.st_ino) != expected
                ):
                    raise OwnerLeaseError("Linux lease fd owner/type/identity is invalid")
                stat_text = Path(process_root, "stat").read_text(encoding="utf-8")
                state = stat_text.split(") ", 1)[1].split()[0]
                if state == "Z":
                    continue
                holder = _owner_lease_holder(pid)
                if holder is not None:
                    holders.append(holder)
                break
        except FileNotFoundError:
            if not _candidate_churn(pid):
                raise OwnerLeaseError("Linux lease candidate disappeared during inspection")
        except PermissionError as error:
            if not _candidate_churn(pid):
                raise OwnerLeaseError("Linux lease candidate permission changed") from error
        except (OSError, ValueError, IndexError) as error:
            raise OwnerLeaseError("Linux lease candidate could not be verified") from error
    return holders


def _scan_linux_lease_holders(lease_path: str, expected: tuple[int, int]) -> list[OwnerLeaseHolder]:
    return _scan_linux_fd_holders(lease_path, expected, (OWNER_LEASE_FD,))


def _scan_macos_fd_holders(
    lease_path: str,
    expected: tuple[int, int],
    fd_numbers: tuple[int, ...],
) -> list[OwnerLeaseHolder]:
    lsof_path = "/usr/sbin/lsof"
    try:
        result = subprocess.run(
            [
                lsof_path,
                "-a",
                "-n",
                "-l",
                "-F",
                "pufDitn",
                "-d",
                ",".join(str(fd) for fd in fd_numbers),
                lease_path,
            ],
            check=False,
            capture_output=True,
            text=True,
            timeout=MACOS_LSOF_TIMEOUT_SECONDS,
        )
    except (OSError, subprocess.SubprocessError) as error:
        raise OwnerLeaseError(f"lsof lease scan failed: {error}") from error
    if result.stderr.strip() or result.returncode not in (0, 1):
        raise OwnerLeaseError("lsof lease scan returned an error")
    holders: list[OwnerLeaseHolder] = []
    for record in _parse_lsof_records(result.stdout):
        try:
            pid = int(record["p"])
        except (KeyError, ValueError) as error:
            raise OwnerLeaseError("lsof lease PID is invalid") from error
        if (
            record.get("u") == str(os.getuid())
            and record.get("t") == "REG"
            and record.get("f", "").rstrip("rwu") in {str(fd) for fd in fd_numbers}
            and record.get("i") == str(expected[1])
            and record.get("n") == lease_path
            and _lsof_device_matches(record.get("D", ""), expected[0])
        ):
            holder = _owner_lease_holder(pid)
            if holder is not None:
                holders.append(holder)
    return holders


def _scan_macos_lease_holders(lease_path: str, expected: tuple[int, int]) -> list[OwnerLeaseHolder]:
    return _scan_macos_fd_holders(lease_path, expected, (OWNER_LEASE_FD,))


def _scan_fd_holders(
    lease_path: str,
    lease_identity: str,
    fd_numbers: tuple[int, ...],
) -> list[OwnerLeaseHolder]:
    expected = _validate_lease_path(lease_path, lease_identity)
    if sys.platform.startswith("linux"):
        scanner = lambda path, identity: _scan_linux_fd_holders(path, identity, fd_numbers)
    elif sys.platform == "darwin":
        scanner = lambda path, identity: _scan_macos_fd_holders(path, identity, fd_numbers)
    else:
        raise OwnerLeaseError(f"unsupported lease inspection platform: {sys.platform}")
    last_error: OwnerLeaseError | None = None
    for _attempt in range(3):
        try:
            holders = sorted(set(scanner(lease_path, expected)), key=lambda holder: (holder.pid, holder.start))
            _validate_lease_path(lease_path, lease_identity)
            return holders
        except OwnerLeaseError as error:
            last_error = error
            time.sleep(0.01)
    raise last_error or OwnerLeaseError("owned lease scan failed")


def scan_owner_lease_holders(lease_path: str, lease_identity: str) -> list[OwnerLeaseHolder]:
    return _scan_fd_holders(lease_path, lease_identity, (OWNER_LEASE_FD,))


def scan_secondary_lease_holders(lease_path: str, lease_identity: str) -> list[OwnerLeaseHolder]:
    return _scan_fd_holders(lease_path, lease_identity, (1, 2))


class CommandInterrupted(BaseException):
    def __init__(self, signum: int) -> None:
        super().__init__(signum)
        self.signum = signum


def _unblock_handled_signals_in_child() -> None:
    """Undo the supervisor-only reservation mask before child exec."""
    signal.pthread_sigmask(signal.SIG_UNBLOCK, HANDLED_SIGNALS)


def positive_finite(value: str, label: str) -> float:
    try:
        parsed = float(value)
    except ValueError as error:
        raise ValueError(f"{label} must be a positive finite number: {value!r}") from error
    if not math.isfinite(parsed) or parsed <= 0.0:
        raise ValueError(f"{label} must be a positive finite number: {value!r}")
    return parsed


def _process_field(process_id: int, field: str) -> str:
    try:
        return subprocess.check_output(
            ["ps", "-o", f"{field}=", "-p", str(process_id)],
            text=True,
            stderr=subprocess.DEVNULL,
        ).strip()
    except subprocess.CalledProcessError as error:
        # `ps -p` uses status 1 for an absent PID on some platforms.  Other
        # subprocess failures are inspection errors, never evidence of exit.
        if error.returncode == 1:
            return ""
        raise OwnerLeaseError(f"process {process_id} field {field} is unknown") from error
    except OSError as error:
        raise OwnerLeaseError(f"process {process_id} field {field} is unknown") from error


def _precise_generation_snapshot(process_id: int) -> str | None:
    """Read a generation or distinguish an absent/churned PID from failure."""
    try:
        return _precise_generation_token(process_id)
    except OwnerLeaseError as generation_error:
        # A failed precise read is not itself evidence that a PID retired.
        # In particular, Darwin's proc_pidinfo can reject an unreaped zombie
        # while kill(pid, 0) still succeeds.  Only a current zombie state or
        # a second check that proves the PID is absent may cross this boundary.
        try:
            state = _process_field(process_id, "stat")
        except OwnerLeaseError:
            raise generation_error
        if state.startswith("Z"):
            return None
        if state:
            raise generation_error
        try:
            os.kill(process_id, 0)
        except ProcessLookupError:
            return None
        except PermissionError as error:
            raise OwnerLeaseError(
                "process retirement could not be verified after generation failure"
            ) from error
        except OSError as error:
            raise OwnerLeaseError(
                "process retirement inspection failed after generation failure"
            ) from error
        raise generation_error


def _process_identity(process_id: int) -> dict[str, str] | None:
    generation_before = _precise_generation_snapshot(process_id)
    if generation_before is None:
        return None
    start = _process_field(process_id, "lstart")
    command = _process_field(process_id, "command")
    try:
        process_group = str(os.getpgid(process_id))
    except ProcessLookupError:
        return None
    except OSError as error:
        raise OwnerLeaseError(
            f"process {process_id} PGID became uninspectable during identity census"
        ) from error
    generation_after = _precise_generation_snapshot(process_id)
    if generation_after is None:
        return None
    if generation_before != generation_after:
        raise OwnerLeaseError("process generation changed during identity census")
    if not start or not command or not process_group:
        return None
    return {
        "pid": str(process_id),
        "start": start,
        "generation": generation_after,
        "command": command,
        "pgid": process_group,
    }


def _reserve_process_identity(
    process_id: int,
    initial_identity: dict[str, str] | None = None,
) -> dict[str, str]:
    """Capture an exec-stable identity without polling or reaping the child."""
    deadline = time.monotonic() + 0.5
    previous = initial_identity
    stable_since: float | None = None
    while time.monotonic() < deadline:
        current = _process_identity(process_id)
        if current is not None:
            if _process_is_zombie(process_id):
                # The zombie itself is the deferred-reap reservation boundary;
                # one complete identity sample is sufficient at this point.
                return current
            if current == previous:
                if stable_since is None:
                    stable_since = time.monotonic()
                elif time.monotonic() - stable_since >= 0.2:
                    return current
            else:
                previous = current
                stable_since = time.monotonic()
        elif previous is not None and _process_is_zombie(process_id):
            # A short-lived child can reach the deferred-reap zombie boundary
            # before the second ps sample; the first identity still reserves
            # its PID/PGID until the caller performs the eventual wait().
            return previous
        time.sleep(0.01)
    raise ProcessIdentityReservationError(
        "child process identity did not stabilize before cleanup", previous
    )


def _linux_starttime_token_from_stat(raw_stat: bytes, process_id: int) -> str:
    """Parse Linux /proc stat field 22 without trusting the display lstart."""
    try:
        text = raw_stat.decode("ascii")
        open_paren = text.index("(")
        close_paren = text.rindex(")")
        raw_pid = text[:open_paren].strip()
        if int(raw_pid) != process_id:
            raise ValueError("/proc stat PID mismatch")
        fields_after_comm = text[close_paren + 1 :].strip().split()
        # The suffix begins at field 3 (state); field 22 is offset 19.
        raw_starttime = fields_after_comm[19]
        if not raw_starttime.isdigit() or int(raw_starttime) <= 0:
            raise ValueError("/proc stat starttime is invalid")
    except (UnicodeDecodeError, ValueError, IndexError) as error:
        raise OwnerLeaseError("Linux process generation token is malformed") from error
    return f"linux:{raw_starttime}"


class _DarwinProcBsdInfo(ctypes.Structure):
    """The SDK proc_bsdinfo layout used by PROC_PIDTBSDINFO."""

    _fields_ = [
        ("pbi_flags", ctypes.c_uint32),
        ("pbi_status", ctypes.c_uint32),
        ("pbi_xstatus", ctypes.c_uint32),
        ("pbi_pid", ctypes.c_uint32),
        ("pbi_ppid", ctypes.c_uint32),
        ("pbi_uid", ctypes.c_uint32),
        ("pbi_gid", ctypes.c_uint32),
        ("pbi_ruid", ctypes.c_uint32),
        ("pbi_rgid", ctypes.c_uint32),
        ("pbi_svuid", ctypes.c_uint32),
        ("pbi_svgid", ctypes.c_uint32),
        ("rfu_1", ctypes.c_uint32),
        ("pbi_comm", ctypes.c_char * 16),
        ("pbi_name", ctypes.c_char * 32),
        ("pbi_nfiles", ctypes.c_uint32),
        ("pbi_pgid", ctypes.c_uint32),
        ("pbi_pjobc", ctypes.c_uint32),
        ("e_tdev", ctypes.c_uint32),
        ("e_tpgid", ctypes.c_uint32),
        ("pbi_nice", ctypes.c_int32),
        ("pbi_start_tvsec", ctypes.c_uint64),
        ("pbi_start_tvusec", ctypes.c_uint64),
    ]


def _darwin_start_token_from_buffer(raw_info: bytes, process_id: int) -> str:
    expected_size = ctypes.sizeof(_DarwinProcBsdInfo)
    if len(raw_info) != expected_size:
        raise OwnerLeaseError("Darwin proc_pidinfo size is invalid")
    try:
        info = _DarwinProcBsdInfo.from_buffer_copy(raw_info)
    except (TypeError, ValueError) as error:
        raise OwnerLeaseError("Darwin proc_pidinfo payload is malformed") from error
    if info.pbi_pid != process_id:
        raise OwnerLeaseError("Darwin proc_pidinfo PID mismatch")
    if info.pbi_start_tvsec <= 0 or not 0 <= info.pbi_start_tvusec < 1_000_000:
        raise OwnerLeaseError("Darwin process generation token is invalid")
    return f"darwin:{info.pbi_start_tvsec}:{info.pbi_start_tvusec}"


def _darwin_generation_token(process_id: int) -> str:
    try:
        libproc = ctypes.CDLL("/usr/lib/libproc.dylib", use_errno=True)
        proc_pidinfo = libproc.proc_pidinfo
        proc_pidinfo.argtypes = [
            ctypes.c_int,
            ctypes.c_int,
            ctypes.c_uint64,
            ctypes.c_void_p,
            ctypes.c_int,
        ]
        proc_pidinfo.restype = ctypes.c_int
        info = _DarwinProcBsdInfo()
        expected_size = ctypes.sizeof(info)
        returned_size = proc_pidinfo(
            process_id,
            3,  # PROC_PIDTBSDINFO
            0,
            ctypes.byref(info),
            expected_size,
        )
    except (AttributeError, OSError, TypeError) as error:
        raise OwnerLeaseError("Darwin proc_pidinfo is unavailable") from error
    if returned_size != expected_size:
        raise OwnerLeaseError("Darwin proc_pidinfo returned an unexpected size")
    return _darwin_start_token_from_buffer(bytes(info), process_id)


def _precise_generation_token(process_id: int) -> str:
    """Return the kernel generation token; display lstart is never authoritative."""
    if sys.platform.startswith("linux"):
        try:
            raw_stat = Path(f"/proc/{process_id}/stat").read_bytes()
        except OSError as error:
            raise OwnerLeaseError("Linux process generation token is unavailable") from error
        return _linux_starttime_token_from_stat(raw_stat, process_id)
    if sys.platform == "darwin":
        return _darwin_generation_token(process_id)
    raise OwnerLeaseError(f"unsupported process generation platform: {sys.platform}")


def _validate_generation_token(token: object) -> str:
    if not isinstance(token, str) or not re.fullmatch(r"(?:linux:\d+|darwin:\d+:\d+)", token):
        raise OwnerLeaseError("process generation token is malformed")
    return token


def _process_identity_matches(process_id: int, expected: dict[str, str]) -> bool:
    current = _process_identity(process_id)
    try:
        if int(expected["pid"]) != process_id:
            return False
        expected_generation = _validate_generation_token(expected["generation"])
        return current is not None and all(
            current[key] == expected[key] for key in ("command", "pgid")
        ) and _validate_generation_token(current.get("generation")) == expected_generation
    except (KeyError, TypeError, ValueError) as error:
        raise OwnerLeaseError("strict process identity generation is missing") from error


def _saved_generation_matches(process_id: int, expected: dict[str, str]) -> bool:
    """Match a saved actor by PID generation, independent of exec/session fields."""
    try:
        if int(expected["pid"]) != process_id:
            raise OwnerLeaseError("saved actor PID identity was mismatched")
        saved_generation = _validate_generation_token(expected["generation"])
    except (KeyError, TypeError, ValueError) as error:
        raise OwnerLeaseError("saved actor generation identity was malformed") from error
    current = _process_identity(process_id)
    if current is None:
        try:
            os.kill(process_id, 0)
        except ProcessLookupError:
            return False
        except PermissionError as error:
            raise OwnerLeaseError("saved actor generation identity was not inspectable") from error
        except OSError as error:
            raise OwnerLeaseError("saved actor generation identity inspection failed") from error
        raise OwnerLeaseError("saved actor generation identity was unavailable")
    current_generation = _validate_generation_token(current.get("generation"))
    return current_generation == saved_generation


def _generation_after_signal_is_safe(
    process_id: int,
    expected_generation: str,
    observed_identity: dict[str, str] | None = None,
) -> None:
    """Require the same kernel generation, or an unambiguously retired PID."""
    expected_generation = _validate_generation_token(expected_generation)
    if observed_identity is not None:
        try:
            if int(observed_identity["pid"]) != process_id:
                raise OwnerLeaseError("post-signal process PID identity changed")
        except (KeyError, TypeError, ValueError) as error:
            raise OwnerLeaseError("post-signal process identity was malformed") from error
        current_generation = _validate_generation_token(observed_identity.get("generation"))
    else:
        try:
            current_generation = _precise_generation_token(process_id)
        except OwnerLeaseError:
            state = _process_field(process_id, "stat")
            if state.startswith("Z"):
                return
            if not state:
                try:
                    os.kill(process_id, 0)
                except ProcessLookupError:
                    return
                except PermissionError as error:
                    raise OwnerLeaseError(
                        "process retirement could not be verified after signal"
                    ) from error
                except OSError as error:
                    raise OwnerLeaseError(
                        "process retirement inspection failed after signal"
                    ) from error
            raise OwnerLeaseError("process generation became uninspectable after signal")
    if current_generation != expected_generation:
        raise OwnerLeaseError("process generation changed after signal")


def _process_is_zombie(process_id: int) -> bool:
    return _process_field(process_id, "stat").startswith("Z")


def _process_group_members(process_group_id: int) -> list[dict[str, str]]:
    try:
        output = subprocess.check_output(
            ["ps", "-axo", "pid=,pgid="],
            text=True,
            stderr=subprocess.DEVNULL,
        )
    except (OSError, subprocess.SubprocessError) as error:
        raise OwnerLeaseError("child process group could not be inspected") from error
    members: list[dict[str, str]] = []
    for line in output.splitlines():
        fields = line.split()
        if len(fields) != 2:
            continue
        try:
            process_id, current_group = (int(field) for field in fields)
        except ValueError:
            continue
        if current_group != process_group_id:
            continue
        identity = _process_identity(process_id)
        if identity is None:
            if _process_is_zombie(process_id) or _candidate_churn(process_id):
                continue
            raise OwnerLeaseError("child process group member identity was unavailable")
        # The global census row is only a candidate.  Re-read identity after
        # the generation-stable census and never save a PID whose current
        # PGID has already moved away from the requested group.
        if identity["pgid"] != str(process_group_id):
            continue
        members.append(identity)
    return members


def _identity_key(identity: dict[str, str]) -> tuple[str, str, str, str]:
    return identity["pid"], identity["generation"], identity["command"], identity["pgid"]


def _with_process_id(identity: dict[str, str]) -> dict[str, str]:
    return {"pid": str(identity["pid"]), **identity}


def _merge_process_group_members(
    process_group_id: int,
    saved_members: list[dict[str, str]],
    saved_identity: dict[str, str],
) -> None:
    _leader_boundary_is_reserved(saved_identity)
    for identity in _process_group_members(process_group_id):
        identity_with_pid = _with_process_id(identity)
        # A PID/generation pair may pass through A->B->A during exec.  Replace the
        # prior tuple and append the observation so the list order records the
        # latest complete identity, rather than preserving the first command.
        identity_key = (identity_with_pid["pid"], identity_with_pid["generation"])
        saved_members[:] = [
            saved
            for saved in saved_members
            if (saved["pid"], saved["generation"]) != identity_key
        ]
        saved_members.append(identity_with_pid)


def _leader_boundary_is_reserved(saved_identity: dict[str, str]) -> str:
    leader_state = _process_field(int(saved_identity["pid"]), "stat")
    if not leader_state:
        raise OwnerLeaseError("leader process state disappeared before cleanup completed")
    if leader_state.startswith("Z"):
        return "zombie"
    current_identity = _process_identity(int(saved_identity["pid"]))
    if current_identity is not None:
        same_owned_process = all(
            current_identity[key] == saved_identity[key] for key in ("generation", "pgid")
        )
        if same_owned_process:
            # A shebang/interpreter exec can update command after Popen while
            # the unreaped PID and PGID remain ours. Refresh only that command
            # field; generation/PGID continue to be the reuse-safe boundary.
            saved_identity["command"] = current_identity["command"]
            return "live"
    leader_state = _process_field(int(saved_identity["pid"]), "stat")
    if leader_state.startswith("Z"):
        return "zombie"
    raise OwnerLeaseError("leader process identity changed before cleanup completed")


def _observe_process_exit_without_reap(process: subprocess.Popen[bytes]) -> bool | None:
    if not all(hasattr(os, name) for name in ("waitid", "P_PID", "WEXITED", "WNOHANG", "WNOWAIT")):
        return None
    try:
        result = os.waitid(
            os.P_PID,
            process.pid,
            os.WEXITED | os.WNOHANG | os.WNOWAIT,
        )
    except (ChildProcessError, OSError):
        return None
    return result is not None and result.si_pid == process.pid


def _unreaped_child_completion_state(process: subprocess.Popen[bytes]) -> str:
    """Classify a direct child without polling or reaping it."""
    observed = _observe_process_exit_without_reap(process)
    if observed is True:
        return "waitable"
    if observed is False:
        return "live"
    state = _process_field(process.pid, "stat")
    if not state:
        return "unknown"
    return "waitable" if state.startswith("Z") else "live"


def _live_group_members_for_unreaped_child(process_group_id: int) -> list[dict[str, str]]:
    """Return only live, fully identified members of a reserved child group."""
    live_members: list[dict[str, str]] = []
    for identity in _process_group_members(process_group_id):
        state = _process_field(int(identity["pid"]), "stat")
        if not state:
            raise OwnerLeaseError("unreaped child group member state was unavailable")
        if not state.startswith("Z"):
            live_members.append(identity)
    return live_members


def _wait_for_process_exit(
    process: subprocess.Popen[bytes],
    timeout_seconds: float,
    saved_members: list[dict[str, str]],
    process_group_id: int,
    saved_identity: dict[str, str],
) -> None:
    deadline = time.monotonic() + timeout_seconds
    while True:
        _merge_process_group_members(process_group_id, saved_members, saved_identity)
        observed_exit = _observe_process_exit_without_reap(process)
        if observed_exit:
            # Reserve any same-session descendants while the direct leader is
            # still waitable. Reaping is deferred until cleanup completes.
            _merge_process_group_members(process_group_id, saved_members, saved_identity)
            return
        leader_state = _leader_boundary_is_reserved(saved_identity)
        if leader_state == "zombie":
            # Darwin's bundled Python may not expose waitid.  A zombie state is
            # the portable pre-reap boundary: keep the leader reserved, refresh
            # descendants, and defer Popen.wait() until cleanup is complete.
            _merge_process_group_members(process_group_id, saved_members, saved_identity)
            return
        remaining = deadline - time.monotonic()
        if remaining <= 0.0:
            raise subprocess.TimeoutExpired(process.args, timeout_seconds)
        time.sleep(min(0.1, remaining))


def _verified_group_members(
    process_group_id: int,
    saved_members: list[dict[str, str]],
    saved_identity: dict[str, str],
) -> list[dict[str, str]]:
    current_members: list[dict[str, str]] = []
    for _attempt in range(3):
        _merge_process_group_members(process_group_id, saved_members, saved_identity)
        current_members = _process_group_members(process_group_id)
        _merge_process_group_members(process_group_id, saved_members, saved_identity)
        current_members = _process_group_members(process_group_id)
    return [
        _with_process_id(identity)
        for identity in current_members
        if not _process_is_zombie(int(identity["pid"]))
    ]


def _open_individual_pidfd(process_id: int, label: str) -> int | None:
    """Open the only permitted individual-signal capability for this platform."""
    if not sys.platform.startswith("linux"):
        if sys.platform == "darwin":
            raise OwnerLeaseError(
                f"Darwin {label} individual signal has no stable kernel handle"
            )
        raise OwnerLeaseError(f"unsupported platform for {label} individual signal")
    if not hasattr(os, "pidfd_open") or not hasattr(signal, "pidfd_send_signal"):
        raise OwnerLeaseError(f"Linux {label} pidfd signal API is unavailable")
    try:
        return os.pidfd_open(process_id, 0)
    except ProcessLookupError:
        return None
    except OSError as error:
        if _candidate_churn(process_id):
            return None
        raise OwnerLeaseError(f"{label} pidfd could not be opened") from error


def _pidfd_generation_matches(process_id: int, expected_generation: str) -> bool:
    """Require PID plus precise kernel generation before a pidfd signal."""
    expected = _validate_generation_token(expected_generation)
    current = _process_identity(process_id)
    if current is None:
        try:
            os.kill(process_id, 0)
        except ProcessLookupError:
            return False
        except PermissionError as error:
            raise OwnerLeaseError("pidfd generation could not be inspected") from error
        except OSError as error:
            raise OwnerLeaseError("pidfd generation inspection failed") from error
        raise OwnerLeaseError("pidfd generation was unavailable")
    current_generation = _validate_generation_token(current.get("generation"))
    return current_generation == expected


def _signal_saved_process(
    identity: dict[str, str],
    signum: int,
    signaled_keys: set[tuple[int, str]] | None = None,
) -> bool:
    process_id = int(identity["pid"])
    identity_key = (process_id, identity["generation"])
    if signaled_keys is not None and identity_key in signaled_keys:
        return False
    pidfd = _open_individual_pidfd(process_id, "saved child")
    if pidfd is None:
        return False
    try:
        # Saved-generation authority is deliberately narrower than the
        # strict group/lease matcher above: command and PGID may change after
        # exec/setsid, but PID reuse (different precise generation) never passes.
        if not _saved_generation_matches(process_id, identity):
            return
        if signaled_keys is not None:
            signaled_keys.add(identity_key)
        try:
            signal.pidfd_send_signal(pidfd, signum)
        except ProcessLookupError:
            return False
        except PermissionError as error:
            raise OwnerLeaseError("saved child process could not be signaled") from error
        except OSError as error:
            raise OwnerLeaseError("saved child process signal failed") from error
        current_after = _process_identity(process_id)
        _generation_after_signal_is_safe(
            process_id, identity["generation"], current_after
        )
        return True
    finally:
        if pidfd is not None:
            os.close(pidfd)


def _signal_saved_group_members(
    process_group_id: int,
    saved_members: list[dict[str, str]],
    saved_identity: dict[str, str],
    signum: int,
    signaled_keys: set[tuple[int, str]] | None = None,
) -> None:
    for identity in _verified_group_members(process_group_id, saved_members, saved_identity):
        _signal_saved_process(identity, signum, signaled_keys)


def _saved_group_is_empty(
    process_group_id: int,
    saved_members: list[dict[str, str]],
    saved_identity: dict[str, str],
) -> bool:
    return not _verified_group_members(process_group_id, saved_members, saved_identity)


def _saved_members_are_retired(
    saved_members: list[dict[str, str]],
    saved_identity: dict[str, str],
) -> bool:
    """Require every saved actor to be absent, zombie, or a new PID generation."""
    candidates: dict[tuple[int, str], dict[str, str]] = {}
    for identity in saved_members:
        candidates[(int(identity["pid"]), identity["generation"])] = identity
    candidates.setdefault(
        (int(saved_identity["pid"]), saved_identity["generation"]), saved_identity
    )
    for identity in candidates.values():
        process_id = int(identity["pid"])
        try:
            state = _process_field(process_id, "stat")
        except (OwnerLeaseError, OSError, ValueError):
            # An inspection failure is not evidence of absence.
            return False
        if not state:
            # An empty ps row is ambiguous.  It is retired only when the
            # kernel also proves the PID is absent; a live PID with an empty
            # row is unknown and therefore fail-closed.
            try:
                os.kill(process_id, 0)
            except ProcessLookupError:
                continue
            except (PermissionError, OSError):
                return False
            return False
        if state.startswith("Z"):
            continue
        try:
            current = _process_identity(process_id)
        except (OwnerLeaseError, OSError, ValueError):
            return False
        if current is None:
            # A live process whose identity cannot be reconstructed is
            # unknown, not retired.
            try:
                os.kill(process_id, 0)
            except ProcessLookupError:
                continue
            except (PermissionError, OSError):
                return False
            return False
        if current["generation"] != identity["generation"]:
            continue
        # Same-generation live actors remain owned even after setsid, command
        # transition, or FD/lease changes; never infer a signal target here.
        return False
    return True


def _freeze_lease_holders(
    lease_configuration: tuple[str, str],
) -> frozenset[tuple[int, str]]:
    """Freeze the inherited lease generation before spawning the managed child."""
    return frozenset(
        (holder.pid, holder.start)
        for holder in scan_owner_lease_holders(*lease_configuration)
    )


def _lease_holders_except_runner(
    lease_configuration: tuple[str, str],
    baseline_exclusions: frozenset[tuple[int, str]] = frozenset(),
) -> list[OwnerLeaseHolder]:
    return [
        holder
        for holder in scan_owner_lease_holders(*lease_configuration)
        if holder.pid != os.getpid()
        and (holder.pid, holder.start) not in baseline_exclusions
    ]


def _lease_holder_is_current(
    lease_configuration: tuple[str, str],
    expected_holder: OwnerLeaseHolder,
    baseline_exclusions: frozenset[tuple[int, str]] = frozenset(),
) -> bool:
    if (expected_holder.pid, expected_holder.start) in baseline_exclusions:
        return False
    _validate_lease_path(*lease_configuration)
    return any(
        holder.pid == expected_holder.pid and holder.start == expected_holder.start
        for holder in scan_owner_lease_holders(*lease_configuration)
    )


def _signal_one_lease_holder(
    lease_configuration: tuple[str, str],
    holder: OwnerLeaseHolder,
    signum: int,
    signaled_keys: set[tuple[int, str]] | None = None,
    baseline_exclusions: frozenset[tuple[int, str]] = frozenset(),
) -> bool:
    identity_key = (holder.pid, holder.start)
    if identity_key in baseline_exclusions:
        return False
    if signaled_keys is not None and identity_key in signaled_keys:
        return False
    pidfd = _open_individual_pidfd(holder.pid, "owned lease holder")
    if pidfd is None:
        return False
    try:
        if not _lease_holder_is_current(
            lease_configuration, holder, baseline_exclusions
        ):
            return False
        if not _pidfd_generation_matches(holder.pid, holder.start):
            return False
        if signaled_keys is not None:
            signaled_keys.add(identity_key)
        try:
            signal.pidfd_send_signal(pidfd, signum)
        except ProcessLookupError:
            return False
        except PermissionError as error:
            raise OwnerLeaseError("owned lease holder could not be signaled") from error
        except OSError as error:
            raise OwnerLeaseError("owned lease holder signal failed") from error
        _generation_after_signal_is_safe(holder.pid, holder.start)
        return True
    finally:
        if pidfd is not None:
            os.close(pidfd)


def _signal_lease_holders(
    lease_configuration: tuple[str, str],
    signum: int,
    signaled_keys: set[tuple[int, str]] | None = None,
    covered_group_id: int | None = None,
    coordinator: _CleanupCoordinator | None = None,
    baseline_exclusions: frozenset[tuple[int, str]] = frozenset(),
) -> list[OwnerLeaseHolder]:
    if signaled_keys is None and coordinator is not None:
        signaled_keys = coordinator.phase_process_ledger(signum)
    holders = _lease_holders_except_runner(lease_configuration, baseline_exclusions)
    first_error: OwnerLeaseError | None = None
    for holder in holders:
        if coordinator is not None and (
            holder.pid,
            holder.start,
        ) in coordinator.phase_direct_ledger(signum):
            continue
        if covered_group_id is not None:
            covered_pairs = coordinator.group_covered.get(signum, set()) if coordinator else set()
            if coordinator is not None and (holder.pid, holder.start) in covered_pairs:
                # A successful group syscall covers this exact snapshot.
                # Later PGID changes do not justify a duplicate signal in
                # the same phase.
                continue
        try:
            _signal_one_lease_holder(
                lease_configuration,
                holder,
                signum,
                signaled_keys,
                baseline_exclusions,
            )
        except OwnerLeaseError as error:
            first_error = first_error or error
    if first_error is not None:
        raise first_error
    return holders


def _secondary_holders_except_runner(
    secondary_configuration: tuple[str, str],
) -> list[OwnerLeaseHolder]:
    return [
        holder
        for holder in scan_secondary_lease_holders(*secondary_configuration)
        if holder.pid != os.getpid()
    ]


def _secondary_holder_is_current(
    secondary_configuration: tuple[str, str],
    expected_holder: OwnerLeaseHolder,
) -> bool:
    _validate_lease_path(*secondary_configuration)
    return any(
        holder.pid == expected_holder.pid and holder.start == expected_holder.start
        for holder in scan_secondary_lease_holders(*secondary_configuration)
    )


def _signal_one_secondary_holder(
    secondary_configuration: tuple[str, str],
    holder: OwnerLeaseHolder,
    signum: int,
    signaled_keys: set[tuple[int, str]] | None = None,
) -> bool:
    identity_key = (holder.pid, holder.start)
    if signaled_keys is not None and identity_key in signaled_keys:
        return False
    pidfd = _open_individual_pidfd(holder.pid, "stdio lease holder")
    if pidfd is None:
        return False
    try:
        if not _secondary_holder_is_current(secondary_configuration, holder):
            return False
        if not _pidfd_generation_matches(holder.pid, holder.start):
            return False
        if signaled_keys is not None:
            signaled_keys.add(identity_key)
        try:
            signal.pidfd_send_signal(pidfd, signum)
        except ProcessLookupError:
            return False
        except PermissionError as error:
            raise OwnerLeaseError("stdio lease holder could not be signaled") from error
        except OSError as error:
            raise OwnerLeaseError("stdio lease holder signal failed") from error
        _generation_after_signal_is_safe(holder.pid, holder.start)
        return True
    finally:
        if pidfd is not None:
            os.close(pidfd)


def _signal_secondary_holders(
    secondary_configuration: tuple[str, str],
    signum: int,
    signaled_keys: set[tuple[int, str]] | None = None,
    covered_group_id: int | None = None,
    coordinator: _CleanupCoordinator | None = None,
) -> list[OwnerLeaseHolder]:
    if signaled_keys is None and coordinator is not None:
        signaled_keys = coordinator.phase_process_ledger(signum)
    holders = _secondary_holders_except_runner(secondary_configuration)
    first_error: OwnerLeaseError | None = None
    for holder in holders:
        if coordinator is not None and (
            holder.pid,
            holder.start,
        ) in coordinator.phase_direct_ledger(signum):
            continue
        if covered_group_id is not None:
            covered_pairs = coordinator.group_covered.get(signum, set()) if coordinator else set()
            if coordinator is not None and (holder.pid, holder.start) in covered_pairs:
                continue
        try:
            _signal_one_secondary_holder(secondary_configuration, holder, signum, signaled_keys)
        except OwnerLeaseError as error:
            first_error = first_error or error
    if first_error is not None:
        raise first_error
    return holders


def _wait_for_secondary_exit(
    secondary_configuration: tuple[str, str],
    timeout_seconds: float,
) -> bool:
    deadline = time.monotonic() + timeout_seconds
    while True:
        if not _secondary_holders_except_runner(secondary_configuration):
            return True
        remaining = deadline - time.monotonic()
        if remaining <= 0.0:
            return False
        time.sleep(min(0.1, remaining))


def _wait_for_lease_exit(
    lease_configuration: tuple[str, str],
    timeout_seconds: float,
    baseline_exclusions: frozenset[tuple[int, str]] = frozenset(),
) -> bool:
    deadline = time.monotonic() + timeout_seconds
    while True:
        if not _lease_holders_except_runner(lease_configuration, baseline_exclusions):
            return True
        remaining = deadline - time.monotonic()
        if remaining <= 0.0:
            return False
        time.sleep(min(0.02, remaining))


def _wait_for_group_exit(
    process_group_id: int,
    saved_members: list[dict[str, str]],
    saved_identity: dict[str, str],
    timeout_seconds: float,
) -> bool:
    deadline = time.monotonic() + timeout_seconds
    while True:
        if _saved_members_are_retired(saved_members, saved_identity) and _saved_group_is_empty(
            process_group_id, saved_members, saved_identity
        ):
            return True
        remaining = deadline - time.monotonic()
        if remaining <= 0.0:
            return False
        time.sleep(min(0.02, remaining))


def _signal_verified_group_once(
    process_group_id: int,
    saved_members: list[dict[str, str]],
    saved_identity: dict[str, str],
    signum: int,
    coordinator: _CleanupCoordinator | None = None,
) -> bool:
    """Signal one verified session group at most once for each phase."""
    ledger = coordinator.phase_group_ledger(signum) if coordinator is not None else set()

    def mark_unverified() -> None:
        # The phase attempt remains occupied even when the syscall did not
        # prove delivery.  Only a successful syscall may create coverage.
        ledger.add(process_group_id)
        if coordinator is not None:
            coordinator.group_covered.pop(signum, None)
            coordinator.group_unverified.setdefault(signum, set()).add(process_group_id)

    def signal_exact_fallback(members: list[dict[str, str]]) -> OwnerLeaseError | None:
        # The same PID/generation can legitimately appear more than once across an
        # exec transition.  Keep the newest complete record instead of
        # letting an older saved candidate suppress it.  The authority order
        # is current verified members > latest saved member > saved leader.
        candidates_by_key: dict[tuple[int, str], dict[str, str]] = {}
        for identity in saved_members:
            candidates_by_key[(int(identity["pid"]), identity["generation"])] = identity
        candidates_by_key.setdefault(
            (int(saved_identity["pid"]), saved_identity["generation"]), saved_identity
        )
        for identity in members:
            candidates_by_key[(int(identity["pid"]), identity["generation"])] = identity
        candidates = list(candidates_by_key.values())
        first_error: OwnerLeaseError | None = None
        for identity in candidates:
            try:
                signal_ledger = None
                if coordinator is not None:
                    signal_ledger = (
                        coordinator.phase_direct_ledger(signum)
                        if int(identity["pid"]) == int(saved_identity["pid"])
                        else coordinator.phase_process_ledger(signum)
                    )
                _signal_saved_process(identity, signum, signal_ledger)
            except OwnerLeaseError as error:
                first_error = first_error or error
        if first_error is not None and coordinator is not None:
            # Keep an individual fallback failure distinct from the tolerated
            # group syscall/verification failure; a final zero scan cannot
            # turn an unverified exact signal into success.
            coordinator.fallback_failures.add(signum)
        return first_error

    if process_group_id in ledger:
        return not (
            coordinator is not None
            and process_group_id in coordinator.group_unverified.get(signum, set())
        )

    verified_members: list[dict[str, str]] = []
    try:
        if sys.platform == "darwin" and int(saved_identity["pid"]) != process_group_id:
            raise OwnerLeaseError(
                "Darwin group signal requires the reserved leader PID to equal PGID"
            )
        boundary = _leader_boundary_is_reserved(saved_identity)
        if boundary == "live":
            current = _process_identity(int(saved_identity["pid"]))
            if current is None or current["generation"] != saved_identity["generation"] or current["pgid"] != str(process_group_id):
                raise OwnerLeaseError("saved group leader identity changed before signal")
        verified_members = _verified_group_members(process_group_id, saved_members, saved_identity)
    except (OwnerLeaseError, PermissionError, OSError) as error:
        mark_unverified()
        # A failed verification has no current-members authority.  The
        # fallback builder still receives saved_members in observation order
        # (with the saved leader as the lowest-priority seed), so the latest
        # merged saved generation is not replaced by a stale leader.
        fallback_error = signal_exact_fallback(verified_members)
        if fallback_error is not None:
            raise fallback_error
        if isinstance(error, OwnerLeaseError):
            raise
        raise OwnerLeaseError("saved process group could not be verified") from error
    verified_pairs = {
        (int(identity["pid"]), identity["generation"]) for identity in verified_members
    }
    if not verified_members:
        return True

    # Register immediately before the final syscall.  A syscall error is a
    # cleanup failure and the ledger remains occupied so a later exception or
    # finally path cannot retry the same phase against a reused group.
    ledger.add(process_group_id)
    try:
        os.killpg(process_group_id, signum)
    except ProcessLookupError:
        # The snapshot was not covered.  Re-enter through exact saved
        # identities so a holder that moved out of the group is not skipped.
        # Keep the phase attempt ledger: a normal cleanup followed by
        # emergency cleanup must not retry the same group syscall against a
        # reused numeric PGID.  Only successful coverage is discarded.
        mark_unverified()
        fallback_error = signal_exact_fallback(verified_members)
        if fallback_error is not None:
            raise fallback_error
        raise OwnerLeaseError("saved process group signal reached no group")
    except PermissionError as error:
        mark_unverified()
        fallback_error = signal_exact_fallback(verified_members)
        if fallback_error is not None:
            raise fallback_error
        raise OwnerLeaseError("saved process group could not be signaled") from error
    except OSError as error:
        mark_unverified()
        fallback_error = signal_exact_fallback(verified_members)
        if fallback_error is not None:
            raise fallback_error
        raise OwnerLeaseError("saved process group signal failed") from error
    if coordinator is not None:
        # Coverage is a proof of a successful group syscall, never merely a
        # pre-syscall observation.
        coordinator.group_covered[signum] = verified_pairs
    try:
        for identity in verified_members:
            _generation_after_signal_is_safe(
                int(identity["pid"]), identity["generation"]
            )
    except OwnerLeaseError:
        if coordinator is not None:
            coordinator.group_covered.pop(signum, None)
            coordinator.group_unverified.setdefault(signum, set()).add(process_group_id)
        raise
    return True


def terminate_process_group(
    process: subprocess.Popen[bytes],
    grace_seconds: float,
    saved_identity: dict[str, str],
    lease_configuration: tuple[str, str] | None,
    saved_members: list[dict[str, str]],
    secondary_configuration: tuple[str, str] | None,
    coordinator: _CleanupCoordinator | None = None,
    baseline_exclusions: frozenset[tuple[int, str]] = frozenset(),
) -> bool:
    """Terminate only saved session members and independently verified run leases."""
    if coordinator is not None and coordinator.last_cleanup_result is not None:
        return coordinator.last_cleanup_result
    process_group_id = int(saved_identity["pgid"])
    lease_holders = (
        _lease_holders_except_runner(lease_configuration, baseline_exclusions)
        if lease_configuration
        else []
    )
    secondary_holders = (
        _secondary_holders_except_runner(secondary_configuration)
        if secondary_configuration
        else []
    )
    try:
        group_empty = _saved_members_are_retired(
            saved_members, saved_identity
        ) and _saved_group_is_empty(process_group_id, saved_members, saved_identity)
    except (OwnerLeaseError, OSError):
        # An initial group observation failure is unverified, not proof that
        # the saved group disappeared.  Continue through exact TERM/KILL
        # fallbacks instead of abandoning cleanup before TERM.
        group_empty = False
    if group_empty and not lease_holders and not secondary_holders:
        if coordinator is not None:
            coordinator.last_cleanup_result = True
        return True
    term_signaled_keys = (
        coordinator.phase_process_ledger(signal.SIGTERM)
        if coordinator is not None
        else set()
    )
    if coordinator is not None:
        coordinator.phase = "term"
    try:
        _signal_verified_group_once(
            process_group_id, saved_members, saved_identity, signal.SIGTERM, coordinator
        )
    except (OwnerLeaseError, OSError):
        # Continue to the exact lease/stdio fallbacks before returning the
        # normalized group observation failure to the coordinator.  An exact
        # fallback failure is sticky in coordinator.fallback_failures.
        pass
    term_fallback_error: OwnerLeaseError | None = None
    if lease_configuration is not None:
        try:
            _signal_lease_holders(
                lease_configuration,
                signal.SIGTERM,
                term_signaled_keys,
                covered_group_id=process_group_id,
                coordinator=coordinator,
                baseline_exclusions=baseline_exclusions,
            )
        except OwnerLeaseError as error:
            term_fallback_error = error
    if secondary_configuration is not None:
        try:
            _signal_secondary_holders(
                secondary_configuration,
                signal.SIGTERM,
                term_signaled_keys,
                covered_group_id=process_group_id,
                coordinator=coordinator,
            )
        except OwnerLeaseError as error:
            term_fallback_error = term_fallback_error or error
    # A group syscall/verification failure is not by itself terminal: the
    # exact saved/direct/lease/stdio fallbacks must still reach the KILL phase.
    # Fallback identity errors remain sticky and are evaluated only after the
    # final scan, so TERM cannot short-circuit KILL.
    if coordinator is not None:
        coordinator.phase = "grace"
    try:
        grace_complete = (
            _wait_for_group_exit(process_group_id, saved_members, saved_identity, grace_seconds)
            and (
                lease_configuration is None
                or _wait_for_lease_exit(
                    lease_configuration, grace_seconds, baseline_exclusions
                )
            )
            and (secondary_configuration is None or _wait_for_secondary_exit(secondary_configuration, grace_seconds))
        )
    except (OwnerLeaseError, OSError):
        grace_complete = False
    grace_clean = grace_complete and not term_fallback_error
    if coordinator is not None and coordinator.fallback_failures.intersection({signal.SIGTERM}):
        grace_clean = False
    if grace_clean:
        if coordinator is not None:
            coordinator.last_cleanup_result = True
        return True
    kill_signaled_keys = (
        coordinator.phase_process_ledger(signal.SIGKILL)
        if coordinator is not None
        else set()
    )
    if coordinator is not None:
        coordinator.phase = "kill"
    try:
        _signal_verified_group_once(
            process_group_id, saved_members, saved_identity, signal.SIGKILL, coordinator
        )
    except (OwnerLeaseError, OSError):
        pass
    kill_fallback_error: OwnerLeaseError | None = None
    if lease_configuration is not None:
        try:
            _signal_lease_holders(
                lease_configuration,
                signal.SIGKILL,
                kill_signaled_keys,
                covered_group_id=process_group_id,
                coordinator=coordinator,
                baseline_exclusions=baseline_exclusions,
            )
        except OwnerLeaseError as error:
            kill_fallback_error = error
    if secondary_configuration is not None:
        try:
            _signal_secondary_holders(
                secondary_configuration,
                signal.SIGKILL,
                kill_signaled_keys,
                covered_group_id=process_group_id,
                coordinator=coordinator,
            )
        except OwnerLeaseError as error:
            kill_fallback_error = kill_fallback_error or error
    # As above, group failure is tolerated only when the final exact scan is
    # complete.  Individual fallback failure remains fail-closed below.
    if coordinator is not None:
        coordinator.phase = "wait"
    try:
        result = (
            _wait_for_group_exit(process_group_id, saved_members, saved_identity, grace_seconds)
            and (
                lease_configuration is None
                or _wait_for_lease_exit(
                    lease_configuration, grace_seconds, baseline_exclusions
                )
            )
            and (secondary_configuration is None or _wait_for_secondary_exit(secondary_configuration, grace_seconds))
        )
    except (OwnerLeaseError, OSError):
        # A final scan failure is not an empty result; keep the coordinator in
        # the failed state and let the caller preserve the ownership record.
        result = False
    # A transient group syscall failure is covered by successful exact
    # fallbacks and a clean final scan.  Unknown/failed individual fallback
    # inspection is never hidden by that scan.
    if result and (
        term_fallback_error is not None
        or kill_fallback_error is not None
        or (
            coordinator is not None
            and {signal.SIGTERM, signal.SIGKILL} & coordinator.fallback_failures
        )
    ):
        result = False
    if coordinator is not None:
        coordinator.last_cleanup_result = result
    return result


def _owned_pgid_has_live_members(process_group_id: int) -> bool:
    try:
        output = subprocess.check_output(
            ["ps", "-axo", "pid=,pgid=,stat="],
            text=True,
            stderr=subprocess.DEVNULL,
        )
    except (OSError, subprocess.SubprocessError) as error:
        raise OwnerLeaseError("reserved child process group could not be inspected") from error
    for line in output.splitlines():
        fields = line.split()
        if len(fields) != 3:
            continue
        try:
            _process_id, current_group = int(fields[0]), int(fields[1])
        except ValueError:
            continue
        if current_group == process_group_id and not fields[2].startswith("Z"):
            return True
    return False


def _signal_reserved_group_once(
    process_group_id: int,
    signum: int,
    coordinator: _CleanupCoordinator | None = None,
) -> bool:
    """Use the unreaped Popen PID=PGID boundary for emergency cleanup."""
    ledger = coordinator.phase_group_ledger(signum) if coordinator is not None else set()
    if process_group_id in ledger:
        return not (
            coordinator is not None
            and process_group_id in coordinator.group_unverified.get(signum, set())
        )

    def mark_unverified() -> None:
        ledger.add(process_group_id)
        if coordinator is not None:
            coordinator.group_covered.pop(signum, None)
            coordinator.group_unverified.setdefault(signum, set()).add(process_group_id)

    darwin_leader_generation: str | None = None
    if sys.platform == "darwin":
        # This numeric PGID is usable only because the unreaped Popen leader
        # itself is the PID=PGID reservation.  Individual Darwin PID signals
        # are forbidden; a failed generation census remains rc125.
        try:
            darwin_leader_generation = _precise_generation_token(process_group_id)
        except OwnerLeaseError as error:
            mark_unverified()
            raise OwnerLeaseError(
                "Darwin reserved group leader generation was unavailable"
            ) from error

    current_group: int | None
    try:
        current_group = os.getpgid(process_group_id)
    except ProcessLookupError:
        # Darwin can hide an unreaped zombie leader from getpgid while the
        # Popen-owned numeric PID=PGID still has live descendants.  Keep the
        # capability and attempt killpg below.
        current_group = None
    except PermissionError as error:
        mark_unverified()
        raise OwnerLeaseError("reserved child process group identity was unavailable") from error
    except OSError as error:
        mark_unverified()
        raise OwnerLeaseError("reserved child process group identity inspection failed") from error
    if current_group is not None and current_group != process_group_id:
        mark_unverified()
        raise OwnerLeaseError("reserved child PID/PGID boundary changed")
    verified_pairs: set[tuple[int, str]] | None = None
    verified_members: list[dict[str, str]] = []
    if coordinator is not None or sys.platform == "darwin":
        try:
            verified_members = _process_group_members(process_group_id)
            verified_pairs = {
                (int(identity["pid"]), identity["generation"])
                for identity in verified_members
            }
        except (OwnerLeaseError, PermissionError, OSError):
            # An unverified phase is linearized without a group syscall.  The
            # unreaped direct child capability and exact lease/stdio holders
            # remain eligible for one individual signal each.
            mark_unverified()
            return False
    ledger.add(process_group_id)
    try:
        os.killpg(process_group_id, signum)
    except ProcessLookupError:
        # Keep the phase attempt ledger: an emergency/finally re-entry must
        # not retry the same numeric PGID after an ESRCH result.  Only the
        # successful group coverage below is discarded.
        if coordinator is not None:
            coordinator.group_covered.pop(signum, None)
            coordinator.group_unverified.setdefault(signum, set()).add(process_group_id)
        return False
    except PermissionError as error:
        mark_unverified()
        raise OwnerLeaseError("reserved child process group could not be signaled") from error
    except OSError as error:
        mark_unverified()
        raise OwnerLeaseError("reserved child process group signal failed") from error
    if coordinator is not None:
        coordinator.group_unverified.get(signum, set()).discard(process_group_id)
        coordinator.group_covered[signum] = verified_pairs or set()
    if sys.platform == "darwin":
        if darwin_leader_generation is None:
            if coordinator is not None:
                coordinator.group_covered.pop(signum, None)
                coordinator.group_unverified.setdefault(signum, set()).add(process_group_id)
            raise OwnerLeaseError("Darwin reserved group generation was not retained")
        try:
            _generation_after_signal_is_safe(process_group_id, darwin_leader_generation)
            for identity in verified_members:
                _generation_after_signal_is_safe(
                    int(identity["pid"]), identity["generation"]
                )
        except OwnerLeaseError:
            if coordinator is not None:
                coordinator.group_covered.pop(signum, None)
                coordinator.group_unverified.setdefault(signum, set()).add(process_group_id)
            raise
    return True


def _signal_unreaped_child_once(
    process: subprocess.Popen[bytes],
    signum: int,
    coordinator: _CleanupCoordinator | None = None,
) -> bool:
    """Signal the unreaped direct child capability once per phase."""
    pid = process.pid
    try:
        state = _process_field(pid, "stat")
    except OSError as error:
        raise OwnerLeaseError("unreaped direct child state inspection failed") from error
    if not state:
        raise OwnerLeaseError("unreaped direct child state was unavailable")
    if state.startswith("Z"):
        return False
    try:
        generation = _precise_generation_token(pid)
    except OwnerLeaseError as error:
        raise OwnerLeaseError("unreaped direct child generation inspection failed") from error
    pidfd = _open_individual_pidfd(pid, "unreaped direct child")
    if pidfd is None:
        return False
    identity_key = (pid, generation)
    ledger = coordinator.phase_direct_ledger(signum) if coordinator is not None else set()
    if identity_key in ledger:
        os.close(pidfd)
        return False
    ledger.add(identity_key)
    try:
        signal.pidfd_send_signal(pidfd, signum)
        _generation_after_signal_is_safe(pid, generation)
        return True
    except ProcessLookupError:
        return False
    except PermissionError as error:
        raise OwnerLeaseError("unreaped direct child could not be signaled") from error
    except OSError as error:
        raise OwnerLeaseError("unreaped direct child signal failed") from error
    finally:
        os.close(pidfd)


def _emergency_cleanup_reserved_child(
    process: subprocess.Popen[bytes],
    grace_seconds: float,
    lease_configuration: tuple[str, str] | None,
    secondary_configuration: tuple[str, str] | None,
    coordinator: _CleanupCoordinator | None = None,
    reap_callback: Callable[[], int] | None = None,
    baseline_exclusions: frozenset[tuple[int, str]] = frozenset(),
) -> bool:
    """Recover a Popen child when identity reservation itself failed.

    The direct child is still unreaped, so its PID is an ownership capability.
    start_new_session=True additionally reserves PID=PGID; that unreaped
    numeric boundary remains valid even when Darwin hides a zombie from ps.
    Detached members remain restricted to the verified lease and stdio scans.
    """
    if coordinator is not None:
        if coordinator.completed:
            return coordinator.result
        if coordinator.last_cleanup_result is not None:
            return coordinator.last_cleanup_result
    process_group_id = process.pid

    def reap() -> int:
        if reap_callback is not None:
            return reap_callback()
        return process.wait()

    scanner_error = False
    emergency_fallback_failures: set[int] = set()

    def mark_emergency_fallback_failure(signum: int) -> None:
        emergency_fallback_failures.add(signum)
        if coordinator is not None:
            coordinator.emergency_fallback_failures.add(signum)

    term_group_signaled = False
    try:
        term_group_signaled = _signal_reserved_group_once(
            process_group_id, signal.SIGTERM, coordinator
        )
    except OwnerLeaseError:
        scanner_error = True
    if not term_group_signaled:
        scanner_error = True
        try:
            _signal_unreaped_child_once(process, signal.SIGTERM, coordinator)
        except OwnerLeaseError:
            mark_emergency_fallback_failure(signal.SIGTERM)
            scanner_error = True
    if lease_configuration is not None:
        try:
            _signal_lease_holders(
                lease_configuration,
                signal.SIGTERM,
                coordinator=coordinator,
                covered_group_id=process_group_id,
                baseline_exclusions=baseline_exclusions,
            )
        except OwnerLeaseError:
            mark_emergency_fallback_failure(signal.SIGTERM)
            scanner_error = True
    if secondary_configuration is not None:
        try:
            _signal_secondary_holders(
                secondary_configuration,
                signal.SIGTERM,
                coordinator=coordinator,
                covered_group_id=process_group_id,
            )
        except OwnerLeaseError:
            mark_emergency_fallback_failure(signal.SIGTERM)
            scanner_error = True

    deadline = time.monotonic() + grace_seconds
    while not scanner_error:
        try:
            group_empty = not _owned_pgid_has_live_members(process_group_id)
            lease_empty = (
                lease_configuration is None
                or not _lease_holders_except_runner(
                    lease_configuration, baseline_exclusions
                )
            )
            secondary_empty = (
                secondary_configuration is None
                or not _secondary_holders_except_runner(secondary_configuration)
            )
        except (OwnerLeaseError, PermissionError, OSError):
            scanner_error = True
            break
        if group_empty and lease_empty and secondary_empty:
            reap()
            return not emergency_fallback_failures
        remaining = deadline - time.monotonic()
        if remaining <= 0.0:
            break
        time.sleep(min(0.02, remaining))

    kill_group_signaled = False
    try:
        # The unreaped Popen child keeps this numeric PGID owned for KILL too.
        kill_group_signaled = _signal_reserved_group_once(
            process_group_id, signal.SIGKILL, coordinator
        )
    except OwnerLeaseError:
        scanner_error = True
    if not kill_group_signaled:
        scanner_error = True
        try:
            _signal_unreaped_child_once(process, signal.SIGKILL, coordinator)
        except OwnerLeaseError:
            mark_emergency_fallback_failure(signal.SIGKILL)
            scanner_error = True
    if lease_configuration is not None:
        try:
            _signal_lease_holders(
                lease_configuration,
                signal.SIGKILL,
                coordinator=coordinator,
                covered_group_id=process_group_id,
                baseline_exclusions=baseline_exclusions,
            )
        except OwnerLeaseError:
            mark_emergency_fallback_failure(signal.SIGKILL)
            scanner_error = True
    if secondary_configuration is not None:
        try:
            _signal_secondary_holders(
                secondary_configuration,
                signal.SIGKILL,
                coordinator=coordinator,
                covered_group_id=process_group_id,
            )
        except OwnerLeaseError:
            mark_emergency_fallback_failure(signal.SIGKILL)
            scanner_error = True

    deadline = time.monotonic() + grace_seconds
    while True:
        try:
            group_empty = not _owned_pgid_has_live_members(process_group_id)
            lease_empty = (
                lease_configuration is None
                or not _lease_holders_except_runner(
                    lease_configuration, baseline_exclusions
                )
            )
            secondary_empty = (
                secondary_configuration is None
                or not _secondary_holders_except_runner(secondary_configuration)
            )
        except (OwnerLeaseError, PermissionError, OSError):
            scanner_error = True
            group_empty = False
            lease_empty = False
            secondary_empty = False
        if group_empty and lease_empty and secondary_empty:
            reap()
            # The final post-KILL scan is the authoritative completion
            # boundary.  A transient TERM-phase inspection failure must not
            # turn a fully reaped, survivor-free child into a false cleanup
            # failure; the caller still preserves the reservation-error rc.
            return not emergency_fallback_failures
        remaining = deadline - time.monotonic()
        if remaining <= 0.0:
            break
        time.sleep(min(0.02, remaining))
    # Do not introduce an unbounded wait after an unverifiable cleanup.  The
    # caller retains the coordinator failure and state for an owner-side retry.
    return False


def _open_log(log_path: Path):
    if not log_path.is_absolute():
        raise ValueError(f"log path must be absolute: {log_path}")
    if not log_path.parent.is_dir():
        raise ValueError(f"log parent must already exist: {log_path.parent}")
    if log_path.is_symlink():
        raise ValueError(f"log path must not be a symlink: {log_path}")
    flags = os.O_WRONLY | os.O_CREAT | os.O_TRUNC
    if hasattr(os, "O_NOFOLLOW"):
        flags |= os.O_NOFOLLOW
    descriptor = os.open(log_path, flags, 0o600)
    return os.fdopen(descriptor, "wb", buffering=0)


def _secondary_log_configuration(log_path: Path, log_file) -> tuple[str, str]:
    try:
        file_stat = os.fstat(log_file.fileno())
        canonical_path = os.path.realpath(log_path)
        path_stat = os.stat(canonical_path, follow_symlinks=False)
    except OSError as error:
        raise OwnerLeaseError("stdio lease log identity was unavailable") from error
    if (
        file_stat.st_uid != os.getuid()
        or not stat.S_ISREG(file_stat.st_mode)
        or (file_stat.st_dev, file_stat.st_ino) != (path_stat.st_dev, path_stat.st_ino)
    ):
        raise OwnerLeaseError("stdio lease log owner/type/identity is invalid")
    identity = f"{file_stat.st_dev}:{file_stat.st_ino}"
    _validate_lease_path(canonical_path, identity)
    return canonical_path, identity


def _append_diagnostic(log_file, message: str) -> None:
    log_file.write(f"\nexport_command_runner: {message}\n".encode("utf-8"))


def replay_log(log_path: Path) -> None:
    """Replay binary command output without allowing invalid UTF-8 to crash the runner."""
    output = log_path.read_bytes().decode("utf-8", errors="replace")
    sys.stdout.write(output)
    sys.stdout.flush()


def publish_handoff_record(
    record_path: Path,
    process: subprocess.Popen[bytes],
    saved_identity: dict[str, str] | None = None,
) -> None:
    """Publish the child session identity before the first wait boundary."""

    if (
        not record_path.is_absolute()
        or record_path.name != "handoff.json"
        or record_path.is_symlink()
        or not record_path.parent.is_dir()
    ):
        raise ValueError(f"handoff record path is not a local regular-file target: {record_path}")
    parent = record_path.parent.resolve(strict=True)
    if parent != record_path.parent or parent.parent != Path("/private/tmp") or not parent.name.startswith("tsuri_title_"):
        raise ValueError(f"handoff record parent contains a symlink: {record_path.parent}")
    if os.stat(parent, follow_symlinks=False).st_uid != os.getuid():
        raise ValueError(f"handoff record parent is not owned: {parent}")
    if saved_identity is not None:
        process_group_id = int(saved_identity["pgid"])
        start_identity = saved_identity["start"]
        command_identity = saved_identity["command"]
        generation_identity = _validate_generation_token(saved_identity["generation"])
    else:
        try:
            process_group_id = os.getpgid(process.pid)
        except OSError as error:
            raise ValueError("handoff child process group was unavailable") from error
        try:
            start_identity = subprocess.check_output(
                ["ps", "-o", "lstart=", "-p", str(process.pid)],
                text=True,
                stderr=subprocess.DEVNULL,
            ).strip()
            command_identity = subprocess.check_output(
                ["ps", "-o", "command=", "-p", str(process.pid)],
                text=True,
                stderr=subprocess.DEVNULL,
            ).strip()
        except (OSError, subprocess.CalledProcessError) as error:
            raise ValueError("handoff child process identity was unavailable") from error
        try:
            generation_identity = _validate_generation_token(
                _precise_generation_token(process.pid)
            )
        except OwnerLeaseError as error:
            raise ValueError("handoff child process generation was unavailable") from error
    if not start_identity or not command_identity or not generation_identity:
        raise ValueError("handoff child process identity was empty")
    # ``start`` is retained for human diagnostics only.  Precise ``generation``
    # is the ownership authority used for reuse-safe handoff validation.
    payload = {
        "pid": process.pid,
        "pgid": process_group_id,
        "ppid": os.getpid(),
        "start": start_identity,
        "generation": generation_identity,
        "command": command_identity,
    }
    lease_configuration = _owner_lease_configuration()
    if lease_configuration is not None:
        payload["lease"] = lease_configuration[0]
        payload["lease_id"] = lease_configuration[1]
    temporary = record_path.with_name(f".handoff.{os.getpid()}.{secrets.token_hex(8)}.tmp")
    flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL
    if hasattr(os, "O_NOFOLLOW"):
        flags |= os.O_NOFOLLOW
    try:
        descriptor = os.open(temporary, flags, 0o600)
        try:
            os.write(descriptor, (json.dumps(payload, sort_keys=True) + "\n").encode("utf-8"))
            os.fsync(descriptor)
        finally:
            os.close(descriptor)
        if record_path.exists() or record_path.is_symlink():
            raise ValueError(f"handoff record already exists: {record_path}")
        os.link(temporary, record_path, follow_symlinks=False)
    finally:
        try:
            temporary.unlink()
        except FileNotFoundError:
            pass


def run_command(
    command: list[str],
    timeout_seconds: float,
    grace_seconds: float,
    log_path: Path,
    echo: bool,
    survivor_exit_policy: str = DEFAULT_SURVIVOR_EXIT_POLICY,
) -> int:
    survivor_exit_policy = validate_survivor_exit_policy(survivor_exit_policy)
    if not command:
        raise ValueError("command must not be empty")

    # The handoff record belongs to this runner generation only.  Keep the
    # captured value for our single publish, but do not let a managed child
    # (and a nested runner it starts) republish the same record.
    handoff_record = os.environ.get(HANDOFF_RECORD_ENV)
    child_environment = os.environ.copy()
    child_environment.pop(HANDOFF_RECORD_ENV, None)
    lease_configuration = _owner_lease_configuration()
    owner_lease_fd = open_owner_lease()
    # The inherited lease generation belongs to an ancestor runner.  Freeze
    # exact (pid,generation) keys before Popen; display ``start`` is not an
    # authority and a later PID reuse has a different precise token.
    baseline_lease_holders = (
        _freeze_lease_holders(lease_configuration)
        if lease_configuration is not None
        else frozenset()
    )
    process: subprocess.Popen[bytes] | None = None
    saved_identity: dict[str, str] | None = None
    saved_members: list[dict[str, str]] = []
    secondary_configuration: tuple[str, str] | None = None
    previous_handlers: dict[int, signal.Handlers] = {}
    process_reaped = False
    reservation_error: ProcessIdentityReservationError | None = None
    reservation_mask: set[int] | None = None
    reservation_mask_active = False
    return_code = PROCESS_GROUP_CLEANUP_EXIT_CODE
    coordinator = _CleanupCoordinator()

    def reap_process(mark_complete: bool = False) -> int:
        nonlocal process_reaped
        if process is None:
            raise ChildProcessError("managed process was not spawned")
        if process_reaped:
            return process.returncode if process.returncode is not None else 0
        if coordinator.wait_started:
            if process.returncode is not None:
                process_reaped = True
                coordinator.complete_wait(process.returncode)
                if mark_complete:
                    coordinator.finish(True)
                return process.returncode
            raise ChildProcessError("managed child wait cannot be retried")
        previous_mask = signal.pthread_sigmask(signal.SIG_BLOCK, HANDLED_SIGNALS)
        try:
            try:
                result = coordinator.wait_once(process.wait)
            except BaseException:
                # A signal may be delivered at the boundary even though the
                # underlying waitpid already completed.  Record that reap
                # before restoring the mask; never invoke wait a second time.
                if process.returncode is None:
                    raise
                result = process.returncode
                coordinator.complete_wait(result)
            process_reaped = True
            if mark_complete:
                # Normal completion is linearized while HANDLED_SIGNALS are
                # still blocked.  A pending signal released below observes a
                # completed coordinator and cannot trigger a second cleanup
                # or wait against the reaped PID.
                coordinator.finish(True)
            return result
        finally:
            # wait_result/process_reaped/coordinator wait state are complete
            # before pending HANDLED_SIGNALS are released.
            signal.pthread_sigmask(signal.SIG_SETMASK, previous_mask)

    def restore_reservation_mask() -> None:
        nonlocal reservation_mask, reservation_mask_active
        if not reservation_mask_active:
            return
        if reservation_mask is None:
            raise RuntimeError("reservation signal mask was not saved")
        saved_mask = reservation_mask
        reservation_mask = None
        reservation_mask_active = False
        signal.pthread_sigmask(signal.SIG_SETMASK, saved_mask)

    def reap_completed_unreserved_child() -> tuple[bool, str, int | None]:
        """Reap an identity-less child only after a complete no-survivor scan."""
        try:
            if process is None:
                return False, "child-not-spawned", None
            completion_state = _unreaped_child_completion_state(process)
            if completion_state != "waitable":
                return False, f"child-{completion_state}", None
            live_group_members = _live_group_members_for_unreaped_child(process.pid)
            lease_holders = (
                _lease_holders_except_runner(
                    lease_configuration, baseline_lease_holders
                )
                if lease_configuration is not None
                else []
            )
            secondary_holders = (
                _secondary_holders_except_runner(secondary_configuration)
                if secondary_configuration is not None
                else []
            )
            if live_group_members:
                return False, "live-group-survivor", None
            if lease_holders:
                return False, "lease-survivor", None
            if secondary_holders:
                return False, "stdio-survivor", None
            if _unreaped_child_completion_state(process) != "waitable":
                return False, "completion-state-changed", None
        except CommandInterrupted:
            return False, "interrupt-pending", None
        except OwnerLeaseError:
            return False, "fresh-scan-error", None
        coordinator.phase = "wait"
        try:
            result = reap_process(mark_complete=True)
        except CommandInterrupted:
            if not process_reaped or not coordinator.wait_completed:
                raise
            return True, "completion-short-lived", coordinator.wait_result
        if not coordinator.completed:
            coordinator.finish(True)
        return True, "completion-short-lived", result

    def set_cleanup_signal_policy() -> None:
        for signum in HANDLED_SIGNALS:
            signal.signal(signum, signal.SIG_IGN)

    def all_owned_members_are_absent(leader_reaped: bool = False) -> bool:
        """Require an exact final absence scan before declaring cleanup safe."""
        try:
            if saved_identity is not None:
                if not _saved_members_are_retired(saved_members, saved_identity):
                    return False
                # The normal path scans the reserved PGID before reaping the
                # direct leader.  Emergency recovery has already completed
                # its authoritative pre-reap scan by the time this callback is
                # reached; asking _saved_group_is_empty() after reap would
                # mistake the intentionally absent leader for an unknown
                # identity and reject a verified cleanup.
                if not leader_reaped and not _saved_group_is_empty(
                    int(saved_identity["pgid"]), saved_members, saved_identity
                ):
                    return False
            if lease_configuration is not None and _lease_holders_except_runner(
                lease_configuration, baseline_lease_holders
            ):
                return False
            if secondary_configuration is not None and _secondary_holders_except_runner(
                secondary_configuration
            ):
                return False
        except (OwnerLeaseError, OSError, ValueError):
            return False
        return True

    def coordinated_cleanup() -> bool:
        """Run normal or reservation emergency cleanup exactly once."""
        nonlocal return_code
        if coordinator.completed:
            return coordinator.result
        if process is None:
            coordinator.finish(True)
            return coordinator.result

        owner = "normal" if saved_identity is not None else "emergency"
        if not coordinator.begin(owner):
            return coordinator.result
        cleanup_succeeded = False
        try:
            if saved_identity is not None:
                try:
                    cleanup_succeeded = terminate_process_group(
                        process,
                        grace_seconds,
                        saved_identity,
                        lease_configuration,
                        saved_members,
                        secondary_configuration,
                        coordinator=coordinator,
                        baseline_exclusions=baseline_lease_holders,
                    )
                except OwnerLeaseError:
                    cleanup_succeeded = False
                    coordinator.sticky_failure = True
                else:
                    # A false normal result means an exact actor or final
                    # inspection was not proven retired.  Emergency cleanup
                    # may continue the bounded recovery, but may not erase
                    # this failure from the coordinator's result.
                    if not cleanup_succeeded:
                        coordinator.sticky_failure = True

            if not cleanup_succeeded and not process_reaped:
                if not coordinator.emergency_invocations:
                    coordinator.begin_emergency_fallback()
                # A failed normal phase may still use the same coordinator's
                # emergency owner; a successful phase is immutable and is
                # never re-entered by finally/emergency callers.
                coordinator.last_cleanup_result = None
                coordinator.phase = "term"
                try:
                    cleanup_succeeded = _emergency_cleanup_reserved_child(
                        process,
                        grace_seconds,
                        lease_configuration,
                        secondary_configuration,
                        coordinator=coordinator,
                        reap_callback=reap_process,
                        baseline_exclusions=baseline_lease_holders,
                    )
                except (OwnerLeaseError, ChildProcessError):
                    cleanup_succeeded = False

                if cleanup_succeeded and saved_identity is not None:
                    try:
                        cleanup_succeeded = _saved_members_are_retired(
                            saved_members, saved_identity
                        )
                    except (OwnerLeaseError, OSError, ValueError):
                        cleanup_succeeded = False
                    if not cleanup_succeeded:
                        # Emergency cleanup is allowed to complement a
                        # failed normal pass, never to hide a surviving saved
                        # generation or an unobservable final scan.
                        coordinator.sticky_failure = True

            if cleanup_succeeded:
                cleanup_succeeded = all_owned_members_are_absent(process_reaped)
                if not cleanup_succeeded:
                    coordinator.sticky_failure = True
            if cleanup_succeeded and not process_reaped:
                coordinator.phase = "wait"
                reap_process()
            if cleanup_succeeded:
                coordinator.finish(True)
            else:
                coordinator.finish(False)
            # `finish` applies the coordinator's monotonic sticky failure.
            # Never let the mechanical emergency result leak through the
            # local variable as a success.
            cleanup_succeeded = coordinator.result
        except (OwnerLeaseError, ChildProcessError, OSError):
            coordinator.finish(False)
            cleanup_succeeded = False
        if not cleanup_succeeded:
            return_code = PROCESS_GROUP_CLEANUP_EXIT_CODE
            _append_diagnostic(
                log_file,
                "cleanup coordinator failed "
                f"owner={coordinator.owner} phase={coordinator.phase} "
                f"term_group={len(coordinator.term_group_ledger)} "
                f"kill_group={len(coordinator.kill_group_ledger)} "
                f"wait={coordinator.wait_count}",
            )
        return coordinator.result

    def handle_signal(signum: int, _frame) -> None:
        if coordinator.interrupt_dispatched:
            return
        coordinator.interrupt_dispatched = True
        coordinator.record_signal(signum)
        raise CommandInterrupted(signum)

    with _open_log(log_path) as log_file:
        try:
            secondary_configuration = _secondary_log_configuration(log_path, log_file)
            for signum in HANDLED_SIGNALS:
                previous_handlers[signum] = signal.getsignal(signum)
                signal.signal(signum, handle_signal)
            reservation_identity: dict[str, str] | None = None
            coordinator.phase = "reservation"
            reservation_mask = signal.pthread_sigmask(signal.SIG_BLOCK, HANDLED_SIGNALS)
            reservation_mask_active = True
            try:
                try:
                    process = subprocess.Popen(
                        command,
                        stdout=log_file,
                        stderr=subprocess.STDOUT,
                        env=child_environment,
                        start_new_session=True,
                        preexec_fn=_unblock_handled_signals_in_child,
                        **({"pass_fds": (owner_lease_fd,)} if owner_lease_fd is not None else {}),
                    )
                except OSError:
                    # A spawn failure has no child ownership to clean.  Restore
                    # the parent mask before the exception reaches main; a
                    # pending signal is then handled by the outer interrupt
                    # path, while an ordinary failure remains rc=2.
                    restore_reservation_mask()
                    raise
                reservation_identity = _process_identity(process.pid)
                saved_identity = _reserve_process_identity(process.pid, reservation_identity)
                saved_members.append(saved_identity)
            except ProcessIdentityReservationError as error:
                reservation_error = error
                raise
            else:
                restore_reservation_mask()
            finally:
                coordinator.phase = "idle"

            if handoff_record:
                publish_handoff_record(Path(handoff_record), process, saved_identity)
            try:
                _wait_for_process_exit(
                    process,
                    timeout_seconds,
                    saved_members,
                    int(saved_identity["pgid"]),
                    saved_identity,
                )
            except subprocess.TimeoutExpired:
                set_cleanup_signal_policy()
                cleanup_succeeded = coordinated_cleanup()
                if cleanup_succeeded:
                    _append_diagnostic(log_file, f"timeout after {timeout_seconds:g}s")
                    return_code = TIMEOUT_EXIT_CODE
                else:
                    # A sticky ownership failure is not a successful timeout
                    # result.  Keep the failure diagnostic authoritative so a
                    # mock/emergency pass cannot make this look like rc124.
                    _append_diagnostic(log_file, "failed to clean process group after timeout")
                    return_code = PROCESS_GROUP_CLEANUP_EXIT_CODE
            else:
                surviving_processes = _verified_group_members(
                    int(saved_identity["pgid"]), saved_members, saved_identity
                )
                # A saved same-generation actor can escape the original PGID
                # between the last group scan and this branch.  Keep normal
                # completion fail-closed until the complete saved generation
                # is retired; emergency cleanup must not hide that residue.
                if not _saved_members_are_retired(saved_members, saved_identity):
                    surviving_processes.append(saved_identity)
                if lease_configuration is not None:
                    surviving_processes += _lease_holders_except_runner(
                        lease_configuration, baseline_lease_holders
                    )
                if secondary_configuration is not None:
                    surviving_processes += _secondary_holders_except_runner(secondary_configuration)
                if surviving_processes:
                    original_return_code = "unavailable before cleanup"
                    cleanup_succeeded = coordinated_cleanup()
                    if cleanup_succeeded:
                        original_return_code = reap_process()
                        _append_diagnostic(
                            log_file,
                            f"cleaned surviving owned process after command exit {original_return_code}",
                        )
                        if survivor_exit_policy == PRESERVE_SURVIVOR_EXIT_POLICY:
                            # This opt-in is intentionally narrower than
                            # "cleanup returned true": coordinated_cleanup
                            # includes precise identity re-checks and this
                            # final absence scan.  Unknown identity, failed
                            # recovery, or residue therefore cannot preserve
                            # the command's result.
                            return_code = original_return_code
                            _append_diagnostic(
                                log_file,
                                "verified survivor cleanup; preserving command exit "
                                f"{original_return_code}",
                            )
                        else:
                            # The default strict policy remains a contract
                            # failure even when every survivor was recovered.
                            return_code = PROCESS_GROUP_CLEANUP_EXIT_CODE
                    else:
                        _append_diagnostic(
                            log_file,
                            f"failed to clean surviving owned process after command exit {original_return_code}",
                        )
                        return_code = PROCESS_GROUP_CLEANUP_EXIT_CODE
                else:
                    return_code = reap_process(mark_complete=True)
                    # A direct child with no surviving owned members has
                    # completed cleanup by the single wait boundary.  Mark it
                    # complete before finally can inspect a reaped PID.
                    if not coordinator.completed:
                        coordinator.finish(True)
        except ProcessIdentityReservationError as error:
            completion_succeeded, fallback_reason, completed_status = (
                reap_completed_unreserved_child()
            )
            if completion_succeeded:
                _append_diagnostic(
                    log_file,
                    f"completion-short-lived status={completed_status}",
                )
                return_code = (
                    128 + coordinator.pending_signal
                    if coordinator.pending_signal is not None
                    else completed_status
                )
                try:
                    restore_reservation_mask()
                except CommandInterrupted as interrupted:
                    return_code = 128 + (
                        coordinator.pending_signal or interrupted.signum
                    )
            else:
                _append_diagnostic(
                    log_file,
                    "identity reservation fallback "
                    f"reason={fallback_reason} "
                    f"last_identity={'present' if error.last_identity is not None else 'absent'}",
                )
                try:
                    restore_reservation_mask()
                except CommandInterrupted as interrupted:
                    pending_interrupt = interrupted.signum
                else:
                    pending_interrupt = None
                set_cleanup_signal_policy()
                cleanup_succeeded = coordinated_cleanup()
                if cleanup_succeeded and (
                    coordinator.pending_signal is not None or pending_interrupt is not None
                ):
                    return_code = 128 + (
                        coordinator.pending_signal or pending_interrupt
                    )
                else:
                    return_code = PROCESS_GROUP_CLEANUP_EXIT_CODE
        except CommandInterrupted as interrupted:
            set_cleanup_signal_policy()
            if reservation_error is not None and saved_identity is None:
                completion_succeeded, fallback_reason, completed_status = (
                    reap_completed_unreserved_child()
                )
                if completion_succeeded:
                    _append_diagnostic(
                        log_file,
                        f"completion-short-lived status={completed_status}",
                    )
                    cleanup_succeeded = True
                else:
                    _append_diagnostic(
                        log_file,
                        "identity reservation fallback "
                        f"reason={fallback_reason} "
                        f"last_identity={'present' if reservation_error.last_identity is not None else 'absent'}",
                    )
                    cleanup_succeeded = coordinated_cleanup()
                if cleanup_succeeded:
                    return_code = 128 + (
                        coordinator.pending_signal or interrupted.signum
                    )
                else:
                    _append_diagnostic(
                        log_file,
                        "failed to clean process group after interrupt",
                    )
                    return_code = PROCESS_GROUP_CLEANUP_EXIT_CODE
            else:
                cleanup_succeeded = coordinated_cleanup()
                if cleanup_succeeded:
                    return_code = 128 + (coordinator.pending_signal or interrupted.signum)
                else:
                    _append_diagnostic(
                        log_file,
                        "failed to clean process group after interrupt",
                    )
                    return_code = PROCESS_GROUP_CLEANUP_EXIT_CODE
            signal_name = signal.Signals(interrupted.signum).name
            _append_diagnostic(log_file, f"interrupted by {signal_name}")
        except OwnerLeaseError as error:
            set_cleanup_signal_policy()
            cleanup_succeeded = coordinated_cleanup()
            _append_diagnostic(log_file, str(error))
            return_code = PROCESS_GROUP_CLEANUP_EXIT_CODE
        finally:
            if process is not None and not coordinator.completed:
                try:
                    set_cleanup_signal_policy()
                    needs_cleanup = saved_identity is None or not process_reaped
                    if saved_identity is not None and process_reaped:
                        needs_cleanup = bool(
                            _verified_group_members(
                                int(saved_identity["pgid"]), saved_members, saved_identity
                            )
                        )
                        if lease_configuration is not None:
                            needs_cleanup = needs_cleanup or bool(
                                _lease_holders_except_runner(
                                    lease_configuration, baseline_lease_holders
                                )
                            )
                        if secondary_configuration is not None:
                            needs_cleanup = needs_cleanup or bool(
                                _secondary_holders_except_runner(secondary_configuration)
                            )
                    if needs_cleanup:
                        if not coordinated_cleanup():
                            return_code = PROCESS_GROUP_CLEANUP_EXIT_CODE
                except (OwnerLeaseError, ChildProcessError):
                    coordinator.failure = True
                    return_code = PROCESS_GROUP_CLEANUP_EXIT_CODE
            try:
                restore_reservation_mask()
            except CommandInterrupted as interrupted:
                if process is not None and not coordinator.completed:
                    set_cleanup_signal_policy()
                    if coordinated_cleanup():
                        return_code = 128 + (
                            coordinator.pending_signal or interrupted.signum
                        )
                    else:
                        return_code = PROCESS_GROUP_CLEANUP_EXIT_CODE
                elif coordinator.completed and coordinator.result:
                    return_code = 128 + (
                        coordinator.pending_signal or interrupted.signum
                    )
                else:
                    return_code = PROCESS_GROUP_CLEANUP_EXIT_CODE
            for signum, previous_handler in previous_handlers.items():
                signal.signal(signum, previous_handler)

    if echo:
        replay_log(log_path)
    # Cleanup ownership is the strongest result.  A pending signal is only
    # observable as 128+signal after the single coordinator has completed.
    if coordinator.failure or (coordinator.completed and not coordinator.result):
        return PROCESS_GROUP_CLEANUP_EXIT_CODE
    if coordinator.pending_signal is not None:
        return 128 + coordinator.pending_signal
    if return_code == PROCESS_GROUP_CLEANUP_EXIT_CODE:
        return PROCESS_GROUP_CLEANUP_EXIT_CODE
    if return_code == TIMEOUT_EXIT_CODE:
        return TIMEOUT_EXIT_CODE
    if return_code < 0:
        return 128 - return_code
    return return_code


def parse_arguments(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    subparsers = parser.add_subparsers(dest="action", required=True)

    validate_parser = subparsers.add_parser("validate", help="validate label=seconds values")
    validate_parser.add_argument("values", nargs="+")

    lease_parser = subparsers.add_parser("lease-holders", help="list verified run-owned lease holders")
    lease_parser.add_argument("--path", required=True)
    lease_parser.add_argument("--identity", required=True)

    run_parser = subparsers.add_parser("run", help="run one bounded command")
    run_parser.add_argument("--timeout-seconds", required=True)
    run_parser.add_argument("--term-grace-seconds", default=str(DEFAULT_TERM_GRACE_SECONDS))
    run_parser.add_argument("--log", required=True, type=Path)
    run_parser.add_argument("--echo", action="store_true")
    run_parser.add_argument(
        "--survivor-exit-policy",
        default=DEFAULT_SURVIVOR_EXIT_POLICY,
        help=(
            "survivor result policy: strict (default) or "
            "preserve-original-on-verified-cleanup"
        ),
    )
    run_parser.add_argument("command", nargs=argparse.REMAINDER)
    return parser.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    arguments = parse_arguments(sys.argv[1:] if argv is None else argv)
    try:
        if arguments.action == "validate":
            for item in arguments.values:
                label, separator, raw_value = item.partition("=")
                if not separator or not label:
                    raise ValueError(f"timeout validation requires label=value: {item!r}")
                positive_finite(raw_value, label)
            return 0

        if arguments.action == "lease-holders":
            for holder in scan_owner_lease_holders(arguments.path, arguments.identity):
                print(holder.pid)
            return 0

        timeout_seconds = positive_finite(arguments.timeout_seconds, "timeout_seconds")
        grace_seconds = positive_finite(arguments.term_grace_seconds, "term_grace_seconds")
        command = list(arguments.command)
        if command and command[0] == "--":
            command = command[1:]
        return run_command(
            command,
            timeout_seconds,
            grace_seconds,
            arguments.log,
            arguments.echo,
            arguments.survivor_exit_policy,
        )
    except OwnerLeaseError as error:
        print(f"export_command_runner: {error}", file=sys.stderr)
        return PROCESS_GROUP_CLEANUP_EXIT_CODE
    except (OSError, ValueError) as error:
        print(f"export_command_runner: {error}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
