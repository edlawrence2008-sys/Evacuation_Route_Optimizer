#pragma once

#include "erosion_filter.h"
#include "noise_lib.h"

#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/string.hpp>
#include <godot_cpp/variant/variant.hpp>

#include <cstdint>
#include <string>
#include <unordered_map>
#include <vector>

namespace terrain_density {

enum class OpType : int32_t {
	CONSTANT = 0,
	Y_CLAMPED_GRADIENT,
	NOISE_2D,
	NOISE_3D,
	CELLULAR_2D,
	ABS,
	NEGATE,
	SQUARE,
	CUBE,
	QUARTER_NEGATIVE,
	SQUEEZE,
	CLAMP,
	ADD,
	MUL,
	MIN,
	MAX,
	LERP,
	SPLINE,
	FINITE_DIFF_X,
	FINITE_DIFF_Z,
	DOMAIN_WARP,
	RANGE_CHOICE,
	CACHE_2D,
	RADIAL_FALLOFF,
	EROSION_FILTER,
};

struct ErosionNodeData {
	terrain_erosion::ErosionParams params;
	int32_t input_node = -1;
	int32_t height_cache_slot = -1;
	int32_t ridge_cache_slot = -1;
	bool output_ridge = false;
};

struct SplinePoint {
	float location = 0.0f;
	float value = 0.0f;
	float derivative = 0.0f;
};

struct DensityNode {
	OpType op = OpType::CONSTANT;
	int32_t child[4] = {-1, -1, -1, -1};
	float param[4] = {0.0f, 0.0f, 0.0f, 0.0f};
	float extra_param[2] = {0.0f, 0.0f};
	int32_t aux_index = -1; // noise index, spline index, or cache_2d slot
	int32_t auto_cache_slot = -1; // compiler-assigned 2D cache slot for shared 2D subtrees
	bool is_2d = false;
};

struct ColumnCache2D {
	static constexpr int32_t INLINE_SLOTS = 64;
	float inline_values[INLINE_SLOTS] = {};
	uint64_t inline_valid = 0ULL;
	int32_t slot_count = 0;
	std::vector<float> overflow_values;
	std::vector<uint8_t> overflow_valid;

	void reset(int32_t count) {
		slot_count = count;
		inline_valid = 0ULL;
		if (count > INLINE_SLOTS) {
			const int32_t extra = count - INLINE_SLOTS;
			if (static_cast<int32_t>(overflow_values.size()) != extra) {
				overflow_values.assign(extra, 0.0f);
				overflow_valid.assign(extra, 0u);
			} else {
				std::fill(overflow_valid.begin(), overflow_valid.end(), 0u);
			}
		}
	}

	inline bool get(int32_t slot, float &out_val) const {
		if (slot < 0 || slot >= slot_count) return false;
		if (slot < INLINE_SLOTS) {
			if ((inline_valid & (1ULL << slot)) == 0ULL) return false;
			out_val = inline_values[slot];
			return true;
		}
		const int32_t idx = slot - INLINE_SLOTS;
		if (overflow_valid[idx] == 0u) return false;
		out_val = overflow_values[idx];
		return true;
	}

	inline void set(int32_t slot, float v) {
		if (slot < 0 || slot >= slot_count) return;
		if (slot < INLINE_SLOTS) {
			inline_values[slot] = v;
			inline_valid |= (1ULL << slot);
			return;
		}
		const int32_t idx = slot - INLINE_SLOTS;
		overflow_values[idx] = v;
		overflow_valid[idx] = 1u;
	}
};

class DensityGraph {
public:
	bool compile(const godot::Dictionary &pack_dict, int32_t seed, godot::String &out_error);
	void clear();
	bool is_compiled() const { return compiled_; }

	int32_t seed() const { return seed_; }
	int32_t find_noise(const godot::String &name) const;
	int32_t find_function(const godot::String &name) const;
	int32_t cache_slot_count() const { return cache_slot_count_; }
	int32_t find_erosion_ridge_slot(int32_t node_idx) const;

	float eval_noise_2d(int32_t noise_idx, float x, float z) const;
	float eval_at(int32_t node_idx, float x, float y, float z, ColumnCache2D *cache = nullptr) const;

	/// Evaluates a 16 x height x 16 chunk solid mask (1 = solid, 0 = air) using 4x8x4 trilinear interpolation.
	/// out_solid must be resized to 16 * height * 16; layout: x + z * 16 + (y - min_y) * 256.
	void evaluate_chunk_solid_3d(
			int32_t node_idx,
			int32_t chunk_x,
			int32_t chunk_z,
			int32_t min_y,
			int32_t max_y,
			std::vector<uint8_t> &out_solid,
			float *out_coarse_ridge_5x5 = nullptr,
			int32_t ridge_cache_slot = -1) const;

	/// Finds the highest solid Y in [min_y, max_y] for a column using analytical zero-crossing or coarse + binary search.
	/// Returns min_y - 1 if the column is entirely air.
	int32_t sample_preliminary_surface(
			int32_t node_idx,
			float x,
			float z,
			int32_t min_y,
			int32_t max_y,
			ColumnCache2D *cache = nullptr) const;

private:
	int32_t compile_node_variant(
			const godot::Variant &v,
			const godot::Dictionary &functions_dict,
			std::vector<godot::String> &call_stack,
			godot::String &out_error);

	float eval_spline(int32_t spline_idx, float x) const;
	float eval_at_uncached(int32_t node_idx, float x, float y, float z, ColumnCache2D *cache) const;
	void assign_auto_2d_caches();

	bool compiled_ = false;
	int32_t seed_ = 0;
	int32_t cache_slot_count_ = 0;
	std::vector<terrain_noise::NoiseConfig> noises_;
	std::unordered_map<std::string, int32_t> noise_lookup_;
	std::unordered_map<std::string, int32_t> function_lookup_;
	std::vector<DensityNode> nodes_;
	std::vector<std::vector<SplinePoint>> splines_;
	std::vector<ErosionNodeData> erosions_;
};

} // namespace terrain_density
