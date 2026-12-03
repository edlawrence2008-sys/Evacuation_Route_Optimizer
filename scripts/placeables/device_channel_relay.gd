extends Node3D

## Wireless Channel Relay placeable.
## - Transmitter (TX): reads wire power and broadcasts ON/OFF to `channel`.
## - Receiver (RX): listens to `channel` and outputs ON/OFF onto connected wires.
## Press E in-world to toggle between TX and RX.

@export var description: String = (
	"Wirelessly transmits or receives binary wire signals over a named channel. "
	+ "Press E to toggle TX/RX mode."
)
@export var channel: String = "CH-1"
@export_enum("Transmitter", "Receiver") var mode: String = "Transmitter"

var _port: Node = null
var _powered_comp: Node = null
var _output_comp: Node = null
var _label: Label3D = null
var _led_mat: StandardMaterial3D = null
var _tx_on: bool = false


func _ready() -> void:
	_port = get_node_or_null("WirePort")
	_powered_comp = get_node_or_null("Powered")
	_output_comp = get_node_or_null("LogicOutput")
	_label = get_node_or_null("ChannelLabel") as Label3D

	var led := get_node_or_null("StatusLed") as MeshInstance3D
	if led != null:
		_led_mat = StandardMaterial3D.new()
		led.material_override = _led_mat

	if _powered_comp != null and _powered_comp.has_signal("powered_changed"):
		if not _powered_comp.is_connected("powered_changed", _on_tx_powered_changed):
			_powered_comp.connect("powered_changed", _on_tx_powered_changed)
		if "powered" in _powered_comp:
			_tx_on = bool(_powered_comp.get("powered"))

	var interactable := get_node_or_null("Interactable")
	if interactable != null and interactable.has_signal("interacted"):
		if not interactable.is_connected("interacted", _on_interacted):
			interactable.connect("interacted", _on_interacted)

	var cn := get_node_or_null("/root/ChannelNetwork")
	if cn != null and cn.has_signal("logic_channel_changed"):
		if not cn.is_connected("logic_channel_changed", _on_channel_changed):
			cn.connect("logic_channel_changed", _on_channel_changed)

	_apply_mode()


func _exit_tree() -> void:
	var cn := get_node_or_null("/root/ChannelNetwork")
	if cn != null:
		if cn.has_signal("logic_channel_changed") and cn.is_connected("logic_channel_changed", _on_channel_changed):
			cn.disconnect("logic_channel_changed", _on_channel_changed)
		if cn.has_method("clear_channel_transmitter"):
			cn.call("clear_channel_transmitter", channel, get_instance_id())


func collect_save_state() -> Dictionary:
	return {
		"channel": channel,
		"mode": mode,
	}


func restore_save_state(state: Dictionary) -> void:
	if state.has("channel"):
		channel = String(state["channel"])
	if state.has("mode"):
		mode = String(state["mode"])
	_apply_mode()


func _on_interacted(_actor: Node) -> void:
	mode = "Receiver" if mode == "Transmitter" else "Transmitter"
	_apply_mode()
	var wn := get_node_or_null("/root/WireNetwork")
	if wn != null and wn.has_method("force_rebuild_and_evaluate"):
		wn.call("force_rebuild_and_evaluate")


func _on_tx_powered_changed(value: bool) -> void:
	_tx_on = value
	if mode == "Transmitter":
		_sync_transmitter()


func _on_channel_changed(ch: String, _powered: bool) -> void:
	if mode == "Receiver" and ch == channel.strip_edges():
		_sync_receiver()


func _apply_mode() -> void:
	var is_tx: bool = (mode == "Transmitter")
	if _label != null:
		_label.text = "%s: %s" % ["TX" if is_tx else "RX", channel]

	if _port != null:
		_port.set("role", 0 if is_tx else 1)
		_port.set("target_component_path", NodePath("../Powered") if is_tx else NodePath("../LogicOutput"))

	var cn := get_node_or_null("/root/ChannelNetwork")
	if is_tx:
		if _output_comp != null and _output_comp.has_method("set_output"):
			_output_comp.call("set_output", false)
		_sync_transmitter()
	else:
		if cn != null and cn.has_method("clear_channel_transmitter"):
			cn.call("clear_channel_transmitter", channel, get_instance_id())
		_sync_receiver()


func _sync_transmitter() -> void:
	var cn := get_node_or_null("/root/ChannelNetwork")
	if cn != null and cn.has_method("set_channel_transmitter"):
		cn.call("set_channel_transmitter", channel, get_instance_id(), _tx_on)
	_update_led(_tx_on)


func _sync_receiver() -> void:
	var cn := get_node_or_null("/root/ChannelNetwork")
	var on: bool = bool(cn.call("get_channel_powered", channel)) if (cn != null and cn.has_method("get_channel_powered")) else false
	if _output_comp != null and _output_comp.has_method("set_output"):
		_output_comp.call("set_output", on)
	_update_led(on)


func _update_led(on: bool) -> void:
	if _led_mat == null:
		return
	if on:
		_led_mat.albedo_color = Color(0.25, 0.9, 1.0, 1.0)
		_led_mat.emission_enabled = true
		_led_mat.emission = Color(0.2, 0.85, 1.0, 1.0)
		_led_mat.emission_energy_multiplier = 1.5
	else:
		_led_mat.albedo_color = Color(0.15, 0.25, 0.35, 1.0)
		_led_mat.emission_enabled = true
		_led_mat.emission = Color(0.1, 0.2, 0.3, 1.0)
		_led_mat.emission_energy_multiplier = 0.25
