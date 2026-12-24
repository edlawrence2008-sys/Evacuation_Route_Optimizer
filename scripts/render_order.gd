class_name RenderOrder
extends RefCounted

## Single source of truth for 3D transparent `render_priority` bands and
## coplanar `sorting_offset` values across the entire project.
##
## Rules:
## 1. Never hardcode raw integer `render_priority` values in gameplay scripts.
## 2. All world-space depth-tested transparent effects (water, CTM glass, fire,
##    smoke, mist, 3D splashes, wind ribbons, beams) MUST share `WORLD_TRANSPARENT`
##    (0) so Godot's distance sorter decides front-to-back order.
## 3. Coplanar overlays on water (edge foam, ripples) stay at `WORLD_TRANSPARENT`
##    and use `sorting_offset` rather than raising `render_priority`, so they
##    still lose to closer glass windows.
## 4. Every `no_depth_test = true` material MUST sit in Band E (`XRAY_*`) or
##    Band F (`MENU_*`) so depth-tested effects never draw over X-ray overlays.

# Band A — Sky / background layers (behind all world transparents when camera is below clouds)
const CLOUDS_FAR: int = -12
const CLOUDS_NEAR: int = -10
# When the camera is ABOVE a cloud layer looking down at the world, that cloud
# layer sits in front of world water/CTM glass and must draw after Band C so
# clouds softly blend over world transparents instead of letting water/CTM
# pop through them.
const CLOUDS_ABOVE_NEAR: int = 2
const CLOUDS_ABOVE_FAR: int = 4

# Band B — Post-opaque screen-space / underwater passes (before water surface)
const UNDERWATER_CAUSTICS: int = -1

# Band C — World-space depth-tested transparents (ALL share 0 so distance wins)
const WORLD_TRANSPARENT: int = 0
# Camera-facing sorting bias (metres) for coplanar overlays on water surfaces.
const WATER_FOAM_SORTING_OFFSET: float = 0.15
const WATER_RIPPLE_SORTING_OFFSET: float = 0.20

# Band D — World-space depth-tested build previews (always legible over water/fire/glass)
const BUILD_GHOST: int = 10
const FACE_INDICATOR: int = 11

# Band E — X-ray / no_depth_test = true tool & debug overlays
const XRAY_FILL: int = 20
const XRAY_WIRE: int = 22
const XRAY_LABEL: int = 25

# Band F — 3D menu / pause UI overlays (no_depth_test = true)
const MENU_BG: int = 40
const MENU_CONTROLS: int = 42
const MENU_TEXT: int = 45
