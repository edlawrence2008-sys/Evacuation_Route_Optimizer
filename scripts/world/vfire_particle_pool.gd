class_name VFireParticlePool
extends RefCounted

## Fixed-capacity stateful particle pool for pixelated vFire.
##
## Simulates real Base flame sheets (layer 0, pulled inward to fire core),
## buoyant rising Flame tongues (layer 1, 3D curl turbulence + wind + voxel
## ceiling/wall deflection), and rising 1/16 m pixel Embers (layer 2).
##
## Because particles are stateful, extinguishing or eating a VFireNode simply
## stops emission while existing flames and embers finish rising and fading out
## naturally with zero popping.

const MAX_PARTICLES: int = 1800
const LAYER_BASE: int = 0
const LAYER_FLAME: int = 1
const LAYER_EMBER: int = 2

var count: int = 0

var pos := PackedVector3Array()
var vel := PackedVector3Array()
var pull_target := PackedVector3Array()
var age := PackedFloat32Array()
var lifetime := PackedFloat32Array()
var width := PackedFloat32Array()
var height := PackedFloat32Array()
var roll := PackedFloat32Array()
var roll_vel := PackedFloat32Array()
var seed_arr := PackedFloat32Array()
var brightness := PackedFloat32Array()
var buoyancy := PackedFloat32Array()
var wind_weight := PackedFloat32Array()
var base_y := PackedFloat32Array()
var target_h := PackedFloat32Array()
var layer := PackedByteArray()
var flip := PackedByteArray()

var _sim_time: float = 0.0


func _init() -> void:
	pos.resize(MAX_PARTICLES)
	vel.resize(MAX_PARTICLES)
	pull_target.resize(MAX_PARTICLES)
	age.resize(MAX_PARTICLES)
	lifetime.resize(MAX_PARTICLES)
	width.resize(MAX_PARTICLES)
	height.resize(MAX_PARTICLES)
	roll.resize(MAX_PARTICLES)
	roll_vel.resize(MAX_PARTICLES)
	seed_arr.resize(MAX_PARTICLES)
	brightness.resize(MAX_PARTICLES)
	buoyancy.resize(MAX_PARTICLES)
	wind_weight.resize(MAX_PARTICLES)
	base_y.resize(MAX_PARTICLES)
	target_h.resize(MAX_PARTICLES)
	layer.resize(MAX_PARTICLES)
	flip.resize(MAX_PARTICLES)


func clear() -> void:
	count = 0


func is_empty() -> bool:
	return count <= 0


func emit_from_node(
	node: VFireNode,
	dt: float,
	embers_enabled: bool,
	rng: RandomNumberGenerator,
	rate_scale: float = 1.0
) -> void:
	if node == null or not node.alive:
		return

	var s_idx := clampi(node.state - 1, 0, VFireNode.MAX_STATE - 1)
	var base_r := VFireNode.BASE_RADII[s_idx]
	var flame_h := VFireNode.FLAME_HEIGHTS[s_idx]
	var exposure := node.cluster.wind_exposure if node.cluster != null else 0.5
	var tangents := node.surface_tangents()
	var right: Vector3 = tangents[0]
	var bitan: Vector3 = tangents[1]
	var n := node.normal.normalized()
	var eff_dt := dt * clampf(rate_scale, 0.15, 1.0)

	# Layer 0: vFire_Base — cohesive irregular flame bed pulled smoothly inward
	node.emit_accum_base += VFireNode.BASE_EMIT_RATES[s_idx] * eff_dt
	var base_spawns := mini(int(node.emit_accum_base), 6)
	node.emit_accum_base -= float(base_spawns)
	var pull_pt := node.local_pos + n * (0.12 + base_r * 0.18)
	for _i in base_spawns:
		if count >= MAX_PARTICLES:
			break
		# Slightly irregular box-weighted scatter instead of a uniform ring
		var ox := rng.randf_range(-0.78, 0.78) * base_r
		var oz := rng.randf_range(-0.78, 0.78) * base_r
		var ring_off := right * ox + bitan * oz
		var sp := node.local_pos + ring_off + n * 0.03
		var sv := Vector3(
			rng.randf_range(-0.14, 0.14),
			rng.randf_range(0.22, 0.44),
			rng.randf_range(-0.14, 0.14)
		) + n * 0.06
		var w := clampf(base_r * rng.randf_range(0.90, 1.32), 0.36, 1.80)
		var h := w * rng.randf_range(0.72, 1.02)
		_spawn_particle(
			sp, sv, pull_pt,
			rng.randf_range(0.70, 0.95),
			w, h,
			rng.randf_range(-0.20, 0.20),
			rng.randf_range(-0.18, 0.18),
			rng.randf_range(0.01, 0.99),
			rng.randf_range(0.78, 1.0),
			0.65,
			exposure * 0.45,
			node.local_pos.y,
			flame_h,
			LAYER_BASE,
			1 if rng.randf() < 0.5 else 0
		)

	# Layer 1: vFire_Flames — broad rising tongues, naturally denser near the core
	node.emit_accum_flame += VFireNode.FLAME_EMIT_RATES[s_idx] * eff_dt
	var flame_spawns := mini(int(node.emit_accum_flame), 5)
	node.emit_accum_flame -= float(flame_spawns)
	for _i in flame_spawns:
		if count >= MAX_PARTICLES:
			break
		var ang := rng.randf() * TAU
		# Bias slightly inward (pow 0.72) while still covering most of the fire base
		var rad := pow(rng.randf(), 0.72) * 0.78 * base_r
		var off := (right * cos(ang) + bitan * sin(ang)) * rad
		var sp := node.local_pos + off + n * 0.08
		var sv := Vector3(
			rng.randf_range(-0.34, 0.34),
			rng.randf_range(0.65, 1.20) + flame_h * 0.25,
			rng.randf_range(-0.34, 0.34)
		) + n * 0.22
		var w := clampf(base_r * rng.randf_range(0.68, 1.05), 0.30, 1.45)
		var h := clampf(flame_h * rng.randf_range(0.48, 0.78), 0.44, 2.25)
		_spawn_particle(
			sp, sv, node.local_pos,
			rng.randf_range(0.72, 1.05),
			w, h,
			rng.randf_range(-0.22, 0.22),
			rng.randf_range(-0.22, 0.22),
			rng.randf_range(0.01, 0.99),
			rng.randf_range(0.78, 1.0),
			3.2 + flame_h * 0.75,
			exposure,
			node.local_pos.y,
			flame_h,
			LAYER_FLAME,
			1 if rng.randf() < 0.5 else 0
		)

	# Layer 2: Rising 1/16 m pixel embers
	if embers_enabled:
		node.emit_accum_ember += VFireNode.EMBER_EMIT_RATES[s_idx] * eff_dt
		var ember_spawns := mini(int(node.emit_accum_ember), 3)
		node.emit_accum_ember -= float(ember_spawns)
		for _i in ember_spawns:
			if count >= MAX_PARTICLES:
				break
			var ang := rng.randf() * TAU
			var rad := rng.randf_range(0.0, 0.55) * base_r
			var off := (right * cos(ang) + bitan * sin(ang)) * rad
			var sp := node.local_pos + off + Vector3.UP * 0.15
			var sv := Vector3(
				rng.randf_range(-0.45, 0.45),
				rng.randf_range(1.4, 2.4) + flame_h * 0.22,
				rng.randf_range(-0.45, 0.45)
			)
			# 1x1 pixel (0.0625 m) most of the time, or 1x2 pixel streak (~30%)
			var ew := 0.0625
			var eh := 0.125 if rng.randf() < 0.30 else 0.0625
			_spawn_particle(
				sp, sv, node.local_pos,
				rng.randf_range(1.0, 1.65),
				ew, eh,
				0.0, 0.0,
				rng.randf_range(0.01, 0.99),
				1.0,
				0.65,
				exposure * 1.35,
				node.local_pos.y,
				flame_h,
				LAYER_EMBER,
				0
			)


func emit_from_ball(ball: VFireBall, dt: float, rng: RandomNumberGenerator) -> void:
	if ball == null or not ball.alive:
		return
	ball._emit_accum += 22.0 * dt
	var spawns := mini(int(ball._emit_accum), 3)
	ball._emit_accum -= float(spawns)
	for _i in spawns:
		if count >= MAX_PARTICLES:
			break
		var sv := ball.vel * 0.25 + Vector3(
			rng.randf_range(-0.25, 0.25),
			rng.randf_range(0.3, 0.8),
			rng.randf_range(-0.25, 0.25)
		)
		_spawn_particle(
			ball.local_pos, sv, ball.local_pos,
			rng.randf_range(0.32, 0.55),
			rng.randf_range(0.24, 0.40),
			rng.randf_range(0.32, 0.52),
			rng.randf_range(-0.25, 0.25),
			rng.randf_range(-0.3, 0.3),
			rng.randf_range(0.01, 0.99),
			rng.randf_range(0.80, 1.0),
			2.4,
			0.6,
			ball.local_pos.y,
			0.85,
			LAYER_FLAME,
			1 if rng.randf() < 0.5 else 0
		)


## Strips all active ember particles immediately when Fire Embers is toggled Off.
func strip_embers() -> void:
	var i := count - 1
	while i >= 0:
		if layer[i] == LAYER_EMBER:
			_remove_at(i)
		i -= 1


func _spawn_particle(
	p: Vector3,
	v: Vector3,
	pull_pt: Vector3,
	life_s: float,
	w: float,
	h: float,
	r: float,
	rv: float,
	s: float,
	bright: float,
	buoy: float,
	w_weight: float,
	b_y: float,
	t_h: float,
	lyr: int,
	flp: int
) -> void:
	var idx := count
	if idx >= MAX_PARTICLES:
		return
	pos[idx] = p
	vel[idx] = v
	pull_target[idx] = pull_pt
	age[idx] = 0.0
	lifetime[idx] = maxf(life_s, 0.1)
	width[idx] = w
	height[idx] = h
	roll[idx] = r
	roll_vel[idx] = rv
	seed_arr[idx] = s
	brightness[idx] = bright
	buoyancy[idx] = buoy
	wind_weight[idx] = w_weight
	base_y[idx] = b_y
	target_h[idx] = maxf(t_h, 0.4)
	layer[idx] = lyr
	flip[idx] = flp
	count = idx + 1


func _remove_at(idx: int) -> void:
	var last := count - 1
	if idx != last:
		pos[idx] = pos[last]
		vel[idx] = vel[last]
		pull_target[idx] = pull_target[last]
		age[idx] = age[last]
		lifetime[idx] = lifetime[last]
		width[idx] = width[last]
		height[idx] = height[last]
		roll[idx] = roll[last]
		roll_vel[idx] = roll_vel[last]
		seed_arr[idx] = seed_arr[last]
		brightness[idx] = brightness[last]
		buoyancy[idx] = buoyancy[last]
		wind_weight[idx] = wind_weight[last]
		base_y[idx] = base_y[last]
		target_h[idx] = target_h[last]
		layer[idx] = layer[last]
		flip[idx] = flip[last]
	count = last


## Steps all active particles with buoyancy, inward base pull, 3D curl turbulence,
## wind exposure, air drag, and O(1) voxel ceiling/wall deflection.
func step(
	dt: float,
	host: VoxelCellHost,
	wind_dir: Vector2,
	wind_strength: float
) -> void:
	if count <= 0:
		return
	var clamped_dt := minf(dt, 0.05)
	_sim_time += clamped_dt
	var host_ok := host != null and host.is_valid()
	var is_sub := host_ok and host.is_sublevel()
	var wx := wind_dir.x * wind_strength
	var wz := wind_dir.y * wind_strength

	var i := count - 1
	while i >= 0:
		var a := age[i] + clamped_dt
		var lt := lifetime[i]
		if a >= lt:
			_remove_at(i)
			i -= 1
			continue
		age[i] = a

		var p := pos[i]
		var v := vel[i]
		var lyr := layer[i]
		var s := seed_arr[i]
		var ww := wind_weight[i]

		# Buoyancy
		v.y += buoyancy[i] * clamped_dt

		if lyr == LAYER_BASE:
			# Pull smoothly inward toward fire core (exact vFire_Base pull force)
			var to_core := pull_target[i] - p
			v += to_core * (3.0 * clamped_dt)
			v.x += wx * ww * 0.35 * clamped_dt
			v.z += wz * ww * 0.35 * clamped_dt
			v *= maxf(0.0, 1.0 - 1.8 * clamped_dt)
		elif lyr == LAYER_FLAME:
			# Coherent spatial flow field (like vFire Velocity Noise Spatial Scale 0.01):
			# all flames in a fire sway, surge, and whip TOGETHER as one column.
			var flow_ph := _sim_time * 3.6 + p.x * 0.35 + p.z * 0.35 - p.y * 0.85
			var jitter := (s - 0.5) * 0.45
			var sway_x := sin(flow_ph) * 1.15 + sin(flow_ph * 1.9 + 1.2) * 0.45 + jitter
			var sway_z := cos(flow_ph * 0.87 + 0.9) * 1.15 + cos(flow_ph * 1.7 + 2.1) * 0.45 - jitter
			# Mild inward pull so bigger fires stay naturally denser in the center
			# without collapsing all tongues into a single skinny column.
			var pinch_x := (pull_target[i].x - p.x) * 0.30
			var pinch_z := (pull_target[i].z - p.z) * 0.30
			v.x += (sway_x + pinch_x + wx * ww) * clamped_dt
			v.z += (sway_z + pinch_z + wz * ww) * clamped_dt
			v *= maxf(0.0, 1.0 - 1.05 * clamped_dt)
		else:
			# Rising spiral ember following the same flow + wind
			var sp_ph := _sim_time * 7.5 + s * 31.0
			v.x += (cos(sp_ph) * 1.9 + wx * ww * 1.4) * clamped_dt
			v.z += (sin(sp_ph) * 1.9 + wz * ww * 1.4) * clamped_dt
			v *= maxf(0.0, 1.0 - 0.60 * clamped_dt)

		var next_p := p + v * clamped_dt

		# O(1) voxel ceiling & wall deflection so flames lick and roll along ceilings
		if host_ok:
			var next_cell := VFireNode._local_to_cell(next_p, host) if is_sub else host.world_to_cell(next_p)
			if host.has_cell(next_cell):
				var cur_cell := VFireNode._local_to_cell(p, host) if is_sub else host.world_to_cell(p)
				if v.y > 0.05 and next_cell.y > cur_cell.y:
					# Ceiling jet: deflect upward momentum radially outward along the ceiling!
					var out := Vector2(p.x - pull_target[i].x, p.z - pull_target[i].z)
					if out.length_squared() < 0.01:
						var ang := s * TAU
						out = Vector2(cos(ang), sin(ang))
					else:
						out = out.normalized()
					var redirect := maxf(v.y * 0.75, 0.85)
					v.x = lerpf(v.x, out.x * redirect, 0.65)
					v.z = lerpf(v.z, out.y * redirect, 0.65)
					v.y = -0.18
					next_p.y = p.y
					next_p.x = p.x + v.x * clamped_dt
					next_p.z = p.z + v.z * clamped_dt
				else:
					# Side wall: slide vertically along the wall instead of clipping inside
					if next_cell.x != cur_cell.x:
						v.x = -v.x * 0.25
						next_p.x = p.x
					if next_cell.z != cur_cell.z:
						v.z = -v.z * 0.25
						next_p.z = p.z

		pos[i] = next_p
		vel[i] = v
		roll[i] = roll[i] + roll_vel[i] * clamped_dt
		i -= 1


## Writes particle `idx` into `mm` at slot `mm_idx`.
func write_to_multimesh(mm: MultiMesh, mm_idx: int, idx: int) -> void:
	var age_norm := clampf(age[idx] / maxf(lifetime[idx], 0.001), 0.0, 1.0)
	var lyr := layer[idx]
	var cur_w := width[idx]
	var cur_h := height[idx]
	if lyr == LAYER_BASE:
		# Bloom quickly then taper softly
		var s_mul := smoothstep(0.0, 0.16, age_norm) * lerpf(1.0, 0.68, smoothstep(0.58, 1.0, age_norm))
		cur_w *= maxf(s_mul, 0.28)
		cur_h *= maxf(s_mul, 0.28)
	elif lyr == LAYER_FLAME:
		# Peak near launch, then shorten & narrow as the flame rises and flies away
		var w_mul := smoothstep(0.0, 0.12, age_norm) * lerpf(1.0, 0.38, smoothstep(0.32, 1.0, age_norm))
		var h_mul := smoothstep(0.0, 0.12, age_norm) * lerpf(1.0, 0.30, smoothstep(0.24, 1.0, age_norm))
		cur_w *= maxf(w_mul, 0.22)
		cur_h *= maxf(h_mul, 0.24)

	var rel_h := clampf((pos[idx].y - base_y[idx]) / maxf(target_h[idx], 0.4), 0.0, 1.0)
	mm.set_instance_transform(
		mm_idx,
		Transform3D(Basis.from_scale(Vector3(cur_w, cur_h, 1.0)), pos[idx])
	)
	var packed_w := float(lyr) + clampf(seed_arr[idx], 0.01, 0.99)
	if flip[idx] != 0:
		packed_w = -packed_w
	mm.set_instance_custom_data(
		mm_idx,
		Color(age_norm, rel_h, roll[idx], packed_w)
	)
