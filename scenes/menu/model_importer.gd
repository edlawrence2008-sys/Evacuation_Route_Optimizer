extends Control

## 3D Model Importer (.glb / .gltf -> Voxel Blueprint).
##
## Works both as a standalone Extras tool (from Main Menu) and as an in-game
## overlay opened by the Model Importer tool. Implements outer-shell triangle
## voxelization, surface-normal shape classification (stairs/slabs/panels),
## and CIE76 perceptual color matching.

signal blueprint_selected(blueprint: Dictionary, as_sublevel: bool)
signal closed

const VOXELIZER := preload("res://scripts/model_importer/model_voxelizer.gd")
const BLUEPRINT_STORE := preload("res://scripts/model_importer/model_blueprint_store.gd")
const BLOCKS_LIBRARY_PATH := "res://resources/blocks/.tres"
const MAIN_MENU_SCENE := "res://scenes/menu/main_menu.tscn"

@export var overlay_mode: bool = false

var _mesh_library: MeshLibrary = null
var _loaded_file_path: String = ""
var _loaded_triangles: Array[Dictionary] = []
var _current_blueprint: Dictionary = {}
var _blueprint_list_entries: Array[Dictionary] = []

# Orbit camera state
var _orbit_yaw: float = 0.65
var _orbit_pitch: float = -0.45
var _orbit_dist: float = 22.0
var _orbiting: bool = false

# UI controls
var _bp_list: ItemList
var _viewport_container: SubViewportContainer
var _viewport: SubViewport
var _camera_pivot: Node3D
var _camera: Camera3D
var _preview_root: Node3D
var _file_dialog: FileDialog

var _file_label: Label
var _name_edit: LineEdit
var _size_spin: SpinBox
var _shell_cb: CheckBox
var _slopes_cb: CheckBox
var _panels_cb: CheckBox
var _color_mode_opt: OptionButton
var _base_mat_opt: OptionButton
var _sublevel_cb: CheckBox
var _stamp_btn: Button
var _status_label: Label
var _stats_label: Label


func set_mesh_library(lib: MeshLibrary) -> void:
	_mesh_library = lib


func _ready() -> void:
	if _mesh_library == null:
		_mesh_library = load(BLOCKS_LIBRARY_PATH) as MeshLibrary
	Input.set_mouse_mode(Input.MOUSE_MODE_VISIBLE)
	_build_ui()
	_refresh_blueprint_list()


func _build_ui() -> void:
	var bg := ColorRect.new()
	bg.color = Color(0.07, 0.08, 0.11, 0.94 if overlay_mode else 1.0)
	bg.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(bg)

	var root_margin := MarginContainer.new()
	root_margin.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	root_margin.add_theme_constant_override("margin_left", 14)
	root_margin.add_theme_constant_override("margin_right", 14)
	root_margin.add_theme_constant_override("margin_top", 12)
	root_margin.add_theme_constant_override("margin_bottom", 12)
	add_child(root_margin)

	var main_vbox := VBoxContainer.new()
	main_vbox.add_theme_constant_override("separation", 8)
	root_margin.add_child(main_vbox)

	# Top bar
	var top_bar := HBoxContainer.new()
	top_bar.add_theme_constant_override("separation", 10)
	main_vbox.add_child(top_bar)

	var title := Label.new()
	title.text = "3D MODEL IMPORTER (.GLB / .GLTF -> VOXELS)"
	title.add_theme_font_size_override("font_size", 18)
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title.custom_minimum_size = Vector2(120, 0)
	title.clip_text = true
	title.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	top_bar.add_child(title)

	var browse_btn := Button.new()
	browse_btn.text = "Browse .glb / .gltf..."
	browse_btn.pressed.connect(_on_browse_pressed)
	top_bar.add_child(browse_btn)

	var close_btn := Button.new()
	close_btn.text = "Close" if overlay_mode else "Back to Menu"
	close_btn.pressed.connect(_on_close_pressed)
	top_bar.add_child(close_btn)

	# 3-column body
	var body := HBoxContainer.new()
	body.size_flags_vertical = Control.SIZE_EXPAND_FILL
	body.add_theme_constant_override("separation", 12)
	main_vbox.add_child(body)

	# Left column: Saved Blueprints
	var left_panel := PanelContainer.new()
	left_panel.custom_minimum_size = Vector2(160, 0)
	left_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	left_panel.size_flags_stretch_ratio = 0.22
	left_panel.clip_contents = true
	body.add_child(left_panel)

	var left_vbox := VBoxContainer.new()
	left_vbox.add_theme_constant_override("separation", 6)
	left_panel.add_child(left_vbox)

	var bp_hdr := Label.new()
	bp_hdr.text = "Saved Blueprints"
	left_vbox.add_child(bp_hdr)

	_bp_list = ItemList.new()
	_bp_list.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_bp_list.item_selected.connect(_on_blueprint_list_selected)
	left_vbox.add_child(_bp_list)

	var left_btns := HBoxContainer.new()
	left_btns.add_theme_constant_override("separation", 6)
	left_vbox.add_child(left_btns)

	var save_btn := Button.new()
	save_btn.text = "Save"
	save_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	save_btn.pressed.connect(_on_save_blueprint_pressed)
	left_btns.add_child(save_btn)

	var del_btn := Button.new()
	del_btn.text = "Delete"
	del_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	del_btn.pressed.connect(_on_delete_blueprint_pressed)
	left_btns.add_child(del_btn)

	# Center column: 3D Orbit Preview
	var center_vbox := VBoxContainer.new()
	center_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	center_vbox.size_flags_vertical = Control.SIZE_EXPAND_FILL
	center_vbox.size_flags_stretch_ratio = 0.48
	center_vbox.add_theme_constant_override("separation", 6)
	body.add_child(center_vbox)

	_viewport_container = SubViewportContainer.new()
	_viewport_container.stretch = true
	_viewport_container.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_viewport_container.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_viewport_container.gui_input.connect(_on_viewport_gui_input)
	center_vbox.add_child(_viewport_container)

	_viewport = SubViewport.new()
	_viewport.own_world_3d = true
	_viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	_viewport.msaa_3d = Viewport.MSAA_2X
	_viewport_container.add_child(_viewport)

	var env := WorldEnvironment.new()
	var e_res := Environment.new()
	e_res.background_mode = Environment.BG_COLOR
	e_res.background_color = Color(0.11, 0.13, 0.18)
	e_res.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	e_res.ambient_light_color = Color(0.65, 0.7, 0.78)
	e_res.ambient_light_energy = 0.85
	env.environment = e_res
	_viewport.add_child(env)

	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-45.0, 35.0, 0.0)
	sun.light_energy = 1.15
	_viewport.add_child(sun)

	_camera_pivot = Node3D.new()
	_viewport.add_child(_camera_pivot)
	_camera = Camera3D.new()
	_camera.fov = 45.0
	_camera_pivot.add_child(_camera)

	_preview_root = Node3D.new()
	_viewport.add_child(_preview_root)
	_update_orbit_camera()

	_stats_label = Label.new()
	_stats_label.text = "Drag to orbit, scroll to zoom. Browse a .glb/.gltf file or select a saved blueprint."
	_stats_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_stats_label.custom_minimum_size = Vector2(120, 0)
	center_vbox.add_child(_stats_label)

	# Right column: Voxelizer & Placement Options
	var right_panel := PanelContainer.new()
	right_panel.custom_minimum_size = Vector2(230, 0)
	right_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	right_panel.size_flags_stretch_ratio = 0.30
	right_panel.clip_contents = true
	body.add_child(right_panel)

	var right_scroll := ScrollContainer.new()
	right_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	right_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	right_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	right_panel.add_child(right_scroll)

	var right_vbox := VBoxContainer.new()
	right_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	right_vbox.add_theme_constant_override("separation", 8)
	right_scroll.add_child(right_vbox)

	_file_label = Label.new()
	_file_label.text = "Source: (none)"
	_file_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	right_vbox.add_child(_file_label)

	var name_lbl := Label.new()
	name_lbl.text = "Blueprint Name"
	right_vbox.add_child(name_lbl)

	_name_edit = LineEdit.new()
	_name_edit.placeholder_text = "e.g. Cargo Ship"
	right_vbox.add_child(_name_edit)

	var size_lbl := Label.new()
	size_lbl.text = "Resolution (Longest Axis in Blocks)"
	right_vbox.add_child(size_lbl)

	_size_spin = SpinBox.new()
	_size_spin.min_value = VOXELIZER.MIN_RESOLUTION
	_size_spin.max_value = VOXELIZER.MAX_RESOLUTION
	_size_spin.step = 1
	_size_spin.value = 16
	right_vbox.add_child(_size_spin)

	_shell_cb = CheckBox.new()
	_shell_cb.text = "Outer Shell Only (Hollow Interior)"
	_shell_cb.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_shell_cb.button_pressed = true
	right_vbox.add_child(_shell_cb)

	_slopes_cb = CheckBox.new()
	_slopes_cb.text = "Normal-Based Slopes & Slabs"
	_slopes_cb.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_slopes_cb.button_pressed = true
	right_vbox.add_child(_slopes_cb)

	_panels_cb = CheckBox.new()
	_panels_cb.text = "Thin Panels on Flat Caps"
	_panels_cb.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_panels_cb.button_pressed = false
	right_vbox.add_child(_panels_cb)

	var cm_lbl := Label.new()
	cm_lbl.text = "CIE76 Color Matching Mode"
	cm_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	right_vbox.add_child(cm_lbl)

	_color_mode_opt = OptionButton.new()
	_color_mode_opt.clip_text = true
	_color_mode_opt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_color_mode_opt.add_item("CIE76 Palette (_colorbase tint)", 0)
	_color_mode_opt.set_item_metadata(0, VOXELIZER.COLOR_MODE_PALETTE)
	_color_mode_opt.add_item("CIE76 Block Library (textures)", 1)
	_color_mode_opt.set_item_metadata(1, VOXELIZER.COLOR_MODE_LIBRARY)
	_color_mode_opt.item_selected.connect(func(_i: int) -> void:
		_update_material_option_enabled()
	)
	right_vbox.add_child(_color_mode_opt)

	var mat_lbl := Label.new()
	mat_lbl.text = "Base _colorbase Material"
	mat_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	right_vbox.add_child(mat_lbl)

	_base_mat_opt = OptionButton.new()
	_base_mat_opt.clip_text = true
	_base_mat_opt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var mats := VOXELIZER.list_colorbase_materials(_mesh_library)
	var default_idx := 0
	for i in mats.size():
		_base_mat_opt.add_item(mats[i].replace("_", " ").capitalize(), i)
		_base_mat_opt.set_item_metadata(i, mats[i])
		if mats[i] == VOXELIZER.DEFAULT_BASE_MATERIAL:
			default_idx = i
	if _base_mat_opt.item_count > 0:
		_base_mat_opt.select(default_idx)
	right_vbox.add_child(_base_mat_opt)

	var revox_btn := Button.new()
	revox_btn.text = "Voxelize / Update Preview"
	revox_btn.pressed.connect(_run_voxelization)
	right_vbox.add_child(revox_btn)

	if overlay_mode:
		var sep := HSeparator.new()
		right_vbox.add_child(sep)

		_sublevel_cb = CheckBox.new()
		_sublevel_cb.text = "Stamp as Movable SubLevel"
		_sublevel_cb.button_pressed = false
		right_vbox.add_child(_sublevel_cb)

		_stamp_btn = Button.new()
		_stamp_btn.text = "Use for Stamping in World"
		_stamp_btn.disabled = true
		_stamp_btn.pressed.connect(_on_use_for_stamping_pressed)
		right_vbox.add_child(_stamp_btn)

	_status_label = Label.new()
	_status_label.text = ""
	_status_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	right_vbox.add_child(_status_label)

	_file_dialog = FileDialog.new()
	_file_dialog.file_mode = FileDialog.FILE_MODE_OPEN_FILE
	_file_dialog.access = FileDialog.ACCESS_FILESYSTEM
	_file_dialog.filters = PackedStringArray(["*.glb, *.gltf ; glTF 2.0 3D Models"])
	_file_dialog.title = "Select a 3D Model (.glb / .gltf)"
	_file_dialog.file_selected.connect(_on_file_selected)
	add_child(_file_dialog)


func _update_material_option_enabled() -> void:
	if _base_mat_opt == null or _color_mode_opt == null:
		return
	var mode := String(_color_mode_opt.get_selected_metadata())
	_base_mat_opt.disabled = (mode != VOXELIZER.COLOR_MODE_PALETTE)


func _on_browse_pressed() -> void:
	var vp_sz := get_viewport_rect().size
	var target := Vector2i(
		maxi(320, int(vp_sz.x * 0.82)),
		maxi(240, int(vp_sz.y * 0.82))
	)
	_file_dialog.popup_centered(target)


func _on_file_selected(path: String) -> void:
	_loaded_file_path = path
	_file_label.text = "Source: " + path.get_file()
	if _name_edit.text.strip_edges().is_empty():
		_name_edit.text = path.get_file().get_basename().replace("_", " ").capitalize()

	var loaded := VOXELIZER.load_gltf_triangles(path)
	if not bool(loaded.get("ok", false)):
		_loaded_triangles.clear()
		_status_label.text = "Load error: " + String(loaded.get("error", "unknown"))
		return

	_loaded_triangles = loaded["triangles"]
	_status_label.text = "Loaded %d triangles. Voxelizing..." % _loaded_triangles.size()
	_run_voxelization()


func _current_options() -> Dictionary:
	var base_mat := VOXELIZER.DEFAULT_BASE_MATERIAL
	if _base_mat_opt != null and _base_mat_opt.selected >= 0:
		base_mat = String(_base_mat_opt.get_selected_metadata())
	var color_mode := VOXELIZER.COLOR_MODE_PALETTE
	if _color_mode_opt != null and _color_mode_opt.selected >= 0:
		color_mode = String(_color_mode_opt.get_selected_metadata())
	return {
		"target_size": int(_size_spin.value),
		"shell_only": _shell_cb.button_pressed,
		"use_slopes": _slopes_cb.button_pressed,
		"use_panels": _panels_cb.button_pressed,
		"color_mode": color_mode,
		"base_material": base_mat,
	}


func _run_voxelization() -> void:
	if _loaded_triangles.is_empty():
		_status_label.text = "Browse a .glb or .gltf file first."
		return
	var t0 := Time.get_ticks_msec()
	var res := VOXELIZER.voxelize_triangles(_loaded_triangles, _mesh_library, _current_options())
	var elapsed := Time.get_ticks_msec() - t0
	if not bool(res.get("ok", false)):
		_status_label.text = "Voxelization failed: " + String(res.get("error", "unknown"))
		return

	_current_blueprint = res
	_current_blueprint["name"] = _name_edit.text.strip_edges()
	_current_blueprint["source_file"] = _loaded_file_path
	_rebuild_preview()
	var sz: Array = res.get("size", [1, 1, 1])
	var count := (res.get("cells", []) as Array).size()
	_status_label.text = "Voxelized %d cells (%dx%dx%d) in %d ms." % [
		count, int(sz[0]), int(sz[1]), int(sz[2]), elapsed
	]


func _rebuild_preview() -> void:
	for child: Node in _preview_root.get_children():
		child.queue_free()

	if _stamp_btn != null:
		_stamp_btn.disabled = _current_blueprint.is_empty()

	if _current_blueprint.is_empty():
		return

	var mesh := BLUEPRINT_STORE.build_preview_mesh(_current_blueprint, _mesh_library)
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	_preview_root.add_child(mi)

	var sz := BLUEPRINT_STORE.blueprint_size(_current_blueprint)
	var max_dim := maxf(float(sz.x), maxf(float(sz.y), float(sz.z)))
	_orbit_dist = maxf(6.0, max_dim * 1.65)
	_update_orbit_camera()
	var count := (_current_blueprint.get("cells", []) as Array).size()
	_stats_label.text = "Size: %dx%dx%d | Cells: %d | Drag to orbit, scroll to zoom" % [
		sz.x, sz.y, sz.z, count
	]


func _refresh_blueprint_list() -> void:
	_bp_list.clear()
	_blueprint_list_entries = BLUEPRINT_STORE.list_blueprints()
	for entry: Dictionary in _blueprint_list_entries:
		var sz: Array = entry.get("size", [1, 1, 1])
		_bp_list.add_item("%s (%dx%dx%d, %d)" % [
			String(entry["name"]),
			int(sz[0]), int(sz[1]), int(sz[2]),
			int(entry["cell_count"]),
		])


func _on_blueprint_list_selected(idx: int) -> void:
	if idx < 0 or idx >= _blueprint_list_entries.size():
		return
	var slug := String(_blueprint_list_entries[idx]["slug"])
	var bp := BLUEPRINT_STORE.load_blueprint(slug)
	if bp.is_empty():
		return
	_current_blueprint = bp
	_name_edit.text = String(bp.get("name", slug))
	_loaded_file_path = String(bp.get("source_file", ""))
	_file_label.text = "Source: " + (_loaded_file_path.get_file() if not _loaded_file_path.is_empty() else "(saved blueprint)")
	_rebuild_preview()
	_status_label.text = "Loaded blueprint '%s'." % String(bp.get("name", slug))


func _on_save_blueprint_pressed() -> void:
	if _current_blueprint.is_empty():
		_status_label.text = "Nothing to save yet."
		return
	var slug := BLUEPRINT_STORE.save_blueprint(
		_current_blueprint,
		_name_edit.text,
		_loaded_file_path
	)
	if slug.is_empty():
		_status_label.text = "Failed to save blueprint."
		return
	_refresh_blueprint_list()
	_status_label.text = "Saved blueprint '%s'." % slug


func _on_delete_blueprint_pressed() -> void:
	var sel := _bp_list.get_selected_items()
	if sel.is_empty():
		return
	var idx := int(sel[0])
	if idx < 0 or idx >= _blueprint_list_entries.size():
		return
	var slug := String(_blueprint_list_entries[idx]["slug"])
	if BLUEPRINT_STORE.delete_blueprint(slug):
		_refresh_blueprint_list()
		_status_label.text = "Deleted blueprint '%s'." % slug


func _on_use_for_stamping_pressed() -> void:
	if _current_blueprint.is_empty():
		return
	var as_sublevel := _sublevel_cb != null and _sublevel_cb.button_pressed
	blueprint_selected.emit(_current_blueprint, as_sublevel)


func _on_close_pressed() -> void:
	if overlay_mode:
		closed.emit()
	else:
		get_tree().change_scene_to_file(MAIN_MENU_SCENE)


func _on_viewport_gui_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_LEFT:
			_orbiting = mb.pressed
		elif mb.button_index == MOUSE_BUTTON_WHEEL_UP and mb.pressed:
			_orbit_dist = maxf(3.0, _orbit_dist * 0.88)
			_update_orbit_camera()
		elif mb.button_index == MOUSE_BUTTON_WHEEL_DOWN and mb.pressed:
			_orbit_dist = minf(160.0, _orbit_dist * 1.12)
			_update_orbit_camera()
	elif event is InputEventMouseMotion and _orbiting:
		var mm := event as InputEventMouseMotion
		_orbit_yaw -= mm.relative.x * 0.01
		_orbit_pitch = clampf(_orbit_pitch - mm.relative.y * 0.01, -1.35, 1.35)
		_update_orbit_camera()


func _update_orbit_camera() -> void:
	if _camera_pivot == null or _camera == null:
		return
	_camera_pivot.rotation = Vector3(_orbit_pitch, _orbit_yaw, 0.0)
	_camera.position = Vector3(0.0, 0.0, _orbit_dist)
