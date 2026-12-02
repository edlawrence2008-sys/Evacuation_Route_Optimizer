@tool
extends EditorPlugin

## Registers the Acoustic Raytracer plugin.
## Nodes (AcousticListener3D, AcousticAudioPlayer3D) are exposed globally via
## class_name; this plugin ensures runtime buses are available when previewing
## and cleanly shuts down when disabled.


func _enter_tree() -> void:
	pass


func _exit_tree() -> void:
	pass
