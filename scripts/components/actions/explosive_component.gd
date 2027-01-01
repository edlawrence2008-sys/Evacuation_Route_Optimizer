class_name ExplosiveComponent
extends BlockComponent

## TNT blocks, bombs, and any placeable that should explode. `arm()` starts the
## fuse; `detonate()` can also be called directly by a projectile or logic gate.

signal armed
signal detonated

const DEFAULT_EFFECT_SCENE := preload("res://scenes/effects/explosion_effect.tscn")

@export var fuse_time: float = 2.5
@export var radius: float = 4.0
@export var terrain_radius: float = 1.5
@export var damage: float = 120.0
@export var effect_scene: PackedScene
@export var arm_on_ready: bool = false
@export var destroy_owner: bool = true
## Automatically arm when an InteractableComponent sibling is used.
@export var arm_on_interact: bool = true

var _armed: bool = false
var _detonated: bool = false
var _time: float = 0.0
var _active_fuse: float = 2.5


func _ready() -> void:
	add_to_group("explosives")
	set_physics_process(false)
	set_process(false)
	if arm_on_ready:
		arm()
	elif arm_on_interact:
		var interactable := ComponentLookup.find_interactable(get_parent())
		if interactable != null:
			interactable.interacted.connect(_on_interacted)


func _on_interacted(_actor: Node) -> void:
	if _armed or _detonated:
		return
	arm()


func arm() -> void:
	if _armed or _detonated:
		return

	_armed = true
	_time = 0.0
	_active_fuse = maxf(fuse_time, 0.01)
	set_physics_process(true)
	armed.emit()


## Arms with a custom short delay (e.g. for TNT chain reactions). If already
## armed with a longer remaining fuse, shortens the remaining fuse.
func arm_with_delay(delay: float) -> void:
	if _detonated:
		return
	var clamped_delay := maxf(delay, 0.05)
	if _armed:
		var remaining := _active_fuse - _time
		if remaining > clamped_delay:
			_active_fuse = _time + clamped_delay
		return
	_armed = true
	_time = 0.0
	_active_fuse = clamped_delay
	set_physics_process(true)
	armed.emit()


func is_armed() -> bool:
	return _armed


func get_fuse_progress() -> float:
	if not _armed:
		return 0.0
	return clampf(_time / maxf(_active_fuse, 0.01), 0.0, 1.0)


func _physics_process(delta: float) -> void:
	if not _armed:
		return

	_time += delta
	if _time >= _active_fuse:
		detonate()


func detonate(surface_normal: Vector3 = Vector3.ZERO) -> void:
	if _detonated:
		return
	_detonated = true
	_armed = false
	set_physics_process(false)

	var owner_node := get_parent()
	var center := Vector3.ZERO
	if owner_node is Node3D:
		center = (owner_node as Node3D).global_position

	var fx_scene := effect_scene if effect_scene != null else DEFAULT_EFFECT_SCENE
	if fx_scene != null and is_inside_tree() and get_tree().current_scene != null:
		var effect := fx_scene.instantiate()
		if effect is Node3D:
			# Set position BEFORE add_child() so _ready() probes the actual blast site, not (0,0,0)!
			(effect as Node3D).position = center
		if effect.has_method("setup"):
			effect.call("setup", radius, surface_normal)
		get_tree().current_scene.add_child(effect)
		if effect is Node3D:
			(effect as Node3D).global_position = center

	Explosion.explode(self, center, radius, damage, terrain_radius)
	detonated.emit()

	if destroy_owner and owner_node != null:
		owner_node.queue_free()
