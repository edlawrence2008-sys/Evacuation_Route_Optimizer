class_name PngMapGenerator
extends "res://scripts/world/WorldGenerator.gd"

## Bounded terrain imported from a PNG image.
##
## Two ways to read the image:
##   BLOCKS  (default) – every pixel is one flat surface block at `base_height`,
##             and the pixel colour chooses the block through `color_map`. This
##             is the tilemap/floor-plan mode and matches "1 pixel = 1 block".
##   HEIGHT  – pixel brightness becomes terrain height, so a greyscale image
##             works as a classic heightmap. Optional colour matches can still
##             choose the surface block ("paint" the material).
##   HYBRID  – brightness of `image_path` sets the height while a second
##             `color_image_path` supplies the block colours. This is the
##             heightmap + legend/tilemap workflow.
##
## `blocks_per_pixel` scales the image: 1 (the default) maps one pixel to one
## world block, 2 makes every pixel a 2 x 2 block plateau, and so on. The map
## footprint is `image size * blocks_per_pixel`, optionally centred on the
## world origin.
##
## In BLOCKS mode, pixels that miss `color_map` can fall back to the nearest
## normal block colour in the project library (`auto_palette`). That is what
## makes aerial photos and satellite images usable without hand-authoring a
## colour table; turn it off for a strict authored palette.
##
## Purity: the image is decoded once into packed per-pixel caches. Generation is
## then a pure function of (cache, params, x, z) and safe to run on a worker
## thread. Call `invalidate()` after editing exported fields directly.
##
## Real-world limits: a 1024 x 1024 image is 1,048,576 samples and roughly 16 MB
## of Color data while decoding. Keep imported maps modest (256-512 px per side)
## unless the machine can afford the column depth that follows.

const SIZE_CHUNK: int = 16
const BLOCK_LIBRARY_PATH := "res://resources/blocks/.tres"
const BLOCK_MATERIALS = preload("res://scripts/block_materials.gd")
## Preview generation is skipped above this pixel count so the settings dialog
## stays responsive on very large imports.
const MAX_PREVIEW_PIXELS: int = 1000000
## SaveManager waits for the whole footprint before saving. Above this many
## non-empty chunks the map is too big for a single wait window, so report 0
## (unknown) and let the streamer fill the rest in as the player explores.
const MAX_FULL_WAIT_CHUNKS: int = 1024

enum Mode {
	## Pixel brightness drives height (black = base_height, white = base_height +
	## height_range). Works with greyscale heightmaps.
	HEIGHT,
	## Every pixel is a flat block at base_height; colour chooses the block.
	BLOCKS,
	## Height from `image_path` brightness, blocks from `color_image_path`
	## colours. The colour image may be a different resolution; it is sampled to
	## the height image.
	HYBRID,
}

@export_group("Image")
## PNG on disk. Accepts `res://`, `user://` or an absolute path.
@export_file("*.png") var image_path: String = ""
## Optional second PNG for HYBRID mode: its colours choose the blocks while
## `image_path` supplies the height. Any resolution is accepted; it is sampled
## to the height image.
@export_file("*.png") var color_image_path: String = ""
## World blocks per image pixel, both horizontally and vertically.
@export_range(1, 64, 1) var blocks_per_pixel: int = 1
## Clockwise rotation applied to the image: 0, 90, 180 or 270 degrees.
@export_range(0, 270, 90) var rotation: int = 0
## Flip the final map left/right (east-west) after rotation.
@export var flip_x: bool = false
## Flip the final map top/bottom (north-south) after rotation.
@export var flip_z: bool = false
## Pixels with alpha below this value are treated as empty (no block).
@export_range(0.0, 1.0, 0.01) var alpha_threshold: float = 0.5

@export_group("Placement")
## Centre the imported footprint on the world origin.
@export var center_on_origin: bool = true
## Top-left world cell when `center_on_origin` is off.
@export var origin: Vector2i = Vector2i.ZERO

@export_group("Shape")
@export var mode: Mode = Mode.BLOCKS
## Height of BLOCKS-mode floors and the dark end of HEIGHT-mode terrain.
@export var base_height: int = 0
## Height added for a fully white pixel in HEIGHT mode.
@export_range(0, 256, 1) var height_range: int = 24
## When true (new default), fills subsurface blocks down to a standardized
## flat bedrock plane at `world_depth_y` instead of a thin floating shell.
@export var world_depth_enabled: bool = true
@export var world_depth_y: int = -16
## Solid blocks emitted under each surface (surface + subsurface stack).
@export_range(1, 64, 1) var column_depth: int = 3

@export_group("Blocks")
@export var surface_item: int = 44
## Optional block name override for the height-map surface. Empty uses
## `surface_item`.
@export var surface_block: String = ""
@export var subsurface_item: int = 44
@export var subsurface_block: String = ""
## BLOCKS-mode fallback for pixels that do not match `color_map`.
@export var default_item: int = -1
@export var default_block: String = ""

@export_group("Colour map")
## Maps a pixel colour to a block. Keys are hex strings ("#8b5a2b", "8b5a2b")
## or Godot colour names ("red"); values are block names ("concrete") or item
## ids. Unmatched pixels use `default_block` (BLOCKS mode) or the terrain
## surface block (HEIGHT mode).
@export var color_map: Dictionary = {}
## Maximum per-channel RGB difference accepted as a colour match. 0 = exact.
@export_range(0.0, 1.0, 0.001) var color_tolerance: float = 0.02
## In BLOCKS mode, pixels that do not match `color_map` fall back to the nearest
## normal block colour in the project library. This keeps photos and aerial maps
## from collapsing into one flat default block.
@export var auto_palette: bool = true

# Decoded image caches. `_pixel_*` are row-major: index = x + y * width.
var _image_size: Vector2i = Vector2i.ZERO
var _pixel_height: PackedInt32Array = PackedInt32Array()
var _pixel_item: PackedInt32Array = PackedInt32Array()
var _pixel_empty: PackedByteArray = PackedByteArray()
## Chunks that contain at least one non-transparent pixel. Counting the whole
## bounding rect would make SaveManager wait for empty border chunks.
var _populated_chunk_count: int = 0
var _ready: bool = false
var _load_failed: bool = false
var _load_mutex := Mutex.new()

# One decoded RGBA8 image per source file, shared by every generator instance
# that asks for it. SaveManager builds a recipe more than once (version pin,
# live streamer, spawn probe); without this the PNG would be decoded each time.
static var _image_cache: Dictionary = {}
static var _image_cache_mutex := Mutex.new()

# Nearest-colour fallback for photo/aerial imports, built from the average
# albedo colour of every normal block group in the project library.
static var _auto_palette_ready: bool = false
static var _auto_palette_colors: Array[Color] = []
static var _auto_palette_items: PackedInt32Array = PackedInt32Array()
static var _block_colors: Dictionary = {}
static var _auto_palette_mutex := Mutex.new()


func get_id() -> String:
	return "png_map_v1"


func get_version() -> int:
	return 1


func get_params() -> Dictionary:
	return {
		"noise_seed": noise_seed,
		"image_path": image_path,
		"color_image_path": color_image_path,
		"blocks_per_pixel": blocks_per_pixel,
		"rotation": _normalize_rotation(rotation),
		"flip_x": flip_x,
		"flip_z": flip_z,
		"alpha_threshold": alpha_threshold,
		"center_on_origin": center_on_origin,
		"origin": [origin.x, origin.y],
		"mode": int(mode),
		"base_height": base_height,
		"height_range": height_range,
		"world_depth_enabled": world_depth_enabled,
		"world_depth_y": world_depth_y,
		"column_depth": column_depth,
		"surface_item": surface_item,
		"surface_block": surface_block,
		"subsurface_item": subsurface_item,
		"subsurface_block": subsurface_block,
		"default_item": default_item,
		"default_block": default_block,
		"color_map": _normalized_color_map(),
		"color_tolerance": color_tolerance,
		"auto_palette": auto_palette,
		"bedrock_enabled": bedrock_enabled,
		"bedrock_item": bedrock_item,
		"bedrock_block": bedrock_block,
	}


func apply_params(params: Dictionary) -> void:
	super.apply_params(params)

	image_path = String(params.get("image_path", image_path))
	color_image_path = String(params.get("color_image_path", color_image_path))
	blocks_per_pixel = maxi(1, int(params.get("blocks_per_pixel", blocks_per_pixel)))
	rotation = _normalize_rotation(int(params.get("rotation", rotation)))
	flip_x = bool(params.get("flip_x", flip_x))
	flip_z = bool(params.get("flip_z", flip_z))
	alpha_threshold = clampf(
		float(params.get("alpha_threshold", alpha_threshold)),
		0.0,
		1.0
	)

	var origin_value: Variant = params.get("origin", null)
	if origin_value is Array and (origin_value as Array).size() >= 2:
		origin = Vector2i(int(origin_value[0]), int(origin_value[1]))

	center_on_origin = bool(params.get("center_on_origin", center_on_origin))
	mode = int(params.get("mode", mode)) as Mode
	base_height = int(params.get("base_height", base_height))
	height_range = maxi(0, int(params.get("height_range", height_range)))
	world_depth_enabled = bool(params.get("world_depth_enabled", world_depth_enabled))
	world_depth_y = int(params.get("world_depth_y", world_depth_y))
	column_depth = maxi(1, int(params.get("column_depth", column_depth)))
	surface_item = int(params.get("surface_item", surface_item))
	surface_block = String(params.get("surface_block", surface_block))
	subsurface_item = int(params.get("subsurface_item", subsurface_item))
	subsurface_block = String(params.get("subsurface_block", subsurface_block))
	default_item = int(params.get("default_item", default_item))
	default_block = String(params.get("default_block", default_block))
	color_tolerance = clampf(
		float(params.get("color_tolerance", color_tolerance)),
		0.0,
		1.0
	)
	auto_palette = bool(params.get("auto_palette", auto_palette))

	var map_value: Variant = params.get("color_map", null)
	if map_value is Dictionary:
		color_map = (map_value as Dictionary).duplicate(true)

	invalidate()

	# SaveManager applies params on the main thread; decoding here keeps texture
	# loading off the chunk worker threads and reports a bad path immediately.
	if not image_path.strip_edges().is_empty():
		_ensure_loaded()


## Call after assigning exported fields directly. The inspector cannot tell the
## generator that the image or palette changed.
func invalidate() -> void:
	_ready = false
	_load_failed = false


## Image dimensions in pixels, {0,0} when nothing is loaded.
func get_image_size() -> Vector2i:
	_ensure_loaded()
	return _image_size


## True when the configured path decoded into usable pixels.
func has_image() -> bool:
	_ensure_loaded()
	return not _load_failed and _image_size.x > 0 and _image_size.y > 0


## Footprint in world blocks after rotation.
func get_map_size() -> Vector2i:
	_ensure_loaded()
	return _transformed_size() * maxi(1, blocks_per_pixel)


func _effective_origin() -> Vector2i:
	var size := _transformed_size() * maxi(1, blocks_per_pixel)

	if center_on_origin:
		return -Vector2i(int(size.x * 0.5), int(size.y * 0.5))

	return origin


static func _normalize_rotation(value: int) -> int:
	var normalized := ((value % 360) + 360) % 360
	return (int(round(float(normalized) / 90.0)) * 90) % 360


func _rotation_index() -> int:
	return int(_normalize_rotation(rotation) / 90.0)


## Image dimensions after rotation: 90/270 swap width and height.
func _transformed_size() -> Vector2i:
	if _rotation_index() % 2 == 1:
		return Vector2i(_image_size.y, _image_size.x)

	return _image_size


## Source pixel -> transformed (world-plan) pixel. Rotation is applied first,
## then the east-west/north-south flips, so the UI labels match the preview.
func _transformed_pixel_at(x: int, y: int) -> Vector2i:
	var width: int = _image_size.x
	var height: int = _image_size.y
	var quadrant: int = _rotation_index()
	var rotated_width: int = height if quadrant % 2 == 1 else width
	var rotated_height: int = width if quadrant % 2 == 1 else height
	var rotated_x: int = x
	var rotated_y: int = y

	match quadrant:
		1:
			rotated_x = height - 1 - y
			rotated_y = x
		2:
			rotated_x = width - 1 - x
			rotated_y = height - 1 - y
		3:
			rotated_x = y
			rotated_y = width - 1 - x

	var tx: int = rotated_width - 1 - rotated_x if flip_x else rotated_x
	var ty: int = rotated_height - 1 - rotated_y if flip_z else rotated_y
	return Vector2i(tx, ty)


## Nearest-neighbour sample of the separate colour image at the same relative
## position as the height image. Works for any second-image resolution.
static func _sample_color_image(
	image: Image,
	x: int,
	y: int,
	width: int,
	height: int
) -> Color:
	var color_width: int = image.get_width()
	var color_height: int = image.get_height()

	if color_width <= 0 or color_height <= 0 or width <= 0 or height <= 0:
		return Color(0, 0, 0, 0)

	var source_x: int = clampi(
		int(float(x) * float(color_width) / float(width)),
		0,
		color_width - 1
	)
	var source_y: int = clampi(
		int(float(y) * float(color_height) / float(height)),
		0,
		color_height - 1
	)
	return image.get_pixel(source_x, source_y)


## Transformed (world-plan) pixel -> source pixel. Inverse of the above.
func _source_pixel_at(tx: int, ty: int) -> Vector2i:
	var width: int = _image_size.x
	var height: int = _image_size.y
	var quadrant: int = _rotation_index()
	var rotated_width: int = height if quadrant % 2 == 1 else width
	var rotated_height: int = width if quadrant % 2 == 1 else height
	var rotated_x: int = rotated_width - 1 - tx if flip_x else tx
	var rotated_y: int = rotated_height - 1 - ty if flip_z else ty

	match quadrant:
		1:
			return Vector2i(rotated_y, height - 1 - rotated_x)
		2:
			return Vector2i(width - 1 - rotated_x, height - 1 - rotated_y)
		3:
			return Vector2i(width - 1 - rotated_y, rotated_x)

	return Vector2i(rotated_x, rotated_y)


func covers(x: int, z: int) -> bool:
	_ensure_loaded()

	if _image_size.x <= 0 or _image_size.y <= 0:
		return false

	var start := _effective_origin()
	var size := get_map_size()

	return (
		x >= start.x
		and x < start.x + size.x
		and z >= start.y
		and z < start.y + size.y
	)


func covers_chunk(chunk: Vector2i) -> bool:
	_ensure_loaded()

	if _image_size.x <= 0 or _image_size.y <= 0:
		return false

	var start := _effective_origin()
	var size := get_map_size()
	var chunk_origin := chunk * SIZE_CHUNK

	return (
		chunk_origin.x < start.x + size.x
		and chunk_origin.x + SIZE_CHUNK > start.x
		and chunk_origin.y < start.y + size.y
		and chunk_origin.y + SIZE_CHUNK > start.y
	)


func get_footprint_chunk_count() -> int:
	_ensure_loaded()

	if _populated_chunk_count > MAX_FULL_WAIT_CHUNKS:
		return 0

	return _populated_chunk_count


func get_footprint_chunk_rect() -> Rect2i:
	_ensure_loaded()

	if _image_size.x <= 0 or _image_size.y <= 0:
		return Rect2i()

	var start := _effective_origin()
	var size := get_map_size()

	var min_chunk := Vector2i(
		floori(float(start.x) / float(SIZE_CHUNK)),
		floori(float(start.y) / float(SIZE_CHUNK))
	)
	var max_chunk := Vector2i(
		floori(float(start.x + size.x - 1) / float(SIZE_CHUNK)),
		floori(float(start.y + size.y - 1) / float(SIZE_CHUNK))
	)

	return Rect2i(min_chunk, max_chunk - min_chunk + Vector2i.ONE)


func sample_column(x: int, z: int) -> Dictionary:
	if not covers(x, z):
		return {}

	var index := _pixel_index(x, z)

	if _pixel_empty[index] != 0:
		return {}

	return {
		"height": _pixel_height[index],
		"surface_item": _pixel_item[index],
		"subsurface_item": _subsurface_item_id(),
		"depth": maxi(1, column_depth),
	}


func prepare_for_threads() -> void:
	super.prepare_for_threads()
	_ensure_loaded()
	_ensure_auto_palette()
	_surface_item_id()
	_subsurface_item_id()


## Direct zero-dictionary column fill into a VoxelSectionStore.
func generate_into_store(
	chunk: Vector2i,
	store,
	context: Dictionary = {}
) -> void:
	_ensure_loaded()

	if _image_size.x <= 0 or _image_size.y <= 0:
		return

	var chunk_size: int = int(context.get("chunk_size", 16))
	var min_y: int = int(context.get("min_y", -256))
	var max_y: int = int(context.get("max_y", 255))
	var start := _effective_origin()
	var map_size := get_map_size()
	var chunk_origin: Vector2i = chunk * chunk_size
	var depth: int = maxi(1, column_depth)
	var subsurface: int = _subsurface_item_id()
	var bedrock: int = resolved_bedrock_item()
	var can_fill_range: bool = chunk_size == 16 and store.has_method("fill_column_range")

	for local_x in chunk_size:
		var world_x: int = chunk_origin.x + local_x

		if world_x < start.x or world_x >= start.x + map_size.x:
			continue

		for local_z in chunk_size:
			var world_z: int = chunk_origin.y + local_z

			if world_z < start.y or world_z >= start.y + map_size.y:
				continue

			var index := _pixel_index(world_x, world_z)

			if _pixel_empty[index] != 0:
				continue

			var top: int = _pixel_height[index]
			var surface: int = _pixel_item[index]
			var bottom_y: int = top - depth + 1
			var bedrock_y: int = top - depth
			if world_depth_enabled:
				var bedrock_plane_y: int = clampi(world_depth_y, min_y, max_y)
				bedrock_y = mini(bedrock_plane_y, top - 1)
				bottom_y = bedrock_y + 1

			if can_fill_range:
				var sub_from: int = maxi(bottom_y, min_y)
				var sub_to: int = mini(top - 1, max_y)
				if sub_from <= sub_to:
					store.fill_column_range(
						chunk,
						local_x,
						local_z,
						sub_from,
						sub_to,
						subsurface,
						0
					)
				if top >= min_y and top <= max_y:
					store.set_cell(Vector3i(world_x, top, world_z), surface, 0)
			else:
				for y: int in range(top, bottom_y - 1, -1):
					if y < min_y or y > max_y:
						continue
					store.set_cell(
						Vector3i(world_x, y, world_z),
						surface if y == top else subsurface,
						0
					)

			if bedrock >= 0 and bedrock_y >= min_y and bedrock_y <= max_y:
				store.set_cell(Vector3i(world_x, bedrock_y, world_z), bedrock, 0)


func generate_column(
	chunk: Vector2i,
	context: Dictionary = {}
) -> Array:
	var result: Array = []

	_ensure_loaded()

	if _image_size.x <= 0 or _image_size.y <= 0:
		return result

	var chunk_size: int = int(context.get("chunk_size", 16))
	var min_y: int = int(context.get("min_y", -256))
	var max_y: int = int(context.get("max_y", 255))
	var start := _effective_origin()
	var map_size := get_map_size()
	var chunk_origin: Vector2i = chunk * chunk_size
	var depth: int = maxi(1, column_depth)
	var subsurface: int = _subsurface_item_id()

	for local_x in chunk_size:
		var world_x: int = chunk_origin.x + local_x

		if world_x < start.x or world_x >= start.x + map_size.x:
			continue

		for local_z in chunk_size:
			var world_z: int = chunk_origin.y + local_z

			if world_z < start.y or world_z >= start.y + map_size.y:
				continue

			var index := _pixel_index(world_x, world_z)

			if _pixel_empty[index] != 0:
				continue

			var top: int = _pixel_height[index]
			var surface: int = _pixel_item[index]
			var bottom_y: int = top - depth + 1
			var bedrock_y: int = top - depth
			if world_depth_enabled:
				var bedrock_plane_y: int = clampi(world_depth_y, min_y, max_y)
				bedrock_y = mini(bedrock_plane_y, top - 1)
				bottom_y = bedrock_y + 1

			for y: int in range(top, bottom_y - 1, -1):
				if y < min_y or y > max_y:
					continue

				result.append({
					"position": Vector3i(world_x, y, world_z),
					"item": surface if y == top else subsurface,
					"orientation": 0,
				})

			_append_bedrock(
				result,
				world_x,
				world_z,
				bedrock_y,
				min_y,
				max_y
			)

	return result


# ---------------------------------------------------------------------------
# Image decoding
# ---------------------------------------------------------------------------

func _ensure_loaded() -> void:
	if _ready:
		return

	_load_mutex.lock()

	if not _ready:
		_build_cache()
		_ready = true

	_load_mutex.unlock()


func _build_cache() -> void:
	_image_size = Vector2i.ZERO
	_pixel_height = PackedInt32Array()
	_pixel_item = PackedInt32Array()
	_pixel_empty = PackedByteArray()
	_populated_chunk_count = 0
	_load_failed = false

	var path := image_path.strip_edges()

	if path.is_empty():
		return

	var image := _cached_image(path)

	if image == null:
		_load_failed = true
		push_warning("PngMapGenerator: could not load image: %s" % path)
		return

	var width: int = image.get_width()
	var height: int = image.get_height()

	if width <= 0 or height <= 0:
		_load_failed = true
		return

	var count: int = width * height
	_pixel_height.resize(count)
	_pixel_item.resize(count)
	_pixel_empty.resize(count)
	_image_size = Vector2i(width, height)

	var palette_colors: Array[Color] = []
	var palette_items: PackedInt32Array = PackedInt32Array()

	for key: Variant in color_map:
		var color := _parse_color(key)
		var item := _resolve_block(color_map[key])

		if color.a < 0.0 or item < 0:
			continue

		palette_colors.append(color)
		palette_items.append(item)

	var auto_colors: Array[Color] = []
	var auto_items := PackedInt32Array()

	if auto_palette and mode != Mode.HEIGHT:
		_ensure_auto_palette()
		auto_colors = _auto_palette_colors
		auto_items = _auto_palette_items

	var height_surface: int = _surface_item_id()

	var fallback := _default_item_id()

	if fallback < 0:
		fallback = height_surface

	var tolerance: float = color_tolerance
	var scale: int = maxi(1, blocks_per_pixel)
	var start := _effective_origin()
	var populated_chunks: Dictionary = {}
	var color_source: Image = null

	if mode == Mode.HYBRID:
		var color_path := color_image_path.strip_edges()

		if not color_path.is_empty():
			color_source = _cached_image(color_path)

	if color_source == image:
		color_source = null

	for y in height:
		var row: int = y * width

		for x in width:
			var index: int = row + x
			var height_pixel: Color = image.get_pixel(x, y)
			var color_pixel: Color = height_pixel

			if color_source != null:
				color_pixel = _sample_color_image(
					color_source,
					x,
					y,
					width,
					height
				)

			var empty: bool = height_pixel.a < alpha_threshold

			if color_source != null and color_pixel.a < alpha_threshold:
				empty = true

			if empty:
				_pixel_empty[index] = 1
				_pixel_height[index] = 0
				_pixel_item[index] = -1
				continue

			# Mark every chunk this pixel's block square touches, so a scaled map
			# still reports an accurate "chunks to wait for" count.
			var transformed := _transformed_pixel_at(x, y)
			var world_x0: int = start.x + transformed.x * scale
			var world_z0: int = start.y + transformed.y * scale
			var chunk_x0: int = floori(float(world_x0) / float(SIZE_CHUNK))
			var chunk_x1: int = floori(
				float(world_x0 + scale - 1) / float(SIZE_CHUNK)
			)
			var chunk_z0: int = floori(float(world_z0) / float(SIZE_CHUNK))
			var chunk_z1: int = floori(
				float(world_z0 + scale - 1) / float(SIZE_CHUNK)
			)

			for chunk_x in range(chunk_x0, chunk_x1 + 1):
				for chunk_z in range(chunk_z0, chunk_z1 + 1):
					populated_chunks[Vector2i(chunk_x, chunk_z)] = true

			var matched: int = _match_color(
				color_pixel,
				palette_colors,
				palette_items,
				tolerance
			)

			if matched < 0 and not auto_colors.is_empty():
				# Tolerance 1.0 always accepts the nearest palette entry.
				matched = _match_color(
					color_pixel,
					auto_colors,
					auto_items,
					1.0
				)

			if mode == Mode.HEIGHT:
				var luminance: float = clampf(
					height_pixel.get_luminance(),
					0.0,
					1.0
				)
				_pixel_height[index] = (
					base_height
					+ int(round(luminance * float(maxi(0, height_range))))
				)
				_pixel_item[index] = matched if matched >= 0 else height_surface
			elif mode == Mode.HYBRID:
				var luminance: float = clampf(
					height_pixel.get_luminance(),
					0.0,
					1.0
				)
				_pixel_height[index] = (
					base_height
					+ int(round(luminance * float(maxi(0, height_range))))
				)
				_pixel_item[index] = matched if matched >= 0 else fallback
			else:
				_pixel_height[index] = base_height
				_pixel_item[index] = matched if matched >= 0 else fallback

	_populated_chunk_count = populated_chunks.size()


## Shared, read-only decoded image for a source file. The path is re-keyed when
## the file's modification time changes, so re-importing an edited PNG works.
static func _cached_image(path: String) -> Image:
	var key := "%s|%s" % [path, _file_signature(path)]

	_image_cache_mutex.lock()

	if _image_cache.has(key):
		var cached: Image = _image_cache[key]
		_image_cache_mutex.unlock()
		return cached

	_image_cache_mutex.unlock()

	var image := _decode_image(path)

	if image != null:
		_image_cache_mutex.lock()
		_image_cache[key] = image
		_image_cache_mutex.unlock()

	return image


## Content signature so replacing an image within the same second (or a test
## writing several images to one path) cannot reuse a stale decode.
static func _file_signature(path: String) -> String:
	var md5 := FileAccess.get_md5(path)

	if not md5.is_empty():
		return md5

	return "%d:%d" % [
		FileAccess.get_modified_time(path),
		FileAccess.get_size(path),
	]


static func _decode_image(path: String) -> Image:
	var image: Image = null

	if path.begins_with("res://") and ResourceLoader.exists(path):
		var resource: Resource = load(path)

		if resource is Texture2D:
			image = (resource as Texture2D).get_image()
		elif resource is Image:
			image = resource as Image
	elif not FileAccess.file_exists(path):
		return null

	if image == null:
		image = Image.load_from_file(path)

	if image == null:
		return null

	# Never mutate an Image owned by the resource cache or a texture.
	image = image.duplicate() as Image

	if image.is_compressed() and image.decompress() != OK:
		return null

	if image.get_format() != Image.FORMAT_RGBA8:
		image.convert(Image.FORMAT_RGBA8)

	return image


## Small top-down preview of the cached block/height output for the New Map
## dialog. Returns null when the image is missing, too large, or not decodable.
func build_preview(max_size: int = 180) -> Image:
	_ensure_loaded()

	if _image_size.x <= 0 or _image_size.y <= 0:
		return null
	if _image_size.x * _image_size.y > MAX_PREVIEW_PIXELS:
		return null

	var source := _cached_image(image_path.strip_edges())

	if source == null:
		return null

	_ensure_auto_palette()

	var transformed := _transformed_size()
	var max_dim: int = maxi(transformed.x, transformed.y)
	var scale: float = maxf(1.0, float(max_dim) / float(maxi(1, max_size)))
	var out_w: int = maxi(1, int(float(transformed.x) / scale))
	var out_h: int = maxi(1, int(float(transformed.y) / scale))
	var preview := Image.create(out_w, out_h, false, Image.FORMAT_RGBA8)
	preview.fill(Color(0, 0, 0, 0))
	var range_inv: float = 1.0 / float(maxi(1, height_range))
	var color_preview: Image = null

	if mode == Mode.HYBRID:
		var color_path := color_image_path.strip_edges()

		if not color_path.is_empty():
			color_preview = _cached_image(color_path)

	for py in out_h:
		var ty: int = mini(transformed.y - 1, int(float(py) * scale))

		for px in out_w:
			var tx: int = mini(transformed.x - 1, int(float(px) * scale))
			var source_pixel := _source_pixel_at(tx, ty)
			var index: int = source_pixel.y * _image_size.x + source_pixel.x

			if _pixel_empty[index] != 0:
				continue

			var source_color: Color = source.get_pixel(
				source_pixel.x,
				source_pixel.y
			)

			if color_preview != null:
				source_color = _sample_color_image(
					color_preview,
					source_pixel.x,
					source_pixel.y,
					_image_size.x,
					_image_size.y
				)

			var color := source_color

			if mode == Mode.BLOCKS:
				var item: int = _pixel_item[index]

				if _block_colors.has(item):
					color = _block_colors[item]
			else:
				var height: float = (
					float(_pixel_height[index] - base_height) * range_inv
				)
				var shade: float = 0.45 + clampf(height, 0.0, 1.0) * 0.55
				color = Color(
					source_color.r * shade,
					source_color.g * shade,
					source_color.b * shade,
					1.0
				)

			preview.set_pixel(px, py, color)

	return preview


static func _ensure_auto_palette() -> void:
	if _auto_palette_ready:
		return

	_auto_palette_mutex.lock()

	if not _auto_palette_ready:
		_build_auto_palette()
		_auto_palette_ready = true

	_auto_palette_mutex.unlock()


static func _build_auto_palette() -> void:
	_auto_palette_colors.clear()
	_auto_palette_items = PackedInt32Array()
	_block_colors.clear()

	if not ResourceLoader.exists(BLOCK_LIBRARY_PATH):
		return

	var library := load(BLOCK_LIBRARY_PATH) as MeshLibrary

	if library == null:
		return

	var seen: Dictionary = {}

	for id: int in library.get_item_list():
		var item_name := String(library.get_item_name(id))
		var lower := item_name.to_lower()

		if BLOCK_MATERIALS.variant_of(item_name) != "block":
			continue
		if lower.contains("debug") or lower.contains("bottomtrim"):
			continue
		if lower.contains("colorbase"):
			continue

		var group := BLOCK_MATERIALS.block_group_id(item_name)

		if group.is_empty() or seen.has(group):
			continue

		var color := _average_mesh_color(library.get_item_mesh(id))

		if color.a <= 0.0:
			continue

		seen[group] = true
		_auto_palette_colors.append(color)
		_auto_palette_items.append(id)
		_block_colors[id] = color


static func _average_mesh_color(mesh: Mesh) -> Color:
	if mesh == null:
		return Color(0, 0, 0, 0)

	var total := Vector3.ZERO
	var samples := 0

	for surface in mesh.get_surface_count():
		var material := mesh.surface_get_material(surface)

		if not material is BaseMaterial3D:
			continue

		var texture := (material as BaseMaterial3D).albedo_texture

		if not texture is Texture2D:
			continue

		var image := (texture as Texture2D).get_image()

		if image == null:
			continue

		image = image.duplicate() as Image

		if image.is_compressed() and image.decompress() != OK:
			continue

		image.convert(Image.FORMAT_RGBA8)

		var step_x: int = maxi(1, int(float(image.get_width()) / 16.0))
		var step_y: int = maxi(1, int(float(image.get_height()) / 16.0))

		for y in range(0, image.get_height(), step_y):
			for x in range(0, image.get_width(), step_x):
				var pixel: Color = image.get_pixel(x, y)

				if pixel.a <= 0.1:
					continue

				total += Vector3(pixel.r, pixel.g, pixel.b)
				samples += 1

	if samples == 0:
		return Color(0, 0, 0, 0)

	total /= float(samples)
	return Color(total.x, total.y, total.z, 1.0)


func _pixel_index(world_x: int, world_z: int) -> int:
	var start := _effective_origin()
	var scale: float = float(maxi(1, blocks_per_pixel))
	var transformed := _transformed_size()
	var pixel_x: int = floori(float(world_x - start.x) / scale)
	var pixel_z: int = floori(float(world_z - start.y) / scale)

	pixel_x = clampi(pixel_x, 0, maxi(0, transformed.x - 1))
	pixel_z = clampi(pixel_z, 0, maxi(0, transformed.y - 1))

	var source := _source_pixel_at(pixel_x, pixel_z)
	return source.y * _image_size.x + source.x


func _match_color(
	pixel: Color,
	colors: Array[Color],
	items: PackedInt32Array,
	tolerance: float
) -> int:
	var best_item: int = -1
	var best_distance: float = tolerance

	for index in colors.size():
		var candidate: Color = colors[index]
		var distance: float = maxf(
			absf(pixel.r - candidate.r),
			maxf(
				absf(pixel.g - candidate.g),
				absf(pixel.b - candidate.b)
			)
		)

		if distance <= best_distance:
			best_distance = distance
			best_item = items[index]

	return best_item


## Manifest-safe copy: JSON cannot represent a Color key, and non-string keys
## would not survive the round-trip through `apply_params`.
func _normalized_color_map() -> Dictionary:
	var result: Dictionary = {}

	for key: Variant in color_map:
		var text_key := String(key)

		if key is Color:
			text_key = "#" + (key as Color).to_html(false)

		result[text_key] = color_map[key]

	return result


## `surface_block` wins when set; otherwise the explicit item id is used.
func _surface_item_id() -> int:
	if not surface_block.strip_edges().is_empty():
		return BLOCK_IDS.id_for_name(surface_block)
	return surface_item


func _subsurface_item_id() -> int:
	if not subsurface_block.strip_edges().is_empty():
		return BLOCK_IDS.id_for_name(subsurface_block)
	if subsurface_item >= 0:
		return subsurface_item
	return _surface_item_id()


func _default_item_id() -> int:
	if not default_block.strip_edges().is_empty():
		return BLOCK_IDS.id_for_name(default_block)
	if default_item >= 0:
		return default_item
	return -1


static func _parse_color(value: Variant) -> Color:
	if value is Color:
		return value as Color
	return Color.from_string(String(value).strip_edges(), Color(-1, -1, -1, -1))


static func _resolve_block(value: Variant) -> int:
	if value is int:
		return int(value) if int(value) >= 0 else -1
	if value is float:
		return int(value) if int(value) >= 0 else -1
	if not value is String:
		return -1

	var name := String(value).strip_edges()

	if name.is_empty():
		return -1
	if name.is_valid_int():
		return maxi(int(name), -1)
	return BLOCK_IDS.id_for_name(name)
