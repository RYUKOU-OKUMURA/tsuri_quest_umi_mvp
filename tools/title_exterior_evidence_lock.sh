#!/usr/bin/env bash

# 同一worktreeからの外装evidence publishを直列化する共有lock。
# macOS shlockのlink(2)によるatomic作成とkill(0) stale判定を使う。
# SIGKILL自体のbatch atomicityは保証せず、通常失敗・割り込みは呼び出し側の
# rollbackと組み合わせて扱う。

TITLE_EXTERIOR_EVIDENCE_LOCK_DIR="${TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR:-/private/tmp/tsuri_title_exterior_evidence_publish.lock}"
TITLE_EXTERIOR_EVIDENCE_LOCK_MUTEX_PATH="${TITLE_EXTERIOR_EVIDENCE_LOCK_DIR}.mutex"
TITLE_EXTERIOR_EVIDENCE_LOCK_ACQUIRED=0
TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_PID=""
TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_TOKEN=""
TITLE_EXTERIOR_EVIDENCE_LOCK_TOKEN_FILE="${TITLE_EXTERIOR_EVIDENCE_LOCK_DIR}.owner_token"
TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_PID=""
TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_TOKEN=""
TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_INODE=""
TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_TOKEN_INODE=""
TITLE_EXTERIOR_EVIDENCE_LOCK_HELPER_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"

title_exterior_is_owned_fixture_root() {
	local requested="$1" canonical
	[[ "${TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE:-0}" == "1" ]] || return 1
	[[ -d "$requested" && ! -L "$requested" ]] || return 1
	canonical="$(cd "$requested" 2>/dev/null && pwd -P)" || return 1
	[[ "$requested" == "$canonical" ]] || return 1
	case "$canonical" in /private/tmp/tsuri_title_*) ;; *) return 1;; esac
	[[ "$(dirname "$canonical")" == "/private/tmp" ]] || return 1
	[[ "$(stat -f '%Su' "$canonical" 2>/dev/null || true)" == "$(id -un)" ]]
}

# An alternate lock is safe only when the helper itself is running from the
# disposable physical worktree owned by the fixture.  Merely pointing a real
# checkout at an owned /private/tmp root would otherwise permit a second lock
# to publish into the canonical repository evidence.
title_exterior_is_owned_fixture_worktree() {
	local worktree="$1" fixture_root="$2" canonical_worktree canonical_fixture
	title_exterior_is_owned_fixture_root "$fixture_root" || return 1
	[[ -d "$worktree" && ! -L "$worktree" ]] || return 1
	canonical_worktree="$(cd "$worktree" 2>/dev/null && pwd -P)" || return 1
	canonical_fixture="$(cd "$fixture_root" 2>/dev/null && pwd -P)" || return 1
	[[ "$worktree" == "$canonical_worktree" && "$fixture_root" == "$canonical_fixture" ]] || return 1
	case "$canonical_worktree/" in
		"$canonical_fixture/"*) return 0 ;;
		*) return 1 ;;
	esac
}

title_exterior_barrier_marker_inode=""
title_exterior_barrier_marker_owner=""
title_exterior_barrier_marker_content=""

title_exterior_prepare_barrier_marker() {
	local marker="$1" gate="$2" fixture_root parent gate_parent marker_base gate_base marker_tmp
	fixture_root="${TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT:-}"
	title_exterior_is_owned_fixture_root "$fixture_root" || return 1
	parent="$(dirname "$marker")"
	gate_parent="$(dirname "$gate")"
	marker_base="$(basename "$marker")"
	gate_base="$(basename "$gate")"
	[[ "$parent" == "$fixture_root" && "$gate_parent" == "$fixture_root" ]] || return 1
	[[ "$(cd "$parent" 2>/dev/null && pwd -P)" == "$fixture_root" ]] || return 1
	[[ "$marker_base" =~ ^[A-Za-z0-9._-]+$ && "$gate_base" =~ ^[A-Za-z0-9._-]+$ ]] || return 1
	[[ ! -e "$marker" && ! -L "$marker" && -f "$gate" && ! -L "$gate" ]] || return 1
	marker_tmp="$(mktemp "$fixture_root/.u04_lock_barrier_marker.XXXXXX")" || return 1
	printf '%s\n' "$$" >"$marker_tmp"
	if ! ln "$marker_tmp" "$marker"; then
		unlink "$marker_tmp"
		return 1
	fi
	unlink "$marker_tmp"
	title_exterior_barrier_marker_inode="$(stat -f '%d:%i' "$marker" 2>/dev/null || true)"
	title_exterior_barrier_marker_owner="$(stat -f '%Su' "$marker" 2>/dev/null || true)"
	title_exterior_barrier_marker_content="$$"
	[[ -n "$title_exterior_barrier_marker_inode" && "$title_exterior_barrier_marker_owner" == "$(id -un)" ]]
}

title_exterior_remove_barrier_marker() {
	title_exterior_remove_barrier_marker_with_identity \
		"$1" \
		"$title_exterior_barrier_marker_inode" \
		"$title_exterior_barrier_marker_owner" \
		"$title_exterior_barrier_marker_content"
}

title_exterior_remove_barrier_marker_with_identity() {
	local marker="$1" expected_inode="$2" expected_owner="$3" expected_content="$4"
	local expected_uid helper_path
	helper_path="$TITLE_EXTERIOR_EVIDENCE_LOCK_HELPER_DIR/title_exterior_atomic_publish.py"
	expected_uid="$(id -u "$expected_owner" 2>/dev/null || true)"
	[[ "$expected_uid" =~ ^[0-9]+$ ]] || return 1
	python3 - "$helper_path" "$marker" "$expected_inode" "$expected_uid" "$expected_content" <<'PY'
import importlib.util
import pathlib
import sys

helper_path, marker, expected_inode, expected_uid, expected_content = sys.argv[1:]
spec = importlib.util.spec_from_file_location("title_exterior_atomic_publish", helper_path)
module = importlib.util.module_from_spec(spec)
assert spec.loader is not None
spec.loader.exec_module(module)
module.safe_remove_marker(pathlib.Path(marker), expected_inode, int(expected_uid), (expected_content + "\n").encode())
PY
}

title_exterior_wait_barrier_gate() {
	local marker="$1" gate="$2" attempt
	for attempt in $(seq 1 600); do
		if [[ ! -e "$gate" && ! -L "$gate" ]]; then
			title_exterior_remove_barrier_marker "$marker"
			return $?
		fi
		sleep 0.05
	done
	title_exterior_remove_barrier_marker "$marker" || true
	return 1
}

trace_title_exterior_evidence_lock() {
	if [[ -n "${TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_TRACE:-}" ]]; then
		printf '%s pid=%s event=%s\n' "$(date +%s)" "$$" "$1" >>"$TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_TRACE"
	fi
}

validate_title_exterior_evidence_lock_path() {
	local parent canonical_parent base mutex_parent mutex_base
	parent="$(dirname "$TITLE_EXTERIOR_EVIDENCE_LOCK_DIR")"
	base="$(basename "$TITLE_EXTERIOR_EVIDENCE_LOCK_DIR")"
	if [[ "$base" != "tsuri_title_exterior_evidence_publish.lock" || -L "$TITLE_EXTERIOR_EVIDENCE_LOCK_DIR" ]]; then
		echo "外装evidence lock pathが専用名ではありません: $TITLE_EXTERIOR_EVIDENCE_LOCK_DIR" >&2
		return 1
	fi
	canonical_parent="$(cd "$parent" 2>/dev/null && pwd -P)" || {
		echo "外装evidence lock parentを解決できません: $parent" >&2
		return 1
	}
	if [[ "$canonical_parent" != "/private/tmp" && "$canonical_parent" != /private/tmp/tsuri_title_* ]]; then
		echo "外装evidence lock parentがprivate tmp専用範囲外です: $canonical_parent" >&2
		return 1
	fi
	mutex_parent="$(dirname "$TITLE_EXTERIOR_EVIDENCE_LOCK_MUTEX_PATH")"
	mutex_base="$(basename "$TITLE_EXTERIOR_EVIDENCE_LOCK_MUTEX_PATH")"
	[[ "$mutex_base" == "${base}.mutex" && "$mutex_parent" == "$parent" && ! -L "$TITLE_EXTERIOR_EVIDENCE_LOCK_MUTEX_PATH" ]] || {
		echo "外装evidence companion mutex pathがlockと同一の物理parentではありません" >&2
		return 1
	}
}

lock_owner_is_process_ancestor() {
	local owner_pid="$1" current_pid parent_pid
	[[ "$owner_pid" =~ ^[0-9]+$ ]] || return 1
	current_pid="$$"
	while [[ "$current_pid" =~ ^[0-9]+$ && "$current_pid" -gt 1 ]]; do
		[[ "$current_pid" == "$owner_pid" ]] && return 0
		parent_pid="$(ps -o ppid= -p "$current_pid" 2>/dev/null | tr -d ' ' || true)"
		[[ "$parent_pid" =~ ^[0-9]+$ && "$parent_pid" != "$current_pid" ]] || break
		current_pid="$parent_pid"
	done
	return 1
}

lock_matches_owner() {
	local lock_owner_pid
	[[ -f "$TITLE_EXTERIOR_EVIDENCE_LOCK_DIR" && ! -L "$TITLE_EXTERIOR_EVIDENCE_LOCK_DIR" ]] || return 1
	[[ -f "$TITLE_EXTERIOR_EVIDENCE_LOCK_TOKEN_FILE" && ! -L "$TITLE_EXTERIOR_EVIDENCE_LOCK_TOKEN_FILE" ]] || return 1
	/usr/bin/shlock -f "$TITLE_EXTERIOR_EVIDENCE_LOCK_DIR" >/dev/null 2>&1 || return 1
	lock_owner_pid="$(<"$TITLE_EXTERIOR_EVIDENCE_LOCK_DIR")"
	[[ "${TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_PID:-}" == "$lock_owner_pid" ]] || return 1
	[[ "${TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_TOKEN:-}" == "$(<"$TITLE_EXTERIOR_EVIDENCE_LOCK_TOKEN_FILE")" ]] || return 1
	# The inherited owner token is valid only for the owner or a descendant
	# process. A separate process cannot spoof HELD/PID/token environment values.
	lock_owner_is_process_ancestor "$lock_owner_pid"
}

snapshot_title_exterior_evidence_lock() {
	TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_PID="${TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_PID:-}"
	TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_TOKEN="${TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_TOKEN:-}"
	TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_INODE="$(stat -f '%d:%i' "$TITLE_EXTERIOR_EVIDENCE_LOCK_DIR" 2>/dev/null || true)"
	TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_TOKEN_INODE="$(stat -f '%d:%i' "$TITLE_EXTERIOR_EVIDENCE_LOCK_TOKEN_FILE" 2>/dev/null || true)"
	[[ -n "$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_PID" && -n "$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_TOKEN" ]] || return 1
	[[ -n "$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_INODE" && -n "$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_TOKEN_INODE" ]] || return 1
}

rollback_title_exterior_evidence_lock_acquire() {
	local helper_path
	helper_path="$TITLE_EXTERIOR_EVIDENCE_LOCK_HELPER_DIR/title_exterior_atomic_publish.py"
	if python3 "$helper_path" rollback-acquire \
			--lock-path "$TITLE_EXTERIOR_EVIDENCE_LOCK_DIR" \
			--token-path "$TITLE_EXTERIOR_EVIDENCE_LOCK_TOKEN_FILE" \
			--mutex-path "$TITLE_EXTERIOR_EVIDENCE_LOCK_MUTEX_PATH" \
			--owner-pid "$$" >/dev/null; then
		return 0
	fi
	echo "外装evidence lock取得結果のhelper rollbackに失敗しました。lock/tokenを残してrc125にします" >&2
	return 1
}

lock_matches_snapshot() {
	local current_inode current_token_inode
	lock_matches_owner || return 1
	[[ "${TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_PID:-}" == "$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_PID" ]] || return 1
	[[ "${TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_TOKEN:-}" == "$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_TOKEN" ]] || return 1
	current_inode="$(stat -f '%d:%i' "$TITLE_EXTERIOR_EVIDENCE_LOCK_DIR" 2>/dev/null || true)"
	current_token_inode="$(stat -f '%d:%i' "$TITLE_EXTERIOR_EVIDENCE_LOCK_TOKEN_FILE" 2>/dev/null || true)"
	[[ "$current_inode" == "$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_INODE" ]] || return 1
	[[ "$current_token_inode" == "$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_TOKEN_INODE" ]] || return 1
}

acquire_title_exterior_evidence_lock() {
	local attempts=0 acquire_status helper_path acquire_output
	local acquired_first_line acquired_pid acquired_token acquired_inode acquired_token_inode acquired_extra parsed_output
	helper_path="$TITLE_EXTERIOR_EVIDENCE_LOCK_HELPER_DIR/title_exterior_atomic_publish.py"
	validate_title_exterior_evidence_lock_path
	if [[ "${TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_HELD:-0}" == "1" ]] && lock_matches_owner; then
		return 0
	fi
	while true; do
		set +e
		acquire_output="$(python3 "$helper_path" try-acquire \
			--lock-path "$TITLE_EXTERIOR_EVIDENCE_LOCK_DIR" \
			--token-path "$TITLE_EXTERIOR_EVIDENCE_LOCK_TOKEN_FILE" \
			--mutex-path "$TITLE_EXTERIOR_EVIDENCE_LOCK_MUTEX_PATH" \
			--owner-pid "$$")"
		acquire_status=$?
		set -e
		[[ "$acquire_status" == "0" ]] && break
		if [[ "$acquire_status" != "75" ]]; then
			echo "外装evidence publish lockのatomic取得に失敗しました: $TITLE_EXTERIOR_EVIDENCE_LOCK_DIR" >&2
			return 125
		fi
		attempts=$((attempts + 1))
		if [[ "$attempts" -ge 600 ]]; then
			echo "外装evidence publish lockを取得できませんでした: $TITLE_EXTERIOR_EVIDENCE_LOCK_DIR" >&2
			return 1
		fi
		sleep 0.1
	done
	acquired_first_line="${acquire_output%%$'\n'*}"
	IFS=$'\t' read -r acquired_pid acquired_token acquired_inode acquired_token_inode acquired_extra <<<"$acquired_first_line"
	parsed_output="${acquired_pid}"$'\t'"${acquired_token}"$'\t'"${acquired_inode}"$'\t'"${acquired_token_inode}"
	if [[ "$acquired_pid" != "$$" || ! "$acquired_token" =~ ^[0-9a-f]{32}$ || ! "$acquired_inode" =~ ^[0-9]+:[0-9]+$ || ! "$acquired_token_inode" =~ ^[0-9]+:[0-9]+$ ]]; then
		echo "外装evidence lock取得結果のowner/token/inodeが不正です。helper rollbackを実行します" >&2
		rollback_title_exterior_evidence_lock_acquire || true
		return 125
	fi
	TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_PID="$acquired_pid"
	TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_TOKEN="$acquired_token"
	TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_PID="$acquired_pid"
	TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_TOKEN="$acquired_token"
	TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_INODE="$acquired_inode"
	TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_TOKEN_INODE="$acquired_token_inode"
	TITLE_EXTERIOR_EVIDENCE_LOCK_ACQUIRED=1
	if [[ -z "$acquired_extra" && "$parsed_output" == "$acquire_output" ]]; then
		:
	else
		echo "外装evidence lock取得結果は4フィールド固定ではありません。helper rollbackを実行します" >&2
		rollback_title_exterior_evidence_lock_acquire || true
		return 125
	fi
	# A standalone helper may arrive with stale inherited lock variables from a
	# caller that previously owned this path.  Once shlock has granted this
	# process the lock, publish-time checks must use the new local owner/token.
	# Do not overwrite these variables on the valid inherited-owner fast path
	# above: descendants must continue to authenticate the parent owner.
	export TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_HELD=1
	export TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_PID="$TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_PID"
	export TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_TOKEN="$TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_TOKEN"
	if ! trace_title_exterior_evidence_lock acquired; then
		echo "外装evidence lock取得後のtraceに失敗しました。helper経由でreleaseします" >&2
		release_title_exterior_evidence_lock || true
		return 125
	fi
}

release_title_exterior_evidence_lock() {
	local helper_path
	trace_title_exterior_evidence_lock release_attempt
	if [[ "$TITLE_EXTERIOR_EVIDENCE_LOCK_ACQUIRED" != "1" ]]; then
		return 0
	fi
	if [[ -z "$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_PID" || -z "$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_INODE" ]]; then
		snapshot_title_exterior_evidence_lock || {
			echo "外装evidence lock release refused: could not snapshot current owner" >&2
			TITLE_EXTERIOR_EVIDENCE_LOCK_ACQUIRED=0
			return 1
		}
	fi
	if [[ -n "${TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_TRACE:-}" ]]; then
		printf '%s release_snapshot_pid=%s\n' "$(date +%s)" "${TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_PID:-<empty>}" >>"$TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_TRACE"
	fi
	helper_path="$TITLE_EXTERIOR_EVIDENCE_LOCK_HELPER_DIR/title_exterior_atomic_publish.py"
	if ! python3 "$helper_path" release \
			--lock-path "$TITLE_EXTERIOR_EVIDENCE_LOCK_DIR" \
			--token-path "$TITLE_EXTERIOR_EVIDENCE_LOCK_TOKEN_FILE" \
			--mutex-path "$TITLE_EXTERIOR_EVIDENCE_LOCK_MUTEX_PATH" \
			--expected-pid "$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_PID" \
			--expected-token "$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_TOKEN" \
			--expected-inode "$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_INODE" \
			--expected-token-inode "$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_TOKEN_INODE"; then
			echo "外装evidence lock release refused: owner changed before atomic release" >&2
			TITLE_EXTERIOR_EVIDENCE_LOCK_ACQUIRED=0
			return 1
		fi
	trace_title_exterior_evidence_lock released
	TITLE_EXTERIOR_EVIDENCE_LOCK_ACQUIRED=0
}
