class_name FlatGenerator
extends "res://scripts/world/WorldGenerator.gd"

## Reproduces the shipped starter platform (and the previous
## `ChunkStreamer._make_flat_chunk` behaviour) through the generator interface.
##
## Defaults match `Maps/test.tscn`: a 10 x 8 floor at y = 0, item 44, spanning
## x = -5..4 and z = -3..4 (80 cells). Set `infinite` for an unbounded plane.

enum Fill { SINGLE_LAYER, SOLID_COLUMN }

@export var floor_y: int = 0
@export var surface_item: int = 44
## Optional block name override for the top layer ("grass_normal"). Resolved
## through BlockIds; empty means `surface_item` is used.
@export var surface_block: String = ""
## Block used under the surface when filling a solid column. -1 keeps the
## surface block all the way down.
@export var subsurface_item: int = -1
@export var subsurface_block: String = ""
@export var origin_x: int = -5
@export var origin_z: int = -3
@export var size_x: int = 10
@export var size_z: int = 8
@export var infinite: bool = false
@export var fill: Fill = Fill.SINGLE_LAYER
@export var column_depth: int = 1


func get_id() -> String:
	return "flat_v1"


func get_version() -> int:
	return 2


func get_params() -> Dictionary:
	return {
		"noise_seed": noise_seed,
		"floor_y": floor_y,
		"surface_item": surface_item,
		"surface_block": surface_block,
		"subsurface_item": subsurface_item,
		"subsurface_block": subsurface_block,
		"origin_x": origin_x,
		"origin_z": origin_z,
		"size_x": size_x,
		"size_z": size_z,
		"infinite": infinite,
		"fill": int(fill),
		"column_depth": column_depth,
		"bedrock_enabled": bedrock_enabled,
		"bedrock_item": bedrock_item,
		"bedrock_block": bedrock_block,
	}


func apply_params(params: Dictionary) -> void:
	super.apply_params(params)
	floor_y = int(params.get("floor_y", floor_y))
	surface_item = int(params.get("surface_item", surface_item))
	surface_block = String(params.get("surface_block", surface_block))
	subsurface_item = int(params.get("subsurface_item", subsurface_item))
	subsurface_block = String(params.get("subsurface_block", subsurface_block))
	origin_x = int(params.get("origin_x", origin_x))
	origin_z = int(params.get("origin_z", origin_z))
	size_x = int(params.get("size_x", size_x))
	size_z = int(params.get("size_z", size_z))
	infinite = bool(params.get("infinite", infinite))
	fill = int(params.get("fill", fill)) as Fill
	column_depth = maxi(1, int(params.get("column_depth", column_depth)))


## `surface_block` wins when set; otherwise the explicit item id is used.
## Resolution is a dictionary lookup inside BlockIds, so it is cheap enough to
## do per chunk and never goes stale after an inspector edit.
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


func covers(x: int, z: int) -> bool:
	if infinite:
		return true

	return (
		x >= origin_x
		and x < origin_x + size_x
		and z >= origin_z
		and z < origin_z + size_z
	)


func get_footprint_chunk_count() -> int:
	if infinite:
		return 0

	var rect := get_footprint_chunk_rect()
	return rect.size.x * rect.size.y


func get_footprint_chunk_rect() -> Rect2i:
	if infinite or size_x <= 0 or size_z <= 0:
		return Rect2i()

	var min_chunk := Vector2i(
		floori(float(origin_x) / 16.0),
		floori(float(origin_z) / 16.0)
	)
	var max_chunk := Vector2i(
		floori(float(origin_x + size_x - 1) / 16.0),
		floori(float(origin_z + size_z - 1) / 16.0)
	)

	return Rect2i(min_chunk, max_chunk - min_chunk + Vector2i.ONE)


func sample_column(x: int, z: int) -> Dictionary:
	if not covers(x, z):
		return {}

	# `height` is the top of the column: the walkable block.
	return {
		"height": floor_y,
		"surface_item": _surface_item_id(),
		"orientation": 0,
		"depth": column_depth if fill == Fill.SOLID_COLUMN else 1,
	}


func prepare_for_threads() -> void:
	super.prepare_for_threads()
	_surface_item_id()
	_subsurface_item_id()


## Direct zero-dictionary column fill into a VoxelSectionStore.
func generate_into_store(
	chunk: Vector2i,
	store,
	context: Dictionary = {}
) -> void:
	var chunk_size: int = int(context.get("chunk_size", 16))
	var min_y: int = int(context.get("min_y", -256))
	var max_y: int = int(context.get("max_y", 255))
	var origin: Vector2i = chunk * chunk_size
	var depth: int = column_depth if fill == Fill.SOLID_COLUMN else 1
	var surface: int = _surface_item_id()
	var subsurface: int = _subsurface_item_id()
	var bedrock: int = resolved_bedrock_item()
	var can_fill_range: bool = chunk_size == 16 and store.has_method("fill_column_range")

	for local_x in chunk_size:
		for local_z in chunk_size:
			var world_x: int = origin.x + local_x
			var world_z: int = origin.y + local_z

			if not covers(world_x, world_z):
				continue

			if depth > 1 and can_fill_range:
				var sub_from: int = maxi(floor_y - depth + 1, min_y)
				var sub_to: int = mini(floor_y - 1, max_y)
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
				if floor_y >= min_y and floor_y <= max_y:
					store.set_cell(Vector3i(world_x, floor_y, world_z), surface, 0)
			else:
				for step in depth:
					var y: int = floor_y - step
					if y < min_y or y > max_y:
						continue
					store.set_cell(
						Vector3i(world_x, y, world_z),
						surface if step == 0 else subsurface,
						0
					)

			var bedrock_y: int = floor_y - depth
			if bedrock >= 0 and bedrock_y >= min_y and bedrock_y <= max_y:
				store.set_cell(Vector3i(world_x, bedrock_y, world_z), bedrock, 0)


## Emits the platform cells directly. A flat generator has no need for the
## sample_column adapter's per-column allocation, and a solid column needs more
## than one cell per column.
func generate_column(
	chunk: Vector2i,
	context: Dictionary = {}
) -> Array:
	var result: Array = []
	var chunk_size: int = int(context.get("chunk_size", 16))
	var min_y: int = int(context.get("min_y", -256))
	var max_y: int = int(context.get("max_y", 255))
	var origin: Vector2i = chunk * chunk_size
	var depth: int = column_depth if fill == Fill.SOLID_COLUMN else 1
	var surface: int = _surface_item_id()
	var subsurface: int = _subsurface_item_id()

	for local_x in chunk_size:
		for local_z in chunk_size:
			var world_x: int = origin.x + local_x
			var world_z: int = origin.y + local_z

			if not covers(world_x, world_z):
				continue

			for step in depth:
				var y: int = floor_y - step

				if y < min_y or y > max_y:
					continue

				result.append({
					"position": Vector3i(world_x, y, world_z),
					"item": surface if step == 0 else subsurface,
					"orientation": 0,
				})

			_append_bedrock(
				result,
				world_x,
				world_z,
				floor_y - depth,
				min_y,
				max_y
			)

	return result
