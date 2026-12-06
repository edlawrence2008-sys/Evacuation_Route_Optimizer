shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_back, diffuse_burley, specular_schlick_ggx;

// BSL-inspired LOD terrain shader:
// - Warm-sun / cool-shadow ambient tint
// - Distance-based Bayer dither fade-in for smooth LOD transitions
// - Sun-tinted aerial perspective fog

uniform vec3 sun_direction = vec3(0.45, 0.78, 0.42);
uniform vec3 sun_fog_color : source_color = vec3(0.95, 0.80, 0.62);
uniform vec3 sky_fog_color : source_color = vec3(0.58, 0.74, 0.94);
uniform float fog_start = 120.0;
uniform float fog_end = 420.0;
uniform float fog_strength : hint_range(0.0, 1.0) = 0.0;
uniform float fade_start = 0.0;
uniform float fade_end = 0.0;
uniform float roughness_val : hint_range(0.0, 1.0) = 0.92;

varying vec3 v_world_pos;

float bayer4x4(vec2 pos) {
	int x = int(mod(pos.x, 4.0));
	int y = int(mod(pos.y, 4.0));
	int idx = x + y * 4;
	if (idx == 0) return 0.0 / 16.0;
	if (idx == 1) return 8.0 / 16.0;
	if (idx == 2) return 2.0 / 16.0;
	if (idx == 3) return 10.0 / 16.0;
	if (idx == 4) return 12.0 / 16.0;
	if (idx == 5) return 4.0 / 16.0;
	if (idx == 6) return 14.0 / 16.0;
	if (idx == 7) return 6.0 / 16.0;
	if (idx == 8) return 3.0 / 16.0;
	if (idx == 9) return 11.0 / 16.0;
	if (idx == 10) return 1.0 / 16.0;
	if (idx == 11) return 9.0 / 16.0;
	if (idx == 12) return 15.0 / 16.0;
	if (idx == 13) return 7.0 / 16.0;
	if (idx == 14) return 13.0 / 16.0;
	return 5.0 / 16.0;
}

void vertex() {
	v_world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	float dist = length(v_world_pos - CAMERA_POSITION_WORLD);

	if (fade_end > fade_start) {
		float fade = clamp((dist - fade_start) / (fade_end - fade_start), 0.0, 1.0);
		if (fade < bayer4x4(FRAGCOORD.xy)) {
			discard;
		}
	}

	vec3 base_col = COLOR.rgb;

	// Sun-tinted aerial perspective fog
	float fog_t = clamp((dist - fog_start) / max(1.0, fog_end - fog_start), 0.0, 1.0);
	fog_t = fog_t * fog_t * (3.0 - 2.0 * fog_t);
	vec3 view_dir = normalize(v_world_pos - CAMERA_POSITION_WORLD);
	float sun_align = pow(max(dot(view_dir, normalize(sun_direction)), 0.0), 3.0);
	vec3 fog_col = mix(sky_fog_color, sun_fog_color, sun_align * 0.75);

	ALBEDO = mix(base_col, fog_col, fog_t * fog_strength);
	ROUGHNESS = roughness_val;
	METALLIC = 0.0;
}
