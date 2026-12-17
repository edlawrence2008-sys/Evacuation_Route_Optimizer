shader_type spatial;
render_mode blend_mix, depth_draw_never, cull_disabled, unshaded;

// Phase 5: Zero-readback GPU wake renderer reading Texture2DRD ping-pong R32F
// wave field directly from WaterWaveCompute.

uniform sampler2D wave_tex : filter_linear, repeat_disable;
uniform sampler2D wet_tex : filter_nearest, repeat_disable;

uniform int wake_style = 1; // 0 = Soft, 1 = Vivid
uniform float wave_crest_threshold = 0.005;
uniform float wake_thickness = 0.85;
uniform float wake_band_scale = 8.0;
uniform float wake_dither = 0.5;
uniform float wake_dither_scale = 1.0;
uniform float wake_edge_dither = 0.0;
uniform vec2 grid_size = vec2(64.0, 64.0);

float hash12(vec2 p) {
	vec3 p3 = fract(vec3(p.xyx) * 0.1031);
	p3 += dot(p3, p3.yzx + 33.33);
	return fract((p3.x + p3.y) * p3.z);
}

vec4 sample_soft_palette(int idx) {
	if (idx <= 0) return vec4(0.0, 0.0, 0.0, 0.0);
	if (idx == 1) return vec4(0.576, 0.600, 0.651, 0.157);
	if (idx == 2) return vec4(0.620, 0.647, 0.690, 0.392);
	if (idx == 3) return vec4(0.769, 0.792, 0.820, 0.706);
	return vec4(1.0, 1.0, 1.0, 1.0);
}

vec4 sample_vivid_palette(int idx) {
	if (idx <= 0) return vec4(0.05, 0.35, 0.80, 0.0);
	if (idx == 1) return vec4(0.10, 0.55, 0.95, 0.45);
	if (idx == 2) return vec4(0.45, 0.80, 1.00, 0.85);
	return vec4(1.0, 1.0, 1.0, 1.0);
}

void fragment() {
	float wet = texture(wet_tex, UV).r;
	if (wet < 0.5) {
		discard;
	}

	float amp = abs(texture(wave_tex, UV).r);
	float thresh = wave_crest_threshold / max(wake_thickness, 0.05);
	if (amp <= thresh) {
		discard;
	}

	vec2 texel_coord = floor((UV * grid_size) / max(wake_dither_scale, 1.0));
	float rnd = hash12(texel_coord);

	float excess = (amp - thresh) * wake_band_scale * wake_thickness;
	if (wake_edge_dither > 0.0 && excess < wake_edge_dither && rnd > excess / wake_edge_dither) {
		discard;
	}

	int bands = (wake_style == 1) ? 3 : 4;
	float scaled = clamp(excess, 0.0, float(bands));
	float jittered = clamp(scaled + (rnd - 0.5) * wake_dither, 0.0, float(bands));
	int band_idx = int(round(jittered));
	vec4 col = (wake_style == 1) ? sample_vivid_palette(band_idx) : sample_soft_palette(band_idx);
	if (col.a <= 0.01) {
		discard;
	}

	ALBEDO = col.rgb;
	ALPHA = col.a;
}
