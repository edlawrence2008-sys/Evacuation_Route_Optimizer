#include "terrain_native.h"

#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/color.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/packed_color_array.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>
#include <godot_cpp/variant/packed_vector2_array.hpp>
#include <godot_cpp/variant/packed_vector3_array.hpp>
#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <vector>

using namespace godot;

namespace {

inline float lerpf_c(float a, float b, float t) {
	return a + (b - a) * t;
}

inline int32_t hash_coords(int64_t seed_value, int64_t x, int64_t z, int64_t salt) {
	uint64_t h = static_cast<uint64_t>(
			seed_value * 374761393LL
			+ x * 668265263LL
			+ z * 2147483647LL
			+ salt * 1274126177LL);
	h &= 0xFFFFFFFFULL;
	h = ((h ^ (h >> 13)) * 1274126177ULL) & 0xFFFFFFFFULL;
	h = h ^ (h >> 16);
	return static_cast<int32_t>(h & 0x7FFFFFFFULL);
}

inline float lattice(int32_t seed, int32_t x, int32_t z, int32_t salt) {
	const int32_t h = hash_coords(seed, x, z, static_cast<int64_t>(salt) * 7919LL);
	return static_cast<float>(h & 0xFFFF) / 65535.0f;
}

inline float value_noise(int32_t seed, float x, float z, int32_t salt) {
	const int32_t x0 = static_cast<int32_t>(std::floor(x));
	const int32_t z0 = static_cast<int32_t>(std::floor(z));
	float tx = x - static_cast<float>(x0);
	float tz = z - static_cast<float>(z0);

	tx = tx * tx * (3.0f - 2.0f * tx);
	tz = tz * tz * (3.0f - 2.0f * tz);

	const float v00 = lattice(seed, x0, z0, salt);
	const float v10 = lattice(seed, x0 + 1, z0, salt);
	const float v01 = lattice(seed, x0, z0 + 1, salt);
	const float v11 = lattice(seed, x0 + 1, z0 + 1, salt);

	return lerpf_c(lerpf_c(v00, v10, tx), lerpf_c(v01, v11, tx), tz);
}

inline float fbm_float(
		int32_t seed,
		float x,
		float z,
		float scale_inv,
		int32_t octaves,
		float persistence,
		float lacunarity) {
	float frequency = 1.0f;
	float octave_amplitude = 1.0f;
	float total = 0.0f;
	float normaliser = 0.0f;
	const int32_t oct_count = std::max<int32_t>(1, octaves);
	const float pers = std::clamp(persistence, 0.0f, 1.0f);
	const float lac = std::max(1.0f, lacunarity);

	for (int32_t octave = 0; octave < oct_count; ++octave) {
		total += octave_amplitude * value_noise(
				seed,
				x * frequency * scale_inv,
				z * frequency * scale_inv,
				octave);
		normaliser += octave_amplitude;
		octave_amplitude *= pers;
		frequency *= lac;
	}

	return total / std::max(normaliser, 0.0001f);
}

} // namespace

void TerrainNative::_bind_methods() {
	ClassDB::bind_method(
			D_METHOD("generate_chunk_heights",
					"chunk",
					"seed",
					"base_height",
					"amplitude",
					"scale",
					"octaves",
					"persistence",
					"lacunarity",
					"ridge_amount",
					"warp_strength",
					"mountain_boost",
					"terrace_steps",
					"enforce_walkable_slope"),
			&TerrainNative::generate_chunk_heights);

	ClassDB::bind_method(
			D_METHOD("generate_span_heights",
					"origin_x",
					"origin_z",
					"span",
					"seed",
					"base_height",
					"amplitude",
					"scale",
					"octaves",
					"persistence",
					"lacunarity",
					"ridge_amount",
					"warp_strength",
					"mountain_boost",
					"terrace_steps",
					"enforce_walkable_slope"),
			&TerrainNative::generate_span_heights);

	ClassDB::bind_method(
			D_METHOD("generate_stepped_heights",
					"origin_x",
					"origin_z",
					"span",
					"step",
					"seed",
					"base_height",
					"amplitude",
					"scale",
					"octaves",
					"persistence",
					"lacunarity",
					"ridge_amount",
					"warp_strength",
					"mountain_boost",
					"terrace_steps",
					"enforce_walkable_slope"),
			&TerrainNative::generate_stepped_heights);

	ClassDB::bind_method(
			D_METHOD("build_chunk_sections",
					"heights",
					"min_y",
					"max_y",
					"column_depth",
					"world_depth_enabled",
					"world_depth_y",
					"surface_packed",
					"subsurface_packed",
					"bedrock_packed",
					"step_slab_packed"),
			&TerrainNative::build_chunk_sections);

	ClassDB::bind_method(
			D_METHOD("mesh_lod_snapshot",
					"snap_items",
					"origin",
					"dims",
					"snap_dims",
					"cell_size",
					"step",
					"item_colors",
					"item_opaque",
					"palette_colors"),
			&TerrainNative::mesh_lod_snapshot);

	ClassDB::bind_method(
			D_METHOD("mesh_lod_columns",
					"col_top",
					"col_bot",
					"surf_items",
					"sub_items",
					"grid_span",
					"origin_xz",
					"step",
					"cell_size",
					"item_colors",
					"item_opaque",
					"palette_colors"),
			&TerrainNative::mesh_lod_columns);

	ClassDB::bind_method(
			D_METHOD("mesh_lod0_cubes",
					"snap_items",
					"snap_opaque",
					"snap_colors",
					"origin",
					"dims",
					"snap_origin",
					"snap_dims",
					"cell_size",
					"item_is_cube",
					"item_is_opaque",
					"item_array_layers",
					"item_array_albedos",
					"item_array_roughness",
					"palette_colors",
					"use_ao",
					"build_occluders",
					"build_separate_collision",
					"seam_epsilon",
					"snap_light",
					"smooth_lighting",
					"emit_uniform_sky"),
			&TerrainNative::mesh_lod0_cubes,
			DEFVAL(PackedByteArray()),
			DEFVAL(true),
			DEFVAL(false));
}

PackedInt32Array TerrainNative::generate_chunk_heights(
		Vector2i chunk,
		int32_t seed,
		int32_t base_height,
		float amplitude,
		float scale,
		int32_t octaves,
		float persistence,
		float lacunarity,
		float ridge_amount,
		float warp_strength,
		float mountain_boost,
		int32_t terrace_steps,
		bool enforce_walkable_slope) const {
	return generate_span_heights(
			chunk.x * 16,
			chunk.y * 16,
			16,
			seed,
			base_height,
			amplitude,
			scale,
			octaves,
			persistence,
			lacunarity,
			ridge_amount,
			warp_strength,
			mountain_boost,
			terrace_steps,
			enforce_walkable_slope);
}

PackedInt32Array TerrainNative::generate_span_heights(
		int32_t origin_x,
		int32_t origin_z,
		int32_t span,
		int32_t seed,
		int32_t base_height,
		float amplitude,
		float scale,
		int32_t octaves,
		float persistence,
		float lacunarity,
		float ridge_amount,
		float warp_strength,
		float mountain_boost,
		int32_t terrace_steps,
		bool enforce_walkable_slope) const {
	return generate_stepped_heights(
			origin_x,
			origin_z,
			span,
			1,
			seed,
			base_height,
			amplitude,
			scale,
			octaves,
			persistence,
			lacunarity,
			ridge_amount,
			warp_strength,
			mountain_boost,
			terrace_steps,
			enforce_walkable_slope);
}

PackedInt32Array TerrainNative::generate_stepped_heights(
		int32_t origin_x,
		int32_t origin_z,
		int32_t span,
		int32_t step,
		int32_t seed,
		int32_t base_height,
		float amplitude,
		float scale,
		int32_t octaves,
		float persistence,
		float lacunarity,
		float ridge_amount,
		float warp_strength,
		float mountain_boost,
		int32_t terrace_steps,
		bool enforce_walkable_slope) const {
	PackedInt32Array heights;
	if (span <= 0 || step <= 0) {
		return heights;
	}
	heights.resize(span * span);
	int32_t *ptr = heights.ptrw();

	const float safe_scale = std::max(1.0f, scale);
	const float inv_scale = 1.0f / safe_scale;
	const float warp_scale = scale * 1.4f;
	const float warp_inv = 1.0f / std::max(1.0f, warp_scale);
	const float warp_amp = scale * 0.55f * warp_strength;
	const float warp_gain = (warp_strength > 0.0f) ? (1.0f + warp_amp * 3.0f * warp_inv) : 1.0f;
	const float cont_inv = 1.0f / std::max(1.0f, scale * 2.5f);

	// Precompute fbm_deriv once per chunk instead of per column.
	float fbm_deriv = 0.0f;
	if (enforce_walkable_slope && amplitude > 0.0f) {
		float freq = 1.0f;
		float oct_amp = 1.0f;
		float amp_norm = 0.0f;
		float deriv_sum = 0.0f;
		const int32_t oct_count = std::max<int32_t>(1, octaves);
		const float pers = std::clamp(persistence, 0.0f, 1.0f);
		const float lac = std::max(1.0f, lacunarity);
		for (int32_t o = 0; o < oct_count; ++o) {
			deriv_sum += oct_amp * freq * inv_scale * 1.5f;
			amp_norm += oct_amp;
			oct_amp *= pers;
			freq *= lac;
		}
		fbm_deriv = (deriv_sum / std::max(amp_norm, 0.0001f)) * (1.0f + ridge_amount) * warp_gain;
		if (terrace_steps >= 2) {
			fbm_deriv *= 1.5f;
		}
	}

	for (int32_t z = 0; z < span; ++z) {
		const int32_t wz = origin_z + z * step;
		for (int32_t x = 0; x < span; ++x) {
			const int32_t wx = origin_x + x * step;
			float sx = static_cast<float>(wx);
			float sz = static_cast<float>(wz);

			if (warp_strength > 0.0f) {
				const float wx_n = value_noise(seed, sx * warp_inv, sz * warp_inv, 31) - 0.5f;
				const float wz_n = value_noise(seed, sx * warp_inv + 37.0f, sz * warp_inv - 19.0f, 47) - 0.5f;
				sx += wx_n * warp_amp * 2.0f;
				sz += wz_n * warp_amp * 2.0f;
			}

			float n = fbm_float(seed, sx, sz, inv_scale, octaves, persistence, lacunarity);
			n = lerpf_c(n, 1.0f - std::abs(2.0f * n - 1.0f), ridge_amount);

			float mask = 1.0f;
			float boost_slope_add = 0.0f;
			if (mountain_boost > 0.0f) {
				const float c_noise = value_noise(seed, static_cast<float>(wx) * cont_inv + 11.0f, static_cast<float>(wz) * cont_inv - 23.0f, 97);
				const float shaped = lerpf_c(0.20f, 1.0f, std::pow(std::clamp(c_noise, 0.0f, 1.0f), 1.6f));
				mask = lerpf_c(1.0f, shaped, mountain_boost);
				boost_slope_add = mountain_boost * 1.5f * cont_inv;
			}

			if (terrace_steps >= 2) {
				const float steps_f = static_cast<float>(terrace_steps);
				const float scaled = n * steps_f;
				const float base_step = std::floor(scaled);
				const float frac = scaled - base_step;
				const float smooth_frac = frac * frac * (3.0f - 2.0f * frac);
				n = (base_step + lerpf_c(frac, smooth_frac, 0.7f)) / steps_f;
			}

			float eff_amp = amplitude;
			if (enforce_walkable_slope && eff_amp > 0.0f) {
				const float max_dh_per_block = 2.0f * eff_amp * (fbm_deriv * mask + boost_slope_add);
				if (max_dh_per_block > 0.88f) {
					eff_amp *= 0.88f / max_dh_per_block;
				}
			}

			const float h = static_cast<float>(base_height) + (n - 0.5f) * 2.0f * eff_amp * mask;
			ptr[x + z * span] = static_cast<int32_t>(std::floor(h));
		}
	}

	return heights;
}

Array TerrainNative::build_chunk_sections(
		const PackedInt32Array &heights,
		int32_t min_y,
		int32_t max_y,
		int32_t column_depth,
		bool world_depth_enabled,
		int32_t world_depth_y,
		int32_t surface_packed,
		int32_t subsurface_packed,
		int32_t bedrock_packed,
		int32_t step_slab_packed) const {
	Array result;
	if (heights.size() != 18 * 18) {
		return result;
	}

	const int32_t *h_ptr = heights.ptr();
	const int32_t depth = std::max<int32_t>(1, column_depth);
	const int32_t bedrock_plane_y = std::clamp(world_depth_y, min_y, max_y);

	struct ColRange {
		bool valid = false;
		int32_t top = 0;
		int32_t sub_from = 0;
		int32_t sub_to = -1;
		int32_t bedrock_y = 0;
		bool has_bedrock = false;
		bool has_slab = false;
	};

	std::array<ColRange, 256> cols;
	int32_t global_min_y = max_y + 1;
	int32_t global_max_y = min_y - 1;

	for (int32_t lx = 0; lx < 16; ++lx) {
		for (int32_t lz = 0; lz < 16; ++lz) {
			const int32_t gx = lx + 1;
			const int32_t gz = lz + 1;
			const int32_t top = h_ptr[gx + gz * 18];
			if (top <= -999999) {
				continue;
			}

			const int32_t h_e = h_ptr[(gx + 1) + gz * 18];
			const int32_t h_w = h_ptr[(gx - 1) + gz * 18];
			const int32_t h_s = h_ptr[gx + (gz + 1) * 18];
			const int32_t h_n = h_ptr[gx + (gz - 1) * 18];

			int32_t min_neighbor = top;
			if (h_e > -999999) min_neighbor = std::min(min_neighbor, h_e);
			if (h_w > -999999) min_neighbor = std::min(min_neighbor, h_w);
			if (h_s > -999999) min_neighbor = std::min(min_neighbor, h_s);
			if (h_n > -999999) min_neighbor = std::min(min_neighbor, h_n);

			const int32_t col_depth = std::max(depth, top - min_neighbor + 1);
			int32_t bottom_y = top - col_depth + 1;
			int32_t bedrock_y = top - col_depth;
			if (world_depth_enabled) {
				bedrock_y = std::min(bedrock_plane_y, top - 1);
				bottom_y = bedrock_y + 1;
			}

			ColRange &c = cols[lx + lz * 16];
			c.valid = true;
			c.top = top;
			c.sub_from = std::max(bottom_y, min_y);
			c.sub_to = std::min(top - 1, max_y);
			c.bedrock_y = bedrock_y;
			c.has_bedrock = (bedrock_packed >= 0 && bedrock_y >= min_y && bedrock_y <= max_y);
			c.has_slab = (step_slab_packed >= 0 && (top + 1) >= min_y && (top + 1) <= max_y &&
					(h_e == top + 1 || h_w == top + 1 || h_s == top + 1 || h_n == top + 1));

			if (c.sub_from <= c.sub_to) {
				global_min_y = std::min(global_min_y, c.sub_from);
				global_max_y = std::max(global_max_y, c.sub_to);
			}
			if (top >= min_y && top <= max_y) {
				global_min_y = std::min(global_min_y, top);
				global_max_y = std::max(global_max_y, top);
			}
			if (c.has_bedrock) {
				global_min_y = std::min(global_min_y, bedrock_y);
				global_max_y = std::max(global_max_y, bedrock_y);
			}
			if (c.has_slab) {
				global_min_y = std::min(global_min_y, top + 1);
				global_max_y = std::max(global_max_y, top + 1);
			}
		}
	}

	if (global_min_y > global_max_y) {
		return result;
	}

	auto sec_y = [](int32_t y) -> int32_t {
		return (y >= 0) ? (y >> 4) : ((y - 15) / 16);
	};

	const int32_t sy_start = sec_y(global_min_y);
	const int32_t sy_end = sec_y(global_max_y);

	std::array<int32_t, 4096> raw_cells;

	for (int32_t sy = sy_start; sy <= sy_end; ++sy) {
		const int32_t sec_base_y = sy * 16;
		const int32_t sec_top_y = sec_base_y + 15;
		raw_cells.fill(-1);

		int32_t count = 0;
		for (int32_t lx = 0; lx < 16; ++lx) {
			for (int32_t lz = 0; lz < 16; ++lz) {
				const ColRange &c = cols[lx + lz * 16];
				if (!c.valid) {
					continue;
				}
				const int32_t base_xz = lx + lz * 16;

				if (subsurface_packed >= 0 && c.sub_from <= c.sub_to) {
					const int32_t y0 = std::max(c.sub_from, sec_base_y);
					const int32_t y1 = std::min(c.sub_to, sec_top_y);
					for (int32_t y = y0; y <= y1; ++y) {
						raw_cells[base_xz + ((y - sec_base_y) << 8)] = subsurface_packed;
						++count;
					}
				}
				if (surface_packed >= 0 && c.top >= sec_base_y && c.top <= sec_top_y && c.top >= min_y && c.top <= max_y) {
					const int32_t idx = base_xz + ((c.top - sec_base_y) << 8);
					if (raw_cells[idx] < 0) ++count;
					raw_cells[idx] = surface_packed;
				}
				if (c.has_bedrock && c.bedrock_y >= sec_base_y && c.bedrock_y <= sec_top_y) {
					const int32_t idx = base_xz + ((c.bedrock_y - sec_base_y) << 8);
					if (raw_cells[idx] < 0) ++count;
					raw_cells[idx] = bedrock_packed;
				}
				if (c.has_slab && (c.top + 1) >= sec_base_y && (c.top + 1) <= sec_top_y) {
					const int32_t idx = base_xz + (((c.top + 1) - sec_base_y) << 8);
					if (raw_cells[idx] < 0) ++count;
					raw_cells[idx] = step_slab_packed;
				}
			}
		}

		if (count == 0) {
			continue;
		}

		// Build palette: index 0 is -1 (air).
		std::vector<int32_t> pal;
		pal.reserve(8);
		pal.push_back(-1);

		std::array<uint8_t, 4096> idx_buf;
		for (int32_t i = 0; i < 4096; ++i) {
			const int32_t v = raw_cells[i];
			if (v < 0) {
				idx_buf[i] = 0;
				continue;
			}
			int32_t p_idx = -1;
			for (size_t p = 1; p < pal.size(); ++p) {
				if (pal[p] == v) {
					p_idx = static_cast<int32_t>(p);
					break;
				}
			}
			if (p_idx < 0) {
				p_idx = static_cast<int32_t>(pal.size());
				pal.push_back(v);
			}
			idx_buf[i] = static_cast<uint8_t>(p_idx);
		}

		int32_t bits = 1;
		if (pal.size() > 16) {
			bits = 8;
		} else if (pal.size() > 4) {
			bits = 4;
		} else if (pal.size() > 2) {
			bits = 2;
		}

		PackedInt32Array pal_arr;
		pal_arr.resize(static_cast<int32_t>(pal.size()));
		int32_t *pal_w = pal_arr.ptrw();
		for (size_t p = 0; p < pal.size(); ++p) {
			pal_w[p] = pal[p];
		}

		PackedByteArray bytes;
		if (bits == 1) {
			bytes.resize(512);
			uint8_t *bw = bytes.ptrw();
			for (int32_t b = 0; b < 512; ++b) {
				const int32_t base = b << 3;
				bw[b] = static_cast<uint8_t>(
						(idx_buf[base + 0] & 1)
						| ((idx_buf[base + 1] & 1) << 1)
						| ((idx_buf[base + 2] & 1) << 2)
						| ((idx_buf[base + 3] & 1) << 3)
						| ((idx_buf[base + 4] & 1) << 4)
						| ((idx_buf[base + 5] & 1) << 5)
						| ((idx_buf[base + 6] & 1) << 6)
						| ((idx_buf[base + 7] & 1) << 7));
			}
		} else if (bits == 2) {
			bytes.resize(1024);
			uint8_t *bw = bytes.ptrw();
			for (int32_t b = 0; b < 1024; ++b) {
				const int32_t base = b << 2;
				bw[b] = static_cast<uint8_t>(
						(idx_buf[base + 0] & 3)
						| ((idx_buf[base + 1] & 3) << 2)
						| ((idx_buf[base + 2] & 3) << 4)
						| ((idx_buf[base + 3] & 3) << 6));
			}
		} else if (bits == 4) {
			bytes.resize(2048);
			uint8_t *bw = bytes.ptrw();
			for (int32_t b = 0; b < 2048; ++b) {
				const int32_t base = b << 1;
				bw[b] = static_cast<uint8_t>(
						(idx_buf[base + 0] & 0xF)
						| ((idx_buf[base + 1] & 0xF) << 4));
			}
		} else {
			bytes.resize(4096);
			uint8_t *bw = bytes.ptrw();
			for (int32_t b = 0; b < 4096; ++b) {
				bw[b] = idx_buf[b];
			}
		}

		Array entry;
		entry.resize(5);
		entry[0] = sy;
		entry[1] = bits;
		entry[2] = count;
		entry[3] = pal_arr;
		entry[4] = bytes;
		result.append(entry);
	}

	return result;
}

namespace {

constexpr float LOD_FACE_SHADE[6] = {
	0.88f, // -X
	0.88f, // +X
	0.70f, // -Y
	1.00f, // +Y
	0.82f, // -Z
	0.82f, // +Z
};

constexpr int32_t LOD_FACE_NORMALS[6][3] = {
	{-1, 0, 0},
	{1, 0, 0},
	{0, -1, 0},
	{0, 1, 0},
	{0, 0, -1},
	{0, 0, 1},
};

inline bool is_item_opaque(int32_t packed_item, const uint8_t *opaque_ptr, int32_t opaque_count) {
	if (packed_item < 0) {
		return false;
	}
	const int32_t base_item = packed_item & 0xFFFF;
	return (base_item >= 0 && base_item < opaque_count && opaque_ptr[base_item] != 0);
}

inline bool lod_face_visible(int32_t item, int32_t neighbor_item, const uint8_t *opaque_ptr, int32_t opaque_count) {
	if (neighbor_item < 0) {
		return true;
	}
	if (is_item_opaque(neighbor_item, opaque_ptr, opaque_count)) {
		return false;
	}
	return neighbor_item != item;
}

inline Color decode_lod_color(
		int32_t packed_item,
		float shade,
		const Color *colors_ptr,
		int32_t colors_count,
		const Color *palette_ptr,
		int32_t palette_count) {
	const int32_t base_item = packed_item & 0xFFFF;
	const int32_t color_code = (packed_item >> 16) & 0x7F;
	Color raw_col(0.75f, 0.75f, 0.75f, 1.0f);
	if (base_item >= 0 && base_item < colors_count) {
		raw_col = colors_ptr[base_item];
	}
	if (color_code > 0 && (color_code - 1) < palette_count) {
		const Color &tc = palette_ptr[color_code - 1];
		raw_col.r *= tc.r;
		raw_col.g *= tc.g;
		raw_col.b *= tc.b;
	}
	return Color(raw_col.r * shade, raw_col.g * shade, raw_col.b * shade, 1.0f);
}

struct LodMeshBuffers {
	std::vector<Vector3> verts;
	std::vector<Vector3> norms;
	std::vector<Color> cols;
	std::vector<int32_t> inds;

	void emit_quad(
			const Vector3 &p00,
			const Vector3 &p10,
			const Vector3 &p11,
			const Vector3 &p01,
			const Vector3 &normal,
			const Color &shaded,
			bool positive_sign) {
		const int32_t first = static_cast<int32_t>(verts.size());
		verts.push_back(p00);
		verts.push_back(p10);
		verts.push_back(p11);
		verts.push_back(p01);
		norms.push_back(normal);
		norms.push_back(normal);
		norms.push_back(normal);
		norms.push_back(normal);
		cols.push_back(shaded);
		cols.push_back(shaded);
		cols.push_back(shaded);
		cols.push_back(shaded);

		if (positive_sign) {
			inds.push_back(first);
			inds.push_back(first + 2);
			inds.push_back(first + 1);
			inds.push_back(first);
			inds.push_back(first + 3);
			inds.push_back(first + 2);
		} else {
			inds.push_back(first);
			inds.push_back(first + 1);
			inds.push_back(first + 2);
			inds.push_back(first);
			inds.push_back(first + 2);
			inds.push_back(first + 3);
		}
	}

	Dictionary to_dictionary() const {
		Dictionary out;
		if (verts.empty()) {
			return out;
		}
		PackedVector3Array v_arr;
		PackedVector3Array n_arr;
		PackedColorArray c_arr;
		PackedInt32Array i_arr;

		const int32_t vc = static_cast<int32_t>(verts.size());
		const int32_t ic = static_cast<int32_t>(inds.size());
		v_arr.resize(vc);
		n_arr.resize(vc);
		c_arr.resize(vc);
		i_arr.resize(ic);

		Vector3 *vw = v_arr.ptrw();
		Vector3 *nw = n_arr.ptrw();
		Color *cw = c_arr.ptrw();
		int32_t *iw = i_arr.ptrw();

		for (int32_t i = 0; i < vc; ++i) {
			vw[i] = verts[i];
			nw[i] = norms[i];
			cw[i] = cols[i];
		}
		for (int32_t i = 0; i < ic; ++i) {
			iw[i] = inds[i];
		}

		out["vertices"] = v_arr;
		out["normals"] = n_arr;
		out["colors"] = c_arr;
		out["indices"] = i_arr;
		return out;
	}
};

} // namespace

Dictionary TerrainNative::mesh_lod_snapshot(
		const PackedInt32Array &snap_items,
		Vector3i origin,
		Vector3i dims,
		Vector3i snap_dims,
		Vector3 cell_size,
		int32_t step,
		const PackedColorArray &item_colors,
		const PackedByteArray &item_opaque,
		const PackedColorArray &palette_colors) const {
	if (dims.x <= 0 || dims.y <= 0 || dims.z <= 0 || step <= 0) {
		return Dictionary();
	}
	const int64_t snap_slice = static_cast<int64_t>(snap_dims.x) * static_cast<int64_t>(snap_dims.z);
	const int64_t expected = snap_slice * static_cast<int64_t>(snap_dims.y);
	if (snap_items.size() < expected || snap_dims.x < dims.x + 2 || snap_dims.y < dims.y + 2 || snap_dims.z < dims.z + 2) {
		return Dictionary();
	}

	const int32_t *snap_ptr = snap_items.ptr();
	const Color *colors_ptr = item_colors.ptr();
	const int32_t colors_count = static_cast<int32_t>(item_colors.size());
	const uint8_t *opaque_ptr = item_opaque.ptr();
	const int32_t opaque_count = static_cast<int32_t>(item_opaque.size());
	const Color *palette_ptr = palette_colors.ptr();
	const int32_t palette_count = static_cast<int32_t>(palette_colors.size());

	const int32_t snap_dx = snap_dims.x;
	const int32_t snap_sl = static_cast<int32_t>(snap_slice);
	const Vector3 coarse_size = cell_size * static_cast<float>(step);
	const Vector3 base_origin(
			static_cast<float>(origin.x) * coarse_size.x,
			static_cast<float>(origin.y) * coarse_size.y,
			static_cast<float>(origin.z) * coarse_size.z);

	const int32_t dim_arr[3] = {dims.x, dims.y, dims.z};
	const float cs_arr[3] = {coarse_size.x, coarse_size.y, coarse_size.z};
	const float bo_arr[3] = {base_origin.x, base_origin.y, base_origin.z};

	LodMeshBuffers buf;
	std::vector<int32_t> mask;

	for (int32_t direction_id = 0; direction_id < 6; ++direction_id) {
		const int32_t axis = direction_id >> 1;
		const int32_t face_sign = ((direction_id & 1) == 1) ? 1 : -1;
		const int32_t u_axis = (axis + 1) % 3;
		const int32_t v_axis = (axis + 2) % 3;
		const int32_t slice_dim = dim_arr[axis];
		const int32_t u_dim = dim_arr[u_axis];
		const int32_t v_dim = dim_arr[v_axis];
		const int32_t nx = LOD_FACE_NORMALS[direction_id][0];
		const int32_t ny = LOD_FACE_NORMALS[direction_id][1];
		const int32_t nz = LOD_FACE_NORMALS[direction_id][2];
		const float shade = LOD_FACE_SHADE[direction_id];

		Vector3 normal(0.0f, 0.0f, 0.0f);
		normal[axis] = static_cast<float>(face_sign);

		mask.resize(static_cast<size_t>(u_dim) * static_cast<size_t>(v_dim));

		for (int32_t slice = 0; slice < slice_dim; ++slice) {
			std::fill(mask.begin(), mask.end(), -1);
			bool any_face = false;

			for (int32_t v = 0; v < v_dim; ++v) {
				const int32_t row_offset = v * u_dim;
				for (int32_t u = 0; u < u_dim; ++u) {
					int32_t lx = 0, ly = 0, lz = 0;
					if (axis == 0) {
						lx = slice;
						ly = u;
						lz = v;
					} else if (axis == 1) {
						ly = slice;
						lz = u;
						lx = v;
					} else {
						lz = slice;
						lx = u;
						ly = v;
					}

					const int32_t sidx = (lx + 1) + (lz + 1) * snap_dx + (ly + 1) * snap_sl;
					const int32_t item = snap_ptr[sidx];
					if (item < 0) {
						continue;
					}

					const int32_t nidx = (lx + 1 + nx) + (lz + 1 + nz) * snap_dx + (ly + 1 + ny) * snap_sl;
					const int32_t neighbor = snap_ptr[nidx];
					if (!lod_face_visible(item, neighbor, opaque_ptr, opaque_count)) {
						continue;
					}

					mask[row_offset + u] = item;
					any_face = true;
				}
			}

			if (!any_face) {
				continue;
			}

			for (int32_t v = 0; v < v_dim; ++v) {
				int32_t u = 0;
				while (u < u_dim) {
					const int32_t item = mask[u + v * u_dim];
					if (item < 0) {
						++u;
						continue;
					}

					int32_t width = 1;
					while (u + width < u_dim && mask[u + width + v * u_dim] == item) {
						++width;
					}

					int32_t height = 1;
					bool can_grow = true;
					while (can_grow && v + height < v_dim) {
						const int32_t next_row = (v + height) * u_dim;
						for (int32_t k = 0; k < width; ++k) {
							if (mask[u + k + next_row] != item) {
								can_grow = false;
								break;
							}
						}
						if (can_grow) {
							++height;
						}
					}

					for (int32_t dv = 0; dv < height; ++dv) {
						const int32_t clear_row = (v + dv) * u_dim;
						for (int32_t du = 0; du < width; ++du) {
							mask[u + du + clear_row] = -1;
						}
					}

					float base_arr[3] = {bo_arr[0], bo_arr[1], bo_arr[2]};
					base_arr[axis] += (static_cast<float>(slice) + (face_sign > 0 ? 1.0f : 0.0f)) * cs_arr[axis];
					base_arr[u_axis] += static_cast<float>(u) * cs_arr[u_axis];
					base_arr[v_axis] += static_cast<float>(v) * cs_arr[v_axis];

					const float span_u = static_cast<float>(width) * cs_arr[u_axis];
					const float span_v = static_cast<float>(height) * cs_arr[v_axis];

					const Vector3 p00(base_arr[0], base_arr[1], base_arr[2]);
					Vector3 p10 = p00;
					p10[u_axis] += span_u;
					Vector3 p11 = p10;
					p11[v_axis] += span_v;
					Vector3 p01 = p00;
					p01[v_axis] += span_v;

					const Color shaded = decode_lod_color(
							item, shade, colors_ptr, colors_count, palette_ptr, palette_count);
					buf.emit_quad(p00, p10, p11, p01, normal, shaded, face_sign > 0);
					u += width;
				}
			}
		}
	}

	return buf.to_dictionary();
}

Dictionary TerrainNative::mesh_lod_columns(
		const PackedInt32Array &col_top,
		const PackedInt32Array &col_bot,
		const PackedInt32Array &surf_items,
		const PackedInt32Array &sub_items,
		int32_t grid_span,
		Vector2i origin_xz,
		int32_t step,
		Vector3 cell_size,
		const PackedColorArray &item_colors,
		const PackedByteArray &item_opaque,
		const PackedColorArray &palette_colors) const {
	if (grid_span < 3 || step <= 0) {
		return Dictionary();
	}
	const int64_t total = static_cast<int64_t>(grid_span) * static_cast<int64_t>(grid_span);
	if (col_top.size() < total || col_bot.size() < total || surf_items.size() < total || sub_items.size() < total) {
		return Dictionary();
	}

	const int32_t *top_ptr = col_top.ptr();
	const int32_t *bot_ptr = col_bot.ptr();
	const int32_t *surf_ptr = surf_items.ptr();
	const int32_t *sub_ptr = sub_items.ptr();
	const Color *colors_ptr = item_colors.ptr();
	const int32_t colors_count = static_cast<int32_t>(item_colors.size());
	const uint8_t *opaque_ptr = item_opaque.ptr();
	const int32_t opaque_count = static_cast<int32_t>(item_opaque.size());
	const Color *palette_ptr = palette_colors.ptr();
	const int32_t palette_count = static_cast<int32_t>(palette_colors.size());

	constexpr int32_t EMPTY_SENTINEL = -500000;
	const int32_t interior = grid_span - 2;
	const Vector3 coarse_size = cell_size * static_cast<float>(step);

	LodMeshBuffers buf;

	// 1. Top (+Y) faces: 2D greedy merge across (lx, lz) sharing (col_top, surf_item).
	{
		const Vector3 n_up(0.0f, 1.0f, 0.0f);
		const float shade_up = LOD_FACE_SHADE[3];
		std::vector<uint8_t> visited(static_cast<size_t>(interior) * static_cast<size_t>(interior), 0u);

		for (int32_t lz = 0; lz < interior; ++lz) {
			const int32_t gz = lz + 1;
			for (int32_t lx = 0; lx < interior; ++lx) {
				const int32_t vidx = lx + lz * interior;
				if (visited[vidx]) {
					continue;
				}
				const int32_t gidx = (lx + 1) + gz * grid_span;
				const int32_t top_cy = top_ptr[gidx];
				const int32_t item = surf_ptr[gidx];
				if (top_cy <= EMPTY_SENTINEL || item < 0) {
					visited[vidx] = 1u;
					continue;
				}

				int32_t w = 1;
				while (lx + w < interior) {
					const int32_t nv = (lx + w) + lz * interior;
					if (visited[nv]) break;
					const int32_t ng = (lx + w + 1) + gz * grid_span;
					if (top_ptr[ng] != top_cy || surf_ptr[ng] != item) break;
					++w;
				}

				int32_t h = 1;
				bool can_grow = true;
				while (can_grow && lz + h < interior) {
					for (int32_t k = 0; k < w; ++k) {
						const int32_t nv = (lx + k) + (lz + h) * interior;
						const int32_t ng = (lx + k + 1) + (lz + h + 1) * grid_span;
						if (visited[nv] || top_ptr[ng] != top_cy || surf_ptr[ng] != item) {
							can_grow = false;
							break;
						}
					}
					if (can_grow) {
						++h;
					}
				}

				for (int32_t dz = 0; dz < h; ++dz) {
					for (int32_t dx = 0; dx < w; ++dx) {
						visited[(lx + dx) + (lz + dz) * interior] = 1u;
					}
				}

				const float x0 = static_cast<float>(origin_xz.x + lx) * coarse_size.x;
				const float z0 = static_cast<float>(origin_xz.y + lz) * coarse_size.z;
				const float y = static_cast<float>(top_cy + 1) * coarse_size.y;
				const float span_x = static_cast<float>(w) * coarse_size.x;
				const float span_z = static_cast<float>(h) * coarse_size.z;

				// Matches VoxelLodBuilder (+Y: u=Z, v=X, positive_sign=true).
				const Vector3 p00(x0, y, z0);
				const Vector3 p10(x0, y, z0 + span_z);
				const Vector3 p11(x0 + span_x, y, z0 + span_z);
				const Vector3 p01(x0 + span_x, y, z0);
				const Color shaded = decode_lod_color(
						item, shade_up, colors_ptr, colors_count, palette_ptr, palette_count);
				buf.emit_quad(p00, p10, p11, p01, n_up, shaded, true);
			}
		}
	}

	// 2. Side faces (-X, +X, -Z, +Z) with 1D horizontal run merging along equal exposed spans.
	constexpr int32_t SIDE_DIRS[4] = {0, 1, 4, 5}; // -X, +X, -Z, +Z
	struct SideSpan {
		int32_t y0 = 0;
		int32_t y1 = -1;
		int32_t item = -1;
	};
	std::vector<SideSpan> row_surf(interior);
	std::vector<SideSpan> row_sub(interior);

	for (int32_t sd = 0; sd < 4; ++sd) {
		const int32_t dir_id = SIDE_DIRS[sd];
		const int32_t axis = dir_id >> 1;
		const int32_t face_sign = ((dir_id & 1) == 1) ? 1 : -1;
		const int32_t nx = LOD_FACE_NORMALS[dir_id][0];
		const int32_t nz = LOD_FACE_NORMALS[dir_id][2];
		const float shade = LOD_FACE_SHADE[dir_id];
		Vector3 normal(0.0f, 0.0f, 0.0f);
		normal[axis] = static_cast<float>(face_sign);

		// Iterate fixed coordinate `s` (lx for -X/+X, lz for -Z/+Z) and merge along perpendicular `t`.
		for (int32_t s = 0; s < interior; ++s) {
			for (int32_t t = 0; t < interior; ++t) {
				row_surf[t].y1 = -1;
				row_sub[t].y1 = -1;

				const int32_t lx = (axis == 0) ? s : t;
				const int32_t lz = (axis == 0) ? t : s;
				const int32_t gx = lx + 1;
				const int32_t gz = lz + 1;
				const int32_t gidx = gx + gz * grid_span;

				const int32_t top_cy = top_ptr[gidx];
				const int32_t bot_cy = bot_ptr[gidx];
				const int32_t surf_item = surf_ptr[gidx];
				const int32_t sub_item = sub_ptr[gidx];
				if (top_cy <= EMPTY_SENTINEL || bot_cy > top_cy) {
					continue;
				}

				const int32_t nidx = (gx + nx) + (gz + nz) * grid_span;
				const int32_t nb_top = top_ptr[nidx];
				const int32_t nb_bot = bot_ptr[nidx];
				const int32_t nb_surf = surf_ptr[nidx];
				const int32_t nb_sub = sub_ptr[nidx];
				const bool nb_empty = (nb_top <= EMPTY_SENTINEL || nb_bot > nb_top);

				// Exposed range above neighbor (or full column if neighbor is empty).
				int32_t exp_bot = nb_empty ? bot_cy : std::max(bot_cy, nb_top + 1);

				// Handle rare case where neighbor at top_cy is non-opaque (e.g. water next to land).
				if (!nb_empty && nb_top >= top_cy) {
					const int32_t nb_at_top = (top_cy == nb_top) ? nb_surf : nb_sub;
					if (lod_face_visible(surf_item, nb_at_top, opaque_ptr, opaque_count)) {
						exp_bot = top_cy;
					} else {
						continue;
					}
				}

				if (exp_bot > top_cy) {
					continue;
				}

				if (surf_item >= 0 && surf_item == sub_item) {
					row_surf[t] = {exp_bot, top_cy, surf_item};
				} else {
					if (surf_item >= 0) {
						row_surf[t] = {top_cy, top_cy, surf_item};
					}
					if (sub_item >= 0 && exp_bot <= top_cy - 1) {
						row_sub[t] = {exp_bot, top_cy - 1, sub_item};
					}
				}
			}

			auto flush_spans = [&](const std::vector<SideSpan> &spans) {
				int32_t t = 0;
				while (t < interior) {
					const SideSpan &sp = spans[t];
					if (sp.y1 < sp.y0 || sp.item < 0) {
						++t;
						continue;
					}
					int32_t run = 1;
					while (t + run < interior) {
						const SideSpan &nsp = spans[t + run];
						if (nsp.y0 == sp.y0 && nsp.y1 == sp.y1 && nsp.item == sp.item) {
							++run;
						} else {
							break;
						}
					}

					const int32_t height_cy = sp.y1 - sp.y0 + 1;
					const Color shaded = decode_lod_color(
							sp.item, shade, colors_ptr, colors_count, palette_ptr, palette_count);

					if (axis == 0) {
						// -X / +X: u = Y (height_cy), v = Z (run)
						const float x = (static_cast<float>(origin_xz.x + s) + (face_sign > 0 ? 1.0f : 0.0f)) * coarse_size.x;
						const float y0 = static_cast<float>(sp.y0) * coarse_size.y;
						const float z0 = static_cast<float>(origin_xz.y + t) * coarse_size.z;
						const float sy = static_cast<float>(height_cy) * coarse_size.y;
						const float sz = static_cast<float>(run) * coarse_size.z;
						const Vector3 p00(x, y0, z0);
						const Vector3 p10(x, y0 + sy, z0);
						const Vector3 p11(x, y0 + sy, z0 + sz);
						const Vector3 p01(x, y0, z0 + sz);
						buf.emit_quad(p00, p10, p11, p01, normal, shaded, face_sign > 0);
					} else {
						// -Z / +Z: u = X (run), v = Y (height_cy)
						const float z = (static_cast<float>(origin_xz.y + s) + (face_sign > 0 ? 1.0f : 0.0f)) * coarse_size.z;
						const float x0 = static_cast<float>(origin_xz.x + t) * coarse_size.x;
						const float y0 = static_cast<float>(sp.y0) * coarse_size.y;
						const float sx = static_cast<float>(run) * coarse_size.x;
						const float sy = static_cast<float>(height_cy) * coarse_size.y;
						const Vector3 p00(x0, y0, z);
						const Vector3 p10(x0 + sx, y0, z);
						const Vector3 p11(x0 + sx, y0 + sy, z);
						const Vector3 p01(x0, y0 + sy, z);
						buf.emit_quad(p00, p10, p11, p01, normal, shaded, face_sign > 0);
					}

					t += run;
				}
			};

			flush_spans(row_surf);
			flush_spans(row_sub);
		}
	}

	return buf.to_dictionary();
}

Dictionary TerrainNative::mesh_lod0_cubes(
		const PackedInt32Array &snap_items,
		const PackedByteArray &snap_opaque,
		const PackedByteArray &snap_colors,
		Vector3i origin,
		Vector3i dims,
		Vector3i snap_origin,
		Vector3i snap_dims,
		Vector3 cell_size,
		const PackedByteArray &item_is_cube,
		const PackedByteArray &item_is_opaque,
		const PackedInt32Array &item_array_layers,
		const PackedColorArray &item_array_albedos,
		const PackedFloat32Array &item_array_roughness,
		const PackedColorArray &palette_colors,
		bool use_ao,
		bool build_occluders,
		bool build_separate_collision,
		float seam_epsilon,
		const PackedByteArray &snap_light,
		bool smooth_lighting,
		bool emit_uniform_sky) const {
	Dictionary out;
	if (dims.x <= 0 || dims.y <= 0 || dims.z <= 0) {
		return out;
	}

	const int32_t snap_slice = snap_dims.x * snap_dims.z;
	const int32_t snap_total = snap_slice * snap_dims.y;
	if (snap_items.size() < snap_total || snap_opaque.size() < snap_total) {
		return out;
	}

	const int32_t *items_ptr = snap_items.ptr();
	const uint8_t *snap_op_ptr = snap_opaque.ptr();
	const uint8_t *snap_col_ptr = snap_colors.ptr();
	const int32_t snap_col_size = snap_colors.size();
	const bool use_vlight = snap_light.size() >= snap_total * 2;
	const uint8_t *snap_light_ptr = use_vlight ? snap_light.ptr() : nullptr;

	const uint8_t *cube_ptr = item_is_cube.ptr();
	const int32_t cube_count = item_is_cube.size();
	const uint8_t *opaque_ptr = item_is_opaque.ptr();
	const int32_t opaque_count = item_is_opaque.size();
	const int32_t *layer_ptr = item_array_layers.ptr();
	const int32_t layer_count = item_array_layers.size();
	const Color *albedo_ptr = item_array_albedos.ptr();
	const int32_t albedo_count = item_array_albedos.size();
	const float *rough_ptr = item_array_roughness.ptr();
	const int32_t rough_count = item_array_roughness.size();
	const Color *palette_ptr = palette_colors.ptr();
	const int32_t palette_count = palette_colors.size();

	static constexpr float kAoBrightness[4] = { 0.50f, 0.66f, 0.83f, 1.00f };
	static constexpr int32_t kFaceNormals[6][3] = {
		{ -1, 0, 0 },
		{ 1, 0, 0 },
		{ 0, -1, 0 },
		{ 0, 1, 0 },
		{ 0, 0, -1 },
		{ 0, 0, 1 },
	};
	const int32_t neighbor_offsets[6] = {
		-1,
		1,
		-snap_slice,
		snap_slice,
		-snap_dims.x,
		snap_dims.x,
	};

	const int32_t off_x = origin.x - snap_origin.x;
	const int32_t off_y = origin.y - snap_origin.y;
	const int32_t off_z = origin.z - snap_origin.z;

	auto snap_index_local = [&](int32_t lx, int32_t ly, int32_t lz) -> int32_t {
		return (off_x + lx) + (off_z + lz) * snap_dims.x + (off_y + ly) * snap_slice;
	};

	auto is_ao_solid_snap = [&](int32_t sx, int32_t sy, int32_t sz) -> bool {
		if (sx < 0 || sy < 0 || sz < 0 || sx >= snap_dims.x || sy >= snap_dims.y || sz >= snap_dims.z) {
			return false;
		}
		const int32_t item = items_ptr[sx + sz * snap_dims.x + sy * snap_slice];
		if (item < 0 || item >= opaque_count) {
			return false;
		}
		return opaque_ptr[item] != 0;
	};

	auto corner_ao_level = [&](int32_t ox, int32_t oy, int32_t oz, int32_t u_axis, int32_t v_axis, int32_t du, int32_t dv) -> int32_t {
		int32_t su[3] = { ox, oy, oz };
		int32_t sv[3] = { ox, oy, oz };
		int32_t sd[3] = { ox, oy, oz };
		su[u_axis] += du;
		sv[v_axis] += dv;
		sd[u_axis] += du;
		sd[v_axis] += dv;
		const bool solid_u = is_ao_solid_snap(su[0], su[1], su[2]);
		const bool solid_v = is_ao_solid_snap(sv[0], sv[1], sv[2]);
		const bool solid_d = is_ao_solid_snap(sd[0], sd[1], sd[2]);
		if (solid_u && solid_v) {
			return 0;
		}
		return 3 - static_cast<int32_t>(solid_u) - static_cast<int32_t>(solid_v) - static_cast<int32_t>(solid_d);
	};

	// Returns packed 16-bit voxel light: [ byte0=(sky<<4)|r, byte1=(g<<4)|b ] -> (byte0 << 8) | byte1
	auto snap_light_at = [&](int32_t sx, int32_t sy, int32_t sz) -> uint16_t {
		if (!use_vlight) {
			return static_cast<uint16_t>(0xF000);
		}
		if (sx < 0 || sy < 0 || sz < 0 || sx >= snap_dims.x || sy >= snap_dims.y || sz >= snap_dims.z) {
			return (sy >= snap_dims.y) ? static_cast<uint16_t>(0xF000) : static_cast<uint16_t>(0);
		}
		const int32_t off = (sx + sz * snap_dims.x + sy * snap_slice) * 2;
		return static_cast<uint16_t>((static_cast<uint16_t>(snap_light_ptr[off]) << 8) | static_cast<uint16_t>(snap_light_ptr[off + 1]));
	};

	auto corner_light_packed = [&](int32_t ox, int32_t oy, int32_t oz, int32_t u_axis, int32_t v_axis, int32_t du, int32_t dv) -> uint32_t {
		const uint16_t p0 = snap_light_at(ox, oy, oz);
		int32_t sky_sum = (p0 >> 12) & 0x0F;
		int32_t r_sum = (p0 >> 8) & 0x0F;
		int32_t g_sum = (p0 >> 4) & 0x0F;
		int32_t b_sum = p0 & 0x0F;
		if (!smooth_lighting) {
			const uint32_t rb = static_cast<uint32_t>(r_sum * 17);
			const uint32_t gb = static_cast<uint32_t>(g_sum * 17);
			const uint32_t bb = static_cast<uint32_t>(b_sum * 17);
			const uint32_t sb = static_cast<uint32_t>(sky_sum * 17);
			return (rb << 24) | (gb << 16) | (bb << 8) | sb;
		}
		int32_t count = 1;

		int32_t su[3] = { ox, oy, oz };
		int32_t sv[3] = { ox, oy, oz };
		su[u_axis] += du;
		sv[v_axis] += dv;
		const bool u_open = !is_ao_solid_snap(su[0], su[1], su[2]);
		const bool v_open = !is_ao_solid_snap(sv[0], sv[1], sv[2]);
		if (u_open) {
			const uint16_t pu = snap_light_at(su[0], su[1], su[2]);
			sky_sum += (pu >> 12) & 0x0F;
			r_sum += (pu >> 8) & 0x0F;
			g_sum += (pu >> 4) & 0x0F;
			b_sum += pu & 0x0F;
			++count;
		}
		if (v_open) {
			const uint16_t pv = snap_light_at(sv[0], sv[1], sv[2]);
			sky_sum += (pv >> 12) & 0x0F;
			r_sum += (pv >> 8) & 0x0F;
			g_sum += (pv >> 4) & 0x0F;
			b_sum += pv & 0x0F;
			++count;
		}
		if (u_open || v_open) {
			int32_t sd[3] = { ox, oy, oz };
			sd[u_axis] += du;
			sd[v_axis] += dv;
			if (!is_ao_solid_snap(sd[0], sd[1], sd[2])) {
				const uint16_t pd = snap_light_at(sd[0], sd[1], sd[2]);
				sky_sum += (pd >> 12) & 0x0F;
				r_sum += (pd >> 8) & 0x0F;
				g_sum += (pd >> 4) & 0x0F;
				b_sum += pd & 0x0F;
				++count;
			}
		}
		const float scale = (255.0f / 15.0f) / static_cast<float>(count);
		const uint32_t rb = static_cast<uint32_t>(std::clamp(static_cast<int32_t>(std::lround(static_cast<float>(r_sum) * scale)), 0, 255));
		const uint32_t gb = static_cast<uint32_t>(std::clamp(static_cast<int32_t>(std::lround(static_cast<float>(g_sum) * scale)), 0, 255));
		const uint32_t bb = static_cast<uint32_t>(std::clamp(static_cast<int32_t>(std::lround(static_cast<float>(b_sum) * scale)), 0, 255));
		const uint32_t sb = static_cast<uint32_t>(std::clamp(static_cast<int32_t>(std::lround(static_cast<float>(sky_sum) * scale)), 0, 255));
		return (rb << 24) | (gb << 16) | (bb << 8) | sb;
	};

	auto face_uv = [&](const Vector3 &pos, int32_t axis, int32_t sign_i) -> Vector2 {
		const float sf = static_cast<float>(sign_i);
		if (axis == 0) {
			return Vector2(-sf * pos.z / cell_size.z, -pos.y / cell_size.y);
		}
		if (axis == 1) {
			return Vector2(pos.x / cell_size.x, sf * pos.z / cell_size.z);
		}
		return Vector2(sf * pos.x / cell_size.x, -pos.y / cell_size.y);
	};

	// First pass: collect fallback cells (any populated cell in dims that is NOT
	// an array-batched opaque cube).
	std::vector<int32_t> fallback_coords;
	for (int32_t ly = 0; ly < dims.y; ++ly) {
		const int32_t y_base = (off_y + ly) * snap_slice;
		for (int32_t lz = 0; lz < dims.z; ++lz) {
			const int32_t row_base = y_base + (off_z + lz) * snap_dims.x + off_x;
			for (int32_t lx = 0; lx < dims.x; ++lx) {
				const int32_t item = items_ptr[row_base + lx];
				if (item < 0) {
					continue;
				}
				const bool eligible = (item < cube_count && cube_ptr[item] != 0)
						&& (item < opaque_count && opaque_ptr[item] != 0)
						&& (item < layer_count && layer_ptr[item] >= 0);
				if (!eligible) {
					fallback_coords.push_back(origin.x + lx);
					fallback_coords.push_back(origin.y + ly);
					fallback_coords.push_back(origin.z + lz);
				}
			}
		}
	}

	std::vector<Vector3> arr_verts;
	std::vector<Vector3> arr_norms;
	std::vector<Vector2> arr_uvs;
	std::vector<Vector2> arr_uv2s;
	std::vector<Color> arr_cols;
	std::vector<uint8_t> arr_custom0;
	std::vector<int32_t> arr_inds;

	const bool want_shell = build_occluders || build_separate_collision;
	std::vector<Vector3> shell_verts;
	std::vector<int32_t> shell_inds;

	int32_t debug_faces = 0;
	int32_t debug_quads = 0;

	const int32_t dim_arr[3] = { dims.x, dims.y, dims.z };
	const int32_t orig_arr[3] = { origin.x, origin.y, origin.z };
	const int32_t off_arr[3] = { off_x, off_y, off_z };
	const float size_arr[3] = { cell_size.x, cell_size.y, cell_size.z };

	struct FaceLight {
		uint32_t c[4];
		bool operator==(const FaceLight &o) const {
			return c[0] == o.c[0] && c[1] == o.c[1] && c[2] == o.c[2] && c[3] == o.c[3];
		}
		bool operator!=(const FaceLight &o) const {
			return !(*this == o);
		}
	};

	std::vector<int32_t> vis_mask;
	std::vector<FaceLight> light_mask;
	std::vector<int8_t> occ_mask;

	for (int32_t dir = 0; dir < 6; ++dir) {
		const int32_t axis = dir >> 1;
		const int32_t sign_i = (dir & 1) ? 1 : -1;
		const int32_t u_axis = (axis + 1) % 3;
		const int32_t v_axis = (axis + 2) % 3;
		const int32_t slice_dim = dim_arr[axis];
		const int32_t u_dim = dim_arr[u_axis];
		const int32_t v_dim = dim_arr[v_axis];
		const int32_t mask_len = u_dim * v_dim;
		const int32_t nb_off = neighbor_offsets[dir];

		vis_mask.resize(mask_len);
		if (use_vlight) {
			light_mask.resize(mask_len);
		}
		if (want_shell) {
			occ_mask.resize(mask_len);
		}

		Vector3 normal(0.0f, 0.0f, 0.0f);
		normal[axis] = static_cast<float>(sign_i);

		for (int32_t slice = 0; slice < slice_dim; ++slice) {
			std::fill(vis_mask.begin(), vis_mask.end(), -1);
			if (want_shell) {
				std::fill(occ_mask.begin(), occ_mask.end(), static_cast<int8_t>(0));
			}

			bool any_vis = false;
			int32_t local[3] = { 0, 0, 0 };
			local[axis] = slice;

			for (int32_t v = 0; v < v_dim; ++v) {
				local[v_axis] = v;
				const int32_t v_row = v * u_dim;
				for (int32_t u = 0; u < u_dim; ++u) {
					local[u_axis] = u;
					const int32_t sidx = snap_index_local(local[0], local[1], local[2]);
					const int32_t item = items_ptr[sidx];
					if (item < 0) {
						continue;
					}
					if (item >= cube_count || cube_ptr[item] == 0
							|| item >= opaque_count || opaque_ptr[item] == 0
							|| item >= layer_count || layer_ptr[item] < 0) {
						continue;
					}
					if (snap_op_ptr[sidx + nb_off] != 0) {
						continue;
					}

					const int32_t color_code = (sidx < snap_col_size) ? static_cast<int32_t>(snap_col_ptr[sidx]) : 0;
					int32_t ao_sig = 0;
					const int32_t ox = off_arr[0] + local[0] + kFaceNormals[dir][0];
					const int32_t oy = off_arr[1] + local[1] + kFaceNormals[dir][1];
					const int32_t oz = off_arr[2] + local[2] + kFaceNormals[dir][2];
					if (use_ao) {
						const int32_t ao00 = corner_ao_level(ox, oy, oz, u_axis, v_axis, -1, -1);
						const int32_t ao10 = corner_ao_level(ox, oy, oz, u_axis, v_axis, 1, -1);
						const int32_t ao11 = corner_ao_level(ox, oy, oz, u_axis, v_axis, 1, 1);
						const int32_t ao01 = corner_ao_level(ox, oy, oz, u_axis, v_axis, -1, 1);
						ao_sig = ao00 | (ao10 << 2) | (ao11 << 4) | (ao01 << 6);
					}
					if (use_vlight) {
						FaceLight fl;
						if (smooth_lighting) {
							fl.c[0] = corner_light_packed(ox, oy, oz, u_axis, v_axis, -1, -1);
							fl.c[1] = corner_light_packed(ox, oy, oz, u_axis, v_axis, 1, -1);
							fl.c[2] = corner_light_packed(ox, oy, oz, u_axis, v_axis, 1, 1);
							fl.c[3] = corner_light_packed(ox, oy, oz, u_axis, v_axis, -1, 1);
						} else {
							const uint32_t flat_l = corner_light_packed(ox, oy, oz, u_axis, v_axis, 0, 0);
							fl.c[0] = flat_l;
							fl.c[1] = flat_l;
							fl.c[2] = flat_l;
							fl.c[3] = flat_l;
						}
						light_mask[v_row + u] = fl;
					}
					vis_mask[v_row + u] = (ao_sig << 23) | (color_code << 16) | (item & 0xFFFF);
					if (want_shell) {
						occ_mask[v_row + u] = 1;
					}
					any_vis = true;
					++debug_faces;
				}
			}

			if (!any_vis) {
				continue;
			}

			// 1. Greedy visual quads (AO-aware)
			for (int32_t v = 0; v < v_dim; ++v) {
				int32_t u = 0;
				while (u < u_dim) {
					const int32_t packed = vis_mask[u + v * u_dim];
					if (packed < 0) {
						++u;
						continue;
					}
					const int32_t ao_sig = (packed >> 23) & 0xFF;
					const int32_t ao00 = ao_sig & 3;
					const int32_t ao10 = (ao_sig >> 2) & 3;
					const int32_t ao11 = (ao_sig >> 4) & 3;
					const int32_t ao01 = (ao_sig >> 6) & 3;
					const FaceLight lsig = use_vlight ? light_mask[u + v * u_dim] : FaceLight{{ 0, 0, 0, 0 }};
					const bool l_merge_u = (!use_vlight) || (lsig.c[0] == lsig.c[1] && lsig.c[3] == lsig.c[2]);
					const bool l_merge_v = (!use_vlight) || (lsig.c[0] == lsig.c[3] && lsig.c[1] == lsig.c[2]);
					const bool can_merge_u = l_merge_u && ((!use_ao) || (ao00 == ao10 && ao01 == ao11));
					const bool can_merge_v = l_merge_v && ((!use_ao) || (ao00 == ao01 && ao10 == ao11));

					int32_t width = 1;
					int32_t height = 1;
					if (can_merge_u) {
						while (u + width < u_dim
								&& vis_mask[u + width + v * u_dim] == packed
								&& (!use_vlight || light_mask[u + width + v * u_dim] == lsig)) {
							++width;
						}
					}
					if (can_merge_v) {
						bool can_grow = true;
						while (can_grow && v + height < v_dim) {
							const int32_t row = (v + height) * u_dim;
							for (int32_t k = 0; k < width; ++k) {
								if (vis_mask[u + k + row] != packed
										|| (use_vlight && light_mask[u + k + row] != lsig)) {
									can_grow = false;
									break;
								}
							}
							if (can_grow) {
								++height;
							}
						}
					}

					for (int32_t dv = 0; dv < height; ++dv) {
						const int32_t row = (v + dv) * u_dim;
						for (int32_t du = 0; du < width; ++du) {
							vis_mask[u + du + row] = -1;
						}
					}

					const int32_t item = packed & 0xFFFF;
					const int32_t color_code = (packed >> 16) & 0x7F;
					Color tint(1.0f, 1.0f, 1.0f, 1.0f);
					if (color_code > 0 && palette_count > 0) {
						const int32_t pidx = std::clamp(color_code - 1, 0, palette_count - 1);
						tint = palette_ptr[pidx];
					}
					const Color al = (item < albedo_count) ? albedo_ptr[item] : Color(1.0f, 1.0f, 1.0f, 1.0f);
					const Color eff(al.r * tint.r, al.g * tint.g, al.b * tint.b, 1.0f);

					const int32_t layer_idx = layer_ptr[item];
					const float rough = (item < rough_count) ? rough_ptr[item] : 1.0f;
					const Vector2 uv2_val(static_cast<float>(layer_idx), rough);

					int32_t cell_low[3] = { orig_arr[0], orig_arr[1], orig_arr[2] };
					cell_low[axis] += slice;
					cell_low[u_axis] += u;
					cell_low[v_axis] += v;

					Vector3 p00(
							static_cast<float>(cell_low[0]) * size_arr[0],
							static_cast<float>(cell_low[1]) * size_arr[1],
							static_cast<float>(cell_low[2]) * size_arr[2]);
					if (sign_i > 0) {
						p00[axis] += size_arr[axis];
					}
					float span_u = static_cast<float>(width) * size_arr[u_axis];
					float span_v = static_cast<float>(height) * size_arr[v_axis];
					if (seam_epsilon > 0.0f) {
						p00[u_axis] -= seam_epsilon;
						p00[v_axis] -= seam_epsilon;
						span_u += seam_epsilon * 2.0f;
						span_v += seam_epsilon * 2.0f;
					}
					Vector3 p10 = p00;
					p10[u_axis] += span_u;
					Vector3 p11 = p10;
					p11[v_axis] += span_v;
					Vector3 p01 = p00;
					p01[v_axis] += span_v;

					const float b00 = use_ao ? kAoBrightness[ao00] : 1.0f;
					const float b10 = use_ao ? kAoBrightness[ao10] : 1.0f;
					const float b11 = use_ao ? kAoBrightness[ao11] : 1.0f;
					const float b01 = use_ao ? kAoBrightness[ao01] : 1.0f;

					const int32_t first_idx = static_cast<int32_t>(arr_verts.size());
					arr_verts.push_back(p00);
					arr_verts.push_back(p10);
					arr_verts.push_back(p11);
					arr_verts.push_back(p01);

					arr_norms.push_back(normal);
					arr_norms.push_back(normal);
					arr_norms.push_back(normal);
					arr_norms.push_back(normal);

					arr_uvs.push_back(face_uv(p00, axis, sign_i));
					arr_uvs.push_back(face_uv(p10, axis, sign_i));
					arr_uvs.push_back(face_uv(p11, axis, sign_i));
					arr_uvs.push_back(face_uv(p01, axis, sign_i));

					arr_uv2s.push_back(uv2_val);
					arr_uv2s.push_back(uv2_val);
					arr_uv2s.push_back(uv2_val);
					arr_uv2s.push_back(uv2_val);

					arr_cols.push_back(Color(b00 * eff.r, b00 * eff.g, b00 * eff.b, 1.0f));
					arr_cols.push_back(Color(b10 * eff.r, b10 * eff.g, b10 * eff.b, 1.0f));
					arr_cols.push_back(Color(b11 * eff.r, b11 * eff.g, b11 * eff.b, 1.0f));
					arr_cols.push_back(Color(b01 * eff.r, b01 * eff.g, b01 * eff.b, 1.0f));

					if (use_vlight) {
						for (int32_t ci = 0; ci < 4; ++ci) {
							const uint32_t packed_c = lsig.c[ci];
							arr_custom0.push_back(static_cast<uint8_t>((packed_c >> 24) & 0xFF));
							arr_custom0.push_back(static_cast<uint8_t>((packed_c >> 16) & 0xFF));
							arr_custom0.push_back(static_cast<uint8_t>((packed_c >> 8) & 0xFF));
							arr_custom0.push_back(static_cast<uint8_t>(packed_c & 0xFF));
						}
					} else if (emit_uniform_sky) {
						for (int32_t ci = 0; ci < 4; ++ci) {
							arr_custom0.push_back(0);
							arr_custom0.push_back(0);
							arr_custom0.push_back(0);
							arr_custom0.push_back(255);
						}
					}

					if (sign_i > 0) {
						arr_inds.push_back(first_idx);
						arr_inds.push_back(first_idx + 2);
						arr_inds.push_back(first_idx + 1);
						arr_inds.push_back(first_idx);
						arr_inds.push_back(first_idx + 3);
						arr_inds.push_back(first_idx + 2);
					} else {
						arr_inds.push_back(first_idx);
						arr_inds.push_back(first_idx + 1);
						arr_inds.push_back(first_idx + 2);
						arr_inds.push_back(first_idx);
						arr_inds.push_back(first_idx + 2);
						arr_inds.push_back(first_idx + 3);
					}

					++debug_quads;
					u += width;
				}
			}

			// 2. Greedy opaque occluder / collision shell (material & AO agnostic)
			if (want_shell) {
				for (int32_t v = 0; v < v_dim; ++v) {
					int32_t u = 0;
					while (u < u_dim) {
						if (occ_mask[u + v * u_dim] == 0) {
							++u;
							continue;
						}
						int32_t width = 1;
						while (u + width < u_dim && occ_mask[u + width + v * u_dim] != 0) {
							++width;
						}
						int32_t height = 1;
						bool can_grow = true;
						while (can_grow && v + height < v_dim) {
							const int32_t row = (v + height) * u_dim;
							for (int32_t k = 0; k < width; ++k) {
								if (occ_mask[u + k + row] == 0) {
									can_grow = false;
									break;
								}
							}
							if (can_grow) {
								++height;
							}
						}
						for (int32_t dv = 0; dv < height; ++dv) {
							const int32_t row = (v + dv) * u_dim;
							for (int32_t du = 0; du < width; ++du) {
								occ_mask[u + du + row] = 0;
							}
						}

						int32_t cell_low[3] = { orig_arr[0], orig_arr[1], orig_arr[2] };
						cell_low[axis] += slice;
						cell_low[u_axis] += u;
						cell_low[v_axis] += v;

						Vector3 p00(
								static_cast<float>(cell_low[0]) * size_arr[0],
								static_cast<float>(cell_low[1]) * size_arr[1],
								static_cast<float>(cell_low[2]) * size_arr[2]);
						if (sign_i > 0) {
							p00[axis] += size_arr[axis];
						}
						Vector3 p10 = p00;
						p10[u_axis] += static_cast<float>(width) * size_arr[u_axis];
						Vector3 p11 = p10;
						p11[v_axis] += static_cast<float>(height) * size_arr[v_axis];
						Vector3 p01 = p00;
						p01[v_axis] += static_cast<float>(height) * size_arr[v_axis];

						const int32_t first_idx = static_cast<int32_t>(shell_verts.size());
						shell_verts.push_back(p00);
						shell_verts.push_back(p10);
						shell_verts.push_back(p11);
						shell_verts.push_back(p01);

						if (sign_i > 0) {
							shell_inds.push_back(first_idx);
							shell_inds.push_back(first_idx + 2);
							shell_inds.push_back(first_idx + 1);
							shell_inds.push_back(first_idx);
							shell_inds.push_back(first_idx + 3);
							shell_inds.push_back(first_idx + 2);
						} else {
							shell_inds.push_back(first_idx);
							shell_inds.push_back(first_idx + 1);
							shell_inds.push_back(first_idx + 2);
							shell_inds.push_back(first_idx);
							shell_inds.push_back(first_idx + 2);
							shell_inds.push_back(first_idx + 3);
						}

						u += width;
					}
				}
			}
		}
	}

	PackedVector3Array out_verts;
	out_verts.resize(static_cast<int64_t>(arr_verts.size()));
	if (!arr_verts.empty()) {
		std::memcpy(out_verts.ptrw(), arr_verts.data(), arr_verts.size() * sizeof(Vector3));
	}
	PackedVector3Array out_norms;
	out_norms.resize(static_cast<int64_t>(arr_norms.size()));
	if (!arr_norms.empty()) {
		std::memcpy(out_norms.ptrw(), arr_norms.data(), arr_norms.size() * sizeof(Vector3));
	}
	PackedVector2Array out_uvs;
	out_uvs.resize(static_cast<int64_t>(arr_uvs.size()));
	if (!arr_uvs.empty()) {
		std::memcpy(out_uvs.ptrw(), arr_uvs.data(), arr_uvs.size() * sizeof(Vector2));
	}
	PackedVector2Array out_uv2s;
	out_uv2s.resize(static_cast<int64_t>(arr_uv2s.size()));
	if (!arr_uv2s.empty()) {
		std::memcpy(out_uv2s.ptrw(), arr_uv2s.data(), arr_uv2s.size() * sizeof(Vector2));
	}
	PackedColorArray out_cols;
	out_cols.resize(static_cast<int64_t>(arr_cols.size()));
	if (!arr_cols.empty()) {
		std::memcpy(out_cols.ptrw(), arr_cols.data(), arr_cols.size() * sizeof(Color));
	}
	PackedInt32Array out_inds;
	out_inds.resize(static_cast<int64_t>(arr_inds.size()));
	if (!arr_inds.empty()) {
		std::memcpy(out_inds.ptrw(), arr_inds.data(), arr_inds.size() * sizeof(int32_t));
	}

	PackedVector3Array out_shell_verts;
	PackedInt32Array out_shell_inds;
	if (want_shell && !shell_verts.empty()) {
		out_shell_verts.resize(static_cast<int64_t>(shell_verts.size()));
		std::memcpy(out_shell_verts.ptrw(), shell_verts.data(), shell_verts.size() * sizeof(Vector3));
		out_shell_inds.resize(static_cast<int64_t>(shell_inds.size()));
		std::memcpy(out_shell_inds.ptrw(), shell_inds.data(), shell_inds.size() * sizeof(int32_t));
	}

	PackedInt32Array out_fallback;
	if (!fallback_coords.empty()) {
		out_fallback.resize(static_cast<int64_t>(fallback_coords.size()));
		std::memcpy(out_fallback.ptrw(), fallback_coords.data(), fallback_coords.size() * sizeof(int32_t));
	}

	PackedByteArray out_custom0;
	if (!arr_custom0.empty()) {
		out_custom0.resize(static_cast<int64_t>(arr_custom0.size()));
		std::memcpy(out_custom0.ptrw(), arr_custom0.data(), arr_custom0.size());
	}

	out["array_vertices"] = out_verts;
	out["array_normals"] = out_norms;
	out["array_uvs"] = out_uvs;
	out["array_uv2s"] = out_uv2s;
	out["array_colors"] = out_cols;
	out["array_custom0"] = out_custom0;
	out["array_indices"] = out_inds;
	out["shell_vertices"] = out_shell_verts;
	out["shell_indices"] = out_shell_inds;
	out["fallback_coords"] = out_fallback;
	out["debug_faces"] = debug_faces;
	out["debug_quads"] = debug_quads;
	return out;
}
