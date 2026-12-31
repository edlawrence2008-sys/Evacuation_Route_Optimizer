shader_type spatial;

// Cohesive pixelated vFire shader (Mobile / Forward+).
// Renders stateful particles from VFireParticlePool locked to exact 1/16 m
// world texels using `blend_premul_alpha` (Godot's equivalent of Source's
// `$additive 0` + `$addself 5`):
//   dst.rgb = ALBEDO + dst.rgb * (1.0 - ALPHA)
//
// Design for visual cohesion:
//   - Clean, bold flame-lick silhouettes (gentle low-frequency curl, zero
//     high-frequency confetti noise) so every 1/16 m sprite reinforces one
//     unified roaring fire column.
//   - Height-coherent temperature gradient via `v_rel_height` (hot yellow-white
//     base core -> rich vFire orange body -> luminous crimson-red upper tips).
//   - Moderate ALPHA (0.14..0.48) with strong luminous ALBEDO so overlapping
//     flames smoothly fuse into a blazing core without harsh draw-order popping.
//
// Transform3D:
//   origin      : particle position (world or sublevel local)
//   basis scale : (cur_width_m, cur_height_m, 1.0)
// INSTANCE_CUSTOM:
//   x : normalized age (0..1)
//   y : normalized height above fire base (0..1)
//   z : roll angle (radians)
//   w : signed (layer + seed): sign (+1 normal, -1 flipped),
//       floor(abs(w)) = 0 Base, 1 Flame, 2 Ember; fract(abs(w)) = seed

render_mode unshaded, blend_premul_alpha, depth_draw_never, cull_disabled;

uniform sampler2D depth_texture : hint_depth_texture, repeat_disable, filter_nearest;
uniform sampler2D noise_texture : repeat_enable, filter_nearest;

// Cohesive luminous vFire palette
uniform vec3 color_core : source_color = vec3(1.00, 0.97, 0.80);   // white-yellow base core
uniform vec3 color_yellow : source_color = vec3(1.00, 0.78, 0.22); // golden inner body
uniform vec3 color_orange : source_color = vec3(1.00, 0.42, 0.07); // vFire vivid orange
uniform vec3 color_red : source_color = vec3(0.86, 0.16, 0.02);    // luminous crimson-red tips

uniform float core_emission : hint_range(1.0, 5.0) = 2.45;
uniform float body_emission : hint_range(0.6, 4.0) = 1.55;
uniform float wisp_emission : hint_range(0.4, 3.0) = 1.05;
uniform float pixel_density : hint_range(4.0, 32.0) = 16.0; // exact 1/16 m world texels
uniform float proximity_fade_distance : hint_range(0.0, 0.8) = 0.14;

varying vec2 v_quad_size;
varying float v_age;
varying float v_rel_height;
varying float v_roll;
varying float v_layer;
varying float v_seed;
varying float v_flip;


float hash12(vec2 p) {
	vec3 p3 = fract(vec3(p.xyx) * 0.1031);
	p3 += dot(p3, p3.yzx + 33.33);
	return fract((p3.x + p3.y) * p3.z);
}


void vertex() {
	float w = max(length(MODEL_MATRIX[0].xyz), 0.0625);
	float h = max(length(MODEL_MATRIX[1].xyz), 0.0625);
	vec3 world_pos = MODEL_MATRIX[3].xyz;

	mat4 bill = mat4(
		MAIN_CAM_INV_VIEW_MATRIX[0],
		MAIN_CAM_INV_VIEW_MATRIX[1],
		MAIN_CAM_INV_VIEW_MATRIX[2],
		vec4(world_pos, 1.0)
	);
	MODELVIEW_MATRIX = VIEW_MATRIX * bill;
	MODELVIEW_NORMAL_MATRIX = mat3(MODELVIEW_MATRIX);

	v_quad_size = vec2(w, h);
	v_age = clamp(INSTANCE_CUSTOM.x, 0.0, 1.0);
	v_rel_height = clamp(INSTANCE_CUSTOM.y, 0.0, 1.0);
	v_roll = INSTANCE_CUSTOM.z;
	float aw = abs(INSTANCE_CUSTOM.w);
	v_layer = floor(aw + 0.0001);
	v_seed = fract(aw);
	v_flip = (INSTANCE_CUSTOM.w < 0.0) ? -1.0 : 1.0;

	VERTEX.xy = VERTEX.xy * v_quad_size;
}


vec3 sample_vfire_palette(float heat) {
	// Smooth-stepped 4-band vFire gradient (crisp pixel readability, cohesive transitions)
	if (heat > 0.78) {
		return color_core;
	} else if (heat > 0.54) {
		return mix(color_yellow, color_core, smoothstep(0.68, 0.80, heat) * 0.35);
	} else if (heat > 0.28) {
		return mix(color_orange, color_yellow, smoothstep(0.44, 0.56, heat) * 0.35);
	}
	return mix(color_red, color_orange, smoothstep(0.18, 0.30, heat) * 0.35);
}


void fragment() {
	// Exact 1/16 m world texel snapping on every billboard
	vec2 texel_grid = max(round(v_quad_size * pixel_density), vec2(1.0));
	vec2 uv_up = vec2(UV.x, 1.0 - UV.y); // 0 bottom, 1 top
	vec2 snapped_uv = (floor(uv_up * texel_grid) + 0.5) / texel_grid;

	// Layer 2: Rising 1/16 m pixel ember spark (1x1 or 1x2 pixels)
	if (v_layer > 1.5) {
		float flicker = step(0.18, hash12(vec2(v_seed * 73.0, floor(TIME * 14.0))));
		if (v_age > 0.96 || flicker < 0.5) {
			discard;
		}
		// Collapse 1x2 ember down to a single 1x1 pixel as it cools
		if (texel_grid.y > 1.5 && v_age > 0.45) {
			if (snapped_uv.y > 0.5) {
				discard;
			}
		}
		float eheat = clamp(1.0 - v_age * 0.85, 0.10, 1.0);
		vec3 ecol = sample_vfire_palette(eheat);
		float fade = 1.0 - smoothstep(0.65, 1.0, v_age);
		ALBEDO = ecol * (2.4 * fade);
		ALPHA = 0.55 * fade;
	} else {
		vec2 p = snapped_uv * 2.0 - 1.0;
		p.x *= v_flip;

		// Gentle rotation in snapped pixel space so pixels stay axis-aligned
		float c = cos(v_roll);
		float s = sin(v_roll);
		vec2 rp = vec2(p.x * c - p.y * s, p.x * s + p.y * c);

		// Single low-frequency smooth FBM sample for organic contour (no pixel confetti!)
		vec2 seed_off = vec2(v_seed * 3.17, v_seed * 1.93);
		float density = 0.0;
		float core_focus = 0.0;

		if (v_layer < 0.5) {
			// Layer 0: vFire_Base — grounded, multi-lobed flame bed (no circular disc!)
			float y_norm = clamp((rp.y + 1.0) * 0.5, 0.0, 1.0);
			float n = texture(noise_texture, vec2(rp.x * 0.36 + seed_off.x, y_norm * 0.36 - TIME * 0.36 + seed_off.y)).r;
			// Broad flat-ish bottom seated on the surface, irregular jagged lobes along the top
			float lobe_wave = 0.5 + 0.5 * sin(rp.x * 4.4 + v_seed * 6.283 + TIME * 3.8);
			float lobe_wave2 = 0.5 + 0.5 * cos(rp.x * 7.2 - v_seed * 4.1 + TIME * 5.1);
			float top_edge = mix(0.42, 0.96, n * 0.55 + lobe_wave * 0.28 + lobe_wave2 * 0.17);
			float x_edge = 1.0 - smoothstep(0.55, 1.0, abs(rp.x) + (1.0 - n) * 0.16);
			float base_seat = smoothstep(0.0, 0.14, y_norm);
			float crown = 1.0 - smoothstep(top_edge * 0.45, max(top_edge, 0.25), y_norm);
			float fade_in = smoothstep(0.0, 0.14, v_age);
			float fade_out = 1.0 - smoothstep(0.58, 1.0, v_age);
			density = (x_edge * crown * base_seat * 1.28 - (1.0 - n) * mix(0.14, 0.42, v_age)) * fade_in * fade_out;
			core_focus = clamp((1.0 - abs(rp.x) * 0.95) * (1.0 - y_norm * 0.85), 0.0, 1.0);
		} else {
			// Layer 1: vFire_Flames — grounded tongue near base that pinches off
			// and breaks apart into cohesive trailing wisps as it rises.
			float y_norm = clamp((rp.y + 1.0) * 0.5, 0.0, 1.0); // 0 bottom, 1 tip
			float rise = clamp(v_age * 0.65 + v_rel_height * 0.55, 0.0, 1.0);

			float n = texture(noise_texture, vec2(rp.x * 0.30 + seed_off.x, y_norm * 0.45 - TIME * 0.55 + seed_off.y)).r;
			float n_break = texture(noise_texture, vec2(rp.x * 0.52 + seed_off.y, y_norm * 0.72 - TIME * 0.78 + seed_off.x)).r;

			// Smooth S-curl that whips more strongly as the flame rises
			float curl = (sin(y_norm * 4.2 - TIME * 5.2 + v_seed * 6.283) * mix(0.14, 0.26, rise) + (n - 0.5) * 0.26) * y_norm;
			float dx = abs(rp.x + curl);

			// Grounded base when young/low; as it rises, pinch and erode the thick bottom away
			float base_cut = smoothstep(0.0, mix(0.18, 0.58, rise), y_norm);
			float base_w = mix(0.84, 0.46, rise);
			float taper = mix(base_w, 0.08, pow(y_norm, 0.76)) * base_cut;
			float body = 1.0 - smoothstep(taper * 0.22, max(taper, 0.04), dx);
			float vert = 1.0 - smoothstep(mix(0.66, 0.52, rise), 1.0, y_norm);

			// Break apart into 2-3 cohesive glowing pixel wisps as the flame rises
			float breakup = smoothstep(0.16, 0.92, rise) * (1.0 - n_break) * 0.72;
			float base_erode = mix(0.14, 0.46, clamp(y_norm * 0.5 + rise * 0.5, 0.0, 1.0));

			float fade_in = smoothstep(0.0, 0.12, v_age);
			float fade_out = 1.0 - smoothstep(0.56, 1.0, v_age);
			density = (body * vert * 1.28 - (1.0 - n) * base_erode - breakup) * fade_in * fade_out;
			core_focus = clamp((1.0 - dx / max(taper, 0.1)) * (1.0 - y_norm * 0.65) * (1.0 - rise * 0.45), 0.0, 1.0);
		}

		if (density <= 0.06) {
			discard;
		}

		// Depth proximity fade against solid voxels
		float raw_depth = textureLod(depth_texture, SCREEN_UV, 0.0).r;
		vec4 scene_view = INV_PROJECTION_MATRIX * vec4(SCREEN_UV * 2.0 - 1.0, raw_depth, 1.0);
		scene_view.xyz /= scene_view.w;
		float depth_diff = max(-scene_view.z - (-VERTEX.z), 0.0);
		float prox = clamp(smoothstep(0.0, max(proximity_fade_distance, 0.01), depth_diff), 0.0, 1.0);
		if (prox <= 0.05) {
			discard;
		}

		// Height-coherent temperature: hottest at the base core, orange mid-body, red tips
		float height_heat = 1.0 - v_rel_height * 0.78;
		float heat = clamp(height_heat * 0.62 + core_focus * 0.42 + density * 0.22 - v_age * 0.24, 0.0, 1.0);
		vec3 col = sample_vfire_palette(heat);

		// Moderate ALPHA (0.14..0.48) + strong luminous ALBEDO in blend_premul_alpha:
		// overlapping flames fuse seamlessly into a blazing core with zero draw-order popping!
		float opacity = clamp(smoothstep(0.06, 0.72, density) * 0.48, 0.12, 0.48) * prox;
		float lum = mix(wisp_emission, mix(body_emission, core_emission, smoothstep(0.55, 0.92, heat)), smoothstep(0.20, 0.58, heat));
		float energy = lum * clamp(smoothstep(0.05, 0.55, density), 0.22, 1.0) * prox;

		ALBEDO = col * energy;
		ALPHA = opacity;
	}
}
