class_name VFireCluster
extends RefCounted

## Spatial cluster of nearby VFireNodes (mirroring lua/entities/vfire_cluster/shared.lua).
##
## Computes shared centroid, cluster magnitude (from max fire state), and outdoor
## wind exposure so indoor room fires rise vertically while outdoor fires lean
## strongly with the wind.

const CLUSTER_RADIUS: float = 6.0
const CLUSTER_RADIUS_SQ: float = CLUSTER_RADIUS * CLUSTER_RADIUS

var center: Vector3 = Vector3.ZERO
var fires: Array[VFireNode] = []
var max_state: int = 1
var magnitude: float = 0.2
var wind_exposure: float = 0.5
var _wind_check_accum: float = 999.0


func add_fire(fire: VFireNode) -> void:
	if fire == null or fires.has(fire):
		return
	if fire.cluster != null and fire.cluster != self:
		fire.cluster.remove_fire(fire)
	var cnt := fires.size()
	fires.append(fire)
	fire.cluster = self
	if cnt == 0:
		center = fire.local_pos
	else:
		center = (center * float(cnt) + fire.local_pos) / float(cnt + 1)
	_recompute_magnitude()


func remove_fire(fire: VFireNode) -> void:
	var idx := fires.find(fire)
	if idx < 0:
		return
	fires.remove_at(idx)
	if fire.cluster == self:
		fire.cluster = null
	if fires.is_empty():
		max_state = 0
		magnitude = 0.0
		return
	var sum := Vector3.ZERO
	for f: VFireNode in fires:
		sum += f.local_pos
	center = sum / float(fires.size())
	_recompute_magnitude()


func is_empty() -> bool:
	return fires.is_empty()


func _recompute_magnitude() -> void:
	var best := 0
	for f: VFireNode in fires:
		if f.alive and f.state > best:
			best = f.state
	max_state = best
	magnitude = clampf(float(max_state) * 0.2, 0.0, 1.0)


func refresh(dt: float, host: VoxelCellHost, wind_dir: Vector2) -> void:
	# Prune dead fires
	var i := fires.size() - 1
	while i >= 0:
		if not fires[i].alive:
			fires[i].cluster = null
			fires.remove_at(i)
		i -= 1
	if fires.is_empty():
		max_state = 0
		magnitude = 0.0
		return

	var sum := Vector3.ZERO
	var best := 0
	for f: VFireNode in fires:
		sum += f.local_pos
		if f.state > best:
			best = f.state
	center = sum / float(fires.size())
	max_state = best
	magnitude = clampf(float(max_state) * 0.2, 0.0, 1.0)

	_wind_check_accum += dt
	if _wind_check_accum >= 4.0 and host != null and host.is_valid():
		_wind_check_accum = 0.0
		wind_exposure = _probe_wind_exposure(host, wind_dir)


## Probes upward and windward against the voxel host to estimate outdoor exposure
## (0.0 = enclosed room, 1.0 = open outdoor space).
func _probe_wind_exposure(host: VoxelCellHost, wind_dir: Vector2) -> float:
	var w3 := Vector3(-wind_dir.x, 0.45, -wind_dir.y).normalized()
	var dirs: Array[Vector3] = [
		Vector3.UP,
		w3,
		(w3 + Vector3(0.3, 0.5, -0.3)).normalized(),
	]
	var open_score := 0.0
	for dir: Vector3 in dirs:
		var blocked := false
		for step_i in range(1, 9):
			var p := center + dir * float(step_i)
			var cell := host.world_to_cell(p) if not host.is_sublevel() else VFireNode._local_to_cell(p, host)
			if host.has_cell(cell):
				blocked = true
				break
		if not blocked:
			open_score += 1.0 / 3.0
	return clampf(open_score, 0.08, 1.0)
