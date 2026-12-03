shader_type canvas_item;

uniform float static_burst : hint_range(0.0, 1.0) = 0.0;
uniform float signal_lost : hint_range(0.0, 1.0) = 0.0;
uniform float scanline_strength : hint_range(0.0, 1.0) = 0.22;

float hash12(vec2 p) {
	vec3 p3 = fract(vec3(p.x, p.y, p.x) * 0.1031);
	p3 += dot(p3, p3.yzx + 33.33);
	return fract((p3.x + p3.y) * p3.z);
}

void fragment() {
	vec2 uv = UV;
	// Subtle CRT curvature
	vec2 centered = uv * 2.0 - 1.0;
	vec2 offset = centered.yx / 6.5;
	vec2 warped_uv = uv + centered * offset * offset;

	vec4 feed = vec4(0.0, 0.0, 0.0, 1.0);
	if (warped_uv.x >= 0.0 && warped_uv.x <= 1.0 && warped_uv.y >= 0.0 && warped_uv.y <= 1.0) {
		feed = texture(TEXTURE, warped_uv);
	}

	// Horizontal scanlines
	float scan = sin(warped_uv.y * 360.0 + TIME * 4.0) * 0.5 + 0.5;
	feed.rgb *= 1.0 - scan * scanline_strength;

	// Rolling interference bar
	float bar = smoothstep(0.06, 0.0, abs(fract(warped_uv.y - TIME * 0.18) - 0.5));
	float grain = hash12(floor(uv * vec2(320.0, 180.0)) + vec2(TIME * 47.0, TIME * 19.0));

	float static_amt = clamp(max(static_burst, signal_lost * 0.92) + bar * 0.14, 0.0, 1.0);
	vec3 static_col = vec3(grain * 0.85 + 0.08);
	vec3 col = mix(feed.rgb, static_col, static_amt);

	// Slight security-monitor green/cool tint + vignette
	col *= vec3(0.92, 1.0, 0.94);
	float vig = clamp(1.0 - dot(centered, centered) * 0.28, 0.25, 1.0);
	col *= vig;

	COLOR = vec4(col, 1.0);
}
