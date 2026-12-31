shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_back, diffuse_lambert, specular_schlick_ggx, fog_disabled;

// Phase 4: Voxel Space 2-texture GPU far-horizon terrain shader.
// Renders kilometers of terrain in 1 draw call from two 2D images:
//   - height_tex (R32F): terrain/ocean surface height in world meters
//   - color_tex (RGBA8): representative biome/block/water albedo color
// Matches lod_terrain.gdshader's Bayer 4x4 dither fade, quantized micro-noise,
// aerial-perspective distance fog, and valley height fog.
#include "res://shaders/cloud_density.gdshaderinc"

global uniform vec4 cloud_shadow_params;
global uniform vec2 cloud_shadow_wind;
global uniform vec3 cloud_shadow_sun_dir;
global uniform float cloud_shadow_strength;

uniform sampler2D height_tex : filter_nearest, repeat_disable;
uniform sampler2D color_tex : source_color, filter_nearest, repeat_disable;

uniform vec2 map_origin_xz = vec2(0.0, 0.0);
uniform float map_world_size = 4096.0;
uniform float texel_world_size = 16.0;
uniform float inner_fade_start = 280.0;
uniform float inner_fade_end = 352.0;
uniform float outer_fade_start = 1960.0;
uniform float outer_fade_end = 2400.0;
uniform float depth_scale = 0.005;
uniform float near_drop_meters = 5.0;
uniform float near_drop_radius = 384.0;

uniform vec3 sun_direction = vec3(0.45, 0.78, 0.42);
uniform vec3 sun_fog_color : source_color = vec3(0.95, 0.80, 0.62);
uniform vec3 sky_fog_color : source_color = vec3(0.58, 0.74, 0.94);
uniform float fog_start = 160.0;
uniform float fog_end = 1800.0;
uniform float fog_strength : hint_range(0.0, 1.0) = 0.0;
uniform float roughness_val : hint_range(0.0, 1.0) = 0.92;

// Quantized micro-noise uniforms
uniform bool noise_enabled = true;
uniform float noise_steps = 2.0;
uniform float noise_intensity : hint_range(0.0, 0.25) = 0.045;
uniform float noise_dropoff = 960.0;

// Height fog uniforms
uniform bool height_fog_enabled = true;
uniform float height_fog_base = 12.0;
uniform float height_fog_scale = 0.015;
uniform float height_fog_density : hint_range(0.0, 1.0) = 0.35;

varying vec3 v_world_pos;
varying vec3 v_world_normal;
varying vec2 v_map_uv;
varying float v_face_shade;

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
	vec3 world_v = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	vec2 uv = (world_v.xz - map_origin_xz) / max(map_world_size, 1.0);
	vec2 uv_clamped = clamp(uv, vec2(0.002), vec2(0.998));

	float h = floor(textureLod(height_tex, uv_clamped, 0.0).r);
	float texel_uv = texel_world_size / max(map_world_size, 1.0);
	float h_px = floor(textureLod(height_tex, clamp(uv_clamped + vec2(texel_uv, 0.0), vec2(0.0), vec2(1.0)), 0.0).r);
	float h_nx = floor(textureLod(height_tex, clamp(uv_clamped - vec2(texel_uv, 0.0), vec2(0.0), vec2(1.0)), 0.0).r);
	float h_pz = floor(textureLod(height_tex, clamp(uv_clamped + vec2(0.0, texel_uv), vec2(0.0), vec2(1.0)), 0.0).r);
	float h_nz = floor(textureLod(height_tex, clamp(uv_clamped - vec2(0.0, texel_uv), vec2(0.0), vec2(1.0)), 0.0).r);

	vec3 n = normalize(vec3(h_nx - h_px, 2.0 * texel_world_size, h_nz - h_pz));
	// Depress the horizon mesh beneath real chunks and nearby LODs so coarse 16m
	// horizon silhouettes never poke around real mountain edges, easing back to
	// true height past near_drop_radius.
	float horiz_d = length(world_v.xz - CAMERA_POSITION_WORLD.xz);
	float drop_t = 1.0 - smoothstep(near_drop_radius * 0.5, max(near_drop_radius, 1.0), horiz_d);
	float final_h = h - near_drop_meters * drop_t;
	VERTEX.y = final_h;
	NORMAL = n;

	v_world_pos = vec3(world_v.x, final_h, world_v.z);
	v_world_normal = n;
	v_map_uv = uv;
	// Subtle Voxy-style directional facet shading matching VoxelLodBuilder.FACE_SHADE
	v_face_shade = mix(0.84, 1.0, clamp(n.y, 0.0, 1.0));
}

void fragment() {
	if (v_map_uv.x < 0.0 || v_map_uv.x > 1.0 || v_map_uv.y < 0.0 || v_map_uv.y > 1.0) {
		discard;
	}

	float dist = length(v_world_pos - CAMERA_POSITION_WORLD);
	float horiz_dist = length(v_world_pos.xz - CAMERA_POSITION_WORLD.xz);
	if (inner_fade_end > inner_fade_start) {
		float fade = clamp((horiz_dist - inner_fade_start) / (inner_fade_end - inner_fade_start), 0.0, 1.0);
		if (fade <= bayer4x4(FRAGCOORD.xy) + 0.001) {
			discard;
		}
	}
	// Use 3D spherical distance for outer fade so ascending vertically shrinks
	// the horizon smoothly as a circle instead of clipping along a flat far line.
	if (outer_fade_end > outer_fade_start) {
		float out_fade = 1.0 - clamp((dist - outer_fade_start) / (outer_fade_end - outer_fade_start), 0.0, 1.0);
		if (out_fade <= bayer4x4(FRAGCOORD.xy) + 0.001) {
			discard;
		}
	}

	vec3 base_col = texture(color_tex, v_map_uv).rgb * v_face_shade;
	if (noise_enabled && noise_intensity > 0.0) {
		base_col = apply_micro_noise(base_col, dist);
	}
	// Analytical cloud shadow on distant horizon terrain (matches sky clouds 1:1).
	float hor_cf = cloud_shadow_factor(
		v_world_pos,
		cloud_shadow_wind,
		cloud_shadow_params,
		normalize(cloud_shadow_sun_dir),
		cloud_shadow_strength
	);
	base_col *= hor_cf;

	// Match Godot WorldEnvironment FOG_MODE_DEPTH (curve 1.5) since fog_disabled
	// is set to avoid double-fogging with compressed DEPTH.
	float far_lin = clamp((dist - fog_start) / max(1.0, fog_end - fog_start), 0.0, 1.0);
	float far_t = pow(far_lin, 1.5);

	// Valley height fog below height_fog_base
	float height_t = 0.0;
	if (height_fog_enabled && v_world_pos.y < height_fog_base) {
		float depth_below = (height_fog_base - v_world_pos.y) * height_fog_scale;
		height_t = (1.0 - exp(-depth_below * depth_below)) * height_fog_density;
		height_t *= smoothstep(fog_start * 0.25, fog_start * 0.85, dist);
	}

	float fog_t = 1.0 - (1.0 - far_t) * (1.0 - height_t);
	float fog_amt = clamp(fog_t, 0.0, 1.0) * fog_strength;
	// Match WorldEnvironment (fog_sun_scatter = 0.0, fog_light_color = horizon)
	// exactly so night fog never glows from bright moonlight in sun_fog_color.
	vec3 fog_col = sky_fog_color;

	// Blend into unlit EMISSION for fog so full fog matches sky_horizon_color
	// identically to Godot's built-in depth fog.
	ALBEDO = base_col * (1.0 - fog_amt);
	EMISSION = fog_col * fog_amt;
	ROUGHNESS = roughness_val;
	METALLIC = 0.0;

	// Compress horizon depth into the farthest sliver of the depth buffer so
	// every real chunk, LOD1..LOD4 mesh, cave, and building always draws in front
	// of it while the horizon's own distant hills still self-occlude properly.
	#if CURRENT_RENDERER == RENDERER_COMPATIBILITY
	DEPTH = mix(1.0 - depth_scale, 0.99999, FRAGCOORD.z);
	#else
	DEPTH = FRAGCOORD.z * depth_scale;
	#endif
}
