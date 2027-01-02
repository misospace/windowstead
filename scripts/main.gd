extends Control
const Constants := preload("res://scripts/constants.gd")
const LayoutMath := preload("res://scripts/layout_math.gd")
const RotatingGoal := preload("res://scripts/rotating_goal.gd")
const GoalProgression := preload("res://scripts/goal_progression.gd")
const GoalReward := preload("res://scripts/goal_reward.gd")
const MilestoneManager := preload("res://scripts/milestone_manager.gd")
const ColonyStance := preload("res://scripts/colony_stance.gd")
const TileRender := preload("res://scripts/tile_render.gd")
const WorkerCapLogic := preload("res://scripts/worker_cap_logic.gd")
const WorkerRenderer := preload("res://scripts/worker_renderer.gd")
const ColonySim := preload("res://scripts/colony_sim.gd")
const DockTheme := preload("res://scripts/dock_theme.gd")


@onready var world_grid: GridContainer = %WorldGrid
@onready var world_overlay: Control = %WorldOverlay
@onready var resource_label: Label = %ResourceLabel
@onready var goal_label: Label = %GoalLabel
@onready var status_label: Label = %StatusLabel
@onready var activity_label: Label = %ActivityLabel
@onready var world_label: Label = %WorldLabel
@onready var root_box: BoxContainer = get_node("Backdrop/Margin/Root")
@onready var left_column: VBoxContainer = get_node("Backdrop/Margin/Root/Left")
@onready var world_panel: PanelContainer = get_node("Backdrop/Margin/Root/Left/WorldPanel")
@onready var sidebar_scroll: ScrollContainer = get_node("Backdrop/Margin/Root/SidebarScroll")
@onready var backdrop: Panel = get_node("Backdrop")
@onready var title_label: Label = get_node("Backdrop/Margin/Root/Left/Title")
@onready var subtitle_label: Label = get_node("Backdrop/Margin/Root/Left/Subtitle")
@onready var crew_list: VBoxContainer = %CrewList
@onready var crew_cap_info: Label = %CrewCapInfo
@onready var crew_food_info: Label = %CrewFoodInfo
@onready var recruit_button: Button = %RecruitButton
@onready var crew_warning: Label = %CrewWarning
@onready var event_log: RichTextLabel = %EventLog
@onready var gather_rank: Label = %GatherRank
@onready var haul_rank: Label = %HaulRank
@onready var build_rank: Label = %BuildRank
@onready var menu_button: Button = %HudMenuButton
@onready var menu_hint: Label = %HudHint
@onready var build_mode_button: Button = %BuildModeButton
@onready var build_preview_label: Label = %BuildPreviewLabel
@onready var menu_actions: VBoxContainer = %MenuActions
@onready var management_panels: VBoxContainer = %ManagementPanels
@onready var settings_panel: PanelContainer = %SettingsPanel
@onready var dock_side_option: OptionButton = %DockSideOption
@onready var tick_speed_slider: HSlider = %TickSpeedSlider
@onready var tick_speed_value: Label = %TickSpeedValue
@onready var hud_worker_cap: Label = %HudWorkerCap
@onready var hud_food_warning: Label = %HudFoodWarning
@onready var hud_goal_label: Label = %HudGoalLabel
@onready var event_drawer_label: Label = %EventDrawerLabel
@onready var event_drawer_panel: PanelContainer = %EventDrawerPanel
@onready var event_drawer_log: Label = %EventDrawerLog
@onready var focus_mode_btn: CheckButton = %FocusModeButton
@onready var zoom_label: Label = %ZoomLabel
@onready var zoom_slider: HSlider = %ZoomSlider

## The scene-free simulation core — owns `state` and all game logic.
var sim := ColonySim.new()
## Dock theme/style construction (issue #358) — owns the stylebox helpers and
## the cached button styles.
var dock_theme := DockTheme.new()

# ── Facade properties ─────────────────────────────────────────────────────────
# Legacy member names proxied onto the sim so tests and UI code keep their
# existing API while the sim/state stay the single source of truth.
var state: Dictionary:
	get:
		return sim.state
	set(value):
		sim.state = value
var grid_w: int:
	get:
		return sim.grid_w
	set(value):
		sim.grid_w = value
var grid_h: int:
	get:
		return sim.grid_h
	set(value):
		sim.grid_h = value
var stockpile_pos: Vector2i:
	get:
		return sim.stockpile_pos
	set(value):
		sim.stockpile_pos = value
var priority_order: Array[String]:
	get:
		return sim.priority_order
	set(value):
		sim.priority_order = value
var tick: int:
	get:
		return sim.tick()
var colony_stance: String:
	get:
		return sim.colony_stance()
	set(value):
		sim.state["colony_stance"] = value
var active_goal: Dictionary:
	get:
		var goal: Dictionary = sim.state.get("active_goal", {})
		return goal

var tile_views: Array[Dictionary] = []
var settings: Dictionary = {}
var prev_resources: Dictionary = {}
var tick_timer: Timer
var worker_texture_cache: Dictionary = {}
var pending_build_kind := ""
var hover_tile_index := -1
var drag_start_pos := Vector2i(-9999, -9999)
var edge_snap_cooldown := 0.0
const EDGE_SNAP_THRESHOLD := 40
# OptionButton item order for the dock-side dropdown; index ↔ anchor mapping.
const DOCK_OPTIONS := ["right", "left", "bottom"]
# Tick speed tiers indexed by the tick_speed setting.
const TICK_SPEEDS := [
	{"label": "Slow", "mult": 1.6},
	{"label": "Normal", "mult": 1.0},
	{"label": "Fast", "mult": 0.65},
]
# Persist at most every N ticks; explicit user actions and quit force a flush.
const PERSIST_INTERVAL_TICKS := 10
# Continuous settings widgets coalesce their disk writes; quit paths flush (issue #544).
const SETTINGS_SAVE_DEBOUNCE_SECONDS := 0.5
# A failed settle retries on a slower, bounded interval so a transient write
# error self-heals without a retry storm on a persistent one (issue #544 review).
const SETTINGS_SAVE_RETRY_SECONDS := 5.0
const SETTINGS_SAVE_MAX_RETRIES := 3
var _settings_save_timer: Timer
var _settings_save_pending := false
var _settings_save_retries_left := 0
var _settings_save_failure_announced := false
# Reassert the borderless/on-top/transparent window flags every N ticks.
const WINDOW_PIN_REASSERT_TICKS := 20
var _last_persist_tick := -PERSIST_INTERVAL_TICKS
var _persist_failure_announced := false
var anchor_family := "bottom"
var tile_size := Vector2i(56, 56)
var _last_usable_rect: Rect2i
var _dock_recheck_timer: float = 0.0
const DOCK_RECHECK_COOLDOWN := 0.5
var worker_overlay_nodes: Dictionary = {}
var startup_panel: PanelContainer
var startup_anchor_buttons: Dictionary = {}
var startup_restore_button: Button
var startup_delete_button: Button
var restore_backup_button: Button
var restore_confirm_panel: PanelContainer
var delete_confirm_panel: PanelContainer
var startup_selected_anchor := "bottom"
## Issue #601: Delete Save appears only after the #594 gate blocks a reset, never beside a normal flow.
var _delete_save_revealed := false
## The live-save identity the gate blocked on. The Delete confirmation deletes
## only that save; if the slot holds something else at confirm time (a
## replacement written while the dialog was open, say), it cancels instead
## (PR #599 review).
var _delete_save_identity := ""
const RESTORE_CONFIRM_UNBOUND := "\u0000restore-confirm-unbound"
var _restore_confirm_identity := RESTORE_CONFIRM_UNBOUND
var _restore_confirm_had_live := false
## The #594 gate has blocked a reset over a live save it could not back up.
## The in-memory colony stays loaded (it may hold progress the debounced save
## never reached), but persist() is latched off until the block ends — a reset
## proceeds, a load succeeds, or the save is confirmed deleted — so no quit
## flush can write it over the protected save (PR #599 review).
var _reset_gate_blocked := false
var _bootstrap_recovery_path := ""
var side_header_row: HBoxContainer
var side_button_row: HBoxContainer
var side_status_column: VBoxContainer
var bottom_header_row: HBoxContainer
var bottom_status_column: VBoxContainer
var bottom_button_row: HBoxContainer
var game_active := false
var event_drawer_visible := false

func _ready() -> void:
	get_tree().set_auto_accept_quit(false)
	sim.rng.randomize()
	# A Windows double-rename failure can strand the previous save (or a
	# recovery slot's capture) in a dot-prefixed sibling when the process dies
	# mid-replace; adopt it back before anything reads the save, or the
	# startup menu treats the colony as lost (issue #618 review).
	GameState.recover_stranded_staging_files()
	load_settings()
	configure_window()
	title_label.visible = false
	subtitle_label.visible = false
	activity_label.visible = false
	world_grid.columns = grid_w
	wire_controls()
	tick_timer = Timer.new()
	tick_timer.wait_time = tick_seconds_for_setting()
	tick_timer.autostart = true
	tick_timer.timeout.connect(_on_tick)
	add_child(tick_timer)
	update_menu_button_text()
	dock_theme.apply_theme(self)
	create_startup_menu()
	create_restore_confirm_panel()
	create_delete_confirm_panel()
	# Overlays are positioned on press; keep them centered when the dock's
	# geometry changes underneath them while one is open (issue #521 review).
	backdrop.resized.connect(_on_backdrop_resized)

	# Focus Mode and Zoom Controls (Issue #19) — widgets live in main.tscn.
	wire_settings_controls()
	position_startup_panel()
	show_startup_menu()

	# Register a window.onbeforeunload handler so closing the web tab
	# flushes the debounced save (issue #403). The callback is bound to
	# _flush_save_on_unload (a wrapper matching the JavaScriptBridge
	# one-Array-argument contract) which forces persist(true), and the
	# handler is a single property assignment so it fires at most once
	# per unload — no save duplication is possible. No-op when not on
	# the web build or when localStorage is unavailable, so the desktop
	# NOTIFICATION_WM_CLOSE_REQUEST path keeps working unchanged.
	GameState.register_web_unload_flush(Callable(self, "_flush_save_on_unload"))

## Build the scaffold both startup overlays share (issue #521): a top_level
## PanelContainer on backdrop — native dialogs are not embedded
## (embed_subwindows=false) — with the standard 18px margin and a title +
## wrapped hint header. Returns the box the caller appends its own controls to.
func _build_overlay_panel(panel: PanelContainer, min_size: Vector2, title_text: String, hint_text: String, title_font_size: int) -> VBoxContainer:
	panel.top_level = true
	panel.custom_minimum_size = min_size
	panel.add_theme_stylebox_override("panel", DockTheme.make_panel_style(Color(0.08, 0.1, 0.14, 0.96), Color(0.44, 0.58, 0.72, 0.95), 16))
	backdrop.add_child(panel)

	var margin := MarginContainer.new()
	margin.add_theme_constant_override("margin_left", 18)
	margin.add_theme_constant_override("margin_top", 18)
	margin.add_theme_constant_override("margin_right", 18)
	margin.add_theme_constant_override("margin_bottom", 18)
	panel.add_child(margin)

	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 10)
	margin.add_child(box)

	var title := Label.new()
	title.text = title_text
	title.add_theme_font_size_override("font_size", title_font_size)
	box.add_child(title)

	var hint := Label.new()
	hint.text = hint_text
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	hint.modulate = Color(1, 1, 1, 0.72)
	box.add_child(hint)
	return box


## Append one startup-menu button wired to `handler`.
func _add_startup_button(box: VBoxContainer, text: String, handler: Callable) -> Button:
	var button := Button.new()
	button.text = text
	button.pressed.connect(handler)
	box.add_child(button)
	return button

## Shared centering for the overlay panels: horizontally centered with a
## 16px margin; `center_height` is what the vertical placement measures
## against (the startup menu pins its fixed design height).
func _center_overlay(panel: PanelContainer, center_height: float) -> void:
	var backdrop_size: Vector2 = backdrop.size
	var panel_size := panel.custom_minimum_size
	panel.position = Vector2(
		max(16.0, (backdrop_size.x - panel_size.x) * 0.5),
		max(16.0, (backdrop_size.y - center_height) * 0.5)
	)

func create_startup_menu() -> void:
	startup_panel = PanelContainer.new()
	var box := _build_overlay_panel(
		startup_panel,
		Vector2(380, 336),
		"Windowstead",
		"Choose how this colony lives on your desktop. The dock style is locked for the save.",
		22
	)

	startup_selected_anchor = String(settings.get("dock_anchor", "bottom"))
	var anchor_row := HBoxContainer.new()
	anchor_row.add_theme_constant_override("separation", 8)
	box.add_child(anchor_row)
	startup_anchor_buttons.clear()
	for option in [
		{"label": "Bottom", "anchor": "bottom"},
		{"label": "Left", "anchor": "left"},
		{"label": "Right", "anchor": "right"},
	]:
		var anchor := String(option.anchor)
		var button := Button.new()
		button.text = String(option.label)
		button.toggle_mode = true
		button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		button.pressed.connect(func() -> void:
			select_startup_anchor(anchor)
		)
		startup_anchor_buttons[anchor] = button
		anchor_row.add_child(button)
	select_startup_anchor(startup_selected_anchor)

	_add_startup_button(box, "New Game", _on_startup_new_game)
	_add_startup_button(box, "Load Game", _on_startup_load_game)

	# Restore Backup entry point on the startup menu (issue #521).
	startup_restore_button = _add_startup_button(box, "Restore Backup", _on_restore_backup_pressed)
	# Deliberately last of the save actions and confirmation-gated: it only
	# exists to unblock the #594 reset gate, never to sit in a normal flow.
	startup_delete_button = _add_startup_button(box, "Delete Save", _on_delete_save_pressed)
	_add_startup_button(box, "Settings", _open_settings_from_startup)
	_add_startup_button(box, "Exit", exit_game)

func show_startup_menu() -> void:
	if startup_panel:
		position_startup_panel()
		startup_panel.visible = true
		# Nothing to restore until a backup exists; nothing to delete until
		# a save does (issue #521, issue #601).
		refresh_save_action_buttons()

func hide_startup_menu() -> void:
	# A pending confirmation belongs to the menu that opened it; any
	# startup-menu transition dismisses it (issue #521, issue #601).
	_close_confirm_overlays()
	if startup_panel:
		startup_panel.visible = false
		apply_dock_position()

func position_startup_panel() -> void:
	if startup_panel:
		_center_overlay(startup_panel, 316.0)

func _on_startup_new_game() -> void:
	# The backup and the identity re-check that follows it are one critical
	# section: they must not be split by another instance writing the same
	# save (issue #608). Everything after the gate runs without the lock, so
	# a slow UI step never holds it.
	var gate := _new_game_backup_gate()
	if not bool(gate.get("proceed", false)):
		return
	var identity_before := String(gate.get("identity", ""))
	var backup_path := String(gate.get("backup", ""))
	_delete_save_revealed = false
	_delete_save_identity = ""
	var chosen_anchor := startup_selected_anchor
	settings["dock_anchor"] = chosen_anchor
	sync_dock_option(chosen_anchor)
	save_settings()
	apply_dock_position()
	build_world()
	if not bootstrap_state(identity_before):
		# The slot changed between the last check and the force-persist:
		# bootstrap_state discarded the fresh colony rather than overwrite
		# the replacement save; recovery is Load Game or a retried reset.
		var recovery := _bootstrap_recovery_path
		_bootstrap_recovery_path = ""
		if not recovery.is_empty():
			_push_startup_notice("New Game cancelled: the save could not be overwritten. The previous save is stranded at %s; close anything using it, then move it back to the save path or delete it, and try again." % recovery)
		else:
			_push_startup_notice("New Game cancelled: the save changed while the new colony was being built, so the save was not overwritten. Use Load Game to pick the newer colony up, then try again.")
		return
	# The notice must be pushed after bootstrap_state(): it replaces the
	# event log, and sim.push_event() drops events while state has no
	# "events" key, so pushing before it was silently discarded.
	if not backup_path.is_empty():
		push_event("Backup saved before reset: %s" % backup_path.get_file())
	game_active = true
	hide_startup_menu()
	render_all()

## The New Game backup gate, run under the save lock: the backup and the
## identity re-check that follows it must not be split by another instance
## writing the same save (issue #608). The lock is released before the
## notice and the UI work the caller does next. Returns the gate's verdict:
## whether the reset may proceed, the identity it is bound to, and the
## backup it took.
func _new_game_backup_gate() -> Dictionary:
	var notice := ""
	var reveal_identity := ""
	var proceed := false
	var identity_before := ""
	var backup_path := ""
	if not GameState._acquire_save_lock_for_write():
		_reset_gate_blocked = true
		notice = "New Game cancelled: another Windowstead instance is writing the save, so nothing was changed. Close the other instance or try again in a moment."
	else:
		# A crashed writer can strand the live save in a staging sibling while
		# this instance skipped the startup sweep because the writer held the
		# lock; retry recovery under the lock so the gate never sees a false
		# "no save" and resets over a stranded colony (issue #618 review).
		GameState.recover_stranded_staging_files()
		# An empty backup_save() also means "no prior save". Presence and
		# identity are separate observations and a writer can land between
		# them, so either one seeing a save makes an empty backup a failed
		# snapshot to block on rather than a first run to proceed through
		# (#178, #594, PR #599 review).
		var had_live_save := GameState.has_live_save()
		identity_before = GameState.live_save_identity()
		backup_path = GameState.backup_save()
		proceed = true
		if GameState.has_unrecovered_stray(GameState.SAVE_PATH):
			# The retry could not move the stranded save onto the absent
			# path: a first-run reset would write a new colony over it and
			# orphan the sibling, so block like a failed backup instead of
			# proceeding (issue #618 review). A loaded colony may still be
			# in memory behind the menu; latch persist() so the quit flush
			# cannot write it over the stranded save.
			proceed = false
			_reset_gate_blocked = true
			notice = "New Game cancelled: the previous save could not be recovered from its staging file, so nothing was changed. Try again once the save file is accessible."
		elif backup_path.is_empty() and (had_live_save or not identity_before.is_empty()):
			proceed = false
			# Latch persist() off: the colony may hold unsaved progress, and
			# the quit flush must not write it over this un-backable save.
			_reset_gate_blocked = true
			if GameState.live_save_identity() != identity_before:
				# The slot changed while the snapshot was failing: the save
				# the Delete Save escape would bind to is not the one that
				# was just warned about, so cancel without revealing it
				# (PR #599 review).
				notice = "New Game cancelled: the save changed while it was being backed up, so nothing was changed. Try New Game again to back up the newer save."
			else:
				reveal_identity = identity_before
				notice = "New Game cancelled: the existing save could not be backed up, so nothing was changed. Free up space or check the save file, then try again — or use Delete Save to clear the un-backable save."
		elif GameState.live_save_identity() != identity_before:
			proceed = false
			# Another writer replaced the save during the backup window, so
			# the snapshot above is not the save this reset would overwrite
			# (#594). A loaded colony may still be in memory behind the menu;
			# latch persist() so the quit flush cannot write it over that
			# newer save.
			_reset_gate_blocked = true
			notice = "New Game cancelled: the save changed while it was being backed up, so nothing was changed. Try New Game again to back up the newer save."
		GameState.release_save_lock()
	if not reveal_identity.is_empty():
		_reveal_delete_save(reveal_identity)
	if not notice.is_empty():
		_push_startup_notice(notice)
	return {"proceed": proceed, "identity": identity_before, "backup": backup_path}

func select_startup_anchor(anchor: String) -> void:
	if not DOCK_OPTIONS.has(anchor):
		anchor = "bottom"
	startup_selected_anchor = anchor
	for key in startup_anchor_buttons.keys():
		var button: Button = startup_anchor_buttons[key]
		button.button_pressed = String(key) == startup_selected_anchor

func _on_startup_load_game() -> void:
	load_saved_game()
	if game_active:
		hide_startup_menu()

## Startup-menu Settings button: the menu steps aside for the popup.
func _open_settings_from_startup() -> void:
	hide_startup_menu()
	open_settings()

## Build the "Restore Backup?" confirmation overlay once at startup (issue #521).
func create_restore_confirm_panel() -> void:
	restore_confirm_panel = _create_confirm_overlay(
		"RestoreConfirmCancel",
		"RestoreConfirmRestore",
		"Restore Backup?",
		"Restore the latest backup? Your current save will be overwritten.",
		"Restore",
		_confirm_restore_backup
	)

## Build the "Delete Save?" confirmation overlay once at startup (issue #601).
func create_delete_confirm_panel() -> void:
	delete_confirm_panel = _create_confirm_overlay(
		"DeleteConfirmCancel",
		"DeleteConfirmDelete",
		"Delete Save?",
		"Delete the current save? Your backups stay on disk. This cannot be undone.",
		"Delete",
		_confirm_delete_save
	)

## Shared scaffold for the confirmation overlays: a top_level PanelContainer
## on backdrop, like startup_panel — native dialogs are not embedded
## (embed_subwindows=false) — with Cancel and a named confirm action.
func _create_confirm_overlay(
	cancel_name: String,
	confirm_name: String,
	title_text: String,
	hint_text: String,
	confirm_label: String,
	on_confirm: Callable
) -> PanelContainer:
	var panel := PanelContainer.new()
	var box := _build_overlay_panel(panel, Vector2(360, 140), title_text, hint_text, 18)

	var actions := HBoxContainer.new()
	actions.add_theme_constant_override("separation", 8)
	box.add_child(actions)

	var cancel_button := Button.new()
	cancel_button.name = cancel_name
	cancel_button.text = "Cancel"
	cancel_button.pressed.connect(_close_confirm_overlays)
	actions.add_child(cancel_button)

	var confirm_button := Button.new()
	confirm_button.name = confirm_name
	confirm_button.text = confirm_label
	confirm_button.pressed.connect(on_confirm)
	actions.add_child(confirm_button)

	panel.visible = false
	return panel

## Issue #521: both Restore Backup entry points follow the same rule — no
## backup means nothing to restore, so the buttons are disabled until one
## exists. Issue #601: Delete Save is revealed only when the #594 gate has
## blocked a reset and an un-backable save still exists. Called on every
## menu-mode transition and startup-menu refresh so the startup and in-game
## states can never drift apart.
func refresh_save_action_buttons() -> void:
	var has_backups: bool = not GameState.list_backups().is_empty()
	if startup_restore_button:
		startup_restore_button.disabled = not has_backups
	if restore_backup_button:
		restore_backup_button.disabled = not has_backups
	if startup_delete_button:
		# Issue #601: the escape never sits beside a normal, unblocked flow —
		# it appears only once the #594 gate has blocked a reset, and only
		# while an un-backable save still exists.
		startup_delete_button.visible = _delete_save_revealed and GameState.has_live_save()

## Issue #601: the #594 gate's block verdict is the only thing that reveals
## the Delete Save escape, so a normal flow never sees it. The caller passes
## the identity it verified during the failed backup, binding the escape to
## the warned save even if the slot changes before the reveal lands
## (PR #599 review).
func _reveal_delete_save(identity: String) -> void:
	_delete_save_revealed = true
	_delete_save_identity = identity
	refresh_save_action_buttons()

## Ask before overwriting the active save; a missing backup is reported
## instead of opening the dialog (issue #521).
func _on_restore_backup_pressed() -> void:
	if GameState.list_backups().is_empty():
		push_event("No save backup found to restore.")
		return
	_show_confirm_overlay(restore_confirm_panel)
	if not GameState._acquire_save_lock_for_write():
		_close_restore_confirm()
		_push_startup_notice("Restore not started: another Windowstead instance is writing the save, so nothing was changed.")
		return
	# A crashed writer can strand the live save in a staging sibling while
	# this instance skipped the startup sweep because the writer held the
	# lock; retry recovery under this lock before observing absence, so the
	# confirmation never binds to a save a stranded sibling still holds
	# (issue #618 review). The retry is reentrant: this call holds the lock.
	GameState.recover_stranded_staging_files()
	if GameState.has_unrecovered_stray(GameState.SAVE_PATH):
		GameState.release_save_lock()
		_close_restore_confirm()
		_push_startup_notice("Restore not started: the previous save could not be recovered from its staging file, so nothing was changed. Try again once the save file is accessible.")
		return
	var had_live := GameState.has_live_save()
	var identity := GameState.live_save_identity()
	_restore_confirm_had_live = had_live
	_restore_confirm_identity = identity
	GameState.release_save_lock()
	if (had_live and identity.is_empty()) or (not had_live and not identity.is_empty()):
		_close_restore_confirm()
		_push_startup_notice("Restore not started: the live save changed while the confirmation was opening, so nothing was changed.")

func _close_restore_confirm() -> void:
	_restore_confirm_identity = RESTORE_CONFIRM_UNBOUND
	_restore_confirm_had_live = false
	if restore_confirm_panel:
		restore_confirm_panel.visible = false

func _close_delete_confirm() -> void:
	if delete_confirm_panel:
		delete_confirm_panel.visible = false

func _close_confirm_overlays() -> void:
	_close_restore_confirm()
	_close_delete_confirm()

## Open one confirmation overlay centered on the backdrop; only ever one is
## up at a time, so the other is dismissed first (issue #521, issue #601).
func _show_confirm_overlay(panel: PanelContainer) -> void:
	_close_confirm_overlays()
	if panel:
		_center_overlay(panel, panel.custom_minimum_size.y)
		panel.visible = true

## Re-center an open confirmation overlay after a dock/backdrop resize.
func _on_backdrop_resized() -> void:
	for panel: PanelContainer in [restore_confirm_panel, delete_confirm_panel]:
		if panel and panel.visible:
			_center_overlay(panel, panel.custom_minimum_size.y)

## Overwrite the active save with the latest backup, reload it through the
## normal load path, and leave the startup menu if the load worked (issue #521).
func _confirm_restore_backup() -> void:
	var binding_identity := _restore_confirm_identity
	var binding_had_live := _restore_confirm_had_live
	_close_restore_confirm()
	# The validation and the write that follows must not be split by
	# another instance writing the same save (issue #608). The lock is
	# released before the load and the notice that follow.
	if not GameState._acquire_save_lock_for_write():
		_reset_gate_blocked = true
		_push_startup_notice("Restore not started: another Windowstead instance is writing the save, so nothing was changed. Close the other instance or try again in a moment.")
		return
	# Retry recovery under this lock before re-checking the binding: a
	# writer can crash after staging the live save aside while the
	# confirmation was open, and a still-absent path with an unrecovered
	# sibling must block rather than restore over it (issue #618 review).
	GameState.recover_stranded_staging_files()
	if GameState.has_unrecovered_stray(GameState.SAVE_PATH):
		GameState.release_save_lock()
		_reset_gate_blocked = true
		apply_orientation_lock_ui()
		_push_startup_notice("Restore not started: the previous save could not be recovered from its staging file, so nothing was changed. Try again once the save file is accessible.")
		return
	if binding_identity != RESTORE_CONFIRM_UNBOUND:
		var had_live := GameState.has_live_save()
		var identity := GameState.live_save_identity()
		if had_live != binding_had_live or identity != binding_identity \
				or (had_live and identity.is_empty()):
			GameState.release_save_lock()
			_reset_gate_blocked = true
			apply_orientation_lock_ui()
			_push_startup_notice("Restore not started: the save changed while the confirmation was open, so nothing was changed.")
			return
	var outcome := _restore_backup_under_lock()
	GameState.release_save_lock()
	var status := String(outcome.get("status", ""))
	if status == "rejected":
		_push_startup_notice("Restore not started: the backup save was rejected. The live save is untouched.")
		return
	if status == "failed":
		if bool(outcome.get("recovered", false)):
			_push_startup_notice("Restore failed: the live save was recovered from the pre-restore snapshot.")
		else:
			_push_startup_notice(_restore_metadata_failure_notice("Restore failed: the live save could not be captured or overwritten."))
		return
	# The backup file itself survives restore_backup(); if the load gate
	# rejects the restored save anyway, say so instead of claiming a restore
	# the player did not get. The live colony keeps running from its
	# in-memory state and may persist over the restored file, but the backup
	# can be restored again (issue #521 review).
	if load_saved_game():
		# load_saved_game() clears the Delete Save reveal: the restored save
		# replaces the one the gate blocked on (issue #601).
		push_event("Save restored from backup: %s" % String(outcome.get("restored", "")).get_file())
		hide_startup_menu()
	else:
		push_event("Restore not loaded: the backup save was rejected. The backup is still available.")

## The restore's verify-then-write critical section, run under the save lock
## (issue #608). Returns the outcome the caller reports.
func _restore_backup_under_lock() -> Dictionary:
	# Issue #521 review round 2: validate the backup payload through the same
	# gates as load_saved_game() BEFORE restore_backup() overwrites the active
	# save, so a corrupt or incompatible backup can never destroy a good live
	# save. #525 will additionally snapshot the live save before restoring.
	var backups: Array[String] = GameState.list_backups()
	var preview: Dictionary = GameState.validate_backup(backups[0]) if not backups.is_empty() else {}
	if preview.is_empty() or not is_save_compatible(preview):
		return {"status": "rejected"}
	var restored: String = GameState.restore_backup()
	if restored.is_empty():
		# A replace double-failure can leave the live save only in the .old
		# sibling; the failed restore's own staging capture is then its only
		# in-app copy, so re-apply that capture — not the undo slot, which
		# may hold an older snapshot — so recovery is player-reachable and
		# the failed restore never removes the previous undo snapshot
		# (issue #595 review). Gated on the live save being gone so an
		# intact save is never overwritten by a capture.
		if not GameState.has_live_save() and not GameState.reapply_failed_restore_capture().is_empty():
			return {"status": "failed", "recovered": true}
		# The abort can be a failed staging write or live write; name no
		# single cause (issue #595).
		return {"status": "failed", "recovered": false}
	return {"status": "restored", "restored": restored}

## Issue #601 escape hatch: when #594's backup gate blocks New Game because
## the live save cannot be snapshotted, confirming here deletes that save so
## the reset can proceed. Backups and settings stay on disk. The button is
## disabled without a live save; the check stays as the overlay's own guard.
func _on_delete_save_pressed() -> void:
	if not GameState.has_live_save():
		_push_startup_notice("No save to delete.")
		return
	_show_confirm_overlay(delete_confirm_panel)

func _confirm_delete_save() -> void:
	_close_delete_confirm()
	# The identity check and the removal that follows must not be split by
	# another instance writing the same save (issue #608). The lock is
	# released before the notice and the button refresh that follow.
	if not GameState._acquire_save_lock_for_write():
		_push_startup_notice("Delete not started: another Windowstead instance is writing the save, so nothing was changed. Close the other instance or try again in a moment.")
		return
	var outcome := _delete_save_under_lock()
	GameState.release_save_lock()
	var status := String(outcome.get("status", ""))
	if status == "changed":
		_push_startup_notice("The save changed since this warning, so nothing was deleted. Try New Game again to re-check it.")
		return
	if status == "unreadable":
		_push_startup_notice("The save on disk cannot be read or identified, so nothing was deleted. Remove the save file by hand only if you are sure it can be lost.")
		return
	if status == "failed":
		var recovery := String(outcome.get("recovery", ""))
		if not recovery.is_empty():
			_push_startup_notice("Delete failed partway: the save now sits at %s. Close anything using it, then move it back to the save path or delete it, and try again." % recovery)
		else:
			_push_startup_notice("Delete failed: the save could not be removed. Nothing was changed.")
		return
	# Discard the loaded colony with the save: the quit flush (exit_game,
	# window close, web unload -> persist(true)) would otherwise write it
	# back over the deleted save. The bare state the notice seeds still
	# fails has_persistable_colony(), so those flushes stay skipped (#513).
	state = {}
	_delete_save_revealed = false
	_delete_save_identity = ""
	_reset_gate_blocked = false
	refresh_save_action_buttons()
	if bool(outcome.get("had_live_save", false)):
		_push_startup_notice("Save deleted. Backups stay on disk if you want Restore Backup.")
	else:
		# The save was removed while the confirmation was open; the notice
		# must not claim a deletion that removed nothing (PR #604 review).
		_push_startup_notice("No save to delete.")

## The delete's verify-then-write critical section, run under the save lock
## (issue #608). Returns the outcome the caller reports.
func _delete_save_under_lock() -> Dictionary:
	# Bind the confirmation to the save the gate warned about: cancel untouched
	# unless the slot verifiably still holds it. live_save_identity() stays
	# verifiable through stat metadata when the file's contents cannot be
	# read, so an unreadable save is a safe delete rather than a lockout; one
	# whose identity reads empty is still never deleted (PR #599 review). An
	# absent save falls through to the "No save to delete" notice below.
	var live_identity := GameState.live_save_identity()
	var had_live_save := GameState.has_live_save()
	if _delete_save_revealed and had_live_save and live_identity != _delete_save_identity:
		return {"status": "changed"}
	if had_live_save and live_identity.is_empty():
		return {"status": "unreadable"}
	# delete_live_save re-verifies this identity at the moment of removal, so
	# a replacement written after the check above is not deleted either.
	if not GameState.delete_live_save(live_identity):
		return {"status": "failed", "recovery": GameState.delete_recovery_path()}
	return {"status": "deleted", "had_live_save": had_live_save}

func open_startup_menu() -> void:
	close_menu()
	game_active = false
	show_startup_menu()
	apply_dock_position()
func configure_window() -> void:
	keep_window_pinned()
	apply_dock_position()

func apply_dock_position() -> void:
	var screen := DisplayServer.window_get_current_screen()
	var usable_rect := DisplayServer.screen_get_usable_rect(screen)
	var dock_anchor := String(settings.get("dock_anchor", "bottom"))
	apply_anchor_geometry(dock_anchor)
	tile_size = tile_size_for_anchor(dock_anchor, usable_rect)
	apply_anchor_layout(dock_anchor)
	var dock_size := dock_size_for_anchor(dock_anchor)
	DisplayServer.window_set_min_size(dock_size)
	DisplayServer.window_set_size(dock_size)
	DisplayServer.window_set_position(dock_position_for_anchor(usable_rect, dock_size, dock_anchor))
	_last_usable_rect = usable_rect

func tile_size_for_anchor(dock_anchor: String, usable_rect: Rect2i) -> Vector2i:
	var family := LayoutMath.anchor_family_from_dock_anchor(dock_anchor)
	return LayoutMath.tile_size_for_work_area(family, usable_rect.size.x, usable_rect.size.y, float(settings.get("zoom_factor", 1.0)))

func world_pixel_size() -> Vector2i:
	return LayoutMath.world_pixel_size_for_tile_size(grid_w, grid_h, tile_size)

func apply_anchor_geometry(dock_anchor: String) -> void:
	var family := LayoutMath.anchor_family_from_dock_anchor(dock_anchor)
	anchor_family = family
	var dims := LayoutMath.grid_dims_for_anchor(family)
	grid_w = dims["grid_w"]
	grid_h = dims["grid_h"]
	stockpile_pos = LayoutMath.stockpile_pos_for_anchor(family)

func ensure_side_header() -> void:
	if side_header_row:
		return
	side_header_row = HBoxContainer.new()
	side_header_row.name = "SideHeaderRow"
	side_header_row.add_theme_constant_override("separation", 14)
	side_header_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	side_button_row = HBoxContainer.new()
	side_button_row.name = "SideButtonRow"
	side_button_row.add_theme_constant_override("separation", 8)
	side_status_column = VBoxContainer.new()
	side_status_column.name = "SideStatusColumn"
	side_status_column.add_theme_constant_override("separation", 6)
	side_status_column.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	side_header_row.add_child(side_button_row)
	side_header_row.add_child(side_status_column)
	left_column.add_child(side_header_row)

func ensure_bottom_header() -> void:
	if bottom_header_row:
		return
	bottom_header_row = HBoxContainer.new()
	bottom_header_row.name = "BottomHeaderRow"
	bottom_header_row.add_theme_constant_override("separation", 14)
	bottom_header_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	bottom_status_column = VBoxContainer.new()
	bottom_status_column.name = "BottomStatusColumn"
	bottom_status_column.add_theme_constant_override("separation", 4)
	bottom_status_column.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	bottom_button_row = HBoxContainer.new()
	bottom_button_row.name = "BottomButtonRow"
	bottom_button_row.alignment = BoxContainer.ALIGNMENT_END
	bottom_button_row.add_theme_constant_override("separation", 8)
	bottom_status_column.add_child(bottom_button_row)
	bottom_header_row.add_child(bottom_status_column)
	left_column.add_child(bottom_header_row)

func apply_anchor_layout(dock_anchor: String) -> void:
	var is_bottom := anchor_family == "bottom"
	var world_size: Vector2i = world_pixel_size()
	root_box.vertical = true
	left_column.alignment = BoxContainer.ALIGNMENT_CENTER
	left_column.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	left_column.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	world_panel.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	world_panel.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	world_panel.custom_minimum_size = Vector2(world_size.x + LayoutMath.WORLD_PANEL_PADDING.x, world_size.y + LayoutMath.WORLD_PANEL_PADDING.y)
	world_panel.size = world_panel.custom_minimum_size
	sidebar_scroll.custom_minimum_size = Vector2(320, 340) if is_bottom else Vector2(280, 300)
	world_grid.custom_minimum_size = Vector2(world_size.x, world_size.y)
	world_grid.size = Vector2(world_size.x, world_size.y)
	if world_grid:
		world_grid.columns = grid_w
	var hud_row := menu_button.get_parent() as HBoxContainer
	if hud_row:
		hud_row.alignment = BoxContainer.ALIGNMENT_END if is_bottom else BoxContainer.ALIGNMENT_BEGIN
		if is_bottom:
			if side_header_row:
				side_header_row.visible = false
			ensure_bottom_header()
			bottom_header_row.visible = true
			# Ordered (node, parent, index) — the header tree for this anchor.
			_apply_header_tree([
				[bottom_header_row, left_column, 0],
				[resource_label, bottom_header_row, 0],
				[bottom_status_column, bottom_header_row, 1],
				[bottom_button_row, bottom_status_column, 0],
				[status_label, bottom_status_column, 1],
				[hud_row, bottom_button_row, 0],
			])
			status_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
			status_label.autowrap_mode = TextServer.AUTOWRAP_OFF
			menu_hint.size_flags_horizontal = Control.SIZE_SHRINK_END
		else:
			if bottom_header_row:
				bottom_header_row.visible = false
			ensure_side_header()
			side_header_row.visible = true
			_apply_header_tree([
				[side_header_row, left_column, 0],
				[resource_label, side_header_row, 0],
				[side_button_row, side_header_row, 1],
				[side_status_column, side_header_row, 2],
				[status_label, side_status_column, 0],
				[hud_row, side_button_row, 0],
			])
			status_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
			status_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			menu_hint.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
		# Shared per-anchor tail — identical in both modes.
		status_label.clip_text = false
		status_label.text_overrun_behavior = TextServer.OVERRUN_NO_TRIMMING
		status_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		resource_label.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
		hud_row.move_child(menu_button, 0)
		hud_row.move_child(build_mode_button, 1)
		hud_row.move_child(menu_hint, 2)
	# HUD label tuning for bottom mode (issue #21)
	if status_label:
		status_label.add_theme_font_size_override("font_size", 14)
	if menu_hint:
		menu_hint.add_theme_font_size_override("font_size", 13)
	position_popup_panel(dock_anchor)

## Reparent-and-order a header layout described as [node, parent, index] rows.
func _apply_header_tree(rows: Array) -> void:
	for row in rows:
		var node: Node = row[0]
		var parent: Node = row[1]
		if node.get_parent() != parent:
			if node.get_parent():
				node.get_parent().remove_child(node)
			parent.add_child(node)
	for row in rows:
		var node: Node = row[0]
		var parent: Node = row[1]
		parent.move_child(node, int(row[2]))
func position_popup_panel(dock_anchor: String) -> void:
	var backdrop_size: Vector2 = get_node("Backdrop").size
	var popup_size: Vector2 = sidebar_scroll.custom_minimum_size
	var popup_pos := LayoutMath.popup_position_for_anchor(dock_anchor, backdrop_size.x, backdrop_size.y, popup_size.x, popup_size.y)
	sidebar_scroll.position = popup_pos
	sidebar_scroll.size = popup_size

func dock_size_for_anchor(dock_anchor: String) -> Vector2i:
	var size := LayoutMath.dock_size_for_anchor_tile_size(anchor_family, grid_w, grid_h, tile_size, sidebar_scroll.visible)
	if startup_panel and startup_panel.visible:
		size.x = maxi(size.x, int(startup_panel.custom_minimum_size.x) + 64)
		size.y = maxi(size.y, LayoutMath.BOTTOM_DOCK_MIN_HEIGHT)
	return size

func dock_position_for_anchor(usable_rect: Rect2i, dock_size: Vector2i, dock_anchor: String) -> Vector2i:
	return LayoutMath.dock_position_for_anchor(
		usable_rect.position.x, usable_rect.position.y,
		usable_rect.size.x, usable_rect.size.y,
		dock_size, dock_anchor
	)

func keep_window_pinned() -> void:
	DisplayServer.window_set_flag(DisplayServer.WINDOW_FLAG_BORDERLESS, true)
	DisplayServer.window_set_flag(DisplayServer.WINDOW_FLAG_ALWAYS_ON_TOP, true)
	DisplayServer.window_set_flag(DisplayServer.WINDOW_FLAG_TRANSPARENT, true)

func build_world() -> void:
	for child in world_grid.get_children():
		child.queue_free()
	tile_views.clear()
	for i in grid_w * grid_h:
		var tile_index := i
		var tile_panel := Panel.new()
		tile_panel.custom_minimum_size = tile_size
		tile_panel.mouse_filter = Control.MOUSE_FILTER_STOP
		tile_panel.clip_children = 0

		tile_panel.add_theme_stylebox_override(
			"panel",
			DockTheme.make_panel_style(Color(0.14, 0.17, 0.21, 0.9), Color(0.25, 0.28, 0.34, 0.6), 6))
		world_grid.add_child(tile_panel)
		tile_panel.mouse_entered.connect(func() -> void:
			var previous := hover_tile_index
			hover_tile_index = tile_index
			render_tile(previous)
			render_tile(tile_index)
		)
		tile_panel.mouse_exited.connect(func() -> void:
			if hover_tile_index == tile_index:
				hover_tile_index = -1
				render_tile(tile_index)
		)
		tile_panel.gui_input.connect(func(event: InputEvent) -> void:
			if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
				handle_tile_click(tile_index)
			elif event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_RIGHT:
				cancel_build_placement()
		)

		var box := VBoxContainer.new()
		box.set_anchors_preset(Control.PRESET_FULL_RECT)
		box.offset_left = 0
		box.offset_top = 0
		box.offset_right = 0
		box.offset_bottom = 0
		box.alignment = BoxContainer.ALIGNMENT_CENTER
		box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		box.size_flags_vertical = Control.SIZE_EXPAND_FILL
		box.add_theme_constant_override("separation", 0 if anchor_family == "bottom" else 2)
		tile_panel.add_child(box)

		var icon_label := Label.new()
		icon_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		icon_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		icon_label.add_theme_font_size_override("font_size", int(tile_size.y * 0.82))
		box.add_child(icon_label)

		var amount_label := Label.new()
		amount_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		amount_label.add_theme_font_size_override("font_size", 10 if anchor_family == "bottom" else 12)
		amount_label.modulate = Color(1, 1, 1, 0.72)
		box.add_child(amount_label)

		tile_views.append({
			"panel": tile_panel,
			"icon": icon_label,
			"amount": amount_label,
		})

func wire_controls() -> void:
	for row in %BuildButtons.get_children():
		if row is Button:
			var kind := String(row.get_meta("kind"))
			row.pressed.connect(func() -> void: begin_build_placement(kind))
			row.mouse_entered.connect(func() -> void: update_build_preview(kind))
			row.focus_entered.connect(func() -> void: update_build_preview(kind))
	%SaveButton.pressed.connect(save_game)
	%ResetButton.pressed.connect(start_new_game)
	menu_button.pressed.connect(toggle_menu)
	%MenuButton.pressed.connect(close_menu)
	build_mode_button.pressed.connect(open_build_popup)
	%NewGameButton.pressed.connect(start_new_game)
	%SaveGameButton.pressed.connect(save_game)
	%LoadGameButton.pressed.connect(load_saved_game)
	restore_backup_button = %RestoreBackupButton
	restore_backup_button.pressed.connect(_on_restore_backup_pressed)
	%SettingsButton.pressed.connect(open_settings)
	%ExitButton.pressed.connect(exit_game)
	dock_side_option.item_selected.connect(_on_dock_side_selected)
	%GatherUpButton.pressed.connect(func() -> void: move_priority("gather", -1))
	%GatherDownButton.pressed.connect(func() -> void: move_priority("gather", 1))
	%HaulUpButton.pressed.connect(func() -> void: move_priority("haul", -1))
	%HaulDownButton.pressed.connect(func() -> void: move_priority("haul", 1))
	%BuildUpButton.pressed.connect(func() -> void: move_priority("build", -1))
	%BuildDownButton.pressed.connect(func() -> void: move_priority("build", 1))
	tick_speed_slider.value_changed.connect(_on_tick_speed_changed)
	%SettingsCloseButton.pressed.connect(close_settings)
	# Event drawer toggle (issue #139)
	event_drawer_label.mouse_filter = Control.MOUSE_FILTER_STOP
	event_drawer_label.gui_input.connect(func(event):
		if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
			toggle_event_drawer()
	)
	%RecruitButton.pressed.connect(_on_recruit_worker_pressed)

## Focus Mode / Zoom widgets are scene-placed (main.tscn); this only applies
## the persisted settings and wires their signal handlers.
func wire_settings_controls() -> void:
	focus_mode_btn.button_pressed = settings.get('focus_mode', false)
	focus_mode_btn.toggled.connect(func(val):
		settings['focus_mode'] = val
		request_settings_save()
		if tick_timer:
			tick_timer.wait_time = tick_seconds_for_setting()
	)
	zoom_label.text = "Zoom: " + str(round(settings.get('zoom_factor', 1.0) * 100) / 100.0)
	zoom_slider.min_value = Constants.ZOOM_MIN
	zoom_slider.max_value = Constants.ZOOM_MAX
	zoom_slider.step = Constants.ZOOM_STEP
	zoom_slider.value = settings.get('zoom_factor', 1.0)
	zoom_slider.value_changed.connect(func(val):
		settings['zoom_factor'] = val
		request_settings_save()
		zoom_label.text = "Zoom: " + str(round(val * 100) / 100.0)
	)

## The dock anchor a loaded save will be applied under: the anchor the save
## records, or — for legacy saves that carry none — the anchor the current
## session already runs. The compatibility gate and the anchor switch both
## read it from here so they can never disagree about which layout a save
## belongs to.
func loaded_anchor_for(loaded: Dictionary) -> String:
	if loaded.has("dock_anchor"):
		return String(loaded["dock_anchor"])
	return String(settings.get("dock_anchor", "bottom"))

## Grid dims the given dock anchor lays out. Pure lookup — it never touches
## the live grid — so the compatibility gate can size a save's expected
## geometry before the anchor switch rewrites it (issue #466).
func grid_dims_for_dock_anchor(dock_anchor: String) -> Vector2i:
	var dims := LayoutMath.grid_dims_for_anchor(LayoutMath.anchor_family_from_dock_anchor(dock_anchor))
	return Vector2i(int(dims.get("grid_w", 0)), int(dims.get("grid_h", 0)))

func apply_loaded_dock_anchor(loaded: Dictionary) -> void:
	var loaded_anchor := loaded_anchor_for(loaded)
	loaded["dock_anchor"] = loaded_anchor
	settings["dock_anchor"] = loaded_anchor
	sync_dock_option(loaded_anchor)
	save_settings()
	apply_dock_position()
	build_world()

func bootstrap_state(expected_identity: Variant = null) -> bool:
	# The colony is built without the lock: the build is slow, and holding
	# the lock across it would let the lock go stale under a live writer
	# (issue #608). The verify-then-persist pair below is the part that
	# must be atomic, and it takes the lock for itself.
	_bootstrap_recovery_path = ""
	var previous_state := state
	var previous_dirty := sim.dirty
	_bootstrap_state_build()
	if not GameState._acquire_save_lock_for_write():
		# The lock could not be taken, so another instance may be writing
		# the same save: the fresh colony is discarded rather than
		# persisted over it.
		_restore_bootstrapped_session(previous_state, previous_dirty)
		if expected_identity != null:
			# Same shape as the identity-mismatch path below: the reset is
			# blocked, so persist() stays latched off.
			_reset_gate_blocked = true
			apply_orientation_lock_ui()
		return false
	# Retry recovery under this lock before the identity check: the reset
	# gate may have seen no save, and another instance can create and then
	# strand a save while this colony was being built. Adopting it makes the
	# identity check see the stranded colony; an unrecovered sibling blocks
	# the bootstrap instead of persisting over it (issue #618 review). The
	# retry is reentrant: this call holds the lock.
	GameState.recover_stranded_staging_files()
	if GameState.has_unrecovered_stray(GameState.SAVE_PATH):
		GameState.release_save_lock()
		_restore_bootstrapped_session(previous_state, previous_dirty)
		_reset_gate_blocked = true
		apply_orientation_lock_ui()
		return false
	var persisted := false
	var reset_identity_matches := expected_identity == null
	if not reset_identity_matches:
		reset_identity_matches = GameState.bind_reset_identity(String(expected_identity))
	if not reset_identity_matches:
		# The slot was replaced while this colony was being built, discard
		# the build and keep persist() latched instead of overwriting an
		# un-backupped save. On web this check and the persist below are one
		# synchronous sequence no other tab can split; on desktop the save
		# lock keeps them atomic (issue #608).
		_restore_bootstrapped_session(previous_state, previous_dirty)
		_reset_gate_blocked = true
		apply_orientation_lock_ui()
	else:
		# Under the lock: persist first; only a landed fresh colony may discard
		# the old restore bookkeeping. A refused write must preserve it, and a
		# rejected load must not be able to revert the disk onto that snapshot.
		persisted = persist(true)
		if persisted:
			GameState.clear_restore_pending()
			GameState.clear_restore_undo()
		else:
			_bootstrap_recovery_path = GameState.text_recovery_path(GameState.SAVE_PATH)
			_restore_bootstrapped_session(previous_state, previous_dirty)
			_reset_gate_blocked = true
		apply_orientation_lock_ui()
	GameState.release_save_lock()
	return persisted

## A bootstrap that could not land must leave the session as it found it, so a
## cancelled reset never destroys unsaved progress (PR #618 review).
func _restore_bootstrapped_session(previous_state: Dictionary, previous_dirty: bool) -> void:
	state = previous_state
	sim.dirty = previous_dirty
	apply_priority_order()

## The fresh colony a bootstrap seeds. Runs without the save lock: only the
## identity check and the persist that follows it are a critical section.
func _bootstrap_state_build() -> void:
	# A reset that proceeds ends any #594 block: the fresh colony is the save.
	_reset_gate_blocked = false
	state = {
		"tick": 0,
		"harvested": {"wood": 0, "stone": 0, "food": 0},
		"resources": {"wood": 8, "stone": 4, "food": 2},
		"priority_order": Constants.DEFAULT_PRIORITY_ORDER,
		"colony_stance": ColonyStance.STANCE_BALANCED,
		"dock_anchor": String(settings.get("dock_anchor", "bottom")),
		"workers": [],
		"tiles": [],
		"builds": [],
		"next_build_id": 1,
		"reserved_resources": {},
		"events": [
			{"tick": 0, "text": "Windowstead wakes up. The tiny crew gets moving."},
			{"tick": 0, "text": "Start with a hut, unlock a workshop, then a garden for steady snacks."},
		],
	}
	for i in Constants.BASE_WORKER_CAP:
		state.workers.append({
			"name": Constants.WORKER_NAMES[i],
			"pos": vec_to_data(stockpile_pos + Vector2i(i, 1)),
			"prev_pos": vec_to_data(stockpile_pos + Vector2i(i, 1)),
			"carrying": {},
			"task": {},
			"break_ticks": 0,
		})
	for y in grid_h:
		for x in grid_w:
			state.tiles.append(sim.seed_tile(Vector2i(x, y)))
	set_tile(stockpile_pos, {"kind": "stockpile", "amount": 0, "resource": "", "build_kind": ""})
	# Seeds active goal, milestone chain, rewards, and stance into state.
	sim.ensure_defaults()
	apply_priority_order()
	_mark_dirty()

func load_settings() -> void:
	settings = validate_settings(GameState.load_settings())
	dock_side_option.clear()
	for anchor in DOCK_OPTIONS:
		dock_side_option.add_item(cap(anchor))
	sync_dock_option(String(settings.get("dock_anchor", "bottom")))
	tick_speed_slider.value = float(settings.get("tick_speed", 0))
	update_tick_speed_label()

func sync_dock_option(dock_anchor: String) -> void:
	dock_side_option.select(maxi(DOCK_OPTIONS.find(dock_anchor), 0))

## Heal a raw persisted-settings dictionary so a corrupt file can never crash
## boot or produce degenerate geometry (issue #490). The save path gets schema
## validation and self-healing (validate_save_schema, backfill_colony_state);
## this is the settings-file counterpart. Every known key is type-checked
## against what its consumers cast to: wrong types fall back to the defaults,
## out-of-range numbers clamp into their widget range, and unknown keys pass
## through untouched for forward compatibility.
func validate_settings(raw: Dictionary) -> Dictionary:
	var healed := {
		"dock_anchor": "bottom",
		"tick_speed": 0,
		"focus_mode": false,
		"zoom_factor": 1.0,
	}
	healed.merge(raw, true)
	# dock_anchor: must name a known option; apply_dock_position() and the
	# OptionButton both consume it as a string.
	if not DOCK_OPTIONS.has(healed["dock_anchor"]):
		healed["dock_anchor"] = "bottom"
	# tick_speed: an integer tier index. Hand-edited floats with integral
	# value are accepted; anything else, or an out-of-range index, clamps
	# into the tier table.
	var tick_value: Variant = healed["tick_speed"]
	if typeof(tick_value) == TYPE_FLOAT and is_equal_approx(float(tick_value), roundf(float(tick_value))):
		tick_value = int(tick_value)
	if typeof(tick_value) == TYPE_INT:
		healed["tick_speed"] = clampi(tick_value, 0, TICK_SPEEDS.size() - 1)
	else:
		healed["tick_speed"] = 0
	# focus_mode: consumed as a bool everywhere.
	if typeof(healed["focus_mode"]) != TYPE_BOOL:
		healed["focus_mode"] = false
	# zoom_factor: feeds float() casts in tile_size_for_anchor() before any
	# widget exists, so a null/Dictionary/string here aborts _ready(). A
	# numeric-string parses to 0.0 and yields 1px tiles. Wrong types fall
	# back to the default; numbers clamp into the slider range.
	var zoom_value: Variant = healed["zoom_factor"]
	if typeof(zoom_value) != TYPE_FLOAT and typeof(zoom_value) != TYPE_INT:
		zoom_value = 1.0
	healed["zoom_factor"] = clampf(float(zoom_value), Constants.ZOOM_MIN, Constants.ZOOM_MAX)
	return healed


func apply_orientation_lock_ui() -> void:
	dock_side_option.disabled = true
	dock_side_option.tooltip_text = "Dock style is chosen when starting a colony and locked for that save."

func save_settings() -> bool:
	settings["dock_anchor"] = dock_anchor_from_option(dock_side_option.selected)
	settings["tick_speed"] = int(tick_speed_slider.value)
	if not GameState.save_settings(settings):
		_settings_save_pending = true
		# Announce once per failed run like persist() does, but latch only when the notice landed:
		# a dropped startup notice must not silence the next failure that has a real event log (#544 review).
		if not _settings_save_failure_announced:
			_settings_save_failure_announced = push_event(_save_failure_notice("Save failed: settings are not being persisted.", GameState.SETTINGS_PATH))
		return false
	_settings_save_failure_announced = false
	# The whole dict is on disk, so a queued write is redundant; a failed write keeps it queued for retry.
	_settings_save_pending = false
	if _settings_save_timer:
		_settings_save_timer.stop()
	return true

## Appends a stranded recovery path to a failed save notice.
func _save_failure_notice(generic: String, path: String) -> String:
	var recovery := GameState.text_recovery_path(path)
	if recovery.is_empty():
		return generic
	return "%s The previous data is stranded at %s; close anything using it, then move it back or delete it." % [generic, recovery]

## Appends a stranded restore-metadata recovery path to a failed notice,
## mirroring _save_failure_notice() (issue #621). The identity sidecar and
## txn marker are written through the preserving path, so a failure whose
## direct restore also failed leaves their previous bytes only at the
## dot-prefixed sibling; the notice names it instead of going generic.
func _restore_metadata_failure_notice(generic: String) -> String:
	var recovery := GameState.metadata_recovery_path(GameState.UNDO_IDENTITY_PATH)
	if recovery.is_empty():
		recovery = GameState.metadata_recovery_path(GameState.UNDO_TXN_PATH)
	if recovery.is_empty():
		return generic
	return "%s The previous restore metadata is stranded at %s; close anything using it, then move it back or delete it." % [generic, recovery]

## Queue a debounced settings write for continuous widgets (zoom slider, focus
## toggle). The in-memory settings update immediately; only the disk write
## waits, so a full-range drag costs one write instead of one per step (#544).
func request_settings_save() -> void:
	_settings_save_pending = true
	_settings_save_retries_left = SETTINGS_SAVE_MAX_RETRIES
	if _settings_save_timer == null:
		_settings_save_timer = Timer.new()
		_settings_save_timer.one_shot = true
		_settings_save_timer.timeout.connect(_on_settings_debounce_timeout)
		add_child(_settings_save_timer)
	_settings_save_timer.start(SETTINGS_SAVE_DEBOUNCE_SECONDS)

## Debounce fire: write now; a failed write re-arms on the slower retry
## interval while the budget lasts, so a transient error self-heals and a
## persistent one stops without dropping the queued value (issue #544 review).
func _on_settings_debounce_timeout() -> void:
	if flush_settings_save():
		return
	if _settings_save_pending and _settings_save_retries_left > 0:
		_settings_save_retries_left -= 1
		_settings_save_timer.start(SETTINGS_SAVE_RETRY_SECONDS)

## Write pending debounced settings now. Quit paths call this unconditionally;
## it stays silent when nothing is queued (issue #544).
func flush_settings_save() -> bool:
	if not _settings_save_pending:
		return true
	return save_settings()

func dock_anchor_from_option(index: int) -> String:
	if index >= 0 and index < DOCK_OPTIONS.size():
		return DOCK_OPTIONS[index]
	return "right"

# ── Popup/menu state machine ──────────────────────────────────────────────────
# The sidebar popup is always in exactly one mode; every open/close path goes
# through set_menu_mode so the four panel-visibility flags can never desync.

enum MenuMode { CLOSED, MENU, MANAGEMENT, SETTINGS }
var menu_mode: MenuMode = MenuMode.CLOSED

func set_menu_mode(mode: MenuMode) -> void:
	menu_mode = mode
	# Confirmation overlays are transient popups like the menu itself, so a
	# menu-mode change dismisses them (issue #521, issue #601).
	_close_confirm_overlays()
	# Same transition covers the in-game menu opening, so the disabled-when-
	# empty rule is re-checked with it (issue #521 review).
	refresh_save_action_buttons()
	sidebar_scroll.visible = mode != MenuMode.CLOSED
	menu_actions.visible = mode == MenuMode.MENU
	management_panels.visible = mode == MenuMode.MANAGEMENT or mode == MenuMode.SETTINGS
	settings_panel.visible = mode == MenuMode.SETTINGS
	for child in management_panels.get_children():
		child.visible = (child == settings_panel) == (mode == MenuMode.SETTINGS)
	apply_dock_position()
	position_popup_panel(String(settings.get("dock_anchor", "bottom")))
	update_menu_button_text()

func toggle_menu() -> void:
	if sidebar_scroll.visible:
		close_menu()
		return
	# Issue #519: the startup panel is top_level and does not block the dock
	# chrome, so the Menu button is clickable before any colony exists. The
	# popup renders colony-shaped state; without a persistable colony every
	# render path dot-accesses missing keys and spams SCRIPT ERRORs. Opening
	# the popup also exposes Save, which would stamp and persist an unstarted
	# colony. Gate on has_persistable_colony(), not is_empty(): the #516
	# no-colony save notice seeds state["events"] = [] into the bare startup
	# state — non-empty but non-persistable — so is_empty() no longer blocks
	# it (issue #529).
	if not has_persistable_colony():
		return
	set_menu_mode(MenuMode.MENU)
	render_all()

func close_menu() -> void:
	set_menu_mode(MenuMode.CLOSED)
	# world_label is owned by render_header(); the render_all() below writes
	# the identical text, so any pre-render write here was dead.
	render_all()

func open_build_popup() -> void:
	if not pending_build_kind.is_empty():
		cancel_build_placement()
		return
	# Issue #519: build_mode_button lives in always-visible chrome, so this
	# is reachable before a colony exists like toggle_menu(). The management
	# popup exposes Place/Recruit, which dot-access state.workers and
	# state.tiles. Same has_persistable_colony() gate as toggle_menu(): the
	# #516 save notice seeds a non-empty, non-persistable state that
	# is_empty() no longer blocks (issue #529).
	if not has_persistable_colony():
		return
	set_menu_mode(MenuMode.MANAGEMENT)
	update_build_preview(first_visible_build_kind())

func open_settings() -> void:
	set_menu_mode(MenuMode.SETTINGS)

func close_settings() -> void:
	set_menu_mode(MenuMode.MENU if sidebar_scroll.visible else MenuMode.CLOSED)

func start_new_game() -> void:
	open_startup_menu()

func save_game() -> void:
	# Issue #513: persist() skips the write when no colony is loaded, so the
	# explicit Save click must not claim a save happened in that case, and
	# must not re-render the colony UI from the bare startup state (crew
	# rendering reads state keys directly). Close the popup and stop.
	if not has_persistable_colony():
		_push_startup_notice("No colony loaded yet — nothing to save.")
		set_menu_mode(MenuMode.CLOSED)
		return
	if _reset_gate_blocked:
		# The gate is protecting an un-backable live save; saving the in-memory
		# colony would overwrite it, so refuse instead of falsely claiming a save.
		_push_startup_notice("Save refused while the reset is blocked: the existing save could not be backed up, so it was not overwritten.")
		set_menu_mode(MenuMode.CLOSED)
		return
	if persist(true):
		push_event("Game saved. Tiny bureaucracy, handled.")
	else:
		push_event(_save_failure_notice("Save failed: colony progress is not being persisted.", GameState.SAVE_PATH))
	set_menu_mode(MenuMode.CLOSED)
	render_sidebar()

## Seed → push → redraw (issue #516 / #520): at a true cold start `state` is
## {} and sim.push_event drops messages with no events array
## (colony_sim.gd:190), so a notice shown while the startup menu is up must
## seed one and redraw the drawer — no other renderer runs then. The seeded
## bare state still fails has_persistable_colony(), so it can never reach
## disk. Shared by save_game()'s no-colony skip, _load_failed(), and
## _confirm_restore_backup()'s two pre-load rejections (issue #540).
func _push_startup_notice(message: String) -> void:
	if not state.has("events"):
		state["events"] = []
	push_event(message)
	render_event_drawer()

func _load_failed(message: String) -> void:
	# Issue #520: the load-failure notice at the startup menu must surface
	# even from a cold {} state — the same shared seed → push → redraw path
	# the #516 no-colony save notice uses.
	_push_startup_notice(message)
	set_menu_mode(MenuMode.CLOSED)
	if game_active:
		render_sidebar()

func load_saved_game() -> bool:
	var loaded := GameState.load_game("", false)
	if loaded.is_empty():
		GameState.reject_loaded_save()
		# Issue #525: if these are the bytes a restore just wrote, the
		# backup was not a loadable save. Revert the disk from the
		# pre-restore snapshot instead of leaving the running colony and
		# the disk diverged (the next debounced persist would silently
		# commit the failed restore).
		if _revert_failed_restore("Restore reverted: backup is not a loadable save."):
			return false
		_load_failed("No compatible save found. The colony keeps improvising.")
		return false
	# Issue #466: the compatibility gate runs BEFORE the save's dock anchor is
	# applied. Applying the anchor persists a new dock_anchor to disk,
	# reconfigures the window, and rebuilds the world grid, so a save the gate
	# rejects would otherwise reconfigure the player's dock as a side effect
	# of a failed load.
	if not is_save_compatible(loaded):
		GameState.reject_loaded_save()
		if _revert_failed_restore("Restore reverted: backup incompatible with current layout."):
			return false
		_load_failed("Save incompatible with current layout. Colony keeps improvising.")
		return false
	var load_lock_held := false
	if not GameState.use_local_storage:
		if not GameState._acquire_save_lock_for_write():
			GameState.reject_loaded_save()
			_load_failed("Save changed while it was being loaded. Colony keeps improvising.")
			return false
		load_lock_held = true
	# Keep the desktop lock until the loaded colony is adopted so a replacement
	# cannot land between identity confirmation and state adoption.
	if not GameState.confirm_loaded_save():
		if load_lock_held:
			GameState.release_save_lock()
		GameState.clear_restore_pending()
		_load_failed("Save changed while it was being loaded. Colony keeps improvising.")
		return false
	GameState.clear_restore_pending()
	apply_loaded_dock_anchor(loaded)
	state = loaded
	if load_lock_held:
		GameState.release_save_lock()
	# A successful load means the save reads fine, so any earlier #594 gate
	# block is no longer current: the Delete Save escape must not resurface
	# from a stale reveal, and the loaded colony is now the save's owner
	# again, so the persist latch lifts (PR #604, PR #599 review).
	_delete_save_revealed = false
	_delete_save_identity = ""
	_reset_gate_blocked = false
	game_active = true
	# Goals, rewards, milestones, and stance live in state; just backfill
	# any keys missing from legacy saves.
	sim.ensure_defaults()
	sim.rebuild_reservations()
	apply_priority_order()
	apply_orientation_lock_ui()
	push_event("Save loaded. Tiny lives resume their routines.")
	set_menu_mode(MenuMode.CLOSED)
	render_all()
	return true

## Reverts the disk save from the pre-restore snapshot when the contents a
## restore just wrote fail the load gates (issue #525). Surfaces the failure
## through _load_failed and returns whether it was a restore-revert case.
func _revert_failed_restore(message: String) -> bool:
	if not GameState.restore_is_pending():
		return false
	# One revert attempt per restore: the flag is consumed either way, so a
	# later, unrelated gate rejection can never revert the disk onto this
	# restore's snapshot — especially after the live colony has persisted
	# newer progress over it (issue #525).
	GameState.clear_restore_pending()
	if GameState.undo_restore_backup().is_empty():
		_load_failed(_restore_metadata_failure_notice("Restore failed and could not be reverted; the backup is still on disk."))
	else:
		_load_failed(message)
	return true

func exit_game() -> void:
	# Settings flush runs before persist(true) so a failed settings write's event-feed
	# notice is in the colony state when the same quit writes the save (#544 review).
	var settings_saved := flush_settings_save()
	var colony_saved := persist(true)
	if settings_saved and colony_saved:
		_quit_application()
	else:
		_quit_save_failed()

func _quit_save_failed() -> void:
	if is_inside_tree():
		_push_startup_notice("Save failed; colony kept open so its progress is not lost.")

## Split from exit_game() so headless tests can exercise the startup Exit
## chain (issue #513 review): SceneTree.quit() would end the test runner
## before its assertions print. Production behavior is unchanged.
func _quit_application() -> void:
	get_tree().quit()

func _notification(what: int) -> void:
	# Flush any debounced state before the window closes; settings first, so a
	# failed write's notice rides the persist(true) save like in exit_game().
	if what == NOTIFICATION_WM_CLOSE_REQUEST:
		var settings_saved := flush_settings_save()
		var colony_saved := persist(true)
		if not settings_saved or not colony_saved:
			_quit_save_failed()
		elif is_inside_tree():
			_quit_application()

func _on_tick_speed_changed(value: float) -> void:
	settings["tick_speed"] = int(value)
	update_tick_speed_label()
	if tick_timer:
		tick_timer.wait_time = tick_seconds_for_setting()
	request_settings_save()

func _unhandled_input(event: InputEvent) -> void:
	# A pending confirmation owns Escape (issues #521, #601): claim only
	# ui_cancel here, so unrelated input still reaches the handlers below
	# instead of being skipped for every event while a panel is open.
	if event.is_action_pressed("ui_cancel") \
			and ((restore_confirm_panel and restore_confirm_panel.visible) \
			or (delete_confirm_panel and delete_confirm_panel.visible)):
		_close_confirm_overlays()
		get_viewport().set_input_as_handled()
		return
	if pending_build_kind.is_empty():
		return
	if event.is_action_pressed("ui_cancel"):
		cancel_build_placement()

func _input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
		drag_start_pos = DisplayServer.window_get_position()

func _on_dock_side_selected(index: int) -> void:
	# Colony presence is the persistable shape, not mere emptiness: the
	# cold-start Save notice (save_game) seeds an events array into the bare
	# startup state so its message can render, and that placeholder must
	# not lock the dock style.
	if has_persistable_colony():
		sync_dock_option(String(settings.get("dock_anchor", "bottom")))
		push_event("Dock style is locked for this colony. Start a new game to choose a different style.")
		render_sidebar()
		return
	var previous_family := anchor_family
	var previous_mode := menu_mode
	var previous_anchor := String(settings.get("dock_anchor", "bottom"))
	var chosen_anchor := dock_anchor_from_option(index)
	var crossing_family := previous_family != LayoutMath.anchor_family_from_dock_anchor(chosen_anchor)
	if crossing_family:
		# The change rewrites the save, so its backup and the identity
		# re-check that follows run under the save lock: they must not
		# interleave with another instance writing the same save
		# (issue #608). The lock is released before the UI work below.
		var gate := _cross_family_dock_gate()
		if not bool(gate.get("proceed", false)):
			set_menu_mode(previous_mode)
			return
		var identity_before := String(gate.get("identity", ""))
		var backup_path := String(gate.get("backup", ""))
		_delete_save_revealed = false
		_delete_save_identity = ""
		save_settings()
		apply_dock_position()
		build_world()
		if not bootstrap_state(identity_before):
			# The slot was replaced while the fresh colony was being built:
			# bootstrap_state discarded it instead of overwriting the newer
			# save, and latched persist() against the quit flush.
			# A cancelled change leaves no trace: revert the dropdown, the
			# persisted settings, and the layout (PR #618 review).
			sync_dock_option(previous_anchor)
			save_settings()
			apply_dock_position()
			build_world()
			var recovery := _bootstrap_recovery_path
			_bootstrap_recovery_path = ""
			if not recovery.is_empty():
				_push_startup_notice("Dock change cancelled: the save could not be overwritten. The previous save is stranded at %s; close anything using it, then move it back to the save path or delete it, and try again." % recovery)
			else:
				_push_startup_notice("Dock change cancelled: the save changed while the new colony was being built, so the save was not overwritten. Use Load Game to pick the newer colony up, then try again.")
			set_menu_mode(previous_mode)
			return
		push_event("Dock orientation changed. The colony replanned itself for the new strip.")
		# Pushed after bootstrap_state() for the same reason as the New Game
		# path: the fresh event log only exists once state is reseeded.
		# Wording differs from the New Game notice on purpose: an orientation
		# nudge is a change, not the "reset" a New Game is (PR #518 review).
		if not backup_path.is_empty():
			push_event("Backup saved before the change: %s" % backup_path.get_file())
		render_all()
	else:
		save_settings()
		apply_dock_position()
	# Restore whatever popup mode was active before the dock change.
	set_menu_mode(previous_mode)

## The cross-family dock change's backup gate, run under the save lock
## (issue #608). Same gate as New Game: either observation seeing a save
## makes an empty backup a failed snapshot to block on, never a first run to
## erase over (#178, #515, #594, PR #599 review). The lock is released
## before the notice and the UI work the caller does next. Returns the
## gate's verdict: whether the change may proceed, the identity it is bound
## to, and the backup it took.
func _cross_family_dock_gate() -> Dictionary:
	var notice := ""
	var reveal_identity := ""
	var proceed := false
	var identity_before := ""
	var backup_path := ""
	if not GameState._acquire_save_lock_for_write():
		notice = "Dock change cancelled: another Windowstead instance is writing the save, so nothing was changed. Close the other instance or try again in a moment."
	else:
		# A crashed writer can strand the live save in a staging sibling while
		# this instance skipped the startup sweep because the writer held the
		# lock; retry recovery under this gate's lock so the cross-family reset
		# never bootstraps a new colony over an absent destination (issue
		# #618 review). The retry is reentrant: this gate holds the lock.
		GameState.recover_stranded_staging_files()
		var had_live_save := GameState.has_live_save()
		identity_before = GameState.live_save_identity()
		backup_path = GameState.backup_save()
		proceed = true
		if GameState.has_unrecovered_stray(GameState.SAVE_PATH):
			# The retry could not move the stranded save onto the absent path:
			# a first-run reset would write a new colony over it and orphan the
			# sibling, so block like a failed backup instead of proceeding
			# (issue #618 review). No latch: the dock change only runs with no
			# persistable colony in memory.
			proceed = false
			notice = "Dock change cancelled: the previous save could not be recovered from its staging file, so nothing was changed. Try again once the save file is accessible."
		elif backup_path.is_empty() and (had_live_save or not identity_before.is_empty()):
			proceed = false
			if GameState.live_save_identity() != identity_before:
				# The slot changed while the snapshot was failing: binding
				# the escape to a re-read identity could approve deleting a
				# save the player was never warned about (PR #599 review).
				notice = "Dock change cancelled: the save changed while it was being backed up, so nothing was changed. Try the change again to back up the newer save."
			else:
				reveal_identity = identity_before
				notice = "Dock change cancelled: the existing save could not be backed up, so nothing was changed. Free up space or check the save file, then try again — or use Delete Save from the startup menu to clear the un-backable save."
		elif GameState.live_save_identity() != identity_before:
			proceed = false
			# Another writer replaced the save during the backup window, so
			# the snapshot above is not the save this change would overwrite.
			notice = "Dock change cancelled: the save changed while it was being backed up, so nothing was changed. Try the change again to back up the newer save."
		GameState.release_save_lock()
	if not reveal_identity.is_empty():
		_reveal_delete_save(reveal_identity)
	if not notice.is_empty():
		# The dropdown is reverted before the notice, as on the cancel paths
		# this gate replaces.
		sync_dock_option(String(settings.get("dock_anchor", "bottom")))
		_push_startup_notice(notice)
	return {"proceed": proceed, "identity": identity_before, "backup": backup_path}

func update_tick_speed_label() -> void:
	var setting := clampi(int(tick_speed_slider.value), 0, TICK_SPEEDS.size() - 1)
	tick_speed_value.text = TICK_SPEEDS[setting]["label"]

func update_menu_button_text() -> void:
	menu_button.text = "Menu"
	if sidebar_scroll.visible:
		menu_hint.text = "Planning" if pending_build_kind.is_empty() else "Place %s" % cap(pending_build_kind)
	else:
		menu_hint.text = "%d workers active" % active_worker_count()
	build_mode_button.text = "Cancel Build" if not pending_build_kind.is_empty() else "Build"

func active_worker_count() -> int:
	return WorkerCapLogic.count_active_workers(state.get("workers", []))


# ── Simulation facade ─────────────────────────────────────────────────────────
# Thin wrappers so tests and UI code keep calling these on main; the logic
# lives in ColonySim.

func get_extra_workers_count() -> int:
	return sim.get_extra_workers_count()


func apply_food_upkeep() -> void:
	sim.apply_food_upkeep()


func get_food_slowdown_factor() -> float:
	return sim.get_food_slowdown_factor()


func get_low_food_level() -> String:
	return sim.get_low_food_level()


func should_bias_to_food_gathering() -> bool:
	return sim.should_bias_to_food_gathering()


func get_worker_cap() -> int:
	return sim.get_worker_cap()


func can_recruit_worker() -> bool:
	return sim.can_recruit_worker()


func recruit_worker() -> void:
	sim.recruit_worker()
	persist(true)


func _on_recruit_worker_pressed() -> void:
	"""Handle recruit button press — check cap, show food tradeoff, warn when unsafe."""
	if can_recruit_worker():
		recruit_worker()
	else:
		var current: int = state.workers.size()
		var worker_cap := get_worker_cap()
		push_event("Colony at capacity (%d/%d). Build more huts to recruit." % [current, worker_cap])


var stance_buttons: Dictionary = {}
var stance_panel: PanelContainer = null
var stance_desc_label: Label = null

## The panel is built once; renders only sync the pressed states and the
## description label. Rebuilding buttons/styles every tick was pure churn.
func render_stance_toggle() -> void:
	if not is_instance_valid(menu_actions):
		return
	if stance_panel == null:
		_build_stance_panel()
	for stance_key in stance_buttons:
		stance_buttons[stance_key].button_pressed = (colony_stance == String(stance_key))
	stance_desc_label.text = ColonyStance.STANCE_INFO[colony_stance].description

func _build_stance_panel() -> void:
	stance_panel = PanelContainer.new()
	stance_panel.name = "StancePanel"
	stance_panel.add_theme_stylebox_override("panel", DockTheme.make_panel_style(Color(0.11, 0.14, 0.18, 0.92), Color(0.28, 0.34, 0.41, 0.75), 12))
	stance_panel.add_theme_constant_override("margin_left", 14)
	stance_panel.add_theme_constant_override("margin_top", 14)
	stance_panel.add_theme_constant_override("margin_right", 14)
	stance_panel.add_theme_constant_override("margin_bottom", 14)
	
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 6)
	stance_panel.add_child(box)
	
	var title := Label.new()
	title.text = "Colony Stance"
	title.add_theme_font_size_override("font_size", 14)
	title.add_theme_color_override("font_color", Color(0.93, 0.95, 1.0, 0.96))
	box.add_child(title)
	
	var btn_row := HBoxContainer.new()
	btn_row.add_theme_constant_override("separation", 4)
	box.add_child(btn_row)

	stance_buttons.clear()
	for stance_key in ColonyStance.ALL_STANCES:
		var info: Dictionary = ColonyStance.STANCE_INFO[stance_key]
		var btn := Button.new()
		btn.text = info.label
		btn.toggle_mode = true
		btn.button_pressed = (colony_stance == stance_key)
		dock_theme.apply_button_theme(btn)
		btn.add_theme_font_size_override("font_size", 10)
		btn.tooltip_text = info.description
		btn.pressed.connect(func(s = stance_key):
			change_stance(s)
		)
		stance_buttons[stance_key] = btn
		btn_row.add_child(btn)
	
	# Add description label
	stance_desc_label = Label.new()
	stance_desc_label.name = "StanceDescription"
	stance_desc_label.text = ColonyStance.STANCE_INFO[colony_stance].description
	stance_desc_label.add_theme_font_size_override("font_size", 10)
	stance_desc_label.add_theme_color_override("font_color", Color(0.86, 0.9, 0.95, 0.84))
	stance_desc_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	box.add_child(stance_desc_label)

	menu_actions.add_child(stance_panel)


func change_stance(new_stance: String) -> void:
	if not ColonyStance.ALL_STANCES.has(new_stance):
		return
	if new_stance == colony_stance:
		# Re-sync pressed states so clicking the active button doesn't untoggle it.
		render_stance_toggle()
		return
	colony_stance = new_stance
	_mark_dirty()
	var new_label: String = ColonyStance.STANCE_INFO[new_stance].label
	push_event("Colony stance changed to %s. Workers adjust priorities." % new_label)
	render_all()


func render_crew_panel() -> void:
	"""Update the crew panel with current cap, food impact, and recruit button state."""
	if not is_instance_valid(crew_cap_info):
		return

	var current: int = state.workers.size() if state.has("workers") else 0
	var worker_cap := get_worker_cap()
	var extra := get_extra_workers_count()

	# Cap info: show current / cap
	crew_cap_info.text = "%d / %d workers" % [current, worker_cap]

	# Food impact text
	if extra <= 0:
		crew_food_info.text = "Food impact: none"
		crew_food_info.modulate = Color(1, 1, 1, 0.6)
	else:
		var food_cost := extra * Constants.FOOD_PER_EXTRA_WORKER
		crew_food_info.text = "Food impact: +%d per cycle" % food_cost
		# Color-code based on food level
		var food_level := get_low_food_level()
		if food_level == "starving":
			crew_food_info.modulate = Color(1, 0.4, 0.3)
		elif food_level == "low":
			crew_food_info.modulate = Color(1, 0.75, 0.3)
		else:
			crew_food_info.modulate = Color(1, 1, 1, 0.6)

	# Recruit button state
	if can_recruit_worker():
		recruit_button.disabled = false
		recruit_button.text = "Recruit Worker"
	else:
		recruit_button.disabled = true
		recruit_button.text = "At Cap (%d/%d)" % [current, worker_cap]

	# Warning when food is low and trying to recruit
	if crew_warning:
		var food_level := get_low_food_level()
		if food_level == "starving":
			crew_warning.text = "Warning: colony is starving! New workers will worsen this."
			crew_warning.visible = true
		elif food_level == "low" and extra > 0:
			crew_warning.text = "Warning: low food. Adding a worker increases pressure."
			crew_warning.visible = true
		else:
			crew_warning.visible = false

func apply_priority_order() -> void:
	var loaded_order: Array = state.get("priority_order", Constants.DEFAULT_PRIORITY_ORDER)
	priority_order.clear()
	for kind in loaded_order:
		var kind_name := String(kind)
		if Constants.DEFAULT_PRIORITY_ORDER.has(kind_name) and not priority_order.has(kind_name):
			priority_order.append(kind_name)
	for fallback in Constants.DEFAULT_PRIORITY_ORDER:
		if not priority_order.has(fallback):
			priority_order.append(fallback)
	render_priority_controls()

func render_priority_controls() -> void:
	var labels := {
		"gather": gather_rank,
		"haul": haul_rank,
		"build": build_rank,
	}
	for kind in labels.keys():
		labels[kind].text = str(priority_order.find(kind) + 1)
	%GatherUpButton.disabled = priority_order.find("gather") == 0
	%HaulUpButton.disabled = priority_order.find("haul") == 0
	%BuildUpButton.disabled = priority_order.find("build") == 0
	%GatherDownButton.disabled = priority_order.find("gather") == priority_order.size() - 1
	%HaulDownButton.disabled = priority_order.find("haul") == priority_order.size() - 1
	%BuildDownButton.disabled = priority_order.find("build") == priority_order.size() - 1

func move_priority(kind: String, direction: int) -> void:
	var index := priority_order.find(kind)
	if index == -1:
		return
	var target := clampi(index + direction, 0, priority_order.size() - 1)
	if target == index:
		return
	priority_order[index] = priority_order[target]
	priority_order[target] = kind
	state["priority_order"] = priority_order.duplicate()
	_mark_dirty()
	render_priority_controls()
	persist()

func _get_trend(resource_name: String) -> String:
	var current := int(state.resources.get(resource_name, 0))
	var previous := int(prev_resources.get(resource_name, -1))
	if previous < 0:
		return Constants.RESOURCE_TRENDS["stable"]
	elif current > previous:
		return Constants.RESOURCE_TRENDS["rising"]
	elif current < previous:
		return Constants.RESOURCE_TRENDS["falling"]
	else:
		return Constants.RESOURCE_TRENDS["stable"]

func stockpile_summary_text(compact: bool = false) -> String:
	var harvested: Dictionary = state.get("harvested", {})
	var wood := int(state.resources.get("wood", 0))
	var stone := int(state.resources.get("stone", 0))
	var food := int(state.resources.get("food", 0))
	var w_trend := _get_trend("wood")
	var s_trend := _get_trend("stone")
	var f_trend := _get_trend("food")
	# Compact and expanded variants differ only in the Stored/Harvested separator;
	# keeping a single format list stops the two renderings from drifting apart.
	var harvested_sep := "  •  " if compact else "\n"
	return "Stored  W %d %s  S %d %s  F %d %s%sHarvested  W %d  S %d  F %d" % [wood, w_trend, stone, s_trend, food, f_trend, harvested_sep, int(harvested.get("wood", 0)), int(harvested.get("stone", 0)), int(harvested.get("food", 0))]

func tick_seconds_for_setting() -> float:
	var multiplier := Constants.FOCUS_MODE_TICK_MULTIPLIER if settings.get('focus_mode', false) else 1.0
	var setting := int(settings.get("tick_speed", 0))
	if setting < 0 or setting >= TICK_SPEEDS.size():
		return Constants.BASE_TICK_SECONDS * multiplier
	return Constants.BASE_TICK_SECONDS * float(TICK_SPEEDS[setting]["mult"]) * multiplier

func _on_tick() -> void:
	if not game_active or state.is_empty():
		return
	# Reassert window pinning occasionally in case the OS dropped a flag.
	if tick % WINDOW_PIN_REASSERT_TICKS == 0:
		keep_window_pinned()
	sim.process_tick()
	persist()
	render_all()

func _process(delta: float) -> void:
	# Edge snapping: snap window to screen edge when dragging near boundary
	# Reapply dock geometry when screen work area changes
	if _dock_recheck_timer > 0.0:
		_dock_recheck_timer -= delta
		return
	var screen_idx := DisplayServer.window_get_current_screen()
	var current_usable := DisplayServer.screen_get_usable_rect(screen_idx)
	if current_usable != _last_usable_rect:
		_last_usable_rect = current_usable
		apply_dock_position()
	_dock_recheck_timer = DOCK_RECHECK_COOLDOWN
	edge_snap_cooldown = maxf(edge_snap_cooldown - delta, 0.0)
	# Only poll window position/size while the mouse is actually down —
	# edge snapping is a drag-only behavior and the OS queries aren't free.
	if Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT):
		var current_pos := DisplayServer.window_get_position()
		var window_size := DisplayServer.window_get_size()
		if current_pos != drag_start_pos:
			if drag_start_pos == Vector2i(-9999, -9999):
				drag_start_pos = current_pos
			var screen := DisplayServer.window_get_current_screen()
			var usable := DisplayServer.screen_get_usable_rect(screen)
			var right_edge := current_pos.x + window_size.x
			var bottom_edge := current_pos.y + window_size.y
			# One cooldown gate for every edge; each snap re-arms it.
			if edge_snap_cooldown <= 0.0:
				if current_pos.x - usable.position.x <= EDGE_SNAP_THRESHOLD:
					DisplayServer.window_set_position(Vector2i(usable.position.x, current_pos.y))
					edge_snap_cooldown = 0.15
				elif usable.position.x + usable.size.x - right_edge <= EDGE_SNAP_THRESHOLD:
					DisplayServer.window_set_position(Vector2i(int(usable.position.x + usable.size.x - window_size.x), current_pos.y))
					edge_snap_cooldown = 0.15
				elif current_pos.y - usable.position.y <= EDGE_SNAP_THRESHOLD:
					DisplayServer.window_set_position(Vector2i(current_pos.x, usable.position.y))
					edge_snap_cooldown = 0.15
				elif usable.position.y + usable.size.y - bottom_edge <= EDGE_SNAP_THRESHOLD:
					DisplayServer.window_set_position(Vector2i(current_pos.x, int(usable.position.y + usable.size.y - window_size.y)))
					edge_snap_cooldown = 0.15
	render_worker_overlay()

func choose_task(worker: Dictionary) -> Dictionary:
	return sim.choose_task(worker)


func do_gather(worker: Dictionary, task: Dictionary) -> void:
	sim.do_gather(worker, task)


func do_haul(worker: Dictionary, task: Dictionary) -> void:
	sim.do_haul(worker, task)

func begin_build_placement(kind: String) -> void:
	if not is_structure_unlocked(kind):
		push_event("%s is locked. Build the previous upgrade first." % cap(kind))
		return
	pending_build_kind = kind
	world_label.text = "Colony  •  placing %s  •  %s" % [cap(kind), build_cost_text(kind)]
	status_label.text = build_preview_text(kind)
	push_event("Placement mode: click a ground tile for %s." % cap(kind))
	set_menu_mode(MenuMode.CLOSED)
	render_all()

func handle_tile_click(index: int) -> void:
	if pending_build_kind.is_empty():
		return
	var pos := Vector2i(index % grid_w, index / grid_w)
	place_structure_at(pos, pending_build_kind)

func is_near_stockpile(pos: Vector2i) -> bool:
	return sim.is_near_stockpile(pos)

func place_structure_at(pos: Vector2i, kind: String) -> void:
	if String(get_tile(pos).kind) != "ground":
		push_event("That tile is busy. Pick open ground for %s." % cap(kind))
		return
	if is_near_stockpile(pos):
		push_event("Leave some breathing room around the stockpile.")
		return
	if not is_structure_unlocked(kind):
		push_event("%s is locked. Build the previous upgrade first." % cap(kind))
		return
	queue_structure_at(pos, kind)

func queue_structure_at(pos: Vector2i, kind: String) -> void:
	if pos == Vector2i(-1, -1):
		push_event("No room for %s. Dense urban planning strikes again." % kind)
		return
	var zero_costs := ColonySim.zero_cost_map(kind)
	var build := {
		"id": int(state.next_build_id),
		"kind": kind,
		"pos": vec_to_data(pos),
		"delivered": zero_costs.duplicate(),
		"reserved": zero_costs.duplicate(),
		"progress": 0.0,
		"complete": false,
	}
	state.next_build_id = int(state.next_build_id) + 1
	state.builds.append(build)
	_mark_dirty()
	set_tile(pos, {"kind": "foundation", "amount": 0, "resource": "", "build_kind": kind})
	push_event("%s queued. The workers will fake having a plan." % cap(kind))
	pending_build_kind = ""
	hover_tile_index = -1
	set_menu_mode(MenuMode.CLOSED)
	persist(true)
	render_all()

func cancel_build_placement() -> void:
	if pending_build_kind.is_empty():
		return
	pending_build_kind = ""
	hover_tile_index = -1
	set_menu_mode(MenuMode.CLOSED)
	# render_all() → render_header() writes world_label ("Colony" once
	# pending_build_kind is cleared); the removed writes here were dead.
	render_all()

func render_all() -> void:
	# Issue #519: render entry points reachable from always-visible chrome
	# before a colony exists (event drawer toggle, close_menu after a reset)
	# must not read colony-shaped keys off the bare startup state. Gate on
	# has_persistable_colony(), not is_empty(): the #516 no-colony save
	# notice seeds state["events"] = [] into the bare state — non-empty but
	# non-persistable — so is_empty() no longer blocks it (issue #529). A
	# bootstrapped orientation-preview state seeds a resources dictionary,
	# so the _on_dock_side_selected rebuild path still renders.
	if not has_persistable_colony():
		return
	# Always-visible dock chrome.
	render_world()
	render_worker_overlay()
	render_header()
	render_goal()
	render_hud_row()
	render_event_drawer()
	# Popup content only needs rendering while the popup is open; every path
	# that opens it calls render_all() again.
	if sidebar_scroll.visible:
		render_crew_panel()
		render_sidebar()
		render_build_buttons()
		render_stance_toggle()

## Header labels that live in the always-visible dock strip.
func render_header() -> void:
	resource_label.text = stockpile_summary_text(false)
	# Save current resources for trend comparison next tick
	prev_resources = {"wood": int(state.resources.get("wood", 0)), "stone": int(state.resources.get("stone", 0)), "food": int(state.resources.get("food", 0))}
	status_label.text = settlement_status_text()
	world_label.text = "Colony" if pending_build_kind.is_empty() else "Colony  •  click ground for %s" % cap(pending_build_kind)


func render_hud_row() -> void:
	"""Render compact HUD row: worker cap, food warning, active goal progress."""
	if not is_instance_valid(hud_worker_cap):
		return

	var current_workers := active_worker_count()
	var worker_cap_count := get_worker_cap()
	hud_worker_cap.text = "%d / %d" % [current_workers, worker_cap_count]
	hud_worker_cap.visible = true

	# Food/upkeep warning — only show when relevant (low or starving)
	if is_instance_valid(hud_food_warning):
		var food_level := get_low_food_level()
		match food_level:
			"starving":
				hud_food_warning.text = "⚠ STARVING"
				hud_food_warning.visible = true
			"low":
				hud_food_warning.text = "⚠ LOW FOOD"
				hud_food_warning.visible = true
			_:
				hud_food_warning.visible = false

	# Active goal progress — show compactly in HUD row
	if is_instance_valid(hud_goal_label):
		if not active_goal.is_empty():
			hud_goal_label.text = goal_summary_text(true)
			hud_goal_label.visible = true
		else:
			hud_goal_label.visible = false

## Shared goal-text formatting for the HUD row (compact) and sidebar goal label.
func goal_summary_text(compact: bool) -> String:
	var goal_type := String(active_goal.get("type", ""))
	var progress := int(active_goal.get("current_progress", 0))
	var target := int(active_goal.get("target", {}).get("amount", 0))
	var goal_text := ""
	match goal_type:
		RotatingGoal.GOAL_TYPE_RESOURCE:
			var resource := String(active_goal.get("target", {}).get("resource", ""))
			goal_text = "Goal: %s" % cap(resource) if compact else "Goal: Reach %d %s" % [target, resource]
		RotatingGoal.GOAL_TYPE_BUILD:
			var build_kind := String(active_goal.get("target", {}).get("build_kind", ""))
			goal_text = ("Build: %s" if compact else "Goal: Build %s") % cap(build_kind)
		RotatingGoal.GOAL_TYPE_BUILD_COMPLETE:
			goal_text = "Goal: Finish a build"

	# Add progress only when useful (not at 0, not complete)
	var is_complete := RotatingGoal.is_goal_complete(active_goal)
	if target > 0 and progress > 0 and not is_complete:
		goal_text += " (%d/%d)" % [progress, target]
	elif is_complete:
		goal_text += " ✓"
	return goal_text

func render_world() -> void:
	for index in tile_views.size():
		render_tile(index)

func render_tile(index: int) -> void:
	if index < 0 or index >= tile_views.size():
		return
	# Issue #519: tile hover reaches this directly (no render_all gate), and
	# get_tile() dot-accesses state.tiles — guard the cold startup state so
	# hovering the empty strip raises no SCRIPT ERRORs. Gate on
	# has_persistable_colony(), not is_empty(): the #516 save notice seeds a
	# non-empty, non-persistable state that is_empty() no longer blocks
	# (issue #529).
	if not has_persistable_colony():
		return
	var view := tile_views[index]
	var pos := Vector2i(index % grid_w, index / grid_w)
	var tile := get_tile(pos)
	var panel: Panel = view.panel
	var icon_label: Label = view.icon
	var amount_label: Label = view.amount
	# Styleboxes come from a cache keyed by look; skip the override (and the
	# redraw it forces) when the tile's style hasn't changed.
	var style := tile_style(tile, pos)
	if view.get("style") != style:
		view["style"] = style
		panel.add_theme_stylebox_override("panel", style)
	# Label writes are the remaining per-tick churn (audit #333): the text
	# setter marks the control dirty even when the string is identical, so on
	# an idle colony the same icon/amount strings get pushed ~320 times per
	# tick. Cache a render signature per tile and skip both label writes
	# (plus the visibility flag) when nothing that affects them has changed.
	var icon_text := tile_icon(tile, pos)
	var amount_text := tile_amount_text(tile, pos)
	var amount_visible := hover_tile_index == index
	var sig := [icon_text, amount_text, amount_visible]
	if view.get("label_sig") == sig:
		return
	view["label_sig"] = sig
	icon_label.text = icon_text
	amount_label.text = amount_text
	amount_label.visible = amount_visible

# GC-conscious per-frame scratch buffers (audit #292):
# - _overlay_collision_slots / _overlay_used_slots are cleared each frame and reused.
# - _overlay_sprite_cache_frame / _overlay_sprite_cache_carrying store scalar values
#   directly instead of allocating a new Dictionary per stale worker each frame.
var _overlay_collision_slots: Dictionary = {}
var _overlay_used_slots: Dictionary = {}
var _overlay_sprite_cache_frame: Dictionary = {}
var _overlay_sprite_cache_carrying: Dictionary = {}
var _overlay_tile_size := Vector2i.ZERO

func render_worker_overlay() -> void:
	if tile_views.is_empty():
		return
	for child in world_overlay.get_children():
		child.visible = false
	_overlay_collision_slots.clear()
	var workers: Array = state.get("workers", [])
	for worker in workers:
		var slot_pos := data_to_vec(worker.get("pos", vec_to_data(stockpile_pos)))
		_overlay_collision_slots[slot_pos] = int(_overlay_collision_slots.get(slot_pos, 0)) + 1
	_overlay_used_slots.clear()
	
	# Remove sprites for workers no longer in the roster (keyed by stable identity).
	var active_ids: Dictionary = {}
	for worker in workers:
		active_ids[worker_identity(worker)] = true
	var stale_keys: Array = []
	for key in worker_overlay_nodes:
		if not active_ids.has(key):
			stale_keys.append(key)
	for key in stale_keys:
		worker_overlay_nodes[key].queue_free()
		worker_overlay_nodes.erase(key)
		_overlay_sprite_cache_frame.erase(key)
		_overlay_sprite_cache_carrying.erase(key)
	
	var progress := 1.0
	if tick_timer and tick_timer.wait_time > 0.0:
		progress = clampf(1.0 - (tick_timer.time_left / tick_timer.wait_time), 0.0, 1.0)
	var resize_needed := _overlay_tile_size != tile_size
	_overlay_tile_size = tile_size
	# Keyed by a stable per-worker identity (name + spawn_tick) so sprite
	# assignments survive mid-array insertion or removal. Names alone are not
	# unique at 11+ workers, and array indices shift when a worker is removed.
	for worker in workers:
		var key := worker_identity(worker)
		var name := String(worker.get("name", "worker"))
		var sprite: TextureRect
		if worker_overlay_nodes.has(key):
			sprite = worker_overlay_nodes[key]
		else:
			sprite = TextureRect.new()
			sprite.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
			sprite.stretch_mode = TextureRect.STRETCH_SCALE
			world_overlay.add_child(sprite)
			worker_overlay_nodes[key] = sprite
			sprite.custom_minimum_size = Vector2(int(tile_size.x * 0.96), int(tile_size.y * 1.08))
			sprite.size = sprite.custom_minimum_size
		if resize_needed:
			sprite.custom_minimum_size = Vector2(int(tile_size.x * 0.96), int(tile_size.y * 1.08))
			sprite.size = sprite.custom_minimum_size
		sprite.visible = true
		# Reassign the texture only when the animation frame or cargo changed.
		var frame := worker_anim_frame(worker)
		var carrying := carried_resource(worker)
		var texture_stale := true
		if _overlay_sprite_cache_frame.has(key):
			texture_stale = int(_overlay_sprite_cache_frame[key]) != frame or String(_overlay_sprite_cache_carrying.get(key, "")) != carrying
		if texture_stale:
			sprite.texture = worker_texture(name, frame, carrying)
			_overlay_sprite_cache_frame[key] = frame
			_overlay_sprite_cache_carrying[key] = carrying
		var from_pos := data_to_vec(worker.get("prev_pos", worker.get("pos", vec_to_data(stockpile_pos))))
		var to_pos := data_to_vec(worker.get("pos", vec_to_data(stockpile_pos)))
		var from_center := tile_center(from_pos)
		var to_center := tile_center(to_pos)
		var eased := ease(progress, 0.3)
		var draw_pos := from_center.lerp(to_center, eased)
		var slot := int(_overlay_used_slots.get(to_pos, 0))
		_overlay_used_slots[to_pos] = slot + 1
		draw_pos += worker_collision_offset(slot, int(_overlay_collision_slots.get(to_pos, 1)))
		sprite.position = draw_pos - sprite.custom_minimum_size * 0.5

# Stable per-worker identity for overlay sprite keys. Names are not unique at
# 11+ workers (they cycle), and array indices shift when a worker is removed or
# inserted, so the identity combines the name with the tick the worker spawned.
func worker_identity(worker: Dictionary) -> String:
	var name := String(worker.get("name", "worker"))
	var spawn_tick := int(worker.get("spawn_tick", -1))
	return name + ":" + str(spawn_tick)

func worker_collision_offset(slot: int, total: int) -> Vector2:
	var spacing := maxf(8.0, float(tile_size.x) * 0.18)
	return WorkerRenderer.collision_offset(slot, total, spacing)

func tile_center(pos: Vector2i) -> Vector2:
	var index := pos.y * grid_w + pos.x
	if index < 0 or index >= tile_views.size():
		return Vector2.ZERO
	var panel: Control = tile_views[index].panel
	return world_grid.position + panel.position + panel.size * 0.5

func hovered_tile_pos() -> Vector2i:
	if hover_tile_index < 0:
		return Vector2i(-1, -1)
	return Vector2i(hover_tile_index % grid_w, hover_tile_index / grid_w)

func can_place_at(pos: Vector2i, kind: String) -> bool:
	if kind.is_empty() or not is_pos_in_bounds(pos):
		return false
	if String(get_tile(pos).kind) != "ground":
		return false
	if is_near_stockpile(pos):
		return false
	return is_structure_unlocked(kind)

func structure_icon(kind: String) -> String:
	return Constants.STRUCTURE_ICONS.get(kind, "🏗")

func render_goal() -> void:
	if not is_instance_valid(goal_label):
		return
	if active_goal.is_empty():
		goal_label.text = "Goal: —"
		goal_label.visible = false
		return
	goal_label.visible = true
	goal_label.text = goal_summary_text(false)


var _crew_rows: Array = []
var _rendered_event_rev := -1

func render_sidebar() -> void:
	_render_crew_list()
	_render_event_log()

## Crew rows are created once per roster change and updated in place —
## rebuilding four nodes per worker every tick was pure churn.
func _render_crew_list() -> void:
	var workers: Array = state.get("workers", [])
	if _crew_rows.size() != workers.size():
		for child in crew_list.get_children():
			child.queue_free()
		_crew_rows.clear()
		for worker in workers:
			var hbox := HBoxContainer.new()
			hbox.add_theme_constant_override("separation", 6)
			var icon_label := Label.new()
			icon_label.modulate = Color(1, 1, 1, 0.95)
			hbox.add_child(icon_label)
			var name_label := Label.new()
			hbox.add_child(name_label)
			var detail_label := Label.new()
			detail_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			detail_label.modulate = Color(0.86, 0.9, 0.95, 0.84)
			hbox.add_child(detail_label)
			crew_list.add_child(hbox)
			_crew_rows.append({"icon": icon_label, "name": name_label, "detail": detail_label})
	# The idle reason is identical for every idle worker — compute it once.
	var idle_text: String = Constants.WORKER_INTENT_REASONS.get(worker_idle_reason(), "No valid task")
	for i in workers.size():
		var worker: Dictionary = workers[i]
		var row: Dictionary = _crew_rows[i]
		row.icon.text = worker_intent_icon(worker)
		row.name.text = String(worker.name)
		row.name.add_theme_color_override("font_color", Constants.WORKER_BADGE_COLORS.get(worker.name, Color.WHITE))
		row.detail.text = worker_intent_text(worker, idle_text)

## The RichTextLabel log only re-renders when the event list actually changed.
## The rebuild (clear + append_text) would otherwise reset the player's scroll
## position, so the v-scroll value is captured before clear() and written back
## after the append so a new event never snaps an already-scrolling log to the
## top (issue #380). The restore is deferred to the next idle frame: with
## scroll-following on, the layout pass that follows the rebuild would snap the
## bar back to the newest line, so the value must be re-applied after that pass.
func _render_event_log() -> void:
	if _rendered_event_rev == sim.event_rev:
		return
	_rendered_event_rev = sim.event_rev
	var scroll_bar: VScrollBar = event_log.get_v_scroll_bar()
	var saved_scroll := scroll_bar.value if scroll_bar != null else 0.0
	event_log.clear()
	for entry in state.events:
		# validate_save_schema now rejects malformed event entries at load
		# time (issue #392); this guard only keeps the renderer from crashing
		# if a bad entry reaches state via a path that skips validation.
		if not _is_valid_event_entry(entry):
			continue
		event_log.append_text("t%02d  %s\n" % [int(entry.tick), String(entry.get("text", ""))])
	if scroll_bar != null:
		scroll_bar.call_deferred("set_value", saved_scroll)

func render_build_buttons() -> void:
	for child in %BuildButtons.get_children():
		if child is Button:
			var kind := String(child.get_meta("kind"))
			var unlocked := is_structure_unlocked(kind)
			child.disabled = not unlocked
			# Same cost rendering as the tooltip (build_preview_text), so the
			# two cannot drift apart when the cost tables change.
			child.text = "+ Place %s  •  %s" % [cap(kind), build_cost_text(kind)]
			child.tooltip_text = build_preview_text(kind)
	update_build_preview(pending_build_kind if not pending_build_kind.is_empty() else first_visible_build_kind())

func first_visible_build_kind() -> String:
	for child in %BuildButtons.get_children():
		if child is Button:
			return String(child.get_meta("kind"))
	return ""

func update_build_preview(kind: String) -> void:
	if kind.is_empty() or not is_instance_valid(build_preview_label):
		return
	build_preview_label.text = build_preview_text(kind)

func build_cost_text(kind: String) -> String:
	var costs: Dictionary = Constants.BUILD_COSTS.get(kind, {})
	var parts: Array[String] = []
	for resource in costs.keys():
		var amount := int(costs[resource])
		if amount > 0:
			parts.append("%d %s" % [amount, resource])
	return "free" if parts.is_empty() else " / ".join(parts)

func missing_build_resources(kind: String) -> Array[String]:
	var missing: Array[String] = []
	var costs: Dictionary = Constants.BUILD_COSTS.get(kind, {})
	for resource in costs.keys():
		var shortage := int(costs[resource]) - int(state.get("resources", {}).get(resource, 0))
		if shortage > 0:
			missing.append("%d %s" % [shortage, resource])
	return missing

func build_preview_text(kind: String) -> String:
	var missing := missing_build_resources(kind)
	var missing_text := "missing " + ", ".join(missing) if not missing.is_empty() else "available"
	var locked_text := ""
	if not is_structure_unlocked(kind):
		locked_text = "  •  locked until %s" % cap(String(Constants.BUILD_UNLOCKS[kind]))
	return "%s  •  cost %s  •  %s  •  %s%s" % [
		cap(kind),
		build_cost_text(kind),
		missing_text,
		String(Constants.BUILD_EFFECTS.get(kind, "Adds a colony upgrade.")),
		locked_text,
	]

func tile_icon(tile: Dictionary, pos: Vector2i) -> String:
	if not pending_build_kind.is_empty() and pos == hovered_tile_pos():
		return structure_icon(pending_build_kind) if can_place_at(pos, pending_build_kind) else "✕"
	if pos == stockpile_pos:
		return "📦"
	var kind := String(tile.kind)
	if Constants.TILE_ICONS.has(kind):
		return Constants.TILE_ICONS[kind]
	if Constants.STRUCTURE_ICONS.has(kind):
		return structure_icon(kind)
	if kind == "foundation":
		var build := get_build_at_pos(pos)
		if not build.is_empty() and has_costs_delivered(build) and tick % 2 == 0:
			return "🔨"
		return "🏗"
	return ""

func tile_amount_text(tile: Dictionary, pos: Vector2i) -> String:
	if not pending_build_kind.is_empty() and pos == hovered_tile_pos():
		return cap(pending_build_kind).left(4) if can_place_at(pos, pending_build_kind) else "busy"
	if pos == stockpile_pos:
		return "hub"
	var kind := String(tile.kind)
	if Constants.TILE_ICONS.has(kind):
		return str(int(tile.amount))
	if kind == "foundation":
		return cap(String(tile.build_kind)).left(4)
	return Constants.TILE_SHORT_LABELS.get(kind, "")

func carried_resource(worker: Dictionary) -> String:
	var carrying: Dictionary = worker.get("carrying", {})
	for key in ["stone", "wood", "food"]:
		if int(carrying.get(key, 0)) > 0:
			return key
	return ""

func worker_anim_frame(worker: Dictionary) -> int:
	if int(worker.get("break_ticks", 0)) > 0:
		return 0
	var task: Dictionary = worker.get("task", {})
	if task.is_empty():
		return 0 if tick % 10 < 5 else 1
	return tick % 2

func worker_texture(name: String, frame: int, carrying: String = "") -> Texture2D:
	var cache_key := "%s:%d:%s" % [name, frame, carrying]
	if worker_texture_cache.has(cache_key):
		return worker_texture_cache[cache_key]
	var texture := WorkerRenderer.create_texture(name, frame, carrying)
	worker_texture_cache[cache_key] = texture
	return texture

# Style/context plumbing for TileRender. The theme/context dictionaries are
# reused across calls, and finished styleboxes are cached by (kind, accent) —
# the palette is small and fixed, so the cache stays tiny.
var _tile_style_cache: Dictionary = {}
var _tile_style_theme := {
	"TILE_BACKDROPS": Constants.TILE_BACKDROPS,
	"DEFAULT_BACKDROP": Constants.TILE_DEFAULT_BACKDROP,
	"stockpile_pos": Vector2i.ZERO,
}
var _tile_accent_ctx: Dictionary = {}
var _tile_accent_theme := {
	"RESOURCE_COLORS": Constants.RESOURCE_COLORS,
	"STRUCTURE_COLORS": Constants.STRUCTURE_COLORS,
	"TILE_ACCENTS": Constants.TILE_ACCENTS,
}

## Delegates to TileRender.tile_style, passing scene state via context.
func tile_style(tile: Dictionary, pos: Vector2i) -> StyleBoxFlat:
	var accent := tile_accent(tile, pos)
	var kind := String(tile.kind)
	if pos == stockpile_pos:
		kind = "stockpile"
	var key := [kind, accent]
	if _tile_style_cache.has(key):
		return _tile_style_cache[key]
	_tile_style_theme["stockpile_pos"] = stockpile_pos
	var style := TileRender.tile_style(tile, pos, _tile_style_theme, accent)
	_tile_style_cache[key] = style
	return style


## Delegates to TileRender.tile_accent, passing scene state via context.
func tile_accent(tile: Dictionary, pos: Vector2i) -> Color:
	_tile_accent_ctx["pending_build_kind"] = pending_build_kind
	_tile_accent_ctx["hover_pos"] = hovered_tile_pos()
	_tile_accent_ctx["stockpile_pos"] = stockpile_pos
	if not _tile_accent_ctx.has("can_place_fn"):
		_tile_accent_ctx["can_place_fn"] = can_place_at
	return TileRender.tile_accent(tile, pos, _tile_accent_ctx, _tile_accent_theme)


func settlement_status_text() -> String:
	var queued := 0
	var building := 0
	var idle := 0
	var on_break := 0
	for build in state.builds:
		if not bool(build.complete):
			queued += 1
	for worker in state.workers:
		if int(worker.get("break_ticks", 0)) > 0:
			on_break += 1
			continue
		if worker.task.is_empty():
			idle += 1
		elif String(worker.task.kind) == "build":
			building += 1
	var next_unlock := next_unlock_text()
	var status := "Tick %d  •  queued %d  •  building %d  •  idle %d  •  break %d" % [tick, queued, building, idle, on_break]
	# Bottleneck hints for queued builds (issue #27)
	if queued > 0 and building == 0:
		if idle > 0:
			status += "  •  builds stalled: assign builders"
		else:
			status += "  •  builds queued"
	# Goal reward preview (issue #141)
	if not active_goal.is_empty() and active_goal.has("reward"):
		var reward_text = RotatingGoal.get_reward_preview_text(active_goal)
		if not reward_text.is_empty():
			status += "  •  " + reward_text
	return status + "\nNext: " + next_unlock

func next_unlock_text() -> String:
	# Walk Constants.BUILD_UNLOCKS: report the first structure still gated on an
	# incomplete prerequisite, so a new tier only needs a table entry.
	for kind in Constants.BUILD_UNLOCKS:
		var unlock: Variant = Constants.BUILD_UNLOCKS[kind]
		if typeof(unlock) == TYPE_STRING and not is_structure_complete(String(unlock)):
			return "Finish a %s to unlock the %s" % [String(unlock), kind]
	var last_kind := String(Constants.BUILD_UNLOCKS.keys()[-1])
	return "%s tier unlocked. Keep the tiny settlement fed" % cap(last_kind)

func is_save_compatible(loaded: Dictionary) -> bool:
	# The sim reads state.resources unconditionally on the first tick after
	# load (issue #378); a save without a well-typed resources dictionary is
	# incompatible even if its geometry checks out.
	if not loaded.has("resources") or not loaded["resources"] is Dictionary:
		return false
	# The save is sized against the layout it will actually run under — the
	# one its own dock anchor implies — not against whatever the current
	# session happens to use. The gate runs before the anchor switch
	# (issue #466), so it derives those dims itself instead of reading the
	# live grid the switch would have rewritten.
	var dims := grid_dims_for_dock_anchor(loaded_anchor_for(loaded))
	var tiles: Array = loaded.get("tiles", [])
	if tiles.size() != dims.x * dims.y:
		return false
	for worker in loaded.get("workers", []):
		var worker_pos: Variant = worker.get("pos", {})
		# A recruit persisted before the #436 fix (issue #437) has no pos at
		# all; ensure_defaults() heals it right after the state assignment,
		# so the gate must not reject the save over it — and must not hand a
		# malformed value to data_to_vec(), which raises on a dict without x/y.
		if not ColonySim.is_vec_data(worker_pos):
			continue
		if not is_pos_in_bounds_for_grid(data_to_vec(worker_pos), dims):
			return false
		# Issue #477: a worker task target is fed straight to data_to_vec()
		# and get_tile() by the task execution path, and nothing downstream
		# repairs it (ensure_defaults heals only missing/placeholder tasks),
		# so a malformed or out-of-bounds target makes the save incompatible
		# instead of loading a worker that would walk off-grid. A task without
		# a target key is the legacy placeholder shape (issue #437) that
		# ensure_defaults heals right after the gate, so it is tolerated here.
		var task: Variant = worker.get("task", {})
		if task is Dictionary and not (task as Dictionary).is_empty() \
				and (task as Dictionary).has("target"):
			var task_target: Variant = (task as Dictionary).get("target")
			if not ColonySim.is_vec_data(task_target):
				return false
			if not is_pos_in_bounds_for_grid(data_to_vec(task_target), dims):
				return false
	for build in loaded.get("builds", []):
		var build_pos: Variant = build.get("pos", {})
		# A build position that is not a complete vector cannot be measured
		# against the grid, and nothing downstream repairs it (ensure_defaults
		# heals worker shapes only), so the save is rejected instead of
		# loading a build the sim cannot place.
		if not ColonySim.is_vec_data(build_pos):
			return false
		if not is_pos_in_bounds_for_grid(data_to_vec(build_pos), dims):
			return false
	return true

func is_pos_in_bounds_for_grid(pos: Vector2i, dims: Vector2i) -> bool:
	return pos.x >= 0 and pos.x < dims.x and pos.y >= 0 and pos.y < dims.y

func is_pos_in_bounds(pos: Vector2i) -> bool:
	return sim.is_pos_in_bounds(pos)

func has_costs_delivered(build: Dictionary) -> bool:
	return sim.has_costs_delivered(build)

func is_structure_unlocked(kind: String) -> bool:
	return sim.is_structure_unlocked(kind)

func is_structure_complete(kind: String) -> bool:
	return sim.is_structure_complete(kind)


func toggle_event_drawer() -> void:
	event_drawer_visible = not event_drawer_visible
	event_drawer_panel.visible = event_drawer_visible
	render_all()


var _drawer_event_rev := -1
## Cached joined text for the expanded drawer log, plus the signature of the
## last 6 events it was built from (issue #361). The per-render Array + six
## format calls + join() only re-run when that signature changes; an idle
## colony (no recent push_event) pays just the event_rev compare above.
var _drawer_log_text := ""
var _drawer_log_sig := ""
## Test hook: counts how many times the expanded log actually rebuilt its
## lines + join, so tests can assert the cache skips unchanged renders.
var _drawer_log_recomputes := 0

func render_event_drawer() -> void:
	"""Render the compact event drawer: collapsed label + expanded log."""
	if not is_instance_valid(event_drawer_label):
		return
	if _drawer_event_rev == sim.event_rev:
		return
	_drawer_event_rev = sim.event_rev

	# Update collapsed label with latest event
	var events = state.get("events", [])
	if not events.is_empty():
		if _is_valid_event_entry(events[0]):
			var latest_text = String(events[0].get("text", "—"))
			event_drawer_label.text = "Last: " + latest_text
		else:
			event_drawer_label.text = "Last: —"
	else:
		event_drawer_label.text = "Last: —"

	# Update expanded log with recent history (last 6 events). The joined text
	# is cached and only rebuilt when the last 6 events actually changed.
	if is_instance_valid(event_drawer_log):
		var sig := _drawer_log_signature(events)
		if sig != _drawer_log_sig:
			_drawer_log_sig = sig
			var lines := []
			for i in range(mini(events.size(), 6)):
				var entry = events[i]
				# Issue #392: validate_save_schema rejects malformed event
				# entries at load; this keeps the drawer from crashing on an
				# entry that reached state via a path that skips validation.
				if not _is_valid_event_entry(entry):
					continue
				lines.append("t%02d  %s" % [int(entry.tick), String(entry.get("text", ""))])
			_drawer_log_text = "\n".join(lines) if not lines.is_empty() else "No events yet."
			_drawer_log_recomputes += 1
		event_drawer_log.text = _drawer_log_text

## Identity of the last 6 events (size + each tick/text). Cheap to build — no
## per-line format, no join — and only recomputed when event_rev bumped.
func _drawer_log_signature(events: Array) -> String:
	var sig := str(events.size())
	for i in range(mini(events.size(), 6)):
		var entry = events[i]
		# Issue #392: int(entry.tick) would raise on a malformed entry that
		# reached state; skip it (and let the renderers do the same) so the
		# signature stays a cheap, crash-free identity.
		if not _is_valid_event_entry(entry):
			continue
		sig += "|%d:%s" % [int(entry.tick), String(entry.get("text", ""))]
	return sig

## Issue #392: a well-formed event entry is a Dictionary carrying a numeric
## 'tick' and a 'text' key (matching what colony_sim.gd push_event writes and
## what validate_save_schema now enforces at load). Used by the renderers to
## skip malformed entries rather than crash on int(entry.tick).
## Numeric is ColonySim.is_numeric — the same single definition the schema
## gate uses, so the renderer and the validator cannot disagree.
func _is_valid_event_entry(entry) -> bool:
	return entry is Dictionary and "tick" in entry and ColonySim.is_numeric(entry.tick)


func push_event(text: String) -> bool:
	return sim.push_event(text)

## True only when an initialized colony is loaded in memory. Startup leaves
## `state` empty until New Game bootstraps a colony or Load Game passes the
## compatibility gate (is_save_compatible), and both writers seed a well-typed
## resources dictionary. Requiring that shape here — the same one the load
## gate demands — keeps every forced write (startup Exit, desktop close, web
## unload) from clobbering the existing save with the empty startup state
## (issue #513).
func has_persistable_colony() -> bool:
	return not state.is_empty() and state.get("resources", null) is Dictionary

## Save the colony. Debounced on the tick path; pass force=true for explicit
## user actions (save/recruit/placement) and on quit so nothing is lost.
## A true return means "nothing was lost", not "a write happened": the
## no-colony skip and both debounce skips return true without writing.
## Callers that report success to the player must apply their own gate —
## save_game() checks has_persistable_colony() before claiming "Game saved".
func persist(force := false) -> bool:
	# Issue #513: an exit flush at the startup menu must leave the existing
	# save on disk untouched; there is no colony to persist yet. Returning
	# true (not false) keeps quit paths quiet — nothing was lost because
	# nothing existed to lose.
	if not has_persistable_colony():
		return true
	# The #594 gate has blocked a reset over an un-backable live save: the
	# in-memory colony must not be written over it. Return false so quit paths
	# can keep the colony open instead of discarding its unsaved progress.
	if _reset_gate_blocked:
		return false
	# A forced save (explicit Save click, recruit, placement, quit) must
	# always re-attempt the write, even if a previous write failed and left
	# sim.dirty cleared (issue #379). Only the non-forced tick path may skip
	# when nothing has changed since the last persist.
	if not force and not sim.dirty:
		return true
	if not force and tick - _last_persist_tick < PERSIST_INTERVAL_TICKS:
		return true
	_last_persist_tick = tick
	# Stamp the save version so future migrations can detect the format.
	state["priority_order"] = priority_order.duplicate()
	state["dock_anchor"] = String(settings.get("dock_anchor", "bottom"))
	state["save_version"] = GameState.SAVE_VERSION
	if not GameState.save_game(state):
		# Keep sim.dirty set so the next forced save (or the next tick path
		# once the sim mutates) re-attempts the write instead of reporting
		# success without writing (issue #379).
		# Surface the failure to the player exactly once per failed run, so
		# a long streak of debounced failed ticks doesn't spam the feed.
		# Subsequent ticks keep trying; we only re-announce when a save has
		# succeeded since the last failure.
		if not _persist_failure_announced:
			_persist_failure_announced = push_event(_save_failure_notice("Save failed: colony progress is not being persisted.", GameState.SAVE_PATH))
		return false
	# Only clear the dirty flag once the write actually succeeded.
	sim.dirty = false
	_persist_failure_announced = false
	return true

## Browser-invoked unload flush (issue #403). JavaScriptBridge callbacks
## are called with exactly one Array (the converted JS arguments, here the
## unload event), so this wrapper discards them and forces the write —
## calling persist() directly would let the PERSIST_INTERVAL_TICKS debounce
## skip the very progress the unload flush exists to save. persist() itself
## skips the write when no colony is loaded, so closing the tab at the
## startup menu keeps the existing save (issue #513).
func _flush_save_on_unload(_args: Array) -> void:
	# Settings first, same order as exit_game(): persist() carries the notice.
	var settings_saved := flush_settings_save()
	var colony_saved := persist(true)
	if (not settings_saved or not colony_saved) and not _args.is_empty() \
			and _args[0] is JavaScriptObject:
		_args[0].preventDefault()
		_args[0].returnValue = ""

func get_tile(pos: Vector2i) -> Dictionary:
	return sim.get_tile(pos)

func set_tile(pos: Vector2i, data: Dictionary) -> void:
	sim.set_tile(pos, data)

func get_build(id: int) -> Dictionary:
	return sim.get_build(id)

func get_build_at_pos(pos: Vector2i) -> Dictionary:
	return sim.get_build_at_pos(pos)

func data_to_vec(data: Variant) -> Vector2i:
	return ColonySim.data_to_vec(data)

func vec_to_data(pos: Vector2i) -> Dictionary:
	return ColonySim.vec_to_data(pos)

func get_reserved(resource: String) -> int:
	return sim.get_reserved(resource)


# ── Worker intent icons and text (issue #136) ────────────────────────────────

func worker_intent_icon(worker: Dictionary) -> String:
	"""Return the compact emoji icon for a worker's current intent."""
	if int(worker.get("break_ticks", 0)) > 0:
		return Constants.WORKER_INTENT_ICONS.get("break", "☕")
	var task: Dictionary = worker.get("task", {})
	if task.is_empty():
		return Constants.WORKER_INTENT_ICONS.get("idle", "💤")
	var kind := String(task.get("kind", ""))
	match kind:
		"gather":
			var resource := String(task.get("resource", ""))
			return Constants.WORKER_INTENT_ICONS.get(
				"gather_%s" % resource, Constants.WORKER_INTENT_ICONS.get("idle", "💤"))
		"haul": return Constants.WORKER_INTENT_ICONS.get("haul", "📦")
		"build":
			var build_kind := _task_build_kind(task)
			return Constants.WORKER_INTENT_ICONS.get(
				"build_%s" % build_kind, Constants.WORKER_INTENT_ICONS.get("build_hut", "🏗"))
	return Constants.WORKER_INTENT_ICONS.get("idle", "💤")


## Resolve the structure kind a task targets, from the task itself or its build.
func _task_build_kind(task: Dictionary) -> String:
	var build_kind := String(task.get("build_kind", ""))
	if build_kind.is_empty():
		build_kind = String(get_build(int(task.get("build_id", -1))).get("kind", ""))
	return build_kind


func worker_intent_text(worker: Dictionary, idle_text: String = "") -> String:
	"""Return human-readable intent text for a worker, including idle/blocked reasons.

	The idle reason is colony-wide, so render passes with many idle workers
	can compute it once and pass it via idle_text."""
	if int(worker.get("break_ticks", 0)) > 0:
		return "on break"
	var task: Dictionary = worker.get("task", {})
	if task.is_empty():
		if not idle_text.is_empty():
			return idle_text
		return Constants.WORKER_INTENT_REASONS.get(worker_idle_reason(), "No valid task")
	var kind := String(task.get("kind", ""))
	match kind:
		"gather":
			var resource := String(task.get("resource", ""))
			return "gathering %s" % resource if not resource.is_empty() else "gathering"
		"haul":
			var resource := String(task.get("resource", ""))
			if int(task.get("build_id", -1)) >= 0:
				var build := get_build(int(task.build_id))
				if not build.is_empty():
					return "hauling %s to %s" % [resource, build.kind]
			return "hauling %s" % resource
		"build":
			return "building %s" % _task_build_kind(task)
	return "working"


func worker_idle_reason() -> String:
	"""Return the colony-wide reason key for idle workers."""
	for build in state.get("builds", []):
		if not bool(build.complete):
			var costs: Dictionary = Constants.BUILD_COSTS.get(String(build.kind), {})
			var has_pending_haul := false
			for resource in costs.keys():
				var delivered := int(build.delivered.get(resource, 0))
				var cost := int(costs[resource])
				if delivered < cost and int(state.resources.get(resource, 0)) > 0:
					has_pending_haul = true
					break
			if has_pending_haul:
				var stockpile_full := true
				for resource in costs.keys():
					if int(state.resources.get(resource, 0)) == 0:
						stockpile_full = false
						break
				if stockpile_full:
					return "idle_stockpile_full"
				return "idle_no_reachable_build"
	if should_bias_to_food_gathering():
		return "idle_food_priority"
	return "idle_no_task"

func _mark_dirty() -> void:
	"""Set the dirty flag to indicate game state has changed."""
	sim.mark_dirty()

func cap(text: String) -> String:
	return text.substr(0, 1).to_upper() + text.substr(1)
