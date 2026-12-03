shader_type spatial;

// Upright cylindrical-billboard flipbook fire with smooth frame crossfade,
// 60 FPS vertex flicker/sway, and HDR emissive boost.
// MultiMesh custom data supplies a per-flame phase (x) so adjacent flames do not
// animate in lockstep. Rendered in one draw call with zero CPU per-frame work.

render_mode unshaded, blend_mix, depth_draw_never, cull_disabled;

uniform sampler2D fire_texture : source_color, filter_nearest, repeat_disable;
uniform int frame_count : hint_range(1, 64) = 16;
uniform float frames_per_second : hint_range(1.0, 60.0) = 14.0;
uniform float opacity : hint_range(0.0, 1.0) = 0.95;
uniform float hdr_boost : hint_range(1.0, 4.0) = 1.85;

varying float instance_phase;

void vertex() {
	instance_phase = INSTANCE_CUSTOM.x;

	// Tip factor: 0.0 at the base of the quad (UV.y = 1.0), 1.0 at the top.
	float tip = 1.0 - UV.y;
	float t = TIME * 5.5 + instance_phase * 29.0;
	float flicker_y = 1.0 + 0.14 * sin(t) + 0.07 * sin(t * 2.3 + 1.3);
	float flicker_x = 1.0 + 0.08 * cos(t * 1.4 + 0.7);
	float sway = (sin(t * 0.85) * 0.07 + cos(t * 1.7) * 0.03) * tip * tip;

	vec3 local_pos = VERTEX;
	local_pos.x = local_pos.x * flicker_x + sway;
	local_pos.y *= flicker_y;

	// Cylindrical Y-axis billboard so flames always stand upright and face the
	// camera horizontally without tilting flat when viewed from above.
	mat4 model = MODEL_MATRIX;
	vec3 scale = vec3(
		length(model[0].xyz),
		length(model[1].xyz),
		length(model[2].xyz)
	);
	vec3 cam_right = vec3(INV_VIEW_MATRIX[0].x, 0.0, INV_VIEW_MATRIX[0].z);
	float right_len = length(cam_right);
	vec3 right = right_len > 0.001 ? (cam_right / right_len) : vec3(1.0, 0.0, 0.0);
	vec3 up = vec3(0.0, 1.0, 0.0);
	vec3 forward = normalize(cross(right, up));

	mat4 billboard = mat4(
		vec4(right * scale.x, 0.0),
		vec4(up * scale.y, 0.0),
		vec4(forward * scale.z, 0.0),
		model[3]
	);
	VERTEX = local_pos;
	MODELVIEW_MATRIX = VIEW_MATRIX * billboard;
}

void fragment() {
	float total_frames = float(frame_count);
	float anim = mod(
		TIME * frames_per_second + instance_phase * total_frames,
		total_frames
	);
	float frame0 = floor(anim);
	float frame1 = mod(frame0 + 1.0, total_frames);
	float blend = fract(anim);

	vec2 uv0 = vec2(UV.x, (UV.y + frame0) / total_frames);
	vec2 uv1 = vec2(UV.x, (UV.y + frame1) / total_frames);
	vec4 f0 = texture(fire_texture, uv0);
	vec4 f1 = texture(fire_texture, uv1);
	vec4 fire = mix(f0, f1, blend);
	if (fire.a < 0.04) {
		discard;
	}

	float tip = 1.0 - UV.y;
	float intensity = hdr_boost * mix(1.2, 0.85, tip);
	ALBEDO = fire.rgb * intensity;
	ALPHA = clamp(fire.a * opacity, 0.0, 1.0);
}
