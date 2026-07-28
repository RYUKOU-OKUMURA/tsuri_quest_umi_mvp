#!/usr/bin/env python3
"""Single-writer commit helpers for U-04 evidence files.

The shell helpers use shlock for ownership discovery.  This module adds the
missing final boundary: the current lock inode is held with flock while the
owner/token/inode/ancestor identity is checked immediately before the
replace.  If an old owner died and a new owner replaced the lock path, the
old open inode and the current path no longer match, so the old writer fails
closed instead of overwriting the new batch.
"""

from __future__ import annotations

import argparse
import ctypes
import fcntl
import os
import secrets
import subprocess
import stat
import sys
import time
from pathlib import Path


class LockBoundaryError(RuntimeError):
    """Raised when the evidence lock is no longer the saved owner."""


_MUTEX_PARENT_FDS: dict[int, int] = {}
_MUTEX_BASENAMES: dict[int, str] = {}


def _read_text(path: Path) -> str:
    return path.read_text(encoding="utf-8").strip()


def _default_mutex_path(lock_path: Path) -> Path:
    return Path(f"{lock_path}.mutex")


def _default_token_path(lock_path: Path) -> Path:
    return Path(f"{lock_path}.owner_token")


def _valid_owner_nonce(owner_nonce: str) -> bool:
    return (
        len(owner_nonce) == 32
        and all(character in "0123456789abcdef" for character in owner_nonce)
    )


def _token_entry_from_dir(
    parent_fd: int,
    token_name: str,
    expected_nlink: int = 1,
) -> tuple[os.stat_result, str]:
    """Read and re-stat one token through the already validated parent FD."""

    nofollow = getattr(os, "O_NOFOLLOW", 0)
    cloexec = getattr(os, "O_CLOEXEC", 0)
    token_entry = os.stat(token_name, dir_fd=parent_fd, follow_symlinks=False)
    if (
        not stat.S_ISREG(token_entry.st_mode)
        or token_entry.st_uid != os.getuid()
        or stat.S_IMODE(token_entry.st_mode) != 0o600
        or token_entry.st_nlink != expected_nlink
    ):
        raise LockBoundaryError("evidence lock token is not an owned 0600 regular file")
    token_fd = os.open(token_name, os.O_RDONLY | nofollow | getattr(os, "O_NONBLOCK", 0) | cloexec, dir_fd=parent_fd)
    try:
        token_stat = os.fstat(token_fd)
        path_stat = os.stat(token_name, dir_fd=parent_fd, follow_symlinks=False)
        if (
            not stat.S_ISREG(token_stat.st_mode)
            or token_stat.st_uid != os.getuid()
            or stat.S_IMODE(token_stat.st_mode) != 0o600
            or token_stat.st_nlink != expected_nlink
            or path_stat.st_nlink != expected_nlink
            or (token_stat.st_dev, token_stat.st_ino) != (path_stat.st_dev, path_stat.st_ino)
            or (token_stat.st_dev, token_stat.st_ino) != (token_entry.st_dev, token_entry.st_ino)
        ):
            raise LockBoundaryError("evidence lock token path identity changed")
        token = os.pread(token_fd, 4096, 0).decode("utf-8").strip()
    except (OSError, UnicodeError) as error:
        raise LockBoundaryError("evidence lock token became unavailable") from error
    finally:
        os.close(token_fd)
    if not token:
        raise LockBoundaryError("evidence lock token is empty")
    return token_entry, token


def _has_symlink_component(path: Path) -> bool:
    current = Path(path.root)
    for component in path.parts[1:]:
        current /= component
        try:
            if current.is_symlink():
                return True
        except OSError:
            return True
    return False


def _open_stable_directory_chain(
    path: Path,
    create_leaf: bool = False,
) -> tuple[int, tuple[tuple[str, str], ...]]:
    """Open a lexical directory path and retain every ancestor identity."""

    absolute_path = Path(os.path.abspath(path))
    flags = os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_CLOEXEC", 0)
    directory_fd = -1
    chain: list[tuple[str, str]] = []
    try:
        directory_fd = os.open(os.sep, flags)
        root_stat = os.fstat(directory_fd)
        chain.append((os.sep, f"{root_stat.st_dev}:{root_stat.st_ino}"))
        for index, component in enumerate(absolute_path.parts[1:]):
            try:
                next_fd = os.open(component, flags, dir_fd=directory_fd)
            except FileNotFoundError:
                if not create_leaf or index != len(absolute_path.parts[1:]) - 1:
                    raise
                os.mkdir(component, 0o755, dir_fd=directory_fd)
                os.fsync(directory_fd)
                next_fd = os.open(component, flags, dir_fd=directory_fd)
            next_stat = os.fstat(next_fd)
            if not stat.S_ISDIR(next_stat.st_mode):
                os.close(next_fd)
                raise LockBoundaryError("atomic publish directory component is not a directory")
            os.close(directory_fd)
            directory_fd = next_fd
            prefix = str(Path(os.sep, *absolute_path.parts[1 : index + 2]))
            chain.append((prefix, f"{next_stat.st_dev}:{next_stat.st_ino}"))
        return directory_fd, tuple(chain)
    except Exception:
        if directory_fd >= 0:
            os.close(directory_fd)
        raise


def _assert_stable_directory_chain(
    directory_fd: int,
    directory_path: Path,
    expected_chain: tuple[tuple[str, str], ...],
) -> None:
    """Re-traverse every ancestor and compare it with the held target FD."""

    probe_fd = -1
    try:
        probe_fd, actual_chain = _open_stable_directory_chain(directory_path)
        held_stat = os.fstat(directory_fd)
        probe_stat = os.fstat(probe_fd)
        held_identity = f"{held_stat.st_dev}:{held_stat.st_ino}"
        if (
            actual_chain != expected_chain
            or held_identity != expected_chain[-1][1]
            or f"{probe_stat.st_dev}:{probe_stat.st_ino}" != expected_chain[-1][1]
        ):
            raise LockBoundaryError("evidence output directory ancestor identity changed")
    except (OSError, IndexError) as error:
        raise LockBoundaryError("evidence output directory ancestor chain became unavailable") from error
    finally:
        if probe_fd >= 0:
            os.close(probe_fd)


def _create_fixture_marker(path: Path, content: bytes = b"ready\n") -> None:
    parent = path.parent
    if (
        path.name != "critical-ready"
        or parent.resolve(strict=True) != parent
        or parent.parent != Path("/private/tmp")
        or not parent.name.startswith("tsuri_title_")
        or os.stat(parent, follow_symlinks=False).st_uid != os.getuid()
        or path.exists()
        or path.is_symlink()
    ):
        raise LockBoundaryError("atomic critical ready marker is not an owned fresh fixture path")
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0), 0o600)
    try:
        os.write(fd, content)
        os.fsync(fd)
    finally:
        os.close(fd)


def _wait_acquire_gate(env_name: str) -> None:
    gate_name = os.environ.get(env_name, "")
    if not gate_name:
        return
    gate = Path(os.path.abspath(gate_name))
    fixture_name = os.environ.get("TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT", "")
    fixture_root = Path(os.path.abspath(fixture_name))
    fixture_stat = os.stat(fixture_root, follow_symlinks=False)
    if (
        os.environ.get("TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE") != "1"
        or not stat.S_ISDIR(fixture_stat.st_mode)
        or fixture_stat.st_uid != os.getuid()
        or stat.S_IMODE(fixture_stat.st_mode) != 0o700
        or fixture_root.parent != Path("/private/tmp")
        or not fixture_root.name.startswith("tsuri_title_")
        or gate.parent != fixture_root
        or gate.is_symlink()
        or not gate.is_file()
    ):
        raise LockBoundaryError("atomic acquire gate is not an owned fixture file")
    nofollow = getattr(os, "O_NOFOLLOW", 0)
    nonblock = getattr(os, "O_NONBLOCK", 0)
    cloexec = getattr(os, "O_CLOEXEC", 0)
    parent_fd = -1
    gate_fd = -1
    try:
        parent_fd = os.open(fixture_root, os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | nofollow | nonblock | cloexec)
        gate_fd = os.open(gate.name, os.O_RDWR | nofollow | nonblock | cloexec, dir_fd=parent_fd)
        gate_stat = os.fstat(gate_fd)
        path_stat = os.stat(gate.name, dir_fd=parent_fd, follow_symlinks=False)
        if (
            not stat.S_ISREG(gate_stat.st_mode)
            or gate_stat.st_uid != os.getuid()
            or stat.S_IMODE(gate_stat.st_mode) & 0o022
            or (gate_stat.st_dev, gate_stat.st_ino) != (path_stat.st_dev, path_stat.st_ino)
        ):
            raise LockBoundaryError("atomic acquire gate identity changed")
        os.ftruncate(gate_fd, 0)
        os.write(gate_fd, f"{os.getpid()}\n".encode("ascii"))
        os.fsync(gate_fd)
    finally:
        if gate_fd >= 0:
            os.close(gate_fd)
        if parent_fd >= 0:
            os.close(parent_fd)
    while gate.exists() or gate.is_symlink():
        time.sleep(0.05)


def _validate_fixture_gate(path: Path) -> None:
    parent = path.parent
    if (
        path.is_symlink()
        or not path.is_file()
        or parent.resolve(strict=True) != parent
        or parent.parent != Path("/private/tmp")
        or not parent.name.startswith("tsuri_title_")
        or os.stat(parent, follow_symlinks=False).st_uid != os.getuid()
    ):
        raise LockBoundaryError("atomic after-capture gate is not an owned fixture file")


def _rename_noreplace(
    source_name: str,
    source_dir_fd: int,
    target_name: str,
    target_dir_fd: int,
) -> None:
    """Move one basename without ever replacing an existing target."""

    source_bytes = os.fsencode(source_name)
    target_bytes = os.fsencode(target_name)
    libc = ctypes.CDLL(None, use_errno=True)
    if sys.platform == "darwin":
        renameatx_np = getattr(libc, "renameatx_np", None)
        if renameatx_np is None:
            raise LockBoundaryError("atomic no-replace rename is unavailable on Darwin")
        renameatx_np.argtypes = [ctypes.c_int, ctypes.c_char_p, ctypes.c_int, ctypes.c_char_p, ctypes.c_uint]
        renameatx_np.restype = ctypes.c_int
        result = renameatx_np(
            source_dir_fd,
            source_bytes,
            target_dir_fd,
            target_bytes,
            ctypes.c_uint(0x00000004),  # RENAME_EXCL
        )
    elif sys.platform.startswith("linux"):
        renameat2 = getattr(libc, "renameat2", None)
        if renameat2 is not None:
            renameat2.argtypes = [ctypes.c_int, ctypes.c_char_p, ctypes.c_int, ctypes.c_char_p, ctypes.c_uint]
            renameat2.restype = ctypes.c_int
            result = renameat2(
                source_dir_fd,
                source_bytes,
                target_dir_fd,
                target_bytes,
                ctypes.c_uint(0x00000001),  # RENAME_NOREPLACE
            )
        else:
            syscall_numbers = {
                "aarch64": 276,
                "arm64": 276,
                "ppc64le": 357,
                "riscv64": 276,
                "x86_64": 316,
                "amd64": 316,
                "i386": 353,
                "i686": 353,
            }
            syscall_number = syscall_numbers.get(os.uname().machine)
            syscall = getattr(libc, "syscall", None)
            if syscall_number is None or syscall is None:
                raise LockBoundaryError("atomic no-replace rename is unavailable on Linux")
            syscall.argtypes = [
                ctypes.c_long,
                ctypes.c_int,
                ctypes.c_char_p,
                ctypes.c_int,
                ctypes.c_char_p,
                ctypes.c_uint,
            ]
            syscall.restype = ctypes.c_long
            result = syscall(
                syscall_number,
                source_dir_fd,
                source_bytes,
                target_dir_fd,
                target_bytes,
                ctypes.c_uint(0x00000001),  # RENAME_NOREPLACE
            )
    else:
        raise LockBoundaryError("atomic no-replace rename is unsupported on this platform")
    if result != 0:
        error_number = ctypes.get_errno()
        raise OSError(error_number, os.strerror(error_number), target_name)


def _open_stable_mutex(mutex_path: Path) -> int:
    """Open the never-unlinked companion mutex without following symlinks."""

    parent = mutex_path.parent
    if _has_symlink_component(parent):
        raise LockBoundaryError("evidence mutex parent contains a symlink component")
    try:
        physical_parent = parent.resolve(strict=True)
    except OSError as error:
        raise LockBoundaryError("evidence mutex parent is unavailable") from error
    if physical_parent != parent:
        raise LockBoundaryError("evidence mutex parent is not physical")
    nofollow = getattr(os, "O_NOFOLLOW", 0)
    cloexec = getattr(os, "O_CLOEXEC", 0)
    parent_fd = os.open(parent, os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | nofollow | getattr(os, "O_NONBLOCK", 0) | cloexec)
    parent_stat = os.fstat(parent_fd)
    try:
        fd = os.open(
            mutex_path.name,
            os.O_RDWR | os.O_CREAT | nofollow | getattr(os, "O_NONBLOCK", 0) | cloexec,
            0o600,
            dir_fd=parent_fd,
        )
    except OSError as error:
        os.close(parent_fd)
        raise LockBoundaryError("evidence companion mutex could not be opened") from error
    try:
        result = os.fstat(fd)
        current_parent = os.fstat(parent_fd)
        path_result = os.stat(mutex_path.name, dir_fd=parent_fd, follow_symlinks=False)
        if (
            not stat.S_ISREG(result.st_mode)
            or result.st_uid != os.getuid()
            or stat.S_IMODE(result.st_mode) != 0o600
            or result.st_nlink != 1
            or (current_parent.st_dev, current_parent.st_ino) != (parent_stat.st_dev, parent_stat.st_ino)
            or (path_result.st_dev, path_result.st_ino) != (result.st_dev, result.st_ino)
            or path_result.st_nlink != 1
        ):
            raise LockBoundaryError("evidence companion mutex is not an owned regular file")
        _MUTEX_PARENT_FDS[fd] = parent_fd
        return fd
    except Exception:
        os.close(fd)
        os.close(parent_fd)
        raise


def _verify_stable_mutex_fd(fd: int) -> None:
    parent_fd = _MUTEX_PARENT_FDS.get(fd)
    if parent_fd is None:
        raise LockBoundaryError("evidence companion mutex parent handle is unavailable")
    mutex_stat = os.fstat(fd)
    path_stat = os.stat(
        _mutex_basename_from_fd(fd),
        dir_fd=parent_fd,
        follow_symlinks=False,
    )
    if (mutex_stat.st_dev, mutex_stat.st_ino) != (path_stat.st_dev, path_stat.st_ino):
        raise LockBoundaryError("evidence companion mutex path entry changed")


def _mutex_basename_from_fd(fd: int) -> str:
    # The parent FD is intentionally held for the full flock lifetime.  The
    # basename is attached once by _lock_mutex, avoiding pathname reopening.
    basename = _MUTEX_BASENAMES.get(fd)
    if basename is None:
        raise LockBoundaryError("evidence companion mutex basename is unavailable")
    return basename


def _lock_mutex(mutex_path: Path) -> int:
    fd = _open_stable_mutex(mutex_path)
    _MUTEX_BASENAMES.setdefault(fd, mutex_path.name)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        _verify_stable_mutex_fd(fd)
    except Exception:
        parent_fd = _MUTEX_PARENT_FDS.pop(fd, -1)
        _MUTEX_BASENAMES.pop(fd, None)
        os.close(fd)
        if parent_fd >= 0:
            os.close(parent_fd)
        raise
    return fd


def _open_owned_staging_anchor(
    parent_fd: int,
    anchor_path: Path,
    owner_nonce: str,
    staging_name: str,
    expected_identity: tuple[int, int] | None = None,
) -> int:
    """Open the pre-created staging lease without adopting a same-name replacement.

    The caller creates this 0600 lease before the side effect.  Its inode is
    therefore part of the ownership proof; filename/nonce alone is never a
    cleanup authority.  This is deliberately scoped to cooperative helpers
    sharing the companion mutex.  An arbitrary same-UID mutator is outside
    that model and is handled by the normal fail-closed identity checks.
    """

    nofollow = getattr(os, "O_NOFOLLOW", 0)
    anchor_fd = os.open(
        anchor_path.name,
        os.O_RDWR | nofollow | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_CLOEXEC", 0),
        dir_fd=parent_fd,
    )
    try:
        anchor_stat = os.fstat(anchor_fd)
        anchor_path_stat = os.stat(anchor_path.name, dir_fd=parent_fd, follow_symlinks=False)
        if (
            not stat.S_ISREG(anchor_stat.st_mode)
            or anchor_stat.st_uid != os.getuid()
            or stat.S_IMODE(anchor_stat.st_mode) != 0o600
            or anchor_stat.st_nlink != 1
            or anchor_path_stat.st_nlink != 1
            or (anchor_stat.st_dev, anchor_stat.st_ino) != (anchor_path_stat.st_dev, anchor_path_stat.st_ino)
            or (expected_identity is not None and (anchor_stat.st_dev, anchor_stat.st_ino) != expected_identity)
        ):
            raise LockBoundaryError("staging lease identity changed")
        payload = os.pread(anchor_fd, 4096, 0).decode("ascii").strip().split("\t")
        if len(payload) < 3 or payload[1] != owner_nonce or payload[2] != staging_name:
            raise LockBoundaryError("staging lease record is not for this nonce/name")
        expected_lengths = {"PENDING": 3, "READY": 8, "WRITTEN": 8, "LINKED": 9}
        if payload[0] not in expected_lengths or len(payload) != expected_lengths[payload[0]]:
            raise LockBoundaryError("staging lease state is invalid")
        if payload[0] != "PENDING":
            if payload[4:7] != [str(os.getuid()), "0600", "1"]:
                raise LockBoundaryError("staging lease metadata is invalid")
        return anchor_fd
    except Exception:
        os.close(anchor_fd)
        raise


def _write_staging_anchor(
    anchor_fd: int,
    state: str,
    owner_nonce: str,
    staging_name: str,
    identity: str = "",
    lock_identity: str = "",
    token_identity: str = "",
) -> None:
    if state not in {"PENDING", "READY", "WRITTEN", "LINKED"}:
        raise LockBoundaryError("invalid staging lease state")
    record = f"{state}\t{owner_nonce}\t{staging_name}"
    if state != "PENDING":
        if not identity or not lock_identity:
            raise LockBoundaryError("staging lease identities are incomplete")
        record += f"\t{identity}\t{os.getuid()}\t0600\t1\t{lock_identity}"
        if state == "LINKED":
            if not token_identity:
                raise LockBoundaryError("linked staging lease token identity is missing")
            record += f"\t{token_identity}"
    os.ftruncate(anchor_fd, 0)
    os.lseek(anchor_fd, 0, os.SEEK_SET)
    os.write(anchor_fd, (record + "\n").encode("ascii"))
    os.fsync(anchor_fd)


def _remove_exact_entry(
    parent_fd: int,
    name: str,
    expected_identity: tuple[int, int],
    expected_uid: int | None = None,
    expected_nlink: int | None = None,
) -> bool:
    nofollow = getattr(os, "O_NOFOLLOW", 0)
    fd = -1
    try:
        fd = os.open(name, os.O_RDONLY | nofollow | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_CLOEXEC", 0), dir_fd=parent_fd)
        current = os.fstat(fd)
        path_stat = os.stat(name, dir_fd=parent_fd, follow_symlinks=False)
        if (
            not stat.S_ISREG(current.st_mode)
            or
            (current.st_dev, current.st_ino) != expected_identity
            or (path_stat.st_dev, path_stat.st_ino) != expected_identity
            or (expected_uid is not None and current.st_uid != expected_uid)
            or (expected_nlink is not None and (current.st_nlink != expected_nlink or path_stat.st_nlink != expected_nlink))
        ):
            return False
        os.unlink(name, dir_fd=parent_fd)
        os.fsync(parent_fd)
        return True
    except (FileNotFoundError, OSError):
        return False
    finally:
        if fd >= 0:
            os.close(fd)


def _remove_owned_token_staging_temp(
    parent_fd: int,
    token_path: Path,
    owner_nonce: str,
    staging_identity: tuple[int, int] | None = None,
    staging_anchor: Path | None = None,
    anchor_identity: tuple[int, int] | None = None,
    preserve_published_token: bool = False,
) -> bool:
    """Remove only the staging inode bound to its pre-created lease."""

    staging_name = f".{token_path.name}.{owner_nonce}.pending"
    nofollow = getattr(os, "O_NOFOLLOW", 0)
    fd = -1
    try:
        try:
            fd = os.open(staging_name, os.O_RDONLY | nofollow | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_CLOEXEC", 0), dir_fd=parent_fd)
        except FileNotFoundError:
            if staging_anchor is not None:
                anchor_fd = _open_owned_staging_anchor(
                    parent_fd, staging_anchor, owner_nonce, staging_name, anchor_identity
                )
                os.close(anchor_fd)
            return True
        fd_stat = os.fstat(fd)
        path_stat = os.stat(staging_name, dir_fd=parent_fd, follow_symlinks=False)
        value = os.pread(fd, 4096, 0).decode("utf-8").strip()
        if (
            not stat.S_ISREG(fd_stat.st_mode)
            or fd_stat.st_uid != os.getuid()
            or stat.S_IMODE(fd_stat.st_mode) != 0o600
            or fd_stat.st_nlink not in {1, 2}
            or path_stat.st_nlink != fd_stat.st_nlink
            or (fd_stat.st_dev, fd_stat.st_ino) != (path_stat.st_dev, path_stat.st_ino)
            or (value and not owner_nonce.startswith(value))
            or (staging_identity is not None and (fd_stat.st_dev, fd_stat.st_ino) != staging_identity)
        ):
            return False
        if staging_anchor is not None:
            anchor_fd = _open_owned_staging_anchor(
                parent_fd, staging_anchor, owner_nonce, staging_name, anchor_identity
            )
            try:
                lease = os.pread(anchor_fd, 4096, 0).decode("ascii").strip().split("\t")
                staging_inode = f"{fd_stat.st_dev}:{fd_stat.st_ino}"
                if lease[0] == "PENDING":
                    if len(lease) != 3 or fd_stat.st_nlink != 1 or lease[1] != owner_nonce or lease[2] != staging_name:
                        return False
                elif (
                    len(lease) not in {8, 9}
                    or lease[0] not in {"READY", "WRITTEN", "LINKED"}
                    or lease[3] != staging_inode
                    or lease[4:7] != [str(os.getuid()), "0600", "1"]
                ):
                    return False
                elif lease[0] == "LINKED":
                    if fd_stat.st_nlink != 2 or len(lease) != 9 or not lease[8].count(":") == 1:
                        return False
                    token_fd = -1
                    try:
                        token_fd = os.open(token_path.name, os.O_RDONLY | nofollow | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_CLOEXEC", 0), dir_fd=parent_fd)
                        token_stat = os.fstat(token_fd)
                        token_path_stat = os.stat(token_path.name, dir_fd=parent_fd, follow_symlinks=False)
                        if (
                            not stat.S_ISREG(token_stat.st_mode)
                            or token_stat.st_uid != os.getuid()
                            or stat.S_IMODE(token_stat.st_mode) != 0o600
                            or token_stat.st_nlink != 2
                            or token_path_stat.st_nlink != 2
                            or (token_stat.st_dev, token_stat.st_ino) != (token_path_stat.st_dev, token_path_stat.st_ino)
                            or f"{token_stat.st_dev}:{token_stat.st_ino}" != lease[8]
                            or os.pread(token_fd, 4096, 0).decode("utf-8").strip() != owner_nonce
                        ):
                            return False
                        if not preserve_published_token and not _remove_exact_entry(
                            parent_fd,
                            token_path.name,
                            (token_stat.st_dev, token_stat.st_ino),
                            os.getuid(),
                            2,
                        ):
                            return False
                    finally:
                        if token_fd >= 0:
                            os.close(token_fd)
                    fd_stat = os.fstat(fd)
                    path_stat = os.stat(staging_name, dir_fd=parent_fd, follow_symlinks=False)
                    expected_staging_nlink = 2 if preserve_published_token else 1
                    if fd_stat.st_nlink != expected_staging_nlink or path_stat.st_nlink != expected_staging_nlink:
                        return False
                elif fd_stat.st_nlink != 1:
                    return False
            finally:
                os.close(anchor_fd)
        elif fd_stat.st_nlink != 1:
            return False
        if not _remove_exact_entry(
            parent_fd,
            staging_name,
            (fd_stat.st_dev, fd_stat.st_ino),
            os.getuid(),
            2 if preserve_published_token else 1,
        ):
            return False
        if preserve_published_token:
            token_stat = os.stat(token_path.name, dir_fd=parent_fd, follow_symlinks=False)
            if not stat.S_ISREG(token_stat.st_mode) or token_stat.st_nlink != 1:
                return False
        return True
    except (OSError, UnicodeError):
        return False
    finally:
        if fd >= 0:
            os.close(fd)


def _unlock_mutex(fd: int) -> None:
    try:
        fcntl.flock(fd, fcntl.LOCK_UN)
    finally:
        parent_fd = _MUTEX_PARENT_FDS.pop(fd, -1)
        _MUTEX_BASENAMES.pop(fd, None)
        os.close(fd)
        if parent_fd >= 0:
            os.close(parent_fd)


def acquire_lock_once(
    lock_path: Path,
    token_path: Path,
    mutex_path: Path,
    owner_pid: str,
    owner_nonce: str,
    staging_anchor: Path | None = None,
    staging_anchor_identity: str | None = None,
) -> int:
    """Attempt one mutex-protected shlock acquisition and token publish.

    Return 75 for a live competing owner, 0 for success, and 125 for a
    malformed/unowned fixture.  The companion mutex itself is never removed.
    """

    if not owner_pid.isdigit() or not _ancestor_contains(int(owner_pid)):
        raise LockBoundaryError("evidence lock owner pid is not this helper's ancestor")
    if not _valid_owner_nonce(owner_nonce):
        raise LockBoundaryError("evidence lock owner nonce is not a 128-bit hex value")
    if staging_anchor is None or not staging_anchor_identity:
        raise LockBoundaryError("durable staging anchor identity is required")
    mutex_fd = _lock_mutex(mutex_path)
    owner_token = owner_nonce
    parent_fd = -1
    temp_name = ""
    token_created = False
    lock_created = False
    preserve_existing_pair = False
    lock_before: tuple[int, int] | None = None
    token_identity: tuple[int, int] | None = None
    staging_identity: tuple[int, int] | None = None
    anchor_fd = -1
    anchor_identity: tuple[int, int] | None = None
    lock_fd = -1
    staging_fd = -1
    outcome = "failed"

    def rollback_owned_lock(lock_identity: tuple[int, int] | None) -> None:
        if not lock_created or lock_identity is None or preserve_existing_pair:
            return
        nofollow = getattr(os, "O_NOFOLLOW", 0)
        try:
            lock_fd = os.open(lock_path.name, os.O_RDONLY | nofollow | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_CLOEXEC", 0), dir_fd=parent_fd)
            try:
                current = os.fstat(lock_fd)
                current_pid = os.pread(lock_fd, 4096, 0).decode("utf-8").strip()
                current_path = os.stat(lock_path.name, dir_fd=parent_fd, follow_symlinks=False)
                if (
                    not stat.S_ISREG(current.st_mode)
                    or current.st_uid != os.getuid()
                    or stat.S_IMODE(current.st_mode) & 0o022
                    or current.st_nlink != 1
                    or current_path.st_nlink != 1
                    or (current.st_dev, current.st_ino) != lock_identity
                    or (current_path.st_dev, current_path.st_ino) != lock_identity
                    or current_pid != owner_pid
                ):
                    return
            finally:
                os.close(lock_fd)
            if token_created and token_identity is not None:
                try:
                    token_fd = os.open(token_path.name, os.O_RDONLY | nofollow | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_CLOEXEC", 0), dir_fd=parent_fd)
                    try:
                        token_stat = os.fstat(token_fd)
                        token_path_stat = os.stat(token_path.name, dir_fd=parent_fd, follow_symlinks=False)
                        token_value = os.pread(token_fd, 4096, 0).decode("utf-8").strip()
                        token_is_ours = (
                            stat.S_ISREG(token_stat.st_mode)
                            and token_stat.st_uid == os.getuid()
                            and stat.S_IMODE(token_stat.st_mode) == 0o600
                            and token_stat.st_nlink == 1
                            and token_path_stat.st_nlink == 1
                            and (token_stat.st_dev, token_stat.st_ino) == token_identity
                            and (token_path_stat.st_dev, token_path_stat.st_ino) == token_identity
                            and token_value == owner_token
                        )
                    finally:
                        os.close(token_fd)
                    if token_is_ours and not _remove_exact_entry(
                        parent_fd, token_path.name, token_identity, os.getuid(), 1
                    ):
                        return
                except (FileNotFoundError, OSError, UnicodeError):
                    # Keep an entry whose identity can no longer be proven.
                    return
            if not _remove_exact_entry(parent_fd, lock_path.name, lock_identity, os.getuid(), 1):
                return
        except (OSError, UnicodeError):
            # Do not unlink an identity that can no longer be proven ours.
            return

    try:
        if lock_path.is_symlink() or token_path.is_symlink():
            raise LockBoundaryError("evidence lock or token is a symlink")
        parent_fd = os.open(lock_path.parent, os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_CLOEXEC", 0))
        if staging_anchor is not None:
            parsed_anchor_identity = None
            if staging_anchor_identity:
                try:
                    parsed_anchor_identity = tuple(int(part) for part in staging_anchor_identity.split(":", 1))
                except (ValueError, TypeError):
                    raise LockBoundaryError("staging lease inode is invalid")
            anchor_fd = _open_owned_staging_anchor(
                parent_fd, staging_anchor, owner_nonce, f".{token_path.name}.{owner_nonce}.pending", parsed_anchor_identity
            )
            anchor_stat = os.fstat(anchor_fd)
            anchor_identity = (anchor_stat.st_dev, anchor_stat.st_ino)
        try:
            previous = os.stat(lock_path.name, dir_fd=parent_fd, follow_symlinks=False)
            lock_before = (previous.st_dev, previous.st_ino)
        except FileNotFoundError:
            lock_before = None
        result = subprocess.run(
            ["/usr/bin/shlock", "-p", owner_pid, "-f", str(lock_path)],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        if result.returncode != 0:
            outcome = "contended"
            return 75
        lock_path_stat = os.stat(lock_path.name, dir_fd=parent_fd, follow_symlinks=False)
        if (
            not stat.S_ISREG(lock_path_stat.st_mode)
            or lock_path_stat.st_uid != os.getuid()
            or stat.S_IMODE(lock_path_stat.st_mode) & 0o022
            or lock_path_stat.st_nlink != 1
        ):
            raise LockBoundaryError("evidence lock path is not an owned regular file")
        lock_identity = (lock_path_stat.st_dev, lock_path_stat.st_ino)
        lock_created = lock_before != lock_identity
        lock_fd = os.open(
            lock_path.name,
            os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_CLOEXEC", 0),
            dir_fd=parent_fd,
        )
        try:
            lock_fd_stat = os.fstat(lock_fd)
            lock_path_stat_after_open = os.stat(lock_path.name, dir_fd=parent_fd, follow_symlinks=False)
            lock_owner = os.pread(lock_fd, 4096, 0).decode("utf-8").strip()
            if (
                not stat.S_ISREG(lock_fd_stat.st_mode)
                or lock_fd_stat.st_uid != os.getuid()
                or stat.S_IMODE(lock_fd_stat.st_mode) & 0o022
                or lock_fd_stat.st_nlink != 1
                or (lock_fd_stat.st_dev, lock_fd_stat.st_ino) != lock_identity
                or (lock_fd_stat.st_dev, lock_fd_stat.st_ino)
                != (lock_path_stat_after_open.st_dev, lock_path_stat_after_open.st_ino)
                or (lock_path_stat_after_open.st_dev, lock_path_stat_after_open.st_ino) != lock_identity
                or lock_path_stat_after_open.st_nlink != 1
                or lock_owner != owner_pid
            ):
                raise LockBoundaryError("evidence lock path identity changed after shlock")
            lock_stat = lock_path_stat
        finally:
            pass
        _wait_acquire_gate("TSURI_TITLE_EXTERIOR_LOCK_AFTER_CREATE_GATE")
        try:
            token_entry = os.stat(token_path.name, dir_fd=parent_fd, follow_symlinks=False)
            token_exists = True
        except FileNotFoundError:
            token_entry = None
            token_exists = False
        if token_exists:
            if lock_created:
                preserve_existing_pair = True
                raise LockBoundaryError("existing evidence lock token cannot be adopted by a new lock")
            _token_entry_from_dir(parent_fd, token_path.name)
            raise LockBoundaryError("existing evidence lock token cannot be adopted")
        temp_name = f".{token_path.name}.{owner_nonce}.pending"
        fd = os.open(
            temp_name,
            os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_CLOEXEC", 0),
            0o600,
            dir_fd=parent_fd,
        )
        staging_fd = fd
        try:
            staging_stat = os.fstat(fd)
            staging_identity = (staging_stat.st_dev, staging_stat.st_ino)
            if (
                not stat.S_ISREG(staging_stat.st_mode)
                or staging_stat.st_uid != os.getuid()
                or stat.S_IMODE(staging_stat.st_mode) != 0o600
                or staging_stat.st_nlink != 1
            ):
                raise LockBoundaryError("staging identity is invalid")
            if anchor_fd >= 0:
                _write_staging_anchor(
                    anchor_fd,
                    "READY",
                    owner_nonce,
                    temp_name,
                    f"{staging_stat.st_dev}:{staging_stat.st_ino}",
                    f"{lock_stat.st_dev}:{lock_stat.st_ino}",
                )
                os.fsync(parent_fd)
            os.fchmod(fd, 0o600)
            _wait_acquire_gate("TSURI_TITLE_EXTERIOR_LOCK_AFTER_STAGING_CREATE_GATE")
            os.write(fd, (owner_token + "\n").encode("utf-8"))
            os.fsync(fd)
            if anchor_fd >= 0:
                _write_staging_anchor(
                    anchor_fd,
                    "WRITTEN",
                    owner_nonce,
                    temp_name,
                    f"{staging_stat.st_dev}:{staging_stat.st_ino}",
                    f"{lock_stat.st_dev}:{lock_stat.st_ino}",
                )
                os.fsync(parent_fd)
        finally:
            pass
        os.link(Path(temp_name).name, token_path.name, src_dir_fd=parent_fd, dst_dir_fd=parent_fd, follow_symlinks=False)
        token_created = True
        token_stat = os.stat(token_path.name, dir_fd=parent_fd, follow_symlinks=False)
        token_identity = (token_stat.st_dev, token_stat.st_ino)
        if token_stat.st_nlink != 2:
            raise LockBoundaryError("token hardlink identity is not bound to staging")
        _write_staging_anchor(
            anchor_fd,
            "LINKED",
            owner_nonce,
            temp_name,
            f"{staging_identity[0]}:{staging_identity[1]}",
            f"{lock_stat.st_dev}:{lock_stat.st_ino}",
            f"{token_identity[0]}:{token_identity[1]}",
        )
        os.fsync(parent_fd)
        _token_entry_from_dir(parent_fd, token_path.name, expected_nlink=2)
        _wait_acquire_gate("TSURI_TITLE_EXTERIOR_LOCK_AFTER_TOKEN_GATE")
        outcome = "linked_success"
        print(f"{owner_pid}\t{owner_token}\t{lock_stat.st_dev}:{lock_stat.st_ino}\t{token_stat.st_dev}:{token_stat.st_ino}")
        return 0
    except (OSError, subprocess.SubprocessError) as error:
        outcome = "failed"
        rollback_owned_lock(lock_identity if lock_created else None)
        raise LockBoundaryError(f"evidence lock acquisition failed: {error}") from error
    except LockBoundaryError:
        outcome = "failed"
        rollback_owned_lock(lock_identity if lock_created else None)
        raise
    finally:
        primary_active = sys.exc_info()[0] is not None
        cleanup_error: Exception | None = None
        try:
            if outcome in {"failed", "linked_success"}:
                try:
                    if parent_fd >= 0 and temp_name and not _remove_owned_token_staging_temp(
                        parent_fd,
                        token_path,
                        owner_nonce,
                        staging_identity,
                        staging_anchor,
                        anchor_identity,
                        preserve_published_token=outcome == "linked_success",
                    ):
                        cleanup_error = LockBoundaryError("staging cleanup identity is no longer provable")
                    if cleanup_error is None and parent_fd >= 0 and staging_anchor is not None and anchor_identity is not None and not _remove_exact_entry(
                        parent_fd, staging_anchor.name, anchor_identity, os.getuid(), 1
                    ):
                        cleanup_error = LockBoundaryError("staging lease cleanup identity is no longer provable")
                except Exception as error:
                    cleanup_error = error
        finally:
            if parent_fd >= 0:
                os.close(parent_fd)
            if lock_fd >= 0:
                os.close(lock_fd)
            if staging_fd >= 0:
                os.close(staging_fd)
            if anchor_fd >= 0:
                os.close(anchor_fd)
            _unlock_mutex(mutex_fd)
        if cleanup_error is not None and not primary_active:
            raise cleanup_error


def rollback_acquired_lock(
    lock_path: Path,
    token_path: Path,
    mutex_path: Path,
    owner_pid: str,
    owner_nonce: str,
    staging_anchor: Path | None = None,
    staging_anchor_identity: str | None = None,
) -> bool:
    """Remove only a just-acquired lock owned by the direct caller.

    This path intentionally does not consume the try-acquire stdout.  It is
    used when that output cannot be parsed, so the helper proves ownership
    from the direct-child relationship, lock content, token type, and both
    path/fd inode snapshots while holding the companion mutex.
    """

    if not owner_pid.isdigit() or int(owner_pid) != os.getppid():
        raise LockBoundaryError("evidence lock rollback requires its direct caller pid")
    if not _valid_owner_nonce(owner_nonce):
        raise LockBoundaryError("evidence lock rollback requires the exact owner nonce")
    if staging_anchor is None or not staging_anchor_identity:
        raise LockBoundaryError("durable staging anchor identity is required for rollback")
    mutex_fd = _lock_mutex(mutex_path)
    lock_fd = -1
    try:
        parent_fd = _MUTEX_PARENT_FDS.get(mutex_fd)
        if parent_fd is None:
            raise LockBoundaryError("evidence lock rollback parent handle is unavailable")
        anchor_identity = None
        if staging_anchor is not None and not staging_anchor_identity:
            return False
        if staging_anchor_identity:
            try:
                anchor_identity = tuple(int(part) for part in staging_anchor_identity.split(":", 1))
            except (ValueError, TypeError):
                return False
        staging_name = f".{token_path.name}.{owner_nonce}.pending"
        missing = True
        for entry_name in (lock_path.name, token_path.name, staging_name, staging_anchor.name):
            try:
                os.stat(entry_name, dir_fd=parent_fd, follow_symlinks=False)
            except FileNotFoundError:
                continue
            except OSError:
                missing = False
                break
            else:
                missing = False
                break
        if missing:
            return True
        if not _remove_owned_token_staging_temp(parent_fd, token_path, owner_nonce, None, staging_anchor, anchor_identity):
            return False
        try:
            lock_path_stat = os.stat(lock_path.name, dir_fd=parent_fd, follow_symlinks=False)
        except FileNotFoundError:
            try:
                token_path_stat, token_value = _token_entry_from_dir(parent_fd, token_path.name)
            except FileNotFoundError:
                if staging_anchor is not None and anchor_identity is not None and not _remove_exact_entry(
                    parent_fd, staging_anchor.name, anchor_identity, os.getuid()
                ):
                    return False
                return True
            except (LockBoundaryError, OSError, UnicodeError):
                return False
            if (
                token_value != owner_nonce
                or not stat.S_ISREG(token_path_stat.st_mode)
                or token_path_stat.st_uid != os.getuid()
                or stat.S_IMODE(token_path_stat.st_mode) != 0o600
                or token_path_stat.st_nlink != 1
            ):
                return False
            if not _remove_exact_entry(
                parent_fd,
                token_path.name,
                (token_path_stat.st_dev, token_path_stat.st_ino),
                os.getuid(),
                1,
            ):
                return False
            os.fsync(parent_fd)
            if staging_anchor is not None and anchor_identity is not None and not _remove_exact_entry(
                parent_fd, staging_anchor.name, anchor_identity, os.getuid()
            ):
                return False
            return True
        if not stat.S_ISREG(lock_path_stat.st_mode) or lock_path_stat.st_uid != os.getuid():
            return False
        lock_fd = os.open(
            lock_path.name,
            os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_CLOEXEC", 0),
            dir_fd=parent_fd,
        )
        lock_fd_stat = os.fstat(lock_fd)
        if (
            not stat.S_ISREG(lock_fd_stat.st_mode)
            or lock_fd_stat.st_uid != os.getuid()
            or stat.S_IMODE(lock_fd_stat.st_mode) & 0o022
            or lock_fd_stat.st_nlink != 1
            or (lock_fd_stat.st_dev, lock_fd_stat.st_ino) != (lock_path_stat.st_dev, lock_path_stat.st_ino)
        ):
            return False
        lock_owner = os.pread(lock_fd, 4096, 0).decode("utf-8").strip()
        if lock_owner != owner_pid:
            return False

        token_path_stat: os.stat_result | None
        token_value: str | None
        try:
            token_path_stat, token_value = _token_entry_from_dir(parent_fd, token_path.name)
        except FileNotFoundError:
            token_path_stat, token_value = None, None
        except (LockBoundaryError, OSError, UnicodeError):
            return False
        if token_value is not None and (
            token_value != owner_nonce
        ):
            return False

        current_lock_path_stat = os.stat(lock_path.name, dir_fd=parent_fd, follow_symlinks=False)
        if (current_lock_path_stat.st_dev, current_lock_path_stat.st_ino) != (
            lock_fd_stat.st_dev,
            lock_fd_stat.st_ino,
        ):
            return False
        if token_path_stat is None:
            try:
                os.stat(token_path.name, dir_fd=parent_fd, follow_symlinks=False)
            except FileNotFoundError:
                pass
            else:
                return False
        else:
            current_token_path_stat = os.stat(token_path.name, dir_fd=parent_fd, follow_symlinks=False)
            if (current_token_path_stat.st_dev, current_token_path_stat.st_ino) != (
                token_path_stat.st_dev,
                token_path_stat.st_ino,
            ):
                return False

        if token_path_stat is not None:
            if not _remove_exact_entry(
                parent_fd,
                token_path.name,
                (token_path_stat.st_dev, token_path_stat.st_ino),
                os.getuid(),
                1,
            ):
                return False
        final_lock_path_stat = os.stat(lock_path.name, dir_fd=parent_fd, follow_symlinks=False)
        final_lock_owner = os.pread(lock_fd, 4096, 0).decode("utf-8").strip()
        if (final_lock_path_stat.st_dev, final_lock_path_stat.st_ino) != (
            lock_fd_stat.st_dev,
            lock_fd_stat.st_ino,
        ) or final_lock_owner != owner_pid:
            return False
        if not _remove_exact_entry(
            parent_fd,
            lock_path.name,
            (lock_fd_stat.st_dev, lock_fd_stat.st_ino),
            os.getuid(),
            1,
        ):
            return False
        if staging_anchor is not None and anchor_identity is not None and not _remove_exact_entry(
            parent_fd, staging_anchor.name, anchor_identity, os.getuid()
        ):
            return False
        return True
    except (FileNotFoundError, OSError, UnicodeError):
        return False
    finally:
        if lock_fd >= 0:
            os.close(lock_fd)
        _unlock_mutex(mutex_fd)


def _same_identity_under_mutex(
    lock_path: Path,
    token_path: Path,
    lock_fd: int,
    expected_pid: str,
    expected_token: str,
    expected_inode: str,
    expected_token_inode: str,
) -> None:
    _same_identity(lock_path, token_path, lock_fd, expected_pid, expected_token, expected_inode, expected_token_inode)


def _ancestor_contains(pid: int) -> bool:
    current = os.getppid()
    seen: set[int] = set()
    while current > 1 and current not in seen:
        if current == pid:
            return True
        seen.add(current)
        try:
            current = int(
                __import__("subprocess").check_output(
                    ["ps", "-o", "ppid=", "-p", str(current)],
                    text=True,
                    stderr=__import__("subprocess").DEVNULL,
                ).strip()
            )
        except (ValueError, OSError, __import__("subprocess").CalledProcessError):
            return False
    return False


def _same_identity(
    lock_path: Path,
    token_path: Path,
    lock_fd: int,
    expected_pid: str,
    expected_token: str,
    expected_inode: str,
    expected_token_inode: str,
) -> None:
    token_fd = -1
    try:
        lock_stat = os.fstat(lock_fd)
        token_fd = os.open(token_path, os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_CLOEXEC", 0))
        token_stat = os.fstat(token_fd)
        if (
            not stat.S_ISREG(token_stat.st_mode)
            or token_stat.st_uid != os.getuid()
            or stat.S_IMODE(token_stat.st_mode) != 0o600
        ):
            raise LockBoundaryError("evidence lock token is not an owned 0600 regular file")
        lock_path_stat = os.stat(lock_path, follow_symlinks=False)
        token_path_stat = os.stat(token_path, follow_symlinks=False)
        if (lock_path_stat.st_dev, lock_path_stat.st_ino) != (lock_stat.st_dev, lock_stat.st_ino):
            raise LockBoundaryError("evidence lock path entry changed before atomic operation")
        if (token_path_stat.st_dev, token_path_stat.st_ino) != (token_stat.st_dev, token_stat.st_ino):
            raise LockBoundaryError("evidence lock token entry changed before atomic operation")
        current_pid = os.pread(lock_fd, 4096, 0).decode("utf-8").strip()
        current_token = os.pread(token_fd, 4096, 0).decode("utf-8").strip()
    except (OSError, UnicodeError) as error:
        raise LockBoundaryError("evidence lock owner/token became unavailable before atomic replace") from error
    finally:
        if token_fd >= 0:
            os.close(token_fd)
    if (
        f"{lock_stat.st_dev}:{lock_stat.st_ino}" != expected_inode
        or f"{token_stat.st_dev}:{token_stat.st_ino}" != expected_token_inode
        or current_pid != expected_pid
        or current_token != expected_token
        or not expected_pid.isdigit()
        or not _ancestor_contains(int(expected_pid))
    ):
        raise LockBoundaryError("evidence lock owner/token/inode/ancestor changed before atomic replace")


def _assert_stable_publish_directory(
    directory_fd: int,
    directory_path: Path,
    expected_chain: tuple[tuple[str, str], ...],
) -> None:
    _assert_stable_directory_chain(directory_fd, directory_path, expected_chain)


def _assert_stable_publish_source(
    source_fd: int,
    source_dir_fd: int,
    source_name: str,
    expected_source: os.stat_result,
) -> None:
    fd_stat = os.fstat(source_fd)
    try:
        path_stat = os.stat(source_name, dir_fd=source_dir_fd, follow_symlinks=False)
    except OSError as error:
        raise LockBoundaryError("atomic publish source path became unavailable") from error
    expected_identity = (expected_source.st_dev, expected_source.st_ino)
    if (
        not stat.S_ISREG(fd_stat.st_mode)
        or fd_stat.st_uid != expected_source.st_uid
        or stat.S_IMODE(fd_stat.st_mode) != stat.S_IMODE(expected_source.st_mode)
        or (fd_stat.st_dev, fd_stat.st_ino) != expected_identity
        or not stat.S_ISREG(path_stat.st_mode)
        or path_stat.st_uid != expected_source.st_uid
        or stat.S_IMODE(path_stat.st_mode) != stat.S_IMODE(expected_source.st_mode)
        or (path_stat.st_dev, path_stat.st_ino) != expected_identity
    ):
        raise LockBoundaryError("atomic publish source identity changed before rename")


def atomic_replace(
    source: Path,
    target: Path,
    lock_path: Path,
    token_path: Path,
    expected_pid: str,
    expected_token: str,
    expected_inode: str,
    expected_token_inode: str,
    gate: Path | None = None,
    mutex_path: Path | None = None,
    critical_gate: Path | None = None,
    critical_ready: Path | None = None,
    after_capture_gate: Path | None = None,
    after_capture_ready: Path | None = None,
    timeout_seconds: float = 30.0,
    source_dir_fd: int | None = None,
    target_dir_fd: int | None = None,
    source_name: str | None = None,
    target_name: str | None = None,
    target_dir_path: Path | None = None,
    expected_target_dir_inode: str | None = None,
    expected_target_dir_chain: tuple[tuple[str, str], ...] | None = None,
) -> None:
    """Publish under the companion mutex for cooperating local QA helpers.

    Direct namespace mutators outside the helper contract are out of scope;
    stale entries, symlinks, and competing cooperating writers fail closed.
    """

    nofollow = getattr(os, "O_NOFOLLOW", 0)
    if (
        source_dir_fd is None
        or target_dir_fd is None
        or not source_name
        or not target_name
        or target_dir_path is None
        or expected_target_dir_inode is None
        or expected_target_dir_chain is None
    ):
        raise LockBoundaryError("atomic publish requires stable source/target directory handles")
    if expected_target_dir_chain[-1][1] != expected_target_dir_inode:
        raise LockBoundaryError("atomic publish target directory identity snapshot is inconsistent")
    source_fd = -1
    capture_fd = -1
    capture_name = ""
    try:
        try:
            source_fd = os.open(
                source_name,
                os.O_RDONLY | nofollow | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_CLOEXEC", 0),
                dir_fd=source_dir_fd,
            )
            source_stat = os.fstat(source_fd)
        except OSError as error:
            raise LockBoundaryError("atomic publish source became unavailable through its stable directory") from error
        if not stat.S_ISREG(source_stat.st_mode):
            raise LockBoundaryError("atomic publish source is not a regular file")
        if lock_path.is_symlink() or token_path.is_symlink():
            raise LockBoundaryError("evidence lock path or token is a symlink")
        if token_path != _default_token_path(lock_path):
            raise LockBoundaryError("evidence lock token path must be lock-path.owner_token")
        mutex_path = _default_mutex_path(lock_path)
        if gate is not None:
            # Do not hold the lock inode while a test barrier is waiting. Holding
            # flock here would block the new owner that the barrier is intended to
            # admit, deadlocking the old writer before the final revalidation.
            deadline = time.monotonic() + timeout_seconds
            while gate.exists() or gate.is_symlink():
                if time.monotonic() >= deadline:
                    raise LockBoundaryError("atomic publish barrier gate timed out")
                time.sleep(0.05)
        mutex_fd = _lock_mutex(mutex_path)
        lock_fd = -1
        try:
            try:
                lock_fd = os.open(lock_path, os.O_RDONLY | nofollow | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_CLOEXEC", 0))
            except OSError as error:
                raise LockBoundaryError("evidence lock owner/token became unavailable before atomic replace") from error
            fcntl.flock(lock_fd, fcntl.LOCK_EX)
            _same_identity(
                lock_path,
                token_path,
                lock_fd,
                expected_pid,
                expected_token,
                expected_inode,
                expected_token_inode,
            )
            if gate is not None:
                # The lock may have been replaced while the gate was held. Also
                # reject a gate that was recreated during the final boundary.
                if gate.exists() or gate.is_symlink():
                    raise LockBoundaryError("atomic publish barrier gate was recreated before atomic replace")
                _same_identity(
                    lock_path,
                    token_path,
                    lock_fd,
                    expected_pid,
                    expected_token,
                    expected_inode,
                    expected_token_inode,
                )
            if critical_gate is not None:
                gate_parent = critical_gate.parent
                if (
                    critical_gate.is_symlink()
                    or not critical_gate.is_file()
                    or gate_parent.resolve(strict=True) != gate_parent
                    or gate_parent.parent != Path("/private/tmp")
                    or not gate_parent.name.startswith("tsuri_title_")
                    or os.stat(gate_parent, follow_symlinks=False).st_uid != os.getuid()
                ):
                    raise LockBoundaryError("atomic critical gate is not an owned fixture file")
                if critical_ready is not None:
                    _create_fixture_marker(critical_ready)
                # This hook is test-only and is deliberately inside the shared
                # companion mutex.  A competing acquire/release cannot cross this
                # point until the gate is released, which proves that the final
                # identity check and replace share one critical section.
                deadline = time.monotonic() + timeout_seconds
                while critical_gate.exists() or critical_gate.is_symlink():
                    if time.monotonic() >= deadline:
                        raise LockBoundaryError("atomic critical barrier gate timed out")
                    time.sleep(0.05)
                _same_identity(
                    lock_path,
                    token_path,
                    lock_fd,
                    expected_pid,
                    expected_token,
                    expected_inode,
                    expected_token_inode,
                )
            _assert_stable_publish_directory(target_dir_fd, target_dir_path, expected_target_dir_chain)
            source_dir_stat = os.fstat(source_dir_fd)
            target_dir_stat = os.fstat(target_dir_fd)
            if (
                (source_dir_stat.st_dev, source_dir_stat.st_ino)
                != (target_dir_stat.st_dev, target_dir_stat.st_ino)
                or f"{target_dir_stat.st_dev}:{target_dir_stat.st_ino}" != expected_target_dir_inode
            ):
                raise LockBoundaryError("atomic publish requires one stable source/target directory")
            _assert_stable_publish_source(source_fd, source_dir_fd, source_name, source_stat)
            capture_name = f".{source_name}.atomic.{os.getpid()}.{secrets.token_hex(8)}"
            _rename_noreplace(source_name, source_dir_fd, capture_name, source_dir_fd)
            capture_fd = os.open(
                capture_name,
                os.O_RDONLY | nofollow | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_CLOEXEC", 0),
                dir_fd=source_dir_fd,
            )
            _assert_stable_publish_source(capture_fd, source_dir_fd, capture_name, source_stat)
            if after_capture_gate is not None:
                if after_capture_ready is None:
                    raise LockBoundaryError("atomic after-capture gate requires a ready marker")
                _validate_fixture_gate(after_capture_gate)
                _create_fixture_marker(after_capture_ready)
                deadline = time.monotonic() + timeout_seconds
                while after_capture_gate.exists() or after_capture_gate.is_symlink():
                    if time.monotonic() >= deadline:
                        raise LockBoundaryError("atomic after-capture barrier gate timed out")
                    time.sleep(0.05)
                _same_identity(
                    lock_path,
                    token_path,
                    lock_fd,
                    expected_pid,
                    expected_token,
                    expected_inode,
                    expected_token_inode,
                )
                _assert_stable_publish_directory(target_dir_fd, target_dir_path, expected_target_dir_chain)
                _assert_stable_publish_source(capture_fd, source_dir_fd, capture_name, source_stat)
            os.rename(capture_name, target_name, src_dir_fd=source_dir_fd, dst_dir_fd=target_dir_fd)
            capture_name = ""
            os.fsync(target_dir_fd)
            _assert_stable_publish_directory(target_dir_fd, target_dir_path, expected_target_dir_chain)
        except (OSError, LockBoundaryError) as error:
            if isinstance(error, LockBoundaryError):
                raise
            raise LockBoundaryError(f"atomic evidence replace failed: {error}") from error
        finally:
            if lock_fd >= 0:
                os.close(lock_fd)
            _unlock_mutex(mutex_fd)
    finally:
        if capture_fd >= 0:
            os.close(capture_fd)
        if source_fd >= 0:
            os.close(source_fd)


def _open_marker_quarantine(
    parent_fd: int,
    quarantine_name: str,
    created_stat: os.stat_result,
) -> int:
    """Open and bind one newly-created 0700 quarantine directory."""

    nofollow = getattr(os, "O_NOFOLLOW", 0)
    if (
        not stat.S_ISDIR(created_stat.st_mode)
        or created_stat.st_uid != os.getuid()
        or stat.S_IMODE(created_stat.st_mode) != 0o700
    ):
        raise LockBoundaryError("barrier marker quarantine creation is not an owned 0700 directory")
    created_identity = (created_stat.st_dev, created_stat.st_ino)
    quarantine_fd = -1
    try:
        quarantine_fd = os.open(
            quarantine_name,
            os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | nofollow | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_CLOEXEC", 0),
            dir_fd=parent_fd,
        )
        fd_stat = os.fstat(quarantine_fd)
        path_stat = os.stat(quarantine_name, dir_fd=parent_fd, follow_symlinks=False)
        if (
            not stat.S_ISDIR(fd_stat.st_mode)
            or fd_stat.st_uid != os.getuid()
            or stat.S_IMODE(fd_stat.st_mode) != 0o700
            or (fd_stat.st_dev, fd_stat.st_ino) != created_identity
            or (path_stat.st_dev, path_stat.st_ino) != created_identity
        ):
            raise LockBoundaryError("barrier marker quarantine directory identity changed")
        return quarantine_fd
    except Exception:
        if quarantine_fd >= 0:
            os.close(quarantine_fd)
        raise


def _unlink_marker_entry(entry_dir_fd: int, entry_name: str) -> None:
    """Delete one already-bound marker entry through its held directory FD."""

    os.unlink(entry_name, dir_fd=entry_dir_fd)


def _rmdir_marker_quarantine(
    parent_fd: int,
    parent_path: Path,
    parent_identity: tuple[int, int],
    quarantine_fd: int,
    quarantine_name: str,
    quarantine_identity: tuple[int, int],
) -> None:
    """Remove a verified empty quarantine directory, or fail closed."""

    current_parent = os.fstat(parent_fd)
    parent_path_stat = os.stat(parent_path, follow_symlinks=False)
    current_quarantine = os.fstat(quarantine_fd)
    quarantine_path_stat = os.stat(
        quarantine_name,
        dir_fd=parent_fd,
        follow_symlinks=False,
    )
    if (
        not stat.S_ISDIR(current_parent.st_mode)
        or current_parent.st_uid != os.getuid()
        or (current_parent.st_dev, current_parent.st_ino) != parent_identity
        or not stat.S_ISDIR(parent_path_stat.st_mode)
        or (parent_path_stat.st_dev, parent_path_stat.st_ino) != parent_identity
        or not stat.S_ISDIR(current_quarantine.st_mode)
        or current_quarantine.st_uid != os.getuid()
        or stat.S_IMODE(current_quarantine.st_mode) != 0o700
        or (current_quarantine.st_dev, current_quarantine.st_ino) != quarantine_identity
        or (quarantine_path_stat.st_dev, quarantine_path_stat.st_ino) != quarantine_identity
    ):
        raise LockBoundaryError("barrier marker parent or quarantine identity changed before rmdir")
    os.rmdir(quarantine_name, dir_fd=parent_fd)


def safe_remove_marker(
    marker: Path,
    expected_dev_inode: str,
    expected_uid: int,
    expected_content: bytes,
) -> None:
    """Remove one marker for a cooperating helper in its run-owned fixture root.

    A non-cooperating same-UID mutator racing the final POSIX syscall is outside
    this contract; stale entries, symlinks, and cooperating helper conflicts
    fail closed without deleting a replacement.
    """

    parent = marker.parent
    name = marker.name
    if not name or "/" in name:
        raise LockBoundaryError("barrier marker must use a simple basename")
    nofollow = getattr(os, "O_NOFOLLOW", 0)
    parent_fd = -1
    marker_fd = -1
    quarantine_fd = -1
    entry_fd = -1
    quarantine_created = False
    moved = False
    quarantine_name = f".{name}.owned.{os.getpid()}.{secrets.token_hex(8)}"
    capture_name = f"entry.{os.getpid()}.{secrets.token_hex(8)}"
    parent_identity: tuple[int, int] | None = None
    quarantine_identity: tuple[int, int] | None = None

    def read_marker(fd: int) -> tuple[os.stat_result, bytes]:
        os.lseek(fd, 0, os.SEEK_SET)
        entry_stat = os.fstat(fd)
        content = bytearray()
        while True:
            chunk = os.read(fd, 65536)
            if not chunk:
                break
            content.extend(chunk)
        return entry_stat, bytes(content)

    def validate_marker_entry(
        fd: int,
        entry_dir_fd: int,
        entry_name: str,
        expected_identity: tuple[int, int] | None,
    ) -> tuple[os.stat_result, bytes]:
        entry_stat, entry_content = read_marker(fd)
        path_stat = os.stat(entry_name, dir_fd=entry_dir_fd, follow_symlinks=False)
        identity = (entry_stat.st_dev, entry_stat.st_ino)
        if (
            not stat.S_ISREG(entry_stat.st_mode)
            or entry_stat.st_uid != expected_uid
            or stat.S_IMODE(entry_stat.st_mode) != 0o600
            or entry_stat.st_nlink != 1
            or (path_stat.st_dev, path_stat.st_ino) != identity
            or path_stat.st_nlink != 1
            or (expected_identity is not None and identity != expected_identity)
            or f"{entry_stat.st_dev}:{entry_stat.st_ino}" != expected_dev_inode
            or entry_content != expected_content
        ):
            raise LockBoundaryError("barrier marker entry identity/mode/content changed")
        return entry_stat, entry_content

    try:
        parent_fd = os.open(
            parent,
            os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | nofollow | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_CLOEXEC", 0),
        )
        parent_stat = os.fstat(parent_fd)
        parent_path_stat = os.stat(parent, follow_symlinks=False)
        parent_identity = (parent_stat.st_dev, parent_stat.st_ino)
        if (
            not stat.S_ISDIR(parent_stat.st_mode)
            or parent_stat.st_uid != os.getuid()
            or not stat.S_ISDIR(parent_path_stat.st_mode)
            or (parent_path_stat.st_dev, parent_path_stat.st_ino) != parent_identity
        ):
            raise LockBoundaryError("barrier marker parent directory identity changed")
        marker_fd = os.open(
            name,
            os.O_RDONLY | nofollow | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_CLOEXEC", 0),
            dir_fd=parent_fd,
        )
        marker_stat, marker_content = validate_marker_entry(marker_fd, parent_fd, name, None)
        if f"{marker_stat.st_dev}:{marker_stat.st_ino}" != expected_dev_inode:
            raise LockBoundaryError("barrier marker inode does not match saved identity")

        try:
            os.mkdir(quarantine_name, 0o700, dir_fd=parent_fd)
            quarantine_created = True
            created_stat = os.stat(quarantine_name, dir_fd=parent_fd, follow_symlinks=False)
            quarantine_fd = _open_marker_quarantine(parent_fd, quarantine_name, created_stat)
            quarantine_stat = os.fstat(quarantine_fd)
            quarantine_identity = (quarantine_stat.st_dev, quarantine_stat.st_ino)
            _rename_noreplace(name, parent_fd, capture_name, quarantine_fd)
            moved = True
            entry_fd = os.open(
                capture_name,
                os.O_RDONLY | nofollow | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_CLOEXEC", 0),
                dir_fd=quarantine_fd,
            )
            validate_marker_entry(entry_fd, quarantine_fd, capture_name, (marker_stat.st_dev, marker_stat.st_ino))
            try:
                validate_marker_entry(
                    entry_fd,
                    quarantine_fd,
                    capture_name,
                    (marker_stat.st_dev, marker_stat.st_ino),
                )
                _unlink_marker_entry(quarantine_fd, capture_name)
            except (OSError, LockBoundaryError, UnicodeError) as unlink_error:
                try:
                    validate_marker_entry(
                        entry_fd,
                        quarantine_fd,
                        capture_name,
                        (marker_stat.st_dev, marker_stat.st_ino),
                    )
                except (OSError, LockBoundaryError, UnicodeError) as status_error:
                    raise LockBoundaryError(
                        "barrier marker unlink outcome is ambiguous; quarantine retained"
                    ) from status_error
                try:
                    os.stat(name, dir_fd=parent_fd, follow_symlinks=False)
                except FileNotFoundError:
                    pass
                else:
                    raise LockBoundaryError(
                        "barrier marker unlink failed; replacement occupied original name"
                    ) from unlink_error
                try:
                    _rename_noreplace(capture_name, quarantine_fd, name, parent_fd)
                    restored_fd = os.open(
                        name,
                        os.O_RDONLY | nofollow | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_CLOEXEC", 0),
                        dir_fd=parent_fd,
                    )
                    try:
                        validate_marker_entry(restored_fd, parent_fd, name, (marker_stat.st_dev, marker_stat.st_ino))
                    finally:
                        os.close(restored_fd)
                    _rmdir_marker_quarantine(
                        parent_fd,
                        parent,
                        parent_identity,
                        quarantine_fd,
                        quarantine_name,
                        quarantine_identity,
                    )
                except (OSError, LockBoundaryError, UnicodeError) as restore_error:
                    raise LockBoundaryError(
                        "barrier marker unlink failed; quarantine retained"
                    ) from restore_error
                raise LockBoundaryError(
                    "barrier marker unlink failed; original marker restored"
                ) from unlink_error
            finally:
                os.close(entry_fd)
                entry_fd = -1
            try:
                _rmdir_marker_quarantine(
                    parent_fd,
                    parent,
                    parent_identity,
                    quarantine_fd,
                    quarantine_name,
                    quarantine_identity,
                )
            except (OSError, LockBoundaryError) as rmdir_error:
                raise LockBoundaryError(
                    "barrier marker removed; quarantine directory retained"
                ) from rmdir_error
        except (OSError, LockBoundaryError, UnicodeError):
            if quarantine_created and not moved and quarantine_fd >= 0:
                try:
                    _rmdir_marker_quarantine(
                        parent_fd,
                        parent,
                        parent_identity,
                        quarantine_fd,
                        quarantine_name,
                        quarantine_identity,
                    )
                except (OSError, LockBoundaryError):
                    pass
            raise
    finally:
        if entry_fd >= 0:
            os.close(entry_fd)
        if quarantine_fd >= 0:
            os.close(quarantine_fd)
        if marker_fd >= 0:
            os.close(marker_fd)
        if parent_fd >= 0:
            os.close(parent_fd)


def release_lock(
    lock_path: Path,
    token_path: Path,
    expected_pid: str,
    expected_token: str,
    expected_inode: str,
    expected_token_inode: str,
    mutex_path: Path | None = None,
) -> bool:
    """Release only the exact saved lock, under an inode lock."""

    nofollow = getattr(os, "O_NOFOLLOW", 0)
    mutex_path = _default_mutex_path(lock_path)
    mutex_fd = _lock_mutex(mutex_path)
    lock_fd = -1
    try:
        try:
            lock_fd = os.open(lock_path, os.O_RDONLY | nofollow | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_CLOEXEC", 0))
        except OSError:
            return False
        fcntl.flock(lock_fd, fcntl.LOCK_EX)
        _same_identity(
            lock_path,
            token_path,
            lock_fd,
            expected_pid,
            expected_token,
            expected_inode,
            expected_token_inode,
        )
        parent = lock_path.parent
        parent_fd = os.open(parent, os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | nofollow | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_CLOEXEC", 0))
        try:
            os.unlink(token_path.name, dir_fd=parent_fd)
            os.unlink(lock_path.name, dir_fd=parent_fd)
        finally:
            os.close(parent_fd)
        return True
    except (OSError, LockBoundaryError):
        return False
    finally:
        if lock_fd >= 0:
            os.close(lock_fd)
        _unlock_mutex(mutex_fd)


def _parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser()
    parser.add_argument("mode", choices=("try-acquire", "rollback-acquire", "acquire", "replace", "release"))
    parser.add_argument("--source", type=Path)
    parser.add_argument("--target", type=Path)
    parser.add_argument("--lock-path", type=Path, required=True)
    parser.add_argument("--token-path", type=Path)
    parser.add_argument("--expected-pid")
    parser.add_argument("--expected-token")
    parser.add_argument("--expected-inode")
    parser.add_argument("--expected-token-inode")
    parser.add_argument("--gate", type=Path)
    parser.add_argument("--critical-gate", type=Path)
    parser.add_argument("--critical-ready", type=Path)
    parser.add_argument("--after-capture-gate", type=Path)
    parser.add_argument("--after-capture-ready", type=Path)
    parser.add_argument("--mutex-path", type=Path)
    parser.add_argument("--owner-pid")
    parser.add_argument("--owner-nonce")
    parser.add_argument("--staging-anchor", type=Path)
    parser.add_argument("--staging-anchor-identity")
    return parser


def main() -> int:
    args = _parser().parse_args()
    expected_mutex_path = _default_mutex_path(args.lock_path)
    if args.mutex_path is not None and args.mutex_path != expected_mutex_path:
        print("evidence companion mutex must be lock-path.mutex", file=sys.stderr)
        return 125
    mutex_path = expected_mutex_path
    expected_token_path = _default_token_path(args.lock_path)
    if args.token_path is not None and args.token_path != expected_token_path:
        print("evidence lock token must be lock-path.owner_token", file=sys.stderr)
        return 125
    args.token_path = expected_token_path
    if args.mode in {"try-acquire", "acquire"}:
        if not args.owner_pid or not args.owner_nonce:
            print("atomic acquire requires owner pid", file=sys.stderr)
            return 2
        return acquire_lock_once(args.lock_path, args.token_path, mutex_path, args.owner_pid, args.owner_nonce, args.staging_anchor, args.staging_anchor_identity)
    if args.mode == "rollback-acquire":
        if not args.owner_pid or not args.owner_nonce:
            print("atomic acquire rollback requires owner pid", file=sys.stderr)
            return 2
        return 0 if rollback_acquired_lock(args.lock_path, args.token_path, mutex_path, args.owner_pid, args.owner_nonce, args.staging_anchor, args.staging_anchor_identity) else 125
    if args.mode == "replace":
        if args.source is None or args.target is None or any(value is None for value in (args.expected_pid, args.expected_token, args.expected_inode, args.expected_token_inode)):
            print("atomic replace requires source and target", file=sys.stderr)
            return 2
        source_dir_fd = -1
        target_dir_fd = -1
        try:
            source_dir_fd, _source_dir_chain = _open_stable_directory_chain(args.source.parent)
            target_dir_fd, target_dir_chain = _open_stable_directory_chain(args.target.parent)
            target_dir_inode = target_dir_chain[-1][1]
            atomic_replace(
                args.source,
                args.target,
                args.lock_path,
                args.token_path,
                args.expected_pid,
                args.expected_token,
                args.expected_inode,
                args.expected_token_inode,
                args.gate,
                mutex_path,
                args.critical_gate,
                args.critical_ready,
                args.after_capture_gate,
                args.after_capture_ready,
                source_dir_fd=source_dir_fd,
                target_dir_fd=target_dir_fd,
                source_name=args.source.name,
                target_name=args.target.name,
                target_dir_path=args.target.parent,
                expected_target_dir_inode=target_dir_inode,
                expected_target_dir_chain=target_dir_chain,
            )
            return 0
        finally:
            if target_dir_fd >= 0:
                os.close(target_dir_fd)
            if source_dir_fd >= 0:
                os.close(source_dir_fd)
    if any(value is None for value in (args.expected_pid, args.expected_token, args.expected_inode, args.expected_token_inode)):
        print("atomic release requires saved owner identity", file=sys.stderr)
        return 2
    return 0 if release_lock(
        args.lock_path,
        args.token_path,
        args.expected_pid,
        args.expected_token,
        args.expected_inode,
        args.expected_token_inode,
        mutex_path,
    ) else 125


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except (LockBoundaryError, OSError) as error:
        print(f"title exterior atomic boundary refused: {error}", file=sys.stderr)
        raise SystemExit(125)
