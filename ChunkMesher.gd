class_name ChunkMesher
extends RefCounted

## Builds one merged mesh per NavGridMap chunk.
##
## Improvements over the previous version:
## - Chunk data is snapshotted before meshing, making future worker-thread use safer.
## - Face visibility and greedy meshing are unchanged in behavior.
## - Non-cube meshes handle missing normals/UVs/indices more safely.
## - Chunk meshes are committed only after a complete rebuild.
## - Optional baked voxel-corner ambient occlusion (per-block-corner brightness,
##   no runtime light cost). Greedy merging is skipped while AO is on.

const VoxelLodBuilderScript := preload("res://scripts/world/VoxelLodBuilder.gd")
const VoxelLodCacheScript := preload("res://scripts/world/VoxelLodCache.gd")
const VoxelHorizonRingScript := preload("res://scripts/world/VoxelHorizonRing.gd")
const VoxelSectionStoreScript := preload("res://scripts/world/VoxelSectionStore.gd")
const VoxelMeshBuilderScript := preload("res://scripts/world/voxel_mesh_builder.gd")
const ColorPaletteDBScript := preload("res://scripts/color_palette_db.gd")
const CHUNK_ARRAY_SHADER := preload("res://shaders/voxel_chunk_array.gdshader")
const ITEM_LIT_SHADER := preload("res://shaders/voxel_item_lit.gdshader")
const ITEM_LIT_BLEND_SHADER := preload("res://shaders/voxel_item_lit_blend.gdshader")
const ARRAY_TEX_SIZE: int = 16

const CUBE_TOLERANCE: float = 0.02
## Tiny u/v overlap (0.5 mm) on opaque greedy-merged quads to seal sub-pixel
## T-junction cracks between long merged strips and adjacent faces.
const QUAD_SEAM_EPSILON: float = 0.0005
const NO_CHUNK: Vector2i = Vector2i(2147483647, 2147483647)

## Tiles per atlas axis for connected textures (16 x 16 = 256 masks).
const CTM_ATLAS_GRID: int = 16

## Multipliers for AO levels 0 (most occluded) .. 3 (open).
const AO_BRIGHTNESS: Array[float] = [0.50, 0.66, 0.83, 1.0]

const FACE_NORMALS: Array[Vector3i] = [
	Vector3i(-1, 0, 0),
	Vector3i(1, 0, 0),
	Vector3i(0, -1, 0),
	Vector3i(0, 1, 0),
	Vector3i(0, 0, -1),
	Vector3i(0, 0, 1),
]

const NEIGHBOR_CHUNKS: Array[Vector2i] = [
	Vector2i(-1, 0),
	Vector2i(1, 0),
	Vector2i(0, -1),
	Vector2i(0, 1),
]

@export var build_budget_usec: int = 4000
## Hard cap on chunks rebuilt in one process frame. 0 = only the time budget
## applies. Generated worlds set 1 so a heavy chunk cannot pair with a second
## chunk and double the frame cost.
@export var max_builds_per_frame: int = 0
## 0 keeps every populated chunk meshed. A positive radius only meshes chunks
## within that many chunk columns of the current view centre.
@export var mesh_radius_chunks: int = 0
## Build a per-chunk trimesh collision body from the committed mesh. This is
## what replaces GridMap's per-cell collision once the runtime mirror is
## cleared. Collision follows the mesh radius, so it is always present for
## chunks an agent or the player can reach.
@export var build_collision: bool = true
## Build a per-chunk ArrayOccluder3D from greedy-meshed LOD0 opaque cubes so
## Godot's software occlusion culling hides terrain, foliage and NPCs behind
## solid walls and hills.
@export var build_occluders: bool = true
## Pack eligible 16x16 opaque StandardMaterial3Ds into one Texture2DArray so
## opaque cubes and slabs/panels render in a single draw call per chunk.
@export var use_texture_array_batching: bool = true
## Offload LOD0 opaque-cube culling, AO-aware greedy meshing, and occluder
## generation to the C++ TerrainNative GDExtension when available.
@export var use_native_lod0_mesher: bool = true
## Maximum main-thread microseconds per frame spent baking deferred trimesh colliders (0 = unlimited).
@export var collider_budget_usec: int = 2000
## Collision radius in chunks around view/secondary centers (0 = match LOD0/mesh radius).
@export var collider_radius_chunks: int = 0
## Full-detail radius (chunks) with collision; beyond this uses super-chunk LODs.
## Pinned as a future user setting.
@export var lod0_radius_chunks: int = 6
## Full-detail chunks beyond this distance skip baked AO and merge greedily.
@export var ao_radius_chunks: int = 2
## Offload pure CPU chunk meshing to WorkerThreadPool, committing results on
## the main thread. Spawn chunk and rebuild_all() remain synchronous.
@export var threaded_meshing: bool = true
@export var max_worker_jobs: int = 4
## Mid-detail radius (chunks) rendered as 2x2x2 voxels in 2x2-chunk super-chunks
## (no collision). Beyond it uses LOD2 (4x4x4 in 4x4-chunk super-chunks).
## Pinned as a future user setting.
@export var lod1_radius_chunks: int = 12
## Outer radius of LOD2 (4x4x4) before direct-sampled LOD3 (8x8x8).
@export var lod2_radius_chunks: int = 22
## Outer radius of LOD3 (8x8x8) before direct-sampled LOD4 (16x16x16).
@export var lod3_radius_chunks: int = 22
## Shadow casting toggles for LOD1 and LOD2 super-chunks.
## Pinned as future user settings.
@export var lod1_cast_shadows: bool = false
@export var lod2_cast_shadows: bool = false
## Far-LOD super-chunk regions built per frame in addition to LOD0 chunks.
@export var max_lod_builds_per_frame: int = 4
@export var lod_build_budget_usec: int = 2500
## Phase 4: Voxel Space 2-texture GPU far-horizon ring beyond LOD2/LOD3/LOD4.
@export var horizon_ring_enabled: bool = true
@export var horizon_radius_meters: float = 2400.0

var debug_colors: bool = false
## Bakes classic voxel-corner AO into the chunk mesh vertex colours. While this
## is on, greedy face merging is disabled so every visible face gets correct
## per-corner occlusion. Toggle from the console with /ao.
var baked_ao_enabled: bool = true
## Dual-channel (sky + block) voxel lighting baked into ARRAY_CUSTOM0 (RG8).
var voxel_lighting_enabled: bool = false
var smooth_lighting_enabled: bool = true
var light_engine: RefCounted = null
var _voxel_sky_energy: float = 1.0
var _voxel_sky_top: Color = Color(0.28, 0.42, 0.65, 1.0)
var _voxel_sky_horizon: Color = Color(0.55, 0.66, 0.80, 1.0)
var _voxel_ground_color: Color = Color(0.18, 0.20, 0.24, 1.0)
var _voxel_sky_falloff: float = 0.55
var _voxel_block_falloff: float = 0.85
var _voxel_sky_ambient_strength: float = 0.42
var _voxel_min_cave_ambient: float = 0.0

var _grid: NavGridMap
var _root: Node3D
var _chunk_nodes: Dictionary = {}
var _transparent_chunk_nodes: Dictionary = {}
var _dirty: Dictionary = {}
var _item_info: Dictionary = {}
var _item_opaque_cube_flags: PackedByteArray = PackedByteArray()
var _item_cube_flags: PackedByteArray = PackedByteArray()
var _item_opaque_flags: PackedByteArray = PackedByteArray()
var _item_array_layers: PackedInt32Array = PackedInt32Array()
var _item_array_albedos: PackedColorArray = PackedColorArray()
var _item_array_roughness: PackedFloat32Array = PackedFloat32Array()
var _chunk_array_texture: Texture2DArray = null
var _chunk_array_material: ShaderMaterial = null
var _item_part_cache: Dictionary = {}
var _oriented_part_cache: Dictionary = {}
var _cbm_part_cache: Dictionary = {}
var _box_bounds_cache: Dictionary = {}
## AO-enabled duplicates of item-mesh materials, keyed by source material id.
var _item_ao_material_cache: Dictionary = {}
## Voxel-lit ShaderMaterial conversions of item/CTM/CBM materials, keyed by source material id.
var _item_lit_material_cache: Dictionary = {}
var _running: bool = false
var _view_center: Vector2i = Vector2i.ZERO
var _secondary_centers: Array[Vector2i] = []
var _secondary_radius: int = 4
const MAX_POOL_SIZE: int = 128
const OCCLUDER_MIN_QUADS: int = 4

var _collision_nodes: Dictionary = {}
var _pending_colliders: Dictionary = {}
var _occluder_nodes: Dictionary = {}
var _chunk_mesh_pool: Array[MeshInstance3D] = []
var _collision_body_pool: Array[StaticBody3D] = []
var _occluder_pool: Array[OccluderInstance3D] = []
var _lod_region_pool: Array[MeshInstance3D] = []
var _spawn_chunk_built: bool = false
var _chunk_generation: Dictionary = {}
var _in_flight_jobs: Dictionary = {}
## LOD is opt-in (`/lod on`): ordinary maps keep full detail by default.
var _lod_enabled: bool = false
## chunk -> assigned LOD (0 full, 1 mid 2x2x2, 2 far 4x4x4).
var _chunk_lod: Dictionary = {}
## Per-chunk cached 3D downsampled voxel maps (world coarse coord -> item id).
var _chunk_mip1: Dictionary = {}
var _chunk_mip2: Dictionary = {}
## Active super-chunk MeshInstance3Ds keyed by Vector3i(lod, rx, rz).
var _lod_region_nodes: Dictionary = {}
## LOD0 chunks transitioning to LOD1+ whose meshes stay visible until their
## target LOD region commits (chunk -> Vector3i target region_key).
var _lod0_pending_retire: Dictionary = {}
var _dirty_lod_regions: Dictionary = {}
var _lod_region_generation: Dictionary = {}
var _in_flight_lod_jobs: Dictionary = {}
var _lod_region_masks: Dictionary = {}
var _lod_terrain_generator: Resource = null
var _lod_ocean_sea_level: int = -1000000
var _lod_water_item: int = -1
var _lod_material: Material = null
var _lod_materials: Dictionary = {}
var _lod_native_mesher: RefCounted = null
var _horizon_ring: RefCounted = null
var _item_lod_colors: Dictionary = {}
var _item_lod_opaque: Dictionary = {}
var _item_lod_colors_array: PackedColorArray = PackedColorArray()
var _item_lod_opaque_array: PackedByteArray = PackedByteArray()
var _lod_dirty_release_msec: Dictionary = {}
var _lod_dirty_deadline_msec: Dictionary = {}
var _lod_atmo_sun_dir: Vector3 = Vector3(0.45, 0.78, 0.42)
var _lod_atmo_sky_col: Color = Color(0.58, 0.74, 0.94, 1.0)
var _lod_atmo_sun_col: Color = Color(0.95, 0.80, 0.62, 1.0)
var _lod_atmo_fog_start: float = 120.0
var _lod_atmo_fog_end: float = 420.0
var _lod_atmo_fog_strength: float = 0.0
const LOD_RELOAD_QUIET_MSEC: int = 35
const LOD_RELOAD_MAX_HOLD_MSEC: int = 140
## Optional persistent disk LOD cache (`VoxelLodCache`) so far LODs can
## render even after distant chunks unload from NavGridMap.
var _lod_cache: VoxelLodCacheScript = null
var _cached_lod_chunks: Dictionary = {}
## Unused legacy suppression flag kept initialized for `_emit_quad` compat.
var _suppress_ao: bool = false
## Collision instrumentation: total time spent in `create_trimesh_shape()`.
var collision_build_usec: int = 0
var collision_builds: int = 0

var _debug_material: StandardMaterial3D = null


class MeshSurface:
	var material: Material
	var vertices: PackedVector3Array = PackedVector3Array()
	var normals: PackedVector3Array = PackedVector3Array()
	var uvs: PackedVector2Array = PackedVector2Array()
	var uv2s: PackedVector2Array = PackedVector2Array()
	var colors: PackedColorArray = PackedColorArray()
	var custom0: PackedByteArray = PackedByteArray()
	var indices: PackedInt32Array = PackedInt32Array()


class ChunkSnapshot:
	var chunk: Vector2i
	var cells: Array[Vector3i] = []
	var packed_values: Array[int] = []
	# Each entry is Vector2i(section_y, uniform_packed_value) for uniform
	# solid opaque sections enclosed on all 6 section sides.
	var skipped_sections: Array[Vector2i] = []


class ChunkBuildJob:
	var chunk: Vector2i
	var generation: int = 0
	var suppress_ao: bool = false
	var baked_ao: bool = false
	var voxel_lighting: bool = false
	var smooth_lighting: bool = true
	var use_vlight_materials: bool = false
	var voxel_sky_energy: float = 1.0
	var light_chunks: Dictionary = {}
	var debug_colors: bool = false
	var build_collision: bool = true
	var build_occluders: bool = true
	var has_colored_cells: bool = false
	var palette_colors: PackedColorArray = PackedColorArray()
	var item_opaque_cube_flags: PackedByteArray = PackedByteArray()
	var item_cube_flags: PackedByteArray = PackedByteArray()
	var item_opaque_flags: PackedByteArray = PackedByteArray()
	var item_array_layers: PackedInt32Array = PackedInt32Array()
	var item_array_albedos: PackedColorArray = PackedColorArray()
	var item_array_roughness: PackedFloat32Array = PackedFloat32Array()
	var array_material: ShaderMaterial = null
	var native_mesher: RefCounted = null
	var cell_size: Vector3 = Vector3.ONE
	var center_offset: Vector3 = Vector3(0.5, 0.5, 0.5)
	var origin: Vector3i = Vector3i.ZERO
	var dims: Vector3i = Vector3i.ZERO
	var snap_origin: Vector3i = Vector3i.ZERO
	var snap_dims: Vector3i = Vector3i.ZERO
	var snap_slice: int = 0
	var snap_items: PackedInt32Array = PackedInt32Array()
	var snap_opaque: PackedByteArray = PackedByteArray()
	var snap_orientations: PackedInt32Array = PackedInt32Array()
	var snap_colors: PackedByteArray = PackedByteArray()
	var needs_unpack: bool = false
	var raw_sections: Dictionary = {}
	var skipped_sections: Array[Vector2i] = []
	var nb_sections: Array[Dictionary] = []
	var corner_sections: Array[Dictionary] = []
	var cells: Array[Vector3i] = []
	var item_info: Dictionary = {}
	var oriented_parts: Dictionary = {}
	var box_bounds: Dictionary = {}
	var ctm_materials: Dictionary = {}
	var ctm_bases: Dictionary = {}
	var cbm_specs: Dictionary = {}
	var cbm_parts: Dictionary = {}
	var orientation_bases: Dictionary = {}
	var ao_materials: Dictionary = {}
	var lit_materials: Dictionary = {}
	var debug_material: StandardMaterial3D = null
	var surfaces: Dictionary = {}
	var has_separate_collision: bool = false
	var collision_surface: MeshSurface = null
	var occluder_surface: MeshSurface = null
	var debug_faces: int = 0
	var debug_quads: int = 0


func _init(grid: NavGridMap) -> void:
	_grid = grid


# ---------------------------------------------------------------------------
# Lifecycle
# ---------------------------------------------------------------------------

func start() -> void:
	if _running:
		return

	if _grid.mesh_library == null:
		push_warning(
			"ChunkMesher: the grid has no MeshLibrary, "
			+ "so normal GridMap rendering stays on."
		)
		return

	_build_item_info()

	_root = Node3D.new()
	_root.name = "ChunkMeshes"
	_grid.add_sibling.call_deferred(_root)

	_grid.block_placed.connect(_on_block_placed)
	_grid.block_removed.connect(_on_block_removed)
	_grid.chunk_loaded.connect(_on_chunk_loaded)
	_grid.chunk_unloaded.connect(_on_chunk_unloaded)

	_grid.visible = false
	_running = true
	_spawn_chunk_built = false
	_chunk_mip1.clear()
	_chunk_mip2.clear()
	_dirty_lod_regions.clear()
	_lod_region_generation.clear()

	if not build_collision:
		push_warning(
			"ChunkMesher: build_collision is disabled. The runtime GridMap "
			+ "mirror is dropped, so the world will have no collision."
		)

	queue_all()


func stop() -> void:
	if not _running:
		return

	_running = false
	_wait_for_all_jobs()
	if _horizon_ring != null:
		_horizon_ring.cleanup()
		_horizon_ring = null

	if is_instance_valid(_grid):
		_grid.block_placed.disconnect(_on_block_placed)
		_grid.block_removed.disconnect(_on_block_removed)
		_grid.chunk_loaded.disconnect(_on_chunk_loaded)
		_grid.chunk_unloaded.disconnect(_on_chunk_unloaded)
		_grid.visible = true

	if is_instance_valid(_root):
		_root.queue_free()

	_chunk_mesh_pool.clear()
	_collision_body_pool.clear()
	_occluder_pool.clear()
	_lod_region_pool.clear()
	_chunk_nodes.clear()
	_transparent_chunk_nodes.clear()
	_collision_nodes.clear()
	_pending_colliders.clear()
	_occluder_nodes.clear()
	_lod_region_nodes.clear()
	_dirty.clear()
	_dirty_lod_regions.clear()
	_chunk_generation.clear()
	_lod_region_generation.clear()
	_chunk_mip1.clear()
	_chunk_mip2.clear()
	_chunk_lod.clear()
	_lod0_pending_retire.clear()


func _wait_for_all_jobs() -> void:
	for chunk: Vector2i in _in_flight_jobs.keys():
		var entry: Dictionary = _in_flight_jobs[chunk]
		var task_id: int = int(entry.get("task_id", -1))
		if task_id >= 0:
			WorkerThreadPool.wait_for_task_completion(task_id)
	_in_flight_jobs.clear()

	for region_key: Vector3i in _in_flight_lod_jobs.keys():
		var entry: Dictionary = _in_flight_lod_jobs[region_key]
		var task_id: int = int(entry.get("task_id", -1))
		if task_id >= 0:
			WorkerThreadPool.wait_for_task_completion(task_id)
	_in_flight_lod_jobs.clear()


func _bump_chunk_generation(chunk: Vector2i) -> int:
	var gen: int = int(_chunk_generation.get(chunk, 0)) + 1
	_chunk_generation[chunk] = gen
	return gen


func process() -> void:
	if not _running or _root == null or not _root.is_inside_tree():
		return

	if _horizon_ring != null:
		_horizon_ring.poll()

	if _root.global_transform != _grid.global_transform:
		_root.global_transform = _grid.global_transform

	# Build the spawn chunk immediately so the player has collision on the
	# first frame after the runtime GridMap mirror is cleared.
	if build_collision and not _spawn_chunk_built:
		_spawn_chunk_built = true

		if _within_mesh_radius(_view_center):
			_dirty.erase(_view_center)
			_rebuild_chunk(_view_center)

	var start_usec: int = Time.get_ticks_usec()
	var built: int = 0

	# Drain finished worker jobs first, committing within frame budget.
	if not _in_flight_jobs.is_empty():
		var completed_chunks: Array[Vector2i] = []
		for job_chunk: Vector2i in _in_flight_jobs.keys():
			var entry: Dictionary = _in_flight_jobs[job_chunk]
			var task_id: int = int(entry.get("task_id", -1))
			if task_id >= 0 and WorkerThreadPool.is_task_completed(task_id):
				completed_chunks.append(job_chunk)

		for job_chunk: Vector2i in completed_chunks:
			var entry: Dictionary = _in_flight_jobs[job_chunk]
			var task_id: int = int(entry.get("task_id", -1))
			var job: ChunkBuildJob = entry.get("job") as ChunkBuildJob
			if task_id >= 0:
				WorkerThreadPool.wait_for_task_completion(task_id)
			_in_flight_jobs.erase(job_chunk)

			var desired: int = _desired_lod(job_chunk)
			if (
				job != null
				and job.generation == int(_chunk_generation.get(job_chunk, 0))
				and desired == 0
			):
				var need_immediate: bool = job_chunk == _view_center and not has_chunk_collision(job_chunk)
				_commit_job_result(job, need_immediate)
				built += 1
				if (
					(max_builds_per_frame > 0 and built >= max_builds_per_frame)
					or Time.get_ticks_usec() - start_usec >= build_budget_usec
				):
					break
			elif desired > 0:
				_assign_chunk_to_lod_region(job_chunk, desired)

	# Full-detail chunks: nearest first. When threaded meshing is enabled,
	# dispatch up to `max_worker_jobs` background builds in parallel.
	while not _dirty.is_empty():
		if (
			threaded_meshing
			and max_worker_jobs > 0
			and _in_flight_jobs.size() >= max_worker_jobs
		):
			break

		if (
			not threaded_meshing
			and (
				(max_builds_per_frame > 0 and built >= max_builds_per_frame)
				or Time.get_ticks_usec() - start_usec >= build_budget_usec
			)
		):
			break

		var chunk: Vector2i = _nearest_dirty_chunk(true)

		if chunk == NO_CHUNK:
			break

		var lod: int = _desired_lod(chunk)
		if lod < 0 or not threaded_meshing or max_worker_jobs <= 0:
			_dirty.erase(chunk)
			_rebuild_chunk(chunk)
			built += 1
			if (
				(max_builds_per_frame > 0 and built >= max_builds_per_frame)
				or Time.get_ticks_usec() - start_usec >= build_budget_usec
			):
				break
		else:
			if _in_flight_jobs.has(chunk):
				break
			_dirty.erase(chunk)
			var gen: int = int(_chunk_generation.get(chunk, 0))
			var job: ChunkBuildJob = _prepare_chunk_job(chunk, gen)
			if job == null:
				_suppress_ao = false
				_remove_chunk_node(chunk)
			else:
				var task_id: int = WorkerThreadPool.add_task(
					_execute_job.bind(job),
					false,
					"ChunkMesh_%d_%d" % [chunk.x, chunk.y]
				)
				_in_flight_jobs[chunk] = {
					"task_id": task_id,
					"job": job,
				}
			if Time.get_ticks_usec() - start_usec >= build_budget_usec:
				break

	_process_pending_colliders()

	# Transition dirty LOD1/2 chunks into super-chunk region queues, then drain
	# and dispatch threaded super-chunk region builds — respecting shared frame budget.
	if Time.get_ticks_usec() - start_usec >= build_budget_usec:
		return
	var lod_start: int = Time.get_ticks_usec()
	while not _dirty.is_empty():
		var chunk: Vector2i = _nearest_dirty_chunk(false)
		if chunk == NO_CHUNK:
			break
		_dirty.erase(chunk)
		var lod: int = _desired_lod(chunk)
		if lod > 0:
			_assign_chunk_to_lod_region(chunk, lod)
		else:
			_remove_chunk_node(chunk)
		if Time.get_ticks_usec() - lod_start >= lod_build_budget_usec:
			break

	_process_lod_regions(lod_start)


## Nearest dirty chunk. `full_only` selects desired LOD 0 (and cleanup of
## out-of-radius chunks); otherwise selects LOD 1/2.
func _nearest_dirty_chunk(full_only: bool) -> Vector2i:
	var best := NO_CHUNK
	var best_distance: int = 2147483647

	for chunk: Vector2i in _dirty:
		if full_only and _in_flight_jobs.has(chunk):
			continue

		var lod: int = _desired_lod(chunk)

		if full_only:
			if lod > 0:
				continue
		elif lod <= 0:
			continue

		var dx: int = chunk.x - _view_center.x
		var dz: int = chunk.y - _view_center.y
		var distance: int = dx * dx + dz * dz

		if best == NO_CHUNK or distance < best_distance:
			best_distance = distance
			best = chunk

	return best


func rebuild_all() -> void:
	if not _running:
		return

	_build_item_info()
	queue_all()


func set_debug_colors(enabled: bool) -> void:
	if debug_colors == enabled:
		return

	debug_colors = enabled

	if _running:
		queue_all()


func set_baked_ao(enabled: bool) -> void:
	if baked_ao_enabled == enabled:
		return

	baked_ao_enabled = enabled

	if _running:
		# Materials gain/lose the vertex-colour flag, and AO changes the merge
		# policy, so both the item cache and all chunk meshes must rebuild.
		_build_item_info()
		queue_all()


func _mark_dirty(chunk: Vector2i) -> void:
	_dirty.erase(chunk)
	_dirty[chunk] = true
	_chunk_mip1.erase(chunk)
	_chunk_mip2.erase(chunk)
	_bump_chunk_generation(chunk)
	if _lod_enabled:
		_mark_chunk_lod_regions_dirty(chunk)


func _mark_lod_band_dirty(chunk: Vector2i) -> void:
	_dirty.erase(chunk)
	_dirty[chunk] = true
	_bump_chunk_generation(chunk)
	if _lod_enabled:
		_mark_chunk_lod_regions_dirty(chunk)


func queue_all() -> void:
	for chunk: Vector2i in _grid.get_populated_chunks():
		_mark_dirty(chunk)

	for chunk: Vector2i in _chunk_nodes:
		_mark_dirty(chunk)

	if _lod_enabled and not _cached_lod_chunks.is_empty():
		for chunk: Vector2i in _cached_lod_chunks:
			if _grid.get_chunk_cell_count(chunk) <= 0 and _desired_lod(chunk) > 0:
				_mark_lod_band_dirty(chunk)

	if _lod_enabled:
		_update_lod_fade_uniforms()
		_enqueue_direct_lod_regions(true)


func _queue_chunk_if_lod_changed(chunk: Vector2i) -> void:
	var desired: int = _desired_lod(chunk)
	var current_lod: int = int(_chunk_lod.get(chunk, -1))
	var needs_update: bool = current_lod != desired
	if not needs_update:
		if desired == 0:
			needs_update = not _chunk_nodes.has(chunk)
		else:
			var region_key := _chunk_to_lod_region(chunk, desired)
			needs_update = (
				not _lod_region_nodes.has(region_key)
				and not _dirty_lod_regions.has(region_key)
				and not _in_flight_lod_jobs.has(region_key)
			)

	if needs_update:
		# When moving to a finer LOD (e.g. 1->0 or 2->1), keep the coarser LOD
		# region intact until the finer mesh actually commits so sky never shows
		# through. Only dirty the old region immediately when moving coarser.
		if current_lod > 0 and desired > current_lod:
			_mark_lod_region_dirty(_chunk_to_lod_region(chunk, current_lod))
		_mark_lod_band_dirty(chunk)


## Limits meshing to a radius around the player and immediately frees chunk
## meshes that left the radius. A negative radius keeps the current value.
func set_view_center(center: Vector2i, radius: int = -1) -> void:
	if radius >= 0:
		mesh_radius_chunks = radius

	if center == _view_center and radius < 0:
		return

	_view_center = center
	if _horizon_ring != null:
		_horizon_ring.update_center(_view_center, threaded_meshing)

	if mesh_radius_chunks <= 0:
		return

	for chunk: Vector2i in _chunk_nodes.keys():
		if not _within_mesh_radius(chunk):
			_remove_chunk_node(chunk)

	for chunk: Vector2i in _chunk_lod.keys():
		if not _within_mesh_radius(chunk):
			_remove_chunk_node(chunk)

	# Only queue new chunks or chunks whose LOD band changed or whose super-chunk
	# region has not been built/queued yet.
	for chunk: Vector2i in _grid.get_populated_chunks():
		if not _within_mesh_radius(chunk):
			if _chunk_nodes.has(chunk) or _chunk_lod.has(chunk):
				_remove_chunk_node(chunk)
			continue
		_queue_chunk_if_lod_changed(chunk)

	if _lod_enabled and not _cached_lod_chunks.is_empty():
		for chunk: Vector2i in _cached_lod_chunks:
			if _grid.get_chunk_cell_count(chunk) > 0:
				continue
			if not _within_mesh_radius(chunk):
				_chunk_lod.erase(chunk)
				_chunk_mip1.erase(chunk)
				_chunk_mip2.erase(chunk)
				continue
			if _desired_lod(chunk) > 0:
				_queue_chunk_if_lod_changed(chunk)

	if _lod_enabled:
		_enqueue_direct_lod_regions(false)
		_prune_lod_regions()

	if collider_radius_chunks > 0:
		for chunk: Vector2i in _collision_nodes.keys():
			if not _within_collider_radius(chunk):
				_remove_collision(chunk)
		for chunk: Vector2i in _pending_colliders.keys():
			if not _within_collider_radius(chunk):
				_pending_colliders.erase(chunk)
		if build_collision:
			for chunk: Vector2i in _chunk_nodes.keys():
				if _chunk_lod.get(chunk, -1) == 0 and _within_collider_radius(chunk):
					if not has_chunk_collision(chunk) and not _pending_colliders.has(chunk):
						_mark_dirty(chunk)


## Registers secondary full-detail centers (e.g. destination side of a wrap or
## cube-face seam) so destination chunks mesh and build collision ahead of time.
func set_secondary_centers(centers: Array[Vector2i], radius: int = 4) -> void:
	var clamped_r: int = maxi(radius, 0)
	if centers == _secondary_centers and clamped_r == _secondary_radius:
		return
	_secondary_centers = centers.duplicate()
	_secondary_radius = clamped_r
	if _grid == null:
		return
	for chunk: Vector2i in _grid.get_populated_chunks():
		if _within_secondary_centers(chunk):
			_queue_chunk_if_lod_changed(chunk)


func _within_secondary_centers(chunk: Vector2i) -> bool:
	if _secondary_centers.is_empty() or _secondary_radius <= 0:
		return false
	var r_sq: int = _secondary_radius * _secondary_radius
	for sc: Vector2i in _secondary_centers:
		var dx: int = chunk.x - sc.x
		var dz: int = chunk.y - sc.y
		if dx * dx + dz * dz <= r_sq:
			return true
	return false


func _within_mesh_radius(chunk: Vector2i) -> bool:
	if mesh_radius_chunks <= 0:
		return true

	var dx: int = chunk.x - _view_center.x
	var dz: int = chunk.y - _view_center.y
	if dx * dx + dz * dz <= mesh_radius_chunks * mesh_radius_chunks:
		return true
	return _within_secondary_centers(chunk)


func _within_collider_radius(chunk: Vector2i) -> bool:
	if collider_radius_chunks <= 0:
		return true

	var dx: int = chunk.x - _view_center.x
	var dz: int = chunk.y - _view_center.y
	if dx * dx + dz * dz <= collider_radius_chunks * collider_radius_chunks:
		return true
	if _secondary_centers.is_empty():
		return false
	var sec_r: int = maxi(collider_radius_chunks, _secondary_radius)
	var sec_r_sq: int = sec_r * sec_r
	for sc: Vector2i in _secondary_centers:
		var sdx: int = chunk.x - sc.x
		var sdz: int = chunk.y - sc.y
		if sdx * sdx + sdz * sdz <= sec_r_sq:
			return true
	return false


func queue_chunk(chunk: Vector2i, include_neighbors: bool = false) -> void:
	_mark_dirty(chunk)

	if include_neighbors:
		for offset: Vector2i in NEIGHBOR_CHUNKS:
			_mark_dirty(chunk + offset)


func queue_cell(cell: Vector3i) -> void:
	var chunk: Vector2i = NavGridMap.cell_to_chunk(cell)
	var origin: Vector2i = NavGridMap.chunk_origin(chunk)
	var local_x: int = cell.x - origin.x
	var local_z: int = cell.z - origin.y
	var last: int = NavGridMap.CHUNK_SIZE - 1

	_mark_dirty(chunk)

	if local_x == 0:
		_mark_dirty(chunk + Vector2i(-1, 0))

	if local_x == last:
		_mark_dirty(chunk + Vector2i(1, 0))

	if local_z == 0:
		_mark_dirty(chunk + Vector2i(0, -1))

	if local_z == last:
		_mark_dirty(chunk + Vector2i(0, 1))


func _on_block_placed(cell: Vector3i, _item: int) -> void:
	queue_cell(cell)


func _on_block_removed(cell: Vector3i) -> void:
	queue_cell(cell)


func _on_chunk_loaded(chunk: Vector2i) -> void:
	if _within_mesh_radius(chunk):
		_mark_dirty(chunk)
		for offset: Vector2i in NEIGHBOR_CHUNKS:
			var nb: Vector2i = chunk + offset
			if _grid.get_chunk_cell_count(nb) > 0:
				_mark_dirty(nb)


func _on_chunk_unloaded(chunk: Vector2i) -> void:
	if _within_mesh_radius(chunk):
		if _lod_enabled and _cached_lod_chunks.has(chunk) and _desired_lod(chunk) > 0:
			_assign_chunk_to_lod_region(chunk, _desired_lod(chunk))
		else:
			queue_chunk(chunk, true)
	else:
		_remove_chunk_node(chunk)


# ---------------------------------------------------------------------------
# Item classification
# ---------------------------------------------------------------------------

func _build_item_info() -> void:
	# Build into a fresh Dictionary and swap the reference so in-flight
	# WorkerThreadPool jobs reading the previous `job.item_info` never race
	# with `.clear()` when AO or the MeshLibrary is toggled live.
	var next_item_info: Dictionary = {}
	_item_part_cache.clear()
	_oriented_part_cache.clear()
	_cbm_part_cache.clear()
	_box_bounds_cache.clear()
	_item_ao_material_cache.clear()
	_item_lit_material_cache.clear()
	if light_engine != null and light_engine.has_method("invalidate_items"):
		light_engine.call("invalidate_items")

	var library: MeshLibrary = _grid.mesh_library
	var expected_size: Vector3 = _grid.cell_size * _grid.cell_scale
	var tolerance: Vector3 = expected_size * CUBE_TOLERANCE

	for id: int in library.get_item_list():
		var mesh: Mesh = library.get_item_mesh(id)
		var info: Dictionary = {
			"cube": false,
			"box": false,
			"box_bounds": AABB(),
			"mesh_transform": Transform3D.IDENTITY,
			"opaque": false,
			"ctm": false,
			"cbm": false,
			"material": null,
			"ao_material": null,
			"lit_material": null,
			"array_layer": -1,
			"array_albedo": Color.WHITE,
			"array_roughness": 1.0,
		}

		if mesh != null and mesh.get_surface_count() > 0:
			var mesh_transform: Transform3D = library.get_item_mesh_transform(id)
			var bounds: AABB = mesh_transform * mesh.get_aabb()
			var diff: Vector3 = (bounds.size - expected_size).abs()
			var size_matches: bool = (
				diff.x <= tolerance.x
				and diff.y <= tolerance.y
				and diff.z <= tolerance.z
			)
			var covers_all := false
			if mesh.get_surface_count() == 1 and (size_matches or _fits_subcube(bounds, expected_size, tolerance)):
				covers_all = _covers_all_faces(mesh, mesh_transform, bounds)

			info["mesh_transform"] = mesh_transform
			# A stair's bounding box is a full cube too, so also require the mesh to
			# actually cover every face of that box.
			# Multitexture meshes and registered directional blocks must keep
			# their per-face materials/orientation, so render them as item meshes
			# instead of merging them into the greedy cube pass.
			info["cube"] = (
				size_matches
				and covers_all
				and mesh.get_surface_count() == 1
				and _grid.get_directional_kind(id) == -1
			)
			var opaque: bool = true

			for surface_index in mesh.get_surface_count():
				var surface_material: Material = mesh.surface_get_material(
					surface_index
				)
				if surface_material is BaseMaterial3D:
					var base_material := surface_material as BaseMaterial3D
					if (
						base_material.transparency
						!= BaseMaterial3D.TRANSPARENCY_DISABLED
					):
						opaque = false
						break

			info["opaque"] = opaque

			if (
				not info["cube"]
				and not size_matches
				and covers_all
				and opaque
				and mesh.get_surface_count() == 1
				and _grid.get_directional_kind(id) == -1
				and _fits_subcube(bounds, expected_size, tolerance)
			):
				info["box"] = true
				info["box_bounds"] = bounds

			var material: Material = mesh.surface_get_material(0)
			var ao_mat: Material = material
			var lit_mat: Material = material

			if material is BaseMaterial3D:
				ao_mat = _item_ao_material(material as BaseMaterial3D)
				lit_mat = _item_lit_material(material as BaseMaterial3D)
				if baked_ao_enabled and info["cube"]:
					material = ao_mat

			info["material"] = material
			info["ao_material"] = ao_mat
			info["lit_material"] = lit_mat

		# Connected-texture items each face separately so they can pick the
		# atlas tile for their neighbour mask. Full blocks stay in the cube
		# branch; slabs/stairs keep `cube = false` and are emitted as item
		# meshes with dynamic CTM UVs. Override the authored material with the
		# runtime CTM atlas in both cases.
		if _grid.is_ctm_item(id):
			var ctm_mat: Material = _grid.get_ctm_material(id)
			var ctm_opaque := false
			if ctm_mat is BaseMaterial3D:
				ctm_opaque = (ctm_mat as BaseMaterial3D).transparency == BaseMaterial3D.TRANSPARENCY_DISABLED
			info["ctm"] = true
			info["ao_opaque"] = ctm_opaque
			info["opaque"] = false
			info["material"] = ctm_mat
			info["ao_material"] = ctm_mat
			info["lit_material"] = (
				_item_lit_material(ctm_mat as BaseMaterial3D)
				if ctm_mat is BaseMaterial3D
				else ctm_mat
			)

		if _grid.is_cbm_item(id):
			info["cbm"] = true
			info["cube"] = false
			info["box"] = false
			info["opaque"] = false
			var spec := _grid.get_cbm_spec(id)
			var raw_parts: Variant = spec.get("parts", {})
			var cached_parts: Dictionary = {}
			if raw_parts is Dictionary:
				for part_name: Variant in (raw_parts as Dictionary):
					var pmesh := (raw_parts as Dictionary)[part_name] as Mesh
					if pmesh != null:
						cached_parts[String(part_name)] = _extract_mesh_surface_parts(pmesh)
			_cbm_part_cache[id] = cached_parts

		next_item_info[id] = info

	_item_info = next_item_info

	if _lod_native_mesher == null and ClassDB.class_exists(&"TerrainNative"):
		_lod_native_mesher = ClassDB.instantiate(&"TerrainNative") as RefCounted
	_get_lod_material(1)
	var lod_meta: Dictionary = VoxelLodBuilderScript.build_item_lod_meta(library, _item_info)
	_item_lod_colors = lod_meta["colors"]
	_item_lod_opaque = lod_meta["opaque"]
	_item_lod_colors_array = lod_meta.get("colors_array", PackedColorArray())
	_item_lod_opaque_array = lod_meta.get("opaque_array", PackedByteArray())

	var max_item_id: int = -1
	for item_id: int in _item_info:
		max_item_id = maxi(max_item_id, item_id)

	var next_opaque_cube_flags := PackedByteArray()
	var next_cube_flags := PackedByteArray()
	var next_opaque_flags := PackedByteArray()
	var next_array_layers := PackedInt32Array()
	var next_array_albedos := PackedColorArray()
	var next_array_roughness := PackedFloat32Array()
	var next_array_tex: Texture2DArray = null
	var next_array_mat: ShaderMaterial = null

	if max_item_id >= 0:
		var table_size: int = max_item_id + 1
		next_opaque_cube_flags.resize(table_size)
		next_opaque_cube_flags.fill(0)
		next_cube_flags.resize(table_size)
		next_cube_flags.fill(0)
		next_opaque_flags.resize(table_size)
		next_opaque_flags.fill(0)
		next_array_layers.resize(table_size)
		next_array_layers.fill(-1)
		next_array_albedos.resize(table_size)
		next_array_albedos.fill(Color.WHITE)
		next_array_roughness.resize(table_size)
		next_array_roughness.fill(1.0)

		var layer_images: Array[Image] = []
		var tex_to_layer: Dictionary = {}
		if use_texture_array_batching:
			var white_img := Image.create(ARRAY_TEX_SIZE, ARRAY_TEX_SIZE, false, Image.FORMAT_RGBA8)
			white_img.fill(Color.WHITE)
			layer_images.append(white_img)

		for item_id: int in _item_info:
			var item_entry: Dictionary = _item_info[item_id]
			var is_cube: bool = bool(item_entry.get("cube", false))
			var is_opaque: bool = bool(item_entry.get("opaque", false))
			if is_cube:
				next_cube_flags[item_id] = 1
			if is_opaque:
				next_opaque_flags[item_id] = 1
			if is_cube and is_opaque:
				next_opaque_cube_flags[item_id] = 1

			if (
				use_texture_array_batching
				and (is_cube or bool(item_entry.get("box", false)))
				and is_opaque
				and not bool(item_entry.get("ctm", false))
				and not bool(item_entry.get("cbm", false))
			):
				var raw_mat: Material = item_entry.get("material")
				if _is_array_batch_eligible(raw_mat):
					var bmat := raw_mat as BaseMaterial3D
					var layer_idx: int = 0
					if bmat.albedo_texture != null:
						var tex_key: Variant = (
							bmat.albedo_texture.resource_path
							if not bmat.albedo_texture.resource_path.is_empty()
							else bmat.albedo_texture.get_instance_id()
						)
						if tex_to_layer.has(tex_key):
							layer_idx = int(tex_to_layer[tex_key])
						else:
							var img: Image = bmat.albedo_texture.get_image()
							if img != null and img.get_width() == ARRAY_TEX_SIZE and img.get_height() == ARRAY_TEX_SIZE:
								if img.is_compressed():
									img.decompress()
								if img.get_format() != Image.FORMAT_RGBA8:
									img.convert(Image.FORMAT_RGBA8)
								if img.has_mipmaps():
									img.clear_mipmaps()
								layer_idx = layer_images.size()
								layer_images.append(img)
								tex_to_layer[tex_key] = layer_idx
							else:
								layer_idx = -1
					if layer_idx >= 0:
						var lin_albedo: Color = bmat.albedo_color.srgb_to_linear()
						item_entry["array_layer"] = layer_idx
						item_entry["array_albedo"] = lin_albedo
						item_entry["array_roughness"] = bmat.roughness
						next_array_layers[item_id] = layer_idx
						next_array_albedos[item_id] = lin_albedo
						next_array_roughness[item_id] = bmat.roughness

		if use_texture_array_batching and not layer_images.is_empty() and CHUNK_ARRAY_SHADER != null:
			var tex_arr := Texture2DArray.new()
			if tex_arr.create_from_images(layer_images) == OK:
				next_array_tex = tex_arr
				next_array_mat = ShaderMaterial.new()
				next_array_mat.shader = CHUNK_ARRAY_SHADER
				next_array_mat.set_shader_parameter(&"albedo_array", tex_arr)
				next_array_mat.set_shader_parameter(&"u_voxel_light_enabled", 1.0 if voxel_lighting_enabled else 0.0)
				next_array_mat.set_shader_parameter(&"u_sky_light_energy", _voxel_sky_energy)

	_item_opaque_cube_flags = next_opaque_cube_flags
	if light_engine != null and light_engine.has_method("set_opaque_cube_flags"):
		light_engine.call("set_opaque_cube_flags", _item_opaque_cube_flags)
	_item_cube_flags = next_cube_flags
	_item_opaque_flags = next_opaque_flags
	_item_array_layers = next_array_layers
	_item_array_albedos = next_array_albedos
	_item_array_roughness = next_array_roughness
	_chunk_array_texture = next_array_tex
	_chunk_array_material = next_array_mat
	set_voxel_lighting_uniforms(voxel_lighting_enabled, _voxel_sky_energy)


func _fits_subcube(
	bounds: AABB,
	expected_size: Vector3,
	tolerance: Vector3
) -> bool:
	if (
		bounds.size.x <= 0.01
		or bounds.size.y <= 0.01
		or bounds.size.z <= 0.01
	):
		return false
	if (
		bounds.size.x > expected_size.x + tolerance.x
		or bounds.size.y > expected_size.y + tolerance.y
		or bounds.size.z > expected_size.z + tolerance.z
	):
		return false
	var half := expected_size * 0.5 + tolerance
	var bmin := bounds.position
	var bmax := bounds.end
	return (
		bmin.x >= -half.x
		and bmin.y >= -half.y
		and bmin.z >= -half.z
		and bmax.x <= half.x
		and bmax.y <= half.y
		and bmax.z <= half.z
	)


## True if the mesh's triangles fully cover all six faces of its bounding box. A cube does;
## a stair covers only half of its top face, so it is not mistaken for a cube.
func _covers_all_faces(mesh: Mesh, xform: Transform3D, bounds: AABB) -> bool:
	var area := PackedFloat32Array([0.0, 0.0, 0.0, 0.0, 0.0, 0.0])
	var epsilon: float = maxf(
		minf(bounds.size.x, minf(bounds.size.y, bounds.size.z)) * 0.01,
		0.0001
	)
	
	# If it's a PrimitiveMesh (like BoxMesh), convert it to arrays safely using VertexTool or MeshDataTool if needed, 
	# or handle it directly. For standard meshes / ArrayMeshes:
	for s in mesh.get_surface_count():
		var arrays: Array = mesh.surface_get_arrays(s)
		if arrays.is_empty() or arrays[Mesh.ARRAY_VERTEX] == null:
			continue
			
		var vertices: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
		var indices: PackedInt32Array = PackedInt32Array()
		if arrays[Mesh.ARRAY_INDEX] != null:
			indices = arrays[Mesh.ARRAY_INDEX]
			
		var count: int = indices.size() if not indices.is_empty() else vertices.size()
		if count < 3:
			continue
			
		for t in range(0, count - 2, 3):
			var i0: int = indices[t] if not indices.is_empty() else t
			var i1: int = indices[t + 1] if not indices.is_empty() else t + 1
			var i2: int = indices[t + 2] if not indices.is_empty() else t + 2
			
			if i0 >= vertices.size() or i1 >= vertices.size() or i2 >= vertices.size():
				continue
				
			var a: Vector3 = xform * vertices[i0]
			var b: Vector3 = xform * vertices[i1]
			var c: Vector3 = xform * vertices[i2]
			var triangle_area: float = 0.5 * (b - a).cross(c - a).length()
			
			for axis in 3:
				for side in 2:
					var plane: float = bounds.position[axis]
					if side == 1:
						plane += bounds.size[axis]
					if (
						absf(a[axis] - plane) <= epsilon
						and absf(b[axis] - plane) <= epsilon
						and absf(c[axis] - plane) <= epsilon
					):
						area[axis * 2 + side] += triangle_area
						
	for axis in 3:
		var full_area: float = bounds.size[(axis + 1) % 3] * bounds.size[(axis + 2) % 3]
		for side in 2:
			if area[axis * 2 + side] < full_area * 0.97:
				return false
	return true


func _face_visible(item: int, neighbor_item: int) -> bool:
	return _face_visible_in(_item_info, item, neighbor_item)


static func _face_visible_in(
	item_info: Dictionary,
	item: int,
	neighbor_item: int
) -> bool:
	if neighbor_item == GridMap.INVALID_CELL_ITEM:
		return true

	var info: Dictionary = item_info.get(neighbor_item, {})

	if info.is_empty():
		return true

	if info["cube"] and info["opaque"]:
		return false

	return not (info["cube"] and neighbor_item == item)


# ---------------------------------------------------------------------------
# Chunk building
# ---------------------------------------------------------------------------

func _is_opaque_cube_item(item: int) -> bool:
	return (
		item >= 0
		and item < _item_opaque_cube_flags.size()
		and _item_opaque_cube_flags[item] != 0
	)


func _is_section_enclosed_uniform_opaque(chunk: Vector2i, sy: int) -> bool:
	if not _is_opaque_cube_item(_grid.get_section_uniform_item(chunk, sy)):
		return false
	if not _is_opaque_cube_item(_grid.get_section_uniform_item(chunk, sy - 1)):
		return false
	if not _is_opaque_cube_item(_grid.get_section_uniform_item(chunk, sy + 1)):
		return false
	if not _is_opaque_cube_item(_grid.get_section_uniform_item(chunk + Vector2i(-1, 0), sy)):
		return false
	if not _is_opaque_cube_item(_grid.get_section_uniform_item(chunk + Vector2i(1, 0), sy)):
		return false
	if not _is_opaque_cube_item(_grid.get_section_uniform_item(chunk + Vector2i(0, -1), sy)):
		return false
	if not _is_opaque_cube_item(_grid.get_section_uniform_item(chunk + Vector2i(0, 1), sy)):
		return false
	return true


func _create_chunk_snapshot(chunk: Vector2i) -> ChunkSnapshot:
	var snapshot := ChunkSnapshot.new()
	snapshot.chunk = chunk

	var section_ys: PackedInt32Array = _grid.get_chunk_section_ys(chunk)
	if section_ys.size() >= 3:
		for sy: int in section_ys:
			if _is_section_enclosed_uniform_opaque(chunk, sy):
				var uniform_item: int = _grid.get_section_uniform_item(chunk, sy)
				snapshot.skipped_sections.append(Vector2i(sy, uniform_item))
			else:
				_grid.get_section_cells_and_values(
					chunk,
					sy,
					snapshot.cells,
					snapshot.packed_values
				)
	else:
		_grid.get_chunk_cells_and_values(
			chunk,
			snapshot.cells,
			snapshot.packed_values
		)

	return snapshot


func _get_box_bounds(item: int, orientation: int) -> AABB:
	var key: int = (item << 5) | (orientation & 31)
	var cached: Variant = _box_bounds_cache.get(key)
	if cached is AABB:
		return cached as AABB

	var info: Dictionary = _item_info.get(item, {})
	if not bool(info.get("box", false)):
		return AABB()

	var raw_bounds: AABB = info["box_bounds"]
	var basis: Basis = _grid.get_orientation_basis(orientation)
	var center_offset: Vector3 = (
		_grid.map_to_local(Vector3i.ZERO) - _cell_min_corner(Vector3i.ZERO)
	)
	var rel_bounds: AABB = Transform3D(basis, center_offset) * raw_bounds
	_box_bounds_cache[key] = rel_bounds
	return rel_bounds


func _get_oriented_item_parts(item: int, orientation: int) -> Array:
	var key: int = (item << 5) | (orientation & 31)
	var cached: Variant = _oriented_part_cache.get(key)
	if cached is Array:
		return cached as Array

	var base_parts: Array = _get_item_parts(item)
	if base_parts.is_empty():
		_oriented_part_cache[key] = []
		return []

	var info: Dictionary = _item_info.get(item, {})
	var mesh_transform: Transform3D = info.get(
		"mesh_transform",
		_grid.mesh_library.get_item_mesh_transform(item)
	)
	var xform := Transform3D(
		_grid.get_orientation_basis(orientation),
		Vector3.ZERO
	) * mesh_transform

	var oriented: Array = []
	for part: Dictionary in base_parts:
		var raw_verts: PackedVector3Array = part["vertices"]
		var raw_norms: PackedVector3Array = part["normals"]
		var verts := PackedVector3Array()
		verts.resize(raw_verts.size())
		var norms := PackedVector3Array()
		norms.resize(raw_verts.size())

		for i: int in raw_verts.size():
			verts[i] = xform * raw_verts[i]
			var n: Vector3 = (
				raw_norms[i] if i < raw_norms.size() else Vector3.UP
			)
			norms[i] = (xform.basis * n).normalized()

		oriented.append({
			"material": part["material"],
			"vertices": verts,
			"normals": norms,
			"uvs": part["uvs"],
			"indices": part["indices"],
		})

	_oriented_part_cache[key] = oriented
	return oriented


func _desired_lod(chunk: Vector2i) -> int:
	if not _within_mesh_radius(chunk):
		return -1

	if not _lod_enabled:
		return 0

	if _within_secondary_centers(chunk):
		return 0

	var dx: int = chunk.x - _view_center.x
	var dz: int = chunk.y - _view_center.y
	var distance_sq: int = dx * dx + dz * dz

	if distance_sq <= lod0_radius_chunks * lod0_radius_chunks:
		return 0

	if distance_sq <= lod1_radius_chunks * lod1_radius_chunks:
		return 1

	if distance_sq <= lod2_radius_chunks * lod2_radius_chunks or _lod_terrain_generator == null:
		return 2

	if distance_sq <= lod3_radius_chunks * lod3_radius_chunks:
		return 3

	return 4


func _rebuild_chunk(chunk: Vector2i) -> void:
	var lod: int = _desired_lod(chunk)

	if lod < 0:
		_remove_chunk_node(chunk)
		return

	if lod > 0:
		_assign_chunk_to_lod_region(chunk, lod)
		return

	var gen: int = int(_chunk_generation.get(chunk, 0))
	var job: ChunkBuildJob = _prepare_chunk_job(chunk, gen)

	if job == null:
		_remove_chunk_node(chunk)
		return

	_execute_job(job)
	_commit_job_result(job, true)


## Captures an immutable section-level snapshot of one chunk and pre-populates
## all item, orientation, box-bounds, CTM, and material caches on the main
## thread in O(palette) time; cell unpacking runs off-thread in `_execute_job`.
func _prepare_chunk_job(chunk: Vector2i, generation: int) -> ChunkBuildJob:
	var section_ys: PackedInt32Array = _grid.get_chunk_section_ys(chunk)
	if section_ys.is_empty():
		return null

	var dx: int = chunk.x - _view_center.x
	var dz: int = chunk.y - _view_center.y

	var job := ChunkBuildJob.new()
	job.chunk = chunk
	job.generation = generation
	job.suppress_ao = dx * dx + dz * dz > ao_radius_chunks * ao_radius_chunks
	job.baked_ao = baked_ao_enabled
	job.debug_colors = debug_colors
	job.build_collision = build_collision
	job.build_occluders = build_occluders
	job.cell_size = _grid.cell_size
	job.center_offset = _grid.map_to_local(Vector3i.ZERO) - _cell_min_corner(Vector3i.ZERO)
	job.item_info = _item_info
	job.item_opaque_cube_flags = _item_opaque_cube_flags
	job.item_cube_flags = _item_cube_flags
	job.item_opaque_flags = _item_opaque_flags
	job.item_array_layers = _item_array_layers
	job.item_array_albedos = _item_array_albedos
	job.item_array_roughness = _item_array_roughness
	job.array_material = _chunk_array_material if use_texture_array_batching else null
	var use_vlight: bool = voxel_lighting_enabled and light_engine != null and not job.debug_colors
	job.use_vlight_materials = use_vlight
	job.smooth_lighting = smooth_lighting_enabled
	job.voxel_sky_energy = _voxel_sky_energy
	var needs_per_vertex_vlight: bool = false
	if use_vlight and not section_ys.is_empty():
		var min_sy: int = section_ys[0]
		var max_sy: int = section_ys[0]
		for sy_i: int in section_ys:
			min_sy = mini(min_sy, sy_i)
			max_sy = maxi(max_sy, sy_i)
		var border_dirty: Array[Vector2i] = light_engine.call("ensure_chunk_computed", chunk, min_sy * 16, max_sy * 16 + 15)
		for d2: Vector2i in [Vector2i(-1, 0), Vector2i(1, 0), Vector2i(0, -1), Vector2i(0, 1)]:
			var nck: Vector2i = chunk + d2
			if not bool(light_engine.call("has_chunk", nck)):
				var nb_ys: PackedInt32Array = _grid.get_chunk_section_ys(nck)
				if not nb_ys.is_empty():
					var nb_dirty: Array[Vector2i] = light_engine.call("ensure_chunk_computed", nck, nb_ys[0] * 16, nb_ys[nb_ys.size() - 1] * 16 + 15)
					for bck: Vector2i in nb_dirty:
						if bck != chunk and _chunk_nodes.has(bck):
							_mark_dirty(bck)
		for bck: Vector2i in border_dirty:
			if bck != chunk and _chunk_nodes.has(bck):
				_mark_dirty(bck)
		needs_per_vertex_vlight = not bool(light_engine.call("is_neighborhood_uniform_sky", chunk))
		if needs_per_vertex_vlight:
			job.light_chunks = light_engine.call("export_chunk_snapshot", chunk)
	job.voxel_lighting = needs_per_vertex_vlight
	job.native_mesher = _lod_native_mesher if use_native_lod0_mesher else null
	job.palette_colors = PackedColorArray(ColorPaletteDBScript.colors())
	job.needs_unpack = true

	if job.debug_colors:
		job.debug_material = _get_debug_material()

	var check_enclosed: bool = section_ys.size() >= 3
	var interior_seen: Dictionary = {}
	for sy: int in section_ys:
		if check_enclosed and _is_section_enclosed_uniform_opaque(chunk, sy):
			job.skipped_sections.append(
				Vector2i(sy, _grid.get_section_uniform_item(chunk, sy))
			)
		else:
			var cloned = _grid.clone_chunk_section(chunk, sy)
			if cloned != null:
				job.raw_sections[sy] = cloned
				cloned.collect_distinct_values(interior_seen)

	if job.raw_sections.is_empty():
		return null

	var border_seen: Dictionary = {}
	var nb_offsets: Array[Vector2i] = [
		Vector2i(-1, 0),
		Vector2i(1, 0),
		Vector2i(0, -1),
		Vector2i(0, 1),
	]
	for off: Vector2i in nb_offsets:
		var cloned_nb: Dictionary = _grid.clone_chunk_sections(chunk + off)
		job.nb_sections.append(cloned_nb)
		for sy: int in cloned_nb:
			cloned_nb[sy].collect_distinct_values(border_seen)

	var corner_offsets: Array[Vector2i] = [
		Vector2i(-1, -1),
		Vector2i(1, -1),
		Vector2i(-1, 1),
		Vector2i(1, 1),
	]
	for off: Vector2i in corner_offsets:
		var cloned_c: Dictionary = _grid.clone_chunk_sections(chunk + off)
		job.corner_sections.append(cloned_c)
		for sy: int in cloned_c:
			cloned_c[sy].collect_distinct_values(border_seen)

	for raw_val: Variant in interior_seen:
		if VoxelSectionStoreScript.unpack_color_code(int(raw_val)) > 0:
			job.has_colored_cells = true
			break

	for raw_val: Variant in interior_seen:
		var packed: int = int(raw_val)
		_cache_job_item(
			job,
			VoxelSectionStoreScript.unpack_item(packed),
			VoxelSectionStoreScript.unpack_orientation(packed),
			true
		)

	for raw_val: Variant in border_seen:
		var packed: int = int(raw_val)
		_cache_job_item(
			job,
			VoxelSectionStoreScript.unpack_item(packed),
			VoxelSectionStoreScript.unpack_orientation(packed),
			false
		)

	return job


func _cache_job_item(
	job: ChunkBuildJob,
	item: int,
	orientation: int,
	is_interior: bool
) -> void:
	if item < 0:
		return
	var info: Dictionary = _item_info.get(item, {})
	if info.is_empty():
		return

	if bool(info.get("ctm", false)):
		if not job.ctm_bases.has(item):
			job.ctm_bases[item] = _grid.get_ctm_base(item)
		if is_interior and not job.ctm_materials.has(item):
			var raw_ctm: Material = _grid.get_ctm_material(item)
			if job.use_vlight_materials and raw_ctm is BaseMaterial3D:
				job.ctm_materials[item] = _item_lit_material(raw_ctm as BaseMaterial3D)
			else:
				job.ctm_materials[item] = raw_ctm

	if bool(info.get("cbm", false)):
		if not job.cbm_specs.has(item):
			var raw_spec := _grid.get_cbm_spec(item)
			job.cbm_specs[item] = {
				"kind": String(raw_spec.get("kind", "none")),
				"group": String(raw_spec.get("group", "")),
				"shape": String(raw_spec.get("shape", "block")),
				"upside_down": bool(raw_spec.get("upside_down", false)),
				"connect_non_group": bool(raw_spec.get("connect_non_group", false)),
				"post_spacing": maxi(0, int(raw_spec.get("post_spacing", 0))),
				"post_on_above": bool(raw_spec.get("post_on_above", false)),
				"post_on_below": bool(raw_spec.get("post_on_below", false)),
				"post_on_neighbor": bool(raw_spec.get("post_on_neighbor", false)),
			}
		if not job.orientation_bases.has(orientation):
			job.orientation_bases[orientation] = _grid.get_orientation_basis(orientation)
		if is_interior and not job.cbm_parts.has(item):
			var cbm_dict: Dictionary = _cbm_part_cache.get(item, {})
			job.cbm_parts[item] = cbm_dict
			if (
				(job.baked_ao and not job.debug_colors and not job.suppress_ao)
				or job.has_colored_cells
				or job.use_vlight_materials
			):
				for pname: Variant in cbm_dict:
					var p_arr: Array = cbm_dict[pname]
					for part: Dictionary in p_arr:
						var mat: Material = part.get("material")
						if mat is BaseMaterial3D:
							if job.use_vlight_materials and not job.lit_materials.has(mat):
								job.lit_materials[mat] = _item_lit_material(mat as BaseMaterial3D)
							if not job.ao_materials.has(mat):
								job.ao_materials[mat] = _item_ao_material(mat as BaseMaterial3D)

	var key: int = (item << 5) | (orientation & 31)
	if bool(info.get("box", false)) and not job.box_bounds.has(key):
		job.box_bounds[key] = _get_box_bounds(item, orientation)

	if (
		is_interior
		and not bool(info.get("cube", false))
		and (not bool(info.get("box", false)) or bool(info.get("ctm", false)))
		and not job.oriented_parts.has(key)
	):
		var parts: Array = _get_oriented_item_parts(item, orientation)
		job.oriented_parts[key] = parts
		if (
			(
				(job.baked_ao and not job.debug_colors and not job.suppress_ao)
				or job.has_colored_cells
				or job.use_vlight_materials
			)
			and not bool(info.get("ctm", false))
		):
			for part: Dictionary in parts:
				var mat: Material = part.get("material")
				if mat is BaseMaterial3D:
					if job.use_vlight_materials and not job.lit_materials.has(mat):
						job.lit_materials[mat] = _item_lit_material(mat as BaseMaterial3D)
					if not job.ao_materials.has(mat):
						job.ao_materials[mat] = _item_ao_material(mat as BaseMaterial3D)


static func _job_snap_index(job: ChunkBuildJob, cell: Vector3i) -> int:
	var lx: int = cell.x - job.snap_origin.x
	var ly: int = cell.y - job.snap_origin.y
	var lz: int = cell.z - job.snap_origin.z
	if (
		lx < 0
		or ly < 0
		or lz < 0
		or lx >= job.snap_dims.x
		or ly >= job.snap_dims.y
		or lz >= job.snap_dims.z
	):
		return -1
	return lx + lz * job.snap_dims.x + ly * job.snap_slice


static func _job_snap_item(job: ChunkBuildJob, cell: Vector3i) -> int:
	var idx := _job_snap_index(job, cell)
	return -1 if idx < 0 else job.snap_items[idx]


static func _job_snap_orientation(job: ChunkBuildJob, cell: Vector3i) -> int:
	var idx := _job_snap_index(job, cell)
	return 0 if idx < 0 else job.snap_orientations[idx]


static func _job_snap_color_code(job: ChunkBuildJob, cell: Vector3i) -> int:
	var idx := _job_snap_index(job, cell)
	return 0 if idx < 0 or idx >= job.snap_colors.size() else int(job.snap_colors[idx])


static func _job_color_tint(job: ChunkBuildJob, color_code: int) -> Color:
	if color_code <= 0 or job.palette_colors.is_empty():
		return Color.WHITE
	var idx: int = clampi(color_code - 1, 0, job.palette_colors.size() - 1)
	return job.palette_colors[idx]


static func _job_cell_min(job: ChunkBuildJob, cell: Vector3i) -> Vector3:
	return Vector3(
		float(cell.x) * job.cell_size.x,
		float(cell.y) * job.cell_size.y,
		float(cell.z) * job.cell_size.z
	)


static func _job_surface(
	job: ChunkBuildJob,
	surfaces: Dictionary,
	material: Material
) -> MeshSurface:
	if job.debug_colors and job.debug_material != null:
		material = job.debug_material
	var key: Variant = material
	if key == null:
		key = &"none"
	var surface: MeshSurface = surfaces.get(key)
	if surface == null:
		surface = MeshSurface.new()
		surface.material = material
		surfaces[key] = surface
	return surface


## Unpacks cloned section snapshots into flat `snap_*` arrays on a worker thread
## so the main thread never loops over thousands of cells during `_prepare_chunk_job`.
static func _unpack_job_sections(job: ChunkBuildJob) -> void:
	job.needs_unpack = false
	var cells: Array[Vector3i] = []
	var packed_values: Array = []
	var base_x: int = job.chunk.x * NavGridMap.CHUNK_SIZE
	var base_z: int = job.chunk.y * NavGridMap.CHUNK_SIZE

	for sy: int in job.raw_sections:
		job.raw_sections[sy].append_cells_and_values(
			cells, packed_values, base_x, sy * NavGridMap.CHUNK_SIZE, base_z
		)

	if cells.is_empty():
		job.raw_sections.clear()
		job.nb_sections.clear()
		job.corner_sections.clear()
		return

	var y_min: int = 1 << 30
	var y_max: int = -(1 << 30)
	for cell: Vector3i in cells:
		y_min = mini(y_min, cell.y)
		y_max = maxi(y_max, cell.y)

	var origin := Vector3i(base_x, y_min, base_z)
	var dims := Vector3i(
		NavGridMap.CHUNK_SIZE,
		y_max - y_min + 1,
		NavGridMap.CHUNK_SIZE
	)
	job.origin = origin
	job.dims = dims
	job.cells = cells
	job.snap_origin = origin - Vector3i.ONE
	job.snap_dims = dims + Vector3i(2, 2, 2)
	job.snap_slice = job.snap_dims.x * job.snap_dims.z
	var total: int = job.snap_dims.x * job.snap_dims.y * job.snap_dims.z
	job.snap_items.resize(total)
	job.snap_items.fill(-1)
	job.snap_opaque.resize(total)
	job.snap_opaque.fill(0)
	job.snap_orientations.resize(total)
	job.snap_orientations.fill(0)
	job.snap_colors.resize(total)
	job.snap_colors.fill(0)

	var opaque_flags: PackedByteArray = job.item_opaque_cube_flags
	var opaque_count: int = opaque_flags.size()
	var snap_ox: int = job.snap_origin.x
	var snap_oy: int = job.snap_origin.y
	var snap_oz: int = job.snap_origin.z
	var snap_dx: int = job.snap_dims.x
	var snap_slice: int = job.snap_slice

	for i in cells.size():
		var cell: Vector3i = cells[i]
		var packed: int = int(packed_values[i])
		var item: int = (packed >> 8) & 0xFFFF
		var orient: int = packed & 0xFF
		var color_code: int = (packed >> 24) & 0x7F
		var sidx: int = (
			(cell.x - snap_ox)
			+ (cell.z - snap_oz) * snap_dx
			+ (cell.y - snap_oy) * snap_slice
		)
		job.snap_items[sidx] = item
		if item >= 0 and item < opaque_count and opaque_flags[item] != 0:
			job.snap_opaque[sidx] = 1
		job.snap_orientations[sidx] = orient
		job.snap_colors[sidx] = color_code

	for skipped: Vector2i in job.skipped_sections:
		var sy: int = skipped.x
		var uniform_item: int = skipped.y
		var cap_ys: Array[int] = [sy * 16, sy * 16 + 15]
		for cap_y: int in cap_ys:
			var ly: int = cap_y - snap_oy
			if ly < 0 or ly >= job.snap_dims.y:
				continue
			var y_base: int = ly * snap_slice
			for lz_off: int in range(1, NavGridMap.CHUNK_SIZE + 1):
				var row_base: int = lz_off * snap_dx + y_base
				for lx_off: int in range(1, NavGridMap.CHUNK_SIZE + 1):
					var sidx: int = lx_off + row_base
					job.snap_items[sidx] = uniform_item
					job.snap_opaque[sidx] = 1

	var strip_specs: Array = [
		[0, true, NavGridMap.CHUNK_SIZE - 1, 0],
		[1, true, 0, job.snap_dims.x - 1],
		[2, false, NavGridMap.CHUNK_SIZE - 1, 0],
		[3, false, 0, job.snap_dims.z - 1],
	]
	for spec: Array in strip_specs:
		var nb_idx: int = int(spec[0])
		if nb_idx >= job.nb_sections.size():
			continue
		var nb_secs: Dictionary = job.nb_sections[nb_idx]
		if nb_secs.is_empty():
			continue
		var axis_x: bool = spec[1]
		var fixed_coord: int = int(spec[2])
		var snap_fixed: int = int(spec[3])
		var strip_y: Array = []
		var strip_other: Array = []
		var strip_vals: Array = []
		for sy: int in nb_secs:
			nb_secs[sy].append_border_strip(
				axis_x, fixed_coord, strip_y, strip_other, strip_vals, sy * 16
			)
		for i in strip_y.size():
			var ly: int = int(strip_y[i]) - snap_oy
			if ly < 0 or ly >= job.snap_dims.y:
				continue
			var other_snap: int = int(strip_other[i]) + 1
			var packed: int = int(strip_vals[i])
			var item: int = (packed >> 8) & 0xFFFF
			var slx: int = snap_fixed if axis_x else other_snap
			var slz: int = other_snap if axis_x else snap_fixed
			var sidx: int = slx + slz * snap_dx + ly * snap_slice
			job.snap_items[sidx] = item
			if item >= 0 and item < opaque_count and opaque_flags[item] != 0:
				job.snap_opaque[sidx] = 1
			var info: Dictionary = job.item_info.get(item, {})
			if bool(info.get("box", false)):
				job.snap_orientations[sidx] = packed & 0xFF
			job.snap_colors[sidx] = (packed >> 24) & 0x7F

	var corner_specs: Array = [
		[0, 0, 0, 15, 15],
		[1, job.snap_dims.x - 1, 0, 0, 15],
		[2, 0, job.snap_dims.z - 1, 15, 0],
		[3, job.snap_dims.x - 1, job.snap_dims.z - 1, 0, 0],
	]
	for spec: Array in corner_specs:
		var c_idx: int = int(spec[0])
		if c_idx >= job.corner_sections.size():
			continue
		var c_secs: Dictionary = job.corner_sections[c_idx]
		if c_secs.is_empty():
			continue
		var slx: int = int(spec[1])
		var slz: int = int(spec[2])
		var local_xz: int = int(spec[3]) + (int(spec[4]) << 4)
		var col: int = slx + slz * snap_dx
		for sy: int in c_secs:
			var sec_base_y: int = sy * 16
			if sec_base_y + 15 < snap_oy or sec_base_y >= snap_oy + job.snap_dims.y:
				continue
			var sec = c_secs[sy]
			var ly_start: int = maxi(0, snap_oy - sec_base_y)
			var ly_end: int = mini(15, snap_oy + job.snap_dims.y - 1 - sec_base_y)
			for local_y in range(ly_start, ly_end + 1):
				var packed: int = sec.get_value(local_xz + (local_y << 8))
				if packed < 0:
					continue
				var item: int = (packed >> 8) & 0xFFFF
				var snap_y: int = sec_base_y + local_y - snap_oy
				var sidx: int = col + snap_y * snap_slice
				job.snap_items[sidx] = item
				if item >= 0 and item < opaque_count and opaque_flags[item] != 0:
					job.snap_opaque[sidx] = 1
				var info: Dictionary = job.item_info.get(item, {})
				if bool(info.get("box", false)):
					job.snap_orientations[sidx] = packed & 0xFF
				job.snap_colors[sidx] = (packed >> 24) & 0x7F

	job.raw_sections.clear()
	job.nb_sections.clear()
	job.corner_sections.clear()


## Pure CPU chunk build. Safe to run on WorkerThreadPool: reads only immutable
## job snapshots/caches and writes only into `job.surfaces` / `job.collision_surface`.
static func _execute_job(job: ChunkBuildJob) -> void:
	if job.needs_unpack:
		_unpack_job_sections(job)
	if job.cells.is_empty():
		return
	var cube_masks: Dictionary = {}
	var occluder_cube_masks: Dictionary = {}
	var box_masks: Dictionary = {}
	var ctm_cube_masks: Dictionary = {}
	var ctm_box_masks: Dictionary = {}
	var surfaces: Dictionary = {}
	var extra_collision: MeshSurface = null
	var use_ao: bool = (
		job.baked_ao and not job.debug_colors and not job.suppress_ao
	)
	var separate_collision: bool = (
		job.build_collision and job.baked_ao and not job.suppress_ao
	)
	var neighbor_offsets := PackedInt32Array([
		-1,
		1,
		-job.snap_slice,
		job.snap_slice,
		-job.snap_dims.x,
		job.snap_dims.x,
	])
	var has_snap_opaque: bool = job.snap_opaque.size() == job.snap_items.size()
	var native_shell_verts := PackedVector3Array()
	var native_shell_inds := PackedInt32Array()
	var cells_to_process: Array[Vector3i] = job.cells

	if (
		job.native_mesher != null
		and job.array_material != null
		and not job.debug_colors
		and has_snap_opaque
		and job.native_mesher.has_method(&"mesh_lod0_cubes")
	):
		var snap_light := PackedByteArray()
		if job.voxel_lighting:
			snap_light = _build_job_snap_light(job)
		var native_res: Dictionary = job.native_mesher.mesh_lod0_cubes(
			job.snap_items,
			job.snap_opaque,
			job.snap_colors,
			job.origin,
			job.dims,
			job.snap_origin,
			job.snap_dims,
			job.cell_size,
			job.item_cube_flags,
			job.item_opaque_flags,
			job.item_array_layers,
			job.item_array_albedos,
			job.item_array_roughness,
			job.palette_colors,
			use_ao,
			job.build_occluders,
			separate_collision,
			QUAD_SEAM_EPSILON,
			snap_light,
			job.smooth_lighting,
			job.use_vlight_materials and not job.voxel_lighting
		)
		if not native_res.is_empty():
			var arr_verts: PackedVector3Array = native_res.get("array_vertices", PackedVector3Array())
			if not arr_verts.is_empty():
				var arr_surf: MeshSurface = _job_surface(job, surfaces, job.array_material)
				arr_surf.vertices = arr_verts
				arr_surf.normals = native_res.get("array_normals", PackedVector3Array())
				arr_surf.uvs = native_res.get("array_uvs", PackedVector2Array())
				arr_surf.uv2s = native_res.get("array_uv2s", PackedVector2Array())
				arr_surf.colors = native_res.get("array_colors", PackedColorArray())
				arr_surf.custom0 = native_res.get("array_custom0", PackedByteArray())
				arr_surf.indices = native_res.get("array_indices", PackedInt32Array())
			native_shell_verts = native_res.get("shell_vertices", PackedVector3Array())
			native_shell_inds = native_res.get("shell_indices", PackedInt32Array())
			job.debug_faces += int(native_res.get("debug_faces", 0))
			job.debug_quads += int(native_res.get("debug_quads", 0))
			var fb_coords: PackedInt32Array = native_res.get("fallback_coords", PackedInt32Array())
			cells_to_process = []
			var fb_count: int = fb_coords.size()
			var fi: int = 0
			while fi + 2 < fb_count:
				cells_to_process.append(
					Vector3i(fb_coords[fi], fb_coords[fi + 1], fb_coords[fi + 2])
				)
				fi += 3

	for cell: Vector3i in cells_to_process:
		var idx: int = _job_snap_index(job, cell)
		if idx < 0:
			continue
		var item: int = job.snap_items[idx]
		var info: Dictionary = job.item_info.get(item, {})
		if info.is_empty():
			continue

		var orientation: int = job.snap_orientations[idx]
		var color_code: int = int(job.snap_colors[idx])
		var local: Vector3i = cell - job.origin

		if bool(info.get("cbm", false)):
			if job.build_collision:
				if extra_collision == null:
					extra_collision = MeshSurface.new()
				_emit_cbm_item_job(
					job, surfaces, cell, idx, item, orientation, extra_collision
				)
			else:
				_emit_cbm_item_job(
					job, surfaces, cell, idx, item, orientation, null
				)
			continue

		if bool(info.get("ctm", false)):
			if bool(info.get("cube", false)):
				_emit_ctm_block_job(
					job, surfaces, cell, item, local, ctm_cube_masks
				)
			elif bool(info.get("box", false)):
				var rel_bounds: AABB = job.box_bounds.get(
					(item << 5) | (orientation & 31), AABB()
				)
				var culled_bits: int = _collect_box_faces(
					job, cell, local, item, orientation, rel_bounds, ctm_box_masks
				)
				_emit_ctm_item_mesh_job(
					job, surfaces, cell, item, orientation, culled_bits
				)
			else:
				var pre_count: int = 0
				var ctm_mat: Material = job.ctm_materials.get(item)
				var ctm_surf := _job_surface(job, surfaces, ctm_mat)
				pre_count = ctm_surf.vertices.size()
				_emit_ctm_item_mesh_job(
					job, surfaces, cell, item, orientation, 0
				)
				if job.build_collision:
					if extra_collision == null:
						extra_collision = MeshSurface.new()
					_append_surface_slice_to_collision(
						ctm_surf, pre_count, extra_collision
					)
			continue

		if bool(info.get("cube", false)):
			var is_opaque_cube: bool = bool(info.get("opaque", false))
			for direction_id: int in 6:
				var nidx: int = idx + neighbor_offsets[direction_id]
				if has_snap_opaque:
					if job.snap_opaque[nidx] != 0:
						continue
					var neighbor_item: int = job.snap_items[nidx]
					if neighbor_item != -1:
						var ninfo: Dictionary = job.item_info.get(neighbor_item, {})
						if (
							not ninfo.is_empty()
							and bool(ninfo["cube"])
							and neighbor_item == item
						):
							continue
				elif not _face_visible_in(job.item_info, item, job.snap_items[nidx]):
					continue
				if job.build_occluders and is_opaque_cube:
					_put_cube_mask(
						occluder_cube_masks,
						direction_id,
						local,
						job.dims,
						1
					)
				var ao_sig: int = (
					_cube_face_ao_sig_job(job, cell, direction_id)
					if use_ao
					else 0
				)
				_put_cube_mask(
					cube_masks,
					direction_id,
					local,
					job.dims,
					(ao_sig << 23) | (color_code << 16) | (item & 0xFFFF)
				)
				job.debug_faces += 1
			continue

		if bool(info.get("box", false)):
			var rel_bounds: AABB = job.box_bounds.get(
				(item << 5) | (orientation & 31), AABB()
			)
			_collect_box_faces(
				job, cell, local, item, orientation, rel_bounds, box_masks, true, job
			)
			continue

		if job.build_collision:
			if extra_collision == null:
				extra_collision = MeshSurface.new()
			_emit_item_mesh_job(
				job, surfaces, cell, item, orientation, extra_collision
			)
		else:
			_emit_item_mesh_job(job, surfaces, cell, item, orientation, null)

	if (
		job.build_collision
		and (not ctm_cube_masks.is_empty() or not ctm_box_masks.is_empty())
	):
		separate_collision = true

	var collision_surface: MeshSurface = null
	if separate_collision:
		collision_surface = MeshSurface.new()
		if not native_shell_verts.is_empty():
			collision_surface.vertices.append_array(native_shell_verts)
			collision_surface.indices.append_array(native_shell_inds)
		if extra_collision != null and not extra_collision.vertices.is_empty():
			var extra_base: int = collision_surface.vertices.size()
			collision_surface.vertices.append_array(extra_collision.vertices)
			if extra_base == 0:
				collision_surface.indices.append_array(extra_collision.indices)
			else:
				for e_idx: int in extra_collision.indices:
					collision_surface.indices.append(extra_base + e_idx)

	var occluder_surface: MeshSurface = null
	if (
		job.build_occluders
		and (
			not native_shell_verts.is_empty()
			or not occluder_cube_masks.is_empty()
			or not ctm_cube_masks.is_empty()
		)
	):
		occluder_surface = MeshSurface.new()
		if not native_shell_verts.is_empty():
			occluder_surface.vertices.append_array(native_shell_verts)
			occluder_surface.indices.append_array(native_shell_inds)
		for mask_key: Vector2i in occluder_cube_masks:
			_greedy_emit_cubes_collision(
				job, occluder_surface, occluder_cube_masks[mask_key], mask_key.x, mask_key.y
			)
		for mask_key: Vector2i in ctm_cube_masks:
			var src_mask: PackedInt32Array = ctm_cube_masks[mask_key]
			var occ_mask := PackedInt32Array()
			occ_mask.resize(src_mask.size())
			occ_mask.fill(-1)
			var any_opaque := false
			for m_i: int in src_mask.size():
				var ctm_packed: int = src_mask[m_i]
				if ctm_packed < 0:
					continue
				var ctm_item: int = ctm_packed & 0xFFFF
				var ctm_info: Dictionary = job.item_info.get(ctm_item, {})
				if bool(ctm_info.get("opaque", false)):
					occ_mask[m_i] = 1
					any_opaque = true
			if any_opaque:
				_greedy_emit_cubes_collision(
					job, occluder_surface, occ_mask, mask_key.x, mask_key.y
				)

	# When building a separate collision mesh, clone masks before the visual pass
	# clears them (only when AO prevented visual merging or CTM masks exist).
	if separate_collision:
		for mask_key: Vector2i in cube_masks:
			var mask_copy: PackedInt32Array = (cube_masks[mask_key] as PackedInt32Array).duplicate()
			_greedy_emit_cubes_collision(
				job, collision_surface, mask_copy, mask_key.x, mask_key.y
			)
		for mask_key: Vector2i in ctm_cube_masks:
			_greedy_emit_cubes_collision(
				job, collision_surface, ctm_cube_masks[mask_key], mask_key.x, mask_key.y
			)
		for bkey: String in box_masks:
			var entry: Dictionary = box_masks[bkey]
			var mask_copy: PackedInt32Array = (entry["mask"] as PackedInt32Array).duplicate()
			_greedy_emit_box_collision(job, collision_surface, entry, mask_copy)
		for bkey: String in ctm_box_masks:
			var entry: Dictionary = ctm_box_masks[bkey]
			_greedy_emit_box_collision(job, collision_surface, entry, entry["mask"])

	for mask_key: Vector2i in cube_masks:
		_greedy_emit_cubes_visual(
			job, surfaces, cube_masks[mask_key], mask_key.x, mask_key.y
		)

	for bkey: String in box_masks:
		var entry: Dictionary = box_masks[bkey]
		_greedy_emit_box_visual(job, surfaces, entry)

	job.surfaces = surfaces
	job.has_separate_collision = separate_collision
	job.collision_surface = collision_surface
	job.occluder_surface = occluder_surface


static func _put_cube_mask(
	masks: Dictionary,
	direction_id: int,
	local: Vector3i,
	dims: Vector3i,
	item: int
) -> void:
	var axis: int = direction_id >> 1
	var u_axis: int = (axis + 1) % 3
	var v_axis: int = (axis + 2) % 3
	var mask_key := Vector2i(direction_id, local[axis])
	var mask: PackedInt32Array = masks.get(mask_key, PackedInt32Array())
	if mask.is_empty():
		mask.resize(dims[u_axis] * dims[v_axis])
		mask.fill(-1)
		masks[mask_key] = mask
	mask[local[u_axis] + local[v_axis] * dims[u_axis]] = item


static func _is_box_face_culled(
	job: ChunkBuildJob,
	cell: Vector3i,
	rel_bounds: AABB,
	direction_id: int,
	item: int
) -> bool:
	if rel_bounds.size == Vector3.ZERO:
		return false
	var axis: int = direction_id >> 1
	var face_sign: int = 1 if (direction_id & 1) == 1 else -1
	var eps: float = 0.005
	var bmin: Vector3 = rel_bounds.position
	var bmax: Vector3 = rel_bounds.end

	if face_sign > 0:
		if absf(bmax[axis] - job.cell_size[axis]) > eps:
			return false
	elif absf(bmin[axis]) > eps:
		return false

	var neighbor_cell: Vector3i = cell + FACE_NORMALS[direction_id]
	var neighbor_item: int = _job_snap_item(job, neighbor_cell)
	if neighbor_item == GridMap.INVALID_CELL_ITEM:
		return false

	var n_info: Dictionary = job.item_info.get(neighbor_item, {})
	if n_info.is_empty():
		return false

	if bool(n_info.get("cube", false)):
		return bool(n_info.get("opaque", false)) or neighbor_item == item

	if bool(n_info.get("box", false)) and (
		bool(n_info.get("opaque", false)) or neighbor_item == item
	):
		var n_orient: int = _job_snap_orientation(job, neighbor_cell)
		var n_bounds: AABB = job.box_bounds.get(
			(neighbor_item << 5) | (n_orient & 31), AABB()
		)
		if n_bounds.size == Vector3.ZERO:
			return false
		if face_sign > 0:
			if absf(n_bounds.position[axis]) > eps:
				return false
		elif absf(n_bounds.end[axis] - job.cell_size[axis]) > eps:
			return false

		var u_axis: int = (axis + 1) % 3
		var v_axis: int = (axis + 2) % 3
		return (
			n_bounds.position[u_axis] <= bmin[u_axis] + eps
			and n_bounds.end[u_axis] >= bmax[u_axis] - eps
			and n_bounds.position[v_axis] <= bmin[v_axis] + eps
			and n_bounds.end[v_axis] >= bmax[v_axis] - eps
		)

	return false


static func _collect_box_faces(
	job: ChunkBuildJob,
	cell: Vector3i,
	local: Vector3i,
	item: int,
	_orientation: int,
	rel_bounds: AABB,
	box_masks: Dictionary,
	count_debug: bool = false,
	debug_job: ChunkBuildJob = null
) -> int:
	if rel_bounds.size == Vector3.ZERO:
		return 0

	var eps: float = 0.005
	var bmin: Vector3 = rel_bounds.position
	var bmax: Vector3 = rel_bounds.end
	var culled_bits: int = 0

	for direction_id: int in 6:
		if _is_box_face_culled(job, cell, rel_bounds, direction_id, item):
			culled_bits |= (1 << direction_id)
			continue

		var axis: int = direction_id >> 1
		var face_sign: int = 1 if (direction_id & 1) == 1 else -1
		var u_axis: int = (axis + 1) % 3
		var v_axis: int = (axis + 2) % 3
		var plane: float = bmax[axis] if face_sign > 0 else bmin[axis]
		var u0: float = bmin[u_axis]
		var u1: float = bmax[u_axis]
		var v0: float = bmin[v_axis]
		var v1: float = bmax[v_axis]

		var mask_key: String = "%d|%d|%d|%d|%d|%d|%d" % [
			direction_id,
			local[axis],
			roundi(plane * 1000.0),
			roundi(u0 * 1000.0),
			roundi(u1 * 1000.0),
			roundi(v0 * 1000.0),
			roundi(v1 * 1000.0),
		]
		var entry: Variant = box_masks.get(mask_key)
		if entry == null:
			var mask := PackedInt32Array()
			mask.resize(job.dims[u_axis] * job.dims[v_axis])
			mask.fill(-1)
			entry = {
				"direction_id": direction_id,
				"slice": local[axis],
				"plane": plane,
				"u0": u0,
				"u_len": u1 - u0,
				"v0": v0,
				"v_len": v1 - v0,
				"full_u": u0 <= eps and u1 >= job.cell_size[u_axis] - eps,
				"full_v": v0 <= eps and v1 >= job.cell_size[v_axis] - eps,
				"mask": mask,
			}
			box_masks[mask_key] = entry

		var mask_arr: PackedInt32Array = entry["mask"]
		var color_code: int = _job_snap_color_code(job, cell)
		var ao_sig: int = 0
		if count_debug and job.baked_ao and not job.debug_colors and not job.suppress_ao:
			ao_sig = _box_face_ao_sig_job(
				job, cell, direction_id, plane, u0, u1, v0, v1
			)
		mask_arr[local[u_axis] + local[v_axis] * job.dims[u_axis]] = (
			(ao_sig << 23) | (color_code << 16) | (item & 0xFFFF)
		)
		if count_debug and debug_job != null:
			debug_job.debug_faces += 1

	return culled_bits


static func _greedy_emit_cubes_visual(
	job: ChunkBuildJob,
	surfaces: Dictionary,
	mask: PackedInt32Array,
	direction_id: int,
	slice: int
) -> void:
	var axis: int = direction_id >> 1
	var _sign: int = 1 if (direction_id & 1) == 1 else -1
	var u_axis: int = (axis + 1) % 3
	var v_axis: int = (axis + 2) % 3
	var u_dimension: int = job.dims[u_axis]
	var v_dimension: int = job.dims[v_axis]
	var use_ao: bool = (
		job.baked_ao and not job.debug_colors and not job.suppress_ao
	)
	var include_colors: bool = job.debug_colors or use_ao or job.has_colored_cells

	for v: int in v_dimension:
		var u: int = 0
		while u < u_dimension:
			var packed: int = mask[u + v * u_dimension]
			if packed < 0:
				u += 1
				continue

			var ao_sig: int = (packed >> 23) & 0xFF
			var ao00: int = ao_sig & 3
			var ao10: int = (ao_sig >> 2) & 3
			var ao11: int = (ao_sig >> 4) & 3
			var ao01: int = (ao_sig >> 6) & 3
			var cell_low_check: Vector3i = job.origin
			cell_low_check[axis] += slice
			cell_low_check[u_axis] += u
			cell_low_check[v_axis] += v
			var base_lb: int = 0
			var l_uniform: bool = true
			var cached_light_bytes: Array[Vector4i] = []
			if job.voxel_lighting:
				var out_check: Vector3i = cell_low_check
				out_check[axis] += _sign
				base_lb = _job_light_u16(job, out_check)
				# Only allow greedy merging when all 4 corners have uniform light
				# (e.g. open sunlit ground/walls where sky=15, block=0).
				var c00: Vector4i = _corner_light_job(job, out_check, u_axis, v_axis, -1, -1)
				var c10: Vector4i = _corner_light_job(job, out_check, u_axis, v_axis, 1, -1)
				var c11: Vector4i = _corner_light_job(job, out_check, u_axis, v_axis, 1, 1)
				var c01: Vector4i = _corner_light_job(job, out_check, u_axis, v_axis, -1, 1)
				cached_light_bytes = [c00, c10, c11, c01]
				l_uniform = (c00 == c10 and c00 == c11 and c00 == c01)
			var can_merge_u: bool = l_uniform and ((not use_ao) or (ao00 == ao10 and ao01 == ao11))
			var can_merge_v: bool = l_uniform and ((not use_ao) or (ao00 == ao01 and ao10 == ao11))

			var width: int = 1
			var height: int = 1
			if can_merge_u:
				while (
					u + width < u_dimension
					and mask[u + width + v * u_dimension] == packed
				):
					if job.voxel_lighting:
						var next_out: Vector3i = cell_low_check
						next_out[axis] += _sign
						next_out[u_axis] += width
						if _job_light_u16(job, next_out) != base_lb:
							break
					width += 1
			if can_merge_v:
				var can_grow: bool = true
				while can_grow and v + height < v_dimension:
					for k: int in width:
						if mask[u + k + (v + height) * u_dimension] != packed:
							can_grow = false
							break
						if job.voxel_lighting:
							var row_out: Vector3i = cell_low_check
							row_out[axis] += _sign
							row_out[u_axis] += k
							row_out[v_axis] += height
							if _job_light_u16(job, row_out) != base_lb:
								can_grow = false
								break
					if can_grow:
						height += 1

			for dv: int in height:
				for du: int in width:
					mask[u + du + (v + dv) * u_dimension] = -1

			var item: int = packed & 0xFFFF
			var color_code: int = (packed >> 16) & 0x7F
			var tint: Color = _job_color_tint(job, color_code)

			var cell_low: Vector3i = job.origin
			cell_low[axis] += slice
			cell_low[u_axis] += u
			cell_low[v_axis] += v

			var color: Color = Color.WHITE
			if job.debug_colors:
				color = _debug_quad_color(cell_low, direction_id)

			var info: Dictionary = job.item_info[item]
			var array_layer: int = (
				int(info.get("array_layer", -1))
				if job.array_material != null and not job.debug_colors
				else -1
			)
			var use_array: bool = array_layer >= 0
			var mat: Material = (
				job.array_material
				if use_array
				else (
					info["lit_material"]
					if job.use_vlight_materials and info.get("lit_material") != null
					else (
						info["ao_material"]
						if (use_ao or job.has_colored_cells) and info.get("ao_material") != null
						else info["material"]
					)
				)
			)
			var surface: MeshSurface = _job_surface(job, surfaces, mat)

			var base: Vector3 = _job_cell_min(job, cell_low)
			base[axis] += job.cell_size[axis] if _sign > 0 else 0.0
			var span_u: float = float(width) * job.cell_size[u_axis]
			var span_v: float = float(height) * job.cell_size[v_axis]
			var eff_tint: Color = tint
			if use_array:
				var al: Color = info.get("array_albedo", Color.WHITE)
				eff_tint = Color(al.r * tint.r, al.g * tint.g, al.b * tint.b, 1.0)
			var ao_colors: Array[Color] = [
				eff_tint, eff_tint, eff_tint, eff_tint
			]
			if use_ao:
				var b00: float = AO_BRIGHTNESS[ao00]
				var b10: float = AO_BRIGHTNESS[ao10]
				var b11: float = AO_BRIGHTNESS[ao11]
				var b01: float = AO_BRIGHTNESS[ao01]
				ao_colors = [
					Color(b00 * eff_tint.r, b00 * eff_tint.g, b00 * eff_tint.b, 1.0),
					Color(b10 * eff_tint.r, b10 * eff_tint.g, b10 * eff_tint.b, 1.0),
					Color(b11 * eff_tint.r, b11 * eff_tint.g, b11 * eff_tint.b, 1.0),
					Color(b01 * eff_tint.r, b01 * eff_tint.g, b01 * eff_tint.b, 1.0),
				]

			var seam_pad: float = QUAD_SEAM_EPSILON if bool(info.get("opaque", false)) else 0.0
			var uv2_val: Vector2 = (
				Vector2(float(array_layer), float(info.get("array_roughness", 1.0)))
				if use_array
				else Vector2(-1.0, 0.0)
			)
			var light_bytes: Array[Vector4i] = []
			if job.voxel_lighting and not job.debug_colors:
				light_bytes = cached_light_bytes
			elif job.use_vlight_materials and not job.debug_colors:
				light_bytes = [Vector4i(0, 0, 0, 255), Vector4i(0, 0, 0, 255), Vector4i(0, 0, 0, 255), Vector4i(0, 0, 0, 255)]
			_emit_quad_into(
				surface, axis, _sign, u_axis, v_axis, base, span_u, span_v,
				job.cell_size, color, include_colors or use_array, job.debug_colors, ao_colors,
				seam_pad, uv2_val, light_bytes
			)
			job.debug_quads += 1
			u += width


static func _greedy_emit_cubes_collision(
	job: ChunkBuildJob,
	collision_surface: MeshSurface,
	mask: PackedInt32Array,
	direction_id: int,
	slice: int
) -> void:
	var axis: int = direction_id >> 1
	var _sign: int = 1 if (direction_id & 1) == 1 else -1
	var u_axis: int = (axis + 1) % 3
	var v_axis: int = (axis + 2) % 3
	var u_dimension: int = job.dims[u_axis]
	var v_dimension: int = job.dims[v_axis]

	for v: int in v_dimension:
		var u: int = 0
		while u < u_dimension:
			if mask[u + v * u_dimension] < 0:
				u += 1
				continue
			var width: int = 1
			while (
				u + width < u_dimension
				and mask[u + width + v * u_dimension] >= 0
			):
				width += 1
			var height: int = 1
			var can_grow: bool = true
			while can_grow and v + height < v_dimension:
				for k: int in width:
					if mask[u + k + (v + height) * u_dimension] < 0:
						can_grow = false
						break
				if can_grow:
					height += 1
			for dv: int in height:
				for du: int in width:
					mask[u + du + (v + dv) * u_dimension] = -1

			var cell_low: Vector3i = job.origin
			cell_low[axis] += slice
			cell_low[u_axis] += u
			cell_low[v_axis] += v
			var base: Vector3 = _job_cell_min(job, cell_low)
			base[axis] += job.cell_size[axis] if _sign > 0 else 0.0
			_emit_collision_quad(
				collision_surface, axis, _sign, u_axis, v_axis, base,
				float(width) * job.cell_size[u_axis],
				float(height) * job.cell_size[v_axis]
			)
			u += width


static func _greedy_emit_box_visual(
	job: ChunkBuildJob,
	surfaces: Dictionary,
	entry: Dictionary
) -> void:
	var mask: PackedInt32Array = entry["mask"]
	var direction_id: int = int(entry["direction_id"])
	var slice: int = int(entry["slice"])
	var plane: float = float(entry["plane"])
	var u0: float = float(entry["u0"])
	var u_len: float = float(entry["u_len"])
	var v0: float = float(entry["v0"])
	var v_len: float = float(entry["v_len"])
	var full_u: bool = bool(entry["full_u"])
	var full_v: bool = bool(entry["full_v"])

	var axis: int = direction_id >> 1
	var _sign: int = 1 if (direction_id & 1) == 1 else -1
	var u_axis: int = (axis + 1) % 3
	var v_axis: int = (axis + 2) % 3
	var u_dimension: int = job.dims[u_axis]
	var v_dimension: int = job.dims[v_axis]
	var use_ao: bool = (
		job.baked_ao and not job.debug_colors and not job.suppress_ao
	)
	var include_colors: bool = job.debug_colors or use_ao or job.has_colored_cells

	for v: int in v_dimension:
		var u: int = 0
		while u < u_dimension:
			var packed: int = mask[u + v * u_dimension]
			if packed < 0:
				u += 1
				continue

			var ao_sig: int = (packed >> 23) & 0xFF
			var ao00: int = ao_sig & 3
			var ao10: int = (ao_sig >> 2) & 3
			var ao11: int = (ao_sig >> 4) & 3
			var ao01: int = (ao_sig >> 6) & 3
			var cell_low_check: Vector3i = job.origin
			cell_low_check[axis] += slice
			cell_low_check[u_axis] += u
			cell_low_check[v_axis] += v
			var base_lb: int = 0
			var l_uniform: bool = true
			var cached_light_bytes: Array[Vector4i] = []
			if job.voxel_lighting and not job.debug_colors:
				var out_check: Vector3i = cell_low_check
				out_check[axis] += _sign
				base_lb = _job_light_u16(job, out_check)
				var c00: Vector4i = _corner_light_job(job, out_check, u_axis, v_axis, -1, -1)
				var c10: Vector4i = _corner_light_job(job, out_check, u_axis, v_axis, 1, -1)
				var c11: Vector4i = _corner_light_job(job, out_check, u_axis, v_axis, 1, 1)
				var c01: Vector4i = _corner_light_job(job, out_check, u_axis, v_axis, -1, 1)
				cached_light_bytes = [c00, c10, c11, c01]
				l_uniform = (c00 == c10 and c00 == c11 and c00 == c01)
			var can_merge_u: bool = full_u and l_uniform and ((not use_ao) or (ao00 == ao10 and ao01 == ao11))
			var can_merge_v: bool = full_v and l_uniform and ((not use_ao) or (ao00 == ao01 and ao10 == ao11))

			var width: int = 1
			if can_merge_u:
				while (
					u + width < u_dimension
					and mask[u + width + v * u_dimension] == packed
				):
					if job.voxel_lighting and not job.debug_colors:
						var next_out: Vector3i = cell_low_check
						next_out[axis] += _sign
						next_out[u_axis] += width
						if _job_light_u16(job, next_out) != base_lb:
							break
					width += 1

			var height: int = 1
			if can_merge_v:
				var can_grow: bool = true
				while can_grow and v + height < v_dimension:
					for k: int in width:
						if mask[u + k + (v + height) * u_dimension] != packed:
							can_grow = false
							break
						if job.voxel_lighting and not job.debug_colors:
							var row_out: Vector3i = cell_low_check
							row_out[axis] += _sign
							row_out[u_axis] += k
							row_out[v_axis] += height
							if _job_light_u16(job, row_out) != base_lb:
								can_grow = false
								break
					if can_grow:
						height += 1

			for dv: int in height:
				for du: int in width:
					mask[u + du + (v + dv) * u_dimension] = -1

			var item: int = packed & 0xFFFF
			var color_code: int = (packed >> 16) & 0x7F
			var tint: Color = _job_color_tint(job, color_code)

			var cell_low: Vector3i = job.origin
			cell_low[axis] += slice
			cell_low[u_axis] += u
			cell_low[v_axis] += v

			var color: Color = Color.WHITE
			if job.debug_colors:
				color = _debug_quad_color(cell_low, direction_id)

			var info: Dictionary = job.item_info[item]
			var array_layer: int = (
				int(info.get("array_layer", -1))
				if job.array_material != null and not job.debug_colors
				else -1
			)
			var use_array: bool = array_layer >= 0
			var mat: Material = (
				job.array_material
				if use_array
				else (
					info["lit_material"]
					if job.use_vlight_materials and info.get("lit_material") != null
					else (
						info["ao_material"]
						if (use_ao or job.has_colored_cells) and info.get("ao_material") != null
						else info["material"]
					)
				)
			)
			var surface: MeshSurface = _job_surface(job, surfaces, mat)

			var base: Vector3 = _job_cell_min(job, cell_low)
			base[axis] += plane
			base[u_axis] += u0
			base[v_axis] += v0
			var span_u: float = float(width - 1) * job.cell_size[u_axis] + u_len
			var span_v: float = float(height - 1) * job.cell_size[v_axis] + v_len

			var eff_tint: Color = tint
			if use_array:
				var al: Color = info.get("array_albedo", Color.WHITE)
				eff_tint = Color(al.r * tint.r, al.g * tint.g, al.b * tint.b, 1.0)
			var ao_colors: Array[Color] = [
				eff_tint, eff_tint, eff_tint, eff_tint
			]
			if use_ao:
				var b00: float = AO_BRIGHTNESS[ao00]
				var b10: float = AO_BRIGHTNESS[ao10]
				var b11: float = AO_BRIGHTNESS[ao11]
				var b01: float = AO_BRIGHTNESS[ao01]
				ao_colors = [
					Color(b00 * eff_tint.r, b00 * eff_tint.g, b00 * eff_tint.b, 1.0),
					Color(b10 * eff_tint.r, b10 * eff_tint.g, b10 * eff_tint.b, 1.0),
					Color(b11 * eff_tint.r, b11 * eff_tint.g, b11 * eff_tint.b, 1.0),
					Color(b01 * eff_tint.r, b01 * eff_tint.g, b01 * eff_tint.b, 1.0),
				]

			var seam_pad: float = QUAD_SEAM_EPSILON if bool(info.get("opaque", false)) else 0.0
			var uv2_val: Vector2 = (
				Vector2(float(array_layer), float(info.get("array_roughness", 1.0)))
				if use_array
				else Vector2(-1.0, 0.0)
			)
			var light_bytes: Array[Vector4i] = []
			if job.voxel_lighting and not job.debug_colors:
				light_bytes = cached_light_bytes
			elif job.use_vlight_materials and not job.debug_colors:
				light_bytes = [Vector4i(0, 0, 0, 255), Vector4i(0, 0, 0, 255), Vector4i(0, 0, 0, 255), Vector4i(0, 0, 0, 255)]
			_emit_quad_into(
				surface, axis, _sign, u_axis, v_axis, base, span_u, span_v,
				job.cell_size, color, include_colors or use_array, job.debug_colors, ao_colors,
				seam_pad, uv2_val, light_bytes
			)
			job.debug_quads += 1
			u += width


static func _greedy_emit_box_collision(
	job: ChunkBuildJob,
	collision_surface: MeshSurface,
	entry: Dictionary,
	mask: PackedInt32Array
) -> void:
	var direction_id: int = int(entry["direction_id"])
	var slice: int = int(entry["slice"])
	var plane: float = float(entry["plane"])
	var u0: float = float(entry["u0"])
	var u_len: float = float(entry["u_len"])
	var v0: float = float(entry["v0"])
	var v_len: float = float(entry["v_len"])
	var full_u: bool = bool(entry["full_u"])
	var full_v: bool = bool(entry["full_v"])

	var axis: int = direction_id >> 1
	var _sign: int = 1 if (direction_id & 1) == 1 else -1
	var u_axis: int = (axis + 1) % 3
	var v_axis: int = (axis + 2) % 3
	var u_dimension: int = job.dims[u_axis]
	var v_dimension: int = job.dims[v_axis]

	for v: int in v_dimension:
		var u: int = 0
		while u < u_dimension:
			if mask[u + v * u_dimension] < 0:
				u += 1
				continue
			var width: int = 1
			if full_u:
				while (
					u + width < u_dimension
					and mask[u + width + v * u_dimension] >= 0
				):
					width += 1
			var height: int = 1
			if full_v:
				var can_grow: bool = true
				while can_grow and v + height < v_dimension:
					for k: int in width:
						if mask[u + k + (v + height) * u_dimension] < 0:
							can_grow = false
							break
					if can_grow:
						height += 1
			for dv: int in height:
				for du: int in width:
					mask[u + du + (v + dv) * u_dimension] = -1

			var cell_low: Vector3i = job.origin
			cell_low[axis] += slice
			cell_low[u_axis] += u
			cell_low[v_axis] += v
			var base: Vector3 = _job_cell_min(job, cell_low)
			base[axis] += plane
			base[u_axis] += u0
			base[v_axis] += v0
			_emit_collision_quad(
				collision_surface, axis, _sign, u_axis, v_axis, base,
				float(width - 1) * job.cell_size[u_axis] + u_len,
				float(height - 1) * job.cell_size[v_axis] + v_len
			)
			u += width


static func _emit_collision_quad(
	surface: MeshSurface,
	_axis: int,
	_sign: int,
	u_axis: int,
	v_axis: int,
	base: Vector3,
	span_u: float,
	span_v: float
) -> void:
	var p00: Vector3 = base
	var p10: Vector3 = p00
	p10[u_axis] += span_u
	var p11: Vector3 = p10
	p11[v_axis] += span_v
	var p01: Vector3 = p00
	p01[v_axis] += span_v

	var first_index: int = surface.vertices.size()
	surface.vertices.append(p00)
	surface.vertices.append(p10)
	surface.vertices.append(p11)
	surface.vertices.append(p01)

	if _sign > 0:
		surface.indices.append_array(PackedInt32Array([
			first_index, first_index + 2, first_index + 1,
			first_index, first_index + 3, first_index + 2,
		]))
	else:
		surface.indices.append_array(PackedInt32Array([
			first_index, first_index + 1, first_index + 2,
			first_index, first_index + 2, first_index + 3,
		]))


static func _append_surface_slice_to_collision(
	source: MeshSurface,
	from_vertex: int,
	collision_surface: MeshSurface
) -> void:
	var count: int = source.vertices.size() - from_vertex
	if count <= 0:
		return
	var dst_first: int = collision_surface.vertices.size()
	for i: int in range(from_vertex, source.vertices.size()):
		collision_surface.vertices.append(source.vertices[i])
	for i: int in count:
		collision_surface.indices.append(dst_first + i)


static func _emit_quad_into(
	surface: MeshSurface,
	axis: int,
	_sign: int,
	u_axis: int,
	v_axis: int,
	base: Vector3,
	span_u: float,
	span_v: float,
	size: Vector3,
	color: Color,
	include_colors: bool,
	is_debug: bool,
	ao_colors: Array[Color],
	seam_pad: float = 0.0,
	uv2_val: Vector2 = Vector2(-1.0, 0.0),
	light_bytes: Array[Vector4i] = []
) -> void:
	var p00: Vector3 = base
	if seam_pad > 0.0:
		p00[u_axis] -= seam_pad
		p00[v_axis] -= seam_pad
		span_u += seam_pad * 2.0
		span_v += seam_pad * 2.0
	var p10: Vector3 = p00
	p10[u_axis] += span_u
	var p11: Vector3 = p10
	p11[v_axis] += span_v
	var p01: Vector3 = p00
	p01[v_axis] += span_v

	var normal: Vector3 = Vector3.ZERO
	normal[axis] = float(_sign)

	var first_index: int = surface.vertices.size()
	var corners: Array[Vector3] = [p00, p10, p11, p01]
	var emit_uv2: bool = uv2_val.x >= 0.0
	var emit_vlight: bool = light_bytes.size() == 4

	for index in 4:
		surface.vertices.append(corners[index])
		surface.normals.append(normal)
		surface.uvs.append(_face_uv_static(corners[index], axis, _sign, size))
		if emit_uv2:
			surface.uv2s.append(uv2_val)
		if include_colors:
			surface.colors.append(color if is_debug else ao_colors[index])
		if emit_vlight:
			var lb: Vector4i = light_bytes[index]
			surface.custom0.append(lb.x)
			surface.custom0.append(lb.y)
			surface.custom0.append(lb.z)
			surface.custom0.append(lb.w)

	if _sign > 0:
		surface.indices.append_array(PackedInt32Array([
			first_index, first_index + 2, first_index + 1,
			first_index, first_index + 3, first_index + 2,
		]))
	else:
		surface.indices.append_array(PackedInt32Array([
			first_index, first_index + 1, first_index + 2,
			first_index, first_index + 2, first_index + 3,
		]))


func _emit_quad(
	surface: MeshSurface,
	axis: int,
	_sign: int,
	u_axis: int,
	v_axis: int,
	base: Vector3,
	width: int,
	height: int,
	color: Color,
	_cell: Vector3i,
	_direction_id: int
) -> void:
	var size: Vector3 = _grid.cell_size
	var origin_base: Vector3 = base
	origin_base[axis] += size[axis] if _sign > 0 else 0.0
	var ao_colors: Array[Color] = [
		Color.WHITE, Color.WHITE, Color.WHITE, Color.WHITE
	]
	var include_colors: bool = debug_colors or (baked_ao_enabled and not _suppress_ao)
	_emit_quad_into(
		surface, axis, _sign, u_axis, v_axis, origin_base,
		float(width) * size[u_axis], float(height) * size[v_axis],
		size, color, include_colors, debug_colors, ao_colors
	)


## Returns packed 16-bit voxel light: (byte0 << 8) | byte1 where
## byte0 = (sky<<4)|r and byte1 = (g<<4)|b.
static func _job_light_u16(job: ChunkBuildJob, cell: Vector3i) -> int:
	var ck := Vector2i(
		floori(float(cell.x) / 16.0),
		floori(float(cell.z) / 16.0)
	)
	var entry: Variant = job.light_chunks.get(ck, null)
	var lx: int = posmod(cell.x, 16)
	var lz: int = posmod(cell.z, 16)
	if entry == null:
		entry = job.light_chunks.get(job.chunk, null)
		if entry == null:
			return 0xF000
		var base_x: int = job.chunk.x * 16
		var base_z: int = job.chunk.y * 16
		lx = clampi(cell.x - base_x, 0, 15)
		lz = clampi(cell.z - base_z, 0, 15)
	var d: Dictionary = entry as Dictionary
	var min_y: int = int(d["min_y"])
	var max_y: int = int(d["max_y"])
	if cell.y > max_y:
		return 0xF000
	if cell.y < min_y:
		return 0
	var data: PackedByteArray = d["data"]
	var off: int = (((cell.y - min_y) * 16 + lz) * 16 + lx) * 2
	if off >= 0 and off + 1 < data.size():
		return (int(data[off]) << 8) | int(data[off + 1])
	return 0xF000


static func _build_job_snap_light(job: ChunkBuildJob) -> PackedByteArray:
	var total: int = job.snap_dims.x * job.snap_dims.y * job.snap_dims.z
	var out := PackedByteArray()
	out.resize(total * 2)
	var ox: int = job.snap_origin.x
	var oy: int = job.snap_origin.y
	var oz: int = job.snap_origin.z
	var sx: int = job.snap_dims.x
	var sy: int = job.snap_dims.y
	var sz: int = job.snap_dims.z
	var slice_sz: int = sx * sz
	for ly in sy:
		var wy: int = oy + ly
		var y_base: int = ly * slice_sz
		for lz in sz:
			var wz: int = oz + lz
			var row_base: int = y_base + lz * sx
			for lx in sx:
				var u16: int = _job_light_u16(job, Vector3i(ox + lx, wy, wz))
				var dst: int = (row_base + lx) * 2
				out[dst] = (u16 >> 8) & 0xFF
				out[dst + 1] = u16 & 0xFF
	return out


static func _append_vlight_custom0_smooth(
	surface: MeshSurface,
	job: ChunkBuildJob,
	cell: Vector3i,
	local_vertex: Vector3,
	local_normal: Vector3,
	force_outer: bool = false
) -> void:
	if not job.voxel_lighting:
		surface.custom0.append(0)
		surface.custom0.append(0)
		surface.custom0.append(0)
		surface.custom0.append(255)
		return

	var abs_normal := Vector3(
		absf(local_normal.x),
		absf(local_normal.y),
		absf(local_normal.z)
	)
	var axis: int = 1
	if abs_normal.x >= abs_normal.y and abs_normal.x >= abs_normal.z:
		axis = 0
	elif abs_normal.z >= abs_normal.y:
		axis = 2

	var sign_value: float = local_normal[axis]
	if is_zero_approx(sign_value):
		var pc0: int = _job_light_u16(job, cell)
		surface.custom0.append(((pc0 >> 8) & 0x0F) * 17)
		surface.custom0.append(((pc0 >> 4) & 0x0F) * 17)
		surface.custom0.append((pc0 & 0x0F) * 17)
		surface.custom0.append(((pc0 >> 12) & 0x0F) * 17)
		return

	var u_axis: int = (axis + 1) % 3
	var v_axis: int = (axis + 2) % 3
	var cell_min: Vector3 = _job_cell_min(job, cell)
	var local_axis: float = local_vertex[axis] - cell_min[axis]
	var on_outer: bool = force_outer or (
		local_axis >= job.cell_size[axis] - 0.02
		if sign_value > 0.0
		else local_axis <= 0.02
	)
	var outside: Vector3i = cell
	if on_outer:
		outside[axis] += 1 if sign_value > 0.0 else -1
		if not force_outer and _is_ao_solid_job(job, outside):
			outside = cell

	if not job.smooth_lighting:
		var p: int = _job_light_u16(job, outside)
		var pc: int = _job_light_u16(job, cell)
		var sky_n: int = maxi((p >> 12) & 0x0F, (pc >> 12) & 0x0F) if not force_outer else ((p >> 12) & 0x0F)
		var r_n: int = maxi((p >> 8) & 0x0F, (pc >> 8) & 0x0F) if not force_outer else ((p >> 8) & 0x0F)
		var g_n: int = maxi((p >> 4) & 0x0F, (pc >> 4) & 0x0F) if not force_outer else ((p >> 4) & 0x0F)
		var b_n: int = maxi(p & 0x0F, pc & 0x0F) if not force_outer else (p & 0x0F)
		surface.custom0.append(r_n * 17)
		surface.custom0.append(g_n * 17)
		surface.custom0.append(b_n * 17)
		surface.custom0.append(sky_n * 17)
		return

	var du: int = _ao_axis_dir(local_vertex[u_axis] - cell_min[u_axis], job.cell_size[u_axis])
	var dv: int = _ao_axis_dir(local_vertex[v_axis] - cell_min[v_axis], job.cell_size[v_axis])
	var cl: Vector4i = _corner_light_job(job, outside, u_axis, v_axis, du, dv)
	surface.custom0.append(cl.x)
	surface.custom0.append(cl.y)
	surface.custom0.append(cl.z)
	surface.custom0.append(cl.w)


static func _append_vlight_custom0(
	surface: MeshSurface,
	job: ChunkBuildJob,
	cell: Vector3i,
	sample_cell: Vector3i
) -> void:
	if not job.voxel_lighting:
		surface.custom0.append(0)
		surface.custom0.append(0)
		surface.custom0.append(0)
		surface.custom0.append(255)
		return
	var p: int = _job_light_u16(job, sample_cell)
	var pc: int = _job_light_u16(job, cell)
	var sky_n: int = maxi((p >> 12) & 0x0F, (pc >> 12) & 0x0F)
	var r_n: int = maxi((p >> 8) & 0x0F, (pc >> 8) & 0x0F)
	var g_n: int = maxi((p >> 4) & 0x0F, (pc >> 4) & 0x0F)
	var b_n: int = maxi(p & 0x0F, pc & 0x0F)
	surface.custom0.append(r_n * 17)
	surface.custom0.append(g_n * 17)
	surface.custom0.append(b_n * 17)
	surface.custom0.append(sky_n * 17)


static func _corner_light_job(
	job: ChunkBuildJob,
	outside: Vector3i,
	u_axis: int,
	v_axis: int,
	du: int,
	dv: int
) -> Vector4i:
	var p0: int = _job_light_u16(job, outside)
	var sky_sum: int = (p0 >> 12) & 0x0F
	var r_sum: int = (p0 >> 8) & 0x0F
	var g_sum: int = (p0 >> 4) & 0x0F
	var b_sum: int = p0 & 0x0F
	if not job.smooth_lighting:
		return Vector4i(r_sum * 17, g_sum * 17, b_sum * 17, sky_sum * 17)
	var count: int = 1

	var side_u: Vector3i = outside
	side_u[u_axis] += du
	var side_v: Vector3i = outside
	side_v[v_axis] += dv
	var u_open: bool = not _is_ao_solid_job(job, side_u)
	var v_open: bool = not _is_ao_solid_job(job, side_v)

	if u_open:
		var pu: int = _job_light_u16(job, side_u)
		sky_sum += (pu >> 12) & 0x0F
		r_sum += (pu >> 8) & 0x0F
		g_sum += (pu >> 4) & 0x0F
		b_sum += pu & 0x0F
		count += 1
	if v_open:
		var pv: int = _job_light_u16(job, side_v)
		sky_sum += (pv >> 12) & 0x0F
		r_sum += (pv >> 8) & 0x0F
		g_sum += (pv >> 4) & 0x0F
		b_sum += pv & 0x0F
		count += 1
	if u_open or v_open:
		var diag: Vector3i = outside
		diag[u_axis] += du
		diag[v_axis] += dv
		if not _is_ao_solid_job(job, diag):
			var pd: int = _job_light_u16(job, diag)
			sky_sum += (pd >> 12) & 0x0F
			r_sum += (pd >> 8) & 0x0F
			g_sum += (pd >> 4) & 0x0F
			b_sum += pd & 0x0F
			count += 1

	var scale: float = (255.0 / 15.0) / float(count)
	return Vector4i(
		clampi(int(roundf(float(r_sum) * scale)), 0, 255),
		clampi(int(roundf(float(g_sum) * scale)), 0, 255),
		clampi(int(roundf(float(b_sum) * scale)), 0, 255),
		clampi(int(roundf(float(sky_sum) * scale)), 0, 255)
	)


static func _corner_ao_level_job(
	job: ChunkBuildJob,
	outside: Vector3i,
	u_axis: int,
	v_axis: int,
	du: int,
	dv: int
) -> int:
	if du == 0 and dv == 0:
		return 3
	if du == 0:
		var side_v_only: Vector3i = outside
		side_v_only[v_axis] += dv
		return 2 if _is_ao_solid_job(job, side_v_only) else 3
	if dv == 0:
		var side_u_only: Vector3i = outside
		side_u_only[u_axis] += du
		return 2 if _is_ao_solid_job(job, side_u_only) else 3

	var side_u: Vector3i = outside
	var side_v: Vector3i = outside
	var diagonal: Vector3i = outside
	side_u[u_axis] += du
	side_v[v_axis] += dv
	diagonal[u_axis] += du
	diagonal[v_axis] += dv

	var solid_u := _is_ao_solid_job(job, side_u)
	var solid_v := _is_ao_solid_job(job, side_v)
	var solid_diagonal := _is_ao_solid_job(job, diagonal)
	if solid_u and solid_v:
		return 0
	return 3 - int(solid_u) - int(solid_v) - int(solid_diagonal)


static func _cube_face_ao_sig_job(
	job: ChunkBuildJob,
	cell: Vector3i,
	direction_id: int
) -> int:
	var axis: int = direction_id >> 1
	var u_axis: int = (axis + 1) % 3
	var v_axis: int = (axis + 2) % 3
	var outside: Vector3i = cell + FACE_NORMALS[direction_id]
	var ao00: int = _corner_ao_level_job(job, outside, u_axis, v_axis, -1, -1)
	var ao10: int = _corner_ao_level_job(job, outside, u_axis, v_axis, 1, -1)
	var ao11: int = _corner_ao_level_job(job, outside, u_axis, v_axis, 1, 1)
	var ao01: int = _corner_ao_level_job(job, outside, u_axis, v_axis, -1, 1)
	return ao00 | (ao10 << 2) | (ao11 << 4) | (ao01 << 6)


static func _ao_axis_dir(coord: float, cell_extent: float) -> int:
	if coord <= cell_extent * 0.25:
		return -1
	if coord >= cell_extent * 0.75:
		return 1
	return 0


static func _box_face_ao_sig_job(
	job: ChunkBuildJob,
	cell: Vector3i,
	direction_id: int,
	plane: float,
	u0: float,
	u1: float,
	v0: float,
	v1: float
) -> int:
	var axis: int = direction_id >> 1
	var face_sign: int = 1 if (direction_id & 1) == 0 else -1
	var u_axis: int = (axis + 1) % 3
	var v_axis: int = (axis + 2) % 3
	var on_outer := (
		plane >= job.cell_size[axis] - 0.02
		if face_sign > 0
		else plane <= 0.02
	)
	var outside: Vector3i = cell + FACE_NORMALS[direction_id] if on_outer else cell
	var du0: int = _ao_axis_dir(u0, job.cell_size[u_axis])
	var du1: int = _ao_axis_dir(u1, job.cell_size[u_axis])
	var dv0: int = _ao_axis_dir(v0, job.cell_size[v_axis])
	var dv1: int = _ao_axis_dir(v1, job.cell_size[v_axis])
	var ao00: int = _corner_ao_level_job(job, outside, u_axis, v_axis, du0, dv0)
	var ao10: int = _corner_ao_level_job(job, outside, u_axis, v_axis, du1, dv0)
	var ao11: int = _corner_ao_level_job(job, outside, u_axis, v_axis, du1, dv1)
	var ao01: int = _corner_ao_level_job(job, outside, u_axis, v_axis, du0, dv1)
	return ao00 | (ao10 << 2) | (ao11 << 4) | (ao01 << 6)


static func _corner_ao_job(
	job: ChunkBuildJob,
	cell: Vector3i,
	direction_id: int,
	corner: Vector3
) -> Color:
	var axis: int = direction_id >> 1
	var u_axis: int = (axis + 1) % 3
	var v_axis: int = (axis + 2) % 3
	var center: Vector3 = _job_cell_min(job, cell) + job.cell_size * 0.5

	var du: int = 1 if corner[u_axis] > center[u_axis] else -1
	var dv: int = 1 if corner[v_axis] > center[v_axis] else -1

	var outside: Vector3i = cell + FACE_NORMALS[direction_id]
	var side_u: Vector3i = outside
	var side_v: Vector3i = outside
	var diagonal: Vector3i = outside

	side_u[u_axis] += du
	side_v[v_axis] += dv
	diagonal[u_axis] += du
	diagonal[v_axis] += dv

	var solid_u := _is_ao_solid_job(job, side_u)
	var solid_v := _is_ao_solid_job(job, side_v)
	var solid_diagonal := _is_ao_solid_job(job, diagonal)

	var level: int
	if solid_u and solid_v:
		level = 0
	else:
		level = 3 - int(solid_u) - int(solid_v) - int(solid_diagonal)

	var brightness: float = AO_BRIGHTNESS[level]
	return Color(brightness, brightness, brightness, 1.0)


static func _is_ao_solid_job(job: ChunkBuildJob, cell: Vector3i) -> bool:
	var item: int = _job_snap_item(job, cell)
	if item == -1:
		return false
	var info: Dictionary = job.item_info.get(item, {})
	if not bool(info.get("cube", false)):
		return false
	if bool(info.get("ctm", false)):
		return bool(info.get("ao_opaque", false))
	return bool(info.get("opaque", false))


static func _face_uv_static(
	position: Vector3,
	axis: int,
	_sign: int,
	size: Vector3
) -> Vector2:
	var u: float
	var v: float
	match axis:
		0:
			u = -_sign * position.z / size.z
			v = -position.y / size.y
		1:
			u = position.x / size.x
			v = _sign * position.z / size.z
		_:
			u = _sign * position.x / size.x
			v = -position.y / size.y
	return Vector2(u, v)


func _cell_min_corner(cell: Vector3i) -> Vector3:
	var position: Vector3 = _grid.map_to_local(cell)
	var size: Vector3 = _grid.cell_size

	return Vector3(
		position.x - (size.x * 0.5 if _grid.cell_center_x else 0.0),
		position.y - (size.y * 0.5 if _grid.cell_center_y else 0.0),
		position.z - (size.z * 0.5 if _grid.cell_center_z else 0.0),
	)


func _get_surface(
	surfaces: Dictionary,
	material: Material
) -> MeshSurface:
	if debug_colors:
		material = _get_debug_material()

	var key: Variant

	if material != null:
		key = material
	else:
		key = &"none"

	var surface: MeshSurface = surfaces.get(key)

	if surface == null:
		surface = MeshSurface.new()
		surface.material = material
		surfaces[key] = surface

	return surface


# ---------------------------------------------------------------------------
# Debug colors
# ---------------------------------------------------------------------------

func _get_debug_material() -> StandardMaterial3D:
	if _debug_material == null:
		_debug_material = StandardMaterial3D.new()
		_debug_material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		_debug_material.vertex_color_use_as_albedo = true
		_debug_material.albedo_color = Color.WHITE

	return _debug_material


static func _debug_quad_color(cell: Vector3i, direction_id: int) -> Color:
	var hash_value: int = hash(
		Vector4i(cell.x, cell.y, cell.z, direction_id)
	)
	var hue: float = float(posmod(hash_value, 360)) / 360.0

	return Color.from_hsv(hue, 0.8, 0.95)


# ---------------------------------------------------------------------------
# Non-cube items
# ---------------------------------------------------------------------------

func _get_item_parts(item: int) -> Array:
	if _item_part_cache.has(item):
		return _item_part_cache[item]

	var parts: Array = []
	var mesh: Mesh = _grid.mesh_library.get_item_mesh(item)

	if mesh != null:
		# If it's a PrimitiveMesh (like BoxMesh, PrismMesh), we can get its arrays via surface_get_arrays directly 
		# without calling surface_get_primitive_type.
		var is_primitive := mesh is PrimitiveMesh
		
		for surface_index: int in mesh.get_surface_count():
			if not is_primitive:
				# surface_get_primitive_type only exists on certain mesh types or can be skipped safely,
				# but if it's an ArrayMesh we can check or just grab the arrays directly.
				pass

			var arrays: Array = mesh.surface_get_arrays(surface_index)

			if arrays.is_empty() or arrays[Mesh.ARRAY_VERTEX] == null:
				continue

			var vertices: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]

			if vertices.is_empty():
				continue

			var normals: PackedVector3Array = PackedVector3Array()
			if arrays[Mesh.ARRAY_NORMAL] != null:
				normals = arrays[Mesh.ARRAY_NORMAL]

			var uvs: PackedVector2Array = PackedVector2Array()
			if arrays[Mesh.ARRAY_TEX_UV] != null:
				uvs = arrays[Mesh.ARRAY_TEX_UV]

			var indices: PackedInt32Array = PackedInt32Array()
			if arrays[Mesh.ARRAY_INDEX] != null:
				indices = arrays[Mesh.ARRAY_INDEX]

			var pmat: Material = mesh.surface_get_material(surface_index)
			parts.append({
				"material": pmat,
				"no_tint": pmat != null and bool(pmat.get_meta("no_cell_tint", false)),
				"vertices": vertices,
				"normals": normals,
				"uvs": uvs,
				"indices": indices,
			})

	_item_part_cache[item] = parts

	return parts


static func _emit_item_mesh_job(
	job: ChunkBuildJob,
	surfaces: Dictionary,
	cell: Vector3i,
	item: int,
	orientation: int,
	extra_collision: MeshSurface
) -> void:
	var key: int = (item << 5) | (orientation & 31)
	var parts: Array = job.oriented_parts.get(key, [])

	if parts.is_empty():
		return

	var cell_center: Vector3 = _job_cell_min(job, cell) + job.center_offset
	var use_ao: bool = (
		job.baked_ao and not job.debug_colors and not job.suppress_ao
	)
	var use_vlight: bool = job.use_vlight_materials and not job.debug_colors
	var include_colors: bool = job.debug_colors or use_ao or job.has_colored_cells
	var color_code: int = _job_snap_color_code(job, cell)
	var tint: Color = _job_color_tint(job, color_code)

	for part: Dictionary in parts:
		var material: Material = part["material"]
		if job.use_vlight_materials and job.lit_materials.has(material):
			material = job.lit_materials[material]
		elif (use_ao or job.has_colored_cells) and job.ao_materials.has(material):
			material = job.ao_materials[material]
		var part_tint: Color = Color.WHITE if bool(part.get("no_tint", false)) else tint
		var surface: MeshSurface = _job_surface(job, surfaces, material)
		var vertices: PackedVector3Array = part["vertices"]
		var normals: PackedVector3Array = part["normals"]
		var uvs: PackedVector2Array = part["uvs"]
		var indices: PackedInt32Array = part["indices"]
		var first_index: int = surface.vertices.size()
		var col_first: int = (
			extra_collision.vertices.size() if extra_collision != null else 0
		)

		for vertex_index: int in vertices.size():
			var local_vertex: Vector3 = cell_center + vertices[vertex_index]
			surface.vertices.append(local_vertex)
			if extra_collision != null:
				extra_collision.vertices.append(local_vertex)

			var local_normal: Vector3 = (
				normals[vertex_index]
				if vertex_index < normals.size()
				else Vector3.UP
			)
			surface.normals.append(local_normal)

			var uv: Vector2 = (
				uvs[vertex_index]
				if vertex_index < uvs.size()
				else Vector2.ZERO
			)
			surface.uvs.append(uv)

			if job.debug_colors:
				surface.colors.append(Color.WHITE)
			elif include_colors:
				var c: Color = part_tint
				if use_ao:
					var ao: Color = _item_vertex_ao_job(
						job, cell, local_vertex, local_normal
					)
					surface.colors.append(
						Color(ao.r * c.r, ao.g * c.g, ao.b * c.b, 1.0)
					)
				else:
					surface.colors.append(c)

			if use_vlight:
				_append_vlight_custom0_smooth(surface, job, cell, local_vertex, local_normal)

		if indices.is_empty():
			for vertex_index: int in vertices.size():
				surface.indices.append(first_index + vertex_index)
				if extra_collision != null:
					extra_collision.indices.append(col_first + vertex_index)
		else:
			for index: int in indices:
				surface.indices.append(first_index + index)
				if extra_collision != null:
					extra_collision.indices.append(col_first + index)


func _extract_mesh_surface_parts(mesh: Mesh) -> Array:
	var parts: Array = []
	if mesh == null:
		return parts
	for surface_index: int in mesh.get_surface_count():
		var arrays: Array = mesh.surface_get_arrays(surface_index)
		if arrays.is_empty() or arrays[Mesh.ARRAY_VERTEX] == null:
			continue
		var vertices: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
		if vertices.is_empty():
			continue
		var normals: PackedVector3Array = PackedVector3Array()
		if arrays[Mesh.ARRAY_NORMAL] != null:
			normals = arrays[Mesh.ARRAY_NORMAL]
		var uvs: PackedVector2Array = PackedVector2Array()
		if arrays[Mesh.ARRAY_TEX_UV] != null:
			uvs = arrays[Mesh.ARRAY_TEX_UV]
		var indices: PackedInt32Array = PackedInt32Array()
		if arrays[Mesh.ARRAY_INDEX] != null:
			indices = arrays[Mesh.ARRAY_INDEX]
		var pmat: Material = mesh.surface_get_material(surface_index)
		parts.append({
			"material": pmat,
			"no_tint": pmat != null and bool(pmat.get_meta("no_cell_tint", false)),
			"vertices": vertices,
			"normals": normals,
			"uvs": uvs,
			"indices": indices,
		})
	return parts


static func _cbm_connects_to(job: ChunkBuildJob, nidx: int, self_spec: Dictionary) -> bool:
	if nidx < 0 or nidx >= job.snap_items.size():
		return false
	var connect_non_group := bool(self_spec.get("connect_non_group", false))
	if connect_non_group and job.snap_opaque[nidx] != 0:
		return true
	var nb_item: int = job.snap_items[nidx]
	if nb_item < 0 or not job.cbm_specs.has(nb_item):
		return false
	var nb_spec: Dictionary = job.cbm_specs[nb_item]
	var self_group := String(self_spec.get("group", ""))
	var nb_group := String(nb_spec.get("group", ""))
	if not self_group.is_empty() or not nb_group.is_empty():
		return self_group == nb_group
	return String(self_spec.get("kind", "")) == String(nb_spec.get("kind", ""))


static func _cbm_has_non_same_group_block(job: ChunkBuildJob, nidx: int, self_spec: Dictionary) -> bool:
	if nidx < 0 or nidx >= job.snap_items.size():
		return false
	var nb_item: int = job.snap_items[nidx]
	if nb_item < 0:
		return false
	if job.cbm_specs.has(nb_item):
		var nb_spec: Dictionary = job.cbm_specs[nb_item]
		var self_group := String(self_spec.get("group", ""))
		var nb_group := String(nb_spec.get("group", ""))
		if not self_group.is_empty() and self_group == nb_group:
			return false
		if self_group.is_empty() and String(self_spec.get("kind", "")) == String(nb_spec.get("kind", "")):
			return false
	return true


static func _emit_cbm_part_list(
	job: ChunkBuildJob,
	surfaces: Dictionary,
	cell: Vector3i,
	parts: Array,
	basis: Basis,
	extra_collision: MeshSurface
) -> void:
	if parts.is_empty():
		return
	var cell_center: Vector3 = _job_cell_min(job, cell) + job.center_offset
	var use_ao: bool = (
		job.baked_ao and not job.debug_colors and not job.suppress_ao
	)
	var use_vlight: bool = job.use_vlight_materials and not job.debug_colors
	var include_colors: bool = job.debug_colors or use_ao or job.has_colored_cells
	var color_code: int = _job_snap_color_code(job, cell)
	var tint: Color = _job_color_tint(job, color_code)
	var has_rot: bool = basis != Basis.IDENTITY

	for part: Dictionary in parts:
		var material: Material = part["material"]
		if job.use_vlight_materials and job.lit_materials.has(material):
			material = job.lit_materials[material]
		elif (use_ao or job.has_colored_cells) and job.ao_materials.has(material):
			material = job.ao_materials[material]
		var part_tint: Color = Color.WHITE if bool(part.get("no_tint", false)) else tint
		var surface: MeshSurface = _job_surface(job, surfaces, material)
		var vertices: PackedVector3Array = part["vertices"]
		var normals: PackedVector3Array = part["normals"]
		var uvs: PackedVector2Array = part["uvs"]
		var indices: PackedInt32Array = part["indices"]
		var first_index: int = surface.vertices.size()
		var col_first: int = (
			extra_collision.vertices.size() if extra_collision != null else 0
		)

		for vi: int in vertices.size():
			var v: Vector3 = vertices[vi]
			if has_rot:
				v = basis * v
			var local_vertex: Vector3 = cell_center + v
			surface.vertices.append(local_vertex)
			if extra_collision != null:
				extra_collision.vertices.append(local_vertex)

			var n: Vector3 = normals[vi] if vi < normals.size() else Vector3.UP
			if has_rot:
				n = (basis * n).normalized()
			surface.normals.append(n)
			surface.uvs.append(uvs[vi] if vi < uvs.size() else Vector2.ZERO)

			if job.debug_colors:
				surface.colors.append(Color.WHITE)
			elif include_colors:
				var c: Color = part_tint
				if use_ao:
					var ao: Color = _item_vertex_ao_job(job, cell, local_vertex, n)
					surface.colors.append(Color(ao.r * c.r, ao.g * c.g, ao.b * c.b, 1.0))
				else:
					surface.colors.append(c)

			if use_vlight:
				_append_vlight_custom0_smooth(surface, job, cell, local_vertex, n)

		if indices.is_empty():
			for vi: int in vertices.size():
				surface.indices.append(first_index + vi)
				if extra_collision != null:
					extra_collision.indices.append(col_first + vi)
		else:
			for index: int in indices:
				surface.indices.append(first_index + index)
				if extra_collision != null:
					extra_collision.indices.append(col_first + index)


static func _cbm_stair_axes(job: ChunkBuildJob, orientation: int) -> Dictionary:
	var b: Basis = job.orientation_bases.get(orientation, Basis.IDENTITY)
	var front := Vector3i(
		roundi(b.z.x),
		roundi(b.z.y),
		roundi(b.z.z)
	)
	var right := Vector3i(
		roundi(b.x.x),
		roundi(b.x.y),
		roundi(b.x.z)
	)
	var up := Vector3i(
		roundi(b.y.x),
		roundi(b.y.y),
		roundi(b.y.z)
	)
	return {"front": front, "right": right, "up": up, "basis": b}


static func _emit_cbm_item_job(
	job: ChunkBuildJob,
	surfaces: Dictionary,
	cell: Vector3i,
	idx: int,
	item: int,
	orientation: int,
	extra_collision: MeshSurface
) -> void:
	var spec: Dictionary = job.cbm_specs.get(item, {})
	var parts_map: Dictionary = job.cbm_parts.get(item, {})
	if spec.is_empty() or parts_map.is_empty():
		return

	var kind := String(spec.get("kind", "none"))
	match kind:
		"fence", "wall", "bar_connect":
			var px := _cbm_connects_to(job, idx + 1, spec)
			var nx := _cbm_connects_to(job, idx - 1, spec)
			var pz := _cbm_connects_to(job, idx + job.snap_dims.x, spec)
			var nz := _cbm_connects_to(job, idx - job.snap_dims.x, spec)
			var mask := (1 if px else 0) | (2 if nx else 0) | (4 if pz else 0) | (8 if nz else 0)

			var is_straight := (mask == 3 or mask == 12)
			var post_spacing := maxi(0, int(spec.get("post_spacing", 0)))
			var cond_post := false
			if kind == "fence" or kind == "wall":
				if bool(spec.get("post_on_above", false)) and _cbm_has_non_same_group_block(job, idx + job.snap_slice, spec):
					cond_post = true
				elif bool(spec.get("post_on_below", false)) and _cbm_has_non_same_group_block(job, idx - job.snap_slice, spec):
					cond_post = true
				elif bool(spec.get("post_on_neighbor", false)) and (
					_cbm_has_non_same_group_block(job, idx + 1, spec)
					or _cbm_has_non_same_group_block(job, idx - 1, spec)
					or _cbm_has_non_same_group_block(job, idx + job.snap_dims.x, spec)
					or _cbm_has_non_same_group_block(job, idx - job.snap_dims.x, spec)
				):
					cond_post = true

			var fence_no_post := false
			if kind == "fence":
				var has_post := true
				if post_spacing > 0 and is_straight and not cond_post:
					var axis_coord := cell.x if mask == 3 else cell.z
					has_post = (posmod(axis_coord, post_spacing + 1) == 0)
				fence_no_post = not has_post
				if has_post:
					_emit_cbm_part_list(job, surfaces, cell, parts_map.get("post", []), Basis.IDENTITY, extra_collision)
			elif kind == "wall":
				var has_tall_post := (not is_straight) or cond_post
				if not has_tall_post and post_spacing > 0:
					var axis_coord := cell.x if mask == 3 else cell.z
					has_tall_post = (posmod(axis_coord, post_spacing + 1) == 0)
				var post_key := "post_tall" if has_tall_post else "post_low"
				_emit_cbm_part_list(job, surfaces, cell, parts_map.get(post_key, []), Basis.IDENTITY, extra_collision)
			elif kind == "bar_connect":
				if mask != 3 and mask != 12:
					_emit_cbm_part_list(job, surfaces, cell, parts_map.get("post", []), Basis.IDENTITY, extra_collision)

			var arm_prefix := "arm_no_post_" if (kind == "fence" and fence_no_post) else "arm_"
			if px:
				_emit_cbm_part_list(job, surfaces, cell, parts_map.get(arm_prefix + "+x", parts_map.get("arm_+x", [])), Basis.IDENTITY, extra_collision)
			if nx:
				_emit_cbm_part_list(job, surfaces, cell, parts_map.get(arm_prefix + "-x", parts_map.get("arm_-x", [])), Basis.IDENTITY, extra_collision)
			if pz:
				_emit_cbm_part_list(job, surfaces, cell, parts_map.get(arm_prefix + "+z", parts_map.get("arm_+z", [])), Basis.IDENTITY, extra_collision)
			if nz:
				_emit_cbm_part_list(job, surfaces, cell, parts_map.get(arm_prefix + "-z", parts_map.get("arm_-z", [])), Basis.IDENTITY, extra_collision)

		"stairs_connect":
			var axes := _cbm_stair_axes(job, orientation)
			var front: Vector3i = axes["front"]
			var right: Vector3i = axes["right"]
			var up: Vector3i = axes["up"]
			var basis: Basis = axes["basis"]
			var part_key := "straight"

			# Check outer corner (neighbor in -front / back direction) and inner corner (neighbor in +front direction).
			var back_nidx := _job_snap_index(job, cell - front)
			var front_nidx := _job_snap_index(job, cell + front)

			var matched_outer := false
			if back_nidx >= 0:
				var nb_item := job.snap_items[back_nidx]
				var nb_spec: Dictionary = job.cbm_specs.get(nb_item, {})
				if String(nb_spec.get("kind", "")) == "stairs_connect":
					var nb_axes := _cbm_stair_axes(job, job.snap_orientations[back_nidx])
					if nb_axes["up"] == up:
						if nb_axes["front"] == right:
							part_key = "outer_right"
							matched_outer = true
						elif nb_axes["front"] == -right:
							part_key = "outer_left"
							matched_outer = true

			if not matched_outer and front_nidx >= 0:
				var nb_item := job.snap_items[front_nidx]
				var nb_spec: Dictionary = job.cbm_specs.get(nb_item, {})
				if String(nb_spec.get("kind", "")) == "stairs_connect":
					var nb_axes := _cbm_stair_axes(job, job.snap_orientations[front_nidx])
					if nb_axes["up"] == up:
						if nb_axes["front"] == right:
							part_key = "inner_right"
						elif nb_axes["front"] == -right:
							part_key = "inner_left"

			_emit_cbm_part_list(job, surfaces, cell, parts_map.get(part_key, parts_map.get("straight", [])), basis, extra_collision)


# ---------------------------------------------------------------------------
# Non-full block AO
# ---------------------------------------------------------------------------

func _item_ao_material(material: BaseMaterial3D) -> BaseMaterial3D:
	var key: int = material.get_instance_id()
	var cached: Variant = _item_ao_material_cache.get(key)
	if cached is BaseMaterial3D:
		return cached
	var duplicated_material := material.duplicate() as BaseMaterial3D
	if duplicated_material == null:
		return material
	duplicated_material.vertex_color_use_as_albedo = true
	_item_ao_material_cache[key] = duplicated_material
	return duplicated_material


func _item_lit_material(material: BaseMaterial3D) -> Material:
	if material == null:
		return null
	if (
		material.shading_mode == BaseMaterial3D.SHADING_MODE_UNSHADED
		or material.emission_enabled
	):
		return material
	var key: int = material.get_instance_id()
	var cached: Variant = _item_lit_material_cache.get(key)
	if cached is ShaderMaterial:
		return cached as ShaderMaterial
	var smat := ShaderMaterial.new()
	var is_blended: bool = (
		material.transparency == BaseMaterial3D.TRANSPARENCY_ALPHA
		or material.transparency == BaseMaterial3D.TRANSPARENCY_ALPHA_DEPTH_PRE_PASS
	)
	smat.shader = ITEM_LIT_BLEND_SHADER if is_blended else ITEM_LIT_SHADER
	if material.albedo_texture != null:
		smat.set_shader_parameter("albedo_texture", material.albedo_texture)
		smat.set_shader_parameter("u_has_texture", 1.0)
	else:
		smat.set_shader_parameter("u_has_texture", 0.0)
	smat.set_shader_parameter("u_albedo_color", material.albedo_color)
	smat.set_shader_parameter("u_roughness", material.roughness)
	smat.set_shader_parameter("u_metallic", material.metallic)
	if not is_blended:
		var scissor: float = (
			material.alpha_scissor_threshold
			if material.transparency == BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR
			else 0.0
		)
		smat.set_shader_parameter("u_alpha_scissor", scissor)
	smat.set_shader_parameter("u_voxel_light_enabled", 1.0 if voxel_lighting_enabled else 0.0)
	smat.set_shader_parameter("u_sky_light_energy", _voxel_sky_energy)
	smat.set_shader_parameter("u_sky_top_color", _voxel_sky_top)
	smat.set_shader_parameter("u_sky_horizon_color", _voxel_sky_horizon)
	smat.set_shader_parameter("u_ground_color", _voxel_ground_color)
	smat.set_shader_parameter("u_sky_falloff", _voxel_sky_falloff)
	smat.set_shader_parameter("u_block_falloff", _voxel_block_falloff)
	smat.set_shader_parameter("u_sky_ambient_strength", _voxel_sky_ambient_strength)
	smat.set_shader_parameter("u_min_cave_ambient", _voxel_min_cave_ambient)
	smat.render_priority = material.render_priority
	if material.has_meta("no_tint_face_mask"):
		smat.set_meta("no_tint_face_mask", material.get_meta("no_tint_face_mask"))
	if material.has_meta("no_cell_tint"):
		smat.set_meta("no_cell_tint", material.get_meta("no_cell_tint"))
	_item_lit_material_cache[key] = smat
	return smat


## Per-vertex AO for slabs, stairs, panels and other non-full items. The
## classic corner test is applied around the vertex using the face's tangent
## axes, so partial blocks darken against neighbouring cells instead of staying
## flat white.
static func _item_vertex_ao_job(
	job: ChunkBuildJob,
	cell: Vector3i,
	local_vertex: Vector3,
	local_normal: Vector3
) -> Color:
	var abs_normal := Vector3(
		absf(local_normal.x),
		absf(local_normal.y),
		absf(local_normal.z)
	)
	var axis: int = 1
	if abs_normal.x >= abs_normal.y and abs_normal.x >= abs_normal.z:
		axis = 0
	elif abs_normal.z >= abs_normal.y:
		axis = 2

	var sign_value: float = local_normal[axis]
	if is_zero_approx(sign_value):
		return Color.WHITE

	var u_axis: int = (axis + 1) % 3
	var v_axis: int = (axis + 2) % 3
	var cell_min: Vector3 = _job_cell_min(job, cell)
	var local_axis: float = local_vertex[axis] - cell_min[axis]
	var on_outer := (
		local_axis >= job.cell_size[axis] - 0.02
		if sign_value > 0.0
		else local_axis <= 0.02
	)
	var du: int = _ao_axis_dir(local_vertex[u_axis] - cell_min[u_axis], job.cell_size[u_axis])
	var dv: int = _ao_axis_dir(local_vertex[v_axis] - cell_min[v_axis], job.cell_size[v_axis])

	var outside := cell
	if on_outer:
		outside[axis] += 1 if sign_value > 0.0 else -1

	var level: int = _corner_ao_level_job(job, outside, u_axis, v_axis, du, dv)
	var brightness: float = AO_BRIGHTNESS[level]
	return Color(brightness, brightness, brightness, 1.0)


# ---------------------------------------------------------------------------
# Connected textures
# ---------------------------------------------------------------------------

## Emits one quad per visible face of a connected-texture block. CTM faces are
## never greedy-merged: each face samples the atlas tile selected by its eight
## in-plane neighbours.
static func _emit_ctm_block_job(
	job: ChunkBuildJob,
	surfaces: Dictionary,
	cell: Vector3i,
	item: int,
	local: Vector3i,
	ctm_cube_masks: Dictionary
) -> void:
	var surface: MeshSurface = _job_surface(
		job, surfaces, job.ctm_materials.get(item)
	)
	var size: Vector3 = job.cell_size
	var base: String = String(job.ctm_bases.get(item, ""))

	for direction_id: int in 6:
		var neighbor: int = _job_snap_item(
			job, cell + FACE_NORMALS[direction_id]
		)
		if not _face_visible_in(job.item_info, item, neighbor):
			continue

		if job.build_collision:
			_put_cube_mask(ctm_cube_masks, direction_id, local, job.dims, item)

		var axis: int = direction_id >> 1
		var face_sign: int = 1 if (direction_id & 1) == 1 else -1
		var dirs: Array = _ctm_face_dirs(axis, face_sign)
		var u_dir: Vector3i = dirs[0]
		var v_dir: Vector3i = dirs[1]
		var mask: int = _ctm_mask_for_base_job(job, cell, base, u_dir, v_dir)

		_emit_ctm_quad_job(
			job, surface, axis, face_sign, u_dir, v_dir, cell, size, mask, direction_id
		)
		job.debug_faces += 1
		job.debug_quads += 1


## Texture-space U/V world directions for a face. V points "down" the sprite,
## matching Image row order; this also defines which world offsets the eight
## mask bits sample.
static func _ctm_face_dirs(axis: int, face_sign: int) -> Array:
	return VoxelMeshBuilderScript.ctm_face_dirs(axis, face_sign)


## Eight-neighbour CTM mask for a face, comparing the CTM source group rather
## than the exact item id, so a full block and its slab/stair variants connect.
## Bit order: N=1 E=2 S=4 W=8 NE=16 SE=32 SW=64 NW=128.
static func _ctm_mask_for_base_job(
	job: ChunkBuildJob,
	cell: Vector3i,
	base: String,
	u_dir: Vector3i,
	v_dir: Vector3i
) -> int:
	if base.is_empty():
		return 0

	var base_color_code: int = _job_snap_color_code(job, cell)
	var mask: int = 0
	var checks: Array = [
		[1, -v_dir],
		[2, u_dir],
		[4, v_dir],
		[8, -u_dir],
		[16, u_dir - v_dir],
		[32, u_dir + v_dir],
		[64, -u_dir + v_dir],
		[128, -u_dir - v_dir],
	]
	for check: Array in checks:
		var n_cell: Vector3i = cell + check[1]
		var neighbor: int = _job_snap_item(job, n_cell)
		if (
			neighbor >= 0
			and String(job.ctm_bases.get(neighbor, "")) == base
			and _job_snap_color_code(job, n_cell) == base_color_code
		):
			mask |= int(check[0])
	return mask


static func _emit_ctm_quad_job(
	job: ChunkBuildJob,
	surface: MeshSurface,
	axis: int,
	face_sign: int,
	u_dir: Vector3i,
	v_dir: Vector3i,
	cell: Vector3i,
	size: Vector3,
	mask: int,
	direction_id: int
) -> void:
	var cell_min: Vector3 = _job_cell_min(job, cell)
	var u_axis: int = (axis + 1) % 3
	var v_axis: int = (axis + 2) % 3

	# Geometry always spans the cell in positive axis order; the texture
	# directions are applied to the UVs below. Using u_dir/v_dir for the
	# geometry would shift the quad one cell whenever a texture axis points
	# negative.
	var p00: Vector3 = cell_min
	p00[axis] += size[axis] if face_sign > 0 else 0.0

	var p10: Vector3 = p00
	p10[u_axis] += size[u_axis]

	var p11: Vector3 = p10
	p11[v_axis] += size[v_axis]

	var p01: Vector3 = p00
	p01[v_axis] += size[v_axis]

	var normal: Vector3 = Vector3.ZERO
	normal[axis] = float(face_sign)

	# Tile coordinates, not atlas UVs: both components must be whole tile
	# indices. `mask / grid` is integer division; using a float here shifts
	# every non-multiple-of-16 mask down by up to 15 source pixels and bleeds
	# into the next atlas row.
	var tile := Vector2(
		float(mask % CTM_ATLAS_GRID),
		float(floori(float(mask) / float(CTM_ATLAS_GRID)))
	)
	var first_index: int = surface.vertices.size()
	var corners: Array[Vector3] = [p00, p10, p11, p01]
	var u_vec: Vector3 = Vector3(u_dir)
	var v_vec: Vector3 = Vector3(v_dir)
	var u_extent: float = absf(u_vec.dot(size))
	var v_extent: float = absf(v_vec.dot(size))
	var u_base: float = minf(0.0, u_vec.dot(size))
	var v_base: float = minf(0.0, v_vec.dot(size))
	var debug_color: Color = Color.WHITE
	if job.debug_colors:
		debug_color = _debug_quad_color(cell, direction_id)
	var use_ao: bool = (
		job.baked_ao and not job.debug_colors and not job.suppress_ao
	)
	var color_code: int = _job_snap_color_code(job, cell)
	var tint: Color = _job_color_tint(job, color_code)
	var ctm_mat: Material = job.ctm_materials.get(_job_snap_item(job, cell))
	if ctm_mat != null:
		var nt_mask: int = int(ctm_mat.get_meta("no_tint_face_mask", 0))
		if nt_mask != 0:
			var fbit: int = 0
			if normal.x > 0.5:
				fbit = 1
			elif normal.x < -0.5:
				fbit = 2
			elif normal.y > 0.5:
				fbit = 4
			elif normal.y < -0.5:
				fbit = 8
			elif normal.z > 0.5:
				fbit = 16
			elif normal.z < -0.5:
				fbit = 32
			if (nt_mask & fbit) != 0:
				tint = Color.WHITE
	var use_vlight_ctm: bool = job.use_vlight_materials and not job.debug_colors
	var out_ctm: Vector3i = cell
	out_ctm[axis] += face_sign

	for corner: Vector3 in corners:
		var local: Vector3 = corner - cell_min
		var uv := Vector2(
			(local.dot(u_vec) - u_base) / u_extent,
			(local.dot(v_vec) - v_base) / v_extent
		)
		surface.vertices.append(corner)
		surface.normals.append(normal)
		surface.uvs.append(
			(tile + uv) / float(CTM_ATLAS_GRID)
		)

		if job.debug_colors:
			surface.colors.append(debug_color)
		elif use_ao:
			var ao: Color = _corner_ao_job(job, cell, direction_id, corner)
			surface.colors.append(
				Color(ao.r * tint.r, ao.g * tint.g, ao.b * tint.b, 1.0)
			)
		else:
			surface.colors.append(tint)

		if use_vlight_ctm:
			_append_vlight_custom0_smooth(surface, job, cell, corner, normal, true)

	if face_sign > 0:
		surface.indices.append_array(PackedInt32Array([
			first_index,
			first_index + 2,
			first_index + 1,
			first_index,
			first_index + 3,
			first_index + 2,
		]))
	else:
		surface.indices.append_array(PackedInt32Array([
			first_index,
			first_index + 1,
			first_index + 2,
			first_index,
			first_index + 2,
			first_index + 3,
		]))


## Dynamic CTM for non-cube items (slabs, stairs, panels). The item's triangles
## keep their authored geometry, but each triangle samples the CTM atlas tile
## selected by its face's eight in-plane neighbours. UVs use the same
## cell-space projection as full blocks, so partial faces sample the matching
## slice of the tile instead of stretching it.
static func _emit_ctm_item_mesh_job(
	job: ChunkBuildJob,
	surfaces: Dictionary,
	cell: Vector3i,
	item: int,
	orientation: int,
	culled_bits: int
) -> void:
	var key: int = (item << 5) | (orientation & 31)
	var parts: Array = job.oriented_parts.get(key, [])
	if parts.is_empty():
		return

	var surface: MeshSurface = _job_surface(
		job, surfaces, job.ctm_materials.get(item)
	)
	var size: Vector3 = job.cell_size
	var base: String = String(job.ctm_bases.get(item, ""))
	var cell_min: Vector3 = _job_cell_min(job, cell)
	var cell_center: Vector3 = cell_min + job.center_offset
	var use_ao: bool = (
		job.baked_ao and not job.debug_colors and not job.suppress_ao
	)
	var color_code: int = _job_snap_color_code(job, cell)
	var tint: Color = _job_color_tint(job, color_code)
	var use_vlight: bool = job.use_vlight_materials and not job.debug_colors

	# The mask only depends on the face axis/sign, so one tile is reused for
	# every triangle of that face direction (both stair steps, all four sides).
	var tile_cache: Dictionary = {}

	for part: Dictionary in parts:
		var part_tint: Color = Color.WHITE if bool(part.get("no_tint", false)) else tint
		var vertices: PackedVector3Array = part["vertices"]
		var normals: PackedVector3Array = part["normals"]
		var indices: PackedInt32Array = part["indices"]
		var count: int = (
			indices.size() if not indices.is_empty() else vertices.size()
		)
		if count < 3:
			continue

		for t in range(0, count - 2, 3):
			var i0: int = indices[t] if not indices.is_empty() else t
			var i1: int = indices[t + 1] if not indices.is_empty() else t + 1
			var i2: int = indices[t + 2] if not indices.is_empty() else t + 2

			if (
				i0 >= vertices.size()
				or i1 >= vertices.size()
				or i2 >= vertices.size()
			):
				continue

			var world: Array[Vector3] = [
				cell_center + vertices[i0],
				cell_center + vertices[i1],
				cell_center + vertices[i2],
			]
			var face_normal := Vector3.ZERO
			for index: int in [i0, i1, i2]:
				if index < normals.size():
					face_normal += normals[index]
			if face_normal.length_squared() < 0.000001:
				face_normal = (
					(world[1] - world[0]).cross(world[2] - world[0])
				)
			face_normal = face_normal.normalized()

			var abs_normal := face_normal.abs()
			var axis: int = 0
			if (
				abs_normal.y >= abs_normal.x
				and abs_normal.y >= abs_normal.z
			):
				axis = 1
			elif abs_normal.z >= abs_normal.x:
				axis = 2

			var face_sign: int = 1 if face_normal[axis] >= 0.0 else -1
			if culled_bits != 0:
				var dir_id: int = axis * 2 + (1 if face_sign > 0 else 0)
				if (culled_bits & (1 << dir_id)) != 0:
					var plane: float = size[axis] if face_sign > 0 else 0.0
					if (
						absf((world[0][axis] - cell_min[axis]) - plane) <= 0.005
						and absf((world[1][axis] - cell_min[axis]) - plane) <= 0.005
						and absf((world[2][axis] - cell_min[axis]) - plane) <= 0.005
					):
						continue

			var dirs: Array = _ctm_face_dirs(axis, face_sign)
			var u_vec := Vector3(dirs[0])
			var v_vec := Vector3(dirs[1])
			var dir_key := Vector2i(axis, face_sign)
			var tile: Vector2 = tile_cache.get(
				dir_key,
				Vector2(-1.0, -1.0)
			)

			if tile.x < 0.0:
				var mask: int = _ctm_mask_for_base_job(
					job, cell, base, dirs[0], dirs[1]
				)
				tile = Vector2(
					float(mask % CTM_ATLAS_GRID),
					float(floori(float(mask) / float(CTM_ATLAS_GRID)))
				)
				tile_cache[dir_key] = tile

			var u_extent: float = absf(u_vec.dot(size))
			var v_extent: float = absf(v_vec.dot(size))
			var u_base: float = minf(0.0, u_vec.dot(size))
			var v_base: float = minf(0.0, v_vec.dot(size))
			var normal := Vector3.ZERO
			normal[axis] = float(face_sign)

			var first_index: int = surface.vertices.size()
			for corner: Vector3 in world:
				var local: Vector3 = corner - cell_min
				var uv := Vector2(
					(local.dot(u_vec) - u_base) / u_extent,
					(local.dot(v_vec) - v_base) / v_extent
				)
				surface.vertices.append(corner)
				surface.normals.append(normal)
				surface.uvs.append(
					(tile + uv) / float(CTM_ATLAS_GRID)
				)

				if job.debug_colors:
					surface.colors.append(Color.WHITE)
				else:
					var c: Color = part_tint
					if use_ao:
						var ao: Color = _item_vertex_ao_job(job, cell, corner, normal)
						surface.colors.append(
							Color(ao.r * c.r, ao.g * c.g, ao.b * c.b, 1.0)
						)
					else:
						surface.colors.append(c)

				if use_vlight:
					_append_vlight_custom0_smooth(surface, job, cell, corner, normal)

			surface.indices.append_array(PackedInt32Array([
				first_index,
				first_index + 1,
				first_index + 2,
			]))


# ---------------------------------------------------------------------------
# Committing meshes
# ---------------------------------------------------------------------------

func _commit_job_result(job: ChunkBuildJob, immediate_collision: bool = true) -> void:
	var prev_lod: int = int(_chunk_lod.get(job.chunk, -1))
	_chunk_lod[job.chunk] = 0
	_lod0_pending_retire.erase(job.chunk)

	var collision_mesh: ArrayMesh = null
	if (
		job.has_separate_collision
		and job.collision_surface != null
		and not job.collision_surface.vertices.is_empty()
	):
		collision_mesh = ArrayMesh.new()
		var col_arrays: Array = []
		col_arrays.resize(Mesh.ARRAY_MAX)
		col_arrays[Mesh.ARRAY_VERTEX] = job.collision_surface.vertices
		col_arrays[Mesh.ARRAY_INDEX] = job.collision_surface.indices
		collision_mesh.add_surface_from_arrays(
			Mesh.PRIMITIVE_TRIANGLES,
			col_arrays
		)

	_commit_chunk(
		job.chunk,
		job.surfaces,
		collision_mesh,
		immediate_collision,
		job.occluder_surface
	)

	# Now that the LOD0 mesh is committed and visible, allow any coarser LOD
	# region covering this chunk to carve it out (or prune itself if empty).
	if _lod_enabled:
		for parent_lod: int in [1, 2]:
			var r_key: Vector3i = _chunk_to_lod_region(job.chunk, parent_lod)
			if (
				prev_lod == parent_lod
				or _lod_region_nodes.has(r_key)
				or _dirty_lod_regions.has(r_key)
				or _in_flight_lod_jobs.has(r_key)
			):
				_mark_lod_region_dirty(r_key)

	if job.debug_colors:
		print(
			"[ChunkMesher] chunk %s: %d visible faces -> %d quads (%.1fx fewer)"
			% [
				job.chunk,
				job.debug_faces,
				job.debug_quads,
				float(job.debug_faces) / float(maxi(job.debug_quads, 1)),
			]
		)


static func _is_blended_transparent_material(material: Material) -> bool:
	if material is BaseMaterial3D:
		var t := (material as BaseMaterial3D).transparency
		return (
			t == BaseMaterial3D.TRANSPARENCY_ALPHA
			or t == BaseMaterial3D.TRANSPARENCY_ALPHA_DEPTH_PRE_PASS
		)
	if material is ShaderMaterial:
		return (material as ShaderMaterial).shader == ITEM_LIT_BLEND_SHADER
	return false


func _commit_chunk(
	chunk: Vector2i,
	surfaces: Dictionary,
	collision_mesh: ArrayMesh = null,
	immediate_collision: bool = true,
	occluder_surface: MeshSurface = null
) -> void:
	# Reuse the chunk's ArrayMesh instead of allocating a new mesh resource on
	# every rebuild. Blended transparent surfaces (CTM/non-CTM glass) go into a
	# separate tight-AABB MeshInstance3D so they sort against water/fire by the
	# glass blocks' own bounds instead of the entire 16x16xH opaque chunk.
	var node: MeshInstance3D = _chunk_nodes.get(chunk)

	if node == null or not is_instance_valid(node):
		node = _acquire_chunk_mesh_node(chunk)
		_chunk_nodes[chunk] = node

	var mesh := node.mesh as ArrayMesh
	if mesh == null:
		mesh = ArrayMesh.new()
		node.mesh = mesh
	else:
		mesh.clear_surfaces()

	var trans_surfaces: Array[MeshSurface] = []
	for key: Variant in surfaces:
		var surface: MeshSurface = surfaces[key]
		if surface.vertices.is_empty():
			continue
		if _is_blended_transparent_material(surface.material):
			trans_surfaces.append(surface)
			continue
		_add_surface_to_array_mesh(mesh, surface)

	var trans_mesh: ArrayMesh = null
	if not trans_surfaces.is_empty():
		var trans_node: MeshInstance3D = _transparent_chunk_nodes.get(chunk)
		if trans_node == null or not is_instance_valid(trans_node):
			trans_node = _acquire_chunk_mesh_node(chunk)
			trans_node.name = "ChunkTrans_%d_%d" % [chunk.x, chunk.y]
			_transparent_chunk_nodes[chunk] = trans_node
		trans_mesh = trans_node.mesh as ArrayMesh
		if trans_mesh == null:
			trans_mesh = ArrayMesh.new()
			trans_node.mesh = trans_mesh
		else:
			trans_mesh.clear_surfaces()
		for t_surf: MeshSurface in trans_surfaces:
			_add_surface_to_array_mesh(trans_mesh, t_surf)
	else:
		_remove_transparent_chunk_node(chunk)

	if mesh.get_surface_count() == 0 and (trans_mesh == null or trans_mesh.get_surface_count() == 0):
		_remove_chunk_node(chunk)
		return

	node.visible = mesh.get_surface_count() > 0

	if build_occluders and _chunk_lod.get(chunk, 0) == 0:
		_commit_occluder(chunk, occluder_surface)
	else:
		_remove_occluder(chunk)

	if _chunk_lod.get(chunk, 0) == 0 and build_collision and _within_collider_radius(chunk):
		var col_source: ArrayMesh = collision_mesh
		if col_source == null:
			if trans_mesh == null or trans_mesh.get_surface_count() == 0:
				col_source = mesh
			elif mesh.get_surface_count() == 0:
				col_source = trans_mesh
			else:
				# Merge opaque + transparent surfaces for full trimesh collision.
				col_source = ArrayMesh.new()
				for s in mesh.get_surface_count():
					col_source.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, mesh.surface_get_arrays(s))
				for s in trans_mesh.get_surface_count():
					col_source.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, trans_mesh.surface_get_arrays(s))
		if immediate_collision:
			_pending_colliders.erase(chunk)
			_commit_collision(chunk, col_source)
		else:
			var existing_body: StaticBody3D = _collision_nodes.get(chunk)
			if existing_body != null and is_instance_valid(existing_body):
				var existing_shape := existing_body.get_node_or_null("Shape") as CollisionShape3D
				if existing_shape != null:
					existing_shape.disabled = true
			_pending_colliders[chunk] = col_source
	else:
		_remove_collision(chunk)


func _apply_voxel_sky_colors_to_materials() -> void:
	if _chunk_array_material != null:
		_chunk_array_material.set_shader_parameter("u_sky_top_color", _voxel_sky_top)
		_chunk_array_material.set_shader_parameter("u_sky_horizon_color", _voxel_sky_horizon)
		_chunk_array_material.set_shader_parameter("u_ground_color", _voxel_ground_color)
		_chunk_array_material.set_shader_parameter("u_sky_falloff", _voxel_sky_falloff)
		_chunk_array_material.set_shader_parameter("u_block_falloff", _voxel_block_falloff)
		_chunk_array_material.set_shader_parameter("u_sky_ambient_strength", _voxel_sky_ambient_strength)
		_chunk_array_material.set_shader_parameter("u_min_cave_ambient", _voxel_min_cave_ambient)
	for smat_v: Variant in _item_lit_material_cache.values():
		if smat_v is ShaderMaterial:
			var smat := smat_v as ShaderMaterial
			smat.set_shader_parameter("u_sky_top_color", _voxel_sky_top)
			smat.set_shader_parameter("u_sky_horizon_color", _voxel_sky_horizon)
			smat.set_shader_parameter("u_ground_color", _voxel_ground_color)
			smat.set_shader_parameter("u_sky_falloff", _voxel_sky_falloff)
			smat.set_shader_parameter("u_block_falloff", _voxel_block_falloff)
			smat.set_shader_parameter("u_sky_ambient_strength", _voxel_sky_ambient_strength)
			smat.set_shader_parameter("u_min_cave_ambient", _voxel_min_cave_ambient)


func set_lighting_tuning_uniforms(
	sky_falloff: float,
	block_falloff: float,
	sky_ambient: float,
	min_cave: float
) -> void:
	_voxel_sky_falloff = clampf(sky_falloff, 0.25, 3.0)
	_voxel_block_falloff = clampf(block_falloff, 0.25, 3.0)
	_voxel_sky_ambient_strength = clampf(sky_ambient, 0.0, 1.5)
	_voxel_min_cave_ambient = clampf(min_cave, 0.0, 0.25)
	_apply_voxel_sky_colors_to_materials()


func set_voxel_lighting_uniforms(enabled: bool, sky_energy: float) -> void:
	_voxel_sky_energy = clampf(sky_energy, 0.05, 1.0)
	var en_f: float = 1.0 if enabled else 0.0
	if _chunk_array_material != null:
		_chunk_array_material.set_shader_parameter("u_voxel_light_enabled", en_f)
		_chunk_array_material.set_shader_parameter("u_sky_light_energy", _voxel_sky_energy)
	for smat_v: Variant in _item_lit_material_cache.values():
		if smat_v is ShaderMaterial:
			var smat := smat_v as ShaderMaterial
			smat.set_shader_parameter("u_voxel_light_enabled", en_f)
			smat.set_shader_parameter("u_sky_light_energy", _voxel_sky_energy)
	_apply_voxel_sky_colors_to_materials()


func _add_surface_to_array_mesh(mesh: ArrayMesh, surface: MeshSurface) -> void:
	var arrays: Array = []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = surface.vertices
	arrays[Mesh.ARRAY_NORMAL] = surface.normals
	arrays[Mesh.ARRAY_TEX_UV] = surface.uvs
	if not surface.uv2s.is_empty():
		arrays[Mesh.ARRAY_TEX_UV2] = surface.uv2s
	arrays[Mesh.ARRAY_INDEX] = surface.indices
	if (
		surface.normals.size() == surface.vertices.size()
		and not surface.normals.is_empty()
		and _material_needs_tangents(surface.material)
	):
		arrays[Mesh.ARRAY_TANGENT] = _build_tangents_for_normals(surface.normals)
	if not surface.colors.is_empty():
		arrays[Mesh.ARRAY_COLOR] = surface.colors
	var flags: int = 0
	if surface.custom0.size() == surface.vertices.size() * 4 and not surface.custom0.is_empty():
		arrays[Mesh.ARRAY_CUSTOM0] = surface.custom0
		flags |= Mesh.ARRAY_CUSTOM_RGBA8_UNORM << Mesh.ARRAY_FORMAT_CUSTOM0_SHIFT
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays, [], {}, flags)
	mesh.surface_set_material(mesh.get_surface_count() - 1, surface.material)


func _remove_transparent_chunk_node(chunk: Vector2i) -> void:
	var tnode: MeshInstance3D = _transparent_chunk_nodes.get(chunk)
	if tnode != null and is_instance_valid(tnode):
		_release_chunk_mesh_node(tnode)
	_transparent_chunk_nodes.erase(chunk)


## Meshes an arbitrary bounded VoxelSectionStore (such as a SubLevel) using
## ChunkMesher's exact item catalog, greedy/AO/CTM/CBM/colorbase/Texture2DArray
## pipeline. Vertices are emitted in chunk-grid space [0, cell_size] so UVs and
## native meshing are bit-for-bit identical to real chunks, then shifted by
## `vertex_offset` (e.g. `-block_size * 0.5` for centered SubLevel cells).
func build_store_mesh(
	store: VoxelSectionStore,
	vertex_offset: Vector3 = Vector3.ZERO,
	use_baked_ao: bool = true,
	local_light_engine: RefCounted = null
) -> ArrayMesh:
	if store == null or _grid == null or _grid.mesh_library == null or store.cell_count() == 0:
		return null

	if _item_info.is_empty():
		_build_item_info()

	var all_cells: Array[Vector3i] = store.get_all_cells()
	if all_cells.is_empty():
		return null

	var min_c: Vector3i = all_cells[0]
	var max_c: Vector3i = all_cells[0]
	for cell: Vector3i in all_cells:
		min_c = min_c.min(cell)
		max_c = max_c.max(cell)

	var dims: Vector3i = max_c - min_c + Vector3i.ONE
	var snap_origin: Vector3i = min_c - Vector3i.ONE
	var snap_dims: Vector3i = dims + Vector3i(2, 2, 2)
	var total: int = snap_dims.x * snap_dims.y * snap_dims.z
	if total <= 0 or total > 262144:
		return null

	var job := ChunkBuildJob.new()
	job.chunk = Vector2i.ZERO
	job.generation = 0
	job.suppress_ao = not use_baked_ao
	job.baked_ao = baked_ao_enabled and use_baked_ao
	job.debug_colors = debug_colors
	job.build_collision = false
	job.build_occluders = false
	job.cell_size = _grid.cell_size
	job.center_offset = _grid.map_to_local(Vector3i.ZERO) - _cell_min_corner(Vector3i.ZERO)
	job.item_info = _item_info
	job.item_opaque_cube_flags = _item_opaque_cube_flags
	job.item_cube_flags = _item_cube_flags
	job.item_opaque_flags = _item_opaque_flags
	job.item_array_layers = _item_array_layers
	job.item_array_albedos = _item_array_albedos
	job.item_array_roughness = _item_array_roughness
	job.array_material = _chunk_array_material if use_texture_array_batching else null
	job.use_vlight_materials = voxel_lighting_enabled and not job.debug_colors
	job.smooth_lighting = smooth_lighting_enabled
	job.voxel_sky_energy = _voxel_sky_energy
	if job.use_vlight_materials and local_light_engine != null:
		var any_non_uniform := false
		var light_snap: Dictionary = {}
		var cx0: int = floori(float(min_c.x) / 16.0)
		var cx1: int = floori(float(max_c.x) / 16.0)
		var cz0: int = floori(float(min_c.z) / 16.0)
		var cz1: int = floori(float(max_c.z) / 16.0)
		for cz in range(cz0, cz1 + 1):
			for cx in range(cx0, cx1 + 1):
				var ck := Vector2i(cx, cz)
				if not bool(local_light_engine.call("is_neighborhood_uniform_sky", ck)):
					any_non_uniform = true
				var part_snap: Dictionary = local_light_engine.call("export_chunk_snapshot", ck)
				for k_s: Variant in part_snap:
					light_snap[k_s] = part_snap[k_s]
		if any_non_uniform:
			job.voxel_lighting = true
			job.light_chunks = light_snap
	job.native_mesher = _lod_native_mesher if use_native_lod0_mesher else null
	job.palette_colors = PackedColorArray(ColorPaletteDBScript.colors())
	job.needs_unpack = false
	job.origin = min_c
	job.dims = dims
	job.cells = all_cells
	job.snap_origin = snap_origin
	job.snap_dims = snap_dims
	job.snap_slice = snap_dims.x * snap_dims.z
	job.snap_items.resize(total)
	job.snap_items.fill(-1)
	job.snap_opaque.resize(total)
	job.snap_opaque.fill(0)
	job.snap_orientations.resize(total)
	job.snap_orientations.fill(0)
	job.snap_colors.resize(total)
	job.snap_colors.fill(0)

	if job.debug_colors:
		job.debug_material = _get_debug_material()

	var opaque_flags: PackedByteArray = job.item_opaque_cube_flags
	var opaque_count: int = opaque_flags.size()
	var snap_ox: int = snap_origin.x
	var snap_oy: int = snap_origin.y
	var snap_oz: int = snap_origin.z
	var snap_dx: int = snap_dims.x
	var snap_slice: int = job.snap_slice
	var distinct_packed: Dictionary = {}

	for cell: Vector3i in all_cells:
		var packed: int = store.get_value(cell)
		if packed < 0:
			continue
		var item: int = VoxelSectionStoreScript.unpack_item(packed)
		var orient: int = VoxelSectionStoreScript.unpack_orientation(packed)
		var color_code: int = VoxelSectionStoreScript.unpack_color_code(packed)
		if color_code > 0:
			job.has_colored_cells = true
		var sidx: int = (
			(cell.x - snap_ox)
			+ (cell.z - snap_oz) * snap_dx
			+ (cell.y - snap_oy) * snap_slice
		)
		job.snap_items[sidx] = item
		if item >= 0 and item < opaque_count and opaque_flags[item] != 0:
			job.snap_opaque[sidx] = 1
		job.snap_orientations[sidx] = orient
		job.snap_colors[sidx] = color_code
		distinct_packed[(item << 8) | (orient & 0xFF)] = true

	for key_val: Variant in distinct_packed:
		var item_check: int = int(key_val) >> 8
		if item_check >= 0 and not _item_info.has(item_check):
			_build_item_info()
			job.item_info = _item_info
			job.item_opaque_cube_flags = _item_opaque_cube_flags
			job.item_cube_flags = _item_cube_flags
			job.item_opaque_flags = _item_opaque_flags
			job.item_array_layers = _item_array_layers
			job.item_array_albedos = _item_array_albedos
			job.item_array_roughness = _item_array_roughness
			break

	for key_val: Variant in distinct_packed:
		var k: int = int(key_val)
		_cache_job_item(job, k >> 8, k & 0xFF, true)

	_execute_job(job)

	var mesh := ArrayMesh.new()
	var apply_offset: bool = not vertex_offset.is_zero_approx()
	for key: Variant in job.surfaces:
		var surface: MeshSurface = job.surfaces[key]
		if surface.vertices.is_empty():
			continue

		var verts: PackedVector3Array = surface.vertices
		if apply_offset:
			var shifted := PackedVector3Array()
			shifted.resize(verts.size())
			for vi in verts.size():
				shifted[vi] = verts[vi] + vertex_offset
			verts = shifted

		var arrays: Array = []
		arrays.resize(Mesh.ARRAY_MAX)
		arrays[Mesh.ARRAY_VERTEX] = verts
		arrays[Mesh.ARRAY_NORMAL] = surface.normals
		arrays[Mesh.ARRAY_TEX_UV] = surface.uvs
		if not surface.uv2s.is_empty():
			arrays[Mesh.ARRAY_TEX_UV2] = surface.uv2s
		arrays[Mesh.ARRAY_INDEX] = surface.indices
		if (
			surface.normals.size() == verts.size()
			and not surface.normals.is_empty()
			and _material_needs_tangents(surface.material)
		):
			arrays[Mesh.ARRAY_TANGENT] = _build_tangents_for_normals(surface.normals)
		if not surface.colors.is_empty():
			arrays[Mesh.ARRAY_COLOR] = surface.colors
		var flags: int = 0
		if surface.custom0.size() == verts.size() * 4 and not surface.custom0.is_empty():
			arrays[Mesh.ARRAY_CUSTOM0] = surface.custom0
			flags |= Mesh.ARRAY_CUSTOM_RGBA8_UNORM << Mesh.ARRAY_FORMAT_CUSTOM0_SHIFT

		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays, [], {}, flags)
		mesh.surface_set_material(mesh.get_surface_count() - 1, surface.material)

	return mesh if mesh.get_surface_count() > 0 else null


## Meshes a single 16x16x16 section (`section_key = Vector3i(cx, sy, cz)`) of a
## VoxelSectionStore while sampling a 1-cell halo from neighboring sections so
## face culling, CTM borders, CBM connections, and baked AO are seamless across
## section boundaries. Always uses a fixed 18x18x18 snapshot (5,832 cells),
## removing any building-size cap and enabling fast incremental section edits.
## Returns true while ChunkMesher is actively draining initial nearby LOD0
## chunk builds or deferred trimesh colliders so SubLevel/nav pumps can yield.
func is_initial_load_busy() -> bool:
	if not _running:
		return false
	if not _in_flight_jobs.is_empty() or not _pending_colliders.is_empty():
		return true
	if _dirty.is_empty():
		return false
	return _nearest_dirty_chunk(true) != NO_CHUNK


func build_store_section_mesh(
	store: VoxelSectionStore,
	section_key: Vector3i,
	vertex_offset: Vector3 = Vector3.ZERO,
	use_baked_ao: bool = true,
	local_light_engine: RefCounted = null
) -> ArrayMesh:
	var job: ChunkBuildJob = prepare_store_section_job(
		store,
		section_key,
		use_baked_ao,
		local_light_engine
	)
	if job == null:
		return null
	execute_store_section_job(job)
	return commit_store_section_job(job, vertex_offset)


## Main-thread snapshot step for a 16x16x16 SubLevel section (18x18x18 halo).
## Returned job is self-contained and safe to run on WorkerThreadPool via
## `execute_store_section_job()`.
func prepare_store_section_job(
	store: VoxelSectionStore,
	section_key: Vector3i,
	use_baked_ao: bool = true,
	local_light_engine: RefCounted = null
) -> ChunkBuildJob:
	if store == null or _grid == null or _grid.mesh_library == null:
		return null

	var col := Vector2i(section_key.x, section_key.z)
	if not store.has_column(col):
		return null

	var raw_cells: Array = []
	var raw_values: Array = []
	store.get_section_cells_and_values(col, section_key.y, raw_cells, raw_values)
	if raw_cells.is_empty():
		return null

	if _item_info.is_empty():
		_build_item_info()

	var all_cells: Array[Vector3i] = []
	all_cells.assign(raw_cells)

	var min_c := Vector3i(section_key.x * 16, section_key.y * 16, section_key.z * 16)
	var dims := Vector3i(16, 16, 16)
	var snap_origin: Vector3i = min_c - Vector3i.ONE
	var snap_dims := Vector3i(18, 18, 18)
	var total: int = 18 * 18 * 18

	var job := ChunkBuildJob.new()
	job.chunk = col
	job.generation = 0
	job.suppress_ao = not use_baked_ao
	job.baked_ao = baked_ao_enabled and use_baked_ao
	job.debug_colors = debug_colors
	job.build_collision = false
	job.build_occluders = false
	job.cell_size = _grid.cell_size
	job.center_offset = _grid.map_to_local(Vector3i.ZERO) - _cell_min_corner(Vector3i.ZERO)
	job.item_info = _item_info
	job.item_opaque_cube_flags = _item_opaque_cube_flags
	job.item_cube_flags = _item_cube_flags
	job.item_opaque_flags = _item_opaque_flags
	job.item_array_layers = _item_array_layers
	job.item_array_albedos = _item_array_albedos
	job.item_array_roughness = _item_array_roughness
	job.array_material = _chunk_array_material if use_texture_array_batching else null
	job.use_vlight_materials = voxel_lighting_enabled and not job.debug_colors
	job.smooth_lighting = smooth_lighting_enabled
	job.voxel_sky_energy = _voxel_sky_energy
	if job.use_vlight_materials and local_light_engine != null:
		if not bool(local_light_engine.call("is_neighborhood_uniform_sky", col)):
			job.voxel_lighting = true
			job.light_chunks = local_light_engine.call("export_chunk_snapshot", col)
	job.native_mesher = _lod_native_mesher if use_native_lod0_mesher else null
	job.palette_colors = PackedColorArray(ColorPaletteDBScript.colors())
	job.needs_unpack = false
	job.origin = min_c
	job.dims = dims
	job.cells = all_cells
	job.snap_origin = snap_origin
	job.snap_dims = snap_dims
	job.snap_slice = 18 * 18
	job.snap_items.resize(total)
	job.snap_items.fill(-1)
	job.snap_opaque.resize(total)
	job.snap_opaque.fill(0)
	job.snap_orientations.resize(total)
	job.snap_orientations.fill(0)
	job.snap_colors.resize(total)
	job.snap_colors.fill(0)

	if job.debug_colors:
		job.debug_material = _get_debug_material()

	var opaque_flags: PackedByteArray = job.item_opaque_cube_flags
	var opaque_count: int = opaque_flags.size()
	var snap_ox: int = snap_origin.x
	var snap_oy: int = snap_origin.y
	var snap_oz: int = snap_origin.z
	var snap_dx: int = 18
	var snap_slice: int = 324
	var distinct_packed: Dictionary = {}

	for i in raw_cells.size():
		var packed: int = int(raw_values[i])
		if packed < 0:
			continue
		var cell: Vector3i = raw_cells[i]
		var item: int = VoxelSectionStoreScript.unpack_item(packed)
		var orient: int = VoxelSectionStoreScript.unpack_orientation(packed)
		var color_code: int = VoxelSectionStoreScript.unpack_color_code(packed)
		if color_code > 0:
			job.has_colored_cells = true
		var sidx: int = (
			(cell.x - snap_ox)
			+ (cell.z - snap_oz) * snap_dx
			+ (cell.y - snap_oy) * snap_slice
		)
		job.snap_items[sidx] = item
		if item >= 0 and item < opaque_count and opaque_flags[item] != 0:
			job.snap_opaque[sidx] = 1
		job.snap_orientations[sidx] = orient
		job.snap_colors[sidx] = color_code
		distinct_packed[(item << 8) | (orient & 0xFF)] = true

	# Populate 1-cell border halo from existing neighboring sections only.
	for dx in range(-1, 2):
		var ncx: int = section_key.x + dx
		var x_start: int = min_c.x - 1 if dx == -1 else (min_c.x + 16 if dx == 1 else min_c.x)
		var x_end: int = x_start + (1 if dx != 0 else 16)
		for dz in range(-1, 2):
			var ncz: int = section_key.z + dz
			var ncol := Vector2i(ncx, ncz)
			if not store.has_column(ncol):
				continue
			var z_start: int = min_c.z - 1 if dz == -1 else (min_c.z + 16 if dz == 1 else min_c.z)
			var z_end: int = z_start + (1 if dz != 0 else 16)
			for dy in range(-1, 2):
				if dx == 0 and dy == 0 and dz == 0:
					continue
				var y_start: int = min_c.y - 1 if dy == -1 else (min_c.y + 16 if dy == 1 else min_c.y)
				var y_end: int = y_start + (1 if dy != 0 else 16)
				for wy in range(y_start, y_end):
					var y_off: int = (wy - snap_oy) * snap_slice
					for wz in range(z_start, z_end):
						var z_off: int = (wz - snap_oz) * snap_dx + y_off
						for wx in range(x_start, x_end):
							var packed: int = store.get_value(Vector3i(wx, wy, wz))
							if packed < 0:
								continue
							var item: int = VoxelSectionStoreScript.unpack_item(packed)
							var orient: int = VoxelSectionStoreScript.unpack_orientation(packed)
							var color_code: int = VoxelSectionStoreScript.unpack_color_code(packed)
							var sidx: int = (wx - snap_ox) + z_off
							job.snap_items[sidx] = item
							if item >= 0 and item < opaque_count and opaque_flags[item] != 0:
								job.snap_opaque[sidx] = 1
							job.snap_orientations[sidx] = orient
							job.snap_colors[sidx] = color_code

	for key_val: Variant in distinct_packed:
		var item_check: int = int(key_val) >> 8
		if item_check >= 0 and not _item_info.has(item_check):
			_build_item_info()
			job.item_info = _item_info
			job.item_opaque_cube_flags = _item_opaque_cube_flags
			job.item_cube_flags = _item_cube_flags
			job.item_opaque_flags = _item_opaque_flags
			job.item_array_layers = _item_array_layers
			job.item_array_albedos = _item_array_albedos
			job.item_array_roughness = _item_array_roughness
			break

	for key_val: Variant in distinct_packed:
		var k: int = int(key_val)
		_cache_job_item(job, k >> 8, k & 0xFF, true)

	return job


## Worker-thread-safe CPU meshing step for a job from `prepare_store_section_job()`.
static func execute_store_section_job(job: ChunkBuildJob) -> void:
	if job == null:
		return
	_execute_job(job)


## Main-thread ArrayMesh commit step for a completed store section job.
func commit_store_section_job(
	job: ChunkBuildJob,
	vertex_offset: Vector3 = Vector3.ZERO
) -> ArrayMesh:
	if job == null:
		return null
	var mesh := ArrayMesh.new()
	var apply_offset: bool = not vertex_offset.is_zero_approx()
	for key: Variant in job.surfaces:
		var surface: MeshSurface = job.surfaces[key]
		if surface.vertices.is_empty():
			continue

		var verts: PackedVector3Array = surface.vertices
		if apply_offset:
			var shifted := PackedVector3Array()
			shifted.resize(verts.size())
			for vi in verts.size():
				shifted[vi] = verts[vi] + vertex_offset
			verts = shifted

		var arrays: Array = []
		arrays.resize(Mesh.ARRAY_MAX)
		arrays[Mesh.ARRAY_VERTEX] = verts
		arrays[Mesh.ARRAY_NORMAL] = surface.normals
		arrays[Mesh.ARRAY_TEX_UV] = surface.uvs
		if not surface.uv2s.is_empty():
			arrays[Mesh.ARRAY_TEX_UV2] = surface.uv2s
		arrays[Mesh.ARRAY_INDEX] = surface.indices
		if (
			surface.normals.size() == verts.size()
			and not surface.normals.is_empty()
			and _material_needs_tangents(surface.material)
		):
			arrays[Mesh.ARRAY_TANGENT] = _build_tangents_for_normals(surface.normals)
		if not surface.colors.is_empty():
			arrays[Mesh.ARRAY_COLOR] = surface.colors
		var flags: int = 0
		if surface.custom0.size() == verts.size() * 4 and not surface.custom0.is_empty():
			arrays[Mesh.ARRAY_CUSTOM0] = surface.custom0
			flags |= Mesh.ARRAY_CUSTOM_RGBA8_UNORM << Mesh.ARRAY_FORMAT_CUSTOM0_SHIFT

		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays, [], {}, flags)
		mesh.surface_set_material(mesh.get_surface_count() - 1, surface.material)

	return mesh if mesh.get_surface_count() > 0 else null


## Returns geometry-based collision classification for an item in cell-centered
## local coordinates (centered at Vector3.ZERO), matching ChunkMesher's catalog.
func get_item_collision_aabb(item: int, orientation: int = 0) -> Dictionary:
	if _grid == null or _grid.mesh_library == null or item < 0:
		return {"is_full_cube": false, "bounds": AABB()}
	if _item_info.is_empty():
		_build_item_info()
	if not _item_info.has(item):
		_build_item_info()

	var info: Dictionary = _item_info.get(item, {})
	if bool(info.get("cube", false)):
		return {
			"is_full_cube": true,
			"bounds": AABB(-_grid.cell_size * 0.5, _grid.cell_size),
		}

	var lib: MeshLibrary = _grid.mesh_library
	var item_mesh: Mesh = lib.get_item_mesh(item)
	if item_mesh == null:
		return {
			"is_full_cube": false,
			"bounds": AABB(-_grid.cell_size * 0.5, _grid.cell_size),
		}

	var mesh_xform: Transform3D = info.get("mesh_transform", lib.get_item_mesh_transform(item))
	var raw_bounds: AABB = mesh_xform * item_mesh.get_aabb()
	var basis: Basis = _grid.get_orientation_basis(orientation)
	var oriented_bounds: AABB = Transform3D(basis, Vector3.ZERO) * raw_bounds
	return {
		"is_full_cube": false,
		"bounds": oriented_bounds,
	}


# ---------------------------------------------------------------------------
# Voxy-style 3D cubic super-chunk LODs (LOD1 2x2x2 .. LOD4 16x16x16)
# ---------------------------------------------------------------------------

static func _lod_region_span(lod: int) -> int:
	match lod:
		1:
			return 2
		2:
			return 4
		3:
			return 8
		4:
			return 16
		_:
			return 4


static func _lod_region_step(lod: int) -> int:
	match lod:
		1:
			return 2
		2:
			return 4
		3:
			return 8
		4:
			return 16
		_:
			return 4


func set_lod_terrain_generator(generator: Resource) -> void:
	if _lod_terrain_generator == generator:
		return
	_lod_terrain_generator = generator
	_refresh_lod_ocean_params()
	for region_key: Vector3i in _lod_region_nodes.keys():
		if region_key.x >= 3:
			_remove_lod_region_node(region_key)
	for region_key: Vector3i in _dirty_lod_regions.keys():
		if region_key.x >= 3:
			_dirty_lod_regions.erase(region_key)
	_lod_region_masks.clear()
	_chunk_mip1.clear()
	_chunk_mip2.clear()
	if _running and _lod_enabled:
		_sync_horizon_ring()
		queue_all()
	else:
		_sync_horizon_ring()


func _refresh_lod_ocean_params() -> void:
	_lod_ocean_sea_level = -1000000
	_lod_water_item = -1
	if _lod_terrain_generator == null:
		return
	var gen: Object = _lod_terrain_generator
	if gen.get("generator") is Object and gen.get("generator") != null:
		gen = gen.get("generator") as Object
	var ocean_prop: Variant = gen.get("ocean_enabled")
	if ocean_prop == null or not bool(ocean_prop):
		return
	var sl_prop: Variant = gen.get("sea_level")
	_lod_ocean_sea_level = int(sl_prop) if sl_prop != null else 0
	var wi_prop: Variant = gen.get("_water_lod_item")
	if wi_prop != null and int(wi_prop) >= 0:
		_lod_water_item = int(wi_prop)
	elif _grid != null and _grid.mesh_library != null:
		var lib: MeshLibrary = _grid.mesh_library
		var id: int = lib.find_item_by_name("Water_Surface")
		if id < 0:
			id = lib.find_item_by_name("Auto_concrete_flat_tealblue")
		_lod_water_item = id


func _compute_direct_lod_mask(region_key: Vector3i) -> PackedByteArray:
	if not _lod_enabled or _lod_terrain_generator == null:
		return PackedByteArray()
	var lod: int = region_key.x
	if lod < 3:
		return PackedByteArray()
	var span: int = _lod_region_span(lod)
	var step: int = _lod_region_step(lod)
	var coarse_per_chunk: int = maxi(1, int(NavGridMap.CHUNK_SIZE / float(step)))
	var interior_xz: int = span * coarse_per_chunk
	var mask := PackedByteArray()
	mask.resize(interior_xz * interior_xz)
	mask.fill(0)
	var has_bounds: bool = _lod_terrain_generator.has_method("covers_chunk")
	var any_active: bool = false

	for dx: int in span:
		for dz: int in span:
			var chunk := Vector2i(region_key.y * span + dx, region_key.z * span + dz)
			if not _within_mesh_radius(chunk) or _desired_lod(chunk) != lod:
				continue
			if has_bounds and not _lod_terrain_generator.covers_chunk(chunk):
				continue
			any_active = true
			for ox: int in coarse_per_chunk:
				for oz: int in coarse_per_chunk:
					var mx: int = dx * coarse_per_chunk + ox
					var mz: int = dz * coarse_per_chunk + oz
					mask[mx + mz * interior_xz] = 1

	return mask if any_active else PackedByteArray()


func _enqueue_direct_lod_regions(force_all: bool) -> void:
	if (
		not _lod_enabled
		or _lod_terrain_generator == null
		or mesh_radius_chunks <= lod2_radius_chunks
	):
		return

	var has_lod3: bool = lod3_radius_chunks > lod2_radius_chunks
	var has_lod4: bool = mesh_radius_chunks > lod3_radius_chunks
	var max_r_sq: int = mesh_radius_chunks * mesh_radius_chunks

	for lod: int in [3, 4]:
		if lod == 3 and not has_lod3:
			continue
		if lod == 4 and not has_lod4:
			continue
		var span: int = _lod_region_span(lod)
		var inner_r: int = lod2_radius_chunks if lod == 3 else lod3_radius_chunks
		var inner_r_sq: int = inner_r * inner_r
		var rx_min: int = floori(float(_view_center.x - mesh_radius_chunks) / float(span))
		var rx_max: int = floori(float(_view_center.x + mesh_radius_chunks) / float(span))
		var rz_min: int = floori(float(_view_center.y - mesh_radius_chunks) / float(span))
		var rz_max: int = floori(float(_view_center.y + mesh_radius_chunks) / float(span))

		for rx in range(rx_min, rx_max + 1):
			var min_cx: int = rx * span
			var max_cx: int = min_cx + span - 1
			var near_dx: int = clampi(_view_center.x, min_cx, max_cx) - _view_center.x
			var far_dx: int = maxi(absi(min_cx - _view_center.x), absi(max_cx - _view_center.x))

			for rz in range(rz_min, rz_max + 1):
				var min_cz: int = rz * span
				var max_cz: int = min_cz + span - 1
				var near_dz: int = clampi(_view_center.y, min_cz, max_cz) - _view_center.y
				if near_dx * near_dx + near_dz * near_dz > max_r_sq:
					continue
				var far_dz: int = maxi(absi(min_cz - _view_center.y), absi(max_cz - _view_center.y))
				if far_dx * far_dx + far_dz * far_dz <= inner_r_sq:
					continue

				var region_key := Vector3i(lod, rx, rz)
				var built_or_queued: bool = (
					_lod_region_nodes.has(region_key)
					or _dirty_lod_regions.has(region_key)
					or _in_flight_lod_jobs.has(region_key)
				)
				var fully_inside_band: bool = (
					near_dx * near_dx + near_dz * near_dz > inner_r_sq
					and far_dx * far_dx + far_dz * far_dz <= max_r_sq
				)
				if not force_all and built_or_queued and fully_inside_band:
					continue

				var mask: PackedByteArray = _compute_direct_lod_mask(region_key)
				if mask.is_empty():
					if _lod_region_nodes.has(region_key):
						_remove_lod_region_node(region_key)
					continue

				if force_all:
					_mark_lod_region_dirty(region_key)
					continue

				if not built_or_queued or _lod_region_masks.get(region_key) != mask:
					_mark_lod_region_dirty(region_key)


static func _chunk_to_lod_region(chunk: Vector2i, lod: int) -> Vector3i:
	var span: int = _lod_region_span(lod)
	return Vector3i(
		lod,
		floori(float(chunk.x) / float(span)),
		floori(float(chunk.y) / float(span))
	)


func _mark_lod_region_dirty(region_key: Vector3i) -> void:
	var gen: int = int(_lod_region_generation.get(region_key, 0)) + 1
	_lod_region_generation[region_key] = gen
	_dirty_lod_regions[region_key] = true
	if (
		region_key.x <= 2
		and threaded_meshing
		and _lod_region_nodes.has(region_key)
		and DisplayServer.get_name() != "headless"
	):
		var now: int = Time.get_ticks_msec()
		_lod_dirty_release_msec[region_key] = now + LOD_RELOAD_QUIET_MSEC
		if not _lod_dirty_deadline_msec.has(region_key):
			_lod_dirty_deadline_msec[region_key] = now + LOD_RELOAD_MAX_HOLD_MSEC
	else:
		_lod_dirty_release_msec.erase(region_key)
		_lod_dirty_deadline_msec.erase(region_key)


func _mark_chunk_lod_regions_dirty(chunk: Vector2i) -> void:
	for lod: int in [1, 2]:
		var span: int = _lod_region_span(lod)
		var region: Vector3i = _chunk_to_lod_region(chunk, lod)
		_mark_lod_region_dirty(region)

		var lx: int = chunk.x - region.y * span
		var lz: int = chunk.y - region.z * span
		if lx == 0:
			_mark_lod_region_dirty(Vector3i(lod, region.y - 1, region.z))
		if lx == span - 1:
			_mark_lod_region_dirty(Vector3i(lod, region.y + 1, region.z))
		if lz == 0:
			_mark_lod_region_dirty(Vector3i(lod, region.y, region.z - 1))
		if lz == span - 1:
			_mark_lod_region_dirty(Vector3i(lod, region.y, region.z + 1))


func _drop_lod0_node(chunk: Vector2i) -> void:
	_lod0_pending_retire.erase(chunk)
	_bump_chunk_generation(chunk)
	_remove_collision(chunk)
	_remove_occluder(chunk)

	var node: MeshInstance3D = _chunk_nodes.get(chunk)
	if node != null and is_instance_valid(node):
		_release_chunk_mesh_node(node)
	_chunk_nodes.erase(chunk)


func _is_lod0_ready(chunk: Vector2i) -> bool:
	return (
		_chunk_nodes.has(chunk)
		and int(_chunk_lod.get(chunk, -1)) == 0
		and not _lod0_pending_retire.has(chunk)
	)


func _chunk_needs_lod_coverage(chunk: Vector2i, lod: int) -> bool:
	if not _within_mesh_radius(chunk) or not _has_chunk_for_lod(chunk):
		return false
	var desired: int = _desired_lod(chunk)
	if desired == lod:
		return true
	# Atomic coverage handoff: keep coarser LOD covering this chunk until the
	# finer mesh is actually committed and rendering.
	if lod == 1 and desired == 0:
		return not _is_lod0_ready(chunk)
	if lod == 2 and desired == 1:
		return not _lod_region_nodes.has(_chunk_to_lod_region(chunk, 1))
	if lod == 2 and desired == 0:
		return (
			not _is_lod0_ready(chunk)
			and not _lod_region_nodes.has(_chunk_to_lod_region(chunk, 1))
		)
	return false


func _retire_pending_lod0_for_region(region_key: Vector3i) -> void:
	if _lod0_pending_retire.is_empty():
		return
	var to_drop: Array[Vector2i] = []
	for chunk: Vector2i in _lod0_pending_retire.keys():
		if _lod0_pending_retire[chunk] == region_key:
			if _desired_lod(chunk) != 0:
				to_drop.append(chunk)
			else:
				_lod0_pending_retire.erase(chunk)
	for chunk: Vector2i in to_drop:
		_drop_lod0_node(chunk)


func _has_chunk_for_lod(chunk: Vector2i) -> bool:
	return _grid.get_chunk_cell_count(chunk) > 0 or _cached_lod_chunks.has(chunk)


func has_chunk_mesh(chunk: Vector2i) -> bool:
	return _chunk_nodes.has(chunk)


func _assign_chunk_to_lod_region(chunk: Vector2i, lod: int) -> void:
	var prev_lod: int = int(_chunk_lod.get(chunk, -1))

	if not _has_chunk_for_lod(chunk):
		_drop_lod0_node(chunk)
		_chunk_lod.erase(chunk)
		_chunk_mip1.erase(chunk)
		_chunk_mip2.erase(chunk)
		if prev_lod > 0:
			_mark_lod_region_dirty(_chunk_to_lod_region(chunk, prev_lod))
		return

	var target_region: Vector3i = _chunk_to_lod_region(chunk, lod)
	if _chunk_nodes.has(chunk):
		# Keep the LOD0 mesh visible while the target LOD region builds so
		# retreating never exposes a sky gap; drop collision/occluder now.
		_bump_chunk_generation(chunk)
		_remove_collision(chunk)
		_remove_occluder(chunk)
		_lod0_pending_retire[chunk] = target_region
	else:
		_drop_lod0_node(chunk)

	_chunk_lod[chunk] = lod
	_mark_lod_region_dirty(target_region)
	if prev_lod > 0 and prev_lod != lod:
		_mark_lod_region_dirty(_chunk_to_lod_region(chunk, prev_lod))


func _ensure_chunk_mip(chunk: Vector2i, lod: int) -> Dictionary:
	if lod == 1:
		var cached1: Variant = _chunk_mip1.get(chunk)
		if cached1 is Dictionary:
			return cached1 as Dictionary
		if _grid.get_chunk_cell_count(chunk) > 0:
			var cells: Array = []
			var values: Array = []
			_grid.get_chunk_cells_and_values(chunk, cells, values)
			var items: Array = []
			items.resize(cells.size())
			var color_codes := PackedByteArray()
			color_codes.resize(cells.size())
			for idx in cells.size():
				var packed: int = int(values[idx])
				items[idx] = VoxelSectionStoreScript.unpack_item(packed)
				color_codes[idx] = VoxelSectionStoreScript.unpack_color_code(packed)
			var mip1: Dictionary = VoxelLodBuilderScript.downsample_chunk_lod1(
				cells,
				items,
				_item_lod_opaque,
				color_codes,
				_lod_ocean_sea_level,
				_lod_water_item
			)
			_chunk_mip1[chunk] = mip1
			return mip1
		if _lod_cache != null and _cached_lod_chunks.has(chunk):
			var loaded: Dictionary = _lod_cache.load_chunk_mips(chunk)
			var disk1: Dictionary = loaded.get("mip1", {})
			var disk2: Dictionary = loaded.get("mip2", {})
			_chunk_mip1[chunk] = disk1
			_chunk_mip2[chunk] = disk2
			return disk1
		return {}

	var cached2: Variant = _chunk_mip2.get(chunk)
	if cached2 is Dictionary:
		return cached2 as Dictionary
	var base1: Dictionary = _ensure_chunk_mip(chunk, 1)
	if _chunk_mip2.has(chunk):
		return _chunk_mip2[chunk] as Dictionary
	if base1.is_empty():
		return {}
	var mip2: Dictionary = VoxelLodBuilderScript.downsample_lod1_to_lod2(
		base1, _item_lod_opaque
	)
	_chunk_mip2[chunk] = mip2
	return mip2


func _process_lod_regions(lod_start: int) -> void:
	if not _in_flight_lod_jobs.is_empty():
		var completed: Array[Vector3i] = []
		for region_key: Vector3i in _in_flight_lod_jobs.keys():
			var entry: Dictionary = _in_flight_lod_jobs[region_key]
			var task_id: int = int(entry.get("task_id", -1))
			if task_id >= 0 and WorkerThreadPool.is_task_completed(task_id):
				completed.append(region_key)

		for region_key: Vector3i in completed:
			var entry: Dictionary = _in_flight_lod_jobs[region_key]
			var task_id: int = int(entry.get("task_id", -1))
			var job := entry.get("job") as VoxelLodBuilderScript.LodRegionJob
			if task_id >= 0:
				WorkerThreadPool.wait_for_task_completion(task_id)
			_in_flight_lod_jobs.erase(region_key)

			if _lod_enabled and job != null:
				var current_gen: int = int(_lod_region_generation.get(region_key, 0))
				if (
					job.generation == current_gen
					or (not _lod_region_nodes.has(region_key) and not job.out_vertices.is_empty())
				):
					_commit_lod_region_job(job)

			if Time.get_ticks_usec() - lod_start >= lod_build_budget_usec:
				return

	if not _lod_enabled or _dirty_lod_regions.is_empty():
		return

	var lod_built: int = 0
	while not _dirty_lod_regions.is_empty() and lod_built < max_lod_builds_per_frame:
		if (
			threaded_meshing
			and max_worker_jobs > 0
			and _in_flight_lod_jobs.size() >= max_worker_jobs
		):
			break

		var region_key: Vector3i = _nearest_dirty_lod_region()
		if region_key == Vector3i(2147483647, 0, 0):
			break

		_dirty_lod_regions.erase(region_key)
		_lod_dirty_release_msec.erase(region_key)
		_lod_dirty_deadline_msec.erase(region_key)
		var gen: int = int(_lod_region_generation.get(region_key, 0))
		var job: VoxelLodBuilderScript.LodRegionJob = _prepare_lod_region_job(region_key, gen)
		if job == null:
			_remove_lod_region_node(region_key)
		elif not threaded_meshing or max_worker_jobs <= 0:
			VoxelLodBuilderScript.execute_region_job(job)
			_commit_lod_region_job(job)
			lod_built += 1
		else:
			var task_id: int = WorkerThreadPool.add_task(
				VoxelLodBuilderScript.execute_region_job.bind(job),
				false,
				"LodRegion_L%d_%d_%d" % [region_key.x, region_key.y, region_key.z]
			)
			_in_flight_lod_jobs[region_key] = {
				"task_id": task_id,
				"job": job,
			}
			lod_built += 1

		if Time.get_ticks_usec() - lod_start >= lod_build_budget_usec:
			break


func _nearest_dirty_lod_region() -> Vector3i:
	var sentinel := Vector3i(2147483647, 0, 0)
	var best := sentinel
	var best_dist: int = 2147483647
	var now: int = Time.get_ticks_msec() if not _lod_dirty_release_msec.is_empty() else 0

	for region_key: Vector3i in _dirty_lod_regions:
		if _in_flight_lod_jobs.has(region_key):
			continue
		if _lod_dirty_release_msec.has(region_key):
			var rel: int = int(_lod_dirty_release_msec[region_key])
			var dl: int = int(_lod_dirty_deadline_msec.get(region_key, rel))
			if now < rel and now < dl:
				continue
		var span: int = _lod_region_span(region_key.x)
		var cx: int = region_key.y * span + (span >> 1)
		var cz: int = region_key.z * span + (span >> 1)
		var dx: int = cx - _view_center.x
		var dz: int = cz - _view_center.y
		var dist: int = dx * dx + dz * dz
		if best == sentinel or dist < best_dist:
			best_dist = dist
			best = region_key

	return best


func _prepare_lod_region_job(
	region_key: Vector3i,
	gen: int
) -> VoxelLodBuilderScript.LodRegionJob:
	if not _lod_enabled:
		return null

	var lod: int = region_key.x
	var step: int = _lod_region_step(lod)
	var span: int = _lod_region_span(lod)
	if lod >= 3:
		if _lod_terrain_generator == null:
			_lod_region_masks.erase(region_key)
			return null
		var mask: PackedByteArray = _compute_direct_lod_mask(region_key)
		if mask.is_empty():
			_lod_region_masks.erase(region_key)
			return null
		_lod_region_masks[region_key] = mask
		if _lod_terrain_generator.has_method("prepare_for_threads"):
			_lod_terrain_generator.prepare_for_threads()
		var direct_job := VoxelLodBuilderScript.LodRegionJob.new()
		direct_job.region_key = region_key
		direct_job.lod = lod
		direct_job.step = step
		direct_job.span_chunks = span
		direct_job.generation = gen
		direct_job.cell_size = _grid.cell_size
		direct_job.direct_generator = _lod_terrain_generator
		direct_job.region_origin_chunk = Vector2i(region_key.y * span, region_key.z * span)
		direct_job.active_mask = mask
		direct_job.item_colors = _item_lod_colors
		direct_job.item_opaque = _item_lod_opaque
		direct_job.item_colors_array = _item_lod_colors_array
		direct_job.item_opaque_array = _item_lod_opaque_array
		direct_job.palette_colors = PackedColorArray(ColorPaletteDBScript.colors())
		direct_job.native_mesher = _lod_native_mesher
		return direct_job

	var lod_chunks: Array[Vector2i] = []
	for dx: int in span:
		for dz: int in span:
			var chunk := Vector2i(region_key.y * span + dx, region_key.z * span + dz)
			if not _chunk_needs_lod_coverage(chunk, lod):
				continue
			if _desired_lod(chunk) == lod:
				_chunk_lod[chunk] = lod
			lod_chunks.append(chunk)

	if lod_chunks.is_empty():
		return null

	var needed_chunks: Dictionary = {}
	for c: Vector2i in lod_chunks:
		needed_chunks[c] = true

	var base_cx: int = region_key.y * span
	var base_cz: int = region_key.z * span
	for off: int in span:
		needed_chunks[Vector2i(base_cx - 1, base_cz + off)] = true
		needed_chunks[Vector2i(base_cx + span, base_cz + off)] = true
		needed_chunks[Vector2i(base_cx + off, base_cz - 1)] = true
		needed_chunks[Vector2i(base_cx + off, base_cz + span)] = true

	var job := VoxelLodBuilderScript.LodRegionJob.new()
	job.region_key = region_key
	job.lod = lod
	job.step = step
	job.span_chunks = span
	job.generation = gen
	job.cell_size = _grid.cell_size
	job.lod_chunks = lod_chunks
	job.lod_cache = _lod_cache
	job.item_colors = _item_lod_colors
	job.item_opaque = _item_lod_opaque
	job.item_colors_array = _item_lod_colors_array
	job.item_opaque_array = _item_lod_opaque_array
	job.palette_colors = PackedColorArray(ColorPaletteDBScript.colors())
	job.native_mesher = _lod_native_mesher
	job.ocean_sea_level = _lod_ocean_sea_level
	job.water_lod_item = _lod_water_item

	for c: Vector2i in needed_chunks:
		if lod == 1 and _chunk_mip1.has(c):
			job.precomputed_mips[c] = _chunk_mip1[c]
		elif lod == 2 and _chunk_mip2.has(c):
			job.precomputed_mips[c] = _chunk_mip2[c]
		elif _grid.get_chunk_cell_count(c) > 0:
			job.raw_chunk_sections[c] = _grid.clone_chunk_sections(c)
		elif _cached_lod_chunks.has(c):
			job.cached_lod_chunks[c] = true

	return job


func _cached_neighbor_mip(
	chunk: Vector2i,
	lod: int,
	cache: Dictionary
) -> Dictionary:
	if cache.has(chunk):
		return cache[chunk] as Dictionary
	if not _has_chunk_for_lod(chunk):
		cache[chunk] = {}
		return {}
	var mip: Dictionary = _ensure_chunk_mip(chunk, lod)
	cache[chunk] = mip
	return mip


func _get_lod_material(lod: int) -> Material:
	var key: int = clampi(lod, 1, 4)
	var existing: Variant = _lod_materials.get(key)
	if existing is Material:
		return existing as Material
	var mat: Material = VoxelLodBuilderScript.create_lod_material()
	_lod_materials[key] = mat
	if key == 1:
		_lod_material = mat
	_apply_lod_material_uniforms(key, mat)
	return mat


func _apply_lod_material_uniforms(lod: int, mat: Material) -> void:
	if not (mat is ShaderMaterial):
		return
	var smat := mat as ShaderMaterial
	# Distance-based dither discard is disabled: atomic coverage handoff keeps
	# coarse LODs opaque until finer chunks commit, and per-LOD depth_bias
	# prevents z-fighting during the brief overlap window.
	var bias: float = (
		0.06 if lod == 1
		else (0.14 if lod == 2 else (0.24 if lod == 3 else 0.35))
	)
	smat.set_shader_parameter("fade_start", 0.0)
	smat.set_shader_parameter("fade_end", 0.0)
	smat.set_shader_parameter("depth_bias", bias)
	smat.set_shader_parameter("sun_direction", _lod_atmo_sun_dir)
	smat.set_shader_parameter("sky_fog_color", _lod_atmo_sky_col)
	smat.set_shader_parameter("sun_fog_color", _lod_atmo_sun_col)
	smat.set_shader_parameter("fog_start", _lod_atmo_fog_start)
	smat.set_shader_parameter("fog_end", _lod_atmo_fog_end)
	smat.set_shader_parameter("fog_strength", _lod_atmo_fog_strength)


func _update_lod_fade_uniforms() -> void:
	for key: int in _lod_materials:
		var mat: Variant = _lod_materials[key]
		if mat is Material:
			_apply_lod_material_uniforms(key, mat as Material)


func sync_lod_atmosphere(
	sun_dir: Vector3,
	sky_col: Color,
	sun_col: Color,
	fog_start_m: float,
	fog_end_m: float,
	fog_strength_val: float,
	sky_top_col: Color = Color(-1.0, -1.0, -1.0, 1.0),
	voxel_horizon_col: Color = Color(-1.0, -1.0, -1.0, 1.0),
	voxel_ground_col: Color = Color(-1.0, -1.0, -1.0, 1.0)
) -> void:
	_lod_atmo_sun_dir = sun_dir.normalized() if sun_dir.length_squared() > 0.0001 else Vector3(0.45, 0.78, 0.42)
	_lod_atmo_sky_col = sky_col
	_lod_atmo_sun_col = sun_col
	_lod_atmo_fog_start = fog_start_m
	_lod_atmo_fog_end = maxf(fog_start_m + 1.0, fog_end_m)
	_lod_atmo_fog_strength = clampf(fog_strength_val, 0.0, 1.0)
	_voxel_sky_horizon = voxel_horizon_col if voxel_horizon_col.r >= 0.0 else sky_col
	_voxel_sky_top = sky_top_col if sky_top_col.r >= 0.0 else _voxel_sky_horizon.darkened(0.25)
	_voxel_ground_color = voxel_ground_col if voxel_ground_col.r >= 0.0 else _voxel_sky_horizon.darkened(0.55)
	_apply_voxel_sky_colors_to_materials()
	_update_lod_fade_uniforms()
	if _horizon_ring != null:
		var drop_radius_m: float = maxf(
			96.0,
			float(maxi(lod2_radius_chunks, lod1_radius_chunks)) * 16.0 * _grid.cell_size.x
		)
		_horizon_ring.set_near_drop(5.0, drop_radius_m)
		_horizon_ring.set_atmosphere(
			_lod_atmo_sun_dir,
			_lod_atmo_sky_col,
			_lod_atmo_sun_col,
			_lod_atmo_fog_start,
			_lod_atmo_fog_end,
			_lod_atmo_fog_strength
		)


func _commit_lod_region_job(job: VoxelLodBuilderScript.LodRegionJob) -> void:
	for c: Vector2i in job.out_computed_mips1:
		if not _chunk_mip1.has(c):
			_chunk_mip1[c] = job.out_computed_mips1[c]
	for c: Vector2i in job.out_computed_mips2:
		if not _chunk_mip2.has(c):
			_chunk_mip2[c] = job.out_computed_mips2[c]

	if job.out_vertices.is_empty():
		_remove_lod_region_node(job.region_key)
		return

	var lod_mat: Material = _get_lod_material(job.lod)
	_apply_lod_material_uniforms(job.lod, lod_mat)

	var node: MeshInstance3D = _lod_region_nodes.get(job.region_key)
	if node == null or not is_instance_valid(node):
		node = _acquire_lod_region_node(job.region_key)
		_lod_region_nodes[job.region_key] = node

	var cast: bool = (
		lod1_cast_shadows if job.lod == 1
		else (lod2_cast_shadows if job.lod == 2 else false)
	)
	node.cast_shadow = (
		GeometryInstance3D.SHADOW_CASTING_SETTING_ON
		if cast
		else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	)

	var mesh := node.mesh as ArrayMesh
	if mesh == null:
		mesh = ArrayMesh.new()
		node.mesh = mesh
	else:
		mesh.clear_surfaces()

	var arrays: Array = []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = job.out_vertices
	arrays[Mesh.ARRAY_NORMAL] = job.out_normals
	arrays[Mesh.ARRAY_COLOR] = job.out_colors
	arrays[Mesh.ARRAY_INDEX] = job.out_indices
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	mesh.surface_set_material(0, lod_mat)

	_retire_pending_lod0_for_region(job.region_key)

	# When an LOD1 region commits, let its parent LOD2 region carve out newly
	# covered chunks now that LOD1 is rendering in front of it.
	if job.lod == 1 and _lod_enabled:
		var sample_chunk := Vector2i(job.region_key.y * 2, job.region_key.z * 2)
		var parent_r2: Vector3i = _chunk_to_lod_region(sample_chunk, 2)
		if (
			_lod_region_nodes.has(parent_r2)
			or _dirty_lod_regions.has(parent_r2)
			or _in_flight_lod_jobs.has(parent_r2)
		):
			_mark_lod_region_dirty(parent_r2)


func _remove_lod_region_node(region_key: Vector3i) -> void:
	_retire_pending_lod0_for_region(region_key)
	var gen: int = int(_lod_region_generation.get(region_key, 0)) + 1
	_lod_region_generation[region_key] = gen
	_dirty_lod_regions.erase(region_key)
	_lod_dirty_release_msec.erase(region_key)
	_lod_dirty_deadline_msec.erase(region_key)
	_lod_region_masks.erase(region_key)

	var node: MeshInstance3D = _lod_region_nodes.get(region_key)
	if node != null and is_instance_valid(node):
		_release_lod_region_node(node)
	_lod_region_nodes.erase(region_key)


func _prune_lod_regions() -> void:
	var max_r_sq: int = mesh_radius_chunks * mesh_radius_chunks
	for region_key: Vector3i in _lod_region_nodes.keys():
		var lod: int = region_key.x
		var span: int = _lod_region_span(lod)
		if lod >= 3:
			if not _lod_enabled or _lod_terrain_generator == null:
				_remove_lod_region_node(region_key)
				continue
			var min_cx: int = region_key.y * span
			var max_cx: int = min_cx + span - 1
			var min_cz: int = region_key.z * span
			var max_cz: int = min_cz + span - 1
			var near_dx: int = clampi(_view_center.x, min_cx, max_cx) - _view_center.x
			var near_dz: int = clampi(_view_center.y, min_cz, max_cz) - _view_center.y
			var far_dx: int = maxi(absi(min_cx - _view_center.x), absi(max_cx - _view_center.x))
			var far_dz: int = maxi(absi(min_cz - _view_center.y), absi(max_cz - _view_center.y))
			var inner_r: int = lod2_radius_chunks if lod == 3 else lod3_radius_chunks
			var inner_r_sq: int = inner_r * inner_r
			if near_dx * near_dx + near_dz * near_dz > max_r_sq or far_dx * far_dx + far_dz * far_dz <= inner_r_sq:
				_remove_lod_region_node(region_key)
				continue
			if near_dx * near_dx + near_dz * near_dz > inner_r_sq and far_dx * far_dx + far_dz * far_dz <= max_r_sq:
				continue
			if _compute_direct_lod_mask(region_key).is_empty():
				_remove_lod_region_node(region_key)
			continue
		var keep: bool = false
		for dx: int in span:
			for dz: int in span:
				var c := Vector2i(region_key.y * span + dx, region_key.z * span + dz)
				if _chunk_needs_lod_coverage(c, lod):
					keep = true
					break
			if keep:
				break
		if not keep:
			_remove_lod_region_node(region_key)


func _process_pending_colliders() -> void:
	if not build_collision or _pending_colliders.is_empty():
		return

	var col_start: int = Time.get_ticks_usec()
	while not _pending_colliders.is_empty():
		var best := NO_CHUNK
		var best_dist: int = 2147483647
		for c: Vector2i in _pending_colliders.keys():
			var dx: int = c.x - _view_center.x
			var dz: int = c.y - _view_center.y
			var dist_sq: int = dx * dx + dz * dz
			if dist_sq < best_dist:
				best_dist = dist_sq
				best = c

		if best == NO_CHUNK:
			break

		var col_mesh := _pending_colliders[best] as ArrayMesh
		_pending_colliders.erase(best)

		if (
			col_mesh == null
			or not _chunk_nodes.has(best)
			or _chunk_lod.get(best, -1) != 0
			or not _within_collider_radius(best)
		):
			continue

		_commit_collision(best, col_mesh)

		if collider_budget_usec > 0 and Time.get_ticks_usec() - col_start >= collider_budget_usec:
			break


## Mirrors the visual mesh as a static trimesh. The body lives under `_root`, so
## it inherits the grid transform and the mesh's grid-local vertex space.
func _commit_collision(chunk: Vector2i, mesh: ArrayMesh) -> void:
	if not build_collision:
		return
	if mesh == null or mesh.get_surface_count() == 0:
		_remove_collision(chunk)
		return

	var body: StaticBody3D = _collision_nodes.get(chunk)

	if body == null or not is_instance_valid(body):
		body = _acquire_collision_body(chunk)
		_collision_nodes[chunk] = body

	var shape_start: int = Time.get_ticks_usec()
	var shape: ConcavePolygonShape3D = mesh.create_trimesh_shape()
	collision_build_usec += Time.get_ticks_usec() - shape_start
	collision_builds += 1

	if shape == null:
		_remove_collision(chunk)
		return

	var collision_shape: CollisionShape3D = body.get_node("Shape")
	collision_shape.shape = shape
	collision_shape.disabled = false


func _remove_collision(chunk: Vector2i) -> void:
	_pending_colliders.erase(chunk)
	var body: StaticBody3D = _collision_nodes.get(chunk)

	if body != null and is_instance_valid(body):
		_release_collision_body(body)

	_collision_nodes.erase(chunk)


func get_collision_body_count() -> int:
	return _collision_nodes.size()


func get_chunk_root() -> Node3D:
	return _root


## True once this chunk has a committed trimesh collision body. Used by save
## loading to keep the player frozen until the ground under them exists.
func has_chunk_collision(chunk: Vector2i) -> bool:
	var body: StaticBody3D = _collision_nodes.get(chunk)
	if body == null or not is_instance_valid(body):
		return false
	var cs := body.get_node_or_null("Shape") as CollisionShape3D
	return cs != null and not cs.disabled and cs.shape != null


## Enables distance LOD. Ordinary maps leave this off; `/lod on` enables it.
func set_lod_enabled(enabled: bool) -> void:
	if _lod_enabled == enabled:
		return

	_lod_enabled = enabled
	if not enabled:
		if _horizon_ring != null:
			_horizon_ring.cleanup()
			_horizon_ring = null
		for region_key: Vector3i in _in_flight_lod_jobs.keys():
			var entry: Dictionary = _in_flight_lod_jobs[region_key]
			var task_id: int = int(entry.get("task_id", -1))
			if task_id >= 0:
				WorkerThreadPool.wait_for_task_completion(task_id)
		_in_flight_lod_jobs.clear()
		for region_key: Vector3i in _lod_region_nodes.keys():
			_remove_lod_region_node(region_key)
		for node: MeshInstance3D in _lod_region_pool:
			if node != null and is_instance_valid(node):
				node.queue_free()
		_lod_region_pool.clear()
		_dirty_lod_regions.clear()
		_lod_dirty_release_msec.clear()
		_lod_dirty_deadline_msec.clear()
		_lod_region_generation.clear()
		_lod_region_masks.clear()
		_chunk_mip1.clear()
		_chunk_mip2.clear()
		_lod0_pending_retire.clear()
	else:
		_update_lod_fade_uniforms()
		_sync_horizon_ring()

	queue_all()


func _sync_horizon_ring() -> void:
	if (
		not _running
		or not _lod_enabled
		or not horizon_ring_enabled
		or _lod_terrain_generator == null
		or _root == null
		or not is_instance_valid(_root)
	):
		if _horizon_ring != null:
			_horizon_ring.cleanup()
			_horizon_ring = null
		return

	# Render the 1-draw-call horizon disc continuously from 0m to horizon_radius_meters
	# behind all real chunks and LODs (via depth compression in voxel_space_horizon.gdshader)
	# so any seam or unloaded chunk reveals matching terrain instead of sky.
	var inner_m: float = 16.0 * _grid.cell_size.x
	var water_col: Color = (
		_item_lod_colors.get(_lod_water_item, Color(0.18, 0.42, 0.68, 1.0))
		if _lod_water_item >= 0
		else Color(0.18, 0.42, 0.68, 1.0)
	)
	if _horizon_ring == null:
		_horizon_ring = VoxelHorizonRingScript.new()
		_horizon_ring.setup(
			_root,
			_lod_terrain_generator,
			_lod_native_mesher,
			_item_lod_colors,
			_grid.cell_size,
			_lod_ocean_sea_level,
			water_col,
			inner_m,
			horizon_radius_meters
		)
	else:
		_horizon_ring.update_radii(inner_m, horizon_radius_meters)

	var drop_radius_m: float = maxf(
		96.0,
		float(maxi(lod2_radius_chunks, lod1_radius_chunks)) * 16.0 * _grid.cell_size.x
	)
	_horizon_ring.set_near_drop(5.0, drop_radius_m)
	_horizon_ring.set_atmosphere(
		_lod_atmo_sun_dir,
		_lod_atmo_sky_col,
		_lod_atmo_sun_col,
		_lod_atmo_fog_start,
		_lod_atmo_fog_end,
		_lod_atmo_fog_strength
	)
	_horizon_ring.update_center(_view_center, threaded_meshing)


func is_lod_enabled() -> bool:
	return _lod_enabled


func set_lod_shadow_casting(lod1_shadows: bool, lod2_shadows: bool) -> void:
	lod1_cast_shadows = lod1_shadows
	lod2_cast_shadows = lod2_shadows
	for region_key: Vector3i in _lod_region_nodes:
		var node: MeshInstance3D = _lod_region_nodes[region_key]
		if node == null or not is_instance_valid(node):
			continue
		var cast: bool = (
			lod1_shadows if region_key.x == 1
			else (lod2_shadows if region_key.x == 2 else false)
		)
		node.cast_shadow = (
			GeometryInstance3D.SHADOW_CASTING_SETTING_ON
			if cast
			else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		)


func set_lod_cache(cache: VoxelLodCacheScript) -> void:
	_lod_cache = cache
	_cached_lod_chunks = cache.list_chunks() if cache != null else {}
	if _running and _lod_enabled:
		_sync_horizon_ring()
		queue_all()
	else:
		_sync_horizon_ring()


func get_item_lod_opaque() -> Dictionary:
	if _item_lod_opaque.is_empty() and _grid != null and _grid.mesh_library != null:
		_build_item_info()
	return _item_lod_opaque


func notify_lod_cache_chunk(chunk: Vector2i, present: bool = true) -> void:
	if present:
		_cached_lod_chunks[chunk] = true
	else:
		_cached_lod_chunks.erase(chunk)
	_chunk_mip1.erase(chunk)
	_chunk_mip2.erase(chunk)
	if _running and _lod_enabled and _within_mesh_radius(chunk) and _desired_lod(chunk) > 0:
		_mark_lod_band_dirty(chunk)


func save_chunk_lod_to_cache(chunk: Vector2i) -> bool:
	if _lod_cache == null or _grid == null:
		return false
	if _grid.get_chunk_cell_count(chunk) <= 0:
		_lod_cache.delete_chunk(chunk)
		_cached_lod_chunks.erase(chunk)
		return false
	if _item_lod_opaque.is_empty() and _grid.mesh_library != null:
		_build_item_info()
	_chunk_mip1.erase(chunk)
	_chunk_mip2.erase(chunk)
	var mip1: Dictionary = _ensure_chunk_mip(chunk, 1)
	var mip2: Dictionary = _ensure_chunk_mip(chunk, 2)
	var ok: bool = _lod_cache.save_chunk_mips(chunk, mip1, mip2)
	if ok:
		_cached_lod_chunks[chunk] = true
	else:
		_cached_lod_chunks.erase(chunk)
	return ok


func get_collision_stats() -> Dictionary:
	return {
		"bodies": _collision_nodes.size(),
		"pending": _pending_colliders.size(),
		"builds": collision_builds,
		"build_usec": collision_build_usec,
	}


## Frees every chunk mesh, LOD region mesh, and collision body without stopping the mesher.
func clear_chunks() -> void:
	_wait_for_all_jobs()
	if _horizon_ring != null:
		_horizon_ring.cleanup()
		_horizon_ring = null
	_pending_colliders.clear()

	for chunk: Vector2i in _chunk_nodes.keys():
		_remove_chunk_node(chunk)

	for region_key: Vector3i in _lod_region_nodes.keys():
		_remove_lod_region_node(region_key)

	_chunk_lod.clear()
	_dirty.clear()
	_dirty_lod_regions.clear()
	_chunk_generation.clear()
	_lod_region_generation.clear()
	_lod_region_masks.clear()
	_chunk_mip1.clear()
	_chunk_mip2.clear()
	_clear_pools()


func get_lod_stats() -> Dictionary:
	var lod0: int = 0
	var lod1: int = 0
	var lod2: int = 0
	var lod3: int = 0
	var lod4: int = 0

	for chunk: Vector2i in _chunk_lod.keys():
		var lod: int = int(_chunk_lod[chunk])
		match lod:
			0:
				if _chunk_nodes.has(chunk):
					lod0 += 1
			1:
				if _lod_region_nodes.has(_chunk_to_lod_region(chunk, 1)):
					lod1 += 1
			2:
				if _lod_region_nodes.has(_chunk_to_lod_region(chunk, 2)):
					lod2 += 1

	for region_key: Vector3i in _lod_region_nodes.keys():
		var r_lod: int = region_key.x
		if r_lod < 3:
			continue
		var span: int = _lod_region_span(r_lod)
		var step: int = _lod_region_step(r_lod)
		var coarse_per_chunk: int = maxi(1, int(NavGridMap.CHUNK_SIZE / float(step)))
		var interior_xz: int = span * coarse_per_chunk
		var mask_var: Variant = _lod_region_masks.get(region_key)
		var active_chunks: int = span * span
		if mask_var is PackedByteArray and (mask_var as PackedByteArray).size() == interior_xz * interior_xz:
			var mask_bytes: PackedByteArray = mask_var
			active_chunks = 0
			for dx: int in span:
				for dz: int in span:
					if mask_bytes[(dx * coarse_per_chunk) + (dz * coarse_per_chunk) * interior_xz] != 0:
						active_chunks += 1
		if r_lod == 3:
			lod3 += active_chunks
		elif r_lod == 4:
			lod4 += active_chunks

	return {
		"lod0": lod0,
		"lod1": lod1,
		"lod2": lod2,
		"lod3": lod3,
		"lod4": lod4,
		"meshed": lod0 + lod1 + lod2 + lod3 + lod4,
		"lod_regions": _lod_region_nodes.size(),
		"mesh_nodes": _chunk_nodes.size() + _lod_region_nodes.size(),
		"lod_cached_chunks": _cached_lod_chunks.size(),
		"collision": _collision_nodes.size(),
	}


func _remove_chunk_node(chunk: Vector2i) -> void:
	_lod0_pending_retire.erase(chunk)
	var prev_lod: int = int(_chunk_lod.get(chunk, -1))
	_bump_chunk_generation(chunk)
	_remove_collision(chunk)
	_remove_occluder(chunk)
	_chunk_lod.erase(chunk)
	_chunk_mip1.erase(chunk)
	_chunk_mip2.erase(chunk)

	if prev_lod > 0 and _lod_enabled:
		_mark_lod_region_dirty(_chunk_to_lod_region(chunk, prev_lod))

	var node: MeshInstance3D = _chunk_nodes.get(chunk)

	if node != null and is_instance_valid(node):
		_release_chunk_mesh_node(node)

	_chunk_nodes.erase(chunk)
	_remove_transparent_chunk_node(chunk)


func _acquire_chunk_mesh_node(chunk: Vector2i) -> MeshInstance3D:
	var target_name := "Chunk_%d_%d" % [chunk.x, chunk.y]
	while not _chunk_mesh_pool.is_empty():
		var pooled: MeshInstance3D = _chunk_mesh_pool.pop_back()
		if pooled != null and is_instance_valid(pooled):
			pooled.name = target_name
			pooled.visible = true
			if pooled.mesh is ArrayMesh:
				(pooled.mesh as ArrayMesh).clear_surfaces()
			else:
				pooled.mesh = ArrayMesh.new()
			return pooled
	var node := MeshInstance3D.new()
	node.name = target_name
	node.mesh = ArrayMesh.new()
	_root.add_child(node)
	return node


func _release_chunk_mesh_node(node: MeshInstance3D) -> void:
	if node == null or not is_instance_valid(node):
		return
	if _chunk_mesh_pool.size() < MAX_POOL_SIZE and _root != null and is_instance_valid(_root):
		node.visible = false
		if node.mesh is ArrayMesh:
			(node.mesh as ArrayMesh).clear_surfaces()
		_chunk_mesh_pool.append(node)
	else:
		node.queue_free()


func _acquire_collision_body(chunk: Vector2i) -> StaticBody3D:
	var target_name := "ChunkBody_%d_%d" % [chunk.x, chunk.y]
	while not _collision_body_pool.is_empty():
		var pooled: StaticBody3D = _collision_body_pool.pop_back()
		if pooled != null and is_instance_valid(pooled):
			pooled.name = target_name
			pooled.collision_layer = _grid.collision_layer
			pooled.collision_mask = _grid.collision_mask
			pooled.set_meta("nav_grid", _grid)
			var cs := pooled.get_node_or_null("Shape") as CollisionShape3D
			if cs != null:
				cs.disabled = true
				cs.shape = null
			return pooled
	var body := StaticBody3D.new()
	body.name = target_name
	body.collision_layer = _grid.collision_layer
	body.collision_mask = _grid.collision_mask
	body.set_meta("nav_grid", _grid)
	var shape_node := CollisionShape3D.new()
	shape_node.name = "Shape"
	shape_node.disabled = true
	body.add_child(shape_node)
	_root.add_child(body)
	return body


func _release_collision_body(body: StaticBody3D) -> void:
	if body == null or not is_instance_valid(body):
		return
	var cs := body.get_node_or_null("Shape") as CollisionShape3D
	if cs != null:
		cs.disabled = true
		cs.shape = null
	if _collision_body_pool.size() < MAX_POOL_SIZE and _root != null and is_instance_valid(_root):
		_collision_body_pool.append(body)
	else:
		body.queue_free()


func _acquire_lod_region_node(region_key: Vector3i) -> MeshInstance3D:
	var target_name := "LodRegion_L%d_%d_%d" % [region_key.x, region_key.y, region_key.z]
	while not _lod_region_pool.is_empty():
		var pooled: MeshInstance3D = _lod_region_pool.pop_back()
		if pooled != null and is_instance_valid(pooled):
			pooled.name = target_name
			pooled.visible = true
			if pooled.mesh is ArrayMesh:
				(pooled.mesh as ArrayMesh).clear_surfaces()
			else:
				pooled.mesh = ArrayMesh.new()
			return pooled
	var node := MeshInstance3D.new()
	node.name = target_name
	node.mesh = ArrayMesh.new()
	_root.add_child(node)
	return node


func _release_lod_region_node(node: MeshInstance3D) -> void:
	if node == null or not is_instance_valid(node):
		return
	if _lod_region_pool.size() < MAX_POOL_SIZE and _root != null and is_instance_valid(_root):
		node.visible = false
		if node.mesh is ArrayMesh:
			(node.mesh as ArrayMesh).clear_surfaces()
		_lod_region_pool.append(node)
	else:
		node.queue_free()


func _clear_pools() -> void:
	for node: MeshInstance3D in _chunk_mesh_pool:
		if node != null and is_instance_valid(node):
			node.queue_free()
	_chunk_mesh_pool.clear()
	for body: StaticBody3D in _collision_body_pool:
		if body != null and is_instance_valid(body):
			body.queue_free()
	_collision_body_pool.clear()
	for occ: OccluderInstance3D in _occluder_pool:
		if occ != null and is_instance_valid(occ):
			occ.queue_free()
	_occluder_pool.clear()
	for node: MeshInstance3D in _lod_region_pool:
		if node != null and is_instance_valid(node):
			node.queue_free()
	_lod_region_pool.clear()


func _commit_occluder(chunk: Vector2i, occluder_surface: MeshSurface) -> void:
	if (
		occluder_surface == null
		or occluder_surface.vertices.size() < OCCLUDER_MIN_QUADS * 4
		or occluder_surface.indices.is_empty()
	):
		_remove_occluder(chunk)
		return

	var node: OccluderInstance3D = _occluder_nodes.get(chunk)
	if node == null or not is_instance_valid(node):
		node = _acquire_occluder_node(chunk)
		_occluder_nodes[chunk] = node

	var occ := node.occluder as ArrayOccluder3D
	if occ == null:
		occ = ArrayOccluder3D.new()
		node.occluder = occ
	occ.set_arrays(occluder_surface.vertices, occluder_surface.indices)
	node.visible = true


func _remove_occluder(chunk: Vector2i) -> void:
	var node: OccluderInstance3D = _occluder_nodes.get(chunk)
	if node != null and is_instance_valid(node):
		_release_occluder_node(node)
	_occluder_nodes.erase(chunk)


func _acquire_occluder_node(chunk: Vector2i) -> OccluderInstance3D:
	var target_name := "ChunkOcc_%d_%d" % [chunk.x, chunk.y]
	while not _occluder_pool.is_empty():
		var pooled: OccluderInstance3D = _occluder_pool.pop_back()
		if pooled != null and is_instance_valid(pooled):
			pooled.name = target_name
			pooled.visible = true
			if not (pooled.occluder is ArrayOccluder3D):
				pooled.occluder = ArrayOccluder3D.new()
			return pooled
	var node := OccluderInstance3D.new()
	node.name = target_name
	node.occluder = ArrayOccluder3D.new()
	_root.add_child(node)
	return node


func _release_occluder_node(node: OccluderInstance3D) -> void:
	if node == null or not is_instance_valid(node):
		return
	node.visible = false
	if _occluder_pool.size() < MAX_POOL_SIZE and _root != null and is_instance_valid(_root):
		if node.occluder is ArrayOccluder3D:
			(node.occluder as ArrayOccluder3D).set_arrays(
				PackedVector3Array(),
				PackedInt32Array()
			)
		_occluder_pool.append(node)
	else:
		node.queue_free()


static func _material_needs_tangents(mat: Material) -> bool:
	if mat == null:
		return false
	if mat is BaseMaterial3D:
		var base := mat as BaseMaterial3D
		return base.normal_enabled or base.heightmap_enabled or base.anisotropy_enabled
	if mat is ShaderMaterial:
		var sh: Shader = (mat as ShaderMaterial).shader
		return sh != CHUNK_ARRAY_SHADER and sh != ITEM_LIT_SHADER and sh != ITEM_LIT_BLEND_SHADER
	return false


static func _is_array_batch_eligible(mat: Material) -> bool:
	if not (mat is BaseMaterial3D):
		return false
	var base := mat as BaseMaterial3D
	if bool(base.get_meta("no_cell_tint", false)):
		return false
	if base.transparency != BaseMaterial3D.TRANSPARENCY_DISABLED:
		return false
	if base.metallic > 0.001:
		return false
	if absf(base.metallic_specular - 0.5) > 0.001:
		return false
	if base.shading_mode == BaseMaterial3D.SHADING_MODE_UNSHADED:
		return false
	if base.normal_enabled or base.emission_enabled or base.heightmap_enabled or base.anisotropy_enabled:
		return false
	if base.billboard_mode != BaseMaterial3D.BILLBOARD_DISABLED:
		return false
	if base.uv1_scale != Vector3.ONE or base.uv1_offset != Vector3.ZERO:
		return false
	if base.albedo_texture != null:
		if (
			base.albedo_texture.get_width() != ARRAY_TEX_SIZE
			or base.albedo_texture.get_height() != ARRAY_TEX_SIZE
		):
			return false
	return true


static func _build_tangents_for_normals(normals: PackedVector3Array) -> PackedFloat32Array:
	var count: int = normals.size()
	var tangents := PackedFloat32Array()
	tangents.resize(count * 4)
	for i in count:
		var n: Vector3 = normals[i]
		var t: Vector3 = Vector3(1.0, 0.0, 0.0) if absf(n.y) > 0.9 else Vector3(-n.z, 0.0, n.x).normalized()
		var base: int = i * 4
		tangents[base + 0] = t.x
		tangents[base + 1] = t.y
		tangents[base + 2] = t.z
		tangents[base + 3] = 1.0
	return tangents
