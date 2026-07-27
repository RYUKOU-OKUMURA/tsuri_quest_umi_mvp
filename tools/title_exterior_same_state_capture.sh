#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BASELINE_REF="7d3f159e70bcfea4f94d54871afe7c140c766007"
GODOT_BIN="${GODOT_BIN:-/Applications/Godot.app/Contents/MacOS/Godot}"
EVIDENCE_DIR="$ROOT/docs/qa/evidence/title"
capture_root="$(mktemp -d /private/tmp/tsuri_title_exterior_same_state_capture.XXXXXX)"
baseline_root="$capture_root/baseline"
after_root="$capture_root/after"
baseline_home="$(mktemp -d /private/tmp/tsuri_title_exterior_baseline_homeXXXXXX)"
after_home="$(mktemp -d /private/tmp/tsuri_title_exterior_after_homeXXXXXX)"
publish_root=""
cleanup_capture() {
	if [[ -d "$capture_root" ]]; then
		find "$capture_root" -depth -delete
	fi
	if [[ -d "$baseline_home" ]]; then
		find "$baseline_home" -depth -delete
	fi
	if [[ -d "$after_home" ]]; then
		find "$after_home" -depth -delete
	fi
	if [[ -n "$publish_root" && -d "$publish_root" ]]; then
		find "$publish_root" -depth -delete
	fi
}
trap cleanup_capture EXIT

[[ -x "$GODOT_BIN" ]] || { echo "Godot not found: $GODOT_BIN" >&2; exit 1; }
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

# No tracked evidence is touched until all 16 captures have completed and been
# checked. Each final move is same-directory/atomic; comparison generation starts
# only after the complete before/after batch is in place.
for state in normal empty occupied 3slot difficulty overwrite storage_blocked invalid_artifact; do
	test -s "$capture_root/baseline/$state.png"
	test -s "$capture_root/after/$state.png"
done
publish_root="$(mktemp -d "$EVIDENCE_DIR/.u04_same_state_publish.XXXXXX")"
for state in normal empty occupied 3slot difficulty overwrite storage_blocked invalid_artifact; do
	cp "$capture_root/baseline/$state.png" "$publish_root/2026-07-27_u04_before_${state}.png"
	cp "$capture_root/after/$state.png" "$publish_root/2026-07-27_u04_after_${state}.png"
done
for state in normal empty occupied 3slot difficulty overwrite storage_blocked invalid_artifact; do
	mv -f "$publish_root/2026-07-27_u04_before_${state}.png" "$EVIDENCE_DIR/2026-07-27_u04_before_${state}.png"
	mv -f "$publish_root/2026-07-27_u04_after_${state}.png" "$EVIDENCE_DIR/2026-07-27_u04_after_${state}.png"
done

python3 "$ROOT/tools/build_title_exterior_comparison.py" "$EVIDENCE_DIR"
{
	printf 'baseline_ref=%s\n' "$BASELINE_REF"
	printf 'after_head=%s\n' "$(git -C "$ROOT" rev-parse HEAD)"
	printf 'fixture=TSURI_TITLE_PREVIEW_DETERMINISTIC_MTIME=1; mtime=2026-07-27 09:00:00\n'
	printf 'states=normal,empty,occupied,3slot,difficulty,overwrite,storage_blocked,invalid_artifact\n'
	printf 'capture_source=git archive baseline plus current working-tree runtime; no prior evidence image reused\n'
	printf 'import_guard=export_command_runner.py run --timeout-seconds 60 --term-grace-seconds 1 --headless --editor --import --quit; failure replays baseline_import.log/after_import.log and reaps process group\n'
} > "$EVIDENCE_DIR/2026-07-27_u04_same_state_capture_manifest.txt"
echo "title_exterior_same_state_capture: 8 fresh baseline/after pairs from $BASELINE_REF"
