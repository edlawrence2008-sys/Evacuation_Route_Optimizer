shader_type spatial;
render_mode unshaded, depth_test_disabled, depth_draw_never, cull_disabled, blend_add;

// Mobile-friendly world-space underwater seafloor & wall caustics.
// Full-screen QuadMesh (2x2, flip_faces=true) enabled by WaterWorld only when
// the camera is underwater/half-underwater. Projects animated pixel-snapped
// caustic webs exclusively onto geometry below `water_surface_y`.

uniform sampler2D depth_tex : hint_depth_texture, filter_nearest;
uniform float water_surface_y = 0.0;
uniform vec3 caustic_color : source_color = vec3(0.32, 0.78, 0.96);
uniform float caustic_intensity : hint_range(0.0, 2.0) = 0.42;
uniform float caustic_scale = 1.45;
uniform float caustic_speed = 0.75;
uniform float pixel_size = 0.0625;
uniform float max_distance = 32.0;
uniform float max_depth = 12.0;


vec2 hash22(vec2 p) {
	vec3 p3 = fract(vec3(p.xyx) * vec3(0.1031, 0.1030, 0.0973));
	p3 += dot(p3, p3.yzx + 33.33);
	return fract((p3.xx + p3.yz) * p3.zy);
}


float voronoi_edge(vec2 uv, float t) {
	vec2 n = floor(uv);
	vec2 f = fract(uv);
	float md1 = 8.0;
	float md2 = 8.0;
	for (int j = -1; j <= 1; j++) {
		for (int i = -1; i <= 1; i++) {
			vec2 g = vec2(float(i), float(j));
			vec2 o = hash22(n + g);
			o = 0.5 + 0.42 * sin(t + 6.2831 * o);
			vec2 r = g + o - f;
			float d = dot(r, r);
			if (d < md1) {
				md2 = md1;
				md1 = d;
			} else if (d < md2) {
				md2 = d;
			}
		}
	}
	return sqrt(md2) - sqrt(md1);
}


void vertex() {
	POSITION = vec4(VERTEX.xy, 1.0, 1.0);
}


void fragment() {
	float raw_d = texture(depth_tex, SCREEN_UV).r;
	if (raw_d <= 0.0001) {
		discard;
	}

	vec4 ndc = vec4(SCREEN_UV * 2.0 - 1.0, raw_d, 1.0);
	vec4 view_p = INV_PROJECTION_MATRIX * ndc;
	view_p.xyz /= view_p.w;
	float dist = -view_p.z;
	if (dist > max_distance) {
		discard;
	}

	vec3 world_p = (INV_VIEW_MATRIX * vec4(view_p.xyz, 1.0)).xyz;
	float sub_depth = water_surface_y - world_p.y;
	if (sub_depth <= 0.02) {
		discard;
	}

	// Project along slanted sunlight direction onto seafloor & underwater walls
	float psize = max(pixel_size, 0.001);
	vec2 proj = floor((world_p.xz + world_p.y * 0.35) / psize) * psize;
	float edge = voronoi_edge(proj * caustic_scale, TIME * caustic_speed);
	float raw_web = 1.0 - smoothstep(0.02, 0.16, edge);
	// 2 clean stylized pixel bands
	float band = step(0.35, raw_web) * 0.45 + step(0.70, raw_web) * 0.55;
	if (band <= 0.01) {
		discard;
	}

	float dist_fade = 1.0 - smoothstep(max_distance * 0.45, max_distance, dist);
	float depth_fade = smoothstep(0.02, 0.25, sub_depth) * (1.0 - smoothstep(max_depth * 0.35, max_depth, sub_depth));
	float strength = band * dist_fade * depth_fade * caustic_intensity;

	ALBEDO = caustic_color * strength;
	ALPHA = clamp(strength, 0.0, 1.0);
}
