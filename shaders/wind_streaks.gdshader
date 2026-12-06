shader_type spatial;
render_mode blend_mix, depth_draw_never, cull_disabled, specular_disabled;

// ARTShade-inspired stylized 3D wind lines (Mobile-friendly).
// Gentle single-arc curve, smooth tapered ends, soft parabolic edge falloff,
// delicate internal multi-strand wind streaks, and linear tail fade.

uniform vec3 core_color : source_color = vec3(0.95, 0.97, 1.00);
uniform vec3 sky_tint_color : source_color = vec3(0.68, 0.82, 0.96);
uniform vec3 night_tint_color : source_color = vec3(0.16, 0.24, 0.36);
uniform float streak_alpha : hint_range(0.0, 1.0) = 0.42;
uniform vec2 wind_direction = vec2(1.0, 0.35);
uniform float gust_scale = 0.045;
uniform float gust_speed = 0.55;
uniform float ribbon_length = 8.5;
uniform float curve_strength = 0.48;
uniform float trail_length : hint_range(0.1, 0.95) = 0.45;
global uniform vec3 player_world_pos;
uniform vec3 wrap_box_size = vec3(64.0, 14.0, 64.0);

varying float v_gust;
varying float v_head;
varying float v_tail;
varying float v_edge_fade;
varying float v_seed;

float wind_hash21(vec2 p) {
	p = fract(p * vec2(123.34, 456.21));
	p += dot(p, p + 45.32);
	return fract(p.x * p.y);
}

float wind_value_noise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	vec2 u = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
	float a = wind_hash21(i);
	float b = wind_hash21(i + vec2(1.0, 0.0));
	float c = wind_hash21(i + vec2(0.0, 1.0));
	float d = wind_hash21(i + vec2(1.0, 1.0));
	return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

void vertex() {
	float seed = INSTANCE_CUSTOM.r;
	v_seed = seed;
	float curve_sign = (INSTANCE_CUSTOM.g > 0.5) ? 1.0 : -1.0;

	float len = ribbon_length * (0.85 + seed * 0.35);
	float cycle_len = 2.6 + seed * 1.8;
	float t = TIME + seed * 100.0;
	float life = mod(t, cycle_len) / cycle_len;

	// ARTShade-style traveling head & trailing fade window
	v_head = life * (1.0 + trail_length);
	v_tail = v_head - trail_length;

	// Gentle single-arc curve along u in [0, 1] (like ARTShade wind_lines.glsl)
	float u = UV.x;
	float x_pos = (u - 0.5) * len;
	float arc = sin(u * 3.14159265) * curve_strength * (0.5 + seed * 0.5) * curve_sign;
	float y_pos = arc;
	float z_pos = sin(u * 3.14159265) * (curve_strength * 0.25) * -curve_sign;

	VERTEX = vec3(x_pos, y_pos + VERTEX.y, z_pos);

	// Seamless per-ribbon world-space wrapping around player_world_pos
	vec3 inst_origin = MODEL_MATRIX[3].xyz;
	vec3 half_box = wrap_box_size * 0.5;
	vec3 rel = mod(inst_origin - player_world_pos + half_box, wrap_box_size) - half_box;
	vec3 wrap_delta = (player_world_pos + rel) - inst_origin;
	VERTEX += inverse(mat3(MODEL_MATRIX)) * wrap_delta;

	vec3 edge_norm = abs(rel) / half_box;
	float max_edge = max(max(edge_norm.x, edge_norm.z), edge_norm.y);
	v_edge_fade = smoothstep(1.0, 0.72, max_edge);

	// Sync visibility with foliage_sway.gdshader's traveling gust field
	vec3 world_pos = player_world_pos + rel + (mat3(MODEL_MATRIX) * vec3(x_pos, y_pos, z_pos));
	vec2 wdir = normalize(wind_direction);
	vec2 gust_uv = world_pos.xz * gust_scale - wdir * TIME * gust_speed;
	float g_broad = wind_value_noise(gust_uv);
	float g_detail = wind_value_noise(gust_uv * 2.3 + vec2(7.1, 13.7));
	v_gust = smoothstep(0.25, 0.85, mix(g_broad, g_detail, 0.3));
}

void fragment() {
	float v_norm = UV.x;
	float dist_to_head = v_head - v_norm;
	if (dist_to_head < 0.0 || dist_to_head > trail_length) {
		discard;
	}

	// ARTShade smooth end taper + parabolic cross-section softness
	float end_taper = smoothstep(0.0, 0.12, v_norm) * smoothstep(1.0, 0.88, v_norm);
	float half_w = max(end_taper * 0.5, 0.001);
	float u_center = (UV.y - 0.5);
	float abs_u = abs(u_center);
	if (abs_u > half_w) {
		discard;
	}

	float tail_fade = 1.0 - (dist_to_head / max(trail_length, 0.001));
	float head_soft = smoothstep(0.0, 0.08, dist_to_head / max(trail_length, 0.001));
	float edge_softness = 1.0 - pow(abs_u / half_w, 2.0);

	// Delicate internal multi-strand wind fibers (matches ARTShade wind_lines.glsl)
	float strands = sin(u_center * 26.0 + v_seed * 20.0) * 0.5 + 0.5;
	float strand_mask = smoothstep(0.3, 0.7, strands);

	float gust_mod = 0.55 + 0.45 * v_gust;
	float final_alpha = edge_softness * tail_fade * head_soft * (0.4 + 0.6 * strand_mask) * gust_mod * v_edge_fade * streak_alpha;
	if (final_alpha < 0.01) {
		discard;
	}

	ALBEDO = mix(sky_tint_color, core_color, edge_softness * (0.5 + 0.5 * strand_mask));
	ROUGHNESS = 1.0;
	ALPHA = clamp(final_alpha, 0.0, 1.0);
}

void light() {
	vec3 up_view = normalize((VIEW_MATRIX * vec4(0.0, 1.0, 0.0, 0.0)).xyz);
	float sun_up = LIGHT_IS_DIRECTIONAL
		? smoothstep(-0.02, 0.15, dot(up_view, normalize(LIGHT)))
		: 1.0;
	DIFFUSE_LIGHT += ALBEDO * LIGHT_COLOR * (0.95 * sun_up) * ATTENUATION;
	if (LIGHT_IS_DIRECTIONAL) {
		DIFFUSE_LIGHT += night_tint_color * (1.0 - sun_up) * 0.10;
	}
}
