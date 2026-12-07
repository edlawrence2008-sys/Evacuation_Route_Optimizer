#pragma once

#include "density_graph.h"
#include "surface_rules.h"
#include "watershed_planner.h"

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/packed_vector2_array.hpp>
#include <godot_cpp/variant/string.hpp>
#include <godot_cpp/variant/vector2.hpp>
#include <godot_cpp/variant/vector2i.hpp>

#include <cstdint>
#include <vector>

namespace godot {

class WorldgenNative : public RefCounted {
	GDCLASS(WorldgenNative, RefCounted)

protected:
	static void _bind_methods();

public:
	WorldgenNative() = default;
	~WorldgenNative() = default;

	bool compile_pack(const Dictionary &pack_dict, int32_t seed);
	bool is_compiled() const { return compiled_; }
	String get_last_error() const { return last_error_; }

	/// Generates packed MODE_DENSE 16x16x16 section payloads matching VoxelSectionStore.set_dense_section_raw().
	Array generate_chunk_sections(
			Vector2i chunk,
			int32_t min_y,
			int32_t max_y,
			int32_t water_level,
			int32_t bedrock_packed,
			int32_t default_stone_packed) const;

	/// Single-pass chunk generation returning sections, optional water_bundle,
	/// and precomputed surface/slope/biome arrays for FeatureScatterer.
	Dictionary generate_chunk_bundle(
			Vector2i chunk,
			int32_t min_y,
			int32_t max_y,
			int32_t water_level,
			int32_t bedrock_packed,
			int32_t default_stone_packed,
			bool emit_water = true) const;

	/// Samples a single world column for debugging, spawn lookup, and tests.
	Dictionary sample_column_info(
			int32_t x,
			int32_t z,
			int32_t min_y,
			int32_t max_y,
			int32_t water_level,
			int32_t default_stone_packed) const;

	/// Evaluates a coarse grid for LOD1-LOD4 meshing.
	/// Returns {heights: PackedInt32Array, surface_items: PackedInt32Array, sub_items: PackedInt32Array}.
	Dictionary sample_lod_grid(
			int32_t origin_x,
			int32_t origin_z,
			int32_t grid_span,
			int32_t step,
			int32_t min_y,
			int32_t max_y,
			int32_t water_level,
			int32_t default_stone_packed) const;

	/// Plans regional watershed rivers and lakes across a bounded world footprint.
	Dictionary plan_watershed(
			int32_t origin_x,
			int32_t origin_z,
			int32_t size_x,
			int32_t size_z,
			int32_t sea_level,
			int32_t min_y,
			int32_t max_y,
			int32_t cell_step = 8,
			float min_accumulation = 16.0f);

	/// Queries river/bank data at world coordinate (x, z).
	Dictionary sample_river_at(int32_t x, int32_t z) const;

	/// Emits packed water column ranges and downstream flow vectors for a chunk.
	Dictionary generate_chunk_water(
			Vector2i chunk,
			int32_t min_y,
			int32_t max_y,
			int32_t sea_level) const;

private:
	struct BankStyleDef {
		int32_t priority = 0;
		uint64_t tag_mask = 0;
		std::vector<int32_t> biome_ids;
		int32_t bed_packed = -1;
		int32_t waterline_packed = -1;
		int32_t bank_packed = -1;
		int32_t top_bank_packed = -1;
		int32_t cliff_packed = -1;
		float waterline_reach = 0.35f;
		float bank_reach = 0.9f;
		float top_bank_reach = 1.7f;
	};

	struct ClimateSample {
		float temperature = 0.0f;
		float humidity = 0.0f;
		float continentalness = 0.0f;
		float erosion = 0.0f;
		float ridges = 0.0f;
	};

	ClimateSample sample_climate(float x, float z, terrain_density::ColumnCache2D *cache = nullptr) const;
	int32_t sample_biome_at(const ClimateSample &c, float depth) const;
	const BankStyleDef *match_bank_style(int32_t biome_id, uint64_t tag_mask) const;
	Dictionary build_chunk_internal(
			Vector2i chunk,
			int32_t min_y,
			int32_t max_y,
			int32_t water_level,
			int32_t bedrock_packed,
			int32_t default_stone_packed,
			bool emit_water,
			bool emit_meta) const;

	bool compiled_ = false;
	String last_error_;

	terrain_density::DensityGraph graph_;
	terrain_surface::BiomeTable biomes_;
	terrain_surface::SurfaceRuleEngine surface_rules_;
	terrain_river::WatershedPlanner watershed_;
	std::vector<BankStyleDef> bank_styles_;

	int32_t fn_final_density_ = -1;
	int32_t fn_surface_density_ = -1;
	int32_t fn_temperature_ = -1;
	int32_t fn_humidity_ = -1;
	int32_t fn_continentalness_ = -1;
	int32_t fn_erosion_ = -1;
	int32_t fn_ridges_ = -1;
	int32_t fn_erosion_ridge_ = -1;
	int32_t erosion_ridge_slot_ = -1;
};

} // namespace godot
