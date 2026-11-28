extends Node3D

## NPC replacement for the ragbase input-driven animation tilt script.
## Leans the animated rig into movement using the body's actual velocity, so
## keyboard input from the real player can never tilt this NPC.

@export var max_tilt_angle: float = 5.0
@export var sprint_tilt_angle: float = 8.0
@export var crouch_tilt_angle: float = -3.0
@export var tilt_speed: float = 6.0

var _body: CharacterBody3D


func _ready() -> void:
	_body = get_parent() as CharacterBody3D


func _process(delta: float) -> void:
	if _body == null:
		return

	var local_velocity := _body.global_basis.inverse() * _body.velocity
	local_velocity.y = 0.0

	var speed := clampf(local_velocity.length() / 4.0, 0.0, 1.0)
	var angle := lerpf(
		deg_to_rad(max_tilt_angle),
		deg_to_rad(sprint_tilt_angle),
		speed
	)

	var target_pitch := clampf(local_velocity.z / 4.0, -1.0, 1.0) * angle
	var target_roll := -clampf(local_velocity.x / 4.0, -1.0, 1.0) * angle * 0.5

	rotation.x = lerp_angle(rotation.x, target_pitch, tilt_speed * delta)
	rotation.z = lerp_angle(rotation.z, target_roll, tilt_speed * delta)
