shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_back, diffuse_burley, specular_schlick_ggx;

// Stylized LOD terrain shader:
// - Distance-based Bayer 4x4 dither fade-in for smooth real-chunk/LOD transitions
// - Quantized world-space micro-noise to break up flat untextured polygons
// - Combined aerial-perspective distance fog + valley height fog
#include "res://shaders/cloud_density.gdshaderinc"

global uniform vec4 cloud_shadow_params;
global uniform vec2 cloud_shadow_wind;
global uniform vec3 cloud_shadow_sun_dir;
global uniform float cloud_shadow_strength;

uniform vec3 sun_direction = vec3(0.45, 0.78, 0.42);
uniform vec3 sun_fog_color : source_color = vec3(0.95, 0.80, 0.62);
uniform vec3 sky_fog_color : source_color = vec3(0.58, 0.74, 0.94);
uniform float fog_start = 120.0;
uniform float fog_end = 420.0;
uniform float fog_strength : hint_range(0.0, 1.0) = 0.0;
uniform float fade_start = 0.0;
uniform float fade_end = 0.0;
uniform float depth_bias = 0.0;
uniform float roughness_val : hint_range(0.0, 1.0) = 0.92;

// Quantized micro-noise uniforms
uniform bool noise_enabled = true;
uniform float noise_steps = 4.0;
uniform float noise_intensity : hint_range(0.0, 0.25) = 0.055;
uniform float noise_dropoff = 384.0;

// Height fog uniforms
uniform bool height_fog_enabled = true;
uniform float height_fog_base = 12.0;
uniform float height_fog_scale = 0.015;
uniform float height_fog_density : hint_range(0.0, 1.0) = 0.35;

varying vec3 v_world_pos;
varying vec3 v_world_normal;

float bayer4x4(vec2 pos) {
	int x = int(mod(pos.x, 4.0));
	int y = int(mod(pos.y, 4.0));
	int idx = x + y * 4;
	if (idx == 0) return 0.0 / 16.0;
	if (idx == 1) return 8.0 / 16.0;
	if (idx == 2) return 2.0 / 16.0;
	if (idx == 3) return 10.0 / 16.0;
	if (idx == 4) return 12.0 / 16.0;
	if (idx == 5) return 4.0 / 16.0;
	if (idx == 6) return 14.0 / 16.0;
	if (idx == 7) return 6.0 / 16.0;
	if (idx == 8) return 3.0 / 16.0;
	if (idx == 9) return 11.0 / 16.0;
	if (idx == 10) return 1.0 / 16.0;
	if (idx == 11) return 9.0 / 16.0;
	if (idx == 12) return 15.0 / 16.0;
	if (idx == 13) return 7.0 / 16.0;
	if (idx == 14) return 13.0 / 16.0;
	return 5.0 / 16.0;
}

float hash13(vec3 p) {
	return fract(sin(dot(p, vec3(12.9898, 78.233, 37.719))) * 43758.5453);
}

vec3 apply_micro_noise(vec3 col, float view_dist) {
	vec3 fixed_pos = v_world_pos + v_world_normal * 0.001;
	vec3 q_pos = floor(fixed_pos * noise_steps) / noise_steps;
	float lum = (col.r + col.g + col.b) * (1.0 / 3.0);
	float amp = (1.0 - pow(lum * 2.0 - 1.0, 2.0)) * noise_intensity;
	float rnd = hash13(q_pos) * 2.0 * amp - amp;
	vec3 noisy = clamp(col + (1.0 - col) * rnd, 0.0, 1.0);
	if (noise_dropoff > 0.0) {
		float drop_t = min(view_dist / noise_dropoff, 1.0);
		noisy = mix(noisy, col, drop_t);
	}
	return noisy;
}

void vertex() {
	v_world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	v_world_normal = normalize((MODEL_MATRIX * vec4(NORMAL, 0.0)).xyz);
	// Push LOD geometry slightly away from the camera along the view ray so
	// finer chunks (e.g. LOD0 over LOD1, LOD1 over LOD2) always win the depth
	// test without z-fighting during atomic coverage handoffs.
	if (depth_bias > 0.0) {
		vec3 to_vert = v_world_pos - CAMERA_POSITION_WORLD;
		float d = length(to_vert);
		if (d > 0.001) {
			vec3 world_offset = (to_vert / d) * (depth_bias * max(d * 0.01, 1.0));
			VERTEX += (inverse(MODEL_MATRIX) * vec4(world_offset, 0.0)).xyz;
		}
	}
}

void fragment() {
	float dist = length(v_world_pos - CAMERA_POSITION_WORLD);

	if (fade_end > fade_start) {
		float fade = clamp((dist - fade_start) / (fade_end - fade_start), 0.0, 1.0);
		if (fade <= bayer4x4(FRAGCOORD.xy) + 0.001) {
			discard;
		}
	}

	vec3 base_col = COLOR.rgb;
	if (noise_enabled && noise_intensity > 0.0) {
		base_col = apply_micro_noise(base_col, dist);
	}

	// Distance aerial-perspective fog
	float far_t = clamp((dist - fog_start) / max(1.0, fog_end - fog_start), 0.0, 1.0);
	far_t = far_t * far_t * (3.0 - 2.0 * far_t);

	// Valley height fog below height_fog_base
	float height_t = 0.0;
	if (height_fog_enabled && v_world_pos.y < height_fog_base) {
		float depth_below = (height_fog_base - v_world_pos.y) * height_fog_scale;
		height_t = (1.0 - exp(-depth_below * depth_below)) * height_fog_density;
		height_t *= smoothstep(fog_start * 0.25, fog_start * 0.85, dist);
	}

	float fog_t = 1.0 - (1.0 - far_t) * (1.0 - height_t);
	// Match WorldEnvironment (fog_sun_scatter = 0.0, fog_light_color = horizon)
	// so LOD1..LOD4 never pick up a bright moonlight glow at night.
	vec3 fog_col = sky_fog_color;

	ALBEDO = mix(base_col, fog_col, clamp(fog_t, 0.0, 1.0) * fog_strength);
	ROUGHNESS = roughness_val;
	METALLIC = 0.0;
}

void light() {
	float c_mask = 1.0;
	if (LIGHT_IS_DIRECTIONAL) {
		c_mask = cloud_shadow_factor(
			v_world_pos,
			cloud_shadow_wind,
			cloud_shadow_params,
			normalize(cloud_shadow_sun_dir),
			cloud_shadow_strength
		);
	}
	float ndotl = max(dot(NORMAL, LIGHT), 0.0);
	DIFFUSE_LIGHT += ndotl * ATTENUATION * LIGHT_COLOR / PI * c_mask;
}
