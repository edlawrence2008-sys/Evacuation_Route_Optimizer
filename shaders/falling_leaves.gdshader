shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_disabled, diffuse_burley, specular_disabled;

// Mobile-friendly ARTShade-inspired falling leaves (single-draw-call MultiMesh).
// Seamlessly wraps around player_world_pos, drifts along wind_direction,
// flutters and tumbles in 3D, and matches block texel crispness.

uniform sampler2D leaf_tex : source_color, filter_nearest, repeat_disable;
uniform vec2 wind_direction = vec2(1.0, 0.35);
uniform float wind_speed = 2.4;
uniform float fall_speed = 1.15;
uniform float flutter_amp = 0.55;
uniform vec3 wrap_box_size = vec3(48.0, 16.0, 48.0);
uniform vec3 tint_warm : source_color = vec3(1.12, 1.05, 0.80);
uniform vec3 tint_cool : source_color = vec3(0.84, 1.00, 1.04);
global uniform vec3 player_world_pos;

varying float v_seed;
varying float v_edge_fade;


mat3 rot_xyz(vec3 a) {
	vec3 c = cos(a);
	vec3 s = sin(a);
	mat3 rx = mat3(vec3(1.0, 0.0, 0.0), vec3(0.0, c.x, -s.x), vec3(0.0, s.x, c.x));
	mat3 ry = mat3(vec3(c.y, 0.0, s.y), vec3(0.0, 1.0, 0.0), vec3(-s.y, 0.0, c.y));
	mat3 rz = mat3(vec3(c.z, -s.z, 0.0), vec3(s.z, c.z, 0.0), vec3(0.0, 0.0, 1.0));
	return ry * rx * rz;
}


void vertex() {
	float seed = INSTANCE_CUSTOM.r;
	float speed_var = 0.75 + INSTANCE_CUSTOM.g * 0.55;
	v_seed = seed;

	// Intermittent visibility: each leaf only appears ~40% of the time
	float cycle_id = floor((TIME * speed_var + seed * 100.0) / 8.0);
	float active_hash = fract(sin(cycle_id * 127.1 + seed * 311.7) * 43758.5453);
	if (active_hash > 0.40) {
		v_edge_fade = 0.0;
		VERTEX = vec3(0.0);
	} else {
		vec2 wdir = normalize(wind_direction);
		vec2 wperp = vec2(-wdir.y, wdir.x);
		float t = TIME * speed_var + seed * 100.0;

		// Continuous world drift along wind + gentle fall
		vec3 base_pos = MODEL_MATRIX[3].xyz;
		vec3 drift = vec3(
			wdir.x * wind_speed * t,
			-fall_speed * t,
			wdir.y * wind_speed * t
		);
		vec3 raw_pos = base_pos + drift;

		// Seamless wrapping box around player_world_pos
		vec3 half_box = wrap_box_size * 0.5;
		vec3 box_center = player_world_pos + vec3(0.0, 4.0, 0.0);
		vec3 rel = mod(raw_pos - box_center + half_box, wrap_box_size) - half_box;

		// Organic side-to-side flutter & bob
		float sway = sin(t * 2.3 + seed * 12.0) * flutter_amp;
		float bob = cos(t * 3.1 + seed * 7.0) * (flutter_amp * 0.28);
		vec3 flutter_offset = vec3(wperp.x * sway, bob, wperp.y * sway);

		// 3D leaf tumble rotation
		vec3 spin = vec3(
			t * 2.1 + seed * 6.28,
			t * 1.6 + seed * 9.42,
			sin(t * 2.7 + seed * 4.0) * 1.1
		);
		mat3 r_mat = rot_xyz(spin);
		vec3 local_v = r_mat * VERTEX;
		NORMAL = normalize(r_mat * NORMAL);

		vec3 target_world = box_center + rel + flutter_offset;
		vec3 world_delta = target_world - base_pos;
		VERTEX = local_v + inverse(mat3(MODEL_MATRIX)) * world_delta;

		vec3 edge_norm = abs(rel) / half_box;
		float max_edge = max(max(edge_norm.x, edge_norm.z), edge_norm.y);
		v_edge_fade = smoothstep(1.0, 0.78, max_edge);
	}
}


void fragment() {
	if (v_edge_fade < 0.05) {
		discard;
	}
	vec4 tex = texture(leaf_tex, UV);
	if (tex.a < 0.5) {
		discard;
	}
	vec3 tint = mix(tint_cool, tint_warm, v_seed);
	ALBEDO = tex.rgb * tint;
	ALPHA = tex.a * v_edge_fade;
	ALPHA_SCISSOR_THRESHOLD = 0.5;
	ROUGHNESS = 0.9;
}
