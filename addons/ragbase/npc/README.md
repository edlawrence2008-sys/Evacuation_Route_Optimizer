# Procedural Ragdoll NPC (true active ragdoll)

A self-contained NPC built from the ragbase addon. The character is a **real
active ragdoll**: every bone is a physics body with gravity, world collision and
momentum. There is no kinematic capsule dragging a visual ragdoll around.

- **`addons/ragbase`** supplies the rig, the animations and the generated
  physical bones.
- **`scene/active_ragdoll_motor.gd`** drives those bodies (pose servo, balance,
  locomotion, upright recovery, kinesis).
- **`npc/procedural_ragdoll_npc.gd`** is the AI/intent layer: it chooses where
  to walk and supplies procedural leg/head IK targets.
- The IK setup uses only built-in `TwoBoneIK3D` / `LookAtModifier3D`, so there
  is no IK-demo addon or asset dependency.

The original ragbase scene is a player controller. `procedural_ragdoll_npc.tscn`
is an inherited scene that overrides the player script with the AI controller,
overrides the simulator with the active-ragdoll motor, and disables the capsule.
The player demo is left intact.

## Open this to test

Open and run **`npc_demo.tscn`**. It contains a floor, light, camera and one
NPC. The NPC wanders around its spawn point, pauses, turns and walks, with
planted feet and a procedurally stepping gait.

## How the active ragdoll works

```
ProceduralRagdollNPC (inherited from scene/Active_Ragdoll.tscn)
└── CharacterBody3D                 <-- npc/procedural_ragdoll_npc.gd (AI only)
    ├── AnimationMan                <-- hidden ghost pose source
    │   ├── Rig/Skeleton3D          <-- animations + IK modifiers
    │   └── AnimationPlayer
    ├── PhysicsMan/Rig/Skeleton3D   <-- visible, physical, simulated
    │   └── PhysicalBoneSimulator3D <-- scene/active_ragdoll_motor.gd
    └── head/Camera3D               <-- disabled; this is not a player
```

- The `CharacterBody3D` never calls `move_and_slide`, its capsule is disabled,
  and it stays at the spawn point. It exists as a tree anchor and as a fallback
  tool target.
- The physical skeleton's bones are real `PhysicalBone3D` rigid bodies. Gravity
  is on, they collide with the world and other characters, and self-collision is
  disabled between bones of the same ragdoll.
- The animated skeleton is a **ghost**: the motor re-anchors it every tick at
  the physical pelvis with an upright/yaw basis. The animation supplies joint
  targets relative to where the body actually is; it never moves the body.
- Bones are driven by **angular muscles** toward that pose. Gravity and contacts
  are the engine's: the limbs have real momentum. The legs, spine and head also
  close their position error so they can carry the body; the **arms and hands
  do not** — they hang and swing with weight.
- On spawn the motor waits for the animation/IK to evaluate and teleports the
  bodies onto that pose once. After that the parent transform is never moved, so
  the ragdoll walks away from its scene position under physics.

## Balance

`ActiveRagdollMotor` (on `PhysicalBoneSimulator3D`) provides:

- angular muscles toward the ghost pose for every bone;
- a position assist for the support bones (legs, feet, spine, head);
- an **arms-free** upper body: gravity makes the limbs hang and swing;
- a pelvis root actuator that carries the body at the measured hip height and
  steers it toward the wanted horizontal velocity;
- centre-of-mass balancing: while idle the pelvis shifts so the COM sits over
  the support feet, using an offset measured from the spawn stance;
- a soft idle anchor so a standing NPC does not slowly slide and returns after
  a nudge.

The pelvis is not pinned or teleported in normal play. It reacts to gravity,
contacts, impulses and the physics gun.

> The pure torque-motor experiment (every bone PD torque through
> `_integrate_forces`) was unstable on this Blender/Rigify joint set. The final
> build keeps the angular muscles and physical translation, and uses the
> support position assist only where the body needs to stand.

## Behaviour (NaturalMotion-inspired)

The motor is split into small behaviour states, in the spirit of Delirium's
balance / stumble / catch-fall / get-up chain. Physics still moves the body;
states only choose targets and how stiff each body part is.

| State | What it does |
|---|---|
| `balance` | Normal standing/walking pose and balance. |
| `stumble` | Steps with the gait, braces the arms, keeps the legs strong but looser. |
| `fall` | Pelvis is free, legs go limp, arms and head brace against the `Jump` clip. |
| `getup` | Raises the muscles, lifts the pelvis to standing height and rights the body; returns to `balance` once upright. |
| `relax` | Fully limp and stays down if getting up keeps failing (retries after 3 s). |

Things that trigger a reaction:

- external velocity (actual minus intended) above a threshold;
- a sustained tilt or COM error (debounced so a normal stride lean does not
  trip it);
- a high fall (airborne with a large downward velocity);
- `push(velocity, at)` (off-centre impulse for shoves, bullets, blasts);
- the physics gun releasing a strong throw.

The state changes the per-part pose drive: legs are limp in `fall`, arms are
braced, and the whole body is loose in `relax`. The NPC plays `Jump_Start` /
`Jump` / `Idle` to match. A thrown ragdoll therefore flies, lands, gets up and
walks again instead of staying a stiff mannequin.

## Walking

The AI supplies a desired velocity/yaw. The body is carried by the pelvis root
actuator and the leg muscles follow the rig's **Walk/Sprint animation**, so the
gait is a human stride. The arms are animation-driven and physically free, so
they swing with weight.

A **ProceduralWalk-style gait** is implemented in `_update_ik`: a foot is planted
in world space until it drifts `foot_step_trigger` from the point the body needs
it, then it swings over `foot_step_duration` to a raycast point ahead in the
travel direction, alternating left/right, with a hip dip based on stance width.
The same code also follows ground height.

It is **off by default** (`leg_ik_influence = 0`) because this Blender/Rigify
rig's two-bone leg IK consistently crouches the body at any influence (the leg
IK targets and the ragdoll's support leg fight). Raise `leg_ik_influence` toward
1 if you want to tune the planted-foot gait yourself. The head look-at still
tracks the `player` group when one exists.

## Physics gun

The Useables physics gun's ray now hits the ragdoll's physical bones. The NPC
exposes `kinesis_grab`, `kinesis_hold` and `kinesis_release`; the motor carries
the whole body toward the aim point while the grabbed bone stays under the
beam, and applies the release velocity as a throw. The gun can still hold
`CharacterBody3D` kinesis targets (the cheap animals) with the same code path.

## Generated physical rig

The physical ragdoll is generated with the bundled Ragdoll Generator
(19 bones: hips, 3 spine segments, head/neck, shoulders, arms, hands, thighs,
shins, feet). The generator supplies the collision shapes and biomechanical
masses. Its hinge/6DOF joint-axis heuristics assume a different local bone
orientation than this Blender/Rigify rig, so the scene keeps the proven
rig-compatible joint offsets and cone limits for the generated bones.

## Tuning

AI/intent on `CharacterBody3D`:

- `wander_radius`, `walk_speed`, `run_speed`, `run_chance`
- `idle_time_min/max`, `arrival_distance`, `turn_speed`
- `stuck_time_before_repath`
- `enable_ik`, `leg_ik_influence`, `head_look_influence`
- `foot_step_trigger`, `foot_step_duration`, `foot_step_height`
- `foot_step_cooldown`, `foot_lead_time`, `max_foot_lead`
- `hip_bob_amount`
- `head_look_at_player`, `player_group`

Motor on `PhysicalBoneSimulator3D`:

- `angular_gain`, `max_angular_speed`
- `linear_gain`, `max_linear_speed`
- `leg_linear_drive`, `spine_linear_drive`, `head_linear_drive`
- `balance_enabled`, `hip_height`, `hip_height_gain`, `max_hip_speed`
- `move_velocity`, `desired_yaw`, `max_move_speed`,
  `move_lead_time`, `max_move_lead`
- `idle_hold_stiffness`, `max_idle_speed`, `com_balance_gain`
- `stumble_enabled`, `get_up_enabled`, `get_up_timeout`
- `stumble_external_speed`, `fall_external_speed`
- `fall_tilt`, `stumble_com_error`, `fall_com_error`
- `bone_collision_layer/mask`, `bone_friction`, `ground_mask`

## Placeable

`scenes/placeables/env/env_ragdoll.tscn` is the build-catalog wrapper. It is
auto-discovered by the HUD because it lives in the scanned placeables/env
folder. `requires_voxel_below` is enabled, so it can only be placed on a voxel
top face. The wrapper adds `env`, `placeables`, `ragdoll_npc` and `kinesis`
groups.

The NPC captures its wander origin on its first physics tick, after the build
system has positioned the placeable, so it does not walk back toward the world
origin after placement.
