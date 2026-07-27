#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fixture_root="$(mktemp -d /private/tmp/tsuri_title_exterior_boot_publish_contract.XXXXXX)"
contract_id="${fixture_root##*/}"
fake_bin="$fixture_root/bin"
fake_home_a="$(mktemp -d /private/tmp/tsuri_title_exterior_boot_capture.contractA.XXXXXX)"
fake_home_b="$(mktemp -d /private/tmp/tsuri_title_exterior_boot_capture.contractB.XXXXXX)"
target="$fixture_root/2026-07-27_u04_boot_splash_runtime.png"
tracked_target="$ROOT/docs/qa/evidence/title/2026-07-27_u04_boot_splash_runtime.png"
tracked_before="$(shasum -a 256 "$tracked_target" | awk '{print $1}')"
cleanup() {
	for path in "${source_a-}" "${source_b-}"; do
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
}
trap cleanup EXIT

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

printf 'old-evidence\n' > "$target"
"$ROOT/tools/title_exterior_boot_publish.sh" \
	"/private/tmp/tsuri_title_exterior_boot_splash.${suffix_a}.png" "$target"
cmp -s "$target" "/private/tmp/tsuri_title_exterior_boot_splash.${suffix_a}.png"

source_a="/private/tmp/tsuri_title_exterior_boot_splash.${contract_id}.a.png"
source_b="/private/tmp/tsuri_title_exterior_boot_splash.${contract_id}.b.png"
printf 'complete-a\n' > "$source_a"
printf 'complete-b\n' > "$source_b"
"$ROOT/tools/title_exterior_boot_publish.sh" "$source_a" "$target" & publish_a=$!
"$ROOT/tools/title_exterior_boot_publish.sh" "$source_b" "$target" & publish_b=$!
wait "$publish_a"
wait "$publish_b"
if ! cmp -s "$target" "$source_a" && ! cmp -s "$target" "$source_b"; then
	echo "parallel atomic publish produced a partial target" >&2
	exit 1
fi
unlink "$source_a"
unlink "$source_b"
echo "title_exterior_boot_publish_contract: parallel default isolation and atomic persist pass"
