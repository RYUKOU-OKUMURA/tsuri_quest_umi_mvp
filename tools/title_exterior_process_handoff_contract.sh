#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
fixture_root="$(mktemp -d /private/tmp/tsuri_title_process_handoff_contract.XXXXXX)"
log="$fixture_root/runner.log"
record="$fixture_root/handoff.json"
lease_path="$fixture_root/owner.lease"
lease_identity=""
handoff_expected="$fixture_root/expected_identity.json"
preexisting_regular_root=""
preexisting_symlink_root=""
isolation_root=""
transition_root=""
transition_runner_pid=""
transition_runner_start=""
transition_runner_generation=""
transition_runner_parent=""
transition_runner_group=""
transition_runner_command=""
transition_target_pid=""
transition_target_start=""
transition_target_generation=""
transition_target_parent=""
transition_target_group=""
transition_target_command=""
transition_cleanup_failed=0
generation_root=""
generation_baseline_pid=""
generation_baseline_start=""
generation_baseline_group=""
generation_baseline_command=""
generation_baseline_parent=""
generation_baseline_signal=""
generation_new_pid=""
generation_new_generation=""
generation_new_group=""
generation_new_command=""
generation_new_parent=""
generation_new_term=""
generation_cleanup_failed=0
lease_generation_focus=0
if [[ "${1:-}" == "--lease-generation-focus" && "$#" -eq 1 ]]; then
    lease_generation_focus=1
fi
baseline_scan_failure_focus=0
if [[ "${1:-}" == "--baseline-scan-failure-focus" && "$#" -eq 1 ]]; then
    baseline_scan_failure_focus=1
fi
short_lived_identity_focus=0
if [[ "${1:-}" == "--short-lived-identity-focus" && "$#" -eq 1 ]]; then
    short_lived_identity_focus=1
    export TSURI_HANDOFF_LIVE_AUTHORITY_FOCUS=1
fi
precise_generation_for_pid() {
    python3 - "$ROOT/tools/export_command_runner.py" "$1" <<'PY'
import importlib.util
import sys

runner_path, raw_pid = sys.argv[1:]
spec = importlib.util.spec_from_file_location("handoff_generation_runner", runner_path)
if spec is None or spec.loader is None:
    raise SystemExit(125)
runner = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = runner
spec.loader.exec_module(runner)
print(runner._precise_generation_token(int(raw_pid)))
PY
}

assert_static_process_contract() {
    python3 - "$ROOT/tools/export_command_runner.py" "$0" <<'PY'
import ast
from pathlib import Path
import re
import subprocess
import sys
import symtable
from types import SimpleNamespace

runner_source = Path(sys.argv[1]).read_text(encoding="utf-8")
contract_source = Path(sys.argv[2]).read_text(encoding="utf-8")

phase_generation_start = contract_source.index("\nphase_dynamic_import_template = (")
phase_runtime_end = contract_source.index("\ndef reserve_phase_pgid_escape_identity", phase_generation_start)
phase_runtime_source = contract_source[phase_generation_start:phase_runtime_end]

# Every dynamic import must publish its module before executing it.  This
# global guard covers all contract snippets, including child fixtures.
dynamic_import_constructor_marker = "module_" + "from_spec"
for match in re.finditer(dynamic_import_constructor_marker, contract_source):
    suffix = contract_source[match.end(): match.end() + 320]
    exec_position = suffix.find("exec_module")
    assert exec_position >= 0 and "sys.modules" in suffix[:exec_position], match.start()

# The generated phase runtime is additionally checked by the AST registry.
for match in re.finditer(dynamic_import_constructor_marker, phase_runtime_source):
    suffix = phase_runtime_source[match.end(): match.end() + 320]
    exec_position = suffix.find("exec_module")
    assert exec_position >= 0 and "sys.modules" in suffix[:exec_position], match.start()

PHASE_RUNTIME_SNIPPET_NAMES = (
    "phase_dynamic_import_template",
    "phase_generation_tools",
    "phase_identity_tools",
    "phase_holder_code",
    "phase_saved_child_code",
    "phase_saved_child_escape_code",
    "phase_direct_code",
    "phase_live_pgid_escape_code",
    "phase_exec_transition_code",
)
PHASE_DYNAMIC_IMPORT_SNIPPET_NAMES = frozenset(
    {
        "phase_dynamic_import_template",
        "phase_generation_tools",
        "phase_identity_tools",
        "phase_holder_code",
        "phase_saved_child_escape_code",
        "phase_direct_code",
        "phase_live_pgid_escape_code",
    }
)

def phase_assignment_nodes(source):
    tree = ast.parse(source, filename="phase-runtime-source")
    assignments = {}
    for node in tree.body:
        if isinstance(node, ast.Assign) and len(node.targets) == 1 and isinstance(node.targets[0], ast.Name):
            assignments[node.targets[0].id] = node
    return tree, assignments

def assert_phase_runtime_source_shape(source):
    tree, assignments = phase_assignment_nodes(source)
    assert set(PHASE_RUNTIME_SNIPPET_NAMES).issubset(assignments)
    assert "phase_runtime_snippet_registry = {" in source
    assert "phase_dynamic_import_snippet_names = frozenset(" in source
    assert source.count("phase_dynamic_import_template = (") == 1
    for literal in (
        'f"import sys\\n"',
        'f"import importlib.util\\n"',
        "sys.modules[_generation_spec.name]",
        "_generation_spec.loader.exec_module(_generation_runner)",
    ):
        assert source.count(literal) == 1, literal
    generation_source = ast.get_source_segment(source, assignments["phase_generation_tools"])
    assert generation_source is not None
    assert "phase_dynamic_import_template" in generation_source
    assert "importlib.util" not in generation_source
    dynamic_import_assignment_names = []
    for node in tree.body:
        if not (isinstance(node, ast.Assign) and len(node.targets) == 1 and isinstance(node.targets[0], ast.Name)):
            continue
        assignment_source = ast.get_source_segment(source, node) or ""
        if "importlib.util" in assignment_source or dynamic_import_constructor_marker in assignment_source:
            dynamic_import_assignment_names.append(node.targets[0].id)
    assert dynamic_import_assignment_names == ["phase_dynamic_import_template"]

def phase_node_position(node):
    return (node.lineno, node.col_offset)

def assert_dynamic_import_order(name, source):
    tree = ast.parse(source, filename=f"phase-runtime-snippet:{name}")
    sys_imports = [
        node
        for node in ast.walk(tree)
        if isinstance(node, ast.Import) and any(alias.name == "sys" for alias in node.names)
    ]
    sys_module_references = [
        node
        for node in ast.walk(tree)
        if isinstance(node, ast.Attribute)
        and node.attr == "modules"
        and isinstance(node.value, ast.Name)
        and node.value.id == "sys"
    ]
    module_constructor_calls = [
        node
        for node in ast.walk(tree)
        if isinstance(node, ast.Call)
        and isinstance(node.func, ast.Attribute)
        and node.func.attr == dynamic_import_constructor_marker
    ]
    module_registrations = [
        node
        for node in ast.walk(tree)
        if isinstance(node, ast.Subscript)
        and isinstance(node.value, ast.Attribute)
        and node.value.attr == "modules"
        and isinstance(node.value.value, ast.Name)
        and node.value.value.id == "sys"
    ]
    exec_module_calls = [
        node
        for node in ast.walk(tree)
        if isinstance(node, ast.Call)
        and isinstance(node.func, ast.Attribute)
        and node.func.attr == "exec_module"
    ]
    assert sys_imports, name
    assert sys_module_references, name
    assert module_constructor_calls, name
    assert module_registrations, name
    assert exec_module_calls, name
    assert phase_node_position(min(sys_imports, key=phase_node_position)) < phase_node_position(
        min(sys_module_references, key=phase_node_position)
    )
    assert phase_node_position(min(module_constructor_calls, key=phase_node_position)) < phase_node_position(
        min(module_registrations, key=phase_node_position)
    ) < phase_node_position(min(exec_module_calls, key=phase_node_position))

def validate_phase_snippet_registry(registry, dynamic_names, expected_names):
    assert set(registry) == set(expected_names)
    assert set(dynamic_names) == set(PHASE_DYNAMIC_IMPORT_SNIPPET_NAMES)
    for name, snippet in registry.items():
        assert isinstance(snippet, str), name
        ast.parse(snippet, filename=f"phase-runtime-snippet:{name}")
        if name in dynamic_names:
            assert_dynamic_import_order(name, snippet)

def contract_function_source(name, next_name):
    start = contract_source.index(f"\ndef {name}") + 1
    end = contract_source.index(f"\ndef {next_name}", start)
    return contract_source[start:end]

def expression_dump(source):
    return ast.dump(ast.parse(source, mode="eval").body, include_attributes=False)

def select_contract_function(source, function_name):
    tree = ast.parse(source, filename="phase-pgid-callsite-source")
    functions = [
        node
        for node in tree.body
        if isinstance(node, ast.FunctionDef) and node.name == function_name
    ]
    assert len(functions) == 1, function_name
    return functions[0]

def assert_no_raw_phase_pgid_pair(function_node, expected_arguments):
    expected = {expression_dump(argument) for argument in expected_arguments}
    for node in ast.walk(function_node):
        if not isinstance(node, ast.Compare) or len(node.ops) != 1:
            continue
        if not isinstance(node.ops[0], (ast.Eq, ast.NotEq)):
            continue
        operands = {
            ast.dump(operand, include_attributes=False)
            for operand in (node.left, *node.comparators)
        }
        assert operands != expected

def assert_phase_pgid_if_call(source, function_name, expected_arguments):
    function_node = select_contract_function(source, function_name)
    expected = [expression_dump(argument) for argument in expected_arguments]
    matches = []
    for node in function_node.body:
        if not isinstance(node, ast.If):
            continue
        test = node.test
        if not (
            isinstance(test, ast.UnaryOp)
            and isinstance(test.op, ast.Not)
            and isinstance(test.operand, ast.Call)
        ):
            continue
        call = test.operand
        if not (
            isinstance(call.func, ast.Name)
            and call.func.id == "phase_pgid_matches"
            and not call.keywords
            and [ast.dump(argument, include_attributes=False) for argument in call.args] == expected
        ):
            continue
        matches.append(node)
    assert len(matches) == 1
    assert not matches[0].orelse
    assert len(matches[0].body) == 1 and isinstance(matches[0].body[0], ast.Raise)
    assert_no_raw_phase_pgid_pair(function_node, expected_arguments)

def assert_phase_pgid_assert_call(source, function_name, expected_arguments):
    function_node = select_contract_function(source, function_name)
    expected = [expression_dump(argument) for argument in expected_arguments]
    matches = []
    for node in function_node.body:
        if not isinstance(node, ast.Assert) or node.msg is not None:
            continue
        test = node.test
        if not (
            isinstance(test, ast.Call)
            and isinstance(test.func, ast.Name)
            and test.func.id == "phase_pgid_matches"
            and not test.keywords
            and [ast.dump(argument, include_attributes=False) for argument in test.args] == expected
        ):
            continue
        matches.append(node)
    assert len(matches) == 1
    assert_no_raw_phase_pgid_pair(function_node, expected_arguments)

reserve_pgid_source = contract_function_source(
    "reserve_phase_pgid_escape_identity", "reserve_phase_exec_identity"
)
assert_phase_pgid_if_call(
    reserve_pgid_source,
    "reserve_phase_pgid_escape_identity",
    ('saved["pgid"]', 'identity["pgid"]'),
)
live_pgid_source = contract_function_source(
    "run_live_pgid_escape_focus", "phase_individual_signal_capable"
)
assert_phase_pgid_assert_call(
    live_pgid_source,
    "run_live_pgid_escape_focus",
    (
        'phase_escape_initial_observation["pgid"]',
        'actors["direct-managed"]["pgid"]',
    ),
)

negative_pgid_source = (
    "def reserve_phase_pgid_escape_identity(process_id, initial):\n"
    "    return None\n"
    "def dead_helper():\n"
    "    if not phase_pgid_matches(saved[\"pgid\"], identity[\"pgid\"]):\n"
    "        raise AssertionError(\"dead helper\")\n"
)
try:
    assert_phase_pgid_if_call(
        negative_pgid_source,
        "reserve_phase_pgid_escape_identity",
        ('saved["pgid"]', 'identity["pgid"]'),
    )
except AssertionError:
    pass
else:
    raise AssertionError("PGID AST guard accepted a function-external dead helper call")

negative_nested_pgid_source = (
    "def reserve_phase_pgid_escape_identity(process_id, initial):\n"
    "    def dead_helper():\n"
    "        if not phase_pgid_matches(saved[\"pgid\"], identity[\"pgid\"]):\n"
    "            raise AssertionError(\"nested dead helper\")\n"
)
try:
    assert_phase_pgid_if_call(
        negative_nested_pgid_source,
        "reserve_phase_pgid_escape_identity",
        ('saved["pgid"]', 'identity["pgid"]'),
    )
except AssertionError:
    pass
else:
    raise AssertionError("PGID AST guard accepted a nested dead helper call")

short_lived_fixture_marker = 'cat >"$short_lived_identity_fixture" <<\'PY\'\n'
short_lived_fixture_start = contract_source.index(short_lived_fixture_marker) + len(
    short_lived_fixture_marker
)
short_lived_fixture_first_end = contract_source.index(
    '\nPY\n    cat >>"$short_lived_identity_fixture" <<\'PY\'\n',
    short_lived_fixture_start,
)
short_lived_fixture_second_start = short_lived_fixture_first_end + len(
    '\nPY\n    cat >>"$short_lived_identity_fixture" <<\'PY\'\n'
)
short_lived_fixture_second_end = contract_source.index(
    '\nPY\n    if python3 "$short_lived_identity_fixture"',
    short_lived_fixture_second_start,
)
short_lived_outer_source = (
    contract_source[short_lived_fixture_start:short_lived_fixture_first_end]
    + "\n"
    + contract_source[short_lived_fixture_second_start:short_lived_fixture_second_end]
)

short_lived_tree = ast.parse(short_lived_outer_source, filename="short-lived-fixture")
short_lived_function_nodes = [
    node for node in ast.walk(short_lived_tree) if isinstance(node, ast.FunctionDef)
]
required_short_lived_function_names = (
    "phase_individual_signal_capable",
    "assert_phase_individual_signal_matrix",
    "assert_phase_individual_signal_outcome",
    "assert_phase_actor_signals",
    "assert_phase_group_failure",
    "assert_phase_individual_signal_matrix_fixture",
    "run_live_pgid_escape_focus",
    "run_phase_registration_guard_case",
)
short_lived_function_index = {}
for required_name in required_short_lived_function_names:
    matches = [
        node for node in short_lived_function_nodes if node.name == required_name
    ]
    assert len(matches) == 1, (required_name, len(matches))
    short_lived_function_index[required_name] = matches[0]

# The pure matrix must stay independent from live process/signal/file state.
pure_matrix_forbidden_names = {
    "os", "pathlib", "runner", "signal", "subprocess", "sys", "time",
    "open", "kill", "killpg", "pidfd_open", "pidfd_send_signal",
}
for pure_name in (
    "assert_phase_individual_signal_matrix",
    "assert_phase_individual_signal_matrix_fixture",
):
    pure_node = short_lived_function_index[pure_name]
    assert not {
        node.id
        for node in ast.walk(pure_node)
        if isinstance(node, ast.Name) and isinstance(node.ctx, ast.Load)
    }.intersection(pure_matrix_forbidden_names), pure_name

def called_names(function_node):
    return {
        node.func.id
        for node in ast.walk(function_node)
        if isinstance(node, ast.Call)
        and isinstance(node.func, ast.Name)
    }

def execution_scope_call_names(scope_node):
    """Collect executable calls with conservative statement-flow analysis."""
    names = []

    def is_static_false(test_node):
        return (
            isinstance(test_node, ast.Constant)
            and test_node.value in (False, 0, None, "")
        )

    def is_static_true(test_node):
        return isinstance(test_node, ast.Constant) and test_node.value is True

    def visit_expression(node):
        if node is None:
            return
        if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef, ast.Lambda, ast.ClassDef)):
            return
        if isinstance(node, ast.Call) and isinstance(node.func, ast.Name):
            names.append(node.func.id)
        for child in ast.iter_child_nodes(node):
            visit_expression(child)

    def visit_block(statements):
        falls_through = True
        for statement in statements:
            if not falls_through:
                break
            falls_through = visit_statement(statement)
        return falls_through

    def visit_statement(statement):
        if isinstance(statement, (ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef)):
            # Nested definitions, including their defaults/decorators, are
            # not evidence that the enclosing live scope routes through a
            # helper.
            return True
        if isinstance(statement, (ast.Return, ast.Raise)):
            if isinstance(statement, ast.Return) and statement.value is not None:
                visit_expression(statement.value)
            if isinstance(statement, ast.Raise):
                visit_expression(statement.exc)
                visit_expression(statement.cause)
            return False
        if isinstance(statement, (ast.Break, ast.Continue)):
            return False
        if isinstance(statement, ast.Try):
            body_falls_through = visit_block(statement.body)
            handler_falls_through = []
            for handler in statement.handlers:
                visit_expression(handler.type)
                handler_falls_through.append(visit_block(handler.body))
            if statement.orelse:
                normal_falls_through = body_falls_through and visit_block(statement.orelse)
            else:
                normal_falls_through = body_falls_through
            try_falls_through = normal_falls_through or any(handler_falls_through)
            if statement.finalbody:
                finally_falls_through = visit_block(statement.finalbody)
                return try_falls_through and finally_falls_through
            return try_falls_through
        if isinstance(statement, ast.If):
            visit_expression(statement.test)
            if is_static_false(statement.test):
                return visit_block(statement.orelse)
            if is_static_true(statement.test):
                return visit_block(statement.body)
            body_falls_through = visit_block(statement.body)
            else_falls_through = visit_block(statement.orelse) if statement.orelse else True
            return body_falls_through or else_falls_through
        if isinstance(statement, (ast.For, ast.AsyncFor, ast.While)):
            if isinstance(statement, (ast.For, ast.AsyncFor)):
                visit_expression(statement.iter)
            else:
                visit_expression(statement.test)
            if not (isinstance(statement, ast.While) and is_static_false(statement.test)):
                visit_block(statement.body)
            visit_block(statement.orelse)
            # A loop may execute zero times; code after the loop is therefore
            # conservatively considered reachable.
            return True
        visit_expression(statement)
        return True

    if isinstance(scope_node, (ast.FunctionDef, ast.AsyncFunctionDef)):
        visit_block(scope_node.body)
    elif isinstance(scope_node, ast.Module):
        visit_block(scope_node.body)
    else:
        visit_expression(scope_node)
    return names

platform_helper_source = ast.get_source_segment(
    short_lived_outer_source,
    short_lived_function_index["assert_phase_individual_signal_outcome"],
)
assert platform_helper_source is not None
platform_helper_tree = ast.parse(platform_helper_source, filename="platform-helper-source")
platform_helper_root = platform_helper_tree.body[0]
platform_helper_required_calls = {
    "phase_individual_signal_capable",
    "assert_phase_individual_signal_matrix",
    "assert_phase_actor_signals",
}
platform_helper_calls = set(execution_scope_call_names(platform_helper_root))
assert platform_helper_required_calls.issubset(platform_helper_calls)

def assert_platform_helper_scope_contract(source):
    tree = ast.parse(source, filename="platform-helper-negative")
    assert len(tree.body) == 1 and isinstance(tree.body[0], ast.FunctionDef)
    calls = set(execution_scope_call_names(tree.body[0]))
    assert platform_helper_required_calls.issubset(calls), calls

for negative_label, negative_source in (
    (
        "platform-capability-dead",
        "def outcome():\n    if False:\n        phase_individual_signal_capable()\n    assert_phase_individual_signal_matrix()\n    assert_phase_actor_signals()\n",
    ),
    (
        "platform-matrix-nested",
        "def outcome():\n    phase_individual_signal_capable()\n    def nested():\n        assert_phase_individual_signal_matrix()\n    assert_phase_actor_signals()\n",
    ),
    (
        "platform-all-nonexec",
        "def outcome():\n    if False:\n        phase_individual_signal_capable()\n    def nested():\n        assert_phase_individual_signal_matrix()\n        assert_phase_actor_signals()\n",
    ),
):
    try:
        assert_platform_helper_scope_contract(negative_source)
    except AssertionError:
        pass
    else:
        raise AssertionError(f"platform helper AST guard accepted {negative_label}")

# Raw actor assertions are permitted only inside the capability-aware helper.
# Every live phase callsite must route through that helper (or the group helper
# that invokes it), so Darwin cannot silently regain nonempty PID ledgers.
assert "assert_phase_actor_signals" not in execution_scope_call_names(
    short_lived_function_index["run_live_pgid_escape_focus"]
)
assert "assert_phase_individual_signal_outcome" in execution_scope_call_names(
    short_lived_function_index["run_live_pgid_escape_focus"]
)
assert "assert_phase_individual_signal_outcome" in execution_scope_call_names(
    short_lived_function_index["assert_phase_group_failure"]
)
live_phase_start = contract_source.index(
    "\nphase_status, phase_events = phase_case_with_trace(",
    short_lived_fixture_start,
)
live_phase_end = contract_source.index("\noriginal_popen = runner.subprocess.Popen", live_phase_start)
live_phase_source = contract_source[live_phase_start:live_phase_end]
assert "assert_phase_actor_signals(" not in live_phase_source
assert "assert_phase_individual_signal_outcome(" in live_phase_source
assert "actual_holder_events" not in live_phase_source

def assert_live_scope_contract(label, scope_source, required_routes):
    scope_tree = ast.parse(scope_source, filename=f"live-phase:{label}")
    scope_root = scope_tree
    if len(scope_tree.body) == 1 and isinstance(scope_tree.body[0], ast.FunctionDef):
        scope_root = scope_tree.body[0]
    scope_calls = execution_scope_call_names(scope_root)
    assert set(required_routes).intersection(scope_calls), (label, scope_calls)
    for node in ast.walk(scope_tree):
        if not isinstance(node, ast.Call):
            continue
        if isinstance(node.func, ast.Name):
            assert node.func.id != "assert_phase_actor_signals", (label, node.lineno)
    for node in ast.walk(scope_tree):
        if not isinstance(node, ast.Assert):
            continue
        assert not (
            isinstance(node.test, ast.Name) and node.test.id == "events"
        ), (label, "raw assert events")
        segment = ast.get_source_segment(scope_source, node) or ""
        assert not any(
            ledger_name in segment
            for ledger_name in (
                "term_direct_ledger",
                "kill_direct_ledger",
                "term_process_ledger",
                "kill_process_ledger",
                "phase_direct_ledger(",
                "phase_process_ledger(",
            )
        ), (label, "raw individual ledger assertion")

def scoped_live_source(start_marker, end_marker, occurrence=0):
    start = short_lived_fixture_start - 1
    for _index in range(occurrence + 1):
        start = contract_source.index(start_marker, start + 1)
    end = contract_source.index(end_marker, start)
    return contract_source[start:end]

live_family_specs = (
    (
        "live-pgid-escape",
        ast.get_source_segment(
            short_lived_outer_source,
            short_lived_function_index["run_live_pgid_escape_focus"],
        ),
        ("assert_phase_individual_signal_outcome", "assert_phase_group_failure"),
    ),
    (
        "phase-group-scan-failure",
        scoped_live_source(
            'phase_status, phase_events = phase_case_with_trace(\n    "phase-group-scan-failure"',
            '\nphase_status, phase_events = phase_case_with_trace(\n    "phase-group-scan-success"',
        ),
        ("assert_phase_group_failure",),
    ),
    (
        "phase-group-scan-success",
        scoped_live_source(
            'phase_status, phase_events = phase_case_with_trace(\n    "phase-group-scan-success"',
            '\nfor error_type, label in ((PermissionError, "permission"), (OSError, "oserror")):',
        ),
        ("assert_phase_individual_signal_outcome",),
    ),
    (
        "normal-killpg-permission-oserror",
        scoped_live_source(
            'for error_type, label in ((PermissionError, "permission"), (OSError, "oserror")):',
            '\nphase_status, phase_events = phase_case_with_trace(\n    "normal-exec-transition-group-failure"',
        ),
        ("assert_phase_group_failure",),
    ),
    (
        "normal-exec-transition-group-failure",
        scoped_live_source(
            'phase_status, phase_events = phase_case_with_trace(\n    "normal-exec-transition-group-failure"',
            '\nfor error_type, label in ((PermissionError, "permission"), (OSError, "oserror")):',
        ),
        ("assert_phase_group_failure",),
    ),
    (
        "emergency-getpgid-permission-oserror",
        scoped_live_source(
            'for error_type, label in ((PermissionError, "permission"), (OSError, "oserror")):',
            '\nfailure_events, failure_original_kill, failure_original_killpg = install_phase_signal_trace()',
            occurrence=1,
        ),
        ("assert_phase_group_failure",),
    ),
    (
        "persistent-final-scan-failure",
        scoped_live_source(
            'failure_events, failure_original_kill, failure_original_killpg = install_phase_signal_trace()',
            '\ndef run_phase_registration_guard_case():',
        ),
        ("assert_phase_individual_signal_outcome",),
    ),
    (
        "registration-guard",
        ast.get_source_segment(
            short_lived_outer_source,
            short_lived_function_index["run_phase_registration_guard_case"],
        ),
        ("assert_phase_individual_signal_outcome",),
    ),
)
for family_label, family_source, required_routes in live_family_specs:
    assert family_source is not None
    assert_live_scope_contract(family_label, family_source, required_routes)

def assert_phase_group_scan_success_expectation_helper_shape(source):
    """Keep the capability-to-expectation mapping a single pure top-level helper."""
    tree = ast.parse(source, filename="phase-group-scan-success-helper")
    helper_defs = [
        node
        for node in ast.walk(tree)
        if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef))
        and node.name == "phase_group_scan_success_expectations"
    ]
    assert len(helper_defs) == 1
    helper = helper_defs[0]
    assert isinstance(helper, ast.FunctionDef)
    assert helper in tree.body
    assert helper.decorator_list == []
    assert helper.type_comment is None
    assert helper.returns is None
    assert helper.args.posonlyargs == []
    assert [argument.arg for argument in helper.args.args] == [
        "individual_signal_capable"
    ]
    assert all(
        argument.annotation is None and argument.type_comment is None
        for argument in helper.args.args
    )
    assert helper.args.defaults == []
    assert helper.args.vararg is None
    assert not helper.args.kwonlyargs
    assert helper.args.kw_defaults == []
    assert helper.args.kwarg is None
    assert len(helper.body) == 2
    type_guard, mapping_return = helper.body
    assert isinstance(type_guard, ast.If)
    assert type_guard.orelse == []
    assert len(type_guard.body) == 1
    assert isinstance(type_guard.body[0], ast.Raise)
    guard_raise = type_guard.body[0]
    assert guard_raise.cause is None
    assert (
        isinstance(type_guard.test, ast.Compare)
        and len(type_guard.test.ops) == 1
        and isinstance(type_guard.test.ops[0], ast.IsNot)
        and isinstance(type_guard.test.left, ast.Call)
        and isinstance(type_guard.test.left.func, ast.Name)
        and type_guard.test.left.func.id == "type"
        and len(type_guard.test.left.args) == 1
        and isinstance(type_guard.test.left.args[0], ast.Name)
        and type_guard.test.left.args[0].id == "individual_signal_capable"
        and not type_guard.test.left.keywords
        and len(type_guard.test.comparators) == 1
        and isinstance(type_guard.test.comparators[0], ast.Name)
        and type_guard.test.comparators[0].id == "bool"
    )
    assert (
        isinstance(guard_raise.exc, ast.Call)
        and isinstance(guard_raise.exc.func, ast.Name)
        and guard_raise.exc.func.id == "AssertionError"
        and len(guard_raise.exc.args) == 1
        and isinstance(guard_raise.exc.args[0], ast.Constant)
        and type(guard_raise.exc.args[0].value) is str
        and not guard_raise.exc.keywords
    )
    assert isinstance(mapping_return, ast.Return)
    stores = [
        node
        for node in ast.walk(tree)
        if isinstance(node, ast.Name)
        and isinstance(node.ctx, ast.Store)
        and node.id == "phase_group_scan_success_expectations"
    ]
    assert not stores
    returns = [
        node
        for node in ast.walk(helper)
        if isinstance(node, ast.Return)
    ]
    assert returns == [mapping_return]
    returned = mapping_return.value
    assert isinstance(returned, ast.IfExp)
    assert (
        isinstance(returned.test, ast.Name)
        and returned.test.id == "individual_signal_capable"
        and isinstance(returned.body, ast.Tuple)
        and len(returned.body.elts) == 2
        and all(isinstance(element, ast.Constant) for element in returned.body.elts)
        and type(returned.body.elts[0].value) is int
        and type(returned.body.elts[1].value) is bool
        and [element.value for element in returned.body.elts]
        == [1, True]
        and isinstance(returned.orelse, ast.Tuple)
        and len(returned.orelse.elts) == 2
        and all(isinstance(element, ast.Constant) for element in returned.orelse.elts)
        and type(returned.orelse.elts[0].value) is int
        and type(returned.orelse.elts[1].value) is bool
        and [element.value for element in returned.orelse.elts]
        == [0, False]
    )

def assert_phase_group_scan_success_expectation_scope(source):
    """Require one executable, capability-frozen success-case route."""
    tree = ast.parse(source, filename="phase-group-scan-success-scope")
    relevant_names = {
        "phase_group_scan_success_capability",
        "phase_group_scan_success_expected_wait_count",
        "phase_group_scan_success_expected_result",
        "phase_group_scan_success_expectations",
    }
    stores = [
        node.id
        for node in ast.walk(tree)
        if (
            isinstance(node, ast.Name)
            and isinstance(node.ctx, ast.Store)
            and node.id in relevant_names
        )
    ]
    assert {name: stores.count(name) for name in relevant_names} == {
        "phase_group_scan_success_capability": 1,
        "phase_group_scan_success_expected_wait_count": 1,
        "phase_group_scan_success_expected_result": 1,
        "phase_group_scan_success_expectations": 0,
    }

    capability_assignments = [
        node
        for node in tree.body
        if (
            isinstance(node, ast.Assign)
            and len(node.targets) == 1
            and isinstance(node.targets[0], ast.Name)
            and node.targets[0].id == "phase_group_scan_success_capability"
        )
    ]
    assert len(capability_assignments) == 1
    capability_assignment = capability_assignments[0]
    capability_value = capability_assignment.value
    assert (
        isinstance(capability_value, ast.Call)
        and isinstance(capability_value.func, ast.Name)
        and capability_value.func.id == "phase_individual_signal_capable"
        and not capability_value.args
        and not capability_value.keywords
    )

    expectation_assignments = [
        node
        for node in tree.body
        if (
            isinstance(node, ast.Assign)
            and len(node.targets) == 1
            and isinstance(node.targets[0], ast.Tuple)
            and len(node.targets[0].elts) == 2
            and all(isinstance(element, ast.Name) for element in node.targets[0].elts)
            and [
                element.id
                for element in node.targets[0].elts
            ]
            == [
                "phase_group_scan_success_expected_wait_count",
                "phase_group_scan_success_expected_result",
            ]
        )
    ]
    assert len(expectation_assignments) == 1
    expectation_assignment = expectation_assignments[0]
    expectation_value = expectation_assignment.value
    assert (
        isinstance(expectation_value, ast.Call)
        and isinstance(expectation_value.func, ast.Name)
        and expectation_value.func.id == "phase_group_scan_success_expectations"
        and len(expectation_value.args) == 1
        and isinstance(expectation_value.args[0], ast.Name)
        and expectation_value.args[0].id == "phase_group_scan_success_capability"
        and not expectation_value.keywords
    )

    success_assignments = [
        node
        for node in tree.body
        if (
            isinstance(node, ast.Assign)
            and len(node.targets) == 1
            and isinstance(node.targets[0], ast.Tuple)
            and len(node.targets[0].elts) == 2
            and all(isinstance(element, ast.Name) for element in node.targets[0].elts)
            and [
                element.id
                for element in node.targets[0].elts
            ]
            == ["phase_status", "phase_events"]
            and isinstance(node.value, ast.Call)
            and isinstance(node.value.func, ast.Name)
            and node.value.func.id == "phase_case_with_trace"
            and node.value.args
            and isinstance(node.value.args[0], ast.Constant)
            and node.value.args[0].value == "phase-group-scan-success"
        )
    ]
    assert len(success_assignments) == 1
    success_call = success_assignments[0].value
    assert (
        tree.body.index(capability_assignment)
        < tree.body.index(expectation_assignment)
        < tree.body.index(success_assignments[0])
    )
    success_calls = [
        node
        for node in ast.walk(tree)
        if (
            isinstance(node, ast.Call)
            and isinstance(node.func, ast.Name)
            and node.func.id == "phase_case_with_trace"
            and node.args
            and isinstance(node.args[0], ast.Constant)
            and node.args[0].value == "phase-group-scan-success"
        )
    ]
    assert success_calls == [success_call]
    keyword_values = {
        keyword.arg: keyword.value
        for keyword in success_call.keywords
        if keyword.arg is not None
    }
    assert {
        "expected_wait_count",
        "expected_result",
    }.issubset(keyword_values)
    assert (
        isinstance(keyword_values["expected_wait_count"], ast.Name)
        and keyword_values["expected_wait_count"].id
        == "phase_group_scan_success_expected_wait_count"
    )
    assert (
        isinstance(keyword_values["expected_result"], ast.Name)
        and keyword_values["expected_result"].id
        == "phase_group_scan_success_expected_result"
    )

    capability_calls = [
        node
        for node in ast.walk(tree)
        if (
            isinstance(node, ast.Call)
            and isinstance(node.func, ast.Name)
            and node.func.id == "phase_individual_signal_capable"
        )
    ]
    assert capability_calls == [capability_value]
    capability_function_loads = [
        node
        for node in ast.walk(tree)
        if (
            isinstance(node, ast.Name)
            and isinstance(node.ctx, ast.Load)
            and node.id == "phase_individual_signal_capable"
        )
    ]
    assert capability_function_loads == [capability_value.func]
    expectation_calls = [
        node
        for node in ast.walk(tree)
        if (
            isinstance(node, ast.Call)
            and isinstance(node.func, ast.Name)
            and node.func.id == "phase_group_scan_success_expectations"
        )
    ]
    assert expectation_calls == [expectation_value]
    expectation_function_loads = [
        node
        for node in ast.walk(tree)
        if (
            isinstance(node, ast.Name)
            and isinstance(node.ctx, ast.Load)
            and node.id == "phase_group_scan_success_expectations"
        )
    ]
    assert expectation_function_loads == [expectation_value.func]
    capability_loads = [
        node
        for node in ast.walk(tree)
        if (
            isinstance(node, ast.Name)
            and isinstance(node.ctx, ast.Load)
            and node.id == "phase_group_scan_success_capability"
        )
    ]
    assert capability_loads == [expectation_value.args[0]]
    for name, expected in (
        (
            "phase_group_scan_success_expected_wait_count",
            keyword_values["expected_wait_count"],
        ),
        (
            "phase_group_scan_success_expected_result",
            keyword_values["expected_result"],
        ),
    ):
        loads = [
            node
            for node in ast.walk(tree)
            if (
                isinstance(node, ast.Name)
                and isinstance(node.ctx, ast.Load)
                and node.id == name
            )
        ]
        assert loads == [expected]

assert_phase_group_scan_success_expectation_helper_shape(short_lived_outer_source)
for mutant_label, mutant_source in (
    (
        "helper-type-swapped",
        short_lived_outer_source.replace(
            "return (1, True) if individual_signal_capable else (0, False)",
            "return (True, 1) if individual_signal_capable else (False, 0)",
            1,
        ),
    ),
    (
        "helper-side-effect",
        short_lived_outer_source.replace(
            "def phase_group_scan_success_expectations(individual_signal_capable):\n",
            "def phase_group_scan_success_expectations(individual_signal_capable):\n"
            "    mutate_global_state()\n",
            1,
        ),
    ),
    (
        "helper-decorator",
        short_lived_outer_source.replace(
            "def phase_group_scan_success_expectations(individual_signal_capable):\n",
            "@side_effecting_decorator\n"
            "def phase_group_scan_success_expectations(individual_signal_capable):\n",
            1,
        ),
    ),
    (
        "helper-varargs",
        short_lived_outer_source.replace(
            "def phase_group_scan_success_expectations(individual_signal_capable):\n",
            "def phase_group_scan_success_expectations(*args, **kwargs):\n",
            1,
        ),
    ),
):
    try:
        assert_phase_group_scan_success_expectation_helper_shape(mutant_source)
    except AssertionError:
        pass
    else:
        raise AssertionError(f"group-scan helper AST guard accepted {mutant_label}")

phase_group_scan_success_source = scoped_live_source(
    "\nphase_group_scan_success_capability = phase_individual_signal_capable()",
    "\n(\n    normal_killpg_expected_status,",
)
assert_phase_group_scan_success_expectation_scope(phase_group_scan_success_source)

def assert_phase_group_scan_success_mutant_rejected(label, source):
    try:
        assert_phase_group_scan_success_expectation_scope(source)
    except AssertionError:
        return
    raise AssertionError(f"group-scan success AST guard accepted {label}")

success_call_marker = (
    'phase_status, phase_events = phase_case_with_trace(\n'
    '    "phase-group-scan-success"'
)
success_call_start = phase_group_scan_success_source.index(success_call_marker)
success_call_end = phase_group_scan_success_source.index(
    "\nfor phase_signum", success_call_start
)
success_call_source = phase_group_scan_success_source[
    success_call_start:success_call_end
]
success_call_indented = "\n".join(
    "    " + line for line in success_call_source.splitlines()
)
expectation_assignment_marker = (
    "(\n"
    "    phase_group_scan_success_expected_wait_count,\n"
    "    phase_group_scan_success_expected_result,\n"
    ") = phase_group_scan_success_expectations(phase_group_scan_success_capability)\n"
)
assert expectation_assignment_marker in phase_group_scan_success_source
success_before_mapping_source = phase_group_scan_success_source.replace(
    expectation_assignment_marker,
    "",
    1,
).replace(
    "\nfor phase_signum",
    "\n" + expectation_assignment_marker + "for phase_signum",
    1,
)
for mutant_label, mutant_source in (
    (
        "constant-expectation-reassignment",
        phase_group_scan_success_source.replace(
            success_call_marker,
            "phase_group_scan_success_expected_wait_count = 1\n"
            "phase_group_scan_success_expected_result = True\n"
            + success_call_marker,
            1,
        ),
    ),
    (
        "success-before-mapping",
        success_before_mapping_source,
    ),
    (
        "capability-alias",
        phase_group_scan_success_source.replace(
            "phase_group_scan_success_expectations(phase_group_scan_success_capability)",
            "phase_group_scan_success_expectations("
            "phase_group_scan_success_capability_alias)",
            1,
        ).replace(
            "phase_group_scan_success_capability = phase_individual_signal_capable()\n",
            "phase_group_scan_success_capability = phase_individual_signal_capable()\n"
            "phase_group_scan_success_capability_alias = "
            "phase_group_scan_success_capability\n",
            1,
        ),
    ),
    (
        "helper-lambda-rebinding",
        phase_group_scan_success_source.replace(
            "(\n    phase_group_scan_success_expected_wait_count,",
            "phase_group_scan_success_expectations = lambda _capability: (1, True)\n"
            "(\n    phase_group_scan_success_expected_wait_count,",
            1,
        ),
    ),
    (
        "capability-reprobe",
        phase_group_scan_success_source.replace(
            success_call_marker,
            "phase_group_scan_success_capability = phase_individual_signal_capable()\n"
            + success_call_marker,
            1,
        ),
    ),
    (
        "capability-function-alias-call",
        phase_group_scan_success_source.replace(
            "phase_group_scan_success_capability = phase_individual_signal_capable()\n",
            "probe = phase_individual_signal_capable\n"
            "_unused_probe_result = probe()\n"
            "phase_group_scan_success_capability = "
            "phase_individual_signal_capable()\n",
            1,
        ),
    ),
    (
        "expectation-function-alias-call",
        phase_group_scan_success_source.replace(
            "phase_group_scan_success_capability = phase_individual_signal_capable()\n",
            "helper_alias = phase_group_scan_success_expectations\n"
            "_unused_mapping = helper_alias(False)\n"
            "phase_group_scan_success_capability = "
            "phase_individual_signal_capable()\n",
            1,
        ),
    ),
    (
        "dead-success-call",
        phase_group_scan_success_source[:success_call_start]
        + "if False:\n"
        + success_call_indented
        + phase_group_scan_success_source[success_call_end:],
    ),
    (
        "nested-success-call",
        phase_group_scan_success_source[:success_call_start]
        + "def nested_success_case():\n"
        + success_call_indented
        + phase_group_scan_success_source[success_call_end:],
    ),
):
    assert_phase_group_scan_success_mutant_rejected(mutant_label, mutant_source)

def assert_normal_killpg_lifecycle_expectation_helper_shape(source):
    """Keep normal killpg lifecycle mapping exact, pure, and bool-only."""
    tree = ast.parse(source, filename="normal-killpg-lifecycle-helper")
    helpers = [
        node for node in ast.walk(tree)
        if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef))
        and node.name == "normal_killpg_lifecycle_expectations"
    ]
    assert len(helpers) == 1 and helpers[0] in tree.body
    expected = ast.parse(
        "def normal_killpg_lifecycle_expectations(individual_signal_capable):\n"
        "    if type(individual_signal_capable) is not bool:\n"
        "        raise AssertionError(\"normal killpg capability must be a bool\")\n"
        "    return (124, 1, True, 1, 0) if individual_signal_capable else (125, 0, False, 2, 1)\n"
    ).body[0]
    assert ast.dump(helpers[0], include_attributes=False) == ast.dump(
        expected, include_attributes=False
    )
    assert not [
        node
        for node in ast.walk(tree)
        if isinstance(node, ast.Name)
        and isinstance(node.ctx, (ast.Store, ast.Del))
        and node.id == "normal_killpg_lifecycle_expectations"
    ]

def assert_normal_killpg_lifecycle_expectation_scope(source):
    """Require one capability-frozen, top-level two-error-type lifecycle loop."""
    tree = ast.parse(source, filename="normal-killpg-lifecycle-scope")
    expected_names = (
        "normal_killpg_expected_status",
        "normal_killpg_expected_wait_count",
        "normal_killpg_expected_result",
        "normal_killpg_expected_invocation_count",
        "normal_killpg_expected_emergency_invocations",
    )
    relevant_names = {"phase_group_scan_success_capability", *expected_names}
    stores = [
        node.id for node in ast.walk(tree)
        if isinstance(node, ast.Name)
        and isinstance(node.ctx, ast.Store)
        and node.id in relevant_names
    ]
    assert {name: stores.count(name) for name in relevant_names} == {
        "phase_group_scan_success_capability": 1,
        **{name: 1 for name in expected_names},
    }

    assignments = [
        node for node in tree.body
        if isinstance(node, ast.Assign) and len(node.targets) == 1
    ]
    capability = [
        node for node in assignments
        if isinstance(node.targets[0], ast.Name)
        and node.targets[0].id == "phase_group_scan_success_capability"
    ]
    assert len(capability) == 1
    capability_value = capability[0].value
    assert (
        isinstance(capability_value, ast.Call)
        and isinstance(capability_value.func, ast.Name)
        and capability_value.func.id == "phase_individual_signal_capable"
        and not capability_value.args
        and not capability_value.keywords
    )

    mapping = [
        node for node in assignments
        if (
            isinstance(node.targets[0], ast.Tuple)
            and len(node.targets[0].elts) == 5
            and all(isinstance(element, ast.Name) for element in node.targets[0].elts)
            and [element.id for element in node.targets[0].elts] == list(expected_names)
        )
    ]
    assert len(mapping) == 1
    mapping_value = mapping[0].value
    assert (
        isinstance(mapping_value, ast.Call)
        and isinstance(mapping_value.func, ast.Name)
        and mapping_value.func.id == "normal_killpg_lifecycle_expectations"
        and len(mapping_value.args) == 1
        and isinstance(mapping_value.args[0], ast.Name)
        and mapping_value.args[0].id == "phase_group_scan_success_capability"
        and not mapping_value.keywords
    )

    expected_iter = ast.parse(
        '((PermissionError, "permission"), (OSError, "oserror"))',
        mode="eval",
    ).body
    loops = [
        node for node in tree.body
        if (
            isinstance(node, ast.For)
            and isinstance(node.target, ast.Tuple)
            and len(node.target.elts) == 2
            and all(isinstance(element, ast.Name) for element in node.target.elts)
            and [element.id for element in node.target.elts
                 if isinstance(element, ast.Name)] == ["error_type", "label"]
            and ast.dump(node.iter, include_attributes=False)
            == ast.dump(expected_iter, include_attributes=False)
        )
    ]
    assert len(loops) == 1
    lifecycle_loop = loops[0]
    assert tree.body.index(capability[0]) < tree.body.index(mapping[0]) < tree.body.index(
        lifecycle_loop
    )

    def direct_calls(name):
        return [
            node for node in ast.walk(lifecycle_loop)
            if isinstance(node, ast.Call)
            and isinstance(node.func, ast.Name)
            and node.func.id == name
        ]

    case_calls = direct_calls("phase_case_with_trace")
    assert len(case_calls) == 1
    case_call = case_calls[0]
    assert execution_scope_call_names(lifecycle_loop).count("phase_case_with_trace") == 1
    assert len(lifecycle_loop.body) == 2
    case_assignment = lifecycle_loop.body[0]
    assert (
        isinstance(case_assignment, ast.Assign)
        and len(case_assignment.targets) == 1
        and isinstance(case_assignment.targets[0], ast.Tuple)
        and len(case_assignment.targets[0].elts) == 2
        and all(isinstance(element, ast.Name) for element in case_assignment.targets[0].elts)
        and [element.id for element in case_assignment.targets[0].elts]
        == ["phase_status", "phase_events"]
        and case_assignment.value is case_call
    )
    expected_label = ast.parse('f"normal-killpg-{label}"', mode="eval").body
    assert (
        len(case_call.args) == 4
        and ast.dump(case_call.args[0], include_attributes=False)
        == ast.dump(expected_label, include_attributes=False)
        and isinstance(case_call.args[1], ast.Name)
        and case_call.args[1].id == "phase_direct_code"
        and isinstance(case_call.args[2], ast.Name)
        and case_call.args[2].id == "normal_killpg_expected_status"
        and isinstance(case_call.args[3], ast.Name)
        and case_call.args[3].id == "reserve_phase_identity"
    )
    keyword_values = {
        keyword.arg: keyword.value for keyword in case_call.keywords
        if keyword.arg is not None
    }
    assert len(case_call.keywords) == 6
    assert set(keyword_values) == {
        "killpg_error",
        "expected_wait_count",
        "expected_result",
        "expected_empty_ledgers",
        "expected_invocation_count",
        "expected_emergency_invocations",
    }
    assert (
        isinstance(keyword_values["killpg_error"], ast.Name)
        and keyword_values["killpg_error"].id == "error_type"
        and isinstance(keyword_values["expected_empty_ledgers"], ast.Constant)
        and type(keyword_values["expected_empty_ledgers"].value) is bool
        and keyword_values["expected_empty_ledgers"].value is False
    )
    for keyword_name, expected_name in {
        "expected_wait_count": "normal_killpg_expected_wait_count",
        "expected_result": "normal_killpg_expected_result",
        "expected_invocation_count": "normal_killpg_expected_invocation_count",
        "expected_emergency_invocations": "normal_killpg_expected_emergency_invocations",
    }.items():
        assert isinstance(keyword_values[keyword_name], ast.Name)
        assert keyword_values[keyword_name].id == expected_name

    group_calls = direct_calls("assert_phase_group_failure")
    assert len(group_calls) == 1
    group_call = group_calls[0]
    assert execution_scope_call_names(lifecycle_loop).count("assert_phase_group_failure") == 1
    expected_group_call = ast.parse(
        "assert_phase_group_failure(\n"
        "    phase_events,\n"
        "    coordinators[-1],\n"
        "    int(phase_saved_actor_entries()[\"direct-managed\"][\"pgid\"]),\n"
        "    True,\n"
        "    include_saved=True,\n"
        ")"
    ).body[0].value
    assert (
        isinstance(lifecycle_loop.body[1], ast.Expr)
        and lifecycle_loop.body[1].value is group_call
        and ast.dump(group_call, include_attributes=False)
        == ast.dump(expected_group_call, include_attributes=False)
        and
        len(group_call.args) == 4
        and isinstance(group_call.args[0], ast.Name)
        and group_call.args[0].id == "phase_events"
        and isinstance(group_call.args[3], ast.Constant)
        and type(group_call.args[3].value) is bool
        and group_call.args[3].value is True
        and len(group_call.keywords) == 1
        and group_call.keywords[0].arg == "include_saved"
        and isinstance(group_call.keywords[0].value, ast.Constant)
        and type(group_call.keywords[0].value.value) is bool
        and group_call.keywords[0].value.value is True
    )

    def named_calls(name):
        return [
            node for node in ast.walk(tree)
            if isinstance(node, ast.Call)
            and isinstance(node.func, ast.Name)
            and node.func.id == name
        ]

    def named_loads(name):
        return [
            node for node in ast.walk(tree)
            if isinstance(node, ast.Name)
            and isinstance(node.ctx, ast.Load)
            and node.id == name
        ]

    assert named_calls("phase_individual_signal_capable") == [capability_value]
    assert named_loads("phase_individual_signal_capable") == [capability_value.func]
    assert named_calls("normal_killpg_lifecycle_expectations") == [mapping_value]
    assert named_loads("normal_killpg_lifecycle_expectations") == [mapping_value.func]
    capability_loads = named_loads("phase_group_scan_success_capability")
    assert len(capability_loads) == 2 and capability_loads[-1] is mapping_value.args[0]
    for expected_name in expected_names:
        assert len(named_loads(expected_name)) == 1

assert_normal_killpg_lifecycle_expectation_helper_shape(short_lived_outer_source)
normal_killpg_lifecycle_source = scoped_live_source(
    "\nphase_group_scan_success_capability = phase_individual_signal_capable()",
    '\nphase_status, phase_events = phase_case_with_trace(\n    "normal-exec-transition-group-failure"',
)
assert_normal_killpg_lifecycle_expectation_scope(normal_killpg_lifecycle_source)
# Mutation guards prove that the live-family policy cannot regress to a bare
# event assertion, raw individual ledger expectation, or Linux-only helper.
for negative_label, negative_source in (
    ("bare-events", "assert events\n"),
    ("raw-ledger", "assert coordinator.term_process_ledger == set()\n"),
    ("raw-actor-signals", "assert_phase_actor_signals(events, 15, roles)\n"),
):
    try:
        assert_live_scope_contract(
            negative_label,
            negative_source + "assert_phase_individual_signal_outcome([], 15, c, roles)\n",
            ("assert_phase_individual_signal_outcome",),
        )
    except AssertionError:
        pass
    else:
        raise AssertionError(f"live AST guard accepted {negative_label} regression")

for negative_label, negative_source in (
    (
        "dead-if-route",
        "if False:\n    assert_phase_individual_signal_outcome([], 15, c, roles)\n",
    ),
    (
        "nested-def-route",
        "def outer_scope():\n    def dead_nested():\n        assert_phase_individual_signal_outcome([], 15, c, roles)\n    return None\n",
    ),
    (
        "return-route",
        "def outer_scope():\n    return\n    assert_phase_individual_signal_outcome([], 15, c, roles)\n",
    ),
    (
        "raise-route",
        "def outer_scope():\n    raise RuntimeError()\n    assert_phase_individual_signal_outcome([], 15, c, roles)\n",
    ),
    (
        "try-finally-route",
        "def outer_scope():\n    try:\n        return\n    finally:\n        cleanup()\n    assert_phase_individual_signal_outcome([], 15, c, roles)\n",
    ),
    (
        "decorator-route",
        "@assert_phase_individual_signal_outcome([], 15, c, roles)\ndef outer_scope():\n    pass\n",
    ),
    (
        "default-route",
        "def outer_scope(value=assert_phase_individual_signal_outcome([], 15, c, roles)):\n    pass\n",
    ),
    (
        "break-route",
        "def outer_scope():\n    while True:\n        break\n        assert_phase_individual_signal_outcome([], 15, c, roles)\n",
    ),
    (
        "continue-route",
        "def outer_scope():\n    while True:\n        continue\n        assert_phase_individual_signal_outcome([], 15, c, roles)\n",
    ),
):
    try:
        assert_live_scope_contract(
            negative_label,
            negative_source,
            ("assert_phase_individual_signal_outcome",),
        )
    except AssertionError:
        pass
    else:
        raise AssertionError(f"live AST guard accepted {negative_label} route")

def outer_scope_by_name(scope, name):
    if scope.get_name() == name:
        return scope
    for child in scope.get_children():
        found = outer_scope_by_name(child, name)
        if found is not None:
            return found
    return None

def assert_outer_identity_writer_shape(source):
    tree = ast.parse(source, filename="short-lived-outer-fixture")
    callback_nodes = [
        node
        for node in ast.walk(tree)
        if isinstance(node, ast.FunctionDef)
        and node.name == "release_after_observed_group"
    ]
    assert len(callback_nodes) == 1
    callback = callback_nodes[0]
    writer_calls = [
        statement.value
        for statement in callback.body
        if isinstance(statement, ast.Expr)
        and isinstance(statement.value, ast.Call)
        and isinstance(statement.value.func, ast.Name)
        and statement.value.func.id == "phase_write_identity_record"
    ]
    assert len(writer_calls) == 1
    writer_call = writer_calls[0]
    writer_name = writer_call.func.id
    assert writer_name == "phase_write_identity_record"
    assert (
        len(writer_call.args) == 2
        and all(isinstance(argument, ast.Name) for argument in writer_call.args)
        and [argument.id for argument in writer_call.args]
        == ["phase_escape_initial_record", "observed_record"]
        and not writer_call.keywords
    )
    assert not [
        node
        for node in ast.walk(tree)
        if isinstance(node, ast.Name)
        and node.id == "write_identity"
        and isinstance(node.ctx, ast.Load)
    ]
    module_writer_defs = [
        node
        for node in tree.body
        if isinstance(node, ast.FunctionDef) and node.name == writer_name
    ]
    assert len(module_writer_defs) == 1
    assert module_writer_defs[0].lineno < writer_call.lineno

    compile(source, "short-lived-outer-fixture", "exec")
    module_scope = symtable.symtable(source, "short-lived-outer-fixture", "exec")
    writer_symbol = module_scope.lookup(writer_name)
    assert writer_symbol.is_local() and writer_symbol.is_namespace()
    callback_scope = outer_scope_by_name(module_scope, "release_after_observed_group")
    assert callback_scope is not None
    callback_writer_symbol = callback_scope.lookup(writer_name)
    assert callback_writer_symbol.is_global() and callback_writer_symbol.is_referenced()
    try:
        old_writer_symbol = callback_scope.lookup("write_identity")
    except KeyError:
        pass
    else:
        assert not old_writer_symbol.is_referenced()

assert_outer_identity_writer_shape(short_lived_outer_source)

negative_outer_dead_writer_source = (
    "def phase_write_identity_record(path, payload):\n"
    "    pass\n"
    "def release_after_observed_group(process_group_id, saved_members, saved_identity):\n"
    "    return None\n"
    "def dead_definition():\n"
    "    phase_write_identity_record('dead', {})\n"
)
try:
    assert_outer_identity_writer_shape(negative_outer_dead_writer_source)
except AssertionError:
    pass
else:
    raise AssertionError("outer writer AST guard accepted a callback-external dead definition")

negative_outer_nested_dead_writer_source = (
    "def phase_write_identity_record(path, payload):\n"
    "    pass\n"
    "def release_after_observed_group(process_group_id, saved_members, saved_identity):\n"
    "    def nested_dead_definition():\n"
    "        phase_write_identity_record('dead', {})\n"
    "    return None\n"
)
try:
    assert_outer_identity_writer_shape(negative_outer_nested_dead_writer_source)
except AssertionError:
    pass
else:
    raise AssertionError("outer writer AST guard accepted a callback-nested dead definition")

negative_outer_unreachable_writer_source = (
    "def phase_write_identity_record(path, payload):\n"
    "    pass\n"
    "def release_after_observed_group(process_group_id, saved_members, saved_identity):\n"
    "    if False:\n"
    "        phase_write_identity_record('unreachable', {})\n"
)
try:
    assert_outer_identity_writer_shape(negative_outer_unreachable_writer_source)
except AssertionError:
    pass
else:
    raise AssertionError("outer writer AST guard accepted an unreachable writer call")

negative_outer_unbound_writer_source = (
    "def release_after_observed_group(process_group_id, saved_members, saved_identity):\n"
    "    write_identity('identity', {})\n"
)
try:
    assert_outer_identity_writer_shape(negative_outer_unbound_writer_source)
except AssertionError:
    pass
else:
    raise AssertionError("outer writer symtable guard accepted an unbound global")

assert_phase_runtime_source_shape(phase_runtime_source)
_, phase_runtime_assignments = phase_assignment_nodes(phase_runtime_source)
phase_runtime_values = {
    "runner_path": "/tmp/export_command_runner.py",
    "phase_escape_release": "/tmp/phase-escape.release",
    "phase_escape_moved_record": "/tmp/phase-escape.moved",
    "phase_direct_pid": "/tmp/direct.pid",
    "phase_lease_pid": "/tmp/lease.pid",
    "phase_stdio_pid": "/tmp/stdio.pid",
    "phase_saved_record": "/tmp/saved.json",
    "phase_cooperative_exit": "/tmp/cooperative.exit",
    "root": "/tmp/phase-root",
    "phase_root_anchor": (1, 2, 3, 4),
    "phase_exec_release": "/tmp/phase-exec.release",
}
for phase_name in PHASE_RUNTIME_SNIPPET_NAMES:
    phase_node = phase_runtime_assignments[phase_name]
    phase_runtime_values[phase_name] = eval(
        compile(ast.Expression(phase_node.value), "phase-runtime-assignment", "eval"),
        phase_runtime_values,
    )
phase_registry_node = phase_runtime_assignments["phase_runtime_snippet_registry"]
phase_runtime_values["phase_runtime_snippet_registry"] = eval(
    compile(ast.Expression(phase_registry_node.value), "phase-runtime-registry", "eval"),
    phase_runtime_values,
)
phase_dynamic_names_node = phase_runtime_assignments["phase_dynamic_import_snippet_names"]
phase_runtime_values["phase_dynamic_import_snippet_names"] = eval(
    compile(ast.Expression(phase_dynamic_names_node.value), "phase-runtime-dynamic-names", "eval"),
    phase_runtime_values,
)
validate_phase_snippet_registry(
    phase_runtime_values["phase_runtime_snippet_registry"],
    phase_runtime_values["phase_dynamic_import_snippet_names"],
    PHASE_RUNTIME_SNIPPET_NAMES,
)

def assert_identity_sampling_helper_shape(source):
    """Require bounded, consecutive identity sampling in the generated fixture."""
    tree = ast.parse(source, filename="phase-identity-tools")
    helper_nodes = [
        node
        for node in tree.body
        if isinstance(node, ast.FunctionDef) and node.name == "identity_for_pid"
    ]
    assert len(helper_nodes) == 1
    helper = helper_nodes[0]
    assert [argument.arg for argument in helper.args.args] == ["pid", "role", "generation"]
    assert [argument.arg for argument in helper.args.kwonlyargs] == [
        "clock", "sleeper", "sample_provider"
    ]

    deadline_constants = [
        node
        for node in tree.body
        if isinstance(node, ast.Assign)
        and len(node.targets) == 1
        and isinstance(node.targets[0], ast.Name)
        and node.targets[0].id == "IDENTITY_SAMPLE_DEADLINE_SECONDS"
    ]
    assert len(deadline_constants) == 1
    deadline_value = deadline_constants[0].value
    assert isinstance(deadline_value, ast.Constant) and deadline_value.value == 0.5

    interval_constants = [
        node
        for node in tree.body
        if isinstance(node, ast.Assign)
        and len(node.targets) == 1
        and isinstance(node.targets[0], ast.Name)
        and node.targets[0].id == "IDENTITY_SAMPLE_INTERVAL_SECONDS"
    ]
    assert len(interval_constants) == 1
    interval_value = interval_constants[0].value
    assert isinstance(interval_value, ast.Constant) and interval_value.value == 0.01

    def call_is(node, name, arguments=None):
        if not (
            isinstance(node, ast.Call)
            and isinstance(node.func, ast.Name)
            and node.func.id == name
            and not node.keywords
        ):
            return False
        if arguments is None:
            return True
        return len(node.args) == len(arguments) and all(
            isinstance(argument, ast.Name) and argument.id == expected
            for argument, expected in zip(node.args, arguments)
        )

    deadline_assignments = [
        node
        for node in ast.walk(helper)
        if isinstance(node, ast.Assign)
        and len(node.targets) == 1
        and isinstance(node.targets[0], ast.Name)
        and node.targets[0].id == "deadline"
    ]
    assert len(deadline_assignments) == 1
    deadline_expression = deadline_assignments[0].value
    assert (
        isinstance(deadline_expression, ast.BinOp)
        and isinstance(deadline_expression.op, ast.Add)
        and isinstance(deadline_expression.left, ast.Call)
        and isinstance(deadline_expression.left.func, ast.Name)
        and deadline_expression.left.func.id == "clock"
        and not deadline_expression.left.args
        and isinstance(deadline_expression.right, ast.Name)
        and deadline_expression.right.id == "IDENTITY_SAMPLE_DEADLINE_SECONDS"
    )

    while_nodes = [node for node in ast.walk(helper) if isinstance(node, ast.While)]
    assert len(while_nodes) == 1
    retry_loop = while_nodes[0]
    assert (
        isinstance(retry_loop.test, ast.Compare)
        and len(retry_loop.test.ops) == 1
        and isinstance(retry_loop.test.ops[0], ast.Lt)
        and call_is(retry_loop.test.left, "clock", [])
        and len(retry_loop.test.comparators) == 1
        and isinstance(retry_loop.test.comparators[0], ast.Name)
        and retry_loop.test.comparators[0].id == "deadline"
    )
    assert not [
        node
        for node in ast.walk(helper)
        if isinstance(node, ast.Call)
        and isinstance(node.func, ast.Name)
        and node.func.id == "range"
        and any(
            isinstance(argument, ast.Constant) and argument.value == 2
            for argument in node.args
        )
    ]

    sample_calls = [
        node
        for node in ast.walk(helper)
        if call_is(node, "sample_provider", ["pid"])
    ]
    assert len(sample_calls) == 1
    match_calls = [
        node
        for node in ast.walk(helper)
        if call_is(
            node,
            "identity_samples_match",
            ["previous", "current"],
        )
    ]
    assert len(match_calls) == 1
    match_ifs = [
        node
        for node in ast.walk(helper)
        if isinstance(node, ast.If)
        and any(candidate is match_calls[0] for candidate in ast.walk(node.test))
    ]
    assert len(match_ifs) == 1
    assert any(isinstance(node, ast.Return) for node in ast.walk(match_ifs[0]))

    try_nodes = [node for node in ast.walk(helper) if isinstance(node, ast.Try)]
    assert len(try_nodes) == 1
    sample_try = try_nodes[0]
    assert len(sample_try.handlers) == 1
    transient_handler = sample_try.handlers[0]
    assert transient_handler.type is not None
    assert (
        isinstance(transient_handler.type, ast.Tuple)
        and {
            element.id
            for element in transient_handler.type.elts
            if isinstance(element, ast.Name)
        }
        == {"OSError", "RuntimeError", "ValueError"}
        and any(
            isinstance(element, ast.Attribute)
            and isinstance(element.value, ast.Name)
            and element.value.id == "subprocess"
            and element.attr == "CalledProcessError"
            for element in transient_handler.type.elts
        )
    )
    assert any(
        isinstance(node, ast.Assign)
        and len(node.targets) == 1
        and isinstance(node.targets[0], ast.Name)
        and node.targets[0].id == "previous"
        and isinstance(node.value, ast.Constant)
        and node.value.value is None
        for node in ast.walk(transient_handler)
    )

    assert any(
        isinstance(node, ast.Assign)
        and len(node.targets) == 1
        and isinstance(node.targets[0], ast.Name)
        and node.targets[0].id == "previous"
        and isinstance(node.value, ast.Name)
        and node.value.id == "current"
        for statement in sample_try.orelse
        for node in ast.walk(statement)
    )
    assert any(
        isinstance(node, ast.If)
        and isinstance(node.test, ast.Compare)
        and len(node.test.ops) == 1
        and isinstance(node.test.ops[0], ast.GtE)
        and call_is(node.test.left, "clock", [])
        and len(node.test.comparators) == 1
        and isinstance(node.test.comparators[0], ast.Name)
        and node.test.comparators[0].id == "deadline"
        and any(
            isinstance(child, ast.Assign)
            and len(child.targets) == 1
            and isinstance(child.targets[0], ast.Name)
            and child.targets[0].id == "previous"
            and isinstance(child.value, ast.Constant)
            and child.value.value is None
            for child in node.body
        )
        and any(isinstance(child, ast.Break) for child in node.body)
        for node in ast.walk(sample_try)
    )
    assert any(
        isinstance(node, ast.If)
        and isinstance(node.test, ast.Compare)
        and len(node.test.ops) == 1
        and isinstance(node.test.ops[0], ast.LtE)
        and isinstance(node.test.left, ast.Name)
        and node.test.left.id == "remaining"
        and len(node.test.comparators) == 1
        and isinstance(node.test.comparators[0], ast.Constant)
        and node.test.comparators[0].value == 0
        and len(node.body) == 1
        and isinstance(node.body[0], ast.Break)
        for node in ast.walk(helper)
    )
    assert any(
        call_is(node, "sleeper")
        for node in ast.walk(helper)
    )
    assert "clock = time.monotonic if clock is None else clock" in source
    assert "sleeper = time.sleep if sleeper is None else sleeper" in source

def assert_saved_identity_sampling_route(source):
    """Keep the saved-only record on the bounded helper, at a reachable callsite."""
    tree = ast.parse(source, filename="phase-direct-code")
    assignments = [
        node
        for node in tree.body
        if isinstance(node, ast.Assign)
        and len(node.targets) == 1
        and isinstance(node.targets[0], ast.Name)
        and node.targets[0].id == "saved_identity"
    ]
    assert len(assignments) == 1
    value = assignments[0].value
    assert (
        isinstance(value, ast.Call)
        and isinstance(value.func, ast.Name)
        and value.func.id == "identity_for_pid"
        and not value.keywords
        and len(value.args) == 3
        and isinstance(value.args[0], ast.Attribute)
        and isinstance(value.args[0].value, ast.Name)
        and value.args[0].value.id == "saved_child"
        and value.args[0].attr == "pid"
        and isinstance(value.args[1], ast.Constant)
        and value.args[1].value == "saved-only"
        and isinstance(value.args[2], ast.Name)
        and value.args[2].id == "generation"
    )
    assert not [
        node
        for node in ast.walk(tree)
        if isinstance(node, ast.Call)
        and isinstance(node.func, ast.Name)
        and node.func.id == "_identity_sample"
    ]

identity_tools_source = phase_runtime_values["phase_identity_tools"]
assert_identity_sampling_helper_shape(identity_tools_source)
assert_saved_identity_sampling_route(phase_runtime_values["phase_direct_code"])

negative_identity_sources = (
    identity_tools_source.replace(
        "while clock() < deadline:", "for _attempt in range(2):", 1
    ),
    identity_tools_source.replace(
        "identity_samples_match(previous, current)", "True", 1
    ),
    identity_tools_source.replace(
        "deadline = clock() + IDENTITY_SAMPLE_DEADLINE_SECONDS",
        "while True:\n        pass",
        1,
    ),
)
for negative_identity_source in negative_identity_sources:
    try:
        assert_identity_sampling_helper_shape(negative_identity_source)
    except AssertionError:
        pass
    else:
        raise AssertionError("identity sampling AST guard accepted an unsafe retry mutant")

negative_saved_route = phase_runtime_values["phase_direct_code"].replace(
    "saved_identity=identity_for_pid(saved_child.pid, 'saved-only', generation)",
    "saved_identity=_identity_sample(saved_child.pid)",
    1,
)
try:
    assert_saved_identity_sampling_route(negative_saved_route)
except AssertionError:
    pass
else:
    raise AssertionError("saved identity AST guard accepted raw one-shot sampling")

def execute_identity_sampling_fixture():
    """Exercise the actual generated helper without process, signal, or file state."""
    generation_tree = ast.parse(
        phase_runtime_values["phase_generation_tools"],
        filename="phase-generation-tools",
    )
    identity_tree = ast.parse(identity_tools_source, filename="phase-identity-tools")
    generation_names = {
        "IDENTITY_STABLE_FIELDS",
        "command_fingerprint_is_valid",
        "identity_samples_match",
    }
    identity_names = {
        "IDENTITY_SAMPLE_DEADLINE_SECONDS",
        "IDENTITY_SAMPLE_INTERVAL_SECONDS",
        "identity_for_pid",
    }
    selected_nodes = [
        node
        for node in (*generation_tree.body, *identity_tree.body)
        if (
            isinstance(node, (ast.Assign, ast.FunctionDef))
            and (
                any(
                    isinstance(target, ast.Name) and target.id in generation_names | identity_names
                    for target in getattr(node, "targets", [])
                )
                or isinstance(node, ast.FunctionDef) and node.name in generation_names | identity_names
            )
        )
    ]
    namespace = {
        "subprocess": subprocess,
        "time": SimpleNamespace(monotonic=lambda: 0.0, sleep=lambda _delay: None),
    }
    exec(
        compile(
            ast.fix_missing_locations(ast.Module(body=selected_nodes, type_ignores=[])),
            "identity-sampling-pure-fixture",
            "exec",
        ),
        namespace,
    )
    identity_for_pid = namespace["identity_for_pid"]
    fingerprint_a = "sha256:" + "a" * 64
    fingerprint_b = "sha256:" + "b" * 64
    base = {
        "pid": 11,
        "start": "start-a",
        "ppid": 12,
        "pgid": 13,
        "sid": 14,
        "command": fingerprint_a,
        "process_generation": "darwin:1:11",
        "state": "S",
    }

    class FakeClock:
        def __init__(self):
            self.now = 0.0
            self.sleeps = []

        def __call__(self):
            return self.now

        def sleep(self, delay):
            self.sleeps.append(delay)
            self.now += delay

    class SampleProvider:
        def __init__(self, values, fallback=None, cycle=False):
            self.values = list(values)
            self.fallback = fallback
            self.cycle = cycle
            self.calls = 0

        def __call__(self, _pid):
            index = self.calls
            self.calls += 1
            if self.cycle:
                value = self.values[index % len(self.values)]
            elif index < len(self.values):
                value = self.values[index]
            else:
                value = self.fallback
            if isinstance(value, BaseException):
                raise value
            return dict(value)

    def reject(values, fallback=None, cycle=False):
        clock = FakeClock()
        provider = SampleProvider(values, fallback=fallback, cycle=cycle)
        try:
            identity_for_pid(
                11,
                "saved-only",
                "generation",
                clock=clock,
                sleeper=clock.sleep,
                sample_provider=provider,
            )
        except RuntimeError:
            return provider, clock
        raise AssertionError("identity sampling fixture unexpectedly accepted a sequence")

    clock = FakeClock()
    accepted = identity_for_pid(
        11,
        "saved-only",
        "generation",
        clock=clock,
        sleeper=clock.sleep,
        sample_provider=SampleProvider(
            [{**base, "command": fingerprint_a}, {**base, "command": fingerprint_b}, {**base, "command": fingerprint_b}]
        ),
    )
    assert accepted["command"] == fingerprint_b
    assert accepted["role"] == "saved-only"
    assert accepted["generation"] == "generation"

    state_clock = FakeClock()
    state_accepted = identity_for_pid(
        11,
        "saved-only",
        "generation",
        clock=state_clock,
        sleeper=state_clock.sleep,
        sample_provider=SampleProvider([{**base, "state": "S"}, {**base, "state": "Ss"}]),
    )
    assert state_accepted["state"] == "Ss"

    reject([base, {**base, "command": fingerprint_b}], fallback=RuntimeError("end"))
    reject([base, {**base, "command": fingerprint_b}], cycle=True)

    for field, value in {
        "pid": 99,
        "command": fingerprint_b,
        "ppid": 99,
        "pgid": 99,
        "sid": 99,
        "start": "start-b",
        "process_generation": "darwin:1:99",
    }.items():
        reject([base, {**base, field: value}], fallback=RuntimeError("end"))

    for invalid_state in ("Z", "", 1):
        reject([base, {**base, "state": invalid_state}], fallback=RuntimeError("end"))

    for transient in (
        OSError("transient"),
        RuntimeError("transient"),
        ValueError("transient"),
        subprocess.CalledProcessError(1, ["ps"]),
    ):
        clock = FakeClock()
        provider = SampleProvider([base, transient, base, base])
        accepted = identity_for_pid(
            11,
            "saved-only",
            "generation",
            clock=clock,
            sleeper=clock.sleep,
            sample_provider=provider,
        )
        assert accepted["pid"] == 11
        assert provider.calls == 4

    class BoundaryClock:
        def __init__(self):
            self.now = 0.0

        def __call__(self):
            return self.now

        def sleep(self, _delay):
            raise AssertionError("deadline-boundary fixture slept at the deadline")

    boundary_clock = BoundaryClock()
    class SlowBoundaryProvider:
        calls = 0

        def __call__(self, _pid):
            self.calls += 1
            boundary_clock.now = 0.5
            return dict(base)

    boundary_provider = SlowBoundaryProvider()
    try:
        identity_for_pid(
            11,
            "saved-only",
            "generation",
            clock=boundary_clock,
            sleeper=boundary_clock.sleep,
            sample_provider=boundary_provider,
        )
    except RuntimeError:
        pass
    else:
        raise AssertionError("deadline boundary accepted a sample at the deadline")
    assert boundary_provider.calls == 1

execute_identity_sampling_fixture()

negative_runtime_source = phase_runtime_source + (
    "\nphase_individual_copy = (\n"
    '    f"import importlib.util\\n"\n'
    '    "_generation_spec=importlib.util.spec_from_file_location(phase_mutant, stub.py)\\n"\n'
    '    "_generation_runner=importlib.util.module_from_spec(_generation_spec)\\n"\n'
    '    "sys.modules[_generation_spec.name]=_generation_runner\\n"\n'
    '    "_generation_spec.loader.exec_module(_generation_runner)\\n"\n'
    ")\n"
)
try:
    assert_phase_runtime_source_shape(negative_runtime_source)
except AssertionError:
    pass
else:
    raise AssertionError("individual dynamic-import copy was not rejected")

negative_registry = dict(phase_runtime_values["phase_runtime_snippet_registry"])
negative_registry["phase_generation_tools"] = (
    "import importlib.util\n"
    "_generation_spec=importlib.util.spec_from_file_location('phase_mutant', 'stub.py')\n"
    "_generation_runner=importlib.util.module_from_spec(_generation_spec)\n"
    "sys.modules[_generation_spec.name]=_generation_runner\n"
    "_generation_spec.loader.exec_module(_generation_runner)\n"
)
ast.parse(negative_registry["phase_generation_tools"], filename="phase-runtime-negative")
negative_helper_calls = []
original_assert_dynamic_import_order = assert_dynamic_import_order
def tracing_assert_dynamic_import_order(name, source):
    negative_helper_calls.append(name)
    return original_assert_dynamic_import_order(name, source)
assert_dynamic_import_order = tracing_assert_dynamic_import_order
try:
    validate_phase_snippet_registry(
        negative_registry,
        phase_runtime_values["phase_dynamic_import_snippet_names"],
        PHASE_RUNTIME_SNIPPET_NAMES,
    )
except AssertionError:
    pass
else:
    raise AssertionError("sys-less individual dynamic-import copy was not rejected")
finally:
    assert_dynamic_import_order = original_assert_dynamic_import_order
assert "phase_generation_tools" in negative_helper_calls

tree = ast.parse(runner_source)
functions = {
    node.name: ast.get_source_segment(runner_source, node)
    for node in ast.walk(tree)
    if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef))
}
for name, generation_helper in (
    ("_signal_saved_process", "_saved_generation_matches"),
    ("_signal_one_lease_holder", "_pidfd_generation_matches"),
    ("_signal_one_secondary_holder", "_pidfd_generation_matches"),
):
    body = functions[name]
    assert body is not None
    open_position = body.index("_open_individual_pidfd")
    check_position = body.index(generation_helper)
    send_position = body.index("signal.pidfd_send_signal")
    assert open_position < check_position < send_position

trace_start = contract_source.index("def install_" + "phase_signal_trace")
trace_end = contract_source.index("def restore_" + "phase_signal_trace", trace_start)
trace_source = contract_source[trace_start:trace_end]
for marker in ("pidfd-open", "pidfd-generation", "pidfd"):
    assert marker in trace_source
assert "return traced_kill" not in trace_source
assert "generation_fds = set()" in trace_source
generation_supplement_position = trace_source.index(
    "if int(fd) not in generation_fds:"
)
generation_send_position = trace_source.index('events.append(("pidfd",')
assert generation_supplement_position < generation_send_position
assert trace_source.count("generation_fds.add") >= 3
assert "generation_fds.discard" in trace_source
assert "if int(fd) not in sent_fds:" in trace_source
assert "events[:] = [" in trace_source
trace_tree = ast.parse(trace_source, filename="phase-signal-trace-source")
install_node = next(
    node
    for node in trace_tree.body
    if isinstance(node, ast.FunctionDef) and node.name == "install_phase_signal_trace"
)
traced_kill_node = next(
    node
    for node in ast.walk(install_node)
    if isinstance(node, ast.FunctionDef) and node.name == "traced_kill"
)
assert traced_kill_node.body and isinstance(traced_kill_node.body[0], ast.If)
probe_guard = traced_kill_node.body[0]
assert (
    isinstance(probe_guard.test, ast.Compare)
    and isinstance(probe_guard.test.left, ast.Name)
    and probe_guard.test.left.id == "signum"
    and len(probe_guard.test.ops) == 1
    and isinstance(probe_guard.test.ops[0], ast.Eq)
    and len(probe_guard.test.comparators) == 1
    and isinstance(probe_guard.test.comparators[0], ast.Constant)
    and probe_guard.test.comparators[0].value == 0
)
assert not probe_guard.orelse
assert len(probe_guard.body) == 1 and isinstance(probe_guard.body[0], ast.Return)
probe_return = probe_guard.body[0].value
assert (
    isinstance(probe_return, ast.Call)
    and isinstance(probe_return.func, ast.Name)
    and probe_return.func.id == "original_kill"
    and len(probe_return.args) == 2
    and not probe_return.keywords
    and all(isinstance(argument, ast.Name) for argument in probe_return.args)
    and [argument.id for argument in probe_return.args] == ["pid", "signum"]
)
handoff_generation_regex = r"(?:linux:[0-9]+|darwin:[0-9]+:[0-9]+)"
assert f'fullmatch(r"{handoff_generation_regex}", record["generation"])' in contract_source
generation_pattern = re.compile(handoff_generation_regex)
assert generation_pattern.fullmatch("linux:123456")
assert generation_pattern.fullmatch("darwin:1700000000:123456")
assert not generation_pattern.fullmatch(r"linux:\\d+")
assert not generation_pattern.fullmatch("linux:")
PY
}

assert_static_process_contract

cleanup() {
    local exit_status="$?"
    trap - EXIT HUP INT TERM
    [[ "$exit_status" == "0" ]] || transition_cleanup_failed=1
    if [[ "$generation_baseline_pid" =~ ^[0-9]+$ ]] && kill -0 "$generation_baseline_pid" 2>/dev/null; then
        generation_current_start="$(precise_generation_for_pid "$generation_baseline_pid" 2>/dev/null || true)"
        generation_current_group="$(ps -o pgid= -p "$generation_baseline_pid" 2>/dev/null | tr -d ' ' || true)"
        generation_current_command="$(ps -o command= -p "$generation_baseline_pid" 2>/dev/null | sed 's/^ *//; s/ *$//' || true)"
        if [[ "$generation_current_start" == "$generation_baseline_start" && "$generation_current_group" == "$generation_baseline_group" && "$generation_current_command" == "$generation_baseline_command" ]]; then
            kill -KILL "$generation_baseline_pid" 2>/dev/null || true
            wait "$generation_baseline_pid" 2>/dev/null || true
        else
            generation_cleanup_failed=1
        fi
    fi
    if [[ "$generation_new_pid" =~ ^[0-9]+$ ]] && kill -0 "$generation_new_pid" 2>/dev/null; then
        generation_current_start="$(precise_generation_for_pid "$generation_new_pid" 2>/dev/null || true)"
        generation_current_group="$(ps -o pgid= -p "$generation_new_pid" 2>/dev/null | tr -d ' ' || true)"
        generation_current_command="$(ps -o command= -p "$generation_new_pid" 2>/dev/null | sed 's/^ *//; s/ *$//' || true)"
        if [[ "$generation_current_start" == "$generation_new_generation" && "$generation_current_group" == "$generation_new_group" && "$generation_current_command" == "$generation_new_command" ]]; then
            kill -KILL "$generation_new_pid" 2>/dev/null || true
            for _generation_attempt in $(seq 1 100); do
                generation_new_state="$(ps -o stat= -p "$generation_new_pid" 2>/dev/null | tr -d ' ' || true)"
                [[ -z "$generation_new_state" || "$generation_new_state" == Z* ]] && break
                sleep 0.01
            done
            [[ -z "$generation_new_state" || "$generation_new_state" == Z* ]] || generation_cleanup_failed=1
        else
            generation_cleanup_failed=1
        fi
    fi
    if [[ "$transition_target_pid" =~ ^[0-9]+$ && -n "$transition_target_start" && -n "$transition_target_group" ]] && kill -0 "$transition_target_pid" 2>/dev/null; then
        current_transition_target_start="$(precise_generation_for_pid "$transition_target_pid" 2>/dev/null || true)"
        current_transition_target_parent="$(ps -o ppid= -p "$transition_target_pid" 2>/dev/null | tr -d ' ' || true)"
        current_transition_target_group="$(ps -o pgid= -p "$transition_target_pid" 2>/dev/null | tr -d ' ' || true)"
        current_transition_target_command="$(ps -o command= -p "$transition_target_pid" 2>/dev/null | sed 's/^ *//; s/ *$//' || true)"
        current_transition_runner_start="$(precise_generation_for_pid "$transition_runner_pid" 2>/dev/null || true)"
        current_transition_runner_parent="$(ps -o ppid= -p "$transition_runner_pid" 2>/dev/null | tr -d ' ' || true)"
        current_transition_runner_group="$(ps -o pgid= -p "$transition_runner_pid" 2>/dev/null | tr -d ' ' || true)"
        current_transition_runner_command="$(ps -o command= -p "$transition_runner_pid" 2>/dev/null | sed 's/^ *//; s/ *$//' || true)"
        if [[ "$current_transition_target_start" == "$transition_target_generation" && "$current_transition_target_parent" == "$transition_target_parent" && "$current_transition_target_group" == "$transition_target_group" && "$current_transition_target_command" == "$transition_target_command" && "$current_transition_runner_start" == "$transition_runner_generation" && "$current_transition_runner_parent" == "$transition_runner_parent" && "$current_transition_runner_group" == "$transition_runner_group" && "$current_transition_runner_command" == "$transition_runner_command" ]]; then
            kill -KILL "$transition_target_pid" 2>/dev/null || true
        else
            transition_cleanup_failed=1
        fi
    fi
    if [[ "$transition_runner_pid" =~ ^[0-9]+$ && -n "$transition_runner_start" && -n "$transition_runner_group" ]] && kill -0 "$transition_runner_pid" 2>/dev/null; then
        current_transition_start="$(precise_generation_for_pid "$transition_runner_pid" 2>/dev/null || true)"
        current_transition_parent="$(ps -o ppid= -p "$transition_runner_pid" 2>/dev/null | tr -d ' ' || true)"
        current_transition_group="$(ps -o pgid= -p "$transition_runner_pid" 2>/dev/null | tr -d ' ' || true)"
        current_transition_command="$(ps -o command= -p "$transition_runner_pid" 2>/dev/null | sed 's/^ *//; s/ *$//' || true)"
        if [[ "$current_transition_start" == "$transition_runner_generation" && "$current_transition_parent" == "$transition_runner_parent" && "$current_transition_group" == "$transition_runner_group" && "$current_transition_command" == "$transition_runner_command" ]]; then
            kill -KILL "$transition_runner_pid" 2>/dev/null || true
        else
            transition_cleanup_failed=1
        fi
        wait "$transition_runner_pid" 2>/dev/null || true
    fi
    [[ "$transition_cleanup_failed" == "0" ]] || exit_status=125
    [[ "$generation_cleanup_failed" == "0" ]] || exit_status=125
    if [[ "$exit_status" != "0" ]]; then
        cat "$log" >&2 2>/dev/null || true
    fi
	if [[ "$exit_status" == "0" && ! -e "$fixture_root/retain-root" ]]; then
		[[ -d "$fixture_root" && ! -L "$fixture_root" ]] && find "$fixture_root" -depth -delete
	else
		echo "handoff fixture failure root: $fixture_root" >&2
	fi
	for extra_root in "$preexisting_regular_root" "$preexisting_symlink_root"; do
		[[ -n "$extra_root" && -d "$extra_root" && ! -L "$extra_root" ]] || continue
		extra_real="$(cd "$extra_root" 2>/dev/null && pwd -P || true)"
		case "$(basename "$extra_real")" in
			tsuri_title_process_handoff_existing_regular.*|tsuri_title_process_handoff_existing_symlink.*) ;;
			*) continue ;;
		esac
		[[ "$extra_real" == "$extra_root" && "$(dirname "$extra_real")" == "/private/tmp" && "$(stat -f '%Su' "$extra_real" 2>/dev/null || true)" == "$(id -un)" ]] || continue
		find "$extra_real" -depth -delete
	done
    if [[ "$transition_cleanup_failed" == "0" && "$generation_cleanup_failed" == "0" ]]; then
        for extra_root in "$isolation_root" "$transition_root" "$generation_root"; do
			[[ -n "$extra_root" && -d "$extra_root" && ! -L "$extra_root" ]] || continue
			extra_real="$(cd "$extra_root" 2>/dev/null && pwd -P || true)"
            case "$(basename "$extra_real")" in
                tsuri_title_process_handoff_nested.*|tsuri_title_process_handoff_transition.*|tsuri_title_process_handoff_generation.*) ;;
				*) continue ;;
			esac
			[[ "$extra_real" == "$extra_root" && "$(dirname "$extra_real")" == "/private/tmp" && "$(stat -f '%Su' "$extra_real" 2>/dev/null || true)" == "$(id -un)" ]] || continue
			find "$extra_real" -depth -delete
		done
    else
        echo "handoff fixture cleanup identity mismatch; retaining owned roots: $isolation_root $transition_root $generation_root" >&2
    fi
	exit "$exit_status"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

lease_identity="$(python3 - "$lease_path" <<'PY'
import os
import stat
import sys

path = sys.argv[1]
flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0)
fd = os.open(path, flags, 0o600)
try:
    value = os.fstat(fd)
    assert value.st_uid == os.getuid() and stat.S_ISREG(value.st_mode)
    print(f"{value.st_dev}:{value.st_ino}")
finally:
    os.close(fd)
PY
)"

run_runner() {
    local record_path="$1" log_path="$2" runner_status
    set +e
    TSURI_EXPORT_COMMAND_RUNNER_HANDOFF_RECORD="$record_path" \
        TSURI_TITLE_GUARD_OWNER_LEASE_PATH="$lease_path" \
        TSURI_TITLE_GUARD_OWNER_LEASE_ID="$lease_identity" \
        TSURI_HANDOFF_EXPECTED="$handoff_expected" \
        python3 "$ROOT/tools/export_command_runner.py" run \
        --timeout-seconds 3 --term-grace-seconds 0.5 --log "$log_path" -- \
        python3 -c 'import importlib.util, json, os, pathlib, subprocess, sys; runner_path=sys.argv[1]; spec=importlib.util.spec_from_file_location("handoff_child_runner", runner_path); assert spec is not None and spec.loader is not None; runner=importlib.util.module_from_spec(spec); sys.modules[spec.name]=runner; spec.loader.exec_module(runner); pid=os.getpid(); expected={"pid":pid,"pgid":os.getpgid(pid),"start":subprocess.check_output(["ps","-o","lstart=","-p",str(pid)],text=True).strip(),"generation":runner._precise_generation_token(pid),"command":subprocess.check_output(["ps","-o","command=","-p",str(pid)],text=True).strip()}; pathlib.Path(os.environ["TSURI_HANDOFF_EXPECTED"]).write_text(json.dumps(expected, sort_keys=True)+chr(10))' \
        "$ROOT/tools/export_command_runner.py"
    runner_status=$?
    set -e
    return "$runner_status"
}

if [[ "$baseline_scan_failure_focus" == "1" ]]; then
    baseline_scan_failure_fixture="$fixture_root/baseline_scan_failure.py"
    baseline_scan_failure_result="$fixture_root/baseline_scan_failure.result"
    baseline_scan_failure_calls="$fixture_root/baseline_scan_failure.calls"
    baseline_scan_failure_popen="$fixture_root/baseline_scan_failure.popen"
    cat >"$baseline_scan_failure_fixture" <<'PY'
import importlib.util
import os
from pathlib import Path
import sys

root_value, runner_value, lease_value, lease_id, result_value, calls_value, popen_value = sys.argv[1:]
root = Path(root_value)
runner_path = Path(runner_value)
lease_path = Path(lease_value)
result_path = Path(result_value)
calls_path = Path(calls_value)
popen_path = Path(popen_value)
spec = importlib.util.spec_from_file_location("export_command_runner_fixture", runner_path)
assert spec is not None and spec.loader is not None
runner = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = runner
spec.loader.exec_module(runner)
os.environ[runner.OWNER_LEASE_PATH_ENV] = str(lease_path)
os.environ[runner.OWNER_LEASE_ID_ENV] = lease_id
os.environ.pop(runner.HANDOFF_RECORD_ENV, None)
calls = {"count": 0}

def fail_before_spawn(*_args, **_kwargs):
    calls["count"] += 1
    calls_path.write_text(str(calls["count"]), encoding="utf-8")
    raise runner.OwnerLeaseError("injected baseline lease scan failure")

def forbidden_popen(*_args, **_kwargs):
    popen_path.write_text("called", encoding="utf-8")
    raise AssertionError("Popen was reached after baseline scan failure")

runner.scan_owner_lease_holders = fail_before_spawn
runner.subprocess.Popen = forbidden_popen
status = runner.main([
    "run",
    "--timeout-seconds",
    "1",
    "--term-grace-seconds",
    "0.1",
    "--log",
    str(root / "unreachable.log"),
    "--",
    sys.executable,
    "-c",
    "raise SystemExit(99)",
])
result_path.write_text(str(status), encoding="utf-8")
assert status == runner.PROCESS_GROUP_CLEANUP_EXIT_CODE
assert calls["count"] == 1
assert not popen_path.exists()
PY
    if python3 "$baseline_scan_failure_fixture" "$fixture_root" "$ROOT/tools/export_command_runner.py" "$lease_path" "$lease_identity" "$baseline_scan_failure_result" "$baseline_scan_failure_calls" "$baseline_scan_failure_popen"; then
        baseline_scan_failure_status=0
    else
        baseline_scan_failure_status=$?
    fi
    if [[ "$baseline_scan_failure_status" != "0" || ! -s "$baseline_scan_failure_result" || "$(<"$baseline_scan_failure_result")" != "125" || ! -s "$baseline_scan_failure_calls" || "$(<"$baseline_scan_failure_calls")" != "1" || -e "$baseline_scan_failure_popen" || -e "$fixture_root/unreachable.log" ]]; then
        echo "baseline lease scan failure was not fail-closed before Popen" >&2
        exit 125
    fi
    if ! rg -q "\(holder\.pid, holder\.start\) not in baseline_exclusions" "$ROOT/tools/export_command_runner.py"; then
        echo "baseline lease exclusion is not keyed by pid/generation" >&2
        exit 125
    fi
    echo "title_exterior_process_handoff_contract: baseline scan failure fail-closed rc125, Popen=0"
    exit 0
fi

if [[ "$short_lived_identity_focus" == "1" ]]; then
    short_lived_identity_fixture="$fixture_root/short_lived_identity.py"
    cat >"$short_lived_identity_fixture" <<'PY'
import importlib.util
import atexit
import hashlib
import json
import os
from pathlib import Path
import stat
import subprocess
import sys
import tempfile
import time
import secrets

root_value, runner_value, lease_value, lease_id = sys.argv[1:]
root = Path(root_value)
runner_path = Path(runner_value)
lease_path = Path(lease_value)
assert os.environ.get("TSURI_HANDOFF_LIVE_AUTHORITY_FOCUS") == "1"
fd = os.open(lease_path, os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0))
if fd != 9:
    os.dup2(fd, 9)
    os.close(fd)
lease_stat = os.fstat(9)
expected_device, expected_inode = (int(part) for part in lease_id.split(":", 1))
assert lease_stat.st_uid == os.getuid() and stat.S_ISREG(lease_stat.st_mode)
assert (lease_stat.st_dev, lease_stat.st_ino) == (expected_device, expected_inode)
os.environ["TSURI_TITLE_GUARD_OWNER_LEASE_PATH"] = str(lease_path)
os.environ["TSURI_TITLE_GUARD_OWNER_LEASE_ID"] = lease_id
os.environ.pop("TSURI_EXPORT_COMMAND_RUNNER_HANDOFF_RECORD", None)
spec = importlib.util.spec_from_file_location("short_lived_runner", runner_path)
assert spec is not None and spec.loader is not None
runner = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = runner
spec.loader.exec_module(runner)
fixture_original_kill = os.kill

def retire_verified_pair(pid, saved_identity, child=None):
    if not isinstance(pid, int) or not saved_identity:
        return False
    current = runner._process_identity(pid)
    if current is None:
        if child is not None:
            try:
                child.wait(timeout=2)
            except (subprocess.TimeoutExpired, ChildProcessError):
                return False
        return True
    if current["generation"] != saved_identity["generation"]:
        return False
    try:
        os.kill(pid, runner.signal.SIGKILL)
    except ProcessLookupError:
        pass
    for _attempt in range(200):
        state = runner._process_field(pid, "stat")
        if not state or state.startswith("Z"):
            break
        time.sleep(0.01)
    else:
        return False
    if child is not None:
        try:
            child.wait(timeout=2)
        except (subprocess.TimeoutExpired, ChildProcessError):
            return False
    return True

def reap_direct_child_exact(pid, saved_generation):
    for _attempt in range(200):
        try:
            waited_pid, _status = os.waitpid(pid, os.WNOHANG)
        except ChildProcessError:
            return True
        if waited_pid == pid:
            return True
        current = runner._process_identity(pid)
        if current is not None and current["generation"] == saved_generation:
            if not runner._process_field(pid, "stat").startswith("Z"):
                fixture_original_kill(pid, runner.signal.SIGKILL)
        time.sleep(0.01)
    return False

holder_ready = root / "short-lived-baseline.ready"
holder_term = root / "short-lived-baseline.term"
holder_code = (
    "import pathlib, signal, sys, time; "
    "ready=pathlib.Path(sys.argv[1]); term=pathlib.Path(sys.argv[2]); "
    "signal.signal(signal.SIGTERM, lambda *_: term.write_text('unexpected')); "
    "signal.signal(signal.SIGHUP, lambda *_: term.write_text('unexpected')); "
    "ready.write_text(str(__import__('os').getpid())); time.sleep(30)"
)
baseline_holder = subprocess.Popen(
    [sys.executable, "-c", holder_code, str(holder_ready), str(holder_term)],
    pass_fds=(9,),
    start_new_session=True,
)
baseline_identity = runner._process_identity(baseline_holder.pid)
assert baseline_identity is not None
for _attempt in range(200):
    if holder_ready.exists():
        break
    time.sleep(0.01)
assert holder_ready.exists()

def cleanup_baseline_holder():
    if baseline_holder.poll() is None:
        retire_verified_pair(baseline_holder.pid, baseline_identity, baseline_holder)

atexit.register(cleanup_baseline_holder)

wait_counts = []
coordinators = []
detached_holder_pid = None
detached_holder_identity = None
detached_holder_record = root / "detached.identity.json"
original_wait_once = runner._CleanupCoordinator.wait_once
original_init = runner._CleanupCoordinator.__init__
original_reserve = runner._reserve_process_identity
original_group_members = runner._process_group_members
original_killpg = runner.os.killpg

def tracked_init(coordinator):
    original_init(coordinator)
    coordinators.append(coordinator)

def tracked_wait_once(coordinator, callback):
    wait_counts.append(1)
    return original_wait_once(coordinator, callback)

runner._CleanupCoordinator.__init__ = tracked_init
runner._CleanupCoordinator.wait_once = tracked_wait_once

def cleanup_detached_holder():
    identity = detached_holder_identity
    pid = detached_holder_pid
    if identity is None and detached_holder_record.exists():
        try:
            record = json.loads(detached_holder_record.read_text(encoding="utf-8"))
            pid = int(record["pid"])
            identity = {
                "start": record["start"],
                "generation": record["generation"],
                "pgid": record["pgid"],
            }
        except (OSError, ValueError, KeyError, json.JSONDecodeError):
            return
    if pid is not None and identity is not None:
        retire_verified_pair(pid, identity)

atexit.register(cleanup_detached_holder)

phase_direct_pid = root / "phase-direct.pid"
phase_lease_pid = root / "phase-lease-only.pid"
phase_stdio_pid = root / "phase-stdio-only.pid"
phase_direct_record = root / "phase-direct.identity.json"
phase_lease_record = root / "phase-lease-only.identity.json"
phase_stdio_record = root / "phase-stdio-only.identity.json"
phase_saved_record = root / "phase-saved-only.identity.json"
phase_escape_release = root / "phase-pgid-escape.release"
phase_escape_initial_record = root / "phase-pgid-escape.initial.identity.json"
phase_escape_moved_record = root / "phase-pgid-escape.moved.identity.json"
phase_cooperative_exit = root / "phase-cooperative-exit"
# Keep the existing variable names as aliases for the target paths; the
# contents are durable identity records, never bare PID markers.
phase_direct_pid = phase_direct_record
phase_lease_pid = phase_lease_record
phase_stdio_pid = phase_stdio_record
phase_cleanup_registry = []
phase_registry_collected_generations = set()
phase_original_popen = runner.subprocess.Popen
phase_ready_complete = False
phase_generation = None
phase_spawn_intent = None
phase_actor_roles = ("direct-managed", "lease-only", "stdio-only")
phase_spawn_roles = phase_actor_roles + ("saved-only",)
phase_release_after_group_observation = False
phase_release_observed = False
phase_escape_initial_observation = None
phase_root_stat = os.lstat(root)
phase_root_anchor = (
    phase_root_stat.st_dev,
    phase_root_stat.st_ino,
    phase_root_stat.st_uid,
    phase_root_stat.st_mode & 0o777,
)

def phase_is_managed_spawn(kwargs):
    return (
        kwargs.get("start_new_session") is True
        and kwargs.get("preexec_fn") is runner._unblock_handled_signals_in_child
    )

def phase_registry_key(generation, role, pid, process_generation):
    # The case generation scopes the fixture run; the precise process
    # generation is the PID-reuse authority.  Display-only lstart remains a
    # diagnostic field and never keys cleanup ownership.
    return (str(generation), str(role), int(pid), str(process_generation))

def phase_open_root_dir():
    flags = os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | getattr(os, "O_NOFOLLOW", 0)
    descriptor = os.open(root, flags)
    try:
        current = os.fstat(descriptor)
        path_current = os.lstat(root)
        signature = (
            current.st_dev,
            current.st_ino,
            current.st_uid,
            current.st_mode & 0o777,
        )
        path_signature = (
            path_current.st_dev,
            path_current.st_ino,
            path_current.st_uid,
            path_current.st_mode & 0o777,
        )
        if (
            not stat.S_ISDIR(current.st_mode)
            or signature != phase_root_anchor
            or path_signature != phase_root_anchor
        ):
            raise OSError("phase root directory identity changed")
        return descriptor
    except Exception:
        os.close(descriptor)
        raise

def phase_write_identity_record(path, payload):
    """Publish one identity record without replacing anything in the root."""
    path = Path(path)
    if path.parent != root or path.name in ("", ".", ".."):
        raise RuntimeError("identity record parent is not the exact private root")
    if not isinstance(payload, dict):
        raise ValueError("identity record payload must be a mapping")
    try:
        encoded = (
            json.dumps(payload, sort_keys=True, allow_nan=False) + "\n"
        ).encode("utf-8")
    except (TypeError, ValueError, UnicodeError) as exc:
        raise ValueError("identity record payload is not strict JSON") from exc
    if len(encoded) > 8192:
        raise ValueError("identity record exceeds bounded size")

    root_fd = None
    descriptor = -1
    temporary_name = None
    temporary_created = False
    try:
        root_fd = phase_open_root_dir()
        root_before = os.fstat(root_fd)
        root_before_signature = (
            root_before.st_dev,
            root_before.st_ino,
            root_before.st_uid,
            root_before.st_mode & 0o777,
        )
        temporary_name = (
            f".{path.name}.{os.getpid()}.{secrets.token_hex(8)}.tmp"
        )
        flags = (
            os.O_WRONLY
            | os.O_CREAT
            | os.O_EXCL
            | getattr(os, "O_NOFOLLOW", 0)
        )
        descriptor = os.open(temporary_name, flags, 0o600, dir_fd=root_fd)
        temporary_created = True
        os.fchmod(descriptor, 0o600)
        written = 0
        while written < len(encoded):
            count = os.write(descriptor, encoded[written:])
            if count <= 0:
                raise OSError("identity record write made no progress")
            written += count
        os.fsync(descriptor)
        temporary_stat = os.stat(
            temporary_name, dir_fd=root_fd, follow_symlinks=False
        )
        if (
            not stat.S_ISREG(temporary_stat.st_mode)
            or temporary_stat.st_uid != os.getuid()
            or (temporary_stat.st_mode & 0o777) != 0o600
            or temporary_stat.st_nlink != 1
            or temporary_stat.st_size != len(encoded)
        ):
            raise RuntimeError("temporary identity record is unsafe")
        try:
            os.stat(path.name, dir_fd=root_fd, follow_symlinks=False)
        except FileNotFoundError:
            pass
        else:
            raise FileExistsError(path)

        root_path_stat = os.lstat(root)
        root_fd_stat = os.fstat(root_fd)
        root_path_signature = (
            root_path_stat.st_dev,
            root_path_stat.st_ino,
            root_path_stat.st_uid,
            root_path_stat.st_mode & 0o777,
        )
        root_fd_signature = (
            root_fd_stat.st_dev,
            root_fd_stat.st_ino,
            root_fd_stat.st_uid,
            root_fd_stat.st_mode & 0o777,
        )
        if (
            not stat.S_ISDIR(root_path_stat.st_mode)
            or root_path_signature != phase_root_anchor
            or root_fd_signature != phase_root_anchor
            or root_before_signature != phase_root_anchor
        ):
            raise OSError("phase root directory identity changed")

        os.close(descriptor)
        descriptor = -1
        # link() publishes without replacing a pre-existing final path.
        os.link(
            temporary_name,
            path.name,
            src_dir_fd=root_fd,
            dst_dir_fd=root_fd,
            follow_symlinks=False,
        )
        os.unlink(temporary_name, dir_fd=root_fd)
        os.fsync(root_fd)
        final_stat = os.stat(path.name, dir_fd=root_fd, follow_symlinks=False)
        if (
            not stat.S_ISREG(final_stat.st_mode)
            or final_stat.st_uid != os.getuid()
            or (final_stat.st_mode & 0o777) != 0o600
            or final_stat.st_nlink != 1
            or final_stat.st_size != len(encoded)
        ):
            raise RuntimeError("published identity record is unsafe")
        root_after = os.fstat(root_fd)
        root_after_path = os.lstat(root)
        root_after_signature = (
            root_after.st_dev,
            root_after.st_ino,
            root_after.st_uid,
            root_after.st_mode & 0o777,
        )
        root_after_path_signature = (
            root_after_path.st_dev,
            root_after_path.st_ino,
            root_after_path.st_uid,
            root_after_path.st_mode & 0o777,
        )
        if (
            root_after_signature != phase_root_anchor
            or root_after_path_signature != phase_root_anchor
        ):
            raise OSError("phase root directory identity changed during publish")
    finally:
        if descriptor >= 0:
            os.close(descriptor)
        if temporary_created and temporary_name is not None and root_fd is not None:
            try:
                os.unlink(temporary_name, dir_fd=root_fd)
            except FileNotFoundError:
                pass
        if root_fd is not None:
            os.close(root_fd)

def phase_update_record(entry):
    current = runner._process_identity(entry["pid"])
    parent = runner._process_field(entry["pid"], "ppid")
    try:
        session = str(os.getsid(entry["pid"]))
    except OSError:
        return False
    if current is None or not parent:
        return False
    command = phase_command_fingerprint(current["command"])
    if command is None:
        return False
    entry.update({
        "start": current["start"],
        "process_generation": current["generation"],
        "parent": parent,
        "pgid": current["pgid"],
        "sid": session,
        "command": command,
    })
    entry["key"] = phase_registry_key(
        entry["generation"], entry["role"], entry["pid"], entry["process_generation"]
    )
    return True

def phase_register_record(role, pid, process=None, generation=None):
    if generation is None:
        generation = phase_generation
    entry = next(
        (
            item for item in phase_cleanup_registry
            if item["generation"] == generation
            and item["role"] == role
            and item["pid"] == pid
            and (process is None or item.get("process") is process)
        ),
        None,
    )
    if entry is None:
        entry = {
            "generation": generation,
            "role": role,
            "pid": pid,
            "process": process,
            "start": None,
            "process_generation": None,
            "parent": None,
            "pgid": None,
            "sid": None,
            "command": None,
            "waitable": process is not None,
            "wait_attempted": False,
            "wait_calls": 0,
        }
        phase_cleanup_registry.append(entry)
    elif process is not None:
        entry["process"] = process
        entry["waitable"] = True
    return phase_update_record(entry)

def phase_read_identity_record(path, role):
    """Read a fixture identity only from an unchanged, private regular file."""
    if path.parent != root:
        return None
    root_fd = None
    fd = None
    record = None
    try:
        root_fd = phase_open_root_dir()
        flags = os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0)
        fd = os.open(path.name, flags, dir_fd=root_fd)
        before = os.fstat(fd)
        path_before = os.stat(path.name, dir_fd=root_fd, follow_symlinks=False)
        if (
            not stat.S_ISREG(before.st_mode)
            or before.st_uid != os.getuid()
            or (before.st_mode & 0o777) != 0o600
            or before.st_nlink != 1
            or before.st_size > 8192
            or not stat.S_ISREG(path_before.st_mode)
            or (before.st_dev, before.st_ino) != (path_before.st_dev, path_before.st_ino)
        ):
            return None
        data = os.read(fd, 8193)
        after = os.fstat(fd)
        path_after = os.stat(path.name, dir_fd=root_fd, follow_symlinks=False)
        root_after = os.fstat(root_fd)
        stable = (
            before.st_dev,
            before.st_ino,
            before.st_mode,
            before.st_uid,
            before.st_nlink,
            before.st_size,
        ) == (
            after.st_dev,
            after.st_ino,
            after.st_mode,
            after.st_uid,
            after.st_nlink,
            after.st_size,
        ) and (after.st_dev, after.st_ino) == (path_after.st_dev, path_after.st_ino)
        root_stable = (
            root_after.st_dev,
            root_after.st_ino,
            root_after.st_uid,
            root_after.st_mode & 0o777,
        ) == phase_root_anchor
        if len(data) > 8192 or len(data) != before.st_size or not stable or not root_stable:
            return None
        record = json.loads(data.decode("utf-8"))
    except (OSError, ValueError, UnicodeError, json.JSONDecodeError):
        return None
    finally:
        if fd is not None:
            os.close(fd)
        if root_fd is not None:
            os.close(root_fd)
    if not isinstance(record, dict) or record.get("role") != role:
        return None
    if phase_spawn_intent is not None:
        if record.get("generation") != phase_spawn_intent["generation"]:
            return None
        if role not in phase_spawn_intent["roles"]:
            return None
    if phase_generation is not None and record.get("generation") != phase_generation:
        return None
    required = ("pid", "start", "ppid", "pgid", "sid", "state", "command", "process_generation", "role", "generation")
    if any(not record.get(field) for field in required):
        return None
    if not phase_identity_record_fields_are_valid(record):
        return None
    if phase_normalize_positive_pid(record.get("ppid")) is None:
        return None
    try:
        if any(int(record[field]) <= 0 for field in ("pid", "ppid", "pgid", "sid")):
            return None
    except (TypeError, ValueError):
        return None
    return record

def phase_read_actor_records():
    records = (
        phase_read_identity_record(phase_direct_record, "direct-managed"),
        phase_read_identity_record(phase_lease_record, "lease-only"),
        phase_read_identity_record(phase_stdio_record, "stdio-only"),
    )
    return records if all(record is not None for record in records) else None

def phase_signal_actor_entries():
    actors = phase_saved_actor_entries()
    saved_record = phase_read_identity_record(phase_saved_record, "saved-only")
    if saved_record is not None:
        actors["saved-only"] = saved_record
    return actors

def phase_register_identity_record(record, process=None):
    if phase_spawn_intent is not None:
        if record.get("generation") != phase_spawn_intent["generation"]:
            return False
        if record.get("role") not in phase_spawn_intent["roles"]:
            return False
    generation = record["generation"]
    pid = int(record["pid"])
    key = phase_registry_key(
        generation, record["role"], pid, record["process_generation"]
    )
    entry = next(
        (
            item for item in phase_cleanup_registry
            if item.get("key") == key
            or (
                record["role"] == "direct-managed"
                and item.get("generation") == generation
                and item.get("pid") == pid
                and item.get("start") is None
            )
        ),
        None,
    )
    if entry is None:
        entry = {
            "generation": generation,
            "role": record["role"],
            "pid": pid,
            "process": process,
            "start": None,
            "process_generation": None,
            "parent": None,
            "pgid": None,
            "sid": None,
            "command": None,
            "waitable": process is not None,
            "wait_attempted": False,
            "wait_calls": 0,
        }
        phase_cleanup_registry.append(entry)
    elif process is not None:
        entry["process"] = process
        entry["waitable"] = True
    entry.update({
        "generation": generation,
        "start": record["start"],
        "process_generation": record["process_generation"],
        "parent": str(record["ppid"]),
        "pgid": str(record["pgid"]),
        "sid": str(record["sid"]),
        "command": record["command"],
    })
    entry["key"] = key
    return phase_record_matches(entry)

def phase_capture_popen(*args, **kwargs):
    if not phase_is_managed_spawn(kwargs):
        return phase_original_popen(*args, **kwargs)
    process = phase_original_popen(*args, **kwargs)
    entry = {
        "generation": phase_generation,
        "role": "direct-managed",
        "pid": process.pid,
        "process": process,
        "start": None,
        "parent": None,
        "pgid": None,
        "sid": None,
        "command": None,
        "process_generation": None,
        "waitable": True,
        "wait_attempted": False,
        "wait_calls": 0,
    }
    phase_cleanup_registry.append(entry)
    # The Popen object is registered before any identity probe.  It is the
    # unreaped direct-child capability used by the failure cleanup fallback.
    phase_register_record("direct-managed", process.pid, process, phase_generation)
    return process

def phase_command_fingerprint(command):
    if not isinstance(command, str) or not command:
        return None
    return "sha256:" + hashlib.sha256(command.encode("utf-8")).hexdigest()

def phase_command_fingerprint_is_valid(value):
    return (
        isinstance(value, str)
        and value.startswith("sha256:")
        and len(value) == len("sha256:") + 64
        and all(character in "0123456789abcdef" for character in value[len("sha256:"):])
    )

def phase_command_matches(current, expected):
    if not isinstance(current, str) or not current or not isinstance(expected, str):
        return False
    if not phase_command_fingerprint_is_valid(expected):
        return False
    return expected == phase_command_fingerprint(current)

def phase_identity_record_fields_are_valid(record):
    return (
        isinstance(record, dict)
        and phase_command_fingerprint_is_valid(record.get("command"))
        and isinstance(record.get("state"), str)
        and bool(record["state"])
        and not record["state"].startswith("Z")
    )

def phase_identity_record_matches_command(record, command):
    if not isinstance(record, dict):
        return False
    return phase_command_matches(command, record.get("command"))

PHASE_PID_MAX = 2147483647

def phase_normalize_positive_pid(value):
    if type(value) is int:
        return value if 0 < value <= PHASE_PID_MAX else None
    if type(value) is not str or not value.isascii() or not value.isdigit():
        return None
    if len(value) > len(str(PHASE_PID_MAX)):
        return None
    try:
        normalized = int(value, 10)
    except ValueError:
        return None
    return normalized if 0 < normalized <= PHASE_PID_MAX else None

def assert_phase_identity_writer_file_only():
    """Exercise the outer writer with files only; no process or signal calls."""
    pure_root = Path(
        tempfile.mkdtemp(prefix="tsuri_title_identity_file.", dir="/private/tmp")
    )
    os.chmod(pure_root, 0o700)
    renamed_root = None
    allowed_names = {
        "roundtrip.identity.json",
        "symlink-final.identity.json",
        ".temp-probe.identity.json.fixed.tmp",
    }
    original_root = globals()["root"]
    original_anchor = globals()["phase_root_anchor"]

    def private_root_anchor(path):
        value = os.lstat(path)
        return (
            value.st_dev,
            value.st_ino,
            value.st_uid,
            value.st_mode & 0o777,
        )

    def safe_remove_private_root(path):
        if path is None:
            return
        try:
            root_stat = os.lstat(path)
        except FileNotFoundError:
            return
        if (
            path.parent != Path("/private/tmp")
            or not path.name.startswith("tsuri_title_identity_file.")
            or not stat.S_ISDIR(root_stat.st_mode)
            or root_stat.st_uid != os.getuid()
            or (root_stat.st_mode & 0o777) != 0o700
        ):
            raise AssertionError("pure identity root cleanup target is unsafe")
        for child in path.iterdir():
            if child.name not in allowed_names:
                raise AssertionError(f"unexpected pure identity sentinel: {child}")
            child_stat = os.lstat(child)
            if child_stat.st_uid != os.getuid() or not (
                stat.S_ISREG(child_stat.st_mode) or stat.S_ISLNK(child_stat.st_mode)
            ):
                raise AssertionError(f"unsafe pure identity sentinel: {child}")
            os.unlink(child)
        os.rmdir(path)

    try:
        pure_anchor = private_root_anchor(pure_root)
        globals()["root"] = pure_root
        globals()["phase_root_anchor"] = pure_anchor
        payload = {
            "pid": 101,
            "start": "pure-start",
            "ppid": 1,
            "pgid": 101,
            "sid": 101,
            "state": "S",
            "command": "sha256:" + "a" * 64,
            "process_generation": "pure-generation:101",
            "role": "saved-only",
            "generation": "pure-generation",
        }
        roundtrip_path = pure_root / "roundtrip.identity.json"
        phase_write_identity_record(roundtrip_path, payload)
        assert phase_read_identity_record(roundtrip_path, "saved-only") == payload
        before = roundtrip_path.read_bytes()
        try:
            phase_write_identity_record(roundtrip_path, payload)
        except FileExistsError:
            pass
        else:
            raise AssertionError("identity writer replaced an existing final")
        assert roundtrip_path.read_bytes() == before

        outside_path = pure_root.parent / "tsuri_title_identity_file.outside.json"
        try:
            phase_write_identity_record(outside_path, payload)
        except RuntimeError:
            pass
        else:
            raise AssertionError("identity writer accepted an external parent")

        symlink_final = pure_root / "symlink-final.identity.json"
        os.symlink("missing-target", symlink_final)
        try:
            phase_write_identity_record(symlink_final, payload)
        except FileExistsError:
            pass
        else:
            raise AssertionError("identity writer followed or replaced a symlink final")
        assert stat.S_ISLNK(os.lstat(symlink_final).st_mode)

        huge_path = pure_root / "huge.identity.json"
        huge_payload = {**payload, "start": "x" * 9000}
        try:
            phase_write_identity_record(huge_path, huge_payload)
        except ValueError:
            pass
        else:
            raise AssertionError("identity writer accepted an oversized payload")
        assert not huge_path.exists()

        probe_path = pure_root / "temp-probe.identity.json"
        invalid_temp = pure_root / (
            f".{probe_path.name}.{os.getpid()}.fixed.tmp"
        )
        allowed_names.add(invalid_temp.name)
        os.symlink("missing-target", invalid_temp)
        original_token_hex = secrets.token_hex
        secrets.token_hex = lambda _size: "fixed"
        try:
            phase_write_identity_record(probe_path, payload)
        except FileExistsError:
            pass
        else:
            raise AssertionError("identity writer accepted a pre-existing temp")
        finally:
            secrets.token_hex = original_token_hex
        assert stat.S_ISLNK(os.lstat(invalid_temp).st_mode)

        renamed_root = pure_root.with_name(pure_root.name + ".renamed")
        os.rename(pure_root, renamed_root)
        pure_root.mkdir(mode=0o700)
        os.chmod(pure_root, 0o700)
        replacement_path = pure_root / "root-replaced.identity.json"
        try:
            phase_write_identity_record(replacement_path, payload)
        except OSError:
            pass
        else:
            raise AssertionError("identity writer accepted a replaced root")
        assert not replacement_path.exists()
    finally:
        globals()["root"] = original_root
        globals()["phase_root_anchor"] = original_anchor
        safe_remove_private_root(pure_root)
        safe_remove_private_root(renamed_root)

assert_phase_identity_writer_file_only()

def phase_pgid_matches(actual, expected):
    normalized_actual = phase_normalize_positive_pid(actual)
    normalized_expected = phase_normalize_positive_pid(expected)
    return (
        normalized_actual is not None
        and normalized_expected is not None
        and normalized_actual == normalized_expected
    )

def phase_parent_pid_matches(parent, expected_parent):
    normalized_parent = phase_normalize_positive_pid(parent)
    normalized_expected = phase_normalize_positive_pid(expected_parent)
    return (
        normalized_parent is not None
        and normalized_expected is not None
        and normalized_parent == normalized_expected
    )

def assert_phase_parent_pid_fixture():
    saved_record = {"ppid": 47040}
    direct_pid = 47040
    numeric_string_record = {"ppid": "47040"}
    assert phase_parent_pid_matches(PHASE_PID_MAX, str(PHASE_PID_MAX))
    assert phase_parent_pid_matches(saved_record["ppid"], direct_pid)
    assert phase_parent_pid_matches(numeric_string_record["ppid"], direct_pid)
    assert not phase_parent_pid_matches("47041", direct_pid)
    for invalid in (
        0, -1, None, "", "not-a-pid", 47040.0, True, False,
        PHASE_PID_MAX + 1, str(PHASE_PID_MAX + 1), "9" * 100, "１２３",
    ):
        assert not phase_parent_pid_matches(invalid, direct_pid), invalid
        assert not phase_parent_pid_matches(saved_record["ppid"], invalid), invalid
    missing_record = {}
    assert not phase_parent_pid_matches(missing_record.get("ppid"), direct_pid)

assert_phase_parent_pid_fixture()

def assert_phase_pgid_fixture():
    same_pgid = 66966
    assert phase_pgid_matches(same_pgid, str(same_pgid))
    assert phase_pgid_matches(str(same_pgid), same_pgid)
    assert phase_pgid_matches(PHASE_PID_MAX, str(PHASE_PID_MAX))
    assert not phase_pgid_matches(same_pgid, "66967")
    assert not phase_pgid_matches("66967", same_pgid)
    invalid_values = (
        0,
        -1,
        None,
        "",
        "not-a-pgid",
        "0",
        66966.0,
        True,
        False,
        "１２３",
        PHASE_PID_MAX + 1,
        str(PHASE_PID_MAX + 1),
        "9" * 100,
    )
    for invalid in invalid_values:
        assert not phase_pgid_matches(invalid, same_pgid), invalid
        assert not phase_pgid_matches(same_pgid, invalid), invalid
        assert not phase_pgid_matches(invalid, invalid), invalid

assert_phase_pgid_fixture()

def assert_phase_command_fingerprint_fixture():
    command = "python3 /private/tmp/phase-direct.runtime.py phase-generation"
    fingerprint = phase_command_fingerprint(command)
    mutated_fingerprint = fingerprint[:-1] + ("0" if fingerprint[-1] != "0" else "1")
    valid_record = {"command": fingerprint, "state": "S"}
    assert isinstance(fingerprint, str)
    assert phase_command_fingerprint_is_valid(fingerprint)
    assert phase_command_fingerprint("") is None
    assert not phase_command_fingerprint_is_valid(command)
    assert not phase_command_fingerprint_is_valid(fingerprint[:-1] + "g")
    assert phase_command_matches(command, fingerprint)
    assert not phase_command_matches(command + "x", fingerprint)
    assert not phase_command_matches("", fingerprint)
    assert not phase_command_matches(command, fingerprint[:-1] + "g")
    assert not phase_command_matches(command, command)
    assert phase_identity_record_fields_are_valid(valid_record)
    assert not phase_identity_record_fields_are_valid({**valid_record, "command": command})
    assert not phase_identity_record_fields_are_valid({**valid_record, "command": fingerprint[:-1] + "g"})
    assert not phase_identity_record_fields_are_valid({**valid_record, "state": ""})
    assert not phase_identity_record_fields_are_valid({**valid_record, "state": "Z"})
    for record_name in ("initial", "moved"):
        assert phase_identity_record_matches_command(valid_record, command), record_name
        assert not phase_identity_record_matches_command({"command": command}, command), record_name
        assert not phase_identity_record_matches_command({"command": fingerprint[:-1] + "g"}, command), record_name
        assert not phase_identity_record_matches_command({"command": mutated_fingerprint}, command), record_name

assert_phase_command_fingerprint_fixture()

def phase_record_matches(entry):
    if entry.get("generation") != phase_generation:
        return False
    current = runner._process_identity(entry["pid"])
    parent = runner._process_field(entry["pid"], "ppid")
    try:
        session = str(os.getsid(entry["pid"]))
    except OSError:
        return False
    parent_matches = phase_parent_pid_matches(parent, entry.get("parent"))
    if not parent_matches and entry["role"] != "direct-managed":
        saved_parent_pid = phase_normalize_positive_pid(entry.get("parent"))
        if saved_parent_pid is None:
            saved_parent_pid = -1
        direct_entry = next(
            (
                item for item in phase_cleanup_registry
                if item["generation"] == entry["generation"]
                and item["role"] == "direct-managed"
                and item["pid"] == saved_parent_pid
            ),
            None,
        )
        direct_retired = False
        if direct_entry is not None:
            direct_process = direct_entry.get("process")
            direct_state = runner._process_field(direct_entry["pid"], "stat")
            direct_identity_reserved = (
                direct_process is not None
                and direct_entry.get("start")
                and direct_entry.get("command")
                and direct_entry.get("key") == phase_registry_key(
                    direct_entry["generation"],
                    direct_entry["role"],
                    direct_entry["pid"],
                    direct_entry["process_generation"],
                )
            )
            direct_retired = (
                direct_identity_reserved
                and direct_process.returncode is not None
            ) or (
                direct_identity_reserved
                and (not direct_state or direct_state.startswith("Z"))
            )
        parent_matches = (
            direct_retired
            and str(parent) == "1"
        )
    return (
        current is not None
        and parent
        and entry["start"] is not None
        and entry["process_generation"] is not None
        and current["start"] == entry["start"]
        and current["generation"] == entry["process_generation"]
        and parent_matches
        and current["pgid"] == entry["pgid"]
        and session == entry["sid"]
        and phase_command_matches(current["command"], entry["command"])
    )

def phase_current_matches_record(record):
    try:
        current = runner._process_identity(int(record["pid"]))
        parent = runner._process_field(int(record["pid"]), "ppid")
        state = runner._process_field(int(record["pid"]), "stat")
        session = str(os.getsid(int(record["pid"])))
    except (OSError, ValueError):
        return False
    return (
        current is not None
        and state
        and not state.startswith("Z")
        and current["start"] == record["start"]
        and current["generation"] == record["process_generation"]
        and phase_parent_pid_matches(parent, record.get("ppid"))
        and current["pgid"] == str(record["pgid"])
        and session == str(record["sid"])
        and phase_command_matches(current["command"], record["command"])
        and record.get("generation") == phase_generation
    )

def phase_retire_record(entry):
    if entry.get("retired"):
        return True
    process = entry.get("process")
    if process is not None and process.returncode is not None:
        entry["retired"] = True
        return True
    if not all(entry.get(field) for field in ("generation", "start", "process_generation", "parent", "pgid", "sid", "command")):
        if process is None:
            return False
        retired = False
        for signum in (runner.signal.SIGTERM, runner.signal.SIGKILL):
            state = runner._process_field(process.pid, "stat")
            if not state or state.startswith("Z"):
                retired = True
                break
            try:
                fixture_original_kill(process.pid, signum)
            except ProcessLookupError:
                retired = True
                break
            deadline = time.monotonic() + 2.0
            while time.monotonic() < deadline:
                state = runner._process_field(process.pid, "stat")
                if not state or state.startswith("Z"):
                    retired = True
                    break
                time.sleep(0.01)
            if retired or signum == runner.signal.SIGKILL:
                break
        if not retired or entry["wait_attempted"]:
            return False
        entry["wait_attempted"] = True
        entry["wait_calls"] += 1
        try:
            process.wait(timeout=2.0)
        except (ChildProcessError, subprocess.TimeoutExpired):
            return False
        entry["retired"] = True
        return True
    retired = False
    for signum in (runner.signal.SIGTERM, runner.signal.SIGKILL):
        current_state = runner._process_field(entry["pid"], "stat")
        if not current_state:
            retired = True
            break
        if current_state.startswith("Z"):
            if process is not None:
                retired = True
                break
            time.sleep(0.01)
            continue
        if not phase_record_matches(entry):
            return False
        try:
            fixture_original_kill(entry["pid"], signum)
        except ProcessLookupError:
            if not runner._process_field(entry["pid"], "stat"):
                retired = True
                break
            return False
        deadline = time.monotonic() + 2.0
        while time.monotonic() < deadline:
            current_state = runner._process_field(entry["pid"], "stat")
            if not current_state or current_state.startswith("Z"):
                if not current_state or process is not None:
                    retired = True
                    break
            if not phase_record_matches(entry):
                return False
            time.sleep(0.01)
        if retired:
            break
        if signum == runner.signal.SIGKILL:
            return False
    if not retired:
        return False
    if process is not None:
        if process.returncode is not None:
            entry["retired"] = True
            return True
        if entry["wait_attempted"]:
            return False
        entry["wait_attempted"] = True
        entry["wait_calls"] += 1
        try:
            process.wait(timeout=2.0)
        except (ChildProcessError, subprocess.TimeoutExpired):
            return False
    entry["retired"] = True
    return True

def phase_saved_tuple_retired(saved):
    """Classify only absent or PID-reused records as gone."""
    try:
        state = runner._process_field(int(saved["pid"]), "stat")
    except (runner.OwnerLeaseError, OSError, ValueError):
        return False
    if not state:
        try:
            runner.os.kill(int(saved["pid"]), 0)
        except ProcessLookupError:
            return True
        except (PermissionError, OSError):
            return False
        return False
    if state.startswith("Z"):
        return False
    try:
        current = runner._process_identity(int(saved["pid"]))
    except (runner.OwnerLeaseError, OSError, ValueError):
        return False
    if current is None or not current.get("generation"):
        return False
    if current["generation"] != saved["process_generation"]:
        return True
    # Same-start live and same-start zombie are both retained, not gone.
    return False

def cleanup_phase_registry():
    global phase_cleanup_failure, phase_registry_collected_generations
    phase_cleanup_failure = False
    # Collect durable records at most once for a generation, before any
    # retirement attempt.  A later EXIT/atexit pass must not re-register a
    # live PID from a record after explicit cleanup has already begun.
    if phase_generation not in phase_registry_collected_generations:
        phase_registry_collected_generations.add(phase_generation)
        for path, role in (
        (phase_direct_record, "direct-managed"),
        (phase_lease_record, "lease-only"),
        (phase_stdio_record, "stdio-only"),
        (phase_saved_record, "saved-only"),
        ):
            record = phase_read_identity_record(path, role)
            if record is not None:
                phase_register_identity_record(record)
    results = []
    active_entries = [
        entry for entry in phase_cleanup_registry
        if entry.get("generation") == phase_generation and not entry.get("retired")
    ]
    # Retire the Popen-owned direct child first.  Its holder children then
    # reparent to init and can be classified as the same-generation records;
    # killing holders first would leave unreaped zombies under a live direct
    # parent that the fixture does not own.
    ordered_entries = sorted(
        active_entries,
        key=lambda entry: 0 if entry.get("role") == "direct-managed" else 1,
    )
    for entry in ordered_entries:
        try:
            results.append(bool(phase_retire_record(entry)))
        except Exception:
            # Never short-circuit the registry: all known actors must receive
            # their own fail-closed retirement attempt.
            results.append(False)
    phase_cleanup_failure = not all(results)
    if phase_cleanup_failure:
        raise RuntimeError("phase cleanup registry failed closed")
    return True

phase_cleanup_failure = False
atexit.register(cleanup_phase_registry)

def wait_for_zombie(process_id):
    deadline = time.monotonic() + 2.0
    while time.monotonic() < deadline:
        if runner._process_is_zombie(process_id):
            return
        time.sleep(0.01)
    raise AssertionError(f"child did not reach zombie boundary: {process_id}")

def reserve_after_exit(process_id, _initial):
    wait_for_zombie(process_id)
    raise runner.ProcessIdentityReservationError("fixture immediate exit", None)

def reserve_while_live(_process_id, _initial):
    raise runner.ProcessIdentityReservationError("fixture live child", None)

phase_ready_log_path = None
phase_ready_ack = root / "phase-ready.ack"
phase_trace_target_checker = None
phase_trace_pidfd_restore = None
phase_authoritative_tuples = {}

def phase_saved_actor_entries():
    if phase_authoritative_tuples.get("generation") != phase_generation:
        return {}
    fields = ("generation", "role", "pid", "start", "process_generation", "ppid", "pgid", "sid", "command", "state")
    return {
        role: dict(zip(fields, values))
        for role, values in phase_authoritative_tuples.get("actors", {}).items()
    }

def phase_actor_values():
    actors = phase_saved_actor_entries()
    if set(actors) != set(phase_actor_roles):
        records = phase_read_actor_records()
        if records is None:
            raise AssertionError("phase actor identity record is missing or malformed")
        actors = {record["role"]: record for record in records}
    values = [int(actors[role]["pid"]) for role in phase_actor_roles]
    if len(set(values)) != 3:
        raise AssertionError(f"phase actor markers are not distinct: {values}")
    return tuple(values)

def phase_ready_identity(process_id):
    """Publish all three actor identities before any failure injection."""
    global phase_ready_complete, phase_authoritative_tuples
    deadline = time.monotonic() + 2.0
    while time.monotonic() < deadline:
        records = phase_read_actor_records()
        if records is None:
            time.sleep(0.01)
            continue
        direct_record, lease_record, stdio_record = records
        direct_value = int(direct_record["pid"])
        lease_value = int(lease_record["pid"])
        stdio_value = int(stdio_record["pid"])
        if direct_value != process_id:
            raise AssertionError(
                f"phase direct marker identity mismatch: {direct_value} != {process_id}"
            )
        if (
            not phase_parent_pid_matches(lease_record["ppid"], direct_value)
            or not phase_parent_pid_matches(stdio_record["ppid"], direct_value)
        ):
            raise AssertionError("holder record parent is not the exact direct actor")
        states = [runner._process_field(value, "stat") for value in (direct_value, lease_value, stdio_value)]
        if any(not state or state.startswith("Z") for state in states):
            time.sleep(0.01)
            continue
        if runner._process_field(direct_value, "pgid") != str(process_id):
            raise AssertionError("phase direct child did not reserve its own PGID")
        if not all(phase_current_matches_record(record) for record in records):
            time.sleep(0.01)
            continue
        if phase_ready_log_path is None:
            raise AssertionError("phase log path was not registered before readiness")
        try:
            log_stat = os.stat(phase_ready_log_path, follow_symlinks=False)
        except OSError as error:
            raise AssertionError("phase log was not available before readiness") from error
        if log_stat.st_uid != os.getuid() or not stat.S_ISREG(log_stat.st_mode):
            raise AssertionError("phase log ownership/type is invalid")
        log_identity = f"{log_stat.st_dev}:{log_stat.st_ino}"
        lease_holders = runner.scan_owner_lease_holders(str(lease_path), lease_id)
        if not any(
            holder.pid == lease_value and holder.start == lease_record["process_generation"]
            for holder in lease_holders
        ):
            time.sleep(0.01)
            continue
        secondary_holders = runner.scan_secondary_lease_holders(
            str(phase_ready_log_path), log_identity
        )
        if not any(
            holder.pid == stdio_value and holder.start == stdio_record["process_generation"]
            for holder in secondary_holders
        ):
            time.sleep(0.01)
            continue
        if any(holder.pid == stdio_value for holder in lease_holders):
            raise AssertionError("stdio-only actor retained FD9")
        if any(holder.pid == lease_value for holder in secondary_holders):
            raise AssertionError("lease-only actor retained runner log FD")
        saved_record = phase_read_identity_record(phase_saved_record, "saved-only")
        if saved_record is None or not phase_parent_pid_matches(saved_record["ppid"], direct_value):
            time.sleep(0.01)
            continue
        if not phase_current_matches_record(saved_record):
            time.sleep(0.01)
            continue
        records_ready = all(phase_register_identity_record(record) for record in records)
        if not records_ready or not phase_register_identity_record(saved_record):
            time.sleep(0.01)
            continue
        phase_authoritative_tuples = {
            "generation": phase_generation,
            "actors": {
                record["role"]: tuple(
                    record[field]
                    for field in (
                        "generation", "role", "pid", "start", "process_generation", "ppid",
                        "pgid", "sid", "command", "state",
                    )
                )
                for record in records
            },
        }
        if set(phase_saved_actor_entries()) != set(phase_actor_roles):
            raise AssertionError("phase authoritative actor set is incomplete")
        if phase_trace_target_checker is None:
            raise AssertionError("phase signal tracer was not installed before readiness")
        expected_trace_pids = {direct_value, lease_value, stdio_value, int(saved_record["pid"])}
        if phase_trace_target_checker() != expected_trace_pids:
            raise AssertionError("phase signal tracer did not recognize every actor")
        phase_ready_ack.write_text(
            f"{phase_generation}:{process_id}:{direct_value}:{lease_value}:{stdio_value}:{saved_record['pid']}\n",
            encoding="utf-8",
        )
        identity = runner._process_identity(process_id)
        phase_ready_complete = True
        return identity
    raise AssertionError("phase readiness timeout or identity mismatch")

def reserve_phase_when_ready(process_id, _initial):
    phase_ready_identity(process_id)
    raise runner.ProcessIdentityReservationError("fixture phase ready", None)

def reserve_phase_identity(process_id, _initial):
    identity = phase_ready_identity(process_id)
    if identity is None:
        raise AssertionError("phase direct identity disappeared after readiness")
    return identity

persistent_authoritative_snapshot = None

def reserve_persistent_final_scan(process_id, _initial):
    global persistent_authoritative_snapshot
    identity = phase_ready_identity(process_id)
    persistent_authoritative_snapshot = phase_signal_actor_entries()
    if identity is None or set(persistent_authoritative_snapshot) != set(phase_spawn_roles):
        raise AssertionError("persistent final-scan authoritative tuples were not frozen")
    raise runner.ProcessIdentityReservationError("fixture persistent final scan", identity)

def run_case(label, code, expected_status, reserve, scan_error=False, transient_term_scan=False,
             expected_wait_count=1, expected_completed=True, expected_result=True,
             expected_empty_ledgers=None, phase_case_override=None,
             expected_invocation_count=0, expected_emergency_invocations=0,
             release_after_group_observation=False):
    global phase_ready_complete, phase_ready_log_path, phase_generation, phase_spawn_intent, phase_authoritative_tuples
    global phase_release_after_group_observation, phase_release_observed, phase_escape_initial_observation
    wait_counts.clear()
    case_log_path = root / f"{label}.log"
    # Keep the first immediate cases independent from helpers defined in the
    # later appended fixture block.  Phase cases pass this explicit marker.
    phase_case = (
        phase_case_override
        if phase_case_override is not None
        else reserve in (reserve_phase_when_ready, reserve_phase_identity)
    )
    if phase_case:
        phase_generation = f"{label}-{secrets.token_hex(8)}"
        phase_spawn_intent = {
        "generation": phase_generation,
        "roles": phase_spawn_roles,
        }
        phase_authoritative_tuples = {}
        phase_ready_complete = False
        for ready_path in (
            phase_direct_pid,
            phase_lease_pid,
            phase_stdio_pid,
            phase_saved_record,
            phase_ready_ack,
            phase_exec_release,
            phase_escape_release,
            phase_escape_initial_record,
            phase_escape_moved_record,
            phase_cooperative_exit,
        ):
            try:
                ready_path.unlink()
            except FileNotFoundError:
                pass
        phase_ready_log_path = case_log_path
        phase_release_after_group_observation = release_after_group_observation
        phase_release_observed = False
        phase_escape_initial_observation = None
    runner._reserve_process_identity = reserve
    original_owned_pgid_scan = runner._owned_pgid_has_live_members
    term_scan_calls = [0]
    if scan_error:
        def failed_group_scan(_group):
            raise runner.OwnerLeaseError("fixture group scan failure")
        runner._process_group_members = failed_group_scan
    else:
        runner._process_group_members = original_group_members
    if transient_term_scan:
        def fail_first_term_scan(_group):
            term_scan_calls[0] += 1
            if term_scan_calls[0] == 1:
                raise runner.OwnerLeaseError("fixture transient TERM scan failure")
            return original_owned_pgid_scan(_group)
        runner._owned_pgid_has_live_members = fail_first_term_scan
    previous_popen = runner.subprocess.Popen
    previous_merge = runner._merge_process_group_members
    if release_after_group_observation:
        def release_after_observed_group(process_group_id, saved_members, saved_identity):
            global phase_release_observed, phase_escape_initial_observation
            previous_merge(process_group_id, saved_members, saved_identity)
            if phase_release_observed:
                return
            saved_record = phase_read_identity_record(phase_saved_record, "saved-only")
            if saved_record is None:
                return
            observed = next(
                (
                    member for member in saved_members
                    if str(member.get("pid")) == str(saved_record["pid"])
                    and str(member.get("start")) == str(saved_record["start"])
                ),
                None,
            )
            if observed is None:
                return
            phase_escape_initial_observation = dict(observed)
            if phase_escape_initial_observation["pgid"] != saved_identity["pgid"]:
                raise AssertionError("saved-only actor was not observed in the managed group")
            observed_command = phase_command_fingerprint(
                phase_escape_initial_observation.get("command")
            )
            if observed_command is None:
                raise AssertionError("saved-only actor command identity was unavailable")
            observed_record = {
                **phase_escape_initial_observation,
                "process_generation": phase_escape_initial_observation["generation"],
                "ppid": runner._process_field(int(saved_record["pid"]), "ppid"),
                "sid": str(os.getsid(int(saved_record["pid"]))),
                "state": runner._process_field(int(saved_record["pid"]), "stat"),
                "command": observed_command,
                "role": "saved-only",
                "generation": phase_generation,
            }
            phase_write_identity_record(
                phase_escape_initial_record,
                observed_record,
            )
            phase_escape_release.write_text("release\n", encoding="utf-8")
            deadline = time.monotonic() + 2.0
            moved = None
            while time.monotonic() < deadline:
                moved = phase_read_identity_record(phase_escape_moved_record, "saved-only")
                if moved is not None and moved["pid"] == saved_record["pid"]:
                    break
                time.sleep(0.01)
            if moved is None or moved["start"] != saved_record["start"]:
                raise AssertionError("saved-only actor did not publish its post-setsid identity")
            if moved["pgid"] == phase_escape_initial_observation["pgid"]:
                raise AssertionError("saved-only actor did not leave the managed PGID")
            phase_release_observed = True
        runner._merge_process_group_members = release_after_observed_group
    if phase_case:
        runner.subprocess.Popen = phase_capture_popen
    try:
        command = [
            "run", "--timeout-seconds", "2", "--term-grace-seconds", "0.1",
            "--log", str(case_log_path), "--", sys.executable, "-c", code,
        ]
        if phase_case:
            command.append(phase_generation)
        before_coordinator_count = len(coordinators)
        status = runner.main(command)
        assert len(coordinators) == before_coordinator_count + 1, (label, len(coordinators))
        case_coordinator = coordinators[before_coordinator_count]
    finally:
        runner._reserve_process_identity = original_reserve
        runner._process_group_members = original_group_members
        runner._owned_pgid_has_live_members = original_owned_pgid_scan
        runner._merge_process_group_members = previous_merge
        if phase_case:
            runner.subprocess.Popen = previous_popen
    observation = {
        "label": label,
        "status": status,
        "coordinator": {
            "completed": case_coordinator.completed,
            "result": case_coordinator.result,
            "failure": case_coordinator.failure,
            "invocation_count": case_coordinator.invocation_count,
            "emergency_invocations": case_coordinator.emergency_invocations,
            "wait_count": case_coordinator.wait_count,
            "wait_started": case_coordinator.wait_started,
            "wait_pending": case_coordinator.wait_pending,
            "wait_completed": case_coordinator.wait_completed,
            "term_group_ledger": sorted(case_coordinator.term_group_ledger),
            "kill_group_ledger": sorted(case_coordinator.kill_group_ledger),
            "term_process_ledger": sorted(case_coordinator.term_process_ledger),
            "kill_process_ledger": sorted(case_coordinator.kill_process_ledger),
            "term_direct_ledger": sorted(case_coordinator.term_direct_ledger),
            "kill_direct_ledger": sorted(case_coordinator.kill_direct_ledger),
            "group_unverified": {
                str(signum): sorted(groups)
                for signum, groups in case_coordinator.group_unverified.items()
            },
        },
        "log": str(root / f"{label}.log"),
    }
    (root / f"{label}.observation.json").write_text(
        json.dumps(observation, sort_keys=True) + "\n", encoding="utf-8"
    )
    assert status == expected_status, (label, status)
    assert case_coordinator.wait_count == expected_wait_count, (label, case_coordinator.wait_count)
    assert case_coordinator.completed == expected_completed, label
    assert case_coordinator.result == expected_result, label
    assert case_coordinator.invocation_count == expected_invocation_count, label
    assert case_coordinator.emergency_invocations == expected_emergency_invocations, label
    if expected_wait_count:
        assert case_coordinator.wait_completed, label
    if transient_term_scan:
        assert term_scan_calls[0] >= 2, (label, term_scan_calls[0])
    if expected_empty_ledgers is None:
        expected_empty_ledgers = expected_status != 125
    if expected_empty_ledgers:
        assert not case_coordinator.term_group_ledger, label
        assert not case_coordinator.kill_group_ledger, label
        assert not case_coordinator.term_process_ledger, label
        assert not case_coordinator.kill_process_ledger, label
    return status

def phase_case_run(*args, before_cleanup=None, **kwargs):
    """Give every phase case an explicit, idempotent teardown boundary."""
    try:
        return run_case(*args, **kwargs)
    finally:
        try:
            if before_cleanup is not None:
                before_cleanup()
        finally:
            if sys.platform == "darwin":
                # Darwin has no safe individual PID handle in this contract.  The
                # fixture therefore asks its actors to retire cooperatively before
                # the registry's exact owner cleanup runs; production never uses
                # this gate as an authority.
                phase_cooperative_exit.write_text("exit\n", encoding="utf-8")
            cleanup_phase_registry()
PY
    cat >>"$short_lived_identity_fixture" <<'PY'
immediate_exit_0_code="import sys; sys.exit(0)"
immediate_exit_7_code="import sys; sys.exit(7)"
killpg_calls=[]
def forbidden_killpg(*_args):
    killpg_calls.append(1)
    raise AssertionError("identity-less waitable child attempted group signal")
runner.os.killpg = forbidden_killpg
try:
    run_case("immediate-exit-0", immediate_exit_0_code, 0, reserve_after_exit)
    run_case("immediate-exit-7", immediate_exit_7_code, 7, reserve_after_exit)
finally:
    runner.os.killpg = original_killpg
assert not killpg_calls
assert len(wait_counts) == 1
assert not holder_term.exists(), "baseline holder received signal during short-lived reap"

original_wait_once_for_pending = runner._CleanupCoordinator.wait_once
pending_wait_callback_calls = [0]
def signal_after_underlying_wait(coordinator, callback):
    result = original_wait_once_for_pending(coordinator, callback)
    pending_wait_callback_calls[0] += 1
    if pending_wait_callback_calls[0] == 1:
        fixture_original_kill(os.getpid(), runner.signal.SIGTERM)
    return result
runner._reserve_process_identity = reserve_after_exit
runner._CleanupCoordinator.wait_once = signal_after_underlying_wait
try:
    pending_status = runner.main([
        "run", "--timeout-seconds", "2", "--term-grace-seconds", "0.1",
        "--log", str(root / "pending-interrupt.log"), "--", sys.executable,
        "-c", immediate_exit_0_code,
    ])
finally:
    runner._reserve_process_identity = original_reserve
    runner._CleanupCoordinator.wait_once = original_wait_once_for_pending
runner.os.killpg = original_killpg
assert pending_status == 143
assert pending_wait_callback_calls == [1]
assert coordinators[-1].wait_count == 1
assert coordinators[-1].wait_started and not coordinators[-1].wait_pending
assert coordinators[-1].wait_completed
assert coordinators[-1].completed and coordinators[-1].result
assert coordinators[-1].invocation_count == 0
assert coordinators[-1].emergency_invocations == 0
assert not coordinators[-1].term_group_ledger
assert not coordinators[-1].kill_group_ledger
assert not coordinators[-1].term_process_ledger
assert not coordinators[-1].kill_process_ledger
pending_log = (root / "pending-interrupt.log").read_text(encoding="utf-8")
assert "completion-short-lived status=0" in pending_log
assert "identity reservation fallback" not in pending_log
assert "cleanup coordinator failed" not in pending_log
assert not holder_term.exists(), "baseline holder received signal during pending interrupt cleanup"

# Normal reserved-child completion has a separate boundary from the
# reservation-error case above.  The signal is queued immediately after the
# underlying wait callback, while reap/coordinator completion is still inside
# the wait mask; no cleanup or PID-reuse inspection may follow it.
normal_wait_callback_calls = [0]
def reserve_normal_wait_identity(process_id, initial_identity):
    identity = initial_identity or runner._process_identity(process_id)
    assert identity is not None
    return identity

def signal_after_normal_wait(coordinator, callback):
    result = original_wait_once(coordinator, callback)
    normal_wait_callback_calls[0] += 1
    if normal_wait_callback_calls[0] == 1:
        fixture_original_kill(os.getpid(), runner.signal.SIGTERM)
    return result

runner._reserve_process_identity = reserve_normal_wait_identity
runner._CleanupCoordinator.wait_once = signal_after_normal_wait
runner.os.killpg = forbidden_killpg
try:
    normal_wait_status = runner.main([
        "run", "--timeout-seconds", "2", "--term-grace-seconds", "0.1",
        "--log", str(root / "normal-wait-after-reap.log"), "--", sys.executable,
        "-c", immediate_exit_0_code,
    ])
finally:
    runner._reserve_process_identity = original_reserve
    runner._CleanupCoordinator.wait_once = tracked_wait_once
    runner.os.killpg = original_killpg
assert normal_wait_status == 143
assert normal_wait_callback_calls == [1]
assert coordinators[-1].wait_count == 1
assert coordinators[-1].wait_completed
assert coordinators[-1].completed and coordinators[-1].result
assert coordinators[-1].invocation_count == 0
assert coordinators[-1].emergency_invocations == 0
assert not coordinators[-1].term_group_ledger
assert not coordinators[-1].kill_group_ledger
assert not coordinators[-1].term_process_ledger
assert not coordinators[-1].kill_process_ledger
normal_wait_log = (root / "normal-wait-after-reap.log").read_text(encoding="utf-8")
assert "cleanup coordinator" not in normal_wait_log

def assert_exec_candidate_priority_fixture():
    """Exercise production fallback ordering without starting or signaling a process."""
    def identity(pid, command, pgid="700"):
        return {
            "pid": int(pid), "start": "same-start", "command": command,
            "generation": f"linux:{pid}", "pgid": str(pgid),
        }

    old_a = identity(700, "A-old")
    b = identity(702, "B")
    latest_a = identity(700, "A-new")
    current_a = identity(700, "A-current")
    calls = []
    coordinator = runner._CleanupCoordinator()
    original_boundary = runner._leader_boundary_is_reserved
    original_verified = runner._verified_group_members
    original_process_identity = runner._process_identity
    original_precise_generation = runner._precise_generation_token
    original_saved_signal = runner._signal_saved_process
    original_killpg_for_candidates = runner.os.killpg
    try:
        runner._leader_boundary_is_reserved = lambda _identity: "live"
        runner._verified_group_members = lambda *_args: [current_a]
        runner._process_identity = lambda pid: current_a if int(pid) == 700 else None
        def record_saved_signal(candidate, signum, ledger):
            if ledger is not None:
                ledger.add((int(candidate["pid"]), candidate["generation"]))
            calls.append(
                (candidate["pid"], candidate["start"], candidate["command"], signum)
            )
            return True

        runner._signal_saved_process = record_saved_signal
        runner.os.killpg = lambda *_args: (_ for _ in ()).throw(OSError("fixture group scan failure"))
        try:
            runner._signal_verified_group_once(
                700,
                [old_a, b, latest_a],
                old_a,
                runner.signal.SIGTERM,
                coordinator,
            )
        except runner.OwnerLeaseError as error:
            assert "saved process group signal failed" in str(error), error
        else:
            raise AssertionError("group syscall failure did not remain an OwnerLeaseError")
        assert {(pid, command) for pid, _start, command, _signum in calls} == {
            (700, "A-current"), (702, "B")
        }
        assert len(calls) == 2
        assert coordinator.term_group_ledger == {700}
        assert coordinator.term_direct_ledger == {(700, "linux:700")}
        assert coordinator.term_process_ledger == {(702, "linux:702")}
        assert not coordinator.group_covered.get(runner.signal.SIGTERM, set())
        assert coordinator.group_unverified.get(runner.signal.SIGTERM) == {700}

        calls.clear()
        coordinator_without_current = runner._CleanupCoordinator()
        def no_current_members(*_args):
            raise runner.OwnerLeaseError("fixture current group verification unavailable")

        runner._verified_group_members = no_current_members
        try:
            runner._signal_verified_group_once(
                700,
                [old_a, b, latest_a],
                old_a,
                runner.signal.SIGTERM,
                coordinator_without_current,
            )
        except runner.OwnerLeaseError as error:
            assert "current group verification unavailable" in str(error), error
        else:
            raise AssertionError("saved-only fallback did not remain an OwnerLeaseError")
        assert {(pid, command) for pid, _start, command, _signum in calls} == {
            (700, "A-new"), (702, "B")
        }
        assert len(calls) == 2
        assert coordinator_without_current.term_group_ledger == {700}
        assert coordinator_without_current.term_direct_ledger == {(700, "linux:700")}
        assert coordinator_without_current.term_process_ledger == {(702, "linux:702")}
        assert not coordinator_without_current.group_covered.get(runner.signal.SIGTERM, set())
        assert coordinator_without_current.group_unverified.get(runner.signal.SIGTERM) == {700}

        # A successful group syscall must post-check every covered member.  In
        # particular, this pure path guards against the old undefined
        # ``pid, generation`` post-check and proves that group coverage, not
        # individual ledgers, is recorded for the exact (pid,generation) set.
        success_calls = []
        success_coordinator = runner._CleanupCoordinator()
        runner._verified_group_members = lambda *_args: [current_a, b]
        runner._precise_generation_token = lambda pid: f"linux:{int(pid)}"
        runner.os.killpg = lambda pgid, signum: success_calls.append((pgid, signum))
        assert runner._signal_verified_group_once(
            700,
            [old_a, b, latest_a],
            old_a,
            runner.signal.SIGTERM,
            success_coordinator,
        )
        assert success_calls == [(700, runner.signal.SIGTERM)]
        assert success_coordinator.group_covered[runner.signal.SIGTERM] == {
            (700, "linux:700"), (702, "linux:702")
        }
        assert not success_coordinator.term_direct_ledger
        assert not success_coordinator.term_process_ledger
        assert not success_coordinator.group_unverified.get(runner.signal.SIGTERM, set())

        merge_members = []
        observations = iter(([identity(700, "A")], [identity(700, "B")], [identity(700, "A")]))
        runner._process_group_members = lambda _group: next(observations)
        for _attempt in range(3):
            runner._merge_process_group_members(700, merge_members, old_a)
        assert len(merge_members) == 1
        assert merge_members[0]["pid"] == 700
        assert merge_members[0]["command"] == "A"
    finally:
        runner._leader_boundary_is_reserved = original_boundary
        runner._verified_group_members = original_verified
        runner._process_identity = original_process_identity
        runner._precise_generation_token = original_precise_generation
        runner._signal_saved_process = original_saved_signal
        runner.os.killpg = original_killpg_for_candidates
        runner._process_group_members = original_group_members

assert_exec_candidate_priority_fixture()

def assert_process_generation_token_fixtures():
    """Exercise precise Linux/Darwin token parsing without calling either API."""
    suffix = b" S " + b" ".join([b"0"] * 18) + b" 456"
    assert runner._linux_starttime_token_from_stat(
        b"703 (name ) with )" + suffix, 703
    ) == "linux:456"
    try:
        runner._linux_starttime_token_from_stat(b"703 (short) S 1", 703)
    except runner.OwnerLeaseError:
        pass
    else:
        raise AssertionError("malformed Linux generation token was accepted")

    info = runner._DarwinProcBsdInfo()
    info.pbi_pid = 704
    info.pbi_start_tvsec = 1700000000
    info.pbi_start_tvusec = 123456
    raw_info = bytes(info)
    assert runner._darwin_start_token_from_buffer(raw_info, 704) == "darwin:1700000000:123456"
    try:
        runner._darwin_start_token_from_buffer(raw_info[:-1], 704)
    except runner.OwnerLeaseError:
        pass
    else:
        raise AssertionError("Darwin size mismatch was accepted")
    try:
        runner._darwin_start_token_from_buffer(raw_info, 705)
    except runner.OwnerLeaseError:
        pass
    else:
        raise AssertionError("Darwin PID mismatch was accepted")

    try:
        runner._validate_generation_token("lstart:Wed Jul 29 00:00:00 2026")
    except runner.OwnerLeaseError:
        pass
    else:
        raise AssertionError("display lstart was accepted as generation authority")
    original_platform_for_api = runner.sys.platform
    original_cdll = runner.ctypes.CDLL
    try:
        runner.sys.platform = "darwin"
        runner.ctypes.CDLL = lambda *_args, **_kwargs: (_ for _ in ()).throw(OSError("fixture API failure"))
        try:
            runner._precise_generation_token(704)
        except runner.OwnerLeaseError:
            pass
        else:
            raise AssertionError("Darwin proc_pidinfo API failure was accepted")
    finally:
        runner.sys.platform = original_platform_for_api
        runner.ctypes.CDLL = original_cdll

    saved = {
        "pid": 705, "start": "display", "generation": "linux:705",
        "command": "old", "pgid": "705",
    }
    original_platform = runner.sys.platform
    original_pidfd_open = getattr(runner.os, "pidfd_open", None)
    original_pidfd_send = getattr(runner.signal, "pidfd_send_signal", None)
    original_close = runner.os.close
    original_identity = runner._process_identity
    order = []
    try:
        runner.sys.platform = "linux"
        runner.os.pidfd_open = lambda _pid, _flags: order.append("pidfd-open") or 99
        runner.signal.pidfd_send_signal = lambda _fd, _signum: order.append("pidfd-signal")
        runner.os.close = lambda _fd: order.append("pidfd-close")
        runner._process_identity = lambda _pid: order.append("generation-check") or {
            **saved, "command": "new", "pgid": "1705"
        }
        assert runner._signal_saved_process(saved, runner.signal.SIGTERM, set())
        assert order == [
            "pidfd-open", "generation-check", "pidfd-signal",
            "generation-check", "pidfd-close",
        ]
    finally:
        runner.sys.platform = original_platform
        runner._process_identity = original_identity
        runner.os.close = original_close
        if original_pidfd_open is None:
            delattr(runner.os, "pidfd_open")
        else:
            runner.os.pidfd_open = original_pidfd_open
        if original_pidfd_send is None:
            delattr(runner.signal, "pidfd_send_signal")
        else:
            runner.signal.pidfd_send_signal = original_pidfd_send

assert_process_generation_token_fixtures()

def assert_process_identity_census_fixtures():
    """Reject a PID whose precise generation changes during one census."""
    original_generation = runner._precise_generation_token
    original_field = runner._process_field
    original_getpgid = runner.os.getpgid
    original_group_members = runner._process_group_members
    original_process_identity = runner._process_identity
    original_check_output = runner.subprocess.check_output
    generation_samples = iter(("linux:801", "linux:802"))
    try:
        runner._precise_generation_token = lambda _pid: next(generation_samples)
        runner._process_field = lambda _pid, field: {
            "lstart": "display-start",
            "command": "census-command",
        }[field]
        runner.os.getpgid = lambda _pid: 801
        try:
            runner._process_identity(801)
        except runner.OwnerLeaseError:
            pass
        else:
            raise AssertionError("mixed-generation identity census was accepted")

        # The global ps row is only a candidate.  A stable identity that has
        # already moved to another PGID/generation must never enter saved
        # members, even when its numeric PID and the initial row match.
        runner.subprocess.check_output = lambda *_args, **_kwargs: "801 801\n"
        moved_identity = {
            "pid": "801", "start": "display-start", "generation": "linux:802",
            "command": "exec-transition", "pgid": "802",
        }
        runner._process_identity = lambda _pid: moved_identity
        assert runner._process_group_members(801) == []

        stable_identity = {**moved_identity, "generation": "linux:801", "pgid": "801"}
        runner._process_identity = lambda _pid: stable_identity
        assert runner._process_group_members(801) == [stable_identity]
    finally:
        runner._precise_generation_token = original_generation
        runner._process_field = original_field
        runner.os.getpgid = original_getpgid
        runner._process_group_members = original_group_members
        runner._process_identity = original_process_identity
        runner.subprocess.check_output = original_check_output

assert_process_identity_census_fixtures()

def assert_platform_individual_signal_policy_fixture():
    """Darwin must fail closed; Linux must require pidfd APIs."""
    original_platform = runner.sys.platform
    original_kill = runner.os.kill
    had_pidfd_open = hasattr(runner.os, "pidfd_open")
    had_pidfd_send = hasattr(runner.signal, "pidfd_send_signal")
    original_pidfd_open = getattr(runner.os, "pidfd_open", None)
    original_pidfd_send = getattr(runner.signal, "pidfd_send_signal", None)
    kill_calls = []
    try:
        runner.sys.platform = "darwin"
        runner.os.kill = lambda *args: kill_calls.append(args)
        try:
            runner._open_individual_pidfd(802, "fixture Darwin actor")
        except runner.OwnerLeaseError:
            pass
        else:
            raise AssertionError("Darwin individual signal capability was accepted")
        assert not kill_calls

        runner.sys.platform = "linux"
        if had_pidfd_open:
            delattr(runner.os, "pidfd_open")
        if had_pidfd_send:
            delattr(runner.signal, "pidfd_send_signal")
        try:
            runner._open_individual_pidfd(802, "fixture missing pidfd actor")
        except runner.OwnerLeaseError:
            pass
        else:
            raise AssertionError("Linux individual signal without pidfd was accepted")
    finally:
        runner.sys.platform = original_platform
        runner.os.kill = original_kill
        if had_pidfd_open:
            runner.os.pidfd_open = original_pidfd_open
        elif hasattr(runner.os, "pidfd_open"):
            delattr(runner.os, "pidfd_open")
        if had_pidfd_send:
            runner.signal.pidfd_send_signal = original_pidfd_send
        elif hasattr(runner.signal, "pidfd_send_signal"):
            delattr(runner.signal, "pidfd_send_signal")

assert_platform_individual_signal_policy_fixture()

def assert_owner_lease_fd_lifecycle_fixture():
    """Every pre-transfer failure closes the opened descriptor exactly once."""
    original_configuration = runner._owner_lease_configuration
    original_validate = runner._validate_lease_path
    original_parse = runner._parse_identity
    original_open = runner.os.open
    original_fstat = runner.os.fstat
    original_dup2 = runner.os.dup2
    original_close = runner.os.close
    original_getuid = runner.os.getuid
    close_calls = []
    try:
        runner._owner_lease_configuration = lambda: ("/fixture/owner.lease", "1:2")
        runner._validate_lease_path = lambda *_args: (1, 2)
        runner._parse_identity = lambda _raw: (1, 2)
        runner.os.getuid = lambda: 42
        runner.os.open = lambda *_args, **_kwargs: 10
        runner.os.fstat = lambda _fd: type(
            "LeaseStat", (), {
                "st_uid": 42,
                "st_mode": stat.S_IFREG | 0o600,
                "st_dev": 1,
                "st_ino": 2,
            }
        )()
        runner.os.dup2 = lambda *_args, **_kwargs: None
        runner.os.close = lambda fd: close_calls.append(fd)
        assert runner.open_owner_lease() == runner.OWNER_LEASE_FD
        assert close_calls == [10]

        for failing_call in ("fstat", "dup2"):
            close_calls.clear()
            if failing_call == "fstat":
                runner.os.fstat = lambda _fd: (_ for _ in ()).throw(OSError("fstat"))
            else:
                runner.os.fstat = original_fstat
                runner.os.fstat = lambda _fd: type(
                    "LeaseStat", (), {
                        "st_uid": 42, "st_mode": stat.S_IFREG | 0o600,
                        "st_dev": 1, "st_ino": 2,
                    }
                )()
                runner.os.dup2 = lambda *_args, **_kwargs: (_ for _ in ()).throw(OSError("dup2"))
            try:
                runner.open_owner_lease()
            except runner.OwnerLeaseError:
                pass
            else:
                raise AssertionError(f"{failing_call} failure was accepted")
            assert close_calls == [10], (failing_call, close_calls)

        close_calls.clear()
        runner.os.open = lambda *_args, **_kwargs: runner.OWNER_LEASE_FD
        runner.os.dup2 = lambda *_args, **_kwargs: None
        runner.open_owner_lease()
        assert close_calls == []
    finally:
        runner._owner_lease_configuration = original_configuration
        runner._validate_lease_path = original_validate
        runner._parse_identity = original_parse
        runner.os.open = original_open
        runner.os.fstat = original_fstat
        runner.os.dup2 = original_dup2
        runner.os.close = original_close
        runner.os.getuid = original_getuid

assert_owner_lease_fd_lifecycle_fixture()

def assert_saved_actor_generation_matcher_fixture():
    """Saved authority is PID/precise-generation-only while reuse and inspection fail closed."""
    saved = {
        "pid": "703", "start": "escape-start", "command": "old-command",
        "generation": "linux:703", "pgid": "703",
    }
    current = {
        "pid": "703", "start": "escape-start", "command": "new-command",
        "generation": "linux:703", "pgid": "1703",
    }
    original_field = runner._process_field
    original_identity = runner._process_identity
    original_kill = runner.os.kill
    original_platform = runner.sys.platform
    had_pidfd_open = hasattr(runner.os, "pidfd_open")
    had_pidfd_send = hasattr(runner.signal, "pidfd_send_signal")
    original_pidfd_open = getattr(runner.os, "pidfd_open", None)
    original_pidfd_send = getattr(runner.signal, "pidfd_send_signal", None)
    original_close = runner.os.close
    production_signal_events = []
    try:
        runner._process_field = lambda _pid, field: "R" if field == "stat" else "1703"
        runner._process_identity = lambda _pid: current
        runner.sys.platform = "linux"
        runner.os.pidfd_open = lambda _pid, _flags: 99
        runner.signal.pidfd_send_signal = lambda _fd, signum: production_signal_events.append((703, signum))
        runner.os.close = lambda _fd: None
        coordinator = runner._CleanupCoordinator()
        ledger = coordinator.phase_direct_ledger(runner.signal.SIGTERM)
        assert runner._signal_saved_process(
            saved, runner.signal.SIGTERM, ledger
        )
        assert production_signal_events == [(703, runner.signal.SIGTERM)]
        assert ledger == {(703, "linux:703")}
        assert not runner._signal_saved_process(saved, runner.signal.SIGTERM, ledger)
        assert production_signal_events == [(703, runner.signal.SIGTERM)]

        production_signal_events.clear()
        reuse_ledger = set()
        runner._process_identity = lambda _pid: {
            **current, "generation": "linux:1703"
        }
        assert not runner._signal_saved_process(saved, runner.signal.SIGTERM, reuse_ledger)
        assert production_signal_events == []
        assert reuse_ledger == set()

        def inspection_failure(_pid):
            raise runner.OwnerLeaseError("fixture saved identity inspection failure")

        runner._process_identity = inspection_failure
        try:
            runner._signal_saved_process(saved, runner.signal.SIGTERM, set())
        except runner.OwnerLeaseError:
            pass
        else:
            raise AssertionError("saved identity inspection failure was accepted")
        assert production_signal_events == []
        escape_observation = {
            "status": 0, "result": True, "wait_count": coordinator.wait_count,
            "production_signal_events": tuple(production_signal_events),
        }
        assert escape_observation["status"] == 0
        assert escape_observation["result"] is True
        assert escape_observation["wait_count"] == 0
    finally:
        runner._process_field = original_field
        runner._process_identity = original_identity
        runner.sys.platform = original_platform
        runner.os.kill = original_kill
        runner.os.close = original_close
        if had_pidfd_open:
            runner.os.pidfd_open = original_pidfd_open
        elif hasattr(runner.os, "pidfd_open"):
            delattr(runner.os, "pidfd_open")
        if had_pidfd_send:
            runner.signal.pidfd_send_signal = original_pidfd_send
        elif hasattr(runner.signal, "pidfd_send_signal"):
            delattr(runner.signal, "pidfd_send_signal")

assert_saved_actor_generation_matcher_fixture()

def assert_saved_actor_retirement_classifier_fixture():
    """Keep absent/zombie/reused distinct from same-generation live residue."""
    saved = {
        "pid": "704", "start": "saved-start", "command": "old",
        "generation": "linux:704", "pgid": "704",
    }
    original_field = runner._process_field
    original_identity = runner._process_identity
    original_kill = runner.os.kill
    try:
        runner._process_field = lambda _pid, _field: "R"
        runner._process_identity = lambda _pid: {
            **saved, "command": "new", "pgid": "1704"
        }
        assert not runner._saved_members_are_retired([], saved)

        runner._process_identity = lambda _pid: {**saved, "generation": "linux:1705"}
        assert runner._saved_members_are_retired([], saved)

        def inspection_error(_pid, _field):
            raise runner.OwnerLeaseError("fixture inspection error")

        runner._process_field = inspection_error
        assert not runner._saved_members_are_retired([], saved)

        runner._process_field = lambda _pid, _field: "Z"
        assert runner._saved_members_are_retired([], saved)

        runner._process_field = lambda _pid, _field: ""
        runner._process_identity = lambda _pid: None
        runner.os.kill = lambda *_args: (_ for _ in ()).throw(ProcessLookupError())
        assert runner._saved_members_are_retired([], saved)
    finally:
        runner._process_field = original_field
        runner._process_identity = original_identity
        runner.os.kill = original_kill

assert_saved_actor_retirement_classifier_fixture()

def assert_emergency_individual_failure_is_sticky():
    """Individual emergency failures stay failed after actors disappear."""
    original_group = runner._signal_reserved_group_once
    original_direct = runner._signal_unreaped_child_once
    original_lease = runner._signal_lease_holders
    original_secondary = runner._signal_secondary_holders
    original_group_scan = runner._owned_pgid_has_live_members
    original_lease_scan = runner._lease_holders_except_runner
    original_secondary_scan = runner._secondary_holders_except_runner
    try:
        runner._signal_reserved_group_once = lambda *_args, **_kwargs: False
        def individual_failure(*_args, **_kwargs):
            raise runner.OwnerLeaseError("fixture individual emergency signal failure")

        runner._signal_unreaped_child_once = individual_failure
        runner._signal_lease_holders = individual_failure
        runner._signal_secondary_holders = individual_failure
        runner._owned_pgid_has_live_members = lambda _pgid: False
        runner._lease_holders_except_runner = lambda *_args, **_kwargs: []
        runner._secondary_holders_except_runner = lambda *_args, **_kwargs: []
        wait_calls = []
        coordinator = runner._CleanupCoordinator()
        fake_process = type("FakeProcess", (), {"pid": 1701})()
        result = runner._emergency_cleanup_reserved_child(
            fake_process,
            0.0,
            ("/fixture/lease", "1:1"),
            ("/fixture/log", "1:2"),
            coordinator=coordinator,
            reap_callback=lambda: wait_calls.append(1) or 0,
        )
        coordinator.finish(result)
        assert result is False
        assert coordinator.failure and not coordinator.result
        assert coordinator.emergency_fallback_failures == {
            runner.signal.SIGTERM, runner.signal.SIGKILL
        }
        assert wait_calls == [1]

        original_emergency = runner._emergency_cleanup_reserved_child
        try:
            runner._emergency_cleanup_reserved_child = lambda *_args, **_kwargs: True
            mechanical = runner._CleanupCoordinator()
            mechanical.begin("normal")
            mechanical.sticky_failure = True
            mechanical_result = runner._emergency_cleanup_reserved_child(fake_process, 0.0, None, None)
            mechanical.finish(mechanical_result)
            assert mechanical_result is True
            assert mechanical.failure and not mechanical.result
        finally:
            runner._emergency_cleanup_reserved_child = original_emergency
    finally:
        runner._signal_reserved_group_once = original_group
        runner._signal_unreaped_child_once = original_direct
        runner._signal_lease_holders = original_lease
        runner._signal_secondary_holders = original_secondary
        runner._owned_pgid_has_live_members = original_group_scan
        runner._lease_holders_except_runner = original_lease_scan
        runner._secondary_holders_except_runner = original_secondary_scan

assert_emergency_individual_failure_is_sticky()

def assert_sticky_main_orchestration_fixture():
    """Exercise main -> nested coordinated_cleanup with a mechanical emergency pass."""
    original_popen = runner.subprocess.Popen
    original_identity = runner._process_identity
    original_reserve = runner._reserve_process_identity
    original_wait_for_exit = runner._wait_for_process_exit
    original_terminate = runner.terminate_process_group
    original_emergency = runner._emergency_cleanup_reserved_child
    original_retired = runner._saved_members_are_retired
    original_owner_configuration = runner._owner_lease_configuration
    original_verified_group_members = runner._verified_group_members
    original_secondary_holders = runner._secondary_holders_except_runner
    class MockProcess:
        pid = 1811
        args = ["mock-managed-child"]
        returncode = None

        def wait(self, timeout=None):
            self.returncode = 0
            return 0

        def poll(self):
            return self.returncode

    process = MockProcess()
    identity = {
        "pid": str(process.pid), "start": "mock-start", "ppid": str(os.getpid()),
        "generation": "linux:1811", "pgid": str(process.pid), "command": "mock-command",
    }
    orchestration_log = root / "sticky-main-orchestration.log"
    def mock_popen(*_args, **_kwargs):
        return process
    def mock_identity(pid):
        return dict(identity) if int(pid) == process.pid else None
    def mock_timeout(*_args, **_kwargs):
        raise subprocess.TimeoutExpired(["mock-managed-child"], 2)
    group_scan_calls = []
    def mock_verified_group_members(process_group_id, saved_members, saved_identity):
        group_scan_calls.append(
            (
                int(process_group_id),
                [dict(member) for member in saved_members],
                dict(saved_identity),
            )
        )
        return []
    try:
        runner.subprocess.Popen = mock_popen
        runner._process_identity = mock_identity
        runner._reserve_process_identity = lambda _pid, _initial: dict(identity)
        runner._wait_for_process_exit = mock_timeout
        runner.terminate_process_group = lambda *_args, **_kwargs: False
        runner._emergency_cleanup_reserved_child = lambda *_args, **_kwargs: True
        runner._saved_members_are_retired = lambda *_args, **_kwargs: True
        runner._owner_lease_configuration = lambda: None
        runner._verified_group_members = mock_verified_group_members
        # The log-FD scan is outside this fixture's ownership concern.  Keep
        # the full Popen replacement pure on Darwin, where that scan uses
        # subprocess.run/lsof, without changing production behavior.
        runner._secondary_holders_except_runner = lambda *_args, **_kwargs: []
        status = runner.main([
            "run", "--timeout-seconds", "2", "--term-grace-seconds", "0.1",
            "--log", str(orchestration_log), "--", sys.executable, "-c", "pass",
        ])
        coordinator = coordinators[-1]
        log_text = orchestration_log.read_text(encoding="utf-8")
        assert status == 125
        assert coordinator.invocation_count == 2
        assert coordinator.emergency_invocations == 1
        assert coordinator.completed and coordinator.failure and not coordinator.result
        assert process.returncode == 0
        assert "cleanup coordinator failed" in log_text
        assert "timeout after" not in log_text
        assert "cleaned surviving owned process" not in log_text
        assert len(group_scan_calls) == 1
        scanned_pgid, scanned_members, scanned_identity = group_scan_calls[0]
        assert scanned_pgid == process.pid == 1811
        assert scanned_identity["pid"] == identity["pid"]
        assert scanned_identity["generation"] == identity["generation"]
        assert scanned_identity["pgid"] == identity["pgid"]
        assert len(scanned_members) == 1
        assert scanned_members[0]["pid"] == identity["pid"]
        assert scanned_members[0]["generation"] == identity["generation"]
        assert scanned_members[0]["pgid"] == identity["pgid"]
    finally:
        runner.subprocess.Popen = original_popen
        runner._process_identity = original_identity
        runner._reserve_process_identity = original_reserve
        runner._wait_for_process_exit = original_wait_for_exit
        runner.terminate_process_group = original_terminate
        runner._emergency_cleanup_reserved_child = original_emergency
        runner._saved_members_are_retired = original_retired
        runner._owner_lease_configuration = original_owner_configuration
        runner._verified_group_members = original_verified_group_members
        runner._secondary_holders_except_runner = original_secondary_holders

assert_sticky_main_orchestration_fixture()

live_pid = root / "live.pid"
live_code = f"import pathlib, os, time; pathlib.Path({str(live_pid)!r}).write_text(str(os.getpid())); time.sleep(30)"
phase_dynamic_import_template = (
    f"import sys\n"
    f"import importlib.util\n"
    f"_generation_spec=importlib.util.spec_from_file_location('phase_runner_generation', {str(runner_path)!r})\n"
    "_generation_runner=importlib.util.module_from_spec(_generation_spec)\n"
    "sys.modules[_generation_spec.name]=_generation_runner\n"
    "_generation_spec.loader.exec_module(_generation_runner)\n"
)
phase_generation_tools = (
    phase_dynamic_import_template
    + "import hashlib\n"
    + "IDENTITY_STABLE_FIELDS=('pid', 'start', 'ppid', 'pgid', 'sid', 'command', 'process_generation')\n"
    + "def command_identity(command):\n"
    + "    if not isinstance(command, str) or not command:\n"
    + "        raise RuntimeError('process command identity was unavailable')\n"
    + "    return 'sha256:' + hashlib.sha256(command.encode('utf-8')).hexdigest()\n"
    + "def command_fingerprint_is_valid(value):\n"
    + "    return (\n"
    + "        isinstance(value, str)\n"
    + "        and value.startswith('sha256:')\n"
    + "        and len(value) == len('sha256:') + 64\n"
    + "        and all(character in '0123456789abcdef' for character in value[len('sha256:'):])\n"
    + "    )\n"
    + "def identity_samples_match(first, second):\n"
    + "    if not isinstance(first, dict) or not isinstance(second, dict):\n"
    + "        return False\n"
    + "    required_fields=IDENTITY_STABLE_FIELDS + ('state',)\n"
    + "    if any(not sample.get(field) for sample in (first, second) for field in required_fields):\n"
    + "        return False\n"
    + "    if any(not isinstance(sample.get('state'), str) for sample in (first, second)):\n"
    + "        return False\n"
    + "    if any(sample['state'].startswith('Z') for sample in (first, second)):\n"
    + "        return False\n"
    + "    if any(not command_fingerprint_is_valid(sample['command']) for sample in (first, second)):\n"
    + "        return False\n"
    + "    return all(first[field] == second[field] for field in IDENTITY_STABLE_FIELDS)\n"
    + "def assert_identity_sampling_fixture():\n"
    + "    stable={'pid': 1, 'start': 'start', 'ppid': 2, 'pgid': 3, 'sid': 4, 'command': 'sha256:' + 'a' * 64, 'process_generation': 'darwin:1:1', 'state': 'S'}\n"
    + "    transitioned={**stable, 'state': 'Ss'}\n"
    + "    assert identity_samples_match(stable, transitioned)\n"
    + "    assert not identity_samples_match(stable, {**stable, 'state': 'Z'})\n"
    + "    assert not identity_samples_match(stable, {**stable, 'state': ''})\n"
    + "    assert not identity_samples_match(stable, {**stable, 'state': 1})\n"
    + "    assert not identity_samples_match(stable, {**stable, 'command': ''})\n"
    + "    assert not identity_samples_match(stable, {**stable, 'command': 'python3 phase-direct.py phase-generation'})\n"
    + "    mutated_command = stable['command'][:-1] + ('0' if stable['command'][-1] != '0' else '1')\n"
    + "    assert not identity_samples_match(stable, {**stable, 'command': mutated_command})\n"
    + "    assert command_identity('x') != command_identity('x!')\n"
    + "    try:\n"
    + "        command_identity('')\n"
    + "    except RuntimeError:\n"
    + "        pass\n"
    + "    else:\n"
    + "        raise AssertionError('empty command identity was accepted')\n"
    + "assert_identity_sampling_fixture()\n"
    + "def precise_generation_for_pid(pid):\n"
    + "    return _generation_runner._precise_generation_token(int(pid))\n"
)
phase_identity_tools = phase_generation_tools + r'''
import json
import os
import pathlib
import signal
import stat
import subprocess
import sys
import time

RECORD_LIMIT = 8192
ROOT_ANCHORS = {}

def _root_signature(value):
    return (
        value.st_dev,
        value.st_ino,
        value.st_uid,
        value.st_mode & 0o777,
    )

def _open_root_dir(root_dir):
    root_dir = pathlib.Path(root_dir)
    path_stat = os.lstat(root_dir)
    path_signature = _root_signature(path_stat)
    if not stat.S_ISDIR(path_stat.st_mode) or path_stat.st_uid != os.getuid() or (path_stat.st_mode & 0o777) != 0o700:
        raise RuntimeError("identity root is not a private directory")
    key = str(root_dir)
    expected = ROOT_ANCHORS.setdefault(key, path_signature)
    flags = os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | getattr(os, "O_NOFOLLOW", 0)
    descriptor = os.open(root_dir, flags)
    try:
        fd_stat = os.fstat(descriptor)
        if _root_signature(fd_stat) != expected or path_signature != expected:
            raise RuntimeError("identity root was renamed or replaced")
        return descriptor, expected
    except Exception:
        os.close(descriptor)
        raise

def _ps_field(pid, field):
    value = subprocess.check_output(
        ["ps", "-o", f"{field}=", "-p", str(pid)], text=True
    ).strip()
    if not value:
        raise RuntimeError(f"ps field {field} was empty for pid {pid}")
    return value

def _identity_sample(pid):
    pid = int(pid)
    command = _ps_field(pid, "command")
    sample = {
        "pid": pid,
        "start": _ps_field(pid, "lstart"),
        "ppid": int(_ps_field(pid, "ppid")),
        "pgid": int(_ps_field(pid, "pgid")),
        "sid": os.getsid(pid),
        "state": _ps_field(pid, "stat"),
        "command": command_identity(command),
        "process_generation": precise_generation_for_pid(pid),
    }
    if (
        sample["pid"] <= 0
        or sample["ppid"] <= 0
        or sample["pgid"] <= 0
        or sample["sid"] <= 0
        or not sample["start"]
        or not sample["command"]
        or not sample["state"]
        or not isinstance(sample["state"], str)
        or sample["state"].startswith("Z")
    ):
        raise RuntimeError("process identity sample was incomplete or non-live")
    return sample

IDENTITY_SAMPLE_DEADLINE_SECONDS = 0.5
IDENTITY_SAMPLE_INTERVAL_SECONDS = 0.01

def identity_for_pid(pid, role, generation, *, clock=None, sleeper=None, sample_provider=None):
    clock = time.monotonic if clock is None else clock
    sleeper = time.sleep if sleeper is None else sleeper
    sample_provider = _identity_sample if sample_provider is None else sample_provider
    deadline = clock() + IDENTITY_SAMPLE_DEADLINE_SECONDS
    previous = None
    while clock() < deadline:
        try:
            current = sample_provider(pid)
        except (OSError, RuntimeError, ValueError, subprocess.CalledProcessError):
            previous = None
        else:
            if clock() >= deadline:
                previous = None
                break
            if previous is not None and identity_samples_match(previous, current):
                return {**current, "role": role, "generation": generation}
            previous = current
        remaining = deadline - clock()
        if remaining <= 0:
            break
        sleeper(min(IDENTITY_SAMPLE_INTERVAL_SECONDS, remaining))
    raise RuntimeError("process identity did not stabilize")

def _record_signature(value):
    return (
        value.st_dev,
        value.st_ino,
        value.st_mode,
        value.st_uid,
        value.st_nlink,
        value.st_size,
    )

def write_identity(path, payload, root_dir):
    path = pathlib.Path(path)
    root_dir = pathlib.Path(root_dir)
    if path.parent != root_dir:
        raise RuntimeError("identity record parent is not the exact private root")
    encoded = (json.dumps(payload, sort_keys=True) + "\n").encode("utf-8")
    if len(encoded) > RECORD_LIMIT:
        raise ValueError("identity record exceeds bounded size")
    root_fd, root_anchor = _open_root_dir(root_dir)
    temporary = path.with_name(
        f".{path.name}.{payload['pid']}.{payload['generation']}.tmp"
    )
    descriptor = -1
    try:
        parent_before = _root_signature(os.fstat(root_fd))
        flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0)
        descriptor = os.open(temporary.name, flags, 0o600, dir_fd=root_fd)
        os.fchmod(descriptor, 0o600)
        written = 0
        while written < len(encoded):
            written += os.write(descriptor, encoded[written:])
        os.fsync(descriptor)
        temporary_stat = os.stat(temporary.name, dir_fd=root_fd, follow_symlinks=False)
        if (
            not stat.S_ISREG(temporary_stat.st_mode)
            or temporary_stat.st_uid != os.getuid()
            or (temporary_stat.st_mode & 0o777) != 0o600
            or temporary_stat.st_nlink != 1
        ):
            raise RuntimeError("temporary identity record is unsafe")
        try:
            os.stat(path.name, dir_fd=root_fd, follow_symlinks=False)
        except FileNotFoundError:
            pass
        else:
            raise FileExistsError(path)
        os.close(descriptor)
        descriptor = -1
        # link() publishes without replacing a pre-existing final path.
        os.link(
            temporary.name,
            path.name,
            src_dir_fd=root_fd,
            dst_dir_fd=root_fd,
            follow_symlinks=False,
        )
        os.unlink(temporary.name, dir_fd=root_fd)
        os.fsync(root_fd)
        if _root_signature(os.fstat(root_fd)) != parent_before or parent_before != root_anchor:
            raise RuntimeError("identity root changed during publish")
    finally:
        if descriptor >= 0:
            os.close(descriptor)
        try:
            os.unlink(temporary.name, dir_fd=root_fd)
        except FileNotFoundError:
            pass
        os.close(root_fd)

def read_identity(path, expected_role, expected_generation, root_dir):
    path = pathlib.Path(path)
    root_dir = pathlib.Path(root_dir)
    if path.parent != root_dir:
        return None
    root_fd = None
    descriptor = None
    record = None
    try:
        root_fd, root_anchor = _open_root_dir(root_dir)
        flags = os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0)
        descriptor = os.open(path.name, flags, dir_fd=root_fd)
        before = os.fstat(descriptor)
        path_before = os.stat(path.name, dir_fd=root_fd, follow_symlinks=False)
        if (
            not stat.S_ISREG(before.st_mode)
            or before.st_uid != os.getuid()
            or (before.st_mode & 0o777) != 0o600
            or before.st_nlink != 1
            or before.st_size > RECORD_LIMIT
            or _record_signature(before) != _record_signature(path_before)
        ):
            return None
        chunks = []
        size = 0
        while True:
            chunk = os.read(descriptor, min(4096, RECORD_LIMIT + 1 - size))
            if not chunk:
                break
            chunks.append(chunk)
            size += len(chunk)
            if size > RECORD_LIMIT or size > before.st_size:
                return None
        if size != before.st_size:
            return None
        after = os.fstat(descriptor)
        path_after = os.stat(path.name, dir_fd=root_fd, follow_symlinks=False)
        root_after = os.fstat(root_fd)
        if (
            _record_signature(before) != _record_signature(after)
            or _record_signature(after) != _record_signature(path_after)
            or _root_signature(root_after) != root_anchor
        ):
            return None
        record = json.loads(b"".join(chunks).decode("utf-8"))
    except (OSError, ValueError, UnicodeError, json.JSONDecodeError):
        return None
    finally:
        if descriptor is not None:
            os.close(descriptor)
        if root_fd is not None:
            os.close(root_fd)
    if not isinstance(record, dict):
        return None
    if record.get("role") != expected_role or record.get("generation") != expected_generation:
        return None
    required = ("pid", "start", "ppid", "pgid", "sid", "state", "command", "process_generation", "role", "generation")
    if any(not record.get(field) for field in required):
        return None
    if not command_fingerprint_is_valid(record.get("command")):
        return None
    if not isinstance(record.get("state"), str) or not record["state"] or record["state"].startswith("Z"):
        return None
    try:
        if any(int(record[field]) <= 0 for field in ("pid", "ppid", "pgid", "sid")):
            return None
    except (TypeError, ValueError):
        return None
    return record
'''
phase_holder_code = (
    f"{phase_identity_tools}\n"
    "control_fd=int(sys.argv[1]); record_path=pathlib.Path(sys.argv[2]); "
    "role=sys.argv[3]; generation=sys.argv[4]; root_dir=pathlib.Path(sys.argv[5]); "
    "cooperative_exit=pathlib.Path(sys.argv[7]); "
    "ROOT_ANCHORS[str(root_dir)]=tuple(int(item) for item in sys.argv[6].split(':'))\n"
    "token=os.read(control_fd, 1); os.close(control_fd)\n"
    "if token != b'G':\n"
    "    sys.exit(125)\n"
    "record=read_identity(record_path, role, generation, root_dir)\n"
    "current=identity_for_pid(os.getpid(), role, generation)\n"
    "if record is None or not identity_samples_match(record, current):\n"
    "    sys.exit(125)\n"
    "signal.signal(signal.SIGTERM, signal.SIG_IGN)\n"
    "while not cooperative_exit.exists():\n"
    "    time.sleep(0.01)"
)
phase_saved_child_code = (
    "import pathlib, signal, sys, time\n"
    "cooperative_exit=pathlib.Path(sys.argv[1])\n"
    "signal.signal(signal.SIGTERM, signal.SIG_IGN)\n"
    "while not cooperative_exit.exists():\n"
    "    time.sleep(0.01)"
)
phase_saved_child_escape_code = (
    f"{phase_generation_tools}\n"
    f"import json, os, pathlib, signal, subprocess, sys, time\n"
    f"release=pathlib.Path({str(phase_escape_release)!r}); moved=pathlib.Path({str(phase_escape_moved_record)!r}); cooperative_exit=pathlib.Path(sys.argv[1]); generation=sys.argv[2]\n"
    "while not release.exists():\n"
    "    time.sleep(0.01)\n"
    "os.setsid()\n"
    "def field(name):\n"
    "    return subprocess.check_output(['ps', '-o', name + '=', '-p', str(os.getpid())], text=True).strip()\n"
    "payload=json.dumps({'pid': str(os.getpid()), 'start': field('lstart'), 'process_generation': precise_generation_for_pid(os.getpid()), 'ppid': field('ppid'), 'pgid': field('pgid'), 'sid': str(os.getsid(os.getpid())), 'state': field('stat'), 'command': command_identity(field('command')), 'role': 'saved-only', 'generation': generation}, sort_keys=True).encode('utf-8') + b'\\n'\n"
    "moved_fd=os.open(moved, os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, 'O_NOFOLLOW', 0), 0o600)\n"
    "try:\n"
    "    os.write(moved_fd, payload); os.fsync(moved_fd)\n"
    "finally:\n"
    "    os.close(moved_fd)\n"
    "signal.signal(signal.SIGTERM, signal.SIG_IGN)\n"
    "while not cooperative_exit.exists():\n"
    "    time.sleep(0.01)"
)
phase_direct_code = (
    f"{phase_identity_tools}\n"
    f"generation=sys.argv[1]; root_dir=pathlib.Path({str(root)!r}); "
    f"direct_path=pathlib.Path({str(phase_direct_pid)!r}); "
    f"lease_path_local=pathlib.Path({str(phase_lease_pid)!r}); "
    f"stdio_path_local=pathlib.Path({str(phase_stdio_pid)!r}); "
    f"saved_path=pathlib.Path({str(phase_saved_record)!r}); "
    f"cooperative_exit_local=pathlib.Path({str(phase_cooperative_exit)!r}); "
    f"holder_code={phase_holder_code!r}; "
    f"saved_code={phase_saved_child_code!r}; "
    f"ROOT_ANCHORS[str(root_dir)]={phase_root_anchor!r}; "
    f"root_anchor_text=':'.join(str(item) for item in {phase_root_anchor!r}); "
    "direct_first=identity_for_pid(os.getpid(), 'direct-managed', generation); "
    "direct_second=identity_for_pid(os.getpid(), 'direct-managed', generation)\n"
    "if not identity_samples_match(direct_first, direct_second):\n"
    "    sys.exit(125)\n"
    "write_identity(direct_path, direct_first, root_dir)\n"
    "saved_child=subprocess.Popen([sys.executable, '-c', saved_code, str(cooperative_exit_local), generation], close_fds=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=False)\n"
    "saved_identity=identity_for_pid(saved_child.pid, 'saved-only', generation)\n"
    "write_identity(saved_path, saved_identity, root_dir)\n"
    "def spawn_holder(record_path, role, keep_fd9, inherit_stdio):\n"
    "    read_fd, write_fd = os.pipe()\n"
    "    pass_fds = (read_fd, 9) if keep_fd9 else (read_fd,)\n"
    "    child = subprocess.Popen([sys.executable, '-c', holder_code, str(read_fd), str(record_path), role, generation, str(root_dir), root_anchor_text, str(cooperative_exit_local)], pass_fds=pass_fds, stdout=None if inherit_stdio else subprocess.DEVNULL, stderr=None if inherit_stdio else subprocess.DEVNULL, start_new_session=True)\n"
    "    os.close(read_fd)\n"
    "    stable = None\n"
    "    deadline = time.monotonic() + 2.0\n"
    "    while time.monotonic() < deadline:\n"
    "        try:\n"
    "            first = identity_for_pid(child.pid, role, generation)\n"
    "            second = identity_for_pid(child.pid, role, generation)\n"
    "            state = subprocess.check_output(['ps', '-o', 'stat=', '-p', str(child.pid)], text=True).strip()\n"
    "        except (OSError, RuntimeError, ValueError, subprocess.CalledProcessError):\n"
    "            first = second = None; state = ''\n"
    "        if first is not None and second is not None and identity_samples_match(first, second) and first['ppid'] == os.getpid() and state and not state.startswith('Z'):\n"
    "            stable = first\n"
    "            break\n"
    "        time.sleep(0.01)\n"
    "    if stable is None:\n"
    "        os.close(write_fd)\n"
    "        try:\n"
    "            child.wait(timeout=2.0)\n"
    "        except (OSError, subprocess.TimeoutExpired):\n"
    "            pass\n"
    "        return None\n"
    "    try:\n"
    "        write_identity(record_path, stable, root_dir)\n"
    "        if read_identity(record_path, role, generation, root_dir) != stable:\n"
    "            raise RuntimeError('published holder identity did not round-trip')\n"
    "        os.write(write_fd, b'G')\n"
    "    except (OSError, RuntimeError, ValueError):\n"
    "        os.close(write_fd)\n"
    "        try:\n"
    "            child.wait(timeout=2.0)\n"
    "        except (OSError, subprocess.TimeoutExpired):\n"
    "            pass\n"
    "        return None\n"
    "    os.close(write_fd)\n"
    "    return child\n"
    "lease_child=spawn_holder(lease_path_local, 'lease-only', True, False)\n"
    "stdio_child=spawn_holder(stdio_path_local, 'stdio-only', False, True)\n"
    "if lease_child is None or stdio_child is None:\n"
    "    sys.exit(125)\n"
    "signal.signal(signal.SIGTERM, signal.SIG_IGN)\n"
    "while not cooperative_exit_local.exists():\n"
    "    time.sleep(0.01)"
)
phase_live_pgid_escape_code = phase_direct_code.replace(
    f"saved_code={phase_saved_child_code!r}",
    f"saved_code={phase_saved_child_escape_code!r}",
)

phase_exec_release = root / "phase-exec.release"
phase_exec_transition_code = (
    f"import os, pathlib, sys, time\n"
    f"release=pathlib.Path({str(phase_exec_release)!r})\n"
    "while not release.exists():\n"
    "    time.sleep(0.01)\n"
    f"os.execv(sys.executable, [sys.executable, '-c', {phase_direct_code!r}, sys.argv[1]])\n"
)
phase_runtime_snippet_registry = {
    "phase_dynamic_import_template": phase_dynamic_import_template,
    "phase_generation_tools": phase_generation_tools,
    "phase_identity_tools": phase_identity_tools,
    "phase_holder_code": phase_holder_code,
    "phase_saved_child_code": phase_saved_child_code,
    "phase_saved_child_escape_code": phase_saved_child_escape_code,
    "phase_direct_code": phase_direct_code,
    "phase_live_pgid_escape_code": phase_live_pgid_escape_code,
    "phase_exec_transition_code": phase_exec_transition_code,
}
phase_dynamic_import_snippet_names = frozenset(
    {
        "phase_dynamic_import_template",
        "phase_generation_tools",
        "phase_identity_tools",
        "phase_holder_code",
        "phase_saved_child_escape_code",
        "phase_direct_code",
        "phase_live_pgid_escape_code",
    }
)

def reserve_phase_pgid_escape_identity(process_id, _initial):
    """Reserve the direct group before the saved actor performs its release."""
    global phase_escape_initial_observation
    identity = phase_ready_identity(process_id)
    saved = phase_read_identity_record(phase_saved_record, "saved-only")
    if identity is None or saved is None:
        raise AssertionError("PGID escape actor was not ready before reservation")
    if not phase_pgid_matches(saved["pgid"], identity["pgid"]):
        raise AssertionError("saved-only actor was not initially in the direct group")
    phase_escape_initial_observation = dict(saved)
    return identity

def reserve_phase_exec_identity(process_id, initial_identity):
    if initial_identity is None:
        raise AssertionError("exec transition did not expose an initial identity")
    phase_exec_release.write_text("go\n", encoding="utf-8")
    identity = phase_ready_identity(process_id)
    if identity is None:
        raise AssertionError("exec transition identity disappeared")
    return identity

def install_phase_signal_trace(killpg_error=None):
    global phase_trace_target_checker, phase_trace_pidfd_restore
    events = []
    original_kill = runner.os.kill
    original_killpg = runner.os.killpg
    original_saved_generation_matches = runner._saved_generation_matches
    original_pidfd_generation_matches = getattr(runner, "_pidfd_generation_matches", None)
    original_identity = runner._process_identity
    def target_entries():
        actors = phase_saved_actor_entries()
        if set(actors) == set(phase_actor_roles):
            entries = {
                int(actor["pid"]): (role, str(actor["start"]))
                for role, actor in actors.items()
            }
            saved_record = phase_read_identity_record(phase_saved_record, "saved-only")
            if saved_record is not None:
                entries[int(saved_record["pid"])] = ("saved-only", str(saved_record["start"]))
            return entries
        return {
            int(entry["pid"]): (entry["role"], str(entry["start"]))
            for entry in phase_cleanup_registry
            if entry.get("generation") == phase_generation
            and entry.get("role") in phase_actor_roles
            and entry.get("start")
        }
    def target_pids():
        return set(target_entries())
    def traced_kill(pid, signum):
        # kill(pid, 0) is an identity/liveness probe, not signal delivery.
        # It must bypass this tracer so _process_identity() cannot re-enter it.
        if signum == 0:
            return original_kill(pid, signum)
        actor = target_entries().get(pid)
        if actor is not None:
            role, _expected_start = actor
            try:
                current = runner._process_identity(pid)
                actual_start = current["start"] if current is not None else runner._process_field(pid, "lstart")
                actual_generation = current["generation"] if current is not None else ""
            except (runner.OwnerLeaseError, OSError, ValueError):
                actual_start = ""
                actual_generation = ""
            events.append(("pid", role, pid, actual_start, signum, actual_generation))
        return original_kill(pid, signum)
    def traced_killpg(pgid, signum):
        events.append(("pgid", pgid, signum, ""))
        if killpg_error is not None:
            raise killpg_error("fixture killpg failure")
        return original_killpg(pgid, signum)

    def pidfd_role(pid):
        return target_entries().get(int(pid), ("unknown", ""))[0]

    phase_trace_target_checker = target_pids
    runner.os.kill = traced_kill
    runner.os.killpg = traced_killpg
    pid_by_fd = {}
    fd_by_pid = {}
    sent_fds = set()
    generation_fds = set()
    if (
        sys.platform.startswith("linux")
        and hasattr(runner.os, "pidfd_open")
        and hasattr(runner.signal, "pidfd_send_signal")
    ):
        original_pidfd_open = runner.os.pidfd_open
        original_pidfd_send = runner.signal.pidfd_send_signal
        original_close = runner.os.close
        next_fd = [2_000_000]
        def traced_pidfd_open(pid, _flags):
            next_fd[0] += 1
            fd = next_fd[0]
            pid_by_fd[fd] = int(pid)
            fd_by_pid[int(pid)] = fd
            events.append(("pidfd-open", pidfd_role(pid), int(pid), fd))
            return next_fd[0]

        def traced_saved_generation_matches(pid, expected):
            result = original_saved_generation_matches(pid, expected)
            fd = fd_by_pid.get(int(pid))
            if fd is not None and fd not in sent_fds and fd not in generation_fds:
                current = original_identity(int(pid))
                actual_generation = "" if current is None else str(current.get("generation", ""))
                events.append(("pidfd-generation", pidfd_role(pid), int(pid), fd, actual_generation))
                generation_fds.add(int(fd))
            return result

        def traced_pidfd_generation_matches(pid, expected):
            if original_pidfd_generation_matches is None:
                raise runner.OwnerLeaseError("pidfd generation helper was unavailable")
            result = original_pidfd_generation_matches(pid, expected)
            fd = fd_by_pid.get(int(pid))
            if fd is not None and fd not in sent_fds and fd not in generation_fds:
                current = original_identity(int(pid))
                actual_generation = "" if current is None else str(current.get("generation", ""))
                events.append(("pidfd-generation", pidfd_role(pid), int(pid), fd, actual_generation))
                generation_fds.add(int(fd))
            return result

        def traced_pidfd_send(fd, signum):
            pid = pid_by_fd[int(fd)]
            current = original_identity(pid)
            actual_start = "" if current is None else str(current.get("start", ""))
            actual_generation = "" if current is None else str(current.get("generation", ""))
            if int(fd) not in generation_fds:
                events.append(("pidfd-generation", pidfd_role(pid), pid, int(fd), actual_generation))
                generation_fds.add(int(fd))
            events.append(("pidfd", pidfd_role(pid), pid, actual_start, signum, actual_generation, int(fd)))
            sent_fds.add(int(fd))
            # Keep pidfd delivery as its own trace event.  It must not be
            # folded into traced_kill, which represents raw PID delivery.
            return original_kill(pid, signum)
        def traced_close(fd):
            if int(fd) in pid_by_fd:
                if int(fd) not in sent_fds:
                    events[:] = [
                        event
                        for event in events
                        if not (
                            event[0] in ("pidfd-open", "pidfd-generation")
                            and int(event[3]) == int(fd)
                        )
                    ]
                pid = pid_by_fd.pop(int(fd), None)
                if pid is not None and fd_by_pid.get(pid) == int(fd):
                    fd_by_pid.pop(pid, None)
                sent_fds.discard(int(fd))
                generation_fds.discard(int(fd))
                return None
            return original_close(fd)
        runner.os.pidfd_open = traced_pidfd_open
        runner.signal.pidfd_send_signal = traced_pidfd_send
        runner.os.close = traced_close
        runner._saved_generation_matches = traced_saved_generation_matches
        runner._pidfd_generation_matches = traced_pidfd_generation_matches
        phase_trace_pidfd_restore = (
            original_pidfd_open,
            original_pidfd_send,
            original_close,
            original_saved_generation_matches,
            original_pidfd_generation_matches,
            original_identity,
        )
    return events, original_kill, original_killpg

def assert_phase_signal_trace_probe_fixture():
    """Exercise raw-PID tracing with hermetic Darwin/Linux facades only."""
    phase_global_names = (
        "phase_generation",
        "phase_authoritative_tuples",
        "phase_trace_target_checker",
        "phase_trace_pidfd_restore",
        "phase_cleanup_registry",
        "phase_actor_roles",
        "phase_saved_record",
    )
    phase_function_names = ("phase_saved_actor_entries", "phase_read_identity_record")
    runner_attribute_names = (
        "_process_identity",
        "_saved_generation_matches",
        "_pidfd_generation_matches",
    )
    runner_os_attribute_names = ("kill", "killpg", "close", "pidfd_open")
    runner_signal_attribute_names = ("pidfd_send_signal",)

    def attribute_snapshot(owner, names):
        return {
            name: (hasattr(owner, name), getattr(owner, name, None))
            for name in names
        }

    def assert_attribute_snapshot(owner, snapshot):
        for name, (present, value) in snapshot.items():
            assert hasattr(owner, name) == present, name
            if present:
                assert getattr(owner, name) is value, name

    def restore_attributes(owner, snapshot):
        for name, (present, value) in snapshot.items():
            if present:
                setattr(owner, name, value)
            elif hasattr(owner, name):
                delattr(owner, name)

    def state_snapshot():
        return {
            "runner_os": runner.os,
            "runner_signal": runner.signal,
            "runner_os_attributes": attribute_snapshot(runner.os, runner_os_attribute_names),
            "runner_signal_attributes": attribute_snapshot(runner.signal, runner_signal_attribute_names),
            "runner_attributes": attribute_snapshot(runner, runner_attribute_names),
            "phase_values": {name: globals()[name] for name in phase_global_names},
            "phase_functions": {name: globals()[name] for name in phase_function_names},
            "platform": sys.platform,
        }

    def restore_state(snapshot):
        runner.os = snapshot["runner_os"]
        runner.signal = snapshot["runner_signal"]
        restore_attributes(runner.os, snapshot["runner_os_attributes"])
        restore_attributes(runner.signal, snapshot["runner_signal_attributes"])
        restore_attributes(runner, snapshot["runner_attributes"])
        for name, value in snapshot["phase_values"].items():
            globals()[name] = value
        for name, value in snapshot["phase_functions"].items():
            globals()[name] = value
        sys.platform = snapshot["platform"]

    def assert_state_snapshot(snapshot):
        assert runner.os is snapshot["runner_os"]
        assert runner.signal is snapshot["runner_signal"]
        assert_attribute_snapshot(runner.os, snapshot["runner_os_attributes"])
        assert_attribute_snapshot(runner.signal, snapshot["runner_signal_attributes"])
        assert_attribute_snapshot(runner, snapshot["runner_attributes"])
        for name, value in snapshot["phase_values"].items():
            assert globals()[name] is value, name
        for name, value in snapshot["phase_functions"].items():
            assert globals()[name] is value, name
        assert sys.platform == snapshot["platform"]

    class TraceFacade:
        def __init__(self, attributes, fail_on=None):
            object.__setattr__(self, "_fail_on", None)
            for name, value in attributes.items():
                object.__setattr__(self, name, value)
            object.__setattr__(self, "_fail_on", fail_on)

        def __setattr__(self, name, value):
            if name == self._fail_on:
                raise RuntimeError(f"fixture facade rejected {name}")
            object.__setattr__(self, name, value)

    def run_mode(label, pidfd_supported, force_failure):
        snapshot = state_snapshot()
        target_pid = 7001
        non_target_pid = 7999
        term_signum = 15
        kill_signum = 9
        kill_calls = []
        lookup_calls = []
        record_calls = []
        lookup_forbidden = [True]
        target_identity = {"start": "mock-target-start", "generation": "linux:7001"}
        fake_actors = {
            role: {
                "pid": str(pid),
                "start": f"mock-{role}-start",
            }
            for role, pid in zip(phase_actor_roles, (target_pid, 7002, 7003))
        }

        def mock_original_kill(pid, signum):
            kill_calls.append(("kill", pid, signum))

        def mock_original_killpg(pgid, signum):
            kill_calls.append(("killpg", pgid, signum))

        def mock_original_close(fd):
            kill_calls.append(("close", fd))

        def mock_original_pidfd_open(pid, flags):
            kill_calls.append(("pidfd-open", pid, flags))
            return 9001

        def mock_original_pidfd_send_signal(fd, signum):
            kill_calls.append(("pidfd-send", fd, signum))

        def fake_saved_actor_entries():
            lookup_calls.append("actors")
            if lookup_forbidden[0]:
                raise AssertionError("actor lookup reached during probe")
            return {role: dict(actor) for role, actor in fake_actors.items()}

        def fake_read_identity_record(_path, _role):
            record_calls.append("identity-record")
            return None

        def identity_probe(pid):
            if pid != target_pid:
                return None
            # Model the production identity probe's internal kill(pid, 0).
            runner.os.kill(pid, 0)
            return dict(target_identity)

        def fake_saved_generation_matches(_pid, _expected):
            return True

        def fake_pidfd_generation_matches(_pid, _expected):
            return True

        preexisting_checker = lambda: {"preexisting-checker"}
        preexisting_restore = (
            mock_original_pidfd_open,
            mock_original_pidfd_send_signal,
            mock_original_close,
            fake_saved_generation_matches,
            fake_pidfd_generation_matches,
            identity_probe,
        )
        phase_generation = f"signal-trace-pure-{label}"
        phase_authoritative_tuples = {"sentinel": label}
        phase_trace_target_checker = preexisting_checker
        phase_trace_pidfd_restore = preexisting_restore
        phase_cleanup_registry = [label]
        globals()["phase_generation"] = phase_generation
        globals()["phase_authoritative_tuples"] = phase_authoritative_tuples
        globals()["phase_trace_target_checker"] = phase_trace_target_checker
        globals()["phase_trace_pidfd_restore"] = phase_trace_pidfd_restore
        globals()["phase_cleanup_registry"] = phase_cleanup_registry
        globals()["phase_saved_actor_entries"] = fake_saved_actor_entries
        globals()["phase_read_identity_record"] = fake_read_identity_record
        runner._process_identity = identity_probe
        runner._saved_generation_matches = fake_saved_generation_matches
        if pidfd_supported:
            runner._pidfd_generation_matches = fake_pidfd_generation_matches
        os_attributes = {
            "kill": mock_original_kill,
            "killpg": mock_original_killpg,
            "close": mock_original_close,
        }
        signal_attributes = {}
        if pidfd_supported:
            os_attributes["pidfd_open"] = mock_original_pidfd_open
            signal_attributes["pidfd_send_signal"] = mock_original_pidfd_send_signal
        fail_on = None
        if force_failure:
            fail_on = "close" if pidfd_supported else "killpg"
        runner.os = TraceFacade(os_attributes, fail_on=fail_on)
        runner.signal = TraceFacade(signal_attributes)
        sys.platform = "linux" if pidfd_supported else "darwin"
        trace_installed = False
        install_error = None
        try:
            try:
                events, _original_kill, _original_killpg = install_phase_signal_trace()
                trace_installed = True
            except RuntimeError as error:
                install_error = error
                if not force_failure:
                    raise
            if force_failure:
                assert install_error is not None
                assert not trace_installed
            else:
                assert install_error is None
                probe_pid = object()
                runner.os.kill(probe_pid, 0)
                assert lookup_calls == []
                assert record_calls == []
                assert events == []
                assert kill_calls == [("kill", probe_pid, 0)]

                lookup_forbidden[0] = False
                kill_calls.clear()
                runner.os.kill(target_pid, term_signum)
                assert events == [
                    (
                        "pid",
                        "direct-managed",
                        target_pid,
                        target_identity["start"],
                        term_signum,
                        target_identity["generation"],
                    )
                ]
                assert kill_calls.count(("kill", target_pid, 0)) == 1
                assert kill_calls.count(("kill", target_pid, term_signum)) == 1

                events.clear()
                kill_calls.clear()
                runner.os.kill(non_target_pid, term_signum)
                assert events == []
                assert kill_calls == [("kill", non_target_pid, term_signum)]

                if pidfd_supported:
                    def assert_abandoned_pidfd_is_clean(include_generation):
                        events.clear()
                        kill_calls.clear()
                        abandoned_fd = runner.os.pidfd_open(target_pid, 0)
                        if include_generation:
                            assert runner._pidfd_generation_matches(
                                target_pid, target_identity["generation"]
                            )
                        runner.os.close(abandoned_fd)
                        assert events == []
                        assert kill_calls == (
                            [("kill", target_pid, 0)] if include_generation else []
                        )

                    # An emergency ledger duplicate can open a pidfd and
                    # inspect it, then return without sending.  Neither
                    # incomplete chain may survive in the final trace.
                    assert_abandoned_pidfd_is_clean(False)
                    assert_abandoned_pidfd_is_clean(True)

                    # Emergency direct cleanup has no generation helper
                    # callback for the tracer to observe.  The test-only
                    # sender hook must insert exactly one check immediately
                    # before the send, using the same observed generation.
                    events.clear()
                    kill_calls.clear()
                    direct_fd = runner.os.pidfd_open(target_pid, 0)
                    runner.signal.pidfd_send_signal(direct_fd, term_signum)
                    assert events == [
                        ("pidfd-open", "direct-managed", target_pid, direct_fd),
                        (
                            "pidfd-generation",
                            "direct-managed",
                            target_pid,
                            direct_fd,
                            target_identity["generation"],
                        ),
                        (
                            "pidfd",
                            "direct-managed",
                            target_pid,
                            target_identity["start"],
                            term_signum,
                            target_identity["generation"],
                            direct_fd,
                        ),
                    ]
                    assert events.count(events[1]) == 1
                    runner.os.close(direct_fd)

                    # A pre-existing saved/lease generation check must not
                    # receive a second synthetic check from the sender hook.
                    events.clear()
                    kill_calls.clear()
                    direct_fd = runner.os.pidfd_open(target_pid, 0)
                    assert runner._pidfd_generation_matches(
                        target_pid, target_identity["generation"]
                    )
                    runner.signal.pidfd_send_signal(direct_fd, term_signum)
                    assert [
                        event for event in events if event[0] == "pidfd-generation"
                    ] == [
                        (
                            "pidfd-generation",
                            "direct-managed",
                            target_pid,
                            direct_fd,
                            target_identity["generation"],
                        )
                    ]
                    runner.os.close(direct_fd)
        finally:
            if trace_installed and pidfd_supported:
                restore_phase_signal_trace()
            restore_state(snapshot)
        assert_state_snapshot(snapshot)

    for label, pidfd_supported, force_failure in (
        ("darwin-success", False, False),
        ("linux-success", True, False),
        ("darwin-install-failure", False, True),
        ("linux-install-failure", True, True),
    ):
        run_mode(label, pidfd_supported, force_failure)

def restore_phase_signal_trace():
    global phase_trace_pidfd_restore
    if phase_trace_pidfd_restore is None:
        return
    (
        original_pidfd_open,
        original_pidfd_send,
        original_close,
        original_saved_generation_matches,
        original_pidfd_generation_matches,
        original_identity,
    ) = phase_trace_pidfd_restore
    runner.os.pidfd_open = original_pidfd_open
    runner.signal.pidfd_send_signal = original_pidfd_send
    runner.os.close = original_close
    runner._saved_generation_matches = original_saved_generation_matches
    if original_pidfd_generation_matches is not None:
        runner._pidfd_generation_matches = original_pidfd_generation_matches
    runner._process_identity = original_identity
    phase_trace_pidfd_restore = None

assert_phase_signal_trace_probe_fixture()

def phase_case_with_trace(label, code, expected_status, reserve, killpg_error=None,
                          scan_error=False, transient_term_scan=False,
                          getpgid_error=None, expected_wait_count=1,
                          expected_completed=True, expected_result=True,
                          expected_empty_ledgers=None,
                          expected_invocation_count=1,
                          expected_emergency_invocations=0,
                          release_after_group_observation=False):
    original_target_checker = phase_trace_target_checker
    events, original_kill, original_killpg = install_phase_signal_trace(killpg_error)
    original_getpgid = runner.os.getpgid
    if getpgid_error is not None:
        def failing_getpgid(process_id):
            if phase_ready_complete and process_id == phase_actor_values()[0]:
                raise getpgid_error("fixture getpgid failure")
            return original_getpgid(process_id)
        runner.os.getpgid = failing_getpgid
    def restore_trace():
        global phase_trace_target_checker
        runner.os.getpgid = original_getpgid
        runner.os.kill = original_kill
        runner.os.killpg = original_killpg
        phase_trace_target_checker = original_target_checker
        restore_phase_signal_trace()
    try:
        status = phase_case_run(
            label,
            code,
            expected_status,
            reserve,
            scan_error=scan_error,
            transient_term_scan=transient_term_scan,
            expected_wait_count=expected_wait_count,
            expected_completed=expected_completed,
            expected_result=expected_result,
            expected_empty_ledgers=expected_empty_ledgers,
            phase_case_override=True,
            expected_invocation_count=expected_invocation_count,
            expected_emergency_invocations=expected_emergency_invocations,
            release_after_group_observation=release_after_group_observation,
            before_cleanup=restore_trace,
        )
    finally:
        restore_trace()
    return status, events

def run_live_pid_reuse_focus():
    """Use a live child while simulating a different PID generation."""
    child = phase_original_popen(
        [sys.executable, "-c", "import time; time.sleep(30)"],
        start_new_session=True,
    )
    saved = None
    original_identity = runner._process_identity
    original_kill = runner.os.kill
    events = []
    try:
        saved = runner._process_identity(child.pid)
        assert saved is not None
        def reused_identity(pid):
            current = original_identity(pid)
            if int(pid) == child.pid and current is not None:
                generation_parts = str(saved["generation"]).split(":")
                if saved["generation"].startswith("linux:"):
                    replacement_generation = f"linux:{int(generation_parts[1]) + 1}"
                elif saved["generation"].startswith("darwin:"):
                    replacement_generation = (
                        f"darwin:{int(generation_parts[1]) + 1}:{generation_parts[2]}"
                    )
                else:
                    raise AssertionError("saved generation token was not platform precise")
                return {**current, "generation": replacement_generation}
            return current

        def traced_kill(pid, signum):
            events.append((int(pid), signum))
            return original_kill(pid, signum)

        runner._process_identity = reused_identity
        runner.os.kill = traced_kill
        coordinator = runner._CleanupCoordinator()
        try:
            result = runner._signal_saved_process(
                saved,
                runner.signal.SIGTERM,
                coordinator.phase_direct_ledger(runner.signal.SIGTERM),
            )
        except runner.OwnerLeaseError:
            result = None
        assert result is None or result is False
        assert events == []
        assert child.poll() is None
    finally:
        runner._process_identity = original_identity
        runner.os.kill = original_kill
        if child.poll() is None:
            child.kill()
        child.wait(timeout=2)
    assert child.returncode is not None

def run_live_pgid_escape_focus():
    """A saved in-group actor releases itself to a new session before fallback."""
    individual_signal_supported = phase_individual_signal_capable()
    if not individual_signal_supported:
        # Darwin has no stable per-PID kernel handle in this contract.  The
        # production path must fail closed (no unsafe individual signal); the
        # actors leave through the fixture-only cooperative gate in
        # phase_case_run's finally block.
        status, events = phase_case_with_trace(
            "live-pgid-escape-darwin-fail-closed",
            phase_live_pgid_escape_code,
            125,
            reserve_phase_pgid_escape_identity,
            killpg_error=OSError,
            expected_wait_count=0,
            expected_result=False,
            expected_empty_ledgers=False,
            expected_invocation_count=2,
            expected_emergency_invocations=1,
            release_after_group_observation=True,
        )
        assert status == 125
        assert phase_cooperative_exit.exists()
        assert coordinators[-1].failure and not coordinators[-1].result
        for phase_signum in (runner.signal.SIGTERM, runner.signal.SIGKILL):
            assert_phase_individual_signal_outcome(
                events,
                phase_signum,
                coordinators[-1],
                phase_actor_roles + ("saved-only",),
                direct_roles=("direct-managed",),
                process_roles=("lease-only", "stdio-only", "saved-only"),
            )
        phase_cooperative_exit.unlink()
        return
    status, events = phase_case_with_trace(
        "live-pgid-escape",
        phase_live_pgid_escape_code,
        124,
        reserve_phase_pgid_escape_identity,
        killpg_error=OSError,
        expected_empty_ledgers=False,
        release_after_group_observation=True,
    )
    assert status == 124
    actors = phase_signal_actor_entries()
    assert phase_escape_initial_observation is not None
    assert phase_pgid_matches(
        phase_escape_initial_observation["pgid"],
        actors["direct-managed"]["pgid"],
    )
    initial_record = phase_read_identity_record(phase_escape_initial_record, "saved-only")
    assert initial_record is not None
    assert initial_record["pid"] == phase_escape_initial_observation["pid"]
    assert initial_record["start"] == phase_escape_initial_observation["start"]
    assert phase_identity_record_matches_command(
        initial_record,
        phase_escape_initial_observation["command"],
    )
    moved = phase_read_identity_record(phase_escape_moved_record, "saved-only")
    assert moved is not None
    assert moved["pid"] == phase_escape_initial_observation["pid"]
    assert moved["start"] == phase_escape_initial_observation["start"]
    assert moved["pgid"] != phase_escape_initial_observation["pgid"]
    assert phase_identity_record_matches_command(
        moved,
        phase_escape_initial_observation["command"],
    )
    assert phase_escape_release.exists()
    assert phase_release_observed
    for phase_signum in (runner.signal.SIGTERM, runner.signal.SIGKILL):
        assert_phase_individual_signal_outcome(
            events,
            phase_signum,
            coordinators[-1],
            phase_actor_roles + ("saved-only",),
            direct_roles=("direct-managed",),
            process_roles=("lease-only", "stdio-only", "saved-only"),
        )
    assert_phase_group_failure(
        events,
        coordinators[-1],
        int(actors["direct-managed"]["pgid"]),
        True,
        include_saved=True,
    )

run_live_pid_reuse_focus()

def phase_individual_signal_capable():
    """Return the exact production capability for individual live signals."""
    return bool(
        sys.platform.startswith("linux")
        and hasattr(runner.os, "pidfd_open")
        and hasattr(runner.signal, "pidfd_send_signal")
    )

def phase_group_scan_success_expectations(individual_signal_capable):
    if type(individual_signal_capable) is not bool:
        raise AssertionError("phase group-scan capability must be a bool")
    return (1, True) if individual_signal_capable else (0, False)

def assert_phase_group_scan_success_expectation_fixture():
    """Exercise both platform outcomes without process, signal, or file access."""
    assert phase_group_scan_success_expectations(True) == (1, True)
    assert phase_group_scan_success_expectations(False) == (0, False)
    for invalid in (None, 0, 1, "linux", object()):
        try:
            phase_group_scan_success_expectations(invalid)
        except AssertionError:
            pass
        else:
            raise AssertionError("invalid group-scan capability was accepted")

assert_phase_group_scan_success_expectation_fixture()

def normal_killpg_lifecycle_expectations(individual_signal_capable):
    if type(individual_signal_capable) is not bool:
        raise AssertionError("normal killpg capability must be a bool")
    return (124, 1, True, 1, 0) if individual_signal_capable else (125, 0, False, 2, 1)

def assert_normal_killpg_lifecycle_expectation_fixture():
    """Exercise both normal killpg lifecycle outcomes without side effects."""
    assert normal_killpg_lifecycle_expectations(True) == (124, 1, True, 1, 0)
    assert normal_killpg_lifecycle_expectations(False) == (125, 0, False, 2, 1)
    for invalid in (None, 0, 1, "linux", object()):
        try:
            normal_killpg_lifecycle_expectations(invalid)
        except AssertionError:
            pass
        else:
            raise AssertionError("invalid normal killpg capability was accepted")

assert_normal_killpg_lifecycle_expectation_fixture()

def assert_phase_individual_signal_matrix(
    events,
    signum,
    actors,
    direct_ledger,
    process_ledger,
    expected_roles,
    expected_direct_roles,
    expected_process_roles,
    pidfd_capable,
    trace_signums=None,
):
    """Pure platform matrix for the complete individual-signal trace."""
    expected_roles = tuple(expected_roles)
    expected_direct_roles = tuple(expected_direct_roles)
    expected_process_roles = tuple(expected_process_roles)
    if trace_signums is None:
        trace_signums = (signum,)
    trace_signums = tuple(trace_signums)
    assert signum in trace_signums
    assert not set(expected_direct_roles).intersection(expected_process_roles)
    assert set(expected_direct_roles).union(expected_process_roles) == set(expected_roles)
    expected_events = {
        (role, int(actors[role]["pid"]), str(actors[role]["start"]))
        for role in expected_roles
    }
    expected_generations = {
        (role, int(actors[role]["pid"]), str(actors[role]["process_generation"]))
        for role in expected_roles
    }
    individual_event_kinds = {"pid", "pidfd", "pidfd-open", "pidfd-generation"}
    trace_events = []
    for event_index, event in enumerate(events):
        assert isinstance(event, (tuple, list)) and event, event
        kind = event[0]
        if kind == "pid":
            assert len(event) == 6, event
            # Raw PID delivery is never an acceptable individual capability,
            # even if it belongs to another signal phase.
            raise AssertionError(("raw-pid-individual-signal", event))
        if kind == "pidfd-open":
            assert len(event) == 4, event
            trace_events.append((event_index, event))
        elif kind == "pidfd-generation":
            assert len(event) == 5, event
            trace_events.append((event_index, event))
        elif kind == "pidfd":
            assert len(event) == 7, event
            assert event[4] in trace_signums, (event, trace_signums)
            trace_events.append((event_index, event))
        elif kind in individual_event_kinds:
            raise AssertionError(("malformed-individual-event", event))

    actual_direct_ledger = set(direct_ledger)
    actual_process_ledger = set(process_ledger)
    expected_direct_ledger = {
        (int(actors[role]["pid"]), str(actors[role]["process_generation"]))
        for role in expected_direct_roles
    }
    expected_process_ledger = {
        (int(actors[role]["pid"]), str(actors[role]["process_generation"]))
        for role in expected_process_roles
    }
    if not pidfd_capable:
        assert not [event for event in events if event[0] in individual_event_kinds], events
        assert actual_direct_ledger == set(), actual_direct_ledger
        assert actual_process_ledger == set(), actual_process_ledger
        return

    trace_sends = [
        (event_index, event)
        for event_index, event in trace_events
        if event[0] == "pidfd"
    ]
    assert trace_sends, (signum, events)
    assert len({int(event[6]) for _index, event in trace_sends}) == len(trace_sends), events
    assert all(event[1] in expected_roles for _index, event in trace_sends), events
    for trace_signum in trace_signums:
        signum_events = [
            event
            for _event_index, event in trace_sends
            if event[4] == trace_signum
        ]
        actual = {
            (event[1], int(event[2]), str(event[3])) for event in signum_events
        }
        actual_generations = {
            (event[1], int(event[2]), str(event[5])) for event in signum_events
        }
        assert len(signum_events) == len(expected_events), (trace_signum, events)
        assert actual == expected_events, (trace_signum, events)
        assert actual_generations == expected_generations, (trace_signum, events)
        assert all(signum_events.count(event) == 1 for event in signum_events), (
            trace_signum,
            events,
        )

    sends_by_fd = {}
    opens_by_fd = {}
    checks_by_fd = {}
    for event_index, event in trace_events:
        if event[0] == "pidfd-open":
            fd = int(event[3])
            assert event[1] in expected_roles, ("unknown-open-role", event)
            opens_by_fd.setdefault(fd, []).append((event_index, event))
        elif event[0] == "pidfd-generation":
            fd = int(event[3])
            assert event[1] in expected_roles, ("unknown-generation-role", event)
            checks_by_fd.setdefault(fd, []).append((event_index, event))
        else:
            fd = int(event[6])
            assert event[1] in expected_roles, ("unknown-send-role", event)
            sends_by_fd.setdefault(fd, []).append((event_index, event))
    assert all(len(items) == 1 for items in sends_by_fd.values()), ("duplicate-send", events)
    assert set(opens_by_fd) == set(sends_by_fd), ("orphan-open", events)
    assert set(checks_by_fd) == set(sends_by_fd), ("orphan-generation", events)
    for fd, sends in sends_by_fd.items():
        assert len(opens_by_fd.get(fd, ())) == 1, ("duplicate-open", fd, events)
        assert len(checks_by_fd.get(fd, ())) == 1, ("duplicate-generation", fd, events)
        send_index, send = sends[0]
        open_index, opened = opens_by_fd[fd][0]
        check_index, checked = checks_by_fd[fd][0]
        assert opened[1] == send[1] and int(opened[2]) == int(send[2]), (fd, events)
        assert checked[1] == send[1] and int(checked[2]) == int(send[2]), (fd, events)
        assert str(checked[4]) == str(send[5]), (fd, events)
        assert open_index < check_index < send_index, (fd, events)
    assert actual_direct_ledger == expected_direct_ledger, (
        signum, actual_direct_ledger, expected_direct_ledger
    )
    assert actual_process_ledger == expected_process_ledger, (
        signum, actual_process_ledger, expected_process_ledger
    )

def assert_phase_actor_signals(
    events,
    signum,
    roles,
    coordinator,
    direct_roles,
    process_roles,
):
    """Linux-only strict implementation behind the platform helper."""
    assert phase_individual_signal_capable()
    roles = tuple(roles or phase_actor_roles)
    actors = phase_signal_actor_entries()
    assert_phase_individual_signal_matrix(
        events,
        signum,
        actors,
        coordinator.phase_direct_ledger(signum),
        coordinator.phase_process_ledger(signum),
        roles,
        direct_roles,
        process_roles,
        True,
        trace_signums=(runner.signal.SIGTERM, runner.signal.SIGKILL),
    )

def assert_phase_individual_signal_outcome(
    events,
    signum,
    coordinator,
    roles,
    direct_roles=(),
    process_roles=(),
):
    """Assert Linux exact pidfd delivery or Darwin fail-closed emptiness."""
    roles = tuple(roles)
    direct_roles = tuple(direct_roles)
    process_roles = tuple(process_roles)
    actors = phase_signal_actor_entries()
    capability = phase_individual_signal_capable()
    if capability:
        assert_phase_actor_signals(
            events,
            signum,
            roles,
            coordinator,
            direct_roles,
            process_roles,
        )
        return
    assert_phase_individual_signal_matrix(
        events,
        signum,
        actors,
        coordinator.phase_direct_ledger(signum),
        coordinator.phase_process_ledger(signum),
        roles,
        direct_roles,
        process_roles,
        False,
    )

def assert_phase_group_failure(events, coordinator, expected_pgid, group_event_expected, include_saved=False):
    for signum in (runner.signal.SIGTERM, runner.signal.SIGKILL):
        group_events = [
            event for event in events
            if event[0] == "pgid" and event[1] == expected_pgid and event[2] == signum
        ]
        assert len(group_events) == (1 if group_event_expected else 0), (signum, events)
        assert coordinator.group_unverified.get(signum, set()) == {expected_pgid}
        assert not coordinator.group_covered.get(signum, set())
        expected_roles = phase_actor_roles + (("saved-only",) if include_saved else ())
        expected_process_roles = ("lease-only", "stdio-only") + (("saved-only",) if include_saved else ())
        assert_phase_individual_signal_outcome(
            events,
            signum,
            coordinator,
            expected_roles,
            direct_roles=("direct-managed",),
            process_roles=expected_process_roles,
        )

def assert_phase_individual_signal_matrix_fixture():
    """Exercise platform outcomes without process, signal, or file access."""
    actors = {
        "direct-managed": {
            "pid": 101,
            "start": "direct-start",
            "process_generation": "linux:101",
        },
        "lease-only": {
            "pid": 102,
            "start": "lease-start",
            "process_generation": "linux:102",
        },
        "stdio-only": {
            "pid": 103,
            "start": "stdio-start",
            "process_generation": "linux:103",
        },
        "saved-only": {
            "pid": 104,
            "start": "saved-start",
            "process_generation": "linux:104",
        },
    }
    roles = ("direct-managed", "lease-only", "stdio-only")
    direct_roles = ("direct-managed",)
    process_roles = ("lease-only", "stdio-only")
    signum = 15
    linux_events = []
    for index, role in enumerate(roles, start=1):
        actor = actors[role]
        fd = 700 + index
        linux_events.extend(
            (
                ("pidfd-open", role, actor["pid"], fd),
                ("pidfd-generation", role, actor["pid"], fd, actor["process_generation"]),
                ("pidfd", role, actor["pid"], actor["start"], signum, actor["process_generation"], fd),
            )
        )
    linux_direct = {(101, "linux:101")}
    linux_process = {(102, "linux:102"), (103, "linux:103")}
    assert_phase_individual_signal_matrix(
        linux_events,
        signum,
        actors,
        linux_direct,
        linux_process,
        roles,
        direct_roles,
        process_roles,
        True,
    )

    assert_phase_individual_signal_matrix(
        [], signum, actors, set(), set(), roles, direct_roles, process_roles, False
    )

    def reject(
        mutated_events,
        direct=linux_direct,
        process=linux_process,
        capable=True,
        trace_signums=None,
        check_signum=None,
        expected_direct_roles=direct_roles,
        expected_process_roles=process_roles,
    ):
        matrix_signum = signum if check_signum is None else check_signum
        if trace_signums is None:
            trace_signums = (matrix_signum,)
        try:
            assert_phase_individual_signal_matrix(
                mutated_events,
                matrix_signum,
                actors,
                direct,
                process,
                roles,
                expected_direct_roles,
                expected_process_roles,
                capable,
                trace_signums=trace_signums,
            )
        except AssertionError:
            return
        raise AssertionError("synthetic matrix accepted an invalid outcome")

    for darwin_signum in (signum, 9):
        assert_phase_individual_signal_matrix(
            [],
            darwin_signum,
            actors,
            set(),
            set(),
            roles,
            direct_roles,
            process_roles,
            False,
        )
        reject(
            [],
            direct={(101, "linux:101")},
            process=set(),
            capable=False,
            check_signum=darwin_signum,
        )
        reject(
            [],
            direct=set(),
            process={(102, "linux:102")},
            capable=False,
            check_signum=darwin_signum,
        )
        reject(
            [
                ("pidfd-open", "direct-managed", 101, 999),
                ("pidfd-generation", "direct-managed", 101, 999, "linux:101"),
                ("pidfd", "direct-managed", 101, "direct-start", darwin_signum, "linux:101", 999),
            ],
            direct=set(),
            process=set(),
            capable=False,
            check_signum=darwin_signum,
        )
    reject(
        linux_events,
        direct=linux_direct,
        process={(102, "linux:102")},
        expected_process_roles=("lease-only",),
    )
    reject(linux_events[:-1])
    reject(linux_events + [linux_events[-1]])
    reject(
        linux_events[:2]
        + [
            (
                "pidfd",
                "direct-managed",
                actors["direct-managed"]["pid"],
                actors["direct-managed"]["start"],
                signum,
                "linux:999",
                701,
            )
        ]
        + linux_events[3:]
    )
    reject(
        linux_events[:2]
        + [
            (
                "pidfd",
                "direct-managed",
                actors["direct-managed"]["pid"],
                actors["direct-managed"]["start"],
                signum,
                actors["direct-managed"]["process_generation"],
                799,
            )
        ]
        + linux_events[3:]
    )
    reject(
        [
            ("pid", "direct-managed", 101, "direct-start", signum, "linux:101")
        ] + linux_events[3:]
    )
    reject(linux_events, direct=set(), process=linux_process)
    reject(
        [("pidfd", "direct-managed", 101, "direct-start", signum, "linux:101", 701)],
        direct=set(),
        process=set(),
    )
    reject(
        [
            ("pid", "direct-managed", 101, "direct-start", signum, "linux:101")
        ],
        direct=set(),
        process=set(),
        capable=False,
    )
    reject(
        linux_events + [("pidfd-open", "direct-managed", 101, 999)],
    )
    reject(
        linux_events + [("pidfd-generation", "direct-managed", 101, 998, "linux:101")],
    )
    reject(
        [linux_events[0], linux_events[0]] + linux_events[1:],
    )
    reject(
        linux_events[:2] + [linux_events[1]] + linux_events[2:],
    )
    reject(
        linux_events + [("pidfd-open", "unknown", 999, 999)],
    )
    reject(
        linux_events[:2]
        + [("pidfd", "unknown", 999, "unknown-start", signum, "linux:999", 999)]
        + linux_events[3:],
    )
    reject(
        [
            ("pidfd-open", "direct-managed", 101, 999),
            ("pidfd-generation", "direct-managed", 101, 999, "linux:101"),
        ],
        direct=set(),
        process=set(),
    )
    reject(
        [
            ("pidfd-open", "direct-managed", 101, 999),
            ("pidfd-generation", "direct-managed", 101, 999, "linux:101"),
            ("pidfd", "direct-managed", 101, "direct-start", signum, "linux:101", 999),
        ],
        direct=set(),
        process=set(),
        capable=False,
    )

    linux_kill_events = []
    for index, role in enumerate(roles, start=11):
        actor = actors[role]
        fd = 700 + index
        linux_kill_events.extend(
            (
                ("pidfd-open", role, actor["pid"], fd),
                ("pidfd-generation", role, actor["pid"], fd, actor["process_generation"]),
                ("pidfd", role, actor["pid"], actor["start"], 9, actor["process_generation"], fd),
            )
        )
    assert_phase_individual_signal_matrix(
        linux_events + linux_kill_events,
        signum,
        actors,
        linux_direct,
        linux_process,
        roles,
        direct_roles,
        process_roles,
        True,
        trace_signums=(signum, 9),
    )

assert_phase_individual_signal_matrix_fixture()

run_live_pgid_escape_focus()

phase_group_scan_success_capability = phase_individual_signal_capable()
(
    phase_group_scan_success_expected_wait_count,
    phase_group_scan_success_expected_result,
) = phase_group_scan_success_expectations(phase_group_scan_success_capability)
phase_status, phase_events = phase_case_with_trace(
    "phase-group-scan-failure",
    phase_direct_code,
    125,
    reserve_phase_when_ready,
    scan_error=True,
    expected_wait_count=0,
    expected_result=False,
    expected_empty_ledgers=False,
    expected_emergency_invocations=1,
)
assert not [event for event in phase_events if event[0] == "pgid"]
assert_phase_group_failure(
    phase_events,
    coordinators[-1],
    int(phase_saved_actor_entries()["direct-managed"]["pgid"]),
    False,
)

phase_status, phase_events = phase_case_with_trace(
    "phase-group-scan-success", phase_direct_code, 125, reserve_phase_when_ready,
    expected_wait_count=phase_group_scan_success_expected_wait_count,
    expected_result=phase_group_scan_success_expected_result,
    expected_empty_ledgers=False,
    expected_emergency_invocations=1,
)
for phase_signum in (runner.signal.SIGTERM, runner.signal.SIGKILL):
    assert len([event for event in phase_events if event[0] == "pgid" and event[2] == phase_signum]) == 1
    actors = phase_signal_actor_entries()
    direct_actor = (
        "direct-managed",
        int(actors["direct-managed"]["pid"]),
        str(actors["direct-managed"]["start"]),
    )
    saved_actor = (
        "saved-only",
        int(actors["saved-only"]["pid"]),
        str(actors["saved-only"]["start"]),
    )
    assert_phase_individual_signal_outcome(
        phase_events,
        phase_signum,
        coordinators[-1],
        ("lease-only", "stdio-only"),
        process_roles=("lease-only", "stdio-only"),
    )
    assert coordinators[-1].group_covered.get(phase_signum) == {
        (direct_actor[1], str(actors["direct-managed"]["process_generation"])),
        (saved_actor[1], str(actors["saved-only"]["process_generation"])),
    }, (phase_signum, phase_events)

(
    normal_killpg_expected_status,
    normal_killpg_expected_wait_count,
    normal_killpg_expected_result,
    normal_killpg_expected_invocation_count,
    normal_killpg_expected_emergency_invocations,
) = normal_killpg_lifecycle_expectations(phase_group_scan_success_capability)
for error_type, label in ((PermissionError, "permission"), (OSError, "oserror")):
    phase_status, phase_events = phase_case_with_trace(
        f"normal-killpg-{label}",
        phase_direct_code,
        normal_killpg_expected_status,
        reserve_phase_identity,
        killpg_error=error_type,
        expected_wait_count=normal_killpg_expected_wait_count,
        expected_result=normal_killpg_expected_result,
        expected_empty_ledgers=False,
        expected_invocation_count=normal_killpg_expected_invocation_count,
        expected_emergency_invocations=normal_killpg_expected_emergency_invocations,
    )
    assert_phase_group_failure(
        phase_events,
        coordinators[-1],
        int(phase_saved_actor_entries()["direct-managed"]["pgid"]),
        True,
        include_saved=True,
    )

phase_status, phase_events = phase_case_with_trace(
    "normal-exec-transition-group-failure",
    phase_exec_transition_code,
    125,
    reserve_phase_exec_identity,
    scan_error=True,
    expected_wait_count=0,
    expected_result=False,
    expected_empty_ledgers=False,
    expected_invocation_count=2,
    expected_emergency_invocations=1,
)
assert phase_exec_release.exists()
assert coordinators[-1].failure
assert not coordinators[-1].result
assert coordinators[-1].last_cleanup_result is None
assert_phase_group_failure(
    phase_events,
    coordinators[-1],
    int(phase_saved_actor_entries()["direct-managed"]["pgid"]),
    False,
    include_saved=False,
)

for error_type, label in ((PermissionError, "permission"), (OSError, "oserror")):
    phase_status, phase_events = phase_case_with_trace(
        f"emergency-getpgid-{label}",
        phase_direct_code,
        125,
        reserve_phase_when_ready,
        getpgid_error=error_type,
        expected_wait_count=0,
        expected_result=False,
        expected_empty_ledgers=False,
        expected_emergency_invocations=1,
    )
    assert_phase_group_failure(
        phase_events,
        coordinators[-1],
        int(phase_saved_actor_entries()["direct-managed"]["pid"]),
        False,
    )

failure_original_target_checker = phase_trace_target_checker
failure_events, failure_original_kill, failure_original_killpg = install_phase_signal_trace()
original_owned_pgid_scan = runner._owned_pgid_has_live_members
def persistent_final_scan_failure(_group):
    raise runner.OwnerLeaseError("fixture persistent final scan failure")
for ready_path in (phase_direct_pid, phase_lease_pid, phase_stdio_pid, phase_saved_record, phase_ready_ack, phase_cooperative_exit):
    try:
        ready_path.unlink()
    except FileNotFoundError:
        pass
phase_ready_log_path = root / "persistent-final-scan-failure.log"
phase_ready_complete = False
phase_generation = f"persistent-final-scan-failure-{secrets.token_hex(8)}"
phase_authoritative_tuples = {}
phase_spawn_intent = {"generation": phase_generation, "roles": phase_spawn_roles}
runner._reserve_process_identity = reserve_persistent_final_scan
runner._process_group_members = original_group_members
runner._owned_pgid_has_live_members = persistent_final_scan_failure
previous_popen = runner.subprocess.Popen
runner.subprocess.Popen = phase_capture_popen
failure_cleanup_error = None
try:
    failure_status = runner.main([
        "run", "--timeout-seconds", "2", "--term-grace-seconds", "0.1",
        "--log", str(root / "persistent-final-scan-failure.log"), "--",
        sys.executable, "-c", phase_direct_code, phase_generation,
    ])
finally:
    runner._reserve_process_identity = original_reserve
    runner._process_group_members = original_group_members
    runner._owned_pgid_has_live_members = original_owned_pgid_scan
    runner.subprocess.Popen = previous_popen
    runner.os.kill = failure_original_kill
    runner.os.killpg = failure_original_killpg
    phase_trace_target_checker = failure_original_target_checker
    restore_phase_signal_trace()
    try:
        cleanup_phase_registry()
    except Exception as error:
        failure_cleanup_error = error
failure_coordinator = coordinators[-1]
assert failure_cleanup_error is None, failure_cleanup_error
failure_saved_actors = persistent_authoritative_snapshot
assert set(failure_saved_actors) == set(phase_spawn_roles)
failure_observation = {
    "label": "persistent-final-scan-failure",
    "status": failure_status,
    "coordinator": {
        "completed": failure_coordinator.completed,
        "result": failure_coordinator.result,
        "failure": failure_coordinator.failure,
        "wait_count": failure_coordinator.wait_count,
        "wait_completed": failure_coordinator.wait_completed,
        "invocation_count": failure_coordinator.invocation_count,
        "emergency_invocations": failure_coordinator.emergency_invocations,
        "term_group_ledger": sorted(failure_coordinator.term_group_ledger),
        "kill_group_ledger": sorted(failure_coordinator.kill_group_ledger),
        "term_direct_ledger": sorted(failure_coordinator.term_direct_ledger),
        "kill_direct_ledger": sorted(failure_coordinator.kill_direct_ledger),
        "term_process_ledger": sorted(failure_coordinator.term_process_ledger),
        "kill_process_ledger": sorted(failure_coordinator.kill_process_ledger),
        "group_covered": {
            str(signum): sorted(pairs)
            for signum, pairs in failure_coordinator.group_covered.items()
        },
        "group_unverified": {
            str(signum): sorted(groups)
            for signum, groups in failure_coordinator.group_unverified.items()
        },
    },
    "log": str(root / "persistent-final-scan-failure.log"),
}
(root / "persistent-final-scan-failure.observation.json").write_text(
    json.dumps(failure_observation, sort_keys=True) + "\n", encoding="utf-8"
)
assert failure_status == 125
assert failure_coordinator.completed and not failure_coordinator.result
assert failure_coordinator.failure and failure_coordinator.wait_count == 0
assert failure_coordinator.invocation_count == 1
assert failure_coordinator.emergency_invocations == 1
for event in failure_events:
    assert failure_events.count(event) == 1, (event, failure_events)
failure_entries = [
    entry for entry in phase_cleanup_registry
    if entry.get("generation") == phase_generation
    and entry["role"] in set(phase_spawn_roles)
]
assert {entry["role"] for entry in failure_entries} == set(phase_spawn_roles)
assert all(entry.get("retired") for entry in failure_entries)
assert all(phase_saved_tuple_retired(saved) for saved in failure_saved_actors.values())
direct_failure_entry = next(
    entry for entry in failure_entries if entry["role"] == "direct-managed"
)
assert direct_failure_entry["wait_calls"] <= 1
failure_actors = phase_signal_actor_entries()
failure_expected_pgid = int(failure_actors["direct-managed"]["pgid"])
for phase_signum in (runner.signal.SIGTERM, runner.signal.SIGKILL):
    group_events = [
        event for event in failure_events
        if event[0] == "pgid"
        and event[1] == failure_expected_pgid
        and event[2] == phase_signum
    ]
    assert len(group_events) == 1, (phase_signum, failure_events)
    assert failure_coordinator.phase_group_ledger(phase_signum) == {failure_expected_pgid}
    failure_group_covered = failure_coordinator.group_covered.get(phase_signum, set())
    assert failure_group_covered == {
        (int(failure_actors["direct-managed"]["pid"]), str(failure_actors["direct-managed"]["process_generation"])),
        (int(failure_actors["saved-only"]["pid"]), str(failure_actors["saved-only"]["process_generation"])),
    }, (phase_signum, failure_events)
    assert not failure_coordinator.group_unverified.get(phase_signum, set())
    assert_phase_individual_signal_outcome(
        failure_events,
        phase_signum,
        failure_coordinator,
        ("lease-only", "stdio-only"),
        process_roles=("lease-only", "stdio-only"),
    )
    assert all(failure_events.count(event) == 1 for event in failure_events)

def run_phase_registration_guard_case():
    """Exercise an assertion after readiness with explicit registry teardown."""
    global phase_generation, phase_ready_complete, phase_ready_log_path, phase_spawn_intent, phase_authoritative_tuples, phase_trace_target_checker
    phase_generation = f"phase-registration-guard-{secrets.token_hex(8)}"
    phase_spawn_intent = {"generation": phase_generation, "roles": phase_spawn_roles}
    phase_authoritative_tuples = {}
    phase_ready_complete = False
    phase_ready_log_path = root / "phase-registration-guard.log"
    for ready_path in (phase_direct_pid, phase_lease_pid, phase_stdio_pid, phase_saved_record, phase_ready_ack, phase_cooperative_exit):
        try:
            ready_path.unlink()
        except FileNotFoundError:
            pass
    previous_reserve = runner._reserve_process_identity
    previous_popen = runner.subprocess.Popen
    previous_group_members = runner._process_group_members
    previous_target_checker = phase_trace_target_checker
    events, original_kill, original_killpg = install_phase_signal_trace()
    cleanup_error = None

    def guard_reserve(process_id, _initial):
        phase_ready_identity(process_id)
        phase_lease_record.unlink()
        raise runner.OwnerLeaseError("fixture registration guard", None)

    runner._reserve_process_identity = guard_reserve
    runner.subprocess.Popen = phase_capture_popen
    def guard_group_scan(_group):
        raise runner.OwnerLeaseError("fixture registration guard group scan")
    runner._process_group_members = guard_group_scan
    try:
        guard_status = runner.main([
            "run", "--timeout-seconds", "2", "--term-grace-seconds", "0.1",
            "--log", str(phase_ready_log_path), "--", sys.executable,
            "-c", phase_direct_code, phase_generation,
        ])
    finally:
        runner._reserve_process_identity = previous_reserve
        runner.subprocess.Popen = previous_popen
        runner._process_group_members = previous_group_members
        runner.os.kill = original_kill
        runner.os.killpg = original_killpg
        phase_trace_target_checker = previous_target_checker
        restore_phase_signal_trace()
        try:
            cleanup_phase_registry()
        except Exception as error:
            cleanup_error = error
    assert cleanup_error is None, cleanup_error
    assert guard_status == 125
    assert coordinators[-1].invocation_count == 1
    assert coordinators[-1].emergency_invocations == 1
    guard_entries = [
        entry for entry in phase_cleanup_registry
        if entry.get("generation") == phase_generation
        and entry["role"] in set(phase_actor_roles)
    ]
    saved_guard_entry = next(
        entry for entry in phase_cleanup_registry
        if entry.get("generation") == phase_generation and entry["role"] == "saved-only"
    )
    assert {entry["role"] for entry in guard_entries} == {
        "direct-managed", "lease-only", "stdio-only"
    }
    assert all(phase_saved_tuple_retired(phase_saved_actor_entries()[entry["role"]]) for entry in guard_entries)
    assert saved_guard_entry.get("retired")
    assert phase_saved_tuple_retired(phase_signal_actor_entries()["saved-only"])
    for phase_signum in (runner.signal.SIGTERM, runner.signal.SIGKILL):
        assert_phase_individual_signal_outcome(
            events,
            phase_signum,
            coordinators[-1],
            phase_actor_roles,
            direct_roles=("direct-managed",),
            process_roles=("lease-only", "stdio-only"),
        )
    assert all(events.count(event) == 1 for event in events)

run_phase_registration_guard_case()

original_popen = runner.subprocess.Popen
def is_managed_spawn(args, kwargs):
    return (
        kwargs.get("start_new_session") is True
        and kwargs.get("preexec_fn") is runner._unblock_handled_signals_in_child
    )

def assert_regular_log(path):
    log_stat = os.stat(path, follow_symlinks=False)
    assert stat.S_ISREG(log_stat.st_mode), path

previous_handlers = {
    signum: runner.signal.getsignal(signum) for signum in runner.HANDLED_SIGNALS
}
previous_mask = runner.signal.pthread_sigmask(runner.signal.SIG_BLOCK, [])
pending_popen_calls = [0]
def pending_popen_failure(*args, **kwargs):
    if not is_managed_spawn(args, kwargs):
        return original_popen(*args, **kwargs)
    pending_popen_calls[0] += 1
    fixture_original_kill(os.getpid(), runner.signal.SIGTERM)
    raise OSError("fixture Popen failure with pending signal")
runner.subprocess.Popen = pending_popen_failure
pending_log_path = root / "popen-pending.log"
try:
    pending_popen_status = runner.main([
        "run", "--timeout-seconds", "1", "--term-grace-seconds", "0.1",
        "--log", str(pending_log_path), "--", sys.executable,
        "-c", immediate_exit_0_code,
    ])
finally:
    runner.subprocess.Popen = original_popen
assert pending_popen_status == 143
assert pending_popen_calls[0] == 1
assert_regular_log(pending_log_path)
pending_popen_coordinator = coordinators[-1]
assert pending_popen_coordinator.interrupt_dispatched
assert pending_popen_coordinator.wait_count == 0
assert pending_popen_coordinator.completed and pending_popen_coordinator.result
assert runner.signal.pthread_sigmask(runner.signal.SIG_BLOCK, []) == previous_mask
assert all(runner.signal.getsignal(signum) == handler for signum, handler in previous_handlers.items())

ordinary_popen_calls = [0]
def ordinary_popen_failure(*args, **kwargs):
    if not is_managed_spawn(args, kwargs):
        return original_popen(*args, **kwargs)
    ordinary_popen_calls[0] += 1
    raise OSError("fixture ordinary Popen failure")
runner.subprocess.Popen = ordinary_popen_failure
ordinary_log_path = root / "popen-ordinary.log"
try:
    ordinary_popen_status = runner.main([
        "run", "--timeout-seconds", "1", "--term-grace-seconds", "0.1",
        "--log", str(ordinary_log_path), "--", sys.executable,
        "-c", immediate_exit_0_code,
    ])
finally:
    runner.subprocess.Popen = original_popen
assert ordinary_popen_status == 2
assert ordinary_popen_calls[0] == 1
assert_regular_log(ordinary_log_path)
assert coordinators[-1].wait_count == 0
assert runner.signal.pthread_sigmask(runner.signal.SIG_BLOCK, []) == previous_mask
assert all(runner.signal.getsignal(signum) == handler for signum, handler in previous_handlers.items())

run_case(
    "emergency-transient-term-scan",
    live_code,
    125,
    reserve_while_live,
    transient_term_scan=True,
    expected_invocation_count=1,
    expected_emergency_invocations=1,
)
assert not holder_term.exists(), "baseline holder received signal during transient scan"

run_case(
    "identity-live-fallback",
    live_code,
    125,
    reserve_while_live,
    expected_invocation_count=1,
    expected_emergency_invocations=1,
)
assert live_pid.exists()

scan_pid = root / "scan.pid"
scan_term = root / "scan.term"
scan_code = (
    f"import pathlib, os, signal, time; "
    f"pid=pathlib.Path({str(scan_pid)!r}); term=pathlib.Path({str(scan_term)!r}); "
    "signal.signal(signal.SIGTERM, lambda *_: (term.write_text('term'), os._exit(0))); "
    "pid.write_text(str(os.getpid())); time.sleep(30)"
)
identity_direct_record = None

def remember_identity_direct(process_id, initial_identity):
    global identity_direct_record
    identity = initial_identity or runner._process_identity(process_id)
    if identity is None or not identity.get("generation"):
        raise AssertionError("identity fixture direct generation was unavailable")
    identity_direct_record = {
        "pid": int(process_id),
        "generation": str(identity["generation"]),
    }

def reap_identity_direct():
    global identity_direct_record
    if identity_direct_record is None:
        return True
    saved = identity_direct_record
    if not reap_direct_child_exact(saved["pid"], saved["generation"]):
        return False
    identity_direct_record = None
    return True

def reserve_identity_scan_error(process_id, initial_identity):
    remember_identity_direct(process_id, initial_identity)
    raise runner.ProcessIdentityReservationError("fixture scan-error child", None)

def reserve_identity_detached_holder(process_id, initial_identity):
    remember_identity_direct(process_id, initial_identity)
    wait_for_zombie(process_id)
    raise runner.ProcessIdentityReservationError("fixture detached child", None)

atexit.register(reap_identity_direct)

try:
    run_case(
        "identity-scan-error",
        scan_code,
        125,
        reserve_identity_scan_error,
        scan_error=True,
        expected_wait_count=phase_group_scan_success_expected_wait_count,
        expected_result=phase_group_scan_success_expected_result,
        expected_invocation_count=1,
        expected_emergency_invocations=1,
    )
    assert identity_direct_record is not None
    scan_direct = dict(identity_direct_record)
    assert int(scan_pid.read_text()) == scan_direct["pid"]
    scan_state = runner._process_field(scan_direct["pid"], "stat")
    scan_current = runner._process_identity(scan_direct["pid"])
    if phase_group_scan_success_capability:
        assert scan_term.read_text(encoding="utf-8") == "term"
        assert not scan_state
    else:
        assert not scan_term.exists()
        assert scan_current is not None
        assert scan_current["generation"] == scan_direct["generation"]
        assert scan_state and not scan_state.startswith("Z")
finally:
    assert reap_identity_direct()

detached_pid = root / "detached.pid"
detached_ready = root / "detached.ready"
detached_term = root / "detached.term"
detached_holder_code = (
    "import pathlib, signal, sys, time; "
    "ready=pathlib.Path(sys.argv[1]); term=pathlib.Path(sys.argv[2]); "
    "signal.signal(signal.SIGTERM, lambda *_: term.write_text('term')); "
    "ready.write_text(str(__import__('os').getpid())); time.sleep(30)"
)
detached_code = (
    f"import importlib.util, json, os, pathlib, subprocess, sys, time;\n"
    f"_generation_spec=importlib.util.spec_from_file_location('detached_generation_runner', {str(runner_path)!r});\n"
    "_generation_runner=importlib.util.module_from_spec(_generation_spec); sys.modules[_generation_spec.name]=_generation_runner; _generation_spec.loader.exec_module(_generation_runner);\n"
    f"pid=pathlib.Path({str(detached_pid)!r});\n"
    f"record=pathlib.Path({str(detached_holder_record)!r});\n"
    "published=False\n"
    "child=None\n"
    "try:\n"
    f"    child=subprocess.Popen([sys.executable, '-c', {detached_holder_code!r}, {str(detached_ready)!r}, {str(detached_term)!r}], pass_fds=(9,), start_new_session=True)\n"
    "    pid.write_text(str(child.pid))\n"
    "    record.write_text(json.dumps({'pid': child.pid, 'start': subprocess.check_output(['ps', '-o', 'lstart=', '-p', str(child.pid)], text=True).strip(), 'generation': _generation_runner._precise_generation_token(child.pid), 'pgid': os.getpgid(child.pid)}) + chr(10))\n"
    "    published=True\n"
    "    time.sleep(0.1)\n"
    "finally:\n"
    "    if child is not None and not published:\n"
    "        try:\n"
    "            child.kill()\n"
    "        except ProcessLookupError:\n"
    "            pass\n"
    "        child.wait()\n"
)
try:
    run_case(
        "identity-detached-holder",
        detached_code,
        125,
        reserve_identity_detached_holder,
        expected_wait_count=phase_group_scan_success_expected_wait_count,
        expected_result=phase_group_scan_success_expected_result,
        expected_invocation_count=1,
        expected_emergency_invocations=1,
    )
finally:
    assert reap_identity_direct()
detached_record = json.loads(detached_holder_record.read_text(encoding="utf-8"))
detached_holder_pid = int(detached_record["pid"])
detached_holder_identity = {
    "start": detached_record["start"],
    "generation": detached_record["generation"],
    "pgid": detached_record["pgid"],
}
assert detached_pid.exists()
assert int(detached_pid.read_text()) == detached_holder_pid
detached_holder_state = runner._process_field(detached_holder_pid, "stat")
detached_holder_current = runner._process_identity(detached_holder_pid)
if phase_group_scan_success_capability:
    assert detached_term.read_text(encoding="utf-8") == "term"
    for _attempt in range(200):
        detached_holder_state = runner._process_field(detached_holder_pid, "stat")
        if not detached_holder_state:
            break
        time.sleep(0.01)
    assert not detached_holder_state
else:
    assert not detached_term.exists()
    assert detached_holder_current is not None and detached_holder_current["generation"] == detached_holder_identity["generation"]
    assert detached_holder_state and not detached_holder_state.startswith("Z")
assert retire_verified_pair(detached_holder_pid, detached_holder_identity)
detached_pid_value = int(detached_pid.read_text())
state = ""
for _attempt in range(200):
    state = subprocess.run(
        ["ps", "-o", "stat=", "-p", str(detached_pid_value)],
        text=True,
        capture_output=True,
        check=False,
    ).stdout.strip()
    if not state:
        break
    time.sleep(0.01)
assert not state, f"detached holder residue: {state}"

phase_cleanup_registry_result = cleanup_phase_registry()
assert phase_cleanup_registry_result and not phase_cleanup_failure
assert all(
    entry["wait_calls"] == (1 if entry["wait_attempted"] else 0)
    for entry in phase_cleanup_registry
)
for entry in phase_cleanup_registry:
    if entry.get("generation") != phase_generation:
        continue
    saved = phase_signal_actor_entries().get(entry.get("role"))
    assert saved is not None
    process = entry.get("process")
    if process is not None:
        assert process.returncode is not None, entry
        assert entry["wait_calls"] <= 1, entry
        assert phase_saved_tuple_retired(saved), entry
    else:
        assert phase_saved_tuple_retired(saved), entry

baseline_holder.kill()
baseline_holder.wait()
assert not holder_term.exists()
PY
    if python3 "$short_lived_identity_fixture" "$fixture_root" "$ROOT/tools/export_command_runner.py" "$lease_path" "$lease_identity"; then
        short_lived_identity_status=0
    else
        short_lived_identity_status=$?
    fi
    if [[ "$short_lived_identity_status" != "0" ]]; then
        echo "short-lived identity focus failed rc=$short_lived_identity_status" >&2
        exit 125
    fi
    echo "title_exterior_process_handoff_contract: short-lived identity completion/fallback focus pass"
    exit 0
fi

# Keep the short-lived completion fixture in the ordinary handoff gate.  The
# guard prevents recursive dispatch; a focused invocation itself runs once.
if [[ "$#" -eq 0 \
    && "${TSURI_HANDOFF_SHORT_LIVED_GATE:-0}" != "1" \
    && "${TSURI_HANDOFF_LEASE_GENERATION_GATE:-0}" != "1" ]]; then
    if TSURI_HANDOFF_SHORT_LIVED_GATE=1 TSURI_HANDOFF_LIVE_AUTHORITY_FOCUS=1 bash "$0" --short-lived-identity-focus; then
        :
    else
        short_lived_gate_status=$?
        echo "short-lived identity gate failed rc=$short_lived_gate_status" >&2
        exit "$short_lived_gate_status"
    fi
    set +e
    lease_generation_gate_output="$(
        TSURI_HANDOFF_SHORT_LIVED_GATE=1 \
        TSURI_HANDOFF_LEASE_GENERATION_GATE=1 \
        bash "$0" --lease-generation-focus 2>&1
    )"
    lease_generation_gate_status=$?
    set -e
    if [[ "$lease_generation_gate_status" != "0" ]]; then
        echo "$lease_generation_gate_output" >&2
        echo "lease generation gate failed rc=$lease_generation_gate_status" >&2
        exit 125
    fi
    lease_generation_gate_root="$(printf '%s\n' "$lease_generation_gate_output" | sed -n 's/.* root=\(\/private\/tmp\/tsuri_title_process_handoff_generation\.[A-Za-z0-9]*\).*/\1/p' | tail -n 1)"
    [[ "$lease_generation_gate_output" == *"lease generation baseline preserved, new holder cleaned"* ]]
    [[ -n "$lease_generation_gate_root" && ! -e "$lease_generation_gate_root" && ! -L "$lease_generation_gate_root" ]]
fi

run_runner "$record" "$log"
[[ -s "$record" ]]
python3 - "$record" "$lease_path" "$lease_identity" <<'PY'
import json
import sys

record = json.loads(open(sys.argv[1], encoding="utf-8").read())
expected = json.loads(open(sys.argv[1].replace("handoff.json", "expected_identity.json"), encoding="utf-8").read())
assert set(record) == {"command", "generation", "lease", "lease_id", "pgid", "pid", "ppid", "start"}
assert all(isinstance(record[key], int) and record[key] > 0 for key in ("pid", "pgid", "ppid"))
assert record["start"] and record["command"] and record["generation"]
assert __import__("re").fullmatch(r"(?:linux:[0-9]+|darwin:[0-9]+:[0-9]+)", record["generation"])
# ``start`` is display-only; precise ``generation`` is the handoff authority.
assert {key: record[key] for key in ("pid", "pgid", "start", "generation", "command")} == expected
assert record["lease"] == sys.argv[2]
assert record["lease_id"] == sys.argv[3]
PY

isolation_root="$(mktemp -d /private/tmp/tsuri_title_process_handoff_nested.XXXXXX)"
isolation_record="$isolation_root/handoff.json"
isolation_outer_log="$isolation_root/outer.log"
isolation_nested_log="$isolation_root/nested.log"
isolation_env_marker="$isolation_root/child-handoff-env"
isolation_nested_status="$isolation_root/nested.status"
isolation_nested_stderr="$isolation_root/nested.stderr"
isolation_child="$isolation_root/child.py"
cat >"$isolation_child" <<'PY'
import os
import pathlib
import stat
import subprocess
import sys

marker, nested_status, nested_stderr, nested_log, runner = map(pathlib.Path, sys.argv[1:])
handoff_key = "TSURI_EXPORT_COMMAND_RUNNER_HANDOFF_RECORD"
lease_path = os.environ.get("TSURI_TITLE_GUARD_OWNER_LEASE_PATH", "")
lease_id = os.environ.get("TSURI_TITLE_GUARD_OWNER_LEASE_ID", "")
if handoff_key in os.environ or not lease_path or not lease_id:
    marker.write_text("invalid", encoding="utf-8")
    raise SystemExit(21)
try:
    expected_device, expected_inode = (int(part) for part in lease_id.split(":", 1))
    path_stat = os.stat(lease_path, follow_symlinks=False)
    fd_stat = os.fstat(9)
except (OSError, ValueError):
    marker.write_text("lease-fd9-invalid", encoding="utf-8")
    raise SystemExit(22)
if (
    path_stat.st_uid != os.getuid()
    or fd_stat.st_uid != os.getuid()
    or not stat.S_ISREG(path_stat.st_mode)
    or not stat.S_ISREG(fd_stat.st_mode)
    or (path_stat.st_dev, path_stat.st_ino) != (expected_device, expected_inode)
    or (fd_stat.st_dev, fd_stat.st_ino) != (expected_device, expected_inode)
):
    marker.write_text("lease-fd9-mismatch", encoding="utf-8")
    raise SystemExit(23)
nested_environment = os.environ.copy()
nested = subprocess.run(
    [
        sys.executable,
        str(runner),
        "run",
        "--timeout-seconds",
        "3",
        "--term-grace-seconds",
        "0.5",
        "--log",
        str(nested_log),
        "--",
        sys.executable,
        "-c",
        "import sys; sys.exit(0)",
    ],
    stdout=subprocess.PIPE,
    stderr=subprocess.PIPE,
    check=False,
    env=nested_environment,
)
nested_status.write_text(str(nested.returncode), encoding="utf-8")
nested_stderr.write_bytes(nested.stderr)
if nested.returncode != 0:
    marker.write_text("nested-failed", encoding="utf-8")
    raise SystemExit(nested.returncode)
marker.write_text("nested-complete-with-lease", encoding="utf-8")
raise SystemExit(nested.returncode)
PY
set +e
TSURI_EXPORT_COMMAND_RUNNER_HANDOFF_RECORD="$isolation_record" \
    TSURI_TITLE_GUARD_OWNER_LEASE_PATH="$lease_path" \
    TSURI_TITLE_GUARD_OWNER_LEASE_ID="$lease_identity" \
    python3 "$ROOT/tools/export_command_runner.py" run \
    --timeout-seconds 5 --term-grace-seconds 0.5 --log "$isolation_outer_log" -- \
    python3 "$isolation_child" "$isolation_env_marker" "$isolation_nested_status" "$isolation_nested_stderr" "$isolation_nested_log" "$ROOT/tools/export_command_runner.py"
isolation_status=$?
set -e
if [[ "$isolation_status" != "0" ]]; then
    echo "handoff nested isolation outer runner failed rc=$isolation_status; retaining $isolation_root" >&2
    cat "$isolation_outer_log" >&2 2>/dev/null || true
    exit 125
fi
if [[ ! -s "$isolation_env_marker" || "$(<"$isolation_env_marker")" != "nested-complete-with-lease" || ! -s "$isolation_nested_status" || "$(<"$isolation_nested_status")" != "0" || ! -e "$isolation_outer_log" || ! -e "$isolation_nested_log" || ! -e "$isolation_nested_stderr" || -s "$isolation_nested_stderr" ]]; then
    echo "handoff nested isolation evidence incomplete; retaining $isolation_root" >&2
    for isolation_evidence in "$isolation_env_marker" "$isolation_nested_status" "$isolation_nested_stderr" "$isolation_outer_log" "$isolation_nested_log"; do
        if [[ -e "$isolation_evidence" ]]; then
            echo "[$isolation_evidence]" >&2
            sed -n '1,80p' "$isolation_evidence" >&2 || true
        else
            echo "[$isolation_evidence] MISSING" >&2
        fi
    done
    exit 125
fi
if rg -q 'handoff record already exists' "$isolation_outer_log" "$isolation_nested_log" "$isolation_nested_stderr"; then
    echo "nested runner republished the outer handoff record; retaining $isolation_root" >&2
    exit 125
fi
if [[ "$(find "$isolation_root" -type f -name handoff.json -print | wc -l | tr -d ' ')" != "1" ]]; then
    echo "nested isolation handoff count was not exactly one; retaining $isolation_root" >&2
    exit 125
fi
echo "title_exterior_process_handoff_contract: nested handoff env isolated"

if [[ "$lease_generation_focus" == "1" ]]; then
generation_individual_signal_capable="$(python3 - "$ROOT/tools/export_command_runner.py" <<'PY'
import importlib.util
import sys

runner_path = sys.argv[1]
spec = importlib.util.spec_from_file_location("generation_capability_runner", runner_path)
if spec is None or spec.loader is None:
    raise SystemExit(125)
runner = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = runner
spec.loader.exec_module(runner)
print(int(
    sys.platform.startswith("linux")
    and hasattr(runner.os, "pidfd_open")
    and hasattr(runner.signal, "pidfd_send_signal")
))
PY
)"
generation_root="$(mktemp -d /private/tmp/tsuri_title_process_handoff_generation.XXXXXX)"
generation_baseline_script="$generation_root/baseline.py"
generation_holder_script="$generation_root/holder.py"
generation_child_script="$generation_root/spawn_holder.py"
generation_baseline_ready="$generation_root/baseline.ready"
generation_baseline_signal="$generation_root/baseline.term"
generation_new_ready="$generation_root/new.ready"
generation_new_pid_file="$generation_root/new.pid"
generation_new_identity="$generation_root/new.identity"
generation_new_term="$generation_root/new.term"
generation_log="$generation_root/runner.log"
cat >"$generation_baseline_script" <<'PY'
import os
import pathlib
import signal
import stat
import sys
import time

lease_path_value, lease_id, ready_value, term_marker_value = sys.argv[1:]
lease_path = pathlib.Path(lease_path_value)
ready = pathlib.Path(ready_value)
term_marker = pathlib.Path(term_marker_value)
expected_device, expected_inode = (int(part) for part in lease_id.split(":", 1))
fd = os.open(lease_path, os.O_RDONLY)
if fd != 9:
    os.dup2(fd, 9)
    os.close(fd)
path_stat = os.stat(lease_path, follow_symlinks=False)
fd_stat = os.fstat(9)
if (
    path_stat.st_uid != os.getuid()
    or fd_stat.st_uid != os.getuid()
    or not stat.S_ISREG(path_stat.st_mode)
    or not stat.S_ISREG(fd_stat.st_mode)
    or (fd_stat.st_dev, fd_stat.st_ino) != (expected_device, expected_inode)
):
    raise SystemExit(31)
signal.signal(signal.SIGTERM, lambda _signum, _frame: term_marker.write_text("unexpected", encoding="utf-8"))
signal.signal(signal.SIGHUP, lambda _signum, _frame: term_marker.write_text("unexpected", encoding="utf-8"))
ready.write_text(str(os.getpid()), encoding="utf-8")
while True:
    time.sleep(0.05)
PY
cat >"$generation_holder_script" <<'PY'
import os
import pathlib
import signal
import sys
import time

ready, term_marker = map(pathlib.Path, sys.argv[1:])
signal.signal(signal.SIGTERM, lambda _signum, _frame: term_marker.write_text("term", encoding="utf-8"))
ready.write_text(str(os.getpid()), encoding="utf-8")
while True:
    time.sleep(0.05)
PY
cat >"$generation_child_script" <<'PY'
import importlib.util
import json
import pathlib
import subprocess
import sys
import time

runner_path, holder, ready, pid_file, identity_file, new_term = sys.argv[1:]
holder = pathlib.Path(holder)
ready = pathlib.Path(ready)
pid_file = pathlib.Path(pid_file)
identity_file = pathlib.Path(identity_file)
new_term = pathlib.Path(new_term)
spec = importlib.util.spec_from_file_location("generation_runner", runner_path)
if spec is None or spec.loader is None:
    raise SystemExit(125)
runner = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = runner
spec.loader.exec_module(runner)
published = False
child = None
try:
    child = subprocess.Popen(
        [sys.executable, str(holder), str(ready), str(new_term)],
        close_fds=True,
        pass_fds=(9,),
        start_new_session=True,
    )
    pid = child.pid
    fields = {
        "pid": pid,
        "start": subprocess.check_output(["ps", "-o", "lstart=", "-p", str(pid)], text=True).strip(),
        "generation": runner._precise_generation_token(pid),
        "parent": subprocess.check_output(["ps", "-o", "ppid=", "-p", str(pid)], text=True).strip(),
        "group": subprocess.check_output(["ps", "-o", "pgid=", "-p", str(pid)], text=True).strip(),
        "command": subprocess.check_output(["ps", "-o", "command=", "-p", str(pid)], text=True).strip(),
    }
    pid_file.write_text(str(pid), encoding="utf-8")
    identity_file.write_text(json.dumps(fields, sort_keys=True) + "\n", encoding="utf-8")
    published = True
finally:
    if child is not None and not published:
        try:
            child.kill()
        except ProcessLookupError:
            pass
        child.wait()
for _attempt in range(200):
    if ready.exists():
        break
    time.sleep(0.01)
if not ready.exists():
    raise SystemExit(32)
PY
set +e
python3 "$generation_baseline_script" "$lease_path" "$lease_identity" "$generation_baseline_ready" "$generation_baseline_signal" &
generation_baseline_pid=$!
set -e
for _generation_attempt in $(seq 1 200); do
    [[ -s "$generation_baseline_ready" ]] && break
    kill -0 "$generation_baseline_pid" 2>/dev/null || break
    sleep 0.01
done
if [[ ! -s "$generation_baseline_ready" ]]; then
    echo "lease generation baseline did not become ready" >&2
    exit 125
fi
generation_baseline_start="$(precise_generation_for_pid "$generation_baseline_pid" 2>/dev/null || true)"
generation_baseline_parent="$(ps -o ppid= -p "$generation_baseline_pid" 2>/dev/null | tr -d ' ' || true)"
generation_baseline_group="$(ps -o pgid= -p "$generation_baseline_pid" 2>/dev/null | tr -d ' ' || true)"
generation_baseline_command="$(ps -o command= -p "$generation_baseline_pid" 2>/dev/null | sed 's/^ *//; s/ *$//' || true)"
if [[ -z "$generation_baseline_start" || "$generation_baseline_parent" != "$$" || -z "$generation_baseline_group" || -z "$generation_baseline_command" ]]; then
    echo "lease generation baseline identity reservation failed" >&2
    exit 125
fi
set +e
TSURI_TITLE_GUARD_OWNER_LEASE_PATH="$lease_path" \
    TSURI_TITLE_GUARD_OWNER_LEASE_ID="$lease_identity" \
    python3 "$ROOT/tools/export_command_runner.py" run \
    --timeout-seconds 5 --term-grace-seconds 0.2 --log "$generation_log" -- \
    python3 "$generation_child_script" "$ROOT/tools/export_command_runner.py" "$generation_holder_script" "$generation_new_ready" "$generation_new_pid_file" "$generation_new_identity" "$generation_new_term"
generation_status=$?
set -e
if [[ ! -s "$generation_new_identity" || ! -s "$generation_new_pid_file" ]]; then
    echo "lease generation detached holder identity was not recorded" >&2
    exit 125
fi
IFS=$'\t' read -r generation_new_pid generation_new_generation generation_new_parent generation_new_group generation_new_command < <(
    python3 - "$generation_new_identity" <<'PY'
import json
import sys

fields = json.load(open(sys.argv[1], encoding="utf-8"))
print("\t".join(str(fields[key]) for key in ("pid", "generation", "parent", "group", "command")))
PY
)
[[ "$(<"$generation_new_pid_file")" == "$generation_new_pid" ]]
if [[ "$generation_status" != "125" ]]; then
    echo "lease generation expected survivor cleanup rc=125, got rc=$generation_status" >&2
    exit 125
fi
if [[ "$generation_individual_signal_capable" == "1" ]]; then
    if [[ "$(<"$generation_new_term")" != "term" ]]; then
        echo "lease generation detached holder did not receive exact TERM" >&2
        exit 125
    fi
else
    if [[ -e "$generation_new_term" ]]; then
        echo "lease generation baseline-protected holder received TERM" >&2
        exit 125
    fi
    generation_new_state="$(ps -o stat= -p "$generation_new_pid" 2>/dev/null | tr -d ' ' || true)"
    generation_new_generation_now="$(precise_generation_for_pid "$generation_new_pid" 2>/dev/null || true)"
    if [[ -z "$generation_new_state" || "$generation_new_state" == Z* || "$generation_new_generation_now" != "$generation_new_generation" ]]; then
        echo "lease generation detached holder was not the same-generation live PID" >&2
        exit 125
    fi
fi
generation_current_start="$(precise_generation_for_pid "$generation_baseline_pid" 2>/dev/null || true)"
generation_current_group="$(ps -o pgid= -p "$generation_baseline_pid" 2>/dev/null | tr -d ' ' || true)"
generation_current_command="$(ps -o command= -p "$generation_baseline_pid" 2>/dev/null | sed 's/^ *//; s/ *$//' || true)"
if ! kill -0 "$generation_baseline_pid" 2>/dev/null || [[ "$generation_current_start" != "$generation_baseline_start" || "$generation_current_group" != "$generation_baseline_group" || "$generation_current_command" != "$generation_baseline_command" || -e "$generation_baseline_signal" ]]; then
    echo "lease generation baseline holder was not preserved without signal" >&2
    exit 125
fi
if [[ "$generation_individual_signal_capable" == "1" ]]; then
for _generation_attempt in $(seq 1 200); do
    generation_new_state="$(ps -o stat= -p "$generation_new_pid" 2>/dev/null | tr -d ' ' || true)"
    [[ -z "$generation_new_state" ]] && break
    sleep 0.01
done
if [[ -n "$generation_new_state" ]]; then
    echo "lease generation detached holder did not disappear: $generation_new_state" >&2
    exit 125
fi
fi
echo "title_exterior_process_handoff_contract: lease generation baseline preserved, new holder cleaned root=$generation_root"
fi
if [[ "$lease_generation_focus" == "1" ]]; then
    exit 0
fi

transition_root="$(mktemp -d /private/tmp/tsuri_title_process_handoff_transition.XXXXXX)"
transition_record="$transition_root/handoff.json"
transition_gate="$transition_root/release"
transition_ready="$transition_root/ready"
transition_target="$transition_root/target.py"
transition_shell="$transition_root/target.sh"
transition_log="$transition_root/runner.log"
cat >"$transition_target" <<'PY'
import pathlib
import sys
import time

pathlib.Path(sys.argv[1]).write_text("exec-reached", encoding="utf-8")
time.sleep(1)
PY
cat >"$transition_shell" <<'SH'
#!/bin/sh
while [ ! -e "$1" ]; do sleep 0.01; done
exec python3 "$2" "$3"
SH
chmod 700 "$transition_shell"
set +e
TSURI_EXPORT_COMMAND_RUNNER_HANDOFF_RECORD="$transition_record" \
    TSURI_TITLE_GUARD_OWNER_LEASE_PATH="$lease_path" \
    TSURI_TITLE_GUARD_OWNER_LEASE_ID="$lease_identity" \
    python3 "$ROOT/tools/export_command_runner.py" run \
    --timeout-seconds 5 --term-grace-seconds 0.5 --log "$transition_log" -- \
    sh "$transition_shell" "$transition_gate" "$transition_target" "$transition_ready" &
transition_runner_pid=$!
set -e
transition_runner_start="$(precise_generation_for_pid "$transition_runner_pid" 2>/dev/null || true)"
transition_runner_generation="$transition_runner_start"
transition_runner_parent="$(ps -o ppid= -p "$transition_runner_pid" 2>/dev/null | tr -d ' ' || true)"
transition_runner_group="$(ps -o pgid= -p "$transition_runner_pid" 2>/dev/null | tr -d ' ' || true)"
transition_runner_command="$(ps -o command= -p "$transition_runner_pid" 2>/dev/null | sed 's/^ *//; s/ *$//' || true)"
for _attempt in $(seq 1 200); do
    [[ -s "$transition_record" ]] && break
    kill -0 "$transition_runner_pid" 2>/dev/null || break
    sleep 0.01
done
[[ -s "$transition_record" && -n "$transition_runner_start" && -n "$transition_runner_group" ]]
transition_fields="$(python3 -c 'import json,sys; r=json.load(open(sys.argv[1], encoding="utf-8")); assert r["lease"] == sys.argv[2] and r["pid"] > 0 and r["pgid"] > 0 and r["ppid"] > 0; print("\t".join(str(r[k]) for k in ("pid", "start", "generation", "ppid", "pgid", "command")))' "$transition_record" "$lease_path")"
IFS=$'\t' read -r transition_target_pid transition_target_start transition_target_generation transition_target_parent transition_target_group transition_saved_command <<<"$transition_fields"
transition_target_command="$transition_saved_command"
[[ "$transition_target_pid" =~ ^[0-9]+$ && -n "$transition_target_start" && "$transition_target_generation" =~ ^(linux:[0-9]+|darwin:[0-9]+:[0-9]+)$ && "$transition_target_parent" =~ ^[0-9]+$ && "$transition_target_group" =~ ^[0-9]+$ && -n "$transition_saved_command" ]]
: >"$transition_gate"
for _attempt in $(seq 1 200); do
    [[ -s "$transition_ready" ]] && break
    kill -0 "$transition_target_pid" 2>/dev/null || break
    sleep 0.01
done
[[ -s "$transition_ready" ]]
transition_current_start="$(precise_generation_for_pid "$transition_target_pid" 2>/dev/null || true)"
transition_current_parent="$(ps -o ppid= -p "$transition_target_pid" 2>/dev/null | tr -d ' ' || true)"
transition_current_group="$(ps -o pgid= -p "$transition_target_pid" 2>/dev/null | tr -d ' ' || true)"
transition_current_command="$(ps -o command= -p "$transition_target_pid" 2>/dev/null | sed 's/^ *//; s/ *$//' || true)"
[[ "$transition_current_start" == "$transition_target_generation" ]]
[[ "$transition_current_parent" == "$transition_target_parent" ]]
[[ "$transition_current_group" == "$transition_target_group" ]]
[[ "$transition_current_command" != "$transition_saved_command" && "$transition_current_command" == *"target.py"* ]]
set +e
wait "$transition_runner_pid"
transition_status=$?
set -e
transition_runner_pid=""
[[ "$transition_status" == "0" ]]
! rg -q 'handoff record already exists' "$transition_log"
echo "title_exterior_process_handoff_contract: shebang transition verified"

preexisting_regular_root="$(mktemp -d /private/tmp/tsuri_title_process_handoff_existing_regular.XXXXXX)"
preexisting="$preexisting_regular_root/handoff.json"
printf '%s\n' sentinel >"$preexisting"
if run_runner "$preexisting" "$fixture_root/preexisting.log"; then
    preexisting_status=0
else
    preexisting_status=$?
fi
[[ "$preexisting_status" != "0" ]]
[[ "$(<"$preexisting")" == sentinel ]]

external_root="$(mktemp -d /private/tmp/tsuri_handoff_external.XXXXXX)"
external_record="$external_root/handoff.json"
set +e
TSURI_EXPORT_COMMAND_RUNNER_HANDOFF_RECORD="$external_record" \
    python3 "$ROOT/tools/export_command_runner.py" run --timeout-seconds 3 --term-grace-seconds 0.5 --log "$fixture_root/external.log" -- \
    python3 -c 'import time; time.sleep(0.2)'
external_status=$?
set -e
[[ "$external_status" != "0" ]]
[[ ! -e "$external_record" && ! -L "$external_record" ]]
find "$external_root" -depth -delete

preexisting_symlink_root="$(mktemp -d /private/tmp/tsuri_title_process_handoff_existing_symlink.XXXXXX)"
symlink_target="$preexisting_symlink_root/target"
symlink_record="$preexisting_symlink_root/handoff.json"
printf '%s\n' protected >"$symlink_target"
ln -s "$symlink_target" "$symlink_record"
if run_runner "$symlink_record" "$fixture_root/symlink.log"; then
    symlink_status=0
else
    symlink_status=$?
fi
[[ "$symlink_status" != "0" ]]
[[ -L "$symlink_record" && "$(<"$symlink_target")" == protected ]]

echo "title_exterior_process_handoff_contract: pass"
