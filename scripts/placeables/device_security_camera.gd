extends Node3D

## Powered security camera placeable.
## Sweeps left/right when powered and lets the player view its live feed by
## pressing E (press E or Esc to return to the player camera).

@export var description: String = (
	"Security camera that sweeps while powered. Press E to view its live feed; "
	+ "press E or Esc to exit."
)
@export var camera_name: String = "CAM"
@export var channel: String = "CH-1"
@export var starts_powered: bool = true
@export var controllable_from_tablet: bool = true
@export var sweep_enabled: bool = true
@export_range(0.0, 120.0, 5.0) var sweep_angle_deg: float = 45.0
@export_range(0.1, 3.0, 0.1) var sweep_speed: float = 0.6
@export_range(40.0, 110.0, 5.0) var camera_fov: float = 75.0

var _head_pivot: Node3D = null
var _sec_cam: Camera3D = null
var _powered_comp: Node = null
var _interactable: Node = null
var _led_mat: StandardMaterial3D = null

var _powered: bool = true
var _sweep_time: float = 0.0
var _manual_pan_offset: float = 0.0
var _tablet_controlling: bool = false
var _is_viewing: bool = false
var _viewer_actor: Node = null
var _prev_camera: Camera3D = null
var _hud_layer: CanvasLayer = null


func _ready() -> void:
	_head_pivot = get_node_or_null("HeadPivot") as Node3D
	_sec_cam = get_node_or_null("HeadPivot/SecurityCamera3D") as Camera3D
	_powered_comp = get_node_or_null("Powered")
	_interactable = get_node_or_null("Interactable")

	if _sec_cam != null:
		_sec_cam.fov = camera_fov
		_sec_cam.current = false

	var led := get_node_or_null("HeadPivot/RecLed") as MeshInstance3D
	if led != null:
		_led_mat = StandardMaterial3D.new()
		led.material_override = _led_mat

	if _powered_comp != null:
		_powered_comp.set("starts_powered", starts_powered)
		if _powered_comp.has_method("set_powered"):
			_powered_comp.call("set_powered", starts_powered)
		if _powered_comp.has_signal("powered_changed") and not _powered_comp.is_connected("powered_changed", _on_powered_changed):
			_powered_comp.connect("powered_changed", _on_powered_changed)

	if _interactable != null and _interactable.has_signal("interacted"):
		if not _interactable.is_connected("interacted", _on_interacted):
			_interactable.connect("interacted", _on_interacted)

	_apply_power_state(starts_powered)
	var cn := get_node_or_null("/root/ChannelNetwork")
	if cn != null and cn.has_method("register_camera"):
		cn.call("register_camera", self)


func _exit_tree() -> void:
	var cn := get_node_or_null("/root/ChannelNetwork")
	if cn != null and cn.has_method("unregister_camera"):
		cn.call("unregister_camera", self)
	if _is_viewing:
		_exit_camera_view()


func is_camera_powered() -> bool:
	return _powered


func get_camera_node() -> Camera3D:
	return _sec_cam


func get_camera_label() -> String:
	return camera_name if not camera_name.strip_edges().is_empty() else "CAM"


func get_channel() -> String:
	return channel.strip_edges()


func is_controllable_from_tablet() -> bool:
	return controllable_from_tablet


func set_tablet_controlling(active: bool) -> void:
	if _tablet_controlling == active:
		return
	_tablet_controlling = active
	if active and _head_pivot != null:
		_manual_pan_offset = _head_pivot.rotation.y


func pan_from_tablet(delta_yaw_rad: float) -> void:
	if not _powered or not controllable_from_tablet or _head_pivot == null:
		return
	var max_rad: float = deg_to_rad(sweep_angle_deg if sweep_angle_deg > 1.0 else 85.0)
	_manual_pan_offset = clampf(_manual_pan_offset + delta_yaw_rad, -max_rad, max_rad)
	_head_pivot.rotation.y = _manual_pan_offset


func _process(delta: float) -> void:
	if _powered and sweep_enabled and not _tablet_controlling and _head_pivot != null:
		_sweep_time += delta
		_head_pivot.rotation.y = sin(_sweep_time * sweep_speed) * deg_to_rad(sweep_angle_deg)


func _input(event: InputEvent) -> void:
	if not _is_viewing:
		return
	if event.is_action_pressed("interact") or event.is_action_pressed("ui_cancel"):
		_exit_camera_view()
		get_viewport().set_input_as_handled()


func _on_powered_changed(value: bool) -> void:
	_apply_power_state(value)


func _apply_power_state(on: bool) -> void:
	_powered = on
	if _interactable != null:
		_interactable.set("is_enabled", on)
	if not on and _is_viewing:
		_exit_camera_view()
	if _led_mat != null:
		if on:
			_led_mat.albedo_color = Color(1.0, 0.15, 0.12, 1.0)
			_led_mat.emission_enabled = true
			_led_mat.emission = Color(1.0, 0.12, 0.1, 1.0)
			_led_mat.emission_energy_multiplier = 1.6
		else:
			_led_mat.albedo_color = Color(0.2, 0.08, 0.08, 1.0)
			_led_mat.emission_enabled = false


func _on_interacted(actor: Node) -> void:
	if not _powered or _sec_cam == null:
		return
	if _is_viewing:
		_exit_camera_view()
	else:
		_enter_camera_view(actor)


func _enter_camera_view(actor: Node) -> void:
	if _sec_cam == null or not is_inside_tree():
		return
	var vp := get_viewport()
	if vp == null:
		return
	_prev_camera = vp.get_camera_3d()
	_viewer_actor = actor
	_is_viewing = true

	if _viewer_actor != null:
		if _viewer_actor.has_method("set_movement_enabled"):
			_viewer_actor.call("set_movement_enabled", false)
		elif "movement_enabled" in _viewer_actor:
			_viewer_actor.set("movement_enabled", false)

	_sec_cam.fov = camera_fov
	_sec_cam.make_current()
	_show_hud_overlay()


func _exit_camera_view() -> void:
	_is_viewing = false
	_hide_hud_overlay()

	if _sec_cam != null:
		_sec_cam.current = false
	if _prev_camera != null and is_instance_valid(_prev_camera):
		_prev_camera.make_current()
	_prev_camera = null

	if _viewer_actor != null and is_instance_valid(_viewer_actor):
		if _viewer_actor.has_method("set_movement_enabled"):
			_viewer_actor.call("set_movement_enabled", true)
		elif "movement_enabled" in _viewer_actor:
			_viewer_actor.set("movement_enabled", true)
	_viewer_actor = null


func _show_hud_overlay() -> void:
	_hide_hud_overlay()
	_hud_layer = CanvasLayer.new()
	_hud_layer.layer = 50
	var panel := PanelContainer.new()
	panel.set_anchors_preset(Control.PRESET_TOP_LEFT)
	panel.position = Vector2(20.0, 20.0)
	var label := Label.new()
	label.text = "REC  •  SECURITY CAMERA   [Press E or Esc to exit]"
	label.add_theme_color_override("font_color", Color(1.0, 0.35, 0.3, 1.0))
	panel.add_child(label)
	_hud_layer.add_child(panel)
	add_child(_hud_layer)


func _hide_hud_overlay() -> void:
	if _hud_layer != null and is_instance_valid(_hud_layer):
		_hud_layer.queue_free()
	_hud_layer = null
