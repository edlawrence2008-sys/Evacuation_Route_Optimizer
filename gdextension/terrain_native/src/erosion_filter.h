#pragma once

#include <algorithm>
#include <cmath>
#include <cstdint>

namespace terrain_erosion {

struct ErosionParams {
	float scale = 0.022f;
	float strength = 0.095f;
	int32_t octaves = 4;
	float lacunarity = 2.0f;
	float gain = 0.48f;
	float grad_step = 4.0f;
	float slope_fade = 0.0020f;
	float ridge_rounding = 0.15f;
	float crease_rounding = 0.25f;
	float branch_strength = 0.70f;
	int32_t salt = 911;
};

struct ErosionResult {
	float height = 0.0f;
	float ridge_map = 0.5f;
};

struct PhacelleSample {
	float val = 0.0f;
	float dval_dx = 0.0f;
	float dval_dz = 0.0f;
};

namespace detail {

inline uint32_t hash2d(int32_t x, int32_t z, int32_t seed) {
	uint32_t h = static_cast<uint32_t>(x) * 374761393u +
			static_cast<uint32_t>(z) * 668265263u +
			static_cast<uint32_t>(seed) * 1442695041u;
	h = (h ^ (h >> 13)) * 1274126177u;
	h ^= (h >> 16);
	return h;
}

inline float hash_u01(uint32_t h) {
	return static_cast<float>(h & 0x00FFFFFFu) * (1.0f / 16777216.0f);
}

inline int32_t fast_floor(float x) {
	const int32_t xi = static_cast<int32_t>(x);
	return (x < static_cast<float>(xi)) ? (xi - 1) : xi;
}

inline float smoothstep(float edge0, float edge1, float x) {
	const float span = std::max(1e-6f, edge1 - edge0);
	const float t = std::clamp((x - edge0) / span, 0.0f, 1.0f);
	return t * t * (3.0f - 2.0f * t);
}

} // namespace detail

/// Deterministic 2D Phacelle noise (Runevision, 2026).
/// Evaluates a 4x4 cell kernel oriented perpendicular to downhill direction (dir_x, dir_z),
/// accumulating weighted cos/sin phase pairs and normalizing to preserve constant amplitude.
template <bool NeedDeriv = true>
inline PhacelleSample phacelle_noise(
		float px,
		float pz,
		float dir_x,
		float dir_z,
		float stripes,
		float normalization,
		int32_t seed) {
	constexpr float kTwoPi = 6.28318530718f;
	constexpr float kRadiusSq = 2.25f;
	constexpr float kInvRadiusSq = 1.0f / kRadiusSq;

	const int32_t ix0 = detail::fast_floor(px);
	const int32_t iz0 = detail::fast_floor(pz);
	const float fx = px - static_cast<float>(ix0);
	const float fz = pz - static_cast<float>(iz0);

	// Stripes run parallel to downhill flow (dir_x, dir_z), so wave oscillation is orthogonal.
	const float tx = -dir_z;
	const float tz = dir_x;
	const float k = kTwoPi * stripes;
	const float kx = k * tx;
	const float kz = k * tz;

	float sum_c = 0.0f;
	float sum_s = 0.0f;
	float dc_dx = 0.0f;
	float dc_dz = 0.0f;
	float ds_dx = 0.0f;
	float ds_dz = 0.0f;

	for (int32_t dz = -1; dz <= 2; ++dz) {
		const int32_t cz = iz0 + dz;
		for (int32_t dx = -1; dx <= 2; ++dx) {
			const int32_t cx = ix0 + dx;
			const uint32_t h0 = detail::hash2d(cx, cz, seed);
			const uint32_t h1 = h0 * 1664525u + 1013904223u;
			const uint32_t h2 = h1 * 1664525u + 1013904223u;

			const float jx = 0.15f + 0.70f * detail::hash_u01(h0);
			const float jz = 0.15f + 0.70f * detail::hash_u01(h1);
			const float ox = fx - (static_cast<float>(dx) + jx);
			const float oz = fz - (static_cast<float>(dz) + jz);
			const float r2 = ox * ox + oz * oz;
			if (r2 >= kRadiusSq) {
				continue;
			}

			const float t = 1.0f - r2 * kInvRadiusSq;
			const float t2 = t * t;
			const float w = t2 * t;

			const float phi0 = kTwoPi * detail::hash_u01(h2);
			const float phase = phi0 + k * (ox * tx + oz * tz);
			const float c = std::cos(phase);
			const float s = std::sin(phase);

			sum_c += w * c;
			sum_s += w * s;

			if constexpr (NeedDeriv) {
				const float dw_factor = -6.0f * kInvRadiusSq * t2;
				const float dw_dx = dw_factor * ox;
				const float dw_dz = dw_factor * oz;
				dc_dx += dw_dx * c - w * s * kx;
				dc_dz += dw_dz * c - w * s * kz;
				ds_dx += dw_dx * s + w * c * kx;
				ds_dz += dw_dz * s + w * c * kz;
			}
		}
	}

	const float len = std::sqrt(sum_c * sum_c + sum_s * sum_s);
	const float safe_len = std::max(len, 1e-4f);
	const float denom = std::max(1e-4f, 1.0f + normalization * (safe_len - 1.0f));
	const float inv_denom = 1.0f / denom;

	PhacelleSample out;
	out.val = std::clamp(sum_c * inv_denom, -1.0f, 1.0f);

	if constexpr (NeedDeriv) {
		if (len > 1e-4f) {
			const float inv_denom2 = inv_denom * inv_denom;
			const float dlen_dx = (sum_c * dc_dx + sum_s * ds_dx) / safe_len;
			const float dlen_dz = (sum_c * dc_dz + sum_s * ds_dz) / safe_len;
			out.dval_dx = (dc_dx * denom - sum_c * normalization * dlen_dx) * inv_denom2;
			out.dval_dz = (dc_dz * denom - sum_c * normalization * dlen_dz) * inv_denom2;
		}
	}
	return out;
}

/// Evaluates Runevision's Fast & Gorgeous Erosion Filter on a smooth macro height/density value
/// and its gradient (gx, gz). Carves branching downhill gullies and crisp ridges with stacked fading.
inline ErosionResult evaluate_erosion_filter(
		float base_h,
		float gx,
		float gz,
		float x,
		float z,
		const ErosionParams &p,
		int32_t world_seed) {
	ErosionResult out;
	out.height = base_h;
	out.ridge_map = 0.5f;

	const float land_fade = detail::smoothstep(0.015f, 0.14f, base_h);
	const float slope_mag = std::sqrt(gx * gx + gz * gz);
	const float slope_fade = detail::smoothstep(p.slope_fade * 0.25f, p.slope_fade * 2.5f, slope_mag);
	const float total_fade = land_fade * slope_fade;
	if (total_fade <= 1e-4f || p.octaves <= 0 || p.strength <= 0.0f) {
		return out;
	}

	float flow_x = gx;
	float flow_z = gz;
	float freq = std::max(1e-5f, p.scale);
	float amp = p.strength * total_fade;
	float stack_mask = 1.0f;

	float h_delta = 0.0f;
	float ridge_accum = 0.0f;
	float ridge_weight = 0.0f;

	const float crease_exp = std::max(0.1f, 1.0f + p.crease_rounding);
	const float ridge_exp = std::max(0.1f, 1.0f + p.ridge_rounding);

	for (int32_t oct = 0; oct < p.octaves; ++oct) {
		const float flen = std::sqrt(flow_x * flow_x + flow_z * flow_z);
		float dir_x = 1.0f;
		float dir_z = 0.0f;
		if (flen > 1e-6f) {
			const float inv_f = 1.0f / flen;
			dir_x = -flow_x * inv_f;
			dir_z = -flow_z * inv_f;
		}

		const int32_t oct_seed = world_seed ^ (p.salt + oct * 1013);
		// Use soft normalization (0.65) to avoid phase-singularity cliffs where cell waves cancel.
		const bool need_deriv = (oct + 1 < p.octaves);
		const PhacelleSample ps = need_deriv
				? phacelle_noise<true>(x * freq, z * freq, dir_x, dir_z, 1.0f, 0.65f, oct_seed)
				: phacelle_noise<false>(x * freq, z * freq, dir_x, dir_z, 1.0f, 0.65f, oct_seed);

		const float v01 = std::clamp(0.5f * (ps.val + 1.0f), 0.0f, 1.0f);
		const float crease_v = std::pow(v01, crease_exp);
		const float shaped_v01 = 1.0f - std::pow(std::clamp(1.0f - crease_v, 0.0f, 1.0f), ridge_exp);
		const float shaped = shaped_v01 - 0.5f;

		const float w_oct = amp * stack_mask;
		h_delta += shaped * w_oct;
		ridge_accum += shaped_v01 * w_oct;
		ridge_weight += w_oct;

		if (need_deriv) {
			// Feed analytical wave gradient into running slope so smaller octaves branch into macro gullies.
			const float branch_k = p.branch_strength * w_oct * freq;
			flow_x += branch_k * ps.dval_dx;
			flow_z += branch_k * ps.dval_dz;

			// Stacked fading: macro gully troughs attenuate finer octaves so major valleys stay coherent.
			stack_mask *= (0.35f + 0.65f * shaped_v01);
			freq *= p.lacunarity;
			amp *= p.gain;
		}
	}

	out.height = base_h + h_delta;
	if (ridge_weight > 1e-6f) {
		out.ridge_map = std::clamp(ridge_accum / ridge_weight, 0.0f, 1.0f);
	}
	return out;
}

} // namespace terrain_erosion
