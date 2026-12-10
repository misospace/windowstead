extends "res://tests/test_case.gd"

# =============================================================================
# Regression tests for issue #483: a schema-valid save that omits workers,
# builds, or next_build_id must be healed before the sim runs.
#
# validate_save_schema() only validates the fields that are present, so a
# hand-edited or partially-corrupt save could pass validation and still omit
# the three keys the runtime dot-accesses unconditionally. The colony then
# crashed on the first tick (state.workers / state.builds) or on the first
# build placement (state.next_build_id).
#
# The healing lives in ColonySim.backfill_colony_state(), which both
# migrate_save() (the load path) and ensure_defaults() (bootstrap and direct
# state assignment) call.
#
# Covered:
# 1. migrate_save() back-fills each missing key
# 2. next_build_id is derived from the highest persisted build id
# 3. a counter that is not ahead of every build id is bumped
# 4. existing values are preserved
# 5. ensure_defaults() heals the same keys
# 6. the issue's repro save loads through main.gd and ticks
# 7. queue_structure_at() hands out monotonically increasing build ids
#
# Issue #543 extends the heal to per-build entries: an in-progress build
# missing delivered (or progress) is hoisted to the shape queue_structure_at
# writes. A build whose kind is not in Constants.BUILD_COSTS is rejected by
# validate_save_schema before it can reach a tick path, and dropped by the heal
# for state that never passed that gate.
#
# 8. a build missing delivered is healed on load
# 9. an existing delivered/progress is preserved
# 10. ensure_defaults() heals per-build keys and marks dirty
# 11. an unknown build kind is rejected at the schema gate and by load
# 12. the issue's repro save (build missing delivered) loads and ticks
# 13. a present-but-malformed delivered/progress is rejected at the schema
#     gate and by load
# 14. backfill replaces wrong-typed delivered/progress
# 15. backfill drops entries the sim can never price or read (unknown kind,
#     non-dictionary) on directly assigned state
# 16. backfill zeroes nonnumeric values inside a delivered dictionary
# 17. backfill replaces missing or nonnumeric build ids with fresh ids above
#     every persisted id, keeping the build index and counter collision-free
#
# Issue #553 extends the schema gate to per-build reserved maps: a
# non-dictionary reserved, a non-numeric quantity, or a negative quantity is
# rejected at the shared gate, while a missing key (older saves) and valid
# reservation maps load.
#
# 18. a present-but-malformed reserved map is rejected at the schema gate and
#     by the shared load path; missing/valid reserved maps are accepted
#
# Issue #569 extends the non-negative bound to per-build delivered maps:
# gather_haul_tasks derives the remaining need from cost - delivered, so a
# negative quantity would inflate the need past the build cost.
#
# 19. a negative delivered quantity is rejected at the schema gate and by the
#     shared load path; non-negative maps load unchanged
# =============================================================================

const GameState := preload("res://scripts/game_state.gd")
const ColonySim := preload("res://scripts/colony_sim.gd")
const LayoutMath := preload("res://scripts/layout_math.gd")

var _gs: Node
# Untyped on purpose: main.gd is loaded at runtime (the GameState autoload is
# unavailable at parse time in --script mode), so the flows call into it
# dynamically.
var _main_scene
func run_tests() -> void:
	var previous_user_data := capture_user_data()
	await setup()
	flow_missing_workers_healed_on_load()
	flow_missing_builds_healed_on_load()
	flow_missing_next_build_id_healed_on_load()
	flow_next_build_id_derived_from_builds()
	flow_next_build_id_equal_to_highest_build_id()
	flow_stale_next_build_id_bumped()
	flow_existing_colony_values_preserved()
	flow_ensure_defaults_heals_missing_keys()
	flow_repro_save_loads_and_ticks()
	flow_queue_structure_assigns_increasing_ids()
	flow_build_missing_delivered_healed_on_load()
	flow_build_existing_delivered_preserved()
	flow_ensure_defaults_heals_build_and_marks_dirty()
	flow_repro_build_missing_delivered_loads_and_ticks()
	flow_unknown_build_kind_rejected()
	flow_malformed_delivered_progress_rejected()
	flow_malformed_reserved_rejected()
	flow_negative_delivered_rejected()
	flow_backfill_replaces_malformed_build_keys()
	flow_backfill_drops_unreadable_build_entries()
	flow_backfill_zeroes_nonnumeric_delivered_values()
	flow_backfill_heals_missing_build_ids()
	teardown()
	# The load path below writes the shared save file, and loading a save
	# re-persists the dock settings; restore the developer's data last.
	restore_user_data(previous_user_data)


func setup() -> void:
	_gs = GameState.new()
	# SceneTree-based: parent under the root viewport (issue #281 harness note).
	root.add_child(_gs)
	# The real main scene: the load path and the build placement both render
	# into dock UI nodes, so the flows need the scene, not a bare script.
	var scene: PackedScene = load("res://scenes/main.tscn")
	_main_scene = scene.instantiate()
	root.add_child(_main_scene)
	await process_frame
	# The colony tick timer would persist the running game over the fixture
	# save the load attempts below install.
	_main_scene.tick_timer.stop()


func teardown() -> void:
	if _main_scene and is_instance_valid(_main_scene):
		_main_scene.free()
	_main_scene = null
	if _gs and is_instance_valid(_gs):
		_gs.queue_free()
	_gs = null


# A minimal save that passes every other schema check, so only the keys under
# test can be the missing ones.
func _base_save() -> Dictionary:
	return {
		"save_version": 2,
		"tick": 3,
		"resources": {"wood": 1, "stone": 0, "food": 0},
		"harvested": {"wood": 0, "stone": 0, "food": 0},
		"workers": [],
		"tiles": [],
		"builds": [],
		"next_build_id": 1,
	}


# A well-formed build entry (the schema checks id/kind/pos/complete).
func _build(id: int) -> Dictionary:
	return {"id": id, "kind": "hut", "pos": {"x": 2, "y": 2}, "complete": false}


# ── 1) migrate_save() back-fills each missing key ─────────────────────────────

func flow_missing_workers_healed_on_load() -> void:
	print("\n--- missing workers: healed on load (issue #483) ---")
	var data := _base_save()
	data.erase("workers")
	var schema: Dictionary = _gs.validate_save_schema(data)
	assert_true(schema.valid, "missing workers: schema accepts the save", str(schema.get("reason", "")))
	var migrated: Dictionary = _gs.migrate_save(data)
	assert_false(migrated.is_empty(), "missing workers: migrate_save accepts the save")
	assert_true(migrated.has("workers"), "missing workers: migrate_save back-fills workers")
	assert_eq(migrated.get("workers", null), [], "missing workers: healed value is an empty array")


func flow_missing_builds_healed_on_load() -> void:
	print("\n--- missing builds: healed on load (issue #483) ---")
	var data := _base_save()
	data.erase("builds")
	var schema: Dictionary = _gs.validate_save_schema(data)
	assert_true(schema.valid, "missing builds: schema accepts the save", str(schema.get("reason", "")))
	var migrated: Dictionary = _gs.migrate_save(data)
	assert_false(migrated.is_empty(), "missing builds: migrate_save accepts the save")
	assert_true(migrated.has("builds"), "missing builds: migrate_save back-fills builds")
	assert_eq(migrated.get("builds", null), [], "missing builds: healed value is an empty array")


func flow_missing_next_build_id_healed_on_load() -> void:
	print("\n--- missing next_build_id: healed on load (issue #483) ---")
	var data := _base_save()
	data.erase("next_build_id")
	var schema: Dictionary = _gs.validate_save_schema(data)
	assert_true(schema.valid, "missing next_build_id: schema accepts the save", str(schema.get("reason", "")))
	var migrated: Dictionary = _gs.migrate_save(data)
	assert_false(migrated.is_empty(), "missing next_build_id: migrate_save accepts the save")
	assert_true(migrated.has("next_build_id"), "missing next_build_id: migrate_save back-fills the counter")
	assert_eq(int(migrated.get("next_build_id", -1)), 1, "missing next_build_id: healed counter starts at 1")


# ── 2) The counter is derived from the highest persisted build id ──────────────

func flow_next_build_id_derived_from_builds() -> void:
	print("\n--- next_build_id derived from existing builds (issue #483) ---")
	var data := _base_save()
	data.erase("next_build_id")
	data["builds"] = [_build(7)]
	var migrated: Dictionary = _gs.migrate_save(data)
	assert_false(migrated.is_empty(), "derived counter: migrate_save accepts the save")
	assert_eq(int(migrated.get("next_build_id", -1)), 8, "derived counter: highest build id + 1")


# ── 3) A counter that is not ahead of every build id is bumped ────────────────

func flow_next_build_id_equal_to_highest_build_id() -> void:
	print("\n--- next_build_id equal to the highest build id (issue #483) ---")
	# The boundary case: the counter sits exactly on an existing id, so the
	# next placement would re-use it unless the counter is bumped.
	var data := _base_save()
	data["builds"] = [_build(7)]
	data["next_build_id"] = 7
	var migrated: Dictionary = _gs.migrate_save(data)
	assert_false(migrated.is_empty(), "equal counter: migrate_save accepts the save")
	assert_eq(int(migrated.get("next_build_id", -1)), 8, "equal counter: bumped past the highest build id")


func flow_stale_next_build_id_bumped() -> void:
	print("\n--- stale next_build_id bumped (issue #483) ---")
	var data := _base_save()
	data["builds"] = [_build(7)]
	data["next_build_id"] = 2
	var migrated: Dictionary = _gs.migrate_save(data)
	assert_false(migrated.is_empty(), "stale counter: migrate_save accepts the save")
	assert_eq(int(migrated.get("next_build_id", -1)), 8, "stale counter: bumped past the highest build id")


# ── 4) Existing values are preserved ──────────────────────────────────────────

func flow_existing_colony_values_preserved() -> void:
	print("\n--- existing colony values preserved (issue #483) ---")
	var worker := {"name": "Jun", "pos": {"x": 1, "y": 1}, "prev_pos": {"x": 1, "y": 1}, "carrying": {}, "task": {}, "break_ticks": 0}
	var data := _base_save()
	data["workers"] = [worker]
	data["builds"] = [_build(3)]
	data["next_build_id"] = 5
	var migrated: Dictionary = _gs.migrate_save(data)
	assert_false(migrated.is_empty(), "preserved values: migrate_save accepts the save")
	assert_eq((migrated.get("workers", []) as Array).size(), 1, "preserved values: worker list kept")
	assert_eq((migrated.get("builds", []) as Array).size(), 1, "preserved values: build list kept")
	assert_eq(int(migrated.get("next_build_id", -1)), 5, "preserved values: counter kept")


# ── 5) ensure_defaults() heals the same keys (bootstrap / direct assignment) ───

func flow_ensure_defaults_heals_missing_keys() -> void:
	print("\n--- ensure_defaults heals missing keys (issue #483) ---")
	var sim := ColonySim.new()
	sim.state = {
		"tick": 0,
		"resources": {"wood": 1, "stone": 0, "food": 0},
		"harvested": {"wood": 0, "stone": 0, "food": 0},
	}
	sim.ensure_defaults()
	assert_true(sim.state.has("workers"), "ensure_defaults: workers back-filled")
	assert_eq(sim.state.get("workers", null), [], "ensure_defaults: healed workers is an empty array")
	assert_true(sim.state.has("builds"), "ensure_defaults: builds back-filled")
	assert_eq(sim.state.get("builds", null), [], "ensure_defaults: healed builds is an empty array")
	assert_true(sim.state.has("next_build_id"), "ensure_defaults: next_build_id back-filled")
	assert_eq(int(sim.state.get("next_build_id", -1)), 1, "ensure_defaults: healed counter starts at 1")
	# The sim dot-accesses workers/builds on every tick — a healed state ticks.
	sim.process_tick()
	assert_eq(int(sim.state.get("tick", -1)), 1, "ensure_defaults: healed colony ticks")


# ── 6) The issue's repro save loads through main.gd and ticks ─────────────────

# The repro from issue #483: a v2 save with valid tiles, resources, and
# harvested, but no workers, builds, or next_build_id. It carries one active
# reward so the tick's reward pass is observable: the reward only counts down
# when the tick runs to the end, past the worker loop that used to crash.
func _repro_save() -> Dictionary:
	var tiles := []
	for i in LayoutMath.BOTTOM_GRID_W * LayoutMath.BOTTOM_GRID_H:
		tiles.append({"kind": "ground", "amount": 0, "resource": "", "build_kind": ""})
	return {
		"save_version": 2,
		"tick": 3,
		"dock_anchor": "bottom",
		"resources": {"wood": 8, "stone": 4, "food": 2},
		"harvested": {"wood": 0, "stone": 0, "food": 0},
		"active_rewards": [{
			"type": "haul_speed",
			"remaining": 5,
			"duration": 30,
			"trickle_ticks": 0,
			"label": "haul speed +50%",
		}],
		"tiles": tiles,
	}


func flow_repro_save_loads_and_ticks() -> void:
	print("\n--- repro save loads and ticks (issue #483) ---")
	var main = _main_scene
	_write_save_file(_repro_save())
	main.load_saved_game()
	assert_true(main.state.has("workers"), "repro save: workers back-filled on load")
	assert_eq(main.state.get("workers", null), [], "repro save: healed workers is an empty array")
	assert_true(main.state.has("builds"), "repro save: builds back-filled on load")
	assert_eq(main.state.get("builds", null), [], "repro save: healed builds is an empty array")
	assert_true(main.state.has("next_build_id"), "repro save: next_build_id back-filled on load")
	assert_eq(int(main.state.get("next_build_id", -1)), 1, "repro save: healed counter starts at 1")
	# The colony keeps running: the sim dot-accesses workers/builds every tick.
	main.sim.process_tick()
	assert_eq(int(main.state.get("tick", -1)), 4, "repro save: colony ticks after load")
	# The reward counts down in the tick's last phase, so it only shortens
	# when the whole tick ran — a tick that died on the missing worker list
	# would leave it untouched.
	var rewards: Array = main.state.get("active_rewards", [])
	assert_eq(rewards.size(), 1, "repro save: the active reward survives the tick")
	assert_eq(int((rewards[0] as Dictionary).get("remaining", -1)), 4, "repro save: the tick ran to the end")


# ── 7) queue_structure_at() hands out monotonically increasing ids ────────────

func flow_queue_structure_assigns_increasing_ids() -> void:
	print("\n--- queue_structure_at assigns increasing ids (issue #483) ---")
	var main = _main_scene
	# Load the repro save again so the flow stands on its own: a healed
	# counter (1) with no builds, so the first placement takes id 1.
	_write_save_file(_repro_save())
	main.load_saved_game()
	main.queue_structure_at(Vector2i(2, 2), "hut")
	main.queue_structure_at(Vector2i(3, 3), "hut")
	var builds: Array = main.state.get("builds", [])
	assert_eq(builds.size(), 2, "queue_structure_at: both builds queued")
	assert_eq(int(builds[0].get("id", -1)), 1, "queue_structure_at: first build id is 1")
	assert_eq(int(builds[1].get("id", -1)), 2, "queue_structure_at: second build id is 2")
	assert_eq(int(main.state.get("next_build_id", -1)), 3, "queue_structure_at: counter advanced past both ids")


# ── 8-12) Per-build entry healing and kind rejection (issue #543) ─────────────

func flow_build_missing_delivered_healed_on_load() -> void:
	print("\n--- build missing delivered: healed on load (issue #543) ---")
	var data := _base_save()
	data["builds"] = [_build(1)]
	var schema: Dictionary = _gs.validate_save_schema(data)
	assert_true(schema.valid, "missing delivered: schema accepts the save", str(schema.get("reason", "")))
	var migrated: Dictionary = _gs.migrate_save(data)
	var healed: Dictionary = (migrated.get("builds", []) as Array)[0]
	assert_eq(healed.get("delivered", null), {"wood": 0, "stone": 0},
		"missing delivered: zeroed per BUILD_COSTS")
	assert_eq(float(healed.get("progress", -1.0)), 0.0,
		"missing progress: zeroed")


func flow_build_existing_delivered_preserved() -> void:
	print("\n--- build with delivered: values preserved (issue #543) ---")
	var data := _base_save()
	var build := _build(1)
	build["delivered"] = {"wood": 3, "stone": 0}
	build["progress"] = 0.5
	data["builds"] = [build]
	var migrated: Dictionary = _gs.migrate_save(data)
	var kept: Dictionary = (migrated.get("builds", []) as Array)[0]
	assert_eq(kept.get("delivered", null), {"wood": 3, "stone": 0},
		"delivered present: not overwritten")
	assert_eq(float(kept.get("progress", -1.0)), 0.5,
		"progress present: not overwritten")


func flow_ensure_defaults_heals_build_and_marks_dirty() -> void:
	print("\n--- ensure_defaults heals per-build keys and marks dirty (issue #543) ---")
	var sim := ColonySim.new()
	sim.state = _base_save()
	sim.ensure_defaults()
	# Clear the bootstrap's dirty flag so the second call's mark_dirty can
	# only come from the injected malformed entry.
	sim.dirty = false
	sim.state["builds"] = [_build(4)]
	sim.ensure_defaults()
	var healed: Dictionary = (sim.state.get("builds", []) as Array)[0]
	assert_eq(healed.get("delivered", null), {"wood": 0, "stone": 0},
		"ensure_defaults: delivered zeroed")
	assert_true(sim.dirty, "ensure_defaults: the heal marks the state dirty")
	sim.process_tick()
	assert_eq(int(sim.state.get("tick", -1)), 4, "ensure_defaults: healed colony ticks")


# The repro from issue #543: a save whose only build carries no delivered key.
# The worker is required: process_tick only reaches gather_haul_tasks (the
# path that used to raise on build.delivered) through choose_task.
func _delivered_repro_save(kind: String) -> Dictionary:
	var save := _repro_save()
	save["workers"] = [{
		"name": "Jun",
		"pos": {"x": 2, "y": 1},
		"prev_pos": {"x": 2, "y": 1},
		"carrying": {},
		"task": {},
		"break_ticks": 0,
	}]
	save["builds"] = [{"id": 1, "kind": kind, "pos": {"x": 2, "y": 2}, "complete": false}]
	save["next_build_id"] = 2
	return save


func flow_repro_build_missing_delivered_loads_and_ticks() -> void:
	print("\n--- repro build missing delivered loads and ticks (issue #543) ---")
	var main = _main_scene
	_write_save_file(_delivered_repro_save("hut"))
	assert_true(main.load_saved_game(), "repro build: save with missing delivered loads")
	var build: Dictionary = (main.state.get("builds", []) as Array)[0]
	assert_eq(build.get("delivered", null), {"wood": 0, "stone": 0},
		"repro build: delivered zeroed on load")
	# The first tick routes the worker through choose_task -> gather_haul_tasks,
	# which dot-accessed build.delivered and raised every tick.
	main.sim.process_tick()
	assert_eq(int(main.state.get("tick", -1)), 4, "repro build: colony ticks past the healed build")
	var rewards: Array = main.state.get("active_rewards", [])
	assert_eq(int((rewards[0] as Dictionary).get("remaining", -1)), 4,
		"repro build: the tick ran to the end")


func flow_unknown_build_kind_rejected() -> void:
	print("\n--- unknown build kind rejected (issue #543) ---")
	var data := _base_save()
	var build := _build(1)
	build["kind"] = "castle"
	data["builds"] = [build]
	var schema: Dictionary = _gs.validate_save_schema(data)
	assert_false(schema.valid, "unknown kind: schema rejects the save")
	assert_true(String(schema.get("reason", "")).contains("castle"),
		"unknown kind: the reason names the kind", str(schema.get("reason", "")))

	# And through the full load path: the save must not replace the running
	# colony, because gather_haul_tasks would raise on BUILD_COSTS["castle"].
	var running_tick := int(_main_scene.state.get("tick", -1))
	var broken := _delivered_repro_save("castle")
	broken["tick"] = 99
	_write_save_file(broken)
	assert_false(_main_scene.load_saved_game(), "unknown kind: load rejected")
	assert_eq(int(_main_scene.state.get("tick", -1)), running_tick,
		"unknown kind: the running colony is left alone")


# The schema type-checks delivered/progress when present, so a wrong-typed
# value is refused at the gate instead of raising on build.delivered.get(...) /
# float(build.progress) in the tick.
func flow_malformed_delivered_progress_rejected() -> void:
	print("\n--- malformed delivered/progress rejected ---")
	var numeric_delivered := _base_save()
	var a := _build(1)
	a["delivered"] = 5
	numeric_delivered["builds"] = [a]
	var schema: Dictionary = _gs.validate_save_schema(numeric_delivered)
	assert_false(schema.valid, "numeric delivered: schema rejects the save")
	assert_true(String(schema.get("reason", "")).contains("delivered"),
		"numeric delivered: the reason names the key", str(schema.get("reason", "")))

	var nonnumeric_value := _base_save()
	var b := _build(1)
	b["delivered"] = {"wood": "many", "stone": 0}
	nonnumeric_value["builds"] = [b]
	schema = _gs.validate_save_schema(nonnumeric_value)
	assert_false(schema.valid, "non-numeric delivered.wood: schema rejects the save")
	assert_true(String(schema.get("reason", "")).contains("wood"),
		"non-numeric delivered.wood: the reason names the resource", str(schema.get("reason", "")))

	var string_progress := _base_save()
	var c := _build(1)
	c["progress"] = "half"
	string_progress["builds"] = [c]
	schema = _gs.validate_save_schema(string_progress)
	assert_false(schema.valid, "string progress: schema rejects the save")
	assert_true(String(schema.get("reason", "")).contains("progress"),
		"string progress: the reason names the key", str(schema.get("reason", "")))

	# Through the full load path: the running colony must survive it.
	var running_tick := int(_main_scene.state.get("tick", -1))
	var broken := _delivered_repro_save("hut")
	broken["tick"] = 99
	(broken["builds"][0] as Dictionary)["delivered"] = 5
	_write_save_file(broken)
	assert_false(_main_scene.load_saved_game(), "numeric delivered: load rejected")
	assert_eq(int(_main_scene.state.get("tick", -1)), running_tick,
		"numeric delivered: the running colony is left alone")


# The schema type-checks reserved when present, so a wrong-typed map is refused
# at the gate instead of raising on build.get("reserved", {}).get(...) or the
# `var reserved: Dictionary = build.reserved` cast in _clean_stale_reservations
# (issue #553). Quantities are bounded non-negative like top-level
# reserved_resources, because that same cleanup credits them to state.resources.
# Older saves carry no reserved key, so a missing map stays valid.
func flow_malformed_reserved_rejected() -> void:
	print("\n--- malformed reserved rejected (issue #553) ---")
	var missing_reserved := _base_save()
	missing_reserved["builds"] = [_build(1)]
	var schema: Dictionary = _gs.validate_save_schema(missing_reserved)
	assert_true(schema.valid, "missing reserved: schema accepts the save", str(schema.get("reason", "")))

	var valid_map := _base_save()
	var ok := _build(1)
	ok["reserved"] = {"wood": 2, "stone": 0}
	valid_map["builds"] = [ok]
	schema = _gs.validate_save_schema(valid_map)
	assert_true(schema.valid, "numeric reserved map: schema accepts the save", str(schema.get("reason", "")))

	var numeric_reserved := _base_save()
	var a := _build(1)
	a["reserved"] = 5
	numeric_reserved["builds"] = [a]
	schema = _gs.validate_save_schema(numeric_reserved)
	assert_false(schema.valid, "numeric reserved: schema rejects the save")
	assert_true(String(schema.get("reason", "")).contains("reserved"),
		"numeric reserved: the reason names the key", str(schema.get("reason", "")))

	var string_reserved := _base_save()
	var s := _build(1)
	s["reserved"] = "wood:2"
	string_reserved["builds"] = [s]
	schema = _gs.validate_save_schema(string_reserved)
	assert_false(schema.valid, "string reserved: schema rejects the save")
	assert_true(String(schema.get("reason", "")).contains("reserved"),
		"string reserved: the reason names the key", str(schema.get("reason", "")))

	var nonnumeric_value := _base_save()
	var b := _build(1)
	b["reserved"] = {"wood": "many", "stone": 0}
	nonnumeric_value["builds"] = [b]
	schema = _gs.validate_save_schema(nonnumeric_value)
	assert_false(schema.valid, "non-numeric reserved.wood: schema rejects the save")
	assert_true(String(schema.get("reason", "")).contains("wood"),
		"non-numeric reserved.wood: the reason names the resource", str(schema.get("reason", "")))

	# A negative quantity would be credited to state.resources by
	# _clean_stale_reservations(), so it is refused like reserved_resources.
	var negative_value := _base_save()
	var n := _build(1)
	n["reserved"] = {"wood": -2, "stone": 0}
	negative_value["builds"] = [n]
	schema = _gs.validate_save_schema(negative_value)
	assert_false(schema.valid, "negative reserved.wood: schema rejects the save")
	assert_eq(String(schema.get("reason", "")), "build[0]: 'reserved.wood' must be non-negative",
		"negative reserved.wood: the rejection reason is stable")

	var negative_float := _base_save()
	var nf := _build(1)
	nf["reserved"] = {"stone": -0.5}
	negative_float["builds"] = [nf]
	schema = _gs.validate_save_schema(negative_float)
	assert_false(schema.valid, "negative reserved.stone float: schema rejects the save")
	assert_true(String(schema.get("reason", "")).contains("non-negative"),
		"negative reserved.stone float: the reason names the bound", str(schema.get("reason", "")))

	# Through the full load path: the running colony must survive a malformed
	# map, and a valid map must load unchanged.
	var running_tick := int(_main_scene.state.get("tick", -1))
	var broken := _delivered_repro_save("hut")
	broken["tick"] = 99
	(broken["builds"][0] as Dictionary)["reserved"] = 5
	_write_save_file(broken)
	assert_false(_main_scene.load_saved_game(), "numeric reserved: load rejected")
	assert_eq(int(_main_scene.state.get("tick", -1)), running_tick,
		"numeric reserved: the running colony is left alone")

	var negative_saved := _delivered_repro_save("hut")
	negative_saved["tick"] = 99
	(negative_saved["builds"][0] as Dictionary)["reserved"] = {"wood": -3}
	_write_save_file(negative_saved)
	assert_false(_main_scene.load_saved_game(), "negative reserved: load rejected")
	assert_eq(int(_main_scene.state.get("tick", -1)), running_tick,
		"negative reserved: the running colony is left alone")

	var preserved := _delivered_repro_save("hut")
	(preserved["builds"][0] as Dictionary)["reserved"] = {"wood": 1}
	_write_save_file(preserved)
	assert_true(_main_scene.load_saved_game(), "valid reserved map: load accepted")
	var loaded_build: Dictionary = (_main_scene.state.get("builds", []) as Array)[0]
	assert_eq(loaded_build.get("reserved", null), {"wood": 1.0},
		"valid reserved map: the map survives the load untouched (JSON floats)")


# gather_haul_tasks derives the remaining need from cost - delivered -
# reserved, so a negative delivered inflates the need past the build cost
# (issue #569). The gate refuses it like a negative reserved quantity.
func flow_negative_delivered_rejected() -> void:
	print("\n--- negative delivered rejected (issue #569) ---")
	var negative_value := _base_save()
	var n := _build(1)
	n["delivered"] = {"wood": -2, "stone": 0}
	negative_value["builds"] = [n]
	var schema: Dictionary = _gs.validate_save_schema(negative_value)
	assert_false(schema.valid, "negative delivered.wood: schema rejects the save")
	assert_eq(String(schema.get("reason", "")), "build[0]: 'delivered.wood' must be non-negative",
		"negative delivered.wood: the rejection reason is stable")

	var negative_float := _base_save()
	var nf := _build(1)
	nf["delivered"] = {"stone": -0.5}
	negative_float["builds"] = [nf]
	schema = _gs.validate_save_schema(negative_float)
	assert_false(schema.valid, "negative delivered.stone float: schema rejects the save")
	assert_true(String(schema.get("reason", "")).contains("non-negative"),
		"negative delivered.stone float: the reason names the bound", str(schema.get("reason", "")))

	# Through the full load path: the running colony must survive the negative
	# map, and a non-negative map must load unchanged.
	var running_tick := int(_main_scene.state.get("tick", -1))
	var broken := _delivered_repro_save("hut")
	broken["tick"] = 99
	(broken["builds"][0] as Dictionary)["delivered"] = {"wood": -3}
	_write_save_file(broken)
	assert_false(_main_scene.load_saved_game(), "negative delivered: load rejected")
	assert_eq(int(_main_scene.state.get("tick", -1)), running_tick,
		"negative delivered: the running colony is left alone")

	var preserved := _delivered_repro_save("hut")
	(preserved["builds"][0] as Dictionary)["delivered"] = {"wood": 2}
	_write_save_file(preserved)
	assert_true(_main_scene.load_saved_game(), "non-negative delivered: load accepted")
	var loaded_build: Dictionary = (_main_scene.state.get("builds", []) as Array)[0]
	assert_eq(loaded_build.get("delivered", null), {"wood": 2.0},
		"non-negative delivered: the map survives the load untouched (JSON floats)")


# ensure_defaults() also runs on directly assigned state that never passed the
# schema gate, so backfill replaces wrong-typed per-build keys as well.
func flow_backfill_replaces_malformed_build_keys() -> void:
	print("\n--- backfill replaces wrong-typed delivered/progress ---")
	var sim := ColonySim.new()
	sim.state = _base_save()
	sim.ensure_defaults()
	sim.dirty = false
	var build := _build(1)
	build["delivered"] = 5
	build["progress"] = "half"
	sim.state["builds"] = [build]
	assert_true(ColonySim.backfill_colony_state(sim.state),
		"wrong-typed keys: backfill reports a change")
	var healed: Dictionary = (sim.state.get("builds", []) as Array)[0]
	assert_eq(healed.get("delivered", null), {"wood": 0, "stone": 0},
		"wrong-typed delivered: replaced with per-cost zeros")
	assert_eq(float(healed.get("progress", -1.0)), 0.0,
		"wrong-typed progress: replaced with 0.0")
	assert_false(ColonySim.backfill_colony_state(sim.state),
		"healed entry: second backfill is a no-op")
	sim.process_tick()
	assert_eq(int(sim.state.get("tick", -1)), 4,
		"healed entry: the colony ticks without raising")


# ensure_defaults() also runs on directly assigned state that never passed the
# schema gate, so the entries the load path refuses are dropped here too: an
# unknown kind has no BUILD_COSTS row to price or complete it, and a
# non-dictionary entry cannot be read by any tick or HUD path.
func flow_backfill_drops_unreadable_build_entries() -> void:
	print("\n--- backfill drops unknown-kind and non-dictionary builds ---")
	var sim := ColonySim.new()
	sim.state = _base_save()
	sim.ensure_defaults()
	sim.dirty = false
	var valid := _build(3)
	valid["delivered"] = {"wood": 0, "stone": 0}
	valid["progress"] = 0.0
	var unknown := _build(9)
	unknown["kind"] = "castle"
	sim.state["builds"] = [valid, unknown, "not a build"]
	sim.ensure_defaults()
	var kept: Array = sim.state.get("builds", [])
	assert_eq(kept.size(), 1, "unreadable entries: only the known-kind entry survives")
	assert_eq(int((kept[0] as Dictionary).get("id", -1)), 3,
		"unreadable entries: the surviving entry is the valid one")
	assert_eq(int(sim.state.get("next_build_id", -1)), 4,
		"unreadable entries: the counter counts the surviving ids")
	assert_true(sim.dirty, "unreadable entries: the drop marks the state dirty")
	assert_false(ColonySim.backfill_colony_state(sim.state),
		"unreadable entries: second backfill is a no-op")
	sim.process_tick()
	assert_eq(int(sim.state.get("tick", -1)), 4,
		"unreadable entries: the colony ticks without raising")


# A delivered dictionary can still carry values int() cannot convert, so the
# heal zeroes every nonnumeric entry on directly assigned state.
func flow_backfill_zeroes_nonnumeric_delivered_values() -> void:
	print("\n--- backfill zeroes nonnumeric delivered values ---")
	var sim := ColonySim.new()
	sim.state = _base_save()
	sim.ensure_defaults()
	sim.dirty = false
	var build := _build(1)
	build["delivered"] = {"wood": 3, "stone": "many", "gold": null}
	sim.state["builds"] = [build]
	assert_true(ColonySim.backfill_colony_state(sim.state),
		"nonnumeric delivered values: backfill reports a change")
	var healed: Dictionary = (sim.state.get("builds", []) as Array)[0]
	assert_eq(healed.get("delivered", null), {"wood": 3, "stone": 0, "gold": 0},
		"nonnumeric delivered values: only the bad ones are zeroed")
	assert_false(ColonySim.backfill_colony_state(sim.state),
		"nonnumeric delivered values: second backfill is a no-op")
	sim.process_tick()
	assert_eq(int(sim.state.get("tick", -1)), 4,
		"nonnumeric delivered values: the colony ticks without raising")


# _rebuild_build_index dot-accesses builds[i].id and casts it with int(), so a
# missing key or null value raises on the first build lookup even when the rest
# of the entry is healed. A healed state is re-persisted and must satisfy the
# same numeric-id contract the schema gate enforces, so nonnumeric ids are
# replaced too, with fresh ids above every persisted id.
func flow_backfill_heals_missing_build_ids() -> void:
	print("\n--- backfill heals missing / nonnumeric build ids ---")
	var sim := ColonySim.new()
	sim.state = _base_save()
	sim.ensure_defaults()
	sim.dirty = false
	var id_less := _build(1)
	id_less.erase("id")
	var null_id := _build(2)
	null_id["id"] = null
	var string_id := _build(3)
	string_id["id"] = "half"
	var kept := _build(5)
	kept["kind"] = "garden"
	sim.state["builds"] = [id_less, kept, null_id, string_id]
	assert_true(ColonySim.backfill_colony_state(sim.state),
		"missing ids: backfill reports a change")
	var builds: Array = sim.state.get("builds", [])
	# Fresh ids start above the highest persisted id (5), in scan order.
	assert_eq(int((builds[0] as Dictionary).get("id", -1)), 6,
		"missing ids: id-less entry gets a fresh id")
	assert_eq(int((builds[1] as Dictionary).get("id", -1)), 5,
		"missing ids: numeric id is preserved")
	assert_eq(int((builds[2] as Dictionary).get("id", -1)), 7,
		"missing ids: null id is replaced")
	assert_eq(int((builds[3] as Dictionary).get("id", -1)), 8,
		"missing ids: nonnumeric id is replaced")
	assert_eq(int(sim.state.get("next_build_id", -1)), 9,
		"missing ids: counter stays ahead of the fresh ids")
	assert_eq(sim.get_build(6), builds[0],
		"missing ids: fresh id resolves through the build index without raising")
	assert_false(ColonySim.backfill_colony_state(sim.state),
		"missing ids: second backfill is a no-op")
	sim.process_tick()
	assert_eq(int(sim.state.get("tick", -1)), 4,
		"missing ids: the colony ticks without raising")


# ── Helpers ───────────────────────────────────────────────────────────────────

func _write_save_file(data: Dictionary) -> void:
	_write_text(GameState.SAVE_PATH, JSON.stringify(data))


func _write_text(path: String, text: String) -> void:
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		return
	file.store_string(text)
	file.close()
