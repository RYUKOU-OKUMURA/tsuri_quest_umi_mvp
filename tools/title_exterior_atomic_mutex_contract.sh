#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
fixture_root="$(mktemp -d /private/tmp/tsuri_title_atomic_mutex_contract.XXXXXX)"
lock_dir="$fixture_root/tsuri_title_exterior_evidence_publish.lock"
mutex_path="$lock_dir.mutex"
token_path="$lock_dir.owner_token"
gate="$fixture_root/critical-gate"
ready="$fixture_root/critical-ready"
source_path="$fixture_root/source.txt"
target_path="$fixture_root/target.txt"
old_log="$fixture_root/old.log"
new_log="$fixture_root/new.log"
new_output="$fixture_root/new-owner.out"
old_pid=""
new_pid=""
cleanup() {
    local exit_status="$?"
    trap - EXIT HUP INT TERM
    if [[ -n "$old_pid" ]] && kill -0 "$old_pid" 2>/dev/null; then kill -TERM "$old_pid" 2>/dev/null || true; fi
    if [[ -n "$new_pid" ]] && kill -0 "$new_pid" 2>/dev/null; then kill -TERM "$new_pid" 2>/dev/null || true; fi
    [[ -d "$fixture_root" && ! -L "$fixture_root" ]] && find "$fixture_root" -depth -delete
    exit "$exit_status"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

printf '%s\n' old >"$source_path"
printf '%s\n' before >"$target_path"
printf '%s\n' gate >"$gate"

export TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR="$lock_dir"
export TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1
export TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$fixture_root"
source "$ROOT/tools/title_exterior_evidence_lock.sh"
acquire_title_exterior_evidence_lock
snapshot_title_exterior_evidence_lock

[[ -f "$mutex_path" && ! -L "$mutex_path" ]]
[[ "$(stat -f '%Mp%Lp' "$mutex_path")" == "600" ]]

python3 "$ROOT/tools/title_exterior_atomic_publish.py" replace \
    --source "$source_path" --target "$target_path" \
    --lock-path "$lock_dir" --token-path "$token_path" \
    --mutex-path "$mutex_path" \
    --expected-pid "$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_PID" \
    --expected-token "$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_TOKEN" \
    --expected-inode "$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_INODE" \
    --expected-token-inode "$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_TOKEN_INODE" \
    --critical-gate "$gate" --critical-ready "$ready" >"$old_log" 2>&1 &
old_pid=$!
for _attempt in $(seq 1 100); do [[ -e "$ready" ]] && break; sleep 0.02; done
[[ -f "$ready" && ! -L "$ready" ]]

( sh -c 'owner=$$; python3 "$1" try-acquire --lock-path "$2" --token-path "$3" --owner-pid "$owner"' sh "$ROOT/tools/title_exterior_atomic_publish.py" "$lock_dir" "$token_path" >"$new_output" 2>"$new_log" ) &
new_pid=$!
sleep 0.2
kill -0 "$new_pid" 2>/dev/null
[[ ! -s "$new_output" ]]

unlink "$gate"
wait "$old_pid"
old_pid=""
release_title_exterior_evidence_lock
wait "$new_pid"
new_pid=""
[[ -s "$new_output" ]]
[[ "$(awk -F '\t' '{print NF}' "$new_output")" == "4" ]]
[[ "$(<"$target_path")" == old ]]
[[ -f "$mutex_path" && ! -L "$mutex_path" ]]
[[ ! -e "$lock_dir" && ! -e "$token_path" ]]
echo "title_exterior_atomic_mutex_contract: pass"
