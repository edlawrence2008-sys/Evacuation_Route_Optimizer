class_name UseableUIComponent
extends UseComponent

## Base component for held useables that open an interactive modal UI overlay
## (such as the Camera Tablet or future handheld terminals/scanners).
##
## While the UI is open:
##   - Player movement is disabled and the mouse cursor is unlocked.
##   - `blocks_world_input()` returns true so BuildController stops routing
##     left/right clicks, scroll wheel, and hotbar tool actions to the world,
##     allowing the player to freely click buttons and controls inside the UI.
##   - Left-clicking while open does NOT close the UI; subclasses close it via
##     Esc, a Close button, or `close_ui()`.

@export var close_on_alt_use: bool = false

var _ui_overlay: CanvasLayer = null
var _ui_actor: Node = null


func is_ui_open() -> bool:
	return _ui_overlay != null and is_instance_valid(_ui_overlay)


func blocks_world_input() -> bool:
	return is_ui_open()


func can_use(_actor: Node) -> bool:
	return not is_ui_open()


func use(actor: Node, _origin: Vector3, _direction: Vector3) -> void:
	if is_ui_open():
		return
	open_ui(actor)


func alt_use(_actor: Node, _origin: Vector3, _direction: Vector3) -> void:
	if close_on_alt_use and is_ui_open():
		close_ui()


func tool_preview_hidden() -> void:
	close_ui()


func open_ui(actor: Node) -> void:
	if actor == null or not actor.is_inside_tree():
		return
	var tree := actor.get_tree()
	if tree == null or tree.root == null:
		return

	close_ui()
	_ui_actor = actor

	if _ui_actor.has_method("set_movement_enabled"):
		_ui_actor.call("set_movement_enabled", false)
	elif "movement_enabled" in _ui_actor:
		_ui_actor.set("movement_enabled", false)
	Input.set_mouse_mode(Input.MOUSE_MODE_VISIBLE)

	var overlay := _create_overlay(actor)
	if overlay == null:
		close_ui()
		return
	tree.root.add_child(overlay)
	_ui_overlay = overlay
	_on_overlay_opened(overlay, actor)


func close_ui() -> void:
	if _ui_overlay != null and is_instance_valid(_ui_overlay):
		_ui_overlay.queue_free()
	_ui_overlay = null

	if _ui_actor != null and is_instance_valid(_ui_actor):
		if _ui_actor.has_method("set_movement_enabled"):
			_ui_actor.call("set_movement_enabled", true)
		elif "movement_enabled" in _ui_actor:
			_ui_actor.set("movement_enabled", true)
		Input.set_mouse_mode(Input.MOUSE_MODE_CAPTURED)
	_ui_actor = null


## Override in subclasses to instantiate and return the CanvasLayer overlay.
func _create_overlay(_actor: Node) -> CanvasLayer:
	return null


## Optional hook called right after the overlay is added to `tree.root`.
func _on_overlay_opened(_overlay: CanvasLayer, _actor: Node) -> void:
	pass
