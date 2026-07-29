#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
fixture_root="$(mktemp -d /private/tmp/tsuri_title_process_handoff_contract.XXXXXX)"
log="$fixture_root/runner.log"
record="$fixture_root/handoff.json"
cleanup() {
    local exit_status="$?"
    trap - EXIT HUP INT TERM
    if [[ "$exit_status" != "0" ]]; then
        cat "$log" >&2 2>/dev/null || true
    fi
    [[ -d "$fixture_root" && ! -L "$fixture_root" ]] && find "$fixture_root" -depth -delete
    exit "$exit_status"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

run_runner() {
    local record_path="$1" log_path="$2" runner_status
    set +e
    TSURI_EXPORT_COMMAND_RUNNER_HANDOFF_RECORD="$record_path" \
        python3 "$ROOT/tools/export_command_runner.py" run \
        --timeout-seconds 3 --term-grace-seconds 0.5 --log "$log_path" -- \
        python3 -c 'import time; time.sleep(0.2)'
    runner_status=$?
    set -e
    return "$runner_status"
}

run_runner "$record" "$log"
[[ -s "$record" ]]
python3 - "$record" <<'PY'
import json
import sys

record = json.loads(open(sys.argv[1], encoding="utf-8").read())
assert set(record) == {"command", "pgid", "pid", "ppid", "start"}
assert all(isinstance(record[key], int) and record[key] > 0 for key in ("pid", "pgid", "ppid"))
assert record["start"] and record["command"]
PY

preexisting="$fixture_root/preexisting"
printf '%s\n' sentinel >"$preexisting"
set +e
TSURI_EXPORT_COMMAND_RUNNER_HANDOFF_RECORD="$preexisting" \
    python3 "$ROOT/tools/export_command_runner.py" run --timeout-seconds 3 --term-grace-seconds 0.5 --log "$fixture_root/preexisting.log" -- \
    python3 -c 'import time; time.sleep(0.2)'
preexisting_status=$?
set -e
[[ "$preexisting_status" != "0" ]]
[[ "$(<"$preexisting")" == sentinel ]]

external_root="$(mktemp -d /private/tmp/tsuri_handoff_external.XXXXXX)"
external_record="$external_root/handoff.json"
set +e
TSURI_EXPORT_COMMAND_RUNNER_HANDOFF_RECORD="$external_record" \
    python3 "$ROOT/tools/export_command_runner.py" run --timeout-seconds 3 --term-grace-seconds 0.5 --log "$fixture_root/external.log" -- \
    python3 -c 'import time; time.sleep(0.2)'
external_status=$?
set -e
[[ "$external_status" != "0" ]]
[[ ! -e "$external_record" && ! -L "$external_record" ]]
find "$external_root" -depth -delete

symlink_target="$fixture_root/symlink_target"
symlink_record="$fixture_root/symlink-record"
printf '%s\n' protected >"$symlink_target"
ln -s "$symlink_target" "$symlink_record"
set +e
TSURI_EXPORT_COMMAND_RUNNER_HANDOFF_RECORD="$symlink_record" \
    python3 "$ROOT/tools/export_command_runner.py" run --timeout-seconds 3 --term-grace-seconds 0.5 --log "$fixture_root/symlink.log" -- \
    python3 -c 'import time; time.sleep(0.2)'
symlink_status=$?
set -e
[[ "$symlink_status" != "0" ]]
[[ -L "$symlink_record" && "$(<"$symlink_target")" == protected ]]

echo "title_exterior_process_handoff_contract: pass"
