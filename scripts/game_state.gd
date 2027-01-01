extends Node

const LayoutMath := preload("res://scripts/layout_math.gd")
const Constants := preload("res://scripts/constants.gd")
const RotatingGoal := preload("res://scripts/rotating_goal.gd")
const ColonyStance := preload("res://scripts/colony_stance.gd")
const GoalReward := preload("res://scripts/goal_reward.gd")
const ColonySim := preload("res://scripts/colony_sim.gd")

const SAVE_KEY := "windowstead-save-v2"
const BACKUP_STORAGE_KEY := "windowstead-save-v2-backups"
const BACKUP_PREFIX := "windowstead-backup-"
const SAVE_PATH := "user://windowstead.save"
const SAVE_VERSION := 2
## Sentinel for a failed load that did not establish a save owner.
const UNBOUND_SAVE_IDENTITY := "__windowstead_unbound_save__"

# Cross-process save lock (issue #608). Desktop Godot exposes no
# compare-and-swap and no advisory file lock, so two instances sharing one
# user:// directory could each read the save and then overwrite the other's
# colony. The lock is a directory: creating one is the only exclusive
# operation available on every desktop platform. The owner metadata lives
# inside the lock directory, in a file named after the owner's own token, so
# a lock that exists always says who holds it.
const SAVE_LOCK_PATH := "user://windowstead.save.lock"
## Owner files are named after their token (owner-<token>). The token name
## is what makes breaking a stale lock safe without a second lock: a stale
## breaker deletes only the owner files it observed and never removes the
## lock directory, so it can never remove a lock a live owner installed in
## the meantime (issue #618 review).
const SAVE_LOCK_OWNER_PREFIX := "owner-"
## How long an owner of unknown liveness may stay unread before the next
## writer breaks its lock. A readable owner pid decides freshness by
## liveness, not by age; this window only covers owner files without a
## readable pid and ownerless lock directories (issue #618 review).
const SAVE_LOCK_STALE_SECONDS := 30.0
const SETTINGS_KEY := "windowstead-settings-v1"
const SETTINGS_PATH := "user://windowstead.settings"
const MAX_BACKUPS := 5

# Dedicated pre-restore snapshot slot (issue #525). Deliberately outside
# BACKUP_PREFIX / BACKUP_STORAGE_KEY: list_backups() must keep showing the
# real backups newest-first, and the snapshot taken before a restore must
# never evict the backup that same restore is about to read.
const UNDO_SAVE_KEY := "windowstead-save-v2-undo"
const UNDO_SAVE_PATH := "user://windowstead-undo.save"
# Restore identity sidecar (issue #618 review): names the live save a
# capture applies over, plus which slot holds that capture ("undo"/"stage").
# The capture field is the persisted transaction state that tells a fresh
# instance which capture an interrupted restore or undo selected, so slot
# preference alone can never apply an older capture over a newer one.
const UNDO_IDENTITY_KEY := "windowstead-save-v2-undo-identity"
const UNDO_IDENTITY_PATH := "user://windowstead-undo-identity.json"
# Undo copy-back transaction marker (issue #618 review): written before the
# sidecar drop and removed only after the capture copy and slot consumption
# land, so a process that dies between the drop and the copy leaves durable
# state naming the interrupted undo's expected live identity and capture
# slot. A fresh instance completes that undo instead of refusing it.
const UNDO_TXN_KEY := "windowstead-save-v2-undo-txn"
const UNDO_TXN_PATH := "user://windowstead-undo-txn.json"

# Desktop destinations whose previous bytes a Windows double-rename failure
# can strand in a dot-prefixed staging sibling when the process dies between
# the stage-aside rename and the move-in (issue #618 review). The in-memory
# _text_recovery_paths map cannot survive the crash, so a fresh instance
# adopts the sibling back onto an absent destination at startup instead.
const _RECOVERY_DESTINATION_PATHS: Array = [
	SAVE_PATH, UNDO_SAVE_PATH, UNDO_STAGE_PATH, UNDO_IDENTITY_PATH,
	UNDO_TXN_PATH, SETTINGS_PATH,
]

# Staging slot for the pre-restore snapshot (issue #595). restore_backup()
# writes the live save here FIRST and only promotes it into UNDO_SAVE_*
# after the restore write lands, so a failed replace can never bury the
# previous undo snapshot under a half-captured one. Also outside
# BACKUP_PREFIX / BACKUP_STORAGE_KEY. restore_backup() drops the capture
# it wrote itself only once promotion consumes it. A failed promotion
# keeps the capture — the only copy of the replaced save — and a failed
# restore keeps its capture too, because a replace double-failure can
# leave the live save only in the .old sibling. A kept capture a failed
# restore's staging write overwrote moves into an empty undo slot, so
# the failed restore never replaces the previous undo snapshot.
# has_restore_undo()/undo_restore_backup() fall back to a kept capture
# so Undo Restore still recovers that save.
const UNDO_STAGE_KEY := "windowstead-save-v2-undo-stage"
const UNDO_STAGE_PATH := "user://windowstead-undo-stage.save"

# Wrapper for a web live payload that exists but cannot be parsed (PR #599
# review): the raw text is kept in the undo slots as {key: raw} so every
# slot reader still sees a parseable capture, and the apply sites write the
# raw text back verbatim instead of losing a potentially recoverable save.
const UNDO_RAW_PAYLOAD_KEY := "__raw_unparseable_payload__"

# Prefix for path-routed localStorage slots. The empty path keeps using
# SAVE_KEY so existing web saves load unchanged; any non-empty path maps to a
# distinct slot so save_game/load_game honor `path` on web exactly as the
# desktop file branch does (issue #398).
const PATH_SAVE_PREFIX := "windowstead-save-v2-path:"

# Grid sizes are derived from LayoutMath's known anchor families; small legacy
# sizes are kept only for historical save compatibility.
const _LEGACY_GRID_SIZES: Array = [25, 36, 64, 100, 150]

var use_local_storage := false

# Save-lock state is script-level so every GameState instance in this
# process shares it: a second instance must join the lock the first one
# holds instead of deadlocking against it (issue #608).
static var _save_lock_depth := 0
static var _save_lock_token := ""
static var _save_lock_serial := 0

static var _text_write_serial := 0

# Function-pointer hook for the localStorage read path. Defaults to
# _local_storage_read (which goes through JavaScriptBridge on the web build).
# Tests inject a stub here so they can exercise the web load branch without
# a browser (see tests/test_local_storage_load_validation.gd).
var _local_storage_reader: Callable = Callable(self, "_local_storage_read")
var _local_storage_writer: Callable = Callable(self, "_local_storage_write")
var _local_storage_remover: Callable = Callable(self, "_local_storage_remove")

# Function-pointer hook for the save path. Defaults to _save_game_impl (the
# real write). Tests inject a stub here so they can force a failed write and
# count invocations without touching the filesystem (issue #379).
var _save_game_hook: Callable = Callable(self, "_save_game_impl")

# Function-pointer hook for the temp-file write inside _copy_file(). Defaults
# to _copy_write_impl. Tests inject a stub that writes partially or nothing
# to simulate a mid-write failure (disk full, process killed) between temp
# creation and the rename over the destination — the window issue #526 is
# about.
var _copy_write_hook: Callable = Callable(self, "_copy_write_impl")

# Function-pointer hook for every rename inside _copy_file(),
# _replace_file(), and _remove_verified_save(). Defaults to _rename_file (the
# real DirAccess.rename_absolute). Tests inject a stub to force a rename
# failure without unportable filesystem tricks — the only way to drive the
# Windows staging arms (move failure, failing restore) on a POSIX runner,
# since no CI job executes GDScript on Windows (issue #526 review, #534).
var _rename_hook: Callable = Callable(self, "_rename_file")

# Function-pointer hook for the timestamp source used to name backups.
# Defaults to the system clock (see _system_timestamp). Tests inject a stub
# to force same-second backup creation without relying on sleeps — this is
# the only way to deterministically exercise the equal-timestamp counter
# boundary that issue #411 cares about.
var _timestamp_source: Callable = Callable(self, "_system_timestamp")

# Function-pointer hook for the owner-process liveness probe behind the
# save lock's freshness check (issue #618 review). Defaults to the real
# probe (_pid_alive_default). Tests inject a stub so lock-freshness
# assertions do not depend on which pids happen to be running.
var _pid_alive_hook: Callable = Callable(self, "_pid_alive_default")

# Function-pointer hook for JavaScriptBridge.create_callback used by the
# web-only unload flush (issue #403). Defaults to
# _js_create_callback_default (real JavaScriptBridge on web; no-op off-
# web). Tests inject a stub so the registration branch can be exercised
# without a browser.
var _js_create_callback_hook: Callable = Callable(self, "_js_create_callback_default")

# Function-pointer hook that installs a created callback reference on
# window.onbeforeunload (issue #403). Defaults to
# _js_set_onbeforeunload_default (real JavaScriptBridge interface on web;
# no-op off-web). Tests inject a stub so the assignment branch can be
# exercised without a browser.
var _js_set_onbeforeunload_hook: Callable = Callable(self, "_js_set_onbeforeunload_default")

# Holds the JavaScriptObject reference returned by create_callback for the
# unload flush. Godot's JavaScriptBridge docs require the reference to be
# kept until the callback happens, or it won't be called at all, so this
# field is what keeps the registered handler alive for the session.
var _web_unload_callback_ref: Variant = null

# Function-pointer hook for OS.has_feature used by the web-only unload
# flush (issue #403). Defaults to _os_has_feature_default (forwards to
# the real OS.has_feature). Tests inject a stub so the registration
# branch can be exercised without a browser — there is no portable way
# to make the real OS.has_feature report a different platform from a
# headless run.
var _os_has_feature_hook: Callable = Callable(self, "_os_has_feature_default")

var _backup_counter := 0

# True between a successful restore_backup() and the moment its contents are
# either loaded successfully (clear_restore_pending from main.gd) or reverted
# (undo_restore_backup). While set, main.gd's load gates treat a rejection as
# "the restore failed" and revert the disk from the undo snapshot (issue #525).
var _restore_pending := false
var _restore_metadata_invalid := false
var _save_identity := ""
var _save_identity_bound := false
var _pending_load_identity := ""
var _pending_load_identity_valid := false
var _save_write_receipts: Array[Dictionary] = []
var _delete_staging_counter := 0

# Test seam for the final unlink in _remove_verified_save(); forces an unlink
# failure no portable filesystem trick can reproduce (PR #599 review).
var _delete_remove_hook: Callable = Callable(self, "_delete_remove_impl")

var _restore_metadata_remove_hook: Callable = Callable(self, "_remove_restore_identity_metadata_impl")

# Staging path left holding the verified save when an unlink failed with the
# live path vacated and no safe rollback; "" otherwise (PR #599 review).
var _delete_recovery_path := ""

# Previous text-write bytes stranded by a failed replace, keyed by destination.
var _text_recovery_paths := {}

# Previous bytes a preserving restore failed to land, keyed by destination,
# when the partial restore file could neither be removed nor moved aside.
# metadata_recovery_path() consults this so the leftover partial does not
# read as a landed restore and suppress the stranded sibling.
var _unrestored_restore_paths := {}

var _remove_file_hook: Callable = Callable(self, "_remove_file_impl")

func _ready() -> void:
	if _os_has_feature_hook.call("web"):
		use_local_storage = JavaScriptBridge.eval("typeof localStorage !== 'undefined'", true)

# Default JavaScriptBridge.create_callback impl: forwards to the real
# JavaScriptBridge on the web build, returns null off-web so the
# registration no-ops cleanly without raising on desktop / in headless
# tests (issue #403). Godot 4.7's create_callback takes a single Callable
# and returns a JavaScriptObject reference that must be retained.
func _js_create_callback_default(callback: Callable) -> Variant:
	if not _os_has_feature_hook.call("web"):
		return null
	return JavaScriptBridge.create_callback(callback)

# Default installer: assigns the created callback reference to
# window.onbeforeunload through the JavaScriptBridge window interface, the
# pattern documented for Godot 4.7 (issue #403). A single property
# assignment (not addEventListener) is what bounds the browser to at most
# one callback invocation per unload. Returns false off-web so the
# registration no-ops cleanly without raising on desktop / in headless
# tests.
func _js_set_onbeforeunload_default(callback_ref: Variant) -> bool:
	if not _os_has_feature_hook.call("web"):
		return false
	var window = JavaScriptBridge.get_interface("window")
	if window == null:
		return false
	window.onbeforeunload = callback_ref
	return true

# Default OS.has_feature impl: forwards to the real OS.has_feature.
# Tests inject a stub so the web branch can be exercised without a
# browser (issue #403).
func _os_has_feature_default(feature: String) -> bool:
	return OS.has_feature(feature)

# Try to register a window-level flush so closing the web tab forces
# the debounced save (issue #403). The persist callable is wrapped with
# JavaScriptBridge.create_callback (Godot 4.7: takes one Callable, returns
# a JavaScriptObject reference) and the reference is assigned to
# window.onbeforeunload through the window interface. The reference is
# retained on this node because the docs require it to stay alive until
# the callback fires. A single property assignment (not addEventListener)
# guarantees the browser fires the callback at most once per unload —
# meeting the "no save duplication or double-write regressions"
# acceptance criterion.
#
# The callable must follow the JavaScriptBridge callback contract: it is
# invoked with exactly one Array holding the converted JS arguments (the
# unload event), so callers bind a wrapper rather than persist() itself.
#
# Returns true when a handler is installed (created here or by an earlier
# call), false when running off-web (desktop, headless) or when
# localStorage is unavailable — so desktop behavior is unchanged
# (issue #403 acceptance).
func register_web_unload_flush(persist_callable: Callable) -> bool:
	# A second call would create a second JavaScript reference while the
	# single-property assignment keeps only the newest handler installed,
	# orphaning the old reference. Treat re-registration as a no-op on the
	# already-installed handler.
	if _web_unload_callback_ref != null:
		return true
	if not _os_has_feature_hook.call("web") or not use_local_storage:
		return false
	var callback_ref: Variant = _js_create_callback_hook.call(persist_callable)
	if callback_ref == null:
		return false
	if not _js_set_onbeforeunload_hook.call(callback_ref):
		return false
	# Keep the JS reference alive for the session; dropping it would let
	# the runtime revoke the callback (Godot docs: "the reference must be
	# kept until the callback happens, or it won't be called at all").
	_web_unload_callback_ref = callback_ref
	return true

# ── Shared persistence plumbing ───────────────────────────────────────────────
# The web build stores a JSON string inside localStorage (hence the double
# stringify/parse dance); the desktop build writes plain JSON files. These
# helpers are the only place either quirk lives.

# Completion value appended to the write eval statement: a fixed string
# literal evaluated after setItem. Needed because setItem returns undefined
# on success and JavaScriptBridge.eval converts both that value and a thrown
# quota/security error to null, so the bare call cannot signal success.
const WRITE_EVAL_SUCCESS_SENTINEL := "windowstead-write-ok"

# Builds the JavaScript statement used to write `payload` to `key` in
# localStorage. The key and payload are JSON-encoded so any quotes or
# backslashes they contain cannot break out of the resulting JavaScript
# string literal. The trailing sentinel literal gives the statement a
# deterministic completion value (see WRITE_EVAL_SUCCESS_SENTINEL).
# Exposed as a static helper so tests can assert on the exact eval'd string
# without invoking JavaScriptBridge.
static func build_local_storage_write_eval(key: String, payload: String) -> String:
	return "localStorage.setItem(%s, %s); %s" % [JSON.stringify(key), JSON.stringify(payload), JSON.stringify(WRITE_EVAL_SUCCESS_SENTINEL)]

# Builds the JavaScript statement used to read `key` from localStorage.
# See `build_local_storage_write_eval` for why the key is JSON-encoded.
static func build_local_storage_read_eval(key: String) -> String:
	return "localStorage.getItem(%s)" % JSON.stringify(key)

# Builds the JavaScript statement used to remove `key` from localStorage.
# See `build_local_storage_write_eval` for why the key is JSON-encoded.
static func build_local_storage_remove_eval(key: String) -> String:
	return "localStorage.removeItem(%s)" % JSON.stringify(key)

# Maps a caller-supplied save path to its localStorage key. An empty path
# maps to the default SAVE_KEY (backward compatible); any other path maps to
# a distinct, deterministic slot so the same in-process
# save_game(data, path) / load_game(path) round-trips on the web build
# instead of silently discarding `path` (issue #398).
static func local_storage_key_for_path(path: String) -> String:
	if path.is_empty():
		return SAVE_KEY
	return PATH_SAVE_PREFIX + path

## Reads one localStorage payload through the swappable reader hook. The
## production reader returns a Dictionary for a valid payload and the raw
## String for one that cannot be parsed; stubs vary. Either way a non-
## Dictionary read degrades to {} — the "no payload" reading every caller
## applies (#557) — instead of raising on a typed assignment.
func _read_storage_payload(key: String) -> Dictionary:
	var payload: Variant = _local_storage_reader.call(key)
	return payload if payload is Dictionary else {}

func _local_storage_write(key: String, payload: String) -> bool:
	var result = JavaScriptBridge.eval(build_local_storage_write_eval(key, payload), true)
	return local_storage_write_succeeded(result)

# Decodes the completion value of the statement produced by
# build_local_storage_write_eval: only the exact sentinel string means the
# write succeeded. Throws (quota / security errors) and any other value are
# failures; `undefined` also arrives as null from JavaScriptBridge.eval.
static func local_storage_write_succeeded(result: Variant) -> bool:
	return typeof(result) == TYPE_STRING and result == WRITE_EVAL_SUCCESS_SENTINEL

## A payload that cannot be parsed to a Dictionary comes back as its raw
## String — the "exists but unreadable" reading has_live_save() needs — while
## an absent slot stays {} so every _read_storage_payload() caller degrades it
## to the same "no payload" reading as before (#557, PR #599 review).
func _local_storage_read(key: String) -> Variant:
	var raw = JavaScriptBridge.eval(build_local_storage_read_eval(key), true)
	if raw == null or String(raw).is_empty() or String(raw) == "null":
		return {}
	var text := String(raw)
	var parsed = JSON.parse_string(text)
	if typeof(parsed) == TYPE_STRING:
		parsed = JSON.parse_string(parsed)
	return parsed if parsed is Dictionary else text

func _local_storage_remove(key: String) -> void:
	JavaScriptBridge.eval(build_local_storage_remove_eval(key), true)

func _write_text_file(path: String, payload: String) -> bool:
	if path.is_empty():
		return false
	var tmp_path := _text_tmp_path(path)
	var written := bool(_copy_write_hook.call(tmp_path, payload))
	var verified := false
	if written and FileAccess.file_exists(tmp_path):
		var verify := FileAccess.open(tmp_path, FileAccess.READ)
		if verify:
			verified = verify.get_as_text() == payload
			verify.close()
	if not verified:
		_remove_if_exists(tmp_path)
		return false
	if _replace_text_file(tmp_path, path):
		_unrestored_restore_paths.erase(_text_recovery_key(path))
		return true
	_remove_if_exists(tmp_path)
	return false

## Writes `payload` over `path` and keeps the previous file when the write
## fails but vacated it: on Windows a double rename failure in
## _replace_text_file() strands the previous bytes at a dot-prefixed sibling
## no reader consults again, so internal recovery metadata would silently
## lose its prior state (issue #618 review). The restore write goes straight
## to the vacated path through the same _copy_write_hook seam the temp write
## uses — nothing at the vacated path needs protecting, and the stranded
## sibling still holds a tracked copy — and the return value reports only
## the new payload's landing. A restore write that stops short of the full
## payload leaves an empty or partial file at the vacated path; that is not
## a landed restore, so the partial is dropped — verified, with a rename
## aside and unrestored tracking as fallbacks — and the previous bytes stay
## queryable at the stranded sibling via metadata_recovery_path() instead of
## the partial suppressing the notice (issue #621). User-visible files (save,
## settings) keep the vacate-and-surface behavior instead: main.gd names
## their stranded path in the failure notice (issue #534 review).
func _write_text_file_preserving_previous(path: String, payload: String) -> bool:
	var previous_existed := FileAccess.file_exists(path)
	var previous_text := ""
	if previous_existed:
		var previous_file := FileAccess.open(path, FileAccess.READ)
		if previous_file:
			previous_text = previous_file.get_as_text()
			previous_file.close()
	var written := _write_text_file(path, payload)
	if written:
		return true
	if previous_existed and not FileAccess.file_exists(path) \
			and not previous_text.is_empty():
		_copy_write_hook.call(path, previous_text)
		var restored := false
		if FileAccess.file_exists(path):
			var verify := FileAccess.open(path, FileAccess.READ)
			if verify:
				restored = verify.get_as_text() == previous_text
				verify.close()
		if not restored:
			_drop_unverified_restore(path, previous_text)
	return false

## Drops a restore write that did not land the full previous bytes. A
## successful removal vacates the path so metadata_recovery_path() names the
## stranded sibling; if removal fails, the partial is moved aside instead.
## When neither succeeds, record the previous bytes so
## metadata_recovery_path() still names the sibling despite the leftover.
func _drop_unverified_restore(path: String, previous_text: String) -> void:
	if bool(_remove_file_hook.call(path)) and not FileAccess.file_exists(path):
		_unrestored_restore_paths.erase(_text_recovery_key(path))
		return
	_delete_staging_counter += 1
	var aside := "%s.partial-%d-%d" % [_copy_tmp_path(path), OS.get_process_id(), _delete_staging_counter]
	if _rename_hook.call(path, aside) == OK and not FileAccess.file_exists(path):
		_unrestored_restore_paths.erase(_text_recovery_key(path))
		return
	_unrestored_restore_paths[_text_recovery_key(path)] = previous_text

## Returns a process-private temp sibling for a text write.
func _text_tmp_path(dst_path: String) -> String:
	_text_write_serial += 1
	return "%s-%d-%d" % [_copy_tmp_path(dst_path) + ".write",
			OS.get_process_id(), _text_write_serial]

## Returns the parsed JSON from a file, or null when missing/empty/unreadable.
func _read_json_file(path: String) -> Variant:
	if not FileAccess.file_exists(path):
		return null
	var file := FileAccess.open(path, FileAccess.READ)
	if not file:
		return null
	var text := file.get_as_text()
	if text.strip_edges().is_empty():
		return null
	return JSON.parse_string(text)

# ── Cross-process save lock (issue #608) ─────────────────────────────────────
# Every writer of SAVE_PATH takes this lock first, so two instances sharing
# a user:// directory cannot each read the save and then overwrite the
# other's colony. Three rules make the lock safe:
#
# - The owner metadata (pid, time, token) lives inside the lock directory,
#   in a file named after the owner's own token: owner-<token>. A lock's
#   owner is fresh exactly while its pid names a live process: elapsed
#   time never reclaims a live in-flight writer, however long its I/O is
#   blocked (issue #618 review). An owner without a readable pid ages out
#   by mtime, and a lock whose age cannot be established is kept rather
#   than broken.
# - The token name is what makes breaking a stale lock safe without a
#   second lock. A stale breaker never removes the lock directory: it
#   removes only the owner files it observed, publishes its own owner file
#   into the directory, and gives the lock up when any other owner file is
#   present. A replacement directory a new owner won in the meantime is
#   therefore never destroyed, and two breakers racing on one abandoned
#   lock resolve to exactly one holder (issue #618 review).
# - Only the mkdir is exclusive, so at most one process wins a directory,
#   and a publisher that cannot confirm its owner file is the only one
#   gives the lock up instead of writing through it.

## Acquires the save lock. Returns false when another process holds it, in
## which case the caller must leave every save file untouched. Reentrant: a
## nested acquisition inside this process joins the lock the outer call
## holds instead of deadlocking against it.
func acquire_save_lock() -> bool:
	if use_local_storage:
		# The web build keeps the save in a synchronous, single-threaded
		# localStorage: two writes cannot interleave, so there is nothing
		# to lock (issue #608).
		return true
	if _save_lock_depth > 0:
		_save_lock_depth += 1
		return true
	var token := _new_save_lock_token()
	if not _take_save_lock(token):
		return false
	_save_lock_depth = 1
	_save_lock_token = token
	return true

## Releases the save lock. The outermost release removes this acquisition's
## owner file and the lock directory, and the directory goes only while it
## is empty: a lock another owner holds keeps its own owner file and stays.
func release_save_lock() -> void:
	if use_local_storage:
		return
	if _save_lock_depth <= 0:
		return
	_save_lock_depth -= 1
	if _save_lock_depth > 0:
		return
	var token := _save_lock_token
	_save_lock_token = ""
	_remove_save_lock(token)

## Takes the lock for a write and confirms the lock still carries our
## token: a lock another process took over in the meantime (a race on the
## lock path itself) must not be written through. Only a readable owner
## counts as ours — a lock whose owner file is missing or cannot be read is
## not ours, so the write is refused rather than written through a lock
## somebody else may hold.
func _acquire_save_lock_for_write() -> bool:
	if not acquire_save_lock():
		return false
	if use_local_storage:
		return true
	if _save_lock_is_ours():
		return true
	release_save_lock()
	return false

## Whether the lock on disk still carries this acquisition's token.
func _save_lock_is_ours() -> bool:
	if _save_lock_token.is_empty():
		return false
	return _lock_owner_token(ProjectSettings.globalize_path(SAVE_LOCK_PATH),
			_save_lock_token) == _save_lock_token

## The token in a lock directory's owner file for this acquisition, or ""
## when that file is missing or cannot be read.
func _lock_owner_token(lock_dir: String, token: String) -> String:
	return String(_read_lock_owner_payload(
			lock_dir.path_join(SAVE_LOCK_OWNER_PREFIX + token)).get("token", ""))

## Publishes the lock. The directory is won by the mkdir; the owner file
## named after this acquisition's token says who holds it. Returns false
## when another process holds the lock.
func _take_save_lock(token: String) -> bool:
	var lock_path := ProjectSettings.globalize_path(SAVE_LOCK_PATH)
	for _attempt in 3:
		if DirAccess.make_dir_absolute(lock_path) == OK:
			if _publish_save_lock_owner(lock_path, token):
				return true
			# The owner could not be published or confirmed: the directory
			# is this acquisition's alone, so drop it while it is empty and
			# give the lock up instead of writing through it.
			DirAccess.remove_absolute(lock_path)
			return false
		if not DirAccess.dir_exists_absolute(lock_path):
			# The lock vanished between the mkdir and this check: try again.
			continue
		var inspection := _inspect_save_lock_owners(lock_path)
		if not bool(inspection.get("stale", false)):
			# Another process holds the lock.
			return false
		# An abandoned lock: claim the directory it already holds.
		return _claim_stale_save_lock(lock_path, token, inspection)
	return false

## Claims an abandoned lock directory: removes the owner files the
## inspection observed, publishes this acquisition's owner file into the
## same directory, and keeps the lock only when that file is its only
## owner. The directory is never removed here, so a stale break can never
## destroy a replacement directory a new owner won in the meantime (issue
## #618 review).
func _claim_stale_save_lock(lock_path: String, token: String,
		inspection: Dictionary) -> bool:
	for owner_path: Variant in inspection.get("owner_paths", []):
		DirAccess.remove_absolute(String(owner_path))
	return _publish_save_lock_owner(lock_path, token)

## Publishes this acquisition's owner file and confirms it is the lock's
## only owner: the token reads back, and no other owner file is present. A
## publisher that finds another owner file removes its own and gives the
## lock up, so two racers on one directory resolve to exactly one holder
## and neither writes through it (issue #618 review).
func _publish_save_lock_owner(lock_path: String, token: String) -> bool:
	if _write_save_lock_owner(lock_path, token) \
			and _lock_owner_token(lock_path, token) == token \
			and not _other_lock_owner_file_exists(lock_path, token):
		return true
	_remove_save_lock_owner_file(lock_path, token)
	return false

## Whether a lock directory holds an owner file other than this
## acquisition's.
func _other_lock_owner_file_exists(lock_path: String, token: String) -> bool:
	var own_name := SAVE_LOCK_OWNER_PREFIX + token
	var dir := DirAccess.open(lock_path)
	if dir == null:
		return false
	dir.list_dir_begin()
	var entry := dir.get_next()
	while entry != "":
		if entry != "." and entry != ".." \
				and entry.begins_with(SAVE_LOCK_OWNER_PREFIX) \
				and entry != own_name:
			dir.list_dir_end()
			return true
		entry = dir.get_next()
	dir.list_dir_end()
	return false

## Inspects a lock directory's owner files. The result says whether the
## lock is stale ("stale"), whether a live owner holds it ("fresh"), and
## which owner files the inspection observed ("owner_paths") — the only
## files a stale break may remove.
func _inspect_save_lock_owners(lock_dir: String) -> Dictionary:
	var owner_paths: Array[String] = []
	var fresh_count := 0
	var stale_count := 0
	var dir := DirAccess.open(lock_dir)
	if dir != null:
		dir.list_dir_begin()
		var entry := dir.get_next()
		while entry != "":
			if entry != "." and entry != ".." \
					and entry.begins_with(SAVE_LOCK_OWNER_PREFIX):
				var owner_path := lock_dir.path_join(entry)
				owner_paths.append(owner_path)
				if _lock_owner_is_fresh(owner_path):
					fresh_count += 1
				else:
					stale_count += 1
			entry = dir.get_next()
		dir.list_dir_end()
	if owner_paths.is_empty():
		# A lock with no owner file ages out by the directory's own mtime.
		if _lock_owner_is_fresh(lock_dir):
			fresh_count += 1
		else:
			stale_count += 1
	return {
		"owner_paths": owner_paths,
		"fresh": fresh_count > 0,
		"stale": stale_count > 0 and fresh_count == 0,
	}

## Whether an owner file (or an ownerless lock directory) is fresh. A
## readable owner with a pid is fresh exactly while that process is alive:
## elapsed time never reclaims a live in-flight writer, however long its
## I/O is blocked (issue #618 review). An owner without a readable pid
## ages out by its mtime, an ownerless lock ages out by the directory's own
## mtime, and an age that cannot be established counts as fresh: a lock of
## unknown age is kept, not broken.
func _lock_owner_is_fresh(path: String) -> bool:
	var payload := _read_lock_owner_payload(path)
	var pid := int(payload.get("pid", 0))
	if pid > 0:
		if pid == OS.get_process_id() and _save_lock_depth == 0:
			# A live process cannot share this pid, so an owner file bearing
			# it while this process holds no lock is a crashed acquisition's
			# leftover or a reused pid of a dead process: reclaimable, and
			# reclaiming it cannot admit a second live writer (issue #618
			# review).
			return false
		return bool(_pid_alive_hook.call(pid))
	var stamp := float(payload.get("time", 0.0))
	if stamp <= 0.0:
		stamp = float(FileAccess.get_modified_time(path))
	if stamp <= 0.0:
		return true
	return Time.get_unix_time_from_system() - stamp < SAVE_LOCK_STALE_SECONDS

## Whether the owner process is alive. A probe that cannot run reports
## alive: an elapsed-time reclaim of a possibly live writer is the failure
## this lock must never make, so unknown liveness keeps the lock instead of
## breaking it (issue #618 review).
func _pid_alive_default(pid: int) -> bool:
	var output: Array = []
	var exit_code := -1
	if OS.get_name() == "Windows":
		# tasklist exits 0 for both outcomes: the CSV row carries the pid
		# for a live process, the (possibly localized) "No tasks" note for a
		# dead one — on either stream, so both are captured. Any other exit
		# code means the probe did not run.
		exit_code = OS.execute("tasklist", \
				["/FI", "PID eq %d" % pid, "/NH", "/FO", "CSV"], output, true)
		if exit_code != 0 or output.is_empty():
			return true
		var text := ""
		for line: Variant in output:
			text += String(line) + "\n"
		if text.contains("No tasks"):
			return false
		return text.contains("\"%d\"" % pid)
	# POSIX: kill -0 cannot distinguish ESRCH (no such process) from EPERM
	# (a live process owned by another user), so it would reclaim a lock
	# held by a live writer in a shared directory. `ps -p` exits 0 when the
	# pid exists for any user and 1 when it does not. A negative exit code
	# means the probe did not run: report alive.
	exit_code = OS.execute("ps", ["-p", str(pid)], output)
	return exit_code < 0 or exit_code == 0

## Parses JSON text into a Dictionary, or {} when it does not parse into
## one. JSON.parse_string() would log a parse error for every owner file
## that cannot be read.
func _parse_json_object(text: String) -> Dictionary:
	var json := JSON.new()
	if json.parse(text) != OK:
		return {}
	var data: Variant = json.get_data()
	return data if data is Dictionary else {}

## The owner metadata in a lock owner file, or {} when the file is missing
## or cannot be read.
func _read_lock_owner_payload(path: String) -> Dictionary:
	if not FileAccess.file_exists(path):
		return {}
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return {}
	var text := file.get_as_text()
	file.close()
	return _parse_json_object(text)

## Writes the owner metadata (pid, time, token) into a lock directory, in
## the file named after this acquisition's token.
func _write_save_lock_owner(lock_dir: String, token: String) -> bool:
	var payload := {
		"pid": OS.get_process_id(),
		"time": Time.get_unix_time_from_system(),
		"token": token,
	}
	var file := FileAccess.open(
			lock_dir.path_join(SAVE_LOCK_OWNER_PREFIX + token), FileAccess.WRITE)
	if file == null:
		return false
	file.store_string(JSON.stringify(payload))
	file.flush()
	var err := file.get_error()
	file.close()
	return err == OK

## Removes this acquisition's owner file and the lock directory. The
## directory goes only while it is empty, so a lock another owner holds
## keeps its own owner file and stays.
func _remove_save_lock(token: String) -> void:
	if token.is_empty():
		return
	var lock_path := ProjectSettings.globalize_path(SAVE_LOCK_PATH)
	if not DirAccess.dir_exists_absolute(lock_path):
		return
	_remove_save_lock_owner_file(lock_path, token)
	DirAccess.remove_absolute(lock_path)

## Removes one acquisition's owner file from a lock directory.
func _remove_save_lock_owner_file(lock_dir: String, token: String) -> void:
	if token.is_empty():
		return
	var owner_path := lock_dir.path_join(SAVE_LOCK_OWNER_PREFIX + token)
	if FileAccess.file_exists(owner_path):
		DirAccess.remove_absolute(owner_path)

## A token that identifies this acquisition: the process, the clock, and a
## per-process counter.
func _new_save_lock_token() -> String:
	_save_lock_serial += 1
	return "%d-%d-%d" % [OS.get_process_id(), Time.get_ticks_usec(), _save_lock_serial]

func save_game(data: Dictionary, path: String = "") -> bool:
	if not _acquire_save_lock_for_write():
		return false
	var receipt := {"identity": "", "valid": false}
	_save_write_receipts.append(receipt)
	var written := _save_game_locked(data, path)
	_save_write_receipts.pop_back()
	if written and _is_live_save_path(path):
		if bool(receipt.get("valid", false)):
			_bind_save_identity(String(receipt.get("identity", "")))
		else:
			_bind_current_save_identity()
	release_save_lock()
	return written

func _save_game_locked(data: Dictionary, path: String = "") -> bool:
	return _save_game_hook.call(data, path)

func _save_game_impl(data: Dictionary, path: String = "") -> bool:
	if _is_live_save_path(path):
		var current_identity := live_save_identity()
		if has_live_save() and (current_identity.is_empty() or not _save_identity_bound \
				or current_identity != _save_identity):
			return false
		if _save_identity_bound and current_identity != _save_identity:
			return false
	var target_path := path if not path.is_empty() else SAVE_PATH
	var payload := JSON.stringify(data)
	var written := false
	if use_local_storage:
		written = bool(_local_storage_writer.call(local_storage_key_for_path(path), payload))
	else:
		written = _write_text_file(target_path, payload)
	if written and _is_live_save_path(path):
		var identity := _identity_for_payload(payload, target_path)
		if identity.is_empty():
			return false
		if _save_write_receipts.is_empty():
			_bind_save_identity(identity)
		else:
			var receipt: Dictionary = _save_write_receipts.back()
			receipt["identity"] = identity
			receipt["valid"] = not identity.is_empty()
	return written

func load_game(path: String = "", bind_identity: bool = true) -> Dictionary:
	_clear_pending_load()
	var target_path := path if not path.is_empty() else SAVE_PATH
	var lock_held := false
	if not use_local_storage and _is_live_save_path(path):
		if not _acquire_save_lock_for_write():
			return {}
		lock_held = true
	var loaded: Dictionary = {}
	var identity := ""
	if use_local_storage:
		var stored: Variant = _local_storage_reader.call(local_storage_key_for_path(path))
		if path.is_empty():
			identity = _web_identity_from_payload(stored)
		loaded = _validate_and_apply_save(stored)
	else:
		var parsed: Variant = null
		if _is_live_save_path(path):
			var read := _read_json_file_with_identity(target_path)
			parsed = read.get("data")
			identity = String(read.get("identity", ""))
		else:
			parsed = _read_json_file(target_path)
		if parsed is Dictionary:
			loaded = _validate_and_apply_save(parsed)
	if lock_held:
		release_save_lock()
	if not loaded.is_empty() and _is_live_save_path(path):
		if identity.is_empty() and not use_local_storage:
			identity = _save_identity_at(target_path)
		if bind_identity:
			_bind_save_identity(identity)
		else:
			_pending_load_identity = identity
			_pending_load_identity_valid = true
	return loaded

func _read_json_file_with_identity(path: String) -> Dictionary:
	if not FileAccess.file_exists(path):
		return {"data": null, "identity": ""}
	var file := FileAccess.open(path, FileAccess.READ)
	if not file:
		return {"data": null, "identity": _save_identity_at(path)}
	var text := file.get_as_text()
	if text.strip_edges().is_empty():
		return {"data": null, "identity": _save_identity_at(path)}
	var parsed: Variant = JSON.parse_string(text)
	return {"data": parsed, "identity": _save_identity_at(path)}

func _is_live_save_path(path: String) -> bool:
	if path.is_empty():
		return true
	if use_local_storage:
		return false
	return ProjectSettings.globalize_path(path).simplify_path() \
		== ProjectSettings.globalize_path(SAVE_PATH).simplify_path()

func _identity_for_payload(payload: String, target_path: String) -> String:
	if not use_local_storage:
		return _save_identity_at(target_path)
	var json := JSON.new()
	if json.parse(payload) == OK and json.get_data() is Dictionary:
		return JSON.stringify(json.get_data())
	return payload

func _web_identity_from_payload(payload: Variant) -> String:
	if _web_save_payload_absent(payload):
		return ""
	return payload if payload is String else JSON.stringify(payload)

func _bind_save_identity(identity: String) -> void:
	_save_identity = identity
	_save_identity_bound = true

func _bind_current_save_identity() -> void:
	_bind_save_identity(live_save_identity())

func bind_reset_identity(expected_identity: String) -> bool:
	var current_identity := live_save_identity()
	if has_live_save() and (current_identity.is_empty() or expected_identity.is_empty()):
		return false
	if current_identity != expected_identity:
		return false
	_bind_save_identity(expected_identity)
	return true

func _clear_pending_load() -> void:
	_pending_load_identity = ""
	_pending_load_identity_valid = false

func confirm_loaded_save() -> bool:
	if not _pending_load_identity_valid:
		return false
	var current_identity := live_save_identity()
	if _pending_load_identity.is_empty() \
			or (has_live_save() and current_identity.is_empty()) \
			or current_identity != _pending_load_identity:
		_clear_pending_load()
		if not _save_identity_bound:
			_bind_save_identity(UNBOUND_SAVE_IDENTITY)
		return false
	_bind_save_identity(_pending_load_identity)
	_clear_pending_load()
	return true

func reject_loaded_save() -> void:
	_clear_pending_load()
	if not _save_identity_bound:
		_bind_save_identity(UNBOUND_SAVE_IDENTITY)

func _read_restore_identity_metadata() -> Dictionary:
	var payload: Variant = null
	if use_local_storage:
		payload = _read_storage_payload(UNDO_IDENTITY_KEY)
	else:
		payload = _read_json_file(UNDO_IDENTITY_PATH)
	if not payload is Dictionary or not payload.has("identity") \
			or not (payload["identity"] is String):
		return {}
	return payload

func _remove_restore_identity_metadata() -> bool:
	return bool(_restore_metadata_remove_hook.call())

func _remove_restore_identity_metadata_impl() -> bool:
	if use_local_storage:
		_local_storage_remover.call(UNDO_IDENTITY_KEY)
		return not _restore_metadata_present()
	if FileAccess.file_exists(UNDO_IDENTITY_PATH):
		return DirAccess.remove_absolute(ProjectSettings.globalize_path(UNDO_IDENTITY_PATH)) == OK \
			and not FileAccess.file_exists(UNDO_IDENTITY_PATH)
	return true

## Writes the identity sidecar. `capture` names the slot holding the newest
## capture ("undo"/"stage"), or "" for a sidecar without a designation; a
## sidecar without a readable capture falls back to the legacy slot
## preference. Returns whether the intended state is durable; a failed write
## keeps the previous sidecar in place — a Windows double-rename failure
## restores the bytes its vacated path would otherwise strand — so a caller
## that must not proceed without the new metadata aborts instead (issue
## #618 review).
func _set_restore_identity(identity: String, capture: String = "") -> bool:
	if not has_restore_undo():
		_restore_metadata_invalid = not _remove_restore_identity_metadata()
		return not _restore_metadata_invalid
	var payload_dict := {"identity": identity}
	if not capture.is_empty():
		payload_dict["capture"] = capture
	var payload := JSON.stringify(payload_dict)
	var written := false
	if use_local_storage:
		written = bool(_local_storage_writer.call(UNDO_IDENTITY_KEY, payload))
	else:
		written = _write_text_file_preserving_previous(UNDO_IDENTITY_PATH, payload)
	_restore_metadata_invalid = not written
	# A failed write keeps the previous sidecar: it may still be the
	# accurate tie, and removing it would strand a recoverable capture.
	return written

## The capture slot the sidecar designates, or "" when the sidecar is
## missing, unreadable, or carries no designation (issue #618 review).
func _restore_sidecar_capture_slot() -> String:
	var metadata := _read_restore_identity_metadata()
	var capture: Variant = metadata.get("capture", "")
	if capture is String and (capture == "undo" or capture == "stage"):
		return String(capture)
	return ""

## The capture designation to keep when rewriting the sidecar: the one it
## already carries, else the slot a fresh designation would find (issue
## #618 review).
func _restore_capture_field_to_keep() -> String:
	var capture := _restore_sidecar_capture_slot()
	if not capture.is_empty():
		return capture
	var stage_slot := UNDO_STAGE_KEY if use_local_storage else UNDO_STAGE_PATH
	var undo_slot := UNDO_SAVE_KEY if use_local_storage else UNDO_SAVE_PATH
	if _restore_slot_present(stage_slot):
		return "stage"
	if _restore_slot_present(undo_slot):
		return "undo"
	return ""


# Shared post-load pipeline used by both the desktop and web load paths
# (issue #313). Returns {} when the save fails schema validation so the
# caller falls back to a fresh start. On success, runs migrate_save() and,
# if the result is non-empty, rebuilds worker reservations.
func _validate_and_apply_save(data: Variant) -> Dictionary:
	if not data is Dictionary:
		return {}
	var typed: Dictionary = data
	var validation_result := validate_save_schema(typed)
	if not validation_result.valid:
		print("SAVE_SCHEMA_VALIDATION_ERROR: ", validation_result.reason)
		return {}
	var migrated := migrate_save(typed)
	if not migrated.is_empty():
		rebuild_reservations_from_workers(migrated)
	return migrated

# ── Rebuild reserved_resources from active worker tasks ──────────────────────
# Called after load/migration to prevent double-booking when reservations are
# missing or stale. Only rebuilds when the field is empty (missing from old
# saves). The implementation lives in ColonySim so it exists exactly once.

func rebuild_reservations_from_workers(state: Dictionary) -> void:
	ColonySim.rebuild_reservations_from_workers(state)

# ── Schema validation ────────────────────────────────────────────────────────
# Returns {valid: bool, reason: String}
# Only validates fields that are present; missing optional fields are allowed.

func _is_numeric(v: Variant) -> bool:
	# The single implementation lives in ColonySim (shared with the build
	# heal paths) so the schema gate and the sim cannot disagree about what
	# counts as numeric.
	return ColonySim.is_numeric(v)

## Validate that data[key] (if present) is a Dictionary whose values are all
## numeric. Returns an empty string on success, or the rejection reason —
## the same contract as _validate_active_goal/_validate_active_rewards.
## `require_non_negative` adds the quantity bound for reservation-shaped maps.
func _validate_numeric_dict(data: Dictionary, key: String, require_non_negative: bool = false) -> String:
	if not data.has(key):
		return ""
	var values = data.get(key, {})
	if not values is Dictionary:
		return "'%s' must be a dictionary" % key
	for value_key in values:
		if not _is_numeric(values[value_key]):
			return "'%s.%s' must be numeric" % [key, value_key]
		if require_non_negative and float(values[value_key]) < 0.0:
			return "'%s.%s' must be non-negative" % [key, value_key]
	return ""

func validate_save_schema(data: Dictionary) -> Dictionary:
	# Validate 'save_version' before converting: int() silently coerces
	# "invalid"/null/true to 0 and truncates 2.5, so a malformed version used
	# to pass the gate and die later on the version-0 branch of migrate_save
	# with a misleading "missing" message (issue #567).
	if data.has("save_version"):
		var raw_version = data["save_version"]
		if not _is_numeric(raw_version):
			return {"valid": false, "reason": "'save_version' must be numeric"}
		if fmod(float(raw_version), 1.0) != 0.0:
			return {"valid": false, "reason": "'save_version' must be an integer"}
		if int(raw_version) < 0:
			return {"valid": false, "reason": "save_version is negative"}

	# Validate 'resources'/'harvested' are dictionaries with numeric values
	# (if present) — same shape, so one helper serves both.
	for field in ["resources", "harvested"]:
		var field_err := _validate_numeric_dict(data, field)
		if not field_err.is_empty():
			return {"valid": false, "reason": field_err}

	# Validate declared grid dimensions whenever both are present — even for
	# tile-less saves, so a bad grid_w/grid_h can't slip through (issue #280).
	if data.has("grid_w") and data.has("grid_h"):
		if typeof(data["grid_w"]) != TYPE_INT or typeof(data["grid_h"]) != TYPE_INT:
			return {"valid": false, "reason": "'grid_w' and 'grid_h' must be integers"}
		if int(data["grid_w"]) <= 0 or int(data["grid_h"]) <= 0:
			return {"valid": false, "reason": "'grid_w' and 'grid_h' must be positive"}

	# Validate 'tiles' is an array (if present)
	if data.has("tiles"):
		var tiles = data.get("tiles", [])
		if not tiles is Array:
			return {"valid": false, "reason": "'tiles' must be an array"}

		# If tiles are present and non-empty, validate grid size and shape
		var tile_count = tiles.size()
		if tile_count > 0:
			# Derive the expected grid sizes from the anchor family configuration
			# exported by LayoutMath rather than maintaining a hardcoded list.
			var expected_sizes: Array = _expected_grid_sizes()
			if not expected_sizes.has(tile_count):
				return {"valid": false, "reason": "'tiles' count %d does not match expected grid sizes (%s)" % [tile_count, str(expected_sizes)]}

			# Internal consistency: tile count must equal grid_w * grid_h for the
			# anchor family declared in the save (when both fields are present;
			# dimensions were type/positivity-checked above).
			if data.has("grid_w") and data.has("grid_h"):
				if tile_count != int(data["grid_w"]) * int(data["grid_h"]):
					return {"valid": false, "reason": "'tiles' count %d does not match grid_w*grid_h=%d" % [tile_count, int(data["grid_w"]) * int(data["grid_h"])]}

			# Validate each tile has required shape
			for i in range(tiles.size()):
				var tile = tiles[i]
				if not tile is Dictionary:
					return {"valid": false, "reason": "tile[%d] must be a dictionary" % i}
				for tile_key in ["kind", "amount", "resource", "build_kind"]:
					if not tile.has(tile_key):
						return {"valid": false, "reason": "tile[%d] missing key '%s'" % [i, tile_key]}
				# Validate tile shape: amount must be numeric, resource must be string
				if not _is_numeric(tile.get("amount", -1)):
					return {"valid": false, "reason": "tile[%d].amount must be numeric" % i}
				var res: Variant = tile.get("resource", "")
				if typeof(res) != TYPE_STRING:
					return {"valid": false, "reason": "tile[%d].resource must be string" % i}
				# build_kind is optional; if present must be string
				if tile.has("build_kind") and typeof(tile["build_kind"]) != TYPE_STRING:
					return {"valid": false, "reason": "tile[%d].build_kind must be string" % i}

	# Validate 'workers' is an array (if present)
	if data.has("workers"):
		var workers = data.get("workers", [])
		if not workers is Array:
			return {"valid": false, "reason": "'workers' must be an array"}

		# Validate each worker has required shape and numeric bounds
		for k in range(workers.size()):
			var worker = workers[k]
			if not worker is Dictionary:
				return {"valid": false, "reason": "worker[%d] must be a dictionary" % k}
			# Validate name is string
			var wname = worker.get("name", "")
			if typeof(wname) != TYPE_STRING or String(wname).is_empty():
				return {"valid": false, "reason": "worker[%d].name must be non-empty string" % k}
			# Validate pos is a dictionary (vec2 serialized as {x, y})
			var wpos = worker.get("pos", {})
			if not wpos is Dictionary:
				return {"valid": false, "reason": "worker[%d].pos must be dictionary" % k}
			# Validate carrying is a dictionary with numeric values
			var wcarrying = worker.get("carrying", {})
			if not wcarrying is Dictionary:
				return {"valid": false, "reason": "worker[%d].carrying must be dictionary" % k}
			for res_name in wcarrying:
				if not _is_numeric(wcarrying[res_name]):
					return {"valid": false, "reason": "worker[%d].carrying.%s must be numeric" % [k, res_name]}
			# Validate task is a dictionary
			var wtask = worker.get("task", {})
			if not wtask is Dictionary:
				return {"valid": false, "reason": "worker[%d].task must be dictionary" % k}
			# Validate the task target's shape when present (issue #477) — the
			# execution path feeds it straight to data_to_vec()/get_tile(), so
			# a non-dictionary target must not pass validation. Bounds are the
			# compatibility gate's job (scripts/main.gd); a task without a
			# target key is the legacy placeholder shape ensure_defaults heals.
			if not (wtask as Dictionary).is_empty() and (wtask as Dictionary).has("target"):
				if not (wtask as Dictionary).get("target") is Dictionary:
					return {"valid": false, "reason": "worker[%d].task.target must be dictionary" % k}
			# Validate break_ticks is numeric and non-negative (optional — missing defaults to 0 for v1 compat)
			if worker.has("break_ticks"):
				var wbreak = worker.get("break_ticks", 0)
				if not _is_numeric(wbreak):
					return {"valid": false, "reason": "worker[%d].break_ticks must be numeric" % k}
				if float(wbreak) < 0:
					return {"valid": false, "reason": "worker[%d].break_ticks must be non-negative" % k}

	# Validate 'builds' is an array (if present)
	if data.has("builds"):
		var builds = data.get("builds", [])
		if not builds is Array:
			return {"valid": false, "reason": "'builds' must be an array"}

		# Validate each build has required shape and numeric bounds
		for j in range(builds.size()):
			var build = builds[j]
			if not build is Dictionary:
				return {"valid": false, "reason": "build[%d] must be a dictionary" % j}
			for build_key in ["id", "kind", "pos", "complete"]:
				if not build.has(build_key):
					return {"valid": false, "reason": "build[%d] missing key '%s'" % [j, build_key]}
			# Validate id is numeric
			if not _is_numeric(build.get("id", -1)):
				return {"valid": false, "reason": "build[%d].id must be numeric" % j}
			# Validate kind is a known build kind (issue #543). The sim indexes
			# Constants.BUILD_COSTS[String(build.kind)] directly on the tick and
			# HUD paths, so an unrecognized kind must not load at all.
			var bkind = build.get("kind", "")
			if typeof(bkind) != TYPE_STRING:
				return {"valid": false, "reason": "build[%d].kind must be string" % j}
			if not Constants.BUILD_COSTS.has(String(bkind)):
				return {"valid": false, "reason": "build[%d].kind '%s' is not a known build kind" % [j, String(bkind)]}
			# Validate pos is a dictionary (vec2 serialized as {x, y})
			var bpos = build.get("pos", {})
			if not bpos is Dictionary:
				return {"valid": false, "reason": "build[%d].pos must be dictionary" % j}
			# Validate complete is boolean
			var bcomplete = build.get("complete", false)
			if typeof(bcomplete) != TYPE_BOOL:
				return {"valid": false, "reason": "build[%d].complete must be boolean" % j}
			# delivered (optional) must match the numeric-dictionary shape the
			# tick paths dot-read — same rule as resources/harvested. Policy:
			# malformed delivered/progress is rejected at this gate (every load
			# path and backup restore runs it), never rewritten here;
			# backfill_colony_state() heals state that bypassed the gate into
			# exactly this shape. Quantities must be non-negative like per-build
			# reserved (issue #569): gather_haul_tasks derives the remaining
			# need from cost - delivered, so a negative value inflates it.
			var bdelivered_err := _validate_numeric_dict(build, "delivered", true)
			if not bdelivered_err.is_empty():
				return {"valid": false, "reason": "build[%d]: %s" % [j, bdelivered_err]}
			# Validate progress (optional) is numeric — do_build does float(build.progress).
			if build.has("progress") and not _is_numeric(build.get("progress", null)):
				return {"valid": false, "reason": "build[%d].progress must be numeric" % j}
			# reserved (optional) must match the numeric-map shape the sim reads
			# via build.get("reserved", {}).get(resource, 0) and casts with
			# `var reserved: Dictionary = build.reserved` (issue #553).
			# Quantities must be non-negative like top-level reserved_resources:
			# _clean_stale_reservations() credits them straight to state.resources.
			var breserved_err := _validate_numeric_dict(build, "reserved", true)
			if not breserved_err.is_empty():
				return {"valid": false, "reason": "build[%d]: %s" % [j, breserved_err]}

	# Validate 'priority_order' is an array (if present)
	if data.has("priority_order"):
		var priority_order = data.get("priority_order", [])
		if not priority_order is Array:
			return {"valid": false, "reason": "'priority_order' must be an array"}

	# Validate 'events' is an array of well-formed event dictionaries (if
	# present). The runtime producer (colony_sim.gd: push_event) always writes
	# {"tick": <int>, "text": <String>}, so the validator is the only line of
	# defense against a hand-edited or partially-migrated save. _render_event_log
	# and render_event_drawer call int(entry.tick) / String(entry.text) on every
	# entry, so a non-Dictionary entry — or one missing 'tick'/'text', or with a
	# non-numeric tick / non-string text — must be rejected here rather than
	# crash the renderer in main.gd (issue #392).
	if data.has("events"):
		var events = data.get("events", [])
		if not events is Array:
			return {"valid": false, "reason": "'events' must be an array"}
		for ev in range(events.size()):
			var event = events[ev]
			if not event is Dictionary:
				return {"valid": false, "reason": "events[%d] must be a dictionary" % ev}
			if not event.has("tick"):
				return {"valid": false, "reason": "events[%d] missing key 'tick'" % ev}
			if not _is_numeric(event.get("tick", -1)):
				return {"valid": false, "reason": "events[%d].tick must be numeric" % ev}
			if not event.has("text"):
				return {"valid": false, "reason": "events[%d] missing key 'text'" % ev}
			var etext = event.get("text", "")
			if typeof(etext) != TYPE_STRING:
				return {"valid": false, "reason": "events[%d].text must be string" % ev}

	# Validate 'active_rewards' is an array of structurally valid reward dicts (if present)
	if data.has("active_rewards"):
		var active_rewards = data.get("active_rewards", [])
		if not active_rewards is Array:
			return {"valid": false, "reason": "'active_rewards' must be an array"}
		var reward_err := _validate_active_rewards(active_rewards)
		if not reward_err.is_empty():
			return {"valid": false, "reason": reward_err}

	# Validate 'active_goal' (if present) — must be {} or reference a known goal template
	if data.has("active_goal"):
		var goal_err := _validate_active_goal(data["active_goal"])
		if not goal_err.is_empty():
			return {"valid": false, "reason": goal_err}

	# Validate 'completed_goal_ids' (if present) — every entry must reference a known goal
	if data.has("completed_goal_ids"):
		var completed = data["completed_goal_ids"]
		if not completed is Array:
			return {"valid": false, "reason": "'completed_goal_ids' must be an array"}
		var known_ids := _known_goal_ids()
		for ci in range(completed.size()):
			var entry = completed[ci]
			if typeof(entry) != TYPE_STRING:
				return {"valid": false, "reason": "completed_goal_ids[%d] must be a string" % ci}
			if not known_ids.has(entry):
				return {"valid": false, "reason": "completed_goal_ids[%d]='%s' is not a known goal" % [ci, entry]}

	# Validate 'colony_stance' (if present) — must be one of the known stances or empty
	if data.has("colony_stance"):
		var stance_holder = data["colony_stance"]
		if typeof(stance_holder) != TYPE_STRING:
			return {"valid": false, "reason": "'colony_stance' must be a string"}
		var stance := String(stance_holder)
		if not stance.is_empty() and not _known_stances().has(stance):
			return {"valid": false, "reason": "'colony_stance'='%s' is not a known stance" % stance}

	# Validate 'reserved_resources' (if present) — must be a Dictionary of
	# non-negative numeric reservations. A non-Dictionary value (e.g. a String
	# from a hand-edited save) would otherwise crash ColonySim.get_reserved()
	# on the first sim tick.
	var reservations_err := _validate_numeric_dict(data, "reserved_resources", true)
	if not reservations_err.is_empty():
		return {"valid": false, "reason": reservations_err}

	# Validate 'next_build_id' (if present) — must be a non-negative number.
	# Storing a String or negative value here would let build IDs collide
	# when the simulator hands out the next id.
	if data.has("next_build_id"):
		var nbid = data["next_build_id"]
		if not _is_numeric(nbid):
			return {"valid": false, "reason": "'next_build_id' must be numeric"}
		if float(nbid) < 0.0:
			return {"valid": false, "reason": "'next_build_id' must be non-negative"}

	# Validate 'current_milestone_id' (if present) — must be a String (empty
	# String when no milestone is active, otherwise a non-empty id). The
	# runtime's milestone catalog is not exposed as a static list, so we
	# accept any non-empty String for forward-compatibility.
	if data.has("current_milestone_id"):
		var cmid = data["current_milestone_id"]
		if typeof(cmid) != TYPE_STRING:
			return {"valid": false, "reason": "'current_milestone_id' must be a string"}

	# Validate 'completed_milestone_ids' (if present) — must be an Array of
	# non-empty Strings. The milestone catalog is not exposed as a static
	# list, so we accept any non-empty String for forward-compatibility.
	if data.has("completed_milestone_ids"):
		var cmi = data["completed_milestone_ids"]
		if not (cmi is Array):
			return {"valid": false, "reason": "'completed_milestone_ids' must be an array"}
		for mj in range(cmi.size()):
			var mentry = cmi[mj]
			if typeof(mentry) != TYPE_STRING:
				return {"valid": false, "reason": "completed_milestone_ids[%d] must be a string" % mj}
			if String(mentry).is_empty():
				return {"valid": false, "reason": "completed_milestone_ids[%d] must be a non-empty string" % mj}

	# Validate 'migration_log' (if present) — must be an Array. Each entry
	# is a migration descriptor Dictionary; the load path tolerates any
	# well-formed shape but rejects non-array payloads outright.
	if data.has("migration_log"):
		var mlog = data["migration_log"]
		if not (mlog is Array):
			return {"valid": false, "reason": "'migration_log' must be an array"}

	return {"valid": true, "reason": ""}

# ── Schema helpers ──────────────────────────────────────────────────────────

# Compute valid tile counts from the LayoutMath anchor family configuration.
# Legacy grid sizes (25/36/64/100/150) are still accepted so historical saves
# remain loadable until they are migrated.
func _expected_grid_sizes() -> Array:
	var sizes: Array = []
	for anchor in LayoutMath.ALL_ANCHOR_FAMILIES:
		var dims = LayoutMath.grid_dims_for_anchor(anchor)
		if typeof(dims) != TYPE_DICTIONARY or dims.is_empty():
			continue
		var w: int = int(dims.get("grid_w", 0))
		var h: int = int(dims.get("grid_h", 0))
		if w <= 0 or h <= 0:
			continue
		var total: int = w * h
		if not sizes.has(total):
			sizes.append(total)
	for legacy in _LEGACY_GRID_SIZES:
		if not sizes.has(legacy):
			sizes.append(legacy)
	return sizes

# Set of goal identifiers drawn from RotatingGoal's catalog. Anything outside
# this set cannot be loaded as a completed/active goal.
func _known_goal_ids() -> Array:
	var ids: Array = []
	for template in RotatingGoal.GOAL_CATALOG:
		if typeof(template) == TYPE_DICTIONARY and template.has("id"):
			var gid = String(template.get("id", ""))
			if not gid.is_empty() and not ids.has(gid):
				ids.append(gid)
	return ids

# Set of reward keys granted by GoalReward.apply_reward. Used to validate the
# shape of each entry in 'active_rewards'.
func _known_reward_keys() -> Array:
	return ["type", "remaining", "duration", "label", "trickle_ticks", "resource"]

# Set of recognized reward types (union of REWARD_* constants) used to
# validate the 'type' field on each active_rewards entry.
func _known_reward_types() -> Array:
	return [
		GoalReward.REWARD_RESOURCE_TRICKLE,
		GoalReward.REWARD_HAUL_SPEED,
		GoalReward.REWARD_BUILD_SPEED,
		GoalReward.REWARD_AMBIENT_IMPROVE,
		GoalReward.REWARD_RECRUIT_DISCOUNT,
	]

# Set of recognized colony stances exported by ColonyStance.
func _known_stances() -> Array:
	return ColonyStance.ALL_STANCES

# Validate an active_goal value. Returns empty string when valid, or a reason.
func _validate_active_goal(value) -> String:
	# No active goal is encoded as an empty Dictionary by the runtime.
	if typeof(value) == TYPE_DICTIONARY:
		if value.is_empty():
			return ""
		if not value.has("id"):
			return "'active_goal' dictionary missing key 'id'"
		var gid = String(value.get("id", ""))
		if not _known_goal_ids().has(gid):
			return "'active_goal.id'='%s' is not a known goal" % gid
		return ""
	return "'active_goal' must be a dictionary"

# Validate the contents of an active_rewards array. Returns empty string on
# success, or a human-readable reason for the first failure.
func _validate_active_rewards(rewards: Array) -> String:
	var known_keys := _known_reward_keys()
	var known_types := _known_reward_types()
	for ri in range(rewards.size()):
		var r = rewards[ri]
		if typeof(r) != TYPE_DICTIONARY:
			return "active_rewards[%d] must be a dictionary" % ri
		if not r.has("type"):
			return "active_rewards[%d] missing key 'type'" % ri
		var rtype = String(r.get("type", ""))
		if rtype.is_empty():
			return "active_rewards[%d].type must be non-empty" % ri
		if not known_types.has(rtype):
			return "active_rewards[%d].type='%s' is not a known reward type" % [ri, rtype]
		for key in known_keys:
			if not r.has(key):
				continue
			var v = r[key]
			if key in ["type", "label", "resource"] and typeof(v) != TYPE_STRING:
				return "active_rewards[%d].%s must be a string" % [ri, key]
			if key in ["remaining", "duration", "trickle_ticks"]:
				if not _is_numeric(v):
					return "active_rewards[%d].%s must be numeric" % [ri, key]
				if float(v) < 0:
					return "active_rewards[%d].%s must be non-negative" % [ri, key]
	return ""

func migrate_save(data: Dictionary) -> Dictionary:
	# Back-fill the two economy dictionaries the sim reads unconditionally on
	# the first tick after load (issue #378). bootstrap_state always sets both,
	# but a hand-edited, corrupted, or future-migrated save can omit either;
	# without this, ColonySim.apply_food_upkeep / gather_haul_tasks / do_gather
	# raise on state.resources.get(...) / state.harvested[...] against a
	# missing key. Applied before the version branching so every valid return
	# path carries all back-filled fields; the invalid paths return a fresh {}
	# and the mutation is discarded.
	ColonySim.backfill_colony_state(data)
	# Missing version key means "current" — backward compatible
	if not data.has("save_version"):
		data["save_version"] = SAVE_VERSION
		return data

	var save_version: int = int(data.get("save_version", 0))

	# Reject unknown or future versions explicitly
	if save_version > SAVE_VERSION:
		print("SAVE_MIGRATION_ERROR: unknown future version ", save_version, " (expected <=", SAVE_VERSION, ")")
		return {}

	# Version 0: treat as invalid/unsupported
	if save_version == 0:
		print("SAVE_MIGRATION_ERROR: missing or version 0 save is not supported")
		return {}

	if save_version == SAVE_VERSION:
		return data

	if save_version == 1:
		data = migrate_v1_to_v2(data)
		data["save_version"] = SAVE_VERSION
		return data

	# Fallback: should not reach here, but handle defensively
	print("SAVE_MIGRATION_ERROR: unhandled save version ", save_version)
	return {}

func migrate_v1_to_v2(data: Dictionary) -> Dictionary:
	# Add migration_log to track history
	if not data.has("migration_log"):
		data["migration_log"] = []
	data["migration_log"].append({"from_version": 1, "to_version": 2, "step": "initial_v2_schema"})
	# Ensure all workers have a spawn_tick for future tracking
	for worker in data.get("workers", []):
		if not worker.has("spawn_tick"):
			worker["spawn_tick"] = int(data.get("tick", 0))
	return data

func clear_game() -> void:
	if not _acquire_save_lock_for_write():
		return
	_clear_game_locked()
	_bind_save_identity("")
	release_save_lock()

func _clear_game_locked() -> void:
	if use_local_storage:
		_local_storage_remover.call(SAVE_KEY)
		_local_storage_remover.call(SETTINGS_KEY)
	if FileAccess.file_exists(SAVE_PATH):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(SAVE_PATH))
	if FileAccess.file_exists(SETTINGS_PATH):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(SETTINGS_PATH))
	# The undo slot is restore staging, not a backup: a discarded colony
	# must leave nothing that a later revert could restore over the next
	# one (issue #525). Backups intentionally survive (issue #404).
	clear_restore_undo()
	# A discarded colony also consumes the stranded siblings its destinations
	# may hold, so a later startup never adopts bytes this removal superseded
	# (issue #618 review).
	_remove_recovery_strays_for(SAVE_PATH)
	_remove_recovery_strays_for(SETTINGS_PATH)
	_restore_pending = false

## Deletes only the live save (issue #601): the in-app escape for when the
## #594 backup gate blocks New Game and the save cannot be snapshotted.
## Backups and settings stay on disk. The undo slot is restore staging for
## this exact save, so a deleted colony discards it too (issue #525).
## expected_identity binds the removal to a save identity from
## live_save_identity(), which stays verifiable even when the file's
## contents cannot be read. Desktop removal is compare-and-delete: the file
## is renamed to a staging name first, so the identity is checked on the
## exact file about to be unlinked and any replacement that landed after the
## caller's check is renamed back untouched. Web re-checks in the same
## synchronous sequence that performs the removal. An existing save with no
## verifiable identity ("") is never removed (PR #599 review). Returns false,
## with every file untouched, when the save could not be removed; after a
## false return, delete_recovery_path() may name a moved-aside copy.
func delete_live_save(expected_identity: String) -> bool:
	if not _acquire_save_lock_for_write():
		return false
	var deleted := _delete_live_save_locked(expected_identity)
	if deleted:
		_bind_current_save_identity()
	release_save_lock()
	return deleted

func _delete_live_save_locked(expected_identity: String) -> bool:
	_delete_recovery_path = ""
	if live_save_identity() != expected_identity \
			or (expected_identity.is_empty() and has_live_save()):
		return false
	if use_local_storage:
		_local_storage_remover.call(SAVE_KEY)
	elif FileAccess.file_exists(SAVE_PATH):
		if not _remove_verified_save(expected_identity):
			return false
	if has_live_save():
		return false
	clear_restore_undo()
	# The deleted save's stranded siblings are consumed with it, so a later
	# startup never adopts bytes this removal superseded (issue #618 review).
	_remove_recovery_strays_for(SAVE_PATH)
	_restore_pending = false
	return true

## Staging path still holding the verified save after a delete failed with
## the live path vacated and no safe rollback; "" when nothing needs
## recovery (PR #599 review).
func delete_recovery_path() -> String:
	return _delete_recovery_path

## Rename is atomic, so verifying the identity after moving the save to a
## staging name binds the unlink to the identity instead of racing it; every
## rollback only restores a vacated live path, never over a newer replacement.
## The web branch needs none of this because tabs serialize localStorage
## writes around this synchronous call sequence (PR #599 review).
func _remove_verified_save(expected_identity: String) -> bool:
	_delete_staging_counter += 1
	var save_path := ProjectSettings.globalize_path(SAVE_PATH)
	var staging := "%s.deleting-%d-%d" % [save_path, Time.get_ticks_msec(), _delete_staging_counter]
	# Refuse rather than clobber a leftover that another process may be staging.
	if FileAccess.file_exists(staging):
		return false
	if _rename_hook.call(save_path, staging) != OK:
		return false
	if _save_identity_at(staging) != expected_identity:
		if _restore_staged_save(save_path, staging):
			return false
		push_warning("Verified delete aborted; %s stays at %s instead of replacing the live path" % [staging, save_path])
		return false
	if _delete_remove_hook.call(staging) == OK:
		return true
	# The unlink failed with the live path already vacated: the verified save
	# exists only at staging, so put it back before reporting the failure.
	if _restore_staged_save(save_path, staging):
		return false
	if not FileAccess.file_exists(save_path):
		_delete_recovery_path = staging
	push_warning("Verified save unlink failed; %s holds it and could not be restored to %s" % [staging, save_path])
	return false

## Restores the staged file only while the live path is vacated: whatever
## recreated it is newer and stays byte-identical, which leaves the staged
## file at the staging path for a later run or the player.
func _restore_staged_save(save_path: String, staging: String) -> bool:
	if FileAccess.file_exists(save_path):
		return false
	return _rename_hook.call(staging, save_path) == OK

func _delete_remove_impl(path: String) -> Error:
	return DirAccess.remove_absolute(path)


# ── Timestamped backup / restore ─────────────────────────────────────────────

# Default timestamp source for backup filenames: the system clock with
# characters stripped so the result is filesystem- and localStorage-safe
# (issue #411). Indirected through _timestamp_source so tests can pin a
# single second without sleeping.
func _system_timestamp() -> String:
	return Time.get_datetime_string_from_system().replace(":", "").replace("-", "").replace(" ", "_")

func _backup_filename() -> String:
	"""Generate a unique timestamped backup filename."""
	_backup_counter += 1
	var ts := String(_timestamp_source.call())
	# BACKUP_PREFIX is what list_backups() filters on — without it backups
	# were written but could never be listed or restored.
	return "%s%s_%d.save" % [BACKUP_PREFIX, ts, _backup_counter]

# Atomic copy: write a temp file next to the destination, verify it, then
# rename over the destination. The destination is never opened with
# FileAccess.WRITE — that truncates immediately, so a failure between the
# truncate and the final byte (disk full, process killed) left a zero-byte
# or partial file where a good save used to be. Both backup_save() and
# restore_backup() route through here, so the old flow could destroy either
# the fresh snapshot or the live save (issue #526).
func _copy_file(src_path: String, dst_path: String) -> bool:
	var src := FileAccess.open(src_path, FileAccess.READ)
	if not src:
		return false
	var content := src.get_as_text()
	src.close()
	var tmp_path := _copy_tmp_path(dst_path)
	var written := bool(_copy_write_hook.call(tmp_path, content))
	# Even a reported success is re-verified: flush/close report nothing on
	# failure, so reopen the temp file and require content identical to the
	# source before touching the destination. Saves are small JSON, so the
	# full compare is cheap, and it catches a partial write that stopped
	# mid-payload without reporting an error.
	var verified := false
	if written and FileAccess.file_exists(tmp_path):
		var verify := FileAccess.open(tmp_path, FileAccess.READ)
		if verify:
			verified = verify.get_as_text() == content
			verify.close()
	if not verified:
		_remove_if_exists(tmp_path)
		return false
	if _replace_file(tmp_path, dst_path):
		return true
	# Nothing unique is lost: the source still holds byte-identical
	# content, and _replace_file() preserved the destination itself on
	# every failure path — or, when even the restore rename failed, its
	# previous bytes in the dot-prefixed staged file (issue #534). The
	# temp is therefore never the only copy of anything and is dropped
	# here, so no failure path can leave a ".tmp_" sibling behind. The
	# ".old" staged sibling is different: it persists until a later copy
	# targets this destination again, which only an explicit backup or
	# restore action does — direct text writes use their own temp/rename path
	# and preserve staged recovery siblings (issue #534 review).
	_remove_if_exists(tmp_path)
	return false

func _replace_text_file(tmp_path: String, dst_path: String) -> bool:
	var staged_path := _copy_stale_path(dst_path)
	if not _os_has_feature_hook.call("windows") or not FileAccess.file_exists(dst_path):
		return _rename_hook.call(tmp_path, dst_path) == OK
	var recovery_path := staged_path
	if FileAccess.file_exists(recovery_path):
		_delete_staging_counter += 1
		recovery_path = "%s.write-%d-%d" % [staged_path, Time.get_ticks_msec(), _delete_staging_counter]
	if _rename_hook.call(dst_path, recovery_path) != OK:
		return false
	if _rename_hook.call(tmp_path, dst_path) == OK:
		_remove_if_exists(recovery_path)
		return true
	if _rename_hook.call(recovery_path, dst_path) == OK:
		return false
	# The previous destination remains only at recovery_path.
	_track_text_recovery(dst_path, recovery_path)
	return false

## Records and warns about a stranded previous destination. The newest
## stranding supersedes an earlier tracked sibling for the same destination:
## the failure notice must name the bytes of the most recent failed write,
## not an obsolete earlier one. A superseded sibling is dropped only when it
## holds bytes identical to the new one; distinct bytes are kept, since for
## user-visible files the older sibling may be the only copy of an earlier
## colony (issue #621 review).
func _track_text_recovery(dst_path: String, recovery_path: String) -> void:
	if not FileAccess.file_exists(recovery_path):
		return
	var key := _text_recovery_key(dst_path)
	var tracked := String(_text_recovery_paths.get(key, ""))
	if not tracked.is_empty() and tracked != recovery_path \
			and FileAccess.file_exists(tracked) \
			and _text_files_identical(tracked, recovery_path):
		_remove_if_exists(tracked)
	_text_recovery_paths[key] = recovery_path
	push_warning("Text write failed; the previous %s bytes are stranded at %s" % [dst_path, recovery_path])

static func _text_files_identical(first_path: String, second_path: String) -> bool:
	var first := FileAccess.open(first_path, FileAccess.READ)
	var second := FileAccess.open(second_path, FileAccess.READ)
	if first == null or second == null:
		if first != null:
			first.close()
		if second != null:
			second.close()
		return false
	var identical := first.get_as_text() == second.get_as_text()
	first.close()
	second.close()
	return identical

## Returns the stranded recovery sibling for path, if it still exists.
func text_recovery_path(path: String) -> String:
	var key := _text_recovery_key(path)
	if not _text_recovery_paths.has(key):
		return ""
	var tracked := String(_text_recovery_paths[key])
	if not FileAccess.file_exists(tracked):
		_text_recovery_paths.erase(key)
		return ""
	return tracked

## Returns the stranded recovery sibling for a metadata save destination
## (UNDO_IDENTITY_PATH / UNDO_TXN_PATH) only while the destination itself
## is vacated, else "" (issue #621). A preserving write that failed and
## could not restore its previous bytes leaves them only at the tracked
## sibling; once the destination holds bytes again — the restore landed,
## or a later write succeeded — the sibling is a superseded duplicate and
## a failure notice must not send the player to recover it.
func metadata_recovery_path(path: String) -> String:
	var key := _text_recovery_key(path)
	if _unrestored_restore_paths.has(key):
		# A partial restore file may still sit at the destination; it counts
		# only if it actually matches the recorded previous bytes.
		if FileAccess.file_exists(path):
			var file := FileAccess.open(path, FileAccess.READ)
			if file != null:
				var matches := file.get_as_text() == String(_unrestored_restore_paths[key])
				file.close()
				if matches:
					_unrestored_restore_paths.erase(key)
					return ""
		return text_recovery_path(path)
	if FileAccess.file_exists(path):
		return ""
	return text_recovery_path(path)

static func _text_recovery_key(path: String) -> String:
	return ProjectSettings.globalize_path(path).simplify_path()


## Adopts the previous bytes a crashed Windows double-rename stranded in a
## dot-prefixed staging sibling back onto their destination (issue #618
## review). A process that dies between the stage-aside rename and the
## move-in leaves the destination absent with its previous bytes only in the
## sibling, and the in-memory recovery map dies with the process; without
## this sweep a fresh instance treats the colony as lost. A destination that
## exists wins — its sibling is stale and the next successful replace
## supersedes it. The save lock keeps the sweep off a live writer mid-replace:
## a live holder makes the sweep skip, and a crashed holder's stale lock is
## reclaimable. Returns the destinations adopted, in adoption order.
func recover_stranded_staging_files() -> Array[String]:
	var adopted: Array[String] = []
	if use_local_storage:
		return adopted
	if not _acquire_save_lock_for_write():
		return adopted
	var strays := _list_recovery_strays()
	for destination: String in _RECOVERY_DESTINATION_PATHS:
		if FileAccess.file_exists(destination):
			continue
		var best_path := ""
		var best_rank := [0, 0, 0]
		var best_mtime := -1.0
		for stray_path: String in strays:
			if _recovery_stray_destination(stray_path) != destination:
				continue
			var rank := _recovery_stray_rank(stray_path)
			var mtime := float(FileAccess.get_modified_time(stray_path))
			if mtime > best_mtime or (mtime == best_mtime and rank > best_rank):
				best_rank = rank
				best_mtime = mtime
				best_path = stray_path
		if best_path.is_empty():
			continue
		if _rename_hook.call(best_path, destination) == OK:
			adopted.append(destination)
	release_save_lock()
	return adopted

## Tie-break between recovery strays with equal modification times. A
## ".old.write-<ticks>-<counter>" sibling is only written when a plain ".old"
## already exists, so a variant is newer than the plain sibling it coexists
## with, and variants rank by the ticks and counter embedded in their name.
## Modification time stays the primary order: _replace_file() stages a fresh
## plain ".old" without removing older variants, so a plain sibling can be
## newer than a leftover variant.
static func _recovery_stray_rank(stray_path: String) -> Array:
	var write_at := stray_path.get_file().find(".old.write-")
	if write_at < 0:
		return [0, 0, 0]
	var parts := stray_path.get_file().substr(write_at + ".old.write-".length()).split("-")
	var ticks := int(parts[0]) if parts.size() > 0 else 0
	var counter := int(parts[1]) if parts.size() > 1 else 0
	return [1, ticks, counter]

## True when a stranded sibling for `destination` is still on disk while the
## destination itself is absent: the sweep recognized the sibling but could
## not move it (or never ran), so the destination's bytes exist nowhere else.
## A caller that would reset the destination must block on this instead of
## treating the absent destination as a first run (issue #618 review).
func has_unrecovered_stray(destination: String) -> bool:
	if use_local_storage:
		return false
	if FileAccess.file_exists(destination):
		return false
	for stray_path: String in _list_recovery_strays():
		if _recovery_stray_destination(stray_path) == destination:
			return true
	return false

## Lists the dot-prefixed staging siblings in user:// root that hold a
## previous destination's bytes: ".tmp_<name>.old" and its
## ".old.write-<ticks>-<counter>" variant. The ".tmp_<name>.write-<pid>-<serial>"
## temps hold an uncommitted new payload and ".deleting-" siblings come from a
## deliberate removal, so neither is a recovery stray.
func _list_recovery_strays() -> Array[String]:
	var strays: Array[String] = []
	var dir := DirAccess.open("user://")
	if dir == null:
		return strays
	# The stranded siblings are dot-prefixed, and DirAccess hides dot-files
	# unless asked not to (issue #618 review).
	dir.include_hidden = true
	dir.list_dir_begin()
	var file_name := dir.get_next()
	while file_name != "":
		if not dir.current_is_dir() \
				and _recovery_stray_destination("user://" + file_name) != "":
			strays.append("user://" + file_name)
		file_name = dir.get_next()
	dir.list_dir_end()
	return strays

## The destination a staging sibling strands bytes for, or "" when the name is
## not a recovery stray.
static func _recovery_stray_destination(stray_path: String) -> String:
	var name := stray_path.get_file()
	if not name.begins_with(".tmp_"):
		return ""
	var remainder := name.trim_prefix(".tmp_")
	if remainder.ends_with(".old"):
		return stray_path.get_base_dir().path_join(remainder.trim_suffix(".old"))
	var write_at := remainder.find(".old.write-")
	if write_at >= 0:
		return stray_path.get_base_dir().path_join(remainder.left(write_at))
	return ""

## Removes the stranded siblings a failed replace left for one destination.
## A deliberate removal of the colony or its undo state consumes them, so a
## later startup never adopts bytes the removal superseded (issue #618
## review). Callers hold the save lock.
func _remove_recovery_strays_for(destination: String) -> void:
	if use_local_storage:
		return
	for stray_path: String in _list_recovery_strays():
		if _recovery_stray_destination(stray_path) == destination:
			DirAccess.remove_absolute(ProjectSettings.globalize_path(stray_path))

## Removes the ".old.write-<ticks>-<counter>" variants staged next to
## `staged_path` (its plain ".old" sibling). Scans the sibling's own
## directory, which may sit outside user:// for probe destinations.
func _remove_staging_variants_for(staged_path: String) -> void:
	var dir := DirAccess.open(staged_path.get_base_dir())
	if dir == null:
		return
	dir.include_hidden = true
	dir.list_dir_begin()
	var file_name := dir.get_next()
	while file_name != "":
		if file_name.begins_with(staged_path.get_file() + ".write-"):
			_remove_if_exists(staged_path.get_base_dir().path_join(file_name))
		file_name = dir.get_next()
	dir.list_dir_end()

# Replaces `dst_path` with the verified temp file at `tmp_path`.
# On POSIX one rename(2) replaces an existing destination atomically, so
# a failure leaves the destination untouched. Godot's Windows driver
# cannot offer that: DirAccessWindows::rename (drivers/windows/
# dir_access_windows.cpp, verified at the pinned tag 4.7.1-stable)
# implements replace by removing the existing destination before
# MoveFileW — its ReplaceFileW branch only serves case-only name changes,
# which our distinct ".tmp_" names never are — so a failure between the
# remove and the move destroys the destination, and the previous bytes
# (the live save during restore_backup()) survive nowhere (issue #526
# review). There, stage the destination aside first: the engine's move
# then has no existing destination to remove, and every failure path
# moves the staged file back. If even that restore rename fails, the
# previous bytes survive in the dot-prefixed staged file, recoverable
# manually until a later copy supersedes them. Only the explicit
# backup/restore actions reach this code — Restore, New Game, and a
# dock-orientation change — and each replaces the destination's bytes
# on purpose; direct text writes use a separate recovery-preserving replace path.
func _replace_file(tmp_path: String, dst_path: String) -> bool:
	var staged_path := _copy_stale_path(dst_path)
	if not _os_has_feature_hook.call("windows") or not FileAccess.file_exists(dst_path):
		if _rename_hook.call(tmp_path, dst_path) != OK:
			return false
		# A staged file left by an earlier double failure is superseded
		# here, not kept: every route to this replace is an explicit
		# backup/restore action that replaces this destination's bytes
		# on purpose, which is exactly what the staged ones were kept
		# for until now (issue #534 review).
		_remove_if_exists(staged_path)
		_remove_staging_variants_for(staged_path)
		return true
	# A staged file left by a previous double failure is superseded by
	# this explicit backup/restore action, which is replacing this
	# destination's bytes on purpose (same rule as the plain branch).
	# Variants go too: keeping an older ".old.write-" sibling would let
	# recovery rank it above the plain sibling staged below on a
	# modification-time tie (issue #618 review).
	_remove_if_exists(staged_path)
	_remove_staging_variants_for(staged_path)
	if _rename_hook.call(dst_path, staged_path) != OK:
		return false
	if _rename_hook.call(tmp_path, dst_path) != OK:
		# Best-effort restore of the staged destination. If even that
		# fails, the old bytes survive in the staged file until the next
		# explicit copy for this destination supersedes them.
		_rename_hook.call(staged_path, dst_path)
		return false
	_remove_if_exists(staged_path)
	return true

# Writes `content` to a fresh file at `tmp_path` — the seam behind
# _copy_write_hook so tests can simulate partial or failed writes
# (issue #526). flush() before close is belt-and-braces: close flushes too,
# but flush surfaces the intent of "bytes are on the OS before rename".
func _copy_write_impl(tmp_path: String, content: String) -> bool:
	var remove_result := DirAccess.remove_absolute(ProjectSettings.globalize_path(tmp_path))
	if remove_result != OK and FileAccess.file_exists(tmp_path):
		return false
	var dst := FileAccess.open(tmp_path, FileAccess.WRITE)
	if not dst:
		return false
	var stored := dst.store_string(content)
	dst.flush()
	# flush() is void in Godot 4; get_error() is how a disk-full write
	# actually surfaces. Checked before close so the error state from the
	# flush is captured.
	var err := dst.get_error()
	dst.close()
	return stored and err == OK

# The temp file lives next to the destination (same filesystem, so the
# rename never crosses devices) and is named ".tmp_<dst name>", so a
# leftover from a crash can never match BACKUP_PREFIX and pollute
# list_backups()/restore_backup() (issue #526).
static func _copy_tmp_path(dst_path: String) -> String:
	var file_name := dst_path.get_file()
	if dst_path.begins_with("user://"):
		# Keep the destination's own directory (a temp file must share its
		# filesystem for the rename); only the file name gets the prefix.
		var dir := dst_path.trim_prefix("user://").get_base_dir()
		if dir == "" or dir == ".":
			return "user://.tmp_%s" % file_name
		return "user://%s/.tmp_%s" % [dir, file_name]
	return dst_path.get_base_dir().path_join(".tmp_%s" % file_name)

# The staged-aside sibling _replace_file() parks the destination in on
# Windows: the temp name plus ".old" (".tmp_<dst>.old"). Dot-prefixed like
# the temp, it can never match BACKUP_PREFIX. A later copy for the same
# destination removes it, so it never outlives an explicit re-target of
# that destination; for a backup destination (unique per-second timestamp
# plus counter) that may be no time soon, so it can linger. A startup
# sweep is deliberately out of scope: it risks deleting a live crash-era
# staged file (issue #534 review).
static func _copy_stale_path(dst_path: String) -> String:
	return _copy_tmp_path(dst_path) + ".old"

# Instance method (not static) so the _rename_hook default can bind it with
# Callable(self, ...) exactly like the other hooks above.
func _rename_file(from_path: String, to_path: String) -> Error:
	return DirAccess.rename_absolute(
		ProjectSettings.globalize_path(from_path),
		ProjectSettings.globalize_path(to_path))

static func _remove_if_exists(path: String) -> bool:
	if not FileAccess.file_exists(path):
		return true
	return DirAccess.remove_absolute(ProjectSettings.globalize_path(path)) == OK

func _remove_file_impl(path: String) -> bool:
	return _remove_if_exists(path)

## True when a save exists that a destructive reset would overwrite: the save
## file on desktop, a present payload on web. A web payload that exists but
## cannot be parsed counts as live too — the reset gate then blocks instead of
## overwriting data that may still be recoverable (PR #599 review). backup_save()
## returns "" both when there is nothing to back up and when the snapshot
## fails, so callers that must not erase a live colony check this before the
## copy; the backup paths gate on this same predicate (issue #594), and
## main.gd's restore-failure recovery gates on it too (issue #595 review).
func has_live_save() -> bool:
	if use_local_storage:
		return not _web_save_payload_absent(_local_storage_reader.call(SAVE_KEY))
	return FileAccess.file_exists(SAVE_PATH)

## Web presence test for has_live_save(): the reader's {} / null / "" / "null"
## readings mean absent; a raw String is a payload that exists but cannot be
## parsed and still blocks a reset (PR #599 review). Any other non-null
## reading is a present payload too.
static func _web_save_payload_absent(payload: Variant) -> bool:
	if payload == null:
		return true
	if payload is Dictionary:
		return payload.is_empty()
	if payload is String:
		var raw := String(payload)
		return raw.is_empty() or raw == "null"
	return false

## Identity of the live save: "" when no live save exists, else a value that
## changes with the save's content. The gate's changed-save checks compare
## this against what the slot held before the backup. Desktop: MD5 of the
## save file — "" also for a file that exists but cannot be read, which
## still differs from any readable replacement. Web: the payload itself, raw
## String when it cannot be parsed.
func live_save_fingerprint() -> String:
	if use_local_storage:
		var payload: Variant = _local_storage_reader.call(SAVE_KEY)
		if _web_save_payload_absent(payload):
			return ""
		return payload if payload is String else JSON.stringify(payload)
	if not FileAccess.file_exists(SAVE_PATH):
		return ""
	return FileAccess.get_md5(SAVE_PATH)

## Identity the #601 Delete Save confirmation binds to: verifiable even when
## the file's contents cannot be read, so an unreadable save is still a safe
## in-app delete instead of a manual-removal lockout (PR #599 review).
## Desktop: "md5:"+MD5 while readable, else "stat:"+size+mtime, which a
## directory listing reports without opening the file. Web: the fingerprint.
func live_save_identity() -> String:
	if use_local_storage:
		return live_save_fingerprint()
	return _save_identity_at(SAVE_PATH)

static func _save_identity_at(path: String) -> String:
	if not FileAccess.file_exists(path):
		return ""
	var md5 := FileAccess.get_md5(path)
	if not md5.is_empty():
		return "md5:" + md5
	var size := FileAccess.get_size(path)
	var mtime := FileAccess.get_modified_time(path)
	if size < 0 and mtime == 0:
		return ""
	return "stat:%d:%d" % [size, mtime]

func backup_save() -> String:
	"""Create a timestamped backup of the current save.
	Returns the backup path (desktop) or localStorage key (web) on success,
	empty string on failure. Prunes oldest backups so only the most recent
	MAX_BACKUPS are kept.

	Returns "" (not a stale path) when the freshly created snapshot was
	itself pruned. The sort tiebreak fix in _sorted_backup_names keeps the
	newest snapshot inside the cap, but we still verify the file is on
	disk before claiming it as success — restore_backup() trusts the
	returned path (issue #411)."""
	if not _acquire_save_lock_for_write():
		return ""
	var backup_path := _backup_save_locked()
	release_save_lock()
	return backup_path

func _backup_save_locked() -> String:
	if use_local_storage:
		return _backup_save_local_storage()
	if not has_live_save():
		return ""
	var backup_path := "user://%s" % _backup_filename()
	var ok := _copy_file(SAVE_PATH, backup_path)
	if ok:
		_prune_old_backups()
		if not FileAccess.file_exists(backup_path):
			return ""
	return backup_path if ok else ""

func _backup_save_local_storage() -> String:
	if not has_live_save():
		return ""
	var current := _read_storage_payload(SAVE_KEY)
	if current.is_empty():
		# Present-but-unparseable payload: nothing valid to snapshot, so the
		# gate blocks instead of resetting over recoverable data (#594).
		return ""
	var backups := _load_web_backups()
	var backup_key := _backup_filename()
	backups[backup_key] = current
	# Prune the candidate BEFORE writing — the BACKUP_STORAGE_KEY value
	# is one aggregated JSON payload, so writing the full
	# MAX_BACKUPS+1 set first and then pruning would briefly require
	# storage for MAX_BACKUPS+1 entries. If the browser's remaining
	# capacity only fits the intended MAX_BACKUPS retained set, the
	# old write-before-prune order failed before any pruning happened
	# and the New Game caller reset the colony with no recoverable
	# backup (issue #421).
	backups = _prune_backups_in_memory(backups)
	if not _store_web_backups(backups):
		# The final retained payload did not fit either. Do not delete
		# stored backups first to make space — preserve the previously
		# stored backups unchanged (issue #421).
		return ""
	# Same defensive check as backup_save() — see issue #411.
	if not _load_web_backups().has(backup_key):
		return ""
	return backup_key

func _load_web_backups() -> Dictionary:
	return _read_storage_payload(BACKUP_STORAGE_KEY)

func _store_web_backups(backups: Dictionary) -> bool:
	return bool(_local_storage_writer.call(BACKUP_STORAGE_KEY, JSON.stringify(backups)))

# Parses a backup filename into its timestamp and counter parts. The
# counter is exposed as an int so the sort comparator can order equal-
# timestamp backups numerically (issue #411) — `_10.save` correctly
# sorts after `_9.save` even when both share a second-resolution
# timestamp. Tolerates both "user://" prefixed paths and bare filenames
# (the web/localStorage branch uses the same name as a localStorage key,
# without the .save suffix sometimes appearing in legacy entries).
static func parse_backup_name(name: String) -> Dictionary:
	var stripped := String(name)
	if stripped.begins_with("user://"):
		stripped = stripped.substr("user://".length())
	if stripped.begins_with(BACKUP_PREFIX):
		stripped = stripped.substr(BACKUP_PREFIX.length())
	var base := stripped.get_basename()
	var underscore_idx := base.rfind("_")
	if underscore_idx < 0:
		return {"ts": base, "counter": 0}
	var ts := base.substr(0, underscore_idx)
	var counter_str := base.substr(underscore_idx + 1)
	var counter := 0
	if counter_str.is_valid_int():
		counter = int(counter_str)
	return {"ts": ts, "counter": counter}

func _sorted_backup_names(names: Array) -> Array[String]:
	var sorted_names := [] as Array[String]
	for name in names:
		sorted_names.append(String(name))
	# Sort newest-first: higher timestamp first, then within the same
	# timestamp a higher counter is newer (numeric, not lex). Without the
	# numeric tiebreak, the unpadded counter `_10.save` sorts AFTER
	# `_1.save` (since "1" < "0" at the second character), which caused
	# backups to be pruned in the wrong order — inserting counter 10 into
	# a same-second set of 1..9 evicted the newly created snapshot
	# instead of the oldest one (issue #411).
	sorted_names.sort_custom(func(a: String, b: String) -> bool:
		var pa := parse_backup_name(a)
		var pb := parse_backup_name(b)
		if pa.ts != pb.ts:
			return String(pa.ts) > String(pb.ts)
		return int(pa.counter) > int(pb.counter)
	)
	return sorted_names

func _prune_old_backups() -> void:
	"""Delete oldest backups beyond MAX_BACKUPS. list_backups() is newest-first."""
	if use_local_storage:
		var backups := _load_web_backups()
		var pruned := _prune_backups_in_memory(backups)
		if pruned.size() == backups.size():
			return
		_store_web_backups(pruned)
		return
	var backups := list_backups()
	if backups.size() <= MAX_BACKUPS:
		return
	for old_path in backups.slice(MAX_BACKUPS):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(String(old_path)))

# Returns a copy of `backups` trimmed to at most MAX_BACKUPS entries
# using the same newest-first numeric ordering the public list/prune
# logic uses (issue #411). The web backup write path calls this BEFORE
# writing BACKUP_STORAGE_KEY so the on-disk payload never has to store
# more than MAX_BACKUPS entries — see issue #421.
func _prune_backups_in_memory(backups: Dictionary) -> Dictionary:
	var names := _sorted_backup_names(backups.keys())
	if names.size() <= MAX_BACKUPS:
		return backups
	for old_name in names.slice(MAX_BACKUPS):
		backups.erase(old_name)
	return backups

func list_backups() -> Array[String]:
	"""Return sorted (newest-first) list of backup paths (desktop) or keys (web)."""
	if use_local_storage:
		return _sorted_backup_names(_load_web_backups().keys())
	var names: Array = []
	var dir := DirAccess.open("user://")
	if not dir:
		return [] as Array[String]
	dir.list_dir_begin()
	var file_name := dir.get_next()
	while file_name != "":
		if file_name.begins_with(BACKUP_PREFIX):
			names.append("user://%s" % file_name)
		file_name = dir.get_next()
	dir.list_dir_end()
	return _sorted_backup_names(names)

func restore_backup(path: String = "") -> String:
	"""Restore from a backup, keeping the overwrite undoable (issues #525, #595).

	`path` selects a specific backup from list_backups(); an empty path
	restores the latest. Before the live save is overwritten it is captured
	into a staging slot, and only a restore whose write actually landed
	promotes that capture into the dedicated undo slot. A restore can then
	be undone with undo_restore_backup() without the snapshot displacing
	the newest entry of list_backups(), and — issue #595 — a restore whose
	live-save replacement FAILS leaves the previous undo snapshot exactly
	as it was instead of burying it under the new capture, and keeps the
	capture it wrote in the staging slot so the pre-restore save stays
	recoverable even when the replacement lost the live save. If that
	capture replaced a kept promotion-failure capture, the kept capture
	moves into an empty undo slot instead of being written back over the
	failed restore's capture (issue #595 review). A second
	successful restore overwrites the undo slot, so only the most recent
	restore is undoable. A restore that would overwrite a capture the
	sidecar designates in the staging slot preserves that capture in the
	undo slot first, so the earlier restore stays undoable (issue #618
	review). A restore that lands but cannot promote keeps its capture in
	the staging slot and still arms the revert flag, so a restored save
	the load gates reject reverts through the same fallback as Undo
	Restore (issue #525).

	A live save that cannot even be staged aborts the restore — overwriting
	progress with no way back is exactly what this flow promises not to do.
	With no live save there is nothing to lose, so the restore proceeds
	(clear_game + restore recovery, issue #404).
	Returns the restored backup path/key on success, empty string on
	failure."""
	if not _acquire_save_lock_for_write():
		return ""
	var restored := _restore_backup_locked(path)
	if not restored.is_empty():
		_bind_current_save_identity()
		if restore_is_pending():
			_set_restore_identity(_save_identity, _restore_capture_field_to_keep())
	release_save_lock()
	return restored

func _restore_backup_locked(path: String = "") -> String:
	var backups := list_backups()
	if backups.is_empty():
		return ""
	var source := ""
	if path.is_empty():
		source = backups[0]
	elif backups.has(path):
		# Only known backups are restorable, so a stale or hand-typed
		# path cannot clobber the live save.
		source = path
	if source.is_empty():
		return ""
	# Stage the pre-restore capture before anything can clobber it, but do
	# not touch the undo slot yet (issue #595). A live save that will not
	# stage aborts the restore before touching the live save (same
	# preserve-on-failure bias as issue #421); no live save means there is
	# nothing to lose, so the restore proceeds unarmed.
	# Read any capture already sitting in the staging slot before this
	# restore overwrites it: a kept promotion-failure capture is the only
	# copy of the replaced save, so a restore that later fails must put it
	# back rather than discard it (issue #595 review).
	var kept_stage := _read_stage_payload()
	# Load the replacement before staging so the restore identity metadata can
	# name it BEFORE the live save is touched: while a capture slot remains,
	# the sidecar must identify the live save that capture applies over at
	# every interruption point, and a crash after the live replacement but
	# before a later metadata update would otherwise strand the capture
	# (issue #618 review). restore_backup()'s post-restore update re-affirms
	# the identity from the live file itself.
	var payload: Variant = null
	var replacement_identity := ""
	if use_local_storage:
		var payloads := _load_web_backups()
		payload = payloads.get(source, {})
		if payload is Dictionary and not (payload as Dictionary).is_empty():
			replacement_identity = JSON.stringify(payload)
	else:
		replacement_identity = _save_identity_at(source)
	var staged := false
	var staged_json := ""
	if use_local_storage:
		# The production reader hands back a Dictionary or the raw String of
		# an unparseable payload; a present-but-unparseable one is captured as
		# wrapped raw text so the restore never overwrites recoverable data
		# with no undo copy (PR #599 review). Any other read stays unarmed,
		# matching the old {} degradation (#525 review).
		var live: Variant = _local_storage_reader.call(SAVE_KEY)
		if live is String:
			staged_json = JSON.stringify({UNDO_RAW_PAYLOAD_KEY: String(live)})
		elif live is Dictionary and not (live as Dictionary).is_empty():
			staged_json = JSON.stringify(live)
		if not staged_json.is_empty():
			# A capture the sidecar designates here must survive this
			# restore's staging overwrite (issue #618 review).
			if not _preserve_designated_stage_capture():
				return ""
			staged = bool(_local_storage_writer.call(UNDO_STAGE_KEY, staged_json))
			if not staged:
				return ""
	elif FileAccess.file_exists(SAVE_PATH):
		# Same preservation guarantee as the web branch (issue #618 review).
		if not _preserve_designated_stage_capture():
			return ""
		staged = _copy_file(SAVE_PATH, UNDO_STAGE_PATH)
		if not staged:
			return ""
	var designation_durable := true
	if staged:
		# Abort before the replacement unless the recovery metadata is
		# durable (issue #618 review).
		designation_durable = _set_restore_identity(replacement_identity, "stage")
	var restored := ""
	if designation_durable:
		if use_local_storage:
			if payload is Dictionary and not (payload as Dictionary).is_empty():
				if bool(_local_storage_writer.call(SAVE_KEY, JSON.stringify(payload))):
					restored = source
		elif _copy_file(String(source), SAVE_PATH):
			restored = String(source)
	if restored.is_empty():
		# The failed restore has not earned the undo slot, but its staging
		# capture is the pre-restore save and stays put — a replace
		# double-failure can leave the live save only in the .old sibling,
		# and then this capture is its only in-app copy (issue #595 review).
		# If this restore's staging write replaced a kept promotion-failure
		# capture, the kept one moves into the undo slot — empty in the
		# shape that produces a kept capture, since the promotion failure
		# cleared it — so it survives in-app without the failed restore
		# replacing or removing the previous undo snapshot (issue #595). An
		# occupied undo slot wins instead and the kept capture is lost with
		# no copy surviving anywhere: the successful staging write already
		# replaced its bytes and _replace_file() removes the staged sibling
		# it moved aside. The move is additive — this restore's capture
		# stays in the staging slot either way — so a failed move costs only
		# the kept capture, never the newest colony.
		if staged and not kept_stage.is_empty() and _undo_slot_empty():
			_write_undo_payload(kept_stage)
		_restore_pending = false
		if designation_durable:
			# No capture designation: the failed restore's own staging capture
			# duplicates the live save and is the reapply recovery copy, while
			# undo keeps the legacy preference for the previous snapshot in the
			# undo slot (issue #595, issue #618 review).
			_set_restore_identity(live_save_identity())
		# else: the designation write failed; a rewrite would fail again and
		# risk removing a sidecar tie still accurate for the untouched save.
		return ""
	# Only a restore that landed AND published the pre-restore capture can
	# be reverted; a no-live-save restore arms nothing. A landed restore
	# that arms nothing — a promotion that failed after the restore wrote —
	# also drops any pre-existing slot, so a stale snapshot from an earlier
	# flow can never survive into a later restore (issue #525). The staging
	# slot is dropped only for a capture this restore wrote: the promoted
	# one is consumed here, and a restore that captured nothing must never
	# drop a slot another restore kept (issue #595 review).
	var armed := false
	if staged:
		if use_local_storage:
			armed = bool(_local_storage_writer.call(UNDO_SAVE_KEY, staged_json))
		else:
			armed = _copy_file(UNDO_STAGE_PATH, UNDO_SAVE_PATH)
	if armed:
		# The undo slot now holds the capture: re-designate the sidecar
		# before the staging slot goes, so an interruption between the two
		# still names a slot that holds the capture (issue #618 review).
		if _set_restore_identity(replacement_identity, "undo"):
			_discard_undo_staging()
		# else: keep the staging capture and the prior "stage" designation
		# so the promoted capture stays recoverable across a restart.
	if not armed:
		# A failed promotion keeps the staged capture: after the landed
		# restore it is the only copy of the replaced save, and
		# has_restore_undo()/undo_restore_backup() fall back to it so
		# Undo Restore recovers it in-app until the next restore
		# supersedes it or clear_restore_undo() drops it with the colony.
		_clear_undo_slot()
		if not staged:
			# Nothing was captured, so no identity stays armed: drop the
			# stale sidecar rather than let an older capture match it.
			_restore_metadata_invalid = not _remove_restore_identity_metadata()
	# A landed restore arms the revert flag when it published a capture —
	# promoted into the undo slot, or kept in the staging slot after a
	# failed promotion — because undo_restore_backup() reaches both, so
	# the load gates can still revert a restored save they reject (issue
	# #525). A restore that had no live save to capture arms nothing.
	_restore_pending = staged
	return restored

## Copies the current live save into the undo slot. Returns the slot
## path/key on success, empty string when there is no live save or the
## write failed.
func snapshot_for_restore() -> String:
	if not _acquire_save_lock_for_write():
		return ""
	var snapshot := _snapshot_for_restore_locked()
	if not snapshot.is_empty():
		_set_restore_identity(live_save_identity(), "undo")
	release_save_lock()
	return snapshot

func _snapshot_for_restore_locked() -> String:
	return String(_snapshot_live_save().snapshot)

## Live-save probe behind snapshot_for_restore(): {found: whether a live
## save exists, snapshot: the undo slot path/key when the capture
## succeeded, else ""}. restore_backup() stages through UNDO_STAGE_*
## instead so a failed replace cannot displace the previous snapshot
## (issue #595).
func _snapshot_live_save() -> Dictionary:
	if use_local_storage:
		var stored := _read_storage_payload(SAVE_KEY)
		if stored.is_empty():
			return {"found": false, "snapshot": ""}
		var ok := bool(_local_storage_writer.call(UNDO_SAVE_KEY, JSON.stringify(stored)))
		return {"found": true, "snapshot": UNDO_SAVE_KEY if ok else ""}
	if not FileAccess.file_exists(SAVE_PATH):
		return {"found": false, "snapshot": ""}
	return {"found": true, "snapshot": UNDO_SAVE_PATH if _copy_file(SAVE_PATH, UNDO_SAVE_PATH) else ""}

func has_restore_undo() -> bool:
	"""Whether a pre-restore snapshot is available: in the undo slot, or
	in the staging slot when a failed promotion or failed restore kept a
	capture there (issue #595)."""
	if use_local_storage:
		return not _read_storage_payload(UNDO_SAVE_KEY).is_empty() \
			or not _read_storage_payload(UNDO_STAGE_KEY).is_empty()
	return FileAccess.file_exists(UNDO_SAVE_PATH) or FileAccess.file_exists(UNDO_STAGE_PATH)

## Copies the pre-restore snapshot back over the live save, undoing the
## most recent restore. The snapshot is consumed: a second undo finds no
## slot and returns empty rather than re-applying stale data. Returns the
## consumed slot path/key on success, empty string when there is no
## snapshot or the write fails.
##
## The capture slot comes from the sidecar's designation when it carries
## one; a sidecar without one prefers the undo slot and falls back to the
## staging slot, which holds a snapshot when a failed promotion or failed
## restore kept one (issue #595) — the in-app recovery path for the save
## that restore replaced. A kept capture survives a restart and is consumed
## on apply, so it can be offered again after a crash but never applied
## twice; the in-memory revert flag gates only the automatic load-gate
## revert, not this API. Production caller: main.gd's load-gate revert
## (flag-gated). main.gd's restore-failure recovery uses
## reapply_failed_restore_capture() instead: it must re-apply the failed
## restore's own staging capture rather than prefer an older undo slot
## (issue #595 review).
##
## This only rewrites the disk/storage side. A session with a running
## in-memory colony must reload the save afterwards (or exit), or its next
## persist overwrites the undo (issue #525).
func _restore_slot_present(slot: String) -> bool:
	if use_local_storage:
		return not _web_save_payload_absent(_local_storage_reader.call(slot))
	return FileAccess.file_exists(slot)

## The capture slot undo_restore_backup() applies. The sidecar's capture
## field is authoritative when present: an interrupted restore leaves its
## capture in the staging slot even when an older undo slot exists, and
## applying the older slot would roll the live save back further than the
## interruption warranted (issue #618 review). A designated slot that is
## gone refuses instead of falling through to the other slot. A sidecar
## without a designation (legacy, or missing) keeps the undo-then-staging
## preference.
func _restore_undo_slot(for_reapply: bool = false) -> String:
	var undo_slot := UNDO_SAVE_KEY if use_local_storage else UNDO_SAVE_PATH
	var stage_slot := UNDO_STAGE_KEY if use_local_storage else UNDO_STAGE_PATH
	if for_reapply:
		return stage_slot if _restore_slot_present(stage_slot) else ""
	var capture := _restore_sidecar_capture_slot()
	if capture == "undo":
		return undo_slot if _restore_slot_present(undo_slot) else ""
	if capture == "stage":
		return stage_slot if _restore_slot_present(stage_slot) else ""
	if _restore_slot_present(undo_slot):
		return undo_slot
	if _restore_slot_present(stage_slot):
		return stage_slot
	return ""

func _restore_capture_identity(slot: String) -> String:
	if slot.is_empty():
		return ""
	if use_local_storage:
		var payload: Variant = _local_storage_reader.call(slot)
		if _web_save_payload_absent(payload):
			return ""
		if payload is Dictionary and payload.size() == 1 \
				and payload.has(UNDO_RAW_PAYLOAD_KEY) \
				and payload[UNDO_RAW_PAYLOAD_KEY] is String:
			return String(payload[UNDO_RAW_PAYLOAD_KEY])
		return payload if payload is String else JSON.stringify(payload)
	return _save_identity_at(slot)

## Preserves the capture the sidecar designates in the staging slot before a
## restore's staging write would overwrite it (issue #618 review): while the
## sidecar designates the staging slot, that slot's bytes are the designated
## capture and must survive durably until a new durable designation exists. A
## real capture moves into the empty undo slot — byte-exactly on desktop — and
## the sidecar is re-designated there, so every interruption point still names
## a slot holding the capture. A capture duplicating the live save is the
## interrupted-restore shape whose staging write loses nothing. Returns false —
## abort the restore — when the capture cannot be preserved without replacing
## an occupied undo snapshot (issue #595 invariant) or the re-designation write
## fails; the failed write keeps the prior sidecar, still designating the
## intact staging capture, so aborting is safe.
func _preserve_designated_stage_capture() -> bool:
	if _restore_sidecar_capture_slot() != "stage":
		return true
	var stage_slot := UNDO_STAGE_KEY if use_local_storage else UNDO_STAGE_PATH
	if not _restore_slot_present(stage_slot):
		return true
	if _restore_capture_identity(stage_slot) == live_save_identity():
		return true
	var undo_slot := UNDO_SAVE_KEY if use_local_storage else UNDO_SAVE_PATH
	if _restore_slot_present(undo_slot):
		# An occupied undo snapshot is never replaced (issue #595); the same
		# capture already there needs no copy.
		if _restore_capture_identity(undo_slot) != _restore_capture_identity(stage_slot):
			return false
	elif use_local_storage:
		var raw: Variant = _local_storage_reader.call(UNDO_STAGE_KEY)
		if _web_save_payload_absent(raw):
			return false
		if not bool(_local_storage_writer.call(undo_slot, raw if raw is String else JSON.stringify(raw))):
			return false
	elif not _copy_file(stage_slot, undo_slot):
		return false
	var metadata := _read_restore_identity_metadata()
	return _set_restore_identity(String(metadata.get("identity", "")), "undo")

func _restore_metadata_present() -> bool:
	if use_local_storage:
		return not _web_save_payload_absent(_local_storage_reader.call(UNDO_IDENTITY_KEY))
	return FileAccess.file_exists(UNDO_IDENTITY_PATH)

func _restore_identity_changed(source: String = "", allow_missing_live: bool = false) -> bool:
	if source.is_empty() or not has_restore_undo():
		return false
	var metadata := _read_restore_identity_metadata()
	var metadata_present := _restore_metadata_present()
	if _restore_metadata_invalid:
		return true
	var expected_live := ""
	var capture_identity := _restore_capture_identity(source)
	if metadata_present:
		if metadata.is_empty() or not metadata.has("identity") \
				or not (metadata["identity"] is String):
			return true
		expected_live = String(metadata["identity"])
	else:
		expected_live = capture_identity
		if expected_live.is_empty():
			return true
	if not has_live_save():
		return not allow_missing_live
	var current_identity := live_save_identity()
	if current_identity.is_empty():
		return true
	if current_identity == expected_live:
		return false
	# The capture duplicates the live save: an interrupted restore never
	# replaced the live save, or an interrupted undo copy already landed and
	# only cleanup is missing. Completing the capture then rewrites identical
	# bytes, so refusing it would strand a recoverable capture (issue #618
	# review). A capture that differs from both names stays refused.
	return capture_identity.is_empty() or current_identity != capture_identity

func _rewrite_restore_identity_metadata(kept: Dictionary) -> void:
	if kept.is_empty():
		return
	_set_restore_identity(String(kept["identity"]), String(kept.get("capture", "")))

func undo_restore_backup() -> String:
	if not _acquire_save_lock_for_write():
		return ""
	var source := _undo_capture_source(false)
	if source.is_empty():
		release_save_lock()
		return ""
	var slot := _undo_capture_copy_back(source)
	if slot.is_empty():
		release_save_lock()
		return ""
	_restore_pending = false
	_bind_current_save_identity()
	release_save_lock()
	return slot

## The capture source the copy-back may apply, or "" when the identity gate
## refuses. With the sidecar present the identity check decides. Without it,
## an interrupted undo's transaction marker may re-target the capture slot
## the interrupted undo selected — slot preference alone cannot recover
## that, because the sidecar that made the designation authoritative is
## gone (issue #618 review).
func _undo_capture_source(reapply: bool) -> String:
	var stage_slot := UNDO_STAGE_KEY if use_local_storage else UNDO_STAGE_PATH
	var source := _restore_undo_slot(reapply)
	if _restore_metadata_present():
		return "" if _restore_identity_changed(source, reapply or (source == stage_slot)) else source
	var marker := _read_undo_txn_marker()
	if _undo_txn_marker_allows(marker):
		var designator := String(marker.get("capture_slot", ""))
		# A reapply must never consume the undo slot, so it only honors a
		# marker naming the staging slot.
		if not reapply or designator == "stage":
			return _undo_txn_capture_slot(designator)
	return "" if _restore_identity_changed(source, reapply or (source == stage_slot)) else source

## Runs the undo copy-back as a crash-recoverable transaction (issue #618
## review): write the transaction marker, drop the sidecar, copy the capture
## over the live save, consume the slot, drop the marker. A sidecar drop
## failure aborts before the copy and consumes no slot; a copy failure
## rewrites the sidecar for a retry, or keeps the marker when there is no
## sidecar left to rewrite; a process that dies after the drop but before
## the copy leaves the marker for a fresh instance to complete. Returns the
## consumed slot on success, "" on failure.
func _undo_capture_copy_back(source: String) -> String:
	if source.is_empty():
		return ""
	var kept_metadata := _read_restore_identity_metadata()
	var expected_identity := String(kept_metadata.get("identity", ""))
	if expected_identity.is_empty():
		expected_identity = String(_read_undo_txn_marker().get("expected_identity", ""))
	if not _write_undo_txn_marker(expected_identity, _undo_txn_slot_designator(source)):
		return ""
	_restore_metadata_invalid = not _remove_restore_identity_metadata()
	if _restore_metadata_invalid:
		_remove_undo_txn_marker()
		return ""
	var slot := _copy_capture_over_live_save(source)
	if slot.is_empty():
		if kept_metadata.is_empty():
			# A marker-recovery retry failed again: the marker stays so the
			# next attempt can finish the interrupted undo.
			return ""
		_rewrite_restore_identity_metadata(kept_metadata)
		if not _restore_metadata_invalid:
			_remove_undo_txn_marker()
		return ""
	_remove_undo_txn_marker()
	return slot

## Copies a capture slot over the live save and consumes the slot. Returns
## the slot on success, "" when the slot holds no capture or the write
## fails.
func _copy_capture_over_live_save(source: String) -> String:
	if use_local_storage:
		var payload := _read_storage_payload(source)
		if payload.is_empty():
			return ""
		if not bool(_local_storage_writer.call(SAVE_KEY, _undo_payload_text(payload))):
			return ""
		_local_storage_remover.call(source)
		return source
	if not _restore_slot_present(source):
		return ""
	if not _copy_file(source, SAVE_PATH):
		return ""
	DirAccess.remove_absolute(ProjectSettings.globalize_path(source))
	return source

## Writes the undo copy-back transaction marker: the live identity the
## interrupted undo expected and the capture slot it selected. A failed
## rewrite keeps a prior marker: the desktop branch restores the bytes a
## Windows double-rename failure would otherwise strand (issue #618 review).
func _write_undo_txn_marker(expected_identity: String, capture_slot: String) -> bool:
	var payload := JSON.stringify({
		"expected_identity": expected_identity,
		"capture_slot": capture_slot,
	})
	if use_local_storage:
		return bool(_local_storage_writer.call(UNDO_TXN_KEY, payload))
	return _write_text_file_preserving_previous(UNDO_TXN_PATH, payload)

func _read_undo_txn_marker() -> Dictionary:
	if use_local_storage:
		return _read_storage_payload(UNDO_TXN_KEY)
	var parsed: Variant = _read_json_file(UNDO_TXN_PATH)
	return parsed if parsed is Dictionary else {}

func _remove_undo_txn_marker() -> void:
	if use_local_storage:
		_local_storage_remover.call(UNDO_TXN_KEY)
		return
	_remove_if_exists(UNDO_TXN_PATH)

## The capture slot a designator names, or "" for an unknown designator.
func _undo_txn_capture_slot(designator: String) -> String:
	if use_local_storage:
		if designator == "undo":
			return UNDO_SAVE_KEY
		if designator == "stage":
			return UNDO_STAGE_KEY
		return ""
	if designator == "undo":
		return UNDO_SAVE_PATH
	if designator == "stage":
		return UNDO_STAGE_PATH
	return ""

func _undo_txn_slot_designator(slot: String) -> String:
	if use_local_storage:
		if slot == UNDO_SAVE_KEY:
			return "undo"
		if slot == UNDO_STAGE_KEY:
			return "stage"
		return ""
	if slot == UNDO_SAVE_PATH:
		return "undo"
	if slot == UNDO_STAGE_PATH:
		return "stage"
	return ""

## Whether an interrupted undo's transaction marker names a capture a fresh
## instance can still complete: the marker's slot holds a capture, and the
## live save is either still the identity the undo expected (the copy never
## landed) or already the capture's own identity (the copy landed and only
## cleanup is missing) (issue #618 review).
func _undo_txn_marker_allows(marker: Dictionary) -> bool:
	if _restore_metadata_invalid:
		return false
	if marker.is_empty():
		return false
	var slot := _undo_txn_capture_slot(String(marker.get("capture_slot", "")))
	if slot.is_empty() or not _restore_slot_present(slot):
		return false
	if not has_live_save():
		return false
	var current_identity := live_save_identity()
	if current_identity.is_empty():
		return false
	var expected_identity := String(marker.get("expected_identity", ""))
	if current_identity == expected_identity:
		return true
	return current_identity == _restore_capture_identity(slot)

func restore_is_pending() -> bool:
	return _restore_pending

func clear_restore_pending() -> void:
	_restore_pending = false

## Re-applies the capture a failed restore kept in the staging slot over the
## live save (issue #595 review). A replace double-failure can leave the live
## save only in the .old sibling; the failed restore's own staging capture —
## the pre-restore save — is then its only in-app copy, so main.gd's
## restore-failure recovery applies this instead of undo_restore_backup(),
## which prefers the undo slot: applying an older snapshot there would roll
## the live save back further than the failure warranted and consume the
## previous undo snapshot a failed restore must never remove. Consumes the
## staging slot and never touches the undo slot. Returns the slot path/key on
## success, empty string when the staging slot holds no capture or the write
## fails.
func reapply_failed_restore_capture() -> String:
	if not _acquire_save_lock_for_write():
		return ""
	var source := _undo_capture_source(true)
	if source.is_empty():
		release_save_lock()
		return ""
	var slot := _undo_capture_copy_back(source)
	if slot.is_empty():
		release_save_lock()
		return ""
	_bind_current_save_identity()
	release_save_lock()
	return slot

## Drops the restore undo slot (web key and desktop file) without touching
## the live save or the backup set. Callers that replace the colony with a
## fresh one (clear_game, main.gd::bootstrap_state's successful path) must
## call this so a stale pre-restore snapshot can never be applied over the
## next colony. A cancelled bootstrap preserves it for the replacement save
## (issue #525).
func clear_restore_undo() -> void:
	if not _acquire_save_lock_for_write():
		return
	_clear_restore_undo_locked()
	release_save_lock()

func _clear_restore_undo_locked() -> void:
	_clear_undo_slot()
	_discard_undo_staging()
	_remove_undo_txn_marker()
	_restore_metadata_invalid = not _remove_restore_identity_metadata()
	# The dropped recovery state also consumes its stranded siblings, so a
	# later startup never adopts bytes this removal superseded (issue #618
	# review).
	for destination: String in [UNDO_SAVE_PATH, UNDO_STAGE_PATH,
			UNDO_IDENTITY_PATH, UNDO_TXN_PATH]:
		_remove_recovery_strays_for(destination)

## Drops the undo slot without touching the live save or the identity
## sidecar: while a capture slot remains, the sidecar written when the
## capture was staged still names the live save it applies over, and
## clear_restore_undo() removes the sidecar explicitly with both slots.
func _clear_undo_slot() -> void:
	if use_local_storage:
		_local_storage_remover.call(UNDO_SAVE_KEY)
	if FileAccess.file_exists(UNDO_SAVE_PATH):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(UNDO_SAVE_PATH))

## Drops the pre-restore staging slot (issue #595) without touching the
## undo slot, the live save, or the identity sidecar: the promoted undo
## slot keeps the capture, so the sidecar stays armed until
## clear_restore_undo() drops both slots and the sidecar with the colony.
## restore_backup() calls it only once a promotion consumes the capture it
## wrote; a failed promotion or failed restore keeps the slot instead.
func _discard_undo_staging() -> void:
	if use_local_storage:
		_local_storage_remover.call(UNDO_STAGE_KEY)
	if FileAccess.file_exists(UNDO_STAGE_PATH):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(UNDO_STAGE_PATH))

## Reads the capture currently sitting in the staging slot, or {} when there
## is none. restore_backup() reads this BEFORE overwriting the slot, so a
## restore that later fails can move a kept promotion-failure capture into an
## empty undo slot instead of discarding it (issue #595 review).
func _read_stage_payload() -> Dictionary:
	if use_local_storage:
		return _read_storage_payload(UNDO_STAGE_KEY)
	var parsed: Variant = _read_json_file(UNDO_STAGE_PATH)
	return parsed if parsed is Dictionary else {}

## Text to write a slot capture back over SAVE_KEY: a wrapped raw capture
## (UNDO_RAW_PAYLOAD_KEY) re-applies its original unparseable text verbatim;
## anything else serializes normally (PR #599 review).
static func _undo_payload_text(payload: Dictionary) -> String:
	if payload.size() == 1 and payload.has(UNDO_RAW_PAYLOAD_KEY):
		return String(payload[UNDO_RAW_PAYLOAD_KEY])
	return JSON.stringify(payload)

## Writes a capture into the undo slot (issue #595 review): a kept
## promotion-failure capture a failed restore's staging write overwrote moves
## here, so the failed restore's own capture — the pre-restore save — stays
## in the staging slot as the in-app recovery copy. Only called when the undo
## slot is empty, so the move never replaces or removes a previous undo
## snapshot. Returns false when the write fails; the caller's staging capture
## is unaffected either way. On desktop the payload lands in a temp sibling
## that is renamed over the slot, so the slot is never left half-written.
func _write_undo_payload(payload: Dictionary) -> bool:
	if use_local_storage:
		return bool(_local_storage_writer.call(UNDO_SAVE_KEY, JSON.stringify(payload)))
	var tmp_path := _copy_tmp_path(UNDO_SAVE_PATH)
	if not bool(_copy_write_hook.call(tmp_path, JSON.stringify(payload))):
		return false
	if not _replace_file(tmp_path, UNDO_SAVE_PATH):
		_remove_if_exists(tmp_path)
		return false
	return true

## Whether the undo slot holds no capture (issue #595 review). A failed
## restore moves a kept promotion-failure capture into the slot only when it
## is empty, so an occupied undo snapshot is never replaced or removed.
func _undo_slot_empty() -> bool:
	if use_local_storage:
		return _read_storage_payload(UNDO_SAVE_KEY).is_empty()
	return not FileAccess.file_exists(UNDO_SAVE_PATH)

func validate_backup(backup: String) -> Dictionary:
	"""Read one listed backup (desktop path or web key) and run it through the
	same parse + schema-validate + migrate pipeline as load_game(), WITHOUT
	touching the live save. Returns the migrated save Dictionary, or {} when
	the payload is missing, unparsable, or schema-invalid. Issue #521 review
	round 2: the Restore UI calls this BEFORE restore_backup() overwrites the
	active save, so a corrupt backup can never destroy a good live save."""
	if backup.is_empty():
		return {}
	if use_local_storage:
		return _validate_and_apply_save(_load_web_backups().get(backup, {}))
	return _validate_and_apply_save(_read_json_file(backup))

# ── Settings persistence ────────────────────────────────────────────────────

# Persists user settings (dock anchor, tick speed, focus mode, zoom, etc.)
# and returns whether the write actually landed. Previously this swallowed
# the writer's bool on both the web and desktop paths, so a quota/security
# failure on the web branch (silent in the runtime, since JavaScriptBridge
# converts both successful undefined returns and thrown errors to null) or
# a disk-full/permission-denied on the desktop branch went unnoticed by
# callers. Returning the bool lets the caller in main.gd mirror the
# persist() retry-and-announce pattern (issue #409).
func save_settings(data: Dictionary) -> bool:
	if not _acquire_save_lock_for_write():
		return false
	var payload := JSON.stringify(data)
	var written := false
	if use_local_storage:
		written = bool(_local_storage_writer.call(SETTINGS_KEY, payload))
	else:
		written = _write_text_file(SETTINGS_PATH, payload)
	release_save_lock()
	return written

func load_settings() -> Dictionary:
	if use_local_storage:
		return _read_storage_payload(SETTINGS_KEY)
	var parsed: Variant = _read_json_file(SETTINGS_PATH)
	return parsed if parsed is Dictionary else {}
