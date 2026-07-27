#!/usr/bin/env bash
set -euo pipefail

# A failed capture must not publish a partially refreshed before/after batch.
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fixture_root="$(mktemp -d /private/tmp/tsuri_title_exterior_same_state_contractXXXXXX)"
fake_godot="$fixture_root/fake_godot"
fixture_png="$ROOT/docs/qa/evidence/title/2026-07-27_u04_before_normal.png"
evidence_dir="$ROOT/docs/qa/evidence/title"
states=(normal empty occupied 3slot difficulty overwrite storage_blocked invalid_artifact)
before_hashes="$fixture_root/before_hashes.txt"
after_hashes="$fixture_root/after_hashes.txt"
publish_dirs_before="$fixture_root/publish_dirs_before.txt"
publish_dirs_after="$fixture_root/publish_dirs_after.txt"
cleanup() {
	if [[ -d "$fixture_root" ]]; then
		find "$fixture_root" -depth -delete
	fi
}
trap cleanup EXIT

find "$evidence_dir" -maxdepth 1 -type d -name '.u04_same_state_publish.*' -print | sort >"$publish_dirs_before"

for state in "${states[@]}"; do
	shasum -a 256 "$evidence_dir/2026-07-27_u04_before_${state}.png"
	shasum -a 256 "$evidence_dir/2026-07-27_u04_after_${state}.png"
done >"$before_hashes"

cat >"$fake_godot" <<'FAKE_GODOT'
#!/usr/bin/env bash
set -euo pipefail
if [[ " $* " == *" --import "* ]]; then
	exit 0
fi
if [[ "${TSURI_TITLE_PREVIEW_MODE-}" == "occupied" ]]; then
	echo "intentional occupied capture failure" >&2
	exit 41
fi
cp "$TSURI_TITLE_EXTERIOR_CONTRACT_PNG" "$TSURI_TITLE_PREVIEW_OUT"
FAKE_GODOT
chmod +x "$fake_godot"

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

for state in "${states[@]}"; do
	shasum -a 256 "$evidence_dir/2026-07-27_u04_before_${state}.png"
	shasum -a 256 "$evidence_dir/2026-07-27_u04_after_${state}.png"
done >"$after_hashes"
cmp -s "$before_hashes" "$after_hashes"
find "$evidence_dir" -maxdepth 1 -type d -name '.u04_same_state_publish.*' -print | sort >"$publish_dirs_after"
if ! cmp -s "$publish_dirs_before" "$publish_dirs_after"; then
	echo "failed capture fixture changed the pre-existing publish directory set" >&2
	exit 1
fi
echo "title_exterior_same_state_capture_contract: failed capture leaves tracked before/after hashes unchanged"
