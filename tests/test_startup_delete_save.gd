extends "res://tests/test_case.gd"
## Issue #601: the startup menu's "Delete Save" escape for a save that
## cannot be backed up.
##
## Issue #594 gates New Game and startup orientation changes on a successful
## backup of the live save. When the snapshot fails (disk full, unreadable
## save file), the gate leaves the live save untouched — and, with no in-app
## way to clear it, the player was locked out until they deleted the save
## file by hand. This suite drives the real main.tscn scene through the
## Delete Save button and its confirmation overlay, and pins the end-to-end
## escape: after a confirmed deletion, New Game proceeds even while the
## backup path is still failing.
##
## The deletion rule under test: only the live save is removed. Backups and
## settings stay on disk (issue #404), and the restore undo slot — staging
## for the deleted save — is discarded with it (issue #525). The button
## itself never sits beside a normal, unblocked flow: it is revealed only
## once the #594 gate has blocked a reset (issue #601), and the reveal ends
## with the block: confirmed delete, successful New Game, Load Game, or
## restore. A confirmed delete also discards the in-memory colony so the
## quit flush cannot write the deleted save back (PR #604 review); a blocked
## reset keeps the colony but latches persist() off until the block ends, so
## the quit flush cannot write it over the un-backable live save (PR #599
## review); a save removed outside the app while the confirmation is open is
## never reported as deleted; the confirmation binds to live_save_identity()
## — the content MD5 while the file is readable, size+mtime otherwise — so
## an unreadable save stays safely deletable, while one whose identity reads
## empty is never deleted (PR #599 review); delete_live_save re-verifies
## that identity at the moment of removal so a replacement that lands after
## the confirmation's check survives too; and a failed unlink after the
## staging rename rolls the save back onto the vacated live path instead of
## silently vacating it (PR #599 review).
##
## Developer data safety (issue #521 review convention): the suite must
## never delete the developer's own user:// backups, the only recovery
## path for a real save. Setup MOVES every pre-existing backup into a
## subdirectory list_backups() cannot see and teardown moves them back;
## the suite only ever deletes backup files it created itself (PR #604
## review).

const SAVE_PATH := "user://windowstead.save"
const SETTINGS_PATH := "user://windowstead.settings"
## Mirrors GameState.BACKUP_PREFIX (scripts/game_state.gd).
const BACKUP_PREFIX := "windowstead-backup-"
## Must NOT start with BACKUP_PREFIX, or list_backups() would still see it.
const STASH_DIR_NAME := "startup_delete_save_suite_stash"
const STASH_DIR := "user://" + STASH_DIR_NAME
## A tick value no bootstrapped colony can produce.
const PREVIOUS_TICK := 99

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

	# Hide (never delete) the developer's backups before anything in this
	# suite writes or removes one, including anything main.tscn does on
	# ready (issue #521 review convention). A run that died mid-suite
	# leaves them in the stash; setup returns them before stashing again.
	# If stashing is impossible the suite refuses to run rather than risk
	# deleting them. The abort changed no player data, so the journal the
	# capture wrote is dropped instead of left to replay stale data over
	# later progress (PR #599 review).
	if not _stash_preexisting_backups():
		discard_pending_user_data()
		print("SETUP FAILED: developer backups could not be stashed; refusing to run")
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

	await _delete_button_hidden_until_the_gate_blocks()
	await _cancel_keeps_the_live_save()
	await _confirm_deletes_save_keeps_backups_and_settings()
	await _delete_discards_restore_undo_slot()
	await _deleted_save_unblocks_new_game_when_backup_fails()
	await _new_game_retry_recovers_a_stranded_save()
	await _new_game_blocks_when_stranded_save_recovery_fails()
	await _confirmed_delete_discards_the_loaded_colony()
	await _startup_menu_dismisses_delete_confirm()
	await _load_game_after_a_blocked_gate_rehides_the_escape()
	await _escape_dismisses_delete_confirm()
	await _confirm_after_an_external_delete_claims_no_deletion()
	await _confirm_after_an_external_replace_cancels()
	await _blocked_reset_keeps_colony_and_latches_persist()
	await _confirm_after_an_unverifiable_replace_cancels()
	await _confirm_after_an_unreadable_replace_of_an_unreadable_save_cancels()
	await _unreadable_save_deletes_end_to_end()
	await _delete_live_save_demands_a_verified_identity()
	await _unlink_failure_rolls_the_save_back()
	await _unlink_failure_surfaces_the_staged_save()

	_delete_suite_backups()
	main.queue_free()
	game_state.queue_free()
	restore_user_data(previous_user_data)
	# After the restore on purpose: a stash leftover from an interrupted run
	# was not in this run's capture, and the restore deletes root backups it
	# did not capture — returning first would let it delete the leftover.
	_return_stashed_backups()


## Flow 1: the startup menu carries Delete Save, but it never appears beside
## a normal, unblocked flow — no save on disk, or a save whose backup would
## succeed. The reveal happens only on a blocked gate (flow 5).
func _delete_button_hidden_until_the_gate_blocks() -> void:
	print("")
	print("--- delete save stays hidden until the gate blocks (issue #601) ---")
	_reset_session("bottom")
	main.show_startup_menu()

	assert_not_null(main.startup_delete_button,
		"startup menu builds the delete button")
	assert_eq(main.startup_delete_button.text, "Delete Save",
		"startup delete button is labeled 'Delete Save'")
	assert_false(main.startup_delete_button.visible,
		"delete button never appears with no save on disk")

	# A live save in an otherwise unblocked flow: New Game would back it up
	# fine, so the destructive escape must not sit beside it (issue #601).
	game_state.save_game(_previous_colony_save())
	main.refresh_save_action_buttons()
	assert_false(main.startup_delete_button.visible,
		"delete button stays hidden in a normal, unblocked flow")


## Flow 2: pressing the button asks first; Cancel leaves the save alone.
func _cancel_keeps_the_live_save() -> void:
	print("")
	print("--- cancel keeps the live save (issue #601) ---")
	_reset_session("bottom")
	game_state.save_game(_previous_colony_save())
	var save_before := read_user_text(SAVE_PATH)

	main._on_delete_save_pressed()
	assert_true(main.delete_confirm_panel.visible,
		"pressing Delete Save opens the confirmation overlay")
	assert_true(FileAccess.file_exists(SAVE_PATH),
		"the save is still on disk while confirmation is pending")

	var cancel_button: Button = main.delete_confirm_panel.find_child(
		"DeleteConfirmCancel", true, false) as Button
	assert_not_null(cancel_button, "confirmation overlay names its Cancel button")
	cancel_button.pressed.emit()

	assert_false(main.delete_confirm_panel.visible,
		"cancelling hides the confirmation overlay")
	assert_eq(read_user_text(SAVE_PATH), save_before,
		"cancelling leaves the live save byte-identical")


## Flow 3: confirming removes only the live save. The backup, its content,
## and the settings file all survive, and the button re-disables.
func _confirm_deletes_save_keeps_backups_and_settings() -> void:
	print("")
	print("--- confirm deletes the save, keeps backups and settings (issue #601) ---")
	_reset_session("bottom")
	game_state.save_game(_previous_colony_save())
	# _reset_session's clear_game() deletes the settings file, so write one
	# before capturing: an empty-vs-empty comparison would be vacuous.
	if not assert_true(game_state.save_settings({"dock_anchor": "bottom", "tick_speed": 0}),
			"fixture: settings file written"):
		return
	var backup_path: String = String(game_state.backup_save())
	if not assert_true(not backup_path.is_empty(), "fixture: backup created"):
		return
	var backup_before := read_user_text(backup_path)
	var settings_before := read_user_text(SETTINGS_PATH)
	if not assert_not_empty(settings_before, "fixture: settings file has content"):
		return

	main._on_delete_save_pressed()
	assert_true(main.delete_confirm_panel.visible,
		"pressing Delete Save opens the confirmation overlay")
	var delete_button: Button = main.delete_confirm_panel.find_child(
		"DeleteConfirmDelete", true, false) as Button
	assert_not_null(delete_button, "confirmation overlay names its Delete button")
	delete_button.pressed.emit()

	assert_false(main.delete_confirm_panel.visible,
		"confirming hides the confirmation overlay")
	assert_false(FileAccess.file_exists(SAVE_PATH),
		"confirming removes the live save")
	assert_false(_autoload_game_state().has_live_save(),
		"the gate predicate sees no live save after deletion")
	assert_eq(game_state.list_backups(), [backup_path],
		"the backup survives deletion under its original name")
	assert_eq(read_user_text(backup_path), backup_before,
		"the backup content is untouched by deletion")
	assert_eq(read_user_text(SETTINGS_PATH), settings_before,
		"deleting the save leaves the settings file byte-identical")
	assert_false(main.startup_delete_button.visible,
		"delete button stays hidden once the save is gone")
	assert_true(_events_mention("Save deleted"),
		"deletion surfaces a notice")


## Flow 4: the undo slot is restore staging for the deleted save, so a
## confirmed deletion discards it (issue #525 invariant).
func _delete_discards_restore_undo_slot() -> void:
	print("")
	print("--- confirm discards the restore undo slot (issue #601) ---")
	_reset_session("bottom")
	game_state.save_game(_previous_colony_save())
	game_state.snapshot_for_restore()
	if not assert_true(game_state.has_restore_undo(), "fixture: undo slot seeded"):
		return

	main._on_delete_save_pressed()
	var delete_button: Button = main.delete_confirm_panel.find_child(
		"DeleteConfirmDelete", true, false) as Button
	delete_button.pressed.emit()

	assert_false(game_state.has_restore_undo(),
		"deleting the save discards the undo slot")


## Flow 5, the core escape (issue #601): a live save whose snapshot fails
## blocks New Game (#594); a confirmed Delete Save unblocks it even while
## the backup path is still failing.
func _deleted_save_unblocks_new_game_when_backup_fails() -> void:
	print("")
	print("--- confirmed deletion unblocks a backup-blocked New Game (issue #601) ---")
	_reset_session("bottom")
	game_state.save_game(_previous_colony_save())
	var autoload_state := _autoload_game_state()
	var previous_hook: Callable = autoload_state._copy_write_hook
	var save_tmp := String(autoload_state._copy_tmp_path(String(autoload_state.SAVE_PATH))) + ".write"
	autoload_state._copy_write_hook = func(tmp_path: String, content: String) -> bool:
		if tmp_path.begins_with(save_tmp):
			return autoload_state._copy_write_impl(tmp_path, content)
		return false

	main.select_startup_anchor("bottom")
	main._on_startup_new_game()
	if not assert_true(_events_mention("could not be backed up"),
			"fixture: New Game blocked while the snapshot fails"):
		autoload_state._copy_write_hook = previous_hook
		return
	assert_false(main.game_active, "fixture: blocked New Game activated no colony")
	assert_true(main.startup_delete_button.visible,
		"the blocked gate reveals the delete escape")

	main._on_delete_save_pressed()
	var delete_button: Button = main.delete_confirm_panel.find_child(
		"DeleteConfirmDelete", true, false) as Button
	delete_button.pressed.emit()
	assert_false(FileAccess.file_exists(SAVE_PATH),
		"the escape deletes the un-backable save")
	assert_false(main.startup_delete_button.visible,
		"the escape hides again once the un-backable save is gone")

	main._on_startup_new_game()
	autoload_state._copy_write_hook = previous_hook

	assert_true(main.game_active,
		"New Game bootstraps once the un-backable save is deleted")
	assert_true(FileAccess.file_exists(SAVE_PATH),
		"the escape leaves a fresh colony on disk")
	assert_eq(int(autoload_state.load_game().get("tick", -1)), 0,
		"the fresh colony, not the old one, is persisted")
	assert_false(_events_mention("could not be backed up"),
		"the unblocked New Game raises no backup failure again")
	main.show_startup_menu()
	assert_false(main.startup_delete_button.visible,
		"a successful New Game re-hides the escape for the next session")


## Flow (PR #618 review): a writer that crashed after moving the live save
## aside leaves the colony in the dot-prefixed staging sibling, and this
## instance skipped the startup sweep because the writer held the lock. The
## New Game gate must retry recovery under its own lock before observing
## absence, so the reset backs up the stranded colony instead of creating a
## new one over an un-backable save.
func _new_game_retry_recovers_a_stranded_save() -> void:
	print("")
	print("--- New Game retry recovers a save stranded by a crashed writer (issue #618 review) ---")
	_reset_session("bottom")
	var autoload_state := _autoload_game_state()
	# The crash point: the live save was renamed to the staging sibling and
	# the replacement never installed, so only the sibling holds the colony.
	var stray := String(autoload_state._copy_stale_path(String(autoload_state.SAVE_PATH)))
	var previous_save := JSON.stringify(_previous_colony_save())
	var stray_file := FileAccess.open(stray, FileAccess.WRITE)
	if not assert_not_null(stray_file, "fixture: the stranded staging sibling can be written"):
		return
	stray_file.store_string(previous_save)
	stray_file.close()
	assert_false(FileAccess.file_exists(SAVE_PATH),
		"fixture: the live save is absent while the sibling holds the colony")

	main.select_startup_anchor("bottom")
	main._on_startup_new_game()

	assert_true(main.game_active,
		"the gate's retry adopts the stranded save instead of seeing no save")
	var backups: Array[String] = autoload_state.list_backups()
	assert_eq(backups.size(), 1, "the retry leaves exactly one backup of the stranded save")
	if backups.size() == 1:
		assert_eq(read_user_text(backups[0]), previous_save,
			"the backup holds the stranded colony, not the fresh one")
	assert_eq(int(autoload_state.load_game().get("tick", -1)), 0,
		"the fresh colony, not the stranded one, is persisted after the reset")
	assert_false(FileAccess.file_exists(stray),
		"the adoption consumed the staging sibling")


## Flow (PR #618 review): when the retry cannot move the stranded save onto
## the absent path, the gate must block like a failed backup instead of
## treating the absent path as a first run and writing a fresh colony over
## the stranded sibling.
func _new_game_blocks_when_stranded_save_recovery_fails() -> void:
	print("")
	print("--- New Game blocks when the stranded save cannot be recovered (issue #618 review) ---")
	_reset_session("bottom")
	var autoload_state := _autoload_game_state()
	var stray := String(autoload_state._copy_stale_path(String(autoload_state.SAVE_PATH)))
	var previous_save := JSON.stringify(_previous_colony_save())
	var stray_file := FileAccess.open(stray, FileAccess.WRITE)
	if not assert_not_null(stray_file, "fixture: the stranded staging sibling can be written"):
		return
	stray_file.store_string(previous_save)
	stray_file.close()
	var previous_rename: Callable = autoload_state._rename_hook
	autoload_state._rename_hook = func(from_path: String, to_path: String) -> int:
		if from_path == stray and to_path == String(autoload_state.SAVE_PATH):
			return ERR_FILE_CANT_WRITE
		return autoload_state._rename_file(from_path, to_path)

	main.select_startup_anchor("bottom")
	main._on_startup_new_game()
	autoload_state._rename_hook = previous_rename

	assert_false(main.game_active, "the blocked gate activated no colony")
	assert_true(_events_mention("could not be recovered"),
		"the blocked gate names the recovery failure")
	assert_false(FileAccess.file_exists(SAVE_PATH),
		"the blocked gate writes no fresh colony over the absent save")
	assert_true(FileAccess.file_exists(stray),
		"the stranded sibling is left in place, not overwritten")
	assert_eq(autoload_state.list_backups().size(), 0,
		"the blocked gate takes no backup of a save it could not recover")


## Flow 6 (PR #604 review): the confirmed delete must survive the quit flush.
## exit_game(), window close, and the web unload flush all run persist(true),
## and a loaded colony left in memory would write back over the deleted save.
func _confirmed_delete_discards_the_loaded_colony() -> void:
	print("")
	print("--- confirmed delete discards the colony against the quit flush (PR #604 review) ---")
	_reset_session("bottom")
	game_state.save_game(_previous_colony_save())
	# The state the review described: the startup menu is up while the loaded
	# colony stays in memory — open_startup_menu() clears game_active and
	# leaves state alone.
	if not assert_true(main.load_saved_game(),
			"fixture: the colony loads through the normal path"):
		return
	main.game_active = false
	if not assert_true(main.has_persistable_colony(),
			"fixture: a loaded colony is in memory behind the startup menu"):
		return

	main._on_delete_save_pressed()
	var delete_button: Button = main.delete_confirm_panel.find_child(
		"DeleteConfirmDelete", true, false) as Button
	assert_not_null(delete_button, "confirmation overlay names its Delete button")
	delete_button.pressed.emit()

	assert_false(FileAccess.file_exists(SAVE_PATH),
		"the confirmed delete removes the live save")
	assert_false(main.has_persistable_colony(),
		"the confirmed delete discards the in-memory colony")
	# The flush exit_game(), window close, and the web unload all run.
	main.persist(true)
	assert_false(FileAccess.file_exists(SAVE_PATH),
		"the quit flush does not write the deleted save back")


## Flow 7: a confirmation belongs to the menu that opened it; leaving the
## startup menu dismisses it without touching the save.
func _startup_menu_dismisses_delete_confirm() -> void:
	print("")
	print("--- startup menu transition dismisses the delete confirm (issue #601) ---")
	_reset_session("bottom")
	game_state.save_game(_previous_colony_save())
	var save_before := read_user_text(SAVE_PATH)

	main._on_delete_save_pressed()
	assert_true(main.delete_confirm_panel.visible,
		"pressing Delete Save opens the confirmation overlay")
	main.hide_startup_menu()

	assert_false(main.delete_confirm_panel.visible,
		"leaving the startup menu dismisses the pending confirmation")
	assert_eq(read_user_text(SAVE_PATH), save_before,
		"dismissal leaves the live save byte-identical")


## Flow 8 (PR #604 review): the reveal is a verdict on the save the gate
## just read, not a permanent flag. After a successful Load Game the flow
## is normal again, so reopening the startup menu (what the in-game
## New Game/Reset buttons do) must not show the escape.
func _load_game_after_a_blocked_gate_rehides_the_escape() -> void:
	print("")
	print("--- successful Load Game re-hides the escape (PR #604 review) ---")
	_reset_session("bottom")
	game_state.save_game(_previous_colony_save())
	var autoload_state := _autoload_game_state()
	var previous_hook: Callable = autoload_state._copy_write_hook
	autoload_state._copy_write_hook = func(_tmp_path: String, _content: String) -> bool: return false

	main._on_startup_new_game()
	if not assert_true(main.startup_delete_button.visible,
			"fixture: the blocked gate reveals the delete escape"):
		autoload_state._copy_write_hook = previous_hook
		return

	main._on_startup_load_game()
	autoload_state._copy_write_hook = previous_hook
	if not assert_true(main.game_active,
			"fixture: Load Game succeeds after the blocked gate"):
		return
	assert_true(autoload_state.has_live_save(),
		"fixture: a live save still exists behind the loaded colony")

	main.open_startup_menu()
	assert_false(main.startup_delete_button.visible,
		"a successful Load Game re-hides the escape for the reopened menu")


## Flow 9 (PR #604 review): Escape dismisses the delete confirmation the same
## way the restore overlay does (issue #521 review round 2), without touching
## the save; unrelated unhandled input is not swallowed.
func _escape_dismisses_delete_confirm() -> void:
	print("")
	print("--- Escape dismisses the delete confirm (PR #604 review) ---")
	_reset_session("bottom")
	game_state.save_game(_previous_colony_save())
	var save_before := read_user_text(SAVE_PATH)

	main._on_delete_save_pressed()
	assert_true(main.delete_confirm_panel.visible,
		"confirmation opens before the Escape dismissal")

	var click := InputEventMouseButton.new()
	click.button_index = MOUSE_BUTTON_LEFT
	click.pressed = true
	main._unhandled_input(click)
	assert_true(main.delete_confirm_panel.visible,
		"unrelated input leaves the confirmation open")

	var escape := InputEventKey.new()
	escape.keycode = KEY_ESCAPE
	escape.pressed = true
	main._unhandled_input(escape)

	assert_false(main.delete_confirm_panel.visible,
		"Escape dismisses the delete confirmation panel")
	assert_eq(read_user_text(SAVE_PATH), save_before,
		"dismissing with Escape leaves the live save byte-identical")


## Flow 10 (PR #604 review, info): the save can be removed outside the app
## while the confirmation is open, and delete_live_save() reports success
## even when there was nothing to remove. Confirming must not claim a
## deletion that removed nothing; the loaded colony is still discarded so
## the quit flush cannot write a save back.
func _confirm_after_an_external_delete_claims_no_deletion() -> void:
	print("")
	print("--- confirm after an external delete claims no deletion (PR #604 review) ---")
	_reset_session("bottom")
	game_state.save_game(_previous_colony_save())
	if not assert_true(main.load_saved_game(),
			"fixture: the colony loads through the normal path"):
		return
	main.game_active = false
	if not assert_true(main.has_persistable_colony(),
			"fixture: a loaded colony is in memory behind the startup menu"):
		return
	main._on_delete_save_pressed()
	if not assert_true(main.delete_confirm_panel.visible,
			"fixture: the confirmation opens while the save exists"):
		return

	# The save disappears outside the app while the confirmation is open.
	game_state.clear_game()
	if not assert_false(FileAccess.file_exists(SAVE_PATH),
			"fixture: the save file is gone before confirming"):
		return

	var delete_button: Button = main.delete_confirm_panel.find_child(
		"DeleteConfirmDelete", true, false) as Button
	assert_not_null(delete_button, "confirmation overlay names its Delete button")
	delete_button.pressed.emit()

	assert_false(main.has_persistable_colony(),
		"confirming discards the loaded colony against the quit flush")
	main.persist(true)
	assert_false(FileAccess.file_exists(SAVE_PATH),
		"the quit flush does not write a save back after the external delete")
	assert_false(_events_mention("Save deleted"),
		"the notice does not claim a deletion that removed nothing")
	assert_true(_events_mention("No save to delete"),
		"the notice says there was nothing to delete")


## Flow 11 (PR #599 review): the confirmation deletes the save the gate
## warned about, not whatever the slot holds at confirm time. A replacement
## written while the dialog is open must not be deleted: the handler cancels,
## the replacement stays on disk byte-for-byte, and the notice says nothing
## was deleted. A later gate block re-binds the escape to the current save.
func _confirm_after_an_external_replace_cancels() -> void:
	print("")
	print("--- confirm after an external replace cancels (PR #599 review) ---")
	_reset_session("bottom")
	game_state.save_game(_previous_colony_save())
	var autoload_state := _autoload_game_state()
	var previous_hook: Callable = autoload_state._copy_write_hook
	autoload_state._copy_write_hook = func(_tmp_path: String, _content: String) -> bool: return false
	main.show_startup_menu()
	main.select_startup_anchor("bottom")
	main._on_startup_new_game()
	await process_frame
	if not assert_true(main.startup_delete_button.visible,
			"fixture: the gate blocked and revealed the delete escape"):
		autoload_state._copy_write_hook = previous_hook
		return
	main._on_delete_save_pressed()
	var delete_button: Button = main.delete_confirm_panel.find_child(
		"DeleteConfirmDelete", true, false) as Button
	if not assert_not_null(delete_button,
			"fixture: the confirmation opens over the warned save"):
		autoload_state._copy_write_hook = previous_hook
		return

	# The slot is replaced with a different save while the dialog is open.
	var replacement := _previous_colony_save()
	replacement["tick"] = PREVIOUS_TICK + 1
	game_state.save_game(replacement)
	var replacement_text := read_user_text(SAVE_PATH)

	delete_button.pressed.emit()
	autoload_state._copy_write_hook = previous_hook

	assert_eq(read_user_text(SAVE_PATH), replacement_text,
		"the replacement save is untouched by the cancelled delete")
	assert_true(_events_mention("The save changed since this warning"),
		"the notice says the save changed and nothing was deleted")
	assert_false(_events_mention("Save deleted"),
		"the notice does not claim a deletion of the replacement")
	assert_eq(autoload_state.list_backups().size(), 0,
		"the cancelled delete creates no backup")


## Flow 12 (PR #599 review): a blocked reset keeps the in-memory colony — it
## may hold progress the debounced save never reached — but latches persist()
## off, so the quit flush (exit_game, window close, web unload -> persist(true))
## cannot write it over the live save a newer save may have replaced while the
## menu was up. The explicit Save refuses honestly, and a successful Load Game
## lifts the latch so saving resumes.
func _blocked_reset_keeps_colony_and_latches_persist() -> void:
	print("")
	print("--- blocked reset keeps the colony and latches persist (PR #599 review) ---")
	_reset_session("bottom")
	game_state.save_game(_previous_colony_save())
	if not assert_true(main.load_saved_game(),
			"fixture: the colony loads through the normal path"):
		return
	# A newer save lands on disk while the loaded colony stays in memory —
	# open_startup_menu() clears game_active and leaves state alone.
	var replacement := _previous_colony_save()
	replacement["tick"] = PREVIOUS_TICK + 1
	game_state.save_game(replacement)
	var live_text := read_user_text(SAVE_PATH)
	main.open_startup_menu()

	var autoload_state := _autoload_game_state()
	var previous_hook: Callable = autoload_state._copy_write_hook
	autoload_state._copy_write_hook = func(_tmp_path: String, _content: String) -> bool: return false

	main._on_startup_new_game()
	autoload_state._copy_write_hook = previous_hook

	if not assert_true(_events_mention("could not be backed up"),
			"fixture: the gate blocked the reset over the newer save"):
		return
	assert_true(main.has_persistable_colony(),
		"the blocked reset keeps the in-memory colony")
	main.save_game()
	assert_true(_events_mention("Save refused while the reset is blocked"),
		"the explicit Save refuses while the gate blocks instead of claiming a save")
	assert_eq(read_user_text(SAVE_PATH), live_text,
		"the refused save leaves the live save byte-identical")
	# The flush exit_game(), window close, and the web unload all run.
	main.persist(true)
	assert_eq(read_user_text(SAVE_PATH), live_text,
		"the quit flush does not write the colony over the live save")

	# A successful Load Game lifts the latch: the loaded colony saves again.
	if not assert_true(main.load_saved_game(),
			"fixture: Load Game succeeds after the blocked reset"):
		return
	main.persist(true)
	assert_eq(int(autoload_state.load_game().get("tick", -1)), PREVIOUS_TICK + 1,
		"saving resumes once the block lifts")


## Flow 13 (PR #599 review): the Delete Save confirmation must not unlink a
## different save than the one it bound to. The warned save is readable, so
## the binding is its content MD5; a replacement that then becomes unreadable
## reads as a stat identity, which cannot match that binding, so it must
## cancel rather than delete — removal needs no read permission.
## (Platforms without chmod skip the scenario.)
func _confirm_after_an_unverifiable_replace_cancels() -> void:
	print("")
	print("--- confirm after an unverifiable replace cancels (PR #599 review) ---")
	_reset_session("bottom")
	game_state.save_game(_previous_colony_save())
	var autoload_state := _autoload_game_state()
	var previous_hook: Callable = autoload_state._copy_write_hook
	autoload_state._copy_write_hook = func(_tmp_path: String, _content: String) -> bool: return false
	main.show_startup_menu()
	main.select_startup_anchor("bottom")
	main._on_startup_new_game()
	await process_frame
	if not assert_true(main.startup_delete_button.visible,
			"fixture: the gate blocked and revealed the delete escape"):
		autoload_state._copy_write_hook = previous_hook
		return
	main._on_delete_save_pressed()
	var delete_button: Button = main.delete_confirm_panel.find_child(
		"DeleteConfirmDelete", true, false) as Button
	if not assert_not_null(delete_button,
			"fixture: the confirmation opens over the warned save"):
		autoload_state._copy_write_hook = previous_hook
		return

	# A different save replaces the warned one, then becomes unreadable: the
	# slot exists but its fingerprint cannot be verified.
	var replacement := _previous_colony_save()
	replacement["tick"] = PREVIOUS_TICK + 1
	game_state.save_game(replacement)
	var replacement_text := read_user_text(SAVE_PATH)
	if not _chmod_save(false):
		print("SKIP: chmod unavailable; cannot make the save unreadable here")
		autoload_state._copy_write_hook = previous_hook
		return

	delete_button.pressed.emit()
	autoload_state._copy_write_hook = previous_hook
	# Readability goes back before any teardown touches the file.
	_chmod_save(true)

	assert_true(FileAccess.file_exists(SAVE_PATH),
		"the unverifiable save is not unlinked")
	assert_eq(read_user_text(SAVE_PATH), replacement_text,
		"the unverifiable save's content is untouched")
	assert_true(_events_mention("The save changed since this warning"),
		"the notice says nothing was deleted")
	assert_false(_events_mention("Save deleted"),
		"the notice does not claim a deletion")
	assert_eq(autoload_state.list_backups().size(), 0,
		"the cancelled delete creates no backup")


## Flow 14 (PR #599 review): an unreadable warned save binds the escape to
## its stat identity (size + mtime), which a directory listing reports
## without reading the file. A different unreadable save that replaces the
## warned one while the confirmation is open reports a different stat and
## must not be deleted. (Platforms without chmod skip the scenario.)
func _confirm_after_an_unreadable_replace_of_an_unreadable_save_cancels() -> void:
	print("")
	print("--- confirm after an unreadable replace of an unreadable save cancels (PR #599 review) ---")
	_reset_session("bottom")
	game_state.save_game(_previous_colony_save())
	if not _chmod_save(false):
		print("SKIP: chmod unavailable; cannot make the warned save unreadable here")
		return
	main.show_startup_menu()
	main.select_startup_anchor("bottom")
	main._on_startup_new_game()
	await process_frame
	if not assert_true(main.startup_delete_button.visible,
			"fixture: the unreadable save blocked the gate and revealed the escape"):
		_chmod_save(true)
		return
	assert_true(main._delete_save_identity.begins_with("stat:"),
		"fixture: the unreadable warned save binds a stat identity")
	main._on_delete_save_pressed()
	var delete_button: Button = main.delete_confirm_panel.find_child(
		"DeleteConfirmDelete", true, false) as Button
	if not assert_not_null(delete_button,
			"fixture: the confirmation opens over the warned save"):
		_chmod_save(true)
		return

	# A different save replaces the warned one, then goes unreadable again:
	# the fixture's tick differs, so its size differs and the stat identity
	# cannot match the warned one.
	if not _chmod_save(true):
		_chmod_save(true)
		return
	var replacement := _previous_colony_save()
	replacement["tick"] = PREVIOUS_TICK + 1
	game_state.save_game(replacement)
	var replacement_text := read_user_text(SAVE_PATH)
	_chmod_save(false)

	delete_button.pressed.emit()
	# Readability goes back before any teardown touches the file.
	_chmod_save(true)

	assert_true(FileAccess.file_exists(SAVE_PATH),
		"the replacement unreadable save is not unlinked")
	assert_eq(read_user_text(SAVE_PATH), replacement_text,
		"the replacement unreadable save's content is untouched")
	assert_true(_events_mention("The save changed since this warning"),
		"the notice says the stat identity changed and nothing was deleted")
	assert_false(_events_mention("Save deleted"),
		"the notice does not claim a deletion")
	assert_eq(_autoload_game_state().list_backups().size(), 0,
		"the cancelled delete creates no backup")


## Flow 15 (PR #599 review): the removal itself is bound to the verified
## save. delete_live_save re-reads the identity at the moment of removal and
## refuses a stale binding, as well as a present save whose identity reads
## empty. A matching binding deletes both a readable save (content MD5) and
## an unreadable one (stat metadata), which is what keeps the unreadable
## save a deletable escape instead of a lockout.
func _delete_live_save_demands_a_verified_identity() -> void:
	print("")
	print("--- delete_live_save re-verifies at the moment of removal (PR #599 review) ---")
	_reset_session("bottom")
	game_state.save_game(_previous_colony_save())
	var save_text := read_user_text(SAVE_PATH)

	assert_false(game_state.delete_live_save("not-the-live-save"),
		"delete_live_save refuses an identity the live save does not hold")
	assert_eq(read_user_text(SAVE_PATH), save_text,
		"the refused delete leaves the save byte-identical")
	assert_true(game_state.delete_live_save(game_state.live_save_identity()),
		"delete_live_save removes the save matching the expected identity")
	assert_false(FileAccess.file_exists(SAVE_PATH),
		"the verified delete removes the save")
	assert_eq(_staging_leftovers().size(), 0,
		"the compare-and-delete leaves no staging file behind")

	game_state.save_game(_previous_colony_save())
	if not _chmod_save(false):
		print("SKIP: chmod unavailable; cannot test the unreadable save here")
		return
	assert_false(game_state.delete_live_save(""),
		"delete_live_save refuses an empty binding over a present save")
	assert_false(game_state.delete_live_save("md5:0123456789abcdef0123456789abcdef"),
		"delete_live_save refuses a content binding an unreadable save cannot verify")
	assert_false(game_state.delete_live_save("stat:999999:1"),
		"delete_live_save refuses a stat binding that is not the live file's")
	assert_true(FileAccess.file_exists(SAVE_PATH),
		"the refused deletes leave the unreadable save in place")
	assert_true(game_state.delete_live_save(game_state.live_save_identity()),
		"delete_live_save removes a save verified by stat metadata alone")
	assert_false(FileAccess.file_exists(SAVE_PATH),
		"the stat-verified delete removes the save")
	assert_eq(_staging_leftovers().size(), 0,
		"the stat-verified delete leaves no staging file behind")


## Flow (PR #599 review): the unreadable save is the lockout case #601 filed
## for — its contents cannot be read, so the backup gate blocks, but its
## stat identity is verifiable without reading. Confirming deletes it and
## New Game proceeds. (Platforms without chmod skip the scenario.)
func _unreadable_save_deletes_end_to_end() -> void:
	print("")
	print("--- unreadable save: confirm deletes, New Game unblocks (PR #599 review) ---")
	_reset_session("bottom")
	game_state.save_game(_previous_colony_save())
	if not _chmod_save(false):
		print("SKIP: chmod unavailable; cannot make the warned save unreadable here")
		return
	main.show_startup_menu()
	main.select_startup_anchor("bottom")
	main._on_startup_new_game()
	await process_frame
	if not assert_true(main.startup_delete_button.visible,
			"fixture: the unreadable save blocked the gate and revealed the escape"):
		_chmod_save(true)
		return

	main._on_delete_save_pressed()
	var delete_button: Button = main.delete_confirm_panel.find_child(
		"DeleteConfirmDelete", true, false) as Button
	if not assert_not_null(delete_button,
			"fixture: the confirmation opens over the warned save"):
		_chmod_save(true)
		return
	delete_button.pressed.emit()

	assert_false(FileAccess.file_exists(SAVE_PATH),
		"the stat-verified confirmation removes the unreadable save")
	assert_true(_events_mention("Save deleted"),
		"the deletion surfaces a notice")
	assert_eq(_staging_leftovers().size(), 0,
		"the delete leaves no staging file behind")

	main._on_startup_new_game()
	assert_true(main.game_active,
		"New Game bootstraps once the unreadable save is cleared")


## Flow 16 (PR #599 review): when the final unlink fails, the save is already
## at the staging name and the live path is vacated. Reporting failure alone
## would leave Load Game blind while the UI claims nothing changed, so the
## rollback renames the save back — but only onto a vacated live path.
func _unlink_failure_rolls_the_save_back() -> void:
	print("")
	print("--- failed unlink rolls the save back instead of vacating it (PR #599 review) ---")
	_reset_session("bottom")
	game_state.save_game(_previous_colony_save())
	var save_text := read_user_text(SAVE_PATH)
	var previous_hook: Callable = game_state._delete_remove_hook
	game_state._delete_remove_hook = func(_path: String) -> Error: return Error.ERR_LOCKED

	assert_false(game_state.delete_live_save(game_state.live_save_identity()),
		"a failed unlink reports the delete as failed")
	assert_true(FileAccess.file_exists(SAVE_PATH),
		"the rollback renames the save back onto the vacated live path")
	assert_eq(read_user_text(SAVE_PATH), save_text,
		"the rolled-back save is byte-identical")
	assert_true(game_state.delete_recovery_path().is_empty(),
		"a save rolled back onto its live path needs no recovery notice")
	assert_eq(_staging_leftovers().size(), 0,
		"the rollback leaves no staging file behind")

	# A live path recreated during the failed unlink must survive: whatever
	# recreated it is newer, and the rollback never replaces an occupied path.
	var recreated := _previous_colony_save()
	recreated["tick"] = PREVIOUS_TICK + 1
	game_state.save_game(recreated)
	var recreated_text := read_user_text(SAVE_PATH)
	game_state._delete_remove_hook = func(_path: String) -> Error:
		game_state.save_game(recreated)
		return Error.ERR_LOCKED
	assert_false(game_state.delete_live_save(game_state.live_save_identity()),
		"a failed unlink over a recreated live path reports failure")
	assert_eq(read_user_text(SAVE_PATH), recreated_text,
		"the rollback never replaces the recreated live save")
	assert_true(game_state.delete_recovery_path().is_empty(),
		"an occupied live path needs no recovery notice")
	game_state._delete_remove_hook = previous_hook
	for leftover in _staging_leftovers():
		var dir := DirAccess.open("user://")
		if dir != null:
			dir.remove(leftover)
	assert_eq(_staging_leftovers().size(), 0, "fixture: staging leftover cleaned up")


## Flow 17 (PR #599 review): when even the rollback rename fails, the verified
## save sits at the staging path and the notice must point the player there
## instead of claiming nothing changed.
func _unlink_failure_surfaces_the_staged_save() -> void:
	print("")
	print("--- rollback failure surfaces the staged save (PR #599 review) ---")
	_reset_session("bottom")
	game_state.save_game(_previous_colony_save())
	var autoload_state := _autoload_game_state()
	var previous_copy_hook: Callable = autoload_state._copy_write_hook
	var previous_remove_hook: Callable = autoload_state._delete_remove_hook
	var previous_rename_hook: Callable = autoload_state._rename_hook

	# Block the gate so the confirmation binds to this save, as a real
	# blocked New Game would.
	autoload_state._copy_write_hook = func(_tmp_path: String, _content: String) -> bool: return false
	main.show_startup_menu()
	main.select_startup_anchor("bottom")
	main._on_startup_new_game()
	await process_frame
	autoload_state._copy_write_hook = previous_copy_hook
	if not assert_true(main.startup_delete_button.visible,
			"fixture: the gate blocked and revealed the delete escape"):
		autoload_state._delete_remove_hook = previous_remove_hook
		autoload_state._rename_hook = previous_rename_hook
		return

	# The unlink fails and the rollback rename fails with it; the staged
	# save stays where it is, and the notice names the path.
	autoload_state._delete_remove_hook = func(_path: String) -> Error: return Error.ERR_LOCKED
	var renames := {"count": 0}
	autoload_state._rename_hook = func(from_path: String, to_path: String) -> Error:
		renames["count"] += 1
		if int(renames["count"]) >= 2:
			return Error.FAILED
		return DirAccess.rename_absolute(from_path, to_path)

	main._on_delete_save_pressed()
	var delete_button: Button = main.delete_confirm_panel.find_child(
		"DeleteConfirmDelete", true, false) as Button
	if not assert_not_null(delete_button,
			"fixture: the confirmation opens over the warned save"):
		autoload_state._delete_remove_hook = previous_remove_hook
		autoload_state._rename_hook = previous_rename_hook
		return
	delete_button.pressed.emit()

	autoload_state._delete_remove_hook = previous_remove_hook
	autoload_state._rename_hook = previous_rename_hook

	assert_false(FileAccess.file_exists(SAVE_PATH),
		"fixture: the rollback failure leaves the live path vacated")
	assert_true(_events_mention("Delete failed partway"),
		"the notice admits the delete failed partway instead of claiming nothing changed")
	assert_true(_events_mention(".deleting-"),
		"the notice names the staging path holding the save")
	assert_false(_events_mention("Save deleted. Backups"),
		"the notice does not claim a completed deletion")
	for leftover in _staging_leftovers():
		var dir := DirAccess.open("user://")
		if dir != null:
			dir.remove(leftover)


## Put the session in a known startup state: bottom anchor, no colony in
## memory, no save or suite backups on disk (the developer's own backups
## stay hidden in the stash directory).
func _reset_session(anchor: String) -> void:
	main.settings["dock_anchor"] = anchor
	main.sync_dock_option(anchor)
	main.apply_dock_position()
	main.state = {}
	main.game_active = false
	main._delete_save_revealed = false
	main._reset_gate_blocked = false
	game_state.clear_game()
	_delete_suite_backups()
	main.refresh_save_action_buttons()


## main.gd calls the GameState autoload, not this suite's own game_state
## node; the two share user:// files but not hook overrides (issue #594).
func _autoload_game_state() -> Node:
	return root.get_node("GameState")


## chmod the live save to 000 (exists but unreadable) or back to 644. The
## unreadable file is how a desktop save exists without readable content; its
## stat identity still binds a safe delete, and removal needs no read
## permission. Returns false where the requested readability is
## not in force: Windows chmod only maps to the read-only attribute, so exit 0
## alone does not prove unreadability, and a scenario left running on a
## "unreadable" file that still reads would assert against the wrong branch.
## A verification failure restores 644 so no cleanup inherits a restricted file.
func _chmod_save(readable: bool) -> bool:
	var mode := "644" if readable else "000"
	if OS.execute("chmod", [mode, ProjectSettings.globalize_path(SAVE_PATH)]) != 0:
		return false
	if (FileAccess.open(SAVE_PATH, FileAccess.READ) != null) == readable:
		return true
	OS.execute("chmod", ["644", ProjectSettings.globalize_path(SAVE_PATH)])
	return false


## Delete only the backup files the suite itself wrote. The developer's
## pre-existing backups are hidden in the stash directory for the whole run
## and are never listed here (issue #521 review convention, PR #604 review).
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
## see, instead of deleting it. Also returns the stash left behind by a
## previously interrupted run before stashing again. Returns false when a
## backup could not be stashed, after rolling any partial moves back so no
## backup stays hidden: a backup left at the user:// root would be deleted
## by the suite's own cleanup, so the caller must refuse to run.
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
			# Roll the partial stash back: hidden backups would be invisible
			# to Restore Backup once the caller drops the journal (PR #599).
			_return_stashed_backups()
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


func _previous_colony_save() -> Dictionary:
	# The load gate measures tiles against the save's own anchor, so the
	# fixture must carry a full bottom grid to survive Load Game.
	var dims: Vector2i = main.grid_dims_for_dock_anchor("bottom")
	var tiles: Array = []
	for _i in dims.x * dims.y:
		tiles.append({"kind": "ground", "amount": 0, "resource": "", "build_kind": ""})
	return {
		"tick": PREVIOUS_TICK,
		"resources": {"wood": 42, "stone": 7, "food": 3},
		"harvested": {"wood": 0, "stone": 0, "food": 0},
		"priority_order": ["build", "haul", "gather"],
		"colony_stance": "balanced",
		"workers": [],
		"tiles": tiles,
		"builds": [],
		"next_build_id": 1,
		"events": [{"tick": 0, "text": "Colony worth deleting."}],
		"dock_anchor": "bottom",
		"save_version": 2,
	}


func _events_mention(needle: String) -> bool:
	var events: Array = main.state.get("events", [])
	for entry in events:
		if entry is Dictionary and String(entry.get("text", "")).find(needle) != -1:
			return true
	return false


## Compare-and-delete should never leave its "windowstead.save.deleting*"
## staging names behind.
func _staging_leftovers() -> Array[String]:
	var leftovers: Array[String] = []
	var dir := DirAccess.open("user://")
	if dir == null:
		return leftovers
	dir.list_dir_begin()
	var entry := dir.get_next()
	while entry != "":
		if entry.begins_with("windowstead.save.deleting"):
			leftovers.append(entry)
		entry = dir.get_next()
	dir.list_dir_end()
	return leftovers
