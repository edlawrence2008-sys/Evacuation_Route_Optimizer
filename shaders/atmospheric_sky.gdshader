shader_type sky;

// BSL-inspired atmospheric sky:
// - Cool zenith, warm horizon, Mie-like sun glow

uniform vec3 zenith_color : source_color = vec3(0.24, 0.48, 0.85);
uniform vec3 horizon_color : source_color = vec3(0.68, 0.82, 0.96);
uniform vec3 ground_color : source_color = vec3(0.28, 0.34, 0.42);
uniform vec3 sun_glow_color : source_color = vec3(1.0, 0.85, 0.62);
uniform float sun_glow_power = 12.0;

void sky() {
	float y = EYEDIR.y;
	vec3 col = mix(horizon_color, zenith_color, pow(clamp(y, 0.0, 1.0), 0.55));
	if (y < 0.0) {
		col = mix(horizon_color, ground_color, clamp(-y * 3.0, 0.0, 1.0));
	}

	if (LIGHT0_ENABLED) {
		float sun_dot = max(dot(EYEDIR, LIGHT0_DIRECTION), 0.0);
		float glow = pow(sun_dot, sun_glow_power);
		// Blend out the blue/purple sky behind the sun so dusk/dawn glow stays warm
		col = mix(col, sun_glow_color, clamp(glow * 0.78, 0.0, 0.88));
		col += sun_glow_color * glow * 0.45;
		float disc = smoothstep(0.9992, 0.9996, sun_dot);
		col += sun_glow_color * disc * 3.0;
	}

	COLOR = col;
}
