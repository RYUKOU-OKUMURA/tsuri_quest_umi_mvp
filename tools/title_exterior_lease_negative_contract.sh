#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"

python3 - "$ROOT/tools/export_command_runner.py" <<'PY'
import importlib.util
import os
from types import SimpleNamespace
import sys

module_path = sys.argv[1]
spec = importlib.util.spec_from_file_location("export_command_runner_under_test", module_path)
module = importlib.util.module_from_spec(spec)
assert spec.loader is not None
sys.modules[spec.name] = module
spec.loader.exec_module(module)

class FakePath:
    def __init__(self, *parts):
        self.path = os.path.join(*parts)

    def read_text(self, encoding=None):
        assert self.path.endswith("/status")
        return f"Uid:\t{os.getuid()}\t{os.getuid()}\t{os.getuid()}\t{os.getuid()}\n"

original_listdir = module.os.listdir
original_stat = module.os.stat
original_readlink = module.os.readlink
original_path = module.Path
original_churn = module._candidate_churn
try:
    module.os.listdir = lambda path: ["424242"] if path == "/proc" else original_listdir(path)
    module.os.stat = lambda path, follow_symlinks=False: SimpleNamespace(st_uid=os.getuid()) if path == "/proc/424242" else original_stat(path, follow_symlinks=follow_symlinks)
    module.Path = FakePath
    module.os.readlink = lambda path: (_ for _ in ()).throw(FileNotFoundError(path))
    module._candidate_churn = lambda pid: False
    assert module._scan_linux_lease_holders("/private/tmp/lease", (1, 2)) == []
finally:
    module.os.listdir = original_listdir
    module.os.stat = original_stat
    module.os.readlink = original_readlink
    module.Path = original_path
    module._candidate_churn = original_churn

print("title_exterior_lease_negative_contract: linux fd-missing non-holder pass")
PY

python3 - "$ROOT/tools/export_command_runner.py" <<'PY'
import importlib.util
import sys

module_path = sys.argv[1]
spec = importlib.util.spec_from_file_location("export_command_runner_signal_under_test", module_path)
module = importlib.util.module_from_spec(spec)
assert spec.loader is not None
sys.modules[spec.name] = module
spec.loader.exec_module(module)

holder = module.OwnerLeaseHolder(pid=424242, start="old-start")
configuration = ("/private/tmp/lease", "1:2")
original_platform = module.sys.platform
original_current = module._lease_holder_is_current
original_kill = module.os.kill
try:
    module.sys.platform = "darwin"
    module._lease_holder_is_current = lambda config, candidate: False
    module.os.kill = lambda *args: (_ for _ in ()).throw(AssertionError("stale holder was signaled"))
    assert module._signal_one_lease_holder(configuration, holder, module.signal.SIGKILL) is False
finally:
    module.sys.platform = original_platform
    module._lease_holder_is_current = original_current
    module.os.kill = original_kill

print("title_exterior_lease_negative_contract: stale holder start mismatch refused signal")
PY

same_session_log="$(mktemp /private/tmp/tsuri_title_lease_same_session_contract.XXXXXX)"
set +e
"$ROOT/tools/title_exterior_visual_qa_persist.sh" --same-session-close-fds-focus >"$same_session_log" 2>&1
same_session_status=$?
set -e
cat "$same_session_log"
rg -q '^title_exterior_visual_qa_persist: same-session close_fds path pass rc=125$' "$same_session_log"
[[ "$same_session_status" == "0" ]]
unlink "$same_session_log"
echo "title_exterior_lease_negative_contract: production run_managed close_fds fallback pass"
