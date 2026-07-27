#!/usr/bin/env python3
"""Validate the E11 product exterior wiring without launching the game."""

from __future__ import annotations

import re
from pathlib import Path

from PIL import Image


ROOT = Path(__file__).resolve().parents[1]
PROJECT = ROOT / "project.godot"
TITLE_SCRIPT = ROOT / "src/ui/title_screen.gd"
ICON = ROOT / "assets/product/tsuri_quest_product_icon.png"
SPLASH = ROOT / "assets/product/tsuri_quest_product_splash.png"


def _setting(text: str, key: str) -> str | None:
    match = re.search(rf'^config/{re.escape(key)}\s*=\s*"([^"]*)"$', text, flags=re.MULTILINE)
    return match.group(1) if match else None


def _boot_setting(text: str, key: str) -> str | None:
    match = re.search(rf'^boot_splash/{re.escape(key)}\s*=\s*(.+)$', text, flags=re.MULTILINE)
    return match.group(1).strip() if match else None


def main() -> int:
    project_text = PROJECT.read_text(encoding="utf-8")
    title_text = TITLE_SCRIPT.read_text(encoding="utf-8")
    expected = {
        "name": "釣りクエスト ～海釣り編～",
        "version": "1.0.0",
        "icon": "res://assets/product/tsuri_quest_product_icon.png",
    }
    errors: list[str] = []
    for key, value in expected.items():
        actual = _setting(project_text, key)
        if actual != value:
            errors.append(f"config/{key}: expected {value!r}, got {actual!r}")
    for key, value in {
        "image": '"res://assets/product/tsuri_quest_product_splash.png"',
        "bg_color": "Color(0.019608, 0.07451, 0.117647, 1)",
        "fullsize": "true",
        "show_image": "true",
        "use_filter": "true",
        "minimum_display_time": "1000",
    }.items():
        actual = _boot_setting(project_text, key)
        if actual != value:
            errors.append(f"boot_splash/{key}: expected {value!r}, got {actual!r}")
    for key, value in {
        "config/use_custom_user_dir": "true",
        "config/custom_user_dir_name": "tsuri_quest_umi",
    }.items():
        match = re.search(rf'^{re.escape(key)}\s*=\s*"?([^"\n]+)"?$', project_text, flags=re.MULTILINE)
        actual = match.group(1).strip() if match else None
        if actual != value:
            errors.append(f"{key}: protected namespace setting changed: {actual!r}")
    if '"v1.0.0 / Godot 4.7"' not in title_text:
        errors.append("runtime title version text is not v1.0.0")
    release_manifest = ROOT / "tools/release_test_manifest.txt"
    if release_manifest.is_file():
        manifest_text = release_manifest.read_text(encoding="utf-8")
        for qa_only in ("title_exterior_boot_capture", "title_exterior_visual_qa_persist", "build_title_exterior_product_evidence"):
            if qa_only in manifest_text:
                errors.append(f"QA-only exterior tool must not enter release manifest: {qa_only}")
    for path, size in ((ICON, (1024, 1024)), (SPLASH, (1920, 1080))):
        if not path.is_file():
            errors.append(f"missing product asset: {path.relative_to(ROOT)}")
            continue
        with Image.open(path) as image:
            if image.size != size or image.mode != "RGB":
                errors.append(f"invalid product contract: {path.relative_to(ROOT)} {image.size}/{image.mode}")
    if errors:
        for error in errors:
            print(f"ERROR: {error}")
        return 1
    print("title_exterior_check: name/version/icon/splash/namespace/runtime all pass")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
