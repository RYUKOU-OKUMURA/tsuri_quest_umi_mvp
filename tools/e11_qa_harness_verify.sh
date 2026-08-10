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

RUN_DIR="$(mktemp -d "${TMPDIR:-/tmp}/e11-qa-harness.XXXXXX")"
trap 'rm -rf "$RUN_DIR"' EXIT
WARM_HOME="$RUN_DIR/home-warmup"
mkdir -p "$WARM_HOME"
if ! HOME="$WARM_HOME" "$GODOT" --headless --editor --path "$ROOT" --quit >"$RUN_DIR/editor-warmup.log" 2>&1; then
  sed -n '1,240p' "$RUN_DIR/editor-warmup.log" >&2
  exit 1
fi
run_probe() {
  local scene="$1"
  local output="$2"
  shift 2
  local home="$RUN_DIR/home-$(basename "$output" .json)"
  mkdir -p "$home"
  HOME="$home" "$GODOT" --headless --path "$ROOT" "res://tools/$scene" -- "$@" --output "$output"
}

require_product_pass() {
  local report="$1"
  local probe_rc="$2"
  local expected_probe="$3"
  local expected_mode="$4"
  python3 - "$report" "$probe_rc" "$expected_probe" "$expected_mode" <<'PY'
import json
import pathlib
import sys

report_path = pathlib.Path(sys.argv[1])
probe_rc = int(sys.argv[2])
expected_probe = sys.argv[3]
expected_mode = sys.argv[4]
data = json.loads(report_path.read_text(encoding="utf-8"))

failures = []
if probe_rc != 0:
    failures.append(f"exit_code={probe_rc}")
if data.get("probe") != expected_probe:
    failures.append(f"probe={data.get('probe')!r}")
if data.get("mode") != expected_mode:
    failures.append(f"mode={data.get('mode')!r}")
if data.get("harness_status") != "ok":
    failures.append(f"harness_status={data.get('harness_status')!r}")
if data.get("product_status") != "pass":
    failures.append(f"product_status={data.get('product_status')!r}")
if data.get("findings") != []:
    failures.append(f"findings={len(data.get('findings', [])) if isinstance(data.get('findings'), list) else 'invalid'}")
if data.get("harness_errors") != []:
    failures.append(f"harness_errors={len(data.get('harness_errors', [])) if isinstance(data.get('harness_errors'), list) else 'invalid'}")
if failures:
    raise SystemExit(f"E11製品probeが不合格です ({report_path.name}): {', '.join(failures)}")
PY
}

run_probe e11_input_focus_probe.tscn "$RUN_DIR/input-self.json" --self-test
run_probe e11_resolution_probe.tscn "$RUN_DIR/resolution-self.json" --self-test
run_probe e11_input_focus_probe.tscn "$RUN_DIR/input-baseline.json"
run_probe e11_input_focus_probe.tscn "$RUN_DIR/input-baseline-2.json"
run_probe e11_input_focus_probe.tscn "$RUN_DIR/input-baseline-3.json"

set +e
run_probe e11_input_focus_probe.tscn "$RUN_DIR/strict-pass.json" --self-test --strict
pass_rc=$?
run_probe e11_input_focus_probe.tscn "$RUN_DIR/strict-finding.json" --self-test --self-test-finding --strict
finding_rc=$?
run_probe e11_input_focus_probe.tscn "$RUN_DIR/harness-error.json" --self-test --self-test-harness-error
harness_rc=$?
run_probe e11_input_focus_probe.tscn "$RUN_DIR/input-strict.json" --strict
input_strict_rc=$?
run_probe e11_resolution_probe.tscn "$RUN_DIR/resolution-strict.json" --strict
resolution_strict_rc=$?
set -e
[[ "$pass_rc" -eq 0 ]] || { echo "strict pass fixtureの終了コードが0ではありません: $pass_rc" >&2; exit 1; }
[[ "$finding_rc" -eq 1 ]] || { echo "strict finding fixtureの終了コードが1ではありません: $finding_rc" >&2; exit 1; }
[[ "$harness_rc" -eq 2 ]] || { echo "harness errorの終了コードが2ではありません: $harness_rc" >&2; exit 1; }

# finding reportをexit codeだけで許容しないwrapper契約を、製品probeと同じ判定で固定する。
set +e
require_product_pass "$RUN_DIR/strict-finding.json" 0 "e11_input_focus" "self_test" >"$RUN_DIR/strict-finding-wrapper.log" 2>&1
wrapper_finding_rc=$?
set -e
[[ "$wrapper_finding_rc" -ne 0 ]] || { echo "strict finding reportがwrapper判定を通過しました" >&2; exit 1; }

# live製品probeは終了コード・harness・product status・findingをすべてfail-closeで判定する。
require_product_pass "$RUN_DIR/input-strict.json" "$input_strict_rc" "e11_input_focus" "strict"
require_product_pass "$RUN_DIR/resolution-strict.json" "$resolution_strict_rc" "e11_resolution" "strict"

python3 - "$RUN_DIR" "$ROOT" "$input_strict_rc" "$resolution_strict_rc" <<'PY'
import importlib.util
import json
import os
import pathlib
import sys

run_dir = pathlib.Path(sys.argv[1])
root = pathlib.Path(sys.argv[2])
input_strict_rc = int(sys.argv[3])
resolution_strict_rc = int(sys.argv[4])
required = {
    "schema_version": int,
    "probe": str,
    "mode": str,
    "harness_status": str,
    "product_status": str,
    "findings": list,
    "harness_errors": list,
}

def load(name):
    data = json.loads((run_dir / name).read_text(encoding="utf-8"))
    for key, kind in required.items():
        assert key in data and isinstance(data[key], kind), f"{name}: schema {key}"
    assert data["schema_version"] == 1
    assert data["harness_status"] in {"ok", "error"}
    for finding in data["findings"]:
        assert {"code", "severity", "target", "message", "evidence"} <= finding.keys()
        assert finding["severity"] in {"P0", "P1", "P2", "P3"}
        assert all(isinstance(finding[key], str) for key in ("code", "severity", "target", "message"))
        assert isinstance(finding["evidence"], dict)
    assert data["product_status"] == ("pass" if not data["findings"] else "findings")
    return data

input_self = load("input-self.json")
resolution_self = load("resolution-self.json")
input_baseline = load("input-baseline.json")
input_baseline_2 = load("input-baseline-2.json")
input_baseline_3 = load("input-baseline-3.json")
input_strict = load("input-strict.json")
resolution_strict = load("resolution-strict.json")
strict_pass = load("strict-pass.json")
strict_finding = load("strict-finding.json")
harness_error = load("harness-error.json")
fixtures = {item["id"]: item["classification"] for item in input_self["screens"]}
assert fixtures == {"fixture_good": "pass", "fixture_bad": "finding"}
assert input_self["mode"] == "self_test" and input_self["strict_requested"] is False
assert not input_self["findings"]
assert not resolution_self["findings"]
assert len(input_baseline["screens"]) == input_baseline["registry_count"]
assert input_baseline["mode"] == "baseline" and input_baseline["strict_requested"] is False
assert input_baseline["registry_count"] == 13
expected_screen_ids = {
    "title", "harbor", "fishing_spots", "fishing", "cooking", "market", "shop",
    "shipyard", "status", "fish_book", "quest_board", "shark_pen", "settings",
}
assert {item["id"] for item in input_baseline["screens"]} == expected_screen_ids
expected_actions = {
    "ui_accept", "ui_cancel", "ui_left", "ui_right", "ui_up", "ui_down",
    "ui_focus_next", "ui_focus_prev",
}
assert input_baseline["input_event_type"] == "InputEventKey"
assert {item["action"] for item in input_baseline["input_actions"]} == expected_actions
assert all(item["explicit"] for item in input_baseline["input_actions"])
assert all(item["keyboard_events"] for item in input_baseline["input_actions"])
assert all(not item["non_keyboard_events"] for item in input_baseline["input_actions"])
action_rows = {item["action"]: item for item in input_baseline["input_actions"]}
required_key_signatures = {
    "ui_accept": {(4194309, False), (4194310, False)},
    "ui_cancel": {(4194305, False)},
    "ui_left": {(4194319, False)},
    "ui_right": {(4194321, False)},
    "ui_up": {(4194320, False)},
    "ui_down": {(4194322, False)},
    "ui_focus_next": {(4194306, False)},
    "ui_focus_prev": {(4194306, True)},
}
for action, required_signatures in required_key_signatures.items():
    observed = {
        (item["keycode"], item["shift"])
        for item in action_rows[action]["keyboard_signatures"]
        if not item["alt"] and not item["ctrl"] and not item["meta"]
    }
    assert required_signatures <= observed, f"{action}: required key signature missing"
assert not any(item["keycode"] == 32 for item in action_rows["ui_accept"]["keyboard_signatures"])
assert not any(item["target"] in expected_actions for item in input_baseline["findings"])
def summary(data):
    return json.dumps({"findings": data["findings"], "screens": data["screens"]}, ensure_ascii=False, sort_keys=True)
assert summary(input_baseline) == summary(input_baseline_2) == summary(input_baseline_3)
assert input_strict["mode"] == "strict" and input_strict["strict_requested"] is True
assert summary(input_strict) == summary(input_baseline)
assert input_strict_rc == (1 if input_strict["findings"] else 0)
shipyard = next(item for item in input_baseline["screens"] if item["id"] == "shipyard")
assert shipyard["cancel_contract"] == "navigation" and shipyard["cancel_observed_count"] == 1
# statusの称号modalが後続acceptを遮断しても製品finding扱いだけで通過させない。
# 各Buttonをfresh画面で観測する回帰契約をverify自身に固定する。
status = next(item for item in input_baseline["screens"] if item["id"] == "status")
assert status["reachable_count"] == 4
assert status["accept_observed_count"] == status["reachable_count"]
assert not status["accept_unobserved_paths"]
assert input_baseline["product_status"] in {"pass", "findings"}
assert resolution_strict["mode"] == "strict"
assert resolution_strict["harness_status"] == "ok"
assert resolution_strict["product_status"] == "pass"
assert not resolution_strict["findings"] and not resolution_strict["harness_errors"]
assert resolution_strict_rc == 0
assert len(resolution_strict["measurements"]) == 3
assert all("observed" in item and "matches_expected_keep" in item for item in resolution_strict["measurements"])
assert strict_pass["mode"] == "self_test" and strict_pass["strict_requested"] is True and not strict_pass["findings"]
assert strict_finding["mode"] == "self_test" and strict_finding["strict_requested"] is True and strict_finding["findings"]
assert harness_error["mode"] == "self_test" and harness_error["harness_status"] == "error" and harness_error["harness_errors"]

spec = importlib.util.spec_from_file_location("release_verify", root / "tools/release_verify.py")
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
tests = module.discover(root)
manifest = module.load_manifest(root / "tools/release_test_manifest.txt")
module.classify(tests, manifest)
assert set(tests) == set(manifest)
assert not any("e11_" in item for item in tests)

# 意図的なwarningはrunner全体でなく、発生させる負ケースtestにだけ閉じる。
main_navigation_warning = "WARNING: 未知の画面IDです: unknown_screen"
main_navigation_test = "tools/main_navigation_smoke.tscn"
assert not module.warning_summary(main_navigation_warning, "direct_scene", main_navigation_test)["unexplained"]
assert module.warning_summary(main_navigation_warning, "direct_scene", "tools/harbor_screen_smoke.tscn")["unexplained"] == [main_navigation_warning]
assert module.warning_summary(main_navigation_warning, "save_system", main_navigation_test)["unexplained"] == [main_navigation_warning]
similar_navigation_warning = "WARNING: 未知の画面IDです: unknown_screen_2"
assert module.warning_summary(similar_navigation_warning, "direct_scene", main_navigation_test)["unexplained"] == [similar_navigation_warning]

exponent_warning = "WARNING: Exponent too high"
save_negative_test = "tools/save_namespace_migration_smoke.tscn"
save_composite_scope = module.SAVE_SYSTEM_WARNING_SCOPE
assert save_composite_scope == "tools/save_system_verify.sh"
assert module.warning_scope_for("save_system", save_negative_test) == save_composite_scope
assert not module.warning_summary(exponent_warning, "save_system", save_composite_scope)["unexplained"]
assert module.warning_summary(exponent_warning, "save_system", save_negative_test)["unexplained"] == [exponent_warning]
assert module.warning_summary(exponent_warning, "save_system", "tools/save_system_smoke.tscn")["unexplained"] == [exponent_warning]
assert module.warning_summary(exponent_warning, "direct_scene", save_negative_test)["unexplained"] == [exponent_warning]
similar_exponent_warning = "WARNING: Exponent too high: 101"
assert module.warning_summary(similar_exponent_warning, "save_system", save_composite_scope)["unexplained"] == [similar_exponent_warning]

# productionと同じrun経路がmanifest上のproxy testでなくcomposite commandをscopeにする。
routing_env = os.environ.copy()
routing_env["TSURI_RELEASE_TEST_TIMEOUT_SECONDS"] = "5"
save_routing = module.run(
    [sys.executable, "-c", f"print({exponent_warning!r})"],
    root,
    routing_env,
    run_dir / "warning-save-routing.log",
    "save_system",
    save_negative_test,
)
assert save_routing["warning_scope"] == save_composite_scope
assert not save_routing["warnings"]["unexplained"]
other_routing = module.run(
    [sys.executable, "-c", f"print({exponent_warning!r})"],
    root,
    routing_env,
    run_dir / "warning-other-routing.log",
    "direct_scene",
    save_negative_test,
)
assert other_routing["warning_scope"] == save_negative_test
assert other_routing["warnings"]["unexplained"] == [exponent_warning]
assert module.warning_summary("main_navigation_smoke: ok", "direct_scene", main_navigation_test) == {
    "count": 0,
    "distinct_samples": [],
    "unexplained": [],
}
print(f"e11_qa_harness: schema/fixtures/baseline ok; release tests={len(tests)}")
PY

echo "e11_qa_harness_verify: ok"
