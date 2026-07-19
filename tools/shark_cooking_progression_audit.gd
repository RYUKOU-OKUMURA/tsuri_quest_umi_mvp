extends Node

const AuditTablePrinter = preload("res://tools/audit_table_printer.gd")

const COHORT_SIZE := 100
const CATCHES_PER_SESSION := 8
const START_LEVEL := 30
const LARGE_SHARK_LEVEL := 38
const RECIPE_ID := "shark_tatsuta"
const EXPECTED_COOKABLE_SHARK_IDS: Array[String] = [
	"nekozame", "inuzame", "dochizame", "hoshizame",
	"eporetto", "darumazame", "fujikujira",
]
const EXCLUDED_SHARK_IDS: Array[String] = [
	"shumokuzame", "hohojirozame", "nushi_danger_reef", "megalodon",
]

var _failed := false
var _encounter_weights_by_level: Dictionary = {}


func _ready() -> void:
	_audit_catalog_contract()
	_audit_collection_contract()
	_audit_level_unlock_callouts()
	_audit_difficulty_exp()
	_audit_progression()
	if _failed:
		get_tree().quit(1)
		return
	print("shark_cooking_progression_audit: ok")
	get_tree().quit(0)


func _audit_catalog_contract() -> void:
	_expect_eq(GameData.get_cookable_shark_ids(), EXPECTED_COOKABLE_SHARK_IDS, "cookable shark ids")
	for fish_id in EXPECTED_COOKABLE_SHARK_IDS:
		var fish := GameData.get_fish(fish_id)
		_expect(bool(fish.get("shark_cookable", false)), "%s should be explicitly shark_cookable" % fish_id)
		_expect(GameData.is_cookable_shark_id(fish_id), "%s should pass cookable shark predicate" % fish_id)
	for fish_id in EXCLUDED_SHARK_IDS:
		_expect(not GameData.is_cookable_shark_id(fish_id), "%s must remain cooking-excluded" % fish_id)

	var recipe := GameData.get_recipe(RECIPE_ID)
	_expect_eq(String(recipe.get("id", "")), RECIPE_ID, "recipe id")
	_expect_eq(int(recipe.get("unlock_level", 0)), 30, "recipe unlock level")
	_expect(bool(recipe.get("shark_only", false)), "recipe should be shark_only")
	_expect_eq(Array(recipe.get("allowed_fish", [])), EXPECTED_COOKABLE_SHARK_IDS, "recipe allowed fish")
	_expect_eq(float(recipe.get("exp_multiplier", 0.0)), 0.25, "recipe calibrated exp multiplier")
	_expect_eq(String(recipe.get("buff_stat", "")), "reel_power", "recipe buff stat")
	_expect_eq(float(recipe.get("buff_value", 0.0)), 0.12, "recipe buff value")

	for recipe_id_variant in GameData.RECIPES.keys():
		var recipe_id := String(recipe_id_variant)
		if recipe_id == RECIPE_ID:
			continue
		var existing_recipe := GameData.get_recipe(recipe_id)
		for fish_id in EXPECTED_COOKABLE_SHARK_IDS:
			_expect(
				not Array(existing_recipe.get("allowed_fish", [])).has(fish_id),
				"%s must not admit cookable shark %s" % [recipe_id, fish_id]
			)


func _audit_collection_contract() -> void:
	var inventory_ids := GameData.get_all_inventory_fish_ids()
	var sellable_ids := GameData.get_all_sellable_fish_ids()
	var cookable_ids := GameData.get_all_cookable_fish_ids()
	for fish_id in EXPECTED_COOKABLE_SHARK_IDS:
		_expect(inventory_ids.has(fish_id), "%s should belong to inventory domain" % fish_id)
		_expect(cookable_ids.has(fish_id), "%s should belong to cookable domain" % fish_id)
		_expect(not sellable_ids.has(fish_id), "%s must not belong to sellable domain" % fish_id)
	for fish_id in EXCLUDED_SHARK_IDS:
		_expect(not inventory_ids.has(fish_id), "%s must not belong to inventory domain" % fish_id)
		_expect(not sellable_ids.has(fish_id), "%s must not belong to sellable domain" % fish_id)
		_expect(not cookable_ids.has(fish_id), "%s must not belong to cookable domain" % fish_id)

	var fixture := {"aji": 2, "nekozame": 3, "fujikujira": 1, "megalodon": 9, "unknown": 99}
	_expect_eq(GameData.inventory_fish_total(fixture), 6, "inventory total")
	_expect_eq(GameData.inventory_sellable_fish_total(fixture), 2, "sellable total")
	_expect_eq(GameData.inventory_cookable_shark_total(fixture), 4, "cookable shark total")


func _audit_level_unlock_callouts() -> void:
	_expect(GameData.level_unlock_callouts(37, 38).map(_callout_id) == ["large_sharks"], "Lv37->38 callout")
	_expect(GameData.level_unlock_callouts(38, 39).is_empty(), "Lv38 start should not repeat callout")
	_expect(
		GameData.level_unlock_callouts(4, 38).map(_callout_id) == ["harbor_boss", "large_sharks"],
		"multi-level crossing should retain both callouts in level order"
	)


func _audit_difficulty_exp() -> void:
	var rows: Array[Array] = []
	for fish_id in EXPECTED_COOKABLE_SHARK_IDS:
		var base_exp := GameData.recipe_exp(fish_id, RECIPE_ID)
		var row: Array = [fish_id]
		for difficulty_id in GameData.DIFFICULTY_ORDER:
			var multiplier := float(GameData.DIFFICULTIES[difficulty_id].get("exp_multiplier", 1.0))
			row.append(int(round(float(base_exp) * multiplier)))
		rows.append(row)
	AuditTablePrinter.print_table(
		"shark_cooking_progression_audit: recipe EXP by difficulty",
		["Fish", "Easy", "Normal", "Hard"],
		rows
	)


func _audit_progression() -> void:
	var baseline_38: Array[int] = []
	var cooking_38: Array[int] = []
	var baseline_50: Array[int] = []
	var cooking_50: Array[int] = []
	for seed_value in range(COHORT_SIZE):
		var baseline := _simulate_route(seed_value, false)
		var cooking := _simulate_route(seed_value, true)
		baseline_38.append(int(baseline["sessions_to_38"]))
		cooking_38.append(int(cooking["sessions_to_38"]))
		baseline_50.append(int(baseline["sessions_to_50"]))
		cooking_50.append(int(cooking["sessions_to_50"]))

	var baseline_38_stats := _stats(baseline_38)
	var cooking_38_stats := _stats(cooking_38)
	var baseline_50_stats := _stats(baseline_50)
	var cooking_50_stats := _stats(cooking_50)
	var reduction := (
		(float(baseline_38_stats["median"]) - float(cooking_38_stats["median"]))
		/ float(baseline_38_stats["median"])
	)
	AuditTablePrinter.print_table(
		"shark_cooking_progression_audit: deterministic 100-seed progression",
		["Route", "Target", "Median", "P25", "P75", "Min", "Max"],
		[
			_stats_row("current", "Lv38", baseline_38_stats),
			_stats_row("shark cooking", "Lv38", cooking_38_stats),
			_stats_row("current", "Lv50", baseline_50_stats),
			_stats_row("shark cooking", "Lv50", cooking_50_stats),
		]
	)
	print("Lv30->38 median reduction: %.1f%%" % (reduction * 100.0))
	_expect(reduction >= 0.20 and reduction <= 0.35, "Lv30->38 median reduction must be 20-35%%, got %.1f%%" % (reduction * 100.0))
	_expect(
		float(cooking_50_stats["median"]) >= 50.0 and float(cooking_50_stats["median"]) <= 70.0,
		"shark cooking Lv30->50 median should remain 50-70 sessions"
	)


func _simulate_route(seed_value: int, cook_duplicate_sharks: bool) -> Dictionary:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value
	var state := {
		"level": START_LEVEL,
		"exp": 0,
		"caught_sharks": {},
		"shark_bonds": {},
		"held_normal_fish": [],
		"eaten_sharks": {},
	}
	var sessions := 0
	var sessions_to_38 := 0
	while int(state["level"]) < GameData.MAX_LEVEL:
		sessions += 1
		var session_normal_fish: Array[String] = []
		var duplicate_cookable_sharks: Array[String] = []
		for catch_index in range(CATCHES_PER_SESSION):
			var weights := _encounter_weights_for_level(int(state["level"]))
			var fish_id := _pick_weighted(weights, rng.randf())
			var fish := GameData.get_fish(fish_id)
			if bool(fish.get("shark", false)):
				var caught_sharks: Dictionary = state["caught_sharks"]
				if not caught_sharks.has(fish_id):
					caught_sharks[fish_id] = true
					Dictionary(state["shark_bonds"])[fish_id] = 0
				elif cook_duplicate_sharks and GameData.is_cookable_shark_id(fish_id):
					duplicate_cookable_sharks.append(fish_id)
			else:
				session_normal_fish.append(fish_id)

		var held: Array = state["held_normal_fish"]
		held.append_array(session_normal_fish)
		if not Dictionary(state["caught_sharks"]).is_empty():
			for fish_id_variant in held:
				_feed_normal_fish(state, String(fish_id_variant))
			held.clear()
		for fish_id in duplicate_cookable_sharks:
			_cook_shark(state, fish_id)

		if sessions_to_38 == 0 and int(state["level"]) >= LARGE_SHARK_LEVEL:
			sessions_to_38 = sessions
		_expect(sessions < 500, "simulation should reach Lv50 within 500 sessions")
		if sessions >= 500:
			break
	return {"sessions_to_38": sessions_to_38, "sessions_to_50": sessions}


func _encounter_weights_for_level(level_value: int) -> Dictionary:
	if not _encounter_weights_by_level.has(level_value):
		_encounter_weights_by_level[level_value] = GameData.encounter_weights(
			level_value, "danger_reef", "nomase", "sunny_calm", {}, "daytime"
		)
	return _encounter_weights_by_level[level_value]


func _feed_normal_fish(state: Dictionary, fish_id: String) -> void:
	var fish := GameData.get_fish(fish_id)
	var target_shark_id := _feed_target(state, fish)
	_expect(not target_shark_id.is_empty(), "feeding requires a caught shark")
	if target_shark_id.is_empty():
		return
	var favorite := GameData.is_favorite_food(target_shark_id, fish)
	var multiplier := GameData.SHARK_FAVORITE_EXP_MULTIPLIER if favorite else GameData.SHARK_DEFAULT_EXP_MULTIPLIER
	var bond_gain := GameData.SHARK_FAVORITE_BOND_GAIN if favorite else GameData.SHARK_DEFAULT_BOND_GAIN
	var bonds: Dictionary = state["shark_bonds"]
	bonds[target_shark_id] = mini(100, int(bonds.get(target_shark_id, 0)) + bond_gain)
	_add_exp(state, int(round(float(fish.get("food_exp", 0)) * multiplier)))


func _feed_target(state: Dictionary, fish: Dictionary) -> String:
	var caught: Dictionary = state["caught_sharks"]
	var bonds: Dictionary = state["shark_bonds"]
	var favorites: Array[String] = []
	var all_caught: Array[String] = []
	for shark_id in GameData.get_raiseable_shark_ids():
		if not caught.has(shark_id):
			continue
		all_caught.append(shark_id)
		if GameData.is_favorite_food(shark_id, fish):
			favorites.append(shark_id)
	var candidates := favorites if not favorites.is_empty() else all_caught
	var target := ""
	var lowest_bond := 101
	for shark_id in candidates:
		var bond := int(bonds.get(shark_id, 0))
		if bond < lowest_bond:
			lowest_bond = bond
			target = shark_id
	return target


func _cook_shark(state: Dictionary, fish_id: String) -> void:
	var eaten: Dictionary = state["eaten_sharks"]
	var first_time := not eaten.has(fish_id)
	eaten[fish_id] = true
	var exp_gain := GameData.recipe_exp(fish_id, RECIPE_ID)
	_add_exp(state, exp_gain * 2 if first_time else exp_gain)


func _add_exp(state: Dictionary, amount: int) -> void:
	state["exp"] = int(state["exp"]) + amount
	while int(state["level"]) < GameData.MAX_LEVEL:
		var required := int(PlayerProgress.EXP_REQUIREMENTS[int(state["level"])])
		if int(state["exp"]) < required:
			break
		state["exp"] = int(state["exp"]) - required
		state["level"] = int(state["level"]) + 1
	if int(state["level"]) >= GameData.MAX_LEVEL:
		state["exp"] = 0


func _pick_weighted(weights: Dictionary, uniform: float) -> String:
	var total := 0.0
	for fish_id_variant in weights.keys():
		total += float(weights[fish_id_variant])
	_expect(total > 0.0, "encounter table should not be empty")
	var target := clampf(uniform, 0.0, 1.0) * total
	var running := 0.0
	for fish_id_variant in weights.keys():
		var fish_id := String(fish_id_variant)
		running += float(weights[fish_id_variant])
		if target <= running:
			return fish_id
	return String(weights.keys().back())


func _stats(values: Array[int]) -> Dictionary:
	var sorted := values.duplicate()
	sorted.sort()
	return {
		"median": _percentile(sorted, 0.50),
		"p25": _percentile(sorted, 0.25),
		"p75": _percentile(sorted, 0.75),
		"min": sorted.front(),
		"max": sorted.back(),
	}


func _percentile(sorted: Array[int], fraction: float) -> float:
	var position := fraction * float(sorted.size() - 1)
	var lower := int(floor(position))
	var upper := int(ceil(position))
	return lerpf(float(sorted[lower]), float(sorted[upper]), position - float(lower))


func _stats_row(route: String, target: String, stats: Dictionary) -> Array:
	return [
		route, target, "%.1f" % float(stats["median"]), "%.1f" % float(stats["p25"]),
		"%.1f" % float(stats["p75"]), int(stats["min"]), int(stats["max"]),
	]


func _callout_id(callout: Dictionary) -> String:
	return String(callout.get("id", ""))


func _expect(condition: bool, message: String) -> void:
	if condition:
		return
	_failed = true
	push_error("shark_cooking_progression_audit: %s" % message)


func _expect_eq(actual: Variant, expected: Variant, label: String) -> void:
	_expect(actual == expected, "%s expected %s, got %s" % [label, str(expected), str(actual)])
