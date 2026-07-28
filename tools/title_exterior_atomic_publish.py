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
import fcntl
import os
import stat
import sys
import time
from pathlib import Path


class LockBoundaryError(RuntimeError):
    """Raised when the evidence lock is no longer the saved owner."""


def _read_text(path: Path) -> str:
    return path.read_text(encoding="utf-8").strip()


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
    try:
        lock_stat = os.fstat(lock_fd)
        token_stat = os.lstat(token_path)
        if stat.S_ISLNK(token_stat.st_mode):
            raise LockBoundaryError("evidence lock token is a symlink")
        current_pid = _read_text(lock_path)
        current_token = _read_text(token_path)
    except (OSError, UnicodeError) as error:
        raise LockBoundaryError("evidence lock owner/token became unavailable before atomic replace") from error
    if (
        f"{lock_stat.st_ino}" != expected_inode
        or f"{token_stat.st_ino}" != expected_token_inode
        or current_pid != expected_pid
        or current_token != expected_token
        or not expected_pid.isdigit()
        or not _ancestor_contains(int(expected_pid))
    ):
        raise LockBoundaryError("evidence lock owner/token/inode/ancestor changed before atomic replace")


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
    timeout_seconds: float = 30.0,
) -> None:
    if source.is_symlink() or not source.is_file():
        raise LockBoundaryError(f"atomic publish source is not a regular file: {source}")
    if lock_path.is_symlink() or token_path.is_symlink():
        raise LockBoundaryError("evidence lock path or token is a symlink")
    nofollow = getattr(os, "O_NOFOLLOW", 0)
    if gate is not None:
        # Do not hold the lock inode while a test barrier is waiting. Holding
        # flock here would block the new owner that the barrier is intended to
        # admit, deadlocking the old writer before the final revalidation.
        deadline = time.monotonic() + timeout_seconds
        while gate.exists() or gate.is_symlink():
            if time.monotonic() >= deadline:
                raise LockBoundaryError("atomic publish barrier gate timed out")
            time.sleep(0.05)
    try:
        lock_fd = os.open(lock_path, os.O_RDONLY | nofollow)
    except OSError as error:
        raise LockBoundaryError("evidence lock owner/token became unavailable before atomic replace") from error
    try:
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
        os.replace(source, target)
    except (OSError, LockBoundaryError) as error:
        if isinstance(error, LockBoundaryError):
            raise
        raise LockBoundaryError(f"atomic evidence replace failed: {error}") from error
    finally:
        os.close(lock_fd)


def safe_remove_marker(
    marker: Path,
    expected_dev_inode: str,
    expected_uid: int,
    expected_content: bytes,
) -> None:
    """Quarantine and remove only the exact marker inode/content."""

    parent = marker.parent
    name = marker.name
    if not name or "/" in name:
        raise LockBoundaryError("barrier marker must use a simple basename")
    nofollow = getattr(os, "O_NOFOLLOW", 0)
    parent_fd = os.open(parent, os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | nofollow)
    quarantine_name = f".{name}.owned.{os.getpid()}"
    try:
        os.mkdir(quarantine_name, 0o700, dir_fd=parent_fd)
        quarantine_fd = os.open(
            quarantine_name,
            os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | nofollow,
            dir_fd=parent_fd,
        )
        try:
            marker_fd = os.open(name, os.O_RDONLY | nofollow, dir_fd=parent_fd)
            try:
                marker_stat = os.fstat(marker_fd)
                content = b""
                while True:
                    chunk = os.read(marker_fd, 65536)
                    if not chunk:
                        break
                    content += chunk
                if (
                    f"{marker_stat.st_dev}:{marker_stat.st_ino}" != expected_dev_inode
                    or marker_stat.st_uid != expected_uid
                    or content != expected_content
                ):
                    raise LockBoundaryError("barrier marker identity/content changed")
            finally:
                os.close(marker_fd)
            os.rename(name, "marker", src_dir_fd=parent_fd, dst_dir_fd=quarantine_fd)
            moved_fd = os.open("marker", os.O_RDONLY | nofollow, dir_fd=quarantine_fd)
            try:
                moved_stat = os.fstat(moved_fd)
                moved_content = b""
                while True:
                    chunk = os.read(moved_fd, 65536)
                    if not chunk:
                        break
                    moved_content += chunk
                if (
                    f"{moved_stat.st_dev}:{moved_stat.st_ino}" != expected_dev_inode
                    or moved_stat.st_uid != expected_uid
                    or moved_content != expected_content
                ):
                    raise LockBoundaryError("barrier marker quarantine identity/content changed")
            finally:
                os.close(moved_fd)
            os.unlink("marker", dir_fd=quarantine_fd)
        finally:
            os.close(quarantine_fd)
        os.rmdir(quarantine_name, dir_fd=parent_fd)
    except (OSError, LockBoundaryError):
        # Keep the quarantined inode for diagnosis. Never unlink a replacement
        # now occupying the original name.
        raise
    finally:
        os.close(parent_fd)


def release_lock(
    lock_path: Path,
    token_path: Path,
    expected_pid: str,
    expected_token: str,
    expected_inode: str,
    expected_token_inode: str,
) -> bool:
    """Release only the exact saved lock, under an inode lock."""

    nofollow = getattr(os, "O_NOFOLLOW", 0)
    try:
        lock_fd = os.open(lock_path, os.O_RDONLY | nofollow)
    except OSError:
        return False
    try:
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
        parent_fd = os.open(parent, os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | nofollow)
        try:
            os.unlink(token_path.name, dir_fd=parent_fd)
            os.unlink(lock_path.name, dir_fd=parent_fd)
        finally:
            os.close(parent_fd)
        return True
    except (OSError, LockBoundaryError):
        return False
    finally:
        os.close(lock_fd)


def _parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser()
    parser.add_argument("mode", choices=("replace", "release"))
    parser.add_argument("--source", type=Path)
    parser.add_argument("--target", type=Path)
    parser.add_argument("--lock-path", type=Path, required=True)
    parser.add_argument("--token-path", type=Path, required=True)
    parser.add_argument("--expected-pid", required=True)
    parser.add_argument("--expected-token", required=True)
    parser.add_argument("--expected-inode", required=True)
    parser.add_argument("--expected-token-inode", required=True)
    parser.add_argument("--gate", type=Path)
    return parser


def main() -> int:
    args = _parser().parse_args()
    if args.mode == "replace":
        if args.source is None or args.target is None:
            print("atomic replace requires source and target", file=sys.stderr)
            return 2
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
        )
        return 0
    return 0 if release_lock(
        args.lock_path,
        args.token_path,
        args.expected_pid,
        args.expected_token,
        args.expected_inode,
        args.expected_token_inode,
    ) else 125


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except (LockBoundaryError, OSError) as error:
        print(f"title exterior atomic boundary refused: {error}", file=sys.stderr)
        raise SystemExit(125)
