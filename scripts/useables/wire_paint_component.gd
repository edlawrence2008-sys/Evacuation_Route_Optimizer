class_name WirePaintComponent
extends UseComponent

## Held 1-texel redstone brush. Paints conductive 16x16-texel wire pixels onto
## floors, walls, and ceilings, wrapping seamlessly around corners.
## Default `path_mode = true` works like the Route Paint tool: left-click A then
## preview & left-click B to lay a shortest 3D surface path; right-click cancels
## or erases. Disable `path_mode` in the Property tab for freehand brush painting.

@export var description: String = (
	"Paints 1-voxel-texel (16x16) wire onto floors, walls, and ceilings. "
	+ "Path Mode (default): click start then end to route wire; Freehand: hold to draw. "
	+ "Right-click cancels/erases, Q toggles 1px/3px."
)
@export var path_mode: bool = true
@export_range(2.0, 64.0, 1.0) var reach: float = 20.0
@export_range(0, 1, 1) var brush_radius: int = 0
var hide_face_indicator: bool = true

var _has_prev_stroke: bool = false
var _prev_sublevel: SubLevel = null
var _prev_cell: Vector3i = Vector3i.ZERO
var _prev_face: int = -1
var _prev_u: int = 0
var _prev_v: int = 0

var _has_path_start: bool = false
var _path_start_cell: Vector3i = Vector3i.ZERO
var _path_start_face: int = -1
var _path_start_u: int = 0
var _path_start_v: int = 0

var _cached_end_key: Array = []
var _cached_path: Array = []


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

	var sublevel: SubLevel = hit.get("sublevel") as SubLevel
	var cell: Vector3i = hit["cell"]
	var face: int = int(hit["face"])
	var u: int = int(hit["u"])
	var v: int = int(hit["v"])

	if sublevel != null:
		_has_path_start = false
		_cached_end_key.clear()
		_cached_path.clear()
		wn.call("paint_sublevel_texel", sublevel, cell, face, u, v, brush_radius)
		_has_prev_stroke = true
		_prev_sublevel = sublevel
		_prev_cell = cell
		_prev_face = face
		_prev_u = u
		_prev_v = v
		return

	if path_mode:
		if not _has_path_start:
			_has_path_start = true
			_path_start_cell = cell
			_path_start_face = face
			_path_start_u = u
			_path_start_v = v
			_cached_end_key.clear()
			_cached_path.clear()
			return

		var path: Array = _get_or_trace_path(wn, cell, face, u, v)
		if not path.is_empty():
			wn.call("paint_texels_batch", path, brush_radius)
		else:
			wn.call("paint_texel", cell, face, u, v, brush_radius)

		_has_path_start = false
		_cached_end_key.clear()
		_cached_path.clear()
		wn.call("hide_preview")
		return

	wn.call("paint_texel", cell, face, u, v, brush_radius)
	_has_prev_stroke = true
	_prev_sublevel = null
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

	var sublevel: SubLevel = hit.get("sublevel") as SubLevel
	if path_mode and sublevel == null:
		return

	var cell: Vector3i = hit["cell"]
	var face: int = int(hit["face"])
	var u: int = int(hit["u"])
	var v: int = int(hit["v"])

	if sublevel != null:
		if _has_prev_stroke and _prev_sublevel == sublevel and cell == _prev_cell and face == _prev_face:
			if u != _prev_u or v != _prev_v:
				wn.call("paint_sublevel_line_on_face", sublevel, cell, face, _prev_u, _prev_v, u, v, brush_radius)
		else:
			wn.call("paint_sublevel_texel", sublevel, cell, face, u, v, brush_radius)
		_has_prev_stroke = true
		_prev_sublevel = sublevel
		_prev_cell = cell
		_prev_face = face
		_prev_u = u
		_prev_v = v
		return

	if _has_prev_stroke and _prev_sublevel == null and cell == _prev_cell and face == _prev_face:
		if u != _prev_u or v != _prev_v:
			wn.call("paint_line_on_face", cell, face, _prev_u, _prev_v, u, v, brush_radius)
	else:
		wn.call("paint_texel", cell, face, u, v, brush_radius)

	_has_prev_stroke = true
	_prev_sublevel = null
	_prev_cell = cell
	_prev_face = face
	_prev_u = u
	_prev_v = v


func release(_actor: Node) -> void:
	_has_prev_stroke = false
	_prev_sublevel = null


func alt_use(actor: Node, origin: Vector3, direction: Vector3) -> void:
	var wn := _wire_network(actor)
	if wn == null:
		return
	if not path_mode and _has_path_start:
		_has_path_start = false
		_cached_end_key.clear()
		_cached_path.clear()

	if path_mode and _has_path_start:
		_has_path_start = false
		_cached_end_key.clear()
		_cached_path.clear()
		wn.call("hide_preview")
		return
	var hit: Dictionary = wn.call("raycast_surface", actor, origin, direction, reach)
	if not bool(hit.get("valid", false)):
		return
	var sublevel: SubLevel = hit.get("sublevel") as SubLevel
	if sublevel != null:
		wn.call("erase_sublevel_texel", sublevel, hit["cell"], int(hit["face"]), int(hit["u"]), int(hit["v"]), brush_radius)
		return
	wn.call("erase_texel", hit["cell"], int(hit["face"]), int(hit["u"]), int(hit["v"]), brush_radius)


func tool_preview(actor: Node, origin: Vector3, direction: Vector3) -> void:
	var wn := _wire_network(actor)
	if wn == null:
		return
	var hit: Dictionary = wn.call("raycast_surface", actor, origin, direction, reach)
	if not bool(hit.get("valid", false)):
		wn.call("hide_preview")
		return

	var sublevel: SubLevel = hit.get("sublevel") as SubLevel
	var cell: Vector3i = hit["cell"]
	var face: int = int(hit["face"])
	var u: int = int(hit["u"])
	var v: int = int(hit["v"])
	var status_text: String = ""
	var col := Color(1.0, 0.45, 0.2, 0.95)

	if sublevel != null:
		if bool(wn.call("has_sublevel_wire_texel", sublevel, cell, face, u, v)):
			var is_on: bool = bool(wn.call("is_sublevel_texel_powered", sublevel, cell, face, u, v))
			status_text = "WIRE: POWERED (ON)" if is_on else "WIRE: UNPOWERED (OFF)"
			col = Color(0.25, 1.0, 0.35, 0.95) if is_on else Color(0.85, 0.25, 0.2, 0.95)
		wn.call("show_sublevel_texel_preview", sublevel, cell, face, u, v, brush_radius, status_text, col)
		return

	if bool(wn.call("has_wire_texel", cell, face, u, v)):
		var is_on: bool = bool(wn.call("is_texel_powered", cell, face, u, v))
		status_text = "WIRE: POWERED (ON)" if is_on else "WIRE: UNPOWERED (OFF)"
		col = Color(0.25, 1.0, 0.35, 0.95) if is_on else Color(0.85, 0.25, 0.2, 0.95)

	if not path_mode and _has_path_start:
		_has_path_start = false
		_cached_end_key.clear()
		_cached_path.clear()

	if path_mode and _has_path_start:
		var path: Array = _get_or_trace_path(wn, cell, face, u, v)
		if status_text.is_empty():
			status_text = "WIRE PATH: %d px (Click to place, Right-click to cancel)" % path.size() if not path.is_empty() else "WIRE PATH: Unreachable"
		if not path.is_empty():
			wn.call("show_path_preview", path, status_text, col)
		else:
			wn.call("show_texel_preview", cell, face, u, v, brush_radius, status_text, Color(0.95, 0.25, 0.2, 0.95))
		return

	wn.call("show_texel_preview", cell, face, u, v, brush_radius, status_text, col)


func tool_preview_hidden() -> void:
	_has_prev_stroke = false
	_prev_sublevel = null
	_has_path_start = false
	_cached_end_key.clear()
	_cached_path.clear()
	var wn := _wire_network(null)
	if wn != null:
		wn.call("hide_preview")


func rotate_held(_actor: Node, _step_degrees: float) -> bool:
	brush_radius = 1 if brush_radius == 0 else 0
	return true


func _get_or_trace_path(wn: Node, end_cell: Vector3i, end_face: int, end_u: int, end_v: int) -> Array:
	var key: Array = [end_cell, end_face, end_u, end_v]
	if key == _cached_end_key:
		return _cached_path
	_cached_end_key = key
	_cached_path = wn.call(
		"trace_surface_path",
		_path_start_cell,
		_path_start_face,
		_path_start_u,
		_path_start_v,
		end_cell,
		end_face,
		end_u,
		end_v
	)
	return _cached_path


func _wire_network(actor: Node) -> Node:
	var tree: SceneTree = actor.get_tree() if (actor != null and actor.is_inside_tree()) else (Engine.get_main_loop() as SceneTree)
	if tree == null or tree.root == null:
		return null
	return tree.root.get_node_or_null("WireNetwork")
