extends RichTextLabel

## Toggles with F3. Unified System, World, and Agent Statistics overlay.

const OVERLAY_THEME := preload("res://scripts/ui/debug_overlay_theme.gd")
const ACCENT_BORDER := Color(0.32, 0.62, 0.85, 0.65)
const REFRESH_INTERVAL: float = 0.25

var _shown: bool = false
var _refresh_accum: float = 0.0


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	OVERLAY_THEME.apply_to_rich_text(self, ACCENT_BORDER)
	scroll_active = true
	fit_content = false
	visible = false

	if GlobalData.has_signal("npc_evacuated"):
		GlobalData.npc_evacuated.connect(_on_npc_changed)
	if GlobalData.has_signal("npc_spawned"):
		GlobalData.npc_spawned.connect(_on_npc_changed)


func _process(delta: float) -> void:
	if Input.is_action_just_pressed("ui_statistics_toggle"):
		_shown = not _shown
		_refresh_accum = REFRESH_INTERVAL

	var should_show := _shown and not get_tree().paused
	if visible != should_show:
		visible = should_show
		if visible:
			_update_statistics_display()

	if not visible:
		return

	_refresh_accum += delta
	if _refresh_accum >= REFRESH_INTERVAL:
		_refresh_accum = 0.0
		_update_statistics_display()


func _update_statistics_display() -> void:
	var fps := int(Engine.get_frames_per_second())
	var frame_ms := 1000.0 / maxf(float(fps), 1.0)
	var mem_mb := Performance.get_monitor(Performance.MEMORY_STATIC) / 1048576.0
	var draw_calls := int(Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME))

	var lines: Array[String] = []
	lines.append(OVERLAY_THEME.header("STATISTICS", "F3"))
	lines.append(
		"%s   %s   %s" % [
			OVERLAY_THEME.kv("FPS", "%d (%.1f ms)" % [fps, frame_ms]),
			OVERLAY_THEME.kv("Draws", str(draw_calls)),
			OVERLAY_THEME.kv("Mem", "%.0f MB" % mem_mb),
		]
	)

	# Player & world coordinates
	var player := get_tree().get_first_node_in_group("player") as Node3D
	if player == null:
		player = get_tree().get_first_node_in_group("Player") as Node3D
	if player != null:
		var pos := player.global_position
		var cell := Vector3i(floori(pos.x), floori(pos.y), floori(pos.z))
		var chunk := Vector2i(floori(float(cell.x) / 16.0), floori(float(cell.z) / 16.0))
		var yaw_deg := wrapf(rad_to_deg(-player.global_rotation.y), 0.0, 360.0)
		var facing := _cardinal_from_yaw(yaw_deg)
		lines.append(
			"%s   %s" % [
				OVERLAY_THEME.kv("Pos", "%.1f, %.1f, %.1f" % [pos.x, pos.y, pos.z]),
				OVERLAY_THEME.kv("Facing", "%s (%.0f°)" % [facing, yaw_deg]),
			]
		)
		lines.append(
			"%s   %s   %s" % [
				OVERLAY_THEME.kv("Cell", "%d, %d, %d" % [cell.x, cell.y, cell.z]),
				OVERLAY_THEME.kv("Chunk", "%d, %d" % [chunk.x, chunk.y]),
				OVERLAY_THEME.kv("Time", PerformanceSettings.sky_time_name()),
			]
		)
	else:
		lines.append(OVERLAY_THEME.kv("Time", PerformanceSettings.sky_time_name()))

	# Loaded chunk count if NavGridMap / ChunkStreamer is present
	var grid := get_tree().get_first_node_in_group("gridmap")
	if grid != null and grid.has_method("get_mesher"):
		var mesher: Variant = grid.call("get_mesher")
		if mesher != null and "_chunk_nodes" in mesher:
			var chunk_count: int = (mesher.get("_chunk_nodes") as Dictionary).size()
			lines.append(OVERLAY_THEME.kv("Meshed Chunks", str(chunk_count)))

	lines.append("")
	lines.append(OVERLAY_THEME.section("Agents"))
	var total_alive: int = get_tree().get_nodes_in_group("npc").size()
	var global_cap: int = GlobalData.global_unit_cap
	var total_spawned: int = GlobalData.npcs_spawned
	var total_evacuated: int = GlobalData.npcs_evacuated
	var total_quota: int = GlobalData.get_total_max_spawns()
	var total_quota_str: String = str(total_quota) if total_quota >= 0 else "∞"

	lines.append(
		"%s   %s   %s" % [
			OVERLAY_THEME.kv("Active", "%d/%d" % [total_alive, global_cap]),
			OVERLAY_THEME.kv("Spawned", str(total_spawned)),
			OVERLAY_THEME.kv("Evacuated", str(total_evacuated)),
		]
	)
	lines.append(OVERLAY_THEME.kv("Spawn Quota", total_quota_str))

	lines.append("")
	lines.append(OVERLAY_THEME.section("Spawn Sections"))
	var sections: Array = GlobalData.get_all_sections()
	if sections.is_empty():
		lines.append("[color=%s]  No active spawn sections.[/color]" % OVERLAY_THEME.COLOR_MUTED)
	else:
		for section_name in sections:
			var spawned_count: int = GlobalData.get_section_spawn_count(section_name)
			var quota: int = GlobalData.get_section_quota(section_name)
			var quota_str: String = str(quota) if quota >= 0 else "∞"
			lines.append("  • [b]%s[/b]: %d/%s" % [section_name, spawned_count, quota_str])

	lines.append("")
	lines.append(OVERLAY_THEME.FOOTER_TEXT)
	text = "\n".join(PackedStringArray(lines))


func _cardinal_from_yaw(yaw_deg: float) -> String:
	var dirs := ["N", "NE", "E", "SE", "S", "SW", "W", "NW"]
	var idx := int(floor((yaw_deg + 22.5) / 45.0)) % 8
	return dirs[idx]


func _on_npc_changed(_total_count: int) -> void:
	if visible:
		_update_statistics_display()
