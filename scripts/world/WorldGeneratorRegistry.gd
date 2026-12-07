class_name WorldGeneratorRegistry
extends RefCounted

## Single source of truth for the world generators exposed by the UI.
##
## Add a generator here and it appears in the New Map > World Settings
## dropdown automatically. A generator must extend `WorldGenerator`, have a
## stable `get_id()` and support `apply_params()`.

const FLAT_GENERATOR = preload("res://scripts/world/FlatGenerator.gd")
const HEIGHTMAP_GENERATOR = preload(
	"res://scripts/world/HeightmapTerrainGenerator.gd"
)
const TECTONIC_GENERATOR = preload(
	"res://scripts/world/TectonicWorldGenerator.gd"
)
const PNG_MAP_GENERATOR = preload(
	"res://scripts/world/PngMapGenerator.gd"
)
const CUBIC_GENERATOR = preload(
	"res://addons/cubic_worlds/CubicPlanetGenerator.gd"
)
const WRAP_GENERATOR = preload(
	"res://addons/cubic_worlds/WrapWorldGenerator.gd"
)
const UPRIGHT_CUBE_GENERATOR = preload(
	"res://addons/cubic_worlds/UprightCubeGenerator.gd"
)

const ENTRIES: Array[Dictionary] = [
	{
		"id": "flat_v1",
		"label": "Flat Platform",
		"description": "The authored 10 x 8 starter platform, generated through the recipe API.",
		"sizes": false,
		"default_size": "small",
	},
	{
		"id": "heightmap_v1",
		"label": "Heightmap Terrain",
		"description": "Bounded FBM/ridge terrain with a hard one-block slope and half-step risers.",
		"sizes": true,
		"default_size": "medium",
	},
	{
		"id": "tectonic_v1",
		"label": "Tectonic 3D Terrain",
		"description": "Bounded 3D density-graph continents, folded mountain chains, biomes, strata, caves, and underground rivers.",
		"sizes": true,
		"default_size": "medium",
	},
	{
		"id": "wrap_world_v1",
		"label": "Wraparound World (Torus)",
		"description": "100% upright circumnavigable world with seamless East-West and North-South wraparound for player & NPCs.",
		"sizes": true,
		"default_size": "medium",
	},
	{
		"id": "upright_cube_v1",
		"label": "Upright Cube (6 Faces)",
		"description": "Six separate upright faces with standard gravity and seamless 90-degree edge crossings for player & NPCs.",
		"sizes": true,
		"default_size": "medium",
	},
	{
		"id": "cubic_v1",
		"label": "Cubic World (3D Planet)",
		"description": "True 3D 6-faced cube planet floating in space with optional 6-direction gravity toggle.",
		"sizes": true,
		"default_size": "medium",
	},
	{
		"id": "png_map_v1",
		"label": "PNG Map",
		"description": "Imports a PNG as terrain: pixel colours choose blocks or brightness sets height, with a configurable blocks-per-pixel scale.",
		"sizes": false,
		"default_size": "medium",
	},
]


static func all() -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	for entry: Dictionary in ENTRIES:
		result.append(entry.duplicate(true))
	return result


static func find(generator_id: String) -> Dictionary:
	for entry: Dictionary in ENTRIES:
		if String(entry.get("id", "")) == generator_id:
			return entry.duplicate(true)
	return {}


static func label(generator_id: String) -> String:
	var entry := find(generator_id)
	if entry.is_empty():
		return generator_id if not generator_id.is_empty() else "Procedural"
	return String(entry.get("label", generator_id))


static func supports_sizes(generator_id: String) -> bool:
	return bool(find(generator_id).get("sizes", false))


static func default_size(generator_id: String) -> String:
	return String(find(generator_id).get("default_size", "medium"))


## Instantiates the generator resource for an id, or null when unknown.
static func create(generator_id: String) -> WorldGenerator:
	match generator_id:
		"flat_v1":
			return FLAT_GENERATOR.new()
		"heightmap_v1":
			return HEIGHTMAP_GENERATOR.new()
		"tectonic_v1":
			return TECTONIC_GENERATOR.new()
		"wrap_world_v1":
			return WRAP_GENERATOR.new()
		"upright_cube_v1":
			return UPRIGHT_CUBE_GENERATOR.new()
		"cubic_v1":
			return CUBIC_GENERATOR.new()
		"png_map_v1":
			return PNG_MAP_GENERATOR.new()
		_:
			return null
