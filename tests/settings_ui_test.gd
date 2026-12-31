extends SceneTree

## Guards the structural toggles staying reachable in both menus. The main menu
## and the pause menu both instance `scenes/menu/settings/gameplay_menu.tscn`,
## so checking the scene once covers both.
##
##   godot --headless --path . --script res://tests/settings_ui_test.gd

const GAMEPLAY_MENU := "res://scenes/menu/settings/gameplay_menu.tscn"

const EXPECTED := {
	"LeftColumn/Stability": "stability",
	"LeftColumn/Destruction": "destruction",
	"RightColumn/PhysicsLevel": "physics_level",
	"RightColumn/StabilityOverlay": "stability_debug",
	"RightColumn/AutoDock": "auto_dock",
}

var _checks: int = 0
var _failures: int = 0


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	print("=== structural settings ui ===")

	var packed: PackedScene = load(GAMEPLAY_MENU)
	_expect("gameplay menu loads", packed != null)
	if packed == null:
		_finish()
		return

	var root: Node = packed.instantiate()
	for path: String in EXPECTED:
		var node: Node = root.get_node_or_null(path)
		_expect("%s exists" % path, node != null)
		if node != null:
			_expect(
				"%s action" % path,
				String(node.get("action")) == String(EXPECTED[path]),
				String(node.get("action"))
			)

	# The existing rows must not have been displaced by the new ones.
	for path in ["LeftColumn/AgentLimit", "LeftColumn/ViewRoll", "RightColumn/ExportDefaults", "GameplayBack"]:
		_expect("%s still present" % path, root.get_node_or_null(path) != null)

	root.free()
	_test_lod_settings_ui()
	_test_fire_settings_ui_and_persistence()
	_test_fog_anchor_ui_and_math()
	_finish()


func _test_lod_settings_ui() -> void:
	var gfx_packed: PackedScene = load("res://scenes/menu/settings/graphics_menu.tscn")
	_expect("graphics menu loads", gfx_packed != null)
	if gfx_packed != null:
		var gfx := gfx_packed.instantiate()
		var lod_btn := gfx.get_node_or_null("RightColumn/LodSettings")
		_expect("graphics: RightColumn/LodSettings exists", lod_btn != null)
		if lod_btn != null:
			_expect("graphics: LodSettings action", String(lod_btn.get("action")) == "lod_settings", String(lod_btn.get("action")))
		gfx.free()

	var lod_packed: PackedScene = load("res://scenes/menu/settings/lod_menu.tscn")
	_expect("lod menu loads", lod_packed != null)
	if lod_packed != null:
		var lod_root := lod_packed.instantiate()
		var expected := {
			"LeftColumn/LodEnabled": "lod_enabled",
			"LeftColumn/Lod1Extra": "lod1_extra",
			"LeftColumn/Lod2Extra": "lod2_extra",
			"LeftColumn/Lod3Extra": "lod3_extra",
			"LeftColumn/Lod4Extra": "lod4_extra",
			"RightColumn/Lod1Shadows": "lod1_shadows",
			"RightColumn/Lod2Shadows": "lod2_shadows",
			"RightColumn/LodReset": "lod_reset",
			"LodBack": "back_graphics",
		}
		for path: String in expected:
			var n := lod_root.get_node_or_null(path)
			_expect("lod: %s exists" % path, n != null)
			if n != null:
				_expect("lod: %s action" % path, String(n.get("action")) == String(expected[path]), String(n.get("action")))
		lod_root.free()


func _test_fire_settings_ui_and_persistence() -> void:
	var gfx_packed: PackedScene = load("res://scenes/menu/settings/graphics_menu.tscn")
	_expect("graphics menu loads for fire settings", gfx_packed != null)
	if gfx_packed != null:
		var gfx := gfx_packed.instantiate()
		var fire_btn := gfx.get_node_or_null("LeftColumn/FireSettings")
		_expect("graphics: LeftColumn/FireSettings exists", fire_btn != null)
		if fire_btn != null:
			_expect("graphics: FireSettings action", String(fire_btn.get("action")) == "fire_settings", String(fire_btn.get("action")))
		gfx.free()

	var fire_packed: PackedScene = load("res://scenes/menu/settings/fire_menu.tscn")
	_expect("fire menu loads", fire_packed != null)
	if fire_packed != null:
		var fire_root := fire_packed.instantiate()
		var expected := {
			"LeftColumn/FireEmbers": "fire_embers",
			"LeftColumn/FireGlow": "fire_glow",
			"RightColumn/FireLights": "fire_lights",
			"RightColumn/FireReset": "fire_reset",
			"FireBack": "back_graphics",
		}
		for path: String in expected:
			var n := fire_root.get_node_or_null(path)
			_expect("fire: %s exists" % path, n != null)
			if n != null:
				_expect("fire: %s action" % path, String(n.get("action")) == String(expected[path]), String(n.get("action")))
		fire_root.free()

	var ps_script: GDScript = load("res://scripts/performance_settings.gd")
	_expect("performance_settings script loads for fire", ps_script != null)
	if ps_script != null:
		var ps: Node = ps_script.new()
		_expect("fire defaults all ON", ps.fire_embers_enabled and ps.fire_glow_enabled and ps.fire_lights_enabled)
		_expect("fire default labels On", ps.fire_embers_name() == "On" and ps.fire_glow_name() == "On" and ps.fire_lights_name() == "On")

		ps.fire_embers_enabled = false
		ps.fire_glow_enabled = false
		ps.fire_lights_enabled = false
		_expect("fire off labels Off", ps.fire_embers_name() == "Off" and ps.fire_glow_name() == "Off" and ps.fire_lights_name() == "Off")

		ps.fire_embers_enabled = not ps.fire_embers_enabled
		ps.fire_glow_enabled = not ps.fire_glow_enabled
		ps.fire_lights_enabled = not ps.fire_lights_enabled
		_expect("fire toggles back to ON", ps.fire_embers_enabled and ps.fire_glow_enabled and ps.fire_lights_enabled)

		ps.fire_embers_enabled = false
		ps.fire_glow_enabled = false
		ps.fire_lights_enabled = false
		ps.reset_fire_settings(false)
		_expect("reset_fire_settings restores all ON", ps.fire_embers_enabled and ps.fire_glow_enabled and ps.fire_lights_enabled)
		ps.free()


func _test_fog_anchor_ui_and_math() -> void:
	var sky_packed: PackedScene = load("res://scenes/menu/settings/sky_clouds_menu.tscn")
	_expect("sky menu loads", sky_packed != null)
	if sky_packed != null:
		var sky_root := sky_packed.instantiate()
		var offset_btn := sky_root.get_node_or_null("LeftColumn/FogOffset")
		var anchor_btn := sky_root.get_node_or_null("RightColumn/FogAnchor")
		_expect("sky: LeftColumn/FogOffset exists", offset_btn != null)
		_expect("sky: RightColumn/FogAnchor exists", anchor_btn != null)
		if offset_btn != null:
			_expect("sky: FogOffset action", String(offset_btn.get("action")) == "sky_fog_offset", String(offset_btn.get("action")))
		if anchor_btn != null:
			_expect("sky: FogAnchor action", String(anchor_btn.get("action")) == "sky_fog_anchor", String(anchor_btn.get("action")))
		for pair in [
			["LeftColumn/IrlStars", "sky_irl_stars"],
			["RightColumn/Constellations", "sky_constellations"],
			["LeftColumn/StarDensity", "sky_star_density"],
			["RightColumn/StarBrightness", "sky_star_brightness"],
			["RightColumn/CloudShadows", "sky_cloud_shadows"],
		]:
			var sb := sky_root.get_node_or_null(pair[0])
			_expect("sky: %s exists" % pair[0], sb != null)
			if sb != null:
				_expect("sky: %s action" % pair[0], String(sb.get("action")) == pair[1], String(sb.get("action")))
		sky_root.free()

	var ps_script: GDScript = load("res://scripts/performance_settings.gd")
	_expect("performance_settings script loads", ps_script != null)
	if ps_script != null:
		var ps: Node = ps_script.new()
		ps.mesh_radius = 8
		ps.lod1_extra_chunks = 6
		ps.lod2_extra_chunks = 10
		ps.lod3_extra_chunks = 0
		ps.lod4_extra_chunks = 0
		ps.fog_distance_offset = 16.0

		ps.lod_enabled = true
		ps.fog_anchor_mode = 0
		_expect("fog anchor Farthest LOD chunks", ps.fog_view_radius_chunks() == 24, str(ps.fog_view_radius_chunks()))
		_expect("fog anchor Farthest LOD dist", is_equal_approx(ps.effective_fog_distance(), 24.0 * 16.0 - 16.0), str(ps.effective_fog_distance()))

		ps.lod3_extra_chunks = 16
		ps.lod4_extra_chunks = 16
		_expect("effective_view_radius_chunks includes LOD3+LOD4", ps.effective_view_radius_chunks() == 56, str(ps.effective_view_radius_chunks()))
		_expect("lod3 extra label", ps.lod3_extra_name() == "+16 chunks", ps.lod3_extra_name())
		_expect("lod4 extra label", ps.lod4_extra_name() == "+16 chunks", ps.lod4_extra_name())
		ps.lod3_extra_chunks = 0
		ps.lod4_extra_chunks = 0

		ps.fog_anchor_mode = 1
		_expect("fog anchor LOD1 chunks", ps.fog_view_radius_chunks() == 14, str(ps.fog_view_radius_chunks()))
		_expect("fog anchor LOD1 dist", is_equal_approx(ps.effective_fog_distance(), 14.0 * 16.0 - 16.0), str(ps.effective_fog_distance()))

		ps.fog_anchor_mode = 2
		_expect("fog anchor Real Chunks chunks", ps.fog_view_radius_chunks() == 8, str(ps.fog_view_radius_chunks()))
		_expect("fog anchor Real Chunks dist", is_equal_approx(ps.effective_fog_distance(), 8.0 * 16.0 - 16.0), str(ps.effective_fog_distance()))

		ps.lod_enabled = false
		ps.fog_anchor_mode = 0
		_expect("fog anchor LOD off falls back to real chunks", ps.fog_view_radius_chunks() == 8, str(ps.fog_view_radius_chunks()))

		ps.sky_time_mode = 4
		ps.sky_time_of_day = 0.75
		ps.fog_enabled = true
		ps.sun_visible = false
		ps.cloud_coverage_index = 3
		var snap: Dictionary = ps.get_world_sky_settings()
		_expect("world sky snapshot captures time_mode", int(snap.get("time_mode", -1)) == 4)
		_expect("world sky snapshot captures fog", bool(snap.get("fog", false)) == true)
		_expect("world sky snapshot omits client fog_offset", not snap.has("fog_offset"))
		_expect("world sky snapshot omits client fog_anchor", not snap.has("fog_anchor"))

		ps.reset_world_sky_settings(false)
		_expect("world sky reset restores time_mode=0", ps.sky_time_mode == 0)
		_expect("world sky reset restores fog=false", ps.fog_enabled == false)
		_expect("world sky reset preserves client fog_distance_offset", is_equal_approx(ps.fog_distance_offset, 16.0))

		ps.apply_world_sky_settings(snap, false)
		_expect("world sky apply restores time_mode=4", ps.sky_time_mode == 4)
		_expect("world sky apply restores fog=true", ps.fog_enabled == true)
		_expect("world sky apply restores sun_visible=false", ps.sun_visible == false)
		_expect("world sky apply restores cloud_coverage_index=3", ps.cloud_coverage_index == 3)

		ps.apply_world_sky_settings({}, false)
		_expect("legacy save without sky_settings resets cleanly to defaults", ps.sky_time_mode == 0 and not ps.fog_enabled)
		ps.free()


func _expect(label: String, condition: bool, detail: String = "") -> void:
	_checks += 1
	if condition:
		return
	_failures += 1
	if detail.is_empty():
		print("FAIL: %s" % label)
	else:
		print("FAIL: %s (%s)" % [label, detail])


func _finish() -> void:
	print("checks=%d failures=%d" % [_checks, _failures])
	if _failures == 0:
		print("=== PASS ===")
	quit(1 if _failures > 0 else 0)
