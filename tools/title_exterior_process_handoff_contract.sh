#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
fixture_root="$(mktemp -d /private/tmp/tsuri_title_process_handoff_contract.XXXXXX)"
log="$fixture_root/runner.log"
record="$fixture_root/handoff.json"
lease_path="$fixture_root/owner.lease"
lease_identity=""
handoff_expected="$fixture_root/expected_identity.json"
preexisting_regular_root=""
preexisting_symlink_root=""
cleanup() {
    local exit_status="$?"
    trap - EXIT HUP INT TERM
    if [[ "$exit_status" != "0" ]]; then
        cat "$log" >&2 2>/dev/null || true
    fi
	[[ -d "$fixture_root" && ! -L "$fixture_root" ]] && find "$fixture_root" -depth -delete
	for extra_root in "$preexisting_regular_root" "$preexisting_symlink_root"; do
		[[ -n "$extra_root" && -d "$extra_root" && ! -L "$extra_root" ]] && find "$extra_root" -depth -delete
	done
	exit "$exit_status"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

lease_identity="$(python3 - "$lease_path" <<'PY'
import os
import stat
import sys

path = sys.argv[1]
flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0)
fd = os.open(path, flags, 0o600)
try:
    value = os.fstat(fd)
    assert value.st_uid == os.getuid() and stat.S_ISREG(value.st_mode)
    print(f"{value.st_dev}:{value.st_ino}")
finally:
    os.close(fd)
PY
)"

run_runner() {
    local record_path="$1" log_path="$2" runner_status
    set +e
    TSURI_EXPORT_COMMAND_RUNNER_HANDOFF_RECORD="$record_path" \
        TSURI_TITLE_GUARD_OWNER_LEASE_PATH="$lease_path" \
        TSURI_TITLE_GUARD_OWNER_LEASE_ID="$lease_identity" \
        TSURI_HANDOFF_EXPECTED="$handoff_expected" \
        python3 "$ROOT/tools/export_command_runner.py" run \
        --timeout-seconds 3 --term-grace-seconds 0.5 --log "$log_path" -- \
        python3 -c 'import json, os, pathlib, subprocess, time; pid=os.getpid(); expected={"pid":pid,"pgid":os.getpgid(pid),"start":subprocess.check_output(["ps","-o","lstart=","-p",str(pid)],text=True).strip(),"command":subprocess.check_output(["ps","-o","command=","-p",str(pid)],text=True).strip()}; pathlib.Path(os.environ["TSURI_HANDOFF_EXPECTED"]).write_text(json.dumps(expected, sort_keys=True)+chr(10)); time.sleep(0.5)'
    runner_status=$?
    set -e
    return "$runner_status"
}

run_runner "$record" "$log"
[[ -s "$record" ]]
python3 - "$record" "$lease_path" "$lease_identity" <<'PY'
import json
import sys

record = json.loads(open(sys.argv[1], encoding="utf-8").read())
expected = json.loads(open(sys.argv[1].replace("handoff.json", "expected_identity.json"), encoding="utf-8").read())
assert set(record) == {"command", "lease", "lease_id", "pgid", "pid", "ppid", "start"}
assert all(isinstance(record[key], int) and record[key] > 0 for key in ("pid", "pgid", "ppid"))
assert record["start"] and record["command"]
assert {key: record[key] for key in ("pid", "pgid", "start", "command")} == expected
assert record["lease"] == sys.argv[2]
assert record["lease_id"] == sys.argv[3]
PY

preexisting_regular_root="$(mktemp -d /private/tmp/tsuri_title_process_handoff_existing_regular.XXXXXX)"
preexisting="$preexisting_regular_root/handoff.json"
printf '%s\n' sentinel >"$preexisting"
if run_runner "$preexisting" "$fixture_root/preexisting.log"; then
    preexisting_status=0
else
    preexisting_status=$?
fi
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

preexisting_symlink_root="$(mktemp -d /private/tmp/tsuri_title_process_handoff_existing_symlink.XXXXXX)"
symlink_target="$preexisting_symlink_root/target"
symlink_record="$preexisting_symlink_root/handoff.json"
printf '%s\n' protected >"$symlink_target"
ln -s "$symlink_target" "$symlink_record"
if run_runner "$symlink_record" "$fixture_root/symlink.log"; then
    symlink_status=0
else
    symlink_status=$?
fi
[[ "$symlink_status" != "0" ]]
[[ -L "$symlink_record" && "$(<"$symlink_target")" == protected ]]

echo "title_exterior_process_handoff_contract: pass"
