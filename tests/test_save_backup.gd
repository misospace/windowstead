extends "res://tests/test_case.gd"

# =============================================================================
# Tests for timestamped save backup/restore and extended validation.
#
# Covers:
#   1. backup_save() creates a timestamped file
#   2. restore_backup() restores from the latest backup
#   3. list_backups() returns newest-first sorted list
#   4. validate_save_schema rejects invalid worker/build/task shapes
#   5. validate_save_schema accepts valid worker/build/task shapes
#   6. Numeric bounds: negative break_ticks rejected, missing keys caught
#   7. Grid sizing: tile count must match grid_w*grid_h (issue #236)
#   8. active_goal/completed_goal_ids/colony_stance/active_rewards validation
#   9. restore snapshots the live save (undoable restores, named restores,
#      pending-revert flag) — issue #525; a failed restore keeps the
#      previous snapshot and never drops a staging slot it did not write, a
#      failed promotion keeps the capture recoverable through undo with the
#      revert flag armed, a failed restore keeps its own capture in staging
#      while a kept capture its staging write overwrote moves into an empty
#      undo slot, and an occupied undo snapshot is never displaced — issue #595
#
# Assertion helpers and the summary come from tests/test_case.gd.
# =============================================================================

func run_tests() -> void:
	var previous_user_data := capture_user_data()

	# Autoloads are not running in --script mode — instantiate game_state.gd
	# manually (same pattern as test_runner.gd).
	var game_state_script := load("res://scripts/game_state.gd")
	var gs = game_state_script.new()
	root.add_child(gs)
	await process_frame

	flow_backup_creates_file(gs)
	flow_restore_from_backup(gs)
	flow_list_backups_sorted(gs)
	flow_backup_pruning(gs)
	flow_backup_same_second_counter_ordering(gs)
	flow_clear_game_keeps_backups(gs)
	flow_restore_snapshot_is_undoable(gs)
	flow_restore_named_backup(gs)
	flow_restore_pending_flag(gs)
	flow_failed_restore_preserves_undo_slot(gs)
	flow_restore_landed_but_promotion_fails(gs)
	flow_failed_restore_keeps_foreign_staging_capture(gs)
	flow_failed_restore_moves_kept_capture_to_undo_slot(gs)
	flow_double_failure_keeps_staging_capture(gs)
	flow_failed_restore_keeps_occupied_undo_slot(gs)
	flow_restore_aborts_when_the_stage_designation_fails(gs)
	flow_failed_redesignation_keeps_the_capture_recoverable(gs)
	flow_redesignation_double_rename_failure_keeps_the_prior_sidecar(gs)

	flow_copy_failure_preserves_destination(gs)
	flow_rename_failure_preserves_destination(gs)
	flow_stranded_staging_files_adopted_at_startup(gs)
	flow_stranded_recovery_lock_branches(gs)
	flow_stranded_variant_sibling_adopted(gs)
	flow_deliberate_removal_consumes_strays(gs)
	flow_validation_rejects_invalid(gs)
	flow_validation_accepts_valid(gs)
	flow_grid_sizing_consistency(gs)
	flow_goal_and_stance_validation(gs)
	restore_user_data(previous_user_data)

# ---------------------------------------------------------------------------
# Flow 1: backup_save creates a timestamped file
# ---------------------------------------------------------------------------

func flow_backup_creates_file(gs: Node) -> void:
	print("\n=== Flow 1: backup_save creates a timestamped file ===")
	gs.clear_game()

	# Save some state first
	var state := {
		"tick": 5,
		"resources": {"wood": 8, "stone": 4, "food": 2},
		"workers": [],
		"tiles": [],
		"builds": [],
		"events": [],
		"save_version": 2,
	}
	gs.save_game(state)

	# Backup
	var backup_path: String = gs.backup_save()
	assert_true(not backup_path.is_empty(), "backup_save returns a path")
	assert_true(backup_path.begins_with("user://"), "backup path starts with user://")
	assert_true(backup_path.contains("windowstead-backup-"), "backup filename has prefix",
		"got %s" % backup_path)

# ---------------------------------------------------------------------------
# Flow 2: restore_backup restores from the latest backup
# ---------------------------------------------------------------------------

func flow_restore_from_backup(gs: Node) -> void:
	print("\n=== Flow 2: restore_backup restores from the latest backup ===")
	gs.clear_game()

	# Save original state
	var state1 := {
		"tick": 10,
		"resources": {"wood": 8, "stone": 4, "food": 2},
		"workers": [],
		"tiles": [],
		"builds": [],
		"events": [],
		"save_version": 2,
	}
	gs.save_game(state1)
	gs.backup_save()

	# Modify save (simulate game progression)
	var state2 := {
		"tick": 50,
		"resources": {"wood": 100, "stone": 50, "food": 30},
		"workers": [{"name": "Jun", "pos": {"x": 11, "y": 2}, "prev_pos": {"x": 11, "y": 2}, "carrying": {}, "task": {}, "break_ticks": 0}],
		"tiles": [],
		"builds": [{"id": 1, "kind": "hut", "pos": {"x": 3, "y": 2}, "complete": true}],
		"events": [],
		"save_version": 2,
	}
	gs.save_game(state2)

	# Verify modified state
	var loaded: Dictionary = gs.load_game()
	assert_eq(loaded.get("tick", -1), 50, "modified tick is 50")
	assert_eq(loaded.get("resources", {}).get("wood", -1), 100, "modified wood is 100")

	# Restore backup
	var restored_path: String = gs.restore_backup()
	if not assert_true(not restored_path.is_empty(), "restore_backup returns a path"):
		# Restore failed (list_backups found nothing) — skip the dependent
		# state checks so one root cause doesn't cascade into extra FAILs.
		return

	# Verify restored state
	loaded = gs.load_game()
	assert_eq(loaded.get("tick", -1), 10, "restored tick is 10")
	assert_eq(loaded.get("resources", {}).get("wood", -1), 8, "restored wood is 8")
	assert_eq(loaded.get("workers", []).size(), 0, "restored workers empty")
	assert_eq(loaded.get("builds", []).size(), 0, "restored builds empty")

# ---------------------------------------------------------------------------
# Flow 3: list_backups returns newest-first sorted list
# ---------------------------------------------------------------------------

## Remove backup files left over from earlier flows/runs so counts are exact.
func _clear_backups(gs: Node) -> void:
	for backup_path in gs.list_backups():
		DirAccess.remove_absolute(ProjectSettings.globalize_path(String(backup_path)))

func flow_list_backups_sorted(gs: Node) -> void:
	print("\n=== Flow 3: list_backups returns newest-first sorted list ===")
	gs.clear_game()
	_clear_backups(gs)

	# Create multiple backups
	var state := {"tick": 1, "resources": {"wood": 1}, "harvested": {}, "workers": [], "tiles": [], "builds": [], "events": [], "save_version": 2}
	gs.save_game(state)
	gs.backup_save()
	OS.delay_msec(50)
	state["tick"] = 2
	gs.save_game(state)
	gs.backup_save()
	OS.delay_msec(50)
	state["tick"] = 3
	gs.save_game(state)
	gs.backup_save()

	var backups: Array = gs.list_backups()
	if not assert_eq(backups.size(), 3, "three backups exist"):
		# Backups not discoverable — skip ordering checks (would index OOB).
		return
	assert_true(backups[0] > backups[1], "first backup is newest (sorted reverse)")
	assert_true(backups[1] > backups[2], "second backup is older than first")

# ---------------------------------------------------------------------------
# Flow 3b: backup_save prunes oldest entries beyond MAX_BACKUPS
# ---------------------------------------------------------------------------

func flow_backup_pruning(gs: Node) -> void:
	print("\n=== Flow 3b: backup_save prunes oldest entries beyond MAX_BACKUPS ===")
	gs.clear_game()
	_clear_backups(gs)

	# Create MAX_BACKUPS + 1 backups so pruning must kick in on the last call.
	var max_keep: int = int(gs.MAX_BACKUPS)
	var total: int = max_keep + 1
	var state := {"tick": 1, "resources": {"wood": 1}, "harvested": {}, "workers": [], "tiles": [], "builds": [], "events": [], "save_version": 2}
	for i in total:
		gs.save_game(state)
		gs.backup_save()
		OS.delay_msec(1100)  # ensure distinct timestamps in the filename

	var backups: Array = gs.list_backups()
	if not assert_eq(backups.size(), max_keep, "only MAX_BACKUPS backups remain after pruning"):
		# Pruning didn't reach the cap — still validate the oldest went.
		pass
	# Still assert that we did not keep every backup we created.
	assert_true(backups.size() < total, "pruning reduced backup count below total created")
	assert_true(backups[0] > backups[backups.size() - 1], "list_backups remains newest-first after pruning")

# ---------------------------------------------------------------------------
# Flow 3c: a backup survives clear_game on desktop
# ---------------------------------------------------------------------------

func flow_clear_game_keeps_backups(gs: Node) -> void:
	print("\n=== Flow 3c: a backup survives clear_game on desktop ===")
	gs.clear_game()
	_clear_backups(gs)
	gs.save_game({"tick": 21, "resources": {"wood": 3}, "harvested": {}, "workers": [], "tiles": [], "builds": [], "events": [], "save_version": 2})
	var backup_path: String = gs.backup_save()
	if not assert_true(not backup_path.is_empty(), "desktop backup created before clear"):
		return
	gs.clear_game()
	assert_true(gs.list_backups().size() >= 1, "desktop backups survive clear_game")
	var restored: String = gs.restore_backup()
	if not assert_true(not restored.is_empty(), "desktop restore works after clear_game"):
		return
	assert_eq(int(gs.load_game().get("tick", -1)), 21, "desktop restore recovers the pre-clear save")
	_clear_backups(gs)

# ---------------------------------------------------------------------------
# Flow 3d: same-second backup counter ordering (issue #411)
# ---------------------------------------------------------------------------
# Regression: with the second-resolution timestamp and an unpadded counter
# (e.g. `_9.save`, `_10.save`), reverse-lexicographic ordering put
# `_10.save` AFTER `_1.save`, so the freshly created snapshot landed
# below the MAX_BACKUPS cap and was pruned by backup_save() the same
# instant it was created. The fix compares the counter numerically once
# the timestamps tie, and backup_save() now refuses to return a path
# that was just pruned. This flow pins a single timestamp via
# _timestamp_source so the 9-to-10 boundary is hit deterministically
# without sleeping.

func flow_backup_same_second_counter_ordering(gs: Node) -> void:
	print("\n=== Flow 3d: same-second backup counter ordering (issue #411) ===")
	gs.clear_game()
	_clear_backups(gs)

	# Save a base state so backup_save() has something to copy. Each
	# iteration will overwrite `tick` so the backup file content tracks
	# the counter, letting us verify which snapshot "won" after pruning.
	var state := {"tick": 0, "resources": {"wood": 1}, "harvested": {}, "workers": [], "tiles": [], "builds": [], "events": [], "save_version": 2}
	gs.save_game(state)

	# Pin a single timestamp so every backup collides on the same
	# second. Year 2099 keeps the test independent of system clock.
	var fixed_ts := "20990101T000000"
	var previous_source: Callable = gs._timestamp_source
	gs._timestamp_source = func() -> String: return fixed_ts
	# Reset the process-local counter so the names start at _1.save.
	gs._backup_counter = 0

	# Walk counters 1..11. The 9->10 transition is the smoking gun from
	# the issue: without the numeric tiebreak, _10.save sorts behind
	# the retained _5.save.._9.save and gets pruned in the same call.
	for counter in range(1, 12):
		state["tick"] = counter
		gs.save_game(state)
		var path: String = gs.backup_save()
		# backup_save() must return a path that actually exists — before
		# the fix, counters 10 and 11 returned a path that was just
		# pruned, and the caller had no way to tell.
		assert_true(not path.is_empty() and FileAccess.file_exists(path),
			"backup_save() returns an existing path for counter %d" % counter,
			"got %s" % path)

	# After 11 same-second backups, only the 5 newest (counters 7..11)
	# must remain. This is the core retention assertion.
	var backups: Array = gs.list_backups()
	if not assert_eq(backups.size(), gs.MAX_BACKUPS,
			"only MAX_BACKUPS backups remain after crossing the 9-to-10 boundary"):
		gs._timestamp_source = previous_source
		_clear_backups(gs)
		return

	# The survivors must be ordered numerically (newest counter first),
	# not by lex on the unpadded suffix.
	var actual_counters: Array = []
	for b in backups:
		var info: Dictionary = gs.parse_backup_name(String(b))
		actual_counters.append(int(info.counter))
	var expected_counters := [11, 10, 9, 8, 7]
	for i in range(gs.MAX_BACKUPS):
		if not assert_eq(actual_counters[i], expected_counters[i],
				"survivor[%d] counter is %d (numeric, same-second tiebreak)" % [i, expected_counters[i]]):
			pass

	# The first entry of list_backups() is the newest — its file must
	# be on disk. With the old sort this was true by construction (the
	# oldest got pruned), but we reassert it explicitly so a future
	# regression that lets pruning eat the newest snapshot fails here
	# rather than only in the restore check below.
	var latest: String = String(backups[0])
	assert_true(FileAccess.file_exists(latest),
		"latest backup path exists on disk after pruning",
		"got %s" % latest)

	# restore_backup() must return the latest path and load its content
	# — this is the user-visible payoff of the fix.
	var restored: String = gs.restore_backup()
	if not assert_eq(restored, latest, "restore_backup() returns the latest path"):
		gs._timestamp_source = previous_source
		_clear_backups(gs)
		return
	var loaded: Dictionary = gs.load_game()
	assert_eq(int(loaded.get("tick", -1)), 11,
		"restored tick matches the newest backup (counter 11)")

	# Restore the default timestamp source and clean up so subsequent
	# flows see the system clock again.
	gs._timestamp_source = previous_source
	_clear_backups(gs)

# ---------------------------------------------------------------------------
# Flow 3e: restore snapshots the live save so restoring is undoable (#525)
# ---------------------------------------------------------------------------

## Remove the undo snapshot and its staging slot left over from earlier
## flows/runs.
func _clear_undo(gs: Node) -> void:
	for slot in [String(gs.UNDO_SAVE_PATH), String(gs.UNDO_STAGE_PATH)]:
		if FileAccess.file_exists(slot):
			DirAccess.remove_absolute(ProjectSettings.globalize_path(slot))

## Removes every dot-prefixed stray sibling a double-rename failure stranded
## for one destination, so a flow leaves no litter behind.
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

func flow_restore_snapshot_is_undoable(gs: Node) -> void:
	print("\n=== Flow 3e: restore snapshots the live save so restoring is undoable ===")
	gs.clear_game()
	_clear_backups(gs)
	_clear_undo(gs)

	gs.save_game({"tick": 10, "resources": {"wood": 1}, "harvested": {}, "workers": [], "tiles": [], "builds": [], "events": [], "save_version": 2})
	var backup_path: String = gs.backup_save()
	if not assert_true(not backup_path.is_empty(), "backup created before restore flow"):
		return
	# Progress the colony past the backup.
	gs.save_game({"tick": 50, "resources": {"wood": 9}, "harvested": {}, "workers": [], "tiles": [], "builds": [], "events": [], "save_version": 2})

	var restored: String = gs.restore_backup()
	if not assert_true(not restored.is_empty(), "restore_backup returns a path"):
		return
	assert_eq(int(gs.load_game().get("tick", -1)), 10, "restore applied the backup")
	assert_true(gs.has_restore_undo(), "pre-restore snapshot exists after restore")
	assert_eq(gs.list_backups().size(), 1, "pre-restore snapshot stays out of list_backups")

	var undo: String = gs.undo_restore_backup()
	if not assert_eq(undo, String(gs.UNDO_SAVE_PATH), "undo_restore_backup returns the undo slot"):
		return
	assert_eq(int(gs.load_game().get("tick", -1)), 50, "undo_restore_backup recovers the pre-restore save")
	assert_false(gs.has_restore_undo(), "undo consumes the snapshot")
	assert_eq(gs.undo_restore_backup(), "", "a second undo finds no snapshot")

	# Undo must not consume or mutate the backups themselves.
	assert_eq(gs.list_backups().size(), 1, "backups survive an undo")
	assert_eq(gs.restore_backup(), String(backup_path), "the same backup is restorable again after undo")
	assert_eq(int(gs.load_game().get("tick", -1)), 10, "second restore applies the same backup")
	_clear_backups(gs)
	_clear_undo(gs)

# ---------------------------------------------------------------------------
# Flow 3f: restore_backup(path) restores a chosen backup without
# displacing the newest slot (issue #525)
# ---------------------------------------------------------------------------

func flow_restore_named_backup(gs: Node) -> void:
	print("\n=== Flow 3f: restore_backup(path) restores the named backup ===")
	gs.clear_game()
	_clear_backups(gs)
	_clear_undo(gs)
	gs._backup_counter = 0

	var state := {"tick": 1, "resources": {"wood": 1}, "harvested": {}, "workers": [], "tiles": [], "builds": [], "events": [], "save_version": 2}
	gs.save_game(state)
	var older: String = gs.backup_save()
	state["tick"] = 2
	gs.save_game(state)
	var newer: String = gs.backup_save()
	if not assert_true(not older.is_empty() and not newer.is_empty(), "two backups created"):
		return
	# Live save moves past both backups.
	state["tick"] = 3
	gs.save_game(state)

	var restored: String = gs.restore_backup(older)
	if not assert_eq(restored, older, "restore_backup(path) returns the named path"):
		return
	assert_eq(int(gs.load_game().get("tick", -1)), 1, "named restore applies the older backup")
	assert_eq(String(gs.list_backups()[0]), newer, "the newest backup keeps the top slot after a named restore")

	# An unknown path must not touch the live save.
	assert_eq(gs.restore_backup("user://windowstead-backup-nope_9999.save"), "",
		"restore_backup rejects an unknown path")
	assert_eq(int(gs.load_game().get("tick", -1)), 1, "rejected restore leaves the live save untouched")
	_clear_backups(gs)
	_clear_undo(gs)

# ---------------------------------------------------------------------------
# Flow 3g: the pending-revert flag tracks unreconciled restores (#525)
# ---------------------------------------------------------------------------

func flow_restore_pending_flag(gs: Node) -> void:
	print("\n=== Flow 3g: restore arms the pending-revert flag ===")
	gs.clear_game()
	_clear_backups(gs)
	_clear_undo(gs)
	# Earlier flows in this suite ran restores; start from a clean flag.
	gs.clear_restore_pending()

	gs.save_game({"tick": 12, "resources": {"wood": 1}, "harvested": {}, "workers": [], "tiles": [], "builds": [], "events": [], "save_version": 2})
	if not assert_true(not gs.backup_save().is_empty(), "backup created for pending-flag flow"):
		return
	gs.save_game({"tick": 34, "resources": {"wood": 2}, "harvested": {}, "workers": [], "tiles": [], "builds": [], "events": [], "save_version": 2})

	assert_false(gs.restore_is_pending(), "no restore has run yet")
	if not assert_true(not gs.restore_backup().is_empty(), "restore succeeds with a live save snapshotted"):
		return
	assert_true(gs.restore_is_pending(), "a restore that snapshotted the live save arms the flag")
	gs.clear_restore_pending()
	assert_false(gs.restore_is_pending(), "clear_restore_pending() resets the flag")

	# Undoing clears the flag too.
	if not assert_true(not gs.undo_restore_backup().is_empty(), "undo is available after clear_restore_pending"):
		return
	assert_false(gs.restore_is_pending(), "undo_restore_backup clears the flag")

	# clear_game discards the restore bookkeeping with the colony (#525).
	if not assert_true(not gs.restore_backup().is_empty(), "restore re-armed for the clear_game check"):
		return
	assert_true(gs.restore_is_pending(), "restore armed before clear_game")
	gs.clear_game()
	assert_false(gs.restore_is_pending(), "clear_game clears the pending flag")
	assert_false(gs.has_restore_undo(), "clear_game removes the undo slot")

	# A restore with no live save has nothing to revert and arms nothing.
	gs.clear_game()
	assert_true(not gs.restore_backup().is_empty(), "restore works with no live save")
	assert_false(gs.restore_is_pending(), "no-live-save restore arms nothing")

	# Same flow, but with pre-existing undo and staging slots: a landed
	# unarmed restore drops the stale undo slot and metadata, while foreign
	# staging remains recoverable but cannot overwrite the fresh restore.
	gs.save_game({"tick": 56, "resources": {"wood": 1}, "harvested": {}, "workers": [], "tiles": [], "builds": [], "events": [], "save_version": 2})
	assert_true(not gs.snapshot_for_restore().is_empty(), "undo slot seeded for the stale-slot check")
	write_user_text(String(gs.UNDO_STAGE_PATH), read_user_text(String(gs.UNDO_SAVE_PATH)))
	assert_true(FileAccess.file_exists(String(gs.UNDO_STAGE_PATH)),
		"fixture: a stale staging slot is also present")
	if FileAccess.file_exists(String(gs.SAVE_PATH)):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(String(gs.SAVE_PATH)))
	assert_true(gs.has_restore_undo(), "the slot survives removing only the live save")
	assert_true(not gs.restore_backup().is_empty(), "restore lands with no live save but a stale slot")
	assert_false(gs.restore_is_pending(), "the stale-slot restore still arms nothing")
	assert_true(gs.has_restore_undo(), "a landed unarmed restore preserves foreign staging")
	assert_eq(gs.undo_restore_backup(), "", "stale staging cannot replace the fresh restore")
	assert_true(gs.has_restore_undo(), "the refused stale staging remains recoverable")
	gs.clear_restore_undo()

	# A failed restore must leave existing staging untouched.
	gs.save_game({"tick": 57, "resources": {"wood": 1}, "harvested": {}, "workers": [], "tiles": [], "builds": [], "events": [], "save_version": 2})
	assert_true(not gs.snapshot_for_restore().is_empty(), "undo slot seeded before the failed restore")
	assert_eq(gs.restore_backup("user://windowstead-backup-nope_9998.save"), "",
		"unknown path rejects the restore")
	assert_true(gs.has_restore_undo(), "a rejected restore leaves the existing slot in place")
	_clear_backups(gs)
	_clear_undo(gs)

# ---------------------------------------------------------------------------
# Flow 3g2: a failed live-save replacement keeps the PREVIOUS undo slot
# (issue #595)
# ---------------------------------------------------------------------------
# Regression: restore_backup() used to snapshot the live save straight
# into the undo slot before attempting the restore write. When that write
# failed, the previous snapshot had already been replaced by the new
# capture (or half-written over), so undo could no longer reach the last
# known-good save. The capture now stages into UNDO_STAGE_PATH and is
# promoted only after the restore lands.

func flow_failed_restore_preserves_undo_slot(gs: Node) -> void:
	print("\n=== Flow 3g2: a failed restore keeps the previous undo slot (issue #595) ===")
	gs.clear_game()
	_clear_backups(gs)
	_clear_undo(gs)
	gs._backup_counter = 0

	gs.save_game({"tick": 5, "resources": {"wood": 1}, "harvested": {}, "workers": [], "tiles": [], "builds": [], "events": [], "save_version": 2})
	var backup: String = gs.backup_save()
	if not assert_true(not backup.is_empty(), "backup exists for the failed-restore flow"):
		return

	# Fail only the rename of the copy's temp file into the live save.
	# Blocking every move INTO the save would also block the staged
	# replace's rollback on a real Windows runner, turning this arm into
	# flow 3i's double failure instead of the preserved destination this
	# flow pins (same scoping as flow 3i case 3).
	var save_tmp := String(gs._copy_tmp_path(String(gs.SAVE_PATH)))
	var previous_hook: Callable = gs._rename_hook
	var previous_os_hook: Callable = gs._os_has_feature_hook

	# Run the failure against both replace shapes: the platform's own,
	# and the Windows staged replace stubbed so the Windows arm is pinned
	# on every runner, not only on Windows CI.
	for windows_arm in [false, true]:
		var label := "windows-staged replace" if windows_arm else "native replace"
		if windows_arm:
			gs._os_has_feature_hook = func(feature: String) -> bool: return feature == "windows"
		gs.save_game({"tick": 100, "resources": {"wood": 1}, "harvested": {}, "workers": [], "tiles": [], "builds": [], "events": [], "save_version": 2})
		if not assert_true(not gs.snapshot_for_restore().is_empty(),
				"undo slot seeded with the older save (%s)" % label):
			break
		gs.save_game({"tick": 200, "resources": {"wood": 1}, "harvested": {}, "workers": [], "tiles": [], "builds": [], "events": [], "save_version": 2})
		gs._rename_hook = func(from_path: String, to_path: String) -> int:
			if from_path == save_tmp and to_path == String(gs.SAVE_PATH):
				return ERR_FILE_CANT_WRITE
			return gs._rename_file(from_path, to_path)
		assert_eq(gs.restore_backup(backup), "",
			"restore reports failure when the live replace fails (%s)" % label)
		gs._rename_hook = previous_hook
		assert_eq(int(gs.load_game().get("tick", -1)), 200,
			"failed restore leaves the live save untouched (%s)" % label)
		assert_true(gs.has_restore_undo(),
			"failed restore keeps the previous undo snapshot (%s)" % label)
		assert_eq(int(gs.load_game(String(gs.UNDO_SAVE_PATH)).get("tick", -1)), 100,
			"the surviving undo snapshot still holds the pre-attempt save, not the failed attempt's capture (%s)" % label)
		assert_false(gs.restore_is_pending(), "a failed restore arms nothing (%s)" % label)

		var undone: String = gs.undo_restore_backup()
		if not assert_eq(undone, String(gs.UNDO_SAVE_PATH),
				"undo is still available after the failed restore (%s)" % label):
			continue
		assert_eq(int(gs.load_game().get("tick", -1)), 100,
			"undo recovers the previous snapshot past the failed restore (%s)" % label)
		assert_true(FileAccess.file_exists(String(gs.UNDO_STAGE_PATH)),
			"the failed restore keeps its staging capture (%s)" % label)
		assert_false(FileAccess.file_exists(String(gs._copy_stale_path(String(gs.SAVE_PATH)))),
			"the staged replace's rollback left no .old sibling behind (%s)" % label)

	gs._os_has_feature_hook = previous_os_hook

	# A second, successful restore rotates the undo to the live save it
	# just replaced.
	assert_eq(gs.restore_backup(backup), backup, "the same backup restores after the failed attempt")
	assert_eq(int(gs.load_game().get("tick", -1)), 5, "the second restore applied the backup")
	assert_eq(int(gs.load_game(String(gs.UNDO_SAVE_PATH)).get("tick", -1)), 100,
		"a successful restore rotates the undo to the live save it replaced")
	assert_false(FileAccess.file_exists(String(gs.UNDO_STAGE_PATH)),
		"successful restore discards its staging file")
	_clear_backups(gs)
	_clear_undo(gs)

# ---------------------------------------------------------------------------
# Flow 3g7: a failed restore never displaces an occupied undo slot; the
# newest colony's capture stays in staging (issue #595 review)
# ---------------------------------------------------------------------------
# The deepest compound shape: an occupied undo slot (an earlier restore's
# snapshot), a kept capture in the staging slot from an earlier failed
# restore, and a new failed restore whose staging write overwrites the kept
# capture. The undo slot holds the previous undo snapshot a failed restore
# must never replace or remove, so the kept capture is dropped instead of
# moved, and the failed restore's own capture — the newest colony — stays in
# the staging slot as the in-app recovery copy.

func flow_failed_restore_keeps_occupied_undo_slot(gs: Node) -> void:
	print("\n=== Flow 3g7: a failed restore keeps an occupied undo slot and its own capture (issue #595 review) ===")
	gs.clear_game()
	_clear_backups(gs)
	_clear_undo(gs)
	gs._backup_counter = 0

	# An earlier successful restore fills the undo slot with the save it
	# replaced (tick 100), leaving the live save at tick 5.
	gs.save_game({"tick": 5, "resources": {"wood": 1}, "harvested": {}, "workers": [], "tiles": [], "builds": [], "events": [], "save_version": 2})
	var backup: String = gs.backup_save()
	if not assert_true(not backup.is_empty(), "backup exists for the occupied-undo flow"):
		return
	gs.save_game({"tick": 100, "resources": {"wood": 1}, "harvested": {}, "workers": [], "tiles": [], "builds": [], "events": [], "save_version": 2})
	if not assert_true(not gs.restore_backup().is_empty(), "the first restore lands"):
		return
	assert_eq(int(gs.load_game(String(gs.UNDO_SAVE_PATH)).get("tick", -1)), 100,
		"the undo slot holds the first restore's pre-restore save")
	gs.clear_restore_pending()

	# Progress the colony, then a first failed restore keeps tick 200 in the
	# staging slot as a kept capture.
	gs.save_game({"tick": 200, "resources": {"wood": 1}, "harvested": {}, "workers": [], "tiles": [], "builds": [], "events": [], "save_version": 2})
	var live_tmp := String(gs._copy_tmp_path(String(gs.SAVE_PATH)))
	var previous_rename: Callable = gs._rename_hook
	gs._rename_hook = func(from_path: String, to_path: String) -> int:
		if from_path == live_tmp and to_path == String(gs.SAVE_PATH):
			return ERR_FILE_CANT_WRITE
		return gs._rename_file(from_path, to_path)
	assert_eq(gs.restore_backup(backup), "", "the first failed restore fails")
	assert_eq(int(gs.load_game(String(gs.UNDO_STAGE_PATH)).get("tick", -1)), 200,
		"the first failed restore keeps its capture in the staging slot")

	# Progress again: the second failed restore's staging write overwrites
	# the kept capture, and its live write fails against the occupied undo
	# slot — the undo snapshot must survive, and the newest capture (tick
	# 300) must stay in the staging slot.
	gs.save_game({"tick": 300, "resources": {"wood": 1}, "harvested": {}, "workers": [], "tiles": [], "builds": [], "events": [], "save_version": 2})
	assert_eq(gs.restore_backup(backup), "", "the second failed restore fails")
	gs._rename_hook = previous_rename

	assert_eq(int(gs.load_game().get("tick", -1)), 300, "the failed restores leave the live save untouched")
	assert_eq(int(gs.load_game(String(gs.UNDO_STAGE_PATH)).get("tick", -1)), 300,
		"the staging slot holds the newest capture, not the dropped kept capture")
	assert_eq(int(gs.load_game(String(gs.UNDO_SAVE_PATH)).get("tick", -1)), 100,
		"a failed restore never displaces the occupied undo snapshot")
	assert_true(gs.has_restore_undo(), "the captures are still surfaced as an undo")
	assert_false(gs.restore_is_pending(), "a failed restore arms nothing")
	_clear_backups(gs)
	_clear_undo(gs)

# ---------------------------------------------------------------------------
# Flow 3g8: a restore aborts before the replacement when the stage
# designation cannot be made durable (issue #618 review)
# ---------------------------------------------------------------------------
# The sidecar tie must be durable before the live save is replaced: a landed
# replacement whose capture has no persisted recovery metadata strands the
# undo a fresh instance needs, because the capture can no longer be tied to
# the live save it applies over. Aborting leaves the live save untouched and
# the staging capture — a duplicate of it — as the reapply copy.

func flow_restore_aborts_when_the_stage_designation_fails(gs: Node) -> void:
	print("\n=== Flow 3g8: a restore aborts when the stage designation is not durable (issue #618 review) ===")
	gs.clear_game()
	_clear_backups(gs)
	_clear_undo(gs)
	gs._backup_counter = 0

	gs.save_game({"tick": 5, "resources": {"wood": 1}, "harvested": {}, "workers": [], "tiles": [], "builds": [], "events": [], "save_version": 2})
	var backup: String = gs.backup_save()
	if not assert_true(not backup.is_empty(), "backup exists for the designation-failure flow"):
		return
	gs.save_game({"tick": 100, "resources": {"wood": 1}, "harvested": {}, "workers": [], "tiles": [], "builds": [], "events": [], "save_version": 2})

	# Fail only the sidecar write: the staging capture lands, but the
	# designation cannot, so the restore must abort before the replacement.
	var sidecar_tmp_prefix := String(gs._copy_tmp_path(String(gs.UNDO_IDENTITY_PATH)))
	var previous_hook: Callable = gs._copy_write_hook
	gs._copy_write_hook = func(tmp_path: String, content: String) -> bool:
		if tmp_path.begins_with(sidecar_tmp_prefix):
			return false
		return gs._copy_write_impl(tmp_path, content)
	assert_eq(gs.restore_backup(backup), "",
		"the restore aborts when the stage designation is not durable")
	gs._copy_write_hook = previous_hook

	assert_eq(int(gs.load_game().get("tick", -1)), 100,
		"the aborted restore leaves the live save untouched")
	assert_true(FileAccess.file_exists(String(gs.UNDO_STAGE_PATH)),
		"the aborted restore keeps its staging capture")
	assert_eq(int(gs.load_game(String(gs.UNDO_STAGE_PATH)).get("tick", -1)), 100,
		"the staging capture duplicates the untouched live save")
	assert_false(FileAccess.file_exists(String(gs.UNDO_SAVE_PATH)),
		"the aborted restore promotes nothing into the undo slot")
	assert_false(gs.restore_is_pending(),
		"the aborted restore arms no revert flag")
	assert_eq(gs.list_backups().size(), 1,
		"the backup survives the aborted restore")

	# Once the storage recovers, the same restore lands and its promotion
	# makes the pre-restore capture undoable again.
	assert_eq(gs.restore_backup(backup), backup,
		"the retried restore lands once the sidecar write succeeds")
	assert_eq(int(gs.load_game().get("tick", -1)), 5,
		"the retried restore applies the backup")
	_clear_backups(gs)
	_clear_undo(gs)

# ---------------------------------------------------------------------------
# Flow 3g9: a failed undo re-designation keeps the capture recoverable
# (issue #618 review)
# ---------------------------------------------------------------------------
# The promotion's "undo" re-designation is the last metadata write of a
# landed restore. If it fails, the sidecar keeps its prior "stage"
# designation and the staging capture stays put, so a fresh instance can
# still apply the promoted capture instead of refusing it over a live save
# it cannot tie the capture to.

func flow_failed_redesignation_keeps_the_capture_recoverable(gs: Node) -> void:
	print("\n=== Flow 3g9: a failed undo re-designation keeps the capture recoverable (issue #618 review) ===")
	gs.clear_game()
	_clear_backups(gs)
	_clear_undo(gs)
	gs._backup_counter = 0

	gs.save_game({"tick": 5, "resources": {"wood": 1}, "harvested": {}, "workers": [], "tiles": [], "builds": [], "events": [], "save_version": 2})
	var backup: String = gs.backup_save()
	if not assert_true(not backup.is_empty(), "backup exists for the re-designation-failure flow"):
		return
	gs.save_game({"tick": 100, "resources": {"wood": 1}, "harvested": {}, "workers": [], "tiles": [], "builds": [], "events": [], "save_version": 2})

	# Fail every sidecar write after the stage designation: the promotion's
	# "undo" re-designation and the post-restore re-confirmation. A landed
	# restore whose metadata updates all fail must still keep a recoverable
	# designation and capture (issue #618 review).
	var sidecar_tmp_prefix := String(gs._copy_tmp_path(String(gs.UNDO_IDENTITY_PATH)))
	var sidecar_writes := {"count": 0}
	var previous_hook: Callable = gs._copy_write_hook
	gs._copy_write_hook = func(tmp_path: String, content: String) -> bool:
		if tmp_path.begins_with(sidecar_tmp_prefix):
			sidecar_writes["count"] += 1
			if sidecar_writes["count"] >= 2:
				return false
		return gs._copy_write_impl(tmp_path, content)
	assert_eq(gs.restore_backup(backup), backup,
		"the restore lands even when the undo re-designation write fails")
	gs._copy_write_hook = previous_hook

	assert_eq(int(gs.load_game().get("tick", -1)), 5,
		"the landed restore applied the backup")
	assert_eq(int(gs.load_game(String(gs.UNDO_SAVE_PATH)).get("tick", -1)), 100,
		"the promotion landed the capture in the undo slot")
	assert_eq(int(gs.load_game(String(gs.UNDO_STAGE_PATH)).get("tick", -1)), 100,
		"the failed re-designation keeps the staging capture")
	var sidecar: Dictionary = gs._read_restore_identity_metadata()
	assert_eq(String(sidecar.get("capture", "")), "stage",
		"the failed re-designation keeps a recoverable designation")

	# A fresh instance recovers the pre-restore save through the kept
	# designation instead of refusing the capture over an untied live save.
	var fresh = gs.get_script().new()
	fresh.use_local_storage = false
	assert_false(fresh.load_game().is_empty(),
		"fixture: a fresh instance loads the restored save")
	assert_eq(fresh.undo_restore_backup(), String(fresh.UNDO_STAGE_PATH),
		"a fresh instance applies the kept designation's staging capture")
	assert_eq(int(fresh.load_game().get("tick", -1)), 100,
		"the fresh instance recovers the pre-restore colony")
	fresh.free()
	_clear_backups(gs)
	_clear_undo(gs)

# ---------------------------------------------------------------------------
# Flow 3g10: a Windows double-rename failure on the undo re-designation
# restores the prior sidecar instead of vacating it (issue #618 review)
# ---------------------------------------------------------------------------
# _replace_text_file()'s Windows double failure vacates the destination and
# strands the previous bytes at a dot-prefixed sibling no reader consults
# again. For the sidecar that would strand the tie a fresh instance needs to
# apply the promoted capture, so the preserving write restores the prior
# bytes before reporting the failure.

func flow_redesignation_double_rename_failure_keeps_the_prior_sidecar(gs: Node) -> void:
	print("\n=== Flow 3g10: a double-rename failure on the undo re-designation keeps the prior sidecar (issue #618 review) ===")
	gs.clear_game()
	_clear_backups(gs)
	_clear_undo(gs)
	var sidecar_path := String(gs.UNDO_IDENTITY_PATH)
	if FileAccess.file_exists(sidecar_path):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(sidecar_path))
	gs._backup_counter = 0

	gs.save_game({"tick": 5, "resources": {"wood": 1}, "harvested": {}, "workers": [], "tiles": [], "builds": [], "events": [], "save_version": 2})
	var backup: String = gs.backup_save()
	if not assert_true(not backup.is_empty(), "backup exists for the double-rename-failure flow"):
		return
	gs.save_game({"tick": 100, "resources": {"wood": 1}, "harvested": {}, "workers": [], "tiles": [], "builds": [], "events": [], "save_version": 2})

	# Fail every rename into the sidecar after its first placement: the stage
	# designation lands, then the promotion's "undo" re-designation and the
	# post-restore re-confirmation both hit the Windows double failure.
	var previous_os_hook: Callable = gs._os_has_feature_hook
	var previous_rename: Callable = gs._rename_hook
	var sidecar_placements := {"count": 0}
	gs._os_has_feature_hook = func(feature: String) -> bool: return feature == "windows"
	gs._rename_hook = func(from_path: String, to_path: String) -> int:
		if to_path == sidecar_path and from_path != sidecar_path:
			sidecar_placements["count"] += 1
			if int(sidecar_placements["count"]) > 1:
				return ERR_FILE_CANT_WRITE
		return gs._rename_file(from_path, to_path)
	assert_eq(gs.restore_backup(backup), backup,
		"the restore lands even when the re-designation double rename fails")
	gs._os_has_feature_hook = previous_os_hook
	gs._rename_hook = previous_rename

	assert_eq(int(gs.load_game().get("tick", -1)), 5,
		"the landed restore applied the backup")
	assert_eq(int(gs.load_game(String(gs.UNDO_SAVE_PATH)).get("tick", -1)), 100,
		"the promotion landed the capture in the undo slot")
	assert_eq(int(gs.load_game(String(gs.UNDO_STAGE_PATH)).get("tick", -1)), 100,
		"the failed re-designation keeps the staging capture")
	assert_true(FileAccess.file_exists(sidecar_path),
		"the double failure restores the prior sidecar instead of vacating it")
	var sidecar: Dictionary = gs._read_restore_identity_metadata()
	assert_eq(String(sidecar.get("capture", "")), "stage",
		"the restored prior designation still names the staging slot")
	assert_eq(String(sidecar.get("identity", "")), gs.live_save_identity(),
		"the restored prior designation still names the restored live save")

	# A fresh instance recovers through the restored designation instead of
	# refusing the capture over a live save it cannot tie to.
	var fresh = gs.get_script().new()
	fresh.use_local_storage = false
	assert_false(fresh.load_game().is_empty(),
		"fixture: a fresh instance loads the restored save")
	assert_eq(fresh.undo_restore_backup(), String(fresh.UNDO_STAGE_PATH),
		"a fresh instance applies the restored designation's staging capture")
	assert_eq(int(fresh.load_game().get("tick", -1)), 100,
		"the fresh instance recovers the pre-restore colony")
	fresh.free()
	_remove_text_strays(gs, sidecar_path)
	DirAccess.remove_absolute(ProjectSettings.globalize_path(sidecar_path))
	_clear_backups(gs)
	_clear_undo(gs)

# ---------------------------------------------------------------------------
# Flow 3g3: a restore that lands but cannot promote its capture keeps the
# staged copy recoverable through Undo Restore (issue #595)
# ---------------------------------------------------------------------------
# The narrow arm issue #595 review flagged: the restore overwrote the live
# save, then the promotion into the undo slot failed. The kept staging
# capture is the only copy of the replaced save, so has_restore_undo() and
# undo_restore_backup() fall back to it instead of leaving it recoverable
# only by hand — and the revert flag stays armed, so a restored save the
# load gates reject still reverts through it (issue #525).

func flow_restore_landed_but_promotion_fails(gs: Node) -> void:
	print("\n=== Flow 3g3: a landed restore with a failed promotion recovers through staging (issue #595) ===")
	gs.clear_game()
	_clear_backups(gs)
	_clear_undo(gs)
	gs._backup_counter = 0

	gs.save_game({"tick": 5, "resources": {"wood": 1}, "harvested": {}, "workers": [], "tiles": [], "builds": [], "events": [], "save_version": 2})
	var backup: String = gs.backup_save()
	if not assert_true(not backup.is_empty(), "backup exists for the promotion-failure flow"):
		return
	gs.save_game({"tick": 100, "resources": {"wood": 1}, "harvested": {}, "workers": [], "tiles": [], "builds": [], "events": [], "save_version": 2})
	assert_true(not gs.snapshot_for_restore().is_empty(), "undo slot seeded for the promotion-failure flow")
	gs.save_game({"tick": 200, "resources": {"wood": 1}, "harvested": {}, "workers": [], "tiles": [], "builds": [], "events": [], "save_version": 2})

	# Fail only the promotion: the temp write of the copy whose
	# destination is the undo slot. Staging and the live replacement
	# still run.
	var promotion_tmp := String(gs._copy_tmp_path(String(gs.UNDO_SAVE_PATH)))
	var previous_hook: Callable = gs._copy_write_hook
	gs._copy_write_hook = func(tmp_path: String, content: String) -> bool:
		if tmp_path == promotion_tmp:
			return false
		return gs._copy_write_impl(tmp_path, content)
	assert_eq(gs.restore_backup(backup), backup,
		"the restore lands even when the promotion write fails")
	gs._copy_write_hook = previous_hook
	assert_eq(int(gs.load_game().get("tick", -1)), 5, "the landed restore applied the backup")
	assert_true(gs.restore_is_pending(),
		"a landed restore arms the revert flag even when its promotion failed")
	assert_true(gs.has_restore_undo(), "the kept staging capture is surfaced as an undo")

	var undone: String = gs.undo_restore_backup()
	if not assert_eq(undone, String(gs.UNDO_STAGE_PATH),
			"undo falls back to the kept staging capture"):
		_clear_backups(gs)
		_clear_undo(gs)
		return
	assert_eq(int(gs.load_game().get("tick", -1)), 200,
			"undo recovers the pre-restore live save from the staging slot")
	assert_false(FileAccess.file_exists(String(gs.UNDO_STAGE_PATH)),
		"undo consumes the staging capture")
	assert_false(gs.has_restore_undo(), "no undo remains once the staging capture is consumed")
	assert_false(gs.restore_is_pending(), "undoing the kept capture clears the revert flag")
	_clear_backups(gs)
	_clear_undo(gs)

# ---------------------------------------------------------------------------
# Flow 3g4: a failed restore that captured nothing never drops a staging
# slot it did not write (issue #595 review)
# ---------------------------------------------------------------------------
# The failed-restore arm used to discard the staging slot unconditionally,
# so a restore that never wrote it — because there was no live save to
# stage — destroyed a kept promotion-failure capture sitting there.

func flow_failed_restore_keeps_foreign_staging_capture(gs: Node) -> void:
	print("\n=== Flow 3g4: a failed restore never drops a staging capture it did not write (issue #595) ===")
	gs.clear_game()
	_clear_backups(gs)
	_clear_undo(gs)

	gs.save_game({"tick": 5, "resources": {"wood": 1}, "harvested": {}, "workers": [], "tiles": [], "builds": [], "events": [], "save_version": 2})
	var backup: String = gs.backup_save()
	if not assert_true(not backup.is_empty(), "backup exists for the foreign-capture flow"):
		return
	gs.save_game({"tick": 100, "resources": {"wood": 1}, "harvested": {}, "workers": [], "tiles": [], "builds": [], "events": [], "save_version": 2})
	gs.save_game({"tick": 200, "resources": {"wood": 1}, "harvested": {}, "workers": [], "tiles": [], "builds": [], "events": [], "save_version": 2})

	# Promotion fails: the live save (tick 200) stays in the staging slot
	# as the only copy of the replaced save.
	var promotion_tmp := String(gs._copy_tmp_path(String(gs.UNDO_SAVE_PATH)))
	var previous_hook: Callable = gs._copy_write_hook
	gs._copy_write_hook = func(tmp_path: String, content: String) -> bool:
		if tmp_path == promotion_tmp:
			return false
		return gs._copy_write_impl(tmp_path, content)
	var landed: String = gs.restore_backup(backup)
	gs._copy_write_hook = previous_hook
	if not assert_eq(landed, backup, "the restore lands even when the promotion write fails"):
		return

	# The live save disappears, and the next restore's live write fails:
	# that restore staged nothing, so it must not touch the kept capture.
	DirAccess.remove_absolute(ProjectSettings.globalize_path(String(gs.SAVE_PATH)))
	var live_tmp := String(gs._copy_tmp_path(String(gs.SAVE_PATH)))
	var previous_rename: Callable = gs._rename_hook
	gs._rename_hook = func(from_path: String, to_path: String) -> int:
		if from_path == live_tmp and to_path == String(gs.SAVE_PATH):
			return ERR_FILE_CANT_WRITE
		return gs._rename_file(from_path, to_path)
	assert_eq(gs.restore_backup(backup), "", "the restore fails when the live replace fails")
	gs._rename_hook = previous_rename

	assert_true(FileAccess.file_exists(String(gs.UNDO_STAGE_PATH)),
		"a failed restore that captured nothing leaves the kept capture in place")
	assert_eq(int(gs.load_game(String(gs.UNDO_STAGE_PATH)).get("tick", -1)), 200,
		"the kept capture still holds the pre-restore live save")
	assert_true(gs.has_restore_undo(), "the kept capture is still surfaced as an undo")
	_clear_backups(gs)
	_clear_undo(gs)

# ---------------------------------------------------------------------------
# Flow 3g5: a failed restore keeps its own capture in staging and moves the
# kept capture into the empty undo slot (issue #595 review)
# ---------------------------------------------------------------------------
# The reviewer's arm: the next restore's staging write overwrites the kept
# promotion-failure capture with the current live save BEFORE the restore is
# attempted. Writing the kept capture back over the staging slot would strand
# the failed restore's own capture — the pre-restore save, and in a replace
# double-failure its only in-app copy — so the kept capture moves into the
# undo slot instead (empty in the shape that produces a kept capture, since
# the promotion failure cleared it), and the failed restore's capture stays
# in the staging slot.

func flow_failed_restore_moves_kept_capture_to_undo_slot(gs: Node) -> void:
	print("\n=== Flow 3g5: a failed restore keeps its capture and moves the kept capture to the empty undo slot (issue #595 review) ===")
	gs.clear_game()
	_clear_backups(gs)
	_clear_undo(gs)
	gs._backup_counter = 0

	gs.save_game({"tick": 5, "resources": {"wood": 1}, "harvested": {}, "workers": [], "tiles": [], "builds": [], "events": [], "save_version": 2})
	var backup: String = gs.backup_save()
	if not assert_true(not backup.is_empty(), "backup exists for the kept-capture restore flow"):
		return
	gs.save_game({"tick": 100, "resources": {"wood": 1}, "harvested": {}, "workers": [], "tiles": [], "builds": [], "events": [], "save_version": 2})
	gs.save_game({"tick": 200, "resources": {"wood": 1}, "harvested": {}, "workers": [], "tiles": [], "builds": [], "events": [], "save_version": 2})

	# Promotion fails: the live save (tick 200) stays in the staging slot
	# as the only copy of the replaced save, and the undo slot is cleared.
	var promotion_tmp := String(gs._copy_tmp_path(String(gs.UNDO_SAVE_PATH)))
	var previous_hook: Callable = gs._copy_write_hook
	gs._copy_write_hook = func(tmp_path: String, content: String) -> bool:
		if tmp_path == promotion_tmp:
			return false
		return gs._copy_write_impl(tmp_path, content)
	var landed: String = gs.restore_backup(backup)
	gs._copy_write_hook = previous_hook
	if not assert_eq(landed, backup, "the restore lands even when the promotion write fails"):
		return

	# The live save still exists (tick 5). The next restore's staging write
	# overwrites the kept capture, and its live write then fails.
	var live_tmp := String(gs._copy_tmp_path(String(gs.SAVE_PATH)))
	var previous_rename: Callable = gs._rename_hook
	gs._rename_hook = func(from_path: String, to_path: String) -> int:
		if from_path == live_tmp and to_path == String(gs.SAVE_PATH):
			return ERR_FILE_CANT_WRITE
		return gs._rename_file(from_path, to_path)
	assert_eq(gs.restore_backup(backup), "", "the restore fails when the live replace fails")
	gs._rename_hook = previous_rename

	assert_eq(int(gs.load_game().get("tick", -1)), 5, "the failed restore leaves the live save untouched")
	assert_true(FileAccess.file_exists(String(gs.UNDO_STAGE_PATH)),
		"a failed restore keeps its own capture in the staging slot")
	assert_eq(int(gs.load_game(String(gs.UNDO_STAGE_PATH)).get("tick", -1)), 5,
		"the staging slot holds the failed restore's pre-restore capture, not the older kept capture")
	assert_eq(int(gs.load_game(String(gs.UNDO_SAVE_PATH)).get("tick", -1)), 200,
		"the kept capture moved into the empty undo slot instead of being written back")
	assert_true(gs.has_restore_undo(), "both captures are still surfaced as an undo")
	assert_false(gs.restore_is_pending(), "a failed restore arms nothing")

	# The kept capture stays reachable through undo: undo prefers the undo
	# slot, so it recovers the kept capture past the failed restore.
	var undone: String = gs.undo_restore_backup()
	if not assert_eq(undone, String(gs.UNDO_SAVE_PATH),
			"undo still recovers the kept capture from the undo slot"):
		_clear_backups(gs)
		_clear_undo(gs)
		return
	assert_eq(int(gs.load_game().get("tick", -1)), 200,
		"undo recovers the kept capture past the failed restore")
	_clear_backups(gs)
	_clear_undo(gs)

# ---------------------------------------------------------------------------
# Flow 3g6: a replace double-failure keeps the pre-restore capture in-app
# (issue #595 review)
# ---------------------------------------------------------------------------
# The reviewer's arm: _replace_file moves the live save aside, then both
# the move into the destination and the rollback rename fail, so the live
# save survives only in the .old sibling. The failed restore must keep the
# capture it wrote — the pre-restore save — so the undo fallback still
# recovers it in-app instead of leaving manual recovery only.

func flow_double_failure_keeps_staging_capture(gs: Node) -> void:
	print("\n=== Flow 3g6: a replace double-failure keeps the staging capture recoverable (issue #595) ===")
	gs.clear_game()
	_clear_backups(gs)
	_clear_undo(gs)

	gs.save_game({"tick": 5, "resources": {"wood": 1}, "harvested": {}, "workers": [], "tiles": [], "builds": [], "events": [], "save_version": 2})
	var backup: String = gs.backup_save()
	if not assert_true(not backup.is_empty(), "backup exists for the double-failure flow"):
		return
	gs.save_game({"tick": 200, "resources": {"wood": 1}, "harvested": {}, "workers": [], "tiles": [], "builds": [], "events": [], "save_version": 2})

	# Windows-shaped double failure (flow 3i case 4): the live save is
	# staged aside, then the move into it and the rollback rename both
	# fail, so the live save is absent and its bytes survive only in the
	# .old sibling.
	var save_stale := String(gs._copy_stale_path(String(gs.SAVE_PATH)))
	var previous_os_hook: Callable = gs._os_has_feature_hook
	gs._os_has_feature_hook = func(feature: String) -> bool: return feature == "windows"
	var previous_rename: Callable = gs._rename_hook
	gs._rename_hook = func(from_path: String, to_path: String) -> int:
		if to_path == String(gs.SAVE_PATH) and from_path != String(gs.SAVE_PATH):
			return ERR_FILE_CANT_WRITE
		return gs._rename_file(from_path, to_path)
	assert_eq(gs.restore_backup(backup), "", "the restore fails when move and rollback both fail")
	gs._rename_hook = previous_rename
	gs._os_has_feature_hook = previous_os_hook

	assert_false(FileAccess.file_exists(String(gs.SAVE_PATH)),
		"the live save is absent after the double failure")
	assert_true(FileAccess.file_exists(save_stale),
		"the live save's previous bytes survive only in the .old sibling")
	assert_true(FileAccess.file_exists(String(gs.UNDO_STAGE_PATH)),
		"the failed restore keeps the staging capture it wrote")
	assert_eq(int(gs.load_game(String(gs.UNDO_STAGE_PATH)).get("tick", -1)), 200,
		"the kept capture holds the pre-restore save")
	assert_true(gs.has_restore_undo(), "the kept capture is surfaced as an undo")
	assert_false(gs.restore_is_pending(), "a failed restore arms nothing")
	var undone: String = gs.undo_restore_backup()
	if not assert_eq(undone, String(gs.UNDO_STAGE_PATH),
			"undo falls back to the kept staging capture"):
		_clear_backups(gs)
		_clear_undo(gs)
		_remove_if_exists_path(save_stale)
		return
	assert_eq(int(gs.load_game().get("tick", -1)), 200,
		"undo recovers the pre-restore save past the double failure")
	_clear_backups(gs)
	_clear_undo(gs)
	_remove_if_exists_path(save_stale)

# ---------------------------------------------------------------------------
# Flow 3h: a failed copy never destroys the destination (issue #526)
# ---------------------------------------------------------------------------
# Regression: _copy_file() used to open the destination with
# FileAccess.WRITE, which truncates it immediately. A failure between the
# truncate and the final byte (disk full, process killed) left a zero-byte
# or partial file where a good save used to be — backup_save() could lose
# the fresh snapshot, and restore_backup() could lose the live save. The
# copy now lands in a ".tmp_" sibling, gets reopened and verified, and is
# only then renamed over the destination. Failed attempts must leave the
# destination untouched and remove the temp file.

func _save_state_a() -> Dictionary:
	return {"tick": 42, "resources": {"wood": 7}, "harvested": {}, "workers": [], "tiles": [], "builds": [], "events": [], "save_version": 2}

func _save_state_b() -> Dictionary:
	return {"tick": 99, "resources": {"wood": 8}, "harvested": {}, "workers": [], "tiles": [], "builds": [], "events": [], "save_version": 2}

# The probe destination lives in the OS temp dir, not user://:
# capture_user_data()/restore_user_data() only own the save, settings, and
# backup-prefixed files, so a crashed run must not leave this scratch file
# in a developer's real user:// directory (issue #526 review). The OS temp
# dir is where the guard's own crash journal lives, so leftovers there are
# already an accepted outcome of an interrupted run.
func _probe_dst_path() -> String:
	return OS.get_temp_dir().path_join("windowstead-copy_probe.save")

func flow_copy_failure_preserves_destination(gs: Node) -> void:
	print("\n=== Flow 3h: a failed copy never destroys the destination (issue #526) ===")
	gs.clear_game()
	_clear_backups(gs)

	# Live save (tick 42) plus a good backup of it, created while the
	# default copy hook is still in place.
	var original := _save_state_a()
	gs.save_game(original)
	var backup_path: String = gs.backup_save()
	if not assert_true(not backup_path.is_empty(), "baseline backup exists for the failure flows"):
		return

	# Progress the live save so a botched restore has something to lose.
	gs.save_game(_save_state_b())
	var probe_dst := _probe_dst_path()
	gs.save_game(_save_state_a(), probe_dst)

	var previous_hook: Callable = gs._copy_write_hook
	var failing_hooks := {
		"write that opens nothing": func(_tmp_path: String, _content: String) -> bool: return false,
		"truncated write that reports success": func(tmp_path: String, content: String) -> bool:
			# Adversarial: stores part of the payload yet claims success —
			# exactly what a lying flush/close looks like. The reopen +
			# content-equality verification in _copy_file must catch it.
			var f := FileAccess.open(tmp_path, FileAccess.WRITE)
			if f == null:
				return false
			f.store_string(content.substr(0, 3))
			f.close()
			return true,
		"write that claims success but stores nothing": func(tmp_path: String, _content: String) -> bool:
			var f := FileAccess.open(tmp_path, FileAccess.WRITE)
			if f == null:
				return false
			f.close()
			return true,
	}
	for label in failing_hooks:
		gs._copy_write_hook = failing_hooks[label]
		assert_false(gs._copy_file(String(gs.SAVE_PATH), probe_dst),
			"copy with %s returns false" % label)
		assert_eq(int(gs.load_game(probe_dst).get("tick", -1)), 42,
			"destination keeps its content after the %s" % label)
		# The restore direction is where the live save was at stake:
		# backup → SAVE_PATH truncated the save before the fix.
		assert_eq(gs.restore_backup(), "", "restore_backup returns empty on the %s" % label)
		assert_eq(int(gs.load_game().get("tick", -1)), 99,
			"live save survives the failed restore copy (%s)" % label)
		# backup_save's snapshot direction: failure must report empty, not
		# a path (restore_backup() trusts returned paths — issue #411).
		assert_eq(gs.backup_save(), "", "backup_save returns empty on the %s" % label)
		assert_eq(_tmp_file_names().size(), 0,
			"no temp files left behind by the %s" % label)
		assert_false(FileAccess.file_exists(String(gs._copy_tmp_path(probe_dst))),
			"no temp file left beside the probe destination after the %s" % label)
	gs._copy_write_hook = previous_hook

	# The successful path through the same atomic machinery still works:
	# restore recovers the tick-42 backup and leaves no temp files.
	var restored: String = gs.restore_backup()
	if assert_eq(restored, backup_path, "restore still works after the failure injections"):
		assert_eq(int(gs.load_game().get("tick", -1)), 42, "restored tick is the backup's 42")
	assert_eq(_copy_probe_text(gs), "ok", "successful _copy_file over an existing destination writes fully")
	assert_eq(_tmp_file_names().size(), 0, "no temp files left behind by the successful copy")
	assert_false(FileAccess.file_exists(String(gs._copy_tmp_path(probe_dst))),
		"no temp file left beside the probe destination after the successful copy")

	# A temp name can never be mistaken for a backup: list_backups()
	# filters on BACKUP_PREFIX, and the dot-prefixed ".tmp_" name breaks
	# that prefix even when the destination is itself a backup file.
	var tmp_name := String(gs._copy_tmp_path("user://%sdemo.save" % gs.BACKUP_PREFIX))
	assert_false(tmp_name.trim_prefix("user://").begins_with(String(gs.BACKUP_PREFIX)),
		"temp name next to a backup destination cannot match BACKUP_PREFIX",
		"got %s" % tmp_name)

	# The temp file must stay in the destination's own directory so the
	# rename never crosses filesystems — even for nested destinations.
	var nested_tmp := String(gs._copy_tmp_path("user://deep/nest/demo.save"))
	assert_eq(nested_tmp, "user://deep/nest/.tmp_demo.save",
		"temp path keeps the destination's directory for nested paths")

	gs.clear_game()
	_clear_backups(gs)
	_remove_if_exists_path(probe_dst)

# ---------------------------------------------------------------------------
# Flow 3i: a failed replace never loses the destination's previous bytes
# (issue #526 review, #534)
# ---------------------------------------------------------------------------
# POSIX rename(2) failure leaves the destination untouched, but the Windows
# engine (pinned 4.7.1-stable DirAccessWindows::rename) removes an existing
# destination BEFORE its MoveFileW call — its ReplaceFileW branch only
# serves case-only name changes, which our distinct ".tmp_" names never
# are — so a move failing after that removal used to destroy the live save.
# _replace_file() instead stages the destination aside as the dot-prefixed
# ".tmp_<dst>.old" sibling when OS.has_feature("windows") reports Windows:
# a failing move moves the staged bytes back, and the double failure keeps
# them in the staged file (the destination's PREVIOUS bytes, not a second
# copy of the source) until the next copy for the destination supersedes
# them. No CI job executes GDScript on Windows (runtime coverage is tracked
# in #533), so the arms are driven with the _os_has_feature_hook and
# _rename_hook seams — a same-directory rename cannot portably be made to
# fail for real.

func flow_rename_failure_preserves_destination(gs: Node) -> void:
	print("\n=== Flow 3i: a failed replace preserves the destination's previous bytes (issue #534) ===")
	gs.clear_game()
	_clear_backups(gs)

	var original := _save_state_a()
	gs.save_game(original)
	var backup_path: String = gs.backup_save()
	if not assert_true(not backup_path.is_empty(), "baseline backup exists for the rename-failure flows"):
		return
	# Progress the live save so the copy under test has different content
	# to publish than the destination already holds.
	gs.save_game(_save_state_b())

	var probe_dst := _probe_dst_path()
	gs.save_game(_save_state_a(), probe_dst)
	var tmp_path := String(gs._copy_tmp_path(probe_dst))
	var stale_path := String(gs._copy_stale_path(probe_dst))
	var previous_hook: Callable = gs._rename_hook
	var previous_os_hook: Callable = gs._os_has_feature_hook

	# 1) POSIX-shaped failure: the rename reports an error and the
	#    destination survives untouched. The temp is dropped — safe, because
	#    the source still holds byte-identical content.
	gs._rename_hook = func(_from_path: String, _to_path: String) -> int:
		return ERR_FILE_CANT_WRITE
	assert_false(gs._copy_file(String(gs.SAVE_PATH), probe_dst),
		"copy with a failing rename returns false")
	assert_eq(int(gs.load_game(probe_dst).get("tick", -1)), 42,
		"destination keeps its content after a failing rename")
	assert_false(FileAccess.file_exists(tmp_path),
		"temp is dropped after a POSIX-shaped rename failure")

	# 2) Windows-shaped replace with real renames: the destination is
	#    staged aside, the temp moves over the now-absent destination (the
	#    engine has no existing destination to remove), and the staged file
	#    is dropped.
	gs._rename_hook = previous_hook
	gs._os_has_feature_hook = func(feature: String) -> bool: return feature == "windows"
	assert_true(gs._copy_file(String(gs.SAVE_PATH), probe_dst),
		"windows-stubbed copy over an existing destination succeeds")
	assert_eq(int(gs.load_game(probe_dst).get("tick", -1)), 99,
		"staged replace wrote the full source content")
	assert_false(FileAccess.file_exists(tmp_path), "no temp file after the staged success")
	assert_false(FileAccess.file_exists(stale_path), "no staged file after the staged success")

	# 3) Windows move failure: the staging rename is real, the move into
	#    the destination is emulated to fail — the exact window where the
	#    engine used to destroy the destination after removing it. The
	#    staged previous bytes must be moved back, so the destination still
	#    holds its OLD content, and the temp is dropped (the source still
	#    holds the new content, so keeping it could only create litter).
	gs.save_game(_save_state_a(), probe_dst)
	gs._rename_hook = func(from_path: String, to_path: String) -> int:
		if from_path == tmp_path and to_path == probe_dst:
			return ERR_FILE_CANT_WRITE
		return gs._rename_file(from_path, to_path)
	assert_false(gs._copy_file(String(gs.SAVE_PATH), probe_dst),
		"copy reports failure when the staged move fails")
	assert_eq(int(gs.load_game(probe_dst).get("tick", -1)), 42,
		"failed staged move restores the destination's previous bytes")
	assert_false(FileAccess.file_exists(tmp_path), "no temp file after the staged move failure")
	assert_false(FileAccess.file_exists(stale_path), "no staged file left after the restore")

	# 3b) Staging-rename failure: the destination cannot even be moved
	#     aside. The copy must report failure with the destination intact
	#     and the temp dropped — no rename toward the destination was ever
	#     attempted, so no engine-side remove enters the picture.
	gs._rename_hook = func(from_path: String, to_path: String) -> int:
		if to_path == stale_path:
			return ERR_FILE_CANT_WRITE
		return gs._rename_file(from_path, to_path)
	assert_false(gs._copy_file(String(gs.SAVE_PATH), probe_dst),
		"copy reports failure when the staging rename fails")
	assert_eq(int(gs.load_game(probe_dst).get("tick", -1)), 42,
		"destination keeps its content when the staging rename fails")
	assert_false(FileAccess.file_exists(tmp_path), "no temp left after a staging-rename failure")
	assert_false(FileAccess.file_exists(stale_path), "no staged file was created by the failed staging")

	# 4) Double failure: the move into the destination AND the restore
	#    rename both fail. The copy reports failure, the destination is
	#    absent, and the previous bytes survive at the recoverable staged
	#    path — the old flow kept a copy of the SOURCE instead, which
	#    preserved nothing that was at risk (issue #534).
	gs._rename_hook = func(from_path: String, to_path: String) -> int:
		if to_path == probe_dst and from_path != probe_dst:
			return ERR_FILE_CANT_WRITE
		return gs._rename_file(from_path, to_path)
	assert_false(gs._copy_file(String(gs.SAVE_PATH), probe_dst),
		"copy reports failure when move and restore both fail")
	assert_false(FileAccess.file_exists(probe_dst),
		"the destination is absent when both the move and the restore fail")
	assert_false(FileAccess.file_exists(tmp_path),
		"no temp is kept when the source still holds the new content")
	assert_true(FileAccess.file_exists(stale_path),
		"previous bytes survive in the staged file when even the restore fails")

	# 5) A leftover ".old.write-" variant from an earlier text replacement
	#    is superseded by the next copy for this destination, not kept to
	#    outrank the freshly staged plain sibling on a stamp tie
	#    (issue #618 review).
	var variant_path := stale_path + ".write-123-1"
	_write_stray(gs, variant_path, JSON.stringify(_save_state_a()))
	gs._rename_hook = previous_hook
	assert_true(gs._copy_file(String(gs.SAVE_PATH), probe_dst),
		"copy over the absent destination succeeds")
	assert_false(FileAccess.file_exists(variant_path),
		"the superseded variant sibling is removed by the copy")
	assert_false(FileAccess.file_exists(stale_path),
		"the superseded plain staged sibling is removed by the copy")
	assert_eq(int(gs.load_game(probe_dst).get("tick", -1)), 99,
		"the destination holds the source content")
	assert_eq(int(gs.load_game(stale_path).get("tick", -1)), 42,
		"the staged file holds the destination's previous content")
	var stale_for_backup := String(gs._copy_stale_path("user://%sdemo.save" % gs.BACKUP_PREFIX))
	assert_false(stale_for_backup.trim_prefix("user://").begins_with(String(gs.BACKUP_PREFIX)),
		"a staged name cannot match BACKUP_PREFIX even for a backup-shaped destination",
		"got %s" % stale_for_backup)
	assert_true(stale_path.get_file().begins_with("."),
		"the staged name is dot-prefixed so backup listings skip it")

	# 5) Cleanup: the next successful copy for the same destination picks
	#    the staged leftover up. The destination is absent (post-double-
	#    failure), so this runs the plain-rename branch — which must still
	#    drop the superseded staged file.
	var rename_calls := {"n": 0}
	gs._rename_hook = func(from_path: String, to_path: String) -> int:
		rename_calls["n"] = int(rename_calls["n"]) + 1
		return gs._rename_file(from_path, to_path)
	assert_true(gs._copy_file(String(gs.SAVE_PATH), probe_dst),
		"a later copy for the same destination succeeds again")
	assert_eq(int(rename_calls["n"]), 1,
		"the recovery copy with the destination absent uses exactly one rename (plain branch)")
	assert_eq(int(gs.load_game(probe_dst).get("tick", -1)), 99,
		"the recovering copy wrote the source content")
	assert_false(FileAccess.file_exists(stale_path),
		"the successful copy removed the staged leftover")
	assert_false(FileAccess.file_exists(tmp_path), "no temp left by the recovering copy")

	# 5b) Same pickup when the destination exists again: the staged
	#     replace supersedes a stale sibling (sentinel written by hand to
	#     stand in for an older double failure) up front.
	gs.save_game(_save_state_a(), probe_dst)
	var sentinel := FileAccess.open(stale_path, FileAccess.WRITE)
	if assert_true(sentinel != null, "staged sentinel for the supersede arm can be opened"):
		sentinel.store_string("stale")
		sentinel.close()
		assert_true(gs._copy_file(String(gs.SAVE_PATH), probe_dst),
			"staged replace succeeds beside a stale sibling")
		assert_false(FileAccess.file_exists(stale_path),
			"staged replace superseded the stale sibling")
		assert_eq(int(gs.load_game(probe_dst).get("tick", -1)), 99,
			"supersede arm wrote the source content")

	# 5c) And on the non-staging (POSIX-shaped) branch the same pickup
	#     applies, so a staged leftover can never outlive one successful
	#     copy on any platform.
	gs._os_has_feature_hook = previous_os_hook
	_remove_if_exists_path(probe_dst)
	sentinel = FileAccess.open(stale_path, FileAccess.WRITE)
	if assert_true(sentinel != null, "staged sentinel for the POSIX pickup arm can be opened"):
		sentinel.store_string("stale")
		sentinel.close()
		assert_true(gs._copy_file(String(gs.SAVE_PATH), probe_dst),
			"POSIX-shaped copy succeeds with the destination absent")
		assert_false(FileAccess.file_exists(stale_path),
			"the POSIX-shaped success also removes the staged leftover")

	# 6) Saves must never close the recovery window a double failure
	#    opens: save_game() (the autosave/manual-save path) writes its
	#    destination directly and never routes through _replace_file(),
	#    so a staged sibling at the save path survives it, intact, until
	#    an explicit backup/restore action targets that destination
	#    again (issue #534 review).
	var save_stale := String(gs._copy_stale_path(String(gs.SAVE_PATH)))
	var save_tmp := String(gs._copy_tmp_path(String(gs.SAVE_PATH)))
	sentinel = FileAccess.open(save_stale, FileAccess.WRITE)
	if assert_true(sentinel != null, "staged sentinel at the save destination can be created"):
		sentinel.store_string("previous-live-bytes")
		sentinel.close()
		assert_true(gs.save_game(_save_state_b()),
			"save_game succeeds with a staged sibling at its destination")
		assert_true(FileAccess.file_exists(save_stale),
			"save_game never removes the staged sibling holding the last previous bytes")
		assert_eq(FileAccess.get_file_as_string(save_stale), "previous-live-bytes",
			"save_game leaves the staged sibling's content untouched")
		assert_false(FileAccess.file_exists(save_tmp),
			"save_game creates no temp sibling of its own")
		_remove_if_exists_path(save_stale)

	gs._rename_hook = previous_hook
	gs._os_has_feature_hook = previous_os_hook
	_remove_if_exists_path(tmp_path)
	_remove_if_exists_path(stale_path)
	_remove_if_exists_path(probe_dst)
	gs.clear_game()
	_clear_backups(gs)

# ---------------------------------------------------------------------------
# Flow 3j: a crash between the stage-aside rename and the move-in strands the
# previous bytes in a sibling the fresh instance adopts at startup
# ---------------------------------------------------------------------------
# The Windows replace window (issue #618 review): DirAccessWindows::rename
# removes an existing destination before moving, so a replace stages the
# destination aside first. A process that dies between the two renames leaves
# the destination absent with its previous bytes only in the dot-prefixed
# sibling, and the in-memory recovery map dies with the process.
# recover_stranded_staging_files() adopts those siblings back onto absent
# destinations at startup, so a fresh instance finds the colony instead of
# treating it as lost.

func flow_stranded_staging_files_adopted_at_startup(gs: Node) -> void:
	print("\n=== Flow 3j: a crash between stage-aside and move-in strands bytes the fresh instance adopts (issue #618 review) ===")
	gs.clear_game()
	_clear_backups(gs)
	_clear_undo(gs)
	gs._backup_counter = 0

	gs.save_game(_save_state_a())
	var backup_path: String = gs.backup_save()
	if not assert_true(not backup_path.is_empty(), "backup exists for the stranded-staging flow"):
		return
	gs.save_game(_save_state_b())

	# The crash window on the live save: the stage-aside rename lands, then
	# both the move-in and the in-process restore fail, so the process "dies"
	# with the live path absent and the previous bytes only in the sibling.
	var save_stray := String(gs._copy_stale_path(String(gs.SAVE_PATH)))
	var previous_os_hook: Callable = gs._os_has_feature_hook
	var previous_rename: Callable = gs._rename_hook
	gs._os_has_feature_hook = func(feature: String) -> bool: return feature == "windows"
	gs._rename_hook = func(from_path: String, to_path: String) -> int:
		if to_path == String(gs.SAVE_PATH) and from_path != String(gs.SAVE_PATH):
			return ERR_FILE_CANT_WRITE
		return gs._rename_file(from_path, to_path)
	assert_false(gs.save_game(_save_state_a()),
		"the stranded live-save write reports failure")
	gs._os_has_feature_hook = previous_os_hook
	gs._rename_hook = previous_rename

	assert_false(FileAccess.file_exists(String(gs.SAVE_PATH)),
		"the live save is absent while the sibling holds the previous bytes")
	assert_true(FileAccess.file_exists(save_stray),
		"the previous save is stranded in the staging sibling")
	var stray_payload: Variant = JSON.parse_string(FileAccess.get_file_as_string(save_stray))
	assert_true(stray_payload is Dictionary, "the sibling holds parseable save JSON")
	assert_eq(int((stray_payload as Dictionary).get("tick", -1)), 99,
		"the sibling holds the destination's previous content")

	# Strays for the recovery slots too: the undo staging slot and the
	# identity sidecar strand the same way through their own replaces.
	var stage_stray := String(gs._copy_stale_path(String(gs.UNDO_STAGE_PATH)))
	var sidecar_stray := String(gs._copy_stale_path(String(gs.UNDO_IDENTITY_PATH)))
	_write_stray(gs, stage_stray, "stage-capture")
	_write_stray(gs, sidecar_stray, "{\"identity\":\"x\"}")

	# A fresh instance — the in-memory recovery map is gone — adopts every
	# stranded sibling whose destination is absent.
	var fresh = gs.get_script().new()
	fresh.use_local_storage = false
	var adopted: Array[String] = fresh.recover_stranded_staging_files()
	assert_eq(adopted, [String(fresh.SAVE_PATH), String(fresh.UNDO_STAGE_PATH),
			String(fresh.UNDO_IDENTITY_PATH)],
		"the fresh instance adopts every absent destination's sibling")
	assert_eq(int(fresh.load_game().get("tick", -1)), 99,
		"the fresh instance recovers the previous colony, not the interrupted write")
	assert_false(FileAccess.file_exists(save_stray), "the adopted save sibling is consumed")
	assert_false(FileAccess.file_exists(stage_stray), "the adopted stage sibling is consumed")
	assert_false(FileAccess.file_exists(sidecar_stray), "the adopted sidecar sibling is consumed")
	assert_eq(FileAccess.get_file_as_string(String(fresh.UNDO_STAGE_PATH)), "stage-capture",
		"the adopted staging slot holds the sibling's bytes")

	# A destination that exists wins: its sibling is stale and stays.
	fresh.save_game(_save_state_b())
	_write_stray(gs, save_stray, "stale-sibling")
	var adopted_again: Array[String] = fresh.recover_stranded_staging_files()
	assert_true(adopted_again.is_empty(), "an existing destination is never adopted over")
	assert_true(FileAccess.file_exists(save_stray), "the stale sibling stays for the next replace")
	assert_eq(int(fresh.load_game().get("tick", -1)), 99,
		"the existing save keeps its content")

	fresh.free()
	_remove_if_exists_path(save_stray)
	_remove_if_exists_path(stage_stray)
	_remove_if_exists_path(sidecar_stray)
	gs.clear_game()
	_remove_recovery_metadata(gs)
	_clear_backups(gs)
	_clear_undo(gs)

# ---------------------------------------------------------------------------
# Flow 3j3: the ".old.write-" variant sibling and the non-stray names the
# sweep must ignore (issue #618 review)
# ---------------------------------------------------------------------------

func flow_stranded_variant_sibling_adopted(gs: Node) -> void:
	print("\n=== Flow 3j3: a .old.write- variant sibling is adopted like the plain one (issue #618 review) ===")
	gs.clear_game()
	_clear_backups(gs)
	_clear_undo(gs)
	assert_eq(gs._recovery_stray_destination("user://.tmp_windowstead.save.old.write-123-1"),
		String(gs.SAVE_PATH), "the variant sibling names the plain destination")
	assert_eq(gs._recovery_stray_destination("user://.tmp_windowstead.save.write-7-1"),
		"", "a new-payload temp is not a recovery stray")
	assert_eq(gs._recovery_stray_destination("user://windowstead.save.deleting-1-1"),
		"", "a deliberate-removal sibling is not a recovery stray")
	var variant_stray := String(gs._copy_stale_path(String(gs.SAVE_PATH))) + ".write-123-1"
	_write_stray(gs, variant_stray, JSON.stringify(_save_state_b()))
	# A stray whose derived destination is not a recovery destination is never
	# adopted, even with its destination absent: backups are unique per name.
	var backup_stray := String(gs._copy_stale_path("user://%sdemo.save" % gs.BACKUP_PREFIX))
	_write_stray(gs, backup_stray, "backup-stray")
	var fresh = gs.get_script().new()
	fresh.use_local_storage = false
	var adopted: Array[String] = fresh.recover_stranded_staging_files()
	assert_eq(adopted, [String(fresh.SAVE_PATH)],
		"the variant sibling is adopted onto the absent destination")
	assert_eq(int(fresh.load_game().get("tick", -1)), 99,
		"the adopted variant holds the previous bytes")
	assert_true(FileAccess.file_exists(backup_stray),
		"an out-of-list destination's sibling is never adopted")
	# The newest of a plain and a variant sibling wins: the variant is written
	# after the plain one, so its bytes are the more recent previous content.
	DirAccess.remove_absolute(ProjectSettings.globalize_path(String(fresh.SAVE_PATH)))
	var plain_stray := String(gs._copy_stale_path(String(gs.SAVE_PATH)))
	_write_stray(gs, plain_stray, JSON.stringify(_save_state_a()))
	OS.delay_msec(1100)
	_write_stray(gs, variant_stray, JSON.stringify(_save_state_b()))
	var newest: Array[String] = fresh.recover_stranded_staging_files()
	assert_eq(newest, [String(fresh.SAVE_PATH)],
		"one sibling is adopted when both a plain and a variant exist")
	assert_eq(int(fresh.load_game().get("tick", -1)), 99,
		"the newest sibling's bytes win the adoption")
	# Equal modification times tie-break on the name: a variant outranks a
	# plain ".old" and variants rank by their embedded ticks and counter,
	# so a coarse filesystem stamp cannot pick the older colony
	# (issue #618 review).
	assert_true(gs._recovery_stray_rank("user://.tmp_windowstead.save.old.write-123-1") > gs._recovery_stray_rank("user://.tmp_windowstead.save.old"),
		"a .old.write- sibling outranks the plain .old sibling")
	assert_true(gs._recovery_stray_rank("user://.tmp_windowstead.save.old.write-200-1") > gs._recovery_stray_rank("user://.tmp_windowstead.save.old.write-123-9"),
		"a later .old.write- sibling outranks an earlier one")
	assert_true(gs._recovery_stray_rank("user://.tmp_windowstead.save.old.write-123-2") > gs._recovery_stray_rank("user://.tmp_windowstead.save.old.write-123-1"),
		"same-tick variants rank by counter")
	# The web build never sweeps: there are no file siblings to adopt.
	var web_fresh = gs.get_script().new()
	web_fresh.use_local_storage = true
	assert_true(web_fresh.recover_stranded_staging_files().is_empty(),
		"the web build never sweeps")
	web_fresh.free()
	fresh.free()
	_remove_if_exists_path(plain_stray)
	_remove_if_exists_path(variant_stray)
	_remove_if_exists_path(backup_stray)
	gs.clear_game()
	_remove_recovery_metadata(gs)
	_clear_backups(gs)
	_clear_undo(gs)

# ---------------------------------------------------------------------------
# Flow 3j4: a deliberate removal consumes the destination's stranded siblings
# (issue #618 review)
# ---------------------------------------------------------------------------

func flow_deliberate_removal_consumes_strays(gs: Node) -> void:
	print("\n=== Flow 3j4: a deliberate removal consumes the destination's strays (issue #618 review) ===")
	gs.clear_game()
	_clear_backups(gs)
	_clear_undo(gs)
	var save_stray := String(gs._copy_stale_path(String(gs.SAVE_PATH)))
	var sidecar_stray := String(gs._copy_stale_path(String(gs.UNDO_IDENTITY_PATH)))
	var settings_stray := String(gs._copy_stale_path(String(gs.SETTINGS_PATH)))
	_write_stray(gs, save_stray, JSON.stringify(_save_state_a()))
	_write_stray(gs, sidecar_stray, "{\"identity\":\"x\"}")
	_write_stray(gs, settings_stray, "settings-stray")
	gs.clear_game()
	assert_false(FileAccess.file_exists(save_stray),
		"clear_game consumes the save's stranded sibling")
	assert_false(FileAccess.file_exists(sidecar_stray),
		"clear_game consumes the sidecar's stranded sibling")
	assert_false(FileAccess.file_exists(settings_stray),
		"clear_game consumes the settings' stranded sibling")
	var fresh = gs.get_script().new()
	fresh.use_local_storage = false
	assert_true(fresh.recover_stranded_staging_files().is_empty(),
		"no stray remains to adopt after the removal")
	fresh.free()
	# The delete path consumes the save's strays the same way, and a refused
	# delete keeps them: the removal is what marks the bytes superseded.
	gs.save_game(_save_state_a())
	var identity: String = gs.live_save_identity()
	_write_stray(gs, save_stray, JSON.stringify(_save_state_b()))
	assert_false(gs.delete_live_save("not-the-identity"),
		"the wrong-identity delete is refused")
	assert_true(FileAccess.file_exists(save_stray),
		"a refused delete keeps the stray")
	assert_true(gs.delete_live_save(identity),
		"the save deletes while a stray sits at its sibling")
	assert_false(FileAccess.file_exists(save_stray),
		"the delete consumes the save's stranded sibling")
	_remove_recovery_metadata(gs)
	_clear_backups(gs)
	_clear_undo(gs)

# ---------------------------------------------------------------------------
# Flow 3j2: the startup sweep skips a live lock holder and reclaims a stale
# one (issue #618 review)
# ---------------------------------------------------------------------------

func flow_stranded_recovery_lock_branches(gs: Node) -> void:
	print("\n=== Flow 3j2: the startup sweep skips a live lock holder and reclaims a stale one (issue #618 review) ===")
	gs.clear_game()
	_clear_backups(gs)
	_clear_undo(gs)
	var save_stray := String(gs._copy_stale_path(String(gs.SAVE_PATH)))
	var lock_dir := ProjectSettings.globalize_path(String(gs.SAVE_LOCK_PATH))
	var owner_path := lock_dir.path_join(String(gs.SAVE_LOCK_OWNER_PREFIX) + "424242")
	_write_stray(gs, save_stray, JSON.stringify(_save_state_a()))

	# A live foreign holder: the sweep must not disturb a writer mid-replace.
	DirAccess.make_dir_absolute(lock_dir)
	_write_lock_owner(owner_path, 424242)
	var fresh = gs.get_script().new()
	fresh.use_local_storage = false
	fresh._pid_alive_hook = func(_pid: int) -> bool: return true
	var skipped: Array[String] = fresh.recover_stranded_staging_files()
	assert_true(skipped.is_empty(), "a live lock holder makes the sweep skip")
	assert_false(FileAccess.file_exists(String(gs.SAVE_PATH)),
		"the sweep does not adopt while another writer holds the lock")
	assert_true(FileAccess.file_exists(save_stray), "the sibling survives the skip")
	fresh.free()
	_remove_if_exists_path(owner_path)
	DirAccess.remove_absolute(lock_dir)

	# A stale holder (a crashed writer): the lock is reclaimable and the
	# sweep still adopts, then releases the lock it claimed. The directory is
	# recreated so the owner file lands — without it the sweep would win a
	# fresh lock instead of reclaiming the stale one.
	DirAccess.make_dir_absolute(lock_dir)
	_write_lock_owner(owner_path, 424242)
	assert_true(FileAccess.file_exists(owner_path),
		"the stale holder's owner file is in place")
	fresh = gs.get_script().new()
	fresh.use_local_storage = false
	fresh._pid_alive_hook = func(_pid: int) -> bool: return false
	var adopted: Array[String] = fresh.recover_stranded_staging_files()
	assert_eq(adopted, [String(fresh.SAVE_PATH)],
		"a stale lock is reclaimed and the sweep adopts")
	assert_eq(int(fresh.load_game().get("tick", -1)), 42,
		"the reclaimed-lock sweep recovers the stranded colony")
	assert_false(DirAccess.dir_exists_absolute(lock_dir),
		"the sweep releases the lock it claimed")
	fresh.free()
	gs.clear_game()
	_remove_recovery_metadata(gs)
	_clear_backups(gs)
	_clear_undo(gs)

## Writes stray content at a staging-sibling path, standing in for the bytes
## a crashed replace left behind.
func _write_stray(gs: Node, path: String, content: String) -> void:
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file != null:
		file.store_string(content)
		file.close()

## Writes a lock owner file for a foreign pid, standing in for a live or
## crashed writer's acquisition.
func _write_lock_owner(path: String, pid: int) -> void:
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file != null:
		file.store_string(JSON.stringify({
			"pid": pid,
			"time": Time.get_unix_time_from_system(),
			"token": "424242",
		}))
		file.close()

## Removes the restore sidecar and transaction marker a flow may have left.
func _remove_recovery_metadata(gs: Node) -> void:
	for path in [String(gs.UNDO_IDENTITY_PATH), String(gs.UNDO_TXN_PATH)]:
		if FileAccess.file_exists(path):
			DirAccess.remove_absolute(ProjectSettings.globalize_path(path))

func _copy_probe_text(gs: Node) -> String:
	# Exercises the default (verified atomic) hook over an existing
	# destination — replacing non-empty content with different non-empty
	# content — and reports whether the destination now matches the source.
	var src_path := "res://project.godot"
	var dst_path := _probe_dst_path()
	var src := FileAccess.open(src_path, FileAccess.READ)
	if src == null:
		return "source unreadable"
	var expected := src.get_as_text()
	src.close()
	if not bool(gs._copy_file(src_path, dst_path)):
		return "copy failed"
	var f := FileAccess.open(dst_path, FileAccess.READ)
	if f == null:
		return "dst unreadable"
	var text := f.get_as_text()
	f.close()
	return "ok" if text == expected else "dst content differs"

func _tmp_file_names() -> Array[String]:
	var names: Array[String] = []
	var dir := DirAccess.open("user://")
	if dir == null:
		return names
	dir.list_dir_begin()
	var file_name := dir.get_next()
	while file_name != "":
		if not dir.current_is_dir() and file_name.begins_with(".tmp_"):
			names.append(file_name)
		file_name = dir.get_next()
	dir.list_dir_end()
	return names

func _remove_if_exists_path(path: String) -> void:
	if FileAccess.file_exists(path):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(path))

# ---------------------------------------------------------------------------
# Flow 4: validate_save_schema rejects invalid worker/build/task shapes
# ---------------------------------------------------------------------------

func flow_validation_rejects_invalid(gs: Node) -> void:
	print("\n=== Flow 4: validate_save_schema rejects invalid shapes ===")

	# Invalid worker: missing name
	var bad_worker := {
		"tick": 0, "resources": {"wood": 1}, "harvested": {},
		"workers": [{"pos": {"x": 0, "y": 0}, "carrying": {}, "task": {}}],
		"tiles": [], "builds": [], "events": [],
	}
	var result: Dictionary = gs.validate_save_schema(bad_worker)
	assert_false(result.valid, "rejects worker missing name")

	# Invalid worker: negative break_ticks
	bad_worker["workers"] = [{"name": "Jun", "pos": {"x": 0, "y": 0}, "carrying": {}, "task": {}, "break_ticks": -5}]
	result = gs.validate_save_schema(bad_worker)
	assert_false(result.valid, "rejects negative break_ticks")

	# Invalid build: missing id
	var bad_build := {
		"tick": 0, "resources": {"wood": 1}, "harvested": {},
		"workers": [], "tiles": [],
		"builds": [{"kind": "hut", "pos": {"x": 0, "y": 0}, "complete": false}],
		"events": [],
	}
	result = gs.validate_save_schema(bad_build)
	assert_false(result.valid, "rejects build missing id")

	# Invalid worker: non-numeric carrying value
	bad_worker["workers"] = [{"name": "Jun", "pos": {"x": 0, "y": 0}, "carrying": {"wood": "bad"}, "task": {}}]
	result = gs.validate_save_schema(bad_worker)
	assert_false(result.valid, "rejects non-numeric carrying value")

# ---------------------------------------------------------------------------
# Flow 5: validate_save_schema accepts valid worker/build/task shapes
# ---------------------------------------------------------------------------

func flow_validation_accepts_valid(gs: Node) -> void:
	print("\n=== Flow 5: validate_save_schema accepts valid shapes ===")

	var good_state := {
		"tick": 10, "resources": {"wood": 8, "stone": 4}, "harvested": {"wood": 0},
		"workers": [
			{"name": "Jun", "pos": {"x": 11, "y": 2}, "prev_pos": {"x": 11, "y": 2}, "carrying": {"wood": 2}, "task": {"kind": "haul"}, "break_ticks": 0},
		],
		# Match the LayoutMath-derived default grid (32x5=160 tiles) and supply
		# the corresponding grid_w/grid_h so internal-consistency checks accept.
		"tiles": [],
		"grid_w": 32,
		"grid_h": 5,
		"anchor_family": "bottom",
		"active_goal": {},
		"completed_goal_ids": [],
		"colony_stance": "balanced",
		"active_rewards": [],
		"builds": [
			{"id": 1, "kind": "hut", "pos": {"x": 3, "y": 2}, "complete": false, "delivered": {}, "progress": 0.5},
		],
		"events": [{"tick": 5, "text": "test event"}],
	}
	var result: Dictionary = gs.validate_save_schema(good_state)
	assert_true(result.valid, "accepts valid worker/build/task shapes",
		str(result.get("error", "")))

	# A side anchor (10x24=240) should also be accepted.
	var side_state := good_state.duplicate()
	side_state["grid_w"] = 10
	side_state["grid_h"] = 24
	side_state["anchor_family"] = "side"
	# Pad tiles so we exercise the size-matching path rather than the
	# tile-empty shortcut above.
	var side_tiles: Array = []
	for _i in range(240):
		side_tiles.append({"kind": "tree", "amount": 0, "resource": "wood", "build_kind": ""})
	side_state["tiles"] = side_tiles
	result = gs.validate_save_schema(side_state)
	assert_true(result.valid, "accepts side anchor with matching tile count",
		str(result.get("error", "")))

# ---------------------------------------------------------------------------
# Flow 6: grid sizing consistency (issue #236)
# ---------------------------------------------------------------------------

func flow_grid_sizing_consistency(gs: Node) -> void:
	print("\n=== Flow 6: grid sizing consistency ===")

	var base := _minimal_valid_state()

	# Tile count does not match grid_w * grid_h
	base["grid_w"] = 32
	base["grid_h"] = 5
	# 158 tiles (not 160)
	var wrong_grid_tiles: Array = []
	for _i in range(158):
		wrong_grid_tiles.append({"kind": "tree", "amount": 0, "resource": "wood", "build_kind": ""})
	base["tiles"] = wrong_grid_tiles
	assert_false(gs.validate_save_schema(base).valid,
		"rejects tile count that does not equal grid_w*grid_h")

	# Hardcoded grid sizes that did not come from LayoutMath should be rejected
	# even when grid_w/grid_h are absent (no fallback to legacy after migration).
	var odd_sizes := _minimal_valid_state()
	odd_sizes["tiles"] = [{"kind": "tree", "amount": 1, "resource": "wood", "build_kind": ""}]
	assert_false(gs.validate_save_schema(odd_sizes).valid,
		"rejects a tile count (1) outside LayoutMath-derived grid sizes")

	# A known LayoutMath size (160) should be accepted without grid_w/grid_h.
	var sized := _minimal_valid_state()
	var t160: Array = []
	for _i in range(160):
		t160.append({"kind": "tree", "amount": 0, "resource": "wood", "build_kind": ""})
	sized["tiles"] = t160
	assert_true(gs.validate_save_schema(sized).valid,
		"accepts 160 tiles (LayoutMath bottom anchor) without grid dims")

	# Negative or zero grid dims are rejected
	var bad_dims := _minimal_valid_state()
	bad_dims["grid_w"] = 0
	bad_dims["grid_h"] = 5
	assert_false(gs.validate_save_schema(bad_dims).valid,
		"rejects zero grid_w")

# ---------------------------------------------------------------------------
# Flow 7: active_goal / completed_goal_ids / colony_stance / active_rewards
# ---------------------------------------------------------------------------

func flow_goal_and_stance_validation(gs: Node) -> void:
	print("\n=== Flow 7: goal/stance/reward validation ===")

	# active_goal referencing an unknown id is rejected
	var bad_goal := _minimal_valid_state()
	bad_goal["active_goal"] = {
		"id": "no_such_goal", "type": "resource",
		"target": {"resource": "wood", "amount": 5},
		"current_progress": 0, "completed": false,
	}
	assert_false(gs.validate_save_schema(bad_goal).valid,
		"rejects active_goal with unknown id")

	# active_goal empty dict is valid; a known goal is valid
	var known_goal := _minimal_valid_state()
	known_goal["active_goal"] = {
		"id": "gather_wood", "type": "resource",
		"target": {"resource": "wood", "amount": 5},
		"current_progress": 0, "completed": false,
	}
	assert_true(gs.validate_save_schema(known_goal).valid,
		"accepts active_goal with known goal id")

	# Unknown completed_goal_id is rejected
	var bad_completed := _minimal_valid_state()
	bad_completed["completed_goal_ids"] = ["gather_wood", "made_up_goal"]
	assert_false(gs.validate_save_schema(bad_completed).valid,
		"rejects completed_goal_ids with unknown entry")

	# Invalid colony_stance is rejected
	var bad_stance := _minimal_valid_state()
	bad_stance["colony_stance"] = "hyper_aggressive"
	assert_false(gs.validate_save_schema(bad_stance).valid,
		"rejects unknown colony_stance")
	# Empty stance is OK (off = no override)
	var off_stance := _minimal_valid_state()
	off_stance["colony_stance"] = ""
	assert_true(gs.validate_save_schema(off_stance).valid,
		"accepts empty colony_stance")

	# active_rewards entries must be valid reward dictionaries
	var bad_reward := _minimal_valid_state()
	bad_reward["active_rewards"] = [{"type": "not_a_real_reward"}]
	assert_false(gs.validate_save_schema(bad_reward).valid,
		"rejects active_rewards with unknown reward type")

	# Non-dict reward entry is rejected
	var non_dict_reward := _minimal_valid_state()
	non_dict_reward["active_rewards"] = ["gather_speed"]
	assert_false(gs.validate_save_schema(non_dict_reward).valid,
		"rejects active_rewards entry that isn't a dictionary")

	# Completed with only known ids is accepted
	var good_completed := _minimal_valid_state()
	good_completed["completed_goal_ids"] = ["gather_wood", "build_hut"]
	assert_true(gs.validate_save_schema(good_completed).valid,
		"accepts completed_goal_ids containing only known goals")

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

func _minimal_valid_state() -> Dictionary:
	return {
		"tick": 0,
		"resources": {"wood": 0, "stone": 0, "food": 0},
		"workers": [],
		"tiles": [],
		"builds": [],
		"events": [],
		"save_version": 2,
	}
