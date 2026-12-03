# Stylized Toon & Outline Suite — Lite Edition

This is the free **Lite** edition of **Stylized Toon & Outline Suite for Godot 4** (`res://addons/stylized_toon_lite/`). It includes a standalone two-tone cel shader and an inverted-hull outline shader with a constant pixel width that run in Forward+, Mobile, and Compatibility (web).

## What Is Included in Lite

- `res://addons/stylized_toon_lite/toon_lite.gdshader` — Standalone cel-shaded surface shader (`albedo`, `albedo_texture`, `band_count` 1..2, `band_softness`, `light_wrap`, `shadow_color`) with clean thresholded cast shadows and point-light support.
- `res://addons/stylized_toon_lite/toon_outline_lite.gdshader` — Standalone inverted-hull clip-space outline shader (`outline_color`, `outline_width` in pixels).
- `res://addons/stylized_toon_lite/toon_lite_red.tres` and `res://addons/stylized_toon_lite/toon_lite_green.tres` — Ready-to-use `ShaderMaterial` presets with `next_pass` outlines preconfigured.
- `res://examples_lite/lite_demo.tscn` (`res://examples_lite/lite_demo.gd`) — Self-contained showcase scene with geometric primitives and 3 CC0 Kenney props.

## How to Use

1. Copy `addons/stylized_toon_lite/` into your project's `res://addons/stylized_toon_lite/` folder.
2. Assign `res://addons/stylized_toon_lite/toon_lite_red.tres` (or create a `ShaderMaterial` with `res://addons/stylized_toon_lite/toon_lite.gdshader`) to your `MeshInstance3D`.
3. For outlines, assign a `ShaderMaterial` using `res://addons/stylized_toon_lite/toon_outline_lite.gdshader` into the base material's **Next Pass** slot.

## Lite vs. Full Comparison

| Feature | Lite (Free) | Full Suite |
|---|---|---|
| Cel-shaded surface shader | 1–2 lit bands | 1–5 lit bands + custom 1D `ramp_texture` |
| Hand-painted world-space edge noise | — | Yes (`edge_noise_amount`, `edge_noise_scale`) |
| Comic halftone dot pattern | — | Yes (`halftone_strength`, `halftone_size`, `halftone_angle`) |
| Stylized specular & Fresnel rim light | — | Yes (with lit-side mask `rim_lit_only`) |
| Normal maps, vertex colors, emission | — | Yes |
| Clip-space pixel outlines | Fixed pixel width along `NORMAL` | Distance falloff + surface color tinting + wind sync |
| `ToonOutlineBaker` (gap-free hard corners) | — | Yes (bakes smoothed normals into `CUSTOM0`) |
| Anime foliage shader (`toon_foliage`) | — | Yes (spherized canopy normals, height gradient, wind sway) |
| Stylized toon water (`toon_water`) | — | Yes (stepped depth, breathing shore foam, cel ripple lines) |
| Two-color distance haze & paper-cut depth | — | Yes (shared across surfaces, water, and outlines) |
| `ToonStyle` & `ToonScene` (1-click scene restyle) | — | Yes (drives materials, sky, ambient light, sun, and web exposure) |
| `ToonConverter` (automatic glTF/FBX setup) | — | Yes (material palette, foliage AABB setup, outline baking) |
| Included styles & full showcase scenes | 2 material presets, 1 mini scene | 3 complete `ToonStyle` presets + 3 full showcase scenes + live UI demo |

## Credits & Disclosure

- 3D models in `res://examples/assets/` are by Kenney (`www.kenney.nl`), released under CC0 1.0 (see `res://examples/assets/CREDITS.md`).
- Parts of this pack were made with the help of AI tools (Claude). All shaders were tested in Godot 4.7.2.
- Support & Full version: **TinyLanternDev** on itch.io.
