# Third-party notices and licence map

Evacuation Route Optimizer is **split-licensed**:

| Part | Licence | File |
|---|---|---|
| Original source code and project-authored data | MIT No Attribution (MIT-0) | [`LICENSE`](LICENSE) |
| Original art, models, textures and audio | CC BY 4.0 | [`ASSETS-LICENSE.md`](ASSETS-LICENSE.md) |
| Third-party addons, fonts, referenced code and the engine | Their own licences | This file |
| Realistic NPC sprites of real people | All rights reserved, not licensed | [`textures/NPC/ALL-RIGHTS-RESERVED.md`](textures/NPC/ALL-RIGHTS-RESERVED.md) |

The MIT-0 and CC BY 4.0 grants apply only to work owned by the project author.
Nothing in this repository relicenses a third-party component. Where a third-party
licence is stricter than the project licence, **that third-party licence controls**.

## Engine

- **Godot Engine 4.7.2** — MIT Licence.
  Copyright (c) 2014-present Godot Engine contributors.
  Copyright (c) 2007-2014 Juan Linietsky, Ariel Manzur.
  https://godotengine.org/license

## Fonts

See [`font/LICENSES.md`](font/LICENSES.md) and [`font/OFL.txt`](font/OFL.txt).

- **Dogica / Dogica Pixel** — Roberto Mocci, SIL Open Font License 1.1.
  The fonts stay under the OFL and may not be sold on their own.
- **7:12 Serif** — Christian Munk, CC BY-SA 3.0. Modifications of the font file
  must stay under CC BY-SA 3.0.

The fonts are **not** covered by the project's CC BY 4.0 asset grant.

## Addons

| Addon | Author / licence | Terms | Licence file |
|---|---|---|---|
| `addons/acoustic_raytracer` | Ed Lawrence Zenarosa — original project code | MIT-0 (root `LICENSE`) | — |
| `addons/cheap_kinesis_based_npcs` | Ed Lawrence Zenarosa — original project code | MIT-0 (root `LICENSE`) | — |
| `addons/content_generators` | Ed Lawrence Zenarosa — original project code | MIT-0 (root `LICENSE`) | — |
| `addons/cubic_worlds` | Ed Lawrence Zenarosa — original project code | MIT-0 (root `LICENSE`) | — |
| `addons/legacy_heightfield_water` | Ed Lawrence Zenarosa — archived project code | MIT-0 (root `LICENSE`) | — |
| `addons/legacy_water` | Ed Lawrence Zenarosa — archived project code | MIT-0 (root `LICENSE`) | — |
| `addons/copy_all_errors` | smartmita — MIT | Keep the copyright and permission notice | `addons/copy_all_errors/LICENSE` |
| `addons/crt` | PosiNorth (nofacer) — MIT, Copyright (c) 2025 PosiNorth | Keep the copyright and permission notice | `addons/crt/LICENSE` |
| `addons/day_and_night_cycle` | Max "maetzedev" Maetze — MIT, Copyright (c) 2025 Max Maetze | Keep the copyright and permission notice | `addons/day_and_night_cycle/LICENSE` |
| `addons/EmacEArtStylizedGrass` | EmacEArt (Maciej) — custom asset licence | Use in a project allowed; **resale/redistribution of the assets themselves is not** | `addons/EmacEArtStylizedGrass/LICENSE.txt` |
| `addons/stylized_toon_lite` | TinyLanternDev — custom asset licence, Copyright (c) 2026 TinyLanternDev | Use in a game allowed; **do not redistribute the source, modified or not**, in a repository or template; attribution appreciated but not required | `addons/stylized_toon_lite/LICENSE.txt` |

### Redistribution warning

`addons/EmacEArtStylizedGrass` and `addons/stylized_toon_lite` both forbid passing
their files on to other people. If this repository or a source archive is published,
those two addons must be **removed** before publication, or the author must give
permission. Compiled builds of the game may include them.

## Referenced code and code samples

Attribution is kept because these licences require it or the project chooses to
credit them:

| Component | Author | Licence | Use |
|---|---|---|---|
| **GoldGdt** | ratmarrow | MIT | Step/trace reference |
| **Q_Move** | Btan2 | MIT | Trace reference |
| **Godot-Math-Lib** | sinewave | MIT | Trace expansion |
| **SimpleFPSController** | MajikayoGames | CC0 1.0 | Stairs |

## Art, models and textures

The main-project block textures, block/placeable/device models, `Member` model,
UI/Consul art, environment art and level design are original work by
**Ed Lawrence Zenarosa** and are covered by [`ASSETS-LICENSE.md`](ASSETS-LICENSE.md),
**except** the realistic NPC sprites in `textures/NPC/`, which are excluded (see
above).

The Kenney models bundled with `addons/stylized_toon_lite/examples/` are CC0 1.0
(https://kenney.nl); see that addon's own credits.

## Audio

- **Music:** none is bundled at present. Add replacement tracks to the `music` array
  in [`resources/credits/credits.json`](resources/credits/credits.json) and give each
  entry a real licence/source field.
- **Sound effects:** original project audio by Ed Lawrence Zenarosa unless a file's
  own notice says otherwise.

## Research references

The simulation and optimiser references are listed in
[`resources/credits/credits.json`](resources/credits/credits.json) (in-game Credits
screen) and in
[`docs/Research paper/Group 7 CAPSTONE STEM.md`](<docs/Research paper/Group 7 CAPSTONE STEM.md>).
They are cited for scholarship; no code or assets are licensed from them.
