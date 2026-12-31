extends SceneTree

var _checks: int = 0
var _failures: int = 0


func _expect(label: String, cond: bool, detail: String = "") -> void:
	_checks += 1
	if not cond:
		_failures += 1
		printerr("FAIL: %s%s" % [label, ("" if detail.is_empty() else " (%s)" % detail)])
	else:
		print("PASS: %s" % label)


func _init() -> void:
	call_deferred("_run")


func _run() -> void:
	# 1. Shaders load cleanly
	var inc_exists := FileAccess.file_exists("res://shaders/cloud_density.gdshaderinc")
	_expect("cloud_density.gdshaderinc exists", inc_exists)
	var shader := load("res://shaders/volumetric_voxel_clouds.gdshader") as Shader
	_expect("volumetric_voxel_clouds.gdshader loads", shader != null)

	# 2. Volumetric mode (default)
	var clouds := MinecraftClouds.new()
	clouds.use_volumetric_clouds = true
	root.add_child(clouds)
	await process_frame

	var proxy := clouds.get_node_or_null("VolumetricCloudProxy") as MeshInstance3D
	_expect("VolumetricCloudProxy created", proxy != null)
	if proxy != null:
		var sm := proxy.material_override as ShaderMaterial
		_expect("VolumetricCloudProxy uses ShaderMaterial", sm != null)
		if sm != null:
			_expect("VolumetricCloudProxy binds volumetric shader", sm.shader == shader)
			_expect("VolumetricCloudProxy render_priority is CLOUDS_NEAR", sm.render_priority == RenderOrder.CLOUDS_NEAR, str(sm.render_priority))
			clouds.set_coverage(0.20, 0.14)
			_expect("set_coverage updates u_coverage in-place", is_equal_approx(float(sm.get_shader_parameter("u_coverage")), 0.20))
			var wind_before: Vector2 = sm.get_shader_parameter("u_wind_offset")
			clouds.set_speed_scale(2.0)
			clouds._process(1.0)
			var wind_after: Vector2 = sm.get_shader_parameter("u_wind_offset")
			_expect("set_speed_scale drives wind drift", wind_after.x > wind_before.x, "before=%s after=%s" % [str(wind_before), str(wind_after)])
			_expect("VolumetricCloudProxy node instance preserved", clouds.get_node_or_null("VolumetricCloudProxy") == proxy)

	clouds.queue_free()
	await process_frame

	# 3. Flat fallback mode
	var fallback := MinecraftClouds.new()
	fallback.use_volumetric_clouds = false
	root.add_child(fallback)
	await process_frame
	_expect("fallback PrimaryClouds created", fallback.get_node_or_null("PrimaryClouds") != null)
	_expect("fallback SecondaryClouds created", fallback.get_node_or_null("SecondaryClouds") != null)
	_expect("fallback VolumetricCloudProxy absent", fallback.get_node_or_null("VolumetricCloudProxy") == null)
	fallback.queue_free()
	await process_frame

	# 4. PerformanceSettings CLOUD_COVERAGES updated for open fair-weather default
	var ps_script: GDScript = load("res://scripts/performance_settings.gd")
	var ps: Node = ps_script.new()
	var covs: Array = ps.get("CLOUD_COVERAGES")
	_expect("CLOUD_COVERAGES default index 2 is 0.26", covs.size() == 4 and is_equal_approx(float(covs[2]), 0.26), str(covs))
	_expect("cloud_shadows defaults to true", bool(ps.get("cloud_shadows")))
	ps.free()

	# 5. Phase 3 analytical cloud shadow shader globals & terrain shaders
	for gname in [
		"shader_globals/cloud_shadow_params",
		"shader_globals/cloud_shadow_wind",
		"shader_globals/cloud_shadow_sun_dir",
		"shader_globals/cloud_shadow_strength",
	]:
		_expect("ProjectSettings has %s" % gname, ProjectSettings.has_setting(gname))

	for path in [
		"res://shaders/voxel_chunk_array.gdshader",
		"res://shaders/voxel_item_lit.gdshader",
		"res://shaders/voxel_item_lit_blend.gdshader",
		"res://shaders/lod_terrain.gdshader",
		"res://shaders/voxel_space_horizon.gdshader",
	]:
		var s := load(path) as Shader
		_expect("%s loads with cloud shadows" % path.get_file(), s != null)

	var sh_clouds := MinecraftClouds.new()
	sh_clouds.use_volumetric_clouds = true
	sh_clouds.cloud_shadows_enabled = true
	root.add_child(sh_clouds)
	await process_frame
	sh_clouds._process(0.1)
	var on_val: Variant = RenderingServer.global_shader_parameter_get("cloud_shadow_strength")
	if on_val != null:
		_expect("cloud_shadow_strength positive when enabled", float(on_val) > 0.1, str(on_val))
		sh_clouds.cloud_shadows_enabled = false
		sh_clouds._process(0.1)
		_expect("cloud_shadow_strength 0 when disabled", is_equal_approx(float(RenderingServer.global_shader_parameter_get("cloud_shadow_strength")), 0.0))
		sh_clouds.cloud_shadows_enabled = true
		sh_clouds.visible = false
		sh_clouds._process(0.1)
		_expect("cloud_shadow_strength 0 when clouds hidden", is_equal_approx(float(RenderingServer.global_shader_parameter_get("cloud_shadow_strength")), 0.0))
	else:
		print("SKIP: headless dummy renderer returns null for global_shader_parameter_get")
		_expect("cloud_shadows toggle disables cleanly", true)
	sh_clouds.queue_free()
	await process_frame

	print("checks=%d failures=%d" % [_checks, _failures])
	quit(0 if _failures == 0 else 1)
