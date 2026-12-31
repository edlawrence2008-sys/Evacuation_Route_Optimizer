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

vec3 voxel_compute_indirect(
	vec3 world_normal,
	vec4 vlight,
	vec4 instance_vlight,
	float voxel_light_enabled,
	float sky_light_energy,
	vec3 sky_top_color,
	vec3 sky_horizon_color,
	vec3 ground_color,
	float sky_ambient_strength,
	float sky_falloff,
	float block_falloff,
	float block_light_energy,
	float min_cave_ambient,
	float upward_bounce_lift,
	vec3 bounce_warm_tint
) {
	vec3 wn = normalize(world_normal);
	float up_bounce = clamp(-wn.y, 0.0, 1.0) * 0.75 + (1.0 - abs(wn.y)) * 0.35;
	vec3 bounce_col = mix(ground_color, sky_horizon_color, 0.45) * bounce_warm_tint;
	vec3 sky_amb = (wn.y >= 0.0)
		? mix(sky_horizon_color, sky_top_color, wn.y)
		: mix(sky_horizon_color, mix(ground_color, bounce_col, 0.65), -wn.y);
	sky_amb += bounce_col * (up_bounce * upward_bounce_lift);
	sky_amb *= sky_ambient_strength;

	if (voxel_light_enabled > 0.5) {
		float sky_n = clamp(vlight.a * instance_vlight.a, 0.0, 1.0);
		vec3 blk_n = clamp(max(vlight.rgb, instance_vlight.rgb), vec3(0.0), vec3(1.0));
		float sky = pow(sky_n, sky_falloff) * sky_light_energy;
		vec3 blk = pow(blk_n, vec3(block_falloff)) * block_light_energy;
		vec3 indirect = max(sky_amb * sky, blk);
		// min_cave_ambient acts as the daytime max and scales down smoothly at night.
		float cave_day_scale = clamp(dot(sky_top_color, vec3(0.2126, 0.7152, 0.0722)) / 0.55, 0.0, 1.0);
		return max(indirect, vec3(min_cave_ambient * cave_day_scale));
	}
	return sky_amb * sky_light_energy;
}

float voxel_directional_cloud_mask(
	vec3 world_pos,
	vec4 vlight,
	vec4 instance_vlight,
	float voxel_light_enabled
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
