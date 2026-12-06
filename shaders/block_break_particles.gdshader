shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_disabled, diffuse_burley, specular_disabled;

// Block breaking debris particles (4x4 texel sub-region per instance).
// INSTANCE_CUSTOM: xy = UV offset, zw = UV size (4x4 texels in normalized UV).
// COLOR: per-instance tint (palette color * material albedo color).

uniform sampler2D albedo_tex : source_color, filter_nearest, repeat_disable;

varying vec2 v_uv;
varying vec4 v_color;

void vertex() {
	// Extract per-instance scale before replacing orientation with billboard.
	float sx = length(MODEL_MATRIX[0].xyz);
	float sy = length(MODEL_MATRIX[1].xyz);
	float sz = length(MODEL_MATRIX[2].xyz);

	// Full camera-facing billboard in world space, matching fire_billboard.gdshader.
	mat4 billboard = mat4(
		INV_VIEW_MATRIX[0] * sx,
		INV_VIEW_MATRIX[1] * sy,
		INV_VIEW_MATRIX[2] * sz,
		MODEL_MATRIX[3]
	);
	MODELVIEW_MATRIX = VIEW_MATRIX * billboard;
	MODELVIEW_NORMAL_MATRIX = mat3(MODELVIEW_MATRIX);
	NORMAL = vec3(0.0, 0.0, 1.0);

	v_uv = INSTANCE_CUSTOM.xy + UV * INSTANCE_CUSTOM.zw;
	v_color = COLOR;
}

void fragment() {
	vec4 tex = texture(albedo_tex, v_uv);
	if (tex.a < 0.5) {
		discard;
	}
	ALBEDO = tex.rgb * v_color.rgb;
	ROUGHNESS = 0.9;
	METALLIC = 0.0;
}
