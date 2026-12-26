class_name ExplosionEffect
extends Node3D

## Self-contained visual + audio burst spawned when TNT or a bomb detonates.
## Uses lightweight procedural meshes, an OmniLight3D flash, and a synthesized
## 3D boom AudioStreamWAV so it works reliably with zero external assets.

const DURATION: float = 0.95
const FLASH_DURATION: float = 0.28
const PUFF_COUNT: int = 12

static var _boom_stream: AudioStreamWAV = null
static var _fuse_stream: AudioStreamWAV = null

var blast_radius: float = 4.0

var _elapsed: float = 0.0
var _core: MeshInstance3D = null
var _core_mat: StandardMaterial3D = null
var _shockwave: MeshInstance3D = null
var _shockwave_mat: StandardMaterial3D = null
var _light: OmniLight3D = null
var _puffs: Array[MeshInstance3D] = []
var _puff_mats: Array[StandardMaterial3D] = []
var _puff_vels: Array[Vector3] = []
var _puff_scales: Array[float] = []


func setup(radius: float) -> void:
	blast_radius = maxf(radius, 0.5)


func _ready() -> void:
	var scale_factor := clampf(blast_radius / 4.0, 0.45, 3.0)

	# Expanding fiery core sphere.
	var sphere := SphereMesh.new()
	sphere.radius = 0.5
	sphere.height = 1.0
	sphere.radial_segments = 14
	sphere.rings = 8

	_core_mat = StandardMaterial3D.new()
	_core_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_core_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_core_mat.albedo_color = Color(1.0, 0.78, 0.25, 0.95)
	_core_mat.emission_enabled = true
	_core_mat.emission = Color(1.0, 0.65, 0.15)
	_core_mat.emission_energy_multiplier = 3.0

	_core = MeshInstance3D.new()
	_core.mesh = sphere
	_core.material_override = _core_mat
	_core.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(_core)

	# Outer expanding orange-red shockwave shell.
	_shockwave_mat = StandardMaterial3D.new()
	_shockwave_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_shockwave_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_shockwave_mat.albedo_color = Color(1.0, 0.35, 0.08, 0.55)
	_shockwave_mat.cull_mode = BaseMaterial3D.CULL_DISABLED

	_shockwave = MeshInstance3D.new()
	_shockwave.mesh = sphere
	_shockwave.material_override = _shockwave_mat
	_shockwave.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(_shockwave)

	# Bright flash light.
	_light = OmniLight3D.new()
	_light.light_color = Color(1.0, 0.72, 0.32)
	_light.light_energy = 7.0 * scale_factor
	_light.omni_range = maxf(blast_radius * 3.0, 8.0)
	_light.shadow_enabled = false
	add_child(_light)

	# Outward smoke & fire puffs.
	var puff_mesh := BoxMesh.new()
	puff_mesh.size = Vector3.ONE * 0.45
	var rng := RandomNumberGenerator.new()
	rng.randomize()

	for i in PUFF_COUNT:
		var mat := StandardMaterial3D.new()
		mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		var is_ember := (i % 3 == 0)
		if is_ember:
			mat.albedo_color = Color(1.0, 0.5, 0.12, 0.95)
		else:
			var shade := rng.randf_range(0.18, 0.34)
			mat.albedo_color = Color(shade, shade, shade, 0.85)

		var puff := MeshInstance3D.new()
		puff.mesh = puff_mesh
		puff.material_override = mat
		puff.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		puff.rotation = Vector3(
			rng.randf_range(0.0, TAU),
			rng.randf_range(0.0, TAU),
			rng.randf_range(0.0, TAU)
		)
		add_child(puff)

		var dir := Vector3(
			rng.randf_range(-1.0, 1.0),
			rng.randf_range(-0.1, 1.15),
			rng.randf_range(-1.0, 1.0)
		).normalized()
		var spd := rng.randf_range(2.6, 6.5) * scale_factor
		_puffs.append(puff)
		_puff_mats.append(mat)
		_puff_vels.append(dir * spd)
		_puff_scales.append(rng.randf_range(0.65, 1.45) * scale_factor)

	# 3D explosion boom audio.
	var audio := AudioStreamPlayer3D.new()
	audio.stream = get_boom_stream()
	audio.max_distance = maxf(blast_radius * 16.0, 48.0)
	audio.unit_size = maxf(blast_radius * 2.0, 6.0)
	audio.volume_db = -2.0
	audio.pitch_scale = rng.randf_range(0.88, 1.12)
	add_child(audio)
	audio.play()


func _process(delta: float) -> void:
	_elapsed += delta
	var t := clampf(_elapsed / DURATION, 0.0, 1.0)

	if _core != null and _core_mat != null:
		var ft := clampf(_elapsed / FLASH_DURATION, 0.0, 1.0)
		var core_s := lerpf(0.35, blast_radius * 1.15, ease(ft, 0.35))
		_core.scale = Vector3.ONE * core_s
		var c := _core_mat.albedo_color
		c.a = maxf(1.0 - ft, 0.0) * 0.95
		_core_mat.albedo_color = c
		_core.visible = ft < 1.0

	if _shockwave != null and _shockwave_mat != null:
		var st := clampf(_elapsed / (FLASH_DURATION * 1.45), 0.0, 1.0)
		var shock_s := lerpf(0.5, blast_radius * 1.7, ease(st, 0.4))
		_shockwave.scale = Vector3.ONE * shock_s
		var sc := _shockwave_mat.albedo_color
		sc.a = maxf(1.0 - st, 0.0) * 0.5
		_shockwave_mat.albedo_color = sc
		_shockwave.visible = st < 1.0

	if _light != null:
		var lt := clampf(_elapsed / (FLASH_DURATION * 1.3), 0.0, 1.0)
		_light.light_energy = lerpf(7.0, 0.0, lt)

	for i in _puffs.size():
		var puff := _puffs[i]
		var vel := _puff_vels[i]
		puff.position += vel * delta
		vel *= pow(0.18, delta)
		vel.y += 0.65 * delta
		_puff_vels[i] = vel
		puff.rotate_x(1.6 * delta)
		puff.rotate_y(1.2 * delta)
		var s := _puff_scales[i] * lerpf(0.6, 1.75, t)
		puff.scale = Vector3.ONE * s
		var mat := _puff_mats[i]
		var mc := mat.albedo_color
		mc.a = maxf(1.0 - t * t, 0.0) * 0.85
		mat.albedo_color = mc

	if _elapsed >= DURATION:
		queue_free()


## Synthesizes and caches a punchy low-pass explosion boom WAV.
static func get_boom_stream() -> AudioStreamWAV:
	if _boom_stream != null:
		return _boom_stream

	var sample_rate := 22050
	var length_sec := 0.85
	var count := int(sample_rate * length_sec)
	var data := PackedByteArray()
	data.resize(count * 2)

	var rng := RandomNumberGenerator.new()
	rng.seed = 4201337
	var lp := 0.0
	var phase := 0.0

	for i in count:
		var t := float(i) / float(sample_rate)
		var env := exp(-t * 4.6)
		var thump_env := exp(-t * 14.0)
		var freq := lerpf(115.0, 28.0, clampf(t * 3.5, 0.0, 1.0))
		phase += TAU * freq / float(sample_rate)
		var sub := sin(phase) * thump_env * 0.85

		var white := rng.randf_range(-1.0, 1.0)
		var alpha := lerpf(0.32, 0.04, clampf(t * 2.2, 0.0, 1.0))
		lp = lp + alpha * (white - lp)
		var sample := clampf((sub + lp * env * 1.35) * 0.85, -1.0, 1.0)
		var pcm := int(round(sample * 32767.0))
		data[i * 2] = pcm & 0xFF
		data[i * 2 + 1] = (pcm >> 8) & 0xFF

	var wav := AudioStreamWAV.new()
	wav.format = AudioStreamWAV.FORMAT_16_BITS
	wav.mix_rate = sample_rate
	wav.stereo = false
	wav.data = data
	_boom_stream = wav
	return _boom_stream


## Synthesizes and caches a short looping fuse hiss WAV.
static func get_fuse_stream() -> AudioStreamWAV:
	if _fuse_stream != null:
		return _fuse_stream

	var sample_rate := 16000
	var length_sec := 0.5
	var count := int(sample_rate * length_sec)
	var data := PackedByteArray()
	data.resize(count * 2)

	var rng := RandomNumberGenerator.new()
	rng.seed = 9001
	var prev := 0.0

	for i in count:
		var white := rng.randf_range(-1.0, 1.0)
		# Simple high-pass sizzle with occasional crackle.
		var hp := white - prev * 0.65
		prev = white
		var crackle := 1.8 if rng.randf() < 0.015 else 1.0
		var sample := clampf(hp * 0.28 * crackle, -1.0, 1.0)
		var pcm := int(round(sample * 32767.0))
		data[i * 2] = pcm & 0xFF
		data[i * 2 + 1] = (pcm >> 8) & 0xFF

	var wav := AudioStreamWAV.new()
	wav.format = AudioStreamWAV.FORMAT_16_BITS
	wav.mix_rate = sample_rate
	wav.stereo = false
	wav.loop_mode = AudioStreamWAV.LOOP_FORWARD
	wav.loop_begin = 0
	wav.loop_end = count
	wav.data = data
	_fuse_stream = wav
	return _fuse_stream
