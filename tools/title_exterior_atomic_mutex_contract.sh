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
new_ready="$fixture_root/new-owner-ready"
new_gate="$fixture_root/new-owner-gate"
old_pid=""
new_pid=""
old_start=""
old_group=""
old_parent=""
old_command=""
new_start=""
new_group=""
new_parent=""
new_command=""
terminate_owned() {
    local pid="$1" start="$2" group="$3" parent="$4" command="$5" current
    [[ "$pid" =~ ^[0-9]+$ ]] || return 0
    kill -0 "$pid" 2>/dev/null || return 0
    current="$(ps -o lstart= -p "$pid" 2>/dev/null | sed 's/^ *//;s/ *$//')"
    [[ "$current" == "$start" && "$(ps -o pgid= -p "$pid" 2>/dev/null | tr -d ' ')" == "$group" && "$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')" == "$parent" && "$(ps -o command= -p "$pid" 2>/dev/null | sed 's/^ *//;s/ *$//')" == "$command" ]] || return 125
    kill -TERM "$pid" 2>/dev/null || true
    for _wait in $(seq 1 100); do
        kill -0 "$pid" 2>/dev/null || return 0
        sleep 0.02
    done
    current="$(ps -o lstart= -p "$pid" 2>/dev/null | sed 's/^ *//;s/ *$//')"
    [[ "$current" == "$start" && "$(ps -o pgid= -p "$pid" 2>/dev/null | tr -d ' ')" == "$group" && "$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')" == "$parent" && "$(ps -o command= -p "$pid" 2>/dev/null | sed 's/^ *//;s/ *$//')" == "$command" ]] || return 125
    kill -KILL "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
    ! kill -0 "$pid" 2>/dev/null
}
cleanup() {
    local exit_status="$?"
    trap - EXIT HUP INT TERM
    set +e
    [[ -z "$old_pid" ]] || terminate_owned "$old_pid" "$old_start" "$old_group" "$old_parent" "$old_command"
    [[ -z "$new_pid" ]] || terminate_owned "$new_pid" "$new_start" "$new_group" "$new_parent" "$new_command"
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
printf '%s\n' gate >"$new_gate"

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
old_start="$(ps -o lstart= -p "$old_pid" | sed 's/^ *//;s/ *$//')"
old_group="$(ps -o pgid= -p "$old_pid" | tr -d ' ')"
old_parent="$(ps -o ppid= -p "$old_pid" | tr -d ' ')"
old_command="$(ps -o command= -p "$old_pid" | sed 's/^ *//;s/ *$//')"
for _attempt in $(seq 1 100); do [[ -e "$ready" ]] && break; sleep 0.02; done
[[ -f "$ready" && ! -L "$ready" ]]

( sh -c '
owner=$$
while :; do
    output=$(python3 "$1" try-acquire --lock-path "$2" --token-path "$3" --owner-pid "$owner" 2>"$7")
    status=$?
    if [ "$status" -eq 0 ]; then
        printf "%s\n" "$output" >"$4"
        printf "acquired\n" >"$5"
        while [ -e "$6" ]; do sleep 0.02; done
        IFS="$(printf "\t")" read -r pid token inode token_inode <<EOF
$output
EOF
        python3 "$1" release --lock-path "$2" --token-path "$3" --owner-pid "$pid" --expected-pid "$pid" --expected-token "$token" --expected-inode "$inode" --expected-token-inode "$token_inode"
        exit $?
    fi
    [ "$status" -eq 75 ] || exit "$status"
    sleep 0.02
done
' sh "$ROOT/tools/title_exterior_atomic_publish.py" "$lock_dir" "$token_path" "$new_output" "$new_ready" "$new_gate" "$new_log" ) &
new_pid=$!
new_start="$(ps -o lstart= -p "$new_pid" | sed 's/^ *//;s/ *$//')"
new_group="$(ps -o pgid= -p "$new_pid" | tr -d ' ')"
new_parent="$(ps -o ppid= -p "$new_pid" | tr -d ' ')"
new_command="$(ps -o command= -p "$new_pid" | sed 's/^ *//;s/ *$//')"
sleep 0.2
kill -0 "$new_pid" 2>/dev/null
[[ ! -s "$new_output" ]]

unlink "$gate"
wait "$old_pid"
old_pid=""
release_title_exterior_evidence_lock
for _attempt in $(seq 1 100); do [[ -e "$new_ready" ]] && break; sleep 0.02; done
[[ -f "$new_ready" && ! -L "$new_ready" ]]
[[ -s "$new_output" ]]
unlink "$new_gate"
wait "$new_pid"
new_pid=""
[[ -s "$new_output" ]]
[[ "$(awk -F '\t' '{print NF}' "$new_output")" == "4" ]]
[[ "$(<"$target_path")" == old ]]
[[ -f "$mutex_path" && ! -L "$mutex_path" ]]
[[ ! -e "$lock_dir" && ! -e "$token_path" ]]
echo "title_exterior_atomic_mutex_contract: pass"
