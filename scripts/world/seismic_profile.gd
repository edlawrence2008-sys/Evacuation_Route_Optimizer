class_name SeismicProfile
extends Resource

## Parameter container for a semi-realistic seismic event, including built-in
## Modified Mercalli Intensity (MMI) presets and configurable structural block
## filtering so users can control what terrain/materials are affected.

const PRESETS: Dictionary = {
	"MMI_V_MODERATE": {
		"preset_name": "MMI_V_MODERATE",
		"pga_g": 0.08,
		"p_wave_duration_s": 2.0,
		"strong_motion_duration_s": 8.0,
		"coda_duration_s": 4.0,
		"dominant_freq_hz": 2.8,
		"height_amplification_k": 0.08,
		"aftershock_count": 0,
		"aftershock_delay_s": 18.0,
		"aftershock_pga_scale": 0.4,
	},
	"MMI_VI_STRONG": {
		"preset_name": "MMI_VI_STRONG",
		"pga_g": 0.18,
		"p_wave_duration_s": 2.5,
		"strong_motion_duration_s": 10.0,
		"coda_duration_s": 5.0,
		"dominant_freq_hz": 2.4,
		"height_amplification_k": 0.10,
		"aftershock_count": 0,
		"aftershock_delay_s": 20.0,
		"aftershock_pga_scale": 0.42,
	},
	"MMI_VII_VERY_STRONG": {
		"preset_name": "MMI_VII_VERY_STRONG",
		"pga_g": 0.34,
		"p_wave_duration_s": 2.5,
		"strong_motion_duration_s": 12.0,
		"coda_duration_s": 6.0,
		"dominant_freq_hz": 2.2,
		"height_amplification_k": 0.12,
		"aftershock_count": 1,
		"aftershock_delay_s": 22.0,
		"aftershock_pga_scale": 0.45,
	},
	"MMI_VIII_SEVERE": {
		"preset_name": "MMI_VIII_SEVERE",
		"pga_g": 0.60,
		"p_wave_duration_s": 3.0,
		"strong_motion_duration_s": 15.0,
		"coda_duration_s": 7.5,
		"dominant_freq_hz": 1.8,
		"height_amplification_k": 0.14,
		"aftershock_count": 1,
		"aftershock_delay_s": 24.0,
		"aftershock_pga_scale": 0.45,
	},
	"MMI_IX_VIOLENT": {
		"preset_name": "MMI_IX_VIOLENT",
		"pga_g": 0.95,
		"p_wave_duration_s": 3.0,
		"strong_motion_duration_s": 18.0,
		"coda_duration_s": 9.0,
		"dominant_freq_hz": 1.5,
		"height_amplification_k": 0.16,
		"aftershock_count": 2,
		"aftershock_delay_s": 25.0,
		"aftershock_pga_scale": 0.50,
	},
}

@export var preset_name: String = "MMI_VII_VERY_STRONG"
@export var epicenter: Vector3 = Vector3.ZERO
@export var pga_g: float = 0.34
@export var p_wave_duration_s: float = 2.5
@export var strong_motion_duration_s: float = 12.0
@export var coda_duration_s: float = 6.0
@export var dominant_freq_hz: float = 2.2
@export var height_amplification_k: float = 0.12
## 0.0 evaluates all candidate structural cells in the active world.
@export var damage_radius: float = 0.0
@export var use_distance_attenuation: bool = false
@export var attenuation_ref_m: float = 40.0

@export_group("Damage & Secondary Hazards")
@export var enable_structural_damage: bool = true
@export var enable_secondary_hazards: bool = true
@export var enable_sublevel_damage: bool = true
@export var damage_multiplier: float = 1.0
@export var max_failures_per_tick: int = 24
@export var max_candidate_cells: int = 16384
@export var sublevel_shake_multiplier: float = 2.5
@export var sublevel_damage_rate: float = 1.0
@export_range(0.0, 1.0, 0.05) var secondary_hazard_chance: float = 0.55
@export var bypass_yield_threshold: bool = false
@export var crack_dust_enabled: bool = true

@export_group("Block Filters")
## Skip anchored bedrock blocks so worlds do not lose their base anchor.
@export var filter_bedrock: bool = true
## Skip natural terrain materials (dirt, grass, water) so hills do not crumble.
@export var filter_natural_ground: bool = true
## When enabled, skip blocks whose stability_reach is below `min_stability_reach`.
@export var filter_low_reach: bool = false
@export var min_stability_reach: int = 2

@export_group("Aftershocks")
@export var aftershock_count: int = 0
@export var aftershock_delay_s: float = 20.0
@export var aftershock_pga_scale: float = 0.45


static func from_preset(name_str: String) -> Resource:
	var profile: Resource = (load("res://scripts/world/seismic_profile.gd") as GDScript).new()
	var key := name_str.to_upper()
	if PRESETS.has(key):
		var d: Dictionary = PRESETS[key]
		profile.call("apply_dict", d)
	else:
		profile.set("preset_name", name_str)
	return profile


static func from_dict(data: Dictionary) -> Resource:
	var preset_key := String(data.get("preset", data.get("preset_name", "MMI_VII_VERY_STRONG")))
	var profile: Resource = from_preset(preset_key)
	profile.call("apply_dict", data)
	return profile


func apply_dict(data: Dictionary) -> void:
	if data.has("preset_name"):
		preset_name = String(data["preset_name"])
	elif data.has("preset"):
		preset_name = String(data["preset"])
	if data.has("epicenter"):
		var ep: Variant = data["epicenter"]
		if ep is Vector3:
			epicenter = ep
		elif ep is Array and (ep as Array).size() >= 3:
			var arr := ep as Array
			epicenter = Vector3(float(arr[0]), float(arr[1]), float(arr[2]))
	if data.has("pga_g"):
		pga_g = maxf(0.01, float(data["pga_g"]))
	if data.has("p_wave_duration_s"):
		p_wave_duration_s = maxf(0.0, float(data["p_wave_duration_s"]))
	if data.has("strong_motion_duration_s"):
		strong_motion_duration_s = maxf(0.5, float(data["strong_motion_duration_s"]))
	elif data.has("duration_s"):
		strong_motion_duration_s = maxf(0.5, float(data["duration_s"]))
	if data.has("coda_duration_s"):
		coda_duration_s = maxf(0.0, float(data["coda_duration_s"]))
	if data.has("dominant_freq_hz"):
		dominant_freq_hz = clampf(float(data["dominant_freq_hz"]), 0.3, 12.0)
	if data.has("height_amplification_k"):
		height_amplification_k = maxf(0.0, float(data["height_amplification_k"]))
	if data.has("damage_radius"):
		damage_radius = maxf(0.0, float(data["damage_radius"]))
	if data.has("use_distance_attenuation"):
		use_distance_attenuation = bool(data["use_distance_attenuation"])
	if data.has("attenuation_ref_m"):
		attenuation_ref_m = maxf(1.0, float(data["attenuation_ref_m"]))
	if data.has("enable_structural_damage"):
		enable_structural_damage = bool(data["enable_structural_damage"])
	if data.has("enable_secondary_hazards"):
		enable_secondary_hazards = bool(data["enable_secondary_hazards"])
	if data.has("damage_multiplier"):
		damage_multiplier = maxf(0.0, float(data["damage_multiplier"]))
	if data.has("enable_sublevel_damage"):
		enable_sublevel_damage = bool(data["enable_sublevel_damage"])
	if data.has("max_failures_per_tick"):
		max_failures_per_tick = maxi(1, int(data["max_failures_per_tick"]))
	if data.has("max_candidate_cells"):
		max_candidate_cells = maxi(256, int(data["max_candidate_cells"]))
	if data.has("sublevel_shake_multiplier"):
		sublevel_shake_multiplier = maxf(0.0, float(data["sublevel_shake_multiplier"]))
	if data.has("sublevel_damage_rate"):
		sublevel_damage_rate = maxf(0.0, float(data["sublevel_damage_rate"]))
	if data.has("secondary_hazard_chance"):
		secondary_hazard_chance = clampf(float(data["secondary_hazard_chance"]), 0.0, 1.0)
	if data.has("bypass_yield_threshold"):
		bypass_yield_threshold = bool(data["bypass_yield_threshold"])
	if data.has("crack_dust_enabled"):
		crack_dust_enabled = bool(data["crack_dust_enabled"])
	if data.has("filter_bedrock"):
		filter_bedrock = bool(data["filter_bedrock"])
	if data.has("filter_natural_ground"):
		filter_natural_ground = bool(data["filter_natural_ground"])
	if data.has("filter_low_reach"):
		filter_low_reach = bool(data["filter_low_reach"])
	if data.has("min_stability_reach"):
		min_stability_reach = maxi(1, int(data["min_stability_reach"]))
	if data.has("aftershock_count"):
		aftershock_count = maxi(0, int(data["aftershock_count"]))
	if data.has("aftershock_delay_s"):
		aftershock_delay_s = maxf(1.0, float(data["aftershock_delay_s"]))
	if data.has("aftershock_pga_scale"):
		aftershock_pga_scale = clampf(float(data["aftershock_pga_scale"]), 0.1, 1.0)


func total_wave_duration() -> float:
	return p_wave_duration_s + strong_motion_duration_s + coda_duration_s


func to_dict() -> Dictionary:
	return {
		"preset_name": preset_name,
		"epicenter": [epicenter.x, epicenter.y, epicenter.z],
		"pga_g": pga_g,
		"p_wave_duration_s": p_wave_duration_s,
		"strong_motion_duration_s": strong_motion_duration_s,
		"coda_duration_s": coda_duration_s,
		"dominant_freq_hz": dominant_freq_hz,
		"height_amplification_k": height_amplification_k,
		"damage_radius": damage_radius,
		"use_distance_attenuation": use_distance_attenuation,
		"attenuation_ref_m": attenuation_ref_m,
		"enable_structural_damage": enable_structural_damage,
		"enable_secondary_hazards": enable_secondary_hazards,
		"enable_sublevel_damage": enable_sublevel_damage,
		"damage_multiplier": damage_multiplier,
		"max_failures_per_tick": max_failures_per_tick,
		"max_candidate_cells": max_candidate_cells,
		"sublevel_shake_multiplier": sublevel_shake_multiplier,
		"sublevel_damage_rate": sublevel_damage_rate,
		"secondary_hazard_chance": secondary_hazard_chance,
		"bypass_yield_threshold": bypass_yield_threshold,
		"crack_dust_enabled": crack_dust_enabled,
		"filter_bedrock": filter_bedrock,
		"filter_natural_ground": filter_natural_ground,
		"filter_low_reach": filter_low_reach,
		"min_stability_reach": min_stability_reach,
		"aftershock_count": aftershock_count,
		"aftershock_delay_s": aftershock_delay_s,
		"aftershock_pga_scale": aftershock_pga_scale,
	}
