extends "res://tests/test_case.gd"

# =============================================================================
# Tests for issue #331 — save failures must be reported, not swallowed.
#
# Covers:
#   1. _write_text_file returns false on an empty path
#   2. _write_text_file returns false on a null-byte path
#   3. _write_text_file returns false on an unwritable path
#   4. save_game returns false when the underlying write fails
#   5. save_game returns true when the underlying write succeeds
#   6. (issue #379) a second forced Save after a failed write re-attempts the
#      write instead of reporting success without saving
#   7. (issue #513) startup exit paths never write the empty state over the
#      existing save file — including the explicit Exit button chain
#      (exit_game), executed through a quit-recording probe
#   8. (issue #513) a colony created by the real bootstrap_state() path still
#      flushes on exit, even with the startup menu showing (game_active = false)
#   9. (issue #513 review) the load gate and the persist guard are both
#      type-strict on resources, so no save that loads can skip its exit flush
#  10. (issue #520) _load_failed at the cold startup menu seeds the events
#      array and redraws the event drawer, so the notice is never dropped
#  11. (issue #540) the two pre-load restore rejections in
#      _confirm_restore_backup surface the same way at the cold startup menu
#  12. (issue #595 review) a failed restore that lost the live save
#      re-applies its kept staging capture at the startup menu — the newest
#      colony, never an older undo slot it must not consume; one that
#      left the live save intact never touches it
#  13. (issue #621) a preserving restore-metadata write whose direct restore
#      also failed surfaces the stranded identity-sidecar / txn-marker bytes
#      in the failure notice, and a fresh instance still refuses the capture
#  18. (issue #621 review) a direct restore that stops short of the full
#      payload leaves no partial file to suppress the stranded-sibling notice
#  19. (issue #621 review) a newer stranded sibling supersedes an older
#      tracked one, so the notice names the most recent failed write's bytes
#      while distinct older bytes are kept
#  20. (issue #621 review) a partial direct restore that cannot be removed
#      is moved aside, and when that also fails the stranded sibling stays
#      queryable despite the leftover partial at the destination
# =============================================================================

const GameStateScript := preload("res://scripts/game_state.gd")

# Count of GameState.save_game invocations while a forced-failure hook is
# installed (Flow 6). A member (not a local) so the injected lambda can mutate
# it — a lambda captures `self`, not enclosing locals.
var _save_call_count := 0

# In-memory fake web storage for Flow 11's backup-flow injection points
# (same hooks test_web_backup.gd drives); keys rejected by the fake writer.
var _fake_ls := {}
var _fake_fail_write_keys := {}


## Loads the quit-recording main.gd subclass (tests/startup_exit_probe.gd)
## used by Flow 7 to execute the startup Exit button chain without ending
## the test runner. Must stay a runtime load(): the probe extends main.gd,
## and a static dependency would compile main.gd before the GameState
## autoload exists, which fails in --script mode.
func _startup_exit_probe_script() -> GDScript:
	return load("res://tests/startup_exit_probe.gd")

func run_tests() -> void:
	var previous_user_data := capture_user_data()

	# Autoloads are not running in --script mode — instantiate game_state.gd
	# manually (same pattern as test_save_backup.gd).
	var game_state_script := load("res://scripts/game_state.gd")
	var gs = game_state_script.new()
	root.add_child(gs)
	await process_frame

	flow_write_text_file_returns_false_for_empty_path(gs)
	flow_write_text_file_returns_false_for_unwritable_path(gs)
	flow_save_game_returns_false_when_write_fails(gs)
	flow_save_game_returns_true_on_successful_write(gs)
	flow_atomic_save_preserves_destination(gs)
	flow_second_save_click_retries_after_failure()
	flow_startup_exit_never_touches_save()
	await flow_initialized_colony_flushes_on_exit()
	await flow_settings_failure_keeps_exit_open()
	flow_both_guards_reject_non_dictionary_resources()
	await flow_cold_load_failure_notice_reaches_drawer()
	await flow_cold_restore_rejection_notices_reach_drawer()
	await flow_failed_restore_recovers_lost_live_save()
	flow_text_double_failure_surfaces_recovery_path(gs)
	flow_save_failure_notice_names_stranded_recovery()
	flow_new_game_double_failure_notice_names_stranded_recovery()
	flow_preserving_text_write_arms(gs)
	await flow_stranded_restore_metadata_surfaces_in_notice()
	flow_partial_restore_write_keeps_sibling_queryable()
	flow_newer_stranding_supersedes_older_sibling()
	flow_unremovable_partial_restore_keeps_sibling_queryable()
	restore_user_data(previous_user_data)


# ---------------------------------------------------------------------------
# Flow 1: empty path is rejected
# ---------------------------------------------------------------------------

func flow_write_text_file_returns_false_for_empty_path(gs: Node) -> void:
	print("\n=== Flow 1: _write_text_file rejects empty path ===")
	assert_eq(
		gs._write_text_file("", "{}"),
		false,
		"_write_text_file returns false for an empty path"
	)


# ---------------------------------------------------------------------------
# Flow 2: unwritable path is rejected
# ---------------------------------------------------------------------------

func flow_write_text_file_returns_false_for_unwritable_path(gs: Node) -> void:
	print("\n=== Flow 2: _write_text_file rejects unwritable path ===")
	assert_eq(
		gs._write_text_file("/this/path/does/not/exist/windowstead_save.json", "{}"),
		false,
		"_write_text_file returns false when FileAccess.open fails"
	)


# ---------------------------------------------------------------------------
# Flow 4: save_game reports a failed write
# ---------------------------------------------------------------------------

func flow_save_game_returns_false_when_write_fails(gs: Node) -> void:
	print("\n=== Flow 4: save_game returns false on failed write ===")
	var saved_local: bool = gs.use_local_storage
	gs.use_local_storage = false
	assert_eq(
		gs.save_game({"tick": 1}, "/this/path/does/not/exist/windowstead_save.json"),
		false,
		"save_game returns false when the underlying write fails"
	)
	gs.use_local_storage = saved_local


# ---------------------------------------------------------------------------
# Flow 5: save_game reports a successful write
# ---------------------------------------------------------------------------

func flow_save_game_returns_true_on_successful_write(gs: Node) -> void:
	print("\n=== Flow 5: save_game returns true on successful write ===")
	var saved_local: bool = gs.use_local_storage
	var tmp := "user://_windowstead_test_save_success.json"
	gs.use_local_storage = false
	assert_eq(
		gs.save_game({"tick": 1}, tmp),
		true,
		"save_game returns true when the underlying write succeeds"
	)
	# Clean up
	var dir := DirAccess.open("user://")
	if dir != null and dir.file_exists(tmp):
		dir.remove(tmp)
	gs.use_local_storage = saved_local


# ---------------------------------------------------------------------------
# Flow 6: (issue #379) a second forced Save after a failed write re-attempts
# the write instead of reporting success without saving.
#
# persist() used to clear sim.dirty *before* the write, so after a failed
# write a fast second Save click hit the `if not sim.dirty: return true`
# early-return and the caller pushed "Game saved" without writing. Now the
# dirty flag only clears on a successful write, so a forced save always
# re-invokes GameState.save_game.
# ---------------------------------------------------------------------------

func flow_atomic_save_preserves_destination(gs: Node) -> void:
	print("\n=== Flow 5b: a partial save write preserves the destination ===")
	gs.use_local_storage = false
	gs.clear_game()
	assert_true(gs.save_game({"tick": 1}), "fixture: the original save lands")
	var before := read_user_text(String(gs.SAVE_PATH))
	var previous_hook: Callable = gs._copy_write_hook
	gs._copy_write_hook = func(tmp_path: String, content: String) -> bool:
		var file := FileAccess.open(tmp_path, FileAccess.WRITE)
		if file == null:
			return false
		file.store_string(content.substr(0, 3))
		file.close()
		return true
	var saved: bool = gs.save_game({"tick": 2})
	gs._copy_write_hook = previous_hook
	assert_false(saved, "the partial save is reported as failed")
	assert_eq(read_user_text(String(gs.SAVE_PATH)), before,
		"the partial save leaves the original bytes intact")


func flow_second_save_click_retries_after_failure() -> void:
	print("\n=== Flow 6: second forced Save re-attempts after a failed write ===")
	# main.gd references the GameState autoload — load at runtime, not preload.
	var main_script: GDScript = load("res://scripts/main.gd")
	var main: Control = main_script.new()
	# The GameState autoload is registered once the engine has booted, so
	# persist() writes through it. Force every write to fail and count calls.
	var gs: Node = root.get_node("GameState")
	_save_call_count = 0
	gs._save_game_hook = func(_data: Dictionary, _path: String) -> bool:
		_save_call_count += 1
		return false

	# Issue #513: persist() now skips writes without a persistable colony
	# shape, so the mock state must carry a resources dictionary.
	main.state = {"tick": 0, "resources": {}, "events": []}
	main._mark_dirty()

	# First explicit Save click: the write fails.
	var first: bool = main.persist(true)
	assert_false(first, "first forced persist returns false when the write fails")
	assert_eq(_save_call_count, 1, "first forced persist invoked GameState.save_game once")
	# The core fix: dirty must stay set so the next forced save re-attempts.
	assert_true(main.sim.dirty, "sim.dirty stays true after a failed write")

	# Second explicit Save click immediately after the failure. Before the fix
	# this hit the dirty-skip early-return and returned true (→ "Game saved").
	var second: bool = main.persist(true)
	assert_false(second, "second forced persist returns false (re-attempts, does not report success)")
	assert_eq(_save_call_count, 2, "second forced persist re-invoked GameState.save_game")
	assert_true(main.sim.dirty, "sim.dirty still true after the second failed write")

	# The success branch (the only place "Game saved" is pushed) must not have
	# fired for either click.
	assert_false(
		_events_contain(main.state.get("events", []), "Game saved"),
		"no 'Game saved' event was pushed after failed writes"
	)

	# Once the write succeeds, a forced persist clears the dirty flag.
	gs._save_game_hook = func(_data: Dictionary, _path: String) -> bool:
		_save_call_count += 1
		return true
	var recovered: bool = main.persist(true)
	assert_true(recovered, "forced persist returns true once the write succeeds")
	assert_false(main.sim.dirty, "sim.dirty clears on a successful write")

	# Restore the real save path for any later flow.
	gs._save_game_hook = Callable(gs, "_save_game_impl")
	main.free()


# ---------------------------------------------------------------------------
# Flow 7: (issue #513) at the startup menu the in-memory state is empty, and
# every exit path (desktop close, web unload, explicit quit) calls
# persist(true). None of them may write, or the empty state clobbers the
# existing save file.
# ---------------------------------------------------------------------------

func flow_startup_exit_never_touches_save() -> void:
	print("\n=== Flow 7: startup exit paths never touch the save ===")
	var main_script: GDScript = load("res://scripts/main.gd")
	var main = main_script.new()
	var gs = root.get_node("GameState")
	# Executes the real Exit-button chain (exit_game) without quitting the
	# runner; see _startup_exit_probe_script().
	var exit_probe = _startup_exit_probe_script().new()

	# Part A: with the default empty state the guard must skip the write
	# entirely — the save hook is never invoked — and report success so the
	# quit paths stay quiet.
	_save_call_count = 0
	gs._save_game_hook = func(_data: Dictionary, _path: String) -> bool:
		_save_call_count += 1
		return false
	assert_false(
		main.has_persistable_colony(),
		"empty startup state is not persistable"
	)
	main._notification(Node.NOTIFICATION_WM_CLOSE_REQUEST)
	main._flush_save_on_unload([])
	exit_probe.exit_game()
	var quiet_skip: bool = main.persist(true)
	assert_true(quiet_skip, "persist(true) on empty state returns true (quiet skip)")
	assert_eq(_save_call_count, 0, "no save write happens on any startup exit path")
	assert_true(exit_probe.quit_requested, "the startup Exit chain quits after the flush attempt")
	exit_probe.quit_requested = false

	# Part B: with an existing save file on disk (real write path, no hook),
	# the same three calls must leave the file untouched.
	gs._save_game_hook = Callable(gs, "_save_game_impl")
	var saved_local: bool = gs.use_local_storage
	gs.use_local_storage = false
	var save_path: String = gs.SAVE_PATH

	# Snapshot the pre-existing file (if any) so cleanup can restore it.
	var existed_before := FileAccess.file_exists(save_path)
	var prior_text := FileAccess.get_file_as_string(save_path) if existed_before else ""

	assert_true(gs.save_game({"marker": "keep-me"}), "sentinel save seeded")
	main._notification(Node.NOTIFICATION_WM_CLOSE_REQUEST)
	main._flush_save_on_unload([])
	exit_probe.exit_game()
	var reloaded: Dictionary = gs.load_game()

	# Cleanup runs BEFORE the assertion: the sentinel overwrote the real
	# user:// slot, and a failure must not leave {"marker":"keep-me"}
	# behind as the player's save.
	if existed_before:
		var restore_file := FileAccess.open(save_path, FileAccess.WRITE)
		restore_file.store_string(prior_text)
		restore_file = null
	else:
		var dir := DirAccess.open("user://")
		if dir != null and dir.file_exists(save_path):
			dir.remove(save_path)
	gs.use_local_storage = saved_local

	assert_eq(
		String(reloaded.get("marker", "")),
		"keep-me",
		"startup exit paths left the existing save file intact"
	)
	assert_true(exit_probe.quit_requested, "the startup Exit chain still quits with a save on disk")

	# Restore the real save path for any later flow.
	gs._save_game_hook = Callable(gs, "_save_game_impl")
	exit_probe.free()
	main.free()


# ---------------------------------------------------------------------------
# Flow 8: (issue #513 acceptance #2) the skip is keyed on the state's shape,
# not on the game_active flag — returning to the startup menu must still
# flush a real colony on desktop close and on web unload.
#
# The colony comes from the production bootstrap_state() call — the same one
# New Game makes — driven through the real main.tscn scene (its _ready wires
# the UI nodes bootstrap_state touches). A hand-crafted state dictionary
# could drift from what bootstrap actually seeds and still pass; seeding
# through the real path proves a freshly started colony is persistable.
# ---------------------------------------------------------------------------

func flow_initialized_colony_flushes_on_exit() -> void:
	print("\n=== Flow 8: bootstrapped colony still flushes on exit ===")
	var gs = root.get_node("GameState")
	# The save hook intercepts every write, so the flow never touches the
	# player's save file on disk.
	_save_call_count = 0
	gs._save_game_hook = func(_data: Dictionary, _path: String) -> bool:
		_save_call_count += 1
		return true

	var main: Node = load("res://scenes/main.tscn").instantiate()
	main.set_script(_startup_exit_probe_script())
	root.add_child(main)
	await process_frame
	# The colony tick timer would interleave debounced writes with the
	# counted exit flushes below.
	main.tick_timer.stop()

	# The real New Game path (main.gd: bootstrap_state(); game_active = true).
	# bootstrap_state() seeds the colony and force-persists it once itself.
	main.bootstrap_state()
	main.game_active = true
	assert_true(
		main.state.get("resources", null) is Dictionary,
		"bootstrap_state() seeds a Dictionary resources"
	)
	assert_true(
		main.has_persistable_colony(),
		"a freshly bootstrapped colony passes has_persistable_colony()"
	)
	assert_true(
		main.is_save_compatible(main.state),
		"a freshly bootstrapped colony also clears the load compatibility gate"
	)
	var writes: int = _save_call_count
	assert_true(writes >= 1, "bootstrap_state() force-persists the new colony")

	# Desktop close flushes the bootstrapped colony.
	main._mark_dirty()
	main._notification(Node.NOTIFICATION_WM_CLOSE_REQUEST)
	assert_eq(_save_call_count, writes + 1, "desktop close flushes an initialized colony")

	# Startup menu showing (game_active = false) must not block the unload
	# flush: the guard keys on the state's resources dictionary, not the flag.
	main.game_active = false
	main._mark_dirty()
	main._flush_save_on_unload([])
	assert_eq(_save_call_count, writes + 2, "unload flush writes even with the startup menu showing")

	# An explicit forced persist goes through as well.
	var flushed: bool = main.persist(true)
	assert_true(flushed, "forced persist returns true for a persistable colony")
	assert_eq(_save_call_count, writes + 3, "forced persist invoked GameState.save_game once more")

	# The explicit Save button keeps its own has_persistable_colony() branch
	# (the "duplicate" the review flagged; now an early return) precisely
	# because persist() skips quietly with true: without it a Save click at
	# the startup menu would claim "Game saved" after a skipped write — and
	# re-render the colony UI from a bare state. Pin the contract on a TRUE
	# cold start (state == {}, no events array yet): save_game seeds one so
	# the notice reaches the event drawer (sim.push_event drops messages
	# without it), the skip message shows, no write happens, and "Game
	# saved" never fires.
	main.state = {}
	main.save_game()
	assert_eq(_save_call_count, writes + 3, "Save click on a skipped write performs no write")
	assert_false(
		main.has_persistable_colony(),
		"the events array seeded by the skip notice is not a persistable colony"
	)
	assert_true(
		_events_contain(main.state.get("events", []), "nothing to save"),
		"Save click with no persistable colony reports nothing to save"
	)
	assert_false(
		_events_contain(main.state.get("events", []), "Game saved"),
		"skipped Save click never claims 'Game saved'"
	)

	# Review verification (issue #513): the skip notice seeds an events
	# array, which makes the bare state non-empty. Pin the two proxies that
	# seeding could affect. _on_tick's guard is `not game_active or
	# state.is_empty()` — with the seed, emptiness no longer closes it, so
	# game_active must (main.gd _on_tick; every other emptiness proxy was
	# migrated to has_persistable_colony() or never reads colony state).
	assert_false(main.state.is_empty(), "the skip notice seed makes the bare state non-empty by design")
	assert_false(main.game_active, "a cold start keeps game_active false after the seed")
	var tick_before: int = main.tick
	main._on_tick()
	assert_eq(main.tick, tick_before, "the seeded placeholder cannot start the colony tick")
	assert_eq(_save_call_count, writes + 3, "the seeded placeholder triggers no tick-path write")

	# set_menu_mode(CLOSED) in the skip branch retires only the menu popup:
	# it toggles sidebar_scroll and its panels (main.gd set_menu_mode), never
	# the world strip (Root/Left/WorldPanel) or the separate top_level
	# startup panel, which show/hide_startup_menu owns.
	assert_false(main.sidebar_scroll.visible, "the skip branch leaves the menu popup closed")
	assert_true(main.world_panel.visible, "the skip branch never hides the world strip")
	assert_true(main.startup_panel.visible, "the skip branch leaves the startup panel showing")

	# And the Exit chain flushes a PERSISTABLE colony before quitting: same
	# counting hook, so exit_game()'s write is observed as a save_game call
	# (Flow 7 covers only the no-colony skip through this chain).
	var exit_probe = _startup_exit_probe_script().new()
	exit_probe.state = {"tick": 0, "resources": {}, "events": []}
	exit_probe._mark_dirty()
	exit_probe.exit_game()
	assert_eq(_save_call_count, writes + 4, "exit_game() flushes a persistable colony before quitting")
	assert_true(exit_probe.quit_requested, "exit_game() quits after the flush")
	exit_probe.free()

	# Restore the real save path for any later flow.
	gs._save_game_hook = Callable(gs, "_save_game_impl")
	main.free()


# ---------------------------------------------------------------------------
# Flow 9: (issue #513 review) the persist guard skips writes for states whose
# resources value is not a Dictionary — so it must match the load gate's own
# strictness, or a legacy save with, say, resources = "wood" could load and
# then silently skip its exit flush. Both guards reject every non-Dictionary
# shape, including a missing key and an explicit null.
# ---------------------------------------------------------------------------

func flow_settings_failure_keeps_exit_open() -> void:
	print("\n=== Flow 8b: settings-only failure keeps Exit open ===")
	var gs = root.get_node("GameState")
	var previous_local: bool = gs.use_local_storage
	var previous_writer: Callable = gs._local_storage_writer
	var previous_reader: Callable = gs._local_storage_reader
	var previous_save_hook: Callable = gs._save_game_hook
	var previous_identity_bound: bool = gs._save_identity_bound
	var previous_identity: String = gs._save_identity
	var writes := {}
	var save_calls := {}
	gs._save_identity_bound = false
	gs._save_identity = ""
	gs.use_local_storage = true
	gs._local_storage_reader = func(_key: String) -> Variant:
		return {}
	gs._local_storage_writer = func(key: String, _payload: String) -> bool:
		writes[key] = true
		return key != gs.SETTINGS_KEY
	gs._save_game_hook = func(data: Dictionary, path: String) -> bool:
		save_calls["called"] = true
		return gs._save_game_impl(data, path)
	var main: Node = load("res://scenes/main.tscn").instantiate()
	main.set_script(_startup_exit_probe_script())
	root.add_child(main)
	await process_frame
	main.tick_timer.stop()
	main.state = {"tick": 0, "resources": {}, "events": []}
	main.game_active = true
	main._settings_save_pending = true
	assert_true(main.has_persistable_colony(), "fixture: the settings-only colony is persistable")
	assert_false(main._reset_gate_blocked, "fixture: the settings-only reset gate is clear")
	main.exit_game()
	assert_true(writes.has(gs.SETTINGS_KEY), "the settings write was attempted")
	assert_true(save_calls.has("called"), "fixture: persist reached GameState")
	assert_true(writes.has(gs.SAVE_KEY), "the colony write still succeeded")
	assert_false(main.quit_requested, "a settings-only failure prevents quit")
	main.free()
	gs.use_local_storage = previous_local
	gs._local_storage_writer = previous_writer
	gs._local_storage_reader = previous_reader
	gs._save_game_hook = previous_save_hook
	gs._save_identity_bound = previous_identity_bound
	gs._save_identity = previous_identity


func flow_both_guards_reject_non_dictionary_resources() -> void:
	print("\n=== Flow 9: load gate and persist guard both reject non-Dictionary resources ===")
	var main_script: GDScript = load("res://scripts/main.gd")
	var main = main_script.new()

	# Load gate: the resources check runs before any geometry, so these save
	# shapes never need to be grid-valid.
	assert_false(
		main.is_save_compatible({"tiles": [], "workers": [], "builds": []}),
		"load gate rejects a save with no resources key"
	)
	for bad in ["wood", 7, [1, 2], null]:
		assert_false(
			main.is_save_compatible({"resources": bad, "tiles": [], "workers": [], "builds": []}),
			"load gate rejects resources of type %s" % type_string(typeof(bad))
		)

	# Persist guard: same strictness, so the two predicates accept exactly the
	# same state shape.
	for bad in ["wood", 7, [1, 2], null]:
		main.state = {"tick": 1, "resources": bad}
		assert_false(
			main.has_persistable_colony(),
			"persist guard rejects resources of type %s" % type_string(typeof(bad))
		)
	main.state = {"tick": 1}
	assert_false(main.has_persistable_colony(), "persist guard rejects a missing resources key")

	main.free()


# ---------------------------------------------------------------------------
# Flow 10: (issue #520) clicking Load Game at the cold startup menu with no
# (or an incompatible) save must surface why nothing loaded. At a true cold
# start `state` is {} and sim.push_event drops messages with no events array
# (colony_sim.gd:190), so _load_failed seeds one and redraws the drawer —
# the same three steps the #516 no-colony save notice uses. The seeded bare
# state stays non-persistable (no resources Dictionary), so it can never
# reach the disk (Flow 8's reasoning applies unchanged).
# ---------------------------------------------------------------------------

func flow_cold_load_failure_notice_reaches_drawer() -> void:
	print("\n=== Flow 10: cold _load_failed surfaces the notice ===")
	var gs = root.get_node("GameState")
	# The save hook intercepts every write, so this flow never touches the
	# player's save file on disk.
	_save_call_count = 0
	gs._save_game_hook = func(_data: Dictionary, _path: String) -> bool:
		_save_call_count += 1
		return true

	# The real scene (not a bare script instance): _load_failed →
	# set_menu_mode needs the wired UI nodes, and the drawer label is the
	# surface the player actually sees at the startup menu.
	var main: Node = load("res://scenes/main.tscn").instantiate()
	root.add_child(main)
	await process_frame
	main.tick_timer.stop()

	# Cold startup menu: no colony in memory.
	main.state = {}
	main._load_failed("No compatible save found. The colony keeps improvising.")

	assert_true(
		_events_contain(main.state.get("events", []), "No compatible save found"),
		"the load-failure notice lands in state.events from a cold {} state"
	)
	assert_true(
		main.event_drawer_label.text.contains("No compatible save found"),
		"the event drawer shows the load-failure notice at the startup menu"
	)
	assert_false(
		main.has_persistable_colony(),
		"the events array seeded by the load notice is not a persistable colony"
	)
	assert_eq(_save_call_count, 0, "the seeded bare state never reaches the save path")

	# The incompatible-save message must surface the same way (same call,
	# different text — pin the second startup-menu message from the issue).
	main._load_failed("Save incompatible with current layout. Colony keeps improvising.")
	assert_true(
		_events_contain(main.state.get("events", []), "Save incompatible"),
		"the incompatible-save notice lands in state.events too"
	)
	assert_true(
		main.event_drawer_label.text.contains("Save incompatible"),
		"the event drawer shows the latest load-failure notice"
	)

	# Verification (issue #520 review): the zero-write assertion above is only
	# meaningful if the hooked instance is the one main.gd persists through.
	# Positive control: a persistable state forced through main.persist() must
	# bump the counter, proving the hook sits on main's own write path (the
	# same counted-flush reasoning Flow 6/8 rely on).
	main.state = {"tick": 0, "resources": {}, "events": []}
	main._mark_dirty()
	assert_true(main.persist(true), "forced persist succeeds through the installed hook")
	assert_eq(_save_call_count, 1, "the hook intercepts main.gd's own save path")

	# Restore the real save path for any later flow.
	gs._save_game_hook = Callable(gs, "_save_game_impl")
	main.free()


# ---------------------------------------------------------------------------
# Flow 11: (issue #540) confirming Restore Backup at the cold startup menu
# with an empty or unreadable backup set must say why nothing was restored.
# Both rejections return BEFORE any load runs, so the #520 drop applies:
# state is {}, sim.push_event discards the notice, and no renderer redraws
# the drawer. They now go through the same _push_startup_notice() seed →
# push → redraw path as _load_failed(). The backup list, validation, and
# restore resolve against the fake web storage (the injection points
# test_web_backup.gd uses), so this flow never touches user://, and the
# counted save hook pins that no rejection ever reaches the save path.
# ---------------------------------------------------------------------------

func flow_cold_restore_rejection_notices_reach_drawer() -> void:
	print("\n=== Flow 11: cold restore-rejection notices surface (issue #540) ===")
	var gs = root.get_node("GameState")
	_save_call_count = 0
	gs._save_game_hook = func(_data: Dictionary, _path: String) -> bool:
		_save_call_count += 1
		return true

	# The real scene: the drawer label is the surface the player sees, and
	# _confirm_restore_backup uses the wired confirmation panel.
	var main: Node = load("res://scenes/main.tscn").instantiate()
	root.add_child(main)
	await process_frame
	main.tick_timer.stop()

	var prior_mode: bool = gs.use_local_storage
	var prior_reader: Callable = gs._local_storage_reader
	var prior_writer: Callable = gs._local_storage_writer
	gs.use_local_storage = true
	gs._local_storage_reader = func(key: String) -> Dictionary:
		if not _fake_ls.has(key):
			return {}
		var parsed: Variant = JSON.parse_string(String(_fake_ls[key]))
		return parsed if parsed is Dictionary else {}
	gs._local_storage_writer = func(key: String, payload: String) -> bool:
		if _fake_fail_write_keys.has(key):
			return false
		_fake_ls[key] = payload
		return true

	# Case A: no backups exist. The confirmation handler must reject and
	# report from a cold {} state instead of dropping the notice.
	main.state = {}
	main._confirm_restore_backup()
	assert_true(
		_events_contain(main.state.get("events", []), "Restore not started"),
		"the rejected-backup notice lands in state.events from a cold {} state"
	)
	assert_true(
		main.event_drawer_label.text.contains("Restore not started"),
		"the event drawer shows the restore rejection at the startup menu"
	)
	assert_false(
		main.has_persistable_colony(),
		"the events array seeded by the restore rejection is not a persistable colony"
	)
	assert_eq(_save_call_count, 0, "a rejected restore never reaches the save path")

	# Case B: a backup that passes both load gates, but restoring it would
	# need the live-save snapshot (issue #525), and the staging write for
	# that snapshot fails — GameState aborts BEFORE overwriting the live
	# save (issue #595 stages first, so the abort gate is the staging
	# write), and the second rejection must surface from a cold {} state
	# as well.
	main.state = {}
	var live_save_text := JSON.stringify(_restore_fixture_save(9))
	_fake_ls[GameStateScript.BACKUP_STORAGE_KEY] = JSON.stringify(
		{"windowstead-backup-zz_valid": _restore_fixture_save(7)})
	_fake_ls[GameStateScript.SAVE_KEY] = live_save_text
	_fake_fail_write_keys[GameStateScript.UNDO_STAGE_KEY] = true
	main._confirm_restore_backup()
	assert_true(
		_events_contain(main.state.get("events", []), "could not be captured or overwritten"),
		"the aborted-restore notice lands in state.events from a cold {} state"
	)
	assert_true(
		main.event_drawer_label.text.contains("could not be captured or overwritten"),
		"the event drawer shows the latest rejection notice"
	)
	assert_false(
		main.has_persistable_colony(),
		"the state seeded by the aborted-restore notice is still not persistable"
	)
	assert_eq(_save_call_count, 0, "the aborted restore never reaches the save path")
	assert_eq(String(_fake_ls.get(GameStateScript.SAVE_KEY, "")), live_save_text,
		"the aborted restore leaves the live save payload untouched")
	assert_false(_fake_ls.has(GameStateScript.UNDO_SAVE_KEY),
		"the failed snapshot never arms the undo slot")

	# Restore the real storage path for any later flow.
	gs.use_local_storage = prior_mode
	gs._local_storage_reader = prior_reader
	gs._local_storage_writer = prior_writer
	_fake_ls = {}
	_fake_fail_write_keys = {}
	gs._save_game_hook = Callable(gs, "_save_game_impl")
	main.free()


# ---------------------------------------------------------------------------
# Flow 12: (issue #595 review) _confirm_restore_backup is the only
# production caller of restore_backup(), so it must surface the kept
# capture, not just fail quietly: a replace double-failure leaves the
# live save only in the .old sibling with its in-app copy in the staging
# slot. A failure that leaves the live save intact must NOT re-apply a
# capture over it. The recovery must re-apply the failed restore's own
# staging capture — the newest colony — and never the older undo slot,
# which it must not consume either.
# ---------------------------------------------------------------------------

func flow_failed_restore_recovers_lost_live_save() -> void:
	print("\n=== Flow 12: a failed restore recovers a lost live save from the kept capture (issue #595 review) ===")
	var gs: Node = root.get_node("GameState")
	gs.clear_game()
	var main: Node = load("res://scenes/main.tscn").instantiate()
	root.add_child(main)
	await process_frame
	main.tick_timer.stop()
	main.state = {}

	gs.save_game(_restore_fixture_save(5))
	var backup: String = gs.backup_save()
	if not assert_true(not backup.is_empty(), "backup exists for the recovery flow"):
		main.free()
		return
	gs.save_game(_restore_fixture_save(200))

	# Case A: Windows-shaped replace double-failure (same shape as
	# test_save_backup.gd flow 3g6): the live save ends absent, and the
	# startup handler must re-apply the kept staging capture.
	var save_stale := String(gs._copy_stale_path(String(gs.SAVE_PATH)))
	var previous_os_hook: Callable = gs._os_has_feature_hook
	gs._os_has_feature_hook = func(feature: String) -> bool: return feature == "windows"
	var previous_rename: Callable = gs._rename_hook
	# Fail exactly the two replace-arm renames (move-in, then rollback);
	# the recovery copy the handler makes afterwards must pass.
	var blocked := [0]
	gs._rename_hook = func(from_path: String, to_path: String) -> int:
		if to_path == String(gs.SAVE_PATH) and from_path != String(gs.SAVE_PATH) and blocked[0] < 2:
			blocked[0] += 1
			return ERR_FILE_CANT_WRITE
		return gs._rename_file(from_path, to_path)
	main._confirm_restore_backup()
	assert_eq(blocked[0], 2, "the double failure blocked the move-in and the rollback renames")
	gs._rename_hook = previous_rename
	gs._os_has_feature_hook = previous_os_hook

	assert_true(
		_events_contain(main.state.get("events", []), "recovered from the pre-restore snapshot"),
		"the double-failure recovery notice lands in state.events")
	assert_true(
		main.event_drawer_label.text.contains("recovered from the pre-restore snapshot"),
		"the event drawer shows the recovery notice")
	assert_eq(int(gs.load_game().get("tick", -1)), 200,
		"the kept capture is re-applied over the lost live save")
	assert_false(FileAccess.file_exists(String(gs.UNDO_STAGE_PATH)),
		"the recovery consumed the staging capture")
	assert_false(gs.restore_is_pending(), "the recovery leaves nothing pending")
	GameStateScript._remove_if_exists(save_stale)

	# Case B: a native replace that fails with the live save intact must
	# keep the generic notice and leave both the live save and the kept
	# capture alone — an intact save is never overwritten by a capture.
	main.state = {}
	var save_tmp := String(gs._copy_tmp_path(String(gs.SAVE_PATH)))
	gs._rename_hook = func(from_path: String, to_path: String) -> int:
		if from_path == save_tmp and to_path == String(gs.SAVE_PATH):
			return ERR_FILE_CANT_WRITE
		return gs._rename_file(from_path, to_path)
	main._confirm_restore_backup()
	gs._rename_hook = previous_rename

	assert_true(
		_events_contain(main.state.get("events", []), "could not be captured or overwritten"),
		"the intact-save failure keeps the generic notice")
	assert_false(
		_events_contain(main.state.get("events", []), "recovered from"),
		"an intact live save is never reported as recovered")
	assert_eq(int(gs.load_game().get("tick", -1)), 200,
		"the intact live save is untouched by the failed restore")
	assert_true(FileAccess.file_exists(String(gs.UNDO_STAGE_PATH)),
		"the failed restore keeps its staging capture")

	# Case C: the recovery slot preference (issue #595 review). An earlier
	# successful restore fills the undo slot with an older snapshot; the next
	# restore double-fails and destroys the live save. Recovery must re-apply
	# the failed restore's own staging capture — the newest colony — and must
	# not consume the older undo snapshot the failed restore never earned.
	main.state = {}
	gs.clear_game()
	gs.save_game(_restore_fixture_save(5))
	var backup_a: String = gs.backup_save()
	if not assert_true(not backup_a.is_empty(), "first backup exists for the recovery-preference flow"):
		main.free()
		return
	gs.save_game(_restore_fixture_save(50))
	var backup_b: String = gs.backup_save()
	if not assert_true(not backup_b.is_empty(), "second backup exists for the recovery-preference flow"):
		main.free()
		return
	gs.save_game(_restore_fixture_save(100))
	# Restore #1 lands: the undo slot holds the pre-restore save (tick 100).
	main._confirm_restore_backup()
	assert_eq(int(gs.load_game().get("tick", -1)), 50,
		"the first restore applied the latest backup")
	assert_eq(int(gs.load_game(String(gs.UNDO_SAVE_PATH)).get("tick", -1)), 100,
		"the undo slot holds the first restore's pre-restore save")
	# Restore #2 hits the Windows-shaped replace double-failure: the live
	# save (tick 50) is destroyed and its in-app copy stays in staging.
	var save_stale_c := String(gs._copy_stale_path(String(gs.SAVE_PATH)))
	gs._os_has_feature_hook = func(feature: String) -> bool: return feature == "windows"
	var blocked_c := [0]
	gs._rename_hook = func(from_path: String, to_path: String) -> int:
		if to_path == String(gs.SAVE_PATH) and from_path != String(gs.SAVE_PATH) and blocked_c[0] < 2:
			blocked_c[0] += 1
			return ERR_FILE_CANT_WRITE
		return gs._rename_file(from_path, to_path)
	main._confirm_restore_backup()
	assert_eq(blocked_c[0], 2, "the double failure blocked the move-in and the rollback renames")
	gs._rename_hook = previous_rename
	gs._os_has_feature_hook = previous_os_hook
	assert_true(
		_events_contain(main.state.get("events", []), "recovered from the pre-restore snapshot"),
		"the recovery notice lands in state.events")
	assert_eq(int(gs.load_game().get("tick", -1)), 50,
		"recovery re-applied the failed restore's staging capture, not the older undo slot")
	assert_eq(int(gs.load_game(String(gs.UNDO_SAVE_PATH)).get("tick", -1)), 100,
		"the failed restore never removed the previous undo snapshot")
	assert_false(FileAccess.file_exists(String(gs.UNDO_STAGE_PATH)),
		"the recovery consumed the staging capture")
	GameStateScript._remove_if_exists(save_stale_c)

	# Leave no test colony, capture, or backup behind.
	gs.clear_game()
	var dir := DirAccess.open("user://")
	if dir != null:
		var file_name := dir.get_next()
		while file_name != "":
			if file_name.begins_with(GameStateScript.BACKUP_PREFIX):
				dir.remove(file_name)
			file_name = dir.get_next()
		dir.list_dir_end()
	main.free()


func flow_text_double_failure_surfaces_recovery_path(gs: Node) -> void:
	print("\n=== Flow 13: text-write double failure surfaces recovery path ===")
	gs.use_local_storage = false
	var save_path := String(gs.SAVE_PATH)
	var stale_path := String(gs._copy_stale_path(save_path))
	GameStateScript._remove_if_exists(stale_path)

	assert_true(gs._write_text_file(save_path, "OLD-COLONY"),
		"fixture: the live save lands")
	var previous_os_hook: Callable = gs._os_has_feature_hook
	var previous_rename: Callable = gs._rename_hook
	gs._os_has_feature_hook = func(feature: String) -> bool: return feature == "windows"
	gs._rename_hook = func(from_path: String, to_path: String) -> int:
		if to_path == save_path and from_path != save_path:
			return ERR_FILE_CANT_WRITE
		return gs._rename_file(from_path, to_path)
	var failed: bool = gs._write_text_file(save_path, "NEW-COLONY")
	gs._os_has_feature_hook = previous_os_hook
	gs._rename_hook = previous_rename
	assert_false(failed, "the double failure reports failure")
	assert_false(FileAccess.file_exists(save_path),
		"the live path is vacated by the double failure")
	assert_false(gs.has_live_save(),
		"the stranded bytes are not auto-resurrected as a live save")
	var recovery: String = gs.text_recovery_path(save_path)
	if not assert_true(not recovery.is_empty(),
			"text_recovery_path names the stranded sibling"):
		GameStateScript._remove_if_exists(stale_path)
		return
	assert_eq(recovery, stale_path,
		"the first stranding uses the deterministic staged sibling")
	assert_eq(read_user_text(recovery), "OLD-COLONY",
		"the stranded sibling holds the destination's previous bytes")

	assert_true(gs._write_text_file(save_path, "MID-COLONY"),
		"fixture: the live save is restored for the second failure")
	gs._os_has_feature_hook = func(feature: String) -> bool: return feature == "windows"
	var second_recovery := [""]
	gs._rename_hook = func(from_path: String, to_path: String) -> int:
		if from_path == save_path and to_path != save_path \
				and second_recovery[0].is_empty():
			second_recovery[0] = to_path
		if to_path == save_path and from_path != save_path:
			return ERR_FILE_CANT_WRITE
		return gs._rename_file(from_path, to_path)
	failed = gs._write_text_file(save_path, "NEWER-COLONY")
	gs._os_has_feature_hook = previous_os_hook
	gs._rename_hook = previous_rename
	assert_false(failed, "the second double failure reports failure")
	var second: String = second_recovery[0]
	assert_true(not second.is_empty(),
		"the second stranding staged to a unique sibling")
	assert_ne(second, stale_path,
		"the second stranding avoided the occupied staged sibling")
	assert_true(FileAccess.file_exists(second),
		"the second stranded sibling remains on disk")
	assert_eq(read_user_text(second), "MID-COLONY",
		"the second stranded sibling holds the second failure's destination bytes")
	assert_eq(gs.text_recovery_path(save_path), second,
		"a newer stranding supersedes the older tracked sibling")
	assert_true(FileAccess.file_exists(stale_path),
		"the superseded distinct older sibling is kept")
	assert_eq(read_user_text(stale_path), "OLD-COLONY",
		"the kept older sibling still holds the first failure's bytes")

	DirAccess.remove_absolute(ProjectSettings.globalize_path(second))
	assert_eq(gs.text_recovery_path(save_path), "",
		"tracking clears when the tracked file no longer exists")

	GameStateScript._remove_if_exists(stale_path)
	GameStateScript._remove_if_exists(second)


func flow_save_failure_notice_names_stranded_recovery() -> void:
	print("\n=== Flow 14: save failure names stranded recovery path ===")
	var gs: Node = root.get_node("GameState")
	gs.clear_game()
	gs.use_local_storage = false
	var save_path := String(gs.SAVE_PATH)
	var stale_path := String(gs._copy_stale_path(save_path))
	GameStateScript._remove_if_exists(stale_path)

	assert_true(gs.save_game({"tick": 1, "resources": {}, "events": []}),
		"fixture: the live save lands through save_game")
	var previous_os_hook: Callable = gs._os_has_feature_hook
	var previous_rename: Callable = gs._rename_hook
	gs._os_has_feature_hook = func(feature: String) -> bool: return feature == "windows"
	gs._rename_hook = func(from_path: String, to_path: String) -> int:
		if to_path == save_path and from_path != save_path:
			return ERR_FILE_CANT_WRITE
		return gs._rename_file(from_path, to_path)
	var main_script: GDScript = load("res://scripts/main.gd")
	var main: Control = main_script.new()
	main.state = {"tick": 0, "resources": {}, "events": []}
	main._mark_dirty()
	var saved: bool = main.persist(true)
	gs._os_has_feature_hook = previous_os_hook
	gs._rename_hook = previous_rename
	assert_false(saved, "the double-failed persist reports failure")
	var recovery: String = gs.text_recovery_path(save_path)
	if not assert_true(not recovery.is_empty(),
			"the stranded recovery path is tracked on the autoload"):
		main.free()
		GameStateScript._remove_if_exists(stale_path)
		return
	assert_false(FileAccess.file_exists(save_path),
		"the live save path is absent after the double failure")
	assert_true(read_user_text(recovery).contains("\"tick\":1"),
		"the stranded sibling holds the pre-failure save bytes")
	var events: Array = main.state.get("events", [])
	assert_true(_events_contain(events, "Save failed"),
		"the save-failure notice lands")
	assert_true(_events_contain(events, recovery),
		"the notice names the stranded recovery path")

	DirAccess.remove_absolute(ProjectSettings.globalize_path(recovery))
	assert_eq(gs.text_recovery_path(save_path), "",
		"removing the stranded sibling clears tracking")
	var previous_writer: Callable = gs._copy_write_hook
	gs._copy_write_hook = func(_tmp_path: String, _content: String) -> bool:
		return false
	main._persist_failure_announced = false
	saved = main.persist(true)
	gs._copy_write_hook = previous_writer
	assert_false(saved, "the unstranded write failure still reports failure")
	var latest_events: Array = main.state.get("events", [])
	assert_true(not latest_events.is_empty(),
		"the second failure pushes a notice")
	assert_eq(String(latest_events[0].get("text", "")),
		"Save failed: colony progress is not being persisted.",
		"without a stranded recovery the generic notice stays unchanged")
	main.free()
	gs.clear_game()
	GameStateScript._remove_if_exists(stale_path)


## New Game double-failure: when the force-persist inside bootstrap_state()
## hits the Windows double-failure path (both the temp rename and the rollback
## rename fail), bootstrap_state() must capture the recovery path so the
## caller can surface it instead of discarding it via state = {}.
func flow_new_game_double_failure_notice_names_stranded_recovery() -> void:
	print("\n=== Flow 15: New Game double failure captures recovery path ===")
	var gs: Node = root.get_node("GameState")
	gs.clear_game()
	gs.use_local_storage = false
	var save_path := String(gs.SAVE_PATH)
	var stale_path := String(gs._copy_stale_path(save_path))
	GameStateScript._remove_if_exists(stale_path)

	assert_true(gs.save_game({"tick": 1, "resources": {}, "events": []}),
		"fixture: the live save lands through save_game")
	var previous_os_hook: Callable = gs._os_has_feature_hook
	var previous_rename: Callable = gs._rename_hook
	gs._os_has_feature_hook = func(feature: String) -> bool: return feature == "windows"
	gs._rename_hook = func(from_path: String, to_path: String) -> int:
		if to_path == save_path and from_path != save_path:
			return ERR_FILE_CANT_WRITE
		return gs._rename_file(from_path, to_path)
	var main_script: GDScript = load("res://tests/bootstrap_probe.gd")
	var main: Control = main_script.new()
	main.state = {"tick": 0, "resources": {}, "events": []}
	var identity: String = gs.live_save_identity()
	var bootstrapped: bool = main.bootstrap_state(identity)
	gs._os_has_feature_hook = previous_os_hook
	gs._rename_hook = previous_rename
	var recovery: String = gs.text_recovery_path(save_path)
	if not assert_true(not recovery.is_empty(),
			"the stranded recovery path is tracked on the autoload"):
		main.free()
		GameStateScript._remove_if_exists(stale_path)
		return
	assert_false(bootstrapped,
		"bootstrap_state reports the persist failure")
	assert_eq(main._bootstrap_recovery_path, recovery,
		"bootstrap_state captures the stranded recovery path")
	assert_false(FileAccess.file_exists(save_path),
		"the live save path is absent after the double failure")
	assert_true(read_user_text(recovery).contains("\"tick\":1"),
		"the stranded sibling holds the pre-failure save bytes")
	assert_true(main._reset_gate_blocked,
		"the failed bootstrap latches persist off")

	DirAccess.remove_absolute(ProjectSettings.globalize_path(recovery))
	assert_eq(gs.text_recovery_path(save_path), "",
		"removing the stranded sibling clears tracking")
	main.free()
	gs.clear_game()
	GameStateScript._remove_if_exists(stale_path)


## A schema-valid, bottom-anchor-compatible save payload for Flow 11's fake
## web backup (32x5 tiles, in-bounds worker — same fixture as
## tests/test_restore_backup_ui.gd).
func _restore_fixture_save(tick_value: int) -> Dictionary:
	var tiles: Array = []
	for _i in 32 * 5:
		tiles.append({"kind": "ground", "amount": 0, "resource": "", "build_kind": ""})
	return {
		"tick": tick_value,
		"resources": {"wood": 8, "stone": 4, "food": 2},
		"harvested": {"wood": 0, "stone": 0, "food": 2},
		"priority_order": ["build", "haul", "gather"],
		"workers": [{
			"name": "Jun",
			"pos": {"x": 2, "y": 2},
			"prev_pos": {"x": 2, "y": 2},
			"carrying": {},
			"task": {},
			"break_ticks": 0,
			"spawn_tick": 0,
		}],
		"tiles": tiles,
		"builds": [],
		"next_build_id": 1,
		"events": [],
		"dock_anchor": "bottom",
		"save_version": 2,
	}


## True when any event's text contains `needle`.
func _events_contain(events: Array, needle: String) -> bool:
	for entry in events:
		if String(entry.get("text", "")).contains(needle):
			return true
	return false

# ---------------------------------------------------------------------------
# Flow 16: the preserving text write arms (issue #618 review)
# ---------------------------------------------------------------------------
# _write_text_file_preserving_previous() restores the previous bytes when a
# Windows double-rename failure vacates the path, leaves the path absent when
# there was no previous file, and lands the new payload when the renames
# work.

func flow_preserving_text_write_arms(gs: Node) -> void:
	print("\n=== Flow 16: the preserving text write arms (issue #618 review) ===")
	var previous_use_local_storage: bool = gs.use_local_storage
	gs.use_local_storage = false
	var probe_path := "user://_windowstead_test_preserving_write.json"
	var stale_path := String(gs._copy_stale_path(probe_path))
	GameStateScript._remove_if_exists(probe_path)
	GameStateScript._remove_if_exists(stale_path)
	var previous_os_hook: Callable = gs._os_has_feature_hook
	var previous_rename: Callable = gs._rename_hook
	gs._os_has_feature_hook = func(feature: String) -> bool: return feature == "windows"
	gs._rename_hook = func(from_path: String, to_path: String) -> int:
		if to_path == probe_path and from_path != probe_path:
			return ERR_FILE_CANT_WRITE
		return gs._rename_file(from_path, to_path)

	# No previous file: the double failure leaves the path absent, and the
	# plain branch never stages anything, so no sibling is stranded.
	assert_false(gs._write_text_file_preserving_previous(probe_path, "NEW-COLONY"),
		"with no previous file the failed write reports failure")
	assert_false(FileAccess.file_exists(probe_path),
		"with no previous file the path stays absent")
	assert_false(FileAccess.file_exists(stale_path),
		"a failure with no previous file strands no sibling")

	# A previous file: the double failure vacates the path, and the helper
	# puts the previous bytes back before reporting the failure.
	gs._os_has_feature_hook = previous_os_hook
	gs._rename_hook = previous_rename
	assert_true(gs._write_text_file(probe_path, "OLD-COLONY"),
		"fixture: the previous file lands")
	gs._os_has_feature_hook = func(feature: String) -> bool: return feature == "windows"
	gs._rename_hook = func(from_path: String, to_path: String) -> int:
		if to_path == probe_path and from_path != probe_path:
			return ERR_FILE_CANT_WRITE
		return gs._rename_file(from_path, to_path)
	assert_false(gs._write_text_file_preserving_previous(probe_path, "NEW-COLONY"),
		"the vacating double failure reports failure")
	assert_eq(read_user_text(probe_path), "OLD-COLONY",
		"the vacated path holds the previous bytes again")
	assert_true(FileAccess.file_exists(stale_path),
		"the stranded sibling still holds a tracked copy")

	# A working rename: the new payload lands and the stranded sibling is
	# superseded by the successful replace.
	gs._os_has_feature_hook = previous_os_hook
	gs._rename_hook = previous_rename
	assert_true(gs._write_text_file_preserving_previous(probe_path, "NEWER-COLONY"),
		"the preserving write succeeds when the renames work")
	assert_eq(read_user_text(probe_path), "NEWER-COLONY",
		"the successful write lands the new payload")

	GameStateScript._remove_if_exists(probe_path)
	GameStateScript._remove_if_exists(stale_path)
	gs.use_local_storage = previous_use_local_storage


# ---------------------------------------------------------------------------
# Flow 17: stranded restore metadata surfaces in the failure notice (issue #621)
# ---------------------------------------------------------------------------
# A Windows double-rename failure vacates the identity sidecar, and when the
# preserving write's direct restore also fails, the previous sidecar bytes
# survive only at the tracked dot-prefixed sibling. The restore-failure notice
# must name that sibling instead of going generic — the same surfacing the
# save/settings notices do — while a fresh instance's identity gate still
# refuses the capture: the stranded sibling is never read back as the sidecar.
# The txn-marker destination surfaces the same stranded bytes through
# metadata_recovery_path().

func flow_stranded_restore_metadata_surfaces_in_notice() -> void:
	print("\n=== Flow 17: stranded restore metadata surfaces in the failure notice (issue #621) ===")
	var gs: Node = root.get_node("GameState")
	var previous_use_local_storage: bool = gs.use_local_storage
	gs.use_local_storage = false
	gs.clear_game()
	var sidecar_path := String(gs.UNDO_IDENTITY_PATH)
	var sidecar_stale := String(gs._copy_stale_path(sidecar_path))
	GameStateScript._remove_if_exists(sidecar_path)
	GameStateScript._remove_if_exists(sidecar_stale)

	gs.save_game(_restore_fixture_save(100))
	var backup: String = gs.backup_save()
	if not assert_true(not backup.is_empty(),
			"backup exists for the stranded-metadata flow"):
		gs.clear_game()
		gs.use_local_storage = previous_use_local_storage
		return
	gs.save_game(_restore_fixture_save(200))
	assert_eq(gs.restore_backup(), backup,
		"fixture: the first restore lands and arms the sidecar")
	var sidecar_before := read_user_text(sidecar_path)
	if not assert_true(not sidecar_before.is_empty(),
			"fixture: the sidecar exists before the failed rewrite"):
		gs.clear_game()
		gs.use_local_storage = previous_use_local_storage
		return

	# Windows-shaped double failure on the sidecar rewrite with a failing
	# direct restore: the previous sidecar bytes survive only at the tracked
	# dot-prefixed sibling.
	var previous_os_hook: Callable = gs._os_has_feature_hook
	var previous_rename: Callable = gs._rename_hook
	var previous_copy_write: Callable = gs._copy_write_hook
	gs._os_has_feature_hook = func(feature: String) -> bool: return feature == "windows"
	gs._rename_hook = func(from_path: String, to_path: String) -> int:
		if to_path == sidecar_path and from_path != sidecar_path:
			return ERR_FILE_CANT_WRITE
		return gs._rename_file(from_path, to_path)
	gs._copy_write_hook = func(tmp_path: String, content: String) -> bool:
		if tmp_path == sidecar_path:
			return false
		return gs._copy_write_impl(tmp_path, content)

	var main: Node = load("res://scenes/main.tscn").instantiate()
	root.add_child(main)
	await process_frame
	main.tick_timer.stop()
	main.state = {}
	main._confirm_restore_backup()
	gs._os_has_feature_hook = previous_os_hook
	gs._rename_hook = previous_rename
	gs._copy_write_hook = previous_copy_write

	var events: Array = main.state.get("events", [])
	assert_true(_events_contain(events, "could not be captured or overwritten"),
		"the restore-failure notice lands")
	var recovery: String = gs.metadata_recovery_path(sidecar_path)
	if not assert_true(not recovery.is_empty(),
			"the stranded sidecar sibling is queryable while the sidecar is vacated"):
		main.free()
		gs.clear_game()
		gs.use_local_storage = previous_use_local_storage
		return
	assert_true(_events_contain(events, recovery),
		"the failure notice names the stranded sidecar sibling")
	assert_true(main.event_drawer_label.text.contains(recovery),
		"the event drawer shows the stranded sidecar sibling")
	assert_false(FileAccess.file_exists(sidecar_path),
		"the failed preserving write leaves the sidecar path vacated")
	assert_eq(read_user_text(recovery), sidecar_before,
		"the stranded sibling holds the previous sidecar bytes")
	assert_eq(int(gs.load_game().get("tick", -1)), 100,
		"the aborted restore leaves the live save untouched")

	# A fresh instance still runs the identity gate: the stranded sibling is
	# never read back as the sidecar, so the capture over the newer live save
	# stays refused.
	var save_text := read_user_text(String(gs.SAVE_PATH))
	var fresh = GameStateScript.new()
	fresh.use_local_storage = false
	assert_false(fresh.load_game().is_empty(),
		"fixture: the fresh instance loads the live save")
	assert_eq(fresh.undo_restore_backup(), "",
		"the fresh instance refuses the capture over the stranded sidecar")
	assert_eq(read_user_text(String(gs.SAVE_PATH)), save_text,
		"the refused undo leaves the live save byte-identical")
	fresh.free()

	# The txn-marker destination surfaces the same way: a preserving write
	# that double-fails with a failing restore strands the previous marker.
	var marker_path := String(gs.UNDO_TXN_PATH)
	var marker_stale := String(gs._copy_stale_path(marker_path))
	GameStateScript._remove_if_exists(marker_path)
	GameStateScript._remove_if_exists(marker_stale)
	var marker_before := "{\"expected_identity\":\"old\",\"capture_slot\":\"undo\"}"
	assert_true(gs._write_text_file(marker_path, marker_before),
		"fixture: the previous marker lands")
	gs._os_has_feature_hook = func(feature: String) -> bool: return feature == "windows"
	gs._rename_hook = func(from_path: String, to_path: String) -> int:
		if to_path == marker_path and from_path != marker_path:
			return ERR_FILE_CANT_WRITE
		return gs._rename_file(from_path, to_path)
	gs._copy_write_hook = func(tmp_path: String, content: String) -> bool:
		if tmp_path == marker_path:
			return false
		return gs._copy_write_impl(tmp_path, content)
	var marker_written: bool = gs._write_undo_txn_marker("new-identity", "stage")
	gs._os_has_feature_hook = previous_os_hook
	gs._rename_hook = previous_rename
	gs._copy_write_hook = previous_copy_write
	assert_false(marker_written, "the marker preserving write reports failure")
	assert_false(FileAccess.file_exists(marker_path),
		"the failed marker write leaves the marker path vacated")
	var marker_recovery: String = gs.metadata_recovery_path(marker_path)
	assert_true(not marker_recovery.is_empty(),
		"metadata_recovery_path names the stranded marker sibling")
	assert_eq(read_user_text(marker_recovery), marker_before,
		"the stranded sibling holds the previous marker bytes")

	# The undo-revert notice takes the marker branch: with the sidecar
	# sibling gone, a refused undo names the stranded marker sibling.
	GameStateScript._remove_if_exists(recovery)
	gs._restore_pending = true
	assert_true(main._revert_failed_restore("Restore failed: the live save could not be reverted."),
		"the armed restore takes the revert path")
	var revert_events: Array = main.state.get("events", [])
	assert_true(_events_contain(revert_events, "could not be reverted"),
		"the undo-revert notice lands")
	assert_true(_events_contain(revert_events, marker_recovery),
		"the undo-revert notice names the stranded marker sibling")

	main.free()
	GameStateScript._remove_if_exists(recovery)
	GameStateScript._remove_if_exists(marker_recovery)
	gs.clear_game()
	var dir := DirAccess.open("user://")
	if dir != null:
		dir.list_dir_begin()
		var file_name := dir.get_next()
		while file_name != "":
			if file_name.begins_with(GameStateScript.BACKUP_PREFIX):
				dir.remove(file_name)
			file_name = dir.get_next()
		dir.list_dir_end()
	gs.use_local_storage = previous_use_local_storage


# ---------------------------------------------------------------------------
# Flow 18: a partial direct-restore write keeps the sibling queryable
# (issue #621 review)
# ---------------------------------------------------------------------------
# A direct restore write that stops short of the full payload — a disk-full
# shaped write that creates the vacated path and then fails — must not leave
# an empty or partial file that metadata_recovery_path() would read as a
# landed restore. The partial is dropped, so the intact previous bytes stay
# queryable at the stranded sibling and the failure notice still names it.

func flow_partial_restore_write_keeps_sibling_queryable() -> void:
	print("\n=== Flow 18: a partial direct-restore write keeps the sibling queryable (issue #621 review) ===")
	var gs: Node = root.get_node("GameState")
	var previous_use_local_storage: bool = gs.use_local_storage
	gs.use_local_storage = false
	var probe_path := "user://_windowstead_test_partial_restore.json"
	var stale_path := String(gs._copy_stale_path(probe_path))
	GameStateScript._remove_if_exists(probe_path)
	GameStateScript._remove_if_exists(stale_path)
	assert_true(gs._write_text_file(probe_path, "OLD-COLONY"),
		"fixture: the previous file lands")

	var previous_os_hook: Callable = gs._os_has_feature_hook
	var previous_rename: Callable = gs._rename_hook
	var previous_copy_write: Callable = gs._copy_write_hook
	gs._os_has_feature_hook = func(feature: String) -> bool: return feature == "windows"
	gs._rename_hook = func(from_path: String, to_path: String) -> int:
		if to_path == probe_path and from_path != probe_path:
			return ERR_FILE_CANT_WRITE
		return gs._rename_file(from_path, to_path)
	gs._copy_write_hook = func(tmp_path: String, content: String) -> bool:
		if tmp_path == probe_path:
			var partial := FileAccess.open(tmp_path, FileAccess.WRITE)
			if partial != null:
				partial.store_string(content.substr(0, content.length() / 2))
				partial.close()
			return false
		return gs._copy_write_impl(tmp_path, content)

	assert_false(gs._write_text_file_preserving_previous(probe_path, "NEW-COLONY"),
		"the vacating double failure reports failure")
	assert_false(FileAccess.file_exists(probe_path),
		"the partial restore write leaves no partial file behind")
	var recovery: String = gs.metadata_recovery_path(probe_path)
	assert_true(not recovery.is_empty(),
		"metadata_recovery_path still names the stranded sibling")
	assert_eq(read_user_text(recovery), "OLD-COLONY",
		"the stranded sibling holds the previous bytes")

	gs._os_has_feature_hook = previous_os_hook
	gs._rename_hook = previous_rename
	gs._copy_write_hook = previous_copy_write
	GameStateScript._remove_if_exists(probe_path)
	GameStateScript._remove_if_exists(stale_path)
	gs.use_local_storage = previous_use_local_storage


# ---------------------------------------------------------------------------
# Flow 19: a newer stranding supersedes the older tracked sibling
# (issue #621 review)
# ---------------------------------------------------------------------------
# After one double-rename failure whose direct restore succeeded, its sibling
# stays tracked. A later rewrite that strands newer canonical metadata and
# whose direct restore fails must be surfaced through the newer sibling, not
# the older one: the newer stranding supersedes the tracked entry, so the
# notice names the most recent failed write's bytes. The older sibling holds
# distinct bytes, so it is kept on disk rather than dropped.

func flow_newer_stranding_supersedes_older_sibling() -> void:
	print("\n=== Flow 19: a newer stranding supersedes the older tracked sibling (issue #621 review) ===")
	var gs: Node = root.get_node("GameState")
	var previous_use_local_storage: bool = gs.use_local_storage
	gs.use_local_storage = false
	var probe_path := "user://_windowstead_test_supersede.json"
	var stale_path := String(gs._copy_stale_path(probe_path))
	GameStateScript._remove_if_exists(probe_path)
	GameStateScript._remove_if_exists(stale_path)
	assert_true(gs._write_text_file(probe_path, "OLD-COLONY"),
		"fixture: the previous file lands")

	var previous_os_hook: Callable = gs._os_has_feature_hook
	var previous_rename: Callable = gs._rename_hook
	var previous_copy_write: Callable = gs._copy_write_hook
	gs._os_has_feature_hook = func(feature: String) -> bool: return feature == "windows"
	var fail_renames := {"value": false}
	var fail_restore := {"value": false}
	gs._rename_hook = func(from_path: String, to_path: String) -> int:
		if to_path == probe_path and from_path != probe_path and fail_renames["value"]:
			return ERR_FILE_CANT_WRITE
		return gs._rename_file(from_path, to_path)
	gs._copy_write_hook = func(tmp_path: String, content: String) -> bool:
		if tmp_path == probe_path and fail_restore["value"]:
			return false
		return gs._copy_write_impl(tmp_path, content)

	# Stranding 1: the double failure strands the previous bytes and the
	# direct restore lands them, so the sibling is tracked but duplicated.
	fail_renames["value"] = true
	assert_false(gs._write_text_file_preserving_previous(probe_path, "NEWER-1"),
		"the first double failure reports failure")
	assert_eq(read_user_text(probe_path), "OLD-COLONY",
		"the first direct restore lands the previous bytes")
	var first_sibling: String = gs.text_recovery_path(probe_path)
	assert_eq(read_user_text(first_sibling), "OLD-COLONY",
		"the first sibling holds the previous bytes")

	# A successful rewrite moves the destination to newer bytes; the first
	# sibling stays tracked until a newer stranding supersedes it.
	fail_renames["value"] = false
	assert_true(gs._write_text_file(probe_path, "NEWER-2"),
		"the successful rewrite lands the newer bytes")

	# Stranding 2: the double failure strands the newer bytes and the direct
	# restore fails, so the query must name the newer sibling, not the older.
	fail_renames["value"] = true
	fail_restore["value"] = true
	assert_false(gs._write_text_file_preserving_previous(probe_path, "NEWER-3"),
		"the second double failure reports failure")
	assert_false(FileAccess.file_exists(probe_path),
		"the failed direct restore leaves the path vacated")
	var second_sibling: String = gs.metadata_recovery_path(probe_path)
	assert_true(not second_sibling.is_empty(),
		"the query names a stranded sibling")
	assert_eq(read_user_text(second_sibling), "NEWER-2",
		"the query names the newer stranded bytes, not the older sibling")
	assert_true(FileAccess.file_exists(first_sibling),
		"the superseded distinct older sibling is kept")
	assert_eq(read_user_text(first_sibling), "OLD-COLONY",
		"the kept older sibling still holds the first failure's bytes")

	gs._os_has_feature_hook = previous_os_hook
	gs._rename_hook = previous_rename
	gs._copy_write_hook = previous_copy_write
	GameStateScript._remove_if_exists(probe_path)
	GameStateScript._remove_if_exists(first_sibling)
	GameStateScript._remove_if_exists(second_sibling)
	GameStateScript._remove_if_exists(stale_path)
	gs.use_local_storage = previous_use_local_storage


# ---------------------------------------------------------------------------
# Flow 20: an unremovable partial direct restore keeps the sibling queryable
# (issue #621 review)
# ---------------------------------------------------------------------------
# A direct restore that stops short leaves a partial file at the vacated
# path. When that partial cannot be removed, it is moved aside; when the
# move also fails, the leftover partial must not suppress
# metadata_recovery_path() — the intact previous bytes at the stranded
# sibling are still the recovery target.

func flow_unremovable_partial_restore_keeps_sibling_queryable() -> void:
	print("\n=== Flow 20: an unremovable partial direct restore keeps the sibling queryable (issue #621 review) ===")
	var gs: Node = root.get_node("GameState")
	var previous_use_local_storage: bool = gs.use_local_storage
	gs.use_local_storage = false
	_run_unremovable_partial_scenario(gs, "user://_windowstead_test_unremovable_a.json", false)
	_run_unremovable_partial_scenario(gs, "user://_windowstead_test_unremovable_b.json", true)
	gs.use_local_storage = previous_use_local_storage

func _run_unremovable_partial_scenario(gs: Node, probe_path: String, fail_aside: bool) -> void:
	var stale_path := String(gs._copy_stale_path(probe_path))
	GameStateScript._remove_if_exists(probe_path)
	GameStateScript._remove_if_exists(stale_path)
	assert_true(gs._write_text_file(probe_path, "OLD-COLONY"),
		"fixture: the previous file lands")

	var previous_os_hook: Callable = gs._os_has_feature_hook
	var previous_rename: Callable = gs._rename_hook
	var previous_copy_write: Callable = gs._copy_write_hook
	var previous_remove: Callable = gs._remove_file_hook
	var stranded := {"value": false}
	var aside := {"value": ""}
	gs._os_has_feature_hook = func(feature: String) -> bool: return feature == "windows"
	gs._rename_hook = func(from_path: String, to_path: String) -> int:
		if to_path == probe_path and from_path != probe_path:
			return ERR_FILE_CANT_WRITE
		if from_path == probe_path and to_path != probe_path:
			if not stranded["value"]:
				stranded["value"] = true
				return gs._rename_file(from_path, to_path)
			aside["value"] = to_path
			if fail_aside:
				return ERR_FILE_CANT_WRITE
			return gs._rename_file(from_path, to_path)
		return gs._rename_file(from_path, to_path)
	gs._copy_write_hook = func(tmp_path: String, content: String) -> bool:
		if tmp_path == probe_path:
			var partial := FileAccess.open(tmp_path, FileAccess.WRITE)
			if partial != null:
				partial.store_string(content.substr(0, content.length() / 2))
				partial.close()
			return false
		return gs._copy_write_impl(tmp_path, content)
	gs._remove_file_hook = func(path: String) -> bool:
		if path == probe_path:
			return false
		return gs._remove_file_impl(path)

	assert_false(gs._write_text_file_preserving_previous(probe_path, "NEW-COLONY"),
		"the vacating double failure reports failure")
	var recovery: String = gs.metadata_recovery_path(probe_path)
	assert_true(not recovery.is_empty(),
		"metadata_recovery_path still names the stranded sibling")
	assert_eq(read_user_text(recovery), "OLD-COLONY",
		"the stranded sibling holds the previous bytes")
	if fail_aside:
		assert_true(FileAccess.file_exists(probe_path),
			"the partial remains when removal and the move aside both fail")
		assert_eq(read_user_text(probe_path), "OLD-C",
			"the leftover file is the partial restore, not the previous bytes")
	else:
		assert_false(FileAccess.file_exists(probe_path),
			"the partial is moved aside, vacating the destination")

	gs._os_has_feature_hook = previous_os_hook
	gs._rename_hook = previous_rename
	gs._copy_write_hook = previous_copy_write
	gs._remove_file_hook = previous_remove
	if fail_aside:
		assert_true(gs._write_text_file(probe_path, "FRESH-COLONY"),
			"a later successful write lands")
		assert_eq(gs.metadata_recovery_path(probe_path), "",
			"a successful write clears the unrestored tracking")
	GameStateScript._remove_if_exists(probe_path)
	GameStateScript._remove_if_exists(stale_path)
	if not String(aside["value"]).is_empty():
		GameStateScript._remove_if_exists(String(aside["value"]))
