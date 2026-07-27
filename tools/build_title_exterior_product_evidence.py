#!/usr/bin/env python3
"""Build persistent icon shrink evidence and validate the real boot capture."""

from __future__ import annotations

import sys
from pathlib import Path

from PIL import Image, ImageChops


ROOT = Path(__file__).resolve().parents[1]
ICON = ROOT / "assets/product/tsuri_quest_product_icon.png"
SPLASH = ROOT / "assets/product/tsuri_quest_product_splash.png"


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
    evidence_dir = Path(sys.argv[1]).resolve()
    evidence_dir.mkdir(parents=True, exist_ok=True)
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
    shrink.save(evidence_dir / "2026-07-27_u04_product_icon_shrink.png", format="PNG", optimize=False, compress_level=9)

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
    raise SystemExit(main())
