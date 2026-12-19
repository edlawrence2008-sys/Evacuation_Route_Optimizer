extends Node3D

## Configurable Clock logic placeable (1 input, 1 output).
##
## Lets power pass depending on mode:
##   - Time of Day: passes between `start_hour` and `end_hour` (24h, wrap-safe)
##   - Day:         passes during daytime (06:00 - 18:00)
##   - Night:       passes during nighttime (18:00 - 06:00)
##   - Timer:       passes whenever powered (pure delay / random-delay timer)
##
## Each mode supports either a fixed delay (`delay_seconds`) or a randomized
## delay range (`delay_min..delay_max`) when `randomize_delay` is checked.
## Press E in-world to cycle mode, or configure all fields in the Property tab.

const CLOCK_MODES: Array[String] = ["Time of Day", "Day", "Night", "Timer"]

@export var description: String = (
	"Clock logic switch with Input (blue) and Output (red) terminals. "
	+ "Passes power based on Time of Day, Day, Night, or Timer mode, with "
	+ "fixed or randomized delay. Press E to cycle mode."
)
@export_enum("Time of Day", "Day", "Night", "Timer") var clock_mode: String = "Day"
@export_range(0.0, 24.0, 0.5) var start_hour: float = 6.0
@export_range(0.0, 24.0, 0.5) var end_hour: float = 18.0
@export var randomize_delay: bool = false
@export_range(0.0, 300.0, 0.1) var delay_seconds: float = 0.0
@export_range(0.0, 300.0, 0.1) var delay_min: float = 1.0
@export_range(0.0, 300.0, 0.1) var delay_max: float = 5.0

var _clock_comp: Node = null
var _label: Label3D = null
var _led_mat: StandardMaterial3D = null


func _ready() -> void:
	_clock_comp = get_node_or_null("LogicClock")
	_label = get_node_or_null("ModeLabel") as Label3D

	var led := get_node_or_null("OutputLed") as MeshInstance3D
	if led != null:
		_led_mat = StandardMaterial3D.new()
		led.material_override = _led_mat

	var interactable := get_node_or_null("Interactable")
	if interactable != null and interactable.has_signal("interacted"):
		if not interactable.is_connected("interacted", _on_interacted):
			interactable.connect("interacted", _on_interacted)

	if _clock_comp != null:
		if _clock_comp.has_signal("output_changed") and not _clock_comp.is_connected("output_changed", _on_state_changed):
			_clock_comp.connect("output_changed", _on_state_changed)
		if _clock_comp.has_signal("waiting_changed") and not _clock_comp.is_connected("waiting_changed", _on_state_changed):
			_clock_comp.connect("waiting_changed", _on_state_changed)

	_apply_clock_config()


func collect_save_state() -> Dictionary:
	return {
		"clock_mode": clock_mode,
		"start_hour": start_hour,
		"end_hour": end_hour,
		"randomize_delay": randomize_delay,
		"delay_seconds": delay_seconds,
		"delay_min": delay_min,
		"delay_max": delay_max,
	}


func restore_save_state(state: Dictionary) -> void:
	if state.has("clock_mode"):
		clock_mode = String(state["clock_mode"])
	if state.has("start_hour"):
		start_hour = float(state["start_hour"])
	if state.has("end_hour"):
		end_hour = float(state["end_hour"])
	if state.has("randomize_delay"):
		randomize_delay = bool(state["randomize_delay"])
	if state.has("delay_seconds"):
		delay_seconds = float(state["delay_seconds"])
	if state.has("delay_min"):
		delay_min = float(state["delay_min"])
	if state.has("delay_max"):
		delay_max = float(state["delay_max"])
	_apply_clock_config()


func _on_interacted(_actor: Node) -> void:
	var idx: int = CLOCK_MODES.find(clock_mode)
	idx = (idx + 1) % CLOCK_MODES.size()
	clock_mode = CLOCK_MODES[idx]
	_apply_clock_config()


func _apply_clock_config() -> void:
	var idx: int = maxi(CLOCK_MODES.find(clock_mode), 0)
	if _label != null:
		var mode_str := CLOCK_MODES[idx].to_upper()
		if idx == 0:
			mode_str = "%02d-%02d" % [int(start_hour), int(end_hour)]
		if randomize_delay:
			mode_str += "\n%.1f-%.1fs" % [minf(delay_min, delay_max), maxf(delay_min, delay_max)]
		elif delay_seconds > 0.0:
			mode_str += "\n%.1fs" % delay_seconds
		_label.text = mode_str

	if _clock_comp != null:
		_clock_comp.set("mode", idx)
		_clock_comp.set("start_hour", start_hour)
		_clock_comp.set("end_hour", end_hour)
		_clock_comp.set("randomize_delay", randomize_delay)
		_clock_comp.set("delay_seconds", delay_seconds)
		_clock_comp.set("delay_min", delay_min)
		_clock_comp.set("delay_max", delay_max)
		if _clock_comp.has_method("evaluate_now"):
			_clock_comp.call("evaluate_now")
	_refresh_led()


func _on_state_changed(_val: bool) -> void:
	_refresh_led()


func _refresh_led() -> void:
	if _led_mat == null:
		return
	var powered := (
		bool(_clock_comp.call("get_output"))
		if _clock_comp != null and _clock_comp.has_method("get_output")
		else false
	)
	var waiting := (
		bool(_clock_comp.call("is_waiting_for_delay"))
		if _clock_comp != null and _clock_comp.has_method("is_waiting_for_delay")
		else false
	)
	if powered:
		_led_mat.albedo_color = Color(0.25, 1.0, 0.35, 1.0)
		_led_mat.emission_enabled = true
		_led_mat.emission = Color(0.2, 1.0, 0.3, 1.0)
		_led_mat.emission_energy_multiplier = 1.4
	elif waiting:
		_led_mat.albedo_color = Color(1.0, 0.78, 0.18, 1.0)
		_led_mat.emission_enabled = true
		_led_mat.emission = Color(1.0, 0.7, 0.12, 1.0)
		_led_mat.emission_energy_multiplier = 1.2
	else:
		_led_mat.albedo_color = Color(0.45, 0.1, 0.1, 1.0)
		_led_mat.emission_enabled = true
		_led_mat.emission = Color(0.35, 0.05, 0.05, 1.0)
		_led_mat.emission_energy_multiplier = 0.25
