@tool
extends EditorPlugin

## Automatically mirrors Godot's Debugger Errors panel (errors, warnings, and
## stack traces across all active debugger sessions) to disk so external AI
## harnesses, scripts, and CI tools can read them directly without manual copy.
##
## Output files (relative to project root, ignored by Godot via .gdignore):
##   - .harness/debugger_errors.json  (structured machine-readable snapshot)
##   - .harness/debugger_errors.log   (grep-friendly plain-text log)

const OUTPUT_DIR := "res://.harness"
const JSON_PATH := "res://.harness/debugger_errors.json"
const LOG_PATH := "res://.harness/debugger_errors.log"
const GDIGNORE_PATH := "res://.harness/.gdignore"

const POLL_INTERVAL_SEC := 0.5
const SETUP_RETRY_INTERVAL_SEC := 0.5
const MAX_SETUP_RETRIES := 20


class _SessionWatcher extends EditorDebuggerPlugin:
	signal session_changed

	func _setup_session(session_id: int) -> void:
		var session := get_session(session_id)
		if session != null:
			if not session.started.is_connected(_on_session_event):
				session.started.connect(_on_session_event)
			if not session.stopped.is_connected(_on_session_event):
				session.stopped.connect(_on_session_event)
		session_changed.emit()

	func _on_session_event() -> void:
		session_changed.emit()


var _panels: Dictionary = {} # int (tree instance_id) -> {"tree": Tree, "button": Button}
var _session_watcher: _SessionWatcher = null
var _setup_timer: Timer = null
var _poll_timer: Timer = null
var _setup_retries := 0
var _last_digest := ""


func _enter_tree() -> void:
	_ensure_output_dir()

	_setup_timer = Timer.new()
	_setup_timer.wait_time = SETUP_RETRY_INTERVAL_SEC
	_setup_timer.one_shot = true
	_setup_timer.timeout.connect(_try_setup)
	add_child(_setup_timer)

	_poll_timer = Timer.new()
	_poll_timer.wait_time = POLL_INTERVAL_SEC
	_poll_timer.one_shot = false
	_poll_timer.timeout.connect(_sync_to_disk.bind(false))
	add_child(_poll_timer)
	_poll_timer.start()

	_session_watcher = _SessionWatcher.new()
	_session_watcher.session_changed.connect(_on_session_changed)
	add_debugger_plugin(_session_watcher)

	_schedule_setup()
	_sync_to_disk(true)


func _exit_tree() -> void:
	if _session_watcher != null:
		if _session_watcher.session_changed.is_connected(_on_session_changed):
			_session_watcher.session_changed.disconnect(_on_session_changed)
		remove_debugger_plugin(_session_watcher)
		_session_watcher = null

	if is_instance_valid(_poll_timer):
		_poll_timer.stop()
		_poll_timer.queue_free()
		_poll_timer = null

	if is_instance_valid(_setup_timer):
		_setup_timer.stop()
		_setup_timer.queue_free()
		_setup_timer = null

	for id in _panels.keys():
		_remove_panel(id)


# ────────────────── Discovery & UI ──────────────────


func _on_session_changed() -> void:
	_schedule_setup()
	# Defer one frame so the debugger tree has updated before syncing.
	call_deferred("_sync_to_disk", false)


func _schedule_setup() -> void:
	_setup_retries = 0
	if is_instance_valid(_setup_timer):
		_setup_timer.start()


func _try_setup() -> void:
	var base := EditorInterface.get_base_control()
	if base == null:
		_schedule_retry()
		return

	var found: Array[Dictionary] = []
	_find_error_panels(base, found)
	if found.is_empty():
		_schedule_retry()
		return

	for entry in found:
		var tree: Tree = entry["tree"]
		var id := tree.get_instance_id()
		if not _panels.has(id):
			_attach_panel(entry["hbox"], tree)

	if _session_watcher != null and found.size() < _session_watcher.get_sessions().size():
		_schedule_retry()

	_sync_to_disk(false)


func _schedule_retry() -> void:
	_setup_retries += 1
	if _setup_retries < MAX_SETUP_RETRIES and is_instance_valid(_setup_timer):
		_setup_timer.start()


func _find_error_panels(node: Node, results: Array[Dictionary]) -> void:
	if node is VBoxContainer:
		var tree: Tree = null
		var hbox: HBoxContainer = null
		var has_expand_btn := false

		for child in node.get_children():
			if child is HBoxContainer and not has_expand_btn:
				for btn in child.get_children():
					if btn is Button and btn.text in ["Expand All", "全部展开"]:
						has_expand_btn = true
						hbox = child
						break
			elif child is Tree and tree == null:
				tree = child

		if has_expand_btn and tree != null and hbox != null:
			results.append({"tree": tree, "hbox": hbox})
			return

	for child in node.get_children():
		_find_error_panels(child, results)


func _attach_panel(hbox: HBoxContainer, tree: Tree) -> void:
	var button := Button.new()
	button.text = "Dump to Harness"
	button.tooltip_text = "Force export all debugger errors/warnings to .harness/debugger_errors.json and .log (auto-syncs every %.1fs)" % POLL_INTERVAL_SEC
	button.pressed.connect(_on_manual_dump_pressed.bind(button))

	var feedback_timer := Timer.new()
	feedback_timer.name = "HarnessFeedback"
	feedback_timer.wait_time = 1.5
	feedback_timer.one_shot = true
	feedback_timer.timeout.connect(_reset_button_text.bind(button))
	button.add_child(feedback_timer)

	var theme := EditorInterface.get_editor_theme()
	if theme != null:
		for icon_name in ["Save", "Filesystem", "ActionCopy"]:
			if theme.has_icon(icon_name, "EditorIcons"):
				button.icon = theme.get_icon(icon_name, "EditorIcons")
				break

	hbox.add_child(button)
	var id := tree.get_instance_id()
	_panels[id] = {"tree": tree, "button": button}
	tree.tree_exiting.connect(_remove_panel.bind(id))


func _remove_panel(id: int) -> void:
	if not _panels.has(id):
		return
	var panel: Dictionary = _panels[id]
	_panels.erase(id)
	var tree: Tree = panel["tree"]
	var cb := _remove_panel.bind(id)
	if is_instance_valid(tree) and tree.tree_exiting.is_connected(cb):
		tree.tree_exiting.disconnect(cb)
	var button: Button = panel["button"]
	if is_instance_valid(button):
		button.queue_free()


func _on_manual_dump_pressed(button: Button) -> void:
	var total := _sync_to_disk(true)
	if is_instance_valid(button):
		button.text = "Dumped %d" % total
		var timer := button.get_node_or_null("HarnessFeedback") as Timer
		if timer != null:
			timer.start()


func _reset_button_text(button: Button) -> void:
	if is_instance_valid(button):
		button.text = "Dump to Harness"


# ────────────────── Scraping & Export ──────────────────


func _sync_to_disk(force: bool) -> int:
	# Prune any freed trees first.
	for id in _panels.keys():
		if not is_instance_valid(_panels[id]["tree"]):
			_remove_panel(id)

	var sessions_data: Array[Dictionary] = []
	var total_errors := 0
	var total_warnings := 0
	var session_index := 0

	for id in _panels.keys():
		var tree: Tree = _panels[id]["tree"]
		if not is_instance_valid(tree):
			continue
		var items := _extract_tree_items(tree)
		var err_count := 0
		var warn_count := 0
		for entry in items:
			if entry["type"] == "error":
				err_count += 1
			else:
				warn_count += 1
		total_errors += err_count
		total_warnings += warn_count
		sessions_data.append({
			"session_index": session_index,
			"error_count": err_count,
			"warning_count": warn_count,
			"items": items,
		})
		session_index += 1

	var digest_payload := JSON.stringify(sessions_data)
	var digest := digest_payload.md5_text()
	var total := total_errors + total_warnings

	if not force and digest == _last_digest:
		return total
	_last_digest = digest

	var now_unix := int(Time.get_unix_time_from_system())
	var now_iso := Time.get_datetime_string_from_system(false, true)

	var snapshot := {
		"updated_at_unix": now_unix,
		"updated_at_iso": now_iso,
		"session_count": sessions_data.size(),
		"summary": {
			"total": total,
			"errors": total_errors,
			"warnings": total_warnings,
		},
		"sessions": sessions_data,
	}

	_ensure_output_dir()
	_write_file_atomic(JSON_PATH, JSON.stringify(snapshot, "  ") + "\n")
	_write_file_atomic(LOG_PATH, _format_plain_log(snapshot))
	return total


func _extract_tree_items(tree: Tree) -> Array[Dictionary]:
	var items: Array[Dictionary] = []
	var root := tree.get_root()
	if root == null:
		return items

	var item := root.get_first_child()
	while item != null:
		var item_type := _get_item_type(item)
		var timestamp := item.get_text(0).strip_edges()
		var message := item.get_text(1).strip_edges()
		var details: Array[String] = []

		var child := item.get_first_child()
		while child != null:
			var c0 := child.get_text(0).strip_edges()
			var c1 := child.get_text(1).strip_edges()
			if not c0.is_empty() and not c1.is_empty():
				details.append(c0 + " " + c1)
			elif not c0.is_empty():
				details.append(c0)
			elif not c1.is_empty():
				details.append(c1)
			child = child.get_next()

		items.append({
			"type": item_type,
			"timestamp": timestamp,
			"message": message,
			"details": details,
		})
		item = item.get_next()

	return items


func _get_item_type(item: TreeItem) -> String:
	var meta: Variant = item.get_metadata(0)
	if meta is String:
		if meta == "warning":
			return "warning"
		if meta in ["error", "cycled_error"]:
			return "error"

	var child := item.get_first_child()
	while child != null:
		var combined := (child.get_text(0) + " " + child.get_text(1)).to_upper()
		if "WARNING" in combined or "WARN" in combined:
			return "warning"
		if "ERROR" in combined:
			return "error"
		child = child.get_next()

	return "warning"


func _format_plain_log(snapshot: Dictionary) -> String:
	var summary: Dictionary = snapshot["summary"]
	var lines: PackedStringArray = [
		"# Godot Debugger Errors & Warnings (Harness Export)",
		"# Updated: %s | Sessions: %d | Errors: %d | Warnings: %d" % [
			snapshot["updated_at_iso"],
			snapshot["session_count"],
			summary["errors"],
			summary["warnings"],
		],
		"",
	]

	var sessions: Array = snapshot["sessions"]
	if summary["total"] == 0:
		lines.append("(no errors or warnings)")
		return "\n".join(lines) + "\n"

	for s in sessions:
		var items: Array = s["items"]
		if items.is_empty():
			continue
		if sessions.size() > 1:
			lines.append("=== Session %d (errors=%d, warnings=%d) ===" % [
				s["session_index"], s["error_count"], s["warning_count"]
			])
		for entry in items:
			var tag := "E" if entry["type"] == "error" else "W"
			lines.append("[%s] %s | %s" % [tag, entry["timestamp"], entry["message"]])
			for d in entry["details"]:
				lines.append("    %s" % d)
		lines.append("")

	return "\n".join(lines) + "\n"


# ────────────────── File I/O ──────────────────


func _ensure_output_dir() -> void:
	var abs_dir := ProjectSettings.globalize_path(OUTPUT_DIR)
	if not DirAccess.dir_exists_absolute(abs_dir):
		DirAccess.make_dir_recursive_absolute(abs_dir)
	var abs_gdignore := ProjectSettings.globalize_path(GDIGNORE_PATH)
	if not FileAccess.file_exists(abs_gdignore):
		var f := FileAccess.open(abs_gdignore, FileAccess.WRITE)
		if f != null:
			f.store_string("")
			f.close()


func _write_file_atomic(res_path: String, content: String) -> void:
	var abs_path := ProjectSettings.globalize_path(res_path)
	var tmp_path := abs_path + ".tmp"
	var f := FileAccess.open(tmp_path, FileAccess.WRITE)
	if f == null:
		# Fallback to direct write if temp file cannot be opened.
		var direct := FileAccess.open(abs_path, FileAccess.WRITE)
		if direct != null:
			direct.store_string(content)
			direct.close()
		return
	f.store_string(content)
	f.close()

	var err := DirAccess.rename_absolute(tmp_path, abs_path)
	if err != OK:
		# On Windows, rename over an existing file can fail if locked; fallback.
		var direct := FileAccess.open(abs_path, FileAccess.WRITE)
		if direct != null:
			direct.store_string(content)
			direct.close()
		DirAccess.remove_absolute(tmp_path)
