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
	await _bootstrap_refuses_under_a_foreign_lock()
	await _blocked_bootstrap_keeps_the_undo_slot()
	await _identity_mismatch_bootstrap_keeps_restore_bookkeeping()
	await _delete_save_cancels_under_a_foreign_lock()
	await _restore_backup_cancels_under_a_foreign_lock()
	await _an_old_timestamp_never_reclaims_a_live_owner()
	await _a_dead_owner_lock_is_claimed()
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


## Issue #618 review (game_state.gd): elapsed time must never reclaim a live
## in-flight writer. A lock whose owner pid is alive keeps the save blocked
## however old its timestamp reads, and the save stays byte-identical.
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


## Issue #618 review (the replacement-directory race): a second stale breaker
## that inspected the same abandoned lock must never remove a replacement
## directory a new owner won in the meantime. Acting on its earlier
## inspection, the second breaker claims the directory the first breaker now
## holds, finds the first breaker's owner file, and gives the lock up — the
## directory and its owner file are never removed.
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
	game_state.save_game(_previous_colony_save(tick_value))
	return assert_true(FileAccess.file_exists(SAVE_PATH),
		"fixture: the colony save is on disk")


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
