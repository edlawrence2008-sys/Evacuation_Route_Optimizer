shader_type spatial;
render_mode blend_mix, depth_draw_never, cull_back, specular_schlick_ggx;

// BSL-inspired stylized water:
// - Dual scrolling procedural normal ripples
// - Fresnel sky reflection + deep/shallow tint

uniform vec3 shallow_color : source_color = vec3(0.14, 0.52, 0.62);
uniform vec3 deep_color : source_color = vec3(0.05, 0.22, 0.36);
uniform vec3 sky_reflect_color : source_color = vec3(0.62, 0.80, 0.98);
uniform float wave_speed = 0.6;
uniform float wave_scale = 0.35;
uniform float normal_strength = 0.18;
uniform float water_alpha : hint_range(0.0, 1.0) = 0.78;

varying vec3 v_world_pos;

float wave_height(vec2 p, float t) {
	return sin(p.x * 1.7 + t * 1.3) * 0.5 + cos(p.y * 2.1 - t * 1.1) * 0.5;
}

void vertex() {
	v_world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	VERTEX.y += wave_height(v_world_pos.xz * wave_scale, TIME * wave_speed) * 0.03;
}

void fragment() {
	vec2 p = v_world_pos.xz * wave_scale;
	float t = TIME * wave_speed;
	float h0 = wave_height(p, t);
	float hx = wave_height(p + vec2(0.05, 0.0), t);
	float hz = wave_height(p + vec2(0.0, 0.05), t);
	vec3 n = normalize(vec3((h0 - hx) * normal_strength * 10.0, 1.0, (h0 - hz) * normal_strength * 10.0));

	NORMAL = normalize((VIEW_MATRIX * vec4(n, 0.0)).xyz);

	float fresnel = pow(1.0 - clamp(dot(NORMAL, VIEW), 0.0, 1.0), 4.0);
	vec3 water_col = mix(deep_color, shallow_color, 0.5);
	ALBEDO = mix(water_col, sky_reflect_color, fresnel * 0.75);
	ROUGHNESS = 0.08;
	METALLIC = 0.05;
	ALPHA = mix(water_alpha, 0.96, fresnel);
}
