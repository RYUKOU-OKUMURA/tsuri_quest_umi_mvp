#!/usr/bin/env python3
"""Persist same-state title before/after and shrink comparisons for U-04."""

from __future__ import annotations

import sys
from pathlib import Path

from PIL import Image, ImageDraw


STATES = (
    "normal",
    "empty",
    "occupied",
    "3slot",
    "difficulty",
    "overwrite",
    "storage_blocked",
    "invalid_artifact",
)


def _load(path: Path) -> Image.Image:
    image = Image.open(path).convert("RGB")
    if image.size != (1280, 720):
        raise ValueError(f"expected 1280x720: {path} -> {image.size}")
    return image


def _save_comparison(before: Image.Image, after: Image.Image, output: Path) -> None:
    canvas = Image.new("RGB", (2560, 720), (8, 20, 31))
    canvas.paste(before, (0, 0))
    canvas.paste(after, (1280, 0))
    canvas.save(output, format="PNG", optimize=False, compress_level=9)


def _save_shrink(before: Image.Image, after: Image.Image, output: Path) -> None:
    small_before = before.resize((640, 360), Image.Resampling.LANCZOS)
    small_after = after.resize((640, 360), Image.Resampling.LANCZOS)
    canvas = Image.new("RGB", (1280, 360), (8, 20, 31))
    canvas.paste(small_before, (0, 0))
    canvas.paste(small_after, (640, 0))
    canvas.save(output, format="PNG", optimize=False, compress_level=9)


def main() -> int:
    if len(sys.argv) != 2:
        print("usage: build_title_exterior_comparison.py <evidence-dir>", file=sys.stderr)
        return 2
    evidence_dir = Path(sys.argv[1]).resolve()
    evidence_dir.mkdir(parents=True, exist_ok=True)
    for state in STATES:
        before_path = evidence_dir / f"2026-07-27_u04_before_{state}.png"
        after_path = evidence_dir / f"2026-07-27_u04_after_{state}.png"
        if not before_path.is_file() or not after_path.is_file():
            print(f"missing same-state evidence: {state}", file=sys.stderr)
            return 1
        before = _load(before_path)
        after = _load(after_path)
        _save_comparison(before, after, evidence_dir / f"2026-07-27_u04_before_after_{state}.png")
        _save_shrink(before, after, evidence_dir / f"2026-07-27_u04_shrink_{state}.png")
    print(f"title_exterior_comparison: {len(STATES)} states persisted in {evidence_dir}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
