class_name AcousticAudioPlayer3D
extends AudioStreamPlayer3D

const BusPool = preload("res://addons/acoustic_raytracer/acoustic_bus_pool.gd")
const ListenerScript = preload("res://addons/acoustic_raytracer/acoustic_listener_3d.gd")
const VoxelSampler = preload("res://addons/acoustic_raytracer/acoustic_voxel_sampler.gd")

## Drop-in 3D audio player with:
##   1. Direct multi-wall occlusion + tiered LPF muffling (AcousticBusPool)
##   2. Sound path-based tracing (corridor / doorway diffraction via NavGridMap
##      or physics fallback) with smooth virtual-source repositioning
##   3. Automatic routing into the listener's ray-traced dynamic reverb bus
##
## External scripts can continue setting `volume_db`, `stream`, `pitch_scale`,
## and calling `play()` / `stop()` normally; external `volume_db` changes are
## preserved as the un-occluded base volume automatically.

@export_group("Acoustic Settings")
@export var acoustic_enabled: bool = true
## Enables indirect air-path tracing around corners and through doorways when
## direct line-of-sight is blocked.
@export var enable_path_tracing: bool = true
## Shifts playback position smoothly toward the doorway/corner where the traced
## sound path enters the listener's line of sight.
@export var reposition_to_virtual_source: bool = true
## Physics collision mask for occlusion rays (layer 1 = static world/blocks).
@export_flags_3d_physics var occlusion_mask: int = 1
## Maximum distance from listener at which occlusion/path tracing runs.
@export_range(4.0, 128.0, 1.0) var max_acoustic_distance: float = 40.0
## Seconds between occlusion/path queries (jittered per player to spread load).
@export_range(0.03, 0.5, 0.01) var update_interval: float = 0.12

@export_group("Occlusion & LPF Tuning")
@export_range(1, 5, 1) var max_wall_penetrations: int = 3
## Volume drop (dB) per solid wall penetrated along the direct path.
@export_range(0.0, 24.0, 0.5) var wall_attenuation_db: float = 7.5
## Clear (unoccluded) cutoff frequency in Hz.
@export_range(4000.0, 22000.0, 100.0) var clear_cutoff_hz: float = 20500.0
## Minimum muffled cutoff frequency in Hz after heavy concrete/multi-wall occlusion.
@export_range(150.0, 4000.0, 50.0) var occluded_cutoff_hz: float = 220.0
## Uses voxel DDA + BlockMaterials surface mass density (Acoustic Mass Law) when
## a NavGridMap is present; falls back to physics wall counting otherwise.
@export var use_mass_law_dda: bool = true
## Additional high-frequency roll-off per radian of path bend (diffraction).
@export_range(0.0, 1.0, 0.05) var diffraction_lpf_strength: float = 0.35
## Extra volume loss (dB) per metre that the diffracted path exceeds direct distance.
@export_range(0.0, 3.0, 0.05) var path_excess_db_per_meter: float = 0.65
## Smoothing speed for cutoff, volume offset, and virtual position transitions.
@export_range(1.0, 25.0, 0.5) var smoothing_speed: float = 10.0

## Live diagnostic state.
var current_occlusion: float = 0.0
var current_cutoff_hz: float = 20500.0
var current_volume_offset_db: float = 0.0
var current_mass_density: float = 0.0
var last_path_found: bool = false
var last_path_length: float = 0.0

var _base_volume_db: float = 0.0
var _last_applied_volume_db: float = 0.0
var _local_anchor: Vector3 = Vector3.ZERO
var _has_local_anchor: bool = false
var _listener: ListenerScript = null
var _update_timer: float = 0.0

var _target_cutoff_hz: float = 20500.0
var _target_volume_offset_db: float = 0.0
var _target_virtual_pos: Vector3 = Vector3.ZERO
var _use_virtual_pos: bool = false
var _smoothed_virtual_pos: Vector3 = Vector3.ZERO
var _virtual_pos_initialized: bool = false
var _exclude_rids: Array[RID] = []


func _ready() -> void:
	if Engine.is_editor_hint():
		return
	initialize_acoustics()


## Initializes bus routing, anchor tracking, and listener lookup.
## Safe to call manually right after attaching this script via `set_script()`.
func initialize_acoustics() -> void:
	_base_volume_db = volume_db
	_last_applied_volume_db = volume_db
	_local_anchor = position
	_has_local_anchor = true
	_update_timer = randf_range(0.0, update_interval)

	BusPool.ensure_buses()
	if acoustic_enabled:
		bus = BusPool.get_bus_for_cutoff(clear_cutoff_hz)

	_collect_parent_rids()
	_find_listener()


## Explicitly sets the un-occluded base volume (optional; setting `volume_db`
## directly is also automatically detected).
func set_base_volume_db(db: float) -> void:
	_base_volume_db = db
	_apply_volume()


func _physics_process(delta: float) -> void:
	if Engine.is_editor_hint() or not acoustic_enabled:
		return

	# Detect if external code modified `volume_db` directly (e.g. SoundManager).
	if absf(volume_db - _last_applied_volume_db) > 0.02:
		_base_volume_db = volume_db

	if not playing:
		# Reset virtual offset when idle so transform stays clean.
		if _use_virtual_pos and _has_local_anchor:
			position = _local_anchor
			_use_virtual_pos = false
			_virtual_pos_initialized = false
		return

	if _listener == null or not is_instance_valid(_listener) or not _listener.is_inside_tree():
		_find_listener()
		if _listener == null:
			return

	if not _listener.enabled:
		if current_occlusion > 0.0 or not is_equal_approx(current_volume_offset_db, 0.0):
			current_occlusion = 0.0
			current_cutoff_hz = clear_cutoff_hz
			current_volume_offset_db = 0.0
			bus = BusPool.get_bus_for_cutoff(clear_cutoff_hz)
			_apply_volume()
		return

	var anchor_world: Vector3 = _get_anchor_world_pos()
	var listener_pos: Vector3 = _listener.global_position
	var direct_dist: float = anchor_world.distance_to(listener_pos)

	if direct_dist > max_acoustic_distance:
		return

	_update_timer -= delta
	if _update_timer <= 0.0:
		_update_timer = update_interval
		_evaluate_acoustics(anchor_world, listener_pos, direct_dist)

	var t: float = clampf(delta * smoothing_speed, 0.0, 1.0)
	current_cutoff_hz = lerpf(current_cutoff_hz, _target_cutoff_hz, t)
	current_volume_offset_db = lerpf(current_volume_offset_db, _target_volume_offset_db, t)

	var desired_bus: StringName = BusPool.get_bus_for_cutoff(current_cutoff_hz)
	if bus != desired_bus:
		bus = desired_bus
	_apply_volume()

	if reposition_to_virtual_source:
		var goal_pos: Vector3 = _target_virtual_pos if _use_virtual_pos else anchor_world
		if not _virtual_pos_initialized:
			_smoothed_virtual_pos = goal_pos
			_virtual_pos_initialized = true
		else:
			_smoothed_virtual_pos = _smoothed_virtual_pos.lerp(goal_pos, t)
		global_position = _smoothed_virtual_pos


func _evaluate_acoustics(anchor_world: Vector3, listener_pos: Vector3, direct_dist: float) -> void:
	var world: World3D = get_world_3d()
	if world == null:
		return
	var space_state: PhysicsDirectSpaceState3D = world.direct_space_state
	if space_state == null:
		return

	var exclude: Array[RID] = _build_exclude_list()
	var total_density: float = 0.0
	var direct_loss_db: float = 0.0
	var direct_cutoff: float = clear_cutoff_hz
	var occ_ratio: float = 0.0
	var is_occluded: bool = false

	# 1. Preferred path: O(1) Voxel DDA + Acoustic Mass Law (Devlog #31).
	var sampler: VoxelSampler = _listener.voxel_sampler if _listener != null else null
	if use_mass_law_dda and sampler != null and sampler.is_bound():
		var dda: Dictionary = sampler.trace_mass_dda(anchor_world, listener_pos, 96)
		total_density = float(dda.get("total_density", 0.0))
		# Also check moving SubLevel bodies (layer 4) via 1 fast physics ray.
		var sub_query := PhysicsRayQueryParameters3D.create(anchor_world, listener_pos, SubLevel.SUBLEVEL_LAYER, exclude)
		sub_query.hit_from_inside = false
		if not space_state.intersect_ray(sub_query).is_empty():
			total_density += 160.0

		if total_density > 0.5:
			is_occluded = true
			var ml: Dictionary = VoxelSampler.compute_mass_law(total_density, clear_cutoff_hz, occluded_cutoff_hz)
			direct_loss_db = float(ml["loss_db"])
			direct_cutoff = float(ml["cutoff_hz"])
			occ_ratio = float(ml["occlusion"])
	else:
		# 2. Fallback: physics raycast wall counting for non-voxel scenes.
		var wall_hits: int = _count_wall_penetrations(space_state, anchor_world, listener_pos, exclude)
		if wall_hits > 0:
			is_occluded = true
			total_density = float(wall_hits) * 180.0
			occ_ratio = clampf(float(wall_hits) / float(max_wall_penetrations), 0.35, 1.0)
			direct_loss_db = -wall_attenuation_db * float(wall_hits)
			direct_cutoff = lerpf(clear_cutoff_hz * 0.35, occluded_cutoff_hz, occ_ratio)

	current_mass_density = total_density

	if not is_occluded:
		# Clear direct line-of-sight!
		current_occlusion = 0.0
		last_path_found = false
		last_path_length = direct_dist
		_target_cutoff_hz = clear_cutoff_hz
		_target_volume_offset_db = 0.0
		_use_virtual_pos = false
		_target_virtual_pos = anchor_world
		if _listener.debug_draw:
			_listener.submit_debug_segment(anchor_world, listener_pos, Color(0.25, 1.0, 0.35, 0.45))
		return

	if _listener.debug_draw:
		# Yellow for thin glass/wood, deep red for heavy concrete/multi-wall occlusion.
		var occ_col: Color = Color(1.0, 0.85, 0.15, 0.6).lerp(Color(1.0, 0.15, 0.1, 0.7), occ_ratio)
		_listener.submit_debug_segment(anchor_world, listener_pos, occ_col)

	# Trace indirect air path around walls / through doorways.
	var path_res: Dictionary = {}
	if enable_path_tracing and _listener.path_tracer != null:
		path_res = _listener.path_tracer.trace_path(
			space_state,
			anchor_world,
			listener_pos,
			occlusion_mask,
			max_acoustic_distance,
			exclude
		)

	if not path_res.is_empty() and (path_res["found"] as bool):
		last_path_found = true
		var path_len: float = float(path_res["path_length"])
		var bend_rad: float = float(path_res["bend_angle_rad"])
		var virtual_pos: Vector3 = path_res["virtual_source_pos"]
		last_path_length = path_len

		var excess_dist: float = maxf(0.0, path_len - direct_dist)
		var path_loss_db: float = -(excess_dist * path_excess_db_per_meter + bend_rad * 1.4)
		# Diffraction rolls off high frequencies proportionally to bend angle.
		var bend_factor: float = clampf((bend_rad / PI) * diffraction_lpf_strength, 0.0, 0.85)
		var path_cutoff: float = lerpf(clear_cutoff_hz * 0.72, occluded_cutoff_hz * 1.35, bend_factor)

		if _listener.debug_draw:
			var pts: PackedVector3Array = path_res["points"]
			for i in range(1, pts.size()):
				_listener.submit_debug_segment(pts[i - 1], pts[i], Color(1.0, 0.2, 0.95, 0.9))

		# Compare diffracted air-path energy against direct through-wall transmission.
		if path_loss_db > direct_loss_db:
			current_occlusion = clampf(0.25 + bend_factor * 0.6, 0.0, 1.0)
			_target_volume_offset_db = clampf(path_loss_db, -28.0, 0.0)
			_target_cutoff_hz = path_cutoff
			_use_virtual_pos = true
			_target_virtual_pos = virtual_pos
			return

	# Fall back to muffled through-wall transmission.
	last_path_found = false
	last_path_length = direct_dist
	current_occlusion = occ_ratio
	_target_volume_offset_db = clampf(direct_loss_db, -30.0, 0.0)
	_target_cutoff_hz = direct_cutoff
	_use_virtual_pos = false
	_target_virtual_pos = anchor_world


func _count_wall_penetrations(
	space_state: PhysicsDirectSpaceState3D,
	from_pos: Vector3,
	to_pos: Vector3,
	exclude: Array[RID]
) -> int:
	var dir: Vector3 = (to_pos - from_pos).normalized()
	var cursor: Vector3 = from_pos
	var hits: int = 0

	for _i in range(max_wall_penetrations):
		if cursor.distance_squared_to(to_pos) < 0.09:
			break
		var query := PhysicsRayQueryParameters3D.create(cursor, to_pos, occlusion_mask, exclude)
		query.hit_from_inside = false
		var hit: Dictionary = space_state.intersect_ray(query)
		if hit.is_empty():
			break
		hits += 1
		var hit_pos: Vector3 = hit["position"]
		# Step slightly past the wall surface to detect additional walls behind it.
		cursor = hit_pos + dir * 0.35

	return hits


func _get_anchor_world_pos() -> Vector3:
	var p: Node = get_parent()
	if p is Node3D and _has_local_anchor:
		return (p as Node3D).to_global(_local_anchor)
	return global_position


func _apply_volume() -> void:
	var applied: float = _base_volume_db + current_volume_offset_db
	volume_db = applied
	_last_applied_volume_db = applied


func _find_listener() -> void:
	var tree: SceneTree = get_tree()
	if tree == null:
		return
	var node: Node = tree.get_first_node_in_group("acoustic_listener")
	if node is ListenerScript:
		_listener = node as ListenerScript


func _collect_parent_rids() -> void:
	_exclude_rids.clear()
	var node: Node = get_parent()
	while node != null:
		if node is CollisionObject3D:
			_exclude_rids.append((node as CollisionObject3D).get_rid())
		node = node.get_parent()


func _build_exclude_list() -> Array[RID]:
	var list: Array[RID] = _exclude_rids.duplicate()
	if _listener != null:
		for rid in _listener.get_exclude_rids():
			if not list.has(rid):
				list.append(rid)
	return list
