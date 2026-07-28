#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
log="$(mktemp /private/tmp/tsuri_title_persist_late_descendant_contract.XXXXXX)"
cleanup() {
	local exit_status="$?"
	trap - EXIT HUP INT TERM
	if [[ -e "$log" && ! -L "$log" ]]; then
		if [[ "$exit_status" != "0" ]]; then
			cat "$log" >&2
		fi
		unlink "$log"
	fi
	exit "$exit_status"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

set +e
"$ROOT/tools/title_exterior_visual_qa_persist.sh" --late-descendant-focus >"$log" 2>&1
focus_status=$?
set -e
[[ "$focus_status" == "0" ]] || {
	echo "late-descendant focused selector expected rc0, got $focus_status" >&2
	exit 1
}
rg -q '^title_exterior_visual_qa_persist: focused late-descendant tri-state pass$' "$log"
rg -q 'live same-PGID process without managed-child ancestry; refusing signal' "$log"
if ps -axo command= | rg -q '/private/tmp/tsuri_title_persist_late_focus\.'; then
	echo "late-descendant focused selector left a process or sandbox" >&2
	exit 1
fi
echo "title_exterior_persist_late_descendant_contract: pass"
