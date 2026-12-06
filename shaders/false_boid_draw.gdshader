shader_type spatial;
render_mode cull_disabled, depth_draw_opaque;

uniform sampler2D albedo_tex : source_color, filter_nearest, repeat_disable;
uniform int h_frames = 3;

void vertex() {
	vec3 scale = vec3(
		length(MODEL_MATRIX[0].xyz),
		length(MODEL_MATRIX[1].xyz),
		length(MODEL_MATRIX[2].xyz)
	);
	MODELVIEW_MATRIX = VIEW_MATRIX * mat4(
		vec4(INV_VIEW_MATRIX[0].xyz * scale.x, 0.0),
		vec4(INV_VIEW_MATRIX[1].xyz * scale.y, 0.0),
		vec4(INV_VIEW_MATRIX[2].xyz * scale.z, 0.0),
		MODEL_MATRIX[3]
	);
	MODELVIEW_NORMAL_MATRIX = mat3(MODELVIEW_MATRIX);
	NORMAL = vec3(0.0, 0.0, 1.0);

	// Boid.png faces left (u = 0). Flip UV.x per bird when its horizontal
	// velocity points toward screen-right.
	vec2 cam_right = INV_VIEW_MATRIX[0].xz;
	float right_len = length(cam_right);
	vec2 right_dir = right_len > 0.001 ? (cam_right / right_len) : vec2(1.0, 0.0);
	float side = dot(INSTANCE_CUSTOM.xy, right_dir);
	vec2 uv = UV;
	if (side > 0.0) {
		uv.x = 1.0 - uv.x;
	}

	float frames = max(float(h_frames), 1.0);
	float frame = floor(fract(INSTANCE_CUSTOM.w) * frames);
	uv.x = (uv.x + frame) / frames;
	UV = uv;
}

void fragment() {
	vec4 tex = texture(albedo_tex, UV);
	ALBEDO = tex.rgb;
	ALPHA = tex.a;
	ALPHA_SCISSOR_THRESHOLD = 0.5;
}
