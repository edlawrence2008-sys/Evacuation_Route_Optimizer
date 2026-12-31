shader_type spatial;

// Pixelated additive warm-orange glow halo matching vFire's ENT:Draw glowCalls
// (`Color(255, 100, 10)`). Snapped to exact 1/16 m world texels with 4x4 ordered
// Bayer dithering so the halo integrates seamlessly with voxel pixel art.
//
// INSTANCE_CUSTOM layout:
//   x : deterministic cell seed (0..1)
//   y : fire intensity (0.15..1.0)
//   z : neighbor_heat (0.0..1.0)
//   w : unused

render_mode unshaded, blend_add, depth_draw_never, cull_disabled;

uniform sampler2D depth_texture : hint_depth_texture, repeat_disable, filter_nearest;

uniform vec3 glow_color : source_color = vec3(1.00, 0.39, 0.04); // vFire RGB(255, 100, 10)
uniform float glow_strength : hint_range(0.0, 2.0) = 0.42;
uniform float pixel_density : hint_range(4.0, 32.0) = 16.0; // exact 1/16 m world texels
uniform float step_fps : hint_range(0.0, 60.0) = 14.0;
uniform float proximity_fade_distance : hint_range(0.0, 1.5) = 0.25;

varying vec2 v_quad_size;
varying float v_pulse;
varying float v_intensity;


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


void vertex() {
	float seed = INSTANCE_CUSTOM.x;
	float intensity = clamp(INSTANCE_CUSTOM.y, 0.15, 1.0);
	float neighbor_heat = clamp(INSTANCE_CUSTOM.z, 0.0, 1.0);

	float t = (step_fps > 0.5) ? (floor(TIME * step_fps) / step_fps) : TIME;
	float pulse = 0.86 + 0.14 * sin(t * 7.5 + seed * 19.3) + 0.07 * sin(t * 15.2 + seed * 7.1);

	float diam = mix(0.85, 1.65, intensity) * mix(1.0, 1.25, neighbor_heat) * pulse;
	vec2 qsize = vec2(diam);

	vec3 world_pos = MODEL_MATRIX[3].xyz + vec3(0.0, 0.30 * intensity, 0.0);
	mat4 bill = mat4(
		MAIN_CAM_INV_VIEW_MATRIX[0],
		MAIN_CAM_INV_VIEW_MATRIX[1],
		MAIN_CAM_INV_VIEW_MATRIX[2],
		vec4(world_pos, 1.0)
	);
	MODELVIEW_MATRIX = VIEW_MATRIX * bill;
	MODELVIEW_NORMAL_MATRIX = mat3(MODELVIEW_MATRIX);

	v_quad_size = qsize;
	v_pulse = pulse;
	v_intensity = intensity;
	VERTEX.xy = VERTEX.xy * qsize;
}


void fragment() {
	vec2 texel_grid = max(round(v_quad_size * pixel_density), vec2(4.0));
	vec2 texel_coord = floor(UV * texel_grid);
	vec2 snapped_uv = (texel_coord + 0.5) / texel_grid;

	vec2 p = snapped_uv * 2.0 - 1.0;
	float r = length(p);
	if (r >= 1.0) {
		discard;
	}

	float falloff = pow(clamp(1.0 - r, 0.0, 1.0), 2.1);
	// Ordered 4x4 pixel dithering for crisp pixel-art halo edge
	float dither = bayer4x4(texel_coord);
	if (falloff < dither * 0.45) {
		discard;
	}

	float raw_depth = textureLod(depth_texture, SCREEN_UV, 0.0).r;
	vec4 scene_view = INV_PROJECTION_MATRIX * vec4(SCREEN_UV * 2.0 - 1.0, raw_depth, 1.0);
	scene_view.xyz /= scene_view.w;
	float depth_diff = max(-scene_view.z - (-VERTEX.z), 0.0);
	float prox = clamp(smoothstep(0.0, max(proximity_fade_distance, 0.01), depth_diff), 0.0, 1.0);

	float strength = falloff * glow_strength * v_intensity * v_pulse * prox;
	if (strength <= 0.01) {
		discard;
	}

	ALBEDO = glow_color * (1.2 + falloff * 0.8);
	ALPHA = clamp(strength, 0.0, 0.85);
}
