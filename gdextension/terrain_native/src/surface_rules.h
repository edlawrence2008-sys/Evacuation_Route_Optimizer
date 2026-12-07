#pragma once

#include "density_graph.h"

#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/string.hpp>
#include <godot_cpp/variant/variant.hpp>

#include <cstdint>
#include <string>
#include <unordered_map>
#include <vector>

namespace terrain_surface {

struct ParamRange {
	float min = -1.0f;
	float max = 1.0f;

	inline float dist_sq(float v) const {
		if (v < min) {
			const float d = min - v;
			return d * d;
		}
		if (v > max) {
			const float d = v - max;
			return d * d;
		}
		return 0.0f;
	}
};

struct BiomeDef {
	int32_t id = 0;
	godot::String name;
	uint64_t tag_mask = 0;
	ParamRange temperature;
	ParamRange humidity;
	ParamRange continentalness;
	ParamRange erosion;
	ParamRange ridges;
	ParamRange depth;
	float offset = 0.0f;
	int32_t default_surface_packed = -1;
	int32_t default_subsurface_packed = -1;
};

class BiomeTable {
public:
	bool compile(const godot::Array &biomes_arr, const godot::Dictionary &tag_bits, godot::String &out_error);
	void clear();

	int32_t count() const { return static_cast<int32_t>(biomes_.size()); }
	const BiomeDef &get(int32_t idx) const { return biomes_[idx]; }
	int32_t find_biome(const godot::String &name) const;
	uint64_t find_tag_bit(const godot::String &tag) const;

	int32_t sample(float temp, float hum, float cont, float ero, float ridge, float depth) const;

private:
	std::vector<BiomeDef> biomes_;
	std::unordered_map<std::string, int32_t> name_lookup_;
	std::unordered_map<std::string, uint64_t> tag_bit_lookup_;
};

enum class CondOp : int32_t {
	TRUE_COND = 0,
	ALL_OF,
	ANY_OF,
	NOT,
	IS_BIOME,
	HAS_BIOME_TAG,
	Y_ABOVE,
	Y_BELOW,
	STONE_DEPTH_ABOVE,
	STONE_DEPTH_BELOW,
	SLOPE_AT_LEAST,
	NOISE_THRESHOLD,
	DENSITY_THRESHOLD,
	ABOVE_WATER_LEVEL,
};

struct CondNode {
	CondOp op = CondOp::TRUE_COND;
	std::vector<int32_t> children;
	std::vector<int32_t> biome_ids;
	uint64_t tag_mask = 0;
	int32_t ref_idx = -1; // noise or density index
	int32_t int_param[2] = {0, 0};
	float float_param[2] = {0.0f, 0.0f};
};

enum class RuleOp : int32_t {
	BLOCK = 0,
	SEQUENCE,
	TEST,
	BANDLANDS,
};

struct RuleNode {
	RuleOp op = RuleOp::BLOCK;
	int32_t cond_idx = -1;
	int32_t then_rule = -1;
	std::vector<int32_t> sequence;
	int32_t packed_cell = -1;
	std::vector<int32_t> bands;
	int32_t noise_idx = -1;
	float noise_scale = 0.05f;
};

struct SurfaceEvalContext {
	int32_t x = 0;
	int32_t y = 0;
	int32_t z = 0;
	int32_t surface_y = 0;
	int32_t water_level = 0;
	int32_t stone_depth_above = 1;
	int32_t stone_depth_below = 999;
	int32_t slope_delta = 0;
	int32_t biome_id = 0;
	uint64_t biome_tag_mask = 0;
	terrain_density::ColumnCache2D *cache = nullptr;
};

class SurfaceRuleEngine {
public:
	bool compile(
			const godot::Variant &root_rule,
			const terrain_density::DensityGraph &graph,
			const BiomeTable &biomes,
			godot::String &out_error);
	void clear();
	bool is_compiled() const { return root_idx_ >= 0; }
	int32_t deep_fast_depth() const { return deep_fast_depth_; }
	int32_t deep_fast_packed() const { return deep_fast_packed_; }

	int32_t evaluate(const SurfaceEvalContext &ctx, const terrain_density::DensityGraph &graph) const;

private:
	int32_t compile_rule(
			const godot::Variant &v,
			const terrain_density::DensityGraph &graph,
			const BiomeTable &biomes,
			godot::String &out_error);

	int32_t compile_cond(
			const godot::Variant &v,
			const terrain_density::DensityGraph &graph,
			const BiomeTable &biomes,
			godot::String &out_error);

	int32_t cond_max_stone_depth_above(int32_t cond_idx) const;
	bool eval_cond(int32_t cond_idx, const SurfaceEvalContext &ctx, const terrain_density::DensityGraph &graph) const;
	int32_t eval_rule(int32_t rule_idx, const SurfaceEvalContext &ctx, const terrain_density::DensityGraph &graph) const;

	int32_t root_idx_ = -1;
	int32_t deep_fast_depth_ = -1;
	int32_t deep_fast_packed_ = -1;
	std::vector<CondNode> conds_;
	std::vector<RuleNode> rules_;
};

} // namespace terrain_surface
