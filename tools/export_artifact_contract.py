#!/usr/bin/env python3
"""Fail-fast contracts for the distributable macOS pack and bundle."""

from __future__ import annotations

import argparse
import plistlib
import tempfile
from pathlib import Path


OLD_RESOURCE_MARKERS = (
	b"res://assets/icon.svg.import",
	b"res://.godot/imported/icon.svg-",
	b"res://assets/icon.svg",
)
NEW_ICON_MARKER = b"res://assets/product/tsuri_quest_product_icon.png"
EXPECTED_VERSION = "1.0.0"


def _read(path: Path) -> bytes:
    assert path.is_file() and not path.is_symlink(), f"artifact must be a regular file: {path}"
    return path.read_bytes()


def validate_pack(manifest: Path, pck: Path) -> None:
    manifest_bytes = _read(manifest)
    pck_bytes = _read(pck)
    for marker in OLD_RESOURCE_MARKERS:
        assert marker not in manifest_bytes, f"rejected old icon resource in pack manifest: {marker!r}"
        assert marker not in pck_bytes, f"rejected old icon resource in PCK: {marker!r}"
    assert NEW_ICON_MARKER in manifest_bytes, "new product icon missing from pack manifest"
    assert NEW_ICON_MARKER in pck_bytes, "new product icon missing from PCK"


def validate_bundle(app: Path) -> None:
    plist_path = app / "Contents" / "Info.plist"
    with plist_path.open("rb") as handle:
        info = plistlib.load(handle)
    assert info.get("CFBundleShortVersionString") == EXPECTED_VERSION, (
        f"CFBundleShortVersionString must be {EXPECTED_VERSION}: {info.get('CFBundleShortVersionString')!r}"
    )
    assert info.get("CFBundleVersion") == EXPECTED_VERSION, (
        f"CFBundleVersion must be {EXPECTED_VERSION}: {info.get('CFBundleVersion')!r}"
    )
    icon = app / "Contents" / "Resources" / "icon.icns"
    assert icon.is_file() and icon.stat().st_size > 0, f"new product ICNS missing: {icon}"


def self_test() -> int:
    with tempfile.TemporaryDirectory(prefix="tsuri_export_artifact_contract_") as temp_dir:
        root = Path(temp_dir)
        manifest = root / "release_pack_manifest.txt"
        pck = root / "product.pck"
        manifest.write_bytes(NEW_ICON_MARKER + b"\n")
        pck.write_bytes(b"PCK" + NEW_ICON_MARKER)
        validate_pack(manifest, pck)
        for label, payload_marker, expected_error_marker, candidate_kind in (
            ("manifest old source", b"res://assets/icon.svg\n", b"res://assets/icon.svg", "manifest"),
            ("PCK old import", b"res://assets/icon.svg.import", b"res://assets/icon.svg.import", "pck"),
            (
                "PCK old CTEX",
                b"res://.godot/imported/icon.svg-deadbeef",
                b"res://.godot/imported/icon.svg-",
                "pck",
            ),
        ):
            candidate = root / f"{label.replace(' ', '_')}.bin"
            candidate.write_bytes(NEW_ICON_MARKER + b"\n" + payload_marker)
            try:
                if candidate_kind == "manifest":
                    validate_pack(candidate, pck)
                else:
                    validate_pack(manifest, candidate)
            except AssertionError as error:
                assert expected_error_marker.decode() in str(error), (
                    f"negative export fixture did not fail for its old marker: {label}: {error}"
                )
            else:
                raise AssertionError(f"negative export fixture unexpectedly passed: {label}")

        app = root / "app.app"
        resources = app / "Contents" / "Resources"
        resources.mkdir(parents=True)
        (resources / "icon.icns").write_bytes(b"icns")
        plist = app / "Contents" / "Info.plist"
        def expect_bundle_failure(label: str) -> None:
            try:
                validate_bundle(app)
            except AssertionError:
                return
            raise AssertionError(f"negative Info.plist fixture unexpectedly passed: {label}")

        plist.write_bytes(
            plistlib.dumps(
                {"CFBundleShortVersionString": "1.0", "CFBundleVersion": EXPECTED_VERSION}
            )
        )
        expect_bundle_failure("short version mismatch")
        plist.write_bytes(
            plistlib.dumps(
                {"CFBundleShortVersionString": EXPECTED_VERSION, "CFBundleVersion": "1.0"}
            )
        )
        expect_bundle_failure("bundle version mismatch")
        (resources / "icon.icns").unlink()
        plist.write_bytes(
            plistlib.dumps(
                {"CFBundleShortVersionString": EXPECTED_VERSION, "CFBundleVersion": EXPECTED_VERSION}
            )
        )
        expect_bundle_failure("missing ICNS")
        (resources / "icon.icns").write_bytes(b"")
        expect_bundle_failure("empty ICNS")
        (resources / "icon.icns").write_bytes(b"icns")
        plist.write_bytes(plistlib.dumps({"CFBundleShortVersionString": EXPECTED_VERSION, "CFBundleVersion": EXPECTED_VERSION}))
        validate_bundle(app)
    print("export artifact contract self-test: ok")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--manifest", type=Path)
    parser.add_argument("--pck", type=Path)
    parser.add_argument("--app", action="append", type=Path, default=[])
    parser.add_argument("--self-test", action="store_true")
    args = parser.parse_args()
    if args.self_test:
        return self_test()
    if not args.manifest or not args.pck or not args.app:
        parser.error("--manifest, --pck, and at least one --app are required")
    validate_pack(args.manifest, args.pck)
    for app in args.app:
        validate_bundle(app)
    print(f"export artifact contract: pack/version/icon pass ({len(args.app)} bundles)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
