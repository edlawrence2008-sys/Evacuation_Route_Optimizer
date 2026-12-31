class_name WorldFire
extends Node

## Dynamic pixelated vFire system for any VoxelCellHost (both the world
## NavGridMap and moving SubLevel rigid bodies).
##
## Structurally modeled after vFire for Garry's Mod:
##   - Surface-attached VFireNode entities (states 1=Tiny .. 7=Inferno) with
##     life/feed progression, surface placement validation (improve_placement),
##     and eating/merging of nearby smaller fires into roaring central infernos.
##   - Organic convective upward spread + angular-momentum surface spread +
##     dripping VFireBall projectiles from ceilings and overhangs.
##   - VFireCluster spatial grouping for wind exposure and prioritized warm lights.
##   - Stateful VFireParticlePool (Base sheets, rising Flame tongues, Embers)
##     with O(1) voxel ceiling/wall deflection and smooth StopEmission fade-out,
##     rendered in 1/16 m premultiplied-alpha per-chunk MultiMeshInstance3D.
##   - Lightweight 1/16 m pixelated surface scorch marks.
##
## Preserves full public API compatibility with NavGridMap, SubLevel,
## HazardWorld, WaterWorld, FireToolComponent, PerformanceSettings, and tests.

const BLOCK_MATERIALS = preload("res://scripts/block_materials.gd")
const FIRE_SHADER = preload("res://shaders/fire_procedural.gdshader")
const FIRE_GLOW_SHADER = preload("res://shaders/fire_glow.gdshader")
const FIRE_SCORCH_SHADER = preload("res://shaders/fire_scorch.gdshader")

const MAX_FIRE_LIGHTS: int = 4
const MAX_BURNING_CELLS: int = 96
const MAX_FIRE_NODES: int = 72
const MAX_FIRE_BALLS: int = 24
const MAX_SCORCH_MARKS: int = 128

const TICK_INTERVAL: float = 0.5
const BURN_FUEL: float = 14.0
const SURFACE_FUEL: float = 3.2
const DAMAGE_RADIUS: float = 2.0
const DAMAGE_PER_TICK: float = 5.0
const MIN_FLAMMABILITY: float = 0.04
const SUSTAINED_FLAMMABILITY: float = 0.15
const MERGE_DIST: float = 0.58
const MERGE_DIST_SQ: float = MERGE_DIST * MERGE_DIST
const DECAY_RATE: float = 0.045
const ASH_PANEL_NAME: String = "Auto_Panel_Bottom_ash"
const ASH_SCAN_LIMIT: int = 32
const SMOKE_SAMPLES_PER_TICK: int = 3

const SIDE_DIRS: Array[Vector3i] = [
	Vector3i(1, 0, 0),
	Vector3i(-1, 0, 0),
	Vector3i(0, 0, 1),
	Vector3i(0, 0, -1),
]

var grid: NavGridMap = null
var host: VoxelCellHost = null
var visual_parent: Node3D = null
## Kept synchronized with active burning anchor cells (cell -> remaining fuel)
## for HazardWorld, SubLevel, and test compatibility.
var burning_cells: Dictionary = {}

var max_burning_cells: int = MAX_BURNING_CELLS
var burn_fuel: float = BURN_FUEL
var damage_radius: float = DAMAGE_RADIUS
var damage_per_tick: float = DAMAGE_PER_TICK
## Runtime graphics toggles (all ON by default; synced from PerformanceSettings).
var embers_enabled: bool = true
var glow_enabled: bool = true
var lights_enabled: bool = true
## Optional override called with (consumed: Array[Vector3i]) when cells burn out.
var consume_callback: Callable = Callable()

var _nodes: Array[VFireNode] = []
var _clusters: Array[VFireCluster] = []
var _balls: Array[VFireBall] = []
var _pool: VFireParticlePool = VFireParticlePool.new()
var _scorch_marks: Array[Dictionary] = []
var _scorch_dirty: bool = false
var _next_node_id: int = 1

var _accum: float = 0.0
var _sim_clock: float = 0.0
var _wind_dir: Vector2 = Vector2(1.0, 0.35).normalized()
var _wind_strength: float = 1.65

var _visual: MultiMeshInstance3D = null
var _multimesh: MultiMesh = null
var _glow_visual: MultiMeshInstance3D = null
var _glow_multimesh: MultiMesh = null
var _scorch_visual: MultiMeshInstance3D = null
var _scorch_multimesh: MultiMesh = null
## Per-chunk MultiMeshInstance3D buckets for world fire (`visual_parent == null`)
## so each chunk's flames have a tight AABB and sort accurately against glass/water.
var _chunk_visuals: Dictionary = {}
var _chunk_glow_visuals: Dictionary = {}
var _material: ShaderMaterial = null
var _glow_material: ShaderMaterial = null
var _scorch_material: ShaderMaterial = null
var _fire_mesh: QuadMesh = null
var _light: OmniLight3D = null
var _lights: Array[OmniLight3D] = []
var _light_base_energies: PackedFloat32Array = PackedFloat32Array()
var _base_light_energy: float = 1.5
static var _shared_fire_noise: NoiseTexture2D = null

var _flammability_cache: Dictionary = {}
var _ash_item: int = -2
var _rng := RandomNumberGenerator.new()


func _ready() -> void:
	var gd := _get_global_data()
	reset_determinism(int(gd.get("rng_seed")) if gd != null else 12345)
	if gd != null and gd.has_signal("spawning_reset") and not gd.is_connected("spawning_reset", _on_spawning_reset):
		gd.connect("spawning_reset", _on_spawning_reset)
	_sync_from_performance_settings()


func _sync_from_performance_settings() -> void:
	if not is_inside_tree():
		return
	var ps := get_node_or_null("/root/PerformanceSettings")
	if ps == null:
		return
	if "fire_embers_enabled" in ps:
		embers_enabled = bool(ps.get("fire_embers_enabled"))
	if "fire_glow_enabled" in ps:
		glow_enabled = bool(ps.get("fire_glow_enabled"))
	if "fire_lights_enabled" in ps:
		lights_enabled = bool(ps.get("fire_lights_enabled"))


func apply_fire_settings(embers: bool, glow: bool, lights: bool) -> void:
	var embers_turned_on := embers and not embers_enabled
	var changed := (
		embers_enabled != embers
		or glow_enabled != glow
		or lights_enabled != lights
	)
	embers_enabled = embers
	glow_enabled = glow
	lights_enabled = lights
	if not embers_enabled:
		_pool.strip_embers()
	elif embers_turned_on:
		for node: VFireNode in _nodes:
			if node.alive:
				node.emit_accum_ember = maxf(node.emit_accum_ember, 1.0)
				_pool.emit_from_node(node, 0.25, true, _rng)
	if changed or not _nodes.is_empty() or not _pool.is_empty():
		_refresh_visual()


func _on_spawning_reset() -> void:
	var gd := _get_global_data()
	reset_determinism(int(gd.get("rng_seed")) if gd != null else 12345)


func _get_global_data() -> Node:
	if not is_inside_tree():
		return null
	return get_node_or_null("/root/GlobalData")


func reset_determinism(seed_value: int) -> void:
	_rng.seed = int(seed_value) ^ 0xF18E5EED


func setup(grid_ref: NavGridMap) -> void:
	grid = grid_ref
	host = VoxelCellHost.new(grid_ref) if grid_ref != null else null
	visual_parent = null
	max_burning_cells = MAX_BURNING_CELLS
	damage_per_tick = DAMAGE_PER_TICK
	var gd := _get_global_data()
	reset_determinism(int(gd.get("rng_seed")) if gd != null else 12345)
	add_to_group("world_fire")
	add_to_group("voxel_fire")
	set_physics_process(true)
	set_process(false)


func setup_host(
	host_ref: VoxelCellHost,
	parent_node: Node3D = null,
	max_cells: int = MAX_BURNING_CELLS,
	tick_damage: float = DAMAGE_PER_TICK,
	on_consume: Callable = Callable()
) -> void:
	host = host_ref
	grid = host_ref.as_grid() if host_ref != null else null
	visual_parent = parent_node
	max_burning_cells = maxi(1, max_cells)
	damage_per_tick = tick_damage
	consume_callback = on_consume
	add_to_group("voxel_fire")
	if grid != null:
		add_to_group("world_fire")
	set_physics_process(true)
	set_process(false)


func _host_valid() -> bool:
	return host != null and host.is_valid()


## Public accessor for active VFireNodes (useful for diagnostics & tests).
func get_fire_nodes() -> Array[VFireNode]:
	return _nodes


func get_fire_clusters() -> Array[VFireCluster]:
	return _clusters


func get_fire_balls() -> Array[VFireBall]:
	return _balls


func get_particle_pool() -> VFireParticlePool:
	return _pool


func ignite_at_world(world_position: Vector3) -> bool:
	if not _host_valid():
		return false

	if host.is_sublevel():
		return ignite_cell(host.as_sublevel().nearest_cell_to_world(world_position))

	var cell := host.world_to_cell(world_position)
	if ignite_cell(cell):
		return true

	for x in range(-1, 2):
		for y in range(-1, 2):
			for z in range(-1, 2):
				if x == 0 and y == 0 and z == 0:
					continue
				if ignite_cell(cell + Vector3i(x, y, z)):
					return true
	return false


## Ignites the exact surface point and normal under a world-space hit, creating
## or feeding a surface-attached VFireNode without snapping away the hit normal.
func ignite_at_hit(world_position: Vector3, normal: Vector3) -> bool:
	if not _host_valid():
		return false

	var cell := host.hit_cell(world_position, normal)
	if not host.has_cell(cell):
		return ignite_at_world(world_position)

	var n := normal.normalized() if normal.length_squared() > 0.01 else Vector3.UP
	var local_pos := world_position
	if visual_parent != null and is_instance_valid(visual_parent):
		local_pos = visual_parent.to_local(world_position)
		n = (visual_parent.global_transform.basis.inverse() * n).normalized()

	var flammability := _cell_flammability(cell)
	var init_feed := (burn_fuel * 2.2) if flammability >= SUSTAINED_FLAMMABILITY else 0.0
	var node := create_vfire(local_pos, n, cell, init_feed, null)
	return node != null


func ignite_cell(cell: Vector3i) -> bool:
	if not _host_valid():
		return false
	if not host.has_cell(cell):
		return false

	var center := _cell_visual_pos(cell)
	var cs := host.cell_size()
	var n := Vector3.UP
	var surf_pos := center + Vector3.UP * (cs.y * 0.5)
	if host.has_cell(cell + Vector3i.UP):
		var found_side := false
		for dir: Vector3i in SIDE_DIRS:
			if not host.has_cell(cell + dir):
				n = Vector3(dir)
				surf_pos = center + n * (cs * 0.5)
				found_side = true
				break
		if not found_side and not host.has_cell(cell + Vector3i.DOWN):
			n = Vector3.DOWN
			surf_pos = center + Vector3.DOWN * (cs.y * 0.5)

	var flammability := _cell_flammability(cell)
	var init_feed := (burn_fuel * 2.2) if flammability >= SUSTAINED_FLAMMABILITY else 0.0
	var node := create_vfire(surf_pos, n, cell, init_feed, null)
	return node != null


## Creates a surface-attached VFireNode or merges its feed into a nearby existing
## fire (mirroring fire_creation.lua's CreateVFire).
func create_vfire(
	local_pos: Vector3,
	normal: Vector3,
	anchor_cell: Vector3i,
	initial_feed: float,
	spreader: VFireNode = null
) -> VFireNode:
	if not _host_valid() or not host.has_cell(anchor_cell):
		return null

	var n := normal.normalized() if normal.length_squared() > 0.01 else Vector3.UP

	# Merge into an existing close fire to prevent overlapping entity spam
	for existing: VFireNode in _nodes:
		if not existing.alive:
			continue
		if local_pos.distance_squared_to(existing.local_pos) <= MERGE_DIST_SQ:
			if spreader != null and spreader != existing:
				spreader.give_feed(existing, initial_feed)
			else:
				existing.feed += initial_feed
				existing.prioritize(_sim_clock, 4.0)
			_ensure_cell_tracked(anchor_cell)
			_refresh_visual()
			return existing

	if _nodes.size() >= mini(MAX_FIRE_NODES, max_burning_cells):
		return null

	var node := VFireNode.new()
	node.id = _next_node_id
	_next_node_id += 1
	node.local_pos = local_pos
	node.normal = n
	node.anchor_cell = anchor_cell
	node.life = 1.6 if _cell_flammability(anchor_cell) >= SUSTAINED_FLAMMABILITY else 1.1
	node.feed = maxf(initial_feed, 0.0)
	node.state = 1
	node.state_up = 1
	node.state_down = VFireNode.MAX_STATE
	node.seed_val = _rng.randf()
	node.prioritize(_sim_clock, 4.0)

	# Initial placement refinement (mirroring CreateVFire's ImprovePlacement(1))
	var check := node.improve_placement(1, host)
	if bool(check.get("ok", false)):
		node.local_pos = check["pos"] as Vector3

	_nodes.append(node)
	_assign_cluster(node)
	_ensure_cell_tracked(anchor_cell)

	# Seed an immediate burst of particles so the fire is visible on the first frame
	node.emit_accum_base = 2.0
	node.emit_accum_flame = 1.5
	node.emit_accum_ember = 1.0 if embers_enabled else 0.0
	_pool.emit_from_node(node, 0.25, embers_enabled, _rng)

	if host != null and host.has_method("set_voxel_light_emitter"):
		host.call("set_voxel_light_emitter", anchor_cell + Vector3i.UP, 13, Color(1.0, 0.56, 0.18, 1.0))

	_notify_hazard_fire_changed()
	set_process(true)
	_refresh_visual()
	return node


func _ensure_cell_tracked(cell: Vector3i) -> void:
	if burning_cells.has(cell):
		return
	var flam := _cell_flammability(cell)
	burning_cells[cell] = burn_fuel if flam >= SUSTAINED_FLAMMABILITY else SURFACE_FUEL


func _assign_cluster(node: VFireNode) -> void:
	var best: VFireCluster = null
	var best_d := VFireCluster.CLUSTER_RADIUS_SQ
	for c: VFireCluster in _clusters:
		if c.is_empty():
			continue
		var d := node.local_pos.distance_squared_to(c.center)
		if d < best_d:
			best_d = d
			best = c
	if best == null:
		best = VFireCluster.new()
		_clusters.append(best)
	best.add_fire(node)


func spawn_fireball(local_pos: Vector3, vel: Vector3, life_val: float, feed_carry: float) -> VFireBall:
	if _balls.size() >= MAX_FIRE_BALLS:
		return null
	var ball := VFireBall.new()
	ball.local_pos = local_pos
	ball.vel = vel
	ball.life = maxf(life_val, 0.8)
	ball.feed_carry = maxf(feed_carry, 1.0)
	_balls.append(ball)
	set_process(true)
	return ball


func extinguish_all() -> void:
	var had := not burning_cells.is_empty() or not _nodes.is_empty()
	if had and host != null and host.has_method("remove_voxel_light_emitter"):
		for cell_value: Variant in burning_cells.keys():
			host.call("remove_voxel_light_emitter", (cell_value as Vector3i) + Vector3i.UP)
	for n: VFireNode in _nodes:
		n.alive = false
	_nodes.clear()
	_clusters.clear()
	_balls.clear()
	burning_cells.clear()
	if had:
		_notify_hazard_fire_changed()
	# Note: existing particles in _pool keep rising and fading naturally!
	_refresh_visual()


func erase_burning_cell(cell: Vector3i) -> void:
	var changed := burning_cells.erase(cell)
	var i := _nodes.size() - 1
	while i >= 0:
		if _nodes[i].anchor_cell == cell:
			_nodes[i].alive = false
			if _nodes[i].cluster != null:
				_nodes[i].cluster.remove_fire(_nodes[i])
			_nodes.remove_at(i)
			changed = true
		i -= 1
	_prune_scorch_for_cell(cell)
	if changed:
		if host != null and host.has_method("remove_voxel_light_emitter"):
			host.call("remove_voxel_light_emitter", cell + Vector3i.UP)
		_notify_hazard_fire_changed()
		_refresh_visual()


func extinguish_at_world(world_position: Vector3, radius: float) -> int:
	if not _host_valid() or (burning_cells.is_empty() and _nodes.is_empty()):
		return 0
	var local_target := world_position
	if visual_parent != null and is_instance_valid(visual_parent):
		local_target = visual_parent.to_local(world_position)
	var radius_sq := radius * radius
	var removed := 0

	var i := _nodes.size() - 1
	while i >= 0:
		if _nodes[i].local_pos.distance_squared_to(local_target) <= radius_sq:
			_nodes[i].alive = false
			if _nodes[i].cluster != null:
				_nodes[i].cluster.remove_fire(_nodes[i])
			_nodes.remove_at(i)
			removed += 1
		i -= 1

	for cell_value: Variant in burning_cells.keys():
		var cell: Vector3i = cell_value
		if _cell_world(cell).distance_squared_to(world_position) > radius_sq:
			continue
		burning_cells.erase(cell)
		if host != null and host.has_method("remove_voxel_light_emitter"):
			host.call("remove_voxel_light_emitter", cell + Vector3i.UP)
		removed += 1

	if removed > 0:
		_notify_hazard_fire_changed()
		_refresh_visual()
	return removed


func is_burning() -> bool:
	return not _nodes.is_empty() or not burning_cells.is_empty()


func get_damage_radius() -> float:
	return damage_radius


func get_burning_world_positions() -> Array[Vector3]:
	var positions: Array[Vector3] = []
	if not _host_valid():
		return positions
	if not burning_cells.is_empty():
		for cell_value: Variant in burning_cells.keys():
			positions.append(_cell_world(cell_value as Vector3i))
		return positions
	var attached_local := visual_parent != null and is_instance_valid(visual_parent)
	for n: VFireNode in _nodes:
		if n.alive:
			positions.append(visual_parent.to_global(n.local_pos) if attached_local else n.local_pos)
	return positions


func refresh_visual() -> void:
	_refresh_visual()


func _physics_process(delta: float) -> void:
	step_fire(delta)


func step_fire(delta: float) -> void:
	if not _host_valid():
		_nodes.clear()
		_clusters.clear()
		_balls.clear()
		burning_cells.clear()
		return

	_sim_clock += delta

	# Step dripping fireballs every physics tick for crisp impact detection
	if not _balls.is_empty():
		_step_balls(delta)

	if _nodes.is_empty() and burning_cells.is_empty():
		return

	_accum += delta
	if _accum < TICK_INTERVAL:
		return
	var step := _accum
	_accum = 0.0

	var water_world: Node = null
	if is_inside_tree():
		var tree := get_tree()
		if tree != null:
			water_world = tree.get_first_node_in_group("water_world")

	var count_before := _nodes.size() + burning_cells.size()
	var damage_centers: Array = []
	var consumed: Array[Vector3i] = []
	var expired_cells: Array[Vector3i] = []
	var attached_local := visual_parent != null and is_instance_valid(visual_parent)

	# 1. Step burning cell fuel & water extinguishing
	var cells: Array = burning_cells.keys()
	cells.sort_custom(func(a: Vector3i, b: Vector3i) -> bool:
		if a.y != b.y: return a.y < b.y
		if a.z != b.z: return a.z < b.z
		return a.x < b.x
	)
	for cell_value: Variant in cells:
		var cell: Vector3i = cell_value
		if not host.has_cell(cell):
			expired_cells.append(cell)
			continue
		var world_pos := _cell_world(cell)
		if water_world != null and water_world.has_method("sample_water"):
			var w_sample: Variant = water_world.call("sample_water", world_pos)
			if w_sample is Dictionary and not (w_sample as Dictionary).is_empty():
				if float((w_sample as Dictionary).get("depth", 0.0)) >= 0.15:
					expired_cells.append(cell)
					continue
		burning_cells[cell] = float(burning_cells[cell]) - step
		if float(burning_cells[cell]) <= 0.0:
			if _cell_flammability(cell) >= SUSTAINED_FLAMMABILITY:
				consumed.append(cell)
			else:
				expired_cells.append(cell)

	# 2. Step VFireNode life, feed, placement growth, eating, spread, and drops
	var fire_count := _nodes.size()
	var life_throttle := maxf(float(fire_count) * 0.025, 0.05) * DECAY_RATE
	var new_spawns: Array[Dictionary] = []

	for node: VFireNode in _nodes:
		if not node.alive:
			continue
		node.age += step

		# Anchor removed or submerged -> extinguish node
		if not host.has_cell(node.anchor_cell):
			node.alive = false
			continue
		var n_world := visual_parent.to_global(node.local_pos) if attached_local else node.local_pos
		if water_world != null and water_world.has_method("sample_water"):
			var ws: Variant = water_world.call("sample_water", n_world)
			if ws is Dictionary and not (ws as Dictionary).is_empty():
				if float((ws as Dictionary).get("depth", 0.0)) >= 0.15:
					node.alive = false
					continue

		damage_centers.append(n_world)

		# Feed from flammable anchor cell (and neighboring cells within base_radius)
		var flam := _cell_flammability(node.anchor_cell)
		if flam >= SUSTAINED_FLAMMABILITY and burning_cells.has(node.anchor_cell):
			node.feed += flam * (1.4 + float(node.state) * 0.55) * step
			# Also feed from nearby flammable blocks inside the fire's footprint
			if node.state >= 2:
				var r_cells := mini(int(ceil(node.base_radius())), 2)
				for ox in range(-r_cells, r_cells + 1):
					for oz in range(-r_cells, r_cells + 1):
						if ox == 0 and oz == 0:
							continue
						var nc := node.anchor_cell + Vector3i(ox, 0, oz)
						if host.has_cell(nc) and _cell_flammability(nc) >= SUSTAINED_FLAMMABILITY:
							node.feed += _cell_flammability(nc) * 0.32 * step
							if not burning_cells.has(nc) and burning_cells.size() < max_burning_cells:
								burning_cells[nc] = burn_fuel

		# Transfer feed -> life and apply vFire decay
		var take_feed := minf(_rng.randf_range(0.25, 0.55) * node.feed + 0.35 * step, node.feed)
		node.feed -= take_feed
		if node.is_prioritized(_sim_clock):
			node.change_life(node.life + take_feed)
		else:
			var decay := 1.0 - DECAY_RATE * step
			node.change_life(node.life * decay + take_feed - life_throttle)
			if node.life <= 0.15:
				node.alive = false
				continue

		# Non-flammable surface fire expires when its anchor cell expires
		if flam < SUSTAINED_FLAMMABILITY and not burning_cells.has(node.anchor_cell):
			node.alive = false
			continue

		# Update growth state with vFire ImprovePlacement surface validation
		var target_state := VFireNode.life_to_state(node.life)
		if target_state != node.state:
			if target_state <= node.state_down and target_state > node.state_up:
				var grew := false
				while target_state > node.state_up:
					var res := node.improve_placement(target_state, host)
					if bool(res.get("ok", false)):
						node.state_up = target_state
						node.local_pos = res["pos"] as Vector3
						grew = true
						break
					if target_state <= 1:
						break
					node.state_down = target_state - 1
					target_state = node.state_down
				if not grew and target_state > node.state_down:
					target_state = node.state_down
			node.state = clampi(target_state, 1, node.state_down)

		# Place pixelated scorch mark once established
		if not node.scorch_placed and (node.age >= 1.5 or node.state >= 2):
			node.scorch_placed = true
			_add_scorch_mark(node)

		# vFire EatThink: larger fire eats nearby smaller fire in same cluster
		if node.cluster != null:
			var eat_r := node.base_radius() * 0.70
			var eat_r_sq := eat_r * eat_r
			for other: VFireNode in node.cluster.fires:
				if other == node or not other.alive:
					continue
				if node.state > other.state and node.local_pos.distance_squared_to(other.local_pos) <= eat_r_sq:
					node.eat(other)
					break

		# vFire DropThink: ceiling/overhang fire can drip a VFireBall
		if not node.cant_drop and node.normal.y < 0.25 and _balls.size() < MAX_FIRE_BALLS:
			if _rng.randf() < 0.14:
				var drop_pos := node.local_pos + node.normal * 0.12
				var below_cell := _pos_to_cell(drop_pos + Vector3.DOWN * 0.35)
				if not host.has_cell(below_cell):
					var ball_vel := node.normal * 0.6 + Vector3(_rng.randf_range(-0.4, 0.4), -0.3, _rng.randf_range(-0.4, 0.4))
					spawn_fireball(drop_pos, ball_vel, maxf(node.life * 0.35, 1.5), maxf(node.feed * 0.35, 2.5))
				else:
					node.cant_drop = true

		# vFire SpreadThink: upward convection + angular-momentum surface spread
		if flam >= SUSTAINED_FLAMMABILITY and _nodes.size() + new_spawns.size() < mini(MAX_FIRE_NODES, max_burning_cells):
			if _rng.randf() < clampf(flam * 0.55, 0.08, 0.75):
				var spread_res := _compute_spread_target(node)
				if not spread_res.is_empty():
					new_spawns.append(spread_res)

	# 3. Apply new spread spawns
	for sp: Dictionary in new_spawns:
		var spreader: VFireNode = sp["spreader"] as VFireNode
		var child := create_vfire(
			sp["pos"] as Vector3,
			sp["normal"] as Vector3,
			sp["cell"] as Vector3i,
			float(sp["feed"]),
			spreader
		)
		if child != null and sp.has("spread_angle"):
			child.spread_angle = float(sp["spread_angle"])

	# 4. Prune dead nodes & refresh clusters
	var ni := _nodes.size() - 1
	while ni >= 0:
		if not _nodes[ni].alive:
			if _nodes[ni].cluster != null:
				_nodes[ni].cluster.remove_fire(_nodes[ni])
			_nodes.remove_at(ni)
		ni -= 1

	var ci := _clusters.size() - 1
	while ci >= 0:
		_clusters[ci].refresh(step, host, _wind_dir)
		if _clusters[ci].is_empty():
			_clusters.remove_at(ci)
		ci -= 1

	# 5. Damage nearby health targets
	if not damage_centers.is_empty():
		Explosion.damage_area_clustered(
			self,
			damage_centers,
			damage_radius,
			damage_per_tick
		)

	# 6. Clear expired cells
	for cell: Vector3i in expired_cells:
		burning_cells.erase(cell)
		if host != null and host.has_method("remove_voxel_light_emitter"):
			host.call("remove_voxel_light_emitter", cell + Vector3i.UP)
		_prune_scorch_for_cell(cell)

	# 7. Inject smoke into HazardWorld
	if not burning_cells.is_empty():
		_inject_smoke(burning_cells.keys())

	# 8. Consume burned-out flammable cells into ash panels
	if not consumed.is_empty():
		for cell: Vector3i in consumed:
			burning_cells.erase(cell)
			_prune_scorch_for_cell(cell)
			for n: VFireNode in _nodes:
				if n.anchor_cell == cell:
					n.alive = false
		_notify_hazard_fire_changed()
		if consume_callback.is_valid():
			consume_callback.call(consumed)
		else:
			_consume_cells(consumed)
		if is_instance_valid(self) and _host_valid():
			_refresh_visual()
		return

	if (_nodes.size() + burning_cells.size()) != count_before or not expired_cells.is_empty():
		_notify_hazard_fire_changed()
	_refresh_visual()


func _step_balls(delta: float) -> void:
	var i := _balls.size() - 1
	while i >= 0:
		var ball := _balls[i]
		_pool.emit_from_ball(ball, delta, _rng)
		var hit := ball.step(delta, host, _rng)
		if not hit.is_empty():
			var cell: Vector3i = hit["cell"] as Vector3i
			if host.has_cell(cell):
				var flam := _cell_flammability(cell)
				var feed_val := ball.feed_carry if flam >= SUSTAINED_FLAMMABILITY else 0.0
				create_vfire(hit["pos"] as Vector3, hit["normal"] as Vector3, cell, feed_val, null)
		if not ball.alive:
			_balls.remove_at(i)
		i -= 1


## Computes either an upward convective spread target (~57.5%) or an angular-momentum
## ground/surface spread target (~42.5%), mirroring vFire's SpreadThink.
func _compute_spread_target(node: VFireNode) -> Dictionary:
	var r := node.base_radius()
	if _rng.randf() < 0.575:
		# Upward convection + wind + random
		var exposure := node.cluster.wind_exposure if node.cluster != null else 0.5
		var dir := (
			Vector3.UP
			+ Vector3(_wind_dir.x, 0.0, _wind_dir.y) * exposure * 0.6
			+ Vector3(_rng.randf_range(-0.85, 0.85), _rng.randf_range(-0.2, 0.6), _rng.randf_range(-0.85, 0.85))
		).normalized()
		var dist := maxf(r * 1.45, 1.05)
		return _voxel_ray_spread(node.local_pos + node.normal * 0.12, dir, dist, node, -1.0)

	# Ground/surface spread with angular momentum (spread_angle +- 60 deg)
	if node.spread_angle < 0.0:
		node.spread_angle = _rng.randf() * TAU
	var tangents := node.surface_tangents()
	var right: Vector3 = tangents[0]
	var bitan: Vector3 = tangents[1]
	var mul := maxf(r * _rng.randf_range(0.80, 1.15), 0.72)
	var lat := (right * cos(node.spread_angle) + bitan * sin(node.spread_angle)) * mul
	var probe_start := node.local_pos + lat + node.normal * 0.35
	var hit := _voxel_ray_spread(probe_start, -node.normal, maxf(mul, 1.1), node, node.spread_angle)
	if hit.is_empty():
		node.spread_angle = -1.0
		return {}
	var delta_ang := _rng.randf_range(-PI / 3.0, PI / 3.0)
	hit["spread_angle"] = fposmod(node.spread_angle + delta_ang, TAU)
	node.spread_angle = fposmod(node.spread_angle - delta_ang, TAU)
	return hit


func _voxel_ray_spread(
	origin: Vector3,
	dir: Vector3,
	max_dist: float,
	spreader: VFireNode,
	spread_ang: float
) -> Dictionary:
	var steps := maxi(int(ceil(max_dist / 0.25)), 3)
	var step_len := max_dist / float(steps)
	var prev_pos := origin
	var prev_cell := _pos_to_cell(origin)
	for s in range(1, steps + 1):
		var p := origin + dir * (float(s) * step_len)
		var cell := _pos_to_cell(p)
		if host.has_cell(cell):
			if cell == spreader.anchor_cell:
				return {}
			var flam := _cell_flammability(cell)
			if flam <= MIN_FLAMMABILITY:
				return {}
			var n := VFireBall._estimate_hit_normal(prev_cell, cell, dir)
			var res := {
				"pos": prev_pos,
				"normal": n,
				"cell": cell,
				"feed": clampf(spreader.feed * 0.35 + flam * 4.5, 1.5, burn_fuel * 1.8),
				"spreader": spreader,
			}
			if spread_ang >= 0.0:
				res["spread_angle"] = spread_ang
			return res
		prev_pos = p
		prev_cell = cell
	return {}


func _pos_to_cell(lpos: Vector3) -> Vector3i:
	if host.is_sublevel():
		return VFireNode._local_to_cell(lpos, host)
	return host.world_to_cell(lpos)


func _cell_flammability(cell: Vector3i) -> float:
	if not _host_valid():
		return 0.0
	var library := host.mesh_library()
	if library == null or not host.has_cell(cell):
		return 0.0
	var item: int = host.item_at(cell)
	if item < 0:
		return 0.0
	if _flammability_cache.has(item):
		return float(_flammability_cache[item])
	var value := BLOCK_MATERIALS.flammability_for_item(
		String(library.get_item_name(item))
	)
	_flammability_cache[item] = value
	return value


func _consume_cells(cells: Array[Vector3i]) -> void:
	if not _host_valid() or cells.is_empty():
		return

	var ash_item := _ash_panel_item()
	if ash_item < 0:
		host.remove_cells(cells)
		return

	var removing_set: Dictionary = {}
	for cell: Vector3i in cells:
		removing_set[cell] = true

	var landing: Dictionary = {}
	for cell: Vector3i in cells:
		var target: Variant = _ash_landing_cell(cell, removing_set)
		if target != null:
			landing[target] = true

	var ash_cells: Array[Vector3i] = []
	if not landing.is_empty():
		ash_cells.assign(landing.keys())

	if grid != null and is_instance_valid(grid) and grid.has_method("replace_blocks"):
		grid.replace_blocks(cells, ash_cells, ash_item, 0)
	else:
		host.remove_cells(cells)
		if not ash_cells.is_empty():
			host.place_cells(ash_cells, ash_item, 0)

	# Falling embers can ignite flammable surfaces below
	for cell: Vector3i in ash_cells:
		if burning_cells.size() >= max_burning_cells:
			break
		var support := cell + Vector3i.DOWN
		if burning_cells.has(support) or not host.has_cell(support):
			continue
		var flammability := _cell_flammability(support)
		if flammability > MIN_FLAMMABILITY:
			ignite_cell(support)


func _ash_landing_cell(start: Vector3i, removing_set: Dictionary = {}) -> Variant:
	var cell := start
	for _index in ASH_SCAN_LIMIT:
		if host.has_cell(cell) and not removing_set.has(cell):
			return null
		var below := cell + Vector3i.DOWN
		if host.has_cell(below) and not removing_set.has(below):
			return cell
		cell = below
	return null


func _ash_panel_item() -> int:
	if _ash_item != -2:
		return _ash_item
	_ash_item = -1
	if not _host_valid():
		return _ash_item
	var library := host.mesh_library()
	if library == null:
		return _ash_item
	for id: int in library.get_item_list():
		if String(library.get_item_name(id)) == ASH_PANEL_NAME:
			_ash_item = id
			return _ash_item
	for id: int in library.get_item_list():
		var lower := String(library.get_item_name(id)).to_lower()
		if "panel" in lower and "ash" in lower:
			_ash_item = id
			return _ash_item
	return _ash_item


func _inject_smoke(cells: Array) -> void:
	if cells.is_empty() or not is_inside_tree():
		return
	var hazard := get_tree().get_first_node_in_group("hazard_world")
	if hazard == null:
		return
	var stride := maxi(
		1,
		int(ceil(float(cells.size()) / float(SMOKE_SAMPLES_PER_TICK)))
	)
	var positions: Array = []
	var index := 0
	for cell_value: Variant in cells:
		if index % stride == 0:
			var cell: Vector3i = cell_value
			positions.append(_cell_world(cell) + Vector3.UP * 0.8)
		index += 1
	if positions.is_empty():
		return
	if hazard.has_method("add_smoke_batch"):
		hazard.call("add_smoke_batch", positions, 0.35, 0.9)
	elif hazard.has_method("add_smoke"):
		for pos: Vector3 in positions:
			hazard.call("add_smoke", pos, 0.35, 0.9)


func _notify_hazard_fire_changed() -> void:
	if not is_inside_tree():
		return
	var tree := get_tree()
	if tree == null:
		return
	var hazard := tree.get_first_node_in_group("hazard_world")
	if hazard != null and hazard.has_method("mark_fire_dirty"):
		hazard.call("mark_fire_dirty")


func _cell_world(cell: Vector3i) -> Vector3:
	if not _host_valid():
		return Vector3.ZERO
	return host.cell_center(cell)


func _cell_visual_pos(cell: Vector3i) -> Vector3:
	if not _host_valid():
		return Vector3.ZERO
	if visual_parent != null and is_instance_valid(visual_parent):
		return host.cell_center_local(cell)
	return host.cell_center(cell)


func _add_scorch_mark(node: VFireNode) -> void:
	var diam := clampf(node.base_radius() * 2.2, 0.55, 2.4)
	# Replace existing scorch on same anchor cell if smaller
	for m: Dictionary in _scorch_marks:
		if (m["cell"] as Vector3i) == node.anchor_cell:
			m["diam"] = maxf(float(m["diam"]), diam)
			m["darkness"] = minf(float(m["darkness"]) + 0.25, 0.95)
			_scorch_dirty = true
			return
	if _scorch_marks.size() >= MAX_SCORCH_MARKS:
		_scorch_marks.pop_front()
	_scorch_marks.append({
		"pos": node.local_pos,
		"normal": node.normal,
		"cell": node.anchor_cell,
		"diam": diam,
		"darkness": clampf(0.45 + float(node.state) * 0.1, 0.45, 0.95),
		"seed": node.seed_val,
	})
	_scorch_dirty = true


func _prune_scorch_for_cell(cell: Vector3i) -> void:
	var i := _scorch_marks.size() - 1
	while i >= 0:
		if (_scorch_marks[i]["cell"] as Vector3i) == cell:
			_scorch_marks.remove_at(i)
			_scorch_dirty = true
		i -= 1


func _process(delta: float) -> void:
	var has_active := not _nodes.is_empty() or not _balls.is_empty() or not _pool.is_empty()
	if not has_active:
		for l in _lights:
			if is_instance_valid(l):
				l.visible = false
		_refresh_visual()
		set_process(false)
		return

	# Fair emission budget scaling so many simultaneous fires share the pool evenly
	var total_rate := 0.0
	for node: VFireNode in _nodes:
		if node.alive:
			var s_idx := clampi(node.state - 1, 0, VFireNode.MAX_STATE - 1)
			total_rate += VFireNode.BASE_EMIT_RATES[s_idx] + VFireNode.FLAME_EMIT_RATES[s_idx]
			if embers_enabled:
				total_rate += VFireNode.EMBER_EMIT_RATES[s_idx]
	# Target steady-state occupancy (~0.85s average particle lifetime) <= 90% of MAX_PARTICLES
	var rate_scale := 1.0
	if total_rate > 1.0:
		rate_scale = clampf((float(VFireParticlePool.MAX_PARTICLES) * 0.90) / (total_rate * 0.85), 0.15, 1.0)

	# Emit new stateful particles from live VFireNodes
	for node: VFireNode in _nodes:
		if node.alive:
			_pool.emit_from_node(node, delta, embers_enabled, _rng, rate_scale)

	# Step stateful particle physics (buoyancy, inward pull, curl, wind, voxel ceiling deflection)
	_pool.step(delta, host, _wind_dir, _wind_strength)

	# Upload updated particle buffers to per-chunk MultiMeshInstance3D
	_upload_particle_buffers()

	# Flicker cluster OmniLight3D nodes
	if lights_enabled:
		var t := Time.get_ticks_msec() * 0.008
		for i in _lights.size():
			var l := _lights[i]
			if not is_instance_valid(l) or not l.visible:
				continue
			var base_e := _light_base_energies[i] if i < _light_base_energies.size() else _base_light_energy
			var ph := float(i) * 1.9
			l.light_energy = base_e * (
				0.86 + 0.14 * sin(t + ph) + 0.07 * sin(t * 2.7 + 1.4 + ph)
			)


func _refresh_visual() -> void:
	if not _host_valid():
		return
	var any_fire := not _nodes.is_empty() or not _pool.is_empty() or not _balls.is_empty()
	if not any_fire:
		if is_instance_valid(_visual):
			_visual.visible = false
		if is_instance_valid(_glow_visual):
			_glow_visual.visible = false
		for key: Variant in _chunk_visuals:
			var node: MultiMeshInstance3D = (_chunk_visuals[key] as Dictionary).get("node") as MultiMeshInstance3D
			if is_instance_valid(node):
				node.visible = false
		for key: Variant in _chunk_glow_visuals:
			var gnode: MultiMeshInstance3D = (_chunk_glow_visuals[key] as Dictionary).get("node") as MultiMeshInstance3D
			if is_instance_valid(gnode):
				gnode.visible = false
		for l in _lights:
			if is_instance_valid(l):
				l.visible = false
		if _scorch_dirty:
			_upload_scorch_buffer()
		set_process(false)
		return

	_ensure_fire_material_and_light()
	_upload_particle_buffers()
	_upload_glow_buffers()
	if _scorch_dirty:
		_upload_scorch_buffer()
	_update_cluster_lights()
	set_process(true)


func _upload_particle_buffers() -> void:
	if not _host_valid():
		return
	var attached_local := visual_parent != null and is_instance_valid(visual_parent)

	if attached_local:
		_ensure_fire_visual()
		var max_cap := _multimesh.instance_count
		var write_idx := 0
		var minimum := Vector3.INF
		var maximum := -Vector3.INF
		# Layer-ordered packing (Base -> Flames -> Embers) prevents draw-order popping
		for target_layer in 3:
			for i in _pool.count:
				if write_idx >= max_cap:
					break
				if _pool.layer[i] != target_layer:
					continue
				var p := _pool.pos[i]
				minimum = minimum.min(p)
				maximum = maximum.max(p)
				_pool.write_to_multimesh(_multimesh, write_idx, i)
				write_idx += 1
		_multimesh.visible_instance_count = write_idx
		_visual.visible = write_idx > 0
		if _visual.visible:
			_visual.custom_aabb = AABB(
				minimum - Vector3(2.5, 1.5, 2.5),
				(maximum - minimum) + Vector3(5.0, 5.0, 5.0)
			)
		return

	# Bucket active world particles by 16x16 chunk for tight AABB distance sorting
	var buckets: Dictionary = {}
	for i in _pool.count:
		var p := _pool.pos[i]
		var ck := Vector2i(floori(p.x / 16.0), floori(p.z / 16.0))
		if not buckets.has(ck):
			buckets[ck] = []
		(buckets[ck] as Array).append(i)

	for ck_var: Variant in _chunk_visuals.keys():
		if not buckets.has(ck_var):
			var snode: MultiMeshInstance3D = (_chunk_visuals[ck_var] as Dictionary).get("node") as MultiMeshInstance3D
			if is_instance_valid(snode):
				snode.visible = false

	for ck_var: Variant in buckets:
		var ck: Vector2i = ck_var
		var indices: Array = buckets[ck]
		var entry: Dictionary = _ensure_chunk_fire_visual(ck, indices.size())
		var bnode: MultiMeshInstance3D = entry["node"] as MultiMeshInstance3D
		var bmm: MultiMesh = entry["mm"] as MultiMesh
		var cap: int = mini(indices.size(), bmm.instance_count)
		var bmin := Vector3.INF
		var bmax := -Vector3.INF
		var bi := 0
		# Layer-ordered packing (Base -> Flames -> Embers) prevents draw-order popping
		for target_layer in 3:
			for raw_idx: Variant in indices:
				if bi >= cap:
					break
				var pidx: int = int(raw_idx)
				if _pool.layer[pidx] != target_layer:
					continue
				var p := _pool.pos[pidx]
				bmin = bmin.min(p)
				bmax = bmax.max(p)
				_pool.write_to_multimesh(bmm, bi, pidx)
				bi += 1
		bmm.visible_instance_count = bi
		bnode.visible = bi > 0
		if bnode.visible:
			if _visual == null or not is_instance_valid(_visual):
				_visual = bnode
			bnode.custom_aabb = AABB(
				bmin - Vector3(2.0, 1.5, 2.0),
				(bmax - bmin) + Vector3(4.0, 4.0, 4.0)
			)


func _upload_glow_buffers() -> void:
	var attached_local := visual_parent != null and is_instance_valid(visual_parent)
	if not glow_enabled or _nodes.is_empty():
		if is_instance_valid(_glow_visual):
			_glow_visual.visible = false
		for ck_var: Variant in _chunk_glow_visuals:
			var gsnode: MultiMeshInstance3D = (_chunk_glow_visuals[ck_var] as Dictionary).get("node") as MultiMeshInstance3D
			if is_instance_valid(gsnode):
				gsnode.visible = false
		return

	if attached_local:
		_ensure_fire_visual()
		var gidx := 0
		var minimum := Vector3.INF
		var maximum := -Vector3.INF
		for node: VFireNode in _nodes:
			if not node.alive or gidx >= _glow_multimesh.instance_count:
				continue
			var mag := clampf(float(node.state) / float(VFireNode.MAX_STATE), 0.22, 1.0)
			minimum = minimum.min(node.local_pos)
			maximum = maximum.max(node.local_pos)
			_glow_multimesh.set_instance_transform(gidx, Transform3D(Basis.IDENTITY, node.local_pos))
			_glow_multimesh.set_instance_custom_data(gidx, Color(node.seed_val, mag, node.base_radius(), 0.0))
			gidx += 1
		_glow_multimesh.visible_instance_count = gidx
		_glow_visual.visible = gidx > 0
		if _glow_visual.visible:
			_glow_visual.custom_aabb = AABB(
				minimum - Vector3(3.0, 2.0, 3.0),
				(maximum - minimum) + Vector3(6.0, 6.0, 6.0)
			)
		return

	var gbuckets: Dictionary = {}
	for node: VFireNode in _nodes:
		if not node.alive:
			continue
		var ck := Vector2i(floori(node.local_pos.x / 16.0), floori(node.local_pos.z / 16.0))
		if not gbuckets.has(ck):
			gbuckets[ck] = []
		(gbuckets[ck] as Array).append(node)

	for ck_var: Variant in _chunk_glow_visuals.keys():
		if not gbuckets.has(ck_var):
			var gsnode: MultiMeshInstance3D = (_chunk_glow_visuals[ck_var] as Dictionary).get("node") as MultiMeshInstance3D
			if is_instance_valid(gsnode):
				gsnode.visible = false

	for ck_var: Variant in gbuckets:
		var ck: Vector2i = ck_var
		var gnodes: Array = gbuckets[ck]
		var gentry: Dictionary = _ensure_chunk_glow_visual(ck, gnodes.size())
		var gnode: MultiMeshInstance3D = gentry["node"] as MultiMeshInstance3D
		var gmm: MultiMesh = gentry["mm"] as MultiMesh
		var gcap: int = mini(gnodes.size(), gmm.instance_count)
		var bmin := Vector3.INF
		var bmax := -Vector3.INF
		for gi in gcap:
			var fn: VFireNode = gnodes[gi] as VFireNode
			var mag := clampf(float(fn.state) / float(VFireNode.MAX_STATE), 0.22, 1.0)
			bmin = bmin.min(fn.local_pos)
			bmax = bmax.max(fn.local_pos)
			gmm.set_instance_transform(gi, Transform3D(Basis.IDENTITY, fn.local_pos))
			gmm.set_instance_custom_data(gi, Color(fn.seed_val, mag, fn.base_radius(), 0.0))
		gmm.visible_instance_count = gcap
		gnode.visible = gcap > 0
		if gnode.visible:
			gnode.custom_aabb = AABB(
				bmin - Vector3(3.0, 2.0, 3.0),
				(bmax - bmin) + Vector3(6.0, 6.0, 6.0)
			)


func _upload_scorch_buffer() -> void:
	_scorch_dirty = false
	if _scorch_marks.is_empty():
		if is_instance_valid(_scorch_visual):
			_scorch_visual.visible = false
		return
	_ensure_fire_material_and_light()
	_ensure_scorch_visual()
	var scount := mini(_scorch_marks.size(), _scorch_multimesh.instance_count)
	var smin := Vector3.INF
	var smax := -Vector3.INF
	for i in scount:
		var m: Dictionary = _scorch_marks[i]
		var p: Vector3 = m["pos"] as Vector3
		var n: Vector3 = (m["normal"] as Vector3).normalized()
		var diam: float = float(m["diam"])
		var ref := Vector3.FORWARD if absf(n.y) > 0.85 else Vector3.UP
		var right := ref.cross(n).normalized()
		var up := n.cross(right).normalized()
		# QuadMesh lies in XY with +Z normal -> align +Z with surface normal
		var basis := Basis(right * diam, up * diam, n)
		var lifted := p + n * 0.015
		smin = smin.min(lifted)
		smax = smax.max(lifted)
		_scorch_multimesh.set_instance_transform(i, Transform3D(basis, lifted))
		_scorch_multimesh.set_instance_custom_data(
			i,
			Color(float(m["seed"]), float(m["darkness"]), diam, 0.0)
		)
	_scorch_multimesh.visible_instance_count = scount
	_scorch_visual.visible = scount > 0
	if _scorch_visual.visible:
		_scorch_visual.custom_aabb = AABB(
			smin - Vector3(2.0, 2.0, 2.0),
			(smax - smin) + Vector3(4.0, 4.0, 4.0)
		)


## Builds a single runtime-generated 128x128 smooth 2-octave seamless FBM noise
## texture shared by all WorldFire instances for clean, cohesive flame contours.
static func _get_or_create_fire_noise() -> NoiseTexture2D:
	if _shared_fire_noise != null:
		return _shared_fire_noise
	var fnl := FastNoiseLite.new()
	fnl.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	fnl.seed = 407
	fnl.frequency = 0.045
	fnl.fractal_type = FastNoiseLite.FRACTAL_FBM
	fnl.fractal_octaves = 2
	fnl.fractal_lacunarity = 2.0
	fnl.fractal_gain = 0.45
	var tex := NoiseTexture2D.new()
	tex.width = 128
	tex.height = 128
	tex.seamless = true
	tex.generate_mipmaps = false
	tex.noise = fnl
	_shared_fire_noise = tex
	return tex


static func _build_fire_mesh() -> QuadMesh:
	var quad := QuadMesh.new()
	quad.size = Vector2.ONE
	return quad


func _update_cluster_lights() -> void:
	if _lights.is_empty():
		return
	if not lights_enabled or _clusters.is_empty():
		for l in _lights:
			if is_instance_valid(l):
				l.visible = false
		return

	# Prioritize largest fire clusters (matching vFire's state-prioritized lightCalls)
	var sorted_clusters: Array[VFireCluster] = _clusters.duplicate()
	sorted_clusters.sort_custom(func(a: VFireCluster, b: VFireCluster) -> bool:
		return a.max_state > b.max_state
	)

	var attached_local := visual_parent != null and is_instance_valid(visual_parent)
	for i in _lights.size():
		var l := _lights[i]
		if not is_instance_valid(l):
			continue
		if i < sorted_clusters.size() and not sorted_clusters[i].is_empty():
			var c := sorted_clusters[i]
			var y_off := 0.45 + float(c.max_state) * 0.18
			if attached_local:
				l.position = c.center + Vector3.UP * y_off
			else:
				l.global_position = c.center + Vector3.UP * y_off
			var energy := clampf(1.15 + float(c.max_state) * 0.32 + sqrt(float(c.fires.size())) * 0.18, 1.15, 3.6)
			_light_base_energies[i] = energy
			l.light_energy = energy
			l.omni_range = clampf(4.2 + float(c.max_state) * 1.15, 4.2, 13.0)
			l.visible = true
		else:
			l.visible = false
	_base_light_energy = _light_base_energies[0] if _light_base_energies.size() > 0 else 1.5


func _ensure_fire_material_and_light() -> void:
	if _fire_mesh == null:
		_fire_mesh = _build_fire_mesh()
	if _material == null:
		_material = ShaderMaterial.new()
		_material.shader = FIRE_SHADER
		_material.render_priority = RenderOrder.WORLD_TRANSPARENT
		_material.set_shader_parameter("noise_texture", _get_or_create_fire_noise())
	if _glow_material == null:
		_glow_material = ShaderMaterial.new()
		_glow_material.shader = FIRE_GLOW_SHADER
		_glow_material.render_priority = RenderOrder.WORLD_TRANSPARENT
	if _scorch_material == null:
		_scorch_material = ShaderMaterial.new()
		_scorch_material.shader = FIRE_SCORCH_SHADER
		_scorch_material.render_priority = RenderOrder.UNDERWATER_CAUSTICS
		_scorch_material.set_shader_parameter("noise_texture", _get_or_create_fire_noise())
	if _lights.is_empty():
		_light_base_energies.resize(MAX_FIRE_LIGHTS)
		for i in MAX_FIRE_LIGHTS:
			var l := OmniLight3D.new()
			l.name = "FireClusterLight_%d" % i
			l.light_color = Color(1.0, 0.40, 0.06, 1.0)
			l.light_energy = _base_light_energy
			l.omni_range = 4.5
			l.shadow_enabled = false
			l.visible = false
			_attach_visual(l)
			_lights.append(l)
			_light_base_energies[i] = _base_light_energy
		_light = _lights[0]


func _ensure_chunk_fire_visual(ck: Vector2i, min_capacity: int) -> Dictionary:
	var existing: Variant = _chunk_visuals.get(ck)
	if existing is Dictionary:
		var enode: MultiMeshInstance3D = (existing as Dictionary).get("node") as MultiMeshInstance3D
		var emm: MultiMesh = (existing as Dictionary).get("mm") as MultiMesh
		if is_instance_valid(enode) and emm != null:
			if emm.instance_count < min_capacity:
				emm.instance_count = maxi(min_capacity, 256)
			return existing as Dictionary

	var node := MultiMeshInstance3D.new()
	node.name = "WorldFire_%d_%d" % [ck.x, ck.y]
	node.top_level = true
	node.physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
	node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_custom_data = true
	mm.mesh = _fire_mesh
	mm.instance_count = maxi(min_capacity, 256)
	mm.visible_instance_count = 0
	node.multimesh = mm
	node.material_override = _material
	_attach_visual(node)
	var rec := {"node": node, "mm": mm}
	_chunk_visuals[ck] = rec
	return rec


func _ensure_chunk_glow_visual(ck: Vector2i, min_capacity: int) -> Dictionary:
	var existing: Variant = _chunk_glow_visuals.get(ck)
	if existing is Dictionary:
		var enode: MultiMeshInstance3D = (existing as Dictionary).get("node") as MultiMeshInstance3D
		var emm: MultiMesh = (existing as Dictionary).get("mm") as MultiMesh
		if is_instance_valid(enode) and emm != null:
			if emm.instance_count < min_capacity:
				emm.instance_count = maxi(min_capacity, 32)
			return existing as Dictionary

	var node := MultiMeshInstance3D.new()
	node.name = "WorldFireGlow_%d_%d" % [ck.x, ck.y]
	node.top_level = true
	node.physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
	node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_custom_data = true
	mm.mesh = _fire_mesh
	mm.instance_count = maxi(min_capacity, 32)
	mm.visible_instance_count = 0
	node.multimesh = mm
	node.material_override = _glow_material
	_attach_visual(node)
	var rec := {"node": node, "mm": mm}
	_chunk_glow_visuals[ck] = rec
	return rec


func _ensure_fire_visual() -> void:
	_ensure_fire_material_and_light()
	var attached_local := visual_parent != null and is_instance_valid(visual_parent)
	if _visual == null or not is_instance_valid(_visual):
		_visual = MultiMeshInstance3D.new()
		_visual.name = "SubLevelFire" if attached_local else "WorldFire"
		_visual.top_level = not attached_local
		_visual.physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
		_visual.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		_multimesh = MultiMesh.new()
		_multimesh.transform_format = MultiMesh.TRANSFORM_3D
		_multimesh.use_custom_data = true
		_multimesh.mesh = _fire_mesh
		_multimesh.instance_count = VFireParticlePool.MAX_PARTICLES
		_multimesh.visible_instance_count = 0
		_visual.multimesh = _multimesh
		_visual.material_override = _material
		_attach_visual(_visual)
	if _glow_visual == null or not is_instance_valid(_glow_visual):
		_glow_visual = MultiMeshInstance3D.new()
		_glow_visual.name = "SubLevelFireGlow" if attached_local else "WorldFireGlow"
		_glow_visual.top_level = not attached_local
		_glow_visual.physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
		_glow_visual.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		_glow_multimesh = MultiMesh.new()
		_glow_multimesh.transform_format = MultiMesh.TRANSFORM_3D
		_glow_multimesh.use_custom_data = true
		_glow_multimesh.mesh = _fire_mesh
		_glow_multimesh.instance_count = MAX_FIRE_NODES
		_glow_multimesh.visible_instance_count = 0
		_glow_visual.multimesh = _glow_multimesh
		_glow_visual.material_override = _glow_material
		_attach_visual(_glow_visual)


func _ensure_scorch_visual() -> void:
	if _scorch_visual != null and is_instance_valid(_scorch_visual):
		return
	var attached_local := visual_parent != null and is_instance_valid(visual_parent)
	_scorch_visual = MultiMeshInstance3D.new()
	_scorch_visual.name = "SubLevelFireScorch" if attached_local else "WorldFireScorch"
	_scorch_visual.top_level = not attached_local
	_scorch_visual.physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
	_scorch_visual.sorting_offset = -0.5
	_scorch_visual.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_scorch_multimesh = MultiMesh.new()
	_scorch_multimesh.transform_format = MultiMesh.TRANSFORM_3D
	_scorch_multimesh.use_custom_data = true
	_scorch_multimesh.mesh = _fire_mesh
	_scorch_multimesh.instance_count = MAX_SCORCH_MARKS
	_scorch_multimesh.visible_instance_count = 0
	_scorch_visual.multimesh = _scorch_multimesh
	_scorch_visual.material_override = _scorch_material
	_attach_visual(_scorch_visual)


func _attach_visual(node: Node) -> void:
	if visual_parent != null and is_instance_valid(visual_parent):
		visual_parent.add_child(node)
		return
	if get_tree() == null:
		return
	if get_tree().current_scene != null:
		get_tree().current_scene.add_child(node)
	else:
		get_tree().root.add_child(node)


func _exit_tree() -> void:
	var freed_visual := false
	for key: Variant in _chunk_visuals:
		var node: MultiMeshInstance3D = (_chunk_visuals[key] as Dictionary).get("node") as MultiMeshInstance3D
		if is_instance_valid(node):
			if node == _visual:
				freed_visual = true
			node.queue_free()
	_chunk_visuals.clear()
	for key: Variant in _chunk_glow_visuals:
		var gnode: MultiMeshInstance3D = (_chunk_glow_visuals[key] as Dictionary).get("node") as MultiMeshInstance3D
		if is_instance_valid(gnode):
			gnode.queue_free()
	_chunk_glow_visuals.clear()
	if not freed_visual and is_instance_valid(_visual):
		_visual.queue_free()
	_visual = null
	if is_instance_valid(_glow_visual):
		_glow_visual.queue_free()
	_glow_visual = null
	if is_instance_valid(_scorch_visual):
		_scorch_visual.queue_free()
	_scorch_visual = null
	for l in _lights:
		if is_instance_valid(l):
			l.queue_free()
	_lights.clear()
	_light = null
