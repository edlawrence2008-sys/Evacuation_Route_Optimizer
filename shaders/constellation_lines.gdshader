shader_type spatial;
render_mode unshaded, cull_disabled, depth_draw_never, blend_add,
	shadows_disabled, fog_disabled;

// Subtle IAU constellation stick-figure lines (single PRIMITIVE_LINES draw call).

uniform vec4 u_line_color : source_color = vec4(0.55, 0.72, 0.98, 1.0);
uniform float u_line_alpha : hint_range(0.0, 1.0) = 0.0;

varying float v_world_y;

void vertex() {
	vec3 world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	v_world_y = world_pos.y - CAMERA_POSITION_WORLD.y;
}

void fragment() {
	float hor_fade = smoothstep(8.0, 95.0, v_world_y);
	float a = u_line_alpha * hor_fade;
	if (a <= 0.002) {
		discard;
	}
	ALBEDO = u_line_color.rgb * a;
	ALPHA = a;
}
