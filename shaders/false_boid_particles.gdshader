shader_type particles;

// Matches the original ParticleProcessMaterial flight physics (ring emission,
// full ATTRACTOR_FORCE flocking, per-particle radial/tangential swirl, curl
// turbulence with influence, near-zero gravity/damping) while forwarding
// per-bird heading (CUSTOM.xy), speed/climb effort (CUSTOM.z), and
// speed-reactive flapping/gliding phase (CUSTOM.w) to the draw shader.

uniform float emission_radius = 2.5;
uniform float emission_ring_height = 1.0;
uniform float velocity_min = 3.0;
uniform float velocity_max = 6.0;
uniform vec3 gravity = vec3(0.0, 0.15, 0.0);
uniform float radial_accel_min = 1.5;
uniform float radial_accel_max = 7.0;
uniform float tangential_accel_min = 1.5;
uniform float tangential_accel_max = 6.0;
uniform float damping_min = 0.0;
uniform float damping_max = 0.05;
uniform float scale_min = 0.5;
uniform float scale_max = 1.5;
uniform float turbulence_strength = 6.0;
uniform float turbulence_scale = 6.0;
uniform float turbulence_influence_min = 0.08;
uniform float turbulence_influence_max = 0.25;
uniform float min_flap_fps = 9.0;
uniform float max_flap_fps = 16.0;
uniform sampler2D heightmap_tex : filter_nearest, repeat_disable;
uniform bool heightmap_enabled = false;
uniform vec2 heightmap_origin = vec2(0.0);
uniform float heightmap_extent = 128.0;
uniform float ground_clearance = 1.6;

float sample_ground_y(vec2 world_xz) {
	if (!heightmap_enabled || heightmap_extent <= 0.01) {
		return -10000.0;
	}
	vec2 uv = (world_xz - heightmap_origin) / heightmap_extent;
	if (uv.x < 0.0 || uv.x > 1.0 || uv.y < 0.0 || uv.y > 1.0) {
		return -10000.0;
	}
	return textureLod(heightmap_tex, uv, 0.0).r;
}

uint hash11(uint x) {
	x = ((x >> 16u) ^ x) * 0x45d9f3bu;
	x = ((x >> 16u) ^ x) * 0x45d9f3bu;
	x = (x >> 16u) ^ x;
	return x;
}

float rand_from_seed(inout uint seed) {
	seed = hash11(seed);
	return float(seed & 0x00ffffffu) / float(0x01000000u);
}

// Smooth 3D gradient-like value noise + curl field to replicate
// ParticleProcessMaterial turbulence on individual birds.
vec3 hash33(vec3 p) {
	p = fract(p * vec3(0.1031, 0.1030, 0.0973));
	p += dot(p, p.yxz + 33.33);
	return fract((p.xxy + p.yxx) * p.zyx) * 2.0 - 1.0;
}

vec3 noise_vec3(vec3 p) {
	vec3 i = floor(p);
	vec3 f = fract(p);
	vec3 u = f * f * (3.0 - 2.0 * f);

	vec3 n000 = hash33(i + vec3(0.0, 0.0, 0.0));
	vec3 n100 = hash33(i + vec3(1.0, 0.0, 0.0));
	vec3 n010 = hash33(i + vec3(0.0, 1.0, 0.0));
	vec3 n110 = hash33(i + vec3(1.0, 1.0, 0.0));
	vec3 n001 = hash33(i + vec3(0.0, 0.0, 1.0));
	vec3 n101 = hash33(i + vec3(1.0, 0.0, 1.0));
	vec3 n011 = hash33(i + vec3(0.0, 1.0, 1.0));
	vec3 n111 = hash33(i + vec3(1.0, 1.0, 1.0));

	vec3 nx00 = mix(n000, n100, u.x);
	vec3 nx10 = mix(n010, n110, u.x);
	vec3 nx01 = mix(n001, n101, u.x);
	vec3 nx11 = mix(n011, n111, u.x);
	vec3 nxy0 = mix(nx00, nx10, u.y);
	vec3 nxy1 = mix(nx01, nx11, u.y);
	return mix(nxy0, nxy1, u.z);
}

vec3 sample_turbulence(vec3 pos) {
	float freq = max(turbulence_scale, 0.1) * 0.12;
	vec3 p = pos * freq + vec3(TIME * 0.35, TIME * 0.23, TIME * 0.29);
	const float e = 0.25;
	vec3 px = noise_vec3(p + vec3(e, 0.0, 0.0)) - noise_vec3(p - vec3(e, 0.0, 0.0));
	vec3 py = noise_vec3(p + vec3(0.0, e, 0.0)) - noise_vec3(p - vec3(0.0, e, 0.0));
	vec3 pz = noise_vec3(p + vec3(0.0, 0.0, e)) - noise_vec3(p - vec3(0.0, 0.0, e));
	vec3 curl = vec3(py.z - pz.y, pz.x - px.z, px.y - py.x);
	float len = length(curl);
	return len > 0.001 ? (curl / len) * turbulence_strength : vec3(0.0);
}

void start() {
	uint seed = hash11(uint(INDEX) + 1u + uint(RANDOM_SEED));
	float r_angle = rand_from_seed(seed) * 6.2831853;
	float r_radius = sqrt(rand_from_seed(seed)) * emission_radius;
	float r_height = (rand_from_seed(seed) - 0.5) * emission_ring_height;

	vec3 origin = EMISSION_TRANSFORM[3].xyz;
	vec3 offset = vec3(cos(r_angle) * r_radius, r_height, sin(r_angle) * r_radius);
	TRANSFORM = mat4(
		vec4(1.0, 0.0, 0.0, 0.0),
		vec4(0.0, 1.0, 0.0, 0.0),
		vec4(0.0, 0.0, 1.0, 0.0),
		vec4(origin + offset, 1.0)
	);

	float scl = mix(scale_min, scale_max, rand_from_seed(seed));
	TRANSFORM[0].x = scl;
	TRANSFORM[1].y = scl;
	TRANSFORM[2].z = scl;

	// 180-degree spherical spread, matching ParticleProcessMaterial.
	float v_theta = rand_from_seed(seed) * 6.2831853;
	float v_cos_phi = rand_from_seed(seed) * 2.0 - 1.0;
	float v_sin_phi = sqrt(max(1.0 - v_cos_phi * v_cos_phi, 0.0));
	float v_speed = mix(velocity_min, velocity_max, rand_from_seed(seed));
	VELOCITY = vec3(
		v_sin_phi * cos(v_theta),
		v_cos_phi,
		v_sin_phi * sin(v_theta)
	) * v_speed;

	vec2 hdir = length(VELOCITY.xz) > 0.01 ? normalize(VELOCITY.xz) : vec2(1.0, 0.0);
	CUSTOM.xy = hdir;
	CUSTOM.z = 0.5;
	CUSTOM.w = rand_from_seed(seed);
	COLOR = vec4(1.0);
}

void process() {
	// Per-particle deterministic traits matching ParticleProcessMaterial min/max.
	uint pseed = hash11(uint(INDEX) * 747796405u + 2891336453u);
	float p_radial = mix(radial_accel_min, radial_accel_max, rand_from_seed(pseed));
	float p_tangential = mix(tangential_accel_min, tangential_accel_max, rand_from_seed(pseed));
	float p_damping = mix(damping_min, damping_max, rand_from_seed(pseed));
	float p_turb_inf = mix(turbulence_influence_min, turbulence_influence_max, rand_from_seed(pseed));
	float p_swirl_bias = mix(0.35, 0.75, rand_from_seed(pseed));
	float orbit_sign = ((uint(INDEX) & 1u) == 0u) ? 1.0 : -1.0;

	vec3 pos = TRANSFORM[3].xyz;
	vec3 origin = EMISSION_TRANSFORM[3].xyz;
	vec3 diff = pos - origin;
	float emitter_atten = 1.0 / (1.0 + length(diff) * 0.15);

	// Gentle emitter-local radial push (attenuated with distance) + tangential swirl.
	vec3 radial_acc = length(diff) > 0.001 ? normalize(diff) * p_radial * emitter_atten : vec3(0.0);
	vec3 tangent_cross = cross(diff, vec3(0.0, 1.0, 0.0));
	vec3 tangential_acc = length(tangent_cross) > 0.001
		? normalize(tangent_cross) * p_tangential * 0.5
		: vec3(0.0);

	// Deflect ATTRACTOR_FORCE with a per-bird perpendicular swirl so birds arc
	// wide around the leader instead of flying in a straight line to it.
	vec3 attr_swirl = cross(ATTRACTOR_FORCE, vec3(0.0, 1.0, 0.0)) * (orbit_sign * p_swirl_bias);
	vec3 curved_attractor = ATTRACTOR_FORCE + attr_swirl;

	vec3 force = gravity + curved_attractor + radial_acc + tangential_acc;
	VELOCITY += force * DELTA;

	// ParticleProcessMaterial-style damping.
	if (p_damping > 0.0) {
		float spd = length(VELOCITY);
		if (spd > 0.001) {
			float new_spd = max(0.0, spd - p_damping * DELTA);
			VELOCITY *= (new_spd / spd);
		}
	}

	// Curl-noise turbulence blended at ParticleProcessMaterial strength
	// (frame-rate independent, matching 60 FPS influence).
	if (turbulence_strength > 0.001) {
		vec3 turb_vel = sample_turbulence(pos);
		float blend = clamp(1.0 - pow(1.0 - p_turb_inf, DELTA * 60.0), 0.0, 1.0);
		VELOCITY = mix(VELOCITY, turb_vel, blend);
	}

	// Heightmap block/terrain avoidance: steer smoothly over upcoming obstacles
	// and clamp hard floor clearance so birds never fly through blocks.
	if (heightmap_enabled) {
		float ground_y = sample_ground_y(pos.xz);
		vec2 hdir_avoid = length(VELOCITY.xz) > 0.25 ? normalize(VELOCITY.xz) : CUSTOM.xy;
		float ahead_y = sample_ground_y(pos.xz + hdir_avoid * 2.5);
		float far_y = sample_ground_y(pos.xz + hdir_avoid * 5.0);
		float target_min_y = max(ground_y, max(ahead_y, far_y)) + ground_clearance;
		if (target_min_y > -9000.0 && pos.y < target_min_y) {
			float deficit = clamp((target_min_y - pos.y) / max(ground_clearance, 0.5), 0.0, 2.5);
			VELOCITY.y += deficit * 18.0 * DELTA;
		}
		float hard_min_y = ground_y + ground_clearance * 0.55;
		if (ground_y > -9000.0 && TRANSFORM[3].y < hard_min_y) {
			TRANSFORM[3].y = hard_min_y;
			if (VELOCITY.y < 1.5) {
				VELOCITY.y = 1.5;
			}
		}
	}

	// Per-bird horizontal facing vector for individual UV.x flipping.
	float h_len = length(VELOCITY.xz);
	if (h_len > 0.25) {
		vec2 target_dir = VELOCITY.xz / h_len;
		vec2 blended = mix(CUSTOM.xy, target_dir, clamp(DELTA * 10.0, 0.0, 1.0));
		float b_len = length(blended);
		CUSTOM.xy = b_len > 0.001 ? (blended / b_len) : target_dir;
	}

	// Physically grounded flap-and-glide cycle:
	// - Slow/hovering or climbing birds ALWAYS flap briskly (no airspeed to glide).
	// - Fast, level/descending birds alternate between steady flapping and brief
	//   outstretched-wing glides.
	float horiz_speed = length(VELOCITY.xz);
	float hover_effort = clamp(1.0 - horiz_speed / 5.0, 0.0, 1.0);
	float climb_effort = clamp(VELOCITY.y / 3.0, 0.0, 1.0);
	float effort = clamp(0.25 + hover_effort * 0.45 + climb_effort * 0.55, 0.0, 1.0);
	CUSTOM.z = mix(CUSTOM.z, effort, clamp(DELTA * 6.0, 0.0, 1.0));

	float glide_cycle = sin(TIME * 2.2 + float(INDEX) * 1.73);
	bool can_glide = horiz_speed > 4.2 && VELOCITY.y < 0.35 && glide_cycle > 0.25;

	if (can_glide) {
		// Brief glide on outstretched wings (frame 0).
		CUSTOM.w = mix(CUSTOM.w, 0.15, clamp(DELTA * 8.0, 0.0, 1.0));
	} else {
		float flap_fps = mix(min_flap_fps, max_flap_fps, CUSTOM.z);
		CUSTOM.w = fract(CUSTOM.w + DELTA * flap_fps / 3.0);
	}
}
