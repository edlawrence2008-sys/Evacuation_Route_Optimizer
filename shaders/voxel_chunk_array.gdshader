shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_back, diffuse_lambert, specular_schlick_ggx, ambient_light_disabled;

// Single-draw-call Texture2DArray terrain shader for opaque 16x16 voxel blocks.
// UV2.x stores the integer Texture2DArray layer index; UV2.y stores roughness.
// COLOR.rgb carries albedo_color.srgb_to_linear() * cell_tint * baked_ao.
// CUSTOM0.rg (RG8_UNORM) carries (sky_light, block_light) in [0, 1] when voxel
// lighting is enabled.
uniform sampler2DArray albedo_array : source_color, filter_nearest, repeat_enable;
uniform float u_voxel_light_enabled = 0.0;
uniform float u_sky_light_energy = 1.0;
uniform vec3 u_sky_top_color : source_color = vec3(0.28, 0.42, 0.65);
uniform vec3 u_sky_horizon_color : source_color = vec3(0.55, 0.66, 0.80);
uniform vec3 u_ground_color : source_color = vec3(0.18, 0.20, 0.24);
uniform float u_sky_ambient_strength = 0.42;
uniform vec3 u_block_light_color : source_color = vec3(1.0, 0.88, 0.68);
uniform float u_block_light_energy = 0.85;
uniform float u_min_cave_ambient = 0.0;

varying flat int v_layer;
varying float v_roughness;
varying vec2 v_vlight;
varying vec3 v_world_normal;

void vertex() {
	v_layer = int(round(UV2.x));
	v_roughness = UV2.y;
	// Present CUSTOM0 encodes a=1.0; uniform open-sky TerrainNative chunks omit
	// CUSTOM0 (a=0.0) and default to full sky light (1.0, 0.0).
	v_vlight = (CUSTOM0.a > 0.5) ? CUSTOM0.rg : vec2(1.0, 0.0);
	v_world_normal = normalize((MODEL_MATRIX * vec4(NORMAL, 0.0)).xyz);
}

void fragment() {
	vec4 tex = texture(albedo_array, vec3(UV, float(v_layer)));
	vec3 base_col = tex.rgb * COLOR.rgb;
	ALBEDO = base_col;
	vec3 wn = normalize(v_world_normal);
	vec3 sky_amb = (wn.y >= 0.0)
		? mix(u_sky_horizon_color, u_sky_top_color, wn.y)
		: mix(u_sky_horizon_color, u_ground_color, -wn.y);
	sky_amb *= u_sky_ambient_strength;
	if (u_voxel_light_enabled > 0.5) {
		float sky_n = clamp(v_vlight.x, 0.0, 1.0);
		float blk_n = clamp(v_vlight.y, 0.0, 1.0);
		// Surface blocks get full sky-contribution hemisphere ambient; caves
		// (sky=0, block=0) get 0.0 ambient since ambient_light_disabled blocks
		// Godot's un-occluded global WorldEnvironment ambient.
		// Minecraft-style rational falloff + notGamma softening (0 -> exact 0.0).
		float sky_m = sky_n / (4.0 - 3.0 * sky_n);
		float sky = mix(sky_m, 1.0 - pow(1.0 - sky_m, 4.0), 0.75) * u_sky_light_energy;
		float blk = pow(blk_n, 1.5) * u_block_light_energy;
		vec3 indirect = max(sky_amb * sky, u_block_light_color * blk);
		indirect = max(indirect, vec3(u_min_cave_ambient));
		EMISSION = base_col * indirect;
	} else {
		EMISSION = base_col * sky_amb * u_sky_light_energy;
	}
	ROUGHNESS = v_roughness;
	METALLIC = 0.0;
}
