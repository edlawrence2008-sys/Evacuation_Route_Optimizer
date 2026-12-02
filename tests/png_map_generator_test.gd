extends SceneTree

## PNG map generator tests.
##
##   godot --headless --path . --script res://tests/png_map_generator_test.gd
##
## Covers pixel -> block mapping, alpha holes, brightness heights, the
## blocks-per-pixel scale, flip_z, centred footprints, colour tolerance,
## determinism and the param round-trip.

const Gen = preload("res://scripts/world/PngMapGenerator.gd")

const IMAGE_PATH := "user://png_map_generator_test.png"
const COLOR_IMAGE_PATH := "user://png_map_generator_color_test.png"

var _checks: int = 0
var _failures: int = 0


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	print("=== png map generator ===")

	_test_blocks_mode()
	_test_scale()
	_test_flip_z()
	_test_rotation_and_flips()
	_test_hybrid_mode()
	_test_height_mode()
	_test_alpha_threshold()
	_test_centred_footprint()
	_test_color_tolerance()
	_test_auto_palette()
	_test_params_round_trip()
	_test_determinism()
	_test_world_depth_plane()

	DirAccess.remove_absolute(IMAGE_PATH)
	DirAccess.remove_absolute(COLOR_IMAGE_PATH)

	print("checks=%d failures=%d" % [_checks, _failures])
	print("=== %s ===" % ("PASS" if _failures == 0 else "FAIL"))
	quit(1 if _failures > 0 else 0)


func _expect(condition: bool, label: String, detail: String = "") -> void:
	_checks += 1

	if condition:
		return

	_failures += 1
	print("FAIL: %s%s" % [label, "" if detail.is_empty() else " (%s)" % detail])


func _make_image(width: int, height: int, colors: Array) -> bool:
	return _make_image_to(IMAGE_PATH, width, height, colors)


func _make_image_to(
	path: String,
	width: int,
	height: int,
	colors: Array
) -> bool:
	var image := Image.create(width, height, false, Image.FORMAT_RGBA8)
	image.fill(Color(0, 0, 0, 0))

	for y in height:
		for x in width:
			var index: int = x + y * width

			if index < colors.size():
				image.set_pixel(x, y, colors[index])

	return image.save_png(path) == OK


func _make_generator() -> Gen:
	var generator = Gen.new()
	generator.image_path = IMAGE_PATH
	# Tests use explicit item ids, so the block library is not needed.
	generator.surface_item = 5
	generator.subsurface_item = 6
	generator.default_item = 99
	# Most checks assert the exact fallback item; auto palette has its own test.
	generator.auto_palette = false
	generator.column_depth = 1
	generator.world_depth_enabled = false
	generator.bedrock_enabled = false
	generator.center_on_origin = false
	generator.rotation = 0
	generator.flip_x = false
	generator.flip_z = false
	generator.origin = Vector2i.ZERO
	generator.alpha_threshold = 0.5
	return generator


func _cells_at(generator: Gen, chunk: Vector2i) -> Dictionary:
	var cells := {}
	var entries: Array = generator.generate_column(chunk, {
		"chunk_size": 16,
		"min_y": -256,
		"max_y": 255,
	})

	for entry: Dictionary in entries:
		var position: Vector3i = entry["position"]
		cells[Vector2i(position.x, position.z)] = int(entry["item"])

	return cells


func _test_blocks_mode() -> void:
	var image_ok := _make_image(4, 3, [
		Color(1, 0, 0, 1), Color(0, 1, 0, 1), Color(0, 0, 1, 1), Color(0, 0, 0, 0),
		Color(1, 0, 0, 1), Color(0, 1, 0, 1), Color(0, 0, 1, 1), Color(0, 0, 0, 0),
		Color(1, 0, 0, 1), Color(0, 1, 0, 1), Color(0, 0, 1, 1), Color(0, 0, 0, 0),
	])
	_expect(image_ok, "blocks: image written")

	var generator = _make_generator()
	generator.mode = Gen.Mode.BLOCKS
	generator.base_height = 7
	generator.color_map = {"#ff0000": 10, "#00ff00": 11}
	generator.invalidate()

	_expect(generator.covers(0, 0), "blocks: covers first pixel")
	_expect(generator.covers(3, 2), "blocks: covers last pixel")
	_expect(not generator.covers(4, 0), "blocks: stops at right edge")
	_expect(not generator.covers(0, 3), "blocks: stops at far edge")

	var cells := _cells_at(generator, Vector2i(0, 0))
	_expect(cells.get(Vector2i(0, 0), -1) == 10, "blocks: red pixel -> item 10")
	_expect(cells.get(Vector2i(1, 0), -1) == 11, "blocks: green pixel -> item 11")
	_expect(cells.get(Vector2i(2, 0), -1) == 99, "blocks: unmatched pixel -> default")
	_expect(not cells.has(Vector2i(3, 0)), "blocks: transparent pixel is empty")
	_expect(cells.size() == 9, "blocks: transparent column skipped", str(cells.size()))

	var column: Dictionary = generator.sample_column(0, 0)
	_expect(int(column.get("height", -1)) == 7, "blocks: flat height")
	_expect(int(column.get("surface_item", -1)) == 10, "blocks: sample surface item")


func _test_scale() -> void:
	var image_ok := _make_image(2, 2, [
		Color(1, 0, 0, 1), Color(0, 1, 0, 1),
		Color(0, 0, 1, 1), Color(1, 1, 0, 1),
	])
	_expect(image_ok, "scale: image written")

	var generator = _make_generator()
	generator.mode = Gen.Mode.BLOCKS
	generator.blocks_per_pixel = 3
	generator.color_map = {
		"#ff0000": 10,
		"#00ff00": 11,
		"#0000ff": 12,
		"#ffff00": 13,
	}
	generator.invalidate()

	_expect(generator.get_map_size() == Vector2i(6, 6), "scale: footprint 3x")
	_expect(generator.covers(5, 5), "scale: covers last block")
	_expect(not generator.covers(6, 5), "scale: bound at 3x")

	_expect(
		int(generator.sample_column(0, 0).get("surface_item", -1)) == 10,
		"scale: pixel expands to 3x3"
	)
	_expect(
		int(generator.sample_column(2, 2).get("surface_item", -1)) == 10,
		"scale: same pixel past 1-1"
	)
	_expect(
		int(generator.sample_column(3, 0).get("surface_item", -1)) == 11,
		"scale: next pixel starts at x=3"
	)
	_expect(
		int(generator.sample_column(0, 3).get("surface_item", -1)) == 12,
		"scale: next row starts at z=3"
	)
	_expect(
		generator.get_footprint_chunk_count() == 1,
		"scale: one chunk footprint"
	)


func _test_flip_z() -> void:
	var image_ok := _make_image(1, 2, [
		Color(1, 0, 0, 1),
		Color(0, 1, 0, 1),
	])
	_expect(image_ok, "flip: image written")

	var generator = _make_generator()
	generator.mode = Gen.Mode.BLOCKS
	generator.flip_z = true
	generator.color_map = {"#ff0000": 10, "#00ff00": 11}
	generator.invalidate()

	_expect(
		int(generator.sample_column(0, 0).get("surface_item", -1)) == 11,
		"flip: row 0 becomes far z"
	)
	_expect(
		int(generator.sample_column(0, 1).get("surface_item", -1)) == 10,
		"flip: last row becomes near z"
	)


func _test_rotation_and_flips() -> void:
	var image_ok := _make_image(3, 2, [
		Color(1, 0, 0, 1), Color(0, 1, 0, 1), Color(0, 0, 1, 1),
		Color(1, 1, 0, 1), Color(1, 0, 1, 1), Color(0, 1, 1, 1),
	])
	_expect(image_ok, "transform: image written")

	var generator = _make_generator()
	generator.mode = Gen.Mode.BLOCKS
	generator.color_map = {
		"#ff0000": 10,
		"#00ff00": 11,
		"#0000ff": 12,
		"#ffff00": 13,
		"#ff00ff": 14,
		"#00ffff": 15,
	}
	generator.invalidate()

	_expect(
		generator.get_map_size() == Vector2i(3, 2),
		"transform: unrotated size"
	)
	_expect(
		int(generator.sample_column(0, 0).get("surface_item", -1)) == 10,
		"transform: unrotated top-left"
	)

	generator.rotation = 90
	generator.invalidate()
	_expect(
		generator.get_map_size() == Vector2i(2, 3),
		"transform: 90 deg swaps width and height"
	)
	_expect(
		int(generator.sample_column(0, 0).get("surface_item", -1)) == 13,
		"transform: 90 deg bottom-left -> top-left"
	)
	_expect(
		int(generator.sample_column(1, 0).get("surface_item", -1)) == 10,
		"transform: 90 deg top-left -> top-right"
	)

	generator.rotation = 0
	generator.flip_x = true
	generator.invalidate()
	_expect(
		int(generator.sample_column(0, 0).get("surface_item", -1)) == 12,
		"transform: flip E-W mirrors columns"
	)
	_expect(
		int(generator.sample_column(2, 0).get("surface_item", -1)) == 10,
		"transform: flip E-W far column"
	)

	generator.flip_x = false
	generator.flip_z = true
	generator.invalidate()
	_expect(
		int(generator.sample_column(0, 0).get("surface_item", -1)) == 13,
		"transform: flip N-S mirrors rows"
	)
	_expect(
		int(generator.sample_column(0, 1).get("surface_item", -1)) == 10,
		"transform: flip N-S far row"
	)

	generator.rotation = 90
	generator.flip_x = true
	generator.flip_z = false
	generator.invalidate()
	_expect(
		int(generator.sample_column(0, 0).get("surface_item", -1)) == 10,
		"transform: rotation then flip E-W"
	)
	_expect(
		int(generator.sample_column(1, 0).get("surface_item", -1)) == 13,
		"transform: rotation then flip E-W far"
	)


func _test_hybrid_mode() -> void:
	var height_ok := _make_image(2, 1, [
		Color(0, 0, 0, 1),
		Color(1, 1, 1, 1),
	])
	var color_ok := _make_image_to(COLOR_IMAGE_PATH, 4, 1, [
		Color(1, 0, 0, 1),
		Color(1, 0, 0, 1),
		Color(0, 1, 0, 1),
		Color(0, 1, 0, 1),
	])
	_expect(height_ok and color_ok, "hybrid: images written")

	var generator = _make_generator()
	generator.apply_params({
		"mode": Gen.Mode.HYBRID,
		"color_image_path": COLOR_IMAGE_PATH,
		"color_map": {"#ff0000": 10, "#00ff00": 11},
		"base_height": 2,
		"height_range": 10,
		"auto_palette": false,
	})

	var left: Dictionary = generator.sample_column(0, 0)
	var right: Dictionary = generator.sample_column(1, 0)
	_expect(
		int(left.get("height", -1)) == 2,
		"hybrid: black height pixel -> base height"
	)
	_expect(
		int(right.get("height", -1)) == 12,
		"hybrid: white height pixel -> base + range"
	)
	_expect(
		int(left.get("surface_item", -1)) == 10,
		"hybrid: colour image red -> item 10"
	)
	_expect(
		int(right.get("surface_item", -1)) == 11,
		"hybrid: colour image green -> item 11"
	)

	# Without a second image, HYBRID falls back to the height image colours.
	generator.color_image_path = ""
	generator.invalidate()
	_expect(
		int(generator.sample_column(0, 0).get("surface_item", -1)) == 99,
		"hybrid: missing colour image falls back to default"
	)


func _test_height_mode() -> void:
	var image_ok := _make_image(2, 1, [
		Color(0, 0, 0, 1),
		Color(1, 1, 1, 1),
	])
	_expect(image_ok, "height: image written")

	var generator = _make_generator()
	generator.mode = Gen.Mode.HEIGHT
	generator.base_height = 2
	generator.height_range = 10
	generator.color_map = {"#ffffff": 21}
	generator.invalidate()

	_expect(
		int(generator.sample_column(0, 0).get("height", -1)) == 2,
		"height: black -> base"
	)
	_expect(
		int(generator.sample_column(1, 0).get("height", -1)) == 12,
		"height: white -> base + range"
	)
	_expect(
		int(generator.sample_column(0, 0).get("surface_item", -1)) == 5,
		"height: unmatched uses surface item"
	)
	_expect(
		int(generator.sample_column(1, 0).get("surface_item", -1)) == 21,
		"height: colour match overrides surface"
	)


func _test_alpha_threshold() -> void:
	var image_ok := _make_image(1, 1, [Color(1, 0, 0, 0.4)])
	_expect(image_ok, "alpha: image written")

	var generator = _make_generator()
	generator.mode = Gen.Mode.BLOCKS
	generator.alpha_threshold = 0.2
	generator.invalidate()
	_expect(
		int(generator.sample_column(0, 0).get("surface_item", -1)) == 99,
		"alpha: above threshold kept"
	)

	generator.alpha_threshold = 0.5
	generator.invalidate()
	_expect(
		generator.sample_column(0, 0).is_empty(),
		"alpha: below threshold empty"
	)


func _test_centred_footprint() -> void:
	var image_ok := _make_image(3, 3, [Color(1, 1, 1, 1)])
	_expect(image_ok, "centre: image written")

	var generator = _make_generator()
	generator.mode = Gen.Mode.BLOCKS
	generator.center_on_origin = true
	generator.invalidate()

	_expect(
		generator.get_map_size() == Vector2i(3, 3),
		"centre: map size"
	)
	_expect(generator.covers(-1, -1), "centre: origin pixel")
	_expect(generator.covers(1, 1), "centre: last pixel")
	_expect(not generator.covers(-2, 0), "centre: left outside")
	_expect(not generator.covers(2, 2), "centre: right outside")


func _test_color_tolerance() -> void:
	var image_ok := _make_image(1, 1, [Color(1, 0.05, 0, 1)])
	_expect(image_ok, "tolerance: image written")

	var generator = _make_generator()
	generator.mode = Gen.Mode.BLOCKS
	generator.color_map = {"#ff0000": 10}
	generator.color_tolerance = 0.0
	generator.invalidate()
	_expect(
		int(generator.sample_column(0, 0).get("surface_item", -1)) == 99,
		"tolerance: exact rejects near match"
	)

	generator.color_tolerance = 0.1
	generator.invalidate()
	_expect(
		int(generator.sample_column(0, 0).get("surface_item", -1)) == 10,
		"tolerance: near match accepted"
	)


func _test_auto_palette() -> void:
	var image_ok := _make_image(1, 1, [Color(0.2, 0.7, 0.1, 1)])
	_expect(image_ok, "auto: image written")

	var generator = _make_generator()
	generator.mode = Gen.Mode.BLOCKS
	generator.auto_palette = true
	generator.color_map = {}
	generator.invalidate()

	var item := int(generator.sample_column(0, 0).get("surface_item", -1))
	_expect(
		item >= 0 and item != 99,
		"auto: photo colour gets a nearest block",
		str(item)
	)

	# An explicit colour map must still win over the auto palette.
	generator.color_map = {"#33b31a": 7}
	generator.invalidate()
	_expect(
		int(generator.sample_column(0, 0).get("surface_item", -1)) == 7,
		"auto: explicit colour map wins"
	)


func _test_params_round_trip() -> void:
	var image_ok := _make_image(2, 2, [Color(0.5, 0.5, 0.5, 1)])
	_expect(image_ok, "params: image written")

	var source = _make_generator()
	source.mode = Gen.Mode.BLOCKS
	source.blocks_per_pixel = 2
	source.base_height = 4
	source.origin = Vector2i(3, 5)
	source.color_map = {"#808080": 42}
	source.invalidate()

	var params := source.get_params()
	var copy = Gen.new()
	copy.apply_params(params)
	copy.invalidate()

	_expect(copy.image_path == source.image_path, "params: image path")
	_expect(copy.blocks_per_pixel == 2, "params: blocks per pixel")
	_expect(copy.origin == Vector2i(3, 5), "params: origin")
	_expect(copy.mode == Gen.Mode.BLOCKS, "params: mode")
	_expect(copy.get_map_size() == source.get_map_size(), "params: map size")
	_expect(
		int(copy.sample_column(3, 5).get("surface_item", -1)) == 42,
		"params: colour map survived"
	)


func _test_determinism() -> void:
	var image_ok := _make_image(2, 2, [
		Color(0, 0, 0, 1), Color(1, 1, 1, 1),
		Color(1, 1, 1, 1), Color(0, 0, 0, 1),
	])
	_expect(image_ok, "determinism: image written")

	var first = _make_generator()
	first.mode = Gen.Mode.HEIGHT
	first.height_range = 8
	first.invalidate()

	var second = _make_generator()
	second.mode = Gen.Mode.HEIGHT
	second.height_range = 8
	second.invalidate()

	var a := _cells_at(first, Vector2i(0, 0))
	var b := _cells_at(second, Vector2i(0, 0))
	var c := _cells_at(first, Vector2i(0, 0))

	_expect(a == b, "determinism: two instances agree")
	_expect(a == c, "determinism: repeated calls agree")

	var heights: Array = []

	for z in 2:
		for x in 2:
			heights.append(int(first.sample_column(x, z).get("height", -1)))

	var expected: Array = [0, 8, 8, 0]

	_expect(heights == expected, "determinism: heights follow brightness", str(heights))


func _test_world_depth_plane() -> void:
	var fresh = Gen.new()
	_expect(
		fresh.world_depth_enabled and fresh.world_depth_y == -16,
		"png world_depth: enabled by default at y=-16",
		"%s / %s" % [fresh.world_depth_enabled, fresh.world_depth_y]
	)

	var ok := _make_image(2, 1, [Color(0, 0, 0, 1), Color(1, 1, 1, 1)])
	_expect(ok, "png world_depth: image written")

	var gen = _make_generator()
	gen.mode = Gen.Mode.HEIGHT
	gen.height_range = 4
	gen.world_depth_enabled = true
	gen.world_depth_y = -6
	gen.bedrock_enabled = true
	gen.bedrock_block = ""
	gen.bedrock_item = 7
	gen.invalidate()

	var entries: Array = gen.generate_column(Vector2i.ZERO, {"chunk_size": 16, "min_y": -256, "max_y": 255})
	var ys_col0: Dictionary = {}
	var ys_col1: Dictionary = {}
	for entry: Dictionary in entries:
		var p: Vector3i = entry["position"]
		if p.x == 0 and p.z == 0:
			ys_col0[p.y] = int(entry["item"])
		elif p.x == 1 and p.z == 0:
			ys_col1[p.y] = int(entry["item"])

	_expect(int(ys_col0.get(-6, -1)) == 7 and int(ys_col1.get(-6, -1)) == 7, "png world_depth: both columns bedrock at y=-6")
	_expect(ys_col0.size() == 7 and ys_col1.size() == 11, "png world_depth: column depths 7 (y=0..-6) and 11 (y=4..-6)", "%s / %s" % [ys_col0.size(), ys_col1.size()])
