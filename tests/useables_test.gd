extends SceneTree

## Physics gun appears in the Useables catalog, owns a UseComponent for the
## separate gun hold, and exposes the emitter the beam starts from.
##
##   godot --headless --path . --script res://tests/useables_test.gd

const HUD_SCRIPT = preload("res://scenes/hud.gd")
const VOXEL_ITEMS = preload("res://scripts/voxel_item_generator.gd")

var _checks: int = 0
var _failures: int = 0


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	print("=== useables ===")

	var path := "res://scenes/useables/physics_gun.tscn"
	_expect(
		"catalog lists the physics gun",
		HUD_SCRIPT.USEABLE_SCENE_PATHS.has(path)
	)

	var packed := load(path) as PackedScene
	_expect("physics gun scene loads", packed != null)
	if packed == null:
		_finish()
		return

	var root: Node = packed.instantiate()
	var component: UseComponent = null
	for child in root.get_children():
		if child is UseComponent:
			component = child
			break
	_expect("physics gun owns a UseComponent", component != null)

	if component != null:
		_expect(
			"component script is the physics gun",
			component.get_script().resource_path.ends_with(
				"physics_gun_component.gd"
			)
		)
		_expect(
			"component has a description",
			not String(component.get("description")).is_empty()
		)
		for method in [
			"use", "alt_use", "hold", "release", "rotate_held"
		]:
			_expect("component implements %s" % method, component.has_method(method))
		_expect(
			"component exposes a reach override",
			"reach_override" in component
		)
		_expect(
			"component exposes the held-collision toggle",
			"ignore_collision_while_held" in component
		)

	var meshes := 0
	for child in root.get_children():
		if child is MeshInstance3D:
			meshes += 1
	_expect("physics gun has a model", meshes > 0, str(meshes))

	var emitter := root.get_node_or_null("Emitter") as MeshInstance3D
	_expect("physics gun has an emitter", emitter != null)
	if emitter != null:
		_expect("emitter is tagged as the beam muzzle", emitter.has_meta("muzzle"))

	root.free()

	var fire_path := "res://scenes/useables/fire_tool.tscn"
	_expect(
		"catalog lists the fire tool",
		HUD_SCRIPT.USEABLE_SCENE_PATHS.has(fire_path)
	)
	var fire_packed := load(fire_path) as PackedScene
	_expect("fire tool scene loads", fire_packed != null)
	if fire_packed != null:
		var fire_root: Node = fire_packed.instantiate()
		var fire_component: UseComponent = null
		for child in fire_root.get_children():
			if child is UseComponent:
				fire_component = child
				break
		_expect("fire tool owns a UseComponent", fire_component != null)
		if fire_component != null:
			_expect(
				"component script is the fire tool",
				fire_component.get_script().resource_path.ends_with(
					"fire_tool_component.gd"
				)
			)
			_expect("fire tool has a reach", "reach" in fire_component)
			_expect("fire tool can use", fire_component.has_method("use"))
		fire_root.free()

	var static_path := "res://scenes/useables/static_bodifier.tscn"
	_expect(
		"catalog lists the static bodifier",
		HUD_SCRIPT.USEABLE_SCENE_PATHS.has(static_path)
	)
	var static_packed := load(static_path) as PackedScene
	_expect("static bodifier scene loads", static_packed != null)
	if static_packed != null:
		var static_root: Node = static_packed.instantiate()
		var static_component: UseComponent = null
		for child in static_root.get_children():
			if child is UseComponent:
				static_component = child
				break
		_expect(
			"static bodifier owns a UseComponent",
			static_component != null
		)
		if static_component != null:
			_expect(
				"component script is the static bodifier",
				static_component.get_script().resource_path.ends_with(
					"static_bodifier_component.gd"
				)
			)
			_expect(
				"static bodifier has a reach",
				"reach" in static_component
			)
			_expect(
				"static bodifier has a description",
				not String(static_component.get("description")).is_empty()
			)
		static_root.free()

	for tool_spec in [
		["res://scenes/useables/nav_bodifier.tscn", "nav_bodifier_component.gd"],
		["res://scenes/useables/dupe_gun.tscn", "dupe_gun_component.gd"],
	]:
		var tool_path := String(tool_spec[0])
		var component_script := String(tool_spec[1])
		_expect(
			"catalog lists %s" % tool_path.get_file(),
			HUD_SCRIPT.USEABLE_SCENE_PATHS.has(tool_path)
		)
		var tool_packed := load(tool_path) as PackedScene
		_expect("%s loads" % tool_path.get_file(), tool_packed != null)
		if tool_packed == null:
			continue
		var tool_root: Node = tool_packed.instantiate()
		var tool_component: UseComponent = null
		for child in tool_root.get_children():
			if child is UseComponent:
				tool_component = child
				break
		_expect(
			"%s owns a UseComponent" % tool_path.get_file(),
			tool_component != null
		)
		if tool_component != null:
			_expect(
				"%s has the expected script" % tool_path.get_file(),
				tool_component.get_script().resource_path.ends_with(
					component_script
				)
			)
			_expect(
				"%s has a reach" % tool_path.get_file(),
				"reach" in tool_component
			)
			_expect(
				"%s has a description" % tool_path.get_file(),
				not String(tool_component.get("description")).is_empty()
			)
		tool_root.free()

	for path_value: Variant in HUD_SCRIPT.USEABLE_SCENE_PATHS:
		var scene_path := String(path_value)
		var scene := load(scene_path) as PackedScene
		var icon: Texture2D = VOXEL_ITEMS.icon_for_scene(scene)
		_expect(
			"useable has an icon: %s" % scene_path.get_file(),
			icon != null
		)

	_test_throwable_bomb()
	_test_placeable_tnt()

	_finish()


func _test_throwable_bomb() -> void:
	var bomb_path := "res://scenes/useables/throwable_bomb.tscn"
	_expect(
		"catalog lists the throwable bomb",
		HUD_SCRIPT.USEABLE_SCENE_PATHS.has(bomb_path)
	)
	var bomb_packed := load(bomb_path) as PackedScene
	_expect("throwable bomb scene loads", bomb_packed != null)
	if bomb_packed == null:
		return

	var bomb_root: Node = bomb_packed.instantiate()
	var bomb_comp: UseComponent = null
	for child in bomb_root.get_children():
		if child is UseComponent:
			bomb_comp = child
			break
	_expect("throwable bomb owns a UseComponent", bomb_comp != null)
	if bomb_comp != null:
		_expect(
			"bomb component script is throwable_bomb_component.gd",
			bomb_comp.get_script().resource_path.ends_with(
				"throwable_bomb_component.gd"
			)
		)
		_expect(
			"bomb has a description",
			not String(bomb_comp.get("description")).is_empty()
		)
		for prop_name in [
			"throw_speed", "blast_radius", "terrain_radius",
			"damage", "fuse_time", "detonate_on_impact", "projectile_scene"
		]:
			_expect("bomb exposes %s" % prop_name, prop_name in bomb_comp)

		# Verify throwing spawns a configured projectile in the scene tree.
		var world_root := Node3D.new()
		root.add_child(world_root)
		current_scene = world_root

		var actor := Node3D.new()
		world_root.add_child(actor)
		bomb_comp.get_parent().remove_child(bomb_comp)
		bomb_comp.owner = null
		world_root.add_child(bomb_comp)

		bomb_comp.use(actor, Vector3(0, 2, 0), Vector3.FORWARD)
		var spawned: ProjectileComponent = null
		for child in world_root.get_children():
			if child is ProjectileComponent:
				spawned = child as ProjectileComponent
				break
		_expect("primary use spawns a bomb projectile", spawned != null)
		if spawned != null:
			_expect("primary bomb defaults to impact detonation", spawned.detonate_on_impact)
			var exp_comp := ComponentLookup.find_explosive(spawned)
			_expect("bomb projectile owns an ExplosiveComponent", exp_comp != null)
			spawned.queue_free()

		# Alt use lobs a bouncing fuse bomb.
		bomb_comp.set("_next_use_msec", 0)
		bomb_comp.alt_use(actor, Vector3(0, 2, 0), Vector3.FORWARD)
		var alt_proj: ProjectileComponent = null
		for child in world_root.get_children():
			if child is ProjectileComponent and not child.is_queued_for_deletion():
				alt_proj = child as ProjectileComponent
				break
		_expect("alt use spawns a bouncing fuse bomb", alt_proj != null)
		if alt_proj != null:
			_expect("alt bomb disables impact detonation", not alt_proj.detonate_on_impact)
			var alt_exp := ComponentLookup.find_explosive(alt_proj)
			_expect("alt bomb arms its fuse on ready", alt_exp != null and alt_exp.is_armed())
			alt_proj.queue_free()

		current_scene = null
		world_root.free()
	bomb_root.free()


func _test_placeable_tnt() -> void:
	var tnt_path := "res://scenes/placeables/device/device_tnt.tscn"
	var tnt_packed := load(tnt_path) as PackedScene
	_expect("TNT placeable scene loads", tnt_packed != null)
	if tnt_packed == null:
		return

	var icon: Texture2D = VOXEL_ITEMS.icon_for_scene(tnt_packed)
	_expect("TNT placeable has an icon", icon != null)

	var world_root := Node3D.new()
	root.add_child(world_root)
	current_scene = world_root

	var tnt_a := tnt_packed.instantiate() as Node3D
	world_root.add_child(tnt_a)
	_expect("TNT is in placeables group", tnt_a.is_in_group("placeables"))
	_expect("TNT is in device group", tnt_a.is_in_group("device"))
	_expect(
		"TNT has a description",
		not String(tnt_a.get("description")).is_empty()
	)

	var exp_a := ComponentLookup.find_explosive(tnt_a)
	var inter_a := ComponentLookup.find_interactable(tnt_a)
	_expect("TNT owns ExplosiveComponent", exp_a != null)
	_expect("TNT owns InteractableComponent", inter_a != null)
	_expect("TNT has logic PortIn", tnt_a.get_node_or_null("PortIn") != null)

	# Save/restore round-trip.
	tnt_a.set("fuse_time", 4.0)
	tnt_a.set("blast_radius", 7.5)
	var saved: Dictionary = tnt_a.call("collect_save_state")
	_expect("TNT save state stores blast_radius", is_equal_approx(float(saved.get("blast_radius", 0.0)), 7.5))

	# Interact arms TNT.
	if inter_a != null and exp_a != null:
		inter_a.interact(world_root)
		_expect("interacting with TNT arms its fuse", exp_a.is_armed())

	# Second TNT nearby should be armed by chain reaction when first detonates.
	var tnt_b := tnt_packed.instantiate() as Node3D
	world_root.add_child(tnt_b)
	tnt_b.global_position = Vector3(2.0, 0.0, 0.0)
	var exp_b := ComponentLookup.find_explosive(tnt_b)
	_expect("second TNT starts unarmed", exp_b != null and not exp_b.is_armed())

	if exp_a != null:
		exp_a.terrain_radius = 0.0
		exp_a.detonate()
		_expect("chain reaction arms nearby TNT", exp_b != null and exp_b.is_armed())

	# Third TNT far away can be armed via logic input.
	var tnt_c := tnt_packed.instantiate() as Node3D
	world_root.add_child(tnt_c)
	tnt_c.global_position = Vector3(50.0, 0.0, 0.0)
	var exp_c := ComponentLookup.find_explosive(tnt_c)
	var logic_c := tnt_c.get_node_or_null("LogicExplosive")
	if logic_c != null and exp_c != null:
		logic_c.call("receive_input", 0, true)
		_expect("logic input arms TNT", exp_c.is_armed())

	current_scene = null
	world_root.free()


func _expect(label: String, condition: bool, detail: String = "") -> void:
	_checks += 1
	if condition:
		return
	_failures += 1
	if detail.is_empty():
		print("FAIL: %s" % label)
	else:
		print("FAIL: %s (%s)" % [label, detail])


func _finish() -> void:
	print("checks=%d failures=%d" % [_checks, _failures])
	if _failures == 0:
		print("=== PASS ===")
	quit(1 if _failures > 0 else 0)
