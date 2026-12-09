class_name CameraTabletComponent
extends UseableUIComponent

## Held FNAF-style Security Camera Tablet.
## Left-click opens the multi-camera security monitor with channel filtering,
## live CRT scanlines, static burst on camera switch, signal-lost static when
## a camera loses power, and a clickable vague tactical minimap.

const FNAF_SHADER := preload("res://shaders/fnaf_camera_feed.gdshader")

@export var description: String = (
	"FNAF-style security monitor tablet. Left-click to open the camera feeds, "
	+ "click channels, cameras, or the minimap to switch views, or press Esc / Close to exit."
)
@export var default_channel: String = ""
@export_range(0.05, 1.0, 0.05) var static_burst_duration: float = 0.28
var hide_face_indicator: bool = true


func open_monitor(actor: Node) -> void:
	open_ui(actor)


func close_monitor() -> void:
	close_ui()


func _create_overlay(_actor: Node) -> CanvasLayer:
	var overlay := _FnafMonitorOverlay.new()
	overlay.name = "FnafCameraTabletUI"
	overlay.layer = 60
	return overlay


func _on_overlay_opened(overlay: CanvasLayer, actor: Node) -> void:
	var monitor := overlay as _FnafMonitorOverlay
	if monitor != null:
		monitor.setup(self, actor, default_channel, static_burst_duration, FNAF_SHADER)


class _CameraMinimap:
	extends Control

	signal camera_clicked(index: int)

	const PAD_PX: float = 14.0
	const HIT_RADIUS_PX: float = 16.0

	var _actor: Node = null
	var _cameras: Array = []
	var _selected_idx: int = 0
	var _hovered_idx: int = -1
	var _pulse_time: float = 0.0

	var _map_texture: ImageTexture = null
	var _world_min := Vector2(-20.0, -20.0)
	var _world_max := Vector2(20.0, 20.0)
	var _has_grid_bounds: bool = false
	var _marker_positions: Array[Vector2] = []


	func setup(actor: Node) -> void:
		_actor = actor
		mouse_filter = Control.MOUSE_FILTER_STOP
		custom_minimum_size = Vector2(220.0, 200.0)
		_build_vague_floorplan()


	func set_state(cameras: Array, selected_idx: int) -> void:
		_cameras = cameras
		_selected_idx = selected_idx
		if not _has_grid_bounds:
			_fit_bounds_to_entities()
		queue_redraw()


	func _process(delta: float) -> void:
		_pulse_time += delta
		queue_redraw()


	func _gui_input(event: InputEvent) -> void:
		if event is InputEventMouseMotion:
			var prev := _hovered_idx
			_hovered_idx = _find_hovered_camera((event as InputEventMouseMotion).position)
			if _hovered_idx != prev:
				mouse_default_cursor_shape = (
					Control.CURSOR_POINTING_HAND if _hovered_idx >= 0 else Control.CURSOR_ARROW
				)
				queue_redraw()
		elif event is InputEventMouseButton:
			var mb := event as InputEventMouseButton
			if mb.pressed and mb.button_index == MOUSE_BUTTON_LEFT:
				var hit := _find_hovered_camera(mb.position)
				if hit >= 0:
					camera_clicked.emit(hit)
					accept_event()


	func _find_hovered_camera(local_pos: Vector2) -> int:
		var best_idx: int = -1
		var best_dist: float = HIT_RADIUS_PX
		for i in range(mini(_marker_positions.size(), _cameras.size())):
			var d: float = local_pos.distance_to(_marker_positions[i])
			if d <= best_dist:
				best_dist = d
				best_idx = i
		return best_idx


	func _find_nav_grid() -> NavGridMap:
		var tree := get_tree()
		if tree == null or tree.root == null:
			return null
		var stack: Array[Node] = [tree.root]
		while not stack.is_empty():
			var n: Node = stack.pop_back()
			if n is NavGridMap:
				return n as NavGridMap
			for child in n.get_children():
				stack.append(child)
		return null


	func _build_vague_floorplan() -> void:
		var grid := _find_nav_grid()
		if grid == null:
			_fit_bounds_to_entities()
			return

		var columns: Dictionary = MapRenderer.collect_columns(grid)
		if columns.is_empty():
			_fit_bounds_to_entities()
			return

		var bounds: Rect2i = MapRenderer.get_bounds(columns)
		var min_world: Vector3 = grid.to_global(grid.map_to_local(Vector3i(bounds.position.x, 0, bounds.position.y)))
		var max_world: Vector3 = grid.to_global(grid.map_to_local(Vector3i(
			bounds.position.x + bounds.size.x - 1,
			0,
			bounds.position.y + bounds.size.y - 1
		)))
		_world_min = Vector2(minf(min_world.x, max_world.x) - 2.0, minf(min_world.z, max_world.z) - 2.0)
		_world_max = Vector2(maxf(min_world.x, max_world.x) + 2.0, maxf(min_world.z, max_world.z) + 2.0)
		_has_grid_bounds = true

		var img: Image = MapRenderer.render_top_down(grid, "topo", 192)
		if img != null:
			_map_texture = ImageTexture.create_from_image(img)


	func _fit_bounds_to_entities() -> void:
		var pts: Array[Vector2] = []
		if _actor is Node3D:
			var p := (_actor as Node3D).global_position
			pts.append(Vector2(p.x, p.z))
		for cam in _cameras:
			if cam is Node3D and is_instance_valid(cam):
				var cp := (cam as Node3D).global_position
				pts.append(Vector2(cp.x, cp.z))
		if pts.is_empty():
			_world_min = Vector2(-20.0, -20.0)
			_world_max = Vector2(20.0, 20.0)
			return
		var lo := pts[0]
		var hi := pts[0]
		for pt in pts:
			lo.x = minf(lo.x, pt.x)
			lo.y = minf(lo.y, pt.y)
			hi.x = maxf(hi.x, pt.x)
			hi.y = maxf(hi.y, pt.y)
		var pad := maxf(8.0, lo.distance_to(hi) * 0.25)
		_world_min = lo - Vector2(pad, pad)
		_world_max = hi + Vector2(pad, pad)


	func _world_to_minimap(world_xz: Vector2) -> Vector2:
		var draw_w: float = maxf(size.x - PAD_PX * 2.0, 1.0)
		var draw_h: float = maxf(size.y - PAD_PX * 2.0, 1.0)
		var span_x: float = maxf(_world_max.x - _world_min.x, 1.0)
		var span_z: float = maxf(_world_max.y - _world_min.y, 1.0)
		var scale_f: float = minf(draw_w / span_x, draw_h / span_z)
		var used_w: float = span_x * scale_f
		var used_h: float = span_z * scale_f
		var ox: float = (size.x - used_w) * 0.5
		var oz: float = (size.y - used_h) * 0.5
		return Vector2(
			ox + (world_xz.x - _world_min.x) * scale_f,
			oz + (world_xz.y - _world_min.y) * scale_f
		)


	func _draw() -> void:
		var rect := Rect2(Vector2.ZERO, size)
		draw_rect(rect, Color(0.02, 0.05, 0.03, 0.92), true)

		# Faint tactical grid
		var grid_col := Color(0.18, 0.42, 0.25, 0.22)
		var step_px: float = 28.0
		var gx: float = step_px
		while gx < size.x:
			draw_line(Vector2(gx, 0.0), Vector2(gx, size.y), grid_col, 1.0)
			gx += step_px
		var gy: float = step_px
		while gy < size.y:
			draw_line(Vector2(0.0, gy), Vector2(size.x, gy), grid_col, 1.0)
			gy += step_px

		# Vague monochrome phosphor-green floorplan from MapRenderer
		if _map_texture != null:
			var top_left := _world_to_minimap(_world_min)
			var bot_right := _world_to_minimap(_world_max)
			var map_rect := Rect2(top_left, bot_right - top_left)
			draw_texture_rect(_map_texture, map_rect, false, Color(0.32, 0.68, 0.42, 0.42))

		var font := ThemeDB.fallback_font

		# Player marker ("YOU")
		if _actor is Node3D and is_instance_valid(_actor):
			var p3 := (_actor as Node3D).global_position
			var p2 := _world_to_minimap(Vector2(p3.x, p3.z))
			draw_circle(p2, 4.0, Color(0.45, 0.85, 1.0, 0.9))
			if font != null:
				draw_string(font, p2 + Vector2(6.0, 4.0), "YOU", HORIZONTAL_ALIGNMENT_LEFT, -1, 10, Color(0.55, 0.9, 1.0, 0.85))

		# Camera markers + live FOV wedges
		_marker_positions.clear()
		for i in range(_cameras.size()):
			var cam = _cameras[i]
			if not (cam is Node3D) or not is_instance_valid(cam):
				_marker_positions.append(Vector2(-9999.0, -9999.0))
				continue
			var pos3: Vector3 = (cam as Node3D).global_position
			var pos2: Vector2 = _world_to_minimap(Vector2(pos3.x, pos3.z))
			_marker_positions.append(pos2)

			var is_on: bool = bool(cam.call("is_camera_powered")) if cam.has_method("is_camera_powered") else true
			var is_sel: bool = (i == _selected_idx)
			var is_hov: bool = (i == _hovered_idx)

			# Live facing FOV cone
			var cam_node: Camera3D = cam.call("get_camera_node") as Camera3D if cam.has_method("get_camera_node") else null
			if cam_node != null and is_instance_valid(cam_node) and is_on:
				var fwd3: Vector3 = -cam_node.global_transform.basis.z
				var fwd2 := Vector2(fwd3.x, fwd3.z)
				if fwd2.length_squared() > 0.0001:
					fwd2 = fwd2.normalized()
					var cone_len: float = 26.0 if is_sel else 18.0
					var half_angle: float = deg_to_rad(clampf(cam_node.fov * 0.45, 15.0, 50.0))
					var left_dir := fwd2.rotated(-half_angle)
					var right_dir := fwd2.rotated(half_angle)
					var cone_col := Color(0.45, 1.0, 0.58, 0.28) if is_sel else Color(0.35, 0.8, 0.48, 0.14)
					draw_colored_polygon(
						PackedVector2Array([pos2, pos2 + left_dir * cone_len, pos2 + right_dir * cone_len]),
						cone_col
					)

			var marker_col := Color(0.45, 1.0, 0.58, 1.0) if is_sel else (
				Color(0.35, 0.78, 0.48, 0.9) if is_on else Color(0.95, 0.35, 0.32, 0.85)
			)

			if is_sel:
				var pulse: float = 7.0 + sin(_pulse_time * 5.0) * 2.0
				draw_arc(pos2, pulse, 0.0, TAU, 20, Color(0.55, 1.0, 0.65, 0.85), 1.5)
			elif is_hov:
				draw_arc(pos2, 8.5, 0.0, TAU, 20, Color(0.85, 1.0, 0.88, 0.9), 1.5)

			var box_sz := 8.0 if is_sel else 6.0
			draw_rect(Rect2(pos2 - Vector2(box_sz * 0.5, box_sz * 0.5), Vector2(box_sz, box_sz)), marker_col, true)

			if font != null:
				draw_string(
					font,
					pos2 + Vector2(7.0, 4.0),
					"%02d" % (i + 1),
					HORIZONTAL_ALIGNMENT_LEFT,
					-1,
					11,
					marker_col
				)

		draw_rect(rect, Color(0.45, 0.75, 0.52, 0.65), false, 1.5)


class _FnafMonitorOverlay:
	extends CanvasLayer

	var _owner_comp: CameraTabletComponent = null
	var _actor: Node = null
	var _active_channel: String = ""
	var _burst_duration: float = 0.28
	var _burst_timer: float = 0.28
	var _blink_accum: float = 0.0

	var _subviewport: SubViewport = null
	var _proxy_cam: Camera3D = null
	var _feed_rect: TextureRect = null
	var _feed_mat: ShaderMaterial = null

	var _rec_label: Label = null
	var _cam_title_label: Label = null
	var _status_banner: Label = null
	var _channel_row: HBoxContainer = null
	var _cam_grid: GridContainer = null
	var _minimap: _CameraMinimap = null

	var _cameras: Array = []
	var _selected_idx: int = 0
	var _controlled_cam: Node = null
	var _edge_pan_enabled: bool = false


	func setup(
		owner_comp: CameraTabletComponent,
		actor: Node,
		initial_channel: String,
		burst_dur: float,
		shader_res: Shader
	) -> void:
		_owner_comp = owner_comp
		_actor = actor
		_active_channel = initial_channel.strip_edges()
		_burst_duration = burst_dur
		_burst_timer = burst_dur
		_build_ui(shader_res)
		_refresh_lists()

		var cn := get_node_or_null("/root/ChannelNetwork")
		if cn != null and cn.has_signal("cameras_changed"):
			if not cn.is_connected("cameras_changed", _on_cameras_changed):
				cn.connect("cameras_changed", _on_cameras_changed)


	func _exit_tree() -> void:
		_release_controlled_cam()
		var cn := get_node_or_null("/root/ChannelNetwork")
		if cn != null and cn.has_signal("cameras_changed"):
			if cn.is_connected("cameras_changed", _on_cameras_changed):
				cn.disconnect("cameras_changed", _on_cameras_changed)


	func _release_controlled_cam() -> void:
		if _controlled_cam != null and is_instance_valid(_controlled_cam):
			if _controlled_cam.has_method("set_tablet_controlling"):
				_controlled_cam.call("set_tablet_controlling", false)
		_controlled_cam = null


	func _build_ui(shader_res: Shader) -> void:
		var root := Control.new()
		root.set_anchors_preset(Control.PRESET_FULL_RECT)
		add_child(root)

		var bg := ColorRect.new()
		bg.color = Color(0.02, 0.03, 0.03, 1.0)
		bg.set_anchors_preset(Control.PRESET_FULL_RECT)
		root.add_child(bg)

		_subviewport = SubViewport.new()
		_subviewport.size = Vector2i(960, 540)
		_subviewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
		if _actor is Node3D:
			_subviewport.world_3d = (_actor as Node3D).get_world_3d()
		root.add_child(_subviewport)

		_proxy_cam = Camera3D.new()
		_proxy_cam.current = true
		_subviewport.add_child(_proxy_cam)

		_feed_rect = TextureRect.new()
		_feed_rect.set_anchors_preset(Control.PRESET_FULL_RECT)
		_feed_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		_feed_rect.stretch_mode = TextureRect.STRETCH_SCALE
		_feed_rect.texture = _subviewport.get_texture()
		_feed_rect.mouse_filter = Control.MOUSE_FILTER_STOP
		_feed_rect.gui_input.connect(_on_feed_gui_input)
		_feed_mat = ShaderMaterial.new()
		_feed_mat.shader = shader_res
		_feed_rect.material = _feed_mat
		root.add_child(_feed_rect)

		# Monitor bezel frame
		var border := ReferenceRect.new()
		border.set_anchors_preset(Control.PRESET_FULL_RECT)
		border.border_color = Color(0.65, 0.72, 0.68, 0.75)
		border.border_width = 4.0
		border.editor_only = false
		border.mouse_filter = Control.MOUSE_FILTER_IGNORE
		root.add_child(border)

		# Top bar: REC indicator + Channel selector + Close button
		var top_margin := MarginContainer.new()
		top_margin.set_anchors_preset(Control.PRESET_TOP_WIDE)
		top_margin.add_theme_constant_override("margin_left", 24)
		top_margin.add_theme_constant_override("margin_top", 20)
		top_margin.add_theme_constant_override("margin_right", 24)
		root.add_child(top_margin)

		var top_hbox := HBoxContainer.new()
		top_hbox.add_theme_constant_override("separation", 12)
		top_margin.add_child(top_hbox)

		var left_info := VBoxContainer.new()
		top_hbox.add_child(left_info)

		_rec_label = Label.new()
		_rec_label.text = "● REC"
		_rec_label.add_theme_color_override("font_color", Color(1.0, 0.2, 0.2, 1.0))
		_rec_label.add_theme_font_size_override("font_size", 20)
		left_info.add_child(_rec_label)

		_cam_title_label = Label.new()
		_cam_title_label.text = "NO CAMERA"
		_cam_title_label.add_theme_color_override("font_color", Color(0.85, 0.95, 0.88, 1.0))
		_cam_title_label.add_theme_font_size_override("font_size", 18)
		left_info.add_child(_cam_title_label)

		var spacer := Control.new()
		spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		top_hbox.add_child(spacer)

		_channel_row = HBoxContainer.new()
		_channel_row.add_theme_constant_override("separation", 6)
		top_hbox.add_child(_channel_row)

		var close_btn := Button.new()
		close_btn.text = "CLOSE [Esc]"
		close_btn.pressed.connect(func(): if _owner_comp != null: _owner_comp.close_ui())
		top_hbox.add_child(close_btn)

		# Center status banner (Signal Lost / No Cameras)
		var center := CenterContainer.new()
		center.set_anchors_preset(Control.PRESET_FULL_RECT)
		center.mouse_filter = Control.MOUSE_FILTER_IGNORE
		root.add_child(center)

		_status_banner = Label.new()
		_status_banner.text = ""
		_status_banner.add_theme_color_override("font_color", Color(1.0, 0.3, 0.25, 1.0))
		_status_banner.add_theme_font_size_override("font_size", 26)
		center.add_child(_status_banner)

		# Unified bottom-right FNAF-style Site Map + Security Cameras panel
		var panel := PanelContainer.new()
		panel.set_anchors_preset(Control.PRESET_BOTTOM_RIGHT)
		panel.anchor_left = 1.0
		panel.anchor_top = 1.0
		panel.anchor_right = 1.0
		panel.anchor_bottom = 1.0
		panel.offset_left = -384.0
		panel.offset_top = -420.0
		panel.offset_right = -24.0
		panel.offset_bottom = -24.0
		root.add_child(panel)

		var cam_vbox := VBoxContainer.new()
		cam_vbox.add_theme_constant_override("separation", 6)
		panel.add_child(cam_vbox)

		var cam_hdr := Label.new()
		cam_hdr.text = "SITE MAP & CAMERAS  [Q: Next]"
		cam_hdr.add_theme_color_override("font_color", Color(0.8, 0.92, 0.84, 1.0))
		cam_vbox.add_child(cam_hdr)

		_minimap = _CameraMinimap.new()
		_minimap.custom_minimum_size = Vector2(340.0, 195.0)
		_minimap.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		_minimap.camera_clicked.connect(_on_minimap_camera_clicked)
		cam_vbox.add_child(_minimap)
		_minimap.setup(_actor)

		var scroll := ScrollContainer.new()
		scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
		cam_vbox.add_child(scroll)

		_cam_grid = GridContainer.new()
		_cam_grid.columns = 2
		_cam_grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		_cam_grid.add_theme_constant_override("h_separation", 6)
		_cam_grid.add_theme_constant_override("v_separation", 6)
		scroll.add_child(_cam_grid)


	func _on_feed_gui_input(event: InputEvent) -> void:
		if event is InputEventMouseButton:
			var mb := event as InputEventMouseButton
			if mb.pressed and mb.button_index == MOUSE_BUTTON_LEFT:
				_edge_pan_enabled = not _edge_pan_enabled
				_feed_rect.accept_event()


	func _on_minimap_camera_clicked(index: int) -> void:
		if index < 0 or index >= _cameras.size():
			return
		_selected_idx = index
		_trigger_static_burst()
		_refresh_lists()


	func _on_cameras_changed() -> void:
		_refresh_lists()


	func _refresh_lists() -> void:
		var cn := get_node_or_null("/root/ChannelNetwork")
		if cn == null:
			return

		for child in _channel_row.get_children():
			child.queue_free()

		var all_btn := Button.new()
		all_btn.text = "ALL"
		all_btn.disabled = _active_channel.is_empty()
		all_btn.pressed.connect(func():
			_active_channel = ""
			_selected_idx = 0
			_trigger_static_burst()
			_refresh_lists()
		)
		_channel_row.add_child(all_btn)

		var channels: Array = cn.call("get_camera_channels")
		for ch: String in channels:
			var cbtn := Button.new()
			cbtn.text = ch
			cbtn.disabled = (_active_channel == ch)
			cbtn.pressed.connect(func():
				_active_channel = ch
				_selected_idx = 0
				_trigger_static_burst()
				_refresh_lists()
			)
			_channel_row.add_child(cbtn)

		_cameras = cn.call("get_cameras", _active_channel)
		if _selected_idx >= _cameras.size():
			_selected_idx = 0

		for child in _cam_grid.get_children():
			child.queue_free()

		for i in range(_cameras.size()):
			var cam = _cameras[i]
			if not is_instance_valid(cam):
				continue
			var label_str: String = String(cam.call("get_camera_label")) if cam.has_method("get_camera_label") else "CAM"
			var ch_str: String = String(cam.call("get_channel")) if cam.has_method("get_channel") else ""
			var is_on: bool = bool(cam.call("is_camera_powered")) if cam.has_method("is_camera_powered") else true

			var btn := Button.new()
			btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			btn.text = "%02d: %s [%s]%s" % [i + 1, label_str, ch_str, "" if is_on else " (OFF)"]
			if i == _selected_idx:
				btn.modulate = Color(0.55, 1.0, 0.65, 1.0)
			elif not is_on:
				btn.modulate = Color(1.0, 0.5, 0.5, 1.0)
			var idx_cap: int = i
			btn.pressed.connect(func():
				_selected_idx = idx_cap
				_trigger_static_burst()
				_refresh_lists()
			)
			_cam_grid.add_child(btn)

		if _minimap != null:
			_minimap.set_state(_cameras, _selected_idx)


	func _trigger_static_burst() -> void:
		_burst_timer = _burst_duration


	func _input(event: InputEvent) -> void:
		if event.is_action_pressed("ui_cancel") or event.is_action_pressed("interact"):
			if _owner_comp != null:
				_owner_comp.close_ui()
			get_viewport().set_input_as_handled()
			return
		if event.is_action_pressed("ui_rotate") and not _cameras.is_empty():
			_selected_idx = (_selected_idx + 1) % _cameras.size()
			_trigger_static_burst()
			_refresh_lists()
			get_viewport().set_input_as_handled()


	func _process(delta: float) -> void:
		_blink_accum += delta
		if _rec_label != null:
			_rec_label.visible = fmod(_blink_accum, 1.0) < 0.65

		if _burst_timer > 0.0:
			_burst_timer = maxf(0.0, _burst_timer - delta)

		var burst_val: float = (_burst_timer / maxf(_burst_duration, 0.01)) if _burst_duration > 0.0 else 0.0
		var sig_lost: float = 0.0

		if _cameras.is_empty() or _selected_idx < 0 or _selected_idx >= _cameras.size():
			_release_controlled_cam()
			sig_lost = 1.0
			_cam_title_label.text = "CHANNEL: %s  |  NO CAMERAS" % (_active_channel if not _active_channel.is_empty() else "ALL")
			_status_banner.text = "NO SECURITY CAMERAS FOUND"
		else:
			var cam = _cameras[_selected_idx]
			if not is_instance_valid(cam):
				_release_controlled_cam()
				_refresh_lists()
				return
			var is_on: bool = bool(cam.call("is_camera_powered")) if cam.has_method("is_camera_powered") else true
			var lbl: String = String(cam.call("get_camera_label")) if cam.has_method("get_camera_label") else "CAM"
			var ch: String = String(cam.call("get_channel")) if cam.has_method("get_channel") else ""
			var can_pan: bool = bool(cam.call("is_controllable_from_tablet")) if cam.has_method("is_controllable_from_tablet") else false
			var pan_hint: String = ""
			if is_on and can_pan:
				pan_hint = "  |  [A/D: Pan | Click Screen: Edge Pan %s]" % ("ON" if _edge_pan_enabled else "OFF")
			_cam_title_label.text = "CAM %02d  •  %s  [%s]%s" % [_selected_idx + 1, lbl, ch, pan_hint]

			if not is_on:
				_release_controlled_cam()
				sig_lost = 1.0
				_status_banner.text = "SIGNAL LOST — CAMERA OFFLINE"
			else:
				_status_banner.text = ""
				if can_pan:
					if _controlled_cam != cam:
						_release_controlled_cam()
						_controlled_cam = cam
						if cam.has_method("set_tablet_controlling"):
							cam.call("set_tablet_controlling", true)
					var pan_input: float = _read_pan_input()
					if not is_zero_approx(pan_input) and cam.has_method("pan_from_tablet"):
						cam.call("pan_from_tablet", pan_input * delta * 1.45)
				else:
					_release_controlled_cam()

				var cam_node: Camera3D = cam.call("get_camera_node") as Camera3D if cam.has_method("get_camera_node") else null
				if cam_node != null and is_instance_valid(cam_node):
					_proxy_cam.global_transform = cam_node.global_transform
					_proxy_cam.fov = cam_node.fov

		if _feed_mat != null:
			_feed_mat.set_shader_parameter("static_burst", burst_val)
			_feed_mat.set_shader_parameter("signal_lost", sig_lost)


	func _read_pan_input() -> float:
		var pan: float = 0.0
		if Input.is_action_pressed("left") or Input.is_key_pressed(KEY_LEFT):
			pan += 1.0
		if Input.is_action_pressed("right") or Input.is_key_pressed(KEY_RIGHT):
			pan -= 1.0
		if is_zero_approx(pan) and _edge_pan_enabled:
			var vp := get_viewport()
			if vp != null:
				var vp_w: float = maxf(vp.get_visible_rect().size.x, 1.0)
				var mx: float = vp.get_mouse_position().x / vp_w
				if mx < 0.18:
					pan = clampf((0.18 - mx) / 0.18, 0.0, 1.0)
				elif mx > 0.82:
					pan = -clampf((mx - 0.82) / 0.18, 0.0, 1.0)
		return pan
