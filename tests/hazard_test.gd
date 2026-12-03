extends SceneTree

## Wall-awareness for the smoke/gas hazard CA and the water height field.
## Run with:
##   godot --headless --path . --script res://tests/hazard_test.gd

const GRID = preload("res://scripts/gridmap.gd")
const HAZARD = preload("res://scripts/world/hazard_world.gd")
const WATER = preload("res://scripts/world/water_world.gd")
const WORLD_FIRE = preload("res://scripts/world/world_fire.gd")
const SUBLEVEL_MANAGER = preload("res://scripts/world/sub_level_manager.gd")
const SOLID := 0
const PLANKS := 1

var _checks: int = 0
var _failures: int = 0
var _grid: NavGridMap
var _hazard: HazardWorld
var _water: WaterWorld


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	print("=== hazards ===")
	_test_gas_and_smoke()
	_test_buoyancy()
	_test_water()
	_test_world_and_sublevel_fire_heat()
	_test_nav_hazard_map_and_detour()
	_test_objective_and_safety_mode()
	await process_frame
	await process_frame
	_finish()


func _test_gas_and_smoke() -> void:
	_begin()

	# A wall directly east of the gas cell and a ceiling above the smoke cell.
	_grid.place_block(Vector3i(1, 2, 0), SOLID, 0)
	_grid.place_block(Vector3i(0, 3, 0), SOLID, 0)

	_hazard.add_gas(Vector3(0.5, 2.5, 0.5), 1.0, 0.35)
	_hazard.call("_step_gas", 0.2)
	_expect(
		"gas: does not enter the wall cell",
		_hazard.sample_gas(Vector3(1.5, 2.5, 0.5)) == 0.0
	)
	_expect(
		"gas: does not diffuse through the wall",
		_hazard.sample_gas(Vector3(2.5, 2.5, 0.5)) == 0.0
	)
	_expect(
		"gas: source-side awareness remains",
		_hazard.is_air_at(Vector3(0.5, 2.5, 0.5))
	)
	_expect(
		"gas: wall cell is solid to the field",
		not _hazard.is_air_at(Vector3(1.5, 2.5, 0.5))
	)

	_hazard.clear_gas()
	_hazard.add_gas(Vector3(1.5, 2.5, 0.5), 1.0, 0.1)
	_expect(
		"gas: cannot be injected inside a wall",
		_hazard.get_gas_cells().is_empty()
	)

	_hazard.add_smoke(Vector3(0.5, 2.5, 0.5), 1.0, 0.35)
	_hazard.call("_step_smoke", 0.2)
	_expect(
		"smoke: cannot rise through a ceiling",
		_hazard.sample_smoke(Vector3(0.5, 3.5, 0.5)) == 0.0
	)
	_expect(
		"smoke: remains below the ceiling",
		_hazard.sample_smoke(Vector3(0.5, 2.5, 0.5)) > 0.0
	)

	_free_all()


func _test_buoyancy() -> void:
	_begin()

	# LPG (propane/butane) is heavier than air: it must sink by default.
	_hazard.add_gas(Vector3(0.5, 2.5, 0.5), 1.0, 0.1)
	_hazard.call("_step_gas", 0.2)
	var lpg_below: float = _hazard.sample_gas(Vector3(0.5, 1.5, 0.5))
	var lpg_above: float = _hazard.sample_gas(Vector3(0.5, 3.5, 0.5))
	_expect(
		"buoyancy: LPG sinks by default",
		lpg_below > lpg_above,
		"below=%.5f above=%.5f" % [lpg_below, lpg_above]
	)

	# Methane / natural gas is lighter than air: an experiment can flip it.
	_hazard.clear_gas()
	_hazard.set_gas_buoyancy(HazardWorld.METHANE_BUOYANCY)
	_hazard.add_gas(Vector3(0.5, 2.5, 0.5), 1.0, 0.1)
	_hazard.call("_step_gas", 0.2)
	var methane_below: float = _hazard.sample_gas(Vector3(0.5, 1.5, 0.5))
	var methane_above: float = _hazard.sample_gas(Vector3(0.5, 3.5, 0.5))
	_expect(
		"buoyancy: configured methane rises",
		methane_above > methane_below,
		"below=%.5f above=%.5f" % [methane_below, methane_above]
	)

	# Hot smoke rises by default and can be made heavy/cold.
	_hazard.add_smoke(Vector3(0.5, 2.5, 0.5), 1.0, 0.1)
	_hazard.call("_step_smoke", 0.2)
	var smoke_below: float = _hazard.sample_smoke(Vector3(0.5, 1.5, 0.5))
	var smoke_above: float = _hazard.sample_smoke(Vector3(0.5, 3.5, 0.5))
	_expect(
		"buoyancy: hot smoke rises by default",
		smoke_above > smoke_below,
		"below=%.5f above=%.5f" % [smoke_below, smoke_above]
	)

	_hazard.clear_smoke()
	_hazard.set_smoke_buoyancy(-HazardWorld.HOT_SMOKE_BUOYANCY)
	_hazard.add_smoke(Vector3(0.5, 2.5, 0.5), 1.0, 0.1)
	_hazard.call("_step_smoke", 0.2)
	var cold_below: float = _hazard.sample_smoke(Vector3(0.5, 1.5, 0.5))
	var cold_above: float = _hazard.sample_smoke(Vector3(0.5, 3.5, 0.5))
	_expect(
		"buoyancy: negative smoke buoyancy sinks",
		cold_below > cold_above,
		"below=%.5f above=%.5f" % [cold_below, cold_above]
	)
	_expect(
		"buoyancy: controls are reported",
		_hazard.get_buoyancy().has("gas") and _hazard.get_buoyancy().has("smoke")
	)

	_free_all()


func _test_water() -> void:
	_begin()

	# Floor channel with a full-height wall across it and basin rims so 3D water
	# does not pour off the open platform edges.
	for x in 6:
		for z in range(-2, 3):
			_grid.place_block(Vector3i(x, 0, z), SOLID, 0)
	for x in 2:
		_grid.place_block(Vector3i(x, 1, -3), SOLID, 0)
		_grid.place_block(Vector3i(x, 1, 3), SOLID, 0)
	for z in range(-2, 3):
		_grid.place_block(Vector3i(-1, 1, z), SOLID, 0)
	for y in range(1, 5):
		for z in range(-2, 3):
			_grid.place_block(Vector3i(2, y, z), SOLID, 0)

	_water.add_water_height(Vector3(0.5, 1.5, 0.5), 1.6, 1.0)
	for _step in 40:
		_water.call("_step_all", 0.1)

	var wet_source := _water.sample_water(Vector3(0.5, 1.1, 0.5))
	var wall_sample := _water.sample_water(Vector3(2.5, 1.1, 0.5))
	var far_sample := _water.sample_water(Vector3(3.5, 1.1, 0.5))
	_expect("water: source cell holds water", not wet_source.is_empty())
	_expect(
		"water: wall cell is solid to water",
		wall_sample.is_empty()
	)
	_expect(
		"water: water does not cross the wall",
		far_sample.is_empty()
	)
	_expect(
		"water: wall metadata reports solid",
		_water.is_wall_at(Vector3(2.5, 1.2, 0.5))
	)

	# Poke a hole underneath the pool and verify it drains completely.
	_grid.remove_block(Vector3i(0, 0, 0))
	for _step in 80:
		_water.call("_step_all", 0.08)
	_expect(
		"water: pool drains when hole poked underneath",
		_water.sample_water(Vector3(0.5, 1.1, 0.5)).is_empty()
		and _water.sample_water(Vector3(1.5, 1.1, 0.5)).is_empty()
	)

	_free_all()


func _test_world_and_sublevel_fire_heat() -> void:
	_begin()

	_grid.place_block(Vector3i(2, 0, 2), PLANKS, 0)
	var world_fire := WORLD_FIRE.new()
	world_fire.name = "TestWorldFire"
	root.add_child(world_fire)
	world_fire.setup(_grid)
	_expect("world_fire: ignites plank cell", world_fire.ignite_cell(Vector3i(2, 0, 2)))
	var wf_pos := _grid.to_global(_grid.map_to_local(Vector3i(2, 0, 2)))
	_expect(
		"hazard_world: sample_heat detects WorldFire",
		_hazard.sample_heat(wf_pos) > 0.8,
		str(_hazard.sample_heat(wf_pos))
	)

	var sl_host := Node3D.new()
	sl_host.name = "TestSubLevelHost"
	root.add_child(sl_host)
	var sl_mgr := SUBLEVEL_MANAGER.new()
	sl_mgr.name = "TestSubLevelManager"
	root.add_child(sl_mgr)
	sl_mgr.setup(_grid, sl_host)
	var sublevel = sl_mgr.spawn(
		[Vector3i(6, 1, 6)],
		{Vector3i(6, 1, 6): PLANKS},
		{Vector3i(6, 1, 6): 0}
	)
	_expect("sublevel: spawned for heat check", sublevel != null)
	if sublevel != null:
		var sl_pos: Vector3 = sublevel.cell_center_world(Vector3i(0, 0, 0))
		_expect("sublevel: ignites at world", sublevel.ignite_at_world(sl_pos))
		_expect(
			"hazard_world: sample_heat detects SubLevel fire",
			_hazard.sample_heat(sl_pos) > 0.8,
			str(_hazard.sample_heat(sl_pos))
		)

	sl_mgr.clear_all()
	sl_mgr.free()
	sl_host.free()
	world_fire.free()
	_free_all()


func _test_nav_hazard_map_and_detour() -> void:
	_begin()

	# Parallel corridor fixture:
	# Direct south corridor along z = 0 (x = 0..6)
	# Longer north detour along z = -2 (x = 0..6), connected at x = 0 and x = 6
	for x in range(0, 7):
		_grid.place_block(Vector3i(x, 0, 0), SOLID, 0)
		_grid.place_block(Vector3i(x, 0, -2), SOLID, 0)
	_grid.place_block(Vector3i(0, 0, -1), SOLID, 0)
	_grid.place_block(Vector3i(6, 0, -1), SOLID, 0)
	_grid.initialize_navigation()

	var clean_map := _hazard.get_nav_hazard_map(_grid)
	_expect("nav hazard map: empty when clean", clean_map.is_empty())

	var start_pos := _grid.to_global(_grid.map_to_local(Vector3i(0, 0, 0))) + Vector3.UP * 0.5
	var end_pos := _grid.to_global(_grid.map_to_local(Vector3i(6, 0, 0))) + Vector3.UP * 0.5
	var baseline_cells := _grid.get_path_cells(start_pos, end_pos)
	_expect(
		"baseline path takes direct south corridor",
		baseline_cells.has(Vector3i(3, 0, 0)),
		str(baseline_cells)
	)

	# Inject gas + deep water along the south corridor middle.
	_hazard.add_gas(Vector3(3.5, 1.5, 0.5), 1.5, 1.5)
	_water.add_water_height(Vector3(4.5, 1.5, 0.5), 0.6, 1.2)
	var hazard_map := _hazard.get_nav_hazard_map(_grid)
	var entries := _hazard.get_hazard_entries(_grid)
	_expect("nav hazard map: non-empty with gas and deep water", not hazard_map.is_empty())
	_expect("nav hazard entries: populated", entries.size() == hazard_map.size())
	_expect(
		"nav hazard map: covers gassed cell (3,0,0)",
		float(hazard_map.get(Vector3i(3, 0, 0), 0.0)) > 0.5,
		str(hazard_map.get(Vector3i(3, 0, 0), 0.0))
	)
	_expect(
		"nav hazard map: covers deep water cell (4,0,0)",
		float(hazard_map.get(Vector3i(4, 0, 0), 0.0)) > 0.3,
		str(hazard_map.get(Vector3i(4, 0, 0), 0.0))
	)

	_grid.hazard_cost_penalty_max = 8.0
	_grid.set_hazard_cells(hazard_map)
	var detour_cells := _grid.get_path_cells(start_pos, end_pos)
	_expect(
		"hazard weights detour path away from (3,0,0)",
		not detour_cells.has(Vector3i(3, 0, 0)) and detour_cells.has(Vector3i(3, 0, -2)),
		str(detour_cells)
	)
	var cost_field := _grid.build_cost_field_to(end_pos)
	_expect(
		"cost field reflects hazard detour",
		cost_field.has(Vector3i(0, 0, 0)) and float(cost_field[Vector3i(0, 0, 0)]) > 8.0,
		str(cost_field.get(Vector3i(0, 0, 0), -1.0))
	)

	_grid.clear_hazard_cells()
	_expect("clear_hazard_cells empties map", _grid.get_hazard_map().is_empty())

	_free_all()


func _test_objective_and_safety_mode() -> void:
	var snap := SimulationSnapshot.new()
	snap.sim_time = 1.0
	snap.exits = [
		{
			"exit_id": "E_HAZ",
			"name": "E_HAZ",
			"position": Vector3(5.0, 0.0, 0.0),
			"cell": Vector3i(5, 0, 0),
			"available": true,
			"service_rate": 0.0,
			"max_queue_length": 0,
			"receiving_capacity": 0,
			"retain_evacuated": false,
			"queue_length": 0,
			"receiving_occupancy": 0,
			"accepted": 0,
			"average_wait": 0.0,
		},
		{
			"exit_id": "E_CLEAN",
			"name": "E_CLEAN",
			"position": Vector3(0.0, 0.0, 7.0),
			"cell": Vector3i(0, 0, 7),
			"available": true,
			"service_rate": 0.0,
			"max_queue_length": 0,
			"receiving_capacity": 0,
			"retain_evacuated": false,
			"queue_length": 0,
			"receiving_occupancy": 0,
			"accepted": 0,
			"average_wait": 0.0,
		},
	]
	snap.agents = []
	for i in 2:
		snap.agents.append({
			"serial": i + 1,
			"position": Vector3(0.5, 0.0, 0.5),
			"cell": Vector3i(0, 0, 0),
			"desired_speed": 1.34,
			"state": "seeking",
			"has_target": false,
			"exit_id": "",
			"path_remaining": 0.0,
		})

	var haz_field: Dictionary = {
		Vector3i(5, 0, 0): 0.0,
		Vector3i(4, 0, 0): 1.0,
		Vector3i(3, 0, 0): 2.0,
		Vector3i(2, 0, 0): 3.0,
		Vector3i(1, 0, 0): 4.0,
		Vector3i(0, 0, 0): 5.0,
	}
	var clean_field: Dictionary = {
		Vector3i(0, 0, 7): 0.0,
		Vector3i(0, 0, 6): 1.0,
		Vector3i(0, 0, 5): 2.0,
		Vector3i(0, 0, 4): 3.0,
		Vector3i(0, 0, 3): 4.0,
		Vector3i(0, 0, 2): 5.0,
		Vector3i(0, 0, 1): 6.0,
		Vector3i(0, 0, 0): 7.0,
	}
	snap.nav = {
		"cell_size": Vector3.ONE,
		"cost_fields": {
			"E_HAZ": haz_field,
			"E_CLEAN": clean_field,
		},
	}

	var req_clean := OptimizationRequest.new()
	req_clean.snapshot = snap
	req_clean.algorithm = OptimizationRequest.ALGORITHM_LOCAL_SEARCH
	req_clean.mode = OptimizationRequest.MODE_SAFETY
	var res_no_haz := OptimizerManager.solve(snap, req_clean)
	_expect(
		"objective: zero hazard_total when hazard_map is empty",
		is_zero_approx(float(res_no_haz.terms.get("hazard", -1.0))),
		str(res_no_haz.terms.get("hazard", -1.0))
	)
	_expect(
		"no-hazard: chooses shorter E_HAZ",
		String(res_no_haz.agent_exit_assignments.get(1, "")) == "E_HAZ",
		"assigned=%s violations=%s" % [str(res_no_haz.agent_exit_assignments.get(1, "")), str(res_no_haz.violations)]
	)

	snap.hazard_map = {
		Vector3i(1, 0, 0): 1.0,
		Vector3i(2, 0, 0): 1.0,
		Vector3i(3, 0, 0): 1.0,
		Vector3i(4, 0, 0): 1.0,
	}
	var res_haz := OptimizerManager.solve(snap, req_clean)
	_expect(
		"safety mode: prefers clean E_CLEAN over burning/gassed E_HAZ",
		String(res_haz.agent_exit_assignments.get(1, "")) == "E_CLEAN",
		str(res_haz.agent_exit_assignments.get(1, ""))
	)


# ---------------------------------------------------------------------------
# Fixture
# ---------------------------------------------------------------------------

func _begin() -> void:
	_free_all()
	_grid = GRID.new()
	_grid.name = "HazardTestGrid"
	_grid.sync_settings_on_ready = false
	_grid.mesh_library = _library()
	_grid.cell_size = Vector3.ONE
	_grid.enable_greedy_meshing = false
	_grid.enable_flow_fields = false
	_grid.auto_generate_stairs = false
	_grid.wall_force_enabled = false
	root.add_child(_grid)

	_hazard = HAZARD.new()
	_hazard.name = "HazardWorld"
	root.add_child(_hazard)

	_water = WATER.new()
	_water.name = "WaterWorld"
	_water.cell_size = 1.0
	_water.splash_particles_enabled = false
	root.add_child(_water)


func _library() -> MeshLibrary:
	var library := MeshLibrary.new()
	var box := BoxMesh.new()
	var shape := BoxShape3D.new()
	box.size = Vector3.ONE
	shape.size = Vector3.ONE
	library.create_item(SOLID)
	library.set_item_name(SOLID, "Auto_concrete_test")
	library.set_item_mesh(SOLID, box)
	library.set_item_shapes(SOLID, [shape, Transform3D.IDENTITY])
	library.create_item(PLANKS)
	library.set_item_name(PLANKS, "Auto_planks_test")
	library.set_item_mesh(PLANKS, box)
	library.set_item_shapes(PLANKS, [shape, Transform3D.IDENTITY])
	return library


func _free_all() -> void:
	if _water != null and is_instance_valid(_water):
		_water.clear_all()
		_water.free()
		_water = null
	if _hazard != null and is_instance_valid(_hazard):
		_hazard.free()
		_hazard = null
	if _grid != null and is_instance_valid(_grid):
		_grid.free()
		_grid = null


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
