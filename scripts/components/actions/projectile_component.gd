class_name ProjectileComponent
extends Node3D

## Simple, reusable projectile body. Put it on the root of a projectile scene
## (bomb, flare, grenade) with the visual nodes as children. On impact it
## detonates/ignites components on the projectile or the hit object.

@export var speed: float = 20.0
@export var gravity: float = 9.8
@export var lifetime: float = 8.0
@export var impact_effect_scene: PackedScene
@export var collide_with_areas: bool = true
@export var collide_with_bodies: bool = true
## When true, hitting any surface immediately detonates the projectile. When
## false, it bounces with damping until its ExplosiveComponent fuse or lifetime expires.
@export var detonate_on_impact: bool = true
@export_range(0.0, 1.0, 0.01) var bounciness: float = 0.42
@export_range(0.0, 1.0, 0.01) var bounce_friction: float = 0.72
@export var spin_speed: float = 6.0

var velocity: Vector3 = Vector3.ZERO

var _life: float = 0.0
var _launched: bool = false
var _exclude_rids: Array[RID] = []
var _spin_axis: Vector3 = Vector3.RIGHT


func _ready() -> void:
	add_to_group("projectiles")


func launch(
	origin: Vector3,
	direction: Vector3,
	speed_override: float = 0.0,
	exclude_actor: Node = null
) -> void:
	global_position = origin
	var dir := direction.normalized()
	if dir.length_squared() < 0.0001:
		dir = Vector3.FORWARD
	velocity = dir * (
		speed_override if speed_override > 0.0 else speed
	)
	_exclude_rids.clear()
	if exclude_actor is CollisionObject3D:
		_exclude_rids.append((exclude_actor as CollisionObject3D).get_rid())
	var right := dir.cross(Vector3.UP)
	_spin_axis = right.normalized() if right.length_squared() > 0.001 else Vector3.RIGHT
	_life = 0.0
	_launched = true


func _physics_process(delta: float) -> void:
	if not _launched:
		return

	_life += delta
	if _life >= lifetime:
		_impact({})
		return

	var from := global_position
	var to := from + velocity * delta
	var query := PhysicsRayQueryParameters3D.create(from, to)
	query.collide_with_areas = collide_with_areas
	query.collide_with_bodies = collide_with_bodies
	if not _exclude_rids.is_empty():
		query.exclude = _exclude_rids

	var hit: Dictionary = get_world_3d().direct_space_state.intersect_ray(query)
	if not hit.is_empty():
		var hit_pos: Vector3 = hit["position"]
		var hit_normal: Vector3 = (hit.get("normal", Vector3.UP) as Vector3).normalized()
		if detonate_on_impact:
			global_position = hit_pos
			_impact(hit)
			return
		# Bounce off the surface when using fuse mode.
		global_position = hit_pos + hit_normal * 0.06
		var vn := velocity.dot(hit_normal)
		var v_normal := hit_normal * vn
		var v_tangent := velocity - v_normal
		velocity = v_tangent * bounce_friction - v_normal * bounciness
		if velocity.length() < 0.35:
			velocity = Vector3.ZERO
		return

	global_position = to
	velocity.y -= gravity * delta
	if spin_speed > 0.0 and velocity.length_squared() > 0.25:
		rotate(_spin_axis, spin_speed * delta)


func _impact(hit: Dictionary) -> void:
	if impact_effect_scene != null:
		var effect := impact_effect_scene.instantiate()
		get_tree().current_scene.add_child(effect)
		if effect is Node3D:
			(effect as Node3D).global_position = global_position

	# The projectile's own components (bomb/TNT) receive the exact impact normal.
	var hit_normal: Vector3 = (hit.get("normal", Vector3.ZERO) as Vector3)
	_trigger_components(self, hit_normal)

	# Chain reactions: hitting an armed explosive or a fire source.
	var collider: Object = hit.get("collider")
	if collider is Node:
		var sublevel := VoxelCellHost.find_sublevel(collider as Node)
		if sublevel != null:
			sublevel.ignite_at_hit(
				hit.get("position", global_position),
				hit.get("normal", Vector3.UP)
			)

		var target := _find_placeable(collider as Node)
		if target != null:
			_trigger_components(target, hit_normal)

	queue_free()


func _trigger_components(root: Node, surface_normal: Vector3 = Vector3.ZERO) -> void:
	if root == null:
		return

	for node in root.find_children("*", "", true, false):
		if node is ExplosiveComponent:
			(node as ExplosiveComponent).detonate(surface_normal)
		elif node is FireComponent and not (node as FireComponent).burning:
			(node as FireComponent).ignite()


func _find_placeable(node: Node) -> Node:
	var current := node
	while current != null:
		if current.is_in_group("placeables"):
			return current
		current = current.get_parent()
	return null
