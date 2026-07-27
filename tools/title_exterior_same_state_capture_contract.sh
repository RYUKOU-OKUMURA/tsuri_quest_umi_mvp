#!/usr/bin/env bash
set -euo pipefail

# A failed capture must not publish a partially refreshed before/after batch.
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fixture_root="$(mktemp -d /private/tmp/tsuri_title_exterior_same_state_contractXXXXXX)"
fake_godot="$fixture_root/fake_godot"
fixture_png="$ROOT/docs/qa/evidence/title/2026-07-27_u04_before_normal.png"
evidence_dir="$ROOT/docs/qa/evidence/title"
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
dirty_marker="$ROOT/.title_exterior_same_state_capture_contract_dirty"
provenance_worktree="$fixture_root/provenance_worktree"
cleanup() {
	if [[ -e "$dirty_marker" ]]; then
		unlink "$dirty_marker"
	fi
	if [[ -d "$provenance_worktree" ]]; then
		git -C "$ROOT" worktree remove --force "$provenance_worktree" >/dev/null 2>&1 || true
	fi
	if [[ -d "$fixture_root" ]]; then
		find "$fixture_root" -depth -delete
	fi
}
trap cleanup EXIT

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
FAKE_GODOT
chmod +x "$fake_godot"

# A dirty after worktree must fail before any capture or publish operation.
touch "$dirty_marker"
set +e
GODOT_BIN="$fake_godot" "$ROOT/tools/title_exterior_same_state_capture.sh" >"$fixture_root/dirty.log" 2>&1
dirty_status=$?
set -e
if [[ "$dirty_status" == "0" ]]; then
	echo "dirty worktree fixture unexpectedly succeeded" >&2
	exit 1
fi
rg -q 'requires a clean after worktree' "$fixture_root/dirty.log"
unlink "$dirty_marker"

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
GODOT_BIN="$provenance_fake_godot" TSURI_TITLE_EXTERIOR_CONTRACT_PNG="$fixture_png" \
	"$provenance_worktree/tools/title_exterior_same_state_capture.sh" >"$fixture_root/provenance.log" 2>&1
positive_manifest="$provenance_worktree/docs/qa/evidence/title/2026-07-27_u04_same_state_capture_manifest.txt"
rg -q "^after_head=$provenance_head$" "$positive_manifest"
rg -q "^after_tree=$provenance_tree$" "$positive_manifest"
rg -q '^after_worktree=clean$' "$positive_manifest"
rg -q '^capture_harness_path=tools/title_preview.gd$' "$positive_manifest"
provenance_harness_blob="$(git -C "$provenance_worktree" hash-object -- "$provenance_worktree/tools/title_preview.gd")"
rg -q "^capture_harness_blob=$provenance_harness_blob$" "$positive_manifest"
rg -q '^capture_source=git archive baseline plus clean after commit tree/runtime; no prior evidence image reused$' "$positive_manifest"

set +e
GODOT_BIN="$fake_godot" TSURI_TITLE_EXTERIOR_CONTRACT_PNG="$fixture_png" \
	"$ROOT/tools/title_exterior_same_state_capture.sh" >"$fixture_root/run.log" 2>&1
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
find /private/tmp -maxdepth 1 -type d -name 'tsuri_title_exterior_same_state_transaction.*' -print | sort >"$transaction_dirs_before"
set +e
TSURI_TITLE_EXTERIOR_CONTRACT_MODE=mid_publish TSURI_TITLE_EXTERIOR_FAIL_AFTER_PUBLISH_MOVES=5 \
GODOT_BIN="$fake_godot" TSURI_TITLE_EXTERIOR_CONTRACT_PNG="$fixture_png" \
	"$ROOT/tools/title_exterior_same_state_capture.sh" >"$fixture_root/mid_publish.log" 2>&1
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
find /private/tmp -maxdepth 1 -type d -name 'tsuri_title_exterior_same_state_transaction.*' -print | sort >"$transaction_dirs_after"
if ! cmp -s "$transaction_dirs_before" "$transaction_dirs_after"; then
	echo "mid-publish failure fixture changed the pre-existing transaction directory set" >&2
	exit 1
fi
echo "title_exterior_same_state_capture_contract: failed capture leaves tracked before/after hashes unchanged"
