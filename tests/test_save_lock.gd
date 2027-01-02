extends "res://tests/test_case.gd"
## Issue #608: the cross-process save lock.
##
## Two Windowstead instances sharing one user:// directory could each read the
## save and then write their own version over it, destroying the other's
## colony. Every writer now takes a lock first, and the startup gates hold it
## across their verify-then-write pairs.
##
## This suite drives the real main.tscn scene with the lock held by a
## foreign process — a lock directory with owner metadata for another pid —
## and pins what the player gets: the action is cancelled, the notice names
## the other instance, and the save on disk stays byte-identical. With the
## lock gone the same actions proceed normally and leave no lock behind.
##
## Lock freshness follows the owner pid's liveness, not the clock (issue
## #618 review): the suite pins fixture pids through the liveness hook, so
## its assertions never depend on which pids happen to be running.
##
## Developer data safety (issue #521 review convention): the suite must never
## delete the developer's own user:// backups, the only recovery path for a
## real save. Setup MOVES every pre-existing backup into a subdirectory
## list_backups() cannot see and teardown moves them back; the suite only
## ever deletes backup files it created itself. The shared harness
## capture/restore (issue #522) owns the save, the settings, the undo slots
## and the save lock itself.

const GameStateScript := preload("res://scripts/game_state.gd")
const SAVE_PATH := "user://windowstead.save"
## Must NOT start with BACKUP_PREFIX, or list_backups() would still see it.
const STASH_DIR_NAME := "save_lock_suite_stash"
const STASH_DIR := "user://" + STASH_DIR_NAME
## DOCK_OPTIONS order in scripts/main.gd: right, left, bottom.
const DOCK_OPTION_RIGHT := 0
const DOCK_OPTION_BOTTOM := 2
## LayoutMath's bottom anchor-family grid size: 32x5.
const BOTTOM_TILES := 32 * 5
## A tick value no bootstrapped colony can produce.
const PREVIOUS_TICK := 99
## Fixture owner pids, offsets from this process's: the default fixture pid
## is pinned alive for the run, the second is pinned gone (issue #618
## review). The liveness hook decides, so neither depends on a real pid.
const FIXTURE_LIVE_PID_OFFSET := 1
const FIXTURE_DEAD_PID_OFFSET := 2

var game_state: Node
var main: Node


func run_tests() -> void:
	# Snapshot the player data this suite tramples FIRST, before any node is
	# created that could write (issue #522 harness rule).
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

	# A pre-existing save lock is player data too: the suite's flows need
	# the lock to be free, and the teardown must never delete a lock the
	# capture could not put back. Refuse to run instead of touching it.
	if typeof(previous_user_data.get("lock", false)) != TYPE_BOOL:
		discard_pending_user_data()
		print("SETUP FAILED: a save lock is already on disk; refusing to run. " \
				+ "The restore leaves it in place (it may belong to another " \
				+ "acquisition); remove it by hand if no other instance is " \
				+ "writing the save.")
		quit(1)
		return

	# Hide (never delete) the developer's backups before anything in this
	# suite writes or removes one, including anything main.tscn does on
	# ready (issue #521 review convention). A run that died mid-suite
	# leaves them in the stash; setup returns them before stashing again.
	if not _stash_preexisting_backups():
		discard_pending_user_data()
		print("SETUP FAILED: developer backups could not be stashed; refusing to run")
		quit(1)
		return

	game_state = load("res://scripts/game_state.gd").new()
	root.add_child(game_state)
	await process_frame
	# Fixture locks name foreign pids and the liveness probe decides
	# freshness, so pin the fixture pids before any flow runs (issue #618
	# review): the default fixture pid reads alive, the second reads gone.
	_pin_fixture_pid_liveness()
	game_state.save_settings({"dock_anchor": "bottom", "tick_speed": 0})
	main = load("res://scenes/main.tscn").instantiate()
	root.add_child(main)
	await process_frame
	# The colony tick timer would persist state over the fixture saves.
	main.tick_timer.stop()

	await _new_game_cancels_under_a_foreign_lock()
	await _blocked_new_game_latches_persist_off()
	await _dock_change_cancels_under_a_foreign_lock()
	await _dock_change_cancels_and_reverts_when_bootstrap_fails()
	await _dock_change_recovers_a_stranded_save()
	await _dock_change_blocks_when_stranded_save_recovery_fails()
	await _bootstrap_recovers_a_stranded_save()
	await _bootstrap_blocks_when_stranded_save_recovery_fails()
	await _restore_recovers_a_stranded_save()
	await _restore_blocks_when_stranded_save_recovery_fails()
	await _bootstrap_refuses_under_a_foreign_lock()
	await _blocked_bootstrap_keeps_the_undo_slot()
	await _identity_mismatch_bootstrap_keeps_restore_bookkeeping()
	await _failed_bootstrap_preserves_the_in_memory_colony()
	await _delete_save_cancels_under_a_foreign_lock()
	await _restore_backup_cancels_under_a_foreign_lock()
	await _save_settings_refuses_under_a_foreign_lock()
	await _stale_restore_confirmation_cannot_replace_newer_save()
	await _an_old_timestamp_never_reclaims_a_live_owner()
	await _a_dead_owner_lock_is_claimed()
	await _stale_loaded_colony_cannot_overwrite_a_newer_save()
	await _unbound_writer_cannot_overwrite_a_readable_save()
	await _explicit_live_path_cannot_overwrite_a_newer_save()
	await _empty_identity_never_authorizes_a_write()
	await _blocked_persist_keeps_the_colony_open()
	await _bootstrap_reports_refused_persist_without_overwrite()
	await _rejected_load_keeps_running_colony_identity()
	await _stale_loaded_colony_cannot_recreate_a_deleted_save()
	await _undo_refuses_a_newer_cross_process_save()
	await _manual_snapshot_undo_refuses_a_newer_cross_process_save()
	await _restart_undo_refuses_a_newer_cross_process_save()
	await _restart_undo_allows_matching_persistent_identity()
	await _legacy_undo_slot_uses_capture_identity()
	await _external_delete_after_restore_does_not_resurrect_undo()
	await _remaining_staging_slot_does_not_inherit_consumed_identity()
	await _staged_undo_recovers_when_the_live_save_is_absent()
	await _staged_reapply_refuses_over_a_replacement_save()
	await _failed_undo_copy_keeps_identity_metadata_for_a_retry()
	await _failed_reapply_copy_keeps_identity_metadata_for_a_retry()
	await _failed_metadata_rewrite_stays_closed_for_staged_retry()
	await _interrupted_restore_keeps_replacement_identity_for_undo()
	await _interrupted_restore_with_failed_promotion_keeps_identity_for_undo()
	await _interrupted_restore_before_the_replacement_completes_undo()
	await _interrupted_restore_before_the_sidecar_write_keeps_the_prior_undo_target()
	await _second_restore_preserves_the_designated_stage_capture()
	await _designated_stage_capture_over_an_occupied_undo_slot_aborts()
	await _interrupted_restore_after_replacement_prefers_the_staged_capture()
	await _interrupted_undo_after_the_sidecar_drop_completes_from_the_marker()
	await _a_double_rename_failure_on_the_marker_rewrite_keeps_the_prior_marker()
	await _interrupted_undo_after_the_copy_landed_completes_idempotently()
	await _a_stale_undo_marker_never_allows_a_newer_save()
	await _text_write_temps_are_private_and_unique()
	await _a_second_breaker_never_removes_a_held_lock()
	await _the_default_liveness_probe_answers_for_real_pids()
	await _a_self_pid_lock_is_claimed_at_depth_zero()
	await _new_game_proceeds_once_the_lock_is_gone()
	await _cancelled_paths_release_the_lock()

	_delete_suite_backups()
	main.queue_free()
	game_state.queue_free()
	restore_user_data(previous_user_data)
	# After the restore on purpose: a stash leftover from an interrupted run
	# was not in this run's capture, and the restore deletes root backups it
	# did not capture — returning first would let it delete the leftover.
	_return_stashed_backups()
	# The capture saw no lock, so the restore leaves none behind: a lock the
	# run created must not survive into the next suite (issue #608).
	assert_false(_user_lock_exists(),
		"the teardown restore leaves no save lock behind")


## New Game writes the save, so a lock held by another instance cancels it:
## the notice names the other instance, the colony does not start, and the
## save on disk is left byte-identical.
func _new_game_cancels_under_a_foreign_lock() -> void:
	print("")
	print("--- new game cancels under a foreign lock (issue #608) ---")
	_reset_session("bottom")
	if not _write_fixture_save(101):
		return
	var save_before := read_user_text(SAVE_PATH)
	assert_true(write_foreign_save_lock(),
		"fixture: a foreign lock is on disk")

	main.show_startup_menu()
	main.select_startup_anchor("bottom")
	main._on_startup_new_game()

	assert_true(_events_mention("another Windowstead instance"),
		"the blocked New Game names the other instance")
	assert_false(main.game_active,
		"the blocked New Game starts no colony")
	assert_eq(read_user_text(SAVE_PATH), save_before,
		"the blocked New Game leaves the save byte-identical")
	assert_eq(game_state.list_backups().size(), 0,
		"the blocked New Game takes no backup")
	assert_true(_user_lock_exists(),
		"the blocked New Game leaves the foreign lock alone")


func _blocked_new_game_latches_persist_off() -> void:
	print("")
	print("--- blocked New Game latches persist off (issue #618 review) ---")
	_reset_session("bottom")
	if not _write_fixture_save(130):
		return
	var save_before := read_user_text(SAVE_PATH)
	main.state = _previous_colony_save(131)
	main.game_active = true
	assert_true(main.has_persistable_colony(),
		"fixture: the blocked New Game has a colony that could flush")
	assert_true(write_foreign_save_lock(),
		"fixture: a foreign lock is on disk")

	main.show_startup_menu()
	main.select_startup_anchor("bottom")
	main._on_startup_new_game()

	assert_true(main._reset_gate_blocked,
		"the lock-blocked New Game latches persist off")
	_remove_user_lock()
	main.persist(true)
	assert_eq(read_user_text(SAVE_PATH), save_before,
		"the later flush cannot overwrite the other instance's save")


## The cross-family dock change writes the save too, so it cancels under a
## foreign lock and reverts the dropdown.
func _dock_change_cancels_under_a_foreign_lock() -> void:
	print("")
	print("--- dock change cancels under a foreign lock (issue #608) ---")
	_reset_session("bottom")
	if not _write_fixture_save(102):
		return
	var save_before := read_user_text(SAVE_PATH)
	assert_true(write_foreign_save_lock(),
		"fixture: a foreign lock is on disk")

	_select_dock_option(DOCK_OPTION_RIGHT)
	await process_frame

	assert_true(_events_mention("another Windowstead instance"),
		"the blocked dock change names the other instance")
	assert_eq(main.dock_side_option.selected, DOCK_OPTION_BOTTOM,
		"the blocked dock change reverts the dropdown")
	assert_eq(String(main.settings.get("dock_anchor", "")), "bottom",
		"the blocked dock change persists no new dock anchor")
	assert_eq(read_user_text(SAVE_PATH), save_before,
		"the blocked dock change leaves the save byte-identical")
	assert_false(main.game_active,
		"the blocked dock change bootstraps no colony")


## Issue #618 review: a cross-family dock change whose bootstrap fails must
## not leave the new orientation persisted or displayed. The cancel path
## reverts the dropdown, the persisted settings, and the layout back to the
## previous anchor, so the reported cancellation is truthful.
func _dock_change_cancels_and_reverts_when_bootstrap_fails() -> void:
	print("")
	print("--- a dock change cancelled by a failed bootstrap reverts the orientation (issue #618 review) ---")
	_reset_session("bottom")
	if not _write_fixture_save(113):
		return
	var save_before := read_user_text(SAVE_PATH)
	var autoload_state := _autoload_game_state()
	# Fail only the live-save write the bootstrap's forced persist performs:
	# the gate's backup and the settings write still land, so the flow
	# reaches bootstrap_state() and fails at the persist.
	var live_tmp_prefix := String(autoload_state._copy_tmp_path(SAVE_PATH))
	var previous_hook: Callable = autoload_state._copy_write_hook
	autoload_state._copy_write_hook = func(tmp_path: String, content: String) -> bool:
		if tmp_path.begins_with(live_tmp_prefix):
			return false
		return autoload_state._copy_write_impl(tmp_path, content)

	_select_dock_option(DOCK_OPTION_RIGHT)
	await process_frame
	autoload_state._copy_write_hook = previous_hook

	assert_true(_events_mention("Dock change cancelled"),
		"the failed bootstrap cancels the dock change")
	assert_eq(main.dock_side_option.selected, DOCK_OPTION_BOTTOM,
		"the cancelled dock change reverts the dropdown")
	assert_eq(String(main.settings.get("dock_anchor", "")), "bottom",
		"the cancelled dock change reverts the in-memory anchor")
	var persisted: Dictionary = {}
	var parsed: Variant = JSON.parse_string(read_user_text(GameStateScript.SETTINGS_PATH))
	if parsed is Dictionary:
		persisted = parsed
	assert_eq(String(persisted.get("dock_anchor", "")), "bottom",
		"the cancelled dock change reverts the persisted anchor")
	assert_eq(main.anchor_family, "bottom",
		"the cancelled dock change reverts the layout")
	assert_eq(read_user_text(SAVE_PATH), save_before,
		"the cancelled dock change leaves the save byte-identical")


## Issue #618 review: a cross-family dock change must retry the startup
## sweep under its own lock. A writer that crashed after moving the live
## save aside strands the colony in a staging sibling; the gate adopts it,
## backs it up, and bootstraps the new orientation instead of creating a
## colony over an un-backable stranded save.
func _dock_change_recovers_a_stranded_save() -> void:
	print("")
	print("--- dock change recovers a save stranded by a crashed writer (issue #618 review) ---")
	_reset_session("bottom")
	var autoload_state := _autoload_game_state()
	var stray := String(autoload_state._copy_stale_path(SAVE_PATH))
	var previous_save := JSON.stringify(_previous_colony_save(301))
	var stray_file := FileAccess.open(stray, FileAccess.WRITE)
	if not assert_not_null(stray_file, "fixture: the stranded staging sibling can be written"):
		return
	stray_file.store_string(previous_save)
	stray_file.close()
	assert_false(FileAccess.file_exists(SAVE_PATH),
		"fixture: the live save is absent while the sibling holds the colony")

	_select_dock_option(DOCK_OPTION_RIGHT)
	await process_frame

	assert_true(FileAccess.file_exists(SAVE_PATH),
		"the dock change leaves the fresh colony on disk")
	var persisted: Dictionary = {}
	var parsed: Variant = JSON.parse_string(read_user_text(SAVE_PATH))
	if parsed is Dictionary:
		persisted = parsed
	assert_eq(int(persisted.get("tick", -1)), 0,
		"the fresh colony, not the stranded one, is persisted after the change")
	var backups: Array[String] = autoload_state.list_backups()
	assert_eq(backups.size(), 1, "the dock change leaves exactly one backup of the stranded save")
	if backups.size() == 1:
		assert_eq(read_user_text(backups[0]), previous_save,
			"the backup holds the stranded colony, not the fresh one")
	assert_false(FileAccess.file_exists(stray),
		"the adoption consumed the staging sibling")


## Issue #618 review: when the dock gate's retry cannot move the stranded
## save onto the absent path, the change must block like a failed backup
## instead of bootstrapping a new colony over the stranded sibling.
func _dock_change_blocks_when_stranded_save_recovery_fails() -> void:
	print("")
	print("--- dock change blocks when the stranded save cannot be recovered (issue #618 review) ---")
	_reset_session("bottom")
	var autoload_state := _autoload_game_state()
	var stray := String(autoload_state._copy_stale_path(SAVE_PATH))
	var previous_save := JSON.stringify(_previous_colony_save(302))
	var stray_file := FileAccess.open(stray, FileAccess.WRITE)
	if not assert_not_null(stray_file, "fixture: the stranded staging sibling can be written"):
		return
	stray_file.store_string(previous_save)
	stray_file.close()
	var previous_rename: Callable = autoload_state._rename_hook
	autoload_state._rename_hook = func(from_path: String, to_path: String) -> int:
		if from_path == stray and to_path == SAVE_PATH:
			return ERR_FILE_CANT_WRITE
		return autoload_state._rename_file(from_path, to_path)

	_select_dock_option(DOCK_OPTION_RIGHT)
	await process_frame
	autoload_state._rename_hook = previous_rename

	assert_true(_events_mention("could not be recovered"),
		"the blocked dock change names the recovery failure")
	assert_eq(main.dock_side_option.selected, DOCK_OPTION_BOTTOM,
		"the blocked dock change reverts the dropdown")
	assert_eq(String(main.settings.get("dock_anchor", "")), "bottom",
		"the blocked dock change persists no new dock anchor")
	assert_false(FileAccess.file_exists(SAVE_PATH),
		"the blocked dock change writes no fresh colony over the absent save")
	assert_true(FileAccess.file_exists(stray),
		"the stranded sibling is left in place, not overwritten")
	assert_eq(autoload_state.list_backups().size(), 0,
		"the blocked dock change takes no backup of a save it could not recover")


## Issue #618 review: bootstrap's final check retries the startup sweep
## under its lock. The reset gate saw no save, but another instance created
## one and crashed after staging it aside while this colony was being
## built: adoption makes the identity check see the stranded colony, so
## the bootstrap refuses instead of persisting over it.
func _bootstrap_recovers_a_stranded_save() -> void:
	print("")
	print("--- bootstrap adopts a save stranded during the colony build (issue #618 review) ---")
	_reset_session("bottom")
	var autoload_state := _autoload_game_state()
	var stray := String(autoload_state._copy_stale_path(SAVE_PATH))
	var stray_file := FileAccess.open(stray, FileAccess.WRITE)
	if not assert_not_null(stray_file, "fixture: the stranded staging sibling can be written"):
		return
	stray_file.store_string(JSON.stringify(_previous_colony_save(501)))
	stray_file.close()
	assert_false(FileAccess.file_exists(SAVE_PATH),
		"fixture: the live save is absent while the sibling holds the colony")

	assert_false(main.bootstrap_state(""),
		"bootstrap refuses over the adopted stranded save")
	assert_false(FileAccess.file_exists(stray),
		"the adoption consumed the staging sibling")
	assert_true(FileAccess.file_exists(SAVE_PATH),
		"the stranded save was adopted onto the live path")
	var persisted: Dictionary = {}
	var parsed: Variant = JSON.parse_string(read_user_text(SAVE_PATH))
	if parsed is Dictionary:
		persisted = parsed
	assert_eq(int(persisted.get("tick", -1)), 501,
		"the live path holds the stranded colony, not a fresh one")
	assert_true(main._reset_gate_blocked,
		"the refused bootstrap latches persist off")


## Issue #618 review: when bootstrap's retry cannot move the stranded save
## onto the absent path, the bootstrap must block instead of writing a
## fresh colony over the unrecovered sibling.
func _bootstrap_blocks_when_stranded_save_recovery_fails() -> void:
	print("")
	print("--- bootstrap blocks when the stranded save cannot be recovered (issue #618 review) ---")
	_reset_session("bottom")
	var autoload_state := _autoload_game_state()
	var stray := String(autoload_state._copy_stale_path(SAVE_PATH))
	var stray_file := FileAccess.open(stray, FileAccess.WRITE)
	if not assert_not_null(stray_file, "fixture: the stranded staging sibling can be written"):
		return
	stray_file.store_string(JSON.stringify(_previous_colony_save(502)))
	stray_file.close()
	var previous_rename: Callable = autoload_state._rename_hook
	autoload_state._rename_hook = func(from_path: String, to_path: String) -> int:
		if from_path == stray and to_path == SAVE_PATH:
			return ERR_FILE_CANT_WRITE
		return autoload_state._rename_file(from_path, to_path)

	assert_false(main.bootstrap_state(""),
		"bootstrap refuses while a stranded sibling cannot be recovered")
	autoload_state._rename_hook = previous_rename
	assert_false(FileAccess.file_exists(SAVE_PATH),
		"the blocked bootstrap writes no fresh colony over the absent save")
	assert_true(FileAccess.file_exists(stray),
		"the stranded sibling is left in place, not overwritten")
	assert_true(main._reset_gate_blocked,
		"the blocked bootstrap latches persist off")


## Issue #618 review: restore must retry the startup sweep under its own
## lock. A writer that crashed after moving the live save aside strands the
## colony in a staging sibling; the restore press adopts it and binds to the
## recovered save instead of restoring over the absent path.
func _restore_recovers_a_stranded_save() -> void:
	print("")
	print("--- restore recovers a save stranded by a crashed writer (issue #618 review) ---")
	_reset_session("bottom")
	if not _write_fixture_save(401):
		return
	var autoload_state := _autoload_game_state()
	if not assert_true(not autoload_state.backup_save().is_empty(), "fixture: a backup of the fixture save exists"):
		return
	var stray := String(autoload_state._copy_stale_path(SAVE_PATH))
	var stranded_file := FileAccess.open(stray, FileAccess.WRITE)
	if not assert_not_null(stranded_file, "fixture: the stranded staging sibling can be written"):
		return
	stranded_file.store_string(JSON.stringify(_previous_colony_save(402)))
	stranded_file.close()
	assert_eq(DirAccess.remove_absolute(ProjectSettings.globalize_path(SAVE_PATH)), OK,
		"fixture: the live save is absent while the sibling holds the colony")

	main._on_restore_backup_pressed()
	main._confirm_restore_backup()

	assert_true(_events_mention("Save restored"), "the restore installs the backup over the recovered save")
	assert_false(FileAccess.file_exists(stray), "the adoption consumed the staging sibling")
	var persisted: Dictionary = {}
	var parsed: Variant = JSON.parse_string(read_user_text(SAVE_PATH))
	if parsed is Dictionary:
		persisted = parsed
	assert_eq(int(persisted.get("tick", -1)), 401, "the restored save holds the backup, not the stranded colony")


## Issue #618 review: when the restore's retry cannot move the stranded
## save onto the absent path, the restore must block instead of installing
## the backup over an unrecovered colony.
func _restore_blocks_when_stranded_save_recovery_fails() -> void:
	print("")
	print("--- restore blocks when the stranded save cannot be recovered (issue #618 review) ---")
	_reset_session("bottom")
	if not _write_fixture_save(403):
		return
	var autoload_state := _autoload_game_state()
	if not assert_true(not autoload_state.backup_save().is_empty(), "fixture: a backup of the fixture save exists"):
		return
	var stray := String(autoload_state._copy_stale_path(SAVE_PATH))
	var stranded_file := FileAccess.open(stray, FileAccess.WRITE)
	if not assert_not_null(stranded_file, "fixture: the stranded staging sibling can be written"):
		return
	stranded_file.store_string(JSON.stringify(_previous_colony_save(404)))
	stranded_file.close()
	assert_eq(DirAccess.remove_absolute(ProjectSettings.globalize_path(SAVE_PATH)), OK,
		"fixture: the live save is absent while the sibling holds the colony")
	var previous_rename: Callable = autoload_state._rename_hook
	autoload_state._rename_hook = func(from_path: String, to_path: String) -> int:
		if from_path == stray and to_path == SAVE_PATH:
			return ERR_FILE_CANT_WRITE
		return autoload_state._rename_file(from_path, to_path)

	main._on_restore_backup_pressed()
	autoload_state._rename_hook = previous_rename

	assert_true(_events_mention("could not be recovered"), "the blocked restore names the recovery failure")
	assert_false(FileAccess.file_exists(SAVE_PATH), "the blocked restore writes no backup over the absent save")
	assert_true(FileAccess.file_exists(stray), "the stranded sibling is left in place, not overwritten")


## bootstrap_state() verifies the save identity and then persists the fresh
## colony. Under a foreign lock that pair must not run at all: the reset
## fails, the save is untouched, and persist() stays latched off.
func _bootstrap_refuses_under_a_foreign_lock() -> void:
	print("")
	print("--- bootstrap refuses under a foreign lock (issue #608) ---")
	_reset_session("bottom")
	if not _write_fixture_save(103):
		return
	var save_before := read_user_text(SAVE_PATH)
	var bound_identity: String = game_state.live_save_identity()
	assert_true(write_foreign_save_lock(),
		"fixture: a foreign lock is on disk")

	assert_false(main.bootstrap_state(bound_identity),
		"the blocked bootstrap fails")
	assert_eq(read_user_text(SAVE_PATH), save_before,
		"the blocked bootstrap leaves the save byte-identical")
	assert_true(main._reset_gate_blocked,
		"the blocked bootstrap latches persist() off")
	assert_true(main.dock_side_option.disabled,
		"the blocked bootstrap locks the dock style")


## A bootstrap that cannot take the save lock must leave the restore undo
## slot exactly as it found it: the slot is cleared under the lock, and a
## clear that silently failed under contention would leave a stale snapshot
## undoable over the next colony (issue #525).
func _blocked_bootstrap_keeps_the_undo_slot() -> void:
	print("")
	print("--- a blocked bootstrap keeps the undo slot (issue #525) ---")
	_reset_session("bottom")
	if not _write_fixture_save(112):
		return
	# The previous colony's pre-restore snapshot, waiting in the undo slot.
	write_user_text(USER_UNDO_PATH, read_user_text(SAVE_PATH))
	var undo_before := read_user_text(USER_UNDO_PATH)
	if not assert_false(undo_before.is_empty(),
			"fixture: the undo slot holds a capture"):
		return
	var save_before := read_user_text(SAVE_PATH)
	var bound_identity: String = game_state.live_save_identity()
	assert_true(write_foreign_save_lock(),
		"fixture: a foreign lock is on disk")

	assert_false(main.bootstrap_state(bound_identity),
		"the blocked bootstrap fails")
	assert_eq(read_user_text(SAVE_PATH), save_before,
		"the blocked bootstrap leaves the save byte-identical")
	assert_eq(read_user_text(USER_UNDO_PATH), undo_before,
		"the blocked bootstrap leaves the undo slot byte-identical")

	_remove_user_lock()
	assert_true(main.bootstrap_state(bound_identity),
		"the bootstrap succeeds once the lock is gone")
	assert_false(FileAccess.file_exists(USER_UNDO_PATH),
		"the successful bootstrap clears the undo slot")


func _identity_mismatch_bootstrap_keeps_restore_bookkeeping() -> void:
	print("")
	print("--- identity-mismatched bootstrap keeps restore bookkeeping (issue #618 review) ---")
	_reset_session("bottom")
	if not _write_fixture_save(140):
		return
	var autoload_state := _autoload_game_state()
	var expected_identity: String = game_state.live_save_identity()
	var replacement := _previous_colony_save(141)
	game_state.save_game(replacement)
	var replacement_text := read_user_text(SAVE_PATH)
	write_user_text(USER_UNDO_PATH, replacement_text)
	write_user_text(USER_UNDO_STAGE_PATH, replacement_text)
	autoload_state._restore_pending = true

	assert_false(main.bootstrap_state(expected_identity),
		"the replaced save cancels the bootstrap")
	assert_eq(read_user_text(SAVE_PATH), replacement_text,
		"the replaced save stays byte-identical")
	assert_eq(read_user_text(USER_UNDO_PATH), replacement_text,
		"the cancelled bootstrap preserves the undo slot")
	assert_eq(read_user_text(USER_UNDO_STAGE_PATH), replacement_text,
		"the cancelled bootstrap preserves the staging slot")
	assert_true(autoload_state.restore_is_pending(),
		"the cancelled bootstrap preserves the pending flag")
	assert_true(main._reset_gate_blocked,
		"the cancelled bootstrap latches persist off")

	autoload_state.clear_restore_pending()
	game_state.clear_restore_undo()


## A bootstrap that fails must preserve the colony already in memory, so a
## cancelled reset never destroys unsaved progress (PR #618 review).
func _failed_bootstrap_preserves_the_in_memory_colony() -> void:
	print("")
	print("--- a failed bootstrap preserves the in-memory colony (PR #618 review) ---")
	_reset_session("bottom")
	if not _write_fixture_save(142):
		return
	var in_memory_colony := {
		"tick": 100,
		"resources": {"wood": 50, "stone": 30, "food": 20},
		"workers": [],
		"tiles": [],
	}
	main.state = in_memory_colony
	var foreign_lock_created := write_foreign_save_lock()
	if not assert_true(foreign_lock_created,
			"fixture: a foreign lock is on disk"):
		return

	assert_false(main.bootstrap_state(game_state.live_save_identity()),
		"the blocked bootstrap fails")
	assert_eq(main.state, in_memory_colony,
		"the failed bootstrap preserves the in-memory colony")
	assert_true(main.has_persistable_colony(),
		"the failed bootstrap leaves a persistable colony in memory")

	_remove_user_lock()


## The Delete Save confirmation binds to the save it warned about and then
## removes it. Under a foreign lock nothing is deleted.
func _delete_save_cancels_under_a_foreign_lock() -> void:
	print("")
	print("--- delete save cancels under a foreign lock (issue #608) ---")
	_reset_session("bottom")
	if not _write_fixture_save(104):
		return
	var save_before := read_user_text(SAVE_PATH)
	assert_true(write_foreign_save_lock(),
		"fixture: a foreign lock is on disk")

	main._confirm_delete_save()

	assert_true(_events_mention("another Windowstead instance"),
		"the blocked delete names the other instance")
	assert_eq(read_user_text(SAVE_PATH), save_before,
		"the blocked delete leaves the save byte-identical")
	assert_true(FileAccess.file_exists(SAVE_PATH),
		"the blocked delete leaves the save on disk")


## The Restore Backup confirmation validates the backup and then overwrites
## the live save. Under a foreign lock neither happens.
func _restore_backup_cancels_under_a_foreign_lock() -> void:
	print("")
	print("--- restore backup cancels under a foreign lock (issue #608) ---")
	_reset_session("bottom")
	if not _write_fixture_save(105):
		return
	var backup_path: String = game_state.backup_save()
	if not assert_true(not backup_path.is_empty(), "fixture: a backup exists"):
		return
	if not _write_fixture_save(105):
		return
	var save_before := read_user_text(SAVE_PATH)
	main.state = _previous_colony_save(106)
	main.game_active = true
	assert_true(main.has_persistable_colony(),
		"fixture: the blocked restore has a colony that could flush")
	assert_true(write_foreign_save_lock(),
		"fixture: a foreign lock is on disk")

	main._confirm_restore_backup()

	assert_true(_events_mention("another Windowstead instance"),
		"the blocked restore names the other instance")
	assert_eq(read_user_text(SAVE_PATH), save_before,
		"the blocked restore leaves the save byte-identical")
	assert_false(_events_mention("Save restored"),
		"the blocked restore never reports success")
	assert_true(main._reset_gate_blocked,
		"the lock-blocked restore latches persist off")
	_remove_user_lock()
	main.persist(true)
	assert_eq(read_user_text(SAVE_PATH), save_before,
		"the later flush cannot overwrite the other instance's save")


## Issue #618 review: settings writes take the save lock like every other
## writer of a recovery destination, so a live Windows settings replacement
## cannot be mistaken for a crashed write by another instance's sweep.
func _save_settings_refuses_under_a_foreign_lock() -> void:
	print("")
	print("--- save_settings refuses under a foreign lock (issue #618 review) ---")
	_reset_session("bottom")
	if not _write_fixture_save(601):
		return
	assert_true(game_state.save_settings({"dock_anchor": "bottom", "tick_speed": 0}),
		"fixture: settings written before the foreign lock")
	var settings_before := read_user_text(GameState.SETTINGS_PATH)
	assert_true(write_foreign_save_lock(),
		"fixture: a foreign lock is on disk")
	assert_false(game_state.save_settings({"dock_anchor": "right", "tick_speed": 1}),
		"settings write refuses under a foreign lock")
	assert_eq(read_user_text(GameState.SETTINGS_PATH), settings_before,
		"the refused settings write leaves the file byte-identical")
	_remove_user_lock()


## Issue #618 review (game_state.gd): elapsed time must never reclaim a live
## in-flight writer. A lock whose owner pid is alive keeps the save blocked
## however old its timestamp reads, and the save stays byte-identical.


func _stale_restore_confirmation_cannot_replace_newer_save() -> void:
	print("")
	print("--- a stale restore confirmation cannot replace a newer save ---")
	_reset_session("bottom")
	if not _write_fixture_save(210):
		return
	var autoload_state := _autoload_game_state()
	assert_true(not autoload_state.backup_save().is_empty(),
		"fixture: a restore backup exists")
	main._on_restore_backup_pressed()
	assert_true(main.restore_confirm_panel.visible,
		"fixture: the restore confirmation opened")
	var other = load("res://scripts/game_state.gd").new()
	assert_false(other.load_game().is_empty(),
		"fixture: the other instance loads the warned save")
	assert_true(other.save_game(_previous_colony_save(211)),
		"fixture: the other instance writes a newer save")
	var newer_text := read_user_text(SAVE_PATH)
	main._confirm_restore_backup()
	assert_eq(read_user_text(SAVE_PATH), newer_text,
		"the stale confirmation leaves the newer save byte-identical")
	assert_true(_events_mention("save changed while the confirmation was open"),
		"the stale confirmation explains why nothing was restored")
	assert_true(main._reset_gate_blocked,
		"the stale confirmation latches persist off")
	other.free()


func _an_old_timestamp_never_reclaims_a_live_owner() -> void:
	print("")
	print("--- an old timestamp never reclaims a live owner (issue #618 review) ---")
	_reset_session("bottom")
	if not _write_fixture_save(120):
		return
	var save_before := read_user_text(SAVE_PATH)
	# An hour-old owner timestamp, but the owner pid is alive: the probe says
	# fresh, so the write is refused and the lock is untouched.
	assert_true(write_foreign_save_lock(3600.0),
		"fixture: an old-timestamp foreign lock is on disk")
	assert_false(game_state.save_game(_previous_colony_save(121)),
		"the write refuses under a live owner however old the timestamp reads")
	assert_eq(read_user_text(SAVE_PATH), save_before,
		"the refused write leaves the save byte-identical")
	assert_true(_user_lock_exists(),
		"the live foreign lock is untouched")
	_remove_user_lock()


## A lock whose owner process is gone is claimed by the next writer: the dead
## owner file goes, the save proceeds, and nothing is left behind.
func _a_dead_owner_lock_is_claimed() -> void:
	print("")
	print("--- a dead owner's lock is claimed (issue #618 review) ---")
	_reset_session("bottom")
	if not _write_fixture_save(122):
		return
	assert_true(write_foreign_save_lock(120.0, _fixture_dead_pid()),
		"fixture: an abandoned foreign lock is on disk")
	assert_true(game_state.save_game(_previous_colony_save(123)),
		"the write proceeds under a dead owner's lock")
	assert_eq(int(game_state.load_game().get("tick", -1)), 123,
		"the write after the claimed lock landed")
	assert_false(_user_lock_exists(),
		"the claimed lock leaves nothing behind")


func _stale_loaded_colony_cannot_overwrite_a_newer_save() -> void:
	print("")
	print("--- a stale loaded colony cannot overwrite a newer save (issue #608 review) ---")
	_reset_session("bottom")
	var seed = load("res://scripts/game_state.gd").new()
	assert_true(seed.save_game(_previous_colony_save(150)),
		"fixture: a separate instance writes the initial save")
	seed.free()
	var first = load("res://scripts/game_state.gd").new()
	var second = load("res://scripts/game_state.gd").new()
	assert_false(first.load_game().is_empty(),
		"fixture: the first instance loads the initial save")
	assert_false(second.load_game().is_empty(),
		"fixture: the second instance loads the same save")
	assert_true(second.save_game(_previous_colony_save(151)),
		"the second instance saves its newer colony")
	var newer_text := read_user_text(SAVE_PATH)

	assert_false(first.save_game(_previous_colony_save(152)),
		"the stale instance cannot overwrite the newer save")
	assert_eq(read_user_text(SAVE_PATH), newer_text,
		"the refused stale write leaves the newer save byte-identical")
	assert_true(second.save_game(_previous_colony_save(153)),
		"the writer can save again after its own successful write")
	first.free()
	second.free()


func _unbound_writer_cannot_overwrite_a_readable_save() -> void:
	print("")
	print("--- an unbound writer cannot replace a readable live save ---")
	_reset_session("bottom")
	var seed = load("res://scripts/game_state.gd").new()
	assert_true(seed.save_game(_previous_colony_save(147)),
		"fixture: the seed writes the live save")
	seed.free()
	var before := read_user_text(SAVE_PATH)
	var fresh = load("res://scripts/game_state.gd").new()
	assert_false(fresh.save_game(_previous_colony_save(148)),
		"a fresh unbound writer is refused")
	assert_eq(read_user_text(SAVE_PATH), before,
		"the refused unbound write leaves the live save intact")
	fresh.free()


func _explicit_live_path_cannot_overwrite_a_newer_save() -> void:
	print("")
	print("--- an explicit live path cannot overwrite a newer save ---")
	_reset_session("bottom")
	var seed = load("res://scripts/game_state.gd").new()
	assert_true(seed.save_game(_previous_colony_save(154), SAVE_PATH),
		"fixture: the seed writes through the explicit live path")
	seed.free()
	var first = load("res://scripts/game_state.gd").new()
	var second = load("res://scripts/game_state.gd").new()
	var alias_path := ProjectSettings.globalize_path(SAVE_PATH)
	assert_false(first.load_game(alias_path).is_empty(),
		"fixture: the first instance loads the absolute live-path alias")
	assert_false(second.load_game(SAVE_PATH).is_empty(),
		"fixture: the second instance loads the explicit live path")
	assert_true(second.save_game(_previous_colony_save(155), SAVE_PATH),
		"the second explicit-path writer saves")
	var newer_text := read_user_text(SAVE_PATH)
	assert_false(first.save_game(_previous_colony_save(156), alias_path),
		"the stale absolute-path writer is refused")
	assert_eq(read_user_text(SAVE_PATH), newer_text,
		"the refused explicit-path write leaves the newer save intact")
	first.free()
	second.free()


func _empty_identity_never_authorizes_a_write() -> void:
	print("")
	print("--- an unverifiable live identity fails closed ---")
	var probe_script := GDScript.new()
	probe_script.source_code = """
extends "res://scripts/game_state.gd"
var writes := 0
var live_present := true
func has_live_save() -> bool:
	return live_present
func live_save_identity() -> String:
	return ""
func has_restore_undo() -> bool:
	return true
func _write_text_file(_path: String, _payload: String) -> bool:
	writes += 1
	return true
"""
	assert_eq(probe_script.reload(), OK, "fixture: the unverifiable-state probe compiles")
	var probe = probe_script.new()
	probe.use_local_storage = false
	assert_false(probe._save_game_impl(_previous_colony_save(157), SAVE_PATH),
		"an unreadable live identity refuses a save")
	assert_eq(probe.writes, 0, "the refused save never reaches the writer")
	assert_false(probe.bind_reset_identity(""),
		"an empty expected identity cannot bind over a live save")
	probe._pending_load_identity = ""
	probe._pending_load_identity_valid = true
	assert_false(probe.confirm_loaded_save(),
		"an unreadable current save rejects an empty pending identity")
	probe.live_present = false
	probe._pending_load_identity = ""
	probe._pending_load_identity_valid = true
	assert_false(probe.confirm_loaded_save(),
		"an absent live save rejects an empty pending identity")
	assert_true(probe._restore_identity_changed("user://windowstead-undo.save"),
		"restore refuses when the live identity cannot be read")
	probe.free()


func _blocked_persist_keeps_the_colony_open() -> void:
	print("")
	print("--- a refused persist keeps the colony open ---")
	_reset_session("bottom")
	var probe = load("res://tests/startup_exit_probe.gd").new()
	probe.state = _previous_colony_save(158)
	probe.game_active = true
	probe._reset_gate_blocked = true
	probe._settings_save_pending = false
	probe.exit_game()
	assert_false(probe.quit_requested,
		"a refused persist keeps the Exit path from quitting")
	probe.free()


func _bootstrap_reports_refused_persist_without_overwrite() -> void:
	print("")
	print("--- bootstrap reports a refused persist without overwriting ---")
	_reset_session("bottom")
	if not _write_fixture_save(170):
		return
	var autoload_state := _autoload_game_state()
	var replacement := _previous_colony_save(171)
	assert_true(game_state.save_game(replacement),
		"fixture: another instance writes a replacement")
	var replacement_text := read_user_text(SAVE_PATH)
	write_user_text(USER_UNDO_PATH, replacement_text)
	autoload_state._restore_pending = true
	assert_false(main.bootstrap_state(),
		"bootstrap returns false when the identity guard refuses its write")
	assert_eq(read_user_text(SAVE_PATH), replacement_text,
		"the refused bootstrap leaves the replacement byte-identical")
	assert_true(main._reset_gate_blocked,
		"the refused bootstrap latches persist off")
	assert_true(autoload_state.restore_is_pending(),
		"the refused bootstrap preserves restore bookkeeping")
	assert_eq(read_user_text(USER_UNDO_PATH), replacement_text,
		"the refused bootstrap preserves the undo slot")


func _rejected_load_keeps_running_colony_identity() -> void:
	print("")
	print("--- a compatibility-rejected load keeps the running colony identity ---")
	_reset_session("bottom")
	if not _write_fixture_save(160):
		return
	assert_true(main.load_saved_game(), "fixture: the running colony loads")
	var incompatible := _previous_colony_save(161)
	incompatible["tiles"] = _tiles(100)
	var validation: Dictionary = game_state.validate_save_schema(incompatible)
	assert_true(bool(validation.get("valid", false)),
		"fixture: the replacement is schema-valid")
	assert_false(main.is_save_compatible(incompatible),
		"fixture: the replacement fails the layout compatibility gate")
	assert_true(game_state.save_game(incompatible),
		"fixture: another instance writes the incompatible save")
	var rejected_text := read_user_text(SAVE_PATH)
	assert_false(main.load_saved_game(),
		"the incompatible load is rejected")
	assert_eq(read_user_text(SAVE_PATH), rejected_text,
		"the rejected load leaves the replacement intact")
	var autoload_state := _autoload_game_state()
	assert_false(autoload_state.save_game(_previous_colony_save(160)),
		"the old running colony cannot overwrite the rejected save")
	assert_eq(read_user_text(SAVE_PATH), rejected_text,
		"the refused post-rejection save leaves the replacement intact")
	autoload_state._save_identity_bound = false
	autoload_state._save_identity = ""
	assert_false(main.load_saved_game(),
		"an unbound rejection is also refused")
	assert_false(autoload_state.save_game(_previous_colony_save(160)),
		"an unbound rejected colony cannot claim the replacement identity")
	assert_eq(read_user_text(SAVE_PATH), rejected_text,
		"the unbound rejection leaves the replacement intact")


func _stale_loaded_colony_cannot_recreate_a_deleted_save() -> void:
	print("")
	print("--- a stale loaded colony cannot recreate a deleted save ---")
	_reset_session("bottom")
	var seed = load("res://scripts/game_state.gd").new()
	assert_true(seed.save_game(_previous_colony_save(175)),
		"fixture: a separate instance writes the initial save")
	seed.free()
	var first = load("res://scripts/game_state.gd").new()
	var second = load("res://scripts/game_state.gd").new()
	assert_false(first.load_game().is_empty(),
		"fixture: the first instance loads the initial save")
	assert_false(second.load_game().is_empty(),
		"fixture: the second instance loads the initial save")
	assert_true(second.delete_live_save(second.live_save_identity()),
		"the second instance deletes the live save")
	assert_false(FileAccess.file_exists(SAVE_PATH),
		"fixture: the live save is absent after deletion")
	assert_false(first.save_game(_previous_colony_save(176)),
		"the stale instance cannot recreate an externally deleted save")
	assert_false(FileAccess.file_exists(SAVE_PATH),
		"the refused stale write leaves the live save absent")
	first.free()
	second.free()


func _undo_refuses_a_newer_cross_process_save() -> void:
	print("")
	print("--- undo refuses a newer cross-process save ---")
	_reset_session("bottom")
	if not _write_fixture_save(180):
		return
	var autoload_state := _autoload_game_state()
	assert_true(not autoload_state.backup_save().is_empty(),
		"fixture: a backup exists for restore")
	assert_true(autoload_state.save_game(_previous_colony_save(181)),
		"fixture: the live colony advances before restore")
	assert_true(not autoload_state.restore_backup().is_empty(),
		"fixture: restore lands and arms undo")
	var other = load("res://scripts/game_state.gd").new()
	assert_false(other.load_game().is_empty(),
		"fixture: the other instance loads the restored save")
	assert_true(other.save_game(_previous_colony_save(182)),
		"fixture: another instance writes after restore")
	var newer_text := read_user_text(SAVE_PATH)
	assert_eq(autoload_state.undo_restore_backup(), "",
		"undo refuses to replace the newer save")
	assert_eq(read_user_text(SAVE_PATH), newer_text,
		"the refused undo leaves the newer save byte-identical")
	assert_true(autoload_state.has_restore_undo(),
		"the refused undo preserves its recovery slot")
	other.free()


func _manual_snapshot_undo_refuses_a_newer_cross_process_save() -> void:
	print("")
	print("--- a manual snapshot undo refuses a newer cross-process save ---")
	_reset_session("bottom")
	if not _write_fixture_save(190):
		return
	var autoload_state := _autoload_game_state()
	assert_true(not autoload_state.snapshot_for_restore().is_empty(),
		"fixture: a manual undo snapshot exists")
	var other = load("res://scripts/game_state.gd").new()
	assert_false(other.load_game().is_empty(),
		"fixture: the other instance loads the snapshot save")
	assert_true(other.save_game(_previous_colony_save(191)),
		"fixture: another instance writes after the snapshot")
	var newer_text := read_user_text(SAVE_PATH)
	assert_eq(autoload_state.undo_restore_backup(), "",
		"manual snapshot undo refuses a newer live save")
	assert_eq(read_user_text(SAVE_PATH), newer_text,
		"the refused manual undo leaves the newer save byte-identical")
	assert_true(autoload_state.has_restore_undo(),
		"the refused manual undo preserves its recovery slot")
	other.free()


func _restart_undo_refuses_a_newer_cross_process_save() -> void:
	print("")
	print("--- a fresh instance undo refuses a newer cross-process save ---")
	_reset_session("bottom")
	if not _write_fixture_save(200):
		return
	var autoload_state := _autoload_game_state()
	assert_true(not autoload_state.snapshot_for_restore().is_empty(),
		"fixture: a persistent undo snapshot exists")
	var fresh = load("res://scripts/game_state.gd").new()
	assert_false(fresh.load_game().is_empty(),
		"fixture: a fresh instance loads the current save")
	var other = load("res://scripts/game_state.gd").new()
	assert_false(other.load_game().is_empty(),
		"fixture: the other instance loads before writing")
	assert_true(other.save_game(_previous_colony_save(201)),
		"fixture: another instance writes after the snapshot")
	var newer_text := read_user_text(SAVE_PATH)
	assert_eq(fresh.undo_restore_backup(), "",
		"persistent metadata refuses undo over the newer save")
	assert_eq(read_user_text(SAVE_PATH), newer_text,
		"the refused restart undo leaves the newer save byte-identical")
	assert_true(fresh.has_restore_undo(),
		"the refused restart undo preserves its recovery slot")
	fresh.free()
	other.free()


func _restart_undo_allows_matching_persistent_identity() -> void:
	print("")
	print("--- a fresh instance undo allows a matching persistent identity ---")
	_reset_session("bottom")
	if not _write_fixture_save(202):
		return
	var autoload_state := _autoload_game_state()
	assert_true(not autoload_state.snapshot_for_restore().is_empty(),
		"fixture: a persistent undo snapshot exists")
	var fresh = load("res://scripts/game_state.gd").new()
	assert_false(fresh.load_game().is_empty(),
		"fixture: a fresh instance loads the matching save")
	assert_eq(fresh.undo_restore_backup(), GameStateScript.UNDO_SAVE_PATH,
		"matching persistent metadata allows recovery")
	assert_eq(int(fresh.load_game().get("tick", -1)), 202,
		"the recovered save is loadable")
	assert_false(FileAccess.file_exists(GameStateScript.UNDO_IDENTITY_PATH),
		"consuming the recovery slot removes its metadata")
	fresh.free()


## Issue #618 review (the replacement-directory race): a second stale breaker
## that inspected the same abandoned lock must never remove a replacement
## directory a new owner won in the meantime. Acting on its earlier
## inspection, the second breaker claims the directory the first breaker now
## holds, finds the first breaker's owner file, and gives the lock up — the
## directory and its owner file are never removed.


func _legacy_undo_slot_uses_capture_identity() -> void:
	print("")
	print("--- a legacy undo slot uses its capture identity ---")
	_reset_session("bottom")
	if not _write_fixture_save(202):
		return
	var autoload_state := _autoload_game_state()
	assert_true(not autoload_state.snapshot_for_restore().is_empty(),
		"fixture: a legacy undo slot is created")
	assert_eq(DirAccess.remove_absolute(ProjectSettings.globalize_path(
			GameStateScript.UNDO_IDENTITY_PATH)), OK,
		"fixture: the sidecar is removed to simulate a legacy slot")
	assert_eq(autoload_state.undo_restore_backup(), GameStateScript.UNDO_SAVE_PATH,
		"legacy undo proceeds when the capture matches the live save")
	assert_eq(int(autoload_state.load_game().get("tick", -1)), 202,
		"legacy undo restores the captured colony")


func _external_delete_after_restore_does_not_resurrect_undo() -> void:
	print("")
	print("--- external deletion after restore does not resurrect undo ---")
	_reset_session("bottom")
	if not _write_fixture_save(203):
		return
	var autoload_state := _autoload_game_state()
	var backup: String = autoload_state.backup_save()
	assert_true(not backup.is_empty(), "fixture: a restore backup exists")
	assert_true(autoload_state.save_game(_previous_colony_save(204)),
		"fixture: the live colony advances after backup")
	assert_true(not autoload_state.restore_backup(backup).is_empty(),
		"fixture: the restore lands and arms undo")
	assert_eq(DirAccess.remove_absolute(ProjectSettings.globalize_path(SAVE_PATH)), OK,
		"fixture: another actor removes the live save outside Delete Save")
	assert_false(FileAccess.file_exists(SAVE_PATH),
		"fixture: the live save is absent before undo")
	assert_eq(autoload_state.undo_restore_backup(), "",
		"undo refuses to resurrect an externally deleted post-restore save")
	assert_false(FileAccess.file_exists(SAVE_PATH),
		"the refused undo leaves the live save absent")
	assert_true(autoload_state.has_restore_undo(),
		"the refused undo preserves its recovery slot")
	autoload_state.clear_restore_undo()


func _remaining_staging_slot_does_not_inherit_consumed_identity() -> void:
	print("")
	print("--- a remaining staging slot does not inherit consumed identity ---")
	_reset_session("bottom")
	if not _write_fixture_save(220):
		return
	var autoload_state := _autoload_game_state()
	var backup: String = autoload_state.backup_save()
	assert_true(not backup.is_empty(), "fixture: the fresh restore backup exists")
	write_user_text(String(autoload_state.UNDO_STAGE_PATH),
		JSON.stringify(_previous_colony_save(222)))
	assert_eq(DirAccess.remove_absolute(ProjectSettings.globalize_path(SAVE_PATH)), OK,
		"fixture: the live save is absent for an unarmed restore")
	assert_true(not autoload_state.restore_backup().is_empty(),
		"fixture: the unarmed restore lands")
	assert_true(FileAccess.file_exists(String(autoload_state.UNDO_STAGE_PATH)),
		"fixture: foreign staging survives the unarmed restore")
	assert_true(not autoload_state.snapshot_for_restore().is_empty(),
		"fixture: a fresh undo slot is created")
	autoload_state._restore_metadata_remove_hook = func() -> bool: return false
	assert_eq(autoload_state.undo_restore_backup(), "",
		"failed metadata cleanup consumes no recovery slot")
	assert_true(FileAccess.file_exists(String(autoload_state.UNDO_SAVE_PATH)),
		"the fresh undo slot survives the failed cleanup")
	assert_true(autoload_state._restore_metadata_invalid,
		"failed metadata removal latches the current identity guard off")
	var fresh := GameStateScript.new()
	fresh.use_local_storage = false
	assert_false(fresh.load_game().is_empty(), "a fresh instance loads the unchanged live save")
	assert_eq(fresh.undo_restore_backup(), GameStateScript.UNDO_SAVE_PATH,
		"a fresh instance can safely retry the first undo")
	assert_eq(fresh.undo_restore_backup(), "",
		"a fresh instance cannot reuse stale metadata for the second undo")
	assert_eq(int(fresh.load_game().get("tick", -1)), 220,
		"the stale second undo leaves the fresh restore intact")
	assert_true(FileAccess.file_exists(String(fresh.UNDO_STAGE_PATH)),
		"the refused second undo preserves foreign staging")
	fresh.clear_restore_undo()
	fresh.free()
	autoload_state._restore_metadata_remove_hook = Callable(autoload_state,
		"_remove_restore_identity_metadata_impl")
	autoload_state.clear_restore_undo()


func _staged_undo_recovers_when_the_live_save_is_absent() -> void:
	print("")
	print("--- stage-only undo recovers when the live save is absent (issue #618 review) ---")
	_reset_session("bottom")
	if not _write_fixture_save(230):
		return
	var autoload_state := _autoload_game_state()
	assert_true(not autoload_state.backup_save().is_empty(),
		"fixture: a restore backup exists")
	assert_true(autoload_state.save_game(_previous_colony_save(231)),
		"fixture: the live colony advances before the restore")
	var live_tmp := GameStateScript._copy_tmp_path(SAVE_PATH)
	var previous_rename: Callable = autoload_state._rename_hook
	autoload_state._rename_hook = func(from_path: String, to_path: String) -> int:
		if from_path == live_tmp and to_path == SAVE_PATH:
			return ERR_FILE_CANT_WRITE
		return autoload_state._rename_file(from_path, to_path)
	assert_eq(autoload_state.restore_backup(), "",
		"fixture: the restore fails when the live replace fails")
	autoload_state._rename_hook = previous_rename
	assert_true(FileAccess.file_exists(String(autoload_state.UNDO_STAGE_PATH)),
		"fixture: the failed restore keeps its staging capture")
	assert_eq(DirAccess.remove_absolute(ProjectSettings.globalize_path(SAVE_PATH)), OK,
		"fixture: another actor removes the live save outside Delete Save")
	assert_eq(autoload_state.undo_restore_backup(),
		String(autoload_state.UNDO_STAGE_PATH),
		"stage-only undo proceeds with no live save and a nonempty capture identity")
	assert_eq(int(autoload_state.load_game().get("tick", -1)), 231,
		"the recovered save is the failed restore's pre-restore capture")
	autoload_state.clear_restore_undo()


func _staged_reapply_refuses_over_a_replacement_save() -> void:
	print("")
	print("--- staged reapply refuses over a replacement save (issue #618 review) ---")
	_reset_session("bottom")
	if not _write_fixture_save(233):
		return
	var autoload_state := _autoload_game_state()
	assert_true(not autoload_state.backup_save().is_empty(),
		"fixture: a restore backup exists")
	assert_true(autoload_state.save_game(_previous_colony_save(234)),
		"fixture: the live colony advances before the restore")
	var live_tmp := GameStateScript._copy_tmp_path(SAVE_PATH)
	var previous_rename: Callable = autoload_state._rename_hook
	autoload_state._rename_hook = func(from_path: String, to_path: String) -> int:
		if from_path == live_tmp and to_path == SAVE_PATH:
			return ERR_FILE_CANT_WRITE
		return autoload_state._rename_file(from_path, to_path)
	assert_eq(autoload_state.restore_backup(), "",
		"fixture: the restore fails when the live replace fails")
	autoload_state._rename_hook = previous_rename
	assert_true(autoload_state.save_game(_previous_colony_save(235)),
		"fixture: another write replaces the live save")
	var replacement_text := read_user_text(SAVE_PATH)
	assert_eq(autoload_state.reapply_failed_restore_capture(), "",
		"the identity comparison still refuses a capture over a replacement")
	assert_eq(read_user_text(SAVE_PATH), replacement_text,
		"the refused reapply leaves the replacement byte-identical")
	autoload_state.clear_restore_undo()


func _failed_undo_copy_keeps_identity_metadata_for_a_retry() -> void:
	print("")
	print("--- a failed undo copy keeps its identity metadata for a retry (issue #618 review) ---")
	_reset_session("bottom")
	if not _write_fixture_save(240):
		return
	var autoload_state := _autoload_game_state()
	assert_true(not autoload_state.backup_save().is_empty(),
		"fixture: a restore backup exists")
	assert_true(autoload_state.save_game(_previous_colony_save(241)),
		"fixture: the live colony advances before the restore")
	assert_true(not autoload_state.restore_backup().is_empty(),
		"fixture: the restore lands and arms undo")
	var save_before := read_user_text(SAVE_PATH)
	var live_tmp := GameStateScript._copy_tmp_path(SAVE_PATH)
	var previous_rename: Callable = autoload_state._rename_hook
	autoload_state._rename_hook = func(from_path: String, to_path: String) -> int:
		if from_path == live_tmp and to_path == SAVE_PATH:
			return ERR_FILE_CANT_WRITE
		return autoload_state._rename_file(from_path, to_path)
	assert_eq(autoload_state.undo_restore_backup(), "",
		"the undo reports failure when the copy over the live save fails")
	autoload_state._rename_hook = previous_rename
	assert_eq(read_user_text(SAVE_PATH), save_before,
		"the failed undo leaves the live save byte-identical")
	assert_true(FileAccess.file_exists(GameStateScript.UNDO_IDENTITY_PATH),
		"the failed undo keeps its identity metadata for a retry")
	assert_true(FileAccess.file_exists(String(autoload_state.UNDO_SAVE_PATH)),
		"the failed undo preserves its recovery slot")
	assert_false(autoload_state._restore_metadata_invalid,
		"the failed undo does not latch the identity guard off")
	var fresh = GameStateScript.new()
	fresh.use_local_storage = false
	assert_false(fresh.load_game().is_empty(),
		"fixture: a fresh instance loads the unchanged live save")
	assert_eq(fresh.undo_restore_backup(), String(fresh.UNDO_SAVE_PATH),
		"a fresh instance retries the undo past the failed copy")
	assert_eq(int(fresh.load_game().get("tick", -1)), 241,
		"the retried undo recovers the pre-restore capture")
	fresh.free()


func _failed_reapply_copy_keeps_identity_metadata_for_a_retry() -> void:
	print("")
	print("--- a failed reapply copy keeps its identity metadata for a retry (issue #618 review) ---")
	_reset_session("bottom")
	if not _write_fixture_save(250):
		return
	var autoload_state := _autoload_game_state()
	assert_true(not autoload_state.backup_save().is_empty(),
		"fixture: a restore backup exists")
	assert_true(autoload_state.save_game(_previous_colony_save(251)),
		"fixture: the live colony advances before the restore")
	var live_tmp := GameStateScript._copy_tmp_path(SAVE_PATH)
	var previous_rename: Callable = autoload_state._rename_hook
	autoload_state._rename_hook = func(from_path: String, to_path: String) -> int:
		if from_path == live_tmp and to_path == SAVE_PATH:
			return ERR_FILE_CANT_WRITE
		return autoload_state._rename_file(from_path, to_path)
	assert_eq(autoload_state.restore_backup(), "",
		"fixture: the restore fails when the live replace fails")
	assert_eq(DirAccess.remove_absolute(ProjectSettings.globalize_path(SAVE_PATH)), OK,
		"fixture: another actor removes the live save outside Delete Save")
	assert_eq(autoload_state.reapply_failed_restore_capture(), "",
		"the reapply reports failure when the copy over the live save fails")
	autoload_state._rename_hook = previous_rename
	assert_true(FileAccess.file_exists(GameStateScript.UNDO_IDENTITY_PATH),
		"the failed reapply keeps its identity metadata for a retry")
	assert_true(FileAccess.file_exists(String(autoload_state.UNDO_STAGE_PATH)),
		"the failed reapply preserves its staging capture")
	var fresh = GameStateScript.new()
	fresh.use_local_storage = false
	assert_eq(fresh.reapply_failed_restore_capture(), String(fresh.UNDO_STAGE_PATH),
		"a fresh instance retries the reapply past the failed copy")
	assert_eq(int(fresh.load_game().get("tick", -1)), 251,
		"the retried reapply recovers the pre-restore capture")
	fresh.free()


func _failed_metadata_rewrite_stays_closed_for_staged_retry() -> void:
	print("")
	print("--- a failed metadata rewrite stays closed for a staged retry ---")
	_reset_session("bottom")
	if not _write_fixture_save(260):
		return
	var autoload_state := _autoload_game_state()
	assert_true(not autoload_state.backup_save().is_empty(),
		"fixture: a restore backup exists")
	assert_true(autoload_state.save_game(_previous_colony_save(261)),
		"fixture: the live colony advances before the restore")
	var live_tmp := GameStateScript._copy_tmp_path(SAVE_PATH)
	var previous_rename: Callable = autoload_state._rename_hook
	autoload_state._rename_hook = func(from_path: String, to_path: String) -> int:
		if from_path == live_tmp and to_path == SAVE_PATH:
			return ERR_FILE_CANT_WRITE
		return autoload_state._rename_file(from_path, to_path)
	assert_eq(autoload_state.restore_backup(), "",
		"fixture: the restore fails when the live replace fails")
	autoload_state._rename_hook = previous_rename
	assert_eq(DirAccess.remove_absolute(ProjectSettings.globalize_path(SAVE_PATH)), OK,
		"fixture: the live save is absent for staged recovery")
	var metadata_tmp := GameStateScript._copy_tmp_path(GameStateScript.UNDO_IDENTITY_PATH) + ".write"
	var previous_copy_write: Callable = autoload_state._copy_write_hook
	autoload_state._copy_write_hook = func(tmp_path: String, content: String) -> bool:
		if tmp_path == live_tmp or tmp_path.begins_with(metadata_tmp):
			return false
		return autoload_state._copy_write_impl(tmp_path, content)
	assert_eq(autoload_state.reapply_failed_restore_capture(), "",
		"the reapply fails when both the copy and metadata rewrite fail")
	autoload_state._copy_write_hook = previous_copy_write
	assert_true(autoload_state._restore_metadata_invalid,
		"the failed metadata rewrite latches the identity guard")
	assert_false(FileAccess.file_exists(GameStateScript.UNDO_IDENTITY_PATH),
		"the failed metadata rewrite leaves no usable sidecar")
	assert_true(FileAccess.file_exists(String(autoload_state.UNDO_STAGE_PATH)),
		"the failed reapply preserves its staging capture")
	assert_eq(autoload_state.reapply_failed_restore_capture(), "",
		"the invalid metadata latch refuses the missing-live retry")
	assert_false(FileAccess.file_exists(SAVE_PATH),
		"the refused retry does not recreate the live save")
	assert_true(FileAccess.file_exists(String(autoload_state.UNDO_STAGE_PATH)),
		"the refused retry preserves the staging capture")
	autoload_state.clear_restore_undo()


## Issue #618 review: the restore identity sidecar must name the replacement
## live save BEFORE the live save is replaced, so a process that dies between
## the live replacement and restore_backup()'s post-restore update cannot
## strand the staged capture. Running the locked section directly simulates
## that interruption: no post-restore metadata update ever runs.
func _interrupted_restore_keeps_replacement_identity_for_undo() -> void:
	print("")
	print("--- an interrupted restore keeps the replacement identity for undo (issue #618 review) ---")
	_reset_session("bottom")
	if not _write_fixture_save(270):
		return
	var autoload_state := _autoload_game_state()
	assert_true(not autoload_state.backup_save().is_empty(),
		"fixture: a restore backup exists")
	assert_true(autoload_state.save_game(_previous_colony_save(271)),
		"fixture: the live colony advances before the restore")
	var restored: String = autoload_state._restore_backup_locked()
	assert_true(not restored.is_empty(), "fixture: the restore lands")
	assert_true(FileAccess.file_exists(GameStateScript.UNDO_IDENTITY_PATH),
		"the interrupted restore leaves the identity sidecar on disk")
	var fresh = GameStateScript.new()
	fresh.use_local_storage = false
	assert_false(fresh.load_game().is_empty(),
		"fixture: a fresh instance loads the restored save")
	assert_eq(fresh.undo_restore_backup(), GameStateScript.UNDO_SAVE_PATH,
		"a fresh instance undo recovers the pre-restore capture")
	assert_eq(int(fresh.load_game().get("tick", -1)), 271,
		"the recovered save is the pre-restore colony")
	fresh.free()
	autoload_state.clear_restore_undo()


## The same interruption across the failed-promotion branch: the staging
## capture survives in the staging slot, and the sidecar must still name the
## replacement live save so a fresh instance can apply it.
func _interrupted_restore_with_failed_promotion_keeps_identity_for_undo() -> void:
	print("")
	print("--- an interrupted restore with a failed promotion keeps its identity for undo (issue #618 review) ---")
	_reset_session("bottom")
	if not _write_fixture_save(280):
		return
	var autoload_state := _autoload_game_state()
	assert_true(not autoload_state.backup_save().is_empty(),
		"fixture: a restore backup exists")
	assert_true(autoload_state.save_game(_previous_colony_save(281)),
		"fixture: the live colony advances before the restore")
	var previous_rename: Callable = autoload_state._rename_hook
	autoload_state._rename_hook = func(from_path: String, to_path: String) -> int:
		if to_path == GameStateScript.UNDO_SAVE_PATH:
			return ERR_FILE_CANT_WRITE
		return autoload_state._rename_file(from_path, to_path)
	var restored: String = autoload_state._restore_backup_locked()
	autoload_state._rename_hook = previous_rename
	assert_true(not restored.is_empty(),
		"fixture: the restore lands despite the failed promotion")
	assert_true(FileAccess.file_exists(String(autoload_state.UNDO_STAGE_PATH)),
		"fixture: the failed promotion keeps the staging capture")
	assert_true(FileAccess.file_exists(GameStateScript.UNDO_IDENTITY_PATH),
		"the identity sidecar survives the failed promotion")
	var fresh = GameStateScript.new()
	fresh.use_local_storage = false
	assert_false(fresh.load_game().is_empty(),
		"fixture: a fresh instance loads the restored save")
	assert_eq(fresh.undo_restore_backup(), GameStateScript.UNDO_STAGE_PATH,
		"a fresh instance undo recovers the staging capture")
	assert_eq(int(fresh.load_game().get("tick", -1)), 281,
		"the recovered save is the pre-restore colony")
	fresh.free()
	autoload_state.clear_restore_undo()


## Issue #618 review: an interrupted restore that never replaced the live
## save leaves the staged capture a duplicate of the live save while the
## sidecar already names the replacement. A fresh instance must complete
## that capture instead of refusing it, and an older undo slot must survive
## untouched.
func _interrupted_restore_before_the_replacement_completes_undo() -> void:
	print("")
	print("--- an interrupted restore before the live replacement completes undo (issue #618 review) ---")
	_reset_session("bottom")
	if not _write_fixture_save(300):
		return
	var autoload_state := _autoload_game_state()
	var backup: String = autoload_state.backup_save()
	assert_true(not backup.is_empty(),
		"fixture: a restore backup exists")
	assert_true(autoload_state.save_game(_previous_colony_save(301)),
		"fixture: the live colony advances before the restore")
	write_user_text(String(autoload_state.UNDO_SAVE_PATH),
		JSON.stringify(_previous_colony_save(299)))
	# The persisted state a crash between the sidecar write and the live
	# replacement leaves: the staging slot holds the live save and the
	# sidecar names the replacement identity over it.
	assert_true(autoload_state._copy_file(SAVE_PATH,
			String(autoload_state.UNDO_STAGE_PATH)),
		"fixture: the staging capture of the live save exists")
	var backup_identity := GameStateScript._save_identity_at(backup)
	assert_false(backup_identity.is_empty(),
		"fixture: the backup identity is readable")
	autoload_state._set_restore_identity(backup_identity, "stage")
	var live_text := read_user_text(SAVE_PATH)
	var fresh = GameStateScript.new()
	fresh.use_local_storage = false
	assert_false(fresh.load_game().is_empty(),
		"fixture: a fresh instance loads the unchanged live save")
	assert_eq(fresh.undo_restore_backup(), GameStateScript.UNDO_STAGE_PATH,
		"a fresh instance completes the interrupted restore's capture")
	assert_eq(read_user_text(SAVE_PATH), live_text,
		"the completed no-op undo leaves the live save byte-identical")
	assert_false(FileAccess.file_exists(String(fresh.UNDO_STAGE_PATH)),
		"the completed undo consumes the staging capture")
	assert_false(FileAccess.file_exists(GameStateScript.UNDO_IDENTITY_PATH),
		"the completed undo removes the sidecar")
	assert_false(FileAccess.file_exists(GameStateScript.UNDO_TXN_PATH),
		"the completed undo removes the transaction marker")
	assert_eq(read_user_text(String(fresh.UNDO_SAVE_PATH)),
		JSON.stringify(_previous_colony_save(299)),
		"the older undo slot stays byte-identical")
	fresh.free()
	autoload_state.clear_restore_undo()


## Issue #618 review (stage/sidecar window): a crash after the staging write
## but before the sidecar designation leaves the previous designation
## authoritative. The interrupted restore never replaced the live save, so its
## capture duplicates it; undo applies the previous designation's slot — the
## undo of the last completed restore — and the staged capture survives.
func _interrupted_restore_before_the_sidecar_write_keeps_the_prior_undo_target() -> void:
	print("")
	print("--- an interrupted restore before the sidecar write keeps the prior undo target (issue #618 review) ---")
	_reset_session("bottom")
	if not _write_fixture_save(340):
		return
	var autoload_state := _autoload_game_state()
	var backup: String = autoload_state.backup_save()
	assert_true(not backup.is_empty(),
		"fixture: a restore backup exists")
	assert_true(autoload_state.save_game(_previous_colony_save(341)),
		"fixture: the live colony advances before the completed restore")
	assert_true(not autoload_state.restore_backup(backup).is_empty(),
		"fixture: the completed restore lands and designates its undo slot")
	# The persisted state a crash between the staging write and the sidecar
	# designation leaves: the staging slot holds the live save, and the
	# sidecar still carries the completed restore's designation.
	assert_true(autoload_state._copy_file(SAVE_PATH,
			String(autoload_state.UNDO_STAGE_PATH)),
		"fixture: the interrupted restore's staging capture exists")
	var fresh = GameStateScript.new()
	fresh.use_local_storage = false
	assert_false(fresh.load_game().is_empty(),
		"fixture: a fresh instance loads the unchanged live save")
	assert_eq(fresh.undo_restore_backup(), GameStateScript.UNDO_SAVE_PATH,
		"undo applies the previous designation's undo slot")
	assert_eq(int(fresh.load_game().get("tick", -1)), 341,
		"the undo recovers the pre-restore colony")
	assert_eq(int(fresh.load_game(String(fresh.UNDO_STAGE_PATH)).get("tick", -1)), 340,
		"the interrupted restore's capture survives unconsumed")
	fresh.free()
	autoload_state.clear_restore_undo()


## Issue #618 review: a second restore must not destroy a capture the
## sidecar designates in the staging slot. It preserves that capture in the
## undo slot first; when the restore's own sidecar designation then fails —
## the crash window's persisted state, where a failed write keeps the
## previous sidecar — the restore aborts and the earlier restore is still
## undoable through the preserved capture.
func _second_restore_preserves_the_designated_stage_capture() -> void:
	print("")
	print("--- a second restore preserves the designated stage capture (issue #618 review) ---")
	_reset_session("bottom")
	if not _write_fixture_save(350):
		return
	var autoload_state := _autoload_game_state()
	assert_true(not autoload_state.backup_save().is_empty(),
		"fixture: a restore backup exists")
	assert_true(autoload_state.save_game(_previous_colony_save(351)),
		"fixture: the live colony advances before the first restore")
	# Build the promotion-failure pre-state through the real flow: the first
	# restore lands, its promotion fails, and the staging slot keeps the
	# pre-restore capture as its only copy while the sidecar designates it.
	var previous_rename: Callable = autoload_state._rename_hook
	autoload_state._rename_hook = func(from_path: String, to_path: String) -> int:
		if to_path == GameStateScript.UNDO_SAVE_PATH:
			return ERR_FILE_CANT_WRITE
		return autoload_state._rename_file(from_path, to_path)
	var first_restore: String = autoload_state._restore_backup_locked()
	autoload_state._rename_hook = previous_rename
	assert_true(not first_restore.is_empty(),
		"fixture: the first restore lands despite the failed promotion")
	assert_true(FileAccess.file_exists(String(autoload_state.UNDO_STAGE_PATH)),
		"fixture: the failed promotion keeps the staging capture")
	assert_false(FileAccess.file_exists(GameStateScript.UNDO_SAVE_PATH),
		"fixture: the undo slot is empty in the promotion-failure shape")
	assert_eq(autoload_state._restore_sidecar_capture_slot(), "stage",
		"fixture: the sidecar designates the staging slot")
	# The crash window's persisted state: the second restore's sidecar
	# designation write fails, so the previous sidecar — with the fix, the
	# preservation's "undo" designation — stays authoritative.
	var previous_copy_write: Callable = autoload_state._copy_write_hook
	autoload_state._copy_write_hook = func(tmp_path: String, content: String) -> bool:
		if content.find("\"capture\":\"stage\"") != -1:
			return false
		return autoload_state._copy_write_impl(tmp_path, content)
	assert_eq(autoload_state._restore_backup_locked(), "",
		"the second restore aborts when its sidecar designation write fails")
	autoload_state._copy_write_hook = previous_copy_write
	var fresh = GameStateScript.new()
	fresh.use_local_storage = false
	assert_false(fresh.load_game().is_empty(),
		"fixture: a fresh instance loads the restored save")
	assert_eq(fresh.undo_restore_backup(), GameStateScript.UNDO_SAVE_PATH,
		"a fresh instance undoes the first restore through the preserved capture")
	assert_eq(int(fresh.load_game().get("tick", -1)), 351,
		"the recovered save is the pre-first-restore colony")
	assert_eq(int(fresh.load_game(String(fresh.UNDO_STAGE_PATH)).get("tick", -1)), 350,
		"the second restore's staging capture survives unconsumed")
	fresh.free()
	autoload_state.clear_restore_undo()


## Issue #618 review: a restore cannot preserve a designated staging capture
## by replacing an occupied undo snapshot (issue #595 invariant), so it
## aborts before the staging write and leaves the live save, both slots, and
## the sidecar byte-identical.
func _designated_stage_capture_over_an_occupied_undo_slot_aborts() -> void:
	print("")
	print("--- a designated stage capture over an occupied undo slot aborts the restore (issue #618 review) ---")
	_reset_session("bottom")
	if not _write_fixture_save(360):
		return
	var autoload_state := _autoload_game_state()
	assert_true(not autoload_state.backup_save().is_empty(),
		"fixture: a restore backup exists")
	assert_true(autoload_state.save_game(_previous_colony_save(361)),
		"fixture: the live colony advances before the restore")
	# The pre-state: the sidecar designates a real staging capture while the
	# undo slot holds a different capture.
	write_user_text(String(autoload_state.UNDO_STAGE_PATH),
		JSON.stringify(_previous_colony_save(358)))
	write_user_text(String(autoload_state.UNDO_SAVE_PATH),
		JSON.stringify(_previous_colony_save(359)))
	assert_true(autoload_state._set_restore_identity(
			autoload_state.live_save_identity(), "stage"),
		"fixture: the sidecar designates the staging slot")
	var live_before := read_user_text(SAVE_PATH)
	var stage_before := read_user_text(String(autoload_state.UNDO_STAGE_PATH))
	var undo_before := read_user_text(String(autoload_state.UNDO_SAVE_PATH))
	var sidecar_before := read_user_text(GameStateScript.UNDO_IDENTITY_PATH)
	assert_eq(autoload_state._restore_backup_locked(), "",
		"the restore aborts rather than replace the occupied undo snapshot")
	assert_eq(read_user_text(SAVE_PATH), live_before,
		"the aborted restore leaves the live save byte-identical")
	assert_eq(read_user_text(String(autoload_state.UNDO_STAGE_PATH)), stage_before,
		"the aborted restore leaves the designated staging capture byte-identical")
	assert_eq(read_user_text(String(autoload_state.UNDO_SAVE_PATH)), undo_before,
		"the aborted restore leaves the occupied undo slot byte-identical")
	assert_eq(read_user_text(GameStateScript.UNDO_IDENTITY_PATH), sidecar_before,
		"the aborted restore leaves the sidecar byte-identical")
	autoload_state.clear_restore_undo()


## Issue #618 review: a crash after the live replacement but before
## promotion leaves the freshly staged capture in the staging slot while an
## older undo slot still exists. Undo must apply the staged capture, never
## the older slot, which would roll the live save back further than the
## interruption warranted.
func _interrupted_restore_after_replacement_prefers_the_staged_capture() -> void:
	print("")
	print("--- an interrupted restore after the replacement prefers the staged capture (issue #618 review) ---")
	_reset_session("bottom")
	if not _write_fixture_save(310):
		return
	var autoload_state := _autoload_game_state()
	var backup: String = autoload_state.backup_save()
	assert_true(not backup.is_empty(),
		"fixture: a restore backup exists")
	assert_true(autoload_state.save_game(_previous_colony_save(311)),
		"fixture: the live colony advances before the restore")
	var pre_restore_text := read_user_text(SAVE_PATH)
	write_user_text(String(autoload_state.UNDO_SAVE_PATH),
		JSON.stringify(_previous_colony_save(309)))
	# The persisted state a crash after the live replacement but before
	# promotion leaves: the live save is the backup, the staging slot holds
	# the pre-restore capture, an older undo slot survives, and the sidecar
	# names the replacement and designates the staging slot.
	assert_true(autoload_state._copy_file(backup, SAVE_PATH),
		"fixture: the live save is the backup colony")
	write_user_text(String(autoload_state.UNDO_STAGE_PATH), pre_restore_text)
	autoload_state._set_restore_identity(
		autoload_state.live_save_identity(), "stage")
	var fresh = GameStateScript.new()
	fresh.use_local_storage = false
	assert_false(fresh.load_game().is_empty(),
		"fixture: a fresh instance loads the restored save")
	assert_eq(fresh.undo_restore_backup(), GameStateScript.UNDO_STAGE_PATH,
		"undo applies the staged capture, not the older undo slot")
	assert_eq(int(fresh.load_game().get("tick", -1)), 311,
		"the recovered save is the pre-restore colony")
	assert_eq(read_user_text(String(fresh.UNDO_SAVE_PATH)),
		JSON.stringify(_previous_colony_save(309)),
		"the older undo slot is never consumed by the newer capture")
	fresh.free()
	autoload_state.clear_restore_undo()


## Issue #618 review: an undo that dies after the sidecar drop but before
## the copy-back leaves its transaction marker behind. A fresh instance
## completes that undo from the marker instead of refusing the capture over
## a differing live save.
func _interrupted_undo_after_the_sidecar_drop_completes_from_the_marker() -> void:
	print("")
	print("--- an interrupted undo after the sidecar drop completes from the marker (issue #618 review) ---")
	_reset_session("bottom")
	if not _write_fixture_save(320):
		return
	var autoload_state := _autoload_game_state()
	var backup: String = autoload_state.backup_save()
	assert_true(not backup.is_empty(),
		"fixture: a restore backup exists")
	assert_true(autoload_state.save_game(_previous_colony_save(321)),
		"fixture: the live colony advances before the restore")
	assert_true(not autoload_state.restore_backup(backup).is_empty(),
		"fixture: the restore lands and arms undo")
	# The persisted state a crash between the sidecar drop and the copy
	# leaves: the marker names the restored live save and the undo slot.
	assert_true(autoload_state._write_undo_txn_marker(
			autoload_state.live_save_identity(), "undo"),
		"fixture: the interrupted undo's transaction marker exists")
	assert_eq(DirAccess.remove_absolute(ProjectSettings.globalize_path(
			GameStateScript.UNDO_IDENTITY_PATH)), OK,
		"fixture: the sidecar is gone, as the interrupted undo left it")
	var fresh = GameStateScript.new()
	fresh.use_local_storage = false
	assert_false(fresh.load_game().is_empty(),
		"fixture: a fresh instance loads the restored save")
	assert_eq(fresh.undo_restore_backup(), GameStateScript.UNDO_SAVE_PATH,
		"a fresh instance completes the interrupted undo from its marker")
	assert_eq(int(fresh.load_game().get("tick", -1)), 321,
		"the completed undo recovers the pre-restore colony")
	assert_false(FileAccess.file_exists(GameStateScript.UNDO_TXN_PATH),
		"the completed undo removes the transaction marker")
	fresh.free()
	autoload_state.clear_restore_undo()


## Issue #618 review: a retry of an interrupted undo rewrites its marker. A
## Windows double rename failure vacates the marker path and strands the
## prior marker at a sibling no reader consults again, so the preserving
## write restores the prior bytes before reporting failure: the interrupted
## undo keeps its authorization for a fresh instance instead of losing it.
func _a_double_rename_failure_on_the_marker_rewrite_keeps_the_prior_marker() -> void:
	print("")
	print("--- a double rename failure on the marker rewrite keeps the prior marker (issue #618 review) ---")
	_reset_session("bottom")
	if not _write_fixture_save(340):
		return
	var autoload_state := _autoload_game_state()
	var backup: String = autoload_state.backup_save()
	assert_true(not backup.is_empty(),
		"fixture: a restore backup exists")
	assert_true(autoload_state.save_game(_previous_colony_save(341)),
		"fixture: the live colony advances before the restore")
	assert_true(not autoload_state.restore_backup(backup).is_empty(),
		"fixture: the restore lands and arms undo")
	assert_true(autoload_state._write_undo_txn_marker(
			autoload_state.live_save_identity(), "undo"),
		"fixture: the interrupted undo's transaction marker exists")
	assert_eq(DirAccess.remove_absolute(ProjectSettings.globalize_path(
			GameStateScript.UNDO_IDENTITY_PATH)), OK,
		"fixture: the sidecar is gone, as the interrupted undo left it")
	var marker_path := String(GameStateScript.UNDO_TXN_PATH)
	var marker_before := read_user_text(marker_path)

	# The retry's marker rewrite hits the Windows double failure: the
	# replacement rename and the rollback rename both fail, so the write
	# restores the prior marker bytes instead of vacating the path.
	var previous_os_hook: Callable = autoload_state._os_has_feature_hook
	var previous_rename: Callable = autoload_state._rename_hook
	autoload_state._os_has_feature_hook = func(feature: String) -> bool: return feature == "windows"
	autoload_state._rename_hook = func(from_path: String, to_path: String) -> int:
		if to_path == marker_path and from_path != marker_path:
			return ERR_FILE_CANT_WRITE
		return autoload_state._rename_file(from_path, to_path)
	assert_eq(autoload_state.undo_restore_backup(), "",
		"the retry aborts while its marker rewrite fails")
	autoload_state._os_has_feature_hook = previous_os_hook
	autoload_state._rename_hook = previous_rename

	assert_eq(read_user_text(marker_path), marker_before,
		"the double failure restores the prior marker bytes")
	assert_eq(int(autoload_state.load_game().get("tick", -1)), 340,
		"the aborted retry leaves the live save untouched")
	assert_true(FileAccess.file_exists(String(autoload_state.UNDO_SAVE_PATH)),
		"the aborted retry consumes no capture slot")

	# A fresh instance completes the interrupted undo from the kept marker.
	var fresh = GameStateScript.new()
	fresh.use_local_storage = false
	assert_false(fresh.load_game().is_empty(),
		"fixture: a fresh instance loads the restored save")
	assert_eq(fresh.undo_restore_backup(), GameStateScript.UNDO_SAVE_PATH,
		"a fresh instance completes the interrupted undo from the kept marker")
	assert_eq(int(fresh.load_game().get("tick", -1)), 341,
		"the completed undo recovers the pre-restore colony")
	assert_false(FileAccess.file_exists(GameStateScript.UNDO_TXN_PATH),
		"the completed undo removes the transaction marker")
	fresh.free()
	_remove_text_strays(autoload_state, marker_path)
	autoload_state.clear_restore_undo()


## Removes every dot-prefixed stray sibling a double-rename failure stranded
## for one destination, so a flow leaves no litter behind. The listing must
## begin and include hidden entries: dot-prefixed strays are skipped by
## default, and a Windows runner lists them where a Linux runner hides them,
## so an unlisted stray would fail a later flow's temp-file assertion.
func _remove_text_strays(gs: Node, dst_path: String) -> void:
	var prefix := String(gs._copy_tmp_path(dst_path)).trim_prefix("user://")
	var dir := DirAccess.open("user://")
	if dir != null:
		dir.include_hidden = true
		dir.list_dir_begin()
		var file_name := dir.get_next()
		while file_name != "":
			if file_name.begins_with(prefix):
				dir.remove(file_name)
			file_name = dir.get_next()
		dir.list_dir_end()


## The same interrupted undo after its copy already landed: the live save
## equals the capture, so completing is an idempotent re-apply plus
## cleanup, never a refusal that strands the consumed slot's twin.
func _interrupted_undo_after_the_copy_landed_completes_idempotently() -> void:
	print("")
	print("--- an interrupted undo after the copy landed completes idempotently (issue #618 review) ---")
	_reset_session("bottom")
	if not _write_fixture_save(322):
		return
	var autoload_state := _autoload_game_state()
	var backup: String = autoload_state.backup_save()
	assert_true(not backup.is_empty(),
		"fixture: a restore backup exists")
	assert_true(autoload_state.save_game(_previous_colony_save(323)),
		"fixture: the live colony advances before the restore")
	assert_true(not autoload_state.restore_backup(backup).is_empty(),
		"fixture: the restore lands and arms undo")
	assert_true(autoload_state._write_undo_txn_marker(
			autoload_state.live_save_identity(), "undo"),
		"fixture: the interrupted undo's transaction marker exists")
	assert_eq(DirAccess.remove_absolute(ProjectSettings.globalize_path(
			GameStateScript.UNDO_IDENTITY_PATH)), OK,
		"fixture: the sidecar is gone, as the interrupted undo left it")
	assert_true(autoload_state._copy_file(
			String(autoload_state.UNDO_SAVE_PATH), SAVE_PATH),
		"fixture: the undo copy landed before the interruption")
	var fresh = GameStateScript.new()
	fresh.use_local_storage = false
	assert_false(fresh.load_game().is_empty(),
		"fixture: a fresh instance loads the recovered save")
	assert_eq(fresh.undo_restore_backup(), GameStateScript.UNDO_SAVE_PATH,
		"a fresh instance completes the interrupted undo idempotently")
	assert_eq(int(fresh.load_game().get("tick", -1)), 323,
		"the recovered save is the pre-restore colony")
	assert_false(FileAccess.file_exists(String(fresh.UNDO_SAVE_PATH)),
		"the completed undo consumes the capture slot")
	assert_false(FileAccess.file_exists(GameStateScript.UNDO_TXN_PATH),
		"the completed undo removes the transaction marker")
	fresh.free()
	autoload_state.clear_restore_undo()


## A transaction marker is not a standing authorization: once the live save
## is no longer the identity the interrupted undo expected and no longer the
## capture's own identity, the marker stays inert and the undo refuses.
func _a_stale_undo_marker_never_allows_a_newer_save() -> void:
	print("")
	print("--- a stale undo marker never allows a newer save (issue #618 review) ---")
	_reset_session("bottom")
	if not _write_fixture_save(330):
		return
	var autoload_state := _autoload_game_state()
	var backup: String = autoload_state.backup_save()
	assert_true(not backup.is_empty(),
		"fixture: a restore backup exists")
	assert_true(autoload_state.save_game(_previous_colony_save(331)),
		"fixture: the live colony advances before the restore")
	assert_true(not autoload_state.restore_backup(backup).is_empty(),
		"fixture: the restore lands and arms undo")
	assert_true(autoload_state._write_undo_txn_marker(
			autoload_state.live_save_identity(), "undo"),
		"fixture: the interrupted undo's transaction marker exists")
	assert_eq(DirAccess.remove_absolute(ProjectSettings.globalize_path(
			GameStateScript.UNDO_IDENTITY_PATH)), OK,
		"fixture: the sidecar is gone, as the interrupted undo left it")
	assert_true(autoload_state.save_game(_previous_colony_save(332)),
		"fixture: a newer save replaces the live save")
	var newer_text := read_user_text(SAVE_PATH)
	var fresh = GameStateScript.new()
	fresh.use_local_storage = false
	assert_false(fresh.load_game().is_empty(),
		"fixture: a fresh instance loads the newer save")
	assert_eq(fresh.undo_restore_backup(), "",
		"a stale marker never authorizes an undo over the newer save")
	assert_eq(read_user_text(SAVE_PATH), newer_text,
		"the refused undo leaves the newer save byte-identical")
	assert_true(fresh.has_restore_undo(),
		"the refused undo preserves its recovery slot")
	fresh.free()
	autoload_state.clear_restore_undo()


func _text_write_temps_are_private_and_unique() -> void:
	print("")
	print("--- text-write temps are private and unique per write ---")
	var settings_before := read_user_text(GameStateScript.SETTINGS_PATH)
	var first = GameStateScript.new()
	var second = GameStateScript.new()
	first.use_local_storage = false
	second.use_local_storage = false
	var tmp_prefix := String(GameStateScript._copy_tmp_path(GameStateScript.SETTINGS_PATH)) + ".write"
	var first_tmp := String(first._text_tmp_path(GameStateScript.SETTINGS_PATH))
	var second_tmp := String(second._text_tmp_path(GameStateScript.SETTINGS_PATH))
	assert_ne(first_tmp, second_tmp,
		"two instances generate different temp paths for one destination")
	assert_ne(second._text_tmp_path(GameStateScript.SETTINGS_PATH), first_tmp,
		"one instance generates a different temp for every write")
	assert_true(first_tmp.begins_with(tmp_prefix),
		"the temp keeps the dot-prefixed sibling location of the destination")
	assert_true(first_tmp.contains(str(OS.get_process_id())),
		"the temp names the writing process")

	var payload_a := JSON.stringify({"dock_anchor": "bottom", "tick_speed": 11})
	var payload_b := JSON.stringify({"dock_anchor": "left", "tick_speed": 22})
	var first_temps: Array = []
	var second_temps: Array = []
	var second_outcome := [false]
	second._copy_write_hook = func(tmp_path: String, content: String) -> bool:
		second_temps.append(tmp_path)
		return second._copy_write_impl(tmp_path, content)
	first._copy_write_hook = func(tmp_path: String, content: String) -> bool:
		first_temps.append(tmp_path)
		var written := first._copy_write_impl(tmp_path, content)
		if written:
			second_outcome[0] = second._write_text_file(
					GameStateScript.SETTINGS_PATH, payload_b)
		return written
	assert_true(first._write_text_file(GameStateScript.SETTINGS_PATH, payload_a),
		"the first writer verifies and renames its own temp across the interleave")
	assert_true(bool(second_outcome[0]),
		"the interleaved second writer lands its complete payload")
	assert_eq(first_temps.size(), 1, "the first writer used one temp")
	assert_eq(second_temps.size(), 1, "the second writer used one temp")
	assert_ne(String(first_temps[0]), String(second_temps[0]),
		"the interleaved writers used different temps for one destination")
	assert_eq(read_user_text(GameStateScript.SETTINGS_PATH), payload_a,
		"the destination holds one writer's complete payload, not a torn merge")
	var leftover_temps := 0
	var dir := DirAccess.open("user://")
	dir.list_dir_begin()
	var entry := dir.get_next()
	while entry != "":
		if not dir.current_is_dir() and entry.begins_with(tmp_prefix.get_file()):
			leftover_temps += 1
		entry = dir.get_next()
	dir.list_dir_end()
	assert_eq(leftover_temps, 0, "both writers rename their temps away")

	first.free()
	second.free()
	write_user_text(GameStateScript.SETTINGS_PATH, settings_before)


func _a_second_breaker_never_removes_a_held_lock() -> void:
	print("")
	print("--- a second breaker never removes a held lock (issue #618 review) ---")
	_reset_session("bottom")
	if not _write_fixture_save(124):
		return
	assert_true(write_foreign_save_lock(120.0, _fixture_dead_pid()),
		"fixture: an abandoned foreign lock is on disk")
	var lock_path := ProjectSettings.globalize_path(USER_LOCK_PATH)
	# Both breakers inspect the same abandoned lock before either acts.
	var inspection: Dictionary = game_state._inspect_save_lock_owners(lock_path)
	if not assert_true(bool(inspection.get("stale", false)),
			"fixture: the inspected lock reads stale"):
		return
	# The first breaker claims the lock through the real acquire path.
	assert_true(game_state.acquire_save_lock(),
		"the first breaker takes the abandoned lock")
	# The second breaker acts on its earlier inspection: it removes the dead
	# owner file it observed (already gone), publishes its own, finds the
	# first breaker's owner file, and gives the lock up.
	assert_false(game_state._claim_stale_save_lock(lock_path,
			"second-breaker-token", inspection),
		"the second breaker gives the lock up")
	assert_true(_user_lock_exists(),
		"the directory the first breaker holds is never removed")
	assert_eq(user_lock_owner_paths().size(), 1,
		"only the first breaker's owner file remains")
	game_state.release_save_lock()
	assert_false(_user_lock_exists(),
		"the released lock leaves nothing behind")


## The default liveness probe answers for real pids: this process is alive,
## and a pid past any plausible range is gone. The fixture pin is restored
## afterwards so later flows keep deterministic fixtures.
func _the_default_liveness_probe_answers_for_real_pids() -> void:
	print("")
	print("--- the default liveness probe (issue #618 review) ---")
	var autoload_state := _autoload_game_state()
	autoload_state._pid_alive_hook = \
			Callable(autoload_state, "_pid_alive_default")
	assert_true(autoload_state._pid_alive_default(OS.get_process_id()),
		"this process is alive to the real probe")
	assert_false(autoload_state._pid_alive_default(999999999),
		"a pid past any plausible range is gone to the real probe")
	_pin_fixture_pid_liveness()


## A lock bearing this process's own pid while it holds no lock is a crashed
## acquisition's leftover or a reused pid of a dead process: the writer claims
## it even though the real probe calls this process alive (issue #618
## review). Without the rule, pid reuse after a crash would keep the lock
## fresh forever and refuse every save.
func _a_self_pid_lock_is_claimed_at_depth_zero() -> void:
	print("")
	print("--- a self-pid lock is claimed at depth zero (issue #618 review) ---")
	_reset_session("bottom")
	if not _write_fixture_save(126):
		return
	var autoload_state := _autoload_game_state()
	# The real probe calls this process alive, so only the depth-zero
	# self-pid rule can make this lock reclaimable.
	autoload_state._pid_alive_hook = \
			Callable(autoload_state, "_pid_alive_default")
	assert_true(write_foreign_save_lock(0.0, OS.get_process_id()),
		"fixture: a lock bearing this process's pid is on disk")
	assert_true(autoload_state._pid_alive_default(OS.get_process_id()),
		"fixture: the real probe calls this process alive")
	assert_true(autoload_state.save_game(_previous_colony_save(127)),
		"the write claims the self-pid lock and proceeds")
	assert_eq(int(autoload_state.load_game().get("tick", -1)), 127,
		"the write after the claimed self-pid lock landed")
	assert_false(_user_lock_exists(),
		"the claimed self-pid lock leaves nothing behind")
	_pin_fixture_pid_liveness()


## The fixture pids: the default fixture owner pid is one past this
## process's, pinned alive for the run; a second fixture pid is pinned gone.
func _fixture_live_pid() -> int:
	return OS.get_process_id() + FIXTURE_LIVE_PID_OFFSET


func _fixture_dead_pid() -> int:
	return OS.get_process_id() + FIXTURE_DEAD_PID_OFFSET


## Pin the fixture pids' liveness on every GameState the suite drives: the
## flows acquire through the autoload, the fixture writes and direct writes
## go through this suite's own node.
func _pin_fixture_pid_liveness() -> void:
	var hook := func(pid: int) -> bool:
		return pid == _fixture_live_pid()
	_autoload_game_state()._pid_alive_hook = hook
	game_state._pid_alive_hook = hook


## With the foreign lock gone the same New Game proceeds, and the run leaves
## no lock behind.
func _new_game_proceeds_once_the_lock_is_gone() -> void:
	print("")
	print("--- new game proceeds once the lock is gone (issue #608) ---")
	_reset_session("bottom")
	if not _write_fixture_save(106):
		return
	assert_true(write_foreign_save_lock(),
		"fixture: a foreign lock is on disk")
	main.show_startup_menu()
	main.select_startup_anchor("bottom")
	main._on_startup_new_game()
	assert_false(main.game_active,
		"the blocked New Game starts no colony")

	_remove_user_lock()
	main._on_startup_new_game()
	await process_frame

	assert_true(main.game_active,
		"the New Game retry proceeds once the lock is gone")
	assert_false(_user_lock_exists(),
		"the successful New Game leaves no lock behind")


## Every path that takes the lock must give it back: a lock left behind
## would block the next writer for the whole stale window. The cancel and
## rejection paths are the ones that return early.
func _cancelled_paths_release_the_lock() -> void:
	await _rejected_restore_releases_the_lock()
	await _changed_save_delete_releases_the_lock()
	await _delete_without_a_save_releases_the_lock()
	await _failed_backup_releases_the_lock()
	await _failed_orientation_backup_releases_the_lock()


## The restore validation rejects an unparsable backup before it writes
## anything; the lock taken for the check is released again.
func _rejected_restore_releases_the_lock() -> void:
	print("")
	print("--- a rejected restore releases the lock (issue #608) ---")
	_reset_session("bottom")
	if not _write_fixture_save(107):
		return
	var save_before := read_user_text(SAVE_PATH)
	write_user_text("user://windowstead-backup-corrupt.save", "{not json")

	main._confirm_restore_backup()

	assert_true(_events_mention("the backup save was rejected"),
		"the rejected restore reports the rejection")
	assert_eq(read_user_text(SAVE_PATH), save_before,
		"the rejected restore leaves the save byte-identical")
	assert_false(_user_lock_exists(),
		"the rejected restore leaves no lock behind")


## The delete confirmation binds to the save it warned about: a save that
## changed since the warning cancels the delete, and the lock is released.
func _changed_save_delete_releases_the_lock() -> void:
	print("")
	print("--- a delete whose save changed releases the lock (issue #608) ---")
	_reset_session("bottom")
	if not _write_fixture_save(108):
		return
	var save_before := read_user_text(SAVE_PATH)
	main._delete_save_revealed = true
	main._delete_save_identity = "not-the-save-on-disk"

	main._confirm_delete_save()

	assert_true(_events_mention("changed since this warning"),
		"the delete reports the changed save")
	assert_eq(read_user_text(SAVE_PATH), save_before,
		"the cancelled delete leaves the save byte-identical")
	assert_false(_user_lock_exists(),
		"the cancelled delete leaves no lock behind")
	main._delete_save_revealed = false
	main._delete_save_identity = ""


## With no live save the delete has nothing to do; the lock it took for
## the check is released.
func _delete_without_a_save_releases_the_lock() -> void:
	print("")
	print("--- a delete without a live save releases the lock (issue #608) ---")
	_reset_session("bottom")
	if not assert_false(FileAccess.file_exists(SAVE_PATH),
			"fixture: no save on disk"):
		return

	main._confirm_delete_save()

	assert_true(_events_mention("No save to delete"),
		"the delete reports that there was nothing to delete")
	assert_false(_user_lock_exists(),
		"the delete without a live save leaves no lock behind")


## A backup that cannot be written blocks the New Game; the lock taken for
## the backup is released, and the save is left alone.
func _failed_backup_releases_the_lock() -> void:
	print("")
	print("--- a failed backup releases the lock (issue #608) ---")
	_reset_session("bottom")
	if not _write_fixture_save(109):
		return
	var save_before := read_user_text(SAVE_PATH)
	var autoload_state := _autoload_game_state()
	var previous_hook: Callable = autoload_state._copy_write_hook
	autoload_state._copy_write_hook = func(_tmp_path: String, _content: String) -> bool:
		return false

	main.show_startup_menu()
	main.select_startup_anchor("bottom")
	main._on_startup_new_game()
	await process_frame
	autoload_state._copy_write_hook = previous_hook

	assert_true(_events_mention("could not be backed up"),
		"the blocked New Game reports the failed backup")
	assert_eq(read_user_text(SAVE_PATH), save_before,
		"the blocked New Game leaves the save byte-identical")
	assert_false(_user_lock_exists(),
		"the blocked New Game leaves no lock behind")


## The same gate on the orientation-change path: a backup that cannot be
## written blocks the change, and the lock is released.
func _failed_orientation_backup_releases_the_lock() -> void:
	print("")
	print("--- a failed orientation backup releases the lock (issue #608) ---")
	_reset_session("bottom")
	if not _write_fixture_save(110):
		return
	var save_before := read_user_text(SAVE_PATH)
	var autoload_state := _autoload_game_state()
	var previous_hook: Callable = autoload_state._copy_write_hook
	autoload_state._copy_write_hook = func(_tmp_path: String, _content: String) -> bool:
		return false

	_select_dock_option(DOCK_OPTION_RIGHT)
	await process_frame
	autoload_state._copy_write_hook = previous_hook

	assert_true(_events_mention("could not be backed up"),
		"the blocked dock change reports the failed backup")
	assert_eq(read_user_text(SAVE_PATH), save_before,
		"the blocked dock change leaves the save byte-identical")
	assert_false(_user_lock_exists(),
		"the blocked dock change leaves no lock behind")


## main.gd drives the GameState autoload, not this suite's own node, so a
## failing-copy probe has to be installed on the autoload to reach the
## production backup path.
func _autoload_game_state() -> Node:
	return root.get_node("GameState")


## Write the colony save a flow starts from and prove it landed: a blocked
## fixture write would make the flow's byte comparisons vacuous.
func _write_fixture_save(tick_value: int) -> bool:
	var saved := assert_true(game_state.save_game(_previous_colony_save(tick_value)),
		"fixture: the colony save was written")
	var exists := assert_true(FileAccess.file_exists(SAVE_PATH),
		"fixture: the colony save is on disk")
	var loaded: Dictionary = _autoload_game_state().load_game()
	var bound := assert_false(loaded.is_empty(),
		"fixture: the autoload loads the colony save")
	return saved and exists and bound


## A fresh bottom-docked session with nothing on disk. The foreign lock is
## dropped first: a leftover lock from the previous flow would block the
## fixture write and make the flow's assertions vacuous.
func _reset_session(anchor: String) -> void:
	main.settings["dock_anchor"] = anchor
	main.sync_dock_option(anchor)
	main.apply_dock_position()
	main.state = {}
	main.game_active = false
	main._reset_gate_blocked = false
	_autoload_game_state().clear_restore_pending()
	_remove_user_lock()
	game_state.clear_game()
	_autoload_game_state().clear_game()
	_delete_suite_backups()


## Mimic the player changing the dropdown: the handler arrives through the
## item_selected signal, exactly as wire_controls connects it.
func _select_dock_option(index: int) -> void:
	main.dock_side_option.select(index)
	main.dock_side_option.item_selected.emit(index)


## The save the flows start from: a real colony shape, compatible with the
## bottom anchor. Each flow uses its own tick, so a leftover save from the
## previous flow cannot make a byte comparison vacuous.
func _previous_colony_save(tick_value: int = PREVIOUS_TICK) -> Dictionary:
	return {
		"tick": tick_value,
		"resources": {"wood": 8, "stone": 4, "food": 2},
		"harvested": {"wood": 0, "stone": 0, "food": 0},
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
		"tiles": _tiles(BOTTOM_TILES),
		"builds": [],
		"next_build_id": 1,
		"reserved_resources": {},
		"events": [],
		"dock_anchor": "bottom",
		"save_version": 2,
	}


func _tiles(count: int) -> Array:
	var tiles: Array = []
	for _i in count:
		tiles.append({"kind": "ground", "amount": 0, "resource": "", "build_kind": ""})
	return tiles


func _events_mention(needle: String) -> bool:
	var events: Array = main.state.get("events", [])
	for event: Variant in events:
		if event is Dictionary and String(event.get("text", "")).find(needle) != -1:
			return true
	return false


## Delete only the backup files the suite itself wrote. The developer's
## pre-existing backups are hidden in the stash directory for the whole run
## and are never listed here (issue #521 review).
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
		if entry.begins_with(GameStateScript.BACKUP_PREFIX) and not dir.current_is_dir():
			names.append(entry)
		entry = dir.get_next()
	dir.list_dir_end()
	return names


## Move every pre-existing backup into a subdirectory list_backups() cannot
## see, instead of deleting it. Also returns the stash left behind by a
## previously interrupted run before stashing again. Returns false when a
## backup could not be stashed: a backup left at the user:// root would be
## deleted by the suite's own cleanup, so the caller must refuse to run.
func _stash_preexisting_backups() -> bool:
	var dir := DirAccess.open("user://")
	if dir == null:
		return false
	_return_stashed_backups()
	var mk := dir.make_dir(STASH_DIR_NAME)
	if mk != OK and mk != ERR_ALREADY_EXISTS:
		print("STASH FAILED: cannot create %s (%s)" % [STASH_DIR_NAME, error_string(mk)])
		return false
	for backup_name in _backup_file_names(dir):
		var err := dir.rename(backup_name, "%s/%s" % [STASH_DIR_NAME, backup_name])
		if err != OK:
			print("STASH FAILED: cannot move %s (%s)" % [backup_name, error_string(err)])
			return false
	return true


func _return_stashed_backups() -> void:
	var stash := DirAccess.open(STASH_DIR)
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
		if stash.rename(name, "../" + name) != OK:
			# Safe-by-design leftover: the file stays in the stash where a
			# later run's setup retries the return.
			print("STASH NOTE: could not return %s yet; keeping it in the stash" % name)
	var dir := DirAccess.open("user://")
	if dir != null:
		dir.remove(STASH_DIR_NAME)
