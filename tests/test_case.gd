extends SceneTree
## Shared test harness for all tests/*.gd suites (issue #281).
##
## Each suite extends this script by path and overrides run_tests():
##
##   extends "res://tests/test_case.gd"
##
##   func run_tests() -> void:
##       assert_eq(1 + 1, 2, "math works")
##
## Conventions:
## - Suites stay individually runnable via
##   `godot --headless --path . --script res://tests/<file>.gd`.
## - Output contract (CI greps these): one `TEST <name>: <PASS|FAIL>` line per
##   assertion (FAIL lines carry an optional `— <detail>` suffix), then a
##   summary line; the process exits non-zero when anything failed.
## - Scripts from scripts/ have no class_name unless noted; access them with
##   `const X := preload("res://scripts/x.gd")`, never as bare globals.

var test_pass := 0
var test_fail := 0

## Suite name shown in the summary; defaults to the script's file name.
var suite_name := ""


func _initialize() -> void:
	# Any suite run — even one that never touches user:// — recovers a journal
	# an interrupted run left behind (see the teardown guard below). Suites
	# that isolate user:// into a per-run directory skip it: the replay runs
	# before that isolation and would apply to the live player data.
	if _initialize_recovers_pending_journal():
		_recover_pending_user_data()
	if suite_name.is_empty():
		suite_name = String(get_script().resource_path).get_file().get_basename()
	await run_tests()
	_finish()


## Override in each suite. May use await.
func run_tests() -> void:
	assert_true(false, "%s: run_tests() not implemented" % suite_name)


func _finish() -> void:
	print("")
	print("=== %s summary: %d passed, %d failed ===" % [suite_name, test_pass, test_fail])
	if test_pass == 0 and test_fail == 0:
		# Zero assertions means something upstream broke (a preload failed to
		# compile, run_tests aborted) — never report that as success.
		print("TEST %s: FAIL — no assertions ran" % suite_name)
		quit(1)
	elif test_fail > 0:
		print("FAILURES DETECTED — CI should fail")
		quit(1)
	else:
		print("%s: ok" % suite_name)
		quit(0)


# ── Assertion vocabulary ──────────────────────────────────────────────────────
# All assertions record the result, print the contract line, and return the
# boolean outcome so callers can branch (e.g. skip dependent checks).

func assert_true(condition: Variant, name: String, detail: String = "") -> bool:
	var ok := bool(condition)
	if ok:
		test_pass += 1
		print("TEST %s: PASS" % name)
	else:
		test_fail += 1
		if detail.is_empty():
			print("TEST %s: FAIL" % name)
		else:
			print("TEST %s: FAIL — %s" % [name, detail])
	return ok


func assert_false(condition: Variant, name: String, detail: String = "") -> bool:
	return assert_true(not bool(condition), name, detail)


func assert_eq(actual: Variant, expected: Variant, name: String) -> bool:
	return assert_true(actual == expected, name, "expected %s, got %s" % [str(expected), str(actual)])


func assert_ne(actual: Variant, unexpected: Variant, name: String) -> bool:
	return assert_true(actual != unexpected, name, "expected anything but %s" % str(unexpected))


func assert_null(value: Variant, name: String) -> bool:
	return assert_true(value == null, name, "expected null, got %s" % str(value))


func assert_not_null(value: Variant, name: String) -> bool:
	return assert_true(value != null, name, "expected non-null value")


## Works for any value exposing is_empty() (Dictionary, Array, String, ...).
func assert_empty(value: Variant, name: String) -> bool:
	return assert_true(value.is_empty(), name, "expected empty, got %s" % str(value))


func assert_not_empty(value: Variant, name: String) -> bool:
	return assert_true(not value.is_empty(), name, "expected non-empty value")


# ── user:// teardown guard (issue #522) ──────────────────────────────────────
# Any suite that clears or overwrites user:// data — via GameState.clear_game()
# (which deletes the live save file) or by removing save/settings paths
# directly — must call capture_user_data() before its first destructive call
# and restore_user_data() at teardown, so running the suite locally cannot
# destroy the developer's live colony or its backup history. Suites that do
# not touch user:// need nothing. An empty user dir (CI) captures nothing and
# restores nothing: CI behavior is unchanged.
#
# Crash recovery: GDScript has no finally block, so the in-memory snapshot
# alone cannot restore after a mid-suite error. The first capture of a process
# therefore also journals the snapshot to a temp file OUTSIDE user://, and the
# owner restore removes it. If a suite dies before its final restore, the next
# suite run — any suite, via _initialize() — recovers the journal, so an
# interrupted run still leaves the developer's data intact. Suites run
# sequentially (the test-all loop in .justfile); the journal is one shared
# file on purpose.

const USER_SAVE_PATH := "user://windowstead.save"
const USER_SETTINGS_PATH := "user://windowstead.settings"
## Mirrors GameState.BACKUP_PREFIX (scripts/game_state.gd).
const USER_BACKUP_PREFIX := "windowstead-backup-"
## Mirrors GameState.UNDO_SAVE_PATH (scripts/game_state.gd): the pre-restore
## snapshot slot, which clear_game() discards with the colony (issue #525).
const USER_UNDO_PATH := "user://windowstead-undo.save"
## Mirrors GameState.UNDO_STAGE_PATH (scripts/game_state.gd): the transient
## pre-restore staging slot (issue #595).
const USER_UNDO_STAGE_PATH := "user://windowstead-undo-stage.save"
## Mirrors GameState.UNDO_IDENTITY_PATH (scripts/game_state.gd): persistent
## identity guard metadata for the restore recovery slots.
const USER_UNDO_IDENTITY_PATH := "user://windowstead-undo-identity.json"
## Mirrors GameState.UNDO_TXN_PATH (scripts/game_state.gd): the undo
## copy-back transaction marker (issue #618 review).
const USER_UNDO_TXN_PATH := "user://windowstead-undo-txn.json"
## Mirrors GameState.SAVE_LOCK_PATH (scripts/game_state.gd): the cross-process
## save lock directory (issue #608).
const USER_LOCK_PATH := "user://windowstead.save.lock"
## Mirrors GameState.SAVE_LOCK_OWNER_PREFIX (scripts/game_state.gd): the
## lock's owner files are named after their own token (issue #608).
const USER_LOCK_OWNER_PREFIX := "owner-"

## Snapshot the player data this suite may trample: save, settings, the
## restore-undo slot, its staging slot, and every existing backup, keyed
## by "user://" path so
## teardown can put each file back under its original (timestamped) name. Call BEFORE any node exists that
## could write, i.e. as the first statement of run_tests(), keep the result,
## and pass it to restore_user_data() at teardown. A round-trip test may
## capture mid-run without clobbering its own teardown; only the first capture
## of the process owns (journals, and later clears) the crash-recovery file.
## Pass backups_stashed when the suite has moved the backups out of user://
## for the run: the journal then marks itself stash-owned, and crash replay
## leaves root backups alone — they may be developer data the stash returned
## (issue #606, PR #607 review).
func capture_user_data(backups_stashed := false) -> Dictionary:
	var is_first_capture := _guard_owner_capture.is_empty()
	var backups := {}
	for file_name in _user_backup_file_names():
		var backup_path := "user://%s" % file_name
		backups[backup_path] = _capture_user_file_text(backup_path)
	var snapshot := {
		"save": _capture_user_file_text(USER_SAVE_PATH),
		"settings": _capture_user_file_text(USER_SETTINGS_PATH),
		"undo": _capture_user_file_text(USER_UNDO_PATH),
		"undo_stage": _capture_user_file_text(USER_UNDO_STAGE_PATH),
		"undo_identity": _capture_user_file_text(USER_UNDO_IDENTITY_PATH),
		"undo_txn": _capture_user_file_text(USER_UNDO_TXN_PATH),
		"lock": _capture_user_lock_owner(),
		"backups": backups,
	}
	if backups_stashed:
		snapshot["backups_stashed"] = true
	if is_first_capture:
		_guard_owner_capture = snapshot
		_write_pending_snapshot(snapshot)
	return snapshot


## True when the path holds a symbolic link or a directory, so a restore must
## leave it alone: writing there follows the link into its target — a file
## outside user:// — or lands inside a directory the suite does not own.
## file_exists() follows links, so a dangling link reads as absent (PR #607).
func _restore_path_is_link_or_dir(path: String) -> bool:
	var dir := DirAccess.open(path.get_base_dir())
	if dir == null:
		return false
	return dir.is_link(path.get_file()) or dir.dir_exists(path.get_file())


## Restore the player data and only the backups the caller owns.
## owned_backups lists the backup paths the caller created ("user://..." or a
## bare file name): a captured backup among them is recreated when it is
## missing, and an occupied destination is left exactly as it is on disk — a
## backup a developer put at that name is never overwritten. Every other root
## backup is left alone as well: nothing is deleted here, because the full
## restore removes root backups the capture never held, which can delete a
## backup the developer owns. The caller's own byte-verified cleanup removes
## what the run created (PR #607 review).
func restore_owned_user_data(captured: Dictionary, owned_backups: Array) -> void:
	if captured.is_empty():
		return
	_apply_non_backup_user_data(captured)
	_apply_owned_backups(captured, owned_backups)
	if is_same(captured, _guard_owner_capture):
		_remove_pending_snapshot()


## The backup part of a constrained restore: the caller's own captured
## backups are recreated, and only when they are missing. An occupied
## destination keeps the file it holds (PR #607 review).
func _apply_owned_backups(snapshot: Dictionary, owned_backups: Array) -> void:
	var backups: Dictionary = snapshot.get("backups", {})
	for owned: Variant in owned_backups:
		if not (owned is String):
			continue
		var path := String(owned)
		if not path.begins_with("user://"):
			path = "user://%s" % path
		if not backups.has(path):
			continue
		var content: Variant = backups[path]
		if typeof(content) != TYPE_STRING:
			continue
		if FileAccess.file_exists(path) or _restore_path_is_link_or_dir(path):
			# Someone else holds that name now: the captured content must not
			# overwrite their file or be written through a link (PR #607).
			print("restore note: %s is occupied; leaving the file in place" % path)
			continue
		write_user_text(path, String(content))


## Leave the player data directory exactly as capture_user_data() found it:
## rewrite original files (names and contents), remove files the run
## created, and put the save lock (issue #608) back the way
## they were. Values follow the _capture_user_file_text tri-state
## contract:
## a captured String — even "" for a zero-byte file — is written back
## verbatim (WRITE truncates in place, so there is no window where a failed
## step could leave the real save gone); false (absent at capture) authorizes
## deleting whatever the run left at the path; null (exists but unreadable)
## is never rewritten or deleted (best effort: a mid-run reset may still
## have removed files). The save lock slot is the exception to the false
## arm: a lock is removed only when its owner pid names this process, so a
## lock another acquisition took mid-run survives (issue #618 review).
## Restoring with the process's first capture also clears the crash-recovery
## journal.
func restore_user_data(captured: Dictionary) -> void:
	if captured.is_empty():
		return
	_apply_user_data_snapshot(captured)
	if is_same(captured, _guard_owner_capture):
		_remove_pending_snapshot()


## Restore the six tri-state player files and the save lock,
## and leave backups exactly as they are on disk — no rewrite of captured
## ones, no deletion of root ones. Suites
## that stash backups for the run own their byte-exact return and must not let
## a lossy decoded-text rewrite meet it at the root (issue #606, PR #607
## review). The owner restore still clears the crash-recovery journal.
func restore_non_backup_user_data(captured: Dictionary) -> void:
	if captured.is_empty():
		return
	_apply_non_backup_user_data(captured)
	if is_same(captured, _guard_owner_capture):
		_remove_pending_snapshot()


## True when every captured slot could be put back by restore_user_data():
## a null slot (exists but unreadable) can never be written back, so a suite
## that resets user:// must refuse to run rather than delete such a file for
## good (PR #599 review). Checks the six file slots and every captured
## backup. The save lock (issue #608) is not part of this
## check: an unreadable lock is left in place by the restore, so nothing is
## lost and the run can continue.
func capture_is_restorable(captured: Dictionary) -> bool:
	for key in ["save", "settings", "undo", "undo_stage", "undo_identity", "undo_txn"]:
		if typeof(captured.get(key, null)) == TYPE_NIL:
			return false
	var backups: Dictionary = captured.get("backups", {})
	for value in backups.values():
		if typeof(value) == TYPE_NIL:
			return false
	return true


## Drop the crash-recovery journal without replaying it — for a setup that
## aborts BEFORE any mutation. The journaled snapshot describes the pre-run
## state, so replaying it after the player has made progress would overwrite
## that progress with stale data (PR #599 review). Only safe while the run
## knows it changed nothing.
func discard_pending_user_data() -> void:
	_remove_pending_snapshot()


## Re-apply one capture_user_data() snapshot (same tri-state contract).
func _apply_user_data_snapshot(snapshot: Dictionary) -> void:
	_apply_non_backup_user_data(snapshot)
	# A stash-owned journal holds no backup inventory: the suite moved the
	# backups out of user:// for the run, so a root backup may be developer
	# data the stash returned. Replay must not delete or rewrite it (PR #607
	# review); the suite's own setup/teardown own the backup inventory.
	var stash_owned: Variant = snapshot.get("backups_stashed", false)
	if typeof(stash_owned) == TYPE_BOOL and stash_owned:
		return
	var backups: Dictionary = snapshot["backups"]
	for file_name in _user_backup_file_names():
		var backup_path := "user://%s" % file_name
		if not backups.has(backup_path):
			DirAccess.remove_absolute(ProjectSettings.globalize_path(backup_path))
	for backup_path in backups:
		var content: Variant = backups[backup_path]
		if typeof(content) == TYPE_STRING:
			if _restore_path_is_link_or_dir(String(backup_path)):
				print("restore note: %s is a link or a directory; leaving it in place" % String(backup_path))
				continue
			write_user_text(String(backup_path), String(content))


## Rewrite the save, settings, undo slots and the save lock
## from the snapshot's tri-state values; backups are left to the caller
## that owns them.
func _apply_non_backup_user_data(snapshot: Dictionary) -> void:
	for key in ["save", "settings", "undo", "undo_stage", "undo_identity", "undo_txn"]:
		# A journal written before the undo slot existed has no "undo" key;
		# null means "leave the path alone" so recovery never deletes it.
		var capture: Variant = snapshot.get(key, null)
		var path := USER_SAVE_PATH
		if key == "settings":
			path = USER_SETTINGS_PATH
		elif key == "undo":
			path = USER_UNDO_PATH
		elif key == "undo_stage":
			path = USER_UNDO_STAGE_PATH
		elif key == "undo_identity":
			path = USER_UNDO_IDENTITY_PATH
		elif key == "undo_txn":
			path = USER_UNDO_TXN_PATH
		if typeof(capture) == TYPE_STRING:
			if _restore_path_is_link_or_dir(path):
				print("restore note: %s is a link or a directory; leaving it in place" % path)
				continue
			write_user_text(path, String(capture))
		elif capture != null and FileAccess.file_exists(path):
			DirAccess.remove_absolute(ProjectSettings.globalize_path(path))
	_apply_user_lock(snapshot)


## First capture of the process; an empty Dictionary until then. Identity,
## not content: only this capture's restore clears the journal, so a nested
## round-trip capture can never delete or clobber it.
var _guard_owner_capture: Dictionary


## Crash-recovery journal for the active capture, OUTSIDE user:// (the temp
## dir is not player data). The name embeds the user data dir's hash because
## Godot's temp dir ignores TMPDIR and /tmp is shared on multi-user machines.
## JSON round-trips the tri-state contract: false, "", and null each parse
## back to themselves.
func _pending_snapshot_path() -> String:
	var owner := OS.get_user_data_dir().md5_text()
	return OS.get_temp_dir().path_join("windowstead-test-user-data-pending-%s.json" % owner)


func _write_pending_snapshot(snapshot: Dictionary) -> void:
	var file := FileAccess.open(_pending_snapshot_path(), FileAccess.WRITE)
	if file == null:
		print("note: could not journal user:// snapshot for crash recovery")
		return
	file.store_string(JSON.stringify(snapshot))
	file.close()


func _remove_pending_snapshot() -> void:
	var path := _pending_snapshot_path()
	if FileAccess.file_exists(path):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(path))


## A journal only authorizes rewriting/deleting player data for as long as it
## plausibly belongs to an interrupted run. Recovery normally happens on the
## very next suite run, minutes later; a day-old journal is more likely to
## shadow files a human created in the meantime, so stale journals are
## discarded without being applied.
const JOURNAL_MAX_AGE_SECONDS := 24 * 60 * 60


## Values a capture can hold; anything else means the journal was not written
## by capture_user_data() (the temp dir is world-writable/shared) and is never
## applied. Note typeof, not ==: in GDScript 0 == false would slip an int
## past an equality gate into the delete arm.
func _is_journal_capture_value(value: Variant) -> bool:
	var value_type := typeof(value)
	return value_type == TYPE_STRING or value_type == TYPE_NIL \
			or (value_type == TYPE_BOOL and not value)


## Suite hook: false when the suite redirects user:// into a per-run isolated
## directory before any test action, so _initialize() must not run the startup
## journal replay. That replay happens before the isolation and applies the
## journal's save, settings, and undo slots to the LIVE player data: a journal
## recording an absent save deletes a save created after the capture, even
## when the suite then refuses to run. An isolating suite owns no live journal
## — its capture is keyed to its isolated directory — so recovering a stale
## journal against live data is a deliberate act, never a startup side effect
## (PR #607 review).
func _initialize_recovers_pending_journal() -> bool:
	return true


## Suite hook: true when a startup journal replay must keep the backups that
## are on disk. The shared replay removes every root backup the capture never
## held and rewrites captured ones from decoded text, so a suite that owns
## its backups byte-exactly overrides this: its replay recovers the player
## files, recreates a captured backup only when that backup is missing, and
## never deletes or rewrites a backup that is there (PR #607 review).
func _journal_replay_keeps_existing_backups() -> bool:
	return false


## Put back what a crashed suite run left trampled, from the journal its
## first capture wrote. Consumed exactly once: the journal is removed before
## the snapshot is applied, so a malformed journal cannot loop across runs.
## An empty path recovers this project's journal; tests pass their own probe
## path so pinning recovery never touches the live journal.
func _recover_pending_user_data(path := "") -> void:
	if path.is_empty():
		path = _pending_snapshot_path()
	if not FileAccess.file_exists(path):
		return
	var mod_time := FileAccess.get_modified_time(path)
	var age := Time.get_unix_time_from_system() - float(mod_time)
	if mod_time <= 0 or age > JOURNAL_MAX_AGE_SECONDS or age < 0:
		print("warning: pending user-data journal is stale; discarding it unapplied")
		DirAccess.remove_absolute(ProjectSettings.globalize_path(path))
		return
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		print("warning: could not read %s; leaving user:// data alone" % path)
		return
	var text := file.get_as_text()
	file.close()
	DirAccess.remove_absolute(ProjectSettings.globalize_path(path))
	var parsed: Variant = JSON.parse_string(text)
	if not (parsed is Dictionary):
		print("warning: pending user-data journal is malformed; ignoring it")
		return
	var journal: Dictionary = parsed
	if not journal.has("save") or not journal.has("settings") \
			or not (journal["backups"] is Dictionary) \
			or not _is_journal_capture_value(journal["save"]) \
			or not _is_journal_capture_value(journal["settings"]):
		print("warning: pending user-data journal is malformed; ignoring it")
		return
	# Older journals predate the restore-undo slot and its staging slot;
	# absence is valid and leaves those paths alone. A present value must
	# still pass the guard.
	if (journal.has("undo") and not _is_journal_capture_value(journal["undo"])) \
			or (journal.has("undo_stage")
					and not _is_journal_capture_value(journal["undo_stage"])) \
			or (journal.has("undo_identity")
					and not _is_journal_capture_value(journal["undo_identity"])):
		print("warning: pending user-data journal is malformed; ignoring it")
		return
	# The save lock slot (issue #608) follows the same rule: a journal
	# written before the lock existed leaves the lock alone, and a present
	# value must be a valid capture value. Unknown keys — a journal written
	# by an older harness — are ignored.
	if journal.has("lock") and not _is_journal_capture_value(journal["lock"]):
		print("warning: pending user-data journal is malformed; ignoring it")
		return
	var journal_backups: Dictionary = journal["backups"]
	for backup_path: Variant in journal_backups:
		# Journal keys authorize writing a file; only plain names under this
		# project's backup prefix qualify — never absolute paths, and never
		# anything that can escape user:// (FileAccess.open follows "..").
		if not (backup_path is String) \
				or not String(backup_path).begins_with("user://%s" % USER_BACKUP_PREFIX) \
				or String(backup_path).trim_prefix("user://").contains("/") \
				or not _is_journal_capture_value(journal_backups[backup_path]):
			print("warning: pending user-data journal is malformed; ignoring it")
			return
	print("recovered user:// data journaled by an interrupted suite run")
	if _journal_replay_keeps_existing_backups():
		# This suite owns its backups: recover the player files, and recreate a
		# captured backup only when it is missing. A backup that is on disk is
		# never deleted and never rewritten from decoded text, so a journal
		# written before the stash-ownership flag existed cannot destroy a
		# backup the developer imported after the capture (PR #607 review).
		_apply_non_backup_user_data(journal)
		_apply_missing_backups(journal)
	else:
		_apply_user_data_snapshot(journal)


## Recreate the captured backups that are missing now, and leave the ones
## that are there alone. The journal's backup inventory is applied this way
## so an interrupted run that deleted a backup still gets it back, while a
## backup the capture never held is never deleted (PR #607 review).
func _apply_missing_backups(snapshot: Dictionary) -> void:
	var backups: Dictionary = snapshot.get("backups", {})
	for backup_path: Variant in backups:
		if not (backup_path is String):
			continue
		var path := String(backup_path)
		var content: Variant = backups[backup_path]
		if typeof(content) != TYPE_STRING:
			continue
		if FileAccess.file_exists(path) or _restore_path_is_link_or_dir(path):
			# The name is taken: a dangling link reads as absent, so writing
			# would put the captured text into the link's target (PR #607).
			print("restore note: %s is occupied; leaving the file in place" % path)
			continue
		write_user_text(path, String(content))


## Names (not paths) of backup files currently in user://, listed directly via
## DirAccess so capture can run before any GameState node exists.
func _user_backup_file_names() -> Array[String]:
	var names: Array[String] = []
	var dir := DirAccess.open("user://")
	if dir == null:
		return names
	dir.list_dir_begin()
	var file_name := dir.get_next()
	while file_name != "":
		if not dir.current_is_dir() and file_name.begins_with(USER_BACKUP_PREFIX):
			names.append(file_name)
		file_name = dir.get_next()
	dir.list_dir_end()
	return names


## The tri-state the teardown needs: false when the file is absent (so the run
## may not leave a file there), the text — possibly "" for a zero-byte file —
## when readable, and null when a file exists but could not be read, so a
## failed read can never clobber or delete a real save.
func _capture_user_file_text(path: String) -> Variant:
	if not FileAccess.file_exists(path):
		return false
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return null
	var text := file.get_as_text()
	file.close()
	return text


## Read a user:// file as text, or "" when it is absent or unreadable.
## The lossy counterpart of _capture_user_file_text(): suites use it for
## assertions and fixtures that only need the "what's on disk" reading.
func read_user_text(path: String) -> String:
	if not FileAccess.file_exists(path):
		return ""
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return ""
	var text := file.get_as_text()
	file.close()
	return text


## The save lock's tri-state (issue #608): false when no lock exists (the
## run may remove one it left behind, proven by its owner pid — issue #618
## review), the owner metadata when it is readable, and null when the lock
## exists but its owner cannot be read — an unreadable or ambiguous lock is
## never deleted or overwritten.
func _capture_user_lock_owner() -> Variant:
	if _user_lock_path_is_link_or_file(USER_LOCK_PATH):
		# A symlink or a plain file at the lock path is not a lock this
		# harness owns: it is left exactly as it is.
		return null
	if not _user_lock_path_exists(USER_LOCK_PATH):
		return false
	var owner_paths := user_lock_owner_paths()
	if owner_paths.size() != 1:
		# No owner file, or more than one: the lock's owner is ambiguous,
		# so the lock is left alone.
		return null
	var text := read_user_text(owner_paths[0])
	if text.is_empty():
		return null
	return text


## The owner files inside the save lock directory (issue #608).
func user_lock_owner_paths() -> Array[String]:
	return _user_lock_owner_paths(USER_LOCK_PATH)


## The owner files inside a lock directory: the regular files named after a
## token. Symlinks are left out — the harness never follows one.
func _user_lock_owner_paths(lock_path: String) -> Array[String]:
	var paths: Array[String] = []
	var dir := DirAccess.open(lock_path)
	if dir == null:
		return paths
	dir.list_dir_begin()
	var entry := dir.get_next()
	while entry != "":
		if not dir.current_is_dir() and not dir.is_link(entry) \
				and entry.begins_with(USER_LOCK_OWNER_PREFIX):
			paths.append(lock_path.path_join(entry))
		entry = dir.get_next()
	dir.list_dir_end()
	return paths


## Whether the lock path is a symbolic link or a plain file instead of a
## directory: the harness never writes through a link and never removes a
## file it did not create (issue #608).
func _user_lock_path_is_link_or_file(lock_path: String) -> bool:
	var dir := DirAccess.open(lock_path.get_base_dir())
	if dir == null:
		return false
	if dir.is_link(lock_path.get_file()):
		return true
	return FileAccess.file_exists(lock_path)


## Whether the save lock directory is on disk right now (issue #608).
func _user_lock_exists() -> bool:
	return _user_lock_path_exists(USER_LOCK_PATH)


## Whether a lock directory is on disk right now (issue #608).
func _user_lock_path_exists(lock_path: String) -> bool:
	return DirAccess.dir_exists_absolute(ProjectSettings.globalize_path(lock_path))


## Put the save lock back the way the capture found it (issue #608). Removal
## is proven only by the owner pid: a lock owned by this process is the run's
## own leftover and may be removed, while a lock owned by any other pid may
## belong to a live acquisition — removing its owner file would let a second
## writer in while that acquisition is mid-write (issue #618 review). A
## captured owner is recreated under its own token name only while the path
## is free; an unreadable, ambiguous, or foreign-owned lock is always left
## exactly as it is.
func _apply_user_lock(snapshot: Dictionary) -> void:
	var capture: Variant = snapshot.get("lock", null)
	if typeof(capture) == TYPE_NIL:
		# No slot in the snapshot (a journal written before the lock existed)
		# or an unreadable lock: leave the path alone.
		return
	if not _user_lock_path_exists(USER_LOCK_PATH):
		# The path is free now: recreate a captured owner so the path is as
		# the capture found it; an absent capture leaves it absent.
		if capture is String:
			_restore_captured_user_lock(String(capture))
		return
	if typeof(capture) == TYPE_BOOL:
		# Absent at capture: the path appeared during the run. Only this
		# process may remove it — a concurrent game could hold the lock
		# mid-write (issue #618 review).
		if _user_lock_owner_pid() == OS.get_process_id():
			_remove_user_lock_path(USER_LOCK_PATH)
		else:
			print("restore note: a save lock owned by another process is on disk; leaving it in place")
		return
	if not (capture is String):
		return
	var captured_token := _lock_owner_token_of(String(capture))
	if captured_token.is_empty():
		print("restore note: the captured save lock has no readable owner token; leaving it in place")
		return
	if _user_lock_path_is_link_or_file(USER_LOCK_PATH):
		print("restore note: %s is a link or a file; leaving it in place" % USER_LOCK_PATH)
		return
	if _user_lock_owner_pid() == OS.get_process_id():
		# The run left its own lock behind: remove it, then put the captured
		# owner back.
		_remove_user_lock_path(USER_LOCK_PATH)
		_restore_captured_user_lock(String(capture))
		return
	if _user_lock_owner_token() == captured_token:
		# The captured owner is still in place: nothing to do.
		return
	print("restore note: a save lock owned by another process is on disk; leaving it in place")


## Recreate the lock directory with the captured owner file under its token
## name (issue #608). A capture without a readable token is left alone, and
## a link or plain file at the path is never written through (issue #618
## review).
func _restore_captured_user_lock(owner_text: String) -> void:
	if _user_lock_path_is_link_or_file(USER_LOCK_PATH):
		print("restore note: %s is a link or a file; leaving it in place" % USER_LOCK_PATH)
		return
	var token := _lock_owner_token_of(owner_text)
	if token.is_empty():
		print("restore note: the captured save lock has no readable owner token; leaving it in place")
		return
	DirAccess.make_dir_absolute(ProjectSettings.globalize_path(USER_LOCK_PATH))
	write_user_text("%s/%s%s" % [USER_LOCK_PATH, USER_LOCK_OWNER_PREFIX, token],
			owner_text)


## The pid in the lock's single readable owner file, 0 when there is no
## owner file, more than one, or none readable (issue #618 review).
func _user_lock_owner_pid() -> int:
	var owner_paths := user_lock_owner_paths()
	if owner_paths.size() != 1:
		return 0
	var text := read_user_text(owner_paths[0])
	if text.is_empty():
		return 0
	var json := JSON.new()
	if json.parse(text) != OK:
		return 0
	var parsed: Variant = json.get_data()
	if not (parsed is Dictionary):
		return 0
	return int(parsed.get("pid", 0))


## The token in the lock's single readable owner file, "" when there is no
## owner file, more than one, or none readable (issue #618 review).
func _user_lock_owner_token() -> String:
	var owner_paths := user_lock_owner_paths()
	if owner_paths.size() != 1:
		return ""
	return _lock_owner_token_of(read_user_text(owner_paths[0]))


## The token in captured owner metadata, "" when it cannot be read.
func _lock_owner_token_of(owner_text: String) -> String:
	var json := JSON.new()
	if json.parse(owner_text) != OK:
		return ""
	var parsed: Variant = json.get_data()
	if not (parsed is Dictionary):
		return ""
	return String(parsed.get("token", ""))


## Remove the save lock directory and the owner files in it (issue #608).
func _remove_user_lock() -> void:
	_remove_user_lock_path(USER_LOCK_PATH)


## Remove a lock directory and the owner files in it (issue #608). A path
## that is a symlink or a plain file is left alone: the harness never
## follows a link and never removes a file it did not create.
func _remove_user_lock_path(lock_path: String) -> void:
	if _user_lock_path_is_link_or_file(lock_path):
		print("restore note: %s is a link or a file; leaving it in place" % lock_path)
		return
	for owner_path in _user_lock_owner_paths(lock_path):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(owner_path))
	DirAccess.remove_absolute(ProjectSettings.globalize_path(lock_path))


## Simulate another process holding the save lock (issue #608): create the
## lock directory with owner metadata for a foreign process. `age_seconds`
## ages the owner's timestamp; `owner_pid` (default: a pid next to this
## process's) names the owner process. Lock freshness follows the liveness
## probe for that pid, so a suite that drives a lock-taking writer against
## this fixture must pin `_pid_alive_hook` (issue #618 review). Returns
## false when the lock could not be created.
func write_foreign_save_lock(age_seconds := 0.0, owner_pid := -1) -> bool:
	return write_save_lock_owner("foreign-%d" % Time.get_ticks_usec(),
			age_seconds, owner_pid)


## Write one owner file into the save lock directory, named after its own
## token (issue #608). `age_seconds` ages the owner's timestamp;
## `owner_pid` names the owner process (-1 defaults to a pid next to this
## process's). A suite that drives a lock-taking writer against the fixture
## must pin `_pid_alive_hook`, because freshness follows the probe for that
## pid, not the timestamp (issue #618 review). Returns false when the owner
## file could not be written.
func write_save_lock_owner(token: String, age_seconds := 0.0, owner_pid := -1) -> bool:
	if _user_lock_path_is_link_or_file(USER_LOCK_PATH):
		return false
	var made := DirAccess.make_dir_absolute(ProjectSettings.globalize_path(USER_LOCK_PATH))
	if made != OK and not _user_lock_exists():
		return false
	var pid := owner_pid if owner_pid >= 0 else OS.get_process_id() + 1
	var owner := {
		"pid": pid,
		"time": Time.get_unix_time_from_system() - age_seconds,
		"token": token,
	}
	write_user_text("%s/%s%s" % [USER_LOCK_PATH, USER_LOCK_OWNER_PREFIX, token],
			JSON.stringify(owner))
	return true


## Write a user:// file as text. Suites use it for fixtures; teardown
## restores go through it too.
func write_user_text(path: String, text: String) -> void:
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		print("teardown could not write %s" % path)
		return
	file.store_string(text)
	file.close()


## Runs a check callable and reports it through the shared assertion API.
## The callable may return a bool, a {ok, msg} Dictionary, or null (assert-based).
func check(name: String, fn: Callable) -> void:
	var ok := true
	var error_msg := ""
	var result: Variant = fn.call()
	if result is Dictionary:
		ok = result.get("ok", false)
		error_msg = result.get("msg", "no detail")
	elif result == false:
		ok = false
		error_msg = "returned false"
	assert_true(ok, name, error_msg)
