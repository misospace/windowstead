extends "res://tests/test_case.gd"

# =============================================================================
# Tests for the web (localStorage) load path in GameState (issue #313).
#
# load_game() previously returned the raw parsed dictionary on the web branch
# without running validate_save_schema() or migrate_save(). This test forces
# the web branch by setting use_local_storage=true and stubs the
# JavaScriptBridge-backed _local_storage_reader with a closure so the web
# path can be exercised in a headless test (no browser).
#
# Expected behaviour, matching the desktop path:
#   - schema-invalid localStorage save returns {} (fresh start)
#   - v1 localStorage save is migrated to v2 with spawn_tick backfilled
#   - valid v2 localStorage save is returned as-is
#
# Issue #557: a non-Dictionary value from the _local_storage_reader hook must
# degrade like an empty read — fresh start on load, "" on backup, no undo.
# =============================================================================

const GameState := preload("res://scripts/game_state.gd")

var _gs: Node
var _stub: Dictionary = {}
var _prior_use_local_storage: bool = false
var _prior_reader: Callable

func run_tests() -> void:
	setup()
	flow_schema_invalid_returns_empty_dict()
	flow_v1_is_migrated_to_v2_with_spawn_tick()
	flow_valid_v2_is_returned_as_is()
	flow_empty_local_storage_falls_back_to_fresh_start()
	flow_missing_resources_backfilled_web()
	flow_missing_harvested_backfilled_web()
	flow_missing_resources_backfilled_desktop()
	flow_missing_harvested_backfilled_desktop()
	flow_non_dictionary_task_target_rejected()
	flow_dictionary_task_target_still_accepted()
	flow_non_dictionary_read_loads_as_fresh_start()
	flow_non_dictionary_live_read_backup_returns_empty()
	flow_non_dictionary_undo_read_reports_no_undo()
	teardown()

func setup() -> void:
	_gs = GameState.new()
	# SceneTree-based tests must parent new nodes under the SceneTree's
	# root viewport, not add_child directly (which would only work for Node-
	# based test harnesses).
	root.add_child(_gs)
	# Headless runners have use_local_storage=false, so force the web branch.
	_prior_use_local_storage = _gs.use_local_storage
	_prior_reader = _gs._local_storage_reader
	_gs.use_local_storage = true
	# _local_storage_reader is a Callable hook. The closure captures _stub
	# by reference, so individual tests can swap fixtures without rebuilding
	# the Callable. Deep-copy on read so the load path cannot mutate fixtures.
	_gs._local_storage_reader = func(_key: String) -> Dictionary:
		return _stub.duplicate(true)

func teardown() -> void:
	# Restore production state so any caller-side cleanup sees the desktop
	# path again.
	if _gs and is_instance_valid(_gs):
		_gs.use_local_storage = _prior_use_local_storage
		_gs._local_storage_reader = _prior_reader
		_gs.queue_free()
	_gs = null
	_stub = {}

# 1) Schema-invalid localStorage save returns {} (fresh start).
#    validate_save_schema rejects "workers" when it is not an Array, so
#    this fixture exercises the schema-rejection branch on the web path.
func flow_schema_invalid_returns_empty_dict() -> void:
	_stub = {
		"save_version": 2,
		"tick": 0,
		"colonies": {},
		"workers": "not an array",
	}
	var result: Dictionary = _gs.load_game()
	assert_eq(result, {}, "schema-invalid localStorage save returns {}")

# 2) A v1 localStorage save is migrated to v2 with spawn_tick backfilled.
#    This is the acceptance criterion from issue #313: web saves must run
#    migrate_save() so when SAVE_VERSION bumps, existing web saves load
#    with the new shape instead of crashing on missing keys.
func flow_v1_is_migrated_to_v2_with_spawn_tick() -> void:
	_stub = {
		"save_version": 1,
		"tick": 42,
		"colonies": {},
		"workers": [
			{
				"id": "w1",
				"name": "Alice",
				"colony_id": "c1",
				"pos": {"x": 0, "y": 0},
				"prev_pos": {"x": 0, "y": 0},
				"carrying": {},
				"task": {"kind": "idle"},
				"break_ticks": 0,
			},
		],
	}
	var migrated: Dictionary = _gs.load_game()
	assert_eq(int(migrated.get("save_version", -1)), 2, "v1 localStorage save migrated to v2")
	var workers: Array = migrated.get("workers", [])
	assert_eq(workers.size(), 1, "v1 worker survived web migration")
	var worker: Dictionary = workers[0]
	assert_true(worker.has("spawn_tick"), "v1 worker received spawn_tick during web migration")
	assert_eq(int(worker.get("spawn_tick", -1)), 42, "web-migrated spawn_tick backfilled from tick")

# 3) A valid v2 localStorage save is returned as-is.
func flow_valid_v2_is_returned_as_is() -> void:
	_stub = {
		"save_version": 2,
		"tick": 7,
		"colonies": {},
		"workers": [
			{
				"id": "w2",
				"name": "Bob",
				"colony_id": "c1",
				"pos": {"x": 1, "y": 1},
				"prev_pos": {"x": 1, "y": 1},
				"carrying": {},
				"task": {"kind": "idle"},
				"break_ticks": 0,
				"spawn_tick": 7,
			},
		],
	}
	var ok: Dictionary = _gs.load_game()
	assert_eq(int(ok.get("save_version", -1)), 2, "v2 localStorage save kept at v2")
	assert_eq(int(ok.get("tick", -1)), 7, "v2 tick preserved on web load")

# 4) Empty localStorage falls back to a fresh start.
#    The shared _validate_and_apply_save pipeline treats {} as valid
#    (no fields => no checks fail) and migrate_save stamps save_version.
#    Either {} or {"save_version": ...} is a correct fresh-start save.
func flow_empty_local_storage_falls_back_to_fresh_start() -> void:
	_stub = {}
	var empty: Dictionary = _gs.load_game()
	assert_true(empty is Dictionary, "empty localStorage returns a Dictionary")
	assert_true(
		empty.is_empty() or (empty.has("save_version") and empty.get("save_version") is int),
		"empty localStorage yields a fresh-start save shape"
	)

# 5) A web save missing state.resources is back-filled by migrate_save
#    (issue #378) so the sim doesn't crash on the first tick after load.
#    Previously validate_save_schema only checked resources "if present", so
#    this fixture passed validation and ColonySim.apply_food_upkeep raised on
#    state.resources.get(...) against a missing key.
func flow_missing_resources_backfilled_web() -> void:
	_stub = {
		"save_version": 2,
		"tick": 3,
		"harvested": {"wood": 1, "stone": 0, "food": 0},
		"workers": [],
	}
	var loaded: Dictionary = _gs.load_game()
	assert_true(loaded.has("resources"), "web save missing resources is back-filled")
	assert_true(loaded["resources"] is Dictionary, "back-filled resources is a Dictionary")
	assert_eq(int(loaded["resources"].get("wood", -1)), 0, "back-filled resources.wood defaults to 0")
	assert_eq(int(loaded["resources"].get("stone", -1)), 0, "back-filled resources.stone defaults to 0")
	assert_eq(int(loaded["resources"].get("food", -1)), 0, "back-filled resources.food defaults to 0")
	assert_eq(int(loaded.get("harvested", {}).get("wood", -1)), 1, "existing harvested values preserved")

# 6) A web save missing state.harvested is back-filled the same way.
func flow_missing_harvested_backfilled_web() -> void:
	_stub = {
		"save_version": 2,
		"tick": 3,
		"resources": {"wood": 5, "stone": 2, "food": 1},
		"workers": [],
	}
	var loaded: Dictionary = _gs.load_game()
	assert_true(loaded.has("harvested"), "web save missing harvested is back-filled")
	assert_true(loaded["harvested"] is Dictionary, "back-filled harvested is a Dictionary")
	assert_eq(int(loaded["harvested"].get("wood", -1)), 0, "back-filled harvested.wood defaults to 0")
	assert_eq(int(loaded["harvested"].get("stone", -1)), 0, "back-filled harvested.stone defaults to 0")
	assert_eq(int(loaded["harvested"].get("food", -1)), 0, "back-filled harvested.food defaults to 0")
	assert_eq(int(loaded.get("resources", {}).get("wood", -1)), 5, "existing resources values preserved")

# 7) Desktop (file) branch: a save file missing state.resources is back-filled
#    on load (issue #378). The desktop path shares _validate_and_apply_save
#    with the web path, but the file round-trip is exercised here so a
#    regression in either branch is caught.
func flow_missing_resources_backfilled_desktop() -> void:
	_gs.use_local_storage = false
	var path := "user://test_missing_resources.save"
	_gs.save_game({
		"save_version": 2,
		"tick": 3,
		"harvested": {"wood": 2, "stone": 0, "food": 0},
		"workers": [],
	}, path)
	var loaded: Dictionary = _gs.load_game(path)
	assert_true(loaded.has("resources"), "desktop save missing resources is back-filled")
	assert_true(loaded["resources"] is Dictionary, "desktop back-filled resources is a Dictionary")
	assert_eq(int(loaded["resources"].get("wood", -1)), 0, "desktop back-filled resources.wood defaults to 0")
	assert_eq(int(loaded["resources"].get("food", -1)), 0, "desktop back-filled resources.food defaults to 0")
	assert_eq(int(loaded.get("harvested", {}).get("wood", -1)), 2, "desktop existing harvested values preserved")
	_remove_save_file(path)

# 8) Desktop (file) branch: a save file missing state.harvested is back-filled.
func flow_missing_harvested_backfilled_desktop() -> void:
	_gs.use_local_storage = false
	var path := "user://test_missing_harvested.save"
	_gs.save_game({
		"save_version": 2,
		"tick": 3,
		"resources": {"wood": 4, "stone": 1, "food": 2},
		"workers": [],
	}, path)
	var loaded: Dictionary = _gs.load_game(path)
	assert_true(loaded.has("harvested"), "desktop save missing harvested is back-filled")
	assert_true(loaded["harvested"] is Dictionary, "desktop back-filled harvested is a Dictionary")
	assert_eq(int(loaded["harvested"].get("wood", -1)), 0, "desktop back-filled harvested.wood defaults to 0")
	assert_eq(int(loaded["harvested"].get("food", -1)), 0, "desktop back-filled harvested.food defaults to 0")
	assert_eq(int(loaded.get("resources", {}).get("wood", -1)), 4, "desktop existing resources values preserved")
	_remove_save_file(path)

# 9) Issue #477: a worker task.target that is not a dictionary is rejected by
#    validate_save_schema — the sim feeds task.target straight into
#    data_to_vec()/get_tile(), so a malformed target must not reach runtime.
#    Bounds are the compatibility gate's job (scripts/main.gd).
func flow_non_dictionary_task_target_rejected() -> void:
	# The desktop-branch tests above flip use_local_storage off and leave it
	# off; restore the web branch before stubbing.
	_gs.use_local_storage = true
	_stub = {
		"save_version": 2,
		"tick": 3,
		"resources": {"wood": 0, "stone": 0, "food": 0},
		"workers": [
			{
				"id": "w3",
				"name": "Cara",
				"colony_id": "c1",
				"pos": {"x": 1, "y": 1},
				"prev_pos": {"x": 1, "y": 1},
				"carrying": {},
				"task": {"kind": "gather", "target": "not a dict", "resource": "wood"},
				"break_ticks": 0,
			},
		],
	}
	assert_eq(_gs.load_game(), {}, "schema rejects a non-dictionary task.target")

# 10) Issue #477: a dictionary task.target passes schema validation even when
#     its coordinates are out of bounds — bounds belong to the compatibility
#     gate, which knows the save's grid dims.
func flow_dictionary_task_target_still_accepted() -> void:
	_gs.use_local_storage = true
	_stub = {
		"save_version": 2,
		"tick": 3,
		"resources": {"wood": 0, "stone": 0, "food": 0},
		"workers": [
			{
				"id": "w4",
				"name": "Dana",
				"colony_id": "c1",
				"pos": {"x": 1, "y": 1},
				"prev_pos": {"x": 1, "y": 1},
				"carrying": {},
				"task": {"kind": "gather", "target": {"x": 0, "y": 25}, "resource": "wood"},
				"break_ticks": 0,
			},
		],
	}
	var loaded: Dictionary = _gs.load_game()
	assert_true(not loaded.is_empty(), "schema accepts a dictionary task.target")
	assert_eq(int(loaded.get("save_version", -1)), 2, "dictionary-target save survives the load path")

# 11) Issue #557: a non-Dictionary value from the read hook must not crash the
#     web load path; it degrades to a fresh start like an empty read.
func flow_non_dictionary_read_loads_as_fresh_start() -> void:
	_gs.use_local_storage = true
	var prior_reader: Callable = _gs._local_storage_reader
	for garbage in ["garbage", 42, [1, 2], 3.5, null]:
		# Lambda built per iteration so it captures this iteration's payload.
		_gs._local_storage_reader = func(_key: String) -> Variant: return garbage
		assert_eq(_gs.load_game(), {}, "non-Dictionary read %s loads as fresh start" % str(garbage))
	_gs._local_storage_reader = prior_reader

# 12) Issue #557: backup_save() on the web branch cannot snapshot a
#     non-Dictionary live read: returns "" without attempting any storage
#     write (PR #599 review: the read counts as live but un-backable, so
#     the #594 gate blocks the reset over it).
func flow_non_dictionary_live_read_backup_returns_empty() -> void:
	_gs.use_local_storage = true
	var prior_reader: Callable = _gs._local_storage_reader
	var prior_writer: Callable = _gs._local_storage_writer
	var writes := []
	_gs._local_storage_writer = func(key: String, _payload: String) -> bool:
		writes.append(key)
		return true
	_gs._local_storage_reader = func(_key: String) -> Variant: return "garbage"
	assert_eq(_gs.backup_save(), "", "web backup_save with a non-Dictionary live read returns empty")
	assert_true(writes.is_empty(), "non-Dictionary live read attempts no storage writes")
	_gs._local_storage_reader = prior_reader
	_gs._local_storage_writer = prior_writer

# 13) Issue #557: has_restore_undo() on the web branch reports no undo when the
#     undo-key read returns a non-Dictionary value.
func flow_non_dictionary_undo_read_reports_no_undo() -> void:
	_gs.use_local_storage = true
	var prior_reader: Callable = _gs._local_storage_reader
	_gs._local_storage_reader = func(_key: String) -> Variant: return 7
	assert_false(_gs.has_restore_undo(), "web has_restore_undo with a non-Dictionary read reports no undo")
	_gs._local_storage_reader = prior_reader

# Helper: remove a temporary save file written by the desktop-branch tests.
func _remove_save_file(path: String) -> void:
	if FileAccess.file_exists(path):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(path))
