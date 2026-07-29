#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GODOT_BIN="${GODOT_BIN:-/Applications/Godot.app/Contents/MacOS/Godot}"
COMMAND_RUNNER="$ROOT_DIR/tools/export_command_runner.py"
NEGATIVE_LOG_CONTRACT="$ROOT_DIR/tools/export_negative_log_contract.py"
BUNDLE_MANIFEST_HELPER="$ROOT_DIR/tools/app_bundle_manifest.py"
ARTIFACT_CONTRACT="$ROOT_DIR/tools/export_artifact_contract.py"
PRESET="macOS Universal"
BUILD_ROOT="${TSURI_EXPORT_BUILD_ROOT:-/tmp/tsuri_quest_umi_export_spike}"
DEBUG_APP="$BUILD_ROOT/debug/tsuri_quest_umi.app"
RELEASE_APP="$BUILD_ROOT/release/tsuri_quest_umi.app"
FIXTURE_HOME="$BUILD_ROOT/user_home"
NEGATIVE_HOME="$BUILD_ROOT/negative_home"
LOG_DIR="$BUILD_ROOT/logs"
STAGE_ROOT="$BUILD_ROOT/stage"
ARTIFACT_LOG="$LOG_DIR/artifacts.sha256"
RELEASE_PACK_MANIFEST="$LOG_DIR/release_pack_manifest.txt"
DEBUG_APP_MANIFEST="$LOG_DIR/debug_app_bundle_manifest.jsonl"
RELEASE_APP_MANIFEST="$LOG_DIR/release_app_bundle_manifest.jsonl"
BUNDLE_ID="net.physical-balance-lab.tsuri-quest-umi"
SOURCE_REF="${TSURI_EXPORT_SOURCE_REF:-HEAD}"
SETUP_TIMEOUT_SECONDS="${TSURI_EXPORT_SETUP_TIMEOUT_SECONDS:-30}"
BUILD_TIMEOUT_SECONDS="${TSURI_EXPORT_BUILD_TIMEOUT_SECONDS:-900}"
SMOKE_TIMEOUT_SECONDS="${TSURI_EXPORT_SMOKE_TIMEOUT_SECONDS:-30}"
TERM_GRACE_SECONDS="${TSURI_EXPORT_TERM_GRACE_SECONDS:-1}"
VERSION_LOG_TMP=""
ACTIVE_RUNNER_PID=""
ACTIVE_RUNNER_STATE="idle"
ACTIVE_RUNNER_START=""
ACTIVE_RUNNER_PARENT=""
ACTIVE_RUNNER_GROUP=""
ACTIVE_RUNNER_COMMAND=""
PENDING_RUNNER_SIGNAL=""
PENDING_RUNNER_EXIT_CODE=0
RUNNER_PENDING_ERROR=0
RUNNER_SIGNAL_RESULT_CODE=0
RUNNER_RETURN_CODE=0
RUNNER_TEST_SHELL_EXEC="0"
RUNNER_TEST_DOUBLE_SPACE_START="0"
SPAWN_TEST_MARKER=""
SPAWN_TEST_DELAY_SECONDS="0.2"
RUNNER_TEST_IDENTITY_MISMATCH="0"
WAIT_TEST_MARKER=""
WAIT_TEST_ACK=""
CLEAR_TEST_MARKER=""
WAIT_BEFORE_BLOCK_MARKER=""
WAIT_BEFORE_BLOCK_ACK=""

fail() {
	echo "export_launch_verify: FAIL: $*" >&2
	exit 1
}

cleanup_version_log() {
	if [[ -n "$VERSION_LOG_TMP" && -f "$VERSION_LOG_TMP" && ! -L "$VERSION_LOG_TMP" ]]; then
		rm -f -- "$VERSION_LOG_TMP"
	fi
}
trap cleanup_version_log EXIT

interrupt_export() {
	local signal_name="$1"
	local exit_code="$2"
	if [[ "$ACTIVE_RUNNER_STATE" == "waiting" ]]; then
		PENDING_RUNNER_SIGNAL="$signal_name"
		PENDING_RUNNER_EXIT_CODE="$exit_code"
		deliver_pending_runner_signal
		if [[ -n "$WAIT_BEFORE_BLOCK_ACK" ]]; then
			if [[ ! -e "$WAIT_BEFORE_BLOCK_ACK" && ! -L "$WAIT_BEFORE_BLOCK_ACK" ]]; then
				printf 'ack\n' >"$WAIT_BEFORE_BLOCK_ACK" || RUNNER_PENDING_ERROR=1
			else
				RUNNER_PENDING_ERROR=1
			fi
		fi
		return 0
	fi
	if [[ "$ACTIVE_RUNNER_STATE" != "idle" ]]; then
		PENDING_RUNNER_SIGNAL="$signal_name"
		PENDING_RUNNER_EXIT_CODE="$exit_code"
		return 0
	fi
	trap - INT TERM HUP
	exit "$exit_code"
}
trap 'interrupt_export INT 130' INT
trap 'interrupt_export TERM 143' TERM
trap 'interrupt_export HUP 129' HUP

run_export_command() {
	local timeout_seconds="$1"
	local log_path="$2"
	local replay="$3"
	shift 3
	local -a runner=(
		python3 "$COMMAND_RUNNER" run
		--timeout-seconds "$timeout_seconds"
		--term-grace-seconds "$TERM_GRACE_SECONDS"
		--log "$log_path"
	)
	if [[ "$replay" == "yes" ]]; then
		runner+=(--echo)
	fi
	[[ "$ACTIVE_RUNNER_STATE" == "idle" ]] || return 125
	PENDING_RUNNER_SIGNAL=""
	PENDING_RUNNER_EXIT_CODE=0
	RUNNER_PENDING_ERROR=0
	RUNNER_SIGNAL_RESULT_CODE=0
	WAIT_BEFORE_BLOCK_MARKER=""
	WAIT_BEFORE_BLOCK_ACK=""
	ACTIVE_RUNNER_STATE="spawning"
	if [[ "$RUNNER_TEST_SHELL_EXEC" == "1" ]]; then
		sh -c 'exec python3 "$@"' sh "${runner[@]:1}" -- "$@" &
	else
		"${runner[@]}" -- "$@" &
	fi
	if [[ -n "$SPAWN_TEST_MARKER" ]]; then
		mkdir "$SPAWN_TEST_MARKER"
		sleep "$SPAWN_TEST_DELAY_SECONDS" || true
	fi
	ACTIVE_RUNNER_PID=$!
	if ! reserve_runner_identity; then
		ACTIVE_RUNNER_STATE="clearing"
		wait_for_active_runner
		finish_active_runner 125
		return $?
	fi
	if [[ "$RUNNER_TEST_DOUBLE_SPACE_START" == "1" ]]; then
		ACTIVE_RUNNER_START="$(printf '%s\n' "$ACTIVE_RUNNER_START" | awk '{printf "%s %s  %s %s %s\n", $1, $2, $3, $4, $5}')"
	fi
	if [[ "$RUNNER_TEST_IDENTITY_MISMATCH" == "1" ]]; then
		ACTIVE_RUNNER_GROUP="__test_identity_mismatch__"
		RUNNER_PENDING_ERROR=1
	fi
	ACTIVE_RUNNER_STATE="waiting"
	if [[ -n "$WAIT_TEST_MARKER" ]]; then
		WAIT_BEFORE_BLOCK_MARKER="$WAIT_TEST_MARKER"
		WAIT_BEFORE_BLOCK_ACK="$WAIT_TEST_ACK"
		WAIT_TEST_MARKER=""
		WAIT_TEST_ACK=""
	fi
	wait_for_active_runner
	ACTIVE_RUNNER_STATE="clearing"
	if [[ -n "$CLEAR_TEST_MARKER" ]]; then
		mkdir "$CLEAR_TEST_MARKER"
		sleep 0.3 || true
	fi
	finish_active_runner "$RUNNER_RETURN_CODE"
}

normalize_identity_start() {
	awk '{$1 = $1; print}'
}

reserve_runner_identity() {
	local pid="$ACTIVE_RUNNER_PID" previous="" sample stable_count=0
	local current_start current_parent current_group current_command
	for _identity_attempt in $(seq 1 50); do
		current_start="$(ps -o lstart= -p "$pid" 2>/dev/null | normalize_identity_start || true)"
		current_parent="$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ' || true)"
		current_group="$(ps -o pgid= -p "$pid" 2>/dev/null | tr -d ' ' || true)"
		current_command="$(ps -o command= -p "$pid" 2>/dev/null | sed 's/[[:space:]]*$//' || true)"
		if [[ "$current_parent" == "$$" && -n "$current_start" && -n "$current_group" ]]; then
			sample="$current_start|$current_parent|$current_group"
			if [[ "$sample" == "$previous" ]]; then
				stable_count=$((stable_count + 1))
			else
				previous="$sample"
				stable_count=1
			fi
			if [[ "$stable_count" -ge 2 ]]; then
				ACTIVE_RUNNER_START="$current_start"
				ACTIVE_RUNNER_PARENT="$current_parent"
				ACTIVE_RUNNER_GROUP="$current_group"
				ACTIVE_RUNNER_COMMAND="$current_command"
				return 0
			fi
		fi
		sleep 0.01
	done
	return 1
}

runner_identity_state() {
	local snapshot current_weekday current_month current_day current_clock current_year
	local current_start current_parent current_group current_state
	[[ -n "$ACTIVE_RUNNER_PID" ]] || return 1
	if ! kill -0 "$ACTIVE_RUNNER_PID" 2>/dev/null; then
		return 1
	fi
	for _identity_snapshot_attempt in 1 2; do
		snapshot="$(ps -o lstart=,ppid=,pgid=,stat= -p "$ACTIVE_RUNNER_PID" 2>/dev/null | sed 's/^[[:space:]]*//; s/[[:space:]]*$//' || true)"
		if [[ -z "$snapshot" ]]; then
			if ! kill -0 "$ACTIVE_RUNNER_PID" 2>/dev/null; then
				return 1
			fi
			[[ "$_identity_snapshot_attempt" == "2" ]] && return 1
			continue
		fi
		read -r current_weekday current_month current_day current_clock current_year current_parent current_group current_state <<<"$snapshot"
		if [[ -z "$current_weekday" || -z "$current_month" || -z "$current_day" || -z "$current_clock" || -z "$current_year" || -z "$current_parent" || -z "$current_group" || -z "$current_state" ]]; then
			[[ "$_identity_snapshot_attempt" == "2" ]] && return 2
			continue
		fi
		current_start="$(printf '%s\n' "$current_weekday $current_month $current_day $current_clock $current_year" | normalize_identity_start)"
		local expected_start
		expected_start="$(printf '%s\n' "$ACTIVE_RUNNER_START" | normalize_identity_start)"
		[[ "$current_state" == Z* ]] && return 3
		if [[ "$current_start" == "$expected_start" && "$current_parent" == "$ACTIVE_RUNNER_PARENT" && "$current_group" == "$ACTIVE_RUNNER_GROUP" ]]; then
			return 0
		fi
		[[ "$_identity_snapshot_attempt" == "2" ]] && return 2
	done
	return 2
}

deliver_pending_runner_signal() {
	local pending_name pending_code identity_status
	[[ -n "$PENDING_RUNNER_SIGNAL" && -n "$ACTIVE_RUNNER_PID" ]] || return 0
	if ! kill -0 "$ACTIVE_RUNNER_PID" 2>/dev/null; then
		return 0
	fi
	pending_name="$PENDING_RUNNER_SIGNAL"
	pending_code="$PENDING_RUNNER_EXIT_CODE"
	if runner_identity_state; then
		identity_status=0
	else
		identity_status=$?
	fi
	if [[ "$identity_status" == "1" || "$identity_status" == "3" ]]; then
		return 0
	fi
	if [[ "$identity_status" != "0" ]]; then
		PENDING_RUNNER_SIGNAL=""
		PENDING_RUNNER_EXIT_CODE=0
		RUNNER_PENDING_ERROR=1
		return 0
	fi
	if kill -s "$pending_name" "$ACTIVE_RUNNER_PID" 2>/dev/null; then
		PENDING_RUNNER_SIGNAL=""
		PENDING_RUNNER_EXIT_CODE=0
		RUNNER_SIGNAL_RESULT_CODE="$pending_code"
		return 0
	fi
	if runner_identity_state; then
		identity_status=0
	else
		identity_status=$?
	fi
	if [[ "$identity_status" == "1" || "$identity_status" == "3" ]]; then
		return 0
	fi
	PENDING_RUNNER_SIGNAL=""
	PENDING_RUNNER_EXIT_CODE=0
	RUNNER_PENDING_ERROR=1
}

wait_for_active_runner() {
	local wait_status=0 identity_status allow_delivery=1
	while true; do
		if [[ "$allow_delivery" == "1" ]]; then
			deliver_pending_runner_signal
		fi
		allow_delivery=1
		if [[ -n "$WAIT_BEFORE_BLOCK_MARKER" ]]; then
			mkdir "$WAIT_BEFORE_BLOCK_MARKER"
			WAIT_BEFORE_BLOCK_MARKER=""
			if [[ -n "$WAIT_BEFORE_BLOCK_ACK" ]]; then
				for _wait_gate_attempt in $(seq 1 300); do
					[[ -f "$WAIT_BEFORE_BLOCK_ACK" ]] && break
					sleep 0.01
				done
				[[ -f "$WAIT_BEFORE_BLOCK_ACK" ]] || RUNNER_PENDING_ERROR=1
				WAIT_BEFORE_BLOCK_ACK=""
			fi
		fi
		if wait "$ACTIVE_RUNNER_PID" 2>/dev/null; then
			wait_status=0
		else
			wait_status=$?
		fi
		[[ "$wait_status" -ne 127 ]] || break
		if runner_identity_state; then
			identity_status=0
		else
			identity_status=$?
		fi
		case "$identity_status" in
			0)
				allow_delivery=1
				;;
			1)
				break
				;;
			2)
				RUNNER_PENDING_ERROR=1
				allow_delivery=0
				;;
			3)
				allow_delivery=0
				;;
			*)
				RUNNER_PENDING_ERROR=1
				allow_delivery=0
				;;
		esac
	done
	RUNNER_RETURN_CODE="$wait_status"
}

finish_active_runner() {
	local result="$1" pending_code pending_signal
	ACTIVE_RUNNER_PID=""
	ACTIVE_RUNNER_START=""
	ACTIVE_RUNNER_PARENT=""
	ACTIVE_RUNNER_GROUP=""
	ACTIVE_RUNNER_COMMAND=""
	ACTIVE_RUNNER_STATE="idle"
	pending_signal="$PENDING_RUNNER_SIGNAL"
	pending_code="$PENDING_RUNNER_EXIT_CODE"
	PENDING_RUNNER_SIGNAL=""
	PENDING_RUNNER_EXIT_CODE=0
	if [[ "$result" == "125" || "$RUNNER_PENDING_ERROR" == "1" ]]; then
		return 125
	fi
	if [[ "$RUNNER_SIGNAL_RESULT_CODE" != "0" ]]; then
		return "$RUNNER_SIGNAL_RESULT_CODE"
	fi
	if [[ -n "$pending_signal" ]]; then
		return "$pending_code"
	fi
	return "$result"
}

SPAWN_FOCUS_PARENT=""
SPAWN_FOCUS_PARENT_CREATED=0
SPAWN_FOCUS_ROOT=""
cleanup_spawn_focus() {
	if [[ -n "$SPAWN_FOCUS_ROOT" && -d "$SPAWN_FOCUS_ROOT" && ! -L "$SPAWN_FOCUS_ROOT" ]]; then
		find "$SPAWN_FOCUS_ROOT" -depth -delete 2>/dev/null || true
	fi
	if [[ "$SPAWN_FOCUS_PARENT_CREATED" == "1" && -n "$SPAWN_FOCUS_PARENT" && -d "$SPAWN_FOCUS_PARENT" && ! -L "$SPAWN_FOCUS_PARENT" ]]; then
		find "$SPAWN_FOCUS_PARENT" -depth -delete 2>/dev/null || true
	fi
	cleanup_version_log
}

validate_focus_parent() {
	local requested="$1" physical mode owner
	[[ -d "$requested" && ! -L "$requested" ]] || return 1
	physical="$(cd "$requested" 2>/dev/null && pwd -P)" || return 1
	[[ "$physical" == "$requested" ]] || return 1
	[[ "$(dirname "$physical")" == "/private/tmp" ]] || return 1
	[[ "$(basename "$physical")" == tsuri_* ]] || return 1
	owner="$(stat -f '%u' "$physical" 2>/dev/null || stat -c '%u' "$physical" 2>/dev/null)" || return 1
	[[ "$owner" == "$(id -u)" ]] || return 1
	mode="$(stat -f '%Lp' "$physical" 2>/dev/null || stat -c '%a' "$physical" 2>/dev/null)" || return 1
	mode="${mode#0}"
	[[ "$mode" == "700" ]]
}

run_wrapper_contract_focus() {
	local focus_status focus_parent focus_root child_script focus_log focus_output
	SPAWN_FOCUS_PARENT="${TSURI_EXPORT_FOCUS_PARENT:-}"
	SPAWN_FOCUS_PARENT_CREATED=0
	if [[ -z "$SPAWN_FOCUS_PARENT" ]]; then
		SPAWN_FOCUS_PARENT="$(mktemp -d /private/tmp/tsuri_export_focus_parent.XXXXXX)"
		SPAWN_FOCUS_PARENT_CREATED=1
	fi
	trap cleanup_spawn_focus EXIT
	validate_focus_parent "$SPAWN_FOCUS_PARENT" || return 125
	[[ -f "$COMMAND_RUNNER" && ! -L "$COMMAND_RUNNER" ]] || return 125
	[[ "$ACTIVE_RUNNER_STATE" == "idle" && -z "$ACTIVE_RUNNER_PID" ]] || return 125
	focus_root="$(mktemp -d "$SPAWN_FOCUS_PARENT/tsuri_export_wrapper_contract_focus.XXXXXX")"
	SPAWN_FOCUS_ROOT="$focus_root"
	child_script="$focus_root/child.py"
	focus_log="$focus_root/runner.log"
	focus_output="$focus_root/wrapper.output"
	cat >"$child_script" <<'PY'
import sys

print("ERROR: EXPORT_LAUNCH_PREFLIGHT_FAILED: focus-no-replay")
raise SystemExit(7)
PY
	set +e
	run_export_command 3 "$focus_log" no python3 "$child_script" >"$focus_output" 2>&1
	focus_status=$?
	set -e
	[[ "$focus_status" == "7" ]] || return 125
	[[ ! -s "$focus_output" ]] || return 125
	rg -q 'ERROR: EXPORT_LAUNCH_PREFLIGHT_FAILED: focus-no-replay' "$focus_log" || return 125
	[[ "$ACTIVE_RUNNER_STATE" == "idle" && -z "$ACTIVE_RUNNER_PID" ]] || return 125
	echo "export_launch_verify: runner-wrapper focus pass rc=7"
}

wait_for_focus_ready() {
	local marker="$1" pid_path="$2" require_pid="$3"
	for _focus_wait_attempt in $(seq 1 300); do
		if [[ ! -d "$marker" ]]; then
			sleep 0.01
			continue
		fi
		if [[ "$require_pid" == "1" && ! -s "$pid_path" ]]; then
			sleep 0.01
			continue
		fi
		return 0
	done
	return 125
}

focus_monotonic_ns() {
	python3 -c 'import time; print(time.monotonic_ns())'
}

wait_for_focus_ack() {
	local ack_path="$1"
	for _focus_ack_attempt in $(seq 1 300); do
		[[ -f "$ack_path" ]] && return 0
		sleep 0.01
	done
	return 125
}

run_spawn_window_focus() {
	local focus_status child_pid signal_pid signal_status
	local focus_root focus_marker child_script child_pid_path focus_log
	SPAWN_FOCUS_PARENT="${TSURI_EXPORT_FOCUS_PARENT:-}"
	SPAWN_FOCUS_PARENT_CREATED=0
	if [[ -z "$SPAWN_FOCUS_PARENT" ]]; then
		SPAWN_FOCUS_PARENT="$(mktemp -d /private/tmp/tsuri_export_focus_parent.XXXXXX)"
		SPAWN_FOCUS_PARENT_CREATED=1
	fi
	trap cleanup_spawn_focus EXIT
	validate_focus_parent "$SPAWN_FOCUS_PARENT" || return 125
	focus_root="$(mktemp -d "$SPAWN_FOCUS_PARENT/tsuri_export_wrapper_spawn_focus.XXXXXX")"
	SPAWN_FOCUS_ROOT="$focus_root"
	focus_marker="$focus_root/spawning.marker"
	child_script="$focus_root/child.py"
	child_pid_path="$focus_root/child.pid"
	focus_log="$focus_root/runner.log"
	SPAWN_TEST_MARKER="$focus_marker"
	SPAWN_TEST_DELAY_SECONDS="0.3"
	cat >"$child_script" <<'PY'
import os
import signal
import time
from pathlib import Path

signal.signal(signal.SIGTERM, signal.SIG_IGN)
Path(os.environ["TSURI_EXPORT_SPAWN_FOCUS_PID_PATH"]).write_text(str(os.getpid()), encoding="utf-8")
time.sleep(30)
PY
	(
		wait_for_focus_ready "$focus_marker" "" 0 || exit 125
		kill -TERM "$$"
	) &
	signal_pid=$!
	set +e
	trap 'interrupt_export INT 130' INT
	trap 'interrupt_export TERM 143' TERM
	trap 'interrupt_export HUP 129' HUP
	TSURI_EXPORT_SPAWN_FOCUS_PID_PATH="$child_pid_path" \
		run_export_command 3 "$focus_log" no python3 "$child_script"
	focus_status=$?
	set -e
	set +e
	wait "$signal_pid" 2>/dev/null
	signal_status=$?
	set -e
	[[ "$signal_status" == "0" ]] || return 125
	[[ "$focus_status" == "143" ]] || {
		cat "$focus_log" >&2 2>/dev/null || true
		return 125
	}
	[[ -s "$child_pid_path" ]] || return 125
	child_pid="$(<"$child_pid_path")"
	for _ in $(seq 1 100); do
		if ! kill -0 "$child_pid" 2>/dev/null; then
			break
		fi
		sleep 0.02
	done
	if kill -0 "$child_pid" 2>/dev/null; then
		cat "$focus_log" >&2 2>/dev/null || true
		return 125
	fi
	rg -q 'interrupted by SIGTERM' "$focus_log"
	echo "export_launch_verify: spawn-window focus pass rc=143"
}

run_spawn_identity_mismatch_focus() {
	local focus_status signal_pid signal_status
	local focus_marker child_script focus_log
	focus_marker="$SPAWN_FOCUS_ROOT/immediate.marker"
	child_script="$SPAWN_FOCUS_ROOT/immediate.py"
	focus_log="$SPAWN_FOCUS_ROOT/immediate.log"
	cat >"$child_script" <<'PY'
raise SystemExit(0)
PY
	SPAWN_TEST_MARKER="$focus_marker"
	SPAWN_TEST_DELAY_SECONDS="0.3"
	RUNNER_TEST_IDENTITY_MISMATCH="1"
	(
		wait_for_focus_ready "$focus_marker" "" 0 || exit 125
		kill -TERM "$$"
	) &
	signal_pid=$!
	set +e
	trap 'interrupt_export INT 130' INT
	trap 'interrupt_export TERM 143' TERM
	trap 'interrupt_export HUP 129' HUP
	run_export_command 3 "$focus_log" no python3 "$child_script"
	focus_status=$?
	set -e
	set +e
	wait "$signal_pid" 2>/dev/null
	signal_status=$?
	set -e
	[[ "$signal_status" == "0" ]] || return 125
	[[ "$focus_status" == "125" ]] || return 125
	echo "export_launch_verify: spawn-window identity-mismatch reap pass rc=125"
}

run_signal_phase_focus() {
	local phase="$1" expected_status="$2" mode="$3" signal_name="${4:-TERM}"
	local marker="$SPAWN_FOCUS_ROOT/$phase.marker" focus_script="$SPAWN_FOCUS_ROOT/$phase.py"
	local pid_path="$SPAWN_FOCUS_ROOT/$phase.pid" focus_log="$SPAWN_FOCUS_ROOT/$phase.log"
	local sent_at_path="$SPAWN_FOCUS_ROOT/$phase.signal_ns"
	local ack_path="$SPAWN_FOCUS_ROOT/$phase.ack"
	local signal_pid focus_status signal_status child_pid sent_at_ns returned_at_ns elapsed_ms
	if [[ "$mode" == "mismatch" ]]; then
		cat >"$focus_script" <<'PY'
import os
import time
from pathlib import Path

Path(os.environ["TSURI_EXPORT_FOCUS_PID_PATH"]).write_text(str(os.getpid()), encoding="utf-8")
time.sleep(0.2)
PY
	else
		cat >"$focus_script" <<'PY'
import os
import signal
import time
from pathlib import Path

def stop(_signum, _frame):
    raise SystemExit(0)

signal.signal(signal.SIGTERM, stop)
Path(os.environ["TSURI_EXPORT_FOCUS_PID_PATH"]).write_text(str(os.getpid()), encoding="utf-8")
time.sleep(30)
PY
	fi
	SPAWN_TEST_MARKER=""
	WAIT_TEST_MARKER=""
	WAIT_TEST_ACK=""
	CLEAR_TEST_MARKER=""
	RUNNER_TEST_IDENTITY_MISMATCH="0"
	RUNNER_TEST_SHELL_EXEC="0"
	RUNNER_TEST_DOUBLE_SPACE_START="0"
	case "$mode" in
		wait) WAIT_TEST_MARKER="$marker"; WAIT_TEST_ACK="$ack_path"; RUNNER_TEST_DOUBLE_SPACE_START="1" ;;
		clear) CLEAR_TEST_MARKER="$marker" ;;
		transition) WAIT_TEST_MARKER="$marker"; WAIT_TEST_ACK="$ack_path"; RUNNER_TEST_SHELL_EXEC="1" ;;
		mismatch) SPAWN_TEST_MARKER="$marker"; RUNNER_TEST_IDENTITY_MISMATCH="1" ;;
		*) return 125 ;;
	esac
	(
		if [[ "$mode" == "clear" ]]; then
			wait_for_focus_ready "$marker" "" 0 || exit 125
		else
			wait_for_focus_ready "$marker" "$pid_path" 1 || exit 125
		fi
		printf '%s\n' "$(focus_monotonic_ns)" >"$sent_at_path"
		kill -s "$signal_name" "$$"
		if [[ "$mode" == "wait" || "$mode" == "transition" ]]; then
			wait_for_focus_ack "$ack_path" || exit 125
		fi
	) &
	signal_pid=$!
	set +e
	trap 'interrupt_export INT 130' INT
	trap 'interrupt_export TERM 143' TERM
	trap 'interrupt_export HUP 129' HUP
	if [[ "$mode" == "clear" ]]; then
		run_export_command 6 "$focus_log" no python3 -c 'import time; time.sleep(0.05)'
	elif [[ "$mode" == "transition" ]]; then
		TSURI_EXPORT_FOCUS_PID_PATH="$pid_path" \
			run_export_command 6 "$focus_log" no python3 "$focus_script"
	else
		TSURI_EXPORT_FOCUS_PID_PATH="$pid_path" \
			run_export_command 6 "$focus_log" no python3 "$focus_script"
	fi
	focus_status=$?
	set -e
	set +e
	wait "$signal_pid" 2>/dev/null
	signal_status=$?
	set -e
	[[ "$signal_status" == "0" ]] || return 125
	[[ "$focus_status" == "$expected_status" ]] || return 125
	[[ -s "$sent_at_path" ]] || return 125
	sent_at_ns="$(<"$sent_at_path")"
	returned_at_ns="$(focus_monotonic_ns)"
	elapsed_ms="$(python3 -c 'import sys; print((int(sys.argv[2]) - int(sys.argv[1])) // 1_000_000)' "$sent_at_ns" "$returned_at_ns")"
	[[ "$elapsed_ms" -lt 4000 ]] || return 125
	if [[ "$mode" != "clear" ]]; then
		[[ -s "$pid_path" ]] || return 125
		child_pid="$(<"$pid_path")"
		for _focus_attempt in $(seq 1 100); do
			if ! kill -0 "$child_pid" 2>/dev/null; then
				break
			fi
			sleep 0.02
		done
		if kill -0 "$child_pid" 2>/dev/null; then
			return 125
		fi
	fi
	echo "export_launch_verify: $phase lifecycle focus pass rc=$focus_status elapsed=${elapsed_ms}ms"
}

case "${1:-}" in
	"")
		;;
	--runner-wrapper-focus)
		[[ "$#" -eq 1 ]] || {
			echo "runner-wrapper focusは引数を受け付けません。" >&2
			exit 125
		}
		run_wrapper_contract_focus
		exit $?
		;;
	--spawn-window-focus)
		[[ "$#" -eq 1 ]] || {
			echo "spawn-window focusは引数を受け付けません。" >&2
			exit 125
		}
		run_spawn_window_focus
		run_spawn_identity_mismatch_focus
		run_signal_phase_focus wait-term 143 wait TERM
		run_signal_phase_focus wait-int 130 wait INT
		run_signal_phase_focus wait-hup 129 wait HUP
		run_signal_phase_focus clearing 143 clear TERM
		run_signal_phase_focus exec-transition 143 transition TERM
		run_signal_phase_focus identity-failure 125 mismatch TERM
		exit $?
		;;
	*)
		echo "export_launch_verify: unsupported selector or argument: $1" >&2
		exit 125
		;;
esac

BUILD_PARENT="$(cd "$(dirname "$BUILD_ROOT")" 2>/dev/null && pwd -P)" || fail "build parent does not exist: $(dirname "$BUILD_ROOT")"
BUILD_BASENAME="$(basename "$BUILD_ROOT")"
[[ "$BUILD_BASENAME" == tsuri_quest_umi_export_* ]] || fail "unsafe build directory name: $BUILD_BASENAME"
[[ "$BUILD_PARENT" == "/private/tmp" ]] || fail "build directory must be directly under /tmp: $BUILD_PARENT/$BUILD_BASENAME"
BUILD_ROOT="$BUILD_PARENT/$BUILD_BASENAME"
DEBUG_APP="$BUILD_ROOT/debug/tsuri_quest_umi.app"
RELEASE_APP="$BUILD_ROOT/release/tsuri_quest_umi.app"
FIXTURE_HOME="$BUILD_ROOT/user_home"
NEGATIVE_HOME="$BUILD_ROOT/negative_home"
LOG_DIR="$BUILD_ROOT/logs"
STAGE_ROOT="$BUILD_ROOT/stage"
ARTIFACT_LOG="$LOG_DIR/artifacts.sha256"
RELEASE_PACK_MANIFEST="$LOG_DIR/release_pack_manifest.txt"
DEBUG_APP_MANIFEST="$LOG_DIR/debug_app_bundle_manifest.jsonl"
RELEASE_APP_MANIFEST="$LOG_DIR/release_app_bundle_manifest.jsonl"

[[ -x "$GODOT_BIN" ]] || fail "Godot not found: $GODOT_BIN"
[[ -f "$COMMAND_RUNNER" ]] || fail "export command runner not found: $COMMAND_RUNNER"
[[ -f "$NEGATIVE_LOG_CONTRACT" ]] || fail "negative log contract helper not found: $NEGATIVE_LOG_CONTRACT"
[[ -f "$BUNDLE_MANIFEST_HELPER" ]] || fail "app bundle manifest helper not found: $BUNDLE_MANIFEST_HELPER"
[[ -f "$ARTIFACT_CONTRACT" ]] || fail "export artifact contract helper not found: $ARTIFACT_CONTRACT"
python3 "$ARTIFACT_CONTRACT" --self-test || fail "export artifact contract self-test failed"
python3 "$COMMAND_RUNNER" validate \
	"setup=$SETUP_TIMEOUT_SECONDS" \
	"export=$BUILD_TIMEOUT_SECONDS" \
	"smoke=$SMOKE_TIMEOUT_SECONDS" \
	"term_grace=$TERM_GRACE_SECONDS" \
	|| fail "timeout values must be positive finite numbers"
VERSION_LOG_TMP="$(mktemp "$BUILD_PARENT/.${BUILD_BASENAME}.godot-version.XXXXXX")" \
	|| fail "could not create Godot version log"
run_export_command "$SETUP_TIMEOUT_SECONDS" "$VERSION_LOG_TMP" no "$GODOT_BIN" --version
GODOT_VERSION="$(LC_ALL=C sed -n '/^[0-9][0-9.]*.*official/{s/\r$//;p;q;}' "$VERSION_LOG_TMP")"
[[ -n "$GODOT_VERSION" ]] || fail "Godot version output is empty"
TEMPLATE_VERSION="${GODOT_VERSION%%.official.*}"
TEMPLATE_ROOT="$HOME/Library/Application Support/Godot/export_templates/$TEMPLATE_VERSION"
[[ -f "$TEMPLATE_ROOT/macos.zip" ]] || fail "macOS export template missing: $TEMPLATE_ROOT/macos.zip (Godot $GODOT_VERSION)"
SOURCE_COMMIT="$(git -C "$ROOT_DIR" rev-parse --verify "$SOURCE_REF^{commit}" 2>/dev/null)" || fail "source ref must resolve to a commit: $SOURCE_REF"
SOURCE_OBJECT="$(git -C "$ROOT_DIR" rev-parse --verify "$SOURCE_COMMIT^{tree}")" || fail "could not resolve source tree: $SOURCE_COMMIT"

rm -rf "$BUILD_ROOT"
mkdir -p "$BUILD_ROOT/debug" "$BUILD_ROOT/release" "$LOG_DIR"
mv -- "$VERSION_LOG_TMP" "$LOG_DIR/godot_version.log"
VERSION_LOG_TMP=""

# trackedかつ指定Git objectに固定したtreeだけを展開する。worktreeのdirty/untracked/ignoredは
# 入力にしない。Universal向け設定とsmoke autoloadはstageだけへ追加する。
mkdir -p "$STAGE_ROOT"
git -C "$ROOT_DIR" archive "$SOURCE_OBJECT" | tar -x -C "$STAGE_ROOT"
mkdir -p "$STAGE_ROOT/src/__export_spike"
cp "$STAGE_ROOT/tools/export_launch_smoke.gd" "$STAGE_ROOT/src/__export_spike/export_launch_smoke.gd"
perl -0pi -e 's/\[rendering\]\n/[rendering]\ntextures\/vram_compression\/import_etc2_astc=true\n/' "$STAGE_ROOT/project.godot"
perl -0pi -e 's/\[autoload\]\n/[autoload]\n\nExportLaunchPreflight="*res:\/\/src\/__export_spike\/export_launch_smoke.gd"\n/' "$STAGE_ROOT/project.godot"
perl -0pi -e 's/(Juicer=.*\n)/$1ExportLaunchSmoke="*res:\/\/src\/__export_spike\/export_launch_smoke.gd"\n/' "$STAGE_ROOT/project.godot"

run_export_command "$BUILD_TIMEOUT_SECONDS" "$LOG_DIR/export_debug.log" yes \
	"$GODOT_BIN" --headless --path "$STAGE_ROOT" --export-debug "$PRESET" "$DEBUG_APP"
run_export_command "$BUILD_TIMEOUT_SECONDS" "$LOG_DIR/export_release.log" yes \
	"$GODOT_BIN" --headless --path "$STAGE_ROOT" --export-release "$PRESET" "$RELEASE_APP"

# Godotのlocalized progress logからsavepack対象だけを抽出し、順序とANSI表示に
# 依存しないcanonical manifestを残す。不要素材検査も同じmanifestを正とする。
perl -pe 's/\e\[[0-9;]*[A-Za-z]//g; s/\r//g' "$LOG_DIR/export_release.log" \
	| perl -ne 'print "$1\n" if /savepack.*?(res:\/\/.*)$/' \
	| LC_ALL=C sort -u > "$RELEASE_PACK_MANIFEST"
[[ -s "$RELEASE_PACK_MANIFEST" ]] || fail "release pack manifest is empty"
RELEASE_PACK_MANIFEST_COUNT="$(wc -l < "$RELEASE_PACK_MANIFEST" | tr -d '[:space:]')"
[[ "$RELEASE_PACK_MANIFEST_COUNT" =~ ^[1-9][0-9]*$ ]] || fail "invalid release pack manifest count"
RELEASE_PACK_MANIFEST_SHA256="$(shasum -a 256 "$RELEASE_PACK_MANIFEST" | awk '{print $1}')"
if grep -a -E '^res://(reference|tools|\.git|build)(/|$)' "$RELEASE_PACK_MANIFEST" >/dev/null; then
	fail "forbidden development resources found in release pack manifest"
fi

for app in "$DEBUG_APP" "$RELEASE_APP"; do
	[[ -d "$app" ]] || fail "export was not created: $app"
	identifier="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist")"
	[[ "$identifier" == "$BUNDLE_ID" ]] || fail "bundle ID mismatch in $app: $identifier"
	executable_name="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$app/Contents/Info.plist")"
	lipo_info="$(lipo -info "$app/Contents/MacOS/$executable_name" 2>&1)"
	[[ "$lipo_info" == *"x86_64"* && "$lipo_info" == *"arm64"* ]] || fail "not Universal: $lipo_info"
done

single_pck_path() {
	local app="$1"
	local resources="$app/Contents/Resources"
	local pcks=("$resources"/*.pck)
	[[ -e "${pcks[0]}" ]] || fail "PCK is missing: $resources"
	[[ "${#pcks[@]}" -eq 1 ]] || fail "expected exactly one PCK in $resources, found ${#pcks[@]}"
	printf '%s\n' "${pcks[0]}"
}

RELEASE_EXECUTABLE_NAME="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$RELEASE_APP/Contents/Info.plist")"
EXECUTABLE="$RELEASE_APP/Contents/MacOS/$RELEASE_EXECUTABLE_NAME"

# preflight負ケース: actual HOMEと異なるexpected pathではPlayerProgressより前に停止し、
# actual user dataへmigration/save artifactを一切作らない。
rm -rf "$NEGATIVE_HOME"
mkdir -p "$NEGATIVE_HOME"
NEGATIVE_ACTUAL_USER_DIR="$NEGATIVE_HOME/Library/Application Support/tsuri_quest_umi"
NEGATIVE_EXPECTED_USER_DIR="$NEGATIVE_HOME/expected_mismatch/tsuri_quest_umi"
set +e
HOME="$NEGATIVE_HOME" run_export_command "$SMOKE_TIMEOUT_SECONDS" "$LOG_DIR/user_dir_mismatch.log" no \
	"$EXECUTABLE" --headless -- \
	--tsuri-export-smoke=create "--tsuri-expected-user-dir=$NEGATIVE_EXPECTED_USER_DIR"
NEGATIVE_RC=$?
set -e
if [[ "$NEGATIVE_RC" -eq 124 ]]; then
	echo "export_launch_verify: user-data mismatch smoke timed out" >&2
	exit 124
fi
[[ "$NEGATIVE_RC" -ne 0 ]] || fail "user-data mismatch smoke unexpectedly succeeded"
grep -q 'EXPORT_LAUNCH_PREFLIGHT_FAILED' "$LOG_DIR/user_dir_mismatch.log" || fail "user-data mismatch did not fail in preflight"
python3 "$NEGATIVE_LOG_CONTRACT" \
	--log "$LOG_DIR/user_dir_mismatch.log" \
	--expected-error "ERROR: EXPORT_LAUNCH_PREFLIGHT_FAILED: phase=create expected=$NEGATIVE_EXPECTED_USER_DIR actual=$NEGATIVE_ACTUAL_USER_DIR" \
	|| fail "user-data mismatch log contract failed"
if [[ -d "$NEGATIVE_ACTUAL_USER_DIR" ]] && find "$NEGATIVE_ACTUAL_USER_DIR" -type f \( \
	-name 'namespace_migration_v1.json' -o -name 'namespace_migration_v1.json.tmp' -o \
	-name 'tsuri_quest_save.json' -o -name 'tsuri_quest_save.json.bak' -o \
	-name 'tsuri_quest_save.json.tmp' -o -name '*.namespace_migration.tmp' \
\) -print -quit | grep -q .; then
	fail "user-data mismatch wrote a migration/save artifact"
fi

# preflight負ケース: unknown phaseもPlayerProgress起動前に拒否する。
rm -rf "$NEGATIVE_HOME"
mkdir -p "$NEGATIVE_HOME"
set +e
HOME="$NEGATIVE_HOME" run_export_command "$SMOKE_TIMEOUT_SECONDS" "$LOG_DIR/unknown_phase.log" no \
	"$EXECUTABLE" --headless -- \
	--tsuri-export-smoke=unknown "--tsuri-expected-user-dir=$NEGATIVE_ACTUAL_USER_DIR"
UNKNOWN_RC=$?
set -e
if [[ "$UNKNOWN_RC" -eq 124 ]]; then
	echo "export_launch_verify: unknown phase smoke timed out" >&2
	exit 124
fi
[[ "$UNKNOWN_RC" -ne 0 ]] || fail "unknown phase smoke unexpectedly succeeded"
grep -q 'EXPORT_LAUNCH_PREFLIGHT_FAILED: phase=unknown' "$LOG_DIR/unknown_phase.log" || fail "unknown phase did not fail in preflight"
python3 "$NEGATIVE_LOG_CONTRACT" \
	--log "$LOG_DIR/unknown_phase.log" \
	--expected-error "ERROR: EXPORT_LAUNCH_PREFLIGHT_FAILED: phase=unknown expected=$NEGATIVE_ACTUAL_USER_DIR actual=$NEGATIVE_ACTUAL_USER_DIR" \
	|| fail "unknown phase log contract failed"
if [[ -d "$NEGATIVE_ACTUAL_USER_DIR" ]] && find "$NEGATIVE_ACTUAL_USER_DIR" -type f \( \
	-name 'namespace_migration_v1.json' -o -name 'namespace_migration_v1.json.tmp' -o \
	-name 'tsuri_quest_save.json' -o -name 'tsuri_quest_save.json.bak' -o \
	-name 'tsuri_quest_save.json.tmp' -o -name '*.namespace_migration.tmp' \
\) -print -quit | grep -q .; then
	fail "unknown phase wrote a migration/save artifact"
fi

rm -rf "$FIXTURE_HOME"
mkdir -p "$FIXTURE_HOME"
EXPECTED_USER_DIR="$FIXTURE_HOME/Library/Application Support/tsuri_quest_umi"
run_smoke() {
	local phase="$1"
	local log_path="$2"
	HOME="$FIXTURE_HOME" run_export_command "$SMOKE_TIMEOUT_SECONDS" "$log_path" yes \
		"$EXECUTABLE" --headless -- \
		"--tsuri-export-smoke=$phase" "--tsuri-expected-user-dir=$EXPECTED_USER_DIR"
	grep -q "EXPORT_LAUNCH_SMOKE_OK phase=$phase title=ready" "$log_path" || fail "$phase smoke did not complete"
	if grep -a 'ERROR:' "$log_path" | grep -a -v 'ERROR: 1 resources still in use at exit' >/dev/null; then
		fail "$phase smoke emitted an unexplained ERROR"
	fi
}
run_smoke create "$LOG_DIR/clean_create.log"
run_smoke reload "$LOG_DIR/clean_reload.log"

rm -rf "$FIXTURE_HOME"
LEGACY_ROOT="$FIXTURE_HOME/Library/Application Support/Godot/app_userdata/釣りクエスト ～海釣り編～ MVP"
LEGACY_SAVE="$LEGACY_ROOT/tsuri_quest_save.json"
mkdir -p "$LEGACY_ROOT"
printf '{"version":1,"money":731}\n' > "$LEGACY_SAVE"
LEGACY_HASH_BEFORE="$(shasum -a 256 "$LEGACY_SAVE" | awk '{print $1}')"
EXPECTED_USER_DIR="$FIXTURE_HOME/Library/Application Support/tsuri_quest_umi"
run_smoke migration "$LOG_DIR/migration.log"
LEGACY_HASH_AFTER="$(shasum -a 256 "$LEGACY_SAVE" | awk '{print $1}')"
[[ "$LEGACY_HASH_BEFORE" == "$LEGACY_HASH_AFTER" ]] || fail "legacy save was modified"

# 全exported executable smoke後の最終bundleをcanonical tree manifestへ固定する。
# helperはbundle内symlinkを追跡せず、manifestはbundle外のlogsへatomic保存する。
DEBUG_PCK="$(single_pck_path "$DEBUG_APP")"
RELEASE_PCK="$(single_pck_path "$RELEASE_APP")"
DEBUG_PCK_SHA256="$(shasum -a 256 "$DEBUG_PCK" | awk '{print $1}')"
RELEASE_PCK_SHA256="$(shasum -a 256 "$RELEASE_PCK" | awk '{print $1}')"
python3 "$ARTIFACT_CONTRACT" \
	--manifest "$RELEASE_PACK_MANIFEST" \
	--pck "$RELEASE_PCK" \
	--app "$DEBUG_APP" \
	--app "$RELEASE_APP" \
	|| fail "release artifact contract failed"
python3 "$BUNDLE_MANIFEST_HELPER" --app "$DEBUG_APP" --output "$DEBUG_APP_MANIFEST"
python3 "$BUNDLE_MANIFEST_HELPER" --app "$RELEASE_APP" --output "$RELEASE_APP_MANIFEST"
DEBUG_APP_MANIFEST_COUNT="$(wc -l < "$DEBUG_APP_MANIFEST" | tr -d '[:space:]')"
RELEASE_APP_MANIFEST_COUNT="$(wc -l < "$RELEASE_APP_MANIFEST" | tr -d '[:space:]')"
[[ "$DEBUG_APP_MANIFEST_COUNT" =~ ^[1-9][0-9]*$ ]] || fail "invalid debug app manifest count"
[[ "$RELEASE_APP_MANIFEST_COUNT" =~ ^[1-9][0-9]*$ ]] || fail "invalid release app manifest count"
DEBUG_APP_MANIFEST_SHA256="$(shasum -a 256 "$DEBUG_APP_MANIFEST" | awk '{print $1}')"
RELEASE_APP_MANIFEST_SHA256="$(shasum -a 256 "$RELEASE_APP_MANIFEST" | awk '{print $1}')"
{
	printf 'source_commit=%s\n' "$SOURCE_COMMIT"
	printf 'source_tree=%s\n' "$SOURCE_OBJECT"
	printf 'debug_pck=%s\n' "$DEBUG_PCK"
	printf 'debug_pck_sha256=%s\n' "$DEBUG_PCK_SHA256"
	printf 'release_pck=%s\n' "$RELEASE_PCK"
	printf 'release_pck_sha256=%s\n' "$RELEASE_PCK_SHA256"
	printf 'release_pack_manifest=%s\n' "$RELEASE_PACK_MANIFEST"
	printf 'release_pack_manifest_count=%s\n' "$RELEASE_PACK_MANIFEST_COUNT"
	printf 'release_pack_manifest_sha256=%s\n' "$RELEASE_PACK_MANIFEST_SHA256"
	printf 'debug_app=%s\n' "$DEBUG_APP"
	printf 'debug_app_manifest=%s\n' "$DEBUG_APP_MANIFEST"
	printf 'debug_app_manifest_count=%s\n' "$DEBUG_APP_MANIFEST_COUNT"
	printf 'debug_app_manifest_sha256=%s\n' "$DEBUG_APP_MANIFEST_SHA256"
	printf 'release_app=%s\n' "$RELEASE_APP"
	printf 'release_app_manifest=%s\n' "$RELEASE_APP_MANIFEST"
	printf 'release_app_manifest_count=%s\n' "$RELEASE_APP_MANIFEST_COUNT"
	printf 'release_app_manifest_sha256=%s\n' "$RELEASE_APP_MANIFEST_SHA256"
} > "$ARTIFACT_LOG"

echo "Godot: $GODOT_VERSION"
echo "Template: $TEMPLATE_VERSION ($TEMPLATE_ROOT/macos.zip)"
echo "Timeouts: setup=${SETUP_TIMEOUT_SECONDS}s export=${BUILD_TIMEOUT_SECONDS}s smoke=${SMOKE_TIMEOUT_SECONDS}s grace=${TERM_GRACE_SECONDS}s"
echo "Source object: $SOURCE_OBJECT"
echo "Source commit: $SOURCE_COMMIT"
echo "Artifact hashes: $ARTIFACT_LOG"
cat "$ARTIFACT_LOG"
echo "Release pack manifest: $RELEASE_PACK_MANIFEST ($RELEASE_PACK_MANIFEST_COUNT entries)"
echo "Debug app: $DEBUG_APP"
echo "Release app: $RELEASE_APP"
echo "export_launch_verify: PASS"
