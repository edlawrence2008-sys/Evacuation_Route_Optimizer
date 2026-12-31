shader_type spatial;

// Pixelated surface scorch mark matching vFire's `vScorch_*` decals, locked to
// exact 1/16 m world texels. Oriented flush to the burned surface normal with a
// tiny lift so there is zero z-fighting, and automatically cleared when the
// underlying voxel block breaks.
//
// Transform3D:
//   origin : surface point + normal * 0.012
//   basis  : aligned to surface tangent plane, scaled by scorch diameter
// INSTANCE_CUSTOM:
//   x : deterministic seed (0..1)
//   y : darkness / burn maturity (0.25..1.0)
//   z : scorch diameter (metres)
//   w : unused

render_mode blend_mix, depth_draw_never, cull_disabled;

uniform sampler2D noise_texture : repeat_enable, filter_nearest;
uniform float pixel_density : hint_range(4.0, 32.0) = 16.0;

varying float v_seed;
varying float v_darkness;
varying float v_diam;


void vertex() {
	v_seed = INSTANCE_CUSTOM.x;
	v_darkness = clamp(INSTANCE_CUSTOM.y, 0.2, 1.0);
	v_diam = max(INSTANCE_CUSTOM.z, 0.35);
}


void fragment() {
	vec2 texel_grid = max(round(vec2(v_diam) * pixel_density), vec2(4.0));
	vec2 snapped_uv = (floor(UV * texel_grid) + 0.5) / texel_grid;
	vec2 p = snapped_uv * 2.0 - 1.0;

	float r = length(p);
	float n = texture(noise_texture, snapped_uv * 0.85 + vec2(v_seed * 5.3, v_seed * 2.7)).r;
	float edge = (1.0 - smoothstep(0.15, 0.96, r)) - (1.0 - n) * 0.45;
	if (edge <= 0.05) {
		discard;
	}

	// Quantized 3-step soot alpha (darkest charred center, softer sooty rim)
	float a = (edge > 0.45) ? 0.78 : ((edge > 0.22) ? 0.50 : 0.26);
	ALBEDO = vec3(0.05, 0.04, 0.035);
	ROUGHNESS = 0.96;
	ALPHA = a * v_darkness;
}
