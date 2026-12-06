shader_type spatial;
render_mode cull_disabled, depth_draw_opaque;

uniform sampler2D albedo_tex : source_color, filter_nearest, repeat_disable;
uniform float side_to_side = 0.018;
uniform float pivot_angle = 0.07;
uniform float wave_amp = 0.035;
uniform float wave_freq = 7.0;
uniform float twist_amp = 0.06;
uniform float mask_black = -0.15;
uniform float mask_white = 0.30;
uniform float tint_variation = 0.08;

varying float v_lane;

void vertex() {
	v_lane = INSTANCE_CUSTOM.y;
	// Continuous monotonic phase accumulated in fish_school_particles.gdshader.
	float phase = INSTANCE_CUSTOM.z * 6.2831853;
	// Head is at -Z, tail is at +Z.
	float body_mask = smoothstep(mask_black, mask_white, VERTEX.z);

	// 1. Side-to-side sway.
	VERTEX.x += cos(phase) * side_to_side;

	// 2. Yaw pivot around the body center.
	float p_ang = cos(phase) * pivot_angle;
	float pc = cos(p_ang);
	float ps = sin(p_ang);
	VERTEX.xz = vec2(
		VERTEX.x * pc - VERTEX.z * ps,
		VERTEX.x * ps + VERTEX.z * pc
	);

	// 3. Travelling wave along the spine, masked toward the tail.
	VERTEX.x += cos(phase - VERTEX.z * wave_freq) * wave_amp * body_mask;

	// 4. Tail twist around the forward axis, masked toward the tail.
	float t_ang = cos(phase) * twist_amp * body_mask;
	float tc = cos(t_ang);
	float ts = sin(t_ang);
	VERTEX.xy = vec2(
		VERTEX.x * tc - VERTEX.y * ts,
		VERTEX.x * ts + VERTEX.y * tc
	);
}

void fragment() {
	vec4 tex = texture(albedo_tex, UV);
	float tint = 1.0 + (v_lane - 0.5) * 2.0 * tint_variation;
	ALBEDO = tex.rgb * tint;
	ALPHA = tex.a;
	ALPHA_SCISSOR_THRESHOLD = 0.5;
}
