#!/usr/bin/env bash
set -euo pipefail

# A failed capture must not publish a partially refreshed before/after batch.
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1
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
fixture_root="$(mktemp -d /private/tmp/tsuri_title_exterior_same_state_contractXXXXXX)"
fixture_root_created=1
export TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$fixture_root"
mutation_worktree="$fixture_root/mutation_worktree"
fake_godot="$fixture_root/fake_godot"
evidence_dir="$mutation_worktree/docs/qa/evidence/title"
fixture_png="$evidence_dir/2026-07-27_u04_before_normal.png"
export TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR="$fixture_root/tsuri_title_exterior_evidence_publish.lock"
source "$ROOT/tools/title_exterior_evidence_lock.sh"
states=(normal empty occupied 3slot difficulty overwrite storage_blocked invalid_artifact)
tracked_paths=()
for state in "${states[@]}"; do
	tracked_paths+=(
		"$evidence_dir/2026-07-27_u04_before_${state}.png"
		"$evidence_dir/2026-07-27_u04_after_${state}.png"
		"$evidence_dir/2026-07-27_u04_before_after_${state}.png"
		"$evidence_dir/2026-07-27_u04_shrink_${state}.png"
	)
done
tracked_paths+=("$evidence_dir/2026-07-27_u04_same_state_capture_manifest.txt")
before_hashes="$fixture_root/before_hashes.txt"
after_hashes="$fixture_root/after_hashes.txt"
publish_dirs_before="$fixture_root/publish_dirs_before.txt"
publish_dirs_after="$fixture_root/publish_dirs_after.txt"
transaction_dirs_before="$fixture_root/transaction_dirs_before.txt"
transaction_dirs_after="$fixture_root/transaction_dirs_after.txt"
transaction_parent="$fixture_root/transactions"
parallel_trace="$fixture_root/parallel_lock.trace"
parallel_worktree_a="$fixture_root/parallel_worktree_a"
parallel_worktree_b="$fixture_root/parallel_worktree_b"
dirty_marker="$mutation_worktree/.title_exterior_same_state_capture_contract_dirty"
provenance_worktree="$fixture_root/provenance_worktree"
invalid_pause_marker=""
invalid_pause_marker_preexisting=0
invalid_pause_marker_inode=""
invalid_pause_marker_owner=""
invalid_pause_parent=""
cleanup() {
	local exit_status="$?" worktree_cleanup_failed=0
	trap - EXIT HUP INT TERM
	trap '' HUP INT TERM
	if [[ -e "$dirty_marker" ]]; then
		unlink "$dirty_marker"
	fi
	if [[ "$invalid_pause_marker_preexisting" == "0" && -n "$invalid_pause_marker" && -n "$invalid_pause_marker_inode" && -e "$invalid_pause_marker" && ! -L "$invalid_pause_marker" && -f "$invalid_pause_marker" ]]; then
		current_inode="$(stat -f '%i' "$invalid_pause_marker" 2>/dev/null || true)"
		current_owner="$(stat -f '%Su' "$invalid_pause_marker" 2>/dev/null || true)"
		if [[ "$current_inode" == "$invalid_pause_marker_inode" && "$current_owner" == "$invalid_pause_marker_owner" && "$current_owner" == "$(id -un)" ]]; then
			unlink "$invalid_pause_marker"
		fi
	fi
	if [[ -n "$invalid_pause_parent" && -d "$invalid_pause_parent" && ! -L "$invalid_pause_parent" ]]; then
		find "$invalid_pause_parent" -depth -delete
	fi
	if [[ -d "$provenance_worktree" ]]; then
		if ! git -C "$ROOT" worktree remove --force "$provenance_worktree" >/dev/null 2>&1; then
			worktree_cleanup_failed=1
			echo "same-state contract could not remove provenance worktree; retaining fixture root: $provenance_worktree" >&2
		fi
	fi
	for worktree in "$mutation_worktree" "$parallel_worktree_a" "$parallel_worktree_b"; do
		if [[ -d "$worktree" ]]; then
			if ! git -C "$ROOT" worktree remove --force "$worktree" >/dev/null 2>&1; then
				worktree_cleanup_failed=1
				echo "same-state contract could not remove fixture worktree; retaining fixture root: $worktree" >&2
			fi
		fi
	done
	if [[ "$worktree_cleanup_failed" == "0" && -d "$fixture_root" ]]; then
		find "$fixture_root" -depth -delete
	elif [[ "$worktree_cleanup_failed" == "1" ]]; then
		echo "same-state contract fixture root retained for worktree recovery: $fixture_root" >&2
		exit_status=125
	fi
	if [[ "$exit_status" == "0" ]]; then
		echo "title_exterior_same_state_capture_contract: failed capture leaves tracked before/after hashes unchanged"
	fi
	exit "$exit_status"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

mkdir -p "$transaction_parent"
export TSURI_TITLE_EXTERIOR_TRANSACTION_PARENT="$transaction_parent"

# Every fixture that can publish evidence runs in its own clean detached
# worktree. The main checkout is a read-only subject of this contract.
git -C "$ROOT" worktree add --detach "$mutation_worktree" HEAD >/dev/null

# The real checkout may not use an external fixture lock even when the caller
# supplies the isolated-fixture flag. Only a copied worktree inside that root
# may use the alternate lock.
set +e
TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR="$fixture_root/real_repo_alternate.lock" \
	"$ROOT/tools/title_exterior_same_state_capture.sh" >"$fixture_root/real_repo_override_rejected.log" 2>&1
real_repo_override_status=$?
set -e
[[ "$real_repo_override_status" == "125" ]] || { echo "real repository accepted external fixture lock" >&2; exit 1; }
rg -q 'cannot override the production evidence lock path' "$fixture_root/real_repo_override_rejected.log"

same_state_repo_symlink="$fixture_root/repo_symlink"
ln -s "$ROOT" "$same_state_repo_symlink"
set +e
TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR="$fixture_root/symlink_lock/tsuri_title_exterior_evidence_publish.lock" \
	"$same_state_repo_symlink/tools/title_exterior_same_state_capture.sh" >"$fixture_root/symlink_repo_rejected.log" 2>&1
same_state_symlink_status=$?
set -e
[[ "$same_state_symlink_status" == "125" ]] || { echo "symlinked same-state repository accepted an isolated lock override" >&2; exit 1; }
rg -q 'cannot override the production evidence lock path' "$fixture_root/symlink_repo_rejected.log"

main_tracked_paths=()
for state in "${states[@]}"; do
	main_tracked_paths+=(
		"$ROOT/docs/qa/evidence/title/2026-07-27_u04_before_${state}.png"
		"$ROOT/docs/qa/evidence/title/2026-07-27_u04_after_${state}.png"
		"$ROOT/docs/qa/evidence/title/2026-07-27_u04_before_after_${state}.png"
		"$ROOT/docs/qa/evidence/title/2026-07-27_u04_shrink_${state}.png"
	)
done
main_tracked_paths+=("$ROOT/docs/qa/evidence/title/2026-07-27_u04_same_state_capture_manifest.txt")
main_before_hashes="$fixture_root/main_before_hashes.txt"
for target in "${main_tracked_paths[@]}"; do
	shasum -a 256 "$target"
done >"$main_before_hashes"

find "$evidence_dir" -maxdepth 1 -type d -name '.u04_same_state_publish.*' -print | sort >"$publish_dirs_before"

for target in "${tracked_paths[@]}"; do
	shasum -a 256 "$target"
done >"$before_hashes"

cat >"$fake_godot" <<'FAKE_GODOT'
#!/usr/bin/env bash
set -euo pipefail
if [[ " $* " == *" --import "* ]]; then
	exit 0
fi
if [[ "${TSURI_TITLE_PREVIEW_MODE-}" == "occupied" ]]; then
	if [[ "${TSURI_TITLE_EXTERIOR_CONTRACT_MODE-}" != "mid_publish" ]]; then
	echo "intentional occupied capture failure" >&2
	exit 41
	fi
fi
cp "$TSURI_TITLE_EXTERIOR_CONTRACT_PNG" "$TSURI_TITLE_PREVIEW_OUT"
if [[ -n "${TSURI_TITLE_EXTERIOR_CONTRACT_TAG:-}" ]]; then
	printf '%s\n' "$TSURI_TITLE_EXTERIOR_CONTRACT_TAG" >>"$TSURI_TITLE_PREVIEW_OUT"
fi
FAKE_GODOT
chmod +x "$fake_godot"

# A dirty after worktree must fail before any capture or publish operation.
touch "$dirty_marker"
set +e
GODOT_BIN="$fake_godot" "$mutation_worktree/tools/title_exterior_same_state_capture.sh" >"$fixture_root/dirty.log" 2>&1
dirty_status=$?
set -e
if [[ "$dirty_status" == "0" ]]; then
	echo "dirty worktree fixture unexpectedly succeeded" >&2
	exit 1
fi
rg -q 'requires a clean after worktree' "$fixture_root/dirty.log"
unlink "$dirty_marker"

# Pause hooks are test-only files, but an environment override must not be
# able to truncate an arbitrary path or wait on a symlink. Both invalid forms
# must fail before any evidence transaction is created.
invalid_pause_parent="$(mktemp -d /private/var/tmp/tsuri_title_exterior_invalid_pause.XXXXXX)"
[[ -d "$invalid_pause_parent" && ! -L "$invalid_pause_parent" ]] || {
	echo "invalid pause marker parent is not a physical directory" >&2
	exit 1
}
invalid_pause_marker="$invalid_pause_parent/marker"
[[ ! -e "$invalid_pause_marker" && ! -L "$invalid_pause_marker" ]] || {
	invalid_pause_marker_preexisting=1
	echo "invalid pause marker fixture path unexpectedly exists" >&2
	exit 1
}
set +e
TSURI_TITLE_EXTERIOR_PAUSE_BEFORE_PUBLISH_MARKER="$invalid_pause_marker" \
	"$mutation_worktree/tools/title_exterior_same_state_capture.sh" >"$fixture_root/invalid_marker.log" 2>&1
invalid_marker_status=$?
set -e
[[ "$invalid_marker_status" != "0" ]] || { echo "invalid pause marker path unexpectedly succeeded" >&2; exit 1; }
rg -q 'pause marker path is outside private tmp|requires an owned physical fixture root' "$fixture_root/invalid_marker.log"
if [[ -e "$invalid_pause_marker" && ! -L "$invalid_pause_marker" && -f "$invalid_pause_marker" ]]; then
	invalid_pause_marker_inode="$(stat -f '%i' "$invalid_pause_marker")"
	invalid_pause_marker_owner="$(stat -f '%Su' "$invalid_pause_marker")"
fi
[[ ! -e "$invalid_pause_marker" ]] || { echo "invalid pause marker was created" >&2; exit 1; }

direct_pause_marker="/private/tmp/tsuri_title_direct_pause_marker_${fixture_root##*/}"
traversal_pause_marker="$fixture_root/../tsuri_title_traversal_pause_marker_${fixture_root##*/}"
[[ ! -e "$direct_pause_marker" && ! -L "$direct_pause_marker" && ! -e "$traversal_pause_marker" && ! -L "$traversal_pause_marker" ]] || {
	echo "pause marker scope fixture path unexpectedly exists" >&2
	exit 1
}
for invalid_pause_path in "$direct_pause_marker" "$traversal_pause_marker"; do
	set +e
	TSURI_TITLE_EXTERIOR_PAUSE_BEFORE_PUBLISH_MARKER="$invalid_pause_path" \
		"$mutation_worktree/tools/title_exterior_same_state_capture.sh" >"$fixture_root/invalid_pause_scope.log" 2>&1
	invalid_pause_scope_status=$?
	set -e
	[[ "$invalid_pause_scope_status" != "0" ]] || { echo "shared/traversal pause marker unexpectedly succeeded" >&2; exit 1; }
	rg -q 'pause marker path is outside private tmp|requires an owned physical fixture root|direct child' "$fixture_root/invalid_pause_scope.log"
	[[ ! -e "$invalid_pause_path" ]] || { echo "invalid pause scope marker was created" >&2; exit 1; }
done

invalid_pause_gate="$fixture_root/pause_gate_target"
invalid_pause_gate_link="$fixture_root/pause_gate_symlink"
: >"$invalid_pause_gate"
ln -s "$invalid_pause_gate" "$invalid_pause_gate_link"
set +e
TSURI_TITLE_EXTERIOR_PAUSE_BEFORE_PUBLISH_GATE="$invalid_pause_gate_link" \
	"$mutation_worktree/tools/title_exterior_same_state_capture.sh" >"$fixture_root/invalid_gate.log" 2>&1
invalid_gate_status=$?
set -e
[[ "$invalid_gate_status" != "0" ]] || { echo "symlink pause gate unexpectedly succeeded" >&2; exit 1; }
rg -q 'pause gate must be a regular non-symlink file' "$fixture_root/invalid_gate.log"
unlink "$invalid_pause_gate_link"
unlink "$invalid_pause_gate"

# Late-writer negative: an inherited child must revalidate the owner/token
# immediately before every publish move. Releasing the parent lock while the
# child is paused must cause rollback and leave every target byte-identical.
late_pause_marker="$fixture_root/late_pause_marker"
late_pause_gate="$fixture_root/late_pause_gate"
: >"$late_pause_gate"
late_before_hashes="$fixture_root/late_before_hashes.txt"
for target in "${tracked_paths[@]}"; do
	shasum -a 256 "$target"
done >"$late_before_hashes"
acquire_title_exterior_evidence_lock
export TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_HELD=1
export TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_PID="$TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_PID"
export TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_TOKEN="$TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_TOKEN"
set +e
TSURI_TITLE_EXTERIOR_CONTRACT_MODE=mid_publish \
GODOT_BIN="$fake_godot" TSURI_TITLE_EXTERIOR_CONTRACT_PNG="$fixture_png" \
TSURI_TITLE_EXTERIOR_PAUSE_BEFORE_PUBLISH_MARKER="$late_pause_marker" \
TSURI_TITLE_EXTERIOR_PAUSE_BEFORE_PUBLISH_GATE="$late_pause_gate" \
	"$mutation_worktree/tools/title_exterior_same_state_capture.sh" >"$fixture_root/late_writer.log" 2>&1 &
late_writer_pid=$!
for _attempt in $(seq 1 300); do
	if [[ -e "$late_pause_marker" ]]; then
		break
	fi
	sleep 0.05
done
late_marker_ready=0
[[ -e "$late_pause_marker" ]] && late_marker_ready=1
release_title_exterior_evidence_lock
[[ "$late_marker_ready" == "1" ]] || {
	echo "late-writer fixture did not reach publish pause" >&2
	cat "$fixture_root/late_writer.log" >&2 || true
	release_title_exterior_evidence_lock
	kill -KILL "$late_writer_pid" 2>/dev/null || true
	wait "$late_writer_pid" 2>/dev/null || true
	exit 1
}
# Replace the owned marker while the child is paused. Cleanup must detect the
# inode/content change and leave this unrelated sentinel untouched.
unlink "$late_pause_marker"
printf 'replacement-sentinel\n' >"$late_pause_marker"
unlink "$late_pause_gate"
late_writer_status=0
wait "$late_writer_pid" || late_writer_status=$?
set -e
[[ "$late_writer_status" == "125" ]] || {
	echo "late-writer child unexpectedly published after parent lock release" >&2
	exit 1
}
rg -q '^same-state publish refused: evidence lock owner/token/inode is no longer valid$' "$fixture_root/late_writer.log"
rg -q '^replacement-sentinel$' "$late_pause_marker"
for target in "${tracked_paths[@]}"; do
	shasum -a 256 "$target"
done >"$fixture_root/late_after_hashes.txt"
cmp -s "$late_before_hashes" "$fixture_root/late_after_hashes.txt"
[[ ! -e "$TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR" && ! -e "${TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR}.owner_token" ]] || {
	echo "late-writer fixture left evidence lock residue" >&2
	exit 1
}
late_recovery_root="$(sed -n 's/.*preserving recovery transaction root: //p' "$fixture_root/late_writer.log" | tail -1 || true)"
if [[ -n "$late_recovery_root" && -d "$late_recovery_root" ]]; then
	find "$late_recovery_root" -depth -delete
fi

# Barrier after the first publish lock check: the old writer must re-check
# before its first mv after a new owner has published a complete batch.
after_check_marker="$fixture_root/after_publish_check.marker"
after_check_gate="$fixture_root/after_publish_check.gate"
: >"$after_check_gate"
acquire_title_exterior_evidence_lock
export TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_HELD=1
export TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_PID="$TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_PID"
export TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_TOKEN="$TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_TOKEN"
set +e
TSURI_TITLE_EXTERIOR_CONTRACT_MODE=mid_publish \
GODOT_BIN="$fake_godot" TSURI_TITLE_EXTERIOR_CONTRACT_PNG="$fixture_png" \
TSURI_TITLE_EXTERIOR_PUBLISH_AFTER_CHECK_MARKER="$after_check_marker" \
TSURI_TITLE_EXTERIOR_PUBLISH_AFTER_CHECK_GATE="$after_check_gate" \
	"$mutation_worktree/tools/title_exterior_same_state_capture.sh" >"$fixture_root/after_publish_check_old.log" 2>&1 &
after_check_old_pid=$!
for _attempt in $(seq 1 300); do
	[[ -e "$after_check_marker" ]] && break
	sleep 0.05
done
[[ -e "$after_check_marker" ]] || { echo "same-state after-check barrier was not reached" >&2; kill -KILL "$after_check_old_pid" 2>/dev/null || true; wait "$after_check_old_pid" 2>/dev/null || true; exit 1; }
release_title_exterior_evidence_lock
(
	set -euo pipefail
	unset TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_HELD TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_PID TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_TOKEN
	source "$ROOT/tools/title_exterior_evidence_lock.sh"
	acquire_title_exterior_evidence_lock
	for target in "${tracked_paths[@]}"; do printf 'new-owner-after-check\n' >"$target"; done
	for target in "${tracked_paths[@]}"; do shasum -a 256 "$target"; done >"$fixture_root/after_publish_check_new_hashes.txt"
	release_title_exterior_evidence_lock
) >"$fixture_root/after_publish_check_new.log" 2>&1
unlink "$after_check_gate"
after_check_old_status=0
wait "$after_check_old_pid" || after_check_old_status=$?
set -e
[[ "$after_check_old_status" == "125" ]] || { echo "same-state after-check barrier expected rc125, got $after_check_old_status" >&2; cat "$fixture_root/after_publish_check_old.log" >&2; exit 1; }
rg -q 'publish refused|owner/token/inode changed' "$fixture_root/after_publish_check_old.log"
for target in "${tracked_paths[@]}"; do rg -q '^new-owner-after-check$' "$target" || exit 1; done
cmp -s "$fixture_root/after_publish_check_new_hashes.txt" <(for target in "${tracked_paths[@]}"; do shasum -a 256 "$target"; done)
after_check_recovery_root="$(sed -n 's/.*preserving recovery transaction root: //p' "$fixture_root/after_publish_check_old.log" | tail -1 || true)"
[[ -n "$after_check_recovery_root" && -d "$after_check_recovery_root/backup" ]] || { echo "same-state after-check barrier did not retain recovery" >&2; exit 1; }
[[ ! -e "$TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR" && ! -e "${TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR}.owner_token" ]] || exit 1
acquire_title_exterior_evidence_lock
git -C "$mutation_worktree" restore -- docs/qa/evidence/title
release_title_exterior_evidence_lock
find "$after_check_recovery_root" -depth -delete

# True rollback race: the old child has a transaction/backup, the parent lock
# is released, and a new owner publishes every canonical target before the old
# child is allowed to clean up. The old cleanup must retain recovery data
# rather than clobbering the new owner's batch.
conflict_pause_marker="$fixture_root/conflict_pause_marker"
conflict_pause_gate="$fixture_root/conflict_pause_gate"
: >"$conflict_pause_gate"
conflict_baseline_dir="$fixture_root/conflict_baseline"
mkdir -p "$conflict_baseline_dir"
for target in "${tracked_paths[@]}"; do
	cp "$target" "$conflict_baseline_dir/${target##*/}"
done
conflict_before_baseline_hashes="$fixture_root/conflict_baseline_hashes.txt"
for target in "${tracked_paths[@]}"; do shasum -a 256 "$target"; done >"$conflict_before_baseline_hashes"
conflict_before_new_owner="$fixture_root/conflict_new_owner_hashes.txt"
acquire_title_exterior_evidence_lock
export TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_HELD=1
export TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_PID="$TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_PID"
export TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_TOKEN="$TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_TOKEN"
set +e
TSURI_TITLE_EXTERIOR_CONTRACT_MODE=mid_publish \
GODOT_BIN="$fake_godot" TSURI_TITLE_EXTERIOR_CONTRACT_PNG="$fixture_png" \
TSURI_TITLE_EXTERIOR_PAUSE_BEFORE_PUBLISH_MARKER="$conflict_pause_marker" \
TSURI_TITLE_EXTERIOR_PAUSE_BEFORE_PUBLISH_GATE="$conflict_pause_gate" \
	"$mutation_worktree/tools/title_exterior_same_state_capture.sh" >"$fixture_root/conflict_old_writer.log" 2>&1 &
conflict_old_pid=$!
for _attempt in $(seq 1 300); do
	[[ -e "$conflict_pause_marker" ]] && break
	sleep 0.05
done
[[ -e "$conflict_pause_marker" ]] || { echo "stale rollback fixture did not reach publish pause" >&2; kill -KILL "$conflict_old_pid" 2>/dev/null || true; wait "$conflict_old_pid" 2>/dev/null || true; exit 1; }
release_title_exterior_evidence_lock
conflict_new_owner_log="$fixture_root/conflict_new_owner.log"
(
	set -euo pipefail
	unset TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_HELD TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_PID TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_TOKEN
	source "$ROOT/tools/title_exterior_evidence_lock.sh"
	acquire_title_exterior_evidence_lock
	snapshot_title_exterior_evidence_lock
	lock_matches_snapshot
	printf 'owner_pid=%s\nowner_token=%s\nlock_inode=%s\ntoken_inode=%s\n' \
		"$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_PID" "$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_TOKEN" \
		"$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_INODE" "$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_TOKEN_INODE" \
		>"$fixture_root/conflict_new_owner_identity.txt"
	for target in "${tracked_paths[@]}"; do
		printf 'new-owner-publish\n' >"$target"
	done
	for target in "${tracked_paths[@]}"; do
		shasum -a 256 "$target"
	done >"$conflict_before_new_owner"
	release_title_exterior_evidence_lock
) >"$conflict_new_owner_log" 2>&1
unlink "$conflict_pause_gate"
conflict_old_status=0
wait "$conflict_old_pid" || conflict_old_status=$?
set -e
[[ "$conflict_old_status" == "125" ]] || { echo "stale rollback fixture expected rc125, got $conflict_old_status" >&2; cat "$fixture_root/conflict_old_writer.log" >&2; exit 1; }
rg -q 'rollback refused|owner/token/inode changed' "$fixture_root/conflict_old_writer.log"
for target in "${tracked_paths[@]}"; do
	rg -q '^new-owner-publish$' "$target" || { echo "stale rollback clobbered new-owner target: $target" >&2; exit 1; }
done
cmp -s "$conflict_before_new_owner" <(for target in "${tracked_paths[@]}"; do shasum -a 256 "$target"; done)
conflict_recovery_root="$(sed -n 's/.*preserving recovery transaction root: //p' "$fixture_root/conflict_old_writer.log" | tail -1 || true)"
[[ -n "$conflict_recovery_root" && -d "$conflict_recovery_root/backup" ]] || {
	echo "stale rollback fixture did not retain recovery backup" >&2
	cat "$fixture_root/conflict_old_writer.log" >&2
	exit 1
}
[[ "$(find "$conflict_recovery_root/backup" -maxdepth 1 -type f | wc -l | tr -d ' ')" == "33" ]] || {
	echo "stale rollback recovery backup is incomplete" >&2
	exit 1
}
for target in "${tracked_paths[@]}"; do
	cmp -s "$conflict_baseline_dir/${target##*/}" "$conflict_recovery_root/backup/${target##*/}" || {
		echo "stale rollback recovery backup differs from pre-conflict bytes: $target" >&2
		exit 1
	}
done
[[ -s "$fixture_root/conflict_new_owner_identity.txt" ]] || { echo "new owner identity marker missing" >&2; exit 1; }
[[ ! -e "$TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR" && ! -e "${TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR}.owner_token" ]] || { echo "stale rollback fixture left lock residue" >&2; exit 1; }
# Restore only this disposable worktree's evidence before the independent
# failure/provenance cases; the main checkout remains read-only throughout.
acquire_title_exterior_evidence_lock
lock_matches_owner
git -C "$mutation_worktree" restore -- docs/qa/evidence/title
release_title_exterior_evidence_lock
find "$conflict_recovery_root" -depth -delete

# Positive provenance fixture: run the real helper in a clean temporary
# worktree, then inspect the manifest it actually emitted.
provenance_fake_godot="$fixture_root/provenance_fake_godot"
cat >"$provenance_fake_godot" <<'FAKE_PROVENANCE_GODOT'
#!/usr/bin/env bash
set -euo pipefail
if [[ " $* " == *" --import "* ]]; then
	exit 0
fi
cp "$TSURI_TITLE_EXTERIOR_CONTRACT_PNG" "$TSURI_TITLE_PREVIEW_OUT"
FAKE_PROVENANCE_GODOT
chmod +x "$provenance_fake_godot"
git -C "$ROOT" worktree add --detach "$provenance_worktree" HEAD >/dev/null
provenance_head="$(git -C "$provenance_worktree" rev-parse --verify HEAD^{commit})"
provenance_tree="$(git -C "$provenance_worktree" rev-parse --verify HEAD^{tree})"
provenance_fixture_png="$provenance_worktree/docs/qa/evidence/title/2026-07-27_u04_before_normal.png"
GODOT_BIN="$provenance_fake_godot" TSURI_TITLE_EXTERIOR_CONTRACT_PNG="$provenance_fixture_png" \
	"$provenance_worktree/tools/title_exterior_same_state_capture.sh" >"$fixture_root/provenance.log" 2>&1
positive_manifest="$provenance_worktree/docs/qa/evidence/title/2026-07-27_u04_same_state_capture_manifest.txt"
rg -q "^after_head=$provenance_head$" "$positive_manifest"
rg -q "^after_tree=$provenance_tree$" "$positive_manifest"
rg -q '^after_worktree=clean$' "$positive_manifest"
rg -q '^capture_harness_path=tools/title_preview.gd$' "$positive_manifest"
provenance_harness_blob="$(git -C "$provenance_worktree" hash-object -- "$provenance_worktree/tools/title_preview.gd")"
rg -q "^capture_harness_blob=$provenance_harness_blob$" "$positive_manifest"
rg -q '^capture_source=git archive baseline plus clean after commit tree/runtime; no prior evidence image reused$' "$positive_manifest"
rg -q '^render_determinism=runtime raster byte/pixel determinism is not guaranteed; source/procedure/harness/mtime are fixed and exact saved bytes are bound below$' "$positive_manifest"
saved_png_hash_count="$(sed -n '/^saved_png_sha256_begin$/,/^saved_png_sha256_end$/p' "$positive_manifest" | rg -c '^[^=]+=[0-9a-f]{64}$')"
[[ "$saved_png_hash_count" == "32" ]] || {
	echo "positive provenance manifest has $saved_png_hash_count saved PNG hashes, expected 32" >&2
	exit 1
}
python3 - "$positive_manifest" "$provenance_worktree/docs/qa/evidence/title" <<'PY'
import hashlib
import re
import sys
from pathlib import Path

manifest = Path(sys.argv[1])
evidence_dir = Path(sys.argv[2])
states = ("normal", "empty", "occupied", "3slot", "difficulty", "overwrite", "storage_blocked", "invalid_artifact")
expected = {
    f"2026-07-27_u04_{kind}_{state}.png"
    for state in states
    for kind in ("before", "after", "before_after", "shrink")
}
lines = manifest.read_text(encoding="utf-8").splitlines()
try:
    start = lines.index("saved_png_sha256_begin") + 1
    end = lines.index("saved_png_sha256_end")
except ValueError as exc:
    raise SystemExit(f"missing saved PNG hash block: {exc}")
entries = []
for line in lines[start:end]:
    name, separator, digest = line.partition("=")
    if not separator or not re.fullmatch(r"[0-9a-f]{64}", digest):
        raise SystemExit(f"invalid saved PNG hash line: {line}")
    entries.append((name, digest))
names = [name for name, _ in entries]
if len(entries) != 32 or len(set(names)) != 32:
    raise SystemExit("saved PNG hash block has duplicate or missing entries")
if set(names) != expected:
    raise SystemExit(f"saved PNG hash names differ: {sorted(set(names) ^ expected)}")
for name, expected_digest in entries:
    path = evidence_dir / name
    if not path.is_file() or path.is_symlink():
        raise SystemExit(f"saved PNG path missing or symlinked: {path}")
    actual_digest = hashlib.sha256(path.read_bytes()).hexdigest()
    if actual_digest != expected_digest:
        raise SystemExit(f"saved PNG hash mismatch for {name}: {expected_digest} != {actual_digest}")
PY

set +e
GODOT_BIN="$fake_godot" TSURI_TITLE_EXTERIOR_CONTRACT_PNG="$fixture_png" \
	"$mutation_worktree/tools/title_exterior_same_state_capture.sh" >"$fixture_root/run.log" 2>&1
run_status=$?
set -e
if [[ "$run_status" == "0" ]]; then
	echo "failed capture fixture unexpectedly succeeded" >&2
	cat "$fixture_root/run.log" >&2
	exit 1
fi

for target in "${tracked_paths[@]}"; do
	shasum -a 256 "$target"
done >"$after_hashes"
cmp -s "$before_hashes" "$after_hashes"
find "$evidence_dir" -maxdepth 1 -type d -name '.u04_same_state_publish.*' -print | sort >"$publish_dirs_after"
if ! cmp -s "$publish_dirs_before" "$publish_dirs_after"; then
	echo "failed capture fixture changed the pre-existing publish directory set" >&2
	exit 1
fi

# Inject a failure after several target moves. The transaction must restore the
# complete before/after/comparison/manifest batch, not only pre-publish failures.
find "$transaction_parent" -maxdepth 1 -type d -name 'tsuri_title_exterior_same_state_transaction.*' -print | sort >"$transaction_dirs_before"
set +e
TSURI_TITLE_EXTERIOR_CONTRACT_MODE=mid_publish TSURI_TITLE_EXTERIOR_FAIL_AFTER_PUBLISH_MOVES=5 \
GODOT_BIN="$fake_godot" TSURI_TITLE_EXTERIOR_CONTRACT_PNG="$fixture_png" \
	"$mutation_worktree/tools/title_exterior_same_state_capture.sh" >"$fixture_root/mid_publish.log" 2>&1
mid_publish_status=$?
set -e
if [[ "$mid_publish_status" == "0" ]]; then
	echo "mid-publish failure fixture unexpectedly succeeded" >&2
	cat "$fixture_root/mid_publish.log" >&2
	exit 1
fi
for target in "${tracked_paths[@]}"; do
	shasum -a 256 "$target"
done >"$after_hashes"
cmp -s "$before_hashes" "$after_hashes"
find "$transaction_parent" -maxdepth 1 -type d -name 'tsuri_title_exterior_same_state_transaction.*' -print | sort >"$transaction_dirs_after"
if ! cmp -s "$transaction_dirs_before" "$transaction_dirs_after"; then
	echo "mid-publish failure fixture changed the pre-existing transaction directory set" >&2
	exit 1
fi

# A rollback failure must be loud and retain the complete recovery copy. The
# fixture restores its disposable worktree from that copy before later cases.
rollback_failure_dirs_before="$fixture_root/rollback_failure_dirs_before.txt"
rollback_failure_dirs_after="$fixture_root/rollback_failure_dirs_after.txt"
find "$transaction_parent" -maxdepth 1 -type d -name 'tsuri_title_exterior_same_state_transaction.*' -print | sort >"$rollback_failure_dirs_before"
set +e
TSURI_TITLE_EXTERIOR_CONTRACT_MODE=mid_publish \
TSURI_TITLE_EXTERIOR_ROLLBACK_FAIL=1 TSURI_TITLE_EXTERIOR_FAIL_AFTER_PUBLISH_MOVES=5 \
GODOT_BIN="$fake_godot" TSURI_TITLE_EXTERIOR_CONTRACT_PNG="$fixture_png" \
	"$mutation_worktree/tools/title_exterior_same_state_capture.sh" >"$fixture_root/rollback_failure.log" 2>&1
rollback_failure_status=$?
set -e
[[ "$rollback_failure_status" == "125" ]] || {
	echo "rollback failure fixture expected rc125, got $rollback_failure_status" >&2
	exit 1
}
rg -q 'injected same-state rollback failure' "$fixture_root/rollback_failure.log"
rollback_failure_root="$(find "$transaction_parent" -maxdepth 1 -type d -name 'tsuri_title_exterior_same_state_transaction.*' -print | sort | tail -1)"
[[ -d "$rollback_failure_root/backup" ]] || { echo "rollback failure did not retain backup root" >&2; exit 1; }
[[ "$(find "$rollback_failure_root/backup" -maxdepth 1 -type f | wc -l | tr -d ' ')" == "33" ]] || {
	echo "rollback failure backup is incomplete" >&2
	exit 1
}
rg -q 'preserving recovery transaction root:' "$fixture_root/rollback_failure.log"
for target in "${tracked_paths[@]}"; do
	cp "$rollback_failure_root/backup/${target##*/}" "$target"
done
find "$rollback_failure_root" -depth -delete
for target in "${tracked_paths[@]}"; do
	shasum -a 256 "$target"
done >"$after_hashes"
cmp -s "$before_hashes" "$after_hashes"
find "$transaction_parent" -maxdepth 1 -type d -name 'tsuri_title_exterior_same_state_transaction.*' -print | sort >"$rollback_failure_dirs_after"
if ! cmp -s "$rollback_failure_dirs_before" "$rollback_failure_dirs_after"; then
	echo "rollback failure fixture changed its transaction directory set" >&2
	diff -u "$rollback_failure_dirs_before" "$rollback_failure_dirs_after" >&2 || true
	exit 1
fi

# Rollback's staged restore also has a post-check barrier. A new owner batch
# must survive while the old rollback returns 125 with its recovery root.
rollback_check_marker="$fixture_root/rollback_after_check.marker"
rollback_check_gate="$fixture_root/rollback_after_check.gate"
: >"$rollback_check_gate"
acquire_title_exterior_evidence_lock
export TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_HELD=1
export TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_PID="$TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_PID"
export TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_TOKEN="$TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_TOKEN"
set +e
TSURI_TITLE_EXTERIOR_CONTRACT_MODE=mid_publish TSURI_TITLE_EXTERIOR_FAIL_AFTER_PUBLISH_MOVES=5 \
TSURI_TITLE_EXTERIOR_ROLLBACK_AFTER_CHECK_MARKER="$rollback_check_marker" \
TSURI_TITLE_EXTERIOR_ROLLBACK_AFTER_CHECK_GATE="$rollback_check_gate" \
GODOT_BIN="$fake_godot" TSURI_TITLE_EXTERIOR_CONTRACT_PNG="$fixture_png" \
	"$mutation_worktree/tools/title_exterior_same_state_capture.sh" >"$fixture_root/rollback_after_check_old.log" 2>&1 &
rollback_check_old_pid=$!
for _attempt in $(seq 1 300); do
	[[ -e "$rollback_check_marker" ]] && break
	sleep 0.05
done
[[ -e "$rollback_check_marker" ]] || { echo "rollback after-check barrier was not reached" >&2; kill -KILL "$rollback_check_old_pid" 2>/dev/null || true; wait "$rollback_check_old_pid" 2>/dev/null || true; exit 1; }
release_title_exterior_evidence_lock
(
	set -euo pipefail
	unset TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_HELD TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_PID TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_TOKEN
	source "$ROOT/tools/title_exterior_evidence_lock.sh"
	acquire_title_exterior_evidence_lock
	for target in "${tracked_paths[@]}"; do printf 'new-owner-rollback-check\n' >"$target"; done
	for target in "${tracked_paths[@]}"; do shasum -a 256 "$target"; done >"$fixture_root/rollback_after_check_new_hashes.txt"
	release_title_exterior_evidence_lock
) >"$fixture_root/rollback_after_check_new.log" 2>&1
unlink "$rollback_check_gate"
rollback_check_old_status=0
wait "$rollback_check_old_pid" || rollback_check_old_status=$?
set -e
[[ "$rollback_check_old_status" == "125" ]] || { echo "rollback after-check barrier expected rc125, got $rollback_check_old_status" >&2; cat "$fixture_root/rollback_after_check_old.log" >&2; exit 1; }
for target in "${tracked_paths[@]}"; do rg -q '^new-owner-rollback-check$' "$target" || exit 1; done
cmp -s "$fixture_root/rollback_after_check_new_hashes.txt" <(for target in "${tracked_paths[@]}"; do shasum -a 256 "$target"; done)
rollback_check_recovery_root="$(sed -n 's/.*preserving recovery transaction root: //p' "$fixture_root/rollback_after_check_old.log" | tail -1 || true)"
[[ -n "$rollback_check_recovery_root" && -d "$rollback_check_recovery_root/backup" ]] || exit 1
[[ ! -e "$TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR" && ! -e "${TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR}.owner_token" ]] || exit 1
acquire_title_exterior_evidence_lock
git -C "$mutation_worktree" restore -- docs/qa/evidence/title
release_title_exterior_evidence_lock
find "$rollback_check_recovery_root" -depth -delete

# Two direct same-state runs must be single-writer. The failing run may be
# scheduled before or after success, but its rollback must never erase the
# successful run's final batch.
: >"$parallel_trace"
git -C "$ROOT" worktree add --detach "$parallel_worktree_a" HEAD >/dev/null
git -C "$ROOT" worktree add --detach "$parallel_worktree_b" HEAD >/dev/null
parallel_fixture_png_a="$parallel_worktree_a/docs/qa/evidence/title/2026-07-27_u04_before_normal.png"
parallel_fixture_png_b="$parallel_worktree_b/docs/qa/evidence/title/2026-07-27_u04_before_normal.png"
set +e
TSURI_TITLE_EXTERIOR_CONTRACT_MODE=mid_publish TSURI_TITLE_EXTERIOR_FAIL_AFTER_PUBLISH_MOVES=5 \
TSURI_TITLE_EXTERIOR_CONTRACT_TAG=parallel-failure TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_TRACE="$parallel_trace" \
GODOT_BIN="$fake_godot" TSURI_TITLE_EXTERIOR_CONTRACT_PNG="$parallel_fixture_png_a" \
	"$parallel_worktree_a/tools/title_exterior_same_state_capture.sh" >"$fixture_root/parallel_failure.log" 2>&1 &
parallel_failure_pid=$!
TSURI_TITLE_EXTERIOR_CONTRACT_MODE=mid_publish TSURI_TITLE_EXTERIOR_CONTRACT_TAG=parallel-success \
TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_TRACE="$parallel_trace" \
GODOT_BIN="$fake_godot" TSURI_TITLE_EXTERIOR_CONTRACT_PNG="$parallel_fixture_png_b" \
	"$parallel_worktree_b/tools/title_exterior_same_state_capture.sh" >"$fixture_root/parallel_success.log" 2>&1 &
parallel_success_pid=$!
parallel_failure_status=0
parallel_success_status=0
wait "$parallel_failure_pid" || parallel_failure_status=$?
wait "$parallel_success_pid" || parallel_success_status=$?
set -e
[[ "$parallel_failure_status" != "0" ]] || { echo "parallel failure run unexpectedly succeeded" >&2; exit 1; }
[[ "$parallel_success_status" == "0" ]] || { echo "parallel success run failed: $parallel_success_status" >&2; exit 1; }
awk '
  /event=acquired$/ { acquired++; active++; if (active != 1) exit 1 }
  /event=released$/ { released++; active--; if (active != 0) exit 1 }
  END { if (acquired != 2 || released != 2 || active != 0) exit 1 }
' "$parallel_trace"
rg -q 'parallel-success' "$parallel_worktree_b/docs/qa/evidence/title/2026-07-27_u04_after_normal.png"
[[ ! -e "$TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR" && ! -e "${TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR}.owner_token" ]] || {
	echo "parallel lock residue remains" >&2
	exit 1
}
for target in "${tracked_paths[@]}"; do
	shasum -a 256 "$target"
done >"$after_hashes"
cmp -s "$before_hashes" "$after_hashes"
for target in "${main_tracked_paths[@]}"; do
	shasum -a 256 "$target"
done >"$fixture_root/main_after_hashes.txt"
cmp -s "$main_before_hashes" "$fixture_root/main_after_hashes.txt"
