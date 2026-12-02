shader_type spatial;
render_mode cull_back, diffuse_lambert, specular_disabled;

void fragment() {
	ALBEDO = COLOR.rgb;
	EMISSION = COLOR.rgb * COLOR.a * 1.35;
	ROUGHNESS = 0.7;
}
