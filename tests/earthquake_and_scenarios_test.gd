extends SceneTree

## End-to-end verification for Hazard hardening, EarthquakeSystem,
## HazardEventScheduler, and ScenariosPanel.
##
##   godot --headless --path . --script res://tests/earthquake_and_scenarios_test.gd

const GRID = preload("res://scripts/gridmap.gd")
const HAZARD = preload("res://scripts/world/hazard_world.gd")
const WATER = preload("res://scripts/world/water_world.gd")
const WORLD_FIRE = preload("res://scripts/world/world_fire.gd")
const EARTHQUAKE = preload("res://scripts/world/earthquake_system.gd")
const SEISMIC_PROFILE = preload("res://scripts/world/seismic_profile.gd")
const SCHEDULER = preload("res://scripts/world/hazard_event_scheduler.gd")
const SCENARIOS_PANEL_SCENE = preload("res://scenes/inventory/ScenariosPanel.tscn")

const ITEM_BEDROCK := 0
const ITEM_DIRT := 1
const ITEM_WINDOW := 2
const ITEM_CONCRETE := 3

var _checks: int = 0
var _failures: int = 0


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	print("=== earthquake_and_scenarios ===")
	_test_fair_nav_sync_and_impassable_penalty()
	_test_gas_ignition_by_fire()
	_test_seismic_profile_and_filters()
	_test_earthquake_waveform_and_tiered_damage()
	_test_scheduler_and_persistence()
	_test_scenarios_panel_scene()
	await process_frame
	_finish()


func _make_library() -> MeshLibrary:
	var lib := MeshLibrary.new()
	var box := BoxMesh.new()
	box.size = Vector3.ONE
	var shape := BoxShape3D.new()
	shape.size = Vector3.ONE

	var defs := [
		[ITEM_BEDROCK, "Auto_bedrock"],
		[ITEM_DIRT, "Auto_dirt_test"],
		[ITEM_WINDOW, "Auto_window_test"],
		[ITEM_CONCRETE, "Auto_concrete_test"],
	]
	for d: Array in defs:
		var id := int(d[0])
		lib.create_item(id)
		lib.set_item_name(id, String(d[1]))
		lib.set_item_mesh(id, box)
		lib.set_item_shapes(id, [shape, Transform3D.IDENTITY])
	return lib


func _make_world() -> Dictionary:
	var holder := Node3D.new()
	root.add_child(holder)
	current_scene = holder

	var grid := GRID.new()
	grid.name = "EqTestGrid"
	grid.sync_settings_on_ready = false
	grid.mesh_library = _make_library()
	grid.cell_size = Vector3.ONE
	grid.enable_greedy_meshing = false
	grid.enable_flow_fields = false
	grid.auto_generate_stairs = false
	grid.wall_force_enabled = false
	holder.add_child(grid)
	grid.add_to_group("grid_map")

	var hw := HAZARD.new()
	hw.name = "HazardWorld"
	holder.add_child(hw)

	var ww := WATER.new()
	ww.name = "WaterWorld"
	ww.cell_size = 1.0
	ww.splash_particles_enabled = false
	holder.add_child(ww)

	return {"holder": holder, "grid": grid, "hw": hw, "ww": ww}


func _free_world(w: Dictionary) -> void:
	current_scene = null
	var holder: Node = w.get("holder")
	if holder != null and is_instance_valid(holder):
		holder.free()


func _test_fair_nav_sync_and_impassable_penalty() -> void:
	var w := _make_world()
	var grid: NavGridMap = w["grid"]
	var hw: HazardWorld = w["hw"]

	for x in range(0, 6):
		grid.place_block(Vector3i(x, 0, 0), ITEM_CONCRETE, 0)
	grid.initialize_navigation()

	# Inject gas WITHOUT OptimizerBridge present.
	hw.add_gas(Vector3(2.5, 1.5, 0.5), 1.5, 1.2)
	var synced_map := grid.get_hazard_map()
	_expect(
		"auto_sync pushes hazard map to NavGridMap without OptimizerBridge",
		not synced_map.is_empty(),
		str(synced_map)
	)
	_expect(
		"impassable penalty is steeper than soft penalty max",
		grid.hazard_impassable_penalty > grid.hazard_cost_penalty_max * 2.0
	)
	_expect(
		"weight scale spikes at impassable threshold",
		grid.call("_point_weight_scale", Vector3i(2, 0, 0)) >= grid.hazard_impassable_penalty * 0.9
	)

	hw.clear_all()
	_expect("clear_all clears auto-synced nav hazard cells", grid.get_hazard_map().is_empty())
	_free_world(w)


func _test_gas_ignition_by_fire() -> void:
	var w := _make_world()
	var grid: NavGridMap = w["grid"]
	var hw: HazardWorld = w["hw"]

	grid.place_block(Vector3i(2, 0, 2), ITEM_CONCRETE, 0)
	var wf := WORLD_FIRE.new()
	wf.name = "WorldFire"
	w["holder"].add_child(wf)
	wf.setup(grid)
	wf.ignite_cell(Vector3i(2, 0, 2))
	var wf_pos := grid.to_global(grid.map_to_local(Vector3i(2, 0, 2)))
	var air_pos := wf_pos + Vector3.UP * 1.0
	hw.add_gas(air_pos, 1.2, 1.5)
	_expect("gas injected above burning cell", hw.sample_gas(air_pos) >= 0.25, "gas=%.3f" % hw.sample_gas(air_pos))

	hw.call("_check_gas_ignition")
	_expect("fire + gas ignition consumes nearby gas", hw.sample_gas(air_pos) < 0.05, "gas=%.3f" % hw.sample_gas(air_pos))
	_free_world(w)


func _test_seismic_profile_and_filters() -> void:
	var p: Resource = SEISMIC_PROFILE.from_preset("MMI_VIII_SEVERE")
	_expect("MMI_VIII preset loads expected PGA", is_equal_approx(float(p.get("pga_g")), 0.60))
	var d: Dictionary = p.call("to_dict")
	var p2: Resource = SEISMIC_PROFILE.from_dict(d)
	_expect("SeismicProfile round-trips through dict", is_equal_approx(float(p2.get("pga_g")), float(p.get("pga_g"))) and bool(p2.get("filter_bedrock")) == bool(p.get("filter_bedrock")))

	var eq := EARTHQUAKE.new()
	root.add_child(eq)
	eq.set("_profile", p)
	_expect("filter_bedrock rejects bedrock", not bool(eq.call("_passes_block_filters", "Auto_bedrock")))
	_expect("filter_natural_ground rejects dirt", not bool(eq.call("_passes_block_filters", "Auto_dirt_test")))
	_expect("filters accept concrete", bool(eq.call("_passes_block_filters", "Auto_concrete_test")))
	_expect("filters accept window", bool(eq.call("_passes_block_filters", "Auto_window_test")))

	p.filter_natural_ground = false
	_expect("disabling filter_natural_ground allows dirt", bool(eq.call("_passes_block_filters", "Auto_dirt_test")))
	p.filter_bedrock = false
	_expect("disabling filter_bedrock allows bedrock", bool(eq.call("_passes_block_filters", "Auto_bedrock")))
	eq.free()


func _test_earthquake_waveform_and_tiered_damage() -> void:
	var w := _make_world()
	var grid: NavGridMap = w["grid"]
	var eq := EARTHQUAKE.new()
	eq.name = "EarthquakeSystem"
	w["holder"].add_child(eq)

	# Build a small column with bedrock, window, and concrete.
	grid.place_block(Vector3i(0, 0, 0), ITEM_BEDROCK, 0)
	grid.place_block(Vector3i(0, 1, 0), ITEM_DIRT, 0)
	grid.place_block(Vector3i(0, 2, 0), ITEM_WINDOW, 0)
	grid.place_block(Vector3i(1, 2, 0), ITEM_CONCRETE, 0)

	var profile := SEISMIC_PROFILE.from_preset("MMI_VIII_SEVERE")
	profile.p_wave_duration_s = 0.5
	profile.strong_motion_duration_s = 2.0
	profile.coda_duration_s = 0.5
	profile.aftershock_count = 0
	profile.damage_multiplier = 4.0
	eq.trigger_quake(profile)

	_expect("quake starts in p_wave phase", eq.get_phase() == "p_wave")
	_expect("candidate filter skips bedrock and dirt", eq.get("_candidates").size() == 2)

	# Advance into strong motion and verify deterministic damage hits fragile window first.
	for _i in 20:
		eq.call("_physics_process", 0.1)
	_expect("quake transitions into s_wave", eq.get_phase() == "s_wave" or eq.get_phase() == "coda")
	_expect("peak PGA tracked", float(eq.get_stats().get("peak_pga_g", 0.0)) > 0.15)
	_expect("fragile window shatters under strong motion", grid.get_block_item(Vector3i(0, 2, 0)) < 0)

	# Run to completion.
	for _i in 30:
		eq.call("_physics_process", 0.1)
	_expect("quake returns to idle after coda", eq.get_phase() == "idle" and not eq.is_shaking())

	_free_world(w)


func _test_scheduler_and_persistence() -> void:
	var w := _make_world()
	var sched := SCHEDULER.new()
	sched.name = "HazardEventScheduler"
	w["holder"].add_child(sched)

	var fired_types: Array[String] = []
	sched.event_triggered.connect(func(ev: Dictionary, _t: float):
		fired_types.append(String(ev.get("type", "")))
	)

	var id1 := sched.add_event({
		"type": "gas",
		"trigger_time_s": 1.0,
		"position": [1.5, 1.5, 1.5],
		"params": {"amount": 1.2, "radius": 2.0, "buoyancy": -0.55},
	})
	_expect("scheduler returns event id", not id1.is_empty())
	_expect("scheduler stores event", sched.get_schedule().size() == 1)

	# Save and reload round-trip.
	_expect("scheduler saves scenario json", sched.save_scenario_file("_test_hazard_scenario"))
	sched.clear_schedule()
	_expect("scheduler cleared", sched.get_schedule().is_empty())
	_expect("scheduler loads scenario json", sched.load_scenario_file("_test_hazard_scenario"))
	_expect("scheduler restored event", sched.get_schedule().size() == 1)

	# Trigger immediate event.
	sched.trigger_event_now(sched.get_schedule()[0])
	_expect("immediate trigger emits signal", fired_types.has("gas"))
	var hw: HazardWorld = w["hw"]
	var g_val := hw.sample_gas(Vector3(1.5, 1.5, 1.5))
	_expect("immediate gas event populates HazardWorld", g_val > 0.0, "gas=%.3f cells=%s" % [g_val, str(hw.get_gas_cells())])

	# Clean up test file.
	var p := ProjectSettings.globalize_path(SCHEDULER.SCENARIOS_DIR.path_join("_test_hazard_scenario.json"))
	if FileAccess.file_exists(p):
		DirAccess.remove_absolute(p)

	_free_world(w)


func _test_scenarios_panel_scene() -> void:
	var panel := SCENARIOS_PANEL_SCENE.instantiate()
	_expect("ScenariosPanel.tscn instantiates", panel != null)
	if panel != null:
		root.add_child(panel)
		panel.call("_sync_from_state")
		_expect("ScenariosPanel exposes bedrock filter", panel.get("_eq_filter_bedrock") != null)
		_expect("ScenariosPanel exposes natural ground filter", panel.get("_eq_filter_natural") != null)
		_expect("ScenariosPanel exposes low reach filter", panel.get("_eq_filter_low_reach") != null)
		panel.free()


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
