shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_back, diffuse_lambert, specular_schlick_ggx, ambient_light_disabled;

// Unified voxel-lit shader for non-array chunk geometry (slabs, stairs, panels,
// CTM blocks, CBM fences/walls, custom blocks). Matches voxel_chunk_array.gdshader
// so all voxel shapes share identical indirect sky/block ambient via EMISSION.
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

void vertex() {
	v_vlight = CUSTOM0;
	v_world_normal = normalize((MODEL_MATRIX * vec4(NORMAL, 0.0)).xyz);
}

void fragment() {
	vec4 tex = (u_has_texture > 0.5) ? texture(albedo_texture, UV) : vec4(1.0);
	if (u_alpha_scissor > 0.0 && tex.a * u_albedo_color.a < u_alpha_scissor) {
		discard;
	}
	vec3 base_col = tex.rgb * u_albedo_color.rgb * COLOR.rgb;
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
	ROUGHNESS = u_roughness;
	METALLIC = u_metallic;
}
