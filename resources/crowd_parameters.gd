class_name CrowdParameters extends Resource

## Social Force Model preset for `scripts/CrowdManager.gd`.
##
## The manager still exposes the same values inline so existing scenes keep
## working; assigning this resource overrides them once at startup. That makes
## scenario variants (calm / normal / panic) one asset each instead of duplicated
## inspector values. The resource is applied by `apply_to()`.

@export_group("Spatial Hash")
## Hash cell size. Must be at least as large as the interaction cutoff, or a
## pair two cells apart could be missed by the 3x3 sweep.
@export var cell_size: float = 1.5
## Force evaluation interval. Physics runs at 30 Hz, so 1/30 evaluates every
## tick. Raise it (lower rate) only for a documented performance trade.
@export var solve_interval: float = 1.0 / 30.0
## Radius used for the per-agent density measurement.
@export var density_radius: float = 1.4
## Maximum vertical separation for two agents to count as part of the same
## local crowd. One voxel is 1 m, so 0.9 m excludes agents on the floor above
## while still counting people on adjacent stair steps.
@export var density_vertical_tolerance: float = 0.9

@export_group("Social Force - Helbing 1995/2000")
## Strength of the psychological repulsion, newtons.
@export var repulsion_a: float = 2000.0
## Range of the psychological repulsion, metres.
@export var repulsion_b: float = 0.08
## Anisotropy factor lambda: 0 = full anisotropy, 1 = isotropic.
@export_range(0.0, 1.0, 0.01) var anisotropy: float = 0.35
## Pairs further apart than this are ignored. With B = 0.08 m the force is
## already negligible at 1.2 m, so this is a cost cutoff, not a behaviour knob.
@export var social_cutoff: float = 1.2
## Contact stiffness k, N/m.
@export var contact_stiffness: float = 120000.0
## Tangential contact friction kappa, kg/(m*s).
@export var contact_friction: float = 240000.0
## Normal dashpot ratio. 0 = undamped (oscillates), 0.2 = lightly damped.
@export var contact_damping_ratio: float = 0.2
## Hard clamp so a spawn overlap or a pathological pile cannot launch an agent.
@export var max_agent_acceleration: float = 120.0
## Two agents only interact when their body centres are this close vertically.
## Kept below one voxel so crowds on stacked floors do not push through slabs.
@export var vertical_tolerance: float = 0.9


## Copies every field onto a CrowdManager. Called once from the manager's
## `_ready`, before its cutoff validation and contact stats reset.
func apply_to(manager: Node) -> void:
	if manager == null:
		return

	manager.cell_size = cell_size
	manager.solve_interval = solve_interval
	manager.density_radius = density_radius
	manager.density_vertical_tolerance = density_vertical_tolerance
	manager.repulsion_a = repulsion_a
	manager.repulsion_b = repulsion_b
	manager.anisotropy = anisotropy
	manager.social_cutoff = social_cutoff
	manager.contact_stiffness = contact_stiffness
	manager.contact_friction = contact_friction
	manager.contact_damping_ratio = contact_damping_ratio
	manager.max_agent_acceleration = max_agent_acceleration
	manager.vertical_tolerance = vertical_tolerance
