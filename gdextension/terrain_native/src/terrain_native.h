#pragma once

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/packed_color_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/vector2i.hpp>
#include <godot_cpp/variant/vector3.hpp>
#include <godot_cpp/variant/vector3i.hpp>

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

	/// 6-axis 3D greedy mesher over a 1-cell-padded coarse voxel snapshot.
	/// Returns {vertices, normals, colors, indices}.
	Dictionary mesh_lod_snapshot(
			const PackedInt32Array &snap_items,
			Vector3i origin,
			Vector3i dims,
			Vector3i snap_dims,
			Vector3 cell_size,
			int32_t step,
			const PackedColorArray &item_colors,
			const PackedByteArray &item_opaque,
			const PackedColorArray &palette_colors) const;

	/// Column-span LOD mesher over a 1-cell-padded 2D grid (col_top, col_bot, surf_items, sub_items).
	/// Avoids allocating or iterating a 3D volume for heightfield-based far LOD regions.
	Dictionary mesh_lod_columns(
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
			const PackedColorArray &palette_colors) const;

	/// LOD0 opaque-cube face culling, AO-aware 2D greedy meshing, Texture2DArray
	/// batching, opaque occluder generation, and optional greedy collision shell.
	Dictionary mesh_lod0_cubes(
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
			const PackedByteArray &snap_light = PackedByteArray(),
			bool smooth_lighting = true,
			bool emit_uniform_sky = false) const;
};

} // namespace godot
