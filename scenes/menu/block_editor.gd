extends Control

## Extras Block Editor: author directional/multi-face custom blocks,
## transparent 1-texel Bars, and Connected Block Models (CBMs).

const DEF_SCRIPT := preload("res://scripts/custom_blocks/custom_block_def.gd")
const MESH_BUILDER := preload("res://scripts/custom_blocks/custom_block_mesh_builder.gd")
const CTM_BUILDER := preload("res://scripts/connected_texture_builder.gd")
const BLOCK_MATERIALS := preload("res://scripts/block_materials.gd")
const MAIN_MENU_SCENE := "res://scenes/menu/main_menu.tscn"
const BLOCKS_TEX_DIR := "res://textures/blocks/"
const AUTOBLOCKS_DIR := "res://textures/autoblocks/"
const CONNECTING_BLOCKS_TEX_DIR := "res://textures/connecting_blocks/"
const CTM_TEXTURES_DIR := "res://textures/auto_connecting_blocks/"
const CUSTOM_TEXTURES_DIR := "user://custom_textures/"

var _defs: Array = []
var _current: RefCounted = null
var _selected_face: String = "+z"
var _preview_shape: String = "block"
var _texture_cache: Dictionary = {}
var _all_textures: Array[Dictionary] = []

# Orbit camera state
var _orbit_yaw: float = 0.65
var _orbit_pitch: float = -0.45
var _orbit_dist: float = 2.4
var _orbiting: bool = false

# CBM live preview toggles
var _cbm_preview_neighbors: Dictionary = {
	"+x": false,
	"-x": false,
	"+z": false,
	"-z": false,
	"+y": false,
}
var _cbm_stair_preview_mode: String = "straight"

# UI references
var _blocks_workspace: HBoxContainer
var _materials_workspace: HBoxContainer
var _mode_blocks_btn: Button
var _mode_materials_btn: Button

var _block_list: ItemList
var _promote_btn: Button
var _promote_source_dialog: AcceptDialog
var _promote_source_search: LineEdit
var _promote_source_list: ItemList
var _promote_source_entries: Array[Dictionary] = []
var _viewport_container: SubViewportContainer
var _viewport: SubViewport
var _camera_pivot: Node3D
var _camera: Camera3D
var _preview_root: Node3D
var _face_highlight: MeshInstance3D

var _name_edit: LineEdit
var _layer_opt: OptionButton
var _material_opt: OptionButton
var _dir_opt: OptionButton
var _transparent_cb: CheckBox
var _colorbase_cb: CheckBox
var _roughness_spin: SpinBox
var _metallic_spin: SpinBox
var _specular_spin: SpinBox
var _unshaded_cb: CheckBox
var _light_level_spin: SpinBox
var _light_color_btn: ColorPickerButton
var _self_lit_cb: CheckBox
var _ctm_enabled_cb: CheckBox
var _ctm_source_label: Label
var _ctm_group_edit: LineEdit
var _ctm_source_row: HBoxContainer
var _cbm_opt: OptionButton
var _cbm_group_edit: LineEdit
var _connect_non_group_cb: CheckBox
var _post_rules_box: VBoxContainer
var _post_spacing_spin: SpinBox
var _post_on_above_cb: CheckBox
var _post_on_below_cb: CheckBox
var _post_on_neighbor_cb: CheckBox
var _variant_checks: Dictionary = {}
var _face_buttons: Dictionary = {}
var _face_tint_cb: CheckBox
var _face_info_label: Label
var _cbm_preview_bar: HFlowContainer
var _tex_search: LineEdit
var _tex_grid: GridContainer
var _status_label: Label

# Materials & Properties Editor references
var _mat_list: ItemList
var _mat_entries: Array = []
var _mat_id_edit: LineEdit
var _mat_label_edit: LineEdit
var _mat_prefixes_edit: LineEdit
var _mat_anchored_cb: CheckBox
var _mat_spins: Dictionary = {}
var _mat_status_label: Label


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_scan_textures()
	_build_ui()
	_reload_blocks()


func _build_ui() -> void:
	clip_contents = true

	var bg := ColorRect.new()
	bg.color = Color(0.08, 0.08, 0.1, 1.0)
	bg.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(bg)

	var margin := MarginContainer.new()
	margin.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	margin.add_theme_constant_override("margin_left", 10)
	margin.add_theme_constant_override("margin_right", 10)
	margin.add_theme_constant_override("margin_top", 10)
	margin.add_theme_constant_override("margin_bottom", 10)
	add_child(margin)

	var root_vbox := VBoxContainer.new()
	root_vbox.add_theme_constant_override("separation", 8)
	margin.add_child(root_vbox)

	# --- TOP MODE BAR ---
	var top_bar := HBoxContainer.new()
	top_bar.add_theme_constant_override("separation", 8)
	root_vbox.add_child(top_bar)

	_mode_blocks_btn = Button.new()
	_mode_blocks_btn.text = "Blocks Editor"
	_mode_blocks_btn.toggle_mode = true
	_mode_blocks_btn.button_pressed = true
	_mode_blocks_btn.pressed.connect(func() -> void: _switch_mode("blocks"))
	top_bar.add_child(_mode_blocks_btn)

	_mode_materials_btn = Button.new()
	_mode_materials_btn.text = "Materials & Properties"
	_mode_materials_btn.toggle_mode = true
	_mode_materials_btn.pressed.connect(func() -> void: _switch_mode("materials"))
	top_bar.add_child(_mode_materials_btn)

	var spacer := Control.new()
	spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	top_bar.add_child(spacer)

	var top_back_btn := Button.new()
	top_back_btn.text = "Back to Menu"
	top_back_btn.pressed.connect(_on_back_pressed)
	top_bar.add_child(top_back_btn)

	_blocks_workspace = HBoxContainer.new()
	_blocks_workspace.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_blocks_workspace.add_theme_constant_override("separation", 10)
	root_vbox.add_child(_blocks_workspace)
	var hbox := _blocks_workspace

	# --- LEFT COLUMN: Saved blocks list ---
	var left_panel := PanelContainer.new()
	left_panel.custom_minimum_size = Vector2(200, 0)
	hbox.add_child(left_panel)

	var left_vbox := VBoxContainer.new()
	left_vbox.add_theme_constant_override("separation", 6)
	left_panel.add_child(left_vbox)

	var title := Label.new()
	title.text = "CUSTOM BLOCKS"
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	left_vbox.add_child(title)

	_block_list = ItemList.new()
	_block_list.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_block_list.item_selected.connect(_on_block_selected)
	left_vbox.add_child(_block_list)

	var list_btns := HFlowContainer.new()
	list_btns.add_theme_constant_override("h_separation", 4)
	list_btns.add_theme_constant_override("v_separation", 4)
	left_vbox.add_child(list_btns)

	var new_btn := Button.new()
	new_btn.text = "New"
	new_btn.pressed.connect(_on_new_pressed)
	list_btns.add_child(new_btn)

	var dup_btn := Button.new()
	dup_btn.text = "Duplicate"
	dup_btn.pressed.connect(_on_duplicate_pressed)
	list_btns.add_child(dup_btn)

	var del_btn := Button.new()
	del_btn.text = "Delete"
	del_btn.pressed.connect(_on_delete_pressed)
	list_btns.add_child(del_btn)

	_promote_btn = Button.new()
	_promote_btn.text = "Move to Built-in (res://)"
	_promote_btn.visible = false
	_promote_btn.pressed.connect(_on_promote_pressed)
	left_vbox.add_child(_promote_btn)

	var promote_src_btn := Button.new()
	promote_src_btn.text = "Promote Auto/CTM..."
	promote_src_btn.tooltip_text = "Import an autoblock or auto-connecting block texture as an authored custom block."
	promote_src_btn.pressed.connect(_on_open_promote_source_dialog)
	left_vbox.add_child(promote_src_btn)

	var back_btn := Button.new()
	back_btn.text = "Back to Menu"
	back_btn.pressed.connect(_on_back_pressed)
	left_vbox.add_child(back_btn)

	# --- CENTER COLUMN: 3D Preview + Face & Shape Controls ---
	var center_vbox := VBoxContainer.new()
	center_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	center_vbox.add_theme_constant_override("separation", 6)
	hbox.add_child(center_vbox)

	var shape_bar := HFlowContainer.new()
	shape_bar.add_theme_constant_override("h_separation", 4)
	shape_bar.add_theme_constant_override("v_separation", 4)
	center_vbox.add_child(shape_bar)

	var shape_lbl := Label.new()
	shape_lbl.text = "Shape:"
	shape_bar.add_child(shape_lbl)

	for sh: String in DEF_SCRIPT.ALL_VARIANTS:
		var sbtn := Button.new()
		sbtn.text = sh.replace("_", " ").capitalize()
		sbtn.pressed.connect(func() -> void:
			_preview_shape = sh
			_refresh_preview()
		)
		shape_bar.add_child(sbtn)

	_viewport_container = SubViewportContainer.new()
	_viewport_container.stretch = true
	_viewport_container.custom_minimum_size = Vector2(200, 180)
	_viewport_container.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_viewport_container.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_viewport_container.gui_input.connect(_on_viewport_input)
	center_vbox.add_child(_viewport_container)

	_viewport = SubViewport.new()
	_viewport.own_world_3d = true
	_viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	_viewport_container.add_child(_viewport)

	var env := WorldEnvironment.new()
	var env_res := Environment.new()
	env_res.background_mode = Environment.BG_COLOR
	env_res.background_color = Color(0.14, 0.15, 0.19, 1.0)
	env_res.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env_res.ambient_light_color = Color(0.75, 0.75, 0.8, 1.0)
	env_res.ambient_light_energy = 0.85
	env.environment = env_res
	_viewport.add_child(env)

	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-48.0, 35.0, 0.0)
	sun.light_energy = 1.1
	_viewport.add_child(sun)

	_camera_pivot = Node3D.new()
	_viewport.add_child(_camera_pivot)

	_camera = Camera3D.new()
	_camera.position = Vector3(0.0, 0.0, _orbit_dist)
	_camera_pivot.add_child(_camera)
	_update_orbit_transform()

	_preview_root = Node3D.new()
	_viewport.add_child(_preview_root)

	_face_highlight = MeshInstance3D.new()
	var hl_mesh := QuadMesh.new()
	hl_mesh.size = Vector2(1.02, 1.02)
	var hl_mat := StandardMaterial3D.new()
	hl_mat.albedo_color = Color(1.0, 0.85, 0.2, 0.28)
	hl_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	hl_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	hl_mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	hl_mesh.material = hl_mat
	_face_highlight.mesh = hl_mesh
	_viewport.add_child(_face_highlight)

	# Face selector bar (wraps cleanly on smaller screens)
	var face_bar := HFlowContainer.new()
	face_bar.add_theme_constant_override("h_separation", 4)
	face_bar.add_theme_constant_override("v_separation", 4)
	center_vbox.add_child(face_bar)

	var flbl := Label.new()
	flbl.text = "Face:"
	face_bar.add_child(flbl)

	for fk: String in DEF_SCRIPT.FACE_KEYS:
		var fbtn := Button.new()
		fbtn.text = fk.to_upper()
		fbtn.toggle_mode = true
		fbtn.pressed.connect(func() -> void:
			_select_face(fk)
		)
		face_bar.add_child(fbtn)
		_face_buttons[fk] = fbtn

	_face_info_label = Label.new()
	_face_info_label.custom_minimum_size = Vector2(120, 0)
	face_bar.add_child(_face_info_label)

	var rot_btn := Button.new()
	rot_btn.text = "Rotate UV +90"
	rot_btn.pressed.connect(_on_rotate_face_pressed)
	face_bar.add_child(rot_btn)

	var all_btn := Button.new()
	all_btn.text = "Apply All"
	all_btn.pressed.connect(_on_apply_all_faces_pressed)
	face_bar.add_child(all_btn)

	_face_tint_cb = CheckBox.new()
	_face_tint_cb.text = "Tint Face"
	_face_tint_cb.tooltip_text = "When Colorbase is enabled, whether this face is tinted by palette swatches."
	_face_tint_cb.toggled.connect(func(on: bool) -> void:
		if _current != null:
			_current.call("set_face_tinted", _selected_face, on)
			_select_face(_selected_face)
			_refresh_preview()
	)
	face_bar.add_child(_face_tint_cb)

	# CBM live neighbor test bar
	_cbm_preview_bar = HFlowContainer.new()
	_cbm_preview_bar.add_theme_constant_override("h_separation", 4)
	_cbm_preview_bar.add_theme_constant_override("v_separation", 4)
	center_vbox.add_child(_cbm_preview_bar)
	_rebuild_cbm_preview_bar()

	# --- RIGHT COLUMN: Inspector & Texture Picker ---
	var right_panel := PanelContainer.new()
	right_panel.custom_minimum_size = Vector2(300, 0)
	hbox.add_child(right_panel)

	var right_vbox := VBoxContainer.new()
	right_vbox.add_theme_constant_override("separation", 6)
	right_panel.add_child(right_vbox)

	var prop_lbl := Label.new()
	prop_lbl.text = "BLOCK PROPERTIES"
	prop_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	right_vbox.add_child(prop_lbl)

	var right_scroll := ScrollContainer.new()
	right_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	right_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	right_vbox.add_child(right_scroll)

	var prop_vbox := VBoxContainer.new()
	prop_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	prop_vbox.add_theme_constant_override("separation", 6)
	right_scroll.add_child(prop_vbox)

	var form := GridContainer.new()
	form.columns = 2
	form.add_theme_constant_override("h_separation", 6)
	form.add_theme_constant_override("v_separation", 4)
	prop_vbox.add_child(form)

	_add_form_label(form, "Name")
	_name_edit = LineEdit.new()
	_name_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_name_edit.text_changed.connect(func(txt: String) -> void:
		if _current != null:
			_current.display_name = txt
	)
	form.add_child(_name_edit)

	_add_form_label(form, "Storage")
	_layer_opt = OptionButton.new()
	_layer_opt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_layer_opt.add_item("Built-in Game (res://)", 0)
	_layer_opt.set_item_metadata(0, "builtin")
	_layer_opt.add_item("User Pack (user://)", 1)
	_layer_opt.set_item_metadata(1, "user")
	_layer_opt.item_selected.connect(func(idx: int) -> void:
		if _current != null:
			_current.set("source_layer", String(_layer_opt.get_item_metadata(idx)))
	)
	form.add_child(_layer_opt)

	_add_form_label(form, "Material")
	_material_opt = OptionButton.new()
	_material_opt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_populate_materials()
	_material_opt.item_selected.connect(func(idx: int) -> void:
		if _current != null:
			_current.material_id = String(_material_opt.get_item_metadata(idx))
	)
	form.add_child(_material_opt)

	_add_form_label(form, "Directional")
	_dir_opt = OptionButton.new()
	_dir_opt.add_item("None", 0)
	_dir_opt.set_item_metadata(0, DEF_SCRIPT.DIR_NONE)
	_dir_opt.add_item("Cardinal (4-way)", 1)
	_dir_opt.set_item_metadata(1, DEF_SCRIPT.DIR_CARDINAL)
	_dir_opt.add_item("Facing (6-way)", 2)
	_dir_opt.set_item_metadata(2, DEF_SCRIPT.DIR_FACING)
	_dir_opt.add_item("Pillar (3-axis)", 3)
	_dir_opt.set_item_metadata(3, DEF_SCRIPT.DIR_PILLAR)
	_dir_opt.item_selected.connect(func(idx: int) -> void:
		if _current != null:
			_current.directional_kind = int(_dir_opt.get_item_metadata(idx))
	)
	form.add_child(_dir_opt)

	_add_form_label(form, "Alpha Cutout")
	_transparent_cb = CheckBox.new()
	_transparent_cb.text = "Transparent (Bars/Grates)"
	_transparent_cb.toggled.connect(func(on: bool) -> void:
		if _current != null:
			_current.transparent = on
			_refresh_preview()
	)
	form.add_child(_transparent_cb)

	_add_form_label(form, "Colorbase")
	_colorbase_cb = CheckBox.new()
	_colorbase_cb.text = "Tintable (Palette Swatches)"
	_colorbase_cb.toggled.connect(func(on: bool) -> void:
		if _current != null:
			_current.set("is_colorbase", on)
			if _face_tint_cb != null:
				_face_tint_cb.disabled = not on
			_refresh_preview()
	)
	form.add_child(_colorbase_cb)

	_add_form_label(form, "Specular")
	_specular_spin = SpinBox.new()
	_specular_spin.min_value = 0.0
	_specular_spin.max_value = 1.0
	_specular_spin.step = 0.05
	_specular_spin.tooltip_text = "0 = no specular highlight, 0.5 = default, 1 = strong."
	_specular_spin.value_changed.connect(func(val: float) -> void:
		if _current != null:
			_current.set("metallic_specular", val)
			_refresh_preview()
	)
	form.add_child(_specular_spin)

	_add_form_label(form, "Roughness")
	_roughness_spin = SpinBox.new()
	_roughness_spin.min_value = 0.0
	_roughness_spin.max_value = 1.0
	_roughness_spin.step = 0.05
	_roughness_spin.tooltip_text = "0 = mirror glossy, 1 = fully matte."
	_roughness_spin.value_changed.connect(func(val: float) -> void:
		if _current != null:
			_current.set("roughness", val)
			_refresh_preview()
	)
	form.add_child(_roughness_spin)

	_add_form_label(form, "Metallic")
	_metallic_spin = SpinBox.new()
	_metallic_spin.min_value = 0.0
	_metallic_spin.max_value = 1.0
	_metallic_spin.step = 0.05
	_metallic_spin.value_changed.connect(func(val: float) -> void:
		if _current != null:
			_current.set("metallic", val)
			_refresh_preview()
	)
	form.add_child(_metallic_spin)

	_add_form_label(form, "Unshaded")
	_unshaded_cb = CheckBox.new()
	_unshaded_cb.text = "Disable Lighting / Specular"
	_unshaded_cb.toggled.connect(func(on: bool) -> void:
		if _current != null:
			_current.set("unshaded", on)
			_refresh_preview()
	)
	form.add_child(_unshaded_cb)

	_add_form_label(form, "Light Level")
	_light_level_spin = SpinBox.new()
	_light_level_spin.min_value = 0
	_light_level_spin.max_value = 15
	_light_level_spin.step = 1
	_light_level_spin.rounded = true
	_light_level_spin.tooltip_text = "Voxel block-light emission radius (0 = none, 15 = max)."
	_light_level_spin.value_changed.connect(func(val: float) -> void:
		if _current != null:
			_current.set("light_level", clampi(int(val), 0, 15))
			_refresh_preview()
	)
	form.add_child(_light_level_spin)

	_add_form_label(form, "Light Color")
	_light_color_btn = ColorPickerButton.new()
	_light_color_btn.edit_alpha = false
	_light_color_btn.custom_minimum_size = Vector2(0, 26)
	_light_color_btn.color_changed.connect(func(col: Color) -> void:
		if _current != null:
			_current.set("light_color", col)
			_refresh_preview()
	)
	form.add_child(_light_color_btn)

	_add_form_label(form, "Self-Lit Glow")
	_self_lit_cb = CheckBox.new()
	_self_lit_cb.text = "Emissive Surface (Glows in Dark)"
	_self_lit_cb.toggled.connect(func(on: bool) -> void:
		if _current != null:
			_current.set("self_lit", on)
			_refresh_preview()
	)
	form.add_child(_self_lit_cb)

	_add_form_label(form, "CTM")
	_ctm_enabled_cb = CheckBox.new()
	_ctm_enabled_cb.text = "Connected Texture (CTM)"
	_ctm_enabled_cb.toggled.connect(func(on: bool) -> void:
		if _current != null:
			_current.set("ctm_enabled", on)
			_update_ctm_options_visibility()
			_refresh_preview()
	)
	form.add_child(_ctm_enabled_cb)

	_add_form_label(form, "CTM Source")
	_ctm_source_row = HBoxContainer.new()
	_ctm_source_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_ctm_source_label = Label.new()
	_ctm_source_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_ctm_source_label.clip_text = true
	_ctm_source_row.add_child(_ctm_source_label)
	var use_face_btn := Button.new()
	use_face_btn.text = "Use Face"
	use_face_btn.tooltip_text = "Set CTM source texture to the currently selected face's texture."
	use_face_btn.pressed.connect(func() -> void:
		if _current != null:
			var ftex := String(_current.call("get_face_texture", _selected_face))
			_current.set("ctm_source_texture", ftex)
			_update_ctm_options_visibility()
			_refresh_preview()
	)
	_ctm_source_row.add_child(use_face_btn)
	form.add_child(_ctm_source_row)

	_add_form_label(form, "CTM Group")
	_ctm_group_edit = LineEdit.new()
	_ctm_group_edit.placeholder_text = "(default: block slug)"
	_ctm_group_edit.text_changed.connect(func(txt: String) -> void:
		if _current != null:
			_current.set("ctm_group", txt)
	)
	form.add_child(_ctm_group_edit)

	_add_form_label(form, "CBM Type")
	_cbm_opt = OptionButton.new()
	for i in DEF_SCRIPT.CBM_KINDS.size():
		var ck: String = DEF_SCRIPT.CBM_KINDS[i]
		_cbm_opt.add_item(ck.replace("_", " ").capitalize(), i)
		_cbm_opt.set_item_metadata(i, ck)
	_cbm_opt.item_selected.connect(func(idx: int) -> void:
		if _current != null:
			_current.cbm_kind = String(_cbm_opt.get_item_metadata(idx))
			_update_fence_options_visibility()
			_rebuild_cbm_preview_bar()
			_refresh_preview()
	)
	form.add_child(_cbm_opt)

	_add_form_label(form, "CBM Group")
	_cbm_group_edit = LineEdit.new()
	_cbm_group_edit.placeholder_text = "(default: block slug)"
	_cbm_group_edit.text_changed.connect(func(txt: String) -> void:
		if _current != null:
			_current.cbm_group = txt
	)
	form.add_child(_cbm_group_edit)

	_connect_non_group_cb = CheckBox.new()
	_connect_non_group_cb.text = "Connect to Non-Group Solid Blocks"
	_connect_non_group_cb.visible = false
	_connect_non_group_cb.toggled.connect(func(on: bool) -> void:
		if _current != null:
			_current.set("cbm_connect_non_group", on)
	)
	prop_vbox.add_child(_connect_non_group_cb)

	_post_rules_box = VBoxContainer.new()
	_post_rules_box.visible = false
	prop_vbox.add_child(_post_rules_box)

	var spacing_row := HBoxContainer.new()
	_post_rules_box.add_child(spacing_row)
	var spacing_lbl := Label.new()
	spacing_lbl.text = "Max Postless Span:"
	spacing_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	spacing_row.add_child(spacing_lbl)
	_post_spacing_spin = SpinBox.new()
	_post_spacing_spin.min_value = 0
	_post_spacing_spin.max_value = 32
	_post_spacing_spin.step = 1
	_post_spacing_spin.tooltip_text = "How many postless straight segments between posts (0 = always post on fences, low post on straight walls)."
	_post_spacing_spin.value_changed.connect(func(val: float) -> void:
		if _current != null:
			_current.set("cbm_post_spacing", int(val))
			_refresh_preview()
	)
	spacing_row.add_child(_post_spacing_spin)

	_post_on_above_cb = CheckBox.new()
	_post_on_above_cb.text = "Post if Non-Group Block Above"
	_post_on_above_cb.toggled.connect(func(on: bool) -> void:
		if _current != null:
			_current.set("cbm_post_on_above", on)
			_refresh_preview()
	)
	_post_rules_box.add_child(_post_on_above_cb)

	_post_on_below_cb = CheckBox.new()
	_post_on_below_cb.text = "Post if Non-Group Block Below"
	_post_on_below_cb.toggled.connect(func(on: bool) -> void:
		if _current != null:
			_current.set("cbm_post_on_below", on)
			_refresh_preview()
	)
	_post_rules_box.add_child(_post_on_below_cb)

	_post_on_neighbor_cb = CheckBox.new()
	_post_on_neighbor_cb.text = "Post if Non-Group Block Beside"
	_post_on_neighbor_cb.toggled.connect(func(on: bool) -> void:
		if _current != null:
			_current.set("cbm_post_on_neighbor", on)
			_refresh_preview()
	)
	_post_rules_box.add_child(_post_on_neighbor_cb)

	var var_lbl := Label.new()
	var_lbl.text = "Enabled Variants:"
	prop_vbox.add_child(var_lbl)

	var var_grid := GridContainer.new()
	var_grid.columns = 2
	prop_vbox.add_child(var_grid)

	for vname: String in DEF_SCRIPT.ALL_VARIANTS:
		var cb := CheckBox.new()
		cb.text = vname.replace("_", " ").capitalize()
		cb.toggled.connect(func(on: bool) -> void:
			if _current != null:
				_current.set_variant_enabled(vname, on)
		)
		var_grid.add_child(cb)
		_variant_checks[vname] = cb

	var tex_lbl := Label.new()
	tex_lbl.text = "Face Texture:"
	prop_vbox.add_child(tex_lbl)

	_tex_search = LineEdit.new()
	_tex_search.placeholder_text = "Search textures..."
	_tex_search.text_changed.connect(func(_t: String) -> void:
		_populate_texture_grid()
	)
	prop_vbox.add_child(_tex_search)

	var tex_scroll := ScrollContainer.new()
	tex_scroll.custom_minimum_size = Vector2(0, 180)
	tex_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	prop_vbox.add_child(tex_scroll)

	_tex_grid = GridContainer.new()
	_tex_grid.columns = 4
	_tex_grid.add_theme_constant_override("h_separation", 4)
	_tex_grid.add_theme_constant_override("v_separation", 4)
	tex_scroll.add_child(_tex_grid)
	_populate_texture_grid()

	var save_btn := Button.new()
	save_btn.text = "Save Custom Block"
	save_btn.pressed.connect(_on_save_pressed)
	right_vbox.add_child(save_btn)

	_status_label = Label.new()
	_status_label.text = ""
	right_vbox.add_child(_status_label)

	_build_materials_workspace(root_vbox)


func _add_form_label(grid: GridContainer, text: String) -> void:
	var lbl := Label.new()
	lbl.text = text
	grid.add_child(lbl)


func _populate_materials() -> void:
	_material_opt.clear()
	BLOCK_MATERIALS.reload()
	var file := FileAccess.open(BLOCK_MATERIALS.DATA_PATH, FileAccess.READ)
	if file == null:
		_material_opt.add_item("Concrete", 0)
		_material_opt.set_item_metadata(0, "concrete")
		return
	var parsed: Variant = JSON.parse_string(file.get_as_text())
	file.close()
	if parsed is Dictionary:
		var mats: Variant = (parsed as Dictionary).get("materials", [])
		if mats is Array:
			var idx := 0
			for m: Variant in mats:
				if m is Dictionary:
					var md := m as Dictionary
					_material_opt.add_item(String(md.get("label", "Unknown")), idx)
					_material_opt.set_item_metadata(idx, String(md.get("id", "concrete")))
					idx += 1


func _scan_textures() -> void:
	_all_textures.clear()
	for folder in [BLOCKS_TEX_DIR, AUTOBLOCKS_DIR, CONNECTING_BLOCKS_TEX_DIR, CTM_TEXTURES_DIR, CUSTOM_TEXTURES_DIR]:
		if not DirAccess.dir_exists_absolute(folder):
			continue
		for file_name: String in DirAccess.get_files_at(folder):
			if not file_name.to_lower().ends_with(".png"):
				continue
			var path: String = folder.path_join(file_name)
			var tex := MESH_BUILDER.load_texture(path, _texture_cache)
			if tex != null:
				_all_textures.append({
					"name": file_name.get_basename(),
					"path": path,
					"texture": tex,
				})


func _populate_texture_grid() -> void:
	for child: Node in _tex_grid.get_children():
		child.queue_free()
	var query := _tex_search.text.strip_edges().to_lower() if _tex_search != null else ""

	for entry: Dictionary in _all_textures:
		var tname := String(entry["name"])
		if not query.is_empty() and not (query in tname.to_lower()):
			continue
		var btn := Button.new()
		btn.custom_minimum_size = Vector2(48, 48)
		btn.icon = entry["texture"] as Texture2D
		btn.expand_icon = true
		btn.tooltip_text = tname
		var path := String(entry["path"])
		btn.pressed.connect(func() -> void:
			if _current != null:
				_current.set_face(_selected_face, path, _current.get_face_rot(_selected_face))
				_select_face(_selected_face)
				_refresh_preview()
		)
		_tex_grid.add_child(btn)


func _reload_blocks() -> void:
	_block_list.clear()
	var reg := get_node_or_null("/root/CustomBlockRegistry")
	if reg != null:
		_defs = reg.call("list_definitions")
	else:
		_defs = []

	for i in _defs.size():
		var layer_tag := "[User] " if String(_defs[i].get("source_layer")) == "user" else "[Built-in] "
		_block_list.add_item(layer_tag + String(_defs[i].get("display_name")))

	if not _defs.is_empty():
		_block_list.select(0)
		_load_definition(_defs[0].call("duplicate_def"))
	else:
		_on_new_pressed()


func _load_definition(def: RefCounted) -> void:
	_current = def
	_name_edit.text = String(def.get("display_name"))
	_cbm_group_edit.text = String(def.get("cbm_group"))
	_transparent_cb.button_pressed = bool(def.get("transparent"))
	_colorbase_cb.button_pressed = bool(def.get("is_colorbase"))
	if _face_tint_cb != null:
		_face_tint_cb.disabled = not bool(def.get("is_colorbase"))
	if _specular_spin != null:
		_specular_spin.set_value_no_signal(float(def.get("metallic_specular")))
	if _roughness_spin != null:
		_roughness_spin.set_value_no_signal(float(def.get("roughness")))
	if _metallic_spin != null:
		_metallic_spin.set_value_no_signal(float(def.get("metallic")))
	if _unshaded_cb != null:
		_unshaded_cb.set_pressed_no_signal(bool(def.get("unshaded")))
	if _light_level_spin != null:
		_light_level_spin.set_value_no_signal(int(def.get("light_level")))
	if _light_color_btn != null:
		var lc_v: Variant = def.get("light_color")
		_light_color_btn.color = lc_v as Color if lc_v is Color else Color(1.0, 0.92, 0.78, 1.0)
	if _self_lit_cb != null:
		_self_lit_cb.set_pressed_no_signal(bool(def.get("self_lit")))
	if _ctm_enabled_cb != null:
		_ctm_enabled_cb.set_pressed_no_signal(bool(def.get("ctm_enabled")))
	if _ctm_group_edit != null:
		_ctm_group_edit.text = String(def.get("ctm_group"))
	_update_ctm_options_visibility()

	var layer := String(def.get("source_layer"))
	for i in _layer_opt.item_count:
		if String(_layer_opt.get_item_metadata(i)) == layer:
			_layer_opt.select(i)
			break
	if _promote_btn != null:
		_promote_btn.visible = (layer == "user")

	var mat_id := String(def.get("material_id"))
	for i in _material_opt.item_count:
		if String(_material_opt.get_item_metadata(i)) == mat_id:
			_material_opt.select(i)
			break

	var dkind := int(def.get("directional_kind"))
	for i in _dir_opt.item_count:
		if int(_dir_opt.get_item_metadata(i)) == dkind:
			_dir_opt.select(i)
			break

	var ckind := String(def.get("cbm_kind"))
	for i in _cbm_opt.item_count:
		if String(_cbm_opt.get_item_metadata(i)) == ckind:
			_cbm_opt.select(i)
			break

	_connect_non_group_cb.set_pressed_no_signal(bool(def.get("cbm_connect_non_group")))
	_post_spacing_spin.set_value_no_signal(int(def.get("cbm_post_spacing")))
	_post_on_above_cb.set_pressed_no_signal(bool(def.get("cbm_post_on_above")))
	_post_on_below_cb.set_pressed_no_signal(bool(def.get("cbm_post_on_below")))
	_post_on_neighbor_cb.set_pressed_no_signal(bool(def.get("cbm_post_on_neighbor")))
	_update_fence_options_visibility()

	for vname: String in _variant_checks:
		var cb := _variant_checks[vname] as CheckBox
		cb.button_pressed = bool(def.call("has_variant", vname))

	_select_face(_selected_face)
	_rebuild_cbm_preview_bar()
	_refresh_preview()


func _select_face(face_key: String) -> void:
	_selected_face = face_key
	for fk: String in _face_buttons:
		(_face_buttons[fk] as Button).set_pressed_no_signal(fk == face_key)

	if _current != null:
		var tname: String = String(_current.call("get_face_texture", face_key)).get_file().get_basename()
		var rot: int = int(_current.call("get_face_rot", face_key))
		var ftint: bool = bool(_current.call("is_face_tinted", face_key))
		_face_info_label.text = "%s (%d°)" % [tname, rot]
		if _face_tint_cb != null:
			_face_tint_cb.set_pressed_no_signal(ftint)

	var n: Vector3 = MESH_BUILDER.FACE_NORMALS.get(face_key, Vector3.BACK)
	_face_highlight.position = n * 0.51
	_face_highlight.basis = Basis.looking_at(-n, Vector3.RIGHT if absf(n.y) > 0.9 else Vector3.UP)


func _rebuild_cbm_preview_bar() -> void:
	for child: Node in _cbm_preview_bar.get_children():
		child.queue_free()

	if _current == null or _current.cbm_kind == "none":
		_cbm_preview_bar.visible = false
		return

	_cbm_preview_bar.visible = true
	var lbl := Label.new()
	lbl.text = "CBM Test:"
	_cbm_preview_bar.add_child(lbl)

	if _current.cbm_kind == "stairs_connect":
		for mode_name: String in ["straight", "inner_left", "inner_right", "outer_left", "outer_right"]:
			var b := Button.new()
			b.text = mode_name.replace("_", " ").capitalize()
			b.pressed.connect(func() -> void:
				_cbm_stair_preview_mode = mode_name
				_refresh_preview()
			)
			_cbm_preview_bar.add_child(b)
	else:
		var dirs: Array[String] = ["+x", "-x", "+z", "-z", "+y"]
		if _current.cbm_kind in ["fence", "wall"]:
			dirs.append("-y")
			dirs.append("side_other")
		for dir_key: String in dirs:
			var cb := CheckBox.new()
			cb.text = "Side Non-Group" if dir_key == "side_other" else dir_key.to_upper()
			cb.button_pressed = bool(_cbm_preview_neighbors.get(dir_key, false))
			cb.toggled.connect(func(on: bool) -> void:
				_cbm_preview_neighbors[dir_key] = on
				_refresh_preview()
			)
			_cbm_preview_bar.add_child(cb)


func _update_ctm_options_visibility() -> void:
	var ctm_on := bool(_current.get("ctm_enabled")) if _current != null else false
	if _ctm_source_row != null:
		_ctm_source_row.visible = ctm_on
	if _ctm_group_edit != null:
		_ctm_group_edit.visible = ctm_on
	if _ctm_source_label != null and _current != null:
		var src := String(_current.call("effective_ctm_source"))
		_ctm_source_label.text = src.get_file().get_basename() if not src.is_empty() else "(none)"
		_ctm_source_label.tooltip_text = src


func _update_fence_options_visibility() -> void:
	var ckind := String(_current.get("cbm_kind")) if _current != null else "none"
	if _connect_non_group_cb != null:
		_connect_non_group_cb.visible = ckind in ["fence", "wall", "bar_connect"]
	if _post_rules_box != null:
		_post_rules_box.visible = ckind in ["fence", "wall"]


func _refresh_preview() -> void:
	for child: Node in _preview_root.get_children():
		child.queue_free()
	if _current == null:
		return

	var cbm_kind: String = String(_current.get("cbm_kind"))
	var cbm_active: bool = (
		(cbm_kind in ["fence", "wall", "bar_connect"] and _preview_shape in ["block", "bar"])
		or (cbm_kind == "stairs_connect" and _preview_shape == "stairs")
	)

	if cbm_active:
		var parts := MESH_BUILDER.build_cbm_parts(_current, _preview_shape, _current.cbm_kind, _texture_cache)
		if _current.cbm_kind == "stairs_connect":
			var mi := MeshInstance3D.new()
			mi.mesh = parts.get(_cbm_stair_preview_mode, parts.get("straight"))
			_preview_root.add_child(mi)
		else:
			var px := bool(_cbm_preview_neighbors.get("+x", false))
			var nx := bool(_cbm_preview_neighbors.get("-x", false))
			var pz := bool(_cbm_preview_neighbors.get("+z", false))
			var nz := bool(_cbm_preview_neighbors.get("-z", false))
			var py := bool(_cbm_preview_neighbors.get("+y", false))
			var ny_vert := bool(_cbm_preview_neighbors.get("-y", false))
			var side_other := bool(_cbm_preview_neighbors.get("side_other", false))
			var mask := (1 if px else 0) | (2 if nx else 0) | (4 if pz else 0) | (8 if nz else 0)
			var is_straight := (mask == 3 or mask == 12)
			var post_spacing := maxi(0, int(_current.get("cbm_post_spacing")))
			var cond_post := (
				(bool(_current.get("cbm_post_on_above")) and py)
				or (bool(_current.get("cbm_post_on_below")) and ny_vert)
				or (bool(_current.get("cbm_post_on_neighbor")) and side_other)
			)

			var fence_no_post := false
			if _current.cbm_kind == "fence":
				var has_post := (post_spacing <= 0) or (not is_straight) or cond_post
				fence_no_post = not has_post
				if has_post:
					_add_preview_mesh(parts.get("post"))
			elif _current.cbm_kind == "wall":
				var post_key := "post_tall" if ((not is_straight) or cond_post) else "post_low"
				_add_preview_mesh(parts.get(post_key))
			elif _current.cbm_kind == "bar_connect":
				if mask != 3 and mask != 12:
					_add_preview_mesh(parts.get("post"))

			var arm_prefix := "arm_no_post_" if (_current.cbm_kind == "fence" and fence_no_post) else "arm_"
			if px:
				_add_preview_mesh(parts.get(arm_prefix + "+x", parts.get("arm_+x")))
			if nx:
				_add_preview_mesh(parts.get(arm_prefix + "-x", parts.get("arm_-x")))
			if pz:
				_add_preview_mesh(parts.get(arm_prefix + "+z", parts.get("arm_+z")))
			if nz:
				_add_preview_mesh(parts.get(arm_prefix + "-z", parts.get("arm_-z")))
		return

	var sub := "center" if _preview_shape == "bar" else ("top" if _preview_shape in ["slab", "panel", "overlay"] else "normal")
	_add_preview_mesh(MESH_BUILDER.build_variant_mesh(_current, _preview_shape, sub, _texture_cache))


func _add_preview_mesh(mesh: Variant) -> void:
	if mesh is Mesh:
		var mi := MeshInstance3D.new()
		mi.mesh = mesh as Mesh
		_preview_root.add_child(mi)


func _on_viewport_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_LEFT:
			_orbiting = mb.pressed
			if mb.pressed and mb.double_click:
				_pick_face_at(mb.position)
		elif mb.button_index == MOUSE_BUTTON_RIGHT and mb.pressed:
			_pick_face_at(mb.position)
		elif mb.button_index == MOUSE_BUTTON_WHEEL_UP and mb.pressed:
			_orbit_dist = maxf(1.2, _orbit_dist - 0.2)
			_update_orbit_transform()
		elif mb.button_index == MOUSE_BUTTON_WHEEL_DOWN and mb.pressed:
			_orbit_dist = minf(6.0, _orbit_dist + 0.2)
			_update_orbit_transform()
	elif event is InputEventMouseMotion and _orbiting:
		var mm := event as InputEventMouseMotion
		_orbit_yaw -= mm.relative.x * 0.01
		_orbit_pitch = clampf(_orbit_pitch - mm.relative.y * 0.01, -1.35, 1.35)
		_update_orbit_transform()


func _pick_face_at(local_pos: Vector2) -> void:
	if _camera == null:
		return
	var origin := _camera.project_ray_origin(local_pos)
	var dir := _camera.project_ray_normal(local_pos)
	var hit: Variant = AABB(Vector3(-0.5, -0.5, -0.5), Vector3.ONE).intersects_ray(origin, dir)
	if hit == null:
		return
	var p := hit as Vector3
	var ax := absf(p.x)
	var ay := absf(p.y)
	var az := absf(p.z)
	if ax >= ay and ax >= az:
		_select_face("+x" if p.x >= 0.0 else "-x")
	elif ay >= ax and ay >= az:
		_select_face("+y" if p.y >= 0.0 else "-y")
	else:
		_select_face("+z" if p.z >= 0.0 else "-z")


func _update_orbit_transform() -> void:
	if _camera_pivot == null or _camera == null:
		return
	_camera_pivot.rotation = Vector3(_orbit_pitch, _orbit_yaw, 0.0)
	_camera.position = Vector3(0.0, 0.0, _orbit_dist)


func _on_block_selected(index: int) -> void:
	if index < 0 or index >= _defs.size():
		return
	_load_definition(_defs[index].call("duplicate_def"))


func _on_rotate_face_pressed() -> void:
	if _current == null:
		return
	var cur_rot: int = int(_current.call("get_face_rot", _selected_face))
	_current.call("set_face", _selected_face, _current.call("get_face_texture", _selected_face), (cur_rot + 90) % 360)
	_select_face(_selected_face)
	_refresh_preview()


func _on_apply_all_faces_pressed() -> void:
	if _current == null:
		return
	_current.set_all_faces(_current.get_face_texture(_selected_face), _current.get_face_rot(_selected_face))
	_select_face(_selected_face)
	_refresh_preview()


func _on_new_pressed() -> void:
	var def := DEF_SCRIPT.new()
	def.display_name = "Custom Block %d" % (_defs.size() + 1)
	def.slug = DEF_SCRIPT.sanitize_slug(def.display_name)
	_load_definition(def)
	_status_label.text = "New unsaved block"


func _on_duplicate_pressed() -> void:
	if _current == null:
		return
	var copy: RefCounted = _current.call("duplicate_def")
	(copy.get("variant_ids") as Dictionary).clear()
	var new_name: String = String(copy.get("display_name")) + " Copy"
	copy.set("display_name", new_name)
	copy.set("slug", DEF_SCRIPT.sanitize_slug(new_name))
	_load_definition(copy)
	_status_label.text = "Duplicated (unsaved)"


func _on_delete_pressed() -> void:
	if _current == null or _current.slug.is_empty():
		return
	var reg := get_node_or_null("/root/CustomBlockRegistry")
	if reg != null:
		reg.call("delete_definition", _current.slug)
	_reload_blocks()
	_status_label.text = "Deleted block"


func _on_save_pressed() -> void:
	if _current == null:
		return
	var slug := String(_current.get("slug"))
	var disp := String(_current.get("display_name"))
	if slug.is_empty():
		_current.set("slug", DEF_SCRIPT.sanitize_slug(disp))
	var reg := get_node_or_null("/root/CustomBlockRegistry")
	if reg == null:
		_status_label.text = "Registry unavailable"
		return
	var layer := String(_current.get("source_layer"))
	_migrate_auto_ctm_texture(_current)
	var err := int(reg.call("save_definition", _current, layer))
	if err == OK:
		_status_label.text = "Saved (%s): %s" % [layer, disp]
		_reload_blocks()
	else:
		_status_label.text = "Save failed (%d)" % err


func _migrate_auto_ctm_texture(def: RefCounted) -> void:
	if def == null or not bool(def.get("ctm_enabled")):
		return
	var src := String(def.get("ctm_source_texture"))
	if not src.begins_with(CTM_TEXTURES_DIR):
		return
	var file_name := src.get_file()
	if file_name.is_empty():
		return
	var dst := CONNECTING_BLOCKS_TEX_DIR.path_join(file_name)
	var err := DirAccess.make_dir_recursive_absolute(CONNECTING_BLOCKS_TEX_DIR)
	if err != OK and err != ERR_ALREADY_EXISTS:
		return
	if FileAccess.file_exists(src) and not FileAccess.file_exists(dst):
		var move_err := DirAccess.rename_absolute(
			ProjectSettings.globalize_path(src),
			ProjectSettings.globalize_path(dst)
		)
		if move_err != OK:
			return
		var src_imp := src + ".import"
		var dst_imp := dst + ".import"
		if FileAccess.file_exists(src_imp):
			DirAccess.rename_absolute(
				ProjectSettings.globalize_path(src_imp),
				ProjectSettings.globalize_path(dst_imp)
			)
	def.set("ctm_source_texture", dst)
	for fk: String in DEF_SCRIPT.FACE_KEYS:
		if String(def.call("get_face_texture", fk)) == src:
			def.call("set_face", fk, dst, int(def.call("get_face_rot", fk)))


func _on_promote_pressed() -> void:
	if _current == null:
		return
	var reg := get_node_or_null("/root/CustomBlockRegistry")
	if reg == null:
		return
	var slug := String(_current.get("slug"))
	var err := int(reg.call("promote_to_builtin", slug))
	if err == OK:
		_status_label.text = "Moved to res://resources/custom_blocks/"
		_reload_blocks()
	else:
		_status_label.text = "Promote failed (%d)" % err


func _switch_mode(mode: String) -> void:
	var is_blocks := (mode == "blocks")
	_blocks_workspace.visible = is_blocks
	_materials_workspace.visible = not is_blocks
	_mode_blocks_btn.set_pressed_no_signal(is_blocks)
	_mode_materials_btn.set_pressed_no_signal(not is_blocks)
	if not is_blocks:
		_reload_materials_list()


func _build_materials_workspace(parent: VBoxContainer) -> void:
	_materials_workspace = HBoxContainer.new()
	_materials_workspace.visible = false
	_materials_workspace.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_materials_workspace.add_theme_constant_override("separation", 10)
	parent.add_child(_materials_workspace)

	var left := PanelContainer.new()
	left.custom_minimum_size = Vector2(220, 0)
	_materials_workspace.add_child(left)

	var lv := VBoxContainer.new()
	lv.add_theme_constant_override("separation", 6)
	left.add_child(lv)

	var ltitle := Label.new()
	ltitle.text = "MATERIALS"
	ltitle.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	lv.add_child(ltitle)

	_mat_list = ItemList.new()
	_mat_list.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_mat_list.item_selected.connect(func(idx: int) -> void:
		if idx >= 0 and idx < _mat_entries.size():
			_load_material_def(_mat_entries[idx] as Dictionary)
	)
	lv.add_child(_mat_list)

	var mbtns := HFlowContainer.new()
	mbtns.add_theme_constant_override("h_separation", 4)
	mbtns.add_theme_constant_override("v_separation", 4)
	lv.add_child(mbtns)

	var new_m := Button.new()
	new_m.text = "New Material"
	new_m.pressed.connect(_on_new_material_pressed)
	mbtns.add_child(new_m)

	var del_m := Button.new()
	del_m.text = "Delete"
	del_m.pressed.connect(_on_delete_material_pressed)
	mbtns.add_child(del_m)

	var right := PanelContainer.new()
	right.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_materials_workspace.add_child(right)

	var rv := VBoxContainer.new()
	rv.add_theme_constant_override("separation", 8)
	right.add_child(rv)

	var rtitle := Label.new()
	rtitle.text = "MATERIAL PROPERTIES (res://resources/block_materials.json)"
	rv.add_child(rtitle)

	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	rv.add_child(scroll)

	var form := GridContainer.new()
	form.columns = 2
	form.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	form.add_theme_constant_override("h_separation", 10)
	form.add_theme_constant_override("v_separation", 6)
	scroll.add_child(form)

	_add_form_label(form, "ID (lowercase)")
	_mat_id_edit = LineEdit.new()
	_mat_id_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	form.add_child(_mat_id_edit)

	_add_form_label(form, "Display Label")
	_mat_label_edit = LineEdit.new()
	_mat_label_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	form.add_child(_mat_label_edit)

	_add_form_label(form, "Prefixes (comma-separated)")
	_mat_prefixes_edit = LineEdit.new()
	_mat_prefixes_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	form.add_child(_mat_prefixes_edit)

	_add_form_label(form, "Anchored")
	_mat_anchored_cb = CheckBox.new()
	_mat_anchored_cb.text = "Never unsupported (Bedrock-like)"
	form.add_child(_mat_anchored_cb)

	var prop_specs := [
		["base_stability", "Base Stability (0..1)", 0.0, 1.0, 0.05],
		["stability_reach", "Stability Reach (blocks)", 0.0, 255.0, 1.0],
		["base_durability", "Base Durability (0..1)", 0.0, 1.0, 0.05],
		["base_weight", "Base Weight (concrete=1)", 0.0, 10.0, 0.05],
		["buoyancy", "Buoyancy (0..1)", 0.0, 1.0, 0.05],
		["base_path_cost", "Base Path Cost", 0.1, 10.0, 0.1],
		["flammability", "Flammability (0..1)", 0.0, 1.0, 0.05],
	]
	for spec: Array in prop_specs:
		var key := String(spec[0])
		_add_form_label(form, String(spec[1]))
		var spin := SpinBox.new()
		spin.min_value = float(spec[2])
		spin.max_value = float(spec[3])
		spin.step = float(spec[4])
		spin.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		form.add_child(spin)
		_mat_spins[key] = spin

	var save_m := Button.new()
	save_m.text = "Save Material"
	save_m.pressed.connect(_on_save_material_pressed)
	rv.add_child(save_m)

	_mat_status_label = Label.new()
	rv.add_child(_mat_status_label)


func _reload_materials_list() -> void:
	_mat_list.clear()
	_mat_entries = BLOCK_MATERIALS.all_materials()
	for entry: Variant in _mat_entries:
		if entry is Dictionary:
			var d := entry as Dictionary
			_mat_list.add_item("%s (%s)" % [String(d.get("label", "")), String(d.get("id", ""))])
	if not _mat_entries.is_empty():
		_mat_list.select(0)
		_load_material_def(_mat_entries[0] as Dictionary)


func _load_material_def(d: Dictionary) -> void:
	_mat_id_edit.text = String(d.get("id", ""))
	_mat_label_edit.text = String(d.get("label", ""))
	var prefixes: Variant = d.get("prefixes", [])
	var p_arr: PackedStringArray = PackedStringArray()
	if prefixes is Array:
		for p: Variant in (prefixes as Array):
			p_arr.append(String(p))
	_mat_prefixes_edit.text = ", ".join(p_arr)
	_mat_anchored_cb.button_pressed = bool(d.get("anchored", false))

	var props: Dictionary = d.get("properties", {}) as Dictionary
	for key: String in _mat_spins:
		var spin := _mat_spins[key] as SpinBox
		spin.value = float(props.get(key, 0.0))


func _on_new_material_pressed() -> void:
	_load_material_def({
		"id": "new_material",
		"label": "New Material",
		"prefixes": ["new_material"],
		"anchored": false,
		"properties": {
			"base_stability": 0.5,
			"stability_reach": 4,
			"base_durability": 0.5,
			"base_weight": 1.0,
			"buoyancy": 0.0,
			"base_path_cost": 1.0,
			"flammability": 0.0,
		},
	})
	_mat_status_label.text = "New unsaved material"


func _on_delete_material_pressed() -> void:
	var mat_id := _mat_id_edit.text.strip_edges().to_lower()
	if mat_id.is_empty():
		return
	var err := BLOCK_MATERIALS.delete_material(mat_id)
	if err == OK:
		_mat_status_label.text = "Deleted: " + mat_id
		_reload_materials_list()
		_populate_materials()
	else:
		_mat_status_label.text = "Delete failed (%d)" % err


func _on_save_material_pressed() -> void:
	var mat_id := _mat_id_edit.text.strip_edges().to_lower()
	if mat_id.is_empty():
		_mat_status_label.text = "Material ID is required"
		return
	var label := _mat_label_edit.text.strip_edges()
	if label.is_empty():
		label = mat_id.capitalize()

	var prefixes: Array[String] = []
	for part: String in _mat_prefixes_edit.text.split(","):
		var clean := part.strip_edges().to_lower()
		if not clean.is_empty() and not prefixes.has(clean):
			prefixes.append(clean)
	if prefixes.is_empty():
		prefixes.append(mat_id)

	var props: Dictionary = {}
	for key: String in _mat_spins:
		var spin := _mat_spins[key] as SpinBox
		if key == "stability_reach":
			props[key] = int(round(spin.value))
		else:
			props[key] = spin.value

	var def_dict := {
		"id": mat_id,
		"label": label,
		"prefixes": prefixes,
		"properties": props,
	}
	if _mat_anchored_cb.button_pressed:
		def_dict["anchored"] = true

	var err := BLOCK_MATERIALS.save_material(def_dict)
	if err == OK:
		_mat_status_label.text = "Saved material: " + label
		_reload_materials_list()
		_populate_materials()
	else:
		_mat_status_label.text = "Save failed (%d)" % err


func _on_open_promote_source_dialog() -> void:
	if _promote_source_dialog == null:
		_promote_source_dialog = AcceptDialog.new()
		_promote_source_dialog.title = "Promote Autoblock / Auto-Connecting Block"
		_promote_source_dialog.ok_button_text = "Promote"
		_promote_source_dialog.min_size = Vector2i(460, 420)
		var dv := VBoxContainer.new()
		dv.add_theme_constant_override("separation", 6)
		_promote_source_dialog.add_child(dv)

		var hint := Label.new()
		hint.text = "Select a source texture to copy into a new editable custom block."
		dv.add_child(hint)

		_promote_source_search = LineEdit.new()
		_promote_source_search.placeholder_text = "Search autoblocks & CTM..."
		_promote_source_search.text_changed.connect(func(_t: String) -> void:
			_populate_promote_source_list()
		)
		dv.add_child(_promote_source_search)

		_promote_source_list = ItemList.new()
		_promote_source_list.size_flags_vertical = Control.SIZE_EXPAND_FILL
		_promote_source_list.custom_minimum_size = Vector2(420, 280)
		_promote_source_list.item_activated.connect(func(_idx: int) -> void:
			_on_confirm_promote_source()
			_promote_source_dialog.hide()
		)
		dv.add_child(_promote_source_list)

		_promote_source_dialog.confirmed.connect(_on_confirm_promote_source)
		add_child(_promote_source_dialog)

	_promote_source_search.text = ""
	_populate_promote_source_list()
	_promote_source_dialog.popup_centered()


func _populate_promote_source_list() -> void:
	if _promote_source_list == null:
		return
	_promote_source_list.clear()
	_promote_source_entries.clear()
	var query := _promote_source_search.text.strip_edges().to_lower() if _promote_source_search != null else ""

	for folder_spec: Array in [
		[AUTOBLOCKS_DIR, false, "[Auto] "],
		[CONNECTING_BLOCKS_TEX_DIR, true, "[CTM] "],
		[CTM_TEXTURES_DIR, true, "[Auto CTM] "],
	]:
		var folder := String(folder_spec[0])
		var is_ctm := bool(folder_spec[1])
		var tag := String(folder_spec[2])
		if not DirAccess.dir_exists_absolute(folder):
			continue
		var files := Array(DirAccess.get_files_at(folder))
		files.sort()
		for file_name: Variant in files:
			var fn := String(file_name)
			if not fn.to_lower().ends_with(".png"):
				continue
			var base := fn.get_basename()
			if not query.is_empty() and not (query in base.to_lower()):
				continue
			var path := folder.path_join(fn)
			var tex := (
				MESH_BUILDER.load_ctm_tile_texture(path, 0, _texture_cache)
				if is_ctm
				else MESH_BUILDER.load_texture(path, _texture_cache)
			)
			_promote_source_entries.append({
				"base": base,
				"path": path,
				"is_ctm": is_ctm,
			})
			var idx := _promote_source_list.add_item(tag + base, tex)
			_promote_source_list.set_item_metadata(idx, _promote_source_entries.size() - 1)


func _on_confirm_promote_source() -> void:
	if _promote_source_list == null:
		return
	var selected := _promote_source_list.get_selected_items()
	if selected.is_empty():
		return
	var entry_idx := int(_promote_source_list.get_item_metadata(selected[0]))
	if entry_idx < 0 or entry_idx >= _promote_source_entries.size():
		return

	var entry: Dictionary = _promote_source_entries[entry_idx]
	var base := String(entry["base"])
	var path := String(entry["path"])
	var is_ctm := bool(entry["is_ctm"])
	var is_cb := base.to_lower().contains("_colorbase")
	var clean_base := base
	if is_cb:
		clean_base = clean_base.replace("_colorbase", "").replace("_COLORBASE", "")

	var def := DEF_SCRIPT.new()
	var slug := DEF_SCRIPT.sanitize_slug(clean_base)
	def.slug = slug
	def.display_name = clean_base.replace("_", " ").capitalize()
	var matched_mat := BLOCK_MATERIALS.material_id(base)
	def.material_id = matched_mat if not matched_mat.is_empty() else "concrete"
	def.is_colorbase = is_cb
	def.set_all_faces(path, 0)
	def.variants = ["block", "slab", "panel", "overlay", "stairs"]
	def.source_layer = "builtin"

	if is_ctm:
		def.ctm_enabled = true
		def.ctm_source_texture = path
		def.ctm_group = slug
		def.roughness = 0.15
		var tile_img := CTM_BUILDER.build_tile_image(path, 0)
		def.transparent = (tile_img != null and tile_img.detect_alpha() != Image.ALPHA_NONE)
	else:
		def.ctm_enabled = false
		def.roughness = 1.0

	_load_definition(def)
	_status_label.text = "Promoted %s (unsaved — click Save Custom Block)" % base


func _on_back_pressed() -> void:
	get_tree().change_scene_to_file(MAIN_MENU_SCENE)
