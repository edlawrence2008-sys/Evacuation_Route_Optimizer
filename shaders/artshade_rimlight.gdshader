shader_type spatial;
render_mode unshaded, depth_test_disabled, depth_draw_never, cull_disabled, blend_add;

// ARTSHADE-inspired Depth-Laplacian Silhouette Rimlight.
// Attach to a full-screen QuadMesh (size 2x2, flip_faces=true) parented to Camera3D.

uniform sampler2D depth_tex : hint_depth_texture, filter_nearest;
uniform vec3 rim_color : source_color = vec3(0.55, 0.72, 0.95);
uniform float rim_intensity : hint_range(0.0, 2.0) = 0.35;
uniform float rim_thickness : hint_range(0.5, 4.0) = 1.25;
uniform float rim_depth_threshold : hint_range(0.01, 2.0) = 0.18;
uniform float rim_max_distance = 120.0;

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
		discard;
	}

	float z_c = linearize_depth(center_d, INV_PROJECTION_MATRIX, SCREEN_UV);
	float dist_fade = clamp(1.0 - (z_c / rim_max_distance), 0.0, 1.0);
	if (dist_fade <= 0.0) {
		discard;
	}

	vec2 texel = 1.0 / VIEWPORT_SIZE;
	vec2 off_x = vec2(rim_thickness, 0.0) * texel;
	vec2 off_y = vec2(0.0, rim_thickness) * texel;

	float d1 = linearize_depth(texture(depth_tex, SCREEN_UV + off_x).r, INV_PROJECTION_MATRIX, SCREEN_UV + off_x);
	float d2 = linearize_depth(texture(depth_tex, SCREEN_UV - off_x).r, INV_PROJECTION_MATRIX, SCREEN_UV - off_x);
	float d3 = linearize_depth(texture(depth_tex, SCREEN_UV + off_y).r, INV_PROJECTION_MATRIX, SCREEN_UV + off_y);
	float d4 = linearize_depth(texture(depth_tex, SCREEN_UV - off_y).r, INV_PROJECTION_MATRIX, SCREEN_UV - off_y);

	float laplacian = (d1 + d2 + d3 + d4) - (4.0 * z_c);
	float thresh = rim_depth_threshold * z_c * 0.15;
	float edge = smoothstep(thresh, thresh * 2.5, laplacian);

	ALBEDO = rim_color * (edge * dist_fade * rim_intensity);
	ALPHA = edge * dist_fade;
}
