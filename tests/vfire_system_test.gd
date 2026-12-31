extends SceneTree

## Headless verification suite for the structural pixelated vFire architecture:
##   1. Surface attachment (floor & wall normals preserved)
##   2. Spawn merging (igniting near an existing fire feeds it instead of duplicating)
##   3. Growth states & ImprovePlacement (wide wooden floor grows; 1-block pillar caps)
##   4. Eating / absorbing smaller nearby fires
##   5. Stateful VFireParticlePool voxel ceiling deflection (flames deflect laterally)
##   6. Smooth StopEmission fade-out (extinguishing lets existing particles expire cleanly)
##   7. VFireBall drop + impact spawning a fire on the floor below
##   8. Scorch mark placement & pruning when block is removed
##
## Run with:
##   godot --headless --path . --script res://tests/vfire_system_test.gd

const WORLD_FIRE = preload("res://scripts/world/world_fire.gd")

var _checks: int = 0
var _failures: int = 0


func _initialize() -> void:
	call_deferred("_run")


func _expect(label: String, condition: bool, detail: String = "") -> void:
	_checks += 1
	if condition:
		return
	_failures += 1
	if detail.is_empty():
		print("FAIL: %s" % label)
	else:
		print("FAIL: %s (%s)" % [label, detail])


func _make_test_grid() -> NavGridMap:
	var lib := MeshLibrary.new()
	var box := BoxMesh.new()
	box.size = Vector3.ONE
	lib.create_item(1)
	lib.set_item_mesh(1, box)
	lib.set_item_name(1, "Auto_planks")
	lib.create_item(2)
	lib.set_item_mesh(2, box)
	lib.set_item_name(2, "Auto_concrete")

	var grid := NavGridMap.new()
	grid.sync_settings_on_ready = false
	grid.cell_size = Vector3.ONE
	grid.mesh_library = lib
	grid.enable_greedy_meshing = false
	grid.baked_ao_enabled = false
	root.add_child(grid)
	return grid


func _run() -> void:
	print("=== vFire structural system test ===")
	var grid := _make_test_grid()
	await process_frame

	# Build a 5x5 wooden floor at y=0, an isolated 1-block wooden pillar at (12, 0, 0),
	# and a wall at x=2, y=1, z=0..2.
	for x in range(-2, 3):
		for z in range(-2, 3):
			grid.place_block(Vector3i(x, 0, z), 1)
	grid.place_block(Vector3i(12, 0, 0), 1)
	# Ceiling block above (0, 0, 0) at y=2 for ceiling deflection test
	grid.place_block(Vector3i(0, 2, 0), 2)
	grid.place_block(Vector3i(1, 2, 0), 2)
	grid.place_block(Vector3i(-1, 2, 0), 2)

	var wf := WORLD_FIRE.new()
	root.add_child(wf)
	wf.setup(grid)

	# 1. Surface attachment preserves floor & side wall normals
	var hit_ok := wf.ignite_at_hit(Vector3(0.5, 1.0, 0.5), Vector3.UP)
	_expect("ignite_at_hit succeeds on wood floor", hit_ok)
	_expect("creates 1 VFireNode", wf.get_fire_nodes().size() == 1, str(wf.get_fire_nodes().size()))
	if wf.get_fire_nodes().size() == 1:
		var n0 := wf.get_fire_nodes()[0]
		_expect("floor fire preserves UP normal", n0.normal.is_equal_approx(Vector3.UP), str(n0.normal))
		_expect("initial particle burst emitted", wf.get_particle_pool().count > 0, str(wf.get_particle_pool().count))

	# 2. Spawn merging: igniting within MERGE_DIST feeds existing node instead of duplicating
	var feed_before := wf.get_fire_nodes()[0].feed
	wf.ignite_at_hit(Vector3(0.6, 1.0, 0.55), Vector3.UP)
	_expect("nearby ignition merges into existing VFireNode", wf.get_fire_nodes().size() == 1, str(wf.get_fire_nodes().size()))
	_expect("merged ignition adds feed", wf.get_fire_nodes()[0].feed > feed_before)

	# 3. Growth on wide floor vs ImprovePlacement cap on isolated 1-block pillar
	var floor_node := wf.get_fire_nodes()[0]
	floor_node.feed = 80.0
	floor_node.life = 15.0
	wf._accum = 0.0
	wf.step_fire(0.5)
	_expect("wide floor fire grows above state 1", floor_node.state >= 3, "state=%d" % floor_node.state)

	var pillar_ok := wf.ignite_cell(Vector3i(12, 0, 0))
	_expect("isolated 1-block pillar ignites", pillar_ok)
	var pillar_node: VFireNode = null
	for n: VFireNode in wf.get_fire_nodes():
		if n.anchor_cell == Vector3i(12, 0, 0):
			pillar_node = n
			break
	_expect("pillar VFireNode found", pillar_node != null)
	if pillar_node != null:
		pillar_node.feed = 80.0
		pillar_node.life = 30.0
		wf._accum = 0.0
		wf.step_fire(0.5)
		_expect("ImprovePlacement caps isolated 1-block pillar below huge", pillar_node.state <= 3, "state=%d state_down=%d" % [pillar_node.state, pillar_node.state_down])

	# 4. Eating / absorbing smaller nearby fire
	var big := wf.get_fire_nodes()[0]
	big.state = 4
	big.life = 25.0
	var small := VFireNode.new()
	small.id = 999
	small.local_pos = big.local_pos + Vector3(0.4, 0.0, 0.0)
	small.normal = Vector3.UP
	small.anchor_cell = Vector3i(1, 0, 0)
	small.life = 2.0
	small.feed = 5.0
	small.state = 1
	small.alive = true
	var life_before := big.life
	big.eat(small)
	_expect("bigger fire eats smaller fire (marks eaten dead)", not small.alive)
	_expect("bigger fire inherits eaten life", big.life > life_before, "%f vs %f" % [big.life, life_before])

	# 5. Stateful particle pool voxel ceiling deflection
	var pool := VFireParticlePool.new()
	pool._spawn_particle(
		Vector3(0.5, 1.92, 0.5),
		Vector3(0.0, 4.0, 0.0),
		Vector3(0.5, 1.0, 0.5),
		1.0, 0.5, 0.8, 0.0, 0.0, 0.25, 1.0, 3.0, 0.0, 1.0, 1.2, VFireParticlePool.LAYER_FLAME, 0
	)
	pool.step(0.05, wf.host, Vector2(1.0, 0.0), 0.0)
	_expect("rising flame below ceiling does not enter ceiling cell y=2", pool.pos[0].y < 2.0, "y=%f" % pool.pos[0].y)
	_expect("ceiling hit deflects upward velocity laterally", Vector2(pool.vel[0].x, pool.vel[0].z).length() > 0.2, str(pool.vel[0]))

	# 6. Smooth StopEmission fade-out on extinguish
	var active_before_ext := wf.get_particle_pool().count
	_expect("particles active before extinguish", active_before_ext > 0, str(active_before_ext))
	wf.extinguish_all()
	_expect("extinguish_all clears VFireNodes", wf.get_fire_nodes().is_empty())
	_expect("extinguish_all preserves existing particles for smooth fade-out", wf.get_particle_pool().count == active_before_ext)
	# Advance pool past max lifetime -> particles expire cleanly to 0
	for _s in 45:
		wf.get_particle_pool().step(0.05, wf.host, Vector2(1.0, 0.0), 0.0)
	_expect("lingering particles expire cleanly to 0", wf.get_particle_pool().count == 0, str(wf.get_particle_pool().count))

	# 7. VFireBall drop + impact spawns new fire on wood floor below
	var ball := wf.spawn_fireball(Vector3(0.5, 1.85, 0.5), Vector3(0.0, -2.5, 0.0), 3.0, 8.0)
	_expect("spawn_fireball creates active ball", ball != null and ball.alive)
	# Force stick deterministic
	if ball != null:
		ball.stick_probability = 1.0
	for _s in 25:
		wf.step_fire(0.05)
		if not wf.get_fire_nodes().is_empty():
			break
	_expect("VFireBall impact spawns VFireNode on floor below", wf.get_fire_nodes().size() >= 1, str(wf.get_fire_nodes().size()))

	# 8. Scorch mark placement & pruning
	if not wf.get_fire_nodes().is_empty():
		var sn := wf.get_fire_nodes()[0]
		sn.age = 2.0
		wf._accum = 0.5
		wf.step_fire(0.5)
		_expect("established fire places scorch mark", wf._scorch_marks.size() >= 1, str(wf._scorch_marks.size()))
		var scell := sn.anchor_cell
		wf.erase_burning_cell(scell)
		var remaining_for_cell := 0
		for m: Dictionary in wf._scorch_marks:
			if (m["cell"] as Vector3i) == scell:
				remaining_for_cell += 1
		_expect("erasing cell prunes its scorch mark", remaining_for_cell == 0, str(remaining_for_cell))

	wf.free()
	grid.free()

	print("checks=%d failures=%d" % [_checks, _failures])
	if _failures == 0:
		print("=== PASS ===")
	quit(1 if _failures > 0 else 0)
