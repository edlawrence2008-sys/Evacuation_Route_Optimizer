shader_type spatial;
render_mode unshaded, cull_disabled, depth_draw_never, blend_add,
	shadows_disabled, fog_disabled;

// Crisp IRL naked-eye star quad shader (MultiMeshInstance3D, 1 draw call).
// INSTANCE_CUSTOM encodes:
//   x = normalized magnitude tier [0..1] (1.0 = brightest hero star)
//   y = random twinkle phase [0..1]
//   z = hero cross flag (1.0 for mag < 1.8, 0.0 otherwise)
//   w = apparent intensity multiplier
// COLOR.rgb carries linear star tint from B-V color index.

uniform float u_star_alpha : hint_range(0.0, 4.0) = 1.0;

varying vec4 v_custom;
varying vec3 v_color;
varying float v_world_y;

void vertex() {
	// Camera-facing billboard while keeping world-space instance position
	// so stars track the real celestial rotation cleanly.
	vec3 world_origin = (MODEL_MATRIX * vec4(0.0, 0.0, 0.0, 1.0)).xyz;
	v_world_y = world_origin.y - CAMERA_POSITION_WORLD.y;
	v_custom = INSTANCE_CUSTOM;
	v_color = COLOR.rgb;

	float scale_x = length(MODEL_MATRIX[0].xyz);
	float scale_y = length(MODEL_MATRIX[1].xyz);
	vec3 right = INV_VIEW_MATRIX[0].xyz * scale_x;
	vec3 up = INV_VIEW_MATRIX[1].xyz * scale_y;
	vec3 world_pos = world_origin + right * VERTEX.x + up * VERTEX.y;
	POSITION = PROJECTION_MATRIX * VIEW_MATRIX * vec4(world_pos, 1.0);
}

void fragment() {
	// Smoothly fade stars near and below the horizon so they never clip harshly.
	float hor_fade = smoothstep(4.0, 85.0, v_world_y);
	if (hor_fade <= 0.002 || u_star_alpha <= 0.002) {
		discard;
	}

	vec2 d = abs(UV - vec2(0.5)) * 2.0;
	float is_hero = v_custom.z;
	float mag_t = v_custom.x;

	float shape;
	if (is_hero > 0.5) {
		// Crisp bright core + delicate thin cross glint for mag < 1.8 stars
		float core = step(max(d.x, d.y), 0.36);
		float ray_h = step(d.x, 0.96) * step(d.y, 0.14);
		float ray_v = step(d.y, 0.96) * step(d.x, 0.14);
		shape = max(core, max(ray_h, ray_v) * 0.62);
	} else {
		// Tight crisp pixel square/diamond dot scaled by magnitude
		float half_sz = mix(0.28, 0.52, mag_t);
		shape = step(max(d.x, d.y), half_sz);
	}

	if (shape <= 0.001) {
		discard;
	}

	// Subtle 2-state StarStruck-style twinkle
	float phase = sin(TIME * (1.1 + v_custom.y * 0.85) + v_custom.y * 62.8318);
	float twinkle = mix(0.78, 1.0, smoothstep(-0.2, 0.55, phase));

	float energy = v_custom.w * shape * twinkle * hor_fade * u_star_alpha;
	ALBEDO = v_color * energy;
	ALPHA = clamp(energy, 0.0, 1.0);
}
