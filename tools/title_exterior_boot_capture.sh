#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
GODOT_HOME="${TSURI_BOOT_CAPTURE_HOME-}"
if [[ -n "${GODOT_BIN:-}" ]]; then
  GODOT="$GODOT_BIN"
elif command -v godot >/dev/null 2>&1; then
  GODOT=godot
elif command -v godot4 >/dev/null 2>&1; then
  GODOT=godot4
elif [[ -x "/Applications/Godot.app/Contents/MacOS/Godot" ]]; then
  GODOT="/Applications/Godot.app/Contents/MacOS/Godot"
else
  echo "Godot 4.x was not found." >&2
  exit 1
fi
if ! command -v screencapture >/dev/null 2>&1 || ! command -v swiftc >/dev/null 2>&1; then
  echo "macOS screencapture and swiftc are required for real boot splash evidence." >&2
  exit 2
fi
if [[ -z "$GODOT_HOME" ]]; then
  GODOT_HOME="$(mktemp -d /tmp/tsuri_title_exterior_boot_captureXXXXXX)"
fi
boot_parent="$(dirname "$GODOT_HOME")"
boot_base="$(basename "$GODOT_HOME")"
boot_prefix="tsuri_title_exterior_boot_capture"
boot_suffix="${boot_base#"$boot_prefix"}"
if [[ "$boot_parent" != "/tmp" && "$boot_parent" != "/private/tmp" ]] || [[ "$boot_base" != "$boot_prefix"* ]] || [[ -z "$boot_suffix" ]]; then
  echo "boot capture HOME must be a dedicated /tmp/tsuri_title_exterior_boot_capture<suffix> path: $GODOT_HOME" >&2
  exit 2
fi
boot_parent="$(cd "$boot_parent" && pwd -P)"
if [[ "$boot_parent" != "/private/tmp" ]]; then
  echo "boot capture HOME parent is not /private/tmp: $boot_parent" >&2
  exit 2
fi
boot_suffix="${boot_suffix#.}"
if [[ ! "$boot_suffix" =~ ^[A-Za-z0-9._-]+$ ]]; then
  echo "boot capture HOME suffix contains unsupported characters: $boot_suffix" >&2
  exit 2
fi
GODOT_HOME="$boot_parent/$boot_base"
suffix="$boot_suffix"
default_output="/tmp/tsuri_title_exterior_boot_splash.$suffix.png"
output="${TSURI_BOOT_CAPTURE_OUTPUT:-$default_output}"
output_parent="$(dirname "$output")"
output_base="$(basename "$output")"
output_parent="$(cd "$output_parent" && pwd -P)"
if [[ "$output_parent" != "/private/tmp" ]] || [[ "$output_base" != "tsuri_title_exterior_boot_splash.${suffix}.png" ]]; then
  echo "boot capture output must be this run's /private/tmp output: $output" >&2
  exit 2
fi
log="/tmp/tsuri_title_exterior_boot_capture.$suffix.log"
helper_dir="$(mktemp -d "/tmp/tsuri_title_exterior_window_helper.${suffix}.XXXXXX")"
frame_dir="$(mktemp -d "/tmp/tsuri_title_exterior_boot_frames.${suffix}.XXXXXX")"
godot_pid=""
capture_succeeded=0
cleanup_boot_capture() {
  if [[ -n "$godot_pid" ]]; then
    if kill -0 "$godot_pid" 2>/dev/null; then
      kill -TERM "$godot_pid" 2>/dev/null || true
      for _attempt in 1 2 3 4 5; do
        if ! kill -0 "$godot_pid" 2>/dev/null; then
          break
        fi
        sleep 0.05
      done
      if kill -0 "$godot_pid" 2>/dev/null; then
        kill -KILL "$godot_pid" 2>/dev/null || true
      fi
    fi
    wait "$godot_pid" 2>/dev/null || true
    godot_pid=""
  fi
  rm -rf "$helper_dir" "$frame_dir" "$GODOT_HOME"
  if [[ "$capture_succeeded" != "1" ]]; then
    if [[ -e "$output" ]]; then
      unlink "$output"
    fi
    if [[ -e "$log" ]]; then
      unlink "$log"
    fi
  fi
}
trap cleanup_boot_capture EXIT
swiftc "$ROOT/tools/title_exterior_window_id.swift" -o "$helper_dir/window_id"
if [[ -e "$GODOT_HOME" && ! -d "$GODOT_HOME" ]]; then
  echo "boot capture HOME is not a directory: $GODOT_HOME" >&2
  exit 2
fi
rm -rf "$GODOT_HOME"
mkdir -p "$GODOT_HOME"
if [[ -e "$output" ]]; then
  unlink "$output"
fi
if [[ -e "$log" ]]; then
  unlink "$log"
fi
TSURI_QA_SANDBOX=1 HOME="$GODOT_HOME" "$GODOT" --path "$ROOT" --resolution 1280x720 \
  "res://tools/title_exterior_boot_capture.tscn" >"$log" 2>&1 &
godot_pid=$!
captured_count=0
for attempt in 1 2 3 4 5 6 7 8 9 10 11 12; do
  window_id="$($helper_dir/window_id "$godot_pid" 2>/dev/null || true)"
  if [[ "$window_id" =~ ^[0-9]+$ ]]; then
    for sample in 1 2 3 4 5 6; do
      frame="$frame_dir/frame_${sample}.png"
      if screencapture -x -o -l "$window_id" "$frame" 2>/dev/null && test -s "$frame"; then
        captured_count=$((captured_count + 1))
      fi
      sleep 0.04
    done
    break
  fi
  sleep 0.05
done
godot_wait_status=0
wait "$godot_pid" || godot_wait_status=$?
godot_pid=""
if [[ "$godot_wait_status" != "0" ]]; then
  cat "$log" >&2
  exit 1
fi
if [[ "$captured_count" == 0 ]]; then
  cat "$log" >&2
  echo "real boot splash window capture failed" >&2
  exit 1
fi
python3 - "$output" "$ROOT/assets/product/tsuri_quest_product_splash.png" "$frame_dir" <<'PY'
from pathlib import Path
import sys
from PIL import Image, ImageChops

target = Path(sys.argv[1])
expected_path = Path(sys.argv[2])
frame_dir = Path(sys.argv[3])
with Image.open(expected_path) as image:
    expected = image.convert("RGB").resize((1280, 720), Image.Resampling.LANCZOS)

def difference(image: Image.Image) -> float:
    delta = ImageChops.difference(image, expected)
    histogram = delta.histogram()
    return sum((index % 256) * count for index, count in enumerate(histogram)) / max(1, sum(histogram))

def normalize(captured: Image.Image) -> list[Image.Image]:
    candidates = []
    if captured.width == 1280 and captured.height >= 720:
        candidates.append(captured.crop((0, captured.height - 720, 1280, captured.height)))
    if captured.width == 2560 and captured.height >= 1440:
        half = captured.resize((1280, round(captured.height / 2)), Image.Resampling.LANCZOS)
        candidates.append(half.crop((0, half.height - 720, 1280, half.height)))
    candidates.append(captured.resize((1280, 720), Image.Resampling.LANCZOS))
    return candidates

best = None
frame_paths = sorted(frame_dir.glob("frame_*.png"))
if not frame_paths:
    raise SystemExit("boot splash window capture produced no frames")
for frame_path in frame_paths:
    with Image.open(frame_path) as image:
        for normalized_candidate in normalize(image.convert("RGB")):
            score = difference(normalized_candidate)
            if best is None or score < best[0]:
                best = (score, normalized_candidate, frame_path)
assert best is not None
score, normalized, best_frame = best
if score > 18.0:
    raise SystemExit(f"boot splash window content does not match product splash: mean difference={score:.2f}")
if normalized.size != (1280, 720):
    raise SystemExit(f"boot splash normalized size is invalid: {normalized.size}")
normalized.save(target, format="PNG", optimize=False, compress_level=9)
print(f"title_exterior_boot_capture: content match mean difference={score:.2f} samples={len(frame_paths)} best={best_frame.name}")
print(f"title_exterior_boot_capture: wrote {target}")
PY
capture_succeeded=1
