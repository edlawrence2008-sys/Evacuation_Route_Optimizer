class_name LogicClockComponent
extends LogicComponent

## Time-gated logic pass-through component (1 input, 1 output).
##
## Passes input power to output when the selected mode's condition is met:
##   - TIME_OF_DAY: current 24h world hour is within [start_hour, end_hour] (supports wrap)
##   - DAY:         world is in daytime (06:00 .. 18:00)
##   - NIGHT:       world is in nighttime (18:00 .. 06:00)
##   - TIMER:       always eligible when input is powered (pure set/random delay)
##
## Every mode supports either a fixed delay (`delay_seconds`) or a randomized
## delay range (`delay_min..delay_max`) when `randomize_delay` is enabled.

enum Mode { TIME_OF_DAY = 0, DAY = 1, NIGHT = 2, TIMER = 3 }

signal waiting_changed(is_waiting: bool)

@export var mode: Mode = Mode.DAY
@export_range(0.0, 24.0, 0.25) var start_hour: float = 6.0
@export_range(0.0, 24.0, 0.25) var end_hour: float = 18.0
@export var randomize_delay: bool = false
@export_range(0.0, 300.0, 0.1) var delay_seconds: float = 0.0
@export_range(0.0, 300.0, 0.1) var delay_min: float = 1.0
@export_range(0.0, 300.0, 0.1) var delay_max: float = 5.0

## Optional override for headless tests (-1.0 uses live CycleController / PerformanceSettings).
var test_hour_override: float = -1.0

var _input_powered: bool = false
var _last_raw_pass: bool = false
var _waiting_for_delay: bool = false
var _delay_remaining: float = 0.0
var _rng := RandomNumberGenerator.new()


func _ready() -> void:
	super._ready()
	_rng.randomize()
	LogicNetwork.register_timer(self)
	evaluate_now()


func _exit_tree() -> void:
	LogicNetwork.unregister_timer(self)


func receive_input(input_index: int, value: bool) -> void:
	if input_index != 0:
		return
	if _input_powered == value:
		return
	_input_powered = value
	evaluate_now()


func is_waiting_for_delay() -> bool:
	return _waiting_for_delay


func get_delay_remaining() -> float:
	return _delay_remaining


func tick(delta: float) -> void:
	var raw_pass := _input_powered and _mode_condition_met()
	if raw_pass != _last_raw_pass:
		_apply_raw_pass(raw_pass)
		return

	if _waiting_for_delay and raw_pass:
		_delay_remaining -= delta
		if _delay_remaining <= 0.0:
			_delay_remaining = 0.0
			_set_waiting(false)
			set_output(true)


func evaluate_now() -> void:
	var raw_pass := _input_powered and _mode_condition_met()
	_apply_raw_pass(raw_pass)


func _apply_raw_pass(raw_pass: bool) -> void:
	_last_raw_pass = raw_pass
	if not raw_pass:
		_delay_remaining = 0.0
		_set_waiting(false)
		set_output(false)
		return

	var target_delay := _compute_delay()
	if target_delay <= 0.0:
		_delay_remaining = 0.0
		_set_waiting(false)
		set_output(true)
	else:
		_delay_remaining = target_delay
		_set_waiting(true)
		set_output(false)


func _compute_delay() -> float:
	if randomize_delay:
		var lo := maxf(minf(delay_min, delay_max), 0.0)
		var hi := maxf(maxf(delay_min, delay_max), lo)
		return _rng.randf_range(lo, hi)
	return maxf(delay_seconds, 0.0)


func _set_waiting(val: bool) -> void:
	if _waiting_for_delay == val:
		return
	_waiting_for_delay = val
	waiting_changed.emit(val)


func _mode_condition_met() -> bool:
	match mode:
		Mode.TIMER:
			return true
		Mode.DAY:
			var h := get_current_world_hour()
			return h >= 6.0 and h < 18.0
		Mode.NIGHT:
			var h := get_current_world_hour()
			return h < 6.0 or h >= 18.0
		Mode.TIME_OF_DAY:
			var h := get_current_world_hour()
			var s := fposmod(start_hour, 24.0)
			var e := fposmod(end_hour, 24.0)
			if is_equal_approx(s, e):
				return true
			if s < e:
				return h >= s and h < e
			# Wrap-around past midnight (e.g. 22:00 .. 04:00)
			return h >= s or h < e
	return false


## Returns current 24-hour world time [0.0, 24.0).
## CycleController convention: progress 0.0 = 06:00 Dawn, 0.25 = 12:00 Noon,
## 0.5 = 18:00 Dusk, 0.75 = 00:00 Midnight.
func get_current_world_hour() -> float:
	if test_hour_override >= 0.0:
		return fposmod(test_hour_override, 24.0)

	var tree := get_tree()
	if tree != null:
		for cc in tree.get_nodes_in_group("CycleControllers"):
			if cc.has_method("get_cycle_progress"):
				var prog := float(cc.call("get_cycle_progress"))
				return fposmod(6.0 + prog * 24.0, 24.0)

	if Engine.has_singleton("PerformanceSettings") or has_node("/root/PerformanceSettings"):
		var ps := get_node_or_null("/root/PerformanceSettings")
		if ps != null:
			var tod: float = float(ps.get("sky_time_of_day"))
			if tod >= 0.0:
				return fposmod(6.0 + tod * 24.0, 24.0)
			var tmode: int = int(ps.get("sky_time_mode"))
			match tmode:
				1: return 6.0   # Dawn
				2: return 12.0  # Day
				3: return 18.0  # Dusk
				4: return 0.0   # Night

	return 12.0
