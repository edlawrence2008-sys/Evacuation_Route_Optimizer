class_name MovementDebugOverlay
extends CanvasLayer

## Unified Movement Debug overlay (toggled with F9).
##
## Shares the exact card styling, typography, and color language of F3 (Stats)
## and F4 (Evacuation Results), and automatically stacks cleanly below F3 when
## both overlays are open so they never overlap.

const OVERLAY_THEME := preload("res://scripts/ui/debug_overlay_theme.gd")
const ACCENT_BORDER := Color(0.28, 0.85, 0.68, 0.65)
const TOGGLE_KEY := KEY_F9
const UNITS_PER_METRE := 39.37
const PANEL_WIDTH: float = 340.0

var _player: Node = null
var _rtl: RichTextLabel = null
var _shown: bool = false
var _refresh_accumulator: float = 0.0
var _stats_hud_ref: Control = null


func setup(player: Node, start_visible: bool = false) -> void:
	_player = player
	_shown = start_visible


func _ready() -> void:
	layer = 100
	process_mode = Node.PROCESS_MODE_ALWAYS

	_rtl = RichTextLabel.new()
	_rtl.name = "MovementDebugCard"
	_rtl.position = Vector2(10.0, 10.0)
	_rtl.custom_minimum_size = Vector2(PANEL_WIDTH, 0.0)
	_rtl.size = Vector2(PANEL_WIDTH, 180.0)
	_rtl.fit_content = true
	_rtl.scroll_active = false
	OVERLAY_THEME.apply_to_rich_text(_rtl, ACCENT_BORDER)
	_rtl.visible = _shown
	add_child(_rtl)

	_update_text()


func _process(delta: float) -> void:
	var gameplay_visible := _shown and not get_tree().paused

	if _rtl != null:
		_rtl.visible = gameplay_visible

	if not gameplay_visible:
		return

	_sync_position_below_f3()

	_refresh_accumulator += delta
	if _refresh_accumulator < 0.08:
		return

	_refresh_accumulator = 0.0
	_update_text()


func _sync_position_below_f3() -> void:
	if _rtl == null:
		return
	if _stats_hud_ref == null or not is_instance_valid(_stats_hud_ref):
		var scene := get_tree().current_scene
		if scene != null:
			_stats_hud_ref = scene.find_child("Statistics_Hud", true, false) as Control
	var target_y := 10.0
	if _stats_hud_ref != null and _stats_hud_ref.visible:
		target_y = _stats_hud_ref.position.y + _stats_hud_ref.size.y + 8.0
	_rtl.position = Vector2(10.0, target_y)


func _input(event: InputEvent) -> void:
	if (
		event is InputEventKey
		and event.pressed
		and not event.echo
		and event.keycode == TOGGLE_KEY
	):
		_shown = not _shown
		if _shown:
			_update_text()


func _update_text() -> void:
	if _rtl == null or not is_instance_valid(_player):
		return
	if not _player.has_method("get_movement_debug_info"):
		return

	var info: Dictionary = _player.get_movement_debug_info()
	var velocity: Vector3 = info.get("velocity", Vector3.ZERO)
	var wish: Vector3 = info.get("wish_dir", Vector3.ZERO)
	var step: Vector3 = info.get("step", Vector3.ZERO)
	var pos: Vector3 = info.get("position", Vector3.ZERO)
	var input_vec: Vector2 = info.get("input", Vector2.ZERO)
	var speed := float(info.get("speed", 0.0))
	var horiz_speed := Vector2(velocity.x, velocity.z).length()

	var lines: Array[String] = [
		OVERLAY_THEME.header("MOVEMENT DEBUG", "F9"),
		"%s   %s   %s" % [
			OVERLAY_THEME.kv("FPS", str(int(info.get("fps", 0)))),
			OVERLAY_THEME.kv("Tick", "%d Hz" % int(info.get("tick_rate", 0))),
			OVERLAY_THEME.kv("dt", "%.1f ms" % (float(info.get("delta", 0.0)) * 1000.0)),
		],
		"%s   %s" % [
			OVERLAY_THEME.kv("Speed", "%.2f m/s (%.0f u/s)" % [speed, speed * UNITS_PER_METRE]),
			OVERLAY_THEME.kv("Horiz", "%.2f m/s" % horiz_speed),
		],
		"%s   %s" % [
			OVERLAY_THEME.kv("Vel", "%.2f, %.2f, %.2f" % [velocity.x, velocity.y, velocity.z]),
			OVERLAY_THEME.kv("In", "%.1f, %.1f" % [input_vec.x, input_vec.y]),
		],
		OVERLAY_THEME.kv("Wish", "%.2f, %.2f, %.2f" % [wish.x, wish.y, wish.z]),
		"%s  %s  %s  %s  %s" % [
			OVERLAY_THEME.badge("FLOOR", bool(info.get("on_floor", false))),
			OVERLAY_THEME.badge("SLIDE", bool(info.get("sliding", false))),
			OVERLAY_THEME.badge("WALL", bool(info.get("wall_running", false))),
			OVERLAY_THEME.badge("LEDGE", bool(info.get("on_ledge", false))),
			OVERLAY_THEME.badge("CROUCH", bool(info.get("crouch_input", false))),
		],
		"%s   %s   %s" % [
			OVERLAY_THEME.kv("Hull", "%.2fm" % float(info.get("height", 0.0))),
			OVERLAY_THEME.kv("BHop", str(int(info.get("bhop_chain", 0)))),
			OVERLAY_THEME.kv("Step", "%.2f, %.2f, %.2f" % [step.x, step.y, step.z]),
		],
		OVERLAY_THEME.kv("Pos", "%.2f, %.2f, %.2f" % [pos.x, pos.y, pos.z]),
		"",
		OVERLAY_THEME.FOOTER_TEXT,
	]

	_rtl.text = "\n".join(PackedStringArray(lines))
