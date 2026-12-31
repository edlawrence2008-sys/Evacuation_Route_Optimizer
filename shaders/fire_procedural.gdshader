shader_type spatial;

// Pixelated vFire shader (Mobile / Forward+):
// Multi-layer GPU-animated 3D particle cloud per burning face locked to exact
// 1/16 m world texels, replicating vFire's two-layer architecture + embers:
//   - Layer 0 (vFire_Base)  : Rolling ground-hugging ring puffs pulled inward
//                             toward the cell center for 3D volume from all angles.
//   - Layer 1 (vFire_Flames): Buoyant rising flame tongues with 3D turbulence,
//                             wind lean, and player/NPC air-draft push.
//   - Layer 2 (Embers)      : 1-2 texel hot pixel sparks spiraling upward.
//
// Uses `blend_mix` + HDR emissive ALBEDO (Godot equivalent of Source's
// `$additive 0` + `$addself 5`) so flames have an opaque, high-contrast body
// with a dark crimson rim in bright daylight and an incandescent core.
//
// INSTANCE_CUSTOM layout:
//   x : deterministic per-particle seed (0..1)
//   y : intensity (0.15..1.0; fuel * smooth ignition growth ramp)
//   z : neighbor_heat (0.0..1.0 from 0..4 adjacent burning blocks)
//   w : signed layer+slot: sign (+1 top, -1 side), floor(abs(w)) = 0/1/2, fract = slot

render_mode unshaded, blend_mix, depth_draw_never, cull_disabled;

global uniform vec3 player_world_pos;
global uniform vec3 npc_push_pos_0;
global uniform vec3 npc_push_pos_1;
global uniform vec3 npc_push_pos_2;
global uniform vec3 npc_push_pos_3;

uniform sampler2D depth_texture : hint_depth_texture, repeat_disable, filter_nearest;
uniform sampler2D noise_texture : repeat_enable, filter_nearest;

// 5-step quantized vFire palette (core -> yellow -> vFire orange -> deep red -> char rim)
uniform vec3 color_core : source_color = vec3(1.00, 0.96, 0.78);
uniform vec3 color_yellow : source_color = vec3(1.00, 0.78, 0.24);
uniform vec3 color_orange : source_color = vec3(0.98, 0.42, 0.08);
uniform vec3 color_red : source_color = vec3(0.72, 0.14, 0.03);
uniform vec3 color_char : source_color = vec3(0.28, 0.06, 0.02);

uniform float emission : hint_range(0.5, 4.0) = 1.75;
uniform float core_emission : hint_range(0.5, 6.0) = 3.10;
uniform float pixel_density : hint_range(4.0, 32.0) = 16.0; // exact 1/16 m world texels
uniform float step_fps : hint_range(0.0, 60.0) = 14.0;
uniform float proximity_fade_distance : hint_range(0.0, 1.0) = 0.12;

uniform vec2 wind_direction = vec2(1.0, 0.35);
uniform float gust_scale = 0.045;
uniform float gust_speed = 0.55;
uniform float wind_lean_strength : hint_range(0.0, 1.5) = 0.36;
uniform float draft_push_radius : hint_range(0.5, 4.0) = 2.0;
uniform float draft_push_strength : hint_range(0.0, 1.5) = 0.48;

varying vec2 v_quad_size;
varying float v_age;
varying float v_layer;
varying float v_seed;
varying float v_cycle_hash;
varying float v_intensity;
varying float v_brightness;
varying float v_roll;
varying float v_flip;


float hash11(float p) {
	p = fract(p * 0.1031);
	p *= p + 33.33;
	p *= p + p;
	return fract(p);
}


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
	float seed = INSTANCE_CUSTOM.x;
	float intensity = clamp(INSTANCE_CUSTOM.y, 0.15, 1.0);
	float neighbor_heat = clamp(INSTANCE_CUSTOM.z, 0.0, 1.0);
	bool is_side = INSTANCE_CUSTOM.w < 0.0;
	float aw = abs(INSTANCE_CUSTOM.w);
	float layer = floor(aw + 0.0001);
	float slot = fract(aw);

	float t = (step_fps > 0.5) ? (floor(TIME * step_fps) / step_fps) : TIME;

	// Distinct lifetime rates per layer (matching vFire_Base ~1.0s, vFire_Flames ~0.85s, Embers ~1.35s)
	float rate = (layer < 0.5) ? 1.05 : ((layer < 1.5) ? 1.18 : 0.74);
	float life_phase = t * rate + seed * 7.0;
	float age = fract(life_phase);
	float cycle = floor(life_phase);

	// Fresh per-cycle randoms so puffs never look like a static loop
	float h0 = hash12(vec2(seed * 97.3, cycle * 1.37 + 0.11));
	float h1 = hash12(vec2(seed * 53.7, cycle * 2.13 + 0.43));
	float h2 = hash12(vec2(seed * 31.1, cycle * 3.71 + 0.79));
	float h3 = hash12(vec2(seed * 71.9, cycle * 5.09 + 0.29));
	float h4 = hash12(vec2(seed * 19.7, cycle * 7.31 + 0.61));

	vec3 inst_origin = MODEL_MATRIX[3].xyz;
	vec2 wdir = normalize(wind_direction + vec2(0.0001, 0.0));
	vec2 g_uv = inst_origin.xz * gust_scale - wdir * TIME * gust_speed;
	float gust = smoothstep(0.20, 0.88, mix(gust_noise(g_uv), gust_noise(g_uv * 2.3 + vec2(7.1, 13.7)), 0.3));

	vec2 draft_w = entity_draft_xz(inst_origin, player_world_pos, draft_push_radius) * 1.15;
	draft_w += entity_draft_xz(inst_origin, npc_push_pos_0, draft_push_radius);
	draft_w += entity_draft_xz(inst_origin, npc_push_pos_1, draft_push_radius);
	draft_w += entity_draft_xz(inst_origin, npc_push_pos_2, draft_push_radius);
	draft_w += entity_draft_xz(inst_origin, npc_push_pos_3, draft_push_radius);
	vec2 wind_push = wdir * ((0.18 + gust * 0.82) * wind_lean_strength) + draft_w * draft_push_strength;

	vec3 offset = vec3(0.0);
	vec2 qsize = vec2(0.5);
	float roll = 0.0;

	if (layer < 0.5) {
		// Layer 0: vFire_Base — ring of rolling ground-hugging puffs pulled inward
		float ring_ang = slot * 6.2831853 + (h0 - 0.5) * 1.15;
		float ring_rad = mix(0.18, 0.44, h1) * mix(0.85, 1.32, neighbor_heat) * mix(0.65, 1.05, intensity);
		if (is_side) {
			ring_rad *= 0.58;
		}
		// Pull inward toward cell center over lifetime (vFire Pull towards control point)
		float pulled_rad = ring_rad * mix(1.0, 0.26, age * age);
		offset.x = cos(ring_ang) * pulled_rad;
		offset.z = sin(ring_ang) * pulled_rad;
		offset.y = 0.04 + age * (0.24 + 0.16 * intensity) * (is_side ? 0.80 : 1.0);
		offset.xz += wind_push * (age * 0.18);

		float life_scale = smoothstep(0.0, 0.16, age) * mix(1.0, 0.55, smoothstep(0.62, 1.0, age));
		float base_diam = mix(0.44, 0.72, h2) * mix(0.62, 1.12, intensity) * mix(1.0, 1.24, neighbor_heat);
		qsize = vec2(base_diam) * max(life_scale, 0.25);
		roll = (h3 - 0.5) * 6.2831853 + age * (h4 - 0.5) * 1.6;
	} else if (layer < 1.5) {
		// Layer 1: vFire_Flames — buoyant rising licking tongues with 3D turbulence
		float ang = slot * 6.2831853 + (h0 - 0.5) * 1.4;
		float spawn_r = mix(0.03, 0.22, h1) * mix(1.0, 1.35, neighbor_heat) * (is_side ? 0.55 : 1.0);
		float reach = mix(0.50, 1.35, intensity) * mix(1.0, 1.26, neighbor_heat) * (is_side ? 0.82 : 1.0);

		float curl_x = sin(age * 6.5 + h2 * 6.2831853) * 0.12 * age;
		float curl_z = cos(age * 5.8 + h3 * 6.2831853) * 0.12 * age;
		offset.x = cos(ang) * spawn_r + curl_x;
		offset.z = sin(ang) * spawn_r + curl_z;
		offset.y = 0.10 + (age * 0.30 + age * age * 0.96) * reach;
		offset.xz += wind_push * (age * age * (is_side ? 0.45 : 1.0));

		float life_scale = smoothstep(0.0, 0.15, age) * mix(1.0, 0.48, smoothstep(0.52, 1.0, age));
		float w = mix(0.36, 0.56, h2) * mix(0.62, 1.12, intensity) * mix(1.0, 1.18, neighbor_heat);
		float h = mix(0.50, 0.92, h3) * mix(0.58, 1.15, intensity) * mix(1.0, 1.22, neighbor_heat);
		qsize = vec2(w, h) * max(life_scale, 0.25);
		roll = (h4 - 0.5) * 0.65; // slight tilt (-40..+40 deg like vFire_Flames)
	} else {
		// Layer 2: Rising 1/16 m pixel embers
		float ang = h0 * 6.2831853;
		float spawn_r = mix(0.05, 0.36, h1);
		float spiral = age * 7.5 + h2 * 6.2831853;
		float spiral_r = 0.08 + 0.16 * age;
		offset.x = cos(ang) * spawn_r + cos(spiral) * spiral_r;
		offset.z = sin(ang) * spawn_r + sin(spiral) * spiral_r;
		offset.y = 0.18 + age * mix(1.35, 2.35, h3) * mix(0.65, 1.15, intensity);
		offset.xz += wind_push * (age * 1.45);

		// 2x2 texels (0.125 m) shrinking to 1x1 texel (0.0625 m) as it cools
		float ember_m = (age < 0.55) ? (2.0 / pixel_density) : (1.0 / pixel_density);
		qsize = vec2(ember_m);
		roll = 0.0;
	}

	vec3 world_pos = inst_origin + offset;

	// Camera-facing billboard anchored at particle world_pos
	mat4 bill = mat4(
		MAIN_CAM_INV_VIEW_MATRIX[0],
		MAIN_CAM_INV_VIEW_MATRIX[1],
		MAIN_CAM_INV_VIEW_MATRIX[2],
		vec4(world_pos, 1.0)
	);
	MODELVIEW_MATRIX = VIEW_MATRIX * bill;
	MODELVIEW_NORMAL_MATRIX = mat3(MODELVIEW_MATRIX);

	v_quad_size = qsize;
	v_age = age;
	v_layer = layer;
	v_seed = seed;
	v_cycle_hash = h0;
	v_intensity = intensity;
	// vFire Color Random (100..255) -> per-particle brightness variation for 3D depth
	v_brightness = mix(0.62, 1.0, h4);
	v_roll = roll;
	v_flip = (h1 > 0.5) ? -1.0 : 1.0;

	VERTEX.xy = VERTEX.xy * qsize;
}


vec3 quantize_fire_palette(float heat) {
	if (heat > 0.80) {
		return color_core;
	} else if (heat > 0.58) {
		return color_yellow;
	} else if (heat > 0.36) {
		return color_orange;
	} else if (heat > 0.16) {
		return color_red;
	}
	return color_char;
}


void fragment() {
	float t = (step_fps > 0.5) ? (floor(TIME * step_fps) / step_fps) : TIME;

	// Exact 1/16 m world texel grid on every billboard
	vec2 texel_grid = max(round(v_quad_size * pixel_density), vec2(1.0));
	vec2 uv_up = vec2(UV.x, 1.0 - UV.y); // 0 at bottom, 1 at top
	vec2 snapped_uv = (floor(uv_up * texel_grid) + 0.5) / texel_grid;

	// Layer 2: Rising pixel ember — crisp 1-2 texel incandescent spark
	if (v_layer > 1.5) {
		float flicker = step(0.18, hash12(vec2(v_seed * 41.0 + v_cycle_hash * 17.0, floor(t * 14.0))));
		if (v_age > 0.94 || flicker < 0.5) {
			discard;
		}
		float ember_heat = clamp(1.0 - v_age * 0.92, 0.08, 1.0);
		vec3 ecol = quantize_fire_palette(ember_heat);
		float e = mix(emission, core_emission, ember_heat) * 1.15;
		ALBEDO = ecol * e;
		ALPHA = 1.0;
	} else {
		// Center-relative coordinates with optional flip and roll
		vec2 p = snapped_uv * 2.0 - 1.0;
		p.x *= v_flip;

		float c = cos(v_roll);
		float s = sin(v_roll);
		vec2 rp = vec2(p.x * c - p.y * s, p.x * s + p.y * c);

		float shape = 0.0;
		float heat = 0.0;

		if (v_layer < 0.5) {
			// Layer 0: Base puff — round churning pixel cloud that blooms then erodes
			float r = length(rp);
			vec2 n_uv = rp * 0.42 + vec2(v_seed * 3.7 + v_cycle_hash * 5.1, -t * 0.42 + v_age * 0.55);
			float n1 = texture(noise_texture, n_uv).r;
			float n2 = texture(noise_texture, n_uv * 2.1 + vec2(0.37, -t * 0.35)).r;
			float n = n1 * 0.65 + n2 * 0.35;

			float radius_mask = 1.0 - smoothstep(0.18, 0.98, r);
			// Soft fade-in at birth, organic noise erosion as puff ages
			float age_erode = mix(0.20, 0.88, smoothstep(0.10, 1.0, v_age));
			float birth_boost = smoothstep(0.0, 0.14, v_age);
			shape = (radius_mask * 1.28 * birth_boost) - (1.0 - n) * age_erode;

			// Hot yellow-white core in young base puffs, cooling to vFire orange/red
			float core = clamp(1.0 - r * 1.05, 0.0, 1.0);
			heat = clamp(core * 0.85 + shape * 0.45 - v_age * 0.42, 0.0, 1.0);
		} else {
			// Layer 1: Rising flame tongue — broad base tapering into sharp licking tips
			float y_norm = clamp((rp.y + 1.0) * 0.5, 0.0, 1.0); // 0 bottom, 1 tip
			float wobble = sin(y_norm * 5.5 - t * 6.0 + v_seed * 6.2831853) * 0.18 * y_norm;
			float dx = abs(rp.x + wobble);

			// Teardrop / flame-tongue width envelope
			float base_round = smoothstep(0.0, 0.22, y_norm);
			float taper = mix(0.92, 0.12, pow(y_norm, 0.78)) * base_round;
			float body = 1.0 - smoothstep(taper * 0.25, max(taper, 0.02), dx);
			float vert = 1.0 - smoothstep(0.65, 1.0, y_norm);

			vec2 n_uv = vec2(
				(rp.x + wobble) * 0.48 + v_seed * 4.3 + v_cycle_hash * 3.1,
				y_norm * 0.72 - t * 0.65 - v_age * 0.40
			);
			float n1 = texture(noise_texture, n_uv).r;
			float n2 = texture(noise_texture, n_uv * 2.0 + vec2(0.53, -t * 0.50)).r;
			float n = n1 * 0.62 + n2 * 0.38;

			// Stronger erosion near the tip and as the tongue ages -> detached pixel licks!
			float erode = mix(0.18, 0.96, clamp(y_norm * 0.65 + v_age * 0.55, 0.0, 1.0));
			float birth_boost = smoothstep(0.0, 0.12, v_age);
			shape = (body * vert * 1.32 * birth_boost) - (1.0 - n) * erode;

			// Cool from yellow-white bottom/birth to vFire orange -> red -> char tip
			heat = clamp((1.0 - y_norm * 0.72) * 0.75 + shape * 0.45 - v_age * 0.48, 0.0, 1.0);
		}

		// Hard pixel-art silhouette (1-texel semi-solid rim, solid opaque core)
		if (shape <= 0.06) {
			discard;
		}
		float alpha = (shape > 0.16) ? 1.0 : 0.72;

		// Soft quantized proximity fade where puffs intersect solid voxel faces
		float raw_depth = textureLod(depth_texture, SCREEN_UV, 0.0).r;
		vec4 scene_view = INV_PROJECTION_MATRIX * vec4(SCREEN_UV * 2.0 - 1.0, raw_depth, 1.0);
		scene_view.xyz /= scene_view.w;
		float depth_diff = max(-scene_view.z - (-VERTEX.z), 0.0);
		float prox = clamp(smoothstep(0.0, max(proximity_fade_distance, 0.01), depth_diff), 0.0, 1.0);
		if (prox < 0.25) {
			discard;
		}

		// Apply per-particle brightness tint (vFire Color Random) before palette quantization
		float final_heat = clamp(heat * v_brightness * mix(0.82, 1.08, v_intensity), 0.0, 1.0);
		vec3 col = quantize_fire_palette(final_heat);

		// HDR self-glow (`$addself` equivalent): hottest core pixels glow brightest,
		// dark crimson outer rim stays unboosted for crisp daylight contrast.
		float e = mix(1.05, mix(emission, core_emission, smoothstep(0.55, 0.95, final_heat)), smoothstep(0.14, 0.42, final_heat));
		ALBEDO = col * e;
		ALPHA = alpha;
	}
}
