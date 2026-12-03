shader_type spatial;
render_mode cull_back, unshaded;

void fragment() {
	ALBEDO = COLOR.rgb;
	EMISSION = COLOR.rgb * COLOR.a * 1.15;
}
