shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_disabled, diffuse_burley;

// BSL-inspired waving foliage shader (wind sway in vertex shader)

uniform sampler2D albedo_tex : source_color, filter_nearest;
uniform float wind_speed = 1.6;
uniform float wind_strength = 0.08;
uniform float alpha_scissor : hint_range(0.0, 1.0) = 0.5;

void vertex() {
	vec3 world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	float height_factor = clamp(1.0 - UV.y, 0.0, 1.0);
	float phase = TIME * wind_speed + world_pos.x * 0.7 + world_pos.z * 0.5;
	VERTEX.x += sin(phase) * wind_strength * height_factor;
	VERTEX.z += cos(phase * 0.8) * (wind_strength * 0.6) * height_factor;
}

void fragment() {
	vec4 tex = texture(albedo_tex, UV);
	if (tex.a < alpha_scissor) {
		discard;
	}
	ALBEDO = tex.rgb * COLOR.rgb;
	ROUGHNESS = 0.9;
}
