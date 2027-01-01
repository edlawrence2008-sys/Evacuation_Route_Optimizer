class_name Explosion
extends RefCounted

## Shared explosion/damage helper used by ExplosiveComponent, FireComponent,
## and any future weapon. Terrain removal is optional and capped so a large
## blast cannot freeze the game.

const MAX_TERRAIN_CELLS: int = 4096

static var _damage_sphere: SphereShape3D = null
static var _damage_query: PhysicsShapeQueryParameters3D = null


static func explode(
	source: Node,
	center: Vector3,
	radius: float,
	damage: float,
	terrain_radius: float = 0.0,
	cause: String = "explosion"
) -> void:
	damage_area(source, center, radius, damage, cause)
	_apply_blast_impulse(source, center, radius, damage)
	_trigger_chain_explosives(source, center, radius)

	if source != null and source.is_inside_tree():
		var tree := source.get_tree()
		if tree != null:
			var hazard_world := tree.get_first_node_in_group("hazard_world")
			if hazard_world != null and hazard_world.has_method("add_smoke"):
				hazard_world.call("add_smoke", center, 0.9, maxf(radius * 0.75, 1.5))

	if terrain_radius > 0.0:
		_remove_terrain(source, center, terrain_radius)


static func _apply_blast_impulse(
	source: Node,
	center: Vector3,
	radius: float,
	damage: float
) -> void:
	var world := _world_of(source)
	if world == null or radius <= 0.0:
		return

	if _damage_sphere == null:
		_damage_sphere = SphereShape3D.new()
	_damage_sphere.radius = maxf(radius, 0.1)

	if _damage_query == null:
		_damage_query = PhysicsShapeQueryParameters3D.new()
		_damage_query.shape = _damage_sphere
		_damage_query.collide_with_areas = false
		_damage_query.collide_with_bodies = true
		_damage_query.collision_mask = 0x7FFFFFFE
	_damage_query.transform = Transform3D(Basis.IDENTITY, center)

	var base_impulse := clampf(damage * 0.12, 4.0, 28.0)
	var seen: Dictionary = {}
	for hit in world.direct_space_state.intersect_shape(_damage_query, 64):
		var collider: Object = hit.get("collider")
		if collider is RigidBody3D:
			var rb := collider as RigidBody3D
			var id := rb.get_instance_id()
			if seen.has(id):
				continue
			seen[id] = true
			if not _has_blast_los(world, center, rb.global_position, [rb.get_rid()]):
				continue
			var offset := rb.global_position - center
			var dist := offset.length()
			var falloff := clampf(1.0 - (dist / maxf(radius, 0.1)), 0.15, 1.0)
			var dir := (offset.normalized() if dist > 0.01 else Vector3.UP)
			dir = (dir + Vector3.UP * 0.35).normalized()
			rb.apply_central_impulse(dir * base_impulse * falloff)


static func _has_blast_los(
	world: World3D,
	origin: Vector3,
	target: Vector3,
	exclude_rids: Array[RID] = []
) -> bool:
	if world == null or origin.distance_squared_to(target) <= 0.04:
		return true
	var q := PhysicsRayQueryParameters3D.create(origin, target)
	q.collide_with_areas = false
	q.collide_with_bodies = true
	# Terrain/walls sit on layer 1 (and solid bodies).
	q.collision_mask = 1
	q.exclude = exclude_rids
	return world.direct_space_state.intersect_ray(q).is_empty()


static func _trigger_chain_explosives(
	source: Node,
	center: Vector3,
	radius: float
) -> void:
	if source == null or not source.is_inside_tree() or radius <= 0.0:
		return
	var tree := source.get_tree()
	if tree == null:
		return
	var source_parent := source.get_parent()
	var world := _world_of(source)
	for node in tree.get_nodes_in_group("explosives"):
		if not (node is ExplosiveComponent):
			continue
		var exp_comp := node as ExplosiveComponent
		if exp_comp == source or exp_comp.get_parent() == source_parent:
			continue
		var owner_3d := exp_comp.get_parent() as Node3D
		if owner_3d == null:
			continue
		var dist := owner_3d.global_position.distance_to(center)
		if dist <= radius:
			if not _has_blast_los(world, center, owner_3d.global_position):
				continue
			var delay := lerpf(0.18, 0.45, clampf(dist / maxf(radius, 0.1), 0.0, 1.0))
			exp_comp.arm_with_delay(delay)


## Applies damage to every HealthComponent/`take_damage` target in range.
static func damage_area(
	source: Node,
	center: Vector3,
	radius: float,
	damage: float,
	cause: String = "explosion"
) -> void:
	var world := _world_of(source)
	if world == null or radius <= 0.0 or damage <= 0.0:
		return

	if _damage_sphere == null:
		_damage_sphere = SphereShape3D.new()
	_damage_sphere.radius = maxf(radius, 0.1)

	if _damage_query == null:
		_damage_query = PhysicsShapeQueryParameters3D.new()
		_damage_query.shape = _damage_sphere
		_damage_query.collide_with_areas = false
		_damage_query.collide_with_bodies = true
		# Skip static terrain chunks on layer 1; damageable entities use layer 2+.
		_damage_query.collision_mask = 0x7FFFFFFE
	_damage_query.transform = Transform3D(Basis.IDENTITY, center)

	var check_los := (cause == "explosion")
	for hit in world.direct_space_state.intersect_shape(_damage_query, 64):
		var collider: Object = hit.get("collider")
		if collider is Node:
			if check_los and collider is Node3D:
				var exclude: Array[RID] = []
				if collider is CollisionObject3D:
					exclude.append((collider as CollisionObject3D).get_rid())
				var target_pos := (collider as Node3D).global_position + Vector3.UP * 0.5
				if not _has_blast_los(world, center, target_pos, exclude):
					continue
			_damage_node(collider as Node, damage, cause)


## Fire-friendly damage: one physics query per spatial cluster instead of one
## per burning cell. Contiguous flames therefore cost the same as one flame,
## while a spread-out fire still damages what it is actually touching.
static func damage_area_clustered(
	source: Node,
	centers: Array,
	radius: float,
	damage: float,
	cluster_size: float = 3.0,
	cause: String = "fire"
) -> void:
	if centers.is_empty():
		return

	var size := maxf(cluster_size, 0.5)
	var clusters: Dictionary = {}

	for center_value: Variant in centers:
		var point: Vector3 = center_value
		var key := Vector3i(
			floori(point.x / size),
			floori(point.y / size),
			floori(point.z / size)
		)
		var bucket: Array = clusters.get(key, [])
		bucket.append(point)
		clusters[key] = bucket

	for key_value: Variant in clusters:
		var bucket: Array = clusters[key_value]
		var sum := Vector3.ZERO
		for point_value: Variant in bucket:
			sum += point_value
		var center := sum / float(bucket.size())
		var reach := radius
		for point_value: Variant in bucket:
			var point: Vector3 = point_value
			reach = maxf(reach, center.distance_to(point) + radius)
		# A dense blaze hurts more than a single flame, but caps out so a
		# large fire cannot one-shot everything in a huge sphere.
		var scale := clampf(sqrt(float(bucket.size())), 1.0, 3.0)
		damage_area(source, center, reach, damage * scale, cause)


static func _damage_node(node: Node, damage: float, cause: String = "explosion") -> void:
	var current := node

	while current != null:
		if current.has_method("take_damage"):
			if current is HealthComponent:
				(current as HealthComponent).take_damage(damage, cause)
			else:
				current.call("take_damage", damage)
			return

		var health := current.get_node_or_null("HealthComponent")
		if health != null and health.has_method("take_damage"):
			if health is HealthComponent:
				(health as HealthComponent).take_damage(damage, cause)
			else:
				health.call("take_damage", damage)
			return

		current = current.get_parent()


static func _remove_terrain(
	source: Node,
	center: Vector3,
	radius: float
) -> void:
	var tree := source.get_tree()
	if tree == null:
		return

	var blast_aabb := AABB(
		center - Vector3.ONE * radius,
		Vector3.ONE * (radius * 2.0)
	)
	var hosts: Array[VoxelCellHost] = VoxelCellHost.query_hosts_in_aabb(
		tree,
		blast_aabb
	)

	for host: VoxelCellHost in hosts:
		if host.is_sublevel():
			host.as_sublevel().carve_at_world(center, radius)
			continue

		var grid := host.as_grid()
		if grid == null or not grid.has_method("remove_blocks"):
			continue

		var cell_size: Vector3 = grid.cell_size
		var step := maxf(minf(cell_size.x, minf(cell_size.y, cell_size.z)), 0.01)
		var cell_radius := mini(int(ceil(radius / step)), 12)
		var center_cell: Vector3i = grid.world_to_cell(center)

		var cells: Array[Vector3i] = []

		for x in range(-cell_radius, cell_radius + 1):
			for y in range(-cell_radius, cell_radius + 1):
				for z in range(-cell_radius, cell_radius + 1):
					var cell := center_cell + Vector3i(x, y, z)
					var world_pos: Vector3 = grid.to_global(
						grid.map_to_local(cell)
					)
					if world_pos.distance_to(center) > radius:
						continue
					if grid.get_block_item(cell) == GridMap.INVALID_CELL_ITEM:
						continue

					cells.append(cell)
					if cells.size() >= MAX_TERRAIN_CELLS:
						break
				if cells.size() >= MAX_TERRAIN_CELLS:
					break
			if cells.size() >= MAX_TERRAIN_CELLS:
				break

		if not cells.is_empty():
			grid.call("remove_blocks", cells)


static func _world_of(source: Node) -> World3D:
	if source == null or not source.is_inside_tree():
		return null

	var scene := source.get_tree().current_scene
	if scene is Node3D:
		return (scene as Node3D).get_world_3d()

	return null
