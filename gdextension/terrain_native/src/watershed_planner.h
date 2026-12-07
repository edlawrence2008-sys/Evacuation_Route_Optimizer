#pragma once

#include "density_graph.h"

#include <cstdint>
#include <vector>

namespace terrain_river {

struct PlanStats {
	bool planned = false;
	int32_t grid_nx = 0;
	int32_t grid_nz = 0;
	int32_t cell_step = 4;
	int32_t river_cells = 0;
	int32_t lake_cells = 0;
	int32_t ocean_outlets = 0;
	int32_t lake_outlets = 0;
	double elapsed_ms = 0.0;
};

struct RiverSample {
	bool active = false;       // true if near enough for bed or bank styling
	bool in_channel = false;   // true inside flowing river channel
	bool is_lake = false;      // true inside endorheic lake basin
	int32_t water_y = 0;
	float water_y_f = 0.0f;    // continuous sub-block water elevation
	int32_t bed_y = 0;
	float width = 0.0f;
	float flow_x = 0.0f;
	float flow_z = 0.0f;
	float bend = 0.0f;
	float side = 0.0f;         // -1 inner pointbar, +1 outer cutbank
	float bank_ring_ratio = 999.0f; // <= 0 in channel, > 0 outward in multiples of half-width
};

class WatershedPlanner {
public:
	void clear();
	bool is_planned() const { return planned_; }
	const PlanStats &stats() const { return stats_; }

	PlanStats plan(
			const terrain_density::DensityGraph &graph,
			int32_t fn_surface,
			int32_t fn_humidity,
			int32_t origin_x,
			int32_t origin_z,
			int32_t size_x,
			int32_t size_z,
			int32_t sea_level,
			int32_t min_y,
			int32_t max_y,
			int32_t cell_step = 4,
			float min_accumulation = 24.0f);

	RiverSample sample(float wx, float wz) const;
	bool chunk_may_have_river(int32_t cx, int32_t cz) const;

private:
	inline float cell_center_x(int32_t gx) const {
		return static_cast<float>(origin_x_) + (static_cast<float>(gx) + 0.5f) * static_cast<float>(cell_step_);
	}
	inline float cell_center_z(int32_t gz) const {
		return static_cast<float>(origin_z_) + (static_cast<float>(gz) + 0.5f) * static_cast<float>(cell_step_);
	}

	bool planned_ = false;
	PlanStats stats_;

	int32_t origin_x_ = 0;
	int32_t origin_z_ = 0;
	int32_t size_x_ = 0;
	int32_t size_z_ = 0;
	int32_t cell_step_ = 4;
	int32_t nx_ = 0;
	int32_t nz_ = 0;
	int32_t sea_level_ = 0;

	std::vector<float> raw_elev_;
	std::vector<int32_t> downstream_;
	std::vector<uint8_t> is_river_;
	std::vector<uint8_t> is_lake_;
	std::vector<uint8_t> is_ocean_;
	std::vector<float> node_x_;
	std::vector<float> node_z_;
	std::vector<float> half_width_;
	std::vector<int32_t> depth_;
	std::vector<int32_t> water_y_;
	std::vector<float> water_y_f_;
	std::vector<float> flow_x_;
	std::vector<float> flow_z_;
	std::vector<float> bend_;

	int32_t chunk_min_x_ = 0;
	int32_t chunk_min_z_ = 0;
	int32_t chunk_nx_ = 0;
	int32_t chunk_nz_ = 0;
	std::vector<uint8_t> chunk_has_water_;
};

} // namespace terrain_river
