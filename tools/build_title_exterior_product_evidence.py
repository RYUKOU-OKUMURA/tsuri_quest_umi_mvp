#!/usr/bin/env python3
"""Build persistent icon shrink evidence and validate the real boot capture."""

from __future__ import annotations

import sys
import os
import subprocess
import time
import re
import signal
import secrets
import stat
from pathlib import Path

from PIL import Image, ImageChops

sys.path.insert(0, str(Path(__file__).resolve().parent))
from title_exterior_atomic_publish import atomic_replace, safe_remove_marker, LockBoundaryError


ROOT = Path(__file__).resolve().parents[1]
ICON = ROOT / "assets/product/tsuri_quest_product_icon.png"
SPLASH = ROOT / "assets/product/tsuri_quest_product_splash.png"


class _PublishSignal(Exception):
    def __init__(self, code: int) -> None:
        super().__init__(f"product evidence interrupted ({code})")
        self.code = code


def _handle_publish_signal(signum: int, _frame: object) -> None:
    raise _PublishSignal(129 if signum == signal.SIGHUP else 130 if signum == signal.SIGINT else 143)


def _is_owned_fixture_root(path: Path) -> bool:
    if os.environ.get("TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE") != "1":
        return False
    try:
        if path.is_symlink() or path.resolve() != path or path.parent != Path("/private/tmp"):
            return False
        return path.name.startswith("tsuri_title_") and path.stat().st_uid == os.getuid()
    except OSError:
        return False


def _is_owned_fixture_worktree(worktree: Path, fixture_root: Path) -> bool:
    if not _is_owned_fixture_root(fixture_root):
        return False
    try:
        if worktree.is_symlink() or not worktree.is_dir() or worktree.resolve() != worktree:
            return False
        fixture_root = fixture_root.resolve()
        return worktree == fixture_root or fixture_root in worktree.parents
    except OSError:
        return False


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


def _assert_inherited_lock_owner() -> None:
    owner_pid = os.environ.get("TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_PID", "")
    held = os.environ.get("TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_HELD", "0")
    if not owner_pid and held != "1":
        return
    lock_path = Path(os.environ.get(
        "TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR",
        "/private/tmp/tsuri_title_exterior_evidence_publish.lock",
    ))
    token_path = Path(f"{lock_path}.owner_token")
    expected_token = os.environ.get("TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_TOKEN", "")
    if not owner_pid.isdigit() or not lock_path.is_file() or lock_path.is_symlink() or not token_path.is_file() or token_path.is_symlink():
        raise RuntimeError("inherited evidence lock is missing or malformed")
    if lock_path.read_text(encoding="utf-8").strip() != owner_pid or token_path.read_text(encoding="utf-8").strip() != expected_token:
        raise RuntimeError("inherited evidence lock owner/token mismatch")
    if subprocess.run(["/usr/bin/shlock", "-f", str(lock_path)], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode != 0:
        raise RuntimeError("inherited evidence lock owner is not alive")
    current = os.getpid()
    owner = int(owner_pid)
    while current > 1:
        if current == owner:
            return
        try:
            current = int(subprocess.check_output(["ps", "-o", "ppid=", "-p", str(current)], text=True).strip())
        except (subprocess.CalledProcessError, ValueError):
            break
    raise RuntimeError("inherited evidence lock owner is not an ancestor")


def _lock_snapshot() -> dict[str, object] | None:
    owner_pid = os.environ.get("TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_PID", "")
    held = os.environ.get("TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_HELD", "0")
    if not owner_pid and held != "1":
        return None
    _assert_inherited_lock_owner()
    lock_path = Path(os.environ.get(
        "TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR",
        "/private/tmp/tsuri_title_exterior_evidence_publish.lock",
    ))
    token_path = Path(f"{lock_path}.owner_token")
    return {
        "lock_path": lock_path,
        "token_path": token_path,
        "mutex_path": Path(f"{lock_path}.mutex"),
        "owner_pid": owner_pid,
        "token": os.environ.get("TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_TOKEN", ""),
        "inode": f"{lock_path.stat().st_dev}:{lock_path.stat().st_ino}",
        "token_inode": f"{token_path.stat().st_dev}:{token_path.stat().st_ino}",
    }


def _assert_lock_snapshot(snapshot: dict[str, object] | None) -> None:
    if snapshot is None:
        return
    try:
        _assert_inherited_lock_owner()
        lock_path = snapshot["lock_path"]
        token_path = snapshot["token_path"]
        if f"{lock_path.stat().st_dev}:{lock_path.stat().st_ino}" != snapshot["inode"] or f"{token_path.stat().st_dev}:{token_path.stat().st_ino}" != snapshot["token_inode"]:
            raise RuntimeError("inherited evidence lock identity changed before product publish")
    except (OSError, RuntimeError) as error:
        if "product publish" in str(error):
            raise
        raise RuntimeError("inherited evidence lock became unavailable before product publish") from error


def _open_stable_evidence_dir(path: Path) -> tuple[int, str]:
    flags = os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_CLOEXEC", 0)
    parent_fd = -1
    directory_fd = -1
    try:
        parent_fd = os.open(path.parent, flags)
        parent_stat = os.fstat(parent_fd)
        parent_path_stat = os.stat(path.parent, follow_symlinks=False)
        if (parent_stat.st_dev, parent_stat.st_ino) != (parent_path_stat.st_dev, parent_path_stat.st_ino):
            raise RuntimeError("product evidence output parent identity changed while opening")
        try:
            directory_fd = os.open(path.name, flags, dir_fd=parent_fd)
        except FileNotFoundError:
            os.mkdir(path.name, 0o755, dir_fd=parent_fd)
            os.fsync(parent_fd)
            directory_fd = os.open(path.name, flags, dir_fd=parent_fd)
    except OSError as error:
        if directory_fd >= 0:
            os.close(directory_fd)
        if parent_fd >= 0:
            os.close(parent_fd)
        raise RuntimeError("product evidence output directory could not be opened without following symlinks") from error
    except Exception:
        if directory_fd >= 0:
            os.close(directory_fd)
        if parent_fd >= 0:
            os.close(parent_fd)
        raise
    try:
        directory_stat = os.fstat(directory_fd)
        path_stat = os.stat(path.name, dir_fd=parent_fd, follow_symlinks=False)
        if (
            not stat.S_ISDIR(directory_stat.st_mode)
            or (directory_stat.st_dev, directory_stat.st_ino) != (path_stat.st_dev, path_stat.st_ino)
        ):
            raise RuntimeError("product evidence output directory identity changed while opening")
        return directory_fd, f"{directory_stat.st_dev}:{directory_stat.st_ino}"
    except Exception:
        if directory_fd >= 0:
            os.close(directory_fd)
        raise
    finally:
        if parent_fd >= 0:
            os.close(parent_fd)


def _assert_evidence_dir_identity(directory_fd: int, evidence_dir: Path, expected_inode: str) -> None:
    directory_stat = os.fstat(directory_fd)
    try:
        path_stat = os.stat(evidence_dir, follow_symlinks=False)
    except OSError as error:
        raise RuntimeError("product evidence output directory path became unavailable") from error
    if (
        f"{directory_stat.st_dev}:{directory_stat.st_ino}" != expected_inode
        or f"{path_stat.st_dev}:{path_stat.st_ino}" != expected_inode
    ):
        raise RuntimeError("product evidence output directory identity changed before or after publish")


def _create_temp_in_dir(directory_fd: int) -> tuple[int, str]:
    flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_CLOEXEC", 0)
    for _ in range(100):
        basename = f".title_exterior_product_shrink.{secrets.token_hex(8)}.png"
        try:
            return os.open(basename, flags, 0o600, dir_fd=directory_fd), basename
        except FileExistsError:
            continue
    raise RuntimeError("product evidence temporary file could not be created")


def _pause_before_replace() -> None:
    marker_name = os.environ.get("TSURI_TITLE_EXTERIOR_PRODUCT_BEFORE_REPLACE_MARKER", "")
    if not marker_name:
        return
    marker = Path(marker_name)
    gate = Path(os.environ.get("TSURI_TITLE_EXTERIOR_PRODUCT_BEFORE_REPLACE_GATE", ""))
    fixture_root_name = os.environ.get("TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT", "")
    if not fixture_root_name:
        raise RuntimeError("product publish pause requires an owned fixture root")
    fixture_root_raw = Path(fixture_root_name)
    fixture_root = Path(os.path.realpath(fixture_root_name))
    parent = Path(os.path.realpath(marker.parent))
    gate_parent = Path(os.path.realpath(gate.parent))
    if not _is_owned_fixture_root(fixture_root_raw) or fixture_root_raw != fixture_root or marker.parent != fixture_root or gate.parent != fixture_root or parent != fixture_root or gate_parent != fixture_root or not re.fullmatch(r"[A-Za-z0-9._-]+", marker.name) or not re.fullmatch(r"[A-Za-z0-9._-]+", gate.name) or marker.exists() or marker.is_symlink() or not gate.is_file() or gate.is_symlink():
        raise RuntimeError("product publish pause files are invalid")
    fd = os.open(marker, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
    os.close(fd)
    marker_stat = marker.lstat()
    try:
        for _ in range(600):
            if not gate.exists() and not gate.is_symlink():
                break
            time.sleep(0.05)
        else:
            raise RuntimeError("product publish pause gate timed out")
    finally:
        safe_remove_marker(marker, f"{marker_stat.st_dev}:{marker_stat.st_ino}", os.getuid(), b"")


def _pause_after_lock_check() -> tuple[Path, os.stat_result] | None:
    marker_name = os.environ.get("TSURI_TITLE_EXTERIOR_PRODUCT_AFTER_FINAL_CHECK_MARKER", "")
    if not marker_name:
        return None
    marker = Path(marker_name)
    gate = Path(os.environ.get("TSURI_TITLE_EXTERIOR_PRODUCT_AFTER_FINAL_CHECK_GATE", ""))
    fixture_root_name = os.environ.get("TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT", "")
    fixture_root_raw = Path(fixture_root_name)
    fixture_root = fixture_root_raw.resolve()
    if (
        not _is_owned_fixture_root(fixture_root_raw)
        or marker.parent != fixture_root
        or gate.parent != fixture_root
        or not re.fullmatch(r"[A-Za-z0-9._-]+", marker.name)
        or not re.fullmatch(r"[A-Za-z0-9._-]+", gate.name)
        or marker.exists()
        or marker.is_symlink()
        or not gate.is_file()
        or gate.is_symlink()
    ):
        raise RuntimeError("product final-check barrier files are invalid")
    fd = os.open(marker, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
    os.close(fd)
    return marker, marker.lstat()


def _mean_difference(left: Image.Image, right: Image.Image) -> float:
    diff = ImageChops.difference(left.convert("RGB"), right.convert("RGB"))
    histogram = diff.histogram()
    total = sum(histogram)
    weighted = sum((index % 256) * count for index, count in enumerate(histogram))
    return weighted / max(1, total)


def main() -> int:
    if len(sys.argv) != 2:
        print("usage: build_title_exterior_product_evidence.py <evidence-dir>", file=sys.stderr)
        return 2
    lock_snapshot = _lock_snapshot()
    requested_evidence_dir = Path(sys.argv[1])
    if _has_symlink_component(requested_evidence_dir):
        raise RuntimeError("product evidence output path contains a symlink component")
    evidence_dir = requested_evidence_dir.resolve()
    canonical_evidence_dir = (ROOT / "docs/qa/evidence/title").resolve()
    configured_lock = Path(os.environ.get(
        "TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR",
        "/private/tmp/tsuri_title_exterior_evidence_publish.lock",
    )).resolve()
    fixture_root_for_lock = Path(os.environ.get("TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT", str(ROOT)))
    owned_fixture_worktree = _is_owned_fixture_worktree(ROOT, fixture_root_for_lock)
    fixture_root_physical = fixture_root_for_lock.resolve()
    evidence_inside_worktree = ROOT in evidence_dir.parents
    worktree_inside_fixture = ROOT == fixture_root_physical or fixture_root_physical in ROOT.parents
    if evidence_dir != canonical_evidence_dir and not (owned_fixture_worktree and evidence_inside_worktree and worktree_inside_fixture):
        raise RuntimeError("product evidence output must be the canonical directory or an owned fixture worktree directory")
    if evidence_dir == canonical_evidence_dir and not _is_owned_fixture_worktree(ROOT, fixture_root_for_lock) and configured_lock != Path("/private/tmp/tsuri_title_exterior_evidence_publish.lock"):
        raise RuntimeError("canonical repository product evidence cannot override the production evidence lock path")
    if evidence_dir == canonical_evidence_dir and lock_snapshot is None:
        raise RuntimeError("product evidence requires the inherited U-04 evidence lock for the canonical directory")
    evidence_dir_fd, evidence_dir_inode = _open_stable_evidence_dir(evidence_dir)
    with Image.open(ICON) as opened_icon:
        icon = opened_icon.convert("RGB")
    with Image.open(SPLASH) as opened_splash:
        splash = opened_splash.convert("RGB")
    assert icon.size == (1024, 1024) and splash.size == (1920, 1080)

    shrink = Image.new("RGB", (320, 160), (8, 20, 31))
    x = 12
    for size in (128, 64, 32):
        small = icon.resize((size, size), Image.Resampling.LANCZOS)
        shrink.paste(small, (x, (160 - size) // 2))
        x += size + 28
    product_target = evidence_dir / "2026-07-27_u04_product_icon_shrink.png"
    temp_fd, temp_basename = _create_temp_in_dir(evidence_dir_fd)
    preserve_temp = False
    barrier_info: tuple[Path, os.stat_result] | None = None
    try:
        with os.fdopen(temp_fd, "wb") as temp_stream:
            temp_fd = -1
            shrink.save(temp_stream, format="PNG", optimize=False, compress_level=9)
            temp_stream.flush()
            os.fsync(temp_stream.fileno())
        _assert_evidence_dir_identity(evidence_dir_fd, evidence_dir, evidence_dir_inode)
        _assert_lock_snapshot(lock_snapshot)
        _pause_before_replace()
        _assert_evidence_dir_identity(evidence_dir_fd, evidence_dir, evidence_dir_inode)
        _assert_lock_snapshot(lock_snapshot)
        barrier_info = _pause_after_lock_check()
        _assert_evidence_dir_identity(evidence_dir_fd, evidence_dir, evidence_dir_inode)
        if lock_snapshot is None:
            os.rename(
                temp_basename,
                product_target.name,
                src_dir_fd=evidence_dir_fd,
                dst_dir_fd=evidence_dir_fd,
            )
            os.fsync(evidence_dir_fd)
            _assert_evidence_dir_identity(evidence_dir_fd, evidence_dir, evidence_dir_inode)
        else:
            atomic_replace(
                evidence_dir / temp_basename,
                product_target,
                lock_snapshot["lock_path"],
                lock_snapshot["token_path"],
                str(lock_snapshot["owner_pid"]),
                str(lock_snapshot["token"]),
                str(lock_snapshot["inode"]),
                str(lock_snapshot["token_inode"]),
                Path(os.environ["TSURI_TITLE_EXTERIOR_PRODUCT_AFTER_FINAL_CHECK_GATE"])
                if barrier_info is not None else None,
                lock_snapshot["mutex_path"],
                source_dir_fd=evidence_dir_fd,
                target_dir_fd=evidence_dir_fd,
                source_name=temp_basename,
                target_name=product_target.name,
                target_dir_path=evidence_dir,
                expected_target_dir_inode=evidence_dir_inode,
            )
        if barrier_info is not None:
            safe_remove_marker(barrier_info[0], f"{barrier_info[1].st_dev}:{barrier_info[1].st_ino}", os.getuid(), b"")
            barrier_info = None
        temp_basename = ""
    except LockBoundaryError as error:
        preserve_temp = True
        raise RuntimeError("inherited evidence lock became unavailable before product publish") from error
    except RuntimeError as error:
        preserve_temp = "lock" in str(error) or "product publish pause" in str(error)
        raise
    finally:
        if barrier_info is not None:
            try:
                safe_remove_marker(barrier_info[0], f"{barrier_info[1].st_dev}:{barrier_info[1].st_ino}", os.getuid(), b"")
            except (OSError, LockBoundaryError):
                pass
        if temp_basename and not preserve_temp:
            try:
                os.unlink(temp_basename, dir_fd=evidence_dir_fd)
            except FileNotFoundError:
                pass
        if temp_fd >= 0:
            os.close(temp_fd)
        os.close(evidence_dir_fd)

    boot_capture = evidence_dir / "2026-07-27_u04_boot_splash_runtime.png"
    if not boot_capture.is_file():
        raise AssertionError(f"real boot splash capture missing: {boot_capture}")
    with Image.open(boot_capture) as opened_capture:
        capture = opened_capture.convert("RGB")
    if capture.size != (1280, 720):
        raise AssertionError(f"boot splash capture must be 1280x720: {capture.size}")
    expected = splash.resize((1280, 720), Image.Resampling.LANCZOS)
    difference = _mean_difference(capture, expected)
    if difference > 18.0:
        raise AssertionError(f"boot splash capture does not match configured product splash: mean difference={difference:.2f}")
    print("title_exterior_product_evidence: icon 128/64/32px shrink and real boot splash capture pass")
    print("title_exterior_product_evidence: source/product scales icon=0.8166x splash=1.1483x")
    return 0


if __name__ == "__main__":
    signal.signal(signal.SIGHUP, _handle_publish_signal)
    signal.signal(signal.SIGTERM, _handle_publish_signal)
    signal.signal(signal.SIGINT, _handle_publish_signal)
    try:
        raise SystemExit(main())
    except _PublishSignal as interrupted:
        raise SystemExit(interrupted.code)
    except RuntimeError as error:
        print(f"title_exterior_product_evidence: {error}", file=sys.stderr)
        raise SystemExit(125)
