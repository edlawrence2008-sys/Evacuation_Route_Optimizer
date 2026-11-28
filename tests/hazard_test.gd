extends SceneTree

## Wall-awareness for the smoke/gas hazard CA and the water height field.
## Run with:
##   godot --headless --path . --script res://tests/hazard_test.gd

const GRID = preload("res://scripts/gridmap.gd")
const HAZARD = preload("res://scripts/world/hazard_world.gd")
const WATER = preload("res://scripts/world/water_world.gd")
const SOLID := 0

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

	# Floor channel with a full-height wall across it.
	for x in 6:
		for z in range(-2, 3):
			_grid.place_block(Vector3i(x, 0, z), SOLID, 0)
	for y in range(1, 5):
		for z in range(-2, 3):
			_grid.place_block(Vector3i(2, y, z), SOLID, 0)

	_water.add_water_height(Vector3(0.5, 1.5, 0.5), 0.9, 1.0)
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

	_free_all()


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
	return library


func _free_all() -> void:
	if _water != null and is_instance_valid(_water):
		_water.queue_free()
		_water = null
	if _hazard != null and is_instance_valid(_hazard):
		_hazard.queue_free()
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
