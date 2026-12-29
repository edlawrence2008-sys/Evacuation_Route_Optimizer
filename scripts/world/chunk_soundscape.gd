extends Node3D

## Dynamic chunk-based environmental soundscape framework.
##
## Caches lightweight environmental weights per 16x16 chunk (water, fire,
## foliage, enclosure/indoor vs outdoor, crowd) and smoothly blends registered
## looping stems around the player.
##
## Auto-discovers optional audio files in `res://sounds/ambient/<stem>.(ogg|wav|mp3)`.
## When no user file is present and `use_procedural_fallbacks` is enabled,
## synthesizes subtle, seamless looping AudioStreamWAV stems in memory so the
## soundscape works out of the box and is automatically overridden once real
## audio assets are dropped into `res://sounds/ambient/`.

const BUS_POOL := preload("res://addons/acoustic_raytracer/acoustic_bus_pool.gd")

const CHUNK_SIZE: int = 16
const UPDATE_INTERVAL: float = 0.33
const FADE_SPEED: float = 2.5
const SILENT_DB: float = -60.0
const AMBIENT_DIR: String = "res://sounds/ambient"
const SUPPORTED_EXTS: Array[String] = [".ogg", ".wav", ".mp3"]

## Default stem IDs ready for assignment.
const STEM_OUTDOOR: StringName = &"outdoor"
const STEM_INDOOR: StringName = &"indoor"
const STEM_WATER: StringName = &"water"
const STEM_FIRE: StringName = &"fire"
const STEM_FOLIAGE: StringName = &"foliage"
const STEM_CROWD: StringName = &"crowd"

@export var enabled: bool = true
## When true, generates lightweight procedural fallback WAV loops for stems
## that do not have user-supplied files in `res://sounds/ambient/`.
@export var use_procedural_fallbacks: bool = true

## Stem definitions: id -> { "stream": AudioStream, "bus": StringName, "base_db": float, "player": Node, "weight": float, "spatial": bool }
var _stems: Dictionary = {}
## Cached chunk summaries: Vector2i -> { "water": float, "fire": float, "foliage": float }
var _chunk_cache: Dictionary = {}
var _target_weights: Dictionary = {
	STEM_OUTDOOR: 0.0,
	STEM_INDOOR: 0.0,
	STEM_WATER: 0.0,
	STEM_FIRE: 0.0,
	STEM_FOLIAGE: 0.0,
	STEM_CROWD: 0.0,
}

var _update_accum: float = 0.0
var _connected_grid: Node = null
var _outdoor_target_pos: Vector3 = Vector3.ZERO
var _outdoor_pos_ready: bool = false
var _last_listener: Node3D = null


func _ready() -> void:
	add_to_group("chunk_soundscape")
	process_mode = Node.PROCESS_MODE_PAUSABLE
	_init_default_stems()


func _exit_tree() -> void:
	_unbind_grid()
	for stem_id: StringName in _stems:
		var entry: Dictionary = _stems[stem_id]
		var player: Variant = entry.get("player")
		if is_instance_valid(player):
			if player is AudioStreamPlayer:
				(player as AudioStreamPlayer).stop()
				(player as AudioStreamPlayer).stream = null
			elif player is AudioStreamPlayer3D:
				(player as AudioStreamPlayer3D).stop()
				(player as AudioStreamPlayer3D).stream = null


func _init_default_stems() -> void:
	register_stem(STEM_OUTDOOR, _load_or_fallback_stem(STEM_OUTDOOR), &"ambient", -14.0, true)
	register_stem(STEM_INDOOR, _load_or_fallback_stem(STEM_INDOOR), &"reverb", -18.0, false)
	register_stem(STEM_WATER, _load_or_fallback_stem(STEM_WATER), &"ambient", -12.0, false)
	register_stem(STEM_FIRE, _load_or_fallback_stem(STEM_FIRE), &"reverb", -11.0, false)
	register_stem(STEM_FOLIAGE, _load_or_fallback_stem(STEM_FOLIAGE), &"ambient", -16.0, false)
	# Crowd stays silent unless a user clip exists (NPCs have SoundManager voices).
	register_stem(STEM_CROWD, _find_user_stem(STEM_CROWD), &"reverb", -10.0, false)


func register_stem(
	stem_id: StringName,
	stream: AudioStream = null,
	bus_type: StringName = &"ambient",
	base_volume_db: float = -12.0,
	spatial_3d: bool = false
) -> void:
	var existing: Dictionary = _stems.get(stem_id, {})
	var player: Node = existing.get("player") as Node
	if not existing.is_empty():
		existing["bus"] = bus_type
		existing["base_db"] = base_volume_db
		existing["spatial"] = spatial_3d
		_stems[stem_id] = existing
	else:
		_stems[stem_id] = {
			"stream": null,
			"bus": bus_type,
			"base_db": base_volume_db,
			"player": player,
			"weight": 0.0,
			"spatial": spatial_3d,
		}
	if stream != null:
		set_stem_stream(stem_id, stream)


func set_stem_stream(stem_id: StringName, stream: AudioStream) -> void:
	if not _stems.has(stem_id):
		register_stem(stem_id, stream)
		return
	var entry: Dictionary = _stems[stem_id]
	entry["stream"] = stream
	var is_spatial: bool = bool(entry.get("spatial", false))
	var player: Node = entry.get("player") as Node
	if stream == null:
		if is_instance_valid(player):
			if player is AudioStreamPlayer:
				(player as AudioStreamPlayer).stop()
				(player as AudioStreamPlayer).stream = null
			elif player is AudioStreamPlayer3D:
				(player as AudioStreamPlayer3D).stop()
				(player as AudioStreamPlayer3D).stream = null
		return

	if player == null or not is_instance_valid(player):
		if is_spatial:
			var p3 := AudioStreamPlayer3D.new()
			p3.name = "Soundscape3D_%s" % String(stem_id)
			p3.attenuation_model = AudioStreamPlayer3D.ATTENUATION_DISABLED
			p3.panning_strength = 1.0
			p3.max_distance = 0.0
			add_child(p3)
			player = p3
		else:
			var p2 := AudioStreamPlayer.new()
			p2.name = "Soundscape_%s" % String(stem_id)
			add_child(p2)
			player = p2
		entry["player"] = player

	var target_bus: StringName = _resolve_bus(entry.get("bus", &"ambient"))
	if player is AudioStreamPlayer:
		var p2 := player as AudioStreamPlayer
		p2.bus = target_bus
		p2.stream = stream
		p2.volume_db = SILENT_DB
	elif player is AudioStreamPlayer3D:
		var p3 := player as AudioStreamPlayer3D
		p3.bus = target_bus
		p3.stream = stream
		p3.volume_db = SILENT_DB


func set_enabled(value: bool) -> void:
	enabled = value
	if not enabled:
		for stem_id: StringName in _stems:
			var player: Variant = _stems[stem_id].get("player")
			if is_instance_valid(player):
				if player is AudioStreamPlayer:
					(player as AudioStreamPlayer).stop()
				elif player is AudioStreamPlayer3D:
					(player as AudioStreamPlayer3D).stop()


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
	_update_outdoor_spatial_position(delta)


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
	if _connected_grid.has_signal("blocks_placed") and not _connected_grid.is_connected("blocks_placed", _on_world_changed):
		_connected_grid.connect("blocks_placed", _on_world_changed)
	if _connected_grid.has_signal("blocks_removed") and not _connected_grid.is_connected("blocks_removed", _on_world_changed):
		_connected_grid.connect("blocks_removed", _on_world_changed)
	if _connected_grid.has_signal("structure_collapsed") and not _connected_grid.is_connected("structure_collapsed", _on_world_changed):
		_connected_grid.connect("structure_collapsed", _on_world_changed)


func _unbind_grid() -> void:
	if _connected_grid == null or not is_instance_valid(_connected_grid):
		_connected_grid = null
		return
	if _connected_grid.has_signal("blocks_placed") and _connected_grid.is_connected("blocks_placed", _on_world_changed):
		_connected_grid.disconnect("blocks_placed", _on_world_changed)
	if _connected_grid.has_signal("blocks_removed") and _connected_grid.is_connected("blocks_removed", _on_world_changed):
		_connected_grid.disconnect("blocks_removed", _on_world_changed)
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
	_last_listener = listener
	var origin: Vector3 = listener.global_position if listener != null else Vector3.ZERO
	var openness: float = float(listener.get("current_openness")) if (listener != null and "current_openness" in listener) else 1.0
	var enclosure: float = float(listener.get("current_enclosure")) if (listener != null and "current_enclosure" in listener) else 0.0

	var center_chunk := Vector2i(
		floori(origin.x / float(CHUNK_SIZE)),
		floori(origin.z / float(CHUNK_SIZE))
	)

	var water_sum: float = 0.0
	var fire_sum: float = 0.0
	var foliage_sum: float = 0.0
	var weight_sum: float = 0.0

	for dz in range(-1, 2):
		for dx in range(-1, 2):
			var c := Vector2i(center_chunk.x + dx, center_chunk.y + dz)
			var w: float = 1.0 if (dx == 0 and dz == 0) else 0.45
			var summary: Dictionary = _get_or_build_chunk_summary(c)
			water_sum += float(summary.get("water", 0.0)) * w
			fire_sum += float(summary.get("fire", 0.0)) * w
			foliage_sum += float(summary.get("foliage", 0.0)) * w
			weight_sum += w

	var norm: float = maxf(weight_sum, 0.001)
	_target_weights[STEM_OUTDOOR] = clampf(openness, 0.0, 1.0)
	_target_weights[STEM_INDOOR] = clampf(enclosure, 0.0, 1.0)
	_target_weights[STEM_WATER] = clampf(water_sum / norm, 0.0, 1.0)
	_target_weights[STEM_FIRE] = clampf(fire_sum / norm, 0.0, 1.0)
	_target_weights[STEM_FOLIAGE] = clampf((foliage_sum / norm) * openness, 0.0, 1.0)
	_target_weights[STEM_CROWD] = _sample_crowd_weight(tree, origin)

	# Compute directional outdoor escape target when partially enclosed so outdoor
	# wind audibly pulls toward open doorways/windows.
	if listener != null and is_instance_valid(listener):
		var escape_dir: Vector3 = Vector3.UP
		if "ambient_escape_direction" in listener:
			var raw_dir: Variant = listener.get("ambient_escape_direction")
			if raw_dir is Vector3 and (raw_dir as Vector3).length_squared() > 0.001:
				escape_dir = (raw_dir as Vector3).normalized()
		var pull_dist: float = lerpf(0.0, 6.0, clampf((enclosure - 0.15) / 0.7, 0.0, 1.0))
		_outdoor_target_pos = origin + escape_dir * pull_dist
		_outdoor_pos_ready = true


func _get_or_build_chunk_summary(chunk: Vector2i) -> Dictionary:
	if _chunk_cache.has(chunk):
		return _chunk_cache[chunk]

	var water_score: float = 0.0
	var fire_score: float = 0.0
	var foliage_score: float = 0.0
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

		var foliage_nodes := tree.get_nodes_in_group("foliage")
		if not foliage_nodes.is_empty():
			var min_x: float = float(chunk.x * CHUNK_SIZE)
			var max_x: float = min_x + float(CHUNK_SIZE)
			var min_z: float = float(chunk.y * CHUNK_SIZE)
			var max_z: float = min_z + float(CHUNK_SIZE)
			var f_count: int = 0
			for fn in foliage_nodes:
				if fn is Node3D and is_instance_valid(fn):
					var p: Vector3 = (fn as Node3D).global_position
					if p.x >= min_x and p.x < max_x and p.z >= min_z and p.z < max_z:
						f_count += 1
						if f_count >= 12:
							break
			foliage_score = clampf(float(f_count) / 12.0, 0.0, 1.0)

	var summary := {
		"water": water_score,
		"fire": fire_score,
		"foliage": foliage_score,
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
		var player: Variant = entry.get("player")
		if stream == null or not is_instance_valid(player):
			continue

		var target_w: float = float(_target_weights.get(stem_id, 0.0))
		var cur_w: float = lerpf(float(entry.get("weight", 0.0)), target_w, t)
		entry["weight"] = cur_w

		var base_db: float = float(entry.get("base_db", -12.0))
		var db: float = lerpf(SILENT_DB, base_db, cur_w)

		if player is AudioStreamPlayer:
			var p2 := player as AudioStreamPlayer
			if cur_w <= 0.01:
				if p2.playing:
					p2.stop()
				continue
			p2.volume_db = db
			if not p2.playing:
				p2.play()
		elif player is AudioStreamPlayer3D:
			var p3 := player as AudioStreamPlayer3D
			if cur_w <= 0.01:
				if p3.playing:
					p3.stop()
				continue
			p3.volume_db = db
			if not p3.playing:
				p3.play()


func _update_outdoor_spatial_position(delta: float) -> void:
	if not _outdoor_pos_ready:
		return
	var entry: Dictionary = _stems.get(STEM_OUTDOOR, {})
	var player: Variant = entry.get("player")
	if not (player is AudioStreamPlayer3D) or not is_instance_valid(player):
		return
	var p3 := player as AudioStreamPlayer3D
	var t: float = clampf(delta * 4.5, 0.0, 1.0)
	p3.global_position = p3.global_position.lerp(_outdoor_target_pos, t)


func _resolve_bus(bus_type: StringName) -> StringName:
	if bus_type == &"ambient":
		return BUS_POOL.get_ambient_bus()
	if bus_type == &"reverb":
		return BUS_POOL.get_reverb_bus()
	return &"Master"


func _find_user_stem(stem_id: StringName) -> AudioStream:
	var base := "%s/%s" % [AMBIENT_DIR, String(stem_id)]
	for ext in SUPPORTED_EXTS:
		var candidate := base + ext
		if ResourceLoader.exists(candidate):
			var loaded := ResourceLoader.load(candidate) as AudioStream
			if loaded != null:
				return loaded
	return null


func _load_or_fallback_stem(stem_id: StringName) -> AudioStream:
	var user_stream := _find_user_stem(stem_id)
	if user_stream != null:
		return user_stream
	if not use_procedural_fallbacks:
		return null
	return synthesize_fallback_stem(stem_id)


## Generates a short, seamless looping 16-bit mono AudioStreamWAV in memory for
## testing and out-of-the-box environmental ambience until custom audio files
## are placed in `res://sounds/ambient/`.
static func synthesize_fallback_stem(stem_id: StringName) -> AudioStreamWAV:
	var sample_rate: int = 16000
	var duration_s: float = 2.0
	var count: int = int(sample_rate * duration_s)
	var samples := PackedFloat32Array()
	samples.resize(count)

	var rng := RandomNumberGenerator.new()
	rng.seed = int(hash(String(stem_id))) + 1337

	var lp1: float = 0.0
	var lp2: float = 0.0
	var hp_prev: float = 0.0

	for i in range(count):
		var phase: float = float(i) / float(count)
		var white: float = rng.randf_range(-1.0, 1.0)
		var out_val: float = 0.0

		match stem_id:
			STEM_OUTDOOR:
				# Soft pink/brown wind breeze with slow swell.
				lp1 = lerpf(lp1, white, 0.035)
				lp2 = lerpf(lp2, lp1, 0.08)
				var swell: float = 0.72 + 0.28 * sin(phase * TAU)
				out_val = lp2 * 1.9 * swell
			STEM_INDOOR:
				# Very subtle low-frequency room tone.
				lp1 = lerpf(lp1, white, 0.018)
				lp2 = lerpf(lp2, lp1, 0.04)
				out_val = lp2 * 1.4
			STEM_WATER:
				# Gentle mid-band babble with soft double-cycle modulation.
				lp1 = lerpf(lp1, white, 0.16)
				var band: float = lp1 - lp2
				lp2 = lerpf(lp2, lp1, 0.04)
				var ripple: float = 0.75 + 0.25 * sin(phase * TAU * 2.0)
				out_val = band * 1.6 * ripple
			STEM_FIRE:
				# Warm low rumble + occasional soft crackle pops.
				lp1 = lerpf(lp1, white, 0.05)
				var crackle: float = 0.0
				if rng.randf() < 0.0025:
					crackle = rng.randf_range(0.25, 0.55) * (1.0 if rng.randf() > 0.5 else -1.0)
				out_val = lp1 * 1.8 + crackle
			STEM_FOLIAGE:
				# Light high-mid leaf rustle.
				lp1 = lerpf(lp1, white, 0.30)
				var high_mid: float = lp1 - hp_prev * 0.85
				hp_prev = lp1
				var gust: float = 0.65 + 0.35 * sin(phase * TAU)
				out_val = high_mid * 0.65 * gust
			_:
				lp1 = lerpf(lp1, white, 0.05)
				out_val = lp1

		samples[i] = clampf(out_val * 0.35, -0.95, 0.95)

	# Crossfade the last 10% into the first 10% for click-free seamless looping.
	var fade_len: int = maxi(1, count / 10)
	for i in range(fade_len):
		var a: float = float(i) / float(fade_len)
		samples[i] = lerpf(samples[count - fade_len + i], samples[i], a)

	var pcm := PackedByteArray()
	pcm.resize(count * 2)
	for i in range(count):
		var s16: int = clampi(int(samples[i] * 32767.0), -32768, 32767)
		pcm[i * 2] = s16 & 0xFF
		pcm[i * 2 + 1] = (s16 >> 8) & 0xFF

	var wav := AudioStreamWAV.new()
	wav.format = AudioStreamWAV.FORMAT_16_BITS
	wav.mix_rate = sample_rate
	wav.stereo = false
	wav.loop_mode = AudioStreamWAV.LOOP_FORWARD
	wav.loop_begin = 0
	wav.loop_end = count
	wav.data = pcm
	return wav
