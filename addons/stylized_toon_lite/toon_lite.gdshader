// Stylized Toon & Outline Suite (Lite): standalone cel-shaded surface shader.
// Works in Forward+, Mobile and Compatibility (web). Assign toon_outline_lite.gdshader
// as the material's Next Pass for screen-space outlines.
shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_back, diffuse_lambert;

group_uniforms Surface;
uniform vec4 albedo : source_color = vec4(1.0);
uniform sampler2D albedo_texture : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
group_uniforms;

group_uniforms Shading;
/** Number of lit steps (1 = classic two-tone, 2 = three-tone cel). */
uniform int band_count : hint_range(1, 2) = 2;
/** Width of the blend between steps. 0 = razor sharp. */
uniform float band_softness : hint_range(0.0, 1.0) = 0.06;
/** Moves the shadow terminator. Positive values light more of the surface. */
uniform float light_wrap : hint_range(-0.5, 0.9) = 0.0;
/** Color of the shadow side under directional light. */
uniform vec3 shadow_color : source_color = vec3(0.42, 0.44, 0.62);
group_uniforms;

const float TOON_SHADOW_EDGE = 0.4;
const float TOON_CAST_SHADOW_SOFT = 0.04;

float toon_step(float edge, float soft, float x) {
	return smoothstep(edge - soft, edge + soft, x);
}

float toon_bands(float x, float soft) {
	float n = float(band_count);
	float v = toon_step(0.0, soft, x);
	v += band_count > 1 ? toon_step(1.0 / n, soft, x) : 0.0;
	return v / n;
}

void fragment() {
	vec4 base = albedo * texture(albedo_texture, UV);
	ALBEDO = base.rgb;
	ROUGHNESS = 1.0;
	METALLIC = 0.0;
	SPECULAR = 0.0;
}

void light() {
	float x = dot(NORMAL, LIGHT) + light_wrap;
	float soft = max(band_softness * 0.5 / float(band_count), 0.004);
	float shadow = LIGHT_IS_DIRECTIONAL
			? smoothstep(TOON_SHADOW_EDGE - TOON_CAST_SHADOW_SOFT, TOON_SHADOW_EDGE + TOON_CAST_SHADOW_SOFT, ATTENUATION)
			: smoothstep(0.02, 0.02 + TOON_CAST_SHADOW_SOFT * 2.0, ATTENUATION);
	float lit = toon_bands(x, soft) * shadow;
	vec3 col = LIGHT_COLOR / PI;
	if (LIGHT_IS_DIRECTIONAL) {
		DIFFUSE_LIGHT += col * mix(shadow_color, vec3(1.0), lit);
	} else {
		DIFFUSE_LIGHT += col * lit;
	}
}
