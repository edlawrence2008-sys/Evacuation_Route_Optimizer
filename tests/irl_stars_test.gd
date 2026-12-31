extends SceneTree

const RealStarsLayer := preload("res://scripts/world/real_stars_layer.gd")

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
	# 1. Offline star & constellation catalog files
	_expect("bright_stars.json exists", FileAccess.file_exists("res://data/sky_catalog/bright_stars.json"))
	_expect("constellation_lines.json exists", FileAccess.file_exists("res://data/sky_catalog/constellation_lines.json"))
	var stars: Array = JSON.parse_string(FileAccess.get_file_as_string("res://data/sky_catalog/bright_stars.json"))
	var lines: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://data/sky_catalog/constellation_lines.json"))
	_expect("stars count > 4500", stars.size() > 4500, str(stars.size()))
	_expect("88 IAU constellations loaded", lines.size() == 88, str(lines.size()))

	var polaris_found := false
	for s: Array in stars:
		if float(s[1]) > 88.5 and float(s[2]) < 2.2:
			polaris_found = true
			break
	_expect("Polaris present near Dec +89.26", polaris_found)

	# 2. Astronomical coordinate transform check:
	# North Celestial Pole (Dec=+90) MUST sit at elevation = latitude, due North (-Z)
	var ncp_eq := RealStarsLayer.equatorial_to_vec3(0.0, 90.0)
	for lat in [50.0, 35.0, -33.8]:
		var basis := RealStarsLayer.build_celestial_basis(123.4, lat)
		var world_dir := (basis * ncp_eq).normalized()
		var elev_deg := rad_to_deg(asin(clampf(world_dir.y, -1.0, 1.0)))
		_expect(
			"NCP elevation matches latitude %.1f" % lat,
			absf(elev_deg - lat) < 0.05,
			"got=%.3f" % elev_deg
		)
		if lat > 0.0:
			_expect("NCP faces North (-Z) for lat %.1f" % lat, world_dir.z < -0.1 and absf(world_dir.x) < 0.001, str(world_dir))

	# 3. Sidereal time advances with time and day_of_year
	var lst_a := RealStarsLayer.compute_lst_deg(80, 0.25, 0.0)
	var lst_b := RealStarsLayer.compute_lst_deg(80, 0.50, 0.0)
	var lst_c := RealStarsLayer.compute_lst_deg(170, 0.25, 0.0)
	_expect("LST advances ~90 deg in 6 hours", absf(fposmod(lst_b - lst_a, 360.0) - 90.0) < 0.5, "%.2f" % fposmod(lst_b - lst_a, 360.0))
	_expect("LST shifts ~90 deg across a season", absf(fposmod(lst_c - lst_a, 360.0) - 88.7) < 2.0, "%.2f" % fposmod(lst_c - lst_a, 360.0))

	# 4. RealStarsLayer scene node + O(1) mag cutoff + render priority bands
	var layer := RealStarsLayer.new()
	root.add_child(layer)
	await process_frame
	_expect("RealStarsLayer loaded", layer.is_loaded())
	layer.set_mag_limit(4.5)
	var cnt_45 := layer.get_visible_star_count()
	layer.set_mag_limit(5.5)
	var cnt_55 := layer.get_visible_star_count()
	layer.set_mag_limit(6.0)
	var cnt_60 := layer.get_visible_star_count()
	_expect("mag 4.5 < mag 5.5 < mag 6.0", cnt_45 > 500 and cnt_45 < cnt_55 and cnt_55 < cnt_60, "%d/%d/%d" % [cnt_45, cnt_55, cnt_60])
	_expect("default crisp mag 5.5 count ~2851", cnt_55 >= 2500 and cnt_55 <= 3200, str(cnt_55))

	var stars_mm := layer.get_node_or_null("StarCatalog") as MultiMeshInstance3D
	var lines_mi := layer.get_node_or_null("ConstellationLines") as MeshInstance3D
	_expect("StarCatalog MultiMeshInstance3D created", stars_mm != null)
	_expect("ConstellationLines MeshInstance3D created", lines_mi != null)
	if stars_mm != null:
		_expect("StarCatalog render_priority in Band A", stars_mm.material_override.render_priority < RenderOrder.CLOUDS_FAR)
	if lines_mi != null:
		_expect("ConstellationLines render_priority below stars", lines_mi.material_override.render_priority < stars_mm.material_override.render_priority)
		layer.set_constellations_visible(true)
		_expect("constellations toggle on", lines_mi.visible)
		layer.set_constellations_visible(false)
		_expect("constellations toggle off", not lines_mi.visible)

	# 5. Live CycleController apply_sky_settings integration
	var env := load("res://resources/default_environment.tres") as Environment
	var day_data := load("res://addons/day_and_night_cycle/presets/default/default_day_cycle.tres") as CycleData
	var night_data := load("res://addons/day_and_night_cycle/presets/default/default_night_cycle.tres") as CycleData
	var we := WorldEnvironment.new()
	we.environment = env.duplicate(true) as Environment
	var sun := DirectionalLight3D.new()
	var cc := CycleController.new()
	cc.day_data = day_data
	cc.night_data = night_data
	cc.world_environment = we
	cc.sun_light = sun
	cc.add_child(we)
	cc.add_child(sun)
	root.add_child(cc)
	await process_frame

	cc.apply_sky_settings({
		"irl_stars": true,
		"constellation_lines": true,
		"star_mag_limit": 4.5,
		"star_brightness": 1.35,
	})
	_expect("CycleController sets irl_stars_enabled=true", cc.irl_stars_enabled)
	_expect("CycleController sets constellation_lines_enabled=true", cc.constellation_lines_enabled)
	_expect("CycleController sets star_mag_limit=4.5", is_equal_approx(cc.star_mag_limit, 4.5))
	_expect("CycleController sets star_intensity=1.35", is_equal_approx(cc.star_intensity, 1.35))

	cc.set_time_of_day(0.75)
	var sm := we.environment.sky.sky_material as ShaderMaterial
	_expect("procedural_stars_enabled disabled when IRL stars active", is_equal_approx(float(sm.get_shader_parameter("procedural_stars_enabled")), 0.0))

	cc.apply_sky_settings({"irl_stars": false})
	cc.set_time_of_day(0.75)
	_expect("procedural_stars_enabled restored when IRL stars off", is_equal_approx(float(sm.get_shader_parameter("procedural_stars_enabled")), 1.0))

	cc.queue_free()
	layer.queue_free()
	await process_frame

	print("checks=%d failures=%d" % [_checks, _failures])
	quit(0 if _failures == 0 else 1)
