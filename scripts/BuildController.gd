class_name BuildController
extends Node

const COLOR_PALETTE := preload("res://scripts/color_palette_db.gd")

## Owns all placement/removal behaviour: the drag-plane selection, ghost
## preview, block edits and placeables. Player keeps movement and input.

@export_group("Building")
## Maximum number of cells a single flat drag can place or remove.
@export_range(1, 4096, 1) var max_build_area_volume: int = 512
## How far from the camera building rays reach.
@export var build_reach: float = 256
## How long the button must be held before a click becomes a drag selection.
@export_range(0.05, 1.0, 0.01) var build_hold_delay: float = 0.3
## Automatically rotate stair blocks toward the player when placed.
@export var auto_stairs: bool = true
## Direction the stair mesh's low/front side points before rotation.
## stair.gltf's low side faces +X.
## Direction the stair mesh's low/front side points in its unrotated state.
## The generated stair collider puts the low half-step at +Z (see
## block_uv_mapper.gd), so that is the front axis.
@export var stair_front_axis: Vector3 = Vector3.BACK

@export_group("Placeables")
## Extra X/Z offset applied after a placeable is snapped to the voxel grid.
@export var placeable_xz_offset: Vector2 = Vector2.ZERO
## Give each placed foliage scene a random Y rotation.
@export var randomize_foliage_yaw: bool = true

@export_group("Scene Paths")
@export var camera_path: NodePath = NodePath("../head/CameraSmooth/Camera3D")
@export var collision_shape_path: NodePath = NodePath("../CollisionShape3D")
@export var hud_path: NodePath = NodePath("../HUD/HUD")

var player: CharacterBody3D = null
var hud_manager: HUDManager = null

var grid_map: NavGridMap
var build_items: PackedInt32Array = PackedInt32Array()
var inventory_open: bool = false
var build_mode_active: bool = true

## Aimed-block stability readout. The window evaluation costs a few
## milliseconds on a large structure, so it runs only after the cursor has
## rested on the same cell and results are cached until the world changes.
const BLOCK_MATERIALS = preload("res://scripts/block_materials.gd")
const STABILITY_READOUT = preload("res://scripts/world/stability_readout.gd")
const VOXEL_CELL_HOST = preload("res://scripts/world/voxel_cell_host.gd")
const STABILITY_READOUT_DELAY: float = 0.2
const STABILITY_SENTINEL := Vector3i(2147483647, 2147483647, 2147483647)
const STABILITY_CACHE_LIMIT: int = 512
var _stability_label = null
var _stability_cell: Vector3i = Vector3i(2147483647, 2147483647, 2147483647)
var _stability_pending: Vector3i = Vector3i(2147483647, 2147483647, 2147483647)
var _stability_timer: float = 0.0
var _stability_cache: Dictionary = {}
var _stability_signals_connected: bool = false
## Exact cell preview while aiming at a moving sub-level. One box per selected
## local cell; parented to the body so it follows the body's interpolation.
var _sublevel_area_preview: MultiMeshInstance3D = null
var _sublevel_area_multimesh: MultiMesh = null
var _sublevel_fallback_box: BoxMesh = null
## G-key grab. Deliberately "just a grab": a spring pull with a 2D line beam,
## no axis lock, no freeze, no emitter. Works on any RigidBody3D, including
## sub-levels. Separate from the Useables physics gun below.
var _grab_body: RigidBody3D = null
var _grab_local_point: Vector3 = Vector3.ZERO
var _grab_distance: float = 3.0
var _grab_line: MeshInstance3D = null
var _grab_immediate: ImmediateMesh = null

## Useables physics gun. A rigid, axis-locked hold with a beam from the gun
## model's emitter and a freeze toggle. It never shares state with the G grab.
var _gun_body: RigidBody3D = null
## CharacterBody3D kinesis targets (the cheap animals) held by the same gun.
var _gun_character: CharacterBody3D = null
var _gun_character_prev_target: Vector3 = Vector3.ZERO
var _gun_character_throw: Vector3 = Vector3.ZERO
## True active-ragdoll target. Its bones are PhysicalBone3D, so the gun ray
## lands on a bone and the grab is forwarded to the ragdoll controller.
var _gun_ragdoll: Node3D = null
var _gun_ragdoll_prev_target: Vector3 = Vector3.ZERO
var _gun_ragdoll_throw: Vector3 = Vector3.ZERO
var _gun_local_point: Vector3 = Vector3.ZERO
var _gun_distance: float = 4.0
var _gun_beam: MeshInstance3D = null
var _gun_previous_gravity: float = 1.0
var _gun_previous_lock_x: bool = false
var _gun_previous_lock_y: bool = false
var _gun_previous_lock_z: bool = false
var _gun_previous_collision_layer: int = 0
var _gun_previous_collision_mask: int = 0
var _gun_collision_restore: bool = false
## Mouse-driven rotation while Q is held. Sprint snaps the body to a cardinal
## orientation.
var _gun_rotating: bool = false
const GUN_MOUSE_ROTATE_SPEED: float = 0.011
## True while a Useables tool owns the primary-use button.
var _primary_use_held: bool = false
signal inventory_toggled(open: bool)
var _last_inventory_signal: bool = false

enum BuildPlane { FLOOR, WALL }
## Toggled by the `switch_axis` action. Floors are the default.
var build_plane: BuildPlane = BuildPlane.FLOOR

## Build-tab settings. The left inventory panel writes these through
## `set_build_settings()`.
enum BrushKind { CUBOID, SPHERE, CYLINDER, SURFACE, CLUSTER }
enum BuildTool { FILL, PLACE, OVERLAY, FLATTEN, REPLACE, CLEAR }
enum PlacementMode { MERGED, ATTACHED, INSERTED }
enum BrushPattern {
	SOLID,
	CHANCE25,
	CHANCE50,
	CHANCE75,
	CHECKER,
	INVERSE_CHECKER,
}

## Brushes are the Worldshaper-style one-click tools; when enabled they take
## over placement and stretch/drag is disabled. When disabled the normal drag
## plane uses the same Tool/Placement/Pattern settings.
var brush_mode: bool = false
var brush_kind: int = BrushKind.CUBOID
var build_tool: int = BuildTool.FILL
var placement_mode: int = PlacementMode.ATTACHED
## Cuboid: (width, height, length). Sphere/Surface/Cluster: x = radius/range.
## Cylinder: x = radius, y = height.
var brush_params: Vector3i = Vector3i(3, 3, 3)
var brush_pattern: int = BrushPattern.SOLID
## When true, placeables orient their local +Y axis along the aimed block face
## normal (perpendicular to walls, ceilings, and floors).
var placeable_align_to_normal: bool = false



var _camera: Camera3D = null
var _collision_shape: CollisionShape3D = null
var _sfx_land: AudioStreamPlayer3D = null
var _sfx_build_loop: AudioStreamPlayer3D = null
var _sfx_build_increment: AudioStreamPlayer3D = null
var _sfx_build_cancel: AudioStreamPlayer3D = null
var _sfx_build_rotate: AudioStreamPlayer3D = null
var _sfx_build_increment_voices: Array[AudioStreamPlayer3D] = []
var _increment_voice_busy_until: Array[int] = []
var _build_loop_base_volume_db: float = -12.0
var _build_loop_tween: Tween = null
var _build_loop_stopping: bool = false
const BUILD_LOOP_FADE_IN := 0.12
const BUILD_LOOP_FADE_OUT := 0.18
const BUILD_LOOP_SILENT_DB := -60.0
const BUILD_INCREMENT_MAX_VOICES := 16
var _hand: Node = null
var _setup_done: bool = false
var _selected_placeable_scene: PackedScene = null
## A placeable scene can be a held tool (flare gun, extinguisher, throwable)
## instead of a placeable object when it owns a UseComponent.
var _held_use_component: UseComponent = null
var _held_use_scene: PackedScene = null

var _place_held: bool = false
var _break_held: bool = false
var _hold_time: float = 0.0
var _drag_unlocked: bool = false
var _area_last_size: Vector3i = Vector3i.ZERO
var _area_active: bool = false
var _area_destroying: bool = false
var _area_anchor: Vector3i = Vector3i.ZERO
var _area_target: Vector3i = Vector3i.ZERO
var _area_plane_point: Vector3 = Vector3.ZERO
var _area_plane_normal: Vector3 = Vector3.UP
var _area_plane_axis: int = 1
var _area_cells: Array[Vector3i] = []
## Non-null while a drag/brush stroke edits a moving sub-level. The area's
## anchor/target/cells are then local to that body instead of the world grid.
var _area_sublevel: SubLevel = null
var _preview_cells: Array[Vector3i] = []
var _preview_destroying: bool = false
var _preview_item: int = -1
var _preview_orientation: int = -1
## Quarter-turns applied on top of the automatic orientation by `ui_rotate`.
var _manual_rotation: int = 0

var _face_indicator: MeshInstance3D = null

## Ghost visual for the selected placeable. It is a scripts-free copy of the
## scene's mesh/sprite nodes, tinted translucent and red when the placement is
## invalid (e.g. unsupported foliage).
var _placeable_ghost: Node3D = null
var _placeable_ghost_scene: PackedScene = null
var _placeable_ghost_offset: Vector2 = Vector2.ZERO
var _placeable_ghost_requires_support: bool = false
var _placeable_ghost_blocked: bool = false
var _placeable_ghost_is_foliage: bool = false
var _placeable_ghost_yaw: float = 0.0
var _placeable_ghost_base_basis: Basis = Basis.IDENTITY
var _placeable_ghost_blocked_material: StandardMaterial3D = null
var _face_material: StandardMaterial3D = null
var _face_key: String = ""
## Latest face under the crosshair: axis, cell, tangent_u/v, u/v and zone.
## Cleared when the indicator hides, so placement never uses a stale face.
var _last_face_info: Dictionary = {}
## Face snapshot taken when a drag starts, used as a fallback if the release
## ray leaves the grid.
var _area_face_info: Dictionary = {}
## Hit block and face for the current drag: Tool/Placement use these even when
## the cursor later leaves the original surface.
var _area_face: Vector3i = Vector3i.UP
var _area_target_cell: Vector3i = Vector3i.ZERO
var _area_target_item: int = -1
## Placement resolved on the initial press. The whole drag reuses this item,
## variant and orientation, so a slab/stair cannot rotate or flip while the
## selection grows.
var _area_source_item: int = -1
var _area_source_color: int = -1
var _area_resolved_item: int = -1
var _area_resolved_orientation: int = 0
## Placeable area drag: one scene is stored for the whole stroke, along with
## the anchor hit (surface height + normal) used to position every copy.
var _area_placeable_scene: PackedScene = null
var _area_placeable_hit: Dictionary = {}
## Palette active for the current stroke, plus the anchor hit used to place
## random placeable members on the same surface.
var _area_palette_id: String = ""
var _area_anchor_hit: Dictionary = {}
## Random block currently shown/used for a palette hotbar slot.
var _palette_preview_item: int = -1
var _palette_preview_color: int = -1
## Item name -> MeshLibrary id, rebuilt when the grid/library is resolved.
var _library_name_to_id: Dictionary = {}

## Face-indicator zones. The ids are used both by the mesh (which draws one quad
## per id) and by `_face_zone_for_uv()`, so the highlighted quad can never drift
## out of sync with the region under the crosshair.
const FACE_ZONE_CENTER := 0
const FACE_ZONE_RIGHT := 1
const FACE_ZONE_LEFT := 2
const FACE_ZONE_TOP := 3
const FACE_ZONE_BOTTOM := 4
const FACE_ZONE_INNER: float = 0.42

var ghost_area: MultiMeshInstance3D = null
var ghost_multimesh: MultiMesh = null
var ghost_material: StandardMaterial3D = null
var ghost_cube_mesh: BoxMesh = null

const PLACE_PREVIEW_COLOR := Color(0.35, 0.75, 1.0, 0.38)
const DESTROY_PREVIEW_COLOR := Color(1.0, 0.12, 0.08, 0.45)
## White ghost: there is a target, but the click would change nothing.
const NOOP_PREVIEW_COLOR := Color(1.0, 1.0, 1.0, 0.42)


func _ready() -> void:
	player = get_parent() as CharacterBody3D

	if player == null:
		push_error("BuildController must be a child of a CharacterBody3D.")
		return

	_camera = get_node_or_null(camera_path) as Camera3D
	_collision_shape = get_node_or_null(collision_shape_path) as CollisionShape3D
	hud_manager = get_node_or_null(hud_path) as HUDManager
	_sfx_land = player.get_node_or_null("GenericLandImpact") as AudioStreamPlayer3D
	_sfx_build_loop = _find_build_sfx(
		["build_hold_loop", "BuildHoldLoop"],
		"res://sounds/entities/player/build_hold_loop.wav",
		-12.0
	)
	_sfx_build_increment = _find_build_sfx(
		["build_hold_increment", "BuildHoldIncrement"],
		"res://sounds/entities/player/build_hold_increment.mp3",
		-6.0
	)
	_sfx_build_cancel = _find_build_sfx(
		["build_hold_cancel", "BuildHoldCancel"],
		"res://sounds/entities/player/build_hold_cancel.mp3",
		-8.0
	)
	_sfx_build_rotate = _find_build_sfx(
		["build_rotate", "BuildRotate"],
		"res://sounds/entities/player/build_rotate.mp3",
		-8.0
	)
	_build_loop_base_volume_db = (
		_sfx_build_loop.volume_db if _sfx_build_loop != null else -12.0
	)
	if _sfx_build_increment != null:
		_sfx_build_increment_voices = [_sfx_build_increment]
		_increment_voice_busy_until = [0]
	# The player is still setting up its children in _ready, so adding the
	# extra increment voices has to wait one deferred call.
	_setup_build_increment_voices.call_deferred()
	_hand = player.get_node_or_null(
		"head/CameraSmooth/Camera3D/hands"
	)

	if _camera == null or _collision_shape == null:
		push_error("BuildController: camera or collision shape path is invalid.")
		return

	call_deferred("_setup")


func _setup() -> void:
	if _setup_done or player == null:
		return

	_setup_done = true

	if hud_manager:
		hud_manager.item_selected.connect(_on_inventory_item_selected)
		hud_manager.placeable_selected.connect(_on_placeable_selected)
		hud_manager.hotbar_slot_selected.connect(_on_hotbar_slot_selected)

	_get_grid_map()
	_init_ghost_block()
	_update_build_ui()


func _input(event: InputEvent) -> void:
	if not _setup_done or player == null or player.is_dead:
		return

	# Keys typed into the console or an inventory text field must never trigger
	# build shortcuts (Shift+R opening/closing the inventory, B leaving build
	# mode, / switching planes, 1-9 changing slots).
	if _is_typing():
		return

	if _gun_rotating and event is InputEventMouseMotion:
		_apply_gun_mouse_rotation(event as InputEventMouseMotion)
		get_viewport().set_input_as_handled()
		return

	if inventory_open and _gun_rotating:
		_stop_gun_rotate()

	if not inventory_open and event.is_action_pressed("interact"):
		_try_interact()
		return

	if not inventory_open and event.is_action_pressed("pick_block"):
		_pick_aimed()
		return

	if not inventory_open and event.is_action_pressed("grab"):
		_begin_grab()
		return

	if event.is_action_released("grab"):
		_stop_grab()
		return

	if _held_use_component != null and not inventory_open:
		if _held_use_component.has_method("blocks_world_input") and bool(_held_use_component.call("blocks_world_input")):
			return
		# The physics gun's hold distance is adjustable with the scroll keys.
		if (_gun_body != null or _gun_character != null or _gun_ragdoll != null) and event.is_action_pressed("scroll_up"):
			_gun_distance = clampf(_gun_distance + 0.5, 2.5, 24.0)
			return
		if (_gun_body != null or _gun_character != null or _gun_ragdoll != null) and event.is_action_pressed("scroll_down"):
			_gun_distance = clampf(_gun_distance - 0.5, 2.5, 24.0)
			return
		if event.is_action_pressed("scroll_up") and _held_use_component.has_method("adjust_scroll"):
			if bool(_held_use_component.call("adjust_scroll", 1.0)):
				return
		if event.is_action_pressed("scroll_down") and _held_use_component.has_method("adjust_scroll"):
			if bool(_held_use_component.call("adjust_scroll", -1.0)):
				return
		if event.is_action_pressed("primary_use"):
			_primary_use_held = true
			_use_held_tool(false)
			return
		if event.is_action_released("primary_use"):
			_primary_use_held = false
			_held_use_component.release(player)
			return
		if event.is_action_pressed("secondary_use"):
			_use_held_tool(true)
			return

	if event.is_action_pressed("toggle_build_mode"):
		_toggle_build_mode()
		return

	if event.is_action_pressed("switch_axis"):
		_toggle_build_plane()
		return

	if event.is_action_pressed("ui_rotate"):
		if _gun_body != null and is_instance_valid(_gun_body):
			_start_gun_rotate()
			return
		if not build_mode_active:
			return
		if (
			_held_use_component != null
			and _held_use_component.rotate_held(player, 15.0)
		):
			return
		_rotate_placement()
		return

	if event.is_action_released("ui_rotate"):
		_stop_gun_rotate()

	if build_mode_active and event.is_action_pressed("toggle_inventory"):
		_toggle_inventory()
		return

	if event.is_action_released("place_block") and _place_held:
		_place_held = false
		_finish_area()
	elif event.is_action_released("break_block") and _break_held:
		_break_held = false
		_finish_area()

	if build_mode_active and not inventory_open and player.movement_enabled:
		if event.is_action_pressed("place_block"):
			if _try_sublevel_edit(true):
				return
			_start_build_hold(true)
		elif event.is_action_pressed("break_block"):
			if _try_sublevel_edit(false):
				return
			_start_build_hold(false)
		else:
			for slot in Hotbar.SLOT_COUNT:
				if event.is_action_pressed("hotbar_%d" % (slot + 1)):
					_select_hotbar_slot(slot)
					return


## True while the console is open or a text-entry control has keyboard focus,
## so build shortcuts do not steal keys from typing.
## Read-only query used by the Route Paint tool and other held-tool consumers.
func get_held_placeable_scene() -> PackedScene:
	return _selected_placeable_scene


func get_held_use_component() -> UseComponent:
	return _held_use_component


func _is_typing() -> bool:
	if hud_manager:
		var console := hud_manager.get_node_or_null("Console")
		if console and console.visible:
			return true

	var focus := get_viewport().gui_get_focus_owner()
	if focus == null or not focus.is_visible_in_tree():
		return false

	return focus is LineEdit or focus is TextEdit


func _process(_delta: float) -> void:
	if not _setup_done or player == null:
		return
	if _gun_rotating and (
		not Input.is_action_pressed("ui_rotate")
		or _gun_body == null
		or not is_instance_valid(_gun_body)
	):
		_stop_gun_rotate()

	# Both beams follow the render-frame camera/emitter and the interpolated
	# body, so they do not judder at the 30 Hz physics rate.
	if _camera != null:
		# Use the same interpolated time base for the camera/emitter and the
		# body. Mixing `global_transform` (physics frame) with the body's
		# interpolated transform made the beam swim during strafing/vertical
		# movement even though it was rebuilt every render frame.
		var camera_xform := _camera_render_transform()

		if _grab_body != null and is_instance_valid(_grab_body):
			var grab_point: Vector3 = (
				_grab_body.get_global_transform_interpolated() * _grab_local_point
			)
			_update_grab_line(
				camera_xform.origin - camera_xform.basis.z * 0.35,
				grab_point
			)

		if _gun_body != null and is_instance_valid(_gun_body):
			var gun_point: Vector3 = (
				_gun_body.get_global_transform_interpolated() * _gun_local_point
			)
			_update_gun_beam(_gun_muzzle_position(), gun_point)
		elif _gun_character != null and is_instance_valid(_gun_character):
			var character_point: Vector3 = (
				_gun_character.get_global_transform_interpolated()
				* _gun_local_point
			)
			_update_gun_beam(_gun_muzzle_position(), character_point)
		elif _gun_ragdoll != null and is_instance_valid(_gun_ragdoll):
			var ragdoll_point: Vector3 = _gun_ragdoll.call(
				"kinesis_anchor_point"
			)
			_update_gun_beam(_gun_muzzle_position(), ragdoll_point)

	if player.is_dead:
		_cancel_build_drag()
		_hide_placeable_ghost()
		_hide_ghost_block()
		_hide_stability_readout()
		if _held_use_component != null:
			_held_use_component.tool_preview_hidden()
		_stop_grab()
		end_gun_hold()
		_primary_use_held = false
		return

	if build_mode_active and not inventory_open:
		# Resolve the aimed face/zone first: the ghost preview picks the slab
		# variant and orientation from this same face data. While dragging an
		# area the face snapshot is already frozen, so skip the extra raycast.
		if not _area_active:
			_update_face_indicator()
		_update_ghost_block()
		_update_stability_readout(_delta)

		if _held_use_component != null and _camera != null:
			_held_use_component.tool_preview(
				player,
				_camera.global_position,
				-_camera.global_transform.basis.z
			)

		if (
			player.movement_enabled
			and Input.get_mouse_mode() == Input.MOUSE_MODE_CAPTURED
		):
			_update_build_drag(_delta)
		else:
			_cancel_build_drag()
	else:
		_hide_ghost_block()
		_hide_placeable_ghost()
		_hide_face_indicator()
		_hide_stability_readout()
		_cancel_build_drag()
		if _held_use_component != null:
			_held_use_component.tool_preview_hidden()

	if not player.movement_enabled:
		_cancel_build_drag()


## Both grabs run at the physics rate. They use separate bodies, so starting
## one releases the other.
func _physics_process(delta: float) -> void:
	_update_grab_spring()
	_update_gun_hold(delta)

	if (
		_primary_use_held
		and _held_use_component != null
		and _camera != null
	):
		_held_use_component.hold(
			player,
			_camera.global_position,
			-_camera.global_transform.basis.z,
			delta
		)


func _exit_tree() -> void:
	if _build_loop_tween != null and _build_loop_tween.is_valid():
		_build_loop_tween.kill()
	if _sfx_build_loop != null:
		_sfx_build_loop.stop()
	if is_instance_valid(ghost_area):
		ghost_area.queue_free()
	if is_instance_valid(_face_indicator):
		_face_indicator.queue_free()
	if is_instance_valid(_sublevel_area_preview):
		_sublevel_area_preview.queue_free()
	_stop_grab()
	end_gun_hold()
	if is_instance_valid(_grab_line):
		_grab_line.queue_free()
	if is_instance_valid(_gun_beam):
		_gun_beam.queue_free()
	_clear_placeable_ghost()
# --- Building & UI Integration ---
func _get_grid_map() -> NavGridMap:
	if not is_instance_valid(grid_map):
		grid_map = get_tree().get_first_node_in_group("grid_map") as NavGridMap
		if grid_map and grid_map.mesh_library:
			build_items = grid_map.mesh_library.get_item_list()
			_build_library_index()
			if hud_manager:
				hud_manager.setup_inventory(build_items, grid_map.mesh_library)
			_update_build_ui()
	if grid_map != null and not _stability_signals_connected:
		_stability_signals_connected = true
		grid_map.blocks_placed.connect(
			func(_cells: Array[Vector3i], _item: int) -> void:
				_stability_cache.clear()
		)
		grid_map.blocks_removed.connect(
			func(_cells: Array[Vector3i]) -> void:
				_stability_cache.clear()
		)
	return grid_map


## Cache item names by id so slab variants can be found by name at placement
## time without scanning the library every frame.
func _build_library_index() -> void:
	_library_name_to_id.clear()
	if grid_map == null or grid_map.mesh_library == null:
		return

	for id: int in grid_map.mesh_library.get_item_list():
		_library_name_to_id[
			String(grid_map.mesh_library.get_item_name(id))
		] = id

func _init_ghost_block() -> void:
	ghost_area = MultiMeshInstance3D.new()
	ghost_area.name = "PlacementGhost"
	ghost_area.top_level = true
	ghost_area.physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
	ghost_area.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF

	ghost_multimesh = MultiMesh.new()
	ghost_multimesh.transform_format = MultiMesh.TRANSFORM_3D
	ghost_multimesh.instance_count = 0
	ghost_area.multimesh = ghost_multimesh

	ghost_material = StandardMaterial3D.new()
	ghost_material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	ghost_material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	ghost_material.cull_mode = BaseMaterial3D.CULL_DISABLED
	ghost_material.albedo_color = PLACE_PREVIEW_COLOR
	ghost_material.render_priority = RenderOrder.BUILD_GHOST
	ghost_area.material_override = ghost_material

	ghost_cube_mesh = BoxMesh.new()
	ghost_cube_mesh.size = grid_map.cell_size if grid_map else Vector3.ONE * 1.5

	get_tree().current_scene.add_child.call_deferred(ghost_area)

	_face_material = StandardMaterial3D.new()
	_face_material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_face_material.vertex_color_use_as_albedo = true
	_face_material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_face_material.cull_mode = BaseMaterial3D.CULL_DISABLED
	_face_material.render_priority = RenderOrder.FACE_INDICATOR

	_face_indicator = MeshInstance3D.new()
	_face_indicator.name = "FaceIndicator"
	_face_indicator.top_level = true
	_face_indicator.physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
	_face_indicator.cast_shadow = (
		GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	)
	_face_indicator.material_override = _face_material
	_face_indicator.visible = false
	get_tree().current_scene.add_child.call_deferred(_face_indicator)

## Hover preview: one cell for the selected block, or nothing for placeables.
## During a drag the area preview is owned by _update_build_drag. The ghost is
## always drawn when there is a target; white means the click would change
## nothing (wrong tool for the cell, no selected block, player overlap, ...).
func _update_ghost_block() -> void:
	if _area_active:
		return

	if not grid_map:
		_get_grid_map()
		if not grid_map:
			_hide_ghost_block()
			return

	if _selected_placeable_scene:
		_hide_ghost_block()

		if _held_use_component != null:
			_hide_placeable_ghost()
			return

		var placeable_hit := _get_build_hit()
		if placeable_hit.is_empty():
			_hide_placeable_ghost()
			return

		if brush_mode:
			_show_brush_placeable_preview(placeable_hit)
			return

		_update_placeable_ghost(placeable_hit)
		return

	_hide_placeable_ghost()

	var hit := _get_build_hit()
	if not hit.is_empty():
		var sublevel := _sublevel_from_collider(hit.get("collider"))
		if sublevel != null:
			var clearing := build_tool == BuildTool.CLEAR
			var held: int = _current_build_item()
			# No ghost while the physics gun holds the body, while it is still
			# moving, or with an empty hand outside the clear tool. This is what
			# used to look like a flickering green/orange overlay on the blocks.
			if (
				_grab_body != null
				or _gun_body != null
				or _area_active
				or not sublevel.is_settled()
				or (held < 0 and not clearing)
			):
				_hide_ghost_block()
				return
			_hide_ghost_block()
			_show_sublevel_ghost(sublevel, hit)
			return
	_hide_sublevel_ghost()

	if hit.is_empty():
		_hide_ghost_block()
		return

	# An empty hand has no block ghost. Clear/Flatten can still act, but there
	# is nothing to preview until a block, placeable or palette is selected.
	var palette_id := _active_palette_id()
	if palette_id.is_empty() and _current_build_item() == -1:
		_hide_ghost_block()
		return

	if brush_mode:
		if (
			not palette_id.is_empty()
			and _palette_block_ids(palette_id).is_empty()
		):
			# Placeable-only palettes have no block preview; show the brush
			# footprint instead so the player can see what will be spawned.
			_show_brush_placeable_preview(hit)
			return

		var brush_face := _normal_to_cell(hit.normal)
		var target_cell := grid_map.get_hit_cell(hit.position, hit.normal)
		var target_item := int(grid_map.get_block_item(target_cell))
		var clearing := build_tool == BuildTool.CLEAR
		var volume := _brush_volume(
			target_cell,
			brush_face,
			target_item,
			-1,
			clearing
		)

		var selected := _current_build_item()
		var brush_needs_item := (
			build_tool != BuildTool.CLEAR
			and build_tool != BuildTool.FLATTEN
		)
		var brush_affected_cells: Array[Vector3i] = []
		if not (brush_needs_item and selected == -1):
			brush_affected_cells = _brush_affected(
				volume,
				target_cell,
				brush_face,
				target_item
			)

		var brush_no_op := brush_affected_cells.is_empty()

		if volume.is_empty():
			# Dynamic brushes can have no matching cells. Still show a ghost at
			# the target so the player can see the setting has a reachable aim.
			var fallback := target_cell + brush_face
			if grid_map.has_block(fallback):
				fallback = target_cell
			var fallback_cells: Array[Vector3i] = [fallback]
			volume = fallback_cells

		_show_area_preview(
			volume,
			build_tool == BuildTool.CLEAR and not brush_no_op,
			brush_no_op
		)
		return

	var face := _normal_to_cell(hit.normal)
	var hit_cell: Vector3i = grid_map.get_hit_cell(hit.position, hit.normal)
	var cell := _placement_anchor(hit_cell, face)
	var needs_item := (
		build_tool != BuildTool.CLEAR
		and build_tool != BuildTool.FLATTEN
	)
	var one: Array[Vector3i] = [cell]
	var affected: Array[Vector3i] = []
	if not (needs_item and _current_build_item() == -1):
		affected = _tool_affected(one, hit_cell, face)
	var no_op := affected.is_empty()
	if _cell_overlaps_player(cell):
		no_op = true
	_show_area_preview(one, build_tool == BuildTool.CLEAR and not no_op, no_op)

## Brush-mode preview for placeables and placeable-only palettes: show the
## footprint columns instead of a single placeable model.
func _show_brush_placeable_preview(hit: Dictionary) -> void:
	_hide_placeable_ghost()
	var face := _normal_to_cell(hit.normal)
	var target_cell := grid_map.get_hit_cell(hit.position, hit.normal)
	var target_item := int(grid_map.get_block_item(target_cell))
	var clearing := build_tool == BuildTool.CLEAR
	var volume := _brush_volume(
		target_cell,
		face,
		target_item,
		-1,
		clearing
	)

	var cells: Array[Vector3i] = []
	for column: Vector2i in _volume_columns(volume):
		cells.append(Vector3i(column.x, target_cell.y, column.y))

	var no_op := cells.is_empty()
	if (
		not no_op
		and _selected_placeable_scene != null
		and _placeable_scene_requires_support(_selected_placeable_scene)
		and not _placeable_has_voxel_support(hit)
	):
		no_op = true
	_show_area_preview(cells, false, no_op)


func _hide_ghost_block() -> void:
	if ghost_area:
		ghost_area.visible = false
	_hide_sublevel_ghost()
	_preview_cells.clear()
	_preview_destroying = false
	_preview_item = -1
	_preview_orientation = -1


## Builds the translucent placeable ghost once per selected scene. Only
## MeshInstance3D/Sprite3D nodes are copied, so no scene script ever runs.
func _ensure_placeable_ghost(scene: PackedScene) -> void:
	if _placeable_ghost_scene == scene and is_instance_valid(_placeable_ghost):
		return

	_clear_placeable_ghost()
	_placeable_ghost_scene = scene

	if scene == null:
		return

	var temp := scene.instantiate()
	_placeable_ghost_offset = _scene_grid_offset(temp)
	_placeable_ghost_requires_support = _placeable_requires_support(temp)
	_placeable_ghost_is_foliage = temp.is_in_group("foliage")
	_placeable_ghost_yaw = 0.0
	_placeable_ghost_base_basis = Basis.IDENTITY

	if _placeable_ghost_is_foliage and randomize_foliage_yaw:
		_placeable_ghost_yaw = randf() * TAU

	var holder := Node3D.new()
	holder.name = "PlaceableGhost"
	holder.top_level = true
	holder.physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
	if temp is Node3D:
		var temp_3d := temp as Node3D
		_placeable_ghost_base_basis = temp_3d.transform.basis
		holder.transform = Transform3D(_placeable_ghost_base_basis, Vector3.ZERO)

	_copy_ghost_visuals(temp, holder, Transform3D.IDENTITY)
	temp.free()

	if _placeable_ghost_blocked_material == null:
		_placeable_ghost_blocked_material = StandardMaterial3D.new()
		_placeable_ghost_blocked_material.transparency = (
			BaseMaterial3D.TRANSPARENCY_ALPHA
		)
		_placeable_ghost_blocked_material.shading_mode = (
			BaseMaterial3D.SHADING_MODE_UNSHADED
		)
		_placeable_ghost_blocked_material.cull_mode = (
			BaseMaterial3D.CULL_DISABLED
		)
		_placeable_ghost_blocked_material.albedo_color = Color(
			1.0, 0.18, 0.12, 0.55
		)

	_placeable_ghost = holder
	_placeable_ghost_blocked = false
	get_tree().current_scene.add_child(holder)
	holder.visible = false


func _copy_ghost_visuals(
	source: Node,
	target: Node3D,
	parent_xform: Transform3D
) -> void:
	for child in source.get_children():
		var child_xform: Transform3D = parent_xform

		if child is Node3D:
			child_xform = parent_xform * (child as Node3D).transform

		if child is MeshInstance3D:
			var source_mesh := child as MeshInstance3D
			if source_mesh.mesh != null:
				var mesh_copy := MeshInstance3D.new()
				mesh_copy.mesh = source_mesh.mesh
				mesh_copy.transform = child_xform
				mesh_copy.material_override = source_mesh.material_override
				mesh_copy.transparency = 0.55
				mesh_copy.cast_shadow = (
					GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
				)
				target.add_child(mesh_copy)
		elif child is Sprite3D:
			var source_sprite := child as Sprite3D
			var sprite_copy := Sprite3D.new()
			sprite_copy.texture = source_sprite.texture
			sprite_copy.pixel_size = source_sprite.pixel_size
			sprite_copy.billboard = source_sprite.billboard
			sprite_copy.shaded = false
			sprite_copy.double_sided = source_sprite.double_sided
			sprite_copy.alpha_cut = source_sprite.alpha_cut
			sprite_copy.texture_filter = source_sprite.texture_filter
			sprite_copy.transform = child_xform
			sprite_copy.transparency = 0.55
			sprite_copy.cast_shadow = (
				GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			)
			target.add_child(sprite_copy)

		_copy_ghost_visuals(child, target, child_xform)


func _update_placeable_ghost(hit: Dictionary) -> void:
	_ensure_placeable_ghost(_selected_placeable_scene)

	if _placeable_ghost == null:
		return

	var sublevel := _sublevel_from_collider(hit.get("collider"))
	if sublevel != null:
		var face := _local_face_normal(sublevel, hit.normal)
		var hit_cell := _sublevel_hit_cell(sublevel, hit)
		var target := hit_cell + face
		var world_pos := sublevel.to_global(
			sublevel.cell_center_local(target)
		)
		var spin := _manual_rotation * PI * 0.5
		if _placeable_ghost_is_foliage:
			spin += _placeable_ghost_yaw
		var sub_normal: Vector3 = (
			sublevel.global_transform.basis.inverse()
			* (hit.get("normal", Vector3.UP) as Vector3)
		).normalized()
		_placeable_ghost.global_transform = Transform3D(
			sublevel.global_transform.basis
			* _placeable_basis_for_hit(
				{"normal": sub_normal},
				spin,
				_placeable_ghost_base_basis
			),
			world_pos
		)
		_placeable_ghost.visible = true

		var normal: Vector3 = hit.get("normal", Vector3.UP)
		var has_support: bool = (
			not _placeable_ghost_requires_support
			or normal.y > 0.5
		)
		var is_blocked: bool = not has_support
		if is_blocked != _placeable_ghost_blocked:
			_placeable_ghost_blocked = is_blocked
			_set_ghost_blocked(_placeable_ghost, is_blocked)
		return

	_placeable_ghost.global_position = _placeable_grid_position(
		_placeable_ghost_offset,
		hit
	)
	var ghost_spin := _manual_rotation * PI * 0.5
	if _placeable_ghost_is_foliage:
		ghost_spin += _placeable_ghost_yaw
	_placeable_ghost.basis = _placeable_basis_for_hit(
		hit,
		ghost_spin,
		_placeable_ghost_base_basis
	)
	_placeable_ghost.visible = true

	var supported := (
		not _placeable_ghost_requires_support
		or _placeable_has_voxel_support(hit)
	)
	var blocked := not supported
	if blocked != _placeable_ghost_blocked:
		_placeable_ghost_blocked = blocked
		_set_ghost_blocked(_placeable_ghost, blocked)


func _set_ghost_blocked(node: Node, blocked: bool) -> void:
	for child in node.get_children():
		if child is GeometryInstance3D:
			(child as GeometryInstance3D).material_overlay = (
				_placeable_ghost_blocked_material if blocked else null
			)
		_set_ghost_blocked(child, blocked)


func _hide_placeable_ghost() -> void:
	if _placeable_ghost != null and is_instance_valid(_placeable_ghost):
		_placeable_ghost.visible = false


func _clear_placeable_ghost() -> void:
	if _placeable_ghost != null and is_instance_valid(_placeable_ghost):
		# Do not remove/free the ghost synchronously: _exit_tree can run while
		# the scene tree is already removing children, and remove_child() then
		# errors with "Parent node is busy adding/removing children". Hiding and
		# queueing the node keeps normal ghost swaps visually clean and lets the
		# tree remove it at a safe point during shutdown.
		_placeable_ghost.visible = false
		_placeable_ghost.queue_free()
	_placeable_ghost = null
	_placeable_ghost_scene = null


## Foliage must sit on a voxel top face; other placeables opt in with
## `requires_voxel_below`.
func _placeable_requires_support(instance: Node) -> bool:
	if instance == null:
		return false
	if instance.is_in_group("foliage"):
		return true
	if "requires_voxel_below" in instance:
		return bool(instance.get("requires_voxel_below"))
	return false


func _placeable_has_voxel_support(hit: Dictionary) -> bool:
	if grid_map == null:
		return false

	var normal: Vector3 = hit.get("normal", Vector3.DOWN)
	if normal.y <= 0.5:
		return false
	if not _is_grid_collider(hit.get("collider")):
		return false

	var support_cell: Vector3i = grid_map.get_hit_cell(
		hit.get("position", Vector3.ZERO),
		normal
	)
	return grid_map.get_block_item(support_cell) != GridMap.INVALID_CELL_ITEM


func _scene_grid_offset(instance: Node) -> Vector2:
	if instance != null and "grid_xz_offset" in instance:
		var value: Variant = instance.get("grid_xz_offset")
		if value is Vector2:
			return value
	return Vector2.ZERO


## Five-part overlay on the block face under the crosshair: an inset centre
## square plus one trapezoid per face edge. The region under the crosshair is
## highlighted. The axes are fixed per face (not camera-relative), so the
## overlay stays static on the voxel while its zones still read correctly from
## the face's outside.
func _update_face_indicator() -> void:
	if _face_indicator == null:
		return

	if _held_use_component != null and _held_use_component.get("hide_face_indicator") == true:
		_hide_face_indicator()
		return

	if not grid_map:
		_get_grid_map()
		if not grid_map:
			_hide_face_indicator()
			return

	var hit := _get_build_hit()
	if hit.is_empty():
		_hide_face_indicator()
		return

	var sublevel := _sublevel_from_collider(hit.get("collider"))
	if sublevel != null:
		_update_sublevel_face_indicator(sublevel, hit)
		return

	if not _is_grid_collider(hit.collider):
		_hide_face_indicator()
		return

	var axis: Vector3 = hit.normal
	if absf(axis.x) > 0.5:
		axis = Vector3(signf(axis.x), 0.0, 0.0)
	elif absf(axis.y) > 0.5:
		axis = Vector3(0.0, signf(axis.y), 0.0)
	elif absf(axis.z) > 0.5:
		axis = Vector3(0.0, 0.0, signf(axis.z))
	else:
		_hide_face_indicator()
		return

	var cell: Vector3i = grid_map.get_hit_cell(hit.position, axis)
	var size: Vector3 = grid_map.cell_size
	var center: Vector3 = _cell_preview_origin(cell)
	var face_center: Vector3 = center + axis * (
		absf(size.dot(axis)) * 0.5 + 0.004
	)

	# Static face-local axes. For vertical faces the local "right" is the
	# direction that appears right when looking at that face from outside;
	# horizontal faces use a fixed world tangent so they never spin with the
	# camera.
	var tangent_u: Vector3

	if absf(axis.y) > 0.5:
		tangent_u = Vector3.RIGHT
	else:
		tangent_u = Vector3.UP.cross(axis).normalized()

	var tangent_v: Vector3 = axis.cross(tangent_u).normalized()

	var half_u: float = absf(size.dot(tangent_u)) * 0.5
	var half_v: float = absf(size.dot(tangent_v)) * 0.5

	var offset: Vector3 = hit.position - face_center
	var u: float = clampf(
		offset.dot(tangent_u) / maxf(half_u, 0.0001),
		-1.0,
		1.0
	)
	var v: float = clampf(
		offset.dot(tangent_v) / maxf(half_v, 0.0001),
		-1.0,
		1.0
	)

	var zone: int = _face_zone_for_uv(u, v)

	_last_face_info = {
		"axis": axis,
		"cell": cell,
		"tangent_u": tangent_u,
		"tangent_v": tangent_v,
		"u": u,
		"v": v,
		"zone": zone,
	}

	var key := "%d:%d:%d|%d|%d" % [
		cell.x,
		cell.y,
		cell.z,
		int(axis.x + axis.y * 2.0 + axis.z * 3.0),
		zone,
	]

	if key != _face_key or _face_indicator.mesh == null:
		_face_key = key
		_build_face_mesh(zone)

	# The mesh is a unit face; this transform maps it onto the aimed face.
	_face_indicator.transform = Transform3D(
		Basis(
			tangent_u * half_u,
			tangent_v * half_v,
			axis
		),
		face_center
	)
	_face_indicator.visible = true


func _hide_face_indicator() -> void:
	_face_key = ""
	_last_face_info.clear()
	if _face_indicator != null:
		_face_indicator.visible = false


# --- Aimed-block stability readout -----------------------------------------


func _update_stability_readout(delta: float) -> void:
	if not is_instance_valid(grid_map):
		_get_grid_map()

	if grid_map == null or not grid_map.stability_enabled:
		_hide_stability_readout()
		return

	# The readout is part of the build HUD: show it while a placement ghost is
	# up, or whenever the structural overlay is enabled. An empty hand walking
	# around stays clean.
	var show := grid_map.stability_debug
	if not show and is_instance_valid(ghost_area):
		show = ghost_area.visible
	if not show:
		_hide_stability_readout()
		return

	var cell: Vector3i = _last_face_info.get("cell", STABILITY_SENTINEL)

	if cell == STABILITY_SENTINEL:
		_hide_stability_readout()
		return

	if cell != _stability_pending:
		# The cursor is still moving; wait for it to rest instead of paying for
		# a window evaluation on every cell it crosses.
		_stability_pending = cell
		_stability_timer = 0.0
		_hide_stability_label_only()
		return

	_stability_timer += delta
	if _stability_timer < STABILITY_READOUT_DELAY:
		return

	if not _stability_cache.has(cell):
		if _stability_cache.size() >= STABILITY_CACHE_LIMIT:
			_stability_cache.clear()
		_stability_cache[cell] = grid_map.get_stability(cell)

	_show_stability(cell, int(_stability_cache[cell]))


func _show_stability(cell: Vector3i, value: int) -> void:
	if value < 0 or not is_instance_valid(grid_map):
		_hide_stability_label_only()
		return

	var item: int = grid_map.get_block_item(cell)
	if item < 0:
		_hide_stability_label_only()
		return

	var item_name := ""
	if grid_map.mesh_library != null:
		item_name = String(grid_map.mesh_library.get_item_name(item))
	var reach: int = BLOCK_MATERIALS.stability_reach_for_item(item_name)

	var label = _ensure_stability_label()
	_stability_cell = cell
	label.show_value(value, reach)

	label.global_position = (
		grid_map.map_to_local(cell) + Vector3(0.0, grid_map.cell_size.y * 0.85, 0.0)
	)


func _ensure_stability_label():
	if is_instance_valid(_stability_label):
		return _stability_label

	_stability_label = STABILITY_READOUT.new()
	_stability_label.name = "StabilityReadout"
	player.add_child(_stability_label)
	return _stability_label


func _hide_stability_label_only() -> void:
	if is_instance_valid(_stability_label):
		_stability_label.hide_value()


func _hide_stability_readout() -> void:
	_stability_pending = STABILITY_SENTINEL
	_stability_cell = STABILITY_SENTINEL
	_stability_timer = 0.0
	_hide_stability_label_only()


## Classifies a point on the aimed face into the same five zones the mesh draws.
## `u` grows along tangent_u (face-right) and `v` along tangent_v (face-up), both
## measured from the face centre in the range -1..1.
func _face_zone_for_uv(u: float, v: float) -> int:
	if absf(u) <= FACE_ZONE_INNER and absf(v) <= FACE_ZONE_INNER:
		return FACE_ZONE_CENTER

	if absf(u) >= absf(v):
		return FACE_ZONE_RIGHT if u > 0.0 else FACE_ZONE_LEFT

	return FACE_ZONE_TOP if v > 0.0 else FACE_ZONE_BOTTOM


## Unit-coordinate mesh for the current zone. The node transform maps local
## (x, y) onto the face's fixed axes. Quads are indexed by `FACE_ZONE_*`, which
## is the same classification `_face_zone_for_uv()` performs, so the highlighted
## quad always contains the crosshair.
func _build_face_mesh(zone: int) -> void:
	var inner: float = FACE_ZONE_INNER
	var base_color := Color(1.0, 1.0, 1.0, 0.14)
	var active_color := Color(0.35, 0.85, 1.0, 0.55)

	# Zone id -> quad in local face space. Keep these in the same order as the
	# FACE_ZONE_* constants: centre, right (+u), left (-u), top (+v), bottom (-v).
	var quads: Array = []
	quads.resize(5)
	quads[FACE_ZONE_CENTER] = [
		Vector2(-inner, -inner), Vector2(inner, -inner),
		Vector2(inner, inner), Vector2(-inner, inner),
	]
	quads[FACE_ZONE_RIGHT] = [
		Vector2(inner, -inner), Vector2(1.0, -1.0),
		Vector2(1.0, 1.0), Vector2(inner, inner),
	]
	quads[FACE_ZONE_LEFT] = [
		Vector2(-1.0, -1.0), Vector2(-inner, -inner),
		Vector2(-inner, inner), Vector2(-1.0, 1.0),
	]
	quads[FACE_ZONE_TOP] = [
		Vector2(-1.0, 1.0), Vector2(1.0, 1.0),
		Vector2(inner, inner), Vector2(-inner, inner),
	]
	quads[FACE_ZONE_BOTTOM] = [
		Vector2(-inner, -inner), Vector2(inner, -inner),
		Vector2(1.0, -1.0), Vector2(-1.0, -1.0),
	]

	var tool := SurfaceTool.new()
	tool.begin(Mesh.PRIMITIVE_TRIANGLES)

	for index in quads.size():
		var color: Color = active_color if index == zone else base_color
		var points: Array = []

		for point in quads[index]:
			points.append(Vector3(point.x, point.y, 0.0))

		for vertex_index: int in [0, 1, 2, 0, 2, 3]:
			tool.set_color(color)
			tool.add_vertex(points[vertex_index])

	tool.generate_normals()
	_face_indicator.mesh = tool.commit()


## Starts a drag selection. The anchor cell is fixed here; the far corner
## follows the cursor until the button is released.
func _start_build_hold(placing: bool) -> void:
	if _area_active:
		return

	# Brush mode is a single-click action in both directions: no hold, no
	# stretch, no drag. Breaking removes the same brush shape instead of
	# falling back to the rectangular drag plane.
	if brush_mode:
		_apply_brush(not placing)
		return

	if placing:
		_place_held = true
	else:
		_break_held = true

	_begin_area(not placing)

func _begin_area(destroying: bool) -> void:
	if not grid_map:
		_get_grid_map()
		if not grid_map:
			return

	_area_source_item = -1
	_area_source_color = -1
	_area_resolved_item = -1
	_area_resolved_orientation = 0
	_area_placeable_scene = null
	_area_placeable_hit = {}
	_area_palette_id = ""
	_area_anchor_hit = {}

	if not destroying:
		_reroll_palette_preview()

	var active_palette := _active_palette_id()
	if not destroying and not _selected_placeable_scene:
		var needs_item := (
			build_tool != BuildTool.CLEAR
			and build_tool != BuildTool.FLATTEN
		)
		if active_palette.is_empty():
			if needs_item and _current_build_item() == -1:
				return
		elif hud_manager.get_palette_entries(active_palette).is_empty():
			return

	if not destroying and _held_use_component != null:
		return

	if _hand != null:
		_hand.call("play_place_swing" if not destroying else "play_break_swing")

	var hit := _get_build_hit()
	if hit.is_empty():
		return

	if not destroying:
		_area_palette_id = active_palette
		_area_anchor_hit = hit.duplicate()

	# Refresh the face/zone for this exact click before the preview resolves
	# the slab variant from it.
	_update_face_indicator()
	_area_face_info = _last_face_info.duplicate()

	var hit_cell: Vector3i = grid_map.get_hit_cell(hit.position, hit.normal)
	_area_face = _normal_to_cell(hit.normal)
	_area_target_cell = hit_cell
	_area_target_item = int(grid_map.get_block_item(hit_cell))

	if destroying:
		# Start a removal area over either a block or a placeable. The area
		# completion removes grid blocks in the cells plus any placeables whose
		# centres fall inside the stretched footprint.
		var placeable := _find_placeable_ancestor(hit.collider)
		if placeable is Node3D:
			_area_anchor = grid_map.local_to_map(
				grid_map.to_local((placeable as Node3D).global_position)
			)
		elif _is_grid_collider(hit.collider):
			_area_anchor = hit_cell
		else:
			return
	else:
		if _selected_placeable_scene:
			_area_placeable_scene = _selected_placeable_scene
			_area_placeable_hit = hit.duplicate()
			_area_anchor = grid_map.get_place_cell(hit.position, hit.normal)
			_hide_placeable_ghost()
			if (
				_placeable_scene_requires_support(_area_placeable_scene)
				and not _placeable_has_voxel_support(hit)
			):
				_play_sfx(_sfx_build_cancel, 1.0, 1.0)
				_area_placeable_scene = null
				_area_placeable_hit = {}
				return
		else:
			_area_anchor = _placement_anchor(hit_cell, _area_face)

	_area_destroying = destroying
	_area_active = true
	_area_target = _area_anchor

	if _hand != null:
		_hand.call("set_shaking", true)

	# The first cell is one corner. The axis toggle chooses a floor or a wall;
	# the cursor then selects the opposite corner on that plane.
	_area_plane_point = _cell_preview_origin(_area_anchor)
	_area_plane_axis = _current_plane_axis()
	_area_plane_normal = _plane_normal_for_axis(_area_plane_axis)

	# Freeze the initial placement's variant and orientation for the whole
	# drag. Moving the cursor across faces or enlarging the area must not
	# rotate stairs/slabs or swap their downside.
	_area_source_item = -1
	_area_source_color = -1
	_area_resolved_item = -1
	_area_resolved_orientation = 0
	if not destroying and _area_placeable_scene == null and _area_palette_id.is_empty():
		_area_source_item = _current_build_item()
		_area_source_color = _current_build_color()
		if _area_source_item != -1:
			var locked := _resolve_placement(
				_area_source_item,
				[_area_anchor]
			)
			_area_resolved_item = int(locked["item"])
			_area_resolved_orientation = int(locked["orientation"])

	# Start as a single-cell click. The drag only unlocks after a deliberate
	# hold, so a normal click cannot accidentally place a whole line.
	_hold_time = 0.0
	_drag_unlocked = false
	_area_target = _area_anchor
	_area_cells = _collect_area_cells(
		_area_anchor,
		_area_anchor,
		_area_destroying
	)
	_preview_item = -1
	var begin_no_op := not _area_will_change(
		_area_cells,
		_area_target_cell,
		_area_face
	)
	_show_area_preview(
		_area_cells,
		_area_destroying or (build_tool == BuildTool.CLEAR and not begin_no_op),
		begin_no_op
	)
	_area_last_size = _area_cells_size_key(_area_cells)

## Grows/shrinks the selection after the press has been held long enough.
func _update_build_drag(delta: float) -> void:
	if not _area_active:
		return

	if not _drag_unlocked:
		_hold_time += delta
		if _hold_time < build_hold_delay:
			return
		_drag_unlocked = true
		# A quick click never reaches this point, so the loop only plays
		# once the press has become a real hold/stretch.
		_start_build_loop()

	_refresh_area_target()

func _refresh_area_target(force: bool = false) -> void:
	if not _area_active or not grid_map:
		return

	if _area_sublevel != null:
		_refresh_sublevel_area_target(force)
		return

	# The far corner comes from the drag plane, not from a surface hit, so the
	# selection can continue over empty space.
	var projected: Variant = _ray_plane_point(
		_area_plane_point,
		_area_plane_normal
	)

	if projected == null:
		return

	var cell: Vector3i = _cell_from_plane_point(
		projected,
		_area_plane_axis
	)
	cell = _clamp_area_target(_area_anchor, cell)

	if not force and cell == _area_target:
		return

	_area_target = cell
	_area_cells = _collect_area_cells(_area_anchor, cell, _area_destroying)

	var size_key: Vector3i = _area_cells_size_key(_area_cells)
	if size_key != _area_last_size:
		var new_volume: int = _area_size_volume(size_key)
		var old_volume: int = _area_size_volume(_area_last_size)
		_area_last_size = size_key
		if new_volume >= old_volume:
			_play_build_increment(1.02, 1.10)
		else:
			# Shrinking the ghost drops the cue's pitch so it reads as
			# "taking blocks away" rather than adding them.
			_play_build_increment(0.82, 0.90)

	# Stronger vibration as the drag covers more blocks.
	if _hand != null:
		_hand.call("set_shaking", true, _area_cells.size())

	var no_op := not _area_will_change(
		_area_cells,
		_area_target_cell,
		_area_face
	)
	_show_area_preview(
		_area_cells,
		_area_destroying or (build_tool == BuildTool.CLEAR and not no_op),
		no_op
	)

## Null when the view is parallel to the plane or the plane is behind.
func _ray_plane_point(plane_point: Vector3, plane_normal: Vector3) -> Variant:
	var from: Vector3 = _camera.global_position
	var direction: Vector3 = -_camera.global_transform.basis.z
	var denominator: float = direction.dot(plane_normal)

	if absf(denominator) < 0.0001:
		return null

	var distance: float = (
		(plane_point - from).dot(plane_normal) / denominator
	)

	if distance <= 0.0:
		return null

	return from + direction * minf(distance, 10000.0)

## Cell under a point on the drag plane. `pin_axis` is the axis perpendicular
## to the plane; it stays on the anchor so the selection never leaves its layer.
func _cell_from_plane_point(world_point: Vector3, pin_axis: int) -> Vector3i:
	var local_point: Vector3 = grid_map.to_local(world_point)

	# Nudge exactly-on-boundary points 1 mm toward the anchor cell so a
	# cursor sitting on a cell edge does not silently grow the selection.
	var anchor_center: Vector3 = grid_map.to_local(
		_cell_preview_origin(_area_anchor)
	)
	local_point = local_point.move_toward(anchor_center, 0.001)
	var cell: Vector3i = grid_map.local_to_map(local_point)

	match pin_axis:
		0:
			cell.x = _area_anchor.x
		1:
			cell.y = _area_anchor.y
		2:
			cell.z = _area_anchor.z

	return cell

func _toggle_build_plane() -> void:
	build_plane = (
		BuildPlane.WALL
		if build_plane == BuildPlane.FLOOR
		else BuildPlane.FLOOR
	)

	if hud_manager:
		hud_manager.show_build_notice(
			"Build Axis: %s"
			% ("Floor" if build_plane == BuildPlane.FLOOR else "Wall")
		)

	# If a drag is already in progress, keep its anchor and re-project it onto
	# the newly selected plane.
	if _area_active:
		_area_plane_point = _cell_preview_origin(_area_anchor)
		_area_plane_axis = _current_plane_axis()
		_area_plane_normal = _plane_normal_for_axis(_area_plane_axis)
		_refresh_area_target(true)


func _current_plane_axis() -> int:
	if build_plane == BuildPlane.FLOOR:
		return 1

	# A wall faces the camera. Pick the dominant horizontal view axis so the
	# wall can be oriented along either world direction.
	var forward: Vector3 = -_camera.global_transform.basis.z
	var local_forward: Vector3 = (
		grid_map.global_transform.basis.inverse() * forward
	)

	if absf(local_forward.x) >= absf(local_forward.z):
		return 0

	return 2


func _plane_normal_for_axis(axis: int) -> Vector3:
	var local_normal := Vector3.ZERO
	local_normal[axis] = 1.0
	return (grid_map.global_transform.basis * local_normal).normalized()

func _finish_area() -> void:
	if not _area_active:
		return

	if _area_sublevel != null:
		_finish_sublevel_area()
		return

	# Only refresh to the release position if the drag actually unlocked.
	# A quick click stays exactly on its one-cell anchor.
	if _drag_unlocked:
		_refresh_area_target(true)

	_area_active = false
	_drag_unlocked = false
	_hold_time = 0.0
	_area_last_size = Vector3i.ZERO
	_stop_build_loop()

	if _hand != null:
		_hand.call("set_shaking", false)

	var cells: Array[Vector3i] = []
	cells.append_array(_area_cells)
	_area_cells.clear()
	_hide_ghost_block()

	var source_item := _area_source_item
	var source_color := _area_source_color
	var resolved_item := _area_resolved_item
	var resolved_orientation := _area_resolved_orientation
	var area_placeable_scene := _area_placeable_scene
	var area_placeable_hit := _area_placeable_hit
	var area_palette_id := _area_palette_id
	var area_anchor_hit := _area_anchor_hit
	_area_source_item = -1
	_area_source_color = -1
	_area_resolved_item = -1
	_area_resolved_orientation = 0
	_area_placeable_scene = null
	_area_placeable_hit = {}
	_area_palette_id = ""
	_area_anchor_hit = {}

	if cells.is_empty():
		return

	if _area_destroying:
		grid_map.remove_blocks(cells)
		_remove_placeables_in_cells(cells)
		_play_sfx(_sfx_land, 0.7, 0.9)
	elif area_placeable_scene != null:
		var placeable_cells := _pattern_cells(cells)
		if not placeable_cells.is_empty():
			_spawn_placeables_in_cells(
				area_placeable_scene,
				placeable_cells,
				area_placeable_hit
			)
			_play_sfx(_sfx_land, 1.0, 1.2)
	elif not area_palette_id.is_empty():
		_finish_palette_area(area_palette_id, cells, area_anchor_hit)
	else:
		var selected: int = (
			source_item
			if source_item != -1
			else _current_build_item()
		)

		if selected != -1:
			var water_kind := _water_kind_for_item(selected)
			if not water_kind.is_empty():
				var water := _get_water_system()
				if water != null:
					water.place(cells, water_kind)
					if not cells.is_empty():
						GlobalData.report_environment_change(
							grid_map.to_global(grid_map.map_to_local(cells[0])),
							"water_placed",
							{"cells": cells, "water_kind": water_kind}
						)
					_play_sfx(_sfx_land, 1.1, 1.3)
					_reroll_palette_preview()
					if _hand != null:
						_hand.call("play_impact")
				return

		# The normal stretch/drag uses the same Tool and Placement as brushes.
		_apply_tool_to_cells(
			cells,
			_area_target_cell,
			_area_face,
			_area_target_item,
			resolved_item,
			resolved_orientation,
			-1,
			source_color
		)

	if _hand != null:
		_hand.call("play_impact")

func _cancel_build_drag() -> void:
	var was_holding: bool = _area_active or _place_held or _break_held
	_stop_build_loop()
	_area_last_size = Vector3i.ZERO
	if was_holding:
		_play_sfx(_sfx_build_cancel, 0.97, 1.03)

	_place_held = false
	_break_held = false
	_area_active = false
	_area_destroying = false
	_area_sublevel = null
	_hold_time = 0.0
	_drag_unlocked = false
	_area_cells.clear()
	_area_face_info.clear()
	_area_source_item = -1
	_area_source_color = -1
	_area_resolved_item = -1
	_area_resolved_orientation = 0
	_area_placeable_scene = null
	_area_placeable_hit = {}
	_area_palette_id = ""
	_area_anchor_hit = {}
	_hide_ghost_block()
	_hide_sublevel_ghost()

	if _hand != null:
		_hand.call("set_shaking", false)

## Keeps a huge drag from turning into an unbounded plane. The far corner is
## scaled toward the anchor uniformly, found with a small binary search so a
## near-parallel view cannot produce a millions-of-cells loop.
func _clamp_area_target(anchor: Vector3i, target: Vector3i) -> Vector3i:
	var delta: Vector3i = target - anchor
	var limit: int = maxi(max_build_area_volume, 1)

	# Cap each axis before multiplying, so a far projection cannot overflow
	# the volume calculation.
	var extents := Vector3i(
		mini(absi(delta.x) + 1, limit),
		mini(absi(delta.y) + 1, limit),
		mini(absi(delta.z) + 1, limit)
	)

	if extents.x * extents.y * extents.z > limit:
		var low: float = 0.0
		var high: float = 1.0

		for step in 24:
			var mid: float = (low + high) * 0.5
			var volume: int = (
				maxi(1, floori(extents.x * mid))
				* maxi(1, floori(extents.y * mid))
				* maxi(1, floori(extents.z * mid))
			)

			if volume <= limit:
				low = mid
			else:
				high = mid

		extents = Vector3i(
			maxi(1, floori(extents.x * low)),
			maxi(1, floori(extents.y * low)),
			maxi(1, floori(extents.z * low))
		)

	var direction := Vector3i(
		clampi(delta.x, -1, 1),
		clampi(delta.y, -1, 1),
		clampi(delta.z, -1, 1)
	)

	return anchor + Vector3i(
		direction.x * (extents.x - 1),
		direction.y * (extents.y - 1),
		direction.z * (extents.z - 1)
	)

## Collects the flat rectangle between the two corners. Only the two axes of
## the drag plane vary; the axis perpendicular to it stays on the anchor.
func _collect_area_cells(
	anchor: Vector3i,
	target: Vector3i,
	_destroying: bool
) -> Array[Vector3i]:
	var cells: Array[Vector3i] = []
	var axes: Array[int] = []

	for axis in 3:
		if axis != _area_plane_axis:
			axes.append(axis)

	var low_a: int = mini(anchor[axes[0]], target[axes[0]])
	var high_a: int = maxi(anchor[axes[0]], target[axes[0]])
	var low_b: int = mini(anchor[axes[1]], target[axes[1]])
	var high_b: int = maxi(anchor[axes[1]], target[axes[1]])

	for a in range(low_a, high_a + 1):
		for b in range(low_b, high_b + 1):
			var cell: Vector3i = anchor
			cell[axes[0]] = a
			cell[axes[1]] = b
			cell[_area_plane_axis] = anchor[_area_plane_axis]

			# The Tool decides which cells change (Fill/Place/Replace/Clear/
			# Overlay/Flatten), so the rectangle keeps every cell. The ghost and
			# preview therefore always show the full stretched plane.
			cells.append(cell)

	return cells

## Applies the left build-tab settings. Called by the panel on every change.
func set_build_settings(settings: Dictionary) -> void:
	brush_mode = bool(settings.get("brush_mode", brush_mode))
	brush_kind = int(settings.get("brush_kind", brush_kind))
	build_tool = int(settings.get("tool", build_tool))
	placement_mode = int(settings.get("placement", placement_mode))
	var raw_params: Variant = settings.get(
		"brush_params",
		brush_params
	)
	var params: Vector3i = (
		raw_params if raw_params is Vector3i else brush_params
	)
	brush_params = _clamp_brush_params(brush_kind, params)
	brush_pattern = int(settings.get("pattern", brush_pattern))
	placeable_align_to_normal = bool(
		settings.get("placeable_align_to_normal", placeable_align_to_normal)
	)

	# Switching modes mid-stroke must not leave an old fill/replace preview
	# running with the new settings.
	_cancel_build_drag()
	_preview_orientation = -1
	_hide_ghost_block()


func _clamp_brush_params(kind: int, params: Vector3i) -> Vector3i:
	match kind:
		BrushKind.CUBOID:
			return Vector3i(
				clampi(params.x, 1, 32),
				clampi(params.y, 1, 32),
				clampi(params.z, 1, 32)
			)
		BrushKind.SPHERE:
			return Vector3i(clampi(params.x, 1, 10), 0, 0)
		BrushKind.CYLINDER:
			return Vector3i(
				clampi(params.x, 1, 8),
				clampi(params.y, 1, 8),
				0
			)
		_:
			return Vector3i(clampi(params.x, 1, 10), 0, 0)


## Local cell offsets for the current brush, centred on the target block.
func _brush_positions() -> Array[Vector3i]:
	match brush_kind:
		BrushKind.CUBOID:
			return _cuboid_positions()
		BrushKind.SPHERE:
			return _sphere_positions()
		BrushKind.CYLINDER:
			return _cylinder_positions()
	return []


func _cuboid_positions() -> Array[Vector3i]:
	var width := clampi(brush_params.x, 1, 32)
	var height := clampi(brush_params.y, 1, 32)
	var length := clampi(brush_params.z, 1, 32)
	var result: Array[Vector3i] = []
	for x in range(-floori((width - 1) * 0.5), floori(width * 0.5) + 1):
		for y in range(-floori((height - 1) * 0.5), floori(height * 0.5) + 1):
			for z in range(-floori((length - 1) * 0.5), floori(length * 0.5) + 1):
				result.append(Vector3i(x, y, z))
	return result


func _sphere_positions() -> Array[Vector3i]:
	var radius := clampi(brush_params.x, 1, 10)
	var result: Array[Vector3i] = []
	for x in range(-radius - 1, radius + 2):
		for y in range(-radius - 1, radius + 2):
			for z in range(-radius - 1, radius + 2):
				if Vector3(x, y, z).length() < float(radius) + 0.5:
					result.append(Vector3i(x, y, z))
	return result


func _cylinder_positions() -> Array[Vector3i]:
	var radius := clampi(brush_params.x, 1, 8)
	var height := clampi(brush_params.y, 1, 8)
	var result: Array[Vector3i] = []
	for layer in height:
		var y := layer - floori(height * 0.5)
		for x in range(-radius - 1, radius + 2):
			for z in range(-radius - 1, radius + 2):
				if Vector2(x, z).length() < float(radius) + 0.42:
					result.append(Vector3i(x, y, z))
	return result


func _face_axis(face: Vector3i) -> int:
	if absi(face.x) > 0:
		return 0
	if absi(face.y) > 0:
		return 1
	return 2


## Worldshaper placement offsets: Merged centres the brush on the target;
## Attached pushes it out along the hit face; Inserted pushes it through the
## block and past the opposite face.
func _placement_offset(face: Vector3i) -> Vector3i:
	if placement_mode == PlacementMode.MERGED:
		return Vector3i.ZERO
	if brush_kind == BrushKind.SURFACE or brush_kind == BrushKind.CLUSTER:
		return Vector3i.ZERO

	var axis := _face_axis(face)
	var face_sign := 1 if face[axis] >= 0 else -1
	var amount := 0

	match brush_kind:
		BrushKind.CUBOID:
			var dims := [
				clampi(brush_params.x, 1, 32),
				clampi(brush_params.y, 1, 32),
				clampi(brush_params.z, 1, 32),
			]
			var step := 0
			if placement_mode == PlacementMode.ATTACHED:
				step = 2 if face_sign < 0 else 1
			amount = floori((int(dims[axis]) + step) * 0.5)
		BrushKind.SPHERE:
			var radius := clampi(brush_params.x, 1, 10)
			amount = (
				radius + 1
				if placement_mode == PlacementMode.ATTACHED
				else radius
			)
		BrushKind.CYLINDER:
			var radius := clampi(brush_params.x, 1, 8)
			var height := clampi(brush_params.y, 1, 8)
			var y_offset := 0
			if placement_mode == PlacementMode.ATTACHED:
				y_offset = 1 if face_sign < 0 else 2
			else:
				y_offset = 0 if face_sign < 0 else -1
			var vertical := floori((height + y_offset) * 0.5)
			amount = (
				vertical
				if axis == 1
				else (radius + 1 if placement_mode == PlacementMode.ATTACHED else radius)
			)

	# `relative(face, amount)` from the reference: Attached moves along the hit
	# face, Inserted moves the opposite way. Forgetting the face sign made
	# negative-facing placements shift into the block instead of out of it.
	var direction := face_sign if placement_mode == PlacementMode.ATTACHED else -face_sign
	var result := Vector3i.ZERO
	result[axis] = amount * direction
	return result


## Flat-drag anchor. A drag has no depth, so the placement modes pick the layer:
## Merged is the target's own layer, Attached is the face-adjacent layer, and
## Inserted is one layer behind the target (past its opposite face).
func _placement_anchor(hit_cell: Vector3i, face: Vector3i) -> Vector3i:
	match placement_mode:
		PlacementMode.MERGED:
			return hit_cell
		PlacementMode.INSERTED:
			return hit_cell - face
		_:
			return hit_cell + face


func _brush_volume(
	target_cell: Vector3i,
	face: Vector3i,
	target_item: int,
	tool_override: int = -1,
	removing: bool = false
) -> Array[Vector3i]:
	if brush_kind == BrushKind.SURFACE:
		return _surface_cells(
			target_cell,
			face,
			target_item,
			tool_override
		)
	if brush_kind == BrushKind.CLUSTER:
		return _cluster_cells(target_cell, target_item)

	# Placement sits in the adjacent layer chosen by Placement; removal stays
	# centred on the aimed block so it carves the same shape the player sees.
	var offset := Vector3i.ZERO if removing else _placement_offset(face)
	var result: Array[Vector3i] = []
	for local: Vector3i in _brush_positions():
		result.append(target_cell + offset + local)
	return result


func _surface_cells(
	target_cell: Vector3i,
	face: Vector3i,
	target_item: int,
	tool_override: int = -1
) -> Array[Vector3i]:
	if target_item == -1 or grid_map == null:
		return []

	var tool := build_tool if tool_override == -1 else tool_override
	var replace_mode := (
		tool == BuildTool.REPLACE
		or tool == BuildTool.CLEAR
		or tool == BuildTool.FLATTEN
	)
	return VOXEL_CELL_HOST.surface_cells(
		VOXEL_CELL_HOST.new(grid_map),
		target_cell,
		face,
		target_item,
		replace_mode,
		clampi(brush_params.x, 1, 10)
	)


func _cluster_cells(
	target_cell: Vector3i,
	target_item: int
) -> Array[Vector3i]:
	if target_item == -1 or grid_map == null:
		return []

	return VOXEL_CELL_HOST.cluster_cells(
		VOXEL_CELL_HOST.new(grid_map),
		target_cell,
		target_item,
		clampi(brush_params.x, 1, 10)
	)


func _normal_to_cell(normal: Vector3) -> Vector3i:
	return Vector3i(
		roundi(normal.x),
		roundi(normal.y),
		roundi(normal.z)
	)


## Cells the current tool would actually change. The ghost uses this only to
## decide blue/white; it still draws the whole brush volume.
func _brush_affected(
	volume: Array[Vector3i],
	target_cell: Vector3i,
	face: Vector3i,
	_target_item: int,
	tool_override: int = -1
) -> Array[Vector3i]:
	if volume.is_empty():
		return []

	var tool := build_tool if tool_override == -1 else tool_override

	if brush_kind == BrushKind.SURFACE:
		if tool == BuildTool.FLATTEN:
			return _flatten_affected(volume, target_cell)
		return _without_player_cells(volume)

	if brush_kind == BrushKind.CLUSTER:
		return _without_player_cells(volume)

	return _tool_affected(volume, target_cell, face, tool)


## Shared Tool filter for brushes and flat drags.
func _tool_affected(
	cells: Array[Vector3i],
	target_cell: Vector3i,
	_face: Vector3i,
	tool_override: int = -1
) -> Array[Vector3i]:
	var result: Array[Vector3i] = []
	var tool := build_tool if tool_override == -1 else tool_override

	match tool:
		BuildTool.FILL:
			for cell: Vector3i in cells:
				if _cell_overlaps_player(cell):
					continue
				if not grid_map.has_block(cell):
					result.append(cell)
		BuildTool.PLACE:
			result = _without_player_cells(cells)
		BuildTool.REPLACE, BuildTool.CLEAR:
			for cell: Vector3i in cells:
				if _cell_overlaps_player(cell):
					continue
				if grid_map.has_block(cell):
					result.append(cell)
		BuildTool.OVERLAY:
			for cell: Vector3i in cells:
				if not grid_map.has_block(cell):
					continue
				var above := cell + Vector3i.UP
				if _cell_overlaps_player(above):
					continue
				if not grid_map.has_block(above):
					result.append(above)
		BuildTool.FLATTEN:
			result = _flatten_affected(cells, target_cell)

	return result


func _area_will_change(
	cells: Array[Vector3i],
	target_cell: Vector3i,
	face: Vector3i
) -> bool:
	if cells.is_empty():
		return false
	if _area_destroying:
		return true
	var needs_item := (
		build_tool != BuildTool.CLEAR
		and build_tool != BuildTool.FLATTEN
	)
	if needs_item and _current_build_item() == -1:
		return false
	match build_tool:
		BuildTool.FILL:
			for cell: Vector3i in cells:
				if _cell_overlaps_player(cell):
					continue
				if not grid_map.has_block(cell):
					return true
			return false
		BuildTool.PLACE:
			for cell: Vector3i in cells:
				if not _cell_overlaps_player(cell):
					return true
			return false
		BuildTool.REPLACE, BuildTool.CLEAR:
			for cell: Vector3i in cells:
				if _cell_overlaps_player(cell):
					continue
				if grid_map.has_block(cell):
					return true
			return false
		BuildTool.OVERLAY:
			for cell: Vector3i in cells:
				if not grid_map.has_block(cell):
					continue
				var above := cell + Vector3i.UP
				if _cell_overlaps_player(above):
					continue
				if not grid_map.has_block(above):
					return true
			return false
		_:
			return not _tool_affected(cells, target_cell, face).is_empty()


func _without_player_cells(cells: Array[Vector3i]) -> Array[Vector3i]:
	var result: Array[Vector3i] = []
	for cell: Vector3i in cells:
		if not _cell_overlaps_player(cell):
			result.append(cell)
	return result


## One click with a brush. Brushes disable stretch/drag entirely. `removing`
## turns the same brush shape into a Clear action for the break button.
func _apply_brush(removing: bool = false) -> void:
	if not grid_map:
		_get_grid_map()
		if not grid_map:
			return

	# Held tools (bulbs, etc.) use primary/secondary use, not brush placement.
	if not removing and _held_use_component != null:
		return

	var hit := _get_build_hit()
	if hit.is_empty():
		return

	var face := _normal_to_cell(hit.normal)
	var target_cell := grid_map.get_hit_cell(hit.position, hit.normal)

	# Breaking over a placeable centres the destruction volume on it instead of
	# carving the block behind it.
	if removing:
		var placeable := _find_placeable_ancestor(hit.collider)
		if placeable is Node3D:
			target_cell = grid_map.local_to_map(
				grid_map.to_local((placeable as Node3D).global_position)
			)
			face = Vector3.UP

	var target_item := int(grid_map.get_block_item(target_cell))
	_apply_brush_at(target_cell, face, target_item, removing, hit)


## Applies the brush to an explicit target. Split from `_apply_brush()` so
## headless checks and demo tooling can drive a brush without a camera ray.
func _apply_brush_at(
	target_cell: Vector3i,
	face: Vector3i,
	target_item: int,
	removing: bool = false,
	anchor_hit: Dictionary = {}
) -> void:
	# Break always removes, whatever Tool is selected. The volume keeps the
	# brush's shape and is centred on the aimed block instead of the adjacent
	# placement layer. The Clear tool carves the same way.
	var tool := BuildTool.CLEAR if removing else build_tool
	var clearing := tool == BuildTool.CLEAR
	var volume := _brush_volume(
		target_cell,
		face,
		target_item,
		tool,
		clearing
	)

	if clearing:
		_apply_brush_clear(volume, target_cell, face, target_item, tool)
		return

	# Palettes roll a fresh entry for every affected cell, including brushes.
	var palette_id := _active_palette_id()
	if not palette_id.is_empty():
		_place_palette_cells(
			palette_id,
			volume,
			target_cell,
			face,
			target_item,
			tool,
			anchor_hit,
			brush_kind == BrushKind.CLUSTER
		)
		return

	# A selected placeable uses the brush footprint and spawns one copy per
	# column on the aimed surface. Flatten still levels terrain with the aimed
	# material instead of spawning placeables.
	if (
		_selected_placeable_scene != null
		and tool != BuildTool.FLATTEN
	):
		_apply_brush_placeable(volume, target_cell, anchor_hit)
		return

	# Shaped brushes and flat drags share the same Tool implementation.
	if brush_kind != BrushKind.SURFACE and brush_kind != BrushKind.CLUSTER:
		_apply_tool_to_cells(
			volume,
			target_cell,
			face,
			target_item,
			-1,
			-1,
			tool
		)
		return

	var affected := _brush_affected(
		volume,
		target_cell,
		face,
		target_item,
		tool
	)
	if affected.is_empty():
		return

	var selected := _current_build_item()
	var selected_color := _current_build_color()
	var needs_item := (
		tool != BuildTool.CLEAR
		and tool != BuildTool.FLATTEN
	)
	if needs_item and selected == -1:
		return

	var item := selected if selected != -1 else target_item
	if item == -1:
		return
	var place_color: int = selected_color if selected != -1 else -1

	var anchor_cells: Array[Vector3i] = [target_cell]
	var resolved := _resolve_placement(item, anchor_cells)
	var place_item := int(resolved["item"])
	var orientation := int(resolved["orientation"])

	affected = _pattern_cells(affected)
	if affected.is_empty():
		return

	if brush_kind == BrushKind.CLUSTER:
		# Cluster only replaces or clears the matching material.
		grid_map.remove_blocks(affected)
		if tool != BuildTool.CLEAR:
			grid_map.place_blocks(affected, place_item, orientation, place_color)
	elif tool == BuildTool.FLATTEN:
		_flatten_apply(volume, target_cell, place_item, orientation, place_color)
	elif tool == BuildTool.CLEAR:
		grid_map.remove_blocks(affected)
	else:
		if tool == BuildTool.PLACE or tool == BuildTool.REPLACE:
			grid_map.remove_blocks(affected)
		grid_map.place_blocks(affected, place_item, orientation, place_color)

	_play_sfx(_sfx_land, 1.1, 1.3)
	if _hand != null:
		_hand.call("play_place_swing")
	_reroll_palette_preview()


## Clears blocks and placeables inside a brush volume. Used by the Clear tool
## and by brush-mode break.
func _apply_brush_clear(
	volume: Array[Vector3i],
	target_cell: Vector3i,
	face: Vector3i,
	target_item: int,
	tool: int
) -> void:
	var affected := _brush_affected(
		volume,
		target_cell,
		face,
		target_item,
		tool
	)
	affected = _pattern_cells(affected)
	var removed_blocks := 0
	if not affected.is_empty():
		removed_blocks = grid_map.remove_blocks(affected)
	var removed_placeables := _remove_placeables_in_cells(volume)

	if removed_blocks == 0 and removed_placeables == 0:
		return
	_play_sfx(_sfx_land, 0.7, 0.9)
	if _hand != null:
		_hand.call("play_break_swing")


## Places one selected placeable per brush footprint column on the aimed
## surface. The brush's placement layer is already baked into `volume`.
func _apply_brush_placeable(
	volume: Array[Vector3i],
	target_cell: Vector3i,
	anchor_hit: Dictionary
) -> void:
	var scene := _selected_placeable_scene
	if scene == null or volume.is_empty():
		return
	if (
		_placeable_scene_requires_support(scene)
		and not _placeable_has_voxel_support(anchor_hit)
	):
		_play_sfx(_sfx_build_cancel, 1.0, 1.0)
		return

	var cells: Array[Vector3i] = []
	for column: Vector2i in _volume_columns(volume):
		cells.append(Vector3i(column.x, target_cell.y, column.y))
	cells = _pattern_cells(cells)
	if cells.is_empty():
		return

	_spawn_placeables_in_cells(scene, cells, anchor_hit)
	_play_sfx(_sfx_land, 1.1, 1.3)
	if _hand != null:
		_hand.call("play_place_swing")


## Shared palette placement for brushes and drags. Every affected cell rolls
## its own palette entry, so a shape is not painted with one random block.
## `direct_cells` is used by the Cluster brush, which already selected the
## connected same-material cells.
func _place_palette_cells(
	palette_id: String,
	cells: Array[Vector3i],
	target_cell: Vector3i,
	face: Vector3i,
	_target_item: int,
	tool: int,
	anchor_hit: Dictionary,
	direct_cells: bool = false
) -> bool:
	if hud_manager == null or grid_map == null or cells.is_empty():
		return false
	var entries := hud_manager.get_palette_entries(palette_id)
	if entries.is_empty():
		return false

	if tool == BuildTool.FLATTEN:
		# Flatten keeps the single preview block; random per-column flattening
		# would need to rebuild each column's height separately.
		var preview := _current_build_item()
		if preview == -1:
			return false
		var one_anchor: Array[Vector3i] = [target_cell]
		var flatten := _resolve_placement(preview, one_anchor)
		_flatten_apply(
			cells,
			target_cell,
			int(flatten["item"]),
			int(flatten["orientation"])
		)
		return true

	var affected: Array[Vector3i]
	if tool == BuildTool.CLEAR:
		if direct_cells:
			affected = _without_player_cells(cells)
		else:
			affected = _tool_affected(cells, target_cell, face, tool)
		affected = _pattern_cells(affected)
		if not affected.is_empty():
			grid_map.remove_blocks(affected)
		var removed_placeables := _remove_placeables_in_cells(cells)
		if not affected.is_empty() or removed_placeables > 0:
			_play_sfx(_sfx_land, 0.7, 0.9)
			if _hand != null:
				_hand.call("play_break_swing")
		return not affected.is_empty() or removed_placeables > 0

	if direct_cells:
		affected = _without_player_cells(cells)
	else:
		affected = _tool_affected(cells, target_cell, face, tool)
	affected = _pattern_cells(affected)
	if affected.is_empty():
		return false

	if tool == BuildTool.PLACE or tool == BuildTool.REPLACE:
		grid_map.remove_blocks(affected)

	var water := _get_water_system()
	var supported := _placeable_has_voxel_support(anchor_hit)
	var used_placeable_columns: Dictionary = {}
	var placed := false

	for cell: Vector3i in affected:
		var entry: Dictionary = entries[randi() % entries.size()]
		if String(entry.get("kind", "")) == "block":
			var item := int(entry.get("item_id", -1))
			if item == -1:
				continue
			var one: Array[Vector3i] = [cell]
			var water_kind := _water_kind_for_item(item)
			if not water_kind.is_empty():
				if water != null:
					water.place(one, water_kind)
					placed = true
				continue
			var resolved := _resolve_placement(item, one)
			grid_map.place_blocks(
				one,
				int(resolved["item"]),
				int(resolved["orientation"]),
				int(entry.get("color_index", -1))
			)
			placed = true
		elif String(entry.get("kind", "")) == "placeable":
			var scene: PackedScene = entry.get("scene")
			if scene == null:
				continue
			if _placeable_scene_requires_support(scene) and not supported:
				continue
			var column := Vector2i(cell.x, cell.z)
			if used_placeable_columns.has(column):
				continue
			used_placeable_columns[column] = true
			var one: Array[Vector3i] = [cell]
			_spawn_placeables_in_cells(scene, one, anchor_hit)
			placed = true

	if placed:
		_play_sfx(_sfx_land, 1.1, 1.3)
		if _hand != null:
			_hand.call("play_place_swing")
		_reroll_palette_preview()
	return placed


## Applies the selected Tool to any cell set. Used by shaped brushes and by the
## normal stretch/drag plane. `forced_item`/`forced_orientation` keep a drag's
## press-time variant stable.
func _apply_tool_to_cells(
	cells: Array[Vector3i],
	target_cell: Vector3i,
	face: Vector3i,
	target_item: int,
	forced_item: int = -1,
	forced_orientation: int = -1,
	tool_override: int = -1,
	forced_color: int = -2
) -> bool:
	var tool := build_tool if tool_override == -1 else tool_override

	if tool == BuildTool.CLEAR:
		# Clear needs no material, so it still works with an empty hand or an
		# air target cell.
		var clear_cells := _tool_affected(cells, target_cell, face, tool)
		clear_cells = _pattern_cells(clear_cells)
		if clear_cells.is_empty():
			return false
		grid_map.remove_blocks(clear_cells)
		_play_sfx(_sfx_land, 0.7, 0.9)
		if _hand != null:
			_hand.call("play_break_swing")
		return true

	var selected := _current_build_item()
	var selected_color := _current_build_color()
	var needs_item := tool != BuildTool.FLATTEN
	if needs_item and selected == -1 and forced_item == -1:
		return false

	var item := forced_item
	if item == -1:
		item = selected if selected != -1 else target_item
	if item == -1:
		return false

	var place_color: int = (
		forced_color
		if forced_color != -2
		else (selected_color if selected != -1 else -1)
	)
	var place_item := forced_item
	var orientation := forced_orientation
	if place_item == -1:
		var anchor_cells: Array[Vector3i] = [target_cell]
		var resolved := _resolve_placement(item, anchor_cells)
		place_item = int(resolved["item"])
		orientation = int(resolved["orientation"])

	var affected := _tool_affected(cells, target_cell, face, tool)
	affected = _pattern_cells(affected)
	if affected.is_empty():
		return false

	match tool:
		BuildTool.CLEAR:
			grid_map.remove_blocks(affected)
		BuildTool.FLATTEN:
			_flatten_apply(cells, target_cell, place_item, orientation, place_color)
		BuildTool.PLACE, BuildTool.REPLACE:
			grid_map.replace_blocks(affected, affected, place_item, orientation, place_color)
		_:
			grid_map.place_blocks(affected, place_item, orientation, place_color)

	_play_sfx(_sfx_land, 1.1, 1.3)
	if _hand != null:
		_hand.call("play_place_swing")
	_reroll_palette_preview()
	return true


## Unique X/Z columns in a brush volume, used by Flatten.
func _volume_columns(volume: Array[Vector3i]) -> Array[Vector2i]:
	var seen: Dictionary = {}
	var result: Array[Vector2i] = []
	for cell: Vector3i in volume:
		var column := Vector2i(cell.x, cell.z)
		if seen.has(column):
			continue
		seen[column] = true
		result.append(column)
	return result


func _column_top(x: int, z: int, center_y: int, radius: int) -> int:
	for y in range(center_y + radius, center_y - radius - 1, -1):
		if grid_map.has_block(Vector3i(x, y, z)):
			return y
	return center_y - radius - 1


func _flatten_affected(
	volume: Array[Vector3i],
	target_cell: Vector3i
) -> Array[Vector3i]:
	var result: Array[Vector3i] = []
	for column: Vector2i in _volume_columns(volume):
		var top := _column_top(column.x, column.y, target_cell.y, 16)
		var target_y := target_cell.y
		if top == target_y:
			continue
		var cell := Vector3i(column.x, target_y, column.y)
		if not _cell_overlaps_player(cell):
			result.append(cell)
	return result


## Simple flatten: one surface height per column at the target block's Y.
## (The reference tool smooths the height map; this keeps the result readable
## and reversible by Undo-style rebuilds.)
func _flatten_apply(
	volume: Array[Vector3i],
	target_cell: Vector3i,
	item: int,
	orientation: int,
	color_index: int = -1
) -> void:
	var target_y := target_cell.y
	var remove: Array[Vector3i] = []
	var place: Array[Vector3i] = []

	for column: Vector2i in _volume_columns(volume):
		var top := _column_top(column.x, column.y, target_y, 16)

		if top > target_y:
			for y in range(target_y + 1, top + 1):
				var cell := Vector3i(column.x, y, column.y)
				if not _cell_overlaps_player(cell):
					remove.append(cell)
		elif top < target_y:
			for y in range(top + 1, target_y + 1):
				var cell := Vector3i(column.x, y, column.y)
				if not _cell_overlaps_player(cell):
					place.append(cell)

	if not remove.is_empty():
		grid_map.remove_blocks(remove)
	if not place.is_empty():
		grid_map.place_blocks(place, item, orientation, color_index)


func _pattern_cells(cells: Array[Vector3i]) -> Array[Vector3i]:
	if brush_pattern == BrushPattern.SOLID:
		return cells

	var result: Array[Vector3i] = []
	for cell: Vector3i in cells:
		if _pattern_keeps(cell):
			result.append(cell)
	return result


func _pattern_keeps(cell: Vector3i) -> bool:
	match brush_pattern:
		BrushPattern.CHANCE25:
			return randf() < 0.25
		BrushPattern.CHANCE50:
			return randf() < 0.5
		BrushPattern.CHANCE75:
			return randf() < 0.75
		BrushPattern.CHECKER:
			return posmod(cell.x + cell.y + cell.z, 2) == 0
		BrushPattern.INVERSE_CHECKER:
			return posmod(cell.x + cell.y + cell.z, 2) != 0
		_:
			return true


func _area_cells_size_key(cells: Array[Vector3i]) -> Vector3i:
	if cells.is_empty():
		return Vector3i.ZERO

	var min_cell: Vector3i = cells[0]
	var max_cell: Vector3i = cells[0]

	for cell: Vector3i in cells:
		min_cell.x = mini(min_cell.x, cell.x)
		min_cell.y = mini(min_cell.y, cell.y)
		min_cell.z = mini(min_cell.z, cell.z)
		max_cell.x = maxi(max_cell.x, cell.x)
		max_cell.y = maxi(max_cell.y, cell.y)
		max_cell.z = maxi(max_cell.z, cell.z)

	return max_cell - min_cell + Vector3i.ONE


func _area_size_volume(size: Vector3i) -> int:
	return maxi(size.x, 0) * maxi(size.y, 0) * maxi(size.z, 0)


func _preview_color(destroying: bool, no_op: bool) -> Color:
	if no_op:
		return NOOP_PREVIEW_COLOR
	if destroying:
		return DESTROY_PREVIEW_COLOR
	var cidx := _area_source_color if _area_source_item != -1 else _current_build_color()
	if cidx >= 0:
		var c: Color = COLOR_PALETTE.color_at(cidx)
		return Color(c.r, c.g, c.b, PLACE_PREVIEW_COLOR.a)
	return PLACE_PREVIEW_COLOR


func _show_area_preview(
	cells: Array[Vector3i],
	destroying: bool,
	no_op: bool = false
) -> void:
	if ghost_area == null:
		return

	if cells.is_empty():
		_hide_ghost_block()
		return

	var item: int = -1
	var orientation: int = 0
	if not destroying:
		if _area_source_item != -1 and _area_resolved_item != -1:
			item = _area_resolved_item
			orientation = _area_resolved_orientation
		elif _area_palette_id.is_empty():
			var selected: int = _current_build_item()
			if selected != -1:
				var resolved: Dictionary = _resolve_placement(selected, cells)
				item = int(resolved["item"])
				orientation = int(resolved["orientation"])

	if (
		cells == _preview_cells
		and destroying == _preview_destroying
		and item == _preview_item
		and orientation == _preview_orientation
	):
		ghost_area.visible = true
		ghost_material.albedo_color = _preview_color(destroying, no_op)
		return

	_preview_cells.clear()
	_preview_cells.append_array(cells)
	_preview_destroying = destroying
	_preview_item = item
	_preview_orientation = orientation

	var mesh: Mesh = ghost_cube_mesh
	var mesh_transform := Transform3D.IDENTITY

	if not destroying and grid_map and grid_map.mesh_library and item != -1:
		var item_mesh: Mesh = grid_map.mesh_library.get_item_mesh(item)
		if item_mesh:
			mesh = item_mesh
			mesh_transform = grid_map.mesh_library.get_item_mesh_transform(item)

	var placement_basis := Basis.IDENTITY
	if grid_map != null and orientation != 0:
		placement_basis = grid_map.get_orientation_basis(orientation)

	var mesh_basis: Basis = placement_basis * mesh_transform.basis
	var mesh_origin: Vector3 = placement_basis * mesh_transform.origin

	ghost_multimesh.mesh = mesh
	var needed: int = cells.size()
	if ghost_multimesh.instance_count < needed:
		ghost_multimesh.instance_count = maxi(needed, max_build_area_volume)
	ghost_multimesh.visible_instance_count = needed

	for index in needed:
		var origin: Vector3 = (
			_cell_preview_origin(cells[index]) + mesh_origin
		)
		ghost_multimesh.set_instance_transform(
			index,
			Transform3D(mesh_basis, origin)
		)

	ghost_material.albedo_color = _preview_color(destroying, no_op)
	ghost_area.visible = true

static func _strip_item_namespace(item_name: String) -> String:
	if item_name.begins_with("Auto_Connect_"):
		return item_name.substr(13)
	if item_name.begins_with("Auto_"):
		return item_name.substr(5)
	if item_name.begins_with("Custom_"):
		return item_name.substr(7)
	return item_name


## Returns the material suffix for any slab variant, or "" for other items.
func _slab_material(item_name: String) -> String:
	var clean := _strip_item_namespace(item_name)
	var lower := clean.to_lower()

	for prefix in ["slab_top_", "slab_bottom_", "slab_side_", "slab_"]:
		if lower.begins_with(prefix):
			return clean.substr(prefix.length())

	return ""


## Returns the material suffix for any panel variant, or "" for other items.
func _panel_material(item_name: String) -> String:
	var clean := _strip_item_namespace(item_name)
	var lower := clean.to_lower()

	for prefix in ["panel_top_", "panel_bottom_", "panel_side_", "panel_"]:
		if lower.begins_with(prefix):
			return clean.substr(prefix.length())

	return ""


## Returns the material suffix for any overlay variant, or "" for other items.
func _overlay_material(item_name: String) -> String:
	var clean := _strip_item_namespace(item_name)
	var lower := clean.to_lower()

	for prefix in ["overlay_top_", "overlay_bottom_", "overlay_side_", "overlay_"]:
		if lower.begins_with(prefix):
			return clean.substr(prefix.length())

	return ""


## Returns the material suffix for any bar variant, or "" for other items.
func _bar_material(item_name: String) -> String:
	var clean := _strip_item_namespace(item_name)
	var lower := clean.to_lower()

	for prefix in ["bar_center_", "bar_top_", "bar_bottom_", "bar_side_", "bar_"]:
		if lower.begins_with(prefix):
			return clean.substr(prefix.length())

	return ""


## Returns the material suffix for any stair variant, or "" for other items.
func _stair_material(item_name: String) -> String:
	var clean := _strip_item_namespace(item_name)
	var lower := clean.to_lower()

	if lower.begins_with("stairs_upsidedown_"):
		return clean.substr(18)
	if lower.begins_with("stairs_"):
		return clean.substr(7)
	if lower.begins_with("stair_"):
		return clean.substr(6)

	return ""


func _find_library_item(item_name: String) -> int:
	return int(_library_name_to_id.get(item_name, -1))


## Resolves the canonical inventory slab into the actual variant and GridMap
## orientation selected by the face/quad under the crosshair.
func _resolve_placement(
	selected_item: int,
	cells: Array[Vector3i]
) -> Dictionary:
	var resolved := {
		"item": selected_item,
		"orientation": _placement_orientation(selected_item, cells),
	}

	if grid_map == null or grid_map.mesh_library == null:
		return resolved

	var item_name := String(
		grid_map.mesh_library.get_item_name(selected_item)
	)
	var ctm := item_name.begins_with("Auto_Connect_")
	var is_custom := item_name.begins_with("Custom_")
	var item_prefix := "Custom_" if is_custom else ("Auto_Connect_" if ctm else "Auto_")

	if grid_map.is_cbm_item(selected_item):
		var cbm_kind := String(grid_map.get_cbm_spec(selected_item).get("kind", "none"))
		if cbm_kind in ["fence", "wall"]:
			resolved["orientation"] = 0
			return resolved

	var slab_material := _slab_material(item_name)
	var panel_material := _panel_material(item_name)
	var overlay_material := _overlay_material(item_name)
	var bar_material := _bar_material(item_name)
	var stair_material := _stair_material(item_name)

	if (
		slab_material.is_empty()
		and panel_material.is_empty()
		and overlay_material.is_empty()
		and bar_material.is_empty()
		and stair_material.is_empty()
	):
		return resolved

	var face_info: Dictionary = _last_face_info
	if face_info.is_empty():
		face_info = _area_face_info
	if face_info.is_empty():
		return resolved

	var axis: Vector3 = face_info["axis"]
	var zone: int = int(face_info["zone"])

	if not stair_material.is_empty():
		# One inventory stair entry serves every quadrant. The stair's taller
		# back half is placed on the clicked quadrant, exactly like the
		# vertical slab: floor/ceiling quadrants give a yaw rotation, wall
		# left/right quadrants give a sideways stair, and wall top/bottom
		# quadrants roll it so the back is up/down.
		var stair_item := _find_library_item(
			item_prefix + "Stairs_" + stair_material
		)
		if stair_item != -1:
			resolved["item"] = stair_item
			var face_orientation := _stair_orientation_from_face(face_info)
			resolved["orientation"] = (
				face_orientation
				if face_orientation != -1
				else _placement_orientation(stair_item, cells)
			)
		return resolved

	var tangent_u: Vector3 = face_info["tangent_u"]
	var tangent_v: Vector3 = face_info["tangent_v"]

	if not bar_material.is_empty():
		if zone == FACE_ZONE_CENTER:
			var center_item := _find_library_item(item_prefix + "Bar_Center_" + bar_material)
			if center_item != -1:
				resolved["item"] = center_item
				var is_bar_cbm := (
					grid_map.is_cbm_item(center_item)
					and String(grid_map.get_cbm_spec(center_item).get("kind", "")) == "bar_connect"
				)
				if is_bar_cbm:
					resolved["orientation"] = 0
				elif absf(axis.y) <= 0.5:
					var wall_dir := Vector3i(roundi(axis.x), 0, roundi(axis.z))
					if _manual_rotation != 0:
						wall_dir = _rotate_cardinal(wall_dir, _manual_rotation)
					resolved["orientation"] = grid_map.get_stair_orientation(wall_dir, Vector3.BACK)
				else:
					resolved["orientation"] = _placement_orientation(center_item, cells)
			return resolved

		var bar_variant := ""
		var bar_side_dir := Vector3.ZERO
		if absf(axis.y) > 0.5:
			bar_variant = "Side"
			match zone:
				FACE_ZONE_RIGHT:
					bar_side_dir = tangent_u
				FACE_ZONE_LEFT:
					bar_side_dir = -tangent_u
				FACE_ZONE_TOP:
					bar_side_dir = tangent_v
				FACE_ZONE_BOTTOM:
					bar_side_dir = -tangent_v
		else:
			match zone:
				FACE_ZONE_TOP:
					bar_variant = "Top"
				FACE_ZONE_BOTTOM:
					bar_variant = "Bottom"
				FACE_ZONE_LEFT:
					bar_variant = "Side"
					bar_side_dir = -tangent_u
				FACE_ZONE_RIGHT:
					bar_variant = "Side"
					bar_side_dir = tangent_u

		var bar_item := -1
		var bar_ori := 0
		if bar_variant == "Side":
			bar_side_dir.y = 0.0
			if bar_side_dir.length_squared() >= 0.0001:
				bar_side_dir = bar_side_dir.normalized()
				bar_item = _find_library_item(item_prefix + "Bar_Side_" + bar_material)
				bar_ori = grid_map.get_stair_orientation(
					Vector3i(roundi(bar_side_dir.x), 0, roundi(bar_side_dir.z)),
					Vector3.RIGHT
				)
		elif not bar_variant.is_empty():
			bar_item = _find_library_item(item_prefix + "Bar_" + bar_variant + "_" + bar_material)

		if bar_item != -1:
			resolved["item"] = bar_item
			resolved["orientation"] = bar_ori
		return resolved

	var plate_shape := "Overlay" if not overlay_material.is_empty() else ("Panel" if not panel_material.is_empty() else "Slab")
	var plate_material := overlay_material if not overlay_material.is_empty() else (panel_material if not panel_material.is_empty() else slab_material)
	var variant := ""
	var side_direction := Vector3.ZERO

	if absf(axis.y) > 0.5:
		# Floor / ceiling: the four edge quads choose which half of the new
		# cell a vertical slab fills.
		match zone:
			FACE_ZONE_RIGHT:
				variant = "Side"
				side_direction = tangent_u
			FACE_ZONE_LEFT:
				variant = "Side"
				side_direction = -tangent_u
			FACE_ZONE_TOP:
				variant = "Side"
				side_direction = tangent_v
			FACE_ZONE_BOTTOM:
				variant = "Side"
				side_direction = -tangent_v
			_:
				# Middle of a floor -> bottom slab; ceiling -> top slab.
				variant = "Bottom" if axis.y > 0.0 else "Top"
	else:
		match zone:
			FACE_ZONE_TOP:
				variant = "Top"
			FACE_ZONE_BOTTOM:
				variant = "Bottom"
			FACE_ZONE_LEFT:
				variant = "Side"
				side_direction = -tangent_u
			FACE_ZONE_RIGHT:
				variant = "Side"
				side_direction = tangent_u
			_:
				# Middle of a wall -> vertical slab hugging that wall.
				variant = "Side"
				side_direction = -axis

	var variant_item := -1
	var orientation := 0

	if variant == "Side":
		side_direction.y = 0.0
		if side_direction.length_squared() < 0.0001:
			return resolved

		side_direction = side_direction.normalized()
		variant_item = _find_library_item(
			item_prefix + plate_shape + "_Side_" + plate_material
		)
		orientation = grid_map.get_stair_orientation(
			Vector3i(
				roundi(side_direction.x),
				0,
				roundi(side_direction.z)
			),
			Vector3.RIGHT
		)
	else:
		variant_item = _find_library_item(
			item_prefix + plate_shape + "_" + variant + "_" + plate_material
		)

	if variant_item == -1:
		return resolved

	resolved["item"] = variant_item
	resolved["orientation"] = orientation
	return resolved


## Maps the stair's local front/up frame onto the clicked face quadrant. The
## taller back half (-local front) goes to the clicked side; the step projects
## along the face normal. This is what makes wall side/top quadrants produce
## sideways stairs without separate mesh variants.
func _stair_orientation_from_face(face_info: Dictionary) -> int:
	if grid_map == null or face_info.is_empty():
		return -1

	var normal: Vector3 = face_info.get("axis", Vector3.UP)
	var zone: int = int(face_info.get("zone", FACE_ZONE_CENTER))
	var tangent_u: Vector3 = face_info.get("tangent_u", Vector3.RIGHT)
	var tangent_v: Vector3 = face_info.get("tangent_v", Vector3.FORWARD)
	var back: Vector3

	match zone:
		FACE_ZONE_RIGHT:
			back = tangent_u
		FACE_ZONE_LEFT:
			back = -tangent_u
		FACE_ZONE_TOP:
			back = tangent_v
		FACE_ZONE_BOTTOM:
			back = -tangent_v
		_:
			return -1

	normal = normal.normalized()

	if _manual_rotation != 0:
		back = back.rotated(
			normal,
			-PI * 0.5 * float(_manual_rotation)
		)

	back = back.normalized()
	var front: Vector3 = -back
	var up: Vector3 = normal
	var right: Vector3 = up.cross(front).normalized()

	if right.length_squared() < 0.0001:
		return -1

	var world := Basis(right, up, front)
	var local_front := stair_front_axis
	if local_front.length_squared() < 0.0001:
		local_front = Vector3.BACK
	local_front = local_front.normalized()
	var local_up := Vector3.UP
	var local_right: Vector3 = local_up.cross(local_front).normalized()
	var local := Basis(local_right, local_up, local_front)
	var rotation: Basis = world * local.transposed()

	return grid_map.get_orthogonal_index_from_basis(rotation)


## The orientation used when the current item is placed. Non-stair blocks use
## orientation 0; stairs face toward the player automatically. `ui_rotate`
## turns the facing direction a quarter turn at a time first.
func _placement_orientation(item: int, cells: Array[Vector3i]) -> int:
	var direction: Vector3i = _stair_facing_direction(
		_cells_center(cells)
	)

	if _manual_rotation != 0:
		direction = _rotate_cardinal(direction, _manual_rotation)

	if grid_map != null and grid_map.mesh_library != null:
		var raw_name: String = grid_map.mesh_library.get_item_name(item)
		# Connected textures are resolved per face in the mesher, so the cell
		# orientation is irrelevant.
		if raw_name.begins_with("Auto_Connect_"):
			return 0

		if auto_stairs and "stair" in raw_name.to_lower():
			return grid_map.get_stair_orientation(
				direction,
				stair_front_axis
			)

		var dir_kind: int = grid_map.get_directional_kind(item)
		if dir_kind == NavGridMap.DirectionalKind.CARDINAL:
			return grid_map.get_stair_orientation(direction, Vector3.BACK)
		elif dir_kind == NavGridMap.DirectionalKind.FACING:
			var face_axis: Vector3 = _last_face_info.get("axis", Vector3(direction))
			if absf(face_axis.y) > 0.5:
				var up_dir := Vector3.UP if face_axis.y > 0.0 else Vector3.DOWN
				var fwd := Vector3(direction).normalized()
				var right := up_dir.cross(fwd)
				if right.length_squared() < 0.0001:
					right = Vector3.RIGHT
				right = right.normalized()
				var b := Basis(right, fwd, up_dir)
				if _manual_rotation != 0:
					b = Basis(up_dir, -PI * 0.5 * float(_manual_rotation)) * b
				return grid_map.get_orthogonal_index_from_basis(b)
			var h_dir := Vector3i(roundi(face_axis.x), 0, roundi(face_axis.z))
			if _manual_rotation != 0:
				h_dir = _rotate_cardinal(h_dir, _manual_rotation)
			return grid_map.get_stair_orientation(h_dir, Vector3.BACK)
		elif dir_kind == NavGridMap.DirectionalKind.PILLAR:
			var face_axis: Vector3 = _last_face_info.get("axis", Vector3.UP)
			if absf(face_axis.x) > 0.5:
				return grid_map.get_orthogonal_index_from_basis(Basis(Vector3.UP, Vector3.RIGHT, Vector3.BACK))
			if absf(face_axis.z) > 0.5:
				return grid_map.get_orthogonal_index_from_basis(Basis(Vector3.RIGHT, Vector3.BACK, Vector3.DOWN))
			return 0

		if "bar_center_" in raw_name.to_lower():
			return grid_map.get_stair_orientation(direction, Vector3.BACK)

	return 0


## Turns a cardinal direction by `steps` quarter turns around Y.
func _rotate_cardinal(direction: Vector3i, steps: int) -> Vector3i:
	var rotated: Vector3 = Vector3(direction).rotated(
		Vector3.UP,
		-PI * 0.5 * float(steps)
	)

	if absf(rotated.x) >= absf(rotated.z):
		return Vector3i(1 if rotated.x >= 0.0 else -1, 0, 0)

	return Vector3i(0, 0, 1 if rotated.z >= 0.0 else -1)


## Rotates the held placement by a quarter turn (`ui_rotate`).
func _rotate_placement() -> void:
	_manual_rotation = (_manual_rotation + 1) % 4
	_play_sfx(_sfx_build_rotate, 0.97, 1.03)
	_preview_orientation = -1

	if _area_active:
		_refresh_area_target(true)


func _cells_center(cells: Array[Vector3i]) -> Vector3i:
	if cells.is_empty():
		return Vector3i.ZERO

	var total := Vector3i.ZERO
	for cell: Vector3i in cells:
		total += cell

	return Vector3i(
		roundi(float(total.x) / float(cells.size())),
		roundi(float(total.y) / float(cells.size())),
		roundi(float(total.z) / float(cells.size()))
	)


## Direction from the stair cell to the player, snapped to a cardinal axis.
func _stair_facing_direction(cell: Vector3i) -> Vector3i:
	var cell_center: Vector3 = grid_map.to_global(
		grid_map.map_to_local(cell)
	)
	var facing: Vector3 = player.global_position - cell_center
	facing.y = 0.0

	if facing.length_squared() < 0.0001:
		return Vector3i.FORWARD

	if absf(facing.x) >= absf(facing.z):
		return Vector3i(1 if facing.x >= 0.0 else -1, 0, 0)

	return Vector3i(0, 0, 1 if facing.z >= 0.0 else -1)


## World-space centre of a cell, including GridMap cell-centre handling.
func _cell_preview_origin(cell: Vector3i) -> Vector3:
	var position: Vector3 = grid_map.to_global(grid_map.map_to_local(cell))
	var size: Vector3 = grid_map.cell_size

	if not grid_map.cell_center_x:
		position.x += size.x * 0.5
	if not grid_map.cell_center_y:
		position.y += size.y * 0.5
	if not grid_map.cell_center_z:
		position.z += size.z * 0.5

	return position

## Grid collision comes from the GridMap itself (editor/preview) or from a
## per-chunk StaticBody3D tagged with the owning grid.
func _is_grid_collider(collider: Object) -> bool:
	if collider == null:
		return false

	if collider == grid_map:
		return true

	if collider is Node and (collider as Node).has_meta("nav_grid"):
		return (collider as Node).get_meta("nav_grid") == grid_map

	return false


# --- Moving sub-levels (via VoxelCellHost) ---------------------------------

func _sublevel_from_collider(collider: Object) -> SubLevel:
	if collider is Node:
		return VOXEL_CELL_HOST.find_sublevel(collider as Node)
	return null


func _local_face_normal(sublevel: SubLevel, world_normal: Vector3) -> Vector3i:
	return VOXEL_CELL_HOST.new(sublevel).local_face_normal(world_normal)


## The host's own floor/wall plane. A floor drag lies in local X/Z; a wall
## drag lies in local X/Y or Z/Y, choosing the local horizontal axis that faces
## the camera. This is why a rotated body no longer drags on world axes.
func _sublevel_plane_axis(sublevel: SubLevel) -> int:
	if build_plane == BuildPlane.FLOOR:
		return 1

	var forward: Vector3 = -_camera.global_transform.basis.z
	var local_forward: Vector3 = VOXEL_CELL_HOST.new(sublevel).world_to_local_dir(forward)

	if absf(local_forward.x) >= absf(local_forward.z):
		return 0
	return 2


func _axis_vector(axis: int) -> Vector3:
	var result := Vector3.ZERO
	result[axis] = 1.0
	return result


# --- G grab ----------------------------------------------------------------

## Quick grab bound to G. This is deliberately "just a grab": the body keeps
## its gravity and orientation and is pulled by a soft spring. Releasing leaves
## its velocity. The Useables physics gun below is a separate system.
func _begin_grab() -> void:
	if _camera == null or _grab_body != null:
		return

	var hit := _get_build_hit()
	if hit.is_empty():
		return

	var collider: Variant = hit.get("collider")
	if not collider is RigidBody3D:
		return

	var body := collider as RigidBody3D
	if body == player:
		return
	if body is SubLevel and (body as SubLevel).nav_baked:
		return

	var distance: float = _camera.global_position.distance_to(hit.position)
	if distance > 12.0:
		return

	# Only one system may pull a body at a time.
	end_gun_hold()

	_grab_body = body
	_grab_local_point = body.to_local(hit.position)
	_grab_distance = clampf(distance, 2.0, 10.0)
	body.sleeping = false
	_update_grab_line(
		_camera.global_position - _camera.global_transform.basis.z * 0.35,
		hit.position
	)


func _stop_grab() -> void:
	_grab_body = null

	if _grab_immediate != null:
		_grab_immediate.clear_surfaces()
	if is_instance_valid(_grab_line):
		_grab_line.visible = false


func _update_grab_spring() -> void:
	if _grab_body == null:
		return

	if not is_instance_valid(_grab_body) or _camera == null:
		_stop_grab()
		return

	var target: Vector3 = (
		_camera.global_position
		- _camera.global_transform.basis.z * _grab_distance
	)
	var world_point: Vector3 = _grab_body.to_global(_grab_local_point)
	var offset: Vector3 = world_point - _grab_body.global_position
	var body_mass: float = maxf(_grab_body.mass, 0.1)
	var point_velocity: Vector3 = (
		_grab_body.linear_velocity
		+ _grab_body.angular_velocity.cross(offset)
	)
	var force: Vector3 = (
		(target - world_point) * body_mass * 40.0
		- point_velocity * body_mass * 8.0
	)
	force = force.limit_length(body_mass * 400.0)

	_grab_body.apply_force(force, offset)
	_grab_body.sleeping = false


func _ensure_grab_line() -> void:
	if is_instance_valid(_grab_line):
		return

	_grab_line = MeshInstance3D.new()
	_grab_line.name = "GrabLine"
	_grab_line.top_level = true
	_grab_line.physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
	_grab_line.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_grab_immediate = ImmediateMesh.new()
	_grab_line.mesh = _grab_immediate

	var material := StandardMaterial3D.new()
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.vertex_color_use_as_albedo = true
	material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	material.no_depth_test = true
	material.render_priority = RenderOrder.XRAY_WIRE
	material.albedo_color = Color.WHITE
	_grab_line.material_override = material

	get_tree().current_scene.add_child.call_deferred(_grab_line)


## The original 2D debug line, rebuilt at the render rate instead of from
## `_physics_process`. That is what removes the flicker without changing how it
## looks: a one-pixel ImmediateMesh line from the camera to the grab point.
func _update_grab_line(from: Vector3, to: Vector3) -> void:
	_ensure_grab_line()
	if _grab_immediate == null:
		return

	_grab_immediate.clear_surfaces()
	_grab_immediate.surface_begin(Mesh.PRIMITIVE_LINES)
	_grab_immediate.surface_set_color(Color(0.3, 1.0, 0.9, 0.9))
	_grab_immediate.surface_add_vertex(from)
	_grab_immediate.surface_add_vertex(to)
	_grab_immediate.surface_end()
	_grab_line.visible = true


# --- Useables physics gun --------------------------------------------------

## Rigid hold used by the Physics Gun tool. Unlike the G grab it cancels
## gravity, locks the body's rotation, keeps it at a fixed distance and draws a
## beam from the gun model's emitter.
func begin_gun_hold(
	reach_override: float = 0.0,
	ignore_collision: bool = false
) -> bool:
	if _camera == null:
		return false

	if _gun_body != null and is_instance_valid(_gun_body):
		return true
	if _gun_character != null and is_instance_valid(_gun_character):
		return true
	if _gun_ragdoll != null and is_instance_valid(_gun_ragdoll):
		return true

	# Same reach as the build ray by default; a tool can override it.
	var reach: float = build_reach if reach_override <= 0.0 else reach_override
	var hit := _get_gun_hit(reach)
	if hit.is_empty():
		return false

	var collider: Variant = hit.get("collider")
	var distance: float = _camera.global_position.distance_to(hit.position)
	if distance > reach:
		return false

	# Kinesis characters (the cheap animals and the ragdoll NPC) expose a
	# small grab interface instead of being RigidBody3D.
	if collider is CharacterBody3D and collider.has_method("kinesis_grab"):
		var character := collider as CharacterBody3D
		if character == player:
			return false
		_stop_grab()
		_gun_character = character
		_gun_local_point = character.to_local(hit.position)
		_gun_distance = clampf(distance, 2.5, 24.0)
		_gun_character_prev_target = hit.position
		_gun_character_throw = Vector3.ZERO
		character.call("kinesis_grab", hit.position, ignore_collision)
		_update_gun_beam(_gun_muzzle_position(), hit.position)
		return true

	# True active ragdolls are simulated physical bones, not a CharacterBody3D.
	# The ray hits a bone; climb to the controller that owns it.
	if collider is PhysicalBone3D:
		var ragdoll := _find_kinesis_target(collider as Node)
		if ragdoll == null:
			return false
		_stop_grab()
		_gun_ragdoll = ragdoll
		_gun_distance = clampf(distance, 2.5, 24.0)
		_gun_ragdoll_prev_target = hit.position
		_gun_ragdoll_throw = Vector3.ZERO
		ragdoll.call("kinesis_grab", hit.position, ignore_collision)
		_update_gun_beam(_gun_muzzle_position(), hit.position)
		return true

	var body := _resolve_gun_rigid_body(collider)
	if body == null:
		return false
	if body == player:
		return false
	if body is SubLevel and (body as SubLevel).nav_baked:
		return false

	_stop_grab()

	if body.freeze:
		if body is SubLevel:
			(body as SubLevel).set_static_frozen(false)
		else:
			body.freeze = false

	_gun_previous_gravity = body.gravity_scale
	_gun_previous_lock_x = body.axis_lock_angular_x
	_gun_previous_lock_y = body.axis_lock_angular_y
	_gun_previous_lock_z = body.axis_lock_angular_z
	_gun_previous_collision_layer = body.collision_layer
	_gun_previous_collision_mask = body.collision_mask
	_gun_collision_restore = true

	if ignore_collision:
		# Let the prop pass through geometry while held. Restored on release.
		body.collision_layer = 0
		body.collision_mask = 0

	body.gravity_scale = 0.0
	body.axis_lock_angular_x = true
	body.axis_lock_angular_y = true
	body.axis_lock_angular_z = true
	body.angular_velocity = Vector3.ZERO
	body.sleeping = false

	_gun_body = body
	_gun_local_point = body.to_local(hit.position)
	_gun_distance = clampf(distance, 2.5, 24.0)
	_update_gun_beam(_gun_muzzle_position(), hit.position)
	return true


## Dedicated physics-only raycast for the Physics Gun so invisible Area3D
## triggers (fire, water, wire ports, room zones, interact areas) never block
## grabbing a SubLevel or RigidBody3D from certain sides.
func _get_gun_hit(reach: float) -> Dictionary:
	if _camera == null or not is_instance_valid(_camera):
		return {}
	var from: Vector3 = _camera.global_position
	var to: Vector3 = from - _camera.global_transform.basis.z * reach
	var query := PhysicsRayQueryParameters3D.create(from, to)
	if player != null and is_instance_valid(player):
		query.exclude = [player.get_rid()]
	query.collide_with_areas = false
	query.collide_with_bodies = true
	query.hit_back_faces = true
	return _camera.get_world_3d().direct_space_state.intersect_ray(query)


## Resolves a hit collider to its owning RigidBody3D (including SubLevels when
## the ray hits a child placeable or static collider mounted on the SubLevel).
func _resolve_gun_rigid_body(collider: Variant) -> RigidBody3D:
	if collider is RigidBody3D:
		return collider as RigidBody3D
	if collider is Node:
		var node: Node = (collider as Node).get_parent()
		while node != null:
			if node is RigidBody3D:
				return node as RigidBody3D
			node = node.get_parent()
	return null


func end_gun_hold() -> void:
	_stop_gun_rotate()

	if _gun_ragdoll != null:
		var ragdoll := _gun_ragdoll
		_gun_ragdoll = null
		if is_instance_valid(ragdoll):
			ragdoll.call("kinesis_release", _gun_ragdoll_throw)
		if is_instance_valid(_gun_beam):
			_gun_beam.visible = false
		return

	if _gun_character != null:
		var character := _gun_character
		_gun_character = null
		if is_instance_valid(character):
			character.call("kinesis_release", _gun_character_throw)
		if is_instance_valid(_gun_beam):
			_gun_beam.visible = false
		return

	var body := _gun_body
	_gun_body = null

	if is_instance_valid(_gun_beam):
		_gun_beam.visible = false

	if body == null or not is_instance_valid(body):
		_gun_collision_restore = false
		return

	body.gravity_scale = _gun_previous_gravity
	body.axis_lock_angular_x = _gun_previous_lock_x
	body.axis_lock_angular_y = _gun_previous_lock_y
	body.axis_lock_angular_z = _gun_previous_lock_z

	if _gun_collision_restore:
		body.collision_layer = _gun_previous_collision_layer
		body.collision_mask = _gun_previous_collision_mask
		_gun_collision_restore = false

	if not body.freeze:
		body.sleeping = false


func get_gun_body() -> RigidBody3D:
	return _gun_body


## Walk up from a physical bone to the node that implements the kinesis grab.
func _find_kinesis_target(node: Node) -> Node3D:
	var current := node
	while current != null:
		if (
			current is Node3D
			and current.has_method("kinesis_grab")
			and current.has_method("kinesis_hold")
		):
			return current as Node3D
		current = current.get_parent()
	return null


## Keeps the UseComponent contract; the controller owns the gun spring in
## `_physics_process`, so the tool must not apply a second force here.
func hold_gun(_delta: float) -> void:
	pass


func _update_gun_hold(delta: float) -> void:
	if _gun_ragdoll != null:
		if not is_instance_valid(_gun_ragdoll) or _camera == null:
			end_gun_hold()
			return
		var ragdoll_target: Vector3 = (
			_camera.global_position
			- _camera.global_transform.basis.z * _gun_distance
		)
		_gun_ragdoll.call("kinesis_hold", ragdoll_target, delta)
		_gun_ragdoll_throw = (
			(ragdoll_target - _gun_ragdoll_prev_target)
			/ maxf(delta, 0.001)
		).limit_length(18.0)
		_gun_ragdoll_prev_target = ragdoll_target
		return

	if _gun_character != null:
		if not is_instance_valid(_gun_character) or _camera == null:
			end_gun_hold()
			return
		var aim_target: Vector3 = (
			_camera.global_position
			- _camera.global_transform.basis.z * _gun_distance
		)
		if _gun_character.has_method("kinesis_hold"):
			_gun_character.call("kinesis_hold", aim_target, delta)
		_gun_character_throw = (
			(aim_target - _gun_character_prev_target)
			/ maxf(delta, 0.001)
		).limit_length(20.0)
		_gun_character_prev_target = aim_target
		return

	if _gun_body == null:
		return

	if not is_instance_valid(_gun_body) or _camera == null:
		end_gun_hold()
		return

	if _gun_body.freeze:
		_gun_body.sleeping = false
		return

	var target: Vector3 = (
		_camera.global_position
		- _camera.global_transform.basis.z * _gun_distance
	)
	var world_point: Vector3 = _gun_body.to_global(_gun_local_point)
	var offset: Vector3 = world_point - _gun_body.global_position
	var body_mass: float = maxf(_gun_body.mass, 0.1)
	var point_velocity: Vector3 = (
		_gun_body.linear_velocity
		+ _gun_body.angular_velocity.cross(offset)
	)
	var force: Vector3 = (
		(target - world_point) * body_mass * 200.0
		- point_velocity * body_mass * 26.0
	)
	force = force.limit_length(body_mass * 4000.0)

	_gun_body.apply_force(force, offset)
	_gun_body.angular_velocity = Vector3.ZERO
	_gun_body.gravity_scale = 0.0
	_gun_body.sleeping = false


func toggle_gun_freeze() -> void:
	var body := _gun_body

	if body == null or not is_instance_valid(body):
		var hit := _get_gun_hit(build_reach)
		if hit.is_empty():
			return
		body = _resolve_gun_rigid_body(hit.get("collider"))

	if body == null or not is_instance_valid(body):
		return

	if body is SubLevel:
		(body as SubLevel).set_static_frozen(not body.freeze)
	else:
		body.freeze = not body.freeze
		if body.freeze:
			body.linear_velocity = Vector3.ZERO
			body.angular_velocity = Vector3.ZERO
		else:
			body.sleeping = false


func _start_gun_rotate() -> void:
	if _gun_body == null or not is_instance_valid(_gun_body):
		return
	if _gun_body.has_meta("nav_baked") and bool(_gun_body.get_meta("nav_baked")):
		return
	_gun_rotating = true
	if player != null and "camera_look_locked" in player:
		player.set("camera_look_locked", true)


func _stop_gun_rotate() -> void:
	if not _gun_rotating:
		return
	_gun_rotating = false
	if player != null and "camera_look_locked" in player:
		player.set("camera_look_locked", false)


## Mouse-driven rotation: horizontal motion yaws around the world up axis,
## vertical motion pitches around the camera right axis. Holding sprint snaps the
## result to the nearest cardinal orientation.
func _apply_gun_mouse_rotation(event: InputEventMouseMotion) -> void:
	if (
		_gun_body == null
		or not is_instance_valid(_gun_body)
		or _camera == null
	):
		_stop_gun_rotate()
		return

	var relative := event.relative
	if relative.length_squared() <= 0.0001:
		return

	var yaw_axis: Vector3 = Vector3.UP
	var pitch_axis: Vector3 = _camera.global_transform.basis.x
	var body_basis: Basis = _gun_body.global_transform.basis
	var delta := (
		Basis(yaw_axis, -relative.x * GUN_MOUSE_ROTATE_SPEED)
		* Basis(pitch_axis, -relative.y * GUN_MOUSE_ROTATE_SPEED)
	)
	var new_basis := (delta * body_basis).orthonormalized()
	if Input.is_action_pressed("sprint"):
		var snapped_basis := _snap_basis_cardinal(new_basis)
		if snapped_basis.determinant() < 0.0:
			snapped_basis = Basis(
				snapped_basis.x,
				-snapped_basis.y,
				-snapped_basis.z
			)
		new_basis = snapped_basis

	var pivot: Vector3 = _gun_body.to_global(_gun_local_point)
	_gun_body.global_transform = Transform3D(
		new_basis,
		pivot - new_basis * _gun_local_point
	)
	_gun_body.angular_velocity = Vector3.ZERO
	_gun_body.sleeping = false


func _snap_basis_cardinal(basis: Basis) -> Basis:
	var x := _nearest_world_axis(basis.x, Vector3.ZERO)
	var y := _nearest_world_axis(basis.y, x)
	var z := x.cross(y).normalized()
	return Basis(x, y, z)


func _nearest_world_axis(value: Vector3, exclude: Vector3) -> Vector3:
	var axes: Array[Vector3] = [
		Vector3.RIGHT,
		Vector3.LEFT,
		Vector3.UP,
		Vector3.DOWN,
		Vector3.BACK,
		Vector3.FORWARD,
	]
	var best := Vector3.RIGHT
	var best_dot := -INF
	for axis: Vector3 in axes:
		if exclude != Vector3.ZERO and absf(axis.dot(exclude)) > 0.5:
			continue
		var score: float = value.dot(axis)
		if score > best_dot:
			best_dot = score
			best = axis
	return best


## Q rotates the held body around the view axis, at the point the beam holds,
## so the object turns without drifting away from the camera.
func rotate_gun_held(step_degrees: float) -> bool:
	if (
		_gun_body == null
		or not is_instance_valid(_gun_body)
		or _camera == null
	):
		return false

	if _gun_body.freeze:
		if _gun_body is SubLevel:
			(_gun_body as SubLevel).set_static_frozen(false)
		else:
			_gun_body.freeze = false

	var axis: Vector3 = -_camera.global_transform.basis.z
	var pivot: Vector3 = _gun_body.to_global(_gun_local_point)
	var basis := Basis(axis, deg_to_rad(step_degrees)) * _gun_body.global_transform.basis
	basis = basis.orthonormalized()
	_gun_body.global_transform = Transform3D(
		basis,
		pivot - basis * _gun_local_point
	)
	_gun_body.angular_velocity = Vector3.ZERO
	_gun_body.sleeping = false
	return true


## Render-frame camera transform. The beam endpoints must be evaluated on the
## same interpolated time base as the physics body, otherwise lateral/vertical
## camera movement makes a correctly-rebuilt beam appear to flicker/swim.
func _camera_render_transform() -> Transform3D:
	if _camera == null or not is_instance_valid(_camera):
		return Transform3D.IDENTITY
	return _camera.get_global_transform_interpolated()


## The physics gun's beam starts at the viewmodel's muzzle marker (`Emitter` in
## `physics_gun.tscn`), not at the camera. The muzzle's *local* offset is kept
## and re-applied to the interpolated camera, so viewmodel sway stays smooth
## without inheriting the camera's physics-frame snap.
func _gun_muzzle_position() -> Vector3:
	var camera_xform := _camera_render_transform()

	if is_instance_valid(_hand) and _hand.has_method("get_muzzle_position"):
		var muzzle: Vector3 = _hand.call("get_muzzle_position")
		if _camera != null and is_instance_valid(_camera):
			var local: Vector3 = _camera.global_transform.affine_inverse() * muzzle
			return camera_xform * local
		return muzzle

	if _camera != null:
		return camera_xform.origin - camera_xform.basis.z * 0.35

	return Vector3.ZERO


func _ensure_gun_beam() -> void:
	if is_instance_valid(_gun_beam):
		return

	_gun_beam = MeshInstance3D.new()
	_gun_beam.name = "PhysicsGunBeam"
	_gun_beam.top_level = true
	_gun_beam.physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
	_gun_beam.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_gun_beam.mesh = ImmediateMesh.new()

	var material := StandardMaterial3D.new()
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	material.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
	material.depth_draw_mode = BaseMaterial3D.DEPTH_DRAW_DISABLED
	material.cull_mode = BaseMaterial3D.CULL_DISABLED
	material.no_depth_test = false
	material.render_priority = RenderOrder.WORLD_TRANSPARENT
	material.vertex_color_use_as_albedo = true
	material.albedo_color = Color.WHITE
	_gun_beam.material_override = material

	get_tree().current_scene.add_child.call_deferred(_gun_beam)


## Curved GMod-style energy beam from the gun emitter to the held point.
## Exits along the gun's forward axis and bends smoothly toward the grabbed
## object as it lags behind camera movement, with proper depth testing so it
## never draws over the viewmodel or world geometry.
func _update_gun_beam(from: Vector3, to: Vector3) -> void:
	_ensure_gun_beam()
	if not is_instance_valid(_gun_beam):
		return

	var direction: Vector3 = to - from
	var length: float = direction.length()
	if length < 0.01:
		_gun_beam.visible = false
		return

	var im := _gun_beam.mesh as ImmediateMesh
	if im == null:
		return
	im.clear_surfaces()

	# Quadratic Bezier control point along the camera/gun aim direction so the
	# beam curves smoothly like the GMod physgun when dragging/swinging objects.
	var cam_xform := _camera_render_transform()
	var aim_fwd: Vector3 = -cam_xform.basis.z
	if aim_fwd.length_squared() < 0.0001:
		aim_fwd = direction / length
	else:
		aim_fwd = aim_fwd.normalized()

	var p0: Vector3 = from
	var p2: Vector3 = to
	var p1: Vector3 = p0 + aim_fwd * (length * 0.48)

	var segments: int = 16
	var sides: int = 8
	var points: Array[Vector3] = []
	var tangents: Array[Vector3] = []
	points.resize(segments + 1)
	tangents.resize(segments + 1)

	for i in range(segments + 1):
		var t: float = float(i) / float(segments)
		var omt: float = 1.0 - t
		points[i] = omt * omt * p0 + 2.0 * omt * t * p1 + t * t * p2
		var tan_v: Vector3 = 2.0 * omt * (p1 - p0) + 2.0 * t * (p2 - p1)
		if tan_v.length_squared() < 0.0001:
			tan_v = direction
		tangents[i] = tan_v.normalized()

	_gun_beam.global_transform = Transform3D.IDENTITY

	# Outer cyan glow shell + bright white-cyan inner core.
	_emit_beam_tube(im, points, tangents, sides, 0.028, Color(0.15, 0.85, 1.0, 0.42))
	_emit_beam_tube(im, points, tangents, sides, 0.011, Color(0.78, 0.98, 1.0, 0.92))
	_gun_beam.visible = true


func _emit_beam_tube(
	im: ImmediateMesh,
	points: Array[Vector3],
	tangents: Array[Vector3],
	sides: int,
	base_radius: float,
	col: Color
) -> void:
	var seg_count: int = points.size() - 1
	if seg_count < 1:
		return

	var rings: Array[PackedVector3Array] = []
	rings.resize(points.size())
	var prev_normal := Vector3.UP

	for i in range(points.size()):
		var t: float = float(i) / float(seg_count)
		var tang: Vector3 = tangents[i]
		# Parallel-transport frame to avoid twisting along the curve.
		var n: Vector3 = prev_normal - tang * prev_normal.dot(tang)
		if n.length_squared() < 0.0001:
			var fallback := Vector3.RIGHT if absf(tang.dot(Vector3.UP)) > 0.95 else Vector3.UP
			n = fallback.cross(tang)
		n = n.normalized()
		prev_normal = n
		var b: Vector3 = tang.cross(n).normalized()

		# Slight taper near the muzzle and flare near the grab point.
		var radius: float = base_radius * (0.75 + 0.45 * t)
		var ring := PackedVector3Array()
		ring.resize(sides)
		for s in range(sides):
			var ang: float = TAU * float(s) / float(sides)
			ring[s] = points[i] + (n * cos(ang) + b * sin(ang)) * radius
		rings[i] = ring

	im.surface_begin(Mesh.PRIMITIVE_TRIANGLES)
	for i in range(seg_count):
		var r0: PackedVector3Array = rings[i]
		var r1: PackedVector3Array = rings[i + 1]
		for s in range(sides):
			var sn: int = (s + 1) % sides
			var v00: Vector3 = r0[s]
			var v01: Vector3 = r0[sn]
			var v10: Vector3 = r1[s]
			var v11: Vector3 = r1[sn]

			im.surface_set_color(col)
			im.surface_add_vertex(v00)
			im.surface_set_color(col)
			im.surface_add_vertex(v10)
			im.surface_set_color(col)
			im.surface_add_vertex(v11)

			im.surface_set_color(col)
			im.surface_add_vertex(v00)
			im.surface_set_color(col)
			im.surface_add_vertex(v11)
			im.surface_set_color(col)
			im.surface_add_vertex(v01)
	im.surface_end()


## Click/drag/brush entry point for moving sub-levels. Returns true when the
## click belonged to a sub-level so the world-grid path does not also run.
func _try_sublevel_edit(placing: bool) -> bool:
	var hit := _get_build_hit()
	if hit.is_empty():
		return false

	var sublevel := _sublevel_from_collider(hit.get("collider"))
	if sublevel == null:
		return false

	var host := VOXEL_CELL_HOST.new(sublevel)
	if not host.can_edit():
		return true

	var hit_cell := _sublevel_hit_cell(sublevel, hit)
	if not host.has_cell(hit_cell):
		return true

	# Placeables on a sub-level are attached to the body so they move with it.
	if placing and _selected_placeable_scene != null:
		_place_placeable_on_sublevel(sublevel, hit, hit_cell)
		return true

	# Brushes are a single click in both directions, matching the world path.
	if brush_mode:
		_apply_sublevel_brush(sublevel, hit, hit_cell, not placing)
		return true

	_begin_sublevel_area(sublevel, hit, hit_cell, placing)
	return true


func _sublevel_hit_cell(sublevel: SubLevel, hit: Dictionary) -> Vector3i:
	return VOXEL_CELL_HOST.new(sublevel).hit_cell(hit.position, hit.normal)


## Starts a local drag rectangle on the body. Anchor/target/cells stay in the
## sub-level's local grid, so a moving body can be edited without converting
## through the world grid.
func _begin_sublevel_area(
	sublevel: SubLevel,
	hit: Dictionary,
	hit_cell: Vector3i,
	placing: bool
) -> bool:
	if _area_active:
		return false

	var host := VOXEL_CELL_HOST.new(sublevel)
	var face := host.local_face_normal(hit.normal)
	var target_item := host.item_at(hit_cell)
	var anchor := hit_cell

	if placing and build_tool != BuildTool.CLEAR:
		anchor = _placement_anchor(hit_cell, face)

	var needs_item := (
		build_tool != BuildTool.CLEAR
		and build_tool != BuildTool.FLATTEN
	)
	if (
		placing
		and needs_item
		and _current_build_item() == -1
		and _active_palette_id().is_empty()
	):
		return false

	_area_sublevel = sublevel
	_area_face = face
	_area_anchor = anchor
	_area_target = anchor
	_area_destroying = not placing
	_area_target_cell = hit_cell
	_area_target_item = target_item
	_area_source_item = -1
	_area_source_color = -1
	_area_resolved_item = -1
	_area_resolved_orientation = 0
	_area_placeable_scene = null
	_area_placeable_hit = {}
	_area_palette_id = _active_palette_id() if placing else ""
	_area_anchor_hit = hit.duplicate()

	if placing and _area_palette_id.is_empty():
		_area_source_item = _current_build_item()
		_area_source_color = _current_build_color()
		if _area_source_item != -1:
			var resolved := _resolve_placement(_area_source_item, [anchor])
			_area_resolved_item = int(resolved["item"])
			_area_resolved_orientation = int(resolved["orientation"])

	# Drag planes follow the body's local floor/wall axes, not world axes and
	# not necessarily the clicked face. Floor = local Y; wall = the local
	# horizontal axis most face-on to the camera.
	_area_plane_axis = _sublevel_plane_axis(sublevel)
	_area_plane_point = sublevel.to_global(
		sublevel.cell_center_local(anchor)
	)
	_area_plane_normal = (
		sublevel.global_transform.basis * _axis_vector(_area_plane_axis)
	).normalized()

	_area_active = true
	_area_cells = _collect_area_cells(anchor, anchor, _area_destroying)
	_area_last_size = _area_cells_size_key(_area_cells)
	_hold_time = 0.0
	_drag_unlocked = false

	if placing:
		_place_held = true
	else:
		_break_held = true

	_show_sublevel_area_preview(sublevel, _area_cells, _area_destroying)

	if _hand != null:
		_hand.call("play_place_swing" if placing else "play_break_swing")
		_hand.call("set_shaking", true)
	return true


func _refresh_sublevel_area_target(force: bool = false) -> void:
	if not is_instance_valid(_area_sublevel):
		_cancel_build_drag()
		return

	# Re-anchor the drag plane to the body each tick so a moving (or slowly
	# rotating) sub-level does not leave the rectangle behind in world space.
	_area_plane_point = _area_sublevel.to_global(
		_area_sublevel.cell_center_local(_area_anchor)
	)
	_area_plane_normal = (
		_area_sublevel.global_transform.basis * _axis_vector(_area_plane_axis)
	).normalized()

	var projected: Variant = _ray_plane_point(
		_area_plane_point,
		_area_plane_normal
	)
	if projected == null:
		return

	var cell: Vector3i = _sublevel_cell_from_plane_point(
		_area_sublevel,
		projected,
		_area_plane_axis
	)
	cell = _clamp_area_target(_area_anchor, cell)

	if not force and cell == _area_target:
		return

	_area_target = cell
	_area_cells = _collect_area_cells(
		_area_anchor,
		cell,
		_area_destroying
	)

	var size_key := _area_cells_size_key(_area_cells)
	if size_key != _area_last_size:
		var new_volume := _area_size_volume(size_key)
		var old_volume := _area_size_volume(_area_last_size)
		_area_last_size = size_key
		if new_volume >= old_volume:
			_play_build_increment(1.02, 1.10)
		else:
			_play_build_increment(0.82, 0.90)

	if _hand != null:
		_hand.call("set_shaking", true, _area_cells.size())

	_show_sublevel_area_preview(
		_area_sublevel,
		_area_cells,
		_area_destroying
	)


func _sublevel_cell_from_plane_point(
	sublevel: SubLevel,
	point: Vector3,
	axis: int
) -> Vector3i:
	var local: Vector3 = sublevel.to_local(point) / sublevel.block_size
	var cell := Vector3i(
		roundi(local.x),
		roundi(local.y),
		roundi(local.z)
	)
	# The drag is flat: the plane's axis never leaves the anchor layer.
	cell[axis] = _area_anchor[axis]
	return cell


func _finish_sublevel_area() -> void:
	if _drag_unlocked:
		_refresh_sublevel_area_target(true)

	var sublevel := _area_sublevel
	var destroying := _area_destroying
	var face := _area_face
	var resolved_item := _area_resolved_item
	var resolved_orientation := _area_resolved_orientation
	var source_color := _area_source_color
	var area_palette_id := _area_palette_id
	var cells: Array[Vector3i] = []
	cells.append_array(_area_cells)

	_area_active = false
	_area_sublevel = null
	_area_destroying = false
	_drag_unlocked = false
	_hold_time = 0.0
	_area_last_size = Vector3i.ZERO
	_area_cells.clear()
	_area_face_info.clear()
	_area_source_item = -1
	_area_source_color = -1
	_area_resolved_item = -1
	_area_resolved_orientation = 0
	_area_placeable_scene = null
	_area_placeable_hit = {}
	_area_palette_id = ""
	_area_anchor_hit = {}
	_place_held = false
	_break_held = false
	_stop_build_loop()
	_hide_sublevel_ghost()

	if _hand != null:
		_hand.call("set_shaking", false)

	if (
		sublevel == null
		or not is_instance_valid(sublevel)
		or cells.is_empty()
	):
		return

	_apply_sublevel_cells(
		sublevel,
		cells,
		destroying,
		face,
		resolved_item,
		resolved_orientation,
		source_color,
		area_palette_id
	)

	if _hand != null:
		_hand.call("play_impact")


func _apply_sublevel_brush(
	sublevel: SubLevel,
	hit: Dictionary,
	hit_cell: Vector3i,
	removing: bool
) -> void:
	if sublevel == null or not is_instance_valid(sublevel):
		return

	var host := VOXEL_CELL_HOST.new(sublevel)
	var face := host.local_face_normal(hit.normal)
	var target_item := host.item_at(hit_cell)
	var volume := _host_brush_volume(
		host,
		hit_cell,
		face,
		target_item,
		removing
	)
	if volume.is_empty():
		return

	var tool := BuildTool.CLEAR if removing else build_tool
	var changed := _mutate_sublevel(
		sublevel,
		volume,
		tool,
		removing,
		face
	)
	if changed <= 0:
		return

	_play_sfx(_sfx_land, 0.7 if removing else 1.0, 0.9 if removing else 1.2)
	if _hand != null:
		_hand.call(
			"play_break_swing" if removing else "play_place_swing"
		)


func _host_brush_volume(
	host: VoxelCellHost,
	target_cell: Vector3i,
	face: Vector3i,
	target_item: int,
	removing: bool
) -> Array[Vector3i]:
	if brush_kind == BrushKind.SURFACE:
		if target_item < 0:
			return []
		var tool := BuildTool.CLEAR if removing else build_tool
		var replace_mode := (
			tool == BuildTool.REPLACE
			or tool == BuildTool.CLEAR
			or tool == BuildTool.FLATTEN
		)
		return VOXEL_CELL_HOST.surface_cells(
			host,
			target_cell,
			face,
			target_item,
			replace_mode,
			clampi(brush_params.x, 1, 10)
		)
	if brush_kind == BrushKind.CLUSTER:
		if target_item < 0:
			return []
		return VOXEL_CELL_HOST.cluster_cells(
			host,
			target_cell,
			target_item,
			clampi(brush_params.x, 1, 10)
		)

	var offset := Vector3i.ZERO if removing else _placement_offset(face)
	var result: Array[Vector3i] = []
	for local: Vector3i in _brush_positions():
		result.append(target_cell + offset + local)
	return result


func _apply_sublevel_cells(
	sublevel: SubLevel,
	cells: Array[Vector3i],
	removing: bool,
	face: Vector3i,
	forced_item: int = -1,
	forced_orientation: int = -1,
	forced_color: int = -2,
	palette_override: String = ""
) -> int:
	var tool := BuildTool.CLEAR if removing else build_tool
	return _mutate_sublevel(
		sublevel,
		cells,
		tool,
		removing,
		face,
		forced_item,
		forced_orientation,
		forced_color,
		palette_override
	)


## Shared mutation for sub-level drags and brushes. Edits are applied to a copy
## of the cell dictionary and rebuilt once, so a long drag does not rebuild the
## mesh/collision once per cell.
func _mutate_sublevel(
	sublevel: SubLevel,
	cells: Array[Vector3i],
	tool: int,
	_removing: bool,
	face: Vector3i,
	forced_item: int = -1,
	forced_orientation: int = -1,
	forced_color: int = -2,
	palette_override: String = ""
) -> int:
	if (
		sublevel == null
		or not is_instance_valid(sublevel)
		or cells.is_empty()
	):
		return 0

	var data: Dictionary = sublevel.cells.duplicate(true)
	var changed := 0
	var palette_entries: Array[Dictionary] = []
	var palette_id := palette_override if not palette_override.is_empty() else _active_palette_id()
	if not palette_id.is_empty() and hud_manager != null:
		palette_entries = hud_manager.get_palette_block_entries(palette_id)

	match tool:
		BuildTool.CLEAR:
			for cell: Vector3i in cells:
				if data.erase(cell):
					changed += 1
			if changed > 0:
				_remove_sublevel_placeables(sublevel, cells)
		BuildTool.REPLACE, BuildTool.FLATTEN:
			for cell: Vector3i in cells:
				if not data.has(cell):
					continue
				var placement := _sublevel_placement(
					cell,
					palette_entries,
					forced_item,
					forced_orientation,
					forced_color
				)
				if placement.is_empty():
					continue
				data[cell] = placement
				changed += 1
		BuildTool.OVERLAY:
			var direction := face if face != Vector3i.ZERO else Vector3i.UP
			for cell: Vector3i in cells:
				if not data.has(cell):
					continue
				var above := cell + direction
				if data.has(above):
					continue
				var placement := _sublevel_placement(
					cell,
					palette_entries,
					forced_item,
					forced_orientation,
					forced_color
				)
				if placement.is_empty():
					continue
				data[above] = placement
				changed += 1
		_:
			for cell: Vector3i in cells:
				if tool == BuildTool.FILL and data.has(cell):
					continue
				if _sublevel_cell_overlaps_player(sublevel, cell):
					continue
				if data.has(cell):
					continue
				var placement := _sublevel_placement(
					cell,
					palette_entries,
					forced_item,
					forced_orientation,
					forced_color
				)
				if placement.is_empty():
					continue
				data[cell] = placement
				changed += 1

	if changed == 0:
		return 0

	if data.is_empty():
		sublevel.move_placeables_to(sublevel.get_parent())
		sublevel.queue_free()
	else:
		sublevel.set_cells(data)

	return changed


func _sublevel_placement(
	cell: Vector3i,
	palette_entries: Array[Dictionary],
	forced_item: int = -1,
	forced_orientation: int = -1,
	forced_color: int = -2
) -> Dictionary:
	if palette_entries.is_empty() and forced_item >= 0:
		return {
			"item": forced_item,
			"orientation": forced_orientation if forced_orientation >= 0 else 0,
			"color": forced_color if forced_color != -2 else _current_build_color(),
		}
	var item := -1
	var color_index := -1
	if not palette_entries.is_empty():
		var chosen: Dictionary = palette_entries[randi() % palette_entries.size()]
		item = int(chosen.get("item_id", -1))
		color_index = int(chosen.get("color_index", -1))
	else:
		item = _current_build_item()
		color_index = forced_color if forced_color != -2 else _current_build_color()
	if item < 0:
		return {}
	var resolved := _resolve_placement(item, [cell])
	resolved["color"] = color_index
	return resolved


func _sublevel_cell_overlaps_player(
	sublevel: SubLevel,
	cell: Vector3i
) -> bool:
	if sublevel == null:
		return false
	return _host_cell_overlaps_player(
		VOXEL_CELL_HOST.new(sublevel),
		cell
	)


func _remove_sublevel_placeables(
	sublevel: SubLevel,
	cells: Array[Vector3i]
) -> void:
	if sublevel == null or not is_instance_valid(sublevel) or cells.is_empty():
		return

	var wanted: Dictionary = {}
	for cell: Vector3i in cells:
		wanted[cell] = true

	for child in sublevel.get_children():
		if not child is Node3D or not child.is_in_group("placeables"):
			continue
		var cell := sublevel.local_cell_at_world(
			(child as Node3D).global_position
		)
		if wanted.has(cell):
			child.queue_free()


## Attaches a placeable to the sub-level body so it moves and rotates with it.
func _place_placeable_on_sublevel(
	sublevel: SubLevel,
	hit: Dictionary,
	hit_cell: Vector3i
) -> void:
	if _selected_placeable_scene == null or sublevel == null:
		return

	var normal: Vector3 = hit.get("normal", Vector3.UP)
	var face := _local_face_normal(sublevel, normal)
	var target := hit_cell + face
	var instance: Node = _selected_placeable_scene.instantiate()
	if instance == null:
		return

	var overrides: Dictionary = (
		hud_manager.get_placeable_overrides()
		if hud_manager != null
		else {}
	)
	for key in overrides:
		if key in instance:
			instance.set(key, overrides[key])

	if _placeable_requires_support(instance) and normal.y <= 0.5:
		instance.free()
		_play_sfx(_sfx_build_cancel, 1.0, 1.0)
		return

	get_tree().current_scene.add_child(instance)

	if instance is Node3D:
		var world_pos := sublevel.to_global(
			sublevel.cell_center_local(target)
		)
		var spin := _manual_rotation * PI * 0.5
		if randomize_foliage_yaw and instance.is_in_group("foliage"):
			spin += randf() * TAU
		var sub_normal: Vector3 = (
			sublevel.global_transform.basis.inverse() * normal
		).normalized()
		var basis := (
			sublevel.global_transform.basis
			* _placeable_basis_for_hit(
				{"normal": sub_normal},
				spin,
				(instance as Node3D).basis
			)
		)
		(instance as Node3D).global_transform = Transform3D(
			basis,
			world_pos
		)

	instance.add_to_group("placeables")

	if instance is Node3D:
		(instance as Node3D).reparent(sublevel, true)

	if instance is Node3D:
		GlobalData.report_environment_change(
			(instance as Node3D).global_position,
			"placeable_added",
			{
				"scene": String(instance.scene_file_path),
				"name": String(instance.name),
			}
		)

	_play_sfx(_sfx_land, 1.0, 1.2)
	if _hand != null:
		_hand.call("play_place_swing")


func _update_sublevel_face_indicator(sublevel: SubLevel, hit: Dictionary) -> void:
	if _face_indicator == null or sublevel == null or not is_instance_valid(sublevel):
		_hide_face_indicator()
		return

	var host := VOXEL_CELL_HOST.new(sublevel)
	var cell := host.hit_cell(hit.position, hit.normal)
	if not host.has_cell(cell):
		_hide_face_indicator()
		return

	var local_face: Vector3i = host.local_face_normal(hit.normal)
	var local_axis := Vector3(local_face)
	var local_u: Vector3
	if absf(local_axis.y) > 0.5:
		local_u = Vector3.RIGHT
	else:
		local_u = Vector3.UP.cross(local_axis).normalized()
	var local_v: Vector3 = local_axis.cross(local_u).normalized()

	var size: Vector3 = sublevel.block_size
	var half_u: float = absf(size.dot(local_u)) * 0.5
	var half_v: float = absf(size.dot(local_v)) * 0.5
	var local_center: Vector3 = sublevel.cell_center_local(cell)
	var local_face_center: Vector3 = local_center + local_axis * (
		absf(size.dot(local_axis)) * 0.5 + 0.004
	)
	var local_hit: Vector3 = sublevel.to_local(hit.position)
	var offset: Vector3 = local_hit - local_face_center
	var u: float = clampf(offset.dot(local_u) / maxf(half_u, 0.0001), -1.0, 1.0)
	var v: float = clampf(offset.dot(local_v) / maxf(half_v, 0.0001), -1.0, 1.0)
	var zone: int = _face_zone_for_uv(u, v)

	_last_face_info = {
		"axis": local_axis,
		"cell": cell,
		"tangent_u": local_u,
		"tangent_v": local_v,
		"u": u,
		"v": v,
		"zone": zone,
	}

	var key := "sl:%d:%d:%d:%d|%d|%d" % [
		sublevel.get_instance_id(),
		cell.x,
		cell.y,
		cell.z,
		int(local_axis.x + local_axis.y * 2.0 + local_axis.z * 3.0),
		zone,
	]
	if key != _face_key or _face_indicator.mesh == null:
		_face_key = key
		_build_face_mesh(zone)

	var body_xform: Transform3D = sublevel.get_global_transform_interpolated()
	var world_face_center: Vector3 = body_xform * local_face_center
	var world_basis: Basis = body_xform.basis
	_face_indicator.transform = Transform3D(
		Basis(
			world_basis * (local_u * half_u),
			world_basis * (local_v * half_v),
			world_basis * local_axis
		),
		world_face_center
	)
	_face_indicator.visible = true


func _ensure_sublevel_area_preview(
	sublevel: SubLevel
) -> MultiMeshInstance3D:
	if is_instance_valid(_sublevel_area_preview):
		if _sublevel_area_preview.get_parent() != sublevel:
			_sublevel_area_preview.reparent(sublevel, false)
			_sublevel_area_preview.transform = Transform3D.IDENTITY
			_sublevel_area_preview.reset_physics_interpolation()
		return _sublevel_area_preview

	_sublevel_area_preview = MultiMeshInstance3D.new()
	_sublevel_area_preview.name = "SubLevelAreaPreview"
	# Inherit the parent RigidBody3D's physics interpolation so the ghost stays
	# locked to SubLevel._visual while the body moves or settles.
	_sublevel_area_preview.physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_INHERIT
	_sublevel_area_preview.cast_shadow = (
		GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	)

	var box := BoxMesh.new()
	box.size = sublevel.block_size * 0.98
	_sublevel_area_multimesh = MultiMesh.new()
	_sublevel_area_multimesh.transform_format = MultiMesh.TRANSFORM_3D
	_sublevel_area_multimesh.mesh = box
	_sublevel_area_preview.multimesh = _sublevel_area_multimesh

	var material := StandardMaterial3D.new()
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	material.cull_mode = BaseMaterial3D.CULL_DISABLED
	material.albedo_color = PLACE_PREVIEW_COLOR
	material.render_priority = RenderOrder.BUILD_GHOST
	_sublevel_area_preview.material_override = material

	# Parented to the body: local cell transforms stay valid while it moves.
	sublevel.add_child(_sublevel_area_preview)
	_sublevel_area_preview.transform = Transform3D.IDENTITY
	_sublevel_area_preview.reset_physics_interpolation()
	_sublevel_area_preview.visible = false
	return _sublevel_area_preview


func _show_sublevel_ghost(sublevel: SubLevel, hit: Dictionary) -> void:
	var host := VOXEL_CELL_HOST.new(sublevel)
	var hit_cell := host.hit_cell(hit.position, hit.normal)
	if not host.has_cell(hit_cell):
		return

	var clearing := build_tool == BuildTool.CLEAR
	var face := host.local_face_normal(hit.normal)

	if brush_mode:
		var target_item := host.item_at(hit_cell)
		var volume := _host_brush_volume(
			host,
			hit_cell,
			face,
			target_item,
			clearing
		)
		if not volume.is_empty():
			_show_sublevel_area_preview(sublevel, volume, clearing)
			return

	var target := hit_cell if clearing else _placement_anchor(hit_cell, face)
	_show_sublevel_area_preview(sublevel, [target], clearing)


## Exact per-cell preview for a drag rectangle or brush volume. The MultiMesh
## is a child of the body, so it follows interpolation and a moving sub-level.
func _show_sublevel_area_preview(
	sublevel: SubLevel,
	cells: Array[Vector3i],
	destroying: bool
) -> void:
	if (
		sublevel == null
		or not is_instance_valid(sublevel)
		or cells.is_empty()
	):
		_hide_sublevel_ghost()
		return

	var preview := _ensure_sublevel_area_preview(sublevel)
	if _sublevel_area_multimesh == null:
		return

	var item: int = -1
	var orientation: int = 0
	if not destroying:
		if _area_source_item != -1 and _area_resolved_item != -1:
			item = _area_resolved_item
			orientation = _area_resolved_orientation
		elif _area_palette_id.is_empty():
			var selected: int = _current_build_item()
			if selected != -1:
				var resolved: Dictionary = _resolve_placement(selected, cells)
				item = int(resolved["item"])
				orientation = int(resolved["orientation"])

	var mesh: Mesh = null
	var mesh_transform := Transform3D.IDENTITY
	var lib: MeshLibrary = sublevel.mesh_library
	if not destroying and lib != null and item != -1:
		var item_mesh: Mesh = lib.get_item_mesh(item)
		if item_mesh != null:
			mesh = item_mesh
			mesh_transform = lib.get_item_mesh_transform(item)
	if mesh == null:
		if _sublevel_fallback_box == null:
			_sublevel_fallback_box = BoxMesh.new()
		var target_size: Vector3 = sublevel.block_size * 0.98
		if not _sublevel_fallback_box.size.is_equal_approx(target_size):
			_sublevel_fallback_box.size = target_size
		mesh = _sublevel_fallback_box

	var placement_basis := Basis.IDENTITY
	if orientation != 0:
		if sublevel.orientation_provider.is_valid():
			var val: Variant = sublevel.orientation_provider.call(orientation)
			if val is Basis:
				placement_basis = val as Basis
		elif grid_map != null:
			placement_basis = grid_map.get_orientation_basis(orientation)

	var mesh_basis: Basis = placement_basis * mesh_transform.basis
	var mesh_origin: Vector3 = placement_basis * mesh_transform.origin

	if _sublevel_area_multimesh.mesh != mesh:
		_sublevel_area_multimesh.mesh = mesh
	var needed: int = cells.size()
	if _sublevel_area_multimesh.instance_count < needed:
		_sublevel_area_multimesh.instance_count = maxi(needed, max_build_area_volume)
	_sublevel_area_multimesh.visible_instance_count = needed

	for index in needed:
		_sublevel_area_multimesh.set_instance_transform(
			index,
			Transform3D(
				mesh_basis,
				sublevel.cell_center_local(cells[index]) + mesh_origin
			)
		)

	var material := preview.material_override as StandardMaterial3D
	if material != null:
		material.albedo_color = _preview_color(destroying, false)
	preview.visible = true


func _hide_sublevel_ghost() -> void:
	if is_instance_valid(_sublevel_area_preview):
		_sublevel_area_preview.visible = false


func _find_placeable_ancestor(collider: Object) -> Node:
	var node: Node = collider as Node

	while node != null and node != get_tree().root:
		if node.is_in_group("placeables"):
			return node
		node = node.get_parent()

	return null

func _toggle_build_mode() -> void:
	build_mode_active = !build_mode_active

	if build_mode_active:
		_get_grid_map()
	else:
		inventory_open = false
		_cancel_build_drag()

	_update_build_ui()

func _toggle_inventory() -> void:
	if not build_mode_active: return

	inventory_open = !inventory_open
	if inventory_open:
		_cancel_build_drag()
		_primary_use_held = false
		_stop_grab()
		end_gun_hold()
		_get_grid_map()

	_update_build_ui()


## Opens the inventory without requiring the player to press its key. Used after
## loading a demo state so the Simulation/Optimizer tools are immediately
## available while time stays paused.
func open_inventory() -> void:
	if not build_mode_active:
		build_mode_active = true
	if inventory_open:
		return
	inventory_open = true
	_cancel_build_drag()
	_get_grid_map()
	_update_build_ui()


## Closes the inventory from script. The inventory_toggled signal fires through
## _update_build_ui, which lets the Load State flow resume time.
func close_inventory() -> void:
	if not inventory_open:
		return
	inventory_open = false
	_update_build_ui()

func _update_build_ui() -> void:
	if not hud_manager: return

	if inventory_open != _last_inventory_signal:
		_last_inventory_signal = inventory_open
		inventory_toggled.emit(inventory_open)

	var item_name = ""
	var active_palette := _active_palette_id()
	if not active_palette.is_empty():
		item_name = hud_manager.get_palette_name(active_palette)
	elif _selected_placeable_scene:
		item_name = _selected_placeable_scene.resource_path.get_file().get_basename().capitalize()
	elif grid_map and grid_map.mesh_library:
		var current_item_id: int = _current_build_item()
		if current_item_id != -1:
			item_name = grid_map.mesh_library.get_item_name(current_item_id)

	hud_manager.update_build_ui(build_mode_active, inventory_open, item_name)
	_refresh_held_use_component()
	_update_hand()


## Detects whether the selected placeable scene is a held tool. The temp scene
## is never added to the tree; it is only used to find a UseComponent.
func _refresh_held_use_component() -> void:
	if _held_use_scene == _selected_placeable_scene:
		if not inventory_open and is_instance_valid(_held_use_component) and hud_manager != null:
			var live_overrides := hud_manager.get_placeable_overrides()
			for key in live_overrides:
				if key in _held_use_component:
					_held_use_component.set(key, live_overrides[key])
		return

	_primary_use_held = false
	if _grab_body != null:
		_stop_grab()
	if _gun_body != null:
		end_gun_hold()

	_held_use_scene = _selected_placeable_scene

	if is_instance_valid(_held_use_component):
		_held_use_component.tool_preview_hidden()
		_held_use_component.queue_free()
	_held_use_component = null

	if _selected_placeable_scene == null:
		return

	var temp := _selected_placeable_scene.instantiate()
	var component := ComponentLookup.find_use(temp)

	if component != null:
		# Keep the component alive after the inspection instance is freed. It
		# is a plain Node, so it can live under the controller.
		component.get_parent().remove_child(component)
		component.owner = null
		add_child(component)
		_held_use_component = component

		if hud_manager != null:
			var overrides := hud_manager.get_placeable_overrides()
			for key in overrides:
				if key in component:
					component.set(key, overrides[key])

	temp.free()


func _use_held_tool(alt: bool) -> void:
	if _held_use_component == null or not _held_use_component.can_use(player):
		return

	var origin := _camera.global_position
	var direction := -_camera.global_transform.basis.z

	if alt:
		_held_use_component.alt_use(player, origin, direction)
	else:
		_held_use_component.use(player, origin, direction)

	if _hand != null:
		_hand.call("play_place_swing")


## Mirrors the held hotbar item onto the first-person hand using its real 3D
## mesh (blocks) or the placeable's own visuals.
func _update_hand() -> void:
	if _hand == null:
		return

	if build_mode_active:
		if _selected_placeable_scene:
			_hand.call("show_placeable", _selected_placeable_scene)
			return

		if grid_map and grid_map.mesh_library:
			var item_id: int = _current_build_item()
			if item_id != -1:
				_hand.call(
					"show_block",
					grid_map.mesh_library,
					item_id,
					_current_build_color()
				)
				return

	_hand.call("clear_item")

## Block currently held in the selected hotbar slot, or -1 when the slot is
## empty. Palette slots return one of their blocks; the preview is rerolled at
## the start of each placement.
func _current_build_item() -> int:
	if hud_manager:
		var palette_id := _active_palette_id()
		if not palette_id.is_empty():
			var entries: Array[Dictionary] = hud_manager.get_palette_block_entries(palette_id)
			if entries.is_empty():
				_palette_preview_item = -1
				_palette_preview_color = -1
			else:
				var found := false
				for e: Dictionary in entries:
					if (
						int(e.get("item_id", -1)) == _palette_preview_item
						and int(e.get("color_index", -1)) == _palette_preview_color
					):
						found = true
						break
				if not found:
					var pick: Dictionary = entries[randi() % entries.size()]
					_palette_preview_item = int(pick.get("item_id", -1))
					_palette_preview_color = int(pick.get("color_index", -1))
			return _palette_preview_item
		_palette_preview_item = -1
		_palette_preview_color = -1
		return hud_manager.get_hotbar_item(
			hud_manager.get_hotbar_selected_slot()
		)

	if build_items.is_empty():
		return -1

	return build_items[0]


func _current_build_color() -> int:
	if hud_manager == null:
		return -1
	if not _active_palette_id().is_empty():
		return _palette_preview_color
	return hud_manager.get_hotbar_color(
		hud_manager.get_hotbar_selected_slot()
	)


func _active_palette_id() -> String:
	if hud_manager == null:
		return ""
	return hud_manager.get_hotbar_palette(hud_manager.get_hotbar_selected_slot())


## Picks the next random block for a selected palette. Called when the slot is
## selected and after each placement, so every stroke can use a different block.
func _reroll_palette_preview() -> void:
	var palette_id := _active_palette_id()
	if palette_id.is_empty() or hud_manager == null:
		_palette_preview_item = -1
		_palette_preview_color = -1
		return
	var entries := hud_manager.get_palette_block_entries(palette_id)
	_palette_preview_item = -1
	_palette_preview_color = -1
	if not entries.is_empty():
		var pick: Dictionary = entries[randi() % entries.size()]
		_palette_preview_item = int(pick.get("item_id", -1))
		_palette_preview_color = int(pick.get("color_index", -1))


func _palette_block_ids(palette_id: String) -> Array[int]:
	var ids: Array[int] = []
	if hud_manager == null:
		return ids
	return hud_manager.get_palette_block_ids(palette_id)

func _select_hotbar_slot(slot: int) -> void:
	if not hud_manager:
		return

	hud_manager.select_hotbar_slot(slot)

func _on_hotbar_slot_selected(slot: int) -> void:
	# The held item follows the selected slot: a block id or a placeable scene.
	_selected_placeable_scene = (
		hud_manager.get_hotbar_placeable(slot)
		if hud_manager
		else null
	)
	_preview_item = -1
	_manual_rotation = 0
	_preview_orientation = -1

	if _area_active:
		_refresh_area_target(true)

	var palette_id: String = hud_manager.get_hotbar_palette(slot) if hud_manager else ""
	_reroll_palette_preview()

	_update_build_ui()

	# Selecting a palette while the inventory is open is an edit action; while
	# playing it is a build item, so the popup stays closed.
	if not palette_id.is_empty() and inventory_open:
		hud_manager.open_hotbar_palette(slot, palette_id)

func _on_inventory_item_selected(id: int) -> void:
	_selected_placeable_scene = null # picking a block exits placeable mode

	if hud_manager:
		var color_index: int = (
			hud_manager.get_last_selected_color()
			if hud_manager.has_method("get_last_selected_color")
			else -1
		)
		hud_manager.assign_hotbar_item(
			hud_manager.get_hotbar_selected_slot(),
			id,
			color_index
		)

	_preview_item = -1
	_manual_rotation = 0
	_preview_orientation = -1
	_update_build_ui()

func _on_placeable_selected(scene: PackedScene) -> void:
	_selected_placeable_scene = scene
	_manual_rotation = 0
	_preview_orientation = -1
	_update_build_ui()

## Interact (E) on the aimed placeable. Components supply the actual behaviour;
## a door/lever uses InteractableComponent, a chest can use ContainerComponent,
## and a GUI opener can use GuiComponent.
func _try_interact() -> void:
	var hit: Dictionary = _get_build_hit()
	if hit.is_empty():
		return

	var placeable := _find_placeable_ancestor(hit.collider)
	if placeable == null:
		return

	var usable := ComponentLookup.find_usable(placeable)
	if usable != null and usable.can_interact(player):
		usable.interact(player)


## Middle-click eyedropper: pick the aimed block (canonicalised to its visible
## inventory variant) or placeable scene into the selected hotbar slot.
func _pick_aimed() -> void:
	var hit: Dictionary = _get_build_hit()
	if hit.is_empty():
		return

	var placeable := _find_placeable_ancestor(hit.collider)
	if placeable != null:
		var path := placeable.scene_file_path
		if path.is_empty():
			return
		var scene := load(path) as PackedScene
		if scene == null or hud_manager == null:
			return

		var placeable_slot := hud_manager.get_hotbar_selected_slot()
		hud_manager.assign_hotbar_placeable(placeable_slot, scene)
		_selected_placeable_scene = scene
		_preview_item = -1
		_manual_rotation = 0
		_preview_orientation = -1
		_refresh_held_use_component()
		_update_build_ui()
		return

	if not _is_grid_collider(hit.collider):
		return

	var cell: Vector3i = grid_map.get_hit_cell(hit.position, hit.normal)
	var item: int = grid_map.get_block_item(cell)
	var water := _get_water_system()
	var water_item: int = water.get_pick_item(cell) if water != null else -1
	var picked := -1
	var picked_color := -1

	if water_item != -1:
		picked = water_item
	elif item != -1:
		picked = _canonical_pick_item(item)
		picked_color = grid_map.get_block_color(cell)

	if picked == -1 or hud_manager == null:
		return

	var slot := hud_manager.get_hotbar_selected_slot()
	hud_manager.assign_hotbar_item(slot, picked, picked_color)
	_selected_placeable_scene = null
	_preview_item = -1
	_manual_rotation = 0
	_preview_orientation = -1
	_refresh_held_use_component()
	_update_build_ui()


## Maps a placed slab/panel/stair variant back to the single visible inventory
## entry for that shape, so the eyedropper does not select a hidden item.
func _canonical_pick_item(item: int) -> int:
	if grid_map == null or grid_map.mesh_library == null:
		return item

	var item_name := String(grid_map.mesh_library.get_item_name(item))
	var ctm := item_name.begins_with("Auto_Connect_")
	var item_prefix := "Auto_Connect_" if ctm else "Auto_"
	var slab_material := _slab_material(item_name)
	if not slab_material.is_empty():
		var slab_item := _find_library_item(
			item_prefix + "Slab_Top_" + slab_material
		)
		if slab_item != -1:
			return slab_item

	var panel_material := _panel_material(item_name)
	if not panel_material.is_empty():
		var panel_item := _find_library_item(
			item_prefix + "Panel_Top_" + panel_material
		)
		if panel_item != -1:
			return panel_item

	var overlay_material := _overlay_material(item_name)
	if not overlay_material.is_empty():
		var overlay_item := _find_library_item(
			item_prefix + "Overlay_Top_" + overlay_material
		)
		if overlay_item != -1:
			return overlay_item

	var stair_material := _stair_material(item_name)
	if not stair_material.is_empty():
		var stair_item := _find_library_item(
			item_prefix + "Stairs_" + stair_material
		)
		if stair_item != -1:
			return stair_item

	return item


func _water_kind_for_item(item: int) -> String:
	if grid_map == null or grid_map.mesh_library == null:
		return ""

	var item_name := String(grid_map.mesh_library.get_item_name(item))
	if item_name in [
		"Water_Surface",
		"Water_Full",
		"Water_Slab",
		"Water_Panel",
	]:
		return item_name
	return ""


func _get_water_system() -> WaterSystem:
	if grid_map == null:
		_get_grid_map()
	if grid_map == null:
		return null
	return grid_map.get_water_system()


func _get_build_hit() -> Dictionary:
	var from: Vector3 = _camera.global_position
	var to: Vector3 = from - _camera.global_transform.basis.z * build_reach
	var query := PhysicsRayQueryParameters3D.create(from, to)
	query.exclude = [player.get_rid()]
	
	# CRITICAL: Allow the raycast to detect Area3D nodes
	query.collide_with_areas = true
	query.collide_with_bodies = true

	var hit: Dictionary = _camera.get_world_3d().direct_space_state.intersect_ray(query)
	if hit.is_empty():
		return {}
	return hit

func _place_placeable(hit: Dictionary) -> void:
	if not hud_manager or not _selected_placeable_scene:
		return
	if _held_use_component != null:
		return

	var instance: Node = _selected_placeable_scene.instantiate()
	var overrides: Dictionary = hud_manager.get_placeable_overrides()
	for key in overrides:
		if key in instance:
			instance.set(key, overrides[key])

	if (
		_placeable_requires_support(instance)
		and not _placeable_has_voxel_support(hit)
	):
		instance.free()
		_play_sfx(_sfx_build_cancel, 1.0, 1.0)
		return

	var scene_offset := _scene_grid_offset(instance)
	get_tree().current_scene.add_child(instance)

	if instance is Node3D:
		instance.global_position = _placeable_grid_position(
			scene_offset,
			hit
		)

	var spin := _manual_rotation * PI * 0.5
	if randomize_foliage_yaw and instance.is_in_group("foliage"):
		if (
			_placeable_ghost_scene == _selected_placeable_scene
			and _placeable_ghost_is_foliage
		):
			spin += _placeable_ghost_yaw
		else:
			spin += randf() * TAU

		# The next preview should show a different random rotation.
		_placeable_ghost_yaw = randf() * TAU
		if _placeable_ghost != null and is_instance_valid(_placeable_ghost):
			var next_spin := _manual_rotation * PI * 0.5 + _placeable_ghost_yaw
			_placeable_ghost.basis = _placeable_basis_for_hit(
				hit,
				next_spin,
				_placeable_ghost_base_basis
			)

	if instance is Node3D:
		var node3d := instance as Node3D
		node3d.global_transform = Transform3D(
			_placeable_basis_for_hit(hit, spin, node3d.basis),
			node3d.global_position
		)

	instance.add_to_group("placeables")

	GlobalData.report_environment_change(
		(instance as Node3D).global_position,
		"placeable_added",
		{
			"scene": String(instance.scene_file_path),
			"name": String(instance.name),
		}
	)

	_play_sfx(_sfx_land, 1.0, 1.2)

	if _hand != null:
		_hand.call("play_impact")


func _placeable_basis_for_hit(
	hit: Dictionary,
	spin: float,
	base_basis: Basis
) -> Basis:
	if not placeable_align_to_normal:
		return Basis(Vector3.UP, spin) * base_basis

	var n: Vector3 = (hit.get("normal", Vector3.UP) as Vector3).normalized()
	var align_basis: Basis
	if n.y > 0.99:
		align_basis = Basis.IDENTITY
	elif n.y < -0.99:
		align_basis = Basis(Vector3.RIGHT, PI)
	else:
		var x_axis := Vector3.UP.cross(n).normalized()
		var z_axis := x_axis.cross(n).normalized()
		align_basis = Basis(x_axis, n, z_axis)
	return align_basis * Basis(Vector3.UP, spin) * base_basis


## Snaps a placeable to the centre of the hit cell's X/Z footprint while
## keeping the surface Y. Wall-mounted placeables are pushed half a cell along
## the wall normal so their base sits on the face instead of inside the block.
## When `placeable_align_to_normal` is enabled, snaps directly to the exact
## center of the aimed block face (floor, wall, or ceiling).
## A scene may export `grid_xz_offset: Vector2` for per-placeable fine-tuning.
func _placeable_grid_position(scene_offset: Vector2, hit: Dictionary) -> Vector3:
	var fallback: Vector3 = hit.get("position", Vector3.ZERO)
	if grid_map == null:
		return fallback

	var normal: Vector3 = hit.get("normal", Vector3.UP)
	var cell: Vector3i = grid_map.get_hit_cell(fallback, normal)
	var center: Vector3 = grid_map.to_global(grid_map.map_to_local(cell))

	if placeable_align_to_normal:
		var n: Vector3 = normal.normalized()
		var half: Vector3 = grid_map.cell_size * 0.5
		var face_center: Vector3 = center + Vector3(n.x * half.x, n.y * half.y, n.z * half.z)
		return face_center + Vector3(
			placeable_xz_offset.x + scene_offset.x,
			0.0,
			placeable_xz_offset.y + scene_offset.y
		)

	var xz := Vector2(center.x, center.z)

	if absf(normal.y) < 0.5:
		var flat := Vector2(normal.x, normal.z)
		if flat.length_squared() > 0.0001:
			xz += flat.normalized() * (grid_map.cell_size.x * 0.5)

	return Vector3(
		xz.x + placeable_xz_offset.x + scene_offset.x,
		fallback.y,
		xz.y + placeable_xz_offset.y + scene_offset.y
	)

## True when the scene's instance has a component that requires voxel support.
## Used once at the start of a placeable area stroke.
func _placeable_scene_requires_support(scene: PackedScene) -> bool:
	if scene == null:
		return false
	var temp: Node = scene.instantiate()
	var requires := _placeable_requires_support(temp)
	temp.free()
	return requires


## Removes every placeable whose grid cell is in `cells`, plus wall-mounted
## placeables sitting within three-quarters of a cell of an area centre.
func _remove_placeables_in_cells(cells: Array[Vector3i]) -> int:
	if grid_map == null or cells.is_empty():
		return 0

	var cell_set: Dictionary = {}
	var centers: Array[Vector3] = []
	var first_center: Vector3 = grid_map.to_global(grid_map.map_to_local(cells[0]))
	var b_min: Vector3 = first_center
	var b_max: Vector3 = first_center
	for cell: Vector3i in cells:
		cell_set[cell] = true
		var center: Vector3 = grid_map.to_global(grid_map.map_to_local(cell))
		centers.append(center)
		b_min.x = minf(b_min.x, center.x)
		b_min.y = minf(b_min.y, center.y)
		b_min.z = minf(b_min.z, center.z)
		b_max.x = maxf(b_max.x, center.x)
		b_max.y = maxf(b_max.y, center.y)
		b_max.z = maxf(b_max.z, center.z)

	var removed := 0
	var radius := maxf(grid_map.cell_size.x, grid_map.cell_size.z) * 0.7
	var radius_sq := radius * radius
	b_min -= Vector3(radius, radius, radius)
	b_max += Vector3(radius, radius, radius)
	for node in get_tree().get_nodes_in_group("placeables"):
		if not is_instance_valid(node) or not node is Node3D:
			continue
		var position := (node as Node3D).global_position
		var node_cell := grid_map.local_to_map(grid_map.to_local(position))
		var remove := cell_set.has(node_cell)
		if (
			not remove
			and position.x >= b_min.x and position.x <= b_max.x
			and position.y >= b_min.y and position.y <= b_max.y
			and position.z >= b_min.z and position.z <= b_max.z
		):
			for center: Vector3 in centers:
				if position.distance_squared_to(center) <= radius_sq:
					remove = true
					break
		if remove:
			var placeable_position := (node as Node3D).global_position
			GlobalData.report_environment_change(
				placeable_position,
				"placeable_removed",
				{
					"scene": String((node as Node).scene_file_path),
					"name": String((node as Node).name),
				}
			)
			node.queue_free()
			removed += 1
	return removed


## Palette stroke: one random palette entry per affected cell. Tool, Placement
## and Pattern use the same path as brushes.
func _finish_palette_area(
	palette_id: String,
	cells: Array[Vector3i],
	anchor_hit: Dictionary
) -> bool:
	return _place_palette_cells(
		palette_id,
		cells,
		_area_target_cell,
		_area_face,
		_area_target_item,
		build_tool,
		anchor_hit
	)


## Places one copy of `scene` per selected cell. The whole area shares the
## anchor hit's surface height and normal, so a stretched placeable row stays
## flat on the clicked surface.
func _spawn_placeables_in_cells(
	scene: PackedScene,
	cells: Array[Vector3i],
	area_hit: Dictionary
) -> void:
	if scene == null or grid_map == null or cells.is_empty():
		return

	var normal: Vector3 = area_hit.get("normal", Vector3.UP)
	var hit_position: Vector3 = area_hit.get("position", Vector3.ZERO)
	var surface_y := hit_position.y
	var wall_mounted := absf(normal.y) < 0.5
	var supported := _placeable_has_voxel_support(area_hit)
	var overrides: Dictionary = (
		hud_manager.get_placeable_overrides()
		if hud_manager != null
		else {}
	)

	for cell: Vector3i in cells:
		var instance: Node = scene.instantiate()
		for key in overrides:
			if key in instance:
				instance.set(key, overrides[key])

		if _placeable_requires_support(instance) and not supported:
			instance.free()
			continue

		var scene_offset := _scene_grid_offset(instance)
		get_tree().current_scene.add_child(instance)

		if instance is Node3D:
			instance.global_position = _placeable_cell_position(
				scene_offset,
				cell,
				normal,
				surface_y,
				wall_mounted
			)

		var spin := _manual_rotation * PI * 0.5
		if randomize_foliage_yaw and instance.is_in_group("foliage"):
			spin += randf() * TAU
		if instance is Node3D:
			var node3d := instance as Node3D
			node3d.global_transform = Transform3D(
				_placeable_basis_for_hit(area_hit, spin, node3d.basis),
				node3d.global_position
			)

		instance.add_to_group("placeables")

		GlobalData.report_environment_change(
			(instance as Node3D).global_position,
			"placeable_added",
			{
				"scene": String(instance.scene_file_path),
				"name": String(instance.name),
			}
		)


## Cell-based twin of _placeable_grid_position used by area placement.
func _placeable_cell_position(
	scene_offset: Vector2,
	cell: Vector3i,
	normal: Vector3,
	surface_y: float,
	wall_mounted: bool = false
) -> Vector3:
	if grid_map == null:
		return Vector3.ZERO

	var center: Vector3 = grid_map.to_global(grid_map.map_to_local(cell))
	if placeable_align_to_normal:
		var n: Vector3 = normal.normalized()
		var half: Vector3 = grid_map.cell_size * 0.5
		var face_center: Vector3 = center - Vector3(n.x * half.x, n.y * half.y, n.z * half.z)
		return face_center + Vector3(
			placeable_xz_offset.x + scene_offset.x,
			0.0,
			placeable_xz_offset.y + scene_offset.y
		)

	var xz := Vector2(center.x, center.z)
	if wall_mounted:
		var flat := Vector2(normal.x, normal.z)
		if flat.length_squared() > 0.0001:
			xz += flat.normalized() * (grid_map.cell_size.x * 0.5)

	return Vector3(
		xz.x + placeable_xz_offset.x + scene_offset.x,
		center.y if wall_mounted else surface_y,
		xz.y + placeable_xz_offset.y + scene_offset.y
	)

func _play_sfx(
	stream_node: AudioStreamPlayer3D,
	pitch_min: float = 0.85,
	pitch_max: float = 1.15
) -> void:
	if stream_node:
		stream_node.pitch_scale = randf_range(pitch_min, pitch_max)
		stream_node.play()


## Looks up one of the player's build-sound nodes, creating it if the scene
## does not have one (so existing saved scenes keep working).
func _find_build_sfx(
	node_names: Array[String],
	fallback_path: String,
	fallback_volume_db: float
) -> AudioStreamPlayer3D:
	# Match case/underscore-insensitively and by stream path, so a node the
	# designer renamed (or placed in an older scene) is still reused instead of
	# being duplicated at runtime.
	for child: Node in player.get_children():
		var candidate := child as AudioStreamPlayer3D
		if candidate == null:
			continue

		var candidate_key := String(candidate.name).to_lower().replace(
			"_",
			""
		)
		for node_name: String in node_names:
			if candidate_key == String(node_name).to_lower().replace("_", ""):
				if candidate.stream == null:
					candidate.stream = load(fallback_path)
				return candidate

		if (
			candidate.stream != null
			and candidate.stream.resource_path == fallback_path
		):
			return candidate

	var created := AudioStreamPlayer3D.new()
	created.name = node_names[0]
	created.stream = load(fallback_path)
	created.volume_db = fallback_volume_db
	player.add_child(created)
	return created


func _start_build_loop() -> void:
	if _sfx_build_loop == null:
		return

	if _build_loop_tween != null and _build_loop_tween.is_valid():
		_build_loop_tween.kill()

	_build_loop_stopping = false

	if not _sfx_build_loop.playing:
		_sfx_build_loop.volume_db = BUILD_LOOP_SILENT_DB
		_sfx_build_loop.play()

	_build_loop_tween = create_tween()
	_build_loop_tween.tween_property(
		_sfx_build_loop,
		"volume_db",
		_build_loop_base_volume_db,
		BUILD_LOOP_FADE_IN
	).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)


func _stop_build_loop() -> void:
	if _sfx_build_loop == null or not _sfx_build_loop.playing:
		return
	if _build_loop_stopping:
		return

	_build_loop_stopping = true

	if _build_loop_tween != null and _build_loop_tween.is_valid():
		_build_loop_tween.kill()

	_build_loop_tween = create_tween()
	_build_loop_tween.tween_property(
		_sfx_build_loop,
		"volume_db",
		BUILD_LOOP_SILENT_DB,
		BUILD_LOOP_FADE_OUT
	).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_IN)
	_build_loop_tween.tween_callback(_finish_build_loop_stop)


func _finish_build_loop_stop() -> void:
	_build_loop_stopping = false
	if _sfx_build_loop != null:
		_sfx_build_loop.stop()


## Four increment voices so rapid ghost-size changes do not restart (and cut
## off) the previous cue before it finishes.
func _setup_build_increment_voices() -> void:
	_sfx_build_increment_voices.clear()
	_increment_voice_busy_until.clear()
	if _sfx_build_increment == null:
		return

	_sfx_build_increment_voices.append(_sfx_build_increment)
	_increment_voice_busy_until.append(0)

	for index in range(3):
		_add_build_increment_voice(index + 2)


func _add_build_increment_voice(index: int) -> AudioStreamPlayer3D:
	if _sfx_build_increment == null:
		return null

	var voice := _sfx_build_increment.duplicate() as AudioStreamPlayer3D
	if voice == null:
		return null

	voice.name = "build_hold_increment_%d" % index
	player.add_child(voice)
	if not voice.is_inside_tree():
		voice.free()
		return null

	_sfx_build_increment_voices.append(voice)
	_increment_voice_busy_until.append(0)
	return voice


func _play_build_increment(pitch_min: float, pitch_max: float) -> void:
	if _sfx_build_increment_voices.is_empty():
		return

	var now: int = Time.get_ticks_msec()
	var voice_index: int = -1
	var oldest_index: int = 0
	var oldest_busy: int = 0x7FFFFFFF

	for index in _sfx_build_increment_voices.size():
		if not _sfx_build_increment_voices[index].is_inside_tree():
			continue
		if _increment_voice_busy_until[index] <= now:
			voice_index = index
			break
		if _increment_voice_busy_until[index] < oldest_busy:
			oldest_busy = _increment_voice_busy_until[index]
			oldest_index = index

	if voice_index == -1 and _sfx_build_increment_voices.size() < BUILD_INCREMENT_MAX_VOICES:
		if _add_build_increment_voice(_sfx_build_increment_voices.size() + 1) != null:
			voice_index = _sfx_build_increment_voices.size() - 1

	if voice_index == -1:
		# All voices are still busy; reuse the oldest rather than skipping the
		# cue entirely.
		if _sfx_build_increment_voices[oldest_index].is_inside_tree():
			voice_index = oldest_index
		else:
			return

	var voice: AudioStreamPlayer3D = _sfx_build_increment_voices[voice_index]
	var length_ms: int = 250
	if voice.stream != null:
		length_ms = maxi(50, int(ceilf(voice.stream.get_length() * 1000.0)))

	voice.pitch_scale = randf_range(pitch_min, pitch_max)
	# Lower pitches play the clip for longer, so keep the voice reserved for the
	# actual (pitch-adjusted) duration.
	_increment_voice_busy_until[voice_index] = now + int(
		ceilf(float(length_ms) / maxf(voice.pitch_scale, 0.1))
	)
	voice.play()

func _cell_overlaps_player(cell: Vector3i) -> bool:
	if grid_map == null:
		return false
	return _host_cell_overlaps_player(
		VOXEL_CELL_HOST.new(grid_map),
		cell
	)


func _host_cell_overlaps_player(
	host,
	cell: Vector3i
) -> bool:
	if (
		player == null
		or not is_instance_valid(player)
		or _collision_shape == null
		or host == null
		or not bool(host.call("is_valid"))
	):
		return false

	var cell_box: AABB = host.call("cell_aabb", cell)
	var r: float = _collision_shape.shape.radius
	var h: float = _collision_shape.shape.height
	var player_box := AABB(
		_collision_shape.global_position - Vector3(r, h * 0.5, r),
		Vector3(r * 2.0, h, r * 2.0)
	).grow(0.05)

	return cell_box.intersects(player_box)
