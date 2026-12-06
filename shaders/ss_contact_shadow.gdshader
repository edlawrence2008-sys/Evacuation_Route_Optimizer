shader_type spatial;
render_mode unshaded, depth_test_disabled, depth_draw_never, cull_disabled, blend_mul;

// ARTSHADE-inspired Screen-Space Contact Shadows.
// Attach to a full-screen QuadMesh parented to Camera3D to ground grass & small props.

uniform sampler2D depth_tex : hint_depth_texture, filter_nearest;
uniform vec3 sun_dir_world = vec3(0.45, 0.78, 0.42);
uniform float shadow_strength : hint_range(0.0, 1.0) = 0.35;
uniform float ray_length = 0.45;
uniform float max_distance = 45.0;

float linearize_depth(float d, mat4 inv_proj, vec2 uv) {
	vec4 ndc = vec4(uv * 2.0 - 1.0, d, 1.0);
	vec4 view = inv_proj * ndc;
	return -view.z / view.w;
}

void vertex() {
	POSITION = vec4(VERTEX.xy, 1.0, 1.0);
}

void fragment() {
	float center_d = texture(depth_tex, SCREEN_UV).r;
	if (center_d <= 0.0001) {
		ALBEDO = vec3(1.0);
		ALPHA = 1.0;
	} else {
		float z_c = linearize_depth(center_d, INV_PROJECTION_MATRIX, SCREEN_UV);
		if (z_c > max_distance) {
			ALBEDO = vec3(1.0);
			ALPHA = 1.0;
		} else {
			vec3 sun_view = normalize((VIEW_MATRIX * vec4(normalize(sun_dir_world), 0.0)).xyz);
			vec2 step_uv = sun_view.xy * (ray_length / max(z_c, 0.5)) * 0.25;
			float occ = 0.0;
			for (int i = 1; i <= 4; i++) {
				vec2 suv = SCREEN_UV + step_uv * float(i);
				float sd = texture(depth_tex, suv).r;
				float z_s = linearize_depth(sd, INV_PROJECTION_MATRIX, suv);
				float diff = z_c - z_s;
				if (diff > 0.02 && diff < 0.35) {
					occ = 1.0;
					break;
				}
			}
			float dist_fade = clamp(1.0 - (z_c / max_distance), 0.0, 1.0);
			float shade = 1.0 - (occ * shadow_strength * dist_fade);
			ALBEDO = vec3(shade);
			ALPHA = 1.0;
		}
	}
}
