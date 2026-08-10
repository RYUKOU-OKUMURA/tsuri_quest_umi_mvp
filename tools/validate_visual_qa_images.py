#!/usr/bin/env python3
"""Fail-closed validation for a set of full-screen visual QA PNG captures."""

from __future__ import annotations

import argparse
import hashlib
from dataclasses import dataclass
from pathlib import Path

from PIL import Image, ImageOps, ImageStat


EXPECTED_SIZE = (1280, 720)
MIN_ALPHA = 250
MIN_FULLY_OPAQUE_RATIO = 0.999
MIN_LUMINANCE_STDDEV = 8.0
MIN_QUANTIZED_COLORS = 24
COLOR_SAMPLE_SIZE = (160, 90)


@dataclass(frozen=True)
class ImageMetrics:
    pixel_hash: str
    minimum_alpha: int
    fully_opaque_ratio: float
    luminance_stddev: float
    quantized_colors: int


def inspect_image(path: Path) -> tuple[list[str], ImageMetrics | None]:
    if not path.is_file():
        return [f"missing capture: {path}"], None

    try:
        with Image.open(path) as source:
            source.load()
            if source.format != "PNG":
                return [f"capture is not a PNG: {path} (format={source.format})"], None
            size = source.size
            rgba = source.convert("RGBA")
    except (OSError, ValueError) as exc:
        return [f"capture cannot be decoded as PNG: {path}: {exc}"], None

    failures: list[str] = []
    if size != EXPECTED_SIZE:
        failures.append(
            f"wrong capture size: {path}: expected {EXPECTED_SIZE[0]}x{EXPECTED_SIZE[1]}, "
            f"got {size[0]}x{size[1]}"
        )

    alpha_histogram = rgba.getchannel("A").histogram()
    total_pixels = size[0] * size[1]
    minimum_alpha = next((value for value, count in enumerate(alpha_histogram) if count), 0)
    fully_opaque_ratio = alpha_histogram[255] / total_pixels
    if minimum_alpha < MIN_ALPHA or fully_opaque_ratio < MIN_FULLY_OPAQUE_RATIO:
        failures.append(
            f"capture is not effectively opaque: {path}: minimum_alpha={minimum_alpha}, "
            f"fully_opaque_ratio={fully_opaque_ratio:.6f} "
            f"(required minimum_alpha={MIN_ALPHA}, ratio={MIN_FULLY_OPAQUE_RATIO:.3f})"
        )

    rgb = rgba.convert("RGB")
    luminance_stddev = ImageStat.Stat(rgb.convert("L")).stddev[0]
    if luminance_stddev < MIN_LUMINANCE_STDDEV:
        failures.append(
            f"capture has insufficient luminance variance: {path}: "
            f"stddev={luminance_stddev:.3f}, required={MIN_LUMINANCE_STDDEV:.1f}"
        )

    sample = rgb.resize(COLOR_SAMPLE_SIZE, Image.Resampling.BOX)
    posterized = ImageOps.posterize(sample, 4)
    quantized_colors = len(
        posterized.getcolors(maxcolors=COLOR_SAMPLE_SIZE[0] * COLOR_SAMPLE_SIZE[1] + 1) or []
    )
    if quantized_colors < MIN_QUANTIZED_COLORS:
        failures.append(
            f"capture has insufficient color diversity: {path}: "
            f"quantized_colors={quantized_colors}, required={MIN_QUANTIZED_COLORS}"
        )

    return failures, ImageMetrics(
        pixel_hash=hashlib.sha256(rgba.tobytes()).hexdigest(),
        minimum_alpha=minimum_alpha,
        fully_opaque_ratio=fully_opaque_ratio,
        luminance_stddev=luminance_stddev,
        quantized_colors=quantized_colors,
    )


def validate_set(paths: list[Path], label: str) -> list[str]:
    if len(paths) < 2:
        return [f"{label}: a state set requires at least two captures"]

    failures: list[str] = []
    hashes: dict[str, list[Path]] = {}
    for path in paths:
        image_failures, metrics = inspect_image(path)
        failures.extend(image_failures)
        if metrics is None:
            continue
        hashes.setdefault(metrics.pixel_hash, []).append(path)
        if not image_failures:
            print(
                f"visual QA image ok: {path} "
                f"alpha={metrics.minimum_alpha}/{metrics.fully_opaque_ratio:.6f} "
                f"luma_stddev={metrics.luminance_stddev:.3f} "
                f"quantized_colors={metrics.quantized_colors}"
            )

    for duplicate_paths in hashes.values():
        if len(duplicate_paths) > 1:
            failures.append(
                f"{label}: state captures are pixel-identical: "
                + ", ".join(str(path) for path in duplicate_paths)
            )
    return failures


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--label", default="visual QA state set")
    parser.add_argument("images", nargs="+", type=Path)
    args = parser.parse_args()

    failures = validate_set(args.images, args.label)
    if failures:
        print(f"visual QA image validation failed ({args.label}):")
        for failure in failures:
            print(f"  - {failure}")
        return 1
    print(f"visual QA image validation passed ({args.label}): {len(args.images)} captures")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
