shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_back, diffuse_lambert, specular_schlick_ggx;

// Single-draw-call Texture2DArray terrain shader for opaque 16x16 voxel blocks.
// UV2.x stores the integer Texture2DArray layer index; UV2.y stores roughness.
// COLOR.rgb carries albedo_color.srgb_to_linear() * cell_tint * baked_ao.
uniform sampler2DArray albedo_array : source_color, filter_nearest, repeat_enable;

varying flat int v_layer;
varying float v_roughness;

void vertex() {
	v_layer = int(round(UV2.x));
	v_roughness = UV2.y;
}

void fragment() {
	vec4 tex = texture(albedo_array, vec3(UV, float(v_layer)));
	ALBEDO = tex.rgb * COLOR.rgb;
	ROUGHNESS = v_roughness;
	METALLIC = 0.0;
}
