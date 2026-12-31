class_name RealStarsLayer
extends Node3D

## IRL-accurate naked-eye star sphere (BSC5 / Hipparcos subset) and IAU 88
## constellation stick figures. Uses 2 draw calls total:
##   1. MultiMeshInstance3D of camera-facing pixel quads (sorted brightest-first
##      so magnitude cutoff changes run in O(1) via visible_instance_count).
##   2. ArrayMesh (PRIMITIVE_LINES) for optional constellation outlines.

const STARS_PATH := "res://data/sky_catalog/bright_stars.json"
const LINES_PATH := "res://data/sky_catalog/constellation_lines.json"
const STAR_SHADER: Shader = preload("res://shaders/real_stars.gdshader")
const LINE_SHADER: Shader = preload("res://shaders/constellation_lines.gdshader")

## Radius of the celestial sphere (kept inside camera.far, behind clouds/sun/moon).
@export var sphere_radius: float = 590.0

var _stars_mm: MultiMeshInstance3D = null
var _star_mat: ShaderMaterial = null
var _lines_mi: MeshInstance3D = null
var _line_mat: ShaderMaterial = null

var _total_stars: int = 0
var _star_mags: PackedFloat32Array = PackedFloat32Array()
var _loaded: bool = false
var _mag_limit: float = 5.5
var _show_constellations: bool = false
var _constellation_opacity: float = 0.22


func _ready() -> void:
	top_level = true
	_load_catalog()


func is_loaded() -> bool:
	return _loaded


func get_star_count() -> int:
	return _total_stars


func get_visible_star_count() -> int:
	if _stars_mm == null or _stars_mm.multimesh == null:
		return 0
	return _stars_mm.multimesh.visible_instance_count


func set_mag_limit(mag_limit: float) -> void:
	_mag_limit = mag_limit
	if _stars_mm == null or _stars_mm.multimesh == null:
		return
	var count: int = 0
	for i in _star_mags.size():
		if _star_mags[i] <= mag_limit:
			count = i + 1
		else:
			break
	_stars_mm.multimesh.visible_instance_count = count


func set_constellations_visible(enabled: bool) -> void:
	_show_constellations = enabled
	if _lines_mi != null:
		_lines_mi.visible = enabled


func set_constellation_opacity(opacity: float) -> void:
	_constellation_opacity = clampf(opacity, 0.0, 1.0)


## Converts equatorial (RA deg, Dec deg) to a unit vector in equatorial space:
##   +X = RA 0h (vernal equinox), +Y = RA 6h, +Z = North Celestial Pole.
static func equatorial_to_vec3(ra_deg: float, dec_deg: float) -> Vector3:
	var ra := deg_to_rad(ra_deg)
	var dec := deg_to_rad(dec_deg)
	var cd := cos(dec)
	return Vector3(cd * cos(ra), cd * sin(ra), sin(dec))


## Builds the exact rotation Basis mapping equatorial unit vectors into Godot's
## horizontal sky frame (+X east, +Y up, -Z north) for the given Local Sidereal
## Time (degrees) and observer latitude (degrees).
static func build_celestial_basis(lst_deg: float, latitude_deg: float) -> Basis:
	var lst := deg_to_rad(lst_deg)
	var lat := deg_to_rad(latitude_deg)
	var cl := cos(lst)
	var sl := sin(lst)
	var cp := cos(lat)
	var sp := sin(lat)

	# Row-expanded equatorial (x, y, z) -> HA (cos*cos(lst-ra), cos*sin(lst-ra), sin)
	# -> Godot (East=+X, Up=+Y, North=-Z):
	#   X = -y_ha = -(x*sl - y*cl) = -sl*x + cl*y
	#   Y =  sp*z + cp*x_ha = cp*cl*x + cp*sl*y + sp*z
	#   Z = -(cp*z - sp*x_ha) = sp*cl*x + sp*sl*y - cp*z
	var col_x := Vector3(-sl, cp * cl, sp * cl)
	var col_y := Vector3(cl, cp * sl, sp * sl)
	var col_z := Vector3(0.0, sp, -cp)
	return Basis(col_x, col_y, col_z)


## Approximates Local Sidereal Time (degrees) from day_of_year (1..365),
## normalized cycle_progress (0.0=06:00, 0.25=12:00, 0.75=00:00), and longitude offset.
static func compute_lst_deg(
	day_of_year: int,
	cycle_progress: float,
	azimuth_offset_deg: float = 0.0
) -> float:
	# Convert cycle_progress (0=06:00) to solar hours since midnight.
	var solar_hours := fposmod(cycle_progress * 24.0 + 6.0, 24.0)
	# At vernal equinox (~day 80), LST ≈ 0h at 12:00 noon -> shifts ~2h/month.
	var day_offset_deg := float(day_of_year - 80) * (360.0 / 365.2422)
	var hour_deg := (solar_hours - 12.0) * 15.0
	return fposmod(day_offset_deg + hour_deg - azimuth_offset_deg, 360.0)


## Approximate linear RGB star tint from B-V color index.
static func bv_to_color(bv: float) -> Color:
	var t := clampf(bv, -0.35, 1.85)
	if t < 0.0:
		return Color(0.62, 0.78, 1.00).lerp(Color(0.84, 0.90, 1.00), (t + 0.35) / 0.35)
	elif t < 0.45:
		return Color(0.84, 0.90, 1.00).lerp(Color(0.98, 0.98, 1.00), t / 0.45)
	elif t < 0.90:
		return Color(0.98, 0.98, 1.00).lerp(Color(1.00, 0.91, 0.70), (t - 0.45) / 0.45)
	else:
		return Color(1.00, 0.91, 0.70).lerp(Color(1.00, 0.68, 0.42), (t - 0.90) / 0.95)


func update_sky(
	camera_pos: Vector3,
	lst_deg: float,
	latitude_deg: float,
	star_fade: float,
	star_brightness: float
) -> void:
	if not _loaded:
		return
	global_position = camera_pos
	global_basis = build_celestial_basis(lst_deg, latitude_deg)
	var alpha := clampf(star_fade, 0.0, 1.0) * maxf(star_brightness, 0.0)
	if _stars_mm != null:
		_stars_mm.visible = alpha > 0.005
		if _star_mat != null:
			_star_mat.set_shader_parameter("u_star_alpha", alpha)
	if _lines_mi != null:
		var line_a := clampf(star_fade, 0.0, 1.0) * _constellation_opacity
		_lines_mi.visible = _show_constellations and line_a > 0.002
		if _line_mat != null:
			_line_mat.set_shader_parameter("u_line_alpha", line_a)


func _load_catalog() -> void:
	if not FileAccess.file_exists(STARS_PATH):
		push_warning("RealStarsLayer: missing %s" % STARS_PATH)
		return
	var star_json: Variant = JSON.parse_string(FileAccess.get_file_as_string(STARS_PATH))
	if not (star_json is Array):
		push_warning("RealStarsLayer: invalid %s" % STARS_PATH)
		return

	var stars: Array = star_json
	_total_stars = stars.size()
	if _total_stars == 0:
		return

	var quad := QuadMesh.new()
	quad.size = Vector2(1.0, 1.0)

	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = true
	mm.use_custom_data = true
	mm.mesh = quad
	mm.instance_count = _total_stars

	_star_mags.resize(_total_stars)
	for i in _total_stars:
		var entry: Array = stars[i]
		var ra := float(entry[0])
		var dec := float(entry[1])
		var mag := float(entry[2])
		var bv := float(entry[3])
		_star_mags[i] = mag

		var pos := equatorial_to_vec3(ra, dec) * sphere_radius
		var is_hero := 1.0 if mag < 1.8 else 0.0
		# Map mag [-1.5..6.0] -> tier [1.0..0.0]
		var mag_t := clampf((6.0 - mag) / 7.5, 0.0, 1.0)
		var size_m := lerpf(3.2, 12.5, pow(mag_t, 1.7)) if is_hero > 0.5 else lerpf(2.2, 5.8, mag_t)
		var energy := lerpf(0.35, 1.65, pow(mag_t, 1.6))

		var t := Transform3D(Basis.from_scale(Vector3(size_m, size_m, 1.0)), pos)
		mm.set_instance_transform(i, t)
		mm.set_instance_color(i, bv_to_color(bv))
		# Deterministic pseudo-random twinkle phase per star index
		var phase := fmod(float(i) * 0.61803398875, 1.0)
		mm.set_instance_custom_data(i, Color(mag_t, phase, is_hero, energy))

	_star_mat = ShaderMaterial.new()
	_star_mat.shader = STAR_SHADER
	_star_mat.render_priority = RenderOrder.CLOUDS_FAR - 2

	_stars_mm = MultiMeshInstance3D.new()
	_stars_mm.name = "StarCatalog"
	_stars_mm.multimesh = mm
	_stars_mm.material_override = _star_mat
	_stars_mm.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_stars_mm.gi_mode = GeometryInstance3D.GI_MODE_DISABLED
	_stars_mm.extra_cull_margin = sphere_radius * 2.0
	add_child(_stars_mm)
	set_mag_limit(_mag_limit)

	_build_constellation_lines()
	_loaded = true


func _build_constellation_lines() -> void:
	if not FileAccess.file_exists(LINES_PATH):
		return
	var lines_json: Variant = JSON.parse_string(FileAccess.get_file_as_string(LINES_PATH))
	if not (lines_json is Dictionary):
		return

	var verts := PackedVector3Array()
	var lines_dict: Dictionary = lines_json
	for cid: String in lines_dict:
		var segs: Array = lines_dict[cid]
		for seg: Array in segs:
			if seg.size() < 4:
				continue
			verts.append(equatorial_to_vec3(float(seg[0]), float(seg[1])) * (sphere_radius + 0.5))
			verts.append(equatorial_to_vec3(float(seg[2]), float(seg[3])) * (sphere_radius + 0.5))

	if verts.is_empty():
		return

	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_LINES, arrays)

	_line_mat = ShaderMaterial.new()
	_line_mat.shader = LINE_SHADER
	_line_mat.render_priority = RenderOrder.CLOUDS_FAR - 3

	_lines_mi = MeshInstance3D.new()
	_lines_mi.name = "ConstellationLines"
	_lines_mi.mesh = mesh
	_lines_mi.material_override = _line_mat
	_lines_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_lines_mi.gi_mode = GeometryInstance3D.GI_MODE_DISABLED
	_lines_mi.extra_cull_margin = sphere_radius * 2.0
	_lines_mi.visible = _show_constellations
	add_child(_lines_mi)
