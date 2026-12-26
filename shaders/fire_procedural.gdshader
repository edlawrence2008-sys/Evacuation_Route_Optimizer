shader_type spatial;

// Crisp opaque-cutout procedural pixelated VFire shader (Mobile-optimized).
// Uses pure `discard` without writing `ALPHA` so Godot keeps the material in
// the opaque depth-writing pass (`depth_draw_opaque`), guaranteeing 100%
// hardware Z-buffer sorting across all intersecting 3D flame planes.
//
// Zero vertex scaling: every texel stays a true 1/16 m x 1/16 m square matching
// voxel blocks and water_surface.gdshader. Fuel lifecycle, inferno roar, and
// flickering are driven 100% procedurally by drawing more or fewer pixel rows
// and shifting the blackbody temperature threshold — never squashing the mesh.
//
// INSTANCE_CUSTOM layout:
//   x : deterministic cell phase/seed (0..1)
//   y : normalized fuel/intensity (0.14..1.0)
//   z : neighbor_heat (0.0..1.0 from 0..4 adjacent burning blocks)
//   w : signed flammability (+0.05..1.0 = top flame, -0.05..-1.0 = side flame)
// UV2.x : plane index (0.0, 0.25 = inner tall planes; 0.5, 0.75 = outer planes)

render_mode unshaded, depth_draw_opaque, cull_disabled;

// Synced with foliage_sway.gdshader & wind_streaks.gdshader
global uniform vec3 player_world_pos;
global uniform vec3 npc_push_pos_0;
global uniform vec3 npc_push_pos_1;
global uniform vec3 npc_push_pos_2;
global uniform vec3 npc_push_pos_3;

uniform vec2 wind_direction = vec2(1.0, 0.35);
uniform float gust_scale = 0.045;
uniform float gust_speed = 0.55;
uniform float wind_lean_strength : hint_range(0.0, 1.0) = 0.28;
uniform float draft_push_radius : hint_range(0.5, 4.0) = 2.0;
uniform float draft_push_strength : hint_range(0.0, 1.2) = 0.40;

// Exact 1/16 m square texels on a 1.0 m x 1.5 m quad
uniform vec2 pixel_grid = vec2(16.0, 24.0);
uniform float rise_speed : hint_range(0.2, 4.0) = 0.75;
uniform float step_fps : hint_range(0.0, 60.0) = 8.0;
uniform float hdr_boost : hint_range(1.0, 3.0) = 1.65;

// Pure incandescent fire palette matching fire.png + VFire energy
uniform vec3 core_color : source_color = vec3(1.00, 0.98, 0.78);   // blazing white-yellow
uniform vec3 bright_color : source_color = vec3(1.00, 0.80, 0.20); // luminous gold-yellow
uniform vec3 mid_color : source_color = vec3(1.00, 0.44, 0.06);    // vivid tangerine-orange
uniform vec3 outer_color : source_color = vec3(0.86, 0.18, 0.03);  // hot red-orange wisps

varying float v_phase;
varying float v_intensity;
varying float v_neighbor_heat;
varying float v_plane_id;
varying float v_gust;
varying float v_draft_shift;


float hash12(vec2 p) {
	vec3 p3 = fract(vec3(p.xyx) * 0.1031);
	p3 += dot(p3, p3.yzx + 33.33);
	return fract((p3.x + p3.y) * p3.z);
}


float value_noise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	vec2 u = f * f * (3.0 - 2.0 * f);
	float a = hash12(i);
	float b = hash12(i + vec2(1.0, 0.0));
	float c = hash12(i + vec2(0.0, 1.0));
	float d = hash12(i + vec2(1.0, 1.0));
	return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}


float bayer4x4(vec2 cell) {
	ivec2 bp = ivec2(mod(cell, 4.0));
	int bidx = (bp.y & 3) * 4 + (bp.x & 3);
	if (bidx == 0) return 0.0 / 16.0;
	if (bidx == 1) return 8.0 / 16.0;
	if (bidx == 2) return 2.0 / 16.0;
	if (bidx == 3) return 10.0 / 16.0;
	if (bidx == 4) return 12.0 / 16.0;
	if (bidx == 5) return 4.0 / 16.0;
	if (bidx == 6) return 14.0 / 16.0;
	if (bidx == 7) return 6.0 / 16.0;
	if (bidx == 8) return 3.0 / 16.0;
	if (bidx == 9) return 11.0 / 16.0;
	if (bidx == 10) return 1.0 / 16.0;
	if (bidx == 11) return 9.0 / 16.0;
	if (bidx == 12) return 15.0 / 16.0;
	if (bidx == 13) return 7.0 / 16.0;
	if (bidx == 14) return 13.0 / 16.0;
	return 5.0 / 16.0;
}


vec2 entity_draft_xz(vec3 origin, vec3 actor_pos, float radius) {
	vec3 diff = origin - actor_pos;
	if (abs(diff.y) > 2.2) {
		return vec2(0.0);
	}
	float dist_sq = dot(diff.xz, diff.xz);
	float r_sq = radius * radius;
	if (dist_sq >= r_sq || dist_sq < 0.0004) {
		return vec2(0.0);
	}
	float dist = sqrt(dist_sq);
	float falloff = 1.0 - (dist / radius);
	return (diff.xz / dist) * (falloff * falloff);
}


void vertex() {
	v_phase = INSTANCE_CUSTOM.x;
	v_intensity = clamp(INSTANCE_CUSTOM.y, 0.14, 1.0);
	v_neighbor_heat = clamp(INSTANCE_CUSTOM.z, 0.0, 1.0);
	bool is_side = INSTANCE_CUSTOM.w < 0.0;
	v_plane_id = UV2.x;

	vec3 inst_origin = MODEL_MATRIX[3].xyz;
	vec2 wdir = normalize(wind_direction + vec2(0.0001, 0.0));

	// Synced traveling gust field (matches foliage_sway & wind_streaks)
	vec2 gust_uv = inst_origin.xz * gust_scale - wdir * TIME * gust_speed;
	float g_broad = value_noise(gust_uv);
	float g_detail = value_noise(gust_uv * 2.3 + vec2(7.1, 13.7));
	v_gust = smoothstep(0.20, 0.88, mix(g_broad, g_detail, 0.3));

	// Air-draft push from player and nearby evacuating NPCs
	vec2 draft_world = entity_draft_xz(inst_origin, player_world_pos, draft_push_radius) * 1.15;
	draft_world += entity_draft_xz(inst_origin, npc_push_pos_0, draft_push_radius);
	draft_world += entity_draft_xz(inst_origin, npc_push_pos_1, draft_push_radius);
	draft_world += entity_draft_xz(inst_origin, npc_push_pos_2, draft_push_radius);
	draft_world += entity_draft_xz(inst_origin, npc_push_pos_3, draft_push_radius);
	v_draft_shift = min(length(draft_world), 1.4);

	// No vertex scaling! Only gentle wind/draft bending so texels stay exact 1/16 m squares.
	float tip = clamp(UV.y, 0.0, 1.0);
	float tip2 = tip * tip;
	float t = TIME * (1.35 + v_gust * 0.55) + v_phase * 31.7;

	mat3 rot_only = mat3(
		normalize(MODEL_MATRIX[0].xyz),
		normalize(MODEL_MATRIX[1].xyz),
		normalize(MODEL_MATRIX[2].xyz)
	);
	float lean_mul = is_side ? 0.25 : 1.0;
	vec2 total_lean_world = (
		wdir * ((0.10 + v_gust * 0.90) * wind_lean_strength * mix(0.85, 1.20, v_neighbor_heat))
		+ draft_world * draft_push_strength
	) * lean_mul;
	vec3 lean_local = transpose(rot_only) * vec3(total_lean_world.x, 0.0, total_lean_world.y);

	float sway_x = sin(t + v_plane_id * 3.1) * 0.035;
	float sway_z = cos(t * 0.85 + v_phase * 6.283) * 0.030;

	VERTEX.x += (lean_local.x + sway_x) * tip2;
	VERTEX.z += (lean_local.z + sway_z) * tip2;
}


void fragment() {
	float t = (step_fps > 0.5) ? (floor(TIME * step_fps) / step_fps) : TIME;
	float seed = v_phase * 53.7 + v_plane_id * 23.3;

	vec2 grid = max(pixel_grid, vec2(8.0));
	vec2 cell = floor(UV * grid);
	vec2 puv = (cell + 0.5) / grid;

	float eff_rise = rise_speed * (1.0 + v_gust * 0.30 + v_neighbor_heat * 0.18);
	float dx = abs(puv.x - 0.5) * 2.0;

	// Weighty 1-step domain warp in clean 2D UV space
	float warp = value_noise(vec2(puv.x * 2.6 + seed, puv.y * 2.4 - t * eff_rise * 0.50));
	float wx = (warp - 0.5) * 0.42 * (0.25 + puv.y * 0.85);
	float wy = (warp - 0.5) * 0.18;

	float n1 = value_noise(vec2(puv.x * 3.6 + wx + seed, puv.y * 3.2 - t * eff_rise + wy));
	float n2 = value_noise(vec2(puv.x * 7.2 - wx * 1.1 + seed * 1.7, puv.y * 6.4 - t * eff_rise * 1.22));
	float turb = n1 * 0.65 + n2 * 0.35;

	// Procedural height reach on the fixed pixel grid (draws fewer/more rows, zero scaling!):
	//   - Dying / low fuel: draws only bottom ~4-6 pixel rows of sputtering embers/licks
	//   - Normal single block: draws ~12-15 pixel rows
	//   - Surrounded inferno: climbs up to ~19-23 pixel rows
	//   - Outer planes (v_plane_id >= 0.45) naturally lick slightly lower than inner core
	float plane_cap = (v_plane_id >= 0.45) ? 0.78 : 1.0;
	float base_reach = mix(0.24, 0.64, smoothstep(0.14, 0.90, v_intensity));
	float inferno_reach = base_reach + v_neighbor_heat * 0.30 * smoothstep(0.20, 0.80, v_intensity);

	float tongue_wave = 0.55
		+ 0.25 * sin(puv.x * 10.5 + seed * 2.3 + sin(t * 0.85 + seed) * 0.8)
		+ 0.20 * cos(puv.x * 17.0 - t * 0.70 + seed * 4.1);
	float max_h = clamp(inferno_reach * plane_cap * (0.72 + 0.36 * tongue_wave), 0.18, 0.96);

	// Normalized height within this flame's current procedural reach
	float rel_y = clamp(puv.y / max(max_h, 0.01), 0.0, 1.5);

	// Width also narrows procedurally as fuel dies down (leaving sparse sputtering licks)
	float fuel_width = mix(0.68, 1.0, smoothstep(0.14, 0.70, v_intensity)) * mix(0.95, 1.08, v_neighbor_heat);
	float taper = mix(0.94, 0.24, pow(clamp(rel_y, 0.0, 1.0), 0.85)) * fuel_width;
	float side_mask = 1.0 - smoothstep(taper * 0.42, taper, dx);
	float vert_mask = 1.0 - smoothstep(0.0, 1.0, rel_y);

	// Base anchor weakens at very low fuel so dying fires break into separate small licks
	float base_anchor = (1.0 - smoothstep(0.0, 0.16, puv.y))
		* (1.0 - smoothstep(0.45 * fuel_width, 0.94 * fuel_width, dx))
		* mix(0.16, 0.44, v_intensity);

	float shape = side_mask * vert_mask * 1.18 + base_anchor;

	// Carve jagged licking tongues & hollow pockets; higher erosion at low fuel makes sputtering gaps
	float erode_strength = mix(0.32, 0.82, pow(clamp(rel_y, 0.0, 1.0), 0.70)) + (1.0 - v_intensity) * 0.22;
	float heat = shape - (1.0 - turb) * erode_strength;
	heat += turb * turb * (0.24 + v_gust * 0.10 + v_neighbor_heat * 0.08) * side_mask * (1.0 - clamp(rel_y, 0.0, 1.0) * 0.45);
	// Cooling shift: dying fires lose their white-yellow core and burn down to orange/red embers
	heat *= mix(0.62, 1.12, v_intensity);

	float bayer = bayer4x4(cell);
	float d_heat = heat + (bayer - 0.5) * 0.05;

	vec3 col = vec3(0.0);
	if (d_heat < 0.20) {
		bool is_spark = false;
		// Slow, readable wind-blown rising 1-texel embers above the active tongues
		if (puv.y > max_h * 0.40 && puv.y < min(max_h + 0.34, 0.98) && dx < 0.74) {
			float drift = floor(puv.y * (v_gust * 2.8 + v_draft_shift * 2.0));
			vec2 spark_cell = vec2(cell.x - drift, floor(cell.y - t * (2.2 + v_gust * 1.0) + seed * 5.0));
			float sn = hash12(spark_cell + vec2(seed * 3.1, 1.7));
			float spark_thresh = mix(0.990, 0.968, clamp(v_intensity * 0.65 + v_neighbor_heat * 0.25 + v_gust * 0.16, 0.0, 1.0));
			if (sn > spark_thresh) {
				float hot = step(0.985, sn);
				col = mix(mid_color * 1.25, core_color * 1.45, hot);
				is_spark = true;
			}
		}
		if (!is_spark) {
			discard;
		}
	} else {
		float gust_hdr = hdr_boost * (1.0 + v_gust * 0.15 + v_neighbor_heat * 0.12);
		if (d_heat >= 0.78) {
			col = core_color * gust_hdr;
		} else if (d_heat >= 0.54) {
			col = bright_color * 1.28;
		} else if (d_heat >= 0.34) {
			col = mid_color * 1.12;
		} else {
			col = outer_color * 1.02;
		}
	}

	// Intentionally do NOT write ALPHA: pure `discard` cutout keeps the shader
	// in the opaque Z-writing pass so intersecting 3D planes depth-sort cleanly.
	ALBEDO = col;
}
