# Legacy Heightfield Water (archived)

This addon archives the 2.5D tiled heightfield water implementation (`WaterWorld`)
for reference and parts.

## Contents

| File | Original |
|---|---|
| `legacy_heightfield_water_world.gd` | `scripts/world/water_world.gd` (`class_name LegacyHeightfieldWaterWorld`) |
| `shaders/legacy_heightfield_water_surface.gdshader` | `shaders/water_surface.gdshader` |
| `legacy_heightfield_water_tool_component.gd` | `scripts/useables/water_tool_component.gd` |

## Known limitations

- **Coarse 2 m heightfield cells**: Cannot represent overhangs, waterfalls, stacked
  water layers, or crisp voxel-scale rivers/streams.
- **Flat single-quad rendering**: No real wave displacement, no flow-aligned
  surface animation, and minimal depth/foam readability.
- **Limited simulation feel**: Pipe-model leveling at 10 Hz feels sluggish and
  unconvincing for active/moving water.
