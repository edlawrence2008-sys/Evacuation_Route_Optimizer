# Cheap Kinesis NPCs — BEAM-style ecosystem

A small, dependency-free food web built on the existing cheap wanderer. It is
designed for **hundreds to ~1000 animals** and deliberately avoids micro-
controller style pathfinding: no stimulus field, no target search, no steering
toward food.

## Food web

```
corpse ──eaten by──> producer ──eaten by──> herbivore ──eaten by──> predator
                        ^                       |                       |
                        |                       v                       v
                        └──── eaten by ──── omnivore (boar) ───── eats ─┘
```

- Producers eat corpses.
- Herbivores eat producers.
- Omnivores (boars) eat producers and predators.
- Predators eat herbivores and omnivores.

| Eats | Producer | Herbivore | Omnivore | Predator |
| --- | --- | --- | --- | --- |
| Food groups | `corpse` | `producer` | `producer` + `predator` | `herbivore` + `omnivore` |
| Role group | `producer` | `herbivore` | `omnivore` | `predator` |
| Corpse value | 3.5 | 1.5–4.0 | 4.0 | 2.5–4.0 |

Herbivores and omnivores also join the `prey` group. Every animal joins
`animal`, and dead animals become `corpse` nodes.

## BEAM mapping

| Real BEAM concept | In-game role |
| --- | --- |
| Sitter / slider | **Producer**: a slow ground-hugging body that grazes corpses and buds offspring. It never flees or hunts. |
| Wanderer / obstacle turner | **Herbivore**: the original wander/idle/flee behaviour, plus eating producers it happens to touch. |
| Heavy forager | **Omnivore**: the boar wanders like a herbivore, eats producers, and bites predators that run into it. |
| Straight-line beam runner | **Predator**: runs in a straight line at `beam_speed`, turns only at walls or ledges, and eats herbivores or omnivores that come within `eat_radius`. |

There is **no stimulus array and no target seeking**. Food is found with a
proximity test against a shared spatial hash, and the animal is never turned
toward it. The existing `uncomfortability` value still works as the cheap
orthokinetic fear response.

## Energy model

Every animal tracks a single `energy` float.

- **Feeding** is proximity-only. A producer consumes a corpse outright and adds
  the corpse's `energy`. Herbivores, omnivores, and predators bite animals in
  any of their food groups for `eat_damage` and gain `food_energy` per bite.
- **Primary production**: producers gain `passive_energy_rate` energy per second
  (like plants). This keeps the base of the chain alive before the first corpse
  exists and lets a population recover after a crash.
- **Metabolism**: consumers lose `metabolism_rate` energy per second. At zero
  energy a `starve_time` countdown starts; when it expires the animal dies and
  drops a corpse. Producers do not starve.
- **Corpses** have no physics or AI. They are a `Node3D` in the `corpse` group,
  live for `lifetime` seconds, and are recycled by producers.

## Breeding

An animal breeds when all of these are true:

1. `energy >= breed_energy`
2. `_breed_cooldown_left <= 0`
3. the role group is below `role_population_cap`
4. the `animal` group is below `ecosystem_population_cap`

A breed spends `breed_energy`, starts `breed_cooldown`, and instantiates the
animal's own `scene_file_path` next to the parent. Newborns start with the
scene's `start_energy`, not the parent's remaining energy.

The caps are checked through a shared, briefly cached group count that is bumped
on every birth, so a burst of simultaneous breeding cannot overshoot by hundreds
of animals.

## Death

`HealthComponent.health_depleted` (or starvation) marks the animal dead, spawns
`corpse.tscn` at its position with the animal's `corpse_energy`, and frees the
body. The corpse is what feeds the next producer.

## Placeables

All live in `scenes/placeables/env/` and are picked up automatically by the HUD
catalog.

| Scene | Role | Scale | Health | Speed | Notes |
| --- | --- | --- | --- | --- | --- |
| `env_animal.tscn` | Herbivore | 1.0 | 5 | 1.5–8.0 | Generic herbivore, cap 500 |
| `env_animal_producer.tscn` | Producer | 0.5 | 4 | 0.35–0.9 | Eats corpses, passive energy, cap 350 |
| `env_animal_hare.tscn` | Herbivore | 0.45 | 2 | 2.4–9.5 | Fast, cap 500 |
| `env_animal_deer.tscn` | Herbivore | 0.95 | 6 | 1.8–8.5 | Large, cap 500 |
| `env_animal_boar.tscn` | Omnivore | 0.8 | 10 | 1.2–6.0 | Eats producers and predators, cap 500 |
| `env_animal_wolf.tscn` | Predator | 0.85 | 8 | beam 7.0 | Green-toothed beam runner, cap 150 |
| `env_animal_fox.tscn` | Predator | 0.55 | 4 | beam 8.0 | Small fast beam runner, cap 150 |

Per-role caps: **350 producers, 500 herbivores, 500 omnivores, 150 predators**.
The global `animal` cap of 1000 is the real ceiling.

## Tuning knobs

| Export | Purpose |
| --- | --- |
| `eat_radius` | How close food must be. Larger means more feeding, not more chasing. |
| `eat_interval` | Seconds between bites. |
| `eat_damage` / `food_energy` | How fast prey dies and how much energy a bite gives. |
| `is_omnivore` | Adds the `omnivore` role and a producer + predator diet (boar). |
| `passive_energy_rate` | Producer-only primary production. Lower = slower population growth. |
| `metabolism_rate` | Consumer upkeep. Higher = faster starvation and stronger predator-prey swings. |
| `starve_time` | Grace period at zero energy before starvation death. |
| `breed_energy` / `breed_cooldown` | Cost and rate limit for reproduction. |
| `role_population_cap` / `ecosystem_population_cap` | Hard population limits. |
| `beam_speed` | Predator straight-run speed. |

A full 1000-animal headless run (350 producers, a 500-animal hare/deer/boar
mix, and 150 wolf/fox predators) held roughly 940–990 animals for 30 s with
145–183 corpses alive and about 12–15 ms of physics work per frame on the test
machine. Reduce `lod_max_stride`/cap values if the target machine is slower.

## Implementation notes

- `_find_food()` uses one spatial hash per food group, rebuilt at most every
  `FOOD_GRID_REFRESH_FRAMES` physics frames and shared by every eater. Omnivores
  and predators scan two groups, so they pay for one extra small lookup.
- Group counts for the caps use the same shared-cache approach.
- Producers disable vision checks and idle; predators disable idle and the
  wander sway, so their update is only probes + a straight move.
- Existing wander, flee, idle, jump, kinesis-grab, and distance-LOD behaviour is
  unchanged; the ecosystem is an extra block in `_physics_process`.
