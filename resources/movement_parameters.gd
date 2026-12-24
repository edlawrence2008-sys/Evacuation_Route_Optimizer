class_name MovementParameters extends Resource

## Tuning for the first-person controller (`scripts/player.gd`).
##
## One resource drives locomotion, crouch/step geometry, wall-run, slide, ledge,
## bunny-hop and camera feel. Assign a custom resource to the player's
## `parameters` slot to build a movement preset without editing the controller;
## when the slot is empty the script creates a default instance.
##
## Distances are metres and speeds are metres/second. `acceleration` and
## `friction` are per-second lerp factors, matching the controller that shipped
## before the parameter resource existed. See `docs/PLAYER_MOVEMENT.md`.

@export_group("Locomotion")
@export var walk_speed: float = 5.0
@export var sprint_speed: float = 8.0
@export var crouch_speed: float = 2.5
## Ground acceleration factor (per second) for the lerp toward the wish velocity.
@export var acceleration: float = 10.0
## Ground friction factor (per second) for the lerp toward zero with no input.
@export var friction: float = 10.0
## Jump apex height. The project gravity is 12 m/s^2, so this clears one 1 m
## block with margin while staying well below two blocks.
@export var jump_height: float = 1.35
## Radians of look per (normalised) mouse pixel.
@export var sensitivity: float = 0.004

@export_group("Crouch & Step")
## Standing capsule height. Slightly under two block heights so the capsule can
## pass through a two-block doorway.
@export var standing_height: float = 1.8
## Crouched capsule height. Short enough to pass under a one-block gap.
@export var crouch_height: float = 0.9
## Tallest lip the controller walks up without jumping. Generated stairs and
## slabs are half a block (0.5 m), so 0.55 covers them with a little margin.
@export var step_height: float = 0.55
## Minimum forward probe used when a move is blocked. It must exceed the capsule
## radius so the rounded bottom can clear the step face; 0.30 m covers the
## 0.25 m capsule and lands on the flat tread.
@export var step_probe_distance: float = 0.3
## A step-up landing must have a surface normal at least this vertical.
@export var step_min_normal_y: float = 0.7

@export_group("Ledge Mantle")
@export var ledge_detection_distance: float = 0.8
@export var ledge_check_height: float = 0.5
## Space required above a ledge before it can be mantled. A ledge with a block
## stacked on top of it is a wall, not a ledge, and must not be climbable.
@export var ledge_clearance_margin: float = 0.05
@export var ledge_capsule_radius: float = 0.25

@export_group("Slide")
@export var slide_speed: float = 12.0
@export var slide_friction: float = 4.0
@export_range(-30.0, 0.0) var slide_tilt: float = -4.0

@export_group("Wall Run")
@export var max_wall_upward_velocity: float = 1.8
@export var wall_run_gravity: float = 3.0
@export var wall_jump_horizontal_force: float = 18.0
@export var wall_jump_vertical_force: float = 4.5
@export var wall_stick_distance: float = 0.5
@export var max_wall_stamina: float = 100.0
@export var stamina_regen_rate: float = 40.0
@export var penalty_regen_rate: float = 8.0
@export var regen_penalty_time: float = 1.5
@export var same_wall_jump_cost: float = 65.0
@export var new_wall_jump_cost: float = 25.0

@export_group("Bunny Hop")
## Holding jump through a landing keeps the horizontal momentum, so slide jumps
## and chained hops carry their speed.
@export var bhop_max_speed: float = 3500.0
@export var bhop_hop_gain: float = 1.03
## Radians per second the air velocity turns toward the input during a hop chain.
@export var bhop_air_turn_rate: float = 4.0

@export_group("Camera")
@export var bob_freq: float = 2.4
@export var bob_amp: float = 0.06
@export var land_bounce_amount: float = -0.15
@export var wall_run_tilt: float = 5.0
@export var zoom_fov: float = 40.0
@export var default_fov: float = 75.0
@export var zoom_speed: float = 0.2

@export_group("Noclip")
@export var noclip_base_speed: float = 10.0
@export var noclip_min_speed_mult: float = 0.2
@export var noclip_max_speed_mult: float = 10.0
@export var noclip_speed_step: float = 0.2

@export_group("Debug")
## Enables the noclip toggle and its wheel-speed adjustment.
@export var debug_mode: bool = true
## Starts the F9 movement overlay open on launch (debug builds only).
@export var show_movement_debug: bool = false
