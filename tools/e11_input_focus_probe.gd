extends Node

const Common = preload("res://tools/e11_probe_common.gd")
const InputFixture = preload("res://tools/e11_input_probe_fixture.gd")

const REQUIRED_KEYBOARD_ACTIONS: Array[StringName] = [
	&"ui_accept",
	&"ui_cancel",
	&"ui_left",
	&"ui_right",
	&"ui_up",
	&"ui_down",
	&"ui_focus_next",
	&"ui_focus_prev",
]
const REQUIRED_KEY_SIGNATURES := {
	&"ui_accept": [{"keycode": KEY_ENTER}, {"keycode": KEY_KP_ENTER}],
	&"ui_cancel": [{"keycode": KEY_ESCAPE}],
	&"ui_left": [{"keycode": KEY_LEFT}],
	&"ui_right": [{"keycode": KEY_RIGHT}],
	&"ui_up": [{"keycode": KEY_UP}],
	&"ui_down": [{"keycode": KEY_DOWN}],
	&"ui_focus_next": [{"keycode": KEY_TAB}],
	&"ui_focus_prev": [{"keycode": KEY_TAB, "shift": true}],
}
const FORBIDDEN_KEY_SIGNATURES := {
	# FIGHT中のSpace押下/離上はreeling専用。global acceptへ戻すと同時発火する。
	&"ui_accept": [{"keycode": KEY_SPACE, "any_modifiers": true}],
}
const SEMANTIC_KEYBOARD_OWNER_META := &"semantic_keyboard_owner_path"
const SCREEN_REGISTRY := [
	{"id": "title", "state": "default", "script": "res://src/ui/title_screen.gd", "payload": {}, "cancel": {"kind": "none"}},
	{"id": "harbor", "state": "default", "script": "res://src/ui/harbor_screen.gd", "payload": {}, "cancel": {"kind": "none"}},
	{"id": "fishing_spots", "state": "default", "script": "res://src/ui/fishing_spot_select_screen.gd", "payload": {}, "cancel": {"kind": "navigation"}},
	{"id": "fishing", "state": "ready", "script": "res://src/ui/fishing_screen.gd", "payload": {"spot_id": "harbor_pier"}, "cancel": {"kind": "navigation"}},
	{"id": "cooking", "state": "recipe_select", "script": "res://src/ui/cooking_screen.gd", "payload": {}, "cancel": {"kind": "navigation"}},
	{"id": "market", "state": "default", "script": "res://src/ui/market_screen.gd", "payload": {}, "cancel": {"kind": "navigation"}},
	{"id": "shop", "state": "default", "script": "res://src/ui/shop_screen.gd", "payload": {}, "cancel": {"kind": "navigation"}},
	{"id": "shipyard", "state": "default", "script": "res://src/ui/shipyard_screen.gd", "payload": {}, "cancel": {"kind": "navigation"}},
	{"id": "status", "state": "default", "script": "res://src/ui/status_screen.gd", "payload": {}, "cancel": {"kind": "navigation"}},
	{"id": "fish_book", "state": "default", "script": "res://src/ui/fish_book_screen.gd", "payload": {}, "cancel": {"kind": "navigation"}},
	{"id": "quest_board", "state": "default", "script": "res://src/ui/quest_board_screen.gd", "payload": {}, "cancel": {"kind": "navigation"}},
	{"id": "shark_pen", "state": "default", "script": "res://src/ui/shark_pen_screen.gd", "payload": {}, "cancel": {"kind": "navigation"}},
	{"id": "settings", "state": "default", "script": "res://src/ui/settings_screen.gd", "payload": {}, "cancel": {"kind": "navigation"}},
]

var _findings: Array[Dictionary] = []
var _harness_errors: Array[Dictionary] = []
var _screens: Array[Dictionary] = []
var _registry: Array = []
var _input_actions: Array[Dictionary] = []
var _event_harness_errors := {}


func _ready() -> void:
	_registry = SCREEN_REGISTRY.duplicate(true)
	var self_test := OS.get_cmdline_user_args().has("--self-test")
	if self_test:
		await _run_self_test()
		if OS.get_cmdline_user_args().has("--self-test-finding"):
			_findings.append(Common.finding("FIXTURE_PRODUCT_FINDING", "P1", "fixture", "終了コード1の自己検証用"))
		if OS.get_cmdline_user_args().has("--self-test-harness-error"):
			_harness_errors.append(Common.finding("HARNESS_INJECTED", "harness_error", "fixture", "終了コード2の自己検証用"))
	else:
		await _scan_project()
	var report := {
		"schema_version": Common.SCHEMA_VERSION,
		"probe": "e11_input_focus",
		"mode": "self_test" if self_test else ("strict" if Common.strict_requested() else "baseline"),
		"strict_requested": Common.strict_requested(),
		"harness_status": "ok" if _harness_errors.is_empty() else "error",
		"product_status": "pass" if _findings.is_empty() else "findings",
		"registry_count": _registry.size(),
		"input_event_type": "InputEventKey",
		"input_actions": _input_actions,
		"screens": _screens,
		"findings": _findings,
		"harness_errors": _harness_errors,
	}
	if not Common.write_report(report, "/tmp/e11_input_focus_probe.json"):
		get_tree().quit(2)
	elif not _harness_errors.is_empty():
		get_tree().quit(2)
	elif Common.strict_requested() and not _findings.is_empty():
		get_tree().quit(1)
	else:
		get_tree().quit(0)


func _scan_project() -> void:
	var theme_factory := load("res://src/ui/ui_theme.gd")
	if theme_factory == null or not theme_factory.has_method("build_theme"):
		_harness_errors.append(Common.finding("HARNESS_THEME_LOAD", "harness_error", "project", "共通themeを読み込めません"))
		return
	get_tree().root.theme = theme_factory.call("build_theme") as Theme
	_audit_registry_inventory()
	_audit_main_routes()
	_audit_input_actions()
	for entry in _registry:
		var script := load(String(entry["script"])) as Script
		if script == null:
			_harness_errors.append(Common.finding("HARNESS_SCREEN_LOAD", "harness_error", String(entry["id"]), "画面scriptを読み込めません"))
			continue
		var screen := script.new() as Control
		if screen == null:
			_harness_errors.append(Common.finding("HARNESS_SCREEN_CREATE", "harness_error", String(entry["id"]), "画面を生成できません"))
			continue
		if screen.has_method("configure"):
			screen.call("configure", (entry["payload"] as Dictionary).duplicate(true))
		add_child(screen)
		await get_tree().process_frame
		await get_tree().process_frame
		await _apply_setup(screen, entry.get("setup", []))
		await _scan_screen(entry, screen)
		remove_child(screen)
		screen.queue_free()
		await get_tree().process_frame


func _audit_registry_inventory() -> void:
	var discovered_paths: Array[String] = []
	for file_name in DirAccess.get_files_at("res://src/ui"):
		if file_name.ends_with("_screen.gd"):
			discovered_paths.append("res://src/ui/%s" % file_name)
	discovered_paths.sort()
	_harness_errors.append_array(_registry_inventory_findings(_registry, discovered_paths))


func _registry_inventory_findings(registry: Array, discovered_paths: Array[String]) -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	var registry_ids := {}
	var registry_paths := {}
	for entry_value in registry:
		var entry := entry_value as Dictionary
		var screen_id := String(entry.get("id", ""))
		var script_path := String(entry.get("script", ""))
		if screen_id.is_empty() or script_path.is_empty():
			result.append(Common.finding("HARNESS_REGISTRY_ENTRY", "harness_error", "registry", "registry entryのid/scriptが空です", {"entry": entry}))
			continue
		if registry_ids.has(screen_id):
			result.append(Common.finding("HARNESS_REGISTRY_DUPLICATE_ID", "harness_error", screen_id, "registryの画面IDが重複しています"))
		registry_ids[screen_id] = true
		if registry_paths.has(script_path):
			result.append(Common.finding("HARNESS_REGISTRY_DUPLICATE_SCRIPT", "harness_error", script_path, "registryの画面scriptが重複しています"))
		registry_paths[script_path] = true
	var discovered_set := {}
	for path in discovered_paths:
		discovered_set[path] = true
		if not registry_paths.has(path):
			result.append(Common.finding("HARNESS_SCREEN_UNREGISTERED", "harness_error", path, "製品画面scriptがregistryにありません"))
	for path in registry_paths:
		if not discovered_set.has(path):
			result.append(Common.finding("HARNESS_SCREEN_MISSING", "harness_error", String(path), "registryの画面scriptが製品ツリーにありません"))
	return result


func _audit_input_actions() -> void:
	var action_events := {}
	var explicit_actions := {}
	for action in REQUIRED_KEYBOARD_ACTIONS:
		var events: Array[InputEvent] = InputMap.action_get_events(action) if InputMap.has_action(action) else []
		if InputMap.has_action(action):
			action_events[action] = events
		explicit_actions[action] = ProjectSettings.has_setting("input/%s" % action)
		var keyboard_events: Array[String] = []
		var keyboard_signatures: Array[Dictionary] = []
		var non_keyboard_events: Array[String] = []
		for event in events:
			if event is InputEventKey:
				var key_event := event as InputEventKey
				keyboard_events.append(key_event.as_text())
				keyboard_signatures.append(_key_event_signature(key_event))
			else:
				non_keyboard_events.append(event.get_class())
		_input_actions.append({
			"action": String(action),
			"explicit": bool(explicit_actions[action]),
			"keyboard_events": keyboard_events,
			"keyboard_signatures": keyboard_signatures,
			"non_keyboard_events": non_keyboard_events,
		})
	_findings.append_array(_input_action_contract_findings(action_events, explicit_actions))


func _input_action_contract_findings(action_events: Dictionary, explicit_actions: Dictionary) -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	for action in REQUIRED_KEYBOARD_ACTIONS:
		if not action_events.has(action):
			result.append(Common.finding("INPUT_ACTION_MISSING", "P1", String(action), "必須input actionがありません"))
			continue
		if not bool(explicit_actions.get(action, false)):
			result.append(Common.finding("INPUT_ACTION_NOT_EXPLICIT", "P1", String(action), "project.godotにinput actionが明示されていません"))
		var keyboard_count := 0
		var non_keyboard_classes: Array[String] = []
		for event in action_events[action]:
			if event is InputEventKey:
				keyboard_count += 1
			else:
				non_keyboard_classes.append(event.get_class())
		if keyboard_count == 0:
			result.append(Common.finding("INPUT_ACTION_NO_KEYBOARD", "P1", String(action), "必須input actionにkeyboard割当がありません"))
		if not non_keyboard_classes.is_empty():
			result.append(Common.finding("INPUT_ACTION_NON_KEYBOARD", "P1", String(action), "keyboard以外の割当があります", {"classes": non_keyboard_classes}))
		for required_signature in REQUIRED_KEY_SIGNATURES.get(action, []):
			if not _events_have_key_signature(action_events[action], required_signature):
				result.append(Common.finding("INPUT_ACTION_KEY_MISSING", "P1", String(action), "必須key signatureがありません", {"signature": required_signature}))
		for forbidden_signature in FORBIDDEN_KEY_SIGNATURES.get(action, []):
			if _events_have_key_signature(action_events[action], forbidden_signature):
				result.append(Common.finding("INPUT_ACTION_KEY_FORBIDDEN", "P1", String(action), "画面固有操作と競合するkey signatureがあります", {"signature": forbidden_signature}))
	return result


func _events_have_key_signature(events: Array, signature: Dictionary) -> bool:
	for event in events:
		if event is InputEventKey and _key_event_matches_signature(event as InputEventKey, signature):
			return true
	return false


func _key_event_matches_signature(event: InputEventKey, signature: Dictionary) -> bool:
	if event.keycode != int(signature.get("keycode", KEY_NONE)):
		return false
	if bool(signature.get("any_modifiers", false)):
		return true
	return (
		event.alt_pressed == bool(signature.get("alt", false))
		and event.shift_pressed == bool(signature.get("shift", false))
		and event.ctrl_pressed == bool(signature.get("ctrl", false))
		and event.meta_pressed == bool(signature.get("meta", false))
	)


func _key_event_signature(event: InputEventKey) -> Dictionary:
	return {
		"keycode": int(event.keycode),
		"physical_keycode": int(event.physical_keycode),
		"alt": event.alt_pressed,
		"shift": event.shift_pressed,
		"ctrl": event.ctrl_pressed,
		"meta": event.meta_pressed,
	}


func _key_event_from_signature(signature: Dictionary) -> InputEventKey:
	var event := InputEventKey.new()
	event.keycode = int(signature.get("keycode", KEY_NONE)) as Key
	event.alt_pressed = bool(signature.get("alt", false))
	event.shift_pressed = bool(signature.get("shift", false))
	event.ctrl_pressed = bool(signature.get("ctrl", false))
	event.meta_pressed = bool(signature.get("meta", false))
	return event


func _audit_main_routes() -> void:
	var source := FileAccess.get_file_as_string("res://src/main.gd")
	_harness_errors.append_array(_main_route_findings(source, _registry))


func _main_route_findings(source: String, registry: Array) -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	var preload_regex := RegEx.new()
	preload_regex.compile("const\\s+([A-Za-z0-9_]+)\\s*=\\s*preload\\(\"(res://src/ui/[a-z0-9_]+_screen\\.gd)\"\\)")
	var symbol_to_path := {}
	var path_to_symbol := {}
	for matched in preload_regex.search_all(source):
		var symbol := matched.get_string(1)
		var path := matched.get_string(2)
		symbol_to_path[symbol] = path
		path_to_symbol[path] = symbol
	var branch_regex := RegEx.new()
	branch_regex.compile("(?m)^\\s*\"([^\"]+)\":\\s*\\n\\s*screen_script\\s*=\\s*([A-Za-z0-9_]+)")
	var id_to_symbol := {}
	for matched in branch_regex.search_all(source):
		id_to_symbol[matched.get_string(1)] = matched.get_string(2)
	var registry_ids := {}
	var registry_paths := {}
	for entry_value in registry:
		var entry := entry_value as Dictionary
		var screen_id := String(entry["id"])
		var script_path := String(entry["script"])
		registry_ids[screen_id] = true
		registry_paths[script_path] = true
		if not path_to_symbol.has(script_path):
			result.append(Common.finding("HARNESS_MAIN_PRELOAD_MISSING", "harness_error", screen_id, "registry画面のmain preloadがありません", {"script": script_path}))
			continue
		if not id_to_symbol.has(screen_id):
			result.append(Common.finding("HARNESS_MAIN_MATCH_MISSING", "harness_error", screen_id, "registry画面のmain screen_id分岐がありません", {"script": script_path}))
			continue
		if id_to_symbol[screen_id] != path_to_symbol[script_path]:
			result.append(Common.finding("HARNESS_MAIN_ROUTE_MISMATCH", "harness_error", screen_id, "main分岐がregistryと異なるscreen scriptを解決します", {"expected": path_to_symbol[script_path], "actual": id_to_symbol[screen_id]}))
	for screen_id in id_to_symbol:
		var symbol := String(id_to_symbol[screen_id])
		if symbol_to_path.has(symbol) and not registry_ids.has(screen_id):
			result.append(Common.finding("HARNESS_MAIN_ROUTE_UNREGISTERED", "harness_error", String(screen_id), "main screen_id分岐がregistryにありません", {"script": symbol_to_path[symbol]}))
	for script_path in path_to_symbol:
		if not registry_paths.has(script_path):
			result.append(Common.finding("HARNESS_MAIN_PRELOAD_UNREGISTERED", "harness_error", String(script_path), "main screen preloadがregistryにありません"))
	return result


func _apply_setup(screen: Control, steps: Array) -> void:
	for step_value in steps:
		var step := step_value as Dictionary
		match String(step.get("kind", "")):
			"call":
				var method := StringName(step.get("method", ""))
				if not screen.has_method(method):
					_harness_errors.append(Common.finding("HARNESS_SETUP_METHOD", "harness_error", str(screen.name), "状態setup methodがありません", {"method": str(method)}))
					return
				screen.callv(method, step.get("args", []))
			"input":
				await _send_action(String(step.get("action", "")))
			_:
				_harness_errors.append(Common.finding("HARNESS_SETUP_KIND", "harness_error", str(screen.name), "未知の状態setupです", {"step": step}))
				return
		await get_tree().process_frame


func _scan_screen(entry: Dictionary, screen: Control) -> void:
	var screen_id := String(entry["id"])
	var state_id := String(entry["state"])
	var focusables: Array[Control] = []
	_collect_focusables(screen, focusables)
	var click_only_findings: Array[Dictionary] = []
	var click_only_contract_errors: Array[Dictionary] = []
	var click_only_elements := _audit_click_only_buttons(
		screen_id,
		screen,
		click_only_findings,
		click_only_contract_errors
	)
	var owner := get_viewport().gui_get_focus_owner()
	var disabled_count := 0
	var disabled_reached_count := 0
	var missing_style_count := 0
	var elements: Array[Dictionary] = []
	var enabled_paths := {}
	for control in focusables:
		var disabled := control is BaseButton and (control as BaseButton).disabled
		if disabled:
			disabled_count += 1
		else:
			enabled_paths[str(screen.get_path_to(control))] = true
		var neighbors := _neighbor_map(control)
		var visual := Common.focus_visual_observation(control)
		var visual_contract := String(entry.get("focus_visual_contract", "stylebox"))
		var visual_ok: bool = visual.get("status", "unknown") == "distinct" or visual_contract == "custom_draw"
		if not visual_ok:
			missing_style_count += 1
		elements.append({
			"path": str(screen.get_path_to(control)),
			"class": control.get_class(),
			"disabled": disabled,
			"visible": control.is_visible_in_tree(),
			"neighbors": neighbors,
			"focus_visual": visual,
			"visible_focus_style": visual_ok,
		})
	var graph := {}
	for control in focusables:
		if not is_instance_valid(control) or (control is BaseButton and (control as BaseButton).disabled):
			continue
		var source_path := str(screen.get_path_to(control))
		graph[source_path] = {}
		for action in ["ui_left", "ui_right", "ui_up", "ui_down", "ui_focus_next", "ui_focus_prev"]:
			control.grab_focus()
			await _send_action(action)
			var reached := get_viewport().gui_get_focus_owner()
			var reached_path := ""
			if reached != null and screen.is_ancestor_of(reached):
				reached_path = str(screen.get_path_to(reached))
				if reached is BaseButton and (reached as BaseButton).disabled:
					disabled_reached_count += 1
			graph[source_path][action] = reached_path
	var initial_path := str(screen.get_path_to(owner)) if owner != null and screen.is_ancestor_of(owner) else ""
	var reachable := _reachable_paths(initial_path, graph)
	var isolated: Array[String] = []
	for path in enabled_paths:
		if not reachable.has(path):
			isolated.append(path)
	var cycle_count := _cycle_count(graph, reachable)
	var accept_observed_count := 0
	var accept_unobserved_paths: Array[String] = []
	var cancel_observed := false
	var navigation_count := [0]
	if screen.has_signal("navigate_requested"):
		screen.navigate_requested.connect(func(_id: String, _payload: Dictionary) -> void: navigation_count[0] += 1)
	for focus_index in range(focusables.size()):
		var control := focusables[focus_index]
		if not is_instance_valid(control) or not (control is BaseButton) or (control as BaseButton).disabled:
			continue
		var path := str(screen.get_path_to(control))
		if reachable.has(path):
			# 決定でモーダルや画面状態が変わっても、後続Buttonの観測へ影響させない。
			# 各Buttonを同じ初期状態のfresh instanceで検証する。
			if await _observe_accept_on_fresh_screen(entry, focus_index, path):
				accept_observed_count += 1
			else:
				accept_unobserved_paths.append(path)
	var cancel_contract := entry.get("cancel", {"kind": "unknown"}) as Dictionary
	var cancel_kind := String(cancel_contract.get("kind", "unknown"))
	var before_cancel_navigation: int = navigation_count[0]
	await _send_action("ui_cancel")
	var cancel_observed_count := 0
	match cancel_kind:
		"navigation":
			cancel_observed_count = navigation_count[0] - before_cancel_navigation
			cancel_observed = cancel_observed_count == 1
		"property":
			cancel_observed = _cancel_property_matches(screen, cancel_contract)
			cancel_observed_count = 1 if cancel_observed else 0
		"none":
			cancel_observed = true
		_: cancel_observed = false
	_screens.append({
		"id": screen_id,
		"state": state_id,
		"initial_focus": initial_path,
		"focusable_count": focusables.size(),
		"click_only_count": click_only_elements.size(),
		"click_only_elements": click_only_elements,
		"reachable_count": reachable.size(),
		"isolated_paths": isolated,
		"cycle_count": cycle_count,
		"focus_graph": graph,
		"disabled_count": disabled_count,
		"disabled_reached_count": disabled_reached_count,
		"missing_visible_focus_style_count": missing_style_count,
		"accept_observed_count": accept_observed_count,
		"accept_unobserved_paths": accept_unobserved_paths,
		"cancel_observed": cancel_observed,
		"cancel_observed_count": cancel_observed_count,
		"cancel_contract": cancel_kind,
		"elements": elements,
	})
	_findings.append_array(click_only_findings)
	_harness_errors.append_array(click_only_contract_errors)
	_findings.append_array(_classification_findings(screen_id, focusables.size(), initial_path, disabled_reached_count, isolated, missing_style_count, cancel_observed, cancel_observed_count, cancel_kind, accept_unobserved_paths))


func _observe_accept_on_fresh_screen(entry: Dictionary, focus_index: int, path: String) -> bool:
	var screen_id := String(entry["id"])
	var script := load(String(entry["script"])) as Script
	if script == null:
		_harness_errors.append(Common.finding("HARNESS_ACCEPT_SCREEN_LOAD", "harness_error", screen_id, "決定入力用のfresh画面を読み込めません", {"path": path}))
		return false
	var screen := script.new() as Control
	if screen == null:
		_harness_errors.append(Common.finding("HARNESS_ACCEPT_SCREEN_CREATE", "harness_error", screen_id, "決定入力用のfresh画面を生成できません", {"path": path}))
		return false
	if screen.has_method("configure"):
		screen.call("configure", (entry["payload"] as Dictionary).duplicate(true))
	add_child(screen)
	await get_tree().process_frame
	await get_tree().process_frame
	await _apply_setup(screen, entry.get("setup", []))
	var fresh_focusables: Array[Control] = []
	_collect_focusables(screen, fresh_focusables)
	var control: Control = fresh_focusables[focus_index] if focus_index < fresh_focusables.size() else null
	if control == null or not (control is BaseButton) or (control as BaseButton).disabled:
		_harness_errors.append(Common.finding("HARNESS_ACCEPT_TARGET", "harness_error", screen_id, "fresh画面で決定入力対象を再現できません", {"path": path, "focus_index": focus_index}))
		await _discard_probe_screen(screen)
		return false
	var pressed_count := [0]
	(control as BaseButton).pressed.connect(func() -> void: pressed_count[0] += 1)
	control.grab_focus()
	await _send_action("ui_accept")
	var observed: bool = pressed_count[0] > 0
	await _discard_probe_screen(screen)
	return observed


func _discard_probe_screen(screen: Control) -> void:
	var focus_owner := get_viewport().gui_get_focus_owner()
	if focus_owner != null and screen.is_ancestor_of(focus_owner):
		focus_owner.release_focus()
	remove_child(screen)
	screen.queue_free()
	await get_tree().process_frame


func _classification_findings(screen_id: String, focusable_count: int, initial_path: String, disabled_reached_count: int, isolated: Array, missing_style_count: int, cancel_observed: bool, cancel_observed_count: int, cancel_kind: String, accept_unobserved_paths: Array) -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	if focusable_count == 0:
		result.append(Common.finding("INPUT_NO_FOCUSABLE", "P1", screen_id, "フォーカス可能要素がありません"))
	if initial_path.is_empty():
		result.append(Common.finding("INPUT_NO_INITIAL_FOCUS", "P1", screen_id, "初期focusを観測できません"))
	if disabled_reached_count > 0:
		result.append(Common.finding("INPUT_DISABLED_REACHED", "P1", screen_id, "方向操作でdisabled要素へ到達しました", {"count": disabled_reached_count}))
	if not isolated.is_empty():
		result.append(Common.finding("INPUT_FOCUS_ISOLATED", "P1", screen_id, "初期focusから到達できない要素があります", {"count": isolated.size(), "paths": isolated}))
	if missing_style_count > 0:
		result.append(Common.finding("INPUT_FOCUS_STYLE_MISSING", "P1", screen_id, "可視focus styleを確認できない要素があります", {"count": missing_style_count}))
	if not cancel_observed:
		result.append(Common.finding("INPUT_CANCEL_UNOBSERVED", "P2", screen_id, "戻る入力が状態契約を満たしません", {"contract": cancel_kind}))
	if cancel_kind == "navigation" and cancel_observed_count > 1:
		result.append(Common.finding("INPUT_CANCEL_DUPLICATED", "P1", screen_id, "戻る入力が一度に複数回処理されました", {"count": cancel_observed_count}))
	if not accept_unobserved_paths.is_empty():
		result.append(Common.finding("INPUT_ACCEPT_UNOBSERVED", "P2", screen_id, "決定入力によるpressedを観測できない到達Buttonがあります", {"count": accept_unobserved_paths.size(), "paths": accept_unobserved_paths}))
	return result


func _send_action(action: String) -> void:
	var template := _keyboard_event_for_action(StringName(action))
	if template == null:
		return
	var pressed := template.duplicate() as InputEventKey
	pressed.pressed = true
	pressed.echo = false
	get_viewport().push_input(pressed)
	await get_tree().process_frame
	var released := template.duplicate() as InputEventKey
	released.pressed = false
	released.echo = false
	get_viewport().push_input(released)
	await get_tree().process_frame


func _keyboard_event_for_action(action: StringName) -> InputEventKey:
	if InputMap.has_action(action):
		for event in InputMap.action_get_events(action):
			if event is InputEventKey:
				return event as InputEventKey
	if not _event_harness_errors.has(action):
		_event_harness_errors[action] = true
		_harness_errors.append(Common.finding("HARNESS_KEY_EVENT_MISSING", "harness_error", String(action), "実keyboard eventを注入できません"))
	return null


func _reachable_paths(initial: String, graph: Dictionary) -> Dictionary:
	var reached := {}
	if initial.is_empty() or not graph.has(initial):
		return reached
	var queue: Array[String] = [initial]
	while not queue.is_empty():
		var current: String = queue.pop_front()
		if reached.has(current):
			continue
		reached[current] = true
		for destination in (graph.get(current, {}) as Dictionary).values():
			var path := String(destination)
			if not path.is_empty() and graph.has(path) and not reached.has(path):
				queue.append(path)
	return reached


func _cycle_count(graph: Dictionary, reachable: Dictionary) -> int:
	var colors := {}
	var count := [0]
	for source in reachable:
		if int(colors.get(source, 0)) == 0:
			_count_cycle_back_edges(String(source), graph, reachable, colors, count)
	return count[0]


func _count_cycle_back_edges(source: String, graph: Dictionary, reachable: Dictionary, colors: Dictionary, count: Array) -> void:
	colors[source] = 1
	for destination in (graph.get(source, {}) as Dictionary).values():
		var target := String(destination)
		if target.is_empty() or not reachable.has(target):
			continue
		var color := int(colors.get(target, 0))
		if color == 1:
			count[0] = int(count[0]) + 1
		elif color == 0:
			_count_cycle_back_edges(target, graph, reachable, colors, count)
	colors[source] = 2


func _cancel_property_matches(screen: Control, contract: Dictionary) -> bool:
	var node := screen.get_node_or_null(NodePath(String(contract.get("path", ""))))
	var property := StringName(contract.get("property", ""))
	if node == null or property.is_empty():
		_harness_errors.append(Common.finding("HARNESS_CANCEL_CONTRACT", "harness_error", str(screen.name), "cancel property契約が不正です", {"contract": contract}))
		return false
	return node.get(property) == contract.get("expected")


func _collect_focusables(node: Node, result: Array[Control]) -> void:
	if node is Control:
		var control := node as Control
		if control.focus_mode == Control.FOCUS_ALL and control.is_visible_in_tree():
			result.append(control)
	for child in node.get_children():
		_collect_focusables(child, result)


func _audit_click_only_buttons(
	screen_id: String,
	screen: Control,
	product_findings: Array[Dictionary],
	contract_errors: Array[Dictionary]
) -> Array[Dictionary]:
	var buttons: Array[BaseButton] = []
	_collect_click_only_buttons(screen, buttons)
	var elements: Array[Dictionary] = []
	for button in buttons:
		var path := str(screen.get_path_to(button))
		var target := "%s:%s" % [screen_id, path]
		var element := {
			"path": path,
			"class": button.get_class(),
			"focus_mode": button.focus_mode,
			"owner_path": "",
			"owner_resolved_path": "",
			"owner_focus_mode": Control.FOCUS_NONE,
			"status": "unowned",
		}
		if not button.has_meta(SEMANTIC_KEYBOARD_OWNER_META):
			product_findings.append(Common.finding(
				"INPUT_CLICK_ONLY_KEYBOARD_OWNER_MISSING",
				"P2",
				target,
				"mouse操作可能でfocus対象外のButtonにsemantic keyboard ownerがありません"
			))
			elements.append(element)
			continue
		var owner_value: Variant = button.get_meta(SEMANTIC_KEYBOARD_OWNER_META)
		if typeof(owner_value) != TYPE_NODE_PATH:
			element["status"] = "contract_error"
			contract_errors.append(Common.finding(
				"HARNESS_CLICK_ONLY_KEYBOARD_OWNER_CONTRACT",
				"harness_error",
				target,
				"semantic keyboard owner metadataが相対NodePathではありません",
				{"actual_type": type_string(typeof(owner_value))}
			))
			elements.append(element)
			continue
		var owner_path: NodePath = owner_value
		element["owner_path"] = str(owner_path)
		if owner_path.is_empty() or owner_path.is_absolute():
			element["status"] = "contract_error"
			contract_errors.append(Common.finding(
				"HARNESS_CLICK_ONLY_KEYBOARD_OWNER_CONTRACT",
				"harness_error",
				target,
				"semantic keyboard owner metadataは空でない相対NodePathである必要があります",
				{"owner_path": str(owner_path)}
			))
			elements.append(element)
			continue
		var owner_node := button.get_node_or_null(owner_path)
		var invalid_reasons: Array[String] = []
		if owner_node == null:
			invalid_reasons.append("unresolved")
		elif not (owner_node is Control):
			invalid_reasons.append("not_control")
		else:
			var owner_control := owner_node as Control
			element["owner_focus_mode"] = owner_control.focus_mode
			if not screen.is_ancestor_of(owner_control):
				invalid_reasons.append("outside_screen")
			else:
				element["owner_resolved_path"] = str(screen.get_path_to(owner_control))
			if not owner_control.is_visible_in_tree():
				invalid_reasons.append("not_visible")
			if owner_control is BaseButton and (owner_control as BaseButton).disabled:
				invalid_reasons.append("disabled")
			if owner_control.focus_mode != Control.FOCUS_ALL:
				invalid_reasons.append("not_keyboard_focusable")
		if invalid_reasons.is_empty():
			element["status"] = "pass"
		else:
			element["status"] = "invalid_owner"
			product_findings.append(Common.finding(
				"INPUT_CLICK_ONLY_KEYBOARD_OWNER_INVALID",
				"P2",
				target,
				"semantic keyboard ownerが同一画面内の可視・有効・FOCUS_ALL controlではありません",
				{"owner_path": str(owner_path), "reasons": invalid_reasons}
			))
		elements.append(element)
	return elements


func _collect_click_only_buttons(node: Node, result: Array[BaseButton]) -> void:
	if node is BaseButton:
		var button := node as BaseButton
		if (
			button.is_visible_in_tree()
			and not button.disabled
			and button.mouse_filter != Control.MOUSE_FILTER_IGNORE
			and button.focus_mode != Control.FOCUS_ALL
		):
			result.append(button)
	for child in node.get_children():
		_collect_click_only_buttons(child, result)


func _neighbor_map(control: Control) -> Dictionary:
	return {
		"left": not control.focus_neighbor_left.is_empty(),
		"right": not control.focus_neighbor_right.is_empty(),
		"up": not control.focus_neighbor_top.is_empty(),
		"down": not control.focus_neighbor_bottom.is_empty(),
		"next": not control.focus_next.is_empty(),
		"previous": not control.focus_previous.is_empty(),
	}


func _run_self_test() -> void:
	var good := Button.new()
	good.add_theme_stylebox_override("normal", StyleBoxFlat.new())
	good.add_theme_stylebox_override("focus", StyleBoxLine.new())
	var bad := Button.new()
	var bad_normal := StyleBoxFlat.new()
	bad_normal.bg_color = Color.BLACK
	var bad_hover := StyleBoxFlat.new()
	bad_hover.bg_color = Color.DIM_GRAY
	var bad_focus := StyleBoxFlat.new()
	bad_focus.bg_color = Color.DIM_GRAY
	bad.add_theme_stylebox_override("normal", bad_normal)
	bad.add_theme_stylebox_override("hover", bad_hover)
	bad.add_theme_stylebox_override("focus", bad_focus)
	bad.add_theme_color_override("font_color", Color.GRAY)
	bad.add_theme_color_override("font_hover_color", Color.WHITE)
	bad.add_theme_color_override("font_focus_color", Color.WHITE)
	bad.add_theme_color_override("icon_normal_color", Color.GRAY)
	bad.add_theme_color_override("icon_hover_color", Color.WHITE)
	bad.add_theme_color_override("icon_focus_color", Color.WHITE)
	if _fixture_is_abnormal(good):
		_harness_errors.append(Common.finding("HARNESS_FIXTURE_GOOD", "harness_error", "fixture", "正常focus styleを異常分類しました"))
	if not _fixture_is_abnormal(bad):
		_harness_errors.append(Common.finding("HARNESS_FIXTURE_BAD", "harness_error", "fixture", "異常focus styleを正常分類しました"))
	var click_fixture := Control.new()
	click_fixture.name = "ClickOnlyFixture"
	add_child(click_fixture)
	var valid_owner := Button.new()
	valid_owner.name = "ValidOwner"
	valid_owner.focus_mode = Control.FOCUS_ALL
	click_fixture.add_child(valid_owner)
	var nonfocus_owner := Control.new()
	nonfocus_owner.name = "NonfocusOwner"
	nonfocus_owner.focus_mode = Control.FOCUS_NONE
	click_fixture.add_child(nonfocus_owner)
	var click_owner := Control.new()
	click_owner.name = "ClickOwner"
	click_owner.focus_mode = Control.FOCUS_CLICK
	click_fixture.add_child(click_owner)
	var unowned_proxy := Button.new()
	unowned_proxy.name = "UnownedProxy"
	unowned_proxy.focus_mode = Control.FOCUS_NONE
	click_fixture.add_child(unowned_proxy)
	var valid_proxy := Button.new()
	valid_proxy.name = "ValidProxy"
	valid_proxy.focus_mode = Control.FOCUS_NONE
	valid_proxy.set_meta(SEMANTIC_KEYBOARD_OWNER_META, NodePath("../ValidOwner"))
	click_fixture.add_child(valid_proxy)
	var missing_owner_proxy := Button.new()
	missing_owner_proxy.name = "MissingOwnerProxy"
	missing_owner_proxy.focus_mode = Control.FOCUS_NONE
	missing_owner_proxy.set_meta(SEMANTIC_KEYBOARD_OWNER_META, NodePath("../MissingOwner"))
	click_fixture.add_child(missing_owner_proxy)
	var nonfocus_owner_proxy := Button.new()
	nonfocus_owner_proxy.name = "NonfocusOwnerProxy"
	nonfocus_owner_proxy.focus_mode = Control.FOCUS_NONE
	nonfocus_owner_proxy.set_meta(SEMANTIC_KEYBOARD_OWNER_META, NodePath("../NonfocusOwner"))
	click_fixture.add_child(nonfocus_owner_proxy)
	var click_owner_proxy := Button.new()
	click_owner_proxy.name = "ClickOwnerProxy"
	click_owner_proxy.focus_mode = Control.FOCUS_NONE
	click_owner_proxy.set_meta(SEMANTIC_KEYBOARD_OWNER_META, NodePath("../ClickOwner"))
	click_fixture.add_child(click_owner_proxy)
	var click_focus_proxy := Button.new()
	click_focus_proxy.name = "ClickFocusProxy"
	click_focus_proxy.focus_mode = Control.FOCUS_CLICK
	click_fixture.add_child(click_focus_proxy)
	var click_findings: Array[Dictionary] = []
	var click_contract_errors: Array[Dictionary] = []
	var click_fixture_focusables: Array[Control] = []
	_collect_focusables(click_fixture, click_fixture_focusables)
	var click_elements := _audit_click_only_buttons(
		"fixture_click",
		click_fixture,
		click_findings,
		click_contract_errors
	)
	var click_statuses := {}
	for element in click_elements:
		click_statuses[String(element["path"])] = String(element["status"])
	var click_findings_by_target := {}
	for finding in click_findings:
		click_findings_by_target[String(finding["target"])] = finding
	if click_fixture_focusables.size() != 1 or click_fixture_focusables[0] != valid_owner or click_fixture_focusables.has(click_focus_proxy):
		_harness_errors.append(Common.finding("HARNESS_FOCUS_CLICK_EXCLUDED", "harness_error", "fixture", "FOCUS_CLICK controlをkeyboard focusable母集合から除外できません", {"actual_count": click_fixture_focusables.size()}))
	if not click_contract_errors.is_empty():
		_harness_errors.append(Common.finding("HARNESS_CLICK_ONLY_CONTRACT_FIXTURE", "harness_error", "fixture", "有効なclick-only fixtureでcontract errorが発生しました", {"errors": click_contract_errors}))
	var unowned_finding := click_findings_by_target.get("fixture_click:UnownedProxy", {}) as Dictionary
	if String(unowned_finding.get("code", "")) != "INPUT_CLICK_ONLY_KEYBOARD_OWNER_MISSING":
		_harness_errors.append(Common.finding("HARNESS_CLICK_ONLY_UNOWNED", "harness_error", "fixture", "owner未指定のclick-only Buttonをfindingに分類できません"))
	if click_statuses.get("ValidProxy", "") != "pass" or click_findings_by_target.has("fixture_click:ValidProxy"):
		_harness_errors.append(Common.finding("HARNESS_CLICK_ONLY_VALID_OWNER", "harness_error", "fixture", "有効なsemantic keyboard owner proxyをpassに分類できません", {"statuses": click_statuses}))
	var invalid_owner_expectations := {
		"fixture_click:MissingOwnerProxy": "unresolved",
		"fixture_click:NonfocusOwnerProxy": "not_keyboard_focusable",
		"fixture_click:ClickOwnerProxy": "not_keyboard_focusable",
	}
	for invalid_target in invalid_owner_expectations:
		var invalid_finding := click_findings_by_target.get(invalid_target, {}) as Dictionary
		var evidence := invalid_finding.get("evidence", {}) as Dictionary
		var reasons := evidence.get("reasons", []) as Array
		var expected_reason := String(invalid_owner_expectations[invalid_target])
		if String(invalid_finding.get("code", "")) != "INPUT_CLICK_ONLY_KEYBOARD_OWNER_INVALID" or not reasons.has(expected_reason):
			_harness_errors.append(Common.finding("HARNESS_CLICK_ONLY_INVALID_OWNER", "harness_error", "fixture", "無効なsemantic keyboard ownerをfindingに分類できません", {"target": invalid_target, "expected_reason": expected_reason, "findings": click_findings}))
	var click_focus_finding := click_findings_by_target.get("fixture_click:ClickFocusProxy", {}) as Dictionary
	if String(click_focus_finding.get("code", "")) != "INPUT_CLICK_ONLY_KEYBOARD_OWNER_MISSING" or click_statuses.get("ClickFocusProxy", "") != "unowned":
		_harness_errors.append(Common.finding("HARNESS_CLICK_ONLY_FOCUS_CLICK_PROXY", "harness_error", "fixture", "FOCUS_CLICK Buttonをkeyboard owner必須の母集合へ列挙できません", {"statuses": click_statuses, "findings": click_findings}))
	remove_child(click_fixture)
	click_fixture.queue_free()
	var cooking_script := load("res://src/ui/cooking_screen.gd") as Script
	var cooking_fixture := cooking_script.new() as Control if cooking_script != null else null
	if cooking_fixture == null or not cooking_fixture.has_method("_make_fish_hit_target"):
		_harness_errors.append(Common.finding("HARNESS_COOKING_CLICK_FACTORY_LOAD", "harness_error", "fixture", "CookingScreenのfish hit target factoryを生成できません"))
		if cooking_fixture != null:
			cooking_fixture.free()
	else:
		cooking_fixture.name = "CookingProductionFixture"
		add_child(cooking_fixture)
		await get_tree().process_frame
		await get_tree().process_frame
		var production_owner := Control.new()
		production_owner.name = "SelfTestFishCard"
		production_owner.focus_mode = Control.FOCUS_ALL
		cooking_fixture.add_child(production_owner)
		var production_hit_target := cooking_fixture.call("_make_fish_hit_target", "aji") as Button
		if production_hit_target == null:
			_harness_errors.append(Common.finding("HARNESS_COOKING_CLICK_FACTORY_TARGET", "harness_error", "fixture", "CookingScreen factoryがButtonを返しません"))
		else:
			production_owner.add_child(production_hit_target)
			await get_tree().process_frame
			var production_findings: Array[Dictionary] = []
			var production_contract_errors: Array[Dictionary] = []
			var production_elements := _audit_click_only_buttons(
				"fixture_production_cooking",
				cooking_fixture,
				production_findings,
				production_contract_errors
			)
			var expected_hit_path := str(cooking_fixture.get_path_to(production_hit_target))
			var expected_owner_path := str(cooking_fixture.get_path_to(production_owner))
			var production_element := production_elements[0] as Dictionary if production_elements.size() == 1 else {}
			if (
				production_elements.size() != 1
				or String(production_element.get("path", "")) != expected_hit_path
				or String(production_element.get("status", "")) != "pass"
				or String(production_element.get("owner_resolved_path", "")) != expected_owner_path
				or not production_findings.is_empty()
				or not production_contract_errors.is_empty()
			):
				_harness_errors.append(Common.finding(
					"HARNESS_COOKING_CLICK_FACTORY_CONTRACT",
					"harness_error",
					"fixture",
					"本番CookingScreenのfish hit targetがsemantic keyboard owner契約を満たしません",
					{
						"expected_hit_path": expected_hit_path,
						"expected_owner_path": expected_owner_path,
						"elements": production_elements,
						"findings": production_findings,
						"contract_errors": production_contract_errors,
					}
				))
		await _discard_probe_screen(cooking_fixture)
	var good_graph := {"a": {"ui_right": "b"}, "b": {"ui_left": "a"}}
	var good_reachable := _reachable_paths("a", good_graph)
	if good_reachable.size() != 2 or _cycle_count(good_graph, good_reachable) == 0:
		_harness_errors.append(Common.finding("HARNESS_GRAPH_GOOD", "harness_error", "fixture", "正常な到達・循環graphを誤分類しました"))
	var isolated_graph := {"a": {"ui_right": "a"}, "b": {"ui_left": "b"}}
	if _reachable_paths("a", isolated_graph).has("b"):
		_harness_errors.append(Common.finding("HARNESS_GRAPH_ISOLATED", "harness_error", "fixture", "孤立nodeを到達可能に分類しました"))
	var deep_disabled_graph := {"a": {"ui_right": "b"}, "b": {"ui_right": "disabled"}, "disabled": {}}
	if _disabled_graph_edge_count(deep_disabled_graph, {"disabled": true}) != 1:
		_harness_errors.append(Common.finding("HARNESS_GRAPH_DISABLED", "harness_error", "fixture", "深いdisabled到達辺を検出できません"))
	var fixture_registry := [{"id": "fixture", "script": "res://src/ui/fixture_screen.gd"}]
	if not _registry_inventory_findings(fixture_registry, ["res://src/ui/fixture_screen.gd"]).is_empty():
		_harness_errors.append(Common.finding("HARNESS_REGISTRY_VALID", "harness_error", "fixture", "正常registryを異常分類しました"))
	var extra_registry_codes := _registry_inventory_findings(fixture_registry, ["res://src/ui/fixture_screen.gd", "res://src/ui/extra_screen.gd"]).map(func(item: Dictionary) -> String: return String(item["code"]))
	if not extra_registry_codes.has("HARNESS_SCREEN_UNREGISTERED"):
		_harness_errors.append(Common.finding("HARNESS_REGISTRY_EXTRA", "harness_error", "fixture", "未登録画面を検出できません", {"actual": extra_registry_codes}))
	var missing_registry_codes := _registry_inventory_findings(fixture_registry, []).map(func(item: Dictionary) -> String: return String(item["code"]))
	if not missing_registry_codes.has("HARNESS_SCREEN_MISSING"):
		_harness_errors.append(Common.finding("HARNESS_REGISTRY_MISSING", "harness_error", "fixture", "欠落画面を検出できません", {"actual": missing_registry_codes}))
	var duplicate_registry_codes := _registry_inventory_findings(fixture_registry + fixture_registry, ["res://src/ui/fixture_screen.gd"]).map(func(item: Dictionary) -> String: return String(item["code"]))
	if not duplicate_registry_codes.has("HARNESS_REGISTRY_DUPLICATE_ID") or not duplicate_registry_codes.has("HARNESS_REGISTRY_DUPLICATE_SCRIPT"):
		_harness_errors.append(Common.finding("HARNESS_REGISTRY_DUPLICATE", "harness_error", "fixture", "registry重複を検出できません", {"actual": duplicate_registry_codes}))
	var good_action_events := {}
	var good_explicit_actions := {}
	for action in REQUIRED_KEYBOARD_ACTIONS:
		var required_events: Array[InputEvent] = []
		for signature in REQUIRED_KEY_SIGNATURES.get(action, []):
			required_events.append(_key_event_from_signature(signature))
		good_action_events[action] = required_events
		good_explicit_actions[action] = true
	if not _input_action_contract_findings(good_action_events, good_explicit_actions).is_empty():
		_harness_errors.append(Common.finding("HARNESS_INPUT_MAP_VALID", "harness_error", "fixture", "正常keyboard action mapを異常分類しました"))
	var bad_action_events := good_action_events.duplicate(true)
	var bad_explicit_actions := good_explicit_actions.duplicate(true)
	bad_action_events.erase(&"ui_cancel")
	bad_action_events[&"ui_accept"] = [InputEventJoypadButton.new()]
	bad_explicit_actions[&"ui_left"] = false
	var bad_action_codes := _input_action_contract_findings(bad_action_events, bad_explicit_actions).map(func(item: Dictionary) -> String: return String(item["code"]))
	for expected_action_code in ["INPUT_ACTION_MISSING", "INPUT_ACTION_NOT_EXPLICIT", "INPUT_ACTION_NO_KEYBOARD", "INPUT_ACTION_NON_KEYBOARD"]:
		if not bad_action_codes.has(expected_action_code):
			_harness_errors.append(Common.finding("HARNESS_INPUT_MAP_INVALID", "harness_error", "fixture", "異常action mapのfindingが不足しています", {"missing": expected_action_code, "actual": bad_action_codes}))
	var signature_action_events := good_action_events.duplicate(true)
	signature_action_events[&"ui_right"] = [_key_event_from_signature({"keycode": KEY_LEFT})]
	var accept_signature_events := signature_action_events[&"ui_accept"] as Array
	accept_signature_events.append(_key_event_from_signature({"keycode": KEY_SPACE}))
	var signature_action_codes := _input_action_contract_findings(signature_action_events, good_explicit_actions).map(func(item: Dictionary) -> String: return String(item["code"]))
	for expected_signature_code in ["INPUT_ACTION_KEY_MISSING", "INPUT_ACTION_KEY_FORBIDDEN"]:
		if not signature_action_codes.has(expected_signature_code):
			_harness_errors.append(Common.finding("HARNESS_INPUT_KEY_SIGNATURE", "harness_error", "fixture", "key signature違反を検出できません", {"missing": expected_signature_code, "actual": signature_action_codes}))
	var screen_base_script := load("res://src/ui/screen_base.gd") as Script
	var screen_base := screen_base_script.new() as Control if screen_base_script != null else null
	if screen_base == null:
		_harness_errors.append(Common.finding("HARNESS_SCREEN_BASE_LOAD", "harness_error", "fixture", "ScreenBase共通入力APIを読み込めません"))
	else:
		add_child(screen_base)
		var focus_button := Button.new()
		var preferred_button := Button.new()
		var disabled_button := Button.new()
		disabled_button.disabled = true
		screen_base.add_child(focus_button)
		screen_base.add_child(preferred_button)
		screen_base.add_child(disabled_button)
		var focus_candidates: Array[Control] = [focus_button, preferred_button, disabled_button]
		screen_base.call("setup_keyboard_focus", focus_candidates, preferred_button)
		await get_tree().process_frame
		await get_tree().process_frame
		var available_candidates := screen_base.call("keyboard_focus_candidates") as Array
		var focus_indicator := preferred_button.get_node_or_null("CommonFocusIndicator") as Control
		if available_candidates.size() != 2 or available_candidates.has(disabled_button):
			_harness_errors.append(Common.finding("HARNESS_SCREEN_BASE_DISABLED", "harness_error", "fixture", "ScreenBaseがdisabled候補を除外できません"))
		if get_viewport().gui_get_focus_owner() != preferred_button:
			_harness_errors.append(Common.finding("HARNESS_SCREEN_BASE_INITIAL", "harness_error", "fixture", "ScreenBaseが指定した有効preferredへ初期focusできません"))
		if not Common.has_distinct_focus_style(preferred_button) or focus_indicator == null or not focus_indicator.visible:
			_harness_errors.append(Common.finding("HARNESS_SCREEN_BASE_STYLE", "harness_error", "fixture", "ScreenBaseの可視focus styleを観測できません"))
		preferred_button.disabled = true
		screen_base.call("refresh_keyboard_focus")
		await get_tree().process_frame
		await get_tree().process_frame
		if get_viewport().gui_get_focus_owner() != focus_button or preferred_button.focus_mode != Control.FOCUS_NONE:
			_harness_errors.append(Common.finding("HARNESS_SCREEN_BASE_DISABLED_REFRESH", "harness_error", "fixture", "focus中候補のdisabled化をskipできません"))
		var modal_button := Button.new()
		screen_base.add_child(modal_button)
		var modal_candidates: Array[Control] = [modal_button]
		screen_base.call("setup_keyboard_focus", modal_candidates, modal_button)
		await get_tree().process_frame
		await get_tree().process_frame
		var modal_available := screen_base.call("keyboard_focus_candidates") as Array
		if (
			modal_available.size() != 1
			or modal_available[0] != modal_button
			or get_viewport().gui_get_focus_owner() != modal_button
			or focus_button.focus_mode != Control.FOCUS_NONE
			or preferred_button.focus_mode != Control.FOCUS_NONE
			or disabled_button.focus_mode != Control.FOCUS_NONE
		):
			_harness_errors.append(Common.finding("HARNESS_SCREEN_BASE_SCOPE_REPLACE", "harness_error", "fixture", "候補scope置換後も旧focus候補が残っています"))
		var common_cancel_count := [0]
		screen_base.call("set_common_cancel_handler", func() -> void: common_cancel_count[0] += 1)
		var cancel_template := _keyboard_event_for_action(&"ui_cancel")
		if cancel_template != null:
			var cancel_pressed := cancel_template.duplicate() as InputEventKey
			cancel_pressed.pressed = true
			var cancel_released := cancel_template.duplicate() as InputEventKey
			cancel_released.pressed = false
			screen_base.call("handle_common_cancel", cancel_pressed)
			var cancel_echo := cancel_pressed.duplicate() as InputEventKey
			cancel_echo.echo = true
			var echo_consumed := bool(screen_base.call("handle_common_cancel", cancel_echo))
			if not echo_consumed or common_cancel_count[0] != 1:
				_harness_errors.append(Common.finding("HARNESS_SCREEN_BASE_CANCEL_ECHO", "harness_error", "fixture", "ScreenBaseが戻るechoを副作用なしで消費できません", {"consumed": echo_consumed, "actual": common_cancel_count[0]}))
			screen_base.call("handle_common_cancel", cancel_pressed)
			if common_cancel_count[0] != 1:
				_harness_errors.append(Common.finding("HARNESS_SCREEN_BASE_CANCEL_ONCE", "harness_error", "fixture", "ScreenBaseが同一戻るpressを一重処理できません", {"actual": common_cancel_count[0]}))
			screen_base.call("handle_common_cancel", cancel_released)
			screen_base.call("handle_common_cancel", cancel_pressed)
			if common_cancel_count[0] != 2:
				_harness_errors.append(Common.finding("HARNESS_SCREEN_BASE_CANCEL_RESET", "harness_error", "fixture", "ScreenBaseが戻るrelease後の次pressを処理できません", {"actual": common_cancel_count[0]}))
		remove_child(screen_base)
		screen_base.queue_free()
	var cancel_fixture := InputFixture.new()
	add_child(cancel_fixture)
	get_viewport().gui_release_focus()
	await _send_action("ui_cancel")
	if not cancel_fixture.cancel_received:
		_harness_errors.append(Common.finding("HARNESS_CANCEL_NO_FOCUS", "harness_error", "fixture", "focusなしの戻る入力を観測できません"))
	remove_child(cancel_fixture)
	cancel_fixture.queue_free()
	var accept_fixture := Button.new()
	add_child(accept_fixture)
	var accept_count := [0]
	accept_fixture.pressed.connect(func() -> void: accept_count[0] += 1)
	accept_fixture.grab_focus()
	await _send_action("ui_accept")
	if accept_count[0] != 1:
		_harness_errors.append(Common.finding("HARNESS_ACCEPT", "harness_error", "fixture", "到達Buttonの決定入力を観測できません"))
	remove_child(accept_fixture)
	accept_fixture.queue_free()
	var good_classification := _classification_findings("fixture_good", 2, "a", 0, [], 0, true, 1, "navigation", [])
	if not good_classification.is_empty():
		_harness_errors.append(Common.finding("HARNESS_CLASSIFY_GOOD", "harness_error", "fixture", "正常入力観測をfindingに分類しました", {"findings": good_classification}))
	var bad_classification := _classification_findings("fixture_bad", 2, "a", 1, ["b"], 0, false, 0, "property", ["a"])
	var bad_codes := bad_classification.map(func(item: Dictionary) -> String: return String(item["code"]))
	for expected_code in ["INPUT_DISABLED_REACHED", "INPUT_FOCUS_ISOLATED", "INPUT_CANCEL_UNOBSERVED", "INPUT_ACCEPT_UNOBSERVED"]:
		if not bad_codes.has(expected_code):
			_harness_errors.append(Common.finding("HARNESS_CLASSIFY_BAD", "harness_error", "fixture", "異常入力観測のfindingが不足しています", {"missing": expected_code, "actual": bad_codes}))
	var duplicate_cancel_codes := _classification_findings("fixture_duplicate_cancel", 1, "a", 0, [], 0, false, 2, "navigation", []).map(func(item: Dictionary) -> String: return String(item["code"]))
	if not duplicate_cancel_codes.has("INPUT_CANCEL_DUPLICATED"):
		_harness_errors.append(Common.finding("HARNESS_CANCEL_DUPLICATE", "harness_error", "fixture", "戻るの二重処理を検出できません", {"actual": duplicate_cancel_codes}))
	var settings_registry := [{"id": "settings", "script": "res://src/ui/settings_screen.gd"}]
	var valid_settings_source := "const SettingsScreen = preload(\"res://src/ui/settings_screen.gd\")\nfunc route(id):\n match id:\n  \"settings\":\n   screen_script = SettingsScreen\n"
	if not _main_route_findings(valid_settings_source, settings_registry).is_empty():
		_harness_errors.append(Common.finding("HARNESS_ROUTE_VALID", "harness_error", "fixture", "正常settings routeを異常分類しました"))
	var missing_preload_source := "func route(id):\n match id:\n  \"settings\":\n   screen_script = SettingsScreen\n"
	var missing_preload_codes := _main_route_findings(missing_preload_source, settings_registry).map(func(item: Dictionary) -> String: return String(item["code"]))
	if not missing_preload_codes.has("HARNESS_MAIN_PRELOAD_MISSING"):
		_harness_errors.append(Common.finding("HARNESS_ROUTE_PRELOAD", "harness_error", "fixture", "settings preload欠落を検出できません", {"actual": missing_preload_codes}))
	var missing_match_source := "const SettingsScreen = preload(\"res://src/ui/settings_screen.gd\")\n"
	var missing_match_codes := _main_route_findings(missing_match_source, settings_registry).map(func(item: Dictionary) -> String: return String(item["code"]))
	if not missing_match_codes.has("HARNESS_MAIN_MATCH_MISSING"):
		_harness_errors.append(Common.finding("HARNESS_ROUTE_MATCH", "harness_error", "fixture", "settings match欠落を検出できません", {"actual": missing_match_codes}))
	_screens = [{"id": "fixture_good", "classification": "pass"}, {"id": "fixture_bad", "classification": "finding"}]
	good.free()
	bad.free()


func _fixture_is_abnormal(control: Button) -> bool:
	return not Common.has_distinct_focus_style(control)


func _disabled_graph_edge_count(graph: Dictionary, disabled_paths: Dictionary) -> int:
	var count := 0
	for edges in graph.values():
		for destination in (edges as Dictionary).values():
			if disabled_paths.has(String(destination)):
				count += 1
	return count
