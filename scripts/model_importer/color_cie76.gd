class_name ColorCIE76
extends RefCounted

## Perceptual color matching using the CIE76 (CIELAB Delta-E 1976) standard.
##
## Human vision is non-linear in sRGB, so Euclidean RGB distance produces poor
## palette matches. Converting sRGB -> Linear RGB -> CIE XYZ (D65) -> CIELAB
## makes Euclidean distance (Delta-E 76) align much better with perceived color.

const D65_XN: float = 0.95047
const D65_YN: float = 1.00000
const D65_ZN: float = 1.08883
const LAB_EPSILON: float = 216.0 / 24389.0 # 0.008856451679
const LAB_KAPPA: float = 24389.0 / 27.0    # 903.296296296


static func _srgb_channel_to_linear(c: float) -> float:
	if c <= 0.04045:
		return c / 12.92
	return pow((c + 0.055) / 1.055, 2.4)


static func _lab_f(t: float) -> float:
	if t > LAB_EPSILON:
		return pow(t, 1.0 / 3.0)
	return (LAB_KAPPA * t + 16.0) / 116.0


## Converts an sRGB Godot Color to CIELAB as Vector3(L*, a*, b*).
static func srgb_to_lab(c: Color) -> Vector3:
	var r := _srgb_channel_to_linear(clampf(c.r, 0.0, 1.0))
	var g := _srgb_channel_to_linear(clampf(c.g, 0.0, 1.0))
	var b := _srgb_channel_to_linear(clampf(c.b, 0.0, 1.0))

	# sRGB (D65) to CIE XYZ
	var x := (r * 0.4124564 + g * 0.3575761 + b * 0.1804375) / D65_XN
	var y := (r * 0.2126729 + g * 0.7151522 + b * 0.0721750) / D65_YN
	var z := (r * 0.0193339 + g * 0.1191920 + b * 0.9503041) / D65_ZN

	var fx := _lab_f(x)
	var fy := _lab_f(y)
	var fz := _lab_f(z)

	var l_star := 116.0 * fy - 16.0
	var a_star := 500.0 * (fx - fy)
	var b_star := 200.0 * (fy - fz)
	return Vector3(l_star, a_star, b_star)


static func delta_e76_sq(lab_a: Vector3, lab_b: Vector3) -> float:
	return lab_a.distance_squared_to(lab_b)


static func delta_e76(c_a: Color, c_b: Color) -> float:
	return srgb_to_lab(c_a).distance_to(srgb_to_lab(c_b))


static func precompute_lab_palette(colors: Array[Color]) -> Array[Vector3]:
	var labs: Array[Vector3] = []
	labs.resize(colors.size())
	for i in colors.size():
		labs[i] = srgb_to_lab(colors[i])
	return labs


static func find_nearest_palette_index(c: Color, palette_labs: Array[Vector3]) -> int:
	if palette_labs.is_empty():
		return -1
	var target := srgb_to_lab(c)
	var best_idx := 0
	var best_dist_sq := INF
	for i in palette_labs.size():
		var d2 := target.distance_squared_to(palette_labs[i])
		if d2 < best_dist_sq:
			best_dist_sq = d2
			best_idx = i
	return best_idx
