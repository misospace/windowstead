extends "res://tests/test_case.gd"

# ── Scene-placed Focus Mode / Zoom settings widgets (#359) ───────────────────
# The Focus Mode CheckButton, Zoom label, and Zoom HSlider used to be built at
# runtime in main.gd _ready(); they now live in scenes/main.tscn inside the
# SettingsBox. This suite verifies the scene describes them and that
# wire_settings_controls() keeps the persisted-settings round-trip semantics,
# including the debounced write coalescing added for issue #544.

const Constants := preload("res://scripts/constants.gd")

func run_tests() -> void:
	var previous_user_data := capture_user_data()

	# Route every settings write through the GameState autoload's injected
	# localStorage writer (issue #409 hooks): the real save_settings() runs,
	# nothing touches user://windowstead.settings, and the count below is the
	# true disk-write budget. Restored before the suite ends.
	var autoload_gs: Node = root.get_node("GameState")
	var prior_use_local_storage: bool = autoload_gs.use_local_storage
	var prior_writer: Callable = autoload_gs._local_storage_writer
	var prior_reader: Callable = autoload_gs._local_storage_reader
	var settings_writes := {"count": 0, "fail": false, "log": []}
	autoload_gs.use_local_storage = true
	autoload_gs._local_storage_writer = func(key: String, _payload: String) -> bool:
		settings_writes["log"].append(key)
		if settings_writes["fail"]:
			return false
		settings_writes["count"] += 1
		return true
	# Empty reads keep the scene added to the tree further below on the
	# default-settings path regardless of the developer's own settings file.
	autoload_gs._local_storage_reader = func(_key: String) -> Dictionary:
		return {}

	var scene: PackedScene = load("res://scenes/main.tscn")
	assert_not_null(scene, "scene: main.tscn loads")
	var main_scene: Node = scene.instantiate()
	await process_frame

	var settings_box := main_scene.get_node("Backdrop/Margin/Root/SidebarScroll/Right/ManagementPanels/SettingsPanel/SettingsMargin/SettingsBox")
	assert_not_null(settings_box, "scene: SettingsBox exists")

	var focus_btn := settings_box.get_node("FocusModeButton")
	assert_true(focus_btn is CheckButton, "scene: FocusModeButton is a CheckButton")
	assert_eq(focus_btn.text, "Focus Mode", "scene: FocusModeButton text")

	var zoom_label := settings_box.get_node("ZoomLabel")
	assert_true(zoom_label is Label, "scene: ZoomLabel is a Label")

	var zoom_slider := settings_box.get_node("ZoomSlider")
	assert_true(zoom_slider is HSlider, "scene: ZoomSlider is an HSlider")

	# main.gd must no longer construct these widgets at runtime.
	var main_source := FileAccess.get_file_as_string("res://scripts/main.gd")
	assert_false(main_source.contains("CheckButton.new()"), "main.gd: no runtime CheckButton construction")
	assert_false(main_source.contains("settings_panel.get_node(\"SettingsMargin/SettingsBox\")"), "main.gd: no path-coupled SettingsBox add_child")

	# ── wire_settings_controls: persisted-settings round-trip ──
	# save_settings() runs for real (its write is counted through the stubbed
	# writer above); only _quit_application is stubbed so exit_game() can be
	# exercised without ending the runner.
	var stub_script := GDScript.new()
	stub_script.source_code = "extends \"res://scripts/main.gd\"\nvar quit_calls := 0\nfunc _quit_application() -> void:\n\tquit_calls += 1\n"
	assert_true(stub_script.reload() == OK, "stub: quit-stub subclass compiles")
	var main: Control = stub_script.new()
	main.focus_mode_btn = focus_btn
	main.zoom_label = zoom_label
	main.zoom_slider = zoom_slider
	# save_settings() is stubbed, but keep the members it reads assigned.
	var dock_option := OptionButton.new()
	for anchor in main.DOCK_OPTIONS:
		dock_option.add_item(anchor)
	main.dock_side_option = dock_option
	var tick_slider := HSlider.new()
	main.tick_speed_slider = tick_slider
	main.settings = {"focus_mode": true, "zoom_factor": 1.5}

	main.wire_settings_controls()
	assert_true(focus_btn.button_pressed, "wire: focus button reflects saved focus_mode")
	assert_eq(zoom_slider.value, 1.5, "wire: slider reflects saved zoom_factor")
	assert_eq(zoom_slider.min_value, Constants.ZOOM_MIN, "wire: slider min from Constants")
	assert_eq(zoom_slider.max_value, Constants.ZOOM_MAX, "wire: slider max from Constants")
	assert_eq(zoom_slider.step, Constants.ZOOM_STEP, "wire: slider step from Constants")
	assert_eq(zoom_label.text, "Zoom: 1.5", "wire: zoom label reflects saved zoom_factor")

	# Toggling the button persists focus_mode.
	focus_btn.button_pressed = false
	await process_frame
	assert_eq(main.settings.get("focus_mode"), false, "toggle: focus_mode persisted false")

	# Moving the slider persists zoom_factor and rebuilds the label.
	# In headless mode the Range value setter may not emit value_changed,
	# so we emit it explicitly to exercise the handler.
	zoom_slider.value = 0.8
	zoom_slider.emit_signal("value_changed", 0.8)
	await process_frame
	assert_eq(main.settings.get("zoom_factor"), 0.8, "slider: zoom_factor persisted")
	assert_eq(zoom_label.text, "Zoom: 0.8", "slider: label rebuilt from new value")

	# ── debounced persistence (issue #544) ──
	# The stub is off-tree, so the debounce Timer never ticks during the drag
	# asserts below: every request stays pending until the suite flushes it
	# explicitly. That makes the write count observable — exactly what the
	# drag budget asserts on. The real settle fire is observed further below
	# under an in-tree Main.

	# A full-range drag emits one value_changed per step (16 across 0.5..2.0
	# at step 0.1); every step used to write the settings file synchronously.
	var drag_steps := 0
	var drag_value := Constants.ZOOM_MIN
	while drag_value < Constants.ZOOM_MAX:
		drag_value = minf(drag_value + Constants.ZOOM_STEP, Constants.ZOOM_MAX)
		zoom_slider.value = drag_value
		zoom_slider.emit_signal("value_changed", drag_value)
		drag_steps += 1
	assert_true(drag_steps >= 15, "drag: full-range drag emits one event per step")
	assert_eq(settings_writes["count"], 0, "drag: no settings write during the drag")
	assert_true(main._settings_save_pending, "drag: write queued, not written")
	assert_eq(main.settings.get("zoom_factor"), Constants.ZOOM_MAX, "drag: in-memory zoom stays current")

	assert_true(main.flush_settings_save(), "flush: reports success")
	assert_eq(settings_writes["count"], 1, "flush: whole drag costs one write")
	assert_true(main.flush_settings_save(), "idle flush: reports success")
	assert_eq(settings_writes["count"], 1, "idle flush: writes nothing when nothing is queued")

	# A failure before any colony exists must not latch the announce flag:
	# push_event drops the notice without an event log, so the first failure
	# after one appears must still speak up (#544 review round 6).
	settings_writes["fail"] = true
	assert_false(main.save_settings(), "startup failure: reports failure without an event log")
	assert_false(main._settings_save_failure_announced, "startup failure: dropped notice does not latch")

	# Failure path: a failing writer must report false and keep the queue, so
	# the value survives for a later retry instead of being dropped (#544).
	# A bare event log lets the suite read the player-visible notice; without
	# "resources" the colony-save path still skips its write.
	main.state = {"events": [], "tick": 0}
	zoom_slider.value = 0.9
	zoom_slider.emit_signal("value_changed", 0.9)
	settings_writes["count"] = 0
	settings_writes["fail"] = true
	assert_false(main.flush_settings_save(), "failed flush: reports failure")
	assert_true(main._settings_save_pending, "failed flush: value stays queued for retry")
	assert_eq(main.state.events.size(), 1, "failed flush: one settings notice reaches the event log")
	assert_true(String(main.state.events[0].get("text", "")).contains("settings"), "failed flush: notice names settings")
	settings_writes["fail"] = false
	assert_true(main.flush_settings_save(), "retry flush: reports success")
	assert_eq(settings_writes["count"], 1, "retry flush: retried write lands once")
	assert_false(main._settings_save_pending, "retry flush: queue drained")

	# The notice fires once per failed run like persist()'s colony-save notice:
	# a streak stays quiet, a failure after a recovery speaks up again.
	var notices_before_streak: int = main.state.events.size()
	settings_writes["fail"] = true
	assert_false(main.save_settings(), "announce: streak failure reports failure")
	assert_false(main.save_settings(), "announce: second streak failure reports failure")
	assert_eq(main.state.events.size(), notices_before_streak + 1, "announce: a failure streak pushes one notice")
	settings_writes["fail"] = false
	assert_true(main.save_settings(), "announce: recovery reports success")
	assert_eq(main.state.events.size(), notices_before_streak + 1, "announce: recovery adds no notice")
	settings_writes["fail"] = true
	assert_false(main.save_settings(), "announce: later failure reports failure")
	assert_eq(main.state.events.size(), notices_before_streak + 2, "announce: failure after recovery announces again")
	settings_writes["fail"] = false
	assert_true(main.save_settings(), "announce: recovery clears the announcement flag")

	# Focus toggles coalesce the same way; the settle persists the final state.
	settings_writes["count"] = 0
	focus_btn.button_pressed = true
	await process_frame
	focus_btn.button_pressed = false
	await process_frame
	assert_eq(settings_writes["count"], 0, "focus: rapid toggles defer the write")
	assert_true(main.flush_settings_save(), "focus: settle flush reports success")
	assert_eq(settings_writes["count"], 1, "focus: settle costs one write")
	assert_eq(main.settings.get("focus_mode"), false, "focus: final toggle state persisted")

	# ── tick-speed slider drag coalesces writes (#556) ──
	var tick_label := Label.new()
	main.tick_speed_value = tick_label
	var tick_timer := Timer.new()
	main.tick_timer = tick_timer
	tick_slider.min_value = 0
	tick_slider.max_value = float(main.TICK_SPEEDS.size() - 1)
	tick_slider.step = 1.0
	tick_slider.value_changed.connect(main._on_tick_speed_changed)
	settings_writes["count"] = 0
	for tier in range(main.TICK_SPEEDS.size()):
		tick_slider.value = float(tier)
		tick_slider.emit_signal("value_changed", float(tier))
	assert_eq(settings_writes["count"], 0, "tick drag: no settings write during the drag")
	assert_true(main._settings_save_pending, "tick drag: write queued, not written")
	assert_eq(main.settings.get("tick_speed"), 2, "tick drag: in-memory tick_speed stays current")
	assert_eq(main.tick_speed_value.text, "Fast", "tick drag: label updates synchronously")
	assert_eq(main.tick_timer.wait_time, main.tick_seconds_for_setting(), "tick drag: tick timer wait_time updates synchronously")
	assert_true(main.flush_settings_save(), "tick drag: flush reports success")
	assert_eq(settings_writes["count"], 1, "tick drag: whole drag costs one write")
	assert_false(main._settings_save_pending, "tick drag: queue drained")

	# The desktop branch of GameState.save_settings() (#556 review): with the
	# localStorage hooks out of play the same coalesced write must reach the
	# real user:// file. The suite's capture_user_data() restores it.
	autoload_gs.use_local_storage = false
	settings_writes["count"] = 0
	tick_slider.value = 0.0
	tick_slider.emit_signal("value_changed", 0.0)
	assert_true(main.flush_settings_save(), "desktop: flush reports success on the file branch")
	assert_eq(settings_writes["count"], 0, "desktop: write bypassed the localStorage hook")
	var desktop_settings: Dictionary = autoload_gs.load_settings()
	assert_eq(desktop_settings.get("tick_speed"), 0, "desktop: tick_speed lands in the user:// settings file")
	autoload_gs.use_local_storage = true

	# Quit paths flush the pending write (issue #544 acceptance): dragging
	# then immediately exiting must still reach the settings file.
	# persist(true) inside exit_game skips the write for the empty test state.
	zoom_slider.value = 1.0
	zoom_slider.emit_signal("value_changed", 1.0)
	settings_writes["count"] = 0
	main.exit_game()
	assert_eq(main.quit_calls, 1, "exit: quit proceeds")
	assert_eq(settings_writes["count"], 1, "exit: pending settings write flushed before quit")

	zoom_slider.value = 1.2
	zoom_slider.emit_signal("value_changed", 1.2)
	settings_writes["count"] = 0
	main._notification(Node.NOTIFICATION_WM_CLOSE_REQUEST)
	assert_eq(settings_writes["count"], 1, "close: window-close notification flushes pending settings")

	zoom_slider.value = 1.4
	zoom_slider.emit_signal("value_changed", 1.4)
	settings_writes["count"] = 0
	main._flush_save_on_unload([])
	assert_eq(settings_writes["count"], 1, "unload: web unload wrapper flushes pending settings")
	assert_false(main._settings_save_pending, "unload: queue drained after flush")

	# Exit-path notice durability (#544 review round 6): every quit route runs
	# the settings flush before persist(true), so a failed settings write's
	# event-feed notice is already in the colony state when the same route
	# writes the save. A bare resources dict makes the state persistable, and
	# both writes reach the stubbed writer, so its log is the true write order.
	main.state = {"events": [], "tick": 0, "resources": {}}
	settings_writes["fail"] = true
	zoom_slider.value = 1.6
	zoom_slider.emit_signal("value_changed", 1.6)
	settings_writes["log"] = []
	main.exit_game()
	assert_eq(settings_writes["log"], [autoload_gs.SETTINGS_KEY, autoload_gs.SAVE_KEY], "exit order: settings flush precedes colony persist")
	assert_true(String(main.state.events[-1].get("text", "")).contains("settings are not being persisted"), "exit notice: failed settings write lands before persist's own notice")
	zoom_slider.value = 1.7
	zoom_slider.emit_signal("value_changed", 1.7)
	settings_writes["log"] = []
	main._notification(Node.NOTIFICATION_WM_CLOSE_REQUEST)
	assert_eq(settings_writes["log"], [autoload_gs.SETTINGS_KEY, autoload_gs.SAVE_KEY], "close order: settings flush precedes colony persist")
	zoom_slider.value = 1.8
	zoom_slider.emit_signal("value_changed", 1.8)
	settings_writes["log"] = []
	main._flush_save_on_unload([])
	assert_eq(settings_writes["log"], [autoload_gs.SETTINGS_KEY, autoload_gs.SAVE_KEY], "unload order: settings flush precedes colony persist")
	settings_writes["fail"] = false

	# A synchronous save_settings() carries the whole dict, so it must cancel
	# the queued write instead of being followed by a redundant second one.
	zoom_slider.value = 0.6
	zoom_slider.emit_signal("value_changed", 0.6)
	settings_writes["count"] = 0
	main.save_settings()
	assert_eq(settings_writes["count"], 1, "sync write: happens once")
	assert_false(main._settings_save_pending, "sync write: cancels the queued write")

	# A failed synchronous write carries nothing to disk, so it must not cancel
	# a queued debounced value; the queue survives for a retry.
	zoom_slider.value = 0.7
	zoom_slider.emit_signal("value_changed", 0.7)
	settings_writes["count"] = 0
	settings_writes["fail"] = true
	assert_false(main.save_settings(), "failed sync write: reports failure")
	assert_true(main._settings_save_pending, "failed sync write: queued value survives")
	settings_writes["fail"] = false
	assert_true(main.flush_settings_save(), "failed sync write: retry succeeds")
	assert_eq(settings_writes["count"], 1, "failed sync write: retry lands once")

	# Settle path, observed as a real fire under an in-tree Main (#544 review):
	# the real scene joins the runner's tree — its _ready wires the same
	# widgets — and a widget change drives its own child Timer through
	# production code. The off-tree stub cannot write on its own, so the one
	# counted write below can only come from the in-tree Main's timer fire.
	root.add_child(main_scene)
	await process_frame
	main_scene.tick_timer.stop()
	zoom_slider.value = 1.1
	zoom_slider.emit_signal("value_changed", 1.1)
	settings_writes["count"] = 0
	var live_timer: Timer = main_scene._settings_save_timer
	assert_not_null(live_timer, "settle: a widget change arms the debounce timer")
	assert_true(live_timer.get_parent() == main_scene, "settle: the timer is a child of the in-tree Main")
	assert_true(live_timer.one_shot, "settle: debounce timer is one-shot")
	assert_eq(live_timer.wait_time, main_scene.SETTINGS_SAVE_DEBOUNCE_SECONDS, "settle: request arms the debounce window")
	assert_false(live_timer.is_stopped(), "settle: request arms the timer")
	await create_timer(main_scene.SETTINGS_SAVE_DEBOUNCE_SECONDS + 0.2).timeout
	assert_eq(settings_writes["count"], 1, "settle: the fired in-tree timer writes exactly once")
	assert_false(main_scene._settings_save_pending, "settle: timer fire drains the queue")
	assert_true(live_timer.is_stopped(), "settle: one-shot timer does not re-arm")

	# The same settle observed through the tick-speed handler (#556 review):
	# dragging the scene's own tick slider arms the in-tree debounce timer,
	# and its real fire costs one write for the whole drag.
	var live_tick_slider: HSlider = main_scene.tick_speed_slider
	settings_writes["count"] = 0
	for tier in range(main_scene.TICK_SPEEDS.size()):
		live_tick_slider.value = float(tier)
		live_tick_slider.emit_signal("value_changed", float(tier))
	assert_eq(settings_writes["count"], 0, "tick settle: no write during the drag")
	assert_false(live_timer.is_stopped(), "tick settle: the drag arms the debounce timer")
	await create_timer(main_scene.SETTINGS_SAVE_DEBOUNCE_SECONDS + 0.2).timeout
	assert_eq(settings_writes["count"], 1, "tick settle: the fired timer writes the drag once")
	assert_false(main_scene._settings_save_pending, "tick settle: timer fire drains the queue")
	assert_eq(main_scene.settings.get("tick_speed"), main_scene.TICK_SPEEDS.size() - 1, "tick settle: final tier persisted")

	# Bounded retry on the same in-tree Main: a failed settle re-arms the
	# timer on the slower retry interval until the budget is spent, then goes
	# quiet with the value still queued. Driven through the production timeout
	# handler with the one-shot stopped between fires to mirror how the timer
	# releases each shot.
	main_scene.state = {"events": [], "tick": 0}
	settings_writes["fail"] = true
	var notices_before_retries: int = main_scene.state.events.size()
	zoom_slider.value = 1.3
	zoom_slider.emit_signal("value_changed", 1.3)
	settings_writes["count"] = 0
	live_timer.stop()
	main_scene._on_settings_debounce_timeout()
	assert_eq(settings_writes["count"], 0, "retry: failed attempts write nothing")
	assert_true(main_scene._settings_save_pending, "retry: value stays queued after a failed attempt")
	assert_false(live_timer.is_stopped(), "retry: failed settle re-arms the timer")
	assert_eq(live_timer.wait_time, main_scene.SETTINGS_SAVE_RETRY_SECONDS, "retry: re-arm uses the slower interval")
	live_timer.stop()
	main_scene._on_settings_debounce_timeout()
	live_timer.stop()
	main_scene._on_settings_debounce_timeout()
	assert_eq(main_scene._settings_save_retries_left, 0, "retry: budget spent after three retries")
	live_timer.stop()
	main_scene._on_settings_debounce_timeout()
	assert_true(live_timer.is_stopped(), "retry: exhausted budget stops retrying")
	assert_true(main_scene._settings_save_pending, "retry: queue survives exhaustion")
	assert_eq(main_scene.state.events.size(), notices_before_retries + 1, "retry: one notice for the whole streak")
	# A fresh widget action refills the budget; a quit-style flush still lands.
	settings_writes["fail"] = false
	zoom_slider.value = 1.25
	zoom_slider.emit_signal("value_changed", 1.25)
	assert_eq(main_scene._settings_save_retries_left, main_scene.SETTINGS_SAVE_MAX_RETRIES, "retry: a new request refills the budget")
	assert_true(main_scene.flush_settings_save(), "retry: flush works after exhaustion")
	assert_eq(settings_writes["count"], 1, "retry: queued value finally lands")
	assert_false(main_scene._settings_save_pending, "retry: queue drained")
	assert_true(live_timer.is_stopped(), "retry: success stops the timer")

	# ── validate_settings: corrupt settings heal instead of crashing boot ──
	# load_settings() used to merge the raw file unchecked; float() on a
	# null/Dictionary/empty-string zoom_factor aborted _ready(), and
	# numeric-string or empty zoom parsed to 0.0 → 1px tiles (issue #490).
	# The heal is pure, so it runs directly on the stub instance.
	var corrupt_cases := [
		{"name": "heal: zoom_factor null boots default", "raw": {"zoom_factor": null}, "key": "zoom_factor", "want": 1.0},
		{"name": "heal: zoom_factor Dictionary boots default", "raw": {"zoom_factor": {"a": 1}}, "key": "zoom_factor", "want": 1.0},
		{"name": "heal: zoom_factor empty string boots default", "raw": {"zoom_factor": ""}, "key": "zoom_factor", "want": 1.0},
		{"name": "heal: zoom_factor numeric string boots default", "raw": {"zoom_factor": "1.5"}, "key": "zoom_factor", "want": 1.0},
		{"name": "heal: zoom_factor zero clamps to slider min", "raw": {"zoom_factor": 0.0}, "key": "zoom_factor", "want": Constants.ZOOM_MIN},
		{"name": "heal: zoom_factor huge clamps to slider max", "raw": {"zoom_factor": 99.0}, "key": "zoom_factor", "want": Constants.ZOOM_MAX},
		{"name": "heal: tick_speed string falls back to tier", "raw": {"tick_speed": "fast"}, "key": "tick_speed", "want": 0},
		{"name": "heal: tick_speed negative clamps into tiers", "raw": {"tick_speed": -3}, "key": "tick_speed", "want": 0},
		{"name": "heal: tick_speed huge clamps into tiers", "raw": {"tick_speed": 99}, "key": "tick_speed", "want": main.TICK_SPEEDS.size() - 1},
		{"name": "heal: tick_speed integral float accepted", "raw": {"tick_speed": 1.0}, "key": "tick_speed", "want": 1},
		{"name": "heal: focus_mode int falls back to default", "raw": {"focus_mode": 1}, "key": "focus_mode", "want": false},
		{"name": "heal: focus_mode string falls back to default", "raw": {"focus_mode": "yes"}, "key": "focus_mode", "want": false},
		{"name": "heal: dock_anchor unknown falls back to bottom", "raw": {"dock_anchor": "top"}, "key": "dock_anchor", "want": "bottom"},
		{"name": "heal: dock_anchor wrong type falls back to bottom", "raw": {"dock_anchor": 7}, "key": "dock_anchor", "want": "bottom"},
	]
	for corrupt_case in corrupt_cases:
		var healed: Dictionary = main.validate_settings(corrupt_case["raw"])
		assert_eq(healed.get(corrupt_case["key"]), corrupt_case["want"], corrupt_case["name"])

	# Unknown keys pass through untouched for forward compatibility.
	assert_eq(main.validate_settings({"future_key": "v"}).get("future_key"), "v", "heal: unknown keys pass through")

	# The integral-float tick tier is coerced to a real int, not left as float.
	assert_eq(typeof(main.validate_settings({"tick_speed": 1.0})["tick_speed"]), TYPE_INT, "heal: tick_speed coerced to int")

	# Valid values survive untouched (round-trip unchanged), and the healed
	# zoom feeds tile math without crashing.
	var valid: Dictionary = main.validate_settings({"dock_anchor": "left", "tick_speed": 2, "focus_mode": true, "zoom_factor": 1.5})
	assert_eq(valid.get("dock_anchor"), "left", "heal: valid dock_anchor unchanged")
	assert_eq(valid.get("tick_speed"), 2, "heal: valid tick_speed unchanged")
	assert_eq(valid.get("focus_mode"), true, "heal: valid focus_mode unchanged")
	assert_eq(valid.get("zoom_factor"), 1.5, "heal: valid zoom_factor unchanged")
	main.settings = valid
	assert_true(main.tile_size_for_anchor("left", Rect2i(0, 0, 1920, 1080)).x > 0, "heal: healed zoom feeds tile math")

	main.free()
	main_scene.free()
	dock_option.free()
	tick_slider.free()
	tick_label.free()
	tick_timer.free()
	autoload_gs.use_local_storage = prior_use_local_storage
	autoload_gs._local_storage_writer = prior_writer
	autoload_gs._local_storage_reader = prior_reader
	restore_user_data(previous_user_data)
