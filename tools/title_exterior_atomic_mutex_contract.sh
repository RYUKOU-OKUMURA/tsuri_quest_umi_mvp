#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
if [[ "${TSURI_ATOMIC_MUTEX_CONTRACT_MODE:-}" == "same_state_public_name_guard_static" ]]; then
	# Pure in-memory selector: it runs before mktemp, process fixtures, signal
	# handlers, or cleanup roots are established.
	python3 - "$ROOT/tools/title_exterior_same_state_capture.sh" <<'PY'
import ast
import contextlib
import errno
import io
import stat
import sys
from pathlib import Path
from types import SimpleNamespace

helper_path = Path(sys.argv[1])
shell_source = helper_path.read_text(encoding="utf-8")
prelude_marker = 'atomic_prelude = b"""'
prelude_start = shell_source.index(prelude_marker) + len(prelude_marker)
prelude_end = shell_source.index('\n"""\n\ndef signature', prelude_start)
prelude = ast.literal_eval(
    'b"""' + shell_source[prelude_start:prelude_end] + '\n"""'
).decode("utf-8")
tree = ast.parse(prelude, filename=str(helper_path))
last = tree.body[-1]
assert (
    isinstance(last, ast.Expr)
    and isinstance(last.value, ast.Call)
    and isinstance(last.value.func, ast.Name)
    and last.value.func.id == "same_state_require_atomic_noreplace"
)
tree.body.pop()
namespace: dict[str, object] = {}
exec(compile(tree, str(helper_path), "exec"), namespace)

binding_class = next(
    node for node in tree.body
    if isinstance(node, ast.ClassDef)
    and node.name == "SameStateQuarantineBinding"
)
binding_init = next(
    node for node in binding_class.body
    if isinstance(node, ast.FunctionDef) and node.name == "__init__"
)
assert {
    "source_fd", "source_name", "source_parent_signature"
}.issubset(argument.arg for argument in binding_init.args.args)
verify_guard = next(
    node for node in binding_class.body
    if isinstance(node, ast.FunctionDef)
    and node.name == "verify_source_absent"
)
handlers = [
    handler.type.id
    for node in ast.walk(verify_guard)
    if isinstance(node, ast.Try)
    for handler in node.handlers
    if isinstance(handler.type, ast.Name)
]
assert "FileNotFoundError" in handlers and "OSError" in handlers

cleanup_start = shell_source.index("cleanup_reserved_directory() {")
cleanup_end = shell_source.index(
    "\n}\n\nreserve_owned_marker_temp()", cleanup_start
)
cleanup_source = shell_source[cleanup_start:cleanup_end]
finish_helper_start = cleanup_source.index(
    "def finish_quarantine_after_public_absence()"
)
finish_helper_end = cleanup_source.index("\n\nroot_fd = -1", finish_helper_start)
finish_helper = cleanup_source[finish_helper_start:finish_helper_end]
first_guard = finish_helper.index("retired_binding.verify_source_absent()")
manager_finish = finish_helper.index("quarantine_manager.finish()")
last_guard = finish_helper.rindex("retired_binding.verify_source_absent()")
assert first_guard < manager_finish < last_guard
final_finish_call = cleanup_source.rfind(
    "finish_quarantine_after_public_absence()"
)
assert final_finish_call > cleanup_source.rfind("retire_exact_file(")
assert final_finish_call > cleanup_source.rfind("root_binding.rmdir()")

home_shell_start = shell_source.index("retire_same_state_home_exact() {")
home_python_start = shell_source.index("<<'PY'\n", home_shell_start) + len("<<'PY'\n")
home_python_end = shell_source.index("\nPY\n}", home_python_start)
home_source = shell_source[home_python_start:home_python_end] + "\n"
home_tree = ast.parse(home_source, filename=f"{helper_path}:HOME-retirement")
home_functions = {
    node.name: node
    for node in home_tree.body
    if isinstance(node, ast.FunctionDef)
}
home_retire_tree = home_functions["retire_tree"]
assert "retired_top_level_bindings" in {
    argument.arg for argument in home_retire_tree.args.args
}
home_retire_source = ast.get_source_segment(home_source, home_retire_tree)
assert home_retire_source is not None
assert home_retire_source.count(
    "retired_top_level_bindings.append(child_binding)"
) == 2
home_finish_source = ast.get_source_segment(
    home_source,
    home_functions["finish_home_quarantine_after_public_absence"],
)
assert home_finish_source is not None
first_guard = home_finish_source.index("verify_retired_top_level_absence()")
manager_finish = home_finish_source.index("quarantine_manager.finish()")
last_guard = home_finish_source.rindex("verify_retired_top_level_absence()")
assert first_guard < manager_finish < last_guard
final_root_guard = home_finish_source.index(
    "verify_final_home_root_top_level_empty()"
)
assert manager_finish < last_guard < final_root_guard
final_root_source = ast.get_source_segment(
    home_source,
    home_functions["verify_final_home_root_top_level_empty"],
)
assert final_root_source is not None
assert "os.listdir(root_fd)" in final_root_source
assert "except OSError as error" in final_root_source
assert "fail(f\"HOME root top-level enumeration failed: {error}\")" in final_root_source
assert home_source.rfind(
    "finish_home_quarantine_after_public_absence()"
) > home_source.rfind("if os.listdir(root_fd)")

standalone_retire = next(
    node for node in tree.body
    if isinstance(node, ast.FunctionDef)
    and node.name == "same_state_retire_exact_file"
)
standalone_source = ast.get_source_segment(prelude, standalone_retire)
assert standalone_source is not None
first_guard = standalone_source.index("binding.verify_source_absent()")
manager_finish = standalone_source.index("manager.finish()")
last_guard = standalone_source.rindex("binding.verify_source_absent()")
assert first_guard < manager_finish < last_guard

SOURCE_FD = 10
QUARANTINE_FD = 20
HELD_FD = 30
HOME_FD = 40
LIBRARY_FD = 41
CACHE_FD = 42
SOURCE_NAME = "public-entry"
QUARANTINE_NAME = ".private-quarantine"
HOME_PUBLIC_NAME = "Library"


def node(inode: int, mode: int, uid: int = 1000, content: bytes = b""):
    return SimpleNamespace(
        st_dev=7,
        st_ino=inode,
        st_uid=uid,
        st_mode=mode,
        st_nlink=2 if stat.S_ISDIR(mode) else 1,
        content=content,
    )


class FakeOS:
    def __init__(self):
        self.events: list[tuple[object, ...]] = []
        self.parent = node(1, stat.S_IFDIR | 0o1777, uid=0)
        self.quarantine = node(2, stat.S_IFDIR | 0o700)
        self.original = node(3, stat.S_IFREG | 0o600, content=b"original\n")
        self.occupant = node(
            9003,
            stat.S_IFREG | 0o600,
            uid=2000,
            content=b"replacement\n",
        )
        self.fd_values = {
            SOURCE_FD: self.parent,
            QUARANTINE_FD: self.quarantine,
            HELD_FD: self.original,
        }
        self.entries = {
            (SOURCE_FD, QUARANTINE_NAME): self.quarantine,
            (SOURCE_FD, SOURCE_NAME): self.original,
        }
        self.stat_errors: dict[tuple[int, str], OSError] = {}
        self.listdir_errors: dict[int, OSError] = {}
        self.inject_after_isolate = False
        self.inject_after_unlink = False
        self.isolated_slot = ""

    def fstat(self, descriptor: int):
        self.events.append(("fstat", descriptor))
        return self.fd_values[descriptor]

    def stat(self, name: str, *, dir_fd: int, follow_symlinks: bool = False):
        assert follow_symlinks is False
        self.events.append(("stat", dir_fd, name))
        error = self.stat_errors.get((dir_fd, name))
        if error is not None:
            raise error
        try:
            return self.entries[(dir_fd, name)]
        except KeyError:
            self.events.append(("absent", dir_fd, name))
            raise FileNotFoundError(errno.ENOENT, "absent", name)

    def listdir(self, descriptor: int):
        self.events.append(("listdir", descriptor))
        error = self.listdir_errors.get(descriptor)
        if error is not None:
            raise error
        return sorted(name for parent, name in self.entries if parent == descriptor)

    def unlink(self, name: str, *, dir_fd: int):
        self.events.append(("unlink", dir_fd, name))
        removed = self.entries.pop((dir_fd, name))
        if self.inject_after_unlink and removed is self.original:
            self.entries[(SOURCE_FD, SOURCE_NAME)] = self.occupant
            self.events.append(("inject-after-unlink", SOURCE_FD, SOURCE_NAME))

    def rmdir(self, name: str, *, dir_fd: int):
        self.events.append(("rmdir", dir_fd, name))
        value = self.entries[(dir_fd, name)]
        assert stat.S_ISDIR(value.st_mode)
        assert not any(parent == QUARANTINE_FD for parent, _ in self.entries)
        del self.entries[(dir_fd, name)]

    def fsync(self, descriptor: int):
        self.events.append(("fsync", descriptor))

    def close(self, descriptor: int):
        self.events.append(("close", descriptor))

    @staticmethod
    def getuid() -> int:
        return 1000


class HomeFakeOS(FakeOS):
    def __init__(self):
        super().__init__()
        self.home = node(4, stat.S_IFDIR | 0o700)
        self.library = node(5, stat.S_IFDIR | 0o700)
        self.cache = node(
            6,
            stat.S_IFREG | 0o600,
            content=b"cache\n",
        )
        self.home_occupant = node(
            9005,
            stat.S_IFDIR | 0o700,
            uid=2000,
            content=b"replacement-directory",
        )
        self.fd_values = {
            SOURCE_FD: self.parent,
            QUARANTINE_FD: self.quarantine,
            HOME_FD: self.home,
            LIBRARY_FD: self.library,
            CACHE_FD: self.cache,
        }
        self.entries = {
            (SOURCE_FD, QUARANTINE_NAME): self.quarantine,
            (HOME_FD, HOME_PUBLIC_NAME): self.library,
            (LIBRARY_FD, "cache.bin"): self.cache,
        }
        self.inject_after_library_rmdir = False
        self.inject_during_finish = False
        self.inject_novel_during_finish = None
        self.novel_entries = {
            "regular": (
                "finish-novel-file",
                node(9010, stat.S_IFREG | 0o600, uid=2000),
            ),
            "directory": (
                "finish-novel-directory",
                node(9011, stat.S_IFDIR | 0o700, uid=2000),
            ),
            "symlink": (
                "finish-novel-symlink",
                node(9012, stat.S_IFLNK | 0o777, uid=2000),
            ),
        }

    def rmdir(self, name: str, *, dir_fd: int):
        self.events.append(("rmdir", dir_fd, name))
        value = self.entries[(dir_fd, name)]
        assert stat.S_ISDIR(value.st_mode)
        if value is self.library:
            assert not any(parent == LIBRARY_FD for parent, _ in self.entries)
        elif value is self.quarantine:
            assert not any(parent == QUARANTINE_FD for parent, _ in self.entries)
        else:
            raise AssertionError("unexpected directory retirement")
        del self.entries[(dir_fd, name)]
        if value is self.library and self.inject_after_library_rmdir:
            self.inject_after_library_rmdir = False
            self.entries[(HOME_FD, HOME_PUBLIC_NAME)] = self.home_occupant
            self.events.append((
                "inject-after-home-rmdir",
                HOME_FD,
                HOME_PUBLIC_NAME,
            ))


class FakeSecrets:
    def __init__(self):
        self.counter = 0

    def token_hex(self, size: int) -> str:
        assert size == 16
        self.counter += 1
        return f"{self.counter:032x}"


def build_world(*, inject_after_isolate: bool = False):
    fake = FakeOS()
    fake.inject_after_isolate = inject_after_isolate
    tokens = FakeSecrets()

    def rename_noreplace(
        source_fd: int,
        source_name: str,
        target_fd: int,
        target_name: str,
        label: str,
    ) -> None:
        del label
        fake.events.append((
            "rename", source_fd, source_name, target_fd, target_name
        ))
        if (target_fd, target_name) in fake.entries:
            raise FileExistsError(errno.EEXIST, "occupied", target_name)
        value = fake.entries.pop((source_fd, source_name))
        fake.entries[(target_fd, target_name)] = value
        if source_fd == SOURCE_FD and source_name == SOURCE_NAME:
            fake.isolated_slot = target_name
            if fake.inject_after_isolate:
                fake.entries[(SOURCE_FD, SOURCE_NAME)] = fake.occupant
                fake.events.append((
                    "inject-after-isolate", SOURCE_FD, SOURCE_NAME
                ))

    namespace["_same_state_os"] = fake
    namespace["_same_state_secrets"] = tokens
    namespace["_same_state_rename_noreplace"] = rename_noreplace
    namespace["same_state_require_atomic_noreplace"] = lambda: None
    manager = namespace["SameStatePrivateQuarantine"].__new__(
        namespace["SameStatePrivateQuarantine"]
    )
    manager.parent_fd = SOURCE_FD
    manager.label = "pure fixture"
    manager.authority = None
    manager.fd = QUARANTINE_FD
    manager.name = QUARANTINE_NAME
    manager.signature = namespace["_same_state_signature"](fake.quarantine)
    manager.parent_signature = namespace["_same_state_signature"](fake.parent)
    return fake, manager


def build_home_world():
    fake = HomeFakeOS()
    tokens = FakeSecrets()

    def rename_noreplace(
        source_fd: int,
        source_name: str,
        target_fd: int,
        target_name: str,
        label: str,
    ) -> None:
        del label
        fake.events.append((
            "rename", source_fd, source_name, target_fd, target_name
        ))
        if (target_fd, target_name) in fake.entries:
            raise FileExistsError(errno.EEXIST, "occupied", target_name)
        value = fake.entries.pop((source_fd, source_name))
        fake.entries[(target_fd, target_name)] = value
        if (
            fake.inject_during_finish
            and source_fd == SOURCE_FD
            and value is fake.quarantine
        ):
            fake.inject_during_finish = False
            fake.entries[(HOME_FD, HOME_PUBLIC_NAME)] = fake.home_occupant
            fake.events.append((
                "inject-during-home-finish",
                HOME_FD,
                HOME_PUBLIC_NAME,
            ))
        elif (
            fake.inject_novel_during_finish is not None
            and source_fd == SOURCE_FD
            and value is fake.quarantine
        ):
            kind = fake.inject_novel_during_finish
            fake.inject_novel_during_finish = None
            name, occupant = fake.novel_entries[kind]
            fake.entries[(HOME_FD, name)] = occupant
            fake.events.append((
                "inject-during-home-finish-novel",
                HOME_FD,
                name,
                kind,
            ))

    namespace["_same_state_os"] = fake
    namespace["_same_state_secrets"] = tokens
    namespace["_same_state_rename_noreplace"] = rename_noreplace
    namespace["same_state_require_atomic_noreplace"] = lambda: None
    manager = namespace["SameStatePrivateQuarantine"].__new__(
        namespace["SameStatePrivateQuarantine"]
    )
    manager.parent_fd = SOURCE_FD
    manager.label = "HOME pure fixture"
    manager.authority = None
    manager.fd = QUARANTINE_FD
    manager.name = QUARANTINE_NAME
    manager.signature = namespace["_same_state_signature"](fake.quarantine)
    manager.parent_signature = namespace["_same_state_signature"](fake.parent)
    return fake, manager


def refusal(operation):
    stderr = io.StringIO()
    try:
        with contextlib.redirect_stderr(stderr):
            operation()
    except namespace["SameStateIsolationRefused"] as error:
        assert error.code == 125
        return stderr.getvalue()
    raise AssertionError("operation unexpectedly succeeded")


def assert_public_not_a_mutation_target(
    fake: FakeOS,
    source_fd: int = SOURCE_FD,
    source_name: str = SOURCE_NAME,
) -> None:
    for event in fake.events:
        if event[0] == "rename":
            assert (event[3], event[4]) != (source_fd, source_name)
        elif event[0] in {"unlink", "rmdir"}:
            assert (event[1], event[2]) != (source_fd, source_name)


# A different-UID/different-inode occupant is injected synchronously after the
# public-to-private no-replace move.  The first post-move guard refuses before
# any private rebind or deletion, preserving both objects.
occupied, occupied_manager = build_world(inject_after_isolate=True)
message = refusal(lambda: occupied_manager.isolate(
    SOURCE_FD,
    SOURCE_NAME,
    HELD_FD,
    (7, 3),
    "occupied source",
))
assert "public source basename was reoccupied" in message
assert occupied.entries[(SOURCE_FD, SOURCE_NAME)] is occupied.occupant
assert occupied.occupant.st_uid != occupied.original.st_uid
assert occupied.occupant.st_ino != occupied.original.st_ino
assert occupied.entries[
    (QUARANTINE_FD, occupied.isolated_slot)
] is occupied.original
injection_index = occupied.events.index((
    "inject-after-isolate", SOURCE_FD, SOURCE_NAME
))
assert occupied.events[injection_index + 1:injection_index + 3] == [
    ("fstat", SOURCE_FD),
    ("stat", SOURCE_FD, SOURCE_NAME),
]
assert_public_not_a_mutation_target(occupied)

# Any source-parent identity change and any non-ENOENT observation also refuse
# while the original remains private.
parent_changed, parent_manager = build_world()
parent_binding = parent_manager.isolate(
    SOURCE_FD, SOURCE_NAME, HELD_FD, (7, 3), "parent changed"
)
parent_changed.fd_values[SOURCE_FD] = node(
    8001, stat.S_IFDIR | 0o1777, uid=0
)
assert "source parent fd identity changed" in refusal(parent_binding.verify)
assert any(value is parent_changed.original for value in parent_changed.entries.values())

indeterminate, indeterminate_manager = build_world()
indeterminate_binding = indeterminate_manager.isolate(
    SOURCE_FD, SOURCE_NAME, HELD_FD, (7, 3), "indeterminate"
)
indeterminate.stat_errors[(SOURCE_FD, SOURCE_NAME)] = PermissionError(
    errno.EACCES, "denied", SOURCE_NAME
)
assert "absence is indeterminate" in refusal(
    indeterminate_binding.verify_source_absent
)
assert any(value is indeterminate.original for value in indeterminate.entries.values())

# If reoccupation occurs in the unlink hook, the post-delete guard refuses:
# only the replacement and an explicit empty quarantine residue remain.
post_delete, post_delete_manager = build_world()
post_delete_binding = post_delete_manager.isolate(
    SOURCE_FD, SOURCE_NAME, HELD_FD, (7, 3), "post delete"
)
post_delete.inject_after_unlink = True
assert "public source basename was reoccupied" in refusal(
    post_delete_binding.unlink
)
assert post_delete.entries[(SOURCE_FD, SOURCE_NAME)] is post_delete.occupant
assert not any(value is post_delete.original for value in post_delete.entries.values())
assert post_delete.entries[
    (SOURCE_FD, QUARANTINE_NAME)
] is post_delete.quarantine
assert_public_not_a_mutation_target(post_delete)

# The normal path observes absence after original deletion, then and only then
# retires the empty manager.  A later creation is outside that completed event.
normal, normal_manager = build_world()
normal_binding = normal_manager.isolate(
    SOURCE_FD, SOURCE_NAME, HELD_FD, (7, 3), "normal"
)
normal_binding.unlink()
private_unlink = next(
    index for index, event in enumerate(normal.events)
    if event[0] == "unlink"
)
final_absence = next(
    index for index, event in enumerate(normal.events)
    if index > private_unlink
    and event == ("absent", SOURCE_FD, SOURCE_NAME)
)
normal_manager.finish()
normal_binding.verify_source_absent()
manager_finish_mutation = next(
    index for index, event in enumerate(normal.events)
    if index > final_absence and event[0] == "rename"
)
rc0_absence = max(
    index for index, event in enumerate(normal.events)
    if event == ("absent", SOURCE_FD, SOURCE_NAME)
)
assert private_unlink < final_absence < manager_finish_mutation < rc0_absence
assert (SOURCE_FD, QUARANTINE_NAME) not in normal.entries
normal.entries[(SOURCE_FD, SOURCE_NAME)] = normal.occupant
assert normal.entries[(SOURCE_FD, SOURCE_NAME)] is normal.occupant
assert_public_not_a_mutation_target(normal)


def run_home_retirement(
    *,
    inject_after_rmdir: bool = False,
    inject_during_finish: bool = False,
    inject_novel_during_finish=None,
    inject_listdir_error_after_finish: bool = False,
) -> None:
    fake, manager = build_home_world()
    retired_bindings: list[object] = []
    child_descriptors = {
        (HOME_FD, HOME_PUBLIC_NAME): LIBRARY_FD,
        (LIBRARY_FD, "cache.bin"): CACHE_FD,
    }

    def identity(value) -> str:
        return f"{value.st_dev}:{value.st_ino}"

    def root_path_is_bound(parent_fd: int, root_fd: int):
        assert parent_fd == SOURCE_FD and root_fd == HOME_FD
        fake.events.append(("home-root-guard", parent_fd, root_fd))
        return fake.fstat(root_fd)

    def open_child(parent_fd: int, name: str):
        descriptor = child_descriptors[(parent_fd, name)]
        held = fake.fstat(descriptor)
        current = fake.stat(name, dir_fd=parent_fd, follow_symlinks=False)
        assert (
            held.st_dev,
            held.st_ino,
            held.st_uid,
        ) == (
            current.st_dev,
            current.st_ino,
            current.st_uid,
        )
        return descriptor, held

    def fail(message: str) -> None:
        raise namespace["SameStateIsolationRefused"](message)

    home_runtime = {
        "os": fake,
        "stat": stat,
        "identity": identity,
        "root_path_is_bound": root_path_is_bound,
        "open_child": open_child,
        "fail": fail,
        "quarantine_manager": manager,
        "parent_fd": SOURCE_FD,
        "root_fd": HOME_FD,
        "retired_top_level_bindings": retired_bindings,
    }
    runtime_nodes = [
        home_functions["retire_tree"],
        home_functions["verify_retired_top_level_absence"],
        home_functions["verify_final_home_root_top_level_empty"],
        home_functions["finish_home_quarantine_after_public_absence"],
    ]
    runtime_tree = ast.Module(body=runtime_nodes, type_ignores=[])
    ast.fix_missing_locations(runtime_tree)
    exec(
        compile(runtime_tree, f"{helper_path}:HOME-pure-runtime", "exec"),
        home_runtime,
    )
    snapshot = {
        HOME_PUBLIC_NAME: (
            "directory",
            (
                identity(fake.library),
                {"cache.bin": ("regular", identity(fake.cache))},
            ),
        ),
    }
    retire_arguments = (
        SOURCE_FD,
        HOME_FD,
        HOME_FD,
        snapshot,
        None,
        retired_bindings,
    )
    fake.inject_after_library_rmdir = inject_after_rmdir
    if inject_after_rmdir:
        message = refusal(
            lambda: home_runtime["retire_tree"](*retire_arguments)
        )
        assert "public source basename was reoccupied" in message
        assert not retired_bindings
        assert fake.entries[
            (HOME_FD, HOME_PUBLIC_NAME)
        ] is fake.home_occupant
        assert fake.entries[
            (SOURCE_FD, QUARANTINE_NAME)
        ] is fake.quarantine
        assert not any(value is fake.library for value in fake.entries.values())
        assert not any(value is fake.cache for value in fake.entries.values())
        assert any(
            event == (
                "inject-after-home-rmdir",
                HOME_FD,
                HOME_PUBLIC_NAME,
            )
            for event in fake.events
        )
        assert_public_not_a_mutation_target(
            fake,
            HOME_FD,
            HOME_PUBLIC_NAME,
        )
        assert_public_not_a_mutation_target(fake, LIBRARY_FD, "cache.bin")
        return
    home_runtime["retire_tree"](*retire_arguments)
    assert len(retired_bindings) == 1
    top_binding = retired_bindings[0]
    assert (
        top_binding.source_fd == HOME_FD
        and top_binding.source_name == HOME_PUBLIC_NAME
        and top_binding.active is False
    )
    assert not any(value is fake.library for value in fake.entries.values())
    assert not any(value is fake.cache for value in fake.entries.values())
    assert any(event[0] == "unlink" for event in fake.events)
    assert any(
        event[0] == "rmdir" and event[1] == QUARANTINE_FD
        for event in fake.events
    )

    fake.inject_during_finish = inject_during_finish
    fake.inject_novel_during_finish = inject_novel_during_finish
    if inject_listdir_error_after_finish:
        fake.listdir_errors[HOME_FD] = OSError(
            errno.EIO,
            "enumeration denied",
        )
    if inject_during_finish:
        message = refusal(
            home_runtime["finish_home_quarantine_after_public_absence"]
        )
        assert "public source basename was reoccupied" in message
        assert fake.entries[
            (HOME_FD, HOME_PUBLIC_NAME)
        ] is fake.home_occupant
        assert fake.home_occupant.st_uid != fake.library.st_uid
        assert fake.home_occupant.st_ino != fake.library.st_ino
        assert any(
            event == (
                "inject-during-home-finish",
                HOME_FD,
                HOME_PUBLIC_NAME,
            )
            for event in fake.events
        )
    elif inject_novel_during_finish is not None:
        message = refusal(
            home_runtime["finish_home_quarantine_after_public_absence"]
        )
        assert "top-level entries after final retirement" in message
        novel_name, novel_occupant = fake.novel_entries[
            inject_novel_during_finish
        ]
        assert fake.entries[(HOME_FD, novel_name)] is novel_occupant
        assert any(
            event == (
                "inject-during-home-finish-novel",
                HOME_FD,
                novel_name,
                inject_novel_during_finish,
            )
            for event in fake.events
        )
        assert_public_not_a_mutation_target(fake, HOME_FD, novel_name)
    elif inject_listdir_error_after_finish:
        message = refusal(
            home_runtime["finish_home_quarantine_after_public_absence"]
        )
        assert "top-level enumeration failed" in message
        assert (HOME_FD, HOME_PUBLIC_NAME) not in fake.entries
        assert not any(value is fake.quarantine for value in fake.entries.values())
        assert_public_not_a_mutation_target(
            fake,
            HOME_FD,
            HOME_PUBLIC_NAME,
        )
    else:
        home_runtime["finish_home_quarantine_after_public_absence"]()
        assert (HOME_FD, HOME_PUBLIC_NAME) not in fake.entries
    assert not any(value is fake.quarantine for value in fake.entries.values())
    assert_public_not_a_mutation_target(
        fake,
        HOME_FD,
        HOME_PUBLIC_NAME,
    )
    assert_public_not_a_mutation_target(fake, LIBRARY_FD, "cache.bin")


run_home_retirement(inject_after_rmdir=True)
run_home_retirement(inject_during_finish=True)
for novel_kind in ("regular", "directory", "symlink"):
    run_home_retirement(inject_novel_during_finish=novel_kind)
run_home_retirement(inject_listdir_error_after_finish=True)
run_home_retirement()

print(
    "same-state-public-name-guard-static: "
    "rc125=occupied,parent-changed,non-enoent,post-delete "
    "occupant=retained original=private-before-delete "
    "home=nested,rmdir-reoccupation,finish-reoccupation,finish-novel-regular,"
    "finish-novel-directory,finish-novel-symlink,finish-listdir-error,normal "
    "finish=after-final-absence mutation-target=private-only"
)
PY
	exit $?
fi
python_bin="$(python3 -c 'import sys; print(sys.executable)')"
[[ -x "$python_bin" ]] || exit 125
harness_pid="${BASHPID:-$$}"
fixture_root="$(mktemp -d /private/tmp/tsuri_title_atomic_mutex_contract.XXXXXX)"
fixture_parent_inode=""
fixture_root_inode=""
fixture_root_uid=""
fixture_root_mode=""
fixture_parent_fd=""
fixture_root_fd=""
new_case_root_parent_inode=""
new_case_root_inode=""
if [[ -n "$fixture_root" ]]; then
	fixture_parent_fd=17
	fixture_root_fd=18
	exec 17<"$(dirname "$fixture_root")"
	exec 18<"$fixture_root"
	fixture_parent_inode="$(stat -f '%d:%i' "$(dirname "$fixture_root")")"
	fixture_root_inode="$(stat -f '%d:%i' "$fixture_root")"
	fixture_root_uid="$(stat -f '%u' "$fixture_root")"
	fixture_root_mode="$(stat -f '%p' "$fixture_root" | tail -c 5)"
fi
lock_dir="$fixture_root/tsuri_title_exterior_evidence_publish.lock"
mutex_path="$lock_dir.mutex"
token_path="$lock_dir.owner_token"
gate="$fixture_root/critical-gate"
ready="$fixture_root/critical-ready"
source_path="$fixture_root/source.txt"
target_path="$fixture_root/target.txt"
old_log="$fixture_root/old.log"
new_log="$fixture_root/new.log"
new_output="$fixture_root/new-owner.out"
new_ready="$fixture_root/new-owner-ready"
new_gate="$fixture_root/new-owner-gate"
old_pid=""
new_pid=""
old_start=""
old_group=""
old_parent=""
old_sid=""
old_command=""
harness_start=""
harness_group=""
harness_parent=""
harness_sid=""
harness_command=""
harness_state=""
harness_recorded_pid=""
ancestor_pid=""
ancestor_start=""
ancestor_parent=""
ancestor_group=""
ancestor_sid=""
ancestor_state=""
ancestor_command=""
pending_child_pid=""
pending_child_generation=""
pending_child_nonce=""
pending_child_role=""
pending_child_stage_gate=""
pending_child_early_gate=""
pending_child_parent_record=""
new_start=""
new_generation=""
new_group=""
new_sid=""
new_parent=""
new_command=""
new_survivor_pid=""
new_survivor_start=""
new_survivor_parent=""
new_survivor_group=""
new_survivor_sid=""
new_survivor_command=""
new_survivor_generation=""
new_survivor_role=""
harness_cleanup_allowed=0
owned_wait_count=0
owned_wait_pending_keys=""
owned_wait_complete_keys=""
owned_wait_registry=""
target_hold_fd=""
owned_wait_status=""
spawn_publication_active=0
spawn_publication_role=""
spawn_publication_generation=""
deferred_contract_signal=""
deferred_contract_status=""
owned_wait_os_active=0
owned_wait_static_trap_return=0

contract_signal_handler() {
	local signal_name="$1" status="$2"
	if [[ "$spawn_publication_active" == "1" || "$owned_wait_os_active" == "1" ]]; then
		[[ -z "$deferred_contract_signal" ]] || return 0
		deferred_contract_signal="$signal_name"
		deferred_contract_status="$status"
		return 0
	fi
	exit "$status"
}

begin_owned_spawn_publication() {
	local role="$1"
	[[ -n "$role" && "$spawn_publication_active" == "0" ]] || return 125
	spawn_publication_generation="$(python3 -c 'import secrets; print(secrets.token_hex(16))')" || return 125
	[[ "$spawn_publication_generation" =~ ^[0-9a-f]{32}$ ]] || return 125
	spawn_publication_role="$role"
	spawn_publication_active=1
}

owned_wait_registry_add_pending() {
	local pid="$1" generation="$2" role="$3" row
	local -a fields
	[[ "$pid" =~ ^[1-9][0-9]*$ && "$generation" =~ ^[0-9a-f]{32}$ \
		&& -n "$role" && "$role" != *$'\t'* && "$role" != *$'\n'* ]] || return 125
	while IFS= read -r row; do
		[[ -n "$row" ]] || continue
		IFS=$'\t' read -r -a fields <<<"$row"
		[[ "${#fields[@]}" == "5" && "${fields[0]}" =~ ^[1-9][0-9]*$ \
			&& "${fields[1]}" =~ ^[0-9a-f]{32}$ && -n "${fields[2]}" \
			&& -n "${fields[3]}" \
			&& ( "${fields[4]}" == "pending" || "${fields[4]}" == "in_progress" || "${fields[4]}" == "completed" ) ]] || return 125
		[[ "${fields[0]}" != "$pid" || "${fields[4]}" == "completed" ]] || return 125
		[[ "${fields[1]}" != "$generation" ]] || return 125
	done <<<"$owned_wait_registry"
	owned_wait_registry+="$pid"$'\t'"$generation"$'\t'"$role"$'\t@pending\tpending\n'
}

owned_wait_registry_transition() {
	local pid="$1" generation="$2" role="$3" expected_start="$4" expected_state="$5"
	local next_start="$6" next_state="$7" row rewritten="" matched=0
	local -a fields
	[[ "$pid" =~ ^[1-9][0-9]*$ && "$generation" =~ ^[0-9a-f]{32}$ \
		&& -n "$role" && -n "$expected_start" && -n "$next_start" \
		&& ( "$expected_state" == "pending" || "$expected_state" == "in_progress" ) \
		&& ( "$next_state" == "pending" || "$next_state" == "in_progress" || "$next_state" == "completed" ) ]] || return 125
	while IFS= read -r row; do
		[[ -n "$row" ]] || continue
		IFS=$'\t' read -r -a fields <<<"$row"
		[[ "${#fields[@]}" == "5" && "${fields[0]}" =~ ^[1-9][0-9]*$ \
			&& "${fields[1]}" =~ ^[0-9a-f]{32}$ && -n "${fields[2]}" \
			&& -n "${fields[3]}" \
			&& ( "${fields[4]}" == "pending" || "${fields[4]}" == "in_progress" || "${fields[4]}" == "completed" ) ]] || return 125
		if [[ "${fields[0]}" == "$pid" && "${fields[1]}" == "$generation" ]]; then
			[[ "$matched" == "0" && "${fields[2]}" == "$role" \
				&& "${fields[3]}" == "$expected_start" && "${fields[4]}" == "$expected_state" ]] || return 125
			row="$pid"$'\t'"$generation"$'\t'"$role"$'\t'"$next_start"$'\t'"$next_state"
			matched=1
		fi
		rewritten+="$row"$'\n'
	done <<<"$owned_wait_registry"
	[[ "$matched" == "1" ]] || return 125
	owned_wait_registry="$rewritten"
}

register_pending_child() {
	local pid="$1" role="${2:-}" nonce="${3:-$spawn_publication_generation}"
	[[ "$spawn_publication_active" == "1" && "$pid" =~ ^[1-9][0-9]*$ \
		&& -n "$role" && "$role" == "$spawn_publication_role" \
		&& "$nonce" =~ ^[0-9a-f]{32}$ ]] || return 125
	owned_wait_registry_add_pending "$pid" "$nonce" "$role" || return 125
	pending_child_pid="$pid"
	pending_child_nonce="$nonce"
	pending_child_generation="$nonce"
	pending_child_role="$role"
}

publish_owned_spawn() {
	local prefix="$1" pid="$2" expected_parent="${3:-$harness_pid}" require_session="${4:-1}"
	local role="$spawn_publication_role" generation="$spawn_publication_generation"
	register_pending_child "$pid" "$role" "$generation" || return 125
	if [[ "$require_session" == "1" ]]; then
		local observed_group="" observed_sid=""
		for _session_try in $(seq 1 200); do
			observed_group="$(ps -o pgid= -p "$pid" 2>/dev/null | tr -d ' ' || true)"
			observed_sid="$(ps -o sess= -p "$pid" 2>/dev/null | tr -d ' ' || true)"
			[[ "$observed_group" == "$pid" && "$observed_sid" == "$pid" ]] && break
			sleep 0.01
		done
		[[ "$observed_group" == "$pid" && "$observed_sid" == "$pid" ]] || return 125
	fi
	record_owned_process "$prefix" "$pid" "$expected_parent" "$generation" "$role" wait || return 125
	printf -v "${prefix}_pid" '%s' "$pid"
	if [[ "$require_session" == "1" ]]; then
		local group_var="${prefix}_group" sid_var="${prefix}_sid"
		[[ "${!group_var}" == "$pid" && "${!sid_var}" == "$pid" \
			&& "$harness_group" != "$pid" ]] || return 125
	fi
	spawn_publication_active=0
	spawn_publication_role=""
	spawn_publication_generation=""
	if [[ -n "$deferred_contract_signal" ]]; then
		local deferred_status="$deferred_contract_status"
		deferred_contract_signal=""
		deferred_contract_status=""
		exit "$deferred_status"
	fi
}

spawn_owned_actor() {
	local pid_var="$1" prefix="$2" role="$3" expected_parent="$4" require_session="$5"
	local stdout_path="$6" stderr_path="$7"
	shift 7
	[[ "${1:-}" == "--" ]] || return 125
	shift
	begin_owned_spawn_publication "$role" || return 125
	"$python_bin" -c '
import os
import signal
import sys
os.setsid()
for signum in (signal.SIGHUP, signal.SIGINT, signal.SIGTERM):
    signal.signal(signum, signal.SIG_DFL)
os.execvp(sys.argv[1], sys.argv[1:])
' "$@" >"$stdout_path" 2>"$stderr_path" &
	local actor_pid=$!
	publish_owned_spawn "$prefix" "$actor_pid" "$expected_parent" "$require_session" || return 125
	printf -v "$pid_var" '%s' "$actor_pid"
}

# MANUAL_SPAWN_SOURCE_ALLOWLIST (all still pass through
# begin_owned_spawn_publication -> $! -> publish_owned_spawn):
# - wait_classifier: inline Python must share the mocked ps/release fixture.
# - live_group: inline supervisor owns the READY/ACK protocol source.
# - same_state_stage_minimal: inline launchers establish setsid before exec and
#   the early-signal launcher publishes its parent record before setsid.
# No other raw background operator is permitted outside spawn_owned_actor.

snapshot_namespace() {
    local root="$1" output="$2"
    python3 - "$root" "$output" <<'PY'
import os
import secrets
import stat
import sys
from pathlib import Path

root = Path(sys.argv[1])
output = Path(sys.argv[2])
rows = []
for current, dirs, files in os.walk(root, topdown=True, followlinks=False):
    current_path = Path(current)
    dirs[:] = sorted(dirs)
    files[:] = sorted(files)
    for name in dirs + files:
        path = current_path / name
        value = os.lstat(path)
        kind = "d" if stat.S_ISDIR(value.st_mode) else "l" if stat.S_ISLNK(value.st_mode) else "f" if stat.S_ISREG(value.st_mode) else "?"
        relative = path.relative_to(root).as_posix()
        rows.append(f"{relative}\t{kind}\t{value.st_dev}:{value.st_ino}\t{value.st_uid}\t{stat.S_IMODE(value.st_mode):04o}\t{value.st_nlink}")
output.write_text("\n".join(rows) + ("\n" if rows else ""), encoding="ascii")
PY
}

assert_namespace_unchanged() {
    local before="$1" root="$2"
    python3 - "$before" "$root" <<'PY'
import os
import stat
import sys
from pathlib import Path

before = {line.split("\t", 1)[0]: line.split("\t", 1)[1] for line in Path(sys.argv[1]).read_text(encoding="ascii").splitlines() if line}
root = Path(sys.argv[2])
after = {}
for current, dirs, files in os.walk(root, topdown=True, followlinks=False):
    current_path = Path(current)
    dirs[:] = sorted(dirs)
    files[:] = sorted(files)
    for name in dirs + files:
        path = current_path / name
        value = os.lstat(path)
        kind = "d" if stat.S_ISDIR(value.st_mode) else "l" if stat.S_ISLNK(value.st_mode) else "f" if stat.S_ISREG(value.st_mode) else "?"
        relative = path.relative_to(root).as_posix()
        after[relative] = f"{kind}\t{value.st_dev}:{value.st_ino}\t{value.st_uid}\t{stat.S_IMODE(value.st_mode):04o}\t{value.st_nlink}"
changed = sorted(set(before) ^ set(after))
changed.extend(sorted(path for path in set(before) & set(after) if before[path] != after[path]))
if changed:
    print("namespace tuple mismatch: " + ",".join(changed), file=sys.stderr)
    raise SystemExit(125)
PY
}

assert_fixture_namespace_clean() {
    local root="$1"
    python3 - "$root" <<'PY'
import os
import stat
import sys

root = sys.argv[1]
try:
    root_stat = os.lstat(root)
except OSError:
    raise SystemExit(125)
if (not stat.S_ISDIR(root_stat.st_mode) or stat.S_ISLNK(root_stat.st_mode)
        or root_stat.st_uid != os.getuid() or stat.S_IMODE(root_stat.st_mode) != 0o700
        or root_stat.st_nlink < 2):
    raise SystemExit(125)
pending = [root]
residue = []
while pending:
    current = pending.pop()
    try:
        entries = list(os.scandir(current))
    except OSError:
        raise SystemExit(125)
    if entries:
        for entry in entries:
            try:
                value = os.lstat(entry.path)
            except OSError:
                raise SystemExit(125)
            kind = "dir" if stat.S_ISDIR(value.st_mode) else "regular" if stat.S_ISREG(value.st_mode) else "symlink" if stat.S_ISLNK(value.st_mode) else "special"
            residue.append(f"fixture residue: {entry.path} ({kind})")
            if kind == "dir":
                pending.append(entry.path)
if residue:
    print("\n".join(residue), file=sys.stderr)
    raise SystemExit(125)
PY
}

authorize_harness_cleanup() {
	if [[ -z "$fixture_root" ]]; then
		harness_cleanup_allowed=1
		return 0
	fi
	assert_fixture_root_identity || return 125
	assert_fixture_namespace_clean "$fixture_root" || return 125
	[[ -z "$pending_child_pid" && -z "$old_pid" && -z "$new_pid" && -z "$new_survivor_pid" ]] || return 125
	harness_cleanup_allowed=1
}

retire_default_fixture_artifacts() {
	local path directory identity
	for path in "$source_path" "$target_path" "$gate" "$ready" "$new_gate" "$new_ready" \
		"$new_output" "$old_log" "$new_log" "$lock_dir" "$token_path" "$mutex_path"; do
		retire_existing_contract_file_exact "$path" || return 125
	done
	for directory in "$fixture_root/fake-python" "$fixture_root/malformed-empty" "$fixture_root/malformed-leading"; do
		if [[ -e "$directory" || -L "$directory" ]]; then
			[[ -d "$directory" && ! -L "$directory" ]] || return 125
			identity="$(stat -f '%d:%i' "$directory")" || return 125
			retire_contract_case_tree_exact "$directory" "$identity" || return 125
		fi
	done
}

retire_product_fixture_artifacts() {
	local path directory identity
	for path in "$product_log" "$boot_marker" "$boot_gate"; do
		retire_existing_contract_file_exact "$path" || return 125
	done
	# Each known top-level tree is retired through its held directory FD.  This
	# includes original-evidence/title/... and the product-worktree symlink
	# entry without ever following either path.
	for directory in "$original_evidence" "$product_worktree" "$external_root"; do
		if [[ -e "$directory" || -L "$directory" ]]; then
			[[ -d "$directory" && ! -L "$directory" ]] || return 125
			identity="$(stat -f '%d:%i' "$directory")" || return 125
			retire_contract_case_tree_exact "$directory" "$identity" || return 125
		fi
	done
}

retire_contract_case_tree_exact() {
	local root="$1" expected_identity="${2:-}"
	[[ -n "$root" && "$expected_identity" =~ ^[0-9]+:[0-9]+$ ]] || return 125
	python3 - "$root" "$expected_identity" "$ROOT/tools/title_exterior_atomic_publish.py" <<'PY'
import importlib.util
import os
import secrets
import stat
import sys
from pathlib import Path

root = Path(sys.argv[1])
expected = tuple(int(part) for part in sys.argv[2].split(":"))
helper_path = Path(sys.argv[3])
spec = importlib.util.spec_from_file_location("contract_cleanup_atomic_publish", helper_path)
module = importlib.util.module_from_spec(spec)
if spec.loader is None:
    raise SystemExit(125)
spec.loader.exec_module(module)
flags = (os.O_RDONLY | getattr(os, "O_DIRECTORY", 0)
         | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0)
         | getattr(os, "O_CLOEXEC", 0))
parent_fd = os.open(root.parent, flags)
root_fd = -1
quarantine_name = f".{root.name}.tsuri-retire-{secrets.token_hex(16)}"
quarantine_moved = False
quarantine_exact = False

def binding(parent, name, held_fd, identity):
    held = os.fstat(held_fd)
    path_value = os.stat(name, dir_fd=parent, follow_symlinks=False)
    if (not stat.S_ISDIR(held.st_mode) or stat.S_ISLNK(path_value.st_mode)
            or not stat.S_ISDIR(path_value.st_mode) or held.st_uid != os.getuid()
            or path_value.st_uid != os.getuid()
            or (held.st_dev, held.st_ino) != identity
            or (path_value.st_dev, path_value.st_ino) != identity):
        raise SystemExit(125)

def entry_absent(parent, name):
    try:
        os.stat(name, dir_fd=parent, follow_symlinks=False)
    except FileNotFoundError:
        return True
    except OSError:
        raise SystemExit(125)
    return False

def root_guard():
    binding(parent_fd, quarantine_name, root_fd, expected)
    if not entry_absent(parent_fd, root.name):
        raise SystemExit(125)

def restore_untrusted_quarantine():
    if not quarantine_moved or quarantine_exact:
        return
    try:
        candidate = os.stat(quarantine_name, dir_fd=parent_fd, follow_symlinks=False)
    except OSError:
        return
    if not entry_absent(parent_fd, root.name):
        return
    try:
        module._rename_noreplace(
            quarantine_name,
            parent_fd,
            root.name,
            parent_fd,
        )
        os.fsync(parent_fd)
    except (OSError, module.LockBoundaryError):
        return

def quarantine_entry(parent, public_name, identity):
    quarantine = f".{public_name}.entry-retire-{secrets.token_hex(16)}"
    if not entry_absent(parent, quarantine):
        raise SystemExit(125)
    module._rename_noreplace(public_name, parent, quarantine, parent)
    os.fsync(parent)
    value = os.stat(quarantine, dir_fd=parent, follow_symlinks=False)
    if (value.st_dev, value.st_ino) != identity or value.st_uid != os.getuid():
        if entry_absent(parent, public_name):
            try:
                module._rename_noreplace(quarantine, parent, public_name, parent)
                os.fsync(parent)
            except (OSError, module.LockBoundaryError):
                pass
        raise SystemExit(125)
    if not entry_absent(parent, public_name):
        raise SystemExit(125)
    return quarantine

def retire(directory_fd, directory_guard):
    directory_guard()
    try:
        names = sorted(os.listdir(directory_fd))
    except OSError:
        raise SystemExit(125)
    for name in names:
        directory_guard()
        try:
            before = os.stat(name, dir_fd=directory_fd, follow_symlinks=False)
        except OSError:
            raise SystemExit(125)
        if before.st_uid != os.getuid():
            raise SystemExit(125)
        identity = (before.st_dev, before.st_ino)
        if stat.S_ISDIR(before.st_mode) and not stat.S_ISLNK(before.st_mode):
            child_fd = -1
            try:
                child_fd = os.open(name, flags, dir_fd=directory_fd)
                binding(directory_fd, name, child_fd, identity)
                child_quarantine = quarantine_entry(directory_fd, name, identity)

                def child_guard():
                    directory_guard()
                    binding(directory_fd, child_quarantine, child_fd, identity)
                    if not entry_absent(directory_fd, name):
                        raise SystemExit(125)

                child_guard()
                retire(child_fd, child_guard)
                child_guard()
                os.rmdir(child_quarantine, dir_fd=directory_fd)
                os.fsync(directory_fd)
            finally:
                if child_fd >= 0:
                    os.close(child_fd)
        elif stat.S_ISREG(before.st_mode) or stat.S_ISLNK(before.st_mode):
            entry_fd = -1
            try:
                if stat.S_ISREG(before.st_mode):
                    entry_fd = os.open(
                        name,
                        os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0)
                        | getattr(os, "O_NONBLOCK", 0)
                        | getattr(os, "O_CLOEXEC", 0),
                        dir_fd=directory_fd,
                    )
                    held = os.fstat(entry_fd)
                    if (
                        (held.st_dev, held.st_ino) != identity
                        or held.st_uid != os.getuid()
                    ):
                        raise SystemExit(125)
                entry_quarantine = quarantine_entry(directory_fd, name, identity)
                directory_guard()
                current = os.stat(
                    entry_quarantine,
                    dir_fd=directory_fd,
                    follow_symlinks=False,
                )
                if (
                    (current.st_dev, current.st_ino) != identity
                    or current.st_uid != os.getuid()
                    or not entry_absent(directory_fd, name)
                ):
                    raise SystemExit(125)
                if entry_fd >= 0:
                    held = os.fstat(entry_fd)
                    if (held.st_dev, held.st_ino) != identity:
                        raise SystemExit(125)
                os.unlink(entry_quarantine, dir_fd=directory_fd)
                os.fsync(directory_fd)
            finally:
                if entry_fd >= 0:
                    os.close(entry_fd)
        else:
            raise SystemExit(125)

try:
    parent_before = os.fstat(parent_fd)
    root_fd = os.open(root.name, flags, dir_fd=parent_fd)
    binding(parent_fd, root.name, root_fd, expected)
    if not entry_absent(parent_fd, quarantine_name):
        raise SystemExit(125)
    module._rename_noreplace(
        root.name,
        parent_fd,
        quarantine_name,
        parent_fd,
    )
    quarantine_moved = True
    os.fsync(parent_fd)
    quarantine_value = os.stat(
        quarantine_name, dir_fd=parent_fd, follow_symlinks=False
    )
    quarantine_exact = (
        (quarantine_value.st_dev, quarantine_value.st_ino) == expected
    )
    if not quarantine_exact:
        restore_untrusted_quarantine()
        raise SystemExit(125)
    # The exact held tree is now behind a private, random quarantine name.
    # A concurrently installed replacement at the public name is retained,
    # and any pre-entry race fails before the first content mutation.
    root_guard()
    retire(root_fd, root_guard)
    root_guard()
    parent_after = os.fstat(parent_fd)
    if (parent_after.st_dev, parent_after.st_ino) != (parent_before.st_dev, parent_before.st_ino):
        raise SystemExit(125)
    os.rmdir(quarantine_name, dir_fd=parent_fd)
    os.fsync(parent_fd)
except (OSError, module.LockBoundaryError):
    raise SystemExit(125)
finally:
    restore_untrusted_quarantine()
    if root_fd >= 0:
        os.close(root_fd)
    os.close(parent_fd)
PY
}

retire_contract_file_exact() {
	local path="$1" expected_identity="$2"
	[[ -n "$path" && "$expected_identity" =~ ^[0-9]+:[0-9]+$ ]] || return 125
	python3 - "$path" "$expected_identity" <<'PY'
import os
import stat
import sys
from pathlib import Path

path = Path(sys.argv[1])
expected = tuple(int(part) for part in sys.argv[2].split(":"))
flags = (os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0)
         | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_CLOEXEC", 0))
parent_fd = os.open(path.parent, flags | getattr(os, "O_DIRECTORY", 0))
fd = -1
try:
    before = os.stat(path.name, dir_fd=parent_fd, follow_symlinks=False)
    if stat.S_ISLNK(before.st_mode):
        if (before.st_dev, before.st_ino) != expected or before.st_uid != os.getuid():
            raise SystemExit(125)
    else:
        fd = os.open(path.name, flags, dir_fd=parent_fd)
        held = os.fstat(fd)
        current = os.stat(path.name, dir_fd=parent_fd, follow_symlinks=False)
        if (not stat.S_ISREG(held.st_mode) or held.st_uid != os.getuid()
                or (held.st_dev, held.st_ino) != expected
                or (current.st_dev, current.st_ino) != expected):
            raise SystemExit(125)
    os.unlink(path.name, dir_fd=parent_fd)
    os.fsync(parent_fd)
finally:
    if fd >= 0:
        os.close(fd)
    os.close(parent_fd)
PY
}

retire_existing_contract_file_exact() {
	local path="$1" identity
	if [[ ! -e "$path" && ! -L "$path" ]]; then
		return 0
	fi
	identity="$(python3 - "$path" <<'PY'
import os
import sys
value = os.lstat(sys.argv[1])
print(f"{value.st_dev}:{value.st_ino}")
PY
	)" || return 125
	[[ "$identity" =~ ^[0-9]+:[0-9]+$ ]] || return 125
	retire_contract_file_exact "$path" "$identity"
}

assert_fixture_root_identity() {
	[[ -n "$fixture_root" && "$fixture_parent_inode" =~ ^[0-9]+:[0-9]+$ \
		&& "$fixture_root_inode" =~ ^[0-9]+:[0-9]+$ \
		&& "$fixture_root_uid" =~ ^[0-9]+$ && -n "$fixture_root_mode" \
		&& "$fixture_parent_fd" =~ ^[0-9]+$ && "$fixture_root_fd" =~ ^[0-9]+$ ]] || return 125
	python3 - "$fixture_root" "$fixture_parent_inode" "$fixture_root_inode" "$fixture_root_uid" "$fixture_root_mode" "$fixture_parent_fd" "$fixture_root_fd" <<'PY' || return 125
import os
import stat
import sys
from pathlib import Path

root, expected_parent, expected_root, expected_uid, expected_mode, parent_fd_text, root_fd_text = sys.argv[1:]
parent = Path(root).parent
parent_fd = int(parent_fd_text)
root_fd = int(root_fd_text)
parent_stat = os.fstat(parent_fd)
assert f"{parent_stat.st_dev}:{parent_stat.st_ino}" == expected_parent
root_stat = os.fstat(root_fd)
root_path = os.stat(Path(root).name, dir_fd=parent_fd, follow_symlinks=False)
assert stat.S_ISDIR(root_stat.st_mode) and stat.S_ISDIR(root_path.st_mode)
assert f"{root_stat.st_dev}:{root_stat.st_ino}" == expected_root
assert (root_stat.st_dev, root_stat.st_ino) == (root_path.st_dev, root_path.st_ino)
assert root_stat.st_uid == int(expected_uid) and stat.S_IMODE(root_stat.st_mode) == int(expected_mode, 8)
PY
}

read_live_group_record() {
	local path="$1" expected_inode="${2:-}" record
	record="$(python3 - "$path" "$expected_inode" <<'PY'
import os
import stat
import sys
from pathlib import Path

path = Path(sys.argv[1])
expected = sys.argv[2]
parent_fd = os.open(path.parent, os.O_RDONLY | getattr(os, "O_DIRECTORY", 0)
                    | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0)
                    | getattr(os, "O_CLOEXEC", 0))
fd = -1
try:
    fd = os.open(path.name, os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0)
                 | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_CLOEXEC", 0), dir_fd=parent_fd)
    value = os.fstat(fd)
    path_value = os.stat(path.name, dir_fd=parent_fd, follow_symlinks=False)
    identity = f"{value.st_dev}:{value.st_ino}"
    if (not stat.S_ISREG(value.st_mode) or value.st_uid != os.getuid()
            or stat.S_IMODE(value.st_mode) != 0o600 or value.st_nlink != 1
            or path_value.st_nlink != 1 or identity != f"{path_value.st_dev}:{path_value.st_ino}"
            or expected and identity != expected):
        raise SystemExit(125)
    record = os.read(fd, 4096).decode("ascii")
    fields = record.rstrip("\n").split("\t")
    if len(fields) != 9 or not fields[0].isdigit() or int(fields[0]) <= 0:
        raise SystemExit(125)
    if not all(fields[index] for index in (1, 2, 3, 4, 5, 6, 7, 8)):
        raise SystemExit(125)
    if fields[7] == "" or fields[8] != "sleep" or fields[5].startswith("Z"):
        raise SystemExit(125)
    print(record, end="")
finally:
    if fd >= 0:
        os.close(fd)
    os.close(parent_fd)
PY
)" || return 125
	printf '%s' "$record"
}

read_live_group_pending_record() {
	local path="$1" expected_inode="${2:-}" record
	record="$(python3 - "$path" "$expected_inode" <<'PY'
import os
import re
import stat
import sys
from pathlib import Path

path = Path(sys.argv[1])
expected = sys.argv[2]
parent_fd = os.open(path.parent, os.O_RDONLY | getattr(os, "O_DIRECTORY", 0)
                    | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0)
                    | getattr(os, "O_CLOEXEC", 0))
fd = -1
try:
    fd = os.open(path.name, os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0)
                 | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_CLOEXEC", 0), dir_fd=parent_fd)
    value = os.fstat(fd)
    path_value = os.stat(path.name, dir_fd=parent_fd, follow_symlinks=False)
    identity = f"{value.st_dev}:{value.st_ino}"
    if (not stat.S_ISREG(value.st_mode) or value.st_uid != os.getuid()
            or stat.S_IMODE(value.st_mode) != 0o600 or value.st_nlink != 1
            or path_value.st_nlink != 1 or identity != f"{path_value.st_dev}:{path_value.st_ino}"
            or expected and identity != expected):
        raise SystemExit(125)
    fields = os.read(fd, 4096).decode("ascii").rstrip("\n").split("\t")
    if len(fields) != 7 or fields[0] != "PENDING" or not re.fullmatch(r"[0-9a-f]{32}", fields[1]):
        raise SystemExit(125)
    if not all(re.fullmatch(r"[1-9][0-9]*", field) for field in (fields[2], fields[4], fields[5], fields[6])):
        raise SystemExit(125)
    if not fields[3]:
        raise SystemExit(125)
    print("\t".join(fields[1:]), end="")
finally:
    if fd >= 0:
        os.close(fd)
    os.close(parent_fd)
PY
)" || return 125
	printf '%s' "$record"
}

read_live_group_state() {
	local path="$1" expected_inode="${2:-}" record
	record="$(python3 - "$path" "$expected_inode" <<'PY'
import os
import re
import stat
import sys
from pathlib import Path

path = Path(sys.argv[1])
expected = sys.argv[2]
parent_fd = os.open(path.parent, os.O_RDONLY | getattr(os, "O_DIRECTORY", 0)
                    | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0)
                    | getattr(os, "O_CLOEXEC", 0))
fd = -1
try:
    fd = os.open(path.name, os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0)
                 | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_CLOEXEC", 0), dir_fd=parent_fd)
    value = os.fstat(fd)
    path_value = os.stat(path.name, dir_fd=parent_fd, follow_symlinks=False)
    identity = f"{value.st_dev}:{value.st_ino}"
    if (not stat.S_ISREG(value.st_mode) or value.st_uid != os.getuid()
            or stat.S_IMODE(value.st_mode) != 0o600 or value.st_nlink != 1
            or path_value.st_nlink != 1 or identity != f"{path_value.st_dev}:{path_value.st_ino}"
            or expected and identity != expected):
        raise SystemExit(125)
    fields = os.read(fd, 4096).decode("ascii").rstrip("\n").split("\t")
    if fields and fields[0] == "PENDING":
        if len(fields) != 7 or not re.fullmatch(r"[0-9a-f]{32}", fields[1]):
            raise SystemExit(125)
        if not all(re.fullmatch(r"[1-9][0-9]*", fields[index]) for index in (2, 4, 5, 6)) or not fields[3]:
            raise SystemExit(125)
        print("\t".join(fields), end="")
    elif len(fields) == 9:
        if (not re.fullmatch(r"[1-9][0-9]*", fields[0])
                or not all(fields[index] for index in (1, 2, 3, 4, 5, 6, 7, 8))
                or fields[5].startswith("Z") or not re.fullmatch(r"[0-9a-f]{32}", fields[7])
                or fields[8] != "sleep"):
            raise SystemExit(125)
        print("READY\t" + "\t".join(fields), end="")
    else:
        raise SystemExit(125)
finally:
    if fd >= 0:
        os.close(fd)
    os.close(parent_fd)
PY
)" || return 125
	printf '%s' "$record"
}

remove_live_group_record() {
	local path="$1" expected_inode="$2"
	python3 - "$path" "$expected_inode" <<'PY'
import os
import stat
import sys
from pathlib import Path

path, expected = Path(sys.argv[1]), sys.argv[2]
parent_fd = os.open(path.parent, os.O_RDONLY | getattr(os, "O_DIRECTORY", 0)
                    | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0)
                    | getattr(os, "O_CLOEXEC", 0))
fd = -1
try:
    fd = os.open(path.name, os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0)
                 | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_CLOEXEC", 0), dir_fd=parent_fd)
    value = os.fstat(fd)
    path_value = os.stat(path.name, dir_fd=parent_fd, follow_symlinks=False)
    identity = f"{value.st_dev}:{value.st_ino}"
    assert stat.S_ISREG(value.st_mode) and value.st_uid == os.getuid()
    assert stat.S_IMODE(value.st_mode) == 0o600 and value.st_nlink == 1 and path_value.st_nlink == 1
    assert identity == expected == f"{path_value.st_dev}:{path_value.st_ino}"
    os.unlink(path.name, dir_fd=parent_fd)
    os.fsync(parent_fd)
finally:
    if fd >= 0:
        os.close(fd)
    os.close(parent_fd)
PY
}

retire_fixture_root_exact() {
	assert_fixture_root_identity || return 125
python3 - "$fixture_root" "$fixture_parent_inode" "$fixture_root_inode" "$fixture_parent_fd" "$fixture_root_fd" "$ROOT/tools/title_exterior_atomic_publish.py" <<'PY'
import importlib.util
import os
import secrets
import stat
import sys
from pathlib import Path

root, expected_parent, expected_root, parent_fd_text, root_fd_text, helper_path = sys.argv[1:]
spec = importlib.util.spec_from_file_location(
    "contract_root_cleanup_atomic_publish", helper_path
)
module = importlib.util.module_from_spec(spec)
if spec.loader is None:
    raise SystemExit(125)
spec.loader.exec_module(module)
parent_fd = int(parent_fd_text)
root_fd = int(root_fd_text)
expected = tuple(int(part) for part in expected_root.split(":"))
quarantine_name = f".{Path(root).name}.tsuri-retire-{secrets.token_hex(16)}"
quarantine_moved = False
quarantine_exact = False

def entry_absent(name):
    try:
        os.stat(name, dir_fd=parent_fd, follow_symlinks=False)
    except FileNotFoundError:
        return True
    except OSError:
        raise SystemExit(125)
    return False

def exact_binding(name):
    held = os.fstat(root_fd)
    current = os.stat(name, dir_fd=parent_fd, follow_symlinks=False)
    if (
        not stat.S_ISDIR(held.st_mode)
        or stat.S_ISLNK(current.st_mode)
        or not stat.S_ISDIR(current.st_mode)
        or held.st_uid != os.getuid()
        or current.st_uid != os.getuid()
        or (held.st_dev, held.st_ino) != expected
        or (current.st_dev, current.st_ino) != expected
    ):
        raise SystemExit(125)

def restore_untrusted_quarantine():
    if not quarantine_moved or quarantine_exact:
        return
    try:
        os.stat(quarantine_name, dir_fd=parent_fd, follow_symlinks=False)
    except OSError:
        return
    if not entry_absent(Path(root).name):
        return
    try:
        module._rename_noreplace(
            quarantine_name,
            parent_fd,
            Path(root).name,
            parent_fd,
        )
        os.fsync(parent_fd)
    except (OSError, module.LockBoundaryError):
        return

parent_stat = os.fstat(parent_fd)
root_stat = os.fstat(root_fd)
assert f"{parent_stat.st_dev}:{parent_stat.st_ino}" == expected_parent
assert f"{root_stat.st_dev}:{root_stat.st_ino}" == expected_root
try:
    exact_binding(Path(root).name)
    if not entry_absent(quarantine_name):
        raise SystemExit(125)
    module._rename_noreplace(
        Path(root).name,
        parent_fd,
        quarantine_name,
        parent_fd,
    )
    quarantine_moved = True
    os.fsync(parent_fd)
    quarantine_value = os.stat(
        quarantine_name, dir_fd=parent_fd, follow_symlinks=False
    )
    quarantine_exact = (
        (quarantine_value.st_dev, quarantine_value.st_ino) == expected
    )
    if not quarantine_exact:
        restore_untrusted_quarantine()
        raise SystemExit(125)
    exact_binding(quarantine_name)
    if not entry_absent(Path(root).name):
        raise SystemExit(125)
    if os.listdir(root_fd):
        raise SystemExit(125)
    exact_binding(quarantine_name)
    if not entry_absent(Path(root).name):
        raise SystemExit(125)
    os.rmdir(quarantine_name, dir_fd=parent_fd)
    os.fsync(parent_fd)
except (OSError, module.LockBoundaryError):
    raise SystemExit(125)
finally:
    restore_untrusted_quarantine()
PY
}

capture_owned_process_sample() {
	local pid="$1" record
	[[ "$pid" =~ ^[1-9][0-9]*$ ]] || return 125
	record="$(ps -o pid=,lstart=,ppid=,pgid=,sess=,state=,command= -p "$pid" 2>/dev/null | awk '
		NF >= 10 {
			pid=$1; start=$2 " " $3 " " $4 " " $5 " " $6
			ppid=$7; pgid=$8; sid=$9; state=$10; command=""
			for (index=11; index<=NF; index++) command=command (command ? " " : "") $index
			print pid "\t" start "\t" ppid "\t" pgid "\t" sid "\t" state "\t" command
			exit
		}')"
	[[ "$record" != *$'\n'* && "$record" =~ ^[1-9][0-9]*$'\t'[^$'\t']+$'\t'[1-9][0-9]*$'\t'[1-9][0-9]*$'\t'[1-9][0-9]*$'\t'[^$'\t']+$'\t'[^$'\t']+$ ]] || return 125
	printf '%s\n' "$record"
}

record_owned_process() {
	local prefix="$1" pid="$2" expected_parent="${3:-$harness_pid}"
	local expected_generation="${4:-}" expected_role="${5:-}" registry_mode="${6:-wait}"
	local sample_record sample_pid sample_start sample_parent sample_group sample_sid sample_state sample_command previous_tuple="" sample_tuple=""
	[[ "$pid" =~ ^[1-9][0-9]*$ && "$expected_parent" =~ ^[1-9][0-9]*$ ]] || return 125
	if [[ -n "$expected_generation" || -n "$expected_role" ]]; then
		[[ "$expected_generation" =~ ^[0-9a-f]{32}$ && -n "$expected_role" ]] || return 125
	fi
	for _stable_try in $(seq 1 200); do
		sample_record="$(capture_owned_process_sample "$pid" 2>/dev/null || true)"
		IFS=$'\t' read -r sample_pid sample_start sample_parent sample_group sample_sid sample_state sample_command <<<"$sample_record"
		sample_tuple="$sample_start|$sample_parent|$sample_group|$sample_sid|$sample_command"
		if [[ "$sample_pid" == "$pid" && "$sample_parent" =~ ^[1-9][0-9]*$ && "$sample_group" =~ ^[1-9][0-9]*$ && "$sample_sid" =~ ^[1-9][0-9]*$ \
			&& -n "$sample_start" && -n "$sample_command" && -n "$sample_state" && "$sample_state" != Z* \
			&& "$sample_parent" == "$expected_parent" \
			&& "$sample_tuple" == "$previous_tuple" ]]; then
			printf -v "${prefix}_start" '%s' "$sample_start"
			printf -v "${prefix}_parent" '%s' "$sample_parent"
			printf -v "${prefix}_group" '%s' "$sample_group"
			printf -v "${prefix}_sid" '%s' "$sample_sid"
				printf -v "${prefix}_state" '%s' "$sample_state"
				printf -v "${prefix}_command" '%s' "$sample_command"
				local registered_generation registered_role
				if [[ -n "$expected_generation" ]]; then
					registered_generation="$expected_generation"
					registered_role="$expected_role"
				else
					registered_generation="$(python3 -c 'import secrets; print(secrets.token_hex(16))')"
					registered_role="$prefix"
				fi
				[[ "$registered_generation" =~ ^[0-9a-f]{32}$ && -n "$registered_role" ]] || return 125
				printf -v "${prefix}_generation" '%s' "$registered_generation"
				printf -v "${prefix}_role" '%s' "$registered_role"
				if [[ "$registry_mode" == "wait" ]]; then
					if [[ -n "$expected_generation" ]]; then
						# The direct child was published to the pending spawn
						# ledger immediately after `$!`.  Upgrade that same
						# durable row only after two stable process samples.
						owned_wait_registry_transition \
							"$pid" "$registered_generation" "$registered_role" \
							@pending pending "$sample_start" pending || return 125
					else
						owned_wait_registry_add_pending \
							"$pid" "$registered_generation" "$registered_role" || return 125
						owned_wait_registry_transition \
							"$pid" "$registered_generation" "$registered_role" \
							@pending pending "$sample_start" pending || return 125
					fi
				elif [[ "$registry_mode" != "no-wait" ]]; then
					return 125
				fi
				return 0
		fi
		previous_tuple="$sample_tuple"
		sleep 0.01
    done
    return 125
}

wait_owned_child_for_prefix() {
	local prefix="$1" pid="$2" generation_var="${prefix}_generation" role_var="${prefix}_role" start_var="${prefix}_start"
	local generation="${!generation_var:-}" role="${!role_var:-$prefix}" start="${!start_var:-}"
	[[ -n "$generation" && -n "$role" && -n "$start" ]] || return 125
	wait_owned_child_once "$pid" "$generation" "$role" "$start"
}

record_harness_process() {
	local pid="$1" sample_record sample_pid sample_start sample_parent sample_group sample_sid sample_command sample_state previous_tuple="" sample_tuple
	[[ "$pid" =~ ^[1-9][0-9]*$ ]] || return 125
    for _stable_try in $(seq 1 200); do
		sample_record="$(capture_owned_process_sample "$pid" 2>/dev/null || true)"
		IFS=$'\t' read -r sample_pid sample_start sample_parent sample_group sample_sid sample_state sample_command <<<"$sample_record"
		sample_tuple="$sample_start|$sample_parent|$sample_group|$sample_sid|$sample_command"
		if [[ "$sample_pid" == "$pid" && "$sample_parent" =~ ^[1-9][0-9]*$ && "$sample_group" =~ ^[1-9][0-9]*$ && "$sample_sid" =~ ^[1-9][0-9]*$ \
			&& -n "$sample_start" && -n "$sample_command" && -n "$sample_state" && "$sample_state" != Z* \
			&& "$sample_tuple" == "$previous_tuple" ]]; then
            harness_start="$sample_start"
            harness_parent="$sample_parent"
            harness_group="$sample_group"
            harness_sid="$sample_sid"
            harness_command="$sample_command"
            harness_state="$sample_state"
            return 0
		fi
		previous="$sample_start"
		previous_tuple="$sample_tuple"
        sleep 0.01
    done
    return 125
}

record_context_process() {
	local prefix="$1" pid="$2" expected_parent="$3"
	record_owned_process "$prefix" "$pid" "$expected_parent" "" "" no-wait || return 125
	printf -v "${prefix}_pid" '%s' "$pid"
}

assert_recorded_process_context() {
	local prefix="$1" pid_var="${prefix}_pid" start_var="${prefix}_start" parent_var="${prefix}_parent"
	local group_var="${prefix}_group" sid_var="${prefix}_sid" state_var="${prefix}_state" command_var="${prefix}_command"
	local pid="${!pid_var}" expected_start="${!start_var}" expected_parent="${!parent_var}"
	local expected_group="${!group_var}" expected_sid="${!sid_var}" _expected_state="${!state_var}" expected_command="${!command_var}"
	local current_start current_parent current_group current_sid current_state current_command
	[[ "$pid" =~ ^[1-9][0-9]*$ && -n "$expected_start" && -n "$expected_command" ]] || return 125
	current_start="$(ps -o lstart= -p "$pid" 2>/dev/null | sed 's/[[:space:]][[:space:]]*/ /g;s/^ *//;s/ *$//')" || return 125
	current_parent="$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')" || return 125
	current_group="$(ps -o pgid= -p "$pid" 2>/dev/null | tr -d ' ')" || return 125
	current_sid="$(ps -o sess= -p "$pid" 2>/dev/null | tr -d ' ')" || return 125
	current_state="$(ps -o state= -p "$pid" 2>/dev/null | tr -d ' ')" || return 125
	current_command="$(ps -o command= -p "$pid" 2>/dev/null | sed 's/^ *//;s/[[:space:]][[:space:]]*/ /g;s/ *$//')" || return 125
	[[ "$current_start" == "$expected_start" && "$current_parent" == "$expected_parent" \
		&& "$current_group" == "$expected_group" && "$current_sid" == "$expected_sid" \
		&& -n "$current_state" && "$current_state" != Z* \
		&& "$current_command" == "$expected_command" ]]
}

assert_owned_group_gone() {
    local pid="$1" group="$2"
    [[ "$pid" =~ ^[0-9]+$ && "$group" =~ ^[0-9]+$ ]] || return 125
    scan_owned_group_members "$group"
}

assert_owned_process_identity() {
	local pid="$1" expected_start="$2" expected_group="$3" expected_parent="$4" expected_sid="$5" expected_command="$6"
	assert_owned_leader_portable "$pid" "$expected_start" "$expected_group" "$expected_parent" "$expected_sid" "$expected_command"
}

assert_target_tuple() {
    local expected_content="${5:-old evidence}"
    python3 - "$1" "$2" "$3" "$4" "$expected_content" "${target_hold_fd:-}" <<'PY'
import os
import stat
import sys
from pathlib import Path

path, expected_identity, expected_mode, expected_nlink, expected_content, held_fd = sys.argv[1:]
path = Path(path)
parent_fd = os.open(path.parent, os.O_RDONLY | getattr(os, "O_DIRECTORY", 0)
                    | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0)
                    | getattr(os, "O_CLOEXEC", 0))
fd = -1
try:
    if held_fd:
        fd = os.dup(int(held_fd))
    else:
        fd = os.open(path.name, os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0)
                     | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_CLOEXEC", 0), dir_fd=parent_fd)
    value = os.fstat(fd)
    path_value = os.stat(path.name, dir_fd=parent_fd, follow_symlinks=False)
    assert stat.S_ISREG(value.st_mode) and value.st_uid == os.getuid()
    assert f"{value.st_dev}:{value.st_ino}" == expected_identity
    assert (value.st_dev, value.st_ino) == (path_value.st_dev, path_value.st_ino)
    assert stat.S_IMODE(value.st_mode) == int(expected_mode, 8)
    assert value.st_nlink == int(expected_nlink) == path_value.st_nlink
    assert os.pread(fd, 4096, 0) == (expected_content + "\n").encode()
finally:
    if fd >= 0:
        os.close(fd)
    os.close(parent_fd)
PY
}

signal_owned_and_assert_held_target() {
	local signal_name="$1" pid="$2" path="$3" identity="$4" mode="$5" nlink="$6"
	local content="${7:-old evidence}"
	[[ "$signal_name" == TERM || "$signal_name" == HUP || "$signal_name" == INT ]] || return 125
	kill -s "$signal_name" "$pid" || return 125
	# Deliberately the first operation after delivery: the held descriptor and
	# pathname must still name the exact target tuple.
	assert_target_tuple "$path" "$identity" "$mode" "$nlink" "$content"
}

portable_group_authorize_samples() {
    local leader="$1" expected_start="$2" expected_group="$3" expected_parent="$4" before="$5" after="$6" reject_extra="$7" snapshot="$8"
    python3 - "$leader" "$expected_start" "$expected_group" "$expected_parent" "$before" "$after" "$reject_extra" "$snapshot" <<'PY'
import sys

leader, expected_start, expected_group, expected_parent, before, after, reject_extra, snapshot = sys.argv[1:]
if not (leader.isdigit() and int(leader) > 0 and expected_group.isdigit() and int(expected_group) > 0
        and expected_parent.isdigit() and int(expected_parent) > 0
        and expected_start and before == expected_start and after == expected_start):
    raise SystemExit(125)
leader_present = False
for raw in snapshot.splitlines():
    fields = raw.strip().split()
    if len(fields) != 4:
        raise SystemExit(125)
    pid, ppid, group, state = fields
    if not (pid.isdigit() and int(pid) > 0 and ppid.isdigit() and int(ppid) > 0 and group.isdigit() and int(group) > 0):
        raise SystemExit(125)
    if group != expected_group:
        continue
    if not state or state.startswith("Z"):
        raise SystemExit(125)
    if pid == leader:
        leader_present = True
        if pid != group or ppid != expected_parent:
            raise SystemExit(125)
    elif reject_extra == "1":
        raise SystemExit(125)
if not leader_present:
    raise SystemExit(125)
PY
}

assert_owned_leader_portable() {
	local pid="$1" start="$2" group="$3" parent="$4" sid="$5" expected_command="${6:-}" before after snapshot current_sid current_state current_command
	[[ "$pid" =~ ^[1-9][0-9]*$ && "$group" =~ ^[1-9][0-9]*$ && "$parent" =~ ^[1-9][0-9]*$ && "$sid" =~ ^[1-9][0-9]*$ ]] || return 125
	before="$(ps -o lstart= -p "$pid" 2>/dev/null | sed 's/[[:space:]][[:space:]]*/ /g;s/^ *//;s/ *$//')" || return 125
	current_sid="$(ps -o sess= -p "$pid" 2>/dev/null | tr -d ' ')" || return 125
	current_state="$(ps -o state= -p "$pid" 2>/dev/null | tr -d ' ')" || return 125
	current_command="$(ps -o command= -p "$pid" 2>/dev/null | sed 's/^ *//;s/[[:space:]][[:space:]]*/ /g;s/ *$//')" || return 125
	[[ "$current_sid" == "$sid" && -n "$current_state" && "$current_state" != Z* && -n "$current_command" ]] || return 125
	[[ -z "$expected_command" || "$current_command" == "$expected_command" ]] || return 125
	snapshot="$(ps -Ao pid=,ppid=,pgid=,state=)" || return 125
    after="$(ps -o lstart= -p "$pid" 2>/dev/null | sed 's/[[:space:]][[:space:]]*/ /g;s/^ *//;s/ *$//')" || return 125
    portable_group_authorize_samples "$pid" "$start" "$group" "$parent" "$before" "$after" 0 "$snapshot"
}

assert_owned_group_snapshot() {
    local pid="$1" start="$2" group="$3" parent="$4" _command="$5" sid="$6" before after snapshot
    [[ "$pid" =~ ^[0-9]+$ && "$group" =~ ^[0-9]+$ && "$sid" =~ ^[0-9]+$ ]] || return 125
    before="$(ps -o lstart= -p "$pid" 2>/dev/null | sed 's/[[:space:]][[:space:]]*/ /g;s/^ *//;s/ *$//')" || return 125
    snapshot="$(ps -Ao pid=,ppid=,pgid=,state=)" || return 125
    after="$(ps -o lstart= -p "$pid" 2>/dev/null | sed 's/[[:space:]][[:space:]]*/ /g;s/^ *//;s/ *$//')" || return 125
    portable_group_authorize_samples "$pid" "$start" "$group" "$parent" "$before" "$after" 1 "$snapshot"
}

scan_owned_group_members() {
    local group="$1" snapshot
    [[ "$group" =~ ^[0-9]+$ ]] || return 125
    snapshot="$(ps -Ao pid=,pgid=,state=)" || return 125
    python3 - "$group" "$snapshot" <<'PY'
import sys

group = sys.argv[1]
found = False
for raw in sys.argv[2].splitlines():
    fields = raw.strip().split()
    if len(fields) != 3:
        raise SystemExit(125)
    pid, pgid, state = fields
    if not (pid.isdigit() and pgid.isdigit() and state):
        raise SystemExit(125)
    if pgid == group:
        found = True
raise SystemExit(1 if found else 0)
PY
}

wait_for_owned_group_gone() {
    local group="$1" scan_rc
    for _scan_wait in $(seq 1 100); do
        set +e
        scan_owned_group_members "$group"
        scan_rc=$?
        set -e
        case "$scan_rc" in
            0) return 0 ;;
            1) sleep 0.02 ;;
            *) return 125 ;;
        esac
    done
    return 125
}

wait_owned_child_once() {
	local pid="$1" generation="$2" role="$3" start="$4" wait_status wait_key row
	local registered_pid registered_generation registered_role registered_start registered_state
	local matched=0
	local -a fields
	if [[ ! "$pid" =~ ^[1-9][0-9]*$ || ! "$generation" =~ ^[0-9a-f]{32}$ \
		|| -z "$role" || -z "$start" ]]; then
		owned_wait_status="invalid"
		return 125
	fi
	while IFS= read -r row; do
		[[ -n "$row" ]] || continue
		IFS=$'\t' read -r -a fields <<<"$row"
		[[ "${#fields[@]}" == "5" ]] || {
			owned_wait_status="invalid"
			return 125
		}
		if [[ "${fields[0]}" == "$pid" && "${fields[1]}" == "$generation" ]]; then
			[[ "$matched" == "0" ]] || {
				owned_wait_status="invalid"
				return 125
			}
			registered_pid="${fields[0]}"
			registered_generation="${fields[1]}"
			registered_role="${fields[2]}"
			registered_start="${fields[3]}"
			registered_state="${fields[4]}"
			matched=1
		fi
	done <<<"$owned_wait_registry"
	[[ "$matched" == "1" && "$registered_pid" == "$pid" \
		&& "$registered_generation" == "$generation" \
		&& "$registered_role" == "$role" && "$registered_start" == "$start" \
		&& ( "$registered_state" == "pending" || "$registered_state" == "in_progress" \
			|| "$registered_state" == "completed" ) ]] || {
		owned_wait_status="invalid"
		return 125
	}
	wait_key="$generation|$role|$pid|$start"
	if [[ "$registered_state" == "completed" ]]; then
		owned_wait_status="duplicate"
		return 125
	fi
	owned_wait_os_active=1
	if [[ "$registered_state" == "pending" ]]; then
		owned_wait_registry_transition \
			"$pid" "$generation" "$role" "$start" pending "$start" in_progress || {
			owned_wait_status="invalid"
			owned_wait_os_active=0
			return 125
		}
		case " $owned_wait_pending_keys " in
			*" $wait_key "*) owned_wait_status="invalid"; owned_wait_os_active=0; return 125 ;;
		esac
		owned_wait_pending_keys+=" $wait_key"
	else
		# Only a signal trap may re-enter an in-progress OS wait.  The key is
		# retained before, during, and after the interrupted wait boundary.
		case " $owned_wait_pending_keys " in
			*" $wait_key "*) ;;
			*) owned_wait_status="invalid"; owned_wait_os_active=0; return 125 ;;
		esac
	fi
	if [[ -n "$deferred_contract_status" ]]; then
		local deferred_status="$deferred_contract_status"
		deferred_contract_signal=""
		deferred_contract_status=""
		owned_wait_os_active=0
		if [[ "$owned_wait_static_trap_return" == "1" ]]; then
			owned_wait_status=interrupted
			return 125
		fi
		exit "$deferred_status"
	fi
	if wait "$pid"; then
		wait_status=0
	else
		wait_status=$?
	fi
	owned_wait_status="$wait_status"
	if [[ "$wait_status" == "129" || "$wait_status" == "130" || "$wait_status" == "143" ]] \
		&& [[ -n "$deferred_contract_status" ]] \
		&& kill -0 "$pid" 2>/dev/null; then
		local wait_state deferred_status="$deferred_contract_status"
		wait_state="$(ps -o state= -p "$pid" 2>/dev/null | tr -d ' ')"
		if [[ -z "$wait_state" ]]; then
			owned_wait_status="invalid"
			owned_wait_os_active=0
			return 125
		fi
		# Keep the exact in-progress publication.  Production exits into
		# the EXIT trap, which terminates as needed and re-enters this same
		# registered child once; the static fixture returns at this edge.
		deferred_contract_signal=""
		deferred_contract_status=""
		owned_wait_os_active=0
		if [[ "$owned_wait_static_trap_return" == "1" ]]; then
			owned_wait_status=interrupted
			return 125
		fi
		exit "$deferred_status"
	fi
	if [[ "$wait_status" == "127" ]]; then
		# Unknown reaping is an infrastructure failure.  Retain the
		# in-progress row so cleanup cannot mistake it for a completed child.
		owned_wait_os_active=0
		return 125
	fi
	if [[ "$wait_status" == "129" || "$wait_status" == "130" || "$wait_status" == "143" ]] \
		&& kill -0 "$pid" 2>/dev/null; then
		local wait_state
		wait_state="$(ps -o state= -p "$pid" 2>/dev/null | tr -d ' ')"
		if [[ -n "$wait_state" && "$wait_state" != Z* ]]; then
			owned_wait_registry_transition \
				"$pid" "$generation" "$role" "$start" in_progress "$start" pending || {
				owned_wait_status="invalid"
				owned_wait_os_active=0
				return 125
			}
			owned_wait_pending_keys="${owned_wait_pending_keys/ $wait_key/}"
			owned_wait_os_active=0
			owned_wait_status=interrupted
			return 125
		fi
	fi
	owned_wait_registry_transition \
		"$pid" "$generation" "$role" "$start" in_progress "$start" completed || {
		owned_wait_status="invalid"
		owned_wait_os_active=0
		return 125
	}
	owned_wait_pending_keys="${owned_wait_pending_keys/ $wait_key/}"
	case " $owned_wait_complete_keys " in
		*" $wait_key "*) owned_wait_status="invalid"; owned_wait_os_active=0; return 125 ;;
	esac
	owned_wait_complete_keys+=" $wait_key"
	owned_wait_count=$((owned_wait_count + 1))
	owned_wait_os_active=0
	if [[ "$pending_child_pid" == "$pid" ]]; then
		pending_child_pid=""
		pending_child_generation=""
		pending_child_nonce=""
		pending_child_role=""
		pending_child_stage_gate=""
		pending_child_early_gate=""
		pending_child_parent_record=""
	fi
	if [[ -n "$deferred_contract_signal" ]]; then
		local deferred_status="$deferred_contract_status"
		deferred_contract_signal=""
		deferred_contract_status=""
		exit "$deferred_status"
	fi
	return "$wait_status"
}

wait_owned_child_registered() {
	local pid="$1" row registered_pid="" generation="" role="" start="" state="" matched=0
	local -a fields
	while IFS= read -r row; do
		[[ -n "$row" ]] || continue
		IFS=$'\t' read -r -a fields <<<"$row"
		[[ "${#fields[@]}" == "5" ]] || return 125
		if [[ "${fields[0]}" == "$pid" && "${fields[4]}" != "completed" ]]; then
			[[ "$matched" == "0" ]] || return 125
			registered_pid="${fields[0]}"
			generation="${fields[1]}"
			role="${fields[2]}"
			start="${fields[3]}"
			state="${fields[4]}"
			matched=1
		fi
	done <<<"$owned_wait_registry"
	[[ "$matched" == "1" && "$registered_pid" == "$pid" \
		&& "$generation" =~ ^[0-9a-f]{32}$ && -n "$role" \
		&& ( "$state" == "pending" || "$state" == "in_progress" ) ]] || return 125
	[[ -n "$start" ]] || return 125
	wait_owned_child_once "$pid" "$generation" "$role" "$start"
}

wait_owned_child_status_ok() {
	local result pid="$1" row completed=0 active=0
	local -a fields
	while IFS= read -r row; do
		[[ -n "$row" ]] || continue
		IFS=$'\t' read -r -a fields <<<"$row"
		[[ "${#fields[@]}" == "5" ]] || return 125
		if [[ "${fields[0]}" == "$pid" && "${fields[4]}" == "completed" ]]; then
			completed=$((completed + 1))
		elif [[ "${fields[0]}" == "$pid" \
			&& ( "${fields[4]}" == "pending" || "${fields[4]}" == "in_progress" ) ]]; then
			active=$((active + 1))
		fi
	done <<<"$owned_wait_registry"
	if [[ "$active" == "0" && "$completed" -ge 1 ]]; then
		return 0
	fi
	[[ "$active" == "1" ]] || return 125
	if wait_owned_child_registered "$pid"; then
		return 0
	fi
	result="$?"
	[[ "$owned_wait_status" != "127" && "$owned_wait_status" != "invalid" && "$owned_wait_status" != "duplicate" \
		&& "$owned_wait_status" != "pending" && "$owned_wait_status" != "interrupted" ]]
}

consume_owned_wait_after_external_reap() {
	local pid="$1" generation="$2" role="$3" start="$4" status="$5"
	local row registered_pid="" registered_generation="" registered_role="" registered_start="" registered_state="" wait_key matched=0
	local -a fields
	[[ "$pid" =~ ^[1-9][0-9]*$ && "$generation" =~ ^[0-9a-f]{32}$ \
		&& -n "$role" && -n "$start" && "$status" =~ ^[0-9]+$ ]] || return 125
	while IFS= read -r row; do
		[[ -n "$row" ]] || continue
		IFS=$'\t' read -r -a fields <<<"$row"
		[[ "${#fields[@]}" == "5" ]] || return 125
		if [[ "${fields[0]}" == "$pid" && "${fields[1]}" == "$generation" ]]; then
			[[ "$matched" == "0" ]] || return 125
			registered_pid="${fields[0]}"
			registered_generation="${fields[1]}"
			registered_role="${fields[2]}"
			registered_start="${fields[3]}"
			registered_state="${fields[4]}"
			matched=1
		fi
	done <<<"$owned_wait_registry"
	[[ "$matched" == "1" && "$registered_pid" == "$pid" \
		&& "$registered_generation" == "$generation" \
		&& "$registered_role" == "$role" && "$registered_start" == "$start" \
		&& "$registered_state" == "pending" ]] || return 125
	wait_key="$generation|$role|$pid|$start"
	case " $owned_wait_pending_keys $owned_wait_complete_keys " in
		*" $wait_key "*) return 125 ;;
	esac
	owned_wait_registry_transition \
		"$pid" "$generation" "$role" "$start" pending "$start" completed || return 125
	owned_wait_complete_keys+=" $wait_key"
	owned_wait_count=$((owned_wait_count + 1))
	owned_wait_status="$status"
	[[ "$pending_child_pid" != "$pid" ]] || {
		pending_child_pid=""
		pending_child_generation=""
		pending_child_nonce=""
		pending_child_role=""
		pending_child_stage_gate=""
		pending_child_early_gate=""
		pending_child_parent_record=""
	}
}

terminate_owned() {
	local pid="$1" start="$2" group="$3" parent="$4" _command="$5" sid="$6" skip_group="${7:-0}" current_state
	[[ "$pid" =~ ^[1-9][0-9]*$ && "$group" =~ ^[1-9][0-9]*$ && "$parent" =~ ^[1-9][0-9]*$ && "$sid" =~ ^[1-9][0-9]*$ ]] || return 125
    if ! kill -0 "$pid" 2>/dev/null; then
		wait_owned_child_status_ok "$pid" 2>/dev/null || return 125
		[[ "$skip_group" == "1" ]] || wait_for_owned_group_gone "$group"
        return $?
    fi
	assert_owned_leader_portable "$pid" "$start" "$group" "$parent" "$sid" "$_command" || return 125
	assert_recorded_process_context harness || return 125
	[[ -z "$ancestor_pid" ]] || assert_recorded_process_context ancestor || return 125
	kill -TERM "$pid" 2>/dev/null || return 125
    for _wait in $(seq 1 100); do
        if ! kill -0 "$pid" 2>/dev/null; then
			wait_owned_child_status_ok "$pid" 2>/dev/null || return 125
			[[ "$skip_group" == "1" ]] || wait_for_owned_group_gone "$group"
            return $?
        fi
        current_state="$(ps -o state= -p "$pid" 2>/dev/null | tr -d ' ')"
        [[ -n "$current_state" ]] || return 125
        if [[ "$current_state" == Z* ]]; then
			wait_owned_child_status_ok "$pid" 2>/dev/null || return 125
			[[ "$skip_group" == "1" ]] || wait_for_owned_group_gone "$group"
            return $?
        fi
        sleep 0.02
    done
	assert_owned_leader_portable "$pid" "$start" "$group" "$parent" "$sid" "$_command" || return 125
	assert_recorded_process_context harness || return 125
	[[ -z "$ancestor_pid" ]] || assert_recorded_process_context ancestor || return 125
	kill -KILL "$pid" 2>/dev/null || return 125
    for _kill_wait in $(seq 1 100); do
        if ! kill -0 "$pid" 2>/dev/null; then
			wait_owned_child_status_ok "$pid" 2>/dev/null || return 125
			[[ "$skip_group" == "1" ]] || wait_for_owned_group_gone "$group"
            return $?
        fi
        current_state="$(ps -o state= -p "$pid" 2>/dev/null | tr -d ' ')"
        [[ -n "$current_state" ]] || return 125
        if [[ "$current_state" == Z* ]]; then
			wait_owned_child_status_ok "$pid" 2>/dev/null || return 125
			[[ "$skip_group" == "1" ]] || wait_for_owned_group_gone "$group"
            return $?
        fi
        sleep 0.02
    done
    return 125
}

survivor_identity_matches() {
	local pid="$1" start="$2" parent="$3" group="$4" sid="$5" command="$6"
	local current_start current_parent current_group current_sid current_state current_command
	current_start="$(ps -o lstart= -p "$pid" 2>/dev/null | sed 's/[[:space:]][[:space:]]*/ /g;s/^ *//;s/ *$//')" || return 1
	current_parent="$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')" || return 1
	current_group="$(ps -o pgid= -p "$pid" 2>/dev/null | tr -d ' ')" || return 1
	current_sid="$(ps -o sess= -p "$pid" 2>/dev/null | tr -d ' ')" || return 1
	current_state="$(ps -o state= -p "$pid" 2>/dev/null | tr -d ' ')" || return 1
	current_command="$(ps -o command= -p "$pid" 2>/dev/null | sed 's/^ *//;s/[[:space:]][[:space:]]*/ /g;s/ *$//')" || return 1
	[[ "$current_start" == "$start" && ( "$current_parent" == "$parent" || "$current_parent" == "1" ) \
		&& "$current_group" == "$group" && "$current_sid" == "$sid" \
		&& "$current_state" != Z* && -n "$current_command" && "$current_command" == "$command" ]]
}


terminate_survivor_owned() {
	local pid="$1" start="$2" parent="$3" group="$4" sid="$5" command="$6" generation="$7" role="$8"
	[[ "$pid" =~ ^[1-9][0-9]*$ && "$group" =~ ^[1-9][0-9]*$ && "$sid" =~ ^[1-9][0-9]*$ ]] || return 125
	[[ "$generation" =~ ^[0-9a-f]{32}$ && "$role" == "sleep" ]] || return 125
	if ! kill -0 "$pid" 2>/dev/null; then
		wait_for_owned_group_gone "$group" || return 125
		return 0
	fi
	survivor_identity_matches "$pid" "$start" "$parent" "$group" "$sid" "$command" || return 125
	kill -TERM "$pid" 2>/dev/null || return 125
	for _survivor_wait in $(seq 1 100); do
		if ! kill -0 "$pid" 2>/dev/null; then
			wait_for_owned_group_gone "$group"
			return $?
		fi
		sleep 0.02
	done
	survivor_identity_matches "$pid" "$start" "$parent" "$group" "$sid" "$command" || return 125
	kill -KILL "$pid" 2>/dev/null || return 125
	for _survivor_kill_wait in $(seq 1 100); do
		if ! kill -0 "$pid" 2>/dev/null; then
			wait_for_owned_group_gone "$group"
			return $?
		fi
		sleep 0.02
	done
	return 125
}

cleanup_unverified_child() {
    local pid="$pending_child_pid" path current_parent current_state cleanup_failed=0 ready_to_wait=0
    [[ -n "$pid" ]] || return 0
	for path in "$pending_child_stage_gate" "$pending_child_early_gate"; do
		[[ -n "$path" ]] || continue
		if [[ -L "$path" ]]; then
			cleanup_failed=1
		elif [[ -e "$path" && ! -f "$path" ]]; then
			cleanup_failed=1
		fi
    done
    if [[ -n "$pending_child_parent_record" && -e "$pending_child_parent_record" ]]; then
        if ! python3 - "$pending_child_parent_record" "$harness_pid" <<'PY'
import os
import stat
import sys
from pathlib import Path

path = Path(sys.argv[1])
expected = (sys.argv[2] + "\n").encode()
nofollow = getattr(os, "O_NOFOLLOW", 0)
nonblock = getattr(os, "O_NONBLOCK", 0)
cloexec = getattr(os, "O_CLOEXEC", 0)
parent_fd = os.open(path.parent, os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | nofollow | nonblock | cloexec)
fd = -1
try:
    fd = os.open(path.name, os.O_RDONLY | nofollow | nonblock | cloexec, dir_fd=parent_fd)
    value = os.fstat(fd)
    current = os.stat(path.name, dir_fd=parent_fd, follow_symlinks=False)
    if (not stat.S_ISREG(value.st_mode) or value.st_uid != os.getuid()
            or stat.S_IMODE(value.st_mode) != 0o600 or value.st_nlink != 1
            or (value.st_dev, value.st_ino) != (current.st_dev, current.st_ino)
            or current.st_nlink != 1 or os.read(fd, 128) != expected):
        raise SystemExit(125)
	    # Verification is deliberately separate from retirement.  The parent
	    # must reap the direct child before this exact record is retired.
finally:
    if fd >= 0:
        os.close(fd)
    os.close(parent_fd)
PY
        then
            cleanup_failed=1
        fi
    elif [[ -L "$pending_child_parent_record" ]]; then
        cleanup_failed=1
    fi
    if kill -0 "$pid" 2>/dev/null; then
        current_parent="$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')"
        current_state="$(ps -o state= -p "$pid" 2>/dev/null | tr -d ' ')"
	        if [[ "$current_parent" != "$harness_pid" || -z "$current_state" ]]; then
	            cleanup_failed=1
	            current_state="UNVERIFIED"
	        fi
	        if [[ "$current_state" != Z* ]]; then
	            if [[ "$current_state" == "UNVERIFIED" ]]; then
	                cleanup_failed=1
	            elif ! kill -TERM "$pid" 2>/dev/null; then
	                cleanup_failed=1
	            fi
            for _wait in $(seq 1 100); do
				if ! kill -0 "$pid" 2>/dev/null; then
					ready_to_wait=1
                    break
                fi
                current_parent="$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')"
                current_state="$(ps -o state= -p "$pid" 2>/dev/null | tr -d ' ')"
	                if [[ "$current_parent" != "$harness_pid" || -z "$current_state" ]]; then
	                    cleanup_failed=1
	                    break
	                fi
	                    if [[ "$current_state" == Z* ]]; then
						ready_to_wait=1
						break
					fi
                sleep 0.02
            done
            if kill -0 "$pid" 2>/dev/null; then
                current_parent="$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')"
                current_state="$(ps -o state= -p "$pid" 2>/dev/null | tr -d ' ')"
	                if [[ "$current_parent" == "$harness_pid" && -n "$current_state" && "$current_state" != Z* ]]; then
	                    if ! kill -KILL "$pid" 2>/dev/null; then
	                        cleanup_failed=1
	                    fi
	                else
	                    cleanup_failed=1
	                fi
                for _kill_wait in $(seq 1 100); do
					if ! kill -0 "$pid" 2>/dev/null; then
						ready_to_wait=1
                        break
                    fi
                    current_parent="$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')"
                    current_state="$(ps -o state= -p "$pid" 2>/dev/null | tr -d ' ')"
	                    if [[ "$current_parent" != "$harness_pid" || -z "$current_state" ]]; then
	                        cleanup_failed=1
	                        break
	                    fi
	                    if [[ "$current_state" == Z* ]]; then
						ready_to_wait=1
						break
					fi
                    sleep 0.02
                done
            fi
        fi
    else
		ready_to_wait=1
    fi
	if [[ "$ready_to_wait" != "1" && "$current_state" != Z* ]]; then
		return 125
	fi
	ready_to_wait=1
	wait_owned_child_status_ok "$pid" 2>/dev/null || return 125
	if [[ "$cleanup_failed" == "0" ]]; then
		for path in "$pending_child_stage_gate" "$pending_child_early_gate"; do
			[[ -n "$path" ]] || continue
			if [[ -L "$path" ]]; then
				cleanup_failed=1
			elif [[ -e "$path" ]]; then
				if [[ ! -f "$path" ]] || ! unlink "$path"; then
					cleanup_failed=1
				fi
			fi
		done
		if [[ -n "$pending_child_parent_record" && -e "$pending_child_parent_record" && ! -L "$pending_child_parent_record" ]]; then
			if ! python3 - "$pending_child_parent_record" "$harness_pid" <<'PY'
import os
import stat
import sys
from pathlib import Path

path = Path(sys.argv[1])
expected = (sys.argv[2] + "\n").encode()
flags = os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_CLOEXEC", 0)
parent_fd = os.open(path.parent, flags | getattr(os, "O_DIRECTORY", 0))
fd = -1
try:
    fd = os.open(path.name, flags, dir_fd=parent_fd)
    value = os.fstat(fd)
    current = os.stat(path.name, dir_fd=parent_fd, follow_symlinks=False)
    if (not stat.S_ISREG(value.st_mode) or value.st_uid != os.getuid()
            or stat.S_IMODE(value.st_mode) != 0o600 or value.st_nlink != 1
            or (value.st_dev, value.st_ino) != (current.st_dev, current.st_ino)
            or current.st_nlink != 1 or os.read(fd, 128) != expected):
        raise SystemExit(125)
    os.unlink(path.name, dir_fd=parent_fd)
    os.fsync(parent_fd)
finally:
    if fd >= 0:
        os.close(fd)
    os.close(parent_fd)
PY
			then
				cleanup_failed=1
			fi
		elif [[ -L "$pending_child_parent_record" ]]; then
			cleanup_failed=1
		fi
	fi
	if [[ "$cleanup_failed" == "0" ]]; then
		pending_child_pid=""
		pending_child_generation=""
		pending_child_nonce=""
		pending_child_role=""
		pending_child_stage_gate=""
		pending_child_early_gate=""
		pending_child_parent_record=""
	fi
    [[ "$cleanup_failed" == "0" ]]
}
cleanup() {
    local exit_status="$?"
    local cleanup_failed=0
    trap - EXIT HUP INT TERM
    set +e
    if [[ -n "$pending_child_pid" && -z "$old_pid" ]] && ! cleanup_unverified_child; then
        cleanup_failed=1
    fi
	if [[ -n "$old_pid" ]] && ! terminate_owned "$old_pid" "$old_start" "$old_group" "$old_parent" "$old_command" "$old_sid"; then
        cleanup_failed=1
    fi
	if [[ -n "$new_pid" ]] && ! terminate_owned "$new_pid" "$new_start" "$new_group" "$new_parent" "$new_command" "$new_sid"; then
	        cleanup_failed=1
	fi
	if [[ -n "$new_survivor_pid" ]] && ! terminate_survivor_owned "$new_survivor_pid" "$new_survivor_start" "$new_survivor_parent" "$new_survivor_group" "$new_survivor_sid" "$new_survivor_command" "$new_survivor_generation" "$new_survivor_role"; then
		cleanup_failed=1
	fi
	if [[ -n "$fixture_root" ]]; then
		if [[ "$harness_cleanup_allowed" == "1" ]]; then
			if [[ -d "$fixture_root" && ! -L "$fixture_root" ]] && assert_fixture_namespace_clean "$fixture_root"; then
				retire_fixture_root_exact || cleanup_failed=1
			else
				# A missing, renamed, or replaced root is not an empty success state.
				echo "fixture root identity unavailable; retaining evidence: $fixture_root" >&2
				cleanup_failed=1
			fi
		else
			# An un-authorized root is evidence even when its pathname is already
			# absent: missing/renamed/replaced is not a clean success state.
			echo "contract assertions did not authorize harness cleanup; retaining fixture root evidence: $fixture_root" >&2
			cleanup_failed=1
		fi
		[[ ! -e "$fixture_root" && ! -L "$fixture_root" ]] || cleanup_failed=1
	fi
    [[ "$cleanup_failed" == "0" ]] || exit_status=125
    exit "$exit_status"
}
trap cleanup EXIT
trap 'contract_signal_handler HUP 129' HUP
trap 'contract_signal_handler INT 130' INT
trap 'contract_signal_handler TERM 143' TERM
record_harness_process "$harness_pid" || exit 125
harness_recorded_pid="$harness_pid"
ancestor_pid="$(ps -o ppid= -p "$harness_pid" 2>/dev/null | tr -d ' ')"
[[ "$ancestor_pid" =~ ^[1-9][0-9]*$ ]] || exit 125
ancestor_parent="$(ps -o ppid= -p "$ancestor_pid" 2>/dev/null | tr -d ' ')"
[[ "$ancestor_parent" =~ ^[1-9][0-9]*$ ]] || exit 125
record_context_process ancestor "$ancestor_pid" "$ancestor_parent" || exit 125

actual_harness_root_identity_child_fixture() {
	local fixture_case="$1" held_root="$fixture_root.held" assertion_rc replacement_identity=""
	replacement_identity="$(python3 - "$fixture_case" "$fixture_root" "$held_root" "$fixture_parent_inode" "$fixture_root_inode" "$fixture_parent_fd" "$fixture_root_fd" <<'PY'
import os
import stat
import sys
from pathlib import Path

fixture_case, root_name, held_name, expected_parent, expected_root, parent_fd_text, root_fd_text = sys.argv[1:]
if fixture_case not in {"missing", "rename", "replacement"}:
    raise SystemExit(125)
root = Path(root_name)
held = Path(held_name)
parent_fd = int(parent_fd_text)
root_fd = int(root_fd_text)
parent_value = os.fstat(parent_fd)
root_value = os.fstat(root_fd)
current = os.stat(root.name, dir_fd=parent_fd, follow_symlinks=False)
try:
    os.stat(held.name, dir_fd=parent_fd, follow_symlinks=False)
except FileNotFoundError:
    pass
else:
    raise SystemExit(125)
if (
    f"{parent_value.st_dev}:{parent_value.st_ino}" != expected_parent
    or f"{root_value.st_dev}:{root_value.st_ino}" != expected_root
    or (current.st_dev, current.st_ino) != (root_value.st_dev, root_value.st_ino)
    or not stat.S_ISDIR(root_value.st_mode)
    or root_value.st_uid != os.getuid()
):
    raise SystemExit(125)
os.rename(root.name, held.name, src_dir_fd=parent_fd, dst_dir_fd=parent_fd)
if fixture_case == "replacement":
    os.mkdir(root.name, 0o700, dir_fd=parent_fd)
    replacement_fd = os.open(
        root.name,
        os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | getattr(os, "O_NOFOLLOW", 0),
        dir_fd=parent_fd,
    )
    try:
        replacement = os.fstat(replacement_fd)
        replacement_path = os.stat(root.name, dir_fd=parent_fd, follow_symlinks=False)
        if (
            not stat.S_ISDIR(replacement.st_mode)
            or replacement.st_uid != os.getuid()
            or stat.S_IMODE(replacement.st_mode) != 0o700
            or (replacement.st_dev, replacement.st_ino)
            != (replacement_path.st_dev, replacement_path.st_ino)
        ):
            raise SystemExit(125)
        print(f"{replacement.st_dev}:{replacement.st_ino}")
    finally:
        os.close(replacement_fd)
os.fsync(parent_fd)
PY
	)" || return 125
	set +e
	assert_fixture_root_identity
	assertion_rc=$?
	set -e
	[[ "$assertion_rc" == "125" ]] || return 1
	python3 - "$fixture_root" "$held_root" "$fixture_parent_inode" "$fixture_root_inode" "$fixture_parent_fd" "$fixture_root_fd" "$replacement_identity" <<'PY'
import os
import stat
import sys
from pathlib import Path

root_name, held_name, expected_parent, expected_root, parent_fd_text, root_fd_text, replacement_identity = sys.argv[1:]
root = Path(root_name)
held = Path(held_name)
parent_fd = int(parent_fd_text)
root_fd = int(root_fd_text)
parent_value = os.fstat(parent_fd)
root_value = os.fstat(root_fd)
held_value = os.stat(held.name, dir_fd=parent_fd, follow_symlinks=False)
if (
    f"{parent_value.st_dev}:{parent_value.st_ino}" != expected_parent
    or f"{root_value.st_dev}:{root_value.st_ino}" != expected_root
    or (held_value.st_dev, held_value.st_ino) != (root_value.st_dev, root_value.st_ino)
    or not stat.S_ISDIR(root_value.st_mode)
    or root_value.st_uid != os.getuid()
):
    raise SystemExit(125)
if replacement_identity:
    expected_replacement = tuple(int(part) for part in replacement_identity.split(":"))
    replacement_fd = os.open(
        root.name,
        os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | getattr(os, "O_NOFOLLOW", 0),
        dir_fd=parent_fd,
    )
    try:
        replacement = os.fstat(replacement_fd)
        replacement_path = os.stat(root.name, dir_fd=parent_fd, follow_symlinks=False)
        if (
            (replacement.st_dev, replacement.st_ino) != expected_replacement
            or (replacement_path.st_dev, replacement_path.st_ino) != expected_replacement
            or not stat.S_ISDIR(replacement.st_mode)
            or replacement.st_uid != os.getuid()
            or os.listdir(replacement_fd)
        ):
            raise SystemExit(125)
        os.rmdir(root.name, dir_fd=parent_fd)
    finally:
        os.close(replacement_fd)
try:
    os.stat(root.name, dir_fd=parent_fd, follow_symlinks=False)
except FileNotFoundError:
    pass
else:
    raise SystemExit(125)
os.rename(held.name, root.name, src_dir_fd=parent_fd, dst_dir_fd=parent_fd)
os.fsync(parent_fd)
PY
	assert_fixture_root_identity
}

# E6a durable-identity focused layout matrix (all paths are lstat'ed before
# any producer is started; the harness root is not a producer-owned root):
#
# case                  producer root / parent FD       gate/entry parent     proof owner
# root-replacement      /private/tmp/tsuri_title_*      root parent FD        uid,0700,not-symlink
# barrier-replacement   same run root / temp parent FD  same run root         uid,0600,not-symlink
# lock-replacement      same run root / fixture FD      same run root         uid,0600,not-symlink
# precreate-replacement same run root / manifest FD     same run root         uid,0600,not-symlink
# unknown/live          shared harness fixture only    no production gate     snapshot/group scan
#
# Assertions below are deliberately before the producer gates are consumed.
# Harness cleanup is authorized only after each namespace/process assertion.
assert_new_case_root_layout() {
    local root="$1" prefix="$2"
    exec 19<&- 2>/dev/null || true
    exec 20<&- 2>/dev/null || true
    exec 19<"$(dirname "$root")" || return 125
    exec 20<"$root" || return 125
    python3 - "$root" "$prefix" "$(id -u)" <<'PY'
import os
import stat
import sys
from pathlib import Path

root = Path(sys.argv[1])
prefix = sys.argv[2]
uid = int(sys.argv[3])
value = os.lstat(root)
if (
    root.parent != Path("/private/tmp")
    or not root.name.startswith(prefix)
    or not stat.S_ISDIR(value.st_mode)
    or stat.S_IMODE(value.st_mode) != 0o700
    or value.st_uid != uid
    or value.st_nlink < 2
    or root.is_symlink()
):
    raise SystemExit(125)
PY
    new_case_root_parent_inode="$(stat -f '%d:%i' "$(dirname "$root")")" || return 125
    new_case_root_inode="$(stat -f '%d:%i' "$root")" || return 125
}

assert_new_case_root_authority() {
    local root="$1"
    [[ "$new_case_root_parent_inode" =~ ^[0-9]+:[0-9]+$ && "$new_case_root_inode" =~ ^[0-9]+:[0-9]+$ ]] || return 125
    python3 - "$root" "$new_case_root_parent_inode" "$new_case_root_inode" 19 20 <<'PY'
import os
import stat
import sys
from pathlib import Path

root, expected_parent, expected_root, parent_fd_text, root_fd_text = sys.argv[1:]
parent_fd = int(parent_fd_text)
root_fd = int(root_fd_text)
parent_stat = os.fstat(parent_fd)
root_stat = os.fstat(root_fd)
path_stat = os.stat(Path(root).name, dir_fd=parent_fd, follow_symlinks=False)
if (f"{parent_stat.st_dev}:{parent_stat.st_ino}" != expected_parent
        or f"{root_stat.st_dev}:{root_stat.st_ino}" != expected_root
        or (path_stat.st_dev, path_stat.st_ino) != (root_stat.st_dev, root_stat.st_ino)
        or not stat.S_ISDIR(root_stat.st_mode) or stat.S_IMODE(root_stat.st_mode) != 0o700
        or root_stat.st_uid != os.getuid()):
    raise SystemExit(125)
PY
}

assert_new_case_gate_layout() {
    local path="$1" root="$2"
    assert_new_case_root_authority "$root" || return 125
    python3 - "$path" "$root" "$(id -u)" <<'PY'
import os
import stat
import sys
from pathlib import Path

path = Path(sys.argv[1])
root = Path(sys.argv[2])
uid = int(sys.argv[3])
value = os.lstat(path)
if (
    path.parent != root
    or not stat.S_ISREG(value.st_mode)
    or value.st_uid != uid
    or value.st_nlink != 1
    or stat.S_IMODE(value.st_mode) & 0o022
    or path.is_symlink()
):
    raise SystemExit(125)
PY
}

CONTRACT_GATE_VALUE=""
CONTRACT_GATE_STATUS=125
CONTRACT_GATE_CHILD_START=""
CONTRACT_GATE_CHILD_PARENT=""
CONTRACT_GATE_CHILD_GROUP=""

contract_report_gate_failure() {
    local label="$1" child="$2" gate="$3" case_root="$4" reason="$5" status="${6:-125}"
    printf 'gate-diagnostic: label=%s reason=%s child=%s status=%s gate=%s\n' \
        "$label" "$reason" "$child" "$status" "$gate" >&2
    for _log in "$case_root/out" "$case_root/err"; do
        if [[ -f "$_log" && ! -L "$_log" ]]; then
            printf '%s:\n' "$_log" >&2
            /bin/cat "$_log" >&2
        fi
    done
    printf 'gate-namespace:%s:\n' "$case_root" >&2
    python3 - "$case_root" <<'PY' >&2
import os
import stat
import sys
from pathlib import Path

root = Path(sys.argv[1])
if not root.is_dir() or root.is_symlink():
    raise SystemExit(0)
for current, dirs, files in os.walk(root, topdown=True, followlinks=False):
    current_path = Path(current)
    dirs[:] = sorted(dirs)
    files[:] = sorted(files)
    for name in dirs + files:
        path = current_path / name
        try:
            value = os.lstat(path)
        except OSError as exc:
            print(f"{path}\tstat-error:{exc}")
            continue
        kind = "d" if stat.S_ISDIR(value.st_mode) else "l" if stat.S_ISLNK(value.st_mode) else "f" if stat.S_ISREG(value.st_mode) else "?"
        print(f"{path}\t{kind}\t{value.st_dev}:{value.st_ino}\t{value.st_uid}\t{stat.S_IMODE(value.st_mode):04o}\t{value.st_nlink}")
PY
}

contract_gate_child_matches() {
    local child="$1" observed_start observed_parent observed_group
    observed_start="$(ps -o lstart= -p "$child" 2>/dev/null | sed 's/[[:space:]][[:space:]]*/ /g;s/^ *//;s/ *$//' || true)"
    observed_parent="$(ps -o ppid= -p "$child" 2>/dev/null | tr -d ' ' || true)"
    observed_group="$(ps -o pgid= -p "$child" 2>/dev/null | tr -d ' ' || true)"
    [[ -n "$observed_start" && "$observed_start" == "$CONTRACT_GATE_CHILD_START" \
        && "$observed_parent" == "$CONTRACT_GATE_CHILD_PARENT" \
        && "$observed_group" == "$CONTRACT_GATE_CHILD_GROUP" ]]
}

contract_wait_for_gate() {
    local label="$1" child="$2" gate="$3" case_root="$4" wait_try gate_value
    CONTRACT_GATE_VALUE=""
    CONTRACT_GATE_STATUS=125
    CONTRACT_GATE_CHILD_START=""
    CONTRACT_GATE_CHILD_PARENT=""
    CONTRACT_GATE_CHILD_GROUP=""
    if [[ "${CONTRACT_GATE_CHILD_pid:-}" != "$child" ]]; then
        contract_report_gate_failure "$label" "$child" "$gate" "$case_root" identity-capture 125
        return 125
    fi
    CONTRACT_GATE_CHILD_START="${CONTRACT_GATE_CHILD_start:-}"
    CONTRACT_GATE_CHILD_PARENT="${CONTRACT_GATE_CHILD_parent:-}"
    CONTRACT_GATE_CHILD_GROUP="${CONTRACT_GATE_CHILD_group:-}"
    if [[ -z "$CONTRACT_GATE_CHILD_START" || -z "$CONTRACT_GATE_CHILD_PARENT" || -z "$CONTRACT_GATE_CHILD_GROUP" ]]; then
        contract_report_gate_failure "$label" "$child" "$gate" "$case_root" identity-empty 125
        return 125
    fi
    for wait_try in $(seq 1 600); do
        if [[ -s "$gate" && ! -L "$gate" ]]; then
            gate_value="$(<"$gate")"
            if [[ "$gate_value" =~ ^[0-9]+$ ]]; then
                CONTRACT_GATE_VALUE="$gate_value"
                return 0
            fi
            if contract_gate_child_matches "$child"; then
                contract_report_gate_failure "$label" "$child" "$gate" "$case_root" malformed-gate 125
            else
                contract_report_gate_failure "$label" "$child" "$gate" "$case_root" child-identity-changed 125
            fi
            return 125
        fi
        if ! contract_gate_child_matches "$child"; then
            local child_status=125 child_state
            child_state="$(ps -o stat= -p "$child" 2>/dev/null | awk 'NF {print $1; exit}' || true)"
            if [[ -z "$child_state" || "$child_state" == Z* ]]; then
                if wait_owned_child_registered "$child"; then
                    child_status=0
                else
                    child_status=$?
                fi
                CONTRACT_GATE_STATUS="$child_status"
                contract_report_gate_failure "$label" "$child" "$gate" "$case_root" early-exit "$child_status"
            else
                contract_report_gate_failure "$label" "$child" "$gate" "$case_root" child-identity-changed 125
            fi
            return 125
        fi
        sleep 0.02
    done
    contract_report_gate_failure "$label" "$child" "$gate" "$case_root" timeout 125
    return 125
}

if [[ "${TSURI_ATOMIC_MUTEX_CONTRACT_MODE:-}" == "wait_registry_static" ]]; then
	static_wait_generation=0123456789abcdef0123456789abcdef
	static_wait_calls=0
	static_wait_first_status=0

	reset_static_wait_ledger() {
		owned_wait_count=0
		owned_wait_pending_keys=""
		owned_wait_complete_keys=""
		owned_wait_registry=""
		owned_wait_status=""
		deferred_contract_signal=""
		deferred_contract_status=""
		owned_wait_os_active=0
		owned_wait_static_trap_return=1
		static_wait_calls=0
	}

	assert_static_wait_state() {
		local pid="$1" expected_state="$2" expected_start="$3" count
		count="$(printf '%s\n' "$owned_wait_registry" | awk -F '\t' \
			-v pid="$pid" -v generation="$static_wait_generation" \
			-v state="$expected_state" -v start="$expected_start" \
			'$1 == pid && $2 == generation && $4 == start && $5 == state && NF == 5 {count++}
			 END {print count + 0}')"
		[[ "$count" == "1" ]] || return 1
	}

	wait() {
		static_wait_calls=$((static_wait_calls + 1))
		if [[ "$static_wait_calls" == "1" ]]; then
			case "$static_wait_first_status" in
				129) deferred_contract_signal=HUP; deferred_contract_status=129 ;;
				130) deferred_contract_signal=INT; deferred_contract_status=130 ;;
				143) deferred_contract_signal=TERM; deferred_contract_status=143 ;;
			esac
			return "$static_wait_first_status"
		fi
		# The second return represents the re-wait after the trap recorded the
		# signal.  Suppress final signal delivery inside this static fixture.
		deferred_contract_signal=""
		deferred_contract_status=""
		return 0
	}
	kill() {
		[[ "$1" == "-0" && "$2" =~ ^[1-9][0-9]*$ ]]
	}
	ps() {
		printf 'S\n'
	}

	for static_wait_first_status in 129 130 143; do
		reset_static_wait_ledger
		static_pid="$((90000 + static_wait_first_status))"
		owned_wait_registry_add_pending \
			"$static_pid" "$static_wait_generation" static-interrupt || exit 125
		owned_wait_registry_transition \
			"$static_pid" "$static_wait_generation" static-interrupt \
			@pending pending "Mon Jul 29 02:00:00 2026" pending || exit 125
		assert_static_wait_state \
			"$static_pid" pending "Mon Jul 29 02:00:00 2026" || exit 1
		set +e
		wait_owned_child_once \
			"$static_pid" "$static_wait_generation" static-interrupt \
			"Mon Jul 29 02:00:00 2026"
		static_wait_rc=$?
		set -e
		[[ "$static_wait_rc" == "125" && "$static_wait_calls" == "1" \
			&& "$owned_wait_count" == "0" ]] || exit 1
		assert_static_wait_state \
			"$static_pid" in_progress "Mon Jul 29 02:00:00 2026" || exit 1
		wait_owned_child_once \
			"$static_pid" "$static_wait_generation" static-interrupt \
			"Mon Jul 29 02:00:00 2026" || exit $?
		[[ "$static_wait_calls" == "2" && "$owned_wait_count" == "1" ]] || exit 1
		assert_static_wait_state \
			"$static_pid" completed "Mon Jul 29 02:00:00 2026" || exit 1
		set +e
		wait_owned_child_once \
			"$static_pid" "$static_wait_generation" static-interrupt \
			"Mon Jul 29 02:00:00 2026"
		static_wait_rc=$?
		set -e
		[[ "$static_wait_rc" == "125" && "$owned_wait_status" == "duplicate" \
			&& "$static_wait_calls" == "2" && "$owned_wait_count" == "1" ]] || exit 1
	done

	reset_static_wait_ledger
	static_wait_first_status=127
	owned_wait_registry_add_pending 90127 "$static_wait_generation" static-wait-failure || exit 125
	owned_wait_registry_transition \
		90127 "$static_wait_generation" static-wait-failure \
		@pending pending "Mon Jul 29 02:00:01 2026" pending || exit 125
	assert_static_wait_state 90127 pending "Mon Jul 29 02:00:01 2026" || exit 1
	set +e
	wait_owned_child_once \
		90127 "$static_wait_generation" static-wait-failure \
		"Mon Jul 29 02:00:01 2026"
	static_wait_rc=$?
	set -e
	[[ "$static_wait_rc" == "125" && "$owned_wait_count" == "0" ]] || exit 1
	assert_static_wait_state 90127 in_progress "Mon Jul 29 02:00:01 2026" || exit 1

	reset_static_wait_ledger
	static_wait_first_status=0
	owned_wait_registry_add_pending 90200 "$static_wait_generation" static-before-snapshot || exit 125
	assert_static_wait_state 90200 pending @pending || exit 1
	wait_owned_child_once \
		90200 "$static_wait_generation" static-before-snapshot @pending || exit $?
	[[ "$static_wait_calls" == "1" && "$owned_wait_count" == "1" ]] || exit 1
	assert_static_wait_state 90200 completed @pending || exit 1

	reset_static_wait_ledger
	static_wait_first_status=125
	owned_wait_registry_add_pending 90125 "$static_wait_generation" static-child-125 || exit 125
	set +e
	wait_owned_child_once \
		90125 "$static_wait_generation" static-child-125 @pending
	static_wait_rc=$?
	set -e
	[[ "$static_wait_rc" == "125" && "$owned_wait_count" == "1" ]] || exit 1
	assert_static_wait_state 90125 completed @pending || exit 1

	unset -f wait kill ps
	reset_static_wait_ledger
	owned_wait_static_trap_return=0
	printf 'wait-registry-static: rc=0 pending-before-snapshot=waitable interrupted-hup-int-term=rewait-once wait-127=in-progress-retained child-125=completed-severity-preserved\n'
	authorize_harness_cleanup || exit 125
	exit 0
fi

if [[ "${TSURI_ATOMIC_MUTEX_CONTRACT_MODE:-}" == "wait_classifier" ]]; then
    source "$ROOT/tools/title_exterior_evidence_lock.sh"
    run_wait_unknown_then_gone() {
        local case_root="$fixture_root/wait-unknown" release_path="$fixture_root/wait-unknown/release"
        local empty_marker="$fixture_root/wait-unknown/empty-ps" child expected
        mkdir -p "$case_root"
        begin_owned_spawn_publication wait-unknown || return 125
        python3 - "$release_path" <<'PY' &
import os
import sys
import time
from pathlib import Path

os.setsid()
release = Path(sys.argv[1])
while not release.exists():
    time.sleep(0.01)
time.sleep(0.05)
PY
		child=$!
		publish_owned_spawn old "$child" "$harness_pid" 1 || return 125
		old_pid="$child"
		title_exterior_capture_process_identity_into expected "$child" || return 125
        : >"$empty_marker"
        ps() {
            if [[ -e "$empty_marker" ]]; then
                unlink "$empty_marker"
                : >"$release_path"
                return 0
            fi
            command ps "$@"
        }
        title_exterior_wait_bounded "$child" "$expected"
        consume_owned_wait_after_external_reap "$child" "$old_generation" "$old_role" "$old_start" "$TITLE_EXTERIOR_WAIT_STATUS" || return 125
        unset -f ps
        [[ "$TITLE_EXTERIOR_WAIT_STATUS" == "0" && ! -e "$empty_marker" ]] || return 125
        old_pid=""
        unlink "$release_path"
        [[ ! -e "$release_path" && ! -e "$empty_marker" ]] || return 125
        rmdir "$case_root"
        printf 'wait-classifier-unknown-gone: rc=0 wait=0 unknown=1 process=0 residue=0\n'
    }

    run_wait_mismatch_no_signal() {
        local case_root="$fixture_root/wait-mismatch" empty_marker="$fixture_root/wait-mismatch/empty-ps"
        local child expected observed_class
        mkdir -p "$case_root"
        spawn_owned_actor child old wait-mismatch "$harness_pid" 1 "$case_root/out" "$case_root/err" -- sleep 30 || return 125
		old_pid="$child"
		title_exterior_capture_process_identity_into expected "$child" || return 125
        : >"$empty_marker"
        ps() {
            if [[ -e "$empty_marker" ]]; then
                unlink "$empty_marker"
                printf '%s S 99999 Mon Jan 1 00:00:00 2000
' "$child"
                return 0
            fi
            command ps "$@"
        }
        title_exterior_classify_process "$child" "$expected"
        observed_class="$TITLE_EXTERIOR_PROCESS_CLASS"
        unset -f ps
        [[ "$observed_class" == "mismatch" && ! -e "$empty_marker" ]] || return 125
        kill -TERM "$child" 2>/dev/null || true
		wait_owned_child_registered "$child" 2>/dev/null || true
        old_pid=""
        retire_existing_contract_file_exact "$case_root/out" || return 125
        retire_existing_contract_file_exact "$case_root/err" || return 125
        rmdir "$case_root"
        printf 'wait-classifier-mismatch: rc=125 signal=0 child-cleaned=1 process=0 residue=0\n'
    }

    run_wait_unknown_then_gone
    run_wait_mismatch_no_signal
    authorize_harness_cleanup || exit 125
    exit 0
fi

if [[ "${TSURI_ATOMIC_MUTEX_CONTRACT_MODE:-}" == "e6a_durable_identity_new" ]]; then
    source "$ROOT/tools/title_exterior_evidence_lock.sh"
    run_new_root_replacement() {
        local case_root gate child helper_rc root="" candidate
        case_root="$(mktemp -d /private/tmp/tsuri_title_e6a_new_root.XXXXXX)"
        assert_new_case_root_layout "$case_root" tsuri_title_e6a_new_root.
        gate="$case_root/new-root.gate"; : >"$gate"; chmod 600 "$gate"
        assert_new_case_gate_layout "$gate" "$case_root"
        spawn_owned_actor child CONTRACT_GATE_CHILD root-replacement "$harness_pid" 1 "$case_root/out" "$case_root/err" -- \
			env TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$case_root" \
			TSURI_TITLE_EXTERIOR_SAME_STATE_FOCUSED=1 TSURI_TITLE_EXTERIOR_CAPTURE_TEMP_PARENT="$case_root" \
			TSURI_TITLE_EXTERIOR_ROOT_AFTER_MKDIR_GATE="$gate" TSURI_TITLE_EXTERIOR_RESOURCE_PROBE=reserve-root \
			TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR=/private/tmp/tsuri_title_exterior_evidence_publish.lock \
			bash "$ROOT/tools/title_exterior_same_state_capture.sh" || return 125
        for _wait in $(seq 1 3000); do [[ -s "$gate" ]] && break; sleep .02; done
        helper_rc="$(<"$gate")"; kill -KILL "$helper_rc"; unlink "$gate"; wait_owned_child_registered "$child" 2>/dev/null || true
        for candidate in "$case_root"/tsuri_title_exterior_probe.*; do [[ -d "$candidate" ]] && root="$candidate"; done
        [[ -n "$root" ]] || return 125
        local reservation="$root.reservation" anchor="$root.anchor" root_inode anchor_inode nonce cleanup_rc replacement_inode
        root_inode="$(stat -f '%d:%i' "$root")"; anchor_inode="$(stat -f '%d:%i' "$anchor")"; nonce="$(awk -F '\t' 'NR==1 {print $2}' "$anchor")"
        rmdir "$root"; mkdir "$root"; chmod 700 "$root"
        set +e
        env TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$case_root" \
            TSURI_TITLE_EXTERIOR_SAME_STATE_FOCUSED=1 TSURI_TITLE_EXTERIOR_RESOURCE_PROBE=cleanup-root \
            TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR=/private/tmp/tsuri_title_exterior_evidence_publish.lock \
            bash "$ROOT/tools/title_exterior_same_state_capture.sh" "$root" "$root_inode" "$reservation" "$anchor" "$anchor_inode" "$nonce"
        cleanup_rc=$?
        set -e
        replacement_inode="$(stat -f '%d:%i' "$root")"
        [[ "$cleanup_rc" == 125 && "$replacement_inode" != "$root_inode" && -e "$anchor" && -e "$reservation" ]] || return 125
        rmdir "$root"; unlink "$anchor"; unlink "$reservation"; unlink "$case_root/out"; unlink "$case_root/err"
        [[ -z "$(find "$case_root" -mindepth 1 -maxdepth 1 -print -quit)" ]] || return 125
        rmdir "$case_root"
        printf 'new-root-replacement: rc=125 replacement=retained anchor=retained residue=0\n'
    }

    run_new_root_missing_identity() {
        local case_root gate child helper_rc root="" candidate anchor reservation root_inode anchor_inode nonce cleanup_rc
        case_root="$(mktemp -d /private/tmp/tsuri_title_e6a_new_root-missing.XXXXXX)"
        assert_new_case_root_layout "$case_root" tsuri_title_e6a_new_root-missing.
        gate="$case_root/new-root.gate"; : >"$gate"; chmod 600 "$gate"
        assert_new_case_gate_layout "$gate" "$case_root"
        spawn_owned_actor child CONTRACT_GATE_CHILD root-missing "$harness_pid" 1 "$case_root/out" "$case_root/err" -- \
			env TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$case_root" \
			TSURI_TITLE_EXTERIOR_SAME_STATE_FOCUSED=1 TSURI_TITLE_EXTERIOR_CAPTURE_TEMP_PARENT="$case_root" \
			TSURI_TITLE_EXTERIOR_ROOT_AFTER_MKDIR_GATE="$gate" TSURI_TITLE_EXTERIOR_RESOURCE_PROBE=reserve-root \
			bash "$ROOT/tools/title_exterior_same_state_capture.sh" || return 125
        for _wait in $(seq 1 3000); do [[ -s "$gate" ]] && break; sleep .02; done
        helper_rc="$(<"$gate")"; [[ "$helper_rc" =~ ^[1-9][0-9]*$ ]] || return 125
        kill -KILL "$helper_rc"; unlink "$gate"; wait_owned_child_registered "$child" 2>/dev/null || true
        for candidate in "$case_root"/tsuri_title_exterior_probe.*; do
            if [[ -d "$candidate" && ! -L "$candidate" ]]; then root="$candidate"; break; fi
        done
        [[ -n "$root" ]] || return 125
        anchor="$root.anchor"; reservation="$root.reservation"
        root_inode="$(stat -f '%d:%i' "$root")"; anchor_inode="$(stat -f '%d:%i' "$anchor")"; nonce="$(awk -F '\t' 'NR==1 {print $2}' "$anchor")"
        rmdir "$root"
        set +e
        env TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$case_root" \
            TSURI_TITLE_EXTERIOR_SAME_STATE_FOCUSED=1 TSURI_TITLE_EXTERIOR_RESOURCE_PROBE=cleanup-root \
            bash "$ROOT/tools/title_exterior_same_state_capture.sh" "$root" "$root_inode" "$reservation" "$anchor" "$anchor_inode" "$nonce" >/dev/null 2>"$case_root/cleanup.err"
        cleanup_rc=$?
        set -e
        [[ "$cleanup_rc" == 125 && ! -e "$root" && -e "$anchor" && -e "$reservation" ]] || return 125
        unlink "$anchor"; unlink "$reservation"; unlink "$case_root/out"; unlink "$case_root/err"; unlink "$case_root/cleanup.err"; rmdir "$case_root"
        printf 'new-root-missing-identity: rc=125 missing=retained-evidence=1 residue=0\n'
    }

    run_new_forged_ack_signal() {
	        local case_root="$fixture_root/ack-forged" gate anchor out err child helper_pid child_rc record helper_identity
        mkdir "$case_root"; chmod 700 "$case_root"
        gate="$case_root/ack.gate"; anchor="$case_root/anchor"; out="$case_root/out"; err="$case_root/err"
        : >"$gate"; chmod 600 "$gate"
        record=$'PENDING\tforged\tanchor'
        spawn_owned_actor child CONTRACT_GATE_CHILD forged-ack "$harness_pid" 1 "$out" "$err" -- \
			env TSURI_TITLE_EXTERIOR_ACK_BEFORE_CREATE_GATE="$gate" \
			bash -c 'trap : TERM; source "$1"; title_exterior_create_durable_anchor_into made "$2" "$3"' \
			bash "$ROOT/tools/title_exterior_evidence_lock.sh" "$anchor" "$record" || return 125
        for _wait in $(seq 1 200); do [[ -s "$gate" ]] && break; sleep .02; done
	        helper_pid="$(<"$gate")"
	        [[ "$helper_pid" =~ ^[0-9]+$ ]] || return 125
	        title_exterior_capture_process_identity_into helper_identity "$helper_pid" || return 125
	        title_exterior_parse_expected_process_identity "$helper_pid" "$helper_identity" || return 125
	        [[ "$TITLE_EXTERIOR_EXPECTED_PPID" == "$child" \
	            && "$TITLE_EXTERIOR_EXPECTED_PGID" == "$helper_pid" \
	            && "$TITLE_EXTERIOR_EXPECTED_SID" == "$helper_pid" \
	            && "$old_group" != "$helper_pid" ]] || return 125
		kill -TERM -- "-$old_group" || return 125
		assert_owned_process_identity "$child" "$old_start" "$old_group" "$old_parent" "$old_sid" "$old_command" || return 125
		title_exterior_process_identity_matches "$helper_pid" "$helper_identity" || return 125
        [[ -z "$(find "$case_root" -maxdepth 1 -name 'anchor.supervisor.*.ack' -print -quit)" ]] || return 125
        kill -USR1 "$helper_pid"
        unlink "$gate"
        set +e
        wait_owned_child_registered "$child"
        child_rc=$?
        set -e
        [[ "$child_rc" == 125 && ! -e "$anchor" && ! -L "$anchor" ]] || return 125
        [[ -z "$(find "$case_root" -maxdepth 1 \( -name 'anchor.supervisor.*' -o -name '*.ack' \) -print -quit)" ]] || return 125
        unlink "$out"; unlink "$err"
        rmdir "$case_root"
        printf 'ack-forged-sigusr1: rc=125 supervisor-session-isolated=1 sidecar=0 residue=0\n'
    }

    run_new_stale_gate_pid() {
        local case_root="$fixture_root/stale-gate-pid" child expected stale_rc
        case_root="$(mktemp -d /private/tmp/tsuri_title_e6a_new_stale-gate.XXXXXX)"
        assert_new_case_root_layout "$case_root" tsuri_title_e6a_new_stale-gate.
        spawn_owned_actor child CONTRACT_GATE_CHILD stale-gate "$harness_pid" 1 "$case_root/out" "$case_root/err" -- sleep 30 || return 125
        title_exterior_capture_process_identity_into expected "$child" || return 125
        set +e; title_exterior_signal_owned "$child" "${child}|stale-start" TERM; stale_rc=$?; set -e
        [[ "$stale_rc" == 125 ]] || return 125
        kill -0 "$child" 2>/dev/null || return 125
        title_exterior_signal_owned "$child" "$expected" TERM
		wait_owned_child_registered "$child" 2>/dev/null || true
        unlink "$case_root/out"; unlink "$case_root/err"; rmdir "$case_root"
        printf 'stale-gate-pid: rc=125 signal=0 process=0 residue=0\n'
    }

    run_new_barrier_replacement() {
        local case_root marker temp anchor gate gate_file child helper_rc anchor_inode nonce replacement_inode cleanup_rc temp_inode temp_content anchor_record
        case_root="$(mktemp -d /private/tmp/tsuri_title_e6a_new_barrier.XXXXXX)"
        assert_new_case_root_layout "$case_root" tsuri_title_e6a_new_barrier.
        marker="$case_root/marker"; temp="$case_root/temp"; anchor="$temp.anchor"; gate="$case_root/gate"; gate_file="$case_root/gate-file"; : >"$gate"; : >"$gate_file"; chmod 600 "$gate" "$gate_file"
        assert_new_case_gate_layout "$gate" "$case_root"
        assert_new_case_gate_layout "$gate_file" "$case_root"
        spawn_owned_actor child CONTRACT_GATE_CHILD barrier-replacement "$harness_pid" 1 "$case_root/out" "$case_root/err" -- \
			env TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$case_root" TSURI_TITLE_EXTERIOR_BARRIER_TEMP_PATH="$temp" TSURI_TITLE_EXTERIOR_BARRIER_AFTER_TEMP_GATE="$gate" \
			bash -c 'source "$1"; title_exterior_prepare_barrier_marker "$2" "$3" || exit 125; title_exterior_copy_barrier_marker_to_hook_ledger || exit 125; title_exterior_acknowledge_barrier_marker "$title_exterior_barrier_marker_hook_path" "$title_exterior_barrier_marker_hook_tmp" "$title_exterior_barrier_marker_hook_anchor" "$title_exterior_barrier_marker_hook_anchor_inode" "$title_exterior_barrier_marker_hook_nonce" "$title_exterior_barrier_marker_hook_inode" "$title_exterior_barrier_marker_hook_owner" "$title_exterior_barrier_marker_hook_content" || exit 125' bash "$ROOT/tools/title_exterior_evidence_lock.sh" "$marker" "$gate_file" || return 125
        contract_wait_for_gate barrier-after-temp "$child" "$gate" "$case_root" || return 125
        helper_rc="$CONTRACT_GATE_VALUE"
        kill -KILL "$helper_rc"; unlink "$gate"; wait_owned_child_registered "$child" 2>/dev/null || true
        temp_inode="$(stat -f '%d:%i' "$temp")"; temp_content="$(<"$temp")"; anchor_inode="$(stat -f '%d:%i' "$anchor")"; anchor_record="$(<"$anchor")"
        [[ "$anchor_record" == $'PENDING\t'* && "$(printf '%s' "$anchor_record" | awk -F '\t' '{print NF}')" == 7 ]] || return 125
        [[ "$(printf '%s' "$anchor_record" | awk -F '\t' '{print $4}')" == "$temp_inode" && "$(printf '%s' "$anchor_record" | awk -F '\t' '{print $5}')" == "$temp_content" && "$(printf '%s' "$anchor_record" | awk -F '\t' '{print $7}')" == 1 ]] || return 125
        nonce="$(awk -F '\t' 'NR==1 {print $2}' "$anchor")"; unlink "$temp"; : >"$temp"; chmod 600 "$temp"; replacement_inode="$(stat -f '%d:%i' "$temp")"
        set +e
        env TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$case_root" bash -c 'source "$1"; title_exterior_barrier_marker_pending=1; title_exterior_barrier_marker_path="$2"; title_exterior_barrier_marker_tmp="$3"; title_exterior_barrier_marker_anchor="$4"; title_exterior_barrier_marker_anchor_inode="$5"; title_exterior_barrier_marker_nonce="$6"; title_exterior_barrier_marker_content="$7"; title_exterior_cleanup_barrier_marker_authority' bash "$ROOT/tools/title_exterior_evidence_lock.sh" "$marker" "$temp" "$anchor" "$anchor_inode" "$nonce" "$temp_content" >/dev/null 2>"$case_root/cleanup.err"
        cleanup_rc=$?; set -e
        [[ "$cleanup_rc" == 125 && "$(stat -f '%d:%i' "$temp")" == "$replacement_inode" && -e "$anchor" && ! -e "$marker" ]] || return 125
        unlink "$temp"; unlink "$anchor"; unlink "$gate_file"; unlink "$case_root/out"; unlink "$case_root/err"; unlink "$case_root/cleanup.err"; rmdir "$case_root"
        printf 'new-barrier-replacement: rc=125 replacement=retained marker=0 residue=0\n'
    }

    run_new_barrier_extra_hardlink() {
        local case_root marker temp anchor gate gate_file extra child helper_rc cleanup_rc
        case_root="$(mktemp -d /private/tmp/tsuri_title_e6a_new_barrier-extra.XXXXXX)"
        assert_new_case_root_layout "$case_root" tsuri_title_e6a_new_barrier-extra.
        marker="$case_root/marker"; temp="$case_root/temp"; anchor="$temp.anchor"; gate="$case_root/gate"; gate_file="$case_root/gate-file"; extra="$case_root/extra"
        : >"$gate"; : >"$gate_file"; chmod 600 "$gate" "$gate_file"; assert_new_case_gate_layout "$gate" "$case_root"; assert_new_case_gate_layout "$gate_file" "$case_root"
        spawn_owned_actor child CONTRACT_GATE_CHILD barrier-hardlink "$harness_pid" 1 "$case_root/out" "$case_root/err" -- \
			env TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$case_root" TSURI_TITLE_EXTERIOR_BARRIER_TEMP_PATH="$temp" TSURI_TITLE_EXTERIOR_BARRIER_AFTER_TEMP_GATE="$gate" \
			bash -c 'source "$1"; title_exterior_prepare_barrier_marker "$2" "$3" || exit 125; title_exterior_copy_barrier_marker_to_hook_ledger || exit 125; title_exterior_acknowledge_barrier_marker "$title_exterior_barrier_marker_hook_path" "$title_exterior_barrier_marker_hook_tmp" "$title_exterior_barrier_marker_hook_anchor" "$title_exterior_barrier_marker_hook_anchor_inode" "$title_exterior_barrier_marker_hook_nonce" "$title_exterior_barrier_marker_hook_inode" "$title_exterior_barrier_marker_hook_owner" "$title_exterior_barrier_marker_hook_content" || exit 125' bash "$ROOT/tools/title_exterior_evidence_lock.sh" "$marker" "$gate_file" || return 125
        contract_wait_for_gate barrier-extra-hardlink "$child" "$gate" "$case_root" || return 125
        helper_rc="$CONTRACT_GATE_VALUE"
        ln "$temp" "$extra"; unlink "$gate"; wait_owned_child_registered "$child" 2>/dev/null || cleanup_rc=$?; cleanup_rc="${cleanup_rc:-0}"
        [[ "$cleanup_rc" == 125 && -e "$temp" && -e "$anchor" && -e "$extra" && ! -e "$marker" ]] || return 125
        unlink "$temp"; unlink "$anchor"; unlink "$extra"; unlink "$gate_file"; unlink "$case_root/out"; unlink "$case_root/err"; rmdir "$case_root"
        printf 'new-barrier-extra-hardlink: rc=125 temp=retained anchor=retained extra=retained residue=0\n'
    }

    run_new_barrier_post_link_kill() {
        local case_root marker temp anchor gate gate_file child helper_pid child_rc cleanup_rc
        case_root="$(mktemp -d /private/tmp/tsuri_title_e6a_new_barrier-post-link.XXXXXX)"
        assert_new_case_root_layout "$case_root" tsuri_title_e6a_new_barrier-post-link.
        marker="$case_root/marker"; temp="$case_root/temp"; anchor="$temp.anchor"; gate="$case_root/gate"; gate_file="$case_root/gate-file"
        : >"$gate"; : >"$gate_file"; chmod 600 "$gate" "$gate_file"
        assert_new_case_gate_layout "$gate" "$case_root"; assert_new_case_gate_layout "$gate_file" "$case_root"
        spawn_owned_actor child CONTRACT_GATE_CHILD barrier-post-link "$harness_pid" 1 "$case_root/out" "$case_root/err" -- \
			env TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$case_root" \
			TSURI_TITLE_EXTERIOR_BARRIER_TEMP_PATH="$temp" \
			TSURI_TITLE_EXTERIOR_BARRIER_AFTER_LINK_BEFORE_LINKED_GATE="$gate" \
			bash -c 'source "$1"; title_exterior_prepare_barrier_marker "$2" "$3" || exit 125; title_exterior_copy_barrier_marker_to_hook_ledger || exit 125; title_exterior_acknowledge_barrier_marker "$title_exterior_barrier_marker_hook_path" "$title_exterior_barrier_marker_hook_tmp" "$title_exterior_barrier_marker_hook_anchor" "$title_exterior_barrier_marker_hook_anchor_inode" "$title_exterior_barrier_marker_hook_nonce" "$title_exterior_barrier_marker_hook_inode" "$title_exterior_barrier_marker_hook_owner" "$title_exterior_barrier_marker_hook_content" || exit 125' \
			bash "$ROOT/tools/title_exterior_evidence_lock.sh" "$marker" "$gate_file" || return 125
        contract_wait_for_gate barrier-post-link "$child" "$gate" "$case_root" || return 125
        helper_pid="$CONTRACT_GATE_VALUE"
        kill -KILL "$helper_pid"; unlink "$gate"
        set +e; wait_owned_child_registered "$child"; child_rc=$?; set -e
        [[ "$child_rc" == 125 && -e "$marker" && -e "$temp" && -e "$anchor" ]] || return 125
        [[ "$(stat -f '%l' "$marker")" == 2 && "$(stat -f '%l' "$temp")" == 2 ]] || return 125
        set +e
        env TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$case_root" \
            bash -c 'source "$1"; title_exterior_barrier_marker_pending=1; title_exterior_barrier_marker_path="$2"; title_exterior_barrier_marker_tmp="$3"; title_exterior_barrier_marker_anchor="$4"; title_exterior_barrier_marker_anchor_inode="$5"; title_exterior_barrier_marker_nonce="$6"; title_exterior_barrier_marker_inode="$(stat -f "%d:%i" "$3")"; title_exterior_barrier_marker_owner="$(stat -f "%Su" "$3")"; title_exterior_barrier_marker_content="$(<"$3")"; title_exterior_cleanup_barrier_marker_authority' \
            bash "$ROOT/tools/title_exterior_evidence_lock.sh" "$marker" "$temp" "$anchor" "$(stat -f '%d:%i' "$anchor")" "$(awk -F '\t' '{print $2}' "$anchor")" >/dev/null 2>"$case_root/cleanup.err"
        cleanup_rc=$?; set -e
        [[ "$cleanup_rc" == 0 && ! -e "$marker" && ! -e "$temp" && ! -e "$anchor" ]] || return 125
        unlink "$gate_file"; unlink "$case_root/out"; unlink "$case_root/err"; unlink "$case_root/cleanup.err"; rmdir "$case_root"
        printf 'new-barrier-post-link-kill: producer-rc=125 cleanup-rc=0 nlink2-to-1=1 residue=0\n'
    }

    run_new_barrier_retire_signal() {
        local case_root marker temp anchor temp_gate gate gate_file child helper_pid wait_rc
        case_root="$(mktemp -d /private/tmp/tsuri_title_e6a_new_barrier-retire.XXXXXX)"
        assert_new_case_root_layout "$case_root" tsuri_title_e6a_new_barrier-retire.
        marker="$case_root/marker"; temp="$case_root/temp"; anchor="$temp.anchor"; temp_gate="$case_root/temp-gate"; gate="$case_root/retire-gate"; gate_file="$case_root/gate-file"; : >"$temp_gate"; : >"$gate"; : >"$gate_file"; chmod 600 "$temp_gate" "$gate" "$gate_file"
        assert_new_case_gate_layout "$temp_gate" "$case_root"; assert_new_case_gate_layout "$gate" "$case_root"; assert_new_case_gate_layout "$gate_file" "$case_root"
        spawn_owned_actor child CONTRACT_GATE_CHILD barrier-retire "$harness_pid" 1 "$case_root/out" "$case_root/err" -- \
			env TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$case_root" TSURI_TITLE_EXTERIOR_BARRIER_TEMP_PATH="$temp" TSURI_TITLE_EXTERIOR_BARRIER_AFTER_TEMP_GATE="$temp_gate" TSURI_TITLE_EXTERIOR_BARRIER_AFTER_RETIRE_GATE="$gate" \
			bash -c 'source "$1"; title_exterior_prepare_barrier_marker "$2" "$3" || exit 125; title_exterior_copy_barrier_marker_to_hook_ledger || exit 125; title_exterior_acknowledge_barrier_marker "$title_exterior_barrier_marker_hook_path" "$title_exterior_barrier_marker_hook_tmp" "$title_exterior_barrier_marker_hook_anchor" "$title_exterior_barrier_marker_hook_anchor_inode" "$title_exterior_barrier_marker_hook_nonce" "$title_exterior_barrier_marker_hook_inode" "$title_exterior_barrier_marker_hook_owner" "$title_exterior_barrier_marker_hook_content" || exit 125' bash "$ROOT/tools/title_exterior_evidence_lock.sh" "$marker" "$gate_file" || return 125
        contract_wait_for_gate barrier-retire-after-temp "$child" "$temp_gate" "$case_root" || return 125
        unlink "$temp_gate"
        contract_wait_for_gate barrier-retire-before-retire "$child" "$gate" "$case_root" || return 125
        helper_pid="$CONTRACT_GATE_VALUE"
        kill -TERM "$helper_pid"; wait_owned_child_registered "$child" 2>/dev/null || wait_rc=$?; wait_rc="${wait_rc:-0}"
        [[ "$wait_rc" == 143 && -e "$marker" && ! -e "$temp" && ! -e "$anchor" ]] || return 125
        unlink "$marker"; unlink "$gate"; unlink "$gate_file"; unlink "$case_root/out"; unlink "$case_root/err"; rmdir "$case_root"
        printf 'new-barrier-retire-signal: rc=143 marker=published temp=0 anchor=0 residue=0\n'
    }

    run_new_root_partial_kill() {
        local kind="$1" case_root gate child helper_pid anchor candidate cleanup_rc root_inode anchor_inode nonce reservation
        case_root="$(mktemp -d "/private/tmp/tsuri_title_e6a_new_root_${kind}.XXXXXX")"
        assert_new_case_root_layout "$case_root" "tsuri_title_e6a_new_root_${kind}."
        gate="$case_root/gate"; : >"$gate"; assert_new_case_gate_layout "$gate" "$case_root"
        spawn_owned_actor child CONTRACT_GATE_CHILD root-partial "$harness_pid" 1 "$case_root/out" "$case_root/err" -- \
			env TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$case_root" \
			TSURI_TITLE_EXTERIOR_SAME_STATE_FOCUSED=1 TSURI_TITLE_EXTERIOR_CAPTURE_TEMP_PARENT="$case_root" \
			TSURI_TITLE_EXTERIOR_ROOT_AFTER_RESERVATION_GATE="$([[ "$kind" == reservation ]] && printf '%s' "$gate" || true)" \
			TSURI_TITLE_EXTERIOR_ROOT_AFTER_MKDIR_GATE="$([[ "$kind" == mkdir ]] && printf '%s' "$gate" || true)" \
			TSURI_TITLE_EXTERIOR_RESOURCE_PROBE=reserve-root \
			bash "$ROOT/tools/title_exterior_same_state_capture.sh" || return 125
        for _wait in $(seq 1 200); do [[ -s "$gate" ]] && break; sleep .02; done
        helper_pid="$(<"$gate")"; [[ "$helper_pid" =~ ^[0-9]+$ ]] || return 125
        kill -KILL "$helper_pid"; unlink "$gate"; wait_owned_child_registered "$child" 2>/dev/null || true
        for anchor in "$case_root"/tsuri_title_exterior_probe.*.anchor; do [[ -f "$anchor" ]] && break; done
        [[ -f "$anchor" ]] || return 125
        candidate="${anchor%.anchor}"; reservation="$candidate.reservation"; anchor_inode="$(stat -f '%d:%i' "$anchor")"; nonce="$(awk -F '\t' 'NR==1 {print $2}' "$anchor")"
        root_inode=""
        [[ "$kind" == mkdir ]] && root_inode="$(stat -f '%d:%i' "$candidate")"
        set +e
        env TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$case_root" \
            TSURI_TITLE_EXTERIOR_SAME_STATE_FOCUSED=1 TSURI_TITLE_EXTERIOR_RESOURCE_PROBE=cleanup-root \
            bash "$ROOT/tools/title_exterior_same_state_capture.sh" "$candidate" "$root_inode" "$reservation" "$anchor" "$anchor_inode" "$nonce" >/dev/null 2>"$case_root/cleanup.err"
        cleanup_rc=$?
        set -e
        [[ "$cleanup_rc" == 0 && ! -e "$candidate" && ! -e "$reservation" && ! -e "$anchor" ]] || return 125
        unlink "$case_root/out"; unlink "$case_root/err"; unlink "$case_root/cleanup.err"; rmdir "$case_root"
        printf 'new-root-%s: producer-rc=125 cleanup-rc=0 residue=0\n' "$kind"
    }

    run_new_root_rename_after_ack() {
        local case_root old_root gate child producer_rc candidate old_candidate new_sentinel sentinel_inode
        local old_parent_inode new_parent_inode old_residue
        case_root="$(mktemp -d /private/tmp/tsuri_title_e6a_new_root-rename.XXXXXX)"
        assert_new_case_root_layout "$case_root" tsuri_title_e6a_new_root-rename.
        gate="$case_root/transfer.gate"; : >"$gate"; chmod 600 "$gate"; assert_new_case_gate_layout "$gate" "$case_root"
        spawn_owned_actor child CONTRACT_GATE_CHILD root-transfer "$harness_pid" 1 "$case_root/out" "$case_root/err" -- \
			env TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$case_root" \
			TSURI_TITLE_EXTERIOR_SAME_STATE_FOCUSED=1 TSURI_TITLE_EXTERIOR_CAPTURE_TEMP_PARENT="$case_root" \
			TSURI_TITLE_EXTERIOR_ROOT_BEFORE_TRANSFER_GATE="$gate" TSURI_TITLE_EXTERIOR_RESOURCE_PROBE=reserve-root \
			TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR=/private/tmp/tsuri_title_exterior_evidence_publish.lock \
			bash "$ROOT/tools/title_exterior_same_state_capture.sh" || return 125
        for _wait in $(seq 1 300); do [[ -s "$gate" ]] && break; sleep .02; done
        [[ -s "$gate" ]] || return 125
        candidate=""
        for _candidate in "$case_root"/tsuri_title_exterior_probe.*; do
            if [[ -d "$_candidate" && ! -L "$_candidate" ]]; then
                candidate="$_candidate"
                break
            fi
        done
        [[ -n "$candidate" ]] || return 125
        old_root="${case_root}.old"
        old_parent_inode="$(stat -f '%d:%i' "$case_root")"
        mv "$case_root" "$old_root"
        old_candidate="$old_root/$(basename "$candidate")"
        mkdir "$case_root"; chmod 700 "$case_root"
        new_sentinel="$case_root/new-parent-sentinel"
        : >"$new_sentinel"; chmod 600 "$new_sentinel"
        sentinel_inode="$(stat -f '%d:%i' "$new_sentinel")"
        new_parent_inode="$(stat -f '%d:%i' "$case_root")"
        [[ "$new_parent_inode" != "$old_parent_inode" ]] || return 125
        unlink "$old_root/transfer.gate"
        set +e
		wait_owned_child_registered "$child"
        producer_rc=$?
        set -e
        [[ "$producer_rc" == 125 ]] || return 125
        [[ ! -e "$old_candidate" && ! -L "$old_candidate" ]] || return 125
        old_residue="$(find "$old_root" -mindepth 1 -maxdepth 1 ! -name out ! -name err -print -quit)"
        [[ -z "$old_residue" ]] || return 125
        [[ -f "$new_sentinel" && ! -L "$new_sentinel" ]] || return 125
        [[ "$(stat -f '%d:%i' "$new_sentinel")" == "$sentinel_inode" ]] || return 125
        unlink "$new_sentinel"; rmdir "$case_root"
        unlink "$old_root/out"; unlink "$old_root/err"; rmdir "$old_root"
        printf 'new-root-rename-after-ack: rc=125 old-parent-clean=1 new-parent-sentinel=1 residue=0\n'
    }

    run_new_lock_replacement() {
        local case_root lock gate child helper_pid anchor="" candidate staging nonce anchor_inode replacement_inode rollback_rc
        case_root="$(mktemp -d /private/tmp/tsuri_title_e6a_new_lock.XXXXXX)"
        assert_new_case_root_layout "$case_root" tsuri_title_e6a_new_lock.
        lock="$case_root/tsuri_title_exterior_evidence_publish.lock"; gate="$case_root/gate"; : >"$gate"; chmod 600 "$gate"
        assert_new_case_gate_layout "$gate" "$case_root"
        spawn_owned_actor child CONTRACT_GATE_CHILD lock-replacement "$harness_pid" 1 "$case_root/out" "$case_root/err" -- \
			env TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$case_root" TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR="$lock" TSURI_TITLE_EXTERIOR_LOCK_AFTER_STAGING_CREATE_GATE="$gate" \
			bash -c 'source "$1"; acquire_title_exterior_evidence_lock' bash "$ROOT/tools/title_exterior_evidence_lock.sh" || return 125
        for _wait in $(seq 1 600); do [[ -s "$gate" ]] && break; sleep .02; done; helper_pid="$(<"$gate")"; [[ "$helper_pid" =~ ^[0-9]+$ ]] || return 125; kill -KILL "$helper_pid"; sleep .05; kill -KILL "$child" 2>/dev/null || true; wait_owned_child_registered "$child" 2>/dev/null || true; unlink "$gate"
        for candidate in "$case_root"/.*.anchor; do [[ -f "$candidate" ]] && anchor="$candidate"; done; [[ -n "$anchor" ]] || return 125
        staging="${anchor%.anchor}"; nonce="$(awk -F '\t' 'NR==1 {print $2}' "$anchor")"; anchor_inode="$(stat -f '%d:%i' "$anchor")"; unlink "$staging"; : >"$staging"; chmod 600 "$staging"; replacement_inode="$(stat -f '%d:%i' "$staging")"
        set +e
        python3 "$ROOT/tools/title_exterior_atomic_publish.py" rollback-acquire --lock-path "$lock" --token-path "$lock.owner_token" --mutex-path "$lock.mutex" --owner-pid "$$" --owner-nonce "$nonce" --staging-anchor "$anchor" --staging-anchor-identity "$anchor_inode" >/dev/null 2>"$case_root/rollback.err"
        rollback_rc=$?; set -e
        [[ "$rollback_rc" == 125 && "$(stat -f '%d:%i' "$staging")" == "$replacement_inode" && -e "$anchor" ]] || return 125
        for candidate in "$staging" "$anchor" "$lock.owner_token" "$lock" "$lock.mutex" "$case_root/out" "$case_root/err" "$case_root/rollback.err"; do
            if [[ -e "$candidate" || -L "$candidate" ]]; then unlink "$candidate"; fi
        done
        [[ -z "$(find "$case_root" -mindepth 1 -maxdepth 1 -print -quit)" ]] || return 125
        rmdir "$case_root"
        printf 'new-lock-replacement: rc=125 replacement=retained anchor=retained residue=0\n'
    }

    assert_mutex_unlocked() {
        python3 - "$1" <<'PY'
import fcntl
import os
import sys

fd = os.open(sys.argv[1], os.O_RDWR | os.O_NONBLOCK | os.O_CLOEXEC)
try:
    fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
    fcntl.flock(fd, fcntl.LOCK_UN)
finally:
    os.close(fd)
PY
    }

    run_new_lock_success() {
        local case_root lock mutex token nonce staging anchor record anchor_inode output rc pid returned_token lock_inode token_inode
        case_root="$(mktemp -d /private/tmp/tsuri_title_e6a_new_lock-success.XXXXXX)"
        assert_new_case_root_layout "$case_root" tsuri_title_e6a_new_lock-success.
        lock="$case_root/tsuri_title_exterior_evidence_publish.lock"; mutex="$lock.mutex"; token="$lock.owner_token"
        nonce="$(python3 -c 'import secrets; print(secrets.token_hex(16))')"; staging="$case_root/.${token##*/}.$nonce.pending"; anchor="$staging.anchor"
        printf -v record 'PENDING\t%s\t%s' "$nonce" "$(basename "$staging")"
        title_exterior_create_durable_anchor_into anchor_inode "$anchor" "$record"
        set +e
        output="$(python3 "$ROOT/tools/title_exterior_atomic_publish.py" try-acquire \
            --lock-path "$lock" --token-path "$token" --mutex-path "$mutex" \
            --owner-pid "$$" --owner-nonce "$nonce" \
            --staging-anchor "$anchor" --staging-anchor-identity "$anchor_inode")"
        rc=$?
        set -e
        IFS=$'\t' read -r pid returned_token lock_inode token_inode extra <<<"$output"
        [[ "$rc" == 0 && "$pid" == "$$" && "$returned_token" == "$nonce" && -z "${extra:-}" ]] || return 125
        [[ "$lock_inode" == "$(stat -f '%d:%i' "$lock")" && "$token_inode" == "$(stat -f '%d:%i' "$token")" ]] || return 125
        [[ -e "$lock" && -e "$token" && ! -e "$staging" && ! -e "$anchor" ]] || return 125
        assert_mutex_unlocked "$mutex"
        python3 "$ROOT/tools/title_exterior_atomic_publish.py" release \
            --lock-path "$lock" --token-path "$token" --mutex-path "$mutex" \
            --expected-pid "$pid" --expected-token "$returned_token" \
            --expected-inode "$lock_inode" --expected-token-inode "$token_inode"
        [[ ! -e "$lock" && ! -e "$token" && -e "$mutex" ]] || return 125
        unlink "$mutex"; rmdir "$case_root"
        printf 'new-lock-success: rc=0 published=retained release=0 residue=0\n'
    }

    run_new_lock_rollback_idempotent() {
        local case_root lock mutex token anchor nonce rc
        case_root="$(mktemp -d /private/tmp/tsuri_title_e6a_new_lock-idempotent.XXXXXX)"
        assert_new_case_root_layout "$case_root" tsuri_title_e6a_new_lock-idempotent.
        lock="$case_root/tsuri_title_exterior_evidence_publish.lock"
        mutex="$lock.mutex"
        token="$lock.owner_token"
        anchor="$case_root/staging.anchor"
        nonce="$(python3 -c 'import secrets; print(secrets.token_hex(16))')"
        set +e
        python3 "$ROOT/tools/title_exterior_atomic_publish.py" rollback-acquire \
            --lock-path "$lock" --token-path "$token" --mutex-path "$mutex" \
            --owner-pid "$$" --owner-nonce "$nonce" \
            --staging-anchor "$anchor" --staging-anchor-identity 1:1
        rc=$?
        set -e
        [[ "$rc" == 0 && ! -e "$lock" && ! -e "$token" && ! -e "$anchor" && -e "$mutex" ]] || return 125
        assert_mutex_unlocked "$mutex"
        unlink "$mutex"
        rmdir "$case_root"
        printf 'new-lock-rollback-idempotent: rc=0 all-absent=1 mutex-unlocked=1 residue=0 process=0\n'
    }

    run_new_lock_return75() {
        local case_root lock mutex token staging anchor nonce anchor_inode record rc
        case_root="$(mktemp -d /private/tmp/tsuri_title_e6a_new_lock-75.XXXXXX)"
        assert_new_case_root_layout "$case_root" tsuri_title_e6a_new_lock-75.
        lock="$case_root/tsuri_title_exterior_evidence_publish.lock"; mutex="$lock.mutex"; token="$lock.owner_token"; nonce="$(python3 -c 'import secrets; print(secrets.token_hex(16))')"; staging="$case_root/.${token##*/}.$nonce.pending"; anchor="$staging.anchor"; printf -v record 'PENDING\t%s\t%s' "$nonce" "$(basename "$staging")"
        title_exterior_create_durable_anchor_into anchor_inode "$anchor" "$record"
        /usr/bin/shlock -p "$$" -f "$lock"
        set +e; python3 "$ROOT/tools/title_exterior_atomic_publish.py" try-acquire --lock-path "$lock" --token-path "$token" --mutex-path "$mutex" --owner-pid "$$" --owner-nonce "$nonce" --staging-anchor "$anchor" --staging-anchor-identity "$anchor_inode" >/dev/null 2>"$case_root/err"; rc=$?; set -e
        title_exterior_remove_durable_anchor "$anchor" "$anchor_inode" "$record"
        assert_mutex_unlocked "$mutex"
        [[ "$rc" == 75 && -e "$lock" && ! -e "$token" && ! -e "$anchor" ]] || return 125
        unlink "$lock"; unlink "$mutex"; unlink "$case_root/err"; rmdir "$case_root"
        printf 'new-lock-return75: rc=75 unlocked=1 anchor=0 residue=0\n'
    }

    run_new_lock_token_existing() {
        local case_root lock mutex token staging anchor nonce anchor_inode record rc
        case_root="$(mktemp -d /private/tmp/tsuri_title_e6a_new_lock-token.XXXXXX)"
        assert_new_case_root_layout "$case_root" tsuri_title_e6a_new_lock-token.
        lock="$case_root/tsuri_title_exterior_evidence_publish.lock"; mutex="$lock.mutex"; token="$lock.owner_token"; nonce="$(python3 -c 'import secrets; print(secrets.token_hex(16))')"; staging="$case_root/.${token##*/}.$nonce.pending"; anchor="$staging.anchor"; printf -v record 'PENDING\t%s\t%s' "$nonce" "$(basename "$staging")"
        title_exterior_create_durable_anchor_into anchor_inode "$anchor" "$record"
        printf 'existing-token\n' >"$token"; chmod 600 "$token"
        set +e; python3 "$ROOT/tools/title_exterior_atomic_publish.py" try-acquire --lock-path "$lock" --token-path "$token" --mutex-path "$mutex" --owner-pid "$$" --owner-nonce "$nonce" --staging-anchor "$anchor" --staging-anchor-identity "$anchor_inode" >/dev/null 2>"$case_root/err"; rc=$?; set -e
        assert_mutex_unlocked "$mutex"
        [[ "$rc" == 125 && -e "$lock" && -e "$token" && ! -e "$anchor" ]] || return 125
        unlink "$lock"; unlink "$token"; unlink "$mutex"; unlink "$case_root/err"; rmdir "$case_root"
        printf 'new-lock-token-existing: rc=125 token=retained unlocked=1 residue=0\n'
    }

    run_new_lock_fifo() {
        local case_root lock mutex token staging anchor nonce anchor_inode record rc
        case_root="$(mktemp -d /private/tmp/tsuri_title_e6a_new_lock-fifo.XXXXXX)"
        assert_new_case_root_layout "$case_root" tsuri_title_e6a_new_lock-fifo.
        lock="$case_root/tsuri_title_exterior_evidence_publish.lock"; mutex="$lock.mutex"; token="$lock.owner_token"; nonce="$(python3 -c 'import secrets; print(secrets.token_hex(16))')"; staging="$case_root/.${token##*/}.$nonce.pending"; anchor="$staging.anchor"; printf -v record 'PENDING\t%s\t%s' "$nonce" "$(basename "$staging")"
        title_exterior_create_durable_anchor_into anchor_inode "$anchor" "$record"
        mkfifo "$staging"
        set +e; python3 "$ROOT/tools/title_exterior_atomic_publish.py" try-acquire --lock-path "$lock" --token-path "$token" --mutex-path "$mutex" --owner-pid "$$" --owner-nonce "$nonce" --staging-anchor "$anchor" --staging-anchor-identity "$anchor_inode" >/dev/null 2>"$case_root/err"; rc=$?; set -e
        assert_mutex_unlocked "$mutex"
        [[ "$rc" == 125 && -p "$staging" && -e "$anchor" && ! -e "$token" && ! -e "$lock" ]] || return 125
        unlink "$staging"; unlink "$anchor"; unlink "$mutex"; unlink "$case_root/err"; rmdir "$case_root"
        printf 'new-lock-fifo: rc=125 fifo=retained anchor=retained unlocked=1 residue=0\n'
    }

    run_new_precreate_replacement() {
        local case_root source_path target_path manifest anchor gate child helper_rc anchor_inode nonce temp_name temp temp_identity replacement_anchor_inode replacement_temp_inode cleanup_rc
        case_root="$(mktemp -d /private/tmp/tsuri_title_e6a_new_precreate.XXXXXX)"
        assert_new_case_root_layout "$case_root" tsuri_title_e6a_new_precreate.
        source_path="$case_root/source.txt"; target_path="$case_root/target.txt"; manifest="$case_root/precreate.manifest"; anchor="$manifest.identity.anchor"; gate="$case_root/gate"; printf 'source\n' >"$source_path"; printf 'target\n' >"$target_path"; : >"$gate"; chmod 600 "$gate"
        assert_new_case_gate_layout "$gate" "$case_root"
        spawn_owned_actor child CONTRACT_GATE_CHILD precreate-replacement "$harness_pid" 1 "$case_root/out" "$case_root/err" -- \
			env TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$case_root" TSURI_TITLE_EXTERIOR_SAME_STATE_FOCUSED=1 TSURI_TITLE_EXTERIOR_CAPTURE_TEMP_PARENT="$case_root" TSURI_TITLE_EXTERIOR_STAGE_TEMP_MANIFEST="$manifest" TSURI_TITLE_EXTERIOR_STAGE_PRECREATE_ANCHOR_GATE="$gate" TSURI_TITLE_EXTERIOR_RESOURCE_PROBE=precreate TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR=/private/tmp/tsuri_title_exterior_evidence_publish.lock \
			bash "$ROOT/tools/title_exterior_same_state_capture.sh" "$source_path" "$target_path" || return 125
        for _wait in $(seq 1 600); do [[ -s "$gate" ]] && break; sleep .02; done
        [[ -s "$gate" ]] || return 125
        helper_rc="$(<"$gate")"; kill -KILL "$helper_rc"; unlink "$gate"; wait_owned_child_registered "$child" 2>/dev/null || true
        anchor_inode="$(stat -f '%d:%i' "$anchor")"; nonce="$(awk -F '\t' 'NR==1 {print $2}' "$anchor")"; temp_name="$(awk -F '\t' 'NR==1 {print $3}' "$anchor")"; temp="$case_root/$temp_name"; temp_identity="$(awk -F '\t' 'NR==1 {print $4}' "$anchor")"; unlink "$anchor"; unlink "$temp"; : >"$anchor"; chmod 600 "$anchor"; : >"$temp"; chmod 600 "$temp"; replacement_anchor_inode="$(stat -f '%d:%i' "$anchor")"; replacement_temp_inode="$(stat -f '%d:%i' "$temp")"
        set +e
        env TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$case_root" TSURI_TITLE_EXTERIOR_SAME_STATE_FOCUSED=1 TSURI_TITLE_EXTERIOR_CAPTURE_TEMP_PARENT="$case_root" TSURI_TITLE_EXTERIOR_RESOURCE_PROBE=cleanup-precreate TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR=/private/tmp/tsuri_title_exterior_evidence_publish.lock bash "$ROOT/tools/title_exterior_same_state_capture.sh" "$temp_name" "$case_root" "$temp_identity" "$manifest" "" "$manifest.identity" "$anchor" "$anchor_inode" "$nonce" >/dev/null 2>"$case_root/cleanup.err"
        cleanup_rc=$?; set -e
        [[ "$helper_rc" =~ ^[0-9]+$ && "$cleanup_rc" == 125 && "$(stat -f '%d:%i' "$anchor")" == "$replacement_anchor_inode" && "$(stat -f '%d:%i' "$temp")" == "$replacement_temp_inode" && ! -e "$manifest" ]] || return 125
        for candidate in "$source_path" "$target_path" "$anchor" "$temp" "$case_root/out" "$case_root/err" "$case_root/cleanup.err"; do [[ -e "$candidate" ]] && unlink "$candidate"; done; rmdir "$case_root"
        printf 'new-precreate-replacement: rc=125 replacement=retained manifest=0 residue=0\n'
    }

    run_new_precreate_fifo() {
        local case_root source_path target_path manifest anchor gate child helper_rc nonce temp_name temp temp_identity cleanup_rc
        case_root="$(mktemp -d /private/tmp/tsuri_title_e6a_new_precreate-fifo.XXXXXX)"
        assert_new_case_root_layout "$case_root" tsuri_title_e6a_new_precreate-fifo.
        source_path="$case_root/source.txt"; target_path="$case_root/target.txt"; manifest="$case_root/precreate.manifest"; anchor="$manifest.identity.anchor"; gate="$case_root/gate"; printf 'source\n' >"$source_path"; printf 'target\n' >"$target_path"; : >"$gate"; chmod 600 "$gate"; assert_new_case_gate_layout "$gate" "$case_root"
        spawn_owned_actor child CONTRACT_GATE_CHILD precreate-fifo "$harness_pid" 1 "$case_root/out" "$case_root/err" -- \
			env TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$case_root" TSURI_TITLE_EXTERIOR_SAME_STATE_FOCUSED=1 TSURI_TITLE_EXTERIOR_CAPTURE_TEMP_PARENT="$case_root" TSURI_TITLE_EXTERIOR_STAGE_TEMP_MANIFEST="$manifest" TSURI_TITLE_EXTERIOR_STAGE_PRECREATE_ANCHOR_GATE="$gate" TSURI_TITLE_EXTERIOR_RESOURCE_PROBE=precreate \
			bash "$ROOT/tools/title_exterior_same_state_capture.sh" "$source_path" "$target_path" || return 125
        for _wait in $(seq 1 600); do [[ -s "$gate" ]] && break; sleep .02; done; helper_rc="$(<"$gate")"; [[ "$helper_rc" =~ ^[0-9]+$ ]] || return 125; kill -KILL "$helper_rc"; unlink "$gate"; wait_owned_child_registered "$child" 2>/dev/null || true
        temp_name="$(awk -F '\t' 'NR==1 {print $3}' "$anchor")"; temp="$case_root/$temp_name"; temp_identity="$(awk -F '\t' 'NR==1 {print $4}' "$anchor")"; unlink "$temp"; mkfifo "$temp"
        set +e; env TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$case_root" TSURI_TITLE_EXTERIOR_SAME_STATE_FOCUSED=1 TSURI_TITLE_EXTERIOR_CAPTURE_TEMP_PARENT="$case_root" TSURI_TITLE_EXTERIOR_RESOURCE_PROBE=cleanup-precreate bash "$ROOT/tools/title_exterior_same_state_capture.sh" "$temp_name" "$case_root" "$temp_identity" "$manifest" "" "$manifest.identity" "$anchor" "$(stat -f '%d:%i' "$anchor")" "$(awk -F '\t' 'NR==1 {print $2}' "$anchor")" >/dev/null 2>"$case_root/cleanup.err"; cleanup_rc=$?; set -e
        [[ "$cleanup_rc" == 125 && -p "$temp" && -e "$anchor" && ! -e "$manifest" && "$(<"$target_path")" == target* ]] || return 125
        unlink "$temp"; unlink "$anchor"; unlink "$case_root/out"; unlink "$case_root/err"; unlink "$case_root/cleanup.err"; unlink "$source_path"; unlink "$target_path"; rmdir "$case_root"
        printf 'new-precreate-fifo: rc=125 fifo=retained anchor=retained target=unchanged residue=0\n'
    }

    run_new_precreate_extra_hardlink() {
        local case_root source_path target_path manifest anchor gate child temp_name temp temp_identity identity_name identity_path identity_inode main_name main_path main_inode cleanup_rc
        case_root="$(mktemp -d /private/tmp/tsuri_title_e6a_new_precreate-extra.XXXXXX)"
        assert_new_case_root_layout "$case_root" tsuri_title_e6a_new_precreate-extra.
        source_path="$case_root/source.txt"; target_path="$case_root/target.txt"; manifest="$case_root/precreate.manifest"; anchor="$manifest.identity.anchor"; gate="$case_root/gate"; printf 'source\n' >"$source_path"; printf 'target\n' >"$target_path"; : >"$gate"; chmod 600 "$gate"; assert_new_case_gate_layout "$gate" "$case_root"
        spawn_owned_actor child CONTRACT_GATE_CHILD precreate-hardlink "$harness_pid" 1 "$case_root/out" "$case_root/err" -- \
			env TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$case_root" TSURI_TITLE_EXTERIOR_SAME_STATE_FOCUSED=1 TSURI_TITLE_EXTERIOR_CAPTURE_TEMP_PARENT="$case_root" TSURI_TITLE_EXTERIOR_STAGE_TEMP_MANIFEST="$manifest" TSURI_TITLE_EXTERIOR_STAGE_PRECREATE_ANCHOR_GATE="$gate" TSURI_TITLE_EXTERIOR_RESOURCE_PROBE=precreate \
			bash "$ROOT/tools/title_exterior_same_state_capture.sh" "$source_path" "$target_path" || return 125
        for _wait in $(seq 1 600); do [[ -s "$gate" ]] && break; sleep .02; done; [[ -s "$gate" && -f "$anchor" ]] || return 125; temp_name="$(awk -F '\t' 'NR==1 {print $3}' "$anchor")"; temp="$case_root/$temp_name"; temp_identity="$(awk -F '\t' 'NR==1 {print $4}' "$anchor")"; ln "$temp" "$case_root/extra"; unlink "$gate"; wait_owned_child_registered "$child" 2>/dev/null || return 125
        identity_name="$(awk -F '\t' 'NR==1 {print $8}' "$anchor")"; identity_path="$case_root/$identity_name"; identity_inode="$(awk -F '\t' 'NR==1 {print $9}' "$anchor")"; main_name="$(awk -F '\t' 'NR==1 {print $12}' "$anchor")"; main_path="$case_root/$main_name"; main_inode="$(awk -F '\t' 'NR==1 {print $13}' "$anchor")"
        set +e; env TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$case_root" TSURI_TITLE_EXTERIOR_SAME_STATE_FOCUSED=1 TSURI_TITLE_EXTERIOR_CAPTURE_TEMP_PARENT="$case_root" TSURI_TITLE_EXTERIOR_RESOURCE_PROBE=cleanup-precreate bash "$ROOT/tools/title_exterior_same_state_capture.sh" "$temp_name" "$case_root" "$temp_identity" "$main_path" "$main_inode" "$identity_path" "$anchor" "$(stat -f '%d:%i' "$anchor")" "$(awk -F '\t' 'NR==1 {print $2}' "$anchor")" >/dev/null 2>"$case_root/cleanup.err"; cleanup_rc=$?; set -e
        [[ "$cleanup_rc" == 125 && -e "$temp" && -e "$case_root/extra" && -e "$anchor" && -e "$manifest" ]] || return 125
        unlink "$case_root/extra"; unlink "$temp"; unlink "$anchor"; unlink "$main_path"; unlink "$identity_path"; unlink "$case_root/out"; unlink "$case_root/err"; unlink "$case_root/cleanup.err"; unlink "$source_path"; unlink "$target_path"; rmdir "$case_root"
        printf 'new-precreate-extra-hardlink: rc=125 temp=retained extra=retained anchor=retained residue=0\n'
    }

    run_new_precreate_complete_kill() {
        local case_root source_path target_path manifest anchor gate child helper_pid child_rc
        case_root="$(mktemp -d /private/tmp/tsuri_title_e6a_new_precreate-complete.XXXXXX)"
        assert_new_case_root_layout "$case_root" tsuri_title_e6a_new_precreate-complete.
        source_path="$case_root/source.txt"; target_path="$case_root/target.txt"
        manifest="$case_root/precreate.manifest"; anchor="$manifest.identity.anchor"; gate="$case_root/gate"
        printf 'source\n' >"$source_path"; printf 'target\n' >"$target_path"; : >"$gate"; chmod 600 "$gate"
        assert_new_case_gate_layout "$gate" "$case_root"
        spawn_owned_actor child CONTRACT_GATE_CHILD precreate-complete "$harness_pid" 1 "$case_root/out" "$case_root/err" -- \
			env TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$case_root" \
			TSURI_TITLE_EXTERIOR_SAME_STATE_FOCUSED=1 TSURI_TITLE_EXTERIOR_CAPTURE_TEMP_PARENT="$case_root" \
			TSURI_TITLE_EXTERIOR_STAGE_TEMP_MANIFEST="$manifest" \
			TSURI_TITLE_EXTERIOR_STAGE_PRECREATE_COMPLETE_GATE="$gate" \
			TSURI_TITLE_EXTERIOR_RESOURCE_PROBE=precreate \
			bash "$ROOT/tools/title_exterior_same_state_capture.sh" "$source_path" "$target_path" || return 125
        for _wait in $(seq 1 3000); do [[ -s "$gate" ]] && break; sleep .02; done
        [[ -s "$gate" ]] || return 125
        helper_pid="$(<"$gate")"; [[ "$helper_pid" =~ ^[0-9]+$ ]] || return 125
        kill -KILL "$helper_pid"; unlink "$gate"
        set +e; wait_owned_child_registered "$child"; child_rc=$?; set -e
        [[ "$child_rc" == 125 ]] || return 125
        [[ "$(<"$target_path")" == target* ]] || return 125
        [[ ! -e "$manifest" && ! -L "$manifest" && ! -e "$manifest.identity" && ! -L "$manifest.identity" && ! -e "$anchor" && ! -L "$anchor" ]] || return 125
        [[ -z "$(find "$case_root" -maxdepth 1 \( -name '.u04_same_state_stage.*' -o -name '..u04_same_state_stage.*.atomic.*' \) -print -quit)" ]] || return 125
        unlink "$source_path"; unlink "$target_path"; unlink "$case_root/out"; unlink "$case_root/err"; rmdir "$case_root"
        printf 'new-precreate-complete-kill: rc=125 target=unchanged complete-after-fsync=1 residue=0 process=0\n'
    }

    run_new_unknown_namespace() {
        local case_root="$fixture_root/new-unknown-namespace" before
        mkdir "$case_root"; before="$(mktemp /private/tmp/tsuri_title_e6a_snapshot.XXXXXX)"; snapshot_namespace "$fixture_root" "$before"; printf 'unexpected\n' >"$case_root/unknown.namespace"
        set +e; assert_namespace_unchanged "$before" "$fixture_root"; local assertion_rc=$?; set -e
        [[ "$assertion_rc" == 125 ]] || return 125
        unlink "$case_root/unknown.namespace"; snapshot_namespace "$fixture_root" "$before"; unlink "$before"; rmdir "$case_root"
        printf 'new-unknown-namespace: rc=125 residue-detected=1 residue=0\n'
    }

    run_new_live_group() {
        local case_root="$fixture_root/new-live-group" python_bin ready_inode ready_record pending_record sleep_ready release_pipe handoff_ack
        local wait_before_live wait_after_live
        mkdir "$case_root"
        # macOS installations do not uniformly ship an external setsid.  The
        # owned fixture creates the session/group in Python before spawning its
        # direct child, then the contract authenticates the stable PID/start/
        # PPID/PGID handshake and scans the whole group before harness cleanup.
        python_bin="$(python3 -c 'import sys; print(sys.executable)')" || return 125
        [[ -x "$python_bin" ]] || return 125
        sleep_ready="$case_root/sleep.ready"
        release_pipe="$case_root/release.pipe"
        handoff_ack="$case_root/sleep.ack"
        wait_before_live="$owned_wait_count"
        begin_owned_spawn_publication live-supervisor || return 125
        "$python_bin" - "$case_root/out" "$sleep_ready" "$release_pipe" "$handoff_ack" <<'PY' &
import os
import atexit
import signal
import subprocess
import stat
import sys
import time
import secrets

os.setsid()
output_path, ready_path, release_path, ack_path = sys.argv[1:]
common_flags = (os.O_RDONLY | getattr(os, "O_DIRECTORY", 0)
               | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0)
               | getattr(os, "O_CLOEXEC", 0))
parent_fd = os.open(os.path.dirname(output_path), common_flags)
os.mkfifo(release_path, 0o600)
os.fsync(parent_fd)
release_flags = (os.O_RDWR | os.O_NONBLOCK | getattr(os, "O_NOFOLLOW", 0)
                 | getattr(os, "O_CLOEXEC", 0))
release_fd = os.open(release_path, release_flags)
generation = secrets.token_hex(16)
ready_fd = -1
child = None
cleanup_active = False
pending_signal = 0
spawn_in_progress = True
authority_relinquished = False

def cleanup_worker():
    global cleanup_active
    if authority_relinquished or cleanup_active or child is None:
        return
    cleanup_active = True
    try:
        if child.poll() is None:
            child.terminate()
            try:
                child.wait(timeout=1.0)
            except subprocess.TimeoutExpired:
                child.kill()
                child.wait(timeout=1.0)
    finally:
        cleanup_active = False

def abort_signal(signum, _frame):
	global pending_signal
	if spawn_in_progress or child is None:
		pending_signal = signum
		return
	cleanup_worker()
	raise SystemExit(128 + signum)

for signum in (signal.SIGHUP, signal.SIGINT, signal.SIGTERM):
    signal.signal(signum, abort_signal)
atexit.register(cleanup_worker)

worker = r'''
import os, signal, sys
for _signum in (signal.SIGHUP, signal.SIGINT, signal.SIGTERM):
    signal.signal(_signum, signal.SIG_DFL)
control_fd = int(sys.argv[1])
while True:
    try:
        data = os.read(control_fd, 64)
    except BlockingIOError:
        continue
    if data:
        break
os.close(control_fd)
os.execvp("sleep", ["sleep", "30"])
'''
worker_read_fd = os.dup(release_fd)
os.set_inheritable(worker_read_fd, True)
child = subprocess.Popen([sys.executable, "-c", worker, str(worker_read_fd)], pass_fds=(worker_read_fd,))
spawn_in_progress = False
os.close(worker_read_fd)
os.close(release_fd)
release_fd = -1
if pending_signal:
    cleanup_worker()
    raise SystemExit(128 + pending_signal)

def snapshot():
    line = subprocess.check_output(
        ["ps", "-o", "pid=,lstart=,ppid=,pgid=,sess=,state=,command=", "-p", str(child.pid)],
        text=True,
    ).strip()
    fields = line.split(None, 10)
    if len(fields) < 11 or fields[0] != str(child.pid):
        raise RuntimeError("incomplete worker snapshot")
    return {
        "pid": fields[0], "start": " ".join(fields[1:6]), "ppid": fields[6],
        "pgid": fields[7], "sid": fields[8], "state": fields[9], "command": fields[10],
    }

def write_ready(fields, create=False):
    name = os.path.basename(ready_path)
    temp_name = "." + name + "." + generation + ".next"
    flags = (os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0)
             | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_CLOEXEC", 0))
    fd = os.open(temp_name, flags, 0o600, dir_fd=parent_fd)
    identity = (os.fstat(fd).st_dev, os.fstat(fd).st_ino)
    committed = False
    payload = (fields + "\n").encode("ascii")
    try:
        written = 0
        while written < len(payload):
            written += os.write(fd, payload[written:])
        value = os.fstat(fd)
        if (not stat.S_ISREG(value.st_mode) or value.st_uid != os.getuid()
                or stat.S_IMODE(value.st_mode) != 0o600 or value.st_nlink != 1
                or (value.st_dev, value.st_ino) != identity):
            raise SystemExit(125)
        os.fsync(fd)
        os.replace(temp_name, name, src_dir_fd=parent_fd, dst_dir_fd=parent_fd)
        os.fsync(parent_fd)
        committed = True
    finally:
        os.close(fd)
        if not committed:
            try:
                path_value = os.stat(temp_name, dir_fd=parent_fd, follow_symlinks=False)
                if (path_value.st_dev, path_value.st_ino) == identity:
                    os.unlink(temp_name, dir_fd=parent_fd)
                    os.fsync(parent_fd)
            except OSError:
                pass

pending = snapshot()
if pending["state"].startswith("Z"):
    raise SystemExit(125)
write_ready("\t".join(("PENDING", generation, pending["pid"], pending["start"], pending["ppid"], pending["pgid"], pending["sid"])), create=True)
previous = None
for _ in range(200):
    current = snapshot()
    if (current["state"] and not current["state"].startswith("Z")
            and current["command"].startswith("sleep") and current == previous):
        break
    previous = current
    time.sleep(0.01)
else:
    raise SystemExit(125)
write_ready("\t".join((current["pid"], current["start"], current["ppid"], current["pgid"],
                       current["sid"], current["state"], current["command"], generation, "sleep")))
ack_fd = -1
expected_ack = "\t".join(("ACK", generation, current["pid"], current["start"], current["ppid"], current["pgid"], current["sid"]))
while True:
    try:
        ack_fd = os.open(os.path.basename(ack_path), os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0)
                         | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_CLOEXEC", 0), dir_fd=parent_fd)
        ack_stat = os.fstat(ack_fd)
        ack_path_stat = os.stat(os.path.basename(ack_path), dir_fd=parent_fd, follow_symlinks=False)
        payload = os.read(ack_fd, 4096).decode("ascii").rstrip("\n")
        if (not stat.S_ISREG(ack_stat.st_mode) or ack_stat.st_uid != os.getuid()
                or stat.S_IMODE(ack_stat.st_mode) != 0o600 or ack_stat.st_nlink != 1
                or (ack_stat.st_dev, ack_stat.st_ino) != (ack_path_stat.st_dev, ack_path_stat.st_ino)
                or payload != expected_ack):
            raise SystemExit(125)
        break
    except FileNotFoundError:
        time.sleep(0.01)
    finally:
        if ack_fd >= 0:
            os.close(ack_fd)
            ack_fd = -1
authority_relinquished = True
if release_fd >= 0:
    os.close(release_fd)
    release_fd = -1
os.unlink(release_path)
os.unlink(ack_path)
os.fsync(parent_fd)
os.close(parent_fd)
parent_fd = -1
raise SystemExit(0)
PY
			new_pid=$!
			publish_owned_spawn new "$new_pid" "$harness_pid" 1 || return 125
        [[ "$new_pid" == "$new_group" && "$new_pid" == "$new_sid" ]] || return 125
		for _ready_try in $(seq 1 200); do [[ -s "$sleep_ready" ]] && break; sleep 0.01; done
	        [[ -s "$sleep_ready" && ! -L "$sleep_ready" ]] || return 125
	        ready_inode="$(stat -f '%d:%i' "$sleep_ready")" || return 125
	        pending_record="$(read_live_group_pending_record "$sleep_ready" "$ready_inode")" || return 125
	        IFS=$'\t' read -r sleep_generation sleep_pid sleep_start sleep_parent sleep_group sleep_sid <<<"$pending_record"
	        [[ "$sleep_pid" =~ ^[1-9][0-9]*$ && "$sleep_group" =~ ^[1-9][0-9]*$ && "$sleep_sid" =~ ^[1-9][0-9]*$ && -n "$sleep_start" && "$sleep_parent" == "$new_pid" && "$sleep_group" == "$new_group" && "$sleep_sid" == "$new_sid" ]] || return 125
        printf 'GO\n' >"$release_pipe" || return 125
		ready_state=""
		for _ready_try in $(seq 1 200); do
			ready_state="$(read_live_group_state "$sleep_ready")" || return 125
			if [[ "$ready_state" == PENDING$'\t'* ]]; then
				IFS=$'\t' read -r _pending_state pending_generation pending_pid pending_start pending_parent pending_group pending_sid <<<"$ready_state"
				[[ "$pending_generation" == "$sleep_generation" ]] || return 125
				sleep 0.01
				continue
			fi
			[[ "$ready_state" == READY$'\t'* ]] || return 125
			ready_record="${ready_state#READY$'\t'}"
			break
		done
		[[ "$ready_record" == *$'\t'* ]] || return 125
		IFS=$'\t' read -r sleep_pid sleep_start sleep_parent sleep_group sleep_sid sleep_state sleep_command sleep_generation sleep_role <<<"$ready_record"
		[[ "$sleep_generation" =~ ^[0-9a-f]{32}$ && "$sleep_role" == "sleep" && "$sleep_state" != Z* ]] || return 125
		new_survivor_start="$sleep_start"
		new_survivor_parent="$sleep_parent"
		new_survivor_group="$sleep_group"
		new_survivor_sid="$sleep_sid"
		new_survivor_command="$sleep_command"
		new_survivor_generation="$sleep_generation"
		new_survivor_role="$sleep_role"
		new_survivor_pid="$sleep_pid"
			record_owned_process new_survivor "$sleep_pid" "$new_pid" "$sleep_generation" "$sleep_role" no-wait || return 125
		python3 - "$handoff_ack" "$sleep_generation" "$sleep_pid" "$sleep_start" "$sleep_parent" "$sleep_group" "$sleep_sid" <<'PY'
import os
import stat
import sys
from pathlib import Path

path = Path(sys.argv[1])
payload = ("ACK\t" + "\t".join(sys.argv[2:]) + "\n").encode("ascii")
parent_fd = os.open(path.parent, os.O_RDONLY | getattr(os, "O_DIRECTORY", 0)
                    | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0)
                    | getattr(os, "O_CLOEXEC", 0))
try:
    fd = os.open(path.name, os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0)
                 | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_CLOEXEC", 0), 0o600, dir_fd=parent_fd)
    try:
        os.write(fd, payload)
        os.fsync(fd)
        value = os.fstat(fd)
        assert stat.S_ISREG(value.st_mode) and value.st_uid == os.getuid() and value.st_nlink == 1
    finally:
        os.close(fd)
    os.fsync(parent_fd)
finally:
    os.close(parent_fd)
PY
		wait_owned_child_once "$new_pid" "$new_generation" live-supervisor "$new_start" || return 125
		wait_after_live="$owned_wait_count"
		[[ "$((wait_after_live - wait_before_live))" == "1" ]] || return 125
		new_pid=""
        python3 - "$sleep_ready" "$sleep_pid" "$sleep_start" "$sleep_group" "$sleep_sid" "$sleep_command" <<'PY'
import subprocess
import sys

_, pid_text, expected_start, expected_group, expected_sid, expected_command = sys.argv
pid = int(pid_text)
def one(option):
    return subprocess.check_output(["ps", "-o", option + "=", "-p", str(pid)], text=True).strip()
if one("lstart") != expected_start or one("pgid") != expected_group or one("sess") != expected_sid:
    raise SystemExit(125)
if one("state").startswith("Z") or one("command") != expected_command:
    raise SystemExit(125)
PY
		terminate_survivor_owned "$sleep_pid" "$sleep_start" "$sleep_parent" "$sleep_group" "$sleep_sid" "$sleep_command" "$sleep_generation" "$sleep_role" || return 125
		wait_for_owned_group_gone "$new_group" || return 125
		ready_inode="$(stat -f '%d:%i' "$sleep_ready")" || return 125
		new_survivor_pid=""
		new_survivor_start=""
		new_survivor_parent=""
		new_survivor_group=""
		new_survivor_sid=""
		new_survivor_command=""
		new_survivor_generation=""
		new_survivor_role=""
        remove_live_group_record "$sleep_ready" "$ready_inode" || return 125
        unlink "$case_root/out"; rmdir "$case_root"
        printf 'new-live-group: rc=0 leader-only=1 group-signal=0 wait=1 process-group=0 residue=0\n'
    }

    case "${TSURI_ATOMIC_MUTEX_CONTRACT_CASE:-}" in
        root-reservation-kill) run_new_root_partial_kill reservation; authorize_harness_cleanup || exit 125; exit 0 ;;
        root-missing-identity) run_new_root_missing_identity; authorize_harness_cleanup || exit 125; exit 0 ;;
        root-rename-after-ack) run_new_root_rename_after_ack; authorize_harness_cleanup || exit 125; exit 0 ;;
        ack-forged-sigusr1) run_new_forged_ack_signal; authorize_harness_cleanup || exit 125; exit 0 ;;
        stale-gate-pid) run_new_stale_gate_pid; authorize_harness_cleanup || exit 125; exit 0 ;;
        root-mkdir-kill) run_new_root_partial_kill mkdir; authorize_harness_cleanup || exit 125; exit 0 ;;
        barrier-extra-hardlink) run_new_barrier_extra_hardlink; authorize_harness_cleanup || exit 125; exit 0 ;;
        barrier-post-link-kill) run_new_barrier_post_link_kill; authorize_harness_cleanup || exit 125; exit 0 ;;
        barrier-replacement) run_new_barrier_replacement; authorize_harness_cleanup || exit 125; exit 0 ;;
        barrier-retire-signal) run_new_barrier_retire_signal; authorize_harness_cleanup || exit 125; exit 0 ;;
        lock-success) run_new_lock_success; authorize_harness_cleanup || exit 125; exit 0 ;;
        lock-return75) run_new_lock_return75; authorize_harness_cleanup || exit 125; exit 0 ;;
        lock-token-existing) run_new_lock_token_existing; authorize_harness_cleanup || exit 125; exit 0 ;;
        lock-rollback-idempotent) run_new_lock_rollback_idempotent; authorize_harness_cleanup || exit 125; exit 0 ;;
        lock-fifo) run_new_lock_fifo; authorize_harness_cleanup || exit 125; exit 0 ;;
        lock-replacement) run_new_lock_replacement; authorize_harness_cleanup || exit 125; exit 0 ;;
        precreate-fifo) run_new_precreate_fifo; authorize_harness_cleanup || exit 125; exit 0 ;;
        precreate-extra-hardlink) run_new_precreate_extra_hardlink; authorize_harness_cleanup || exit 125; exit 0 ;;
        precreate-replacement) run_new_precreate_replacement; authorize_harness_cleanup || exit 125; exit 0 ;;
        precreate-complete-kill) run_new_precreate_complete_kill; authorize_harness_cleanup || exit 125; exit 0 ;;
        live-group) run_new_live_group; authorize_harness_cleanup || exit 125; exit 0 ;;
    esac
    run_new_forged_ack_signal
    run_new_stale_gate_pid
    run_new_root_partial_kill reservation
    run_new_root_partial_kill mkdir
    run_new_root_replacement
    run_new_root_missing_identity
    run_new_root_rename_after_ack
    run_new_barrier_replacement
    run_new_barrier_extra_hardlink
    run_new_barrier_post_link_kill
    run_new_barrier_retire_signal
    run_new_lock_success
    run_new_lock_return75
    run_new_lock_token_existing
    run_new_lock_fifo
    run_new_lock_replacement
    run_new_precreate_fifo
    run_new_precreate_extra_hardlink
    run_new_precreate_replacement
    run_new_precreate_complete_kill
    run_new_unknown_namespace
    run_new_live_group
    authorize_harness_cleanup || exit 125
    exit 0
fi

if [[ "${TSURI_ATOMIC_MUTEX_CONTRACT_MODE:-}" == "barrier_pending_state_machine" ]]; then
    source "$ROOT/tools/title_exterior_evidence_lock.sh"
    export TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1
    export TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$fixture_root"

    remove_verified_fixture_entry() {
        local path="$1" expected_identity="$2" expected_content="$3"
        python3 - "$path" "$expected_identity" "$expected_content" <<'PY'
import os
import stat
import sys
from pathlib import Path

path, expected_identity, expected_content = sys.argv[1:]
expected_dev, expected_ino = (int(part) for part in expected_identity.split(":", 1))
parent_fd = os.open(Path(path).parent, os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_CLOEXEC", 0))
fd = -1
try:
    fd = os.open(Path(path).name, os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_CLOEXEC", 0), dir_fd=parent_fd)
    value = os.fstat(fd)
    path_value = os.stat(Path(path).name, dir_fd=parent_fd, follow_symlinks=False)
    assert stat.S_ISREG(value.st_mode) and value.st_uid == os.getuid()
    assert stat.S_IMODE(value.st_mode) == 0o600 and value.st_nlink == 1 and path_value.st_nlink == 1
    assert (value.st_dev, value.st_ino) == (expected_dev, expected_ino) == (path_value.st_dev, path_value.st_ino)
    assert os.read(fd, 4096).decode("ascii").rstrip("\n") == expected_content
    os.unlink(Path(path).name, dir_fd=parent_fd)
    os.fsync(parent_fd)
finally:
    if fd >= 0:
        os.close(fd)
    os.close(parent_fd)
PY
    }

    run_barrier_state_case() {
        local label="$1" state="$2" case_root
        case_root="$fixture_root/barrier-state-$label"
        local marker="$case_root/published.marker" temp="$case_root/.u04_lock_barrier_marker.$label"
        local anchor="$temp.anchor" nonce=0123456789abcdef0123456789abcdef content="barrier-$label"
        local marker_arg="$marker" expected_rc=0 state_info temp_inode marker_inode anchor_inode
        mkdir -m 700 "$case_root"
        state_info="$(python3 - "$state" "$case_root" "$marker" "$temp" "$anchor" "$nonce" "$content" <<'PY'
import os
import stat
import sys
from pathlib import Path

state, root_name, marker_name, temp_name, anchor_name, nonce, content = sys.argv[1:]
root = Path(root_name)
marker = Path(marker_name)
temp = Path(temp_name)
anchor = Path(anchor_name)
uid = os.getuid()

def create(path, data):
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    try:
        os.write(fd, data.encode("ascii"))
        os.fsync(fd)
    finally:
        os.close(fd)
    os.chmod(path, 0o600, follow_symlinks=False)

def identity(path):
    value = os.lstat(path)
    return f"{value.st_dev}:{value.st_ino}"

def write_anchor(record):
    create(anchor, record + "\n")

marker_data = content + "\n"
temp_identity = ""
marker_identity = ""
anchor_identity = ""

if state == "pre-anchor-clear":
    pass
elif state == "pending-anchor-unbound":
    write_anchor(f"PENDING\t{nonce}\t{temp.name}")
elif state == "pending3":
    write_anchor(f"PENDING\t{nonce}\t{temp.name}")
elif state == "hostile":
    create(marker, "unknown\n")
    marker_identity = identity(marker)
elif state == "hostile-temp":
    create(temp, "unknown\n")
    temp_identity = identity(temp)
elif state == "hostile-anchor":
    write_anchor(f"UNKNOWN\t{nonce}\t{temp.name}")
elif state == "retired-ack":
    create(marker, marker_data)
    marker_identity = identity(marker)
else:
    if state not in {"pending7", "pending7-temp-retired", "ready", "ready-linked", "linked", "normal-retire", "linked-temp-retired", "linked-both-absent", "anchor-retired"}:
        raise SystemExit(125)
    if state not in {"linked-temp-retired", "linked-both-absent", "anchor-retired"}:
        create(temp, marker_data)
        temp_identity = identity(temp)
    elif state == "linked-both-absent":
        create(temp, marker_data)
        temp_identity = identity(temp)
        os.unlink(temp)
    if state in {"ready-linked", "linked", "normal-retire", "anchor-retired"}:
        if not temp.exists():
            create(temp, marker_data)
            temp_identity = identity(temp)
        os.link(temp, marker)
        marker_identity = identity(marker)
    elif state == "linked-temp-retired" or state == "anchor-retired":
        create(marker, marker_data)
        marker_identity = identity(marker)
    if state == "pending7":
        record = f"PENDING\t{nonce}\t{temp.name}\t{temp_identity}\t{content}\t{uid}\t1"
    elif state in {"ready", "ready-linked"}:
        record = f"READY\t{nonce}\t{temp.name}\t{temp_identity or marker_identity}\t{content}\t{uid}\t1"
    else:
        record = f"LINKED\t{nonce}\t{temp.name}\t{temp_identity or marker_identity}\t{content}\t{uid}\t2"
    write_anchor(record)
    anchor_identity = identity(anchor)
    if state == "pending7-temp-retired":
        os.unlink(temp)
    if state == "anchor-retired":
        os.unlink(anchor)
    if state == "linked-temp-retired" or state == "anchor-retired":
        if temp.exists():
            os.unlink(temp)
if anchor.exists():
    anchor_identity = identity(anchor)
print(f"{temp_identity}|{marker_identity}|{anchor_identity}")
PY
)"
        IFS='|' read -r temp_inode marker_inode anchor_inode <<<"$state_info"
        case "$state" in
            pre-anchor-clear)
                marker_arg=""
                ;;
            pending-anchor-unbound)
                marker_arg=""
                ;;
            pending3)
                marker_arg="$marker"
                ;;
            pending7|ready|ready-linked|linked|linked-temp-retired|linked-both-absent)
                marker_arg="$marker"
                ;;
            pending7-temp-retired)
                marker_arg="$marker"
                ;;
            hostile-temp|hostile-anchor)
                marker_arg="$marker"
                expected_rc=125
                ;;
            normal-retire)
                marker_arg="$marker"
                ;;
            anchor-retired)
                marker_arg="$marker"
                ;;
            retired-ack)
                marker_arg="$marker"
                ;;
            hostile)
                marker_arg="$marker"
                expected_rc=125
                ;;
            *) return 125 ;;
        esac
        python3 - "$state" "$marker" "$temp" "$anchor" "$nonce" "$content" "$case_root" "$temp_inode" "$marker_inode" <<'PY'
import os
import stat
import sys
from pathlib import Path

state, marker_name, temp_name, anchor_name, nonce, content, root_name, temp_inode, marker_inode = sys.argv[1:]
marker = Path(marker_name)
temp = Path(temp_name)
anchor = Path(anchor_name)
uid = os.getuid()

def present(path):
    return path.exists() or path.is_symlink()

def info(path, expected_data=None):
    flags = os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_CLOEXEC", 0)
    fd = os.open(path, flags)
    try:
        value = os.fstat(fd)
        path_value = os.lstat(path)
        assert stat.S_ISREG(value.st_mode) and value.st_uid == uid
        assert stat.S_IMODE(value.st_mode) == 0o600
        assert value.st_nlink == path_value.st_nlink
        assert (value.st_dev, value.st_ino) == (path_value.st_dev, path_value.st_ino)
        data = os.read(fd, 4096)
        if expected_data is not None:
            assert data == expected_data
        return value, data
    finally:
        os.close(fd)

def assert_entry_identity(value, expected):
    if expected:
        assert f"{value.st_dev}:{value.st_ino}" == expected

if state == "pre-anchor-clear":
    assert not present(marker) and not present(temp) and not present(anchor)
elif state == "pending-anchor-unbound":
    assert not present(marker) and not present(temp)
    anchor_value, anchor_data = info(anchor, f"PENDING\t{nonce}\t{temp.name}\n".encode())
    assert anchor_value.st_nlink == 1
elif state == "hostile":
    value, marker_data = info(marker, b"unknown\n")
    assert value.st_nlink == 1
    assert not present(anchor)
elif state == "hostile-temp":
    value, temp_data = info(temp, b"unknown\n")
    assert value.st_nlink == 1 and not present(marker) and not present(anchor)
elif state == "hostile-anchor":
    value, anchor_data = info(anchor, f"UNKNOWN\t{nonce}\t{temp.name}\n".encode())
    assert value.st_nlink == 1 and not present(marker) and not present(temp)
elif state == "pending3":
    anchor_value, anchor_data = info(anchor, f"PENDING\t{nonce}\t{temp.name}\n".encode())
    fields = anchor_data.decode("ascii").splitlines()[0].split("\t")
    assert fields == ["PENDING", nonce, temp.name]
    assert anchor_value.st_nlink == 1 and not present(temp) and not present(marker)
elif state == "retired-ack":
    value, marker_data = info(marker, (content + "\n").encode())
    assert value.st_nlink == 1 and not present(anchor)
elif state == "anchor-retired":
    value, marker_data = info(marker, (content + "\n").encode())
    assert value.st_nlink == 1 and not present(anchor) and not present(temp)
else:
    anchor_value, anchor_data = info(anchor)
    fields = anchor_data.decode("ascii").splitlines()[0].split("\t")
    assert fields[1:3] == [nonce, temp.name]
    assert fields[0] in {"PENDING", "READY", "LINKED"}
    assert anchor_value.st_nlink == 1
    if state == "pending7":
        assert fields[0] == "PENDING" and len(fields) == 7 and fields[3] == temp_inode
        assert fields[4] == content and fields[5] == str(uid) and fields[6] == "1"
    elif state == "pending7-temp-retired":
        assert fields[0] == "PENDING" and len(fields) == 7 and fields[3] == temp_inode
        assert fields[4] == content and fields[5] == str(uid) and fields[6] == "1"
        assert not present(temp) and not present(marker)
    elif state in {"ready", "ready-linked"}:
        assert fields[0] == "READY" and len(fields) == 7 and fields[3] == temp_inode
        assert fields[4] == content and fields[5] == str(uid) and fields[6] == "1"
    else:
        assert fields[0] == "LINKED" and len(fields) == 7 and fields[3] == (temp_inode or marker_inode)
        assert fields[4] == content and fields[5] == str(uid) and fields[6] == "2"
    if state in {"ready-linked", "linked", "normal-retire"}:
        temp_value, _ = info(temp, (content + "\n").encode())
        marker_value, _ = info(marker, (content + "\n").encode())
        assert_entry_identity(temp_value, temp_inode)
        assert_entry_identity(marker_value, marker_inode)
        assert temp_value.st_nlink == 2 and marker_value.st_nlink == 2
    elif state in {"linked-temp-retired", "anchor-retired"}:
        marker_value, _ = info(marker, (content + "\n").encode())
        assert_entry_identity(marker_value, marker_inode)
        assert not present(temp) and marker_value.st_nlink == 1
    elif state == "linked-both-absent":
        assert not present(temp) and not present(marker)
    else:
        temp_value, _ = info(temp, (content + "\n").encode())
        assert_entry_identity(temp_value, temp_inode)
        assert temp_value.st_nlink == 1 and not present(marker)
PY
        title_exterior_barrier_marker_pending=1
        title_exterior_barrier_marker_path="$marker_arg"
        title_exterior_barrier_marker_tmp="$temp"
        title_exterior_barrier_marker_anchor="$anchor"
        title_exterior_barrier_marker_anchor_inode="$anchor_inode"
        title_exterior_barrier_marker_nonce="$nonce"
        title_exterior_barrier_marker_inode="$marker_inode"
        title_exterior_barrier_marker_owner="$(id -un)"
        title_exterior_barrier_marker_content="$content"
        title_exterior_barrier_marker_retired=0
        title_exterior_barrier_marker_keep=0
        if [[ "$state" == "pre-anchor-clear" ]]; then
            title_exterior_barrier_marker_path=""
            title_exterior_barrier_marker_tmp=""
            title_exterior_barrier_marker_anchor=""
        elif [[ "$state" == "pending-anchor-unbound" ]]; then
            title_exterior_barrier_marker_path=""
            title_exterior_barrier_marker_tmp="$temp"
            title_exterior_barrier_marker_anchor_inode=""
        fi
        if [[ "$state" == "retired-ack" ]]; then
            title_exterior_barrier_marker_anchor=""
            title_exterior_barrier_marker_anchor_inode=""
            title_exterior_barrier_marker_tmp=""
            title_exterior_barrier_marker_retired=1
			title_exterior_barrier_marker_hook_owned=1
			title_exterior_barrier_marker_hook_path="$marker"
			title_exterior_barrier_marker_hook_inode="$marker_inode"
			title_exterior_barrier_marker_hook_owner="$(id -un)"
			title_exterior_barrier_marker_hook_content="$content"
        elif [[ "$state" == "anchor-retired" ]]; then
            title_exterior_barrier_marker_retired=0
        fi
        set +e
        if [[ "$state" == "normal-retire" ]]; then
			title_exterior_copy_barrier_marker_to_hook_ledger
			local cleanup_rc=$?
			if [[ "$cleanup_rc" == "0" ]]; then
				title_exterior_acknowledge_barrier_marker \
					"$title_exterior_barrier_marker_hook_path" \
					"$title_exterior_barrier_marker_hook_tmp" \
					"$title_exterior_barrier_marker_hook_anchor" \
					"$title_exterior_barrier_marker_hook_anchor_inode" \
					"$title_exterior_barrier_marker_hook_nonce" \
					"$title_exterior_barrier_marker_hook_inode" \
					"$title_exterior_barrier_marker_hook_owner" \
					"$title_exterior_barrier_marker_hook_content"
				cleanup_rc=$?
			fi
			if [[ "$cleanup_rc" == "0" ]]; then
				title_exterior_remove_barrier_marker "$marker"
				cleanup_rc=$?
			fi
        else
			title_exterior_cleanup_barrier_marker_authority
            local cleanup_rc=$?
        fi
        set -e
        [[ "$cleanup_rc" == "$expected_rc" ]] || return 1
        if [[ "$state" == "hostile" || "$state" == "hostile-temp" || "$state" == "hostile-anchor" ]]; then
            [[ "$title_exterior_barrier_marker_pending" == "1" ]] || return 1
            if [[ "$state" == "hostile" ]]; then
                [[ -f "$marker" && ! -L "$marker" ]] || return 1
                [[ "$(stat -f '%d:%i' "$marker")" == "$marker_inode" && "$(<"$marker")" == unknown ]] || return 1
            elif [[ "$state" == "hostile-temp" ]]; then
                [[ -f "$temp" && ! -L "$temp" ]] || return 1
                [[ "$(stat -f '%d:%i' "$temp")" == "$temp_inode" && "$(<"$temp")" == unknown ]] || return 1
            else
                [[ -f "$anchor" && ! -L "$anchor" ]] || return 1
                [[ "$(stat -f '%d:%i' "$anchor")" == "$anchor_inode" && "$(<"$anchor")" == $'UNKNOWN\t'* ]] || return 1
            fi
        else
			title_exterior_barrier_marker_ledgers_clear || return 1
            [[ ! -e "$marker" && ! -L "$marker" ]] || return 1
        fi
        if [[ "$state" != "hostile" && "$state" != "hostile-temp" && "$state" != "hostile-anchor" ]]; then
            [[ ! -e "$temp" && ! -L "$temp" && ! -e "$anchor" && ! -L "$anchor" ]] || return 1
        fi
        printf 'barrier-state-%s: rc=%s marker=0 temp=0 anchor=0 ledger=0\n' "$label" "$cleanup_rc"
        if [[ "$state" == "hostile" ]]; then
            remove_verified_fixture_entry "$marker" "$marker_inode" unknown || return 1
        elif [[ "$state" == "hostile-temp" ]]; then
            remove_verified_fixture_entry "$temp" "$temp_inode" unknown || return 1
        elif [[ "$state" == "hostile-anchor" ]]; then
            remove_verified_fixture_entry "$anchor" "$anchor_inode" "$(printf 'UNKNOWN\t%s\t%s' "$nonce" "$(basename "$temp")")" || return 1
        fi
        title_exterior_clear_barrier_marker_ledger
        set +e
        python3 - "$case_root" <<'PY'
import os
import sys
root = sys.argv[1]
try:
    entries = list(os.scandir(root))
except OSError:
    raise SystemExit(125)
if entries:
    raise SystemExit(1)
PY
        local namespace_rc=$?
        set -e
        [[ "$namespace_rc" == "0" ]] || return 1
        rmdir "$case_root"
    }

    case "${TSURI_ATOMIC_MUTEX_CONTRACT_ONLY:-barrier-pending-state-machine}" in
        barrier-pre-anchor-clear) run_barrier_state_case pre-anchor-clear pre-anchor-clear ;;
        barrier-pending-anchor-unbound) run_barrier_state_case pending-anchor-unbound pending-anchor-unbound ;;
        barrier-pre-anchor-absent) run_barrier_state_case pre-anchor-absent hostile ;;
        barrier-pending3) run_barrier_state_case pending3 pending3 ;;
        barrier-pending7) run_barrier_state_case pending7 pending7 ;;
        barrier-pending7-temp-retired) run_barrier_state_case pending7-temp-retired pending7-temp-retired ;;
        barrier-hostile-temp) run_barrier_state_case hostile-temp hostile-temp ;;
        barrier-hostile-anchor) run_barrier_state_case hostile-anchor hostile-anchor ;;
        barrier-ready) run_barrier_state_case ready ready ;;
        barrier-ready-linked) run_barrier_state_case ready-linked ready-linked ;;
        barrier-linked) run_barrier_state_case linked linked ;;
        barrier-linked-temp-retired) run_barrier_state_case linked-temp-retired linked-temp-retired ;;
        barrier-linked-both-absent) run_barrier_state_case linked-both-absent linked-both-absent ;;
        barrier-normal-retire) run_barrier_state_case normal-retire normal-retire ;;
        barrier-anchor-retired) run_barrier_state_case anchor-retired anchor-retired ;;
        barrier-retired-ack) run_barrier_state_case retired-ack retired-ack ;;
        barrier-pending-state-machine)
            run_barrier_state_case pre-anchor-clear pre-anchor-clear
            run_barrier_state_case pending-anchor-unbound pending-anchor-unbound
            run_barrier_state_case pre-anchor-absent hostile
            run_barrier_state_case pending3 pending3
            run_barrier_state_case pending7 pending7
            run_barrier_state_case pending7-temp-retired pending7-temp-retired
            run_barrier_state_case hostile-temp hostile-temp
            run_barrier_state_case hostile-anchor hostile-anchor
            run_barrier_state_case ready ready
            run_barrier_state_case ready-linked ready-linked
            run_barrier_state_case linked linked
            run_barrier_state_case linked-temp-retired linked-temp-retired
            run_barrier_state_case linked-both-absent linked-both-absent
            run_barrier_state_case normal-retire normal-retire
            run_barrier_state_case anchor-retired anchor-retired
            run_barrier_state_case retired-ack retired-ack
            ;;
        *) exit 125 ;;
    esac
    authorize_harness_cleanup || exit 125
    exit 0
fi

if [[ "${TSURI_ATOMIC_MUTEX_CONTRACT_MODE:-}" == "same_state_stage_minimal" ]]; then
    # Concern E3: 協調helperのchild identity cleanupと、signalのinterrupt/commit線形化を固定する。
	run_same_state_home_retirement_subcontract() {
		local reservation_output home home_identity reservation anchor anchor_identity nonce
		local before_identity before_mode before_uid after_identity after_mode after_uid cleanup_status
		reservation_output="$(
			env TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 \
				TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$fixture_root" \
				TSURI_TITLE_EXTERIOR_RESOURCE_PROBE=reserve-home \
				bash "$ROOT/tools/title_exterior_same_state_capture.sh"
		)" || return 125
		IFS=$'\t' read -r home home_identity reservation anchor anchor_identity nonce <<<"$reservation_output"
		[[ "$home" == "$fixture_root"/tsuri_title_exterior_baseline_home.* \
			&& "$home_identity" =~ ^[0-9]+:[0-9]+$ \
			&& "$anchor_identity" =~ ^[0-9]+:[0-9]+$ \
			&& "$nonce" =~ ^[0-9a-f]{32}$ ]] || return 125
		mkdir -p "$home/Library/Application Support/tsuri_quest_umi/shader_cache"
		printf 'retire-me\n' >"$home/Library/Application Support/tsuri_quest_umi/shader_cache/cache.bin"
		before_identity="$(stat -f '%d:%i' "$home")"
		before_mode="$(stat -f '%p' "$home" | tail -c 5)"
		before_uid="$(stat -f '%u' "$home")"
		env TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 \
			TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$fixture_root" \
			TSURI_TITLE_EXTERIOR_RESOURCE_PROBE=home-retire \
			bash "$ROOT/tools/title_exterior_same_state_capture.sh" \
			"$home" "$home_identity" "$reservation" "$anchor" "$anchor_identity" "$nonce" || return 125
		after_identity="$(stat -f '%d:%i' "$home")"
		after_mode="$(stat -f '%p' "$home" | tail -c 5)"
		after_uid="$(stat -f '%u' "$home")"
		[[ "$before_identity" == "$home_identity" && "$after_identity" == "$before_identity" \
			&& "$after_mode" == "$before_mode" && "$after_uid" == "$before_uid" \
			&& -f "$reservation" && ! -L "$reservation" \
			&& -f "$anchor" && ! -L "$anchor" \
			&& -z "$(find "$home" -mindepth 1 -print -quit)" ]] || return 125
		set +e
		env TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 \
			TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$fixture_root" \
			TSURI_TITLE_EXTERIOR_RESOURCE_PROBE=cleanup-root \
			bash "$ROOT/tools/title_exterior_same_state_capture.sh" \
			"$home" "$home_identity" "$reservation" "$anchor" "$anchor_identity" "$nonce"
		cleanup_status=$?
		set -e
		[[ "$cleanup_status" == "0" && ! -e "$home" && ! -L "$home" \
			&& ! -e "$reservation" && ! -L "$reservation" \
			&& ! -e "$anchor" && ! -L "$anchor" ]] || return 125
		printf 'same-state-home-retirement: rc=0 root-inode-preserved=1 authority-retained-until-authorized=1 residue=0\n'
	}

	run_resource_probe_outside_root_refusal() {
		local outside_root outside_source target probe_status before_identity before_content
		outside_root="$(mktemp -d /private/tmp/tsuri_title_probe_outside.XXXXXX)"
		outside_source="$outside_root/source.txt"
		target="$fixture_root/probe-target.txt"
		printf 'outside-preserved\n' >"$outside_source"
		printf 'target-preserved\n' >"$target"
		before_identity="$(stat -f '%d:%i' "$outside_source")"
		before_content="$(<"$outside_source")"
		set +e
		env TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 \
			TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$fixture_root" \
			TSURI_TITLE_EXTERIOR_RESOURCE_PROBE=precreate \
			bash "$ROOT/tools/title_exterior_same_state_capture.sh" "$outside_source" "$target"
		probe_status=$?
		set -e
		[[ "$probe_status" == "125" \
			&& "$(stat -f '%d:%i' "$outside_source")" == "$before_identity" \
			&& "$(<"$outside_source")" == "$before_content" \
			&& "$(<"$target")" == "target-preserved" ]] || return 125
		unlink "$outside_source"
		rmdir "$outside_root"
		unlink "$target"
		printf 'resource-probe-outside-root: rc=125 retained=1 residue=0\n'
	}

	    run_same_state_case() {
        local case_name="$1" case_mode="$2" signal_name="${3:-}" expected_status="${4:-0}"
        local product_worktree="$fixture_root/${case_name}-worktree"
        local evidence_dir="$product_worktree/docs/qa/evidence/title"
        local lock_path="$fixture_root/tsuri_title_exterior_evidence_publish.lock"
        local target_path="$evidence_dir/published 日本語 target.png"
        local target_identity target_mode target_nlink
        local unrelated_path="$evidence_dir/unrelated-entry.txt"
        local product_log="$fixture_root/${case_name}-same-state.log"
        local marker_path="$fixture_root/${case_name}-stage.marker"
        local gate_path="$fixture_root/${case_name}-stage.gate"
        local spawn_marker_path="$fixture_root/${case_name}-spawn.marker"
        local spawn_gate_path="$fixture_root/${case_name}-spawn.gate"
		local stage_manifest_path="$fixture_root/${case_name}-stage-temp.manifest"
		local stage_pid_file="$fixture_root/${case_name}-stage-child.pid"
		local capture_ready_path="$fixture_root/critical-ready"
		local early_cleanup_marker_path="$fixture_root/${case_name}-early-cleanup.marker"
		local early_cleanup_gate_path="$fixture_root/${case_name}-early-cleanup.gate"
		local ready_path="$marker_path"
		local child_parent_record_path="$fixture_root/${case_name}-child-parent.record"
			local child_pid child_status marker_seen python_pid manifest_ready pid_ready assignment_temp_name assignment_temp_identity assignment_manifest_identity barrier_temp_path barrier_anchor_path wait_before product_worktree_identity
			wait_before="$owned_wait_count"
		if [[ "$case_mode" == "kill" ]]; then
			ready_path="$capture_ready_path"
		fi

        mkdir -p "$product_worktree/tools" "$evidence_dir"
        product_worktree_identity="$(stat -f '%d:%i' "$product_worktree")" || return 125
        cp "$ROOT/tools/title_exterior_same_state_capture.sh" "$product_worktree/tools/title_exterior_same_state_capture.sh"
        cp "$ROOT/tools/title_exterior_evidence_lock.sh" "$product_worktree/tools/title_exterior_evidence_lock.sh"
        cp "$ROOT/tools/title_exterior_atomic_publish.py" "$product_worktree/tools/title_exterior_atomic_publish.py"
        printf 'old evidence\n' >"$target_path"
        chmod 644 "$target_path"
        exec {target_hold_fd}<"$target_path" || return 125
        target_identity="$(stat -f '%d:%i' "$target_path")"
        target_mode="$(stat -f '%p' "$target_path" | tail -c 5)"
        target_nlink="$(stat -f '%l' "$target_path")"
        printf 'unrelated unchanged\n' >"$unrelated_path"

			if [[ "$case_mode" == "pre" || "$case_mode" == "post" || "$case_mode" == leader-wait-* || "$case_mode" == "spawn" || "$case_mode" == "kill" || "$case_mode" == "precreate-kill" || "$case_mode" == "precreate-assignment" || "$case_mode" == "early-signal" ]]; then
			: >"$gate_path"
			if [[ "$case_mode" == "early-signal" ]]; then
				: >"$early_cleanup_gate_path"
			fi
            if [[ "$case_mode" == "spawn" ]]; then
                : >"$spawn_gate_path"
			fi
			set +e
			begin_owned_spawn_publication same-state || return 125
			if [[ "$case_mode" == "early-signal" ]]; then
				[[ ! -e "$child_parent_record_path" && ! -L "$child_parent_record_path" ]] || return 1
				TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 \
				TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$fixture_root" \
				TSURI_TITLE_EXTERIOR_SAME_STATE_FOCUSED=1 \
				TSURI_TITLE_EXTERIOR_CAPTURE_TEMP_PARENT="$fixture_root" \
				TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR="$lock_path" \
				TSURI_TITLE_EXTERIOR_EARLY_PHASE_MARKER="$marker_path" \
				TSURI_TITLE_EXTERIOR_EARLY_PHASE_GATE="$gate_path" \
				TSURI_TITLE_EXTERIOR_BARRIER_AFTER_LINK_GATE="$gate_path" \
				TSURI_TITLE_EXTERIOR_EARLY_CLEANUP_MARKER="$early_cleanup_marker_path" \
				TSURI_TITLE_EXTERIOR_EARLY_CLEANUP_GATE="$early_cleanup_gate_path" \
					python3 - "$product_worktree/tools/title_exterior_same_state_capture.sh" "$child_parent_record_path" "$harness_pid" >"$product_log" 2>&1 <<'PY' &
import os
import signal
import sys

parent_record_path = sys.argv[2]
expected_parent = int(sys.argv[3])
observed_parent = os.getppid()
assert observed_parent == expected_parent
parent_dir = os.path.dirname(parent_record_path)
directory_fd = os.open(parent_dir, os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_CLOEXEC", 0))
record_fd = -1
try:
    record_fd = os.open(os.path.basename(parent_record_path), os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_CLOEXEC", 0), 0o600, dir_fd=directory_fd)
    os.write(record_fd, f"{observed_parent}\n".encode())
    os.fsync(record_fd)
    os.fsync(directory_fd)
finally:
    if record_fd >= 0:
        os.close(record_fd)
    os.close(directory_fd)
os.setsid()
for signum in (signal.SIGHUP, signal.SIGINT, signal.SIGTERM):
    signal.signal(signum, signal.SIG_DFL)
os.execv(sys.argv[1], [sys.argv[1]])
PY
			elif [[ "$case_mode" == "precreate-assignment" ]]; then
				TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 \
				TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$fixture_root" \
				TSURI_TITLE_EXTERIOR_SAME_STATE_FOCUSED=1 \
				TSURI_TITLE_EXTERIOR_CAPTURE_TEMP_PARENT="$fixture_root" \
				TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR="$lock_path" \
				TSURI_TITLE_EXTERIOR_STAGE_PRECREATE_ASSIGNMENT_MARKER="$marker_path" \
				TSURI_TITLE_EXTERIOR_STAGE_PRECREATE_ASSIGNMENT_GATE="$gate_path" \
				TSURI_TITLE_EXTERIOR_STAGE_TEMP_MANIFEST="$stage_manifest_path" \
				TSURI_TITLE_EXTERIOR_STAGE_CHILD_PID_FILE="$stage_pid_file" \
					python3 - "$product_worktree/tools/title_exterior_same_state_capture.sh" >"$product_log" 2>&1 <<'PY' &
import os
import signal
import sys

os.setsid()
for signum in (signal.SIGHUP, signal.SIGINT, signal.SIGTERM):
    signal.signal(signum, signal.SIG_DFL)
os.execv(sys.argv[1], [sys.argv[1]])
PY
			elif [[ "$case_mode" == "pre" ]]; then
                TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 \
                TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$fixture_root" \
                TSURI_TITLE_EXTERIOR_SAME_STATE_FOCUSED=1 \
                TSURI_TITLE_EXTERIOR_CAPTURE_TEMP_PARENT="$fixture_root" \
                TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR="$lock_path" \
                TSURI_TITLE_EXTERIOR_STAGE_BEFORE_ATOMIC_MARKER="$marker_path" \
                TSURI_TITLE_EXTERIOR_STAGE_BEFORE_ATOMIC_GATE="$gate_path" \
                TSURI_TITLE_EXTERIOR_STAGE_TEMP_MANIFEST="$stage_manifest_path" \
                TSURI_TITLE_EXTERIOR_STAGE_CHILD_PID_FILE="$stage_pid_file" \
                    python3 - "$product_worktree/tools/title_exterior_same_state_capture.sh" >"$product_log" 2>&1 <<'PY' &
import os
import signal
import sys

os.setsid()
for signum in (signal.SIGHUP, signal.SIGINT, signal.SIGTERM):
    signal.signal(signum, signal.SIG_DFL)
os.execv(sys.argv[1], [sys.argv[1]])
PY
            elif [[ "$case_mode" == "spawn" ]]; then
                TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 \
                TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$fixture_root" \
                TSURI_TITLE_EXTERIOR_SAME_STATE_FOCUSED=1 \
                TSURI_TITLE_EXTERIOR_CAPTURE_TEMP_PARENT="$fixture_root" \
                TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR="$lock_path" \
                TSURI_TITLE_EXTERIOR_STAGE_SPAWN_MARKER="$spawn_marker_path" \
                TSURI_TITLE_EXTERIOR_STAGE_SPAWN_GATE="$spawn_gate_path" \
                TSURI_TITLE_EXTERIOR_STAGE_AFTER_MANIFEST_MARKER="$marker_path" \
                TSURI_TITLE_EXTERIOR_STAGE_AFTER_MANIFEST_GATE="$gate_path" \
                TSURI_TITLE_EXTERIOR_STAGE_TEMP_MANIFEST="$stage_manifest_path" \
                TSURI_TITLE_EXTERIOR_STAGE_CHILD_PID_FILE="$stage_pid_file" \
                    python3 - "$product_worktree/tools/title_exterior_same_state_capture.sh" >"$product_log" 2>&1 <<'PY' &
import os
import signal
import sys

os.setsid()
for signum in (signal.SIGHUP, signal.SIGINT, signal.SIGTERM):
    signal.signal(signum, signal.SIG_DFL)
os.execv(sys.argv[1], [sys.argv[1]])
PY
            elif [[ "$case_mode" == "precreate-kill" ]]; then
                TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 \
                TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$fixture_root" \
                TSURI_TITLE_EXTERIOR_SAME_STATE_FOCUSED=1 \
                TSURI_TITLE_EXTERIOR_CAPTURE_TEMP_PARENT="$fixture_root" \
                TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR="$lock_path" \
                TSURI_TITLE_EXTERIOR_STAGE_AFTER_PRECREATE_MARKER="$marker_path" \
                TSURI_TITLE_EXTERIOR_STAGE_AFTER_PRECREATE_GATE="$gate_path" \
                TSURI_TITLE_EXTERIOR_STAGE_IGNORE_TERM=1 \
                TSURI_TITLE_EXTERIOR_STAGE_TEMP_MANIFEST="$stage_manifest_path" \
                TSURI_TITLE_EXTERIOR_STAGE_CHILD_PID_FILE="$stage_pid_file" \
                    python3 - "$product_worktree/tools/title_exterior_same_state_capture.sh" >"$product_log" 2>&1 <<'PY' &
import os
import signal
import sys

os.setsid()
for signum in (signal.SIGHUP, signal.SIGINT, signal.SIGTERM):
    signal.signal(signum, signal.SIG_DFL)
os.execv(sys.argv[1], [sys.argv[1]])
PY
            elif [[ "$case_mode" == "kill" ]]; then
                TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 \
                TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$fixture_root" \
                TSURI_TITLE_EXTERIOR_SAME_STATE_FOCUSED=1 \
                TSURI_TITLE_EXTERIOR_CAPTURE_TEMP_PARENT="$fixture_root" \
                TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR="$lock_path" \
                TSURI_TITLE_EXTERIOR_STAGE_AFTER_CAPTURE_MARKER="$capture_ready_path" \
                TSURI_TITLE_EXTERIOR_STAGE_AFTER_CAPTURE_GATE="$gate_path" \
                TSURI_TITLE_EXTERIOR_STAGE_IGNORE_TERM=1 \
                TSURI_TITLE_EXTERIOR_STAGE_TEMP_MANIFEST="$stage_manifest_path" \
                TSURI_TITLE_EXTERIOR_STAGE_CHILD_PID_FILE="$stage_pid_file" \
                    python3 - "$product_worktree/tools/title_exterior_same_state_capture.sh" >"$product_log" 2>&1 <<'PY' &
import os
import signal
import sys

os.setsid()
for signum in (signal.SIGHUP, signal.SIGINT, signal.SIGTERM):
    signal.signal(signum, signal.SIG_DFL)
os.execv(sys.argv[1], [sys.argv[1]])
PY
            else
                TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 \
                TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$fixture_root" \
                TSURI_TITLE_EXTERIOR_SAME_STATE_FOCUSED=1 \
                TSURI_TITLE_EXTERIOR_CAPTURE_TEMP_PARENT="$fixture_root" \
                TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR="$lock_path" \
                TSURI_TITLE_EXTERIOR_STAGE_AFTER_ATOMIC_MARKER="$marker_path" \
                TSURI_TITLE_EXTERIOR_STAGE_AFTER_ATOMIC_GATE="$gate_path" \
                TSURI_TITLE_EXTERIOR_STAGE_TEMP_MANIFEST="$stage_manifest_path" \
                TSURI_TITLE_EXTERIOR_STAGE_CHILD_PID_FILE="$stage_pid_file" \
                    python3 - "$product_worktree/tools/title_exterior_same_state_capture.sh" >"$product_log" 2>&1 <<'PY' &
import os
import signal
import sys

os.setsid()
for signum in (signal.SIGHUP, signal.SIGINT, signal.SIGTERM):
    signal.signal(signum, signal.SIG_DFL)
os.execv(sys.argv[1], [sys.argv[1]])
PY
				fi
				child_pid=$!
				publish_owned_spawn old "$child_pid" "$harness_pid" 1 || return 125
				old_pid="$child_pid"
				if [[ "$case_mode" == "early-signal" ]]; then
					pending_child_stage_gate="$gate_path"
					pending_child_early_gate="$early_cleanup_gate_path"
					pending_child_parent_record="$child_parent_record_path"
				fi
            marker_seen=1
            for _wait in $(seq 1 200); do
                manifest_ready=1
				if [[ "$case_mode" == "spawn" || "$case_mode" == "kill" ]] && ! grep -q '^READY[[:space:]]' "$stage_manifest_path" 2>/dev/null; then
					manifest_ready=0
				fi
				pid_ready=1
				if [[ "$case_mode" != "spawn" && "$case_mode" != "precreate-assignment" && "$case_mode" != "early-signal" && ! -s "$stage_pid_file" ]]; then
					pid_ready=0
				fi
				if [[ -f "$ready_path" && ! -L "$ready_path" && "$pid_ready" == "1" && ( "$case_mode" != "spawn" || -f "$spawn_marker_path" ) && "$manifest_ready" == "1" ]]; then
                    marker_seen=0
                    break
                fi
                kill -0 "$child_pid" 2>/dev/null || break
                sleep 0.02
            done
            if [[ "$marker_seen" != 0 ]]; then
                return 1
            fi
			if [[ "$case_mode" == "precreate-assignment" ]]; then
				grep -q $'^PENDING\t' "$stage_manifest_path" || return 1
				assignment_temp_name="$(awk -F '\t' '$1 == "PENDING" { print $2; exit }' "$stage_manifest_path")"
				assignment_temp_identity="$(awk -F '\t' '$1 == "PENDING" { print $3; exit }' "$stage_manifest_path")"
				[[ "$assignment_temp_name" =~ ^[A-Za-z0-9._-]+$ && "$assignment_temp_identity" =~ ^[0-9]+:[0-9]+$ ]] || return 1
				[[ -f "$evidence_dir/$assignment_temp_name" && ! -L "$evidence_dir/$assignment_temp_name" ]] || return 1
				[[ "$(stat -f '%d:%i' "$evidence_dir/$assignment_temp_name")" == "$assignment_temp_identity" ]] || return 1
				assignment_manifest_identity="$(python3 - "$stage_manifest_path" <<'PY'
import os
import stat
import sys

path = sys.argv[1]
nofollow = getattr(os, "O_NOFOLLOW", 0)
fd = os.open(path, os.O_RDONLY | nofollow | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_CLOEXEC", 0))
try:
    fd_stat = os.fstat(fd)
    path_stat = os.stat(path, follow_symlinks=False)
    assert stat.S_ISREG(fd_stat.st_mode)
    assert fd_stat.st_uid == os.getuid()
    assert stat.S_IMODE(fd_stat.st_mode) == 0o600
    assert fd_stat.st_nlink == 1
    assert (fd_stat.st_dev, fd_stat.st_ino) == (path_stat.st_dev, path_stat.st_ino)
    assert path_stat.st_nlink == 1
    print(f"{fd_stat.st_dev}:{fd_stat.st_ino}")
finally:
    os.close(fd)
PY
				)" || return 1
				[[ "$assignment_manifest_identity" =~ ^[0-9]+:[0-9]+$ ]] || return 1
			fi
            python_pid=""
			if [[ "$case_mode" == "precreate-assignment" || "$case_mode" == "early-signal" ]]; then
				python_pid=""
			elif [[ "$case_mode" != "spawn" ]]; then
                python_pid="$(<"$stage_pid_file")"
                [[ "$python_pid" =~ ^[0-9]+$ ]] || return 1
                ps -p "$python_pid" -o pid= >/dev/null || return 1
            else
                python_pid="$(awk -F '\t' '$1 == "READY" { print $7; exit }' "$stage_manifest_path")"
                [[ "$python_pid" =~ ^[0-9]+$ ]] || return 1
                ps -p "$python_pid" -o pid= >/dev/null || return 1
            fi
			ps -p "$child_pid" -o pid= >/dev/null || return 1
			if [[ "$case_mode" == "post" || "$case_mode" == leader-wait-* ]]; then
				exec {target_hold_fd}<&- || return 125
				target_hold_fd=""
				exec {target_hold_fd}<"$target_path" || return 125
				target_identity="$(stat -f '%d:%i' "$target_path")"
				target_mode="$(stat -f '%p' "$target_path" | tail -c 5)"
				target_nlink="$(stat -f '%l' "$target_path")"
				assert_target_tuple "$target_path" "$target_identity" "$target_mode" "$target_nlink" \
					"same-state focused payload" || return 125
			fi
			if [[ "$case_mode" == "early-signal" ]]; then
				barrier_temp_path="$(find "$fixture_root" -maxdepth 1 -type f -name '.u04_lock_barrier_marker.*' ! -name '*.anchor' -print -quit)"
				barrier_anchor_path="$(find "$fixture_root" -maxdepth 1 -type f -name '.u04_lock_barrier_marker.*.anchor' -print -quit)"
				[[ -n "$barrier_temp_path" && -n "$barrier_anchor_path" ]] || return 1
				[[ "$(find "$fixture_root" -maxdepth 1 -type f -name '.u04_lock_barrier_marker.*' ! -name '*.anchor' -print | awk 'NF { count++ } END { print count + 0 }')" == "1" ]] || return 1
				[[ "$(find "$fixture_root" -maxdepth 1 -type f -name '.u04_lock_barrier_marker.*.anchor' -print | awk 'NF { count++ } END { print count + 0 }')" == "1" ]] || return 1
				if ! python3 - "$marker_path" "$barrier_temp_path" "$barrier_anchor_path" "$gate_path" "$child_pid" <<'PY'
import os
import re
import stat
import sys
import time

marker_path, temp_path, anchor_path, gate_path, expected_pid = sys.argv[1:]
uid = os.getuid()
nofollow = getattr(os, "O_NOFOLLOW", 0)
nonblock = getattr(os, "O_NONBLOCK", 0)
cloexec = getattr(os, "O_CLOEXEC", 0)
read_flags = os.O_RDONLY | nofollow | nonblock | cloexec

def read_owned(path, expected_nlink):
    fd = os.open(path, read_flags)
    try:
        fd_stat = os.fstat(fd)
        path_stat = os.stat(path, follow_symlinks=False)
        assert stat.S_ISREG(fd_stat.st_mode)
        assert fd_stat.st_uid == uid
        assert stat.S_IMODE(fd_stat.st_mode) == 0o600
        assert fd_stat.st_nlink == expected_nlink
        assert path_stat.st_nlink == expected_nlink
        assert (fd_stat.st_dev, fd_stat.st_ino) == (path_stat.st_dev, path_stat.st_ino)
        return fd_stat, os.read(fd, 4096)
    finally:
        os.close(fd)

for _ in range(200):
    gate_fd = os.open(gate_path, read_flags)
    try:
        gate_stat = os.fstat(gate_fd)
        gate_path_stat = os.stat(gate_path, follow_symlinks=False)
        if (stat.S_ISREG(gate_stat.st_mode) and gate_stat.st_uid == uid
                and gate_stat.st_nlink == 1 and gate_path_stat.st_nlink == 1
                and (gate_stat.st_dev, gate_stat.st_ino) == (gate_path_stat.st_dev, gate_path_stat.st_ino)
                and os.read(gate_fd, 128).decode().strip() == expected_pid):
            break
    finally:
        os.close(gate_fd)
    time.sleep(0.02)
else:
    raise AssertionError("after-link gate was not reached")

marker_stat, marker_data = read_owned(marker_path, 2)
temp_stat, temp_data = read_owned(temp_path, 2)
anchor_stat, anchor_data = read_owned(anchor_path, 1)
assert (marker_stat.st_dev, marker_stat.st_ino) == (temp_stat.st_dev, temp_stat.st_ino)
assert marker_data == (expected_pid + "\n").encode()
assert temp_data == marker_data
fields = anchor_data.decode("ascii").rstrip("\n").split("\t")
assert len(fields) == 7 and fields[0] == "LINKED" and fields[3] == f"{marker_stat.st_dev}:{marker_stat.st_ino}"
assert re.fullmatch(r"[0-9a-f]{32}", fields[1])
assert fields[2] == os.path.basename(temp_path)
assert fields[4] == expected_pid
assert fields[5] == str(uid) and fields[6] == "2"
PY
				then
					return 1
				fi
						if ! python3 - "$child_parent_record_path" "$harness_pid" <<'PY'
import os
import stat
import sys
from pathlib import Path

path = Path(sys.argv[1])
expected = (sys.argv[2] + "\n").encode()
nofollow = getattr(os, "O_NOFOLLOW", 0)
nonblock = getattr(os, "O_NONBLOCK", 0)
cloexec = getattr(os, "O_CLOEXEC", 0)
parent_fd = os.open(path.parent, os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | nofollow | nonblock | cloexec)
fd = -1
try:
    fd = os.open(path.name, os.O_RDONLY | nofollow | nonblock | cloexec, dir_fd=parent_fd)
    value = os.fstat(fd)
    current = os.stat(path.name, dir_fd=parent_fd, follow_symlinks=False)
    assert stat.S_ISREG(value.st_mode)
    assert value.st_uid == os.getuid()
    assert stat.S_IMODE(value.st_mode) == 0o600
    assert value.st_nlink == 1 and current.st_nlink == 1
    assert (value.st_dev, value.st_ino) == (current.st_dev, current.st_ino)
    assert os.read(fd, 128) == expected
    os.unlink(path.name, dir_fd=parent_fd)
    os.fsync(parent_fd)
finally:
    if fd >= 0:
        os.close(fd)
    os.close(parent_fd)

PY
						then
							return 125
						fi
					[[ "$old_parent" == "$harness_pid" && "$child_pid" == "$old_group" && "$old_group" == "$old_sid" ]] || return 125
					pending_child_stage_gate=""
					pending_child_early_gate=""
					pending_child_parent_record=""
						assert_owned_leader_portable "$child_pid" "$old_start" "$old_group" "$old_parent" "$old_sid" || return 125
						assert_recorded_process_context harness || return 125
						[[ -z "$ancestor_pid" ]] || assert_recorded_process_context ancestor || return 125
						signal_owned_and_assert_held_target TERM "$child_pid" "$target_path" "$target_identity" "$target_mode" "$target_nlink" || return 125
						assert_recorded_process_context harness || return 125
						[[ -z "$ancestor_pid" ]] || assert_recorded_process_context ancestor || return 125
						assert_owned_leader_portable "$child_pid" "$old_start" "$old_group" "$old_parent" "$old_sid" || return 125
				for _cleanup_wait in $(seq 1 200); do
					[[ -f "$early_cleanup_marker_path" && ! -L "$early_cleanup_marker_path" ]] && break
						kill -0 "$child_pid" 2>/dev/null || return 125
					sleep 0.02
				done
						[[ -f "$early_cleanup_marker_path" && ! -L "$early_cleanup_marker_path" ]] || return 125
						if ! python3 - "$early_cleanup_marker_path" "$child_pid" <<'PY'
import os
import stat
import sys

path, expected_pid = sys.argv[1:]
flags = os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_CLOEXEC", 0)
fd = os.open(path, flags)
try:
    value = os.fstat(fd)
    path_value = os.lstat(path)
    assert stat.S_ISREG(value.st_mode) and value.st_uid == os.getuid()
    assert stat.S_IMODE(value.st_mode) == 0o600 and value.st_nlink == 1
    assert (value.st_dev, value.st_ino) == (path_value.st_dev, path_value.st_ino)
    assert path_value.st_nlink == 1 and os.read(fd, 128) == (expected_pid + "\n").encode()
finally:
    os.close(fd)
PY
						then
							return 125
						fi
					[[ ! -e "$marker_path" && ! -L "$marker_path" && ! -e "$barrier_temp_path" && ! -L "$barrier_temp_path" && ! -e "$barrier_anchor_path" && ! -L "$barrier_anchor_path" ]] || return 125
					assert_owned_leader_portable "$child_pid" "$old_start" "$old_group" "$old_parent" "$old_sid" || return 125
						assert_recorded_process_context harness || return 125
						[[ -z "$ancestor_pid" ]] || assert_recorded_process_context ancestor || return 125
						signal_owned_and_assert_held_target HUP "$child_pid" "$target_path" "$target_identity" "$target_mode" "$target_nlink" || return 125
						assert_recorded_process_context harness || return 125
						[[ -z "$ancestor_pid" ]] || assert_recorded_process_context ancestor || return 125
					assert_owned_leader_portable "$child_pid" "$old_start" "$old_group" "$old_parent" "$old_sid" || return 125
					# HUP/INT must not alter the exact cleanup marker or target tuple.
					if ! python3 - "$early_cleanup_marker_path" "$child_pid" <<'PY'
import os
import stat
import sys

path, expected_pid = sys.argv[1:]
flags = os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_CLOEXEC", 0)
fd = os.open(path, flags)
try:
    value = os.fstat(fd)
    path_value = os.lstat(path)
    assert stat.S_ISREG(value.st_mode) and value.st_uid == os.getuid()
    assert stat.S_IMODE(value.st_mode) == 0o600 and value.st_nlink == 1
    assert (value.st_dev, value.st_ino) == (path_value.st_dev, path_value.st_ino)
    assert path_value.st_nlink == 1 and os.read(fd, 128) == (expected_pid + "\n").encode()
finally:
    os.close(fd)
PY
					then
						return 125
					fi
					assert_target_tuple "$target_path" "$target_identity" "$target_mode" "$target_nlink" || return 125
					assert_owned_leader_portable "$child_pid" "$old_start" "$old_group" "$old_parent" "$old_sid" || return 125
						assert_recorded_process_context harness || return 125
						[[ -z "$ancestor_pid" ]] || assert_recorded_process_context ancestor || return 125
						signal_owned_and_assert_held_target INT "$child_pid" "$target_path" "$target_identity" "$target_mode" "$target_nlink" || return 125
						assert_recorded_process_context harness || return 125
						[[ -z "$ancestor_pid" ]] || assert_recorded_process_context ancestor || return 125
					assert_owned_leader_portable "$child_pid" "$old_start" "$old_group" "$old_parent" "$old_sid" || return 125
					if ! python3 - "$early_cleanup_marker_path" "$child_pid" <<'PY'
import os
import stat
import sys

path, expected_pid = sys.argv[1:]
flags = os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_CLOEXEC", 0)
fd = os.open(path, flags)
try:
    value = os.fstat(fd)
    path_value = os.lstat(path)
    assert stat.S_ISREG(value.st_mode) and value.st_uid == os.getuid()
    assert stat.S_IMODE(value.st_mode) == 0o600 and value.st_nlink == 1
    assert (value.st_dev, value.st_ino) == (path_value.st_dev, path_value.st_ino)
    assert path_value.st_nlink == 1 and os.read(fd, 128) == (expected_pid + "\n").encode()
finally:
    os.close(fd)
PY
					then
						return 125
					fi
					assert_target_tuple "$target_path" "$target_identity" "$target_mode" "$target_nlink" || return 125
					unlink "$early_cleanup_gate_path" || return 125
					unlink "$gate_path" || return 125
			elif [[ "$case_mode" == "pre" || "$case_mode" == "spawn" ]]; then
				signal_owned_and_assert_held_target "$signal_name" "$child_pid" "$target_path" "$target_identity" "$target_mode" "$target_nlink" || return 125
			elif [[ "$case_mode" == "precreate-assignment" ]]; then
				signal_owned_and_assert_held_target TERM "$child_pid" "$target_path" "$target_identity" "$target_mode" "$target_nlink" || return 125
				elif [[ "$case_mode" == "kill" || "$case_mode" == "precreate-kill" ]]; then
	                signal_owned_and_assert_held_target TERM "$child_pid" "$target_path" "$target_identity" "$target_mode" "$target_nlink" || return 125
	                sleep 0.2
	                kill -0 "$child_pid" 2>/dev/null || return 1
	                kill -0 "$python_pid" 2>/dev/null || return 1
	            elif [[ "$case_mode" == leader-wait-* ]]; then
	                signal_owned_and_assert_held_target "$signal_name" "$child_pid" \
	                    "$target_path" "$target_identity" "$target_mode" "$target_nlink" \
	                    "same-state focused payload" || return 125
	                kill -0 "$python_pid" 2>/dev/null || return 1
	                unlink "$gate_path"
	            else
	                signal_owned_and_assert_held_target TERM "$python_pid" "$target_path" "$target_identity" "$target_mode" "$target_nlink" "same-state focused payload" || return 125
	                unlink "$gate_path"
            fi
			child_status=0
				wait_owned_child_registered "$child_pid" || child_status=$?
			[[ "$owned_wait_count" == "$((wait_before + 1))" ]] || return 125
            set -e
            old_pid=""
			if ! [[ "$case_mode" == "post" && "$child_status" == 0 \
				|| "$case_mode" == leader-wait-* && "$child_status" == "$expected_status" \
				|| ( "$case_mode" == "kill" || "$case_mode" == "precreate-kill" ) && "$child_status" == 143 \
				|| ( "$case_mode" == "pre" || "$case_mode" == "spawn" || "$case_mode" == "precreate-assignment" || "$case_mode" == "early-signal" ) && "$child_status" == "$expected_status" ]]; then
				return 1
			fi
			if [[ "$case_mode" == "pre" || "$case_mode" == "spawn" || "$case_mode" == "kill" || "$case_mode" == "precreate-kill" || "$case_mode" == "precreate-assignment" || "$case_mode" == "early-signal" ]]; then
				assert_target_tuple "$target_path" "$target_identity" "$target_mode" "$target_nlink" || return 1
			fi
			[[ ! -e "$stage_pid_file" && ! -L "$stage_pid_file" ]] || return 1
			if [[ "$case_mode" == "pre" || "$case_mode" == "spawn" || "$case_mode" == "kill" || "$case_mode" == "precreate-kill" || "$case_mode" == "precreate-assignment" ]]; then
                unlink "$gate_path" || return 1
                [[ "$case_mode" != "spawn" ]] || unlink "$spawn_gate_path" || return 1
            fi
            if [[ ( "$case_mode" == "kill" || "$case_mode" == "precreate-kill" ) && -e "$marker_path" && ! -L "$marker_path" ]]; then
                marker_inode="$(stat -f '%d:%i' "$marker_path")"
                python3 - "$product_worktree/tools/title_exterior_atomic_publish.py" "$marker_path" "$marker_inode" "$(id -u)" <<'PY'
import importlib.util
import pathlib
import sys

helper_path, marker, marker_inode, marker_uid = sys.argv[1:]
spec = importlib.util.spec_from_file_location("title_exterior_atomic_publish", helper_path)
module = importlib.util.module_from_spec(spec)
assert spec.loader is not None
spec.loader.exec_module(module)
module.safe_remove_marker(pathlib.Path(marker), marker_inode, int(marker_uid), b"")
PY
            fi
            if [[ "$case_mode" == "kill" && -e "$capture_ready_path" && ! -L "$capture_ready_path" ]]; then
                capture_ready_inode="$(stat -f '%d:%i' "$capture_ready_path")"
                python3 - "$product_worktree/tools/title_exterior_atomic_publish.py" "$capture_ready_path" "$capture_ready_inode" "$(id -u)" <<'PY'
import importlib.util
import pathlib
import sys

helper_path, marker, marker_inode, marker_uid = sys.argv[1:]
spec = importlib.util.spec_from_file_location("title_exterior_atomic_publish", helper_path)
module = importlib.util.module_from_spec(spec)
assert spec.loader is not None
spec.loader.exec_module(module)
module.safe_remove_marker(pathlib.Path(marker), marker_inode, int(marker_uid), bytes([114, 101, 97, 100, 121, 10]))
PY
            fi
			[[ ! -e "$marker_path" && ! -L "$marker_path" && ! -e "$spawn_marker_path" && ! -L "$spawn_marker_path" && ! -e "$capture_ready_path" && ! -L "$capture_ready_path" ]] || return 1
			if [[ "$case_mode" == "early-signal" ]]; then
				assert_owned_group_gone "$child_pid" "$old_group" || return 1
				[[ ! -e "$early_cleanup_marker_path" && ! -L "$early_cleanup_marker_path" && ! -e "$early_cleanup_gate_path" && ! -L "$early_cleanup_gate_path" ]] || return 1
				[[ -z "$(find "$fixture_root" -maxdepth 1 \( -name '.u04_lock_barrier_marker.*' -o -name '*.anchor' -o -name '*.reservation' -o -name '*.mutex' -o -name '*evidence_publish.lock*' -o -name '*owner_token*' \) -print -quit)" ]] || return 1
				! rg -q 'Traceback' "$product_log" || return 1
			fi
            if [[ -n "$python_pid" ]]; then
                ! kill -0 "$python_pid" 2>/dev/null || return 1
                ! ps -p "$python_pid" -o pid= >/dev/null 2>&1 || return 1
            fi
            ! kill -0 "$child_pid" 2>/dev/null || return 1
            ! ps -p "$child_pid" -o pid= >/dev/null 2>&1 || return 1
			if [[ "$case_mode" == "pre" || "$case_mode" == "spawn" || "$case_mode" == "kill" || "$case_mode" == "precreate-kill" || "$case_mode" == "precreate-assignment" || "$case_mode" == "early-signal" ]]; then
                cmp -s <(printf 'old evidence\n') "$target_path" || return 1
            else
                cmp -s <(printf 'same-state focused payload\n') "$target_path" || return 1
            fi
            cmp -s <(printf 'unrelated unchanged\n') "$unrelated_path" || return 1
            [[ -z "$(find "$evidence_dir" \( -name '.u04_same_state_stage.*' -o -name '..u04_same_state_stage.*.atomic.*' \) -print -quit)" ]] || return 1
            [[ -z "$(find "$fixture_root" -maxdepth 1 \( -type d -name 'tsuri_title_exterior_baseline_home.*' -o -type d -name 'tsuri_title_exterior_after_home.*' \) -print -quit)" ]] || return 1
            [[ ! -e "$stage_manifest_path" && ! -L "$stage_manifest_path" ]] || return 1
            [[ -z "$(find "$fixture_root" -maxdepth 1 -type d -name 'tsuri_title_exterior_same_state_capture.*' -print -quit)" ]] || return 1
            [[ ! -e "$lock_path" && ! -e "$lock_path.owner_token" ]] || return 1
			if [[ "$case_mode" == "pre" || "$case_mode" == "spawn" || "$case_mode" == "kill" || "$case_mode" == "precreate-kill" || "$case_mode" == "precreate-assignment" || "$case_mode" == "early-signal" ]]; then
				exec {target_hold_fd}<&- || return 125
				target_hold_fd=""
                printf '%s: rc=%s interrupt-wins target=unchanged stage-temp=0 lock=0 process=0\n' "$case_name" "$child_status"
            else
                printf '%s: rc=%s commit-wins target=published stage-temp=0 lock=0 process=0\n' "$case_name" "$child_status"
            fi
        else
            set +e
            spawn_owned_actor child_pid old same-state-happy "$harness_pid" 1 "$product_log" "$product_log" -- \
				env TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 \
				TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$fixture_root" \
				TSURI_TITLE_EXTERIOR_SAME_STATE_FOCUSED=1 \
				TSURI_TITLE_EXTERIOR_CAPTURE_TEMP_PARENT="$fixture_root" \
				TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR="$lock_path" \
				"$product_worktree/tools/title_exterior_same_state_capture.sh" || return 125
			old_pid="$child_pid"
            child_status=0
            wait_owned_child_registered "$child_pid" || child_status=$?
            set -e
            old_pid=""
            if [[ "$child_status" != 0 ]]; then
                cat "$product_log" >&2
                return "$child_status"
            fi
            [[ "$child_status" == 0 ]] || return 1
            ! kill -0 "$child_pid" 2>/dev/null || return 1
            ! ps -p "$child_pid" -o pid= >/dev/null 2>&1 || return 1
            rg -q 'same-state-focused: rc=0 stage-parent-separate=1 target=published residue=0 process=0' "$product_log" || return 1
            cmp -s <(printf 'same-state focused payload\n') "$target_path" || return 1
            python3 - "$target_path" <<'PY'
import os
import stat
import sys

assert stat.S_IMODE(os.stat(sys.argv[1], follow_symlinks=False).st_mode) == 0o644
PY
			cmp -s <(printf 'unrelated unchanged\n') "$unrelated_path" || return 1
            [[ -z "$(find "$evidence_dir" \( -name '.u04_same_state_stage.*' -o -name '..u04_same_state_stage.*.atomic.*' \) -print -quit)" ]] || return 1
            [[ -z "$(find "$fixture_root" -maxdepth 1 \( -type d -name 'tsuri_title_exterior_baseline_home.*' -o -type d -name 'tsuri_title_exterior_after_home.*' \) -print -quit)" ]] || return 1
            [[ -z "$(find "$fixture_root" -maxdepth 1 -type d -name 'tsuri_title_exterior_same_state_capture.*' -print -quit)" ]] || return 1
            [[ ! -e "$lock_path" && ! -e "$lock_path.owner_token" ]] || return 1
			exec {target_hold_fd}<&- || return 125
			target_hold_fd=""
			printf '%s: rc=%s stage-parent-separate=1 publish=1 mode=0644 residue=0 process=0\n' "$case_name" "$child_status"
        fi
			if [[ -n "$target_hold_fd" ]]; then
				exec {target_hold_fd}<&- || return 125
				target_hold_fd=""
			fi
			if [[ "$case_mode" == leader-wait-* ]]; then
				rg -q "same-state-stage-wait: deferred=${expected_status} rewait=1 reaped=1 state=completed ledger=clear result=0" "$product_log" || return 125
			fi
			for _case_artifact in "$product_log" "$marker_path" "$gate_path" "$spawn_marker_path" \
			"$spawn_gate_path" "$stage_manifest_path" "$stage_pid_file" "$capture_ready_path" \
			"$early_cleanup_marker_path" "$early_cleanup_gate_path" "$child_parent_record_path"; do
			retire_existing_contract_file_exact "$_case_artifact" || return 125
		done
		retire_contract_case_tree_exact "$product_worktree" "$product_worktree_identity" || return 125
	    }

		if [[ "${TSURI_ATOMIC_MUTEX_CONTRACT_ONLY:-}" == "same-state-home-retirement" ]]; then
			run_same_state_home_retirement_subcontract || exit 125
			authorize_harness_cleanup || exit 125
			exit 0
		fi
		if [[ "${TSURI_ATOMIC_MUTEX_CONTRACT_ONLY:-}" == "resource-probe-outside-root" ]]; then
			run_resource_probe_outside_root_refusal || exit 125
			authorize_harness_cleanup || exit 125
			exit 0
		fi
		if [[ "${TSURI_ATOMIC_MUTEX_CONTRACT_ONLY:-}" == "same-state-early-signal" ]]; then
			run_same_state_case same-state-early-signal early-signal TERM 143 || exit $?
			authorize_harness_cleanup || exit 125
			exit 0
	fi
	if [[ "${TSURI_ATOMIC_MUTEX_CONTRACT_ONLY:-}" == "same-state-hup" ]]; then
		run_same_state_case same-state-hup pre HUP 129 || exit $?
			authorize_harness_cleanup || exit 125
			exit 0
		fi
		run_same_state_home_retirement_subcontract || exit 125
		run_resource_probe_outside_root_refusal || exit 125
		run_same_state_case same-state-happy happy || exit $?
	run_same_state_case same-state-hup pre HUP 129 || exit $?
	run_same_state_case same-state-int pre INT 130 || exit $?
	run_same_state_case same-state-term pre TERM 143 || exit $?
	run_same_state_case same-state-spawn-hup spawn HUP 129 || exit $?
	run_same_state_case same-state-term-kill kill TERM 143 || exit $?
	run_same_state_case same-state-precreate-term-kill precreate-kill TERM 143 || exit $?
	run_same_state_case same-state-precreate-assignment precreate-assignment TERM 143 || exit $?
	run_same_state_case same-state-early-signal early-signal TERM 143 || exit $?
			run_same_state_case same-state-post-term post TERM 0 || exit $?
			run_same_state_case same-state-leader-wait-hup leader-wait-hup HUP 129 || exit $?
			run_same_state_case same-state-leader-wait-int leader-wait-int INT 130 || exit $?
			run_same_state_case same-state-leader-wait-term leader-wait-term TERM 143 || exit $?
			printf 'same-state-stage-minimal: scope=focused-fixture aggregate-nonfocused=excluded live-gate=production_nonfocused_same_state happy=0 wrapper-hup=129 wrapper-int=130 wrapper-term=143 spawn-hup=129 term-ignore-kill=143 precreate-term-ignore-kill=143 precreate-assignment-term=143 early-term-second-signal=143 child-post-term=0 leader-wait-hup=129 leader-wait-int=130 leader-wait-term=143 deferred-rewait-reap=1 home-inode-preserved=1 probe-outside-refused=1 interrupt-wins=1 commit-wins=1 temp-lock-process-residue=0\n'
		authorize_harness_cleanup || exit 125
	    exit 0
fi

if [[ "${TSURI_ATOMIC_MUTEX_CONTRACT_MODE:-}" == "production_nonfocused_same_state" ]]; then
	# Deliberately separate from the focused fixture matrix above.  This is the
	# later live gate for the normal clean-worktree production route; it does
	# not manufacture internal selectors for in-process-only clear invariants.
	nonfocused_helper="$ROOT/tools/title_exterior_same_state_capture.sh"
	rg -Fq 'wait_stage_child_once() {' "$nonfocused_helper" || exit 125
	rg -Fq 'wait_stage_child_once "$stage_pid" || return 125' "$nonfocused_helper" || exit 125
	rg -Fq 'if [[ "${TSURI_TITLE_EXTERIOR_SAME_STATE_FOCUSED:-0}" == "1" ]]; then' "$nonfocused_helper" || exit 125
	nonfocused_status=0
	set +e
	TSURI_TITLE_EXTERIOR_SAME_STATE_FOCUSED=0 \
		bash "$nonfocused_helper"
	nonfocused_status=$?
	set -e
	[[ "$nonfocused_status" == "0" ]] || exit "$nonfocused_status"
	printf 'production-nonfocused-same-state: rc=0 route=normal-clean-worktree helper=title_exterior_same_state_capture stage-wait=production wait-reap=production\n'
	authorize_harness_cleanup || exit 125
	exit 0
fi

if [[ "${TSURI_ATOMIC_MUTEX_CONTRACT_MODE:-}" == "owned_group_parser_self_check" ]]; then
	    source "$ROOT/tools/title_exterior_evidence_lock.sh"
	    export TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1
	    export TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$fixture_root"

	    run_production_barrier_gate_case() {
	        local fixture_case="$1" marker="$fixture_root/barrier-$fixture_case.marker"
	        local barrier_gate="$fixture_root/barrier-$fixture_case.inject.gate"
	        local hook_gate="$fixture_root/barrier-$fixture_case.hook.gate"
	        local product_worktree="$fixture_root/barrier-$fixture_case-worktree"
	        local evidence_dir="$product_worktree/docs/qa/evidence/title"
	        local target="$evidence_dir/published 日本語 target.png"
	        local case_out="$fixture_root/barrier-$fixture_case.out"
	        local case_err="$fixture_root/barrier-$fixture_case.err"
	        local lock_path="$fixture_root/tsuri_title_exterior_evidence_publish.lock"
	        local barrier_selector="" child="" child_status=0 gate_seen=0 product_identity
	        case "$fixture_case" in
	            after-copy)
	                barrier_selector="TSURI_TITLE_EXTERIOR_BARRIER_AFTER_COPY_GATE=$barrier_gate"
	                ;;
	            after-ack)
	                barrier_selector="TSURI_TITLE_EXTERIOR_BARRIER_AFTER_ACK_GATE=$barrier_gate"
	                ;;
	            *) return 125 ;;
	        esac
	        mkdir -p "$product_worktree/tools" "$evidence_dir" || return 125
	        product_identity="$(stat -f '%d:%i' "$product_worktree")" || return 125
	        cp "$ROOT/tools/title_exterior_same_state_capture.sh" "$product_worktree/tools/title_exterior_same_state_capture.sh" || return 125
	        cp "$ROOT/tools/title_exterior_evidence_lock.sh" "$product_worktree/tools/title_exterior_evidence_lock.sh" || return 125
	        cp "$ROOT/tools/title_exterior_atomic_publish.py" "$product_worktree/tools/title_exterior_atomic_publish.py" || return 125
	        printf 'old evidence\n' >"$target" || return 125
	        : >"$barrier_gate" || return 125
	        : >"$hook_gate" || return 125
	        chmod 600 "$barrier_gate" "$hook_gate" || return 125
	        spawn_owned_actor child old "barrier-$fixture_case" "$harness_pid" 1 "$case_out" "$case_err" -- \
	            env TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 \
	                TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$fixture_root" \
	                TSURI_TITLE_EXTERIOR_SAME_STATE_FOCUSED=1 \
	                TSURI_TITLE_EXTERIOR_CAPTURE_TEMP_PARENT="$fixture_root" \
	                TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR="$lock_path" \
	                TSURI_TITLE_EXTERIOR_EARLY_PHASE_MARKER="$marker" \
	                TSURI_TITLE_EXTERIOR_EARLY_PHASE_GATE="$hook_gate" \
	                "$barrier_selector" \
	                bash "$product_worktree/tools/title_exterior_same_state_capture.sh" || return 125
	        old_pid="$child"
	        for _barrier_wait in $(seq 1 300); do
	            if [[ -s "$barrier_gate" && "$(<"$barrier_gate")" == "$child" ]]; then
	                gate_seen=1
	                break
	            fi
	            sleep 0.02
	        done
	        [[ "$gate_seen" == "1" ]] || return 125
	        retire_existing_contract_file_exact "$barrier_gate" || return 125
	        retire_existing_contract_file_exact "$hook_gate" || return 125
	        wait_owned_child_for_prefix old "$child" || child_status=$?
	        old_pid=""
	        [[ "$child_status" != "125" ]] || return 125
	        [[ "$child_status" == "0" && ! -e "$marker" && ! -L "$marker" \
	            && ! -e "$lock_path" && ! -L "$lock_path" \
	            && "$(<"$target")" == "same-state focused payload" ]] || return 1
	        rg -q '^same-state-focused: rc=0 ' "$case_out" || return 1
	        retire_existing_contract_file_exact "$lock_path.mutex" || return 125
	        retire_existing_contract_file_exact "$case_out" || return 125
	        retire_existing_contract_file_exact "$case_err" || return 125
	        retire_contract_case_tree_exact "$product_worktree" "$product_identity" || return 125
	        printf 'barrier-%s: rc=0 route=title_exterior_same_state_capture/prepare_early_phase_hook gate=production focused-fixture=1 aggregate-nonfocused=excluded\n' "$fixture_case"
	    }

	    run_barrier_in_process_invariant() {
	        local fixture_case="$1" marker="$fixture_root/barrier-$fixture_case.marker"
	        local second_marker="$fixture_root/barrier-$fixture_case-second.marker"
	        local invariant_status=0
	        title_exterior_barrier_marker_ledgers_clear || return 125
	        title_exterior_prepare_barrier_marker "$marker" "" || return 125
	        case "$fixture_case" in
	            same-clear)
	                title_exterior_copy_barrier_marker_to_hook_ledger || return 125
	                title_exterior_begin_barrier_marker_clear generic || return 125
	                title_exterior_clear_barrier_marker_ledger || return 125
	                title_exterior_cleanup_barrier_marker_authority || return 125
	                [[ "$title_exterior_barrier_marker_generic_cleanup_deferred" == "1" ]] || return 1
	                title_exterior_finish_barrier_marker_clear generic || return 125
	                ;;
	            cross-clear)
	                title_exterior_copy_barrier_marker_to_hook_ledger || return 125
	                title_exterior_begin_barrier_marker_clear generic || return 125
	                title_exterior_clear_barrier_marker_hook_ledger || return 125
	                title_exterior_cleanup_barrier_marker_authority || return 125
	                [[ "$title_exterior_barrier_marker_generic_cleanup_deferred" == "1" ]] || return 1
	                title_exterior_finish_barrier_marker_clear generic || return 125
	                ;;
	            double-prepare)
	                set +e
	                title_exterior_prepare_barrier_marker "$second_marker" ""
	                invariant_status=$?
	                set -e
	                [[ "$invariant_status" == "125" ]] || return 1
	                title_exterior_cleanup_barrier_marker_authority || return 125
	                ;;
	            *) return 125 ;;
	        esac
	        title_exterior_barrier_marker_ledgers_clear || return 125
	        [[ ! -e "$marker" && ! -L "$marker" \
	            && ! -e "$second_marker" && ! -L "$second_marker" ]] || return 1
	        printf 'barrier-%s: rc=0 route=production-helper-in-process static=1 contract-selector=1 production-helper-external-selector=0 aggregate=excluded\n' "$fixture_case"
	    }

	    run_production_lifecycle_case() {
	        local ready_path="$fixture_root/production-lifecycle.ready"
	        local case_out="$fixture_root/production-lifecycle.out"
	        local case_err="$fixture_root/production-lifecycle.err"
	        local child="" wait_before="$owned_wait_count"
	        spawn_owned_actor child old production-lifecycle "$harness_pid" 1 "$case_out" "$case_err" -- \
	            "$python_bin" -c '
import os
import signal
import sys
import time

for signum in (signal.SIGHUP, signal.SIGINT, signal.SIGTERM):
    signal.signal(signum, signal.SIG_IGN)
fd = os.open(sys.argv[1], os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
with os.fdopen(fd, "w", encoding="ascii") as stream:
    stream.write(str(os.getpid()) + "\n")
while True:
    time.sleep(1)
' "$ready_path" || return 125
	        for _lifecycle_wait in $(seq 1 200); do
	            [[ -s "$ready_path" && "$(<"$ready_path")" == "$child" ]] && break
	            sleep 0.02
	        done
	        [[ -s "$ready_path" && "$(<"$ready_path")" == "$child" ]] || return 125
	        assert_fixture_root_identity || return 125
	        assert_owned_group_snapshot "$child" "$old_start" "$old_group" "$old_parent" "$old_command" "$old_sid" || return 125
	        terminate_owned "$child" "$old_start" "$old_group" "$old_parent" "$old_command" "$old_sid" || return 125
	        old_pid=""
	        [[ "$owned_wait_count" == "$((wait_before + 1))" \
	            && "$(printf '%s\n' "$owned_wait_registry" | awk -F '\t' -v pid="$child" '$1 == pid && $5 == "completed" {count++} END {print count + 0}')" == "1" ]] || return 1
	        retire_existing_contract_file_exact "$ready_path" || return 125
	        retire_existing_contract_file_exact "$case_out" || return 125
	        retire_existing_contract_file_exact "$case_err" || return 125
	    }

	    case "${TSURI_ATOMIC_MUTEX_CONTRACT_ONLY:-}" in
	        barrier-after-copy)
	            selected_status=0
	            run_production_barrier_gate_case after-copy || selected_status=$?
	            [[ "$selected_status" == "0" ]] || exit "$selected_status"
	            authorize_harness_cleanup || exit 125
	            exit 0
	            ;;
	        barrier-after-ack)
	            selected_status=0
	            run_production_barrier_gate_case after-ack || selected_status=$?
	            [[ "$selected_status" == "0" ]] || exit "$selected_status"
	            authorize_harness_cleanup || exit 125
	            exit 0
	            ;;
	        barrier-same-clear|barrier-cross-clear|barrier-double-prepare)
	            selected_case="${TSURI_ATOMIC_MUTEX_CONTRACT_ONLY#barrier-}"
	            selected_status=0
	            run_barrier_in_process_invariant "$selected_case" || selected_status=$?
	            [[ "$selected_status" == "0" ]] || exit "$selected_status"
	            authorize_harness_cleanup || exit 125
	            exit 0
	            ;;
	    esac

    run_owned_group_parser_self_check() {
        local label actual
        expect_parser() {
            label="$1"
            local expected="$2"
            shift 2
            set +e
            portable_group_authorize_samples "$@"
            actual=$?
            set -e
            [[ "$actual" == "$expected" ]] || return 1
        }

        expect_parser leader-good 0 100 "Mon Jul 29 02:00:00 2026" 100 42 "Mon Jul 29 02:00:00 2026" "Mon Jul 29 02:00:00 2026" 1 $'100 42 100 S' || return 1
        expect_parser leader-with-sleep 0 100 "Mon Jul 29 02:00:00 2026" 100 42 "Mon Jul 29 02:00:00 2026" "Mon Jul 29 02:00:00 2026" 0 $'100 42 100 S\n101 42 100 S' || return 1
        expect_parser unrelated-zombie 0 100 "Mon Jul 29 02:00:00 2026" 100 42 "Mon Jul 29 02:00:00 2026" "Mon Jul 29 02:00:00 2026" 0 $'100 42 100 S\n101 42 999 Z+' || return 1
        expect_parser extra-member 125 100 "Mon Jul 29 02:00:00 2026" 100 42 "Mon Jul 29 02:00:00 2026" "Mon Jul 29 02:00:00 2026" 1 $'100 42 100 S\n101 42 100 S' || return 1
        expect_parser wrong-parent 125 100 "Mon Jul 29 02:00:00 2026" 100 99 "Mon Jul 29 02:00:00 2026" "Mon Jul 29 02:00:00 2026" 1 $'100 42 100 S' || return 1
        expect_parser leader-absent 125 100 "Mon Jul 29 02:00:00 2026" 100 42 "Mon Jul 29 02:00:00 2026" "Mon Jul 29 02:00:00 2026" 1 $'101 42 101 S' || return 1
        expect_parser pid-not-pgid 125 100 "Mon Jul 29 02:00:00 2026" 100 42 "Mon Jul 29 02:00:00 2026" "Mon Jul 29 02:00:00 2026" 1 $'100 42 101 S' || return 1
        expect_parser zombie 125 100 "Mon Jul 29 02:00:00 2026" 100 42 "Mon Jul 29 02:00:00 2026" "Mon Jul 29 02:00:00 2026" 1 $'100 42 100 Z+' || return 1
        expect_parser empty-state 125 100 "Mon Jul 29 02:00:00 2026" 100 42 "Mon Jul 29 02:00:00 2026" "Mon Jul 29 02:00:00 2026" 1 $'100 42 100' || return 1
        expect_parser start-changed 125 100 "Mon Jul 29 02:00:00 2026" 100 42 "Mon Jul 29 02:00:00 2026" "Mon Jul 29 02:00:01 2026" 1 $'100 42 100 S' || return 1

	        local fixture_case fixture_status
	        for fixture_case in after-copy after-ack; do
	            fixture_status=0
	            run_production_barrier_gate_case "$fixture_case" || fixture_status=$?
	            [[ "$fixture_status" == "0" ]] || return "$fixture_status"
	        done
	        fixture_status=0
	        run_production_lifecycle_case || fixture_status=$?
	        [[ "$fixture_status" == "0" ]] || return "$fixture_status"
	        fixture_status=0
	        actual_harness_root_identity_child_fixture rename || fixture_status=$?
	        [[ "$fixture_status" == "0" ]] || return "$fixture_status"
	        fixture_status=0
	        actual_harness_root_identity_child_fixture replacement || fixture_status=$?
	        [[ "$fixture_status" == "0" ]] || return "$fixture_status"
	        printf 'owned-group-parser-self-check: rc=0 leader-signal=real term-kill=real wait=registry-completed publication=pending-before-snapshot barrier-gates=after-copy,after-ack barrier-in-process=selectors-only aggregate-nonfocused=excluded root-identity=quarantined-held-fd\n'
	    }
    owned_group_status=0
    run_owned_group_parser_self_check || owned_group_status=$?
    [[ "$owned_group_status" == "0" ]] || exit "$owned_group_status"
    authorize_harness_cleanup || exit 125
    exit 0
fi

if [[ "${TSURI_ATOMIC_MUTEX_CONTRACT_MODE:-}" == "e6a_resource_acquisition" ]]; then
    # E6a: 協調helperが作成するresourceのcandidateを副作用前に公開し、
    # temp-only/manifest-only/lock-onlyをknown identityだけで回収する。
    source "$ROOT/tools/title_exterior_evidence_lock.sh"
    export TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1
    export TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$fixture_root"

    assert_case_clean() {
        local case_root="$1"
        [[ ! -e "$case_root" && ! -L "$case_root" ]] || return 1
        [[ -z "$(find "$fixture_root" -maxdepth 1 \( -name 'tsuri_title_exterior_same_state_capture.*' -o -name 'tsuri_title_exterior_baseline_home.*' -o -name 'tsuri_title_exterior_after_home.*' -o -name 'tsuri_title_exterior_same_state_transaction.*' \) -print -quit)" ]] || return 1
        [[ -z "$(find "$fixture_root" -maxdepth 1 -type f -name '.tsuri_title_exterior_evidence_publish.lock.owner_token.*.pending' -print -quit)" ]] || return 1
    }

    run_e6a_root_case() {
        local case_root="$fixture_root/e6a-root"
        local product_worktree="$case_root/worktree"
        local evidence_dir="$product_worktree/docs/qa/evidence/title"
        local lock_path="$case_root/tsuri_title_exterior_evidence_publish.lock"
        local target_path="$evidence_dir/published-target.png"
        local marker_path="$fixture_root/e6a-root.marker"
        local gate_path="$fixture_root/e6a-root.gate"
        local root_gate_path="$fixture_root/e6a-root.after-mkdir.gate"
        local product_log="$case_root/product.log"
        local child_pid child_status=0 gate_pid case_root_identity
        mkdir -p "$product_worktree/tools" "$evidence_dir"
        case_root_identity="$(stat -f '%d:%i' "$case_root")" || return 125
        cp "$ROOT/tools/title_exterior_same_state_capture.sh" "$product_worktree/tools/title_exterior_same_state_capture.sh"
        cp "$ROOT/tools/title_exterior_evidence_lock.sh" "$product_worktree/tools/title_exterior_evidence_lock.sh"
        cp "$ROOT/tools/title_exterior_atomic_publish.py" "$product_worktree/tools/title_exterior_atomic_publish.py"
        printf 'old evidence\n' >"$target_path"
        : >"$gate_path"
        : >"$root_gate_path"
        spawn_owned_actor child_pid old e6a-root "$harness_pid" 1 "$product_log" "$product_log" -- \
			env TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$fixture_root" \
			TSURI_TITLE_EXTERIOR_RESOURCE_ROOT_MARKER="$marker_path" \
			TSURI_TITLE_EXTERIOR_RESOURCE_ROOT_GATE="$gate_path" \
			TSURI_TITLE_EXTERIOR_ROOT_AFTER_CREATE_GATE="$root_gate_path" \
			TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 \
			TSURI_TITLE_EXTERIOR_SAME_STATE_FOCUSED=1 \
			TSURI_TITLE_EXTERIOR_CAPTURE_TEMP_PARENT="$fixture_root" \
			TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR="$lock_path" \
			"$product_worktree/tools/title_exterior_same_state_capture.sh" || return 125
        old_pid="$child_pid"
        for _wait in $(seq 1 200); do [[ -s "$root_gate_path" ]] && break; sleep 0.02; done
        [[ -s "$root_gate_path" && ! -L "$root_gate_path" ]] || return 1
        gate_pid="$(<"$root_gate_path")"
        [[ "$gate_pid" =~ ^[0-9]+$ ]] || return 1
        kill -KILL "$gate_pid"
        unlink "$root_gate_path"
        wait_owned_child_registered "$child_pid" 2>/dev/null || child_status=$?
		assert_owned_group_gone "$child_pid" "$old_group" || return 125
        old_pid=""
        [[ "$child_status" == 125 ]] || return 1
        [[ ! -e "$marker_path" && ! -L "$marker_path" ]] || return 1
        unlink "$gate_path"
        [[ "$(<"$target_path")" == 'old evidence' ]] || return 1
        retire_contract_case_tree_exact "$case_root" "$case_root_identity" || return 125
        assert_case_clean "$case_root"
        printf 'e6a-root-after-create-kill: rc=125 roots=0 marker=0 target=unchanged process=0\n'
    }

    run_e6a_barrier_case() {
        local kind="$1"
        local case_root="$fixture_root/e6a-barrier-$kind"
        local marker_path="$fixture_root/e6a-barrier-$kind.marker"
        local temp_path="$fixture_root/e6a-barrier-$kind.temp"
        local temp_gate_path="$fixture_root/e6a-barrier-$kind.temp.gate"
        local link_gate_path="$fixture_root/e6a-barrier-$kind.link.gate"
        local helper_path="$ROOT/tools/title_exterior_evidence_lock.sh"
        local child_pid child_status=0 gate_pid active_gate expected_status case_root_identity
        mkdir -p "$case_root"
        case_root_identity="$(stat -f '%d:%i' "$case_root")" || return 125
        if [[ "$kind" == temp ]]; then
            active_gate="$temp_gate_path"
            expected_status=125
        else
            active_gate="$link_gate_path"
            expected_status=137
        fi
        : >"$active_gate"
        : >"$fixture_root/e6a-barrier-$kind.gate-file"
        spawn_owned_actor child_pid old e6a-barrier "$harness_pid" 1 "$case_root/helper.log" "$case_root/helper.log" -- \
			env TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$fixture_root" \
			TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 \
			TSURI_TITLE_EXTERIOR_BARRIER_TEMP_PATH="$temp_path" \
			TSURI_TITLE_EXTERIOR_BARRIER_AFTER_TEMP_GATE="$([[ "$kind" == temp ]] && printf '%s' "$temp_gate_path" || true)" \
			TSURI_TITLE_EXTERIOR_BARRIER_AFTER_LINK_GATE="$([[ "$kind" == link ]] && printf '%s' "$link_gate_path" || true)" \
			bash -c 'source "$1"; title_exterior_prepare_barrier_marker "$2" "$3" || exit 125; title_exterior_copy_barrier_marker_to_hook_ledger || exit 125; title_exterior_acknowledge_barrier_marker "$title_exterior_barrier_marker_hook_path" "$title_exterior_barrier_marker_hook_tmp" "$title_exterior_barrier_marker_hook_anchor" "$title_exterior_barrier_marker_hook_anchor_inode" "$title_exterior_barrier_marker_hook_nonce" "$title_exterior_barrier_marker_hook_inode" "$title_exterior_barrier_marker_hook_owner" "$title_exterior_barrier_marker_hook_content" || exit 125' bash "$helper_path" "$marker_path" "$fixture_root/e6a-barrier-$kind.gate-file" || return 125
        old_pid="$child_pid"
        for _wait in $(seq 1 200); do [[ -s "$active_gate" ]] && break; sleep 0.02; done
        gate_pid="$(<"$active_gate")"
        [[ "$gate_pid" =~ ^[0-9]+$ ]] || return 1
        kill -KILL "$gate_pid"
        wait_owned_child_registered "$child_pid" 2>/dev/null || child_status=$?
        assert_owned_group_gone "$child_pid" "$old_group" || return 125
        old_pid=""
        [[ "$child_status" == "$expected_status" ]] || return 1
        if [[ -e "$marker_path" || -L "$marker_path" ]]; then
            title_exterior_remove_pending_barrier_path "$marker_path" "$(id -u)" || return 1
        fi
        title_exterior_remove_pending_barrier_path "$temp_path" "$(id -u)" || return 1
        [[ ! -e "$marker_path" && ! -L "$marker_path" && ! -e "$temp_path" && ! -L "$temp_path" ]] || return 1
        for _barrier_path in "$temp_gate_path" "$link_gate_path" "$fixture_root/e6a-barrier-$kind.gate-file"; do
            unlink "$_barrier_path" 2>/dev/null || true
        done
        retire_contract_case_tree_exact "$case_root" "$case_root_identity" || return 125
        [[ ! -e "$case_root" && ! -L "$case_root" ]] || return 1
        printf 'e6a-barrier-%s: rc=%s exact-partial-cleanup=0 process=0\n' "$kind" "$expected_status"
    }

    run_e6a_pending_symlink_case() {
        local case_root="$fixture_root/e6a-pending-symlink"
        local marker_path="$case_root/pending-marker"
        local external_path="$case_root/external"
        local status=0
        mkdir -p "$case_root"
        printf 'external unchanged\n' >"$external_path"
        ln -s "$external_path" "$marker_path"
        set +e
        title_exterior_remove_pending_barrier_path "$marker_path" "$(id -u)"
        status=$?
        set -e
        [[ "$status" == 125 ]] || return 1
        [[ -L "$marker_path" && "$(<"$external_path")" == 'external unchanged' ]] || return 1
        unlink "$marker_path"
        unlink "$external_path"
        rmdir "$case_root"
        printf 'e6a-pending-symlink: rc=125 symlink=retained external=unchanged process=0\n'
    }

    run_e6a_lock_case() {
        local kind="$1"
        local case_root="$fixture_root/e6a-lock-$kind"
        local lock_path="$case_root/tsuri_title_exterior_evidence_publish.lock"
        local token_path="$lock_path.owner_token"
        local mutex_path="$lock_path.mutex"
        local gate_path="$fixture_root/e6a-lock-$kind.gate"
        local owner_nonce staging_path
        owner_nonce="$(python3 -c 'import secrets; print(secrets.token_hex(16))')"
        staging_path="$case_root/.$(basename "$token_path").$owner_nonce.pending"
        local output_path="$case_root/output"
        local helper_path="$ROOT/tools/title_exterior_atomic_publish.py"
        local child_pid child_status=0 gate_pid case_root_identity
        mkdir -p "$case_root"
        case_root_identity="$(stat -f '%d:%i' "$case_root")" || return 125
        : >"$gate_path"
        spawn_owned_actor child_pid old e6a-lock "$harness_pid" 1 "$output_path" "$case_root/helper.log" -- \
			env TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 \
			TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$fixture_root" \
			TSURI_TITLE_EXTERIOR_LOCK_AFTER_CREATE_GATE="$([[ "$kind" == after-create ]] && printf '%s' "$gate_path" || true)" \
			TSURI_TITLE_EXTERIOR_LOCK_AFTER_STAGING_CREATE_GATE="$([[ "$kind" == after-staging-create ]] && printf '%s' "$gate_path" || true)" \
			TSURI_TITLE_EXTERIOR_LOCK_AFTER_TOKEN_GATE="$([[ "$kind" == after-token ]] && printf '%s' "$gate_path" || true)" \
			python3 "$helper_path" try-acquire --lock-path "$lock_path" --token-path "$token_path" \
			--mutex-path "$mutex_path" --owner-pid "$$" --owner-nonce "$owner_nonce" || return 125
        old_pid="$child_pid"
        for _wait in $(seq 1 200); do [[ -s "$gate_path" ]] && break; sleep 0.02; done
        gate_pid="$(<"$gate_path")"
        [[ "$gate_pid" =~ ^[0-9]+$ ]] || return 1
        kill -KILL "$gate_pid"
        wait_owned_child_registered "$child_pid" 2>/dev/null || child_status=$?
        assert_owned_group_gone "$child_pid" "$old_group" || return 125
        old_pid=""
        [[ "$child_status" == 137 ]] || return 1
        python3 "$helper_path" rollback-acquire --lock-path "$lock_path" --token-path "$token_path" \
            --mutex-path "$mutex_path" --owner-pid "$$" --owner-nonce "$owner_nonce" || return 1
        [[ ! -e "$lock_path" && ! -e "$token_path" && ! -e "$staging_path" ]] || return 1
        unlink "$gate_path" 2>/dev/null || true
        retire_contract_case_tree_exact "$case_root" "$case_root_identity" || return 125
        printf 'e6a-lock-%s: rc=137 rollback=0 lock=0 token=0 staging=0 process=0\n' "$kind"
    }

    run_e6a_token_only_case() {
        local case_root="$fixture_root/e6a-lock-token-only"
        local lock_path="$case_root/tsuri_title_exterior_evidence_publish.lock"
        local token_path="$lock_path.owner_token"
        local mutex_path="$lock_path.mutex"
        local owner_nonce token_value case_root_identity
        mkdir -p "$case_root"
        case_root_identity="$(stat -f '%d:%i' "$case_root")" || return 125
        owner_nonce="$(python3 -c 'import secrets; print(secrets.token_hex(16))')"
        token_value="$owner_nonce"
        printf '%s\n' "$token_value" >"$token_path"
        chmod 600 "$token_path"
        python3 "$ROOT/tools/title_exterior_atomic_publish.py" rollback-acquire --lock-path "$lock_path" \
            --token-path "$token_path" --mutex-path "$mutex_path" --owner-pid "$$" --owner-nonce "$owner_nonce"
        [[ ! -e "$token_path" && ! -L "$token_path" ]] || return 1
        retire_contract_case_tree_exact "$case_root" "$case_root_identity" || return 125
        printf 'e6a-lock-token-only: rc=0 token=0 process=0\n'
    }

    run_e6a_shell_acquire_case() {
        local case_root="$fixture_root/e6a-lock-shell"
        local lock_path="$case_root/tsuri_title_exterior_evidence_publish.lock"
        local gate_path="$fixture_root/e6a-lock-shell.gate"
        local child_pid child_status=0 gate_pid case_root_identity
        mkdir -p "$case_root"
        case_root_identity="$(stat -f '%d:%i' "$case_root")" || return 125
        : >"$gate_path"
        spawn_owned_actor child_pid old e6a-lock-shell "$harness_pid" 1 "$case_root/output" "$case_root/helper.log" -- \
			env TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 \
			TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$fixture_root" \
			TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR="$lock_path" \
			TSURI_TITLE_EXTERIOR_LOCK_AFTER_TOKEN_GATE="$gate_path" \
			bash -c 'source "$1"; acquire_title_exterior_evidence_lock' bash "$ROOT/tools/title_exterior_evidence_lock.sh" || return 125
        old_pid="$child_pid"
        for _wait in $(seq 1 200); do [[ -s "$gate_path" ]] && break; sleep 0.02; done
        gate_pid="$(<"$gate_path")"
        [[ "$gate_pid" =~ ^[0-9]+$ ]] || return 1
        kill -KILL "$gate_pid"
        wait_owned_child_registered "$child_pid" 2>/dev/null || child_status=$?
        assert_owned_group_gone "$child_pid" "$old_group" || return 125
        old_pid=""
        [[ "$child_status" == 125 ]] || return 1
        [[ ! -e "$lock_path" && ! -e "$lock_path.owner_token" ]] || return 1
        unlink "$gate_path" 2>/dev/null || true
        retire_contract_case_tree_exact "$case_root" "$case_root_identity" || return 125
        printf 'e6a-lock-shell: rc=125 pending-rollback=0 lock=0 token=0 process=0\n'
    }

    run_e6a_precreate_case() {
        local mode="$1"
        local case_root="$fixture_root/e6a-precreate-$mode"
        local product_worktree="$case_root/worktree"
        local evidence_dir="$product_worktree/docs/qa/evidence/title"
        local lock_path="$case_root/tsuri_title_exterior_evidence_publish.lock"
        local target_path="$evidence_dir/published-target.png"
        local gate_path="$fixture_root/e6a-precreate-$mode.gate"
        local manifest_path="$fixture_root/e6a-precreate-$mode.manifest"
        local product_log="$case_root/product.log"
        local child_pid child_status=0 helper_pid partial_mode case_root_identity
        mkdir -p "$product_worktree/tools" "$evidence_dir"
        case_root_identity="$(stat -f '%d:%i' "$case_root")" || return 125
        cp "$ROOT/tools/title_exterior_same_state_capture.sh" "$product_worktree/tools/title_exterior_same_state_capture.sh"
        cp "$ROOT/tools/title_exterior_evidence_lock.sh" "$product_worktree/tools/title_exterior_evidence_lock.sh"
        cp "$ROOT/tools/title_exterior_atomic_publish.py" "$product_worktree/tools/title_exterior_atomic_publish.py"
        printf 'old evidence\n' >"$target_path"
        : >"$gate_path"
        if [[ "$mode" == temp-only ]]; then
            TSURI_TITLE_EXTERIOR_STAGE_PRECREATE_TEMP_GATE="$gate_path"
            TSURI_TITLE_EXTERIOR_STAGE_PRECREATE_MANIFEST_GATE=""
        else
            TSURI_TITLE_EXTERIOR_STAGE_PRECREATE_TEMP_GATE=""
            TSURI_TITLE_EXTERIOR_STAGE_PRECREATE_MANIFEST_GATE="$gate_path"
        fi
        case "$mode" in
            temp-only) partial_mode="" ;;
            empty) partial_mode="empty-manifest" ;;
            partial) partial_mode="partial-manifest" ;;
            manifest-only) partial_mode="manifest-only" ;;
            *) return 1 ;;
        esac
        spawn_owned_actor child_pid old e6a-precreate "$harness_pid" 1 "$product_log" "$product_log" -- \
			env TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 \
			TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$fixture_root" \
			TSURI_TITLE_EXTERIOR_SAME_STATE_FOCUSED=1 \
			TSURI_TITLE_EXTERIOR_CAPTURE_TEMP_PARENT="$fixture_root" \
			TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR="$lock_path" \
			TSURI_TITLE_EXTERIOR_STAGE_TEMP_MANIFEST="$manifest_path" \
			TSURI_TITLE_EXTERIOR_STAGE_PRECREATE_TEMP_GATE="${TSURI_TITLE_EXTERIOR_STAGE_PRECREATE_TEMP_GATE:-}" \
			TSURI_TITLE_EXTERIOR_STAGE_PRECREATE_MANIFEST_GATE="${TSURI_TITLE_EXTERIOR_STAGE_PRECREATE_MANIFEST_GATE:-}" \
			TSURI_TITLE_EXTERIOR_STAGE_PRECREATE_PARTIAL_MODE="$partial_mode" \
			"$product_worktree/tools/title_exterior_same_state_capture.sh" || return 125
        old_pid="$child_pid"
        for _wait in $(seq 1 300); do [[ -s "$gate_path" ]] && break; sleep 0.02; done
        [[ -s "$gate_path" ]] || return 1
        helper_pid="$(<"$gate_path")"
        [[ "$helper_pid" =~ ^[0-9]+$ ]] || return 1
        kill -KILL "$helper_pid"
        wait_owned_child_registered "$child_pid" 2>/dev/null || child_status=$?
        assert_owned_group_gone "$child_pid" "$old_group" || return 125
        old_pid=""
        [[ "$child_status" == 125 ]] || return 1
        [[ "$(<"$target_path")" == 'old evidence' ]] || return 1
        [[ ! -e "$manifest_path" && ! -L "$manifest_path" ]] || return 1
        [[ -z "$(find "$evidence_dir" -maxdepth 1 \( -name '.u04_same_state_stage.*' -o -name '..u04_same_state_stage.*.atomic.*' \) -print -quit)" ]] || return 1
        [[ ! -e "$manifest_path.identity" && ! -L "$manifest_path.identity" ]] || return 1
        [[ -z "$(find "$fixture_root" -maxdepth 1 -name 'tsuri_title_exterior_same_state_capture.*' -print -quit)" ]] || return 1
        [[ ! -e "$lock_path" && ! -e "$lock_path.owner_token" ]] || return 1
        unlink "$gate_path" 2>/dev/null || true
        retire_contract_case_tree_exact "$case_root" "$case_root_identity" || return 125
        printf 'e6a-precreate-%s: rc=125 target=unchanged temp=0 manifest=0 roots=0 lock=0 process=0\n' "$mode"
    }

    run_e6a_root_case
    run_e6a_barrier_case temp
    run_e6a_barrier_case link
    run_e6a_lock_case after-create
    run_e6a_lock_case after-staging-create
    run_e6a_lock_case after-token
    run_e6a_token_only_case
    run_e6a_pending_symlink_case
    run_e6a_shell_acquire_case
    run_e6a_precreate_case temp-only
    run_e6a_precreate_case empty
    run_e6a_precreate_case partial
    run_e6a_precreate_case manifest-only
    printf 'e6a-resource-acquisition: roots=0 barrier-partial=0 lock-pair-partial=0 token-only=0 precreate-partial=0 process=0\n'
    authorize_harness_cleanup || exit 125
    exit 0
fi

if [[ "${TSURI_ATOMIC_MUTEX_CONTRACT_MODE:-}" == "product_boot_ancestor_swap" ]]; then
    # Concern D: 協調helperが所有するrun固有fixture内で、product検証後のancestor差替えをfail-closedにする。
    product_worktree="$fixture_root/product-worktree"
    product_evidence="$product_worktree/fixture-evidence/title"
    external_root="$fixture_root/external"
    external_evidence="$external_root/title"
    product_target="$product_evidence/2026-07-27_u04_product_icon_shrink.png"
    boot_target="$product_evidence/2026-07-27_u04_boot_splash_runtime.png"
    external_product="$external_evidence/2026-07-27_u04_product_icon_shrink.png"
    external_boot="$external_evidence/2026-07-27_u04_boot_splash_runtime.png"
    boot_marker="$fixture_root/product-before-boot.marker"
    boot_gate="$fixture_root/product-before-boot.gate"
    product_log="$fixture_root/product.log"
    original_evidence="$fixture_root/original-evidence"

    mkdir -p "$product_worktree/tools" "$product_worktree/assets/product" "$product_evidence" "$external_evidence"
    cp "$ROOT/tools/build_title_exterior_product_evidence.py" "$product_worktree/tools/build_title_exterior_product_evidence.py"
    cp "$ROOT/tools/title_exterior_atomic_publish.py" "$product_worktree/tools/title_exterior_atomic_publish.py"
    cp "$ROOT/assets/product/tsuri_quest_product_icon.png" "$product_worktree/assets/product/tsuri_quest_product_icon.png"
    cp "$ROOT/assets/product/tsuri_quest_product_splash.png" "$product_worktree/assets/product/tsuri_quest_product_splash.png"
    cp "$ROOT/docs/qa/evidence/title/2026-07-27_u04_boot_splash_runtime.png" "$boot_target"
    printf 'external-product-sentinel\n' > "$external_product"
    printf 'external-boot-sentinel\n' > "$external_boot"
    external_product_inode="$(stat -f '%d:%i' "$external_product")"
    external_boot_inode="$(stat -f '%d:%i' "$external_boot")"
    : > "$boot_gate"

    set +e
    spawn_owned_actor product_pid old product-evidence "$harness_pid" 1 "$product_log" "$product_log" -- \
		env TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1 \
		TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$fixture_root" \
		TSURI_TITLE_EXTERIOR_PRODUCT_BEFORE_BOOT_MARKER="$boot_marker" \
		TSURI_TITLE_EXTERIOR_PRODUCT_BEFORE_BOOT_GATE="$boot_gate" \
		python3 "$product_worktree/tools/build_title_exterior_product_evidence.py" "$product_evidence" || return 125
    old_pid="$product_pid"
    marker_seen=1
    for _wait in $(seq 1 200); do
        if [[ -f "$boot_marker" && ! -L "$boot_marker" ]]; then
            marker_seen=0
            break
        fi
        kill -0 "$product_pid" 2>/dev/null || break
        sleep 0.02
    done
	if [[ "$marker_seen" != 0 ]]; then
		wait_owned_child_for_prefix old "$product_pid"
		product_status=$?
		set -e
		old_pid=""
		printf '%s\n' "$(<"$product_log")" >&2
		retire_product_fixture_artifacts || exit 125
		exit "$product_status"
    fi
    mv "$product_worktree/fixture-evidence" "$original_evidence"
    ln -s "$external_root" "$product_worktree/fixture-evidence"
    unlink "$boot_gate"
    product_status=0
	wait_owned_child_for_prefix old "$product_pid" || product_status=$?
        assert_owned_group_gone "$product_pid" "$old_group" || return 125
        old_pid=""
    set -e

    [[ "$product_status" == 125 ]]
    [[ "$(stat -f '%d:%i' "$external_product")" == "$external_product_inode" ]]
    [[ "$(stat -f '%d:%i' "$external_boot")" == "$external_boot_inode" ]]
    cmp -s <(printf 'external-product-sentinel\n') "$external_product"
    cmp -s <(printf 'external-boot-sentinel\n') "$external_boot"
    ! rg -q 'real boot splash capture pass' "$product_log"
	! kill -0 "$product_pid" 2>/dev/null
	retire_product_fixture_artifacts || exit 125
	printf 'product-boot-ancestor-swap: rc=%s external-publish=0 mixed-product-boot=0 process=0\n' "$product_status"
    authorize_harness_cleanup || exit 125
    exit 0
fi

if [[ "${TSURI_ATOMIC_MUTEX_CONTRACT_MODE:-}" == "marker_quarantine_minimal" ]]; then
    # Focused Concern C contract for one cooperating helper-owned fixture root.
    python3 - "$ROOT/tools/title_exterior_atomic_publish.py" "$fixture_root" <<'PY'
import errno
import importlib.util
import os
import secrets
import stat
import sys
from pathlib import Path

helper_path = Path(sys.argv[1]).resolve()
fixture_root = Path(sys.argv[2])
spec = importlib.util.spec_from_file_location("title_exterior_atomic_publish", helper_path)
module = importlib.util.module_from_spec(spec)
assert spec.loader is not None
spec.loader.exec_module(module)

owned_case_roots: dict[Path, tuple[int, int, tuple[int, int]]] = {}


def create_case_root(root: Path) -> None:
    flags = os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | getattr(os, "O_NOFOLLOW", 0)
    parent_fd = os.open(root.parent, flags)
    root_fd = -1
    try:
        os.mkdir(root.name, 0o700, dir_fd=parent_fd)
        root_fd = os.open(root.name, flags, dir_fd=parent_fd)
        value = os.fstat(root_fd)
        current = os.stat(root.name, dir_fd=parent_fd, follow_symlinks=False)
        if (
            not stat.S_ISDIR(value.st_mode)
            or value.st_uid != os.getuid()
            or stat.S_IMODE(value.st_mode) != 0o700
            or (value.st_dev, value.st_ino) != (current.st_dev, current.st_ino)
        ):
            raise SystemExit(125)
        owned_case_roots[root] = (parent_fd, root_fd, (value.st_dev, value.st_ino))
    except BaseException:
        if root_fd >= 0:
            os.close(root_fd)
        os.close(parent_fd)
        raise


def retire_case_root(root: Path) -> None:
    try:
        parent_fd, root_fd, expected = owned_case_roots.pop(root)
    except KeyError as error:
        raise SystemExit(125) from error
    flags = os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | getattr(os, "O_NOFOLLOW", 0)
    quarantine_name = f".{root.name}.case-retire-{secrets.token_hex(16)}"
    quarantine_moved = False
    quarantine_exact = False

    def path_absent(directory_fd: int, name: str) -> bool:
        try:
            os.stat(name, dir_fd=directory_fd, follow_symlinks=False)
        except FileNotFoundError:
            return True
        except OSError:
            raise SystemExit(125)
        return False

    def entry_absent(name: str) -> bool:
        return path_absent(parent_fd, name)

    def root_binding(name: str) -> None:
        held = os.fstat(root_fd)
        current = os.stat(name, dir_fd=parent_fd, follow_symlinks=False)
        if (
            not stat.S_ISDIR(held.st_mode)
            or stat.S_ISLNK(current.st_mode)
            or not stat.S_ISDIR(current.st_mode)
            or held.st_uid != os.getuid()
            or current.st_uid != os.getuid()
            or (held.st_dev, held.st_ino) != expected
            or (current.st_dev, current.st_ino) != expected
        ):
            raise SystemExit(125)

    def root_guard() -> None:
        root_binding(quarantine_name)
        if not entry_absent(root.name):
            raise SystemExit(125)

    def restore_untrusted_quarantine() -> None:
        if not quarantine_moved or quarantine_exact:
            return
        try:
            os.stat(quarantine_name, dir_fd=parent_fd, follow_symlinks=False)
        except OSError:
            return
        if not entry_absent(root.name):
            return
        try:
            module._rename_noreplace(
                quarantine_name,
                parent_fd,
                root.name,
                parent_fd,
            )
            os.fsync(parent_fd)
        except (OSError, module.LockBoundaryError):
            return

    def quarantine_entry(
        directory_fd: int, public_name: str, identity: tuple[int, int]
    ) -> str:
        quarantine = f".{public_name}.entry-retire-{secrets.token_hex(16)}"
        if not path_absent(directory_fd, quarantine):
            raise SystemExit(125)
        module._rename_noreplace(
            public_name, directory_fd, quarantine, directory_fd
        )
        os.fsync(directory_fd)
        current = os.stat(
            quarantine, dir_fd=directory_fd, follow_symlinks=False
        )
        if (
            (current.st_dev, current.st_ino) != identity
            or current.st_uid != os.getuid()
        ):
            if path_absent(directory_fd, public_name):
                try:
                    module._rename_noreplace(
                        quarantine, directory_fd, public_name, directory_fd
                    )
                    os.fsync(directory_fd)
                except (OSError, module.LockBoundaryError):
                    pass
            raise SystemExit(125)
        if not path_absent(directory_fd, public_name):
            raise SystemExit(125)
        return quarantine

    def retire(directory_fd: int, directory_guard) -> None:
        directory_guard()
        for name in os.listdir(directory_fd):
            directory_guard()
            value = os.stat(name, dir_fd=directory_fd, follow_symlinks=False)
            identity = (value.st_dev, value.st_ino)
            if value.st_uid != os.getuid():
                raise SystemExit(125)
            if stat.S_ISDIR(value.st_mode) and not stat.S_ISLNK(value.st_mode):
                child_fd = os.open(name, flags, dir_fd=directory_fd)
                try:
                    child_value = os.fstat(child_fd)
                    if (
                        (child_value.st_dev, child_value.st_ino) != identity
                        or child_value.st_uid != os.getuid()
                    ):
                        raise SystemExit(125)
                    child_quarantine = quarantine_entry(
                        directory_fd, name, identity
                    )

                    def child_guard() -> None:
                        directory_guard()
                        current = os.stat(
                            child_quarantine,
                            dir_fd=directory_fd,
                            follow_symlinks=False,
                        )
                        held = os.fstat(child_fd)
                        if (
                            (held.st_dev, held.st_ino) != identity
                            or (current.st_dev, current.st_ino) != identity
                            or current.st_uid != os.getuid()
                            or not path_absent(directory_fd, name)
                        ):
                            raise SystemExit(125)

                    child_guard()
                    retire(child_fd, child_guard)
                    child_guard()
                    os.rmdir(child_quarantine, dir_fd=directory_fd)
                    os.fsync(directory_fd)
                finally:
                    os.close(child_fd)
            elif stat.S_ISREG(value.st_mode) or stat.S_ISLNK(value.st_mode):
                entry_fd = -1
                try:
                    if stat.S_ISREG(value.st_mode):
                        entry_fd = os.open(
                            name,
                            os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0),
                            dir_fd=directory_fd,
                        )
                        held = os.fstat(entry_fd)
                        if (
                            (held.st_dev, held.st_ino) != identity
                            or held.st_uid != os.getuid()
                        ):
                            raise SystemExit(125)
                    entry_quarantine = quarantine_entry(
                        directory_fd, name, identity
                    )
                    directory_guard()
                    current = os.stat(
                        entry_quarantine,
                        dir_fd=directory_fd,
                        follow_symlinks=False,
                    )
                    if (
                        (current.st_dev, current.st_ino) != identity
                        or current.st_uid != os.getuid()
                        or not path_absent(directory_fd, name)
                    ):
                        raise SystemExit(125)
                    if entry_fd >= 0:
                        held = os.fstat(entry_fd)
                        if (held.st_dev, held.st_ino) != identity:
                            raise SystemExit(125)
                    os.unlink(entry_quarantine, dir_fd=directory_fd)
                    os.fsync(directory_fd)
                finally:
                    if entry_fd >= 0:
                        os.close(entry_fd)
            else:
                raise SystemExit(125)

    try:
        root_binding(root.name)
        if not entry_absent(quarantine_name):
            raise SystemExit(125)
        module._rename_noreplace(
            root.name,
            parent_fd,
            quarantine_name,
            parent_fd,
        )
        quarantine_moved = True
        os.fsync(parent_fd)
        quarantine_value = os.stat(
            quarantine_name, dir_fd=parent_fd, follow_symlinks=False
        )
        quarantine_exact = (
            (quarantine_value.st_dev, quarantine_value.st_ino) == expected
        )
        if not quarantine_exact:
            restore_untrusted_quarantine()
            raise SystemExit(125)
        root_guard()
        retire(root_fd, root_guard)
        root_guard()
        os.rmdir(quarantine_name, dir_fd=parent_fd)
        os.fsync(parent_fd)
    except (OSError, module.LockBoundaryError):
        raise SystemExit(125)
    finally:
        restore_untrusted_quarantine()
        os.close(root_fd)
        os.close(parent_fd)


def create_marker(path: Path, content: bytes = b"") -> None:
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0), 0o600)
    try:
        os.write(fd, content)
        os.fsync(fd)
    finally:
        os.close(fd)


def marker_identity(path: Path) -> tuple[str, int, int, int]:
    result = path.stat(follow_symlinks=False)
    return (
        f"{result.st_dev}:{result.st_ino}",
        result.st_uid,
        result.st_mode & 0o777,
        result.st_size,
    )


def invoke(marker: Path) -> None:
    result = marker.stat(follow_symlinks=False)
    module.safe_remove_marker(
        marker,
        f"{result.st_dev}:{result.st_ino}",
        os.getuid(),
        b"",
    )


def quarantine_dirs(case_root: Path, marker: Path) -> list[Path]:
    return sorted(case_root.glob(f".{marker.name}.owned.*"))


def run_normal() -> None:
    case_root = fixture_root / "marker-normal"
    create_case_root(case_root)
    marker = case_root / "marker"
    unrelated = case_root / "unrelated"
    create_marker(marker)
    unrelated.write_bytes(b"unchanged\n")
    invoke(marker)
    assert not marker.exists() and not marker.is_symlink()
    assert not quarantine_dirs(case_root, marker)
    assert unrelated.read_bytes() == b"unchanged\n"
    print("marker-normal: rc=0 marker=removed quarantine=residue0")
    retire_case_root(case_root)


def run_unlink_failure_restores() -> None:
    case_root = fixture_root / "marker-unlink-failure"
    create_case_root(case_root)
    marker = case_root / "marker"
    unrelated = case_root / "unrelated"
    create_marker(marker)
    unrelated.write_bytes(b"unchanged\n")
    expected = marker_identity(marker)
    original_unlink = module._unlink_marker_entry

    def fail_before_unlink(entry_dir_fd: int, entry_name: str) -> None:
        raise OSError(errno.EIO, "injected before unlink")

    module._unlink_marker_entry = fail_before_unlink
    try:
        try:
            invoke(marker)
        except module.LockBoundaryError:
            rc = 125
        else:
            raise AssertionError("unlink failure unexpectedly succeeded")
    finally:
        module._unlink_marker_entry = original_unlink
    assert rc == 125
    assert marker_identity(marker) == expected
    assert not quarantine_dirs(case_root, marker)
    assert unrelated.read_bytes() == b"unchanged\n"
    print("marker-unlink-failure: rc=125 marker=restored quarantine=residue0 unrelated=unchanged")
    retire_case_root(case_root)


def run_rmdir_failure_retains_empty_quarantine() -> None:
    case_root = fixture_root / "marker-rmdir-failure"
    create_case_root(case_root)
    marker = case_root / "marker"
    unrelated = case_root / "unrelated"
    create_marker(marker)
    unrelated.write_bytes(b"unchanged\n")
    original_rmdir = module._rmdir_marker_quarantine

    def fail_rmdir(*args: object, **kwargs: object) -> None:
        raise OSError(errno.EIO, "injected after unlink")

    module._rmdir_marker_quarantine = fail_rmdir
    try:
        try:
            invoke(marker)
        except module.LockBoundaryError:
            rc = 125
        else:
            raise AssertionError("rmdir failure unexpectedly succeeded")
    finally:
        module._rmdir_marker_quarantine = original_rmdir
    assert rc == 125
    assert not marker.exists() and not marker.is_symlink()
    retained = quarantine_dirs(case_root, marker)
    assert len(retained) == 1 and not list(retained[0].iterdir())
    assert unrelated.read_bytes() == b"unchanged\n"
    print("marker-rmdir-failure: rc=125 marker=removed quarantine=empty-retained")
    retire_case_root(case_root)


def run_original_basename_occupied() -> None:
    case_root = fixture_root / "marker-basename-occupied"
    create_case_root(case_root)
    marker = case_root / "marker"
    unrelated = case_root / "unrelated"
    create_marker(marker)
    unrelated.write_bytes(b"unchanged\n")
    original_unlink = module._unlink_marker_entry

    def occupy_then_fail(entry_dir_fd: int, entry_name: str) -> None:
        create_marker(marker, b"replacement\n")
        raise OSError(errno.EIO, "injected before unlink")

    module._unlink_marker_entry = occupy_then_fail
    try:
        try:
            invoke(marker)
        except module.LockBoundaryError:
            rc = 125
        else:
            raise AssertionError("occupied basename unexpectedly succeeded")
    finally:
        module._unlink_marker_entry = original_unlink
    assert rc == 125
    assert marker.read_bytes() == b"replacement\n"
    retained = quarantine_dirs(case_root, marker)
    assert len(retained) == 1
    entries = list(retained[0].iterdir())
    assert len(entries) == 1 and entries[0].read_bytes() == b""
    assert unrelated.read_bytes() == b"unchanged\n"
    print("marker-basename-occupied: rc=125 occupant=retained quarantine=retained")
    retire_case_root(case_root)


def run_quarantine_entry_swap(kind: str) -> None:
    case_root = fixture_root / f"marker-entry-swap-{kind}"
    create_case_root(case_root)
    marker = case_root / "marker"
    unrelated = case_root / "unrelated"
    attacker = case_root / f"attacker-{kind}"
    create_marker(marker)
    unrelated.write_bytes(b"unchanged\n")
    original_rename = module._rename_noreplace
    fired = False

    def swap_after_capture(
        source_name: str,
        source_dir_fd: int,
        target_name: str,
        target_dir_fd: int,
    ) -> None:
        nonlocal fired
        original_rename(source_name, source_dir_fd, target_name, target_dir_fd)
        if not fired and source_name == marker.name and target_name.startswith("entry."):
            fired = True
            os.rename(
                target_name,
                attacker.name,
                src_dir_fd=target_dir_fd,
                dst_dir_fd=source_dir_fd,
            )
            if kind == "regular":
                fd = os.open(
                    target_name,
                    os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0),
                    0o600,
                    dir_fd=target_dir_fd,
                )
                os.close(fd)
            elif kind == "symlink":
                os.symlink(unrelated.name, target_name, dir_fd=target_dir_fd)
            elif kind == "hardlink":
                payload = case_root / "hardlink-payload"
                payload.write_bytes(b"replacement\n")
                os.link(payload, target_name, dst_dir_fd=target_dir_fd, follow_symlinks=False)
            else:
                raise AssertionError(kind)

    module._rename_noreplace = swap_after_capture
    try:
        try:
            invoke(marker)
        except (module.LockBoundaryError, OSError):
            rc = 125
        else:
            raise AssertionError(f"{kind} quarantine swap unexpectedly succeeded")
    finally:
        module._rename_noreplace = original_rename
    assert fired and rc == 125
    assert not marker.exists() and not marker.is_symlink()
    assert attacker.read_bytes() == b""
    retained = quarantine_dirs(case_root, marker)
    assert len(retained) == 1
    replacement = next(retained[0].iterdir())
    if kind == "symlink":
        assert replacement.is_symlink()
    else:
        assert replacement.is_file() and not replacement.is_symlink()
    assert unrelated.read_bytes() == b"unchanged\n"
    print(f"marker-entry-swap-{kind}: rc=125 replacement=retained unrelated=unchanged")
    retire_case_root(case_root)


def run_quarantine_directory_swap() -> None:
    case_root = fixture_root / "marker-quarantine-dir-swap"
    create_case_root(case_root)
    marker = case_root / "marker"
    unrelated = case_root / "unrelated"
    create_marker(marker)
    unrelated.write_bytes(b"unchanged\n")
    original_open = module._open_marker_quarantine
    fired = False

    def swap_before_quarantine_open(parent_fd: int, quarantine_name: str, created_stat: os.stat_result) -> int:
        nonlocal fired
        if not fired:
            fired = True
            os.rename(
                quarantine_name,
                "attacker-quarantine",
                src_dir_fd=parent_fd,
                dst_dir_fd=parent_fd,
            )
            os.mkdir(quarantine_name, 0o700, dir_fd=parent_fd)
        return original_open(parent_fd, quarantine_name, created_stat)

    module._open_marker_quarantine = swap_before_quarantine_open
    try:
        try:
            invoke(marker)
        except module.LockBoundaryError:
            rc = 125
        else:
            raise AssertionError("quarantine directory swap unexpectedly succeeded")
    finally:
        module._open_marker_quarantine = original_open
    assert fired and rc == 125
    assert marker.read_bytes() == b""
    assert (case_root / "attacker-quarantine").is_dir()
    retained = quarantine_dirs(case_root, marker)
    assert len(retained) == 1 and retained[0].is_dir()
    assert unrelated.read_bytes() == b"unchanged\n"
    print("marker-quarantine-dir-swap: rc=125 replacement=retained marker=unchanged")
    retire_case_root(case_root)


run_normal()
run_unlink_failure_restores()
run_rmdir_failure_retains_empty_quarantine()
run_original_basename_occupied()
for replacement_kind in ("regular", "symlink", "hardlink"):
    run_quarantine_entry_swap(replacement_kind)
run_quarantine_directory_swap()
print("marker_quarantine_minimal: pass")
PY
    authorize_harness_cleanup || exit 125
    exit 0
fi

if [[ "${TSURI_ATOMIC_MUTEX_CONTRACT_MODE:-}" == "source_capture_minimal" ]]; then
    # Focused Concern B contract: only cooperating helpers share the mutex.
    python3 - "$ROOT/tools/title_exterior_atomic_publish.py" "$fixture_root" <<'PY'
import contextlib
import importlib.util
import io
import os
import secrets
import stat
import sys
from pathlib import Path

helper_path = Path(sys.argv[1]).resolve()
fixture_root = Path(sys.argv[2])
spec = importlib.util.spec_from_file_location("title_exterior_atomic_publish", helper_path)
module = importlib.util.module_from_spec(spec)
assert spec.loader is not None
spec.loader.exec_module(module)

owned_case_roots: dict[Path, tuple[int, int, tuple[int, int]]] = {}


def create_case_root(root: Path) -> None:
    flags = os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | getattr(os, "O_NOFOLLOW", 0)
    parent_fd = os.open(root.parent, flags)
    root_fd = -1
    try:
        os.mkdir(root.name, 0o700, dir_fd=parent_fd)
        root_fd = os.open(root.name, flags, dir_fd=parent_fd)
        value = os.fstat(root_fd)
        current = os.stat(root.name, dir_fd=parent_fd, follow_symlinks=False)
        if (
            not stat.S_ISDIR(value.st_mode)
            or value.st_uid != os.getuid()
            or stat.S_IMODE(value.st_mode) != 0o700
            or (value.st_dev, value.st_ino) != (current.st_dev, current.st_ino)
        ):
            raise SystemExit(125)
        owned_case_roots[root] = (parent_fd, root_fd, (value.st_dev, value.st_ino))
    except BaseException:
        if root_fd >= 0:
            os.close(root_fd)
        os.close(parent_fd)
        raise


def retire_case_root(root: Path) -> None:
    try:
        parent_fd, root_fd, expected = owned_case_roots.pop(root)
    except KeyError as error:
        raise SystemExit(125) from error
    flags = os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | getattr(os, "O_NOFOLLOW", 0)
    quarantine_name = f".{root.name}.case-retire-{secrets.token_hex(16)}"
    quarantine_moved = False
    quarantine_exact = False

    def path_absent(directory_fd: int, name: str) -> bool:
        try:
            os.stat(name, dir_fd=directory_fd, follow_symlinks=False)
        except FileNotFoundError:
            return True
        except OSError:
            raise SystemExit(125)
        return False

    def entry_absent(name: str) -> bool:
        return path_absent(parent_fd, name)

    def root_binding(name: str) -> None:
        held = os.fstat(root_fd)
        current = os.stat(name, dir_fd=parent_fd, follow_symlinks=False)
        if (
            not stat.S_ISDIR(held.st_mode)
            or stat.S_ISLNK(current.st_mode)
            or not stat.S_ISDIR(current.st_mode)
            or held.st_uid != os.getuid()
            or current.st_uid != os.getuid()
            or (held.st_dev, held.st_ino) != expected
            or (current.st_dev, current.st_ino) != expected
        ):
            raise SystemExit(125)

    def root_guard() -> None:
        root_binding(quarantine_name)
        if not entry_absent(root.name):
            raise SystemExit(125)

    def restore_untrusted_quarantine() -> None:
        if not quarantine_moved or quarantine_exact:
            return
        try:
            os.stat(quarantine_name, dir_fd=parent_fd, follow_symlinks=False)
        except OSError:
            return
        if not entry_absent(root.name):
            return
        try:
            module._rename_noreplace(
                quarantine_name,
                parent_fd,
                root.name,
                parent_fd,
            )
            os.fsync(parent_fd)
        except (OSError, module.LockBoundaryError):
            return

    def quarantine_entry(
        directory_fd: int, public_name: str, identity: tuple[int, int]
    ) -> str:
        quarantine = f".{public_name}.entry-retire-{secrets.token_hex(16)}"
        if not path_absent(directory_fd, quarantine):
            raise SystemExit(125)
        module._rename_noreplace(
            public_name, directory_fd, quarantine, directory_fd
        )
        os.fsync(directory_fd)
        current = os.stat(
            quarantine, dir_fd=directory_fd, follow_symlinks=False
        )
        if (
            (current.st_dev, current.st_ino) != identity
            or current.st_uid != os.getuid()
        ):
            if path_absent(directory_fd, public_name):
                try:
                    module._rename_noreplace(
                        quarantine, directory_fd, public_name, directory_fd
                    )
                    os.fsync(directory_fd)
                except (OSError, module.LockBoundaryError):
                    pass
            raise SystemExit(125)
        if not path_absent(directory_fd, public_name):
            raise SystemExit(125)
        return quarantine

    def retire(directory_fd: int, directory_guard) -> None:
        directory_guard()
        for name in os.listdir(directory_fd):
            directory_guard()
            value = os.stat(name, dir_fd=directory_fd, follow_symlinks=False)
            identity = (value.st_dev, value.st_ino)
            if value.st_uid != os.getuid():
                raise SystemExit(125)
            if stat.S_ISDIR(value.st_mode) and not stat.S_ISLNK(value.st_mode):
                child_fd = os.open(name, flags, dir_fd=directory_fd)
                try:
                    child_value = os.fstat(child_fd)
                    if (
                        (child_value.st_dev, child_value.st_ino) != identity
                        or child_value.st_uid != os.getuid()
                    ):
                        raise SystemExit(125)
                    child_quarantine = quarantine_entry(
                        directory_fd, name, identity
                    )

                    def child_guard() -> None:
                        directory_guard()
                        current = os.stat(
                            child_quarantine,
                            dir_fd=directory_fd,
                            follow_symlinks=False,
                        )
                        held = os.fstat(child_fd)
                        if (
                            (held.st_dev, held.st_ino) != identity
                            or (current.st_dev, current.st_ino) != identity
                            or current.st_uid != os.getuid()
                            or not path_absent(directory_fd, name)
                        ):
                            raise SystemExit(125)

                    child_guard()
                    retire(child_fd, child_guard)
                    child_guard()
                    os.rmdir(child_quarantine, dir_fd=directory_fd)
                    os.fsync(directory_fd)
                finally:
                    os.close(child_fd)
            elif stat.S_ISREG(value.st_mode) or stat.S_ISLNK(value.st_mode):
                entry_fd = -1
                try:
                    if stat.S_ISREG(value.st_mode):
                        entry_fd = os.open(
                            name,
                            os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0),
                            dir_fd=directory_fd,
                        )
                        held = os.fstat(entry_fd)
                        if (
                            (held.st_dev, held.st_ino) != identity
                            or held.st_uid != os.getuid()
                        ):
                            raise SystemExit(125)
                    entry_quarantine = quarantine_entry(
                        directory_fd, name, identity
                    )
                    directory_guard()
                    current = os.stat(
                        entry_quarantine,
                        dir_fd=directory_fd,
                        follow_symlinks=False,
                    )
                    if (
                        (current.st_dev, current.st_ino) != identity
                        or current.st_uid != os.getuid()
                        or not path_absent(directory_fd, name)
                    ):
                        raise SystemExit(125)
                    if entry_fd >= 0:
                        held = os.fstat(entry_fd)
                        if (held.st_dev, held.st_ino) != identity:
                            raise SystemExit(125)
                    os.unlink(entry_quarantine, dir_fd=directory_fd)
                    os.fsync(directory_fd)
                finally:
                    if entry_fd >= 0:
                        os.close(entry_fd)
            else:
                raise SystemExit(125)

    try:
        root_binding(root.name)
        if not entry_absent(quarantine_name):
            raise SystemExit(125)
        module._rename_noreplace(
            root.name,
            parent_fd,
            quarantine_name,
            parent_fd,
        )
        quarantine_moved = True
        os.fsync(parent_fd)
        quarantine_value = os.stat(
            quarantine_name, dir_fd=parent_fd, follow_symlinks=False
        )
        quarantine_exact = (
            (quarantine_value.st_dev, quarantine_value.st_ino) == expected
        )
        if not quarantine_exact:
            restore_untrusted_quarantine()
            raise SystemExit(125)
        root_guard()
        retire(root_fd, root_guard)
        root_guard()
        os.rmdir(quarantine_name, dir_fd=parent_fd)
        os.fsync(parent_fd)
    except (OSError, module.LockBoundaryError):
        raise SystemExit(125)
    finally:
        restore_untrusted_quarantine()
        os.close(root_fd)
        os.close(parent_fd)


def acquire(case_root: Path) -> tuple[Path, Path, Path, tuple[str, str, str, str]]:
    lock_path = case_root / "publish.lock"
    token_path = Path(f"{lock_path}.owner_token")
    mutex_path = Path(f"{lock_path}.mutex")
    owner_nonce = "0123456789abcdef0123456789abcdef"
    staging = case_root / f".{token_path.name}.{owner_nonce}.pending"
    anchor = Path(f"{staging}.anchor")
    anchor_fd = os.open(anchor, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC, 0o600)
    try:
        os.write(anchor_fd, f"PENDING\t{owner_nonce}\t{staging.name}\n".encode("ascii"))
        os.fsync(anchor_fd)
    finally:
        os.close(anchor_fd)
    anchor_identity = f"{anchor.stat().st_dev}:{anchor.stat().st_ino}"
    output = io.StringIO()
    with contextlib.redirect_stdout(output):
        assert module.acquire_lock_once(
            lock_path,
            token_path,
            mutex_path,
            str(os.getppid()),
            owner_nonce,
            anchor,
            anchor_identity,
        ) == 0
    fields = output.getvalue().strip().split("\t")
    assert len(fields) == 4
    return lock_path, token_path, mutex_path, tuple(fields)


def replace(
    module_args: tuple[Path, Path, Path, tuple[str, str, str, str]],
    source: Path,
    target: Path,
    source_dir_fd: int,
    target_dir_fd: int,
    target_dir: Path,
    target_chain: tuple[tuple[str, str], ...],
) -> None:
    lock_path, token_path, _mutex_path, expected = module_args
    module.atomic_replace(
        source,
        target,
        lock_path,
        token_path,
        *expected,
        source_dir_fd=source_dir_fd,
        target_dir_fd=target_dir_fd,
        source_name=source.name,
        target_name=target.name,
        target_dir_path=target_dir,
        expected_target_dir_inode=target_chain[-1][1],
        expected_target_dir_chain=target_chain,
    )


def release(module_args: tuple[Path, Path, Path, tuple[str, str, str, str]]) -> None:
    lock_path, token_path, mutex_path, expected = module_args
    assert module.release_lock(lock_path, token_path, *expected, mutex_path)
    assert not lock_path.exists() and not token_path.exists()


def run_same_directory_case(case_name: str, target_present: bool) -> None:
    case_root = fixture_root / case_name
    create_case_root(case_root)
    source = case_root / "source.txt"
    target = case_root / "target.txt"
    source.write_bytes(b"source\n")
    if target_present:
        target.write_bytes(b"old-target\n")
    module_args = acquire(case_root)
    directory_fd, target_chain = module._open_stable_directory_chain(case_root)
    try:
        replace(module_args, source, target, directory_fd, directory_fd, case_root, target_chain)
        assert target.read_bytes() == b"source\n"
        assert not source.exists()
        assert not list(case_root.glob(f".{source.name}.atomic.*"))
        release(module_args)
        assert sorted(entry.name for entry in case_root.iterdir()) == ["publish.lock.mutex", "target.txt"]
        print(f"{case_name}: rc=0 source=gone target=source residue=0")
    finally:
        os.close(directory_fd)
        retire_case_root(case_root)


def run_separate_directory_case() -> None:
    case_root = fixture_root / "separate-directory"
    source_dir = case_root / "source-dir"
    target_dir = case_root / "target-dir"
    create_case_root(case_root)
    source_dir.mkdir()
    target_dir.mkdir()
    source = source_dir / "source.txt"
    target = target_dir / "target.txt"
    source.write_bytes(b"source\n")
    target.write_bytes(b"old-target\n")
    module_args = acquire(case_root)
    source_dir_fd, _ = module._open_stable_directory_chain(source_dir)
    target_dir_fd, target_chain = module._open_stable_directory_chain(target_dir)
    try:
        try:
            replace(module_args, source, target, source_dir_fd, target_dir_fd, target_dir, target_chain)
        except module.LockBoundaryError:
            rc = 125
        else:
            raise AssertionError("separate-directory unexpectedly succeeded")
        assert rc == 125
        assert source.read_bytes() == b"source\n"
        assert target.read_bytes() == b"old-target\n"
        assert not list(source_dir.glob(f".{source.name}.atomic.*"))
        release(module_args)
        print("separate-directory: rc=125 source=unchanged target=unchanged")
    finally:
        os.close(target_dir_fd)
        os.close(source_dir_fd)
        retire_case_root(case_root)


def run_source_swap_case(kind: str) -> None:
    case_root = fixture_root / f"source-chain-swap-{kind}"
    create_case_root(case_root)
    source = case_root / "source.txt"
    target = case_root / "target.txt"
    unrelated = case_root / "unrelated.txt"
    attacker = case_root / f"attacker-{kind}.txt"
    source.write_bytes(b"source\n")
    target.write_bytes(b"old-target\n")
    unrelated.write_bytes(b"unrelated\n")
    module_args = acquire(case_root)
    directory_fd, target_chain = module._open_stable_directory_chain(case_root)
    original_assert = module._assert_stable_publish_directory
    fired = False

    def swap_source_during_chain_check(fd: int, path: Path, chain: tuple[tuple[str, str], ...]) -> None:
        nonlocal fired
        if not fired:
            fired = True
            os.rename(source.name, attacker.name, src_dir_fd=fd, dst_dir_fd=fd)
            if kind == "regular":
                source.write_bytes(b"replacement\n")
            elif kind == "symlink":
                os.symlink(unrelated.name, source)
            elif kind == "hardlink":
                payload = case_root / "hardlink-payload"
                payload.write_bytes(b"replacement\n")
                os.link(payload, source)
            else:
                raise AssertionError(kind)
        original_assert(fd, path, chain)

    try:
        module._assert_stable_publish_directory = swap_source_during_chain_check
        try:
            replace(module_args, source, target, directory_fd, directory_fd, case_root, target_chain)
        except module.LockBoundaryError:
            rc = 125
        else:
            raise AssertionError(f"{kind} source swap unexpectedly succeeded")
        assert fired and rc == 125
        assert target.read_bytes() == b"old-target\n"
        assert attacker.read_bytes() == b"source\n"
        if kind == "regular":
            assert source.read_bytes() == b"replacement\n"
        elif kind == "symlink":
            assert source.is_symlink() and os.readlink(source) == unrelated.name
        else:
            payload = case_root / "hardlink-payload"
            assert source.stat().st_ino == payload.stat().st_ino
        assert not list(case_root.glob(f".{source.name}.atomic.*"))
        release(module_args)
        print(f"source-chain-swap-{kind}: rc=125 source=attack-retained target=unchanged")
    finally:
        module._assert_stable_publish_directory = original_assert
        os.close(directory_fd)
        retire_case_root(case_root)


run_same_directory_case("target-present", True)
run_same_directory_case("target-absent", False)
run_separate_directory_case()
for replacement_kind in ("regular", "symlink", "hardlink"):
    run_source_swap_case(replacement_kind)
PY
    authorize_harness_cleanup || exit 125
    exit 0
fi

printf '%s\n' old >"$source_path"
printf '%s\n' before >"$target_path"
printf '%s\n' gate >"$gate"
printf '%s\n' gate >"$new_gate"

export TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR="$lock_dir"
export TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE=1
export TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT="$fixture_root"
source "$ROOT/tools/title_exterior_evidence_lock.sh"
acquire_title_exterior_evidence_lock
snapshot_title_exterior_evidence_lock

[[ -f "$mutex_path" && ! -L "$mutex_path" ]]
[[ "$(stat -f '%Mp%Lp' "$mutex_path")" == "600" ]]

spawn_owned_actor old_pid old atomic-replace "$harness_pid" 1 "$old_log" "$old_log" -- \
	python3 "$ROOT/tools/title_exterior_atomic_publish.py" replace \
	--source "$source_path" --target "$target_path" \
	--lock-path "$lock_dir" --token-path "$token_path" \
	--mutex-path "$mutex_path" \
	--expected-pid "$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_PID" \
	--expected-token "$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_TOKEN" \
	--expected-inode "$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_INODE" \
	--expected-token-inode "$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_TOKEN_INODE" \
	--critical-gate "$gate" --critical-ready "$ready" || exit 125
for _attempt in $(seq 1 100); do [[ -e "$ready" ]] && break; sleep 0.02; done
[[ -f "$ready" && ! -L "$ready" ]]

spawn_owned_actor new_pid new lock-contender "$harness_pid" 1 "$new_log" "$new_log" -- sh -c '
owner=$$
nonce=0123456789abcdef0123456789abcdef
while :; do
    output=$(python3 "$1" try-acquire --lock-path "$2" --token-path "$3" --owner-pid "$owner" --owner-nonce "$nonce" 2>"$7")
    status=$?
    if [ "$status" -eq 0 ]; then
        printf "%s\n" "$output" >"$4"
        printf "acquired\n" >"$5"
        while [ -e "$6" ]; do sleep 0.02; done
        IFS="$(printf "\t")" read -r pid token inode token_inode <<EOF
$output
EOF
        python3 "$1" release --lock-path "$2" --token-path "$3" --owner-pid "$pid" --expected-pid "$pid" --expected-token "$token" --expected-inode "$inode" --expected-token-inode "$token_inode"
        exit $?
    fi
    [ "$status" -eq 75 ] || exit "$status"
    sleep 0.02
done
' sh "$ROOT/tools/title_exterior_atomic_publish.py" "$lock_dir" "$token_path" "$new_output" "$new_ready" "$new_gate" "$new_log" || exit 125
sleep 0.2
kill -0 "$new_pid" 2>/dev/null
[[ ! -s "$new_output" ]]

unlink "$gate"
wait_owned_child_for_prefix old "$old_pid"
old_pid=""
release_title_exterior_evidence_lock
for _attempt in $(seq 1 100); do [[ -e "$new_ready" ]] && break; sleep 0.02; done
[[ -f "$new_ready" && ! -L "$new_ready" ]]
[[ -s "$new_output" ]]
unlink "$new_gate"
wait_owned_child_for_prefix new "$new_pid"
new_pid=""
[[ -s "$new_output" ]]
[[ "$(awk -F '\t' '{print NF}' "$new_output")" == "4" ]]
[[ "$(<"$target_path")" == old ]]
[[ -f "$mutex_path" && ! -L "$mutex_path" ]]
[[ ! -e "$lock_dir" && ! -e "$token_path" ]]

# The shlock stat/open boundary must reject a same-PID replacement inode and
# retain that replacement without creating a token.
python3 - "$ROOT/tools/title_exterior_atomic_publish.py" "$fixture_root" <<'PY'
import importlib.util
import os
import secrets
import stat
import sys
from pathlib import Path

helper_path, fixture_root_name = sys.argv[1:]
spec = importlib.util.spec_from_file_location("title_exterior_atomic_publish", helper_path)
module = importlib.util.module_from_spec(spec)
assert spec.loader is not None
spec.loader.exec_module(module)

root = Path(fixture_root_name) / "shlock-stat-open-swap"
flags = os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | getattr(os, "O_NOFOLLOW", 0)
root_parent_fd = os.open(root.parent, flags)
root_fd = -1
try:
    os.mkdir(root.name, 0o700, dir_fd=root_parent_fd)
    root_fd = os.open(root.name, flags, dir_fd=root_parent_fd)
except BaseException:
    if root_fd >= 0:
        os.close(root_fd)
    os.close(root_parent_fd)
    raise
root_value = os.fstat(root_fd)
root_path_value = os.stat(root.name, dir_fd=root_parent_fd, follow_symlinks=False)
if (
    not stat.S_ISDIR(root_value.st_mode)
    or root_value.st_uid != os.getuid()
    or stat.S_IMODE(root_value.st_mode) != 0o700
    or (root_value.st_dev, root_value.st_ino) != (root_path_value.st_dev, root_path_value.st_ino)
):
    raise SystemExit(125)
root_identity = (root_value.st_dev, root_value.st_ino)
lock_path = root / "tsuri_title_exterior_evidence_publish.lock"
token_path = Path(f"{lock_path}.owner_token")
mutex_path = Path(f"{lock_path}.mutex")
owner_pid = str(os.getppid())
owner_nonce = "0123456789abcdef0123456789abcdef"
staging = root / f".{token_path.name}.{owner_nonce}.pending"
anchor = Path(f"{staging}.anchor")
anchor_fd = os.open(anchor, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC, 0o600)
try:
    os.write(anchor_fd, f"PENDING\t{owner_nonce}\t{staging.name}\n".encode("ascii"))
    os.fsync(anchor_fd)
finally:
    os.close(anchor_fd)
anchor_identity = f"{anchor.stat().st_dev}:{anchor.stat().st_ino}"
original_open = module.os.open
observed_name = "shlock-observed.lock"
fired = False

def swap_before_open(path, flags, mode=0o777, *, dir_fd=None):
    global fired
    if not fired and path == lock_path.name and dir_fd is not None:
        fired = True
        os.rename(path, observed_name, src_dir_fd=dir_fd, dst_dir_fd=dir_fd)
        replacement_fd = original_open(
            path,
            os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0),
            0o600,
            dir_fd=dir_fd,
        )
        try:
            os.write(replacement_fd, f"{owner_pid}\n".encode())
            os.fsync(replacement_fd)
        finally:
            os.close(replacement_fd)
    return original_open(path, flags, mode, dir_fd=dir_fd)

module.os.open = swap_before_open
try:
    try:
        module.acquire_lock_once(lock_path, token_path, mutex_path, owner_pid, owner_nonce, anchor, anchor_identity)
    except module.LockBoundaryError:
        rc = 125
    else:
        raise AssertionError("shlock stat/open swap unexpectedly succeeded")
finally:
    module.os.open = original_open
assert fired and rc == 125
assert lock_path.read_text() == f"{owner_pid}\n"
assert (root / observed_name).read_text() == f"{owner_pid}\n"
assert (lock_path.stat().st_dev, lock_path.stat().st_ino) != (
    (root / observed_name).stat().st_dev,
    (root / observed_name).stat().st_ino,
)
assert not token_path.exists() and not token_path.is_symlink()
assert not anchor.exists() and not staging.exists()
print("shlock-stat-open-swap: rc=125 replacement=retained token=absent")

quarantine_name = f".{root.name}.shlock-retire-{secrets.token_hex(16)}"
quarantine_moved = False
quarantine_exact = False

def path_absent(directory_fd: int, name: str) -> bool:
    try:
        os.stat(name, dir_fd=directory_fd, follow_symlinks=False)
    except FileNotFoundError:
        return True
    except OSError:
        raise SystemExit(125)
    return False

def entry_absent(name: str) -> bool:
    return path_absent(root_parent_fd, name)

def root_binding(name: str) -> None:
    held = os.fstat(root_fd)
    current = os.stat(name, dir_fd=root_parent_fd, follow_symlinks=False)
    if (
        not stat.S_ISDIR(held.st_mode)
        or stat.S_ISLNK(current.st_mode)
        or not stat.S_ISDIR(current.st_mode)
        or held.st_uid != os.getuid()
        or current.st_uid != os.getuid()
        or (held.st_dev, held.st_ino) != root_identity
        or (current.st_dev, current.st_ino) != root_identity
    ):
        raise SystemExit(125)

def root_guard() -> None:
    root_binding(quarantine_name)
    if not entry_absent(root.name):
        raise SystemExit(125)

def restore_untrusted_quarantine() -> None:
    if not quarantine_moved or quarantine_exact:
        return
    try:
        os.stat(quarantine_name, dir_fd=root_parent_fd, follow_symlinks=False)
    except OSError:
        return
    if not entry_absent(root.name):
        return
    try:
        module._rename_noreplace(
            quarantine_name,
            root_parent_fd,
            root.name,
            root_parent_fd,
        )
        os.fsync(root_parent_fd)
    except (OSError, module.LockBoundaryError):
        return

def quarantine_entry(
    directory_fd: int, public_name: str, identity: tuple[int, int]
) -> str:
    quarantine = f".{public_name}.entry-retire-{secrets.token_hex(16)}"
    if not path_absent(directory_fd, quarantine):
        raise SystemExit(125)
    module._rename_noreplace(
        public_name, directory_fd, quarantine, directory_fd
    )
    os.fsync(directory_fd)
    current = os.stat(
        quarantine, dir_fd=directory_fd, follow_symlinks=False
    )
    if (
        (current.st_dev, current.st_ino) != identity
        or current.st_uid != os.getuid()
    ):
        if path_absent(directory_fd, public_name):
            try:
                module._rename_noreplace(
                    quarantine, directory_fd, public_name, directory_fd
                )
                os.fsync(directory_fd)
            except (OSError, module.LockBoundaryError):
                pass
        raise SystemExit(125)
    if not path_absent(directory_fd, public_name):
        raise SystemExit(125)
    return quarantine

def retire_held_directory(directory_fd: int, directory_guard) -> None:
    directory_guard()
    for name in os.listdir(directory_fd):
        directory_guard()
        value = os.stat(name, dir_fd=directory_fd, follow_symlinks=False)
        identity = (value.st_dev, value.st_ino)
        if value.st_uid != os.getuid():
            raise SystemExit(125)
        if stat.S_ISDIR(value.st_mode) and not stat.S_ISLNK(value.st_mode):
            child_fd = os.open(name, flags, dir_fd=directory_fd)
            try:
                child_value = os.fstat(child_fd)
                if (
                    (child_value.st_dev, child_value.st_ino) != identity
                    or child_value.st_uid != os.getuid()
                ):
                    raise SystemExit(125)
                child_quarantine = quarantine_entry(
                    directory_fd, name, identity
                )

                def child_guard() -> None:
                    directory_guard()
                    current = os.stat(
                        child_quarantine,
                        dir_fd=directory_fd,
                        follow_symlinks=False,
                    )
                    held = os.fstat(child_fd)
                    if (
                        (held.st_dev, held.st_ino) != identity
                        or (current.st_dev, current.st_ino) != identity
                        or current.st_uid != os.getuid()
                        or not path_absent(directory_fd, name)
                    ):
                        raise SystemExit(125)

                child_guard()
                retire_held_directory(child_fd, child_guard)
                child_guard()
                os.rmdir(child_quarantine, dir_fd=directory_fd)
                os.fsync(directory_fd)
            finally:
                os.close(child_fd)
        elif stat.S_ISREG(value.st_mode) or stat.S_ISLNK(value.st_mode):
            entry_fd = -1
            try:
                if stat.S_ISREG(value.st_mode):
                    entry_fd = os.open(
                        name,
                        os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0),
                        dir_fd=directory_fd,
                    )
                    held = os.fstat(entry_fd)
                    if (
                        (held.st_dev, held.st_ino) != identity
                        or held.st_uid != os.getuid()
                    ):
                        raise SystemExit(125)
                entry_quarantine = quarantine_entry(
                    directory_fd, name, identity
                )
                directory_guard()
                current = os.stat(
                    entry_quarantine,
                    dir_fd=directory_fd,
                    follow_symlinks=False,
                )
                if (
                    (current.st_dev, current.st_ino) != identity
                    or current.st_uid != os.getuid()
                    or not path_absent(directory_fd, name)
                ):
                    raise SystemExit(125)
                if entry_fd >= 0:
                    held = os.fstat(entry_fd)
                    if (held.st_dev, held.st_ino) != identity:
                        raise SystemExit(125)
                os.unlink(entry_quarantine, dir_fd=directory_fd)
                os.fsync(directory_fd)
            finally:
                if entry_fd >= 0:
                    os.close(entry_fd)
        else:
            raise SystemExit(125)


try:
    root_binding(root.name)
    if not entry_absent(quarantine_name):
        raise SystemExit(125)
    module._rename_noreplace(
        root.name,
        root_parent_fd,
        quarantine_name,
        root_parent_fd,
    )
    quarantine_moved = True
    os.fsync(root_parent_fd)
    quarantine_value = os.stat(
        quarantine_name, dir_fd=root_parent_fd, follow_symlinks=False
    )
    quarantine_exact = (
        (quarantine_value.st_dev, quarantine_value.st_ino) == root_identity
    )
    if not quarantine_exact:
        restore_untrusted_quarantine()
        raise SystemExit(125)
    root_guard()
    retire_held_directory(root_fd, root_guard)
    root_guard()
    os.rmdir(quarantine_name, dir_fd=root_parent_fd)
    os.fsync(root_parent_fd)
except (OSError, module.LockBoundaryError):
    raise SystemExit(125)
finally:
    restore_untrusted_quarantine()
    os.close(root_fd)
    os.close(root_parent_fd)
PY

# A successful helper must not be trusted when its stdout is empty or starts
# with malformed data.  The shell parser must invoke the direct-child
# rollback helper, removing only the lock/token just created by this attempt.
fake_python_dir="$fixture_root/fake-python"
real_python="$(command -v python3)"
mkdir -p "$fake_python_dir"
cat >"$fake_python_dir/python3" <<'FAKE_PYTHON'
#!/bin/sh
set -eu
real_python="${TSURI_ATOMIC_MUTEX_REAL_PYTHON:?}"
helper_path="$1"
mode="$2"
if [ "$mode" = try-acquire ]; then
    actual="$($real_python "$@")"
    status=$?
    [ "$status" -eq 0 ] || { printf '%s\n' "$actual"; exit "$status"; }
    case "${TSURI_ATOMIC_MUTEX_FAKE_OUTPUT:?}" in
        empty) ;;
        leading) printf 'malformed-leading\n%s\n' "$actual" ;;
        *) exit 125 ;;
    esac
    exit 0
fi
exec "$real_python" "$@"
FAKE_PYTHON
chmod +x "$fake_python_dir/python3"
export TSURI_ATOMIC_MUTEX_REAL_PYTHON="$real_python"
old_path="$PATH"
export PATH="$fake_python_dir:$PATH"
for fake_output in empty leading; do
    malformed_root="$fixture_root/malformed-$fake_output"
    mkdir -p "$malformed_root"
    TITLE_EXTERIOR_EVIDENCE_LOCK_DIR="$malformed_root/tsuri_title_exterior_evidence_publish.lock"
    TITLE_EXTERIOR_EVIDENCE_LOCK_MUTEX_PATH="$TITLE_EXTERIOR_EVIDENCE_LOCK_DIR.mutex"
    TITLE_EXTERIOR_EVIDENCE_LOCK_TOKEN_FILE="$TITLE_EXTERIOR_EVIDENCE_LOCK_DIR.owner_token"
    TITLE_EXTERIOR_EVIDENCE_LOCK_ACQUIRED=0
    TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_PID=""
    TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_TOKEN=""
    TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_PID=""
    TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_TOKEN=""
    TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_INODE=""
    TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_TOKEN_INODE=""
    export TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_DIR
    export TSURI_ATOMIC_MUTEX_FAKE_OUTPUT="$fake_output"
    set +e
    bash -c 'source "$1"; acquire_title_exterior_evidence_lock' bash "$ROOT/tools/title_exterior_evidence_lock.sh"
    malformed_status=$?
    set -e
    [[ "$malformed_status" == "125" ]] || { echo "malformed helper output expected rc125: $fake_output" >&2; exit 1; }
    [[ ! -e "$TITLE_EXTERIOR_EVIDENCE_LOCK_DIR" && ! -e "$TITLE_EXTERIOR_EVIDENCE_LOCK_TOKEN_FILE" ]] || {
        echo "malformed helper output left lock/token residue: $fake_output" >&2
        exit 1
    }
done
export PATH="$old_path"
retire_default_fixture_artifacts || exit 125
authorize_harness_cleanup || exit 125
echo "title_exterior_atomic_mutex_contract: pass"
