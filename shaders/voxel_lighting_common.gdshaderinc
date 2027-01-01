// Single source of truth for voxel indirect lighting, time-of-day cave ambient
// scaling, and directional cloud shadows across all voxel block shaders:
//   - voxel_chunk_array.gdshader (standard opaque cubes)
//   - voxel_item_lit.gdshader (CBM, CTM, slabs, stairs, panels, custom blocks)
//   - voxel_item_lit_blend.gdshader (translucent CTM windows & glass)

#include "res://shaders/cloud_density.gdshaderinc"

global uniform vec4 cloud_shadow_params;
global uniform vec2 cloud_shadow_wind;
global uniform vec3 cloud_shadow_sun_dir;
global uniform float cloud_shadow_strength;

global uniform float voxel_light_enabled;
global uniform float voxel_sky_light_energy;
global uniform vec4 voxel_sky_top_color : source_color;
global uniform vec4 voxel_sky_horizon_color : source_color;
global uniform vec4 voxel_ground_color : source_color;
global uniform float voxel_sky_ambient_strength;
global uniform float voxel_sky_falloff;
global uniform float voxel_block_falloff;
global uniform float voxel_block_light_energy;
global uniform float voxel_min_cave_ambient;
global uniform float voxel_upward_bounce_lift;
global uniform vec4 voxel_bounce_warm_tint : source_color;

vec3 voxel_compute_indirect(
	vec3 world_normal,
	vec4 vlight,
	vec4 instance_vlight
) {
	vec3 sky_top = voxel_sky_top_color.rgb;
	vec3 sky_horizon = voxel_sky_horizon_color.rgb;
	vec3 ground_col = voxel_ground_color.rgb;
	vec3 warm_tint = voxel_bounce_warm_tint.rgb;

	vec3 wn = normalize(world_normal);
	float up_bounce = clamp(-wn.y, 0.0, 1.0) * 0.75 + (1.0 - abs(wn.y)) * 0.35;
	vec3 bounce_col = mix(ground_col, sky_horizon, 0.45) * warm_tint;
	vec3 sky_amb = (wn.y >= 0.0)
		? mix(sky_horizon, sky_top, wn.y)
		: mix(sky_horizon, mix(ground_col, bounce_col, 0.65), -wn.y);
	sky_amb += bounce_col * (up_bounce * voxel_upward_bounce_lift);
	sky_amb *= voxel_sky_ambient_strength;

	if (voxel_light_enabled > 0.5) {
		float sky_n = clamp(vlight.a * instance_vlight.a, 0.0, 1.0);
		vec3 blk_n = clamp(max(vlight.rgb, instance_vlight.rgb), vec3(0.0), vec3(1.0));
		float sky = pow(sky_n, voxel_sky_falloff) * voxel_sky_light_energy;
		vec3 blk = pow(blk_n, vec3(voxel_block_falloff)) * voxel_block_light_energy;
		vec3 indirect = max(sky_amb * sky, blk);
		// voxel_min_cave_ambient acts as the daytime max and scales down smoothly at night.
		float cave_day_scale = clamp(dot(sky_top, vec3(0.2126, 0.7152, 0.0722)) / 0.55, 0.0, 1.0);
		return max(indirect, vec3(voxel_min_cave_ambient * cave_day_scale));
	}
	return sky_amb * voxel_sky_light_energy;
}

float voxel_directional_cloud_mask(
	vec3 world_pos,
	vec4 vlight,
	vec4 instance_vlight
) {
	float sky_open = (voxel_light_enabled > 0.5)
		? smoothstep(0.65, 0.95, vlight.a * instance_vlight.a)
		: 1.0;
	float cf = cloud_shadow_factor(
		world_pos,
		cloud_shadow_wind,
		cloud_shadow_params,
		normalize(cloud_shadow_sun_dir),
		cloud_shadow_strength
	);
	return mix(1.0, cf, sky_open);
}
