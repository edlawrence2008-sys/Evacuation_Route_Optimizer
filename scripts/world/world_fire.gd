class_name WorldFire
extends Node

## Cell-level fire for any VoxelCellHost (both the world NavGridMap and moving
## SubLevel rigid bodies). Stores burning cells, spreads through 6-neighbours,
## damages nearby health targets, injects smoke into HazardWorld, and consumes
## sustained fuel into ash panels.
##
## Any block can be ignited, but only materials with real flammability sustain a
## fire. Concrete/stone surface fires burn briefly and self-extinguish without
## spreading or consuming the block.

const BLOCK_MATERIALS = preload("res://scripts/block_materials.gd")
const FIRE_SHADER = preload("res://shaders/fire_procedural.gdshader")
const MAX_FIRE_LIGHTS: int = 3
const LIGHT_CLUSTER_DIST_SQ: float = 36.0 # 6.0 m cluster separation
const NEIGHBOURS_6: Array[Vector3i] = [
	Vector3i(0, 1, 0),
	Vector3i(0, -1, 0),
	Vector3i(1, 0, 0),
	Vector3i(-1, 0, 0),
	Vector3i(0, 0, 1),
	Vector3i(0, 0, -1),
]
const SIDE_DIRS: Array[Vector3i] = [
	Vector3i(1, 0, 0),
	Vector3i(-1, 0, 0),
	Vector3i(0, 0, 1),
	Vector3i(0, 0, -1),
]

const TICK_INTERVAL: float = 0.5
const BURN_FUEL: float = 6.0
## Flames on a non-fuel surface; long enough to see, short enough to self-clear.
const SURFACE_FUEL: float = 1.4
const DAMAGE_RADIUS: float = 2.0
const DAMAGE_PER_TICK: float = 5.0
## Spread only into materials above this value; concrete/stone stay fireproof.
const MIN_FLAMMABILITY: float = 0.04
## Materials at or above this value burn until consumed and leave ash.
const SUSTAINED_FLAMMABILITY: float = 0.15
## Chance per neighbour per tick = flammability * this.
const SPREAD_CHANCE_SCALE: float = 0.65
const MAX_BURNING_CELLS: int = 96
const MAX_FLAME_INSTANCES: int = MAX_BURNING_CELLS * 4
const ASH_PANEL_NAME: String = "Auto_Panel_Bottom_ash"
const ASH_SCAN_LIMIT: int = 32
const SMOKE_SAMPLES_PER_TICK: int = 3

var grid: NavGridMap = null
var host: VoxelCellHost = null
var visual_parent: Node3D = null
var burning_cells: Dictionary = {}

var max_burning_cells: int = MAX_BURNING_CELLS
var burn_fuel: float = BURN_FUEL
var damage_radius: float = DAMAGE_RADIUS
var damage_per_tick: float = DAMAGE_PER_TICK
## Optional override called with (consumed: Array[Vector3i]) when cells burn out.
var consume_callback: Callable = Callable()

var _accum: float = 0.0
var _visual: MultiMeshInstance3D = null
var _multimesh: MultiMesh = null
## Per-chunk MultiMeshInstance3D buckets for world fire (`visual_parent == null`)
## so each chunk's flames have a tight AABB and sort accurately against glass/water.
var _chunk_visuals: Dictionary = {}
var _material: ShaderMaterial = null
var _fire_mesh: ArrayMesh = null
var _light: OmniLight3D = null
var _lights: Array[OmniLight3D] = []
var _light_base_energies: PackedFloat32Array = PackedFloat32Array()
var _base_light_energy: float = 1.5

## item id -> flammability; avoids re-parsing material names every spread roll.
var _flammability_cache: Dictionary = {}
var _ash_item: int = -2
var _pending_spread: Dictionary = {}
var _rng := RandomNumberGenerator.new()


func _ready() -> void:
	var gd := _get_global_data()
	reset_determinism(int(gd.get("rng_seed")) if gd != null else 12345)
	if gd != null and gd.has_signal("spawning_reset") and not gd.is_connected("spawning_reset", _on_spawning_reset):
		gd.connect("spawning_reset", _on_spawning_reset)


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


func ignite_at_world(world_position: Vector3) -> bool:
	if not _host_valid():
		return false

	if host.is_sublevel():
		return ignite_cell(host.as_sublevel().nearest_cell_to_world(world_position))

	var cell := host.world_to_cell(world_position)
	if ignite_cell(cell):
		return true

	# A hit exactly on a face can round into the adjacent air cell. Search the
	# immediate neighbourhood for the solid block the player clicked.
	for x in range(-1, 2):
		for y in range(-1, 2):
			for z in range(-1, 2):
				if x == 0 and y == 0 and z == 0:
					continue
				if ignite_cell(cell + Vector3i(x, y, z)):
					return true
	return false


## Ignites the actual block under a world-space hit, using the hit normal so a
## face-aligned click does not round into the empty neighbouring cell.
func ignite_at_hit(world_position: Vector3, normal: Vector3) -> bool:
	if not _host_valid():
		return false

	var cell := host.hit_cell(world_position, normal)
	if ignite_cell(cell):
		return true

	# Fall back to the nearest solid cell around the contact point.
	return ignite_at_world(world_position)


func ignite_cell(cell: Vector3i) -> bool:
	if not _host_valid():
		return false
	if not host.has_cell(cell):
		return false
	if burning_cells.has(cell):
		return true
	if burning_cells.size() >= max_burning_cells:
		return false

	var flammability := _cell_flammability(cell)
	burning_cells[cell] = (
		burn_fuel if flammability >= SUSTAINED_FLAMMABILITY else SURFACE_FUEL
	)
	_notify_hazard_fire_changed()
	_refresh_visual()
	return true


func extinguish_all() -> void:
	var had := not burning_cells.is_empty()
	burning_cells.clear()
	if had:
		_notify_hazard_fire_changed()
	_refresh_visual()


func erase_burning_cell(cell: Vector3i) -> void:
	if burning_cells.erase(cell):
		_notify_hazard_fire_changed()
		_refresh_visual()


func extinguish_at_world(world_position: Vector3, radius: float) -> int:
	if not _host_valid() or burning_cells.is_empty():
		return 0
	var removed := 0
	var radius_sq := radius * radius
	for cell_value: Variant in burning_cells.keys():
		var cell: Vector3i = cell_value
		if _cell_world(cell).distance_squared_to(world_position) > radius_sq:
			continue
		burning_cells.erase(cell)
		removed += 1
	if removed > 0:
		_notify_hazard_fire_changed()
		_refresh_visual()
	return removed


func is_burning() -> bool:
	return not burning_cells.is_empty()


func get_damage_radius() -> float:
	return damage_radius


func get_burning_world_positions() -> Array[Vector3]:
	var positions: Array[Vector3] = []
	if not _host_valid() or burning_cells.is_empty():
		return positions
	for cell_value: Variant in burning_cells.keys():
		positions.append(_cell_world(cell_value as Vector3i))
	return positions


func refresh_visual() -> void:
	_refresh_visual()


func _physics_process(delta: float) -> void:
	step_fire(delta)


func step_fire(delta: float) -> void:
	if not _host_valid():
		burning_cells.clear()
		return
	if burning_cells.is_empty():
		return

	_accum += delta
	if _accum < TICK_INTERVAL:
		return
	var step := _accum
	_accum = 0.0

	var burning: Array = burning_cells.keys()
	burning.sort_custom(func(a: Vector3i, b: Vector3i) -> bool:
		if a.y != b.y: return a.y < b.y
		if a.z != b.z: return a.z < b.z
		return a.x < b.x
	)
	var count_before := burning_cells.size()
	var damage_centers: Array = []
	var consumed: Array[Vector3i] = []
	var expired: Array[Vector3i] = []
	var water_world: Node = null
	if is_inside_tree():
		var tree := get_tree()
		if tree != null:
			water_world = tree.get_first_node_in_group("water_world")
	_pending_spread.clear()

	for cell_value: Variant in burning:
		var cell: Vector3i = cell_value
		var world_pos := _cell_world(cell)
		# Water extinguishes submerged burning cells.
		if water_world != null and water_world.has_method("sample_water"):
			var w_sample: Variant = water_world.call("sample_water", world_pos)
			if w_sample is Dictionary and not (w_sample as Dictionary).is_empty():
				var depth := float((w_sample as Dictionary).get("depth", 0.0))
				if depth >= 0.15:
					expired.append(cell)
					continue
		burning_cells[cell] = float(burning_cells[cell]) - step
		damage_centers.append(world_pos)

		if burning_cells.size() + _pending_spread.size() < max_burning_cells:
			_try_spread(cell)

		if float(burning_cells[cell]) <= 0.0:
			if _cell_flammability(cell) >= SUSTAINED_FLAMMABILITY:
				consumed.append(cell)
			else:
				expired.append(cell)

	if not _pending_spread.is_empty():
		for next_cell: Vector3i in _pending_spread:
			if burning_cells.size() >= max_burning_cells:
				break
			if not burning_cells.has(next_cell):
				burning_cells[next_cell] = _pending_spread[next_cell]
		_pending_spread.clear()

	if not damage_centers.is_empty():
		Explosion.damage_area_clustered(
			self,
			damage_centers,
			damage_radius,
			damage_per_tick
		)

	for cell: Vector3i in expired:
		burning_cells.erase(cell)

	_inject_smoke(burning)

	if not consumed.is_empty():
		for cell: Vector3i in consumed:
			burning_cells.erase(cell)
		_notify_hazard_fire_changed()
		if consume_callback.is_valid():
			consume_callback.call(consumed)
		else:
			_consume_cells(consumed)
		if is_instance_valid(self) and _host_valid():
			_refresh_visual()
		return

	var topology_changed := (
		burning_cells.size() != count_before
		or not expired.is_empty()
	)
	if topology_changed:
		_notify_hazard_fire_changed()
	# Refresh on every 0.5 s fire tick so fuel-driven intensity visibly cools down.
	_refresh_visual()


func _try_spread(cell: Vector3i) -> void:
	if _cell_flammability(cell) < SUSTAINED_FLAMMABILITY:
		return
	var heat := float(burning_cells.get(cell, 0.0))
	if heat <= 0.6:
		return
	for offset: Vector3i in NEIGHBOURS_6:
		var neighbour: Vector3i = cell + offset
		if burning_cells.has(neighbour) or _pending_spread.has(neighbour) or not host.has_cell(neighbour):
			continue
		var flammability := _cell_flammability(neighbour)
		if flammability <= MIN_FLAMMABILITY:
			continue
		var chance := clampf(flammability * SPREAD_CHANCE_SCALE, 0.0, 0.85)
		if _rng.randf() < chance:
			var child_fuel := clampf(heat * 0.55, 1.5, burn_fuel * 0.85)
			_pending_spread[neighbour] = child_fuel
			heat = maxf(0.2, heat - 0.35)
			burning_cells[cell] = heat
			if burning_cells.size() + _pending_spread.size() >= max_burning_cells:
				return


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


## Removes burned blocks and places ash panels in a single grid pass, then
## lets falling embers ignite flammable surfaces underneath.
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

	# Ember gravity: falling ash/embers can ignite flammable surfaces below.
	for cell: Vector3i in ash_cells:
		if burning_cells.size() >= max_burning_cells:
			break
		var support := cell + Vector3i.DOWN
		if burning_cells.has(support) or not host.has_cell(support):
			continue
		var flammability := _cell_flammability(support)
		if flammability > MIN_FLAMMABILITY:
			burning_cells[support] = (
				burn_fuel * 0.6 if flammability >= SUSTAINED_FLAMMABILITY else SURFACE_FUEL
			)


## First empty cell above a solid block in this column, or null when the column
## has no floor within ASH_SCAN_LIMIT cells.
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


## Feed the same block smoke CA used by the gas/smoke tool, sampling a handful of
## burning cells per tick in one batch instead of adding one emitter per cell.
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


func _process(_delta: float) -> void:
	var any_visible := false
	var t := Time.get_ticks_msec() * 0.008
	for i in _lights.size():
		var l := _lights[i]
		if not is_instance_valid(l) or not l.visible:
			continue
		any_visible = true
		var base_e := _light_base_energies[i] if i < _light_base_energies.size() else _base_light_energy
		var ph := float(i) * 1.9
		l.light_energy = base_e * (
			0.88 + 0.12 * sin(t + ph) + 0.06 * sin(t * 2.7 + 1.4 + ph)
		)
	if not any_visible:
		set_process(false)


func _refresh_visual() -> void:
	if burning_cells.is_empty() or not _host_valid():
		if is_instance_valid(_visual):
			_visual.visible = false
		for key: Variant in _chunk_visuals:
			var entry: Dictionary = _chunk_visuals[key]
			var node: MultiMeshInstance3D = entry.get("node") as MultiMeshInstance3D
			if is_instance_valid(node):
				node.visible = false
		for l in _lights:
			if is_instance_valid(l):
				l.visible = false
		set_process(false)
		return

	var attached_local := visual_parent != null and is_instance_valid(visual_parent)
	_ensure_fire_material_and_light()

	var all_positions: Array[Vector3] = []
	var total_instances := 0

	if attached_local:
		_ensure_fire_visual()
		var max_instances := max_burning_cells * 4
		var instance_idx := 0
		var minimum := Vector3.INF
		var maximum := -Vector3.INF
		for cell_value: Variant in burning_cells:
			var cell: Vector3i = cell_value
			var pos := _cell_visual_pos(cell)
			minimum = minimum.min(pos)
			maximum = maximum.max(pos)
			all_positions.append(pos)
			var phase := fposmod(
				float(cell.x * 37 + cell.y * 61 + cell.z * 19) * 0.017,
				1.0
			)
			instance_idx = _append_flame_instances_into(
				_multimesh, cell, pos, phase, instance_idx, max_instances
			)
			if instance_idx >= max_instances:
				break
		_multimesh.visible_instance_count = instance_idx
		_visual.visible = instance_idx > 0
		if _visual.visible:
			_visual.custom_aabb = AABB(
				minimum - Vector3(2.0, 1.0, 2.0),
				(maximum - minimum) + Vector3(4.0, 4.0, 4.0)
			)
		total_instances = instance_idx
	else:
		# Bucket world flames by 16x16 chunk so each bucket has a tight AABB
		# for accurate distance sorting against CTM glass and water.
		var buckets: Dictionary = {}
		for cell_value: Variant in burning_cells:
			var cell: Vector3i = cell_value
			var ck := Vector2i(floori(float(cell.x) / 16.0), floori(float(cell.z) / 16.0))
			if not buckets.has(ck):
				buckets[ck] = []
			(buckets[ck] as Array).append(cell)

		for ck_var: Variant in _chunk_visuals.keys():
			if not buckets.has(ck_var):
				var stale: Dictionary = _chunk_visuals[ck_var]
				var snode: MultiMeshInstance3D = stale.get("node") as MultiMeshInstance3D
				if is_instance_valid(snode):
					snode.visible = false

		for ck_var: Variant in buckets:
			var ck: Vector2i = ck_var
			var bcells: Array = buckets[ck]
			var entry: Dictionary = _ensure_chunk_fire_visual(ck, bcells.size() * 4)
			var bnode: MultiMeshInstance3D = entry["node"] as MultiMeshInstance3D
			var bmm: MultiMesh = entry["mm"] as MultiMesh
			var cap: int = bmm.instance_count
			var bidx := 0
			var bmin := Vector3.INF
			var bmax := -Vector3.INF
			for cell_value: Variant in bcells:
				var cell: Vector3i = cell_value
				var pos := _cell_visual_pos(cell)
				bmin = bmin.min(pos)
				bmax = bmax.max(pos)
				all_positions.append(pos)
				var phase := fposmod(
					float(cell.x * 37 + cell.y * 61 + cell.z * 19) * 0.017,
					1.0
				)
				bidx = _append_flame_instances_into(bmm, cell, pos, phase, bidx, cap)
				if bidx >= cap:
					break
			bmm.visible_instance_count = bidx
			bnode.visible = bidx > 0
			if bnode.visible:
				if _visual == null or not is_instance_valid(_visual):
					_visual = bnode
				bnode.custom_aabb = AABB(
					bmin - Vector3(1.5, 0.75, 1.5),
					(bmax - bmin) + Vector3(3.0, 3.0, 3.0)
				)
			total_instances += bidx

	_update_cluster_lights(all_positions, total_instances, attached_local)


## Places an upright flame on the top face when exposed upward, or on exposed
## side faces when covered. Returns the updated MultiMesh instance index.
func _append_flame_instances_into(
	target_mm: MultiMesh,
	cell: Vector3i,
	center: Vector3,
	phase: float,
	start_idx: int,
	max_instances: int
) -> int:
	if not _host_valid() or not host.has_cell(cell) or start_idx >= max_instances:
		return start_idx
	var size: Vector3 = host.cell_size()
	var fuel_val := float(burning_cells.get(cell, SURFACE_FUEL))
	var intensity := clampf(fuel_val / maxf(burn_fuel, 0.01), 0.14, 1.0)
	var flammability := clampf(_cell_flammability(cell), 0.05, 1.0)
	var burning_neighbors := 0
	for dir: Vector3i in SIDE_DIRS:
		if burning_cells.has(cell + dir):
			burning_neighbors += 1
	var neighbor_heat := float(burning_neighbors) * 0.25

	if not host.has_cell(cell + Vector3i(0, 1, 0)):
		var top_pos := center + Vector3.UP * (size.y * 0.48)
		var yaw := phase * TAU
		target_mm.set_instance_transform(
			start_idx,
			Transform3D(Basis(Vector3.UP, yaw), top_pos)
		)
		target_mm.set_instance_custom_data(
			start_idx,
			Color(phase, intensity, neighbor_heat, flammability)
		)
		return start_idx + 1

	var idx := start_idx
	var side_basis := Basis.from_scale(Vector3(0.75, 0.8, 0.75))
	for dir: Vector3i in SIDE_DIRS:
		if idx >= max_instances:
			break
		if host.has_cell(cell + dir):
			continue
		var side_pos := (
			center
			+ Vector3(dir) * (size * 0.52)
			- Vector3.UP * (size.y * 0.35)
		)
		target_mm.set_instance_transform(idx, Transform3D(side_basis, side_pos))
		target_mm.set_instance_custom_data(
			idx,
			Color(fposmod(phase + float(idx) * 0.13, 1.0), intensity, neighbor_heat, -flammability)
		)
		idx += 1
	return idx


## Builds a 4-plane volumetric VFire-style flame cluster (8 triangles, 16 vertices):
##   - 2 crossed inner planes (1.0 m x 1.5 m -> exact 16x24 1/16 m square texels)
##   - 2 outer offset planes leaning slightly inward (1.0 m x 1.5 m -> exact 1/16 m texels)
## All growth/shrinkage happens procedurally in the fragment shader without scaling vertices.
static func _build_fire_mesh() -> ArrayMesh:
	var verts := PackedVector3Array()
	var normals := PackedVector3Array()
	var uvs := PackedVector2Array()
	var uv2s := PackedVector2Array()
	var indices := PackedInt32Array()

	# Inner crossed planes (45° and 135°): exact 1.0 m wide x 1.5 m tall
	var inner_half_w := 0.50
	var mesh_h := 1.50
	for i in 2:
		var ang := (PI * 0.25) + float(i) * (PI * 0.5)
		var ca := cos(ang)
		var sa := sin(ang)
		var right := Vector3(ca * inner_half_w, 0.0, sa * inner_half_w)
		var nrm := Vector3(-sa, 0.0, ca)
		var pid := float(i) * 0.25
		var base_v := verts.size()

		verts.append(-right)
		verts.append(right)
		verts.append(right + Vector3(0.0, mesh_h, 0.0))
		verts.append(-right + Vector3(0.0, mesh_h, 0.0))
		for _k in 4:
			normals.append(nrm)
			uv2s.append(Vector2(pid, 0.0))
		uvs.append(Vector2(0.0, 0.0))
		uvs.append(Vector2(1.0, 0.0))
		uvs.append(Vector2(1.0, 1.0))
		uvs.append(Vector2(0.0, 1.0))
		indices.append_array([
			base_v, base_v + 1, base_v + 2,
			base_v, base_v + 2, base_v + 3,
		])

	# Outer offset planes hugging the block perimeter and leaning slightly inward
	var outer_half_w := 0.50
	var offset_dist := 0.22
	var lean_in := 0.14
	for i in 2:
		var ang := float(i) * (PI * 0.5)
		var ca := cos(ang)
		var sa := sin(ang)
		var right := Vector3(ca * outer_half_w, 0.0, sa * outer_half_w)
		var out_dir := Vector3(-sa, 0.0, ca)
		var sign_dir := 1.0 if i == 0 else -1.0
		var base_off := out_dir * (offset_dist * sign_dir)
		var top_off := out_dir * ((offset_dist - lean_in) * sign_dir)
		var pid := 0.5 + float(i) * 0.25
		var base_v := verts.size()

		verts.append(-right + base_off)
		verts.append(right + base_off)
		verts.append(right + top_off + Vector3(0.0, mesh_h, 0.0))
		verts.append(-right + top_off + Vector3(0.0, mesh_h, 0.0))
		for _k in 4:
			normals.append(out_dir * sign_dir)
			uv2s.append(Vector2(pid, 0.0))
		uvs.append(Vector2(0.0, 0.0))
		uvs.append(Vector2(1.0, 0.0))
		uvs.append(Vector2(1.0, 1.0))
		uvs.append(Vector2(0.0, 1.0))
		indices.append_array([
			base_v, base_v + 1, base_v + 2,
			base_v, base_v + 2, base_v + 3,
		])

	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	arrays[Mesh.ARRAY_TEX_UV2] = uv2s
	arrays[Mesh.ARRAY_INDEX] = indices
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return mesh


func _update_cluster_lights(
	positions: Array[Vector3],
	total_instances: int,
	attached_local: bool
) -> void:
	if _lights.is_empty():
		set_process(false)
		return
	if total_instances <= 0 or positions.is_empty():
		for l in _lights:
			if is_instance_valid(l):
				l.visible = false
		set_process(false)
		return

	# Greedy spatial clustering into up to MAX_FIRE_LIGHTS pools (6 m separation).
	var seeds: Array[Vector3] = []
	var sums: Array[Vector3] = []
	var counts: PackedInt32Array = PackedInt32Array()
	for pos: Vector3 in positions:
		var best_ci := -1
		var best_d := LIGHT_CLUSTER_DIST_SQ
		for ci in seeds.size():
			var d := pos.distance_squared_to(seeds[ci])
			if d < best_d:
				best_d = d
				best_ci = ci
		if best_ci >= 0:
			sums[best_ci] += pos
			counts[best_ci] += 1
		elif seeds.size() < MAX_FIRE_LIGHTS:
			seeds.append(pos)
			sums.append(pos)
			counts.append(1)
		else:
			# Assign to nearest existing cluster
			var near_ci := 0
			var near_d := pos.distance_squared_to(seeds[0])
			for ci in range(1, seeds.size()):
				var d := pos.distance_squared_to(seeds[ci])
				if d < near_d:
					near_d = d
					near_ci = ci
			sums[near_ci] += pos
			counts[near_ci] += 1

	var y_off := (host.cell_size().y * 0.5 + 0.4) if attached_local else 0.85
	for i in _lights.size():
		var l := _lights[i]
		if not is_instance_valid(l):
			continue
		if i < seeds.size() and counts[i] > 0:
			var c_avg := sums[i] / float(counts[i])
			if attached_local:
				l.position = c_avg + Vector3.UP * y_off
			else:
				l.global_position = c_avg + Vector3.UP * y_off
			var energy := clampf(1.30 + sqrt(float(counts[i])) * 0.25, 1.30, 2.75)
			_light_base_energies[i] = energy
			l.light_energy = energy
			l.omni_range = clampf(4.5 + sqrt(float(counts[i])) * 0.85, 4.5, 10.5)
			l.visible = true
		else:
			l.visible = false
	_base_light_energy = _light_base_energies[0] if _light_base_energies.size() > 0 else 1.5
	set_process(true)


func _ensure_fire_material_and_light() -> void:
	if _fire_mesh == null:
		_fire_mesh = _build_fire_mesh()
	if _material == null:
		_material = ShaderMaterial.new()
		_material.shader = FIRE_SHADER
		_material.render_priority = RenderOrder.WORLD_TRANSPARENT
	if _lights.is_empty():
		_light_base_energies.resize(MAX_FIRE_LIGHTS)
		for i in MAX_FIRE_LIGHTS:
			var l := OmniLight3D.new()
			l.name = "FireClusterLight_%d" % i
			l.light_color = Color(1.0, 0.46, 0.12, 1.0)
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
				emm.instance_count = maxi(min_capacity, 64)
			return existing as Dictionary

	var node := MultiMeshInstance3D.new()
	node.name = "WorldFire_%d_%d" % [ck.x, ck.y]
	node.top_level = true
	node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_custom_data = true
	mm.mesh = _fire_mesh
	mm.instance_count = maxi(min_capacity, 64)
	mm.visible_instance_count = 0
	node.multimesh = mm
	node.material_override = _material
	_attach_visual(node)
	var rec := {"node": node, "mm": mm}
	_chunk_visuals[ck] = rec
	return rec


func _ensure_fire_visual() -> void:
	_ensure_fire_material_and_light()
	if _visual != null and is_instance_valid(_visual):
		return

	var attached_local := visual_parent != null and is_instance_valid(visual_parent)
	_visual = MultiMeshInstance3D.new()
	_visual.name = "SubLevelFire" if attached_local else "WorldFire"
	_visual.top_level = not attached_local
	_visual.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_multimesh = MultiMesh.new()
	_multimesh.transform_format = MultiMesh.TRANSFORM_3D
	_multimesh.use_custom_data = true
	_multimesh.mesh = _fire_mesh
	_multimesh.instance_count = max_burning_cells * 4
	_multimesh.visible_instance_count = 0
	_visual.multimesh = _multimesh
	_visual.material_override = _material
	_attach_visual(_visual)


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
		var entry: Dictionary = _chunk_visuals[key]
		var node: MultiMeshInstance3D = entry.get("node") as MultiMeshInstance3D
		if is_instance_valid(node):
			if node == _visual:
				freed_visual = true
			node.queue_free()
	_chunk_visuals.clear()
	if not freed_visual and is_instance_valid(_visual):
		_visual.queue_free()
	_visual = null
	for l in _lights:
		if is_instance_valid(l):
			l.queue_free()
	_lights.clear()
	_light = null
