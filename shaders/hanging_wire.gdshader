shader_type spatial;
render_mode cull_disabled, unshaded;

uniform sampler2D wire_mask : filter_nearest, repeat_disable;
uniform vec3 off_color : source_color = vec3(0.42, 0.08, 0.06);
uniform vec3 on_color : source_color = vec3(1.0, 0.25, 0.12);
uniform float powered : hint_range(0.0, 1.0) = 0.0;

void fragment() {
	vec4 mask = texture(wire_mask, UV);
	if (mask.a < 0.5) {
		discard;
	}
	vec3 base_col = mix(off_color, on_color, powered) * (0.85 + 0.3 * mask.r);
	ALBEDO = base_col;
	EMISSION = on_color * powered * 1.15;
}
