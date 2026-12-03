shader_type canvas_item;

uniform sampler2D screen_texture : hint_screen_texture, repeat_disable, filter_nearest;

uniform bool water_active = false;
uniform float water_surface_y = 0.0;
uniform vec3 cam_pos = vec3(0.0);
uniform vec3 cam_right = vec3(1.0, 0.0, 0.0);
uniform vec3 cam_up = vec3(0.0, 1.0, 0.0);
uniform vec3 cam_forward = vec3(0.0, 0.0, -1.0);
uniform float cam_fov_y = 75.0;
uniform float cam_aspect = 1.777;
uniform float cam_near = 0.05;

uniform vec4 shallow_tint : source_color = vec4(0.08, 0.42, 0.62, 0.34);
uniform vec4 deep_tint : source_color = vec4(0.02, 0.14, 0.34, 0.62);
uniform vec4 meniscus_color : source_color = vec4(0.86, 0.98, 1.0, 0.92);
uniform float meniscus_thickness = 0.0045;
uniform float distortion_strength = 0.0035;
uniform float pixel_snap = 3.0;


float hash12(vec2 p) {
	vec3 p3 = fract(vec3(p.x, p.y, p.x) * 0.1031);
	p3 += dot(p3, p3.yzx + 33.33);
	return fract((p3.x + p3.y) * p3.z);
}


void fragment() {
	if (!water_active) {
		COLOR = vec4(0.0);
	} else {
		vec2 screen_px = floor(FRAGCOORD.xy / max(pixel_snap, 1.0));
		vec2 ndc = SCREEN_UV * 2.0 - 1.0;
		float sy = (1.0 - SCREEN_UV.y) * 2.0 - 1.0;
		float half_h = tan(radians(cam_fov_y) * 0.5) * cam_near;
		float half_w = half_h * cam_aspect;
		vec3 near_pt = cam_pos + cam_forward * cam_near + cam_right * (ndc.x * half_w) + cam_up * (sy * half_h);

		// Multi-frequency waterline wave for organic half-underwater split.
		float wave = sin(near_pt.x * 3.8 + near_pt.z * 2.7 + TIME * 2.4) * 0.0022
			+ cos(near_pt.x * 6.5 - near_pt.z * 5.0 - TIME * 1.9) * 0.0011;
		float diff = (water_surface_y + wave) - near_pt.y;

		if (diff > 0.0) {
			// Subtle pixel-quantized refraction wobble of the underwater scene.
			float wobble_x = sin(screen_px.y * 0.22 + TIME * 2.6) * distortion_strength;
			float wobble_y = cos(screen_px.x * 0.18 + TIME * 2.1) * distortion_strength * 0.5;
			vec2 refr_uv = clamp(SCREEN_UV + vec2(wobble_x, wobble_y), vec2(0.001), vec2(0.999));
			vec3 scene_col = texture(screen_texture, refr_uv).rgb;

			// Depth-based color absorption (turquoise near surface -> deep blue below).
			float depth_t = clamp(diff * 10.0, 0.0, 1.0);
			vec4 tint = mix(shallow_tint, deep_tint, depth_t);
			// Warm-channel absorption (red drops fastest underwater).
			vec3 absorbed = scene_col * mix(vec3(0.72, 0.94, 1.0), vec3(0.42, 0.78, 0.98), depth_t);
			vec3 col = mix(absorbed, tint.rgb, tint.a);

			// Pixel-snapped underwater caustic light shafts near top of water.
			float shaft = sin(screen_px.x * 0.16 + screen_px.y * 0.06 + TIME * 1.4)
				* cos(screen_px.x * 0.11 - TIME * 0.9);
			float caustic = step(0.58, shaft) * (1.0 - depth_t * 0.65) * 0.10;
			col += vec3(0.45, 0.88, 1.0) * caustic;

			// Subtle underwater vignette.
			float vig = smoothstep(0.55, 1.25, length(ndc));
			col = mix(col, deep_tint.rgb * 0.65, vig * 0.35);

			// Crisp waterline meniscus + foam highlight right at the split.
			if (diff < meniscus_thickness) {
				float rim_t = 1.0 - (diff / meniscus_thickness);
				col = mix(col, meniscus_color.rgb, clamp(rim_t * 0.95, 0.0, 1.0));
			}

			COLOR = vec4(col, 1.0);
		} else if (abs(diff) < meniscus_thickness * 0.45) {
			COLOR = meniscus_color;
		} else {
			COLOR = vec4(0.0);
		}
	}
}
