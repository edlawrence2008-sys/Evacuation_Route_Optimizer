class_name WaterWaveCompute
extends RefCounted

## Phase 5: Vulkan Compute Shader controller for WaterSystem 2D waves.
##
## Uses RenderingServer.get_rendering_device() with ping-pong R32F storage
## images exposed directly via Texture2DRD (zero CPU<->GPU readback).
## Returns `is_supported() == false` in headless/OpenGL modes so WaterSystem
## falls back cleanly to its CPU solver.

const COMPUTE_SHADER_PATH := "res://shaders/compute/water_wave_step.glsl"
const MAX_BRUSHES: int = 32

var _rd: RenderingDevice = null
var _shader: RID = RID()
var _pipeline: RID = RID()

var _tex_prev: RID = RID()
var _tex_curr: RID = RID()
var _tex_next: RID = RID()
var _tex_wet: RID = RID()
var _brush_buf: RID = RID()
var _uniform_sets: Array[RID] = [] # 3 pre-built sets for the 3 ping-pong rotations

var _wave_tex_rd: Texture2DRD = null
var _wet_tex_rd: Texture2DRD = null

var _width: int = 0
var _height: int = 0
var _rotation: int = 0
var _pending_brushes: PackedFloat32Array = PackedFloat32Array()
var _brush_count: int = 0
var _ready: bool = false


static func is_supported() -> bool:
	var rd := RenderingServer.get_rendering_device()
	return rd != null


func is_ready() -> bool:
	return _ready and _width >= 3 and _height >= 3


func _ensure_pipeline() -> bool:
	if _pipeline.is_valid():
		return true
	_rd = RenderingServer.get_rendering_device()
	if _rd == null:
		return false

	var spirv: RDShaderSPIRV = null
	if ResourceLoader.exists(COMPUTE_SHADER_PATH):
		var shader_file: RDShaderFile = load(COMPUTE_SHADER_PATH) as RDShaderFile
		if shader_file != null:
			spirv = shader_file.get_spirv()

	if spirv == null and FileAccess.file_exists(COMPUTE_SHADER_PATH):
		var raw_glsl: String = FileAccess.get_file_as_string(COMPUTE_SHADER_PATH)
		# Strip Godot's optional `#[compute]` header line when compiling via RDShaderSource
		var clean_glsl: String = raw_glsl.replace("#[compute]\r\n", "").replace("#[compute]\n", "")
		var src := RDShaderSource.new()
		src.source_compute = clean_glsl
		spirv = _rd.shader_compile_spirv_from_source(src)

	if spirv == null or not spirv.compile_error_compute.is_empty():
		push_warning(
			"WaterWaveCompute: compute shader compile error: %s"
			% [spirv.compile_error_compute if spirv != null else "null spirv"]
		)
		return false

	_shader = _rd.shader_create_from_spirv(spirv)
	if not _shader.is_valid():
		return false
	_pipeline = _rd.compute_pipeline_create(_shader)
	return _pipeline.is_valid()


func resize(width: int, height: int, wet_bytes: PackedByteArray) -> bool:
	if width < 3 or height < 3 or wet_bytes.size() < width * height:
		_free_grid_resources()
		return false
	if not _ensure_pipeline():
		return false

	_free_grid_resources()
	_width = width
	_height = height
	_rotation = 0
	_brush_count = 0

	var f32_fmt := RDTextureFormat.new()
	f32_fmt.width = width
	f32_fmt.height = height
	f32_fmt.format = RenderingDevice.DATA_FORMAT_R32_SFLOAT
	f32_fmt.usage_bits = (
		RenderingDevice.TEXTURE_USAGE_STORAGE_BIT
		| RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT
		| RenderingDevice.TEXTURE_USAGE_CAN_UPDATE_BIT
	)

	var zero_f32 := PackedByteArray()
	zero_f32.resize(width * height * 4)
	zero_f32.fill(0)
	var view := RDTextureView.new()

	_tex_prev = _rd.texture_create(f32_fmt, view, [zero_f32])
	_tex_curr = _rd.texture_create(f32_fmt, view, [zero_f32])
	_tex_next = _rd.texture_create(f32_fmt, view, [zero_f32])

	var r8_fmt := RDTextureFormat.new()
	r8_fmt.width = width
	r8_fmt.height = height
	r8_fmt.format = RenderingDevice.DATA_FORMAT_R8_UNORM
	r8_fmt.usage_bits = (
		RenderingDevice.TEXTURE_USAGE_STORAGE_BIT
		| RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT
		| RenderingDevice.TEXTURE_USAGE_CAN_UPDATE_BIT
	)
	var wet_u8 := PackedByteArray()
	wet_u8.resize(width * height)
	for i in (width * height):
		wet_u8[i] = 255 if wet_bytes[i] != 0 else 0
	_tex_wet = _rd.texture_create(r8_fmt, view, [wet_u8])

	var brush_bytes := PackedByteArray()
	brush_bytes.resize(MAX_BRUSHES * 16)
	brush_bytes.fill(0)
	_brush_buf = _rd.storage_buffer_create(brush_bytes.size(), brush_bytes)
	_pending_brushes.resize(MAX_BRUSHES * 4)
	_pending_brushes.fill(0.0)

	# Pre-build the 3 uniform sets corresponding to the 3 ping-pong rotations:
	# rot 0: (prev, curr, next), rot 1: (curr, next, prev), rot 2: (next, prev, curr)
	var tex_ring: Array[RID] = [_tex_prev, _tex_curr, _tex_next]
	_uniform_sets.clear()
	for rot in 3:
		var u_prev := RDUniform.new()
		u_prev.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE
		u_prev.binding = 0
		u_prev.add_id(tex_ring[rot % 3])

		var u_curr := RDUniform.new()
		u_curr.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE
		u_curr.binding = 1
		u_curr.add_id(tex_ring[(rot + 1) % 3])

		var u_next := RDUniform.new()
		u_next.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE
		u_next.binding = 2
		u_next.add_id(tex_ring[(rot + 2) % 3])

		var u_wet := RDUniform.new()
		u_wet.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE
		u_wet.binding = 3
		u_wet.add_id(_tex_wet)

		var u_brush := RDUniform.new()
		u_brush.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER
		u_brush.binding = 4
		u_brush.add_id(_brush_buf)

		var uset: RID = _rd.uniform_set_create(
			[u_prev, u_curr, u_next, u_wet, u_brush],
			_shader,
			0
		)
		_uniform_sets.append(uset)

	if _wave_tex_rd == null:
		_wave_tex_rd = Texture2DRD.new()
	if _wet_tex_rd == null:
		_wet_tex_rd = Texture2DRD.new()
	_wave_tex_rd.texture_rd_rid = _tex_curr
	_wet_tex_rd.texture_rd_rid = _tex_wet

	_ready = true
	return true


func queue_brush(fx: float, fz: float, sample_radius: float, strength: float) -> void:
	if _brush_count >= MAX_BRUSHES:
		return
	if _pending_brushes.size() < MAX_BRUSHES * 4:
		_pending_brushes.resize(MAX_BRUSHES * 4)
	var base: int = _brush_count * 4
	_pending_brushes[base + 0] = fx
	_pending_brushes[base + 1] = fz
	_pending_brushes[base + 2] = sample_radius
	_pending_brushes[base + 3] = strength
	_brush_count += 1


func get_queued_brush_count() -> int:
	return _brush_count


func step(c2: float, damping: float) -> void:
	if not is_ready() or _rd == null:
		return

	if _brush_count > 0:
		var raw_bytes: PackedByteArray = _pending_brushes.to_byte_array()
		_rd.buffer_update(_brush_buf, 0, _brush_count * 16, raw_bytes.slice(0, _brush_count * 16))

	var pc := PackedByteArray()
	pc.resize(32)
	pc.encode_s32(0, _width)
	pc.encode_s32(4, _height)
	pc.encode_float(8, c2)
	pc.encode_float(12, damping)
	pc.encode_s32(16, _brush_count)
	pc.encode_s32(20, 0)
	pc.encode_s32(24, 0)
	pc.encode_s32(28, 0)

	var compute_list: int = _rd.compute_list_begin()
	_rd.compute_list_bind_compute_pipeline(compute_list, _pipeline)
	_rd.compute_list_bind_uniform_set(compute_list, _uniform_sets[_rotation], 0)
	_rd.compute_list_set_push_constant(compute_list, pc, pc.size())
	_rd.compute_list_dispatch(
		compute_list,
		int(ceili(float(_width) / 8.0)),
		int(ceili(float(_height) / 8.0)),
		1
	)
	_rd.compute_list_end()

	_brush_count = 0
	# Advance rotation: the texture we just wrote (`(rot + 2) % 3`) becomes `curr`!
	_rotation = (_rotation + 1) % 3
	var tex_ring: Array[RID] = [_tex_prev, _tex_curr, _tex_next]
	if _wave_tex_rd != null:
		_wave_tex_rd.texture_rd_rid = tex_ring[(_rotation + 1) % 3]


func get_wave_texture() -> Texture2DRD:
	return _wave_tex_rd


func get_wet_texture() -> Texture2DRD:
	return _wet_tex_rd


func _free_grid_resources() -> void:
	_ready = false
	if _wave_tex_rd != null:
		_wave_tex_rd.texture_rd_rid = RID()
	if _wet_tex_rd != null:
		_wet_tex_rd.texture_rd_rid = RID()
	if _rd != null:
		for uset: RID in _uniform_sets:
			if uset.is_valid():
				_rd.free_rid(uset)
		for rid: RID in [_tex_prev, _tex_curr, _tex_next, _tex_wet, _brush_buf]:
			if rid.is_valid():
				_rd.free_rid(rid)
	_uniform_sets.clear()
	_tex_prev = RID()
	_tex_curr = RID()
	_tex_next = RID()
	_tex_wet = RID()
	_brush_buf = RID()
	_width = 0
	_height = 0
	_brush_count = 0


func free_resources() -> void:
	_free_grid_resources()
	if _rd != null:
		if _pipeline.is_valid():
			_rd.free_rid(_pipeline)
		if _shader.is_valid():
			_rd.free_rid(_shader)
	_pipeline = RID()
	_shader = RID()
	_rd = null
