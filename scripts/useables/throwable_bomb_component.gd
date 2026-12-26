class_name ThrowableBombComponent
extends ThrowableComponent

## Held throwable bomb useable.
## Left click throws an impact bomb (or bouncing fuse bomb if Detonate On Impact
## is disabled). Right click lobs a bouncing timed bomb that rolls and explodes
## after `fuse_time` seconds.

const DEFAULT_PROJECTILE_SCENE := preload("res://scenes/projectiles/bomb_projectile.tscn")

@export var description: String = (
	"Left click throws a bomb that explodes on impact. Right click lobs a "
	+ "bouncing fuse bomb around corners. Blasts carve terrain, damage "
	+ "entities, and set off nearby TNT."
)
@export var detonate_on_impact: bool = true
@export_range(0.2, 10.0, 0.1) var fuse_time: float = 2.0
@export_range(1.0, 20.0, 0.5) var blast_radius: float = 4.0
@export_range(0.0, 10.0, 0.25) var terrain_radius: float = 1.8
@export_range(0.0, 400.0, 5.0) var damage: float = 100.0


func _init() -> void:
	cooldown = 0.45
	throw_speed = 16.0
	upward_bias = 0.14
	projectile_scene = DEFAULT_PROJECTILE_SCENE


func _ready() -> void:
	if projectile_scene == null:
		projectile_scene = DEFAULT_PROJECTILE_SCENE


func alt_use(actor: Node, origin: Vector3, direction: Vector3) -> void:
	if projectile_scene == null or not can_use(actor):
		return
	if ammo == 0:
		return

	begin_cooldown()
	if ammo > 0:
		ammo -= 1

	var launch_direction := (
		direction.normalized() + Vector3.UP * (upward_bias + 0.14)
	).normalized()
	var spawn := origin + direction.normalized() * 0.55

	var projectile := projectile_scene.instantiate()
	_configure_projectile(actor, projectile, true)
	actor.get_tree().current_scene.add_child(projectile)

	if projectile is Node3D:
		(projectile as Node3D).global_position = spawn

	if projectile.has_method("launch"):
		projectile.call("launch", spawn, launch_direction, throw_speed * 0.58, actor)

	thrown.emit(actor, projectile)


func _configure_projectile(
	_actor: Node,
	projectile: Node,
	is_alt: bool
) -> void:
	var impact_mode := false if is_alt else detonate_on_impact
	if projectile is ProjectileComponent:
		var proj := projectile as ProjectileComponent
		proj.detonate_on_impact = impact_mode
		proj.lifetime = maxf(fuse_time + 2.0, 8.0)

	var explosive := ComponentLookup.find_explosive(projectile)
	if explosive != null:
		explosive.fuse_time = fuse_time
		explosive.radius = blast_radius
		explosive.terrain_radius = terrain_radius
		explosive.damage = damage
		explosive.arm_on_ready = not impact_mode
