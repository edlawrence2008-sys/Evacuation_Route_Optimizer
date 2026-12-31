shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_back, diffuse_lambert, specular_schlick_ggx, ambient_light_disabled;

// Unified voxel-lit shader for non-array chunk geometry (slabs, stairs, panels,
// CTM blocks, CBM fences/walls, custom blocks). Shares voxel_lighting_common.gdshaderinc
// with voxel_chunk_array.gdshader so all voxel shapes stay permanently in sync.
#include "res://shaders/voxel_lighting_common.gdshaderinc"

uniform sampler2D albedo_texture : source_color, filter_nearest, repeat_enable;
uniform float u_has_texture = 1.0;
uniform vec4 u_albedo_color : source_color = vec4(1.0, 1.0, 1.0, 1.0);
uniform float u_roughness = 1.0;
uniform float u_metallic = 0.0;
uniform float u_alpha_scissor = 0.0;

uniform float u_voxel_light_enabled = 0.0;
uniform float u_sky_light_energy = 1.0;
uniform vec3 u_sky_top_color : source_color = vec3(0.28, 0.42, 0.65);
uniform vec3 u_sky_horizon_color : source_color = vec3(0.55, 0.66, 0.80);
uniform vec3 u_ground_color : source_color = vec3(0.18, 0.20, 0.24);
uniform float u_sky_ambient_strength = 0.42;
uniform float u_sky_falloff = 0.55;
uniform float u_block_falloff = 0.85;
uniform float u_block_light_energy = 0.85;
uniform float u_min_cave_ambient = 0.0;
uniform float u_upward_bounce_lift = 0.22;
uniform vec3 u_bounce_warm_tint : source_color = vec3(1.06, 1.01, 0.93);
instance uniform vec4 u_instance_vlight = vec4(0.0, 0.0, 0.0, 1.0);

varying vec4 v_vlight;
varying vec3 v_world_normal;
varying vec3 v_world_pos;

void vertex() {
	v_vlight = CUSTOM0;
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
	vec3 indirect = voxel_compute_indirect(
		v_world_normal, v_vlight, u_instance_vlight, u_voxel_light_enabled,
		u_sky_light_energy, u_sky_top_color, u_sky_horizon_color, u_ground_color,
		u_sky_ambient_strength, u_sky_falloff, u_block_falloff, u_block_light_energy,
		u_min_cave_ambient, u_upward_bounce_lift, u_bounce_warm_tint
	);
	EMISSION = base_col * indirect;
	ROUGHNESS = u_roughness;
	METALLIC = u_metallic;
}

void light() {
	float c_mask = LIGHT_IS_DIRECTIONAL
		? voxel_directional_cloud_mask(v_world_pos, v_vlight, u_instance_vlight, u_voxel_light_enabled)
		: 1.0;
	float ndotl = max(dot(NORMAL, LIGHT), 0.0);
	DIFFUSE_LIGHT += ndotl * ATTENUATION * LIGHT_COLOR / PI * c_mask;
}
