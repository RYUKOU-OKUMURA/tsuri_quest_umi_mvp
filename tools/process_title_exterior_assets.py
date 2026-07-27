#!/usr/bin/env python3
"""Deterministically normalize the E11 product icon and boot splash."""

from __future__ import annotations

import argparse
import hashlib
import tempfile
from pathlib import Path

from PIL import Image


ROOT = Path(__file__).resolve().parents[1]
SOURCE_DIR = ROOT / "tools" / "source_assets" / "title_exterior"
PRODUCT_DIR = ROOT / "assets" / "product"

ICON_SOURCE = SOURCE_DIR / "tsuri_quest_product_icon_source.png"
SPLASH_SOURCE = SOURCE_DIR / "tsuri_quest_product_splash_source.png"
ICON_PRODUCT = PRODUCT_DIR / "tsuri_quest_product_icon.png"
SPLASH_PRODUCT = PRODUCT_DIR / "tsuri_quest_product_splash.png"

ICON_SIZE = (1024, 1024)
SPLASH_SIZE = (1920, 1080)
ICON_SOURCE_SIZE = (1254, 1254)
SPLASH_SOURCE_SIZE = (1672, 941)


def _sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def _fit_cover(image: Image.Image, size: tuple[int, int]) -> Image.Image:
    scale = max(size[0] / image.width, size[1] / image.height)
    resized = image.resize((round(image.width * scale), round(image.height * scale)), Image.Resampling.LANCZOS)
    left = max(0, (resized.width - size[0]) // 2)
    top = max(0, (resized.height - size[1]) // 2)
    return resized.crop((left, top, left + size[0], top + size[1]))


def _write_atomic(image: Image.Image, output: Path) -> None:
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(prefix=f".{output.stem}.", suffix=".tmp", dir=output.parent, delete=False) as handle:
        temporary = Path(handle.name)
    try:
        image.save(temporary, format="PNG", optimize=False, compress_level=9)
        temporary.replace(output)
    finally:
        temporary.unlink(missing_ok=True)


def _build(source: Path, output: Path, size: tuple[int, int]) -> None:
    with Image.open(source) as opened:
        product = _fit_cover(opened.convert("RGB"), size)
    _write_atomic(product, output)


def _check_pair(
    source: Path,
    product: Path,
    expected_size: tuple[int, int],
    expected_source_size: tuple[int, int],
) -> list[str]:
    errors: list[str] = []
    if not source.is_file():
        errors.append(f"missing source: {source}")
    if not product.is_file():
        errors.append(f"missing product: {product}")
    if errors:
        return errors
    try:
        expected_product: Image.Image | None = None
        with Image.open(source) as source_image:
            if source_image.mode not in {"RGB", "RGBA"}:
                errors.append(f"source mode must be RGB/RGBA: {source_image.mode}")
            if source_image.size != expected_source_size:
                errors.append(f"source size must be {expected_source_size}: {source_image.size}")
            if not errors:
                expected_product = _fit_cover(source_image.convert("RGB"), expected_size)
        with Image.open(product) as product_image:
            if product_image.size != expected_size:
                errors.append(f"product size must be {expected_size}: {product_image.size}")
            if product_image.mode != "RGB":
                errors.append(f"product mode must be RGB: {product_image.mode}")
            if not errors and expected_product is not None:
                actual_product = product_image.convert("RGB")
                if actual_product.tobytes() != expected_product.tobytes():
                    errors.append("product decoded RGB pixels do not match deterministic source normalization")
    except OSError as exc:
        errors.append(f"invalid PNG pair: {exc}")
    if source.resolve() == product.resolve():
        errors.append("source and product must be distinct paths")
    return errors


def check() -> int:
    errors = _check_pair(ICON_SOURCE, ICON_PRODUCT, ICON_SIZE, ICON_SOURCE_SIZE)
    errors.extend(_check_pair(SPLASH_SOURCE, SPLASH_PRODUCT, SPLASH_SIZE, SPLASH_SOURCE_SIZE))
    if errors:
        for error in errors:
            print(f"ERROR: {error}")
        return 1
    print(f"title_exterior_assets: icon source={_sha256(ICON_SOURCE)} product={_sha256(ICON_PRODUCT)} scale=0.8166x")
    print(f"title_exterior_assets: splash source={_sha256(SPLASH_SOURCE)} product={_sha256(SPLASH_PRODUCT)} scale=1.1483x")
    return 0


def self_test() -> int:
    if _check_pair(ICON_SOURCE, ICON_PRODUCT, ICON_SIZE, ICON_SOURCE_SIZE) or _check_pair(SPLASH_SOURCE, SPLASH_PRODUCT, SPLASH_SIZE, SPLASH_SOURCE_SIZE):
        return 1
    if _sha256(ICON_SOURCE) == _sha256(ICON_PRODUCT) or _sha256(SPLASH_SOURCE) == _sha256(SPLASH_PRODUCT):
        print("ERROR: source/product bytes must differ after normalization")
        return 1
    with tempfile.TemporaryDirectory(prefix="title_exterior_asset_self_test_") as temp_dir:
        mutated_product = Path(temp_dir) / "mutated_icon.png"
        with Image.open(ICON_PRODUCT) as product_image:
            mutated = product_image.convert("RGB")
        red, green, blue = mutated.getpixel((0, 0))
        mutated.putpixel((0, 0), ((red + 1) % 256, green, blue))
        mutated.save(mutated_product, format="PNG", optimize=False, compress_level=9)
        if not _check_pair(ICON_SOURCE, mutated_product, ICON_SIZE, ICON_SOURCE_SIZE):
            print("ERROR: one-pixel product mutation unexpectedly passed")
            return 1
    print("title_exterior_assets: self-test ok")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--check", action="store_true", help="validate source/product pairs without writing")
    parser.add_argument("--self-test", action="store_true", help="validate pair separation and output contracts")
    args = parser.parse_args()
    if args.check or args.self_test:
        return self_test() if args.self_test else check()
    _build(ICON_SOURCE, ICON_PRODUCT, ICON_SIZE)
    _build(SPLASH_SOURCE, SPLASH_PRODUCT, SPLASH_SIZE)
    return check()


if __name__ == "__main__":
    raise SystemExit(main())
