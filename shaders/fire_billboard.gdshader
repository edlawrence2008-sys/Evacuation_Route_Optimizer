shader_type spatial;

// Vertical flipbook fire. The source texture is one column of 16x16 frames;
// the shader selects a quantized frame instead of scrolling the whole strip.
// MultiMesh custom data supplies a per-flame phase so adjacent flames do not
// animate in lockstep. This is one draw call and needs no CPU texture swaps.

render_mode unshaded, blend_mix, depth_draw_never, cull_disabled;

uniform sampler2D fire_texture : source_color, filter_nearest, repeat_disable;
uniform int frame_count : hint_range(1, 64) = 16;
uniform float frames_per_second : hint_range(1.0, 60.0) = 12.5;
uniform float opacity : hint_range(0.0, 1.0) = 1.0;

varying float instance_phase;

void vertex() {
	instance_phase = INSTANCE_CUSTOM.x;

	// Godot 4 has no billboard render_mode. Build the camera-facing basis in
	// the vertex shader while preserving the instance translation and scale.
	mat4 model = MODEL_MATRIX;
	vec3 scale = vec3(
		length(model[0].xyz),
		length(model[1].xyz),
		length(model[2].xyz)
	);
	mat4 billboard = mat4(
		INV_VIEW_MATRIX[0] * scale.x,
		INV_VIEW_MATRIX[1] * scale.y,
		INV_VIEW_MATRIX[2] * scale.z,
		model[3]
	);
	MODELVIEW_MATRIX = VIEW_MATRIX * billboard;
}

void fragment() {
	float frame = floor(mod(
		TIME * frames_per_second + instance_phase * float(frame_count),
		float(frame_count)
	));
	vec2 frame_uv = vec2(UV.x, (UV.y + frame) / float(frame_count));
	vec4 fire = texture(fire_texture, frame_uv);
	ALBEDO = fire.rgb;
	ALPHA = fire.a * opacity;
}
