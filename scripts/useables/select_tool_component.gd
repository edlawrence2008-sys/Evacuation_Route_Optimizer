class_name SelectToolComponent
extends UseComponent

## Axiom-style 3D block region selector & mover.
##
## Workflow:
##   1. Left-click a block to set Corner 1 (Pos1).
##   2. Right-click a block to set Corner 2 (Pos2) and capture the region.
##   3. Move the selection:
##        - Left-click: nudge +1 block along your camera look axis (Shift = -1)
##        - Arrow keys / PgUp / PgDn: nudge along camera-relative XZ / Y axes
##        - Q: rotate selection 90 degrees around Y
##   4. Right-click (or Enter): commit Move to the new position
##      (hold Shift to Copy instead of Move).
##   5. Backspace: cancel / clear the current selection.

const VOXELIZER := preload("res://scripts/model_importer/model_voxelizer.gd")
const BLUEPRINT_STORE := preload("res://scripts/model_importer/model_blueprint_store.gd")
const VOXEL_STORE := preload("res://scripts/world/VoxelSectionStore.gd")

## No bounding-box volume limit: capture queries sparse 16x16x16 VoxelSectionStore
## sections directly. Only actual non-empty blocks are capped to avoid OOM/freeze.
const MAX_CAPTURED_BLOCKS: int = 250000
const MAX_GHOST_INSTANCES: int = 20000
const STATUS_HOLD: float = 2.4
const STATUS_FADE: float = 0.5

@export var description: String = (
	"Axiom-style block selector & mover. Left-click Pos1, right-click Pos2 to "
	+ "capture blocks. Nudge with Left-click / Arrow keys / PgUp / PgDn, Q to "
	+ "rotate 90 deg, Right-click (or Enter) to move (Shift to copy), Backspace to clear."
)
@export_range(4.0, 128.0, 1.0) var reach: float = 64.0

var _has_pos1: bool = false
var _pos1: Vector3i = Vector3i.ZERO
var _has_selection: bool = false
var _sel_min: Vector3i = Vector3i.ZERO
var _sel_size: Vector3i = Vector3i.ONE
var _captured_locals: Array[Vector3i] = []
var _captured_values: PackedInt32Array = PackedInt32Array()
var _move_offset: Vector3i = Vector3i.ZERO
var _rot_steps: int = 0
var _capture_version: int = 0

var _preview_root: Node3D = null
var _src_wire_mi: MeshInstance3D = null
var _dst_wire_mi: MeshInstance3D = null
var _ghost_mm: MultiMeshInstance3D = null
var _preview_key: String = ""

var _key_prev: Dictionary = {}
var _last_status: String = ""
var _status_hold_until_msec: int = 0


func use(actor: Node, origin: Vector3, direction: Vector3) -> void:
	var grid := _find_grid(actor)
	if grid == null:
		return

	if _has_selection:
		var axis_step := _dominant_axis(direction)
		if Input.is_key_pressed(KEY_SHIFT):
			axis_step = -axis_step
		nudge(axis_step)
		begin_cooldown()
		return

	var cell_hit := _aimed_block_cell(actor, grid, origin, direction)
	if not bool(cell_hit["ok"]):
		_set_status("Select: aim at a block to set Pos1.")
		_hold_status(1.2)
		return

	_pos1 = cell_hit["cell"]
	_has_pos1 = true
	_preview_key = ""
	_set_status("Select: Pos1 set at (%d, %d, %d). Right-click Pos2 to capture." % [_pos1.x, _pos1.y, _pos1.z])
	_hold_status()
	begin_cooldown()


func alt_use(actor: Node, origin: Vector3, direction: Vector3) -> void:
	var grid := _find_grid(actor)
	if grid == null:
		return

	if _has_selection:
		var copy_mode := Input.is_key_pressed(KEY_SHIFT)
		var count := commit_move(grid, copy_mode)
		_set_status(
			"Select: %s %d block(s) to offset (%d, %d, %d)."
			% ["Copied" if copy_mode else "Moved", count, _move_offset.x, _move_offset.y, _move_offset.z]
		)
		_hold_status()
		begin_cooldown()
		return

	var cell_hit := _aimed_block_cell(actor, grid, origin, direction)
	if not bool(cell_hit["ok"]):
		_set_status("Select: aim at a block to set Pos2.")
		_hold_status(1.2)
		return

	var pos2: Vector3i = cell_hit["cell"]
	if not _has_pos1:
		_pos1 = pos2
		_has_pos1 = true

	var cap_res := capture_region(grid, _pos1, pos2)
	if not bool(cap_res["ok"]):
		_set_status("Select: " + String(cap_res["error"]))
		_hold_status()
		return

	_set_status(
		"Selected %d block(s) (%dx%dx%d). Nudge: LMB/Arrows/PgUp/PgDn · Q: Rotate · RMB/Enter: Move (Shift=Copy)."
		% [_captured_values.size(), _sel_size.x, _sel_size.y, _sel_size.z]
	)
	_hold_status(3.5)
	begin_cooldown()


func rotate_held(_actor: Node, _step_degrees: float) -> bool:
	if not _has_selection:
		return false
	_rot_steps = (_rot_steps + 1) % 4
	_preview_key = ""
	_set_status("Select: rotated %d° · offset (%d, %d, %d)." % [_rot_steps * 90, _move_offset.x, _move_offset.y, _move_offset.z])
	_hold_status(1.5)
	return true


func tool_preview(actor: Node, origin: Vector3, direction: Vector3) -> void:
	var grid := _find_grid(actor)
	if grid == null:
		_hide_preview()
		return

	if _has_selection:
		_poll_nudge_keys(grid, direction)
		if _has_selection:
			_update_selection_visuals(actor, grid)
			if not _status_held():
				_set_status(
					"Select (%d blocks, %dx%dx%d) · Offset (%d,%d,%d) · Rot %d° · RMB/Enter: Move · Backspace: Clear"
					% [_captured_values.size(), _sel_size.x, _sel_size.y, _sel_size.z, _move_offset.x, _move_offset.y, _move_offset.z, _rot_steps * 90]
				)
		return

	if _has_pos1:
		var aim := _aimed_block_cell(actor, grid, origin, direction)
		var pos2: Vector3i = aim["cell"] if bool(aim["ok"]) else _pos1
		_update_box_preview(actor, grid, _pos1, pos2)
		if not _status_held():
			var sz := Vector3i(
				absi(pos2.x - _pos1.x) + 1,
				absi(pos2.y - _pos1.y) + 1,
				absi(pos2.z - _pos1.z) + 1
			)
			_set_status("Select: Pos1 set · Box %dx%dx%d · Right-click to capture." % [sz.x, sz.y, sz.z])
	else:
		_hide_preview()
		if not _status_held():
			_set_status("Select: Left-click a block to set Pos1.")


func tool_preview_hidden() -> void:
	_hide_preview()
	_key_prev.clear()


## Captures all non-empty blocks in the inclusive box [a..b] by scanning only
## populated 16x16x16 sections in NavGridMap._sections (no bounding-box volume cap).
func capture_region(grid: NavGridMap, a: Vector3i, b: Vector3i) -> Dictionary:
	var mn := Vector3i(mini(a.x, b.x), mini(a.y, b.y), mini(a.z, b.z))
	var mx := Vector3i(maxi(a.x, b.x), maxi(a.y, b.y), maxi(a.z, b.z))
	var sz := (mx - mn) + Vector3i.ONE

	var locals: Array[Vector3i] = []
	var vals := PackedInt32Array()

	var store: VoxelSectionStore = grid.get("_sections") as VoxelSectionStore
	if store != null:
		var cx0 := floori(float(mn.x) / float(VOXEL_STORE.SIZE))
		var cx1 := floori(float(mx.x) / float(VOXEL_STORE.SIZE))
		var cy0 := floori(float(mn.y) / float(VOXEL_STORE.SIZE))
		var cy1 := floori(float(mx.y) / float(VOXEL_STORE.SIZE))
		var cz0 := floori(float(mn.z) / float(VOXEL_STORE.SIZE))
		var cz1 := floori(float(mx.z) / float(VOXEL_STORE.SIZE))

		var sec_cells: Array = []
		var sec_vals: Array = []
		for col: Vector2i in store.get_column_chunks():
			if col.x < cx0 or col.x > cx1 or col.y < cz0 or col.y > cz1:
				continue
			for sy: int in store.get_column_section_ys(col):
				if sy < cy0 or sy > cy1:
					continue
				sec_cells.clear()
				sec_vals.clear()
				store.get_section_cells_and_values(col, sy, sec_cells, sec_vals)
				for i in sec_cells.size():
					var c: Vector3i = sec_cells[i]
					if (
						c.x >= mn.x and c.x <= mx.x
						and c.y >= mn.y and c.y <= mx.y
						and c.z >= mn.z and c.z <= mx.z
					):
						if vals.size() >= MAX_CAPTURED_BLOCKS:
							return {
								"ok": false,
								"error": "Selection exceeds %d non-empty blocks." % MAX_CAPTURED_BLOCKS,
							}
						locals.append(c - mn)
						vals.append(int(sec_vals[i]))
	else:
		# Fallback if a mock grid without _sections is ever used.
		for y in range(mn.y, mx.y + 1):
			for z in range(mn.z, mx.z + 1):
				for x in range(mn.x, mx.x + 1):
					var cell := Vector3i(x, y, z)
					if not grid.has_block(cell):
						continue
					if vals.size() >= MAX_CAPTURED_BLOCKS:
						return {
							"ok": false,
							"error": "Selection exceeds %d non-empty blocks." % MAX_CAPTURED_BLOCKS,
						}
					locals.append(cell - mn)
					vals.append(VOXEL_STORE.pack_cell(
						grid.get_block_item(cell),
						grid.get_block_orientation(cell),
						grid.get_block_color(cell)
					))

	if vals.is_empty():
		return {"ok": false, "error": "No blocks inside selected box."}

	_sel_min = mn
	_sel_size = sz
	_captured_locals = locals
	_captured_values = vals
	_move_offset = Vector3i.ZERO
	_rot_steps = 0
	_has_selection = true
	_capture_version += 1
	_preview_key = ""
	return {"ok": true, "count": vals.size(), "size": sz}


func nudge(delta: Vector3i) -> void:
	if not _has_selection:
		return
	_move_offset += delta
	_preview_key = ""
	_set_status("Select: offset (%d, %d, %d) · Rot %d°." % [_move_offset.x, _move_offset.y, _move_offset.z, _rot_steps * 90])
	_hold_status(1.4)


func clear_selection() -> void:
	_has_pos1 = false
	_has_selection = false
	_captured_locals.clear()
	_captured_values.clear()
	_move_offset = Vector3i.ZERO
	_rot_steps = 0
	_preview_key = ""
	_hide_preview()


## Commits the captured selection to `grid` at `_sel_min + _move_offset` with `_rot_steps`.
## If `copy_mode` is false, original cells are cleared first (true Move).
## Returns the number of placed blocks.
func commit_move(grid: NavGridMap, copy_mode: bool = false) -> int:
	if grid == null or not _has_selection or _captured_values.is_empty():
		return 0

	var dirty_cells: Array[Vector3i] = []
	var count := _captured_values.size()

	if not copy_mode:
		for i in count:
			var orig_cell := _sel_min + _captured_locals[i]
			if grid.has_block(orig_cell):
				grid._untrack_cell(orig_cell)
				dirty_cells.append(orig_cell)

	var new_min := _sel_min + _move_offset
	var new_size := BLUEPRINT_STORE.rotated_size(_sel_size, _rot_steps)
	var new_locals: Array[Vector3i] = []
	var new_values := PackedInt32Array()
	var placed := 0

	for i in count:
		var rot_local := BLUEPRINT_STORE.rotate_cell(_captured_locals[i], _sel_size, _rot_steps)
		var dst_cell := new_min + rot_local
		if dst_cell.y < grid.min_block_y or dst_cell.y > grid.max_block_y:
			continue
		var packed := _captured_values[i]
		var item_id := VOXEL_STORE.unpack_item(packed)
		var ori := VOXELIZER.rotate_orientation_y(VOXEL_STORE.unpack_orientation(packed), _rot_steps)
		var color_idx := VOXEL_STORE.unpack_color_index(packed)
		grid._track_cell_values(dst_cell, item_id, ori, color_idx)
		dirty_cells.append(dst_cell)
		new_locals.append(rot_local)
		new_values.append(VOXEL_STORE.pack_cell(item_id, ori, color_idx))
		placed += 1

	if not dirty_cells.is_empty():
		grid._mark_chunks_dirty(dirty_cells)
		var mesher := grid.get_mesher()
		if mesher != null:
			for c: Vector3i in dirty_cells:
				mesher.queue_cell(c)
		var affected: Array[Vector3i] = grid._refresh_nav_region(dirty_cells)
		grid.navigation_changed.emit(affected)

	# Re-anchor selection at the newly placed region so player can keep moving/copying.
	_sel_min = new_min
	_sel_size = new_size
	_captured_locals = new_locals
	_captured_values = new_values
	_move_offset = Vector3i.ZERO
	_rot_steps = 0
	_capture_version += 1
	_preview_key = ""
	return placed


func _poll_nudge_keys(grid: NavGridMap, direction: Vector3) -> void:
	if _key_just_pressed(KEY_BACKSPACE):
		clear_selection()
		_set_status("Select: cleared.")
		_hold_status(1.2)
		return
	if _key_just_pressed(KEY_ENTER) or _key_just_pressed(KEY_KP_ENTER):
		var copy_mode := Input.is_key_pressed(KEY_SHIFT)
		var count := commit_move(grid, copy_mode)
		_set_status("Select: %s %d block(s)." % ["Copied" if copy_mode else "Moved", count])
		_hold_status()
		return

	var fwd := _dominant_horizontal(direction)
	var right := Vector3i(-fwd.z, 0, fwd.x)
	if _key_just_pressed(KEY_UP):
		nudge(fwd)
	elif _key_just_pressed(KEY_DOWN):
		nudge(-fwd)
	elif _key_just_pressed(KEY_RIGHT):
		nudge(right)
	elif _key_just_pressed(KEY_LEFT):
		nudge(-right)
	elif _key_just_pressed(KEY_PAGEUP):
		nudge(Vector3i.UP)
	elif _key_just_pressed(KEY_PAGEDOWN):
		nudge(Vector3i.DOWN)


func _key_just_pressed(keycode: Key) -> bool:
	var now := Input.is_key_pressed(keycode)
	var prev := bool(_key_prev.get(keycode, false))
	_key_prev[keycode] = now
	return now and not prev


func _dominant_axis(dir: Vector3) -> Vector3i:
	var ax := absf(dir.x)
	var ay := absf(dir.y)
	var az := absf(dir.z)
	if ay >= ax and ay >= az:
		return Vector3i(0, 1 if dir.y >= 0.0 else -1, 0)
	if ax >= az:
		return Vector3i(1 if dir.x >= 0.0 else -1, 0, 0)
	return Vector3i(0, 0, 1 if dir.z >= 0.0 else -1)


func _dominant_horizontal(dir: Vector3) -> Vector3i:
	if absf(dir.x) >= absf(dir.z):
		return Vector3i(1 if dir.x >= 0.0 else -1, 0, 0)
	return Vector3i(0, 0, 1 if dir.z >= 0.0 else -1)


func _ensure_preview_nodes(actor: Node) -> bool:
	var tree := actor.get_tree() if actor != null else null
	if tree == null or tree.current_scene == null:
		return false
	if _preview_root != null and is_instance_valid(_preview_root):
		return true

	_preview_root = Node3D.new()
	_preview_root.name = "SelectToolPreview"
	tree.current_scene.add_child(_preview_root)

	_src_wire_mi = MeshInstance3D.new()
	_src_wire_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var src_mat := StandardMaterial3D.new()
	src_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	src_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	src_mat.albedo_color = Color(0.35, 0.78, 1.0, 0.85)
	src_mat.no_depth_test = true
	src_mat.render_priority = RenderOrder.XRAY_WIRE
	_src_wire_mi.material_override = src_mat
	_preview_root.add_child(_src_wire_mi)

	_dst_wire_mi = MeshInstance3D.new()
	_dst_wire_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var dst_mat := StandardMaterial3D.new()
	dst_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	dst_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	dst_mat.albedo_color = Color(0.30, 1.0, 0.58, 0.95)
	dst_mat.no_depth_test = true
	dst_mat.render_priority = RenderOrder.XRAY_WIRE
	_dst_wire_mi.material_override = dst_mat
	_preview_root.add_child(_dst_wire_mi)

	_ghost_mm = MultiMeshInstance3D.new()
	_ghost_mm.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var gmat := StandardMaterial3D.new()
	gmat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	gmat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	gmat.render_priority = RenderOrder.BUILD_GHOST
	gmat.albedo_color = Color(0.30, 0.95, 0.65, 0.35)
	_ghost_mm.material_override = gmat
	_preview_root.add_child(_ghost_mm)
	return true


func _update_box_preview(actor: Node, grid: NavGridMap, a: Vector3i, b: Vector3i) -> void:
	if not _ensure_preview_nodes(actor):
		return
	var mn := Vector3i(mini(a.x, b.x), mini(a.y, b.y), mini(a.z, b.z))
	var mx := Vector3i(maxi(a.x, b.x), maxi(a.y, b.y), maxi(a.z, b.z))
	var sz := Vector3((mx - mn) + Vector3i.ONE) * grid.cell_size
	var key := "box|%s|%s" % [str(mn), str(mx)]
	if _preview_key != key:
		_preview_key = key
		_src_wire_mi.mesh = _build_wire_box_mesh(sz)
	_preview_root.visible = true
	_src_wire_mi.visible = true
	_src_wire_mi.global_position = grid.to_global(Vector3(mn) * grid.cell_size)
	_dst_wire_mi.visible = false
	_ghost_mm.visible = false


func _update_selection_visuals(actor: Node, grid: NavGridMap) -> void:
	if not _ensure_preview_nodes(actor):
		return
	var rot_sz := BLUEPRINT_STORE.rotated_size(_sel_size, _rot_steps)
	var key := "sel|%d|%d|%s" % [_capture_version, _rot_steps, str(_move_offset)]
	if _preview_key != key:
		_preview_key = key
		_src_wire_mi.mesh = _build_wire_box_mesh(Vector3(_sel_size) * grid.cell_size)
		_dst_wire_mi.mesh = _build_wire_box_mesh(Vector3(rot_sz) * grid.cell_size)

		var total := _captured_locals.size()
		var stride := maxi(1, ceili(float(total) / float(MAX_GHOST_INSTANCES)))
		var shown := ceili(float(total) / float(stride))
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		var box := BoxMesh.new()
		box.size = grid.cell_size * 0.96
		mm.mesh = box
		mm.instance_count = shown
		var dst_idx := 0
		var src_idx := 0
		while src_idx < total and dst_idx < shown:
			var lc := BLUEPRINT_STORE.rotate_cell(_captured_locals[src_idx], _sel_size, _rot_steps)
			var p := (Vector3(lc) + Vector3(0.5, 0.5, 0.5)) * grid.cell_size
			mm.set_instance_transform(dst_idx, Transform3D(Basis.IDENTITY, p))
			dst_idx += 1
			src_idx += stride
		_ghost_mm.multimesh = mm

	_preview_root.visible = true
	_src_wire_mi.visible = true
	_src_wire_mi.global_position = grid.to_global(Vector3(_sel_min) * grid.cell_size)
	var dst_world := grid.to_global(Vector3(_sel_min + _move_offset) * grid.cell_size)
	_dst_wire_mi.visible = true
	_dst_wire_mi.global_position = dst_world
	_ghost_mm.visible = true
	_ghost_mm.global_position = dst_world


func _hide_preview() -> void:
	if _preview_root != null and is_instance_valid(_preview_root):
		_preview_root.visible = false


static func _build_wire_box_mesh(size: Vector3) -> ImmediateMesh:
	var im := ImmediateMesh.new()
	im.surface_begin(Mesh.PRIMITIVE_LINES)
	var p000 := Vector3(0.0, 0.0, 0.0)
	var p100 := Vector3(size.x, 0.0, 0.0)
	var p010 := Vector3(0.0, size.y, 0.0)
	var p110 := Vector3(size.x, size.y, 0.0)
	var p001 := Vector3(0.0, 0.0, size.z)
	var p101 := Vector3(size.x, 0.0, size.z)
	var p011 := Vector3(0.0, size.y, size.z)
	var p111 := Vector3(size.x, size.y, size.z)
	for edge: Array in [
		[p000, p100], [p100, p101], [p101, p001], [p001, p000],
		[p010, p110], [p110, p111], [p111, p011], [p011, p010],
		[p000, p010], [p100, p110], [p101, p111], [p001, p011],
	]:
		im.surface_add_vertex(edge[0])
		im.surface_add_vertex(edge[1])
	im.surface_end()
	return im


func _aimed_block_cell(actor: Node, grid: NavGridMap, origin: Vector3, direction: Vector3) -> Dictionary:
	if not (actor is Node3D):
		return {"ok": false}
	var world := (actor as Node3D).get_world_3d()
	if world == null:
		return {"ok": false}
	var query := PhysicsRayQueryParameters3D.create(origin, origin + direction.normalized() * reach)
	if actor is CollisionObject3D:
		query.exclude = [(actor as CollisionObject3D).get_rid()]
	var hit := world.direct_space_state.intersect_ray(query)
	if hit.is_empty():
		return {"ok": false}
	var pos: Vector3 = hit.get("position", Vector3.ZERO)
	var normal: Vector3 = hit.get("normal", Vector3.UP)
	if normal.length_squared() < 0.0001:
		normal = Vector3.UP
	# Step slightly inward into the hit block.
	var inside := grid.to_local(pos - normal.normalized() * 0.05)
	var cell := Vector3i(
		floori(inside.x / grid.cell_size.x),
		floori(inside.y / grid.cell_size.y),
		floori(inside.z / grid.cell_size.z)
	)
	return {"ok": true, "cell": cell}


func _find_grid(actor: Node) -> NavGridMap:
	var tree := actor.get_tree() if actor != null else null
	if tree == null:
		return null
	var g := tree.get_first_node_in_group("gridmap")
	if g is NavGridMap:
		return g as NavGridMap
	if tree.current_scene != null:
		for node: Node in tree.current_scene.find_children("*", "NavGridMap", true, false):
			return node as NavGridMap
	return null


func _set_status(text: String) -> void:
	if text == _last_status:
		return
	_last_status = text
	var hud: Node = null
	var controller := get_parent()
	if controller != null:
		var value: Variant = controller.get("hud_manager")
		if value is Node:
			hud = value
	if hud != null and hud.has_method("show_build_label"):
		hud.call("show_build_label", text, STATUS_HOLD, STATUS_FADE)


func _hold_status(duration: float = STATUS_HOLD) -> void:
	_status_hold_until_msec = Time.get_ticks_msec() + int(maxf(duration, 0.0) * 1000.0)


func _status_held() -> bool:
	return Time.get_ticks_msec() < _status_hold_until_msec
