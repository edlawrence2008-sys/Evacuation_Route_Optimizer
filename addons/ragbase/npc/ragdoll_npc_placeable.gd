extends Node3D
class_name RagdollNPCPlaceable

## Build-catalog wrapper for the procedural ragdoll NPC.
##
## The placeable system instantiates this root, positions it, then gives it a
## voxel-support check. The actual ragdoll NPC lives under the inherited
## ProceduralRagdollNPC child and captures its wander origin on its first
## physics tick, after this root has been positioned.

@export_multiline var description: String = (
	"A fully physical active-ragdoll NPC. It wanders around its placement "
	+ "point, stops and looks around, and uses procedural arm/leg/head IK."
)
@export var requires_voxel_below: bool = true
@export var grid_xz_offset: Vector2 = Vector2.ZERO
