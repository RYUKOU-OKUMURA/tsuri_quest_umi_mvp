#!/usr/bin/env python3
"""小型サメ竜田揚げのauthored sourceを料理大絵slotへ決定的に製品化する。"""

from __future__ import annotations

import argparse
import hashlib
import os
import tempfile
from pathlib import Path
from unittest.mock import patch

from PIL import Image


ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "tools/source_assets/cooking/shark_tatsuta_source.png"
PRODUCT = ROOT / "assets/showcase/cooking/dish_feature_shark_tatsuta.png"
SOURCE_SIZE = (1720, 914)
PRODUCT_SIZE = (620, 330)
# source中央を製品slotと同じ620:330比率へ固定cropする。
SOURCE_CROP = (1, 0, 1719, 914)
WARM_TINT = (255, 231, 168)  # Palette.GOLD_BRIGHT
TINT_PERCENT = 12


def _decoded_hash(image: Image.Image) -> str:
    payload = image.mode.encode() + b"\0" + str(image.size).encode() + b"\0" + image.tobytes()
    return hashlib.sha256(payload).hexdigest()


def _warm_palette_grade(image: Image.Image) -> Image.Image:
    """共通暖色を12%乗算し、Pillow差のない整数演算で色味を寄せる。"""
    if image.mode != "RGB":
        raise ValueError(f"shark tatsuta grade expects RGB, got {image.mode}")
    source = image.tobytes()
    result = bytearray(len(source))
    keep = 100 - TINT_PERCENT
    for index, value in enumerate(source):
        tint = WARM_TINT[index % 3]
        multiplied = value * tint // 255
        result[index] = (value * keep + multiplied * TINT_PERCENT) // 100
    return Image.frombytes("RGB", image.size, bytes(result))


def build_product(source_path: Path = SOURCE) -> Image.Image:
    if not source_path.is_file():
        raise FileNotFoundError(f"missing shark tatsuta source: {source_path}")
    with Image.open(source_path) as opened:
        opened.load()
        if opened.size != SOURCE_SIZE:
            raise ValueError(f"shark tatsuta source must be {SOURCE_SIZE}, got {opened.size}")
        source = opened.convert("RGB")
    cropped = source.crop(SOURCE_CROP)
    resized = cropped.resize(PRODUCT_SIZE, Image.Resampling.LANCZOS)
    return _warm_palette_grade(resized).convert("RGBA")


def validate_product(image: Image.Image) -> None:
    if image.mode != "RGBA" or image.size != PRODUCT_SIZE:
        raise ValueError(f"shark tatsuta product must be RGBA {PRODUCT_SIZE}, got {image.mode} {image.size}")
    if image.getchannel("A").getextrema() != (255, 255):
        raise ValueError("shark tatsuta product must be fully opaque")
    extrema = image.convert("RGB").getextrema()
    if any(high - low < 80 for low, high in extrema):
        raise ValueError(f"shark tatsuta product has implausibly low color range: {extrema}")


def _read_image(path: Path) -> Image.Image:
    with Image.open(path) as opened:
        opened.load()
        return opened.copy()


def _same_pixels(path: Path, candidate: Image.Image) -> bool:
    if not path.is_file():
        return False
    try:
        current = _read_image(path)
    except (OSError, ValueError):
        return False
    return (
        current.mode == candidate.mode
        and current.size == candidate.size
        and current.tobytes() == candidate.tobytes()
    )


def write_if_changed(path: Path, candidate: Image.Image) -> bool:
    validate_product(candidate)
    if _same_pixels(path, candidate):
        print(f"preserved pixel-identical {path} {_decoded_hash(candidate)}")
        return False
    path.parent.mkdir(parents=True, exist_ok=True)
    mode = path.stat().st_mode & 0o777 if path.exists() else 0o644
    temporary: Path | None = None
    try:
        with tempfile.NamedTemporaryFile(
            mode="w+b", prefix=f".{path.name}.", suffix=".tmp", dir=path.parent, delete=False
        ) as stream:
            temporary = Path(stream.name)
            candidate.save(stream, format="PNG", optimize=False, compress_level=9)
            stream.flush()
            os.fsync(stream.fileno())
        os.chmod(temporary, mode)
        os.replace(temporary, path)
        temporary = None
    finally:
        if temporary is not None:
            temporary.unlink(missing_ok=True)
    print(f"updated {path} {_decoded_hash(candidate)}")
    return True


def check_product(source_path: Path = SOURCE, output_path: Path = PRODUCT) -> None:
    expected = build_product(source_path)
    validate_product(expected)
    if not output_path.is_file():
        raise ValueError(f"missing shark tatsuta product: {output_path}")
    try:
        actual = _read_image(output_path)
        validate_product(actual)
    except (OSError, ValueError) as error:
        raise ValueError(f"invalid shark tatsuta product: {output_path}: {error}") from error
    if not _same_pixels(output_path, expected):
        raise ValueError(
            "shark tatsuta product decoded pixels differ: "
            f"expected={_decoded_hash(expected)} actual={_decoded_hash(actual)}"
        )
    print(f"shark tatsuta product check passed: {output_path} {_decoded_hash(expected)}")


def self_test() -> None:
    expected = build_product()
    validate_product(expected)
    with tempfile.TemporaryDirectory(prefix="shark_tatsuta_processor_") as directory:
        isolated = Path(directory) / PRODUCT.name
        if not write_if_changed(isolated, expected):
            raise AssertionError("self-test initial product was not written")
        original_bytes = isolated.read_bytes()
        if write_if_changed(isolated, expected) or isolated.read_bytes() != original_bytes:
            raise AssertionError("decoded-identical product must preserve existing PNG bytes")
        check_product(SOURCE, isolated)

        corruptions: dict[str, Image.Image] = {
            "RGB mode": expected.convert("RGB"),
            "size": expected.resize((PRODUCT_SIZE[0] - 1, PRODUCT_SIZE[1])),
        }
        pixel_drift = expected.copy()
        red, green, blue, alpha = pixel_drift.getpixel((PRODUCT_SIZE[0] // 2, PRODUCT_SIZE[1] // 2))
        pixel_drift.putpixel(
            (PRODUCT_SIZE[0] // 2, PRODUCT_SIZE[1] // 2), ((red + 1) % 256, green, blue, alpha)
        )
        corruptions["pixel drift"] = pixel_drift
        for label, corrupted in corruptions.items():
            corrupted.save(isolated, format="PNG")
            corrupt_bytes = isolated.read_bytes()
            try:
                check_product(SOURCE, isolated)
            except ValueError:
                pass
            else:
                raise AssertionError(f"self-test failed to detect {label}")
            if isolated.read_bytes() != corrupt_bytes:
                raise AssertionError(f"read-only check mutated {label} corruption")
            if not write_if_changed(isolated, expected):
                raise AssertionError(f"self-test failed to repair {label}")

        old_bytes = isolated.read_bytes()
        temporary_before = set(isolated.parent.glob(f".{isolated.name}.*.tmp"))
        with patch.object(os, "replace", side_effect=OSError("isolated save failure")):
            changed = expected.copy()
            changed.putpixel((0, 0), (1, 2, 3, 255))
            try:
                write_if_changed(isolated, changed)
            except OSError:
                pass
            else:
                raise AssertionError("self-test did not propagate atomic replace failure")
        if isolated.read_bytes() != old_bytes:
            raise AssertionError("save failure replaced the prior product")
        if set(isolated.parent.glob(f".{isolated.name}.*.tmp")) != temporary_before:
            raise AssertionError("save failure left a temporary product")
    print("shark tatsuta processor self-test passed: bytes, corruption, repair, atomic failure")


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--source", type=Path, default=SOURCE)
    parser.add_argument("--output", type=Path, default=PRODUCT)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--check", action="store_true")
    mode.add_argument("--self-test", action="store_true")
    args = parser.parse_args()
    if args.self_test:
        self_test()
        return
    if args.check:
        check_product(args.source, args.output)
        return
    product = build_product(args.source)
    validate_product(product)
    write_if_changed(args.output, product)


if __name__ == "__main__":
    main()
