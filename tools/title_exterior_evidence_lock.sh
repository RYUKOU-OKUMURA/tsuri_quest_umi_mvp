#!/usr/bin/env bash

# 同一worktreeからの外装evidence publishを直列化する共有lock。
# macOS shlockのlink(2)によるatomic作成とkill(0) stale判定を使う。
# SIGKILL自体のbatch atomicityは保証せず、通常失敗・割り込みは呼び出し側の
# rollbackと組み合わせて扱う。

TITLE_EXTERIOR_EVIDENCE_LOCK_DIR="${TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR:-/private/tmp/tsuri_title_exterior_evidence_publish.lock}"
TITLE_EXTERIOR_EVIDENCE_LOCK_ACQUIRED=0
TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_PID=""
TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_TOKEN=""
TITLE_EXTERIOR_EVIDENCE_LOCK_TOKEN_FILE="${TITLE_EXTERIOR_EVIDENCE_LOCK_DIR}.owner_token"
TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_PID=""
TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_TOKEN=""
TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_INODE=""
TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_TOKEN_INODE=""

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

trace_title_exterior_evidence_lock() {
	if [[ -n "${TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_TRACE:-}" ]]; then
		printf '%s pid=%s event=%s\n' "$(date +%s)" "$$" "$1" >>"$TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_TRACE"
	fi
}

validate_title_exterior_evidence_lock_path() {
	local parent canonical_parent base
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
	TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_INODE="$(stat -f '%i' "$TITLE_EXTERIOR_EVIDENCE_LOCK_DIR" 2>/dev/null || true)"
	TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_TOKEN_INODE="$(stat -f '%i' "$TITLE_EXTERIOR_EVIDENCE_LOCK_TOKEN_FILE" 2>/dev/null || true)"
	[[ -n "$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_PID" && -n "$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_TOKEN" ]] || return 1
	[[ -n "$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_INODE" && -n "$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_TOKEN_INODE" ]] || return 1
}

lock_matches_snapshot() {
	local current_inode current_token_inode
	lock_matches_owner || return 1
	[[ "${TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_PID:-}" == "$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_PID" ]] || return 1
	[[ "${TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_TOKEN:-}" == "$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_TOKEN" ]] || return 1
	current_inode="$(stat -f '%i' "$TITLE_EXTERIOR_EVIDENCE_LOCK_DIR" 2>/dev/null || true)"
	current_token_inode="$(stat -f '%i' "$TITLE_EXTERIOR_EVIDENCE_LOCK_TOKEN_FILE" 2>/dev/null || true)"
	[[ "$current_inode" == "$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_INODE" ]] || return 1
	[[ "$current_token_inode" == "$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_TOKEN_INODE" ]] || return 1
}

acquire_title_exterior_evidence_lock() {
	local attempts=0 token_tmp
	validate_title_exterior_evidence_lock_path
	if [[ "${TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_HELD:-0}" == "1" ]] && lock_matches_owner; then
		return 0
	fi
	while ! /usr/bin/shlock -p "$$" -f "$TITLE_EXTERIOR_EVIDENCE_LOCK_DIR" >/dev/null 2>&1; do
		attempts=$((attempts + 1))
		if [[ "$attempts" -ge 600 ]]; then
			echo "外装evidence publish lockを取得できませんでした: $TITLE_EXTERIOR_EVIDENCE_LOCK_DIR" >&2
			return 1
		fi
		sleep 0.1
	done
	TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_PID="$$"
	TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_TOKEN="$$-$(date +%s)-${RANDOM:-0}"
	# A standalone helper may arrive with stale inherited lock variables from a
	# caller that previously owned this path.  Once shlock has granted this
	# process the lock, publish-time checks must use the new local owner/token.
	# Do not overwrite these variables on the valid inherited-owner fast path
	# above: descendants must continue to authenticate the parent owner.
	export TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_HELD=1
	export TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_PID="$TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_PID"
	export TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_TOKEN="$TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_TOKEN"
	token_tmp="$(mktemp "${TITLE_EXTERIOR_EVIDENCE_LOCK_TOKEN_FILE}.XXXXXX")"
	printf '%s\n' "$TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_TOKEN" >"$token_tmp"
	mv -f "$token_tmp" "$TITLE_EXTERIOR_EVIDENCE_LOCK_TOKEN_FILE"
	TITLE_EXTERIOR_EVIDENCE_LOCK_ACQUIRED=1
	trace_title_exterior_evidence_lock acquired
}

release_title_exterior_evidence_lock() {
	local owner token
	trace_title_exterior_evidence_lock release_attempt
	if [[ "$TITLE_EXTERIOR_EVIDENCE_LOCK_ACQUIRED" != "1" || ! -f "$TITLE_EXTERIOR_EVIDENCE_LOCK_DIR" ]]; then
		return 0
	fi
	owner="$(cat "$TITLE_EXTERIOR_EVIDENCE_LOCK_DIR" 2>/dev/null || true)"
	token="$(cat "$TITLE_EXTERIOR_EVIDENCE_LOCK_TOKEN_FILE" 2>/dev/null || true)"
	if [[ -n "${TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_TRACE:-}" ]]; then
		printf '%s owner=%s expected_pid=%s token_match=%s\n' "$(date +%s)" "$owner" "${TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_PID:-<empty>}" "$([[ "$token" == "$TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_TOKEN" ]] && printf yes || printf no)" >>"$TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_TRACE"
	fi
	if [[ "$owner" == "${TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_PID:-$$}" && "$token" == "$TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_TOKEN" ]]; then
		trace_title_exterior_evidence_lock released
		if [[ -f "$TITLE_EXTERIOR_EVIDENCE_LOCK_TOKEN_FILE" ]]; then
			unlink "$TITLE_EXTERIOR_EVIDENCE_LOCK_TOKEN_FILE"
		fi
		if [[ -f "$TITLE_EXTERIOR_EVIDENCE_LOCK_DIR" ]]; then
			unlink "$TITLE_EXTERIOR_EVIDENCE_LOCK_DIR"
		fi
	fi
	TITLE_EXTERIOR_EVIDENCE_LOCK_ACQUIRED=0
}
