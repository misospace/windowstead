extends "res://tests/test_case.gd"

# =============================================================================
# Tests for the web (localStorage) backup lifecycle in GameState (issue #404).
#
# backup_save()/list_backups()/restore_backup() were filesystem-only, so on the
# web build the pre-reset backup in main.gd never happened and list/restore
# could not see a localStorage save. The web branch now stores all backups as
# an aggregated JSON dictionary under BACKUP_STORAGE_KEY, a separate key from
# SAVE_KEY so backups survive clear_game().
#
# The web branch is forced with use_local_storage=true and the reader, writer,
# and remover hooks are stubbed with closures over an in-memory dictionary of
# raw string payloads, so the branch runs headless with no browser.
# =============================================================================

const GameState := preload("res://scripts/game_state.gd")

var _gs: Node
var _ls: Dictionary = {}
var _fail_write_keys: Dictionary = {}
var _prior_use: bool
var _prior_reader: Callable
var _prior_writer: Callable
var _prior_remover: Callable

func run_tests() -> void:
	# clear_game() deletes SAVE_PATH/SETTINGS_PATH even on the web branch
	# (scripts/game_state.gd) — guard a developer's real data first.
	var previous_user_data := capture_user_data()
	await setup()
	flow_backup_creates_web_backup()
	flow_list_backups_newest_first_web()
	flow_restore_backup_web()
	flow_restore_snapshots_undo_web()
	flow_undo_without_snapshot_returns_empty_web()
	flow_restore_aborts_when_undo_snapshot_fails_web()
	flow_restore_named_key_web()
	flow_restore_non_dictionary_live_read_web()
	flow_unarmed_restore_drops_stale_undo_web()
	flow_failed_restore_preserves_undo_slot_web()
	flow_restore_landed_but_promotion_fails_web()
	flow_failed_restore_keeps_foreign_staging_capture_web()
	flow_failed_restore_moves_kept_capture_web()
	flow_backup_pruning_web()
	flow_clear_game_keeps_web_backups()
	flow_delete_live_save_keeps_web_backups()
	flow_delete_live_save_removal_failure_keeps_everything()
	flow_corrupt_payload_counts_as_live_save_web()
	flow_restore_stages_unparseable_live_payload_web()
	flow_failed_restore_reapplies_unparseable_capture_web()
	flow_backup_skips_when_no_live_save()
	flow_backup_write_failure_returns_empty()
	flow_restore_write_failure_returns_empty()
	flow_backup_pruning_avoids_quota_blocked_rotation()
	flow_backup_save_preserves_existing_when_trimmed_payload_fails()
	flow_stale_web_instance_cannot_overwrite_newer_save()
	flow_staged_undo_recovers_when_live_save_absent_web()
	flow_staged_reapply_refuses_over_a_replacement_web()
	flow_failed_undo_copy_keeps_identity_metadata_web()
	flow_failed_reapply_copy_keeps_identity_metadata_web()
	flow_failed_metadata_rewrite_stays_closed_web()
	flow_interrupted_undo_marker_completes_web()
	flow_second_restore_preserves_designated_stage_capture_web()
	teardown()
	restore_user_data(previous_user_data)

func setup() -> void:
	_gs = GameState.new()
	root.add_child(_gs)
	await process_frame
	_prior_use = _gs.use_local_storage
	_prior_reader = _gs._local_storage_reader
	_prior_writer = _gs._local_storage_writer
	_prior_remover = _gs._local_storage_remover
	_gs.use_local_storage = true
	# Mirrors the production reader: a payload that cannot be parsed comes
	# back as its raw String, an absent slot as {} (PR #599 review).
	_gs._local_storage_reader = func(key: String) -> Variant:
		if not _ls.has(key):
			return {}
		var raw := String(_ls[key])
		var parsed = JSON.parse_string(raw)
		if typeof(parsed) == TYPE_STRING:
			parsed = JSON.parse_string(parsed)
		return parsed if parsed is Dictionary else raw
	_gs._local_storage_writer = func(key: String, payload: String) -> bool:
		if _fail_write_keys.has(key):
			return false
		_ls[key] = payload
		return true
	_gs._local_storage_remover = func(key: String) -> void:
		_ls.erase(key)

func _reset_web_slot() -> void:
	_ls.clear()
	_gs._save_identity_bound = false
	_gs._save_identity = ""
	_gs._clear_pending_load()

func teardown() -> void:
	if _gs and is_instance_valid(_gs):
		_gs.use_local_storage = _prior_use
		_gs._local_storage_reader = _prior_reader
		_gs._local_storage_writer = _prior_writer
		_gs._local_storage_remover = _prior_remover
		_gs.queue_free()
	_gs = null
	_ls = {}
	_fail_write_keys.clear()

# 1) backup_save() persists the live save into the aggregated web-backup key.
func flow_backup_creates_web_backup() -> void:
	_reset_web_slot()
	_gs.save_game(_valid_state(1))
	var key: String = _gs.backup_save()
	assert_true(not key.is_empty(), "web backup_save returns a non-empty key")
	assert_true(key.begins_with(GameState.BACKUP_PREFIX), "web backup key carries the backup prefix")
	assert_true(_ls.has(GameState.BACKUP_STORAGE_KEY), "web backup stored under BACKUP_STORAGE_KEY")
	var backups := _parsed_backups()
	assert_true(backups.has(key), "BACKUP_STORAGE_KEY contains the returned key")
	if backups.has(key):
		assert_eq(int((backups[key] as Dictionary).get("tick", -1)), 1, "stored web backup holds the saved tick")

# 2) list_backups() exposes web backups newest-first.
func flow_list_backups_newest_first_web() -> void:
	_reset_web_slot()
	_gs._backup_counter = 0
	_gs.save_game(_valid_state(1))
	_gs.backup_save()
	_gs.save_game(_valid_state(2))
	_gs.backup_save()
	_gs.save_game(_valid_state(3))
	_gs.backup_save()
	var names: Array[String] = _gs.list_backups()
	if not assert_eq(names.size(), 3, "three web backups are listed"):
		return
	assert_true(names[0] > names[1], "web list_backups is newest-first (0 > 1)")
	assert_true(names[1] > names[2], "web list_backups is newest-first (1 > 2)")
	var backups := _parsed_backups()
	assert_eq(int((backups[names[0]] as Dictionary).get("tick", -1)), 3, "newest web backup holds tick 3")
	assert_eq(int((backups[names[2]] as Dictionary).get("tick", -1)), 1, "oldest web backup holds tick 1")

# 3) restore_backup() rewrites the live web save from the latest backup.
func flow_restore_backup_web() -> void:
	_reset_web_slot()
	_gs._backup_counter = 0
	_gs.save_game(_valid_state(10))
	_gs.backup_save()
	_gs.save_game(_valid_state(50))
	var restored: String = _gs.restore_backup()
	assert_true(not restored.is_empty(), "web restore_backup returns a non-empty key")
	var loaded: Dictionary = _gs.load_game()
	assert_eq(int(loaded.get("tick", -1)), 10, "web restore_backup restores the pre-overwrite save")

# 3b) restore_backup() snapshots the live web save into the dedicated undo
# key first, so a restore can itself be undone (issue #525). The snapshot
# must stay out of BACKUP_STORAGE_KEY/list_backups so it cannot evict or
# displace the backup the restore reads.
func flow_restore_snapshots_undo_web() -> void:
	_reset_web_slot()
	_gs._backup_counter = 0
	_gs.save_game(_valid_state(10))
	_gs.backup_save()
	_gs.save_game(_valid_state(50))
	var restored: String = _gs.restore_backup()
	if not assert_true(not restored.is_empty(), "web restore returns a key in the undo flow"):
		return
	assert_eq(int(_gs.load_game().get("tick", -1)), 10, "web restore applied the backup")
	assert_true(_gs.has_restore_undo(), "undo snapshot exists after web restore")
	assert_eq(int(_gs._local_storage_reader.call(GameState.UNDO_SAVE_KEY).get("tick", -1)), 50,
		"undo snapshot holds the pre-restore save")
	assert_eq(_gs.list_backups().size(), 1, "undo snapshot stays out of list_backups")
	assert_true(_gs.restore_is_pending(), "restore with a snapshotted live save arms the revert flag")
	var undone: String = _gs.undo_restore_backup()
	if not assert_eq(undone, GameState.UNDO_SAVE_KEY, "undo_restore_backup returns the undo key"):
		return
	assert_eq(int(_gs.load_game().get("tick", -1)), 50, "undo recovers the pre-restore web save")
	assert_false(_gs.restore_is_pending(), "undo clears the revert flag")
	assert_false(_gs.has_restore_undo(), "undo consumes the web snapshot")
	assert_eq(_gs.undo_restore_backup(), "", "a second web undo finds no snapshot")
	assert_eq(_gs.list_backups().size(), 1, "undo does not touch the backup set")

# 3c) undo_restore_backup() is a no-op with empty result when no snapshot exists.
func flow_undo_without_snapshot_returns_empty_web() -> void:
	_reset_web_slot()
	assert_false(_gs.has_restore_undo(), "no undo snapshot on a clear store")
	assert_eq(_gs.undo_restore_backup(), "", "undo_restore_backup without a snapshot returns empty")

# 3d) restore_backup() aborts when the live save cannot be staged for
# snapshotting, leaving the live save and the backup set untouched
# (issues #525, #595).
func flow_restore_aborts_when_undo_snapshot_fails_web() -> void:
	_reset_web_slot()
	_gs._backup_counter = 0
	_gs.save_game(_valid_state(8))
	_gs.backup_save()
	_gs.save_game(_valid_state(80))
	var backups_before: String = String(_ls.get(GameState.BACKUP_STORAGE_KEY, ""))
	_fail_write_keys[GameState.UNDO_STAGE_KEY] = true
	assert_eq(_gs.restore_backup(), "", "restore aborts when the pre-restore snapshot cannot be staged")
	_fail_write_keys.clear()
	assert_false(_ls.has(GameState.UNDO_STAGE_KEY), "aborted restore leaves no staging key behind")
	assert_eq(int(_gs.load_game().get("tick", -1)), 80, "aborted restore leaves the live save untouched")
	assert_false(_gs.restore_is_pending(), "aborted restore does not arm the revert flag")
	assert_eq(String(_ls.get(GameState.BACKUP_STORAGE_KEY, "")), backups_before,
		"aborted restore leaves the backup set byte-identical")

# 3e) restore_backup(key) restores a chosen backup; the pre-restore snapshot
# does not displace the newest entry of list_backups (issue #525).
func flow_restore_named_key_web() -> void:
	_reset_web_slot()
	_gs._backup_counter = 0
	_gs.save_game(_valid_state(1))
	var older: String = _gs.backup_save()
	_gs.save_game(_valid_state(2))
	var newer: String = _gs.backup_save()
	if not assert_true(not older.is_empty() and not newer.is_empty(), "two web backups created"):
		return
	_gs.save_game(_valid_state(3))
	assert_eq(_gs.restore_backup(older), older, "restore_backup(key) returns the named key")
	assert_eq(int(_gs.load_game().get("tick", -1)), 1, "named restore applies the older backup")
	assert_eq(_gs.list_backups()[0], newer, "newest keeps the top slot after a named restore")
	assert_eq(_gs.restore_backup("windowstead-backup-nonexistent"), "", "unknown web key rejected")
	assert_eq(int(_gs.load_game().get("tick", -1)), 1, "rejected restore leaves the live save untouched")

# 3f) _snapshot_live_save() treats a non-Dictionary live read as "no
# snapshot" instead of raising on a typed assignment — same guard as
# undo_restore_backup(). A swap-in reader that hands back an Array must
# make the restore proceed unarmed, not crash (issue #525 review).
func flow_restore_non_dictionary_live_read_web() -> void:
	_reset_web_slot()
	_gs._backup_counter = 0
	_gs.save_game(_valid_state(10))
	_gs.backup_save()
	if not assert_eq(_gs.list_backups().size(), 1, "web backup exists for the non-Dictionary read flow"):
		return
	# Hand the live save slot a payload that parses to an Array.
	_ls[GameState.SAVE_KEY] = "[1,2]"
	var prior_reader: Callable = _gs._local_storage_reader
	_gs._local_storage_reader = func(key: String) -> Variant:
		if not _ls.has(key):
			return {}
		return JSON.parse_string(String(_ls[key]))
	assert_eq(_gs.snapshot_for_restore(), "", "snapshot_for_restore reports no snapshot for an Array read")
	var restored: String = _gs.restore_backup()
	_gs._local_storage_reader = prior_reader
	assert_true(not restored.is_empty(), "non-Dictionary live read does not crash the restore")
	assert_eq(int(_gs.load_game().get("tick", -1)), 10, "the restore still applies the backup")
	assert_false(_gs.restore_is_pending(), "a non-Dictionary live read arms nothing")
	assert_false(_gs.has_restore_undo(), "a non-Dictionary live read writes no snapshot")

# 3g) a landed restore that arms nothing (no live save) must drop a
# pre-existing undo slot and its metadata. Foreign staging remains recoverable
# but cannot overwrite the fresh restore without matching identity metadata.
func flow_unarmed_restore_drops_stale_undo_web() -> void:
	_reset_web_slot()
	_gs._backup_counter = 0
	_gs.save_game(_valid_state(10))
	_gs.backup_save()
	_gs.save_game(_valid_state(50))
	assert_true(not _gs.snapshot_for_restore().is_empty(), "web undo slot seeded for the stale-slot flow")
	_ls[GameState.UNDO_STAGE_KEY] = _ls[GameState.UNDO_SAVE_KEY]
	assert_true(_ls.has(GameState.UNDO_STAGE_KEY), "fixture: a stale web staging slot is also present")
	assert_true(_gs.has_restore_undo(), "web slot staged before the live save is removed")
	_ls.erase(GameState.SAVE_KEY)
	assert_true(_gs.has_restore_undo(), "the web slot survives removing only the live save")
	var restored: String = _gs.restore_backup()
	assert_true(not restored.is_empty(), "web restore lands with no live save but a stale slot")
	assert_false(_gs.restore_is_pending(), "the stale-slot web restore arms nothing")
	assert_true(_gs.has_restore_undo(), "a landed unarmed web restore preserves foreign staging")
	assert_eq(_gs.undo_restore_backup(), "", "stale web staging cannot replace the fresh restore")
	assert_true(_gs.has_restore_undo(), "the refused web staging remains recoverable")
	_gs.clear_restore_undo()
	assert_eq(int(_gs.load_game().get("tick", -1)), 10, "the restored backup survives the stale-slot cleanup")

# 3h) a restore whose live-save write FAILS keeps the previous undo slot:
# the new capture goes to the staging key and is only promoted after the
# live write lands (issue #595).
func flow_failed_restore_preserves_undo_slot_web() -> void:
	_reset_web_slot()
	_gs._backup_counter = 0
	_gs.save_game(_valid_state(5))
	var backup: String = _gs.backup_save()
	if not assert_true(not backup.is_empty(), "web backup exists for the failed-restore flow"):
		return
	_gs.save_game(_valid_state(100))
	assert_true(not _gs.snapshot_for_restore().is_empty(), "web undo slot seeded with the older save")
	_gs.save_game(_valid_state(200))
	_fail_write_keys[GameState.SAVE_KEY] = true
	assert_eq(_gs.restore_backup(backup), "", "web restore reports failure when the live write fails")
	_fail_write_keys.clear()
	assert_eq(int(_gs.load_game().get("tick", -1)), 200, "failed web restore leaves the live save untouched")
	assert_true(_gs.has_restore_undo(), "failed web restore keeps the previous undo snapshot")
	assert_false(_gs.restore_is_pending(), "a failed web restore arms nothing")
	assert_true(_ls.has(GameState.UNDO_STAGE_KEY),
		"failed web restore keeps its staging capture as the only in-app copy")
	var undone: String = _gs.undo_restore_backup()
	if not assert_eq(undone, GameState.UNDO_SAVE_KEY, "undo still available after the failed web restore"):
		return
	assert_eq(int(_gs.load_game().get("tick", -1)), 100, "undo recovers the previous snapshot past the failed restore")
	# A second, successful restore rotates the undo to the live save it
	# just replaced.
	assert_eq(_gs.restore_backup(backup), backup, "the same web backup restores after the failed attempt")
	assert_eq(int(_gs.load_game().get("tick", -1)), 5, "the second restore applied the backup")
	assert_eq(int(_gs._local_storage_reader.call(GameState.UNDO_SAVE_KEY).get("tick", -1)), 100,
		"a successful restore rotates the undo to the live save it replaced")
	assert_false(_ls.has(GameState.UNDO_STAGE_KEY), "successful web restore discards its staging key")

# 3i) promotion failure after the live write landed: the restore drops
# the stale undo slot (the issue #525 invariant, re-expressed for issue
# #595 staging) but keeps the staged capture — the only copy of the save
# the restore replaced — and still arms the revert flag, so the load
# gates can revert through it and undo_restore_backup() falls back to it.
func flow_restore_landed_but_promotion_fails_web() -> void:
	_reset_web_slot()
	_gs._backup_counter = 0
	_gs.save_game(_valid_state(5))
	var backup: String = _gs.backup_save()
	if not assert_true(not backup.is_empty(), "web backup exists for the promotion-failure flow"):
		return
	_gs.save_game(_valid_state(100))
	assert_true(not _gs.snapshot_for_restore().is_empty(), "web undo slot seeded for the promotion-failure flow")
	_gs.save_game(_valid_state(200))
	_fail_write_keys[GameState.UNDO_SAVE_KEY] = true
	var restored: String = _gs.restore_backup(backup)
	_fail_write_keys.clear()
	assert_eq(restored, backup, "the restore lands even when the undo slot write fails after staging")
	assert_eq(int(_gs.load_game().get("tick", -1)), 5, "the landed restore applied the backup")
	assert_true(_gs.restore_is_pending(),
		"a landed restore arms the revert flag even when its promotion failed")
	assert_false(_ls.has(GameState.UNDO_SAVE_KEY), "a landed restore never keeps a stale undo slot it could not replace")
	assert_true(_gs.has_restore_undo(), "the kept staging capture is surfaced as an undo")
	assert_true(_ls.has(GameState.UNDO_STAGE_KEY),
		"a failed promotion keeps the staged capture: the only copy of the replaced live save")
	assert_eq(int(_gs._local_storage_reader.call(GameState.UNDO_STAGE_KEY).get("tick", -1)), 200,
		"the retained staging key holds the pre-restore live save")
	var undone: String = _gs.undo_restore_backup()
	assert_eq(undone, GameState.UNDO_STAGE_KEY, "undo falls back to the kept staging key")
	assert_eq(int(_gs.load_game().get("tick", -1)), 200,
		"undo recovers the pre-restore live save from the staging key")
	assert_false(_ls.has(GameState.UNDO_STAGE_KEY), "undo consumes the staging key")
	assert_false(_gs.has_restore_undo(), "no undo remains once the staging capture is consumed")
	assert_false(_gs.restore_is_pending(), "undoing the kept capture clears the revert flag")

# 3j) a failed restore that captured nothing (no live save to stage)
# never drops a staging slot it did not write: a kept promotion-failure
# capture survives it (issue #595 review).
func flow_failed_restore_keeps_foreign_staging_capture_web() -> void:
	_reset_web_slot()
	_gs._backup_counter = 0
	_gs.save_game(_valid_state(5))
	var backup: String = _gs.backup_save()
	if not assert_true(not backup.is_empty(), "web backup exists for the foreign-capture flow"):
		return
	_gs.save_game(_valid_state(100))
	_gs.save_game(_valid_state(200))
	# Promotion fails: the live save (tick 200) stays in the staging key
	# as the only copy of the replaced save.
	_fail_write_keys[GameState.UNDO_SAVE_KEY] = true
	var landed: String = _gs.restore_backup(backup)
	_fail_write_keys.clear()
	if not assert_eq(landed, backup, "the web restore lands even when the promotion write fails"):
		return
	assert_true(_ls.has(GameState.UNDO_STAGE_KEY), "the failed promotion keeps the staged capture")
	# The live save disappears and the next restore's live write fails:
	# that restore staged nothing, so it must not touch the kept capture.
	_ls.erase(GameState.SAVE_KEY)
	_fail_write_keys[GameState.SAVE_KEY] = true
	assert_eq(_gs.restore_backup(backup), "", "the web restore fails when the live write fails")
	_fail_write_keys.clear()
	assert_true(_ls.has(GameState.UNDO_STAGE_KEY),
		"a failed web restore that captured nothing leaves the kept capture in place")
	assert_eq(int(_gs._local_storage_reader.call(GameState.UNDO_STAGE_KEY).get("tick", -1)), 200,
		"the kept capture still holds the pre-restore live save")
	assert_true(_gs.has_restore_undo(), "the kept capture is still surfaced as an undo")

# 3k) a failed restore keeps its own capture in the staging key and moves the
# kept capture into the empty undo key (issue #595 review): writing the kept
# capture back over the staging key would strand the failed restore's own
# capture — the pre-restore save, and in a double-failure the only in-app copy
# of the newest colony — so the kept capture moves to the undo key instead
# (the promotion failure cleared it), and the undo snapshot is never displaced.
func flow_failed_restore_moves_kept_capture_web() -> void:
	_reset_web_slot()
	_gs._backup_counter = 0
	_gs.save_game(_valid_state(5))
	var backup: String = _gs.backup_save()
	if not assert_true(not backup.is_empty(), "web backup exists for the kept-capture restore flow"):
		return
	_gs.save_game(_valid_state(100))
	_gs.save_game(_valid_state(200))
	# Promotion fails: the live save (tick 200) stays in the staging key
	# as the only copy of the replaced save, and the undo key is cleared.
	_fail_write_keys[GameState.UNDO_SAVE_KEY] = true
	var landed: String = _gs.restore_backup(backup)
	_fail_write_keys.clear()
	if not assert_eq(landed, backup, "the web restore lands even when the promotion write fails"):
		return
	# The live save still exists (tick 5). The next restore's staging write
	# overwrites the kept capture, and its live write then fails.
	_fail_write_keys[GameState.SAVE_KEY] = true
	assert_eq(_gs.restore_backup(backup), "", "the web restore fails when the live write fails")
	_fail_write_keys.clear()
	assert_eq(int(_gs.load_game().get("tick", -1)), 5, "the failed restore leaves the live save untouched")
	assert_true(_ls.has(GameState.UNDO_STAGE_KEY),
		"a failed web restore keeps its own capture in the staging key")
	assert_eq(int(_gs._local_storage_reader.call(GameState.UNDO_STAGE_KEY).get("tick", -1)), 5,
		"the staging key holds the failed restore's pre-restore capture, not the older kept capture")
	assert_eq(int(_gs._local_storage_reader.call(GameState.UNDO_SAVE_KEY).get("tick", -1)), 200,
		"the kept capture moved into the empty undo key instead of being written back")
	assert_true(_gs.has_restore_undo(), "both captures are still surfaced as an undo")
	assert_false(_gs.restore_is_pending(), "a failed restore arms nothing")
	# The kept capture stays reachable through undo: undo prefers the undo
	# key, so it recovers the kept capture past the failed restore.
	var undone: String = _gs.undo_restore_backup()
	if not assert_eq(undone, GameState.UNDO_SAVE_KEY,
			"undo still recovers the kept capture from the undo key"):
		return
	assert_eq(int(_gs.load_game().get("tick", -1)), 200,
		"undo recovers the kept capture past the failed restore")

# 4) backup_save() prunes the oldest web backups beyond MAX_BACKUPS.
func flow_backup_pruning_web() -> void:
	_reset_web_slot()
	# Zero-padding-free counters are only unique-per-second; resetting keeps
	# created names strictly increasing within this flow so lexicographic
	# newest-first ordering is deterministic without wall-clock delays.
	_gs._backup_counter = 0
	var created: Array[String] = []
	for i in int(GameState.MAX_BACKUPS) + 1:
		_gs.save_game(_valid_state(i + 1))
		created.append(_gs.backup_save())
	var names: Array[String] = _gs.list_backups()
	assert_eq(names.size(), int(GameState.MAX_BACKUPS), "web pruning keeps only MAX_BACKUPS backups")
	assert_false(names.has(created[0]), "web pruning drops the oldest backup")
	assert_true(names.has(created[created.size() - 1]), "web pruning keeps the newest backup")

# 5) clear_game() removes the live save but leaves web backups restorable.
func flow_clear_game_keeps_web_backups() -> void:
	_reset_web_slot()
	_gs._backup_counter = 0
	_gs.save_game(_valid_state(7))
	assert_true(not _gs.backup_save().is_empty(), "web backup created before clear_game")
	# Arm the restore bookkeeping so clear_game has something to discard
	# (issue #525): the undo slot goes with the colony, backups stay.
	assert_false(_gs.snapshot_for_restore().is_empty(), "web undo slot seeded before clear_game")
	_gs.restore_backup()
	assert_true(_gs.restore_is_pending(), "web restore armed the revert flag")
	_gs.clear_game()
	assert_false(_ls.has(GameState.SAVE_KEY), "clear_game removes the live web save")
	assert_false(_ls.has(GameState.UNDO_SAVE_KEY), "clear_game removes the web undo slot")
	assert_false(_gs.restore_is_pending(), "clear_game clears the revert flag")
	assert_true(_ls.has(GameState.BACKUP_STORAGE_KEY), "clear_game keeps the web backup storage key")
	assert_true(not _gs.list_backups().is_empty(), "web backups remain listable after clear_game")
	var restored: String = _gs.restore_backup()
	assert_true(not restored.is_empty(), "web restore_backup works after clear_game")
	var loaded: Dictionary = _gs.load_game()
	assert_eq(int(loaded.get("tick", -1)), 7, "web restore_backup recovers the pre-clear save")

# 5b) delete_live_save() (issue #601) is the save-only escape: like
# clear_game() it removes the live save and the undo slot and leaves web
# backups restorable, but it must NOT touch SETTINGS_KEY.
func flow_delete_live_save_keeps_web_backups() -> void:
	_reset_web_slot()
	_gs._backup_counter = 0
	_ls[GameState.SETTINGS_KEY] = JSON.stringify({"dock_anchor": "bottom"})
	_gs.save_game(_valid_state(7))
	assert_true(not _gs.backup_save().is_empty(), "web backup created before delete_live_save")
	assert_false(_gs.snapshot_for_restore().is_empty(), "web undo slot seeded before delete_live_save")
	_gs.restore_backup()
	assert_true(_gs.restore_is_pending(), "web restore armed the revert flag")
	assert_false(_gs.delete_live_save("stale-fingerprint"),
		"web delete_live_save refuses a fingerprint that is not the live save")
	assert_true(_ls.has(GameState.SAVE_KEY), "the refused delete leaves the live web save")
	assert_true(_gs.delete_live_save(_gs.live_save_fingerprint()),
		"web delete_live_save reports success for the verified save")
	assert_false(_ls.has(GameState.SAVE_KEY), "delete_live_save removes the live web save")
	assert_false(_ls.has(GameState.UNDO_SAVE_KEY), "delete_live_save removes the web undo slot")
	assert_false(_gs.restore_is_pending(), "delete_live_save clears the revert flag")
	assert_true(_ls.has(GameState.SETTINGS_KEY), "delete_live_save keeps the web settings key")
	assert_true(_ls.has(GameState.BACKUP_STORAGE_KEY), "delete_live_save keeps the web backup storage key")
	assert_true(not _gs.list_backups().is_empty(), "web backups remain listable after delete_live_save")
	var restored: String = _gs.restore_backup()
	assert_true(not restored.is_empty(), "web restore_backup works after delete_live_save")
	assert_eq(int(_gs.load_game().get("tick", -1)), 7, "web restore recovers the pre-delete save")

# 5c) When the storage removal silently fails, delete_live_save reports
# failure and keeps every key — including the undo staging for the save
# that is still live (issue #601).
func flow_delete_live_save_removal_failure_keeps_everything() -> void:
	_reset_web_slot()
	_gs._backup_counter = 0
	_gs.save_game(_valid_state(9))
	assert_false(_gs.snapshot_for_restore().is_empty(), "web undo slot seeded before failed delete")
	var working_remover: Callable = _gs._local_storage_remover
	_gs._local_storage_remover = func(_key: String) -> void: pass
	assert_false(_gs.delete_live_save(_gs.live_save_fingerprint()),
		"web delete_live_save reports failure when removal silently fails")
	_gs._local_storage_remover = working_remover
	assert_true(_ls.has(GameState.SAVE_KEY), "failed delete_live_save leaves the live web save")
	assert_true(_gs.has_restore_undo(), "failed delete_live_save keeps the undo slot")

# 5d) A payload that exists but cannot be parsed still counts as a live
# save (PR #599 review): has_live_save() says so, backup_save() refuses to
# snapshot it, and Delete Save is what clears it — a startup reset must
# block instead of overwriting data that may still be recoverable.
func flow_corrupt_payload_counts_as_live_save_web() -> void:
	_reset_web_slot()
	assert_false(_gs.has_live_save(), "an absent web slot is not a live save")
	assert_eq(_gs.live_save_fingerprint(), "", "an absent web slot has no fingerprint")
	_gs.save_game(_valid_state(1))
	assert_true(_gs.has_live_save(), "a valid web save counts as a live save")
	assert_false(_gs.live_save_fingerprint().is_empty(), "a valid web save has a fingerprint")
	_ls[GameState.SAVE_KEY] = "{not json"
	assert_true(_gs.has_live_save(), "an unparseable web payload counts as a live save")
	assert_eq(_gs.live_save_fingerprint(), "{not json",
		"the fingerprint of an unparseable payload is the raw payload")
	assert_eq(_gs.backup_save(), "", "an unparseable web payload cannot be snapshotted")
	assert_false(_ls.has(GameState.BACKUP_STORAGE_KEY), "the refused snapshot writes no backup entry")
	assert_eq(String(_ls[GameState.SAVE_KEY]), "{not json",
		"the refused snapshot leaves the unparseable payload untouched")
	assert_true(_gs.delete_live_save(_gs.live_save_fingerprint()),
		"Delete Save clears an unparseable web payload")
	assert_false(_ls.has(GameState.SAVE_KEY), "the unparseable slot is gone after the delete")
	assert_false(_gs.has_live_save(), "the deleted slot reads as absent")
	assert_eq(_gs.live_save_fingerprint(), "", "the deleted slot has no fingerprint")
	# An empty-Dictionary payload holds no colony and keeps reading as absent.
	_ls[GameState.SAVE_KEY] = "{}"
	assert_false(_gs.has_live_save(), "an empty-Dictionary web payload reads as absent")

# 5e) A restore over an unparseable live payload still stages it (PR #599
# review): the raw text is kept as a wrapped capture under the undo key, so
# the potentially recoverable slot is never overwritten without an undo copy,
# and Undo Restore re-applies the raw text verbatim.
func flow_restore_stages_unparseable_live_payload_web() -> void:
	_reset_web_slot()
	_gs._backup_counter = 0
	_gs.save_game(_valid_state(10))
	var backup: String = _gs.backup_save()
	if not assert_true(not backup.is_empty(), "web backup exists for the unparseable-live flow"):
		return
	var raw := "{not json"
	_ls[GameState.SAVE_KEY] = raw
	var restored: String = _gs.restore_backup()
	assert_eq(restored, backup, "restore proceeds over an unparseable live payload")
	assert_eq(int(_gs.load_game().get("tick", -1)), 10, "the restore applied the backup")
	assert_true(_gs.has_restore_undo(), "the raw live payload was captured for undo")
	assert_true(_gs.restore_is_pending(), "a restore that captured the raw payload arms the revert flag")
	var undone: String = _gs.undo_restore_backup()
	if not assert_eq(undone, GameState.UNDO_SAVE_KEY, "undo consumes the wrapped raw capture"):
		return
	assert_eq(String(_ls.get(GameState.SAVE_KEY, "")), raw,
		"undo re-applies the raw payload verbatim, not the wrapper")
	assert_eq(_gs.undo_restore_backup(), "", "the consumed capture is never applied twice")

# 5f) A failed restore over an unparseable live payload keeps the wrapped raw
# capture in the staging key, and reapply_failed_restore_capture() puts the
# raw payload back verbatim (PR #599 review).
func flow_failed_restore_reapplies_unparseable_capture_web() -> void:
	_reset_web_slot()
	_gs._backup_counter = 0
	_gs.save_game(_valid_state(10))
	var backup: String = _gs.backup_save()
	if not assert_true(not backup.is_empty(), "web backup exists for the reapply flow"):
		return
	var raw := "{not json"
	_ls[GameState.SAVE_KEY] = raw
	_fail_write_keys[GameState.SAVE_KEY] = true
	assert_eq(_gs.restore_backup(), "", "restore fails when the live write fails")
	_fail_write_keys.clear()
	assert_true(_gs.has_restore_undo(), "the failed restore kept the raw capture")
	assert_true(_ls.has(GameState.UNDO_STAGE_KEY), "the failed restore kept its staging capture")
	var reapplied: String = _gs.reapply_failed_restore_capture()
	if not assert_eq(reapplied, GameState.UNDO_STAGE_KEY, "reapply consumes the staging capture"):
		return
	assert_eq(String(_ls.get(GameState.SAVE_KEY, "")), raw,
		"reapply re-applies the raw payload verbatim, not the wrapper")
	assert_true(_ls.has(GameState.BACKUP_STORAGE_KEY), "the reapply leaves the backup set in place")

# 6) backup_save() is a no-op when there is no live save to back up.
func flow_backup_skips_when_no_live_save() -> void:
	_reset_web_slot()
	assert_eq(_gs.backup_save(), "", "web backup_save with no live save returns empty")
	assert_false(_ls.has(GameState.BACKUP_STORAGE_KEY), "web backup_save writes no storage key without a live save")

# 7) backup_save() reports empty when the aggregated write fails.
func flow_backup_write_failure_returns_empty() -> void:
	_reset_web_slot()
	_gs.save_game(_valid_state(4))
	_fail_write_keys[GameState.BACKUP_STORAGE_KEY] = true
	assert_eq(_gs.backup_save(), "", "web backup_save returns empty when the write fails")
	_fail_write_keys.clear()

# 8) restore_backup() reports empty when rewriting the live save fails.
func flow_restore_write_failure_returns_empty() -> void:
	_reset_web_slot()
	_gs._backup_counter = 0
	_gs.save_game(_valid_state(8))
	_gs.backup_save()
	_gs.save_game(_valid_state(80))
	_fail_write_keys[GameState.SAVE_KEY] = true
	assert_eq(_gs.restore_backup(), "", "web restore_backup returns empty when the live write fails")
	_fail_write_keys.clear()
	assert_eq(int(_gs.load_game().get("tick", -1)), 80, "failed web restore leaves the live save untouched")

# 9) Pruning happens BEFORE the BACKUP_STORAGE_KEY write. With five
# existing snapshots stored and a writer that rejects only the
# six-snapshot payload, the new snapshot rotates in instead of failing.
# This is the deterministic regression for the write-before-prune order
# fixed in issue #421.
func flow_backup_pruning_avoids_quota_blocked_rotation() -> void:
	_reset_web_slot()
	_gs._backup_counter = 0
	# Seed five snapshots with the original (always-succeed) writer.
	for i in 5:
		_gs.save_game(_valid_state(i + 1))
		_gs.backup_save()
	assert_eq(_parsed_backups().size(), 5, "seeded five existing web backups")
	var pre_snapshot_payload: String = String(_ls.get(GameState.BACKUP_STORAGE_KEY, ""))
	# Swap in a writer that rejects aggregated payloads larger than the
	# MAX_BACKUPS-trimmed set, simulating a browser whose remaining
	# localStorage capacity holds the final five but not the temporary
	# six. Only the BACKUP_STORAGE_KEY aggregation falls under this
	# rule — the live SAVE_KEY write still uses the unchanged stub.
	# Counter lives in a Dictionary so the lambda's write propagates out
	# under GDScript's closure capture semantics.
	var prior_writer: Callable = _gs._local_storage_writer
	var counters := {"rejected_oversized_writes": 0}
	_gs._local_storage_writer = func(key: String, payload: String) -> bool:
		if key == GameState.BACKUP_STORAGE_KEY:
			var parsed: Variant = JSON.parse_string(payload)
			if parsed is Dictionary and (parsed as Dictionary).size() > int(GameState.MAX_BACKUPS):
				counters["rejected_oversized_writes"] += 1
				return false
		_ls[key] = payload
		return true
	_gs.save_game(_valid_state(99))
	var new_key: String = _gs.backup_save()
	_gs._local_storage_writer = prior_writer
	assert_true(not new_key.is_empty(), "backup_save returns a retained key after the in-memory prune")
	assert_eq(int(counters["rejected_oversized_writes"]), 0, "the writer is never asked to store more than MAX_BACKUPS entries")
	assert_true(_ls.has(GameState.BACKUP_STORAGE_KEY), "the writer accepted the trimmed payload and stored it")
	var stored_payload: String = String(_ls[GameState.BACKUP_STORAGE_KEY])
	var pruned_backups := _parsed_backups()
	assert_eq(pruned_backups.size(), int(GameState.MAX_BACKUPS), "BACKUP_STORAGE_KEY holds exactly MAX_BACKUPS entries")
	assert_true(pruned_backups.has(new_key), "the newly created backup is retained after pruning")
	assert_false(stored_payload == pre_snapshot_payload, "the trimmed payload differs from the prior five-snapshot payload")
	var names: Array[String] = _gs.list_backups()
	if not assert_eq(names.size(), int(GameState.MAX_BACKUPS), "list_backups contains exactly the newest five snapshots"):
		return
	assert_eq(names[0], new_key, "list_backups places the new snapshot first (newest-first)")
	var restored: String = _gs.restore_backup()
	assert_eq(restored, new_key, "restore_backup recovers the new snapshot")
	var loaded: Dictionary = _gs.load_game()
	assert_eq(int(loaded.get("tick", -1)), 99, "restored save carries the new tick")

# 10) If the final retained payload itself cannot be written, the
# previously stored backups must remain unchanged — no "delete some
# entries first to make space" fallback (issue #421).
func flow_backup_save_preserves_existing_when_trimmed_payload_fails() -> void:
	_reset_web_slot()
	_gs._backup_counter = 0
	for i in 5:
		_gs.save_game(_valid_state(i + 1))
		_gs.backup_save()
	var pre_count: int = _parsed_backups().size()
	var pre_payload: String = String(_ls.get(GameState.BACKUP_STORAGE_KEY, ""))
	# Writer that rejects every aggregated backup write, simulating a
	# persistent quota failure even for the trimmed five-snapshot
	# payload. The live SAVE_KEY write still uses the unchanged stub
	# so save_game() can run to completion.
	var prior_writer: Callable = _gs._local_storage_writer
	var counters := {"store_attempts": 0}
	_gs._local_storage_writer = func(key: String, payload: String) -> bool:
		if key == GameState.BACKUP_STORAGE_KEY:
			counters["store_attempts"] += 1
			return false
		_ls[key] = payload
		return true
	_gs.save_game(_valid_state(123))
	var new_key: String = _gs.backup_save()
	_gs._local_storage_writer = prior_writer
	assert_eq(new_key, "", "backup_save returns empty when the trimmed payload cannot be written")
	assert_eq(int(counters["store_attempts"]), 1, "backup_save attempts exactly one BACKUP_STORAGE_KEY write per call")
	assert_true(_ls.has(GameState.BACKUP_STORAGE_KEY), "previously stored backups remain under BACKUP_STORAGE_KEY")
	assert_eq(String(_ls[GameState.BACKUP_STORAGE_KEY]), pre_payload, "previously stored backup payload is byte-identical")
	assert_eq(_parsed_backups().size(), pre_count, "previously stored backup count is unchanged")
	assert_eq(int(_gs.list_backups().size()), pre_count, "list_backups still enumerates the original five snapshots")
	# The post-failure save is untouched by backup_save; load_game
	# reads SAVE_KEY and returns the just-saved (trimmed-write-failure)
	# state, not any backup.
	var loaded: Dictionary = _gs.load_game()
	assert_eq(int(loaded.get("tick", -1)), 123, "SAVE_KEY still holds the post-failure live save")

func flow_stale_web_instance_cannot_overwrite_newer_save() -> void:
	_reset_web_slot()
	var first = GameState.new()
	var second = GameState.new()
	for instance in [first, second]:
		root.add_child(instance)
		instance.use_local_storage = true
		instance._local_storage_reader = _gs._local_storage_reader
		instance._local_storage_writer = _gs._local_storage_writer
		instance._local_storage_remover = _gs._local_storage_remover
	assert_true(first.save_game(_valid_state(300)),
		"fixture: the first web instance writes the initial save")
	assert_false(first.load_game().is_empty(),
		"fixture: the first web instance loads the initial save")
	assert_false(second.load_game().is_empty(),
		"fixture: the second web instance loads the same save")
	assert_true(second.save_game(_valid_state(301)),
		"the second web instance saves its newer colony")
	var newer_payload := String(_ls[GameState.SAVE_KEY])
	assert_false(first.save_game(_valid_state(302)),
		"the stale web instance cannot overwrite the newer save")
	assert_eq(String(_ls[GameState.SAVE_KEY]), newer_payload,
		"the refused web write leaves the newer payload intact")
	assert_true(second.save_game(_valid_state(303)),
		"the web writer can save again after its own successful write")
	first.free()
	second.free()

func flow_staged_undo_recovers_when_live_save_absent_web() -> void:
	_reset_web_slot()
	_gs._backup_counter = 0
	_gs.save_game(_valid_state(10))
	var backup: String = _gs.backup_save()
	if not assert_true(not backup.is_empty(), "web backup exists for the missing-live undo flow"):
		return
	_gs.save_game(_valid_state(50))
	_fail_write_keys[GameState.SAVE_KEY] = true
	assert_eq(_gs.restore_backup(backup), "", "restore fails when the live write fails")
	_fail_write_keys.clear()
	assert_true(_ls.has(GameState.UNDO_STAGE_KEY), "the failed restore kept its staging capture")
	_ls.erase(GameState.SAVE_KEY)
	assert_false(_gs.has_live_save(), "fixture: no live save before undo")
	var undone: String = _gs.undo_restore_backup()
	assert_eq(undone, GameState.UNDO_STAGE_KEY,
		"stage-only undo proceeds with no live save and a nonempty capture identity")
	assert_eq(int(_gs.load_game().get("tick", -1)), 50,
		"the recovered save is the failed restore's pre-restore capture")

func flow_staged_reapply_refuses_over_a_replacement_web() -> void:
	_reset_web_slot()
	_gs._backup_counter = 0
	_gs.save_game(_valid_state(10))
	var backup: String = _gs.backup_save()
	if not assert_true(not backup.is_empty(), "web backup exists for the replacement reapply flow"):
		return
	_gs.save_game(_valid_state(50))
	_fail_write_keys[GameState.SAVE_KEY] = true
	assert_eq(_gs.restore_backup(backup), "", "restore fails when the live write fails")
	_fail_write_keys.clear()
	_gs.save_game(_valid_state(60))
	var replacement := String(_ls[GameState.SAVE_KEY])
	assert_eq(_gs.reapply_failed_restore_capture(), "",
		"the identity comparison still refuses a capture over a replacement")
	assert_eq(String(_ls[GameState.SAVE_KEY]), replacement,
		"the refused reapply leaves the replacement payload intact")
	_gs.clear_restore_undo()

func flow_failed_undo_copy_keeps_identity_metadata_web() -> void:
	_reset_web_slot()
	_gs._backup_counter = 0
	_gs.save_game(_valid_state(10))
	_gs.backup_save()
	_gs.save_game(_valid_state(50))
	assert_true(not _gs.restore_backup().is_empty(),
		"fixture: the restore lands and arms undo")
	var live_before := String(_ls[GameState.SAVE_KEY])
	_fail_write_keys[GameState.SAVE_KEY] = true
	assert_eq(_gs.undo_restore_backup(), "",
		"undo reports failure when the copy over the live save fails")
	_fail_write_keys.clear()
	assert_eq(String(_ls[GameState.SAVE_KEY]), live_before,
		"the failed undo leaves the live payload intact")
	assert_true(_ls.has(GameState.UNDO_IDENTITY_KEY),
		"the failed undo keeps its identity metadata for a retry")
	assert_true(_ls.has(GameState.UNDO_SAVE_KEY),
		"the failed undo preserves its recovery slot")
	assert_false(_gs._restore_metadata_invalid,
		"the failed undo does not latch the identity guard off")
	var fresh := _fresh_web_instance()
	assert_eq(fresh.undo_restore_backup(), GameState.UNDO_SAVE_KEY,
		"a fresh instance retries the undo past the failed copy")
	assert_eq(int(fresh.load_game().get("tick", -1)), 50,
		"the retried undo recovers the pre-restore capture")
	fresh.free()

func flow_failed_reapply_copy_keeps_identity_metadata_web() -> void:
	_reset_web_slot()
	_gs._backup_counter = 0
	_gs.save_game(_valid_state(10))
	var backup: String = _gs.backup_save()
	if not assert_true(not backup.is_empty(), "web backup exists for the failed-reapply flow"):
		return
	_gs.save_game(_valid_state(50))
	_fail_write_keys[GameState.SAVE_KEY] = true
	assert_eq(_gs.restore_backup(backup), "", "restore fails when the live write fails")
	_ls.erase(GameState.SAVE_KEY)
	assert_eq(_gs.reapply_failed_restore_capture(), "",
		"reapply reports failure when the copy over the live save fails")
	_fail_write_keys.clear()
	assert_true(_ls.has(GameState.UNDO_IDENTITY_KEY),
		"the failed reapply keeps its identity metadata for a retry")
	assert_true(_ls.has(GameState.UNDO_STAGE_KEY),
		"the failed reapply preserves its staging capture")
	var fresh := _fresh_web_instance()
	assert_eq(fresh.reapply_failed_restore_capture(), GameState.UNDO_STAGE_KEY,
		"a fresh instance retries the reapply past the failed copy")
	assert_eq(int(fresh.load_game().get("tick", -1)), 50,
		"the retried reapply recovers the pre-restore capture")
	fresh.free()


func flow_failed_metadata_rewrite_stays_closed_web() -> void:
	_reset_web_slot()
	_gs._backup_counter = 0
	_gs.save_game(_valid_state(10))
	var backup: String = _gs.backup_save()
	if not assert_true(not backup.is_empty(), "web backup exists for the metadata-rewrite flow"):
		return
	_gs.save_game(_valid_state(50))
	_fail_write_keys[GameState.SAVE_KEY] = true
	assert_eq(_gs.restore_backup(backup), "", "fixture: the restore fails when the live write fails")
	_fail_write_keys.clear()
	_ls.erase(GameState.SAVE_KEY)
	_fail_write_keys[GameState.SAVE_KEY] = true
	_fail_write_keys[GameState.UNDO_IDENTITY_KEY] = true
	assert_eq(_gs.reapply_failed_restore_capture(), "",
		"reapply fails when both the copy and metadata rewrite fail")
	_fail_write_keys.clear()
	assert_true(_gs._restore_metadata_invalid,
		"the failed metadata rewrite latches the identity guard")
	assert_false(_ls.has(GameState.UNDO_IDENTITY_KEY),
		"the failed metadata rewrite leaves no usable sidecar")
	assert_true(_ls.has(GameState.UNDO_STAGE_KEY),
		"the failed reapply preserves its staging capture")
	assert_eq(_gs.reapply_failed_restore_capture(), "",
		"the invalid metadata latch refuses the missing-live retry")
	assert_false(_gs.has_live_save(), "the refused retry does not recreate the live save")
	assert_true(_ls.has(GameState.UNDO_STAGE_KEY),
		"the refused retry preserves the staging capture")
	_gs.clear_restore_undo()


# Issue #618 review (web arm): an undo that dies after the sidecar drop but
# before the copy-back leaves its transaction marker behind; a fresh instance
# completes that undo from the marker instead of refusing the capture.
func flow_interrupted_undo_marker_completes_web() -> void:
	_reset_web_slot()
	_gs._backup_counter = 0
	_gs.save_game(_valid_state(10))
	_gs.backup_save()
	_gs.save_game(_valid_state(50))
	assert_true(not _gs.restore_backup().is_empty(),
		"fixture: the restore lands and arms undo")
	# The persisted state a crash between the sidecar drop and the copy
	# leaves: the marker names the restored live save and the undo slot.
	assert_true(_gs._write_undo_txn_marker(_gs.live_save_identity(), "undo"),
		"fixture: the interrupted undo's transaction marker exists")
	_ls.erase(GameState.UNDO_IDENTITY_KEY)
	var fresh := _fresh_web_instance()
	assert_eq(fresh.undo_restore_backup(), GameState.UNDO_SAVE_KEY,
		"a fresh instance completes the interrupted undo from its marker")
	assert_eq(int(fresh.load_game().get("tick", -1)), 50,
		"the completed undo recovers the pre-restore capture")
	assert_false(_ls.has(GameState.UNDO_TXN_KEY),
		"the completed undo removes the transaction marker")
	fresh.free()


# Issue #618 review (web arm): a second restore must not destroy a capture the
# sidecar designates in the staging key. It preserves that capture in the undo
# key first; when the restore's own sidecar designation then fails — the crash
# window's persisted state, where a failed write keeps the previous sidecar —
# the restore aborts and the earlier restore is still undoable through the
# preserved capture.
func flow_second_restore_preserves_designated_stage_capture_web() -> void:
	_reset_web_slot()
	_gs._backup_counter = 0
	_gs.save_game(_valid_state(410))
	var backup: String = _gs.backup_save()
	if not assert_true(not backup.is_empty(), "web backup exists for the designated-capture flow"):
		return
	_gs.save_game(_valid_state(411))
	# Build the promotion-failure pre-state through the real flow: the first
	# restore lands, its promotion fails, and the staging key keeps the
	# pre-restore capture as its only copy while the sidecar designates it.
	_fail_write_keys[GameState.UNDO_SAVE_KEY] = true
	var first_restore: String = _gs.restore_backup(backup)
	_fail_write_keys.clear()
	assert_eq(first_restore, backup,
		"fixture: the first restore lands despite the failed promotion")
	assert_true(_ls.has(GameState.UNDO_STAGE_KEY),
		"fixture: the failed promotion keeps the staging capture")
	assert_false(_ls.has(GameState.UNDO_SAVE_KEY),
		"fixture: the undo key is empty in the promotion-failure shape")
	assert_eq(_gs._restore_sidecar_capture_slot(), "stage",
		"fixture: the sidecar designates the staging key")
	# The crash window's persisted state: the second restore's sidecar
	# designation write fails, so the previous sidecar — with the fix, the
	# preservation's "undo" designation — stays authoritative.
	var prior_writer: Callable = _gs._local_storage_writer
	_gs._local_storage_writer = func(key: String, payload: String) -> bool:
		if key == GameState.UNDO_IDENTITY_KEY and payload.find("\"capture\":\"stage\"") != -1:
			return false
		return prior_writer.call(key, payload)
	assert_eq(_gs.restore_backup(backup), "",
		"the second restore aborts when its sidecar designation write fails")
	_gs._local_storage_writer = prior_writer
	var fresh := _fresh_web_instance()
	assert_eq(fresh.undo_restore_backup(), GameState.UNDO_SAVE_KEY,
		"a fresh instance undoes the first restore through the preserved capture")
	assert_eq(int(fresh.load_game().get("tick", -1)), 411,
		"the recovered save is the pre-first-restore colony")
	assert_eq(int(_gs._local_storage_reader.call(GameState.UNDO_STAGE_KEY).get("tick", -1)), 410,
		"the second restore's staging capture survives unconsumed")
	fresh.free()
	_gs.clear_restore_undo()


# ── Helpers ──────────────────────────────────────────────────────────────────

func _valid_state(tick: int) -> Dictionary:
	return {
		"save_version": 2,
		"tick": tick,
		"resources": {"wood": 0, "stone": 0, "food": 0},
		"harvested": {"wood": 0, "stone": 0, "food": 0},
		"workers": [],
		"tiles": [],
		"builds": [],
		"events": [],
	}

func _fresh_web_instance() -> Node:
	var instance = GameState.new()
	root.add_child(instance)
	instance.use_local_storage = true
	instance._local_storage_reader = _gs._local_storage_reader
	instance._local_storage_writer = _gs._local_storage_writer
	instance._local_storage_remover = _gs._local_storage_remover
	return instance

func _parsed_backups() -> Dictionary:
	if not _ls.has(GameState.BACKUP_STORAGE_KEY):
		return {}
	var parsed: Variant = JSON.parse_string(String(_ls[GameState.BACKUP_STORAGE_KEY]))
	return parsed if parsed is Dictionary else {}
