shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_back, diffuse_lambert, specular_schlick_ggx, ambient_light_disabled;

// Single-draw-call Texture2DArray terrain shader for opaque 16x16 voxel blocks.
// UV2.x stores the integer Texture2DArray layer index; UV2.y stores roughness.
// COLOR.rgb carries albedo_color.srgb_to_linear() * cell_tint * baked_ao.
// CUSTOM0.rgba (RGBA8_UNORM) encodes (blk_r, blk_g, blk_b, sky) in [0, 1].
#include "res://shaders/voxel_lighting_common.gdshaderinc"

uniform sampler2DArray albedo_array : source_color, filter_nearest, repeat_enable;
instance uniform vec4 u_instance_vlight = vec4(0.0, 0.0, 0.0, 1.0);

varying flat int v_layer;
varying float v_roughness;
varying vec4 v_vlight;
varying vec3 v_world_normal;
varying vec3 v_world_pos;

void vertex() {
	v_layer = int(round(UV2.x));
	v_roughness = UV2.y;
	v_vlight = CUSTOM0;
	v_world_normal = normalize((MODEL_MATRIX * vec4(NORMAL, 0.0)).xyz);
	v_world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	vec4 tex = texture(albedo_array, vec3(UV, float(v_layer)));
	vec3 base_col = tex.rgb * COLOR.rgb;
	ALBEDO = base_col;
	EMISSION = base_col * voxel_compute_indirect(v_world_normal, v_vlight, u_instance_vlight);
	ROUGHNESS = v_roughness;
	METALLIC = 0.0;
}

void light() {
	float c_mask = LIGHT_IS_DIRECTIONAL
		? voxel_directional_cloud_mask(v_world_pos, v_vlight, u_instance_vlight)
		: 1.0;
	float ndotl = max(dot(NORMAL, LIGHT), 0.0);
	DIFFUSE_LIGHT += ndotl * ATTENUATION * LIGHT_COLOR / PI * c_mask;
}
