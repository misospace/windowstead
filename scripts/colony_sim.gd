## Scene-free colony simulation — owns the game-state dictionary and all
## worker/task/economy logic so the sim can run and be tested without UI nodes.
## main.gd holds one instance, proxies its own legacy members onto it, and
## renders whatever this class mutates. See the altitude findings in the
## /simplify review and misospace/windowstead#177 for the extraction lineage.
class_name ColonySim
extends RefCounted

const Constants := preload("res://scripts/constants.gd")
const LayoutMath := preload("res://scripts/layout_math.gd")
const ColonyStance := preload("res://scripts/colony_stance.gd")
const RotatingGoal := preload("res://scripts/rotating_goal.gd")
const GoalProgression := preload("res://scripts/goal_progression.gd")
const GoalReward := preload("res://scripts/goal_reward.gd")
const MilestoneManager := preload("res://scripts/milestone_manager.gd")
const WorkerCapLogic := preload("res://scripts/worker_cap_logic.gd")

# Food granted when a structure of each kind completes.
const BUILD_COMPLETION_FOOD := {"hut": 1, "garden": 3}

## The single source of truth for all persisted colony data.
var state: Dictionary = {}
var grid_w: int = LayoutMath.BOTTOM_GRID_W
var grid_h: int = LayoutMath.BOTTOM_GRID_H
var stockpile_pos: Vector2i = LayoutMath.stockpile_pos_for_anchor("bottom")
# duplicate() so the sim owns a mutable copy — assigning the const directly
# would share Godot's read-only array and fail on the first clear().
var priority_order: Array[String] = Constants.DEFAULT_PRIORITY_ORDER.duplicate()
var rng := RandomNumberGenerator.new()
## Set on any state mutation; cleared by the owner when it persists.
var dirty := false
## Incremented on every event push so renderers can skip unchanged logs.
var event_rev := 0


func mark_dirty() -> void:
	dirty = true


func tick() -> int:
	return int(state.get("tick", 0))


func colony_stance() -> String:
	return String(state.get("colony_stance", ColonyStance.STANCE_BALANCED))


## Fill in any state keys missing from older saves or fresh bootstraps so the
## rest of the sim can mutate them without existence checks.
func ensure_defaults() -> void:
	if not state.has("reserved_resources"):
		state["reserved_resources"] = {}
	if not state.has("events"):
		state["events"] = []
	if not state.has("completed_goal_ids"):
		state["completed_goal_ids"] = []
	if not state.has("active_rewards"):
		state["active_rewards"] = []
	if not state.has("active_goal"):
		state["active_goal"] = GoalProgression.init_goals(state["completed_goal_ids"])
	if not state.has("colony_stance"):
		state["colony_stance"] = ColonyStance.STANCE_BALANCED
	var milestone_seed: Dictionary = MilestoneManager.make_goal_state()
	if not state.has("current_milestone_id"):
		state["current_milestone_id"] = milestone_seed["milestone_id"]
	if not state.has("completed_milestone_ids"):
		state["completed_milestone_ids"] = milestone_seed["completed_ids"]
	# workers, builds, and next_build_id are read unconditionally by the sim
	# (process_tick, gather_build_tasks) and by main.gd's build placement
	# (issue #483): a schema-valid save may omit them, and a missing key
	# crashed the colony on the first tick or the first placement.
	var healed := backfill_colony_state(state)
	for worker in state.get("workers", []):
		if not worker.has("break_ticks"):
			worker["break_ticks"] = 0
			healed = true
		# Heal recruits persisted before the #436 fix (issue #437): they lack
		# pos/prev_pos and carry the old placeholder task {"kind": "", "data": {}},
		# which is non-empty so process_tick() never routes them into choose_task()
		# and step_worker() raises on the missing target every tick. Restore the
		# post-#436 recruit shape: stockpile position and the empty idle task.
		# Also close the sibling holes the schema validator permits via its {}
		# defaults: an empty/incomplete pos dict (data_to_vec raises on the
		# missing x/y) and an absent task key (process_tick dot-accesses it).
		if not worker.has("carrying"):
			worker["carrying"] = {}
			healed = true
		if not is_vec_data(worker.get("pos")):
			worker["pos"] = vec_to_data(stockpile_pos)
			healed = true
		if not is_vec_data(worker.get("prev_pos")):
			# Mirror the worker's own effective pos (an independent copy, not
			# the stockpile) so a healed worker does not animate a teleport out
			# of the stockpile.
			worker["prev_pos"] = (worker["pos"] as Dictionary).duplicate()
			healed = true
		if not worker.has("task"):
			worker["task"] = {}
			healed = true
		var task: Variant = worker["task"]
		if task is Dictionary and not (task as Dictionary).is_empty() \
				and String((task as Dictionary).get("kind", "")) == "":
			worker["task"] = {}
			healed = true
	if healed:
		mark_dirty()
	# The event list may have been swapped wholesale (load/bootstrap); force
	# rev-gated renderers to refresh.
	event_rev += 1


## Back-fill the state keys the sim reads unconditionally (issues #378, #483,
## #543): resources, harvested, workers, builds, and next_build_id, plus the
## per-build delivered/progress fields the tick paths dot-access.
## validate_save_schema only validates fields that are present, so a
## hand-edited or partially-corrupt save can be schema-valid and still omit
## them — and the sim reads them unconditionally (apply_food_upkeep,
## gather_haul_tasks, do_gather, process_tick, gather_build_tasks), while
## main.gd's queue_structure_at reads next_build_id and appends to builds.
## bootstrap_state always sets them, but the load path historically did not.
##
## Existing worker and build entries are preserved unless the sim can never
## read them — an unknown kind, or an entry that is not a dictionary — then
## dropped rather than skipped, because ensure_defaults() also heals directly
## assigned state that never passed the schema gate which refuses them on load.
## A missing or nonnumeric build id is replaced with a fresh id above every
## persisted id, because _rebuild_build_index dot-accesses builds[i].id and
## casts it with int() — and a healed state is re-persisted, so it must
## satisfy the same numeric-id contract the schema gate enforces. A missing
## next_build_id is
## derived from the highest surviving build id (max + 1, or 1 when no build
## entry survives) so a healed save can never hand out an id that already
## belongs to a build; a counter that is not ahead of every persisted id is
## bumped to the same value for the same reason.
##
## Returns true when the dictionary was changed.
static func backfill_colony_state(target: Dictionary) -> bool:
	var changed := false
	if not target.has("resources") or not target["resources"] is Dictionary:
		target["resources"] = {"wood": 0, "stone": 0, "food": 0}
		changed = true
	if not target.has("harvested") or not target["harvested"] is Dictionary:
		target["harvested"] = {"wood": 0, "stone": 0, "food": 0}
		changed = true
	if not target.has("workers") or not target["workers"] is Array:
		target["workers"] = []
		changed = true
	if not target.has("builds") or not target["builds"] is Array:
		target["builds"] = []
		changed = true
	var builds: Array = target["builds"]
	# Hoist missing or wrongly typed keys to the shape the tick and HUD dot-reads expect.
	for index in range(builds.size() - 1, -1, -1):
		if not builds[index] is Dictionary:
			builds.remove_at(index)
			changed = true
			continue
		var build: Dictionary = builds[index]
		var costs: Variant = Constants.BUILD_COSTS.get(String(build.get("kind", "")), null)
		if costs == null:
			builds.remove_at(index)
			changed = true
			continue
		if not build.get("delivered", null) is Dictionary:
			build["delivered"] = zero_cost_map(String(build.get("kind", "")))
			changed = true
		else:
			# A dictionary is not enough: tick paths wrap every value in int(),
			# so a nonnumeric entry is zeroed in place like a missing one.
			var delivered: Dictionary = build["delivered"]
			for resource in delivered.keys():
				if not is_numeric(delivered[resource]):
					delivered[resource] = 0
					changed = true
		if not is_numeric(build.get("progress", null)):
			build["progress"] = 0.0
			changed = true
	# Id heal: int(null) and a missing key both raise, and numeric-string ids
	# counted into highest keep fresh ids collision-free.
	var highest := highest_build_id(builds)
	var fresh_id := highest + 1
	for entry in builds:
		var survivor: Dictionary = entry
		if is_numeric(survivor.get("id", null)):
			continue
		survivor["id"] = fresh_id
		fresh_id += 1
		changed = true
	highest = maxi(highest, fresh_id - 1)
	var raw_next: Variant = target.get("next_build_id", null)
	var numeric := is_numeric(raw_next)
	if not numeric:
		target["next_build_id"] = maxi(highest + 1, 1)
		changed = true
	elif int(raw_next) <= highest:
		target["next_build_id"] = highest + 1
		changed = true
	return changed


static func is_numeric(value: Variant) -> bool:
	return typeof(value) == TYPE_INT or typeof(value) == TYPE_FLOAT


## A zeroed {resource: 0} map shaped like BUILD_COSTS[kind] — the initial
## delivered/reserved shape a fresh build carries and the heal path backfills.
## Shared by main.gd's placement and backfill_colony_state so the two can
## never disagree about which resources a build tracks.
static func zero_cost_map(kind: String) -> Dictionary:
	var zeroed := {}
	for resource in Constants.BUILD_COSTS.get(kind, {}).keys():
		zeroed[resource] = 0
	return zeroed


## Highest build id in the array, or -1 when there is no numeric id to read.
static func highest_build_id(builds: Array) -> int:
	var highest := -1
	for entry in builds:
		if not entry is Dictionary:
			continue
		var build: Dictionary = entry
		var id := _build_id_value(build.get("id", null))
		if id < 0:
			continue
		highest = maxi(highest, id)
	return highest


## The id the runtime will use for a build entry. The runtime reads ids with
## int(build.id), so a numeric string id counts toward the highest id —
## otherwise a backfilled counter could hand out an id that already exists.
static func _build_id_value(raw: Variant) -> int:
	if is_numeric(raw):
		return int(raw)
	if typeof(raw) == TYPE_STRING and String(raw).is_valid_int():
		return int(raw)
	return -1


## True when value is a serialized Vector2i in the shape vec_to_data() writes.
## validate_save_schema accepts {} for a missing pos via its get-default
## (game_state.gd), so the heal must treat any dict without x/y as malformed.
## The save-compatibility gate in scripts/main.gd uses it as well, so it can
## skip a malformed position instead of handing it to data_to_vec().
static func is_vec_data(value: Variant) -> bool:
	return value is Dictionary and (value as Dictionary).has("x") \
			and (value as Dictionary).has("y")


# ── Events ────────────────────────────────────────────────────────────────────

## Returns false when there is no event log yet (cold startup), so callers
## that latch a once-per-run notice cannot treat a dropped notice as delivered.
func push_event(text: String) -> bool:
	if not state.has("events"):
		return false
	state.events.push_front({"tick": tick(), "text": text})
	while state.events.size() > Constants.MAX_EVENT_LOG:
		state.events.pop_back()
	event_rev += 1
	mark_dirty()
	return true


# ── Tick orchestration ────────────────────────────────────────────────────────

func process_tick() -> void:
	state["tick"] = tick() + 1
	maybe_fire_event()
	_clean_stale_reservations()

	# Food upkeep (issue #147)
	if tick() % Constants.FOOD_UPKEEP_INTERVAL_TICKS == 0:
		apply_food_upkeep()

	for worker in state.workers:
		worker.prev_pos = worker.get("pos", vec_to_data(stockpile_pos))
		if int(worker.get("break_ticks", 0)) > 0:
			worker.break_ticks = int(worker.break_ticks) - 1
			if int(worker.break_ticks) <= 0:
				push_event("%s is back from a dramatic five-second break." % worker.name)
			continue
		if worker.task.is_empty():
			worker.task = choose_task(worker)
		if not worker.task.is_empty():
			step_worker(worker)

	_process_goals()
	_process_milestones()


func _process_goals() -> void:
	var active_goal: Dictionary = state.get("active_goal", {})
	var completed_ids: Array = state.get("completed_goal_ids", [])
	var result: Dictionary = GoalProgression.process_tick(active_goal, completed_ids, state)
	state["active_goal"] = result["active_goal"]
	state["completed_goal_ids"] = result["completed_ids"]
	if result["was_completed"]:
		push_event("Goal completed: %s. The colony moves on." % result["goal_id"])
		var new_reward: Dictionary = GoalReward.apply_reward(result["goal_id"])
		if not new_reward.is_empty():
			state["active_rewards"].append(new_reward)
			push_event("Reward: %s" % new_reward["label"])
		mark_dirty()
	# Tick active rewards (expiration + trickle payouts)
	var reward_result: Dictionary = GoalReward.tick_rewards(state.get("active_rewards", []), state)
	state["active_rewards"] = reward_result["new_rewards"]
	for evt in reward_result["events"]:
		push_event(evt)
	for expired_label in reward_result["expired"]:
		push_event("Reward ended: %s" % expired_label)


# Current-milestone lookup cache — the catalog entry only changes when the
# chain advances, so the per-tick scan + deep copy is skipped otherwise.
var _milestone_cache: Dictionary = {}
var _milestone_cache_id := "__unset__"

func _current_milestone(milestone_id: String) -> Dictionary:
	if _milestone_cache_id != milestone_id:
		_milestone_cache_id = milestone_id
		_milestone_cache = MilestoneManager.get_current_milestone(MilestoneManager.MILESTONE_CATALOG, milestone_id)
	return _milestone_cache

func _process_milestones() -> void:
	# Milestone evaluation (issue #237)
	var current_id: String = String(state.get("current_milestone_id", ""))
	var active_milestone: Dictionary = _current_milestone(current_id)
	if active_milestone.is_empty() or not MilestoneManager.is_milestone_complete(active_milestone, state):
		return
	# Terminal-milestone guard (issue #476): advance_to_next() returns the
	# last catalog entry's own ID, so the completed terminal milestone would
	# otherwise re-fire every tick — growing completed_milestone_ids
	# unboundedly and flooding the event log. Skip once it is recorded.
	if state["completed_milestone_ids"].has(current_id):
		return
	state["completed_milestone_ids"].append(current_id)
	push_event("Milestone reached: %s" % MilestoneManager.milestone_description(active_milestone))
	state["current_milestone_id"] = MilestoneManager.advance_to_next(state["completed_milestone_ids"], current_id)
	mark_dirty()


# ── Ambient events ────────────────────────────────────────────────────────────

func maybe_fire_event() -> void:
	if tick() % Constants.EVENT_INTERVAL_TICKS != 0:
		return
	var event_roll := rng.randi_range(0, 2)
	# If ambient_improve reward is active, convert negative events to positive
	if event_roll == 1 and GoalReward.consume_reward(state.get("active_rewards", []), GoalReward.REWARD_AMBIENT_IMPROVE):
		event_roll = 0
		push_event("A goal reward smooths things over.")
	match event_roll:
		0:
			state.resources.food = int(state.resources.get("food", 0)) + 2
			push_event("A neighbor drops off trail mix. Food +2.")
		1:
			if state.workers.is_empty():
				# Hand-edited / corrupt-but-schema-valid save may have zero workers.
				# Nothing to give a break to — skip silently rather than crash on
				# rng.randi_range(0, -1).
				return
			var worker: Dictionary = state.workers[rng.randi_range(0, state.workers.size() - 1)]
			if not worker.task.is_empty() and String(worker.task.get("kind", "")) in ["gather", "gather_food"] and worker.task.has("resource"):
				release_resource(String(worker.task.resource))
			_refund_carried_on_break(worker)
			worker.task = {}
			worker.break_ticks = 6
			push_event("%s takes a break and stares into the middle distance." % worker.name)
		2:
			spawn_resource_drop()


## A break wipes the worker's task, so anything already picked up from the
## stockpile must go back: refund the carried units and release the matching
## build reservation (issue #363). Without this, _deliver_carried never runs,
## the reservation leaks, and gather_haul_tasks under-counts need — the build
## stalls even though the stockpile looks fine.
func _refund_carried_on_break(worker: Dictionary) -> void:
	var task: Dictionary = worker.task
	if task.is_empty() or String(task.get("kind", "")) != "haul":
		return
	var resource := String(task.get("resource", ""))
	var carried := int(worker.carrying.get(resource, 0))
	if carried <= 0:
		return
	state.resources[resource] = int(state.resources.get(resource, 0)) + carried
	worker.carrying[resource] = 0
	var build_id := int(task.get("build_id", -1))
	if build_id >= 0:
		var build := get_build(build_id)
		if not build.is_empty() and not bool(build.complete):
			_shift_build_reserved(build, resource, -carried)
			set_build(build_id, build)
	mark_dirty()


func spawn_resource_drop() -> void:
	var pos := find_open_ground()
	if pos == Vector2i(-1, -1):
		push_event("A supply crate tried to arrive but urban planning won.")
		return
	var kinds: Array = Constants.RESOURCE_TILES.keys()
	var resource_kind: String = kinds[rng.randi_range(0, kinds.size() - 1)]
	var drop: Dictionary = Constants.RESOURCE_TILES[resource_kind]
	set_tile(pos, {"kind": resource_kind, "amount": drop.drop_amount, "resource": drop.resource, "build_kind": ""})
	push_event(drop.drop_message)


# ── Food upkeep (issue #147, links to #133) ───────────────────────────────────

func get_extra_workers_count() -> int:
	if not state.has("workers"):
		return 0
	var total: int = state.workers.size()
	return maxi(total - Constants.BASE_WORKERS_NO_UPKEEP, 0)


func apply_food_upkeep() -> void:
	if not state.has("workers"):
		return
	var extra := get_extra_workers_count()
	if extra <= 0:
		return
	var food_cost := extra * Constants.FOOD_PER_EXTRA_WORKER
	var current_food := int(state.resources.get("food", 0))
	var new_food := maxi(current_food - food_cost, 0)
	if new_food < current_food:
		state.resources["food"] = new_food
		push_event("The crew ate. Food -%d." % (current_food - new_food))
		mark_dirty()


## Static helper so tests can exercise the interpolation logic with arbitrary thresholds.
static func compute_food_slowdown_factor(
	food: int,
	starvation_threshold: int,
	low_threshold: int,
	starvation_speed: float,
	low_speed: float
) -> float:
	if food <= starvation_threshold:
		return starvation_speed
	if food <= low_threshold:
		var range_size := float(low_threshold - starvation_threshold)
		if range_size == 0:
			return low_speed
		var progress := float(food - starvation_threshold) / range_size
		return lerp(starvation_speed, low_speed, progress)
	return 1.0


func get_food_slowdown_factor() -> float:
	var food := int(state.resources.get("food", 0))
	return compute_food_slowdown_factor(
		food,
		Constants.STARVATION_FOOD_THRESHOLD,
		Constants.LOW_FOOD_THRESHOLD,
		Constants.STARVATION_SPEED_FACTOR,
		Constants.LOW_FOOD_SPEED_FACTOR
	)


func get_low_food_level() -> String:
	# Issue #519: tolerate the empty cold-startup state (no bootstrap_state()
	# yet) so render paths reached from chrome cannot dot-access a missing
	# 'resources' key. A state without a resources dict is not a colony, so
	# read it as the neutral level: defaulting food to 0 made the empty
	# state read "starving" and biased task selection to gathering (review
	# #528). Every colony state has the dict — bootstrap_state(), the load
	# gate is_save_compatible(), and ensure_defaults() all guarantee it —
	# so starving/low readings are unchanged for real colonies.
	var resources: Variant = state.get("resources")
	if typeof(resources) != TYPE_DICTIONARY:
		return "ok"
	var food := int(resources.get("food", 0))
	if food <= Constants.STARVATION_FOOD_THRESHOLD:
		return "starving"
	if food <= Constants.LOW_FOOD_THRESHOLD:
		return "low"
	return "ok"


func should_bias_to_food_gathering() -> bool:
	var level := get_low_food_level()
	return level == "low" or level == "starving"


# ── Worker cap and recruiting (issue #149) ────────────────────────────────────

func get_worker_cap() -> int:
	return WorkerCapLogic.calculate_worker_cap(state.get("builds", []))


func can_recruit_worker() -> bool:
	return WorkerCapLogic.can_recruit(state.get("builds", []), state.get("workers", []))


func recruit_worker() -> void:
	if not can_recruit_worker():
		push_event("Not enough housing for another worker. Build more huts.")
		return

	# Pick the next available name from WORKER_NAMES (cycle through)
	var current: int = state.workers.size()
	var next_index: int = current % Constants.WORKER_NAMES.size()
	var new_worker := {
		"name": Constants.WORKER_NAMES[next_index],
		"pos": vec_to_data(stockpile_pos),
		"prev_pos": vec_to_data(stockpile_pos),
		"task": {},
		"carrying": {},
		"break_ticks": 0,
		"spawn_tick": tick(),
	}
	state["workers"].append(new_worker)

	# Apply recruit discount reward if active (gives +1 food)
	if GoalReward.consume_reward(state.get("active_rewards", []), GoalReward.REWARD_RECRUIT_DISCOUNT):
		state.resources["food"] = int(state.resources.get("food", 0)) + 1
	mark_dirty()

	var extra := get_extra_workers_count()
	if extra > 0:
		var food_cost := extra * Constants.FOOD_PER_EXTRA_WORKER
		push_event("New crew member %s joins! Food impact: +%d per cycle." % [new_worker.name, food_cost])
	else:
		push_event("New crew member %s joins the tiny colony." % new_worker.name)


# ── Task selection ────────────────────────────────────────────────────────────

func choose_task(worker: Dictionary) -> Dictionary:
	var effective_order := ColonyStance.get_effective_priority_order(colony_stance(), priority_order)
	for kind in effective_order:
		var tasks: Array[Dictionary] = tasks_for_kind(String(kind))
		if tasks.is_empty():
			continue
		# Food stance and low-food bias (issue #147) both sort food tasks first.
		var prefer_food: bool = String(kind) == "gather_food" \
			or (String(kind) == "gather" and should_bias_to_food_gathering())
		tasks.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
			if prefer_food:
				var a_is_food := ColonyStance.is_food_gather_task(a)
				var b_is_food := ColonyStance.is_food_gather_task(b)
				if a_is_food != b_is_food:
					return a_is_food
			return task_distance(worker, a) < task_distance(worker, b)
		)
		var chosen := tasks[0]
		if (String(chosen.kind) == "gather" or String(chosen.kind) == "gather_food") and chosen.has("resource"):
			reserve_resource(String(chosen.resource))
		return chosen
	return {}


func tasks_for_kind(kind: String) -> Array[Dictionary]:
	match kind:
		"build":
			return gather_build_tasks()
		"haul":
			return gather_haul_tasks()
		"gather", "gather_food":
			return gather_gather_tasks()
	return []


func task_distance(worker: Dictionary, task: Dictionary) -> int:
	var pos := data_to_vec(worker.pos)
	var target := data_to_vec(task.target)
	return abs(pos.x - target.x) + abs(pos.y - target.y)


func gather_build_tasks() -> Array[Dictionary]:
	var tasks: Array[Dictionary] = []
	for build in state.builds:
		if not bool(build.complete) and has_costs_delivered(build):
			tasks.append({"kind": "build", "build_id": int(build.id), "target": build.pos})
	return tasks


func gather_haul_tasks() -> Array[Dictionary]:
	var tasks: Array[Dictionary] = []
	for build in state.builds:
		if bool(build.complete):
			continue
		for resource in Constants.BUILD_COSTS[String(build.kind)].keys():
			var reserved := int(build.get("reserved", {}).get(resource, 0))
			var need := int(Constants.BUILD_COSTS[String(build.kind)][resource]) - int(build.delivered.get(resource, 0)) - reserved
			if need > 0 and int(state.resources.get(resource, 0)) > 0:
				tasks.append({"kind": "haul", "build_id": int(build.id), "target": vec_to_data(stockpile_pos), "resource": resource})
	return tasks


func gather_gather_tasks() -> Array[Dictionary]:
	# One pass to total each gatherable resource, so the reservation check
	# below is a lookup instead of a per-tile grid rescan.
	var totals := {}
	for y in grid_h:
		for x in grid_w:
			var tile := get_tile(Vector2i(x, y))
			if Constants.RESOURCE_TILES.has(String(tile.kind)):
				var resource := String(tile.resource)
				totals[resource] = int(totals.get(resource, 0)) + int(tile.amount)
	var tasks: Array[Dictionary] = []
	for y in grid_h:
		for x in grid_w:
			var pos := Vector2i(x, y)
			var tile := get_tile(pos)
			if Constants.RESOURCE_TILES.has(String(tile.kind)) and int(tile.amount) > 0:
				# Skip if resource is fully reserved (reserved >= available anywhere)
				var resource := String(tile.resource)
				if get_reserved(resource) >= int(totals.get(resource, 0)):
					continue
				tasks.append({"kind": "gather", "target": vec_to_data(pos), "resource": tile.resource})
	return tasks


# ── Task execution ────────────────────────────────────────────────────────────

func step_worker(worker: Dictionary) -> void:
	var task: Dictionary = worker.task
	if task.is_empty():
		return
	# Issue #477: a corrupt-but-schema-valid save can carry a task.target
	# outside the grid (or missing its coordinates). Walking there would put
	# the worker off the visible grid, and do_gather() would index state.tiles
	# out of bounds on arrival. Drop the task instead — releasing its
	# reservation, mirroring do_gather's empty-tile cleanup — so the worker
	# re-chooses in-bounds work on the next tick.
	var target_data: Variant = task.get("target")
	if not is_vec_data(target_data) or not is_pos_in_bounds(data_to_vec(target_data)):
		worker.task = {}
		var dropped_resource := String(task.get("resource", ""))
		if not dropped_resource.is_empty():
			release_resource(dropped_resource)
		return
	var target := data_to_vec(target_data)
	if String(task.kind) == "haul" and int(worker.carrying.get(String(task.resource), 0)) > 0:
		var build := get_build(int(task.build_id))
		if not build.is_empty():
			target = data_to_vec(build.pos)
	var current := data_to_vec(worker.pos)
	if current != target:
		# Apply the haul-speed reward: advance up to N tiles per tick,
		# where N = ceil(multiplier) (issue #414). With a multiplier of 1.5
		# the worker closes 2 tiles of Manhattan distance per tick instead
		# of 1, giving the goal reward a measurable effect on movement.
		var speed_multiplier := GoalReward.get_haul_speed_multiplier(state.get("active_rewards", []))
		var steps_per_tick := maxi(int(ceil(speed_multiplier)), 1)
		for i in range(steps_per_tick):
			var next_pos := step_toward(current, target)
			if next_pos == current:
				break
			current = next_pos
		worker.pos = vec_to_data(current)
		return
	match String(task.kind):
		"gather": do_gather(worker, task)
		"haul": do_haul(worker, task)
		"build": do_build(worker, task)


func do_gather(worker: Dictionary, task: Dictionary) -> void:
	var target := data_to_vec(task.target)
	var tile := get_tile(target)
	if int(tile.amount) <= 0:
		worker.task = {}
		release_resource(String(task.resource))
		return
	tile.amount = int(tile.amount) - 1
	worker.carrying[String(tile.resource)] = int(worker.carrying.get(String(tile.resource), 0)) + 1
	state.harvested[String(task.resource)] = int(state.get("harvested", {}).get(String(task.resource), 0)) + 1
	if int(tile.amount) <= 0:
		tile.kind = "ground"
		tile.resource = ""
	set_tile(target, tile)
	mark_dirty()
	# Release reservation — resource is now in worker's possession
	release_resource(String(task.resource))
	worker.task = {"kind": "haul", "target": vec_to_data(stockpile_pos), "resource": task.resource, "build_id": -1}


func do_haul(worker: Dictionary, task: Dictionary) -> void:
	var resource := String(task.resource)
	var carried := int(worker.carrying.get(resource, 0))
	if carried > 0:
		_deliver_carried(worker, task, resource, carried)
		return
	if data_to_vec(worker.pos) == stockpile_pos and int(state.resources.get(resource, 0)) > 0 and int(task.build_id) >= 0:
		_pick_up_for_build(worker, task, resource)
		return
	worker.task = {}


## Deposit whatever the worker carries: into the target build (clamped to its
## remaining need, excess refunded) or into the stockpile when there is no
## live build target.
func _deliver_carried(worker: Dictionary, task: Dictionary, resource: String, carried: int) -> void:
	var build: Dictionary = get_build(int(task.build_id)) if int(task.build_id) >= 0 else {}
	if build.is_empty() or bool(build.complete):
		state.resources[resource] = int(state.resources.get(resource, 0)) + carried
	else:
		# Clamp delivery to remaining need (delivered + reserved already
		# account for committed units).
		var reserved := int(build.get("reserved", {}).get(resource, 0))
		var cost := int(Constants.BUILD_COSTS[String(build.kind)][resource])
		var total_needed := cost - int(build.delivered.get(resource, 0)) - reserved
		var deliver := mini(carried, maxi(total_needed, 0))
		build.delivered[resource] = int(build.delivered.get(resource, 0)) + deliver
		# Refund excess back to stockpile
		var excess := carried - deliver
		if excess > 0:
			state.resources[resource] = int(state.resources.get(resource, 0)) + excess
		# Release reservation for the delivered amount
		if deliver > 0:
			_shift_build_reserved(build, resource, -deliver)
			set_build(int(task.build_id), build)
	mark_dirty()
	worker.carrying[resource] = 0
	worker.task = {}


## Take one unit from the stockpile, reserve it for the build, and head there.
func _pick_up_for_build(worker: Dictionary, task: Dictionary, resource: String) -> void:
	var build := get_build(int(task.build_id))
	if build.is_empty() or bool(build.complete):
		# Build gone or complete — clear task, resource stays in stockpile
		worker.task = {}
		return
	state.resources[resource] = int(state.resources.get(resource, 0)) - 1
	worker.carrying[resource] = 1
	_shift_build_reserved(build, resource, 1)
	mark_dirty()
	set_build(int(task.build_id), build)
	worker.task.target = build.pos

## The single definition of a build's per-resource reservation bookkeeping:
## create the reserved map when absent, shift one resource's count by `delta`,
## and clamp at zero. Shared by pickup (+1), delivery (-deliver), and break
## refunds (-carried) so the three paths can never disagree about the shape
## or the clamp.
func _shift_build_reserved(build: Dictionary, resource: String, delta: int) -> void:
	build["reserved"] = build.get("reserved", {})
	build.reserved[resource] = maxi(int(build.reserved.get(resource, 0)) + delta, 0)


func do_build(worker: Dictionary, task: Dictionary) -> void:
	var build := get_build(int(task.build_id))
	if build.is_empty() or bool(build.complete):
		worker.task = {}
		return
	build.progress = float(build.progress) + structure_build_speed(String(build.kind))
	if float(build.progress) >= 1.0:
		build.complete = true
		set_tile(data_to_vec(build.pos), {"kind": build.kind, "amount": 0, "resource": "", "build_kind": ""})
		apply_structure_bonus(String(build.kind))
		push_event("%s finished. The colony looks slightly more legitimate." % String(build.kind).capitalize())
	set_build(int(task.build_id), build)
	mark_dirty()
	worker.task = {}


# ── Structures ────────────────────────────────────────────────────────────────

func apply_structure_bonus(kind: String) -> void:
	var bonus := int(BUILD_COMPLETION_FOOD.get(kind, 0))
	if bonus > 0:
		state.resources.food = int(state.resources.get("food", 0)) + bonus
		mark_dirty()


func structure_build_speed(kind: String) -> float:
	var speed := 0.34
	if kind != "workshop" and is_structure_complete("workshop"):
		speed += 0.16
	# Apply goal reward build speed bonus
	speed += GoalReward.get_build_speed_bonus(state.get("active_rewards", []))
	# Apply food-based slowdown to the full post-reward speed (issue #147, #390),
	# so the reward bonus is scaled — never a way to keep building while starving.
	speed *= get_food_slowdown_factor()
	return speed


func has_costs_delivered(build: Dictionary) -> bool:
	for resource in Constants.BUILD_COSTS[String(build.kind)].keys():
		if int(build.delivered.get(resource, 0)) < int(Constants.BUILD_COSTS[String(build.kind)][resource]):
			return false
	return true


func is_structure_unlocked(kind: String) -> bool:
	var unlock: Variant = Constants.BUILD_UNLOCKS.get(kind, true)
	if typeof(unlock) == TYPE_BOOL and bool(unlock):
		return true
	return is_structure_complete(String(unlock))


func is_structure_complete(kind: String) -> bool:
	# Issue #519: tolerate the empty cold-startup state (see
	# get_low_food_level) — an unbuilt colony completes nothing.
	for build in state.get("builds", []):
		if String(build.kind) == kind and bool(build.complete):
			return true
	return false


# ── Resource reservations (issue #122) ────────────────────────────────────────

func reserve_resource(resource: String, amount: int = 1) -> void:
	if not state.has("reserved_resources"):
		state["reserved_resources"] = {}
	var current := int(state.reserved_resources.get(resource, 0))
	state.reserved_resources[resource] = current + amount


func release_resource(resource: String, amount: int = 1) -> void:
	if not state.has("reserved_resources"):
		return
	var current := maxi(0, int(state.reserved_resources.get(resource, 0)) - amount)
	state.reserved_resources[resource] = current
	mark_dirty()


func get_reserved(resource: String) -> int:
	if not state.has("reserved_resources"):
		return 0
	return int(state.reserved_resources.get(resource, 0))


## Rebuild reserved_resources from active worker tasks. The single
## implementation both GameState (load path, trusts existing reservations)
## and the runtime (force rebuild) delegate to — static and autoload-free so
## the sim stays testable in --script mode.
static func rebuild_reservations_from_workers(target_state: Dictionary, trust_existing := true) -> void:
	if trust_existing:
		var existing: Dictionary = target_state.get("reserved_resources", {})
		if not existing.is_empty():
			return  # Already has reservations — trust them
	target_state["reserved_resources"] = {}
	for worker in target_state.get("workers", []):
		var task: Dictionary = worker.get("task", {})
		if task.is_empty():
			continue
		var kind: String = task.get("kind", "")
		if kind == "gather" or kind == "haul":
			var resource: String = task.get("resource", "")
			if not resource.is_empty():
				target_state["reserved_resources"][resource] = target_state["reserved_resources"].get(resource, 0) + 1


## Force a rebuild after a load, discarding whatever was saved.
func rebuild_reservations() -> void:
	rebuild_reservations_from_workers(state, false)


func _clean_stale_reservations() -> void:
	# Remove reservations from builds that have no active haul tasks targeting them.
	# This handles: build completion, build deletion, worker break/cleanup.
	var hauled_build_ids := {}
	for worker in state.workers:
		if not worker.task.is_empty() and String(worker.task.kind) == "haul":
			hauled_build_ids[int(worker.task.get("build_id", -1))] = true
	for build in state.builds:
		if bool(build.complete):
			continue
		if not hauled_build_ids.has(int(build.id)) and build.has("reserved"):
			var reserved: Dictionary = build.reserved
			for resource in reserved.keys():
				state.resources[resource] = int(state.resources.get(resource, 0)) + int(reserved[resource])
			build.erase("reserved")
			mark_dirty()


# ── Grid and build accessors ──────────────────────────────────────────────────

func get_tile(pos: Vector2i) -> Dictionary:
	return state.tiles[pos.y * grid_w + pos.x]


func set_tile(pos: Vector2i, data: Dictionary) -> void:
	state.tiles[pos.y * grid_w + pos.x] = data
	mark_dirty()


# id → array-index cache for build lookups (hot path: every haul/build step).
# Builds are append-only, so the index only needs rebuilding when the array
# size changes or the state dictionary was swapped wholesale — the entry
# verification below catches both.
var _build_index: Dictionary = {}

func _rebuild_build_index() -> void:
	_build_index.clear()
	var builds: Array = state.get("builds", [])
	for i in builds.size():
		_build_index[int(builds[i].id)] = i

func _build_array_index(id: int) -> int:
	var builds: Array = state.get("builds", [])
	if _build_index.size() != builds.size():
		_rebuild_build_index()
	var idx := int(_build_index.get(id, -1))
	if idx >= 0 and idx < builds.size() and int(builds[idx].id) == id:
		return idx
	# Stale (same-sized state swapped in) — rebuild once and retry.
	_rebuild_build_index()
	idx = int(_build_index.get(id, -1))
	if idx >= 0 and int(builds[idx].id) == id:
		return idx
	return -1


func get_build(id: int) -> Dictionary:
	var idx := _build_array_index(id)
	return state.builds[idx] if idx >= 0 else {}


func get_build_at_pos(pos: Vector2i) -> Dictionary:
	for build in state.builds:
		if data_to_vec(build.pos) == pos and not bool(build.complete):
			return build
	return {}


func set_build(id: int, updated: Dictionary) -> void:
	var idx := _build_array_index(id)
	if idx >= 0:
		state.builds[idx] = updated


func is_pos_in_bounds(pos: Vector2i) -> bool:
	return pos.x >= 0 and pos.x < grid_w and pos.y >= 0 and pos.y < grid_h


func is_near_stockpile(pos: Vector2i) -> bool:
	return abs(pos.x - stockpile_pos.x) + abs(pos.y - stockpile_pos.y) <= 1


## Uniform-random open ground tile via the sim RNG (issue #492). The old
## row-major first-hit scan made every ambient supply drop queue into the
## top-left corner; sampling the whole candidate set spreads drops across the
## strip. Returns (-1, -1) when no open ground remains.
func find_open_ground() -> Vector2i:
	var candidates: Array[Vector2i] = []
	for y in grid_h:
		for x in grid_w:
			var pos := Vector2i(x, y)
			if is_near_stockpile(pos):
				continue
			if String(get_tile(pos).kind) == "ground":
				candidates.append(pos)
	if candidates.is_empty():
		return Vector2i(-1, -1)
	return candidates[rng.randi_range(0, candidates.size() - 1)]


func seed_tile(pos: Vector2i) -> Dictionary:
	# Deterministic placement hash — the constants just spread resource tiles
	# pleasingly across the strip; tile contents come from RESOURCE_TILES.
	var key := int((pos.x * 13 + pos.y * 7 + pos.x * pos.y) % 14)
	var kind := ""
	if key == 0 or key == 3:
		kind = "tree"
	elif key == 6 or key == 8:
		kind = "rock"
	elif key == 11:
		kind = "berries"
	if kind.is_empty():
		return {"kind": "ground", "amount": 0, "resource": "", "build_kind": ""}
	var def: Dictionary = Constants.RESOURCE_TILES[kind]
	return {"kind": kind, "amount": def.seed_amount, "resource": def.resource, "build_kind": ""}


# ── Coordinate helpers ────────────────────────────────────────────────────────

static func data_to_vec(data: Variant) -> Vector2i:
	if data is Dictionary:
		return Vector2i(int(data.x), int(data.y))
	return Vector2i.ZERO


static func vec_to_data(pos: Vector2i) -> Dictionary:
	return {"x": pos.x, "y": pos.y}


static func step_toward(from: Vector2i, to: Vector2i) -> Vector2i:
	if from.x != to.x:
		return Vector2i(from.x + signi(to.x - from.x), from.y)
	if from.y != to.y:
		return Vector2i(from.x, from.y + signi(to.y - from.y))
	return from
