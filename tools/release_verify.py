#!/usr/bin/env python3
"""QA-RELEASE: smoke/auditの全件被覆実行と機械可読証跡の生成。"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import secrets
import signal
import site
import subprocess
import sys
import tempfile
import time
import shutil
from typing import Iterable

# E11 harnessのspec_from_file_location経路でも、同階層helperを同じ正本から読む。
_TOOLS_DIR = str(Path(__file__).resolve().parent)
if _TOOLS_DIR not in sys.path:
    sys.path.insert(0, _TOOLS_DIR)

from app_bundle_manifest import bundle_manifest_snapshot, validate_bundle_root, validate_manifest_file

TEST_RE = re.compile(r"^tools/.+_(?:smoke|audit)\.(?:tscn|gd)$")
ALLOWED_RUNNERS = {"direct_scene", "direct_script", "settings_smoke", "save_system", "export_evidence"}
RESOURCE_STILL_IN_USE_RULE = (re.compile(r"^ERROR: 1 resources still in use at exit(?:\.| \(run with --verbose for details\)\.)$"), "既知fixture終了時に観測済みのresource解放診断")
EXPLAINED_ERROR_RULES = {
    "all": [],
    "save_system": [(re.compile(r"^ERROR: Parse JSON failed\. Error at line 0: Expected key$"), "破損JSONからbackup復元する既存負ケース")],
    "validation": [(re.compile(r"^ERROR: Could not create ObjectDB Snapshots directory:"), "headless editorの任意snapshot保存失敗")],
}
VALIDATION_ERROR_SCOPE = "tools/validate_project.sh"
SAVE_SYSTEM_ERROR_SCOPE = "tools/save_system_verify.sh"
EXPORT_ERROR_SCOPE = "tools/export_launch_verify.sh"
EXPLAINED_ERROR_SCOPE_RULES = {
    ("validation", VALIDATION_ERROR_SCOPE): [RESOURCE_STILL_IN_USE_RULE],
    ("save_system", SAVE_SYSTEM_ERROR_SCOPE): [RESOURCE_STILL_IN_USE_RULE],
    ("export_evidence", EXPORT_ERROR_SCOPE): [RESOURCE_STILL_IN_USE_RULE],
    ("direct_scene", "tools/fishing_harbor_return_smoke.tscn"): [RESOURCE_STILL_IN_USE_RULE],
    ("direct_scene", "tools/fishing_spot_select_smoke.tscn"): [RESOURCE_STILL_IN_USE_RULE],
    ("direct_scene", "tools/catch_fanfare_smoke.tscn"): [RESOURCE_STILL_IN_USE_RULE],
    ("direct_scene", "tools/fishing_input_smoke.tscn"): [RESOURCE_STILL_IN_USE_RULE],
    ("direct_scene", "tools/main_navigation_smoke.tscn"): [RESOURCE_STILL_IN_USE_RULE],
}
EXPLAINED_WARNING_RULES = {
    "all": [],
    "validation": [(re.compile(r"^WARNING: 2 ObjectDB instances were leaked at exit \(run with `--verbose` for details\)\.$"), "既存headless validation終了時のObjectDB cleanup診断")],
    "direct_scene": [(re.compile(r"^WARNING: (?:2|3) ObjectDB instances were leaked at exit \(run with `--verbose` for details\)\.$"), "既存scene終了時のObjectDB cleanup診断")],
    "settings_smoke": [
        (re.compile(r"^WARNING: (?:2|3) ObjectDB instances were leaked at exit \(run with `--verbose` for details\)\.$"), "settings smoke終了時の既知ObjectDB cleanup診断"),
        (re.compile(r"^WARNING: セーブデータを削除できませんでした（コード: 20）。$"), "settings smokeの意図的なslot削除失敗fixture"),
    ],
    "export": [(re.compile(r"^WARNING: 2 ObjectDB instances were leaked at exit \(run with `--verbose` for details\)\.$"), "REL-01 export成果物smoke終了時の既知ObjectDB cleanup診断")],
    "save_system": [
        (re.compile(r"^WARNING: 2 ObjectDB instances were leaked at exit \(run with `--verbose` for details\)\.$"), "save_system_verify終了時の既知ObjectDB cleanup診断"),
        (re.compile(r"^WARNING: セーブデータを削除できませんでした（コード: 20）。$"), "save verifierの意図的なslot削除失敗fixture"),
        (re.compile(r"^WARNING: (?:新しい版で作られたセーブのため、対応する新しい版で開いてください。|旧版セーブの移行を完了できなかったため、セーブの読み書きを停止しました。ゲームを再起動してください。|移行markerのない一時コピーがあるため、移行を停止します。|旧namespace移行markerが不正なため、移行を停止します。|セーブデータが壊れていたため、バックアップから復元します。|セーブデータとバックアップが壊れているため、読み込めませんでした。原本は変更していません。|セーブファイルの差し替えに失敗しました（コード: 20）。|進行データがセーブ可能な範囲を超えたため、原本を変更せず保存を中止しました。|セーブ用の一時ファイルを開けませんでした。|セーブデータを書き込めませんでした。|セーブのバックアップ作成に失敗しました（コード: 20）。|選択した難易度が見つからないため、セーブを初期化できませんでした。)$"), "save verifierの意図的な移行・破損・I/O失敗fixture"),
    ],
}
SAVE_SYSTEM_WARNING_SCOPE = SAVE_SYSTEM_ERROR_SCOPE
EXPLAINED_WARNING_SCOPE_RULES = {
    ("direct_scene", "tools/main_navigation_smoke.tscn"): [
        (re.compile(r"^WARNING: 未知の画面IDです: unknown_screen$"), "main navigation smokeの未知route拒否fixture"),
    ],
    ("direct_scene", "tools/fishing_input_smoke.tscn"): [
        (
            re.compile(r"^WARNING: 4 ObjectDB instances were leaked at exit \(run with `--verbose` for details\)\.$"),
            "fishing input smoke終了時に観測済みのAudioStream cleanup診断",
        ),
    ],
    ("save_system", SAVE_SYSTEM_WARNING_SCOPE): [
        (re.compile(r"^WARNING: Exponent too high$"), "save verifierの極端な指数を含む破損JSON fixture"),
    ],
}
REQUIRED_SPECIAL = {
    "tools/save_namespace_migration_smoke.tscn": "save_system",
    "tools/save_system_smoke.tscn": "save_system",
    "tools/export_launch_smoke.tscn": "export_evidence",
    "tools/settings_smoke.tscn": "settings_smoke",
}
TEST_TIMEOUT_OVERRIDES = {"tools/nushi_encounter_audit.tscn": 1800.0}
PREFLIGHTS = (
    ("release_verify_self_test", "release_verify_self_test.py"),
    ("e11_qa_harness", "e11_qa_harness_verify.sh"),
    ("settings_isolation", "settings_isolation_self_test.sh"),
)
PREFLIGHT_ENV_INPUTS = ("TSURI_EXPORT_ARTIFACT_LOG", "TSURI_EXPORT_VERIFY_LOG")


class ReleaseVerifyTerminated(BaseException):
    """runner自身のSIGTERMを、子process group回収へ渡す終了要求。"""


def raise_release_verify_terminated(_signum: int, _frame: object) -> None:
    raise ReleaseVerifyTerminated("release verifierがSIGTERMを受信しました")


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def normalize_output(value: str | bytes | None) -> str:
    if value is None:
        return ""
    return value.decode("utf-8", errors="replace") if isinstance(value, bytes) else value


def atomic_json(path: Path, data: dict[str, object]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, temporary = tempfile.mkstemp(prefix=f".{path.name}.", dir=path.parent)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as stream:
            json.dump(data, stream, ensure_ascii=False, indent=2)
            stream.write("\n")
            stream.flush()
            os.fsync(stream.fileno())
        os.replace(temporary, path)
    except BaseException:
        try:
            os.unlink(temporary)
        except FileNotFoundError:
            pass
        raise


def discover(root: Path) -> list[str]:
    root_resolved = root.resolve(strict=True)
    tools_root = root / "tools"
    candidates = {
        path.relative_to(root).as_posix()
        for path in tools_root.rglob("*")
        if path.is_file()
        and not path.is_symlink()
        and path.resolve(strict=True).is_relative_to(root_resolved)
        and not any(parent.is_symlink() for parent in path.parents if parent == tools_root or tools_root in parent.parents)
        and TEST_RE.fullmatch(path.relative_to(root).as_posix())
    }
    scene_stems = {str(Path(item).with_suffix("")) for item in candidates if item.endswith(".tscn")}
    return sorted(item for item in candidates if not (item.endswith(".gd") and str(Path(item).with_suffix("")) in scene_stems))


def default_runner(test: str) -> str:
    return "direct_scene" if test.endswith(".tscn") else "direct_script"


def parse_manifest(text: str) -> dict[str, str]:
    entries: dict[str, str] = {}
    for number, raw in enumerate(text.splitlines(), 1):
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        parts = line.split("|")
        if len(parts) != 2 or not all(parts):
            raise ValueError(f"manifest {number}: test|runner 形式ではありません")
        test, runner = parts
        if test in entries:
            raise ValueError(f"manifest {number}: 重複test: {test}")
        if not TEST_RE.fullmatch(test) or runner not in ALLOWED_RUNNERS:
            raise ValueError(f"manifest {number}: testまたはrunnerが不正: {line}")
        entries[test] = runner
    return entries


def read_manifest_snapshot(path: Path) -> tuple[dict[str, str], dict[str, str]]:
    if path.is_symlink() or not path.is_file():
        raise ValueError(f"manifestはsymlinkでないregular file必須です: {path}")
    data = path.read_bytes()
    return parse_manifest(data.decode("utf-8")), {"path": str(path.resolve(strict=True)), "sha256": hashlib.sha256(data).hexdigest()}


def manifest_file_snapshot(path: Path) -> dict[str, str]:
    if path.is_symlink() or not path.is_file():
        raise ValueError(f"manifestはsymlinkでないregular file必須です: {path}")
    data = path.read_bytes()
    return {"path": str(path.resolve(strict=True)), "sha256": hashlib.sha256(data).hexdigest()}


def load_manifest(path: Path) -> dict[str, str]:
    return read_manifest_snapshot(path)[0]


def classify(tests: list[str], overrides: dict[str, str]) -> list[tuple[str, str]]:
    if not tests:
        raise ValueError("smoke/auditが0件です")
    missing = sorted(set(tests) - set(overrides))
    stale = sorted(set(overrides) - set(tests))
    if missing or stale:
        raise ValueError(f"発見集合とmanifestが不一致です missing={missing} stale={stale}")
    absent_special = sorted(set(REQUIRED_SPECIAL) - set(tests))
    if absent_special:
        raise ValueError(f"必須特殊testがありません: {', '.join(absent_special)}")
    for test, expected in REQUIRED_SPECIAL.items():
        if test in tests and overrides.get(test) != expected:
            raise ValueError(f"特殊testのrunner不正: {test} は {expected} 必須です")
    classified = [(test, overrides[test]) for test in tests]
    for test, runner in classified:
        if runner == "settings_smoke" and test != "tools/settings_smoke.tscn":
            raise ValueError(f"settings_smoke runnerはtools/settings_smoke.tscn専用です: {test}")
        if runner in {"direct_scene", "settings_smoke"} and not test.endswith(".tscn") or runner == "direct_script" and not test.endswith(".gd"):
            raise ValueError(f"拡張子とrunnerが不一致です: {test}|{runner}")
    return classified


def unexplained_errors(output: str, context: str = "all", scope: str | None = None) -> list[str]:
    rules = EXPLAINED_ERROR_RULES["all"] + EXPLAINED_ERROR_RULES.get(context, [])
    if scope is not None:
        rules += EXPLAINED_ERROR_SCOPE_RULES.get((context, scope), [])
    return [line.strip() for line in output.splitlines() if "ERROR:" in line and not any(pattern.search(line.strip()) for pattern, _ in rules)]


def warning_summary(output: str, context: str = "all", scope: str | None = None) -> dict[str, object]:
    found = [line.strip() for line in output.splitlines() if "WARNING:" in line]
    rules = EXPLAINED_WARNING_RULES["all"] + EXPLAINED_WARNING_RULES.get(context, [])
    if scope is not None:
        rules += EXPLAINED_WARNING_SCOPE_RULES.get((context, scope), [])
    unknown = [line for line in found if not any(pattern.fullmatch(line) for pattern, _ in rules)]
    return {"count": len(found), "distinct_samples": sorted(set(found))[:20], "unexplained": unknown}


def warning_scope_for(context: str, test: str | None) -> str | None:
    if context == "save_system" and test is not None:
        return SAVE_SYSTEM_WARNING_SCOPE
    return test


def error_scope_for(context: str, test: str | None) -> str | None:
    if context == "validation":
        return VALIDATION_ERROR_SCOPE
    if context == "save_system":
        return SAVE_SYSTEM_ERROR_SCOPE
    if context == "export_evidence":
        return EXPORT_ERROR_SCOPE
    return test


def timeout_budget(test: str, env: dict[str, str]) -> float:
    return float(env["TSURI_RELEASE_TEST_TIMEOUT_SECONDS"]) if "TSURI_RELEASE_TEST_TIMEOUT_SECONDS" in env else TEST_TIMEOUT_OVERRIDES.get(test, 900.0)


def preserve_python_user_base(env: dict[str, str], user_base: str | None = None) -> dict[str, str]:
    """Godot用HOMEを隔離しても、起動元Pythonのユーザー依存を子監査へ引き継ぐ。"""
    updated = env.copy()
    if "PYTHONUSERBASE" not in updated:
        resolved = user_base or site.getuserbase()
        if resolved:
            updated["PYTHONUSERBASE"] = str(Path(resolved).resolve())
    return updated


def process_group_exists(pgid: int) -> bool:
    try:
        os.killpg(pgid, 0)
    except (ProcessLookupError, PermissionError):
        return False
    return True


def kill_process_group(pgid: int) -> None:
    try:
        os.killpg(pgid, signal.SIGKILL)
    except (ProcessLookupError, PermissionError):
        pass


def terminate_process_group(process: subprocess.Popen[bytes], grace: float) -> tuple[bytes, bytes | None]:
    """start_new_sessionで分離したprocess groupをTERM→KILLの順に回収する。"""
    pgid = process.pid
    try:
        try:
            os.killpg(pgid, signal.SIGTERM)
        except (ProcessLookupError, PermissionError):
            pass
        deadline = time.monotonic() + max(grace, 0.0)
        while True:
            # leaderだけが先に終了する通常ケースでも、zombieをPG生存と
            # 数え続けないようにreapしてからgrandchildのPGを確認する。
            process.poll()
            if not process_group_exists(pgid):
                break
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                break
            time.sleep(min(0.05, remaining))
        if process_group_exists(pgid):
            kill_process_group(pgid)
        # PGの消滅確認とは独立してleaderをreapし、stdout/stderrを回収する。
        return process.communicate()
    except BaseException:
        # cleanup中の二度目の割り込み等で回収処理自体が中断されても、PGを
        # KILLしてから呼び出し元の元のBaseExceptionを再送出させる。
        kill_process_group(pgid)
        try:
            process.communicate()
        except BaseException:
            pass
        raise


def run(command: list[str], cwd: Path, env: dict[str, str], log: Path, context: str = "all", test: str | None = None) -> dict[str, object]:
    timeout = float(env.get("TSURI_RELEASE_TEST_TIMEOUT_SECONDS", "900"))
    grace = float(env.get("TSURI_RELEASE_TERM_GRACE_SECONDS", "3"))
    started = time.monotonic()
    process = subprocess.Popen(command, cwd=cwd, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, start_new_session=True)
    timed_out = False
    try:
        raw, _ = process.communicate(timeout=timeout)
    except subprocess.TimeoutExpired:
        timed_out = True
        raw, _ = terminate_process_group(process, grace)
    except BaseException:
        terminate_process_group(process, grace)
        raise
    output = normalize_output(raw)
    if timed_out:
        output += f"\nrelease_verify: timeout after {timeout:g}s\n"
    log.write_text(output, encoding="utf-8")
    error_scope = error_scope_for(context, test)
    warning_scope = warning_scope_for(context, test)
    return {
        "exit_code": 124 if timed_out else process.returncode,
        "timed_out": timed_out,
        "unexplained_errors": unexplained_errors(output, context, error_scope),
        "error_scope": error_scope,
        "warnings": warning_summary(output, context, warning_scope),
        "warning_scope": warning_scope,
        "log": str(log),
        "log_sha256": sha256(log),
        "duration_seconds": round(time.monotonic() - started, 3),
    }


def create_run_home(parent: Path) -> Path:
    if parent.is_symlink() or not parent.is_dir():
        raise ValueError(f"HOME親は既存の実ディレクトリ必須です: {parent}")
    resolved = parent.resolve(strict=True)
    return Path(tempfile.mkdtemp(prefix="tsuri_release_verify_home_", dir=resolved))


def install_engine_shim(home_root: Path, godot: str) -> Path:
    source = Path(godot) if os.path.sep in godot else Path(shutil.which(godot) or "")
    if not source.is_file():
        raise ValueError(f"選択Godotを解決できません: {godot}")
    source = source.resolve(strict=True)
    bin_dir = home_root / "bin"
    bin_dir.mkdir()
    shim = bin_dir / "godot"
    shim.symlink_to(source)
    return bin_dir


def resolve_godot(requested: str) -> str:
    path = Path(requested) if os.path.sep in requested else Path(shutil.which(requested) or "")
    if path.is_file():
        return str(path.resolve(strict=True))
    for name in ("godot", "godot4"):
        found = shutil.which(name)
        if found:
            return str(Path(found).resolve(strict=True))
    fallback = Path("/Applications/Godot.app/Contents/MacOS/Godot")
    if fallback.is_file():
        return str(fallback.resolve(strict=True))
    raise ValueError("Godot 4.xが見つかりません")


def prepare_output_root(raw: Path) -> Path:
    absolute = raw.expanduser().absolute()
    platform_aliases = {Path("/tmp"), Path("/var")}
    linked = [item for item in (absolute, *absolute.parents) if item.is_symlink() and item not in platform_aliases]
    if linked:
        raise ValueError(f"output path component symlinkは使用できません: {linked[0]}")
    absolute.mkdir(parents=True, exist_ok=True)
    if not absolute.is_dir():
        raise ValueError(f"outputは実ディレクトリ必須です: {absolute}")
    return absolute.resolve(strict=True)


def reject_source_output(raw: Path, root: Path) -> None:
    lexical = raw.expanduser().absolute()
    if lexical == root or root in lexical.parents or lexical.resolve(strict=False).is_relative_to(root):
        raise ValueError(f"outputはsource root外必須です: {lexical}")


def prepare_run_logs(output: Path) -> Path:
    logs_root = output / "logs"
    if logs_root.is_symlink():
        raise ValueError(f"logs symlinkは使用できません: {logs_root}")
    logs_root.mkdir(exist_ok=True)
    if not logs_root.is_dir():
        raise ValueError(f"logsは実ディレクトリ必須です: {logs_root}")
    run_logs = Path(tempfile.mkdtemp(prefix="run_", dir=logs_root.resolve(strict=True)))
    return run_logs


def git_value(root: Path, *args: str) -> str:
    return subprocess.check_output(["git", "-C", str(root), *args], text=True).strip()


def parse_export_evidence(path: Path | None) -> dict[str, object]:
    if path is None or not path.is_file():
        return {"status": "not_provided", "contract": "export_launch_verify.sh生成のartifacts.sha256をRC時に指定"}
    fields = dict(line.split("=", 1) for line in path.read_text(encoding="utf-8").splitlines() if "=" in line)
    required = {
        "source_commit",
        "source_tree",
        "debug_pck_sha256",
        "debug_pck",
        "release_pck_sha256",
        "release_pck",
        "release_pack_manifest_sha256",
        "release_pack_manifest",
        "release_pack_manifest_count",
        "debug_app",
        "debug_app_manifest",
        "debug_app_manifest_count",
        "debug_app_manifest_sha256",
        "release_app",
        "release_app_manifest",
        "release_app_manifest_count",
        "release_app_manifest_sha256",
    }
    missing = sorted(required - set(fields))
    if missing:
        raise ValueError(f"export証跡の必須field不足: {', '.join(missing)}")
    hash_fields = {
        "source_commit",
        "source_tree",
        "debug_pck_sha256",
        "release_pck_sha256",
        "release_pack_manifest_sha256",
        "debug_app_manifest_sha256",
        "release_app_manifest_sha256",
    }
    for key in hash_fields:
        if not re.fullmatch(r"[0-9a-f]{40,64}", fields[key]):
            raise ValueError(f"export証跡のhash形式不正: {key}")
    for path_key, hash_key in (("debug_pck", "debug_pck_sha256"), ("release_pck", "release_pck_sha256"), ("release_pack_manifest", "release_pack_manifest_sha256")):
        artifact = Path(fields.get(path_key, ""))
        if not artifact.is_file() or sha256(artifact) != fields[hash_key]:
            raise ValueError(f"export成果物hash不一致または消失: {path_key}")
    pack_count = fields["release_pack_manifest_count"]
    if not re.fullmatch(r"[1-9][0-9]*", pack_count):
        raise ValueError("release pack manifest count形式不正")
    pack_manifest = Path(fields["release_pack_manifest"])
    if len(pack_manifest.read_bytes().splitlines()) != int(pack_count):
        raise ValueError("release pack manifest entry数不一致")
    bundles: dict[str, dict[str, object]] = {}
    for prefix in ("debug", "release"):
        app_field = Path(fields[f"{prefix}_app"])
        manifest_field = Path(fields[f"{prefix}_app_manifest"])
        if not app_field.is_absolute() or not manifest_field.is_absolute():
            raise ValueError(f"export app/manifest pathは絶対path必須です: {prefix}")
        app = validate_bundle_root(app_field)
        manifest = validate_manifest_file(manifest_field, app)
        count_value = fields[f"{prefix}_app_manifest_count"]
        if not re.fullmatch(r"[1-9][0-9]*", count_value):
            raise ValueError(f"export app manifest count形式不正: {prefix}")
        expected_count = int(count_value)
        expected_sha256 = fields[f"{prefix}_app_manifest_sha256"]
        if sha256(manifest) != expected_sha256:
            raise ValueError(f"export app manifest hash不一致: {prefix}")
        snapshot = bundle_manifest_snapshot(app)
        if snapshot["count"] != expected_count:
            raise ValueError(f"export app bundle entry数不一致: {prefix}")
        if snapshot["sha256"] != expected_sha256 or manifest.read_bytes() != snapshot["data"]:
            raise ValueError(f"export app bundle manifest不一致: {prefix}")
        bundles[prefix] = {
            "app": str(app),
            "manifest": str(manifest),
            "count": expected_count,
            "sha256": expected_sha256,
        }
    return {
        "status": "consumed",
        "path": str(path),
        "sha256": sha256(path),
        "fields": fields,
        "bundles": bundles,
    }


def validate_export_run_log(path: Path, artifact_log: Path, godot_version: str, template_version: str, template: Path) -> dict[str, object]:
    text = path.read_text(encoding="utf-8")
    errors = unexplained_errors(text, "export_evidence", EXPORT_ERROR_SCOPE)
    if errors:
        raise ValueError(f"export実行ログに未説明ERRORがあります: {errors[0]}")
    if not template.is_file():
        raise ValueError("RC検証に対応するexport templateがありません")
    for line in (f"Godot: {godot_version}", f"Template: {template_version} ({template})", f"Artifact hashes: {artifact_log}", "export_launch_verify: PASS"):
        if line not in text.splitlines():
            raise ValueError(f"export実行ログの契約行不足/不一致: {line}")
    export_warnings = warning_summary(text, "export")
    if export_warnings["unexplained"]:
        raise ValueError(f"export実行ログに未説明WARNINGがあります: {export_warnings['unexplained'][0]}")
    return {"path": str(path), "sha256": sha256(path), "warnings": export_warnings, "template_sha256_at_release_verify": sha256(template), "artifact_log_sha256": sha256(artifact_log)}


def git_snapshot(root: Path) -> dict[str, object]:
    porcelain = git_value(root, "status", "--porcelain")
    digest = hashlib.sha256()
    for args in (("diff", "--binary", "--no-ext-diff"), ("diff", "--cached", "--binary", "--no-ext-diff")):
        digest.update(subprocess.check_output(["git", "-C", str(root), *args]))
    untracked = subprocess.check_output(["git", "-C", str(root), "ls-files", "--others", "--exclude-standard", "-z"]).split(b"\0")
    for raw in sorted(item for item in untracked if item):
        relative = raw.decode("utf-8", errors="surrogateescape")
        path = root / relative
        digest.update(raw + b"\0")
        if path.is_symlink():
            digest.update(b"symlink\0" + os.readlink(path).encode("utf-8", errors="surrogateescape"))
        elif path.is_file():
            digest.update(b"file\0" + bytes.fromhex(sha256(path)))
        else:
            digest.update(b"other\0")
    return {
        "root": str(root.resolve()),
        "commit": git_value(root, "rev-parse", "HEAD^{commit}"),
        "tree": git_value(root, "rev-parse", "HEAD^{tree}"),
        "dirty": bool(porcelain),
        "porcelain_sha256": hashlib.sha256(porcelain.encode()).hexdigest(),
        "worktree_content_sha256": digest.hexdigest(),
    }


def run_preflight(root: Path, env: dict[str, str], home_root: Path, logs: Path) -> tuple[list[dict[str, object]], bool]:
    """release verifier自身の検証を、本体の前に一度ずつfail-fastで実行する。"""
    results: list[dict[str, object]] = []
    preflight_timeout = env.get("TSURI_RELEASE_PREFLIGHT_TIMEOUT_SECONDS", "900")
    for index, (name, script_name) in enumerate(PREFLIGHTS, 1):
        script = root / "tools" / script_name
        preflight_home = home_root / f"preflight_{index:03d}"
        preflight_home.mkdir()
        preflight_env = env | {
            "HOME": str(preflight_home),
            "TSURI_GODOT_HOME": str(preflight_home),
            "TSURI_RELEASE_TEST_TIMEOUT_SECONDS": preflight_timeout,
        }
        for key in PREFLIGHT_ENV_INPUTS:
            preflight_env.pop(key, None)
        command = [sys.executable, str(script)] if script.suffix == ".py" else [str(script)]
        try:
            execution = run(command, root, preflight_env, logs / f"preflight_{index:03d}_{name}.log", "preflight", script_name)
        except Exception as exc:
            record: dict[str, object] = {
                "name": name,
                "script": str(script),
                "status": "failed",
                "error": f"{type(exc).__name__}: {exc}",
            }
            results.append(record)
            return results, False
        record = {"name": name, "script": str(script), **execution}
        warnings = execution["warnings"]
        passed = execution["exit_code"] == 0 and not execution["timed_out"] and not execution["unexplained_errors"] and not warnings["unexplained"]
        record["status"] = "passed" if passed else "failed"
        results.append(record)
        if record["status"] != "passed":
            return results, False
    return results, True


def main(argv: Iterable[str] | None = None, *, _run_preflight: bool = True) -> int:
    previous_sigterm_handler = signal.getsignal(signal.SIGTERM)
    signal.signal(signal.SIGTERM, raise_release_verify_terminated)
    try:
        return _main(argv, _run_preflight=_run_preflight)
    finally:
        signal.signal(signal.SIGTERM, previous_sigterm_handler)


def _main(argv: Iterable[str] | None = None, *, _run_preflight: bool = True) -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", type=Path, default=Path(__file__).resolve().parent.parent)
    parser.add_argument("--manifest", type=Path)
    parser.add_argument("--output-dir", type=Path)
    parser.add_argument("--rc", action="store_true")
    args = parser.parse_args(argv)
    root = args.root.resolve()
    manifest = args.manifest or root / "tools/release_test_manifest.txt"
    output_input = args.output_dir or Path(os.environ.get("TSURI_RELEASE_VERIFY_OUTPUT", "/tmp/tsuri_release_verify"))
    reject_source_output(output_input, root)
    output = prepare_output_root(output_input)
    report_path = output / "release_verify_report.json"
    report: dict[str, object] = {
        "schema_version": 2,
        "status": "running",
        "mode": "rc" if args.rc else "skeleton",
        "started_at_unix": time.time(),
        "run_logs": None,
        "preflight": None,
    }
    atomic_json(report_path, report)  # 旧PASSを最初に無効化する
    home_root: Path | None = None
    try:
        logs = prepare_run_logs(output)
        report["run_logs"] = str(logs)
        atomic_json(report_path, report)
        manifest_start = manifest_file_snapshot(manifest)
        source_start = git_snapshot(root)
        source_commit = source_start["commit"]
        source_tree = source_start["tree"]
        dirty = source_start["dirty"]
        parent = Path(os.environ.get("TSURI_RELEASE_HOME_PARENT", tempfile.gettempdir()))
        home_root = create_run_home(parent)
        godot = resolve_godot(os.environ.get("GODOT_BIN", "/Applications/Godot.app/Contents/MacOS/Godot"))
        engine_bin = install_engine_shim(home_root, godot)
        env = preserve_python_user_base(os.environ.copy())
        env.pop("TSURI_SETTINGS_SMOKE_ALLOW", None)
        env.pop("TSURI_QA_ISOLATED_HOME", None)
        env.pop("TSURI_QA_RUN_TOKEN", None)
        env.pop("TSURI_QA_REJECT_RAW_HOME_PROBE", None)
        env["PATH"] = f"{engine_bin}{os.pathsep}{env.get('PATH', '')}"
        if _run_preflight:
            preflight, preflight_passed = run_preflight(root, env, home_root, logs)
            report["preflight"] = preflight
            source_after_preflight = git_snapshot(root)
            manifest_after_preflight = manifest_file_snapshot(manifest)
            report["preflight_source"] = {
                "start": source_start,
                "end": source_after_preflight,
                "stable": source_after_preflight == source_start,
            }
            report["preflight_manifest"] = {
                "start": manifest_start,
                "end": manifest_after_preflight,
                "stable": manifest_after_preflight == manifest_start,
            }
            atomic_json(report_path, report)
            if manifest_after_preflight != manifest_start:
                raise ValueError("manifestがpreflight中に変更されました")
            if source_after_preflight != source_start:
                raise ValueError("sourceがpreflight中に変更されました")
            if not preflight_passed:
                raise ValueError("release preflightが失敗したため本体を開始しません")
        manifest_entries, manifest_after_preflight = read_manifest_snapshot(manifest)
        if manifest_after_preflight != manifest_start:
            raise ValueError("manifestがpreflight中に変更されました")
        classified = classify(discover(root), manifest_entries)
        setup_env = env | {"TSURI_RELEASE_TEST_TIMEOUT_SECONDS": env.get("TSURI_RELEASE_SETUP_TIMEOUT_SECONDS", "30")}
        setup = run([godot, "--version"], root, setup_env, logs / "setup_godot_version.log")
        report["setup"] = setup
        if setup["exit_code"] != 0 or setup["unexplained_errors"] or setup["warnings"]["unexplained"]:
            raise ValueError("Godot --version setupが失敗しました")
        version = Path(setup["log"]).read_text(encoding="utf-8").strip()
        if not version:
            raise ValueError("Godot --versionが空です")
        template_version = version.split(".official.", 1)[0]
        template = Path.home() / "Library/Application Support/Godot/export_templates" / template_version / "macos.zip"
        artifact_env = os.environ.get("TSURI_EXPORT_ARTIFACT_LOG")
        artifact_log = Path(artifact_env).resolve() if artifact_env else None
        export_evidence = parse_export_evidence(artifact_log)
        if export_evidence["status"] == "consumed" and (export_evidence["fields"]["source_commit"] != source_commit or export_evidence["fields"]["source_tree"] != source_tree):
            raise ValueError("export証跡のsource commit/treeが検証対象と一致しません")
        export_run_log = None
        rc_evidence_start = None
        if args.rc:
            if dirty or artifact_log is None or export_evidence["status"] != "consumed":
                raise ValueError("RC検証はclean worktreeとTSURI_EXPORT_ARTIFACT_LOG必須です")
            run_log_env = os.environ.get("TSURI_EXPORT_VERIFY_LOG")
            if not run_log_env:
                raise ValueError("RC検証はexport_launch_verify.sh全stdoutのTSURI_EXPORT_VERIFY_LOG必須です")
            export_run_log = validate_export_run_log(Path(run_log_env).resolve(), artifact_log, version, template_version, template)
            rc_evidence_start = {"artifacts": export_evidence, "run_log": export_run_log, "template_sha256": sha256(template)}
        results: list[dict[str, object]] = []
        validate_home = home_root / "validation"
        validate_home.mkdir()
        validate_env = env | {"HOME": str(validate_home), "TSURI_GODOT_HOME": str(validate_home)}
        validation = run([str(root / "tools/validate_project.sh")], root, validate_env, logs / "000_validate_project.log", "validation")
        validation["status"] = "passed" if validation["exit_code"] == 0 and not validation["unexplained_errors"] and not validation["warnings"]["unexplained"] else "failed"
        failed = validation["status"] == "failed"
        save_done = False
        for index, (test, runner) in enumerate(classified, 1):
            budget = timeout_budget(test, env)
            record: dict[str, object] = {"test": test, "runner": runner, "timeout_seconds": budget}
            if runner == "export_evidence":
                record.update(
                    status="delegated_evidence" if args.rc else "pending_rc_evidence",
                    warnings=export_run_log["warnings"] if args.rc and export_run_log is not None else {"count": 0, "distinct_samples": [], "unexplained": []},
                )
            elif runner == "save_system" and save_done:
                record.update(status="covered_by_save_system_verify", warnings={"count": 0, "distinct_samples": []})
            else:
                test_home = home_root / f"test_{index:03d}"
                test_home.mkdir()
                test_env = env | {"HOME": str(test_home), "TSURI_GODOT_HOME": str(test_home), "TSURI_RELEASE_TEST_TIMEOUT_SECONDS": str(budget)}
                if runner == "settings_smoke":
                    isolated_home = str(test_home.resolve(strict=True))
                    run_token = secrets.token_hex(24)
                    (test_home / ".tsuri_settings_qa_guard").write_text(run_token, encoding="utf-8")
                    test_env.update(HOME=isolated_home, TSURI_GODOT_HOME=isolated_home, TSURI_SETTINGS_SMOKE_ALLOW="1", TSURI_QA_ISOLATED_HOME=isolated_home, TSURI_QA_RUN_TOKEN=run_token)
                if runner == "save_system":
                    command = [str(root / "tools/save_system_verify.sh")]
                elif runner == "direct_script":
                    command = [godot, "--headless", "--path", str(root), "--script", f"res://{test}"]
                else:
                    command = [godot, "--headless", "--path", str(root), f"res://{test}"]
                execution = run(command, root, test_env, logs / f"{index:03d}_{Path(test).stem}.log", runner, test)
                save_done |= runner == "save_system"
                execution["status"] = "passed" if execution["exit_code"] == 0 and not execution["unexplained_errors"] and not execution["warnings"]["unexplained"] else "failed"
                record.update(execution)
                failed |= execution["status"] == "failed"
            results.append(record)
        rc_evidence_end = None
        if args.rc:
            assert artifact_log is not None
            run_log_path = Path(os.environ["TSURI_EXPORT_VERIFY_LOG"]).resolve()
            rc_evidence_end = {"artifacts": parse_export_evidence(artifact_log), "run_log": validate_export_run_log(run_log_path, artifact_log, version, template_version, template), "template_sha256": sha256(template)}
            if rc_evidence_end != rc_evidence_start:
                failed = True
        manifest_end = read_manifest_snapshot(manifest)[1] if manifest.is_file() and not manifest.is_symlink() else {"path": None, "sha256": None}
        if manifest_end != manifest_start:
            failed = True
        shutil.rmtree(home_root)
        home_root = None
        source_end = git_snapshot(root)
        if source_end != source_start:
            failed = True
        report.update(
            status="failed" if failed else ("rc_passed" if args.rc else "skeleton_passed"),
            source={"start": source_start, "end": source_end, "stable": source_end == source_start},
            godot={"version": version, "binary": godot},
            setup=setup,
            export_template={"version": template_version, "path": str(template), "present": template.is_file(), "sha256": sha256(template) if template.is_file() else None},
            discovery={"patterns": ["tools/**/*_{smoke,audit}.tscn", "non-scene tools/**/*_{smoke,audit}.gd"], "count": len(classified), "manifest": {"start": manifest_start, "end": manifest_end, "stable": manifest_start == manifest_end}},
            validation=validation,
            export_evidence=export_evidence,
            export_verify_run_log=export_run_log,
            rc_evidence={"start": rc_evidence_start, "end": rc_evidence_end, "stable": rc_evidence_start == rc_evidence_end if args.rc else None},
            tests=results,
            warnings={"count": int(validation["warnings"]["count"]) + sum(int(item["warnings"]["count"]) for item in results), "distinct_samples": sorted(set(validation["warnings"]["distinct_samples"]).union(*(item["warnings"]["distinct_samples"] for item in results)))[:50]},
            rc_remaining=["同一RCの署名・公証判断と最終成果物hash", "最終配布ZIPのhash", "RIGHTS-01B・性能/soak・3難易度9セル受入"],
        )
        atomic_json(report_path, report)
        print(f"release_verify: {'FAIL' if failed else 'PASS'} ({len(classified)} tests)")
        print(f"report: {report_path}")
        return 1 if failed else 0
    except BaseException as exc:
        cleanup_error = None
        if home_root is not None:
            try:
                shutil.rmtree(home_root)
            except BaseException as cleanup_exc:
                cleanup_error = f"{type(cleanup_exc).__name__}: {cleanup_exc}"
        report.update(status="failed", error=f"{type(exc).__name__}: {exc}", failed_at_unix=time.time())
        if cleanup_error:
            report["cleanup_error"] = cleanup_error
        atomic_json(report_path, report)
        print(f"release_verify: FAIL: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
