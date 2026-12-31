shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_back, diffuse_lambert, specular_schlick_ggx, ambient_light_disabled;

// Single-draw-call Texture2DArray terrain shader for opaque 16x16 voxel blocks.
// UV2.x stores the integer Texture2DArray layer index; UV2.y stores roughness.
// COLOR.rgb carries albedo_color.srgb_to_linear() * cell_tint * baked_ao.
// CUSTOM0.rg (RG8_UNORM) carries (sky_light, block_light) in [0, 1] when voxel
// lighting is enabled.
#include "res://shaders/cloud_density.gdshaderinc"

global uniform vec4 cloud_shadow_params;
global uniform vec2 cloud_shadow_wind;
global uniform vec3 cloud_shadow_sun_dir;
global uniform float cloud_shadow_strength;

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
// Per-instance world light modulation for moving SubLevels:
// rgb = world block light floor, a = world sky multiplier (default 0,0,0,1 = unchanged).
instance uniform vec4 u_instance_vlight = vec4(0.0, 0.0, 0.0, 1.0);

varying flat int v_layer;
varying float v_roughness;
varying vec4 v_vlight;
varying vec3 v_world_normal;
varying vec3 v_world_pos;

void vertex() {
	v_layer = int(round(UV2.x));
	v_roughness = UV2.y;
	// CUSTOM0.rgba (RGBA8_UNORM) encodes (blk_r, blk_g, blk_b, sky) in [0, 1].
	v_vlight = CUSTOM0;
	v_world_normal = normalize((MODEL_MATRIX * vec4(NORMAL, 0.0)).xyz);
	v_world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	vec4 tex = texture(albedo_array, vec3(UV, float(v_layer)));
	vec3 base_col = tex.rgb * COLOR.rgb;
	ALBEDO = base_col;
	vec3 wn = normalize(v_world_normal);
	float up_bounce = clamp(-wn.y, 0.0, 1.0) * 0.75 + (1.0 - abs(wn.y)) * 0.35;
	vec3 bounce_col = mix(u_ground_color, u_sky_horizon_color, 0.45) * u_bounce_warm_tint;
	vec3 sky_amb = (wn.y >= 0.0)
		? mix(u_sky_horizon_color, u_sky_top_color, wn.y)
		: mix(u_sky_horizon_color, mix(u_ground_color, bounce_col, 0.65), -wn.y);
	sky_amb += bounce_col * (up_bounce * u_upward_bounce_lift);
	sky_amb *= u_sky_ambient_strength;
	if (u_voxel_light_enabled > 0.5) {
		float sky_n = clamp(v_vlight.a * u_instance_vlight.a, 0.0, 1.0);
		vec3 blk_n = clamp(max(v_vlight.rgb, u_instance_vlight.rgb), vec3(0.0), vec3(1.0));
		// Very soft Minecraft-inspired falloff (exact 0.0 when sky=0 / blk=0).
		float sky = pow(sky_n, u_sky_falloff) * u_sky_light_energy;
		vec3 blk = pow(blk_n, vec3(u_block_falloff)) * u_block_light_energy;
		vec3 indirect = max(sky_amb * sky, blk);
		indirect = max(indirect, vec3(u_min_cave_ambient));
		EMISSION = base_col * indirect;
	} else {
		EMISSION = base_col * sky_amb * u_sky_light_energy;
	}
	ROUGHNESS = v_roughness;
	METALLIC = 0.0;
}

void light() {
	// PlanetSmith-style: dim only direct directional sunlight under clouds,
	// leaving sky ambient (EMISSION) and local block lights untouched.
	float c_mask = 1.0;
	if (LIGHT_IS_DIRECTIONAL) {
		float sky_open = (u_voxel_light_enabled > 0.5)
			? smoothstep(0.65, 0.95, v_vlight.a * u_instance_vlight.a)
			: 1.0;
		float cf = cloud_shadow_factor(
			v_world_pos,
			cloud_shadow_wind,
			cloud_shadow_params,
			normalize(cloud_shadow_sun_dir),
			cloud_shadow_strength
		);
		c_mask = mix(1.0, cf, sky_open);
	}
	float ndotl = max(dot(NORMAL, LIGHT), 0.0);
	DIFFUSE_LIGHT += ndotl * ATTENUATION * LIGHT_COLOR / PI * c_mask;
}
