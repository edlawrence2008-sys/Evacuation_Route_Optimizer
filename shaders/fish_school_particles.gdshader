shader_type particles;

uniform vec3 school_center = vec3(0.0);
uniform float school_radius = 6.0;
uniform float school_depth = 2.0;
uniform float water_surface_y = 0.0;
uniform float water_floor_y = -6.0;
uniform float swim_speed_min = 1.6;
uniform float swim_speed_max = 3.2;
uniform float steer_strength = 2.2;
uniform float lane_spread = 1.8;
uniform float scale_min = 0.7;
uniform float scale_max = 1.35;
uniform vec3 player_pos = vec3(1e5);
uniform float flee_radius = 3.5;
uniform float flee_strength = 9.0;
uniform int path_shape = 0;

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

vec3 sample_school_path(float t) {
	float a = t * 6.2831853;
	vec3 local_pos;
	if (path_shape == 1) {
		// Oval Orbit
		local_pos = vec3(
			cos(a) * school_radius,
			sin(a * 1.0) * school_depth * 0.25,
			sin(a) * school_radius * 0.72
		);
	} else if (path_shape == 2) {
		// Wandering Loop
		local_pos = vec3(
			(cos(a) + 0.3 * sin(a * 2.0)) * school_radius * 0.8,
			sin(a * 2.0) * school_depth * 0.3,
			(sin(a) + 0.3 * cos(a * 2.0)) * school_radius * 0.8
		);
	} else {
		// Smooth Figure-8 / Lissajous
		local_pos = vec3(
			sin(a) * school_radius,
			sin(a * 2.0) * school_depth * 0.25,
			sin(a * 2.0) * school_radius * 0.55
		);
	}
	return school_center + local_pos;
}

vec3 lane_offset_from_seed(float lane_param) {
	uint s = hash11(uint(lane_param * 16777215.0) + 17u);
	float u = rand_from_seed(s);
	float v = rand_from_seed(s);
	float w = rand_from_seed(s);
	float theta = u * 6.2831853;
	float cos_phi = v * 2.0 - 1.0;
	float sin_phi = sqrt(max(1.0 - cos_phi * cos_phi, 0.0));
	float rad = pow(w, 0.3333333) * lane_spread;
	return vec3(
		sin_phi * cos(theta) * rad,
		cos_phi * rad * 0.4,
		sin_phi * sin(theta) * rad
	);
}

void orient_transform(inout mat4 xform, vec3 vel, float scl) {
	// Keep pitch gentle so fish don't nose-dive or pitch-jitter vertically.
	vec3 flat_vel = vec3(vel.x, clamp(vel.y, -0.45, 0.45), vel.z);
	float spd = length(flat_vel);
	vec3 fwd = spd > 0.001 ? (flat_vel / spd) : vec3(0.0, 0.0, -1.0);
	vec3 up = abs(fwd.y) > 0.95 ? vec3(0.0, 0.0, 1.0) : vec3(0.0, 1.0, 0.0);
	vec3 z_axis = -fwd;
	vec3 x_axis = normalize(cross(up, z_axis));
	vec3 y_axis = cross(z_axis, x_axis);
	xform[0] = vec4(x_axis * scl, 0.0);
	xform[1] = vec4(y_axis * scl, 0.0);
	xform[2] = vec4(z_axis * scl, 0.0);
}

void start() {
	uint seed = hash11(uint(INDEX) + 1u + uint(RANDOM_SEED));
	// Cluster fish around the school's current lead position (within +-0.14 of loop)
	// so they swim together as a cohesive school rather than an evenly spaced ring.
	float t_offset = (rand_from_seed(seed) - 0.5) * 0.28;
	float lane = rand_from_seed(seed);
	float phase0 = rand_from_seed(seed);
	float scl = mix(scale_min, scale_max, rand_from_seed(seed));

	float base_speed = 0.5 * (swim_speed_min + swim_speed_max);
	float path_len = max(school_radius * 6.2831853, 1.0);
	float t = fract(TIME * base_speed / path_len + t_offset);

	CUSTOM.x = t_offset;
	CUSTOM.y = lane;
	CUSTOM.z = phase0;
	CUSTOM.w = scl;

	vec3 lane_off = lane_offset_from_seed(lane);
	vec3 p0 = sample_school_path(t) + lane_off;
	float min_y = water_floor_y + 0.25;
	float max_y = max(min_y, water_surface_y - 0.25);
	p0.y = clamp(p0.y, min_y, max_y);

	vec3 p_next = sample_school_path(fract(t + 0.02)) + lane_off;
	vec3 tangent = p_next - p0;
	float t_len = length(tangent);
	vec3 dir = t_len > 0.001 ? (tangent / t_len) : vec3(0.0, 0.0, -1.0);
	float init_speed = mix(swim_speed_min, swim_speed_max, fract(lane * 7.31));
	VELOCITY = dir * init_speed;

	TRANSFORM = mat4(
		vec4(1.0, 0.0, 0.0, 0.0),
		vec4(0.0, 1.0, 0.0, 0.0),
		vec4(0.0, 0.0, 1.0, 0.0),
		vec4(p0, 1.0)
	);
	orient_transform(TRANSFORM, VELOCITY, scl);
}

void process() {
	float t_offset = CUSTOM.x;
	float lane = CUSTOM.y;
	float scl = max(CUSTOM.w, 0.05);

	float base_speed = 0.5 * (swim_speed_min + swim_speed_max);
	float cruise_speed = mix(swim_speed_min, swim_speed_max, fract(lane * 7.31));
	float path_len = max(school_radius * 6.2831853, 1.0);
	float t = fract(TIME * base_speed / path_len + t_offset);

	vec3 lane_off = lane_offset_from_seed(lane);
	float drift_phase = TIME * 0.45 + lane * 6.2831853;
	vec3 gentle_drift = vec3(
		sin(drift_phase) * 0.45,
		cos(drift_phase * 0.7) * 0.15,
		cos(drift_phase * 0.85) * 0.45
	);

	// Follow the path tangent + soft spring back to the fish's lane, so fish
	// glide around curves smoothly and never overshoot/flip 180 degrees.
	vec3 p_now = sample_school_path(t);
	vec3 p_ahead = sample_school_path(fract(t + 0.025));
	vec3 tangent = p_ahead - p_now;
	float tang_len = length(tangent);
	vec3 flow_dir = tang_len > 0.001 ? (tangent / tang_len) : vec3(0.0, 0.0, -1.0);

	vec3 lane_target = p_now + lane_off + gentle_drift;
	float target_min_y = water_floor_y + 0.3;
	float target_max_y = max(target_min_y, water_surface_y - 0.3);
	lane_target.y = clamp(lane_target.y, target_min_y, target_max_y);

	vec3 pos = TRANSFORM[3].xyz;
	vec3 to_lane = lane_target - pos;
	vec3 desired_vel = flow_dir * cruise_speed + to_lane * 1.1;
	float desired_len = length(desired_vel);
	if (desired_len > 0.001) {
		desired_vel = (desired_vel / desired_len) * cruise_speed;
	}

	VELOCITY = mix(VELOCITY, desired_vel, clamp(steer_strength * DELTA, 0.0, 1.0));

	// Player parting repulsion.
	vec3 away = pos - player_pos;
	float player_dist = length(away);
	if (player_dist < flee_radius) {
		vec3 away_dir = player_dist > 0.001 ? (away / player_dist) : vec3(1.0, 0.0, 0.0);
		float factor = 1.0 - (player_dist / max(flee_radius, 0.01));
		VELOCITY += away_dir * factor * flee_strength * DELTA;
	}

	// Soft water surface and floor boundary forces.
	float bound_min_y = water_floor_y + 0.15;
	float bound_max_y = max(bound_min_y, water_surface_y - 0.15);
	if (pos.y > bound_max_y - 0.25 && VELOCITY.y > 0.0) {
		VELOCITY.y *= max(0.0, 1.0 - 8.0 * DELTA);
	}
	if (pos.y < bound_min_y + 0.25 && VELOCITY.y < 0.0) {
		VELOCITY.y *= max(0.0, 1.0 - 8.0 * DELTA);
	}
	if (pos.y > bound_max_y) {
		VELOCITY.y = min(VELOCITY.y, -0.4);
	}
	if (pos.y < bound_min_y) {
		VELOCITY.y = max(VELOCITY.y, 0.4);
	}

	float spd = length(VELOCITY);
	float min_spd = max(swim_speed_min * 0.6, 0.2);
	float max_spd = max(swim_speed_max * 2.0, min_spd + 0.5);
	if (spd > 0.001) {
		VELOCITY = (VELOCITY / spd) * clamp(spd, min_spd, max_spd);
	} else {
		VELOCITY = flow_dir * min_spd;
	}

	TRANSFORM[3].y = clamp(TRANSFORM[3].y, bound_min_y, bound_max_y);
	orient_transform(TRANSFORM, VELOCITY, scl);

	// Accumulate continuous swim wiggle phase in CUSTOM.z (0..1) so the draw
	// shader never multiplies TIME by a changing speed (which caused jitter).
	float speed_norm = clamp(length(VELOCITY) / max(swim_speed_max * 1.4, 0.01), 0.2, 1.0);
	float tail_hz = mix(1.5, 3.0, speed_norm);
	CUSTOM.z = fract(CUSTOM.z + DELTA * tail_hz);
}
