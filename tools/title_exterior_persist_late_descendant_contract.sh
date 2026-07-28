#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
log="$(mktemp /private/tmp/tsuri_title_persist_late_descendant_contract.XXXXXX)"
focus_root_record="$(mktemp /private/tmp/tsuri_title_persist_late_descendant_record.XXXXXX)"
preexisting_focus_roots="$(find /private/tmp -maxdepth 1 -type d -name 'tsuri_title_persist_late_focus.*' -print | sort || true)"
cleanup() {
	local exit_status="$?"
	trap - EXIT HUP INT TERM
	if [[ -e "$log" && ! -L "$log" ]]; then
		if [[ "$exit_status" != "0" ]]; then
			cat "$log" >&2
		fi
		unlink "$log"
	fi
	if [[ -e "$focus_root_record" && ! -L "$focus_root_record" ]]; then
		unlink "$focus_root_record"
	fi
	exit "$exit_status"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

set +e
"$ROOT/tools/title_exterior_visual_qa_persist.sh" --production-detached-focus >>"$log" 2>&1
production_status=$?
set -e
[[ "$production_status" == "0" ]] || {
	echo "production-path detached selector expected rc0, got $production_status" >&2
	exit 1
}
rg -q '^title_exterior_visual_qa_persist: production detached lease path pass rc=125$' "$log"
rg -q 'cleaned surviving owned process after command exit 0' "$log"

if [[ -n "$preexisting_focus_roots" ]]; then
	printf 'pre-existing focus roots preserved: %s\n' "$preexisting_focus_roots" >>"$log"
fi
set +e
TSURI_TITLE_EXTERIOR_FOCUS_ROOT_RECORD="$focus_root_record" \
	"$ROOT/tools/title_exterior_visual_qa_persist.sh" --late-descendant-focus >>"$log" 2>&1
focus_status=$?
set -e
[[ "$focus_status" == "0" ]] || {
	echo "late-descendant focused selector expected rc0, got $focus_status" >&2
	exit 1
}
rg -q '^title_exterior_visual_qa_persist: focused late-descendant tri-state pass$' "$log"
rg -q 'live same-PGID process without managed-child ancestry; refusing signal' "$log"
rg -q '^focused unverified cleanup rc=[1-9][0-9]*$' "$log"
focus_root_token="$(sed -n 's/^focus-root=//p' "$log")"
[[ -n "$focus_root_token" ]]
[[ "$(<"$focus_root_record")" == "$focus_root_token" ]]
[[ ! -e "$focus_root_token" && ! -L "$focus_root_token" ]]
if [[ -n "$preexisting_focus_roots" ]]; then
	while IFS= read -r stale_root; do
		[[ -z "$stale_root" || -e "$stale_root" ]] || {
			echo "pre-existing late-descendant focus root disappeared: $stale_root" >&2
			exit 1
		}
	done <<<"$preexisting_focus_roots"
	rg -q '^pre-existing focus roots preserved:' "$log"
fi
FOCUS_ROOT_TOKEN="$focus_root_token" python3 - <<'PY'
import os
import subprocess

token = os.environ["FOCUS_ROOT_TOKEN"]
lines = subprocess.check_output(["ps", "-axo", "pid=,command="], text=True).splitlines()
residue = [line for line in lines if token in line]
if residue:
    raise SystemExit(f"late-descendant focused selector left a process: {residue}")
PY
echo "title_exterior_persist_late_descendant_contract: pass"
