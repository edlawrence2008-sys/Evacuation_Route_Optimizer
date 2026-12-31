shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_back, diffuse_lambert, specular_schlick_ggx, ambient_light_disabled;

// Single-draw-call Texture2DArray terrain shader for opaque 16x16 voxel blocks.
// UV2.x stores the integer Texture2DArray layer index; UV2.y stores roughness.
// COLOR.rgb carries albedo_color.srgb_to_linear() * cell_tint * baked_ao.
// CUSTOM0.rgba (RGBA8_UNORM) encodes (blk_r, blk_g, blk_b, sky) in [0, 1].
#include "res://shaders/voxel_lighting_common.gdshaderinc"

uniform sampler2DArray albedo_array : source_color, filter_nearest, repeat_enable;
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
	vec3 indirect = voxel_compute_indirect(
		v_world_normal, v_vlight, u_instance_vlight, u_voxel_light_enabled,
		u_sky_light_energy, u_sky_top_color, u_sky_horizon_color, u_ground_color,
		u_sky_ambient_strength, u_sky_falloff, u_block_falloff, u_block_light_energy,
		u_min_cave_ambient, u_upward_bounce_lift, u_bounce_warm_tint
	);
	EMISSION = base_col * indirect;
	ROUGHNESS = v_roughness;
	METALLIC = 0.0;
}

void light() {
	float c_mask = LIGHT_IS_DIRECTIONAL
		? voxel_directional_cloud_mask(v_world_pos, v_vlight, u_instance_vlight, u_voxel_light_enabled)
		: 1.0;
	float ndotl = max(dot(NORMAL, LIGHT), 0.0);
	DIFFUSE_LIGHT += ndotl * ATTENUATION * LIGHT_COLOR / PI * c_mask;
}
