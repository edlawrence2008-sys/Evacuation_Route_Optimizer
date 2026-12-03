shader_type spatial;
render_mode blend_mix, cull_disabled, depth_draw_never;

uniform sampler2D depth_texture : hint_depth_texture, repeat_disable, filter_nearest;

// Local 2D wake/ripple buffer uploaded by WaterWorld (L8 centered at 0.5).
// Linear filtering + world-texel snapping gives crisp 1/16 m sub-texel wakes.
uniform sampler2D wake_texture : repeat_disable, filter_linear;
// (origin_x, origin_z, inv_world_width, inv_world_depth)
uniform vec4 wake_bounds = vec4(0.0, 0.0, 0.0, 0.0);
uniform float wake_strength = 1.0;

// Pixel-art grid snapping (1/16 m = 0.0625 matches voxel block texels).
uniform float pixel_size = 0.0625;

// Stepped depth-banded palette.
uniform vec4 shallow_color : source_color = vec4(0.14, 0.56, 0.86, 0.56);
uniform vec4 mid_color : source_color = vec4(0.07, 0.36, 0.70, 0.74);
uniform vec4 deep_color : source_color = vec4(0.025, 0.17, 0.44, 0.88);
uniform vec4 abyss_color : source_color = vec4(0.012, 0.08, 0.24, 0.94);
uniform vec4 foam_color : source_color = vec4(0.90, 0.97, 1.0, 0.42);
uniform vec4 caustic_color : source_color = vec4(0.65, 0.90, 1.0, 0.36);
uniform vec4 sparkle_color : source_color = vec4(1.0, 1.0, 1.0, 0.90);

// Legacy VIVID_PALETTE for wakes (band 1..3; band 0 is water base).
uniform vec4 wake_band1 : source_color = vec4(0.10, 0.55, 0.95, 0.45);
uniform vec4 wake_band2 : source_color = vec4(0.45, 0.80, 1.00, 0.85);
uniform vec4 wake_band3 : source_color = vec4(1.00, 1.00, 1.00, 1.00);
uniform float wake_crest_threshold = 0.018;
uniform float wake_band_scale = 7.0;
uniform float wake_dither = 0.5;

uniform float depth_fade_distance = 4.0;
uniform float foam_depth = 0.08;
uniform float caustic_scale = 1.35;
uniform float caustic_speed = 0.55;
uniform float sparkle_threshold = 0.88;
uniform float wave_height = 0.035;
uniform float wave_speed = 1.6;

// Two-color distance haze for large-scale oceans.
uniform vec4 haze_color : source_color = vec4(0.55, 0.76, 0.92, 1.0);
uniform float haze_start = 70.0;
uniform float haze_end = 220.0;

varying vec3 world_pos;
varying vec2 flow_vec;
varying float water_depth;
varying float surface_mode; // 0.0 = voxel top, 1.0 = waterfall/side, 2.0 = ocean


vec2 hash22(vec2 p) {
	vec3 p3 = fract(vec3(p.xyx) * vec3(0.1031, 0.1030, 0.0973));
	p3 += dot(p3, p3.yzx + 33.33);
	return fract((p3.xx + p3.yz) * p3.zy);
}


float hash12(vec2 p) {
	vec3 p3 = fract(vec3(p.x, p.y, p.x) * 0.1031);
	p3 += dot(p3, p3.yzx + 33.33);
	return fract((p3.x + p3.y) * p3.z);
}


vec2 voronoi_caustic(vec2 uv, float t) {
	vec2 n = floor(uv);
	vec2 f = fract(uv);
	float md = 8.0;
	vec2 mr = vec2(0.0);
	vec2 mg = vec2(0.0);

	for (int j = -1; j <= 1; j++) {
		for (int i = -1; i <= 1; i++) {
			vec2 g = vec2(float(i), float(j));
			vec2 o = hash22(n + g);
			o = 0.5 + 0.42 * sin(t + 6.2831 * o);
			vec2 r = g + o - f;
			float d = dot(r, r);
			if (d < md) {
				md = d;
				mr = r;
				mg = g;
			}
		}
	}

	float edge = 8.0;
	for (int j = -1; j <= 1; j++) {
		for (int i = -1; i <= 1; i++) {
			vec2 g = mg + vec2(float(i), float(j));
			vec2 o = hash22(n + g);
			o = 0.5 + 0.42 * sin(t + 6.2831 * o);
			vec2 r = g + o - f;
			if (dot(mr - r, mr - r) > 0.00001) {
				edge = min(edge, dot(0.5 * (mr + r), normalize(r - mr)));
			}
		}
	}
	return vec2(sqrt(md), edge);
}


void vertex() {
	flow_vec = UV;
	water_depth = UV2.x;
	surface_mode = UV2.y;

	vec3 wp = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	if (surface_mode > 1.5) {
		float phase = wp.x * 0.75 + wp.z * 0.55 + TIME * wave_speed;
		float w = sin(phase) * 0.6 + cos(wp.z * 1.15 - TIME * wave_speed * 0.8) * 0.4;
		VERTEX.y += w * wave_height;
		wp.y += w * wave_height;
	}
	world_pos = wp;
}


void fragment() {
	float raw_depth = texture(depth_texture, SCREEN_UV).r;
	vec3 ndc = vec3(SCREEN_UV * 2.0 - 1.0, raw_depth);
	vec4 scene_view = INV_PROJECTION_MATRIX * vec4(ndc, 1.0);
	scene_view.xyz /= scene_view.w;

	float scene_depth = -scene_view.z;
	float surface_depth = -VERTEX.z;
	float thickness = max(scene_depth - surface_depth, 0.0);

	float psize = max(pixel_size, 0.001);
	vec2 surf_coord = (surface_mode > 0.5 && surface_mode < 1.5)
		? vec2(world_pos.x + world_pos.z, world_pos.y)
		: world_pos.xz;
	vec2 texel_id = floor(surf_coord / psize);
	vec2 snapped_coord = (texel_id + 0.5) * psize;

	// Stepped depth-banded color.
	float depth_ratio = clamp(thickness / max(depth_fade_distance, 0.001), 0.0, 1.0);
	float col_ratio = clamp(water_depth / 3.0, 0.0, 1.0);
	float d_mix = max(depth_ratio, col_ratio * 0.55);

	vec4 base_col = shallow_color;
	if (d_mix > 0.72) {
		base_col = abyss_color;
	} else if (d_mix > 0.42) {
		base_col = deep_color;
	} else if (d_mix > 0.16) {
		base_col = mid_color;
	}

	vec3 color = base_col.rgb;
	float alpha = base_col.a;

	// 2-phase flow-advected procedural caustic web.
	// Using bounded [0,1] phases prevents visual flow reversal when velocity decays.
	float flow_speed = length(flow_vec);
	vec2 flow_dir = (flow_speed > 0.001) ? flow_vec : vec2(0.0);
	float web_line = 0.0;
	if (surface_mode > 0.5 && surface_mode < 1.5) {
		vec2 wf_uv = vec2(snapped_coord.x * 2.2, snapped_coord.y * 0.9 + TIME * 2.4);
		vec2 vor = voronoi_caustic(wf_uv, TIME * caustic_speed);
		web_line = 1.0 - smoothstep(0.03, 0.13, vor.y);
	} else {
		float cycle = 0.55;
		float p0 = fract(TIME * cycle);
		float p1 = fract(TIME * cycle + 0.5);
		float blend = abs(2.0 * p0 - 1.0);
		vec2 uv0 = (snapped_coord - flow_dir * p0 * 1.1) * caustic_scale;
		vec2 uv1 = (snapped_coord - flow_dir * p1 * 1.1) * caustic_scale;
		float w0 = 1.0 - smoothstep(0.03, 0.13, voronoi_caustic(uv0, TIME * caustic_speed).y);
		float w1 = 1.0 - smoothstep(0.03, 0.13, voronoi_caustic(uv1, TIME * caustic_speed).y);
		web_line = mix(w0, w1, blend);
	}
	float caustic_fade = (surface_mode > 1.5) ? (1.0 - smoothstep(0.35, 0.95, depth_ratio)) : 0.80;
	color = mix(color, caustic_color.rgb, web_line * caustic_color.a * caustic_fade);

	// Glittering pixel sparkles along the caustic web.
	float sparkle_noise = hash12(texel_id + floor(TIME * 3.0) * 0.37);
	float sparkle = step(sparkle_threshold, sparkle_noise) * step(0.45, web_line);
	color = mix(color, sparkle_color.rgb, sparkle * sparkle_color.a * 0.75);

	// Subtle depth-dithered shore speckle (never a solid white rim).
	// Voxel shoreline edge strips are rendered separately with sea_foam.png.
	if (surface_mode > 1.5) {
		float foam_band = 1.0 - smoothstep(0.0, max(foam_depth, 0.001), thickness);
		float fn = hash12(texel_id + floor(TIME * 2.0) * vec2(0.17, -0.13));
		float dither_foam = foam_band * smoothstep(0.55, 0.82, fn);
		color = mix(color, foam_color.rgb, dither_foam * foam_color.a);
	} else if (surface_mode > 0.5 && surface_mode < 1.5) {
		// Vertical waterfall streaks.
		float streak_n = hash12(vec2(texel_id.x, floor(texel_id.y * 0.5 + TIME * 14.0)));
		float waterfall_foam = step(0.45, streak_n) * 0.7;
		color = mix(color, foam_color.rgb, waterfall_foam);
		alpha = max(alpha, 0.76);
	} else if (flow_speed > 0.25) {
		// Rapids white-water flecks advected with bounded 2-phase offset.
		float rp0 = fract(TIME * 1.2);
		float rp1 = fract(TIME * 1.2 + 0.5);
		float rblend = abs(2.0 * rp0 - 1.0);
		float rn0 = hash12(texel_id - floor(flow_dir * rp0 * 10.0));
		float rn1 = hash12(texel_id - floor(flow_dir * rp1 * 10.0));
		float rapid_n = mix(rn0, rn1, rblend);
		float rapid_foam = clamp((flow_speed - 0.25) * 0.50, 0.0, 0.60) * step(0.66, rapid_n);
		color = mix(color, foam_color.rgb, rapid_foam * 0.75);
	}

	// Legacy-style 1/16 m texel-snapped wakes with stochastic palette dither.
	if (wake_bounds.z > 0.0 && wake_bounds.w > 0.0 && (surface_mode < 0.5 || surface_mode > 1.5)) {
		vec2 wuv = (snapped_coord - wake_bounds.xy) * wake_bounds.zw;
		if (wuv.x >= 0.0 && wuv.x <= 1.0 && wuv.y >= 0.0 && wuv.y <= 1.0) {
			float amp = (texture(wake_texture, wuv).r - 0.5) * 2.0 * wake_strength;
			if (amp > wake_crest_threshold) {
				float jitter = hash12(texel_id);
				float strength = clamp((amp - wake_crest_threshold) / max(wake_crest_threshold * wake_band_scale, 0.0001), 0.0, 1.0);
				float scaled = strength * 2.0; // 3 visible bands (1..3)
				float dither_mix = mix(1.0, jitter, wake_dither);
				int band = 1 + int(floor(scaled));
				if (fract(scaled) > dither_mix && band < 3) {
					band += 1;
				}
				vec4 wcol = wake_band1;
				if (band == 2) {
					wcol = wake_band2;
				} else if (band >= 3) {
					wcol = wake_band3;
				}
				color = mix(color, wcol.rgb, wcol.a);
				alpha = max(alpha, wcol.a * 0.9);
			}
		}
	}

	// Distance haze for large-scale oceans.
	float cam_dist = length(VERTEX);
	float haze = smoothstep(haze_start, haze_end, cam_dist);
	color = mix(color, haze_color.rgb, haze * 0.85);

	ALBEDO = color;
	EMISSION = color * 0.12;
	ALPHA = clamp(alpha, 0.0, 1.0);
	ROUGHNESS = 0.14;
	METALLIC = 0.0;
}
