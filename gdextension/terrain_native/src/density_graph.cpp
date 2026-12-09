#include "density_graph.h"

#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/char_string.hpp>

#include <algorithm>
#include <cmath>
#include <string>

using namespace godot;

namespace terrain_density {

namespace {

inline std::string to_std(const String &s) {
	const CharString cs = s.utf8();
	return std::string(cs.get_data() ? cs.get_data() : "");
}

terrain_noise::NoiseType parse_noise_type(const String &s) {
	if (s == "perlin") return terrain_noise::NoiseType::PERLIN;
	if (s == "cellular") return terrain_noise::NoiseType::CELLULAR;
	return terrain_noise::NoiseType::SIMPLEX;
}

terrain_noise::FractalType parse_fractal_type(const String &s) {
	if (s == "none") return terrain_noise::FractalType::NONE;
	if (s == "ridged") return terrain_noise::FractalType::RIDGED;
	if (s == "pingpong") return terrain_noise::FractalType::PINGPONG;
	return terrain_noise::FractalType::FBM;
}

terrain_noise::CellularDistance parse_cell_dist(const String &s) {
	if (s == "manhattan") return terrain_noise::CellularDistance::MANHATTAN;
	if (s == "hybrid") return terrain_noise::CellularDistance::HYBRID;
	return terrain_noise::CellularDistance::EUCLIDEAN;
}

terrain_noise::CellularReturn parse_cell_ret(const String &s) {
	if (s == "cell_value") return terrain_noise::CellularReturn::CELL_VALUE;
	if (s == "distance_2_sub_1") return terrain_noise::CellularReturn::DISTANCE_2_SUB_1;
	return terrain_noise::CellularReturn::DISTANCE_1;
}

} // namespace

void DensityGraph::clear() {
	compiled_ = false;
	seed_ = 0;
	cache_slot_count_ = 0;
	noises_.clear();
	noise_lookup_.clear();
	function_lookup_.clear();
	nodes_.clear();
	splines_.clear();
	erosions_.clear();
}

int32_t DensityGraph::find_noise(const String &name) const {
	const auto it = noise_lookup_.find(to_std(name));
	return (it == noise_lookup_.end()) ? -1 : it->second;
}

int32_t DensityGraph::find_function(const String &name) const {
	const auto it = function_lookup_.find(to_std(name));
	return (it == function_lookup_.end()) ? -1 : it->second;
}

int32_t DensityGraph::find_erosion_ridge_slot(int32_t node_idx) const {
	if (node_idx < 0 || node_idx >= static_cast<int32_t>(nodes_.size())) {
		return -1;
	}
	const DensityNode &n = nodes_[node_idx];
	if (n.op == OpType::EROSION_FILTER && n.aux_index >= 0 && n.aux_index < static_cast<int32_t>(erosions_.size())) {
		const ErosionNodeData &ed = erosions_[n.aux_index];
		return ed.output_ridge ? ed.ridge_cache_slot : ed.height_cache_slot;
	}
	return -1;
}

float DensityGraph::eval_noise_2d(int32_t noise_idx, float x, float z) const {
	if (noise_idx < 0 || noise_idx >= static_cast<int32_t>(noises_.size())) {
		return 0.0f;
	}
	return noises_[noise_idx].sample_2d(seed_, x, z);
}

bool DensityGraph::compile(const Dictionary &pack_dict, int32_t seed, String &out_error) {
	clear();
	seed_ = seed;

	const Dictionary noise_configs = pack_dict.get("noise_configs", Dictionary());
	const Array noise_keys = noise_configs.keys();
	for (int32_t i = 0; i < noise_keys.size(); ++i) {
		const String key = String(noise_keys[i]);
		const Dictionary cfg = noise_configs[key];
		terrain_noise::NoiseConfig nc;
		nc.noise_type = parse_noise_type(String(cfg.get("noise_type", "simplex")));
		nc.fractal_type = parse_fractal_type(String(cfg.get("fractal_type", "fbm")));
		nc.cellular_distance = parse_cell_dist(String(cfg.get("distance_function", "euclidean")));
		nc.cellular_return = parse_cell_ret(String(cfg.get("return_type", "distance_1")));
		nc.frequency = static_cast<float>(double(cfg.get("frequency", 0.01)));
		nc.octaves = static_cast<int32_t>(int64_t(cfg.get("octaves", 1)));
		nc.lacunarity = static_cast<float>(double(cfg.get("lacunarity", 2.0)));
		nc.gain = static_cast<float>(double(cfg.get("gain", 0.5)));
		nc.weighted_strength = static_cast<float>(double(cfg.get("weighted_strength", 0.0)));
		nc.jitter = static_cast<float>(double(cfg.get("jitter", 1.0)));
		nc.salt = static_cast<int32_t>(int64_t(cfg.get("salt", 0)));

		const int32_t idx = static_cast<int32_t>(noises_.size());
		noises_.push_back(nc);
		noise_lookup_[to_std(key)] = idx;
	}

	const Dictionary functions_dict = pack_dict.get("density_functions", Dictionary());
	const Array fn_keys = functions_dict.keys();
	std::vector<String> call_stack;
	for (int32_t i = 0; i < fn_keys.size(); ++i) {
		const String key = String(fn_keys[i]);
		if (function_lookup_.find(to_std(key)) != function_lookup_.end()) {
			continue;
		}
		call_stack.clear();
		call_stack.push_back(key);
		const int32_t root = compile_node_variant(functions_dict[key], functions_dict, call_stack, out_error);
		if (root < 0) {
			clear();
			return false;
		}
		function_lookup_[to_std(key)] = root;
	}

	assign_auto_2d_caches();
	compiled_ = true;
	return true;
}

int32_t DensityGraph::compile_node_variant(
		const Variant &v,
		const Dictionary &functions_dict,
		std::vector<String> &call_stack,
		String &out_error) {
	if (v.get_type() == Variant::FLOAT || v.get_type() == Variant::INT) {
		DensityNode n;
		n.op = OpType::CONSTANT;
		n.param[0] = static_cast<float>(double(v));
		n.is_2d = true;
		const int32_t idx = static_cast<int32_t>(nodes_.size());
		nodes_.push_back(n);
		return idx;
	}

	if (v.get_type() == Variant::STRING) {
		const String ref_name = String(v);
		const std::string key = to_std(ref_name);
		const auto existing = function_lookup_.find(key);
		if (existing != function_lookup_.end()) {
			return existing->second;
		}
		for (const String &active : call_stack) {
			if (active == ref_name) {
				out_error = String("Cycle detected in density function: ") + ref_name;
				return -1;
			}
		}
		if (!functions_dict.has(ref_name)) {
			out_error = String("Unknown density function reference: ") + ref_name;
			return -1;
		}
		call_stack.push_back(ref_name);
		const int32_t compiled_idx = compile_node_variant(functions_dict[ref_name], functions_dict, call_stack, out_error);
		call_stack.pop_back();
		if (compiled_idx < 0) {
			return -1;
		}
		function_lookup_[key] = compiled_idx;
		return compiled_idx;
	}

	if (v.get_type() != Variant::DICTIONARY) {
		out_error = "Density node must be number, string ref, or dictionary";
		return -1;
	}

	const Dictionary d = v;
	const String type = String(d.get("type", ""));

	if (type == "constant") {
		DensityNode n;
		n.op = OpType::CONSTANT;
		n.param[0] = static_cast<float>(double(d.get("value", 0.0)));
		n.is_2d = true;
		const int32_t idx = static_cast<int32_t>(nodes_.size());
		nodes_.push_back(n);
		return idx;
	}

	if (type == "ref") {
		return compile_node_variant(d.get("target", ""), functions_dict, call_stack, out_error);
	}

	if (type == "y_clamped_gradient") {
		DensityNode n;
		n.op = OpType::Y_CLAMPED_GRADIENT;
		n.param[0] = static_cast<float>(double(d.get("from_y", -64.0)));
		n.param[1] = static_cast<float>(double(d.get("to_y", 256.0)));
		n.param[2] = static_cast<float>(double(d.get("from_value", 1.0)));
		n.param[3] = static_cast<float>(double(d.get("to_value", -1.0)));
		n.is_2d = false;
		const int32_t idx = static_cast<int32_t>(nodes_.size());
		nodes_.push_back(n);
		return idx;
	}

	if (type == "radial_falloff") {
		DensityNode n;
		n.op = OpType::RADIAL_FALLOFF;
		n.param[0] = static_cast<float>(double(d.get("center_x", 0.0)));
		n.param[1] = static_cast<float>(double(d.get("center_z", 0.0)));
		n.param[2] = static_cast<float>(double(d.get("inner_radius", 128.0)));
		n.param[3] = static_cast<float>(double(d.get("outer_radius", 256.0)));
		n.extra_param[0] = static_cast<float>(double(d.get("inner_value", 0.16)));
		n.extra_param[1] = static_cast<float>(double(d.get("outer_value", -0.85)));
		n.is_2d = true;
		const int32_t idx = static_cast<int32_t>(nodes_.size());
		nodes_.push_back(n);
		return idx;
	}

	if (type == "noise_2d" || type == "noise_3d" || type == "cellular_2d") {
		const String noise_name = String(d.get("noise", ""));
		const int32_t nidx = find_noise(noise_name);
		if (nidx < 0) {
			out_error = String("Unknown noise config: ") + noise_name;
			return -1;
		}
		DensityNode n;
		if (type == "noise_2d") n.op = OpType::NOISE_2D;
		else if (type == "noise_3d") n.op = OpType::NOISE_3D;
		else n.op = OpType::CELLULAR_2D;
		n.aux_index = nidx;
		n.param[0] = static_cast<float>(double(d.get("xz_scale", 1.0)));
		n.param[1] = static_cast<float>(double(d.get("y_scale", 1.0)));
		n.is_2d = (n.op != OpType::NOISE_3D);
		const int32_t idx = static_cast<int32_t>(nodes_.size());
		nodes_.push_back(n);
		return idx;
	}

	auto compile_child = [&](const Variant &cv) -> int32_t {
		return compile_node_variant(cv, functions_dict, call_stack, out_error);
	};

	if (type == "abs" || type == "negate" || type == "square" || type == "cube" ||
			type == "quarter_negative" || type == "squeeze" || type == "clamp" ||
			type == "cache_2d" || type == "finite_diff_x" || type == "finite_diff_z") {
		const int32_t c0 = compile_child(d.get("argument", d.get("input", Variant())));
		if (c0 < 0) return -1;
		DensityNode n;
		n.child[0] = c0;
		n.is_2d = nodes_[c0].is_2d;
		if (type == "abs") n.op = OpType::ABS;
		else if (type == "negate") n.op = OpType::NEGATE;
		else if (type == "square") n.op = OpType::SQUARE;
		else if (type == "cube") n.op = OpType::CUBE;
		else if (type == "quarter_negative") n.op = OpType::QUARTER_NEGATIVE;
		else if (type == "squeeze") n.op = OpType::SQUEEZE;
		else if (type == "clamp") {
			n.op = OpType::CLAMP;
			n.param[0] = static_cast<float>(double(d.get("min", -1.0)));
			n.param[1] = static_cast<float>(double(d.get("max", 1.0)));
		} else if (type == "cache_2d") {
			n.op = OpType::CACHE_2D;
			n.aux_index = cache_slot_count_++;
			n.is_2d = true;
		} else if (type == "finite_diff_x") {
			n.op = OpType::FINITE_DIFF_X;
			n.param[0] = static_cast<float>(double(d.get("step", 4.0)));
		} else {
			n.op = OpType::FINITE_DIFF_Z;
			n.param[0] = static_cast<float>(double(d.get("step", 4.0)));
		}
		const int32_t idx = static_cast<int32_t>(nodes_.size());
		nodes_.push_back(n);
		return idx;
	}

	if (type == "add" || type == "mul" || type == "min" || type == "max") {
		const int32_t c0 = compile_child(d.get("argument1", Variant()));
		if (c0 < 0) return -1;
		const int32_t c1 = compile_child(d.get("argument2", Variant()));
		if (c1 < 0) return -1;
		DensityNode n;
		if (type == "add") n.op = OpType::ADD;
		else if (type == "mul") n.op = OpType::MUL;
		else if (type == "min") n.op = OpType::MIN;
		else n.op = OpType::MAX;
		n.child[0] = c0;
		n.child[1] = c1;
		n.is_2d = nodes_[c0].is_2d && nodes_[c1].is_2d;
		const int32_t idx = static_cast<int32_t>(nodes_.size());
		nodes_.push_back(n);
		return idx;
	}

	if (type == "lerp") {
		const int32_t ca = compile_child(d.get("a", Variant()));
		if (ca < 0) return -1;
		const int32_t cb = compile_child(d.get("b", Variant()));
		if (cb < 0) return -1;
		const int32_t ct = compile_child(d.get("t", Variant()));
		if (ct < 0) return -1;
		DensityNode n;
		n.op = OpType::LERP;
		n.child[0] = ca;
		n.child[1] = cb;
		n.child[2] = ct;
		n.is_2d = nodes_[ca].is_2d && nodes_[cb].is_2d && nodes_[ct].is_2d;
		const int32_t idx = static_cast<int32_t>(nodes_.size());
		nodes_.push_back(n);
		return idx;
	}

	if (type == "domain_warp") {
		const int32_t ch = compile_child(d.get("argument", Variant()));
		if (ch < 0) return -1;
		const int32_t sx = compile_child(d.get("shift_x", 0.0));
		if (sx < 0) return -1;
		const int32_t sz = compile_child(d.get("shift_z", 0.0));
		if (sz < 0) return -1;
		DensityNode n;
		n.op = OpType::DOMAIN_WARP;
		n.child[0] = ch;
		n.child[1] = sx;
		n.child[2] = sz;
		n.param[0] = static_cast<float>(double(d.get("scale", 1.0)));
		n.is_2d = nodes_[ch].is_2d && nodes_[sx].is_2d && nodes_[sz].is_2d;
		const int32_t idx = static_cast<int32_t>(nodes_.size());
		nodes_.push_back(n);
		return idx;
	}

	if (type == "range_choice") {
		const int32_t ci = compile_child(d.get("input", Variant()));
		if (ci < 0) return -1;
		const int32_t cin = compile_child(d.get("when_in_range", 0.0));
		if (cin < 0) return -1;
		const int32_t cout = compile_child(d.get("when_out_of_range", 0.0));
		if (cout < 0) return -1;
		DensityNode n;
		n.op = OpType::RANGE_CHOICE;
		n.child[0] = ci;
		n.child[1] = cin;
		n.child[2] = cout;
		n.param[0] = static_cast<float>(double(d.get("min_inclusive", 0.0)));
		n.param[1] = static_cast<float>(double(d.get("max_exclusive", 1.0)));
		n.is_2d = nodes_[ci].is_2d && nodes_[cin].is_2d && nodes_[cout].is_2d;
		const int32_t idx = static_cast<int32_t>(nodes_.size());
		nodes_.push_back(n);
		return idx;
	}

	if (type == "spline") {
		const int32_t ci = compile_child(d.get("coordinate", d.get("input", Variant())));
		if (ci < 0) return -1;
		const Array pts_arr = d.get("points", Array());
		if (pts_arr.is_empty()) {
			out_error = "Spline node missing points";
			return -1;
		}
		std::vector<SplinePoint> pts;
		pts.reserve(pts_arr.size());
		for (int32_t i = 0; i < pts_arr.size(); ++i) {
			const Dictionary pd = pts_arr[i];
			SplinePoint sp;
			sp.location = static_cast<float>(double(pd.get("location", 0.0)));
			sp.value = static_cast<float>(double(pd.get("value", 0.0)));
			sp.derivative = static_cast<float>(double(pd.get("derivative", 0.0)));
			pts.push_back(sp);
		}
		std::sort(pts.begin(), pts.end(), [](const SplinePoint &a, const SplinePoint &b) {
			return a.location < b.location;
		});
		const int32_t sidx = static_cast<int32_t>(splines_.size());
		splines_.push_back(std::move(pts));

		DensityNode n;
		n.op = OpType::SPLINE;
		n.child[0] = ci;
		n.aux_index = sidx;
		n.is_2d = nodes_[ci].is_2d;
		const int32_t idx = static_cast<int32_t>(nodes_.size());
		nodes_.push_back(n);
		return idx;
	}

	if (type == "erosion_filter") {
		const int32_t ci = compile_child(d.get("input", d.get("argument", Variant())));
		if (ci < 0) return -1;
		ErosionNodeData ed;
		ed.input_node = ci;
		ed.params.scale = static_cast<float>(double(d.get("scale", 0.022)));
		ed.params.strength = static_cast<float>(double(d.get("strength", 0.095)));
		ed.params.octaves = static_cast<int32_t>(int64_t(d.get("octaves", 4)));
		ed.params.lacunarity = static_cast<float>(double(d.get("lacunarity", 2.0)));
		ed.params.gain = static_cast<float>(double(d.get("gain", 0.48)));
		ed.params.grad_step = static_cast<float>(double(d.get("grad_step", 4.0)));
		ed.params.slope_fade = static_cast<float>(double(d.get("slope_fade", 0.0020)));
		ed.params.ridge_rounding = static_cast<float>(double(d.get("ridge_rounding", 0.15)));
		ed.params.crease_rounding = static_cast<float>(double(d.get("crease_rounding", 0.25)));
		ed.params.branch_strength = static_cast<float>(double(d.get("branch_strength", 0.70)));
		ed.params.salt = static_cast<int32_t>(int64_t(d.get("salt", 911)));
		const String out_mode = String(d.get("output", "height"));
		ed.output_ridge = (out_mode == "ridge");

		// Share cache slots with an identical erosion_filter (e.g. "height" and "ridge").
		for (const ErosionNodeData &prev : erosions_) {
			if (prev.input_node == ed.input_node
					&& prev.params.octaves == ed.params.octaves
					&& prev.params.salt == ed.params.salt
					&& prev.params.scale == ed.params.scale
					&& prev.params.strength == ed.params.strength
					&& prev.params.lacunarity == ed.params.lacunarity
					&& prev.params.gain == ed.params.gain
					&& prev.params.grad_step == ed.params.grad_step
					&& prev.params.slope_fade == ed.params.slope_fade
					&& prev.params.ridge_rounding == ed.params.ridge_rounding
					&& prev.params.crease_rounding == ed.params.crease_rounding
					&& prev.params.branch_strength == ed.params.branch_strength) {
				ed.height_cache_slot = prev.height_cache_slot;
				ed.ridge_cache_slot = prev.ridge_cache_slot;
				break;
			}
		}
		if (ed.height_cache_slot < 0) {
			ed.height_cache_slot = cache_slot_count_++;
			ed.ridge_cache_slot = cache_slot_count_++;
		}

		const int32_t eidx = static_cast<int32_t>(erosions_.size());
		erosions_.push_back(ed);

		DensityNode n;
		n.op = OpType::EROSION_FILTER;
		n.child[0] = ci;
		n.aux_index = eidx;
		n.is_2d = true;
		const int32_t idx = static_cast<int32_t>(nodes_.size());
		nodes_.push_back(n);
		return idx;
	}

	out_error = String("Unsupported density node type: ") + type;
	return -1;
}

float DensityGraph::eval_spline(int32_t spline_idx, float x) const {
	const auto &pts = splines_[spline_idx];
	if (pts.empty()) return 0.0f;
	if (pts.size() == 1) return pts[0].value;
	if (x <= pts.front().location) {
		const float dx = x - pts.front().location;
		return pts.front().value + pts.front().derivative * dx;
	}
	if (x >= pts.back().location) {
		const float dx = x - pts.back().location;
		return pts.back().value + pts.back().derivative * dx;
	}

	size_t lo = 0;
	size_t hi = pts.size() - 1;
	while (lo + 1 < hi) {
		const size_t mid = (lo + hi) >> 1;
		if (pts[mid].location <= x) lo = mid;
		else hi = mid;
	}

	const SplinePoint &p0 = pts[lo];
	const SplinePoint &p1 = pts[lo + 1];
	const float span = std::max(1e-6f, p1.location - p0.location);
	const float t = (x - p0.location) / span;
	const float t2 = t * t;
	const float t3 = t2 * t;

	const float h00 = 2.0f * t3 - 3.0f * t2 + 1.0f;
	const float h10 = t3 - 2.0f * t2 + t;
	const float h01 = -2.0f * t3 + 3.0f * t2;
	const float h11 = t3 - t2;

	return h00 * p0.value + h10 * (span * p0.derivative) + h01 * p1.value + h11 * (span * p1.derivative);
}

void DensityGraph::assign_auto_2d_caches() {
	const int32_t ncount = static_cast<int32_t>(nodes_.size());
	if (ncount <= 0) {
		return;
	}
	std::vector<int32_t> ref_counts(static_cast<size_t>(ncount), 0);
	for (const auto &kv : function_lookup_) {
		if (kv.second >= 0 && kv.second < ncount) {
			++ref_counts[kv.second];
		}
	}
	for (int32_t i = 0; i < ncount; ++i) {
		const DensityNode &n = nodes_[i];
		for (int32_t c = 0; c < 4; ++c) {
			const int32_t ci = n.child[c];
			if (ci >= 0 && ci < ncount) {
				++ref_counts[ci];
			}
		}
	}

	for (int32_t i = 0; i < ncount; ++i) {
		DensityNode &n = nodes_[i];
		if (!n.is_2d || ref_counts[i] <= 1) {
			continue;
		}
		if (n.op == OpType::CONSTANT || n.op == OpType::CACHE_2D || n.op == OpType::EROSION_FILTER) {
			continue;
		}
		// Only cache operations that do non-trivial work (noise, spline, warp, finite diff, or deep 2D subtrees).
		const bool expensive = (
				n.op == OpType::NOISE_2D
				|| n.op == OpType::CELLULAR_2D
				|| n.op == OpType::SPLINE
				|| n.op == OpType::DOMAIN_WARP
				|| n.op == OpType::FINITE_DIFF_X
				|| n.op == OpType::FINITE_DIFF_Z
				|| n.op == OpType::RADIAL_FALLOFF
				|| n.op == OpType::ADD
				|| n.op == OpType::MUL
				|| n.op == OpType::LERP
				|| n.op == OpType::RANGE_CHOICE);
		if (expensive) {
			n.auto_cache_slot = cache_slot_count_++;
		}
	}
}

float DensityGraph::eval_at(int32_t node_idx, float x, float y, float z, ColumnCache2D *cache) const {
	if (node_idx < 0 || node_idx >= static_cast<int32_t>(nodes_.size())) {
		return 0.0f;
	}
	const DensityNode &n = nodes_[node_idx];
	if (cache != nullptr && n.auto_cache_slot >= 0) {
		float cached_val = 0.0f;
		if (cache->get(n.auto_cache_slot, cached_val)) {
			return cached_val;
		}
		const float v = eval_at_uncached(node_idx, x, 0.0f, z, cache);
		cache->set(n.auto_cache_slot, v);
		return v;
	}
	return eval_at_uncached(node_idx, x, y, z, cache);
}

float DensityGraph::eval_at_uncached(int32_t node_idx, float x, float y, float z, ColumnCache2D *cache) const {
	const DensityNode &n = nodes_[node_idx];

	switch (n.op) {
		case OpType::CONSTANT:
			return n.param[0];

		case OpType::Y_CLAMPED_GRADIENT: {
			const float from_y = n.param[0];
			const float to_y = n.param[1];
			const float from_v = n.param[2];
			const float to_v = n.param[3];
			if (y <= from_y) return from_v;
			if (y >= to_y) return to_v;
			const float t = (y - from_y) / std::max(1e-6f, to_y - from_y);
			return from_v + (to_v - from_v) * t;
		}

		case OpType::NOISE_2D:
		case OpType::CELLULAR_2D:
			return noises_[n.aux_index].sample_2d(seed_, x * n.param[0], z * n.param[0]);

		case OpType::NOISE_3D:
			return noises_[n.aux_index].sample_3d(seed_, x * n.param[0], y * n.param[1], z * n.param[0]);

		case OpType::ABS:
			return std::abs(eval_at(n.child[0], x, y, z, cache));

		case OpType::NEGATE:
			return -eval_at(n.child[0], x, y, z, cache);

		case OpType::SQUARE: {
			const float v = eval_at(n.child[0], x, y, z, cache);
			return v * v;
		}

		case OpType::CUBE: {
			const float v = eval_at(n.child[0], x, y, z, cache);
			return v * v * v;
		}

		case OpType::QUARTER_NEGATIVE: {
			const float v = eval_at(n.child[0], x, y, z, cache);
			return (v < 0.0f) ? (v * 0.25f) : v;
		}

		case OpType::SQUEEZE: {
			const float c = std::clamp(eval_at(n.child[0], x, y, z, cache), -1.0f, 1.0f);
			return c * 0.5f - (c * c * c) / 24.0f;
		}

		case OpType::CLAMP:
			return std::clamp(eval_at(n.child[0], x, y, z, cache), n.param[0], n.param[1]);

		case OpType::ADD:
			return eval_at(n.child[0], x, y, z, cache) + eval_at(n.child[1], x, y, z, cache);

		case OpType::MUL: {
			const float a = eval_at(n.child[0], x, y, z, cache);
			if (a == 0.0f) return 0.0f;
			return a * eval_at(n.child[1], x, y, z, cache);
		}

		case OpType::MIN:
			return std::min(eval_at(n.child[0], x, y, z, cache), eval_at(n.child[1], x, y, z, cache));

		case OpType::MAX:
			return std::max(eval_at(n.child[0], x, y, z, cache), eval_at(n.child[1], x, y, z, cache));

		case OpType::LERP: {
			const float t = eval_at(n.child[2], x, y, z, cache);
			if (t <= 0.0f) return eval_at(n.child[0], x, y, z, cache);
			if (t >= 1.0f) return eval_at(n.child[1], x, y, z, cache);
			const float a = eval_at(n.child[0], x, y, z, cache);
			const float b = eval_at(n.child[1], x, y, z, cache);
			return a + (b - a) * t;
		}

		case OpType::SPLINE:
			return eval_spline(n.aux_index, eval_at(n.child[0], x, y, z, cache));

		case OpType::FINITE_DIFF_X: {
			const float v0 = eval_at(n.child[0], x, y, z, cache);
			// Pass nullptr for cache on shifted coordinate so 2D caches do not collide.
			const float v1 = eval_at(n.child[0], x + n.param[0], y, z, nullptr);
			return v0 - v1;
		}

		case OpType::FINITE_DIFF_Z: {
			const float v0 = eval_at(n.child[0], x, y, z, cache);
			const float v1 = eval_at(n.child[0], x, y, z + n.param[0], nullptr);
			return v0 - v1;
		}

		case OpType::DOMAIN_WARP: {
			const float sx = eval_at(n.child[1], x, y, z, cache) * n.param[0];
			const float sz = eval_at(n.child[2], x, y, z, cache) * n.param[0];
			return eval_at(n.child[0], x + sx, y, z + sz, nullptr);
		}

		case OpType::RANGE_CHOICE: {
			const float v = eval_at(n.child[0], x, y, z, cache);
			if (v >= n.param[0] && v < n.param[1]) {
				return eval_at(n.child[1], x, y, z, cache);
			}
			return eval_at(n.child[2], x, y, z, cache);
		}

		case OpType::CACHE_2D: {
			if (cache != nullptr) {
				float cached_val = 0.0f;
				if (cache->get(n.aux_index, cached_val)) {
					return cached_val;
				}
				const float v = eval_at(n.child[0], x, 0.0f, z, cache);
				cache->set(n.aux_index, v);
				return v;
			}
			return eval_at(n.child[0], x, 0.0f, z, cache);
		}

		case OpType::RADIAL_FALLOFF: {
			const float dx = x - n.param[0];
			const float dz = z - n.param[1];
			const float dist = std::sqrt(dx * dx + dz * dz);
			const float span = std::max(1.0f, n.param[3] - n.param[2]);
			const float t = std::clamp((dist - n.param[2]) / span, 0.0f, 1.0f);
			const float s = t * t * (3.0f - 2.0f * t);
			return n.extra_param[0] + (n.extra_param[1] - n.extra_param[0]) * s;
		}

		case OpType::EROSION_FILTER: {
			const ErosionNodeData &ed = erosions_[n.aux_index];
			const int32_t target_slot = ed.output_ridge ? ed.ridge_cache_slot : ed.height_cache_slot;
			if (cache != nullptr) {
				float cached_val = 0.0f;
				if (cache->get(target_slot, cached_val)) {
					return cached_val;
				}
			}
			const float base_h = eval_at(n.child[0], x, 0.0f, z, cache);
			const float s = std::max(0.5f, ed.params.grad_step);
			const float inv_2s = 0.5f / s;
			const float gx = (eval_at(n.child[0], x + s, 0.0f, z, nullptr) -
					eval_at(n.child[0], x - s, 0.0f, z, nullptr)) * inv_2s;
			const float gz = (eval_at(n.child[0], x, 0.0f, z + s, nullptr) -
					eval_at(n.child[0], x, 0.0f, z - s, nullptr)) * inv_2s;
			const terrain_erosion::ErosionResult res =
					terrain_erosion::evaluate_erosion_filter(base_h, gx, gz, x, z, ed.params, seed_);
			if (cache != nullptr) {
				cache->set(ed.height_cache_slot, res.height);
				cache->set(ed.ridge_cache_slot, res.ridge_map);
			}
			return ed.output_ridge ? res.ridge_map : res.height;
		}
	}
	return 0.0f;
}

void DensityGraph::evaluate_chunk_solid_3d(
		int32_t node_idx,
		int32_t chunk_x,
		int32_t chunk_z,
		int32_t min_y,
		int32_t max_y,
		std::vector<uint8_t> &out_solid,
		float *out_coarse_ridge_5x5,
		int32_t ridge_cache_slot) const {
	const int32_t height = max_y - min_y + 1;
	if (height <= 0 || node_idx < 0) {
		out_solid.clear();
		return;
	}
	out_solid.assign(16 * height * 16, 0u);

	constexpr int32_t CELL_XZ = 4;
	constexpr int32_t CELL_Y = 8;
	const int32_t grid_xz = 5; // 0, 4, 8, 12, 16
	const int32_t cell_y_count = (height + CELL_Y - 1) / CELL_Y;
	const int32_t grid_y = cell_y_count + 1;

	std::vector<float> coarse(grid_xz * grid_xz * grid_y, 0.0f);
	ColumnCache2D cache;

	const int32_t origin_x = chunk_x * 16;
	const int32_t origin_z = chunk_z * 16;

	for (int32_t gz = 0; gz < grid_xz; ++gz) {
		const float wz = static_cast<float>(origin_z + gz * CELL_XZ);
		for (int32_t gx = 0; gx < grid_xz; ++gx) {
			const float wx = static_cast<float>(origin_x + gx * CELL_XZ);
			cache.reset(cache_slot_count_);
			const int32_t base_col = (gx + gz * grid_xz) * grid_y;
			for (int32_t gy = 0; gy < grid_y; ++gy) {
				const float wy = static_cast<float>(min_y + gy * CELL_Y);
				coarse[base_col + gy] = eval_at(node_idx, wx, wy, wz, &cache);
			}
			if (out_coarse_ridge_5x5 != nullptr) {
				float rval = 0.5f;
				if (ridge_cache_slot >= 0) {
					cache.get(ridge_cache_slot, rval);
				}
				out_coarse_ridge_5x5[gx + gz * 5] = rval;
			}
		}
	}

	// Trilinear interpolation from 4x8x4 coarse cells to 1x1x1 voxels.
	for (int32_t cz = 0; cz < 4; ++cz) {
		for (int32_t cx = 0; cx < 4; ++cx) {
			const int32_t c00 = (cx + cz * grid_xz) * grid_y;
			const int32_t c10 = ((cx + 1) + cz * grid_xz) * grid_y;
			const int32_t c01 = (cx + (cz + 1) * grid_xz) * grid_y;
			const int32_t c11 = ((cx + 1) + (cz + 1) * grid_xz) * grid_y;

			for (int32_t cy = 0; cy < cell_y_count; ++cy) {
				const float d000 = coarse[c00 + cy];
				const float d100 = coarse[c10 + cy];
				const float d010 = coarse[c01 + cy];
				const float d110 = coarse[c11 + cy];
				const float d001 = coarse[c00 + cy + 1];
				const float d101 = coarse[c10 + cy + 1];
				const float d011 = coarse[c01 + cy + 1];
				const float d111 = coarse[c11 + cy + 1];

				// Fast skip if all 8 corners share the same sign.
				const bool all_air = (d000 <= 0.0f && d100 <= 0.0f && d010 <= 0.0f && d110 <= 0.0f &&
						d001 <= 0.0f && d101 <= 0.0f && d011 <= 0.0f && d111 <= 0.0f);
				if (all_air) {
					continue;
				}
				const bool all_solid = (d000 > 0.0f && d100 > 0.0f && d010 > 0.0f && d110 > 0.0f &&
						d001 > 0.0f && d101 > 0.0f && d011 > 0.0f && d111 > 0.0f);

				const int32_t y_base = cy * CELL_Y;
				const int32_t y_end = std::min(height, y_base + CELL_Y);

				if (all_solid) {
					for (int32_t ly = y_base; ly < y_end; ++ly) {
						const int32_t slice_off = ly * 256;
						for (int32_t dz = 0; dz < 4; ++dz) {
							const int32_t lz = cz * 4 + dz;
							for (int32_t dx = 0; dx < 4; ++dx) {
								const int32_t lx = cx * 4 + dx;
								out_solid[lx + lz * 16 + slice_off] = 1u;
							}
						}
					}
					continue;
				}

				for (int32_t ly = y_base; ly < y_end; ++ly) {
					const float ty = static_cast<float>(ly - y_base) / static_cast<float>(CELL_Y);
					const float dx00 = d000 + (d001 - d000) * ty;
					const float dx10 = d100 + (d101 - d100) * ty;
					const float dx01 = d010 + (d011 - d010) * ty;
					const float dx11 = d110 + (d111 - d110) * ty;
					const int32_t slice_off = ly * 256;

					for (int32_t dz = 0; dz < 4; ++dz) {
						const float tz = static_cast<float>(dz) * 0.25f;
						const float dy0 = dx00 + (dx01 - dx00) * tz;
						const float dy1 = dx10 + (dx11 - dx10) * tz;
						const int32_t lz = cz * 4 + dz;

						for (int32_t dx = 0; dx < 4; ++dx) {
							const float tx = static_cast<float>(dx) * 0.25f;
							const float d = dy0 + (dy1 - dy0) * tx;
							if (d > 0.0f) {
								const int32_t lx = cx * 4 + dx;
								out_solid[lx + lz * 16 + slice_off] = 1u;
							}
						}
					}
				}
			}
		}
	}
}

int32_t DensityGraph::sample_preliminary_surface(
		int32_t node_idx,
		float x,
		float z,
		int32_t min_y,
		int32_t max_y,
		ColumnCache2D *cache_in) const {
	if (node_idx < 0 || max_y < min_y || node_idx >= static_cast<int32_t>(nodes_.size())) {
		return min_y - 1;
	}
	ColumnCache2D local_cache;
	ColumnCache2D *cache = cache_in ? cache_in : &local_cache;
	cache->reset(cache_slot_count_);

	// Analytical fast path for sign-preserving wrapper(add(y_clamped_gradient, pure_2d)).
	int32_t cur = node_idx;
	while (cur >= 0 && cur < static_cast<int32_t>(nodes_.size())) {
		const OpType op = nodes_[cur].op;
		if (op == OpType::QUARTER_NEGATIVE || op == OpType::SQUEEZE) {
			cur = nodes_[cur].child[0];
		} else {
			break;
		}
	}
	if (cur >= 0 && cur < static_cast<int32_t>(nodes_.size()) && nodes_[cur].op == OpType::ADD) {
		const int32_t c0 = nodes_[cur].child[0];
		const int32_t c1 = nodes_[cur].child[1];
		int32_t grad_idx = -1;
		int32_t expr2d_idx = -1;
		if (c0 >= 0 && c1 >= 0) {
			if (nodes_[c0].op == OpType::Y_CLAMPED_GRADIENT && nodes_[c1].is_2d) {
				grad_idx = c0;
				expr2d_idx = c1;
			} else if (nodes_[c1].op == OpType::Y_CLAMPED_GRADIENT && nodes_[c0].is_2d) {
				grad_idx = c1;
				expr2d_idx = c0;
			}
		}
		if (grad_idx >= 0) {
			const DensityNode &gn = nodes_[grad_idx];
			const float from_y = gn.param[0];
			const float to_y = gn.param[1];
			const float from_v = gn.param[2];
			const float to_v = gn.param[3];
			if (to_y > from_y && from_v > to_v) {
				if (eval_at(node_idx, x, static_cast<float>(max_y), z, cache) > 0.0f) {
					return max_y;
				}
				const float h2d = eval_at(expr2d_idx, x, 0.0f, z, cache);
				if (from_v + h2d <= 0.0f) {
					return min_y - 1;
				}
				const float y_zero = from_y + (to_y - from_y) * (from_v + h2d) / (from_v - to_v);
				int32_t y_est = std::clamp(static_cast<int32_t>(std::floor(y_zero)), min_y, max_y);
				while (y_est < max_y && eval_at(node_idx, x, static_cast<float>(y_est + 1), z, cache) > 0.0f) {
					++y_est;
				}
				while (y_est >= min_y && eval_at(node_idx, x, static_cast<float>(y_est), z, cache) <= 0.0f) {
					--y_est;
				}
				return (y_est < min_y) ? (min_y - 1) : y_est;
			}
		}
	}

	constexpr int32_t STEP = 8;
	int32_t prev_y = max_y;
	float prev_d = eval_at(node_idx, x, static_cast<float>(prev_y), z, cache);
	if (prev_d > 0.0f) {
		return max_y;
	}

	for (int32_t y = max_y - STEP; y >= min_y; y -= STEP) {
		const float d = eval_at(node_idx, x, static_cast<float>(y), z, cache);
		if (d > 0.0f) {
			// Refine between [y, prev_y]
			int32_t lo = y;
			int32_t hi = prev_y;
			while (lo + 1 < hi) {
				const int32_t mid = (lo + hi) >> 1;
				if (eval_at(node_idx, x, static_cast<float>(mid), z, cache) > 0.0f) {
					lo = mid;
				} else {
					hi = mid;
				}
			}
			return lo;
		}
		prev_y = y;
		prev_d = d;
	}

	if (prev_y > min_y) {
		const float d_min = eval_at(node_idx, x, static_cast<float>(min_y), z, cache);
		if (d_min > 0.0f) {
			int32_t lo = min_y;
			int32_t hi = prev_y;
			while (lo + 1 < hi) {
				const int32_t mid = (lo + hi) >> 1;
				if (eval_at(node_idx, x, static_cast<float>(mid), z, cache) > 0.0f) {
					lo = mid;
				} else {
					hi = mid;
				}
			}
			return lo;
		}
	}

	return min_y - 1;
}

} // namespace terrain_density
