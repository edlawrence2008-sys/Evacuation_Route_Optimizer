# Cubic & Circumnavigable Worlds Addon (`addons/cubic_worlds`)

Self-contained experimental voxel planet & circumnavigable world addon containing three world generators and runtime controllers:

1. **Cubic World (`cubic_v1`)** — `CubicPlanetGenerator.gd` + `CubeGravity.gd`
   - True 3D 6-faced cube planet with seamless 3D noise, optional edge rounding, crust thickness, and central bedrock core.
   - `cube_gravity_enabled` is a world-creation toggle (default **Off**). When enabled, `CubeGravity` drives 6-direction player gravity and zero-G space flight.

2. **Wraparound World (`wrap_world_v1`)** — `WrapWorldGenerator.gd` + `WorldWrapController.gd`
   - 100% upright (`-Y` gravity) periodic torus/cylinder world using seamless 4D torus noise.
   - Player, NPCs, A\* navigation, water, stairs, slabs, and the standard skydome all work natively.
   - Chunks outside the canonical `[-W/2, +W/2) × [-D/2, +D/2)` box mirror the wrapped terrain seamlessly so the horizon continues across the seam while `WorldWrapController` wraps the player and NPCs cleanly.

3. **Upright Cube World (`upright_cube_v1`)** — `UprightCubeGenerator.gd` + `WorldWrapController.gd`
   - Cubism-style 6-face planet stored as 6 separate upright (`+Y` up) regions spaced along `+X`, with seamless 3D cube-projected terrain and a seam-padding skirt around each face.
   - Every face uses standard `-Y` gravity (full NPC, A\*, water, and skydome compatibility). Crossing any of the 24 directed edges seamlessly teleports the player or NPC onto the adjacent face with exact 90°/180°/270° yaw and velocity rotation.
