extends Node3D

## Placeable TNT block. Press E to light the fuse, ignite it with the Fire Tool,
## hit it with a thrown bomb, trigger it via a nearby explosion, or wire a
## logic signal to its blue Input terminal to detonate remotely.

const ExplosionEffectScript := preload("res://scripts/components/actions/explosion_effect.gd")
const AcousticPlayerScript := preload("res://addons/acoustic_raytracer/acoustic_audio_player_3d.gd")

@export var description: String = (
	"Placeable TNT explosive block. Press E to light the fuse, ignite with the "
	+ "Fire Tool, or wire a logic signal to the blue Input terminal. Blasts "
	+ "carve terrain, damage entities, and trigger nearby TNT chain reactions."
)
@export_range(0.1, 15.0, 0.1) var fuse_time: float = 2.5
@export_range(1.0, 24.0, 0.5) var blast_radius: float = 5.0
@export_range(0.0, 12.0, 0.25) var terrain_radius: float = 2.5
@export_range(0.0, 500.0, 5.0) var damage: float = 120.0
@export var instant_logic_detonate: bool = false

var _explosive: ExplosiveComponent = null
var _body_mesh: MeshInstance3D = null
var _spark_mesh: MeshInstance3D = null
var _spark_light: OmniLight3D = null
var _fuse_audio: AudioStreamPlayer3D = null
var _flash_mat: StandardMaterial3D = null
var _base_body_mat: Material = null
var _flash_timer: float = 0.0
var _flash_on: bool = false


func _ready() -> void:
	_explosive = get_node_or_null("Explosive") as ExplosiveComponent
	_body_mesh = get_node_or_null("Visuals/Body") as MeshInstance3D
	_spark_mesh = get_node_or_null("Visuals/FuseSpark") as MeshInstance3D
	_spark_light = get_node_or_null("Visuals/SparkLight") as OmniLight3D

	if _body_mesh != null:
		_base_body_mat = _body_mesh.get_active_material(0)
	_flash_mat = StandardMaterial3D.new()
	_flash_mat.albedo_color = Color(1.0, 0.96, 0.88)
	_flash_mat.emission_enabled = true
	_flash_mat.emission = Color(1.0, 0.92, 0.78)
	_flash_mat.emission_energy_multiplier = 2.4

	if _spark_mesh != null:
		_spark_mesh.visible = false
	if _spark_light != null:
		_spark_light.visible = false

	_apply_config()

	if _explosive != null:
		_explosive.armed.connect(_on_armed)
	set_process(false)


func _apply_config() -> void:
	if _explosive != null:
		_explosive.fuse_time = fuse_time
		_explosive.radius = blast_radius
		_explosive.terrain_radius = terrain_radius
		_explosive.damage = damage
	var logic := get_node_or_null("LogicExplosive")
	if logic != null and "instant_detonate" in logic:
		logic.set("instant_detonate", instant_logic_detonate)


func _on_armed() -> void:
	set_process(true)
	if _spark_mesh != null:
		_spark_mesh.visible = true
	if _spark_light != null:
		_spark_light.visible = true

	var inter := get_node_or_null("Interactable") as InteractableComponent
	if inter != null:
		inter.is_enabled = false

	if _fuse_audio == null:
		_fuse_audio = AcousticPlayerScript.new()
		_fuse_audio.stream = ExplosionEffectScript.get_fuse_stream()
		_fuse_audio.max_distance = 24.0
		_fuse_audio.volume_db = -6.0
		add_child(_fuse_audio)
	_fuse_audio.play()


func _process(delta: float) -> void:
	if _explosive == null or not _explosive.is_armed():
		set_process(false)
		return

	var progress := _explosive.get_fuse_progress()
	# Flash faster as detonation approaches.
	var interval := lerpf(0.24, 0.045, progress)
	_flash_timer += delta
	if _flash_timer >= interval:
		_flash_timer = 0.0
		_flash_on = not _flash_on
		if _body_mesh != null:
			_body_mesh.material_override = _flash_mat if _flash_on else null

	# Subtle swell right before detonation.
	var visuals := get_node_or_null("Visuals") as Node3D
	if visuals != null:
		var pulse := 1.0 + progress * 0.14 + (0.04 if _flash_on else 0.0)
		visuals.scale = Vector3.ONE * pulse

	if _spark_light != null:
		_spark_light.light_energy = 2.5 if _flash_on else 1.2


func collect_save_state() -> Dictionary:
	return {
		"fuse_time": fuse_time,
		"blast_radius": blast_radius,
		"terrain_radius": terrain_radius,
		"damage": damage,
		"instant_logic_detonate": instant_logic_detonate,
	}


func restore_save_state(state: Dictionary) -> void:
	if state.has("fuse_time"):
		fuse_time = float(state["fuse_time"])
	if state.has("blast_radius"):
		blast_radius = float(state["blast_radius"])
	if state.has("terrain_radius"):
		terrain_radius = float(state["terrain_radius"])
	if state.has("damage"):
		damage = float(state["damage"])
	if state.has("instant_logic_detonate"):
		instant_logic_detonate = bool(state["instant_logic_detonate"])
	_apply_config()
