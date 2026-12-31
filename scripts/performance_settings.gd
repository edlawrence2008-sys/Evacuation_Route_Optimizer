extends Node

## Global performance/quality settings with persistence.
##
## Autoloaded so the pause menu, console and startup can all read/write the same
## values. Presets are tuned so the Medium default is comfortable on integrated
## laptop GPUs; Low is the safety net for very old machines.

const CONFIG_PATH := "user://settings.cfg"
const FOLIAGE_SWAY_SCRIPT = preload("res://scripts/foliage_sway.gd")

const QUALITY_NAMES: Array[String] = ["Low", "Medium", "High"]
const RENDER_SCALES: Array[float] = [0.5, 0.65, 0.8, 1.0]
const MESH_RADII: Array[int] = [4, 6, 8, 12, 16, 24, 32, 48, 64]
const LOD1_EXTRA_RADII: Array[int] = [4, 6, 8, 12, 16, 24]
const LOD2_EXTRA_RADII: Array[int] = [0, 6, 10, 16, 24, 32, 48]
const LOD3_EXTRA_RADII: Array[int] = [0, 16, 24, 32, 48]
const LOD4_EXTRA_RADII: Array[int] = [0, 16, 32, 48, 64]
const AGENT_CAPS: Array[int] = [40, 80, 120, 200, 300, 500, 600, 700, 1000]
const VOLUMES: Array[float] = [0.0, 0.25, 0.5, 0.75, 1.0]
const MUSIC_VOLUMES: Array[float] = [0.0, 0.25, 0.5, 0.75, 1.0]
const ACOUSTIC_QUALITY_NAMES: Array[String] = ["Off", "Low", "High"]
const FPS_CAPS: Array[int] = [30, 60, 0]
const VIEW_ROLLS: Array[float] = [0.0, 0.75, 1.5, 2.5]
const VIEW_ROLL_NAMES: Array[String] = ["Off", "Low", "Medium", "High"]
const SKY_TIME_NAMES: Array[String] = ["Cycle", "Dawn", "Day", "Dusk", "Night"]
const SKY_SPEEDS: Array[float] = [0.5, 1.0, 2.0, 4.0]
const CLOUD_SPEEDS: Array[float] = [0.35, 0.7, 1.0, 1.5]
const CLOUD_COVERAGES: Array[float] = [0.12, 0.20, 0.26, 0.38]
const STORM_STRENGTHS: Array[float] = [0.4, 0.7, 1.0, 1.5]
const STORM_STRENGTH_NAMES: Array[String] = ["Low", "Medium", "High", "Severe"]
const STAR_MAG_LIMITS: Array[float] = [4.5, 5.5, 6.0]
const STAR_MAG_LIMIT_NAMES: Array[String] = ["Bright (4.5)", "Crisp (5.5)", "Full (6.0)"]
const STAR_BRIGHTNESSES: Array[float] = [0.5, 0.75, 1.0, 1.35, 1.75]
const SHADOW_DISTANCES: Array[float] = [20.0, 40.0, 60.0, 90.0, 120.0, 160.0]
const FOLIAGE_SCALES: Array[float] = [0.5, 0.75, 1.0, 1.25]
const FOG_OFFSETS: Array[float] = [0.0, 8.0, 16.0, 24.0, 32.0, 48.0, 64.0]
const FOG_ANCHOR_NAMES: Array[String] = ["Farthest LOD", "LOD1", "Real Chunks"]

## Structural collapse styles, chosen independently of whether collapse is on.
## Remove: unsupported cells vanish. Fall: blocks drop down their column and
## settle as blocks. Rigid: one rigid body per collapse batch.
const COLLAPSE_STYLES: Array[String] = ["Remove", "Fall", "Rigid", "Sublevel"]

const WATER_FLOW_STEPS: Array[float] = [0.067, 0.1, 0.15, 0.22, 0.3]
const WATER_EQUALIZE_STEPS: Array[float] = [0.25, 0.5, 0.75, 1.0, 1.5]
const WATER_UPDATE_BUDGETS: Array[int] = [96, 192, 384, 512, 768, 1024]
const WATER_MESH_RATES: Array[float] = [0.033, 0.05, 0.08, 0.12, 0.2]
const WATER_WAVE_STEPS: Array[float] = [0.0625, 0.125, 0.25, 0.5]
const WATER_WAVE_SAMPLES: Array[int] = [4096, 8192, 12288, 32768]

signal settings_changed

var quality: int = 1
var render_scale: float = 0.8
var shadows: bool = true
var shadow_distance: float = 60.0
var ambient_occlusion: bool = false
const TONEMAP_NAMES: Array[String] = ["Linear", "Reinhard", "Filmic", "ACES", "AgX"]
var voxel_lighting: bool = true
var smooth_lighting: bool = true
var sky_falloff: float = 0.55
var block_falloff: float = 0.85
var sky_ambient_strength: float = 0.42
var min_cave_ambient: float = 0.0
var pp_tonemap_mode: int = Environment.TONE_MAPPER_AGX
var pp_exposure: float = 1.0
var pp_glow_enabled: bool = true
var pp_glow_intensity: float = 0.35
var pp_adjustments_enabled: bool = true
var pp_grading_intensity: float = 1.0
var pp_contrast: float = 1.06
var pp_saturation: float = 1.01
var pp_aerial_fog: float = 0.50
var mesh_radius: int = 8
var load_radius: int = 20
var nav_radius: int = 4
var lod_enabled: bool = false
var lod1_extra_chunks: int = 6
var lod2_extra_chunks: int = 10
var lod3_extra_chunks: int = 16
var lod4_extra_chunks: int = 0
var lod1_cast_shadows: bool = true
var lod2_cast_shadows: bool = false
var agent_cap: int = 120
var clouds: bool = true
var water_effects: bool = true
# Pixelated vFire visual toggles (all ON by default).
var fire_embers_enabled: bool = true
var fire_glow_enabled: bool = true
var fire_lights_enabled: bool = true
var master_volume: float = 0.8
## Background-music level, applied by MusicManager on top of its base volume.
var music_volume: float = 0.75
## Physically-based acoustic raytracing quality: 0 = Off, 1 = Low, 2 = High.
var acoustic_quality: int = 2
var max_fps: int = 60
## Camera view-roll strength, stored as an index into VIEW_ROLLS.
var view_roll_index: int = 1

# Sky / weather presentation. These are cosmetic and never affect simulation.
var sky_time_mode: int = 0
## Continuous time-of-day override in [0.0, 1.0) (0.0=06:00 Dawn, 0.25=12:00 Noon,
## 0.5=18:00 Dusk, 0.75=00:00 Midnight), or < 0.0 for automatic day/night cycle.
var sky_time_of_day: float = -1.0
var sky_speed_index: int = 1
var sun_visible: bool = true
var moon_visible: bool = true
var sky_sun_azimuth: float = 0.0
var rainbows: bool = true
var storm_flashes: bool = true
var storm_strength_index: int = 2
var fog_enabled: bool = false
var cloud_speed_index: int = 2
var cloud_coverage_index: int = 2
var cloud_shadows: bool = true
var irl_stars: bool = true
var constellation_lines: bool = false
var star_mag_limit_index: int = 1
var star_brightness_index: int = 2
var foliage_scale: float = 1.0
## How far inside the target chunk ring the depth fog ends.
var fog_distance_offset: float = 16.0
## Which radius fog_distance_offset is measured from when LOD is enabled:
## 0 = Farthest LOD, 1 = LOD1, 2 = Real Chunks.
var fog_anchor_mode: int = 0

# Water simulation tuning (also editable from the pause menu's Water tab).
var water_flow_interval: float = 0.15
var water_equalize_interval: float = 0.5
var water_update_budget: int = 384
var water_mesh_interval: float = 0.08
var water_waves: bool = true
var water_wave_step: float = 0.125
var water_wave_samples: int = 12288
var water_wake_style: int = 1
var water_splashes: bool = true
var water_surface_particles: bool = true

# Structural systems. Stability computes the per-cell support field.
# Destruction decides whether unsupported cells collapse at all; the collapse
# style decides how they collapse. Collapse is opt-in so a legacy world without
# anchors is never demolished by its first edit.
var stability_enabled: bool = true
var overhang_support_enabled: bool = true
var collapse_enabled: bool = false
var collapse_style: int = 1
## When on, a settled sub-level that lines up with the world docks back into the
## normal chunk grid. Off by default so sub-levels stay editable.
var auto_dock_sublevels: bool = false
## Sub-level rules. Auto-dock is the world connection; these three govern the
## moving body's own local grid.
var sublevel_stability: bool = false
var sublevel_contact_damage: bool = false
var sublevel_contact_damage_scale: float = 0.05
var sublevel_collision_destruction: bool = false
var sublevel_collision_destruction_radius: float = 1.5
var sublevel_fire: bool = true
var stability_debug: bool = false


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	load_settings()
	call_deferred("apply_all")


func apply_preset(index: int, save: bool = true) -> void:
	quality = clampi(index, 0, QUALITY_NAMES.size() - 1)

	match quality:
		0:
			render_scale = 0.5
			shadows = false
			ambient_occlusion = false
			mesh_radius = 4
			load_radius = 12
			nav_radius = 3
			agent_cap = 40
			clouds = false
			water_effects = false
			foliage_scale = 0.5
			shadow_distance = 20.0
			max_fps = 30
		1:
			render_scale = 0.8
			shadows = true
			shadow_distance = 60.0
			ambient_occlusion = false
			mesh_radius = 8
			load_radius = 20
			nav_radius = 4
			agent_cap = 120
			clouds = true
			water_effects = true
			foliage_scale = 1.0
			shadow_distance = 60.0
			max_fps = 60
		_:
			render_scale = 1.0
			shadows = true
			ambient_occlusion = true
			mesh_radius = 16
			load_radius = 40
			nav_radius = 8
			agent_cap = 600
			clouds = true
			water_effects = true
			foliage_scale = 1.0
			shadow_distance = 120.0
			max_fps = 0

	_apply_water_preset(quality)
	_apply_collapse_preset(quality)

	if save:
		save_settings()

	apply_all()


## Water-specific defaults for a quality preset. These are copied into the
## editable water settings so the Water tab and the presets stay in sync.
func _apply_water_preset(index: int) -> void:
	match clampi(index, 0, QUALITY_NAMES.size() - 1):
		0:
			water_flow_interval = 0.3
			water_equalize_interval = 1.0
			water_update_budget = 96
			water_mesh_interval = 0.12
			water_waves = true
			water_wave_step = 0.25
			water_wave_samples = 4096
			water_wake_style = 0
			water_splashes = false
			water_surface_particles = false
		1:
			water_flow_interval = 0.15
			water_equalize_interval = 0.5
			water_update_budget = 384
			water_mesh_interval = 0.08
			water_waves = true
			water_wave_step = 0.125
			water_wave_samples = 12288
			water_wake_style = 1
			water_splashes = true
			water_surface_particles = true
		_:
			water_flow_interval = 0.1
			water_equalize_interval = 0.4
			water_update_budget = 768
			water_mesh_interval = 0.05
			water_waves = true
			water_wave_step = 0.0625
			water_wave_samples = 32768
			water_wake_style = 1
			water_splashes = true
			water_surface_particles = true


## Structural defaults for a quality preset. Collapse stays off below High so a
## world without anchors (the authored starter platform, older saves) is never
## demolished by its first edit. The chosen collapse style is never reset by a
## preset.
func _apply_collapse_preset(index: int) -> void:
	stability_enabled = true
	stability_debug = false
	collapse_enabled = index >= 2


func apply_all() -> void:
	var tree := get_tree()
	if tree == null:
		return

	if tree.root != null:
		tree.root.scaling_3d_scale = clampf(render_scale, 0.4, 1.0)

	Engine.max_fps = maxi(max_fps, 0)

	if master_volume <= 0.0:
		AudioServer.set_bus_volume_db(0, -80.0)
	else:
		AudioServer.set_bus_volume_db(
			0,
			linear_to_db(clampf(master_volume, 0.0001, 1.0))
		)

	for listener in tree.get_nodes_in_group("acoustic_listener"):
		if is_instance_valid(listener) and listener.has_method("set_quality_preset"):
			listener.call("set_quality_preset", acoustic_quality)
	for soundscape in tree.get_nodes_in_group("chunk_soundscape"):
		if is_instance_valid(soundscape) and soundscape.has_method("set_enabled"):
			soundscape.call("set_enabled", acoustic_quality > 0)

	GlobalData.global_unit_cap = agent_cap

	var grid := tree.get_first_node_in_group("grid_map")
	if (
		grid != null
		and "sync_settings_on_ready" in grid
		and not bool(grid.get("sync_settings_on_ready"))
	):
		# Fixture grid in a test: keep the developer's saved settings out of it.
		grid = null
	if grid != null:
		grid.baked_ao_enabled = ambient_occlusion
		if "voxel_lighting_enabled" in grid:
			grid.voxel_lighting_enabled = voxel_lighting
		if "smooth_lighting_enabled" in grid:
			grid.smooth_lighting_enabled = smooth_lighting
		if grid.has_method("set_lighting_tuning"):
			grid.call(
				"set_lighting_tuning",
				sky_falloff,
				block_falloff,
				sky_ambient_strength,
				min_cave_ambient
			)
		if grid.has_method("set_voxel_sky_energy"):
			var sky_e: float = 1.0
			if sky_time_of_day >= 0.0:
				var sun_sin: float = sin(sky_time_of_day * TAU)
				sky_e = clampf(0.10 + maxf(0.0, sun_sin) * 0.90, 0.10, 1.0)
			grid.call("set_voxel_sky_energy", sky_e)

		if "stability_enabled" in grid:
			grid.stability_enabled = stability_enabled
		if "overhang_support_enabled" in grid:
			grid.overhang_support_enabled = overhang_support_enabled
		if "collapse_enabled" in grid:
			grid.collapse_enabled = collapse_enabled
		if "collapse_style" in grid:
			grid.collapse_style = collapse_style
		if "auto_dock_sublevels" in grid:
			grid.auto_dock_sublevels = auto_dock_sublevels
		if "sublevel_stability_enabled" in grid:
			grid.sublevel_stability_enabled = sublevel_stability
		if "sublevel_contact_damage_enabled" in grid:
			grid.sublevel_contact_damage_enabled = sublevel_contact_damage
		if "sublevel_contact_damage_scale" in grid:
			grid.sublevel_contact_damage_scale = sublevel_contact_damage_scale
		if "sublevel_collision_destruction_enabled" in grid:
			grid.sublevel_collision_destruction_enabled = (
				sublevel_collision_destruction
			)
		if "sublevel_collision_destruction_radius" in grid:
			grid.sublevel_collision_destruction_radius = (
				sublevel_collision_destruction_radius
			)
		if "sublevel_fire_enabled" in grid:
			grid.sublevel_fire_enabled = sublevel_fire
		if "stability_debug" in grid:
			grid.stability_debug = stability_debug

		if grid.has_method("get_sublevel_manager"):
			var manager: Variant = grid.get_sublevel_manager()
			if manager != null and manager.has_method("apply_grid_rules"):
				manager.apply_grid_rules()

		var mesher = grid.get_mesher()
		if mesher != null:
			mesher.build_budget_usec = (
				3000 if quality == 0 else (3500 if quality == 1 else 4000)
			)

	var ww := tree.get_first_node_in_group("water_world")
	if ww != null:
		ww.set("tick_interval", water_flow_interval)
		ww.set("max_updates_per_tick", water_update_budget)
		ww.set("wakes_enabled", water_effects and water_waves)
		ww.set("splash_particles_enabled", water_effects and water_splashes)
		ww.set("splash_3d_enabled", water_effects and water_splashes)
		ww.set("waterfall_mist_enabled", water_effects and water_surface_particles)

	var streamer := tree.get_first_node_in_group("chunk_streamer")
	if streamer != null:
		# Load around what is drawn (plus neighbour ring), but keep a wider
		# unload hysteresis band so moving around at lower render distances
		# does not constantly unload/reload chunks and stutter.
		var effective_load: int = maxi(6, mesh_radius + 2)
		var unload_margin: int = maxi(4, int(effective_load / 2.0))
		streamer.load_radius_chunks = effective_load
		streamer.unload_radius_chunks = effective_load + unload_margin
		streamer.mesh_radius_chunks = mesh_radius
		streamer.nav_radius_chunks = nav_radius
		streamer.lod1_extra_chunks = lod1_extra_chunks
		streamer.lod2_extra_chunks = lod2_extra_chunks
		streamer.lod3_extra_chunks = lod3_extra_chunks
		streamer.lod4_extra_chunks = lod4_extra_chunks
		streamer.lod_override = 1 if lod_enabled else 0
		streamer.max_loaded_chunks = maxi(
			1024 if quality == 0 else (2048 if quality == 1 else 4096),
			streamer.unload_radius_chunks * streamer.unload_radius_chunks * 4
		)
		streamer.max_chunk_loads_per_frame = 2 if quality == 0 else (3 if quality == 1 else 4)
		streamer.max_chunk_unloads_per_frame = 2 if quality == 0 else (3 if quality == 1 else 4)
		streamer.load_budget_usec = 2000 if quality == 0 else (2500 if quality == 1 else 3000)

		if streamer.has_method("refresh_streaming"):
			streamer.refresh_streaming()

	var lod_grid := tree.get_first_node_in_group("grid_map")
	if lod_grid != null and lod_grid.has_method("get_mesher"):
		var lod_mesher = lod_grid.get_mesher()
		if lod_mesher != null and lod_mesher.has_method("set_lod_shadow_casting"):
			lod_mesher.set_lod_shadow_casting(lod1_cast_shadows, lod2_cast_shadows)

	var view_chunks: int = effective_view_radius_chunks()
	var player = tree.get_first_node_in_group("Player")
	if player != null:
		var camera = player.get_node_or_null("head/CameraSmooth/Camera3D") as Camera3D
		if camera != null:
			var min_far: float = 4096.0 if lod_enabled else 1024.0
			camera.far = maxf(min_far, float(view_chunks) * 16.0 + 128.0)
		if "view_roll" in player:
			player.view_roll = view_roll_degrees()

	var sky_settings := {
		"time_mode": sky_time_mode,
		"time_of_day": sky_time_of_day,
		"cycle_speed": SKY_SPEEDS[clampi(sky_speed_index, 0, SKY_SPEEDS.size() - 1)],
		"sun_disc": sun_visible,
		"moon_disc": moon_visible,
		"rainbow": rainbows,
		"storm_flashes": storm_flashes,
		"storm_strength": STORM_STRENGTHS[
			clampi(storm_strength_index, 0, STORM_STRENGTHS.size() - 1)
		],
		"fog": fog_enabled,
		"fog_distance": effective_fog_distance(),
		"sun_azimuth": sky_sun_azimuth,
		"irl_stars": irl_stars,
		"constellation_lines": constellation_lines,
		"star_mag_limit": STAR_MAG_LIMITS[clampi(star_mag_limit_index, 0, STAR_MAG_LIMITS.size() - 1)],
		"star_brightness": STAR_BRIGHTNESSES[clampi(star_brightness_index, 0, STAR_BRIGHTNESSES.size() - 1)],
	}
	for controller in tree.get_nodes_in_group("CycleControllers"):
		if controller.has_method("apply_sky_settings"):
			controller.apply_sky_settings(sky_settings)
		if "world_environment" in controller:
			var we := controller.get("world_environment") as WorldEnvironment
			if we != null and we.environment != null:
				_apply_post_process_to_env(we.environment, controller)

	var cloud_layer := tree.get_first_node_in_group("minecraft_clouds")
	if cloud_layer != null:
		cloud_layer.visible = clouds

		if "speed_scale" in cloud_layer:
			cloud_layer.set(
				"speed_scale",
				CLOUD_SPEEDS[
					clampi(cloud_speed_index, 0, CLOUD_SPEEDS.size() - 1)
				]
			)

		if cloud_layer.has_method("set_coverage"):
			var coverage: float = CLOUD_COVERAGES[
				clampi(cloud_coverage_index, 0, CLOUD_COVERAGES.size() - 1)
			]
			cloud_layer.call("set_coverage", coverage, coverage * 0.72)

		if "cloud_shadows_enabled" in cloud_layer:
			cloud_layer.set("cloud_shadows_enabled", cloud_shadows)

	# Foliage lives inside the streamed chunk ring. Scale its cutoff with the
	# actual chunk draw distance so foliage cannot outlive its ground.
	var foliage_distance: float = maxf(
		16.0,
		float(mesh_radius) * 16.0 * 0.9 * foliage_scale
	)
	FOLIAGE_SWAY_SCRIPT.max_view_distance = foliage_distance
	FOLIAGE_SWAY_SCRIPT.mid_view_distance = foliage_distance * 0.5
	FOLIAGE_SWAY_SCRIPT.update_shader_fade_distances(
		foliage_distance,
		foliage_distance * 0.5
	)
	for plant in tree.get_nodes_in_group("foliage"):
		FOLIAGE_SWAY_SCRIPT.apply_distance_settings(
			plant,
			foliage_distance,
			foliage_distance * 0.5
		)

	for batcher in tree.get_nodes_in_group("foliage_batcher"):
		if batcher.has_method("apply_distance"):
			batcher.call(
				"apply_distance",
				foliage_distance,
				foliage_distance * 0.5
			)

	for node in tree.get_nodes_in_group("sun_light"):
		if node is DirectionalLight3D:
			node.shadow_enabled = shadows
			node.directional_shadow_max_distance = shadow_distance

	for fire_node in tree.get_nodes_in_group("voxel_fire"):
		if is_instance_valid(fire_node) and fire_node.has_method("apply_fire_settings"):
			fire_node.call(
				"apply_fire_settings",
				fire_embers_enabled,
				fire_glow_enabled,
				fire_lights_enabled
			)

	settings_changed.emit()


func cycle_quality() -> void:
	apply_preset((quality + 1) % QUALITY_NAMES.size())


func cycle_render_scale() -> void:
	render_scale = _next_float(RENDER_SCALES, render_scale)
	_commit()


func cycle_mesh_radius() -> void:
	mesh_radius = _next_int(MESH_RADII, mesh_radius)
	_commit()


func effective_view_radius_chunks() -> int:
	if lod_enabled:
		return (
			mesh_radius
			+ maxi(lod1_extra_chunks, 0)
			+ maxi(lod2_extra_chunks, 0)
			+ maxi(lod3_extra_chunks, 0)
			+ maxi(lod4_extra_chunks, 0)
		)
	return mesh_radius


func fog_view_radius_chunks() -> int:
	if not lod_enabled:
		return mesh_radius
	match clampi(fog_anchor_mode, 0, FOG_ANCHOR_NAMES.size() - 1):
		1:
			return mesh_radius + maxi(lod1_extra_chunks, 0)
		2:
			return mesh_radius
		_:
			return effective_view_radius_chunks()


func effective_fog_distance() -> float:
	return maxf(
		32.0,
		float(fog_view_radius_chunks()) * 16.0 - fog_distance_offset
	)


func set_lod_enabled(enabled: bool) -> void:
	if lod_enabled == enabled:
		return
	lod_enabled = enabled
	_commit()


func toggle_lod() -> void:
	lod_enabled = not lod_enabled
	_commit()


func cycle_lod1_extra() -> void:
	lod1_extra_chunks = _next_int(LOD1_EXTRA_RADII, lod1_extra_chunks)
	_commit()


func cycle_lod2_extra() -> void:
	lod2_extra_chunks = _next_int(LOD2_EXTRA_RADII, lod2_extra_chunks)
	_commit()


func cycle_lod3_extra() -> void:
	lod3_extra_chunks = _next_int(LOD3_EXTRA_RADII, lod3_extra_chunks)
	_commit()


func cycle_lod4_extra() -> void:
	lod4_extra_chunks = _next_int(LOD4_EXTRA_RADII, lod4_extra_chunks)
	_commit()


func toggle_lod1_shadows() -> void:
	lod1_cast_shadows = not lod1_cast_shadows
	_commit()


func toggle_lod2_shadows() -> void:
	lod2_cast_shadows = not lod2_cast_shadows
	_commit()


func reset_lod_settings() -> void:
	lod_enabled = false
	lod1_extra_chunks = 6
	lod2_extra_chunks = 10
	lod3_extra_chunks = 16
	lod4_extra_chunks = 0
	lod1_cast_shadows = true
	lod2_cast_shadows = false
	_commit()


func cycle_agent_cap() -> void:
	agent_cap = _next_int(AGENT_CAPS, agent_cap)
	_commit()


func cycle_volume() -> void:
	master_volume = _next_float(VOLUMES, master_volume)
	_commit()


func cycle_music_volume() -> void:
	music_volume = _next_float(MUSIC_VOLUMES, music_volume)
	_commit()


func cycle_acoustic_quality() -> void:
	acoustic_quality = (acoustic_quality + 1) % ACOUSTIC_QUALITY_NAMES.size()
	_commit()


func cycle_fps() -> void:
	max_fps = _next_int(FPS_CAPS, max_fps)
	_commit()


func view_roll_degrees() -> float:
	return VIEW_ROLLS[clampi(view_roll_index, 0, VIEW_ROLLS.size() - 1)]


func view_roll_name() -> String:
	return VIEW_ROLL_NAMES[clampi(view_roll_index, 0, VIEW_ROLL_NAMES.size() - 1)]


func cycle_view_roll() -> void:
	view_roll_index = (view_roll_index + 1) % VIEW_ROLLS.size()
	_commit()


func toggle_shadows() -> void:
	shadows = not shadows
	_commit()


func cycle_shadow_distance() -> void:
	shadow_distance = _next_float(SHADOW_DISTANCES, shadow_distance)
	_commit()


func cycle_foliage_scale() -> void:
	foliage_scale = _next_float(FOLIAGE_SCALES, foliage_scale)
	_commit()


func cycle_fog_offset() -> void:
	fog_distance_offset = _next_float(FOG_OFFSETS, fog_distance_offset)
	_commit()


func cycle_fog_anchor() -> void:
	fog_anchor_mode = (fog_anchor_mode + 1) % FOG_ANCHOR_NAMES.size()
	_commit()


func toggle_occlusion() -> void:
	ambient_occlusion = not ambient_occlusion
	_commit()


func _apply_post_process_to_env(env: Environment, controller: Node = null) -> void:
	env.tonemap_mode = clampi(pp_tonemap_mode, 0, TONEMAP_NAMES.size() - 1) as Environment.ToneMapper
	env.tonemap_exposure = clampf(pp_exposure, 0.50, 2.00)
	env.glow_enabled = pp_glow_enabled
	env.glow_intensity = clampf(pp_glow_intensity, 0.0, 1.50)
	env.adjustment_enabled = pp_adjustments_enabled
	var g_int: float = clampf(pp_grading_intensity, 0.0, 1.0)
	env.adjustment_contrast = lerpf(1.0, clampf(pp_contrast, 0.70, 1.50), g_int)
	env.adjustment_saturation = lerpf(1.0, clampf(pp_saturation, 0.0, 1.80), g_int)
	env.fog_aerial_perspective = clampf(pp_aerial_fog, 0.0, 1.0)
	if controller != null:
		if "_base_tonemap_exposure" in controller:
			controller.set("_base_tonemap_exposure", env.tonemap_exposure)
		if "_base_adjustment_enabled" in controller:
			controller.set("_base_adjustment_enabled", env.adjustment_enabled)
		if "_base_contrast" in controller:
			controller.set("_base_contrast", env.adjustment_contrast)
		if "_base_saturation" in controller:
			controller.set("_base_saturation", env.adjustment_saturation)


func cycle_pp_tonemap() -> void:
	pp_tonemap_mode = (pp_tonemap_mode + 1) % TONEMAP_NAMES.size()
	_commit()


func toggle_pp_glow() -> void:
	pp_glow_enabled = not pp_glow_enabled
	_commit()


func toggle_pp_adjustments() -> void:
	pp_adjustments_enabled = not pp_adjustments_enabled
	_commit()


func reset_post_process() -> void:
	pp_tonemap_mode = Environment.TONE_MAPPER_AGX
	pp_exposure = 1.0
	pp_glow_enabled = true
	pp_glow_intensity = 0.35
	pp_adjustments_enabled = true
	pp_grading_intensity = 1.0
	pp_contrast = 1.06
	pp_saturation = 1.01
	pp_aerial_fog = 0.50
	_commit()


func pp_tonemap_name() -> String:
	return TONEMAP_NAMES[clampi(pp_tonemap_mode, 0, TONEMAP_NAMES.size() - 1)]


func pp_glow_name() -> String:
	return "On" if pp_glow_enabled else "Off"


func pp_adjustments_name() -> String:
	return "On" if pp_adjustments_enabled else "Off"


func toggle_voxel_lighting() -> void:
	voxel_lighting = not voxel_lighting
	_commit()


func toggle_smooth_lighting() -> void:
	smooth_lighting = not smooth_lighting
	_commit()


func toggle_clouds() -> void:
	clouds = not clouds
	_commit()


func toggle_fire_embers() -> void:
	fire_embers_enabled = not fire_embers_enabled
	_commit()


func toggle_fire_glow() -> void:
	fire_glow_enabled = not fire_glow_enabled
	_commit()


func toggle_fire_lights() -> void:
	fire_lights_enabled = not fire_lights_enabled
	_commit()


func reset_fire_settings(save: bool = true) -> void:
	fire_embers_enabled = true
	fire_glow_enabled = true
	fire_lights_enabled = true
	if save:
		_commit()


func fire_embers_name() -> String:
	return "On" if fire_embers_enabled else "Off"


func fire_glow_name() -> String:
	return "On" if fire_glow_enabled else "Off"


func fire_lights_name() -> String:
	return "On" if fire_lights_enabled else "Off"


func cycle_sky_time() -> void:
	sky_time_mode = (sky_time_mode + 1) % SKY_TIME_NAMES.size()
	_commit()


func toggle_sun_disc() -> void:
	sun_visible = not sun_visible
	_commit()


func toggle_moon_disc() -> void:
	moon_visible = not moon_visible
	_commit()


func toggle_rainbows() -> void:
	rainbows = not rainbows
	_commit()


func toggle_storm_flashes() -> void:
	storm_flashes = not storm_flashes
	_commit()


func toggle_fog() -> void:
	fog_enabled = not fog_enabled
	_commit()


func cycle_storm_strength() -> void:
	storm_strength_index = (storm_strength_index + 1) % STORM_STRENGTHS.size()
	_commit()


func cycle_sky_speed() -> void:
	sky_speed_index = (sky_speed_index + 1) % SKY_SPEEDS.size()
	_commit()


func cycle_cloud_speed() -> void:
	cloud_speed_index = (cloud_speed_index + 1) % CLOUD_SPEEDS.size()
	_commit()


func cycle_cloud_coverage() -> void:
	cloud_coverage_index = (cloud_coverage_index + 1) % CLOUD_COVERAGES.size()
	_commit()


func toggle_cloud_shadows() -> void:
	cloud_shadows = not cloud_shadows
	_commit()


func cloud_shadows_name() -> String:
	return "On" if cloud_shadows else "Off"


func toggle_irl_stars() -> void:
	irl_stars = not irl_stars
	_commit()


func toggle_constellation_lines() -> void:
	constellation_lines = not constellation_lines
	_commit()


func cycle_star_mag_limit() -> void:
	star_mag_limit_index = (star_mag_limit_index + 1) % STAR_MAG_LIMITS.size()
	_commit()


func cycle_star_brightness() -> void:
	star_brightness_index = (star_brightness_index + 1) % STAR_BRIGHTNESSES.size()
	_commit()


func irl_stars_name() -> String:
	return "On" if irl_stars else "Off"


func constellation_lines_name() -> String:
	return "On" if constellation_lines else "Off"


func star_mag_limit_name() -> String:
	return STAR_MAG_LIMIT_NAMES[clampi(star_mag_limit_index, 0, STAR_MAG_LIMIT_NAMES.size() - 1)]


func star_brightness_name() -> String:
	return "%.2fx" % STAR_BRIGHTNESSES[clampi(star_brightness_index, 0, STAR_BRIGHTNESSES.size() - 1)]


func reset_world_sky_settings(apply_now: bool = false) -> void:
	sky_time_mode = 0
	sky_time_of_day = -1.0
	sky_speed_index = 1
	sun_visible = true
	moon_visible = true
	sky_sun_azimuth = 0.0
	rainbows = true
	storm_flashes = true
	storm_strength_index = 2
	fog_enabled = false
	cloud_speed_index = 2
	cloud_coverage_index = 2
	cloud_shadows = true
	irl_stars = true
	constellation_lines = false
	star_mag_limit_index = 1
	star_brightness_index = 2
	if apply_now:
		apply_all()


func get_world_sky_settings() -> Dictionary:
	return {
		"time_mode": sky_time_mode,
		"time_of_day": sky_time_of_day,
		"speed_index": sky_speed_index,
		"sun_visible": sun_visible,
		"moon_visible": moon_visible,
		"sun_azimuth": sky_sun_azimuth,
		"rainbows": rainbows,
		"storm_flashes": storm_flashes,
		"storm_strength_index": storm_strength_index,
		"fog": fog_enabled,
		"cloud_speed_index": cloud_speed_index,
		"cloud_coverage_index": cloud_coverage_index,
		"cloud_shadows": cloud_shadows,
		"irl_stars": irl_stars,
		"constellation_lines": constellation_lines,
		"star_mag_limit_index": star_mag_limit_index,
		"star_brightness_index": star_brightness_index,
	}


func apply_world_sky_settings(data: Dictionary, apply_now: bool = false) -> void:
	reset_world_sky_settings(false)
	if not data.is_empty():
		sky_time_mode = clampi(
			int(data.get("time_mode", sky_time_mode)),
			0,
			SKY_TIME_NAMES.size() - 1
		)
		sky_time_of_day = float(data.get("time_of_day", sky_time_of_day))
		if sky_time_of_day >= 0.0:
			sky_time_of_day = fposmod(sky_time_of_day, 1.0)
		sky_speed_index = clampi(
			int(data.get("speed_index", sky_speed_index)),
			0,
			SKY_SPEEDS.size() - 1
		)
		sun_visible = bool(data.get("sun_visible", sun_visible))
		moon_visible = bool(data.get("moon_visible", moon_visible))
		sky_sun_azimuth = clampf(
			float(data.get("sun_azimuth", sky_sun_azimuth)),
			-180.0,
			180.0
		)
		rainbows = bool(data.get("rainbows", rainbows))
		storm_flashes = bool(data.get("storm_flashes", storm_flashes))
		storm_strength_index = clampi(
			int(data.get("storm_strength_index", storm_strength_index)),
			0,
			STORM_STRENGTHS.size() - 1
		)
		fog_enabled = bool(data.get("fog", fog_enabled))
		cloud_speed_index = clampi(
			int(data.get("cloud_speed_index", cloud_speed_index)),
			0,
			CLOUD_SPEEDS.size() - 1
		)
		cloud_shadows = bool(data.get("cloud_shadows", cloud_shadows))
		irl_stars = bool(data.get("irl_stars", irl_stars))
		constellation_lines = bool(data.get("constellation_lines", constellation_lines))
		star_mag_limit_index = clampi(
			int(data.get("star_mag_limit_index", star_mag_limit_index)),
			0,
			STAR_MAG_LIMITS.size() - 1
		)
		star_brightness_index = clampi(
			int(data.get("star_brightness_index", star_brightness_index)),
			0,
			STAR_BRIGHTNESSES.size() - 1
		)
		cloud_coverage_index = clampi(
			int(data.get("cloud_coverage_index", cloud_coverage_index)),
			0,
			CLOUD_COVERAGES.size() - 1
		)
	if apply_now:
		apply_all()


func reset_sky_clouds() -> void:
	reset_world_sky_settings(false)
	fog_distance_offset = 16.0
	fog_anchor_mode = 0
	clouds = true
	_commit()


func toggle_water() -> void:
	water_effects = not water_effects
	_commit()


func cycle_water_flow() -> void:
	water_flow_interval = _next_float(WATER_FLOW_STEPS, water_flow_interval)
	_commit()


func cycle_water_equalize() -> void:
	water_equalize_interval = _next_float(
		WATER_EQUALIZE_STEPS,
		water_equalize_interval
	)
	_commit()


func cycle_water_budget() -> void:
	water_update_budget = _next_int(WATER_UPDATE_BUDGETS, water_update_budget)
	_commit()


func cycle_water_mesh() -> void:
	water_mesh_interval = _next_float(WATER_MESH_RATES, water_mesh_interval)
	_commit()


func cycle_water_wave_detail() -> void:
	water_wave_step = _next_float(WATER_WAVE_STEPS, water_wave_step)
	_commit()


func cycle_water_wave_cap() -> void:
	water_wave_samples = _next_int(WATER_WAVE_SAMPLES, water_wave_samples)
	_commit()


func toggle_water_waves() -> void:
	water_waves = not water_waves
	_commit()


func toggle_water_splashes() -> void:
	water_splashes = not water_splashes
	_commit()


func toggle_water_surface_particles() -> void:
	water_surface_particles = not water_surface_particles
	_commit()


func cycle_water_wake_style() -> void:
	water_wake_style = (water_wake_style + 1) % 2
	_commit()


func reset_water_settings() -> void:
	_apply_water_preset(quality)
	_commit()


func stability_name() -> String:
	return "On" if stability_enabled else "Off"


func overhang_support_name() -> String:
	return "On" if overhang_support_enabled else "Off"


func destruction_name() -> String:
	return "On" if collapse_enabled else "Off"


func collapse_style_name() -> String:
	return COLLAPSE_STYLES[clampi(collapse_style, 0, COLLAPSE_STYLES.size() - 1)]


func stability_debug_name() -> String:
	return "On" if stability_debug else "Off"


func auto_dock_name() -> String:
	return "On" if auto_dock_sublevels else "Off"


func sublevel_stability_name() -> String:
	return "On" if sublevel_stability else "Off"


func sublevel_contact_damage_name() -> String:
	return "On" if sublevel_contact_damage else "Off"


func sublevel_collision_destruction_name() -> String:
	return "On" if sublevel_collision_destruction else "Off"


func sublevel_fire_name() -> String:
	return "On" if sublevel_fire else "Off"


func toggle_stability() -> void:
	stability_enabled = not stability_enabled
	_commit()


func toggle_overhang_support() -> void:
	overhang_support_enabled = not overhang_support_enabled
	_commit()


func toggle_destruction() -> void:
	collapse_enabled = not collapse_enabled
	if collapse_enabled:
		stability_enabled = true
	_commit()


func cycle_collapse_style() -> void:
	collapse_style = (collapse_style + 1) % COLLAPSE_STYLES.size()
	_commit()


func toggle_stability_debug() -> void:
	stability_debug = not stability_debug
	_commit()


func toggle_auto_dock() -> void:
	auto_dock_sublevels = not auto_dock_sublevels
	_commit()


func toggle_sublevel_stability() -> void:
	sublevel_stability = not sublevel_stability
	_commit()


func toggle_sublevel_contact_damage() -> void:
	sublevel_contact_damage = not sublevel_contact_damage
	_commit()


func toggle_sublevel_collision_destruction() -> void:
	sublevel_collision_destruction = not sublevel_collision_destruction
	_commit()


func toggle_sublevel_fire() -> void:
	sublevel_fire = not sublevel_fire
	_commit()


func quality_name() -> String:
	return QUALITY_NAMES[quality]


func render_scale_name() -> String:
	return "%d%%" % roundi(render_scale * 100.0)


func mesh_radius_name() -> String:
	return "%d chunks / %d m" % [mesh_radius, mesh_radius * 16]


func agent_cap_name() -> String:
	return str(agent_cap)


func volume_name() -> String:
	return "%d%%" % roundi(master_volume * 100.0)


func music_volume_name() -> String:
	return "%d%%" % roundi(music_volume * 100.0)


func acoustic_quality_name() -> String:
	return ACOUSTIC_QUALITY_NAMES[
		clampi(acoustic_quality, 0, ACOUSTIC_QUALITY_NAMES.size() - 1)
	]


func fps_name() -> String:
	return "Unlimited" if max_fps <= 0 else str(max_fps)


func shadows_name() -> String:
	return "On" if shadows else "Off"


func shadow_distance_name() -> String:
	return "%d m" % roundi(shadow_distance)


func foliage_scale_name() -> String:
	return "%d%%" % roundi(foliage_scale * 100.0)


func fog_offset_name() -> String:
	return "%d m" % roundi(fog_distance_offset)


func fog_anchor_name() -> String:
	return FOG_ANCHOR_NAMES[clampi(fog_anchor_mode, 0, FOG_ANCHOR_NAMES.size() - 1)]


func occlusion_name() -> String:
	return "On" if ambient_occlusion else "Off"


func voxel_lighting_name() -> String:
	return "On" if voxel_lighting else "Off"


func smooth_lighting_name() -> String:
	return "On" if smooth_lighting else "Off"


func clouds_name() -> String:
	return "On" if clouds else "Off"


func sky_time_name() -> String:
	if sky_time_of_day < 0.0:
		return "Cycle"
	var hours_total: float = fposmod(6.0 + sky_time_of_day * 24.0, 24.0)
	var hh: int = int(floor(hours_total)) % 24
	var mm: int = int(floor((hours_total - floor(hours_total)) * 60.0))
	var phase := "Night"
	if hours_total >= 5.0 and hours_total < 8.0:
		phase = "Dawn"
	elif hours_total >= 8.0 and hours_total < 17.0:
		phase = "Day"
	elif hours_total >= 17.0 and hours_total < 20.0:
		phase = "Dusk"
	return "%02d:%02d (%s)" % [hh, mm, phase]


func set_sun_azimuth(degrees: float) -> void:
	var snapped_deg: float = snappedf(clampf(degrees, -180.0, 180.0), 5.0)
	if is_equal_approx(snapped_deg, sky_sun_azimuth):
		return
	sky_sun_azimuth = snapped_deg
	_commit()


func sun_azimuth_name() -> String:
	var deg: int = roundi(sky_sun_azimuth)
	var rise_dir: float = wrapf(90.0 + sky_sun_azimuth, 0.0, 360.0)
	var cardinal := "E"
	if rise_dir >= 337.5 or rise_dir < 22.5:
		cardinal = "N"
	elif rise_dir < 67.5:
		cardinal = "NE"
	elif rise_dir < 112.5:
		cardinal = "E"
	elif rise_dir < 157.5:
		cardinal = "SE"
	elif rise_dir < 202.5:
		cardinal = "S"
	elif rise_dir < 247.5:
		cardinal = "SW"
	elif rise_dir < 292.5:
		cardinal = "W"
	else:
		cardinal = "NW"
	return "%+d° (%s)" % [deg, cardinal]


const _SLIDER_ACTIONS: Array[String] = [
	"render",
	"distance",
	"shadow_distance",
	"foliage_distance",
	"sky_time",
	"sky_sun_azimuth",
	"sky_speed",
	"sky_storm_power",
	"sky_fog_offset",
	"sky_falloff",
	"block_falloff",
	"sky_ambient",
	"min_cave_light",
	"pp_exposure",
	"pp_glow_intensity",
	"pp_grading_intensity",
	"pp_contrast",
	"pp_saturation",
	"pp_aerial_fog",
	"cloud_speed",
	"cloud_coverage",
	"lod1_extra",
	"lod2_extra",
	"lod3_extra",
	"lod4_extra",
	"volume",
	"music",
	"fps",
	"view_roll",
	"agents",
	"water_flow",
	"water_equalize",
	"water_budget",
	"water_mesh",
	"water_wave_detail",
	"water_wave_cap",
]


func is_slider_action(action: String) -> bool:
	return action in _SLIDER_ACTIONS


func _ratio_from_int_steps(steps: Array[int], current: int) -> float:
	if steps.size() <= 1:
		return 0.0
	var idx: int = _nearest_int_index(steps, current)
	return float(idx) / float(steps.size() - 1)


func _ratio_from_float_steps(steps: Array[float], current: float) -> float:
	if steps.size() <= 1:
		return 0.0
	var idx: int = _nearest_float_index(steps, current)
	return float(idx) / float(steps.size() - 1)


func _nearest_int_index(steps: Array[int], current: int) -> int:
	var best_idx: int = 0
	var best_diff: int = 2147483647
	for i in range(steps.size()):
		if steps[i] == current:
			return i
		var diff: int = absi(steps[i] - current)
		if diff < best_diff:
			best_diff = diff
			best_idx = i
	return best_idx


func _nearest_float_index(steps: Array[float], current: float) -> int:
	var best_idx: int = 0
	var best_diff: float = INF
	for i in range(steps.size()):
		var diff: float = absf(steps[i] - current)
		if diff < best_diff:
			best_diff = diff
			best_idx = i
	return best_idx


func _int_from_ratio(steps: Array[int], ratio: float) -> int:
	var idx: int = clampi(roundi(clampf(ratio, 0.0, 1.0) * float(steps.size() - 1)), 0, steps.size() - 1)
	return steps[idx]


func _float_from_ratio(steps: Array[float], ratio: float) -> float:
	var idx: int = clampi(roundi(clampf(ratio, 0.0, 1.0) * float(steps.size() - 1)), 0, steps.size() - 1)
	return steps[idx]


func _index_from_ratio(count: int, ratio: float) -> int:
	if count <= 1:
		return 0
	return clampi(roundi(clampf(ratio, 0.0, 1.0) * float(count - 1)), 0, count - 1)


func get_slider_ratio(action: String) -> float:
	match action:
		"render":
			return _ratio_from_float_steps(RENDER_SCALES, render_scale)
		"distance":
			return _ratio_from_int_steps(MESH_RADII, mesh_radius)
		"shadow_distance":
			return _ratio_from_float_steps(SHADOW_DISTANCES, shadow_distance)
		"foliage_distance":
			return _ratio_from_float_steps(FOLIAGE_SCALES, foliage_scale)
		"sky_time":
			if sky_time_of_day < 0.0:
				return 0.0
			return clampf(0.05 + sky_time_of_day * 0.95, 0.05, 1.0)
		"sky_sun_azimuth":
			return clampf((sky_sun_azimuth + 180.0) / 360.0, 0.0, 1.0)
		"sky_speed":
			return float(clampi(sky_speed_index, 0, SKY_SPEEDS.size() - 1)) / float(SKY_SPEEDS.size() - 1)
		"sky_storm_power":
			return float(clampi(storm_strength_index, 0, STORM_STRENGTHS.size() - 1)) / float(STORM_STRENGTHS.size() - 1)
		"sky_fog_offset":
			return _ratio_from_float_steps(FOG_OFFSETS, fog_distance_offset)
		"sky_falloff":
			return clampf((sky_falloff - 0.30) / 2.20, 0.0, 1.0)
		"block_falloff":
			return clampf((block_falloff - 0.30) / 2.20, 0.0, 1.0)
		"sky_ambient":
			return clampf(sky_ambient_strength / 1.0, 0.0, 1.0)
		"min_cave_light":
			return clampf(min_cave_ambient / 0.10, 0.0, 1.0)
		"pp_exposure":
			return clampf((pp_exposure - 0.50) / 1.50, 0.0, 1.0)
		"pp_glow_intensity":
			return clampf(pp_glow_intensity / 1.50, 0.0, 1.0)
		"pp_grading_intensity":
			return clampf(pp_grading_intensity, 0.0, 1.0)
		"pp_contrast":
			return clampf((pp_contrast - 0.70) / 0.80, 0.0, 1.0)
		"pp_saturation":
			return clampf(pp_saturation / 1.80, 0.0, 1.0)
		"pp_aerial_fog":
			return clampf(pp_aerial_fog, 0.0, 1.0)
		"cloud_speed":
			return float(clampi(cloud_speed_index, 0, CLOUD_SPEEDS.size() - 1)) / float(CLOUD_SPEEDS.size() - 1)
		"cloud_coverage":
			return float(clampi(cloud_coverage_index, 0, CLOUD_COVERAGES.size() - 1)) / float(CLOUD_COVERAGES.size() - 1)
		"lod1_extra":
			return _ratio_from_int_steps(LOD1_EXTRA_RADII, lod1_extra_chunks)
		"lod2_extra":
			return _ratio_from_int_steps(LOD2_EXTRA_RADII, lod2_extra_chunks)
		"lod3_extra":
			return _ratio_from_int_steps(LOD3_EXTRA_RADII, lod3_extra_chunks)
		"lod4_extra":
			return _ratio_from_int_steps(LOD4_EXTRA_RADII, lod4_extra_chunks)
		"volume":
			return clampf(master_volume, 0.0, 1.0)
		"music":
			return clampf(music_volume, 0.0, 1.0)
		"fps":
			return _ratio_from_int_steps(FPS_CAPS, max_fps)
		"view_roll":
			return float(clampi(view_roll_index, 0, VIEW_ROLLS.size() - 1)) / float(VIEW_ROLLS.size() - 1)
		"agents":
			return _ratio_from_int_steps(AGENT_CAPS, agent_cap)
		"water_flow":
			return _ratio_from_float_steps(WATER_FLOW_STEPS, water_flow_interval)
		"water_equalize":
			return _ratio_from_float_steps(WATER_EQUALIZE_STEPS, water_equalize_interval)
		"water_budget":
			return _ratio_from_int_steps(WATER_UPDATE_BUDGETS, water_update_budget)
		"water_mesh":
			return _ratio_from_float_steps(WATER_MESH_RATES, water_mesh_interval)
		"water_wave_detail":
			return _ratio_from_float_steps(WATER_WAVE_STEPS, water_wave_step)
		"water_wave_cap":
			return _ratio_from_int_steps(WATER_WAVE_SAMPLES, water_wave_samples)
		_:
			return -1.0


func set_slider_ratio(action: String, ratio: float) -> void:
	var r: float = clampf(ratio, 0.0, 1.0)
	match action:
		"render":
			var v := _float_from_ratio(RENDER_SCALES, r)
			if not is_equal_approx(v, render_scale):
				render_scale = v
				_commit()
		"distance":
			var v := _int_from_ratio(MESH_RADII, r)
			if v != mesh_radius:
				mesh_radius = v
				_commit()
		"shadow_distance":
			var v := _float_from_ratio(SHADOW_DISTANCES, r)
			if not is_equal_approx(v, shadow_distance):
				shadow_distance = v
				_commit()
		"foliage_distance":
			var v := _float_from_ratio(FOLIAGE_SCALES, r)
			if not is_equal_approx(v, foliage_scale):
				foliage_scale = v
				_commit()
		"sky_time":
			var new_tod: float = -1.0 if r <= 0.04 else snappedf(clampf((r - 0.05) / 0.95, 0.0, 0.995), 0.01)
			if not is_equal_approx(new_tod, sky_time_of_day):
				sky_time_of_day = new_tod
				sky_time_mode = 0 if new_tod < 0.0 else 5
				_commit()
		"sky_sun_azimuth":
			set_sun_azimuth(lerpf(-180.0, 180.0, r))
		"sky_speed":
			var idx := _index_from_ratio(SKY_SPEEDS.size(), r)
			if idx != sky_speed_index:
				sky_speed_index = idx
				_commit()
		"sky_storm_power":
			var idx := _index_from_ratio(STORM_STRENGTHS.size(), r)
			if idx != storm_strength_index:
				storm_strength_index = idx
				_commit()
		"sky_fog_offset":
			var v := _float_from_ratio(FOG_OFFSETS, r)
			if not is_equal_approx(v, fog_distance_offset):
				fog_distance_offset = v
				_commit()
		"sky_falloff":
			var v_sf: float = snappedf(lerpf(0.30, 2.50, r), 0.05)
			if not is_equal_approx(v_sf, sky_falloff):
				sky_falloff = v_sf
				_commit()
		"block_falloff":
			var v_bf: float = snappedf(lerpf(0.30, 2.50, r), 0.05)
			if not is_equal_approx(v_bf, block_falloff):
				block_falloff = v_bf
				_commit()
		"sky_ambient":
			var v_sa: float = snappedf(lerpf(0.0, 1.0, r), 0.02)
			if not is_equal_approx(v_sa, sky_ambient_strength):
				sky_ambient_strength = v_sa
				_commit()
		"min_cave_light":
			var v_mc: float = snappedf(lerpf(0.0, 0.10, r), 0.005)
			if not is_equal_approx(v_mc, min_cave_ambient):
				min_cave_ambient = v_mc
				_commit()
		"pp_exposure":
			var v_ex: float = snappedf(lerpf(0.50, 2.00, r), 0.05)
			if not is_equal_approx(v_ex, pp_exposure):
				pp_exposure = v_ex
				_commit()
		"pp_glow_intensity":
			var v_gi: float = snappedf(lerpf(0.0, 1.50, r), 0.05)
			if not is_equal_approx(v_gi, pp_glow_intensity):
				pp_glow_intensity = v_gi
				_commit()
		"pp_grading_intensity":
			var v_gr: float = snappedf(lerpf(0.0, 1.0, r), 0.05)
			if not is_equal_approx(v_gr, pp_grading_intensity):
				pp_grading_intensity = v_gr
				_commit()
		"pp_contrast":
			var v_co: float = snappedf(lerpf(0.70, 1.50, r), 0.01)
			if not is_equal_approx(v_co, pp_contrast):
				pp_contrast = v_co
				_commit()
		"pp_saturation":
			var v_st: float = snappedf(lerpf(0.0, 1.80, r), 0.01)
			if not is_equal_approx(v_st, pp_saturation):
				pp_saturation = v_st
				_commit()
		"pp_aerial_fog":
			var v_af: float = snappedf(lerpf(0.0, 1.0, r), 0.05)
			if not is_equal_approx(v_af, pp_aerial_fog):
				pp_aerial_fog = v_af
				_commit()
		"cloud_speed":
			var idx := _index_from_ratio(CLOUD_SPEEDS.size(), r)
			if idx != cloud_speed_index:
				cloud_speed_index = idx
				_commit()
		"cloud_coverage":
			var idx := _index_from_ratio(CLOUD_COVERAGES.size(), r)
			if idx != cloud_coverage_index:
				cloud_coverage_index = idx
				_commit()
		"lod1_extra":
			var v := _int_from_ratio(LOD1_EXTRA_RADII, r)
			if v != lod1_extra_chunks:
				lod1_extra_chunks = v
				_commit()
		"lod2_extra":
			var v := _int_from_ratio(LOD2_EXTRA_RADII, r)
			if v != lod2_extra_chunks:
				lod2_extra_chunks = v
				_commit()
		"lod3_extra":
			var v := _int_from_ratio(LOD3_EXTRA_RADII, r)
			if v != lod3_extra_chunks:
				lod3_extra_chunks = v
				_commit()
		"lod4_extra":
			var v := _int_from_ratio(LOD4_EXTRA_RADII, r)
			if v != lod4_extra_chunks:
				lod4_extra_chunks = v
				_commit()
		"volume":
			var v: float = snappedf(r, 0.05)
			if not is_equal_approx(v, master_volume):
				master_volume = v
				_commit()
		"music":
			var v: float = snappedf(r, 0.05)
			if not is_equal_approx(v, music_volume):
				music_volume = v
				_commit()
		"fps":
			var v := _int_from_ratio(FPS_CAPS, r)
			if v != max_fps:
				max_fps = v
				_commit()
		"view_roll":
			var idx := _index_from_ratio(VIEW_ROLLS.size(), r)
			if idx != view_roll_index:
				view_roll_index = idx
				_commit()
		"agents":
			var v := _int_from_ratio(AGENT_CAPS, r)
			if v != agent_cap:
				agent_cap = v
				_commit()
		"water_flow":
			var v := _float_from_ratio(WATER_FLOW_STEPS, r)
			if not is_equal_approx(v, water_flow_interval):
				water_flow_interval = v
				_commit()
		"water_equalize":
			var v := _float_from_ratio(WATER_EQUALIZE_STEPS, r)
			if not is_equal_approx(v, water_equalize_interval):
				water_equalize_interval = v
				_commit()
		"water_budget":
			var v := _int_from_ratio(WATER_UPDATE_BUDGETS, r)
			if v != water_update_budget:
				water_update_budget = v
				_commit()
		"water_mesh":
			var v := _float_from_ratio(WATER_MESH_RATES, r)
			if not is_equal_approx(v, water_mesh_interval):
				water_mesh_interval = v
				_commit()
		"water_wave_detail":
			var v := _float_from_ratio(WATER_WAVE_STEPS, r)
			if not is_equal_approx(v, water_wave_step):
				water_wave_step = v
				_commit()
		"water_wave_cap":
			var v := _int_from_ratio(WATER_WAVE_SAMPLES, r)
			if v != water_wave_samples:
				water_wave_samples = v
				_commit()


func sun_disc_name() -> String:
	return "On" if sun_visible else "Off"


func moon_disc_name() -> String:
	return "On" if moon_visible else "Off"


func rainbows_name() -> String:
	return "On" if rainbows else "Off"


func storm_flashes_name() -> String:
	return "On" if storm_flashes else "Off"


func fog_name() -> String:
	return "On" if fog_enabled else "Off"


func storm_strength_name() -> String:
	return STORM_STRENGTH_NAMES[
		clampi(storm_strength_index, 0, STORM_STRENGTH_NAMES.size() - 1)
	]


func sky_speed_name() -> String:
	return "%.1fx" % SKY_SPEEDS[
		clampi(sky_speed_index, 0, SKY_SPEEDS.size() - 1)
	]


func cloud_speed_name() -> String:
	return "%.2fx" % CLOUD_SPEEDS[
		clampi(cloud_speed_index, 0, CLOUD_SPEEDS.size() - 1)
	]


func cloud_coverage_name() -> String:
	return "%d%%" % roundi(
		100.0 * CLOUD_COVERAGES[
			clampi(cloud_coverage_index, 0, CLOUD_COVERAGES.size() - 1)
		]
	)


func water_name() -> String:
	return "On" if water_effects else "Off"


func water_flow_name() -> String:
	return "%.2f s" % water_flow_interval


func water_equalize_name() -> String:
	return "%.2f s" % water_equalize_interval


func water_budget_name() -> String:
	return str(water_update_budget)


func water_mesh_rate_name() -> String:
	return "%d Hz" % roundi(1.0 / maxf(water_mesh_interval, 0.001))


func water_wave_detail_name() -> String:
	return "%.2f m" % water_wave_step


func water_wave_cap_name() -> String:
	return str(water_wave_samples)


func water_waves_name() -> String:
	return "On" if water_waves else "Off"


func water_splashes_name() -> String:
	return "On" if water_splashes else "Off"


func water_surface_particles_name() -> String:
	return "On" if water_surface_particles else "Off"


func water_wake_name() -> String:
	return "Vivid" if water_wake_style == 1 else "Soft"


func lod_enabled_name() -> String:
	return "On" if lod_enabled else "Off"


func lod1_extra_name() -> String:
	return "+%d chunks" % lod1_extra_chunks


func lod2_extra_name() -> String:
	return "Off" if lod2_extra_chunks <= 0 else "+%d chunks" % lod2_extra_chunks


func lod3_extra_name() -> String:
	return "Off" if lod3_extra_chunks <= 0 else "+%d chunks" % lod3_extra_chunks


func lod4_extra_name() -> String:
	return "Off" if lod4_extra_chunks <= 0 else "+%d chunks" % lod4_extra_chunks


func lod1_shadows_name() -> String:
	return "On" if lod1_cast_shadows else "Off"


func lod2_shadows_name() -> String:
	return "On" if lod2_cast_shadows else "Off"


func save_settings() -> void:
	var config := ConfigFile.new()
	config.set_value("preset", "quality", quality)
	config.set_value("graphics", "render_scale", render_scale)
	config.set_value("graphics", "shadows", shadows)
	config.set_value("graphics", "shadow_distance", shadow_distance)
	config.set_value("graphics", "ambient_occlusion", ambient_occlusion)
	config.set_value("graphics", "voxel_lighting", voxel_lighting)
	config.set_value("graphics", "smooth_lighting", smooth_lighting)
	config.set_value("graphics", "sky_falloff", sky_falloff)
	config.set_value("graphics", "block_falloff", block_falloff)
	config.set_value("graphics", "sky_ambient_strength", sky_ambient_strength)
	config.set_value("graphics", "min_cave_ambient", min_cave_ambient)
	config.set_value("post_process", "tonemap_mode", pp_tonemap_mode)
	config.set_value("post_process", "exposure", pp_exposure)
	config.set_value("post_process", "glow_enabled", pp_glow_enabled)
	config.set_value("post_process", "glow_intensity", pp_glow_intensity)
	config.set_value("post_process", "adjustments_enabled", pp_adjustments_enabled)
	config.set_value("post_process", "grading_intensity", pp_grading_intensity)
	config.set_value("post_process", "contrast", pp_contrast)
	config.set_value("post_process", "saturation", pp_saturation)
	config.set_value("post_process", "aerial_fog", pp_aerial_fog)
	config.set_value("graphics", "foliage_scale", foliage_scale)
	config.set_value("graphics", "mesh_radius", mesh_radius)
	config.set_value("graphics", "load_radius", load_radius)
	config.set_value("graphics", "nav_radius", nav_radius)
	config.set_value("graphics", "clouds", clouds)
	config.set_value("graphics", "water_effects", water_effects)
	config.set_value("fire", "embers", fire_embers_enabled)
	config.set_value("fire", "glow", fire_glow_enabled)
	config.set_value("fire", "lights", fire_lights_enabled)
	config.set_value("lod", "enabled", lod_enabled)
	config.set_value("lod", "lod1_extra", lod1_extra_chunks)
	config.set_value("lod", "lod2_extra", lod2_extra_chunks)
	config.set_value("lod", "lod3_extra", lod3_extra_chunks)
	config.set_value("lod", "lod4_extra", lod4_extra_chunks)
	config.set_value("lod", "lod1_shadows", lod1_cast_shadows)
	config.set_value("lod", "lod2_shadows", lod2_cast_shadows)
	# Client-side fog optimization settings stay global; artistic sky/weather
	# settings are stored per-world in SaveManager manifests.
	config.set_value("sky", "fog_offset", fog_distance_offset)
	config.set_value("sky", "fog_anchor", fog_anchor_mode)
	config.set_value("water", "flow_interval", water_flow_interval)
	config.set_value("water", "equalize_interval", water_equalize_interval)
	config.set_value("water", "update_budget", water_update_budget)
	config.set_value("water", "mesh_interval", water_mesh_interval)
	config.set_value("water", "waves", water_waves)
	config.set_value("water", "wave_step", water_wave_step)
	config.set_value("water", "wave_samples", water_wave_samples)
	config.set_value("water", "wake_style", water_wake_style)
	config.set_value("water", "splashes", water_splashes)
	config.set_value("water", "surface_particles", water_surface_particles)
	config.set_value("audio", "master_volume", master_volume)
	config.set_value("audio", "music_volume", music_volume)
	config.set_value("audio", "acoustic_quality", acoustic_quality)
	config.set_value("structure", "stability", stability_enabled)
	config.set_value("structure", "overhang_support", overhang_support_enabled)
	config.set_value("structure", "collapse_enabled", collapse_enabled)
	config.set_value("structure", "collapse_style", collapse_style)
	config.set_value("structure", "auto_dock", auto_dock_sublevels)
	config.set_value("structure", "sublevel_stability", sublevel_stability)
	config.set_value(
		"structure",
		"sublevel_contact_damage",
		sublevel_contact_damage
	)
	config.set_value(
		"structure",
		"sublevel_contact_damage_scale",
		sublevel_contact_damage_scale
	)
	config.set_value(
		"structure",
		"sublevel_collision_destruction",
		sublevel_collision_destruction
	)
	config.set_value(
		"structure",
		"sublevel_collision_destruction_radius",
		sublevel_collision_destruction_radius
	)
	config.set_value("structure", "sublevel_fire", sublevel_fire)
	config.set_value("structure", "debug", stability_debug)
	config.set_value("system", "agent_cap", agent_cap)
	config.set_value("system", "max_fps", max_fps)
	config.set_value("camera", "view_roll", view_roll_index)
	config.save(CONFIG_PATH)


func load_settings() -> void:
	var config := ConfigFile.new()
	if config.load(CONFIG_PATH) != OK:
		apply_preset(1, false)
		return

	quality = int(config.get_value("preset", "quality", 1))
	var has_water_settings := config.has_section_key("water", "flow_interval")
	render_scale = float(config.get_value("graphics", "render_scale", 0.8))
	shadows = bool(config.get_value("graphics", "shadows", true))
	shadow_distance = float(config.get_value("graphics", "shadow_distance", 60.0))
	ambient_occlusion = bool(config.get_value("graphics", "ambient_occlusion", false))
	voxel_lighting = bool(config.get_value("graphics", "voxel_lighting", true))
	smooth_lighting = bool(config.get_value("graphics", "smooth_lighting", true))
	sky_falloff = clampf(float(config.get_value("graphics", "sky_falloff", 0.55)), 0.30, 2.50)
	block_falloff = clampf(float(config.get_value("graphics", "block_falloff", 0.85)), 0.30, 2.50)
	sky_ambient_strength = clampf(float(config.get_value("graphics", "sky_ambient_strength", 0.42)), 0.0, 1.0)
	min_cave_ambient = clampf(float(config.get_value("graphics", "min_cave_ambient", 0.0)), 0.0, 0.10)
	pp_tonemap_mode = clampi(int(config.get_value("post_process", "tonemap_mode", Environment.TONE_MAPPER_AGX)), 0, TONEMAP_NAMES.size() - 1)
	pp_exposure = clampf(float(config.get_value("post_process", "exposure", 1.0)), 0.50, 2.00)
	pp_glow_enabled = bool(config.get_value("post_process", "glow_enabled", true))
	pp_glow_intensity = clampf(float(config.get_value("post_process", "glow_intensity", 0.35)), 0.0, 1.50)
	pp_adjustments_enabled = bool(config.get_value("post_process", "adjustments_enabled", true))
	pp_grading_intensity = clampf(float(config.get_value("post_process", "grading_intensity", 1.0)), 0.0, 1.0)
	pp_contrast = clampf(float(config.get_value("post_process", "contrast", 1.06)), 0.70, 1.50)
	pp_saturation = clampf(float(config.get_value("post_process", "saturation", 1.01)), 0.0, 1.80)
	pp_aerial_fog = clampf(float(config.get_value("post_process", "aerial_fog", 0.50)), 0.0, 1.0)
	foliage_scale = float(config.get_value("graphics", "foliage_scale", 1.0))
	mesh_radius = int(config.get_value("graphics", "mesh_radius", 8))
	load_radius = int(config.get_value("graphics", "load_radius", 20))
	nav_radius = int(config.get_value("graphics", "nav_radius", 4))
	clouds = bool(config.get_value("graphics", "clouds", true))
	water_effects = bool(config.get_value("graphics", "water_effects", true))
	fire_embers_enabled = bool(config.get_value("fire", "embers", true))
	fire_glow_enabled = bool(config.get_value("fire", "glow", true))
	fire_lights_enabled = bool(config.get_value("fire", "lights", true))
	lod_enabled = bool(config.get_value("lod", "enabled", false))
	lod1_extra_chunks = maxi(0, int(config.get_value("lod", "lod1_extra", 6)))
	lod2_extra_chunks = maxi(0, int(config.get_value("lod", "lod2_extra", 10)))
	lod3_extra_chunks = maxi(0, int(config.get_value("lod", "lod3_extra", 16)))
	lod4_extra_chunks = maxi(0, int(config.get_value("lod", "lod4_extra", 0)))
	lod1_cast_shadows = bool(config.get_value("lod", "lod1_shadows", true))
	lod2_cast_shadows = bool(config.get_value("lod", "lod2_shadows", false))
	fog_distance_offset = float(
		config.get_value("sky", "fog_offset", 16.0)
	)
	fog_anchor_mode = clampi(
		int(config.get_value("sky", "fog_anchor", 0)),
		0,
		FOG_ANCHOR_NAMES.size() - 1
	)
	water_flow_interval = float(config.get_value("water", "flow_interval", water_flow_interval))
	water_equalize_interval = float(config.get_value("water", "equalize_interval", water_equalize_interval))
	water_update_budget = int(config.get_value("water", "update_budget", water_update_budget))
	water_mesh_interval = float(config.get_value("water", "mesh_interval", water_mesh_interval))
	water_waves = bool(config.get_value("water", "waves", water_waves))
	water_wave_step = float(config.get_value("water", "wave_step", water_wave_step))
	water_wave_samples = int(config.get_value("water", "wave_samples", water_wave_samples))
	water_wake_style = int(config.get_value("water", "wake_style", water_wake_style))
	water_splashes = bool(config.get_value("water", "splashes", water_splashes))
	water_surface_particles = bool(config.get_value("water", "surface_particles", water_surface_particles))

	if not has_water_settings:
		_apply_water_preset(quality)
	master_volume = float(config.get_value("audio", "master_volume", 0.8))
	music_volume = float(config.get_value("audio", "music_volume", 0.75))
	acoustic_quality = clampi(
		int(config.get_value("audio", "acoustic_quality", 2)),
		0,
		ACOUSTIC_QUALITY_NAMES.size() - 1
	)
	stability_enabled = bool(
		config.get_value("structure", "stability", stability_enabled)
	)
	overhang_support_enabled = bool(
		config.get_value("structure", "overhang_support", overhang_support_enabled)
	)
	if config.has_section_key("structure", "collapse_enabled"):
		collapse_enabled = bool(
			config.get_value("structure", "collapse_enabled", collapse_enabled)
		)
		collapse_style = clampi(
			int(config.get_value("structure", "collapse_style", collapse_style)),
			0,
			COLLAPSE_STYLES.size() - 1
		)
	elif config.has_section_key("structure", "physics_level"):
		# Legacy three-tier setting: 0 off, 1 remove, 2 rigid.
		var legacy := clampi(
			int(config.get_value("structure", "physics_level", 0)),
			0,
			2
		)
		collapse_enabled = legacy > 0
		collapse_style = 2 if legacy >= 2 else (0 if legacy == 1 else 1)
	stability_debug = bool(
		config.get_value("structure", "debug", stability_debug)
	)
	auto_dock_sublevels = bool(
		config.get_value("structure", "auto_dock", auto_dock_sublevels)
	)
	sublevel_stability = bool(
		config.get_value("structure", "sublevel_stability", sublevel_stability)
	)
	sublevel_contact_damage = bool(
		config.get_value(
			"structure",
			"sublevel_contact_damage",
			sublevel_contact_damage
		)
	)
	sublevel_contact_damage_scale = float(
		config.get_value(
			"structure",
			"sublevel_contact_damage_scale",
			sublevel_contact_damage_scale
		)
	)
	sublevel_collision_destruction = bool(
		config.get_value(
			"structure",
			"sublevel_collision_destruction",
			sublevel_collision_destruction
		)
	)
	sublevel_collision_destruction_radius = float(
		config.get_value(
			"structure",
			"sublevel_collision_destruction_radius",
			sublevel_collision_destruction_radius
		)
	)
	sublevel_fire = bool(
		config.get_value("structure", "sublevel_fire", sublevel_fire)
	)
	agent_cap = int(config.get_value("system", "agent_cap", 120))
	max_fps = int(config.get_value("system", "max_fps", 60))
	view_roll_index = int(config.get_value("camera", "view_roll", 1))


func _commit() -> void:
	save_settings()
	apply_all()


func _next_float(values: Array[float], current: float) -> float:
	for index in values.size():
		if is_equal_approx(values[index], current):
			return values[(index + 1) % values.size()]
	return values[0]


func _next_int(values: Array[int], current: int) -> int:
	for index in values.size():
		if values[index] == current:
			return values[(index + 1) % values.size()]
	return values[0]
