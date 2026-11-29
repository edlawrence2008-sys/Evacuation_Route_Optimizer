# Player movement

The first-person controller (`scripts/player.gd`) got a pass inspired by
[GoldGdt](https://github.com/ratmarrow/GoldGdt), a MIT-licensed GoldSrc
character controller add-on for Godot 4. This page records what was kept, where
it lives, and how to tune it.

The GoldSrc/Quake acceleration model was tried and reverted; the controller
keeps its prior lerp-based movement. The crouch hull/view rework was also
reverted, but the "do not stand up under a ceiling" check stayed.

## Attribution

GoldGdt by **ratmarrow** (MIT). Its step/trace code is itself derived from
[Q_Move](https://github.com/Btan2/Q_Move) by **Btan2** and
[Godot-Math-Lib](https://github.com/sinewavey/Godot-Math-Lib) by **sinewave**.
The stair corner support ray and the post-slide snap-down are modelled on
[SimpleFPSController](https://github.com/majikayogames/SimpleFPSController) by
**MajikayoGames** (CC0). The Credits screen lists all four. Adapted pieces:

- `scripts/movement/step_assist.gd` - the two-sweep step-up method and the
  corner-support fallback.
- `scripts/movement/trace.gd` - the typed trace result.
- The stair snap-down after `move_and_slide`.
- Accumulated-input and mouse-transform handling.
- The movement debug readout.

The original is archived; its successor is
`ratmarrow/goldsrc-character-controller`. We took the patterns, not the input
ownership or its arcade default speeds.

## Tuning resource

All movement values live in `resources/movement_parameters.gd`
(`MovementParameters`). The player ships a default instance in its `parameters`
slot, and `_ready()` also creates one if the slot is cleared. Assign a resource
to build a preset (for example a test map or a "heavy" character) without
editing the script.

Notable defaults:

| Field | Default | Why |
|---|---|---|
| `walk_speed` / `sprint_speed` | 5 / 8 m/s | Existing project speeds. |
| `acceleration` | 10.0 | Per-second lerp factor toward the wish velocity. |
| `friction` | 10.0 | Per-second lerp factor toward zero with no input. |
| `jump_height` | 1.35 m | Clears one voxel with margin. |
| `step_height` | 0.55 m | Covers the 0.5 m stairs/slabs. |
| `step_probe_distance` | 0.30 m | Minimum blocked probe; exceeds the 0.25 m capsule radius. |
| `standing_height` / `crouch_height` | 1.8 / 0.9 m | Fits two- and one-voxel gaps. |

`view_roll` stays on the player because `PerformanceSettings` writes it directly
from the Graphics menu.

## Crouch

Crouch keeps the original behaviour: the centred capsule height is lerped toward
`crouch_height` (0.9 m) or `standing_height` (1.8 m) at 10 per second. The eye
camera stays at its scene offset, so the visible crouch comes from the body
settling with the shorter hull.

The one thing kept from the experiment is the **standing-up refusal**: before
growing the capsule, `_is_ceiling_blocked()` tests the extra volume above the
current capsule top. If a ceiling or a one-block gap is there, the target height
is clamped to the current height and the player stays crouched. That means
holding crouch under a low ceiling cannot pop the player into geometry.

## Step-up

`StepAssist.step_delta()` lifts the hull by `step_height`, sweeps it along the
intended horizontal motion, then sweeps down. It only accepts a landing that is
higher than the start and no taller than `step_height`. A landing normal at
least `step_min_normal_y` (0.7) is accepted directly; a lower/diagonal normal
is treated as a capsule corner contact and accepted only if a short support ray
0.1 m ahead finds a walkable tread. The body is then snapped flat onto that
tread. The character moves by the returned delta and skips `move_and_slide()`
for that tick so it cannot move twice.

The controller only attempts a step when the intended move is actually blocked:
it runs a test `move_and_collide()` first and requires a wall/riser normal (a
floor/slope contact is left to `move_and_slide`). When blocked it probes along
the input direction for at least `step_probe_distance` (0.30 m), not just one
tick of velocity. A 0.25 m-radius capsule needs that much forward probe for its
rounded bottom to clear the riser face. Using only the post-collision velocity
meant `move_and_slide` had already cancelled the speed, so walking or crouching
into a stair failed while sprinting worked.

The builder's generated stairs and slabs present a 0.5 m front face, so 0.55 m
makes them walkable. A full 1 m block still stops the player (the raised hull
hits its face) and remains a jump/mantle.

Caveats:

- `rise <= 0.02` is ignored to avoid micro-steps on flat ground.
- The long probe is gated on a blocked move, so open ground does not lurch
  forward.
- The corner fallback needs a walkable tread just past the contact; a genuinely
  thin or rounded edge with nothing behind it is still refused.
- The helper only runs while `is_on_floor()` and not moving upward.
- It uses the actual collision shape, so crouched step-up uses the short hull.

## Step-down

After `move_and_slide()`, if the body has just left the ground (or was snapped
last tick), is not rising, and a downward test finds a walkable surface within
`step_height + 0.05`, the body is moved down to it, `velocity.y` is zeroed and
`apply_floor_snap()` is called. Drops taller than that stay normal falls, and
jumping, wall-running and ledge states skip it. This keeps 0.5 m stair descents
from turning into a one-frame fall on every tread.

## Movement model

Ground and air movement are the controller's original lerp model:

- With input, horizontal velocity lerps toward `direction * target_speed` at
  `acceleration`.
- With no input on the ground, it lerps toward zero at `friction`.
- Air control outside a bunny-hop chain uses the same lerp toward the wish
  velocity, so releasing input in the air slows the player.
- A bunny-hop chain uses `_apply_bhop_air_movement()`, which keeps the existing
  horizontal speed and turns it toward the input at `bhop_air_turn_rate`.
- Wall-running raises the target to at least sprint speed and never caps faster
  slide/bhop momentum.
- Sliding uses its own `slide_speed` / `slide_friction` lerp.

Jump height is `sqrt(2 * gravity * jump_height)`; there is no extra gravity
correction.

## Jolt settings

The controller sets:

- `floor_constant_speed = true`, so voxel slopes and stairs do not change
  horizontal speed.
- `floor_stop_on_slope` each tick: on only when horizontal speed is
  effectively zero. This avoids Jolt jitter on slopes while keeping
  wall-strafing working (the issue GoldGdt's changelog documents).

## Input

`Input.set_use_accumulated_input(false)` gives per-event mouse deltas, and look
is normalised through `event.xformed_by(get_tree().root.get_final_transform())`
so sensitivity is stable across window sizes and content scale.

## Trace helper

`Trace` wraps rays and shape sweeps into `hit`, `end_pos`, `fraction`, `normal`
and `collider`. Shape sweeps return the *safe* pose but read the rest normal
from the unsafe pose, because `get_rest_info()` needs an actual contact. The
`surface_flags` field is reserved for material-aware footsteps; Godot physics
does not expose surface flags yet.

## Debug overlay

In debug builds, `F9` toggles a movement readout: render FPS vs physics tick
rate, input and wish direction, speed in m/s and GoldSrc units/s, velocity,
floor/slide/wall/ledge state, current hull height and crouch input, bunny-hop
chain, last step delta and position. Disable it with
`show_movement_debug = false`.

## Spawn view

Set `apply_start_view = true` and edit `start_view_yaw` / `start_view_pitch` to
place and preview the spawn orientation. The script is `@tool`, but the editor
path only applies this view; all runtime setup is skipped while
`Engine.is_editor_hint()`.

## Crowd presets

`resources/crowd_parameters.gd` (`CrowdParameters`) mirrors the Social Force
Model fields on `CrowdManager`. Assign a resource to `CrowdManager.parameters`
to override the inline exports once at startup, or call
`CrowdManager.apply_parameters(preset)` during scenario setup to swap a preset
before agents start moving. That makes calm/normal/panic scenario variants one
asset each. With no resource assigned, existing values are untouched.

## Tests

```
godot --headless --path . --script res://tests/player_movement_test.gd
```

Covers `Trace` ray results, a real 0.5 m slab step-up, the refusal of a 1 m
block, the corner-support fallback, the real player stepping while pressed
against a slab at 0.5 m/s, and snapping down a 0.5 m step without snapping down
a taller drop.

## What was deliberately not taken

- **The Quake acceleration/friction model.** It changed the existing ground and
  air feel too much and was reverted.
- **Pinned-hull crouch with a separate eye offset.** Reverted; the original
  lerped capsule stays.
- **SimpleFPSController's movement model.** Only its stair support ray and
  snap-down were used; the Source/Quake locomotion was not.
- **Manual camera interpolation.** The project already enables
  `physics/common/physics_interpolation`, and the camera inherits it. GoldGdt's
  prev/curr transform code would double-interpolate.
- **Its input ownership** (mouse capture in `_ready`, quit on Esc), which would
  fight the inventory, console and menus.
- **Box-only hull assumptions** and the 10 m/s arcade defaults.
- The wall-proximity trace-margin magic numbers; the current step sweep is
  simpler and only needs `step_height`.
