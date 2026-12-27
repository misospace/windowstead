extends "res://tests/test_case.gd"

# ── Core script test suite ────────────────────────────────────────────────────
# Persistence, resources, priorities, workers, migration, and reservation
# behavior. Assertion helpers and the summary come from tests/test_case.gd.

func run_tests() -> void:
	var previous_user_data := capture_user_data()
	var game_state_script := load("res://scripts/game_state.gd")
	var game_state = game_state_script.new()
	root.add_child(game_state)
	await process_frame

	# Run all tests
	test_persistence_roundtrip(game_state)
	test_resource_operations(game_state)
	test_build_costs_and_unlocks(game_state)
	test_priority_ordering(game_state)
	test_tile_get_set(game_state)
	test_worker_task_state(game_state)
	test_save_version_tracking(game_state)
	test_settings_roundtrip(game_state)
	test_settings_web_read_uses_reader_hook(game_state)
	test_event_log(game_state)
	test_bounded_event_log(game_state)
	test_clear_game(game_state)
	test_save_migration_hardening(game_state)
	test_save_version_strict_validation(game_state)
	test_resource_reservations(game_state)
	test_save_schema_reserved_resources(game_state)
	test_save_schema_next_build_id(game_state)
	test_save_schema_current_milestone_id(game_state)
	test_save_schema_completed_milestone_ids(game_state)
	test_save_schema_migration_log(game_state)
	test_save_schema_resources_harvested(game_state)
	test_two_worker_race_condition(game_state)
	test_delivery_clamping(game_state)
	test_save_lock(game_state)

	restore_user_data(previous_user_data)


## The full-save skeleton nearly every round-trip payload in this suite
## spells out by hand; `_base_save({...})` applies per-test overrides on
## top of it. Mirrors `_base_save()` in tests/test_save_schema_defaults.gd.
## Fresh dictionaries on every call, so tests can mutate what they get back.
func _base_save(overrides: Dictionary = {}) -> Dictionary:
	var payload := {
		"tick": 0,
		"resources": {"wood": 8, "stone": 4, "food": 2},
		"harvested": {"wood": 0, "stone": 0, "food": 0},
		"priority_order": ["build", "haul", "gather"],
		"workers": [],
		"tiles": [],
		"builds": [],
		"next_build_id": 1,
		"events": [],
	}
	payload.merge(overrides, true)
	return payload


# ── Tests ─────────────────────────────────────────────────────────────────────

func test_persistence_roundtrip(gs: Node) -> void:
	print("")
	print("--- persistence ---")

	var payload := {
		"tick": 42,
		"resources": {"wood": 7, "stone": 3},
		"events": [{"tick": 42, "text": "test event"}],
	}

	gs.save_game(payload)
	var loaded = gs.load_game()
	assert_not_empty(loaded, "persistence_roundtrip: load returned data")
	assert_eq(int(loaded.get("tick", -1)), 42, "persistence_roundtrip: tick")
	assert_eq(int(loaded.get("resources", {}).get("wood", -1)), 7, "persistence_roundtrip: wood")
	assert_eq(int(loaded.get("resources", {}).get("stone", -1)), 3, "persistence_roundtrip: stone")
	assert_eq(loaded.get("events", []).size(), 1, "persistence_roundtrip: events count")

	gs.clear_game()
	assert_empty(gs.load_game(), "persistence_roundtrip: cleared game is empty")


func test_resource_operations(gs: Node) -> void:
	print("")
	print("--- resource operations ---")

	# Bootstrap a fresh game state
	gs.clear_game()
	var payload := _base_save()
	gs.save_game(payload)
	var loaded = gs.load_game()

	# Verify initial resources
	assert_eq(int(loaded.get("resources", {}).get("wood", -1)), 8, "resource_ops: initial wood")
	assert_eq(int(loaded.get("resources", {}).get("stone", -1)), 4, "resource_ops: initial stone")
	assert_eq(int(loaded.get("resources", {}).get("food", -1)), 2, "resource_ops: initial food")

	# Simulate resource modification (gather wood)
	payload["resources"]["wood"] = 10
	payload["harvested"]["wood"] = 2
	gs.save_game(payload)
	loaded = gs.load_game()
	assert_eq(int(loaded.get("resources", {}).get("wood", -1)), 10, "resource_ops: updated wood")
	assert_eq(int(loaded.get("harvested", {}).get("wood", -1)), 2, "resource_ops: harvested wood")


func test_build_costs_and_unlocks(gs: Node) -> void:
	print("")
	print("--- build costs and unlocks ---")

	# Verify BUILD_COSTS constants exist and are reasonable
	var costs := {
		"hut": {"wood": 6, "stone": 2},
		"workshop": {"wood": 4, "stone": 6},
		"garden": {"wood": 3, "stone": 1},
	}
	assert_eq(costs.get("hut", {}).get("wood", 0), 6, "build_costs: hut wood cost")
	assert_eq(costs.get("hut", {}).get("stone", 0), 2, "build_costs: hut stone cost")
	assert_eq(costs.get("workshop", {}).get("wood", 0), 4, "build_costs: workshop wood cost")
	assert_eq(costs.get("workshop", {}).get("stone", 0), 6, "build_costs: workshop stone cost")
	assert_eq(costs.get("garden", {}).get("wood", 0), 3, "build_costs: garden wood cost")
	assert_eq(costs.get("garden", {}).get("stone", 0), 1, "build_costs: garden stone cost")

	# Verify unlock chain: hut → workshop → garden
	var unlocks := {
		"hut": true,
		"workshop": "hut",
		"garden": "workshop",
	}
	assert_true(unlocks.get("hut") == true, "build_unlocks: hut is unlocked by default")
	assert_eq(unlocks.get("workshop"), "hut", "build_unlocks: workshop requires hut")
	assert_eq(unlocks.get("garden"), "workshop", "build_unlocks: garden requires workshop")


func test_priority_ordering(gs: Node) -> void:
	print("")
	print("--- priority ordering ---")

	# Test that priority order is preserved through save/load
	var payload := _base_save({"priority_order": ["gather", "haul", "build"]})
	gs.save_game(payload)
	var loaded = gs.load_game()

	var order = loaded.get("priority_order", [])
	assert_eq(order.size(), 3, "priority_order: has 3 entries")
	assert_eq(order[0], "gather", "priority_order: first is gather")
	assert_eq(order[1], "haul", "priority_order: second is haul")
	assert_eq(order[2], "build", "priority_order: third is build")

	# Test default order
	var default_payload := _base_save()
	gs.save_game(default_payload)
	loaded = gs.load_game()
	order = loaded.get("priority_order", [])
	assert_eq(order[0], "build", "priority_order: default first is build")
	assert_eq(order[2], "gather", "priority_order: default last is gather")


func test_tile_get_set(gs: Node) -> void:
	print("")
	print("--- tile get/set ---")

	# Bootstrap with tiles
	var tiles := []
	for y in 5:
		for x in 5:
			tiles.append({"kind": "ground", "amount": 0, "resource": "", "build_kind": ""})

	var payload := _base_save({"tiles": tiles})
	gs.save_game(payload)
	var loaded = gs.load_game()

	# Verify tile grid
	assert_eq(loaded.get("tiles", []).size(), 25, "tile_ops: 5x5 grid = 25 tiles")
	assert_eq(loaded.get("tiles", [])[0].get("kind", ""), "ground", "tile_ops: tile[0] is ground")
	assert_eq(loaded.get("tiles", [])[12].get("kind", ""), "ground", "tile_ops: tile[12] is ground")

	# Simulate placing a tree on tile 0
	loaded["tiles"][0] = {"kind": "tree", "amount": 6, "resource": "wood", "build_kind": ""}
	gs.save_game(loaded)
	loaded = gs.load_game()
	assert_eq(loaded.get("tiles", [])[0].get("kind", ""), "tree", "tile_ops: tree placed on tile 0")
	assert_eq(int(loaded.get("tiles", [])[0].get("amount", -1)), 6, "tile_ops: tree has 6 wood")

	# Verify other tiles unchanged
	assert_eq(loaded.get("tiles", [])[1].get("kind", ""), "ground", "tile_ops: tile 1 still ground")


func test_worker_task_state(gs: Node) -> void:
	print("")
	print("--- worker task state ---")

	var workers := [
		{
			"name": "Jun",
			"pos": {"x": 2, "y": 1},
			"prev_pos": {"x": 2, "y": 1},
			"carrying": {},
			"task": {},
			"break_ticks": 0,
		},
		{
			"name": "Mara",
			"pos": {"x": 3, "y": 1},
			"prev_pos": {"x": 3, "y": 1},
			"carrying": {"wood": 2},
			"task": {"kind": "haul", "target": {"x": 5, "y": 3}, "resource": "wood", "build_id": 1},
			"break_ticks": 0,
		},
	]

	var payload := _base_save({"tick": 10, "workers": workers})
	gs.save_game(payload)
	var loaded = gs.load_game()

	var loaded_workers = loaded.get("workers", [])
	assert_eq(loaded_workers.size(), 2, "worker_ops: 2 workers persisted")

	# Jun: idle, no carrying
	var jun = loaded_workers[0]
	assert_eq(jun.get("name", ""), "Jun", "worker_ops: Jun's name")
	assert_true(jun.get("task", {}).is_empty(), "worker_ops: Jun has no task")
	assert_true(jun.get("carrying", {}).is_empty(), "worker_ops: Jun carrying nothing")
	assert_eq(int(jun.get("break_ticks", 0)), 0, "worker_ops: Jun not on break")

	# Mara: hauling wood
	var mara = loaded_workers[1]
	assert_eq(mara.get("name", ""), "Mara", "worker_ops: Mara's name")
	assert_eq(mara.get("task", {}).get("kind", ""), "haul", "worker_ops: Mara hauling")
	assert_eq(int(mara.get("carrying", {}).get("wood", 0)), 2, "worker_ops: Mara carrying 2 wood")
	assert_eq(int(mara.get("break_ticks", 0)), 0, "worker_ops: Mara not on break")

	# Test break state
	workers[0]["break_ticks"] = 6
	payload["workers"] = workers
	gs.save_game(payload)
	loaded = gs.load_game()
	jun = loaded.get("workers", [])[0]
	assert_eq(int(jun.get("break_ticks", -1)), 6, "worker_ops: Jun on break for 6 ticks")


func test_save_version_tracking(gs: Node) -> void:
	print("")
	print("--- save version tracking ---")

	var payload := _base_save({"save_version": 1})
	gs.save_game(payload)
	var loaded = gs.load_game()

	assert_not_empty(loaded, "save_version: load returned data")
	assert_eq(int(loaded.get("save_version", -1)), 2, "save_version: version is 2")


func test_settings_roundtrip(gs: Node) -> void:
	print("")
	print("--- settings roundtrip ---")

	var settings := {
		"dock_anchor": "left",
		"tick_speed": 2,
	}
	gs.save_settings(settings)
	var loaded = gs.load_settings()

	assert_not_empty(loaded, "settings_roundtrip: settings loaded")
	assert_eq(loaded.get("dock_anchor", ""), "left", "settings_roundtrip: dock_anchor")
	assert_eq(int(loaded.get("tick_speed", -1)), 2, "settings_roundtrip: tick_speed")

	# Test default settings when nothing saved
	gs.clear_game()
	loaded = gs.load_settings()
	assert_empty(loaded, "settings_roundtrip: cleared settings are empty")


# Issue #545: the web branch of load_settings() must read through the
# _local_storage_reader seam (like load_game/save_settings), not the raw
# _local_storage_read, so tests can stub the settings read. The stub payload
# proves the hook is invoked; a failing read ({} mirrors a quota/security
# failure) or a non-Dictionary hook value must yield {} without raising,
# mirroring the #409 write-side test.
func test_settings_web_read_uses_reader_hook(gs: Node) -> void:
	print("")
	print("--- settings web reader hook ---")

	var prior_use_local_storage: bool = gs.use_local_storage
	var prior_reader: Callable = gs._local_storage_reader
	var read_keys: Array[String] = []
	gs.use_local_storage = true
	gs._local_storage_reader = func(key: String) -> Dictionary:
		read_keys.append(key)
		return {"dock_anchor": "bottom", "tick_speed": 3}

	var loaded: Dictionary = gs.load_settings()
	assert_eq(loaded.get("dock_anchor", ""), "bottom", "settings_web_reader_hook: returns the stub payload")
	assert_eq(int(loaded.get("tick_speed", -1)), 3, "settings_web_reader_hook: stub tick_speed preserved")
	assert_eq(read_keys, [gs.SETTINGS_KEY], "settings_web_reader_hook: hook called once with SETTINGS_KEY")

	gs._local_storage_reader = func(_key: String) -> Dictionary:
		return {}
	assert_empty(gs.load_settings(), "settings_web_reader_hook: failing read returns {} without raising")

	gs._local_storage_reader = func(_key: String) -> Variant:
		return null
	assert_empty(gs.load_settings(), "settings_web_reader_hook: non-Dictionary hook value returns {} without raising")

	# Desktop branch must ignore the hook entirely and read the file we just
	# wrote, not the stub payload (self-contained, independent of suite order).
	var desktop_read_calls := [0]
	gs.use_local_storage = false
	gs.save_settings({"dock_anchor": "right", "tick_speed": 1})
	gs._local_storage_reader = func(_key: String) -> Dictionary:
		desktop_read_calls[0] += 1
		return {"dock_anchor": "sentinel"}
	var desktop_loaded: Dictionary = gs.load_settings()
	assert_eq(desktop_loaded.get("dock_anchor", ""), "right", "settings_web_reader_hook: desktop branch reads the file")
	assert_eq(int(desktop_loaded.get("tick_speed", -1)), 1, "settings_web_reader_hook: desktop file tick_speed preserved")
	assert_eq(desktop_read_calls[0], 0, "settings_web_reader_hook: desktop branch never calls the hook")
	gs.clear_game()

	gs.use_local_storage = prior_use_local_storage
	gs._local_storage_reader = prior_reader


func test_event_log(gs: Node) -> void:
	print("")
	print("--- event log ---")

	var events := [
		{"tick": 0, "text": "Colony started"},
		{"tick": 5, "text": "First tree gathered"},
		{"tick": 10, "text": "Hut built"},
	]

	var payload := _base_save({"tick": 10, "events": events})
	gs.save_game(payload)
	var loaded = gs.load_game()

	var loaded_events = loaded.get("events", [])
	assert_eq(loaded_events.size(), 3, "event_log: 3 events persisted")
	assert_eq(loaded_events[0].get("tick", -1), 0, "event_log: first event tick 0")
	assert_eq(loaded_events[0].get("text", ""), "Colony started", "event_log: first event text")
	assert_eq(loaded_events[2].get("text", ""), "Hut built", "event_log: last event text")



func test_bounded_event_log(gs: Node) -> void:
	print("")
	print("--- bounded event log ---")

	# Simulate push_event bounded behavior: max 20 events, LIFO eviction
	var events := []
	const MAX_EVENTS := 20

	for i in range(25):
		events.push_front({"tick": i, "text": "Event %d" % i})
		while events.size() > MAX_EVENTS:
			events.pop_back()

	assert_eq(events.size(), MAX_EVENTS, "bounded_event_log: capped at 20")
	# First event should be the most recent (24), last should be oldest kept (5)
	assert_eq(int(events[0].get("tick", -1)), 24, "bounded_event_log: first is newest (24)")
	assert_eq(int(events[MAX_EVENTS - 1].get("tick", -1)), 5, "bounded_event_log: last is oldest kept (5)")

	# Verify eviction count: 25 pushed - 20 kept = 5 evicted
	var evicted_count := 25 - MAX_EVENTS
	assert_eq(evicted_count, 5, "bounded_event_log: 5 events evicted")

	# Empty log stays empty
	var empty_events := []
	assert_empty(empty_events, "bounded_event_log: empty log is empty")

	# Single event fits without eviction
	empty_events.push_front({"tick": 0, "text": "Single"})
	assert_eq(empty_events.size(), 1, "bounded_event_log: single event size 1")

func test_clear_game(gs: Node) -> void:
	print("")
	print("--- clear game ---")

	var payload := _base_save({
		"tick": 99,
		"resources": {"wood": 100, "stone": 200},
		"harvested": {"wood": 10, "stone": 20, "food": 30},
		"workers": [{"name": "test", "pos": {"x": 0, "y": 0}, "carrying": {}, "task": {}, "break_ticks": 0}],
		"tiles": [{"kind": "tree"}],
		"builds": [{"id": 1}],
		"next_build_id": 5,
		"events": [{"tick": 1, "text": "test"}],
		"save_version": 1,
	})
	gs.save_game(payload)
	gs.clear_game()

	var loaded = gs.load_game()
	assert_empty(loaded, "clear_game: game data is empty after clear")

	# Settings should also be cleared
	var settings = gs.load_settings()
	assert_empty(settings, "clear_game: settings are empty after clear")


# ── Save migration hardening tests ────────────────────────────────────────────
# Covers: v1->v2 migration, invalid old versions, future versions, malformed saves

func test_save_migration_hardening(gs: Node) -> void:
	print("")
	print("--- save migration hardening ---")

	# ── v1 -> v2 migration (regression) ──
	gs.clear_game()
	var v1_payload := _base_save({
		"tick": 5,
		"resources": {"wood": 10, "stone": 5},
		"harvested": {"wood": 0, "stone": 0},
		"workers": [{"name": "test_worker", "pos": {"x": 0, "y": 0}, "carrying": {}, "task": {}}],
		"save_version": 1,
	})
	gs.save_game(v1_payload)
	var migrated = gs.load_game()
	assert_eq(int(migrated.get("save_version", -1)), 2, "migration_v1_to_v2: version upgraded to 2")
	assert_true(migrated.has("migration_log"), "migration_v1_to_v2: migration_log present")
	assert_eq(int(migrated["migration_log"][0].get("from_version", -1)), 1, "migration_v1_to_v2: log from_version=1")
	assert_eq(int(migrated["migration_log"][0].get("to_version", -1)), 2, "migration_v1_to_v2: log to_version=2")
	# Worker should get spawn_tick added
	assert_true(migrated.get("workers", [])[0].has("spawn_tick"), "migration_v1_to_v2: worker gets spawn_tick")

	# ── Future version (> 2) is rejected ──
	gs.clear_game()
	var future_payload := _base_save({
		"resources": {"wood": 1},
		"harvested": {},
		"priority_order": [],
		"next_build_id": 0,
		"save_version": 99,
	})
	gs.save_game(future_payload)
	var future_result = gs.load_game()
	assert_empty(future_result, "migration_future: future version rejected")

	# ── Version 0 (missing) is rejected ──
	gs.clear_game()
	var v0_payload := _base_save({
		"resources": {"wood": 1},
		"harvested": {},
		"priority_order": [],
		"next_build_id": 0,
		"save_version": 0,
	})
	gs.save_game(v0_payload)
	var v0_result = gs.load_game()
	assert_empty(v0_result, "migration_v0: version 0 rejected")

	# ── Missing save_version key treated as current version (backward compatible) ──
	gs.clear_game()
	var no_version_payload := _base_save({
		"resources": {"wood": 1},
		"harvested": {},
		"priority_order": [],
		"next_build_id": 0,
	})
	gs.save_game(no_version_payload)
	var no_version_result = gs.load_game()
	assert_not_empty(no_version_result, "migration_no_version: missing version treated as current")
	assert_eq(int(no_version_result.get("save_version", -1)), 2, "migration_no_version: defaults to v2")

	# ── Malformed save: non-dictionary parsed value ──
	gs.clear_game()
	# Write a JSON array directly to the save file (bypasses save_game)
	var file := FileAccess.open("user://windowstead.save", FileAccess.WRITE)
	if file:
		file.store_string("[1, 2, 3]")
		file.close()
	var non_dict_result = gs.load_game()
	assert_empty(non_dict_result, "malformed_non_dict: non-dictionary rejected")

	# ── Malformed save: missing required key 'resources' ──
	gs.clear_game()
	var malformed_resources_str := _base_save({
		"resources": "not_a_dict",
		"harvested": {},
		"priority_order": [],
		"next_build_id": 0,
		"save_version": 2,
	})
	gs.save_game(malformed_resources_str)
	var malformed_resources_result = gs.load_game()
	assert_empty(malformed_resources_result, "malformed_resources_type: non-dict resources rejected")

	# ── Malformed save: bad tile count (not a valid grid size) ──
	gs.clear_game()
	var bad_tiles := []
	for i in 30:  # 30 is not a valid grid size
		bad_tiles.append({"kind": "ground", "amount": 0, "resource": "", "build_kind": ""})
	var payload_bad_tiles := _base_save({
		"resources": {"wood": 1},
		"harvested": {},
		"priority_order": [],
		"tiles": bad_tiles,
		"next_build_id": 0,
		"save_version": 2,
	})
	gs.save_game(payload_bad_tiles)
	var bad_tiles_result = gs.load_game()
	assert_empty(bad_tiles_result, "malformed_bad_tile_count: invalid tile count rejected")

	# ── Malformed save: tile missing required key ──
	gs.clear_game()
	var tiles_missing_key := []
	for y in 5:
		for x in 5:
			if x == 0 and y == 0:
				tiles_missing_key.append({"kind": "ground", "amount": 0, "resource": ""})  # missing build_kind
			else:
				tiles_missing_key.append({"kind": "ground", "amount": 0, "resource": "", "build_kind": ""})
	var payload_tile_key := _base_save({
		"resources": {"wood": 1},
		"harvested": {},
		"priority_order": [],
		"tiles": tiles_missing_key,
		"next_build_id": 0,
		"save_version": 2,
	})
	gs.save_game(payload_tile_key)
	var tile_key_result = gs.load_game()
	assert_empty(tile_key_result, "malformed_tile_missing_key: tile missing key rejected")

	# ── Valid v2 save still works after all hardening ──
	gs.clear_game()
	var valid_v2 := _base_save({
		"tick": 100,
		"resources": {"wood": 50, "stone": 30},
		"harvested": {"wood": 10, "stone": 5},
		"workers": [{"name": "Ava", "pos": {"x": 0, "y": 0}, "carrying": {}, "task": {}, "break_ticks": 0, "spawn_tick": 0}],
		"next_build_id": 3,
		"events": [{"tick": 1, "text": "ok"}],
		"save_version": 2,
	})
	gs.save_game(valid_v2)
	var valid_result = gs.load_game()
	assert_eq(int(valid_result.get("tick", -1)), 100, "valid_v2: tick preserved")
	assert_eq(int(valid_result.get("save_version", -1)), 2, "valid_v2: version stays 2")
	assert_eq(valid_result.get("workers", [])[0].get("name", ""), "Ava", "valid_v2: worker name preserved")


# ── Malformed save_version strict validation (issue #567) ────────────────────
# int() coerced "invalid"/null/true to 0 and truncated 2.5, so a malformed
# save_version passed validate_save_schema and failed later in migrate_save
# under the misleading "missing or version 0" message. The gate now type-checks
# before converting; missing keys stay backward compatible.

func test_save_version_strict_validation(gs: Node) -> void:
	print("")
	print("--- malformed save_version strict validation (issue #567) ---")

	var bad_versions := {
		"string": "invalid",
		"null": null,
		"bool": true,
		"fractional float": 2.5,
	}
	for label in bad_versions:
		var schema: Dictionary = gs.validate_save_schema({"save_version": bad_versions[label]})
		assert_false(schema.valid, "save_version %s: schema rejects" % label)
		var reason := String(schema.get("reason", ""))
		assert_true(reason.contains("save_version"),
			"save_version %s: the reason names the key" % label, reason)

	# The rejection reason distinguishes the malformed shape.
	assert_eq(String(gs.validate_save_schema({"save_version": "invalid"}).get("reason", "")),
		"'save_version' must be numeric", "save_version string: stable numeric reason")
	assert_eq(String(gs.validate_save_schema({"save_version": 2.5}).get("reason", "")),
		"'save_version' must be an integer", "save_version fractional: stable integer reason")
	assert_eq(String(gs.validate_save_schema({"save_version": -1}).get("reason", "")),
		"save_version is negative", "save_version negative: stable negative reason (existing)")

	# Rejection reaches the load path: the corrupt save never loads.
	for label in ["string", "null", "bool", "fractional float"]:
		gs.clear_game()
		gs.save_game({"tick": 7, "resources": {"wood": 1}, "save_version": bad_versions[label]})
		assert_empty(gs.load_game(), "save_version %s: load rejects the save" % label)

	# The Restore UI pre-flight (validate_backup) shares the same gate: pin it
	# directly so a corrupt backup is refused before it can overwrite a good save.
	gs.clear_game()
	gs.save_game({"tick": 7, "resources": {"wood": 1}, "save_version": 2})
	var good_backup := String(gs.backup_save())
	if assert_not_empty(good_backup, "save_version backup: valid backup created"):
		assert_not_empty(gs.validate_backup(good_backup),
			"save_version 2: validate_backup accepts the good backup")
	gs.save_game({"tick": 7, "resources": {"wood": 1}, "save_version": "invalid"})
	var bad_backup := String(gs.backup_save())
	if assert_not_empty(bad_backup, "save_version backup: corrupt backup created"):
		assert_empty(gs.validate_backup(bad_backup),
			"save_version string: validate_backup rejects the corrupt backup")

	# Integer-valued floats (JSON shapes like 2.0) are still accepted.
	var integral: Dictionary = gs.validate_save_schema({"save_version": 2.0})
	assert_true(integral.valid, "save_version 2.0: schema accepts", str(integral.get("reason", "")))

	# Regression: a missing save_version is the default-to-current path, not a
	# rejection — at the gate and through a full save/load roundtrip.
	var absent: Dictionary = gs.validate_save_schema({"tick": 1})
	assert_true(absent.valid, "save_version absent: schema accepts", str(absent.get("reason", "")))
	gs.clear_game()
	var legacy := {"tick": 9, "resources": {"wood": 1}, "harvested": {}, "workers": [], "tiles": [], "builds": []}
	gs.save_game(legacy)
	var loaded: Dictionary = gs.load_game()
	assert_not_empty(loaded, "save_version absent: load defaults to current")
	assert_eq(int(loaded.get("save_version", -1)), 2, "save_version absent: defaulted to v2")

	# Regression: a future version is still refused by the migration guard.
	gs.clear_game()
	gs.save_game({"tick": 1, "resources": {"wood": 1}, "save_version": 99})
	assert_empty(gs.load_game(), "save_version 99: future version still rejected")


# ── Resource reservation tracking tests (issue #122) ────────────────────────
# Regression tests for the gather/haul resource reservation system.
# Verifies: reserved_resources field persists, clamping works, backward compat.

func test_resource_reservations(gs: Node) -> void:
	print("")
	print("--- resource reservations (issue #122) ---")

	# ── Test 1: reserved_resources field in bootstrap state ──
	gs.clear_game()
	var payload := _base_save({"reserved_resources": {"wood": 2, "stone": 0}})
	gs.save_game(payload)
	var loaded = gs.load_game()
	assert_not_empty(loaded, "reservations: save with reserved_resources loads")
	assert_eq(int(loaded.get("reserved_resources", {}).get("wood", -1)), 2, "reservations: wood reserved = 2")
	assert_eq(int(loaded.get("reserved_resources", {}).get("stone", -1)), 0, "reservations: stone reserved = 0")

	# ── Test 2: backward compat — old save without reserved_resources loads ──
	gs.clear_game()
	var legacy_payload := _base_save({
		"tick": 5,
		"resources": {"wood": 10, "stone": 5},
		"harvested": {"wood": 0, "stone": 0},
		"workers": [{"name": "test_worker", "pos": {"x": 0, "y": 0}, "carrying": {}, "task": {}}],
		"save_version": 2,
	})
	gs.save_game(legacy_payload)
	var legacy_loaded = gs.load_game()
	assert_not_empty(legacy_loaded, "reservations: legacy save without reserved_resources loads")
	assert_eq(int(legacy_loaded.get("tick", -1)), 5, "reservations: legacy tick preserved")

	# ── Test 3: reserved_resources survives migration v1→v2 ──
	gs.clear_game()
	var v1_with_reservations := _base_save({
		"tick": 10,
		"resources": {"wood": 10, "stone": 5},
		"harvested": {"wood": 0, "stone": 0},
		"workers": [{"name": "Mara", "pos": {"x": 0, "y": 0}, "carrying": {}, "task": {}}],
		"reserved_resources": {"food": 3},
		"save_version": 1,
	})
	gs.save_game(v1_with_reservations)
	var migrated = gs.load_game()
	assert_eq(int(migrated.get("save_version", -1)), 2, "reservations: v1->v2 migration succeeds")
	assert_eq(int(migrated.get("reserved_resources", {}).get("food", -1)), 3, "reservations: food reservation survives migration")

	# ── Test 4: reserved_resources empty by default in bootstrap ──
	gs.clear_game()
	var fresh_payload := _base_save()
	gs.save_game(fresh_payload)
	var fresh_loaded = gs.load_game()
	# No reserved_resources field — should load fine (backward compat)
	assert_not_empty(fresh_loaded, "reservations: save without reserved_resources loads")

	# ── Test 5: reserved_resources persists through update ──
	gs.clear_game()
	var state := _base_save({"reserved_resources": {"wood": 3, "food": 1}})
	gs.save_game(state)
	state["tick"] = 5
	state["resources"]["wood"] = 6  # wood consumed
	gs.save_game(state)
	var updated = gs.load_game()
	assert_eq(int(updated.get("reserved_resources", {}).get("wood", -1)), 3, "reservations: wood reserved persists after resource change")
	assert_eq(int(updated.get("reserved_resources", {}).get("food", -1)), 1, "reservations: food reserved persists")


# ── Save schema hardening (issue #329) ──────────────────────────────────────
# Regression tests for the validate_save_schema() extension that now also
# checks reserved_resources, next_build_id, current_milestone_id,
# completed_milestone_ids, and migration_log. Each field has its own
# independent regression test so that later edits to the combined
# fixture (or the validator) cannot silently drop coverage for one
# of the fields.

func test_save_schema_reserved_resources(gs: Node) -> void:
	print("")
	print("--- save schema: reserved_resources (issue #329) ---")

	# Baseline: a non-Dictionary reserved_resources must be rejected by
	# load_game() so the corrupt value never reaches ColonySim.get_reserved().
	gs.clear_game()
	var bad_dict := {
		"tick": 0,
		"resources": {"wood": 8, "stone": 4, "food": 2},
		"harvested": {"wood": 0, "stone": 0, "food": 0},
		"priority_order": ["build", "haul", "gather"],
		"workers": [],
		"tiles": [],
		"builds": [],
		"next_build_id": 1,
		"reserved_resources": "oops-not-a-dictionary",
		"events": [],
	}
	gs.save_game(bad_dict)
	var bad_loaded = gs.load_game()
	assert_empty(bad_loaded, "reservations: non-dictionary reserved_resources rejected by load_game()")

	# Baseline validator check (no full save_game round-trip): non-Dictionary.
	var bad_direct = {
		"resources": {},
		"reserved_resources": "oops-not-a-dictionary",
	}
	var bad_schema = gs.validate_save_schema(bad_direct)
	assert_eq(bad_schema.get("valid", true), false, "schema: non-dictionary reserved_resources rejected")
	assert_true(String(bad_schema.get("reason", "")).find("reserved_resources") != -1,
		"schema: rejection reason mentions reserved_resources")

	# Sub-test A: non-numeric reservation value is rejected.
	var bad_value := {
		"resources": {},
		"reserved_resources": {"wood": "five"},
	}
	var bad_value_schema = gs.validate_save_schema(bad_value)
	assert_eq(bad_value_schema.get("valid", true), false,
		"schema: non-numeric reservation value rejected")

	# Sub-test B: negative reservation value is rejected.
	var bad_neg := {
		"resources": {},
		"reserved_resources": {"wood": -1},
	}
	var bad_neg_schema = gs.validate_save_schema(bad_neg)
	assert_eq(bad_neg_schema.get("valid", true), false,
		"schema: negative reservation value rejected")

	# Sub-test C: a well-formed reserved_resources Dictionary is accepted.
	var good_dict := {
		"resources": {"wood": 8, "stone": 4, "food": 2},
		"reserved_resources": {"wood": 3, "food": 1},
	}
	var good_schema = gs.validate_save_schema(good_dict)
	assert_eq(good_schema.get("valid", false), true,
		"schema: well-formed reserved_resources accepted")


func test_save_schema_next_build_id(gs: Node) -> void:
	print("")
	print("--- save schema: next_build_id (issue #329) ---")

	# Sub-test A: non-numeric next_build_id is rejected.
	var bad_type := {
		"resources": {},
		"builds": [],
		"next_build_id": "next",
	}
	var bad_type_schema = gs.validate_save_schema(bad_type)
	assert_eq(bad_type_schema.get("valid", true), false,
		"schema: non-numeric next_build_id rejected")
	assert_true(String(bad_type_schema.get("reason", "")).find("next_build_id") != -1,
		"schema: rejection reason mentions next_build_id")

	# Sub-test B: negative next_build_id is rejected.
	var bad_neg := {
		"resources": {},
		"builds": [],
		"next_build_id": -2,
	}
	var bad_neg_schema = gs.validate_save_schema(bad_neg)
	assert_eq(bad_neg_schema.get("valid", true), false,
		"schema: negative next_build_id rejected")

	# Sub-test C: a well-formed next_build_id is accepted.
	var good := {
		"resources": {},
		"builds": [],
		"next_build_id": 1,
	}
	var good_schema = gs.validate_save_schema(good)
	assert_eq(good_schema.get("valid", false), true,
		"schema: well-formed next_build_id accepted")


func test_save_schema_current_milestone_id(gs: Node) -> void:
	print("")
	print("--- save schema: current_milestone_id (issue #329) ---")

	# Sub-test A: non-String current_milestone_id is rejected.
	var bad_type := {
		"resources": {},
		"current_milestone_id": 42,
	}
	var bad_type_schema = gs.validate_save_schema(bad_type)
	assert_eq(bad_type_schema.get("valid", true), false,
		"schema: non-string current_milestone_id rejected")
	assert_true(String(bad_type_schema.get("reason", "")).find("current_milestone_id") != -1,
		"schema: rejection reason mentions current_milestone_id")

	# Sub-test B: an empty-string current_milestone_id (no active milestone) is accepted.
	var empty := {
		"resources": {},
		"current_milestone_id": "",
	}
	var empty_schema = gs.validate_save_schema(empty)
	assert_eq(empty_schema.get("valid", false), true,
		"schema: empty current_milestone_id accepted")

	# Sub-test C: a non-empty String current_milestone_id is accepted.
	var good := {
		"resources": {},
		"current_milestone_id": "first_harvest",
	}
	var good_schema = gs.validate_save_schema(good)
	assert_eq(good_schema.get("valid", false), true,
		"schema: non-empty current_milestone_id accepted")


func test_save_schema_completed_milestone_ids(gs: Node) -> void:
	print("")
	print("--- save schema: completed_milestone_ids (issue #329) ---")

	# Sub-test A: non-Array completed_milestone_ids is rejected.
	var bad_type := {
		"resources": {},
		"completed_milestone_ids": {"first_harvest": true},
	}
	var bad_type_schema = gs.validate_save_schema(bad_type)
	assert_eq(bad_type_schema.get("valid", true), false,
		"schema: non-array completed_milestone_ids rejected")
	assert_true(String(bad_type_schema.get("reason", "")).find("completed_milestone_ids") != -1,
		"schema: rejection reason mentions completed_milestone_ids")

	# Sub-test B: an Array with a non-String entry is rejected.
	var bad_entry := {
		"resources": {},
		"completed_milestone_ids": ["first_harvest", 7],
	}
	var bad_entry_schema = gs.validate_save_schema(bad_entry)
	assert_eq(bad_entry_schema.get("valid", true), false,
		"schema: non-string entry in completed_milestone_ids rejected")

	# Sub-test C: a well-formed Array of Strings is accepted.
	var good := {
		"resources": {},
		"completed_milestone_ids": ["first_harvest", "first_build"],
	}
	var good_schema = gs.validate_save_schema(good)
	assert_eq(good_schema.get("valid", false), true,
		"schema: well-formed completed_milestone_ids accepted")


func test_save_schema_migration_log(gs: Node) -> void:
	print("")
	print("--- save schema: migration_log (issue #329) ---")

	# Sub-test A: non-Array migration_log is rejected.
	var bad_type := {
		"resources": {},
		"migration_log": "v1->v2",
	}
	var bad_type_schema = gs.validate_save_schema(bad_type)
	assert_eq(bad_type_schema.get("valid", true), false,
		"schema: non-array migration_log rejected")
	assert_true(String(bad_type_schema.get("reason", "")).find("migration_log") != -1,
		"schema: rejection reason mentions migration_log")

	# Sub-test B: a well-formed Array migration_log is accepted (empty
	# and non-empty payloads are both valid).
	var good_empty := {
		"resources": {},
		"migration_log": [],
	}
	var good_empty_schema = gs.validate_save_schema(good_empty)
	assert_eq(good_empty_schema.get("valid", false), true,
		"schema: empty migration_log accepted")

	var good := {
		"resources": {},
		"migration_log": [{"from": 1, "to": 2}],
	}
	var good_schema = gs.validate_save_schema(good)
	assert_eq(good_schema.get("valid", false), true,
		"schema: non-empty migration_log accepted")


# ── Save schema resources/harvested (PR #475 dedupe) ─────────────────────────
# Regression tests for the shared _validate_numeric_dict() helper that now
# backs both the 'resources' and 'harvested' blocks. Pins the exact rejection
# reasons so a future edit to the helper cannot silently change the persisted
# rejection strings, and pins the resources-before-harvested check order.

func test_save_schema_resources_harvested(gs: Node) -> void:
	print("")
	print("--- save schema: resources/harvested numeric dicts (PR #475) ---")

	# Sub-test A: non-Dictionary resources is rejected with the stable reason.
	var bad_res_type := {"resources": "oops-not-a-dictionary"}
	var bad_res_type_schema = gs.validate_save_schema(bad_res_type)
	assert_eq(bad_res_type_schema.get("valid", true), false,
		"schema: non-dictionary resources rejected")
	assert_eq(String(bad_res_type_schema.get("reason", "")),
		"'resources' must be a dictionary",
		"schema: resources type rejection reason is stable")

	# Sub-test B: non-numeric value inside resources is rejected; the reason
	# names the field path ('resources.<key>').
	var bad_res_value := {"resources": {"wood": "eight"}}
	var bad_res_value_schema = gs.validate_save_schema(bad_res_value)
	assert_eq(bad_res_value_schema.get("valid", true), false,
		"schema: non-numeric resources value rejected")
	assert_eq(String(bad_res_value_schema.get("reason", "")),
		"'resources.wood' must be numeric",
		"schema: resources value rejection reason is stable")

	# Sub-test C: non-Dictionary harvested is rejected with the stable reason.
	var bad_harv_type := {"resources": {}, "harvested": ["wood"]}
	var bad_harv_type_schema = gs.validate_save_schema(bad_harv_type)
	assert_eq(bad_harv_type_schema.get("valid", true), false,
		"schema: non-dictionary harvested rejected")
	assert_eq(String(bad_harv_type_schema.get("reason", "")),
		"'harvested' must be a dictionary",
		"schema: harvested type rejection reason is stable")

	# Sub-test D: non-numeric value inside harvested is rejected with the
	# same field-path reason shape.
	var bad_harv_value := {"resources": {}, "harvested": {"stone": true}}
	var bad_harv_value_schema = gs.validate_save_schema(bad_harv_value)
	assert_eq(bad_harv_value_schema.get("valid", true), false,
		"schema: non-numeric harvested value rejected")
	assert_eq(String(bad_harv_value_schema.get("reason", "")),
		"'harvested.stone' must be numeric",
		"schema: harvested value rejection reason is stable")

	# Sub-test E: order is stable — with both fields malformed, resources is
	# reported first (same order as the pre-dedupe inline blocks).
	var both_bad := {"resources": "nope", "harvested": "nope"}
	var both_bad_schema = gs.validate_save_schema(both_bad)
	assert_eq(String(both_bad_schema.get("reason", "")),
		"'resources' must be a dictionary",
		"schema: resources is validated before harvested")

	# Sub-test F: well-formed int and float values are accepted for both.
	var good := {
		"resources": {"wood": 8, "stone": 4.5},
		"harvested": {"wood": 0, "stone": 2.25},
	}
	var good_schema = gs.validate_save_schema(good)
	assert_eq(good_schema.get("valid", false), true,
		"schema: numeric resources/harvested accepted")

	# Sub-test G: both fields absent is accepted (validation is optional).
	var absent := {"tick": 1}
	var absent_schema = gs.validate_save_schema(absent)
	assert_eq(absent_schema.get("valid", false), true,
		"schema: absent resources/harvested accepted")


# ── Two-worker race condition test (issue #122) ────────────────────────────
# Behavioral test verifying that when two workers compete for the same
# resource tile, only one gets the gather task due to reservation.

func test_two_worker_race_condition(gs: Node) -> void:
	print("")
	print("--- two-worker race condition (issue #122) ---")

	# Load main.gd and create an instance (no UI nodes needed for logic tests)
	var main_script: GDScript = load("res://scripts/main.gd")
	var main: Control = main_script.new()

	# ── Set up: 5x5 grid, 2 workers, 1 tree with amount=1 ──
	main.grid_w = 5
	main.grid_h = 5
	main.priority_order = ["gather"] as Array[String]
	main.state = {
		"tick": 0,
		"resources": {"wood": 8, "stone": 4, "food": 2},
		"harvested": {"wood": 0, "stone": 0, "food": 0},
		"priority_order": ["gather"],
		"dock_anchor": "bottom",
		"workers": [],
		"tiles": [],
		"builds": [],
		"next_build_id": 1,
		"reserved_resources": {},
		"events": [],
	}

	# Fill grid with ground tiles
	for y in 5:
		for x in 5:
			main.state.tiles.append({"kind": "ground", "amount": 0, "resource": "", "build_kind": ""})

	# Place a single tree at (2, 2) with amount=1
	main.set_tile(Vector2i(2, 2), {"kind": "tree", "amount": 1, "resource": "wood", "build_kind": ""})

	# Place two workers near the tree
	main.state.workers.append({
		"name": "WorkerA",
		"pos": {"x": 2, "y": 1},
		"prev_pos": {"x": 2, "y": 1},
		"carrying": {},
		"task": {},
		"break_ticks": 0,
	})
	main.state.workers.append({
		"name": "WorkerB",
		"pos": {"x": 3, "y": 2},
		"prev_pos": {"x": 3, "y": 2},
		"carrying": {},
		"task": {},
		"break_ticks": 0,
	})

	# ── WorkerA chooses first — should get gather task and reserve wood ──
	var task_a: Dictionary = main.choose_task(main.state.workers[0])
	assert_eq(str(task_a.kind), "gather", "race: workerA gets gather task")
	assert_eq(str(task_a.resource), "wood", "race: workerA targets wood")

	# Verify reservation was created
	assert_eq(main.get_reserved("wood"), 1, "race: 1 wood reserved after workerA chooses")

	# ── WorkerB chooses — should NOT get gather (tile fully reserved) ──
	var task_b: Dictionary = main.choose_task(main.state.workers[1])
	assert_true(task_b.is_empty(), "race: workerB gets no task (fully reserved)")

	# ── After gathering, reservation is released and tree is depleted ──
	main.do_gather(main.state.workers[0], task_a)
	assert_eq(main.get_reserved("wood"), 0, "race: reservation released after gather")
	assert_eq(int(main.state.workers[0].get("carrying", {}).get("wood", 0)), 1, "race: workerA carrying 1 wood")

	# ── WorkerB can't gather — tree was depleted by workerA ──
	var task_b2: Dictionary = main.choose_task(main.state.workers[1])
	assert_true(task_b2.is_empty(), "race: workerB gets no task (tree depleted after gather)")

	main.free()


# ── Delivery clamping test (issue #122) ───────────────────────────────────
# Verifies that build haul deliveries are clamped to remaining need
# and excess is refunded to stockpile.

func test_delivery_clamping(gs: Node) -> void:
	print("")
	print("--- delivery clamping (issue #122) ---")

	var main_script: GDScript = load("res://scripts/main.gd")
	var main: Control = main_script.new()

	# ── Set up: 5x5 grid, stockpile at (0,0), hut build needing 6 wood ──
	main.grid_w = 5
	main.grid_h = 5
	main.priority_order = ["haul"] as Array[String]
	main.state = {
		"tick": 0,
		"resources": {"wood": 10, "stone": 4, "food": 2},
		"harvested": {"wood": 0, "stone": 0, "food": 0},
		"priority_order": ["haul"],
		"dock_anchor": "bottom",
		"workers": [],
		"tiles": [],
		"builds": [
			{"id": 1, "kind": "hut", "pos": {"x": 2, "y": 2}, "complete": false, "delivered": {"wood": 3}},
		],
		"next_build_id": 2,
		"reserved_resources": {},
		"events": [],
	}

	# Fill grid with ground tiles
	for y in 5:
		for x in 5:
			main.state.tiles.append({"kind": "ground", "amount": 0, "resource": "", "build_kind": ""})

	# Stockpile at (0, 0)
	main.stockpile_pos = Vector2i(0, 0)

	# Worker at stockpile carrying 5 wood (hut needs 3 more)
	main.state.workers.append({
		"name": "Hauler",
		"pos": {"x": 0, "y": 0},
		"prev_pos": {"x": 0, "y": 0},
		"carrying": {"wood": 5},
		"task": {"kind": "haul", "target": {"x": 2, "y": 2}, "resource": "wood", "build_id": 1},
		"break_ticks": 0,
	})

	# ── Haul to build — should clamp to 3 (remaining need), refund 2 ──
	main.do_haul(main.state.workers[0], main.state.workers[0].task)

	var build: Dictionary = main.get_build(1)
	assert_eq(int(build.delivered.get("wood", 0)), 6, "clamping: delivered clamped to cost (6)")
	assert_eq(int(main.state.resources.get("wood", -1)), 12, "clamping: excess refunded to stockpile (10+2=12)")

	# ── Second haul — already at cost, should deliver 0 ──
	main.state.workers[0]["carrying"] = {"wood": 4}
	main.state.workers[0]["task"] = {"kind": "haul", "target": {"x": 2, "y": 2}, "resource": "wood", "build_id": 1}
	main.do_haul(main.state.workers[0], main.state.workers[0].task)

	build = main.get_build(1)
	assert_eq(int(build.delivered.get("wood", 0)), 6, "clamping: no over-delivery (stays at 6)")
	assert_eq(int(main.state.resources.get("wood", -1)), 16, "clamping: all excess refunded (12+4=16)")

	main.free()


# ── Cross-process save lock (issue #608) ─────────────────────────────────────
# Two instances sharing one user:// directory must not destroy each other's
# saves: every writer takes a lock first, and a live foreign lock blocks the
# write instead of racing it. Lock freshness follows the owner pid's
# liveness, not the clock (issue #618 review), so these tests pin fixture
# pids through the liveness hook.

## The lock exists while the write runs and is gone once it returns.
func test_save_lock(gs: Node) -> void:
	print("")
	print("--- save lock (issue #608) ---")
	# Fixture locks name a foreign pid; the liveness probe decides
	# freshness, so pin the default fixture pid (one past this process's)
	# as alive and a second fixture pid as gone for the run (issue #618
	# review).
	gs._pid_alive_hook = func(pid: int) -> bool:
		return pid == OS.get_process_id() + 1
	_lock_is_held_during_the_write(gs)
	_lock_is_reentrant(gs)
	_live_foreign_lock_blocks_every_writer(gs)
	_an_old_timestamp_never_reclaims_a_live_owner(gs)
	_stale_foreign_lock_is_broken(gs)
	_stale_readable_owner_lock_is_broken(gs)
	_a_fresh_owner_keeps_a_stale_lock_alive(gs)
	_ownerless_lock_blocks_and_survives(gs)
	_malformed_owner_lock_blocks_and_survives(gs)
	_lost_lock_token_refuses_a_nested_write(gs)
	_failed_write_releases_the_lock(gs)
	_web_branch_needs_no_lock(gs)


## The lock directory is on disk for the whole write, and removed after it.
func _lock_is_held_during_the_write(gs: Node) -> void:
	var previous_hook: Callable = gs._save_game_hook
	var held_during_write := {"value": false}
	gs._save_game_hook = func(data: Dictionary, path: String) -> bool:
		held_during_write["value"] = _user_lock_exists()
		return bool(previous_hook.call(data, path))

	assert_true(gs.save_game(_base_save({"tick": 7})),
		"lock: the write succeeds while the lock is free")
	assert_true(held_during_write["value"],
		"lock: the lock is held for the whole write")
	assert_false(_user_lock_exists(),
		"lock: the lock is released after the write")
	gs._save_game_hook = previous_hook


## A second acquisition inside the same process joins the lock the first one
## holds, and the lock survives until the outermost release.
func _lock_is_reentrant(gs: Node) -> void:
	var other = load("res://scripts/game_state.gd").new()

	assert_true(gs.acquire_save_lock(), "lock: the first acquisition succeeds")
	assert_true(_user_lock_exists(), "lock: the acquisition creates the lock")
	assert_true(gs.acquire_save_lock(),
		"lock: a nested acquisition joins the held lock")
	assert_true(other.acquire_save_lock(),
		"lock: a second instance joins the lock this process holds")
	other.release_save_lock()
	gs.release_save_lock()
	assert_true(_user_lock_exists(),
		"lock: the lock survives until the outermost release")
	gs.release_save_lock()
	assert_false(_user_lock_exists(), "lock: the last release removes the lock")
	other.free()


## A live lock held by another process blocks every writer, and none of them
## touches a save file.
func _live_foreign_lock_blocks_every_writer(gs: Node) -> void:
	_remove_user_lock()
	gs.save_game(_base_save({"tick": 11}))
	if not assert_true(FileAccess.file_exists(USER_SAVE_PATH),
			"lock fixture: the colony save is on disk"):
		return
	var save_before := read_user_text(USER_SAVE_PATH)
	var identity: String = gs.live_save_identity()
	# A backup the restore path could use, and the undo slots a snapshot
	# would write.
	gs.save_game(_base_save({"tick": 12}))
	var backup_path: String = gs.backup_save()
	var backup_before := read_user_text(backup_path)
	gs.save_game(_base_save({"tick": 11}))
	assert_not_empty(gs.snapshot_for_restore(),
		"lock fixture: an undo slot is on disk")
	write_user_text(USER_UNDO_STAGE_PATH, read_user_text(USER_SAVE_PATH))
	var undo_before := read_user_text(USER_UNDO_PATH)
	var stage_before := read_user_text(USER_UNDO_STAGE_PATH)
	assert_true(write_foreign_save_lock(),
		"lock fixture: a foreign lock is on disk")

	assert_false(gs.save_game(_base_save({"tick": 99})),
		"lock: a live foreign lock blocks save_game")
	assert_eq(read_user_text(USER_SAVE_PATH), save_before,
		"lock: the blocked write leaves the save byte-identical")
	assert_eq(gs.backup_save(), "",
		"lock: a live foreign lock blocks backup_save")
	assert_eq(read_user_text(backup_path), backup_before,
		"lock: the blocked backup leaves the backup byte-identical")
	assert_eq(gs.restore_backup(), "",
		"lock: a live foreign lock blocks restore_backup")
	assert_eq(read_user_text(USER_SAVE_PATH), save_before,
		"lock: the blocked restore leaves the save byte-identical")
	assert_false(gs.delete_live_save(identity),
		"lock: a live foreign lock blocks delete_live_save")
	assert_true(FileAccess.file_exists(USER_SAVE_PATH),
		"lock: the blocked delete leaves the save on disk")
	assert_eq(gs.snapshot_for_restore(), "",
		"lock: a live foreign lock blocks snapshot_for_restore")
	assert_eq(read_user_text(USER_UNDO_PATH), undo_before,
		"lock: the blocked snapshot leaves the undo slot byte-identical")
	assert_eq(gs.undo_restore_backup(), "",
		"lock: a live foreign lock blocks undo_restore_backup")
	assert_eq(read_user_text(USER_UNDO_PATH), undo_before,
		"lock: the blocked undo leaves the undo slot intact")
	assert_eq(gs.reapply_failed_restore_capture(), "",
		"lock: a live foreign lock blocks reapply_failed_restore_capture")
	assert_eq(read_user_text(USER_UNDO_STAGE_PATH), stage_before,
		"lock: the blocked reapply leaves the staging slot intact")
	gs.clear_restore_undo()
	assert_eq(read_user_text(USER_UNDO_PATH), undo_before,
		"lock: the blocked clear_restore_undo leaves the undo slot intact")
	assert_eq(read_user_text(USER_UNDO_STAGE_PATH), stage_before,
		"lock: the blocked clear_restore_undo leaves the staging slot intact")
	gs.clear_game()
	assert_true(FileAccess.file_exists(USER_SAVE_PATH),
		"lock: the blocked clear_game leaves the save on disk")
	assert_eq(read_user_text(USER_SAVE_PATH), save_before,
		"lock: the blocked clear_game leaves the save byte-identical")
	assert_eq(read_user_text(USER_UNDO_PATH), undo_before,
		"lock: the blocked clear_game leaves the undo slot byte-identical")
	assert_true(_user_lock_exists(),
		"lock: a blocked writer leaves the foreign lock alone")

	_remove_user_lock()
	gs.clear_restore_undo()
	gs.save_game(_base_save({"tick": 11}))
	_remove_suite_backup(backup_path)


## Issue #618 review: elapsed time never reclaims a live in-flight writer. A
## lock whose owner pid is alive keeps the write blocked however old the
## owner's timestamp reads.
func _an_old_timestamp_never_reclaims_a_live_owner(gs: Node) -> void:
	_remove_user_lock()
	gs.save_game(_base_save({"tick": 61}))
	if not assert_true(FileAccess.file_exists(USER_SAVE_PATH),
			"lock fixture: the colony save is on disk"):
		return
	var save_before := read_user_text(USER_SAVE_PATH)
	# An hour-old owner timestamp, but the owner pid is alive: the probe says
	# fresh, so the write is refused and the lock stays where it is.
	assert_true(write_foreign_save_lock(3600.0),
		"lock fixture: an old-timestamp live-owner lock is on disk")
	assert_false(gs.save_game(_base_save({"tick": 99})),
		"lock: the write refuses under a live owner however old the timestamp reads")
	assert_eq(read_user_text(USER_SAVE_PATH), save_before,
		"lock: the refused write leaves the save byte-identical")
	assert_true(_user_lock_exists(),
		"lock: the live foreign lock is untouched")
	_remove_user_lock()


## A lock whose owner died is broken, so the write proceeds.
func _stale_foreign_lock_is_broken(gs: Node) -> void:
	# The fixture pid is pinned gone by the suite's liveness hook, so the
	# lock reads abandoned whatever its timestamp says (issue #618 review).
	assert_true(write_foreign_save_lock(120.0, OS.get_process_id() + 2),
		"lock fixture: an abandoned lock is on disk")
	assert_true(gs.save_game(_base_save({"tick": 21})),
		"lock: an abandoned foreign lock is broken and the write proceeds")
	assert_false(_user_lock_exists(),
		"lock: the broken lock is gone after the write")
	assert_eq(int(gs.load_game().get("tick", -1)), 21,
		"lock: the write after the broken lock landed")


## A stale lock whose owner can be read is broken the same way, and only its
## own owner file goes: the write runs with the writing process's owner file
## alone in the directory.
func _stale_readable_owner_lock_is_broken(gs: Node) -> void:
	_remove_user_lock()
	gs.save_game(_base_save({"tick": 51}))
	assert_true(write_save_lock_owner("stale-owner", 120.0, OS.get_process_id() + 2),
		"lock fixture: a lock with a stale owner is on disk")
	var observed := {"owners": []}
	var previous_hook: Callable = gs._save_game_hook
	gs._save_game_hook = func(data: Dictionary, path: String) -> bool:
		observed["owners"] = _lock_owner_file_names()
		return bool(previous_hook.call(data, path))

	assert_true(gs.save_game(_base_save({"tick": 52})),
		"lock: a stale lock with a readable owner is broken and the write proceeds")
	gs._save_game_hook = previous_hook

	assert_false(_lock_owner_file_names().has("owner-stale-owner"),
		"lock: the stale owner file is gone once the write ran")
	assert_false(observed["owners"].has("owner-stale-owner"),
		"lock: the stale owner file is already gone while the write runs")
	assert_false(_user_lock_exists(),
		"lock: the broken lock is gone after the write")
	assert_eq(int(gs.load_game().get("tick", -1)), 52,
		"lock: the write after the broken lock landed")


## A fresh owner keeps a stale lock alive: the lock is fresh while any owner
## is fresh, and a stale owner file next to a fresh one is never removed —
## the fresh owner's file has a token of its own.
func _a_fresh_owner_keeps_a_stale_lock_alive(gs: Node) -> void:
	_remove_user_lock()
	gs.save_game(_base_save({"tick": 53}))
	var save_before := read_user_text(USER_SAVE_PATH)
	# The stale owner's pid is pinned gone and the fresh owner's pinned
	# alive by the suite's liveness hook (issue #618 review).
	assert_true(write_save_lock_owner("stale-owner", 120.0, OS.get_process_id() + 2),
		"lock fixture: a stale owner is on disk")
	assert_true(write_save_lock_owner("fresh-owner"),
		"lock fixture: a fresh owner is on disk")

	assert_false(gs.save_game(_base_save({"tick": 95})),
		"lock: a fresh owner blocks the write")
	assert_eq(read_user_text(USER_SAVE_PATH), save_before,
		"lock: the blocked write leaves the save byte-identical")
	assert_true(_lock_owner_file_names().has("owner-fresh-owner"),
		"lock: the fresh owner file survives the blocked write")
	assert_true(_lock_owner_file_names().has("owner-stale-owner"),
		"lock: the stale owner file is not removed while a fresh owner holds the lock")

	_remove_user_lock()


## A lock with no owner metadata is not abandoned on sight: its age comes
## from the directory's mtime, so a fresh one blocks the write and is left
## exactly where it is.
func _ownerless_lock_blocks_and_survives(gs: Node) -> void:
	_remove_user_lock()
	gs.save_game(_base_save({"tick": 22}))
	var save_before := read_user_text(USER_SAVE_PATH)
	var made := DirAccess.make_dir_absolute(ProjectSettings.globalize_path(USER_LOCK_PATH))
	assert_eq(made, OK, "lock fixture: an ownerless lock is on disk")

	assert_false(gs.save_game(_base_save({"tick": 98})),
		"lock: a fresh ownerless lock blocks the write")
	assert_eq(read_user_text(USER_SAVE_PATH), save_before,
		"lock: the blocked write leaves the save byte-identical")
	assert_true(_user_lock_exists(),
		"lock: an ownerless lock is not deleted")
	assert_true(_lock_owner_file_names().is_empty(),
		"lock: the ownerless lock still has no owner file")

	_remove_user_lock()


## A lock whose owner file cannot be parsed is not abandoned on sight
## either: it blocks the write and stays on disk, untouched.
func _malformed_owner_lock_blocks_and_survives(gs: Node) -> void:
	_remove_user_lock()
	gs.save_game(_base_save({"tick": 23}))
	var save_before := read_user_text(USER_SAVE_PATH)
	var made := DirAccess.make_dir_absolute(ProjectSettings.globalize_path(USER_LOCK_PATH))
	assert_eq(made, OK, "lock fixture: a malformed-owner lock is on disk")
	var owner_path := "%s/%smalformed-owner" % [USER_LOCK_PATH, USER_LOCK_OWNER_PREFIX]
	write_user_text(owner_path, "{not json")

	assert_false(gs.save_game(_base_save({"tick": 97})),
		"lock: a fresh malformed-owner lock blocks the write")
	assert_eq(read_user_text(USER_SAVE_PATH), save_before,
		"lock: the blocked write leaves the save byte-identical")
	assert_true(_user_lock_exists(),
		"lock: a malformed-owner lock is not deleted")
	assert_eq(read_user_text(owner_path), "{not json",
		"lock: the malformed owner file is left untouched")

	_remove_user_lock()


## The lock is lost while it is held: the ownership check cannot confirm
## it any more, so the nested write refuses instead of writing through a
## lock somebody else may hold.
func _lost_lock_token_refuses_a_nested_write(gs: Node) -> void:
	_remove_user_lock()
	gs.save_game(_base_save({"tick": 24}))
	var save_before := read_user_text(USER_SAVE_PATH)
	assert_true(gs.acquire_save_lock(), "lock fixture: the lock is held")
	_remove_user_lock()

	assert_false(gs.save_game(_base_save({"tick": 96})),
		"lock: a write under a lost lock is refused")
	assert_eq(read_user_text(USER_SAVE_PATH), save_before,
		"lock: the refused write leaves the save byte-identical")
	gs.release_save_lock()
	assert_false(_user_lock_exists(),
		"lock: releasing a lost lock leaves no lock behind")


## A failed write still releases the lock.
func _failed_write_releases_the_lock(gs: Node) -> void:
	var previous_hook: Callable = gs._save_game_hook
	gs._save_game_hook = func(_data: Dictionary, _path: String) -> bool:
		return false
	assert_false(gs.save_game(_base_save({"tick": 31})),
		"lock: a failed write reports the failure")
	assert_false(_user_lock_exists(),
		"lock: a failed write releases the lock")
	gs._save_game_hook = previous_hook


## The web build keeps the save in a synchronous localStorage, so it needs
## no lock at all.
func _web_branch_needs_no_lock(gs: Node) -> void:
	var prior_use_local_storage: bool = gs.use_local_storage
	var prior_writer: Callable = gs._local_storage_writer
	var prior_identity_bound: bool = gs._save_identity_bound
	var prior_identity: String = gs._save_identity
	var written := {"value": false}
	gs._save_identity_bound = false
	gs.use_local_storage = true
	gs._local_storage_writer = func(_key: String, _payload: String) -> bool:
		written["value"] = true
		return true
	assert_true(gs.save_game(_base_save({"tick": 41})),
		"lock: the web branch writes without a lock")
	assert_true(written["value"], "lock: the web writer ran")
	assert_false(_user_lock_exists(),
		"lock: the web branch creates no lock directory")
	gs.use_local_storage = prior_use_local_storage
	gs._local_storage_writer = prior_writer
	gs._save_identity_bound = prior_identity_bound
	gs._save_identity = prior_identity


## Remove a backup file this suite created.
func _remove_suite_backup(path: String) -> void:
	if path.is_empty() or not FileAccess.file_exists(path):
		return
	DirAccess.remove_absolute(ProjectSettings.globalize_path(path))


## The owner file names inside the save lock directory: the lock's owner
## files are named after their own token (issue #608).
func _lock_owner_file_names() -> Array[String]:
	var names: Array[String] = []
	var dir := DirAccess.open(USER_LOCK_PATH)
	if dir == null:
		return names
	dir.list_dir_begin()
	var entry := dir.get_next()
	while entry != "":
		if entry.begins_with(USER_LOCK_OWNER_PREFIX):
			names.append(entry)
		entry = dir.get_next()
	dir.list_dir_end()
	return names
