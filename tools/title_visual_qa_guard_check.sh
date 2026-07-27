#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
RUNNER="$ROOT/tools/title_visual_qa.sh"
COMMAND_RUNNER="$ROOT/tools/export_command_runner.py"
PRIVATE_TMP="/private/tmp"
RUN_PREFIX="${TSURI_TITLE_GUARD_RUN_PREFIX:-tsuri_title_guard}"
COMMAND_TIMEOUT_SECONDS="${TSURI_TITLE_GUARD_COMMAND_TIMEOUT_SECONDS:-60}"
TERM_GRACE_SECONDS="${TSURI_TITLE_GUARD_TERM_GRACE_SECONDS:-1}"

if [[ "$RUN_PREFIX" != tsuri_title_* || "$RUN_PREFIX" == *[!A-Za-z0-9_-]* ]]; then
  echo "TSURI_TITLE_GUARD_RUN_PREFIXはtsuri_title_で始まる英数字・_・-だけを受け付けます。" >&2
  exit 2
fi
python3 "$COMMAND_RUNNER" validate \
  "command_timeout=$COMMAND_TIMEOUT_SECONDS" \
  "term_grace=$TERM_GRACE_SECONDS"
[[ -d "$PRIVATE_TMP" && ! -L "$PRIVATE_TMP" ]]

RUN_ROOT=""
RUN_ROOT_ID=""
SYMLINK_PATH=""
SYMLINK_PATH_ID=""
ACTIVE_RUNNER_PID=""
ACTIVE_RUNNER_START_IDENTITY=""
ACTIVE_RUNNER_COMMAND=""
ACTIVE_RUNNER_PARENT_PID=""
ACTIVE_RUNNER_PROCESS_GROUP=""
RUNNER_SPAWN_IN_PROGRESS=0
PENDING_GUARD_SIGNAL=""
PENDING_GUARD_EXIT_CODE=""
GUARD_INITIALIZATION_IN_PROGRESS=1
RUNNER_CLEANUP_FAILED=0

path_identity() {
  local target="$1"
  if [[ "$(uname -s)" == "Darwin" ]]; then
    stat -f '%d:%i' "$target"
  else
    stat -c '%d:%i' "$target"
  fi
}

remove_owned_symlink() {
  local target="$1"
  if [[ ! -e "$target" && ! -L "$target" ]]; then
    return 0
  fi
  if [[ -L "$target" ]]; then
    rm -f -- "$target"
    return 0
  fi
  if [[ -z "$SYMLINK_PATH_ID" || ! -d "$target" || "$(path_identity "$target")" != "$SYMLINK_PATH_ID" ]]; then
    echo "所有していないsymlink cleanup対象を拒否しました: $target" >&2
    return 1
  fi
  # mktemp直後に割り込みが来た場合だけ、まだ空のbootstrap directoryをrmdirする。
  rmdir -- "$target"
}

remove_owned_root() {
  local target="$1"
  local expected_identity="$2"
  if [[ ! -e "$target" && ! -L "$target" ]]; then
    return 0
  fi
  if [[ -L "$target" ]]; then
    echo "run root差し替えを検出したためリンク先を辿らずcleanupを拒否しました: $target" >&2
    rm -f -- "$target"
    return 1
  fi
  if [[ ! -d "$target" ]]; then
    echo "所有していないrun rootのcleanup対象を拒否しました: $target" >&2
    return 1
  fi
  local parent canonical_parent actual_identity
  parent="$(dirname "$target")"
  canonical_parent="$(cd "$parent" && pwd -P)"
  if [[ "$canonical_parent" != "$PRIVATE_TMP" ]]; then
    echo "run rootの実parentが/private/tmpではありません: $target" >&2
    return 1
  fi
  actual_identity="$(path_identity "$target")"
  if [[ "$actual_identity" != "$expected_identity" ]]; then
    echo "run rootのinode差し替えを検出したためcleanupを拒否しました: $target" >&2
    return 1
  fi
  rm -rf -- "$target"
}

terminate_active_runner() {
  local process_id="${1:-}"
  [[ -n "$process_id" ]] || return 0
  if [[ "$process_id" != "$ACTIVE_RUNNER_PID" ]]; then
    echo "active runnerのPID照合に失敗したためsignalを拒否しました: $process_id" >&2
    return 1
  fi
  if kill -0 "$process_id" 2>/dev/null; then
    if ! active_runner_matches "$process_id"; then
      echo "active runnerのstart identity/command/PPID/PGID照合に失敗したためsignalを拒否しました: $process_id" >&2
      return 1
    fi
    kill -TERM "$process_id" 2>/dev/null || true
    local attempt
    local identity_changed=0
    local process_gone=0
    for attempt in {1..50}; do
      if ! kill -0 "$process_id" 2>/dev/null; then
        process_gone=1
        break
      fi
      if [[ -z "$(process_start_identity "$process_id" 2>/dev/null || true)" ]]; then
        process_gone=1
        break
      fi
      if ! active_runner_matches "$process_id"; then
        if [[ -z "$(process_start_identity "$process_id" 2>/dev/null || true)" ]]; then
          process_gone=1
          break
        fi
        if [[ "$(process_state "$process_id" 2>/dev/null || true)" == Z* ]]; then
          echo "active runnerはTERM後にzombie化したため追加signalを拒否しました: $process_id" >&2
          identity_changed=1
          break
        fi
        echo "active runnerのcleanup中にidentityが変化したため追加signalを拒否しました: pid=$process_id start=$(process_start_identity "$process_id" 2>/dev/null || true) command=$(process_command "$process_id" 2>/dev/null || true) ppid=$(process_parent_pid "$process_id" 2>/dev/null || true) pgid=$(process_group_id "$process_id" 2>/dev/null || true) state=$(process_state "$process_id" 2>/dev/null || true)" >&2
        return 1
      fi
      sleep 0.02
    done
    if [[ "$identity_changed" == "0" && "$process_gone" == "0" ]] && kill -0 "$process_id" 2>/dev/null; then
      if ! active_runner_matches "$process_id"; then
        echo "active runnerのKILL前identity照合に失敗したためsignalを拒否しました: $process_id" >&2
        return 1
      fi
      kill -KILL "$process_id" 2>/dev/null || true
    fi
  fi
  wait "$process_id" 2>/dev/null || true
  clear_active_runner
}

clear_active_runner() {
  ACTIVE_RUNNER_PID=""
  ACTIVE_RUNNER_START_IDENTITY=""
  ACTIVE_RUNNER_COMMAND=""
  ACTIVE_RUNNER_PARENT_PID=""
  ACTIVE_RUNNER_PROCESS_GROUP=""
}

process_start_identity() {
  ps -ww -p "$1" -o lstart= | sed 's/^[[:space:]]*//'
}

process_command() {
  ps -ww -p "$1" -o command= | sed 's/^[[:space:]]*//'
}

process_parent_pid() {
  ps -ww -p "$1" -o ppid= | tr -d '[:space:]'
}

process_group_id() {
  ps -ww -p "$1" -o pgid= | tr -d '[:space:]'
}

process_state() {
  ps -ww -p "$1" -o state= | tr -d '[:space:]'
}

record_active_runner() {
  ACTIVE_RUNNER_START_IDENTITY="$(process_start_identity "$ACTIVE_RUNNER_PID")"
  ACTIVE_RUNNER_COMMAND="$(process_command "$ACTIVE_RUNNER_PID")"
  ACTIVE_RUNNER_PARENT_PID="$(process_parent_pid "$ACTIVE_RUNNER_PID")"
  ACTIVE_RUNNER_PROCESS_GROUP="$(process_group_id "$ACTIVE_RUNNER_PID")"
  [[ -n "$ACTIVE_RUNNER_START_IDENTITY" ]]
  [[ -n "$ACTIVE_RUNNER_COMMAND" ]]
  [[ "$ACTIVE_RUNNER_PARENT_PID" == "$$" ]]
  [[ -n "$ACTIVE_RUNNER_PROCESS_GROUP" ]]
}

active_runner_matches() {
  local process_id="$1"
  [[ -n "$process_id" && "$process_id" == "$ACTIVE_RUNNER_PID" ]]
  [[ "$(process_start_identity "$process_id")" == "$ACTIVE_RUNNER_START_IDENTITY" ]]
  [[ "$(process_command "$process_id")" == "$ACTIVE_RUNNER_COMMAND" ]]
  [[ "$(process_parent_pid "$process_id")" == "$ACTIVE_RUNNER_PARENT_PID" ]]
  [[ "$(process_group_id "$process_id")" == "$ACTIVE_RUNNER_PROCESS_GROUP" ]]
}

cleanup_guard() {
  local status=$?
  local runner_cleanup_ok=1
  trap - EXIT
  trap '' HUP INT TERM
  if [[ -n "$ACTIVE_RUNNER_PID" ]]; then
    if ! terminate_active_runner "$ACTIVE_RUNNER_PID"; then
      status=1
      runner_cleanup_ok=0
      echo "active runnerを確認できないためrun root cleanupを保留します。" >&2
    fi
  fi
  if [[ -n "$SYMLINK_PATH" ]]; then
    remove_owned_symlink "$SYMLINK_PATH" || status=1
  fi
  if [[ "$RUNNER_CLEANUP_FAILED" == "1" ]]; then
    status=125
    echo "active runnerのprocess group cleanup失敗を検知したためrun root cleanupを保留します。" >&2
  elif [[ "$runner_cleanup_ok" == "1" && -n "$RUN_ROOT" && -n "$RUN_ROOT_ID" ]]; then
    remove_owned_root "$RUN_ROOT" "$RUN_ROOT_ID" || status=1
  fi
  exit "$status"
}

handle_guard_signal() {
  local signal_name="$1"
  local exit_code="$2"
  if [[ "$RUNNER_SPAWN_IN_PROGRESS" == "1" ]]; then
    if [[ -z "$PENDING_GUARD_SIGNAL" ]]; then
      PENDING_GUARD_SIGNAL="$signal_name"
      PENDING_GUARD_EXIT_CODE="$exit_code"
    fi
    return 0
  fi
  if [[ "$GUARD_INITIALIZATION_IN_PROGRESS" == "1" ]]; then
    if [[ -z "$PENDING_GUARD_SIGNAL" ]]; then
      PENDING_GUARD_SIGNAL="$signal_name"
      PENDING_GUARD_EXIT_CODE="$exit_code"
    fi
    return 0
  fi
  trap '' HUP INT TERM
  if ! terminate_active_runner "$ACTIVE_RUNNER_PID"; then
    echo "${signal_name}受信時のactive runner cleanupがidentity不一致で失敗しました。" >&2
    exit 1
  fi
  exit "$exit_code"
}

trap cleanup_guard EXIT
trap 'handle_guard_signal HUP 129' HUP
trap 'handle_guard_signal INT 130' INT
trap 'handle_guard_signal TERM 143' TERM

RUN_ROOT="$(mktemp -d "$PRIVATE_TMP/${RUN_PREFIX}.XXXXXX")"
RUN_ROOT="$(cd "$RUN_ROOT" && pwd -P)"
RUN_ROOT_ID="$(path_identity "$RUN_ROOT")"
mkdir -p "$RUN_ROOT/logs" "$RUN_ROOT/outputs" "$RUN_ROOT/tmp"
export TSURI_TITLE_GUARD_RUN_ROOT="$RUN_ROOT"

# safe_title_qa_homeは/private/tmp直下のrun専用basenameを要求するため、
# symlink fixtureもmktempで一度所有してから、同じ所有パスをリンクへ置き換える。
SYMLINK_PATH="$(mktemp -d "$PRIVATE_TMP/${RUN_PREFIX}_link.XXXXXX")"
SYMLINK_PATH_ID="$(path_identity "$SYMLINK_PATH")"
rmdir -- "$SYMLINK_PATH"
ln -s -- "$RUN_ROOT" "$SYMLINK_PATH"

GUARD_INITIALIZATION_IN_PROGRESS=0
if [[ -n "$PENDING_GUARD_SIGNAL" ]]; then
  pending_signal="$PENDING_GUARD_SIGNAL"
  pending_exit_code="$PENDING_GUARD_EXIT_CODE"
  PENDING_GUARD_SIGNAL=""
  PENDING_GUARD_EXIT_CODE=""
  handle_guard_signal "$pending_signal" "$pending_exit_code"
fi

expect_rejected() {
  local candidate="$1"
  if TSURI_TITLE_VISUAL_QA_GUARD_ONLY=1 TSURI_GODOT_HOME="$candidate" "$RUNNER" >/dev/null 2>&1; then
    echo "危険なHOMEが拒否されませんでした: ${candidate:-<empty>}" >&2
    exit 1
  fi
  if [[ ! -f "$RUN_ROOT/sentinel" ]]; then
    echo "guard check中にsentinelが削除されました。" >&2
    exit 1
  fi
}

touch "$RUN_ROOT/sentinel"
expect_rejected ""
expect_rejected "/"
expect_rejected "$HOME"
expect_rejected "$PRIVATE_TMP/not_tsuri_title"
expect_rejected "$SYMLINK_PATH"
expect_rejected "$RUN_ROOT/nested"

TSURI_TITLE_VISUAL_QA_GUARD_ONLY=1 TSURI_GODOT_HOME="$RUN_ROOT" "$RUNNER" >/dev/null
if [[ ! -f "$RUN_ROOT/sentinel" ]]; then
  echo "guard-only成功経路がsafe HOMEを削除しました。" >&2
  exit 1
fi

if [[ -n "${GODOT_BIN:-}" ]]; then
  GODOT="$GODOT_BIN"
elif command -v godot >/dev/null 2>&1; then
  GODOT=godot
elif command -v godot4 >/dev/null 2>&1; then
  GODOT=godot4
elif [[ -x "/Applications/Godot.app/Contents/MacOS/Godot" ]]; then
  GODOT="/Applications/Godot.app/Contents/MacOS/Godot"
else
  echo "Godot 4.xが見つかりません。" >&2
  exit 1
fi

run_bounded() {
  local label="$1"
  local log_path="$2"
  shift 2
  RUNNER_SPAWN_IN_PROGRESS=1
  python3 "$COMMAND_RUNNER" run \
    --timeout-seconds "$COMMAND_TIMEOUT_SECONDS" \
    --term-grace-seconds "$TERM_GRACE_SECONDS" \
    --log "$log_path" -- "$@" &
  ACTIVE_RUNNER_PID=$!
  if ! record_active_runner; then
    RUNNER_SPAWN_IN_PROGRESS=0
    echo "active runnerの起動identityを取得できませんでした。" >&2
    local identity_status=125
    if wait "$ACTIVE_RUNNER_PID"; then
      identity_status=125
    else
      identity_status=$?
    fi
    clear_active_runner
    if [[ -n "$PENDING_GUARD_SIGNAL" ]]; then
      local pending_signal="$PENDING_GUARD_SIGNAL"
      local pending_exit_code="$PENDING_GUARD_EXIT_CODE"
      PENDING_GUARD_SIGNAL=""
      PENDING_GUARD_EXIT_CODE=""
      handle_guard_signal "$pending_signal" "$pending_exit_code"
    fi
    return "$identity_status"
  fi
  RUNNER_SPAWN_IN_PROGRESS=0
  if [[ -n "$PENDING_GUARD_SIGNAL" ]]; then
    local pending_signal="$PENDING_GUARD_SIGNAL"
    local pending_exit_code="$PENDING_GUARD_EXIT_CODE"
    PENDING_GUARD_SIGNAL=""
    PENDING_GUARD_EXIT_CODE=""
    handle_guard_signal "$pending_signal" "$pending_exit_code"
  fi
  local status=0
  if wait "$ACTIVE_RUNNER_PID"; then
    status=0
  else
    status=$?
  fi
  clear_active_runner
  if [[ "$status" -eq 125 ]]; then
    RUNNER_CLEANUP_FAILED=1
    echo "title visual QA guardの${label}がprocess group cleanup失敗(status=125)を返しました。run root cleanupを保留します。" >&2
  fi
  if [[ "$status" -ne 0 ]]; then
    echo "title visual QA guardの${label}が失敗しました: status=$status" >&2
    if [[ -f "$log_path" && ! -L "$log_path" ]]; then
      cat "$log_path" >&2
    fi
    return "$status"
  fi
}

PROJECT_ROOT="$RUN_ROOT/project"
IMPORT_HOME="$RUN_ROOT/import_home"
SMOKE_HOME="$RUN_ROOT/smoke_home"
DIRECT_HOME="$RUN_ROOT/direct_home"
NESTED_HOME="$RUN_ROOT/nested_home"
NESTED_TARGET="$RUN_ROOT/nested_target"
DIRECT_SYMLINK_HOME="$RUN_ROOT/direct_symlink_home"
mkdir -p "$IMPORT_HOME" "$SMOKE_HOME" "$DIRECT_HOME" "$NESTED_HOME" "$NESTED_TARGET" "$RUN_ROOT/Library/Application Support"

if ! command -v rsync >/dev/null 2>&1; then
  echo "run固有project rootの作成にrsyncが必要です。" >&2
  exit 1
fi
mkdir -p "$PROJECT_ROOT/src" "$PROJECT_ROOT/tools" \
  "$PROJECT_ROOT/assets/showcase/title" "$PROJECT_ROOT/assets/showcase/common" \
  "$PROJECT_ROOT/assets/fonts" "$PROJECT_ROOT/assets/product"
cp "$ROOT/project.godot" "$PROJECT_ROOT/project.godot"
rsync -a "$ROOT/src/" "$PROJECT_ROOT/src/"
cp "$ROOT/tools/title_preview.gd" "$ROOT/tools/title_preview.tscn" \
  "$ROOT/tools/title_preview_guard_smoke.gd" "$ROOT/tools/title_preview_guard_smoke.tscn" \
  "$PROJECT_ROOT/tools/"
rsync -a "$ROOT/assets/showcase/title/" "$PROJECT_ROOT/assets/showcase/title/"
rsync -a "$ROOT/assets/showcase/common/" "$PROJECT_ROOT/assets/showcase/common/"
rsync -a "$ROOT/assets/fonts/line_seed/" "$PROJECT_ROOT/assets/fonts/line_seed/"
rsync -a "$ROOT/assets/product/" "$PROJECT_ROOT/assets/product/"

run_bounded "import" "$RUN_ROOT/logs/import.log" \
  env HOME="$IMPORT_HOME" TMPDIR="$RUN_ROOT/tmp" TSURI_GODOT_HOME="$IMPORT_HOME" \
  "$GODOT" --headless --editor --path "$PROJECT_ROOT" --import --quit

run_bounded "guard smoke" "$RUN_ROOT/logs/guard-smoke.log" \
  env HOME="$SMOKE_HOME" TMPDIR="$RUN_ROOT/tmp" TSURI_GODOT_HOME="$SMOKE_HOME" \
  "$GODOT" --headless --path "$PROJECT_ROOT" "res://tools/title_preview_guard_smoke.tscn"

ARTIFACT_DIR="$DIRECT_HOME/Library/Application Support/tsuri_quest_umi/slots/1"
mkdir -p "$ARTIFACT_DIR" "$DIRECT_HOME/Library/Application Support/tsuri_quest_umi/shader_cache"
printf '%s' '{"version":1,"money":111}' >"$ARTIFACT_DIR/tsuri_quest_save.json"
printf '%s' '{"version":1,"money":222}' >"$ARTIFACT_DIR/tsuri_quest_save.json.bak"
printf '%s' '{"version":1,"money":333}' >"$ARTIFACT_DIR/tsuri_quest_save.json.tmp"
hash_artifacts() {
  shasum -a 256 \
    "$ARTIFACT_DIR/tsuri_quest_save.json" \
    "$ARTIFACT_DIR/tsuri_quest_save.json.bak" \
    "$ARTIFACT_DIR/tsuri_quest_save.json.tmp"
}
HASHES_BEFORE="$(hash_artifacts)"

run_bounded "direct normal preview" "$RUN_ROOT/logs/direct-normal.log" \
  env TSURI_QA_SANDBOX=1 TSURI_QA_DETERMINISTIC=1 \
  TSURI_TITLE_PREVIEW_OUT="$RUN_ROOT/outputs/direct_normal.png" \
  HOME="$DIRECT_HOME" TMPDIR="$RUN_ROOT/tmp" \
  "$GODOT" --path "$PROJECT_ROOT" "res://tools/title_preview.tscn"
if [[ "$(hash_artifacts)" != "$HASHES_BEFORE" ]]; then
  echo "direct normal previewがsave artifactを変更しました。" >&2
  exit 1
fi

mkdir -p "$NESTED_HOME/Library/Application Support" "$NESTED_TARGET/slots/1"
printf '%s' '{"version":1,"money":444}' >"$NESTED_TARGET/slots/1/tsuri_quest_save.json"
NESTED_HASH_BEFORE="$(shasum -a 256 "$NESTED_TARGET/slots/1/tsuri_quest_save.json")"
ln -s -- "$NESTED_TARGET" "$NESTED_HOME/Library/Application Support/tsuri_quest_umi"
if run_bounded "nested symlink preview" "$RUN_ROOT/logs/nested-symlink.log" \
  env TSURI_QA_SANDBOX=1 TSURI_QA_DETERMINISTIC=1 TSURI_TITLE_PREVIEW_MODE=invalid_artifact \
  TSURI_TITLE_PREVIEW_ALLOW_MUTATION=1 TSURI_TITLE_PREVIEW_OUT="$RUN_ROOT/outputs/nested_invalid.png" \
  HOME="$NESTED_HOME" TMPDIR="$RUN_ROOT/tmp" \
  "$GODOT" --path "$PROJECT_ROOT" "res://tools/title_preview.tscn"; then
  echo "nested symlinkを含むinvalid previewが成功しました。" >&2
  exit 1
fi
if [[ "$(shasum -a 256 "$NESTED_TARGET/slots/1/tsuri_quest_save.json")" != "$NESTED_HASH_BEFORE" ]]; then
  echo "nested symlink拒否時に外部artifactが変更されました。" >&2
  exit 1
fi

if run_bounded "direct invalid preview" "$RUN_ROOT/logs/direct-invalid.log" \
  env TSURI_QA_SANDBOX=1 TSURI_QA_DETERMINISTIC=1 TSURI_TITLE_PREVIEW_MODE=invalid_artifact \
  TSURI_TITLE_PREVIEW_OUT="$RUN_ROOT/outputs/direct_invalid.png" \
  HOME="$DIRECT_HOME" TMPDIR="$RUN_ROOT/tmp" \
  "$GODOT" --path "$PROJECT_ROOT" "res://tools/title_preview.tscn"; then
  echo "mutation sentinelなしのinvalid previewが成功しました。" >&2
  exit 1
fi
if [[ "$(hash_artifacts)" != "$HASHES_BEFORE" ]]; then
  echo "拒否されたinvalid previewがsave artifactを変更しました。" >&2
  exit 1
fi

ln -s -- "$DIRECT_HOME" "$DIRECT_SYMLINK_HOME"
if run_bounded "HOME symlink preview" "$RUN_ROOT/logs/home-symlink.log" \
  env TSURI_QA_SANDBOX=1 TSURI_QA_DETERMINISTIC=1 TSURI_TITLE_PREVIEW_MODE=invalid_artifact \
  TSURI_TITLE_PREVIEW_ALLOW_MUTATION=1 TSURI_TITLE_PREVIEW_OUT="$RUN_ROOT/outputs/home_symlink_invalid.png" \
  HOME="$DIRECT_SYMLINK_HOME" TMPDIR="$RUN_ROOT/tmp" \
  "$GODOT" --path "$PROJECT_ROOT" "res://tools/title_preview.tscn"; then
  echo "symlink HOMEのinvalid previewが成功しました。" >&2
  exit 1
fi
if [[ "$(hash_artifacts)" != "$HASHES_BEFORE" ]]; then
  echo "symlink HOME拒否時にsave artifactが変更されました。" >&2
  exit 1
fi

echo "title visual QA HOME guard check passed."
