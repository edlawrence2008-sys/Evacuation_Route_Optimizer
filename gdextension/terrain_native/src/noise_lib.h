#pragma once

#include <algorithm>
#include <cmath>
#include <cstdint>

namespace terrain_noise {

enum class NoiseType : int32_t {
	PERLIN = 0,
	SIMPLEX = 1,
	CELLULAR = 2,
};

enum class FractalType : int32_t {
	NONE = 0,
	FBM = 1,
	RIDGED = 2,
	PINGPONG = 3,
};

enum class CellularDistance : int32_t {
	EUCLIDEAN = 0,
	MANHATTAN = 1,
	HYBRID = 2,
};

enum class CellularReturn : int32_t {
	CELL_VALUE = 0,
	DISTANCE_1 = 1,
	DISTANCE_2_SUB_1 = 2,
};

inline uint32_t mix_hash(uint32_t h) {
	h ^= h >> 16;
	h *= 0x7feb352du;
	h ^= h >> 15;
	h *= 0x846ca68bu;
	h ^= h >> 16;
	return h;
}

inline uint32_t hash_2d(int32_t seed, int32_t x, int32_t z, int32_t salt = 0) {
	uint32_t h = static_cast<uint32_t>(seed) ^ (static_cast<uint32_t>(salt) * 0x9e3779b9u);
	h ^= static_cast<uint32_t>(x) * 374761393u;
	h ^= static_cast<uint32_t>(z) * 668265263u;
	return mix_hash(h);
}

inline uint32_t hash_3d(int32_t seed, int32_t x, int32_t y, int32_t z, int32_t salt = 0) {
	uint32_t h = static_cast<uint32_t>(seed) ^ (static_cast<uint32_t>(salt) * 0x9e3779b9u);
	h ^= static_cast<uint32_t>(x) * 374761393u;
	h ^= static_cast<uint32_t>(y) * 1442695041u;
	h ^= static_cast<uint32_t>(z) * 668265263u;
	return mix_hash(h);
}

inline int32_t fast_floor(float v) {
	const int32_t i = static_cast<int32_t>(v);
	return (v < static_cast<float>(i)) ? (i - 1) : i;
}

inline float quintic(float t) {
	return t * t * t * (t * (t * 6.0f - 15.0f) + 10.0f);
}

inline float lerpf(float a, float b, float t) {
	return a + (b - a) * t;
}

inline float grad_2d(uint32_t h, float dx, float dy) {
	switch (h & 7u) {
		case 0: return dx + dy;
		case 1: return -dx + dy;
		case 2: return dx - dy;
		case 3: return -dx - dy;
		case 4: return dx * 1.41421356f;
		case 5: return -dx * 1.41421356f;
		case 6: return dy * 1.41421356f;
		default: return -dy * 1.41421356f;
	}
}

inline float grad_3d(uint32_t h, float dx, float dy, float dz) {
	const uint32_t g = h & 15u;
	const float u = (g < 8u) ? dx : dy;
	const float v = (g < 4u) ? dy : ((g == 12u || g == 14u) ? dx : dz);
	return (((g & 1u) == 0u) ? u : -u) + (((g & 2u) == 0u) ? v : -v);
}

inline float perlin_2d(int32_t seed, float x, float z, int32_t salt = 0) {
	const int32_t x0 = fast_floor(x);
	const int32_t z0 = fast_floor(z);
	const int32_t x1 = x0 + 1;
	const int32_t z1 = z0 + 1;

	const float fx = x - static_cast<float>(x0);
	const float fz = z - static_cast<float>(z0);
	const float u = quintic(fx);
	const float v = quintic(fz);

	const float n00 = grad_2d(hash_2d(seed, x0, z0, salt), fx, fz);
	const float n10 = grad_2d(hash_2d(seed, x1, z0, salt), fx - 1.0f, fz);
	const float n01 = grad_2d(hash_2d(seed, x0, z1, salt), fx, fz - 1.0f);
	const float n11 = grad_2d(hash_2d(seed, x1, z1, salt), fx - 1.0f, fz - 1.0f);

	const float nx0 = lerpf(n00, n10, u);
	const float nx1 = lerpf(n01, n11, u);
	return std::clamp(lerpf(nx0, nx1, v) * 0.70710678f, -1.0f, 1.0f);
}

inline float perlin_3d(int32_t seed, float x, float y, float z, int32_t salt = 0) {
	const int32_t x0 = fast_floor(x);
	const int32_t y0 = fast_floor(y);
	const int32_t z0 = fast_floor(z);
	const int32_t x1 = x0 + 1;
	const int32_t y1 = y0 + 1;
	const int32_t z1 = z0 + 1;

	const float fx = x - static_cast<float>(x0);
	const float fy = y - static_cast<float>(y0);
	const float fz = z - static_cast<float>(z0);
	const float u = quintic(fx);
	const float v = quintic(fy);
	const float w = quintic(fz);

	const float n000 = grad_3d(hash_3d(seed, x0, y0, z0, salt), fx, fy, fz);
	const float n100 = grad_3d(hash_3d(seed, x1, y0, z0, salt), fx - 1.0f, fy, fz);
	const float n010 = grad_3d(hash_3d(seed, x0, y1, z0, salt), fx, fy - 1.0f, fz);
	const float n110 = grad_3d(hash_3d(seed, x1, y1, z0, salt), fx - 1.0f, fy - 1.0f, fz);
	const float n001 = grad_3d(hash_3d(seed, x0, y0, z1, salt), fx, fy, fz - 1.0f);
	const float n101 = grad_3d(hash_3d(seed, x1, y0, z1, salt), fx - 1.0f, fy, fz - 1.0f);
	const float n011 = grad_3d(hash_3d(seed, x0, y1, z1, salt), fx, fy - 1.0f, fz - 1.0f);
	const float n111 = grad_3d(hash_3d(seed, x1, y1, z1, salt), fx - 1.0f, fy - 1.0f, fz - 1.0f);

	const float nx00 = lerpf(n000, n100, u);
	const float nx10 = lerpf(n010, n110, u);
	const float nx01 = lerpf(n001, n101, u);
	const float nx11 = lerpf(n011, n111, u);

	const float nxy0 = lerpf(nx00, nx10, v);
	const float nxy1 = lerpf(nx01, nx11, v);
	return std::clamp(lerpf(nxy0, nxy1, w) * 0.9649214f, -1.0f, 1.0f);
}

inline float simplex_2d(int32_t seed, float x, float z, int32_t salt = 0) {
	constexpr float F2 = 0.3660254037844386f; // 0.5 * (sqrt(3) - 1)
	constexpr float G2 = 0.21132486540518713f; // (3 - sqrt(3)) / 6

	const float s = (x + z) * F2;
	const int32_t i = fast_floor(x + s);
	const int32_t j = fast_floor(z + s);

	const float t = static_cast<float>(i + j) * G2;
	const float x0 = x - (static_cast<float>(i) - t);
	const float z0 = z - (static_cast<float>(j) - t);

	const int32_t i1 = (x0 > z0) ? 1 : 0;
	const int32_t j1 = (x0 > z0) ? 0 : 1;

	const float x1 = x0 - static_cast<float>(i1) + G2;
	const float z1 = z0 - static_cast<float>(j1) + G2;
	const float x2 = x0 - 1.0f + 2.0f * G2;
	const float z2 = z0 - 1.0f + 2.0f * G2;

	float n0 = 0.0f;
	float n1 = 0.0f;
	float n2 = 0.0f;

	float t0 = 0.5f - x0 * x0 - z0 * z0;
	if (t0 > 0.0f) {
		t0 *= t0;
		n0 = t0 * t0 * grad_2d(hash_2d(seed, i, j, salt), x0, z0);
	}

	float t1 = 0.5f - x1 * x1 - z1 * z1;
	if (t1 > 0.0f) {
		t1 *= t1;
		n1 = t1 * t1 * grad_2d(hash_2d(seed, i + i1, j + j1, salt), x1, z1);
	}

	float t2 = 0.5f - x2 * x2 - z2 * z2;
	if (t2 > 0.0f) {
		t2 *= t2;
		n2 = t2 * t2 * grad_2d(hash_2d(seed, i + 1, j + 1, salt), x2, z2);
	}

	return std::clamp(70.0f * (n0 + n1 + n2), -1.0f, 1.0f);
}

inline float simplex_3d(int32_t seed, float x, float y, float z, int32_t salt = 0) {
	constexpr float F3 = 1.0f / 3.0f;
	constexpr float G3 = 1.0f / 6.0f;

	const float s = (x + y + z) * F3;
	const int32_t i = fast_floor(x + s);
	const int32_t j = fast_floor(y + s);
	const int32_t k = fast_floor(z + s);

	const float t = static_cast<float>(i + j + k) * G3;
	const float x0 = x - (static_cast<float>(i) - t);
	const float y0 = y - (static_cast<float>(j) - t);
	const float z0 = z - (static_cast<float>(k) - t);

	int32_t i1, j1, k1;
	int32_t i2, j2, k2;
	if (x0 >= y0) {
		if (y0 >= z0) {
			i1 = 1; j1 = 0; k1 = 0; i2 = 1; j2 = 1; k2 = 0;
		} else if (x0 >= z0) {
			i1 = 1; j1 = 0; k1 = 0; i2 = 1; j2 = 0; k2 = 1;
		} else {
			i1 = 0; j1 = 0; k1 = 1; i2 = 1; j2 = 0; k2 = 1;
		}
	} else {
		if (y0 < z0) {
			i1 = 0; j1 = 0; k1 = 1; i2 = 0; j2 = 1; k2 = 1;
		} else if (x0 < z0) {
			i1 = 0; j1 = 1; k1 = 0; i2 = 0; j2 = 1; k2 = 1;
		} else {
			i1 = 0; j1 = 1; k1 = 0; i2 = 1; j2 = 1; k2 = 0;
		}
	}

	const float x1 = x0 - static_cast<float>(i1) + G3;
	const float y1 = y0 - static_cast<float>(j1) + G3;
	const float z1 = z0 - static_cast<float>(k1) + G3;
	const float x2 = x0 - static_cast<float>(i2) + 2.0f * G3;
	const float y2 = y0 - static_cast<float>(j2) + 2.0f * G3;
	const float z2 = z0 - static_cast<float>(k2) + 2.0f * G3;
	const float x3 = x0 - 1.0f + 3.0f * G3;
	const float y3 = y0 - 1.0f + 3.0f * G3;
	const float z3 = z0 - 1.0f + 3.0f * G3;

	float n0 = 0.0f, n1 = 0.0f, n2 = 0.0f, n3 = 0.0f;

	float t0 = 0.6f - x0 * x0 - y0 * y0 - z0 * z0;
	if (t0 > 0.0f) {
		t0 *= t0;
		n0 = t0 * t0 * grad_3d(hash_3d(seed, i, j, k, salt), x0, y0, z0);
	}
	float t1 = 0.6f - x1 * x1 - y1 * y1 - z1 * z1;
	if (t1 > 0.0f) {
		t1 *= t1;
		n1 = t1 * t1 * grad_3d(hash_3d(seed, i + i1, j + j1, k + k1, salt), x1, y1, z1);
	}
	float t2 = 0.6f - x2 * x2 - y2 * y2 - z2 * z2;
	if (t2 > 0.0f) {
		t2 *= t2;
		n2 = t2 * t2 * grad_3d(hash_3d(seed, i + i2, j + j2, k + k2, salt), x2, y2, z2);
	}
	float t3 = 0.6f - x3 * x3 - y3 * y3 - z3 * z3;
	if (t3 > 0.0f) {
		t3 *= t3;
		n3 = t3 * t3 * grad_3d(hash_3d(seed, i + 1, j + 1, k + 1, salt), x3, y3, z3);
	}

	return std::clamp(32.0f * (n0 + n1 + n2 + n3), -1.0f, 1.0f);
}

inline float cellular_2d(
		int32_t seed,
		float x,
		float z,
		float jitter,
		CellularDistance dist_fn,
		CellularReturn ret_type,
		int32_t salt = 0) {
	const int32_t xr = fast_floor(x + 0.5f);
	const int32_t zr = fast_floor(z + 0.5f);
	const float j = std::clamp(jitter, 0.0f, 1.0f) * 0.43701595f;

	float dist1 = 1e9f;
	float dist2 = 1e9f;
	uint32_t closest_hash = 0u;

	for (int32_t dz = -1; dz <= 1; ++dz) {
		const int32_t cz = zr + dz;
		for (int32_t dx = -1; dx <= 1; ++dx) {
			const int32_t cx = xr + dx;
			const uint32_t h = hash_2d(seed, cx, cz, salt);
			const float rx = (static_cast<float>(h & 0xFFFFu) / 32767.5f) - 1.0f;
			const float rz = (static_cast<float>((h >> 16) & 0xFFFFu) / 32767.5f) - 1.0f;
			const float vx = static_cast<float>(cx) + rx * j - x;
			const float vz = static_cast<float>(cz) + rz * j - z;

			float d = 0.0f;
			switch (dist_fn) {
				case CellularDistance::MANHATTAN:
					d = std::abs(vx) + std::abs(vz);
					break;
				case CellularDistance::HYBRID:
					d = (std::abs(vx) + std::abs(vz)) + (vx * vx + vz * vz);
					break;
				case CellularDistance::EUCLIDEAN:
				default:
					d = vx * vx + vz * vz;
					break;
			}

			if (d < dist1) {
				dist2 = dist1;
				dist1 = d;
				closest_hash = h;
			} else if (d < dist2) {
				dist2 = d;
			}
		}
	}

	if (ret_type == CellularReturn::CELL_VALUE) {
		return (static_cast<float>(closest_hash & 0xFFFFu) / 32767.5f) - 1.0f;
	}

	if (dist_fn == CellularDistance::EUCLIDEAN) {
		dist1 = std::sqrt(dist1);
		dist2 = std::sqrt(dist2);
	}

	switch (ret_type) {
		case CellularReturn::DISTANCE_2_SUB_1:
			return std::clamp((dist2 - dist1) * 2.0f - 1.0f, -1.0f, 1.0f);
		case CellularReturn::DISTANCE_1:
		default:
			return std::clamp(dist1 * 2.0f - 1.0f, -1.0f, 1.0f);
	}
}

inline float cellular_3d(
		int32_t seed,
		float x,
		float y,
		float z,
		float jitter,
		CellularDistance dist_fn,
		CellularReturn ret_type,
		int32_t salt = 0) {
	const int32_t xr = fast_floor(x + 0.5f);
	const int32_t yr = fast_floor(y + 0.5f);
	const int32_t zr = fast_floor(z + 0.5f);
	const float j = std::clamp(jitter, 0.0f, 1.0f) * 0.39614353f;

	float dist1 = 1e9f;
	float dist2 = 1e9f;
	uint32_t closest_hash = 0u;

	for (int32_t dz = -1; dz <= 1; ++dz) {
		const int32_t cz = zr + dz;
		for (int32_t dy = -1; dy <= 1; ++dy) {
			const int32_t cy = yr + dy;
			for (int32_t dx = -1; dx <= 1; ++dx) {
				const int32_t cx = xr + dx;
				const uint32_t h = hash_3d(seed, cx, cy, cz, salt);
				const float rx = (static_cast<float>(h & 0x3FFu) / 511.5f) - 1.0f;
				const float ry = (static_cast<float>((h >> 10) & 0x3FFu) / 511.5f) - 1.0f;
				const float rz = (static_cast<float>((h >> 20) & 0x3FFu) / 511.5f) - 1.0f;
				const float vx = static_cast<float>(cx) + rx * j - x;
				const float vy = static_cast<float>(cy) + ry * j - y;
				const float vz = static_cast<float>(cz) + rz * j - z;

				float d = 0.0f;
				switch (dist_fn) {
					case CellularDistance::MANHATTAN:
						d = std::abs(vx) + std::abs(vy) + std::abs(vz);
						break;
					case CellularDistance::HYBRID:
						d = (std::abs(vx) + std::abs(vy) + std::abs(vz)) + (vx * vx + vy * vy + vz * vz);
						break;
					case CellularDistance::EUCLIDEAN:
					default:
						d = vx * vx + vy * vy + vz * vz;
						break;
				}

				if (d < dist1) {
					dist2 = dist1;
					dist1 = d;
					closest_hash = h;
				} else if (d < dist2) {
					dist2 = d;
				}
			}
		}
	}

	if (ret_type == CellularReturn::CELL_VALUE) {
		return (static_cast<float>(closest_hash & 0xFFFFu) / 32767.5f) - 1.0f;
	}

	if (dist_fn == CellularDistance::EUCLIDEAN) {
		dist1 = std::sqrt(dist1);
		dist2 = std::sqrt(dist2);
	}

	switch (ret_type) {
		case CellularReturn::DISTANCE_2_SUB_1:
			return std::clamp((dist2 - dist1) * 2.0f - 1.0f, -1.0f, 1.0f);
		case CellularReturn::DISTANCE_1:
		default:
			return std::clamp(dist1 * 2.0f - 1.0f, -1.0f, 1.0f);
	}
}

struct NoiseConfig {
	NoiseType noise_type = NoiseType::SIMPLEX;
	FractalType fractal_type = FractalType::FBM;
	CellularDistance cellular_distance = CellularDistance::EUCLIDEAN;
	CellularReturn cellular_return = CellularReturn::DISTANCE_1;
	float frequency = 0.01f;
	int32_t octaves = 1;
	float lacunarity = 2.0f;
	float gain = 0.5f;
	float weighted_strength = 0.0f;
	float jitter = 1.0f;
	int32_t salt = 0;

	inline float single_2d(int32_t seed, float x, float z, int32_t oct_salt) const {
		switch (noise_type) {
			case NoiseType::PERLIN:
				return perlin_2d(seed, x, z, oct_salt);
			case NoiseType::CELLULAR:
				return cellular_2d(seed, x, z, jitter, cellular_distance, cellular_return, oct_salt);
			case NoiseType::SIMPLEX:
			default:
				return simplex_2d(seed, x, z, oct_salt);
		}
	}

	inline float single_3d(int32_t seed, float x, float y, float z, int32_t oct_salt) const {
		switch (noise_type) {
			case NoiseType::PERLIN:
				return perlin_3d(seed, x, y, z, oct_salt);
			case NoiseType::CELLULAR:
				return cellular_3d(seed, x, y, z, jitter, cellular_distance, cellular_return, oct_salt);
			case NoiseType::SIMPLEX:
			default:
				return simplex_3d(seed, x, y, z, oct_salt);
		}
	}

	inline float sample_2d(int32_t seed, float x, float z) const {
		const float sx = x * frequency;
		const float sz = z * frequency;
		if (fractal_type == FractalType::NONE || octaves <= 1) {
			return single_2d(seed, sx, sz, salt);
		}

		float sum = 0.0f;
		float amp = 1.0f;
		float amp_sum = 0.0f;
		float fx = sx;
		float fz = sz;
		const int32_t oct = std::max<int32_t>(1, octaves);

		if (fractal_type == FractalType::FBM && weighted_strength == 0.0f) {
			for (int32_t o = 0; o < oct; ++o) {
				sum += single_2d(seed, fx, fz, salt + o * 1013) * amp;
				amp_sum += amp;
				amp *= gain;
				fx *= lacunarity;
				fz *= lacunarity;
			}
			return (amp_sum > 0.0f) ? (sum / amp_sum) : 0.0f;
		}

		for (int32_t o = 0; o < oct; ++o) {
			float n = single_2d(seed, fx, fz, salt + o * 1013);
			if (fractal_type == FractalType::RIDGED) {
				n = 1.0f - std::abs(n);
				n = n * n * 2.0f - 1.0f;
			} else if (fractal_type == FractalType::PINGPONG) {
				const float t = (n + 1.0f) * 1.0f;
				const float p = std::abs(std::fmod(t, 2.0f) - 1.0f);
				n = p * 2.0f - 1.0f;
			}
			sum += n * amp;
			amp_sum += amp;
			const float weight = std::clamp(weighted_strength * (n * 0.5f + 0.5f), 0.0f, 1.0f);
			amp *= gain * (1.0f - weight * 0.5f);
			fx *= lacunarity;
			fz *= lacunarity;
		}
		return (amp_sum > 0.0f) ? (sum / amp_sum) : 0.0f;
	}

	inline float sample_3d(int32_t seed, float x, float y, float z) const {
		const float sx = x * frequency;
		const float sy = y * frequency;
		const float sz = z * frequency;
		if (fractal_type == FractalType::NONE || octaves <= 1) {
			return single_3d(seed, sx, sy, sz, salt);
		}

		float sum = 0.0f;
		float amp = 1.0f;
		float amp_sum = 0.0f;
		float fx = sx;
		float fy = sy;
		float fz = sz;
		const int32_t oct = std::max<int32_t>(1, octaves);

		if (fractal_type == FractalType::FBM && weighted_strength == 0.0f) {
			for (int32_t o = 0; o < oct; ++o) {
				sum += single_3d(seed, fx, fy, fz, salt + o * 1013) * amp;
				amp_sum += amp;
				amp *= gain;
				fx *= lacunarity;
				fy *= lacunarity;
				fz *= lacunarity;
			}
			return (amp_sum > 0.0f) ? (sum / amp_sum) : 0.0f;
		}

		for (int32_t o = 0; o < oct; ++o) {
			float n = single_3d(seed, fx, fy, fz, salt + o * 1013);
			if (fractal_type == FractalType::RIDGED) {
				n = 1.0f - std::abs(n);
				n = n * n * 2.0f - 1.0f;
			} else if (fractal_type == FractalType::PINGPONG) {
				const float t = (n + 1.0f) * 1.0f;
				const float p = std::abs(std::fmod(t, 2.0f) - 1.0f);
				n = p * 2.0f - 1.0f;
			}
			sum += n * amp;
			amp_sum += amp;
			const float weight = std::clamp(weighted_strength * (n * 0.5f + 0.5f), 0.0f, 1.0f);
			amp *= gain * (1.0f - weight * 0.5f);
			fx *= lacunarity;
			fy *= lacunarity;
			fz *= lacunarity;
		}
		return (amp_sum > 0.0f) ? (sum / amp_sum) : 0.0f;
	}
};

} // namespace terrain_noise
