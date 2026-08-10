#!/usr/bin/env python3
"""Black-box negative-path tests for validate_visual_qa_images.py."""

from __future__ import annotations

import subprocess
import sys
import tempfile
from pathlib import Path

from PIL import Image, ImageDraw


VALIDATOR = Path(__file__).with_name("validate_visual_qa_images.py")
VIEWPORT = (1280, 720)


def patterned_fixture(variant: int) -> Image.Image:
    small = Image.new("RGB", (16, 9))
    small.putdata(
        [
            (
                (x * 29 + y * 11 + variant * 37) % 256,
                (x * 7 + y * 41 + variant * 53) % 256,
                (x * 19 + y * 23 + variant * 71) % 256,
            )
            for y in range(9)
            for x in range(16)
        ]
    )
    return small.resize(VIEWPORT, Image.Resampling.NEAREST)


def run_case(label: str, paths: list[Path], expected_success: bool, fragment: str) -> None:
    result = subprocess.run(
        [sys.executable, str(VALIDATOR), "--label", label, *(str(path) for path in paths)],
        check=False,
        capture_output=True,
        text=True,
    )
    output = result.stdout + result.stderr
    succeeded = result.returncode == 0
    if succeeded != expected_success or fragment not in output:
        raise AssertionError(
            f"{label}: returncode={result.returncode}, expected_success={expected_success}, "
            f"missing_fragment={fragment!r}\n{output}"
        )


def main() -> int:
    with tempfile.TemporaryDirectory(prefix="visual_qa_images_self_test_") as temporary:
        root = Path(temporary)
        valid_a = root / "valid_a.png"
        valid_b = root / "valid_b.png"
        patterned_fixture(0).save(valid_a)
        patterned_fixture(1).save(valid_b)

        wrong_size = root / "wrong_size.png"
        patterned_fixture(2).resize((640, 360), Image.Resampling.BOX).save(wrong_size)

        transparent = patterned_fixture(3).convert("RGBA")
        ImageDraw.Draw(transparent).rectangle((0, 0, 639, 719), fill=(30, 80, 120, 0))
        transparent_path = root / "transparent.png"
        transparent.save(transparent_path)

        solid = root / "solid.png"
        Image.new("RGB", VIEWPORT, (24, 48, 72)).save(solid)

        duplicate_a = root / "duplicate_a.png"
        duplicate_b = root / "duplicate_b.png"
        duplicate_fixture = patterned_fixture(4)
        duplicate_fixture.save(duplicate_a)
        duplicate_fixture.save(duplicate_b)

        run_case("valid", [valid_a, valid_b], True, "validation passed")
        run_case("wrong-size", [wrong_size, valid_b], False, "expected 1280x720")
        run_case("transparent", [transparent_path, valid_b], False, "not effectively opaque")
        run_case("solid", [solid, valid_b], False, "insufficient luminance variance")
        run_case("duplicate", [duplicate_a, duplicate_b], False, "pixel-identical")

    print("visual QA image validator self-test: valid passed; size/alpha/solid/duplicate rejected")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
