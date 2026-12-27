## Regression tests for scripts/worker_renderer.gd (issue #616).
## Pure pixel and ring math — no scene tree, no DisplayServer.
##
## Run: godot --headless --path . --script res://tests/test_worker_renderer.gd

extends "res://tests/test_case.gd"

const WorkerRenderer := preload("res://scripts/worker_renderer.gd")
const C := preload("res://scripts/constants.gd")


func run_tests() -> void:
	test_texture_is_12_by_14()
	test_badge_accent_follows_worker_name()
	test_unknown_worker_name_falls_back_to_white()
	test_cargo_pixels_only_when_carrying()
	test_cargo_color_depends_on_resource()
	test_walk_frame_legs_alternate()
	test_texture_is_deterministic_per_key()
	test_collision_offset_zero_when_solo()
	test_collision_offsets_share_one_ring()
	test_collision_offsets_are_evenly_spaced()
	test_collision_offsets_never_overlap_above_six()


func test_texture_is_12_by_14() -> void:
	var texture := WorkerRenderer.create_texture("Jun", 0)
	assert_eq(texture.get_width(), 12, "worker texture width is 12")
	assert_eq(texture.get_height(), 14, "worker texture height is 14")


func test_badge_accent_follows_worker_name() -> void:
	# The body block (x 3..8, y 4..9) is painted with the badge accent, and
	# no later draw pass touches (5, 6).
	for worker_name: String in C.WORKER_BADGE_COLORS:
		var image := WorkerRenderer.create_texture(worker_name, 0).get_image()
		assert_eq(image.get_pixel(5, 6), C.WORKER_BADGE_COLORS[worker_name],
			"body accent for %s comes from WORKER_BADGE_COLORS" % worker_name)


func test_unknown_worker_name_falls_back_to_white() -> void:
	var image := WorkerRenderer.create_texture("Nobody", 0).get_image()
	assert_eq(image.get_pixel(5, 6), Color.WHITE, "unknown worker name falls back to white accent")


func test_cargo_pixels_only_when_carrying() -> void:
	# Cargo occupies x 0..2, y 5..8; x 2 is the arm column, so the cargo-only
	# pixels are x 0..1.
	var empty := WorkerRenderer.create_texture("Jun", 0).get_image()
	var area_clear := true
	for y in range(5, 9):
		for x in range(0, 2):
			if empty.get_pixel(x, y).a != 0.0:
				area_clear = false
	assert_true(area_clear, "cargo area stays transparent when carrying is empty")

	var loaded := WorkerRenderer.create_texture("Jun", 0, "wood").get_image()
	assert_eq(loaded.get_pixel(0, 6), Color("#8b5a2b"), "carrying wood paints the cargo area")
	assert_eq(loaded.get_pixel(5, 6), empty.get_pixel(5, 6), "carrying does not repaint the body")


func test_cargo_color_depends_on_resource() -> void:
	var wood := WorkerRenderer.create_texture("Jun", 0, "wood").get_image()
	var food := WorkerRenderer.create_texture("Jun", 0, "food").get_image()
	var stone := WorkerRenderer.create_texture("Jun", 0, "stone").get_image()
	assert_eq(wood.get_pixel(0, 6), Color("#8b5a2b"), "wood cargo uses the wood color")
	assert_eq(food.get_pixel(0, 6), Color("#6fbf73"), "food cargo uses the food color")
	assert_eq(stone.get_pixel(0, 6), Color("#9aa3aa"), "stone cargo uses the default cargo color")


func test_walk_frame_legs_alternate() -> void:
	# Even frames stand on (4,10)/(7,10); odd frames shift to (5,10)/(6,10).
	# (4,10) and (5,10) therefore flip between opaque shadow and transparent.
	var even := WorkerRenderer.create_texture("Jun", 0).get_image()
	var odd := WorkerRenderer.create_texture("Jun", 1).get_image()
	assert_ne(even.get_pixel(4, 10), odd.get_pixel(4, 10), "left leg pixel differs between even and odd frames")
	assert_ne(even.get_pixel(5, 10), odd.get_pixel(5, 10), "right leg pixel differs between even and odd frames")
	assert_true(even.get_pixel(4, 10).a > 0.0 and odd.get_pixel(4, 10).a == 0.0,
		"even frame paints the left leg, odd frame leaves it clear")
	assert_true(odd.get_pixel(5, 10).a > 0.0 and even.get_pixel(5, 10).a == 0.0,
		"odd frame paints the shifted leg, even frame leaves it clear")


func test_texture_is_deterministic_per_key() -> void:
	var first := WorkerRenderer.create_texture("Kai", 1, "food").get_image()
	var second := WorkerRenderer.create_texture("Kai", 1, "food").get_image()
	var identical := true
	for y in 14:
		for x in 12:
			if first.get_pixel(x, y) != second.get_pixel(x, y):
				identical = false
	assert_true(identical, "same (name, frame, carrying) key yields identical pixels")


func test_collision_offset_zero_when_solo() -> void:
	assert_eq(WorkerRenderer.collision_offset(0, 1, 8.0), Vector2.ZERO, "total 1 returns zero offset")
	assert_eq(WorkerRenderer.collision_offset(0, 0, 8.0), Vector2.ZERO, "total 0 returns zero offset")
	assert_eq(WorkerRenderer.collision_offset(3, -2, 8.0), Vector2.ZERO, "negative total returns zero offset")


func test_collision_offsets_share_one_ring() -> void:
	var spacing := 8.0
	var radius := spacing * 1.25
	for total: int in [2, 4, 8]:
		var on_ring := true
		for slot: int in total:
			var offset := WorkerRenderer.collision_offset(slot, total, spacing)
			if abs(offset.length() - radius) > 0.0001:
				on_ring = false
		assert_true(on_ring, "every slot of a %d-worker crowd sits on the ring radius" % total)


func test_collision_offsets_are_evenly_spaced() -> void:
	var total := 6
	var step := TAU / float(total)
	var angles: Array[float] = []
	for slot: int in total:
		var offset := WorkerRenderer.collision_offset(slot, total, 8.0)
		angles.append(fposmod(atan2(offset.y, offset.x), TAU))
	angles.sort()
	for i: int in angles.size():
		var gap := fposmod(angles[(i + 1) % angles.size()] - angles[i], TAU)
		assert_true(abs(gap - step) < 0.0001,
			"ring gap %d of %d equals one %d-th of a turn" % [i, total, total])


func test_collision_offsets_never_overlap_above_six() -> void:
	# The old fixed six-offset table wrapped and overlapped above six occupants.
	var total := 8
	var offsets: Array[Vector2] = []
	for slot: int in total:
		offsets.append(WorkerRenderer.collision_offset(slot, total, 8.0))
	var distinct := true
	for i: int in offsets.size():
		for j: int in range(i + 1, offsets.size()):
			if offsets[i].distance_to(offsets[j]) < 0.0001:
				distinct = false
	assert_true(distinct, "8 workers on one tile get 8 distinct offsets")