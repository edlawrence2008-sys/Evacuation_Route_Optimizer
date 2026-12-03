extends Node

## Dynamic chunk-based environmental soundscape framework.
##
## Caches lightweight environmental weights per 16x16 chunk (water, fire,
## enclosure/indoor vs outdoor, crowd) and smoothly blends registered looping
## stems around the player.
##
## No audio streams are bundled by default; call `set_stem_stream(id, stream)`
## or `register_stem(id, stream, bus_type)` to attach your own soundscape files.

const BUS_POOL := preload("res://addons/acoustic_raytracer/acoustic_bus_pool.gd")

const CHUNK_SIZE: int = 16
const UPDATE_INTERVAL: float = 0.33
const FADE_SPEED: float = 2.5
const SILENT_DB: float = -60.0

## Default stem IDs ready for assignment.
const STEM_OUTDOOR: StringName = &"outdoor"
const STEM_INDOOR: StringName = &"indoor"
const STEM_WATER: StringName = &"water"
const STEM_FIRE: StringName = &"fire"
const STEM_CROWD: StringName = &"crowd"

@export var enabled: bool = true

## Stem definitions: id -> { "stream": AudioStream, "bus": StringName, "base_db": float, "player": AudioStreamPlayer, "weight": float }
var _stems: Dictionary = {}
## Cached chunk summaries: Vector2i -> { "water": float, "fire": float, "indoor": float }
var _chunk_cache: Dictionary = {}
var _target_weights: Dictionary = {
	STEM_OUTDOOR: 0.0,
	STEM_INDOOR: 0.0,
	STEM_WATER: 0.0,
	STEM_FIRE: 0.0,
	STEM_CROWD: 0.0,
}

var _update_accum: float = 0.0
var _connected_grid: Node = null


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_PAUSABLE
	_init_default_stems()


func _init_default_stems() -> void:
	register_stem(STEM_OUTDOOR, null, &"ambient", -6.0)
	register_stem(STEM_INDOOR, null, &"reverb", -8.0)
	register_stem(STEM_WATER, null, &"ambient", -6.0)
	register_stem(STEM_FIRE, null, &"reverb", -6.0)
	register_stem(STEM_CROWD, null, &"reverb", -8.0)


func register_stem(
	stem_id: StringName,
	stream: AudioStream = null,
	bus_type: StringName = &"ambient",
	base_volume_db: float = -6.0
) -> void:
	var existing: Dictionary = _stems.get(stem_id, {})
	var player: AudioStreamPlayer = existing.get("player") as AudioStreamPlayer
	if not existing.is_empty():
		existing["bus"] = bus_type
		existing["base_db"] = base_volume_db
		_stems[stem_id] = existing
	else:
		_stems[stem_id] = {
			"stream": null,
			"bus": bus_type,
			"base_db": base_volume_db,
			"player": player,
			"weight": 0.0,
		}
	if stream != null:
		set_stem_stream(stem_id, stream)


func set_stem_stream(stem_id: StringName, stream: AudioStream) -> void:
	if not _stems.has(stem_id):
		register_stem(stem_id, stream)
		return
	var entry: Dictionary = _stems[stem_id]
	entry["stream"] = stream
	var player: AudioStreamPlayer = entry.get("player") as AudioStreamPlayer
	if stream == null:
		if is_instance_valid(player):
			player.stop()
			player.stream = null
		return

	if player == null or not is_instance_valid(player):
		player = AudioStreamPlayer.new()
		player.name = "Soundscape_%s" % String(stem_id)
		add_child(player)
		entry["player"] = player

	player.bus = _resolve_bus(entry.get("bus", &"ambient"))
	player.stream = stream
	player.volume_db = SILENT_DB


func get_weights() -> Dictionary:
	return _target_weights.duplicate()


func get_stem_ids() -> Array[StringName]:
	var ids: Array[StringName] = []
	for k: StringName in _stems:
		ids.append(k)
	return ids


func clear_cache() -> void:
	_chunk_cache.clear()


func _process(delta: float) -> void:
	if not enabled:
		return

	_ensure_grid()

	_update_accum += delta
	if _update_accum >= UPDATE_INTERVAL:
		_update_accum = 0.0
		_sample_environment()

	_update_stem_volumes(delta)


func _ensure_grid() -> void:
	var tree := get_tree()
	if tree == null:
		return
	var found := tree.get_first_node_in_group("grid_map")
	if found == _connected_grid:
		return
	_unbind_grid()
	_connected_grid = found
	_chunk_cache.clear()
	if _connected_grid == null or not is_instance_valid(_connected_grid):
		return
	if _connected_grid.has_signal("block_placed") and not _connected_grid.is_connected("block_placed", _on_world_changed):
		_connected_grid.connect("block_placed", _on_world_changed)
	if _connected_grid.has_signal("block_removed") and not _connected_grid.is_connected("block_removed", _on_world_changed):
		_connected_grid.connect("block_removed", _on_world_changed)
	if _connected_grid.has_signal("structure_collapsed") and not _connected_grid.is_connected("structure_collapsed", _on_world_changed):
		_connected_grid.connect("structure_collapsed", _on_world_changed)


func _unbind_grid() -> void:
	if _connected_grid == null or not is_instance_valid(_connected_grid):
		_connected_grid = null
		return
	if _connected_grid.has_signal("block_placed") and _connected_grid.is_connected("block_placed", _on_world_changed):
		_connected_grid.disconnect("block_placed", _on_world_changed)
	if _connected_grid.has_signal("block_removed") and _connected_grid.is_connected("block_removed", _on_world_changed):
		_connected_grid.disconnect("block_removed", _on_world_changed)
	if _connected_grid.has_signal("structure_collapsed") and _connected_grid.is_connected("structure_collapsed", _on_world_changed):
		_connected_grid.disconnect("structure_collapsed", _on_world_changed)
	_connected_grid = null


func _on_world_changed(arg1: Variant = null, _arg2: Variant = null) -> void:
	if arg1 is Vector3i:
		_invalidate_chunk_for_cell(arg1 as Vector3i)
	elif arg1 is Array:
		for c in arg1:
			if c is Vector3i:
				_invalidate_chunk_for_cell(c as Vector3i)


func _invalidate_chunk_for_cell(cell: Vector3i) -> void:
	var chunk := Vector2i(floori(float(cell.x) / float(CHUNK_SIZE)), floori(float(cell.z) / float(CHUNK_SIZE)))
	_chunk_cache.erase(chunk)


func _sample_environment() -> void:
	var tree := get_tree()
	if tree == null:
		return

	var listener := tree.get_first_node_in_group("acoustic_listener") as Node3D
	var origin: Vector3 = listener.global_position if listener != null else Vector3.ZERO
	var openness: float = float(listener.get("current_openness")) if (listener != null and "current_openness" in listener) else 1.0
	var enclosure: float = float(listener.get("current_enclosure")) if (listener != null and "current_enclosure" in listener) else 0.0

	var center_chunk := Vector2i(
		floori(origin.x / float(CHUNK_SIZE)),
		floori(origin.z / float(CHUNK_SIZE))
	)

	var water_sum: float = 0.0
	var fire_sum: float = 0.0
	var weight_sum: float = 0.0

	for dz in range(-1, 2):
		for dx in range(-1, 2):
			var c := Vector2i(center_chunk.x + dx, center_chunk.y + dz)
			var w: float = 1.0 if (dx == 0 and dz == 0) else 0.45
			var summary: Dictionary = _get_or_build_chunk_summary(c)
			water_sum += float(summary.get("water", 0.0)) * w
			fire_sum += float(summary.get("fire", 0.0)) * w
			weight_sum += w

	var norm: float = maxf(weight_sum, 0.001)
	_target_weights[STEM_OUTDOOR] = clampf(openness, 0.0, 1.0)
	_target_weights[STEM_INDOOR] = clampf(enclosure, 0.0, 1.0)
	_target_weights[STEM_WATER] = clampf(water_sum / norm, 0.0, 1.0)
	_target_weights[STEM_FIRE] = clampf(fire_sum / norm, 0.0, 1.0)
	_target_weights[STEM_CROWD] = _sample_crowd_weight(tree, origin)


func _get_or_build_chunk_summary(chunk: Vector2i) -> Dictionary:
	if _chunk_cache.has(chunk):
		return _chunk_cache[chunk]

	var water_score: float = 0.0
	var fire_score: float = 0.0
	var tree := get_tree()

	if tree != null:
		var water_world := tree.get_first_node_in_group("water_world")
		if water_world != null and water_world.has_method("get_water_height"):
			var wx: float = (float(chunk.x) + 0.5) * float(CHUNK_SIZE)
			var wz: float = (float(chunk.y) + 0.5) * float(CHUNK_SIZE)
			var wh: float = float(water_world.call("get_water_height", Vector3(wx, 0.0, wz)))
			if wh > 0.05:
				water_score = clampf(wh * 0.4, 0.0, 1.0)

		var fire_world := tree.get_first_node_in_group("world_fire")
		if fire_world != null and fire_world.has_method("get_chunk_fire_intensity"):
			fire_score = clampf(float(fire_world.call("get_chunk_fire_intensity", chunk)), 0.0, 1.0)

	var summary := {
		"water": water_score,
		"fire": fire_score,
	}
	_chunk_cache[chunk] = summary
	return summary


func _sample_crowd_weight(tree: SceneTree, origin: Vector3) -> float:
	var npcs := tree.get_nodes_in_group("npc")
	if npcs.is_empty():
		return 0.0
	var nearby: int = 0
	for n in npcs:
		if is_instance_valid(n) and n is Node3D:
			if (n as Node3D).global_position.distance_squared_to(origin) <= 256.0: # 16m radius
				nearby += 1
	return clampf(float(nearby) / 16.0, 0.0, 1.0)


func _update_stem_volumes(delta: float) -> void:
	var t: float = clampf(delta * FADE_SPEED, 0.0, 1.0)
	for stem_id: StringName in _stems:
		var entry: Dictionary = _stems[stem_id]
		var stream: Variant = entry.get("stream")
		var player: AudioStreamPlayer = entry.get("player") as AudioStreamPlayer
		if stream == null or player == null or not is_instance_valid(player):
			continue

		var target_w: float = float(_target_weights.get(stem_id, 0.0))
		var cur_w: float = lerpf(float(entry.get("weight", 0.0)), target_w, t)
		entry["weight"] = cur_w

		if cur_w <= 0.01:
			if player.playing:
				player.stop()
			continue

		var base_db: float = float(entry.get("base_db", -6.0))
		player.volume_db = lerpf(SILENT_DB, base_db, cur_w)
		if not player.playing:
			player.play()


func _resolve_bus(bus_type: StringName) -> StringName:
	if bus_type == &"ambient":
		return BUS_POOL.get_ambient_bus()
	if bus_type == &"reverb":
		return BUS_POOL.get_reverb_bus()
	return &"Master"
