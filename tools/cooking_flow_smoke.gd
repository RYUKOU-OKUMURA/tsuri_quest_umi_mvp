extends Control
## 調理フローのheadlessスモークテスト。
# SubViewport画像保存に依存せず、各状態のControl構築と数フレーム実行を確認する。
const ThemeFactory = preload("res://src/ui/ui_theme.gd")
const CookingScreen = preload("res://src/ui/cooking_screen.gd")
const CookingRewardPanelScript = preload("res://src/ui/components/cooking_reward_panel.gd")
const CookingRewardStatusStripScript = preload("res://src/ui/components/cooking_reward_status_strip.gd")
const CookingStatusPanelScript = preload("res://src/ui/components/cooking_status_panel.gd")
const LevelUpPanelScript = preload("res://src/ui/components/level_up_panel.gd")
const ScreenBaseScript = preload("res://src/ui/screen_base.gd")

const VIEWPORT_RECT := Rect2(Vector2.ZERO, Vector2(1280.0, 720.0))

var _stage: Control


func _ready() -> void:
	theme = ThemeFactory.build_theme()
	_stage = Control.new()
	_stage.name = "SmokeStage1280x720"
	_stage.position = Vector2.ZERO
	_stage.size = VIEWPORT_RECT.size
	_stage.custom_minimum_size = VIEWPORT_RECT.size
	add_child(_stage)

	_seed_select_state()

	var screen := await _mount_cooking_screen()
	await _tick()
	screen.queue_free()
	await _tick()

	_seed_select_state()
	screen = await _mount_cooking_screen()
	var non_level_result := _fake_non_level_result()
	_seed_exp_gain_state()
	screen.preview_show_reward_result(non_level_result, 80, 120, 150, false)
	await get_tree().create_timer(0.15).timeout
	if not _expect_reward_state(screen, "EXP_GAIN", "non-level reward preview"):
		return
	if not _expect_overlay_count(screen, CookingRewardPanelScript, 1, "non-level reward preview"):
		return
	if not _press_named_button(screen, "RewardConfirmButton", "non-level EXP return"):
		return
	await get_tree().create_timer(0.25).timeout
	if not _expect_overlay_count(screen, CookingRewardPanelScript, 0, "non-level EXP return"):
		return
	if not screen.preview_has_current_prep_summary():
		push_error("Expected non-level EXP close to return to current preparation summary.")
		get_tree().quit(1)
		return
	screen.queue_free()
	await _tick()

	_seed_select_state()
	screen = await _mount_cooking_screen(false)
	var fake_result := _fake_level_result()
	_seed_after_meal_state()
	screen.preview_show_reward_result(fake_result, 130, 150, 150, true)
	await get_tree().create_timer(0.15).timeout
	if not _expect_reward_state(screen, "EXP_GAIN_LEVELUP", "level-up reward preview"):
		return
	if not _expect_overlay_count(screen, CookingRewardPanelScript, 1, "level-up reward preview"):
		return
	if not _press_named_button(screen, "RewardConfirmButton", "level-up EXP transition"):
		return
	await get_tree().create_timer(0.35).timeout
	if not _expect_overlay_count(screen, CookingRewardPanelScript, 0, "level-up EXP transition"):
		return
	if not screen.preview_has_level_up_overlay():
		push_error("Expected reward overlay close to open LEVEL_UP_OVERLAY.")
		get_tree().quit(1)
		return
	if not screen.preview_has_current_prep_summary():
		push_error("Expected LEVEL_UP_OVERLAY background to return to current preparation summary.")
		get_tree().quit(1)
		return
	if not _press_named_button(screen, "LevelUpConfirmButton", "level-up status transition"):
		return
	await get_tree().create_timer(0.25).timeout
	if not _expect_overlay_count(screen, LevelUpPanelScript, 0, "level-up status transition"):
		return
	if not screen.preview_has_status_overlay():
		push_error("Expected LEVEL_UP_OVERLAY close to open STATUS_SUMMARY.")
		get_tree().quit(1)
		return
	if not _expect_overlay_count(screen, CookingStatusPanelScript, 1, "level-up status transition"):
		return
	screen.queue_free()
	await _tick()

	var real_flow_ok := await _run_real_cooking_level_flow()
	if not real_flow_ok:
		return

	var expanded_fish_flow_ok := await _run_expanded_fish_cooking_flow()
	if not expanded_fish_flow_ok:
		return

	if not await _run_shark_cooking_level_flows():
		return

	if not await _run_inventory_domain_display_contract():
		return
	if not await _verify_unbounded_cooler_labels():
		return

	var level_panel := LevelUpPanelScript.new()
	level_panel.theme = ThemeFactory.build_theme()
	add_child(level_panel)
	await _tick()
	level_panel.show_level_up(4, 5, _old_stats(), PlayerProgress.get_base_stats())
	await get_tree().create_timer(0.15).timeout
	level_panel.queue_free()
	await _tick()

	_seed_after_meal_state()
	screen = await _mount_cooking_screen()
	var status_routes: Array[String] = []
	screen.navigate_requested.connect(
		func(screen_id: String, _payload: Dictionary) -> void:
			status_routes.append(screen_id)
	)
	screen.preview_show_status_overlay()
	await get_tree().create_timer(0.15).timeout
	if not _expect_overlay_count(screen, CookingStatusPanelScript, 1, "status overlay preview"):
		return
	if not _press_named_button(screen, "StatusReturnButton", "status harbor return"):
		return
	await get_tree().create_timer(0.18).timeout
	if not _expect_true(
		status_routes.has("harbor"),
		"STATUS_SUMMARY return button should navigate to harbor."
	):
		return
	if not _expect_true(
		not screen.preview_has_status_overlay(),
		"STATUS_SUMMARY return should close the status overlay."
	):
		return
	if not _expect_overlay_count(screen, CookingStatusPanelScript, 0, "status harbor return"):
		return
	screen.queue_free()
	await _tick()

	if not await _verify_close_one_shot_contracts():
		return

	print("cooking_flow_smoke: ok")
	get_tree().quit(0)


func _run_real_cooking_level_flow() -> bool:
	_seed_select_state()
	var starting_aji_count := PlayerProgress.fish_count("aji")
	var screen := await _mount_cooking_screen(false)
	var real_flow_routes: Array[String] = []
	screen.navigate_requested.connect(
		func(screen_id: String, _payload: Dictionary) -> void:
			real_flow_routes.append(screen_id)
	)
	if not _press_named_button(screen, "CookButton", "real cook-select to meal-result transition"):
		return false
	await get_tree().create_timer(0.15).timeout
	if not _expect_reward_state(screen, "MEAL_RESULT", "real cook-select transition"):
		return false
	if not _expect_overlay_count(screen, CookingRewardPanelScript, 1, "real cook-select transition"):
		return false

	if not _expect_eq(
		PlayerProgress.fish_count("aji"),
		starting_aji_count - 1,
		"Real cooking flow should consume one selected fish."
	):
		return false
	if not _expect_eq(PlayerProgress.level, 5, "Real cooking flow should level the player to Lv.5."):
		return false
	if not _expect_eq(PlayerProgress.exp, 20, "Real cooking flow should carry overflow EXP after level-up."):
		return false
	if not _expect_true(
		PlayerProgress.eaten_recipes.has("aji:salt_grill"),
		"Real cooking flow should record first-time dish history."
	):
		return false
	if not _expect_eq(
		String(PlayerProgress.pending_buff.get("recipe_id", "")),
		"salt_grill",
		"Real cooking flow should set the pending meal buff."
	):
		return false
	if not _press_named_button(screen, "RewardConfirmButton", "real meal-result to EXP transition"):
		return false
	await get_tree().create_timer(0.35).timeout
	if not _expect_reward_state(screen, "EXP_GAIN_LEVELUP", "real meal-result transition"):
		return false
	if not _expect_overlay_count(screen, CookingRewardPanelScript, 1, "real meal-result transition"):
		return false
	if not _press_named_button(screen, "RewardConfirmButton", "real EXP to level-up transition"):
		return false
	await get_tree().create_timer(0.35).timeout
	if not _expect_overlay_count(screen, CookingRewardPanelScript, 0, "real EXP to level-up transition"):
		return false
	if not _expect_true(
		screen.preview_has_level_up_overlay(),
		"Real cooking reward close should open LEVEL_UP_OVERLAY."
	):
		return false
	if not _expect_overlay_count(screen, LevelUpPanelScript, 1, "real EXP to level-up transition"):
		return false
	if not _expect_true(
		screen.preview_has_current_prep_summary(),
		"Real cooking LEVEL_UP_OVERLAY background should show current preparation summary."
	):
		return false
	if not _press_named_button(screen, "LevelUpConfirmButton", "real level-up to status transition"):
		return false
	await get_tree().create_timer(0.25).timeout
	if not _expect_overlay_count(screen, LevelUpPanelScript, 0, "real level-up to status transition"):
		return false
	if not _expect_true(
		screen.preview_has_status_overlay(),
		"Real cooking LEVEL_UP_OVERLAY close should open STATUS_SUMMARY."
	):
		return false
	if not _expect_overlay_count(screen, CookingStatusPanelScript, 1, "real level-up to status transition"):
		return false
	if not _press_named_button(screen, "StatusReturnButton", "real status harbor return"):
		return false
	await get_tree().create_timer(0.18).timeout
	if not _expect_true(
		real_flow_routes.has("harbor"),
		"Real cooking STATUS_SUMMARY return button should navigate to harbor."
	):
		return false
	if not _expect_true(
		not screen.preview_has_status_overlay(),
		"Real cooking STATUS_SUMMARY return should close the status overlay."
	):
		return false
	if not _expect_overlay_count(screen, CookingStatusPanelScript, 0, "real status harbor return"):
		return false

	screen.queue_free()
	await _tick()
	return true


func _run_expanded_fish_cooking_flow() -> bool:
	PlayerProgress.level = 10
	PlayerProgress.exp = 0
	PlayerProgress.money = 1250
	PlayerProgress.play_seconds = 12345.0
	PlayerProgress.inventory.clear()
	PlayerProgress.inventory["medai"] = 1
	PlayerProgress.eaten_recipes.clear()
	PlayerProgress.pending_buff = {}

	var screen := await _mount_cooking_screen(false)
	if not _expect_true(_find_named(screen, "FishRow_medai") != null, "Expanded fish row should be present in cooking list."):
		return false
	screen._select_fish("medai")
	await _tick()
	if not _expect_eq(String(screen.get("_selected_fish_id")), "medai", "Expanded fish should be selectable."):
		return false
	if not _expect_eq(String(screen.get("_selected_recipe_id")), "salt_grill", "Expanded fish should select an available recipe."):
		return false
	if not _press_named_button(screen, "CookButton", "expanded fish cook transition"):
		return false
	await get_tree().create_timer(0.15).timeout
	if not _expect_eq(PlayerProgress.fish_count("medai"), 0, "Expanded fish cooking should consume one fish."):
		return false
	if not _expect_true(
		PlayerProgress.eaten_recipes.has("medai:salt_grill"),
		"Expanded fish cooking should record dish history."
	):
		return false
	screen.queue_free()
	await _tick()
	return true


func _run_inventory_domain_display_contract() -> bool:
	var nushi_id := GameData.get_all_nushi_fish_ids()[0]
	var shark_id := GameData.get_normal_shark_ids()[0]
	PlayerProgress.level = 5
	PlayerProgress.exp = 20
	PlayerProgress.money = 1250
	PlayerProgress.play_seconds = 12345.0
	PlayerProgress.inventory.clear()
	PlayerProgress.inventory["aji"] = 2
	PlayerProgress.inventory[nushi_id] = 1
	PlayerProgress.inventory[shark_id] = 4
	PlayerProgress.inventory["saba"] = -3
	PlayerProgress.inventory["unknown_inventory_fish"] = 8
	PlayerProgress.pending_buff = {
		"recipe_id": "salt_grill",
		"name": "アジの塩焼き",
		"stat": "max_energy",
		"value": 0.05,
		"text": "次の釣行で最大体力 +5%",
	}

	if not _expect_eq(
		GameData.inventory_fish_total(PlayerProgress.inventory),
		7,
		"Inventory total should include normal fish, cookable sharks, and nushi."
	):
		return false
	if not _expect_eq(
		GameData.inventory_fish_kind_count(PlayerProgress.inventory),
		3,
		"Inventory kinds should include normal fish, cookable sharks, and nushi."
	):
		return false
	if not _expect_true(
		not GameData.get_all_cookable_fish_ids().has(nushi_id),
		"Nushi should remain outside the cooking domain."
	):
		return false

	var screen := await _mount_cooking_screen()
	if not _expect_true(
		_find_named(screen, "FishRow_%s" % nushi_id) == null,
		"Cooking fish rows should not expose nushi."
	):
		return false
	if not _expect_true(
		_find_named(screen, "FishRow_%s" % shark_id) != null,
		"Cooking fish rows should expose explicitly cookable sharks."
	):
		return false
	var prep_fish_card := _find_named(screen, "PrepSummaryCardFish")
	if not _expect_true(
		prep_fish_card != null and _find_label_containing(prep_fish_card, "7匹保管中") != null,
		"Cooking preparation summary should use the inventory-domain total."
	):
		return false
	if not _expect_true(
		_find_label_containing(prep_fish_card, "/ 20") == null,
		"Cooking preparation summary must not show an unimplemented capacity."
	):
		return false
	var snapshot := Dictionary(screen.call("_meal_status_snapshot", 5, 20, 150))
	if not _expect_eq(
		int(snapshot.get("fish_total", -1)),
		7,
		"Meal reward snapshot should use the inventory-domain total."
	):
		return false

	screen.preview_show_status_overlay()
	await _tick()
	var status_cooler_value := _find_named(screen, "StatusCoolerValue") as Label
	if not _expect_true(
		status_cooler_value != null and status_cooler_value.text == "7匹保管中",
		"Cooking status summary should use the inventory-domain total."
	):
		return false

	var reward_strip := CookingRewardStatusStripScript.new()
	reward_strip.theme = ThemeFactory.build_theme()
	_stage.add_child(reward_strip)
	reward_strip.refresh(
		{
			"dish_name": "アジの塩焼き",
			"buff": PlayerProgress.pending_buff.duplicate(true),
		}
	)
	await _tick()
	var reward_cooler_card := _find_named(reward_strip, "RewardStatusCoolerCard")
	if not _expect_true(
		reward_cooler_card != null and _find_label_containing(reward_cooler_card, "7匹保管中") != null,
		"Cooking reward strip should use the inventory-domain total."
	):
		return false

	screen.queue_free()
	reward_strip.queue_free()
	await _tick()
	return true


func _run_shark_cooking_level_flows() -> bool:
	for fish_id_variant in GameData.get_cookable_shark_ids():
		var fish_id := String(fish_id_variant)
		PlayerProgress.level = 37
		PlayerProgress.exp = 0
		PlayerProgress.money = 1250
		PlayerProgress.inventory.clear()
		PlayerProgress.inventory[fish_id] = 1
		PlayerProgress.eaten_recipes = {"%s:shark_tatsuta" % fish_id: 1}
		PlayerProgress.pending_buff = {
			"recipe_id": "salt_grill",
			"name": "アジの塩焼き",
			"stat": "max_energy",
			"value": 0.05,
			"text": "次の釣行で最大体力 +5%",
		}
		var preview := PlayerProgress.cooking_exp_preview(fish_id, "shark_tatsuta")
		var total_exp := int(preview.get("total_exp", 0))
		PlayerProgress.exp = maxi(0, PlayerProgress.exp_to_next_level() - total_exp)
		var screen := await _mount_cooking_screen(false)
		if not _expect_eq(String(screen.get("_selected_fish_id")), fish_id, "%s should be selected from shark-only stock." % fish_id):
			return false
		if not _expect_eq(String(screen.get("_selected_recipe_id")), "shark_tatsuta", "%s should initially select shark_tatsuta." % fish_id):
			return false
		if not _press_named_button(screen, "CookButton", "%s shark cook transition" % fish_id):
			return false
		await get_tree().create_timer(0.15).timeout
		if not _expect_reward_state(screen, "MEAL_RESULT", "%s shark meal result" % fish_id):
			return false
		if not _expect_eq(PlayerProgress.fish_count(fish_id), 0, "%s shark cooking should consume one fish." % fish_id):
			return false
		if not _expect_eq(PlayerProgress.level, 38, "%s shark cooking should cross Lv.37 -> 38." % fish_id):
			return false
		if not _expect_eq(String(PlayerProgress.pending_buff.get("recipe_id", "")), "shark_tatsuta", "%s should overwrite the pending meal effect." % fish_id):
			return false
		if not _press_named_button(screen, "RewardConfirmButton", "%s shark meal to EXP" % fish_id):
			return false
		await get_tree().create_timer(0.35).timeout
		if not _expect_reward_state(screen, "EXP_GAIN_LEVELUP", "%s shark EXP result" % fish_id):
			return false
		if not _press_named_button(screen, "RewardConfirmButton", "%s shark EXP to level-up" % fish_id):
			return false
		await get_tree().create_timer(0.35).timeout
		if not _expect_true(screen.preview_has_level_up_overlay(), "%s should open the Lv.38 callout." % fish_id):
			return false
		var unlock_title := _find_named(screen, "LevelUnlockTitle") as Label
		var unlock_body := _find_named(screen, "LevelUnlockBody") as Label
		if not _expect_true(unlock_title != null and unlock_title.text == "大型サメに挑戦可能！", "%s should show the large-shark title." % fish_id):
			return false
		if not _expect_true(unlock_body != null and unlock_body.text.contains("好物の餌魚") and unlock_body.text.contains("シュモクザメ／ホオジロザメ"), "%s should preserve the favorite-bait condition." % fish_id):
			return false
		if not _press_named_button(screen, "LevelUpConfirmButton", "%s shark level-up to status" % fish_id):
			return false
		await get_tree().create_timer(0.25).timeout
		if not _expect_true(screen.preview_has_status_overlay(), "%s should hand off to STATUS_SUMMARY." % fish_id):
			return false
		var status_meal_name := _find_named(screen, "StatusMealName") as Label
		if not _expect_true(status_meal_name != null, "%s status should expose the active meal name." % fish_id):
			return false
		if fish_id == "eporetto":
			if not _expect_eq(status_meal_name.text, "エポレットシャークの竜田揚げ", "epaulette status meal name should remain complete"):
				return false
			var meal_font := status_meal_name.get_theme_font("font")
			var meal_font_size := status_meal_name.get_theme_font_size("font_size")
			var needed_width := meal_font.get_string_size(
				status_meal_name.text,
				HORIZONTAL_ALIGNMENT_LEFT,
				-1.0,
				meal_font_size
			).x
			if not _expect_true(needed_width <= status_meal_name.size.x + 0.5, "epaulette status meal name should fit the frozen label width"):
				return false
		screen.queue_free()
		await _tick()
	return true


func _verify_unbounded_cooler_labels() -> bool:
	for fish_total in [19, 20, 21]:
		PlayerProgress.inventory = {"aji": fish_total}
		var screen := await _mount_cooking_screen()
		var prep_card := _find_named(screen, "PrepSummaryCardFish")
		if not _expect_true(
			prep_card != null and _find_label_containing(prep_card, "%d匹保管中" % fish_total) != null,
			"Cooking preparation summary should show truthful %d-fish storage text." % fish_total
		):
			return false
		if not _expect_true(_find_label_containing(prep_card, "/ 20") == null, "Cooking preparation summary must not show an unimplemented capacity."):
			return false
		screen.queue_free()
		await _tick()

		var status_panel := CookingStatusPanelScript.new()
		status_panel.theme = ThemeFactory.build_theme()
		_stage.add_child(status_panel)
		status_panel.show_summary()
		await _tick()
		var status_value := _find_named(status_panel, "StatusCoolerValue") as Label
		if not _expect_true(
			status_value != null and status_value.text == "%d匹保管中" % fish_total,
			"Cooking status summary should show truthful %d-fish storage text." % fish_total
		):
			return false
		if not _expect_true(not status_value.text.contains("/"), "Cooking status summary must not show an unimplemented capacity."):
			return false
		status_panel.queue_free()

		var reward_strip := CookingRewardStatusStripScript.new()
		reward_strip.theme = ThemeFactory.build_theme()
		_stage.add_child(reward_strip)
		reward_strip.refresh({"status_snapshot": {"fish_total": fish_total}})
		await _tick()
		var cooler_card := _find_named(reward_strip, "RewardStatusCoolerCard")
		if not _expect_true(
			cooler_card != null and _find_label_containing(cooler_card, "%d匹保管中" % fish_total) != null,
			"Cooking reward strip should show truthful %d-fish storage text." % fish_total
		):
			return false
		if not _expect_true(_find_label_containing(cooler_card, "/ 20") == null, "Cooking reward strip must not show an unimplemented capacity."):
			return false
		reward_strip.queue_free()
		await _tick()
	return true


func _mount_cooking_screen(suppress_level_overlay := true) -> Control:
	var screen := CookingScreen.new()
	screen.theme = ThemeFactory.build_theme()
	screen.configure({"suppress_level_overlay": suppress_level_overlay})
	screen.size = VIEWPORT_RECT.size
	screen.custom_minimum_size = VIEWPORT_RECT.size
	screen.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_stage.add_child(screen)
	await _tick()
	return screen


func _verify_close_one_shot_contracts() -> bool:
	var original_qa_deterministic: Variant = ScreenBaseScript._qa_deterministic
	ScreenBaseScript._qa_deterministic = false

	_seed_after_meal_state()
	var level_panel := await _mount_level_up_panel()
	if not await _verify_animated_close_one_shot(
		level_panel, "LevelUpConfirmButton", 0.16, "LEVEL_UP normal close"
	):
		return false

	_seed_after_meal_state()
	var status_panel := await _mount_status_panel()
	if not await _verify_animated_close_one_shot(
		status_panel, "StatusReturnButton", 0.12, "STATUS_SUMMARY normal close"
	):
		return false

	ScreenBaseScript._qa_deterministic = true
	_seed_after_meal_state()
	level_panel = await _mount_level_up_panel()
	if not await _verify_deterministic_close_one_shot(
		level_panel, "LevelUpConfirmButton", "LEVEL_UP deterministic close"
	):
		return false

	_seed_after_meal_state()
	status_panel = await _mount_status_panel()
	if not await _verify_deterministic_close_one_shot(
		status_panel, "StatusReturnButton", "STATUS_SUMMARY deterministic close"
	):
		return false

	ScreenBaseScript._qa_deterministic = original_qa_deterministic
	return true


func _mount_level_up_panel() -> Control:
	var panel := LevelUpPanelScript.new()
	panel.theme = ThemeFactory.build_theme()
	panel.size = VIEWPORT_RECT.size
	panel.custom_minimum_size = VIEWPORT_RECT.size
	_stage.add_child(panel)
	await _tick()
	panel.show_level_up(4, 5, _old_stats(), PlayerProgress.get_base_stats())
	return panel


func _mount_status_panel() -> Control:
	var panel := CookingStatusPanelScript.new()
	panel.theme = ThemeFactory.build_theme()
	panel.size = VIEWPORT_RECT.size
	panel.custom_minimum_size = VIEWPORT_RECT.size
	_stage.add_child(panel)
	await _tick()
	panel.show_summary()
	return panel


func _verify_animated_close_one_shot(
	panel: Control, button_name: String, close_duration: float, context: String
) -> bool:
	var closed_events: Array[String] = []
	var tree_exit_events: Array[String] = []
	panel.connect("closed", func() -> void: closed_events.append("closed"))
	panel.tree_exited.connect(func() -> void: tree_exit_events.append("tree_exited"))
	await get_tree().create_timer(0.45).timeout

	var button := _find_named(panel, button_name) as Button
	if not _expect_true(button != null, "%s should expose %s." % [context, button_name]):
		return false
	var tween_count_before := get_tree().get_processed_tweens().size()
	button.pressed.emit()
	var tween_count_after_first := get_tree().get_processed_tweens().size()
	panel.call("preview_accept")
	panel.call("_close")
	button.pressed.emit()
	var tween_count_after_repeats := get_tree().get_processed_tweens().size()

	if not _expect_eq(tween_count_after_first, tween_count_before + 1, "%s should create one close tween." % context):
		return false
	if not _expect_eq(tween_count_after_repeats, tween_count_after_first, "%s should not create another close tween." % context):
		return false
	if not _expect_true(bool(panel.get("_closing")), "%s should keep the close guard set." % context):
		return false
	if not _expect_eq(closed_events.size(), 0, "%s should emit only after the existing close duration." % context):
		return false

	await get_tree().create_timer(close_duration + 0.12).timeout
	await _tick()
	if not _expect_eq(closed_events.size(), 1, "%s should emit closed once." % context):
		return false
	if not _expect_eq(tree_exit_events.size(), 1, "%s should exit the tree once." % context):
		return false
	return _expect_true(not is_instance_valid(panel), "%s should free the panel once." % context)


func _verify_deterministic_close_one_shot(
	panel: Control, button_name: String, context: String
) -> bool:
	var closed_events: Array[String] = []
	var tree_exit_events: Array[String] = []
	panel.connect("closed", func() -> void: closed_events.append("closed"))
	panel.tree_exited.connect(func() -> void: tree_exit_events.append("tree_exited"))
	await _tick()

	var button := _find_named(panel, button_name) as Button
	if not _expect_true(button != null, "%s should expose %s." % [context, button_name]):
		return false
	var tween_count_before := get_tree().get_processed_tweens().size()
	panel.call("preview_accept")
	panel.call("_close")
	button.pressed.emit()
	var tween_count_after_repeats := get_tree().get_processed_tweens().size()

	if not _expect_eq(tween_count_after_repeats, tween_count_before, "%s should remain immediate without a close tween." % context):
		return false
	if not _expect_true(bool(panel.get("_closing")), "%s should keep the close guard set." % context):
		return false
	if not _expect_eq(closed_events.size(), 1, "%s should emit closed once in the same frame." % context):
		return false
	if not _expect_true(panel.is_queued_for_deletion(), "%s should queue one deferred free." % context):
		return false

	await _tick()
	if not _expect_eq(tree_exit_events.size(), 1, "%s should exit the tree once." % context):
		return false
	return _expect_true(not is_instance_valid(panel), "%s should free the panel once." % context)


func _tick() -> void:
	await get_tree().process_frame
	await get_tree().process_frame


func _expect_true(value: bool, message: String) -> bool:
	if value:
		return true
	push_error(message)
	get_tree().quit(1)
	return false


func _expect_eq(actual: Variant, expected: Variant, message: String) -> bool:
	if actual == expected:
		return true
	push_error("%s Expected %s, got %s." % [message, str(expected), str(actual)])
	get_tree().quit(1)
	return false


func _expect_reward_state(root: Node, expected_state: String, context: String) -> bool:
	if root.has_method("preview_has_reward_overlay_state") and root.preview_has_reward_overlay_state(expected_state):
		return true
	push_error("%s expected reward overlay state '%s'." % [context, expected_state])
	get_tree().quit(1)
	return false


func _expect_overlay_count(root: Node, script: Script, expected_count: int, context: String) -> bool:
	var actual_count := _count_nodes_with_script(root, script)
	if actual_count == expected_count:
		return true
	push_error("%s expected %d overlay(s), got %d." % [context, expected_count, actual_count])
	get_tree().quit(1)
	return false


func _count_nodes_with_script(node: Node, script: Script) -> int:
	var count := 1 if node.get_script() == script else 0
	for child in node.get_children():
		count += _count_nodes_with_script(child, script)
	return count


func _press_named_button(root: Node, button_name: String, context: String) -> bool:
	var node := _find_named(root, button_name)
	if node == null:
		push_error("%s expected button '%s'." % [context, button_name])
		get_tree().quit(1)
		return false
	if not (node is Button):
		push_error("%s node '%s' should be a Button." % [context, button_name])
		get_tree().quit(1)
		return false
	var button := node as Button
	if not button.is_visible_in_tree():
		push_error("%s button '%s' should be visible before press." % [context, button_name])
		get_tree().quit(1)
		return false
	if button.size.x <= 1.0 or button.size.y <= 1.0:
		push_error(
			"%s button '%s' should have a non-zero size before press, got %s."
			% [context, button_name, button.size]
		)
		get_tree().quit(1)
		return false
	var button_rect := button.get_global_rect()
	if not _stage_rect_contains(button_rect):
		push_error(
			"%s button '%s' should be fully inside the 1280x720 cooking stage, got %s."
			% [context, button_name, button_rect]
		)
		get_tree().quit(1)
		return false
	if button.disabled:
		push_error("%s button '%s' should be enabled before press." % [context, button_name])
		get_tree().quit(1)
		return false
	button.pressed.emit()
	return true


func _stage_rect_contains(rect: Rect2) -> bool:
	return (
		rect.position.x >= VIEWPORT_RECT.position.x
		and rect.position.y >= VIEWPORT_RECT.position.y
		and rect.end.x <= VIEWPORT_RECT.end.x
		and rect.end.y <= VIEWPORT_RECT.end.y
	)


func _find_named(node: Node, node_name: String) -> Node:
	if node.name == node_name:
		return node
	for child in node.get_children():
		var found := _find_named(child, node_name)
		if found != null:
			return found
	return null


func _find_label_containing(node: Node, text: String) -> Label:
	if node is Label and String((node as Label).text).contains(text):
		return node as Label
	for child in node.get_children():
		var found := _find_label_containing(child, text)
		if found != null:
			return found
	return null


func _seed_select_state() -> void:
	PlayerProgress.level = 4
	PlayerProgress.exp = 130
	PlayerProgress.money = 1250
	PlayerProgress.play_seconds = 12345.0
	PlayerProgress.inventory.clear()
	PlayerProgress.inventory["aji"] = 12
	PlayerProgress.inventory["saba"] = 2
	PlayerProgress.inventory["madai"] = 1
	PlayerProgress.inventory["kasago"] = 2
	PlayerProgress.inventory["hirame"] = 1
	PlayerProgress.inventory["kawahagi"] = 1
	PlayerProgress.eaten_recipes.clear()
	PlayerProgress.pending_buff = {}


func _seed_after_meal_state() -> void:
	PlayerProgress.level = 5
	PlayerProgress.exp = 20
	PlayerProgress.money = 1250
	PlayerProgress.play_seconds = 12345.0
	PlayerProgress.inventory.clear()
	PlayerProgress.inventory["aji"] = 3
	PlayerProgress.inventory["saba"] = 3
	PlayerProgress.inventory["kasago"] = 2
	PlayerProgress.inventory["mejina"] = 2
	PlayerProgress.pending_buff = {
		"recipe_id": "salt_grill",
		"name": "アジの塩焼き",
		"stat": "max_energy",
		"value": 0.05,
		"text": "次の釣行で最大体力 +5%",
	}


func _seed_exp_gain_state() -> void:
	PlayerProgress.level = 4
	PlayerProgress.exp = 120
	PlayerProgress.money = 1250
	PlayerProgress.play_seconds = 12345.0
	PlayerProgress.inventory.clear()
	PlayerProgress.inventory["aji"] = 4
	PlayerProgress.inventory["saba"] = 3
	PlayerProgress.inventory["kasago"] = 2
	PlayerProgress.inventory["mejina"] = 2
	PlayerProgress.eaten_recipes.clear()
	PlayerProgress.pending_buff = {
		"recipe_id": "salt_grill",
		"name": "アジの塩焼き",
		"stat": "max_energy",
		"value": 0.05,
		"text": "次の釣行で最大体力 +5%",
	}


func _fake_non_level_result() -> Dictionary:
	return {
		"ok": true,
		"dish_name": "アジの塩焼き",
		"base_exp": 20,
		"first_time": true,
		"first_bonus": 20,
		"total_exp": 40,
		"leveled_to": [],
		"buff": {
			"recipe_id": "salt_grill",
			"name": "アジの塩焼き",
			"stat": "max_energy",
			"value": 0.05,
			"text": "次の釣行で最大体力 +5%",
		},
	}


func _fake_level_result() -> Dictionary:
	return {
		"ok": true,
		"dish_name": "アジの塩焼き",
		"base_exp": 20,
		"first_time": true,
		"first_bonus": 20,
		"total_exp": 40,
		"leveled_to": [5],
		"buff": {
			"recipe_id": "salt_grill",
			"name": "アジの塩焼き",
			"stat": "max_energy",
			"value": 0.05,
			"text": "次の釣行で最大体力 +5%",
		},
	}


func _old_stats() -> Dictionary:
	return {
		"max_energy": 120.0,
		"reel_power": 7.3,
		"technique": 3,
		"focus": 3,
		"rod_name": "港の入門竿",
	}
