shader_type spatial;

// Pixelated 1/16 m blast shockwave ring matching the vFire visual style.
// Expands rapidly outward from detonation with 4x4 ordered Bayer pixel dithering.

render_mode unshaded, blend_add, depth_draw_never, cull_disabled;

uniform vec3 ring_color : source_color = vec3(1.00, 0.62, 0.18);
uniform float progress : hint_range(0.0, 1.0) = 0.0;
uniform float diameter : hint_range(0.5, 40.0) = 8.0;
uniform float pixel_density : hint_range(4.0, 32.0) = 16.0;


float bayer4x4(vec2 cell) {
	ivec2 c = ivec2(mod(cell, 4.0));
	int idx = c.y * 4 + c.x;
	const float m[16] = float[16](
		0.0 / 16.0,  8.0 / 16.0,  2.0 / 16.0, 10.0 / 16.0,
		12.0 / 16.0, 4.0 / 16.0, 14.0 / 16.0,  6.0 / 16.0,
		3.0 / 16.0, 11.0 / 16.0,  1.0 / 16.0,  9.0 / 16.0,
		15.0 / 16.0, 7.0 / 16.0, 13.0 / 16.0,  5.0 / 16.0
	);
	return m[idx];
}


void fragment() {
	vec2 texel_grid = max(round(vec2(diameter) * pixel_density), vec2(8.0));
	vec2 texel_coord = floor(UV * texel_grid);
	vec2 snapped_uv = (texel_coord + 0.5) / texel_grid;

	vec2 p = snapped_uv * 2.0 - 1.0;
	float r = length(p);
	if (r > 1.0) {
		discard;
	}

	float ring_r = mix(0.18, 0.94, progress);
	float thickness = mix(0.24, 0.08, progress);
	float band = 1.0 - smoothstep(0.0, thickness, abs(r - ring_r));
	float fade = (1.0 - progress) * (1.0 - progress);
	float strength = band * fade;

	float dither = bayer4x4(texel_coord);
	if (strength <= dither * 0.45 + 0.04) {
		discard;
	}

	ALBEDO = ring_color * (1.6 + band * 1.1);
	ALPHA = clamp(strength * 0.85, 0.0, 0.90);
}
