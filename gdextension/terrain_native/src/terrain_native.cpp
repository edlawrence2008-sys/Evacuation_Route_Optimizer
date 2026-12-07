#include "terrain_native.h"

#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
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
