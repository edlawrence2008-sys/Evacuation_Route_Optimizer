shader_type spatial;

// Sculptural 3D-shaded 1/16 m pixelated MMod central fireball burst (`Fireball_Core`).
// Uses 3D spherical + FBM normal lighting for bold volumetric depth, hard-stepped
// quantized vFire color bands, and organic noise-erosion fade-out.
//
// Transform3D:
//   origin      : puff world position
//   basis scale : (size_m, size_m, 1.0)
// INSTANCE_CUSTOM:
//   x : normalized age (0..1)
//   y : heat factor (0..1)
//   z : roll angle (radians)
//   w : seed (0..1)

render_mode unshaded, blend_premul_alpha, depth_draw_never, cull_disabled;

uniform sampler2D depth_texture : hint_depth_texture, repeat_disable, filter_nearest;
uniform sampler2D noise_texture : repeat_enable, filter_nearest;

uniform vec3 color_flash : source_color = vec3(1.00, 0.99, 0.88);
uniform vec3 color_yellow : source_color = vec3(1.00, 0.82, 0.26);
uniform vec3 color_orange : source_color = vec3(1.00, 0.44, 0.06);
uniform vec3 color_red : source_color = vec3(0.84, 0.16, 0.02);

uniform float pixel_density : hint_range(4.0, 32.0) = 16.0;
uniform float proximity_fade_distance : hint_range(0.0, 1.0) = 0.20;

varying vec2 v_quad_size;
varying float v_age;
varying float v_heat;
varying float v_roll;
varying float v_seed;


void vertex() {
	float w = max(length(MODEL_MATRIX[0].xyz), 0.125);
	float h = max(length(MODEL_MATRIX[1].xyz), 0.125);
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
	v_heat = clamp(INSTANCE_CUSTOM.y, 0.0, 1.0);
	v_roll = INSTANCE_CUSTOM.z;
	v_seed = INSTANCE_CUSTOM.w;

	VERTEX.xy = VERTEX.xy * v_quad_size;
}


vec3 blast_palette(float t) {
	if (t > 0.74) {
		return color_flash;
	} else if (t > 0.48) {
		return color_yellow;
	} else if (t > 0.22) {
		return color_orange;
	}
	return color_red;
}


void fragment() {
	vec2 texel_grid = max(round(v_quad_size * pixel_density), vec2(2.0));
	vec2 snapped_uv = (floor(UV * texel_grid) + 0.5) / texel_grid;
	vec2 p = snapped_uv * 2.0 - 1.0;

	float c = cos(v_roll);
	float s = sin(v_roll);
	vec2 rp = vec2(p.x * c - p.y * s, p.x * s + p.y * c);

	float r = length(rp);
	if (r > 1.0) {
		discard;
	}

	vec2 n_uv = rp * 0.34 + vec2(v_seed * 5.7, v_seed * 3.1 - TIME * 0.32);
	float n1 = texture(noise_texture, n_uv).r;
	float n2 = texture(noise_texture, rp * 0.72 + vec2(v_seed * 2.3, -TIME * 0.48)).r;
	float n = n1 * 0.65 + n2 * 0.35;

	float env = 1.0 - smoothstep(0.16, 0.98, r);
	float fade_in = smoothstep(0.0, 0.06, v_age);
	float erode = smoothstep(0.22, 0.95, v_age);
	float density = (env * 1.38 * fade_in) - (1.0 - n) * mix(0.16, 0.95, erode) - erode * 0.35;

	float raw_depth = textureLod(depth_texture, SCREEN_UV, 0.0).r;
	vec4 scene_view = INV_PROJECTION_MATRIX * vec4(SCREEN_UV * 2.0 - 1.0, raw_depth, 1.0);
	scene_view.xyz /= scene_view.w;
	float depth_diff = max(-scene_view.z - (-VERTEX.z), 0.0);
	float prox = clamp(smoothstep(0.0, max(proximity_fade_distance, 0.01), depth_diff), 0.0, 1.0);

	if (density <= 0.06 || erode >= 0.98 || prox <= 0.05) {
		discard;
	}

	// Spherical 3D billowing depth on the fireball core (bright center + turbulent ridges)
	float z_hemi = sqrt(max(1.0 - dot(p, p), 0.05));
	float local_heat = clamp(z_hemi * v_heat * mix(1.25, 0.20, v_age) + (n - 0.35) * 0.45, 0.0, 1.0);
	vec3 col = blast_palette(local_heat);

	float fade = (1.0 - erode) * prox;
	float energy = mix(1.35, 3.1, local_heat) * clamp(fade * 1.35, 0.25, 1.0);
	ALBEDO = col * energy;
	ALPHA = clamp(0.88 * fade, 0.0, 0.90);
}
