shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_back, diffuse_lambert, specular_schlick_ggx, ambient_light_disabled;

// Reusable voxel-lit shader for dynamic entities (first-person viewmodels,
// held blocks/tools, extruded voxel items). Samples the cell's voxel light via
// `u_instance_vlight` and shares voxel_lighting_common.gdshaderinc with chunks.
#include "res://shaders/voxel_lighting_common.gdshaderinc"

uniform sampler2D albedo_texture : source_color, filter_nearest, repeat_enable;
uniform float u_has_texture = 1.0;
uniform vec4 u_albedo_color : source_color = vec4(1.0, 1.0, 1.0, 1.0);
uniform float u_roughness = 1.0;
uniform float u_metallic = 0.0;
uniform float u_alpha_scissor = 0.0;
instance uniform vec4 u_instance_vlight = vec4(0.0, 0.0, 0.0, 1.0);

varying vec3 v_world_normal;
varying vec3 v_world_pos;

void vertex() {
	v_world_normal = normalize((MODEL_MATRIX * vec4(NORMAL, 0.0)).xyz);
	v_world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	vec4 tex = (u_has_texture > 0.5) ? texture(albedo_texture, UV) : vec4(1.0);
	if (u_alpha_scissor > 0.0 && tex.a * u_albedo_color.a < u_alpha_scissor) {
		discard;
	}
	vec3 base_col = tex.rgb * u_albedo_color.rgb * COLOR.rgb;
	ALBEDO = base_col;
	EMISSION = base_col * voxel_compute_indirect(v_world_normal, vec4(0.0, 0.0, 0.0, 1.0), u_instance_vlight);
	ROUGHNESS = u_roughness;
	METALLIC = u_metallic;
}

void light() {
	float c_mask = LIGHT_IS_DIRECTIONAL
		? voxel_directional_cloud_mask(v_world_pos, vec4(0.0, 0.0, 0.0, 1.0), u_instance_vlight)
		: 1.0;
	float ndotl = max(dot(NORMAL, LIGHT), 0.0);
	DIFFUSE_LIGHT += ndotl * ATTENUATION * LIGHT_COLOR / PI * c_mask;
}
