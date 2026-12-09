extends SceneTree

## Headless test harness for TectonicWorldGenerator, WorldgenPackLoader,
## BiomeRegistry, and C++ WorldgenNative.
##
## Usage:
##   godot --headless --path . --script res://tests/tectonic_worldgen_test.gd

const TectonicGen = preload("res://scripts/world/TectonicWorldGenerator.gd")
const Recipe = preload("res://scripts/world/WorldRecipe.gd")
const Store = preload("res://scripts/world/VoxelSectionStore.gd")
const Streamer = preload("res://scripts/world/ChunkStreamer.gd")
const WaterWorldScript = preload("res://scripts/world/water_world.gd")
const Registry = preload("res://scripts/world/WorldGeneratorRegistry.gd")
const BlockIds = preload("res://scripts/world/block_ids.gd")

const SEED: int = 424242

var _checks: int = 0
var _failures: int = 0


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	print("=== tectonic worldgen ===")

	_test_registry_and_params()
	_test_determinism()
	_test_3d_caves_and_overhangs()
	_test_biome_diversity()
	_test_surface_slope_and_bandlands()
	_test_modifier_toggles()
	_test_lod_sampling()
	_test_bounded_footprint()
	_test_recipe_unified_lod()
	await _test_watershed_rivers_and_waterworld()
	_test_waterfalls_and_features()
	await _test_block_break_latency()
	await _test_streamer_integration()
	_test_performance_budget()

	print("checks=%d failures=%d" % [_checks, _failures])
	print("=== %s ===" % ("PASS" if _failures == 0 else "FAIL"))
	quit(1 if _failures > 0 else 0)


func _make_gen(caves: bool = true, rivers: bool = true, ultrasmooth: bool = false) -> TectonicGen:
	var gen = TectonicGen.new()
	gen.noise_seed = SEED
	gen.footprint_origin = Vector2i(-2048, -2048)
	gen.footprint_size = Vector2i(4096, 4096)
	gen.unbounded = false
	gen.caves_enabled = caves
	gen.underground_rivers_enabled = rivers
	gen.ultrasmooth = ultrasmooth
	gen.world_depth_y = -64
	gen.max_terrain_y = 191
	gen.prepare_for_threads()
	return gen


func _test_registry_and_params() -> void:
	var created: WorldGenerator = Registry.create("tectonic_v1")
	_expect("registry: creates tectonic_v1", created != null and created.get_id() == "tectonic_v1")
	if created != null:
		var p: Dictionary = created.get_params()
		p["vertical_scale"] = 1.35
		p["caves_enabled"] = false
		created.apply_params(p)
		var p2: Dictionary = created.get_params()
		_expect(
			"params: round-trip preserves vertical_scale and caves_enabled",
			is_equal_approx(float(p2["vertical_scale"]), 1.35) and not bool(p2["caves_enabled"])
		)


func _test_determinism() -> void:
	var gen_a := _make_gen()
	var gen_b := _make_gen()
	var recipe_a := Recipe.new()
	recipe_a.generator = gen_a
	recipe_a.min_y = -64
	recipe_a.max_y = 191

	var recipe_b := Recipe.new()
	recipe_b.generator = gen_b
	recipe_b.min_y = -64
	recipe_b.max_y = 191

	var diffs: int = 0
	for cx in range(-1, 2):
		for cz in range(-1, 2):
			var da: Dictionary = recipe_a.generate_chunk_data(Vector2i(cx, cz))
			var db: Dictionary = recipe_b.generate_chunk_data(Vector2i(cx, cz))
			if da.get("sections", {}) != db.get("sections", {}):
				diffs += 1
	_expect("determinism: 3x3 chunk region byte-identical across instances", diffs == 0, "diffs=%d" % diffs)


func _test_3d_caves_and_overhangs() -> void:
	var gen := _make_gen(true, true, false)
	var context := {"min_y": -64, "max_y": 191, "water_level": 0}
	var cave_columns: int = 0

	# Scan a sample of inland chunks to verify true 3D cavities (air beneath solid).
	for cx in range(-10, 11, 2):
		for cz in range(-10, 11, 2):
			var store := Store.new()
			gen.generate_into_store(Vector2i(cx, cz), store, context)
			for lx in range(0, 16, 4):
				for lz in range(0, 16, 4):
					var wx: int = cx * 16 + lx
					var wz: int = cz * 16 + lz
					var seen_solid: bool = false
					var has_cavity: bool = false
					for y in range(120, -63, -1):
						var cell: int = store.get_value(Vector3i(wx, y, wz))
						if cell >= 0:
							seen_solid = true
						elif seen_solid:
							has_cavity = true
							break
					if has_cavity:
						cave_columns += 1
			if cave_columns >= 5:
				break
		if cave_columns >= 5:
			break

	_expect("3d caves: air pockets exist beneath solid roofs", cave_columns >= 5, "cave_cols=%d" % cave_columns)


func _test_biome_diversity() -> void:
	var gen := _make_gen()
	var seen_biomes: Dictionary = {}
	var min_h: int = 9999
	var max_h: int = -9999

	for x in range(-2048, 2049, 128):
		for z in range(-2048, 2049, 128):
			var info: Dictionary = gen.sample_column_info(x, z)
			if info.is_empty():
				continue
			var bname: String = String(info.get("biome_name", ""))
			if not bname.is_empty():
				seen_biomes[bname] = int(seen_biomes.get(bname, 0)) + 1
			var sy: int = int(info.get("surface_y", 0))
			min_h = mini(min_h, sy)
			max_h = maxi(max_h, sy)

	_expect(
		"biomes: macro grid hits >= 4 distinct biomes",
		seen_biomes.size() >= 4,
		"count=%d biomes=%s" % [seen_biomes.size(), str(seen_biomes.keys())]
	)
	_expect(
		"relief: macro grid spans basins to peaks (>= 40 blocks)",
		(max_h - min_h) >= 40,
		"min=%d max=%d" % [min_h, max_h]
	)


func _test_surface_slope_and_bandlands() -> void:
	var gen := _make_gen(false, false, false)
	var rock_id: int = BlockIds.id_for_name("dirt_rough_rock")
	var bedrock_id: int = gen.resolved_bedrock_item()

	# Find a steep column (slope_delta >= 3) and a badlands column.
	var found_steep_rock: bool = false
	var found_badlands_strata: bool = false

	for x in range(-2048, 2049, 64):
		for z in range(-2048, 2049, 64):
			var info: Dictionary = gen.sample_column_info(x, z)
			var slope: int = int(info.get("slope_delta", 0))
			var bname: String = String(info.get("biome_name", ""))
			var surf_item: int = Store.unpack_item(int(info.get("surface_packed", -1)))
			if slope >= 3 and surf_item == rock_id:
				found_steep_rock = true
			if bname == "badlands_plateau" and not found_badlands_strata:
				var cx: int = floori(float(x) / 16.0)
				var cz: int = floori(float(z) / 16.0)
				var store := Store.new()
				gen.generate_into_store(Vector2i(cx, cz), store, {"min_y": -64, "max_y": 191, "water_level": 0})
				var sy: int = int(info.get("surface_y", 0))
				var distinct_items: Dictionary = {}
				for y in range(maxi(-60, sy - 5), sy + 1):
					var c: int = store.get_value(Vector3i(x, y, z))
					if c >= 0:
						distinct_items[Store.unpack_item(c)] = true
				if distinct_items.size() >= 2:
					found_badlands_strata = true
			if found_steep_rock and found_badlands_strata:
				break
		if found_steep_rock and found_badlands_strata:
			break

	# Verify bedrock at world_depth_y (-64)
	var b_store := Store.new()
	gen.generate_into_store(Vector2i(0, 0), b_store, {"min_y": -64, "max_y": 191, "water_level": 0})
	var bottom_cell: int = b_store.get_value(Vector3i(0, -64, 0))
	var bottom_ok: bool = (bottom_cell >= 0 and Store.unpack_item(bottom_cell) == bedrock_id)

	_expect("surface rules: steep slope >= 3 resolves to cliff rock", found_steep_rock)
	_expect("surface rules: badlands produces multi-band strata", found_badlands_strata)
	_expect("bedrock: world_depth_y (-64) anchored with bedrock", bottom_ok)


func _test_modifier_toggles() -> void:
	var gen_no_caves := _make_gen(false, false, false)
	gen_no_caves.rivers_enabled = false
	gen_no_caves.features_enabled = false
	gen_no_caves.prepare_for_threads()
	var context := {"min_y": -64, "max_y": 191, "water_level": 0}
	var cavities: int = 0
	for cx in range(-2, 3):
		for cz in range(-2, 3):
			var store := Store.new()
			gen_no_caves.generate_into_store(Vector2i(cx, cz), store, context)
			for lx in range(0, 16, 4):
				for lz in range(0, 16, 4):
					var wx: int = cx * 16 + lx
					var wz: int = cz * 16 + lz
					var seen_solid: bool = false
					for y in range(140, -63, -1):
						if store.get_value(Vector3i(wx, y, wz)) >= 0:
							seen_solid = true
						elif seen_solid:
							cavities += 1
							break
	_expect(
		"modifiers: caves_enabled=false + rivers=false removes underground cavities",
		cavities == 0,
		"cavities=%d" % cavities
	)


func _test_lod_sampling() -> void:
	var gen := _make_gen()
	var mip1: Dictionary = gen.sample_lod1_mip(Vector2i(0, 0))
	_expect("lod1: sample_lod1_mip returns non-empty voxel dict", not mip1.is_empty(), "size=%d" % mip1.size())

	var region_mip: Dictionary = gen.sample_lod_region_mip(Vector2i(0, 0), 8, 8)
	_expect(
		"lod3: sample_lod_region_mip returns valid snapshot",
		region_mip.has("snap_items") and (region_mip["snap_items"] as PackedInt32Array).size() > 0
	)


func _test_streamer_integration() -> void:
	var temp_dir := "user://test_tectonic_world"
	_remove_dir(temp_dir)

	var container := Node3D.new()
	container.name = "TectonicStreamTest"
	root.add_child(container)

	var player := Node3D.new()
	player.name = "Player"
	player.position = Vector3(0, 40, 0)
	container.add_child(player)

	var grid := NavGridMap.new()
	grid.sync_settings_on_ready = false
	grid.name = "GridMap"
	grid.mesh_library = load("res://resources/blocks/.tres")
	grid.cell_size = Vector3.ONE
	grid.enable_greedy_meshing = true
	grid.enable_flow_fields = false
	grid.auto_generate_stairs = false
	grid.wall_force_enabled = false
	container.add_child(grid)

	var recipe := Recipe.new()
	recipe.generator = _make_gen()
	recipe.min_y = -64
	recipe.max_y = 191

	var streamer := Streamer.new()
	streamer.name = "ChunkStreamer"
	streamer.player_path = NodePath("../Player")
	streamer.grid_path = NodePath("../GridMap")
	streamer.chunk_store_dir = temp_dir
	streamer.generate_flat_floor = true
	streamer.world_recipe = recipe
	streamer.load_radius_chunks = 2
	streamer.unload_radius_chunks = 4
	streamer.mesh_radius_chunks = 2
	streamer.nav_radius_chunks = 0
	streamer.max_loaded_chunks = 64
	streamer.scan_interval = 100.0
	container.add_child(streamer)

	for _i in 90:
		await process_frame

	var stats: Dictionary = streamer.get_stats()
	var loaded: int = int(stats.get("loaded", 0))
	var cells: int = grid.get_used_block_cells().size()
	_expect(
		"streamer: loads Tectonic chunks into NavGridMap",
		loaded >= 9 and cells > 1000,
		"loaded=%d cells=%d" % [loaded, cells]
	)

	container.queue_free()
	await process_frame
	_remove_dir(temp_dir)


func _test_bounded_footprint() -> void:
	var gen := _make_gen()
	gen.unbounded = false
	gen.footprint_origin = Vector2i(-32, -32)
	gen.footprint_size = Vector2i(64, 64)
	_expect("bounded: 64x64 chunk count == 16", gen.get_footprint_chunk_count() == 16, "count=%d" % gen.get_footprint_chunk_count())
	_expect("bounded: covers_chunk(0,0) true", gen.covers_chunk(Vector2i(0, 0)))
	_expect("bounded: covers_chunk(2,0) false", not gen.covers_chunk(Vector2i(2, 0)))

	var out_store := Store.new()
	gen.generate_into_store(Vector2i(2, 0), out_store, {"min_y": -64, "max_y": 191, "water_level": 0})
	_expect("bounded: out-of-bounds chunk produces 0 cells", out_store.cell_count() == 0)
	_expect("bounded: out-of-bounds lod1 empty", gen.sample_lod1_mip(Vector2i(2, 0)).is_empty())


func _test_recipe_unified_lod() -> void:
	var recipe := Recipe.new()
	recipe.generator = _make_gen()
	recipe.min_y = -64
	recipe.max_y = 191
	_expect("recipe lod: supports_direct_lod true", recipe.supports_direct_lod())
	var mip1: Dictionary = recipe.sample_lod1_mip(Vector2i(0, 0))
	var mip3: Dictionary = recipe.sample_lod_region_mip(Vector2i(0, 0), 8, 8)
	_expect(
		"recipe lod: unified LOD1 & LOD3 return valid data",
		not mip1.is_empty() and mip3.has("snap_items") and not (mip3["snap_items"] as PackedInt32Array).is_empty()
	)


func _test_watershed_rivers_and_waterworld() -> void:
	var gen := TectonicGen.new()
	gen.noise_seed = SEED
	gen.footprint_origin = Vector2i(-256, -256)
	gen.footprint_size = Vector2i(512, 512)
	gen.unbounded = false
	gen.rivers_enabled = true
	gen.river_cell_step = 4
	gen.river_min_accumulation = 24.0
	gen.ocean_enabled = true
	gen.world_depth_y = -64
	gen.max_terrain_y = 191
	gen.prepare_for_threads()

	# Verify 512x512 medium-world bounded geology: >=10% ocean basins, 45..174m peaks,
	# zero sky-pillars hitting max_terrain_y, gentle median slopes, and no floating mountain spires.
	var total_cols: int = 0
	var ocean_cols: int = 0
	var plains_cols: int = 0
	var ceiling_cols: int = 0
	var peak_y: int = -999
	var best_peak_pos := Vector2i.ZERO
	var sample_ocean_pos := Vector2i(-240, -240)
	var medium_biomes: Dictionary = {}
	var land_slopes: Array[int] = []
	for x in range(-256, 257, 16):
		for z in range(-256, 257, 16):
			var info: Dictionary = gen.sample_column_info(x, z)
			if info.is_empty():
				continue
			total_cols += 1
			var bname: String = String(info.get("biome_name", ""))
			if not bname.is_empty():
				medium_biomes[bname] = int(medium_biomes.get(bname, 0)) + 1
			var sy: int = int(info.get("surface_y", 0))
			if sy <= 0:
				ocean_cols += 1
				if sy < -2:
					sample_ocean_pos = Vector2i(x, z)
			else:
				if sy <= 25:
					plains_cols += 1
				land_slopes.append(int(info.get("slope_delta", 0)))
			if sy >= 185:
				ceiling_cols += 1
			if sy > peak_y:
				peak_y = sy
				best_peak_pos = Vector2i(x, z)
	var ocean_ratio: float = float(ocean_cols) / float(maxi(1, total_cols))
	var plains_ratio: float = float(plains_cols) / float(maxi(1, land_slopes.size()))
	land_slopes.sort()
	var median_slope: int = land_slopes[land_slopes.size() >> 1] if not land_slopes.is_empty() else 0
	var p95_slope: int = land_slopes[mini(land_slopes.size() - 1, int(float(land_slopes.size()) * 0.95))] if not land_slopes.is_empty() else 0
	print("  INFO  512x512 macro: ocean_ratio=%.2f plains_ratio=%.2f biomes=%d peak_y=%d ceiling_cols=%d median_slope=%d p95_slope=%d" % [
		ocean_ratio, plains_ratio, medium_biomes.size(), peak_y, ceiling_cols, median_slope, p95_slope
	])
	_expect(
		"medium world: bounded coast yields >= 10%% ocean, >= 40%% plains, >= 4 biomes, 45..174m peaks",
		ocean_ratio >= 0.10 and plains_ratio >= 0.40 and medium_biomes.size() >= 4 and peak_y >= 45 and peak_y < 175 and ceiling_cols == 0,
		"ocean=%.2f plains=%.2f biomes=%d peak_y=%d ceiling=%d" % [ocean_ratio, plains_ratio, medium_biomes.size(), peak_y, ceiling_cols]
	)
	_expect(
		"erosion silhouette: natural land median slope <= 2",
		not land_slopes.is_empty() and median_slope <= 2,
		"median=%d p95=%d land=%d" % [median_slope, p95_slope, land_slopes.size()]
	)

	var peak_chunk := Vector2i(floori(float(best_peak_pos.x) / 16.0), floori(float(best_peak_pos.y) / 16.0))
	var peak_store := Store.new()
	gen.generate_into_store(peak_chunk, peak_store, {"min_y": -64, "max_y": 191, "water_level": 0})
	var floating_spires: int = 0
	for lx in range(0, 16, 2):
		for lz in range(0, 16, 2):
			var wx: int = peak_chunk.x * 16 + lx
			var wz: int = peak_chunk.y * 16 + lz
			var seen_air_above_50: bool = false
			for y in range(50, 192):
				var v: int = peak_store.get_value(Vector3i(wx, y, wz))
				if v < 0:
					seen_air_above_50 = true
				elif seen_air_above_50:
					floating_spires += 1
					break
	_expect(
		"caves cutoff: zero floating sky-spires above y=50 on peak chunk",
		floating_spires == 0,
		"floating_spires=%d chunk=%s" % [floating_spires, str(peak_chunk)]
	)

	var stats: Dictionary = gen.get_watershed_stats()
	var planned: bool = bool(stats.get("planned", false))
	var river_cells: int = int(stats.get("river_cells", 0))
	var ocean_outlets: int = int(stats.get("ocean_outlets", 0))
	var lake_outlets: int = int(stats.get("lake_outlets", 0))
	var elapsed_ms: float = float(stats.get("elapsed_ms", 9999.0))
	print("  INFO  watershed 512x512: river_cells=%d lakes=%d ocean_outlets=%d lake_outlets=%d time=%.2f ms" % [
		river_cells, int(stats.get("lake_cells", 0)), ocean_outlets, lake_outlets, elapsed_ms
	])
	_expect(
		"rivers: 512x512 watershed planned in < 150 ms with rivers and outlets",
		planned and river_cells > 0 and (ocean_outlets + lake_outlets) > 0 and elapsed_ms < 150.0,
		"planned=%s cells=%d outlets=%d ms=%.2f" % [str(planned), river_cells, ocean_outlets + lake_outlets, elapsed_ms]
	)

	var found_x: int = 0
	var found_z: int = 0
	var found_sample: Dictionary = {}
	for x in range(-220, 221, 4):
		for z in range(-220, 221, 4):
			var rs: Dictionary = gen.sample_river_at(x, z)
			if bool(rs.get("in_channel", false)):
				found_x = x
				found_z = z
				found_sample = rs
				break
		if not found_sample.is_empty():
			break

	var flow_vec: Vector2 = found_sample.get("flow", Vector2.ZERO)
	var water_y: int = int(found_sample.get("water_y", -999))
	var bed_y: int = int(found_sample.get("bed_y", -999))
	_expect(
		"rivers: found channel with downhill flow and water_y >= sea_level",
		not found_sample.is_empty() and flow_vec.length() > 0.1 and water_y >= 0 and water_y > bed_y,
		"pos=(%d,%d) flow=%s wy=%d bed=%d" % [found_x, found_z, str(flow_vec), water_y, bed_y]
	)

	if not found_sample.is_empty():
		var r_chunk := Vector2i(floori(float(found_x) / 16.0), floori(float(found_z) / 16.0))
		var store := Store.new()
		var ctx := {"min_y": -64, "max_y": 191, "water_level": 0}
		gen.generate_into_store(r_chunk, store, ctx)
		var carved_air: bool = store.get_value(Vector3i(found_x, bed_y + 1, found_z)) < 0
		var solid_bed: bool = store.get_value(Vector3i(found_x, bed_y, found_z)) >= 0
		_expect(
			"rivers: channel carved above bed and sealed at bed_y",
			carved_air and solid_bed,
			"carved=%s solid_bed=%s" % [str(carved_air), str(solid_bed)]
		)

		# End-to-end ChunkStreamer -> WaterWorld stamp + baked downstream flow test.
		var temp_dir := "user://test_tectonic_river_stream"
		_remove_dir(temp_dir)
		var container := Node3D.new()
		container.name = "RiverStreamTest"
		root.add_child(container)

		var player := Node3D.new()
		player.name = "Player"
		player.position = Vector3(float(found_x), float(water_y + 2), float(found_z))
		container.add_child(player)

		var grid := NavGridMap.new()
		grid.sync_settings_on_ready = false
		grid.name = "GridMap"
		grid.mesh_library = load("res://resources/blocks/.tres")
		grid.cell_size = Vector3.ONE
		grid.enable_greedy_meshing = false
		grid.enable_flow_fields = false
		grid.auto_generate_stairs = false
		grid.wall_force_enabled = false
		container.add_child(grid)

		var ww = WaterWorldScript.new()
		ww.name = "WaterWorld"
		container.add_child(ww)

		var recipe := Recipe.new()
		recipe.generator = gen
		recipe.min_y = -64
		recipe.max_y = 191

		var streamer := Streamer.new()
		streamer.name = "ChunkStreamer"
		streamer.player_path = NodePath("../Player")
		streamer.grid_path = NodePath("../GridMap")
		streamer.chunk_store_dir = temp_dir
		streamer.generate_flat_floor = true
		streamer.world_recipe = recipe
		streamer.load_radius_chunks = 1
		streamer.unload_radius_chunks = 3
		streamer.mesh_radius_chunks = 1
		streamer.nav_radius_chunks = 0
		streamer.max_loaded_chunks = 32
		streamer.scan_interval = 100.0
		container.add_child(streamer)

		for _i in 45:
			await process_frame

		var ws: Dictionary = ww.sample_water(Vector3(float(found_x) + 0.5, float(water_y) + 0.3, float(found_z) + 0.5))
		var sampled_flow: Vector2 = ws.get("flow", Vector2.ZERO)
		_expect(
			"waterworld bridge: voxel oceans (no flat plane), sea-level physics, and river water + flow",
			(not ww.ocean_enabled) and ww.infinite_sea_level_enabled and bool(ws.get("in_water", false)) and sampled_flow.length() > 0.1,
			"flat_ocean=%s sea_phys=%s in_water=%s flow=%s" % [str(ww.ocean_enabled), str(ww.infinite_sea_level_enabled), str(ws.get("in_water", false)), str(sampled_flow)]
		)

		# Verify voxel ocean chunk stamps water and unload_chunk_column removes it cleanly.
		var o_chunk := Vector2i(floori(float(sample_ocean_pos.x) / 16.0), floori(float(sample_ocean_pos.y) / 16.0))
		var o_store := Store.new()
		var o_ctx := {"min_y": -64, "max_y": 191, "water_level": 0}
		gen.generate_into_store(o_chunk, o_store, o_ctx)
		var o_wb: Dictionary = o_ctx.get("water_bundle", {})
		var o_placed: int = ww.stamp_worldgen_water(o_wb)
		var o_sample: Dictionary = ww.sample_water(Vector3(float(sample_ocean_pos.x) + 0.5, 0.3, float(sample_ocean_pos.y) + 0.5))
		var unloaded_cols: int = ww.unload_chunk_column(o_chunk.x, o_chunk.y)
		var o_after: Dictionary = ww.sample_water(Vector3(float(sample_ocean_pos.x) + 0.5, 0.3, float(sample_ocean_pos.y) + 0.5))
		_expect(
			"voxel ocean & unload: stamps ocean voxels and unloads column cleanly",
			o_placed > 0 and bool(o_sample.get("in_water", false)) and unloaded_cols > 0 and not bool(o_after.get("in_water", false)),
			"placed=%d in_water=%s unloaded=%d after=%s" % [o_placed, str(o_sample.get("in_water", false)), unloaded_cols, str(o_after.get("in_water", false))]
		)

		container.queue_free()
		await process_frame
		_remove_dir(temp_dir)


func _test_waterfalls_and_features() -> void:
	var gen := TectonicGen.new()
	gen.noise_seed = SEED
	gen.footprint_origin = Vector2i(-256, -256)
	gen.footprint_size = Vector2i(512, 512)
	gen.unbounded = false
	gen.rivers_enabled = true
	gen.river_cell_step = 4
	gen.river_min_accumulation = 24.0
	gen.features_enabled = true
	gen.world_depth_y = -32
	gen.max_terrain_y = 191
	gen.prepare_for_threads()

	var found_falling: int = 0
	var seen_sub_levels: Dictionary = {}
	var found_foliage: int = 0
	var vetoed_foliage: int = 0
	var sample_fall_pos := Vector3.ZERO

	var ww = WaterWorldScript.new()
	root.add_child(ww)

	for cx in range(-12, 13, 2):
		for cz in range(-12, 13, 2):
			var c := Vector2i(cx, cz)
			var store := Store.new()
			var ctx := {"min_y": -32, "max_y": 191, "water_level": 0}
			gen.generate_into_store(c, store, ctx)
			var wb: Dictionary = ctx.get("water_bundle", {})
			if not wb.is_empty():
				ww.stamp_worldgen_water(wb)
				var fc: PackedInt32Array = wb.get("falling_columns", PackedInt32Array())
				var slvls: PackedInt32Array = wb.get("surface_levels", PackedInt32Array())
				if fc.size() >= 4 and found_falling == 0:
					sample_fall_pos = Vector3(float(fc[0]) + 0.5, float(fc[1]) + 0.5, float(fc[3]) + 0.5)
				found_falling += fc.size() >> 2
				var si: int = 0
				while si + 3 < slvls.size():
					seen_sub_levels[slvls[si + 3]] = true
					si += 4
			var fsp: Array = ctx.get("foliage_spawns", [])
			found_foliage += fsp.size()

			# Re-run same chunk with full-chunk FootprintVeto and confirm 0 foliage emitted.
			var origin: Vector2i = c * 16
			var veto_store := Store.new()
			var veto_ctx := {
				"min_y": -32,
				"max_y": 191,
				"water_level": 0,
				"veto_rects": [Rect2i(origin.x, origin.y, 16, 16)],
			}
			gen.generate_into_store(c, veto_store, veto_ctx)
			vetoed_foliage += (veto_ctx.get("foliage_spawns", []) as Array).size()

	_expect(
		"sub-block water: watershed emits >= 3 distinct 1/8th surface_levels",
		seen_sub_levels.size() >= 3,
		"distinct_levels=%s falling=%d" % [str(seen_sub_levels.keys()), found_falling]
	)
	_expect(
		"waterfalls: watershed emits falling_columns without bank-collar blocking",
		found_falling > 0,
		"falling=%d" % found_falling
	)
	if found_falling > 0:
		var fsample: Dictionary = ww.sample_water(sample_fall_pos)
		_expect("waterfalls: WaterWorld stores falling water cell", bool(fsample.get("in_water", false)))

	# Verify spring_lips and spill_cells stamp cleanly into WaterWorld.
	var lip_placed: int = ww.stamp_worldgen_water({
		"spring_lips": PackedInt32Array([500, 12, 500]),
		"spill_cells": PackedInt32Array([500, 6, 500]),
	})
	var lip_sample: Dictionary = ww.sample_water(Vector3(500.5, 12.3, 500.5))
	var spill_sample: Dictionary = ww.sample_water(Vector3(500.5, 6.3, 500.5))
	_expect(
		"waterfalls: spring_lips and spill_cells stamp into WaterWorld",
		lip_placed >= 2 and bool(lip_sample.get("in_water", false)) and bool(spill_sample.get("in_water", false)),
		"placed=%d lip=%s spill=%s" % [lip_placed, str(lip_sample.get("in_water", false)), str(spill_sample.get("in_water", false))]
	)

	_expect("features: scatter emits foliage spawns across biomes", found_foliage > 0, "foliage=%d" % found_foliage)
	_expect("footprint veto: full-chunk veto suppresses all scattered features", vetoed_foliage == 0, "vetoed=%d" % vetoed_foliage)

	ww.queue_free()


func _test_block_break_latency() -> void:
	var container := Node3D.new()
	container.name = "BreakLatencyTest"
	root.add_child(container)

	var grid := NavGridMap.new()
	grid.sync_settings_on_ready = false
	grid.name = "GridMap"
	grid.mesh_library = load("res://resources/blocks/.tres")
	grid.cell_size = Vector3.ONE
	grid.enable_greedy_meshing = true
	grid.enable_flow_fields = false
	grid.auto_generate_stairs = false
	grid.wall_force_enabled = false
	grid.stability_enabled = true
	grid.collapse_enabled = true
	container.add_child(grid)
	await process_frame

	var gen := _make_gen(true, true, false)
	var recipe := Recipe.new()
	recipe.generator = gen
	recipe.min_y = -64
	recipe.max_y = 191

	for cx in range(-1, 2):
		for cz in range(-1, 2):
			var c := Vector2i(cx, cz)
			var res: Dictionary = recipe.generate_chunk_sections(c)
			if res.has("sections"):
				grid.load_chunk_sections(c, res["sections"], int(res.get("min_y", -64)))

	var break_times_ms: Array[float] = []
	for wx in range(-12, 14, 2):
		if break_times_ms.size() >= 10:
			break
		var wz: int = 2
		var sy: int = maxi(-59, int(gen.sample_column_info(wx, wz).get("surface_y", 0)))
		var target := Vector3i(wx, sy, wz)
		while sy > -63 and not grid.has_block(target):
			sy -= 1
			target = Vector3i(wx, sy, wz)
		if not grid.has_block(target):
			continue
		var t0: int = Time.get_ticks_usec()
		grid.remove_block(target)
		var dt_ms: float = float(Time.get_ticks_usec() - t0) / 1000.0
		break_times_ms.append(dt_ms)

	break_times_ms.sort()
	var median_ms: float = break_times_ms[break_times_ms.size() >> 1] if not break_times_ms.is_empty() else 999.0
	var max_ms: float = break_times_ms.back() if not break_times_ms.is_empty() else 999.0
	print("  INFO  block-break stability median = %.2f ms (max = %.2f ms, samples = %d)" % [median_ms, max_ms, break_times_ms.size()])
	_expect(
		"block break: deep terrain removal with stability < 5.0 ms median",
		break_times_ms.size() >= 8 and median_ms < 5.0,
		"median=%.2f ms max=%.2f ms" % [median_ms, max_ms]
	)

	container.queue_free()
	await process_frame


func _test_performance_budget() -> void:
	var gen := _make_gen()
	var context := {"min_y": -64, "max_y": 191, "water_level": 0}
	var times_ms: Array[float] = []
	for cx in range(0, 4):
		for cz in range(0, 4):
			var store := Store.new()
			var t0: int = Time.get_ticks_usec()
			gen.generate_into_store(Vector2i(cx, cz), store, context)
			var dt_ms: float = float(Time.get_ticks_usec() - t0) / 1000.0
			times_ms.append(dt_ms)
	times_ms.sort()
	var median_ms: float = times_ms[times_ms.size() >> 1]
	print("  INFO  tectonic median chunk time = %.2f ms (max = %.2f ms)" % [median_ms, times_ms.back()])
	_expect(
		"perf: median chunk generation < 10.0 ms",
		median_ms < 10.0,
		"median=%.2f ms" % median_ms
	)


func _expect(label: String, condition: bool, detail: String = "") -> void:
	_checks += 1
	if condition:
		print("  PASS  " + label)
		return
	_failures += 1
	print("  FAIL  " + label + ("" if detail.is_empty() else "  [" + detail + "]"))


func _remove_dir(path: String) -> void:
	if not DirAccess.dir_exists_absolute(path):
		return
	var da := DirAccess.open(path)
	if da == null:
		return
	da.list_dir_begin()
	while true:
		var fname := da.get_next()
		if fname.is_empty():
			break
		if fname == "." or fname == "..":
			continue
		var full := path + "/" + fname
		if da.current_is_dir():
			_remove_dir(full)
		else:
			DirAccess.remove_absolute(full)
	da.list_dir_end()
	DirAccess.remove_absolute(path)
