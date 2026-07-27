#!/usr/bin/env bash
set -euo pipefail

# 起動後の割り込みでも、boot captureが子Godotを回収する契約を確認する。
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fixture_root="$(mktemp -d /tmp/tsuri_title_boot_cleanup_contract.XXXXXX)"
marker="$fixture_root/fake.pid"
fake_godot="$fixture_root/fake_godot"
boot_home="$(mktemp -d /tmp/tsuri_title_exterior_boot_capturecleanupXXXXXX)"
boot_base="$(basename "$boot_home")"
boot_suffix="${boot_base#tsuri_title_exterior_boot_capture}"
expected_output="/tmp/tsuri_title_exterior_boot_splash.$boot_suffix.png"
expected_log="/tmp/tsuri_title_exterior_boot_capture.$boot_suffix.log"
before_helpers="$fixture_root/before_helpers.txt"
before_frames="$fixture_root/before_frames.txt"
runner=""
cleanup() {
  if [[ -n "$runner" ]] && kill -0 "$runner" 2>/dev/null; then
    kill -KILL "$runner" 2>/dev/null || true
  fi
  if [[ -f "$marker" ]]; then
    fake_pid="$(<"$marker")"
    if [[ "$fake_pid" =~ ^[0-9]+$ ]] && kill -0 "$fake_pid" 2>/dev/null; then
      kill -KILL "$fake_pid" 2>/dev/null || true
    fi
  fi
  # 起動待ち失敗でrunner自体を回収した場合も、suffixがこのfixture固有
  # なので、runnerのtrapを通れなかったhelper/frameだけを回収する。
  find /private/tmp -maxdepth 1 -type d \
    -name "tsuri_title_exterior_window_helper.${boot_suffix}.*" \
    -exec find {} -depth -delete \;
  find /private/tmp -maxdepth 1 -type d \
    -name "tsuri_title_exterior_boot_frames.${boot_suffix}.*" \
    -exec find {} -depth -delete \;
  rm -rf "$fixture_root" "$boot_home"
}
trap cleanup EXIT

cat > "$fake_godot" <<'FAKE_GODOT'
#!/usr/bin/env bash
set -euo pipefail
printf '%s' "$$" >"$TSURI_BOOT_CAPTURE_MARKER"
trap ':' TERM INT
while true; do
  read -r -t 0.05 _input || true
done
FAKE_GODOT
chmod +x "$fake_godot"

TSURI_BOOT_CAPTURE_MARKER="$marker" TSURI_BOOT_CAPTURE_HOME="$boot_home" GODOT_BIN="$fake_godot" \
  "$ROOT/tools/title_exterior_boot_capture.sh" >"$fixture_root/runner.log" 2>&1 &
runner=$!
for _attempt in $(seq 1 200); do
  [[ -s "$marker" ]] && break
  sleep 0.05
done
if [[ ! -s "$marker" ]]; then
  echo "cleanup contract fake Godot did not start" >&2
  sed -n '1,120p' "$fixture_root/runner.log" >&2 || true
  exit 1
fi
fake_pid="$(<"$marker")"
kill -TERM "$runner"
set +e
wait "$runner"
runner_status=$?
set -e
runner=""
if [[ "$runner_status" == "0" ]]; then
  echo "boot capture interruption unexpectedly succeeded" >&2
  exit 1
fi
if [[ "$fake_pid" =~ ^[0-9]+$ ]] && kill -0 "$fake_pid" 2>/dev/null; then
  echo "boot capture interruption left fake Godot alive: $fake_pid" >&2
  exit 1
fi
[[ ! -e "$boot_home" ]]
if find /tmp -maxdepth 1 -type d \
  -name "tsuri_title_exterior_window_helper.${boot_suffix}.*" -print -quit | rg -q .; then
  echo "interruption fixture left this run's helper directory" >&2
  exit 1
fi
if find /tmp -maxdepth 1 -type d \
  -name "tsuri_title_exterior_boot_frames.${boot_suffix}.*" -print -quit | rg -q .; then
  echo "interruption fixture left this run's frame directory" >&2
  exit 1
fi
[[ ! -e "$expected_output" && ! -e "$expected_log" ]]
echo "title_exterior_boot_capture_cleanup_contract: recovered child PID $fake_pid"
