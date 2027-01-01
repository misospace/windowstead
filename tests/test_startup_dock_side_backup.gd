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
## suite only touches the live directory to return legacy backups without
## replacing root entries. It creates an exclusive per-run data directory,
## redirects user:// before running tests, and refuses the run
## when the redirect cannot be proven — so every destructive cleanup only
## ever reaches files this run created, and even a metadata-preserving copy
## of a suite backup can never stand in for the original in the developer's
## directory (PR #607 review). The stash, quarantine, and claim machinery
## below remains as defense in depth, kept honest by its probes: setup
## MOVES every pre-existing backup into a subdirectory list_backups()
## cannot see and teardown moves them back byte-exactly; the suite only
## ever deletes backup files it recorded creating itself — ownership comes
## from the action's own event report and the exact bytes that creation
## produced, claimed before any frame yield and proven by a fresh byte read
## plus the run's claim stamp, never from a directory diff or copyable
## metadata alone; the ledger retires a name with its file and verifies it
## before deleting or trusting; an incomplete stash or quarantine return
## fails the run rather than passing over hidden originals; foreign backups
## are quarantined out of production pruning's view while a backup-creating
## action runs; probe fixtures reserve fresh names that no link, directory,
## or file occupies; no move ever renames onto a destination a file,
## directory, or link occupies — dangling included; an existing directory
## that cannot be opened fails recovery; setup refuses a root holding
## backup-prefixed directories because no stash can hide them from
## production pruning; startup replay recovers the player files and keeps
## the backups that are on disk; and the nested round-trips restore only
## the backups the suite owns, never overwriting an occupied name
## (PR #607 review).

const SAVE_PATH := "user://windowstead.save"
const SETTINGS_PATH := "user://windowstead.settings"
## Mirrors GameState.BACKUP_PREFIX (scripts/game_state.gd): the capture must
## run before the GameState node exists, so it lists user:// directly.
const BACKUP_PREFIX := "windowstead-backup-"
## Extended attribute the suite stamps on a backup it created. The stamp is
## the identity proof content cannot give: a developer copy of the same
## bytes carries no stamp, so the suite never deletes it and never trusts it
## past the quarantine (PR #607 review).
const CLAIM_ATTRIBUTE := "windowstead.suite.claim"
## Must NOT start with BACKUP_PREFIX, or list_backups() would still see it.
const STASH_DIR_NAME := "startup_dock_side_backup_suite_stash"
## Quarantine for root backups the suite did not record creating, used while
## a backup-creating action runs so production pruning cannot reach them.
## Also free of BACKUP_PREFIX, for the same reason as the stash.
const ISOLATION_DIR_NAME := "backup_prune_isolation_suite_stash"
## Namespace under the OS data directory holding each run's isolated user
## data directory: the suite redirects user:// into it before touching
## anything, so destructive cleanup never reaches the developer's live
## directory (PR #607 review).
const USER_DATA_ISOLATION_ROOT := "windowstead-suite-isolated"
## A scratch stash the return test drives without touching the real one. Its
## file name deliberately carries no BACKUP_PREFIX, so an interrupted run
## cannot strand a probe that a later capture would adopt as player data.
const PROBE_STASH_DIR_NAME := "stash_return_probe_suite_stash"
const PROBE_FILE_NAME := "stash-return-probe.save"
## Unix permission masks for the unreadability probes (GDScript has no octal
## literals): 0 denies every access, 420 == 0o644 restores owner read-write
## on files, and 448 == 0o700 restores directories (open() needs +x).
const PERM_NONE := 0
const PERM_READ_WRITE := 420
const PERM_DIR_ACCESS := 448
## A tick value no bootstrapped colony can produce, so a recovered save is
## unmistakably the pre-change colony.
const PREVIOUS_TICK := 99

## main.gd DOCK_OPTIONS order: ["right", "left", "bottom"].
const DOCK_OPTION_RIGHT := 0
const DOCK_OPTION_LEFT := 1
const DOCK_OPTION_BOTTOM := 2

var game_state: Node
var main: Node
## The developer's live user data directory and this run's isolated one,
## both absolute. The run refuses itself when user:// does not resolve to
## the isolated directory, so it never falls back to the live one
## (PR #607 review).
var _live_user_data_dir := ""
var _isolated_user_data_dir := ""


## This suite redirects user:// into a per-run isolated directory before any
## test action, so the inherited startup journal replay must not run: it
## applies a journal's save, settings, and undo to the developer's LIVE
## directory before that isolation, and a journal recording an absent save
## deletes a save created after the capture — even when this run then refuses
## to start. The suite's own capture is keyed to its isolated directory, so it
## never reads a live journal back; recovering a stale journal against live
## data is a deliberate act this suite does not perform (PR #607 review).
func _initialize_recovers_pending_journal() -> bool:
	return false


## Startup replay must keep the backups that are on disk for this suite: it
## owns them byte-exactly, and a journal left by an interrupted run of an
## earlier version carries no stash-ownership flag — the shared replay would
## delete every root backup the capture never held and rewrite captured ones
## from decoded text, before setup can stash anything (PR #607 review).
func _journal_replay_keeps_existing_backups() -> bool:
	return true


## Every exit path — refusal, failure, or success — frees the run's
## isolated user data directory. It was created exclusively, so everything
## inside it belongs to this run (PR #607 review).
func _finalize() -> void:
	_discard_isolated_user_data()


func run_tests() -> void:
	# Legacy backups need recovery before user:// is redirected to the test directory.
	if not _recover_live_backups(STASH_DIR_NAME) or not _recover_live_backups(ISOLATION_DIR_NAME):
		print("SETUP FAILED: live backup recovery is incomplete; refusing to run")
		quit(1)
		return

	# Every test write, move, and delete happens inside the isolated user data
	# directory created below; the developer's live directory sees only the
	# backup return above, and a run that cannot prove the redirect refuses
	# itself rather than fall back to the live directory (PR #607 review).
	if not _enter_isolated_user_data():
		print("SETUP FAILED: the isolated user data directory is unavailable; refusing to run")
		quit(1)
		return
	_legacy_recovery_preserves_collisions()

	# The suite deletes only the backups it can identify as its own, and it
	# identifies them by a stamp it puts on the file it created: content
	# alone cannot tell the original from a byte-identical copy. A user
	# directory that cannot carry the stamp leaves the suite unable to
	# prove ownership, so it refuses the run rather than delete a file that
	# might be the developer's (PR #607 review).
	if not _claim_stamp_supported():
		print("SETUP FAILED: this user directory cannot store the suite's claim stamp; refusing to run")
		quit(1)
		return

	# A backup-prefixed DIRECTORY at the root is the one foreign entry the
	# stash and quarantine cannot hide: list_backups() includes it and
	# pruning removes oldest entries beyond MAX_BACKUPS. Refuse the run
	# before touching anything rather than let a backup-creating action
	# prune the developer's directory (PR #607 review).
	var blocked_dirs := _foreign_backup_directories()
	if not blocked_dirs.is_empty():
		print("SETUP FAILED: backup-prefixed directories at the root cannot be hidden from production pruning: %s" % ", ".join(blocked_dirs))
		quit(1)
		return

	# Return leftovers BEFORE stashing so they merge into the stash and stay
	# hidden for the whole run: a leftover returned after stashing would sit
	# visible at the root, where the suite's backup cleanup could remove it
	# (PR #607 review). An incomplete return means the stash holds backups
	# the game cannot see and this run cannot free — refuse rather than pass
	# silently over hidden originals (PR #607 review).
	if not _return_stashed_backups():
		print("SETUP FAILED: stashed backups could not be returned; refusing to run")
		quit(1)
		return

	# Return a crashed run's quarantine leftover to the root before stashing,
	# so it is hidden and returned byte-exactly like any other pre-existing
	# backup; an incomplete return refuses the run rather than passing over a
	# backup the game cannot see (PR #607 review).
	if not _return_isolated_backups():
		print("SETUP FAILED: quarantined backups could not be returned; refusing to run")
		# Same journal disarm as the stash refusal: this run has not captured
		# a snapshot, and a decoded-String apply could corrupt invalid UTF-8.
		_remove_pending_snapshot()
		quit(1)
		return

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
	# verbatim (PR #518 review). Captured AFTER the stash and flagged
	# stash-owned: the journal holds no backup inventory and crash replay
	# leaves root backups alone, so recovery never touches what the stash owns
	# (PR #607 review). The shared harness guard (issue #522) owns the save,
	# settings, and undo slot.
	var previous_user_data := capture_user_data(true)
	assert_true(previous_user_data["backups"].is_empty(),
			"the owner journal holds no backup inventory: the stash owns them")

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
	await _web_bootstrap_gate_distinguishes_no_identity_from_a_raw_payload()
	await _new_game_without_prior_save_bootstraps_anyway()
	await _captured_user_data_restores_verbatim()
	await _zero_byte_user_files_restore_verbatim()
	_stash_return_resolves_root_collision()
	_stashed_links_are_never_dropped_as_duplicates()
	_duplicate_drop_reverifies_the_root_copy()
	_stash_refusal_rolls_back_partial_moves()
	_probe_cleanup_leaves_foreign_entries_alone()
	_journal_replay_honors_stash_ownership()
	_journal_replay_preserves_backups_for_this_suite()
	_cleanup_keeps_backups_the_suite_did_not_create()
	await _backup_creation_cannot_prune_foreign_backups()
	_retired_backup_names_are_free_again()
	_reservations_refuse_links_and_directories()
	_ownership_never_claims_a_link()
	_byte_identical_replacement_is_never_claimed()
	await _claim_lands_before_the_frame_yield()
	_moves_refuse_occupied_destinations()
	_probe_stash_moves_only_its_own_fixture()
	_unreadable_backups_cannot_be_claimed()
	_unopenable_suite_directories_fail_recovery()
	_quarantine_recovery_returns_leftovers_and_reports_incomplete()
	_backup_prefixed_directories_are_refused()

	_delete_suite_backups()
	# This run's isolated backups go back to the root before the stash return
	# merges everything; an incomplete return fails the suite rather than
	# letting a developer backup stay hidden behind a note (PR #607 review).
	assert_true(_restore_isolated_backups(),
		"every isolated backup returned to the root where the game can see it")
	main.queue_free()
	game_state.queue_free()
	# The stash owns the developer's backups: restore the player files without
	# recreating backups from lossy capture text, so a partially written root
	# copy can never strand the stashed original beside it (PR #607 review).
	# The owner restore still clears the crash-recovery journal.
	restore_non_backup_user_data(previous_user_data)
	# The only backup writer at teardown: the restore above never touches
	# backups, so the return puts the stash back byte-exactly. Anything that
	# cannot return must fail the suite, not hide behind a note (PR #607
	# review).
	assert_true(_return_stashed_backups(),
			"every stashed backup returned to the root where the game can see it")
	assert_false(FileAccess.file_exists(_pending_snapshot_path()),
			"the teardown restore cleared the crash-recovery journal")
	# Last, once the stash is consumed and the developer's originals are back
	# at the root: a tampered real stash must be reported, not relocated.
	_return_refuses_unexpected_stash_entries()


## An entry inside the suite's own stash that does not carry the backup
## prefix means the stash was tampered with: the return leaves it exactly
## where it is and reports itself incomplete rather than moving an unrelated
## file to the root (PR #607 review).
func _return_refuses_unexpected_stash_entries() -> void:
	print("")
	print("--- the return refuses unexpected stash entries (PR #607 review) ---")
	var dir := DirAccess.open("user://")
	if dir == null or DirAccess.open("user://" + STASH_DIR_NAME) != null:
		return
	if not assert_true(dir.make_dir(STASH_DIR_NAME) == OK,
			"fixture: real stash directory created for the tamper probe"):
		return
	write_user_text("user://%s/not-a-backup.txt" % STASH_DIR_NAME, "unrelated file")
	assert_false(_return_stashed_backups(),
			"an unexpected entry in the real stash makes the return incomplete")
	assert_eq(read_user_text("user://%s/not-a-backup.txt" % STASH_DIR_NAME), "unrelated file",
			"the unexpected stash entry is left exactly where it was")
	var tampered := DirAccess.open("user://" + STASH_DIR_NAME)
	if tampered != null:
		tampered.remove("not-a-backup.txt")
	dir.remove(STASH_DIR_NAME)


## Startup menu, an existing save on disk: switching bottom -> right must
## keep the old colony recoverable and tell the player about the backup.
func _orientation_change_backs_up_existing_save() -> void:
	print("")
	print("--- startup orientation change backs up the existing save (issue #515) ---")
	_reset_session("bottom")
	game_state.save_game(_previous_colony_save())
	_autoload_game_state().load_game()
	if not assert_true(FileAccess.file_exists(SAVE_PATH), "fixture: save on disk"):
		return
	assert_eq(game_state.list_backups().size(), 0, "fixture: no backups yet")

	if not assert_true(_isolate_foreign_backups(),
			"foreign backups are quarantined before the backup-creating action"):
		return
	# The backup is a byte copy of this save, made synchronously inside the
	# handler: record the known bytes, never a read taken after the yield.
	# The claim precedes any frame yield: a byte-identical swap inside the gap
	# would pass the byte check and receive the suite's stamp (PR #607 review).
	var expected_backup_bytes: Variant = _read_file_bytes(SAVE_PATH)
	_select_dock_option(DOCK_OPTION_RIGHT)
	_note_backups_reported_by_events("Backup saved before the change: ",
			expected_backup_bytes)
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
	_autoload_game_state().load_game()

	if not assert_true(_isolate_foreign_backups(),
			"foreign backups are quarantined before the backup-creating action"):
		return
	var expected_backup_bytes: Variant = _read_file_bytes(SAVE_PATH)
	_select_dock_option(DOCK_OPTION_RIGHT)
	_note_backups_reported_by_events("Backup saved before the change: ",
			expected_backup_bytes)
	await process_frame
	if not assert_eq(game_state.list_backups().size(), 1,
			"fixture: first change took the one backup"):
		return
	assert_true(main.dock_side_option.disabled,
		"dropdown locked after the colony bootstrapped")
	if not assert_true(not main.state.is_empty(),
			"fixture: in-memory colony is non-empty"):
		return
	var save_after_first := read_user_text(SAVE_PATH)

	# Fire the signal directly: a disabled OptionButton cannot emit it, but
	# the state check must hold even if it somehow arrives.
	_select_dock_option(DOCK_OPTION_BOTTOM)
	await process_frame

	assert_eq(read_user_text(SAVE_PATH), save_after_first,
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
	_autoload_game_state().load_game()
	var save_before := read_user_text(SAVE_PATH)

	_select_dock_option(DOCK_OPTION_RIGHT)
	await process_frame

	assert_eq(read_user_text(SAVE_PATH), save_before,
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
	_autoload_game_state().load_game()

	main.select_startup_anchor("bottom")
	if not assert_true(_isolate_foreign_backups(),
			"foreign backups are quarantined before the backup-creating action"):
		return
	var expected_backup_bytes: Variant = _read_file_bytes(SAVE_PATH)
	main._on_startup_new_game()
	_note_backups_reported_by_events("Backup saved before reset: ",
			expected_backup_bytes)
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
	var save_before := read_user_text(SAVE_PATH)
	var autoload_state := _autoload_game_state()
	var previous_hook: Callable = autoload_state._copy_write_hook
	autoload_state._copy_write_hook = func(_tmp_path: String, _content: String) -> bool: return false

	main.select_startup_anchor("bottom")
	main._on_startup_new_game()
	await process_frame
	autoload_state._copy_write_hook = previous_hook

	assert_eq(read_user_text(SAVE_PATH), save_before,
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
	var save_before := read_user_text(SAVE_PATH)
	var autoload_state := _autoload_game_state()
	var previous_hook: Callable = autoload_state._copy_write_hook
	autoload_state._copy_write_hook = func(_tmp_path: String, _content: String) -> bool: return false

	_select_dock_option(DOCK_OPTION_RIGHT)
	await process_frame
	autoload_state._copy_write_hook = previous_hook

	assert_eq(read_user_text(SAVE_PATH), save_before,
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
	assert_eq(main._delete_save_identity, JSON.stringify(colony),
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
		race["replacement_text"] = read_user_text(SAVE_PATH)
		return ok
	main.show_startup_menu()
	main.select_startup_anchor("bottom")
	main._on_startup_new_game()
	autoload_state._copy_write_hook = previous_hook

	assert_true(_events_mention("changed while it was being backed up"),
		"a save that changed during the backup surfaces the cancel notice")
	assert_false(main.game_active,
		"a cancelled New Game starts no colony")
	assert_eq(read_user_text(SAVE_PATH), String(race["replacement_text"]),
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
	assert_eq(read_user_text(SAVE_PATH), String(race["replacement_text"]),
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
		race["replacement_text"] = read_user_text(SAVE_PATH)
		return ok
	_select_dock_option(DOCK_OPTION_RIGHT)
	await process_frame
	autoload_state._copy_write_hook = previous_hook

	assert_true(_events_mention("changed while it was being backed up"),
		"a save that changed during the backup surfaces the cancel notice")
	assert_false(main.game_active,
		"a cancelled orientation change bootstraps no colony")
	assert_eq(read_user_text(SAVE_PATH), String(race["replacement_text"]),
		"the save replaced mid-backup is left byte-identical")
	assert_eq(String(main.settings.get("dock_anchor", "")), "bottom",
		"a cancelled orientation change does not persist the new dock anchor")
	assert_eq(main.dock_side_option.selected, DOCK_OPTION_BOTTOM,
		"a cancelled orientation change reverts the dropdown")


## The force-persist gate inside bootstrap_state (PR #599 review): the reset
## carries its verified identity through the colony build and re-checks it
## at the write. A replacement that lands during the build cancels the write,
## discards the fresh colony, and leaves persist() latched.
func _bootstrap_refuses_a_save_replaced_during_the_build() -> void:
	print("")
	print("--- bootstrap persist refuses a save replaced during the build (PR #599 review) ---")
	_reset_session("bottom")
	game_state.save_game(_previous_colony_save())
	var bound_identity: String = _autoload_game_state().live_save_identity()

	# The replacement lands after the reset's post-backup check, before persist.
	var replacement := _previous_colony_save()
	replacement["tick"] = PREVIOUS_TICK + 11
	game_state.save_game(replacement)
	var replacement_text := read_user_text(SAVE_PATH)
	_autoload_game_state().load_game()

	assert_false(main.bootstrap_state(bound_identity),
		"a save replaced during the build cancels the force-persist")
	assert_eq(read_user_text(SAVE_PATH), replacement_text,
		"the replaced save stays byte-identical")
	assert_false(main.has_persistable_colony(),
		"the discarded fresh colony leaves nothing to flush")
	assert_true(main._reset_gate_blocked,
		"the cancelled persist keeps the quit-flush latch on")
	main.persist(true)
	assert_eq(read_user_text(SAVE_PATH), replacement_text,
		"the quit flush does not write the discarded colony over the replacement")

	# Over a stable slot the same gate proceeds and writes the new colony.
	assert_true(main.bootstrap_state(_autoload_game_state().live_save_identity()),
		"a stable slot passes the persist gate")
	assert_true(FileAccess.file_exists(SAVE_PATH), "the reset persists the new colony")
	assert_eq(int(game_state.load_game().get("tick", -1)), 0,
		"the fresh colony, not the replacement, is on disk")


## A failed backup raced by a replacement must not reveal the Delete Save
## escape bound to the re-read identity (PR #599 review): the warned save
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


## The persist gate's "no identity passed" marker must live outside the
## String domain: on web, live_save_identity() returns a raw, unparseable
## payload unchanged (game_state.gd _local_storage_read /
## live_save_fingerprint), so any string marker can collide with a real
## identity and skip the changed-save check — a replacement landing during
## the build would then be overwritten undetected (PR #625 review). The
## marker is null, which no String identity can equal.
func _web_bootstrap_gate_distinguishes_no_identity_from_a_raw_payload() -> void:
	print("")
	print("--- bootstrap persist gate never confuses an identity with no identity (PR #625 review) ---")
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
	# A raw, unparseable payload: the reader returns it unchanged, so it is
	# the live identity.
	ls[autoload_state.SAVE_KEY] = "reset-bind-none-sentinel"
	var bound_identity: String = autoload_state.live_save_identity()
	if not assert_eq(bound_identity, "reset-bind-none-sentinel",
			"fixture: the raw payload is the live identity"):
		_restore_web_hooks(autoload_state, prior_use, prior_reader, prior_writer, prior_remover)
		return
	# A replacement lands during the colony build, before the persist gate.
	var replacement_payload := JSON.stringify(_previous_colony_save())
	ls[autoload_state.SAVE_KEY] = replacement_payload
	assert_false(main.bootstrap_state(bound_identity),
		"a bound identity equal to the old string marker still activates the gate")
	assert_eq(String(ls.get(autoload_state.SAVE_KEY, "")), replacement_payload,
		"the replacement save is left untouched")
	assert_true(main._reset_gate_blocked,
		"the cancelled persist keeps the quit-flush latch on")

	# A stable slot holding the same raw identity still proceeds and persists.
	ls[autoload_state.SAVE_KEY] = "reset-bind-none-sentinel"
	assert_true(main.bootstrap_state(bound_identity),
		"a stable slot with the raw identity passes the persist gate")
	assert_ne(String(ls.get(autoload_state.SAVE_KEY, "")), "reset-bind-none-sentinel",
		"the reset persists the fresh colony over the stable slot")

	# Omitting the identity skips the pre-build changed-save check, but the
	# bound-identity guard (issue #608) still refuses a write over a save
	# whose identity changed after the last bound write, so the replacement
	# is left untouched instead of overwritten ungated.
	ls[autoload_state.SAVE_KEY] = replacement_payload
	assert_false(main.bootstrap_state(),
		"omitting the identity still refuses over a bound save whose identity changed")
	assert_eq(String(ls.get(autoload_state.SAVE_KEY, "")), replacement_payload,
		"the replacement save is left untouched")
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
	var backups_before: Array = game_state.list_backups()

	main.select_startup_anchor("bottom")
	main._on_startup_new_game()
	await process_frame

	assert_true(FileAccess.file_exists(SAVE_PATH),
		"first-run new game bootstraps a colony to disk")
	assert_eq(game_state.list_backups(), backups_before,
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
	if not assert_true(_isolate_foreign_backups(),
			"foreign backups are quarantined before the backup-creating action"):
		return
	game_state.save_game(_previous_colony_save())
	var first_backup: String = String(game_state.backup_save())
	_note_created_backup_with_expected(first_backup, _read_file_bytes(SAVE_PATH))
	var later_colony: Dictionary = _previous_colony_save()
	later_colony["tick"] = PREVIOUS_TICK + 1
	game_state.save_game(later_colony)
	var second_backup: String = String(game_state.backup_save())
	_note_created_backup_with_expected(second_backup, _read_file_bytes(SAVE_PATH))
	if not assert_true(not first_backup.is_empty() and not second_backup.is_empty(),
			"fixture: two backups created"):
		return

	var captured := capture_user_data()
	var expected_save := read_user_text(SAVE_PATH)
	var expected_backups: Array = game_state.list_backups()
	var expected_contents := {}
	for backup_path in expected_backups:
		expected_contents[String(backup_path)] = read_user_text(String(backup_path))
	if not assert_eq(expected_backups.size(), 2, "fixture: two backups on disk"):
		return

	# Simulate the suite overwriting everything the capture held.
	game_state.clear_game()
	_delete_suite_backups()
	if not assert_false(FileAccess.file_exists(SAVE_PATH),
			"fixture: save cleared after capture"):
		return
	# The restore recreates the suite's own backups, and only where they are
	# missing: a file a developer put at one of those names must not be
	# overwritten, so the round-trip fails on such a collision (PR #607
	# review).
	for backup_path in expected_backups:
		if not assert_false(FileAccess.file_exists(String(backup_path)),
				"the owned restore destination is free: %s" % String(backup_path).get_file()):
			return

	restore_owned_user_data(captured, [first_backup, second_backup])
	assert_eq(read_user_text(SAVE_PATH), expected_save,
		"the captured save is restored byte-for-byte")
	var restored_backups: Array = game_state.list_backups()
	assert_eq(restored_backups, expected_backups,
		"both backups return under their original names")
	for backup_path in expected_backups:
		assert_eq(read_user_text(String(backup_path)),
			String(expected_contents[String(backup_path)]),
			"backup content restored unchanged: %s" % String(backup_path).get_file())
	# The restore recreated the suite's own backups under names the sweep
	# had retired; re-record them with the bytes the capture held so the
	# teardown sweep still removes them (PR #607 review).
	for backup_path in expected_backups:
		_note_created_backup_with_expected(String(backup_path),
				String(expected_contents[String(backup_path)]).to_utf8_buffer())


## A pre-existing zero-byte save or backup must come back zero-byte, not be
## deleted because its captured content looked like "absent" (PR #518 review,
## tests line 356). The restore owns only the backup the suite created: a
## backup it did not capture is left for the suite's own byte-verified
## cleanup, so the empty-vs-absent split cannot regress either way.
func _zero_byte_user_files_restore_verbatim() -> void:
	print("")
	print("--- zero-byte captures restore, run-created files cleaned up (PR #518 review) ---")
	_reset_session("bottom")
	if not assert_true(_isolate_foreign_backups(),
			"foreign backups are quarantined before the backup-creating action"):
		return
	# Absent at capture: a save the run writes there must not survive.
	var fresh_capture := capture_user_data()
	game_state.save_game(_previous_colony_save())
	restore_owned_user_data(fresh_capture, [])
	assert_false(FileAccess.file_exists(SAVE_PATH),
		"save created after an absent capture is cleaned up")
	write_user_text(SAVE_PATH, "")
	var zero_backup_name := _reserve_probe_backup_name("zero-byte")
	if not assert_true(not zero_backup_name.is_empty(),
			"fixture: a free zero-byte probe name was reserved"):
		return
	var zero_backup_path := "user://%s" % zero_backup_name
	write_user_text(zero_backup_path, "")
	_note_created_backup_with_expected(zero_backup_name, PackedByteArray())
	if not assert_true(FileAccess.file_exists(SAVE_PATH)
			and FileAccess.file_exists(zero_backup_path),
			"fixture: zero-byte save and backup on disk"):
		return

	var captured := capture_user_data()
	# Trample exactly how the suite does: overwrite the save, add a backup.
	game_state.save_game(_previous_colony_save())
	var trampled_save_bytes: Variant = _read_file_bytes(SAVE_PATH)
	var created_backup: String = String(game_state.backup_save())
	_note_created_backup_with_expected(created_backup, trampled_save_bytes)
	if not assert_true(not created_backup.is_empty(),
			"fixture: run overwrote the save and created a backup"):
		return

	# A backup the developer imports after the capture must survive the
	# restore: the full restore removes every root backup the capture never
	# held, and rewrites captured ones from decoded text (PR #607 review).
	var imported_name := _reserve_probe_backup_name("imported-mid-run")
	if not assert_true(not imported_name.is_empty(),
			"fixture: a free imported-backup name was reserved"):
		return
	var imported_text := "backup imported after the capture"
	write_user_text("user://%s" % imported_name, imported_text)
	_note_probe_fixture("user://%s" % imported_name)

	restore_owned_user_data(captured, [zero_backup_path])
	assert_true(FileAccess.file_exists(SAVE_PATH),
		"zero-byte save is recreated, not left deleted")
	assert_true(FileAccess.file_exists(zero_backup_path),
		"zero-byte backup is recreated, not left deleted")
	assert_eq(read_user_text(SAVE_PATH), "", "restored save holds its zero bytes")
	assert_eq(read_user_text(zero_backup_path), "",
		"restored backup holds its zero bytes")
	assert_eq(read_user_text("user://%s" % imported_name), imported_text,
		"a backup imported after the capture survives the restore")
	assert_true(FileAccess.file_exists(created_backup),
		"a backup the restore does not own is left alone")
	_delete_suite_backups()
	assert_false(FileAccess.file_exists(created_backup),
		"backup created after the capture is cleaned up")
	_delete_probe_backup_if_mine(imported_name, imported_text)


## The return can meet a root file of its own name: a leftover from an
## interrupted run, or a file put back at user:// in the gap. An identical
## root copy collapses to one root file and the verified stash duplicate is
## dropped — root is kept, not delete-then-renamed, so an unwritable stash
## directory cannot strand the backup. Any byte difference keeps both copies:
## overwriting root on a decoded-text match alone could destroy a
## byte-distinct developer file, and lossy text rewrites no longer arise
## (teardown restores player files only; stash-owned journal replay leaves
## backups alone). The probe name carries no BACKUP_PREFIX, so no
## capture/restore path can adopt a stranded probe as player data even if an
## interrupted run leaves one behind.
func _stash_return_resolves_root_collision() -> void:
	print("")
	print("--- stash return resolves a root-name collision (PR #607 review) ---")
	var dir := DirAccess.open("user://")
	if not assert_true(dir != null, "fixture: user:// directory openable"):
		return
	_clear_probe_fixtures()

	# Identical bytes: the root copy is already correct, so the stash duplicate
	# is dropped and the stash consumed — without deleting root first, which
	# would strand the backup if the stash directory is not writable.
	var stash_dir := _reserve_probe_dir(PROBE_STASH_DIR_NAME)
	var probe_name := _reserve_probe_name(PROBE_FILE_NAME.get_basename())
	if not assert_true(not stash_dir.is_empty() and not probe_name.is_empty(),
			"fixture: fresh probe stash and name reserved"):
		return
	if not assert_true(dir.make_dir(stash_dir) == OK,
			"fixture: probe stash directory created"):
		return
	_probe_dirs[stash_dir] = true
	var root_path := "user://%s" % probe_name
	var stash_path := "user://%s/%s" % [stash_dir, probe_name]
	write_user_text(stash_path, "identical bytes")
	_note_probe_fixture(stash_path)
	write_user_text(root_path, "identical bytes")
	_note_probe_fixture(root_path)
	_return_stashed_backups(stash_dir)
	assert_eq(read_user_text(root_path), "identical bytes",
		"an identical root copy collapses to a single root file")
	assert_true(DirAccess.open("user://%s" % stash_dir) == null,
		"the emptied probe stash directory is removed")
	_clear_probe_fixtures()

	# Different bytes: both survive — the root file is untouched and the
	# stashed copy stays in the stash for a later run to retry.
	stash_dir = _reserve_probe_dir(PROBE_STASH_DIR_NAME)
	probe_name = _reserve_probe_name(PROBE_FILE_NAME.get_basename())
	if not assert_true(not stash_dir.is_empty() and not probe_name.is_empty(),
			"fixture: fresh probe stash and name reserved"):
		return
	if not assert_true(dir.make_dir(stash_dir) == OK,
			"fixture: probe stash directory recreated"):
		return
	_probe_dirs[stash_dir] = true
	root_path = "user://%s" % probe_name
	stash_path = "user://%s/%s" % [stash_dir, probe_name]
	write_user_text(stash_path, "stashed original")
	_note_probe_fixture(stash_path)
	write_user_text(root_path, "a different root file")
	_note_probe_fixture(root_path)
	_return_stashed_backups(stash_dir)
	assert_eq(read_user_text(root_path), "a different root file",
		"a differing root file is not overwritten")
	assert_eq(read_user_text(stash_path), "stashed original",
		"the stashed copy is kept, not overwritten")
	_clear_probe_fixtures()

	# Equal decoded text, different bytes (invalid UTF-8 decodes lossily onto
	# U+FFFD): still both copies — a decoded-text match alone never overwrites
	# root, because that could destroy a byte-distinct developer file
	# (PR #607 review).
	stash_dir = _reserve_probe_dir(PROBE_STASH_DIR_NAME)
	probe_name = _reserve_probe_name(PROBE_FILE_NAME.get_basename())
	if not assert_true(not stash_dir.is_empty() and not probe_name.is_empty(),
			"fixture: fresh probe stash and name reserved"):
		return
	if not assert_true(dir.make_dir(stash_dir) == OK,
			"fixture: probe stash directory recreated for the lossy-decode case"):
		return
	_probe_dirs[stash_dir] = true
	root_path = "user://%s" % probe_name
	stash_path = "user://%s/%s" % [stash_dir, probe_name]
	_write_bytes(stash_path, PackedByteArray([0x61, 0xC3, 0x62]))
	_note_probe_fixture(stash_path)
	_write_bytes(root_path, PackedByteArray([0x61, 0xEF, 0xBF, 0xBD, 0x62]))
	_note_probe_fixture(root_path)
	_return_stashed_backups(stash_dir)
	assert_true(_read_file_bytes(root_path) == PackedByteArray([0x61, 0xEF, 0xBF, 0xBD, 0x62]),
		"a text-only match never overwrites the root file")
	assert_true(_read_file_bytes(stash_path) == PackedByteArray([0x61, 0xC3, 0x62]),
		"the stashed copy is kept when root differs in bytes")
	_clear_probe_fixtures()

	# A root symlink pointing at the stashed file reads byte-identical, and
	# dropping the stash copy would dangle the link: the return keeps both
	# files and reports itself incomplete (PR #607 review).
	if OS.get_name() != "Windows":
		stash_dir = _reserve_probe_dir(PROBE_STASH_DIR_NAME)
		probe_name = _reserve_probe_name(PROBE_FILE_NAME.get_basename())
		if not assert_true(not stash_dir.is_empty() and not probe_name.is_empty(),
				"fixture: fresh probe stash and name reserved"):
			return
		if not assert_true(dir.make_dir(stash_dir) == OK,
				"fixture: probe stash directory created for the symlink case"):
			return
		_probe_dirs[stash_dir] = true
		root_path = "user://%s" % probe_name
		stash_path = "user://%s/%s" % [stash_dir, probe_name]
		write_user_text(stash_path, "the only copy")
		_note_probe_fixture(stash_path)
		if not assert_true(_create_link(root_path, stash_path),
				"fixture: root symlink to the stash file created"):
			_clear_probe_fixtures()
			return
		assert_false(_return_stashed_backups(stash_dir),
				"a symlinked root file makes the return incomplete")
		assert_eq(read_user_text(stash_path), "the only copy",
				"a symlinked root never costs the stash its only copy")
		assert_eq(read_user_text(root_path), "the only copy",
				"the root link still resolves to the stashed backup")
		# Unlink the root fixture before the stash fixture: it points at the
		# stash copy, so removing the stash first would leave it dangling.
		dir.remove(probe_name)
		_clear_probe_fixtures()

		# The stash path itself linked to another directory: the return must
		# not relocate the unrelated files it points at (PR #607 review).
		var link_target_dir := _reserve_probe_dir("stash_link_target_suite_stash")
		if not assert_true(not link_target_dir.is_empty(),
				"fixture: a fresh link target name was reserved"):
			return
		if not assert_true(dir.make_dir(link_target_dir) == OK,
				"fixture: link target directory created"):
			return
		write_user_text("user://%s/foreign.txt" % link_target_dir, "unrelated file")
		stash_dir = _reserve_probe_dir(PROBE_STASH_DIR_NAME)
		if not assert_true(not stash_dir.is_empty(),
				"fixture: a fresh linked-stash name was reserved"):
			return
		# Recorded so cleanup unlinks the link itself and never enumerates
		# through it into the target directory (PR #607 review).
		_probe_dirs[stash_dir] = true
		if not assert_true(_create_link("user://" + stash_dir, "user://" + link_target_dir),
				"fixture: stash path symlinked to another directory"):
			_clear_probe_fixtures()
			return
		assert_false(_return_stashed_backups(stash_dir),
				"a symlinked stash path is refused")
		assert_eq(read_user_text("user://%s/foreign.txt" % link_target_dir), "unrelated file",
				"files behind a linked stash path are never relocated")
		_clear_probe_fixtures()
		var link_target := DirAccess.open("user://" + link_target_dir)
		if link_target != null:
			link_target.remove("foreign.txt")
			dir.remove(link_target_dir)

		# A dangling root symlink resolves to nothing, so file_exists misses
		# it; the return must still see the link and keep the stash copy rather
		# than renaming over it (PR #607 review).
		stash_dir = _reserve_probe_dir(PROBE_STASH_DIR_NAME)
		probe_name = _reserve_probe_name(PROBE_FILE_NAME.get_basename())
		if not assert_true(not stash_dir.is_empty() and not probe_name.is_empty(),
				"fixture: fresh probe stash and name reserved"):
			return
		if not assert_true(dir.make_dir(stash_dir) == OK,
				"fixture: probe stash directory created for the dangling-link case"):
			return
		_probe_dirs[stash_dir] = true
		root_path = "user://%s" % probe_name
		stash_path = "user://%s/%s" % [stash_dir, probe_name]
		write_user_text(stash_path, "the stashed copy")
		_note_probe_fixture(stash_path)
		if not assert_true(_create_link(root_path, "user://absent-dangling-link-target"),
				"fixture: dangling root symlink created"):
			_clear_probe_fixtures()
			return
		assert_false(_return_stashed_backups(stash_dir),
				"a dangling root link makes the return incomplete")
		assert_eq(read_user_text(stash_path), "the stashed copy",
				"a dangling root link never costs the stash its copy")
		assert_true(dir.is_link(probe_name),
				"the dangling root link is left in place, not renamed over")
		dir.remove(probe_name)
		_clear_probe_fixtures()


## A stashed link is never dropped as a duplicate (PR #607 review): a link
## resolves to its target, so matching bytes do not make it the same file as
## the root copy, and the developer's own link must survive the return.
func _stashed_links_are_never_dropped_as_duplicates() -> void:
	print("")
	print("--- stashed links are never dropped as duplicates (PR #607 review) ---")
	var dir := DirAccess.open("user://")
	if not assert_true(dir != null, "fixture: user:// directory openable"):
		return
	_clear_probe_fixtures()
	var probe_stash := _reserve_probe_dir(PROBE_STASH_DIR_NAME)
	var backup_name := _reserve_probe_backup_name("stashed-link")
	var target_name := _reserve_probe_name("stashed-link-target")
	if not assert_true(not probe_stash.is_empty() and not backup_name.is_empty()
			and not target_name.is_empty(),
			"fixture: free stashed-link probe names were reserved"):
		return
	if not assert_true(dir.make_dir(probe_stash) == OK,
			"fixture: probe stash directory created"):
		return
	_probe_dirs[probe_stash] = true
	var duplicate_text := "the same bytes on both sides"
	write_user_text("user://%s" % target_name, duplicate_text)
	_note_probe_fixture("user://%s" % target_name)
	write_user_text("user://%s" % backup_name, duplicate_text)
	_note_probe_fixture("user://%s" % backup_name)
	if OS.get_name() != "Windows":
		if not assert_true(_create_link("user://%s/%s" % [probe_stash, backup_name],
				"user://%s" % target_name),
				"fixture: link created in the probe stash"):
			_delete_probe_backup_if_mine(backup_name, duplicate_text)
			_delete_probe_backup_if_mine(target_name, duplicate_text)
			_clear_probe_fixtures()
			return
		assert_false(_return_stashed_backups(probe_stash),
				"a stashed link makes the return incomplete")
		assert_eq(read_user_text("user://%s" % backup_name), duplicate_text,
				"the root file is untouched")
		var stash := DirAccess.open("user://" + probe_stash)
		if assert_true(stash != null, "fixture: the probe stash is still openable"):
			assert_true(stash.is_link(backup_name),
					"the stashed link stays in the stash")
			stash.remove(backup_name)
	_delete_probe_backup_if_mine(backup_name, duplicate_text)
	_delete_probe_backup_if_mine(target_name, duplicate_text)
	_clear_probe_fixtures()


## The duplicate drop runs against the developer's live directory before
## isolation, where production pruning or an import can change the root copy at
## any moment. A root that no longer holds the verified bytes after the drop
## gets the copy re-filed from the bytes the return still holds, and reports
## itself incomplete, so a drop can never be the act that strands the original
## bytes (PR #607 review).
func _duplicate_drop_reverifies_the_root_copy() -> void:
	print("")
	print("--- the duplicate drop re-verifies the root copy (PR #607 review) ---")
	var dir := DirAccess.open("user://")
	if not assert_true(dir != null, "fixture: user:// directory openable"):
		return
	var original_text := "the only copy of these bytes"

	# Production pruning removed the root backup inside the drop window.
	var stash_dir := _reserve_probe_dir(PROBE_STASH_DIR_NAME)
	var probe_name := _reserve_probe_name(PROBE_FILE_NAME.get_basename())
	if not assert_true(not stash_dir.is_empty() and not probe_name.is_empty(),
			"fixture: fresh probe stash and name reserved"):
		return
	if not assert_true(dir.make_dir(stash_dir) == OK,
			"fixture: probe stash directory created"):
		return
	_probe_dirs[stash_dir] = true
	var stash_path := "user://%s/%s" % [stash_dir, probe_name]
	var root_path := "user://%s" % probe_name
	write_user_text(stash_path, original_text)
	_note_probe_fixture(stash_path)
	write_user_text(root_path, original_text)
	_note_probe_fixture(root_path)
	_duplicate_drop_window_observer = func() -> void:
		dir.remove(probe_name)
	assert_false(_return_stashed_backups(stash_dir),
			"a root pruned during the drop makes the return incomplete")
	_duplicate_drop_window_observer = Callable()
	assert_eq(read_user_text(stash_path), original_text,
			"the dropped copy is re-filed in the stash, so no bytes are lost")
	assert_false(FileAccess.file_exists(root_path),
			"the pruned root is left as the game left it")
	# The re-filed copy is a new file: re-claim it so cleanup can free it.
	_note_probe_fixture(stash_path)
	_clear_probe_fixtures()

	# A developer import landed on the root name inside the drop window: the
	# import keeps its file, the stashed bytes go back to the stash, and the
	# return is incomplete.
	stash_dir = _reserve_probe_dir(PROBE_STASH_DIR_NAME)
	probe_name = _reserve_probe_name(PROBE_FILE_NAME.get_basename())
	if not assert_true(not stash_dir.is_empty() and not probe_name.is_empty(),
			"fixture: fresh probe stash and name reserved for the import case"):
		return
	if not assert_true(dir.make_dir(stash_dir) == OK,
			"fixture: probe stash directory recreated for the import case"):
		return
	_probe_dirs[stash_dir] = true
	stash_path = "user://%s/%s" % [stash_dir, probe_name]
	root_path = "user://%s" % probe_name
	write_user_text(stash_path, original_text)
	_note_probe_fixture(stash_path)
	write_user_text(root_path, original_text)
	_note_probe_fixture(root_path)
	var imported_text := "a backup imported mid-return"
	_duplicate_drop_window_observer = func() -> void:
		dir.remove(probe_name)
		write_user_text(root_path, imported_text)
		_note_probe_fixture(root_path)
	assert_false(_return_stashed_backups(stash_dir),
			"a root replaced during the drop makes the return incomplete")
	_duplicate_drop_window_observer = Callable()
	assert_eq(read_user_text(root_path), imported_text,
			"a root file that arrived during the drop is never overwritten")
	assert_eq(read_user_text(stash_path), original_text,
			"the stashed bytes are re-filed beside the import")
	# The re-filed copy is a new file: re-claim it so cleanup can free it.
	_note_probe_fixture(stash_path)
	_clear_probe_fixtures()

	# No change inside the window: the drop stands and the stash is freed.
	stash_dir = _reserve_probe_dir(PROBE_STASH_DIR_NAME)
	probe_name = _reserve_probe_name(PROBE_FILE_NAME.get_basename())
	if not assert_true(not stash_dir.is_empty() and not probe_name.is_empty(),
			"fixture: fresh probe stash and name reserved for the clean case"):
		return
	if not assert_true(dir.make_dir(stash_dir) == OK,
			"fixture: probe stash directory recreated for the clean case"):
		return
	_probe_dirs[stash_dir] = true
	stash_path = "user://%s/%s" % [stash_dir, probe_name]
	root_path = "user://%s" % probe_name
	write_user_text(stash_path, original_text)
	_note_probe_fixture(stash_path)
	write_user_text(root_path, original_text)
	_note_probe_fixture(root_path)
	assert_true(_return_stashed_backups(stash_dir),
			"an untouched identical root still collapses to one file")
	assert_false(FileAccess.file_exists(stash_path),
			"the verified duplicate is gone")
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
	var probe_stash := _reserve_probe_dir(PROBE_STASH_DIR_NAME)
	var probe_name := _reserve_probe_name(PROBE_FILE_NAME.get_basename())
	if not assert_true(not probe_stash.is_empty() and not probe_name.is_empty(),
			"fixture: fresh probe stash and name reserved"):
		return
	if not assert_true(dir.make_dir(probe_stash) == OK,
			"fixture: probe stash directory created"):
		return
	_probe_dirs[probe_stash] = true
	# The failed attempt moved this file into the stash before hitting the
	# collision; the rollback must put it back with its content.
	write_user_text("user://%s" % probe_name, "moved before the collision")
	_note_probe_fixture("user://%s" % probe_name)
	dir.rename(probe_name, "%s/%s" % [probe_stash, probe_name])
	_unstash_moved_backups([probe_name], probe_stash)
	assert_eq(read_user_text("user://%s" % probe_name), "moved before the collision",
		"a moved backup is rolled back to the root with its content")
	assert_false(FileAccess.file_exists("user://%s/%s" % [probe_stash, probe_name]),
		"the rolled-back file leaves the stash")

	# A root name that reappeared keeps its file: the stashed copy is the safe
	# leftover, never an overwrite of what now sits at the root.
	write_user_text("user://%s/%s" % [probe_stash, probe_name], "stashed original")
	_note_probe_fixture("user://%s/%s" % [probe_stash, probe_name])
	write_user_text("user://%s" % probe_name, "a different root file")
	_note_probe_fixture("user://%s" % probe_name)
	_unstash_moved_backups([probe_name], probe_stash)
	assert_eq(read_user_text("user://%s" % probe_name), "a different root file",
		"a reappeared root file is not overwritten by the rollback")
	assert_eq(read_user_text("user://%s/%s" % [probe_stash, probe_name]), "stashed original",
			"the stashed copy stays in the stash when the root file reappeared")
	_clear_probe_fixtures()


## Probe fixture cleanup owns only its own files (PR #607 review): an entry a
## developer placed in the probe stash directory survives the cleanup, and the
## directory is left in place rather than emptied underneath it.
func _probe_cleanup_leaves_foreign_entries_alone() -> void:
	print("")
	print("--- probe cleanup leaves foreign entries alone (PR #607 review) ---")
	var dir := DirAccess.open("user://")
	if not assert_true(dir != null, "fixture: user:// directory openable"):
		return
	_clear_probe_fixtures()
	var probe_stash := _reserve_probe_dir(PROBE_STASH_DIR_NAME)
	var probe_name := _reserve_probe_name(PROBE_FILE_NAME.get_basename())
	if not assert_true(not probe_stash.is_empty() and not probe_name.is_empty(),
			"fixture: fresh probe stash and name reserved"):
		return
	if not assert_true(dir.make_dir(probe_stash) == OK,
			"fixture: probe stash directory created"):
		return
	_probe_dirs[probe_stash] = true
	var foreign_entry := "foreign stash entry.txt"
	write_user_text("user://%s/%s" % [probe_stash, foreign_entry], "not the suite's")
	write_user_text("user://%s/%s" % [probe_stash, probe_name], "the suite's own")
	_note_probe_fixture("user://%s/%s" % [probe_stash, probe_name])
	write_user_text("user://%s" % probe_name, "the suite's own at the root")
	_note_probe_fixture("user://%s" % probe_name)
	_clear_probe_fixtures()
	assert_eq(read_user_text("user://%s/%s" % [probe_stash, foreign_entry]), "not the suite's",
			"a foreign probe stash entry survives the fixture cleanup")
	assert_false(FileAccess.file_exists("user://%s" % probe_name),
			"the suite's own root fixture is removed")
	assert_false(FileAccess.file_exists("user://%s/%s" % [probe_stash, probe_name]),
			"the suite's own stash fixture is removed")
	assert_true(DirAccess.open("user://%s" % probe_stash) != null,
			"a directory still holding a foreign entry is left in place")
	var stash := DirAccess.open("user://%s" % probe_stash)
	if stash != null:
		stash.remove(foreign_entry)
	dir.remove(probe_stash)


## Crash shape the suite must survive (PR #607 review): an interrupted run
## left a stash-owned journal and a stash. Replay restores the player files
## and leaves backups alone — the root file (the stand-in for an original the
## developer moved out of the stash) survives, and the stashed copy stays
## untouched. The probe journal is a file at its own per-run (pid-suffixed)
## path, so parallel runs never truncate or consume each other's; the live
## journal is never touched.
func _journal_replay_honors_stash_ownership() -> void:
	print("")
	print("--- journal replay honors stash ownership (PR #607 review) ---")
	var dir := DirAccess.open("user://")
	if not assert_true(dir != null, "fixture: user:// directory openable"):
		return
	# Start from a known root: one backup file standing in for an original the
	# developer moved out of the stash after a crash, and no stray probes.
	_delete_suite_backups()
	_clear_probe_fixtures()
	var replay_backup_name := _reserve_probe_backup_name("replay-probe")
	if not assert_true(not replay_backup_name.is_empty(),
			"fixture: a free replay probe name was reserved"):
		_clear_probe_fixtures()
		return
	write_user_text("user://%s" % replay_backup_name, "moved out of the stash")
	_note_created_backup_with_expected(replay_backup_name,
			"moved out of the stash".to_utf8_buffer())
	var probe_stash := _reserve_probe_dir(PROBE_STASH_DIR_NAME)
	var stashed_name := _reserve_probe_name(PROBE_FILE_NAME.get_basename())
	if not assert_true(not probe_stash.is_empty() and not stashed_name.is_empty(),
			"fixture: fresh probe stash and name reserved"):
		_clear_probe_fixtures()
		return
	if not assert_true(dir.make_dir(probe_stash) == OK,
			"fixture: probe stash directory created"):
		return
	_probe_dirs[probe_stash] = true
	write_user_text("user://%s/%s" % [probe_stash, stashed_name],
			"stashed original bytes")
	_note_probe_fixture("user://%s/%s" % [probe_stash, stashed_name])
	# user:// is this run's exclusive fixture directory, so a fixed journal name
	# cannot truncate or delete another run's or a developer's file (PR #607 review).
	var probe_journal := "user://windowstead-test-dock-side-replay-probe.json"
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
		"backups_stashed": true,
	}))
	journal_file.close()
	_recover_pending_user_data(probe_journal)
	assert_eq(read_user_text(SAVE_PATH), "SAVE-TRAMPLED-BY-INTERRUPTED-RUN",
			"replay restored the journaled player files")
	var root_names := _backup_file_names(dir)
	assert_eq(root_names.size(), 1,
			"replay neither deleted the root backup nor created another")
	assert_eq(root_names[0], replay_backup_name,
			"the root backup survived replay under its own name")
	assert_eq(read_user_text("user://%s/%s" % [probe_stash, stashed_name]),
			"stashed original bytes",
			"the stashed backup stayed in the stash, untouched")
	assert_false(FileAccess.file_exists(probe_journal),
			"the probe journal was consumed")
	_clear_probe_fixtures()


## A journal left by an interrupted run of an EARLIER version of this suite
## carries no stash-ownership flag: the shared replay would delete every
## root backup the capture never held and rewrite captured ones from decoded
## text. This suite's startup replay recovers the player files and keeps the
## backups that are on disk — a backup the developer imported after the
## capture survives, a captured backup keeps the bytes it holds now, and a
## captured backup the interrupted run deleted comes back (PR #607 review).
func _journal_replay_preserves_backups_for_this_suite() -> void:
	print("")
	print("--- journal replay preserves backups for this suite (PR #607 review) ---")
	var dir := DirAccess.open("user://")
	if not assert_true(dir != null, "fixture: user:// directory openable"):
		return
	_delete_suite_backups()
	_clear_probe_fixtures()
	var captured_name := _reserve_probe_backup_name("legacy-journal")
	var deleted_name := _reserve_probe_backup_name("deleted-mid-run")
	var imported_name := _reserve_probe_backup_name("imported-mid-run")
	if not assert_true(not captured_name.is_empty() and not deleted_name.is_empty()
			and not imported_name.is_empty(),
			"fixture: free legacy-journal probe names were reserved"):
		return
	write_user_text("user://%s" % captured_name, "captured backup bytes")
	_note_probe_fixture("user://%s" % captured_name)
	write_user_text("user://%s" % deleted_name, "captured backup the run deleted")
	_note_probe_fixture("user://%s" % deleted_name)
	write_user_text("user://%s" % imported_name, "backup imported after the capture")
	_note_probe_fixture("user://%s" % imported_name)
	# user:// is this run's exclusive fixture directory, so a fixed journal name
	# cannot truncate or delete another run's or a developer's file (PR #607 review).
	var probe_journal := "user://windowstead-test-dock-side-legacy-journal.json"
	var journal_file := FileAccess.open(probe_journal, FileAccess.WRITE)
	if not assert_true(journal_file != null, "probe journal file writable"):
		return
	# The journal shape an interrupted pre-change run left behind: no
	# stash-ownership flag, and a backup inventory from the capture.
	journal_file.store_string(JSON.stringify({
		"save": "SAVE-TRAMPLED-BY-INTERRUPTED-RUN",
		"settings": false,
		"undo": false,
		"undo_stage": false,
		"backups": {
			"user://%s" % captured_name: "captured backup bytes",
			"user://%s" % deleted_name: "captured backup the run deleted",
		},
	}))
	journal_file.close()
	# The developer swapped the captured backup's bytes after the capture: a
	# replay that rewrites it from decoded text would corrupt them. The
	# interrupted run deleted the other captured backup.
	write_user_text("user://%s" % captured_name, "developer bytes after the capture")
	_note_probe_fixture("user://%s" % captured_name)
	dir.remove(deleted_name)
	_recover_pending_user_data(probe_journal)
	# Replay recreated the deleted backup as a fresh file: re-record the name
	# so the probe's cleanup removes exactly the file now present.
	_note_probe_fixture("user://%s" % deleted_name)
	assert_eq(read_user_text(SAVE_PATH), "SAVE-TRAMPLED-BY-INTERRUPTED-RUN",
			"replay restored the journaled player files")
	assert_eq(read_user_text("user://%s" % captured_name), "developer bytes after the capture",
			"a captured backup is not rewritten from decoded text")
	assert_eq(read_user_text("user://%s" % deleted_name), "captured backup the run deleted",
			"a captured backup the interrupted run deleted comes back")
	assert_eq(read_user_text("user://%s" % imported_name), "backup imported after the capture",
			"a root backup the capture never held is not deleted")
	assert_false(FileAccess.file_exists(probe_journal),
			"the probe journal was consumed")
	_delete_probe_backup_if_mine(captured_name, "developer bytes after the capture")
	_delete_probe_backup_if_mine(deleted_name, "captured backup the run deleted")
	_delete_probe_backup_if_mine(imported_name, "backup imported after the capture")
	_clear_probe_fixtures()


## Backup-prefixed files the suite cannot prove it created are left alone by
## cleanup: a backup copied into user:// during the run must survive every
## reset and the teardown sweep (PR #607 review). The probe reserves a fresh
## name instead of writing a fixed one, so it can never truncate or delete a
## backup a developer imported under that name, and it removes its own file
## only after verifying the bytes are still the probe's.
func _cleanup_keeps_backups_the_suite_did_not_create() -> void:
	print("")
	print("--- cleanup keeps backups the suite did not create (PR #607 review) ---")
	_delete_suite_backups()
	var foreign_name := _reserve_probe_backup_name("foreign-probe")
	if not assert_true(not foreign_name.is_empty(),
			"fixture: a free foreign probe name was reserved"):
		return
	var foreign_text := "developer backup dropped mid-run"
	write_user_text("user://%s" % foreign_name, foreign_text)
	_note_probe_fixture("user://%s" % foreign_name)
	_delete_suite_backups()
	assert_true(FileAccess.file_exists("user://%s" % foreign_name),
			"an unrecorded backup survives the suite cleanup")
	_delete_probe_backup_if_mine(foreign_name, foreign_text)


## Production pruning isolation (PR #607 review): backup_save() deletes the
## oldest root backups beyond MAX_BACKUPS, and pruning cannot tell a
## developer's mid-run copy from the suite's own. Five unrecorded backups sit
## at the root when a backup-creating action runs: quarantine keeps them out
## of pruning's view, and only the action's own event report — never a
## directory diff — may claim a backup for cleanup.
func _backup_creation_cannot_prune_foreign_backups() -> void:
	print("")
	print("--- backup creation cannot prune foreign backups (PR #607 review) ---")
	_delete_suite_backups()
	var foreign_text := "foreign backup for the pruning probe"
	var foreign_names: Array[String] = []
	for i in range(5):
		var foreign_name := _reserve_probe_backup_name("prune-probe")
		if not assert_true(not foreign_name.is_empty(),
				"fixture: a free foreign probe name was reserved"):
			return
		write_user_text("user://%s" % foreign_name, foreign_text)
		_note_probe_fixture("user://%s" % foreign_name)
		foreign_names.append(foreign_name)
	_reset_session("bottom")
	game_state.save_game(_previous_colony_save())
	if not assert_true(_isolate_foreign_backups(),
			"foreign backups are quarantined before the backup-creating action"):
		# The probe's own files stay at the root only if they were never
		# moved; remove them (content-verified) so a failed run leaves no
		# probe footprint behind.
		for foreign_name in foreign_names:
			_delete_probe_backup_if_mine(foreign_name, foreign_text)
		return
	var expected_backup_bytes: Variant = _read_file_bytes(SAVE_PATH)
	_select_dock_option(DOCK_OPTION_RIGHT)
	_note_backups_reported_by_events("Backup saved before the change: ",
			expected_backup_bytes)
	await process_frame
	assert_eq(game_state.list_backups().size(), 1,
		"the action created one backup and pruning reached nothing else")
	_restore_isolated_backups()
	var survivors := 0
	for foreign_name in foreign_names:
		if FileAccess.file_exists("user://%s" % foreign_name):
			survivors += 1
	assert_eq(survivors, foreign_names.size(),
		"every foreign backup survived the backup-creating action")
	# Cleanup claims only what the action's event reported: the action's
	# backup goes, the foreign files stay.
	_delete_suite_backups()
	survivors = 0
	for foreign_name in foreign_names:
		if FileAccess.file_exists("user://%s" % foreign_name):
			survivors += 1
	assert_eq(survivors, foreign_names.size(),
		"cleanup never claims a backup it did not create")
	for foreign_name in foreign_names:
		_delete_probe_backup_if_mine(foreign_name, foreign_text)


## A removed file's name is free again (PR #607 review): the ledger records
## the bytes a created file held and retires the name with the file, so a
## backup a developer later drops at that name is never claimed by the next
## sweep — and isolation never trusts a stale entry either.
func _retired_backup_names_are_free_again() -> void:
	print("")
	print("--- retired backup names are free again (PR #607 review) ---")
	_delete_suite_backups()
	var suite_name := _reserve_probe_backup_name("retire-probe")
	if not assert_true(not suite_name.is_empty(),
			"fixture: a free suite probe name was reserved"):
		return
	var suite_text := "suite created this backup"
	write_user_text("user://%s" % suite_name, suite_text)
	_note_created_backup_with_expected(suite_name, suite_text.to_utf8_buffer())
	_delete_suite_backups()
	assert_false(FileAccess.file_exists("user://%s" % suite_name),
		"the suite removes its own recorded backup")
	# A developer drops a different backup at the freed name: the next sweep
	# must not claim it.
	var replacement_text := "developer copy at the freed name"
	write_user_text("user://%s" % suite_name, replacement_text)
	_note_probe_fixture("user://%s" % suite_name)
	_delete_suite_backups()
	assert_eq(read_user_text("user://%s" % suite_name), replacement_text,
		"a backup dropped at a retired name survives the next sweep")
	# Isolation trusts only recorded bytes, not the name: the replacement is
	# quarantined like any foreign file.
	if not assert_true(_isolate_foreign_backups(),
			"fixture: isolation succeeded for the replacement probe"):
		_delete_probe_backup_if_mine(suite_name, replacement_text)
		return
	assert_false(FileAccess.file_exists("user://%s" % suite_name),
		"the replacement at a retired name is quarantined, not trusted")
	assert_true(_restore_isolated_backups(), "the quarantine return completed")
	assert_eq(read_user_text("user://%s" % suite_name), replacement_text,
		"the quarantined replacement is back at the root")
	# A recorded name whose bytes were swapped in place is not ours either.
	var swap_name := _reserve_probe_backup_name("swap-probe")
	if not assert_true(not swap_name.is_empty(),
			"fixture: a free swap probe name was reserved"):
		_delete_probe_backup_if_mine(suite_name, replacement_text)
		return
	write_user_text("user://%s" % swap_name, "original suite bytes")
	_note_created_backup_with_expected(swap_name, "original suite bytes".to_utf8_buffer())
	write_user_text("user://%s" % swap_name, "developer swap-in bytes")
	# The rewrite is the probe's own: re-record the name so its cleanup can
	# remove the file the probe left behind.
	_note_probe_fixture("user://%s" % swap_name)
	_delete_suite_backups()
	assert_eq(read_user_text("user://%s" % swap_name), "developer swap-in bytes",
		"a recorded name whose bytes no longer match is left in place")
	_delete_probe_backup_if_mine(swap_name, "developer swap-in bytes")
	_delete_probe_backup_if_mine(suite_name, replacement_text)


## A dangling symlink or a directory sitting at a probe name is occupied, not
## free: reservations must skip it, so a probe write can never follow a
## developer's link and cleanup can never unlink it (PR #607 review).
func _reservations_refuse_links_and_directories() -> void:
	print("")
	print("--- reservations refuse links and directories (PR #607 review) ---")
	var dir := DirAccess.open("user://")
	if not assert_true(dir != null, "fixture: user:// directory openable"):
		return
	# Every fixture takes a freshly reserved name: a fixed one could be a
	# developer directory, and ln -s drops the link inside it instead of
	# rejecting the destination (PR #607 review).
	var plain_name := _reserve_probe_name("reserve-probe")
	if not assert_true(not plain_name.is_empty(),
			"fixture: a free plain probe name was reserved"):
		return
	if OS.get_name() != "Windows":
		if not assert_true(_create_link("user://" + plain_name,
				"user://absent-reservation-target"),
				"fixture: dangling link created at the plain probe name"):
			return
		assert_ne(_reserve_probe_name("reserve-probe"), plain_name,
				"a dangling link is skipped instead of reserved as free")
		assert_true(dir.is_link(plain_name), "the link is left exactly where it was")
		dir.remove(plain_name)
	plain_name = _reserve_probe_name("reserve-probe")
	if not assert_true(not plain_name.is_empty(),
			"fixture: a free plain probe name was reserved for the directory"):
		return
	if not assert_true(dir.make_dir(plain_name) == OK,
			"fixture: directory created at the plain probe name"):
		return
	assert_ne(_reserve_probe_name("reserve-probe"), plain_name,
			"a directory is skipped instead of reserved as free")
	assert_true(DirAccess.dir_exists_absolute("user://" + plain_name),
			"the directory is left exactly where it was")
	dir.remove(plain_name)
	var backup_name := _reserve_probe_backup_name("reserve-probe")
	if not assert_true(not backup_name.is_empty(),
			"fixture: a free backup probe name was reserved"):
		return
	if OS.get_name() != "Windows":
		if not assert_true(_create_link("user://" + backup_name,
				"user://absent-reservation-target"),
				"fixture: dangling link created at the backup probe name"):
			return
		assert_ne(_reserve_probe_backup_name("reserve-probe"), backup_name,
				"backup-name reservation skips a dangling link too")
		dir.remove(backup_name)
	backup_name = _reserve_probe_backup_name("reserve-probe")
	if not assert_true(not backup_name.is_empty(),
			"fixture: a free backup probe name was reserved for the directory"):
		return
	if not assert_true(dir.make_dir(backup_name) == OK,
			"fixture: directory created at the backup probe name"):
		return
	assert_ne(_reserve_probe_backup_name("reserve-probe"), backup_name,
			"backup-name reservation skips a directory too")
	dir.remove(backup_name)
	# A directory sitting at the fixture name refuses the link: ln -s would
	# drop it inside the directory and leave it there (PR #607 review).
	var blocked_name := _reserve_probe_name("reserve-blocked")
	if not assert_true(not blocked_name.is_empty(),
			"fixture: a free blocked probe name was reserved"):
		return
	if not assert_true(dir.make_dir(blocked_name) == OK,
			"fixture: directory created at the blocked probe name"):
		return
	assert_false(_create_link("user://" + blocked_name, "user://absent-reservation-target"),
			"a link is refused when the destination holds a directory")
	var blocked_dir := DirAccess.open("user://" + blocked_name)
	if assert_true(blocked_dir != null, "fixture: the blocked directory is openable"):
		var entries := 0
		blocked_dir.list_dir_begin()
		var entry := blocked_dir.get_next()
		while entry != "":
			entries += 1
			entry = blocked_dir.get_next()
		blocked_dir.list_dir_end()
		assert_eq(entries, 0, "no link was dropped inside the directory")
	dir.remove(blocked_name)


## A move never renames onto an occupied destination: a file, a directory, or
## a link — a dangling link included, which the exists() helpers miss — keeps
## its place and the moving file stays where it was, in the quarantine probe,
## the stash probe, and the rollback helper alike (PR #607 review).
func _moves_refuse_occupied_destinations() -> void:
	print("")
	print("--- moves refuse occupied destinations (PR #607 review) ---")
	var dir := DirAccess.open("user://")
	if not assert_true(dir != null, "fixture: user:// directory openable"):
		return
	_clear_probe_fixtures()
	var occupied_name := _reserve_probe_backup_name("occupied-dest")
	if not assert_true(not occupied_name.is_empty(),
			"fixture: a free occupied-destination probe name was reserved"):
		return
	var root_copy_text := "root backup facing an occupied destination"
	write_user_text("user://%s" % occupied_name, root_copy_text)
	_note_probe_fixture("user://%s" % occupied_name)
	var links_supported := OS.get_name() != "Windows"

	# Quarantine: a dangling link at the destination inside the isolation
	# directory must refuse the move without touching link or root file.
	if links_supported:
		if not assert_true(dir.make_dir(ISOLATION_DIR_NAME) == OK,
				"fixture: isolation directory created for the link probe"):
			_delete_probe_backup_if_mine(occupied_name, root_copy_text)
			return
		if not assert_true(_create_link(
				"user://%s/%s" % [ISOLATION_DIR_NAME, occupied_name],
				"user://absent-isolation-link-target"),
				"fixture: dangling link created at the quarantine destination"):
			dir.remove(ISOLATION_DIR_NAME)
			_delete_probe_backup_if_mine(occupied_name, root_copy_text)
			return
		assert_false(_isolate_foreign_backups(),
				"isolation refuses a destination occupied by a dangling link")
		assert_eq(read_user_text("user://%s" % occupied_name), root_copy_text,
				"the root backup survives the refused isolation")
		var iso := DirAccess.open("user://" + ISOLATION_DIR_NAME)
		if assert_true(iso != null, "fixture: isolation directory still openable"):
			assert_true(iso.is_link(occupied_name),
					"the dangling quarantine link is left in place, not renamed over")
			iso.remove(occupied_name)
		if not assert_true(_isolate_foreign_backups(),
				"isolation completes once the destination is free"):
			dir.remove(ISOLATION_DIR_NAME)
			_delete_probe_backup_if_mine(occupied_name, root_copy_text)
			return
		assert_true(_restore_isolated_backups(), "the isolation return completed")

	# Stash: a directory (every platform) or a dangling link (Unix) standing
	# at the destination inside the stash must refuse the whole stash.
	var probe_stash := _reserve_probe_dir(PROBE_STASH_DIR_NAME)
	if not assert_true(not probe_stash.is_empty(),
			"fixture: a fresh probe stash name was reserved"):
		_delete_probe_backup_if_mine(occupied_name, root_copy_text)
		return
	if not assert_true(dir.make_dir(probe_stash) == OK,
			"fixture: probe stash directory created"):
		_delete_probe_backup_if_mine(occupied_name, root_copy_text)
		return
	_probe_dirs[probe_stash] = true
	var stash_dir := DirAccess.open("user://" + probe_stash)
	if not assert_true(stash_dir != null, "fixture: probe stash directory openable"):
		_clear_probe_fixtures()
		_delete_probe_backup_if_mine(occupied_name, root_copy_text)
		return
	if not assert_true(stash_dir.make_dir(occupied_name) == OK,
			"fixture: directory created at the stash destination"):
		_clear_probe_fixtures()
		_delete_probe_backup_if_mine(occupied_name, root_copy_text)
		return
	assert_false(_stash_preexisting_backups(probe_stash, [occupied_name]),
			"stashing refuses a destination occupied by a directory")
	assert_eq(read_user_text("user://%s" % occupied_name), root_copy_text,
			"the root backup survives the refused stash")
	assert_true(DirAccess.dir_exists_absolute(
			"user://%s/%s" % [probe_stash, occupied_name]),
			"the destination directory is left exactly where it was")
	stash_dir.remove(occupied_name)
	if links_supported:
		if not assert_true(_create_link(
				"user://%s/%s" % [probe_stash, occupied_name],
				"user://absent-stash-link-target"),
				"fixture: dangling link created at the stash destination"):
			_clear_probe_fixtures()
			_delete_probe_backup_if_mine(occupied_name, root_copy_text)
			return
		assert_false(_stash_preexisting_backups(probe_stash, [occupied_name]),
				"stashing refuses a destination occupied by a dangling link")
		assert_eq(read_user_text("user://%s" % occupied_name), root_copy_text,
				"the root backup survives the refused linked-destination stash")
		stash_dir.remove(occupied_name)

	# Rollback: the moved file keeps its stash copy while anything occupies
	# the root destination, and returns only once the name is free.
	_delete_probe_backup_if_mine(occupied_name, root_copy_text)
	var rolled_text := "rolled-back bytes held in the stash"
	write_user_text("user://%s/%s" % [probe_stash, occupied_name], rolled_text)
	_note_probe_fixture("user://%s/%s" % [probe_stash, occupied_name])
	if links_supported:
		if not assert_true(_create_link("user://" + occupied_name,
				"user://absent-rollback-link-target"),
				"fixture: dangling link created at the rollback destination"):
			_clear_probe_fixtures()
			return
		_unstash_moved_backups([occupied_name], probe_stash)
		assert_true(dir.is_link(occupied_name),
				"rollback leaves a dangling root link untouched")
		assert_eq(read_user_text("user://%s/%s" % [probe_stash, occupied_name]), rolled_text,
				"the rolled-back file stays in the stash behind the link")
		dir.remove(occupied_name)
	if not assert_true(dir.make_dir(occupied_name) == OK,
			"fixture: directory created at the rollback destination"):
		_clear_probe_fixtures()
		return
	_unstash_moved_backups([occupied_name], probe_stash)
	assert_true(DirAccess.dir_exists_absolute("user://" + occupied_name),
			"rollback leaves a root directory untouched")
	assert_eq(read_user_text("user://%s/%s" % [probe_stash, occupied_name]), rolled_text,
			"the rolled-back file stays in the stash behind the directory")
	dir.remove(occupied_name)
	write_user_text("user://%s" % occupied_name, "a file at the rollback destination")
	_note_probe_fixture("user://%s" % occupied_name)
	_unstash_moved_backups([occupied_name], probe_stash)
	assert_eq(read_user_text("user://%s" % occupied_name), "a file at the rollback destination",
			"rollback never overwrites a root file")
	assert_eq(read_user_text("user://%s/%s" % [probe_stash, occupied_name]), rolled_text,
			"the rolled-back file stays in the stash behind the file")
	_delete_probe_backup_if_mine(occupied_name, "a file at the rollback destination")
	_unstash_moved_backups([occupied_name], probe_stash)
	assert_eq(read_user_text("user://%s" % occupied_name), rolled_text,
			"rollback completes once the destination is free")
	_probe_fixtures.erase("user://%s/%s" % [probe_stash, occupied_name])
	_note_probe_fixture("user://" + occupied_name)
	_clear_probe_fixtures()


## A link is never suite property (PR #607 review): it resolves to its
## target, so a byte-identical target would let the cleanup unlink a
## developer's link and let isolation trust it past quarantine. Ownership is
## refused for a link before its bytes are even compared.
func _ownership_never_claims_a_link() -> void:
	print("")
	print("--- ownership never claims a link (PR #607 review) ---")
	_delete_suite_backups()
	var dir := DirAccess.open("user://")
	if not assert_true(dir != null, "fixture: user:// directory openable"):
		return
	var probe_name := _reserve_probe_backup_name("link-ownership")
	var target_name := _reserve_probe_backup_name("link-target")
	if not assert_true(not probe_name.is_empty() and not target_name.is_empty(),
			"fixture: free link-ownership probe names were reserved"):
		return
	var probe_text := "suite created this backup"
	write_user_text("user://%s" % probe_name, probe_text)
	_note_created_backup_with_expected(probe_name, probe_text.to_utf8_buffer())
	write_user_text("user://%s" % target_name, probe_text)
	_note_probe_fixture("user://%s" % target_name)
	# The developer swaps the suite's backup for a link to a byte-identical
	# copy: the bytes match, but the path is a link.
	if OS.get_name() != "Windows":
		dir.remove(probe_name)
		if not assert_true(_create_link("user://%s" % probe_name, "user://%s" % target_name),
				"fixture: the recorded backup replaced by a link to an identical copy"):
			_delete_probe_backup_if_mine(target_name, probe_text)
			return
		_delete_suite_backups()
		var root := DirAccess.open("user://")
		assert_true(root != null and root.is_link(probe_name),
				"a link is never deleted as suite-owned")
		assert_eq(read_user_text("user://%s" % target_name), probe_text,
				"the link's target keeps its bytes")
		if not assert_true(_isolate_foreign_backups(),
				"the link is quarantined, not trusted as suite-owned"):
			_delete_probe_backup_if_mine(target_name, probe_text)
			return
		assert_false(FileAccess.file_exists("user://%s" % probe_name),
				"the link is out of production pruning's view")
		assert_true(_restore_isolated_backups(), "the quarantine return completed")
		root = DirAccess.open("user://")
		if root != null and root.is_link(probe_name):
			root.remove(probe_name)
	_delete_probe_backup_if_mine(target_name, probe_text)
	_delete_probe_backup_if_mine(probe_name, probe_text)


## A byte-identical copy is not the suite's file (PR #607 review): content
## alone cannot tell the original from a developer's copy of the same bytes,
## so ownership also rides on the stamp the suite put on the file it
## created. A replacement under a recorded name is neither deleted nor
## trusted past the quarantine.
func _byte_identical_replacement_is_never_claimed() -> void:
	print("")
	print("--- a byte-identical replacement is never claimed (PR #607 review) ---")
	_delete_suite_backups()
	var dir := DirAccess.open("user://")
	if not assert_true(dir != null, "fixture: user:// directory openable"):
		return
	var probe_name := _reserve_probe_backup_name("identical-replacement")
	if not assert_true(not probe_name.is_empty(),
			"fixture: a free replacement probe name was reserved"):
		return
	var probe_text := "suite created this backup"
	write_user_text("user://%s" % probe_name, probe_text)
	_note_created_backup_with_expected(probe_name, probe_text.to_utf8_buffer())
	# The developer swaps the suite's backup for a separate copy of the same
	# bytes: the content still matches, the file is not the suite's.
	dir.remove(probe_name)
	write_user_text("user://%s" % probe_name, probe_text)
	_delete_suite_backups()
	# The replacement is the probe's own fixture: record it so its cleanup can
	# remove the file the probe leaves behind, without ever trusting it as the
	# backup the suite created.
	_note_probe_fixture("user://%s" % probe_name)
	assert_true(FileAccess.file_exists("user://%s" % probe_name),
			"a byte-identical replacement is not deleted as suite-owned")
	assert_eq(read_user_text("user://%s" % probe_name), probe_text,
			"the replacement keeps its bytes")
	if not assert_true(_isolate_foreign_backups(),
			"the replacement is quarantined, not trusted as suite-owned"):
		_delete_probe_backup_if_mine(probe_name, probe_text)
		return
	assert_false(FileAccess.file_exists("user://%s" % probe_name),
			"the replacement is out of production pruning's view")
	assert_true(_restore_isolated_backups(), "the quarantine return completed")
	_delete_probe_backup_if_mine(probe_name, probe_text)


## The claim lands before the frame yield (PR #607 review): the orientation
## handler creates the backup synchronously, so the suite stamps the file the
## action reported before awaiting a frame. A byte-identical swap inside the
## old gap can no longer receive the stamp: the claim sits on the original,
## and the cleanup sweep leaves the replacement alone.
func _claim_lands_before_the_frame_yield() -> void:
	print("")
	print("--- the claim lands before the frame yield (PR #607 review) ---")
	_reset_session("bottom")
	game_state.save_game(_previous_colony_save())
	if not assert_true(FileAccess.file_exists(SAVE_PATH), "fixture: save on disk"):
		return
	if not assert_true(_isolate_foreign_backups(),
			"foreign backups are quarantined before the backup-creating action"):
		return
	var expected_backup_bytes: Variant = _read_file_bytes(SAVE_PATH)
	_select_dock_option(DOCK_OPTION_RIGHT)
	var claimed_name := _note_backups_reported_by_events(
			"Backup saved before the change: ", expected_backup_bytes)
	if not assert_false(claimed_name.is_empty(),
			"the action's backup is claimed"):
		return
	assert_true(_still_owns_backup(claimed_name),
			"the claim is verified before any frame yield")
	await process_frame
	var dir := DirAccess.open("user://")
	if not assert_true(dir != null, "fixture: user:// directory openable"):
		return
	# The swap happens after the claim: the stamp stays with the original
	# file, so the byte-identical replacement is foreign to the sweep.
	var swap_text := String(expected_backup_bytes.get_string_from_utf8())
	dir.remove(claimed_name)
	write_user_text("user://%s" % claimed_name, swap_text)
	assert_false(_still_owns_backup(claimed_name),
			"a byte-identical swap after the claim is not suite-owned")
	_delete_suite_backups()
	assert_eq(read_user_text("user://%s" % claimed_name), swap_text,
			"the swap survives the cleanup sweep")
	_note_probe_fixture("user://%s" % claimed_name)
	_delete_probe_backup_if_mine(claimed_name, swap_text)
	assert_true(_restore_isolated_backups(),
			"the probe's quarantine return completed")


## The probe's scratch stash is not a hiding place for a developer's backup
## (PR #607 review): startup recovery scans the suite's own stash, never a
## probe directory, so a backup moved in there would stay invisible to the
## game. The probe therefore stashes its own fixture and nothing else.
func _probe_stash_moves_only_its_own_fixture() -> void:
	print("")
	print("--- the probe stash moves only its own fixture (PR #607 review) ---")
	_delete_suite_backups()
	var dir := DirAccess.open("user://")
	if not assert_true(dir != null, "fixture: user:// directory openable"):
		return
	var probe_stash := _reserve_probe_dir(PROBE_STASH_DIR_NAME)
	var fixture_name := _reserve_probe_backup_name("probe-stash-fixture")
	var foreign_name := _reserve_probe_backup_name("probe-stash-foreign")
	if not assert_true(not probe_stash.is_empty() and not fixture_name.is_empty() \
			and not foreign_name.is_empty(),
			"fixture: a fresh probe stash and names were reserved"):
		return
	if not assert_true(dir.make_dir(probe_stash) == OK,
			"fixture: probe stash directory created"):
		return
	_probe_dirs[probe_stash] = true
	var foreign_text := "a developer backup imported mid-run"
	var fixture_text := "the probe's own fixture"
	write_user_text("user://%s" % foreign_name, foreign_text)
	_note_probe_fixture("user://%s" % foreign_name)
	write_user_text("user://%s" % fixture_name, fixture_text)
	_note_probe_fixture("user://%s" % fixture_name)
	assert_true(_stash_preexisting_backups(probe_stash, [fixture_name]),
			"the probe stashes its own fixture")
	assert_false(FileAccess.file_exists("user://%s" % fixture_name),
			"the probe's own fixture sits in the probe stash")
	assert_true(FileAccess.file_exists("user://%s" % foreign_name),
			"a developer's backup stays at the root, never hidden in the probe stash")
	assert_eq(read_user_text("user://%s" % foreign_name), foreign_text,
			"the developer's backup keeps its bytes")
	_unstash_moved_backups([fixture_name], probe_stash)
	_delete_probe_backup_if_mine(foreign_name, foreign_text)
	_clear_probe_fixtures()


## Ownership proof comes only from successful byte reads (PR #607 review): a
## file the ledger could never read is not suite property, so cleanup must
## leave it and isolation must quarantine it like any foreign file — two
## failed reads must never match into permission to unlink a replacement or
## to bypass pruning.
func _unreadable_backups_cannot_be_claimed() -> void:
	print("")
	print("--- unreadable backups cannot be claimed (PR #607 review) ---")
	_delete_suite_backups()
	var probe_name := _reserve_probe_backup_name("unreadable-probe")
	if not assert_true(not probe_name.is_empty(),
			"fixture: a free unreadable probe name was reserved"):
		return
	var probe_path := "user://%s" % probe_name
	var probe_text := "bytes the ledger cannot read"
	write_user_text(probe_path, probe_text)
	if FileAccess.set_unix_permissions(probe_path, PERM_NONE) != OK \
			or _read_file_bytes(probe_path) != null:
		FileAccess.set_unix_permissions(probe_path, PERM_READ_WRITE)
		# Readable again: record the probe's file so its cleanup can remove it.
		_note_probe_fixture(probe_path)
		_delete_probe_backup_if_mine(probe_name, probe_text)
		print("--- unreadable-claim case skipped: this account cannot deny reads ---")
		return
	_note_created_backup(probe_name)
	_delete_suite_backups()
	assert_true(FileAccess.file_exists(probe_path),
			"a file whose bytes were never recorded is not deleted as suite-owned")
	if assert_true(_isolate_foreign_backups(),
			"the unreadable file is quarantined, not trusted as suite-owned"):
		assert_false(FileAccess.file_exists(probe_path),
				"the unreadable file is out of production pruning's view")
		assert_true(_restore_isolated_backups(),
				"the quarantine return brought the unreadable file back")
	FileAccess.set_unix_permissions(probe_path, PERM_READ_WRITE)
	# If the restore above failed, the unreadable copy is still in the
	# isolation directory: it must not leave the suite mode-000.
	FileAccess.set_unix_permissions(
			"user://%s/%s" % [ISOLATION_DIR_NAME, probe_name], PERM_READ_WRITE)
	# Readable again: record the probe's file so its cleanup can remove it.
	_note_probe_fixture(probe_path)
	_delete_probe_backup_if_mine(probe_name, probe_text)


## An existing directory that cannot be opened is not an absent one (PR #607
## review): the stash and quarantine returns report recovery incomplete when
## the path exists but reading it is denied, and only a genuinely missing
## directory counts as a completed no-op.
func _unopenable_suite_directories_fail_recovery() -> void:
	print("")
	print("--- unopenable suite directories fail recovery (PR #607 review) ---")
	var dir := DirAccess.open("user://")
	if not assert_true(dir != null, "fixture: user:// directory openable"):
		return
	_clear_probe_fixtures()
	var probe_stash := _reserve_probe_dir(PROBE_STASH_DIR_NAME)
	var probe_name := _reserve_probe_name(PROBE_FILE_NAME.get_basename())
	if not assert_true(not probe_stash.is_empty() and not probe_name.is_empty(),
			"fixture: fresh probe stash and name reserved"):
		return
	# The no-op claim is only honest on a genuinely absent path: a leftover
	# directory (foreign entries keep it through cleanup) would be relocated
	# instead, so refuse the probe rather than assert through it.
	if not assert_true(DirAccess.open("user://" + probe_stash) == null,
			"fixture: probe stash path is absent before the no-op check"):
		return
	assert_true(_return_stashed_backups(probe_stash),
			"a missing probe stash is a completed no-op")
	if not assert_true(dir.make_dir(probe_stash) == OK,
			"fixture: probe stash directory created"):
		return
	_probe_dirs[probe_stash] = true
	write_user_text("user://%s/%s" % [probe_stash, probe_name], "hidden backup bytes")
	_note_probe_fixture("user://%s/%s" % [probe_stash, probe_name])
	var stash_dir_path := "user://" + probe_stash
	if FileAccess.set_unix_permissions(stash_dir_path, PERM_NONE) != OK \
			or DirAccess.open(stash_dir_path) != null:
		FileAccess.set_unix_permissions(stash_dir_path, PERM_DIR_ACCESS)
		_clear_probe_fixtures()
		print("--- unopenable-directory case skipped: this account cannot deny directory reads ---")
		return
	assert_false(_return_stashed_backups(probe_stash),
			"an existing stash that cannot be opened fails recovery instead of a silent no-op")
	FileAccess.set_unix_permissions(stash_dir_path, PERM_DIR_ACCESS)
	assert_true(_return_stashed_backups(probe_stash),
			"the stash returns completely once it can be opened again")
	# The hidden backup now sits at the root: retire its stash ledger entry and
	# record the root copy so cleanup removes exactly the file now present.
	_probe_fixtures.erase("user://%s/%s" % [probe_stash, probe_name])
	_note_probe_fixture("user://%s" % probe_name)
	assert_eq(read_user_text("user://%s" % probe_name), "hidden backup bytes",
			"the hidden backup reached the root once the stash was readable")
	_clear_probe_fixtures()
	# The quarantine return follows the same rule.
	if not assert_true(dir.make_dir(ISOLATION_DIR_NAME) == OK,
			"fixture: isolation directory created for the unreadable probe"):
		return
	var stranded := _reserve_probe_backup_name("unopenable-quarantine")
	if not assert_true(not stranded.is_empty(),
			"fixture: a free quarantine probe name was reserved"):
		dir.remove(ISOLATION_DIR_NAME)
		return
	var stranded_text := "quarantined but unreachable"
	write_user_text("user://%s/%s" % [ISOLATION_DIR_NAME, stranded], stranded_text)
	var iso_dir_path := "user://" + ISOLATION_DIR_NAME
	if FileAccess.set_unix_permissions(iso_dir_path, PERM_NONE) != OK \
			or DirAccess.open(iso_dir_path) != null:
		FileAccess.set_unix_permissions(iso_dir_path, PERM_DIR_ACCESS)
		assert_true(_return_isolated_backups(), "fixture: the quarantine return cleaned up")
		# The return moved the stranded file to the root: record it there.
		_note_probe_fixture("user://%s" % stranded)
		_delete_probe_backup_if_mine(stranded, stranded_text)
		print("--- unopenable-directory case skipped: this account cannot deny directory reads ---")
		return
	assert_false(_return_isolated_backups(),
			"an existing quarantine directory that cannot be opened fails recovery")
	FileAccess.set_unix_permissions(iso_dir_path, PERM_DIR_ACCESS)
	assert_true(_return_isolated_backups(),
			"the quarantine return completes once the directory can be opened again")
	assert_eq(read_user_text("user://%s" % stranded), stranded_text,
			"the quarantined backup reached the root")
	# The return moved the stranded file to the root: record it there.
	_note_probe_fixture("user://%s" % stranded)
	_delete_probe_backup_if_mine(stranded, stranded_text)


## Quarantine recovery (PR #607 review): a crashed run's isolation leftover
## returns to the root at startup like any other pre-existing backup, and an
## incomplete quarantine return — a name that reappeared at the root, or an
## unexpected entry — fails the caller instead of passing silently.
func _quarantine_recovery_returns_leftovers_and_reports_incomplete() -> void:
	print("")
	print("--- quarantine recovery returns leftovers and reports incomplete (PR #607 review) ---")
	var dir := DirAccess.open("user://")
	if not assert_true(dir != null, "fixture: user:// directory openable"):
		return
	# The leftover returns to the root and the directory is freed.
	if not assert_true(dir.make_dir(ISOLATION_DIR_NAME) == OK,
			"fixture: isolation directory created for the leftover probe"):
		return
	var leftover_name := _reserve_probe_backup_name("quarantine-leftover")
	if not assert_true(not leftover_name.is_empty(),
			"fixture: a free leftover probe name was reserved"):
		return
	var leftover_text := "stranded by a crashed run"
	write_user_text("user://%s/%s" % [ISOLATION_DIR_NAME, leftover_name], leftover_text)
	assert_true(_return_isolated_backups(), "the leftover return completed")
	assert_eq(read_user_text("user://%s" % leftover_name), leftover_text,
		"the crashed run's leftover is back at the root")
	assert_true(DirAccess.open("user://%s" % ISOLATION_DIR_NAME) == null,
		"the emptied isolation directory is removed")
	# A name that reappeared at the root keeps its file: the isolated copy
	# stays, and the return reports itself incomplete.
	if not assert_true(dir.make_dir(ISOLATION_DIR_NAME) == OK,
			"fixture: isolation directory recreated for the collision probe"):
		return
	write_user_text("user://%s/%s" % [ISOLATION_DIR_NAME, leftover_name], leftover_text)
	write_user_text("user://%s" % leftover_name, "a different root file")
	_note_probe_fixture("user://%s" % leftover_name)
	assert_false(_return_isolated_backups(),
		"a reappeared root name makes the quarantine return incomplete")
	assert_eq(read_user_text("user://%s" % leftover_name), "a different root file",
		"the reappeared root file is not overwritten")
	assert_eq(read_user_text("user://%s/%s" % [ISOLATION_DIR_NAME, leftover_name]), leftover_text,
		"the isolated copy stays in the directory")
	# An unexpected (non-backup) entry is left in place and reported.
	write_user_text("user://%s/not-a-backup.txt" % ISOLATION_DIR_NAME, "unrelated file")
	assert_false(_return_isolated_backups(),
		"an unexpected quarantine entry makes the return incomplete")
	assert_eq(read_user_text("user://%s/not-a-backup.txt" % ISOLATION_DIR_NAME), "unrelated file",
			"the unexpected entry is left exactly where it was")
	assert_false(_restore_isolated_backups(),
			"the teardown restore also refuses an unexpected entry")
	assert_eq(read_user_text("user://%s/not-a-backup.txt" % ISOLATION_DIR_NAME), "unrelated file",
			"the teardown restore also leaves the unexpected entry in place")
	# The teardown restore reports completeness the same way: with the
	# unexpected entry gone but the root name still occupied, it stays
	# incomplete; once the reappeared file is cleared, the isolated copy
	# returns and the directory is freed.
	var iso := DirAccess.open("user://" + ISOLATION_DIR_NAME)
	if iso != null:
		iso.remove("not-a-backup.txt")
	assert_false(_restore_isolated_backups(),
		"the teardown restore stays incomplete while the root name is occupied")
	_delete_probe_backup_if_mine(leftover_name, "a different root file")
	assert_true(_restore_isolated_backups(),
		"the teardown restore completes once the root name is free")
	assert_eq(read_user_text("user://%s" % leftover_name), leftover_text,
		"the isolated leftover is back at the root")
	assert_true(DirAccess.open("user://%s" % ISOLATION_DIR_NAME) == null,
		"the isolation directory is freed")
	# The restore moved the isolated leftover to the root: record it there.
	_note_probe_fixture("user://%s" % leftover_name)
	_delete_probe_backup_if_mine(leftover_name, leftover_text)


## A backup-prefixed directory at the root is the one foreign entry neither
## the stash nor quarantine can hide: list_backups() counts it and pruning
## removes oldest entries beyond MAX_BACKUPS, so setup refuses such a root
## and isolation must refuse it too (PR #607 review).
func _backup_prefixed_directories_are_refused() -> void:
	print("")
	print("--- backup-prefixed root directories are refused (PR #607 review) ---")
	var dir := DirAccess.open("user://")
	if not assert_true(dir != null, "fixture: user:// directory openable"):
		return
	var blocked_name := _reserve_probe_backup_name("blocked-dir")
	if not assert_true(not blocked_name.is_empty(),
			"fixture: a free blocked-directory probe name was reserved"):
		return
	if not assert_true(dir.make_dir(blocked_name) == OK,
			"fixture: backup-prefixed directory created at the root"):
		return
	assert_true(_foreign_backup_directories().has(blocked_name),
			"a backup-prefixed root directory is reported as unhideable")
	assert_true(game_state.list_backups().has("user://%s" % blocked_name),
			"production list_backups() sees the directory: pruning can reach it")
	assert_false(_isolate_foreign_backups(),
			"isolation refuses a root the stash cannot fully hide")
	assert_false(DirAccess.dir_exists_absolute("user://" + ISOLATION_DIR_NAME),
			"the refused isolation leaves no directory behind")
	assert_true(dir.remove(blocked_name) == OK, "fixture: the probe directory is removed")
	assert_true(_isolate_foreign_backups(),
			"isolation succeeds once the root holds no blocked directory")
	assert_true(_restore_isolated_backups(), "the isolation return completed")


## Remove only the probe fixtures this run recorded, each verified to still
## hold the exact bytes and claim stamp the suite recorded, and free the probe
## stash directories the suite created once their tracked files are gone.
## Entries the suite did not create stay exactly where they are, and a directory
## that still holds them is left in place rather than emptied underneath a
## foreign file (PR #607 review). Touches only probe-owned paths — never player
## data or the real stash.
func _clear_probe_fixtures() -> void:
	var dir := DirAccess.open("user://")
	if dir == null:
		return
	for path in _probe_fixtures.keys():
		var held: Variant = _probe_fixtures.get(path)
		_probe_fixtures.erase(path)
		if _path_is_link(path):
			# A link resolves to its target, so its bytes are not the probe's (PR #607 review).
			print("probe note: %s is a link; leaving it in place" % path)
			continue
		if typeof(held) != TYPE_DICTIONARY:
			print("probe note: %s holds no verifiable claim; leaving it in place" % path)
			continue
		var held_bytes: Variant = held.get("bytes")
		var held_claim: Variant = held.get("claim")
		var present: Variant = _read_file_bytes(path)
		if typeof(present) == TYPE_BOOL:
			# Gone: the return moved or dropped it; nothing to remove or warn about.
			continue
		if typeof(present) != TYPE_PACKED_BYTE_ARRAY or present != held_bytes:
			print("probe note: %s no longer holds the fixture bytes; leaving it in place" % path)
			continue
		if FileAccess.get_extended_attribute_string(path, CLAIM_ATTRIBUTE) != held_claim:
			# A byte-identical replacement carries no stamp: it is not the
			# fixture, so it stays (PR #607 review).
			print("probe note: %s no longer carries the fixture's claim stamp; leaving it in place" % path)
			continue
		DirAccess.remove_absolute(ProjectSettings.globalize_path(path))
	for dir_name in _probe_dirs.keys():
		_probe_dirs.erase(dir_name)
		if not DirAccess.dir_exists_absolute("user://" + dir_name):
			continue
		if dir.is_link(dir_name):
			# A link stands in for someone else's directory: unlink it, never
			# enumerate and remove through it (PR #607 review).
			dir.remove(dir_name)
			continue
		if dir.remove(dir_name) != OK:
			print("probe note: %s holds entries the suite did not create; leaving the directory in place" % dir_name)


## A root name is free only when it is neither a link, a directory, nor a
## file: a dangling link passes file_exists, yet a probe write would follow
## it and cleanup could then unlink the developer's link (PR #607 review).
func _root_name_is_free(root: DirAccess, entry_name: String) -> bool:
	return not root.is_link(entry_name) \
			and not DirAccess.dir_exists_absolute("user://" + entry_name) \
			and not FileAccess.file_exists("user://" + entry_name)


## Reserve a backup-prefixed name that occupies nothing at the root — no
## file, directory, or link — and sits in none of the suite's ledgers, so a
## probe never truncates, follows, or deletes what a developer placed under
## a fixed name during the run (PR #607 review).
## Returns "" when no free name could be reserved.
func _reserve_probe_backup_name(stem: String) -> String:
	var root := DirAccess.open("user://")
	if root == null:
		return ""
	for attempt in range(64):
		var candidate := "%s%s.save" % [BACKUP_PREFIX, stem]
		if attempt > 0:
			candidate = "%s%s-%d.save" % [BACKUP_PREFIX, stem, attempt + 1]
		if _root_name_is_free(root, candidate) \
				and not _suite_created_backups.has(candidate):
			return candidate
	return ""


## Probe fixtures this run created, mapped from full user:// path to the exact
## bytes the file held at creation and the claim stamp it carries. Cleanup
## deletes a fixture only while the file still present matches both; a
## byte-identical replacement carries no stamp, and entries the suite did not
## create are never touched (PR #607 review).
var _probe_fixtures := {}
## Probe stash directories this run created, by bare name. Cleanup frees each
## once it is empty; one still holding entries the suite did not create stays
## in place (PR #607 review).
var _probe_dirs := {}


## Reserve a fresh root name that occupies nothing at the root — no file,
## directory, or link — and sits in none of the backup or probe ledgers, so
## a probe never truncates or follows a file a developer placed under a
## fixed name. The name carries no BACKUP_PREFIX, so a stranded probe is
## never adopted as player data. Returns "" when no free name could be reserved.
func _reserve_probe_name(stem: String) -> String:
	var root := DirAccess.open("user://")
	if root == null:
		return ""
	for attempt in range(64):
		var candidate := "%s.save" % stem
		if attempt > 0:
			candidate = "%s-%d.save" % [stem, attempt + 1]
		if _root_name_is_free(root, candidate) \
				and not _suite_created_backups.has(candidate) \
				and not _probe_fixtures.has("user://%s" % candidate):
			return candidate
	return ""


## Reserve a fresh probe stash directory name that is free by the same rule
## as file names, so make_dir never collides with a crashed run's leftover or
## a developer entry. Returns "" when none is free.
func _reserve_probe_dir(stem: String) -> String:
	var root := DirAccess.open("user://")
	if root == null:
		return ""
	for attempt in range(64):
		var candidate := stem
		if attempt > 0:
			candidate = "%s-%d" % [stem, attempt + 1]
		if _root_name_is_free(root, candidate):
			return candidate
	return ""


## Record a probe fixture the suite just wrote at its full path: the exact
## bytes it holds and the claim stamp now on the file. Only a successful read
## of a real file records ownership, so cleanup can never delete a link or a
## file whose bytes it could not verify; the stamp is the identity proof
## content cannot give, so a byte-identical replacement is never deleted
## (PR #607 review).
func _note_probe_fixture(path: String) -> void:
	if _path_is_link(path):
		print("OWNERSHIP NOTE: %s is a link; the suite cannot claim it" % path)
		return
	var bytes: Variant = _read_file_bytes(path)
	if typeof(bytes) != TYPE_PACKED_BYTE_ARRAY:
		print("OWNERSHIP NOTE: %s could not be read; the suite cannot claim it" % path)
		return
	var claim := _stamp_claim(path)
	if claim.is_empty():
		print("OWNERSHIP NOTE: %s could not carry the claim stamp; the suite cannot claim it" % path)
		return
	_probe_fixtures[path] = {"bytes": bytes, "claim": claim}


## Delete a probe backup only when the file still present is the one the suite
## recorded and stamped: the ledger's bytes, the claim stamp, and the caller's
## expected text must all match. A byte-identical replacement carries neither
## the recorded bytes nor the stamp, so it is never deleted; a link is never
## deleted either — it resolves to its target, so the bytes may match while
## the path is someone else's (PR #607 review).
func _delete_probe_backup_if_mine(name: String, expected_text: String) -> void:
	var path := "user://%s" % name
	var held: Variant = _probe_fixtures.get(path)
	if typeof(held) != TYPE_DICTIONARY:
		held = _suite_created_backups.get(name)
	if typeof(held) != TYPE_DICTIONARY:
		print("probe note: %s has no recorded ownership; leaving it in place" % name)
		return
	if _path_is_link(path):
		print("probe note: %s is a link; leaving it in place" % path)
		return
	var held_bytes: Variant = held.get("bytes")
	var held_claim: Variant = held.get("claim")
	if typeof(held_bytes) != TYPE_PACKED_BYTE_ARRAY or _read_file_bytes(path) != held_bytes:
		print("probe note: %s no longer holds the probe bytes; leaving it in place" % name)
		return
	if FileAccess.get_extended_attribute_string(path, CLAIM_ATTRIBUTE) != held_claim:
		print("probe note: %s no longer carries the probe's claim stamp; leaving it in place" % name)
		return
	if read_user_text(path) != expected_text:
		print("probe note: %s no longer holds the probe text; leaving it in place" % name)
		return
	var dir := DirAccess.open("user://")
	if dir != null and dir.remove(name) == OK:
		# Ownership retires with the file: the name is free again.
		_probe_fixtures.erase(path)
		_suite_created_backups.erase(name)


## Put the session in a known startup state: the given dock anchor applied,
## no colony in memory, and no save or suite backups on disk (the developer's
## own backups stay hidden in the stash directory).
func _reset_session(anchor: String) -> void:
	main.settings["dock_anchor"] = anchor
	main.sync_dock_option(anchor)
	main.apply_dock_position()
	main.state = {}
	main.game_active = false
	main._reset_gate_blocked = false
	game_state.clear_game()
	_autoload_game_state().clear_game()
	_delete_suite_backups()


## Mimic the player changing the dropdown: the OptionButton selection must
## move too, because save_settings() re-derives dock_anchor from
## dock_side_option.selected (main.gd), and the handler arrives via the
## item_selected signal exactly as wire_controls connected it.
func _select_dock_option(index: int) -> void:
	main.dock_side_option.select(index)
	main.dock_side_option.item_selected.emit(index)


## Bare names of backups this suite created, mapped to the exact bytes the
## file held at creation and the claim stamp it carries. Cleanup deletes and
## retires a name only when the file still present is the one the suite
## stamped; a replacement under a recorded name is foreign — left alone by
## cleanup and quarantined by isolation, never trusted (PR #607 review).
var _suite_created_backups := {}
## Counter that keeps every stamp of this run distinct, so a file can never
## be claimed by another file's stamp.
var _claim_counter := 0


## Stamp the file with a token only this run knows. An empty result means
## the platform cannot store the stamp (no extended attributes on this
## filesystem), and the suite must then treat the file as foreign rather
## than delete a file it cannot identify (PR #607 review).
func _stamp_claim(path: String) -> String:
	_claim_counter += 1
	var token := "%s:%d:%d" % [path.get_file(), OS.get_process_id(), _claim_counter]
	if FileAccess.set_extended_attribute_string(path, CLAIM_ATTRIBUTE, token) != OK:
		print("OWNERSHIP NOTE: %s cannot carry the suite's claim stamp; the suite cannot claim it" % path)
		return ""
	return token


## True when this user directory can carry the claim stamp. Without it the
## suite cannot tell its own backup from a byte-identical copy, so it must
## not touch any backup at all (PR #607 review).
func _claim_stamp_supported() -> bool:
	var probe_name := _reserve_probe_name("claim-stamp-probe")
	if probe_name.is_empty():
		return false
	var path := "user://%s" % probe_name
	write_user_text(path, "probe")
	var stamped := not _stamp_claim(path).is_empty()
	DirAccess.remove_absolute(ProjectSettings.globalize_path(path))
	return stamped


## Record the backup as the suite's own: its bytes and the stamp it now
## carries. A file that cannot take the stamp is never recorded, so no
## cleanup can later act on a file the suite cannot identify.
func _claim_backup(bare_name: String, bytes: PackedByteArray) -> void:
	var token := _stamp_claim("user://%s" % bare_name)
	if token.is_empty():
		return
	_suite_created_backups[bare_name] = {"bytes": bytes, "claim": token}


func _note_created_backup(name_or_path: String) -> void:
	var bare_name := name_or_path.trim_prefix("user://")
	if bare_name.is_empty():
		return
	if _path_is_link("user://%s" % bare_name):
		# A link resolves to its target, so its bytes are not the suite's (PR #607 review).
		print("OWNERSHIP NOTE: %s is a link; the suite cannot claim it" % bare_name)
		return
	var created_bytes: Variant = _read_file_bytes("user://%s" % bare_name)
	if typeof(created_bytes) != TYPE_PACKED_BYTE_ARRAY:
		# Ownership must be proven by bytes: a failed read records nothing, so
		# two unreadable files can never "match" into claimed ownership
		# (PR #607 review).
		print("OWNERSHIP NOTE: %s could not be read; the suite cannot claim it" % bare_name)
		return
	_claim_backup(bare_name, created_bytes)


## Record a created backup holding the exact bytes its creation was supposed
## to produce (what the suite wrote, or the save backup_save() copied), only
## while the file present reads byte-identical to them. A production action
## followed by a frame yield must never record whatever bytes a later read
## happens to find: a replacement inside that gap is foreign and stays
## unclaimed (PR #607 review).
func _note_created_backup_with_expected(name_or_path: String, expected_bytes: Variant) -> void:
	var bare_name := name_or_path.trim_prefix("user://")
	if bare_name.is_empty():
		return
	if _path_is_link("user://%s" % bare_name):
		# A link resolves to its target, so its bytes are not the suite's (PR #607 review).
		print("OWNERSHIP NOTE: %s is a link; the suite cannot claim it" % bare_name)
		return
	if typeof(expected_bytes) != TYPE_PACKED_BYTE_ARRAY \
			or _read_file_bytes("user://%s" % bare_name) != expected_bytes:
		print("OWNERSHIP NOTE: %s does not hold the bytes the suite created; it cannot claim it" % bare_name)
		return
	_claim_backup(bare_name, expected_bytes)


## True only when the ledger holds a claim for the name, the path is not a
## link, the file still present reads byte-identical to the recorded bytes,
## and it still carries the stamp the suite put on it: only such a file is
## the suite's own, so only it may be deleted or trusted past the
## quarantine. Content alone cannot tell a byte-identical copy from the
## original, and a link resolves to its target, so neither may let the suite
## claim a developer's file (PR #607 review). The stamp is still copyable
## metadata; what makes the check safe is that the run writes only inside
## its isolated user data directory, so a passing claim can never reach a
## developer's file (PR #607 review).
func _still_owns_backup(backup_name: String) -> bool:
	var entry: Variant = _suite_created_backups.get(backup_name)
	if typeof(entry) != TYPE_DICTIONARY:
		return false
	var held: Variant = entry.get("bytes")
	var claim: Variant = entry.get("claim")
	if typeof(held) != TYPE_PACKED_BYTE_ARRAY or typeof(claim) != TYPE_STRING:
		return false
	var path := "user://%s" % backup_name
	if _path_is_link(path):
		return false
	if _read_file_bytes(path) != held:
		return false
	return FileAccess.get_extended_attribute_string(path, CLAIM_ATTRIBUTE) == claim


## Records the exact backup file a production action reported in its event
## log ("Backup saved before ...: <name>"), holding the save bytes the action
## copied rather than a later read: backup_save() is a byte copy of SAVE_PATH
## made inside the synchronous handler, so the suite knows the created
## content before it yields. Call sites claim before any frame yield, so a
## swap inside the gap can never receive the suite's stamp (PR #607 review).
## Returns the reported bare name ("" when no event reported a backup); the
## claim itself may still be refused by _note_created_backup_with_expected.
func _note_backups_reported_by_events(prefix: String, expected_bytes: Variant) -> String:
	var events: Array = main.state.get("events", [])
	for entry in events:
		if not (entry is Dictionary):
			continue
		var text := String(entry.get("text", ""))
		if not text.begins_with(prefix):
			continue
		var file_name := text.substr(prefix.length()).strip_edges()
		if not file_name.is_empty():
			_note_created_backup_with_expected(file_name, expected_bytes)
			return file_name
	return ""


## Delete only the backups this suite recorded as its own, and only while
## the file still present is the one the suite stamped: a replacement under
## a recorded name is not ours to delete. Ownership retires with the file —
## a name the suite removed (or that no longer holds a file) is free again,
## so a backup a developer later drops at that name is never claimed
## (PR #607 review).
func _delete_suite_backups() -> void:
	var dir := DirAccess.open("user://")
	if dir == null:
		return
	for backup_name in _backup_file_names(dir):
		if not _suite_created_backups.has(backup_name):
			continue
		var mine := _still_owns_backup(backup_name)
		_suite_created_backups.erase(backup_name)
		if not mine:
			print("CLEANUP NOTE: %s is no longer the file the suite created; leaving it in place" % backup_name)
			continue
		dir.remove(backup_name)
	for stale_name in _suite_created_backups.keys():
		if not FileAccess.file_exists("user://%s" % stale_name):
			_suite_created_backups.erase(stale_name)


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


## Bare names of backup-prefixed entries at the root that are directories:
## list_backups() counts them and pruning can remove them, but the stash and
## quarantine move files only, so nothing can hide them from production
## pruning (PR #607 review).
func _foreign_backup_directories() -> Array[String]:
	var names: Array[String] = []
	var dir := DirAccess.open("user://")
	if dir == null:
		return names
	dir.list_dir_begin()
	var entry := dir.get_next()
	while entry != "":
		if entry.begins_with(BACKUP_PREFIX) and dir.current_is_dir():
			names.append(entry)
		entry = dir.get_next()
	dir.list_dir_end()
	return names


## True when the path itself is a symbolic link: a link resolves to its
## target, so a byte comparison through it would claim a file the suite never
## created, and cleanup could then unlink someone else's link (PR #607
## review).
func _path_is_link(path: String) -> bool:
	var dir := DirAccess.open(path.get_base_dir())
	return dir != null and dir.is_link(path.get_file())


## Create a symbolic link at link_path pointing at target. A destination
## holding a directory is refused: ln -s drops the link inside it instead of
## rejecting the destination, leaving it behind in a directory the suite does
## not own (PR #607 review).
func _create_link(link_path: String, target: String) -> bool:
	var parent := DirAccess.open(link_path.get_base_dir())
	if parent == null:
		print("fixture note: cannot open %s" % link_path.get_base_dir())
		return false
	if DirAccess.dir_exists_absolute(link_path):
		print("fixture note: %s is a directory; refusing to link into it" % link_path)
		return false
	var output: Array = []
	var code := OS.execute("ln",
			["-s", ProjectSettings.globalize_path(target),
					ProjectSettings.globalize_path(link_path)], output)
	if code != 0:
		print("fixture note: could not link %s (%s)" % [link_path, str(output)])
		return false
	if not parent.is_link(link_path.get_file()):
		# The destination turned into a directory between the check and the
		# call, so ln -s dropped the link inside it: remove that stray link
		# instead of leaving it behind (PR #607 review).
		var inner := DirAccess.open(link_path)
		if inner != null and inner.is_link(target.get_file()):
			inner.remove(target.get_file())
		return false
	return true


## True when a rename onto this path would land on anything: a file, a
## directory, or a link — a dangling link included, which the exists()
## helpers miss while a rename silently replaces it (PR #607 review).
func _path_is_occupied(path: String) -> bool:
	var dir := DirAccess.open(path.get_base_dir())
	if dir != null and dir.is_link(path.get_file()):
		return true
	return DirAccess.dir_exists_absolute(path) or FileAccess.file_exists(path)


## Move every root backup the suite did not record creating into the
## isolation directory before a backup-creating action runs: backup_save()
## prunes the oldest root backups beyond MAX_BACKUPS, and pruning cannot
## tell a developer's mid-run copy from the suite's own (PR #607 review).
## Isolation lasts until the teardown restore, so isolated files never meet
## a later test's zero-backup assertion and a crashed run's leftover heals
## at the next successful teardown. Returns false when the directory is a
## link, a backup-prefixed directory at the root cannot be quarantined, the
## directory cannot be created, or a move fails — a failed move rolls the
## partial isolation back, leaving the root inventory untouched, and the
## caller must then skip the action rather than let pruning reach the root.
func _isolate_foreign_backups() -> bool:
	var dir := DirAccess.open("user://")
	if dir == null:
		return false
	if dir.is_link(ISOLATION_DIR_NAME):
		# Moving through a linked path would file developer data in a
		# directory the suite does not control (PR #607 review).
		print("ISOLATION FAILED: %s is a link, not a suite-controlled directory" % ISOLATION_DIR_NAME)
		return false
	if not _foreign_backup_directories().is_empty():
		# Quarantine cannot file directories, so a backup-prefixed one at
		# the root would stay visible to pruning during the action.
		print("ISOLATION FAILED: a backup-prefixed directory at the root cannot be quarantined")
		return false
	var mk := dir.make_dir(ISOLATION_DIR_NAME)
	if mk != OK and mk != ERR_ALREADY_EXISTS:
		print("ISOLATION FAILED: cannot create %s (%s)" % [ISOLATION_DIR_NAME, error_string(mk)])
		return false
	var moved: Array[String] = []
	for backup_name in _backup_file_names(dir):
		if _still_owns_backup(backup_name):
			# The suite's own file, byte-identical to what it created and
			# still carrying its claim stamp. A replacement under a
			# recorded name, or a file whose bytes cannot be read at all,
			# is foreign: isolate it.
			continue
		var dest := "%s/%s" % [ISOLATION_DIR_NAME, backup_name]
		if _path_is_occupied("user://" + dest):
			# The directory already holds this name — file, directory, or a
			# dangling link (a leftover from an interrupted run); moving would
			# overwrite or replace it, so refuse.
			print("ISOLATION FAILED: %s already sits in the isolation directory" % backup_name)
			_unstash_moved_backups(moved, ISOLATION_DIR_NAME)
			return false
		if dir.rename(backup_name, dest) != OK:
			print("ISOLATION FAILED: cannot move %s aside" % backup_name)
			_unstash_moved_backups(moved, ISOLATION_DIR_NAME)
			return false
		moved.append(backup_name)
	return true


## DirAccess.open() returns null both for a missing path and for one that
## exists but cannot be opened. Recovery may treat only a genuinely missing
## directory as a completed no-op: an existing, unopenable directory may
## still hold backups the game cannot see (PR #607 review).
func _suite_dir_absent(dir_path: String) -> bool:
	return not DirAccess.dir_exists_absolute(dir_path) \
			and not FileAccess.file_exists(dir_path)


## Move every isolated backup back to the root and remove the isolation
## directory. Returns false when a name that reappeared at the root keeps
## its file (the isolated copy stays, reported, never overwritten — the
## same collision rule the stash return follows), an entry without the
## backup prefix stays in place (the same validation the startup quarantine
## return follows), the directory exists but cannot be opened, or the
## directory cannot be freed: the caller must surface the incomplete
## return, because files still in the directory are backups the game cannot
## see (PR #607 review).
func _restore_isolated_backups() -> bool:
	var dir := DirAccess.open("user://")
	if dir == null:
		return false
	if dir.is_link(ISOLATION_DIR_NAME):
		# A link stands in for someone else's directory: never enumerate
		# and move through it (PR #607 review).
		print("ISOLATION NOTE: %s is a link; leaving it and whatever it points at alone" % ISOLATION_DIR_NAME)
		return false
	var iso_path := "user://" + ISOLATION_DIR_NAME
	var iso := DirAccess.open(iso_path)
	if iso == null:
		if not _suite_dir_absent(iso_path):
			print("ISOLATION NOTE: %s exists but cannot be opened; backups inside are unreachable" % ISOLATION_DIR_NAME)
			return false
		return true
	var complete := true
	iso.list_dir_begin()
	var entry := iso.get_next()
	while entry != "":
		if not iso.current_is_dir():
			if not entry.begins_with(BACKUP_PREFIX):
				# Not the suite's to relocate: an unexpected entry stays in
				# place and the return reports incomplete (PR #607 review).
				print("ISOLATION NOTE: unexpected entry %s; leaving it in place" % entry)
				complete = false
			elif _path_is_occupied("user://%s" % entry):
				# File, directory, or link — a dangling link included: a
				# rename onto any of them would replace or fail on it.
				print("ISOLATION NOTE: %s already occupies the root; keeping the isolated copy" % entry)
				complete = false
			elif iso.rename(entry, "../%s" % entry) != OK:
				print("ISOLATION NOTE: could not return %s; keeping it isolated" % entry)
				complete = false
		entry = iso.get_next()
	iso.list_dir_end()
	if dir.remove(ISOLATION_DIR_NAME) != OK:
		print("ISOLATION NOTE: %s still holds files; a later run returns them" % ISOLATION_DIR_NAME)
		complete = false
	return complete


## Live recovery never replaces a root entry or discards a stashed duplicate.
func _recover_live_backups(directory_name: String) -> bool:
	var root := DirAccess.open("user://")
	if root == null or root.is_link(directory_name):
		print("LIVE BACKUP RECOVERY: cannot safely open %s" % directory_name)
		return false
	var directory_path := "user://" + directory_name
	var directory := DirAccess.open(directory_path)
	if directory == null:
		if _suite_dir_absent(directory_path):
			return true
		print("LIVE BACKUP RECOVERY: cannot open %s" % directory_path)
		return false
	directory.include_hidden = true
	var complete := true
	directory.list_dir_begin()
	var names: Array[String] = []
	var entry := directory.get_next()
	while entry != "":
		if directory.current_is_dir() or directory.is_link(entry) or not entry.begins_with(BACKUP_PREFIX):
			print("LIVE BACKUP RECOVERY: leaving unexpected entry %s in %s" % [entry, directory_path])
			complete = false
		else:
			names.append(entry)
		entry = directory.get_next()
	directory.list_dir_end()
	for name in names:
		if not _run_legacy_backup_helper(directory_name, name):
			complete = false
	return complete and _run_legacy_backup_helper(directory_name)


func _run_legacy_backup_helper(directory_name: String, filename := "") -> bool:
	# Godot's rename can overwrite a file created after an occupancy check.
	var python := "python" if OS.get_name() == "Windows" else "python3"
	var helper := ProjectSettings.globalize_path("res://tests/move_legacy_backup.py")
	var args := PackedStringArray(["-I", helper, OS.get_user_data_dir(), directory_name])
	if not filename.is_empty():
		args.append(filename)
	var output: Array = []
	var exit_code := OS.execute(python, args, output, true)
	if exit_code == 0:
		return true
	print("LIVE BACKUP RECOVERY: leaving %s/%s in place (%s)" % [
			OS.get_user_data_dir().path_join(directory_name), filename, str(output).strip_edges()])
	if exit_code == -1:
		print("LIVE BACKUP RECOVERY: Python 3 is required to move legacy backups automatically")
	return false


func _legacy_recovery_preserves_collisions() -> void:
	var root := DirAccess.open("user://")
	for directory_name in [STASH_DIR_NAME, ISOLATION_DIR_NAME]:
		if not assert_eq(root.make_dir(directory_name), OK, "legacy recovery fixture directory"):
			continue
		var name := _reserve_probe_backup_name("legacy-recovery")
		var source := "user://%s/%s" % [directory_name, name]
		var destination := "user://" + name
		write_user_text(source, "original")
		write_user_text(destination, "original")
		assert_false(_recover_live_backups(directory_name), "legacy recovery refuses an identical collision")
		assert_eq(read_user_text(source), "original", "legacy recovery keeps the stashed duplicate")
		write_user_text(destination, "late arrival")
		assert_false(_recover_live_backups(directory_name), "legacy recovery refuses a distinct collision")
		assert_eq(read_user_text(destination), "late arrival", "legacy recovery keeps the root file")
		assert_eq(read_user_text(source), "original", "legacy recovery keeps the original backup")
		root.remove(name)
		assert_true(_recover_live_backups(directory_name), "legacy recovery returns a backup to a free name")
		assert_eq(read_user_text(destination), "original", "legacy recovery preserves the returned bytes")
		assert_false(_path_is_occupied("user://" + directory_name), "legacy recovery removes the empty directory")
		root.remove(name)


## Restore quarantine leftovers inside the disposable test directory.
func _return_isolated_backups() -> bool:
	var dir := DirAccess.open("user://")
	if dir == null:
		return false
	if dir.is_link(ISOLATION_DIR_NAME):
		print("QUARANTINE RETURN FAILED: %s is a link, not a suite-controlled directory" % ISOLATION_DIR_NAME)
		return false
	var iso_path := "user://" + ISOLATION_DIR_NAME
	var iso := DirAccess.open(iso_path)
	if iso == null:
		if not _suite_dir_absent(iso_path):
			print("QUARANTINE RETURN FAILED: %s exists but cannot be opened; backups inside are unreachable" % ISOLATION_DIR_NAME)
			return false
		return true
	var complete := true
	iso.list_dir_begin()
	var entry := iso.get_next()
	while entry != "":
		if not iso.current_is_dir():
			if not entry.begins_with(BACKUP_PREFIX):
				print("QUARANTINE RETURN FAILED: unexpected entry %s; leaving it in place" % entry)
				complete = false
			elif _path_is_occupied("user://%s" % entry):
				# File, directory, or link — a dangling link included: a
				# rename onto any of them would replace or fail on it.
				print("QUARANTINE RETURN FAILED: %s already occupies the root; keeping the isolated copy" % entry)
				complete = false
			elif iso.rename(entry, "../%s" % entry) != OK:
				print("QUARANTINE RETURN FAILED: could not return %s; keeping it isolated" % entry)
				complete = false
		entry = iso.get_next()
	iso.list_dir_end()
	if complete and dir.remove(ISOLATION_DIR_NAME) != OK:
		print("QUARANTINE RETURN FAILED: could not free %s" % ISOLATION_DIR_NAME)
		complete = false
	return complete


## Move pre-existing backups into a subdirectory list_backups() cannot see,
## instead of deleting them. run_tests has already returned any stash
## leftovers to the root, so this only stashes. only_names limits the move to
## the named backups: a probe must never sweep a developer's backup into a
## scratch directory that startup recovery does not scan (PR #607 review).
## Returns false when a backup could not be stashed — e.g. a collision with a
## differing leftover the return kept — and the caller must then refuse to
## run rather than overwrite either copy. A failed stash rolls back the
## moves it already made, leaving the root inventory exactly as it found it
## (PR #607 review).
func _stash_preexisting_backups(stash_dir_name := STASH_DIR_NAME, only_names: Array[String] = []) -> bool:
	var dir := DirAccess.open("user://")
	if dir == null:
		return false
	if dir.is_link(stash_dir_name):
		# Moving through a linked stash path would file developer data in a
		# directory the suite does not control (PR #607 review).
		print("STASH FAILED: %s is a link, not a suite-controlled directory" % stash_dir_name)
		return false
	var mk := dir.make_dir(stash_dir_name)
	if mk != OK and mk != ERR_ALREADY_EXISTS:
		print("STASH FAILED: cannot create %s (%s)" % [stash_dir_name, error_string(mk)])
		return false
	var moved: Array[String] = []
	for backup_name in _backup_file_names(dir):
		if not only_names.is_empty() and not only_names.has(backup_name):
			# Not one of the named backups: the developer's own file stays
			# at the root, where the game can see it (PR #607 review).
			continue
		var dest := "%s/%s" % [stash_dir_name, backup_name]
		if _path_is_occupied("user://" + dest):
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
		if _path_is_occupied(root_path):
			# Unreachable here; the guard spares a future caller from replacing a root file,
			# directory, or link — a dangling link included (PR #607 review).
			print("STASH NOTE: %s reappeared at the root; keeping the stashed copy" % backup_name)
			continue
		var err := dir.rename("%s/%s" % [stash_dir_name, backup_name], backup_name)
		if err != OK:
			print("STASH NOTE: could not roll back %s; keeping it in the stash" % backup_name)


## Move every stashed file back to the root. Returns false when anything
## stays behind, a leftover could not be verified, or the stash directory
## exists but cannot be opened (only a missing directory is a completed
## no-op): the caller must surface an incomplete return, because files still
## in the stash are backups the game cannot see (PR #607 review). A linked
## stash path is refused outright — it
## would relocate whatever the link points at — and unexpected (non-backup)
## entries in the real stash are left in place, never relocated (PR #607
## review).
func _return_stashed_backups(stash_dir_name := STASH_DIR_NAME) -> bool:
	var root_dir := DirAccess.open("user://")
	if root_dir == null:
		return false
	if root_dir.is_link(stash_dir_name):
		print("STASH FAILED: %s is a link, not the suite's stash directory; refusing to touch it" % stash_dir_name)
		return false
	var stash_dir_path := "user://" + stash_dir_name
	var stash := DirAccess.open(stash_dir_path)
	if stash == null:
		if not _suite_dir_absent(stash_dir_path):
			print("STASH FAILED: %s exists but cannot be opened; stashed backups are unreachable" % stash_dir_name)
			return false
		return true
	var names: Array[String] = []
	stash.list_dir_begin()
	var entry := stash.get_next()
	while entry != "":
		if not stash.current_is_dir():
			names.append(entry)
		entry = stash.get_next()
	stash.list_dir_end()
	var complete := true
	for name in names:
		if stash_dir_name == STASH_DIR_NAME and not name.begins_with(BACKUP_PREFIX):
			print("STASH NOTE: unexpected entry %s in the suite stash; leaving it in place" % name)
			complete = false
			continue
		var root_path := "user://" + name
		if root_dir.is_link(name):
			# Checked before file_exists so a dangling link is caught too: it
			# resolves to nothing, yet a rename would replace it, and a live link
			# may point at the stash's only copy (PR #607 review).
			print("STASH NOTE: %s exists at the root as a link; keeping it in the stash" % name)
			complete = false
			continue
		if FileAccess.file_exists(root_path):
			var stash_path := "user://%s/%s" % [stash_dir_name, name]
			if stash.is_link(name):
				# A link resolves to its target: matching bytes do not make it
				# the same file as the root copy, so it is never dropped as a
				# duplicate (PR #607 review).
				print("STASH NOTE: %s is a link; keeping it in the stash" % name)
				complete = false
				continue
			var stash_bytes: Variant = _read_file_bytes(stash_path)
			if typeof(stash_bytes) != TYPE_PACKED_BYTE_ARRAY:
				# Unreadable stash copy: cannot verify it, so keep it as a leftover.
				print("STASH NOTE: %s could not be verified; keeping it in the stash" % name)
				complete = false
				continue
			var root_bytes: Variant = _read_file_bytes(root_path)
			if root_bytes != null and stash_bytes == root_bytes:
				# Identical: root already holds the correct bytes, so the stash
				# duplicate goes rather than delete-then-rename. The drop is only
				# final once the root is re-read (PR #607 review).
				if not _drop_verified_duplicate(stash, name, stash_path, stash_bytes, root_path):
					complete = false
				continue
			# Any byte difference (or unreadable root) keeps both copies:
			# overwriting root could destroy a byte-distinct developer file
			# (PR #607 review).
			print("STASH NOTE: %s differs from the root file; keeping it in the stash" % name)
			complete = false
			continue
		var err := stash.rename(name, "../" + name)
		if err != OK:
			# Safe-by-design leftover: the file stays in the stash where a
			# later run's setup retries the return.
			print("STASH NOTE: could not return %s yet; keeping it in the stash" % name)
			complete = false
	if root_dir.remove(stash_dir_name) != OK:
		complete = false
	return complete


## Test seam: called between dropping a verified stash duplicate and re-reading
## the root inside the disposable test directory.
var _duplicate_drop_window_observer: Callable = Callable()


## This duplicate cleanup is only used inside the disposable test directory.
func _drop_verified_duplicate(stash: DirAccess, entry_name: String, stash_path: String,
		stash_bytes: PackedByteArray, root_path: String) -> bool:
	if stash.remove(entry_name) != OK:
		print("STASH NOTE: could not drop duplicate %s; keeping it in the stash" % entry_name)
		return false
	if _duplicate_drop_window_observer.is_valid():
		_duplicate_drop_window_observer.call()
	var still_present: Variant = _read_file_bytes(root_path)
	if typeof(still_present) == TYPE_PACKED_BYTE_ARRAY and still_present == stash_bytes:
		return true
	print("STASH NOTE: %s no longer holds the returned bytes at the root; re-filing the copy"
			% entry_name)
	if not _write_bytes(stash_path, stash_bytes):
		print("STASH FAILED: %s could not be re-filed in the stash" % entry_name)
	return false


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
## file is absent, null when it exists but could not be fully read (a short
## read is "unverified", never a basis for dropping a stash copy), otherwise
## the exact bytes.
func _read_file_bytes(path: String) -> Variant:
	if not FileAccess.file_exists(path):
		return false
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return null
	var length := file.get_length()
	var bytes := file.get_buffer(length)
	file.close()
	if bytes.size() != length:
		return null
	return bytes


## Create this run's isolated user data directory and point user:// at it,
## so every write, move, and delete below happens inside a directory the run
## created exclusively: a fresh random leaf under the suite's namespace in
## the OS data directory, with a non-recursive make_dir that fails on a taken
## name, so nothing pre-existing can be inside it. user:// resolution re-reads
## the custom-directory settings on every access, and the run verifies the
## redirect took effect rather than assuming it. Returns false when the
## directory cannot be created or the redirect cannot be proven; the caller
## must then refuse the run rather than touch the developer's live directory
## (PR #607 review).
func _enter_isolated_user_data() -> bool:
	_live_user_data_dir = OS.get_user_data_dir()
	var data_dir := OS.get_data_dir()
	if not data_dir.is_absolute_path():
		print("ISOLATION FAILED: the OS data directory is not absolute: %s" % data_dir)
		return false
	var namespace_dir := data_dir.path_join(USER_DATA_ISOLATION_ROOT)
	if DirAccess.make_dir_recursive_absolute(namespace_dir) != OK:
		print("ISOLATION FAILED: cannot create %s" % namespace_dir)
		return false
	var rng := RandomNumberGenerator.new()
	rng.randomize()
	for attempt in range(64):
		var candidate := namespace_dir.path_join("dock-side-%d-%08x-%d" % [
				OS.get_process_id(), rng.randi(), attempt])
		var err := DirAccess.make_dir_absolute(candidate)
		if err == OK:
			_isolated_user_data_dir = candidate.replace("\\", "/")
			break
		if err != ERR_ALREADY_EXISTS:
			print("ISOLATION FAILED: cannot create %s (%s)" % [candidate, error_string(err)])
			return false
	if _isolated_user_data_dir.is_empty():
		print("ISOLATION FAILED: no free isolated directory name")
		return false
	ProjectSettings.set_setting("application/config/use_custom_user_dir", true)
	ProjectSettings.set_setting("application/config/custom_user_dir_name",
			"%s/%s" % [USER_DATA_ISOLATION_ROOT, _isolated_user_data_dir.get_file()])
	if OS.get_user_data_dir() != _isolated_user_data_dir:
		print("ISOLATION FAILED: user:// resolves to %s, not the isolated directory %s (live was %s)" % [
				OS.get_user_data_dir(), _isolated_user_data_dir, _live_user_data_dir])
		return false
	print("note: user:// now resolves to the isolated directory %s" % _isolated_user_data_dir)
	return true


## Free this run's isolated user data directory. It was created exclusively,
## so every entry inside it belongs to this run: links are unlinked rather
## than followed, and a directory that cannot be freed is reported, never
## forced (PR #607 review).
func _discard_isolated_user_data() -> void:
	if _isolated_user_data_dir.is_empty():
		return
	_remove_dir_tree(_isolated_user_data_dir)
	if DirAccess.dir_exists_absolute(_isolated_user_data_dir):
		print("ISOLATION NOTE: could not free %s; it holds only this run's files" % _isolated_user_data_dir)
	_isolated_user_data_dir = ""
	# Free the namespace directory too when this run was its only tenant; a
	# concurrent run's leaf makes the removal fail, which is fine to ignore.
	DirAccess.remove_absolute(OS.get_data_dir().path_join(USER_DATA_ISOLATION_ROOT))


func _remove_dir_tree(path: String) -> void:
	var dir := DirAccess.open(path)
	if dir == null:
		return
	dir.list_dir_begin()
	var entry := dir.get_next()
	while entry != "":
		if dir.is_link(entry):
			dir.remove(entry)
		elif dir.current_is_dir():
			_remove_dir_tree("%s/%s" % [path, entry])
		else:
			dir.remove(entry)
		entry = dir.get_next()
	dir.list_dir_end()
	DirAccess.remove_absolute(path)


