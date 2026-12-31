shader_type spatial;
render_mode unshaded, cull_front, depth_draw_never, blend_mix,
	shadows_disabled, fog_disabled;

// Analytical 3D Voxel DDA *Create: Sky*-style clouds (Godot Mobile compatible).
// - Zero 3D compute textures, zero IGN grain, razor-sharp cube edges
// - Solid first-hit Amanatides & Woo DDA traversal
// - Exact Create: Sky directional face shading (top 1.0, bottom 0.7, X 0.9, Z 0.8)
// - Cheap neighbor sun-shadow & sky AO -> 3-tone (uShadeDeep / uShadeLight / uLitColor)
// - Forward-scattered sun glow + smooth horizon haze blend

#include "res://shaders/cloud_density.gdshaderinc"

uniform float u_cloud_base = 128.0;
uniform float u_cloud_thickness = 48.0;
uniform float u_voxel_size = 16.0;
uniform float u_noise_scale = 0.0028;
uniform float u_coverage : hint_range(0.05, 0.85) = 0.26;
uniform vec2 u_wind_offset = vec2(0.0, 0.0);
uniform float u_max_distance = 1100.0;
uniform float u_fade_start = 620.0;
uniform int u_steps = 96;

uniform vec3 u_sun_dir = vec3(0.45, 0.78, 0.42);
uniform vec3 u_lit_color : source_color = vec3(1.0, 0.98, 0.95);
uniform vec3 u_shade_color : source_color = vec3(0.56, 0.66, 0.80);
uniform vec3 u_horizon_color : source_color = vec3(0.66, 0.85, 0.98);
uniform float u_cloud_opacity : hint_range(0.1, 1.0) = 0.96;
uniform float u_silver_lining : hint_range(0.0, 2.0) = 0.45;
uniform float u_storm_flash : hint_range(0.0, 4.0) = 0.0;
uniform vec3 u_storm_flash_color : source_color = vec3(0.82, 0.88, 1.0);

varying vec3 v_world_pos;

void vertex() {
	v_world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

vec3 shade_cloud_voxel(
	ivec3 cell,
	vec3 n,
	vec3 rd,
	vec3 sun_d,
	int layers,
	float vs_xz
) {
	// Exact Create: Sky face brightness hierarchy
	float face = n.y > 0.5 ? 1.0 : (n.y < -0.5 ? 0.7 : (abs(n.x) > 0.5 ? 0.9 : 0.8));

	// Cheap 2-tap sun occlusion toward the sun + 1 upward sky check (no 3D lightmap needed)
	ivec3 sun_step = ivec3(
		sun_d.x > 0.25 ? 1 : (sun_d.x < -0.25 ? -1 : 0),
		sun_d.y > 0.15 ? 1 : (sun_d.y < -0.15 ? -1 : 0),
		sun_d.z > 0.25 ? 1 : (sun_d.z < -0.25 ? -1 : 0)
	);
	float occ = 0.0;
	if (cloud_is_solid(cell + sun_step, layers, vs_xz, u_coverage, u_noise_scale)) {
		occ += 0.55;
	}
	if (cloud_is_solid(cell + sun_step * 2, layers, vs_xz, u_coverage, u_noise_scale)) {
		occ += 0.35;
	}
	float sun_vis = clamp(1.0 - occ, 0.0, 1.0);

	// Upward sky visibility + local openness approximation
	float sky_open = cloud_is_solid(cell + ivec3(0, 1, 0), layers, vs_xz, u_coverage, u_noise_scale) ? 0.55 : 1.0;
	if (n.y < -0.5) {
		sky_open *= 0.78;
	}

	// Forward sun glow (matches Create: Sky cloud_march.glsl pow(dot, 8.0))
	float forward = pow(max(dot(rd, sun_d), 0.0), 8.0) * u_silver_lining;
	float sun_up = smoothstep(-0.06, 0.18, sun_d.y);
	float facing = clamp(dot(n, sun_d) * 0.5 + 0.62, 0.2, 1.0);
	float lit = clamp(sun_vis * max(facing, forward) * face * 1.18, 0.0, 1.0) * sun_up;

	// Create: Sky 3-tone shading ramp: deep shadow -> light cool shade -> warm sunlit face
	vec3 shade_deep = u_shade_color * 0.72;
	vec3 shade_light = u_shade_color * 1.18;
	vec3 col = mix(mix(shade_deep, shade_light, sky_open * face), u_lit_color, lit);

	if (u_storm_flash > 0.001) {
		col += u_storm_flash_color * u_storm_flash * 0.35;
	}
	return col;
}

void fragment() {
	float vs_xz = max(u_voxel_size, 4.0);
	float vs_y = max(vs_xz * 0.5, 2.0);
	int layers = clamp(int(round(u_cloud_thickness / vs_y)), 2, 10);
	float y_min = u_cloud_base;
	float y_max = u_cloud_base + float(layers) * vs_y;

	vec3 ro_world = CAMERA_POSITION_WORLD;
	vec3 rd_world = normalize(v_world_pos - ro_world);

	// Exact ray-slab intersection against [y_min, y_max]
	float t_enter = 0.0;
	float t_exit = u_max_distance;
	if (abs(rd_world.y) < 1e-5) {
		if (ro_world.y < y_min || ro_world.y > y_max) {
			discard;
		}
	} else {
		float t0 = (y_min - ro_world.y) / rd_world.y;
		float t1 = (y_max - ro_world.y) / rd_world.y;
		t_enter = max(min(t0, t1), 0.0);
		t_exit = min(max(t0, t1), u_max_distance);
	}

	if (t_enter >= t_exit || t_enter >= u_max_distance) {
		discard;
	}

	// Transform ray into unit voxel-grid coordinates (with wind drift on XZ)
	vec3 ro = vec3(
		(ro_world.x + u_wind_offset.x) / vs_xz,
		(ro_world.y - y_min) / vs_y,
		(ro_world.z + u_wind_offset.y) / vs_xz
	);
	vec3 rd = normalize(vec3(rd_world.x / vs_xz, rd_world.y / vs_y, rd_world.z / vs_xz));
	float scale_world = length(vec3(rd.x * vs_xz, rd.y * vs_y, rd.z * vs_xz));
	float t_enter_g = t_enter / max(scale_world, 1e-5);
	float t_exit_g = t_exit / max(scale_world, 1e-5);

	vec3 p = ro + rd * (t_enter_g + 1e-4);
	ivec3 cell = ivec3(floor(p));
	ivec3 step_dir = ivec3(
		rd.x >= 0.0 ? 1 : -1,
		rd.y >= 0.0 ? 1 : -1,
		rd.z >= 0.0 ? 1 : -1
	);
	vec3 inv_rd = vec3(
		abs(rd.x) > 1e-6 ? 1.0 / abs(rd.x) : 1e8,
		abs(rd.y) > 1e-6 ? 1.0 / abs(rd.y) : 1e8,
		abs(rd.z) > 1e-6 ? 1.0 / abs(rd.z) : 1e8
	);
	vec3 next_boundary = vec3(cell) + vec3(
		rd.x >= 0.0 ? 1.0 : 0.0,
		rd.y >= 0.0 ? 1.0 : 0.0,
		rd.z >= 0.0 ? 1.0 : 0.0
	);
	vec3 t_max = abs(next_boundary - p) * inv_rd + t_enter_g;

	// Initial entry face normal (if ray started outside the slab)
	vec3 hit_normal = vec3(0.0, rd_world.y >= 0.0 ? -1.0 : 1.0, 0.0);
	float curr_t_g = t_enter_g;
	float hit_t_world = -1.0;
	int max_steps = clamp(u_steps, 24, 128);

	for (int i = 0; i < max_steps; i++) {
		if (cell.y >= 0 && cell.y < layers) {
			if (cloud_is_solid(cell, layers, vs_xz, u_coverage, u_noise_scale)) {
				hit_t_world = curr_t_g * scale_world;
				break;
			}
		} else if ((cell.y < 0 && step_dir.y < 0) || (cell.y >= layers && step_dir.y > 0)) {
			break;
		}

		// Step to next voxel boundary (Amanatides & Woo DDA)
		if (t_max.x <= t_max.y && t_max.x <= t_max.z) {
			if (t_max.x > t_exit_g) {
				break;
			}
			curr_t_g = t_max.x;
			cell.x += step_dir.x;
			t_max.x += inv_rd.x;
			hit_normal = vec3(-float(step_dir.x), 0.0, 0.0);
		} else if (t_max.y <= t_max.z) {
			if (t_max.y > t_exit_g) {
				break;
			}
			curr_t_g = t_max.y;
			cell.y += step_dir.y;
			t_max.y += inv_rd.y;
			hit_normal = vec3(0.0, -float(step_dir.y), 0.0);
		} else {
			if (t_max.z > t_exit_g) {
				break;
			}
			curr_t_g = t_max.z;
			cell.z += step_dir.z;
			t_max.z += inv_rd.z;
			hit_normal = vec3(0.0, 0.0, -float(step_dir.z));
		}
	}

	if (hit_t_world < 0.0 || hit_t_world >= u_max_distance) {
		discard;
	}

	float dist_fade = 1.0 - smoothstep(u_fade_start, u_max_distance, hit_t_world);
	if (dist_fade <= 0.01) {
		discard;
	}

	vec3 sun_d = normalize(u_sun_dir);
	vec3 col = shade_cloud_voxel(cell, hit_normal, rd_world, sun_d, layers, vs_xz);
	// Soft horizon haze blend into sky horizon color (Create: Sky style)
	float haze = (1.0 - exp(-hit_t_world / max(u_max_distance * 0.72, 1.0))) * 0.65;
	col = mix(col, u_horizon_color, haze);

	ALBEDO = col;
	ALPHA = clamp(u_cloud_opacity * dist_fade, 0.0, 1.0);
}
