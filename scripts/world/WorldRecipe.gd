class_name WorldRecipe
extends Resource

## A composable world description: one base generator, optional overlays, and an
## optional scenario stage.
##
## The streamer and save system only ever see a recipe. That keeps procgen
## options pluggable: flat, height-map terrain, plate-river terrain, building
## overlays and scenario placement can be mixed without touching chunk
## streaming, navigation or the mesher.
##
## Reproducibility contract:
##   - the base generator defines the terrain columns;
##   - overlays run in array order after the base;
##   - the scenario stage runs last and adds exits, spawners and props;
##   - every generator must be pure for the same seed and coordinates.
##
## `get_manifest()` is written into the save and the run manifest so a demo can
## name the exact world that produced it.

const VoxelSectionStoreScript = preload(
	"res://scripts/world/VoxelSectionStore.gd"
)

## Version of the chunk payload this recipe emits. Keep in sync with
## NavGridMap.CHUNK_DATA_VERSION; duplicated here so this module stays pure.
const CHUNK_FORMAT_VERSION: int = 2

@export var generator: Resource = null
@export var overlays: Array[Resource] = []
@export var scenario: Resource = null
@export var water_level: int = -1
@export var min_y: int = -256
@export var max_y: int = 255


func get_recipe_id() -> String:
	if generator != null and generator.has_method("get_id"):
		return generator.get_id()

	return "empty"


## True when the recipe may produce cells in this chunk. Bounded generators
## use this to keep the streamer from retrying empty chunks forever.
func covers_chunk(chunk: Vector2i) -> bool:
	if generator != null and generator.has_method("covers_chunk"):
		return bool(generator.covers_chunk(chunk))

	return true


## Number of chunks in the base generator's footprint, or 0 when unbounded.
func get_footprint_chunk_count() -> int:
	if generator != null and generator.has_method("get_footprint_chunk_count"):
		return int(generator.get_footprint_chunk_count())

	return 0


## Base generator footprint in chunk space, or an empty Rect2i when unbounded.
func get_footprint_chunk_rect() -> Rect2i:
	if generator != null and generator.has_method("get_footprint_chunk_rect"):
		return generator.get_footprint_chunk_rect()

	return Rect2i()


## Stable block for `save.json` and `manifest.json`.
func get_manifest() -> Dictionary:
	var stages: Array = []

	if generator != null:
		stages.append(_describe(generator))

	for overlay in overlays:
		if overlay != null:
			stages.append(_describe(overlay))

	if scenario != null:
		stages.append(_describe(scenario))

	return {
		"recipe_id": get_recipe_id(),
		"water_level": water_level,
		"min_y": min_y,
		"max_y": max_y,
		"stages": stages,
	}


func _describe(stage: Resource) -> Dictionary:
	if not stage.has_method("get_id"):
		return {"id": "unknown", "version": 0, "params": {}}

	return {
		"id": stage.get_id(),
		"version": stage.get_version() if stage.has_method("get_version") else 0,
		"params": stage.get_params() if stage.has_method("get_params") else {},
	}


## Warms generator caches on the main thread before worker threads build chunks.
func prepare_for_threads() -> void:
	if generator != null and generator.has_method("prepare_for_threads"):
		generator.prepare_for_threads()
	for overlay in overlays:
		if overlay != null and overlay.has_method("prepare_for_threads"):
			overlay.prepare_for_threads()
	if scenario != null and scenario.has_method("prepare_for_threads"):
		scenario.prepare_for_threads()


## True when this recipe can supply direct coarse LOD1-LOD4 samples without
## blocking on full per-chunk generation (even when LOD-aware overlays exist).
func supports_direct_lod() -> bool:
	if generator == null or not generator.has_method("sample_lod_region_mip"):
		return false
	if scenario != null:
		return false
	for overlay in overlays:
		if overlay == null:
			continue
		if overlay.has_method("apply_lod_region_mip"):
			continue
		if overlay.has_method("is_lod_compatible") and bool(overlay.is_lod_compatible()):
			continue
		return false
	return true


## Unified LOD1 sampler across the base generator and any LOD-aware overlays.
func sample_lod1_mip(chunk: Vector2i, context: Dictionary = {}) -> Dictionary:
	if generator == null or not generator.has_method("sample_lod1_mip"):
		return {}
	var mip: Dictionary = generator.sample_lod1_mip(chunk, context)
	for overlay in overlays:
		if overlay != null and overlay.has_method("apply_lod1_mip"):
			overlay.apply_lod1_mip(chunk, mip, context)
	return mip


## Unified LOD3/LOD4 column sampler when no overlay requires 3D voxel snapshots.
func sample_lod_region_columns(
	region_origin_chunk: Vector2i,
	span_chunks: int,
	step: int,
	active_mask: PackedByteArray = PackedByteArray()
) -> Dictionary:
	if generator == null or not generator.has_method("sample_lod_region_columns"):
		return {}
	for overlay in overlays:
		if overlay != null and overlay.has_method("apply_lod_region_mip"):
			return {}
	return generator.sample_lod_region_columns(
		region_origin_chunk,
		span_chunks,
		step,
		active_mask
	)


## Unified LOD3/LOD4 region sampler across the base generator and overlays.
func sample_lod_region_mip(
	region_origin_chunk: Vector2i,
	span_chunks: int,
	step: int,
	active_mask: PackedByteArray = PackedByteArray()
) -> Dictionary:
	if generator == null or not generator.has_method("sample_lod_region_mip"):
		return {}
	var mip: Dictionary = generator.sample_lod_region_mip(
		region_origin_chunk,
		span_chunks,
		step,
		active_mask
	)
	if mip.is_empty():
		return mip
	for overlay in overlays:
		if overlay != null and overlay.has_method("apply_lod_region_mip"):
			overlay.apply_lod_region_mip(region_origin_chunk, span_chunks, step, mip)
	return mip


## Builds one chunk into a fresh VoxelSectionStore and returns its raw section
## map (`{sy: Section}`) + `min_y`, avoiding a ZSTD compress/decompress cycle
## when ChunkStreamer loads procedurally generated chunks directly.
func generate_chunk_sections(chunk: Vector2i) -> Dictionary:
	var store = VoxelSectionStoreScript.new()
	var fluid_cells: Array = []
	var flow_vectors: Dictionary = {}
	var context: Dictionary = {
		"chunk_size": VoxelSectionStoreScript.SIZE,
		"min_y": min_y,
		"max_y": max_y,
		"water_level": water_level,
		"recipe": get_recipe_id(),
		"fluid_cells": fluid_cells,
		"flow_vectors": flow_vectors,
	}

	_apply_stage(generator, chunk, context, store)

	for overlay in overlays:
		_apply_stage(overlay, chunk, context, store)

	_apply_stage(scenario, chunk, context, store)

	if store.get_column_cell_count(chunk) == 0 and fluid_cells.is_empty():
		return {}

	var result: Dictionary = {
		"sections": store.extract_column_sections(chunk),
		"min_y": store.get_column_min_y(chunk),
	}
	if not fluid_cells.is_empty():
		result["fluid_cells"] = fluid_cells
	if not flow_vectors.is_empty():
		result["flow_vectors"] = flow_vectors
	var water_bundle: Variant = context.get("water_bundle", null)
	if water_bundle is Dictionary and not (water_bundle as Dictionary).is_empty():
		result["water_bundle"] = water_bundle
	var foliage_spawns: Variant = context.get("foliage_spawns", null)
	if foliage_spawns is Array and not (foliage_spawns as Array).is_empty():
		result["foliage_spawns"] = foliage_spawns
	return result


## Builds one chunk in the current on-disk format (version 2: compressed 3D
## sections). Returns an empty dictionary when the recipe produces nothing.
func generate_chunk_data(chunk: Vector2i) -> Dictionary:
	var store = VoxelSectionStoreScript.new()
	var fluid_cells: Array = []
	var flow_vectors: Dictionary = {}
	var context: Dictionary = {
		"chunk_size": VoxelSectionStoreScript.SIZE,
		"min_y": min_y,
		"max_y": max_y,
		"water_level": water_level,
		"recipe": get_recipe_id(),
		"fluid_cells": fluid_cells,
		"flow_vectors": flow_vectors,
	}

	_apply_stage(generator, chunk, context, store)

	for overlay in overlays:
		_apply_stage(overlay, chunk, context, store)

	_apply_stage(scenario, chunk, context, store)

	if store.get_column_cell_count(chunk) == 0:
		return {}

	return {
		"version": CHUNK_FORMAT_VERSION,
		"chunk_x": chunk.x,
		"chunk_z": chunk.y,
		"sections": store.serialize_column_compressed(chunk),
	}


func _apply_stage(
	stage: Resource,
	chunk: Vector2i,
	context: Dictionary,
	store
) -> void:
	if stage == null:
		return

	if stage.has_method("generate_into_store"):
		stage.generate_into_store(chunk, store, context)
	elif stage.has_method("generate_column"):
		for entry: Dictionary in stage.generate_column(chunk, context):
			store.set_cell(
				entry.get("position", Vector3i.ZERO),
				int(entry.get("item", -1)),
				int(entry.get("orientation", 0))
			)

	if stage.has_method("generate_structures"):
		var region := Rect2i(
			chunk * VoxelSectionStoreScript.SIZE,
			Vector2i(VoxelSectionStoreScript.SIZE, VoxelSectionStoreScript.SIZE)
		)

		for entry: Dictionary in stage.generate_structures(region, context):
			store.set_cell(
				entry.get("position", Vector3i.ZERO),
				int(entry.get("item", -1)),
				int(entry.get("orientation", 0))
			)
