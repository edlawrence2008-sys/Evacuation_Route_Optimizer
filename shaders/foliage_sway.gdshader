shader_type spatial;
render_mode blend_mix, depth_draw_opaque, depth_prepass_alpha, cull_disabled, diffuse_burley, specular_disabled;

// HL2-style foliage sway. The phase is derived from the plant's world origin,
// so every card in one plant shares the same motion and all plants using the
// same texture can share one material (no per-instance material creation).

uniform sampler2D albedo_tex : source_color, filter_nearest, repeat_disable;
uniform bool use_normal_map = false;
uniform sampler2D normal_tex : hint_normal, filter_nearest;
uniform float normal_strength : hint_range(0.0, 2.0, 0.05) = 1.0;
uniform float sway_height = 1.0;
uniform float sway_strength = 0.035;
// Flip the view-space normal on back faces. Enabled only for grass materials;
// other foliage keeps the default lighting.
uniform bool flip_backface_normals = false;
// Grass-only stable lighting: use a world-up normal and view direction so the
// brightness depends on the sun, not on which crossed card faces the camera.
uniform bool stable_grass_shading = false;
// Blend between the card normal and world-up. Fully up is stable but flat;
// 0.75 keeps light from flipping between crossed cards while preserving shape.
uniform float normal_up_bias : hint_range(0.0, 1.0, 0.01) = 0.75;
// World-space macro/micro tint variation for green foliage.
uniform float tint_strength : hint_range(0.0, 1.0, 0.01) = 0.45;
uniform float tint_scale : hint_range(0.005, 0.5, 0.005) = 0.06;
uniform vec3 tint_warm : source_color = vec3(1.14, 1.08, 0.80);
uniform vec3 tint_cool : source_color = vec3(0.82, 0.98, 1.08);
// Coherent gust wave over world XZ, dominating over subtle per-card flutter.
uniform vec2 wind_direction = vec2(1.0, 0.35);
uniform float gust_strength : hint_range(0.0, 8.0, 0.05) = 3.2;
uniform float gust_scale : hint_range(0.001, 0.5, 0.001) = 0.045;
uniform float gust_speed : hint_range(0.0, 5.0, 0.01) = 0.55;
// Small additive lift in light() so shaded foliage stays readable by day and dark at night.
uniform float ambient_lift : hint_range(0.0, 1.0, 0.01) = 0.18;
uniform vec4 ambient_lift_tint : source_color = vec4(0.55, 0.70, 0.55, 1.0);
// Player & NPC interaction: grass parts radially around player_world_pos and nearest NPCs.
global uniform vec3 player_world_pos;
global uniform vec3 npc_push_pos_0;
global uniform vec3 npc_push_pos_1;
global uniform vec3 npc_push_pos_2;
global uniform vec3 npc_push_pos_3;
uniform float player_push_radius : hint_range(0.1, 4.0, 0.05) = 1.2;
uniform float player_push_strength : hint_range(0.0, 2.0, 0.05) = 0.45;

// Green-masked subsurface scattering for foliage. Only pixels where green is
// the dominant albedo channel receive the extra translucency term.
uniform float sss_strength : hint_range(0.0, 2.0, 0.01) = 0.65;
uniform float sss_sigma : hint_range(0.0, 1.0, 0.01) = 0.5;
uniform float sss_power : hint_range(0.0, 100.0, 0.25) = 5.0;
uniform float sss_scale : hint_range(0.0, 50.0, 0.1) = 3.3;
uniform float sss_attenuation_influence : hint_range(0.0, 1.0, 0.01) = 1.0;
uniform float sss_albedo_influence : hint_range(0.0, 1.0, 0.01) = 0.7;
uniform float sss_light_color_influence : hint_range(0.0, 1.0, 0.01) = 0.3;
uniform float sss_green_min : hint_range(-1.0, 1.0, 0.01) = 0.0;
uniform float sss_green_max : hint_range(-1.0, 1.0, 0.01) = 0.18;

float foliage_sss(vec3 n, vec3 v, vec3 l, float sigma_value) {
	l = normalize(l);
	return pow(clamp(dot((-l + n * sigma_value), v), 0.0, 1.0), sss_power);
}

float foliage_green_mask(vec3 albedo) {
	float green = albedo.g;
	float other = max(albedo.r, albedo.b);
	float dominance = (green - other) / max(green + other, 0.001);
	return smoothstep(sss_green_min, sss_green_max, dominance)
		* smoothstep(0.02, 0.15, green);
}

float world_phase(vec3 world_origin) {
	return fract(sin(dot(world_origin.xz, vec2(12.9898, 78.233))) * 43758.5453)
		* 6.2831853;
}

float foliage_hash21(vec2 p) {
	p = fract(p * vec2(123.34, 456.21));
	p += dot(p, p + 45.32);
	return fract(p.x * p.y);
}

float foliage_value_noise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	vec2 u = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
	float a = foliage_hash21(i);
	float b = foliage_hash21(i + vec2(1.0, 0.0));
	float c = foliage_hash21(i + vec2(0.0, 1.0));
	float d = foliage_hash21(i + vec2(1.0, 1.0));
	return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

varying vec2 v_world_xz;
varying float v_gust_wave;
varying float v_interact_rustle;

void vertex() {
	v_world_xz = MODEL_MATRIX[3].xz;
	float height_factor = clamp(1.0 - UV.y, 0.0, 1.0);
	height_factor = height_factor * height_factor;

	float phase = world_phase(MODEL_MATRIX[3].xyz);
	float speed = 0.85 + fract(phase * 0.15915494) * 0.4;
	float t = TIME * speed + phase;

	float bend = sin(t) * 0.22 + sin(t * 2.17 + 1.3) * 0.08;
	float sideways = cos(t * 0.73 + 0.4) * 0.14;

	// Coherent traveling gust wave: plants bow forward along wind_direction as
	// gusts sweep across world XZ, then spring back between gusts.
	vec2 wdir = normalize(wind_direction);
	vec2 wperp = vec2(-wdir.y, wdir.x);
	vec2 gust_uv = v_world_xz * gust_scale - wdir * TIME * gust_speed;
	float g_broad = foliage_value_noise(gust_uv);
	float g_detail = foliage_value_noise(gust_uv * 2.3 + vec2(7.1, 13.7));
	float gust_wave = smoothstep(0.25, 0.85, mix(g_broad, g_detail, 0.3));
	v_gust_wave = gust_wave;
	float gust_lean = gust_wave * gust_strength;

	// Only trees (sway_height > 2.2) have stiff trunks; tall grass keeps full flexibility.
	float stiffness = mix(1.0, 0.22, smoothstep(2.2, 3.6, sway_height));
	vec2 horiz = wdir * (gust_lean + bend) + wperp * sideways;
	float scale_factor = sway_height * sway_strength * height_factor * stiffness;
	vec3 world_offset = vec3(
		horiz.x * scale_factor,
		-0.18 * gust_lean * scale_factor * height_factor,
		horiz.y * scale_factor
	);

	// Player & NPC interaction: bend grass radially away from nearby characters.
	vec3 pushers[5] = vec3[5](
		player_world_pos,
		npc_push_pos_0,
		npc_push_pos_1,
		npc_push_pos_2,
		npc_push_pos_3
	);
	vec3 plant_pos = MODEL_MATRIX[3].xyz;
	v_interact_rustle = 0.0;
	for (int i = 0; i < 5; i++) {
		vec3 to_plant = plant_pos - pushers[i];
		float dist_xz = length(to_plant.xz);
		if (dist_xz < player_push_radius && abs(to_plant.y) < 2.5) {
			float proximity = smoothstep(player_push_radius, 0.0, dist_xz);
			v_interact_rustle = max(v_interact_rustle, proximity);
			float push = proximity * player_push_strength * height_factor * stiffness;
			vec2 push_dir = (dist_xz > 0.001) ? (to_plant.xz / dist_xz) : vec2(1.0, 0.0);
			world_offset.x += push_dir.x * push;
			world_offset.z += push_dir.y * push;
			world_offset.y -= push * 0.45;
		}
	}
	if (v_interact_rustle > 0.01) {
		float shake = sin(TIME * 18.0 + phase * 3.0) * 0.035 * v_interact_rustle * height_factor * stiffness;
		world_offset.x += shake;
		world_offset.z -= shake * 0.8;
	}

	// Inverse of the model basis converts the world-space bend back into each
	// card's local space, accounting for random yaw and scale.
	VERTEX += inverse(mat3(MODEL_MATRIX)) * world_offset;
}

void fragment() {
	vec4 tex = texture(albedo_tex, UV);
	float g_mask = foliage_green_mask(tex.rgb);
	if (g_mask > 0.01 && (sway_height > 1.2 || v_interact_rustle > 0.01)) {
		float flutter = sin(TIME * (6.5 + v_interact_rustle * 8.0) + UV.x * 24.0 + UV.y * 18.0 + v_world_xz.x);
		vec2 rustle_uv = vec2(flutter, cos(TIME * 5.2 + UV.y * 20.0)) * (0.005 * (0.35 + v_gust_wave + v_interact_rustle * 1.6));
		vec4 rustled = texture(albedo_tex, clamp(UV + rustle_uv * g_mask, vec2(0.001), vec2(0.999)));
		if (rustled.a >= 0.5) {
			tex = rustled;
		}
	}
	vec3 col = tex.rgb;
	if (tint_strength > 0.0) {
		float n_macro = foliage_value_noise(v_world_xz * tint_scale);
		float n_micro = foliage_value_noise(v_world_xz * (tint_scale * 3.7) + vec2(17.3, 9.1));
		float t = mix(n_macro, n_micro, 0.35);
		vec3 tint_mul = mix(tint_cool, tint_warm, t);
		col *= mix(vec3(1.0), tint_mul, tint_strength * foliage_green_mask(col));
	}
	ALBEDO = col;
	ALPHA = tex.a;
	ALPHA_SCISSOR_THRESHOLD = 0.5;
	ROUGHNESS = 1.0;
	SPECULAR = 0.0;

	if (use_normal_map) {
		NORMAL_MAP = texture(normal_tex, UV).rgb;
		NORMAL_MAP_DEPTH = normal_strength;
	}

	if (stable_grass_shading) {
		vec3 up_view = normalize((VIEW_MATRIX * vec4(0.0, 1.0, 0.0, 0.0)).xyz);
		NORMAL = normalize(mix(NORMAL, up_view, normal_up_bias));
	} else if (flip_backface_normals && !FRONT_FACING) {
		NORMAL = -NORMAL;
	}
}

void light() {
	vec3 up_view = normalize((VIEW_MATRIX * vec4(0.0, 1.0, 0.0, 0.0)).xyz);
	vec3 n = normalize(NORMAL);
	vec3 v = stable_grass_shading ? up_view : normalize(VIEW);
	vec3 l = normalize(LIGHT);
	// Bias the card normal upward so thin, vertical foliage still catches light.
	// NORMAL was already biased toward up for stable grass in fragment(); use it
	// directly here so the bias is not applied twice.
	vec3 n2 = stable_grass_shading
		? n
		: normalize(vec3(0.0, 1.0, 0.0) + 0.5 * n);
	float kd = max(dot(l, n2), 0.0);
	float ndl = max(dot(n, l), 0.0);

	float green_mask = foliage_green_mask(ALBEDO);
	float sss = foliage_sss(n, v, l, sss_sigma) * green_mask;
	float attenuation = max(
		mix(1.0, ATTENUATION, sss_attenuation_influence),
		0.001
	);
	vec3 sss_color = mix(ALBEDO, vec3(1.0), sss_light_color_influence) * LIGHT_COLOR;
	vec3 normal_diffuse = ALBEDO * ndl * LIGHT_COLOR;

	// Block directional light coming from below the horizon (underground sun
	// leaking past shadow distance) while keeping point/spot lights working.
	float light_horizon = LIGHT_IS_DIRECTIONAL
		? smoothstep(-0.02, 0.12, dot(up_view, l))
		: 1.0;

	// Green pixels get the wrap-lit SSS response + light-scaled ambient lift;
	// everything else keeps a normal Lambert response.
	vec3 green_diffuse = (sss_color * (
		0.3 + max(kd * sss_scale, sss * sss_strength * sss_scale)
	) + ALBEDO * ambient_lift_tint.rgb * ambient_lift * LIGHT_COLOR) * light_horizon;
	DIFFUSE_LIGHT += mix(normal_diffuse, green_diffuse, green_mask) * attenuation;
}
