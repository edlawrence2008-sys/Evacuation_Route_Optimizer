extends RichTextLabel

## Toggles with F4. Unified Evacuation Results overlay backed by EvacuationManager.

const OVERLAY_THEME := preload("res://scripts/ui/debug_overlay_theme.gd")
const ACCENT_BORDER := Color(0.95, 0.75, 0.28, 0.65)
const REFRESH_INTERVAL: float = 0.2

var _shown: bool = false
var _refresh_accum: float = 0.0


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	OVERLAY_THEME.apply_to_rich_text(self, ACCENT_BORDER)
	scroll_active = true
	visible = false

	var manager := get_node_or_null("/root/EvacuationManager")
	if manager and manager.has_signal("metrics_changed"):
		manager.metrics_changed.connect(_on_metrics_changed)


func _process(delta: float) -> void:
	if Input.is_action_just_pressed("ui_results_toggle"):
		_shown = not _shown
		_refresh_accum = REFRESH_INTERVAL

	var should_show := _shown and not get_tree().paused
	if visible != should_show:
		visible = should_show
		if visible:
			_refresh()

	if not visible:
		return

	_refresh_accum += delta
	if _refresh_accum >= REFRESH_INTERVAL:
		_refresh_accum = 0.0
		_refresh()


func _on_metrics_changed() -> void:
	if visible:
		_refresh()


func _refresh() -> void:
	var manager := get_node_or_null("/root/EvacuationManager")
	if manager == null or not manager.has_method("get_summary"):
		text = "[color=%s]EvacuationManager is not available.[/color]" % OVERLAY_THEME.COLOR_BAD
		return

	var summary: Dictionary = manager.get_summary()
	var running: bool = bool(summary.get("running", false))
	var complete: bool = bool(summary.get("complete", false))
	var state_text: String = "COMPLETE" if complete else ("RUNNING" if running else "STOPPED")
	var state_color: String = (
		OVERLAY_THEME.COLOR_GOOD if complete
		else (OVERLAY_THEME.COLOR_WARN if running else OVERLAY_THEME.COLOR_MUTED)
	)

	var spawned: int = int(summary.get("spawned", 0))
	var evacuated: int = int(summary.get("evacuated", 0))
	var alive: int = int(summary.get("alive", 0))
	var quota: int = int(summary.get("total_quota", -1))
	var quota_text: String = "∞" if quota < 0 else str(quota)
	var completion: float = (float(evacuated) / float(spawned) * 100.0) if spawned > 0 else 0.0

	var lines: Array[String] = []
	lines.append(OVERLAY_THEME.header("EVACUATION RESULTS", "F4"))
	lines.append(
		"[color=%s]State[/color] [b][color=%s]%s[/color][/b]   %s"
		% [
			OVERLAY_THEME.COLOR_LABEL,
			state_color,
			state_text,
			OVERLAY_THEME.kv("Elapsed", _format_duration(float(summary.get("elapsed", 0.0)))),
		]
	)
	lines.append(
		"%s   %s   %s"
		% [
			OVERLAY_THEME.kv("Spawned", str(spawned)),
			OVERLAY_THEME.kv("Evacuated", str(evacuated)),
			OVERLAY_THEME.kv("Alive", str(alive)),
		]
	)
	lines.append(
		"%s   %s"
		% [
			OVERLAY_THEME.kv("Quota", quota_text),
			OVERLAY_THEME.kv("Completion", "%.1f%%" % completion),
		]
	)

	lines.append("")
	lines.append(OVERLAY_THEME.section("Timing"))
	lines.append(
		"%s   %s"
		% [
			OVERLAY_THEME.kv("Avg", _format_duration(float(summary.get("average_time", 0.0)))),
			OVERLAY_THEME.kv("Median", _format_duration(float(summary.get("median_time", 0.0)))),
		]
	)
	lines.append(
		"%s   %s"
		% [
			OVERLAY_THEME.kv("P95", _format_duration(float(summary.get("p95_time", 0.0)))),
			OVERLAY_THEME.kv(
				"Min/Max",
				"%s / %s" % [
					_format_duration(float(summary.get("min_time", 0.0))),
					_format_duration(float(summary.get("max_time", 0.0))),
				]
			),
		]
	)

	var late_agents: Array = summary.get("late_agents", [])
	if not late_agents.is_empty():
		var late_parts: Array[String] = []
		for index: int in range(mini(3, late_agents.size())):
			var entry: Dictionary = late_agents[index]
			late_parts.append(
				"#%d %s · %.2f m/s · pre %s · stuck %s · %d chg"
				% [
					int(entry.get("agent_serial", -1)),
					_format_duration(float(entry.get("evacuation_time", 0.0))),
					float(entry.get("desired_speed", 0.0)),
					_format_duration(float(entry.get("pre_movement_wait", 0.0))),
					_format_duration(float(entry.get("stuck_time", 0.0))),
					int(entry.get("route_changes", 0)),
				]
			)
		lines.append(OVERLAY_THEME.kv("Latest", "  |  ".join(late_parts)))

	if GlobalData.optimizer_last_estimate > 0.0:
		var measured_max: float = float(summary.get("max_time", 0.0))
		lines.append(
			OVERLAY_THEME.kv(
				"Optimizer",
				"%s/%s · pred %.1fs · max %.1fs (%+.1fs)" % [
					GlobalData.optimizer_last_algorithm,
					GlobalData.optimizer_last_mode,
					GlobalData.optimizer_last_estimate,
					measured_max,
					measured_max - GlobalData.optimizer_last_estimate,
				]
			)
		)

	lines.append(
		"%s   %s   %s"
		% [
			OVERLAY_THEME.kv("Failed", str(int(summary.get("failed_paths", 0)))),
			OVERLAY_THEME.kv("Deaths", str(int(summary.get("deaths", 0)))),
			OVERLAY_THEME.kv("Peak Dens", "%.1f" % float(summary.get("peak_density", 0.0))),
		]
	)

	var contact: Dictionary = summary.get("contact_force_stats", {})
	if not contact.is_empty() and int(contact.get("samples", 0)) > 0:
		var above: Dictionary = contact.get("agent_seconds_above", {})
		lines.append(
			"%s   %s"
			% [
				OVERLAY_THEME.kv(
					"Contact Peak",
					"%.2f kN @ %.1fs" % [
						float(contact.get("peak_force", 0.0)) / 1000.0,
						float(contact.get("peak_time", 0.0)),
					]
				),
				OVERLAY_THEME.kv("P99", "%.2f kN" % (float(contact.get("p99_loaded", 0.0)) / 1000.0)),
			]
		)
		lines.append(
			OVERLAY_THEME.kv(
				"Compression",
				">2kN %.2f a·s, >3kN %.2f a·s (%.2f%%)" % [
					float(above.get("2000", 0.0)),
					float(above.get("3000", 0.0)),
					float(contact.get("nonzero_fraction", 0.0)) * 100.0,
				]
			)
		)

	lines.append(
		"%s   %s"
		% [
			OVERLAY_THEME.kv(
				"Distance",
				"%.0fm (%.1fm avg)" % [
					float(summary.get("total_distance", 0.0)),
					float(summary.get("average_distance", 0.0)),
				]
			),
			OVERLAY_THEME.kv(
				"Stuck",
				"%s (%d)" % [
					_format_duration(float(summary.get("total_stuck_time", 0.0))),
					int(summary.get("total_stuck_strikes", 0)),
				]
			),
		]
	)

	lines.append("")
	lines.append(OVERLAY_THEME.section("Exits"))
	var exits: Array = summary.get("exits", [])
	if exits.is_empty():
		lines.append("[color=%s]  No arrivals yet.[/color]" % OVERLAY_THEME.COLOR_MUTED)
	else:
		for exit: Dictionary in exits:
			var share: float = float(exit.get("share", 0.0)) * 100.0
			lines.append(
				"• [b]%s[/b]: %d (%.0f%%) · avg %s · %.1f/m"
				% [
					String(exit.get("name", "Exit")),
					int(exit.get("arrivals", 0)),
					share,
					_format_duration(float(exit.get("average_time", 0.0))),
					float(exit.get("throughput_per_minute", 0.0)),
				]
			)
			var details: Array[String] = []
			var service_rate: float = float(exit.get("service_rate", 0.0))
			var capacity: int = int(exit.get("receiving_capacity", 0))
			var occupancy: int = int(exit.get("receiving_occupancy", 0))
			var queue: int = int(exit.get("current_queue", 0))
			var average_wait: float = float(exit.get("average_wait", 0.0))
			var capacity_rejections: int = int(exit.get("capacity_rejections", 0))
			var capacity_waits: int = int(exit.get("capacity_waits", 0))

			if service_rate > 0.0:
				details.append("%.2f/s svc" % service_rate)
			if capacity > 0:
				details.append("%d/%d safe" % [occupancy, capacity])
			elif occupancy > 0:
				details.append("%d safe" % occupancy)
			if queue > 0:
				details.append("%d waiting" % queue)
			if average_wait >= 0.1:
				details.append("wait %s" % _format_duration(average_wait))
			if capacity_waits + capacity_rejections > 0:
				details.append("%d waits / %d rej" % [capacity_waits, capacity_rejections])
			if not details.is_empty():
				lines.append("   [color=%s]%s[/color]" % [
					OVERLAY_THEME.COLOR_MUTED, " · ".join(PackedStringArray(details))
				])

	var receiving_occupancy: int = int(summary.get("receiving_occupancy", 0))
	var receiving_capacity: int = int(summary.get("receiving_capacity", 0))
	var receiving_queue: int = int(summary.get("receiving_queue", 0))
	var capacity_events: int = (
		int(summary.get("capacity_waits", 0))
		+ int(summary.get("capacity_rejections", 0))
		+ int(summary.get("queue_full_rejections", 0))
	)
	if (
		receiving_occupancy > 0
		or receiving_queue > 0
		or capacity_events > 0
		or receiving_capacity > 0
	):
		var capacity_text: String = "∞"
		if not bool(summary.get("receiving_unlimited", true)):
			capacity_text = str(receiving_capacity)
			if int(summary.get("receiving_unlimited_exits", 0)) > 0:
				capacity_text += " + ∞"
		lines.append("")
		lines.append(
			"%s   %s"
			% [
				OVERLAY_THEME.kv(
					"Receiving",
					"%d/%s (pk %d)" % [
						receiving_occupancy,
						capacity_text,
						int(summary.get("peak_receiving_occupancy", 0)),
					]
				),
				OVERLAY_THEME.kv("Queue", str(receiving_queue)),
			]
		)
		lines.append(
			OVERLAY_THEME.kv(
				"Events",
				"%d waits, %d rej · Retained %d" % [
					int(summary.get("capacity_waits", 0)),
					int(summary.get("capacity_rejections", 0)),
					int(summary.get("retained_agents", 0)),
				]
			)
		)

	lines.append("")
	lines.append(OVERLAY_THEME.FOOTER_TEXT)
	text = "\n".join(PackedStringArray(lines))


func _format_duration(seconds: float) -> String:
	if seconds < 60.0:
		return "%.1fs" % seconds
	var whole: int = int(seconds)
	return "%d:%02d" % [int(whole / 60.0), whole % 60]
