extends SceneTree

## Timing harness for HeightmapTerrainGenerator + VoxelSectionStore + VoxelLodBuilder.
##
##   godot --headless --path . --script res://tests/voxel_lod_benchmark.gd

const HeightmapTerrainGeneratorScript = preload("res://scripts/world/HeightmapTerrainGenerator.gd")
const VoxelSectionStoreScript = preload("res://scripts/world/VoxelSectionStore.gd")
const VoxelLodBuilderScript = preload("res://scripts/world/VoxelLodBuilder.gd")


func _initialize() -> void:
	_run_benchmark()


func _run_benchmark() -> void:
	var lines: PackedStringArray = PackedStringArray()
	lines.append("=== voxel / LOD benchmark ===")

	var gen := HeightmapTerrainGeneratorScript.new()
	gen.unbounded = true
	gen.amplitude = 24.0
	gen.octaves = 4
	gen.world_depth_enabled = true
	gen.world_depth_y = -16

	var store := VoxelSectionStoreScript.new()

	# 1. Benchmark chunk generation (4x4 = 16 chunks)
	var gen_start: int = Time.get_ticks_usec()
	var chunk_count: int = 16
	for cx in range(4):
		for cz in range(4):
			gen.generate_into_store(Vector2i(cx, cz), store)
	var gen_ms: float = float(Time.get_ticks_usec() - gen_start) / 1000.0
	lines.append("generate_chunk x%d (cold): %.2f ms total (%.2f ms/chunk)" % [chunk_count, gen_ms, gen_ms / float(chunk_count)])

	var warm_start: int = Time.get_ticks_usec()
	for cx in range(4, 8):
		for cz in range(4, 8):
			gen.generate_into_store(Vector2i(cx, cz), store)
	var warm_ms: float = float(Time.get_ticks_usec() - warm_start) / 1000.0
	lines.append("generate_chunk x%d (warm): %.2f ms total (%.2f ms/chunk)" % [chunk_count, warm_ms, warm_ms / float(chunk_count)])

	# 2. Benchmark LOD1 (2x2 chunks) direct/store build via VoxelLodBuilder
	var item_colors: Dictionary = {44: Color(0.35, 0.65, 0.25), 46: Color(0.5, 0.5, 0.5)}
	var item_opaque: Dictionary = {44: true, 46: true}
	var native_mesher: RefCounted = ClassDB.instantiate(&"TerrainNative") as RefCounted if ClassDB.class_exists(&"TerrainNative") else null

	var lod1_start: int = Time.get_ticks_usec()
	var lod1_job := VoxelLodBuilderScript.LodRegionJob.new()
	lod1_job.lod = 1
	lod1_job.step = 2
	lod1_job.span_chunks = 2
	lod1_job.origin = Vector3i(0, -16, 0)
	lod1_job.dims = Vector3i(16, 32, 16)
	lod1_job.item_colors = item_colors
	lod1_job.item_opaque = item_opaque
	lod1_job.native_mesher = native_mesher
	lod1_job.direct_generator = gen
	lod1_job.region_origin_chunk = Vector2i(0, 0)
	VoxelLodBuilderScript.execute_region_job(lod1_job)
	var lod1_ms: float = float(Time.get_ticks_usec() - lod1_start) / 1000.0
	lines.append("VoxelLodBuilder LOD1 (2x2 chunks, direct): %.2f ms, %d verts" % [lod1_ms, lod1_job.out_vertices.size()])

	# 3. Benchmark LOD3 (8x8 chunks, direct)
	var lod3_start: int = Time.get_ticks_usec()
	var lod3_job := VoxelLodBuilderScript.LodRegionJob.new()
	lod3_job.lod = 3
	lod3_job.step = 8
	lod3_job.span_chunks = 8
	lod3_job.origin = Vector3i(0, -16, 0)
	lod3_job.dims = Vector3i(16, 8, 16)
	lod3_job.item_colors = item_colors
	lod3_job.item_opaque = item_opaque
	lod3_job.native_mesher = native_mesher
	lod3_job.direct_generator = gen
	lod3_job.region_origin_chunk = Vector2i(0, 0)
	VoxelLodBuilderScript.execute_region_job(lod3_job)
	var lod3_ms: float = float(Time.get_ticks_usec() - lod3_start) / 1000.0
	lines.append("VoxelLodBuilder LOD3 (8x8 chunks, direct): %.2f ms, %d verts" % [lod3_ms, lod3_job.out_vertices.size()])

	# 4. Benchmark TerrainNative C++ heightmap (4x4 = 16 chunks)
	if ClassDB.class_exists(&"TerrainNative"):
		var native_gen: Variant = ClassDB.instantiate(&"TerrainNative")
		var native_start: int = Time.get_ticks_usec()
		for cx in range(4):
			for cz in range(4):
				native_gen.generate_chunk_heights(
					Vector2i(cx, cz),
					gen.noise_seed,
					gen.base_height,
					gen.amplitude,
					gen.scale,
					gen.octaves,
					gen.persistence,
					gen.lacunarity,
					gen.ridge_amount,
					gen.warp_strength,
					gen.mountain_boost,
					gen.terrace_steps,
					gen.enforce_walkable_slope
				)
		var native_ms: float = float(Time.get_ticks_usec() - native_start) / 1000.0
		lines.append("TerrainNative.generate_chunk_heights x%d: %.2f ms total (%.2f ms/chunk)" % [chunk_count, native_ms, native_ms / float(chunk_count)])
	else:
		lines.append("TerrainNative: NOT LOADED")

	var out_text: String = "\n".join(lines)
	print(out_text)
	var f := FileAccess.open("res://benchmark_out.txt", FileAccess.WRITE)
	if f != null:
		f.store_string(out_text + "\n")
		f.close()

	quit()
