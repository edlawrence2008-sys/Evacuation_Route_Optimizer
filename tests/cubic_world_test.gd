extends SceneTree

## Unit tests for Cubic Worlds (`cubic_v1`):
## - WorldGeneratorRegistry registration & params round-trip
## - 6-face crust generation (+Y, -Y, +X, -X, +Z, -Z), hollow interior, central core
## - Edge rounding, determinism, and spawn `sample_column(0, 0)`
## - CubeGravity 6-face normals, smooth edge arc, space zero-G falloff, basis alignment

const RegistryScript = preload("res://scripts/world/WorldGeneratorRegistry.gd")
const CubicGenScript = preload("res://addons/cubic_worlds/CubicPlanetGenerator.gd")
const CubeGravityScript = preload("res://addons/cubic_worlds/CubeGravity.gd")
const WrapGenScript = preload("res://addons/cubic_worlds/WrapWorldGenerator.gd")
const UprightCubeGenScript = preload("res://addons/cubic_worlds/UprightCubeGenerator.gd")
const WrapControllerScript = preload("res://addons/cubic_worlds/WorldWrapController.gd")
const VoxelStoreScript = preload("res://scripts/world/VoxelSectionStore.gd")

var _checks: int = 0
var _failures: int = 0


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	_test_registry_and_params()
	_test_six_faces_hollow_and_core()
	_test_edge_rounding_and_determinism()
	_test_cube_gravity_field()
	_test_wrap_world()
	_test_upright_cube_world()

	print("checks=%d failures=%d" % [_checks, _failures])
	if _failures == 0:
		print("=== PASS ===")
	quit(1 if _failures > 0 else 0)


func _expect(label: String, condition: bool, detail: String = "") -> void:
	_checks += 1
	if condition:
		return
	_failures += 1
	if detail.is_empty():
		print("FAIL: %s" % label)
	else:
		print("FAIL: %s (%s)" % [label, detail])


func _test_registry_and_params() -> void:
	var meta: Dictionary = RegistryScript.find("cubic_v1")
	_expect("registry: cubic_v1 registered", not meta.is_empty())
	_expect("registry: wrap_world_v1 registered", not RegistryScript.find("wrap_world_v1").is_empty())
	_expect("registry: upright_cube_v1 registered", not RegistryScript.find("upright_cube_v1").is_empty())
	var gen = RegistryScript.create("cubic_v1")
	_expect("registry: creates CubicPlanetGenerator", gen != null and gen.get_id() == "cubic_v1")
	_expect("cubic default: cube_gravity_enabled is false", gen.cube_gravity_enabled == false)
	_expect("cubic default: gravity config disabled", bool(gen.get_cube_gravity_config().get("enabled", true)) == false)

	gen.apply_params({
		"noise_seed": 999,
		"diameter": 64,
		"edge_rounding": 4,
		"crust_thickness": 6,
		"core_enabled": true,
		"core_radius": 5,
		"amplitude": 4.0,
		"scale": 32.0,
		"cube_gravity_enabled": true,
		"space_altitude": 60.0,
		"gravity_scale": 1.25,
		"edge_camera_tilt": false,
	})
	var p: Dictionary = gen.get_params()
	var gen2 = CubicGenScript.new()
	gen2.apply_params(p)
	_expect("params: diameter round-trip", gen2.diameter == 64, str(gen2.diameter))
	_expect("params: edge_rounding round-trip", gen2.edge_rounding == 4, str(gen2.edge_rounding))
	_expect("params: crust_thickness round-trip", gen2.crust_thickness == 6, str(gen2.crust_thickness))
	_expect("params: core_radius round-trip", gen2.core_radius == 5, str(gen2.core_radius))
	_expect("params: cube_gravity_enabled round-trip", gen2.cube_gravity_enabled == true)
	_expect("params: space_altitude round-trip", is_equal_approx(gen2.space_altitude, 60.0))
	_expect("params: gravity_scale round-trip", is_equal_approx(gen2.gravity_scale, 1.25))
	_expect("params: edge_camera_tilt round-trip", gen2.edge_camera_tilt == false)

	var gcfg: Dictionary = gen2.get_cube_gravity_config()
	_expect("gravity config: enabled when toggled on", bool(gcfg.get("enabled", false)))
	_expect("gravity config: half_size == 32", is_equal_approx(float(gcfg.get("half_size", 0.0)), 32.0))


func _test_six_faces_hollow_and_core() -> void:
	var gen = CubicGenScript.new()
	gen.noise_seed = 42
	gen.diameter = 48 # half_size = 24
	gen.amplitude = 0.0 # flat cube for exact face coordinate checks
	gen.edge_rounding = 0
	gen.crust_thickness = 4
	gen.core_enabled = true
	gen.core_radius = 4
	gen.surface_item = 44
	gen.surface_block = ""
	gen.subsurface_item = 44
	gen.subsurface_block = ""
	gen.elevation_materials = false
	gen.bedrock_item = 1
	gen.bedrock_block = ""
	gen.prepare_for_threads()

	var store = VoxelStoreScript.new()
	var rect: Rect2i = gen.get_footprint_chunk_rect()
	_expect("footprint: chunk rect non-empty", rect.size.x > 0 and rect.size.y > 0, str(rect))
	for cx in range(rect.position.x, rect.position.x + rect.size.x):
		for cz in range(rect.position.y, rect.position.y + rect.size.y):
			gen.generate_into_store(Vector2i(cx, cz), store, {"chunk_size": 16, "min_y": -256, "max_y": 255})

	# All 6 faces at radial distance 24 should be solid surface (item 44)
	_expect("face +Y solid at (0, 24, 0)", store.get_cell_item(Vector3i(0, 24, 0)) == 44)
	_expect("face -Y solid at (0, -24, 0)", store.get_cell_item(Vector3i(0, -24, 0)) == 44)
	_expect("face +X solid at (24, 0, 0)", store.get_cell_item(Vector3i(24, 0, 0)) == 44)
	_expect("face -X solid at (-24, 0, 0)", store.get_cell_item(Vector3i(-24, 0, 0)) == 44)
	_expect("face +Z solid at (0, 0, 24)", store.get_cell_item(Vector3i(0, 0, 24)) == 44)
	_expect("face -Z solid at (0, 0, -24)", store.get_cell_item(Vector3i(0, 0, -24)) == 44)

	# Air just outside surface
	_expect("outside +Y is air at (0, 25, 0)", store.get_cell_item(Vector3i(0, 25, 0)) == -1)
	_expect("outside +X is air at (25, 0, 0)", store.get_cell_item(Vector3i(25, 0, 0)) == -1)

	# Hollow interior between crust (20..24) and core (-4..4)
	_expect("hollow interior air at (0, 12, 0)", store.get_cell_item(Vector3i(0, 12, 0)) == -1)
	_expect("hollow interior air at (12, 0, 0)", store.get_cell_item(Vector3i(12, 0, 0)) == -1)

	# Central bedrock core at (0, 0, 0)
	_expect("central core solid bedrock at (0, 0, 0)", store.get_cell_item(Vector3i(0, 0, 0)) == 1)
	_expect("central core boundary solid at (4, 4, 4)", store.get_cell_item(Vector3i(4, 4, 4)) == 1)
	_expect("outside central core air at (5, 0, 0)", store.get_cell_item(Vector3i(5, 0, 0)) == -1)

	# Spawn height on +Y face
	var spawn_col: Dictionary = gen.sample_column(0, 0)
	_expect("sample_column(0,0) returns +Y top (24)", int(spawn_col.get("height", -999)) == 24, str(spawn_col))


func _test_edge_rounding_and_determinism() -> void:
	var gen_sharp = CubicGenScript.new()
	gen_sharp.diameter = 48
	gen_sharp.amplitude = 0.0
	gen_sharp.edge_rounding = 0
	gen_sharp.surface_block = ""
	gen_sharp.subsurface_block = ""
	gen_sharp.elevation_materials = false
	gen_sharp.prepare_for_threads()

	var gen_round = CubicGenScript.new()
	gen_round.diameter = 48
	gen_round.amplitude = 0.0
	gen_round.edge_rounding = 6
	gen_round.surface_block = ""
	gen_round.subsurface_block = ""
	gen_round.elevation_materials = false
	gen_round.prepare_for_threads()

	var s_sharp = VoxelStoreScript.new()
	var s_round = VoxelStoreScript.new()
	gen_sharp.generate_into_store(Vector2i(1, 1), s_sharp)
	gen_round.generate_into_store(Vector2i(1, 1), s_round)
	# Sharp corner (24, 24, 24) is solid; rounded corner is beveled to air
	_expect("edge_rounding=0 corner (24,24,24) solid", s_sharp.get_cell_item(Vector3i(24, 24, 24)) >= 0)
	_expect("edge_rounding=6 corner (24,24,24) beveled to air", s_round.get_cell_item(Vector3i(24, 24, 24)) == -1)

	# Determinism with 3D noise
	var g1 = CubicGenScript.new()
	g1.noise_seed = 777
	g1.diameter = 64
	g1.amplitude = 6.0
	g1.prepare_for_threads()
	var st1 = VoxelStoreScript.new()
	var st2 = VoxelStoreScript.new()
	g1.generate_into_store(Vector2i(0, 0), st1)
	g1.generate_into_store(Vector2i(0, 0), st2)
	_expect("determinism: identical compressed blobs", st1.serialize_column_compressed(Vector2i.ZERO) == st2.serialize_column_compressed(Vector2i.ZERO))


func _test_cube_gravity_field() -> void:
	var cfg := {
		"enabled": true,
		"center": Vector3.ZERO,
		"half_size": 48.0,
		"edge_rounding": 2.0,
		"space_altitude": 48.0,
		"gravity_scale": 1.0,
		"edge_camera_tilt": true,
	}
	# Cardinal face interiors
	var top := CubeGravityScript.sample(Vector3(0, 50, 0), cfg)
	_expect("gravity +Y face up == (0,1,0)", (top["up"] as Vector3).is_equal_approx(Vector3.UP), str(top["up"]))
	_expect("gravity +Y surface full strength", is_equal_approx(float(top["strength"]), 1.0))
	_expect("gravity +Y surface not in space", not bool(top["in_space"]))

	var bot := CubeGravityScript.sample(Vector3(0, -50, 0), cfg)
	_expect("gravity -Y face up == (0,-1,0)", (bot["up"] as Vector3).is_equal_approx(Vector3.DOWN), str(bot["up"]))

	var east := CubeGravityScript.sample(Vector3(50, 0, 0), cfg)
	_expect("gravity +X face up == (1,0,0)", (east["up"] as Vector3).is_equal_approx(Vector3.RIGHT), str(east["up"]))

	var west := CubeGravityScript.sample(Vector3(-50, 0, 0), cfg)
	_expect("gravity -X face up == (-1,0,0)", (west["up"] as Vector3).is_equal_approx(Vector3.LEFT), str(west["up"]))

	var south := CubeGravityScript.sample(Vector3(0, 0, 50), cfg)
	_expect("gravity +Z face up == (0,0,1)", (south["up"] as Vector3).is_equal_approx(Vector3.BACK), str(south["up"]))

	var north := CubeGravityScript.sample(Vector3(0, 0, -50), cfg)
	_expect("gravity -Z face up == (0,0,-1)", (north["up"] as Vector3).is_equal_approx(Vector3.FORWARD), str(north["up"]))

	# Edge midpoint smoothly tilts 45 degrees between +X and +Y
	var edge := CubeGravityScript.sample(Vector3(50, 50, 0), cfg)
	var expected_edge := Vector3(1, 1, 0).normalized()
	_expect("gravity +X/+Y edge smoothly arcs 45 deg", (edge["up"] as Vector3).is_equal_approx(expected_edge), str(edge["up"]))

	# Zero-G space above space_altitude (48 + 48 = 96)
	var space := CubeGravityScript.sample(Vector3(0, 100, 0), cfg)
	_expect("gravity space zero-G", is_equal_approx(float(space["strength"]), 0.0) and bool(space["in_space"]), str(space))

	# Basis alignment rotates +Y to +X while staying orthonormal
	var aligned: Basis = CubeGravityScript.align_basis_up(Basis.IDENTITY, Vector3.RIGHT, 1.0)
	_expect("align_basis_up: y aligns to +X", aligned.y.is_equal_approx(Vector3.RIGHT), str(aligned.y))
	_expect("align_basis_up: remains orthonormal", is_equal_approx(aligned.determinant(), 1.0), str(aligned.determinant()))

	# Local yaw rotation works consistently on all 6 faces (looking right moves -basis.z toward +basis.x)
	var dummy := Node3D.new()
	for face_up: Vector3 in [Vector3.UP, Vector3.DOWN, Vector3.RIGHT, Vector3.LEFT, Vector3.BACK, Vector3.FORWARD]:
		dummy.basis = CubeGravityScript.align_basis_up(Basis.IDENTITY, face_up, 1.0)
		var right_before: Vector3 = dummy.basis.x
		dummy.rotate_object_local(Vector3.UP, -0.5)
		var forward_after: Vector3 = -dummy.basis.z
		_expect("local yaw preserves up on %s" % [face_up], dummy.basis.y.is_equal_approx(face_up), str(dummy.basis.y))
		_expect("local yaw right turns toward local +X on %s" % [face_up], forward_after.dot(right_before) > 0.4, str(forward_after.dot(right_before)))
	dummy.free()


func _test_wrap_world() -> void:
	var gen = RegistryScript.create("wrap_world_v1")
	_expect("wrap: created via registry", gen != null and gen.get_id() == "wrap_world_v1")
	gen.apply_params({
		"noise_seed": 31415,
		"width_blocks": 128,
		"depth_blocks": 128,
		"amplitude": 14.0,
		"scale": 48.0,
		"wrap_x": true,
		"wrap_z": true,
	})
	gen.prepare_for_threads()

	# Exact periodicity across East-West and North-South boundaries
	var h0: int = int(gen.sample_column(17, -23).get("height", -999))
	var hx: int = int(gen.sample_column(17 + 128, -23).get("height", -999))
	var hz: int = int(gen.sample_column(17, -23 + 128).get("height", -999))
	var hxz: int = int(gen.sample_column(17 - 128, -23 - 128).get("height", -999))
	_expect("wrap: periodic in +X", h0 == hx, "%d vs %d" % [h0, hx])
	_expect("wrap: periodic in +Z", h0 == hz, "%d vs %d" % [h0, hz])
	_expect("wrap: periodic in -X,-Z", h0 == hxz, "%d vs %d" % [h0, hxz])

	var store = VoxelStoreScript.new()
	gen.generate_into_store(Vector2i.ZERO, store)
	_expect("wrap: generates blocks in chunk (0,0)", store.get_column_cell_count(Vector2i.ZERO) > 0)

	# WorldWrapController wraps an entity past +max_x back to -min_x
	var ctrl = WrapControllerScript.new()
	ctrl.configure(gen.get_wrap_config())
	var center_anchors: Array[Vector2i] = ctrl.compute_preload_anchors(Vector3(0.0, 10.0, 0.0))
	_expect("wrap preload: approaching edge produces destination anchors", not ctrl.compute_preload_anchors(Vector3(50.0, 10.0, 0.0)).is_empty())
	var edge_anchors: Array[Vector2i] = ctrl.compute_preload_anchors(Vector3(50.0, 10.0, 0.0))
	_expect("wrap preload: +X edge preloads -X destination chunk", edge_anchors.size() >= 1 and edge_anchors[0].x < 0, str(edge_anchors))
	var entity := Node3D.new()
	root.add_child(entity)
	entity.global_position = Vector3(65.0, 10.0, -65.0)
	var wrapped: bool = ctrl._wrap_entity(entity)
	_expect("wrap ctrl: wraps past X/Z seam", wrapped)
	_expect("wrap ctrl: X wrapped by -128", is_equal_approx(entity.global_position.x, -63.0), str(entity.global_position.x))
	_expect("wrap ctrl: Z wrapped by +128", is_equal_approx(entity.global_position.z, 63.0), str(entity.global_position.z))
	entity.free()
	ctrl.free()


func _test_upright_cube_world() -> void:
	var gen = RegistryScript.create("upright_cube_v1")
	_expect("upright cube: created via registry", gen != null and gen.get_id() == "upright_cube_v1")
	gen.apply_params({
		"noise_seed": 2718,
		"face_size": 64,
		"seam_padding": 16,
		"amplitude": 10.0,
		"scale": 32.0,
	})
	gen.prepare_for_threads()

	# All 6 face centers produce upright terrain
	for f in UprightCubeGenScript.FACE_COUNT:
		var cx: int = gen.face_center_x(f)
		var col: Dictionary = gen.sample_column(cx, 0)
		_expect("upright cube: face %d center has surface" % f, not col.is_empty(), str(col))

	# Shared edge continuity: Face 0 (+Y) right edge (u=+32, v=0) == Face 2 (+X) top edge (u=0, v=-32)
	var h_f0_edge: int = gen._height_on_face(0, 32.0, 0.0)
	var h_f2_edge: int = gen._height_on_face(2, 0.0, -32.0)
	_expect("upright cube: shared edge height matches between Face 0 and Face 2", h_f0_edge == h_f2_edge, "%d vs %d" % [h_f0_edge, h_f2_edge])

	# Crossing Face 0 +X edge lands on Face 2 with rotated velocity
	var stride: float = float(gen.get_face_stride())
	var crossed: Dictionary = UprightCubeGenScript.cross_face_edge(
		0, 33.0, 0.0, 32.0, stride, Vector3(5.0, 0.0, 0.0)
	)
	_expect("upright cube: crossing Face 0 +u enters Face 2 (+X)", int(crossed.get("face", -1)) == 2, str(crossed))
	_expect("upright cube: rotated velocity moves inward along +v on Face 2", (crossed["velocity"] as Vector3).z > 4.0, str(crossed["velocity"]))

	# WorldWrapController preloads Face 2 chunk when approaching Face 0 +X edge, then teleports cleanly
	var ctrl = WrapControllerScript.new()
	ctrl.configure(gen.get_wrap_config())
	var u_anchors: Array[Vector2i] = ctrl.compute_preload_anchors(Vector3(24.0, 5.0, 0.0))
	_expect("upright cube preload: approaching Face 0 +X edge preloads Face 2 chunk", not u_anchors.is_empty() and u_anchors[0].x > 0, str(u_anchors))
	var ent := CharacterBody3D.new()
	root.add_child(ent)
	ent.global_position = Vector3(33.0, 5.0, 0.0)
	ent.velocity = Vector3(5.0, 0.0, 0.0)
	var moved: bool = ctrl._wrap_entity(ent)
	_expect("upright cube ctrl: teleports entity across seam", moved)
	_expect("upright cube ctrl: entity now on Face 2 X region", absf(ent.global_position.x - 2.0 * stride) < 32.0, str(ent.global_position))
	ent.free()
	ctrl.free()
