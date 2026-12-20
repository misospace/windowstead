extends "res://tests/test_case.gd"
## Issue #515: changing the dock side across orientation families at the
## startup menu bootstraps a fresh colony, and bootstrap_state() force-
## persists it straight over SAVE_PATH. The previous colony must be copied
## to a timestamped backup first (mirroring the New Game path, issue #178),
## and the backup notice must actually reach the event log — sim.push_event()
## drops events while state has no "events" key, so notices pushed before
## bootstrap_state() were silently discarded.
##
## The suite drives the real main.tscn scene so the assertions read the
## production side effects: the live save file, the backup set on disk, and
## the live event log.
##
## game_state.gd is loaded at runtime (not preloaded): a preload() compiles
## before the GameState autoload is registered in --script mode.

const SAVE_PATH := "user://windowstead.save"
const SETTINGS_PATH := "user://windowstead.settings"
## Mirrors GameState.BACKUP_PREFIX (scripts/game_state.gd): the capture must
## run before the GameState node exists, so it lists user:// directly.
const BACKUP_PREFIX := "windowstead-backup-"
## A tick value no bootstrapped colony can produce, so a recovered save is
## unmistakably the pre-change colony.
const PREVIOUS_TICK := 99

## main.gd DOCK_OPTIONS order: ["right", "left", "bottom"].
const DOCK_OPTION_RIGHT := 0
const DOCK_OPTION_LEFT := 1
const DOCK_OPTION_BOTTOM := 2

var game_state: Node
var main: Node


func run_tests() -> void:
	# Snapshot the player data this suite tramples FIRST, before any node is
	# created that could write, so teardown can put the developer's real data
	# back verbatim (PR #518 review: running this suite locally must not
	# destroy a player colony or its backup history). The shared harness guard
	# (issue #522) owns the save, settings, undo slot, and every existing
	# backup, so this suite no longer carries its own copy.
	var previous_user_data := capture_user_data()

	# A captured null means the file exists but could not be read, so
	# restore_user_data() can never put it back: the reset below would
	# delete it for good. Refuse to run rather than risk developer data
	# (PR #599 review). Drop the journal instead of leaving it for the
	# next run to replay: this run mutates nothing, and replaying a
	# pre-mutation snapshot over later player progress would clobber it.
	if not capture_is_restorable(previous_user_data):
		discard_pending_user_data()
		print("SETUP FAILED: a user:// file exists but could not be captured; refusing to run")
		quit(1)
		return

	game_state = load("res://scripts/game_state.gd").new()
	root.add_child(game_state)
	await process_frame

	game_state.save_settings({"dock_anchor": "bottom", "tick_speed": 0})
	main = load("res://scenes/main.tscn").instantiate()
	root.add_child(main)
	await process_frame
	# The colony tick timer would persist state over the fixture saves.
	main.tick_timer.stop()

	await _orientation_change_backs_up_existing_save()
	await _bootstrapped_colony_locks_further_orientation_changes()
	await _orientation_change_without_prior_save_bootstraps_anyway()
	await _same_family_change_leaves_save_alone()
	await _new_game_backs_up_and_surfaces_notice()
	await _new_game_blocked_when_backup_fails()
	await _orientation_change_blocked_when_backup_fails()
	await _new_game_on_web_blocks_when_payload_is_corrupt()
	await _new_game_blocks_when_only_the_identity_saw_the_save()
	await _new_game_cancels_when_the_save_changes_during_backup()
	await _orientation_change_cancels_when_the_save_changes_during_backup()
	await _bootstrap_refuses_a_save_replaced_during_the_build()
	await _blocked_new_game_with_replace_mid_copy_cancels_without_reveal()
	await _web_new_game_cancels_when_the_save_changes_during_the_build()
	await _new_game_without_prior_save_bootstraps_anyway()
	await _captured_user_data_restores_verbatim()
	await _zero_byte_user_files_restore_verbatim()

	main.queue_free()
	game_state.queue_free()
	restore_user_data(previous_user_data)


## Startup menu, an existing save on disk: switching bottom -> right must
## keep the old colony recoverable and tell the player about the backup.
func _orientation_change_backs_up_existing_save() -> void:
	print("")
	print("--- startup orientation change backs up the existing save (issue #515) ---")
	_reset_session("bottom")
	game_state.save_game(_previous_colony_save())
	if not assert_true(FileAccess.file_exists(SAVE_PATH), "fixture: save on disk"):
		return
	assert_eq(game_state.list_backups().size(), 0, "fixture: no backups yet")

	_select_dock_option(DOCK_OPTION_RIGHT)
	await process_frame

	var overwritten: Dictionary = game_state.load_game()
	assert_eq(int(overwritten.get("tick", -1)), 0,
		"fresh colony persisted over the old save")
	var backups: Array = game_state.list_backups()
	if not assert_eq(backups.size(), 1, "orientation change created one backup"):
		return
	var restored: String = game_state.restore_backup()
	if not assert_true(not restored.is_empty(), "restore_backup finds the backup"):
		return
	var recovered: Dictionary = game_state.load_game()
	assert_eq(int(recovered.get("tick", -1)), PREVIOUS_TICK,
		"the backup restores the pre-change colony")
	assert_true(_events_mention("Backup saved before the change"),
		"backup notice reaches the event log")
	assert_true(_events_mention("Dock orientation changed"),
		"orientation notice still surfaced")


## A cross-family change can happen only once per session: bootstrap_state()
## seeds a non-empty state and disables the dropdown (apply_orientation_lock_ui),
## so a second change — even cross-family — bails out at the state check and
## can never back up the already-fresh colony a second time. This is what
## keeps the backup rotation from evicting the original colony's backup with
## repeated nudges (PR #518 review question).
func _bootstrapped_colony_locks_further_orientation_changes() -> void:
	print("")
	print("--- bootstrapped colony locks further orientation changes (issue #515) ---")
	_reset_session("bottom")
	game_state.save_game(_previous_colony_save())

	_select_dock_option(DOCK_OPTION_RIGHT)
	await process_frame
	if not assert_eq(game_state.list_backups().size(), 1,
			"fixture: first change took the one backup"):
		return
	assert_true(main.dock_side_option.disabled,
		"dropdown locked after the colony bootstrapped")
	if not assert_true(not main.state.is_empty(),
			"fixture: in-memory colony is non-empty"):
		return
	var save_after_first := _read_text(SAVE_PATH)

	# Fire the signal directly: a disabled OptionButton cannot emit it, but
	# the state check must hold even if it somehow arrives.
	_select_dock_option(DOCK_OPTION_BOTTOM)
	await process_frame

	assert_eq(_read_text(SAVE_PATH), save_after_first,
		"second change leaves the bootstrapped save untouched")
	assert_eq(game_state.list_backups().size(), 1,
		"second change takes no backup of the live save")
	assert_true(_events_mention("locked"),
		"second change reports the dock-style lock")


## First run (no save on disk): the bootstrap must still write a fresh
## colony, create no empty backup, and stay quiet about backups.
func _orientation_change_without_prior_save_bootstraps_anyway() -> void:
	print("")
	print("--- startup orientation change on a fresh install (issue #515) ---")
	_reset_session("right")
	if not assert_false(FileAccess.file_exists(SAVE_PATH),
			"fixture: no save on disk"):
		return

	_select_dock_option(DOCK_OPTION_BOTTOM)
	await process_frame

	assert_true(FileAccess.file_exists(SAVE_PATH),
		"fresh colony bootstrapped to disk with no prior save")
	assert_eq(game_state.list_backups().size(), 0,
		"nothing to back up: no backup file created")
	assert_false(_events_mention("Backup saved"),
		"no backup notice when there was no save")


## Within one orientation family the world is not rebuilt and nothing is
## persisted: the save file must be byte-identical afterwards.
func _same_family_change_leaves_save_alone() -> void:
	print("")
	print("--- same-family startup change leaves the save alone (issue #515) ---")
	_reset_session("left")
	game_state.save_game(_previous_colony_save())
	var save_before := _read_text(SAVE_PATH)

	_select_dock_option(DOCK_OPTION_RIGHT)
	await process_frame

	assert_eq(_read_text(SAVE_PATH), save_before,
		"same-family change does not touch the save file")
	assert_eq(game_state.list_backups().size(), 0,
		"same-family change creates no backup")
	assert_true(main.state.is_empty(),
		"same-family change does not bootstrap a colony")


## The New Game path already backed up before the destructive reset, but its
## notice was pushed before bootstrap_state() replaced the event log, so the
## player never saw it. Pin both halves.
func _new_game_backs_up_and_surfaces_notice() -> void:
	print("")
	print("--- new game backs up and surfaces the notice (issue #515) ---")
	_reset_session("bottom")
	game_state.save_game(_previous_colony_save())

	main.select_startup_anchor("bottom")
	main._on_startup_new_game()
	await process_frame

	assert_eq(game_state.list_backups().size(), 1,
		"new game creates exactly one backup")
	var overwritten: Dictionary = game_state.load_game()
	assert_eq(int(overwritten.get("tick", -1)), 0,
		"new game bootstrapped over the old save")
	var restored: String = game_state.restore_backup()
	assert_true(not restored.is_empty(), "restore_backup finds the new-game backup")
	assert_eq(int(game_state.load_game().get("tick", -1)), PREVIOUS_TICK,
		"new-game backup restores the previous colony")
	assert_true(_events_mention("Backup saved before reset"),
		"new game surfaces the backup notice")


## main.gd calls the GameState autoload, not this suite's own game_state node;
## the two share user:// files but not hook overrides, so a failing-copy probe
## must be installed on the autoload to reach the real reset paths (issue #594).
func _autoload_game_state() -> Node:
	return root.get_node("GameState")


## Issue #594: when a live save exists but its snapshot fails, New Game must
## not erase the colony. Forces the copy hook to fail so backup_save() returns
## "" even though a save is on disk, then pins that the live save is untouched,
## no backup or fresh colony appears, and the player is told why.
func _new_game_blocked_when_backup_fails() -> void:
	print("")
	print("--- new game blocked when the existing save cannot be backed up (issue #594) ---")
	_reset_session("bottom")
	game_state.save_game(_previous_colony_save())
	var save_before := _read_text(SAVE_PATH)
	var autoload_state := _autoload_game_state()
	var previous_hook: Callable = autoload_state._copy_write_hook
	autoload_state._copy_write_hook = func(_tmp_path: String, _content: String) -> bool: return false

	main.select_startup_anchor("bottom")
	main._on_startup_new_game()
	await process_frame
	autoload_state._copy_write_hook = previous_hook

	assert_eq(_read_text(SAVE_PATH), save_before,
		"blocked new game leaves the live save byte-identical")
	assert_eq(int(game_state.load_game().get("tick", -1)), PREVIOUS_TICK,
		"blocked new game keeps the previous colony on disk")
	assert_eq(game_state.list_backups().size(), 0,
		"blocked new game creates no backup")
	assert_false(main.game_active,
		"blocked new game does not activate a colony")
	assert_true(_events_mention("could not be backed up"),
		"blocked new game surfaces the actionable failure notice")
	assert_true(_events_mention("check the save file"),
		"blocked new game advice covers non-space backup failures too")


## The startup orientation change force-persists over SAVE_PATH just like New
## Game, so a failed snapshot must block it too, and the dock nudge must be
## reverted rather than left pointing at a family with no colony behind it.
func _orientation_change_blocked_when_backup_fails() -> void:
	print("")
	print("--- startup orientation change blocked when backup fails (issue #594) ---")
	_reset_session("bottom")
	game_state.save_game(_previous_colony_save())
	var save_before := _read_text(SAVE_PATH)
	var autoload_state := _autoload_game_state()
	var previous_hook: Callable = autoload_state._copy_write_hook
	autoload_state._copy_write_hook = func(_tmp_path: String, _content: String) -> bool: return false

	_select_dock_option(DOCK_OPTION_RIGHT)
	await process_frame
	autoload_state._copy_write_hook = previous_hook

	assert_eq(_read_text(SAVE_PATH), save_before,
		"blocked orientation change leaves the live save byte-identical")
	assert_eq(int(game_state.load_game().get("tick", -1)), PREVIOUS_TICK,
		"blocked orientation change keeps the previous colony on disk")
	assert_eq(game_state.list_backups().size(), 0,
		"blocked orientation change creates no backup")
	assert_false(main.game_active,
		"blocked orientation change does not bootstrap a colony")
	assert_null(main.state.get("resources", null),
		"blocked orientation change leaves no in-memory colony")
	assert_eq(String(main.settings.get("dock_anchor", "")), "bottom",
		"blocked orientation change does not persist the new dock anchor")
	assert_eq(main.dock_side_option.selected, DOCK_OPTION_BOTTOM,
		"blocked orientation change reverts the dropdown to the live colony's style")
	assert_true(_events_mention("could not be backed up"),
		"blocked orientation change surfaces the actionable failure notice")
	assert_true(_events_mention("check the save file"),
		"blocked orientation change advice covers non-space backup failures too")


## A web save slot that exists but cannot be parsed is still a live save:
## the #594 gate blocks the reset over it instead of overwriting data that
## may still be recoverable, and the #601 Delete Save escape is what clears
## it (PR #599 review).
func _new_game_on_web_blocks_when_payload_is_corrupt() -> void:
	print("")
	print("--- web corrupt payload blocks new game until Delete Save clears it (PR #599 review) ---")
	_reset_session("bottom")
	var autoload_state := _autoload_game_state()
	var ls := {}
	var prior_use: bool = autoload_state.use_local_storage
	var prior_reader: Callable = autoload_state._local_storage_reader
	var prior_writer: Callable = autoload_state._local_storage_writer
	var prior_remover: Callable = autoload_state._local_storage_remover
	autoload_state.use_local_storage = true
	autoload_state._local_storage_reader = func(key: String) -> Variant:
		if not ls.has(key):
			return {}
		var raw := String(ls[key])
		var parsed = JSON.parse_string(raw)
		if typeof(parsed) == TYPE_STRING:
			parsed = JSON.parse_string(parsed)
		return parsed if parsed is Dictionary else raw
	autoload_state._local_storage_writer = func(key: String, payload: String) -> bool:
		ls[key] = payload
		return true
	autoload_state._local_storage_remover = func(key: String) -> void:
		ls.erase(key)
	ls[autoload_state.SAVE_KEY] = "{not json"

	main.show_startup_menu()
	main.select_startup_anchor("bottom")
	main._on_startup_new_game()
	await process_frame

	assert_false(main.game_active,
		"the corrupt web payload blocks the new game")
	assert_eq(String(ls.get(autoload_state.SAVE_KEY, "")), "{not json",
		"the blocked reset leaves the unparseable web payload untouched")
	assert_true(_events_mention("could not be backed up"),
		"the blocked web reset surfaces the failure notice")
	assert_true(main.startup_delete_button.visible,
		"the blocked web reset reveals the Delete Save escape")

	main._on_delete_save_pressed()
	if not assert_true(main.delete_confirm_panel.visible,
			"the Delete Save confirmation opens over the corrupt payload"):
		_restore_web_hooks(autoload_state, prior_use, prior_reader, prior_writer, prior_remover)
		return
	var delete_button: Button = main.delete_confirm_panel.find_child(
		"DeleteConfirmDelete", true, false) as Button
	if not assert_not_null(delete_button, "the confirmation names its Delete button"):
		_restore_web_hooks(autoload_state, prior_use, prior_reader, prior_writer, prior_remover)
		return
	delete_button.pressed.emit()

	assert_false(ls.has(autoload_state.SAVE_KEY),
		"the confirmed delete clears the corrupt web slot")
	assert_false(autoload_state.has_live_save(),
		"the cleared web slot reads as absent")

	main._on_startup_new_game()
	await process_frame
	assert_true(main.game_active,
		"new game proceeds once the corrupt web slot is deleted")

	_restore_web_hooks(autoload_state, prior_use, prior_reader, prior_writer, prior_remover)


## (PR #599 review) Presence and identity are read separately, so a writer can
## land between them and be seen by only one observation. New Game must treat
## either observation seeing a save as "backup was mandatory": an empty backup
## over a save the identity read observed is a failed snapshot, not a first
## run, and the reset blocks with the escape bound to that save.
func _new_game_blocks_when_only_the_identity_saw_the_save() -> void:
	print("")
	print("--- new game blocks when only the identity read saw the save (PR #599 review) ---")
	_reset_session("bottom")
	var autoload_state := _autoload_game_state()
	var prior_use: bool = autoload_state.use_local_storage
	var prior_reader: Callable = autoload_state._local_storage_reader
	var prior_writer: Callable = autoload_state._local_storage_writer
	var prior_remover: Callable = autoload_state._local_storage_remover
	var colony := _previous_colony_save()
	var reads := {"count": 0}
	var writes := {"count": 0}
	autoload_state.use_local_storage = true
	# The presence read sees an empty slot; every later read sees the live
	# save, reproducing a writer landing inside the gate's observation window.
	autoload_state._local_storage_reader = func(key: String) -> Variant:
		if key != autoload_state.SAVE_KEY:
			return {}
		reads["count"] += 1
		return {} if int(reads["count"]) == 1 else colony
	# Every write fails, so backing up the live save is a quota failure.
	autoload_state._local_storage_writer = func(_key: String, _payload: String) -> bool:
		writes["count"] += 1
		return false
	autoload_state._local_storage_remover = func(_key: String) -> void:
		pass

	main.show_startup_menu()
	main.select_startup_anchor("bottom")
	main._on_startup_new_game()
	await process_frame

	assert_false(main.game_active,
		"a failed backup seen only by the identity read still blocks new game")
	assert_true(_events_mention("could not be backed up"),
		"the identity-only block surfaces the backup-failure notice")
	assert_true(main.startup_delete_button.visible,
		"the identity-only block reveals the Delete Save escape")
	assert_eq(main._delete_save_fingerprint, JSON.stringify(colony),
		"the escape binds to the save the identity read observed")
	assert_true(int(writes["count"]) > 0,
		"the reset attempted the backup it was required to make")
	assert_true(int(reads["count"]) >= 2,
		"fixture: presence read before identity and saw the empty slot")

	_restore_web_hooks(autoload_state, prior_use, prior_reader, prior_writer, prior_remover)


func _restore_web_hooks(autoload_state: Node, prior_use: bool, prior_reader: Callable,
		prior_writer: Callable, prior_remover: Callable) -> void:
	autoload_state.use_local_storage = prior_use
	autoload_state._local_storage_reader = prior_reader
	autoload_state._local_storage_writer = prior_writer
	autoload_state._local_storage_remover = prior_remover


## (PR #599 review) Another writer replacing the live save during the backup
## window must cancel the reset: the snapshot taken is of a save that no
## longer exists, so proceeding would overwrite the newer save without ever
## backing it up. The cancel leaves the replacement byte-identical, seeds no
## colony, and a retry over the now-stable slot proceeds normally. With a
## loaded colony in memory behind the menu the cancel also latches persist()
## off, so the quit flush cannot write the stale colony over the newer save.
func _new_game_cancels_when_the_save_changes_during_backup() -> void:
	print("")
	print("--- new game cancels when the save changes during backup (PR #599 review) ---")
	_reset_session("bottom")
	# The load gate measures tiles against the save's anchor, so the loaded-
	# colony fixture carries a full bottom grid (the shared fixture does not).
	var loaded_save := _previous_colony_save()
	var dims: Vector2i = main.grid_dims_for_dock_anchor("bottom")
	var tiles: Array = []
	for _i in dims.x * dims.y:
		tiles.append({"kind": "ground", "amount": 0, "resource": "", "build_kind": ""})
	loaded_save["tiles"] = tiles
	game_state.save_game(loaded_save)
	if not assert_true(main.load_saved_game(),
			"fixture: the colony loads through the normal path"):
		return
	main.open_startup_menu()
	var autoload_state := _autoload_game_state()
	var previous_hook: Callable = autoload_state._copy_write_hook
	# Dict holder: GDScript lambdas capture by value, so the replacement text
	# has to travel out through a shared Dictionary.
	var race := {"replacement_text": ""}
	# The backup copies normally, but the slot is replaced mid-copy — the
	# other-tab race this guard exists for.
	autoload_state._copy_write_hook = func(tmp_path: String, content: String) -> bool:
		var ok := bool(previous_hook.call(tmp_path, content))
		var replacement := _previous_colony_save()
		replacement["tick"] = PREVIOUS_TICK + 7
		game_state.save_game(replacement)
		race["replacement_text"] = _read_text(SAVE_PATH)
		return ok
	main.show_startup_menu()
	main.select_startup_anchor("bottom")
	main._on_startup_new_game()
	autoload_state._copy_write_hook = previous_hook

	assert_true(_events_mention("changed while it was being backed up"),
		"a save that changed during the backup surfaces the cancel notice")
	assert_false(main.game_active,
		"a cancelled New Game starts no colony")
	assert_eq(_read_text(SAVE_PATH), String(race["replacement_text"]),
		"the save replaced mid-backup is left byte-identical")
	assert_eq(int(game_state.load_game().get("tick", -1)), PREVIOUS_TICK + 7,
		"the cancelled New Game keeps the newer colony on disk")

	# The review's quit-flush scenario: the loaded colony stays in memory,
	# but persist() is latched so exit cannot write it over the newer save.
	assert_true(main.has_persistable_colony(),
		"the cancelled New Game keeps the loaded colony in memory")
	main.save_game()
	assert_true(_events_mention("Save refused while the reset is blocked"),
		"the explicit Save refuses while the cancelled reset latches persistence")
	main.persist(true)
	assert_eq(_read_text(SAVE_PATH), String(race["replacement_text"]),
		"the quit flush does not write the loaded colony over the newer save")

	main._on_startup_new_game()
	await process_frame
	assert_true(main.game_active,
		"a New Game retry over the now-stable slot proceeds")

## Same race through the startup orientation-change entry point: the cancel
## reverts the dropdown and persists no new dock anchor.
func _orientation_change_cancels_when_the_save_changes_during_backup() -> void:
	print("")
	print("--- orientation change cancels when the save changes during backup (PR #599 review) ---")
	_reset_session("bottom")
	game_state.save_game(_previous_colony_save())
	var autoload_state := _autoload_game_state()
	var previous_hook: Callable = autoload_state._copy_write_hook
	var race := {"replacement_text": ""}
	autoload_state._copy_write_hook = func(tmp_path: String, content: String) -> bool:
		var ok := bool(previous_hook.call(tmp_path, content))
		var replacement := _previous_colony_save()
		replacement["tick"] = PREVIOUS_TICK + 7
		game_state.save_game(replacement)
		race["replacement_text"] = _read_text(SAVE_PATH)
		return ok
	_select_dock_option(DOCK_OPTION_RIGHT)
	await process_frame
	autoload_state._copy_write_hook = previous_hook

	assert_true(_events_mention("changed while it was being backed up"),
		"a save that changed during the backup surfaces the cancel notice")
	assert_false(main.game_active,
		"a cancelled orientation change bootstraps no colony")
	assert_eq(_read_text(SAVE_PATH), String(race["replacement_text"]),
		"the save replaced mid-backup is left byte-identical")
	assert_eq(String(main.settings.get("dock_anchor", "")), "bottom",
		"a cancelled orientation change does not persist the new dock anchor")
	assert_eq(main.dock_side_option.selected, DOCK_OPTION_BOTTOM,
		"a cancelled orientation change reverts the dropdown")


## The force-persist gate inside bootstrap_state (PR #599 review): the reset
## carries its verified fingerprint through the colony build and re-checks it
## at the write. A replacement that lands during the build cancels the write,
## discards the fresh colony, and leaves persist() latched.
func _bootstrap_refuses_a_save_replaced_during_the_build() -> void:
	print("")
	print("--- bootstrap persist refuses a save replaced during the build (PR #599 review) ---")
	_reset_session("bottom")
	game_state.save_game(_previous_colony_save())
	var bound_fingerprint: String = _autoload_game_state().live_save_fingerprint()

	# The replacement lands after the reset's post-backup check, before persist.
	var replacement := _previous_colony_save()
	replacement["tick"] = PREVIOUS_TICK + 11
	game_state.save_game(replacement)
	var replacement_text := _read_text(SAVE_PATH)

	assert_false(main.bootstrap_state(bound_fingerprint),
		"a save replaced during the build cancels the force-persist")
	assert_eq(_read_text(SAVE_PATH), replacement_text,
		"the replaced save stays byte-identical")
	assert_false(main.has_persistable_colony(),
		"the discarded fresh colony leaves nothing to flush")
	assert_true(main._reset_gate_blocked,
		"the cancelled persist keeps the quit-flush latch on")
	main.persist(true)
	assert_eq(_read_text(SAVE_PATH), replacement_text,
		"the quit flush does not write the discarded colony over the replacement")

	# Over a stable slot the same gate proceeds and writes the new colony.
	assert_true(main.bootstrap_state(_autoload_game_state().live_save_fingerprint()),
		"a stable slot passes the persist gate")
	assert_true(FileAccess.file_exists(SAVE_PATH), "the reset persists the new colony")
	assert_eq(int(game_state.load_game().get("tick", -1)), 0,
		"the fresh colony, not the replacement, is on disk")


## A failed backup raced by a replacement must not reveal the Delete Save
## escape bound to the re-read fingerprint (PR #599 review): the warned save
## is gone, so the reset cancels with the changed notice and the escape stays
## hidden rather than binding to a save the player was never warned about.
func _blocked_new_game_with_replace_mid_copy_cancels_without_reveal() -> void:
	print("")
	print("--- failed backup raced by a replacement cancels without revealing the escape (PR #599 review) ---")
	_reset_session("bottom")
	game_state.save_game(_previous_colony_save())
	var autoload_state := _autoload_game_state()
	var previous_hook: Callable = autoload_state._copy_write_hook
	# The snapshot fails, and the slot is replaced inside the failed-copy window.
	autoload_state._copy_write_hook = func(_tmp_path: String, _content: String) -> bool:
		var replacement := _previous_colony_save()
		replacement["tick"] = PREVIOUS_TICK + 5
		game_state.save_game(replacement)
		return false
	main.show_startup_menu()
	main.select_startup_anchor("bottom")
	main._on_startup_new_game()
	autoload_state._copy_write_hook = previous_hook

	assert_false(main.game_active, "the raced, failed reset bootstraps no colony")
	assert_false(main.startup_delete_button.visible,
		"the escape is never revealed over a replacement of the warned save")
	assert_true(_events_mention("changed while it was being backed up"),
		"the cancel says the save changed during the backup")
	assert_false(_events_mention("could not be backed up"),
		"the stale backup-failure notice is not what the player is shown")


## The same persist gate through the web entry point (PR #599 review): a
## second tab's write landing between the reset's post-backup check and the
## force-persist — modeled by the replacement during settings save, inside
## the build window — cancels the write and latches persist().
func _web_new_game_cancels_when_the_save_changes_during_the_build() -> void:
	print("")
	print("--- web new game cancels when the save changes during the build (PR #599 review) ---")
	_reset_session("bottom")
	var autoload_state := _autoload_game_state()
	var ls := {}
	var prior_use: bool = autoload_state.use_local_storage
	var prior_reader: Callable = autoload_state._local_storage_reader
	var prior_writer: Callable = autoload_state._local_storage_writer
	var prior_remover: Callable = autoload_state._local_storage_remover
	autoload_state.use_local_storage = true
	autoload_state._local_storage_reader = func(key: String) -> Variant:
		if not ls.has(key):
			return {}
		var raw := String(ls[key])
		var parsed = JSON.parse_string(raw)
		if typeof(parsed) == TYPE_STRING:
			parsed = JSON.parse_string(parsed)
		return parsed if parsed is Dictionary else raw
	autoload_state._local_storage_remover = func(key: String) -> void:
		ls.erase(key)
	ls[autoload_state.SAVE_KEY] = JSON.stringify(_previous_colony_save())
	var replacement := _previous_colony_save()
	replacement["tick"] = PREVIOUS_TICK + 9
	var replacement_payload := JSON.stringify(replacement)
	# save_settings() runs after the post-backup check and before
	# bootstrap_state's persist gate: that is the other tab's write moment.
	autoload_state._local_storage_writer = func(key: String, payload: String) -> bool:
		ls[key] = payload
		if key == autoload_state.SETTINGS_KEY:
			ls[autoload_state.SAVE_KEY] = replacement_payload
		return true

	main.show_startup_menu()
	main.select_startup_anchor("bottom")
	main._on_startup_new_game()
	await process_frame

	assert_false(main.game_active, "the raced web reset bootstraps no colony")
	assert_eq(String(ls.get(autoload_state.SAVE_KEY, "")), replacement_payload,
		"the tab-written replacement stays byte-identical")
	assert_true(_events_mention("while the new colony was being built"),
		"the build-window cancel notice is surfaced")
	assert_true(main._reset_gate_blocked,
		"the cancelled persist latches the quit flush off")
	main.persist(true)
	assert_eq(String(ls.get(autoload_state.SAVE_KEY, "")), replacement_payload,
		"the quit flush does not overwrite the replacement")

	_restore_web_hooks(autoload_state, prior_use, prior_reader, prior_writer, prior_remover)


## First run through the New Game entry point (no save on disk): a failed copy
## is irrelevant because there is nothing to back up, so the fresh colony must
## still bootstrap exactly as before (issue #594 acceptance case 2).
func _new_game_without_prior_save_bootstraps_anyway() -> void:
	print("")
	print("--- new game on a fresh install still bootstraps (issue #594) ---")
	_reset_session("bottom")
	if not assert_false(FileAccess.file_exists(SAVE_PATH),
			"fixture: no save on disk"):
		return

	main.select_startup_anchor("bottom")
	main._on_startup_new_game()
	await process_frame

	assert_true(FileAccess.file_exists(SAVE_PATH),
		"first-run new game bootstraps a colony to disk")
	assert_eq(game_state.list_backups().size(), 0,
		"first-run new game creates no backup")
	assert_true(main.game_active,
		"first-run new game activates the colony")
	assert_false(_events_mention("could not be backed up"),
		"first-run new game shows no backup-failure notice")


## The suite's teardown promise (PR #518 review): a developer's own save and
## backup files must survive a local run. Exercise capture → trample →
## restore and pin that names and contents come back byte-for-byte.
func _captured_user_data_restores_verbatim() -> void:
	print("")
	print("--- teardown restores the save and backups it captured (PR #518 review) ---")
	_reset_session("bottom")
	game_state.save_game(_previous_colony_save())
	var first_backup: String = String(game_state.backup_save())
	var later_colony: Dictionary = _previous_colony_save()
	later_colony["tick"] = PREVIOUS_TICK + 1
	game_state.save_game(later_colony)
	var second_backup: String = String(game_state.backup_save())
	if not assert_true(not first_backup.is_empty() and not second_backup.is_empty(),
			"fixture: two backups created"):
		return

	var captured := capture_user_data()
	var expected_save := _read_text(SAVE_PATH)
	var expected_backups: Array = game_state.list_backups()
	var expected_contents := {}
	for backup_path in expected_backups:
		expected_contents[String(backup_path)] = _read_text(String(backup_path))
	if not assert_eq(expected_backups.size(), 2, "fixture: two backups on disk"):
		return

	# Simulate the suite overwriting everything the capture held.
	game_state.clear_game()
	_clear_backups()
	if not assert_false(FileAccess.file_exists(SAVE_PATH),
			"fixture: save cleared after capture"):
		return

	restore_user_data(captured)
	assert_eq(_read_text(SAVE_PATH), expected_save,
		"the captured save is restored byte-for-byte")
	var restored_backups: Array = game_state.list_backups()
	assert_eq(restored_backups, expected_backups,
		"both backups return under their original names")
	for backup_path in expected_backups:
		assert_eq(_read_text(String(backup_path)),
			String(expected_contents[String(backup_path)]),
			"backup content restored unchanged: %s" % String(backup_path).get_file())


## A pre-existing zero-byte save or backup must come back zero-byte, not be
## deleted because its captured content looked like "absent" (PR #518 review,
## tests line 356). Files the run created after the capture must still be
## cleaned up, so the empty-vs-absent split cannot regress either way.
func _zero_byte_user_files_restore_verbatim() -> void:
	print("")
	print("--- zero-byte captures restore, run-created files cleaned up (PR #518 review) ---")
	_reset_session("bottom")
	# Absent at capture: a save the run writes there must not survive.
	var fresh_capture := capture_user_data()
	game_state.save_game(_previous_colony_save())
	restore_user_data(fresh_capture)
	assert_false(FileAccess.file_exists(SAVE_PATH),
		"save created after an absent capture is cleaned up")
	_write_text(SAVE_PATH, "")
	var zero_backup_path := "user://%szero-byte.save" % BACKUP_PREFIX
	_write_text(zero_backup_path, "")
	if not assert_true(FileAccess.file_exists(SAVE_PATH)
			and FileAccess.file_exists(zero_backup_path),
			"fixture: zero-byte save and backup on disk"):
		return

	var captured := capture_user_data()
	# Trample exactly how the suite does: overwrite the save, add a backup.
	game_state.save_game(_previous_colony_save())
	var created_backup: String = String(game_state.backup_save())
	if not assert_true(not created_backup.is_empty(),
			"fixture: run overwrote the save and created a backup"):
		return

	restore_user_data(captured)
	assert_true(FileAccess.file_exists(SAVE_PATH),
		"zero-byte save is recreated, not left deleted")
	assert_true(FileAccess.file_exists(zero_backup_path),
		"zero-byte backup is recreated, not left deleted")
	assert_eq(_read_text(SAVE_PATH), "", "restored save holds its zero bytes")
	assert_eq(_read_text(zero_backup_path), "",
		"restored backup holds its zero bytes")
	assert_false(FileAccess.file_exists(created_backup),
		"backup created after the capture is cleaned up")


## Put the session in a known startup state: the given dock anchor applied,
## no colony in memory, and no save or backups on disk.
func _reset_session(anchor: String) -> void:
	main.settings["dock_anchor"] = anchor
	main.sync_dock_option(anchor)
	main.apply_dock_position()
	main.state = {}
	main.game_active = false
	main._reset_gate_blocked = false
	game_state.clear_game()
	_clear_backups()


## Mimic the player changing the dropdown: the OptionButton selection must
## move too, because save_settings() re-derives dock_anchor from
## dock_side_option.selected (main.gd), and the handler arrives via the
## item_selected signal exactly as wire_controls connected it.
func _select_dock_option(index: int) -> void:
	main.dock_side_option.select(index)
	main.dock_side_option.item_selected.emit(index)


func _clear_backups() -> void:
	for backup_path in game_state.list_backups():
		DirAccess.remove_absolute(ProjectSettings.globalize_path(String(backup_path)))


func _previous_colony_save() -> Dictionary:
	return {
		"tick": PREVIOUS_TICK,
		"resources": {"wood": 42, "stone": 7, "food": 3},
		"harvested": {"wood": 0, "stone": 0, "food": 0},
		"priority_order": ["build", "haul", "gather"],
		"colony_stance": "balanced",
		"workers": [],
		"tiles": [],
		"builds": [],
		"next_build_id": 1,
		"events": [{"tick": 0, "text": "Colony worth backing up."}],
		"dock_anchor": "bottom",
		"save_version": 2,
	}


func _events_mention(needle: String) -> bool:
	var events: Array = main.state.get("events", [])
	for entry in events:
		if entry is Dictionary and String(entry.get("text", "")).find(needle) != -1:
			return true
	return false


func _read_text(path: String) -> String:
	if not FileAccess.file_exists(path):
		return ""
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return ""
	var text := file.get_as_text()
	file.close()
	return text


func _write_text(path: String, text: String) -> void:
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		print("teardown could not write %s" % path)
		return
	file.store_string(text)
	file.close()


