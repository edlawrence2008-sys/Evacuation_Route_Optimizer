shader_type sky;

// Stylized atmospheric sky shader (Godot 4.x):
// - Clear, vibrant 3-stop day gradient (cobalt zenith -> bright azure mid -> crisp cyan-blue horizon)
// - Warm golden-amber dawn/dusk horizon belt + additive Mie sun scattering
// - Cool lunar glow around the moon
// - StarStruck-accurate night sky:
//     * 7-stop deep navy zenith (#050814) -> royal-blue horizon (#34508a) ramp
//     * Restrained deep-indigo/slate-teal Milky Way band (#06061a -> #17304f) with dark dust rifts
//     * Crisp 5-tier (A-E), 4-color (blue, white, yellow, orange) pixel stars with subtle 2-state twinkle
// - Pixel-art Sun/Moon discs are rendered by CycleController billboards (no double disc here)

// Atmospheric palette (driven by CycleController)
uniform vec3 zenith_color : source_color = vec3(0.12, 0.38, 0.78);
uniform vec3 mid_sky_color : source_color = vec3(0.28, 0.62, 0.94);
uniform vec3 horizon_color : source_color = vec3(0.66, 0.85, 0.98);
uniform vec3 ground_color : source_color = vec3(0.22, 0.32, 0.42);

// Solar & lunar scatter
uniform vec3 sun_direction = vec3(0.0, 0.7, -0.7);
uniform vec3 sun_glow_color : source_color = vec3(1.0, 0.86, 0.60);
uniform float sun_glow_power : hint_range(2.0, 64.0) = 10.0;
uniform float sun_glow_strength : hint_range(0.0, 2.5) = 0.65;
uniform float sunset_blend : hint_range(0.0, 1.0) = 0.0;

uniform vec3 moon_direction = vec3(0.0, -0.7, 0.7);
uniform vec3 moon_glow_color : source_color = vec3(0.55, 0.72, 0.98);
uniform float moon_glow_strength : hint_range(0.0, 1.5) = 0.22;

// StarStruck-accurate night sky
uniform float night_weight : hint_range(0.0, 1.0) = 0.0;
uniform float celestial_rotation = 0.0;
uniform float star_intensity : hint_range(0.0, 2.0) = 1.0;
uniform float star_pixel_density : hint_range(64.0, 320.0) = 160.0;

// StarStruck-inspired baked seamless Milky Way band texture (zero seams/stripes)
uniform sampler2D milky_way_tex : source_color, filter_nearest, repeat_enable;
uniform vec3 milky_way_dark : source_color = vec3(0.039, 0.063, 0.161);
uniform vec3 milky_way_mid : source_color = vec3(0.067, 0.122, 0.251);
uniform vec3 milky_way_core : source_color = vec3(0.090, 0.188, 0.310);
uniform float milky_way_intensity : hint_range(0.0, 2.0) = 0.85;
uniform float dust_rift_strength : hint_range(0.0, 1.0) = 0.65;
// Set to 0.0 when RealStarsLayer (BSC5 catalog) is active to avoid duplicate stars.
uniform float procedural_stars_enabled : hint_range(0.0, 1.0) = 1.0;
// Optional world->equatorial rotation when aligning the Milky Way with IRL sky.
uniform vec3 galactic_pole_dir = vec3(0.0, 0.848, 0.530);

// Lightning / storm sky dome flash
uniform float storm_flash : hint_range(0.0, 4.0) = 0.0;
uniform vec3 storm_flash_color : source_color = vec3(0.82, 0.88, 1.0);

// Softens sky cubemap saturation so visible sky stays vibrant blue without
// flooding non-voxel PBR shadows with overly blue ambient/IBL bounce.
uniform float cubemap_desaturate : hint_range(0.0, 1.0) = 0.65;

float hash31(vec3 p) {
	p = fract(p * vec3(443.8975, 397.2973, 491.1871));
	p += dot(p, p.yxz + 19.19);
	return fract((p.x + p.y) * p.z);
}

vec3 hash33(vec3 p) {
	p = fract(p * vec3(443.897, 441.423, 437.195));
	p += dot(p, p.yxz + 19.19);
	return fract((p.xxy + p.yxx) * p.zyx);
}

float noise3(vec3 p) {
	vec3 i = floor(p);
	vec3 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);

	float n000 = hash31(i + vec3(0.0, 0.0, 0.0));
	float n100 = hash31(i + vec3(1.0, 0.0, 0.0));
	float n010 = hash31(i + vec3(0.0, 1.0, 0.0));
	float n110 = hash31(i + vec3(1.0, 1.0, 0.0));
	float n001 = hash31(i + vec3(0.0, 0.0, 1.0));
	float n101 = hash31(i + vec3(1.0, 0.0, 1.0));
	float n011 = hash31(i + vec3(0.0, 1.0, 1.0));
	float n111 = hash31(i + vec3(1.0, 1.0, 1.0));

	float nx00 = mix(n000, n100, f.x);
	float nx10 = mix(n010, n110, f.x);
	float nx01 = mix(n001, n101, f.x);
	float nx11 = mix(n011, n111, f.x);
	float nxy0 = mix(nx00, nx10, f.y);
	float nxy1 = mix(nx01, nx11, f.y);
	return mix(nxy0, nxy1, f.z);
}

float fbm3(vec3 p) {
	float v = 0.0;
	float a = 0.5;
	// Orthogonal 3D rotation between octaves eliminates axis-aligned grid seams
	// in the Milky Way band and dust rifts.
	const mat3 rot = mat3(
		vec3( 0.00,  0.80,  0.60),
		vec3(-0.80,  0.36, -0.48),
		vec3(-0.60, -0.48,  0.64)
	);
	for (int i = 0; i < 4; i++) {
		v += a * noise3(p);
		p = rot * p * 2.07 + vec3(13.7, 7.3, 19.1);
		a *= 0.5;
	}
	return v / 0.9375;
}

// Rotates direction around a tilted galactic axis (~32 degrees) so the Milky Way
// and stars drift smoothly across the night sky.
vec3 rotate_celestial(vec3 d, float angle) {
	float ca = cos(angle);
	float sa = sin(angle);
	vec3 r = vec3(
		d.x * ca - d.z * sa,
		d.y,
		d.x * sa + d.z * ca
	);
	float ct = 0.8480;
	float st = 0.5299;
	return vec3(
		r.x,
		r.y * ct - r.z * st,
		r.y * st + r.z * ct
	);
}

// 4 curated StarStruck star colors: blue, white, yellow, orange.
vec3 star_palette(float selector) {
	if (selector < 0.28) {
		return vec3(0.68, 0.82, 1.00); // blue
	} else if (selector < 0.68) {
		return vec3(0.95, 0.96, 1.00); // white
	} else if (selector < 0.88) {
		return vec3(1.00, 0.94, 0.72); // yellow
	} else {
		return vec3(1.00, 0.78, 0.52); // orange
	}
}

// Cube-projected cell UV + face id (uniform angular size, zero pole stretching).
void cube_project(vec3 dir, out vec2 uv, out float face_id) {
	vec3 ad = abs(dir);
	if (ad.x >= ad.y && ad.x >= ad.z) {
		uv = dir.yz / ad.x;
		face_id = dir.x > 0.0 ? 0.0 : 1.0;
	} else if (ad.y >= ad.x && ad.y >= ad.z) {
		uv = dir.xz / ad.y;
		face_id = dir.y > 0.0 ? 2.0 : 3.0;
	} else {
		uv = dir.xy / ad.z;
		face_id = dir.z > 0.0 ? 4.0 : 5.0;
	}
}

// Crisp tiny speck/point stars for Tiers B-E.
vec3 sample_star_tier(
	vec2 uv,
	float face_id,
	float density,
	float threshold,
	float half_size,
	float brightness,
	float twinkle_rate,
	float band_boost
) {
	vec2 grid = (uv * 0.5 + 0.5) * density;
	vec2 cell = floor(grid);
	vec2 local = fract(grid);
	vec3 rnd = hash33(vec3(cell, face_id * 23.0 + density * 0.17));

	float eff_threshold = clamp(threshold - band_boost, 0.55, 0.999);
	if (rnd.x < eff_threshold) {
		return vec3(0.0);
	}

	// Keep stars crisp and tiny near cell center (no oversized blocks)
	vec2 center = 0.30 + 0.40 * rnd.yz;
	vec2 d = abs(local - center);
	float mask = step(max(d.x, d.y), half_size);
	if (mask <= 0.0) {
		return vec3(0.0);
	}

	// Subtle 2-state twinkle mimicking StarStruck's _0 / _1 star frames
	float phase = sin(TIME * twinkle_rate + rnd.y * 57.0 + rnd.z * 31.0);
	float twinkle = mix(0.76, 1.0, smoothstep(-0.2, 0.6, phase));

	float mag = (rnd.x - eff_threshold) / max(1.0 - eff_threshold, 0.001);
	vec3 col = star_palette(fract(rnd.y * 3.7 + rnd.z * 1.9));
	return col * brightness * mix(0.55, 1.15, mag) * twinkle;
}

// Rare Tier-A hero star with tiny crisp cross/plus pixel glint.
vec3 sample_hero_stars(vec2 uv, float face_id, float density, float threshold, float band_boost) {
	vec2 grid = (uv * 0.5 + 0.5) * density;
	vec2 cell = floor(grid);
	vec2 local = fract(grid);
	vec3 rnd = hash33(vec3(cell, face_id * 31.0 + density * 0.29));

	float eff_threshold = clamp(threshold - band_boost * 0.35, 0.85, 0.999);
	if (rnd.x < eff_threshold) {
		return vec3(0.0);
	}

	vec2 center = 0.35 + 0.30 * rnd.yz;
	vec2 d = abs(local - center);
	// Crisp pixel core + thin delicate cross rays
	float core = step(max(d.x, d.y), 0.065);
	float ray_h = step(d.x, 0.165) * step(d.y, 0.028);
	float ray_v = step(d.y, 0.165) * step(d.x, 0.028);
	float shape = max(core, max(ray_h, ray_v) * 0.58);
	if (shape <= 0.0) {
		return vec3(0.0);
	}

	float phase = sin(TIME * 1.15 + rnd.y * 43.0 + rnd.z * 19.0);
	float twinkle = mix(0.80, 1.0, smoothstep(-0.15, 0.55, phase));
	vec3 col = star_palette(fract(rnd.z * 4.3 + rnd.y * 1.1));
	return col * shape * 1.45 * twinkle;
}

void sky() {
	vec3 dir = normalize(EYEDIR);
	float y = dir.y;
	float up_t = clamp(y, 0.0, 1.0);

	// 3-stop clear day/twilight gradient
	float mid_blend = smoothstep(0.0, 0.26, up_t);
	float zen_blend = smoothstep(0.20, 0.88, up_t);
	vec3 col = mix(horizon_color, mid_sky_color, mid_blend);
	col = mix(col, zenith_color, zen_blend);

	// StarStruck 7-stop clear-night ramp (#050814 zenith -> #34508a horizon)
	vec3 night_horizon = horizon_color;
	vec3 night_ground = ground_color;
	if (night_weight > 0.01) {
		float nt = pow(up_t, 0.72);
		vec3 s0 = vec3(0.033, 0.081, 0.254); // #34508a linear approx
		vec3 s1 = vec3(0.019, 0.034, 0.127); // #263464
		vec3 s2 = vec3(0.009, 0.016, 0.068); // #18224a
		vec3 s3 = vec3(0.005, 0.009, 0.037); // #0f1736
		vec3 s4 = vec3(0.003, 0.005, 0.021); // #0a1028
		vec3 s5 = vec3(0.002, 0.003, 0.012); // #070b1c
		vec3 s6 = vec3(0.001, 0.002, 0.007); // #050814
		vec3 night_col = s0;
		night_col = mix(night_col, s1, smoothstep(0.00, 0.14, nt));
		night_col = mix(night_col, s2, smoothstep(0.14, 0.29, nt));
		night_col = mix(night_col, s3, smoothstep(0.29, 0.46, nt));
		night_col = mix(night_col, s4, smoothstep(0.46, 0.64, nt));
		night_col = mix(night_col, s5, smoothstep(0.64, 0.82, nt));
		night_col = mix(night_col, s6, smoothstep(0.82, 1.00, nt));
		// Retain warm dusk/dawn horizon colors smoothly while sunset_blend is active.
		float cycle_mix = mix(0.18, 0.45, sunset_blend);
		night_col = mix(night_col, mix(horizon_color, zenith_color, smoothstep(0.0, 0.68, up_t)), cycle_mix);
		night_horizon = mix(s0, horizon_color, cycle_mix);
		night_ground = s5;
		col = mix(col, night_col, night_weight);
	}

	// Keep below-horizon synchronized with above-horizon at every time of day.
	if (y < 0.0) {
		vec3 eff_horizon = mix(horizon_color, night_horizon, night_weight);
		vec3 eff_ground = mix(ground_color, night_ground, night_weight);
		col = mix(eff_horizon, eff_ground, smoothstep(0.0, 0.35, -y));
	}

	// Solar atmospheric Mie glow + warm horizon scatter belt at dawn/dusk
	vec3 s_dir = normalize(sun_direction);
	float sun_up = smoothstep(-0.18, 0.08, s_dir.y);
	if (sun_up > 0.0) {
		float sun_dot = max(dot(dir, s_dir), 0.0);
		float tight_glow = pow(sun_dot, sun_glow_power) * 0.85;
		float wide_glow = pow(sun_dot, 3.0) * 0.28;
		float horizon_belt = exp(-abs(y) * 5.5) * (0.35 + 0.65 * pow(sun_dot, 2.0)) * sunset_blend;
		col += sun_glow_color * (tight_glow + wide_glow) * sun_glow_strength * sun_up;
		col += sun_glow_color * horizon_belt * 0.42;
	}

	// Subtle cool lunar halo
	vec3 m_dir = normalize(moon_direction);
	float moon_up = smoothstep(-0.12, 0.12, m_dir.y);
	if (moon_up > 0.0 && night_weight > 0.01) {
		float moon_dot = max(dot(dir, m_dir), 0.0);
		float m_glow = pow(moon_dot, 16.0) * 0.55 + pow(moon_dot, 5.0) * 0.14;
		col += moon_glow_color * m_glow * moon_glow_strength * night_weight * moon_up;
	}

	// StarStruck Milky Way + 5-tier crisp pixel stars (skipped during cubemap pass)
	float star_fade = smoothstep(0.35, 0.95, night_weight);
	if (!AT_CUBEMAP_PASS && star_fade > 0.01 && y > 0.0) {
		float horizon_fade = smoothstep(0.04, 0.28, y);
		vec3 sky_rot = rotate_celestial(dir, celestial_rotation);
		float gal_lat = abs(dot(dir, normalize(galactic_pole_dir)));
		float band = exp(-pow(gal_lat * 2.85, 2.0));

		// Baked seamless spherical Milky Way band texture (1 lookup, zero seams/stripes)
		if (milky_way_intensity > 0.001 && band > 0.002) {
			vec3 g_pole = normalize(galactic_pole_dir);
			vec3 ref_axis = abs(g_pole.y) < 0.9 ? vec3(0.0, 1.0, 0.0) : vec3(1.0, 0.0, 0.0);
			vec3 g_u = normalize(cross(ref_axis, g_pole));
			vec3 g_v = cross(g_pole, g_u);
			float g_lon = atan(dot(dir, g_v), dot(dir, g_u));
			float g_lat = asin(clamp(dot(dir, g_pole), -1.0, 1.0));
			vec2 mw_uv = vec2(g_lon / TAU + 0.5, g_lat / PI + 0.5);
			vec3 mw_tex = texture(milky_way_tex, mw_uv).rgb;
			col += mw_tex * milky_way_intensity * star_fade * horizon_fade * 1.15;
		}

		// Crisp 5-tier (A-E), 4-color pixel stars, slightly denser in the Milky Way band
		// Automatically disabled when RealStarsLayer is active (procedural_stars_enabled == 0.0).
		if (star_intensity > 0.001 && procedural_stars_enabled > 0.01) {
			vec2 uv;
			float face_id;
			cube_project(sky_rot, uv, face_id);
			float band_boost = band * 0.045;

			// Tiers D & E: dense tiny dim background specks
			vec3 tier_de = sample_star_tier(uv, face_id, star_pixel_density * 1.45, 0.935, 0.14, 0.42, 1.6, band_boost);
			// Tiers B & C: mid-magnitude 4-color crisp points
			vec3 tier_bc = sample_star_tier(uv, face_id, star_pixel_density * 0.92, 0.962, 0.12, 0.88, 1.35, band_boost * 0.7);
			// Tier A: rare hero stars with tiny cross glint
			vec3 tier_a = sample_hero_stars(uv, face_id, star_pixel_density * 0.40, 0.978, band_boost);

			col += (tier_de + tier_bc + tier_a) * star_intensity * procedural_stars_enabled * star_fade * horizon_fade;
		}
	}

	// Storm lightning illumination across the sky dome
	if (storm_flash > 0.001) {
		col += storm_flash_color * storm_flash * 0.45;
	}

	// Keep the visible sky vibrant while desaturating the radiance cubemap so
	// non-voxel PBR shadows don't turn overly blue.
	if (AT_CUBEMAP_PASS) {
		float luma = dot(col, vec3(0.2126, 0.7152, 0.0722));
		col = mix(col, vec3(luma), cubemap_desaturate);
	}

	COLOR = col;
}
