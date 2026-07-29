#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"

if command -v godot >/dev/null 2>&1; then
  GODOT=godot
elif command -v godot4 >/dev/null 2>&1; then
  GODOT=godot4
elif [[ -x "/Applications/Godot.app/Contents/MacOS/Godot" ]]; then
  GODOT="/Applications/Godot.app/Contents/MacOS/Godot"
else
  echo "Godot 4.xが見つかりません。" >&2
  exit 1
fi

GODOT_HOME="${TSURI_GODOT_HOME:-${TMPDIR:-/tmp}/tsuri-godot-home}"
mkdir -p "$GODOT_HOME"

env TSURI_ATOMIC_MUTEX_CONTRACT_MODE=same_state_public_name_guard_static bash "$ROOT/tools/title_exterior_atomic_mutex_contract.sh"
for selector in \
  --pending-before-generation-fixture \
  --retired-candidate-static-fixture \
  --managed-completion-static-fixtures \
  --consumer-cleanup-authority-static-fixtures
do
  bash "$ROOT/tools/title_exterior_visual_qa_persist.sh" "$selector"
done

python3 "$ROOT/tools/export_command_runner_self_test.py"
python3 "$ROOT/tools/audit_showcase_asset_refs.py"
python3 "$ROOT/tools/audit_fish_asset_duplicates.py"
python3 "$ROOT/tools/audit_fish_sheet_contract.py"
HOME="$GODOT_HOME" "$GODOT" --headless --path "$ROOT" "res://tools/fish_catalog_asset_audit.tscn"
python3 "$ROOT/tools/audit_product_identifiers.py"
python3 "$ROOT/tools/audit_licensing_docs.py" --self-test
python3 "$ROOT/tools/audit_licensing_docs.py"
python3 "$ROOT/tools/build_screen_visual_comparison.py" --self-test
"$ROOT/tools/title_visual_qa_guard_contract.sh"
python3 "$ROOT/tools/cooking_generator_determinism_verify.py"
python3 "$ROOT/tools/process_cooking_c1b_assets.py" --check
python3 "$ROOT/tools/process_cooking_c1b_assets.py" --check-self-test
python3 "$ROOT/tools/process_cooking_c2_product.py" --check
python3 "$ROOT/tools/process_cooking_c2_product.py" --check-self-test
python3 "$ROOT/tools/process_fight_a2_slim_bar.py" --check
python3 "$ROOT/tools/process_fight_a2_slim_bar.py" --self-test
python3 "$ROOT/tools/build_fight_a2_evidence.py" --self-test
HOME="$GODOT_HOME" "$GODOT" --headless --editor --path "$ROOT" --quit
HOME="$GODOT_HOME" "$GODOT" --headless --path "$ROOT" --quit-after 2
