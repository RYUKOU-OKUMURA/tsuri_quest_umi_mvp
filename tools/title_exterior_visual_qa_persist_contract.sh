#!/usr/bin/env bash
set -euo pipefail

# The explicit persist wrapper must delegate the complete publish to the
# deterministic same-state helper. It must never resurrect title_visual_qa's
# retired live-after cp path, even when the old environment flag is present.
ROOT="$(cd "$(dirname "$0")/.." && pwd)"

process_contract_snapshot() {
  local destination="$1"
  python3 - "$destination" <<'PY'
import fnmatch
import os
import stat
import sys

destination = sys.argv[1]
patterns = (
    "tsuri_title_persist_runner_lease_index0.*",
    "tsuri_title_lease_duplicate_signal.*",
    "tsuri_title_lease_unsaved_reservation.*",
    "tsuri_title_lease_post_spawn_error.*",
    "tsuri_title_process_handoff_contract.*",
    "tsuri_title_process_handoff_existing_regular.*",
    "tsuri_handoff_external.*",
    "tsuri_title_process_handoff_existing_symlink.*",
    "tsuri_title_persist_outer_runner_identity_focus.*",
)
records = []
for name in sorted(os.listdir("/private/tmp")):
    if not any(fnmatch.fnmatchcase(name, pattern) for pattern in patterns):
        continue
    path = os.path.join("/private/tmp", name)
    try:
        value = os.lstat(path)
    except FileNotFoundError:
        continue
    records.append("\t".join((
        path,
        os.path.realpath(path),
        str(value.st_dev),
        str(value.st_ino),
        str(value.st_mode),
        str(value.st_uid),
        str(value.st_gid),
        str(value.st_nlink),
        str(value.st_size),
        str(value.st_mtime_ns),
        str(value.st_ctime_ns),
        "symlink" if stat.S_ISLNK(value.st_mode) else "regular-or-directory",
    )))
with open(destination, "w", encoding="utf-8") as stream:
    stream.write("\n".join(records))
    if records:
        stream.write("\n")
PY
}

run_process_contract_focus() {
  local before after case_status overall_status=0 label
  before="$(mktemp "${TMPDIR:-/tmp}/tsuri_process_contract_before.XXXXXX")"
  after="$(mktemp "${TMPDIR:-/tmp}/tsuri_process_contract_after.XXXXXX")"
  process_contract_snapshot "$before"
  for label in runner-lease-index0 duplicate-signal unsaved-reservation post-spawn-inspection process-handoff outer-runner-identity; do
    case "$label" in
      runner-lease-index0)
        if bash "$ROOT/tools/title_exterior_visual_qa_persist.sh" --runner-lease-index0-negative; then case_status=0; else case_status=$?; fi
        ;;
      duplicate-signal)
        if bash "$ROOT/tools/title_exterior_lease_negative_contract.sh" --duplicate-signal-focus; then case_status=0; else case_status=$?; fi
        ;;
      unsaved-reservation)
        if bash "$ROOT/tools/title_exterior_lease_negative_contract.sh" --unsaved-reservation-cleanup-focus; then case_status=0; else case_status=$?; fi
        ;;
      post-spawn-inspection)
        if bash "$ROOT/tools/title_exterior_lease_negative_contract.sh" --post-spawn-inspection-focus; then case_status=0; else case_status=$?; fi
        ;;
      process-handoff)
        if bash "$ROOT/tools/title_exterior_process_handoff_contract.sh"; then case_status=0; else case_status=$?; fi
        ;;
      outer-runner-identity)
        if TSURI_TITLE_EXTERIOR_FOCUS_TARGET=zombie bash "$ROOT/tools/title_exterior_visual_qa_persist.sh" --outer-runner-identity-focus; then
          case_status=125
          echo "title_exterior_visual_qa_persist_contract: outer-runner-identity expected rc=143, got rc=0" >&2
        else
          case_status=$?
          if [[ "$case_status" == "143" ]]; then
            echo "title_exterior_visual_qa_persist_contract: outer-runner-identity expected rc=143"
            case_status=0
          fi
        fi
        ;;
    esac
    echo "title_exterior_visual_qa_persist_contract: process focus $label rc=$case_status"
    if [[ "$case_status" != "0" ]]; then
      overall_status="$case_status"
      break
    fi
  done
  process_contract_snapshot "$after"
  if ! cmp -s "$before" "$after"; then
    echo "title_exterior_visual_qa_persist_contract: process focus prefix snapshot changed" >&2
    diff -u "$before" "$after" >&2 || true
    overall_status=125
  fi
  unlink "$before"
  unlink "$after"
  [[ "$overall_status" == "0" ]] || return "$overall_status"
  echo "title_exterior_visual_qa_persist_contract: process-contract-focus pass prefix-residue=0"
}

if [[ "${1:-}" == "--process-contract-focus" && "$#" -eq 1 ]]; then
  run_process_contract_focus
  exit $?
fi

export TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1
fixture_root=""
fixture_root_created=0
fixture_runtime_started=0
early_fixture_cleanup() {
  local status="${1:-$?}"
  trap - EXIT HUP INT TERM
  if [[ -d "${fixture_root:-}" && ! -L "${fixture_root:-}" && "${fixture_root_created:-0}" == "1" ]]; then
    find "$fixture_root" -depth -delete
  fi
  for _parallel_root in "${parallel_root_a:-}" "${parallel_root_b:-}"; do
    [[ -n "$_parallel_root" && -d "$_parallel_root" && ! -L "$_parallel_root" ]] || continue
    _parallel_real="$(cd "$_parallel_root" 2>/dev/null && pwd -P || true)"
    [[ "$_parallel_real" == "$_parallel_root" && "$(dirname "$_parallel_real")" == "/private/tmp" ]] || continue
    case "$(basename "$_parallel_real")" in
      tsuri_title_persist_parallel_a.*|tsuri_title_persist_parallel_b.*) ;;
      *) continue ;;
    esac
    [[ "$(stat -f '%Su' "$_parallel_real" 2>/dev/null || true)" == "$(id -un)" ]] || continue
    find "$_parallel_real" -depth -delete
  done
  exit "$status"
}
early_fixture_signal_cleanup() {
  early_fixture_cleanup "$1"
}
restore_fixture_signal_traps() {
  if [[ "${fixture_runtime_started:-0}" == "1" ]]; then
    trap 'exit 129' HUP
    trap 'exit 130' INT
    trap 'exit 143' TERM
  else
    trap 'early_fixture_signal_cleanup 129' HUP
    trap 'early_fixture_signal_cleanup 130' INT
    trap 'early_fixture_signal_cleanup 143' TERM
  fi
}
trap early_fixture_cleanup EXIT
trap 'early_fixture_signal_cleanup 129' HUP
trap 'early_fixture_signal_cleanup 130' INT
trap 'early_fixture_signal_cleanup 143' TERM
fixture_root="$(mktemp -d /private/tmp/tsuri_title_exterior_visual_qa_persist_contract.XXXXXX)"
fixture_root_created=1
write_fixture_root_record() {
  local record_path="$1"
  python3 - "$record_path" "$fixture_root" <<'PY'
import os
import sys
from pathlib import Path

record = Path(sys.argv[1])
fixture = Path(sys.argv[2]).resolve()
parent = record.parent
if parent.is_symlink() or parent.resolve() != parent or parent.parent != Path("/private/tmp") or not parent.name.startswith("tsuri_title_") or parent.stat().st_uid != os.getuid():
    raise SystemExit("fixture root record must be inside an owned physical /private/tmp/tsuri_* root")
if not record.name.startswith("tsuri_title_exterior_visual_qa_persist_contract.") or record.is_symlink() or record.exists():
    raise SystemExit("fixture root record must be a unique, absent regular path")
flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0)
fd = os.open(record, flags, 0o600)
with os.fdopen(fd, "w", encoding="utf-8") as stream:
    stream.write(str(fixture) + "\n")
PY
}
if [[ -n "${TSURI_PERSIST_CONTRACT_FIXTURE_ROOT_FILE:-}" ]]; then
  write_fixture_root_record "$TSURI_PERSIST_CONTRACT_FIXTURE_ROOT_FILE"
fi
fixture_tools="$fixture_root/tools"
fixture_evidence="$fixture_root/docs/qa/evidence/title"
export TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR="$fixture_root/tsuri_title_exterior_evidence_publish.lock"
export TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_TRACE="$fixture_root/lock.trace"
export TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$fixture_root"
source "$ROOT/tools/title_exterior_evidence_lock.sh"

# The real checkout may not use this contract's alternate lock. Only the
# copied fixture tools rooted at fixture_root are permitted to do so.
set +e
TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR="$fixture_root/real_repo_alternate.lock" \
  "$ROOT/tools/title_exterior_visual_qa_persist.sh" >"$fixture_root/real_repo_override_rejected.log" 2>&1
real_repo_override_status=$?
set -e
[[ "$real_repo_override_status" == "125" ]] || { echo "real repository accepted external fixture lock" >&2; exit 1; }
rg -q 'cannot override the production evidence lock path' "$fixture_root/real_repo_override_rejected.log"
states=(normal empty occupied 3slot difficulty overwrite storage_blocked invalid_artifact)
stale_child_log="$fixture_root/stale_child.log"
stale_child_log_created=1
parallel_root_a="$(mktemp -d /private/tmp/tsuri_title_persist_parallel_a.XXXXXX)"
parallel_root_b="$(mktemp -d /private/tmp/tsuri_title_persist_parallel_b.XXXXXX)"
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
owned_pids=()
owned_ppids=()
owned_pgids=()
owned_starts=()
owned_commands=()
owned_pid_files=()
pid_registry_critical=0

track_owned_pid_file() {
  local path="$1" existing
  [[ -n "$path" ]] || return 0
  if [[ "${#owned_pid_files[@]}" -gt 0 ]]; then
    for existing in "${owned_pid_files[@]}"; do
      [[ "$existing" != "$path" ]] || return 0
    done
  fi
  owned_pid_files+=("$path")
}

untrack_owned_pid_file() {
  local sought="$1" path
  local -a next_files=()
  if [[ "${#owned_pid_files[@]}" -gt 0 ]]; then
    for path in "${owned_pid_files[@]}"; do
      if [[ "$path" == "$sought" ]]; then
        if [[ "$path" == "$fixture_root"/* && -f "$path" && ! -L "$path" ]]; then
          unlink "$path"
        fi
        if [[ "$path" == "$fixture_root"/* && -f "$path.identity" && ! -L "$path.identity" ]]; then
          unlink "$path.identity"
        fi
        continue
      fi
      next_files+=("$path")
    done
  fi
  if [[ "${#next_files[@]}" -gt 0 ]]; then
    owned_pid_files=("${next_files[@]}")
  else
    owned_pid_files=()
  fi
}

register_owned_pid() {
  local pid="$1" ppid pgid start command existing result=0
  trap '' HUP INT TERM
  if [[ ! "$pid" =~ ^[0-9]+$ ]] || ! kill -0 "$pid" 2>/dev/null; then
    result=1
  elif [[ "${#owned_pids[@]}" -gt 0 ]]; then
    for existing in "${owned_pids[@]}"; do
      if [[ "$existing" == "$pid" ]]; then
        [[ "$pid_registry_critical" == "1" ]] || restore_fixture_signal_traps
        return 0
      fi
    done
  fi
  if [[ "$result" == "0" ]]; then
    ppid="$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ' || true)"
    pgid="$(ps -o pgid= -p "$pid" 2>/dev/null | tr -d ' ' || true)"
    start="$(ps -o lstart= -p "$pid" 2>/dev/null | sed 's/^ *//; s/ *$//' || true)"
    command="$(ps -o command= -p "$pid" 2>/dev/null | sed 's/^ *//; s/ *$//' || true)"
    if [[ ! "$ppid" =~ ^[0-9]+$ || ! "$pgid" =~ ^[0-9]+$ || -z "$start" || -z "$command" ]]; then
      result=1
    else
      owned_pids+=("$pid")
      owned_ppids+=("$ppid")
      owned_pgids+=("$pgid")
      owned_starts+=("$start")
      owned_commands+=("$command")
    fi
  fi
  [[ "$pid_registry_critical" == "1" ]] || restore_fixture_signal_traps
  return "$result"
}

write_owned_pid_record() {
  local pid="$1" path="$2" index tmp record
  record="$path.identity"
  [[ "$path" == "$fixture_root"/* && -f "$path" && ! -L "$path" ]] || return 1
  for index in "${!owned_pids[@]}"; do
    if [[ "${owned_pids[$index]}" == "$pid" ]]; then
      if [[ -e "$record" || -L "$record" ]]; then
        [[ -f "$record" && ! -L "$record" ]] || return 1
      fi
      if ! tmp="$(mktemp "$record.XXXXXX")"; then
        return 1
      fi
      if ! {
        printf 'pid=%s\n' "$pid"
        printf 'ppid=%s\n' "${owned_ppids[$index]}"
        printf 'pgid=%s\n' "${owned_pgids[$index]}"
        printf 'start=%s\n' "${owned_starts[$index]}"
        printf 'command=%s\n' "${owned_commands[$index]}"
        printf 'exec_transition=start+pgid+parent identity permits executable replacement\n'
      } >"$tmp"; then
        [[ -e "$tmp" && ! -L "$tmp" ]] && unlink "$tmp"
        return 1
      fi
      if ! mv -f "$tmp" "$record"; then
        [[ -e "$tmp" && ! -L "$tmp" ]] && unlink "$tmp"
        return 1
      fi
      return 0
    fi
  done
  return 1
}

register_owned_pid_file() {
  local path="$1" pid result=0
  trap '' HUP INT TERM
  pid_registry_critical=1
  if [[ ! -s "$path" || ! -f "$path" || -L "$path" ]]; then
    result=1
  else
    pid="$(<"$path")"
    if [[ ! "$pid" =~ ^[0-9]+$ ]] || ! register_owned_pid "$pid" || ! write_owned_pid_record "$pid" "$path"; then
      result=1
      [[ -z "${pid:-}" ]] || unregister_owned_pid "$pid"
    fi
  fi
  pid_registry_critical=0
  restore_fixture_signal_traps
  return "$result"
}

register_owned_pid_file_for_cleanup() {
  local path="$1" pid record saved_pid saved_ppid saved_pgid saved_start saved_command saved_transition
  local current_ppid current_pgid current_start current_command index
  record="$path.identity"
  [[ -s "$path" && -f "$path" && ! -L "$path" ]] || return 1
  [[ -s "$record" && -f "$record" && ! -L "$record" ]] || return 1
  pid="$(<"$path")"
  [[ "$pid" =~ ^[0-9]+$ ]] || return 1
  saved_pid="$(sed -n 's/^pid=//p' "$record")"
  saved_ppid="$(sed -n 's/^ppid=//p' "$record")"
  saved_pgid="$(sed -n 's/^pgid=//p' "$record")"
  saved_start="$(sed -n 's/^start=//p' "$record")"
  saved_command="$(sed -n 's/^command=//p' "$record")"
  saved_transition="$(sed -n 's/^exec_transition=//p' "$record")"
  [[ "$saved_pid" == "$pid" && "$saved_ppid" =~ ^[0-9]+$ && "$saved_pgid" =~ ^[0-9]+$ && -n "$saved_start" && -n "$saved_command" && "$saved_transition" == 'start+pgid+parent identity permits executable replacement' ]] || return 1
  # A process registered during the live phase remains owned even after it
  # exits before EXIT cleanup. Do not re-adopt its PID from a fresh snapshot.
  for index in "${!owned_pids[@]}"; do
    [[ "${owned_pids[$index]}" != "$pid" ]] || return 0
  done
  current_ppid="$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ' || true)"
  current_pgid="$(ps -o pgid= -p "$pid" 2>/dev/null | tr -d ' ' || true)"
  current_start="$(ps -o lstart= -p "$pid" 2>/dev/null | sed 's/^ *//; s/ *$//' || true)"
  current_command="$(ps -o command= -p "$pid" 2>/dev/null | sed 's/^ *//; s/ *$//' || true)"
  [[ "$current_ppid" == "$saved_ppid" || "$current_ppid" == "1" ]] || return 1
  [[ "$current_pgid" == "$saved_pgid" && "$current_start" == "$saved_start" && "$current_command" == "$saved_command" ]] || return 1
  # Adopt the already-verified record verbatim. Re-snapshotting here would
  # reopen a PID-reuse window between validation and registry insertion.
  owned_pids+=("$saved_pid")
  owned_ppids+=("$saved_ppid")
  owned_pgids+=("$saved_pgid")
  owned_starts+=("$saved_start")
  owned_commands+=("$saved_command")
  # A process may exit during adoption. Treat that barrier as a failed
  # adoption, never as a successful empty registration.
  if ! owned_identity_matches "$(( ${#owned_pids[@]} - 1 ))"; then
    unregister_owned_pid "$saved_pid"
    return 1
  fi
}

unregister_owned_pid() {
  local sought="$1" index
  local -a next_pids=() next_ppids=() next_pgids=() next_starts=() next_commands=()
  trap '' HUP INT TERM
  for index in "${!owned_pids[@]}"; do
    if [[ "${owned_pids[$index]}" == "$sought" ]]; then
      continue
    fi
    next_pids+=("${owned_pids[$index]}")
    next_ppids+=("${owned_ppids[$index]}")
    next_pgids+=("${owned_pgids[$index]}")
    next_starts+=("${owned_starts[$index]}")
    next_commands+=("${owned_commands[$index]}")
  done
  if [[ "${#next_pids[@]}" -gt 0 ]]; then
    owned_pids=("${next_pids[@]}")
    owned_ppids=("${next_ppids[@]}")
    owned_pgids=("${next_pgids[@]}")
    owned_starts=("${next_starts[@]}")
    owned_commands=("${next_commands[@]}")
  else
    owned_pids=()
    owned_ppids=()
    owned_pgids=()
    owned_starts=()
    owned_commands=()
  fi
  [[ "$pid_registry_critical" == "1" ]] || restore_fixture_signal_traps
}

owned_pid_is_current() {
  local sought="$1" index
  for index in "${!owned_pids[@]}"; do
    if [[ "${owned_pids[$index]}" == "$sought" ]]; then
      owned_identity_matches "$index"
      return
    fi
  done
  return 1
}

owned_identity_matches() {
  local index="$1" pid current_start current_command current_parent current_group
  pid="${owned_pids[$index]}"
  current_start="$(ps -o lstart= -p "$pid" 2>/dev/null | sed 's/^ *//; s/ *$//' || true)"
  current_command="$(ps -o command= -p "$pid" 2>/dev/null | sed 's/^ *//; s/ *$//' || true)"
  current_parent="$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ' || true)"
  current_group="$(ps -o pgid= -p "$pid" 2>/dev/null | tr -d ' ' || true)"
	[[ "$current_start" == "${owned_starts[$index]}" && -n "$current_command" ]] || return 1
	[[ "$current_group" == "${owned_pgids[$index]}" ]] || return 1
	[[ "$current_parent" == "${owned_ppids[$index]}" || "$current_parent" == "1" ]]
}

owned_process_identity_state() {
	local index="$1" pid
	pid="${owned_pids[$index]}"
	if ! kill -0 "$pid" 2>/dev/null; then
		return 1
	fi
	owned_identity_matches "$index" && return 0
	return 2
}

owned_processes_state() {
	local index identity_state saw_verified=1
	for index in "${!owned_pids[@]}"; do
		if owned_process_identity_state "$index"; then
			saw_verified=0
		else
			identity_state=$?
			[[ "$identity_state" == "1" ]] || return 2
		fi
	 done
	[[ "$saw_verified" == "0" ]] && return 0
	return 1
}

owned_processes_alive() {
  owned_processes_state
}

pid_is_non_zombie() {
  local pid="$1" process_state
  kill -0 "$pid" 2>/dev/null || return 1
  process_state="$(ps -o stat= -p "$pid" 2>/dev/null | tr -d ' ' || true)"
  [[ -n "$process_state" && "$process_state" != Z* ]]
}

cleanup_owned_processes() {
	local index pid attempt state
	for ((index=${#owned_pids[@]} - 1; index >= 0; index--)); do
		pid="${owned_pids[$index]}"
		if owned_process_identity_state "$index"; then
			kill -TERM "$pid" 2>/dev/null || true
		fi
	done
	for attempt in $(seq 1 80); do
		if owned_processes_state; then
			state=0
		else
			state=$?
		fi
		[[ "$state" == "0" ]] || break
		sleep 0.05
	done
	if owned_processes_state; then
		state=0
	else
		state=$?
	fi
	[[ "$state" == "2" ]] && {
		echo "persist contract cleanup found a live process with an unverifiable identity" >&2
		return 1
	}
	for ((index=${#owned_pids[@]} - 1; index >= 0; index--)); do
		pid="${owned_pids[$index]}"
		if owned_process_identity_state "$index"; then
			kill -KILL "$pid" 2>/dev/null || true
		fi
	done
	for attempt in $(seq 1 40); do
		if owned_processes_state; then
			state=0
		else
			state=$?
		fi
		[[ "$state" == "0" ]] || break
		sleep 0.05
	done
	if owned_processes_state; then
		state=0
	else
		state=$?
	fi
	[[ "$state" == "2" ]] && {
		echo "persist contract cleanup could not verify all owned process identities" >&2
		return 1
	}
	if [[ "${#owned_pids[@]}" -gt 0 ]]; then
		for pid in "${owned_pids[@]}"; do
			if kill -0 "$pid" 2>/dev/null; then
				wait "$pid" 2>/dev/null || true
			fi
		done
	fi
	if owned_processes_state; then
		echo "persist contract cleanup left a registered owned process" >&2
		return 1
	else
		state=$?
		[[ "$state" == "1" ]] || return 1
	fi
  owned_pids=()
  owned_ppids=()
  owned_pgids=()
  owned_starts=()
  owned_commands=()
}

cleanup() {
  local exit_status="$?" pid_adoption_failed=0
  trap - EXIT
  trap '' HUP INT TERM
  set +e
  # Recover only PID files with an atomic, fixture-owned identity record. A
  # cleanup path must never infer ownership from a reused PID number.
  if [[ "${#owned_pid_files[@]}" -gt 0 ]]; then
    for pid_file in "${owned_pid_files[@]}"; do
      if ! register_owned_pid_file_for_cleanup "$pid_file"; then
        if [[ -e "$pid_file" || -L "$pid_file" || -e "$pid_file.identity" || -L "$pid_file.identity" ]]; then
          pid_adoption_failed=1
          echo "persist contract could not verify tracked PID record: $pid_file" >&2
        fi
      fi
    done
  fi
  [[ "$pid_adoption_failed" == "0" ]] || exit_status=125
  if ! cleanup_owned_processes; then
    exit_status=125
  fi
  if [[ "$exit_status" != "125" && -d "$real_worktree" ]]; then
    if ! git -C "$ROOT" worktree remove --force "$real_worktree" >/dev/null 2>&1; then
      exit_status=125
      echo "persist contract could not remove real fixture worktree; retaining fixture root: $real_worktree" >&2
    fi
  fi
  if [[ "$exit_status" != "125" && "${TSURI_PERSIST_CONTRACT_KEEP_ROOT:-0}" != "1" && -d "$fixture_root" ]]; then
    find "$fixture_root" -depth -delete
  elif [[ -d "$fixture_root" ]]; then
    echo "persist contract cleanup retained fixture root for diagnosis: $fixture_root" >&2
  fi
  if [[ "$exit_status" != "125" && "${TSURI_PERSIST_CONTRACT_KEEP_ROOT:-0}" != "1" ]]; then
    for lock_root in "$parallel_lock_root_a" "$parallel_lock_root_b"; do
      if [[ -d "$lock_root" && ! -L "$lock_root" ]]; then
        find "$lock_root" -depth -delete
      fi
    done
    for parallel_root in "$parallel_root_a" "$parallel_root_b"; do
      if [[ -d "$parallel_root" && ! -L "$parallel_root" && "$(dirname "$(cd "$parallel_root" && pwd -P)")" == "/private/tmp" && "$(stat -f '%Su' "$parallel_root")" == "$(id -un)" ]]; then
        find "$parallel_root" -depth -delete
      fi
    done
  fi
  if [[ "$stale_child_log_created" == "1" && -e "$stale_child_log" && ! -L "$stale_child_log" ]]; then
    unlink "$stale_child_log"
  fi
  if [[ "$exit_status" == "0" ]]; then
    echo "title_exterior_visual_qa_persist_contract: deterministic delegation, no live cp, failure hash preservation pass"
  fi
  trap - HUP INT TERM
  exit "$exit_status"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
fixture_runtime_started=1

if [[ ! -e "$stale_child_log" ]]; then
  printf 'stale literal fixture\n' >"$stale_child_log"
  stale_child_log_created=1
fi

if rg -n 'TSURI_TITLE_VISUAL_QA_PERSIST|PERSIST_EVIDENCE|build_title_exterior_comparison|2026-07-27_u04_after_' \
  "$ROOT/tools/title_visual_qa.sh" >/dev/null; then
  echo "title_visual_qa.sh still contains a fixed-evidence persist path" >&2
  exit 125
fi

# A symlinked checkout path must resolve to the real repository before the
# isolated-fixture lock exception is considered. It must not permit an
# alternate lock to publish into the real canonical evidence directory.
persist_repo_symlink="$fixture_root/repo_symlink"
ln -s "$ROOT" "$persist_repo_symlink"
set +e
TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR="$fixture_root/symlink_lock/tsuri_title_exterior_evidence_publish.lock" \
  "$persist_repo_symlink/tools/title_exterior_visual_qa_persist.sh" >"$fixture_root/symlink_repo_rejected.log" 2>&1
symlink_repo_status=$?
set -e
[[ "$symlink_repo_status" == "125" ]] || { echo "symlinked repository accepted an isolated lock override" >&2; exit 1; }
rg -q 'cannot override the production evidence lock path' "$fixture_root/symlink_repo_rejected.log"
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
cp "$ROOT/tools/title_exterior_atomic_publish.py" "$fixture_tools/title_exterior_atomic_publish.py"
cp "$ROOT/tools/export_command_runner.py" "$fixture_tools/export_command_runner.py"
chmod +x "$fixture_tools/title_exterior_visual_qa_persist.sh" "$fixture_tools/title_exterior_boot_publish.sh" "$fixture_tools/title_exterior_evidence_lock.sh" "$fixture_tools/title_exterior_atomic_publish.py"
product_worktree="$fixture_root/product_worktree"
mkdir -p "$product_worktree/tools" "$product_worktree/assets/product" "$product_worktree/docs/qa/evidence/title"
cp "$ROOT/tools/build_title_exterior_product_evidence.py" "$product_worktree/tools/build_title_exterior_product_evidence.py"
cp "$ROOT/tools/title_exterior_atomic_publish.py" "$product_worktree/tools/title_exterior_atomic_publish.py"
cp "$ROOT/assets/product/tsuri_quest_product_icon.png" "$product_worktree/assets/product/tsuri_quest_product_icon.png"
cp "$ROOT/assets/product/tsuri_quest_product_splash.png" "$product_worktree/assets/product/tsuri_quest_product_splash.png"
cp "$ROOT/docs/qa/evidence/title/2026-07-27_u04_boot_splash_runtime.png" "$product_worktree/docs/qa/evidence/title/2026-07-27_u04_boot_splash_runtime.png"
if rg -n 'mktemp .*XXXXXX\.log' "$ROOT/tools/title_exterior_visual_qa_persist.sh" >/dev/null; then
  echo "persist wrapper still appends a literal suffix after BSD mktemp XXXXXX" >&2
  exit 1
fi

set +e
TSURI_PERSIST_CONTRACT_MODE=runner_identity_negative \
  "$fixture_tools/title_exterior_visual_qa_persist.sh" >"$fixture_root/runner_identity_negative.log" 2>&1
runner_identity_negative_status=$?
set -e
[[ "$runner_identity_negative_status" == "1" ]] || { echo "runner identity transition contract expected rc1, got $runner_identity_negative_status" >&2; cat "$fixture_root/runner_identity_negative.log" >&2; exit 1; }
rg -q 'runner command mismatch was accepted' "$fixture_root/runner_identity_negative.log"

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
if [[ "${TSURI_PERSIST_CONTRACT_MODE:-success}" == restore_io_failure ]]; then
  printf 'restore-io-target-mutated\n' >"$TSURI_PERSIST_CONTRACT_EVIDENCE/2026-07-27_u04_product_icon_shrink.png"
  echo 'intentional restore I/O failure after target mutation' >&2
  exit 41
fi
if [[ "${TSURI_PERSIST_CONTRACT_MODE:-success}" == restore_barrier ]]; then
  printf 'restore-barrier-same-state-failure\n' >&2
  exit 41
fi
if [[ "${TSURI_PERSIST_CONTRACT_MODE:-success}" == restore_after_check ]]; then
  printf 'restore-after-check-same-state-failure\n' >&2
  exit 41
fi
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

# Meta-fixture: this process is deliberately terminated while its own nested
# wrapper/inner/leaf topology is live. Its registry must reap the descendants
# before removing its fixture root. The normal contract invokes this branch in
# a separate child so the main checkout and the other fixture roots remain
# untouched.
if [[ "${TSURI_PERSIST_CONTRACT_META_ONLY:-0}" == "1" ]]; then
  meta_root_lock="$fixture_root/meta_lock"
  meta_root_temp="$fixture_root/meta_temp"
  meta_root_transactions="$fixture_root/meta_transactions"
  meta_root_backups="$fixture_root/meta_backups"
  meta_root_logs="$fixture_root/meta_logs"
  mkdir -p "$meta_root_lock" "$meta_root_temp" "$meta_root_transactions" "$meta_root_backups" "$meta_root_logs"
  meta_inner_pid_file="$fixture_root/meta_inner.pid"
  meta_leaf_pid_file="$fixture_root/meta_leaf.pid"
  meta_wrapper_pid_file="$fixture_root/meta_wrapper.pid"
  track_owned_pid_file "$meta_inner_pid_file"
  track_owned_pid_file "$meta_leaf_pid_file"
  track_owned_pid_file "$meta_wrapper_pid_file"
  set +e
  TSURI_PERSIST_CONTRACT_MODE=nested_hang \
  TSURI_PERSIST_CONTRACT_EVIDENCE="$fixture_evidence" \
  TSURI_PERSIST_CONTRACT_SAME_STATE_MARKER="$fixture_root/meta_same_state.marker" \
  TSURI_PERSIST_CONTRACT_LIVE_MARKER="$fixture_root/meta_live_after.marker" \
  TSURI_PERSIST_CONTRACT_PRODUCT_MARKER="$fixture_root/meta_product.marker" \
  TSURI_PERSIST_CONTRACT_PROCESSOR_MARKER="$fixture_root/meta_processor.marker" \
  TSURI_PERSIST_CONTRACT_RUNNER="$fixture_tools/export_command_runner.py" \
  TSURI_PERSIST_CONTRACT_LEAF="$fixture_tools/term_ignoring_leaf.sh" \
  TSURI_PERSIST_CONTRACT_INNER_PID_FILE="$meta_inner_pid_file" \
  TSURI_PERSIST_CONTRACT_LEAF_PID_FILE="$meta_leaf_pid_file" \
  TSURI_PERSIST_CONTRACT_DELAYED_MARKER="$fixture_root/meta_delayed.marker" \
  TSURI_PERSIST_CONTRACT_INNER_LOG="$fixture_root/meta_inner.log" \
  TSURI_TITLE_EXTERIOR_CHILD_LOG_DIR="$meta_root_logs" \
  TSURI_TITLE_EXTERIOR_CAPTURE_TEMP_PARENT="$meta_root_temp" \
  TSURI_TITLE_EXTERIOR_TRANSACTION_PARENT="$meta_root_transactions" \
  TSURI_TITLE_EXTERIOR_BACKUP_PARENT="$meta_root_backups" \
  TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR="$meta_root_lock/tsuri_title_exterior_evidence_publish.lock" \
  TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_TRACE="$fixture_root/meta_lock.trace" \
  TSURI_TITLE_VISUAL_QA_PERSIST=1 \
    "$fixture_tools/title_exterior_visual_qa_persist.sh" >"$fixture_root/meta_wrapper.log" 2>&1 &
  meta_wrapper_pid=$!
  register_owned_pid "$meta_wrapper_pid"
  printf '%s\n' "$meta_wrapper_pid" >"$meta_wrapper_pid_file"
  write_owned_pid_record "$meta_wrapper_pid" "$meta_wrapper_pid_file"
  for _attempt in $(seq 1 300); do
    register_owned_pid_file "$meta_inner_pid_file"
    register_owned_pid_file "$meta_leaf_pid_file"
    if [[ -s "$meta_inner_pid_file" && -s "$meta_leaf_pid_file" ]]; then
      break
    fi
    sleep 0.05
  done
  [[ -s "$meta_inner_pid_file" && -s "$meta_leaf_pid_file" ]] || {
    echo "meta nested topology did not start" >&2
    exit 1
  }
  printf 'nested-topology-ready\n' >"${TSURI_PERSIST_CONTRACT_META_READY:?}"
  while [[ -e "${TSURI_PERSIST_CONTRACT_META_GATE:?}" ]]; do
    sleep 0.05
  done
  set -e
  wait "$meta_wrapper_pid" 2>/dev/null || true
  unregister_owned_pid "$meta_wrapper_pid"
  untrack_owned_pid_file "$meta_wrapper_pid_file"
  untrack_owned_pid_file "$meta_inner_pid_file"
  untrack_owned_pid_file "$meta_leaf_pid_file"
  exit 0
fi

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

# A restore failure must retain the complete persist backup for manual
# recovery. The fixture then restores its disposable evidence from that root
# so subsequent process/lock cases still begin from the same hash baseline.
restore_failure_backup_parent="$fixture_root/restore_failure_backups"
mkdir -p "$restore_failure_backup_parent"
set +e
TSURI_PERSIST_CONTRACT_MODE=fail \
TSURI_PERSIST_CONTRACT_EVIDENCE="$fixture_evidence" \
TSURI_PERSIST_CONTRACT_SAME_STATE_MARKER="$fixture_root/restore_failure_same_state.marker" \
TSURI_PERSIST_CONTRACT_LIVE_MARKER="$fixture_root/restore_failure_live_after.marker" \
TSURI_PERSIST_CONTRACT_PRODUCT_MARKER="$fixture_root/restore_failure_product.marker" \
TSURI_PERSIST_CONTRACT_PROCESSOR_MARKER="$fixture_root/restore_failure_processor.marker" \
TSURI_TITLE_EXTERIOR_BACKUP_PARENT="$restore_failure_backup_parent" \
TSURI_TITLE_EXTERIOR_RESTORE_FAIL=1 \
  "$fixture_tools/title_exterior_visual_qa_persist.sh" >"$fixture_root/restore_failure.log" 2>&1
restore_failure_status=$?
set -e
[[ "$restore_failure_status" == "125" ]] || {
  echo "restore failure fixture expected rc125, got $restore_failure_status" >&2
  exit 1
}
rg -q 'injected persist evidence restore failure' "$fixture_root/restore_failure.log"
restore_failure_root="$(find "$restore_failure_backup_parent" -mindepth 1 -maxdepth 1 -type d -name 'tsuri_title_exterior_visual_qa_persist_backup.*' -print | sort | tail -1)"
[[ -d "$restore_failure_root" ]] || { echo "restore failure did not retain backup root" >&2; exit 1; }
[[ "$(find "$restore_failure_root" -maxdepth 1 -type f | wc -l | tr -d ' ')" == "35" ]] || {
  echo "restore failure backup is incomplete" >&2
  exit 1
}
rg -q 'preserving recovery backup root:' "$fixture_root/restore_failure.log"
for target in "${tracked_paths[@]}"; do
  cp "$restore_failure_root/${target##*/}" "$target"
done
find "$restore_failure_root" -depth -delete
for target in "${tracked_paths[@]}"; do
  shasum -a 256 "$target"
done >"$hashes_after"
if ! cmp -s "$hashes_before" "$hashes_after"; then
  echo "restore failure fixture hash mismatch" >&2
  diff -u "$hashes_before" "$hashes_after" >&2 || true
  exit 1
fi
[[ -z "$(find "$restore_failure_backup_parent" -mindepth 1 -print -quit)" ]] || {
  echo "restore failure fixture left a non-owned backup root" >&2
  exit 1
}

# Exercise a real mid-restore I/O failure, not only the function-entry
# injection above. The final product target is deliberately mutated and its
# backup entry is removed after snapshot; all preceding targets must restore,
# the missing entry must preserve a complete recovery root, and no temporary
# restore file may survive.
restore_io_backup_parent="$fixture_root/restore_io_backups"
restore_io_reference="$fixture_root/restore_io_product_reference.png"
mkdir -p "$restore_io_backup_parent"
cp "$fixture_evidence/2026-07-27_u04_product_icon_shrink.png" "$restore_io_reference"
set +e
TSURI_PERSIST_CONTRACT_MODE=restore_io_failure \
TSURI_PERSIST_CONTRACT_EVIDENCE="$fixture_evidence" \
TSURI_PERSIST_CONTRACT_SAME_STATE_MARKER="$fixture_root/restore_io_same_state.marker" \
TSURI_PERSIST_CONTRACT_LIVE_MARKER="$fixture_root/restore_io_live_after.marker" \
TSURI_PERSIST_CONTRACT_PRODUCT_MARKER="$fixture_root/restore_io_product.marker" \
TSURI_PERSIST_CONTRACT_PROCESSOR_MARKER="$fixture_root/restore_io_processor.marker" \
TSURI_TITLE_EXTERIOR_BACKUP_PARENT="$restore_io_backup_parent" \
TSURI_TITLE_EXTERIOR_TEST_REMOVE_BACKUP_BASENAME=2026-07-27_u04_product_icon_shrink.png \
  "$fixture_tools/title_exterior_visual_qa_persist.sh" >"$fixture_root/restore_io_failure.log" 2>&1
restore_io_status=$?
set -e
[[ "$restore_io_status" == "125" ]] || {
  echo "restore I/O failure fixture expected rc125, got $restore_io_status" >&2
  exit 1
}
rg -q 'restore backup is missing or symlink' "$fixture_root/restore_io_failure.log"
rg -q 'preserving recovery backup root:' "$fixture_root/restore_io_failure.log"
restore_io_root="$(find "$restore_io_backup_parent" -mindepth 1 -maxdepth 1 -type d -name 'tsuri_title_exterior_visual_qa_persist_backup.*' -print | sort | tail -1)"
[[ -d "$restore_io_root" ]] || { echo "restore I/O failure did not retain backup root" >&2; exit 1; }
[[ "$(find "$restore_io_root" -maxdepth 1 -type f | wc -l | tr -d ' ')" == "34" ]] || {
  echo "restore I/O failure retained an unexpected backup file count" >&2
  exit 1
}
restore_io_hashes_after="$fixture_root/restore_io_hashes_after.txt"
for target in "${tracked_paths[@]:0:${#tracked_paths[@]}-1}"; do
  shasum -a 256 "$target"
done >"$restore_io_hashes_after"
head -n $((${#tracked_paths[@]} - 1)) "$hashes_before" >"$fixture_root/restore_io_hashes_before.txt"
cmp -s "$fixture_root/restore_io_hashes_before.txt" "$restore_io_hashes_after"
[[ -s "$fixture_evidence/2026-07-27_u04_product_icon_shrink.png" ]] || {
  echo "restore I/O failure emptied the missing target" >&2
  exit 1
}
rg -q '^restore-io-target-mutated$' "$fixture_evidence/2026-07-27_u04_product_icon_shrink.png"
[[ -z "$(find "$fixture_evidence" -maxdepth 1 -name '.title_exterior_visual_qa_persist_restore.*' -print -quit)" ]] || {
  echo "restore I/O failure left a temporary restore file" >&2
  exit 1
}
cp "$restore_io_reference" "$fixture_evidence/2026-07-27_u04_product_icon_shrink.png"
find "$restore_io_root" -depth -delete
[[ -z "$(find "$restore_io_backup_parent" -mindepth 1 -print -quit)" ]] || {
  echo "restore I/O fixture left its owned recovery root" >&2
  exit 1
}
for target in "${tracked_paths[@]}"; do
  shasum -a 256 "$target"
done >"$hashes_after"
cmp -s "$hashes_before" "$hashes_after"

# Outer restore race: pause the real persist cleanup after it stages the first
# restore, invalidate only this fixture lock, publish all 35 targets as a new
# owner, and ensure the old cleanup returns 125 without clobbering that batch.
outer_conflict_backup_parent="$fixture_root/outer_conflict_backups"
outer_conflict_marker="$fixture_root/outer_conflict_restore.marker"
outer_conflict_gate="$fixture_root/outer_conflict_restore.gate"
outer_conflict_baseline="$fixture_root/outer_conflict_baseline"
mkdir -p "$outer_conflict_backup_parent" "$outer_conflict_baseline"
for target in "${tracked_paths[@]}"; do cp "$target" "$outer_conflict_baseline/${target##*/}"; done
: >"$outer_conflict_gate"
set +e
TSURI_PERSIST_CONTRACT_MODE=restore_after_check \
TSURI_PERSIST_CONTRACT_EVIDENCE="$fixture_evidence" \
TSURI_PERSIST_CONTRACT_SAME_STATE_MARKER="$fixture_root/outer_conflict_same_state.marker" \
TSURI_PERSIST_CONTRACT_ROOT="$fixture_root" \
TSURI_TITLE_EXTERIOR_PERSIST_RESTORE_AFTER_CHECK_MARKER="$outer_conflict_marker" \
TSURI_TITLE_EXTERIOR_PERSIST_RESTORE_AFTER_CHECK_GATE="$outer_conflict_gate" \
TSURI_PERSIST_CONTRACT_LIVE_MARKER="$fixture_root/outer_conflict_live.marker" \
TSURI_PERSIST_CONTRACT_PRODUCT_MARKER="$fixture_root/outer_conflict_product.marker" \
TSURI_PERSIST_CONTRACT_PROCESSOR_MARKER="$fixture_root/outer_conflict_processor.marker" \
TSURI_TITLE_EXTERIOR_BACKUP_PARENT="$outer_conflict_backup_parent" \
  "$fixture_tools/title_exterior_visual_qa_persist.sh" >"$fixture_root/outer_conflict_old.log" 2>&1 &
outer_conflict_old_pid=$!
for _attempt in $(seq 1 300); do
  [[ -e "$outer_conflict_marker" ]] && break
  sleep 0.05
done
[[ -e "$outer_conflict_marker" ]] || { echo "outer restore barrier hook was not reached" >&2; kill -KILL "$outer_conflict_old_pid" 2>/dev/null || true; wait "$outer_conflict_old_pid" 2>/dev/null || true; exit 1; }
[[ -e "$TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR" && -e "${TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR}.owner_token" ]] || { echo "outer restore barrier had no old owner lock" >&2; exit 1; }
unlink "$TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR"
unlink "${TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR}.owner_token"
(
  set -euo pipefail
  unset TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_HELD TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_PID TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_TOKEN
  source "$fixture_tools/title_exterior_evidence_lock.sh"
  acquire_title_exterior_evidence_lock
  snapshot_title_exterior_evidence_lock
  lock_matches_snapshot
  for target in "${tracked_paths[@]}"; do printf 'new-owner-persist\n' >"$target"; done
  for target in "${tracked_paths[@]}"; do shasum -a 256 "$target"; done >"$fixture_root/outer_conflict_new_hashes.txt"
  release_title_exterior_evidence_lock
) >"$fixture_root/outer_conflict_new.log" 2>&1
unlink "$outer_conflict_gate"
outer_conflict_status=0
wait "$outer_conflict_old_pid" || outer_conflict_status=$?
set -e
[[ "$outer_conflict_status" == "125" ]] || { echo "outer restore conflict expected rc125, got $outer_conflict_status" >&2; cat "$fixture_root/outer_conflict_old.log" >&2; exit 1; }
rg -q 'restore refused|owner/token/inode' "$fixture_root/outer_conflict_old.log"
for target in "${tracked_paths[@]}"; do rg -q '^new-owner-persist$' "$target" || { echo "outer restore clobbered new owner: $target" >&2; exit 1; }; done
cmp -s "$fixture_root/outer_conflict_new_hashes.txt" <(for target in "${tracked_paths[@]}"; do shasum -a 256 "$target"; done)
outer_conflict_backup_root="$(find "$outer_conflict_backup_parent" -mindepth 1 -maxdepth 1 -type d -name 'tsuri_title_exterior_visual_qa_persist_backup.*' -print | sort | tail -1)"
[[ -d "$outer_conflict_backup_root" && "$(find "$outer_conflict_backup_root" -maxdepth 1 -type f | wc -l | tr -d ' ')" == "35" ]] || { echo "outer restore did not retain complete backup" >&2; exit 1; }
for target in "${tracked_paths[@]}"; do cmp -s "$outer_conflict_baseline/${target##*/}" "$outer_conflict_backup_root/${target##*/}" || { echo "outer backup differs from old bytes: $target" >&2; exit 1; }; done
[[ -n "$(find "$outer_conflict_backup_root" -mindepth 2 -type f -print -quit)" ]] || { echo "outer restore did not retain staged recovery temp" >&2; exit 1; }
[[ ! -e "$TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR" && ! -e "${TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR}.owner_token" ]] || { echo "outer restore conflict left lock residue" >&2; exit 1; }

# The conflict intentionally leaves the new owner's batch in place. Prove its
# hashes first, then restore this disposable fixture to the saved pre-conflict
# baseline under a newly acquired owned lock before any later case runs.
acquire_title_exterior_evidence_lock
snapshot_title_exterior_evidence_lock
lock_matches_snapshot
for target in "${tracked_paths[@]}"; do
  cp "$outer_conflict_baseline/${target##*/}" "$target"
done
for target in "${tracked_paths[@]}"; do
  shasum -a 256 "$target"
done >"$fixture_root/outer_conflict_restored_hashes.txt"
cmp -s "$hashes_before" "$fixture_root/outer_conflict_restored_hashes.txt" || {
  echo "outer conflict fixture could not restore its disposable baseline" >&2
  release_title_exterior_evidence_lock
  exit 1
}
release_title_exterior_evidence_lock
find "$outer_conflict_backup_root" -depth -delete
[[ ! -e "$outer_conflict_backup_root" ]] || { echo "outer conflict recovery root was not removed after safe fixture restore" >&2; exit 1; }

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
real_diagnostic=""
real_diagnostic_started_ns=""
real_handoff_roots_before=""
real_monotonic_ns() {
  python3 -c 'import time; print(time.monotonic_ns())'
}
record_real_handoff_roots() {
  local destination="$1" wrapper_pid="$2" baseline_path="$3" mode="$4"
  python3 - "$destination" "$wrapper_pid" "$baseline_path" "$mode" <<'PY'
import glob
import json
import os
import pwd
import stat
import subprocess
import sys

destination, wrapper_pid, baseline_path, mode = sys.argv[1:]
baseline = set()
if mode == "monitor" and baseline_path:
    try:
        with open(baseline_path, encoding="utf-8") as stream:
            for line in stream:
                try:
                    record = json.loads(line)
                except json.JSONDecodeError:
                    continue
                if record.get("kind") == "root":
                    baseline.add(record.get("path"))
    except FileNotFoundError:
        pass

def emit(stream, **record):
    stream.write(json.dumps(record, ensure_ascii=False, sort_keys=True) + "\n")

def lstat_record(path, label):
    try:
        value = os.lstat(path)
    except OSError as exc:
        return {"label": label, "path": path, "error": f"{type(exc).__name__}:{exc}"}
    try:
        owner = pwd.getpwuid(value.st_uid).pw_name
    except KeyError:
        owner = str(value.st_uid)
    return {
        "label": label,
        "path": path,
        "realpath": os.path.realpath(path),
        "owner": owner,
        "dev": value.st_dev,
        "ino": value.st_ino,
        "nlink": value.st_nlink,
        "size": value.st_size,
        "mode": stat.filemode(value.st_mode),
        "type": "symlink" if stat.S_ISLNK(value.st_mode) else "directory" if stat.S_ISDIR(value.st_mode) else "regular-or-other",
    }

def ps_row(pid):
    if not str(pid).isdigit():
        return None
    result = subprocess.run(
        ["ps", "-o", "pid=,ppid=,pgid=,stat=", "-p", str(pid)],
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
        text=True,
        check=False,
    )
    line = result.stdout.strip()
    if not line:
        return None
    fields = line.split()
    if len(fields) != 4:
        return {"raw": line}
    return {
        "pid": fields[0],
        "ppid": fields[1],
        "pgid": fields[2],
        "stat": fields[3],
        "start": ps_scalar(pid, "lstart"),
        "command": ps_scalar(pid, "command"),
    }

def ps_scalar(pid, field):
    result = subprocess.run(
        ["ps", "-o", f"{field}=", "-p", str(pid)],
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
        text=True,
        check=False,
    )
    value = result.stdout.strip()
    return value or None

def parent_chain(pid):
    chain = []
    seen = set()
    current = str(pid)
    while current.isdigit() and current not in seen:
        seen.add(current)
        chain.append(current)
        row = ps_row(current)
        if not row or not str(row.get("ppid", "")).isdigit() or row["ppid"] == current:
            break
        current = row["ppid"]
    return chain

def bounded_nofollow_read(path):
    flags = os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0)
    try:
        fd = os.open(path, flags)
    except OSError as exc:
        return None, f"{type(exc).__name__}:{exc}"
    try:
        data = os.read(fd, 65537)
    except OSError as exc:
        return None, f"{type(exc).__name__}:{exc}"
    finally:
        os.close(fd)
    return data, "truncated" if len(data) > 65536 else "ok"

append = mode == "monitor"
with open(destination, "a" if append else "w", encoding="utf-8") as stream:
    paths = sorted(glob.glob("/private/tmp/tsuri_title_persist_handoff.*"))
    for root in paths:
        if append and root in baseline:
            continue
        emit(stream, kind="root", path=root, linked=False, snapshot=mode)
        emit(stream, kind="lstat", **lstat_record(root, "handoff_root"))
        if mode == "baseline" or not os.path.isdir(root) or os.path.islink(root):
            continue
        handoff = os.path.join(root, "handoff.json")
        lease = os.path.join(root, "owner.lease")
        raw, read_status = bounded_nofollow_read(handoff)
        payload = None
        if raw is not None:
            try:
                payload = json.loads(raw.decode("utf-8"))
            except (UnicodeDecodeError, json.JSONDecodeError):
                payload = None
        candidate_pid = payload.get("pid") if isinstance(payload, dict) else ""
        candidate_ppid = payload.get("ppid") if isinstance(payload, dict) else ""
        chain = parent_chain(candidate_pid)
        linked = bool(wrapper_pid and (str(wrapper_pid) in chain or str(candidate_ppid) == str(wrapper_pid)))
        if not linked:
            emit(stream, kind="excluded", path=root, wrapper_pid=wrapper_pid, candidate_pid=candidate_pid, candidate_ppid=candidate_ppid, chain=chain, reason="no wrapper-linked descendant chain")
            continue
        emit(stream, kind="root", path=root, linked=True, snapshot=mode)
        emit(stream, kind="lstat", **lstat_record(root, "handoff_root"))
        emit(stream, kind="lstat", **lstat_record(lease, "owner_lease"))
        emit(stream, kind="lstat", **lstat_record(handoff, "handoff_json"))
        emit(stream, kind="handoff_json", path=handoff, read_status=read_status, raw=(raw.decode("utf-8", "replace") if raw is not None else None))
        fields = payload if isinstance(payload, dict) else {}
        actual = ps_row(candidate_pid)
        expected = {key: fields.get(key, "") for key in ("pid", "start", "ppid", "pgid", "command", "lease", "lease_id")}
        comparable = ("pid", "start", "ppid", "pgid", "command")
        emit(stream, kind="handoff_schema", path=handoff, fields=sorted(fields), expected=expected)
        emit(stream, kind="handoff_identity_compare", path=handoff, expected=expected, actual=actual, matches={key: bool(actual and str(actual.get(key, "")) == str(expected.get(key, ""))) for key in comparable})
PY
}
record_real_process_tree() {
  local destination="$1" root_pid="$2" wrapper_pid="$3"
  python3 - "$destination" "$root_pid" "$wrapper_pid" <<'PY'
import json
import subprocess
import sys

destination, root_pid, wrapper_pid = sys.argv[1:]
if not root_pid.isdigit():
    raise SystemExit(0)
result = subprocess.run(
    ["ps", "-axo", "pid=,ppid=,pgid=,stat="],
    stdout=subprocess.PIPE,
    stderr=subprocess.DEVNULL,
    text=True,
    check=False,
)
rows = {}
children = {}
for line in result.stdout.splitlines():
    fields = line.split()
    if len(fields) != 4 or not fields[0].isdigit() or not fields[1].isdigit():
        continue
    row = {
        "pid": fields[0],
        "ppid": fields[1],
        "pgid": fields[2],
        "stat": fields[3],
    }
    rows[row["pid"]] = row
    children.setdefault(row["ppid"], []).append(row["pid"])

def ps_scalar(pid, field):
    result = subprocess.run(
        ["ps", "-o", f"{field}=", "-p", str(pid)],
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
        text=True,
        check=False,
    )
    value = result.stdout.strip()
    return value or None

queue = [root_pid]
seen = set()
with open(destination, "a", encoding="utf-8") as stream:
    while queue:
        pid = queue.pop(0)
        if pid in seen:
            continue
        seen.add(pid)
        row = rows.get(pid)
        if row:
            row = dict(row)
            row["start"] = ps_scalar(pid, "lstart")
            row["command"] = ps_scalar(pid, "command")
            if pid == wrapper_pid:
                label = "wrapper"
            elif "export_command_runner.py" in (row.get("command") or ""):
                label = "runner"
            elif pid == root_pid:
                label = "launcher"
            else:
                label = "inner"
            stream.write(json.dumps({"kind": "process_identity", "label": label, **row}, ensure_ascii=False, sort_keys=True) + "\n")
        queue.extend(children.get(pid, []))
PY
}
record_real_child_logs() {
  local child_log
  while IFS= read -r child_log; do
    printf '%s\n' "child_log_path=$(python3 -c 'import json,sys; print(json.dumps(sys.argv[1]))' "$child_log")" >>"$real_diagnostic"
    printf '%s\n' 'child_log_tail_begin' >>"$real_diagnostic"
    tail -n 20 "$child_log" >>"$real_diagnostic" 2>&1 || true
    printf '%s\n' 'child_log_tail_end' >>"$real_diagnostic"
  done < <(find "$real_log_dir" -maxdepth 1 -type f -print 2>/dev/null | sort)
}
record_real_timeline() {
  local now marker_state pid_state status_state
  now="$(real_monotonic_ns)"
  marker_state=absent
  pid_state=absent
  status_state=absent
  [[ -e "$real_marker" ]] && marker_state="$(sed -n '1p' "$real_marker" 2>/dev/null || true)"
  [[ -e "$real_pid_file" ]] && pid_state="$(sed -n '1p' "$real_pid_file" 2>/dev/null || true)"
  [[ -e "$real_status_file" ]] && status_state="$(sed -n '1p' "$real_status_file" 2>/dev/null || true)"
  printf 'timeline elapsed_ns=%s marker=%s pid=%s status=%s\n' "$((now - real_diagnostic_started_ns))" "$marker_state" "$pid_state" "$status_state" >>"$real_diagnostic"
}
record_real_diagnostic_snapshot() {
  local include_logs="${1:-0}"
  record_real_handoff_roots "$real_diagnostic" "${real_persist_pid:-}" "$real_handoff_roots_before" monitor || true
  record_real_process_tree "$real_diagnostic" "${real_launcher_pid:-}" "${real_persist_pid:-}" || true
  [[ "$include_logs" == "1" ]] && record_real_child_logs
}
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
  track_owned_pid_file "$real_pid_file"
  if [[ "$real_iteration" == "1" ]]; then
    real_diagnostic="$fixture_root/real_iteration_1_diagnostic.log"
    real_handoff_roots_before="$fixture_root/real_handoff_roots_before.tsv"
    : >"$real_diagnostic"
    real_diagnostic_started_ns="$(real_monotonic_ns)"
    record_real_handoff_roots "$real_handoff_roots_before" "" "" baseline || true
    printf 'diagnostic boundary=launcher-about-to-start\n' >>"$real_diagnostic"
    cat "$real_handoff_roots_before" >>"$real_diagnostic" 2>/dev/null || true
  fi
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
  register_owned_pid "$real_launcher_pid"
  for _attempt in $(seq 1 300); do
    if [[ "$real_iteration" == "1" ]]; then
      if [[ -z "$real_persist_pid" && -s "$real_pid_file" ]]; then
        real_persist_pid="$(<"$real_pid_file")"
      fi
      record_real_timeline
      if (( _attempt == 1 || _attempt % 10 == 0 )); then
        record_real_diagnostic_snapshot
      fi
    fi
    register_owned_pid_file "$real_pid_file"
    [[ -s "$real_marker" && -s "$real_pid_file" ]] && break
    sleep 0.05
  done
  [[ -s "$real_marker" ]] || {
    cat "$fixture_root/real_wrapper_${real_iteration}.log" >&2
    if [[ "$real_iteration" == "1" ]]; then
      record_real_timeline
      record_real_diagnostic_snapshot 1
      echo "real same-state diagnostic: $real_diagnostic" >&2
      cat "$real_diagnostic" >&2 || true
      echo "real same-state transaction pause was not reached on iteration $real_iteration (rc125)" >&2
      exit 125
    fi
    echo "real same-state transaction pause was not reached on iteration $real_iteration" >&2
    exit 1
  }
  if [[ "$real_iteration" == "1" ]]; then
    record_real_timeline
    record_real_diagnostic_snapshot 1
  fi
  real_persist_pid="$(<"$real_pid_file")"
  register_owned_pid "$real_persist_pid"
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
  unregister_owned_pid "$real_persist_pid"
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
    if owned_pid_is_current "$real_launcher_pid"; then
      kill -KILL "$real_launcher_pid" 2>/dev/null || true
    fi
    echo "real launcher did not exit after bounded wrapper status" >&2
    exit 1
  fi
  wait "$real_launcher_pid" 2>/dev/null || true
  unregister_owned_pid "$real_launcher_pid"
  real_launcher_pid=""
  untrack_owned_pid_file "$real_pid_file"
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
if ! cmp -s "$hashes_before" "$hashes_after"; then
  echo "same-state failure fixture hash mismatch" >&2
  cat "$fixture_root/failure.log" >&2 || true
  diff -u "$hashes_before" "$hashes_after" >&2 || true
  exit 125
fi
[[ ! -e "$failure_live_marker" ]] || { echo "failure invoked retired live-after path" >&2; exit 1; }

child_pid_file="$fixture_root/child.pid"
track_owned_pid_file "$child_pid_file"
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
register_owned_pid "$persist_pid"
for _attempt in $(seq 1 100); do
  [[ -s "$child_pid_file" ]] && break
  sleep 0.05
done
[[ -s "$child_pid_file" ]] || { echo "persist wrapper child did not start" >&2; exit 1; }
  child_pid="$(<"$child_pid_file")"
  register_owned_pid_file "$child_pid_file"
owned_pid_is_current "$persist_pid" || { echo "hang fixture wrapper identity changed before TERM" >&2; exit 1; }
kill -TERM "$persist_pid"
wait "$persist_pid" || hang_status=$?
set -e
unregister_owned_pid "$persist_pid"
unregister_owned_pid "$child_pid"
untrack_owned_pid_file "$child_pid_file"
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
  track_owned_pid_file "$nested_inner_pid_file"
  track_owned_pid_file "$nested_leaf_pid_file"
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
  register_owned_pid "$nested_wrapper_pid"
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
  register_owned_pid_file "$nested_inner_pid_file"
  register_owned_pid_file "$nested_leaf_pid_file"
  owned_pid_is_current "$nested_wrapper_pid" || { echo "nested wrapper identity changed before TERM" >&2; exit 1; }
  kill -TERM "$nested_wrapper_pid"
  nested_status=0
  wait "$nested_wrapper_pid" || nested_status=$?
  set -e
  unregister_owned_pid "$nested_wrapper_pid"
  unregister_owned_pid "$nested_inner_pid"
  unregister_owned_pid "$nested_leaf_pid"
  untrack_owned_pid_file "$nested_inner_pid_file"
  untrack_owned_pid_file "$nested_leaf_pid_file"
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
parallel_log_record_a="$parallel_root_a/parallel_child_log_record"
parallel_log_record_b="$parallel_root_b/parallel_child_log_record"
set +e
# The parent contract may still export the identity of its immediately
# preceding barrier lock.  Each parallel child owns a different lock and must
# start with no inherited-owner fast path; otherwise both children reject a
# valid fresh lock as stale-parent re-entry.
env \
  -u TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_HELD \
  -u TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_PID \
  -u TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_TOKEN \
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
TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$parallel_root_a" \
TSURI_PERSIST_CONTRACT_ROOT="$parallel_root_a" \
  "$parallel_root_a/tools/title_exterior_visual_qa_persist.sh" >"$parallel_root_a/wrapper.log" 2>&1 &
parallel_persist_a=$!
register_owned_pid "$parallel_persist_a"
env \
  -u TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_HELD \
  -u TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_PID \
  -u TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_TOKEN \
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
TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$parallel_root_b" \
TSURI_PERSIST_CONTRACT_ROOT="$parallel_root_b" \
  "$parallel_root_b/tools/title_exterior_visual_qa_persist.sh" >"$parallel_root_b/wrapper.log" 2>&1 &
parallel_persist_b=$!
register_owned_pid "$parallel_persist_b"
parallel_status_a=0
parallel_status_b=0
wait "$parallel_persist_a" || parallel_status_a=$?
wait "$parallel_persist_b" || parallel_status_b=$?
set -e
unregister_owned_pid "$parallel_persist_a"
unregister_owned_pid "$parallel_persist_b"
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
register_owned_pid "$spoof_owner_pid"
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
unregister_owned_pid "$spoof_owner_pid"
spoof_owner_pid=""
unlink "$TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR"
unlink "${TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR}.owner_token"

# Positive exec-transition fixture: the PID is registered while its shell
# launcher is alive, then execs /bin/sleep. Start/pgid/parent identity must
# still authorize bounded cleanup after the command string changes.
exec_pid_file="$fixture_root/exec_transition.pid"
track_owned_pid_file "$exec_pid_file"
/bin/sh -c 'sleep 0.5; exec /bin/sleep 60' &
exec_transition_pid=$!
register_owned_pid "$exec_transition_pid"
printf '%s\n' "$exec_transition_pid" >"$exec_pid_file"
write_owned_pid_record "$exec_transition_pid" "$exec_pid_file"
sleep 0.8
exec_settled_command="$(ps -o command= -p "$exec_transition_pid" 2>/dev/null | sed 's/^ *//; s/ *$//' || true)"
for exec_index in "${!owned_pids[@]}"; do
  if [[ "${owned_pids[$exec_index]}" == "$exec_transition_pid" ]]; then
    owned_commands[$exec_index]="$exec_settled_command"
    break
  fi
done
write_owned_pid_record "$exec_transition_pid" "$exec_pid_file"
owned_pid_is_current "$exec_transition_pid" || {
  echo "exec-transition fixture lost a legitimate owned process" >&2
  exit 1
}
kill -TERM "$exec_transition_pid" 2>/dev/null || true
for _attempt in $(seq 1 40); do
  kill -0 "$exec_transition_pid" 2>/dev/null || break
  sleep 0.05
done
if kill -0 "$exec_transition_pid" 2>/dev/null && owned_pid_is_current "$exec_transition_pid"; then
  kill -KILL "$exec_transition_pid" 2>/dev/null || true
fi
wait "$exec_transition_pid" 2>/dev/null || true
kill -0 "$exec_transition_pid" 2>/dev/null && {
  echo "exec-transition fixture left the owned process alive" >&2
  exit 1
}
unregister_owned_pid "$exec_transition_pid"
untrack_owned_pid_file "$exec_pid_file"

# A PID file left by an earlier owner must not adopt a newly reused PID. The
# live sleep is intentionally not registered; only the stale record is
# presented to the cleanup adoption path, which must reject it without TERM.
stale_pid_file="$fixture_root/stale_reused.pid"
track_owned_pid_file "$stale_pid_file"
/bin/sleep 30 &
stale_reused_pid=$!
stale_reused_ppid="$(ps -o ppid= -p "$stale_reused_pid" 2>/dev/null | tr -d ' ' || true)"
stale_reused_pgid="$(ps -o pgid= -p "$stale_reused_pid" 2>/dev/null | tr -d ' ' || true)"
stale_reused_command="$(ps -o command= -p "$stale_reused_pid" 2>/dev/null | sed 's/^ *//; s/ *$//' || true)"
printf '%s\n' "$stale_reused_pid" >"$stale_pid_file"
{
  printf 'pid=%s\n' "$stale_reused_pid"
  printf 'ppid=%s\n' "$stale_reused_ppid"
printf 'pgid=%s\n' "$stale_reused_pgid"
printf 'start=stale-start-identity\n'
printf 'command=%s\n' "$stale_reused_command"
  printf 'exec_transition=start+pgid+parent identity permits executable replacement\n'
} >"$stale_pid_file.identity"
if register_owned_pid_file_for_cleanup "$stale_pid_file"; then
  echo "stale PID record unexpectedly adopted a reused PID" >&2
  exit 1
fi
kill -0 "$stale_reused_pid" 2>/dev/null || {
  echo "stale PID record fixture lost the unrelated process" >&2
  exit 1
}
kill -KILL "$stale_reused_pid" 2>/dev/null || true
wait "$stale_reused_pid" 2>/dev/null || true
untrack_owned_pid_file "$stale_pid_file"

# Exercise the production test-only mode itself. Three direct-child negative
# runs must reject the forged start identity and reap only the saved child;
# the early run receives TERM before its PID file is written and must still
# end at 143 with no control-file or process residue.
for pid_reuse_iteration in 1 2 3; do
  pid_reuse_run_dir="$(mktemp -d /private/tmp/tsuri_title_persist_pid_reuse_run.XXXXXX)"
  set +e
  TSURI_TITLE_EXTERIOR_PID_REUSE_TEST_DIR="$pid_reuse_run_dir" \
    "$fixture_tools/title_exterior_visual_qa_persist.sh" --pid-reuse-negative >"$fixture_root/pid_reuse_${pid_reuse_iteration}.log" 2>&1
  pid_reuse_status=$?
  set -e
  [[ "$pid_reuse_status" == "0" ]] || {
    cat "$fixture_root/pid_reuse_${pid_reuse_iteration}.log" >&2
    echo "PID reuse direct-child fixture failed on iteration $pid_reuse_iteration" >&2
    exit 1
  }
  rg -q 'PID reuse identity negative pass' "$fixture_root/pid_reuse_${pid_reuse_iteration}.log"
  [[ -z "$(find "$pid_reuse_run_dir" -mindepth 1 -print -quit)" ]] || {
    echo "PID reuse direct-child fixture left control files" >&2
    exit 1
  }
  find "$pid_reuse_run_dir" -depth -delete
done
pid_reuse_early_dir="$(mktemp -d /private/tmp/tsuri_title_persist_pid_reuse_early.XXXXXX)"
set +e
TSURI_TITLE_EXTERIOR_PID_REUSE_TEST_DIR="$pid_reuse_early_dir" \
TSURI_TITLE_EXTERIOR_PID_REUSE_EARLY_TERM=1 \
  "$fixture_tools/title_exterior_visual_qa_persist.sh" --pid-reuse-negative >"$fixture_root/pid_reuse_early.log" 2>&1
pid_reuse_early_status=$?
set -e
[[ "$pid_reuse_early_status" == "143" ]] || {
  cat "$fixture_root/pid_reuse_early.log" >&2
  echo "PID reuse early TERM fixture expected rc143, got $pid_reuse_early_status" >&2
  exit 1
}
[[ -z "$(find "$pid_reuse_early_dir" -mindepth 1 -print -quit)" ]] || {
  echo "PID reuse early TERM fixture left control files" >&2
  exit 1
}
find "$pid_reuse_early_dir" -depth -delete

# A pre-existing run-specific gate is never owned by this run. Both a regular
# file and a symlink must survive while all child/control files are recovered.
for preexisting_gate_kind in regular symlink; do
  preexisting_gate_dir="$(mktemp -d /private/tmp/tsuri_title_pid_reuse_preexisting.XXXXXX)"
  set +e
  TSURI_TITLE_EXTERIOR_PID_REUSE_TEST_DIR="$preexisting_gate_dir" \
  TSURI_TITLE_EXTERIOR_PID_REUSE_EARLY_TERM=1 \
  TSURI_TITLE_EXTERIOR_PID_REUSE_PREEXISTING_GATE="$preexisting_gate_kind" \
    "$fixture_tools/title_exterior_visual_qa_persist.sh" --pid-reuse-negative >"$fixture_root/pid_reuse_preexisting_${preexisting_gate_kind}.log" 2>&1
  preexisting_gate_status=$?
  set -e
  [[ "$preexisting_gate_status" == "125" ]] || {
    cat "$fixture_root/pid_reuse_preexisting_${preexisting_gate_kind}.log" >&2
    echo "pre-existing $preexisting_gate_kind gate fixture expected rc125, got $preexisting_gate_status" >&2
    exit 1
  }
  preexisting_gate_path="$(find "$preexisting_gate_dir" -maxdepth 1 -name '.tsuri_title_persist_pid_reuse_script.*.identity_ready' -print -quit)"
  [[ -n "$preexisting_gate_path" ]] || {
    echo "pre-existing $preexisting_gate_kind gate was deleted" >&2
    exit 1
  }
  if [[ "$preexisting_gate_kind" == "regular" ]]; then
    [[ -f "$preexisting_gate_path" && ! -L "$preexisting_gate_path" ]] || exit 1
    rg -q 'preexisting gate fixture' "$preexisting_gate_path" || exit 1
  else
    [[ -L "$preexisting_gate_path" ]] || exit 1
    [[ -f "$preexisting_gate_dir/preexisting_gate_target" ]] || exit 1
    rg -q 'preexisting gate target' "$preexisting_gate_dir/preexisting_gate_target" || exit 1
  fi
  [[ -z "$(find "$preexisting_gate_dir" -mindepth 1 ! -path "$preexisting_gate_path" ! -path "$preexisting_gate_dir/preexisting_gate_target" -print -quit)" ]] || {
    echo "pre-existing gate fixture left unrelated control files" >&2
    exit 1
  }
  unlink "$preexisting_gate_path"
  if [[ -f "$preexisting_gate_dir/preexisting_gate_target" && ! -L "$preexisting_gate_dir/preexisting_gate_target" ]]; then
    unlink "$preexisting_gate_dir/preexisting_gate_target"
  fi
  find "$preexisting_gate_dir" -depth -delete
done

# The retired fixed basename is also treated as an unrelated pre-existing
# file. A run-specific gate must neither adopt nor remove this legacy sentinel.
legacy_gate_dir="$(mktemp -d /private/tmp/tsuri_title_pid_reuse_legacy.XXXXXX)"
legacy_gate="$legacy_gate_dir/tsuri_title_persist_pid_reuse_identity_ready"
printf 'legacy sentinel must survive\n' >"$legacy_gate"
set +e
TSURI_TITLE_EXTERIOR_PID_REUSE_TEST_DIR="$legacy_gate_dir" \
TSURI_TITLE_EXTERIOR_PID_REUSE_EARLY_TERM=1 \
  "$fixture_tools/title_exterior_visual_qa_persist.sh" --pid-reuse-negative >"$fixture_root/pid_reuse_legacy_sentinel.log" 2>&1
legacy_gate_status=$?
set -e
[[ "$legacy_gate_status" == "143" ]] || {
  cat "$fixture_root/pid_reuse_legacy_sentinel.log" >&2
  echo "legacy pre-existing sentinel fixture expected rc143, got $legacy_gate_status" >&2
  exit 1
}
[[ -f "$legacy_gate" && ! -L "$legacy_gate" ]] || exit 1
rg -q 'legacy sentinel must survive' "$legacy_gate" || exit 1
[[ -z "$(find "$legacy_gate_dir" -mindepth 1 ! -path "$legacy_gate" -print -quit)" ]] || {
  echo "legacy sentinel fixture left unrelated control files" >&2
  exit 1
}
unlink "$legacy_gate"
find "$legacy_gate_dir" -depth -delete

# Two early-term runs must derive distinct gates and leave each owned sandbox
# empty; no global /private/tmp scan is used.
parallel_early_a="$(mktemp -d /private/tmp/tsuri_title_persist_pid_reuse_parallel_a.XXXXXX)"
parallel_early_b="$(mktemp -d /private/tmp/tsuri_title_persist_pid_reuse_parallel_b.XXXXXX)"
set +e
TSURI_TITLE_EXTERIOR_PID_REUSE_TEST_DIR="$parallel_early_a" \
TSURI_TITLE_EXTERIOR_PID_REUSE_EARLY_TERM=1 \
  "$fixture_tools/title_exterior_visual_qa_persist.sh" --pid-reuse-negative >"$fixture_root/pid_reuse_parallel_early_a.log" 2>&1 &
parallel_early_pid_a=$!
TSURI_TITLE_EXTERIOR_PID_REUSE_TEST_DIR="$parallel_early_b" \
TSURI_TITLE_EXTERIOR_PID_REUSE_EARLY_TERM=1 \
  "$fixture_tools/title_exterior_visual_qa_persist.sh" --pid-reuse-negative >"$fixture_root/pid_reuse_parallel_early_b.log" 2>&1 &
parallel_early_pid_b=$!
wait "$parallel_early_pid_a"
parallel_early_status_a=$?
wait "$parallel_early_pid_b"
parallel_early_status_b=$?
set -e
[[ "$parallel_early_status_a" == "143" && "$parallel_early_status_b" == "143" ]] || {
  cat "$fixture_root/pid_reuse_parallel_early_a.log" "$fixture_root/pid_reuse_parallel_early_b.log" >&2
  echo "parallel early PID reuse fixture expected rc143" >&2
  exit 1
}
for parallel_early_dir in "$parallel_early_a" "$parallel_early_b"; do
  [[ -z "$(find "$parallel_early_dir" -mindepth 1 -print -quit)" ]] || {
    echo "parallel early PID reuse fixture left control files: $parallel_early_dir" >&2
    exit 1
  }
  find "$parallel_early_dir" -depth -delete
done

# A traversal that resolves outside the run root is rejected before any fixed
# control basename is opened; the sentinel remains byte-identical.
pid_reuse_traversal_root="$(mktemp -d /private/tmp/tsuri_title_pid_reuse_traversal.XXXXXX)"
pid_reuse_traversal_sentinel="$pid_reuse_traversal_root/sentinel"
printf 'traversal-sentinel-before\n' >"$pid_reuse_traversal_sentinel"
set +e
TSURI_TITLE_EXTERIOR_PID_REUSE_TEST_DIR="$pid_reuse_traversal_root/.." \
  "$fixture_tools/title_exterior_visual_qa_persist.sh" --pid-reuse-negative >"$fixture_root/pid_reuse_traversal.log" 2>&1
pid_reuse_traversal_status=$?
set -e
[[ "$pid_reuse_traversal_status" == "125" ]] || { echo "PID reuse traversal fixture expected rc125" >&2; exit 1; }
cmp -s <(printf 'traversal-sentinel-before\n') "$pid_reuse_traversal_sentinel"
find "$pid_reuse_traversal_root" -depth -delete

# A live PID whose saved identity no longer matches is a safety failure, not a
# successful empty cleanup. The production tri-state fixture retains recovery
# backup and diagnostic log while refusing the kill, then reaps the owned PID
# only after restoring its exact identity.
identity_mismatch_dir="$(mktemp -d /private/tmp/tsuri_title_exterior_identity_mismatch_run.XXXXXX)"
set +e
TSURI_TITLE_EXTERIOR_IDENTITY_MISMATCH_TEST_DIR="$identity_mismatch_dir" \
  "$fixture_tools/title_exterior_visual_qa_persist.sh" --identity-mismatch-negative >"$fixture_root/identity_mismatch.log" 2>&1
identity_mismatch_status=$?
set -e
[[ "$identity_mismatch_status" == "125" ]] || {
  cat "$fixture_root/identity_mismatch.log" >&2
  echo "identity mismatch fixture expected rc125, got $identity_mismatch_status" >&2
  exit 1
}
rg -q 'identity mismatch tri-state refused cleanup' "$fixture_root/identity_mismatch.log"
[[ -f "$identity_mismatch_dir/recovery/child.log" && -s "$identity_mismatch_dir/recovery/child.log" ]] || exit 1
[[ -f "$identity_mismatch_dir/recovery/backup.marker" && -s "$identity_mismatch_dir/recovery/backup.marker" ]] || exit 1
[[ -f "$identity_mismatch_dir/recovery/observed.marker" ]] || exit 1
find "$identity_mismatch_dir" -depth -delete

# The contract-only recovery branch accepts one owned run root and fixed
# basenames only. Pre-existing regular and symlink entries must be rejected
# without following or truncating them.
for identity_negative_kind in regular symlink; do
  identity_negative_root="$(mktemp -d /private/tmp/tsuri_title_identity_cleanup_negative.XXXXXX)"
  identity_negative_sentinel="$fixture_root/identity_negative_${identity_negative_kind}.sentinel"
  printf 'sentinel-before\n' >"$identity_negative_sentinel"
  if [[ "$identity_negative_kind" == regular ]]; then
    printf 'preexisting-regular\n' >"$identity_negative_root/boot_output"
  else
    ln -s "$identity_negative_sentinel" "$identity_negative_root/boot_output"
  fi
  set +e
  TSURI_PERSIST_CONTRACT_MODE=identity_mismatch_cleanup \
  TSURI_PERSIST_CONTRACT_ROOT="$identity_negative_root" \
  TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR="$TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR" \
    "$fixture_tools/title_exterior_visual_qa_persist.sh" >"$fixture_root/identity_negative_${identity_negative_kind}.log" 2>&1
  identity_negative_status=$?
  set -e
  [[ "$identity_negative_status" == "125" ]] || { echo "identity cleanup $identity_negative_kind negative expected rc125" >&2; exit 1; }
  if [[ "$identity_negative_kind" == regular ]]; then
    rg -q '^preexisting-regular$' "$identity_negative_root/boot_output"
  else
    [[ -L "$identity_negative_root/boot_output" ]] && cmp -s "$identity_negative_sentinel" "$identity_negative_root/boot_output"
  fi
  find "$identity_negative_root" -depth -delete
  unlink "$identity_negative_sentinel"
done

# The identity-cleanup branch applies the same physical-root boundary to its
# recovery files; a traversal cannot reach the contract parent.
identity_traversal_root="$(mktemp -d /private/tmp/tsuri_title_identity_cleanup_traversal.XXXXXX)"
identity_traversal_sentinel="$identity_traversal_root/sentinel"
printf 'identity-traversal-before\n' >"$identity_traversal_sentinel"
set +e
TSURI_PERSIST_CONTRACT_MODE=identity_mismatch_cleanup \
TSURI_PERSIST_CONTRACT_ROOT="$identity_traversal_root/.." \
TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR="$TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR" \
  "$fixture_tools/title_exterior_visual_qa_persist.sh" >"$fixture_root/identity_traversal.log" 2>&1
identity_traversal_status=$?
set -e
[[ "$identity_traversal_status" == "125" ]] || { echo "identity cleanup traversal fixture expected rc125" >&2; exit 1; }
cmp -s <(printf 'identity-traversal-before\n') "$identity_traversal_sentinel"
find "$identity_traversal_root" -depth -delete

# Product writer TOCTOU barrier: the real product evidence builder must stage
# its PNG, revalidate the inherited lock immediately before replace, and retain
# the staged temp when a new owner publishes during the pause.
product_barrier_dir="$product_worktree/docs/qa/evidence/title"
product_barrier_marker="$fixture_root/product_before_replace.marker"
product_barrier_gate="$fixture_root/product_before_replace.gate"
mkdir -p "$product_barrier_dir"
printf 'old-product-evidence\n' >"$product_barrier_dir/2026-07-27_u04_product_icon_shrink.png"
: >"$product_barrier_gate"
unset TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_HELD TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_PID TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_TOKEN
acquire_title_exterior_evidence_lock
export TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_HELD=1
export TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_PID="$TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_PID"
export TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_TOKEN="$TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_TOKEN"
set +e
TSURI_TITLE_EXTERIOR_PRODUCT_AFTER_FINAL_CHECK_MARKER="$product_barrier_marker" \
TSURI_TITLE_EXTERIOR_PRODUCT_AFTER_FINAL_CHECK_GATE="$product_barrier_gate" \
TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR="$TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR" \
TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$fixture_root" \
  python3 "$product_worktree/tools/build_title_exterior_product_evidence.py" "$product_barrier_dir" >"$fixture_root/product_barrier_old.log" 2>&1 &
product_barrier_pid=$!
for _attempt in $(seq 1 300); do
  [[ -e "$product_barrier_marker" ]] && break
  sleep 0.05
done
[[ -e "$product_barrier_marker" ]] || { echo "product publish barrier hook was not reached" >&2; kill -KILL "$product_barrier_pid" 2>/dev/null || true; wait "$product_barrier_pid" 2>/dev/null || true; exit 1; }
release_title_exterior_evidence_lock
(
  unset TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_HELD TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_PID TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_TOKEN
  source "$ROOT/tools/title_exterior_evidence_lock.sh"
  acquire_title_exterior_evidence_lock
  printf 'new-product-owner\n' >"$product_barrier_dir/2026-07-27_u04_product_icon_shrink.png"
  release_title_exterior_evidence_lock
) >"$fixture_root/product_barrier_new.log" 2>&1
unlink "$product_barrier_gate"
product_barrier_status=0
wait "$product_barrier_pid" || product_barrier_status=$?
set -e
[[ "$product_barrier_status" == "125" ]] || { echo "product publish barrier expected rc125, got $product_barrier_status" >&2; exit 1; }
rg -q '^title_exterior_product_evidence: inherited evidence lock became unavailable before product publish$' "$fixture_root/product_barrier_old.log"
rg -q '^new-product-owner$' "$product_barrier_dir/2026-07-27_u04_product_icon_shrink.png"
[[ -n "$(find "$product_barrier_dir" -maxdepth 1 -name '.title_exterior_product_shrink.*' -print -quit)" ]] || { echo "product publish lost stale temp recovery" >&2; exit 1; }
[[ ! -e "$TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR" && ! -e "${TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR}.owner_token" ]] || { echo "product barrier left lock residue" >&2; exit 1; }
unset TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_HELD TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_PID TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_TOKEN
canonical_product_hash_before="$(shasum -a 256 "$ROOT/docs/qa/evidence/title/2026-07-27_u04_product_icon_shrink.png" | awk '{print $1}')"
set +e
python3 "$ROOT/tools/build_title_exterior_product_evidence.py" "$ROOT/docs/qa/evidence/title" >"$fixture_root/canonical_product_rejected.log" 2>&1
canonical_product_status=$?
set -e
[[ "$canonical_product_status" == "125" ]] || { echo "standalone canonical product evidence expected rc125, got $canonical_product_status" >&2; exit 1; }
rg -q 'product evidence requires the inherited U-04 evidence lock|cannot override the production evidence lock path' "$fixture_root/canonical_product_rejected.log"
test "$(shasum -a 256 "$ROOT/docs/qa/evidence/title/2026-07-27_u04_product_icon_shrink.png" | awk '{print $1}')" == "$canonical_product_hash_before"

# Exercise the production cleanup trap, rather than terminate_managed_child in
# isolation. An identity-mismatched live child must retain every diagnostic
# artifact and recovery backup, return 125, and release only its own lock.
identity_cleanup_root="$(mktemp -d /private/tmp/tsuri_title_identity_cleanup_run.XXXXXX)"
printf 'canonical identity-cleanup baseline\n' >"$fixture_root/identity_cleanup_canonical.marker"
identity_cleanup_before_hashes="$fixture_root/identity_cleanup_before_hashes.txt"
for target in "${tracked_paths[@]}"; do
  shasum -a 256 "$target"
done >"$identity_cleanup_before_hashes"
unset TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_HELD TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_PID TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_TOKEN
set +e
TSURI_PERSIST_CONTRACT_MODE=identity_mismatch_cleanup \
TSURI_PERSIST_CONTRACT_ROOT="$identity_cleanup_root" \
TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR="$TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR" \
  "$fixture_tools/title_exterior_visual_qa_persist.sh" >"$fixture_root/identity_cleanup.log" 2>&1
identity_cleanup_status=$?
set -e
[[ "$identity_cleanup_status" == "125" ]] || { echo "real identity cleanup expected rc125, got $identity_cleanup_status" >&2; cat "$fixture_root/identity_cleanup.log" >&2; exit 1; }
rg -q 'preserving boot capture artifacts|preserving recovery backup root' "$fixture_root/identity_cleanup.log"
identity_cleanup_home="$identity_cleanup_root/boot_home"
identity_cleanup_output="$identity_cleanup_root/boot_output"
identity_cleanup_log="$identity_cleanup_root/boot_log"
identity_cleanup_backup="$identity_cleanup_root/backup"
identity_cleanup_child_log="$identity_cleanup_root/child.log"
identity_cleanup_pid_file="$identity_cleanup_root/child.pid"
[[ -s "$identity_cleanup_pid_file" ]] || { echo "real identity cleanup did not record child PID" >&2; exit 1; }
identity_cleanup_pid="$(<"$identity_cleanup_pid_file")"
[[ "$identity_cleanup_pid" =~ ^[0-9]+$ ]] && kill -0 "$identity_cleanup_pid" 2>/dev/null || { echo "identity cleanup child was not retained for verified recovery" >&2; exit 1; }
identity_cleanup_start="$(ps -o lstart= -p "$identity_cleanup_pid" 2>/dev/null | sed 's/^ *//; s/ *$//' || true)"
identity_cleanup_command="$(ps -o command= -p "$identity_cleanup_pid" 2>/dev/null | sed 's/^ *//; s/ *$//' || true)"
identity_cleanup_group="$(ps -o pgid= -p "$identity_cleanup_pid" 2>/dev/null | tr -d ' ' || true)"
identity_cleanup_parent="$(ps -o ppid= -p "$identity_cleanup_pid" 2>/dev/null | tr -d ' ' || true)"
[[ -n "$identity_cleanup_start" && -n "$identity_cleanup_command" && "$identity_cleanup_group" =~ ^[0-9]+$ && "$identity_cleanup_parent" =~ ^[0-9]+$ ]] || {
  echo "identity cleanup child identity could not be captured" >&2
  exit 125
}
[[ -s "$identity_cleanup_child_log" && -s "$identity_cleanup_output" && -s "$identity_cleanup_log" && -d "$identity_cleanup_home" && -s "$identity_cleanup_backup/marker" ]] || {
  echo "real identity cleanup did not retain all recovery artifacts" >&2
  exit 1
}
for target in "${tracked_paths[@]}"; do
  shasum -a 256 "$target"
done >"$fixture_root/identity_cleanup_after_hashes.txt"
cmp -s "$identity_cleanup_before_hashes" "$fixture_root/identity_cleanup_after_hashes.txt"
identity_cleanup_current_start="$(ps -o lstart= -p "$identity_cleanup_pid" 2>/dev/null | sed 's/^ *//; s/ *$//' || true)"
identity_cleanup_current_command="$(ps -o command= -p "$identity_cleanup_pid" 2>/dev/null | sed 's/^ *//; s/ *$//' || true)"
identity_cleanup_current_group="$(ps -o pgid= -p "$identity_cleanup_pid" 2>/dev/null | tr -d ' ' || true)"
identity_cleanup_current_parent="$(ps -o ppid= -p "$identity_cleanup_pid" 2>/dev/null | tr -d ' ' || true)"
if [[ "$identity_cleanup_current_start" == "$identity_cleanup_start" && "$identity_cleanup_current_command" == "$identity_cleanup_command" && "$identity_cleanup_current_group" == "$identity_cleanup_group" && ("$identity_cleanup_current_parent" == "$identity_cleanup_parent" || "$identity_cleanup_current_parent" == "1") ]]; then
  kill -KILL "$identity_cleanup_pid" 2>/dev/null || true
else
  echo "identity cleanup refused to signal a reused or unverifiable PID" >&2
  exit 125
fi
for _attempt in $(seq 1 100); do
  if ! kill -0 "$identity_cleanup_pid" 2>/dev/null; then
    break
  fi
  identity_cleanup_state="$(ps -o stat= -p "$identity_cleanup_pid" 2>/dev/null | tr -d ' ' || true)"
  [[ "$identity_cleanup_state" == Z* ]] && break
  sleep 0.05
done
if kill -0 "$identity_cleanup_pid" 2>/dev/null && [[ "$(ps -o stat= -p "$identity_cleanup_pid" 2>/dev/null | tr -d ' ' || true)" != Z* ]]; then
  echo "identity cleanup could not reap the verified child within the bounded window" >&2
  exit 125
fi
[[ ! -e "$TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR" && ! -e "${TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR}.owner_token" ]] || { echo "identity cleanup released a lock it did not own or left residue" >&2; exit 1; }
find "$identity_cleanup_root" -depth -delete

# Terminate this contract itself while its nested supervisor fixture is live.
# The child owns its exact root and PID files; no process-name or global /tmp
# scan is used for cleanup.
meta_root="$(mktemp -d /private/tmp/tsuri_title_exterior_visual_qa_persist_cleanup_meta.XXXXXX)"
meta_ready="$meta_root/ready"
meta_gate="$meta_root/gate"
meta_fixture_file="$meta_root/tsuri_title_exterior_visual_qa_persist_contract.meta_fixture_root"
: >"$meta_gate"
meta_bad_target="$meta_root/preexisting_sentinel"
meta_bad_record="$meta_root/tsuri_title_exterior_visual_qa_persist_contract.bad_record"
printf 'must-not-change\n' >"$meta_bad_target"
ln -s "$meta_bad_target" "$meta_bad_record"
set +e
TSURI_PERSIST_CONTRACT_META_ONLY=1 \
TSURI_PERSIST_CONTRACT_FIXTURE_ROOT_FILE="$meta_bad_record" \
  "$0" >"$meta_root/bad_record.log" 2>&1
meta_bad_status=$?
set -e
[[ "$meta_bad_status" != "0" ]] || { echo "pre-existing fixture record symlink was accepted" >&2; exit 1; }
cmp -s <(printf 'must-not-change\n') "$meta_bad_target"
unlink "$meta_bad_record"
set +e
TSURI_PERSIST_CONTRACT_META_ONLY=1 \
TSURI_PERSIST_CONTRACT_META_READY="$meta_ready" \
TSURI_PERSIST_CONTRACT_META_GATE="$meta_gate" \
TSURI_PERSIST_CONTRACT_FIXTURE_ROOT_FILE="$meta_fixture_file" \
  "$0" >"$meta_root/contract.log" 2>&1 &
meta_contract_pid=$!
register_owned_pid "$meta_contract_pid"
for _attempt in $(seq 1 300); do
  [[ -s "$meta_ready" && -s "$meta_fixture_file" ]] && break
  sleep 0.05
done
[[ -s "$meta_ready" && -s "$meta_fixture_file" ]] || {
  echo "meta contract did not reach nested topology" >&2
  exit 1
}
meta_fixture_root="$(<"$meta_fixture_file")"
[[ -d "$meta_fixture_root" && ! -L "$meta_fixture_root" ]] || {
  echo "meta contract fixture root is missing or symlinked" >&2
  exit 1
}
meta_wrapper_pid="$(<"$meta_fixture_root/meta_wrapper.pid")"
meta_inner_pid="$(<"$meta_fixture_root/meta_inner.pid")"
meta_leaf_pid="$(<"$meta_fixture_root/meta_leaf.pid")"
for meta_pid in "$meta_wrapper_pid" "$meta_inner_pid" "$meta_leaf_pid"; do
  [[ "$meta_pid" =~ ^[0-9]+$ ]] && kill -0 "$meta_pid" 2>/dev/null || {
    echo "meta nested PID was not alive before outer TERM: $meta_pid" >&2
    exit 1
  }
done
meta_contract_index=""
for index in "${!owned_pids[@]}"; do
  if [[ "${owned_pids[$index]}" == "$meta_contract_pid" ]]; then
    meta_contract_index="$index"
    break
  fi
done
[[ -n "$meta_contract_index" ]] || { echo "meta contract PID was not registered" >&2; exit 1; }
owned_identity_matches "$meta_contract_index" || {
  echo "meta contract PID identity changed before TERM" >&2
  exit 1
}
kill -TERM "$meta_contract_pid"
meta_contract_status=0
for _attempt in $(seq 1 300); do
  kill -0 "$meta_contract_pid" 2>/dev/null || break
  sleep 0.05
done
if kill -0 "$meta_contract_pid" 2>/dev/null && owned_identity_matches "$meta_contract_index"; then
  kill -KILL "$meta_contract_pid" 2>/dev/null || true
fi
wait "$meta_contract_pid" || meta_contract_status=$?
set -e
unregister_owned_pid "$meta_contract_pid"
[[ "$meta_contract_status" == "143" ]] || {
  echo "meta contract expected rc143, got $meta_contract_status" >&2
  exit 1
}
[[ ! -d "$meta_fixture_root" ]] || {
  echo "meta contract left its fixture root: $meta_fixture_root" >&2
  exit 1
}
for meta_pid in "$meta_wrapper_pid" "$meta_inner_pid" "$meta_leaf_pid"; do
  for _attempt in $(seq 1 100); do
    pid_is_non_zombie "$meta_pid" || break
    sleep 0.05
  done
  if pid_is_non_zombie "$meta_pid"; then
    echo "meta contract left owned PID alive: $meta_pid" >&2
    exit 1
  fi
done
if [[ -e "$meta_root/contract.log" ]] && rg -q 'could not verify' "$meta_root/contract.log"; then
  echo "meta contract reported identity cleanup failure" >&2
  exit 1
fi
find "$meta_root" -depth -delete
