extends Node

## Programmatic experiment fixture builder.
##
## The shipped map has no exits or spawners, so a manifest can declare a fixture
## instead of pointing at a hand-made save. This node builds it in the current
## scene, beside the HUD/optimizer panel, so the batch runner still finds the
## bridge and RandomPopulator.
##
## Console:
##   fixture_build s1
##   fixture_build clear
##
## Manifest scenario:
##   "fixture": {
##     "id": "S1_symmetric",
##     "width": 30, "depth": 20,
##     "exits": [{"id": "E1", "position": [3,1,3], "rate": 1.2}, ...],
##     "spawners": [{"position": [15,0,10], "quota": 600, "interval": 0.1}],
##     "disable_at": [{"exit_id": "E4", "t": 20}]
##   }

const MEMBER_SCENE := preload("res://scenes/npcs/Member.tscn")
const EVAC_SCENE := preload("res://scenes/placeables/sim/sim_evac_point.tscn")
const SPAWNER_SCENE := preload("res://scenes/placeables/sim/sim_spawner.tscn")
const HAZARD_WORLD = preload("res://scripts/world/hazard_world.gd")
const WATER_WORLD = preload("res://scripts/world/water_world.gd")
const EARTHQUAKE_SYSTEM = preload("res://scripts/world/earthquake_system.gd")
const HAZARD_SCHEDULER = preload("res://scripts/world/hazard_event_scheduler.gd")
const WORLD_FIRE = preload("res://scripts/world/world_fire.gd")

var _root: Node3D = null
var _exits: Array = []
var _disable_events: Array = []
var _started_sim: float = 0.0
var _fixture_cells: Array[Vector3i] = []
var _fixture_grid: NavGridMap = null
var _previous_grid: NavGridMap = null
var _previous_grid_visible: bool = true
var _owns_grid: bool = false
var _disabled_auxiliary: Array = []

## Population-tool clearance used by RandomPopulator/spawner. The fixture
## presets size their floor so the declared population fits at this clearance.
const DEFAULT_SPAWN_CLEARANCE: float = 1.5

const PRESETS: Dictionary = {
	"s1": {
		"id": "S1_symmetric",
		"width": 30,
		"depth": 20,
		"minimum_population": 300,
		"spawn_clearance": 1.0,
		"exits": [
			{"id": "E1", "position": [3.0, 1.0, 3.0], "rate": 1.2},
			{"id": "E2", "position": [26.5, 1.0, 3.0], "rate": 1.2},
			{"id": "E3", "position": [3.0, 1.0, 16.5], "rate": 1.2},
			{"id": "E4", "position": [26.5, 1.0, 16.5], "rate": 1.2},
		],
	},
	"s2": {
		"id": "S2_asymmetric",
		"width": 30,
		"depth": 20,
		"minimum_population": 300,
		"spawn_clearance": 1.0,
		"exits": [
			{"id": "E1", "position": [3.0, 1.0, 3.0], "rate": 1.6},
			{"id": "E2", "position": [26.5, 1.0, 3.0], "rate": 1.1},
			{"id": "E3", "position": [3.0, 1.0, 16.5], "rate": 0.7},
			{"id": "E4", "position": [26.5, 1.0, 16.5], "rate": 0.4},
		],
	},
	"s3": {
		"id": "S3_scale",
		"width": 40,
		"depth": 24,
		"minimum_population": 600,
		"spawn_clearance": 1.0,
		"exits": [
			{"id": "E1", "position": [3.0, 1.0, 3.0], "rate": 1.2},
			{"id": "E2", "position": [36.5, 1.0, 3.0], "rate": 1.2},
			{"id": "E3", "position": [3.0, 1.0, 20.5], "rate": 1.2},
			{"id": "E4", "position": [36.5, 1.0, 20.5], "rate": 1.2},
		],
		"spawners": [
			{"position": [20.0, 0.0, 5.0], "quota": 600, "interval": 0.05, "batch": 3},
			{"position": [20.0, 0.0, 18.0], "quota": 0, "interval": 0.05, "batch": 3},
		],
	},
	"s4": {
		"id": "S4_disruption",
		"width": 30,
		"depth": 20,
		"minimum_population": 300,
		"spawn_clearance": 1.0,
		"exits": [
			{"id": "E1", "position": [3.0, 1.0, 3.0], "rate": 1.2},
			{"id": "E2", "position": [26.5, 1.0, 3.0], "rate": 1.2},
			{"id": "E3", "position": [3.0, 1.0, 16.5], "rate": 1.2},
			{"id": "E4", "position": [26.5, 1.0, 16.5], "rate": 1.2},
		],
		"disable_at": [{"exit_id": "E4", "t": 20.0}],
	},
	"tutorial": {
		"id": "Tutorial",
		"width": 24,
		"depth": 12,
		"minimum_population": 0,
		"spawn_clearance": 1.0,
		"exits": [
			{"id": "E1", "position": [2.0, 1.0, 6.0], "rate": 1.2},
			{"id": "E2", "position": [21.5, 1.0, 6.0], "rate": 1.2},
		],
		"spawners": [
			{"position": [12.0, 0.0, 6.0], "quota": 30, "interval": 0.25, "batch": 2},
		],
	},
}


## Conservative number of one-metre cells that satisfy the population-tool
## clearance. Orthogonal and diagonal neighbours are rejected when the
## clearance exceeds 1.414 m, so a 2-cell step is required.
static func grid_spawn_capacity(
	width: int,
	depth: int,
	clearance: float = DEFAULT_SPAWN_CLEARANCE
) -> int:
	var step := maxi(1, int(ceil(maxf(clearance, 0.0))))
	var columns := int(ceil(float(maxi(width, 1)) / float(step)))
	var rows := int(ceil(float(maxi(depth, 1)) / float(step)))
	return columns * rows


static func preset_capacity(preset: String) -> int:
	var key := preset.to_lower()

	if not PRESETS.has(key):
		return 0

	var config: Dictionary = PRESETS[key]
	return grid_spawn_capacity(
		int(config.get("width", 0)),
		int(config.get("depth", 0)),
		float(config.get("spawn_clearance", DEFAULT_SPAWN_CLEARANCE))
	)



func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS


func build(config: Dictionary) -> Dictionary:
	clear()

	var tree := get_tree()

	if tree == null:
		return {"ok": false, "error": "no scene tree"}

	var host: Node = tree.current_scene

	if host == null:
		host = tree.root

	# Hazard/water and the chunk streamer are outside the evacuation comparison.
	# They are left untouched by default; the experiment fixture must not depend
	# on in-progress world systems.
	if not bool(config.get("hazard_systems", false)):
		_disable_auxiliary_systems(tree, host)

	_root = Node3D.new()
	_root.name = "ExperimentFixture"
	host.add_child(_root)

	var width := maxi(4, int(config.get("width", 30)))
	var depth := maxi(4, int(config.get("depth", 20)))
	var clearance := maxf(0.0, float(config.get(
		"spawn_clearance",
		DEFAULT_SPAWN_CLEARANCE
	)))
	var capacity := grid_spawn_capacity(width, depth, clearance)
	var minimum_population := maxi(0, int(config.get("minimum_population", 0)))

	if capacity < minimum_population:
		return {
			"ok": false,
			"error": "fixture capacity %d < declared population %d (%.1f m clearance, %dx%d floor)" % [
				capacity, minimum_population, clearance, width, depth
			],
			"capacity": capacity,
		}

	var existing_grid := tree.get_first_node_in_group("grid_map") as NavGridMap
	var use_fresh_grid := bool(config.get("fresh_grid", true))
	var grid: NavGridMap = null

	if use_fresh_grid:
		if existing_grid != null:
			_previous_grid = existing_grid
			_previous_grid_visible = existing_grid.visible
			existing_grid.remove_from_group("grid_map")
			existing_grid.visible = false

		grid = NavGridMap.new()
		grid.name = "FixtureGrid"
		grid.mesh_library = _make_library()
		grid.cell_size = Vector3.ONE
		grid.enable_greedy_meshing = false
		grid.enable_flow_fields = bool(config.get("flow_fields", false))
		grid.auto_generate_stairs = false
		grid.enable_water_system = false
		grid.wall_force_enabled = false
		# Initialize before adding to the tree: NavGridMap._ready() clears the
		# packed section store, so cells placed before entry survive, while cells
		# placed after entry can be wiped by the deferred initialization.
		grid.initialize_navigation()
		_owns_grid = true
	else:
		grid = existing_grid

		if grid == null:
			grid = NavGridMap.new()
			grid.name = "FixtureGrid"
			grid.mesh_library = _make_library()
			grid.cell_size = Vector3.ONE
			grid.enable_greedy_meshing = false
			grid.enable_flow_fields = bool(config.get("flow_fields", false))
			grid.auto_generate_stairs = false
			grid.enable_water_system = false
			grid.wall_force_enabled = false
			host.add_child(grid)
			_owns_grid = true

	_fixture_grid = grid

	# A fresh fixture grid is empty, so the live world is never mutated.
	# When building into an existing grid, replace only the fixture footprint.
	if not _owns_grid:
		_clear_grid(grid, width, depth)

	var cells: Array[Vector3i] = []

	for x: int in range(width):
		for z: int in range(depth):
			cells.append(Vector3i(x, 0, z))

	grid.place_blocks(cells, 0)
	_fixture_cells = cells

	if _owns_grid and grid.get_parent() == null:
		host.add_child(grid)

		if not grid.is_in_group("grid_map"):
			grid.add_to_group("grid_map")

	if bool(config.get("hazard_systems", false)):
		ensure_hazard_systems(host)

	var exits: Array = config.get("exits", [])

	if exits.is_empty():
		exits = PRESETS["s1"]["exits"]

	for exit_value: Variant in exits:
		if not exit_value is Dictionary:
			continue

		var exit_data: Dictionary = exit_value
		_add_exit(
			String(exit_data.get("id", "E%d" % (_exits.size() + 1))),
			_vector(exit_data.get("position", [3.0, 1.0, 3.0])),
			float(exit_data.get("rate", 1.2))
		)

	for spawner_value: Variant in config.get("spawners", []):
		if spawner_value is Dictionary:
			var spawner_config: Dictionary = (spawner_value as Dictionary).duplicate(true)

			if not spawner_config.has("spawn_clearance"):
				spawner_config["spawn_clearance"] = clearance

			_add_spawner(spawner_config)

	_disable_events = config.get("disable_at", []).duplicate(true)
	_started_sim = GlobalData.sim_now()
	set_process(true)
	return {
		"ok": true,
		"exits": _exits.size(),
		"cells": cells.size(),
		"spawners": _root.get_child_count(),
		"capacity": capacity,
		"spawn_clearance": clearance,
	}


func build_preset(preset: String) -> Dictionary:
	var key := preset.to_lower()

	if key == "clear":
		clear()
		return {"ok": true, "cleared": true}

	if not PRESETS.has(key):
		return {"ok": false, "error": "unknown fixture preset: %s" % preset}

	return build(PRESETS[key])


func _disable_auxiliary_systems(tree: SceneTree, host: Node) -> void:
	for group_name: String in ["water_world", "hazard_world"]:
		for node: Node in tree.get_nodes_in_group(group_name):
			if node != null and is_instance_valid(node):
				_disabled_auxiliary.append({
					"node": node,
					"process": node.is_processing(),
					"physics": node.is_physics_processing(),
					"mode": node.process_mode,
				})
				node.set_process(false)
				node.set_physics_process(false)
				node.process_mode = Node.PROCESS_MODE_DISABLED

	var streamer := host.get_node_or_null("ChunkStreamer")

	if streamer != null:
		_disabled_auxiliary.append({
			"node": streamer,
			"process": streamer.is_processing(),
			"physics": streamer.is_physics_processing(),
			"mode": streamer.process_mode,
		})
		streamer.set_process(false)
		streamer.set_physics_process(false)
		streamer.process_mode = Node.PROCESS_MODE_DISABLED

		# A fixture must not inherit the open save's streamed terrain. Disabling
		# the streamer alone leaves the already-built chunk collision in place,
		# which can put the agent floor several metres above the fresh fixture
		# grid. Clear the built chunk meshes directly; do not call
		# reset_streaming() here because it immediately rebuilds the view.
		var streamer_mesher: Variant = streamer.get("_mesher")

		if streamer_mesher != null and streamer_mesher.has_method("clear_chunks"):
			streamer_mesher.call("clear_chunks")


## Removes experiment-relevant placeables from a loaded save before a fixture is
## built: exits and NPC spawners. Other props are left alone. This keeps the
## fixture independent of whichever map happened to be open.
func clear_experiment_placeables() -> int:
	var tree := get_tree()

	if tree == null:
		return 0

	var removed := 0

	for node: Node in tree.get_nodes_in_group("EvacPoint"):
		if node != null and is_instance_valid(node):
			node.queue_free()
			removed += 1

	for node: Node in tree.get_nodes_in_group("placeables"):
		if node == null or not is_instance_valid(node):
			continue

		var script: Variant = node.get_script()

		if script == null:
			continue

		var path := String((script as Script).resource_path)

		if path.ends_with("scenes/spawner.gd"):
			node.queue_free()
			removed += 1

	return removed


## Applies experiment-level behaviour parameters to spawner fixtures (S3).
func configure_spawners(values: Dictionary) -> void:
	if _root == null or not is_instance_valid(_root):
		return

	for child: Node in _root.get_children():
		for key: Variant in values.keys():
			var property := String(key)

			if property in child:
				child.set(property, values[key])


func clear() -> void:
	set_process(false)
	_disable_events.clear()
	_exits.clear()

	if not _owns_grid and _fixture_grid != null and is_instance_valid(_fixture_grid):
		if not _fixture_cells.is_empty():
			_fixture_grid.remove_blocks(_fixture_cells)

	_fixture_cells.clear()

	if _root != null and is_instance_valid(_root):
		_root.queue_free()

	_root = null
	_fixture_grid = null
	_owns_grid = false

	if _previous_grid != null and is_instance_valid(_previous_grid):
		_previous_grid.visible = _previous_grid_visible

		if not _previous_grid.is_in_group("grid_map"):
			_previous_grid.add_to_group("grid_map")

	_previous_grid = null
	_previous_grid_visible = true

	for entry_value: Variant in _disabled_auxiliary:
		if not entry_value is Dictionary:
			continue

		var entry: Dictionary = entry_value
		var node: Node = entry.get("node")

		if node != null and is_instance_valid(node):
			node.process_mode = (
				int(entry.get("mode", Node.PROCESS_MODE_INHERIT))
				as Node.ProcessMode
			)
			node.set_process(bool(entry.get("process", true)))
			node.set_physics_process(bool(entry.get("physics", true)))

	_disabled_auxiliary.clear()


func _process(_delta: float) -> void:
	if _disable_events.is_empty():
		return

	var elapsed := GlobalData.sim_now() - _started_sim
	var pending: Array = []

	for event_value: Variant in _disable_events:
		if not event_value is Dictionary:
			continue

		var event: Dictionary = event_value

		if elapsed >= float(event.get("t", 0.0)):
			var exit_id := String(event.get("exit_id", ""))

			for exit_node: Node in _exits:
				if exit_node != null and is_instance_valid(exit_node) and exit_node.has_method("get_exit_id"):
					if String(exit_node.call("get_exit_id")) == exit_id:
						exit_node.call("set_operational", false)
		else:
			pending.append(event)

	_disable_events = pending


func _add_exit(exit_id: String, position: Vector3, rate: float) -> void:
	var exit_instance: Node3D = EVAC_SCENE.instantiate()
	var area := exit_instance.get_node("Area3D") as Area3D
	area.set("exit_id", exit_id)
	area.set("exit_service_rate", rate)
	area.set("track_evacuation", true)
	area.set("retain_evacuated", false)
	exit_instance.position = position
	_root.add_child(exit_instance)
	_exits.append(area)


## Makes gas/smoke/water available to any experiment map, not only the shipped
## test scene. Existing scene instances are left alone.
func ensure_hazard_systems(host: Node = null) -> void:
	var tree := get_tree()
	if tree == null:
		return
	var target := host if host != null else tree.current_scene
	if target == null:
		target = tree.root
	if tree.get_first_node_in_group("hazard_world") == null:
		var hazard: Node = HAZARD_WORLD.new()
		hazard.name = "HazardWorld"
		target.add_child(hazard)
	if tree.get_first_node_in_group("water_world") == null:
		var water: Node3D = WATER_WORLD.new()
		water.name = "WaterWorld"
		target.add_child(water)
	if tree.get_first_node_in_group("earthquake_system") == null:
		var quake: Node = EARTHQUAKE_SYSTEM.new()
		quake.name = "EarthquakeSystem"
		target.add_child(quake)
	if tree.get_first_node_in_group("hazard_scheduler") == null:
		var sched: Node = HAZARD_SCHEDULER.new()
		sched.name = "HazardEventScheduler"
		target.add_child(sched)
	if tree.get_first_node_in_group("world_fire") == null:
		var grid := tree.get_first_node_in_group("grid_map") as NavGridMap
		if grid != null:
			var wf: Node = WORLD_FIRE.new()
			wf.name = "WorldFire"
			target.add_child(wf)
			wf.call("setup", grid)


func reset_hazard_systems(seed_value: int = -1) -> void:
	var tree := get_tree()
	if tree == null:
		return
	var hw := tree.get_first_node_in_group("hazard_world")
	if hw != null and hw.has_method("reset_for_run"):
		hw.call("reset_for_run", seed_value)
	var ww := tree.get_first_node_in_group("water_world")
	if ww != null and ww.has_method("clear_all"):
		ww.call("clear_all")
	var eq := tree.get_first_node_in_group("earthquake_system")
	if eq != null and eq.has_method("reset_for_run"):
		eq.call("reset_for_run", seed_value)
	var sched := tree.get_first_node_in_group("hazard_scheduler")
	if sched != null and sched.has_method("stop_schedule"):
		sched.call("stop_schedule")
	for wf in tree.get_nodes_in_group("voxel_fire"):
		if is_instance_valid(wf):
			if wf.has_method("extinguish_all"):
				wf.call("extinguish_all")
			if seed_value >= 0 and wf.has_method("reset_determinism"):
				wf.call("reset_determinism", seed_value)


func _add_spawner(config: Dictionary) -> void:
	var spawner: Node3D = SPAWNER_SCENE.instantiate()
	spawner.position = _vector(config.get("position", [15.0, 0.0, 10.0]))
	spawner.set("spawn_quota", int(config.get("quota", 100)))
	spawner.set("spawn_interval", float(config.get("interval", 0.5)))
	spawner.set("spawn_batch_size", int(config.get("batch", 1)))
	spawner.set("spawn_clearance", float(config.get(
		"spawn_clearance",
		DEFAULT_SPAWN_CLEARANCE
	)))

	for key: String in ["pre_movement_mean", "pre_movement_sigma", "pre_movement_max"]:
		if config.has(key):
			spawner.set(key, float(config[key]))

	_root.add_child(spawner)


func _clear_grid(grid: NavGridMap, width: int, depth: int) -> void:
	var cells: Array = []

	for cell: Vector3i in grid.get_used_block_cells():
		if cell.x >= 0 and cell.x < width and cell.z >= 0 and cell.z < depth and cell.y >= 0 and cell.y <= 3:
			cells.append(cell)

	if not cells.is_empty():
		grid.remove_blocks(cells)


func _make_library() -> MeshLibrary:
	var library := MeshLibrary.new()
	var box := BoxMesh.new()
	var shape := BoxShape3D.new()
	box.size = Vector3.ONE
	shape.size = Vector3.ONE
	library.create_item(0)
	library.set_item_name(0, "FixtureFloor")
	library.set_item_mesh(0, box)
	library.set_item_shapes(0, [shape, Transform3D.IDENTITY])
	return library


func _vector(value: Variant) -> Vector3:
	if value is Vector3:
		return value

	if value is Array and (value as Array).size() >= 3:
		return Vector3(float(value[0]), float(value[1]), float(value[2]))

	return Vector3.ZERO
