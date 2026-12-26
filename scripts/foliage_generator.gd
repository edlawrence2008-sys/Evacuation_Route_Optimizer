@tool
class_name FoliageSceneGenerator
extends EditorScript

## Scans the foliage textures and generates one placeable scene per texture.
## Run it from the editor (Script > Run) or call generate_all() from a tool script.
## Textures ending with "_billboard" use one fixed-Y Sprite3D; every other
## texture uses two crossed Sprite3D quads (Minecraft-style grass/plant cross).
## One texture pixel equals one block-texture pixel.
##
## After generating scenes, run scripts/voxel_item_generator_editor.gd to
## refresh the placeable item icons and foliage hand item.

const TEXTURES_FOLDER := "res://textures/placeables/foilage/"
const OUTPUT_FOLDER := "res://scenes/placeables/foilage/"
const SCENE_PREFIX := "foliage_"
const SWAY_SCRIPT: Script = preload("res://scripts/foliage_sway.gd")
const LEAF_TEXTURE_PATH := "res://textures/particles/leaf.png"
const TREE_MIN_HEIGHT := 2.2

const UPDATE_EXISTING := true

const VOXEL_SIZE := 1.0
const VOXEL_TEXTURE_SIZE := 16
const PIXEL_SIZE := VOXEL_SIZE / float(VOXEL_TEXTURE_SIZE)

const SHADED := true


func _run() -> void:
	generate_all()


static func generate_all() -> void:
	if not DirAccess.dir_exists_absolute(TEXTURES_FOLDER):
		push_error("Foliage texture folder not found: " + TEXTURES_FOLDER)
		return

	if not DirAccess.dir_exists_absolute(OUTPUT_FOLDER):
		var make_error := DirAccess.make_dir_recursive_absolute(
			OUTPUT_FOLDER
		)
		if make_error != OK:
			push_error(
				"Could not create foliage output folder: " + OUTPUT_FOLDER
			)
			return

	var files := DirAccess.get_files_at(TEXTURES_FOLDER)
	files.sort()

	var created := 0
	var updated := 0
	var expected_scenes: Dictionary = {}

	for file_name: String in files:
		if not file_name.ends_with(".png"):
			continue

		var texture_path := TEXTURES_FOLDER.path_join(file_name)
		var texture := load(texture_path) as Texture2D

		if texture == null:
			push_warning("Could not load foliage texture: " + texture_path)
			continue

		var clean_name := file_name.get_basename().trim_prefix("foilage_")
		var scene_stem := SCENE_PREFIX + clean_name
		var output_path := OUTPUT_FOLDER.path_join(scene_stem + ".tscn")
		var exists := FileAccess.file_exists(output_path)
		expected_scenes[output_path] = true

		if exists and not UPDATE_EXISTING:
			continue

		if _build_scene(texture, scene_stem, output_path):
			if exists:
				updated += 1
			else:
				created += 1

	_remove_stale_scenes(expected_scenes)
	print("Foliage scenes: created %d, updated %d." % [created, updated])


static func _build_scene(
	texture: Texture2D,
	scene_stem: String,
	output_path: String
) -> bool:
	var root: Node3D = null

	if FileAccess.file_exists(output_path):
		var existing := load(output_path) as PackedScene
		if existing != null:
			root = existing.instantiate() as Node3D

	if root == null:
		root = Node3D.new()

	root.name = scene_stem
	root.set_script(SWAY_SCRIPT)
	root.add_to_group("placeables")
	root.add_to_group("foliage")

	var is_billboard := scene_stem.to_lower().ends_with("_billboard")
	var is_grass := scene_stem.to_lower().contains("grass")
	_ensure_sprites(root, texture, is_billboard, is_grass)
	_ensure_selection_area(root, texture)
	_ensure_leaf_emitter(root, texture, scene_stem)
	_set_scene_owner(root, root)

	var packed := PackedScene.new()
	var pack_error := packed.pack(root)

	if pack_error != OK:
		push_error(
            "Could not pack foliage scene %s: %d"
			% [scene_stem, pack_error]
		)
		root.free()
		return false

	var save_error := ResourceSaver.save(packed, output_path)
	root.free()

	if save_error != OK:
		push_error(
            "Could not save foliage scene %s: %d"
			% [output_path, save_error]
		)
		return false

	_write_root_groups(output_path, scene_stem)
	return true


## PackedScene.pack() does not persist root group membership in this Godot
## build, so add the two groups directly to the saved root node header.
static func _remove_stale_scenes(expected_scenes: Dictionary) -> void:
	if expected_scenes.is_empty():
		return

	if not DirAccess.dir_exists_absolute(OUTPUT_FOLDER):
		return

	var files := DirAccess.get_files_at(OUTPUT_FOLDER)

	for file_name: String in files:
		if not file_name.ends_with(".tscn"):
			continue

		var path := OUTPUT_FOLDER.path_join(file_name)

		if expected_scenes.has(path):
			continue

		DirAccess.remove_absolute(path)
		print("Removed stale foliage scene: " + file_name)


static func _write_root_groups(output_path: String, scene_stem: String) -> void:
	var file := FileAccess.open(output_path, FileAccess.READ)

	if file == null:
		return

	var lines := file.get_as_text().split("\n")
	file.close()

	var root_prefix := '[node name="%s"' % scene_stem

	for index in lines.size():
		if not lines[index].begins_with(root_prefix):
			continue

		if lines[index].contains("groups="):
			return

		lines[index] = (
			lines[index].substr(0, lines[index].length() - 1)
			+ ' groups=["placeables", "foliage"]'
			+ "]"
		)
		break

	file = FileAccess.open(output_path, FileAccess.WRITE)

	if file == null:
		return

	file.store_string("\n".join(lines))
	file.close()


static func _ensure_sprites(
	root: Node3D,
	texture: Texture2D,
	billboard: bool,
	is_grass: bool = false
) -> void:
	var old_sprites: Array[Node] = []

	for child in root.get_children():
		if child is Sprite3D:
			old_sprites.append(child)

	for sprite in old_sprites:
		root.remove_child(sprite)
		sprite.free()

	if billboard:
		root.add_child(_make_sprite("Sprite3D", texture, 0.0, true))
		return

	var random_yaw := _stable_yaw(String(texture.resource_path))
	if is_grass:
		# Kammerbild-style 3-card clump: 120-degree radial spread, slight XZ
		# offset from center, per-card scale variation, and subtle outward tilt
		# so tufts look full from both low and steep top-down camera angles.
		var card_specs: Array[Dictionary] = [
			{"name": "Sprite3D_A", "yaw": 0.0, "offset": 0.09, "scale": Vector3(1.04, 1.06, 1.0), "tilt_deg": 10.0},
			{"name": "Sprite3D_B", "yaw": TAU / 3.0, "offset": 0.10, "scale": Vector3(0.94, 0.92, 1.0), "tilt_deg": 12.0},
			{"name": "Sprite3D_C", "yaw": 2.0 * TAU / 3.0, "offset": 0.08, "scale": Vector3(1.00, 1.00, 1.0), "tilt_deg": 8.0},
		]
		var base_height: float = maxf(float(texture.get_height()) * PIXEL_SIZE, 0.5)
		# Keep outward splay proportional to 1m grass so tall grass (2.5m+) does
		# not flare out like a wide funnel at the top.
		var tilt_height_scale: float = minf(1.0, 1.0 / base_height)
		for spec in card_specs:
			var yaw: float = random_yaw + float(spec["yaw"])
			var sprite := _make_sprite(String(spec["name"]), texture, yaw, false)
			var card_scale: Vector3 = spec["scale"]
			var tilt_rad: float = deg_to_rad(float(spec["tilt_deg"]) * tilt_height_scale)
			var offset_r: float = float(spec["offset"])
			var world_height: float = base_height * card_scale.y
			sprite.scale = card_scale
			sprite.rotation.x = tilt_rad
			sprite.position = Vector3(
				sin(yaw) * offset_r,
				maxf(world_height * 0.5 * cos(tilt_rad) - 0.01, 0.01),
				cos(yaw) * offset_r
			)
			root.add_child(sprite)
		return

	root.add_child(
		_make_sprite("Sprite3D_A", texture, random_yaw + PI * 0.25, false)
	)
	root.add_child(
		_make_sprite("Sprite3D_B", texture, random_yaw - PI * 0.25, false)
	)


## Deterministic yaw so regenerating foliage does not rotate every card and
## churn the scene files. The texture path is stable for a given asset.
static func _stable_yaw(seed_text: String) -> float:
	var value := float(abs(seed_text.hash()) % 100000)
	return (value / 100000.0) * TAU


static func _make_sprite(
	node_name: String,
	texture: Texture2D,
	yaw: float,
	billboard: bool
) -> Sprite3D:
	var sprite := Sprite3D.new()
	sprite.name = node_name
	sprite.texture = texture
	sprite.pixel_size = PIXEL_SIZE
	sprite.centered = true
	sprite.billboard = (
		BaseMaterial3D.BILLBOARD_FIXED_Y
		if billboard
		else BaseMaterial3D.BILLBOARD_DISABLED
	)
	sprite.alpha_cut = SpriteBase3D.ALPHA_CUT_DISCARD
	sprite.texture_filter = BaseMaterial3D.TEXTURE_FILTER_NEAREST
	sprite.shaded = SHADED
	sprite.double_sided = true
	sprite.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_DOUBLE_SIDED
	sprite.rotation.y = yaw

	var world_height := float(texture.get_height()) * PIXEL_SIZE
	sprite.position = Vector3(0.0, world_height * 0.5, 0.0)

	return sprite


static func _ensure_selection_area(root: Node3D, texture: Texture2D) -> void:
	var area := root.get_node_or_null("SelectionArea") as Area3D

	if area == null:
		area = Area3D.new()
		area.name = "SelectionArea"
		root.add_child(area)

	area.collision_layer = 7
	area.collision_mask = 3
	area.monitoring = false

	var shape_node := area.get_node_or_null(
        "CollisionShape3D"
	) as CollisionShape3D

	if shape_node == null:
		shape_node = CollisionShape3D.new()
		shape_node.name = "CollisionShape3D"
		area.add_child(shape_node)

	# One selection box, scaled to the plant's real height. The footprint is
	# capped at two cells so a 27 m tree does not create a huge invisible
	# blocker; it is an Area3D, so it only participates in build selection/
	# removal rays, not player or NPC movement.
	var width := float(texture.get_width()) * PIXEL_SIZE
	var height := float(texture.get_height()) * PIXEL_SIZE
	var footprint := clampf(width, VOXEL_SIZE * 0.5, VOXEL_SIZE * 2.0)

	var box := BoxShape3D.new()
	box.size = Vector3(footprint, height, footprint)
	shape_node.shape = box
	shape_node.position = Vector3(0.0, height * 0.5, 0.0)


static func _ensure_leaf_emitter(root: Node3D, texture: Texture2D, scene_stem: String) -> void:
	var existing := root.get_node_or_null("TreeLeafEmitter")
	var width := float(texture.get_width()) * PIXEL_SIZE
	var height := float(texture.get_height()) * PIXEL_SIZE

	if not scene_stem.to_lower().contains("tree") or height < TREE_MIN_HEIGHT:
		if existing != null:
			root.remove_child(existing)
			existing.free()
		return

	var canopy := _estimate_green_canopy(texture)
	if not bool(canopy["has_green"]):
		if existing != null:
			root.remove_child(existing)
			existing.free()
		return

	var leaf_tex := ResourceLoader.load(LEAF_TEXTURE_PATH) as Texture2D
	if leaf_tex == null:
		return

	var p := existing as CPUParticles3D
	if p == null:
		if existing != null:
			root.remove_child(existing)
			existing.free()
		p = CPUParticles3D.new()
		p.name = "TreeLeafEmitter"
		root.add_child(p)

	# Sprite is centered at y = height * 0.5, so image row v in [0..1] (top->bottom)
	# maps to world y = (1.0 - v) * height.
	var center_y := (1.0 - float(canopy["center_v"])) * height
	var radius := clampf(float(canopy["radius_u"]) * width, 0.35, 5.0)
	var half_h := clampf(float(canopy["height_v"]) * height * 0.5, 0.25, 4.0)

	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_PER_PIXEL
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR
	mat.alpha_scissor_threshold = 0.5
	mat.texture_filter = BaseMaterial3D.TEXTURE_FILTER_NEAREST
	mat.billboard_mode = BaseMaterial3D.BILLBOARD_PARTICLES
	mat.albedo_texture = leaf_tex

	var quad := QuadMesh.new()
	quad.size = Vector2(leaf_tex.get_size()) * PIXEL_SIZE
	quad.material = mat

	p.position = Vector3(0.0, center_y, 0.0)
	p.local_coords = false
	# Very subtle: 1 leaf per tree (2 only for wide canopies) over a long lifetime
	p.amount = 2 if radius > 2.2 else 1
	p.lifetime = clampf(7.0 + height * 0.35, 7.5, 11.5)
	p.lifetime_randomness = 0.45
	p.preprocess = 2.0
	p.randomness = 0.75
	p.emission_shape = CPUParticles3D.EMISSION_SHAPE_BOX
	p.emission_box_extents = Vector3(radius, half_h, radius)
	# Match foliage_sway.gdshader wind_direction (1.0, 0.35) so leaves sail on the breeze
	var wind_dir := Vector3(1.0, 0.0, 0.35).normalized()
	p.direction = (wind_dir + Vector3(0.0, -0.15, 0.0)).normalized()
	p.spread = 28.0
	p.initial_velocity_min = 1.2
	p.initial_velocity_max = 2.5
	p.gravity = Vector3(wind_dir.x * 1.15, -0.42, wind_dir.z * 1.15)
	p.tangential_accel_min = -0.65
	p.tangential_accel_max = 0.65
	p.damping_min = 0.18
	p.damping_max = 0.38
	p.angular_velocity_min = -110.0
	p.angular_velocity_max = 110.0
	p.mesh = quad


static func _estimate_green_canopy(texture: Texture2D) -> Dictionary:
	var img := texture.get_image()
	if img == null or img.is_empty():
		return {"has_green": false, "center_v": 0.25, "radius_u": 0.35, "height_v": 0.4}
	if img.is_compressed():
		if img.decompress() != OK:
			return {"has_green": false, "center_v": 0.25, "radius_u": 0.35, "height_v": 0.4}

	var w := img.get_width()
	var h := img.get_height()
	var sum_v := 0.0
	var count := 0.0
	var min_u := 1.0
	var max_u := 0.0
	var min_v := 1.0
	var max_v := 0.0
	for y in h:
		for x in w:
			var c := img.get_pixel(x, y)
			if c.a < 0.5:
				continue
			if c.g > maxf(c.r, c.b) + 0.04:
				var u := float(x) / float(maxi(w, 1))
				var v := float(y) / float(maxi(h, 1))
				sum_v += v
				count += 1.0
				min_u = minf(min_u, u)
				max_u = maxf(max_u, u)
				min_v = minf(min_v, v)
				max_v = maxf(max_v, v)

	if count < 4.0:
		return {"has_green": false, "center_v": 0.25, "radius_u": 0.35, "height_v": 0.4}
	return {
		"has_green": true,
		"center_v": sum_v / count,
		"radius_u": maxf((max_u - min_u) * 0.5, 0.2),
		"height_v": maxf(max_v - min_v, 0.25),
	}


static func _set_scene_owner(node: Node, scene_root: Node) -> void:
	if node != scene_root:
		node.owner = scene_root

	for child: Node in node.get_children():
		_set_scene_owner(child, scene_root)
