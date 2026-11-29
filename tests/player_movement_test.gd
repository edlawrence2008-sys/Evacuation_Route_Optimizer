extends SceneTree

## Headless checks for the movement pieces adapted from GoldGdt:
##   - Trace ray results
##   - StepAssist against real physics bodies
##   - The real player stepping while pressed against a slab at low speed
##
##   godot --headless --path . --script res://tests/player_movement_test.gd
##
## The step test builds a floor, a 0.5 m slab and a 1 m block. It asserts that
## the half block is climbed in one tick and the full block is refused.

const StepLib = preload("res://scripts/movement/step_assist.gd")
const TraceLib = preload("res://scripts/movement/trace.gd")

var _checks: int = 0
var _failures: int = 0


func _initialize() -> void:
	print("=== player movement ===")

	await _test_trace_and_step()
	await _test_player_low_speed_step()

	print("checks=%d failures=%d" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func _check(condition: bool, label: String) -> void:
	_checks += 1

	if condition:
		return

	_failures += 1
	push_error("FAIL: " + label)


func _test_trace_and_step() -> void:
	var world := Node3D.new()
	root.add_child(world)

	# Wait for the root window to enter the tree so global transforms and the
	# physics world are available.
	await process_frame

	_add_box(world, Vector3(0.0, -0.5, 0.0), Vector3(20.0, 1.0, 20.0))  # floor, top y=0
	_add_box(world, Vector3(2.0, 0.25, 0.0), Vector3(2.0, 0.5, 4.0))  # slab, top y=0.5
	_add_box(world, Vector3(6.0, 0.5, 0.0), Vector3(2.0, 1.0, 4.0))  # block, top y=1.0

	var body := CharacterBody3D.new()
	body.collision_layer = 1
	body.collision_mask = 1

	var capsule := CapsuleShape3D.new()
	capsule.radius = 0.25
	capsule.height = 1.8

	var shape_node := CollisionShape3D.new()
	shape_node.shape = capsule
	body.add_child(shape_node)
	world.add_child(body)
	body.position = Vector3(0.0, 0.9, 0.0)

	await physics_frame
	await physics_frame

	var space := body.get_world_3d()
	var down_ray := TraceLib.ray(
		space,
		Vector3(8.0, 5.0, 8.0),
		Vector3(8.0, -1.0, 8.0),
		[],
		1
	)
	_check(down_ray.hit, "Trace.ray hits the floor")
	_check(down_ray.normal.y > 0.9, "Trace.ray reports the floor normal")
	_check(absf(down_ray.end_pos.y) < 0.01, "Trace.ray reports the impact position")

	# Walk one metre into the 0.5 m slab. The raised hull clears it and the down
	# sweep lands on top.
	var half_block := StepLib.step_delta(
		body,
		capsule,
		body.global_position,
		Vector3(1.0, 0.0, 0.0),
		0.55,
		0.7
	)
	_check(
		absf(half_block.y - 0.5) < 0.01,
		"step-up climbs a half-metre slab (got y=%.3f)" % half_block.y
	)
	_check(half_block.x > 0.5, "step-up consumes the forward motion")

	body.position += half_block
	_check(
		absf(body.global_position.y - 1.4) < 0.05,
		"stepped capsule rests on the slab top"
	)

	# A tiny 0.056 m probe catches only the slab's top corner, a diagonal normal.
	# The support ray ahead must accept it and snap flat onto the tread.
	body.position = Vector3(0.75, 0.9, 0.0)
	await physics_frame

	var corner_step := StepLib.step_delta(
		body,
		capsule,
		body.global_position,
		Vector3(0.056, 0.0, 0.0),
		0.55,
		0.7
	)
	_check(
		absf(corner_step.y - 0.5) < 0.02,
		"corner contact is accepted through the support ray (y=%.3f)" % corner_step.y
	)
	_check(
		corner_step.x > 0.25,
		"corner step lands ahead on the tread (x=%.3f)" % corner_step.x
	)

	# A full one-metre block is a wall: the raised hull still hits its face.
	body.position = Vector3(4.5, 0.9, 0.0)
	await physics_frame

	var full_block := StepLib.step_delta(
		body,
		capsule,
		body.global_position,
		Vector3(1.0, 0.0, 0.0),
		0.55,
		0.7
	)
	_check(
		full_block == Vector3.ZERO,
		"step-up refuses a one-metre block"
	)

	world.free()


func _test_player_low_speed_step() -> void:
	var world := Node3D.new()
	root.add_child(world)
	await process_frame

	_add_box(world, Vector3(0.0, -0.5, 0.0), Vector3(20.0, 1.0, 20.0))
	_add_box(world, Vector3(2.0, 0.25, 0.0), Vector3(2.0, 0.5, 4.0))

	var packed: PackedScene = load("res://scenes/player.tscn")
	_check(packed != null, "player scene loads")

	if packed == null:
		world.free()
		return

	var player: Node = packed.instantiate()

	# Strip gameplay-only children that expect a full map; keep the movement rig.
	for path in [
		"HUD",
		"BuildController",
		"head/CameraSmooth/Camera3D/hands",
		"head/CameraSmooth/Camera3D/PauseMenu",
	]:
		var child: Node = player.get_node_or_null(path)

		if child != null:
			var parent := child.get_parent()

			if parent != null:
				parent.remove_child(child)
			child.free()

	world.add_child(player)
	player.set_physics_process(false)
	player.global_position = Vector3(0.75, 0.9, 0.0)

	await physics_frame
	await physics_frame

	# Establish the CharacterBody3D floor state; the player's own physics process
	# is disabled so the test controls every move.
	player.velocity = Vector3.ZERO
	player.move_and_slide()
	player.velocity = Vector3.ZERO

	# Pressed against the slab at 0.5 m/s: one tick of real motion is 0.0167 m,
	# far too short for the capsule centre to clear the 0.25 m face. The blocked
	# probe must still climb it.
	player.velocity = Vector3(0.5, 0.0, 0.0)
	var stepped: bool = player._try_step_up(1.0 / 30.0)
	_check(stepped, "player steps while pressed against a slab at 0.5 m/s")
	_check(
		absf(player.global_position.y - 1.4) < 0.05,
		"low-speed step lands on the slab top (y=%.2f)" % player.global_position.y
	)

	# Open ground must not trigger the long probe.
	player.global_position = Vector3(-2.0, 0.9, 0.0)
	player.velocity = Vector3(0.5, 0.0, 0.0)
	_check(
		not player._try_step_up(1.0 / 30.0),
		"player does not step on open ground"
	)

	# Walking off the slab edge should snap down to the floor instead of
	# starting a fall from the tread.
	player.global_position = Vector3(3.5, 1.4, 0.0)
	player.velocity = Vector3.ZERO
	player.move_and_slide()
	_check(not player.is_on_floor(), "body is airborne just past the slab edge")

	player.velocity = Vector3(0.0, -0.1, 0.0)
	player.was_on_floor = true
	var snapped: bool = player._try_step_down()
	_check(snapped, "player snaps down off a half-metre step")
	_check(
		absf(player.global_position.y - 0.9) < 0.05,
		"step-down lands on the floor (y=%.2f)" % player.global_position.y
	)
	_check(player.is_on_floor(), "step-down restores the grounded state")

	# A drop taller than the step range must stay a normal fall.
	player.global_position = Vector3(3.5, 2.0, 0.0)
	player.velocity = Vector3.ZERO
	player.move_and_slide()
	player.velocity = Vector3(0.0, -0.1, 0.0)
	player.was_on_floor = true
	_check(
		not player._try_step_down(),
		"player does not snap down a drop taller than the step range"
	)
	_check(
		absf(player.global_position.y - 2.0) < 0.05,
		"tall drop stays airborne (y=%.2f)" % player.global_position.y
	)

	world.free()


func _add_box(parent: Node3D, center: Vector3, size: Vector3) -> void:
	var body := StaticBody3D.new()
	body.collision_layer = 1
	body.collision_mask = 1

	var shape_node := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = size
	shape_node.shape = box
	shape_node.position = center
	body.add_child(shape_node)
	parent.add_child(body)
