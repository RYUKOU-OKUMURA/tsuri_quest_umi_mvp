class_name ScreenBase
extends Control

const ShowcaseAssetsScript = preload("res://src/ui/showcase_assets.gd")
const GameFontsScript = preload("res://src/ui/game_fonts.gd")
const COMMON_FOCUS_INDICATOR_NAME := "CommonFocusIndicator"
const COMMON_FOCUS_ENABLED_META := &"screen_base_focus_enabled"
const COMMON_FOCUS_STYLE_META := &"screen_base_focus_style"

static var _qa_deterministic: Variant = null

signal navigate_requested(screen_id: String, payload: Dictionary)


static func is_qa_deterministic() -> bool:
	if _qa_deterministic == null:
		_qa_deterministic = OS.get_environment("TSURI_QA_DETERMINISTIC") == "1"
	return _qa_deterministic

var route_payload: Dictionary = {}
var _screen_bgm_player: AudioStreamPlayer
var _screen_bgm_path := ""
var _screen_bgm_delegated := false
var _last_sfx_path := ""
var _common_notification: Label
var _common_notification_tween: Tween
var _keyboard_focus_controls: Array[Control] = []
var _preferred_keyboard_focus: Control
var _common_cancel_handler := Callable()
var _common_cancel_latched := false
var _common_cancel_guard_generation := 0
var _common_cancel_pause_observed := false


func configure(payload: Dictionary) -> void:
	route_payload = payload.duplicate(true)


func _ready() -> void:
	set_process_input(true)
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_build_screen()


func _exit_tree() -> void:
	_common_cancel_guard_generation += 1
	stop_screen_bgm()


func _build_screen() -> void:
	pass


## 画面がキーボード操作対象として明示したControlだけを共通契約へ登録する。
## 候補scopeは呼び出しごとに置換し、外れた旧候補をFOCUS_NONEへ退避する。
## 個別の方向graphは各画面が設定し、本APIは可視・有効判定と初期focusを担当する。
func setup_keyboard_focus(candidates: Array[Control], preferred: Control = null) -> void:
	var previous_controls := _keyboard_focus_controls.duplicate()
	for old_control in previous_controls:
		if (
			old_control != null
			and is_instance_valid(old_control)
			and not candidates.has(old_control)
		):
			if old_control.has_focus():
				old_control.release_focus()
			old_control.focus_mode = Control.FOCUS_NONE
	_keyboard_focus_controls.clear()
	for control in candidates:
		if control == null or not is_instance_valid(control) or _keyboard_focus_controls.has(control):
			continue
		_keyboard_focus_controls.append(control)
		apply_common_focus_style(control)
	_preferred_keyboard_focus = preferred
	refresh_keyboard_focus()
	call_deferred("_grab_initial_keyboard_focus")


## 表示状態やdisabled状態が変化した後に呼び、focus対象を同じ候補集合から再評価する。
func refresh_keyboard_focus() -> Array[Control]:
	var available: Array[Control] = []
	var owner_before := get_viewport().gui_get_focus_owner() if is_inside_tree() else null
	for control in _keyboard_focus_controls:
		if control == null or not is_instance_valid(control):
			continue
		var enabled := is_keyboard_focus_available(control)
		control.focus_mode = Control.FOCUS_ALL if enabled else Control.FOCUS_NONE
		if enabled:
			available.append(control)
	if owner_before != null and _keyboard_focus_controls.has(owner_before) and not available.has(owner_before):
		if owner_before.has_focus():
			owner_before.release_focus()
		call_deferred("_grab_initial_keyboard_focus")
	return available


func keyboard_focus_candidates() -> Array[Control]:
	var available: Array[Control] = []
	for control in _keyboard_focus_controls:
		if is_keyboard_focus_available(control):
			available.append(control)
	return available


func set_keyboard_focus_enabled(control: Control, enabled: bool) -> void:
	if control == null or not is_instance_valid(control):
		return
	control.set_meta(COMMON_FOCUS_ENABLED_META, enabled)
	if not _keyboard_focus_controls.has(control):
		_keyboard_focus_controls.append(control)
		apply_common_focus_style(control)
	refresh_keyboard_focus()


func is_keyboard_focus_available(control: Control) -> bool:
	if control == null or not is_instance_valid(control) or not control.is_inside_tree():
		return false
	if not control.is_visible_in_tree() or not bool(control.get_meta(COMMON_FOCUS_ENABLED_META, true)):
		return false
	if control is BaseButton and (control as BaseButton).disabled:
		return false
	if control is Slider and not (control as Slider).editable:
		return false
	if control is LineEdit and not (control as LineEdit).editable:
		return false
	if control is TextEdit and not (control as TextEdit).editable:
		return false
	return true


func apply_common_focus_style(control: Control) -> void:
	if control == null or not is_instance_valid(control) or control.has_meta(COMMON_FOCUS_STYLE_META):
		return
	control.set_meta(COMMON_FOCUS_STYLE_META, true)
	var focus_style := _common_focus_stylebox()
	control.add_theme_stylebox_override("focus", focus_style)
	var indicator := Panel.new()
	indicator.name = COMMON_FOCUS_INDICATOR_NAME
	indicator.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	indicator.mouse_filter = Control.MOUSE_FILTER_IGNORE
	indicator.focus_mode = Control.FOCUS_NONE
	indicator.z_index = 100
	indicator.visible = control.has_focus()
	indicator.add_theme_stylebox_override("panel", focus_style.duplicate() as StyleBox)
	indicator.set_meta(COMMON_FOCUS_STYLE_META, true)
	control.add_child(indicator)
	control.focus_entered.connect(func() -> void:
		if is_instance_valid(indicator):
			indicator.visible = true
	)
	control.focus_exited.connect(func() -> void:
		if is_instance_valid(indicator):
			indicator.visible = false
	)


func _common_focus_stylebox() -> StyleBoxFlat:
	var style := StyleBoxFlat.new()
	style.bg_color = Color.TRANSPARENT
	style.border_color = Palette.GOLD_BRIGHT
	style.set_border_width_all(4)
	style.set_corner_radius_all(6)
	style.anti_aliasing = false
	return style


func _grab_initial_keyboard_focus() -> void:
	if not is_inside_tree():
		return
	var available := keyboard_focus_candidates()
	if available.is_empty():
		get_viewport().gui_release_focus()
		return
	var target := _preferred_keyboard_focus if available.has(_preferred_keyboard_focus) else available[0]
	target.grab_focus()


## 戻る遷移先は画面側がCallableで渡す。ScreenBaseは1 key pressにつき1回だけ消費する。
func set_common_cancel_handler(handler: Callable) -> void:
	_common_cancel_handler = handler
	_clear_common_cancel_latch()


func clear_common_cancel_handler() -> void:
	_common_cancel_handler = Callable()
	_clear_common_cancel_latch()


func _clear_common_cancel_latch() -> void:
	_common_cancel_latched = false
	_common_cancel_pause_observed = false
	_common_cancel_guard_generation += 1


func _schedule_common_cancel_release_guard(generation: int) -> void:
	if generation != _common_cancel_guard_generation or not _common_cancel_latched or not is_inside_tree():
		return
	var guard := get_tree().create_timer(0.0, true, false, true)
	guard.timeout.connect(
		func() -> void:
			if generation != _common_cancel_guard_generation or not _common_cancel_latched:
				return
			if get_tree().paused:
				_common_cancel_pause_observed = true
				_schedule_common_cancel_release_guard(generation)
				return
			if _common_cancel_pause_observed and not Input.is_key_pressed(KEY_ESCAPE):
				_clear_common_cancel_latch()
				return
			_schedule_common_cancel_release_guard(generation)
	)


func _is_common_cancel_release(event: InputEvent) -> bool:
	if event is InputEventKey:
		var key_event := event as InputEventKey
		if not key_event.pressed and key_event.keycode == KEY_ESCAPE:
			return true
	return event.is_action_released("ui_cancel")


func handle_common_cancel(event: InputEvent) -> bool:
	if _is_common_cancel_release(event):
		_clear_common_cancel_latch()
		return false
	if not event.is_action_pressed("ui_cancel", true) or not _common_cancel_handler.is_valid():
		return false
	# repeat echoもここで消費し、画面側に残る旧cancel処理へ落とさない。
	if event.is_echo():
		get_viewport().set_input_as_handled()
		return true
	if not _common_cancel_latched:
		_common_cancel_latched = true
		_common_cancel_pause_observed = false
		var generation := _common_cancel_guard_generation
		_schedule_common_cancel_release_guard(generation)
		get_viewport().set_input_as_handled()
		_common_cancel_handler.call()
	else:
		get_viewport().set_input_as_handled()
	return true


func _input(event: InputEvent) -> void:
	# GUIがreleaseを消費しても、次のcancel pressへlatchを持ち越さない。
	if _is_common_cancel_release(event):
		_clear_common_cancel_latch()


func _unhandled_input(event: InputEvent) -> void:
	handle_common_cancel(event)


func show_common_notification(message: String) -> void:
	if _common_notification == null:
		_common_notification = make_label("", 20, Palette.TEXT_BONE, 2, Palette.TEXT_OUTLINE_DARK)
		_common_notification.name = "CommonNotification"
		_common_notification.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		_common_notification.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		_common_notification.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_common_notification.set_anchors_preset(Control.PRESET_CENTER_TOP)
		_common_notification.position = Vector2(-310.0, 20.0)
		_common_notification.size = Vector2(620.0, 54.0)
		add_child(_common_notification)
	_common_notification.text = message
	_common_notification.modulate.a = 1.0
	_common_notification.visible = true
	move_child(_common_notification, get_child_count() - 1)
	if _common_notification_tween != null:
		_common_notification_tween.kill()
	_common_notification_tween = create_tween()
	_common_notification_tween.tween_interval(3.0)
	_common_notification_tween.tween_property(_common_notification, "modulate:a", 0.0, 0.25)
	_common_notification_tween.tween_callback(func() -> void: _common_notification.visible = false)


func navigate(screen_id: String, payload: Dictionary = {}) -> void:
	navigate_requested.emit(screen_id, payload)


static func future_save_guard_message() -> String:
	return "新しい版のセーブです。対応版で開いてください。"


func play_screen_bgm(path: String, volume_db: float = -10.0) -> void:
	if path.strip_edges().is_empty():
		stop_screen_bgm()
		return
	var app_bgm_owner := _app_bgm_owner()
	if app_bgm_owner != null:
		app_bgm_owner.call("play_app_bgm", path, volume_db)
		_screen_bgm_path = path
		_screen_bgm_delegated = true
		return
	if (
		_screen_bgm_player != null
		and is_instance_valid(_screen_bgm_player)
		and _screen_bgm_path == path
	):
		if not _screen_bgm_player.playing:
			_screen_bgm_player.play()
		return
	stop_screen_bgm()
	if not ResourceLoader.exists(path) and not FileAccess.file_exists(path):
		push_warning("BGMが見つかりません: %s" % path)
		return
	var stream := load(path) as AudioStream
	if stream == null:
		push_warning("BGMを読み込めません: %s" % path)
		return
	var mp3_stream := stream as AudioStreamMP3
	if mp3_stream != null:
		mp3_stream.loop = true
	_screen_bgm_player = AudioStreamPlayer.new()
	_screen_bgm_player.name = "ScreenBGMPlayer"
	_screen_bgm_player.stream = stream
	_screen_bgm_player.bus = &"BGM"
	_screen_bgm_player.volume_db = volume_db
	_screen_bgm_player.finished.connect(_on_screen_bgm_finished)
	add_child(_screen_bgm_player)
	_screen_bgm_path = path
	_screen_bgm_player.play()


func stop_screen_bgm() -> void:
	if _screen_bgm_delegated:
		var app_bgm_owner := _app_bgm_owner()
		if app_bgm_owner != null:
			app_bgm_owner.call("stop_app_bgm", _screen_bgm_path)
		_screen_bgm_delegated = false
		_screen_bgm_path = ""
		return
	if _screen_bgm_player == null or not is_instance_valid(_screen_bgm_player):
		_screen_bgm_player = null
		_screen_bgm_path = ""
		return
	var player := _screen_bgm_player
	_screen_bgm_player = null
	_screen_bgm_path = ""
	player.stop()
	player.queue_free()


func _on_screen_bgm_finished() -> void:
	if _screen_bgm_player != null and is_instance_valid(_screen_bgm_player) and is_inside_tree():
		_screen_bgm_player.play()


func _app_bgm_owner() -> Node:
	var node := get_parent()
	while node != null:
		if node.has_method("play_app_bgm") and node.has_method("stop_app_bgm"):
			return node
		node = node.get_parent()
	return null


func play_screen_sfx(path: String, volume_db: float = -3.0) -> void:
	_last_sfx_path = path
	if path.strip_edges().is_empty():
		return
	if not ResourceLoader.exists(path) and not FileAccess.file_exists(path):
		push_warning("効果音が見つかりません: %s" % path)
		return
	var stream := load(path) as AudioStream
	if stream == null:
		push_warning("効果音を読み込めません: %s" % path)
		return
	var player := AudioStreamPlayer.new()
	player.name = "ScreenSFXPlayer"
	player.stream = stream
	player.bus = &"SE"
	player.volume_db = volume_db
	player.finished.connect(func() -> void: player.queue_free())
	add_child(player)
	player.play()


func add_background(color: Color = Palette.SCREEN_BG_DEFAULT) -> ColorRect:
	var background := ColorRect.new()
	background.color = color
	background.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	background.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(background)
	move_child(background, 0)
	return background


# 垂直グラデーション背景。空→海など、単色ColorRectより奥行きが出る。
func add_gradient_background(top_color: Color, bottom_color: Color) -> TextureRect:
	var gradient := Gradient.new()
	gradient.set_color(0, top_color)
	gradient.set_color(1, bottom_color)
	var texture := GradientTexture2D.new()
	texture.gradient = gradient
	texture.fill_from = Vector2(0.0, 0.0)
	texture.fill_to = Vector2(0.0, 1.0)
	texture.width = 64
	texture.height = 64
	var background := TextureRect.new()
	background.texture = texture
	background.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	background.stretch_mode = TextureRect.STRETCH_SCALE
	background.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	background.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(background)
	move_child(background, 0)
	return background


func make_root_margin(margin: int = 18) -> MarginContainer:
	var root := MarginContainer.new()
	root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	root.add_theme_constant_override("margin_left", margin)
	root.add_theme_constant_override("margin_top", margin)
	root.add_theme_constant_override("margin_right", margin)
	root.add_theme_constant_override("margin_bottom", margin)
	add_child(root)
	return root


static func make_label(
	text: String,
	font_size: int = 18,
	color: Color = Palette.TEXT_DARK,
	outline: int = 0,
	outline_color: Color = Palette.TEXT_OUTLINE_DARK
) -> Label:
	var label := Label.new()
	label.text = text
	label.add_theme_font_size_override("font_size", font_size)
	label.add_theme_color_override("font_color", color)
	if outline > 0:
		label.add_theme_color_override("font_outline_color", outline_color)
		label.add_theme_constant_override("outline_size", outline)
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	return label


static func make_body_label(
	text: String,
	font_size: int = 18,
	color: Color = Palette.TEXT_DARK,
	outline: int = 0,
	outline_color: Color = Palette.TEXT_OUTLINE_DARK
) -> Label:
	var label := make_label(text, font_size, color, outline, outline_color)
	label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	label.clip_text = true
	return label


# 落とし影付きラベル（明背景でタイトルを目立たせる）。
static func make_shadow_label(
	text: String,
	font_size: int = 18,
	color: Color = Palette.TEXT_DARK,
	outline: int = 0,
	outline_color: Color = Palette.TEXT_OUTLINE_DARK,
	shadow_color: Color = Palette.SHADOW
) -> Label:
	var effective_outline := outline
	if font_size < 16:
		effective_outline = mini(outline, 1)
	elif font_size < 20:
		effective_outline = mini(outline, 2)
	var label := make_label(text, font_size, color, effective_outline, outline_color)
	label.add_theme_color_override("font_shadow_color", shadow_color)
	var shadow_offset := 1 if font_size < 18 else 2
	var shadow_outline := 1 if font_size < 18 else 2
	label.add_theme_constant_override("shadow_offset_x", shadow_offset)
	label.add_theme_constant_override("shadow_offset_y", shadow_offset)
	label.add_theme_constant_override("shadow_outline_size", shadow_outline)
	return label


# 画面見出し・行ラベル用の共通生成。旧 _harbor_label / _shipyard_label / _book_label /
# _status_label / _market_label の実体。shadow_color.a が 0 なら影を付けない。
func make_screen_label(
	text: String,
	font_size: int,
	color: Color,
	bold := false,
	outline := 0,
	outline_color: Color = Palette.TEXT_OUTLINE_DARK,
	shadow_color: Color = Palette.SHADOW,
	ignore_mouse := false
) -> Label:
	var label := Label.new()
	label.text = text
	label.add_theme_font_size_override("font_size", font_size)
	label.add_theme_color_override("font_color", color)
	if outline > 0:
		label.add_theme_color_override("font_outline_color", outline_color)
		label.add_theme_constant_override("outline_size", outline)
		if shadow_color.a > 0.0:
			label.add_theme_color_override("font_shadow_color", shadow_color)
			label.add_theme_constant_override("shadow_offset_x", 1)
			label.add_theme_constant_override("shadow_offset_y", 1)
			label.add_theme_constant_override("shadow_outline_size", 1)
	var fallback := get_theme_default_font()
	label.add_theme_font_override("font", GameFontsScript.bold(fallback) if bold else GameFontsScript.regular(fallback))
	label.autowrap_mode = TextServer.AUTOWRAP_OFF
	label.clip_text = true
	label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	if ignore_mouse:
		label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return label


# juice 付きボタン。gold=true で GoldButton（主役ボタン）。
func make_button(text: String, callback: Callable, minimum_width: float = 0.0, gold: bool = false) -> Button:
	var button := Button.new()
	button.text = text
	if gold:
		button.theme_type_variation = "GoldButton"
	button.custom_minimum_size = Vector2(maxf(minimum_width, 0.0), 50.0)
	button.pressed.connect(callback)
	_wire_button_juice(button)
	return button


func make_return_button(callback: Callable, minimum_width: float = 180.0) -> Button:
	var button := make_button("港へ戻る", callback, minimum_width, false)
	button.name = "HarborReturnButton"
	button.set_meta("harbor_return", true)
	var normal := ShowcaseAssetsScript.texture_style(
		"res://assets/showcase/common/action_button_frame.png",
		Vector4(46.0, 24.0, 46.0, 24.0)
	)
	if normal != null:
		button.add_theme_stylebox_override("normal", normal)
		button.add_theme_stylebox_override("hover", normal)
		button.add_theme_stylebox_override("pressed", normal)
		button.add_theme_stylebox_override("focus", normal)
	button.add_theme_color_override("font_color", Palette.TEXT_BONE)
	button.add_theme_color_override("font_hover_color", Palette.GOLD_BRIGHT)
	button.add_theme_color_override("font_pressed_color", Palette.GOLD_BRIGHT)
	button.add_theme_color_override("font_outline_color", Palette.TEXT_OUTLINE_DARK)
	button.add_theme_constant_override("outline_size", 2)
	return button


func _wire_button_juice(button: Button) -> void:
	var twn: Variant = null
	var enter := func() -> void:
		button.pivot_offset = button.size * 0.5
		twn = _kill_and_tween(twn, button, 1.06, Tween.EASE_OUT, Tween.TRANS_SINE)
	var exit := func() -> void:
		twn = _kill_and_tween(twn, button, 1.0, Tween.EASE_OUT, Tween.TRANS_SINE)
	var down := func() -> void:
		button.pivot_offset = button.size * 0.5
		twn = _kill_and_tween(twn, button, 0.94, Tween.EASE_OUT, Tween.TRANS_BACK)
	var up := func() -> void:
		twn = _kill_and_tween(twn, button, 1.0, Tween.EASE_OUT, Tween.TRANS_BACK)
	button.mouse_entered.connect(enter)
	button.mouse_exited.connect(exit)
	button.button_down.connect(down)
	button.button_up.connect(up)


func _kill_and_tween(prev: Variant, node: Control, target: float, ease: int, trans: int) -> Tween:
	if prev != null and prev.is_valid():
		prev.kill()
	var tw := create_tween()
	tw.set_ease(ease as Tween.EaseType)
	tw.set_trans(trans as Tween.TransitionType)
	tw.tween_property(node, "scale", Vector2(target, target), 0.12)
	return tw


func make_panel(dark: bool = false) -> PanelContainer:
	var panel := PanelContainer.new()
	if dark:
		panel.theme_type_variation = "DarkPanel"
	return panel


func format_play_time(total_seconds: float) -> String:
	var seconds := int(total_seconds)
	var hours := seconds / 3600
	var minutes := (seconds % 3600) / 60
	var remaining := seconds % 60
	return "%02d:%02d:%02d" % [hours, minutes, remaining]


static func format_compact_play_time(total_seconds: float) -> String:
	var total_minutes := int(maxf(0.0, total_seconds) / 60.0)
	var hours := int(total_minutes / 60)
	var minutes := total_minutes % 60
	return "%d時間%02d分" % [hours, minutes] if hours > 0 else "%d分" % minutes


static func format_money(value: int) -> String:
	var raw := str(value)
	var result := ""
	var count := 0
	for index in range(raw.length() - 1, -1, -1):
		if count > 0 and count % 3 == 0:
			result = "," + result
		result = raw[index] + result
		count += 1
	return result


func _anchored_control(parent: Control, left: float, top: float, right: float, bottom: float) -> Control:
	var control := Control.new()
	_place_control(parent, control, left, top, right, bottom)
	return control


func _place_control(parent: Control, control: Control, left: float, top: float, right: float, bottom: float) -> void:
	control.anchor_left = left
	control.anchor_top = top
	control.anchor_right = right
	control.anchor_bottom = bottom
	control.offset_left = 0.0
	control.offset_top = 0.0
	control.offset_right = 0.0
	control.offset_bottom = 0.0
	parent.add_child(control)
