#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
source "$ROOT/tools/title_exterior_evidence_lock.sh"
fixture_lock_root="${TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT:-$ROOT}"
if [[ "$TITLE_EXTERIOR_EVIDENCE_LOCK_DIR" != "/private/tmp/tsuri_title_exterior_evidence_publish.lock" ]] && ! title_exterior_is_owned_fixture_worktree "$ROOT" "$fixture_lock_root"; then
	echo "canonical repository same-state capture cannot override the production evidence lock path" >&2
	exit 125
fi
BASELINE_REF="7d3f159e70bcfea4f94d54871afe7c140c766007"
GODOT_BIN="${GODOT_BIN:-/Applications/Godot.app/Contents/MacOS/Godot}"
EVIDENCE_DIR="$ROOT/docs/qa/evidence/title"
CAPTURE_HARNESS_PATH="tools/title_preview.gd"
SAME_STATE_FOCUSED="${TSURI_TITLE_EXTERIOR_SAME_STATE_FOCUSED:-0}"
WORKTREE_STATUS=""
if [[ "$SAME_STATE_FOCUSED" == "1" ]]; then
	focused_fixture_root="${TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT:-}"
	title_exterior_is_owned_fixture_worktree "$ROOT" "$focused_fixture_root" || {
		echo "same-state focused mode requires an owned fixture worktree" >&2
		exit 125
	}
fi
if [[ "$SAME_STATE_FOCUSED" != "1" ]]; then
	WORKTREE_STATUS="$(git -C "$ROOT" status --porcelain=v1 --untracked-files=all)"
	if [[ -n "$WORKTREE_STATUS" ]]; then
		echo "same-state capture requires a clean after worktree before evidence publish:" >&2
		echo "$WORKTREE_STATUS" >&2
		exit 1
	fi
	AFTER_HEAD="$(git -C "$ROOT" rev-parse --verify HEAD^{commit})"
	AFTER_TREE="$(git -C "$ROOT" rev-parse --verify HEAD^{tree})"
	CAPTURE_HARNESS_BLOB="$(git -C "$ROOT" hash-object -- "$ROOT/$CAPTURE_HARNESS_PATH")"
else
	WORKTREE_STATUS=""
	AFTER_HEAD=""
	AFTER_TREE=""
	CAPTURE_HARNESS_BLOB=""
fi
capture_temp_parent="${TSURI_TITLE_EXTERIOR_CAPTURE_TEMP_PARENT:-/private/tmp}"
[[ -d "$capture_temp_parent" && ! -L "$capture_temp_parent" ]] || {
	echo "same-state capture temp parent must be a physical directory: $capture_temp_parent" >&2
	exit 1
}
capture_temp_parent="$(cd "$capture_temp_parent" && pwd -P)"
case "$capture_temp_parent" in
	/private/tmp|/private/tmp/tsuri_title_*) ;;
	*)
		echo "same-state capture temp parent is outside private tmp: $capture_temp_parent" >&2
		exit 1
		;;
esac
pause_marker="${TSURI_TITLE_EXTERIOR_PAUSE_BEFORE_PUBLISH_MARKER:-}"
pause_gate="${TSURI_TITLE_EXTERIOR_PAUSE_BEFORE_PUBLISH_GATE:-}"
pause_marker_created=0
pause_marker_device_inode=""
pause_marker_owner=""
pause_marker_content=""
capture_root=""
baseline_home=""
after_home=""
transaction_root=""
transaction_committed=0
focused_stage_temp=""
focused_stage_temp_inode=""

early_cleanup_capture() {
	local exit_status="${1:-$?}"
	trap - EXIT HUP INT TERM ERR
	for _early_path in "$capture_root" "$baseline_home" "$after_home"; do
		if [[ -n "${_early_path:-}" && -d "$_early_path" && ! -L "$_early_path" ]]; then
			find "$_early_path" -depth -delete
		fi
	done
	exit "$exit_status"
}
trap 'early_cleanup_capture 129' HUP
trap 'early_cleanup_capture 130' INT
trap 'early_cleanup_capture 143' TERM
validate_pause_path() {
	local kind="$1" requested="$2" parent base canonical pause_root
	[[ -n "$requested" ]] || return 0
	pause_root="${TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT:-}"
	[[ -n "$pause_root" ]] && title_exterior_is_owned_fixture_root "$pause_root" || {
		echo "same-state pause $kind requires an owned physical fixture root" >&2
		exit 125
	}
	pause_root="$(cd "$pause_root" && pwd -P)"
	parent="$(dirname "$requested")"
	base="$(basename "$requested")"
	[[ "$base" != "." && "$base" != ".." && "$base" != "/" && "$base" != *"/"* ]] || {
		echo "same-state pause $kind must be a simple file path: $requested" >&2
		exit 1
	}
	[[ -d "$parent" && ! -L "$parent" ]] || {
		echo "same-state pause $kind parent must be a physical directory: $parent" >&2
		exit 1
	}
	canonical="$(cd "$parent" && pwd -P)"
	case "$canonical" in
		/private/tmp/tsuri_title_*) ;;
		*)
			echo "same-state pause $kind path is outside private tmp: $canonical" >&2
			exit 1
			;;
	 esac
	[[ "$parent" == "$pause_root" && "$canonical" == "$pause_root" ]] || {
		echo "same-state pause $kind must be a direct child of its owned fixture root: $requested" >&2
		exit 125
	}
	if [[ "$kind" == marker ]]; then
		[[ ! -e "$requested" && ! -L "$requested" ]] || {
			echo "same-state pause marker must start absent and non-symlink: $requested" >&2
			exit 1
		}
	else
		[[ -f "$requested" && ! -L "$requested" ]] || {
			echo "same-state pause gate must be a regular non-symlink file: $requested" >&2
			exit 1
		}
	fi
}
validate_pause_path marker "$pause_marker"
validate_pause_path gate "$pause_gate"
capture_root="$(mktemp -d "$capture_temp_parent/tsuri_title_exterior_same_state_capture.XXXXXX")"
baseline_root="$capture_root/baseline"
after_root="$capture_root/after"
baseline_home="$(mktemp -d "$capture_temp_parent/tsuri_title_exterior_baseline_home.XXXXXX")"
after_home="$(mktemp -d "$capture_temp_parent/tsuri_title_exterior_after_home.XXXXXX")"
transaction_parent="${TSURI_TITLE_EXTERIOR_TRANSACTION_PARENT:-/private/tmp}"
transaction_targets=()
for state in normal empty occupied 3slot difficulty overwrite storage_blocked invalid_artifact; do
	transaction_targets+=(
		"$EVIDENCE_DIR/2026-07-27_u04_before_${state}.png"
		"$EVIDENCE_DIR/2026-07-27_u04_after_${state}.png"
		"$EVIDENCE_DIR/2026-07-27_u04_before_after_${state}.png"
		"$EVIDENCE_DIR/2026-07-27_u04_shrink_${state}.png"
	)
done
transaction_targets+=(
	"$EVIDENCE_DIR/2026-07-27_u04_same_state_capture_manifest.txt"
)

atomic_replace_locked() {
	local source_path="$1" target_path="$2" gate_path="${3:-}" helper="$ROOT/tools/title_exterior_atomic_publish.py"
	local -a args=(replace
		--source "$source_path" --target "$target_path"
		--lock-path "$TITLE_EXTERIOR_EVIDENCE_LOCK_DIR"
		--token-path "$TITLE_EXTERIOR_EVIDENCE_LOCK_TOKEN_FILE"
		--mutex-path "$TITLE_EXTERIOR_EVIDENCE_LOCK_MUTEX_PATH"
		--expected-pid "$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_PID"
		--expected-token "$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_TOKEN"
		--expected-inode "$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_INODE"
		--expected-token-inode "$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_TOKEN_INODE")
	if [[ -n "$gate_path" ]]; then
		args+=(--gate "$gate_path")
	fi
	python3 "$helper" "${args[@]}"
}

copy_stage_to_evidence() {
	local source_path="$1" evidence_dir="$2" helper="$ROOT/tools/title_exterior_atomic_publish.py"
	python3 - "$source_path" "$evidence_dir" "$helper" <<'PY'
import importlib.util
import os
import secrets
import stat
import sys
from pathlib import Path

source_path = Path(sys.argv[1])
evidence_path = Path(sys.argv[2])
helper_path = Path(sys.argv[3]).resolve()
spec = importlib.util.spec_from_file_location("title_exterior_atomic_publish", helper_path)
module = importlib.util.module_from_spec(spec)
assert spec.loader is not None
spec.loader.exec_module(module)

nofollow = getattr(os, "O_NOFOLLOW", 0)
cloexec = getattr(os, "O_CLOEXEC", 0)
source_parent_fd = -1
source_fd = -1
evidence_fd = -1
temp_fd = -1
temp_name = ""
temp_identity = None
staging_succeeded = False

try:
    source_parent_fd, source_parent_chain = module._open_stable_directory_chain(source_path.parent)
    source_fd = os.open(
        source_path.name,
        os.O_RDONLY | nofollow | cloexec,
        dir_fd=source_parent_fd,
    )
    source_stat = os.fstat(source_fd)
    source_path_stat = os.stat(source_path.name, dir_fd=source_parent_fd, follow_symlinks=False)
    source_mode = stat.S_IMODE(source_stat.st_mode)
    if (
        not stat.S_ISREG(source_stat.st_mode)
        or source_stat.st_uid != os.getuid()
        or source_mode & 0o022
        or (source_stat.st_dev, source_stat.st_ino)
        != (source_path_stat.st_dev, source_path_stat.st_ino)
    ):
        raise RuntimeError("same-state stage source must be an owned regular file")
    module._assert_stable_directory_chain(source_parent_fd, source_path.parent, source_parent_chain)

    evidence_fd, expected_chain = module._open_stable_directory_chain(evidence_path)
    evidence_stat = os.fstat(evidence_fd)
    evidence_path_stat = os.stat(evidence_path, follow_symlinks=False)
    if (
        not stat.S_ISDIR(evidence_stat.st_mode)
        or evidence_stat.st_uid != os.getuid()
        or (evidence_stat.st_dev, evidence_stat.st_ino)
        != (evidence_path_stat.st_dev, evidence_path_stat.st_ino)
    ):
        raise RuntimeError("same-state evidence directory identity changed before staging")
    module._assert_stable_directory_chain(evidence_fd, evidence_path, expected_chain)

    for _ in range(100):
        candidate = f".u04_same_state_stage.{os.getpid()}.{secrets.token_hex(8)}"
        try:
            temp_fd = os.open(
                candidate,
                os.O_WRONLY | os.O_CREAT | os.O_EXCL | nofollow | cloexec,
                0o600,
                dir_fd=evidence_fd,
            )
            temp_name = candidate
            break
        except FileExistsError:
            continue
    else:
        raise RuntimeError("same-state evidence staging temp could not be created")

    temp_stat = os.fstat(temp_fd)
    temp_identity = (temp_stat.st_dev, temp_stat.st_ino)
    os.fchmod(temp_fd, source_mode)
    copied_size = 0
    with os.fdopen(temp_fd, "wb") as destination:
        temp_fd = -1
        with os.fdopen(os.dup(source_fd), "rb") as source:
            while True:
                chunk = source.read(1024 * 1024)
                if not chunk:
                    break
                destination.write(chunk)
                copied_size += len(chunk)
        destination.flush()
        os.fsync(destination.fileno())
    temp_stat = os.stat(temp_name, dir_fd=evidence_fd, follow_symlinks=False)
    current_source_stat = os.fstat(source_fd)
    current_source_path_stat = os.stat(source_path.name, dir_fd=source_parent_fd, follow_symlinks=False)
    if (
        not stat.S_ISREG(temp_stat.st_mode)
        or temp_stat.st_uid != os.getuid()
        or stat.S_IMODE(temp_stat.st_mode) != source_mode
        or temp_stat.st_size != copied_size
        or copied_size != source_stat.st_size
        or (temp_stat.st_dev, temp_stat.st_ino) != temp_identity
        or (current_source_stat.st_dev, current_source_stat.st_ino)
        != (source_stat.st_dev, source_stat.st_ino)
        or current_source_stat.st_size != source_stat.st_size
        or (current_source_path_stat.st_dev, current_source_path_stat.st_ino)
        != (source_stat.st_dev, source_stat.st_ino)
    ):
        raise RuntimeError("same-state evidence staging temp identity/owner/mode/size changed")
    module._assert_stable_directory_chain(source_parent_fd, source_path.parent, source_parent_chain)
    os.fsync(evidence_fd)
    module._assert_stable_directory_chain(evidence_fd, evidence_path, expected_chain)
    staging_succeeded = True
    print(f"{temp_name}\t{temp_stat.st_dev}:{temp_stat.st_ino}")
finally:
    if temp_fd >= 0:
        os.close(temp_fd)
    if not staging_succeeded and temp_name and temp_identity is not None and evidence_fd >= 0:
        try:
            current = os.stat(temp_name, dir_fd=evidence_fd, follow_symlinks=False)
            if (
                stat.S_ISREG(current.st_mode)
                and current.st_uid == os.getuid()
                and (current.st_dev, current.st_ino) == temp_identity
            ):
                os.unlink(temp_name, dir_fd=evidence_fd)
                os.fsync(evidence_fd)
        except FileNotFoundError:
            pass
    if source_fd >= 0:
        os.close(source_fd)
    if source_parent_fd >= 0:
        os.close(source_parent_fd)
    if evidence_fd >= 0:
        os.close(evidence_fd)
PY
}

remove_owned_stage_temp() {
	local temp_path="$1" expected_inode="$2"
	[[ -n "$temp_path" && -n "$expected_inode" ]] || return 0
	python3 - "$temp_path" "$expected_inode" <<'PY'
import os
import stat
import sys
from pathlib import Path

temp_path = Path(sys.argv[1])
expected_inode = sys.argv[2]
nofollow = getattr(os, "O_NOFOLLOW", 0)
cloexec = getattr(os, "O_CLOEXEC", 0)
parent_fd = -1
entry_fd = -1
try:
    parent_fd = os.open(
        temp_path.parent,
        os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | nofollow | cloexec,
    )
    try:
        entry_fd = os.open(temp_path.name, os.O_RDONLY | nofollow | cloexec, dir_fd=parent_fd)
    except FileNotFoundError:
        raise SystemExit(0)
    entry_stat = os.fstat(entry_fd)
    path_stat = os.stat(temp_path.name, dir_fd=parent_fd, follow_symlinks=False)
    if (
        not stat.S_ISREG(entry_stat.st_mode)
        or entry_stat.st_uid != os.getuid()
        or (entry_stat.st_dev, entry_stat.st_ino) != (path_stat.st_dev, path_stat.st_ino)
        or f"{entry_stat.st_dev}:{entry_stat.st_ino}" != expected_inode
    ):
        raise SystemExit(125)
    os.unlink(temp_path.name, dir_fd=parent_fd)
finally:
    if entry_fd >= 0:
        os.close(entry_fd)
    if parent_fd >= 0:
        os.close(parent_fd)
PY
}

bind_staged_temp_record() {
	local record="$1" name inode
	name="${record%%$'\t'*}"
	inode="${record#*$'\t'}"
	[[ "$record" == *$'\t'* && -n "$name" && "$inode" =~ ^[0-9]+:[0-9]+$ ]] || return 125
	focused_stage_temp="$EVIDENCE_DIR/$name"
	focused_stage_temp_inode="$inode"
}

rollback_transaction() {
	local target target_base restore_tmp recovery_tmp barrier_marker barrier_gate
	if [[ -z "$transaction_root" || ! -d "$transaction_root/backup" ]]; then
		return 0
	fi
	if ! lock_matches_snapshot; then
		echo "same-state rollback refused: evidence lock owner/token/inode changed; preserving recovery transaction root: $transaction_root" >&2
		return 1
	fi
	if [[ "${TSURI_TITLE_EXTERIOR_ROLLBACK_FAIL:-0}" == "1" ]]; then
		echo "injected same-state rollback failure" >&2
		return 1
	fi
	for target in "${transaction_targets[@]}"; do
		lock_matches_snapshot || {
			echo "same-state rollback refused before target restore: $target" >&2
			return 1
		}
		target_base="${target##*/}"
		restore_tmp="$(mktemp "${target%/*}/.u04_same_state_restore.XXXXXX")" || return 1
		cp "$transaction_root/backup/$target_base" "$restore_tmp" || return 1
		if ! lock_matches_snapshot; then
			mkdir -p "$transaction_root/recovery"
			recovery_tmp="$transaction_root/recovery/${target_base}.$$.restore"
			if ! mv -f "$restore_tmp" "$recovery_tmp"; then
				echo "same-state rollback lost staged recovery copy: $target" >&2
				return 1
			fi
			echo "same-state rollback refused immediately before restore; retained staged recovery: $recovery_tmp" >&2
			return 1
		fi
		barrier_marker=""
		barrier_gate=""
		if [[ "$target" == "${transaction_targets[0]}" && -n "${TSURI_TITLE_EXTERIOR_ROLLBACK_AFTER_CHECK_MARKER:-}" ]]; then
			barrier_marker="$TSURI_TITLE_EXTERIOR_ROLLBACK_AFTER_CHECK_MARKER"
			barrier_gate="${TSURI_TITLE_EXTERIOR_ROLLBACK_AFTER_CHECK_GATE:-}"
			title_exterior_prepare_barrier_marker "$barrier_marker" "$barrier_gate" || return 1
		fi
		if ! atomic_replace_locked "$restore_tmp" "$target" "$barrier_gate"; then
			mkdir -p "$transaction_root/recovery"
			recovery_tmp="$transaction_root/recovery/${target_base}.$$.restore"
			mv -f "$restore_tmp" "$recovery_tmp" || return 1
			[[ -z "$barrier_marker" ]] || title_exterior_remove_barrier_marker "$barrier_marker" || true
			echo "same-state rollback refused at atomic restore boundary; retained staged recovery: $recovery_tmp" >&2
			return 1
		fi
		[[ -z "$barrier_marker" ]] || title_exterior_remove_barrier_marker "$barrier_marker" || return 1
	done
}

cleanup_capture() {
	local exit_status="$?"
	local rollback_failed=0
	trap - EXIT ERR
	trap '' HUP INT TERM
	set +e
	if [[ -n "$focused_stage_temp" ]]; then
		if ! remove_owned_stage_temp "$focused_stage_temp" "$focused_stage_temp_inode"; then
			exit_status=125
			echo "same-state staging temp identity changed; refusing cleanup: $focused_stage_temp" >&2
		fi
		focused_stage_temp=""
		focused_stage_temp_inode=""
	fi
	if [[ "$transaction_committed" != "1" ]]; then
		if ! rollback_transaction; then
			exit_status=125
			rollback_failed=1
			echo "same-state rollback failed; preserving recovery transaction root: $transaction_root" >&2
		fi
	fi
	if [[ -d "$capture_root" ]]; then
		find "$capture_root" -depth -delete
	fi
	if [[ -d "$baseline_home" ]]; then
		find "$baseline_home" -depth -delete
	fi
	if [[ -d "$after_home" ]]; then
		find "$after_home" -depth -delete
	fi
	if [[ "$rollback_failed" != "1" && -n "$transaction_root" && -d "$transaction_root" ]]; then
		find "$transaction_root" -depth -delete
	fi
	if [[ "$pause_marker_created" == "1" && -n "$pause_marker" ]]; then
		if ! title_exterior_remove_barrier_marker_with_identity \
			"$pause_marker" "$pause_marker_device_inode" "$pause_marker_owner" "$pause_marker_content";
		then
			exit_status=125
			echo "same-state pause marker ownership/content changed; refusing cleanup: $pause_marker" >&2
		fi
	fi
	release_title_exterior_evidence_lock
	trap - INT TERM
	exit "$exit_status"
}
trap cleanup_capture EXIT
trap 'exit 1' ERR
trap 'exit 130' INT
trap 'exit 143' TERM
acquire_title_exterior_evidence_lock
snapshot_title_exterior_evidence_lock || {
	echo "same-state capture could not snapshot evidence lock identity" >&2
	exit 125
}

if [[ "${TSURI_TITLE_EXTERIOR_SAME_STATE_FOCUSED:-0}" == "1" ]]; then
	focused_stage_root="$(mktemp -d "$capture_temp_parent/tsuri_title_exterior_same_state_focused.XXXXXX")"
	capture_root="$focused_stage_root"
	focused_source="$focused_stage_root/stage 日本語 file.png"
	focused_target="$EVIDENCE_DIR/published 日本語 target.png"
	[[ "$focused_stage_root" != "$EVIDENCE_DIR" ]] || exit 125
	printf 'same-state focused payload\n' >"$focused_source"
	chmod 644 "$focused_source"
	staged_temp_record="$(copy_stage_to_evidence "$focused_source" "$EVIDENCE_DIR")"
	bind_staged_temp_record "$staged_temp_record" || exit 125
	if ! atomic_replace_locked "$focused_stage_temp" "$focused_target"; then
		echo "same-state focused publish refused at atomic replace boundary" >&2
		exit 125
	fi
	focused_stage_temp=""
	focused_stage_temp_inode=""
	cmp -s "$focused_source" "$focused_target"
	[[ ! -e "$EVIDENCE_DIR/.u04_same_state_stage."* ]]
	transaction_committed=1
	echo "same-state-focused: rc=0 stage-parent-separate=1 target=published residue=0 process=0"
	exit 0
fi

assert_clean_after_source() {
	local status head tree harness_blob
	status="$(git -C "$ROOT" status --porcelain=v1 --untracked-files=all)"
	if [[ -n "$status" ]]; then
		echo "same-state capture requires a clean after worktree before evidence publish:" >&2
		echo "$status" >&2
		return 1
	fi
	head="$(git -C "$ROOT" rev-parse --verify HEAD^{commit})"
	tree="$(git -C "$ROOT" rev-parse --verify HEAD^{tree})"
	if [[ "$head" != "$AFTER_HEAD" || "$tree" != "$AFTER_TREE" ]]; then
		echo "same-state capture source changed during capture: expected $AFTER_HEAD/$AFTER_TREE, got $head/$tree" >&2
		return 1
	fi
	harness_blob="$(git -C "$ROOT" hash-object -- "$ROOT/$CAPTURE_HARNESS_PATH")"
	if [[ "$harness_blob" != "$CAPTURE_HARNESS_BLOB" ]]; then
		echo "same-state capture harness changed during capture: $CAPTURE_HARNESS_PATH" >&2
		return 1
	fi
}

assert_publish_lock_owner() {
	if ! lock_matches_snapshot; then
		echo "same-state publish refused: evidence lock owner/token/inode is no longer valid" >&2
		return 1
	fi
}

[[ -x "$GODOT_BIN" ]] || { echo "Godot not found: $GODOT_BIN" >&2; exit 1; }
[[ -d "$transaction_parent" && ! -L "$transaction_parent" ]] || {
	echo "same-state transaction parent must be a physical directory: $transaction_parent" >&2
	exit 1
}
transaction_parent="$(cd "$transaction_parent" && pwd -P)"
case "$transaction_parent" in
	/private/tmp|/private/tmp/tsuri_title_*) ;;
	*)
		echo "same-state transaction parent is outside private tmp: $transaction_parent" >&2
		exit 1
		;;
esac
mkdir -p "$baseline_root" "$after_root"
git -C "$ROOT" archive "$BASELINE_REF" | tar -x -C "$baseline_root"
# The QA harness is shared by both sides; the project/runtime source remains exactly BASELINE_REF.
cp "$ROOT/tools/title_preview.gd" "$baseline_root/tools/title_preview.gd"

run_bounded_import() {
	local project_root="$1"
	local home_root="$2"
	local log_path="$3"
	if ! HOME="$home_root" python3 "$ROOT/tools/export_command_runner.py" run \
		--timeout-seconds 60 --term-grace-seconds 1 --log "$log_path" -- \
		"$GODOT_BIN" --headless --editor --path "$project_root" --import --quit; then
		echo "Godot import did not complete for $project_root; log follows:" >&2
		cat "$log_path" >&2
		return 1
	fi
}

# A fresh archive has no Godot import/class cache. Complete that scan before the
# first visible capture so the baseline run cannot race project initialization.
mkdir -p "$baseline_home/Library/Application Support/tsuri_quest_umi/shader_cache"
mkdir -p "$after_home/Library/Application Support/tsuri_quest_umi/shader_cache"
run_bounded_import "$baseline_root" "$baseline_home" "$capture_root/baseline_import.log"
run_bounded_import "$ROOT" "$after_home" "$capture_root/after_import.log"

capture_state() {
	local project_root="$1"
	local home_root="$2"
	local state="$3"
	local output="$4"
	local capture_log="$capture_root/$(basename "$project_root")_${state}.log"
	local -a capture_env=(
		TSURI_QA_SANDBOX=1
		TSURI_QA_DETERMINISTIC=1
		TSURI_TITLE_PREVIEW_DETERMINISTIC_MTIME=1
		TSURI_TITLE_PREVIEW_ALLOW_MUTATION=1
		TSURI_TITLE_PREVIEW_OUT="$output"
		HOME="$home_root"
	)
	if [[ "$state" != "normal" ]]; then
		capture_env+=(TSURI_TITLE_PREVIEW_MODE="$state")
	fi
	rm -rf "$home_root"
	mkdir -p "$home_root/Library/Application Support/tsuri_quest_umi/shader_cache"
	if ! python3 "$ROOT/tools/export_command_runner.py" run \
		--timeout-seconds 60 --term-grace-seconds 1 --log "$capture_log" -- \
		env "${capture_env[@]}" "$GODOT_BIN" --path "$project_root" \
		"res://tools/title_preview.tscn"; then
		echo "title capture failed for state=$state project=$project_root; log follows:" >&2
		cat "$capture_log" >&2
		return 1
	fi
	test -s "$output"
}

for state in normal empty occupied 3slot difficulty overwrite storage_blocked invalid_artifact; do
	capture_state "$baseline_root" "$baseline_home" "$state" "$capture_root/baseline/$state.png"
	capture_state "$ROOT" "$after_home" "$state" "$capture_root/after/$state.png"
done

# No tracked evidence is touched until all 16 captures, comparisons, and
# manifest validation have completed in a private transaction directory.
for state in normal empty occupied 3slot difficulty overwrite storage_blocked invalid_artifact; do
	test -s "$capture_root/baseline/$state.png"
	test -s "$capture_root/after/$state.png"
done
assert_clean_after_source
transaction_root="$(mktemp -d "$transaction_parent/tsuri_title_exterior_same_state_transaction.XXXXXX")"
mkdir -p "$transaction_root/backup" "$transaction_root/stage"
for target in "${transaction_targets[@]}"; do
	test -f "$target" && [[ ! -L "$target" ]]
	cp "$target" "$transaction_root/backup/${target##*/}"
done
for state in normal empty occupied 3slot difficulty overwrite storage_blocked invalid_artifact; do
	cp "$capture_root/baseline/$state.png" "$transaction_root/stage/2026-07-27_u04_before_${state}.png"
	cp "$capture_root/after/$state.png" "$transaction_root/stage/2026-07-27_u04_after_${state}.png"
done
python3 "$ROOT/tools/build_title_exterior_comparison.py" "$transaction_root/stage"
{
	printf 'baseline_ref=%s\n' "$BASELINE_REF"
	printf 'after_head=%s\n' "$AFTER_HEAD"
	printf 'after_tree=%s\n' "$AFTER_TREE"
	printf 'after_worktree=clean\n'
	printf 'capture_harness_path=%s\n' "$CAPTURE_HARNESS_PATH"
	printf 'capture_harness_blob=%s\n' "$CAPTURE_HARNESS_BLOB"
	printf 'fixture=TSURI_TITLE_PREVIEW_DETERMINISTIC_MTIME=1; mtime=2026-07-27 09:00:00\n'
	printf 'states=normal,empty,occupied,3slot,difficulty,overwrite,storage_blocked,invalid_artifact\n'
	printf 'capture_source=git archive baseline plus clean after commit tree/runtime; no prior evidence image reused\n'
	printf 'capture_harness_rationale=after_head and after_tree identify the tracked runtime; capture_harness_blob identifies the shared title preview script, while bounded import rebuilds generated cache\n'
	printf 'import_guard=export_command_runner.py run --timeout-seconds 60 --term-grace-seconds 1 --headless --editor --import --quit; failure replays baseline_import.log/after_import.log and reaps process group\n'
	printf 'render_determinism=runtime raster byte/pixel determinism is not guaranteed; source/procedure/harness/mtime are fixed and exact saved bytes are bound below\n'
	printf 'saved_png_sha256_begin\n'
	for state in normal empty occupied 3slot difficulty overwrite storage_blocked invalid_artifact; do
		for kind in before after before_after shrink; do
			filename="2026-07-27_u04_${kind}_${state}.png"
			hash="$(shasum -a 256 "$transaction_root/stage/$filename" | awk '{print $1}')"
			printf '%s=%s\n' "$filename" "$hash"
		done
	done
	printf 'saved_png_sha256_end\n'
} > "$transaction_root/stage/2026-07-27_u04_same_state_capture_manifest.txt"
for target in "${transaction_targets[@]}"; do
	test -s "$transaction_root/stage/${target##*/}"
done
assert_clean_after_source
if [[ -n "$pause_marker" ]]; then
	marker_tmp="$(mktemp "$(dirname "$pause_marker")/.tsuri_title_exterior_pause_marker.XXXXXX")"
	printf '%s\n' "$$" >"$marker_tmp"
	if ! ln "$marker_tmp" "$pause_marker"; then
		unlink "$marker_tmp"
		echo "same-state pause marker was created concurrently: $pause_marker" >&2
		exit 1
	fi
	unlink "$marker_tmp"
	pause_marker_created=1
	pause_marker_device_inode="$(stat -f '%d:%i' "$pause_marker")"
	pause_marker_owner="$(stat -f '%Su' "$pause_marker")"
	pause_marker_content="$$"
	while [[ -e "$pause_gate" ]]; do
		sleep 0.05
	done
fi
publish_move_count=0
for target in "${transaction_targets[@]}"; do
	assert_publish_lock_owner
	barrier_marker=""
	barrier_gate=""
	if [[ "$publish_move_count" == "0" && -n "${TSURI_TITLE_EXTERIOR_PUBLISH_AFTER_CHECK_MARKER:-}" ]]; then
		barrier_marker="$TSURI_TITLE_EXTERIOR_PUBLISH_AFTER_CHECK_MARKER"
		barrier_gate="${TSURI_TITLE_EXTERIOR_PUBLISH_AFTER_CHECK_GATE:-}"
		title_exterior_prepare_barrier_marker "$barrier_marker" "$barrier_gate" || exit 125
	fi
	if ! staged_temp_record="$(copy_stage_to_evidence "$transaction_root/stage/${target##*/}" "$EVIDENCE_DIR")"; then
		[[ -z "$barrier_marker" ]] || title_exterior_remove_barrier_marker "$barrier_marker" || true
		echo "same-state staging refused before atomic replace" >&2
		exit 125
	fi
	if ! bind_staged_temp_record "$staged_temp_record"; then
		[[ -z "$barrier_marker" ]] || title_exterior_remove_barrier_marker "$barrier_marker" || true
		echo "same-state staging identity record was malformed" >&2
		exit 125
	fi
	if ! atomic_replace_locked "$focused_stage_temp" "$target" "$barrier_gate"; then
		[[ -z "$barrier_marker" ]] || title_exterior_remove_barrier_marker "$barrier_marker" || true
		echo "same-state publish refused at atomic replace boundary" >&2
		exit 125
	fi
	focused_stage_temp=""
	focused_stage_temp_inode=""
	[[ -z "$barrier_marker" ]] || title_exterior_remove_barrier_marker "$barrier_marker" || exit 125
	publish_move_count=$((publish_move_count + 1))
	if [[ "${TSURI_TITLE_EXTERIOR_FAIL_AFTER_PUBLISH_MOVES:-}" == "$publish_move_count" ]]; then
		echo "injected same-state publish failure after move $publish_move_count" >&2
		exit 91
	fi
done
transaction_committed=1
echo "title_exterior_same_state_capture: 8 fresh baseline/after pairs from $BASELINE_REF"
