#include "surface_rules.h"

#include <godot_cpp/variant/char_string.hpp>

#include <algorithm>
#include <cmath>
#include <limits>
#include <string>

using namespace godot;

namespace terrain_surface {

namespace {

inline std::string to_std(const String &s) {
	const CharString cs = s.utf8();
	return std::string(cs.get_data() ? cs.get_data() : "");
}

inline String normalize_tag(const String &tag) {
	return tag.begins_with("#") ? tag.substr(1) : tag;
}

ParamRange parse_range(const Variant &v) {
	ParamRange r;
	if (v.get_type() == Variant::ARRAY) {
		const Array arr = v;
		if (arr.size() >= 2) {
			r.min = static_cast<float>(double(arr[0]));
			r.max = static_cast<float>(double(arr[1]));
			if (r.min > r.max) std::swap(r.min, r.max);
			return r;
		} else if (arr.size() == 1) {
			r.min = r.max = static_cast<float>(double(arr[0]));
			return r;
		}
	} else if (v.get_type() == Variant::FLOAT || v.get_type() == Variant::INT) {
		r.min = r.max = static_cast<float>(double(v));
		return r;
	}
	return r;
}

} // namespace

void BiomeTable::clear() {
	biomes_.clear();
	name_lookup_.clear();
	tag_bit_lookup_.clear();
}

int32_t BiomeTable::find_biome(const String &name) const {
	const auto it = name_lookup_.find(to_std(name));
	return (it == name_lookup_.end()) ? -1 : it->second;
}

uint64_t BiomeTable::find_tag_bit(const String &tag) const {
	const auto it = tag_bit_lookup_.find(to_std(normalize_tag(tag)));
	return (it == tag_bit_lookup_.end()) ? 0ULL : it->second;
}

bool BiomeTable::compile(const Array &biomes_arr, const Dictionary &tag_bits, String &out_error) {
	clear();

	const Array tkeys = tag_bits.keys();
	for (int32_t i = 0; i < tkeys.size(); ++i) {
		const String tk = normalize_tag(String(tkeys[i]));
		const uint64_t bit_idx = static_cast<uint64_t>(int64_t(tag_bits[tkeys[i]]));
		if (bit_idx < 64ULL) {
			tag_bit_lookup_[to_std(tk)] = (1ULL << bit_idx);
		}
	}

	if (biomes_arr.is_empty()) {
		out_error = "BiomeTable: biomes array is empty";
		return false;
	}

	biomes_.reserve(biomes_arr.size());
	for (int32_t i = 0; i < biomes_arr.size(); ++i) {
		const Dictionary bd = biomes_arr[i];
		BiomeDef def;
		def.id = static_cast<int32_t>(int64_t(bd.get("id", i)));
		def.name = String(bd.get("name", String("biome_") + String::num_int64(i)));
		def.tag_mask = static_cast<uint64_t>(int64_t(bd.get("tag_mask", 0)));
		def.default_surface_packed = static_cast<int32_t>(int64_t(bd.get("default_surface_packed", -1)));
		def.default_subsurface_packed = static_cast<int32_t>(int64_t(bd.get("default_subsurface_packed", -1)));

		const Dictionary climate = bd.get("climate", Dictionary());
		def.temperature = parse_range(climate.get("temperature", Array::make(-1.0, 1.0)));
		def.humidity = parse_range(climate.get("humidity", Array::make(-1.0, 1.0)));
		def.continentalness = parse_range(climate.get("continentalness", Array::make(-1.0, 1.0)));
		def.erosion = parse_range(climate.get("erosion", Array::make(-1.0, 1.0)));
		def.ridges = parse_range(climate.get("ridges", Array::make(-1.0, 1.0)));
		def.depth = parse_range(climate.get("depth", Array::make(-1.0, 1.0)));
		def.offset = static_cast<float>(double(climate.get("offset", 0.0)));

		const int32_t idx = static_cast<int32_t>(biomes_.size());
		name_lookup_[to_std(def.name)] = idx;
		biomes_.push_back(std::move(def));
	}

	return true;
}

int32_t BiomeTable::sample(float temp, float hum, float cont, float ero, float ridge, float depth) const {
	if (biomes_.empty()) return 0;
	int32_t best_idx = 0;
	float best_dist = std::numeric_limits<float>::infinity();

	for (size_t i = 0; i < biomes_.size(); ++i) {
		const BiomeDef &b = biomes_[i];
		const float d = b.temperature.dist_sq(temp)
				+ b.humidity.dist_sq(hum)
				+ b.continentalness.dist_sq(cont)
				+ b.erosion.dist_sq(ero)
				+ b.ridges.dist_sq(ridge)
				+ b.depth.dist_sq(depth)
				+ b.offset * b.offset;
		if (d < best_dist) {
			best_dist = d;
			best_idx = static_cast<int32_t>(i);
			if (d == 0.0f) {
				break;
			}
		}
	}
	return best_idx;
}

void SurfaceRuleEngine::clear() {
	root_idx_ = -1;
	deep_fast_depth_ = -1;
	deep_fast_packed_ = -1;
	conds_.clear();
	rules_.clear();
}

int32_t SurfaceRuleEngine::cond_max_stone_depth_above(int32_t cond_idx) const {
	if (cond_idx < 0 || cond_idx >= static_cast<int32_t>(conds_.size())) {
		return -1;
	}
	const CondNode &c = conds_[cond_idx];
	switch (c.op) {
		case CondOp::STONE_DEPTH_ABOVE:
			return c.int_param[1];
		case CondOp::ALL_OF: {
			int32_t best = -1;
			for (int32_t child : c.children) {
				const int32_t d = cond_max_stone_depth_above(child);
				if (d >= 0) {
					best = (best < 0) ? d : std::min(best, d);
				}
			}
			return best;
		}
		case CondOp::ANY_OF: {
			if (c.children.empty()) return -1;
			int32_t worst = 0;
			for (int32_t child : c.children) {
				const int32_t d = cond_max_stone_depth_above(child);
				if (d < 0) return -1;
				worst = std::max(worst, d);
			}
			return worst;
		}
		default:
			return -1;
	}
}

bool SurfaceRuleEngine::compile(
		const Variant &root_rule,
		const terrain_density::DensityGraph &graph,
		const BiomeTable &biomes,
		String &out_error) {
	clear();
	if (root_rule.get_type() == Variant::NIL) {
		out_error = "SurfaceRuleEngine: root rule is null";
		return false;
	}
	root_idx_ = compile_rule(root_rule, graph, biomes, out_error);
	if (root_idx_ < 0) {
		clear();
		return false;
	}

	// Precompute deep-underground fallback fast path when all conditional rules
	// are gated by stone_depth_above <= deep_fast_depth_.
	const RuleNode &root = rules_[root_idx_];
	if (root.op == RuleOp::SEQUENCE && !root.sequence.empty()) {
		const RuleNode &last = rules_[root.sequence.back()];
		if (last.op == RuleOp::BLOCK && last.packed_cell >= 0) {
			int32_t max_d = 0;
			bool all_bounded = true;
			for (size_t i = 0; i + 1 < root.sequence.size(); ++i) {
				const RuleNode &r = rules_[root.sequence[i]];
				if (r.op != RuleOp::TEST) {
					all_bounded = false;
					break;
				}
				const int32_t d = cond_max_stone_depth_above(r.cond_idx);
				if (d < 0) {
					all_bounded = false;
					break;
				}
				max_d = std::max(max_d, d);
			}
			if (all_bounded) {
				deep_fast_depth_ = max_d;
				deep_fast_packed_ = last.packed_cell;
			}
		}
	}
	return true;
}

int32_t SurfaceRuleEngine::compile_cond(
		const Variant &v,
		const terrain_density::DensityGraph &graph,
		const BiomeTable &biomes,
		String &out_error) {
	if (v.get_type() != Variant::DICTIONARY) {
		out_error = "Surface condition must be a dictionary";
		return -1;
	}
	const Dictionary d = v;
	const String type = String(d.get("type", "true"));
	CondNode c;

	if (type == "true") {
		c.op = CondOp::TRUE_COND;
	} else if (type == "all_of" || type == "any_of") {
		c.op = (type == "all_of") ? CondOp::ALL_OF : CondOp::ANY_OF;
		const Array arr = d.get("conditions", Array());
		for (int32_t i = 0; i < arr.size(); ++i) {
			const int32_t ci = compile_cond(arr[i], graph, biomes, out_error);
			if (ci < 0) return -1;
			c.children.push_back(ci);
		}
	} else if (type == "not") {
		c.op = CondOp::NOT;
		const int32_t ci = compile_cond(d.get("condition", Variant()), graph, biomes, out_error);
		if (ci < 0) return -1;
		c.children.push_back(ci);
	} else if (type == "is_biome") {
		c.op = CondOp::IS_BIOME;
		const Array arr = d.get("biomes", Array());
		for (int32_t i = 0; i < arr.size(); ++i) {
			const String bn = String(arr[i]);
			const int32_t bid = biomes.find_biome(bn);
			if (bid >= 0) {
				c.biome_ids.push_back(biomes.get(bid).id);
			}
		}
	} else if (type == "has_biome_tag") {
		c.op = CondOp::HAS_BIOME_TAG;
		c.tag_mask = biomes.find_tag_bit(String(d.get("tag", "")));
	} else if (type == "y_above") {
		c.op = CondOp::Y_ABOVE;
		c.int_param[0] = static_cast<int32_t>(int64_t(d.get("anchor_y", 0)));
		c.float_param[0] = static_cast<float>(double(d.get("surface_depth_multiplier", 0.0)));
		const String nname = String(d.get("noise", ""));
		if (!nname.is_empty()) {
			c.ref_idx = graph.find_noise(nname);
		}
		c.float_param[1] = static_cast<float>(double(d.get("noise_scale", 0.0)));
	} else if (type == "y_below") {
		c.op = CondOp::Y_BELOW;
		c.int_param[0] = static_cast<int32_t>(int64_t(d.get("anchor_y", 0)));
	} else if (type == "stone_depth_above") {
		c.op = CondOp::STONE_DEPTH_ABOVE;
		c.int_param[0] = static_cast<int32_t>(int64_t(d.get("min", 1)));
		c.int_param[1] = static_cast<int32_t>(int64_t(d.get("max", 1)));
	} else if (type == "stone_depth_below") {
		c.op = CondOp::STONE_DEPTH_BELOW;
		c.int_param[0] = static_cast<int32_t>(int64_t(d.get("min", 1)));
		c.int_param[1] = static_cast<int32_t>(int64_t(d.get("max", 1)));
	} else if (type == "slope_at_least") {
		c.op = CondOp::SLOPE_AT_LEAST;
		c.int_param[0] = static_cast<int32_t>(int64_t(d.get("min_delta", 3)));
	} else if (type == "noise_threshold") {
		c.op = CondOp::NOISE_THRESHOLD;
		const String nname = String(d.get("noise", ""));
		c.ref_idx = graph.find_noise(nname);
		if (c.ref_idx < 0) {
			out_error = String("Surface condition unknown noise: ") + nname;
			return -1;
		}
		c.float_param[0] = static_cast<float>(double(d.get("min", -1.0)));
		c.float_param[1] = static_cast<float>(double(d.get("max", 1.0)));
	} else if (type == "density_threshold") {
		c.op = CondOp::DENSITY_THRESHOLD;
		const String fname = String(d.get("density", ""));
		c.ref_idx = graph.find_function(fname);
		if (c.ref_idx < 0) {
			out_error = String("Surface condition unknown density: ") + fname;
			return -1;
		}
		c.float_param[0] = static_cast<float>(double(d.get("min", -1.0)));
		c.float_param[1] = static_cast<float>(double(d.get("max", 1.0)));
	} else if (type == "above_water_level") {
		c.op = CondOp::ABOVE_WATER_LEVEL;
		c.int_param[0] = static_cast<int32_t>(int64_t(d.get("offset", 0)));
	} else {
		out_error = String("Unknown surface condition type: ") + type;
		return -1;
	}

	const int32_t idx = static_cast<int32_t>(conds_.size());
	conds_.push_back(std::move(c));
	return idx;
}

int32_t SurfaceRuleEngine::compile_rule(
		const Variant &v,
		const terrain_density::DensityGraph &graph,
		const BiomeTable &biomes,
		String &out_error) {
	if (v.get_type() != Variant::DICTIONARY) {
		out_error = "Surface rule must be a dictionary";
		return -1;
	}
	const Dictionary d = v;
	const String type = String(d.get("type", ""));
	RuleNode r;

	if (type == "block") {
		r.op = RuleOp::BLOCK;
		r.packed_cell = static_cast<int32_t>(int64_t(d.get("packed_cell", -1)));
	} else if (type == "sequence") {
		r.op = RuleOp::SEQUENCE;
		const Array arr = d.get("sequence", Array());
		for (int32_t i = 0; i < arr.size(); ++i) {
			const int32_t ri = compile_rule(arr[i], graph, biomes, out_error);
			if (ri < 0) return -1;
			r.sequence.push_back(ri);
		}
	} else if (type == "condition" || type == "test") {
		r.op = RuleOp::TEST;
		r.cond_idx = compile_cond(d.get("if_true", d.get("condition", Variant())), graph, biomes, out_error);
		if (r.cond_idx < 0) return -1;
		r.then_rule = compile_rule(d.get("then_run", Variant()), graph, biomes, out_error);
		if (r.then_rule < 0) return -1;
	} else if (type == "bandlands") {
		r.op = RuleOp::BANDLANDS;
		const Array bands_arr = d.get("packed_bands", Array());
		if (bands_arr.is_empty()) {
			out_error = "Bandlands rule requires non-empty packed_bands";
			return -1;
		}
		for (int32_t i = 0; i < bands_arr.size(); ++i) {
			r.bands.push_back(static_cast<int32_t>(int64_t(bands_arr[i])));
		}
		const String nname = String(d.get("noise", ""));
		if (!nname.is_empty()) {
			r.noise_idx = graph.find_noise(nname);
		}
		r.noise_scale = static_cast<float>(double(d.get("noise_scale", 3.0)));
	} else {
		out_error = String("Unknown surface rule type: ") + type;
		return -1;
	}

	const int32_t idx = static_cast<int32_t>(rules_.size());
	rules_.push_back(std::move(r));
	return idx;
}

bool SurfaceRuleEngine::eval_cond(int32_t cond_idx, const SurfaceEvalContext &ctx, const terrain_density::DensityGraph &graph) const {
	const CondNode &c = conds_[cond_idx];
	switch (c.op) {
		case CondOp::TRUE_COND:
			return true;
		case CondOp::ALL_OF:
			for (int32_t child : c.children) {
				if (!eval_cond(child, ctx, graph)) return false;
			}
			return true;
		case CondOp::ANY_OF:
			for (int32_t child : c.children) {
				if (eval_cond(child, ctx, graph)) return true;
			}
			return false;
		case CondOp::NOT:
			return !eval_cond(c.children[0], ctx, graph);
		case CondOp::IS_BIOME:
			for (int32_t bid : c.biome_ids) {
				if (ctx.biome_id == bid) return true;
			}
			return false;
		case CondOp::HAS_BIOME_TAG:
			return (ctx.biome_tag_mask & c.tag_mask) != 0ULL;
		case CondOp::Y_ABOVE: {
			float jitter_y = static_cast<float>(c.int_param[0])
					+ c.float_param[0] * static_cast<float>(ctx.stone_depth_above);
			if (c.ref_idx >= 0 && c.float_param[1] != 0.0f) {
				jitter_y += graph.eval_noise_2d(c.ref_idx, static_cast<float>(ctx.x), static_cast<float>(ctx.z)) * c.float_param[1];
			}
			return static_cast<float>(ctx.y) >= jitter_y;
		}
		case CondOp::Y_BELOW:
			return ctx.y <= c.int_param[0];
		case CondOp::STONE_DEPTH_ABOVE:
			return ctx.stone_depth_above >= c.int_param[0] && ctx.stone_depth_above <= c.int_param[1];
		case CondOp::STONE_DEPTH_BELOW:
			return ctx.stone_depth_below >= c.int_param[0] && ctx.stone_depth_below <= c.int_param[1];
		case CondOp::SLOPE_AT_LEAST:
			return ctx.slope_delta >= c.int_param[0];
		case CondOp::NOISE_THRESHOLD: {
			const float v = graph.eval_noise_2d(c.ref_idx, static_cast<float>(ctx.x), static_cast<float>(ctx.z));
			return v >= c.float_param[0] && v <= c.float_param[1];
		}
		case CondOp::DENSITY_THRESHOLD: {
			const float v = graph.eval_at(c.ref_idx, static_cast<float>(ctx.x), static_cast<float>(ctx.y), static_cast<float>(ctx.z), ctx.cache);
			return v >= c.float_param[0] && v <= c.float_param[1];
		}
		case CondOp::ABOVE_WATER_LEVEL:
			return ctx.y >= (ctx.water_level + c.int_param[0]);
	}
	return false;
}

int32_t SurfaceRuleEngine::eval_rule(int32_t rule_idx, const SurfaceEvalContext &ctx, const terrain_density::DensityGraph &graph) const {
	const RuleNode &r = rules_[rule_idx];
	switch (r.op) {
		case RuleOp::BLOCK:
			return r.packed_cell;
		case RuleOp::SEQUENCE:
			for (int32_t child : r.sequence) {
				const int32_t res = eval_rule(child, ctx, graph);
				if (res >= 0) return res;
			}
			return -1;
		case RuleOp::TEST:
			if (eval_cond(r.cond_idx, ctx, graph)) {
				return eval_rule(r.then_rule, ctx, graph);
			}
			return -1;
		case RuleOp::BANDLANDS: {
			if (r.bands.empty()) return -1;
			int32_t offset = 0;
			if (r.noise_idx >= 0) {
				const float n = graph.eval_noise_2d(r.noise_idx, static_cast<float>(ctx.x), static_cast<float>(ctx.z));
				offset = static_cast<int32_t>(std::round(n * r.noise_scale));
			}
			const int32_t n_bands = static_cast<int32_t>(r.bands.size());
			int32_t idx = (ctx.y + offset) % n_bands;
			if (idx < 0) idx += n_bands;
			return r.bands[idx];
		}
	}
	return -1;
}

int32_t SurfaceRuleEngine::evaluate(const SurfaceEvalContext &ctx, const terrain_density::DensityGraph &graph) const {
	if (root_idx_ < 0) return -1;
	return eval_rule(root_idx_, ctx, graph);
}

} // namespace terrain_surface
