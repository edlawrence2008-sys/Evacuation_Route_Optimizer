#include "watershed_planner.h"

#include <algorithm>
#include <chrono>
#include <cmath>
#include <queue>
#include <utility>

namespace terrain_river {

void WatershedPlanner::clear() {
	planned_ = false;
	stats_ = PlanStats();
	raw_elev_.clear();
	downstream_.clear();
	is_river_.clear();
	is_lake_.clear();
	is_ocean_.clear();
	node_x_.clear();
	node_z_.clear();
	half_width_.clear();
	depth_.clear();
	water_y_.clear();
	water_y_f_.clear();
	flow_x_.clear();
	flow_z_.clear();
	bend_.clear();
	chunk_min_x_ = 0;
	chunk_min_z_ = 0;
	chunk_nx_ = 0;
	chunk_nz_ = 0;
	chunk_has_water_.clear();
}

namespace {
inline int32_t ws_floor_div16(int32_t v) {
	return (v >= 0) ? (v / 16) : -(((-v) + 15) / 16);
}
} // namespace

bool WatershedPlanner::chunk_may_have_river(int32_t cx, int32_t cz) const {
	if (!planned_ || chunk_nx_ <= 0 || chunk_nz_ <= 0) {
		return false;
	}
	const int32_t lx = cx - chunk_min_x_;
	const int32_t lz = cz - chunk_min_z_;
	if (lx < 0 || lx >= chunk_nx_ || lz < 0 || lz >= chunk_nz_) {
		return false;
	}
	return chunk_has_water_[lx + lz * chunk_nx_] != 0u;
}

PlanStats WatershedPlanner::plan(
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
		int32_t cell_step,
		float min_accumulation) {
	const auto t_start = std::chrono::steady_clock::now();
	clear();

	if (!graph.is_compiled() || fn_surface < 0 || size_x <= 0 || size_z <= 0) {
		return stats_;
	}

	origin_x_ = origin_x;
	origin_z_ = origin_z;
	size_x_ = size_x;
	size_z_ = size_z;
	cell_step_ = std::max<int32_t>(4, cell_step);
	nx_ = std::max<int32_t>(4, size_x_ / cell_step_);
	nz_ = std::max<int32_t>(4, size_z_ / cell_step_);
	sea_level_ = sea_level;

	const int32_t total = nx_ * nz_;
	raw_elev_.assign(total, 0.0f);
	std::vector<float> wetness(total, 1.0f);
	std::vector<float> filled(total, 0.0f);
	std::vector<uint8_t> visited(total, 0u);

	downstream_.assign(total, -1);
	is_river_.assign(total, 0u);
	is_lake_.assign(total, 0u);
	is_ocean_.assign(total, 0u);
	node_x_.assign(total, 0.0f);
	node_z_.assign(total, 0.0f);
	half_width_.assign(total, 0.0f);
	depth_.assign(total, 0);
	water_y_.assign(total, sea_level);
	water_y_f_.assign(total, static_cast<float>(sea_level));
	flow_x_.assign(total, 0.0f);
	flow_z_.assign(total, 0.0f);
	bend_.assign(total, 0.0f);

	using PQNode = std::pair<float, int32_t>;
	std::priority_queue<PQNode, std::vector<PQNode>, std::greater<PQNode>> pq;
	terrain_density::ColumnCache2D col_cache;

	for (int32_t gz = 0; gz < nz_; ++gz) {
		const float wz = cell_center_z(gz);
		for (int32_t gx = 0; gx < nx_; ++gx) {
			const float wx = cell_center_x(gx);
			const int32_t idx = gx + gz * nx_;
			node_x_[idx] = wx;
			node_z_[idx] = wz;

			const int32_t sy = graph.sample_preliminary_surface(fn_surface, wx, wz, min_y, max_y, &col_cache);
			const float elev = static_cast<float>(sy);
			raw_elev_[idx] = elev;

			if (fn_humidity >= 0) {
				const float h = graph.eval_at(fn_humidity, wx, 0.0f, wz, &col_cache);
				wetness[idx] = std::clamp(0.75f + 0.45f * h, 0.25f, 1.5f);
			}

			const bool on_edge = (gx == 0 || gx == nx_ - 1 || gz == 0 || gz == nz_ - 1);
			if (sy <= sea_level) {
				is_ocean_[idx] = 1u;
				filled[idx] = elev;
				visited[idx] = 1u;
				pq.emplace(elev, idx);
			} else if (on_edge) {
				// Bias non-ocean map boundaries upward so rivers route to actual ocean/lake outlets.
				const float edge_elev = elev + 12.0f;
				filled[idx] = edge_elev;
				visited[idx] = 1u;
				pq.emplace(edge_elev, idx);
			}
		}
	}

	static constexpr int32_t DX8[8] = {1, 1, 0, -1, -1, -1, 0, 1};
	static constexpr int32_t DZ8[8] = {0, 1, 1, 1, 0, -1, -1, -1};

	// Step 1: Ocean-first Priority-Flood depression filling (strictly monotonic spill paths).
	while (!pq.empty()) {
		const auto [e, idx] = pq.top();
		pq.pop();
		const int32_t gx = idx % nx_;
		const int32_t gz = idx / nx_;

		for (int32_t k = 0; k < 8; ++k) {
			const int32_t nx = gx + DX8[k];
			const int32_t nz = gz + DZ8[k];
			if (nx < 0 || nx >= nx_ || nz < 0 || nz >= nz_) continue;
			const int32_t nidx = nx + nz * nx_;
			if (visited[nidx]) continue;
			visited[nidx] = 1u;
			filled[nidx] = std::max(raw_elev_[nidx], e + 0.01f);
			pq.emplace(filled[nidx], nidx);
		}
	}

	// Step 2: Identify connected inland lake basins (>= 6 cells with >= 1.5m fill depth).
	std::vector<uint8_t> lake_seen(total, 0u);
	std::vector<int32_t> comp;
	std::vector<int32_t> bfs_q;
	int32_t lake_count = 0;
	for (int32_t i = 0; i < total; ++i) {
		if (is_ocean_[i] || lake_seen[i]) continue;
		if (filled[i] - raw_elev_[i] < 1.5f) continue;

		comp.clear();
		bfs_q.clear();
		bfs_q.push_back(i);
		lake_seen[i] = 1u;
		float spill_elev = filled[i];
		size_t qhead = 0;
		while (qhead < bfs_q.size()) {
			const int32_t u = bfs_q[qhead++];
			comp.push_back(u);
			spill_elev = std::min(spill_elev, filled[u]);
			const int32_t gx = u % nx_;
			const int32_t gz = u / nx_;
			for (int32_t k = 0; k < 8; ++k) {
				const int32_t nx = gx + DX8[k];
				const int32_t nz = gz + DZ8[k];
				if (nx < 0 || nx >= nx_ || nz < 0 || nz >= nz_) continue;
				const int32_t v = nx + nz * nx_;
				if (is_ocean_[v] || lake_seen[v]) continue;
				if (filled[v] - raw_elev_[v] < 0.35f) continue;
				if (std::abs(filled[v] - filled[u]) > 1.25f) continue;
				lake_seen[v] = 1u;
				bfs_q.push_back(v);
			}
		}

		if (comp.size() >= 6) {
			const int32_t wy_lake = std::max(sea_level, static_cast<int32_t>(std::floor(spill_elev)));
			for (int32_t u : comp) {
				is_lake_[u] = 1u;
				water_y_[u] = wy_lake;
				water_y_f_[u] = static_cast<float>(wy_lake) + 0.875f;
				++lake_count;
			}
		}
	}

	// Step 3: D8 steepest-descent flow direction + topological accumulation.
	std::vector<int32_t> order(total);
	for (int32_t i = 0; i < total; ++i) {
		order[i] = i;
		if (is_ocean_[i]) continue;
		const int32_t gx = i % nx_;
		const int32_t gz = i / nx_;
		int32_t best_v = -1;
		float best_score = 0.0f;
		for (int32_t k = 0; k < 8; ++k) {
			const int32_t nx = gx + DX8[k];
			const int32_t nz = gz + DZ8[k];
			if (nx < 0 || nx >= nx_ || nz < 0 || nz >= nz_) continue;
			const int32_t v = nx + nz * nx_;
			const float drop = filled[i] - filled[v];
			if (drop <= 0.0f) continue;
			const float dist = (DX8[k] != 0 && DZ8[k] != 0) ? 1.41421356f : 1.0f;
			const float slope = drop / dist;
			if (slope > best_score) {
				best_score = slope;
				best_v = v;
			}
		}
		downstream_[i] = best_v;
	}

	std::sort(order.begin(), order.end(), [&](int32_t a, int32_t b) {
		return filled[a] > filled[b];
	});

	std::vector<float> acc = wetness;
	std::vector<int32_t> main_upstream(total, -1);
	std::vector<float> max_up_acc(total, 0.0f);

	for (int32_t u : order) {
		const int32_t v = downstream_[u];
		if (v >= 0) {
			acc[v] += acc[u];
			if (acc[u] > max_up_acc[v]) {
				max_up_acc[v] = acc[u];
				main_upstream[v] = u;
			}
		}
	}

	// Step 4: Hydraulic geometry & initial continuous water elevations.
	int32_t river_count = 0;
	int32_t ocean_outlets = 0;
	int32_t lake_outlets = 0;

	for (int32_t i = 0; i < total; ++i) {
		if (is_ocean_[i] || downstream_[i] < 0) continue;
		if (acc[i] < min_accumulation) continue;

		is_river_[i] = 1u;
		++river_count;

		const int32_t d = downstream_[i];
		if (is_ocean_[d]) ++ocean_outlets;
		else if (is_lake_[d]) ++lake_outlets;

		const float excess = std::max(0.0f, acc[i] - min_accumulation);
		const float hw = std::clamp(1.3f + 0.34f * std::sqrt(excess), 1.3f, 7.5f);
		half_width_[i] = hw;
		depth_[i] = std::clamp(static_cast<int32_t>(std::round(0.32f * hw * 2.0f)), 1, 5);
		if (!is_lake_[i]) {
			const float wy_init = std::max(static_cast<float>(sea_level) + 0.875f, raw_elev_[i] - 0.65f);
			water_y_f_[i] = wy_init;
			water_y_[i] = static_cast<int32_t>(std::floor(wy_init));
		}
	}

	// Step 5: Laplacian centerline smoothing (eliminates 45/90-degree D8 grid zigzags).
	std::vector<float> smooth_x = node_x_;
	std::vector<float> smooth_z = node_z_;
	for (int32_t pass = 0; pass < 2; ++pass) {
		for (int32_t i = 0; i < total; ++i) {
			if (!is_river_[i] || is_lake_[i]) continue;
			const int32_t up = main_upstream[i];
			const int32_t down = downstream_[i];
			if (up < 0 || down < 0 || !is_river_[up]) continue;
			smooth_x[i] = 0.25f * node_x_[up] + 0.5f * node_x_[i] + 0.25f * node_x_[down];
			smooth_z[i] = 0.25f * node_z_[up] + 0.5f * node_z_[i] + 0.25f * node_z_[down];
		}
		node_x_.swap(smooth_x);
		node_z_.swap(smooth_z);
	}

	// Recompute smoothed flow vectors and bend curvature along smoothed centerlines.
	for (int32_t i = 0; i < total; ++i) {
		if (!is_river_[i] || downstream_[i] < 0) continue;
		const int32_t d = downstream_[i];
		const float dx = node_x_[d] - node_x_[i];
		const float dz = node_z_[d] - node_z_[i];
		const float len = std::max(1e-4f, std::sqrt(dx * dx + dz * dz));
		const float ux = dx / len;
		const float uz = dz / len;
		const float drop = std::max(0.0f, raw_elev_[i] - raw_elev_[d]) / len;
		if (drop > 0.35f) {
			const float slope_scale = std::clamp(1.0f - (drop - 0.35f) * 0.65f, 0.35f, 1.0f);
			half_width_[i] = std::max(1.3f, half_width_[i] * slope_scale);
			depth_[i] = std::clamp(static_cast<int32_t>(std::round(0.32f * half_width_[i] * 2.0f)), 1, 5);
		}
		const float speed = std::clamp(0.45f + drop * 1.4f, 0.45f, 1.5f);
		flow_x_[i] = ux * speed;
		flow_z_[i] = uz * speed;

		const int32_t up = main_upstream[i];
		if (up >= 0) {
			const float idx_x = node_x_[i] - node_x_[up];
			const float idx_z = node_z_[i] - node_z_[up];
			const float ilen = std::max(1e-4f, std::sqrt(idx_x * idx_x + idx_z * idx_z));
			const float iux = idx_x / ilen;
			const float iuz = idx_z / ilen;
			bend_[i] = iux * uz - iuz * ux;
		}
	}

	// Re-clamp river water elevation to the actual terrain at smoothed centerlines so
	// lateral smoothing across cliffs/valleys never leaves water floating above ground.
	for (int32_t i = 0; i < total; ++i) {
		if (!is_river_[i] || is_lake_[i]) continue;
		const int32_t sy_smooth = graph.sample_preliminary_surface(
				fn_surface, node_x_[i], node_z_[i], min_y, max_y, &col_cache);
		if (sy_smooth >= min_y) {
			const float max_wy = std::max(static_cast<float>(sea_level) + 0.875f, static_cast<float>(sy_smooth) - 0.65f);
			water_y_f_[i] = std::min(water_y_f_[i], max_wy);
		}
	}

	// Step 6: Enforce strictly non-increasing continuous water_y_f_ downstream,
	// then smooth gentle reaches while preserving sharp cliff waterfall drops (>= 2.2 blocks).
	for (int32_t u : order) {
		if (!is_river_[u] && !is_lake_[u]) continue;
		const int32_t v = downstream_[u];
		if (v < 0) continue;
		if (is_river_[v] && !is_lake_[v]) {
			water_y_f_[v] = std::max(static_cast<float>(sea_level) + 0.875f, std::min(water_y_f_[v], water_y_f_[u]));
		}
	}

	std::vector<float> smooth_wy = water_y_f_;
	for (int32_t pass = 0; pass < 3; ++pass) {
		for (int32_t u : order) {
			if (!is_river_[u] || is_lake_[u]) continue;
			const int32_t up = main_upstream[u];
			const int32_t down = downstream_[u];
			if (up < 0 || down < 0 || !is_river_[up]) continue;
			const float wy_up = water_y_f_[up];
			const float wy_cur = water_y_f_[u];
			const float wy_down = is_ocean_[down] ? (static_cast<float>(sea_level) + 0.875f) : water_y_f_[down];
			if ((wy_up - wy_cur) < 2.2f && (wy_cur - wy_down) < 2.2f) {
				const float avg = 0.25f * wy_up + 0.5f * wy_cur + 0.25f * wy_down;
				smooth_wy[u] = std::clamp(avg, wy_down, wy_up);
			}
		}
		water_y_f_.swap(smooth_wy);
	}

	for (int32_t i = 0; i < total; ++i) {
		if (is_river_[i] && !is_lake_[i]) {
			water_y_[i] = static_cast<int32_t>(std::floor(water_y_f_[i]));
		}
	}

	// Build dilated per-chunk presence bitmask so dry chunks skip watershed queries.
	chunk_min_x_ = ws_floor_div16(origin_x_) - 2;
	chunk_min_z_ = ws_floor_div16(origin_z_) - 2;
	const int32_t chunk_max_x = ws_floor_div16(origin_x_ + size_x_ - 1) + 2;
	const int32_t chunk_max_z = ws_floor_div16(origin_z_ + size_z_ - 1) + 2;
	chunk_nx_ = std::max<int32_t>(1, chunk_max_x - chunk_min_x_ + 1);
	chunk_nz_ = std::max<int32_t>(1, chunk_max_z - chunk_min_z_ + 1);
	chunk_has_water_.assign(chunk_nx_ * chunk_nz_, 0u);

	auto mark_chunk_radius = [&](float wx, float wz) {
		const int32_t cx = ws_floor_div16(static_cast<int32_t>(std::floor(wx)));
		const int32_t cz = ws_floor_div16(static_cast<int32_t>(std::floor(wz)));
		for (int32_t dz = -2; dz <= 2; ++dz) {
			const int32_t lz = (cz + dz) - chunk_min_z_;
			if (lz < 0 || lz >= chunk_nz_) continue;
			for (int32_t dx = -2; dx <= 2; ++dx) {
				const int32_t lx = (cx + dx) - chunk_min_x_;
				if (lx >= 0 && lx < chunk_nx_) {
					chunk_has_water_[lx + lz * chunk_nx_] = 1u;
				}
			}
		}
	};

	for (int32_t gz = 0; gz < nz_; ++gz) {
		for (int32_t gx = 0; gx < nx_; ++gx) {
			const int32_t i = gx + gz * nx_;
			if (is_river_[i] || is_lake_[i]) {
				mark_chunk_radius(node_x_[i], node_z_[i]);
				mark_chunk_radius(cell_center_x(gx), cell_center_z(gz));
			}
		}
	}

	const auto t_end = std::chrono::steady_clock::now();
	stats_.planned = true;
	stats_.grid_nx = nx_;
	stats_.grid_nz = nz_;
	stats_.cell_step = cell_step_;
	stats_.river_cells = river_count;
	stats_.lake_cells = lake_count;
	stats_.ocean_outlets = ocean_outlets;
	stats_.lake_outlets = lake_outlets;
	stats_.elapsed_ms = std::chrono::duration<double, std::milli>(t_end - t_start).count();
	planned_ = true;
	return stats_;
}

RiverSample WatershedPlanner::sample(float wx, float wz) const {
	RiverSample out;
	if (!planned_ || nx_ <= 0 || nz_ <= 0) {
		return out;
	}

	const float f_gx = (wx - static_cast<float>(origin_x_)) / static_cast<float>(cell_step_) - 0.5f;
	const float f_gz = (wz - static_cast<float>(origin_z_)) / static_cast<float>(cell_step_) - 0.5f;
	const int32_t cgx = static_cast<int32_t>(std::round(f_gx));
	const int32_t cgz = static_cast<int32_t>(std::round(f_gz));

	if (cgx < -1 || cgx > nx_ || cgz < -1 || cgz > nz_) {
		return out;
	}

	// Smooth bilinear lake field over the 4 surrounding coarse cells so interior
	// 2x2 lake blocks are 100% covered (no diagonal grid-pillar gaps) while shorelines stay organic.
	const int32_t ix0 = static_cast<int32_t>(std::floor(f_gx));
	const int32_t iz0 = static_cast<int32_t>(std::floor(f_gz));
	const float tx = std::clamp(f_gx - static_cast<float>(ix0), 0.0f, 1.0f);
	const float tz = std::clamp(f_gz - static_cast<float>(iz0), 0.0f, 1.0f);

	auto sample_grid_lake = [&](int32_t gx, int32_t gz, int32_t &out_idx) -> float {
		if (gx < 0 || gx >= nx_ || gz < 0 || gz >= nz_) {
			out_idx = -1;
			return 0.0f;
		}
		const int32_t idx = gx + gz * nx_;
		out_idx = is_lake_[idx] ? idx : -1;
		return is_lake_[idx] ? 1.0f : 0.0f;
	};

	int32_t lidx00 = -1, lidx10 = -1, lidx01 = -1, lidx11 = -1;
	const float lv00 = sample_grid_lake(ix0, iz0, lidx00);
	const float lv10 = sample_grid_lake(ix0 + 1, iz0, lidx10);
	const float lv01 = sample_grid_lake(ix0, iz0 + 1, lidx01);
	const float lv11 = sample_grid_lake(ix0 + 1, iz0 + 1, lidx11);
	const float lake_weight = (lv00 * (1.0f - tx) + lv10 * tx) * (1.0f - tz) +
			(lv01 * (1.0f - tx) + lv11 * tx) * tz;

	const float lake_rad = static_cast<float>(cell_step_) * 0.76f;
	float min_lake_dist_sq = 1e18f;
	int32_t best_lake_idx = -1;
	const int32_t l_min_x = std::max<int32_t>(0, cgx - 1);
	const int32_t l_max_x = std::min<int32_t>(nx_ - 1, cgx + 1);
	const int32_t l_min_z = std::max<int32_t>(0, cgz - 1);
	const int32_t l_max_z = std::min<int32_t>(nz_ - 1, cgz + 1);
	for (int32_t gz = l_min_z; gz <= l_max_z; ++gz) {
		for (int32_t gx = l_min_x; gx <= l_max_x; ++gx) {
			const int32_t lidx = gx + gz * nx_;
			if (!is_lake_[lidx]) continue;
			const float dx = wx - cell_center_x(gx);
			const float dz = wz - cell_center_z(gz);
			const float d2 = dx * dx + dz * dz;
			if (d2 < min_lake_dist_sq) {
				min_lake_dist_sq = d2;
				best_lake_idx = lidx;
			}
		}
	}

	if (best_lake_idx >= 0) {
		const float min_lake_dist = std::sqrt(min_lake_dist_sq);
		const float lake_ratio = (min_lake_dist - lake_rad) / std::max(1.5f, lake_rad * 0.5f);
		if (lake_weight >= 0.45f) {
			// Pick the lowest water_y among the 4 bilinear lake corners so adjacent basins never step upward.
			int32_t chosen_lake_idx = best_lake_idx;
			const int32_t corner_lakes[4] = {lidx00, lidx10, lidx01, lidx11};
			for (int32_t k = 0; k < 4; ++k) {
				const int32_t cidx = corner_lakes[k];
				if (cidx >= 0 && water_y_[cidx] < water_y_[chosen_lake_idx]) {
					chosen_lake_idx = cidx;
				}
			}
			out.active = true;
			out.is_lake = true;
			out.water_y = water_y_[chosen_lake_idx];
			out.water_y_f = static_cast<float>(out.water_y) + 0.875f;
			auto sample_elev = [&](int32_t gx, int32_t gz) -> float {
				const int32_t cx = std::clamp(gx, 0, nx_ - 1);
				const int32_t cz = std::clamp(gz, 0, nz_ - 1);
				return raw_elev_[cx + cz * nx_];
			};
			const float e00 = sample_elev(ix0, iz0);
			const float e10 = sample_elev(ix0 + 1, iz0);
			const float e01 = sample_elev(ix0, iz0 + 1);
			const float e11 = sample_elev(ix0 + 1, iz0 + 1);
			const float smooth_elev = (e00 * (1.0f - tx) + e10 * tx) * (1.0f - tz) +
					(e01 * (1.0f - tx) + e11 * tx) * tz;
			const int32_t local_elev = static_cast<int32_t>(std::round(smooth_elev));
			out.bed_y = std::min(out.water_y - 2, local_elev - 1);
			out.width = static_cast<float>(cell_step_);
			out.flow_x = flow_x_[chosen_lake_idx];
			out.flow_z = flow_z_[chosen_lake_idx];
			out.bank_ring_ratio = std::min(0.0f, lake_ratio);
		} else if (lake_ratio <= 2.2f) {
			out.active = true;
			out.bank_ring_ratio = std::max(0.05f, lake_ratio);
			out.water_y = water_y_[best_lake_idx];
			out.water_y_f = static_cast<float>(out.water_y) + 0.875f;
			out.bed_y = out.water_y - 2;
		}
	}

	bool has_water_hit = out.is_lake;
	float best_ratio = out.active ? out.bank_ring_ratio : 999.0f;
	const int32_t search_r = (cell_step_ <= 4) ? 3 : 2;
	const int32_t r_min_x = std::max<int32_t>(0, cgx - search_r);
	const int32_t r_max_x = std::min<int32_t>(nx_ - 1, cgx + search_r);
	const int32_t r_min_z = std::max<int32_t>(0, cgz - search_r);
	const int32_t r_max_z = std::min<int32_t>(nz_ - 1, cgz + search_r);

	for (int32_t gz = r_min_z; gz <= r_max_z; ++gz) {
		for (int32_t gx = r_min_x; gx <= r_max_x; ++gx) {
			const int32_t u = gx + gz * nx_;
			if (!is_river_[u]) continue;
			const int32_t v = downstream_[u];
			if (v < 0) continue;

			const float ax = node_x_[u];
			const float az = node_z_[u];
			const float bx = node_x_[v];
			const float bz = node_z_[v];
			const float abx = bx - ax;
			const float abz = bz - az;
			const float ab_len_sq = abx * abx + abz * abz;
			if (ab_len_sq < 1e-4f) continue;

			const float apx = wx - ax;
			const float apz = wz - az;
			const float t = std::clamp((apx * abx + apz * abz) / ab_len_sq, 0.0f, 1.0f);
			const float px = ax + abx * t;
			const float pz = az + abz * t;
			const float dx = wx - px;
			const float dz = wz - pz;
			const float dist_sq = dx * dx + dz * dz;

			const float hw_v = (is_river_[v] && half_width_[v] > 0.0f) ? half_width_[v] : half_width_[u];
			const float hw = half_width_[u] + (hw_v - half_width_[u]) * t;
			const bool cand_in_channel = (dist_sq <= hw * hw);

			// Never early-skip a channel that contains (wx, wz): a lower main river must
			// always beat an overlapping higher tributary even if the tributary is narrower.
			if (!cand_in_channel) {
				if (has_water_hit) {
					continue;
				}
				if (best_ratio < 999.0f) {
					const float max_dist = hw + best_ratio * std::max(hw, 1.5f);
					if (max_dist < 0.0f || dist_sq >= max_dist * max_dist) {
						continue;
					}
				}
			}

			const float dist = std::sqrt(dist_sq);
			const float ratio = (dist - hw) / std::max(hw, 1.5f);

			const float wy_u = water_y_f_[u];
			const float wy_v = (is_river_[v] || is_lake_[v])
					? water_y_f_[v]
					: (is_ocean_[v] ? (static_cast<float>(sea_level_) + 0.875f)
									: std::max(static_cast<float>(sea_level_) + 0.875f, raw_elev_[v]));
			const float drop_h = wy_u - wy_v;
			float cand_wy_f = wy_u;
			if (drop_h >= 2.2f) {
				cand_wy_f = (t < 0.30f) ? wy_u : wy_v;
			} else {
				cand_wy_f = wy_u + (wy_v - wy_u) * t;
			}
			const int32_t cand_wy = static_cast<int32_t>(std::floor(cand_wy_f));

			const int32_t d_v = (is_river_[v] && depth_[v] > 0) ? depth_[v] : depth_[u];
			float d_f = static_cast<float>(depth_[u]) + static_cast<float>(d_v - depth_[u]) * t;
			if (drop_h >= 2.2f && t >= 0.30f) {
				d_f += 2.0f;
			}
			const float norm_d = std::clamp(dist / std::max(hw, 0.5f), 0.0f, 1.0f);
			const float depth_factor = std::max(0.25f, 1.0f - norm_d * norm_d);
			const int32_t cand_bed_y = cand_wy - std::max<int32_t>(1, static_cast<int32_t>(std::round(d_f * depth_factor)));

			bool accept = false;
			if (cand_in_channel) {
				if (!has_water_hit) {
					accept = true;
				} else if (cand_wy_f < out.water_y_f - 0.05f) {
					// Lower channel always wins at river intersections/bends so elevated
					// tributaries never create high water/bed humps inside a lower river.
					accept = true;
				} else if (std::abs(cand_wy_f - out.water_y_f) <= 0.05f && !out.is_lake && ratio < best_ratio) {
					accept = true;
				} else {
					// Keep the lower water elevation, but still carve to the deeper bed.
					out.bed_y = std::min(out.bed_y, cand_bed_y);
				}
			} else if (!has_water_hit && ratio < best_ratio) {
				accept = true;
			}

			if (accept) {
				const int32_t merged_bed_y = has_water_hit ? std::min(out.bed_y, cand_bed_y) : cand_bed_y;
				best_ratio = ratio;
				out.bank_ring_ratio = ratio;
				out.in_channel = cand_in_channel;
				if (cand_in_channel) {
					out.is_lake = false;
					has_water_hit = true;
				}
				out.active = (ratio <= 2.2f);
				out.width = hw * 2.0f;
				out.water_y_f = cand_wy_f;
				out.water_y = cand_wy;
				out.bed_y = merged_bed_y;

				const float fx_v = is_river_[v] ? flow_x_[v] : flow_x_[u];
				const float fz_v = is_river_[v] ? flow_z_[v] : flow_z_[u];
				out.flow_x = flow_x_[u] + (fx_v - flow_x_[u]) * t;
				out.flow_z = flow_z_[u] + (fz_v - flow_z_[u]) * t;
				out.bend = bend_[u];

				const float cross = abx * dz - abz * dx;
				const float sign_lat = (cross >= 0.0f) ? 1.0f : -1.0f;
				out.side = (out.bend == 0.0f) ? 0.0f : ((sign_lat * out.bend >= 0.0f) ? 1.0f : -1.0f);
			}
		}
	}

	return out;
}

} // namespace terrain_river
