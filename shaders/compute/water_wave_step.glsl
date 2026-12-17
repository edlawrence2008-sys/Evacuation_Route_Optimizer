#[compute]
#version 450

// Phase 5: Vulkan Compute Shader for WaterSystem 2D wave PDE + brush injection.
// Runs on RenderingServer.get_rendering_device() with ping-pong R32F storage
// images bound directly to water_wake_gpu.gdshader via Texture2DRD (zero readback).

layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

layout(set = 0, binding = 0, r32f) uniform readonly image2D u_prev;
layout(set = 0, binding = 1, r32f) uniform readonly image2D u_curr;
layout(set = 0, binding = 2, r32f) uniform writeonly image2D u_next;
layout(set = 0, binding = 3, r8) uniform readonly image2D u_wet;

// Each brush entry is vec4(fx, fz, sample_radius, strength).
layout(set = 0, binding = 4, std430) readonly buffer BrushBuffer {
	vec4 brushes[32];
} u_brushes;

layout(push_constant, std430) uniform Params {
	ivec2 size;
	float c2;
	float damping;
	int brush_count;
	int pad0;
	int pad1;
	int pad2;
} pc;

void main() {
	ivec2 pos = ivec2(gl_GlobalInvocationID.xy);
	if (pos.x >= pc.size.x || pos.y >= pc.size.y) {
		return;
	}

	float wet = imageLoad(u_wet, pos).r;
	if (wet < 0.5 || pos.x == 0 || pos.y == 0 || pos.x >= pc.size.x - 1 || pos.y >= pc.size.y - 1) {
		imageStore(u_next, pos, vec4(0.0));
		return;
	}

	float c = imageLoad(u_curr, pos).r;
	float p = imageLoad(u_prev, pos).r;

	// Apply any queued circular brushes directly on GPU
	int bcount = min(pc.brush_count, 32);
	for (int i = 0; i < bcount; ++i) {
		vec4 b = u_brushes.brushes[i];
		float r_sq = max(b.z * b.z, 0.0001);
		vec2 d = vec2(float(pos.x) - b.x, float(pos.y) - b.y);
		float d_sq = dot(d, d);
		if (d_sq <= r_sq) {
			float falloff = 1.0 - (d_sq / r_sq);
			float amt = b.w * falloff;
			c = clamp(c - amt, -0.5, 0.5);
			p = clamp(p - amt, -0.5, 0.5);
		}
	}

	float l = imageLoad(u_curr, pos + ivec2(-1, 0)).r;
	float r = imageLoad(u_curr, pos + ivec2(1, 0)).r;
	float u = imageLoad(u_curr, pos + ivec2(0, -1)).r;
	float d = imageLoad(u_curr, pos + ivec2(0, 1)).r;

	float laplacian = (l + r + u + d) - 4.0 * c;
	float next_val = clamp((2.0 * c - p + pc.c2 * laplacian) * pc.damping, -0.5, 0.5);
	imageStore(u_next, pos, vec4(next_val, 0.0, 0.0, 1.0));
}
