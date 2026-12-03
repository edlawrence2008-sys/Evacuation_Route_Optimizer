extends Node

## Central Channel & Station coordinator for wired/wireless devices, radio
## speakers, and FNAF-style security camera groups.
##
## 1. Logic Channels: wireless binary ON/OFF bridging between Channel Relays.
## 2. Radio Stations: synchronized audio broadcasts across tuned Speakers.
## 3. Camera Channels: groups DeviceSecurityCamera nodes by channel for the
##    Camera Tablet monitor.

signal logic_channel_changed(channel: String, powered: bool)
signal station_broadcast_changed(station: String)
signal cameras_changed()

## channel_name -> { source_id: bool }
var _logic_transmitters: Dictionary = {}
## channel_name -> bool
var _logic_channel_state: Dictionary = {}

## station_name -> { source_id -> { "sound_file": String, "loop": bool, "start_msec": int } }
var _station_sources: Dictionary = {}
## station_name -> Dictionary (active broadcast)
var _station_active: Dictionary = {}

## Registered DeviceSecurityCamera nodes
var _cameras: Array = []


# ==============================================================================
# LOGIC CHANNELS
# ==============================================================================

func set_channel_transmitter(channel: String, source_id: int, powered: bool) -> void:
	var ch := channel.strip_edges()
	if ch.is_empty():
		return
	if not _logic_transmitters.has(ch):
		_logic_transmitters[ch] = {}
	var map: Dictionary = _logic_transmitters[ch]
	if powered:
		map[source_id] = true
	else:
		map.erase(source_id)
		if map.is_empty():
			_logic_transmitters.erase(ch)

	var new_state: bool = _logic_transmitters.has(ch) and not (_logic_transmitters[ch] as Dictionary).is_empty()
	var old_state: bool = bool(_logic_channel_state.get(ch, false))
	if new_state != old_state:
		_logic_channel_state[ch] = new_state
		logic_channel_changed.emit(ch, new_state)


func clear_channel_transmitter(channel: String, source_id: int) -> void:
	set_channel_transmitter(channel, source_id, false)


func get_channel_powered(channel: String) -> bool:
	var ch := channel.strip_edges()
	if ch.is_empty():
		return false
	return bool(_logic_channel_state.get(ch, false))


# ==============================================================================
# RADIO / SPEAKER STATIONS
# ==============================================================================

func set_station_broadcast(
	station: String,
	source_id: int,
	active: bool,
	sound_file: String,
	loop_audio: bool,
	start_msec: int
) -> void:
	var st := station.strip_edges()
	if st.is_empty():
		return
	if not _station_sources.has(st):
		_station_sources[st] = {}
	var srcs: Dictionary = _station_sources[st]

	if active and not sound_file.is_empty():
		srcs[source_id] = {
			"source_id": source_id,
			"sound_file": sound_file,
			"loop_audio": loop_audio,
			"start_msec": start_msec,
		}
	else:
		srcs.erase(source_id)
		if srcs.is_empty():
			_station_sources.erase(st)

	var next_active: Dictionary = {}
	if _station_sources.has(st):
		var dict: Dictionary = _station_sources[st]
		if not dict.is_empty():
			var first_key: Variant = dict.keys()[0]
			next_active = (dict[first_key] as Dictionary).duplicate()

	var prev_active: Dictionary = _station_active.get(st, {})
	if next_active != prev_active:
		if next_active.is_empty():
			_station_active.erase(st)
		else:
			_station_active[st] = next_active
		station_broadcast_changed.emit(st)


func get_station_broadcast(station: String) -> Dictionary:
	var st := station.strip_edges()
	if st.is_empty():
		return {}
	return (_station_active.get(st, {}) as Dictionary).duplicate()


# ==============================================================================
# SECURITY CAMERA CHANNELS
# ==============================================================================

func register_camera(cam: Node) -> void:
	if cam == null or _cameras.has(cam):
		return
	_cameras.append(cam)
	cameras_changed.emit()


func unregister_camera(cam: Node) -> void:
	if _cameras.has(cam):
		_cameras.erase(cam)
		cameras_changed.emit()


func notify_camera_updated() -> void:
	cameras_changed.emit()


func get_cameras(channel_filter: String = "") -> Array:
	var clean_filter := channel_filter.strip_edges()
	var out: Array = []
	for i in range(_cameras.size() - 1, -1, -1):
		var c: Variant = _cameras[i]
		if not is_instance_valid(c):
			_cameras.remove_at(i)
			continue
		if clean_filter.is_empty() or String(c.get("channel")).strip_edges() == clean_filter:
			out.append(c)
	out.reverse()
	return out


func get_camera_channels() -> Array[String]:
	var seen: Dictionary = {}
	for cam in get_cameras(""):
		var ch := String(cam.get("channel")).strip_edges()
		if not ch.is_empty():
			seen[ch] = true
	var out: Array[String] = []
	for k: String in seen:
		out.append(k)
	out.sort()
	return out


func clear_all() -> void:
	_logic_transmitters.clear()
	_logic_channel_state.clear()
	_station_sources.clear()
	_station_active.clear()
	_cameras.clear()
	cameras_changed.emit()
