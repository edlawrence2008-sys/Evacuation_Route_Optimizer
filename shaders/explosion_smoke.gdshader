shader_type spatial;

// Sculptural 3D-shaded 1/16 m pixelated explosion smoke cloud.
// - Writes to the depth buffer (`depth_draw_opaque`, `ALPHA = 1.0`) so
//   overlapping puffs weld into ONE cohesive 3D volumetric cloud instead of
//   turning into translucent see-through pancake soup when fading.
// - Fades out cleanly by eroding its organic FBM silhouette inward to 0 pixels
//   before end-of-life (no pop-out, no translucent overlap artifacts).
// - Reconstructs a 3D spherical + noise-bumped normal per 1/16 m pixel, shaded
//   by sky/sun key light AND internal radial firelight from `NODE_POSITION_WORLD`
//   (the blast center!) in crisp quantized cel-shaded bands.
//
// Transform3D:
//   origin      : puff world position
//   basis scale : (size_m, size_m, 1.0)
// INSTANCE_CUSTOM:
//   x : normalized age (0..1)
//   y : warm_fire_tint (0.0 = cool smoke, 1.0 = fiery spike-tip / core)
//   z : roll angle (radians)
//   w : floor(w) * 0.1 = base_density, fract(w) = seed

render_mode depth_draw_opaque, cull_disabled;

uniform sampler2D noise_texture : repeat_enable, filter_nearest;

uniform float pixel_density : hint_range(4.0, 32.0) = 16.0;
// Voxel lighting sampled from VoxelLightEngine: rgb = block light (0..1), a = sky light (0..1)
uniform vec4 u_voxel_light = vec4(0.0, 0.0, 0.0, 1.0);
uniform float u_sky_light_energy : hint_range(0.0, 2.0) = 1.0;
uniform float u_min_cave_ambient : hint_range(0.0, 0.5) = 0.04;

varying vec2 v_quad_size;
varying float v_age;
varying float v_warm;
varying float v_roll;
varying float v_seed;
varying vec3 v_to_blast_view;


void vertex() {
	float w = max(length(MODEL_MATRIX[0].xyz), 0.125);
	float h = max(length(MODEL_MATRIX[1].xyz), 0.125);
	vec3 world_pos = MODEL_MATRIX[3].xyz;

	mat4 bill = mat4(
		MAIN_CAM_INV_VIEW_MATRIX[0],
		MAIN_CAM_INV_VIEW_MATRIX[1],
		MAIN_CAM_INV_VIEW_MATRIX[2],
		vec4(world_pos, 1.0)
	);
	MODELVIEW_MATRIX = VIEW_MATRIX * bill;
	MODELVIEW_NORMAL_MATRIX = mat3(MODELVIEW_MATRIX);

	// Direction from this smoke puff back to the explosion center in view space
	// so the inner face of every puff is lit by the detonation fireball!
	vec3 to_blast_w = NODE_POSITION_WORLD - world_pos;
	float dist_len = length(to_blast_w);
	vec3 to_blast_n = (dist_len > 0.01) ? (to_blast_w / dist_len) : vec3(0.0, -1.0, 0.0);
	v_to_blast_view = normalize((VIEW_MATRIX * vec4(to_blast_n, 0.0)).xyz);

	v_quad_size = vec2(w, h);
	v_age = clamp(INSTANCE_CUSTOM.x, 0.0, 1.0);
	v_warm = clamp(INSTANCE_CUSTOM.y, 0.0, 1.0);
	v_roll = INSTANCE_CUSTOM.z;
	v_seed = fract(max(INSTANCE_CUSTOM.w, 0.0));

	VERTEX.xy = VERTEX.xy * v_quad_size;
}


void fragment() {
	vec2 texel_grid = max(round(v_quad_size * pixel_density), vec2(2.0));
	vec2 snapped_uv = (floor(UV * texel_grid) + 0.5) / texel_grid;
	vec2 p = snapped_uv * 2.0 - 1.0;

	float c = cos(v_roll);
	float s = sin(v_roll);
	vec2 rp = vec2(p.x * c - p.y * s, p.x * s + p.y * c);

	float r = length(rp);
	if (r > 1.0) {
		discard;
	}

	// Sample smooth FBM + finite-difference bump for chunky 3D cloud volume
	vec2 n_uv = rp * 0.36 + vec2(v_seed * 5.1, v_seed * 3.3 - TIME * 0.12);
	float n = texture(noise_texture, n_uv).r;
	float nx = texture(noise_texture, n_uv + vec2(0.06, 0.0)).r;
	float ny = texture(noise_texture, n_uv + vec2(0.0, 0.06)).r;

	// Cohesive erosion fade-out: solid cloud early, erodes cleanly inward via noise to 0 pixels!
	float fade_in = smoothstep(0.0, 0.07, v_age);
	float erode_progress = smoothstep(0.28, 0.96, v_age);
	// Shrink effective radius gently as it erodes so wisps pinch away cleanly
	float eff_r = r / max(mix(1.0, 0.42, erode_progress), 0.1);
	float shape = (1.0 - smoothstep(0.18, 0.98, eff_r)) * 1.25 * fade_in - (1.0 - n) * mix(0.20, 0.92, erode_progress);
	if (shape <= 0.08 || v_age >= 0.97) {
		discard;
	}

	// Reconstruct 3D spherical billboard normal + FBM cloud bump in view space
	// and feed it to Godot's real lighting pipeline for cool smoke pixels.
	float z_hemi = sqrt(max(1.0 - dot(p, p), 0.06));
	vec3 bump = vec3((n - nx) * 2.2, (n - ny) * 2.2, 0.0);
	vec3 n_view = normalize(vec3(p.x, p.y, z_hemi) + bump);
	NORMAL = n_view;
	ROUGHNESS = 0.96;
	SPECULAR = 0.0;

	// Base matte smoke albedo (shaded by sun/moon/sky/fire/explosion lights in `light()`)
	float age_lift = smoothstep(0.15, 0.85, v_age) * 0.14;
	float base_g = mix(0.24, 0.42, v_seed) + age_lift;
	vec3 smoke_col = vec3(base_g, base_g * 0.97, base_g * 0.95);

	// Internal radial blast-core lighting: fiery yellow/orange/red bands stay self-lit via EMISSION
	float fire_life = (1.0 - smoothstep(0.0, 0.44, v_age)) * v_warm;
	float blast_facing = clamp(dot(n_view, v_to_blast_view) * 0.65 + 0.45, 0.0, 1.0);
	float fire_band = fire_life * mix(0.45, 1.25, blast_facing);

	if (fire_band > 0.72) {
		ALBEDO = vec3(0.08, 0.06, 0.05);
		EMISSION = vec3(1.00, 0.86, 0.36) * 1.95;
	} else if (fire_band > 0.42) {
		ALBEDO = vec3(0.08, 0.06, 0.05);
		EMISSION = vec3(1.00, 0.46, 0.06) * 1.60;
	} else if (fire_band > 0.20) {
		ALBEDO = vec3(0.10, 0.07, 0.06);
		EMISSION = vec3(0.74, 0.18, 0.03) * 1.20;
	} else {
		// Cool smoke: shaded by BOTH real scene lights (`light()`) and voxel lighting!
		ALBEDO = smoke_col;
		// Apply voxel sky + block light floor so indoor/cave smoke darkens accurately
		// and picks up colored block lights (torches, lamps, fire emitters).
		vec3 v_sky = vec3(u_voxel_light.a * u_sky_light_energy * 0.42 + u_min_cave_ambient);
		vec3 v_block = u_voxel_light.rgb * 0.85;
		EMISSION = smoke_col * (v_sky + v_block);
	}
}


void light() {
	// Quantized 3-step cel shading from real scene lights (sun, moon, explosion flash, fires)
	// Scaled by voxel sky/block visibility so sunlight doesn't punch brightly into dark caves.
	float v_vis = clamp(u_voxel_light.a * 0.9 + max(u_voxel_light.r, max(u_voxel_light.g, u_voxel_light.b)) * 0.8 + 0.12, 0.12, 1.0);
	float ndl = max(dot(NORMAL, LIGHT), 0.0);
	float q = (ndl > 0.62) ? 1.0 : ((ndl > 0.25) ? 0.52 : 0.12);
	DIFFUSE_LIGHT += ALBEDO * LIGHT_COLOR * ATTENUATION * q * v_vis;
}
