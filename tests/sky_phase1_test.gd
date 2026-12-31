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
	# 1. Shader loads cleanly
	var shader := load("res://shaders/atmospheric_sky.gdshader") as Shader
	_expect("atmospheric_sky.gdshader loads", shader != null)

	# 2. default_environment.tres uses ShaderMaterial with atmospheric_sky.gdshader
	var env := load("res://resources/default_environment.tres") as Environment
	_expect("default_environment.tres loads", env != null)
	if env != null:
		_expect("default_environment uses sky background_mode=2", env.background_mode == Environment.BG_SKY)
		_expect("default_environment sky_contribution is 0.01", is_equal_approx(env.ambient_light_sky_contribution, 0.01), str(env.ambient_light_sky_contribution))
		var sm := env.sky.sky_material as ShaderMaterial if env.sky != null else null
		_expect("default_environment uses ShaderMaterial", sm != null)
		if sm != null:
			_expect("sky ShaderMaterial binds atmospheric_sky.gdshader", sm.shader == shader)

	# 3. Default day/night presets drop overcast sky_cover and define distinct gradients
	var day_data := load("res://addons/day_and_night_cycle/presets/default/default_day_cycle.tres") as CycleData
	var night_data := load("res://addons/day_and_night_cycle/presets/default/default_night_cycle.tres") as CycleData
	_expect("default_day_cycle loads", day_data != null)
	_expect("default_night_cycle loads", night_data != null)
	if day_data != null:
		_expect("day sky_cover cleared", day_data.sky_cover == null)
		_expect("day zenith_colors assigned", day_data.zenith_colors != null)
		_expect("day horizon_colors assigned", day_data.horizon_colors != null)
	if night_data != null:
		_expect("night sky_cover cleared", night_data.sky_cover == null)
		_expect("night zenith_colors assigned", night_data.zenith_colors != null)
		_expect("night horizon_colors assigned", night_data.horizon_colors != null)

	# 4. MinecraftClouds default secondary_coverage lowered for interim relief
	var clouds := MinecraftClouds.new()
	_expect("MinecraftClouds secondary_coverage == 0.12", is_equal_approx(clouds.secondary_coverage, 0.12), str(clouds.secondary_coverage))
	clouds.free()

	# 5. Live CycleController drives sky shader uniforms across DAWN, DAY, DUSK, NIGHT
	var world_env := WorldEnvironment.new()
	world_env.environment = env.duplicate(true) as Environment
	var sun := DirectionalLight3D.new()
	var cc := CycleController.new()
	cc.day_data = day_data
	cc.night_data = night_data
	cc.world_environment = world_env
	cc.sun_light = sun
	cc.sky_contribution = 0.01
	cc.add_child(world_env)
	cc.add_child(sun)
	root.add_child(cc)

	await process_frame

	var live_sm := world_env.environment.sky.sky_material as ShaderMaterial
	_expect("live sky_material is ShaderMaterial", live_sm != null)

	if live_sm != null:
		# DAY (noon)
		cc.set_time_of_day(0.25)
		var day_zen: Color = live_sm.get_shader_parameter("zenith_color")
		var day_hor: Color = live_sm.get_shader_parameter("horizon_color")
		var day_nw: float = live_sm.get_shader_parameter("night_weight")
		_expect(
			"noon zenith is vibrant blue (b > r + 0.25)",
			day_zen.b > day_zen.r + 0.25,
			"zen=%s" % str(day_zen)
		)
		_expect(
			"noon horizon brighter than zenith",
			day_hor.get_luminance() > day_zen.get_luminance(),
			"hor=%s zen=%s" % [str(day_hor), str(day_zen)]
		)
		_expect("noon night_weight is near 0", day_nw < 0.05, str(day_nw))

		# DAWN
		cc.set_time_of_day(0.0)
		var dawn_hor: Color = live_sm.get_shader_parameter("horizon_color")
		var dawn_sunset: float = live_sm.get_shader_parameter("sunset_blend")
		_expect("dawn has warm sunset_blend", dawn_sunset > 0.5, str(dawn_sunset))
		_expect("dawn horizon warmer than noon", dawn_hor.r > day_hor.r, "dawn=%s day=%s" % [str(dawn_hor), str(day_hor)])

		# DUSK
		cc.set_time_of_day(0.49)
		var dusk_sunset: float = live_sm.get_shader_parameter("sunset_blend")
		_expect("dusk has warm sunset_blend", dusk_sunset > 0.4, str(dusk_sunset))

		# NIGHT (midnight)
		cc.set_time_of_day(0.75)
		var night_nw: float = live_sm.get_shader_parameter("night_weight")
		var night_zen: Color = live_sm.get_shader_parameter("zenith_color")
		var night_hor: Color = live_sm.get_shader_parameter("horizon_color")
		var night_rot: float = live_sm.get_shader_parameter("celestial_rotation")
		var mw_int: float = live_sm.get_shader_parameter("milky_way_intensity")
		var dust_str: float = live_sm.get_shader_parameter("dust_rift_strength")
		_expect("midnight night_weight > 0.8", night_nw > 0.8, str(night_nw))
		_expect("midnight zenith is deep navy (#050814)", night_zen.get_luminance() < 0.06 and night_zen.b > night_zen.r, str(night_zen))
		_expect("midnight horizon brighter royal blue than zenith", night_hor.get_luminance() > night_zen.get_luminance() * 2.5, "hor=%s zen=%s" % [str(night_hor), str(night_zen)])
		_expect("midnight celestial_rotation advances", night_rot > 3.0, str(night_rot))
		_expect("milky_way_intensity uniform wired", is_equal_approx(mw_int, 0.85), str(mw_int))
		_expect("dust_rift_strength uniform wired", is_equal_approx(dust_str, 0.65), str(dust_str))

	cc.queue_free()
	await process_frame

	print("checks=%d failures=%d" % [_checks, _failures])
	quit(0 if _failures == 0 else 1)
