// Stylized Toon & Outline Suite (Lite): standalone inverted-hull outline in clip space.
// Use as the Next Pass of a toon_lite material.
shader_type spatial;
render_mode unshaded, cull_front, depth_draw_opaque, shadows_disabled;

group_uniforms Outline;
uniform vec4 outline_color : source_color = vec4(0.10, 0.08, 0.14, 1.0);
/** Line thickness in pixels (at a 1080 px tall viewport; scales with resolution). */
uniform float outline_width : hint_range(0.0, 12.0) = 3.0;
group_uniforms;

void vertex() {
	vec3 world = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	vec4 view = VIEW_MATRIX * vec4(world, 1.0);
	vec3 view_n = normalize(mat3(VIEW_MATRIX) * (MODEL_NORMAL_MATRIX * NORMAL));
	vec4 clip = PROJECTION_MATRIX * view;

	vec2 dir = (PROJECTION_MATRIX * vec4(view_n, 0.0)).xy * VIEWPORT_SIZE;
	float len = length(dir);
	dir = len > 0.0001 ? dir / len * smoothstep(0.0, 0.25, length(view_n.xy)) : vec2(0.0);

	float px = outline_width * VIEWPORT_SIZE.y / 1080.0;
	clip.xy += dir * px * 2.0 / VIEWPORT_SIZE * clip.w;
	POSITION = clip;
}

void fragment() {
	ALBEDO = outline_color.rgb;
}
