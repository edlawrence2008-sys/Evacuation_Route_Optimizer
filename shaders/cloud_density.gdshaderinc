// Shared analytical *Create: Sky*-style voxel cloud field.
// Zero 3D compute textures (Godot Mobile compatible) and reusable directly by
// Phase 3 ground cloud shadows for zero-mismatch alignment.

float cloud_hash21(vec2 p) {
	p = fract(p * vec2(123.34, 456.21));
	p += dot(p, p + 45.32);
	return fract(p.x * p.y);
}

float cloud_noise2(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	float a = cloud_hash21(i);
	float b = cloud_hash21(i + vec2(1.0, 0.0));
	float c = cloud_hash21(i + vec2(0.0, 1.0));
	float d = cloud_hash21(i + vec2(1.0, 1.0));
	return mix(mix(a, b, f.x), mix(c, d, f.x), f.y);
}

float cloud_fbm2(vec2 p) {
	float v = 0.0;
	float a = 0.5;
	// Rotation matrix breaks axis-aligned value-noise grid seams/tiling edges.
	mat2 rot = mat2(vec2(0.80, 0.60), vec2(-0.60, 0.80));
	for (int i = 0; i < 3; i++) {
		v += a * cloud_noise2(p);
		p = rot * p * 2.03 + vec2(17.1, 31.7);
		a *= 0.5;
	}
	return v / 0.875;
}

// Returns voxel column (base_layer, top_layer_exclusive) in [0..layers].
// Empty sky returns ivec2(0, -1).
ivec2 cloud_column_bounds(
	ivec2 cell_xz,
	int layers,
	float voxel_size,
	float coverage,
	float noise_scale
) {
	vec2 uv = vec2(cell_xz) * voxel_size * noise_scale;
	// Organic domain warp (mirrors Create: Sky cloud_shape.glsl) eliminates grid lines.
	vec2 warp = vec2(
		cloud_noise2(uv * 0.55 + vec2(5.2, 1.3)),
		cloud_noise2(uv * 0.55 + vec2(-3.7, 9.1))
	) - 0.5;
	vec2 wuv = uv + warp * 1.15;

	// Broad weather mask carves wide clear-sky corridors between chunky cumulus banks.
	float macro = cloud_fbm2(wuv * 0.48 + vec2(3.7, -5.1));
	float detail = cloud_fbm2(wuv * 1.35 + vec2(-2.3, 4.9));
	float field = macro * 0.72 + detail * 0.28;

	// Calibrated to normalized FBM distribution (mean ~0.50, std ~0.11):
	// coverage 0.12 -> sparse (~12%), 0.26 -> sunny cumulus (~26%), 0.38 -> rich (~42%).
	float threshold = mix(0.62, 0.38, clamp(coverage, 0.0, 1.0));
	float raw = (field - threshold) / max(0.82 - threshold, 0.15);
	if (raw <= 0.0) {
		return ivec2(0, -1);
	}

	// Crisp flat/slightly-undercut base, chunky stepped cumulus dome top.
	int base_l = raw > 0.35 ? 0 : 1;
	int top_l = clamp(base_l + int(ceil(raw * float(layers) * 1.25)), base_l + 1, layers);
	return ivec2(base_l, top_l);
}

// Fast exact voxel occupancy test in integer cloud-grid space.
bool cloud_is_solid(
	ivec3 cell,
	int layers,
	float voxel_size,
	float coverage,
	float noise_scale
) {
	if (cell.y < 0 || cell.y >= layers) {
		return false;
	}
	ivec2 bounds = cloud_column_bounds(cell.xz, layers, voxel_size, coverage, noise_scale);
	return cell.y >= bounds.x && cell.y < bounds.y;
}

// Continuous [0..1] column density helper for Phase 3 ground shadows.
float cloud_column_density(
	vec2 world_xz,
	vec2 wind_offset,
	float voxel_size,
	float coverage,
	float noise_scale
) {
	ivec2 cell_xz = ivec2(floor((world_xz + wind_offset) / max(voxel_size, 1.0)));
	ivec2 bounds = cloud_column_bounds(cell_xz, 6, voxel_size, coverage, noise_scale);
	if (bounds.y <= bounds.x) {
		return 0.0;
	}
	return clamp(float(bounds.y - bounds.x) / 6.0, 0.0, 1.0);
}

// PlanetSmith-style analytical cloud shadow factor in [0.15..1.0] (1.0 = full sun).
// Projects `world_pos` along `sun_dir` up to `cloud_base` and averages 4 sub-voxel
// offset taps for softly feathered moving shadows.
float cloud_shadow_factor(
	vec3 world_pos,
	vec2 wind_offset,
	vec4 params,
	vec3 sun_dir,
	float strength
) {
	float cloud_base = params.x;
	if (strength <= 0.001 || sun_dir.y <= 0.04 || world_pos.y >= cloud_base) {
		return 1.0;
	}
	float voxel_size = max(params.y, 1.0);
	float coverage = params.z;
	float noise_scale = params.w;
	float t = (cloud_base - world_pos.y) / max(sun_dir.y, 0.18);
	vec2 proj_xz = world_pos.xz + sun_dir.xz * min(t, 1200.0);
	float r = voxel_size * 0.45;
	float s = (
		cloud_column_density(proj_xz + vec2(-r, -r), wind_offset, voxel_size, coverage, noise_scale) +
		cloud_column_density(proj_xz + vec2( r, -r), wind_offset, voxel_size, coverage, noise_scale) +
		cloud_column_density(proj_xz + vec2(-r,  r), wind_offset, voxel_size, coverage, noise_scale) +
		cloud_column_density(proj_xz + vec2( r,  r), wind_offset, voxel_size, coverage, noise_scale)
	) * 0.25;
	float sun_fade = smoothstep(0.04, 0.22, sun_dir.y);
	return 1.0 - smoothstep(0.03, 0.42, s) * clamp(strength, 0.0, 0.85) * sun_fade;
}
