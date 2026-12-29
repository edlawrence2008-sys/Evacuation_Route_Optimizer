class_name AcousticBusPool
extends RefCounted

## Manages the runtime audio bus hierarchy for Acoustic Raytracer:
##   Master
##     ├── AcousticReverb       (shared dynamic AudioEffectReverb + early-reflection Delay)
##     │     ├── AcousticOcc_0  (clear / 20.5 kHz)
##     │     ├── AcousticOcc_1  (~12.0 kHz LPF)
##     │     ├── ...
##     │     └── AcousticOcc_7  (~550 Hz LPF)
##     └── AcousticAmbient      (outdoor/sky ambient bus, attenuated by enclosure)
##
## Using a fixed pool of tiered LPF buses lets hundreds of simultaneous 3D
## sources (e.g. crowd NPCs + alarms) each receive accurate per-source muffling
## without creating an AudioServer bus per node.

const REVERB_BUS_NAME: StringName = &"AcousticReverb"
const AMBIENT_BUS_NAME: StringName = &"AcousticAmbient"
const OCC_BUS_PREFIX: String = "AcousticOcc_"

## Exponentially spaced cutoff frequencies from fully clear to heavily muffled
## (down to 220 Hz for thick concrete/earth walls under the Acoustic Mass Law).
const TIER_CUTOFFS_HZ: PackedFloat32Array = [
	20500.0,
	12500.0,
	7600.0,
	4600.0,
	2800.0,
	1700.0,
	1050.0,
	640.0,
	380.0,
	220.0,
]

static var _initialized: bool = false
static var _reverb_bus_idx: int = -1
static var _ambient_bus_idx: int = -1
static var _reverb_effect: AudioEffectReverb = null
static var _delay_effect: AudioEffectDelay = null
static var _ambient_lpf: AudioEffectLowPassFilter = null
static var _occ_bus_names: Array[StringName] = []


static func ensure_buses() -> void:
	if _initialized and _reverb_bus_idx >= 0 and _reverb_bus_idx < AudioServer.bus_count:
		if AudioServer.get_bus_name(_reverb_bus_idx) == REVERB_BUS_NAME:
			return

	_occ_bus_names.clear()
	_reverb_bus_idx = _get_or_create_bus(REVERB_BUS_NAME, &"Master")
	_setup_reverb_effects(_reverb_bus_idx)

	_ambient_bus_idx = _get_or_create_bus(AMBIENT_BUS_NAME, &"Master")
	_setup_ambient_effects(_ambient_bus_idx)

	for i in range(TIER_CUTOFFS_HZ.size()):
		var bus_name: StringName = StringName("%s%d" % [OCC_BUS_PREFIX, i])
		var idx: int = _get_or_create_bus(bus_name, REVERB_BUS_NAME)
		_occ_bus_names.append(bus_name)

		if i == 0:
			# Tier 0 is completely clear (no LPF effect needed).
			continue

		var lpf: AudioEffectLowPassFilter = _find_effect(idx, AudioEffectLowPassFilter)
		if lpf == null:
			lpf = AudioEffectLowPassFilter.new()
			lpf.resonance = 0.5
			lpf.db = AudioEffectFilter.FILTER_12DB
			AudioServer.add_bus_effect(idx, lpf)
		lpf.cutoff_hz = TIER_CUTOFFS_HZ[i]

	_initialized = true


static func get_reverb_bus() -> StringName:
	ensure_buses()
	return REVERB_BUS_NAME


static func get_ambient_bus() -> StringName:
	ensure_buses()
	return AMBIENT_BUS_NAME


## Returns the tiered occlusion bus name whose LPF cutoff is closest (in
## log-frequency space) to `cutoff_hz`.
static func get_bus_for_cutoff(cutoff_hz: float) -> StringName:
	ensure_buses()
	var clamped: float = clampf(cutoff_hz, TIER_CUTOFFS_HZ[TIER_CUTOFFS_HZ.size() - 1], TIER_CUTOFFS_HZ[0])
	var target_log: float = log(clamped)
	var best_idx: int = 0
	var best_err: float = INF
	for i in range(TIER_CUTOFFS_HZ.size()):
		var err: float = absf(log(TIER_CUTOFFS_HZ[i]) - target_log)
		if err < best_err:
			best_err = err
			best_idx = i
	return _occ_bus_names[best_idx]


## Updates the shared dynamic reverb and subtle early-reflection delay driven by
## AcousticListener3D's ray-tracing pass.
static func update_reverb(
	room_size: float,
	damping: float,
	wet: float,
	spread: float,
	predelay_msec: float,
	echo_strength: float,
	echo_delay_ms: float
) -> void:
	ensure_buses()
	if _reverb_effect != null:
		_reverb_effect.room_size = clampf(room_size, 0.0, 1.0)
		_reverb_effect.damping = clampf(damping, 0.0, 1.0)
		_reverb_effect.wet = clampf(wet, 0.0, 0.85)
		_reverb_effect.dry = 1.0
		_reverb_effect.spread = clampf(spread, 0.0, 1.0)
		_reverb_effect.predelay_msec = clampf(predelay_msec, 20.0, 200.0)
		_reverb_effect.predelay_feedback = clampf(wet * 0.4, 0.0, 0.35)

	if _delay_effect != null:
		var delay_clamped: float = clampf(echo_delay_ms, 25.0, 350.0)
		_delay_effect.tap1_active = echo_strength > 0.02
		_delay_effect.tap1_delay_ms = delay_clamped
		_delay_effect.tap1_level_db = linear_to_db(clampf(echo_strength * 0.32, 0.0001, 0.4))
		_delay_effect.tap2_active = echo_strength > 0.05
		_delay_effect.tap2_delay_ms = clampf(delay_clamped * 1.47, 40.0, 500.0)
		_delay_effect.tap2_level_db = linear_to_db(clampf(echo_strength * 0.16, 0.0001, 0.25))
		_delay_effect.feedback_active = false
		_delay_effect.dry = 1.0


## Adjusts the outdoor/ambient bus based on sky openness (0 = fully enclosed, 1 = open sky).
static func update_ambient(openness: float) -> void:
	ensure_buses()
	if _ambient_bus_idx < 0:
		return
	var clamped: float = clampf(openness, 0.0, 1.0)
	var vol_db: float = lerpf(-18.0, 0.0, clamped)
	AudioServer.set_bus_volume_db(_ambient_bus_idx, vol_db)
	if _ambient_lpf != null:
		_ambient_lpf.cutoff_hz = lerpf(600.0, 20000.0, clamped * clamped)


## Enables or bypasses reverb/delay effects when Acoustic Raytracing is toggled off.
static func set_acoustics_enabled(enabled: bool) -> void:
	ensure_buses()
	if _reverb_bus_idx >= 0:
		var count: int = AudioServer.get_bus_effect_count(_reverb_bus_idx)
		for i in range(count):
			AudioServer.set_bus_effect_enabled(_reverb_bus_idx, i, enabled)
	if not enabled and _ambient_bus_idx >= 0:
		AudioServer.set_bus_volume_db(_ambient_bus_idx, 0.0)
		if _ambient_lpf != null:
			_ambient_lpf.cutoff_hz = 20000.0


static func _get_or_create_bus(bus_name: StringName, send_to: StringName) -> int:
	var idx: int = AudioServer.get_bus_index(bus_name)
	if idx == -1:
		idx = AudioServer.bus_count
		AudioServer.add_bus(idx)
		AudioServer.set_bus_name(idx, bus_name)
	AudioServer.set_bus_send(idx, send_to)
	return idx


static func _setup_reverb_effects(bus_idx: int) -> void:
	_reverb_effect = _find_effect(bus_idx, AudioEffectReverb)
	if _reverb_effect == null:
		_reverb_effect = AudioEffectReverb.new()
		_reverb_effect.room_size = 0.2
		_reverb_effect.damping = 0.5
		_reverb_effect.wet = 0.0
		_reverb_effect.dry = 1.0
		_reverb_effect.spread = 0.8
		AudioServer.add_bus_effect(bus_idx, _reverb_effect)

	_delay_effect = _find_effect(bus_idx, AudioEffectDelay)
	if _delay_effect == null:
		_delay_effect = AudioEffectDelay.new()
		_delay_effect.tap1_active = false
		_delay_effect.tap2_active = false
		_delay_effect.feedback_active = false
		_delay_effect.dry = 1.0
		AudioServer.add_bus_effect(bus_idx, _delay_effect)


static func _setup_ambient_effects(bus_idx: int) -> void:
	_ambient_lpf = _find_effect(bus_idx, AudioEffectLowPassFilter)
	if _ambient_lpf == null:
		_ambient_lpf = AudioEffectLowPassFilter.new()
		_ambient_lpf.cutoff_hz = 20000.0
		_ambient_lpf.resonance = 0.5
		AudioServer.add_bus_effect(bus_idx, _ambient_lpf)


static func _find_effect(bus_idx: int, effect_type: Variant) -> AudioEffect:
	var count: int = AudioServer.get_bus_effect_count(bus_idx)
	for i in range(count):
		var fx: AudioEffect = AudioServer.get_bus_effect(bus_idx, i)
		if is_instance_of(fx, effect_type):
			return fx
	return null
