class_name SubLevelHighlighterComponent
extends UseComponent

## Held tool that highlights all SubLevels (moving/editable voxel structures)
## in the world with distinct color-coded X-ray bounding boxes, voxel overlays,
## and floating labels.
##
## - While held: automatically highlights all SubLevels.
## - Left-click: toggles Persistent Pin ON/OFF (keeps highlights visible even
##   after switching to another tool like the Physics Gun or Dupe Gun).
## - Right-click: cycles display mode (Box + Labels / X-Ray Cells / Both).

enum HighlightMode { BOX_AND_LABELS = 0, XRAY_CELLS = 1, BOTH = 2 }
const MODE_NAMES := ["Box + Labels", "X-Ray Cells", "Both"]
const STATUS_HOLD: float = 2.2
const STATUS_FADE: float = 0.5

@export var description: String = (
	"Highlights all SubLevels in the world through walls with color-coded "
	+ "bounding boxes, cell counts, and X-ray overlays. Left-click to pin "
	+ "highlights ON while using other tools; right-click to cycle view mode."
)

static var _pinned: bool = false
static var _mode: int = HighlightMode.BOX_AND_LABELS
static var _overlay_host: Node3D = null

var _last_status: String = ""
var _status_hold_until_msec: int = 0


func use(actor: Node, _origin: Vector3, _direction: Vector3) -> void:
	_pinned = not _pinned
	_ensure_overlay_host(actor)
	if _overlay_host != null:
		_overlay_host.set("pinned", _pinned)
		_overlay_host.set("mode", _mode)
		_overlay_host.set("held_active", true)
	_set_status(
		"SubLevel Highlighter: Pin %s · Mode: %s"
		% ["ON (stays visible)" if _pinned else "OFF (only while held)", MODE_NAMES[_mode]]
	)
	_hold_status()
	begin_cooldown()


func alt_use(actor: Node, _origin: Vector3, _direction: Vector3) -> void:
	_mode = (_mode + 1) % MODE_NAMES.size()
	_ensure_overlay_host(actor)
	if _overlay_host != null:
		_overlay_host.set("mode", _mode)
		_overlay_host.set("held_active", true)
	_set_status("SubLevel Highlighter: Mode -> %s" % MODE_NAMES[_mode])
	_hold_status()
	begin_cooldown()


func tool_preview(actor: Node, _origin: Vector3, _direction: Vector3) -> void:
	_ensure_overlay_host(actor)
	if _overlay_host == null:
		return
	_overlay_host.set("held_active", true)
	_overlay_host.set("pinned", _pinned)
	_overlay_host.set("mode", _mode)

	if not _status_held():
		var count := int(_overlay_host.get("last_sublevel_count"))
		var cells := int(_overlay_host.get("last_total_cells"))
		_set_status(
			"SubLevels: %d (%d cells) · Pin: %s · Mode: %s (LMB pin, RMB mode)"
			% [count, cells, "ON" if _pinned else "OFF", MODE_NAMES[_mode]]
		)


func tool_preview_hidden() -> void:
	if _overlay_host != null and is_instance_valid(_overlay_host):
		_overlay_host.set("held_active", false)


static func _ensure_overlay_host(actor: Node) -> void:
	if _overlay_host != null and is_instance_valid(_overlay_host):
		return
	var tree := actor.get_tree() if actor != null else null
	if tree == null or tree.current_scene == null:
		return
	var host := _SubLevelHighlightHost.new()
	host.name = "SubLevelHighlightOverlay"
	host.pinned = _pinned
	host.mode = _mode
	tree.current_scene.add_child(host)
	_overlay_host = host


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


## Scene-level host node so pinned highlights keep updating every frame even
## after the player switches to another hotbar item.
class _SubLevelHighlightHost extends Node3D:
	var held_active: bool = false
	var pinned: bool = false
	var mode: int = 0
	var last_sublevel_count: int = 0
	var last_total_cells: int = 0

	# instance_id -> { "root": Node3D, "wire": MeshInstance3D, "cells": MultiMeshInstance3D, "label": Label3D, "cell_count": int, "mode": int }
	var _entries: Dictionary = {}

	func _process(_delta: float) -> void:
		var active := held_active or pinned
		visible = active
		if not active:
			return

		var tree := get_tree()
		if tree == null or tree.current_scene == null:
			return

		var live_ids: Dictionary = {}
		var sublevels := tree.get_nodes_in_group("sublevels")
		var total_cells := 0
		var idx := 0

		for node: Node in sublevels:
			if not (node is SubLevel):
				continue
			var sl := node as SubLevel
			var id := sl.get_instance_id()
			live_ids[id] = true
			idx += 1
			var count := sl.cell_count()
			total_cells += count
			_update_sublevel_entry(sl, id, idx, count)

		last_sublevel_count = live_ids.size()
		last_total_cells = total_cells

		# Prune destroyed sublevels.
		var stale: Array = []
		for id_var: Variant in _entries:
			if not live_ids.has(id_var):
				stale.append(id_var)
		for id_var: Variant in stale:
			var rec: Dictionary = _entries[id_var]
			var r := rec.get("root") as Node3D
			if r != null and is_instance_valid(r):
				r.queue_free()
			_entries.erase(id_var)

	func _update_sublevel_entry(sl: SubLevel, id: int, index: int, cell_count: int) -> void:
		var color := _color_for_id(id)
		var rec: Dictionary
		if not _entries.has(id):
			var root_n := Node3D.new()
			root_n.name = "SL_%d" % id
			add_child(root_n)

			var wire := MeshInstance3D.new()
			wire.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			var wmat := StandardMaterial3D.new()
			wmat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
			wmat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
			wmat.albedo_color = Color(color.r, color.g, color.b, 0.95)
			wmat.no_depth_test = true
			wmat.disable_fog = true
			wmat.render_priority = RenderOrder.XRAY_WIRE
			wire.material_override = wmat
			root_n.add_child(wire)

			var cells_mm := MultiMeshInstance3D.new()
			cells_mm.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			var cmat := StandardMaterial3D.new()
			cmat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
			cmat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
			cmat.albedo_color = Color(color.r, color.g, color.b, 0.28)
			cmat.no_depth_test = true
			cmat.disable_fog = true
			cmat.render_priority = RenderOrder.XRAY_FILL
			cells_mm.material_override = cmat
			root_n.add_child(cells_mm)

			var lbl := Label3D.new()
			lbl.billboard = BaseMaterial3D.BILLBOARD_ENABLED
			lbl.no_depth_test = true
			lbl.render_priority = RenderOrder.XRAY_LABEL
			lbl.fixed_size = true
			lbl.pixel_size = 0.0022
			lbl.font_size = 32
			lbl.outline_size = 6
			lbl.modulate = Color(color.r, color.g, color.b, 1.0)
			root_n.add_child(lbl)

			rec = {
				"root": root_n,
				"wire": wire,
				"cells": cells_mm,
				"label": lbl,
				"cell_count": -1,
				"mode": -1,
				"top_y": 1.0,
				"center": Vector3.ZERO,
			}
			_entries[id] = rec
		else:
			rec = _entries[id]

		var root_n := rec["root"] as Node3D
		var wire := rec["wire"] as MeshInstance3D
		var cells_mm := rec["cells"] as MultiMeshInstance3D
		var lbl := rec["label"] as Label3D

		root_n.global_transform = sl.get_global_transform_interpolated()

		var show_box := (mode == 0 or mode == 2)
		var show_cells := (mode == 1 or mode == 2)
		wire.visible = show_box
		lbl.visible = show_box
		cells_mm.visible = show_cells

		if int(rec["cell_count"]) != cell_count or int(rec["mode"]) != mode:
			rec["cell_count"] = cell_count
			rec["mode"] = mode
			var all_cells: Array[Vector3i] = sl.get_store().get_all_cells()
			if not all_cells.is_empty():
				var mn := all_cells[0]
				var mx := all_cells[0]
				for c: Vector3i in all_cells:
					mn = Vector3i(mini(mn.x, c.x), mini(mn.y, c.y), mini(mn.z, c.z))
					mx = Vector3i(maxi(mx.x, c.x), maxi(mx.y, c.y), maxi(mx.z, c.z))
				var bsize := sl.block_size
				var min_p := Vector3(mn) * bsize - bsize * 0.5
				var box_sz := Vector3((mx - mn) + Vector3i.ONE) * bsize
				wire.mesh = _build_wire_box(min_p, box_sz)
				rec["center"] = min_p + box_sz * 0.5
				rec["top_y"] = min_p.y + box_sz.y + 0.45

				if show_cells:
					var mm := MultiMesh.new()
					mm.transform_format = MultiMesh.TRANSFORM_3D
					var bm := BoxMesh.new()
					bm.size = bsize * 0.96
					mm.mesh = bm
					mm.instance_count = all_cells.size()
					for i in all_cells.size():
						var p := sl.cell_center_local(all_cells[i])
						mm.set_instance_transform(i, Transform3D(Basis.IDENTITY, p))
					cells_mm.multimesh = mm

		var spd := sl.linear_velocity.length()
		var state := "MOVING %.1fm/s" % spd if spd > 0.15 else ("FROZEN" if sl.freeze else "SETTLED")
		lbl.text = "SubLevel #%d · %d cells · %s" % [index, cell_count, state]
		var ctr: Vector3 = rec["center"]
		lbl.position = Vector3(ctr.x, float(rec["top_y"]), ctr.z)

	static func _color_for_id(id: int) -> Color:
		var hue := fposmod(float(id % 997) * 0.61803398875, 1.0)
		return Color.from_hsv(hue, 0.82, 1.0, 1.0)

	static func _build_wire_box(min_p: Vector3, size: Vector3) -> ImmediateMesh:
		var im := ImmediateMesh.new()
		im.surface_begin(Mesh.PRIMITIVE_LINES)
		var p000 := min_p
		var p100 := min_p + Vector3(size.x, 0.0, 0.0)
		var p010 := min_p + Vector3(0.0, size.y, 0.0)
		var p110 := min_p + Vector3(size.x, size.y, 0.0)
		var p001 := min_p + Vector3(0.0, 0.0, size.z)
		var p101 := min_p + Vector3(size.x, 0.0, size.z)
		var p011 := min_p + Vector3(0.0, size.y, size.z)
		var p111 := min_p + Vector3(size.x, size.y, size.z)
		for edge: Array in [
			[p000, p100], [p100, p101], [p101, p001], [p001, p000],
			[p010, p110], [p110, p111], [p111, p011], [p011, p010],
			[p000, p010], [p100, p110], [p101, p111], [p001, p011],
		]:
			im.surface_add_vertex(edge[0])
			im.surface_add_vertex(edge[1])
		im.surface_end()
		return im
