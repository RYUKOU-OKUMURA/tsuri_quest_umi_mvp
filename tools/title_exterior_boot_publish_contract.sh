#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fixture_root=""
fixture_root_created=0
early_fixture_cleanup() {
	local status="${1:-$?}"
	trap - EXIT HUP INT TERM
	if [[ -d "${fixture_root:-}" && ! -L "${fixture_root:-}" && "${fixture_root_created:-0}" == "1" ]]; then
		find "$fixture_root" -depth -delete
	fi
	exit "$status"
}
early_fixture_signal_cleanup() {
	early_fixture_cleanup "$1"
}
trap early_fixture_cleanup EXIT
trap 'early_fixture_signal_cleanup 129' HUP
trap 'early_fixture_signal_cleanup 130' INT
trap 'early_fixture_signal_cleanup 143' TERM
fixture_root="$(mktemp -d /private/tmp/tsuri_title_exterior_boot_publish_contract.XXXXXX)"
fixture_root_created=1
export TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1
export TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$fixture_root"
export TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR="$fixture_root/tsuri_title_exterior_evidence_publish.lock"
source "$ROOT/tools/title_exterior_evidence_lock.sh"
contract_id="${fixture_root##*/}"
fake_bin="$fixture_root/bin"
fake_home_a="$(mktemp -d /private/tmp/tsuri_title_exterior_boot_capture.contractA.XXXXXX)"
fake_home_b="$(mktemp -d /private/tmp/tsuri_title_exterior_boot_capture.contractB.XXXXXX)"
boot_worktree="$fixture_root/boot_worktree"
mkdir -p "$boot_worktree/tools" "$boot_worktree/docs/qa/evidence/title"
cp "$ROOT/tools/title_exterior_boot_publish.sh" "$boot_worktree/tools/title_exterior_boot_publish.sh"
cp "$ROOT/tools/title_exterior_evidence_lock.sh" "$boot_worktree/tools/title_exterior_evidence_lock.sh"
cp "$ROOT/tools/title_exterior_atomic_publish.py" "$boot_worktree/tools/title_exterior_atomic_publish.py"
chmod +x "$boot_worktree/tools/title_exterior_boot_publish.sh" "$boot_worktree/tools/title_exterior_evidence_lock.sh" "$boot_worktree/tools/title_exterior_atomic_publish.py"
target="$boot_worktree/docs/qa/evidence/title/2026-07-27_u04_boot_splash_runtime.png"
tracked_target="$ROOT/docs/qa/evidence/title/2026-07-27_u04_boot_splash_runtime.png"
tracked_before="$(shasum -a 256 "$tracked_target" | awk '{print $1}')"
cleanup() {
	local exit_status="$?"
	trap - EXIT HUP INT TERM
	trap '' HUP INT TERM
	for path in "${source_a-}" "${source_b-}" "${barrier_source-}"; do
		if [[ -n "$path" && -e "$path" ]]; then unlink "$path"; fi
	done
	for path in "$fake_home_a" "$fake_home_b"; do
		if [[ -d "$path" ]]; then find "$path" -depth -delete; fi
	done
	if [[ -d "$fixture_root" ]]; then find "$fixture_root" -depth -delete; fi
	for suffix in "${suffix_a-}" "${suffix_b-}"; do
		if [[ -n "$suffix" ]]; then
			for path in \
				"/private/tmp/tsuri_title_exterior_boot_splash.${suffix}.png" \
				"/private/tmp/tsuri_title_exterior_boot_capture.${suffix}.log"; do
				if [[ -e "$path" ]]; then unlink "$path"; fi
			done
			find /private/tmp -maxdepth 1 -type d \
				-name "tsuri_title_exterior_window_helper.${suffix}.*" -depth -delete
			find /private/tmp -maxdepth 1 -type d \
				-name "tsuri_title_exterior_boot_frames.${suffix}.*" -depth -delete
		fi
	done
	if [[ "$exit_status" == "0" ]]; then
		echo "title_exterior_boot_publish_contract: parallel default isolation and atomic persist pass"
	fi
	exit "$exit_status"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

mkdir -p "$fake_bin"
cat > "$fake_bin/swiftc" <<'FAKE_SWIFTC'
#!/usr/bin/env bash
set -euo pipefail
output=""
while [[ "$#" -gt 0 ]]; do
  if [[ "$1" == "-o" ]]; then output="$2"; shift 2; else shift; fi
done
[[ -n "$output" ]]
cat > "$output" <<'HELPER'
#!/usr/bin/env bash
printf '4242\n'
HELPER
chmod +x "$output"
FAKE_SWIFTC
cat > "$fake_bin/screencapture" <<'FAKE_SCREEN_CAPTURE'
#!/usr/bin/env bash
set -euo pipefail
target="${!#}"
cp "$TSURI_BOOT_CAPTURE_FIXTURE_PNG" "$target"
FAKE_SCREEN_CAPTURE
cat > "$fake_bin/fake_godot" <<'FAKE_GODOT'
#!/usr/bin/env bash
set -euo pipefail
sleep 0.8
FAKE_GODOT
chmod +x "$fake_bin/swiftc" "$fake_bin/screencapture" "$fake_bin/fake_godot"
cp "$ROOT/assets/product/tsuri_quest_product_splash.png" "$fixture_root/capture.png"

run_capture() {
	local home="$1"
	local log="$2"
	TSURI_BOOT_CAPTURE_HOME="$home" GODOT_BIN="$fake_bin/fake_godot" \
	TSURI_BOOT_CAPTURE_FIXTURE_PNG="$fixture_root/capture.png" PATH="$fake_bin:$PATH" \
	"$ROOT/tools/title_exterior_boot_capture.sh" >"$log" 2>&1
}

suffix_a="${fake_home_a##*/tsuri_title_exterior_boot_capture}"
suffix_b="${fake_home_b##*/tsuri_title_exterior_boot_capture}"
suffix_a="${suffix_a#.}"
suffix_b="${suffix_b#.}"
run_capture "$fake_home_a" "$fixture_root/a.log" & pid_a=$!
run_capture "$fake_home_b" "$fixture_root/b.log" & pid_b=$!
wait "$pid_a"
wait "$pid_b"
for suffix in "$suffix_a" "$suffix_b"; do
	if [[ ! -s "/private/tmp/tsuri_title_exterior_boot_splash.${suffix}.png" ]]; then
		cat "$fixture_root"/*.log >&2 || true
		exit 1
	fi
	test -s "/private/tmp/tsuri_title_exterior_boot_splash.${suffix}.png"
done
test "$(shasum -a 256 "$tracked_target" | awk '{print $1}')" == "$tracked_before"

if TSURI_BOOT_CAPTURE_HOME="$fake_home_a" TSURI_BOOT_CAPTURE_OUTPUT="$tracked_target" \
	GODOT_BIN="$fake_bin/fake_godot" TSURI_BOOT_CAPTURE_FIXTURE_PNG="$fixture_root/capture.png" \
	PATH="$fake_bin:$PATH" "$ROOT/tools/title_exterior_boot_capture.sh" >"$fixture_root/rejected.log" 2>&1; then
	echo "default boot capture accepted tracked output path" >&2
	exit 1
fi
set +e
TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_HELD=0 \
	"$ROOT/tools/title_exterior_boot_publish.sh" "/private/tmp/tsuri_title_exterior_boot_splash.${suffix_a}.png" "$tracked_target" >"$fixture_root/canonical_rejected.log" 2>&1
canonical_publish_status=$?
set -e
[[ "$canonical_publish_status" == "125" ]] || { echo "standalone canonical boot publish expected rc125, got $canonical_publish_status" >&2; exit 1; }
rg -q 'requires the inherited U-04 evidence lock|cannot override the production evidence lock path' "$fixture_root/canonical_rejected.log"
test "$(shasum -a 256 "$tracked_target" | awk '{print $1}')" == "$tracked_before"

boot_repo_symlink="$fixture_root/repo_symlink"
ln -s "$ROOT" "$boot_repo_symlink"
set +e
TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR="$fixture_root/symlink_lock/tsuri_title_exterior_evidence_publish.lock" \
  "$boot_repo_symlink/tools/title_exterior_boot_publish.sh" "/private/tmp/tsuri_title_exterior_boot_splash.${suffix_a}.png" "$boot_repo_symlink/docs/qa/evidence/title/2026-07-27_u04_boot_splash_runtime.png" >"$fixture_root/symlink_repo_rejected.log" 2>&1
boot_symlink_status=$?
set -e
[[ "$boot_symlink_status" == "125" ]] || { echo "symlinked boot repository accepted an isolated lock override" >&2; exit 1; }
rg -q 'rejects a symlink component in the canonical target path|canonical repository boot publish cannot override the production evidence lock path' "$fixture_root/symlink_repo_rejected.log"

alias_target="$ROOT/docs/qa/evidence/title/./2026-07-27_u04_boot_splash_runtime.png"
set +e
TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_HELD=0 \
  "$ROOT/tools/title_exterior_boot_publish.sh" "/private/tmp/tsuri_title_exterior_boot_splash.${suffix_a}.png" "$alias_target" >"$fixture_root/canonical_alias_rejected.log" 2>&1
alias_publish_status=$?
set -e
[[ "$alias_publish_status" == "125" ]] || { echo "equivalent canonical boot path expected rc125, got $alias_publish_status" >&2; exit 1; }
rg -q 'requires the inherited U-04 evidence lock|cannot override the production evidence lock path' "$fixture_root/canonical_alias_rejected.log"
test "$(shasum -a 256 "$tracked_target" | awk '{print $1}')" == "$tracked_before"

printf 'old-evidence\n' > "$target"
acquire_title_exterior_evidence_lock
export TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_HELD=1
export TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_PID="$TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_PID"
export TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_TOKEN="$TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_TOKEN"
"$boot_worktree/tools/title_exterior_boot_publish.sh" \
	"/private/tmp/tsuri_title_exterior_boot_splash.${suffix_a}.png" "$target"
cmp -s "$target" "/private/tmp/tsuri_title_exterior_boot_splash.${suffix_a}.png"
release_title_exterior_evidence_lock
unset TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_HELD TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_PID TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_TOKEN

source_a="/private/tmp/tsuri_title_exterior_boot_splash.${contract_id}.a.png"
source_b="/private/tmp/tsuri_title_exterior_boot_splash.${contract_id}.b.png"
printf 'complete-a\n' > "$source_a"
printf 'complete-b\n' > "$source_b"
run_boot_owned() {
	local source_path="$1" lock_path="$2"
	(
		unset TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_HELD TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_PID TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_TOKEN
		export TITLE_EXTERIOR_EVIDENCE_LOCK_DIR="$lock_path"
		source "$ROOT/tools/title_exterior_evidence_lock.sh"
		acquire_title_exterior_evidence_lock
		"$boot_worktree/tools/title_exterior_boot_publish.sh" "$source_path" "$target"
		release_title_exterior_evidence_lock
	)
}
lock_a="$fixture_root/parallel_a/tsuri_title_exterior_evidence_publish.lock"
lock_b="$fixture_root/parallel_b/tsuri_title_exterior_evidence_publish.lock"
mkdir -p "${lock_a%/*}" "${lock_b%/*}"
run_boot_owned "$source_a" "$lock_a" & publish_a=$!
run_boot_owned "$source_b" "$lock_b" & publish_b=$!
wait "$publish_a"
wait "$publish_b"
if ! cmp -s "$target" "$source_a" && ! cmp -s "$target" "$source_b"; then
	echo "parallel atomic publish produced a partial target" >&2
	exit 1
fi
unlink "$source_a"
unlink "$source_b"

# TOCTOU barrier: the old writer must not replace the canonical target after
# its owner lock is released and a new owner publishes a complete target.
barrier_source="/private/tmp/tsuri_title_exterior_boot_splash.${contract_id}.barrier.png"
barrier_target="$target"
barrier_marker="$fixture_root/barrier_before_replace.marker"
barrier_gate="$fixture_root/barrier_before_replace.gate"
: >"$barrier_gate"
cp "$fixture_root/capture.png" "$barrier_source"
printf 'old-boot-evidence\n' >"$barrier_target"
acquire_title_exterior_evidence_lock
export TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_HELD=1
export TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_PID="$TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_PID"
export TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_TOKEN="$TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_TOKEN"
set +e
TSURI_TITLE_EXTERIOR_BOOT_PUBLISH_BEFORE_REPLACE_MARKER="$barrier_marker" \
TSURI_TITLE_EXTERIOR_BOOT_PUBLISH_BEFORE_REPLACE_GATE="$barrier_gate" \
TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR="$TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR" \
  "$boot_worktree/tools/title_exterior_boot_publish.sh" "$barrier_source" "$barrier_target" >"$fixture_root/barrier_old.log" 2>&1 &
barrier_old_pid=$!
for _attempt in $(seq 1 300); do
	[[ -e "$barrier_marker" ]] && break
	sleep 0.05
done
[[ -e "$barrier_marker" ]] || { echo "boot publish barrier hook was not reached" >&2; kill -KILL "$barrier_old_pid" 2>/dev/null || true; wait "$barrier_old_pid" 2>/dev/null || true; exit 1; }
release_title_exterior_evidence_lock
(
	unset TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_HELD TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_PID TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_TOKEN
	source "$ROOT/tools/title_exterior_evidence_lock.sh"
	acquire_title_exterior_evidence_lock
	printf 'new-boot-owner\n' >"$barrier_target"
	release_title_exterior_evidence_lock
) >"$fixture_root/barrier_new.log" 2>&1
unlink "$barrier_gate"
barrier_status=0
wait "$barrier_old_pid" || barrier_status=$?
set -e
[[ "$barrier_status" == "125" ]] || { echo "boot publish barrier expected rc125, got $barrier_status" >&2; cat "$fixture_root/barrier_old.log" >&2; exit 1; }
rg -q 'pause|lock|refused' "$fixture_root/barrier_old.log"
rg -q '^new-boot-owner$' "$barrier_target"
[[ -n "$(find "$boot_worktree/docs/qa/evidence/title" -maxdepth 1 -name '.title_exterior_boot_publish.*' -print -quit)" ]] || { echo "boot publish lost stale temp recovery" >&2; exit 1; }
[[ ! -e "$TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR" && ! -e "${TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR}.owner_token" ]] || { echo "boot barrier left lock residue" >&2; exit 1; }

# A second barrier is placed after the writer's final pre-replace check. The
# old owner must revalidate after the gate, so a new owner cannot win the
# canonical replace race during that last commit boundary.
after_barrier_source="/private/tmp/tsuri_title_exterior_boot_splash.${contract_id}.after-check.png"
after_barrier_target="$target"
after_barrier_marker="$fixture_root/after_final_check.marker"
after_barrier_gate="$fixture_root/after_final_check.gate"
: >"$after_barrier_gate"
printf 'old-boot-after-check\n' >"$after_barrier_target"
printf 'complete-after-check\n' >"$after_barrier_source"
acquire_title_exterior_evidence_lock
export TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_HELD=1
export TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_PID="$TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_PID"
export TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_TOKEN="$TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_TOKEN"
set +e
TSURI_TITLE_EXTERIOR_BOOT_PUBLISH_AFTER_FINAL_CHECK_MARKER="$after_barrier_marker" \
TSURI_TITLE_EXTERIOR_BOOT_PUBLISH_AFTER_FINAL_CHECK_GATE="$after_barrier_gate" \
TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR="$TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR" \
  "$boot_worktree/tools/title_exterior_boot_publish.sh" "$after_barrier_source" "$after_barrier_target" >"$fixture_root/after_barrier_old.log" 2>&1 &
after_barrier_old_pid=$!
for _attempt in $(seq 1 300); do
	[[ -e "$after_barrier_marker" ]] && break
	sleep 0.05
done
[[ -e "$after_barrier_marker" ]] || { echo "boot final-check barrier hook was not reached" >&2; kill -KILL "$after_barrier_old_pid" 2>/dev/null || true; wait "$after_barrier_old_pid" 2>/dev/null || true; exit 1; }
release_title_exterior_evidence_lock
(
	unset TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_HELD TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_PID TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_TOKEN
	source "$ROOT/tools/title_exterior_evidence_lock.sh"
	acquire_title_exterior_evidence_lock
	printf 'new-boot-after-check\n' >"$after_barrier_target"
	release_title_exterior_evidence_lock
) >"$fixture_root/after_barrier_new.log" 2>&1
unlink "$after_barrier_gate"
after_barrier_status=0
wait "$after_barrier_old_pid" || after_barrier_status=$?
set -e
[[ "$after_barrier_status" == "125" ]] || { echo "boot final-check barrier expected rc125, got $after_barrier_status" >&2; cat "$fixture_root/after_barrier_old.log" >&2; exit 1; }
rg -q 'final-check barrier|evidence lock owner/token/inode is no longer valid|evidence lock owner/token became unavailable before atomic replace' "$fixture_root/after_barrier_old.log" || {
	cat "$fixture_root/after_barrier_old.log" >&2
	exit 1
}
rg -q '^new-boot-after-check$' "$after_barrier_target"
[[ -n "$(find "$boot_worktree/docs/qa/evidence/title" -maxdepth 1 -name '.title_exterior_boot_publish.*' -print -quit)" ]] || { echo "boot final-check barrier lost stale temp recovery" >&2; exit 1; }
[[ ! -e "$TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR" && ! -e "${TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR}.owner_token" ]] || { echo "boot final-check barrier left lock residue" >&2; exit 1; }
