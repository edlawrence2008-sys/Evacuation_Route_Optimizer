# Cheap Kinesis NPCs — a three-role ecosystem

A small, dependency-free ecosystem built on the existing cheap wanderer. It is
designed for **hundreds to ~1000 animals** and uses **kinesis** rather than
pathfinding: animals have no stimulus field, no target search, and never steer
toward food. Food is found only by proximity.

## Roles and food web

```
corpse ──> producer ──> grazer (normal animal) ──> hunter
             ^                                        |
             └──────────── dead bodies ───────────────┘
```

| Scene | Role group | Eats | Cap |
| --- | --- | --- | --- |
| `env_animal_producer.tscn` | `producer` | `corpse` | 350 |
| `env_animal.tscn` | `grazer` | `producer` | 500 |
| `env_animal_hunter.tscn` | `hunter` | `grazer` | 150 |

The `animal` group is capped at 1000. Grazers also join `prey`; hunters join
`predator` so grazers can treat them as a scare group.

## Kinesis

Kinesis is the whole movement model:

- `hunger = 1 - energy / max_energy`
- `fear = uncomfortability` (cached scare-group check, as before)
- `food_calm = 1 - nearest_food_distance / food_calm_radius`
- `hunger_drive = hunger * (1 - food_calm * food_calm_strength)`
- `drive = max(fear, hunger_drive)`
- `speed = base_speed + (max_speed - base_speed) * drive`
- `sway_amplitude = max_sway_angle * (1 + drive * kinesis_sway_gain)`
- `sway_rate = sway_frequency * (1 + drive * kinesis_turn_gain)`

A well-fed, calm animal is slow and turns gently. A hungry or scared animal
speeds up and oscillates harder. **The normal animal also reads local food
proximity**: within 3.5 m of a producer its drive is reduced by up to 40%, so it
visibly settles into a plant patch. Fear still overrides the calm — the grazer
re-checks an 8 m scare radius and ramps fear at 4/s, so it sprints if a hunter
arrives. That is all the “AI” there is: the body’s own energy state and the
nearest food/predator are the stimulus. No per-animal target memory is kept.

The grazer and hunter share the same movement and energy rules; only the grazer
uses local food calming. The producer has no metabolism, so it is almost always
in favourable conditions and stays a slow slider; its speed range is
deliberately tiny (`0.15–1.0`).

## Energy model

Every animal has one `energy` float.

- **Eating** is proximity-only. Producers consume a corpse outright. Grazers
  and hunters bite a target in their food group for `eat_damage` and gain
  `food_energy`, with an `eat_interval` cooldown.
- **Primary production**: producers gain `passive_energy_rate` energy per
  second, like plants.
- **Metabolism**: consumers lose `metabolism_rate` energy per second. At zero
  energy a `starve_time` countdown starts; when it expires the animal dies and
  drops a corpse.
- **Lifespan**: every animal has a randomised natural lifespan. This is a
  constant per-capita death rate and is what stops a predator population from
  sitting at its cap forever after the prey is gone.
- **Corpses** are plain `Node3D`s in the `corpse` group. They live for 30 s
  and are recycled by producers; they have no physics or AI.
- **Breeding**: `energy >= breed_energy`, `breed_cooldown` elapsed, and the
  per-role/global caps allow it. The offspring starts with `start_energy`, so
  newborns are hungry and therefore fast — a cheap dispersal mechanism.

## Why this settles: the maths

Let `A` be the play area, `R` the eat radius, `v` the speed, and `N` the number
of food animals. A randomly moving eater sweeps:

```
E = 2 * R * v * N / A          encounters per second
```

With an eat cooldown `T` (handling time), the actual bite rate is the Holling
type II response:

```
B = E / (1 + E * T)
```

For a consumer with food energy `e`, maintenance `m`, breed cost `B_breed`, and
natural death rate `d`, the equilibrium condition is:

```
e * B = m + B_breed * (d + predation death rate)
```

The type II response is the first stabiliser: at high food density `B`
saturates, so the consumer cannot convert an unlimited food supply into
unlimited offspring.

The second stabiliser is kinesis. Because `v` rises when energy is low, the
encounter rate is a negative feedback:

```
low food -> high hunger -> higher v -> more encounters -> energy recovers
high food -> low hunger -> lower v -> fewer encounters -> less overgrazing
```

The third is the natural lifespan, which gives every level a constant loss term
instead of an immortal top predator. The hard per-role caps are the final safety
net, not the primary control.

### Chosen rates

These are the values in the three placeables. They come from a 2D stochastic
agent model of the same rules (not a Godot run) with a 120 m × 120 m toroidal
area, `dt = 0.2 s`, and 1800 s of simulated time.

| Parameter | Producer | Grazer | Hunter |
| --- | --- | --- | --- |
| Health | 6 | 5 | 8 |
| Speed range | 0.15–1.0 | 1.0–8.0 | 1.5–7.0 |
| Food-calm radius / strength | — | 3.5 m / 0.4 | — |
| Eat radius | 1.5 | 1.1 | 1.1 |
| Bite damage | — | 1.0 | 1.5 |
| Bite interval | 1.0 | 1.5 | 1.5 |
| Food energy per bite | — | 1.0 | 3.0 |
| Passive energy | 0.12/s | — | — |
| Metabolism | — | 0.008/s | 0.015/s |
| Start / max energy | 0 / 4 | 1.5 / 6 | 3 / 12 |
| Breed energy / cooldown | 2 / 20 s | 6 / 45 s | 12 / 60 s |
| Corpse energy | 3.0 | 2.0 | 4.0 |
| Lifespan | 300 s | 180 s | 240 s |
| Role cap | 350 | 500 | 150 |

The resulting bites-to-kill are 6 producer bites per grazer kill and 4 grazer
bites per hunter kill. Hunters are not eaten in this three-role web, so their
8 health only matters to the player.

### Model result

Starting from a full mix and from a tiny seed, the stochastic model kept all
three roles alive for 30 minutes of simulated time:

```
seed 250 / 300 / 80    ->  ~350 producers, 150 hunters,
                           grazers oscillating ~240–500
                           total ~740–1000, ~150–250 corpses
seed  40 /  30 / 10    ->  grows to ~1000, then settles into the same band
```

No role went extinct. The grazer oscillation is the expected predator–prey
cycle; the caps, satiation, kinesis, and lifespan keep it bounded. Producers
and hunters tend to sit at their caps because primary production and predation
are cheap; grazers oscillate below their cap.

## Placeables

All are under `scenes/placeables/env/` and are picked up automatically by the
HUD catalog.

| Scene | Role | Notes |
| --- | --- | --- |
| `env_animal_producer.tscn` | Producer | Slow slider, passive energy, eats corpses |
| `env_animal.tscn` | Grazer | The normal animal; slows in producer patches, sprints when scared |
| `env_animal_hunter.tscn` | Hunter | Same kinesis rules, larger body, eats grazers |

## Tuning

| Export | Effect |
| --- | --- |
| `role` | `GRAZER`, `PRODUCER`, or `HUNTER` |
| `base_speed` / `max_speed` | Kinesis speed range |
| `kinesis_sway_gain` / `kinesis_turn_gain` | How much hunger/fear increases turning |
| `food_calm_radius` / `food_calm_strength` | Local food-proximity slowdown |
| `eat_radius` / `eat_interval` | Encounter reach and satiation |
| `eat_damage` / `food_energy` | Damage per bite and energy reward |
| `passive_energy_rate` | Producer primary production |
| `metabolism_rate` / `starve_time` | Consumer upkeep and starvation grace |
| `breed_energy` / `breed_cooldown` | Reproduction cost and rate limit |
| `lifespan` / `lifespan_variation` | Natural turnover |
| `role_population_cap` / `ecosystem_population_cap` | Hard safety limits |

If a level is much larger than 120 m × 120 m, animals will be hungry more often
and the kinesis speed will sit near its maximum; lower `base_speed` or raise
`max_speed` to move the equilibrium. If a level is much denser, lower the caps
or raise `breed_energy`.

The local food-calm layer is deliberately mild (`0.4` over `3.5 m`). Raising
`food_calm_strength` makes grazers linger in plant patches and easier for
hunters to catch; the grazer's fast fear response is what compensates. Keep it
near `0.4` for the current balance, or raise the grazer's `max_speed`/fear rate
if you want a stronger visual slowdown.

## Implementation notes

- `_find_food()` uses one shared spatial hash per food group, rebuilt at most
  every `FOOD_GRID_REFRESH_FRAMES` physics frames.
- Scare detection uses a second shared spatial hash, so a grazer only checks
  nearby hunters instead of the whole hunter group.
- Group counts for the caps use a shared cache and are bumped on every birth.
- Producers disable vision checks and idle; hunters disable idle. Both still
  use the same kinesis movement block.
- Existing wander, flee, idle, jump, kinesis-grab, and distance-LOD behaviour is
  unchanged; the ecosystem is an extra block in `_physics_process`.
