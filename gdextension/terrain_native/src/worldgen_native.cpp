#include "worldgen_native.h"

#include <godot_cpp/core/class_db.hpp>

#include <algorithm>
#include <array>
#include <cmath>
#include <cstring>
#include <vector>

using namespace godot;

namespace {

inline int32_t floor_div16(int32_t v) {
	return (v >= 0) ? (v / 16) : -(((-v) + 15) / 16);
}

inline int32_t unpack_item_id(int32_t packed, int32_t fallback_item) {
	if (packed < 0) return fallback_item;
	return (packed >> 8) & 0xFFFF;
}

} // namespace

void WorldgenNative::_bind_methods() {
	ClassDB::bind_method(D_METHOD("compile_pack", "pack_dict", "seed"), &WorldgenNative::compile_pack);
	ClassDB::bind_method(D_METHOD("is_compiled"), &WorldgenNative::is_compiled);
	ClassDB::bind_method(D_METHOD("get_last_error"), &WorldgenNative::get_last_error);
	ClassDB::bind_method(
			D_METHOD("generate_chunk_sections", "chunk", "min_y", "max_y", "water_level", "bedrock_packed", "default_stone_packed"),
			&WorldgenNative::generate_chunk_sections);
	ClassDB::bind_method(
			D_METHOD("generate_chunk_bundle", "chunk", "min_y", "max_y", "water_level", "bedrock_packed", "default_stone_packed", "emit_water"),
			&WorldgenNative::generate_chunk_bundle,
			DEFVAL(true));
	ClassDB::bind_method(
			D_METHOD("sample_column_info", "x", "z", "min_y", "max_y", "water_level", "default_stone_packed"),
			&WorldgenNative::sample_column_info);
	ClassDB::bind_method(
			D_METHOD("sample_lod_grid", "origin_x", "origin_z", "grid_span", "step", "min_y", "max_y", "water_level", "default_stone_packed"),
			&WorldgenNative::sample_lod_grid);
	ClassDB::bind_method(
			D_METHOD("plan_watershed", "origin_x", "origin_z", "size_x", "size_z", "sea_level", "min_y", "max_y", "cell_step", "min_accumulation"),
			&WorldgenNative::plan_watershed,
			DEFVAL(8),
			DEFVAL(16.0f));
	ClassDB::bind_method(
			D_METHOD("sample_river_at", "x", "z"),
			&WorldgenNative::sample_river_at);
	ClassDB::bind_method(
			D_METHOD("generate_chunk_water", "chunk", "min_y", "max_y", "sea_level"),
			&WorldgenNative::generate_chunk_water);
}

bool WorldgenNative::compile_pack(const Dictionary &pack_dict, int32_t seed) {
	compiled_ = false;
	last_error_ = String();
	graph_.clear();
	biomes_.clear();
	surface_rules_.clear();
	watershed_.clear();
	bank_styles_.clear();
	fn_final_density_ = -1;
	fn_surface_density_ = -1;
	fn_temperature_ = -1;
	fn_humidity_ = -1;
	fn_continentalness_ = -1;
	fn_erosion_ = -1;
	fn_ridges_ = -1;
	fn_erosion_ridge_ = -1;
	erosion_ridge_slot_ = -1;

	String err;
	if (!graph_.compile(pack_dict, seed, err)) {
		last_error_ = err;
		return false;
	}

	const Dictionary router = pack_dict.get("noise_router", Dictionary());
	const String final_name = String(router.get("final_density", "final_density"));
	fn_final_density_ = graph_.find_function(final_name);
	if (fn_final_density_ < 0) {
		last_error_ = String("Missing final_density function: ") + final_name;
		return false;
	}

	const String surf_name = String(router.get("surface_density", final_name));
	fn_surface_density_ = graph_.find_function(surf_name);
	if (fn_surface_density_ < 0) {
		fn_surface_density_ = fn_final_density_;
	}

	fn_temperature_ = graph_.find_function(String(router.get("temperature", "temperature")));
	fn_humidity_ = graph_.find_function(String(router.get("humidity", "humidity")));
	fn_continentalness_ = graph_.find_function(String(router.get("continentalness", "continentalness")));
	fn_erosion_ = graph_.find_function(String(router.get("erosion", "erosion")));
	fn_ridges_ = graph_.find_function(String(router.get("ridges", "ridges")));
	fn_erosion_ridge_ = graph_.find_function("erosion_ridge");
	erosion_ridge_slot_ = graph_.find_erosion_ridge_slot(fn_erosion_ridge_);

	const Array biomes_arr = pack_dict.get("biomes", Array());
	const Dictionary tag_bits = pack_dict.get("biome_tag_bits", Dictionary());
	if (!biomes_.compile(biomes_arr, tag_bits, err)) {
		last_error_ = err;
		return false;
	}

	const Variant root_rule = pack_dict.get("surface_rule", Variant());
	if (root_rule.get_type() != Variant::NIL) {
		if (!surface_rules_.compile(root_rule, graph_, biomes_, err)) {
			last_error_ = err;
			return false;
		}
	}

	const Array bs_arr = pack_dict.get("bank_styles", Array());
	for (int32_t i = 0; i < bs_arr.size(); ++i) {
		const Dictionary bd = bs_arr[i];
		BankStyleDef bs;
		bs.priority = static_cast<int32_t>(int64_t(bd.get("priority", 0)));
		bs.tag_mask = static_cast<uint64_t>(int64_t(bd.get("tag_mask", 0)));
		const Array bids = bd.get("biome_ids", Array());
		for (int32_t j = 0; j < bids.size(); ++j) {
			bs.biome_ids.push_back(static_cast<int32_t>(int64_t(bids[j])));
		}
		bs.bed_packed = static_cast<int32_t>(int64_t(bd.get("bed_packed", -1)));
		bs.waterline_packed = static_cast<int32_t>(int64_t(bd.get("waterline_packed", -1)));
		bs.bank_packed = static_cast<int32_t>(int64_t(bd.get("bank_packed", -1)));
		bs.top_bank_packed = static_cast<int32_t>(int64_t(bd.get("top_bank_packed", -1)));
		bs.cliff_packed = static_cast<int32_t>(int64_t(bd.get("cliff_packed", -1)));
		bs.waterline_reach = static_cast<float>(double(bd.get("waterline_reach", 0.35)));
		bs.bank_reach = static_cast<float>(double(bd.get("bank_reach", 0.9)));
		bs.top_bank_reach = static_cast<float>(double(bd.get("top_bank_reach", 1.7)));
		bank_styles_.push_back(std::move(bs));
	}

	compiled_ = true;
	return true;
}

const WorldgenNative::BankStyleDef *WorldgenNative::match_bank_style(int32_t biome_id, uint64_t tag_mask) const {
	const BankStyleDef *best_tag = nullptr;
	const BankStyleDef *fallback = nullptr;
	for (const BankStyleDef &bs : bank_styles_) {
		for (int32_t bid : bs.biome_ids) {
			if (bid == biome_id) return &bs;
		}
		if (best_tag == nullptr && bs.tag_mask != 0ULL && (bs.tag_mask & tag_mask) != 0ULL) {
			best_tag = &bs;
		}
		if (fallback == nullptr && bs.biome_ids.empty() && bs.tag_mask == 0ULL) {
			fallback = &bs;
		}
	}
	if (best_tag != nullptr) return best_tag;
	return fallback;
}

WorldgenNative::ClimateSample WorldgenNative::sample_climate(
		float x,
		float z,
		terrain_density::ColumnCache2D *cache) const {
	ClimateSample c;
	if (fn_temperature_ >= 0) c.temperature = graph_.eval_at(fn_temperature_, x, 0.0f, z, cache);
	if (fn_humidity_ >= 0) c.humidity = graph_.eval_at(fn_humidity_, x, 0.0f, z, cache);
	if (fn_continentalness_ >= 0) c.continentalness = graph_.eval_at(fn_continentalness_, x, 0.0f, z, cache);
	if (fn_erosion_ >= 0) c.erosion = graph_.eval_at(fn_erosion_, x, 0.0f, z, cache);
	if (fn_ridges_ >= 0) c.ridges = graph_.eval_at(fn_ridges_, x, 0.0f, z, cache);
	return c;
}

int32_t WorldgenNative::sample_biome_at(const ClimateSample &c, float depth) const {
	return biomes_.sample(c.temperature, c.humidity, c.continentalness, c.erosion, c.ridges, depth);
}

Array WorldgenNative::generate_chunk_sections(
		Vector2i chunk,
		int32_t min_y,
		int32_t max_y,
		int32_t water_level,
		int32_t bedrock_packed,
		int32_t default_stone_packed) const {
	Dictionary bundle = build_chunk_internal(
			chunk, min_y, max_y, water_level, bedrock_packed, default_stone_packed, false, false);
	return bundle.get("sections", Array());
}

Dictionary WorldgenNative::generate_chunk_bundle(
		Vector2i chunk,
		int32_t min_y,
		int32_t max_y,
		int32_t water_level,
		int32_t bedrock_packed,
		int32_t default_stone_packed,
		bool emit_water) const {
	return build_chunk_internal(
			chunk, min_y, max_y, water_level, bedrock_packed, default_stone_packed, emit_water, true);
}

Dictionary WorldgenNative::build_chunk_internal(
		Vector2i chunk,
		int32_t min_y,
		int32_t max_y,
		int32_t water_level,
		int32_t bedrock_packed,
		int32_t default_stone_packed,
		bool emit_water,
		bool emit_meta) const {
	Dictionary out;
	Array result;
	if (!compiled_ || max_y < min_y) {
		out["sections"] = result;
		return out;
	}

	const int32_t height = max_y - min_y + 1;
	std::array<float, 25> coarse_ridge;
	coarse_ridge.fill(-1.0f);
	std::vector<uint8_t> solid;
	graph_.evaluate_chunk_solid_3d(
			fn_final_density_, chunk.x, chunk.y, min_y, max_y, solid,
			erosion_ridge_slot_ >= 0 ? coarse_ridge.data() : nullptr, erosion_ridge_slot_);
	if (solid.size() != static_cast<size_t>(16 * height * 16)) {
		out["sections"] = result;
		return out;
	}

	const int32_t origin_x = chunk.x * 16;
	const int32_t origin_z = chunk.y * 16;

	// Pre-sample river/lake geometry only if the dilated watershed chunk mask overlaps this chunk.
	std::array<terrain_river::RiverSample, 256> col_river;
	const bool has_rivers = watershed_.is_planned() && watershed_.chunk_may_have_river(chunk.x, chunk.y);
	if (has_rivers) {
		for (int32_t lz = 0; lz < 16; ++lz) {
			const float wz = static_cast<float>(origin_z + lz);
			for (int32_t lx = 0; lx < 16; ++lx) {
				const float wx = static_cast<float>(origin_x + lx);
				const terrain_river::RiverSample rs = watershed_.sample(wx, wz);
				const int32_t col_off = lx + lz * 16;
				col_river[col_off] = rs;
				if (rs.in_channel || rs.is_lake) {
					const int32_t carve_from = std::max(min_y + 1, rs.bed_y + 1);
					const int32_t carve_to = max_y;
					for (int32_t wy = carve_from; wy <= carve_to; ++wy) {
						solid[col_off + (wy - min_y) * 256] = 0u;
					}
				} else if (rs.active && rs.bank_ring_ratio > 0.0f) {
					float valley_reach = 1.7f;
					if (rs.side < 0.0f) {
						valley_reach = 2.2f;
					} else if (rs.side > 0.0f && std::abs(rs.bend) > 0.25f) {
						valley_reach = 1.2f;
					}
					if (rs.bank_ring_ratio < valley_reach) {
						int32_t cur_top = min_y - 1;
						for (int32_t ly = height - 1; ly >= 0; --ly) {
							if (solid[col_off + ly * 256] != 0u) {
								cur_top = min_y + ly;
								break;
							}
						}
						const int32_t shoulder_floor = rs.water_y + 1;
						if (cur_top > shoulder_floor) {
							const float vt = std::clamp(rs.bank_ring_ratio / valley_reach, 0.0f, 1.0f);
							const float vs = vt * vt * (3.0f - 2.0f * vt);
							const int32_t target_y = static_cast<int32_t>(std::round(
									static_cast<float>(shoulder_floor) +
									static_cast<float>(cur_top - shoulder_floor) * vs));
							if (target_y < cur_top) {
								const int32_t carve_from = std::max(min_y + 1, target_y + 1);
								for (int32_t wy = carve_from; wy <= cur_top; ++wy) {
									solid[col_off + (wy - min_y) * 256] = 0u;
								}
							}
						}
					}
				}
			}
		}
	}

	// Remove 1-block-wide interior rock needles and floating single-voxel specks.
	for (int32_t ly = height - 1; ly >= 1; --ly) {
		const size_t slice_off = static_cast<size_t>(ly) * 256u;
		for (int32_t lz = 1; lz < 15; ++lz) {
			for (int32_t lx = 1; lx < 15; ++lx) {
				const size_t idx = static_cast<size_t>(lx + lz * 16) + slice_off;
				if (solid[idx] == 0u) continue;
				if (solid[idx - 1] == 0u && solid[idx + 1] == 0u &&
						solid[idx - 16] == 0u && solid[idx + 16] == 0u) {
					solid[idx] = 0u;
				}
			}
		}
	}

	// 18x18 surface height grid: interior from 3D solid mask, 60-cell 1-block border from preliminary surface.
	std::array<int32_t, 18 * 18> surf_grid;
	surf_grid.fill(min_y - 1);

	for (int32_t lz = 0; lz < 16; ++lz) {
		for (int32_t lx = 0; lx < 16; ++lx) {
			const int32_t col_off = lx + lz * 16;
			int32_t top = min_y - 1;
			for (int32_t ly = height - 1; ly >= 0; --ly) {
				if (solid[col_off + ly * 256] != 0u) {
					top = min_y + ly;
					break;
				}
			}
			surf_grid[(lx + 1) + (lz + 1) * 18] = top;
		}
	}

	terrain_density::ColumnCache2D cache;
	for (int32_t gx = 1; gx <= 16; ++gx) {
		const float wx = static_cast<float>(origin_x + gx - 1);
		surf_grid[gx + 0 * 18] = graph_.sample_preliminary_surface(
				fn_surface_density_, wx, static_cast<float>(origin_z - 1), min_y, max_y, &cache);
		surf_grid[gx + 17 * 18] = graph_.sample_preliminary_surface(
				fn_surface_density_, wx, static_cast<float>(origin_z + 16), min_y, max_y, &cache);
	}
	for (int32_t gz = 1; gz <= 16; ++gz) {
		const float wz = static_cast<float>(origin_z + gz - 1);
		surf_grid[0 + gz * 18] = graph_.sample_preliminary_surface(
				fn_surface_density_, static_cast<float>(origin_x - 1), wz, min_y, max_y, &cache);
		surf_grid[17 + gz * 18] = graph_.sample_preliminary_surface(
				fn_surface_density_, static_cast<float>(origin_x + 16), wz, min_y, max_y, &cache);
	}

	// Quart (5x5 coarse) climate evaluation + bilinear interpolation for 16x16 biomes.
	std::array<ClimateSample, 25> coarse_climate;
	for (int32_t gz = 0; gz < 5; ++gz) {
		const float wz = static_cast<float>(origin_z + gz * 4);
		for (int32_t gx = 0; gx < 5; ++gx) {
			const float wx = static_cast<float>(origin_x + gx * 4);
			cache.reset(graph_.cache_slot_count());
			coarse_climate[gx + gz * 5] = sample_climate(wx, wz, &cache);
		}
	}

	std::array<int32_t, 256> col_biome_idx;
	std::array<int32_t, 256> col_slope;

	for (int32_t lz = 0; lz < 16; ++lz) {
		const int32_t qz = lz >> 2;
		const float tz = static_cast<float>(lz & 3) * 0.25f;
		for (int32_t lx = 0; lx < 16; ++lx) {
			const int32_t gx = lx + 1;
			const int32_t gz = lz + 1;
			const int32_t h = surf_grid[gx + gz * 18];
			int32_t slope = 0;
			if (h >= min_y) {
				const int32_t he = surf_grid[(gx + 1) + gz * 18];
				const int32_t hw = surf_grid[(gx - 1) + gz * 18];
				const int32_t hs = surf_grid[gx + (gz + 1) * 18];
				const int32_t hn = surf_grid[gx + (gz - 1) * 18];
				if (he >= min_y) slope = std::max(slope, std::abs(he - h));
				if (hw >= min_y) slope = std::max(slope, std::abs(hw - h));
				if (hs >= min_y) slope = std::max(slope, std::abs(hs - h));
				if (hn >= min_y) slope = std::max(slope, std::abs(hn - h));
			}
			col_slope[lx + lz * 16] = slope;

			const int32_t qx = lx >> 2;
			const float tx = static_cast<float>(lx & 3) * 0.25f;
			const ClimateSample &c00 = coarse_climate[qx + qz * 5];
			const ClimateSample &c10 = coarse_climate[(qx + 1) + qz * 5];
			const ClimateSample &c01 = coarse_climate[qx + (qz + 1) * 5];
			const ClimateSample &c11 = coarse_climate[(qx + 1) + (qz + 1) * 5];
			auto bilerp = [tx, tz](float a, float b, float c, float d) -> float {
				const float ab = a + (b - a) * tx;
				const float cd = c + (d - c) * tx;
				return ab + (cd - ab) * tz;
			};
			ClimateSample c;
			c.temperature = bilerp(c00.temperature, c10.temperature, c01.temperature, c11.temperature);
			c.humidity = bilerp(c00.humidity, c10.humidity, c01.humidity, c11.humidity);
			c.continentalness = bilerp(c00.continentalness, c10.continentalness, c01.continentalness, c11.continentalness);
			c.erosion = bilerp(c00.erosion, c10.erosion, c01.erosion, c11.erosion);
			c.ridges = bilerp(c00.ridges, c10.ridges, c01.ridges, c11.ridges);

			// Feather biome borders organically without disturbing elevation/ocean boundaries.
			const uint32_t bh = terrain_noise::hash_2d(graph_.seed(), origin_x + lx, origin_z + lz, 4099);
			const float dt = (static_cast<float>(bh & 0xFFFFu) / 32767.5f - 1.0f) * 0.025f;
			const float dh = (static_cast<float>((bh >> 16) & 0xFFFFu) / 32767.5f - 1.0f) * 0.025f;
			c.temperature += dt;
			c.humidity += dh;
			col_biome_idx[lx + lz * 16] = sample_biome_at(c, 0.0f);
		}
	}

	const int32_t sy_min = floor_div16(min_y);
	const int32_t sy_max = floor_div16(max_y);
	const int32_t sy_count = sy_max - sy_min + 1;

	std::vector<std::array<int32_t, 4096>> sec_cells(sy_count);
	std::vector<int32_t> sec_counts(sy_count, 0);
	for (auto &arr : sec_cells) {
		arr.fill(-1);
	}

	std::vector<int32_t> depth_below(height, 0);
	const int32_t deep_depth = surface_rules_.deep_fast_depth();
	const int32_t deep_packed = surface_rules_.deep_fast_packed() >= 0
			? surface_rules_.deep_fast_packed()
			: default_stone_packed;
	const bool has_coarse_ridge = (erosion_ridge_slot_ >= 0 && coarse_ridge[0] >= 0.0f);

	for (int32_t lz = 0; lz < 16; ++lz) {
		const int32_t wz = origin_z + lz;
		const int32_t qz = lz >> 2;
		const float tz = static_cast<float>(lz & 3) * 0.25f;
		for (int32_t lx = 0; lx < 16; ++lx) {
			const int32_t wx = origin_x + lx;
			const int32_t col_idx = lx + lz * 16;
			const int32_t surface_y = surf_grid[(lx + 1) + (lz + 1) * 18];
			const terrain_surface::BiomeDef &bdef = biomes_.get(col_biome_idx[col_idx]);

			// Pass 1 (bottom-up): stone_depth_below (1 = bottom face above cave ceiling)
			int32_t d_below = 0;
			for (int32_t ly = 0; ly < height; ++ly) {
				if (solid[col_idx + ly * 256] != 0u) {
					++d_below;
					depth_below[ly] = d_below;
				} else {
					d_below = 0;
					depth_below[ly] = 0;
				}
			}

			// Pass 2 (top-down): stone_depth_above + surface rule evaluation
			terrain_surface::SurfaceEvalContext ctx;
			ctx.x = wx;
			ctx.z = wz;
			ctx.surface_y = surface_y;
			ctx.water_level = water_level;
			ctx.slope_delta = col_slope[col_idx];
			ctx.biome_id = bdef.id;
			ctx.biome_tag_mask = bdef.tag_mask;
			cache.reset(graph_.cache_slot_count());
			if (has_coarse_ridge) {
				const int32_t qx = lx >> 2;
				const float tx = static_cast<float>(lx & 3) * 0.25f;
				const float r00 = coarse_ridge[qx + qz * 5];
				const float r10 = coarse_ridge[(qx + 1) + qz * 5];
				const float r01 = coarse_ridge[qx + (qz + 1) * 5];
				const float r11 = coarse_ridge[(qx + 1) + (qz + 1) * 5];
				const float r0 = r00 + (r10 - r00) * tx;
				const float r1 = r01 + (r11 - r01) * tx;
				cache.set(erosion_ridge_slot_, r0 + (r1 - r0) * tz);
			}
			ctx.cache = &cache;

			const bool river_active = has_rivers && col_river[col_idx].active;
			const BankStyleDef *bs = river_active ? match_bank_style(bdef.id, bdef.tag_mask) : nullptr;

			int32_t d_above = 0;
			for (int32_t ly = height - 1; ly >= 0; --ly) {
				const int32_t wy = min_y + ly;
				int32_t cell_val = -1;

				if (ly == 0 && bedrock_packed >= 0) {
					cell_val = bedrock_packed;
				} else if (solid[col_idx + ly * 256] != 0u) {
					++d_above;
					if (deep_depth >= 0 && d_above > deep_depth && (!river_active || d_above > 2)) {
						cell_val = deep_packed;
					} else {
						ctx.y = wy;
						ctx.stone_depth_above = d_above;
						ctx.stone_depth_below = depth_below[ly];

						cell_val = surface_rules_.evaluate(ctx, graph_);
						if (cell_val < 0) {
							cell_val = default_stone_packed;
						}

						if (bs != nullptr) {
							const terrain_river::RiverSample &rs = col_river[col_idx];
							if ((rs.in_channel || rs.is_lake) && d_above <= 2 && bs->bed_packed >= 0) {
								cell_val = bs->bed_packed;
							} else if (d_above == 1) {
								if ((col_slope[col_idx] >= 3 || (rs.side > 0.0f && std::abs(rs.bend) > 0.35f)) && bs->cliff_packed >= 0) {
									cell_val = bs->cliff_packed;
								} else if (rs.bank_ring_ratio <= bs->waterline_reach && bs->waterline_packed >= 0) {
									cell_val = bs->waterline_packed;
								} else if (rs.bank_ring_ratio <= bs->bank_reach && bs->bank_packed >= 0) {
									cell_val = bs->bank_packed;
								} else if (rs.bank_ring_ratio <= bs->top_bank_reach && bs->top_bank_packed >= 0) {
									cell_val = bs->top_bank_packed;
								}
							}
						}
					}
				} else {
					d_above = 0;
				}

				if (cell_val >= 0) {
					const int32_t sy = floor_div16(wy);
					const int32_t s_idx = sy - sy_min;
					const int32_t local_y = wy - sy * 16;
					const int32_t cell_idx = lx + (lz << 4) + (local_y << 8);
					sec_cells[s_idx][cell_idx] = cell_val;
					++sec_counts[s_idx];
				}
			}
		}
	}

	// Pack each non-empty section into [sy, bits, count, palette, indices].
	for (int32_t s_idx = 0; s_idx < sy_count; ++s_idx) {
		const int32_t count = sec_counts[s_idx];
		if (count <= 0) {
			continue;
		}
		const int32_t sy = sy_min + s_idx;
		const auto &raw_cells = sec_cells[s_idx];

		if (count == 4096 && raw_cells[0] >= 0) {
			const int32_t first_v = raw_cells[0];
			bool all_same = true;
			for (int32_t i = 1; i < 4096; ++i) {
				if (raw_cells[i] != first_v) {
					all_same = false;
					break;
				}
			}
			if (all_same) {
				PackedInt32Array pal_arr;
				pal_arr.resize(2);
				pal_arr.set(0, -1);
				pal_arr.set(1, first_v);

				PackedByteArray bytes;
				bytes.resize(512);
				std::memset(bytes.ptrw(), 0xFF, 512);

				Array entry;
				entry.resize(5);
				entry[0] = sy;
				entry[1] = 1;
				entry[2] = 4096;
				entry[3] = pal_arr;
				entry[4] = bytes;
				result.append(entry);
				continue;
			}
		}

		std::vector<int32_t> pal;
		pal.reserve(16);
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
				if (pal.size() < 256) {
					p_idx = static_cast<int32_t>(pal.size());
					pal.push_back(v);
				} else {
					p_idx = 1;
				}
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

	out["sections"] = result;

	if (emit_meta) {
		PackedInt32Array surf_y_arr;
		PackedInt32Array slope_arr;
		PackedInt32Array biome_idx_arr;
		surf_y_arr.resize(256);
		slope_arr.resize(256);
		biome_idx_arr.resize(256);
		int32_t *sy_w = surf_y_arr.ptrw();
		int32_t *sl_w = slope_arr.ptrw();
		int32_t *bi_w = biome_idx_arr.ptrw();
		for (int32_t lz = 0; lz < 16; ++lz) {
			for (int32_t lx = 0; lx < 16; ++lx) {
				const int32_t ci = lx + lz * 16;
				sy_w[ci] = surf_grid[(lx + 1) + (lz + 1) * 18];
				sl_w[ci] = col_slope[ci];
				bi_w[ci] = col_biome_idx[ci];
			}
		}
		Array biome_names;
		biome_names.resize(biomes_.count());
		for (int32_t b = 0; b < biomes_.count(); ++b) {
			biome_names[b] = biomes_.get(b).name;
		}
		out["surface_y"] = surf_y_arr;
		out["slope_delta"] = slope_arr;
		out["biome_indices"] = biome_idx_arr;
		out["biome_names"] = biome_names;
	}

	if (emit_water) {
		Dictionary water_out;
		PackedInt32Array columns;
		PackedInt32Array surface_levels;
		PackedInt32Array falling_columns;
		PackedInt32Array flow_coords;
		PackedVector2Array flow_vecs;

		std::array<terrain_river::RiverSample, 18 * 18> rgrid;
		if (has_rivers) {
			for (int32_t gz = 0; gz < 18; ++gz) {
				const float wz = static_cast<float>(origin_z + gz - 1);
				for (int32_t gx = 0; gx < 18; ++gx) {
					if (gx >= 1 && gx <= 16 && gz >= 1 && gz <= 16) {
						rgrid[gx + gz * 18] = col_river[(gx - 1) + (gz - 1) * 16];
					} else {
						const float wx = static_cast<float>(origin_x + gx - 1);
						rgrid[gx + gz * 18] = watershed_.sample(wx, wz);
					}
				}
			}
		}

		const float min_yf = static_cast<float>(min_y);
		const float max_yf = static_cast<float>(max_y) + 0.875f;
		const float sea_yf = static_cast<float>(water_level) + 0.875f;

		for (int32_t lz = 0; lz < 16; ++lz) {
			const int32_t wz = origin_z + lz;
			const int32_t gz = lz + 1;
			for (int32_t lx = 0; lx < 16; ++lx) {
				const int32_t wx = origin_x + lx;
				const int32_t gx = lx + 1;
				const int32_t top_y = surf_grid[gx + gz * 18];
				const int32_t nb_idx[4] = {
					(gx + 1) + gz * 18,
					(gx - 1) + gz * 18,
					gx + (gz + 1) * 18,
					gx + (gz - 1) * 18,
				};

				auto sample_max_nb_water = [&](float base_yf, int32_t base_top, float &out_max_yf, int32_t &out_max_top) {
					out_max_yf = base_yf;
					out_max_top = base_top;
					if (!has_rivers) {
						return;
					}
					for (int32_t k = 0; k < 4; ++k) {
						const terrain_river::RiverSample &nb = rgrid[nb_idx[k]];
						if (nb.in_channel || nb.is_lake) {
							const float nb_yf = std::clamp(std::max(nb.water_y_f, sea_yf), min_yf, max_yf);
							const int32_t nb_top = std::clamp(static_cast<int32_t>(std::floor(nb_yf)), min_y, max_y);
							out_max_yf = std::max(out_max_yf, nb_yf);
							out_max_top = std::max(out_max_top, nb_top);
						}
					}
				};

				if (has_rivers) {
					const terrain_river::RiverSample &rs = rgrid[gx + gz * 18];
					if (rs.in_channel && top_y >= min_y) {
						const float wy_f = std::clamp(std::max(rs.water_y_f, sea_yf), min_yf, max_yf);
						const int32_t wy_top = std::clamp(static_cast<int32_t>(std::floor(wy_f)), min_y, max_y);

						// If the actual terrain floor is deep below an elevated river (e.g. a cave shaft),
						// emit a falling waterfall straight down to the real floor.
						if (wy_top > water_level && top_y < rs.bed_y - 2) {
							const int32_t fall_bot = std::clamp(top_y + 1, min_y + 1, wy_top);
							if (fall_bot <= wy_top) {
								falling_columns.append(wx);
								falling_columns.append(fall_bot);
								falling_columns.append(wy_top);
								falling_columns.append(wz);
							}
							flow_coords.append(wx);
							flow_coords.append(wz);
							flow_vecs.append(Vector2(rs.flow_x, rs.flow_z));
							continue;
						}

						const int32_t bed_y = std::min(top_y, rs.bed_y);
						const int32_t wy_bot = std::clamp(bed_y + 1, min_y + 1, wy_top);
						if (wy_top < wy_bot) {
							continue;
						}

						const float frac = wy_f - static_cast<float>(wy_top);
						const int32_t sub_lvl = std::clamp(static_cast<int32_t>(std::lround((frac / 0.875f) * 8.0f)), 3, 8);

						if (wy_top > wy_bot) {
							columns.append(wx);
							columns.append(wy_bot);
							columns.append(wy_top - 1);
							columns.append(wz);
						}
						surface_levels.append(wx);
						surface_levels.append(wy_top);
						surface_levels.append(wz);
						surface_levels.append(sub_lvl);

						flow_coords.append(wx);
						flow_coords.append(wz);
						flow_vecs.append(Vector2(rs.flow_x, rs.flow_z));

						float max_nb_yf = wy_f;
						int32_t max_nb_top = wy_top;
						sample_max_nb_water(wy_f, wy_top, max_nb_yf, max_nb_top);

						if (max_nb_yf - wy_f >= 1.5f && max_nb_top > wy_top) {
							falling_columns.append(wx);
							falling_columns.append(wy_top + 1);
							falling_columns.append(std::min(max_y, max_nb_top));
							falling_columns.append(wz);
						}
						continue;
					} else if (rs.is_lake && top_y >= min_y) {
						const int32_t wy_top = std::clamp(std::max(rs.water_y, water_level), min_y, max_y);
						const int32_t bed_y = std::min(top_y, rs.bed_y);
						const int32_t wy_bot = std::clamp(bed_y + 1, min_y + 1, wy_top);
						if (wy_bot <= wy_top) {
							columns.append(wx);
							columns.append(wy_bot);
							columns.append(wy_top);
							columns.append(wz);
						}
						const float lake_yf = static_cast<float>(wy_top) + 0.875f;
						float max_nb_yf = lake_yf;
						int32_t max_nb_top = wy_top;
						sample_max_nb_water(lake_yf, wy_top, max_nb_yf, max_nb_top);
						if (max_nb_yf - lake_yf >= 1.5f && max_nb_top > wy_top) {
							falling_columns.append(wx);
							falling_columns.append(wy_top + 1);
							falling_columns.append(std::min(max_y, max_nb_top));
							falling_columns.append(wz);
						}
						continue;
					}
				}

				if (top_y >= min_y && top_y < water_level) {
					const int32_t wy_top = std::clamp(water_level, min_y, max_y);
					const int32_t wy_bot = std::clamp(top_y + 1, min_y + 1, wy_top);
					if (wy_bot <= wy_top) {
						columns.append(wx);
						columns.append(wy_bot);
						columns.append(wy_top);
						columns.append(wz);
					}
					if (has_rivers) {
						const float ocean_yf = static_cast<float>(wy_top) + 0.875f;
						float max_nb_yf = ocean_yf;
						int32_t max_nb_top = wy_top;
						sample_max_nb_water(ocean_yf, wy_top, max_nb_yf, max_nb_top);
						if (max_nb_yf - ocean_yf >= 1.5f && max_nb_top > wy_top) {
							falling_columns.append(wx);
							falling_columns.append(wy_top + 1);
							falling_columns.append(std::min(max_y, max_nb_top));
							falling_columns.append(wz);
						}
					}
				} else if (has_rivers && top_y >= min_y) {
					// Dry open drop-off or cave mouth directly beside an elevated river:
					// emit a waterfall column straight down to the lower floor instead of damming it.
					const float floor_yf = static_cast<float>(top_y) + 0.875f;
					float max_nb_yf = floor_yf;
					int32_t max_nb_top = top_y;
					sample_max_nb_water(floor_yf, top_y, max_nb_yf, max_nb_top);
					if (max_nb_yf - floor_yf >= 1.5f && max_nb_top > top_y + 1) {
						falling_columns.append(wx);
						falling_columns.append(std::max(min_y + 1, top_y + 1));
						falling_columns.append(std::min(max_y, max_nb_top));
						falling_columns.append(wz);
					}
				}
			}
		}

		if (!columns.is_empty()) {
			water_out["columns"] = columns;
		}
		if (!surface_levels.is_empty()) {
			water_out["surface_levels"] = surface_levels;
		}
		if (!falling_columns.is_empty()) {
			water_out["falling_columns"] = falling_columns;
		}
		if (!flow_coords.is_empty()) {
			water_out["flow_coords"] = flow_coords;
			water_out["flow_vecs"] = flow_vecs;
		}
		if (!water_out.is_empty()) {
			out["water_bundle"] = water_out;
		}
	}

	return out;
}

Dictionary WorldgenNative::sample_column_info(
		int32_t x,
		int32_t z,
		int32_t min_y,
		int32_t max_y,
		int32_t water_level,
		int32_t default_stone_packed) const {
	Dictionary out;
	if (!compiled_) {
		return out;
	}

	const int32_t surf_y = graph_.sample_preliminary_surface(
			fn_surface_density_, static_cast<float>(x), static_cast<float>(z), min_y, max_y);
	const int32_t he = graph_.sample_preliminary_surface(
			fn_surface_density_, static_cast<float>(x + 1), static_cast<float>(z), min_y, max_y);
	const int32_t hw = graph_.sample_preliminary_surface(
			fn_surface_density_, static_cast<float>(x - 1), static_cast<float>(z), min_y, max_y);
	const int32_t hs = graph_.sample_preliminary_surface(
			fn_surface_density_, static_cast<float>(x), static_cast<float>(z + 1), min_y, max_y);
	const int32_t hn = graph_.sample_preliminary_surface(
			fn_surface_density_, static_cast<float>(x), static_cast<float>(z - 1), min_y, max_y);

	int32_t slope = 0;
	if (surf_y >= min_y) {
		if (he >= min_y) slope = std::max(slope, std::abs(he - surf_y));
		if (hw >= min_y) slope = std::max(slope, std::abs(hw - surf_y));
		if (hs >= min_y) slope = std::max(slope, std::abs(hs - surf_y));
		if (hn >= min_y) slope = std::max(slope, std::abs(hn - surf_y));
	}

	terrain_density::ColumnCache2D cache;
	cache.reset(graph_.cache_slot_count());
	const ClimateSample c = sample_climate(static_cast<float>(x), static_cast<float>(z), &cache);
	const int32_t b_idx = sample_biome_at(c, 0.0f);
	const terrain_surface::BiomeDef &bdef = biomes_.get(b_idx);

	int32_t surf_packed = default_stone_packed;
	int32_t sub_packed = default_stone_packed;

	if (surf_y >= min_y) {
		terrain_surface::SurfaceEvalContext ctx;
		ctx.x = x;
		ctx.y = surf_y;
		ctx.z = z;
		ctx.surface_y = surf_y;
		ctx.water_level = water_level;
		ctx.stone_depth_above = 1;
		ctx.stone_depth_below = 999;
		ctx.slope_delta = slope;
		ctx.biome_id = bdef.id;
		ctx.biome_tag_mask = bdef.tag_mask;
		ctx.cache = &cache;
		const int32_t r_surf = surface_rules_.evaluate(ctx, graph_);
		if (r_surf >= 0) surf_packed = r_surf;

		ctx.y = surf_y - 1;
		ctx.stone_depth_above = 2;
		const int32_t r_sub = surface_rules_.evaluate(ctx, graph_);
		if (r_sub >= 0) sub_packed = r_sub;
	}

	out["surface_y"] = surf_y;
	out["slope_delta"] = slope;
	out["biome_id"] = bdef.id;
	out["biome_name"] = bdef.name;
	out["surface_packed"] = surf_packed;
	out["subsurface_packed"] = sub_packed;
	out["temperature"] = c.temperature;
	out["humidity"] = c.humidity;
	out["continentalness"] = c.continentalness;
	out["erosion"] = c.erosion;
	out["ridges"] = c.ridges;
	return out;
}

Dictionary WorldgenNative::sample_lod_grid(
		int32_t origin_x,
		int32_t origin_z,
		int32_t grid_span,
		int32_t step,
		int32_t min_y,
		int32_t max_y,
		int32_t water_level,
		int32_t default_stone_packed) const {
	Dictionary out;
	if (!compiled_ || grid_span <= 0 || step <= 0) {
		return out;
	}

	const int32_t total = grid_span * grid_span;
	PackedInt32Array heights;
	PackedInt32Array water_heights;
	PackedInt32Array surface_items;
	PackedInt32Array sub_items;
	heights.resize(total);
	water_heights.resize(total);
	surface_items.resize(total);
	sub_items.resize(total);

	int32_t *h_ptr = heights.ptrw();
	int32_t *wh_ptr = water_heights.ptrw();
	int32_t *s_ptr = surface_items.ptrw();
	int32_t *sub_ptr = sub_items.ptrw();

	const int32_t half_step = step >> 1;
	const int32_t fallback_item = unpack_item_id(default_stone_packed, 0);
	std::vector<int32_t> biome_indices(static_cast<size_t>(total), 0);
	terrain_density::ColumnCache2D cache;

	for (int32_t gz = 0; gz < grid_span; ++gz) {
		const int32_t wz = origin_z + (gz - 1) * step + half_step;
		for (int32_t gx = 0; gx < grid_span; ++gx) {
			const int32_t wx = origin_x + (gx - 1) * step + half_step;
			const int32_t idx = gx + gz * grid_span;
			int32_t h = graph_.sample_preliminary_surface(
					fn_surface_density_, static_cast<float>(wx), static_cast<float>(wz), min_y, max_y, &cache);
			int32_t wh = min_y - 1;
			if (watershed_.is_planned()) {
				const terrain_river::RiverSample rs = watershed_.sample(static_cast<float>(wx), static_cast<float>(wz));
				if (rs.in_channel || rs.is_lake) {
					h = std::max(min_y, std::min(h, rs.bed_y));
					if (rs.is_lake && rs.water_y > h) {
						wh = std::clamp(std::max(rs.water_y, water_level), min_y, max_y);
					}
				}
			}
			if (h >= min_y && h < water_level) {
				wh = std::max(wh, std::clamp(water_level, min_y, max_y));
			}
			h_ptr[idx] = h;
			wh_ptr[idx] = wh;
			if (h >= min_y) {
				// Reuse the still-warm 2D column cache from sample_preliminary_surface().
				const ClimateSample c = sample_climate(static_cast<float>(wx), static_cast<float>(wz), &cache);
				biome_indices[idx] = sample_biome_at(c, 0.0f);
			}
		}
	}

	for (int32_t gz = 0; gz < grid_span; ++gz) {
		const int32_t wz = origin_z + (gz - 1) * step + half_step;
		for (int32_t gx = 0; gx < grid_span; ++gx) {
			const int32_t wx = origin_x + (gx - 1) * step + half_step;
			const int32_t idx = gx + gz * grid_span;
			const int32_t h = h_ptr[idx];
			if (h < min_y) {
				s_ptr[idx] = -1;
				sub_ptr[idx] = -1;
				continue;
			}

			int32_t slope = 0;
			if (gx + 1 < grid_span && h_ptr[idx + 1] >= min_y) {
				slope = std::max(slope, static_cast<int32_t>(std::ceil(std::abs(h_ptr[idx + 1] - h) / static_cast<float>(step))));
			}
			if (gx - 1 >= 0 && h_ptr[idx - 1] >= min_y) {
				slope = std::max(slope, static_cast<int32_t>(std::ceil(std::abs(h_ptr[idx - 1] - h) / static_cast<float>(step))));
			}
			if (gz + 1 < grid_span && h_ptr[idx + grid_span] >= min_y) {
				slope = std::max(slope, static_cast<int32_t>(std::ceil(std::abs(h_ptr[idx + grid_span] - h) / static_cast<float>(step))));
			}
			if (gz - 1 >= 0 && h_ptr[idx - grid_span] >= min_y) {
				slope = std::max(slope, static_cast<int32_t>(std::ceil(std::abs(h_ptr[idx - grid_span] - h) / static_cast<float>(step))));
			}

			cache.reset(graph_.cache_slot_count());
			const terrain_surface::BiomeDef &bdef = biomes_.get(biome_indices[idx]);

			terrain_surface::SurfaceEvalContext ctx;
			ctx.x = wx;
			ctx.y = h;
			ctx.z = wz;
			ctx.surface_y = h;
			ctx.water_level = water_level;
			ctx.stone_depth_above = 1;
			ctx.stone_depth_below = 999;
			ctx.slope_delta = slope;
			ctx.biome_id = bdef.id;
			ctx.biome_tag_mask = bdef.tag_mask;
			ctx.cache = &cache;

			const int32_t surf_packed = surface_rules_.evaluate(ctx, graph_);
			ctx.y = h - 1;
			ctx.stone_depth_above = 2;
			const int32_t sub_packed = surface_rules_.evaluate(ctx, graph_);

			s_ptr[idx] = unpack_item_id(surf_packed >= 0 ? surf_packed : default_stone_packed, fallback_item);
			sub_ptr[idx] = unpack_item_id(sub_packed >= 0 ? sub_packed : default_stone_packed, fallback_item);
		}
	}

	out["heights"] = heights;
	out["water_heights"] = water_heights;
	out["surface_items"] = surface_items;
	out["sub_items"] = sub_items;
	return out;
}

Dictionary WorldgenNative::plan_watershed(
		int32_t origin_x,
		int32_t origin_z,
		int32_t size_x,
		int32_t size_z,
		int32_t sea_level,
		int32_t min_y,
		int32_t max_y,
		int32_t cell_step,
		float min_accumulation) {
	Dictionary out;
	if (!compiled_) {
		return out;
	}
	const terrain_river::PlanStats st = watershed_.plan(
			graph_,
			fn_surface_density_,
			fn_humidity_,
			origin_x,
			origin_z,
			size_x,
			size_z,
			sea_level,
			min_y,
			max_y,
			cell_step,
			min_accumulation);
	out["planned"] = st.planned;
	out["grid_nx"] = st.grid_nx;
	out["grid_nz"] = st.grid_nz;
	out["cell_step"] = st.cell_step;
	out["river_cells"] = st.river_cells;
	out["lake_cells"] = st.lake_cells;
	out["ocean_outlets"] = st.ocean_outlets;
	out["lake_outlets"] = st.lake_outlets;
	out["elapsed_ms"] = st.elapsed_ms;
	return out;
}

Dictionary WorldgenNative::sample_river_at(int32_t x, int32_t z) const {
	Dictionary out;
	if (!watershed_.is_planned()) {
		out["active"] = false;
		return out;
	}
	const terrain_river::RiverSample rs = watershed_.sample(static_cast<float>(x), static_cast<float>(z));
	out["active"] = rs.active;
	out["in_channel"] = rs.in_channel;
	out["is_lake"] = rs.is_lake;
	out["water_y"] = rs.water_y;
	out["water_y_f"] = rs.water_y_f;
	out["bed_y"] = rs.bed_y;
	out["width"] = rs.width;
	out["flow"] = Vector2(rs.flow_x, rs.flow_z);
	out["bend"] = rs.bend;
	out["side"] = rs.side;
	out["bank_ring_ratio"] = rs.bank_ring_ratio;
	return out;
}

Dictionary WorldgenNative::generate_chunk_water(
		Vector2i chunk,
		int32_t min_y,
		int32_t max_y,
		int32_t sea_level) const {
	Dictionary out;
	if (!compiled_) {
		return out;
	}

	PackedInt32Array columns;
	PackedInt32Array surface_levels;
	PackedInt32Array falling_columns;
	PackedInt32Array flow_coords;
	PackedVector2Array flow_vecs;

	const int32_t origin_x = chunk.x * 16;
	const int32_t origin_z = chunk.y * 16;
	const bool has_ws = watershed_.is_planned() && watershed_.chunk_may_have_river(chunk.x, chunk.y);
	terrain_density::ColumnCache2D col_cache;

	// 18x18 padded river grid to detect sub-block slopes and >=2-block waterfall drops.
	std::array<terrain_river::RiverSample, 18 * 18> grid;
	if (has_ws) {
		for (int32_t gz = 0; gz < 18; ++gz) {
			const float wz = static_cast<float>(origin_z + gz - 1);
			for (int32_t gx = 0; gx < 18; ++gx) {
				const float wx = static_cast<float>(origin_x + gx - 1);
				grid[gx + gz * 18] = watershed_.sample(wx, wz);
			}
		}
	}

	const float min_yf = static_cast<float>(min_y);
	const float max_yf = static_cast<float>(max_y) + 0.875f;
	const float sea_yf = static_cast<float>(sea_level) + 0.875f;

	for (int32_t lz = 0; lz < 16; ++lz) {
		const int32_t wz = origin_z + lz;
		const int32_t gz = lz + 1;
		for (int32_t lx = 0; lx < 16; ++lx) {
			const int32_t wx = origin_x + lx;
			const int32_t gx = lx + 1;
			const int32_t top_y = graph_.sample_preliminary_surface(
					fn_surface_density_, static_cast<float>(wx), static_cast<float>(wz), min_y, max_y, &col_cache);

			const terrain_river::RiverSample &rs = grid[gx + gz * 18];
			if (has_ws && rs.in_channel && top_y >= min_y) {
				const float wy_f = std::clamp(std::max(rs.water_y_f, sea_yf), min_yf, max_yf);
				const int32_t wy_top = std::clamp(static_cast<int32_t>(std::floor(wy_f)), min_y, max_y);
				const int32_t bed_y = std::min(top_y, rs.bed_y);
				const int32_t wy_bot = std::clamp(bed_y + 1, min_y + 1, wy_top);
				if (wy_top < wy_bot) {
					continue;
				}

				const float frac = wy_f - static_cast<float>(wy_top);
				const int32_t sub_lvl = std::clamp(static_cast<int32_t>(std::lround((frac / 0.875f) * 8.0f)), 1, 8);

				if (wy_top > wy_bot) {
					columns.append(wx);
					columns.append(wy_bot);
					columns.append(wy_top - 1);
					columns.append(wz);
				}
				surface_levels.append(wx);
				surface_levels.append(wy_top);
				surface_levels.append(wz);
				surface_levels.append(sub_lvl);

				flow_coords.append(wx);
				flow_coords.append(wz);
				flow_vecs.append(Vector2(rs.flow_x, rs.flow_z));

				float max_nb_yf = wy_f;
				int32_t max_nb_top = wy_top;
				const int32_t nb_idx[4] = {
					(gx + 1) + gz * 18,
					(gx - 1) + gz * 18,
					gx + (gz + 1) * 18,
					gx + (gz - 1) * 18,
				};
				for (int32_t k = 0; k < 4; ++k) {
					const terrain_river::RiverSample &nb = grid[nb_idx[k]];
					if (nb.in_channel || nb.is_lake) {
						const float nb_yf = std::clamp(std::max(nb.water_y_f, sea_yf), min_yf, max_yf);
						const int32_t nb_top = std::clamp(static_cast<int32_t>(std::floor(nb_yf)), min_y, max_y);
						max_nb_yf = std::max(max_nb_yf, nb_yf);
						max_nb_top = std::max(max_nb_top, nb_top);
					}
				}

				if (max_nb_yf - wy_f >= 1.75f && max_nb_top > wy_top) {
					falling_columns.append(wx);
					falling_columns.append(wy_top + 1);
					falling_columns.append(std::min(max_y, max_nb_top));
					falling_columns.append(wz);
				}
			} else if (has_ws && rs.is_lake) {
				// Hole-free lake fill directly above the exact 1x1 solid bed up to water_y.
				const int32_t wy_top = std::clamp(std::max(rs.water_y, sea_level), min_y, max_y);
				const int32_t bed_y = std::min(top_y, rs.bed_y);
				const int32_t wy_bot = std::clamp(bed_y + 1, min_y + 1, wy_top);
				if (wy_bot <= wy_top) {
					columns.append(wx);
					columns.append(wy_bot);
					columns.append(wy_top);
					columns.append(wz);
				}
			} else if (top_y >= min_y && top_y < sea_level) {
				// Open-sky Minecraft-style voxel ocean column (below-sea-level caves under land have top_y >= sea_level and stay dry).
				const int32_t wy_top = std::clamp(sea_level, min_y, max_y);
				const int32_t wy_bot = std::clamp(top_y + 1, min_y + 1, wy_top);
				if (wy_bot <= wy_top) {
					columns.append(wx);
					columns.append(wy_bot);
					columns.append(wy_top);
					columns.append(wz);
				}
			}
		}
	}

	if (columns.is_empty() && surface_levels.is_empty()) {
		return out;
	}
	if (!columns.is_empty()) {
		out["columns"] = columns;
	}
	if (!surface_levels.is_empty()) {
		out["surface_levels"] = surface_levels;
	}
	if (!falling_columns.is_empty()) {
		out["falling_columns"] = falling_columns;
	}
	if (!flow_coords.is_empty()) {
		out["flow_coords"] = flow_coords;
		out["flow_vecs"] = flow_vecs;
	}
	return out;
}
