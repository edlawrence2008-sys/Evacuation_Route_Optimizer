extends SceneTree

## Unit/regression test for Phase 4 (Voxel Space 2-texture GPU far-horizon)
## and Phase 5 (Vulkan Compute Shader 2D WaterSystem waves + headless fallback).

const HorizonRingScript = preload("res://scripts/world/VoxelHorizonRing.gd")
const HeightmapGenScript = preload("res://scripts/world/HeightmapTerrainGenerator.gd")
const WaterWaveComputeScript = preload("res://scripts/world/WaterWaveCompute.gd")
const WaterSystemScript = preload("res://scripts/world/water_system.gd")

var _checks: int = 0
var _failures: int = 0


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	await _test_phase4_horizon_ring()
	await _test_phase5_water_compute_and_fallback()

	print("checks=%d failures=%d" % [_checks, _failures])
	if _failures == 0:
		print("=== PASS ===")
	quit(1 if _failures > 0 else 0)


func _expect(label: String, condition: bool, detail: String = "") -> void:
	_checks += 1
	if condition:
		return
	_failures += 1
	if detail.is_empty():
		print("FAIL: %s" % label)
	else:
		print("FAIL: %s (%s)" % [label, detail])


func _test_phase4_horizon_ring() -> void:
	# 1. Verify concentric ring mesh generation (1 draw call)
	var ring_mesh: ArrayMesh = HorizonRingScript.build_ring_mesh(256.0, 2400.0)
	_expect("phase4: ring mesh has 1 surface", ring_mesh != null and ring_mesh.get_surface_count() == 1)
	var arrays: Array = ring_mesh.surface_get_arrays(0)
	var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	var inds: PackedInt32Array = arrays[Mesh.ARRAY_INDEX]
	_expect(
		"phase4: ring mesh vertex/index counts match (128x65+1 verts, 128x64x6+128x3 inds)",
		verts.size() == 128 * 65 + 1 and inds.size() == 128 * 64 * 6 + 128 * 3,
		"verts=%d inds=%d" % [verts.size(), inds.size()]
	)
	var min_r := 1e9
	var max_r := 0.0
	for v in verts:
		var r := Vector2(v.x, v.z).length()
		min_r = minf(min_r, r)
		max_r = maxf(max_r, r)
	_expect("phase4: full disc center reaches 0m", min_r < 0.01, str(min_r))
	_expect("phase4: ring outer radius ~2400m", absf(max_r - 2400.0) < 2.0, str(max_r))
	# Verify clockwise winding viewed from +Y (Godot front face points +Y: (v2-v0)x(v1-v0).y > 0)
	var v0: Vector3 = verts[inds[0]]
	var v1: Vector3 = verts[inds[1]]
	var v2: Vector3 = verts[inds[2]]
	var front_normal: Vector3 = (v2 - v0).cross(v1 - v0)
	_expect("phase4: ring triangles face upward (+Y front face)", front_normal.y > 0.0, str(front_normal))

	# 2. Verify 256x256 Heightmap (R32F) + Color Map (RGBA8) bake from HeightmapTerrainGenerator + TerrainNative
	var gen = HeightmapGenScript.new()
	gen.noise_seed = 1234
	gen.unbounded = true
	gen.base_height = 4
	gen.amplitude = 20.0
	gen.scale = 64.0
	gen.enforce_walkable_slope = false

	var native_gen: RefCounted = null
	if ClassDB.class_exists(&"TerrainNative"):
		native_gen = ClassDB.instantiate(&"TerrainNative") as RefCounted

	var holder := Node3D.new()
	root.add_child(holder)

	var ring = HorizonRingScript.new()
	ring.setup(
		holder,
		gen,
		native_gen,
		{44: Color(0.35, 0.62, 0.28, 1.0)},
		Vector3.ONE,
		2, # ocean sea level at y=2 so below-sea-level texels clamp to 2.0
		Color(0.15, 0.40, 0.72, 1.0),
		256.0,
		2400.0
	)
	ring.set_atmosphere(Vector3(0.4, 0.8, 0.4), Color(0.6, 0.75, 0.95), Color(0.95, 0.8, 0.6), 160.0, 1800.0, 0.8)
	ring.update_center(Vector2i.ZERO, false) # synchronous bake for test

	_expect("phase4: horizon ring baked and became visible", ring._has_baked and ring._mesh_instance != null and ring._mesh_instance.visible)
	_expect("phase4: height texture is 256x256", ring._height_tex != null and ring._height_tex.get_width() == 256 and ring._height_tex.get_height() == 256)
	_expect("phase4: color texture is 256x256", ring._color_tex != null and ring._color_tex.get_width() == 256 and ring._color_tex.get_height() == 256)

	if ring._height_tex != null:
		var h_img: Image = ring._height_tex.get_image()
		var c_img: Image = ring._color_tex.get_image()
		_expect("phase4: height image format is FORMAT_RF", h_img.get_format() == Image.FORMAT_RF)
		_expect("phase4: color image format is FORMAT_RGBA8", c_img.get_format() == Image.FORMAT_RGBA8)
		var min_h := 1e9
		for y in range(0, 256, 8):
			for x in range(0, 256, 8):
				min_h = minf(min_h, h_img.get_pixel(x, y).r)
		_expect("phase4: ocean clamp keeps min height >= sea_level (2.0)", min_h >= 1.99, str(min_h))

	# 3. Verify cleanup frees MeshInstance3D cleanly
	ring.cleanup()
	await process_frame
	_expect("phase4: cleanup clears mesh instance and bake flag", not ring._has_baked and ring._mesh_instance == null)
	holder.free()
	await process_frame


func _test_phase5_water_compute_and_fallback() -> void:
	# 1. Verify Vulkan compute GLSL source exists and (when imported) compiles cleanly to SPIR-V
	var glsl_path := "res://shaders/compute/water_wave_step.glsl"
	_expect("phase5: water_wave_step.glsl exists on disk", FileAccess.file_exists(glsl_path))
	var glsl_text: String = FileAccess.get_file_as_string(glsl_path)
	_expect(
		"phase5: water_wave_step.glsl contains valid GLSL 450 compute entry",
		glsl_text.contains("#version 450") and glsl_text.contains("void main()")
	)
	if ResourceLoader.exists(glsl_path):
		var comp_file: RDShaderFile = load(glsl_path) as RDShaderFile
		if comp_file != null:
			var spirv: RDShaderSPIRV = comp_file.get_spirv()
			_expect(
				"phase5: imported compute shader compiles with zero SPIR-V errors",
				spirv != null and spirv.compile_error_compute.is_empty(),
				spirv.compile_error_compute if spirv != null else "null spirv"
			)

	# 2. Verify GPU wake spatial shader loads cleanly
	var wake_shader: Shader = load("res://shaders/water_wake_gpu.gdshader") as Shader
	_expect("phase5: water_wake_gpu.gdshader loads cleanly", wake_shader != null and not wake_shader.code.is_empty())

	# 3. Verify WaterWaveCompute brush queue clamping & safe cleanup in headless mode
	var comp = WaterWaveComputeScript.new()
	for i in 40:
		comp.queue_brush(float(i), float(i), 2.0, 0.1)
	_expect("phase5: brush queue caps at MAX_BRUSHES (32)", comp.get_queued_brush_count() == 32, str(comp.get_queued_brush_count()))

	var headless_supported: bool = WaterWaveComputeScript.is_supported()
	_expect("phase5: headless mode safely reports RenderingDevice unavailable", not headless_supported)
	var wet := PackedByteArray()
	wet.resize(64)
	wet.fill(1)
	_expect("phase5: resize returns false cleanly when RenderingDevice unavailable", not comp.resize(8, 8, wet))
	comp.free_resources()
	_expect("phase5: free_resources leaves controller cleanly unready", not comp.is_ready())

	# 4. Verify WaterSystem falls back cleanly to CPU waves in headless mode
	var ws = WaterSystemScript.new()
	root.add_child(ws)
	await process_frame
	_expect("phase5: WaterSystem gpu_waves_enabled defaults true", ws.gpu_waves_enabled)
	_expect("phase5: WaterSystem falls back to CPU in headless (_using_gpu_waves == false)", not ws._using_gpu_waves)
	ws.free()
	await process_frame
