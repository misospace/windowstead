extends "res://tests/test_case.gd"
## Issue #522: pin the shared user:// teardown guard (capture_user_data() /
## restore_user_data() in tests/test_case.gd) that protects a developer's
## live save, settings, and backup history when suites run locally.
##
## The pattern proven in tests/test_startup_dock_side_backup.gd (PR #518
## review), lifted to the shared harness: capture BEFORE the first
## destructive call, restore at teardown; captured Strings (even "" for
## zero-byte files) come back byte-for-byte under their original names,
## files created after an absent capture are removed, and this suite leaves
## no residue on machines that already have a real save (CI's empty user
## dir stays empty). The first capture also journals the snapshot in the OS
## temp dir, and a later run recovers an interrupted run from it;
## journaling, one-shot recovery, and rejection of malformed journals are
## all pinned here.
##
## Every fixture file uses the "pin522-" backup-name marker so teardown can
## recognize and clean suite-created files even if a test exits early.

const FIXTURE_SAVE := "SAVE-DEVELOPER-COLONY"
const FIXTURE_SETTINGS := "SETTINGS-DEVELOPER"
const MARKER := "pin522-"
const FIXTURE_BACKUP_A := "user://%s%s-a" % [USER_BACKUP_PREFIX, MARKER]
const FIXTURE_BACKUP_B := "user://%s%s-b" % [USER_BACKUP_PREFIX, MARKER]
const FIXTURE_BACKUP_NEW := "user://%s%s-new" % [USER_BACKUP_PREFIX, MARKER]


func run_tests() -> void:
	var previous_user_data := capture_user_data()
	assert_true(FileAccess.file_exists(_pending_snapshot_path()),
			"first capture journals the snapshot for crash recovery")
	_trampled_data_restores_byte_for_byte()
	_ci_shape_absent_capture_removes_run_files()
	_zero_byte_captures_restore_verbatim()
	_non_backup_restore_leaves_backups_alone()
	_owned_restore_leaves_foreign_backups_alone()
	_missing_backups_are_recreated_without_touching_the_rest()
	_restore_never_writes_through_a_link()
	_restore_never_writes_into_a_directory()
	_stash_owned_journal_leaves_backups_alone()
	_interrupted_run_recovers_from_journal()
	_malformed_journal_is_discarded_unapplied()
	_unreadable_capture_refuses_reset()
	_discard_drops_the_journal_without_replaying()
	_absent_capture_removes_a_run_created_lock()
	_absent_capture_leaves_a_foreign_lock_alone()
	_captured_lock_is_restored()
	_lockless_journal_leaves_the_lock_alone()
	_old_journal_with_an_unknown_slot_is_ignored()
	restore_user_data(previous_user_data)
	assert_false(FileAccess.file_exists(_pending_snapshot_path()),
			"restore with the first capture clears the journal")
	_remove_all_pin_backups()


## Capture, overwrite save/settings, delete the captured backups, add a new
## backup, restore: every original name and content must return verbatim and
## the run-created backup must be gone.
func _trampled_data_restores_byte_for_byte() -> void:
	print("")
	print("--- trampled save, settings, undo slot, and backups restore byte-for-byte (issue #522) ---")
	write_user_text(USER_SAVE_PATH, FIXTURE_SAVE)
	write_user_text(USER_SETTINGS_PATH, FIXTURE_SETTINGS)
	write_user_text(USER_UNDO_PATH, "UNDO-SLOT")
	write_user_text(FIXTURE_BACKUP_A, "BACKUP-A")
	write_user_text(FIXTURE_BACKUP_B, "BACKUP-B")
	var captured := capture_user_data()
	write_user_text(USER_SAVE_PATH, "SAVE-TRAMPLED")
	write_user_text(USER_SETTINGS_PATH, "SETTINGS-TRAMPLED")
	write_user_text(USER_UNDO_PATH, "UNDO-TRAMPLED")
	_remove_user_path(FIXTURE_BACKUP_A)
	_remove_user_path(FIXTURE_BACKUP_B)
	write_user_text(FIXTURE_BACKUP_NEW, "BACKUP-NEW")
	if not assert_true(FileAccess.file_exists(USER_SAVE_PATH)
			and not FileAccess.file_exists(FIXTURE_BACKUP_A),
			"fixture: save overwritten and backups deleted"):
		return
	restore_user_data(captured)
	assert_true(FileAccess.file_exists(_pending_snapshot_path()),
			"restore of a nested (non-first) capture keeps the journal")
	assert_eq(_read_user_text(USER_SAVE_PATH), FIXTURE_SAVE,
			"captured save restored byte-for-byte")
	assert_eq(_read_user_text(USER_SETTINGS_PATH), FIXTURE_SETTINGS,
			"captured settings restored byte-for-byte")
	assert_eq(_read_user_text(USER_UNDO_PATH), "UNDO-SLOT",
			"captured undo slot restored byte-for-byte")
	assert_eq(_read_user_text(FIXTURE_BACKUP_A), "BACKUP-A",
			"captured backup A back under original name and content")
	assert_eq(_read_user_text(FIXTURE_BACKUP_B), "BACKUP-B",
			"captured backup B back under original name and content")
	assert_false(FileAccess.file_exists(FIXTURE_BACKUP_NEW),
			"backup created after capture removed by restore")


## CI shape: nothing at the save/settings paths at capture time. Files the
## run writes there afterwards must not survive teardown — an empty user dir
## stays empty.
func _ci_shape_absent_capture_removes_run_files() -> void:
	print("")
	print("--- absent capture deletes run-created save, settings, and undo slot (issue #522) ---")
	# Make absence deterministic on machines that hold a real save: removing
	# after the suite-start capture is safe — teardown puts it back, and the
	# crash journal from that capture recovers it even if this run is
	# interrupted midway.
	_remove_user_path(USER_SAVE_PATH)
	_remove_user_path(USER_SETTINGS_PATH)
	_remove_user_path(USER_UNDO_PATH)
	var captured := capture_user_data()
	assert_false(captured["save"], "no save at capture")
	assert_false(captured["settings"], "no settings at capture")
	assert_false(captured["undo"], "no undo slot at capture")
	write_user_text(USER_SAVE_PATH, "FIXTURE-SAVE")
	write_user_text(USER_SETTINGS_PATH, "FIXTURE-SETTINGS")
	write_user_text(USER_UNDO_PATH, "FIXTURE-UNDO")
	restore_user_data(captured)
	assert_false(FileAccess.file_exists(USER_SAVE_PATH),
			"save created after absent capture cleaned up")
	assert_false(FileAccess.file_exists(USER_SETTINGS_PATH),
			"settings created after absent capture cleaned up")
	assert_false(FileAccess.file_exists(USER_UNDO_PATH),
			"undo slot created after absent capture cleaned up")


## A pre-existing zero-byte save or backup must come back zero-byte, not be
## deleted because its captured content looked like "absent"; files created
## after the capture must still be cleaned up.
func _zero_byte_captures_restore_verbatim() -> void:
	print("")
	print("--- zero-byte captures restore; run-created files cleaned up (issue #522) ---")
	write_user_text(USER_SAVE_PATH, "")
	write_user_text(FIXTURE_BACKUP_A, "")
	if not assert_true(FileAccess.file_exists(USER_SAVE_PATH)
			and FileAccess.file_exists(FIXTURE_BACKUP_A),
			"fixture: zero-byte save and backup on disk"):
		return
	var captured := capture_user_data()
	# Trample exactly as a destructive suite does: overwrite save, add backup.
	write_user_text(USER_SAVE_PATH, "SAVE-TRAMPLED")
	write_user_text(FIXTURE_BACKUP_NEW, "BACKUP-NEW")
	restore_user_data(captured)
	assert_true(FileAccess.file_exists(USER_SAVE_PATH),
			"zero-byte save recreated, not left deleted")
	assert_true(FileAccess.file_exists(FIXTURE_BACKUP_A),
			"zero-byte backup recreated, not left deleted")
	assert_eq(_read_user_text(USER_SAVE_PATH), "",
			"restored save holds its zero bytes")
	assert_eq(_read_user_text(FIXTURE_BACKUP_A), "",
			"restored backup holds its zero bytes")
	assert_false(FileAccess.file_exists(FIXTURE_BACKUP_NEW),
			"backup created after capture cleaned up")


## A suite that stashes its backups for the run owns their byte-exact return:
## a non-backup restore must leave backups exactly as they are on disk — no
## rewrite of captured ones, no deletion of root ones — while still restoring
## the player files (issue #606, PR #607 review). The full restore still owns
## the backup lifecycle.
func _non_backup_restore_leaves_backups_alone() -> void:
	print("")
	print("--- non-backup restore leaves backups to their owner (issue #606) ---")
	write_user_text(USER_SAVE_PATH, FIXTURE_SAVE)
	write_user_text(FIXTURE_BACKUP_A, "BACKUP-A")
	var captured := capture_user_data()
	write_user_text(USER_SAVE_PATH, "SAVE-TRAMPLED")
	_remove_user_path(FIXTURE_BACKUP_A)
	write_user_text(FIXTURE_BACKUP_NEW, "BACKUP-NEW")
	if not assert_true(FileAccess.file_exists(USER_SAVE_PATH)
			and not FileAccess.file_exists(FIXTURE_BACKUP_A),
			"fixture: save overwritten and captured backup deleted"):
		return
	restore_non_backup_user_data(captured)
	assert_eq(_read_user_text(USER_SAVE_PATH), FIXTURE_SAVE,
			"captured save restored byte-for-byte")
	assert_false(FileAccess.file_exists(FIXTURE_BACKUP_A),
			"captured backup is not recreated from decoded text")
	assert_true(FileAccess.file_exists(FIXTURE_BACKUP_NEW),
			"a root backup the capture never held is not deleted")
	restore_user_data(captured)
	assert_false(FileAccess.file_exists(FIXTURE_BACKUP_NEW),
			"the full restore still cleans up the run-created backup")


## A suite that owns its backups restores only those: a root backup the
## capture never held is neither deleted nor rewritten, so a backup a
## developer imported after the capture survives the restore (PR #607
## review).
func _owned_restore_leaves_foreign_backups_alone() -> void:
	print("")
	print("--- owned restore leaves foreign backups alone (PR #607 review) ---")
	write_user_text(USER_SAVE_PATH, FIXTURE_SAVE)
	write_user_text(FIXTURE_BACKUP_A, "BACKUP-A")
	var captured := capture_user_data()
	write_user_text(USER_SAVE_PATH, "SAVE-TRAMPLED")
	_remove_user_path(FIXTURE_BACKUP_A)
	write_user_text(FIXTURE_BACKUP_NEW, "BACKUP-NEW")
	restore_owned_user_data(captured, [FIXTURE_BACKUP_A])
	assert_eq(_read_user_text(USER_SAVE_PATH), FIXTURE_SAVE,
			"the captured save is restored byte-for-byte")
	assert_eq(_read_user_text(FIXTURE_BACKUP_A), "BACKUP-A",
			"the owned backup comes back under its original name")
	assert_true(FileAccess.file_exists(FIXTURE_BACKUP_NEW),
			"a root backup the capture never held is not deleted")
	# The full restore still owns the backup lifecycle.
	restore_user_data(captured)
	assert_false(FileAccess.file_exists(FIXTURE_BACKUP_NEW),
			"the full restore still cleans up the run-created backup")
	# An occupied owned destination keeps the file it holds: the captured
	# content must not overwrite what a developer put there.
	write_user_text(FIXTURE_BACKUP_A, "DEVELOPER-COPY")
	restore_owned_user_data(captured, [FIXTURE_BACKUP_A])
	assert_eq(_read_user_text(FIXTURE_BACKUP_A), "DEVELOPER-COPY",
			"an occupied owned destination is not overwritten")


## The journal's backup inventory is applied as a rescue: a captured backup
## that is missing comes back, a backup that is there keeps its bytes, and a
## root backup the capture never held is never deleted (PR #607 review).
func _missing_backups_are_recreated_without_touching_the_rest() -> void:
	print("")
	print("--- missing captured backups are recreated, the rest untouched (PR #607 review) ---")
	write_user_text(FIXTURE_BACKUP_A, "BACKUP-A")
	write_user_text(FIXTURE_BACKUP_B, "BACKUP-B")
	var captured := capture_user_data()
	# The interrupted run deleted one captured backup, the developer changed
	# the bytes of the other, and imported a third backup.
	_remove_user_path(FIXTURE_BACKUP_A)
	write_user_text(FIXTURE_BACKUP_B, "DEVELOPER-BYTES")
	write_user_text(FIXTURE_BACKUP_NEW, "BACKUP-NEW")
	_apply_missing_backups(captured)
	assert_eq(_read_user_text(FIXTURE_BACKUP_A), "BACKUP-A",
			"a captured backup that is missing comes back")
	assert_eq(_read_user_text(FIXTURE_BACKUP_B), "DEVELOPER-BYTES",
			"a captured backup that is there keeps its bytes")
	assert_true(FileAccess.file_exists(FIXTURE_BACKUP_NEW),
			"a root backup the capture never held is not deleted")


## A dangling symlink at a captured backup path is invisible to
## FileAccess.file_exists(), so a restore that only checks existence writes
## the captured text into the link's target — a file outside user://. Every
## write path must leave the link alone instead (PR #607 review).
func _restore_never_writes_through_a_link() -> void:
	print("")
	print("--- a restore never writes through a link (PR #607 review) ---")
	if OS.get_name() == "Windows":
		print("--- link case skipped: this platform cannot create the fixture ---")
		return
	# The fixture directory is created exclusively: a fresh random leaf and a
	# non-recursive make_dir, which fails on a taken name, so the directory
	# provably belongs to this run, its child is a path nothing else can
	# occupy, and cleanup frees only what the run created (PR #607 review).
	var fixture_dir := _make_exclusive_temp_dir("windowstead-pin522-link")
	if not assert_true(not fixture_dir.is_empty(),
			"fixture: fresh link fixture directory created"):
		return
	var target_path := fixture_dir.path_join("absent-target.save")
	# The fixture name is fresh for this run and checked unoccupied before the
	# write: a fixed name could already hold a developer symlink, and writing
	# through it would land the fixture bytes in its target (PR #607 review).
	var link_backup := "user://%s%s-link-%d-%d" % [USER_BACKUP_PREFIX, MARKER,
			OS.get_process_id(), int(Time.get_unix_time_from_system())]
	if FileAccess.file_exists(link_backup) \
			or DirAccess.dir_exists_absolute(ProjectSettings.globalize_path(link_backup)) \
			or _is_link(link_backup):
		print("--- link case skipped: the fresh fixture path is unexpectedly occupied ---")
		_remove_fixture_dir(fixture_dir)
		return
	write_user_text(link_backup, "BACKUP-LINK")
	var captured := capture_user_data()
	_remove_user_path(link_backup)
	if not assert_true(_create_link(link_backup, target_path),
			"fixture: dangling symlink created at a captured backup path"):
		_remove_link(link_backup)
		_remove_fixture_dir(fixture_dir)
		return
	# The journal an interrupted run left behind: it holds the captured
	# backup, and the run left a dangling link at that name.
	var journal_backups: Dictionary = captured["backups"]
	journal_backups[link_backup] = "BACKUP-LINK"
	# The journal lives in the run's exclusive fixture directory: a fixed temp
	# name could already hold a file, which WRITE would truncate and the replay
	# then delete (PR #607 review).
	var probe_journal := fixture_dir.path_join(
			"windowstead-test-user-data-guard-link-probe.json")
	var journal_file := FileAccess.open(probe_journal, FileAccess.WRITE)
	if assert_true(journal_file != null, "probe journal file writable"):
		journal_file.store_string(JSON.stringify(captured))
		journal_file.close()
		_recover_pending_user_data(probe_journal)
		assert_false(FileAccess.file_exists(target_path),
				"the journal replay does not write through the link into its target")
		assert_true(_is_link(link_backup),
				"the journal replay leaves the link in place")
	_apply_missing_backups(captured)
	assert_false(FileAccess.file_exists(target_path),
			"the missing-backup rescue does not write through the link")
	_apply_owned_backups(captured, [link_backup])
	assert_false(FileAccess.file_exists(target_path),
			"the owned restore does not write through the link into its target")
	assert_true(_is_link(link_backup),
			"the link is left exactly where it was")
	assert_true(_restore_path_is_link_or_dir(link_backup),
			"the shared occupancy check rejects a link")
	_remove_link(link_backup)
	_remove_user_path(probe_journal)
	_remove_fixture_dir(fixture_dir)


## A directory at a captured path is not a file: a restore must leave it
## alone rather than write the captured bytes into it (PR #607 review). The
## fixture lives under a directory of its own, so an interrupted run leaves
## nothing the game or another suite can trip over.
func _restore_never_writes_into_a_directory() -> void:
	print("")
	print("--- a restore never writes into a directory (PR #607 review) ---")
	var fixture_dir := "user://%sfixtures-%d-%d" % [MARKER, OS.get_process_id(),
			int(Time.get_unix_time_from_system())]
	var occupied_path := "%s/occupied" % fixture_dir
	var root := DirAccess.open("user://")
	if not assert_true(root != null and root.make_dir(fixture_dir.get_file()) == OK,
			"fixture: suite fixture directory created"):
		return
	var inside := DirAccess.open(fixture_dir)
	if not assert_true(inside != null and inside.make_dir("occupied") == OK,
			"fixture: directory created at a captured path"):
		return
	var snapshot := {
		"save": false,
		"settings": false,
		"undo": false,
		"undo_stage": false,
		"backups": {occupied_path: "CAPTURED-BYTES"},
	}
	_apply_missing_backups(snapshot)
	assert_eq(_first_entry(occupied_path), "",
			"the missing-backup rescue writes no file inside the directory")
	_apply_owned_backups(snapshot, [occupied_path])
	assert_eq(_first_entry(occupied_path), "",
			"the owned restore writes no file inside the directory")
	assert_true(DirAccess.dir_exists_absolute(ProjectSettings.globalize_path(occupied_path)),
			"the directory survives the restore")
	assert_true(_restore_path_is_link_or_dir(occupied_path),
			"the shared occupancy check rejects a directory")
	# Free only the entry the probe created, then the directory itself; a
	# fixture directory that is not empty is left in place (PR #607 review).
	if inside != null:
		inside.remove("occupied")
	_remove_fixture_dir(fixture_dir)


## A stash-owned journal holds no backup inventory: the replay leaves every
## root backup exactly as it is on disk — no rewrite of captured ones, no
## deletion of root ones — while still recovering the player files
## (issue #606, PR #607 review).
func _stash_owned_journal_leaves_backups_alone() -> void:
	print("")
	print("--- stash-owned journal leaves backups alone (issue #606) ---")
	# The probe journal lives inside an exclusively created fixture directory:
	# a fixed temp name can already hold a file, or be shared by a concurrent
	# run, and open(WRITE) would truncate it — then the replay would delete
	# whatever occupied the path (PR #607 review).
	var fixture_dir := _make_exclusive_temp_dir("windowstead-stash-owned-probe")
	if not assert_true(not fixture_dir.is_empty(),
			"fixture: fresh stash-owned probe directory created"):
		return
	var probe_journal := fixture_dir.path_join(
			"windowstead-test-user-data-guard-stash-owned-probe.json")
	write_user_text(USER_SAVE_PATH, FIXTURE_SAVE)
	write_user_text(FIXTURE_BACKUP_A, "BACKUP-A")
	var journal_file := FileAccess.open(probe_journal, FileAccess.WRITE)
	if not assert_true(journal_file != null, "probe journal file writable"):
		_remove_fixture_dir(fixture_dir)
		return
	journal_file.store_string(JSON.stringify({
		"save": FIXTURE_SAVE,
		"settings": false,
		"undo": false,
		"undo_stage": false,
		"backups": {},
		"backups_stashed": true,
	}))
	journal_file.close()
	# What the crashed run left behind: an overwritten save, a deleted
	# backup, and a backup the crashed run created.
	write_user_text(USER_SAVE_PATH, "SAVE-TRAMPLED")
	_remove_user_path(FIXTURE_BACKUP_A)
	write_user_text(FIXTURE_BACKUP_NEW, "BACKUP-NEW")
	_recover_pending_user_data(probe_journal)
	assert_eq(_read_user_text(USER_SAVE_PATH), FIXTURE_SAVE,
			"the stash-owned replay restores the player files")
	assert_false(FileAccess.file_exists(FIXTURE_BACKUP_A),
			"a captured backup is not recreated from decoded text")
	assert_true(FileAccess.file_exists(FIXTURE_BACKUP_NEW),
			"a root backup the journal never held is not deleted")
	assert_false(FileAccess.file_exists(probe_journal),
			"the stash-owned journal is consumed")
	_remove_user_path(FIXTURE_BACKUP_NEW)
	# The replay consumed the journal, so the fixture directory is empty and
	# frees cleanly; a directory holding entries this run did not create stays.
	_remove_fixture_dir(fixture_dir)


## Crash shape: a suite died before its final restore, leaving its journal
## behind. Recovery puts trampled data back byte-for-byte, removes files the
## crashed run created, and consumes the journal exactly once. The journal is
## a probe file at its own path — this test never rewrites the live journal,
## so an interruption here still recovers the developer's real bytes. The
## journal's backup map is a real capture (a recovery must never delete real
## backups that postdate the fixture), with the fixture entries pinned in.
func _interrupted_run_recovers_from_journal() -> void:
	print("")
	print("--- interrupted run recovers from its journal, exactly once (issue #522) ---")
	var probe_journal := OS.get_temp_dir().path_join(
			"windowstead-test-user-data-guard-probe.json")
	if FileAccess.file_exists(probe_journal):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(probe_journal))
	# What the interrupted run's first capture saw.
	var journal := capture_user_data()
	journal["save"] = FIXTURE_SAVE
	journal["settings"] = FIXTURE_SETTINGS
	var journal_backups: Dictionary = journal["backups"]
	journal_backups[FIXTURE_BACKUP_A] = "BACKUP-A"
	# The journal file only exists from here; it is gone before the first
	# assertion can return early, so no branch can strand it.
	var journal_file := FileAccess.open(probe_journal, FileAccess.WRITE)
	if journal_file != null:
		journal_file.store_string(JSON.stringify(journal))
		journal_file.close()
	# Lay out the on-disk state the recovery is meant to undo.
	write_user_text(USER_SAVE_PATH, FIXTURE_SAVE)
	write_user_text(USER_SETTINGS_PATH, FIXTURE_SETTINGS)
	write_user_text(FIXTURE_BACKUP_A, "BACKUP-A")
	if assert_true(journal_file != null, "probe journal file writable"):
		# What the crashed run left behind: overwritten save, deleted settings,
		# deleted backup, and a run-created backup.
		write_user_text(USER_SAVE_PATH, "SAVE-TRAMPLED")
		_remove_user_path(USER_SETTINGS_PATH)
		_remove_user_path(FIXTURE_BACKUP_A)
		write_user_text(FIXTURE_BACKUP_NEW, "BACKUP-NEW")
		_recover_pending_user_data(probe_journal)
		assert_eq(_read_user_text(USER_SAVE_PATH), FIXTURE_SAVE,
				"journal puts the trampled save back byte-for-byte")
		assert_eq(_read_user_text(USER_SETTINGS_PATH), FIXTURE_SETTINGS,
				"journal puts a deleted settings file back")
		assert_eq(_read_user_text(FIXTURE_BACKUP_A), "BACKUP-A",
				"journal recreates a deleted backup under its original name")
		assert_false(FileAccess.file_exists(FIXTURE_BACKUP_NEW),
				"journal removes the backup the crashed run created")
	assert_false(FileAccess.file_exists(probe_journal),
			"recovery consumes the journal (applied exactly once)")


## The journal lives in a shared temp dir, so recovery must only apply
## values a capture could actually hold. A journal with a foreign value type
## is discarded unapplied: it deletes and clobbers nothing.
func _malformed_journal_is_discarded_unapplied() -> void:
	print("")
	print("--- malformed journal is discarded, data untouched (issue #522) ---")
	var probe_journal := OS.get_temp_dir().path_join(
			"windowstead-test-user-data-guard-malformed-probe.json")
	write_user_text(USER_SAVE_PATH, "SAVE-SHOULD-SURVIVE")
	var journal_file := FileAccess.open(probe_journal, FileAccess.WRITE)
	if not assert_true(journal_file != null, "malformed probe journal writable"):
		return
	journal_file.store_string(JSON.stringify(
			{"save": 123, "settings": false, "backups": {}}))
	journal_file.close()
	_recover_pending_user_data(probe_journal)
	assert_false(FileAccess.file_exists(probe_journal),
			"malformed journal is consumed, not looped across runs")
	assert_eq(_read_user_text(USER_SAVE_PATH), "SAVE-SHOULD-SURVIVE",
			"malformed journal rewrote and deleted nothing")
	# A value-valid journal whose backup keys escape the user:// backup
	# namespace is equally untrusted: keys are write targets.
	var evil_target := OS.get_temp_dir().path_join("windowstead-evil-target.txt")
	if FileAccess.file_exists(evil_target):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(evil_target))
	var evil_journal := FileAccess.open(probe_journal, FileAccess.WRITE)
	if not assert_true(evil_journal != null, "escaped-key probe journal writable"):
		return
	evil_journal.store_string(JSON.stringify({
		"save": false, "settings": false,
		"backups": {evil_target: "PWNED"},
	}))
	evil_journal.close()
	_recover_pending_user_data(probe_journal)
	assert_false(FileAccess.file_exists(evil_target),
			"escaped backup key wrote nothing")
	assert_eq(_read_user_text(USER_SAVE_PATH), "SAVE-SHOULD-SURVIVE",
			"escaped-key journal deleted nothing")
	assert_false(FileAccess.file_exists(probe_journal),
			"escaped-key journal is consumed")


## PR #599 review: a capture that records null (file exists but unreadable)
## can never be restored, so a suite that resets user:// refuses to run on
## it. Pin the tri-state the refusal keys on: false (absent), "" (zero-byte),
## and readable Strings are restorable; null is not — in any file slot or in
## the backup set.
func _unreadable_capture_refuses_reset() -> void:
	print("")
	print("--- a null capture is not restorable (PR #599 review) ---")
	var restorable := {
		"save": "SAVE", "settings": "", "undo": false, "undo_stage": "STAGE",
		"undo_identity": "IDENTITY", "undo_txn": false,
		"backups": {"user://windowstead-backup-x.save": "B"},
	}
	assert_true(capture_is_restorable(restorable),
		"absent, zero-byte, and readable captures are restorable")
	for slot in ["save", "settings", "undo", "undo_stage", "undo_identity", "undo_txn"]:
		var snapshot: Dictionary = restorable.duplicate(true)
		snapshot[slot] = null
		assert_false(capture_is_restorable(snapshot),
			"a null %s capture is not restorable" % slot)
	var unreadable_backup: Dictionary = restorable.duplicate(true)
	unreadable_backup["backups"] = {"user://windowstead-backup-x.save": null}
	assert_false(capture_is_restorable(unreadable_backup),
		"a null backup capture is not restorable")


## PR #599 review: a setup that aborts BEFORE any mutation drops the journal
## instead of leaving it for the next run to replay — replaying a pre-mutation
## snapshot over player progress made after the abort would clobber it.
func _discard_drops_the_journal_without_replaying() -> void:
	print("")
	print("--- discarding drops the journal for a pre-mutation abort (PR #599 review) ---")
	var journal_path := _pending_snapshot_path()
	if not assert_true(FileAccess.file_exists(journal_path),
			"fixture: this run's first capture journaled a snapshot"):
		return
	discard_pending_user_data()
	assert_false(FileAccess.file_exists(journal_path),
			"discard removes the journal without replaying it")


## The save lock is player data too (issue #608): a lock created after an
## absent capture is the run's own only when its owner pid names this
## process, and only then may the restore remove it (issue #618 review).
func _absent_capture_removes_a_run_created_lock() -> void:
	print("")
	print("--- an absent capture removes a run-created save lock (issue #608) ---")
	_remove_user_lock()
	var captured := capture_user_data()
	assert_false(captured["lock"], "no save lock at capture")
	# The run's own leftover: its owner pid is this process's.
	assert_true(write_foreign_save_lock(0.0, OS.get_process_id()),
		"fixture: a lock owned by this run is on disk")
	assert_true(_user_lock_exists(), "fixture: the lock is on disk")

	restore_user_data(captured)

	assert_false(_user_lock_exists(),
		"the lock created after an absent capture is cleaned up")


## A lock that appeared after an absent capture is not automatically the
## run's own: a lock owned by another process may belong to a live
## acquisition, and removing its owner file would let a second writer in
## while that acquisition is mid-write (issue #618 review).
func _absent_capture_leaves_a_foreign_lock_alone() -> void:
	print("")
	print("--- an absent capture leaves a foreign save lock alone (issue #618 review) ---")
	_remove_user_lock()
	var captured := capture_user_data()
	assert_false(captured["lock"], "no save lock at capture")
	# The default fixture pid is another process's, not this run's.
	assert_true(write_foreign_save_lock(), "fixture: a foreign lock is on disk")
	var owner_paths := user_lock_owner_paths()
	if not assert_true(owner_paths.size() == 1,
			"fixture: the lock holds one owner file"):
		return
	var owner_before := read_user_text(owner_paths[0])

	restore_user_data(captured)

	assert_true(_user_lock_exists(),
		"a lock owned by another process survives the restore")
	assert_eq(user_lock_owner_paths().size(), 1,
		"the foreign lock keeps its single owner file")
	if user_lock_owner_paths().size() == 1:
		assert_eq(read_user_text(user_lock_owner_paths()[0]), owner_before,
			"the foreign lock's owner metadata is untouched")
	_remove_user_lock()


## A lock that was on disk at capture time comes back with its owner
## metadata, so a suite that tramples it cannot leave the player's lock
## broken or rewritten.
func _captured_lock_is_restored() -> void:
	print("")
	print("--- a captured save lock is restored (issue #608) ---")
	_remove_user_lock()
	assert_true(write_foreign_save_lock(), "fixture: a lock is on disk")
	var owner_paths := user_lock_owner_paths()
	if not assert_true(owner_paths.size() == 1,
			"fixture: the lock holds one owner file"):
		return
	var owner_before := read_user_text(owner_paths[0])
	var captured := capture_user_data()
	_remove_user_lock()
	assert_false(_user_lock_exists(), "fixture: the lock is gone after the capture")

	restore_user_data(captured)

	assert_true(_user_lock_exists(), "the captured lock is back on disk")
	var restored_paths := user_lock_owner_paths()
	assert_eq(restored_paths.size(), 1,
		"the captured lock comes back with one owner file")
	if restored_paths.size() == 1:
		assert_eq(read_user_text(restored_paths[0]), owner_before,
			"the captured lock comes back with its owner metadata")
	_remove_user_lock()


## A journal written before the save lock existed carries no lock slot: the
## recovery leaves the lock on disk alone instead of deleting or recreating
## it (issue #608).
func _lockless_journal_leaves_the_lock_alone() -> void:
	print("")
	print("--- a journal without a lock slot leaves the lock alone (issue #608) ---")
	var probe_journal := OS.get_temp_dir().path_join(
			"windowstead-test-user-data-guard-lockless-probe.json")
	_remove_user_lock()
	assert_true(write_foreign_save_lock(), "fixture: a lock is on disk")
	var owner_paths := user_lock_owner_paths()
	if not assert_true(owner_paths.size() == 1,
			"fixture: the lock holds one owner file"):
		return
	var owner_before := read_user_text(owner_paths[0])
	# A capture without the lock slot, exactly as a journal written before
	# the lock existed looks.
	var journal := {
		"save": _capture_user_file_text(USER_SAVE_PATH),
		"settings": _capture_user_file_text(USER_SETTINGS_PATH),
		"undo": _capture_user_file_text(USER_UNDO_PATH),
		"undo_stage": _capture_user_file_text(USER_UNDO_STAGE_PATH),
		"backups": {},
	}
	var journal_file := FileAccess.open(probe_journal, FileAccess.WRITE)
	if not assert_true(journal_file != null, "probe journal file writable"):
		return
	journal_file.store_string(JSON.stringify(journal))
	journal_file.close()

	_recover_pending_user_data(probe_journal)

	assert_true(_user_lock_exists(),
		"the recovery leaves a lock it never captured alone")
	assert_eq(read_user_text(owner_paths[0]), owner_before,
		"the lock's owner metadata is untouched")
	assert_false(FileAccess.file_exists(probe_journal),
		"the probe journal is consumed")
	_remove_user_lock()


## A journal written by an older harness carries a slot the current one does
## not know. Unknown keys are ignored, not rejected: only the slots the
## harness owns are validated, so such a journal is still applied.
func _old_journal_with_an_unknown_slot_is_ignored() -> void:
	print("")
	print("--- a journal with an unknown slot is applied, not rejected (issue #608) ---")
	var probe_journal := OS.get_temp_dir().path_join(
			"windowstead-test-user-data-guard-unknown-slot-probe.json")
	_remove_user_lock()
	# The fixture lock is owned by this process, so the journal's absent
	# lock capture applies to it (issue #618 review).
	assert_true(write_foreign_save_lock(0.0, OS.get_process_id()),
		"fixture: a lock owned by this run is on disk")
	var owner_paths := user_lock_owner_paths()
	if not assert_true(owner_paths.size() == 1,
			"fixture: the lock holds one owner file"):
		return
	var journal := {
		"save": _capture_user_file_text(USER_SAVE_PATH),
		"settings": _capture_user_file_text(USER_SETTINGS_PATH),
		"undo": _capture_user_file_text(USER_UNDO_PATH),
		"undo_stage": _capture_user_file_text(USER_UNDO_STAGE_PATH),
		"lock": false,
		"guard": 123,
		"backups": {},
	}
	var journal_file := FileAccess.open(probe_journal, FileAccess.WRITE)
	if journal_file == null:
		return
	journal_file.store_string(JSON.stringify(journal))
	journal_file.close()

	_recover_pending_user_data(probe_journal)

	assert_false(FileAccess.file_exists(probe_journal),
		"a journal with an unknown slot is consumed, not rejected")
	assert_false(_user_lock_exists(),
		"the journal's absent lock capture still applies")
	_remove_user_lock()



func _read_user_text(path: String) -> String:
	if not FileAccess.file_exists(path):
		return "<absent>"
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return "<unreadable>"
	var text := file.get_as_text()
	file.close()
	return text


func _remove_user_path(path: String) -> void:
	if FileAccess.file_exists(path):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(path))


func _remove_all_pin_backups() -> void:
	for file_name in _user_backup_file_names():
		if file_name.contains(MARKER):
			DirAccess.remove_absolute(
					ProjectSettings.globalize_path("user://%s" % file_name))


## True when the path is a symbolic link: a dangling link resolves to
## nothing, so file_exists() misses it and the restore would write through
## it (PR #607 review).
func _is_link(path: String) -> bool:
	var dir := DirAccess.open(path.get_base_dir())
	return dir != null and dir.is_link(path.get_file())


## Remove a symbolic link itself: a dangling link is invisible to
## file_exists(), so the removal goes through the parent directory
## (PR #607 review).
func _remove_link(path: String) -> void:
	var dir := DirAccess.open(path.get_base_dir())
	if dir != null:
		dir.remove(path.get_file())


## Create a symbolic link at link_path pointing at target, an absolute path
## that does not exist, so the link dangles (PR #607 review).
func _create_link(link_path: String, target: String) -> bool:
	var output: Array = []
	var code := OS.execute("ln",
			["-s", target, ProjectSettings.globalize_path(link_path)], output)
	if code != 0:
		print("fixture note: could not link %s (%s)" % [link_path, str(output)])
		return false
	return _is_link(link_path)


## First entry name in a directory, "" when it holds nothing.
func _first_entry(path: String) -> String:
	var dir := DirAccess.open(path)
	if dir == null:
		return "<unreadable>"
	dir.list_dir_begin()
	var first := dir.get_next()
	dir.list_dir_end()
	return first


## Create a directory exclusively under the OS temp dir: a fresh random leaf
## and a non-recursive make_dir, which fails on a taken name, so the returned
## directory provably belongs to this run (PR #607 review). "" when no free
## name was found or the parent cannot take the directory.
func _make_exclusive_temp_dir(stem: String) -> String:
	var rng := RandomNumberGenerator.new()
	rng.randomize()
	for attempt in range(64):
		var candidate := OS.get_temp_dir().path_join("%s-%d-%08x" % [
				stem, OS.get_process_id(), rng.randi()])
		var err := DirAccess.make_dir_absolute(candidate)
		if err == OK:
			return candidate
		if err != ERR_ALREADY_EXISTS:
			print("fixture note: cannot create %s (%s)" % [candidate, error_string(err)])
			return ""
	return ""


## Free an exclusively created fixture directory. The probes create no
## entries inside it, so a plain remove frees it; a directory that is not
## empty holds entries the run did not create and stays in place rather
## than being emptied underneath them (PR #607 review).
func _remove_fixture_dir(path: String) -> void:
	if path.is_empty():
		return
	var dir := DirAccess.open(path.get_base_dir())
	if dir == null:
		return
	if dir.remove(path.get_file()) != OK:
		print("fixture note: %s is not empty or cannot be freed; leaving it in place" % path)
