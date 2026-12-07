#pragma once

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/vector2i.hpp>

namespace godot {

class TerrainNative : public RefCounted {
	GDCLASS(TerrainNative, RefCounted)

protected:
	static void _bind_methods();

public:
	TerrainNative() = default;
	~TerrainNative() = default;

	/// Exact C++ port of HeightmapTerrainGenerator::_continuous_height_float for a 16x16 chunk.
	/// Returns a 256-element PackedInt32Array indexed by (x + z * 16).
	PackedInt32Array generate_chunk_heights(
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
			bool enforce_walkable_slope) const;

	/// Exact C++ port for an arbitrary (span x span) grid starting at (origin_x, origin_z).
	/// Used by HeightmapTerrainGenerator::generate_into_store (18x18 with 1-block border).
	PackedInt32Array generate_span_heights(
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
			bool enforce_walkable_slope) const;

	/// Stepped coarse grid sampling for LOD1-LOD4 mip generation.
	PackedInt32Array generate_stepped_heights(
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
			bool enforce_walkable_slope) const;

	/// Builds packed MODE_DENSE 16x16x16 section payloads from an 18x18 heights array.
	/// Returns Array of [sy, bits, count, PackedInt32Array palette, PackedByteArray indices].
	Array build_chunk_sections(
			const PackedInt32Array &heights,
			int32_t min_y,
			int32_t max_y,
			int32_t column_depth,
			bool world_depth_enabled,
			int32_t world_depth_y,
			int32_t surface_packed,
			int32_t subsurface_packed,
			int32_t bedrock_packed,
			int32_t step_slab_packed) const;
};

} // namespace godot
