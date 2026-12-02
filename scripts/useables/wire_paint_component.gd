class_name WirePaintComponent
extends UseComponent

## Held 1-texel redstone brush. Paints conductive 16x16-texel wire pixels onto
## floors, walls, and ceilings, wrapping seamlessly around corners.
## Primary fire paints (hold to draw continuous lines); secondary fire erases;
## Q toggles 1x1 vs 3x3 texel brush size.

@export var description: String = (
	"Paints 1-voxel-texel (16x16 per block) conductive wire onto floors, walls, "
	+ "and ceilings. Left-click/hold to paint, right-click to erase, Q to toggle 1px/3px."
)
@export_range(2.0, 64.0, 1.0) var reach: float = 20.0
@export_range(0, 1, 1) var brush_radius: int = 0

var _has_prev_stroke: bool = false
var _prev_cell: Vector3i = Vector3i.ZERO
var _prev_face: int = -1
var _prev_u: int = 0
var _prev_v: int = 0


func can_use(_actor: Node) -> bool:
	return true


func use(actor: Node, origin: Vector3, direction: Vector3) -> void:
	var wn := _wire_network(actor)
	if wn == null:
		return
	var hit: Dictionary = wn.call("raycast_surface", actor, origin, direction, reach)
	if not bool(hit.get("valid", false)):
		_has_prev_stroke = false
		return

	var cell: Vector3i = hit["cell"]
	var face: int = int(hit["face"])
	var u: int = int(hit["u"])
	var v: int = int(hit["v"])
	wn.call("paint_texel", cell, face, u, v, brush_radius)

	_has_prev_stroke = true
	_prev_cell = cell
	_prev_face = face
	_prev_u = u
	_prev_v = v


func hold(actor: Node, origin: Vector3, direction: Vector3, _delta: float) -> void:
	var wn := _wire_network(actor)
	if wn == null:
		return
	var hit: Dictionary = wn.call("raycast_surface", actor, origin, direction, reach)
	if not bool(hit.get("valid", false)):
		_has_prev_stroke = false
		return

	var cell: Vector3i = hit["cell"]
	var face: int = int(hit["face"])
	var u: int = int(hit["u"])
	var v: int = int(hit["v"])

	if _has_prev_stroke and cell == _prev_cell and face == _prev_face:
		if u != _prev_u or v != _prev_v:
			wn.call("paint_line_on_face", cell, face, _prev_u, _prev_v, u, v, brush_radius)
	else:
		wn.call("paint_texel", cell, face, u, v, brush_radius)

	_has_prev_stroke = true
	_prev_cell = cell
	_prev_face = face
	_prev_u = u
	_prev_v = v


func release(_actor: Node) -> void:
	_has_prev_stroke = false


func alt_use(actor: Node, origin: Vector3, direction: Vector3) -> void:
	var wn := _wire_network(actor)
	if wn == null:
		return
	var hit: Dictionary = wn.call("raycast_surface", actor, origin, direction, reach)
	if not bool(hit.get("valid", false)):
		return
	wn.call("erase_texel", hit["cell"], int(hit["face"]), int(hit["u"]), int(hit["v"]), brush_radius)


func tool_preview(actor: Node, origin: Vector3, direction: Vector3) -> void:
	var wn := _wire_network(actor)
	if wn == null:
		return
	var hit: Dictionary = wn.call("raycast_surface", actor, origin, direction, reach)
	if bool(hit.get("valid", false)):
		wn.call("show_texel_preview", hit["cell"], int(hit["face"]), int(hit["u"]), int(hit["v"]), brush_radius)
	else:
		wn.call("hide_preview")


func tool_preview_hidden() -> void:
	_has_prev_stroke = false
	var wn := _wire_network(null)
	if wn != null:
		wn.call("hide_preview")


func rotate_held(_actor: Node, _step_degrees: float) -> bool:
	brush_radius = 1 if brush_radius == 0 else 0
	return true


func _wire_network(actor: Node) -> Node:
	var tree: SceneTree = actor.get_tree() if (actor != null and actor.is_inside_tree()) else (Engine.get_main_loop() as SceneTree)
	if tree == null or tree.root == null:
		return null
	return tree.root.get_node_or_null("WireNetwork")
