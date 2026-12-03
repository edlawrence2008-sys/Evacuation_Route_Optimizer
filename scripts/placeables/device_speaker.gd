extends Node3D

## Powered acoustic speaker placeable.
## Plays `sound_file` from `res://sounds/speaker/` when powered by a wire,
## and optionally plays `evacuation_sound_file` automatically when
## `play_on_evacuation` is enabled and evacuation mode is active.

const SPEAKER_SOUNDS_DIR := "res://sounds/speaker"
const SUPPORTED_EXTS := [".mp3", ".wav", ".ogg"]

@export var description: String = (
	"Plays a selected sound from sounds/speaker/ when powered. Enable Play On "
	+ "Evacuation to broadcast an evacuation alert automatically."
)
@export var sound_file: String = "alarm_beep.mp3"
@export var evacuation_sound_file: String = "evac_alert.mp3"
@export var play_on_evacuation: bool = false
@export var loop_audio: bool = true
@export_range(-30.0, 12.0, 0.5) var volume_db: float = 0.0
@export var station: String = ""
@export var broadcast_to_station: bool = false
@export var always_listen_station: bool = false

var _audio: AudioStreamPlayer3D = null
var _powered_comp: Node = null
var _wire_powered: bool = false
var _active_file: String = ""
var _broadcast_start_msec: int = 0
var _was_broadcasting: bool = false


func _ready() -> void:
	_audio = get_node_or_null("AudioPlayer") as AudioStreamPlayer3D
	_powered_comp = get_node_or_null("Powered")

	if _audio != null:
		_audio.volume_db = volume_db
		if _audio.has_method("set_base_volume_db"):
			_audio.call("set_base_volume_db", volume_db)

	if _powered_comp != null:
		if _powered_comp.has_signal("powered_changed") and not _powered_comp.is_connected("powered_changed", _on_powered_changed):
			_powered_comp.connect("powered_changed", _on_powered_changed)
		if "powered" in _powered_comp:
			_wire_powered = bool(_powered_comp.get("powered"))

	var gd := get_node_or_null("/root/GlobalData")
	if gd != null and gd.has_signal("evacuation_mode_changed"):
		if not gd.is_connected("evacuation_mode_changed", _on_evacuation_mode_changed):
			gd.connect("evacuation_mode_changed", _on_evacuation_mode_changed)

	var cn := get_node_or_null("/root/ChannelNetwork")
	if cn != null and cn.has_signal("station_broadcast_changed"):
		if not cn.is_connected("station_broadcast_changed", _on_station_broadcast_changed):
			cn.connect("station_broadcast_changed", _on_station_broadcast_changed)

	_refresh_playback()


func _exit_tree() -> void:
	var gd := get_node_or_null("/root/GlobalData")
	if gd != null and gd.has_signal("evacuation_mode_changed"):
		if gd.is_connected("evacuation_mode_changed", _on_evacuation_mode_changed):
			gd.disconnect("evacuation_mode_changed", _on_evacuation_mode_changed)
	var cn := get_node_or_null("/root/ChannelNetwork")
	if cn != null:
		if cn.has_signal("station_broadcast_changed") and cn.is_connected("station_broadcast_changed", _on_station_broadcast_changed):
			cn.disconnect("station_broadcast_changed", _on_station_broadcast_changed)
		if broadcast_to_station and not station.strip_edges().is_empty() and cn.has_method("set_station_broadcast"):
			cn.call("set_station_broadcast", station, get_instance_id(), false, "", loop_audio, 0)
	if _audio != null and _audio.playing:
		_audio.stop()


func get_property_choices(prop_name: String) -> Array[String]:
	if prop_name != "sound_file" and prop_name != "evacuation_sound_file":
		return []
	return _scan_speaker_sounds()


func _on_powered_changed(value: bool) -> void:
	_wire_powered = value
	_refresh_playback()


func _on_evacuation_mode_changed(_enabled: bool) -> void:
	_refresh_playback()


func _on_station_broadcast_changed(changed_station: String) -> void:
	if changed_station == station.strip_edges() and not broadcast_to_station:
		_refresh_playback()


func _refresh_playback() -> void:
	if _audio == null:
		return

	var gd := get_node_or_null("/root/GlobalData")
	var evac_active: bool = bool(gd.get("evacuation_mode")) if gd != null else false
	var cn := get_node_or_null("/root/ChannelNetwork")
	var st := station.strip_edges()

	var target_file: String = ""
	var target_loop: bool = loop_audio
	var seek_sec: float = -1.0

	if not st.is_empty() and not broadcast_to_station and cn != null and cn.has_method("get_station_broadcast"):
		var bcast: Dictionary = cn.call("get_station_broadcast", st)
		if not bcast.is_empty() and (_wire_powered or always_listen_station):
			target_file = String(bcast.get("sound_file", ""))
			target_loop = bool(bcast.get("loop_audio", true))
			var start_msec: int = int(bcast.get("start_msec", 0))
			seek_sec = maxf(0.0, float(Time.get_ticks_msec() - start_msec) / 1000.0)
	else:
		if play_on_evacuation and evac_active:
			target_file = evacuation_sound_file
		elif _wire_powered:
			target_file = sound_file

		if not st.is_empty() and broadcast_to_station and cn != null and cn.has_method("set_station_broadcast"):
			var is_bcast_active: bool = not target_file.is_empty()
			if is_bcast_active and (not _was_broadcasting or target_file != _active_file):
				_broadcast_start_msec = Time.get_ticks_msec()
			_was_broadcasting = is_bcast_active
			cn.call("set_station_broadcast", st, get_instance_id(), is_bcast_active, target_file, loop_audio, _broadcast_start_msec)

	if target_file.is_empty():
		_active_file = ""
		if _audio.playing:
			_audio.stop()
		return

	if target_file != _active_file or _audio.stream == null:
		var stream := _load_speaker_stream(target_file)
		if stream == null:
			_active_file = ""
			if _audio.playing:
				_audio.stop()
			return
		var prev_loop := loop_audio
		loop_audio = target_loop
		_apply_loop_mode(stream)
		loop_audio = prev_loop
		_audio.stream = stream
		_active_file = target_file

	_audio.volume_db = volume_db
	if _audio.has_method("set_base_volume_db"):
		_audio.call("set_base_volume_db", volume_db)

	if not _audio.playing:
		if seek_sec > 0.0 and _audio.stream != null:
			var length: float = _audio.stream.get_length()
			var start_pos: float = fmod(seek_sec, length) if length > 0.05 else 0.0
			_audio.play(start_pos)
		else:
			_audio.play()


func _apply_loop_mode(stream: AudioStream) -> void:
	if stream is AudioStreamWAV:
		(stream as AudioStreamWAV).loop_mode = (
			AudioStreamWAV.LOOP_FORWARD if loop_audio
			else AudioStreamWAV.LOOP_DISABLED
		)
	elif "loop" in stream:
		stream.set("loop", loop_audio)


func _load_speaker_stream(file_name: String) -> AudioStream:
	if file_name.is_empty():
		return null
	var path := "%s/%s" % [SPEAKER_SOUNDS_DIR, file_name]
	if ResourceLoader.exists(path):
		var res := ResourceLoader.load(path)
		if res is AudioStream:
			return res as AudioStream

	var lower := file_name.to_lower()
	if lower.ends_with(".mp3") and FileAccess.file_exists(path):
		return AudioStreamMP3.load_from_file(path)
	if lower.ends_with(".wav") and FileAccess.file_exists(path):
		return AudioStreamWAV.load_from_file(path)
	if lower.ends_with(".ogg") and FileAccess.file_exists(path):
		return AudioStreamOggVorbis.load_from_file(path)
	return null


static func _scan_speaker_sounds() -> Array[String]:
	var found: Dictionary = {}
	var dir := DirAccess.open(SPEAKER_SOUNDS_DIR)
	if dir != null:
		dir.list_dir_begin()
		var fname := dir.get_next()
		while not fname.is_empty():
			if not dir.current_is_dir():
				var clean := fname
				if clean.ends_with(".remap"):
					clean = clean.trim_suffix(".remap")
				if not clean.ends_with(".import"):
					var lower := clean.to_lower()
					for ext in SUPPORTED_EXTS:
						if lower.ends_with(ext):
							found[clean] = true
							break
			fname = dir.get_next()
		dir.list_dir_end()

	var result: Array[String] = []
	for key: String in found:
		result.append(key)
	result.sort()
	if result.is_empty():
		result.append("")
	return result
