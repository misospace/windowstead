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
##
## Developer data safety (issue #521 review convention, issue #606): the
## suite must never delete the developer's own user:// backups, the only
## recovery path for a real save. Setup MOVES every pre-existing backup
## into a subdirectory list_backups() cannot see and teardown moves them
## back byte-exactly; the suite only ever deletes backup files it created
## itself, its teardown restore skips backups entirely, and setup captures
## only after stashing, so the crash journal never holds backup text
## (PR #607 review).

const SAVE_PATH := "user://windowstead.save"
const SETTINGS_PATH := "user://windowstead.settings"
## Mirrors GameState.BACKUP_PREFIX (scripts/game_state.gd): the capture must
## run before the GameState node exists, so it lists user:// directly.
const BACKUP_PREFIX := "windowstead-backup-"
## Must NOT start with BACKUP_PREFIX, or list_backups() would still see it.
const STASH_DIR_NAME := "startup_dock_side_backup_suite_stash"
## A scratch stash the return test drives without touching the real one. Its
## file name deliberately carries no BACKUP_PREFIX, so an interrupted run
## cannot strand a probe that a later capture would adopt as player data.
const PROBE_STASH_DIR_NAME := "stash_return_probe_suite_stash"
const PROBE_FILE_NAME := "stash-return-probe.save"
## Unix permission masks for the blocked-rewrite probe (GDScript has no octal
## literals): 292 == 0o444 read-only, 420 == 0o644 owner read-write.
const PERM_READ_ONLY := 292
const PERM_READ_WRITE := 420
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
	# Return leftovers BEFORE stashing so they merge into the stash and stay
	# hidden for the whole run: a leftover returned after stashing would sit
	# visible at the root, where the suite's backup cleanup could remove it
	# (PR #607 review).
	_return_stashed_backups()

	# Hide (never delete) the developer's backups before anything in this
	# suite writes or removes one, including anything main.tscn does on
	# ready (issue #521 review convention, issue #606). A run that died
	# mid-suite leaves them in the stash; setup returns them before stashing
	# again. If stashing is impossible the suite refuses to run rather than
	# risk deleting them.
	if not _stash_preexisting_backups():
		print("SETUP FAILED: developer backups could not be stashed; refusing to run")
		# Disarm any leftover journal WITHOUT re-applying a snapshot: this run
		# has not captured one yet, and a decoded-String apply would corrupt a
		# backup holding invalid UTF-8 (PR #607 review).
		_remove_pending_snapshot()
		quit(1)
		return

	# Snapshot the player data this suite tramples, before any node is created
	# that could write, so teardown can put the developer's real data back
	# verbatim (PR #518 review). Captured AFTER the stash on purpose: the
	# journal then holds no backup inventory, so a replayed journal can never
	# rewrite a backup from lossy decoded text — crash recovery honors stash
	# ownership (PR #607 review). The shared harness guard (issue #522) owns
	# the save, settings, and undo slot.
	var previous_user_data := capture_user_data()
	assert_true(previous_user_data["backups"].is_empty(),
			"the owner journal holds no backup inventory: the stash owns them")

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
	await _captured_user_data_restores_verbatim()
	await _zero_byte_user_files_restore_verbatim()
	_stash_return_resolves_root_collision()
	_stash_refusal_rolls_back_partial_moves()
	_journal_replay_honors_stash_ownership()

	_delete_suite_backups()
	main.queue_free()
	game_state.queue_free()
	# The stash owns the developer's backups: restore the player files without
	# recreating backups from lossy capture text, so a partially written root
	# copy can never strand the stashed original beside it (PR #607 review).
	# The owner restore still clears the crash-recovery journal.
	restore_non_backup_user_data(previous_user_data)
	# The only backup writer at teardown: the restore above never touches
	# backups, so the return puts the stash back byte-exactly.
	_return_stashed_backups()
	assert_false(FileAccess.file_exists(_pending_snapshot_path()),
			"the teardown restore cleared the crash-recovery journal")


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
	_delete_suite_backups()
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


## The return can meet a root file of its own name: after an interrupted run,
## the crash journal recreates captured backups from lossy decoded text while
## the originals stay stashed. An identical root copy — the realistic case,
## since the journal read the same file the stash holds — collapses to one root
## file and the stash duplicate is dropped; a root copy that only differs
## because the replay rewrote it from lossy decoded text (invalid UTF-8) is
## replaced by the stashed original, but only after the new bytes read back
## identically — a blocked write leaves both copies alone; a genuinely
## different file keeps both copies for a later run instead of being
## overwritten (PR #607 review). The probe name carries no BACKUP_PREFIX, so
## no capture/restore path can adopt a stranded probe as player data even if
## an interrupted run leaves one behind.
func _stash_return_resolves_root_collision() -> void:
	print("")
	print("--- stash return resolves a root-name collision (PR #607 review) ---")
	var dir := DirAccess.open("user://")
	if not assert_true(dir != null, "fixture: user:// directory openable"):
		return
	var root_path := "user://%s" % PROBE_FILE_NAME
	var stash_path := "user://%s/%s" % [PROBE_STASH_DIR_NAME, PROBE_FILE_NAME]

	# Identical bytes: the root copy is already correct, so the stash duplicate
	# is dropped and the stash consumed — without deleting root first, which
	# would strand the backup if the stash directory is not writable.
	_clear_probe_fixtures()
	if not assert_true(dir.make_dir(PROBE_STASH_DIR_NAME) == OK,
			"fixture: probe stash directory created"):
		return
	_write_text(stash_path, "identical bytes")
	_write_text(root_path, "identical bytes")
	_return_stashed_backups(PROBE_STASH_DIR_NAME)
	assert_eq(_read_text(root_path), "identical bytes",
		"an identical root copy collapses to a single root file")
	assert_true(DirAccess.open("user://%s" % PROBE_STASH_DIR_NAME) == null,
		"the emptied probe stash directory is removed")

	# Different bytes: both survive — the root file is untouched and the
	# stashed copy stays in the stash for a later run to retry.
	if not assert_true(dir.make_dir(PROBE_STASH_DIR_NAME) == OK,
			"fixture: probe stash directory recreated"):
		return
	_write_text(stash_path, "stashed original")
	_write_text(root_path, "a different root file")
	_return_stashed_backups(PROBE_STASH_DIR_NAME)
	assert_eq(_read_text(root_path), "a different root file",
		"a differing root file is not overwritten")
	assert_eq(_read_text(stash_path), "stashed original",
		"the stashed copy is kept, not overwritten")
	_clear_probe_fixtures()

	# Equal decoded text, different bytes (invalid UTF-8 decodes lossily onto
	# U+FFFD): root is a lossy rewrite of the stashed original, so the guard puts
	# the original back at root and drops the duplicate instead of stranding it.
	if not assert_true(dir.make_dir(PROBE_STASH_DIR_NAME) == OK,
			"fixture: probe stash directory recreated for the lossy-rewrite case"):
		return
	_write_bytes(stash_path, PackedByteArray([0x61, 0xC3, 0x62]))
	_write_bytes(root_path, PackedByteArray([0x61, 0xEF, 0xBF, 0xBD, 0x62]))
	_return_stashed_backups(PROBE_STASH_DIR_NAME)
	assert_true(_read_file_bytes(root_path) == PackedByteArray([0x61, 0xC3, 0x62]),
		"a lossy root rewrite is replaced by the stashed original bytes")
	assert_eq(_read_file_bytes(stash_path), false,
		"the stashed duplicate is dropped once root holds the original")
	_clear_probe_fixtures()

	# A rewrite that cannot complete (read-only root file) keeps the stashed
	# original and leaves the root file untouched: the duplicate is dropped only
	# after the new bytes read back identically. Skipped on accounts that cannot
	# deny themselves writes (root, or platforms without Unix permissions).
	if not assert_true(dir.make_dir(PROBE_STASH_DIR_NAME) == OK,
			"fixture: probe stash directory recreated for the blocked-rewrite case"):
		return
	_write_bytes(stash_path, PackedByteArray([0x61, 0xC3, 0x62]))
	_write_bytes(root_path, PackedByteArray([0x61, 0xEF, 0xBF, 0xBD, 0x62]))
	var denied := FileAccess.set_unix_permissions(root_path, PERM_READ_ONLY) == OK
	var blocked := denied and FileAccess.open(root_path, FileAccess.WRITE) == null
	if not blocked:
		FileAccess.set_unix_permissions(root_path, PERM_READ_WRITE)
		_clear_probe_fixtures()
		print("--- blocked-rewrite case skipped: this account cannot deny writes ---")
		return
	_return_stashed_backups(PROBE_STASH_DIR_NAME)
	assert_true(_read_file_bytes(root_path) == PackedByteArray([0x61, 0xEF, 0xBF, 0xBD, 0x62]),
		"a blocked root rewrite leaves the root file untouched")
	assert_true(_read_file_bytes(stash_path) == PackedByteArray([0x61, 0xC3, 0x62]),
		"a blocked root rewrite keeps the stashed original")
	FileAccess.set_unix_permissions(root_path, PERM_READ_WRITE)
	_clear_probe_fixtures()


## A refused stash must leave the root inventory exactly as the capture
## journaled it: every file the failed attempt already moved goes back, so a
## crash-recovery journal replayed on the next launch can never delete a backup
## the developer renamed in the gap (PR #607 review). This drives the rollback
## helper setup failure calls; the un-prefixed probe name means a stranded
## fixture is never adopted as player data.
func _stash_refusal_rolls_back_partial_moves() -> void:
	print("")
	print("--- a refused stash rolls back its partial moves (PR #607 review) ---")
	var dir := DirAccess.open("user://")
	if not assert_true(dir != null, "fixture: user:// directory openable"):
		return
	_clear_probe_fixtures()
	if not assert_true(dir.make_dir(PROBE_STASH_DIR_NAME) == OK,
			"fixture: probe stash directory created"):
		return
	# The failed attempt moved this file into the stash before hitting the
	# collision; the rollback must put it back with its content.
	_write_text("user://%s" % PROBE_FILE_NAME, "moved before the collision")
	dir.rename(PROBE_FILE_NAME, "%s/%s" % [PROBE_STASH_DIR_NAME, PROBE_FILE_NAME])
	_unstash_moved_backups([PROBE_FILE_NAME], PROBE_STASH_DIR_NAME)
	assert_eq(_read_text("user://%s" % PROBE_FILE_NAME), "moved before the collision",
		"a moved backup is rolled back to the root with its content")
	assert_false(FileAccess.file_exists("user://%s/%s" % [PROBE_STASH_DIR_NAME, PROBE_FILE_NAME]),
		"the rolled-back file leaves the stash")

	# A root name that reappeared keeps its file: the stashed copy is the safe
	# leftover, never an overwrite of what now sits at the root.
	_write_text("user://%s/%s" % [PROBE_STASH_DIR_NAME, PROBE_FILE_NAME], "stashed original")
	_write_text("user://%s" % PROBE_FILE_NAME, "a different root file")
	_unstash_moved_backups([PROBE_FILE_NAME], PROBE_STASH_DIR_NAME)
	assert_eq(_read_text("user://%s" % PROBE_FILE_NAME), "a different root file",
		"a reappeared root file is not overwritten by the rollback")
	assert_eq(_read_text("user://%s/%s" % [PROBE_STASH_DIR_NAME, PROBE_FILE_NAME]), "stashed original",
		"the stashed copy stays in the stash when the root file reappeared")
	_clear_probe_fixtures()


## Crash shape the suite must survive (PR #607 review): an interrupted run
## left a journal and a stash. The journal holds no backup inventory — the
## stash owns the backups — so replay restores the player files and never
## rewrites a backup from lossy decoded text, and the stashed original stays
## untouched. The probe journal is a file at its own path; the live journal
## is never touched. The replay deletes the suite's own root backups (the
## journaled inventory is empty); at this point the run created none.
func _journal_replay_honors_stash_ownership() -> void:
	print("")
	print("--- journal replay honors stash ownership (PR #607 review) ---")
	var dir := DirAccess.open("user://")
	if not assert_true(dir != null, "fixture: user:// directory openable"):
		return
	# Start from a root without backups: the run's own cleanup already
	# happened, so anything at root after replay would be a file replay
	# created itself.
	_delete_suite_backups()
	# The interrupted run had already moved the backup into the stash before
	# it died; the journal it left holds no backup inventory.
	_clear_probe_fixtures()
	if not assert_true(dir.make_dir(PROBE_STASH_DIR_NAME) == OK,
			"fixture: probe stash directory created"):
		return
	_write_text("user://%s/%s" % [PROBE_STASH_DIR_NAME, PROBE_FILE_NAME],
			"stashed original bytes")
	var probe_journal := OS.get_temp_dir().path_join(
			"windowstead-test-dock-side-replay-probe.json")
	var journal_file := FileAccess.open(probe_journal, FileAccess.WRITE)
	if not assert_true(journal_file != null, "probe journal file writable"):
		_clear_probe_fixtures()
		return
	journal_file.store_string(JSON.stringify({
		"save": "SAVE-TRAMPLED-BY-INTERRUPTED-RUN",
		"settings": false,
		"undo": false,
		"undo_stage": false,
		"backups": {},
	}))
	journal_file.close()
	_recover_pending_user_data(probe_journal)
	assert_eq(_read_text(SAVE_PATH), "SAVE-TRAMPLED-BY-INTERRUPTED-RUN",
			"replay restored the journaled player files")
	assert_true(_backup_file_names(dir).is_empty(),
			"replay created no backup file at the root")
	assert_eq(_read_text("user://%s/%s" % [PROBE_STASH_DIR_NAME, PROBE_FILE_NAME]),
			"stashed original bytes",
			"the stashed backup stayed in the stash, untouched")
	assert_false(FileAccess.file_exists(probe_journal),
			"the probe journal was consumed")
	_clear_probe_fixtures()


## Remove every probe fixture (root file and probe stash with contents) so an
## interrupted run cannot strand them. Touches only probe-owned paths — never
## player data or the real stash.
func _clear_probe_fixtures() -> void:
	var dir := DirAccess.open("user://")
	if dir == null:
		return
	DirAccess.remove_absolute(ProjectSettings.globalize_path("user://%s" % PROBE_FILE_NAME))
	var stash := DirAccess.open("user://%s" % PROBE_STASH_DIR_NAME)
	if stash != null:
		stash.list_dir_begin()
		var entry := stash.get_next()
		while entry != "":
			if not stash.current_is_dir():
				stash.remove(entry)
			entry = stash.get_next()
		stash.list_dir_end()
		dir.remove(PROBE_STASH_DIR_NAME)


## Put the session in a known startup state: the given dock anchor applied,
## no colony in memory, and no save or suite backups on disk (the developer's
## own backups stay hidden in the stash directory).
func _reset_session(anchor: String) -> void:
	main.settings["dock_anchor"] = anchor
	main.sync_dock_option(anchor)
	main.apply_dock_position()
	main.state = {}
	main.game_active = false
	game_state.clear_game()
	_delete_suite_backups()


## Mimic the player changing the dropdown: the OptionButton selection must
## move too, because save_settings() re-derives dock_anchor from
## dock_side_option.selected (main.gd), and the handler arrives via the
## item_selected signal exactly as wire_controls connected it.
func _select_dock_option(index: int) -> void:
	main.dock_side_option.select(index)
	main.dock_side_option.item_selected.emit(index)


## Delete only the backup files the suite itself wrote. The developer's
## pre-existing backups are hidden in the stash directory for the whole run
## and are never listed here (issue #521 review convention, issue #606).
func _delete_suite_backups() -> void:
	var dir := DirAccess.open("user://")
	if dir == null:
		return
	for backup_name in _backup_file_names(dir):
		dir.remove(backup_name)


func _backup_file_names(dir: DirAccess) -> Array[String]:
	var names: Array[String] = []
	dir.list_dir_begin()
	var entry := dir.get_next()
	while entry != "":
		if entry.begins_with(BACKUP_PREFIX) and not dir.current_is_dir():
			names.append(entry)
		entry = dir.get_next()
	dir.list_dir_end()
	return names


## Move every pre-existing backup into a subdirectory list_backups() cannot
## see, instead of deleting it. run_tests has already returned any stash
## leftovers to the root, so this only stashes. Returns false when a backup
## could not be stashed — e.g. a collision with a differing leftover the
## return kept — and the caller must then refuse to run rather than overwrite
## either copy. A failed stash rolls back the moves it already made, leaving
## the root inventory exactly as it found it (PR #607 review).
func _stash_preexisting_backups(stash_dir_name := STASH_DIR_NAME) -> bool:
	var dir := DirAccess.open("user://")
	if dir == null:
		return false
	var mk := dir.make_dir(stash_dir_name)
	if mk != OK and mk != ERR_ALREADY_EXISTS:
		print("STASH FAILED: cannot create %s (%s)" % [stash_dir_name, error_string(mk)])
		return false
	var moved: Array[String] = []
	for backup_name in _backup_file_names(dir):
		var dest := "%s/%s" % [stash_dir_name, backup_name]
		if FileAccess.file_exists("user://" + dest):
			# The return kept a differing collision in the stash; moving this
			# would overwrite it, so refuse to run and leave both files alone.
			print("STASH FAILED: %s collides with a stashed leftover; refusing to run" % backup_name)
			_unstash_moved_backups(moved, stash_dir_name)
			return false
		var err := dir.rename(backup_name, dest)
		if err != OK:
			print("STASH FAILED: cannot move %s (%s)" % [backup_name, error_string(err)])
			_unstash_moved_backups(moved, stash_dir_name)
			return false
		moved.append(backup_name)
	return true


## Move back whatever a failed stash already took, so a refused run leaves the
## root inventory exactly as the capture journaled it. A file that cannot move
## back stays in the stash — the safe leftover a later run's return retries.
func _unstash_moved_backups(moved: Array[String], stash_dir_name := STASH_DIR_NAME) -> void:
	var dir := DirAccess.open("user://")
	if dir == null:
		return
	for backup_name in moved:
		var root_path := "user://" + backup_name
		if FileAccess.file_exists(root_path):
			# Unreachable here; the guard spares a future caller from clobbering a root file.
			print("STASH NOTE: %s reappeared at the root; keeping the stashed copy" % backup_name)
			continue
		var err := dir.rename("%s/%s" % [stash_dir_name, backup_name], backup_name)
		if err != OK:
			print("STASH NOTE: could not roll back %s; keeping it in the stash" % backup_name)


func _return_stashed_backups(stash_dir_name := STASH_DIR_NAME) -> void:
	var stash := DirAccess.open("user://" + stash_dir_name)
	if stash == null:
		return
	var names: Array[String] = []
	stash.list_dir_begin()
	var entry := stash.get_next()
	while entry != "":
		if not stash.current_is_dir():
			names.append(entry)
		entry = stash.get_next()
	stash.list_dir_end()
	for name in names:
		var root_path := "user://" + name
		if FileAccess.file_exists(root_path):
			var stash_path := "user://%s/%s" % [stash_dir_name, name]
			var stash_bytes: Variant = _read_file_bytes(stash_path)
			if typeof(stash_bytes) != TYPE_PACKED_BYTE_ARRAY:
				# Unreadable stash copy: cannot verify it, so keep it as a leftover.
				print("STASH NOTE: %s could not be verified; keeping it in the stash" % name)
				continue
			var root_bytes: Variant = _read_file_bytes(root_path)
			if stash_bytes == root_bytes:
				# Identical: root already holds the correct bytes. Drop the stash
				# duplicate instead of delete-then-rename, which would strand the
				# backup if the stash directory is not writable (PR #607 review).
				if stash.remove(name) != OK:
					print("STASH NOTE: could not drop duplicate %s; keeping it in the stash" % name)
				continue
			# Different bytes, but equal decoded text means root is a lossy rewrite
			# of the stashed original: a crash-journal replay wrote root from
			# decoded capture text before this return, so an invalid-UTF-8 backup
			# decodes identically yet differs in bytes. Put the original back at
			# root, then drop the duplicate. Only a genuinely different file is
			# kept side by side, so a decode collision cannot strand the original
			# or re-collide.
			if _capture_user_file_text(stash_path) == _capture_user_file_text(root_path):
				if _write_bytes(root_path, stash_bytes):
					if stash.remove(name) != OK:
						print("STASH NOTE: could not drop duplicate %s; keeping it in the stash" % name)
				elif typeof(root_bytes) == TYPE_PACKED_BYTE_ARRAY:
					# The failed open may already have truncated root; restore the
					# prior bytes best-effort, and keep the stashed original either way.
					if _write_bytes(root_path, root_bytes):
						print("STASH NOTE: %s root rewrite failed; previous bytes restored, stash copy kept" % name)
					else:
						print("STASH NOTE: %s root rewrite failed; keeping the stash original" % name)
				else:
					print("STASH NOTE: %s root rewrite failed; keeping the stash original" % name)
				continue
			print("STASH NOTE: %s differs from the root file; keeping it in the stash" % name)
			continue
		var err := stash.rename(name, "../" + name)
		if err != OK:
			# Safe-by-design leftover: the file stays in the stash where a
			# later run's setup retries the return.
			print("STASH NOTE: could not return %s yet; keeping it in the stash" % name)
	var dir := DirAccess.open("user://")
	if dir != null:
		dir.remove(stash_dir_name)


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


## Writes `bytes` and verifies by re-reading. open(WRITE) truncates first, so
## a partial write (disk full) must not report success to callers that drop
## the stashed original on true (PR #607 review).
func _write_bytes(path: String, bytes: PackedByteArray) -> bool:
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		print("test could not write %s" % path)
		return false
	file.store_buffer(bytes)
	file.close()
	if _read_file_bytes(path) != bytes:
		print("test could not verify the write of %s" % path)
		return false
	return true


## Tri-state raw-bytes read mirroring _capture_user_file_text: false when the
## file is absent, null when it exists but could not be read, otherwise the
## exact bytes. The collision guard uses this to spot a byte-identical root
## copy before falling back to a decoded-text check for lossy rewrites.
func _read_file_bytes(path: String) -> Variant:
	if not FileAccess.file_exists(path):
		return false
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return null
	var bytes := file.get_buffer(file.get_length())
	file.close()
	return bytes


