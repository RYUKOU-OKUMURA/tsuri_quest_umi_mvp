#!/usr/bin/env python3
"""Validate one export preflight negative fixture log without broad allowlists."""

from __future__ import annotations

import argparse
from pathlib import Path
import sys


KNOWN_RESOURCE_ERRORS = {
    "ERROR: 1 resources still in use at exit.",
    "ERROR: 1 resources still in use at exit (run with --verbose for details).",
}
KNOWN_OBJECTDB_WARNING = "WARNING: 2 ObjectDB instances were leaked at exit (run with `--verbose` for details)."
EXPECTED_ERROR_PREFIX = "ERROR: EXPORT_LAUNCH_PREFLIGHT_FAILED:"


def validate(path: Path, expected_error: str) -> list[str]:
    if not path.is_absolute():
        return [f"log path must be absolute: {path}"]
    if path.is_symlink() or not path.is_file():
        return [f"log must be a regular non-symlink file: {path}"]
    lines = path.read_text(encoding="utf-8").splitlines()
    diagnostics = [line for line in lines if "ERROR:" in line or "WARNING:" in line]
    expected_count = sum(line == expected_error for line in diagnostics)
    errors: list[str] = []
    if not expected_error.startswith(EXPECTED_ERROR_PREFIX):
        errors.append(f"expected preflight ERROR prefix is invalid: {expected_error}")
    if expected_count != 1:
        errors.append(f"expected preflight ERROR must occur exactly once: {expected_count}")
    allowed = {expected_error, *KNOWN_RESOURCE_ERRORS, KNOWN_OBJECTDB_WARNING}
    for line in diagnostics:
        if line not in allowed:
            errors.append(f"unknown or malformed diagnostic: {line}")
    resource_count = sum(line in KNOWN_RESOURCE_ERRORS for line in diagnostics)
    if resource_count > 1:
        errors.append(f"known resource cleanup diagnostic is duplicated: {resource_count}")
    objectdb_count = sum(line == KNOWN_OBJECTDB_WARNING for line in diagnostics)
    if objectdb_count > 1:
        errors.append(f"known ObjectDB cleanup diagnostic is duplicated: {objectdb_count}")
    return errors


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--log", type=Path, required=True)
    parser.add_argument("--expected-error", required=True)
    args = parser.parse_args(argv)
    errors = validate(args.log, args.expected_error)
    if errors:
        for error in errors:
            print(f"export_negative_log_contract: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
