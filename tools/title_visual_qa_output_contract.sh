#!/usr/bin/env bash
set -euo pipefail

# title_visual_qa.sh の通常実行は、レビュー可能なrun固有出力を保持する契約をfixtureで確認する。
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fixture_root="$(mktemp -d /tmp/tsuri_title_qa_output_contract.XXXXXX)"
fixture_home="$(mktemp -d /tmp/tsuri_title_qa_contract_homeXXXXXX)"
fake_godot="$fixture_root/fake_godot"
cleanup() {
  rm -rf "$fixture_root" "$fixture_home"
}
trap cleanup EXIT

safe_remove_qa_output() {
  local target="$1"
  local parent base canonical_parent canonical_target
  if [[ -z "$target" || "$target" == "/" || ! -d "$target" || -L "$target" ]]; then
    return 1
  fi
  parent="$(dirname "$target")"
  base="$(basename "$target")"
  if [[ "$parent" != "/tmp" && "$parent" != "/private/tmp" ]] || [[ "$base" != tsuri_title_qa_outputs.* ]]; then
    return 1
  fi
  canonical_parent="$(cd "$parent" && pwd -P)"
  if [[ "$canonical_parent" != "/private/tmp" ]]; then
    return 1
  fi
  canonical_target="$(cd "$target" && pwd -P)"
  if [[ "$canonical_target" != "$canonical_parent/$base" ]]; then
    return 1
  fi
  rm -rf -- "$canonical_target"
}

cat > "$fake_godot" <<'FAKE_GODOT'
#!/usr/bin/env bash
set -euo pipefail
if [[ -n "${TSURI_TITLE_PREVIEW_OUT:-}" ]]; then
  python3 - "$TSURI_TITLE_PREVIEW_OUT" <<'PY'
from pathlib import Path
from PIL import Image, ImageDraw
import sys
target = Path(sys.argv[1])
target.parent.mkdir(parents=True, exist_ok=True)
image = Image.new("RGB", (1280, 720), (8, 28, 48))
draw = ImageDraw.Draw(image)
draw.rectangle((80, 80, 560, 280), fill=(22, 94, 113))
draw.rectangle((720, 400, 1180, 650), fill=(172, 128, 44))
draw.ellipse((520, 220, 760, 460), fill=(198, 211, 205))
image.save(target, format="PNG")
PY
fi
FAKE_GODOT
chmod +x "$fake_godot"

output_log="$fixture_root/output.log"
fixed_hashes_before="$fixture_root/fixed_hashes_before.txt"
fixed_hashes_after="$fixture_root/fixed_hashes_after.txt"
states=(normal empty occupied 3slot difficulty overwrite storage_blocked invalid_artifact)
for state in "${states[@]}"; do
  shasum -a 256 "$ROOT/docs/qa/evidence/title/2026-07-27_u04_after_${state}.png"
done >"$fixed_hashes_before"
qa_status=0
# The retired persist flag must not re-enable the old live-after copy path.
TSURI_GODOT_HOME="$fixture_home" TSURI_TITLE_QA_KEEP_OUTPUT=1 TSURI_TITLE_VISUAL_QA_PERSIST=1 TSURI_TITLE_VISUAL_QA_GUARD_ONLY=0 \
  GODOT_BIN="$fake_godot" "$ROOT/tools/title_visual_qa.sh" >"$output_log" || qa_status=$?
if [[ "$qa_status" != "0" ]]; then
  cat "$output_log" >&2
  echo "title visual QA output retention fixture failed: status=$qa_status" >&2
  exit "$qa_status"
fi
qa_output_dir="$(sed -n 's/^通常QAのrun固有出力を保持します: //p' "$output_log")"
if [[ -z "$qa_output_dir" || ! -d "$qa_output_dir" || ! -s "$qa_output_dir/tsuri_title_normal.png" ]]; then
  echo "title visual QA output retention contract failed: $qa_output_dir" >&2
  exit 1
fi
for state in "${states[@]}"; do
  shasum -a 256 "$ROOT/docs/qa/evidence/title/2026-07-27_u04_after_${state}.png"
done >"$fixed_hashes_after"
cmp -s "$fixed_hashes_before" "$fixed_hashes_after"
if safe_remove_qa_output "/"; then
  echo "unsafe root cleanup target was accepted" >&2
  exit 1
fi
symlink_target="$fixture_root/tsuri_title_qa_outputs_symlink"
ln -s "$qa_output_dir" "$symlink_target"
if safe_remove_qa_output "$symlink_target"; then
  echo "unsafe symlink cleanup target was accepted" >&2
  exit 1
fi
unlink "$symlink_target"
safe_remove_qa_output "$qa_output_dir"
echo "title_visual_qa_output_contract: retained run output $qa_output_dir"
