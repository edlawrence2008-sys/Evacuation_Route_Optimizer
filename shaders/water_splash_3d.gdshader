shader_type spatial;
render_mode blend_mix, cull_disabled, depth_draw_never;

// Fully procedural semi-3D pixel-art splash shader (Particular-inspired + dynamic physics).
// Shaded with directional/environment lighting and outward-morphed normals.
// Morphs a single unit procedural mesh to match any collider footprint, exact world yaw,
// impact angle, water depth, and mass/velocity energy:
//   UV2.x = 0.0 : Stage 1 outer flared splash crown (exact circle <-> quadrilateral)
//   UV2.x = 0.5 : Stage 2 delayed central rebound plume (Worthington jet)
//   UV2.x = 1.0 : Flat expanding surface ripple ring (exact circle <-> quadrilateral)

uniform float progress : hint_range(0.0, 1.0) = 0.0;
uniform float seed = 0.0;

// Dynamic collider footprint (half-extents in meters) & shape factor:
// squareness = 0.0 -> circle/ellipse (Sphere/Capsule/Cylinder), 1.0 -> exact quadrilateral (BoxShape3D)
uniform vec2 footprint = vec2(0.45, 0.45);
uniform float squareness : hint_range(0.0, 1.0) = 0.0;

// Dynamic physics parameters
uniform float crown_height = 0.70;
uniform float jet_height = 0.95;
// Horizontal velocity in splash-local XZ space (tilts & biases crown forward on oblique entry)
uniform vec2 entry_lean = vec2(0.0, 0.0);
// 0.0 = very shallow puddle (wide/flat spray, minimal rebound), 1.0 = deep water (tall crown + jet)
uniform float depth_factor : hint_range(0.0, 1.0) = 1.0;

uniform sampler2D depth_texture : hint_depth_texture, repeat_disable, filter_nearest;
uniform float proximity_fade_distance : hint_range(0.0, 2.0) = 0.28;

uniform vec4 shallow_water_color : source_color = vec4(0.11, 0.46, 0.74, 0.66);
uniform vec4 deep_water_color : source_color = vec4(0.03, 0.20, 0.48, 0.78);
uniform vec4 mid_foam_color : source_color = vec4(0.46, 0.74, 0.88, 0.82);
uniform vec4 tip_foam_color : source_color = vec4(0.88, 0.95, 0.99, 0.94);

varying float part_id;
varying float stage_p;
varying float dir_bias;


float hash12(vec2 p) {
	vec3 p3 = fract(vec3(p.xyx) * 0.1031);
	p3 += dot(p3, p3.yzx + 33.33);
	return fract((p3.x + p3.y) * p3.z);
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


// Exact projection from unit circle onto unit circle <-> unit square, then scaled by half_ext
vec2 morph_footprint(vec2 unit_dir, vec2 half_ext, float sq) {
	float max_c = max(max(abs(unit_dir.x), abs(unit_dir.y)), 0.0001);
	vec2 box_pt = unit_dir / max_c;
	vec2 shaped = mix(unit_dir, box_pt, clamp(sq, 0.0, 1.0));
	return shaped * half_ext;
}


// Outward normal matching the morphed circle <-> quadrilateral cross-section
vec3 morph_normal(vec2 unit_dir, float sq) {
	vec2 box_n = (abs(unit_dir.x) >= abs(unit_dir.y))
		? vec2(sign(unit_dir.x), 0.0)
		: vec2(0.0, sign(unit_dir.y));
	vec2 n_xz = normalize(mix(unit_dir, box_n, clamp(sq, 0.0, 1.0)));
	return normalize(vec3(n_xz.x, 0.35, n_xz.y));
}


void vertex() {
	part_id = UV2.x;
	float p = clamp(progress, 0.0, 1.0);
	vec2 fp = max(footprint, vec2(0.15));
	float lean_mag = min(length(entry_lean), 1.2);
	vec2 lean_dir = (lean_mag > 0.001) ? (entry_lean / max(length(entry_lean), 0.001)) : vec2(0.0);

	if (part_id > 0.75) {
		// Flat expanding surface ripple ring (footprint-matched)
		stage_p = p;
		dir_bias = 0.0;
		float expand = 1.12 + p * mix(1.75, 2.25, 1.0 - depth_factor);
		vec2 ring_half = fp * expand + vec2(0.24 + p * 0.42);
		VERTEX.x *= ring_half.x;
		VERTEX.z *= ring_half.y;
		VERTEX.xz += entry_lean * (p * 0.25);
		VERTEX.y = 0.024;
		NORMAL = vec3(0.0, 1.0, 0.0);
	} else if (part_id < 0.25) {
		// Stage 1: Outer flared splash crown matching exact collider footprint
		float sp = clamp(p / 0.78, 0.0, 1.0);
		stage_p = sp;
		vec2 unit_xz = normalize(VERTEX.xz + vec2(0.00001, 0.0));
		float align = dot(unit_xz, lean_dir);
		dir_bias = align * lean_mag;

		float rise_p = pow(sp, 0.48);
		float arc = sin(rise_p * 3.14159265);
		float shallow_spread = mix(1.45, 1.0, depth_factor);
		float base_expand = 0.85 + sp * 0.48 * shallow_spread;
		float top_flare = 1.0 + (0.24 + sp * 0.72 * shallow_spread) * UV.y;
		vec2 shaped_xz = morph_footprint(unit_xz, fp, squareness) * base_expand * top_flare;

		float height_mul = crown_height * mix(0.62, 1.0, depth_factor) * (1.0 + max(dir_bias, -0.35) * 0.48);
		VERTEX.xz = shaped_xz + entry_lean * (UV.y * (0.22 + sp * 0.55));
		VERTEX.y = UV.y * height_mul * mix(0.18, 1.0, arc);
		NORMAL = morph_normal(unit_xz, squareness);
	} else {
		// Stage 2: Delayed central rebound plume (Worthington jet)
		float sp = clamp((p - 0.18) / 0.82, 0.0, 1.0);
		stage_p = sp;
		dir_bias = 0.0;
		if (sp <= 0.001 || depth_factor < 0.18) {
			VERTEX = vec3(0.0, -0.2, 0.0);
			NORMAL = vec3(0.0, 1.0, 0.0);
		} else {
			vec2 unit_xz = normalize(VERTEX.xz + vec2(0.00001, 0.0));
			float rise_p = pow(sp, 0.50);
			float arc = sin(rise_p * 3.14159265);
			vec2 jet_fp = min(fp * 0.45, vec2(0.45)) + vec2(0.06);
			float top_flare = 0.72 + (0.18 + sp * 0.52) * UV.y;
			vec2 shaped_xz = morph_footprint(unit_xz, jet_fp, squareness * 0.35) * (0.65 + sp * 0.42) * top_flare;
			float h_mul = jet_height * smoothstep(0.15, 0.85, depth_factor);
			VERTEX.xz = shaped_xz + entry_lean * (UV.y * 0.14);
			VERTEX.y = UV.y * h_mul * arc;
			NORMAL = morph_normal(unit_xz, squareness * 0.35);
		}
	}
}


void fragment() {
	float sp = clamp(stage_p, 0.0, 1.0);
	if (sp <= 0.001 || sp >= 0.99) {
		discard;
	}

	if (part_id > 0.75) {
		// Flat expanding pixel-art ripple ring matching circle <-> quadrilateral footprint
		vec2 centered = UV * 2.0 - 1.0;
		float res = clamp(round(max(footprint.x, footprint.y) * 20.0), 12.0, 28.0);
		vec2 pix = (floor(centered * res) + 0.5) / res;
		float r_circ = length(pix);
		float r_box = max(abs(pix.x), abs(pix.y));
		float r = mix(r_circ, r_box, clamp(squareness, 0.0, 1.0));
		float ring_r = 0.32 + sp * 0.62;
		float ring_w = mix(0.15, 0.055, sp);
		float dist = abs(r - ring_r);
		if (dist > ring_w) {
			discard;
		}
		vec2 ring_cell = floor(centered * res);
		float n = hash12(ring_cell + vec2(seed, floor(sp * 7.0)));
		if (sp > 0.42 && n < (sp - 0.42) * 1.6) {
			discard;
		}
		float ring_core = clamp(1.0 - dist / max(ring_w, 0.001), 0.0, 1.0);
		float ring_bayer = bayer4x4(ring_cell);
		vec3 col = (ring_core > mix(0.45, 0.85, ring_bayer)) ? tip_foam_color.rgb : mid_foam_color.rgb;
		ALBEDO = col;
		EMISSION = col * 0.02;
		ROUGHNESS = 0.18;
		METALLIC = 0.0;
		SPECULAR = 0.55;
		ALPHA = mix(0.76, 0.0, smoothstep(0.52, 1.0, sp));
	} else {
		// Pixel-snapped 3D water crown / rebound plume silhouette
		float perim = max(footprint.x + footprint.y, 0.5);
		float cols = clamp(round(perim * 32.0), 24.0, 64.0);
		float rows = (part_id > 0.25) ? 14.0 : 12.0;
		vec2 cell = floor(vec2(UV.x * cols, UV.y * rows));
		vec2 puv = (cell + 0.5) / vec2(cols, rows);

		float angle = puv.x * 6.2831853;
		float spire_freq = clamp(round(perim * 8.0), 6.0, 16.0);
		float spire = 0.54
			+ 0.22 * sin(angle * spire_freq + seed * 6.28)
			+ 0.14 * cos(angle * spire_freq * 2.0 - seed * 3.14)
			+ 0.10 * (hash12(vec2(cell.x, seed)) - 0.5)
			+ clamp(dir_bias * 0.16, -0.12, 0.18);

		float top_cut = spire * (1.0 - smoothstep(0.38, 1.0, sp) * 0.68);
		float bottom_lift = smoothstep(0.30, 0.95, sp) * 0.76;

		float hole_noise = hash12(cell + vec2(seed * 13.7, floor(sp * 8.0)));
		bool in_body = (puv.y <= top_cut) && (puv.y >= bottom_lift);
		bool is_droplet = (puv.y > top_cut)
			&& (puv.y < top_cut + 0.28)
			&& (hole_noise > mix(0.70, 0.93, sp));

		if (!in_body && !is_droplet) {
			discard;
		}
		if (in_body && sp > 0.48 && hole_noise < (sp - 0.48) * 1.55) {
			discard;
		}

		float rim = clamp((puv.y - bottom_lift) / max(top_cut - bottom_lift, 0.05), 0.0, 1.0);
		vec4 water_col = mix(shallow_water_color, deep_water_color, clamp(depth_factor, 0.0, 1.0));
		float streak = 0.5 + 0.5 * sin(angle * (spire_freq * 1.5) + seed * 4.1);
		float foam_t = clamp(rim * 0.86 + streak * 0.16 - 0.06, 0.0, 1.0);
		float bayer = bayer4x4(cell);

		vec3 col = water_col.rgb;
		float band_alpha = water_col.a;
		if (is_droplet || foam_t > mix(0.70, 0.88, bayer)) {
			col = tip_foam_color.rgb;
			band_alpha = tip_foam_color.a;
		} else if (foam_t > mix(0.34, 0.62, bayer)) {
			col = mid_foam_color.rgb;
			band_alpha = mid_foam_color.a;
		}
		float alpha = band_alpha * (1.0 - smoothstep(0.65, 1.0, sp));

		// 4-step quantized proximity fade where splash crowns meet walls/floors
		float raw_depth = textureLod(depth_texture, SCREEN_UV, 0.0).r;
		vec4 scene_view = INV_PROJECTION_MATRIX * vec4(SCREEN_UV * 2.0 - 1.0, raw_depth, 1.0);
		scene_view.xyz /= scene_view.w;
		float depth_diff = max(-scene_view.z - (-VERTEX.z), 0.0);
		float prox = clamp(
			floor(smoothstep(0.0, max(proximity_fade_distance, 0.01), depth_diff) * 4.0) / 3.0,
			0.0,
			1.0
		);
		alpha *= prox;
		if (alpha <= 0.01) {
			discard;
		}

		ALBEDO = col;
		EMISSION = col * 0.02;
		ROUGHNESS = 0.16;
		METALLIC = 0.0;
		SPECULAR = 0.65;
		ALPHA = clamp(alpha, 0.0, 1.0);
	}
}
