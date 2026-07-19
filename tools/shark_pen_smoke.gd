extends Node

var _failed := false


func _ready() -> void:
	_verify_shark_catch_storage_contract()
	_verify_shark_cooking_contract()
	_verify_feed_shark_loop()
	_verify_feed_shark_failure_paths()
	_verify_shark_raised_title()
	_verify_save_type_normalization()
	_verify_shark_boundary_rejections()
	_verify_legacy_shark_quest_rejected()

	if _failed:
		return
	print("shark_pen_smoke: ok")
	get_tree().quit(0)


func _verify_shark_catch_storage_contract() -> void:
	_seed_clean_progress()
	var first := PlayerProgress.record_catch("nekozame", 92.0, "danger_reef")
	_expect(bool(first.get("sent_to_shark_pen", false)), "first cookable shark should enter pen")
	_expect(not bool(first.get("stored_for_cooking", true)), "first cookable shark should not be cooking stock")
	_expect(bool(first.get("first_catch", false)), "first cookable shark should be marked first")
	_expect_eq(PlayerProgress.fish_count("nekozame"), 0, "first shark must not enter inventory")
	_expect_eq(int(PlayerProgress.caught_counts.get("nekozame", 0)), 1, "shark catch should update caught count")
	_expect_eq(int(PlayerProgress.shark_bonds.get("nekozame", -1)), 0, "shark catch should initialize bond")
	var duplicate := PlayerProgress.record_catch("nekozame", 93.0, "danger_reef")
	_expect(not bool(duplicate.get("sent_to_shark_pen", true)), "duplicate cookable shark should not enter pen")
	_expect(bool(duplicate.get("stored_for_cooking", false)), "duplicate cookable shark should become cooking stock")
	_expect(not bool(duplicate.get("first_catch", true)), "duplicate should not be marked first")
	_expect_eq(PlayerProgress.fish_count("nekozame"), 1, "duplicate cookable shark should enter inventory")
	var spot_counts: Dictionary = PlayerProgress.spot_caught_counts.get("danger_reef", {})
	_expect_eq(int(spot_counts.get("nekozame", 0)), 2, "both shark catches should update spot count")
	PlayerProgress._apply_save_data({"level": 30, "caught_counts": {"inuzame": 1}, "inventory": {}})
	var legacy_duplicate := PlayerProgress.record_catch("inuzame", 80.0, "danger_reef")
	_expect(bool(legacy_duplicate.get("stored_for_cooking", false)), "caught shark in old save should be duplicate")
	_expect_eq(PlayerProgress.fish_count("inuzame"), 1, "old-save duplicate should enter inventory")
	for protected_id in ["shumokuzame", "hohojirozame", "nushi_danger_reef", "megalodon"]:
		PlayerProgress.caught_counts[protected_id] = 1
		var protected_result := PlayerProgress.record_catch(protected_id, 500.0, "danger_reef")
		_expect(bool(protected_result.get("sent_to_shark_pen", false)), "%s should stay protected" % protected_id)
		_expect(not bool(protected_result.get("stored_for_cooking", true)), "%s must not become stock" % protected_id)
		_expect_eq(PlayerProgress.fish_count(protected_id), 0, "%s must not enter inventory" % protected_id)


func _verify_shark_cooking_contract() -> void:
	for difficulty_id in ["easy", "normal", "hard"]:
		_seed_clean_progress()
		PlayerProgress.difficulty_id = difficulty_id
		PlayerProgress.inventory["nekozame"] = 2
		var preview := PlayerProgress.cooking_exp_preview("nekozame", "shark_tatsuta")
		_expect(bool(preview.get("first_time", false)), "%s preview should include first-time bonus" % difficulty_id)
		_expect_eq(
			int(preview.get("total_exp", -1)),
			PlayerProgress.difficulty_adjusted_exp(GameData.recipe_exp("nekozame", "shark_tatsuta") * 2),
			"%s first-time preview should apply the existing 2x rule" % difficulty_id
		)
		var result := PlayerProgress.cook_and_eat("nekozame", "shark_tatsuta")
		_expect(bool(result.get("ok", false)), "%s shark tatsuta should cook" % difficulty_id)
		_expect_eq(int(result.get("total_exp", -1)), int(preview.get("total_exp", -2)), "%s preview should match actual" % difficulty_id)
		_expect_eq(PlayerProgress.fish_count("nekozame"), 1, "%s cooking should consume one shark" % difficulty_id)
		_expect_eq(String(PlayerProgress.pending_buff.get("stat", "")), "reel_power", "shark buff stat")
		_expect_eq(float(PlayerProgress.pending_buff.get("value", 0.0)), 0.12, "shark buff value")
		var repeat_preview := PlayerProgress.cooking_exp_preview("nekozame", "shark_tatsuta")
		_expect(not bool(repeat_preview.get("first_time", true)), "repeat preview should lose first bonus")
		var repeat_result := PlayerProgress.cook_and_eat("nekozame", "shark_tatsuta")
		_expect_eq(int(repeat_result.get("total_exp", -1)), int(repeat_preview.get("total_exp", -2)), "repeat preview should match actual")

	_seed_clean_progress()
	PlayerProgress.inventory = {"aji": 1, "nekozame": 1, "shumokuzame": 1}
	_expect(bool(PlayerProgress.cook_and_eat("aji", "salt_grill").get("ok", false)), "normal fish cooking should regress")
	_expect_eq(int(PlayerProgress.cooking_exp_preview("nekozame", "salt_grill").get("total_exp", -1)), 0, "normal recipe shark preview should reject")
	_expect(not bool(PlayerProgress.cook_and_eat("nekozame", "salt_grill").get("ok", false)), "normal recipe must reject cookable shark")
	_expect_eq(int(PlayerProgress.cooking_exp_preview("shumokuzame", "shark_tatsuta").get("total_exp", -1)), 0, "large shark preview should reject")
	_expect(not bool(PlayerProgress.cook_and_eat("shumokuzame", "shark_tatsuta").get("ok", false)), "large shark must reject tatsuta")


func _verify_feed_shark_loop() -> void:
	_seed_clean_progress()
	PlayerProgress.record_catch("nekozame", 92.0, "danger_reef")
	PlayerProgress.inventory["mahaze"] = 2
	var exp_before := PlayerProgress.exp
	var result := PlayerProgress.feed_shark("nekozame", "mahaze")
	_expect(bool(result.get("ok", false)), "feeding favorite fish should succeed")
	_expect(bool(result.get("favorite", false)), "mahaze should be a favorite for nekozame")
	_expect_eq(PlayerProgress.fish_count("mahaze"), 1, "feeding should consume one fish")
	_expect_eq(int(PlayerProgress.shark_bonds.get("nekozame", 0)), 8, "favorite feeding should add 8 bond")
	_expect_eq(int(result.get("exp_gain", 0)), 36, "favorite feeding should grant food_exp x2")
	_expect_eq(PlayerProgress.exp, exp_before + 36, "feeding EXP should be added to player")
	PlayerProgress.inventory["madai"] = 1
	var non_favorite := PlayerProgress.feed_shark("nekozame", "madai")
	_expect(bool(non_favorite.get("ok", false)), "feeding non-favorite fish should succeed")
	_expect(not bool(non_favorite.get("favorite", true)), "madai should not be favorite for nekozame")
	_expect_eq(int(non_favorite.get("bond_gain", 0)), 3, "non-favorite feeding should add 3 bond")
	var expected_non_favorite_exp := int(
		round(
			float(GameData.get_fish("madai").get("food_exp", 0))
			* GameData.SHARK_DEFAULT_EXP_MULTIPLIER
		)
	)
	_expect_eq(
		int(non_favorite.get("exp_gain", 0)),
		expected_non_favorite_exp,
		"non-favorite feeding should grant food_exp x1.5"
	)


func _verify_feed_shark_failure_paths() -> void:
	_seed_clean_progress()
	PlayerProgress.inventory["aji"] = 1
	var uncaught := PlayerProgress.feed_shark("nekozame", "aji")
	_expect(not bool(uncaught.get("ok", false)), "feeding uncaught shark should fail")
	PlayerProgress.record_catch("nekozame", 92.0, "danger_reef")
	var no_food := PlayerProgress.feed_shark("nekozame", "mahaze")
	_expect(not bool(no_food.get("ok", false)), "feeding unavailable fish should fail")
	PlayerProgress.inventory["inuzame"] = 1
	var shark_food := PlayerProgress.feed_shark("nekozame", "inuzame")
	_expect(not bool(shark_food.get("ok", false)), "feeding shark as food should fail")


func _verify_shark_raised_title() -> void:
	_seed_clean_progress()
	PlayerProgress.level = 30
	for shark_id in GameData.get_normal_shark_ids():
		PlayerProgress.caught_counts[shark_id] = 1
		PlayerProgress.shark_bonds[shark_id] = 100
	PlayerProgress.shark_bonds["inuzame"] = 92
	PlayerProgress.inventory["aji"] = 1
	PlayerProgress._remember_current_titles()
	var emitted_title_ids: Array[String] = []
	PlayerProgress.titles_earned.connect(
		func(title_ids: Array[String]) -> void:
			for title_id in title_ids:
				emitted_title_ids.append(title_id)
	)
	var result := PlayerProgress.feed_shark("inuzame", "aji")
	_expect(bool(result.get("ok", false)), "feeding last shark should succeed")
	_expect_eq(int(PlayerProgress.shark_bonds.get("inuzame", 0)), 100, "bond should clamp to 100")
	_expect(bool(result.get("completed", false)), "result should mark bond completion")
	_expect(Array(result.get("new_titles", [])).has("shark_raised_all"), "raising all sharks should award title")
	_expect(emitted_title_ids.has("shark_raised_all"), "title signal should emit shark_raised_all")


func _verify_save_type_normalization() -> void:
	PlayerProgress._apply_save_data(
		{
			"level": 30.0,
			"inventory": {
				"aji": 2.0,
				"nekozame": 3.0,
				"shumokuzame": 4.0,
				"nushi_danger_reef": 5.0,
				"megalodon": 6.0,
				"unknown_shark": 7.0,
			},
			"shark_bonds": {
				"nekozame": 8.0,
				"inuzame": 120.0,
				"nushi_danger_reef": 100.0,
			},
		}
	)
	_expect_eq(int(PlayerProgress.shark_bonds.get("nekozame", 0)), 8, "shark bond should normalize to int")
	_expect_eq(int(PlayerProgress.shark_bonds.get("inuzame", 0)), 100, "shark bond should clamp to 100")
	_expect(not PlayerProgress.shark_bonds.has("nushi_danger_reef"), "non-raiseable shark should not persist in bonds")
	_expect_eq(PlayerProgress.fish_count("aji"), 2, "normal fish inventory should persist")
	_expect_eq(PlayerProgress.fish_count("nekozame"), 3, "cookable shark inventory should persist")
	for removed_id in ["shumokuzame", "nushi_danger_reef", "megalodon", "unknown_shark"]:
		_expect(not PlayerProgress.inventory.has(removed_id), "%s should be removed from loaded inventory" % removed_id)


func _verify_shark_boundary_rejections() -> void:
	_seed_clean_progress()
	PlayerProgress.inventory["nekozame"] = 1
	_expect(not GameData.get_all_sellable_fish_ids().has("nekozame"), "shark should not be sellable")
	_expect(GameData.get_all_cookable_fish_ids().has("nekozame"), "cookable shark should be in cooking catalog")
	var sell_result := PlayerProgress.sell_fish("nekozame", 1)
	_expect(not bool(sell_result.get("ok", false)), "selling cookable shark should fail")
	_expect(not bool(PlayerProgress.sell_fish_batch({"nekozame": 1}).get("ok", false)), "batch selling shark should fail")
	PlayerProgress.caught_counts["inuzame"] = 1
	_expect(not bool(PlayerProgress.feed_shark("inuzame", "nekozame").get("ok", false)), "shark feed should reject shark stock")
	_expect(not bool(PlayerProgress.consume_fish_for_shark_lure("nekozame").get("ok", false)), "lure should reject shark stock")
	var cook_result := PlayerProgress.cook_and_eat("nekozame", "sashimi")
	_expect(not bool(cook_result.get("ok", false)), "non-special cooking should reject shark stock")
	_expect_eq(PlayerProgress.fish_count("nekozame"), 1, "all rejection paths should preserve shark stock")


func _verify_legacy_shark_quest_rejected() -> void:
	_seed_clean_progress()
	PlayerProgress.inventory["nekozame"] = 1
	PlayerProgress._apply_save_data(
		{
			"level": 30,
			"inventory": {"nekozame": 1},
			"owned_boats": ["skiff", "offshore_boat", "bluewater_boat"],
			"quest_board": [
				{
					"template_id": "bulk_common",
					"kind": "delivery",
					"fish_id": "nekozame",
					"count": 1,
					"reward_money": 1000,
					"text": "ネコザメを1匹届けてほしい",
				},
			],
		}
	)
	_expect_eq(PlayerProgress.quest_board.size(), 3, "legacy shark quest should be removed and refilled")
	for quest in PlayerProgress.quest_board:
		_expect(
			String(quest.get("fish_id", "")) != "nekozame",
			"repaired quest board should not retain a shark target"
		)
	_expect_eq(PlayerProgress.fish_count("nekozame"), 1, "quest repair should not consume old shark stock")
	PlayerProgress.quest_board = [{
		"template_id": "bulk_common",
		"kind": "delivery",
		"fish_id": "nekozame",
		"count": 1,
		"reward_money": 1000,
		"text": "ネコザメを1匹届けてほしい",
	}]
	var direct_result := PlayerProgress.deliver_quest(0)
	_expect(not bool(direct_result.get("ok", false)), "direct shark delivery should fail")
	_expect_eq(PlayerProgress.fish_count("nekozame"), 1, "direct shark delivery should not consume inventory")


func _seed_clean_progress() -> void:
	PlayerProgress.level = 30
	PlayerProgress.exp = 0
	PlayerProgress.difficulty_id = GameData.DEFAULT_DIFFICULTY_ID
	PlayerProgress.money = 500
	PlayerProgress.inventory = {}
	PlayerProgress.caught_counts = {}
	PlayerProgress.spot_caught_counts = {}
	PlayerProgress.best_sizes = {}
	PlayerProgress.eaten_recipes = {}
	PlayerProgress.quest_board = []
	PlayerProgress.quest_completed_count = 0
	PlayerProgress.sea_chart_fragments = 3
	PlayerProgress.shark_bonds = {}
	PlayerProgress._remember_current_titles()


func _expect(condition: bool, message: String) -> void:
	if condition or _failed:
		return
	_failed = true
	push_error(message)
	get_tree().quit(1)


func _expect_eq(actual: Variant, expected: Variant, message: String) -> void:
	_expect(actual == expected, "%s: expected %s, got %s" % [message, str(expected), str(actual)])
