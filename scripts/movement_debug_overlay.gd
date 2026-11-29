class_name MovementDebugOverlay extends CanvasLayer

## Lightweight movement readout, inspired by GoldGdt's `GoldGdt_DebugUI`.
##
## The controller creates one in debug builds when
## `MovementParameters.show_movement_debug` is on. F9 toggles it. It reports the
## data that matters when tuning the controller: render FPS vs physics tick rate,
## wish direction, speed in both m/s and GoldSrc units/s, crouch and step state.

const TOGGLE_KEY := KEY_F9
const UNITS_PER_METRE := 39.37

var _player: Node = null
var _panel: PanelContainer = null
var _label: Label = null
var _shown: bool = true
var _refresh_accumulator: float = 0.0


func setup(player: Node) -> void:
	_player = player


func _ready() -> void:
	layer = 100
	# Keep running while paused so the panel can hide behind the pause menu.
	process_mode = Node.PROCESS_MODE_ALWAYS

	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.02, 0.03, 0.05, 0.72)
	style.border_color = Color(0.35, 0.9, 0.75, 0.55)
	style.set_border_width_all(1)
	style.set_corner_radius_all(3)
	style.set_content_margin_all(8)

	_panel = PanelContainer.new()
	_panel.position = Vector2(8.0, 8.0)
	_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_panel.add_theme_stylebox_override("panel", style)

	_label = Label.new()
	_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_label.add_theme_font_size_override("font_size", 13)
	_label.add_theme_color_override("font_color", Color(0.82, 1.0, 0.94))
	_panel.add_child(_label)
	add_child(_panel)

	_update_text()


func _process(delta: float) -> void:
	# The overlay belongs to gameplay only: hide it when the tree is paused or
	# when a menu/inventory/console owns the cursor.
	var gameplay_visible := (
		_shown
		and not get_tree().paused
		and Input.get_mouse_mode() == Input.MOUSE_MODE_CAPTURED
	)

	if _panel != null:
		_panel.visible = gameplay_visible

	if not gameplay_visible:
		return

	_refresh_accumulator += delta

	if _refresh_accumulator < 0.1:
		return

	_refresh_accumulator = 0.0
	_update_text()


func _input(event: InputEvent) -> void:
	if (
		event is InputEventKey
		and event.pressed
		and not event.echo
		and event.keycode == TOGGLE_KEY
	):
		_shown = not _shown


func _update_text() -> void:
	if _label == null or not is_instance_valid(_player):
		return

	if not _player.has_method("get_movement_debug_info"):
		return

	var info: Dictionary = _player.get_movement_debug_info()
	var velocity: Vector3 = info.get("velocity", Vector3.ZERO)
	var wish: Vector3 = info.get("wish_dir", Vector3.ZERO)
	var step: Vector3 = info.get("step", Vector3.ZERO)
	var position: Vector3 = info.get("position", Vector3.ZERO)
	var input: Vector2 = info.get("input", Vector2.ZERO)
	var speed := float(info.get("speed", 0.0))

	var lines: Array[String] = [
		"MOVEMENT DEBUG  (F9)",
		"fps %d  tick %d  dt %.3f" % [
			int(info.get("fps", 0)),
			int(info.get("tick_rate", 0)),
			float(info.get("delta", 0.0)),
		],
		"in (%.2f, %.2f)  wish (%.2f, %.2f, %.2f)" % [
			input.x,
			input.y,
			wish.x,
			wish.y,
			wish.z,
		],
		"speed %.2f m/s  (%.0f u/s)" % [speed, speed * UNITS_PER_METRE],
		"vel (%.2f, %.2f, %.2f)" % [velocity.x, velocity.y, velocity.z],
		"floor %s  slide %s  wall %s  ledge %s" % [
			_yes_no(bool(info.get("on_floor", false))),
			_yes_no(bool(info.get("sliding", false))),
			_yes_no(bool(info.get("wall_running", false))),
			_yes_no(bool(info.get("on_ledge", false))),
		],
		"hull %.2f  crouch %s  bhop %d" % [
			float(info.get("height", 0.0)),
			_yes_no(bool(info.get("crouch_input", false))),
			int(info.get("bhop_chain", 0)),
		],
		"step (%.2f, %.2f, %.2f)  pos (%.2f, %.2f, %.2f)" % [
			step.x,
			step.y,
			step.z,
			position.x,
			position.y,
			position.z,
		],
	]

	_label.text = "\n".join(PackedStringArray(lines))


func _yes_no(value: bool) -> String:
	return "yes" if value else "no"
