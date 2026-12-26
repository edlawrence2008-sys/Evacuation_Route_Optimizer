extends VBoxContainer

## Dedicated Scenarios panel for authoring when, where, and how hazards occur
## (Earthquakes, Fire, Gas, Smoke, Water, Explosions, Exit Jams) using the
## shared HazardEventScheduler used by ExperimentRunner.

const SCHEDULER_SCRIPT := preload("res://scripts/world/hazard_event_scheduler.gd")
const SEISMIC_PROFILE_SCRIPT := preload("res://scripts/world/seismic_profile.gd")

const TYPE_IDS := [
	"earthquake",
	"fire",
	"gas",
	"smoke",
	"water",
	"explosion",
	"exit_jam",
]
const TYPE_LABELS := [
	"Earthquake",
	"Fire",
	"Gas Leak",
	"Smoke Plume",
	"Flood (Water)",
	"Explosion",
	"Exit Jam",
]
const PRESET_KEYS := [
	"MMI_V_MODERATE",
	"MMI_VI_STRONG",
	"MMI_VII_VERY_STRONG",
	"MMI_VIII_SEVERE",
	"MMI_IX_VIOLENT",
]

var _built: bool = false
var _editing_id: String = ""
var _pins_visible: bool = false
var _pins_root: Node3D = null
var _status_accum: float = 0.0

var _status_label: Label = null
var _arm_check: CheckButton = null
var _pins_check: CheckButton = null
var _preset_name_edit: LineEdit = null
var _preset_dropdown: OptionButton = null

var _type_option: OptionButton = null
var _time_spin: SpinBox = null
var _x_spin: SpinBox = null
var _y_spin: SpinBox = null
var _z_spin: SpinBox = null
var _add_btn: Button = null

# Dynamic type-specific containers
var _eq_box: VBoxContainer = null
var _eq_preset_opt: OptionButton = null
var _eq_pga_spin: SpinBox = null
var _eq_dur_spin: SpinBox = null
var _eq_radius_spin: SpinBox = null
var _eq_dmg_check: CheckButton = null
var _eq_sublevel_dmg_check: CheckButton = null
var _eq_bypass_yield_check: CheckButton = null
var _eq_sec_check: CheckButton = null
var _eq_atten_check: CheckButton = null
var _eq_dmg_mult_spin: SpinBox = null
var _eq_max_fail_spin: SpinBox = null
var _eq_height_amp_spin: SpinBox = null
var _eq_sublevel_shake_spin: SpinBox = null
var _eq_sec_chance_spin: SpinBox = null
var _eq_filter_bedrock: CheckButton = null
var _eq_filter_natural: CheckButton = null
var _eq_filter_low_reach: CheckButton = null
var _eq_min_reach_spin: SpinBox = null
var _eq_aftershock_spin: SpinBox = null

var _field_box: VBoxContainer = null
var _field_amount_spin: SpinBox = null
var _field_radius_spin: SpinBox = null
var _field_buoyancy_spin: SpinBox = null

var _explosion_box: VBoxContainer = null
var _exp_radius_spin: SpinBox = null
var _exp_terrain_spin: SpinBox = null
var _exp_dmg_spin: SpinBox = null

var _exit_box: VBoxContainer = null
var _exit_opt: OptionButton = null
var _exit_dur_spin: SpinBox = null

var _timeline_box: VBoxContainer = null


func _ready() -> void:
	_build_ui()
	_sync_from_state()


func _exit_tree() -> void:
	_clear_pins()


func _process(delta: float) -> void:
	if not visible:
		return
	_status_accum += delta
	if _status_accum >= 0.25:
		_status_accum = 0.0
		_update_status()


func _sync_from_state() -> void:
	if not _built:
		_build_ui()
	var sched := _get_scheduler(false)
	if sched != null and _arm_check != null:
		_arm_check.set_pressed_no_signal(bool(sched.get("arm_on_start")))
	_refresh_exit_dropdown()
	_refresh_preset_dropdown()
	_refresh_timeline()
	_update_type_visibility()
	_update_status()
	if _pins_visible:
		_rebuild_pins()


func _build_ui() -> void:
	if _built:
		return
	_built = true

	var scroll := ScrollContainer.new()
	scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	add_child(scroll)

	var body := VBoxContainer.new()
	body.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	body.add_theme_constant_override("separation", 5)
	scroll.add_child(body)

	# Header / status
	var header := Label.new()
	header.text = "Hazard Scenarios & Earthquakes"
	header.add_theme_font_size_override("font_size", 16)
	body.add_child(header)

	_status_label = Label.new()
	_status_label.text = "Idle | 0 events"
	_status_label.add_theme_font_size_override("font_size", 12)
	body.add_child(_status_label)

	# Top action bar
	var act_row := HBoxContainer.new()
	body.add_child(act_row)
	var run_btn := Button.new()
	run_btn.text = "Run Timeline"
	run_btn.pressed.connect(_on_run_timeline_pressed)
	act_row.add_child(run_btn)
	var clear_haz_btn := Button.new()
	clear_haz_btn.text = "Stop & Clear"
	clear_haz_btn.pressed.connect(_on_clear_active_pressed)
	act_row.add_child(clear_haz_btn)
	var clear_list_btn := Button.new()
	clear_list_btn.text = "Clear List"
	clear_list_btn.pressed.connect(_on_clear_list_pressed)
	act_row.add_child(clear_list_btn)

	var opt_row := HBoxContainer.new()
	body.add_child(opt_row)
	_arm_check = CheckButton.new()
	_arm_check.text = "Arm on Start"
	_arm_check.button_pressed = true
	_arm_check.toggled.connect(_on_arm_toggled)
	opt_row.add_child(_arm_check)
	_pins_check = CheckButton.new()
	_pins_check.text = "Show Pins"
	_pins_check.toggled.connect(_on_pins_toggled)
	opt_row.add_child(_pins_check)

	# Save / Load presets
	var preset_row := HBoxContainer.new()
	body.add_child(preset_row)
	_preset_name_edit = LineEdit.new()
	_preset_name_edit.placeholder_text = "scenario name"
	_preset_name_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	preset_row.add_child(_preset_name_edit)
	var save_btn := Button.new()
	save_btn.text = "Save"
	save_btn.pressed.connect(_on_save_scenario_pressed)
	preset_row.add_child(save_btn)
	_preset_dropdown = OptionButton.new()
	_preset_dropdown.custom_minimum_size = Vector2(96, 0)
	preset_row.add_child(_preset_dropdown)
	var load_btn := Button.new()
	load_btn.text = "Load"
	load_btn.pressed.connect(_on_load_scenario_pressed)
	preset_row.add_child(load_btn)

	body.add_child(HSeparator.new())

	# Event form
	var form_grid := GridContainer.new()
	form_grid.columns = 2
	body.add_child(form_grid)

	form_grid.add_child(_make_label("Hazard Type"))
	_type_option = OptionButton.new()
	for lbl: String in TYPE_LABELS:
		_type_option.add_item(lbl)
	_type_option.item_selected.connect(func(_idx: int): _update_type_visibility())
	form_grid.add_child(_type_option)

	form_grid.add_child(_make_label("Trigger Time (s)"))
	_time_spin = _make_spin(0.0, 600.0, 0.5, 2.0)
	form_grid.add_child(_time_spin)

	# Coordinates + pickers
	var pos_row := HBoxContainer.new()
	body.add_child(pos_row)
	pos_row.add_child(_make_label("X"))
	_x_spin = _make_spin(-512.0, 512.0, 0.5, 0.0)
	_x_spin.custom_minimum_size = Vector2(64, 0)
	pos_row.add_child(_x_spin)
	pos_row.add_child(_make_label("Y"))
	_y_spin = _make_spin(-64.0, 256.0, 0.5, 1.0)
	_y_spin.custom_minimum_size = Vector2(64, 0)
	pos_row.add_child(_y_spin)
	pos_row.add_child(_make_label("Z"))
	_z_spin = _make_spin(-512.0, 512.0, 0.5, 0.0)
	_z_spin.custom_minimum_size = Vector2(64, 0)
	pos_row.add_child(_z_spin)

	var pick_row := HBoxContainer.new()
	body.add_child(pick_row)
	var aim_btn := Button.new()
	aim_btn.text = "Aim Target"
	aim_btn.pressed.connect(_on_pick_aim_pressed)
	pick_row.add_child(aim_btn)
	var plr_btn := Button.new()
	plr_btn.text = "Player Pos"
	plr_btn.pressed.connect(_on_pick_player_pressed)
	pick_row.add_child(plr_btn)

	# Earthquake parameters (including configurable block filters)
	_eq_box = VBoxContainer.new()
	body.add_child(_eq_box)
	var eq_grid := GridContainer.new()
	eq_grid.columns = 2
	_eq_box.add_child(eq_grid)

	eq_grid.add_child(_make_label("Preset"))
	_eq_preset_opt = OptionButton.new()
	for k: String in PRESET_KEYS:
		_eq_preset_opt.add_item(k)
	_eq_preset_opt.selected = 2 # MMI_VII_VERY_STRONG
	_eq_preset_opt.item_selected.connect(_on_eq_preset_selected)
	eq_grid.add_child(_eq_preset_opt)

	eq_grid.add_child(_make_label("PGA (g)"))
	_eq_pga_spin = _make_spin(0.02, 2.0, 0.02, 0.34)
	eq_grid.add_child(_eq_pga_spin)

	eq_grid.add_child(_make_label("Strong Motion (s)"))
	_eq_dur_spin = _make_spin(1.0, 120.0, 0.5, 12.0)
	eq_grid.add_child(_eq_dur_spin)

	eq_grid.add_child(_make_label("Damage Radius (0=all)"))
	_eq_radius_spin = _make_spin(0.0, 200.0, 1.0, 24.0)
	eq_grid.add_child(_eq_radius_spin)

	eq_grid.add_child(_make_label("Aftershocks"))
	_eq_aftershock_spin = _make_spin(0.0, 5.0, 1.0, 1.0)
	eq_grid.add_child(_eq_aftershock_spin)

	eq_grid.add_child(_make_label("Damage Multiplier"))
	_eq_dmg_mult_spin = _make_spin(0.1, 20.0, 0.25, 1.5)
	eq_grid.add_child(_eq_dmg_mult_spin)

	eq_grid.add_child(_make_label("Max Failures / Tick"))
	_eq_max_fail_spin = _make_spin(1.0, 32.0, 1.0, 6.0)
	eq_grid.add_child(_eq_max_fail_spin)

	eq_grid.add_child(_make_label("Height Amplification"))
	_eq_height_amp_spin = _make_spin(0.0, 1.0, 0.02, 0.12)
	eq_grid.add_child(_eq_height_amp_spin)

	eq_grid.add_child(_make_label("SubLevel Shake Force"))
	_eq_sublevel_shake_spin = _make_spin(0.0, 15.0, 0.25, 2.5)
	eq_grid.add_child(_eq_sublevel_shake_spin)

	eq_grid.add_child(_make_label("Secondary Hazard Chance"))
	_eq_sec_chance_spin = _make_spin(0.0, 1.0, 0.05, 0.55)
	eq_grid.add_child(_eq_sec_chance_spin)

	_eq_dmg_check = CheckButton.new()
	_eq_dmg_check.text = "Structural Damage"
	_eq_dmg_check.button_pressed = true
	_eq_box.add_child(_eq_dmg_check)

	_eq_sublevel_dmg_check = CheckButton.new()
	_eq_sublevel_dmg_check.text = "SubLevel Fracture Damage"
	_eq_sublevel_dmg_check.button_pressed = true
	_eq_box.add_child(_eq_sublevel_dmg_check)

	_eq_bypass_yield_check = CheckButton.new()
	_eq_bypass_yield_check.text = "Bypass Yield Threshold (Force Damage)"
	_eq_bypass_yield_check.button_pressed = false
	_eq_box.add_child(_eq_bypass_yield_check)

	_eq_sec_check = CheckButton.new()
	_eq_sec_check.text = "Secondary Fire / Gas Ruptures"
	_eq_sec_check.button_pressed = true
	_eq_box.add_child(_eq_sec_check)

	_eq_atten_check = CheckButton.new()
	_eq_atten_check.text = "Distance Attenuation"
	_eq_atten_check.button_pressed = false
	_eq_box.add_child(_eq_atten_check)

	var filt_lbl := _make_label("Earthquake Block Filters:")
	_eq_box.add_child(filt_lbl)
	_eq_filter_bedrock = CheckButton.new()
	_eq_filter_bedrock.text = "Filter Out Bedrock (anchored)"
	_eq_filter_bedrock.button_pressed = true
	_eq_box.add_child(_eq_filter_bedrock)

	_eq_filter_natural = CheckButton.new()
	_eq_filter_natural.text = "Filter Out Natural Ground (dirt/grass/water)"
	_eq_filter_natural.button_pressed = true
	_eq_box.add_child(_eq_filter_natural)

	var reach_row := HBoxContainer.new()
	_eq_box.add_child(reach_row)
	_eq_filter_low_reach = CheckButton.new()
	_eq_filter_low_reach.text = "Filter Low Reach <"
	_eq_filter_low_reach.button_pressed = false
	reach_row.add_child(_eq_filter_low_reach)
	_eq_min_reach_spin = _make_spin(1.0, 8.0, 1.0, 2.0)
	_eq_min_reach_spin.custom_minimum_size = Vector2(56, 0)
	reach_row.add_child(_eq_min_reach_spin)

	# Gas / Smoke / Fire / Water parameters
	_field_box = VBoxContainer.new()
	body.add_child(_field_box)
	var field_grid := GridContainer.new()
	field_grid.columns = 2
	_field_box.add_child(field_grid)
	field_grid.add_child(_make_label("Amount / Depth"))
	_field_amount_spin = _make_spin(0.1, 10.0, 0.1, 1.5)
	field_grid.add_child(_field_amount_spin)
	field_grid.add_child(_make_label("Radius (m)"))
	_field_radius_spin = _make_spin(0.5, 20.0, 0.5, 2.5)
	field_grid.add_child(_field_radius_spin)
	field_grid.add_child(_make_label("Buoyancy (-1..+1)"))
	_field_buoyancy_spin = _make_spin(-1.0, 1.0, 0.05, -0.55)
	field_grid.add_child(_field_buoyancy_spin)

	# Explosion parameters
	_explosion_box = VBoxContainer.new()
	body.add_child(_explosion_box)
	var exp_grid := GridContainer.new()
	exp_grid.columns = 2
	_explosion_box.add_child(exp_grid)
	exp_grid.add_child(_make_label("Blast Radius (m)"))
	_exp_radius_spin = _make_spin(1.0, 24.0, 0.5, 4.5)
	exp_grid.add_child(_exp_radius_spin)
	exp_grid.add_child(_make_label("Terrain Carve (m)"))
	_exp_terrain_spin = _make_spin(0.0, 12.0, 0.25, 2.0)
	exp_grid.add_child(_exp_terrain_spin)
	exp_grid.add_child(_make_label("Damage"))
	_exp_dmg_spin = _make_spin(0.0, 500.0, 5.0, 120.0)
	exp_grid.add_child(_exp_dmg_spin)

	# Exit jam parameters
	_exit_box = VBoxContainer.new()
	body.add_child(_exit_box)
	var ex_grid := GridContainer.new()
	ex_grid.columns = 2
	_exit_box.add_child(ex_grid)
	ex_grid.add_child(_make_label("Target Exit"))
	_exit_opt = OptionButton.new()
	ex_grid.add_child(_exit_opt)
	ex_grid.add_child(_make_label("Jam Duration (0=perm)"))
	_exit_dur_spin = _make_spin(0.0, 300.0, 1.0, 0.0)
	ex_grid.add_child(_exit_dur_spin)

	# Submit buttons
	var btn_row := HBoxContainer.new()
	body.add_child(btn_row)
	_add_btn = Button.new()
	_add_btn.text = "Add to Timeline"
	_add_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_add_btn.pressed.connect(_on_add_event_pressed)
	btn_row.add_child(_add_btn)
	var trig_btn := Button.new()
	trig_btn.text = "Trigger Now"
	trig_btn.pressed.connect(_on_trigger_now_pressed)
	btn_row.add_child(trig_btn)

	body.add_child(HSeparator.new())
	body.add_child(_make_label("Scheduled Timeline:"))

	_timeline_box = VBoxContainer.new()
	_timeline_box.add_theme_constant_override("separation", 3)
	body.add_child(_timeline_box)


func _make_label(text: String) -> Label:
	var lbl := Label.new()
	lbl.text = text
	lbl.add_theme_font_size_override("font_size", 12)
	return lbl


func _make_spin(min_v: float, max_v: float, step_v: float, val: float) -> SpinBox:
	var s := SpinBox.new()
	s.min_value = min_v
	s.max_value = max_v
	s.step = step_v
	s.value = val
	s.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	return s


func _update_type_visibility() -> void:
	if _type_option == null:
		return
	var t: String = String(TYPE_IDS[clampi(_type_option.selected, 0, TYPE_IDS.size() - 1)])
	if _eq_box != null:
		_eq_box.visible = (t == "earthquake")
	if _field_box != null:
		_field_box.visible = (t in ["fire", "gas", "smoke", "water"])
	if _explosion_box != null:
		_explosion_box.visible = (t == "explosion")
	if _exit_box != null:
		_exit_box.visible = (t == "exit_jam")
		if t == "exit_jam":
			_refresh_exit_dropdown()


func _on_eq_preset_selected(index: int) -> void:
	var key: String = String(PRESET_KEYS[clampi(index, 0, PRESET_KEYS.size() - 1)])
	var p := SEISMIC_PROFILE_SCRIPT.from_preset(key)
	_eq_pga_spin.value = p.pga_g
	_eq_dur_spin.value = p.strong_motion_duration_s
	_eq_aftershock_spin.value = p.aftershock_count


func _build_event_from_form() -> Dictionary:
	var t: String = String(TYPE_IDS[clampi(_type_option.selected, 0, TYPE_IDS.size() - 1)])
	var params: Dictionary = {}
	match t:
		"earthquake":
			params = {
				"preset": PRESET_KEYS[clampi(_eq_preset_opt.selected, 0, PRESET_KEYS.size() - 1)],
				"pga_g": _eq_pga_spin.value,
				"strong_motion_duration_s": _eq_dur_spin.value,
				"damage_radius": _eq_radius_spin.value,
				"enable_structural_damage": _eq_dmg_check.button_pressed,
				"enable_sublevel_damage": _eq_sublevel_dmg_check.button_pressed,
				"bypass_yield_threshold": _eq_bypass_yield_check.button_pressed,
				"enable_secondary_hazards": _eq_sec_check.button_pressed,
				"use_distance_attenuation": _eq_atten_check.button_pressed,
				"damage_multiplier": _eq_dmg_mult_spin.value,
				"max_failures_per_tick": int(_eq_max_fail_spin.value),
				"height_amplification_k": _eq_height_amp_spin.value,
				"sublevel_shake_multiplier": _eq_sublevel_shake_spin.value,
				"secondary_hazard_chance": _eq_sec_chance_spin.value,
				"filter_bedrock": _eq_filter_bedrock.button_pressed,
				"filter_natural_ground": _eq_filter_natural.button_pressed,
				"filter_low_reach": _eq_filter_low_reach.button_pressed,
				"min_stability_reach": int(_eq_min_reach_spin.value),
				"aftershock_count": int(_eq_aftershock_spin.value),
			}
		"fire":
			params = {"radius": _field_radius_spin.value}
		"gas", "smoke":
			params = {
				"amount": _field_amount_spin.value,
				"radius": _field_radius_spin.value,
				"buoyancy": _field_buoyancy_spin.value,
			}
		"water":
			params = {
				"amount": _field_amount_spin.value,
				"radius": _field_radius_spin.value,
			}
		"explosion":
			params = {
				"radius": _exp_radius_spin.value,
				"terrain_radius": _exp_terrain_spin.value,
				"damage": _exp_dmg_spin.value,
			}
		"exit_jam":
			var ex_id := ""
			if _exit_opt != null and _exit_opt.selected >= 0 and _exit_opt.item_count > 0:
				ex_id = _exit_opt.get_item_text(_exit_opt.selected)
			params = {
				"exit_id": ex_id,
				"duration_jam_s": _exit_dur_spin.value,
			}
	return {
		"enabled": true,
		"type": t,
		"trigger_time_s": _time_spin.value,
		"position": [_x_spin.value, _y_spin.value, _z_spin.value],
		"params": params,
	}


func _on_add_event_pressed() -> void:
	var sched := _get_scheduler(true)
	if sched == null:
		return
	var ev := _build_event_from_form()
	if not _editing_id.is_empty():
		sched.call("update_event", _editing_id, ev)
		_editing_id = ""
		_add_btn.text = "Add to Timeline"
	else:
		sched.call("add_event", ev)
	_refresh_timeline()
	if _pins_visible:
		_rebuild_pins()


func _on_trigger_now_pressed() -> void:
	var sched := _get_scheduler(true)
	if sched != null:
		sched.call("trigger_event_now", _build_event_from_form())
		_update_status()


func _on_run_timeline_pressed() -> void:
	var sched := _get_scheduler(true)
	if sched != null:
		var gd := get_node_or_null("/root/GlobalData")
		var now_t := float(gd.call("sim_now")) if (gd != null and gd.has_method("sim_now")) else 0.0
		sched.call("start_schedule", now_t)
		_update_status()


func _on_clear_active_pressed() -> void:
	var sched := _get_scheduler(false)
	if sched != null:
		sched.call("clear_all_active_hazards")
	_update_status()


func _on_clear_list_pressed() -> void:
	var sched := _get_scheduler(false)
	if sched != null:
		sched.call("clear_schedule")
	_editing_id = ""
	if _add_btn != null:
		_add_btn.text = "Add to Timeline"
	_refresh_timeline()
	_clear_pins()


func _on_arm_toggled(pressed: bool) -> void:
	var sched := _get_scheduler(true)
	if sched != null:
		sched.set("arm_on_start", pressed)


func _on_pins_toggled(pressed: bool) -> void:
	_pins_visible = pressed
	if pressed:
		_rebuild_pins()
	else:
		_clear_pins()


func _on_pick_aim_pressed() -> void:
	var cam := get_viewport().get_camera_3d()
	if cam == null:
		return
	var from := cam.global_position
	var to := from + (-cam.global_transform.basis.z) * 128.0
	var query := PhysicsRayQueryParameters3D.create(from, to)
	query.collide_with_bodies = true
	query.collide_with_areas = false
	var hit := cam.get_world_3d().direct_space_state.intersect_ray(query)
	if not hit.is_empty():
		var p: Vector3 = hit["position"]
		_x_spin.value = snappedf(p.x, 0.5)
		_y_spin.value = snappedf(p.y, 0.5)
		_z_spin.value = snappedf(p.z, 0.5)


func _on_pick_player_pressed() -> void:
	var player := get_tree().get_first_node_in_group("Player") as Node3D
	if player == null:
		player = get_tree().get_first_node_in_group("player") as Node3D
	if player != null:
		_x_spin.value = snappedf(player.global_position.x, 0.5)
		_y_spin.value = snappedf(player.global_position.y, 0.5)
		_z_spin.value = snappedf(player.global_position.z, 0.5)


func _on_save_scenario_pressed() -> void:
	var sched := _get_scheduler(true)
	if sched == null or _preset_name_edit == null:
		return
	var name_str := _preset_name_edit.text.strip_edges()
	if name_str.is_empty():
		name_str = "scenario_1"
		_preset_name_edit.text = name_str
	if bool(sched.call("save_scenario_file", name_str)):
		_refresh_preset_dropdown()
		_status_label.text = "Saved '%s'" % name_str


func _on_load_scenario_pressed() -> void:
	var sched := _get_scheduler(true)
	if sched == null or _preset_dropdown == null or _preset_dropdown.item_count == 0:
		return
	var name_str := _preset_dropdown.get_item_text(_preset_dropdown.selected)
	if bool(sched.call("load_scenario_file", name_str)):
		_preset_name_edit.text = name_str
		_refresh_timeline()
		if _pins_visible:
			_rebuild_pins()
		_status_label.text = "Loaded '%s'" % name_str


func _refresh_preset_dropdown() -> void:
	if _preset_dropdown == null:
		return
	_preset_dropdown.clear()
	var sched := _get_scheduler(false)
	if sched == null:
		return
	var files: Variant = sched.call("list_scenario_files")
	if files is Array:
		for fn: Variant in files:
			_preset_dropdown.add_item(String(fn))


func _refresh_exit_dropdown() -> void:
	if _exit_opt == null:
		return
	_exit_opt.clear()
	var tree := get_tree()
	if tree == null:
		return
	for node in tree.get_nodes_in_group("EvacPoint"):
		if not is_instance_valid(node):
			continue
		var label := String(node.get("exit_id")) if "exit_id" in node else ""
		if label.is_empty():
			label = node.name
		_exit_opt.add_item(label)


func _refresh_timeline() -> void:
	if _timeline_box == null:
		return
	for child in _timeline_box.get_children():
		child.queue_free()
	var sched := _get_scheduler(false)
	if sched == null:
		return
	var events: Array = sched.call("get_schedule")
	if events.is_empty():
		_timeline_box.add_child(_make_label("(No events scheduled)"))
		return
	for ev_val: Variant in events:
		var ev := ev_val as Dictionary
		var ev_id := String(ev.get("id", ""))
		var row := HBoxContainer.new()
		_timeline_box.add_child(row)

		var pos_arr: Array = ev.get("position", [0, 0, 0])
		var lbl := _make_label("t=%.1fs | %s @ (%.0f,%.0f,%.0f)" % [
			float(ev.get("trigger_time_s", 0.0)),
			String(ev.get("type", "")).capitalize(),
			float(pos_arr[0]) if pos_arr.size() > 0 else 0.0,
			float(pos_arr[1]) if pos_arr.size() > 1 else 0.0,
			float(pos_arr[2]) if pos_arr.size() > 2 else 0.0,
		])
		lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		row.add_child(lbl)

		var fire_btn := Button.new()
		fire_btn.text = "Fire"
		fire_btn.pressed.connect(func():
			var s := _get_scheduler(true)
			if s != null:
				s.call("trigger_event_now", ev)
		)
		row.add_child(fire_btn)

		var del_btn := Button.new()
		del_btn.text = "X"
		del_btn.pressed.connect(func():
			var s := _get_scheduler(false)
			if s != null:
				s.call("remove_event", ev_id)
			_refresh_timeline()
			if _pins_visible:
				_rebuild_pins()
		)
		row.add_child(del_btn)


func _update_status() -> void:
	if _status_label == null:
		return
	var sched := _get_scheduler(false)
	var eq := get_tree().get_first_node_in_group("earthquake_system") if is_inside_tree() else null
	var count := 0
	var fired := 0
	var running := false
	var elapsed := 0.0
	if sched != null:
		var evs: Array = sched.call("get_schedule")
		count = evs.size()
		fired = int(sched.call("get_fired_count"))
		running = bool(sched.call("is_running"))
		elapsed = float(sched.call("get_elapsed_s"))
	var pga := 0.0
	var phase := "idle"
	var eq_extra := ""
	if eq != null and eq.has_method("get_intensity_g"):
		pga = float(eq.call("get_intensity_g"))
		phase = String(eq.call("get_phase"))
		if eq.has_method("get_stats"):
			var st: Dictionary = eq.call("get_stats")
			eq_extra = " | cand=%d fail=%d (T1:%d T2:%d)" % [
				int(st.get("candidate_cells", 0)),
				int(st.get("failed_cells", 0)),
				int(st.get("tier1_failed", 0)),
				int(st.get("tier2_failed", 0)),
			]
	_status_label.text = "%s | t=%.1fs | %d/%d fired | %s (%.2fg)%s" % [
		"RUNNING" if running else "Idle",
		elapsed,
		fired,
		count,
		phase,
		pga,
		eq_extra,
	]


func _rebuild_pins() -> void:
	_clear_pins()
	var sched := _get_scheduler(false)
	if sched == null or get_tree() == null or get_tree().current_scene == null:
		return
	_pins_root = Node3D.new()
	_pins_root.name = "ScenarioPreviewPins"
	get_tree().current_scene.add_child(_pins_root)
	var events: Array = sched.call("get_schedule")
	for ev_val: Variant in events:
		var ev := ev_val as Dictionary
		var pos_arr: Array = ev.get("position", [0, 1, 0])
		var pos := Vector3(
			float(pos_arr[0]) if pos_arr.size() > 0 else 0.0,
			float(pos_arr[1]) if pos_arr.size() > 1 else 1.0,
			float(pos_arr[2]) if pos_arr.size() > 2 else 0.0
		)
		var mat := StandardMaterial3D.new()
		mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		match String(ev.get("type", "")):
			"earthquake": mat.albedo_color = Color(1.0, 0.45, 0.1)
			"fire": mat.albedo_color = Color(1.0, 0.2, 0.1)
			"gas": mat.albedo_color = Color(0.95, 0.85, 0.15)
			"smoke": mat.albedo_color = Color(0.6, 0.6, 0.65)
			"water": mat.albedo_color = Color(0.2, 0.6, 1.0)
			"explosion": mat.albedo_color = Color(1.0, 0.1, 0.5)
			_: mat.albedo_color = Color(0.9, 0.2, 0.9)
		var mesh_inst := MeshInstance3D.new()
		var prism := SphereMesh.new()
		prism.radius = 0.35
		prism.height = 0.7
		mesh_inst.mesh = prism
		mesh_inst.material_override = mat
		mesh_inst.position = pos + Vector3.UP * 0.6
		_pins_root.add_child(mesh_inst)

		var lbl := Label3D.new()
		lbl.text = "%s\nt=%.1fs" % [String(ev.get("type", "")).capitalize(), float(ev.get("trigger_time_s", 0.0))]
		lbl.billboard = BaseMaterial3D.BILLBOARD_ENABLED
		lbl.font_size = 36
		lbl.position = pos + Vector3.UP * 1.4
		_pins_root.add_child(lbl)


func _clear_pins() -> void:
	if _pins_root != null and is_instance_valid(_pins_root):
		_pins_root.queue_free()
	_pins_root = null


func _get_scheduler(create_if_missing: bool) -> Node:
	if not is_inside_tree():
		return null
	var tree := get_tree()
	if tree == null:
		return null
	var sched := tree.get_first_node_in_group("hazard_scheduler")
	if sched != null or not create_if_missing:
		return sched
	var host := tree.current_scene if tree.current_scene != null else tree.root
	sched = SCHEDULER_SCRIPT.new()
	sched.name = "HazardEventScheduler"
	host.add_child(sched)
	return sched
