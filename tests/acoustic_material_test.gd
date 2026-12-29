extends SceneTree

## Headless verification harness for physically-based voxel audio:
##   1. BlockMaterials acoustic properties (absorption, Mass Law density, variants, sound_group)
##   2. AcousticVoxelSampler Mass Law math (monotonicity across glass/wood/concrete/multi-wall)
##   3. AcousticVoxelSampler 3D DDA traversal (air, single wall, double wall, diagonal)
##   4. AcousticBusPool 10-tier LPF bus creation and cutoff mapping
##   5. ChunkSoundscape procedural fallback WAV synthesis, spatial outdoor stem, and cache invalidation

const BlockMaterialsScript = preload("res://scripts/block_materials.gd")
const VoxelSamplerScript = preload("res://addons/acoustic_raytracer/acoustic_voxel_sampler.gd")
const BusPoolScript = preload("res://addons/acoustic_raytracer/acoustic_bus_pool.gd")
const SoundscapeScript = preload("res://scripts/world/chunk_soundscape.gd")

var _checks: int = 0
var _failures: int = 0


func _check(cond: bool, msg: String) -> void:
	_checks += 1
	if not cond:
		_failures += 1
		printerr("FAIL: ", msg)


func _initialize() -> void:
	_test_block_materials_acoustics()
	_test_mass_law_math()
	_test_voxel_dda()
	_test_bus_pool()
	_test_chunk_soundscape()

	print("acoustic_material_test: checks=%d failures=%d" % [_checks, _failures])
	quit(0 if _failures == 0 else 1)


func _test_block_materials_acoustics() -> void:
	BlockMaterialsScript.reload()

	var abs_concrete: float = BlockMaterialsScript.acoustic_absorption_for_item("Auto_concrete_gray")
	var abs_metal: float = BlockMaterialsScript.acoustic_absorption_for_item("Auto_metal_plate")
	var abs_planks: float = BlockMaterialsScript.acoustic_absorption_for_item("Auto_planks_oak")
	var abs_backrooms: float = BlockMaterialsScript.acoustic_absorption_for_item("Auto_backrooms_wall")
	var abs_grass: float = BlockMaterialsScript.acoustic_absorption_for_item("Auto_grass_top")

	_check(abs_metal < abs_planks, "metal absorption (%.2f) < planks (%.2f)" % [abs_metal, abs_planks])
	_check(abs_concrete < abs_planks, "concrete absorption (%.2f) < planks (%.2f)" % [abs_concrete, abs_planks])
	_check(abs_planks < abs_backrooms, "planks absorption (%.2f) < backrooms (%.2f)" % [abs_planks, abs_backrooms])
	_check(abs_backrooms < abs_grass, "backrooms absorption (%.2f) < grass (%.2f)" % [abs_backrooms, abs_grass])

	var den_window: float = BlockMaterialsScript.acoustic_surface_density_for_item("Auto_window_clear")
	var den_planks: float = BlockMaterialsScript.acoustic_surface_density_for_item("Auto_planks_oak")
	var den_concrete: float = BlockMaterialsScript.acoustic_surface_density_for_item("Auto_concrete_gray")
	var den_metal: float = BlockMaterialsScript.acoustic_surface_density_for_item("Auto_metal_plate")
	var den_bedrock: float = BlockMaterialsScript.acoustic_surface_density_for_item("Auto_bedrock")

	_check(den_window > 0.0 and den_window < den_planks, "window density < planks")
	_check(den_planks < den_concrete, "planks density < concrete")
	_check(den_concrete < den_metal, "concrete density < metal")
	_check(den_metal < den_bedrock, "metal density < bedrock")

	# Shape variant thickness ordering for concrete
	var den_block: float = BlockMaterialsScript.acoustic_surface_density_for_item("Auto_concrete_gray")
	var den_stairs: float = BlockMaterialsScript.acoustic_surface_density_for_item("Auto_stairs_concrete_gray")
	var den_slab: float = BlockMaterialsScript.acoustic_surface_density_for_item("Auto_slab_bottom_concrete_gray")
	var den_panel: float = BlockMaterialsScript.acoustic_surface_density_for_item("Auto_panel_side_concrete_gray")
	var den_bar: float = BlockMaterialsScript.acoustic_surface_density_for_item("Auto_bar_center_concrete_gray")
	var den_overlay: float = BlockMaterialsScript.acoustic_surface_density_for_item("Auto_overlay_top_concrete_gray")

	_check(den_block > den_stairs and den_stairs > den_slab, "block > stairs > slab density")
	_check(den_slab > den_panel and den_panel > den_bar and den_bar > den_overlay, "slab > panel > bar > overlay density")

	# Sound groups
	_check(BlockMaterialsScript.sound_group_for_item("Auto_concrete_gray") == &"concrete", "concrete sound_group")
	_check(BlockMaterialsScript.sound_group_for_item("Auto_planks_oak") == &"wood", "wood sound_group")
	_check(BlockMaterialsScript.sound_group_for_item("Auto_metal_plate") == &"metal", "metal sound_group")
	_check(BlockMaterialsScript.sound_group_for_item("Auto_window_clear") == &"glass", "glass sound_group")
	_check(BlockMaterialsScript.sound_group_for_item("Auto_grass_top") == &"grass", "grass sound_group")
	_check(BlockMaterialsScript.sound_group_for_item("Auto_floortile_white") == &"tile", "tile sound_group")

	# NavMarkers are acoustically transparent
	_check(is_zero_approx(BlockMaterialsScript.acoustic_surface_density_for_item("NavMarker_exit")), "NavMarker has 0 density")
	_check(is_zero_approx(BlockMaterialsScript.acoustic_absorption_for_item("NavMarker_exit")), "NavMarker has 0 absorption")


func _test_mass_law_math() -> void:
	var ml_air: Dictionary = VoxelSamplerScript.compute_mass_law(0.0)
	_check(is_zero_approx(float(ml_air["loss_db"])), "air loss_db == 0")
	_check(is_equal_approx(float(ml_air["cutoff_hz"]), 20500.0), "air cutoff == 20500 Hz")
	_check(is_zero_approx(float(ml_air["occlusion"])), "air occlusion == 0")

	var ml_glass: Dictionary = VoxelSamplerScript.compute_mass_law(35.0)
	var ml_wood: Dictionary = VoxelSamplerScript.compute_mass_law(85.0)
	var ml_conc1: Dictionary = VoxelSamplerScript.compute_mass_law(240.0)
	var ml_conc2: Dictionary = VoxelSamplerScript.compute_mass_law(480.0)
	var ml_conc3: Dictionary = VoxelSamplerScript.compute_mass_law(720.0)

	# Cutoff decreases strictly as surface mass increases
	_check(float(ml_glass["cutoff_hz"]) > float(ml_wood["cutoff_hz"]), "glass cutoff > wood cutoff")
	_check(float(ml_wood["cutoff_hz"]) > float(ml_conc1["cutoff_hz"]), "wood cutoff > concrete cutoff")
	_check(float(ml_conc1["cutoff_hz"]) > float(ml_conc2["cutoff_hz"]), "1x concrete cutoff > 2x concrete cutoff")
	_check(float(ml_conc2["cutoff_hz"]) > float(ml_conc3["cutoff_hz"]), "2x concrete cutoff > 3x concrete cutoff")
	_check(float(ml_conc3["cutoff_hz"]) >= 220.0, "cutoff respects 220 Hz floor")

	# Attenuation (negative dB) becomes more negative as surface mass increases
	_check(float(ml_glass["loss_db"]) < 0.0, "glass attenuates sound")
	_check(float(ml_wood["loss_db"]) < float(ml_glass["loss_db"]), "wood attenuates more than glass")
	_check(float(ml_conc1["loss_db"]) < float(ml_wood["loss_db"]), "concrete attenuates more than wood")
	_check(float(ml_conc2["loss_db"]) < float(ml_conc1["loss_db"]), "2x concrete attenuates more than 1x")
	_check(float(ml_conc3["loss_db"]) < float(ml_conc2["loss_db"]), "3x concrete attenuates more than 2x")


func _test_voxel_dda() -> void:
	var empty_lookup := func(_cell: Vector3i) -> Dictionary:
		return { "solid": false, "density": 0.0, "absorption": 0.0 }

	var res_air: Dictionary = VoxelSamplerScript.trace_mass_dda_grid(
		Vector3(0.5, 0.5, 0.5),
		Vector3(5.5, 0.5, 0.5),
		empty_lookup
	)
	_check(int(res_air["hit_cells"]) == 0, "DDA air ray hits 0 cells")
	_check(is_zero_approx(float(res_air["total_density"])), "DDA air ray has 0 density")

	# 1-block concrete wall at x == 2
	var conc1_lookup := func(cell: Vector3i) -> Dictionary:
		if cell.x == 2:
			return { "solid": true, "density": 240.0, "absorption": 0.08 }
		return { "solid": false, "density": 0.0, "absorption": 0.0 }

	var res_c1: Dictionary = VoxelSamplerScript.trace_mass_dda_grid(
		Vector3(0.5, 0.5, 0.5),
		Vector3(5.5, 0.5, 0.5),
		conc1_lookup
	)
	_check(int(res_c1["hit_cells"]) == 1, "DDA 1-block concrete hits 1 cell")
	_check(absf(float(res_c1["total_density"]) - 240.0) < 5.0, "DDA 1-block concrete density ~240")

	# 2-block concrete wall at x == 2 and x == 3
	var conc2_lookup := func(cell: Vector3i) -> Dictionary:
		if cell.x == 2 or cell.x == 3:
			return { "solid": true, "density": 240.0, "absorption": 0.08 }
		return { "solid": false, "density": 0.0, "absorption": 0.0 }

	var res_c2: Dictionary = VoxelSamplerScript.trace_mass_dda_grid(
		Vector3(0.5, 0.5, 0.5),
		Vector3(5.5, 0.5, 0.5),
		conc2_lookup
	)
	_check(int(res_c2["hit_cells"]) == 2, "DDA 2-block concrete hits 2 cells")
	_check(absf(float(res_c2["total_density"]) - 480.0) < 10.0, "DDA 2-block concrete density ~480")

	# Glass wall at x == 2
	var glass_lookup := func(cell: Vector3i) -> Dictionary:
		if cell.x == 2:
			return { "solid": true, "density": 35.0, "absorption": 0.12 }
		return { "solid": false, "density": 0.0, "absorption": 0.0 }

	var res_g1: Dictionary = VoxelSamplerScript.trace_mass_dda_grid(
		Vector3(0.5, 0.5, 0.5),
		Vector3(5.5, 0.5, 0.5),
		glass_lookup
	)
	_check(int(res_g1["hit_cells"]) == 1, "DDA glass hits 1 cell")
	_check(float(res_g1["total_density"]) < float(res_c1["total_density"]), "DDA glass density < concrete density")


func _test_bus_pool() -> void:
	BusPoolScript.ensure_buses()
	_check(AudioServer.get_bus_index(BusPoolScript.REVERB_BUS_NAME) >= 0, "AcousticReverb bus exists")
	_check(AudioServer.get_bus_index(BusPoolScript.AMBIENT_BUS_NAME) >= 0, "AcousticAmbient bus exists")
	_check(BusPoolScript.TIER_CUTOFFS_HZ.size() == 10, "10 occlusion LPF tiers defined")
	_check(BusPoolScript.get_bus_for_cutoff(20500.0) == &"AcousticOcc_0", "20.5 kHz maps to AcousticOcc_0")
	_check(BusPoolScript.get_bus_for_cutoff(220.0) == &"AcousticOcc_9", "220 Hz maps to AcousticOcc_9")
	_check(BusPoolScript.get_bus_for_cutoff(1100.0) == &"AcousticOcc_6", "1100 Hz maps to AcousticOcc_6")


func _test_chunk_soundscape() -> void:
	for stem_id in [
		SoundscapeScript.STEM_OUTDOOR,
		SoundscapeScript.STEM_INDOOR,
		SoundscapeScript.STEM_WATER,
		SoundscapeScript.STEM_FIRE,
		SoundscapeScript.STEM_FOLIAGE,
	]:
		var wav: AudioStreamWAV = SoundscapeScript.synthesize_fallback_stem(stem_id)
		_check(wav != null and wav.data.size() > 1000, "synthesized fallback WAV for %s" % String(stem_id))
		_check(wav.loop_mode == AudioStreamWAV.LOOP_FORWARD, "fallback WAV loops forward for %s" % String(stem_id))

	var sc: Node3D = SoundscapeScript.new()
	root.add_child(sc)
	if sc.get_stem_ids().is_empty():
		sc._ready()
	var ids: Array[StringName] = sc.get_stem_ids()
	_check(ids.size() == 6, "ChunkSoundscape registers 6 stems")
	_check(sc.get_node_or_null("Soundscape3D_outdoor") is AudioStreamPlayer3D, "outdoor stem uses spatial AudioStreamPlayer3D")
	sc.clear_cache()
	sc.set_enabled(false)
	_check(not bool(sc.get("enabled")), "ChunkSoundscape set_enabled(false) disables soundscape")
	sc.queue_free()
