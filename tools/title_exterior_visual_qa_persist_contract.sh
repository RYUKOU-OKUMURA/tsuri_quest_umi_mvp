#!/usr/bin/env bash
set -euo pipefail

# The explicit persist wrapper must delegate the complete publish to the
# deterministic same-state helper. It must never resurrect title_visual_qa's
# retired live-after cp path, even when the old environment flag is present.
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fixture_root="$(mktemp -d /private/tmp/tsuri_title_exterior_visual_qa_persist_contract.XXXXXX)"
fixture_tools="$fixture_root/tools"
fixture_evidence="$fixture_root/docs/qa/evidence/title"
export TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR="$fixture_root/tsuri_title_exterior_evidence_publish.lock"
export TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_TRACE="$fixture_root/lock.trace"
states=(normal empty occupied 3slot difficulty overwrite storage_blocked invalid_artifact)
stale_child_log="/private/tmp/tsuri_title_exterior_visual_qa_persist_child.XXXXXX.log"
stale_child_log_created=0
parallel_root_a="$fixture_root/parallel_a"
parallel_root_b="$fixture_root/parallel_b"
parallel_suffix="${fixture_root##*.}"
parallel_lock_root_a="/private/tmp/tsuri_title_persist_parallel_a_${parallel_suffix}"
parallel_lock_root_b="/private/tmp/tsuri_title_persist_parallel_b_${parallel_suffix}"
spoof_owner_pid=""
tracked_paths=()
for state in "${states[@]}"; do
  tracked_paths+=(
    "$fixture_evidence/2026-07-27_u04_before_${state}.png"
    "$fixture_evidence/2026-07-27_u04_after_${state}.png"
    "$fixture_evidence/2026-07-27_u04_before_after_${state}.png"
    "$fixture_evidence/2026-07-27_u04_shrink_${state}.png"
  )
done
tracked_paths+=(
  "$fixture_evidence/2026-07-27_u04_same_state_capture_manifest.txt"
  "$fixture_evidence/2026-07-27_u04_boot_splash_runtime.png"
  "$fixture_evidence/2026-07-27_u04_product_icon_shrink.png"
)
real_worktree="$fixture_root/real_worktree"
real_persist_pid=""
real_launcher_pid=""
cleanup() {
  if [[ -n "$real_persist_pid" ]] && kill -0 "$real_persist_pid" 2>/dev/null; then
    kill -KILL "$real_persist_pid" 2>/dev/null || true
    wait "$real_persist_pid" 2>/dev/null || true
  fi
  if [[ -n "$real_launcher_pid" ]] && kill -0 "$real_launcher_pid" 2>/dev/null; then
    kill -KILL "$real_launcher_pid" 2>/dev/null || true
    wait "$real_launcher_pid" 2>/dev/null || true
  fi
  if [[ -d "$real_worktree" ]]; then
    git -C "$ROOT" worktree remove --force "$real_worktree" >/dev/null 2>&1 || true
  fi
  if [[ -n "$spoof_owner_pid" ]] && kill -0 "$spoof_owner_pid" 2>/dev/null; then
    kill -KILL "$spoof_owner_pid" 2>/dev/null || true
    wait "$spoof_owner_pid" 2>/dev/null || true
  fi
  if [[ -n "${persist_pid:-}" ]] && kill -0 "$persist_pid" 2>/dev/null; then
    kill -KILL "$persist_pid" 2>/dev/null || true
  fi
  if [[ -s "${child_pid_file:-}" ]]; then
    child_pid="$(<"$child_pid_file")"
    if [[ "$child_pid" =~ ^[0-9]+$ ]] && kill -0 "$child_pid" 2>/dev/null; then
      kill -KILL "$child_pid" 2>/dev/null || true
    fi
  fi
  if [[ -d "$fixture_root" ]]; then
    find "$fixture_root" -depth -delete
  fi
  for lock_root in "$parallel_lock_root_a" "$parallel_lock_root_b"; do
    if [[ -d "$lock_root" && ! -L "$lock_root" ]]; then
      find "$lock_root" -depth -delete
    fi
  done
  if [[ "$stale_child_log_created" == "1" && -e "$stale_child_log" && ! -L "$stale_child_log" ]]; then
    unlink "$stale_child_log"
  fi
}
trap cleanup EXIT

if [[ ! -e "$stale_child_log" ]]; then
  printf 'stale literal fixture\n' >"$stale_child_log"
  stale_child_log_created=1
fi

if rg -n 'TSURI_TITLE_VISUAL_QA_PERSIST|PERSIST_EVIDENCE|build_title_exterior_comparison|2026-07-27_u04_after_' \
  "$ROOT/tools/title_visual_qa.sh" >/dev/null; then
  echo "title_visual_qa.sh still contains a fixed-evidence persist path" >&2
  exit 1
fi
if ! rg -n 'title_exterior_same_state_capture\.sh' "$ROOT/tools/title_exterior_visual_qa_persist.sh" >/dev/null; then
  echo "persist wrapper does not delegate to same-state capture" >&2
  exit 1
fi
if rg -n 'title_visual_qa\.sh|TSURI_TITLE_VISUAL_QA_PERSIST=1' \
  "$ROOT/tools/title_exterior_visual_qa_persist.sh" >/dev/null; then
  echo "persist wrapper still invokes the retired live-after path" >&2
  exit 1
fi

mkdir -p "$fixture_tools" "$fixture_evidence"
cp "$ROOT/tools/title_exterior_visual_qa_persist.sh" "$fixture_tools/title_exterior_visual_qa_persist.sh"
cp "$ROOT/tools/title_exterior_boot_publish.sh" "$fixture_tools/title_exterior_boot_publish.sh"
cp "$ROOT/tools/title_exterior_evidence_lock.sh" "$fixture_tools/title_exterior_evidence_lock.sh"
cp "$ROOT/tools/export_command_runner.py" "$fixture_tools/export_command_runner.py"
chmod +x "$fixture_tools/title_exterior_visual_qa_persist.sh" "$fixture_tools/title_exterior_boot_publish.sh" "$fixture_tools/title_exterior_evidence_lock.sh"
if rg -n 'mktemp .*XXXXXX\.log' "$ROOT/tools/title_exterior_visual_qa_persist.sh" >/dev/null; then
  echo "persist wrapper still appends a literal suffix after BSD mktemp XXXXXX" >&2
  exit 1
fi

cat >"$fixture_tools/process_title_exterior_assets.py" <<'FAKE_PROCESSOR'
from pathlib import Path
import os
import sys
if sys.argv[1:] != ["--check"]:
    raise SystemExit(f"processor received unexpected args: {sys.argv[1:]!r}")
Path(os.environ["TSURI_PERSIST_CONTRACT_PROCESSOR_MARKER"]).write_text("processor-check\n", encoding="utf-8")
FAKE_PROCESSOR

for state in "${states[@]}"; do
  printf 'before-%s\n' "$state" >"$fixture_evidence/2026-07-27_u04_before_${state}.png"
  printf 'after-original-%s\n' "$state" >"$fixture_evidence/2026-07-27_u04_after_${state}.png"
  printf 'comparison-%s\n' "$state" >"$fixture_evidence/2026-07-27_u04_before_after_${state}.png"
  printf 'shrink-%s\n' "$state" >"$fixture_evidence/2026-07-27_u04_shrink_${state}.png"
done
printf 'old-manifest\n' >"$fixture_evidence/2026-07-27_u04_same_state_capture_manifest.txt"
printf 'old-boot\n' >"$fixture_evidence/2026-07-27_u04_boot_splash_runtime.png"
printf 'old-icon-shrink\n' >"$fixture_evidence/2026-07-27_u04_product_icon_shrink.png"

cat >"$fixture_tools/title_visual_qa.sh" <<'FAKE_LIVE_QA'
#!/usr/bin/env bash
set -euo pipefail
printf 'live-after-path-called\n' >"$TSURI_PERSIST_CONTRACT_LIVE_MARKER"
exit 99
FAKE_LIVE_QA
chmod +x "$fixture_tools/title_visual_qa.sh"

cat >"$fixture_tools/title_exterior_same_state_capture.sh" <<'FAKE_SAME_STATE'
#!/usr/bin/env bash
set -euo pipefail
source "$TSURI_PERSIST_CONTRACT_LOCK_HELPER"
acquire_title_exterior_evidence_lock
printf 'lock-reentry-ok\n' >"$TSURI_PERSIST_CONTRACT_REENTRY_MARKER"
release_title_exterior_evidence_lock
printf 'deterministic_mtime=2026-07-27 09:00:00\nstates=normal,empty,occupied,3slot,difficulty,overwrite,storage_blocked,invalid_artifact\n' \
  >"$TSURI_PERSIST_CONTRACT_SAME_STATE_MARKER"
stage="$(mktemp -d "$TSURI_PERSIST_CONTRACT_EVIDENCE/.u04_same_state_publish.contract.XXXXXX")"
cleanup_stage() {
  if [[ -d "$stage" ]]; then find "$stage" -depth -delete; fi
}
trap cleanup_stage EXIT
for state in normal empty occupied 3slot difficulty overwrite storage_blocked invalid_artifact; do
  printf 'before-deterministic-%s\n' "$state" >"$TSURI_PERSIST_CONTRACT_EVIDENCE/2026-07-27_u04_before_${state}.png"
  printf 'after-deterministic-%s\n' "$state" >"$stage/2026-07-27_u04_after_${state}.png"
  printf 'comparison-deterministic-%s\n' "$state" >"$TSURI_PERSIST_CONTRACT_EVIDENCE/2026-07-27_u04_before_after_${state}.png"
  printf 'shrink-deterministic-%s\n' "$state" >"$TSURI_PERSIST_CONTRACT_EVIDENCE/2026-07-27_u04_shrink_${state}.png"
done
for state in normal empty occupied 3slot difficulty overwrite storage_blocked invalid_artifact; do
  mv -f "$stage/2026-07-27_u04_after_${state}.png" \
    "$TSURI_PERSIST_CONTRACT_EVIDENCE/2026-07-27_u04_after_${state}.png"
done
printf 'manifest-deterministic\n' >"$TSURI_PERSIST_CONTRACT_EVIDENCE/2026-07-27_u04_same_state_capture_manifest.txt"
if [[ "${TSURI_PERSIST_CONTRACT_MODE:-success}" == nested_hang ]]; then
  python3 "$TSURI_PERSIST_CONTRACT_RUNNER" run \
    --timeout-seconds 30 --term-grace-seconds 1 --log "$TSURI_PERSIST_CONTRACT_INNER_LOG" -- \
    env TSURI_PERSIST_CONTRACT_LEAF_PID_FILE="$TSURI_PERSIST_CONTRACT_LEAF_PID_FILE" \
    "$TSURI_PERSIST_CONTRACT_LEAF" &
  inner_pid="$!"
  printf '%s\n' "$inner_pid" >"$TSURI_PERSIST_CONTRACT_INNER_PID_FILE"
  while [[ ! -s "$TSURI_PERSIST_CONTRACT_LEAF_PID_FILE" ]]; do sleep 0.01; done
  wait "$inner_pid"
  printf 'delayed-nested-publish\n' >"$TSURI_PERSIST_CONTRACT_DELAYED_MARKER"
  while true; do sleep 1; done
fi
if [[ "${TSURI_PERSIST_CONTRACT_MODE:-success}" == hang ]]; then
  /bin/sh -c 'trap "" TERM INT; while true; do sleep 1; done' &
  printf '%s\n' "$!" >"$TSURI_PERSIST_CONTRACT_CHILD_PID"
  while true; do sleep 1; done
fi
if [[ "${TSURI_PERSIST_CONTRACT_MODE:-success}" == fail ]]; then
  echo 'intentional same-state failure' >&2
  exit 41
fi
FAKE_SAME_STATE
chmod +x "$fixture_tools/title_exterior_same_state_capture.sh"

cat >"$fixture_tools/term_ignoring_leaf.sh" <<'FAKE_TERM_IGNORING_LEAF'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$$" >"$TSURI_PERSIST_CONTRACT_LEAF_PID_FILE"
trap '' TERM INT
while true; do sleep 1; done
FAKE_TERM_IGNORING_LEAF
chmod +x "$fixture_tools/term_ignoring_leaf.sh"

cat >"$fixture_tools/title_exterior_boot_capture.sh" <<'FAKE_BOOT_CAPTURE'
#!/usr/bin/env bash
set -euo pipefail
if [[ "${TSURI_PERSIST_CONTRACT_MODE:-}" == boot_fail ]]; then
  printf 'partial-boot\n' >"$TSURI_BOOT_CAPTURE_OUTPUT"
  echo 'intentional boot failure' >&2
  exit 42
fi
if [[ "${TSURI_PERSIST_CONTRACT_MODE:-}" == product_fail ]]; then
  printf 'boot-capture-product-fail\n' >"$TSURI_BOOT_CAPTURE_OUTPUT"
else
  printf 'boot-capture\n' >"$TSURI_BOOT_CAPTURE_OUTPUT"
fi
FAKE_BOOT_CAPTURE
chmod +x "$fixture_tools/title_exterior_boot_capture.sh"

cat >"$fixture_tools/build_title_exterior_product_evidence.py" <<'FAKE_PRODUCT_EVIDENCE'
from pathlib import Path
import os
import sys

evidence = Path(os.environ["TSURI_PERSIST_CONTRACT_EVIDENCE"])
mode = os.environ.get("TSURI_PERSIST_CONTRACT_MODE", "")
product = evidence / "2026-07-27_u04_product_icon_shrink.png"
if mode == "product_fail":
    boot = evidence / "2026-07-27_u04_boot_splash_runtime.png"
    Path(os.environ["TSURI_PERSIST_CONTRACT_BOOT_SEEN"]).write_text(boot.read_text(encoding="utf-8"), encoding="utf-8")
    product.write_text("product-icon-shrink-product-fail\n", encoding="utf-8")
    Path(os.environ["TSURI_PERSIST_CONTRACT_PRODUCT_MARKER"]).write_text("product-evidence-product-fail\n", encoding="utf-8")
    print("intentional product failure after canonical boot/product writes", file=sys.stderr)
    raise SystemExit(43)
product.write_text("product-icon-shrink\n", encoding="utf-8")
Path(os.environ["TSURI_PERSIST_CONTRACT_PRODUCT_MARKER"]).write_text("product-evidence\n", encoding="utf-8")
FAKE_PRODUCT_EVIDENCE

export TSURI_PERSIST_CONTRACT_LOCK_HELPER="$fixture_tools/title_exterior_evidence_lock.sh"
export TSURI_PERSIST_CONTRACT_REENTRY_MARKER="$fixture_root/lock_reentry.marker"

hashes_before="$fixture_root/hashes_before.txt"
hashes_after="$fixture_root/hashes_after.txt"
hashes_initial="$fixture_root/hashes_initial.txt"
for target in "${tracked_paths[@]}"; do
  shasum -a 256 "$target"
done >"$hashes_initial"

success_marker="$fixture_root/same_state_success.marker"
live_marker="$fixture_root/live_after.marker"
product_marker="$fixture_root/product.marker"
processor_marker="$fixture_root/processor.marker"
TSURI_PERSIST_CONTRACT_MODE=success \
TSURI_PERSIST_CONTRACT_EVIDENCE="$fixture_evidence" \
TSURI_PERSIST_CONTRACT_SAME_STATE_MARKER="$success_marker" \
TSURI_PERSIST_CONTRACT_LIVE_MARKER="$live_marker" \
TSURI_PERSIST_CONTRACT_PRODUCT_MARKER="$product_marker" \
TSURI_PERSIST_CONTRACT_PROCESSOR_MARKER="$processor_marker" \
TSURI_TITLE_VISUAL_QA_PERSIST=1 \
"$fixture_tools/title_exterior_visual_qa_persist.sh"

[[ -s "$success_marker" ]] || { echo "same-state helper was not invoked" >&2; exit 1; }
rg -q '^lock-reentry-ok$' "$TSURI_PERSIST_CONTRACT_REENTRY_MARKER"
rg -q '^deterministic_mtime=2026-07-27 09:00:00$' "$success_marker"
[[ ! -e "$live_marker" ]] || { echo "retired live-after path was invoked" >&2; exit 1; }
[[ -s "$product_marker" ]] || { echo "boot/product publish did not complete" >&2; exit 1; }
rg -q '^processor-check$' "$processor_marker"
for state in "${states[@]}"; do
  rg -q "^before-deterministic-${state}$" "$fixture_evidence/2026-07-27_u04_before_${state}.png"
  rg -q "^after-deterministic-${state}$" "$fixture_evidence/2026-07-27_u04_after_${state}.png"
  rg -q "^comparison-deterministic-${state}$" "$fixture_evidence/2026-07-27_u04_before_after_${state}.png"
  rg -q "^shrink-deterministic-${state}$" "$fixture_evidence/2026-07-27_u04_shrink_${state}.png"
done
rg -q '^manifest-deterministic$' "$fixture_evidence/2026-07-27_u04_same_state_capture_manifest.txt"
rg -q '^product-icon-shrink$' "$fixture_evidence/2026-07-27_u04_product_icon_shrink.png"
for target in "${tracked_paths[@]}"; do
  shasum -a 256 "$target"
done >"$hashes_before"
if cmp -s "$hashes_initial" "$hashes_before"; then
  echo "success fixture did not mutate the complete 35-target batch" >&2
  exit 1
fi

# The fake same-state cases above do not create real transaction roots. This
# fixture uses a clean detached worktree and the checked-in helper itself,
# pauses after the real stage/backup exists, then sends TERM three times to the
# outer persist wrapper. All roots and all 35 canonical targets must recover.
real_temp_parent="$fixture_root/real_temp"
real_transaction_parent="$fixture_root/real_transactions"
real_backup_parent="$fixture_root/real_backups"
real_log_dir="$fixture_root/real_logs"
real_lock="$fixture_root/real_lock/tsuri_title_exterior_evidence_publish.lock"
real_lock_trace="$fixture_root/real_lock.trace"
real_gate="$fixture_root/real_pause_gate"
real_marker="$fixture_root/real_pause_marker"
real_fake_godot="$fixture_root/real_fake_godot"
mkdir -p "$real_temp_parent" "$real_transaction_parent" "$real_backup_parent" "$real_log_dir" "${real_lock%/*}"
git -C "$ROOT" worktree add --detach "$real_worktree" HEAD >/dev/null
cat >"$real_fake_godot" <<'REAL_FAKE_GODOT'
#!/usr/bin/env bash
set -euo pipefail
if [[ " $* " == *" --import "* ]]; then
  exit 0
fi
cp "$TSURI_REAL_CAPTURE_SOURCE" "$TSURI_TITLE_PREVIEW_OUT"
REAL_FAKE_GODOT
chmod +x "$real_fake_godot"
real_launcher="$fixture_root/real_launcher.py"
cat >"$real_launcher" <<'REAL_LAUNCHER'
from pathlib import Path
import subprocess
import sys

script, pid_path, status_path, log_path = map(Path, sys.argv[1:])
with log_path.open("w", encoding="utf-8") as log:
    child = subprocess.Popen([str(script)], stdout=log, stderr=subprocess.STDOUT)
    pid_path.write_text(str(child.pid) + "\n", encoding="utf-8")
    return_code = child.wait(timeout=20)
status_path.write_text(str(return_code) + "\n", encoding="utf-8")
REAL_LAUNCHER
real_source_png="$real_worktree/docs/qa/evidence/title/2026-07-27_u04_before_normal.png"
snapshot_real_process_tree() {
  local root_pid="$1" output="$2" parent child start command seen_pid
  local -a queue=()
  local -a seen=()
  : >"$output"
  queue=("$root_pid")
  while [[ "${#queue[@]}" -gt 0 ]]; do
    parent="${queue[0]}"
    queue=("${queue[@]:1}")
    [[ "$parent" =~ ^[0-9]+$ ]] || continue
    if [[ "${#seen[@]}" -gt 0 ]]; then
      for seen_pid in "${seen[@]}"; do
        [[ "$seen_pid" != "$parent" ]] || continue 2
      done
    fi
    seen+=("$parent")
    start="$(ps -o lstart= -p "$parent" 2>/dev/null | sed 's/^ *//; s/ *$//' || true)"
    command="$(ps -o command= -p "$parent" 2>/dev/null | sed 's/^ *//; s/ *$//' || true)"
    [[ -n "$start" && -n "$command" ]] && printf '%s\t%s\t%s\n' "$parent" "$start" "$command" >>"$output"
    while read -r child; do
      [[ "$child" =~ ^[0-9]+$ ]] && queue+=("$child")
    done < <(ps -axo pid=,ppid= | awk -v parent="$parent" '$2 == parent {print $1}')
  done
}

assert_real_process_snapshot_gone() {
  local pid expected_start expected_command current_start current_command
  while IFS=$'\t' read -r pid expected_start expected_command; do
    [[ "$pid" =~ ^[0-9]+$ ]] || continue
    if kill -0 "$pid" 2>/dev/null; then
      current_start="$(ps -o lstart= -p "$pid" 2>/dev/null | sed 's/^ *//; s/ *$//' || true)"
      current_command="$(ps -o command= -p "$pid" 2>/dev/null | sed 's/^ *//; s/ *$//' || true)"
      if [[ "$current_start" == "$expected_start" && "$current_command" == "$expected_command" ]]; then
        echo "real TERM fixture left owned PID alive: $pid" >&2
        return 1
      fi
    fi
  done <"$1"
}

assert_real_wrapper_identity() {
  local pid="$1" expected_start="$2" expected_command="$3" current_start current_command
  kill -0 "$pid" 2>/dev/null || return 1
  current_start="$(ps -o lstart= -p "$pid" 2>/dev/null | sed 's/^ *//; s/ *$//' || true)"
  current_command="$(ps -o command= -p "$pid" 2>/dev/null | sed 's/^ *//; s/ *$//' || true)"
  [[ "$current_start" == "$expected_start" && "$current_command" == "$expected_command" ]]
}

real_states=(normal empty occupied 3slot difficulty overwrite storage_blocked invalid_artifact)
real_tracked_paths=()
for state in "${real_states[@]}"; do
  real_tracked_paths+=(
    "$real_worktree/docs/qa/evidence/title/2026-07-27_u04_before_${state}.png"
    "$real_worktree/docs/qa/evidence/title/2026-07-27_u04_after_${state}.png"
    "$real_worktree/docs/qa/evidence/title/2026-07-27_u04_before_after_${state}.png"
    "$real_worktree/docs/qa/evidence/title/2026-07-27_u04_shrink_${state}.png"
  )
done
real_tracked_paths+=(
  "$real_worktree/docs/qa/evidence/title/2026-07-27_u04_same_state_capture_manifest.txt"
  "$real_worktree/docs/qa/evidence/title/2026-07-27_u04_boot_splash_runtime.png"
  "$real_worktree/docs/qa/evidence/title/2026-07-27_u04_product_icon_shrink.png"
)
for real_iteration in 1 2 3; do
  real_hashes_before="$fixture_root/real_hashes_before_${real_iteration}.txt"
  real_hashes_after="$fixture_root/real_hashes_after_${real_iteration}.txt"
  for target in "${real_tracked_paths[@]}"; do
    shasum -a 256 "$target"
  done >"$real_hashes_before"
  : >"$real_gate"
  real_pid_file="$fixture_root/real_persist_pid_${real_iteration}"
  real_status_file="$fixture_root/real_persist_status_${real_iteration}"
  rm -f "$real_pid_file" "$real_status_file"
  set +e
  GODOT_BIN="$real_fake_godot" \
  TSURI_REAL_CAPTURE_SOURCE="$real_source_png" \
  TSURI_TITLE_EXTERIOR_CAPTURE_TEMP_PARENT="$real_temp_parent" \
  TSURI_TITLE_EXTERIOR_TRANSACTION_PARENT="$real_transaction_parent" \
  TSURI_TITLE_EXTERIOR_BACKUP_PARENT="$real_backup_parent" \
  TSURI_TITLE_EXTERIOR_CHILD_LOG_DIR="$real_log_dir" \
  TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR="$real_lock" \
  TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_TRACE="$real_lock_trace" \
  TSURI_TITLE_EXTERIOR_PAUSE_BEFORE_PUBLISH_MARKER="$real_marker" \
  TSURI_TITLE_EXTERIOR_PAUSE_BEFORE_PUBLISH_GATE="$real_gate" \
  python3 "$real_launcher" "$real_worktree/tools/title_exterior_visual_qa_persist.sh" "$real_pid_file" "$real_status_file" "$fixture_root/real_wrapper_${real_iteration}.log" &
  real_launcher_pid=$!
  for _attempt in $(seq 1 300); do
    [[ -s "$real_marker" && -s "$real_pid_file" ]] && break
    sleep 0.05
  done
  [[ -s "$real_marker" ]] || {
    cat "$fixture_root/real_wrapper_${real_iteration}.log" >&2
    echo "real same-state transaction pause was not reached on iteration $real_iteration" >&2
    exit 1
  }
  real_persist_pid="$(<"$real_pid_file")"
  [[ "$real_persist_pid" =~ ^[0-9]+$ ]] || { echo "real launcher did not report a wrapper PID" >&2; exit 1; }
  real_same_state_pid="$(<"$real_marker")"
  [[ "$real_same_state_pid" =~ ^[0-9]+$ ]] || { echo "real pause marker did not contain a PID" >&2; exit 1; }
  real_same_state_start="$(ps -o lstart= -p "$real_same_state_pid" 2>/dev/null | sed 's/^ *//; s/ *$//' || true)"
  real_same_state_command="$(ps -o command= -p "$real_same_state_pid" 2>/dev/null | sed 's/^ *//; s/ *$//' || true)"
  [[ -n "$real_same_state_start" && -n "$real_same_state_command" ]] || { echo "real pause PID disappeared before identity snapshot" >&2; exit 1; }
  real_process_snapshot="$fixture_root/real_process_snapshot_${real_iteration}.tsv"
  snapshot_real_process_tree "$real_persist_pid" "$real_process_snapshot"
  rg -q "^${real_same_state_pid}[[:space:]]" "$real_process_snapshot" || { echo "real pause PID is not an outer-runner descendant" >&2; exit 1; }
  real_transaction_root="$(find "$real_transaction_parent" -mindepth 1 -maxdepth 1 -type d -name 'tsuri_title_exterior_same_state_transaction.*' -print -quit)"
  real_capture_root="$(find "$real_temp_parent" -mindepth 1 -maxdepth 1 -type d -name 'tsuri_title_exterior_same_state_capture.*' -print -quit)"
  real_baseline_home_count="$(find "$real_temp_parent" -mindepth 1 -maxdepth 1 -type d -name 'tsuri_title_exterior_baseline_home.*' | wc -l | tr -d ' ')"
  real_after_home_count="$(find "$real_temp_parent" -mindepth 1 -maxdepth 1 -type d -name 'tsuri_title_exterior_after_home.*' | wc -l | tr -d ' ')"
  [[ -d "$real_transaction_root/backup" && -d "$real_transaction_root/stage" && -d "$real_capture_root" ]] || { echo "real pause roots are incomplete" >&2; exit 1; }
  [[ "$real_baseline_home_count" == "1" && "$real_after_home_count" == "1" ]] || { echo "real pause HOME roots are incomplete" >&2; exit 1; }
  real_backup_count="$(find "$real_transaction_root/backup" -mindepth 1 -maxdepth 1 -type f | wc -l | tr -d ' ')"
  real_stage_count="$(find "$real_transaction_root/stage" -mindepth 1 -maxdepth 1 -type f | wc -l | tr -d ' ')"
  [[ "$real_backup_count" == "33" && "$real_stage_count" == "33" ]] || { echo "real pause transaction does not contain 33 backup/stage files: backup=$real_backup_count stage=$real_stage_count" >&2; exit 1; }
  real_wrapper_start="$(ps -o lstart= -p "$real_persist_pid" 2>/dev/null | sed 's/^ *//; s/ *$//' || true)"
  real_wrapper_command="$(ps -o command= -p "$real_persist_pid" 2>/dev/null | sed 's/^ *//; s/ *$//' || true)"
  [[ -n "$real_wrapper_start" && -n "$real_wrapper_command" ]] || { echo "real persist wrapper identity unavailable" >&2; exit 1; }
  real_term_sent=0
  for term_index in 1 2 3; do
    if ! kill -0 "$real_persist_pid" 2>/dev/null; then
      break
    fi
    assert_real_wrapper_identity "$real_persist_pid" "$real_wrapper_start" "$real_wrapper_command" || { echo "wrapper identity changed before TERM $term_index" >&2; exit 1; }
    kill -TERM "$real_persist_pid" 2>/dev/null || true
    real_term_sent=$((real_term_sent + 1))
    sleep 0.05
  done
  [[ "$real_term_sent" -ge 1 && "$real_term_sent" -le 3 ]] || { echo "real persist TERM fixture sent no identity-verified TERM" >&2; exit 1; }
  real_exit_observed=0
  for _attempt in $(seq 1 300); do
    if [[ -s "$real_status_file" ]]; then
      real_exit_observed=1
      break
    fi
    sleep 0.05
  done
  if [[ "$real_exit_observed" != "1" ]]; then
    echo "real persist TERM fixture exceeded bounded 15s wait" >&2
    if assert_real_wrapper_identity "$real_persist_pid" "$real_wrapper_start" "$real_wrapper_command"; then
      kill -KILL "$real_persist_pid" 2>/dev/null || true
    fi
  fi
  real_status=""
  [[ -s "$real_status_file" ]] && real_status="$(<"$real_status_file")"
  set -e
  real_persist_pid=""
  [[ "$real_exit_observed" == "1" ]] || { echo "real persist TERM fixture required forced cleanup" >&2; exit 1; }
  [[ "$real_status" == "143" ]] || { echo "real persist TERM fixture expected rc143, got $real_status" >&2; exit 1; }
  ! rg -q 'could not verify' "$fixture_root/real_wrapper_${real_iteration}.log" || { echo "real persist log reports identity cleanup failure" >&2; exit 1; }
  assert_real_process_snapshot_gone "$real_process_snapshot"
  for _attempt in $(seq 1 40); do
    kill -0 "$real_launcher_pid" 2>/dev/null || break
    sleep 0.05
  done
  if kill -0 "$real_launcher_pid" 2>/dev/null; then
    kill -KILL "$real_launcher_pid" 2>/dev/null || true
    echo "real launcher did not exit after bounded wrapper status" >&2
    exit 1
  fi
  wait "$real_launcher_pid" 2>/dev/null || true
  [[ ! -e "$real_gate" ]] || unlink "$real_gate"
  for _attempt in $(seq 1 20); do
    [[ ! -e "$real_marker" ]] && break
    sleep 0.05
  done
  [[ ! -e "$real_marker" ]] || { echo "real same-state pause marker residue remains" >&2; exit 1; }
  for target in "${real_tracked_paths[@]}"; do
    shasum -a 256 "$target"
  done >"$real_hashes_after"
  cmp -s "$real_hashes_before" "$real_hashes_after"
  [[ -z "$(find "$real_temp_parent" -mindepth 1 -print -quit)" ]] || { echo "real capture_root residue remains" >&2; exit 1; }
  [[ -z "$(find "$real_transaction_parent" -mindepth 1 -print -quit)" ]] || { echo "real transaction_root residue remains" >&2; exit 1; }
  [[ -z "$(find "$real_backup_parent" -mindepth 1 -print -quit)" ]] || { echo "real persist backup residue remains" >&2; exit 1; }
  [[ -z "$(find "$real_log_dir" -mindepth 1 -print -quit)" ]] || { echo "real child-log residue remains" >&2; exit 1; }
  [[ ! -e "$real_lock" && ! -e "$real_lock.owner_token" ]] || { echo "real persist lock residue remains" >&2; exit 1; }
done
git -C "$real_worktree" status --porcelain=v1 --untracked-files=all >"$fixture_root/real_worktree_status.txt"
[[ ! -s "$fixture_root/real_worktree_status.txt" ]] || { echo "real transaction fixture left worktree changes" >&2; exit 1; }
git -C "$ROOT" worktree remove --force "$real_worktree" >/dev/null
real_worktree=""

failure_marker="$fixture_root/same_state_failure.marker"
failure_live_marker="$fixture_root/failure_live_after.marker"
set +e
TSURI_PERSIST_CONTRACT_MODE=fail \
TSURI_PERSIST_CONTRACT_EVIDENCE="$fixture_evidence" \
TSURI_PERSIST_CONTRACT_SAME_STATE_MARKER="$failure_marker" \
TSURI_PERSIST_CONTRACT_LIVE_MARKER="$failure_live_marker" \
TSURI_PERSIST_CONTRACT_PRODUCT_MARKER="$fixture_root/failure_product.marker" \
TSURI_PERSIST_CONTRACT_PROCESSOR_MARKER="$fixture_root/failure_processor.marker" \
TSURI_TITLE_VISUAL_QA_PERSIST=1 \
  "$fixture_tools/title_exterior_visual_qa_persist.sh" >"$fixture_root/failure.log" 2>&1
failure_status=$?
set -e
[[ "$failure_status" != 0 ]] || { echo "same-state failure fixture unexpectedly succeeded" >&2; exit 1; }
rg -q 'intentional same-state failure' "$fixture_root/failure.log"
for target in "${tracked_paths[@]}"; do
  shasum -a 256 "$target"
done >"$hashes_after"
cmp -s "$hashes_before" "$hashes_after"
[[ ! -e "$failure_live_marker" ]] || { echo "failure invoked retired live-after path" >&2; exit 1; }

child_pid_file="$fixture_root/child.pid"
persist_pid=""
hang_log="$fixture_root/hang.log"
set +e
TSURI_PERSIST_CONTRACT_MODE=hang \
TSURI_PERSIST_CONTRACT_EVIDENCE="$fixture_evidence" \
TSURI_PERSIST_CONTRACT_SAME_STATE_MARKER="$fixture_root/hang_same_state.marker" \
TSURI_PERSIST_CONTRACT_LIVE_MARKER="$fixture_root/hang_live_after.marker" \
TSURI_PERSIST_CONTRACT_PRODUCT_MARKER="$fixture_root/hang_product.marker" \
TSURI_PERSIST_CONTRACT_PROCESSOR_MARKER="$fixture_root/hang_processor.marker" \
TSURI_PERSIST_CONTRACT_CHILD_PID="$child_pid_file" \
TSURI_TITLE_VISUAL_QA_PERSIST=1 \
  "$fixture_tools/title_exterior_visual_qa_persist.sh" >"$hang_log" 2>&1 &
persist_pid=$!
for _attempt in $(seq 1 100); do
  [[ -s "$child_pid_file" ]] && break
  sleep 0.05
done
[[ -s "$child_pid_file" ]] || { echo "persist wrapper child did not start" >&2; exit 1; }
child_pid="$(<"$child_pid_file")"
kill -TERM "$persist_pid"
wait "$persist_pid" || hang_status=$?
set -e
persist_pid=""
[[ "${hang_status:-0}" != "0" ]] || { echo "persist interruption unexpectedly succeeded" >&2; exit 1; }
if [[ "$child_pid" =~ ^[0-9]+$ ]] && kill -0 "$child_pid" 2>/dev/null; then
  echo "persist interruption left same-state child alive: $child_pid" >&2
  exit 1
fi
for target in "${tracked_paths[@]}"; do
  shasum -a 256 "$target"
done >"$hashes_after"
cmp -s "$hashes_before" "$hashes_after"
[[ ! -e "$TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR" && ! -e "${TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR}.owner_token" ]] || {
  echo "persist interruption left fixture evidence lock" >&2
  ls -la "$fixture_root" "$TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR" 2>&1 || true
  cat "$TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR" "${TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR}.owner_token" 2>&1 || true
  cat "$TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_TRACE" 2>&1 || true
  exit 1
}

set +e
TSURI_PERSIST_CONTRACT_MODE=boot_fail \
TSURI_PERSIST_CONTRACT_EVIDENCE="$fixture_evidence" \
TSURI_PERSIST_CONTRACT_SAME_STATE_MARKER="$fixture_root/boot_failure_same_state.marker" \
TSURI_PERSIST_CONTRACT_LIVE_MARKER="$fixture_root/boot_failure_live_after.marker" \
TSURI_PERSIST_CONTRACT_PRODUCT_MARKER="$fixture_root/boot_failure_product.marker" \
TSURI_PERSIST_CONTRACT_PROCESSOR_MARKER="$fixture_root/boot_failure_processor.marker" \
TSURI_TITLE_VISUAL_QA_PERSIST=1 \
  "$fixture_tools/title_exterior_visual_qa_persist.sh" >"$fixture_root/boot_failure.log" 2>&1
boot_failure_status=$?
set -e
[[ "$boot_failure_status" != 0 ]] || { echo "boot failure fixture unexpectedly succeeded" >&2; exit 1; }
rg -q 'intentional boot failure' "$fixture_root/boot_failure.log"
for target in "${tracked_paths[@]}"; do
  shasum -a 256 "$target"
done >"$hashes_after"
cmp -s "$hashes_before" "$hashes_after"

product_failure_marker="$fixture_root/product_failure.marker"
product_failure_boot_seen="$fixture_root/product_failure_boot_seen.txt"
set +e
TSURI_PERSIST_CONTRACT_MODE=product_fail \
TSURI_PERSIST_CONTRACT_EVIDENCE="$fixture_evidence" \
TSURI_PERSIST_CONTRACT_SAME_STATE_MARKER="$fixture_root/product_failure_same_state.marker" \
TSURI_PERSIST_CONTRACT_LIVE_MARKER="$fixture_root/product_failure_live_after.marker" \
TSURI_PERSIST_CONTRACT_PRODUCT_MARKER="$product_failure_marker" \
TSURI_PERSIST_CONTRACT_PROCESSOR_MARKER="$fixture_root/product_failure_processor.marker" \
TSURI_PERSIST_CONTRACT_BOOT_SEEN="$product_failure_boot_seen" \
TSURI_TITLE_VISUAL_QA_PERSIST=1 \
  "$fixture_tools/title_exterior_visual_qa_persist.sh" >"$fixture_root/product_failure.log" 2>&1
product_failure_status=$?
set -e
[[ "$product_failure_status" != 0 ]] || { echo "product failure fixture unexpectedly succeeded" >&2; exit 1; }
rg -q 'intentional product failure after canonical boot/product writes' "$fixture_root/product_failure.log"
rg -q '^boot-capture-product-fail$' "$product_failure_boot_seen"
rg -q '^product-evidence-product-fail$' "$product_failure_marker"
for target in "${tracked_paths[@]}"; do
  shasum -a 256 "$target"
done >"$hashes_after"
cmp -s "$hashes_before" "$hashes_after"

for nested_iteration in 1 2 3; do
  nested_inner_pid_file="$fixture_root/nested_${nested_iteration}.inner.pid"
  nested_leaf_pid_file="$fixture_root/nested_${nested_iteration}.leaf.pid"
  nested_delayed_marker="$fixture_root/nested_${nested_iteration}.delayed.marker"
  nested_inner_log="$fixture_root/nested_${nested_iteration}.inner.log"
  nested_wrapper_log="$fixture_root/nested_${nested_iteration}.wrapper.log"
  nested_root="$fixture_root/nested_${nested_iteration}"
  nested_log_dir="$nested_root/logs"
  nested_transaction_parent="$nested_root/transactions"
  mkdir -p "$nested_log_dir" "$nested_transaction_parent"
  set +e
  TSURI_PERSIST_CONTRACT_MODE=nested_hang \
  TSURI_PERSIST_CONTRACT_EVIDENCE="$fixture_evidence" \
  TSURI_PERSIST_CONTRACT_SAME_STATE_MARKER="$fixture_root/nested_${nested_iteration}.same_state.marker" \
  TSURI_PERSIST_CONTRACT_LIVE_MARKER="$fixture_root/nested_${nested_iteration}.live_after.marker" \
  TSURI_PERSIST_CONTRACT_PRODUCT_MARKER="$fixture_root/nested_${nested_iteration}.product.marker" \
  TSURI_PERSIST_CONTRACT_PROCESSOR_MARKER="$fixture_root/nested_${nested_iteration}.processor.marker" \
  TSURI_PERSIST_CONTRACT_RUNNER="$fixture_tools/export_command_runner.py" \
  TSURI_PERSIST_CONTRACT_LEAF="$fixture_tools/term_ignoring_leaf.sh" \
  TSURI_PERSIST_CONTRACT_INNER_PID_FILE="$nested_inner_pid_file" \
  TSURI_PERSIST_CONTRACT_LEAF_PID_FILE="$nested_leaf_pid_file" \
  TSURI_PERSIST_CONTRACT_DELAYED_MARKER="$nested_delayed_marker" \
  TSURI_PERSIST_CONTRACT_INNER_LOG="$nested_inner_log" \
  TSURI_TITLE_EXTERIOR_CHILD_LOG_DIR="$nested_log_dir" \
  TSURI_TITLE_EXTERIOR_TRANSACTION_PARENT="$nested_transaction_parent" \
  TSURI_TITLE_VISUAL_QA_PERSIST=1 \
    "$fixture_tools/title_exterior_visual_qa_persist.sh" >"$nested_wrapper_log" 2>&1 &
  nested_wrapper_pid=$!
  for _attempt in $(seq 1 200); do
    [[ -s "$nested_inner_pid_file" && -s "$nested_leaf_pid_file" ]] && break
    sleep 0.05
  done
  [[ -s "$nested_inner_pid_file" && -s "$nested_leaf_pid_file" ]] || {
    echo "nested supervisor topology did not start on iteration $nested_iteration" >&2
    exit 1
  }
  nested_inner_pid="$(<"$nested_inner_pid_file")"
  nested_leaf_pid="$(<"$nested_leaf_pid_file")"
  kill -TERM "$nested_wrapper_pid"
  nested_status=0
  wait "$nested_wrapper_pid" || nested_status=$?
  set -e
  [[ "$nested_status" != "0" ]] || { echo "nested TERM fixture unexpectedly succeeded" >&2; exit 1; }
  for nested_pid in "$nested_wrapper_pid" "$nested_inner_pid" "$nested_leaf_pid"; do
    if [[ "$nested_pid" =~ ^[0-9]+$ ]] && kill -0 "$nested_pid" 2>/dev/null; then
      echo "nested TERM fixture left PID alive: $nested_pid" >&2
      exit 1
    fi
  done
  [[ ! -e "$nested_delayed_marker" ]] || { echo "nested TERM fixture left delayed publish marker" >&2; exit 1; }
  # Wait beyond the wrapper's 6s cleanup window: a detached inner session must
  # not publish after the outer rollback has completed.
  sleep 0.5
  [[ ! -e "$nested_delayed_marker" ]] || { echo "nested TERM fixture delayed publish after cleanup window" >&2; exit 1; }
  # The inner runner log is a fixture-owned diagnostic, not a production
  # target. Remove it only after all three PIDs are dead, then require both
  # fixture-owned log roots to be empty.
  if [[ -e "$nested_inner_log" ]]; then
    unlink "$nested_inner_log"
  fi
  [[ -z "$(find "$nested_log_dir" -mindepth 1 -maxdepth 1 -print -quit)" ]] || {
    echo "nested TERM fixture left managed child-log residue" >&2
    exit 1
  }
  [[ -z "$(find "$nested_transaction_parent" -mindepth 1 -maxdepth 1 -print -quit)" ]] || {
    echo "nested TERM fixture left transaction residue" >&2
    exit 1
  }
  for target in "${tracked_paths[@]}"; do
    shasum -a 256 "$target"
  done >"$hashes_after"
  cmp -s "$hashes_before" "$hashes_after"
  [[ ! -e "$TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR" && ! -e "${TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR}.owner_token" ]] || {
    echo "nested TERM fixture left evidence lock residue" >&2
    exit 1
  }
done

mkdir -p "$parallel_lock_root_a" "$parallel_lock_root_b"
for parallel_root in "$parallel_root_a" "$parallel_root_b"; do
  mkdir -p "$parallel_root/logs" "$parallel_root/docs/qa/evidence/title"
  cp -R "$fixture_tools" "$parallel_root/tools"
  cp "$fixture_evidence"/* "$parallel_root/docs/qa/evidence/title/"
done
parallel_log_record_a="$parallel_root_a/logs/record"
parallel_log_record_b="$parallel_root_b/logs/record"
set +e
TSURI_PERSIST_CONTRACT_MODE=success \
TSURI_PERSIST_CONTRACT_EVIDENCE="$parallel_root_a/docs/qa/evidence/title" \
TSURI_PERSIST_CONTRACT_SAME_STATE_MARKER="$parallel_root_a/same_state.marker" \
TSURI_PERSIST_CONTRACT_LIVE_MARKER="$parallel_root_a/live.marker" \
TSURI_PERSIST_CONTRACT_PRODUCT_MARKER="$parallel_root_a/product.marker" \
TSURI_PERSIST_CONTRACT_PROCESSOR_MARKER="$parallel_root_a/processor.marker" \
TSURI_PERSIST_CONTRACT_REENTRY_MARKER="$parallel_root_a/reentry.marker" \
TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR="$parallel_lock_root_a/tsuri_title_exterior_evidence_publish.lock" \
TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_TRACE="$parallel_root_a/lock.trace" \
TSURI_TITLE_EXTERIOR_CHILD_LOG_DIR="$parallel_root_a/logs" \
TSURI_TITLE_EXTERIOR_CHILD_LOG_RECORD="$parallel_log_record_a" \
  "$parallel_root_a/tools/title_exterior_visual_qa_persist.sh" >"$parallel_root_a/wrapper.log" 2>&1 &
parallel_persist_a=$!
TSURI_PERSIST_CONTRACT_MODE=success \
TSURI_PERSIST_CONTRACT_EVIDENCE="$parallel_root_b/docs/qa/evidence/title" \
TSURI_PERSIST_CONTRACT_SAME_STATE_MARKER="$parallel_root_b/same_state.marker" \
TSURI_PERSIST_CONTRACT_LIVE_MARKER="$parallel_root_b/live.marker" \
TSURI_PERSIST_CONTRACT_PRODUCT_MARKER="$parallel_root_b/product.marker" \
TSURI_PERSIST_CONTRACT_PROCESSOR_MARKER="$parallel_root_b/processor.marker" \
TSURI_PERSIST_CONTRACT_REENTRY_MARKER="$parallel_root_b/reentry.marker" \
TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR="$parallel_lock_root_b/tsuri_title_exterior_evidence_publish.lock" \
TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_TRACE="$parallel_root_b/lock.trace" \
TSURI_TITLE_EXTERIOR_CHILD_LOG_DIR="$parallel_root_b/logs" \
TSURI_TITLE_EXTERIOR_CHILD_LOG_RECORD="$parallel_log_record_b" \
  "$parallel_root_b/tools/title_exterior_visual_qa_persist.sh" >"$parallel_root_b/wrapper.log" 2>&1 &
parallel_persist_b=$!
parallel_status_a=0
parallel_status_b=0
wait "$parallel_persist_a" || parallel_status_a=$?
wait "$parallel_persist_b" || parallel_status_b=$?
set -e
[[ "$parallel_status_a" == "0" && "$parallel_status_b" == "0" ]] || {
  echo "parallel separate-lock persist fixture failed: $parallel_status_a/$parallel_status_b" >&2
  exit 1
}
for parallel_record in "$parallel_log_record_a" "$parallel_log_record_b"; do
  [[ "$(wc -l <"$parallel_record" | tr -d ' ')" == "5" ]] || {
    echo "parallel persist did not record five managed logs: $parallel_record" >&2
    exit 1
  }
  ! rg -q 'XXXXXX\.log$' "$parallel_record"
done
parallel_logs_all="$fixture_root/parallel_logs_all.txt"
cat "$parallel_log_record_a" "$parallel_log_record_b" >"$parallel_logs_all"
[[ "$(sort "$parallel_logs_all" | uniq -d | wc -l | tr -d ' ')" == "0" ]] || {
  echo "parallel persist reused a child log path" >&2
  exit 1
}
for parallel_lock_root in "$parallel_lock_root_a" "$parallel_lock_root_b"; do
  [[ ! -e "$parallel_lock_root/tsuri_title_exterior_evidence_publish.lock" && ! -e "$parallel_lock_root/tsuri_title_exterior_evidence_publish.lock.owner_token" ]] || {
    echo "parallel persist left separate lock residue" >&2
    exit 1
  }
done

# A live sibling process may have a matching PID/token pair, but it is not the
# inherited owner. The re-entry fast path must reject that spoof immediately.
/bin/sleep 30 &
spoof_owner_pid=$!
/usr/bin/shlock -p "$spoof_owner_pid" -f "$TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR"
printf 'spoof-token\n' >"${TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR}.owner_token"
if TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_HELD=1 \
  TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_PID="$spoof_owner_pid" \
  TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_TOKEN=spoof-token \
  bash -c 'source "$1"; lock_matches_owner' _ "$ROOT/tools/title_exterior_evidence_lock.sh"; then
  echo "lock owner spoof unexpectedly accepted" >&2
  exit 1
fi
kill -KILL "$spoof_owner_pid" 2>/dev/null || true
wait "$spoof_owner_pid" 2>/dev/null || true
spoof_owner_pid=""
unlink "$TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR"
unlink "${TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR}.owner_token"

echo "title_exterior_visual_qa_persist_contract: deterministic delegation, no live cp, failure hash preservation pass"
