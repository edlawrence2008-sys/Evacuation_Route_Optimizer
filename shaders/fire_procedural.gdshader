shader_type spatial;

// Order-independent, orbit-aware procedural pixel-art fire shader (Mobile).
// Uses a single camera-facing billboard quad per burning face with `blend_add`
// and `depth_draw_never` so overlapping flames merge into an incandescent core
// with zero X-plane seams or depth-sorting bugs.
//
// Key properties:
//   - Ground-anchored erosion: flames ALWAYS burn from the surface upward;
//     small/dying fires shrink down onto the block face and never float.
//   - Neighbor-connected flames: burning adjacent blocks widen & relax their
//     horizontal edges so neighboring fires overlap and weld together into a
//     continuous VFire-like sheet.
//   - Orbit-aware noise: camera azimuth offsets the single 64x64 seamless
//     ridged NoiseTexture2D lookup for 3D parallax as you orbit.
//   - Smooth top-down transition into a compact glowing core on the surface.
//   - 4-step quantized alpha + 4-step quantized proximity fade.
//
// INSTANCE_CUSTOM layout:
//   x : deterministic cell phase/seed (0..1)
//   y : normalized fuel/intensity (0.14..1.0)
//   z : neighbor_heat (0.0..1.0 from 0..4 adjacent burning blocks)
//   w : signed flammability (+0.05..1.0 = top flame, -0.05..-1.0 = side flame)

render_mode unshaded, blend_add, depth_draw_never, cull_disabled;

global uniform vec3 player_world_pos;
global uniform vec3 npc_push_pos_0;
global uniform vec3 npc_push_pos_1;
global uniform vec3 npc_push_pos_2;
global uniform vec3 npc_push_pos_3;

uniform sampler2D depth_texture : hint_depth_texture, repeat_disable, filter_nearest;
uniform sampler2D noise_texture : repeat_enable, filter_nearest;

uniform vec3 primary_color : source_color = vec3(1.00, 0.80, 0.34);   // amber-gold core
uniform vec3 secondary_color : source_color = vec3(1.00, 0.44, 0.10); // vivid orange body
uniform vec3 tertiary_color : source_color = vec3(0.76, 0.13, 0.02);  // deep ember red tips
uniform float emission : hint_range(0.2, 4.0) = 1.65;
uniform float core_emission : hint_range(0.5, 8.0) = 2.60;

uniform vec2 noise_scale = vec2(0.60, 0.55);
uniform vec2 noise_scroll = vec2(0.0, 0.45);
uniform float noise_shape : hint_range(0.1, 4.0) = 0.55;

uniform float pixel_scale : hint_range(4.0, 64.0) = 16.0;
uniform vec2 effect_scale = vec2(1.15, 1.55);
uniform float wave_frequency = 9.0;
uniform float wave_strength : hint_range(0.0, 1.0) = 0.22;
uniform float wave_speed = 2.2;
uniform float step_fps : hint_range(0.0, 60.0) = 12.0;
uniform float proximity_fade_distance : hint_range(0.0, 2.0) = 0.22;

uniform vec2 wind_direction = vec2(1.0, 0.35);
uniform float gust_scale = 0.045;
uniform float gust_speed = 0.55;
uniform float wind_lean_strength : hint_range(0.0, 1.0) = 0.22;
uniform float draft_push_radius : hint_range(0.5, 4.0) = 2.0;
uniform float draft_push_strength : hint_range(0.0, 1.0) = 0.32;

varying vec3 v_cam_dir;
varying vec2 v_view_scale;
varying float v_phase;
varying float v_intensity;
varying float v_neighbor_heat;
varying float v_gust;


float hash12(vec2 p) {
	vec3 p3 = fract(vec3(p.xyx) * 0.1031);
	p3 += dot(p3, p3.yzx + 33.33);
	return fract((p3.x + p3.y) * p3.z);
}


float gust_noise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	vec2 u = f * f * (3.0 - 2.0 * f);
	float a = hash12(i);
	float b = hash12(i + vec2(1.0, 0.0));
	float c = hash12(i + vec2(0.0, 1.0));
	float d = hash12(i + vec2(1.0, 1.0));
	return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}


vec2 entity_draft_xz(vec3 origin, vec3 actor_pos, float radius) {
	vec3 diff = origin - actor_pos;
	if (abs(diff.y) > 2.2) {
		return vec2(0.0);
	}
	float dist_sq = dot(diff.xz, diff.xz);
	float r_sq = radius * radius;
	if (dist_sq >= r_sq || dist_sq < 0.0004) {
		return vec2(0.0);
	}
	float dist = sqrt(dist_sq);
	float falloff = 1.0 - (dist / radius);
	return (diff.xz / dist) * (falloff * falloff);
}


void vertex() {
	v_phase = INSTANCE_CUSTOM.x;
	v_intensity = clamp(INSTANCE_CUSTOM.y, 0.14, 1.0);
	v_neighbor_heat = clamp(INSTANCE_CUSTOM.z, 0.0, 1.0);
	bool is_side = INSTANCE_CUSTOM.w < 0.0;

	vec3 inst_origin = MODEL_MATRIX[3].xyz;
	vec2 wdir = normalize(wind_direction + vec2(0.0001, 0.0));

	// Synced traveling gust field (matches foliage_sway & wind_streaks)
	vec2 g_uv = inst_origin.xz * gust_scale - wdir * TIME * gust_speed;
	v_gust = smoothstep(0.20, 0.88, mix(gust_noise(g_uv), gust_noise(g_uv * 2.3 + vec2(7.1, 13.7)), 0.3));

	// Air-draft push from player and nearby evacuating NPCs
	vec2 draft_w = entity_draft_xz(inst_origin, player_world_pos, draft_push_radius) * 1.15;
	draft_w += entity_draft_xz(inst_origin, npc_push_pos_0, draft_push_radius);
	draft_w += entity_draft_xz(inst_origin, npc_push_pos_1, draft_push_radius);
	draft_w += entity_draft_xz(inst_origin, npc_push_pos_2, draft_push_radius);
	draft_w += entity_draft_xz(inst_origin, npc_push_pos_3, draft_push_radius);

	// Camera-facing billboard matrix preserving exact instance world origin
	MODELVIEW_MATRIX = VIEW_MATRIX * mat4(
		MAIN_CAM_INV_VIEW_MATRIX[0],
		MAIN_CAM_INV_VIEW_MATRIX[1],
		MAIN_CAM_INV_VIEW_MATRIX[2],
		MODEL_MATRIX[3]
	);
	MODELVIEW_NORMAL_MATRIX = mat3(MODELVIEW_MATRIX);

	v_cam_dir = normalize(MAIN_CAM_INV_VIEW_MATRIX[2].xyz);
	float top_down = abs(v_cam_dir.y);

	// Widen horizontally when adjacent blocks are burning so fires overlap & connect
	float connect_w = mix(1.0, 1.48, v_neighbor_heat);
	vec2 active_scale = vec2(effect_scale.x * connect_w, effect_scale.y);
	// Smoothly collapse into a wide surface fire pad when viewed from directly above
	v_view_scale = mix(active_scale, vec2(active_scale.x * 1.05), top_down);

	float tip = clamp(1.0 - UV.y, 0.0, 1.0); // QuadMesh UV.y=1 at bottom, 0 at top
	float tip2 = tip * tip;
	float lean_mul = (is_side ? 0.25 : 1.0) * (1.0 - top_down * 0.8);
	vec2 push_w = (wdir * ((0.12 + v_gust * 0.88) * wind_lean_strength) + draft_w * draft_push_strength) * lean_mul;
	float push_x = dot(push_w, MAIN_CAM_INV_VIEW_MATRIX[0].xz);

	vec2 local_xy = VERTEX.xy * v_view_scale;
	// Seat the quad slightly below the block top surface so the flame always grows
	// directly out of the ground (proximity fade keeps the intersection crisp).
	float base_lift = mix(active_scale.y * 0.5 - 0.14, 0.04, top_down);
	local_xy.y += base_lift;
	local_xy.x += push_x * tip2;
	VERTEX.xy = local_xy;
}


void fragment() {
	float t = (step_fps > 0.5) ? (floor(TIME * step_fps) / step_fps) : TIME;
	float top_down = abs(v_cam_dir.y);

	// Fixed 1/16 m pixel-art UV snapping
	vec2 pixels = max(pixel_scale * v_view_scale, vec2(4.0));
	vec2 uv_up = vec2(UV.x, 1.0 - UV.y); // 0.0 at bottom ground edge, 1.0 at top tip
	vec2 snapped_uv = (floor(uv_up * pixels) + 0.5) / pixels;

	float tip = snapped_uv.y;
	// Tip-weighted horizontal sine sway on snapped UVs (ground base stays pinned!)
	float sway = sin(tip * wave_frequency - t * wave_speed + v_phase * 6.283)
		* 0.14 * wave_strength * (tip * tip) * (1.0 - top_down * 0.75);
	float sx = clamp(snapped_uv.x + sway, 0.0, 1.0);
	float dx = abs(sx - 0.5) * 2.0; // 0.0 at center, 1.0 at left/right edge

	// Orbit-aware noise sampling: wraps seamlessly around the burning block as you orbit
	float view_offset = atan(v_cam_dir.x, v_cam_dir.z) / PI;
	vec2 noise_uv = vec2(
		sx * noise_scale.x * 1.45 + view_offset + v_phase * 3.17,
		tip * noise_scale.y * 1.35 - noise_scroll.y * t + v_phase * 1.73
	);
	float n = texture(noise_texture, noise_uv).r;
	n = pow(clamp(n, 0.0, 1.0), noise_shape);

	float open_amount = clamp(
		mix(0.28, 0.94, smoothstep(0.14, 0.88, v_intensity))
		+ v_neighbor_heat * 0.24
		+ v_gust * 0.08,
		0.22,
		1.0
	);

	// Smooth blend between side/3-quarter grounded flame and overhead fire pad
	// (no hard pop when orbiting past a pitch threshold).
	float td_blend = smoothstep(0.42, 0.88, top_down);

	// 1. Overhead rounded fire pad (merges smoothly with neighbors)
	vec2 p = snapped_uv * 2.0 - 1.0;
	float rad = mix(length(p), max(abs(p.x), abs(p.y)), 0.30 + v_neighbor_heat * 0.35);
	float pad = (1.0 - smoothstep(0.10, 1.02, rad)) * 1.35;
	float value_top = clamp((pad - (1.0 - n) * 0.72) - (1.0 - open_amount) * 0.85, 0.0, 1.0);
	float core_top = pow(clamp(1.0 - rad, 0.0, 1.0), 2.5);

	// 2. Side/3-quarter grounded flame envelope.
	// Bottom edge stays broad and welded to y=0; upper body tapers into tongues.
	// As fuel drops, height shrinks downward toward the ground — NEVER floats in air!
	float reach = clamp(mix(0.30, 0.96, open_amount), 0.28, 1.0);
	float rel_y = tip / max(reach, 0.01);

	// Relax side taper as neighbors burn, while feathering the extreme outer edge
	// so overlapping additive billboards weld together without vertical seams.
	float edge_feather = 1.0 - smoothstep(0.76, 1.0, dx);
	float edge_base = mix(0.92, 1.0, v_neighbor_heat);
	float taper = mix(edge_base, 0.24, pow(clamp(rel_y, 0.0, 1.0), 0.82));
	float side_mask = (1.0 - smoothstep(taper * mix(0.42, 0.68, v_neighbor_heat), taper, dx)) * edge_feather;

	// Ground seat: bright, solid base glued to the block surface even for small fires
	float ground_seat = (1.0 - smoothstep(0.0, 0.26 * reach + 0.08, tip)) * side_mask * 0.82;
	float vert_mask = 1.0 - smoothstep(0.0, 1.0, rel_y);

	// Stronger noise erosion higher up so the base stays grounded and tips break apart
	float erode = mix(0.16, 0.95, pow(clamp(rel_y, 0.0, 1.0), 0.70));
	float value_side = clamp((side_mask * vert_mask * 1.15 + ground_seat) - (1.0 - n) * erode, 0.0, 1.0);

	// Hottest core sits right at the grounded base center
	float base_y = clamp(1.0 - tip * 1.85, 0.0, 1.0);
	float core_side = pow(base_y * (1.0 - dx * 0.85), 2.6);

	float value = mix(value_side, value_top, td_blend);
	float core_mask = mix(core_side, core_top, td_blend);

	// Crisp 4-step quantized alpha silhouette
	float alpha = floor(value * 4.0) / 3.0;
	if (alpha <= 0.01) {
		discard;
	}

	// 4-step quantized proximity fade where fire meets walls/floors
	float raw_depth = textureLod(depth_texture, SCREEN_UV, 0.0).r;
	vec4 scene_view = INV_PROJECTION_MATRIX * vec4(SCREEN_UV * 2.0 - 1.0, raw_depth, 1.0);
	scene_view.xyz /= scene_view.w;
	float depth_diff = max(-scene_view.z - (-VERTEX.z), 0.0);
	float prox = clamp(
		floor(smoothstep(0.0, max(proximity_fade_distance, 0.01), depth_diff) * 4.0) / 3.0,
		0.0,
		1.0
	);
	alpha *= prox;
	if (alpha <= 0.01) {
		discard;
	}

	// 3-color ramp + incandescent grounded core boost
	float horiz_weight = max(1.0 - top_down * 0.35, 0.0);
	vec3 col = mix(secondary_color, primary_color, value * horiz_weight);
	col = mix(col, tertiary_color, smoothstep(0.28, 0.92, tip) * (1.0 - top_down * 0.65));

	float e = mix(emission, core_emission, core_mask) * (1.0 + v_gust * 0.14 + v_neighbor_heat * 0.12);

	ALBEDO = col * e;
	ALPHA = clamp(alpha, 0.0, 1.0);
}
