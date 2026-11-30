extends Control

## Consul's dialogue view. Slides him in from the right, uses his own Textbox
## art for speech and choices, and forwards lines through DialogueManager.

const EMOTE_BY_NAME := {
	"neutral": ConsulCharacter.Emotion.NEUTRAL,
	"happy": ConsulCharacter.Emotion.HAPPY,
	"angry": ConsulCharacter.Emotion.ANGRY,
	"sad": ConsulCharacter.Emotion.SAD,
	"surprised": ConsulCharacter.Emotion.SURPRISED,
	"sleepy": ConsulCharacter.Emotion.SLEEPY,
	"scared": ConsulCharacter.Emotion.SCARED,
	"suspicious": ConsulCharacter.Emotion.SUSPICIOUS,
	"excited": ConsulCharacter.Emotion.EXCITED,
	"bored": ConsulCharacter.Emotion.BORED,
}

const GESTURE_BY_NAME := {
	"fist_rest": ConsulCharacter.HandGesture.FIST_REST,
	"fist": ConsulCharacter.HandGesture.FIST,
	"point_side": ConsulCharacter.HandGesture.POINT_SIDE,
	"point_up": ConsulCharacter.HandGesture.POINT_UP,
	"okay": ConsulCharacter.HandGesture.OKAY,
	"palm_explain": ConsulCharacter.HandGesture.PALM_EXPLAIN,
	"palm_falter": ConsulCharacter.HandGesture.PALM_FALTER,
	"palm_jazzed": ConsulCharacter.HandGesture.PALM_JAZZED,
	"palm_stern": ConsulCharacter.HandGesture.PALM_STERN,
}

## Consul's summon lines. He does not always open with a fact; sometimes he is
## just answering the bell, and sometimes he is mildly tired of it.
const GREETINGS: Array[String] = [
	"You rang?",
	"Yes?",
	"Mm-hm?",
	"Back again?",
	"I was counting cohorts.",
	"At your service. Reluctantly.",
	"You have my attention.",
]
const TIP_LEADS: Array[String] = [
	"While I'm here — ",
	"One thing worth knowing: ",
	"Since you asked: ",
	"A small detail: ",
	"Between us: ",
	"Before I forget: ",
]
const RANDOM_TIPS: Array[String] = [
	"the study compares exit assignment, not pathfinding. A* is held constant.",
	"S1 and S2 both have 300 agents and four exits; only the service rates differ.",
	"a prediction is not a measurement. I am allowed to say that twice.",
	"the primary outcome is last admission minus run start, not first movement.",
	"ten conditions, ten seeds, one common objective. The rest is discipline.",
	"the 600-agent scale run is secondary. Do not pool it with the primary cells.",
	"contact force is a diagnostic. It is not an injury measure.",
	"the 45-pairwise set is exploratory; the nine C0 contrasts are the pre-specified family.",
	"if someone reports the best run, ask them where the other nine went.",
	"Consul is not a research instrument. I just point and talk.",
]
const ANNOYED_LINES: Array[String] = [
	"You rang again? The bell is not a metronome.",
	"I am a guide, not a vending machine.",
	"Still here. Still made of pixels.",
	"You know I can see you through the textbox, right?",
	"Ring once, listen once. That is the arrangement.",
	"I was in the middle of a very important idle animation.",
]
const EASTER_EGGS: Array[String] = [
	"Ring me five more times and I will assign you to the farthest exit.",
	"If this were a paper figure, you would be an outlier.",
	"I have been standing in this corner since the first commit. Do not ask.",
	"The bell has a cooldown. I have a patience cooldown. Yours is shorter.",
]

## Keyword answers for the textbox. Consul matches the first entry whose keyword
## appears in the typed question; `action` is optional and is executed by the
## "Do it" button.
const QUERY_ENTRIES: Array[Dictionary] = [
	{
		"keywords": ["build", "block", "inventory", "hotbar", "place", "slab", "stair", "paint"],
		"text": (
			"Press R for the inventory. Blocks, Placeables, Useables, Simulation and "
			+ "Agents are the five tabs. Click an item to put it in the hotbar; left "
			+ "click places, right click removes. Route Paint is under Useables: left "
			+ "click a start cell, left click an end cell, right click erases."
		),
	},
	{
		"keywords": ["start", "stop", "run", "reset", "simulate", "spawn"],
		"text": (
			"Open Simulation and press Start. Start clears the pause and applies the "
			+ "seed, quota and cap. Reset stops the run and clears the crowd. "
			+ "Record On Start saves a demo automatically. I can build a small demo "
			+ "for you instead: choose 'Set up a demo'."
		),
		"action": "start_run",
	},
	{
		"keywords": ["exit", "evac", "evacuation point", "spawner"],
		"text": (
			"An Evac Point is the exit trigger. Place at least one; the optimizer "
			+ "assigns cohorts to them. A Spawner creates agents over time and its "
			+ "quota is in the Property tab. For a controlled comparison, use the "
			+ "experiment fixtures instead of hand placement."
		),
	},
	{
		"keywords": ["optimizer", "assignment", "cohort", "algorithm", "greedy", "aco", "pso", "flow", "objective"],
		"text": (
			"The optimizer chooses an exit per cohort. It is not pathfinding: A* "
			+ "still finds the route to that exit. Enable it, pick a method, and press "
			+ "Run once. Cohorts are coloured by exit; the lines are assignments. The "
			+ "balanced objective scores predicted makespan, corridor delay and queue "
			+ "waiting. I can open the panel and run one solve for you."
		),
		"action": "enable_optimizer",
	},
	{
		"keywords": ["plan", "save plan", "apply plan", "arm", "reuse"],
		"text": (
			"A plan is a saved assignment plus the routes the agents were walking. "
			+ "Save plan captures the last solve. Apply sends it to the live crowd; "
			+ "Arm at Start applies it on the next run. A plan is not the live run and "
			+ "a painted route is only a navigation-cost preference."
		),
	},
	{
		"keywords": ["export", "csv", "data", "analysis", "table", "excel"],
		"text": (
			"Export Last Run writes runs.csv, agents.csv, exits.csv, solves.csv, "
			+ "convergence.csv, routes.csv and data_dictionary.md to user://exports. "
			+ "Open Exports opens the folder. For the paper batch, use the console "
			+ "command experiment_paper; it writes the full bundle and ANALYSIS.md."
		),
		"action": "export_last",
	},
	{
		"keywords": ["experiment", "paper", "batch", "research", "trial", "condition"],
		"text": (
			"Type experiment_paper in the console. It runs the primary comparison "
			+ "(280 cells), same-seed reliability (18) and the 250 ms sensitivity "
			+ "check (60), then writes user://experiments/paper_experiment/ with "
			+ "paper_run.json and ANALYSIS.md. It is long; use experiment_abort to stop "
			+ "after the current cell."
		),
		"action": "run_paper",
	},
	{
		"keywords": ["seed", "repeat", "reliability", "variation"],
		"text": (
			"The seed is in the Simulation panel. The primary design reuses seeds "
			+ "1001-1010 across conditions. Same-seed repeats measure scheduling "
			+ "variance; across-seed variation is a different source. Do not report "
			+ "one best run as the condition's result."
		),
	},
	{
		"keywords": ["statistics", "results", "density", "queue", "contact", "metrics", "f4", "f3"],
		"text": (
			"F3 opens statistics and F4 opens the evacuation results. The primary "
			+ "outcome is total evacuation time. Density is a local 1.4 m probe; "
			+ "queues are exit admission; contact force is a simulation diagnostic, "
			+ "not an injury measure."
		),
		"action": "show_results",
	},
	{
		"keywords": ["consul", "help", "question", "ask", "what can you do"],
		"text": (
			"I can explain the controls, build a demo, start a run, enable the "
			+ "optimizer, export a run, or start the full paper batch. Type a keyword "
			+ "such as inventory, simulation, exit, optimizer, plan, export, experiment, "
			+ "seed, statistics, or paper."
		),
	},
	{
		"keywords": ["water", "hazard", "fire", "smoke"],
		"text": (
			"Water and hazard systems exist but are outside the evacuation "
			+ "comparison. The experiment fixtures disable them. The paper does not "
			+ "claim hazard-aware or safety-optimized assignment."
		),
	},
]

const INTRO_PATH := "res://resources/dialogue/consul_intro.json"
const DIALOGUE_FONT: Font = preload("res://font/7-12-serif.otf")

const ARRIVAL_SOUND: AudioStream = preload("res://sounds/consul/arrival_intro.mp3")
const TALK_BLIP_SOUND: AudioStream = preload("res://sounds/consul/consul_talk_blip.mp3")
const EXIT_SOUND: AudioStream = preload("res://sounds/consul/exit_click.mp3")

## Undertale-style reveal: characters appear one by one with a short voice blip.
const TYPE_SPEED := 34.0
const BLIP_INTERVAL := 0.01
const COMMA_PAUSE := 0.09
const SENTENCE_PAUSE := 0.18

@onready var consul: ConsulCharacter = $Consul
@onready var textbox: Control = $Consul/Textbox
@onready var dialogue_manager: DialogueManager = $DialogueManager

var _home: Vector2 = Vector2.ZERO
var _offscreen: Vector2 = Vector2.ZERO
var _active: bool = false
var _waving: bool = false
var _summon_count: int = 0
var _last_summon_ms: int = 0
var _pop_tween: Tween
var _text: RichTextLabel
var _buttons: GridContainer
var _ask_row: HBoxContainer
var _ask_input: LineEdit
var _ask_send: Button
var _ask_back: Button
var _box_body: Sprite2D
var _box_left: Sprite2D
var _box_right: Sprite2D
var _box_margin: MarginContainer
var _textbox_base_x: float = 0.0
var _textbox_base_y: float = 0.0
var _box_arrow: Sprite2D
var _box_tween: Tween
var _button_tweens: Array[Tween] = []
var _fit_signature: Vector4 = Vector4(-1.0, -1.0, -1.0, -1.0)
var _body_scale_y: float = 1.0
var _arrow_x: float = 187.0
var _arrow_y: float = 205.0
var _arrow_angle: float = -PI * 0.5
var _arrow_tween: Tween
var _gaze_set_for_line: bool = false
var _exit_tween: Tween
var _last_query: Dictionary = {}
var _bell: Node = null
var _voice_players: Array[AudioStreamPlayer] = []
var _voice_index: int = 0
var _blip_player: AudioStreamPlayer
var _typing: bool = false
var _reveal_chars: float = 0.0
var _reveal_target: int = 0
var _reveal_delay: float = 0.0
var _blip_cooldown: float = 0.0
var _on_reveal_done: Callable = Callable()


func _ready() -> void:
	visible = false
	z_index = 100
	mouse_filter = Control.MOUSE_FILTER_IGNORE

	consul.visible = false
	consul.set_process(false)
	consul.mouse_filter = Control.MOUSE_FILTER_IGNORE
	if consul.default_gaze_target == Vector2.ZERO:
		consul.default_gaze_target = get_viewport_rect().size * 0.5

	var viewport: Vector2 = get_viewport_rect().size
	_home = Vector2(viewport.x - 170.0, viewport.y * 0.56)
	_offscreen = Vector2(viewport.x + 260.0, _home.y)
	consul.position = _offscreen

	if textbox != null:
		textbox.visible = false
		textbox.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_build_textbox_ui()

	_connect_manager()
	_setup_audio()

	var parent := get_parent()
	if parent != null:
		var inventory := parent.get_node_or_null("Inventory") as Control
		if inventory != null:
			inventory.visibility_changed.connect(
				_on_inventory_visibility_changed
			)

		_bell = parent.get_node_or_null("ConsulBell")
		if _bell != null and _bell.has_signal("called"):
			_bell.connect(&"called", _on_bell_called)


func _setup_audio() -> void:
	for index in 4:
		var player := AudioStreamPlayer.new()
		player.name = "ConsulVoice%d" % index
		player.bus = &"Master"
		add_child(player)
		_voice_players.append(player)

	# Dedicated voice channel for the typewriter. Calling play() on an already
	# playing stream restarts it, so rapid calls only ever emit the first few
	# milliseconds of the blip - the Undertale-style short "voice" tick.
	_blip_player = AudioStreamPlayer.new()
	_blip_player.name = "ConsulBlip"
	_blip_player.bus = &"Master"
	_blip_player.stream = TALK_BLIP_SOUND
	_blip_player.volume_db = -17.0
	add_child(_blip_player)


func _play_sound(
	stream: AudioStream,
	volume_db: float = -8.0,
	pitch: float = 1.0
) -> void:
	if stream == null or _voice_players.is_empty():
		return

	var player := _voice_players[_voice_index]
	_voice_index = (_voice_index + 1) % _voice_players.size()
	player.stream = stream
	player.volume_db = volume_db
	player.pitch_scale = pitch
	player.play()


## One short vocalisation per spoken line. The blip is pitched a little
## differently each time so repeat lines do not sound mechanical.
func _play_talk_blip() -> void:
	if _blip_player == null:
		return

	_blip_player.pitch_scale = randf_range(0.88, 1.16)
	_blip_player.play()


func _stop_voices() -> void:
	for player in _voice_players:
		player.stop()
	if _blip_player != null:
		_blip_player.stop()


func _process(delta: float) -> void:
	if _typing:
		_advance_reveal(delta)

	if visible and _box_arrow != null and _box_margin != null:
		_update_arrow(delta)


## Keeps the tail pointing at Consul and slides it along the bottom edge so it
## never leaves the panel while the box stretches or moves.
func _update_arrow(delta: float) -> void:
	var body_width := _box_margin.size.x + 17.0
	var min_x := 187.0 - body_width * 0.5 + 24.0
	var max_x := 187.0 + body_width * 0.5 - 24.0
	var target_global := consul.global_position + Vector2(0.0, -18.0)
	var local_target := textbox.get_global_transform().affine_inverse() * target_global
	var target_x := clampf(local_target.x, min_x, max_x)
	var target_y := _box_margin.position.y + _box_margin.size.y + 8.0
	var weight := 1.0 - exp(-14.0 * delta)

	_arrow_x = lerpf(_arrow_x, target_x, weight)
	_arrow_y = lerpf(_arrow_y, target_y, weight)
	_box_arrow.position = Vector2(_arrow_x, _arrow_y)

	var arrow_global := textbox.get_global_transform() * Vector2(_arrow_x, _arrow_y)
	var direction := target_global - arrow_global

	if direction.length_squared() > 1.0:
		var target_angle := atan2(direction.y, direction.x) - PI * 0.5 + deg_to_rad(-90.0)
		_arrow_angle = lerp_angle(_arrow_angle, target_angle, weight)
		_box_arrow.rotation = _arrow_angle


func _input(event: InputEvent) -> void:
	if not _active:
		return

	var focus := get_viewport().gui_get_focus_owner()

	if focus is LineEdit or focus is TextEdit:
		return

	if _typing:
		if event.is_action_pressed("ui_accept"):
			_skip_typing()
			get_viewport().set_input_as_handled()
		return

	if not (event is InputEventKey) or not event.pressed or event.echo:
		return

	var key_event := event as InputEventKey
	var number := int(key_event.keycode) - int(KEY_1)

	if number >= 0 and number < 9 and _buttons != null and number < _buttons.get_child_count():
		var numbered := _buttons.get_child(number) as Button

		if numbered != null and numbered.visible:
			numbered.emit_signal("pressed")
			get_viewport().set_input_as_handled()
			return

	if event.is_action_pressed("ui_accept") and _buttons != null and _buttons.get_child_count() > 0:
		var focus_owner := get_viewport().gui_get_focus_owner()

		if focus_owner == null or not focus_owner is Button:
			var first := _buttons.get_child(0) as Button

			if first != null and first.visible:
				first.emit_signal("pressed")
				get_viewport().set_input_as_handled()


func _advance_reveal(delta: float) -> void:
	if _text == null:
		_finish_reveal()
		return

	if _reveal_delay > 0.0:
		_reveal_delay = maxf(_reveal_delay - delta, 0.0)
		return

	var previous: int = _text.visible_characters
	_reveal_chars += TYPE_SPEED * delta
	var next: int = mini(int(_reveal_chars), _reveal_target)
	if next <= previous:
		return

	var text := _text.text
	var blipped := false
	var sentence_pause := false
	var comma_pause := false

	for index in range(previous, next):
		if index < 0 or index >= text.length():
			continue
		var character := text[index]
		if character == " " or character == "\n" or character == "\t":
			continue
		blipped = true
		match character:
			".", "!", "?":
				sentence_pause = true
			",", ";", ":":
				comma_pause = true

	if blipped:
		_blip_cooldown -= delta
		if _blip_cooldown <= 0.0:
			_play_talk_blip()
			_blip_cooldown = BLIP_INTERVAL

	_text.visible_characters = next

	if next - previous >= 4 or next >= _reveal_target:
		_fit_textbox()

	if sentence_pause:
		_reveal_delay = maxf(_reveal_delay, SENTENCE_PAUSE)
	elif comma_pause:
		_reveal_delay = maxf(_reveal_delay, COMMA_PAUSE)

	if next >= _reveal_target:
		_finish_reveal()


## Reveals the rest of the line immediately. Returns true if text was typing.
func _skip_typing() -> bool:
	if not _typing:
		return false

	_reveal_chars = float(_reveal_target)
	_finish_reveal()
	return true


func _finish_reveal() -> void:
	if not _typing and _on_reveal_done.is_null():
		return

	_typing = false
	_reveal_delay = 0.0
	if _text != null:
		_text.visible_characters = -1
	if _blip_player != null:
		_blip_player.stop()
	_fit_textbox()

	var callback := _on_reveal_done
	_on_reveal_done = Callable()
	if callback.is_valid():
		callback.call()


func _stop_typing() -> void:
	_typing = false
	_on_reveal_done = Callable()
	_reveal_delay = 0.0
	if _blip_player != null:
		_blip_player.stop()


func _on_textbox_gui_input(event: InputEvent) -> void:
	if not _typing:
		return

	if event is InputEventMouseButton:
		var mouse := event as InputEventMouseButton
		if mouse.pressed and mouse.button_index == MOUSE_BUTTON_LEFT:
			_skip_typing()
			accept_event()


func _build_textbox_ui() -> void:
	textbox.set_anchors_preset(Control.PRESET_TOP_LEFT)
	textbox.offset_left = -188.0
	textbox.offset_top = -299.0
	textbox.offset_right = 187.0
	textbox.offset_bottom = -65.0
	for child: Node in textbox.get_children():
		if child is CanvasItem:
			(child as CanvasItem).position += Vector2(187.0, 117.0)

	_box_body = textbox.get_node_or_null("textbox_body") as Sprite2D
	_box_left = textbox.get_node_or_null("textbox_leftside") as Sprite2D
	_box_right = textbox.get_node_or_null("textbox_rightside") as Sprite2D
	_box_arrow = textbox.get_node_or_null("textbox_arrow") as Sprite2D
	if _box_arrow != null:
		_box_arrow.rotation = _arrow_angle
	_textbox_base_x = textbox.position.x
	_textbox_base_y = textbox.position.y
	_arrow_x = 187.0
	_arrow_y = 39.0 + 156.0 + 10.0
	if _box_body != null:
		_body_scale_y = _box_body.scale.y
		_box_body.position = Vector2(187.0, 117.0)
	if _box_left != null:
		_box_left.position = Vector2(40.0, 117.0)
	if _box_right != null:
		_box_right.position = Vector2(334.0, 117.0)

	var margin := MarginContainer.new()
	_box_margin = margin
	margin.position = Vector2(62.0, 39.0)
	margin.size = Vector2(250.0, 156.0)
	margin.z_index = 10
	margin.mouse_filter = Control.MOUSE_FILTER_IGNORE
	margin.add_theme_constant_override("margin_left", 8)
	margin.add_theme_constant_override("margin_right", 8)
	margin.add_theme_constant_override("margin_top", 6)
	margin.add_theme_constant_override("margin_bottom", 6)
	textbox.gui_input.connect(_on_textbox_gui_input)
	textbox.add_child(margin)

	var column := VBoxContainer.new()
	column.add_theme_constant_override("separation", 6)
	column.mouse_filter = Control.MOUSE_FILTER_IGNORE
	margin.add_child(column)

	_text = RichTextLabel.new()
	_text.bbcode_enabled = true
	_text.fit_content = false
	_text.scroll_active = false
	_text.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_text.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_text.custom_minimum_size = Vector2.ZERO
	_text.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_text.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_text.add_theme_font_size_override("normal_font_size", 16)
	for font_name in [
		"normal_font",
		"bold_font",
		"italics_font",
		"bold_italics_font",
		"mono_font",
	]:
		_text.add_theme_font_override(font_name, DIALOGUE_FONT)
	_text.add_theme_color_override(
		"default_color",
		Color(0.06, 0.07, 0.09)
	)
	column.add_child(_text)

	_buttons = GridContainer.new()
	_buttons.columns = 2
	_buttons.add_theme_constant_override("h_separation", 6)
	_buttons.add_theme_constant_override("v_separation", 4)
	_buttons.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	column.add_child(_buttons)

	_ask_row = HBoxContainer.new()
	_ask_row.add_theme_constant_override("separation", 4)
	_ask_row.visible = false
	column.add_child(_ask_row)

	_ask_input = LineEdit.new()
	_ask_input.placeholder_text = "Type a keyword..."
	_ask_input.custom_minimum_size = Vector2(150.0, 26.0)
	_ask_input.add_theme_font_override("font", DIALOGUE_FONT)
	_ask_input.add_theme_font_size_override("font_size", 14)
	_ask_input.text_submitted.connect(_on_ask_submitted)
	_ask_row.add_child(_ask_input)

	_ask_send = Button.new()
	_ask_send.text = "Ask"
	_ask_send.custom_minimum_size = Vector2(44.0, 26.0)
	_ask_send.add_theme_font_size_override("font_size", 14)
	_ask_send.add_theme_font_override("font", DIALOGUE_FONT)
	_ask_send.pressed.connect(func() -> void: _on_ask_submitted(_ask_input.text))
	_ask_row.add_child(_ask_send)

	_ask_back = Button.new()
	_ask_back.text = "Back"
	_ask_back.custom_minimum_size = Vector2(44.0, 26.0)
	_ask_back.add_theme_font_size_override("font_size", 14)
	_ask_back.add_theme_font_override("font", DIALOGUE_FONT)
	_ask_back.pressed.connect(_on_ask_back)
	_ask_row.add_child(_ask_back)


func _connect_manager() -> void:
	dialogue_manager.say_requested.connect(_on_say_requested)
	dialogue_manager.choice_requested.connect(_on_choice_requested)
	dialogue_manager.emote_requested.connect(_on_emote_requested)
	dialogue_manager.gesture_requested.connect(_on_gesture_requested)
	dialogue_manager.move_requested.connect(_on_move_requested)
	dialogue_manager.point_requested.connect(_on_point_requested)
	dialogue_manager.wave_requested.connect(_on_wave_requested)
	dialogue_manager.gaze_requested.connect(_on_gaze_requested)
	dialogue_manager.action_requested.connect(_on_action_requested)
	dialogue_manager.finished.connect(_on_finished)


func _on_inventory_visibility_changed() -> void:
	var parent := get_parent()
	if parent == null:
		return

	var inventory := parent.get_node_or_null("Inventory") as Control
	if inventory == null:
		return

	# Opening the inventory no longer calls Consul in. It only rings the bell in
	# the top-right corner; the player presses the bell to summon him.
	if inventory.visible and _bell != null:
		_bell.call(&"appear_and_shake")


func _on_bell_called() -> void:
	summon()


## Summons Consul for the player: the intro the first time, a short "you rang"
## line afterwards. Safe to call while he is already on screen.
func summon() -> void:
	if _active:
		consul.bounce(3.0, 0.3)
		return

	if dialogue_manager.check_condition({"not_flag": "consul_intro_seen"}):
		start_intro()
	else:
		start_recall()


func start_intro() -> void:
	if _active:
		return
	if not dialogue_manager.check_condition({"not_flag": "consul_intro_seen"}):
		return

	dialogue_manager.set_flag("consul_intro_seen", true)
	_begin_appearance(_start_dialogue)


func start_recall() -> void:
	if _active:
		return

	_begin_appearance(func() -> void: dialogue_manager.start(_build_help_steps()))


## Demo Player / Comparer guide. `context` is "player" or "comparer".
func start_demo_help(context: String) -> void:
	if _active:
		consul.bounce(3.0, 0.3)
		return

	_begin_appearance(func() -> void: dialogue_manager.start(_build_demo_steps(context)))


## Shows the demo guide only the first time for this context.
func maybe_start_demo_help(context: String) -> void:
	var flag := "consul_demo_%s_seen" % context

	if bool(dialogue_manager.get_flag(flag, false)):
		return

	dialogue_manager.set_flag(flag, true)
	start_demo_help(context)


func _build_demo_steps(context: String) -> Array:
	var is_comparer := context == "comparer"
	var menu_text := (
		"I can point at the comparer controls and explain the shared clock, "
		+ "the metric rows, the differences, and the verdict."
		if is_comparer
		else
		"I can point at the player controls and explain the timeline, "
		+ "the agent inspector, the assignment overlay, and export."
	)
	return [
		{
			"say": _summon_line() + "\n" + menu_text,
			"button": "Show me",
			"emote": "happy",
			"gesture": "palm_explain",
			"gaze": "player",
		},
		{"goto": "menu"},
		{"label": "menu"},
		{
			"choice": (
				[
					{"text": "Shared clock", "goto": "timeline"},
					{"text": "Metric rows", "goto": "metrics"},
					{"text": "Differences", "goto": "differences"},
					{"text": "Verdict", "goto": "verdict"},
					{"text": "Close", "goto": "bye"},
				]
				if is_comparer
				else
				[
					{"text": "Timeline", "goto": "timeline"},
					{"text": "Inspector", "goto": "inspector"},
					{"text": "Assignment overlay", "goto": "overlay"},
					{"text": "Export", "goto": "export"},
					{"text": "Close", "goto": "bye"},
				]
			),
			"text": "What should I explain?",
			"emote": "neutral",
			"gesture": "palm_explain",
		},
		{"label": "timeline"},
		{"action": "demo_point", "args": {"target": "timeline"}},
		{"say": (
			"This is the recording clock. Scrub it to move both the world and the "
			+ "metrics; the play button and frame buttons step through the recording."
		)},
		{"goto": "menu"},
		{"label": "inspector"},
		{"action": "demo_point", "args": {"target": "inspector"}},
		{"say": (
			"The agent inspector shows the selected agent's state, route, exit, "
			+ "density and contact history at the current time. Pick an agent from "
			+ "the Agent list."
		)},
		{"goto": "menu"},
		{"label": "overlay"},
		{"action": "demo_point", "args": {"target": "overlay"}},
		{"say": (
			"Optimizer plan draws the recorded cohort assignments. Plan routes draws "
			+ "the actual corridor polyline; a flow-field run has no stored polyline, "
			+ "so it shows an assignment-only line."
		)},
		{"goto": "menu"},
		{"label": "export"},
		{"action": "demo_point", "args": {"target": "export"}},
		{"say": (
			"Export Data writes the same tidy tables as the live simulation: runs, "
			+ "agents, exits, solves, convergence, routes and the data dictionary."
		)},
		{"goto": "menu"},
		{"label": "metrics"},
		{"action": "demo_point", "args": {"target": "metrics"}},
		{"say": (
			"The metric rows are aligned on the shared clock. The final summary "
			+ "compares total time, average time, density and contact peak."
		)},
		{"goto": "menu"},
		{"label": "differences"},
		{"action": "demo_point", "args": {"target": "differences"}},
		{"say": (
			"Differences lists the configuration and summary values that changed "
			+ "between recordings. It is the first thing to check before calling a "
			+ "result a comparison."
		)},
		{"goto": "menu"},
		{"label": "verdict"},
		{"action": "demo_point", "args": {"target": "verdict"}},
		{"say": (
			"The verdict is a descriptive comparison, not a significance test. It "
			+ "does not prove one method is better from one run."
		)},
		{"goto": "menu"},
		{"label": "bye"},
		{"gesture": "palm_explain", "wave": true},
		{"end": true},
	]


func _demo_host() -> Node:
	var node := get_parent()

	while node != null:
		if node.has_method("get_consul_target"):
			return node
		node = node.get_parent()

	return null


func _begin_appearance(after_pop_in: Callable) -> void:
	_active = true
	_waving = false
	_gaze_set_for_line = false
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_play_sound(ARRIVAL_SOUND, -6.0)

	visible = true
	consul.visible = true
	consul.set_process(true)
	consul.position = _offscreen
	consul.clear_point()

	if _exit_tween != null and _exit_tween.is_valid():
		_exit_tween.kill()
	if _box_tween != null and _box_tween.is_valid():
		_box_tween.kill()

	if textbox != null:
		textbox.visible = true
		textbox.modulate.a = 0.0
		textbox.position.y = _textbox_base_y + 18.0

	if _pop_tween != null and _pop_tween.is_valid():
		_pop_tween.kill()

	_pop_tween = create_tween().set_parallel(true)
	_pop_tween.set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
	_pop_tween.tween_property(consul, "position", _home, 0.55)

	if textbox != null:
		_pop_tween.tween_property(textbox, "modulate:a", 1.0, 0.2).set_delay(0.05)
		_pop_tween.tween_property(textbox, "position:y", _textbox_base_y, 0.3).set_delay(0.02)

	_pop_tween.chain().tween_callback(func() -> void:
		consul.squash(0.16, 0.2)
		if randf() < 0.55:
			consul.blink()
		after_pop_in.call()
	)


func _start_dialogue() -> void:
	dialogue_manager.start(_build_tutorial_steps())


## Writes the built-in tutorial back out as JSON.
func save_intro_json() -> bool:
	return dialogue_manager.save_dialogue(INTRO_PATH, _build_tutorial_steps())


func _build_tutorial_steps() -> Array:
	return [
		{
			"say": (
				"Hey. I'm Consul, the project's guide. This is a 3D voxel "
				+ "evacuation simulator: agents choose exits, congestion emerges, "
				+ "and an optimizer can assign exits per cohort. I can explain the "
				+ "project, point at the controls, or help you try a demo."
			),
			"button": "Pleased to meet you",
			"emote": "happy",
			"gesture": "palm_explain",
			"gaze": "player",
		},
		{"goto": "menu"},
		{"label": "menu"},
		{
			"choice": [
				{"text": "About the project", "goto": "about"},
				{"text": "Set up a demo", "goto": "setup"},
				{"text": "Ask a question", "goto": "ask"},
				{"text": "Paper experiment", "goto": "paper"},
				{"text": "Leave", "goto": "bye"},
			],
			"text": "What should I do?",
			"emote": "neutral",
			"gesture": "palm_explain",
		},
		{"label": "about"},
		{"say": (
			"The research question is whether different multi-exit assignment "
			+ "methods produce different measured evacuation outcomes under the "
			+ "same crowd model. A* is the navigation layer, not a condition."
		)},
		{"say": (
			"The primary comparison is S1 and S2: 300 agents, four exits, ten "
			+ "conditions, ten seeds. S3 is a 600-agent scale check; S4 disables an "
			+ "exit after 20 seconds. The strongest part is the predicted-versus-"
			+ "measured error, not the optimizer's own score."
		)},
		{
			"choice": [
				{"text": "One more tidbit", "goto": "about_more"},
				{"text": "Back", "goto": "menu"},
			],
			"text": "Want another detail?",
		},
		{"label": "about_more"},
		{"say": _random_tip()},
		{
			"choice": [
				{"text": "Back", "goto": "menu"},
				{"text": "Set up a demo", "goto": "setup"},
			],
			"text": "What now?",
		},
		{"label": "setup"},
		{"action": "tutorial_fixture"},
		{"say": (
			"I built a 24 x 12 m room with two exits, a spawner and a clean "
			+ "navigation grid. The demo is ready. Press Start yourself, or "
			+ "let me start it."
		)},
		{
			"choice": [
				{"text": "I'll press Start", "goto": "start_manual"},
				{"text": "You start it", "goto": "start"},
				{"text": "Enable optimizer", "goto": "optimizer"},
				{"text": "Export last run", "goto": "export"},
				{"text": "Back", "goto": "menu"},
			],
			"text": "What next?",
			"emote": "happy",
		},
		{"label": "start_manual"},
		{"say": (
			"Open Simulation and press Start. I will wait here. Tell me when it is running."
		), "button": "Started"},
		{"goto": "after_start"},
		{"label": "start"},
		{"action": "start_run"},
		{"say": (
			"The run is starting. Open Simulation to see Start, Reset and the seed; "
			+ "F3 shows statistics and F4 shows the evacuation results."
		)},
		{"label": "after_start"},
		{
			"choice": [
				{"text": "I'll enable it", "goto": "optimizer_manual"},
				{"text": "You enable it", "goto": "optimizer"},
				{"text": "Export last run", "goto": "export"},
				{"text": "Back", "goto": "menu"},
			],
			"text": "What next?",
		},
		{"label": "optimizer_manual"},
		{"say": (
			"Open Optimizer, choose a method, and press Run once. I can explain "
			+ "the cohorts and the predicted makespan while you do it."
		), "button": "Done"},
		{"goto": "after_optimizer"},
		{"label": "optimizer"},
		{"action": "enable_optimizer"},
		{"action": "solve_once"},
		{"say": (
			"I enabled the optimizer and requested one solve. The cohort colours "
			+ "and lines are the assignment; A* still finds each route. "
			+ "Open Optimizer to see the method and the predicted makespan."
		)},
		{"label": "after_optimizer"},
		{
			"choice": [
				{"text": "I'll export it", "goto": "export_manual"},
				{"text": "You export it", "goto": "export"},
				{"text": "Back", "goto": "menu"},
			],
			"text": "What next?",
		},
		{"label": "export_manual"},
		{"say": (
			"Open Simulation and press Export Last Run, or type export last in the "
			+ "console. I will wait."
		), "button": "Done"},
		{"goto": "after_export"},
		{"label": "export"},
		{"action": "export_last"},
		{"say": (
			"I requested the tidy export. It writes runs.csv and friends to "
			+ "user://exports. Press {console} and use export last, or open the "
			+ "Simulation panel and press Open Exports."
		)},
		{"label": "after_export"},
		{
			"choice": [
				{"text": "Back", "goto": "menu"},
				{"text": "Leave", "goto": "bye"},
			],
			"text": "Anything else?",
		},
		{"label": "ask"},
		{"action": "ask_mode"},
		{"say": (
			"Ask another keyword from the menu whenever you want. I can explain "
			+ "building, simulation, exits, optimizer, plans, exports, experiments, "
			+ "seeds, statistics, or the paper batch."
		), "button": "Close"},
		{"end": true},
		{"label": "paper"},
		{"say": (
			"The paper batch is the console command experiment_paper. It runs the "
			+ "primary comparison (280 cells), same-seed reliability (18) and the "
			+ "250 ms sensitivity check (60). It writes a bundle with paper_run.json "
			+ "and ANALYSIS.md. It is long, so you can abort after the current cell."
		)},
		{
			"choice": [
				{"text": "Run it", "goto": "run_paper"},
				{"text": "Back", "goto": "menu"},
			],
			"text": "Run the full paper batch?",
			"emote": "suspicious",
		},
		{"label": "run_paper"},
		{"action": "run_paper"},
		{"say": (
			"The paper batch was requested. Use experiment_status to follow it and "
			+ "experiment_abort to stop after the current cell. The output is in "
			+ "user://experiments/paper_experiment."
		)},
		{"end": true},
		{"label": "bye"},
		{"gesture": "palm_explain", "wave": true},
		{"say": "Call me with the bell whenever you need a hand.", "button": "Close"},
		{"end": true},
	]


func _build_help_steps() -> Array:
	return [
		{
			"say": _summon_line(),
			"button": "Show me",
			"emote": "happy",
			"gesture": "palm_explain",
			"gaze": "player",
		},
		{"goto": "menu"},
		{"label": "menu"},
		{
			"choice": [
				{"text": "About the project", "goto": "about"},
				{"text": "Set up a demo", "goto": "setup"},
				{"text": "Ask a question", "goto": "ask"},
				{"text": "Paper experiment", "goto": "paper"},
				{"text": "Leave", "goto": "bye"},
			],
			"text": "What do you need?",
		},
		{"label": "about"},
		{"say": (
			"The study compares exit-assignment methods in one 3D voxel crowd "
			+ "simulator. The optimizer chooses exits; A* finds the routes."
		)},
		{"say": _random_tip()},
		{"goto": "menu"},
		{"label": "setup"},
		{"action": "tutorial_fixture"},
		{"say": "Demo built. Press Start in Simulation, or use the menu again."},
		{"goto": "menu"},
		{"label": "ask"},
		{"action": "ask_mode"},
		{"say": "Ask another keyword from the menu whenever you want.", "button": "Close"},
		{"end": true},
		{"label": "paper"},
		{"say": (
			"Use experiment_paper for the full batch: 280 primary cells, 18 repeat "
			+ "cells and 60 sensitivity cells. It writes paper_run.json and ANALYSIS.md."
		)},
		{
			"choice": [
				{"text": "Run it", "goto": "run_paper"},
				{"text": "Back", "goto": "menu"},
			],
			"text": "Run the paper batch?",
		},
		{"label": "run_paper"},
		{"action": "run_paper"},
		{"say": "Paper batch requested. Check the console for status.", "button": "Close"},
		{"end": true},
		{"label": "bye"},
		{"gesture": "palm_explain", "wave": true},
		{"end": true},
	]


func _action_key(action: StringName) -> String:
	for event in InputMap.action_get_events(action):
		if event is InputEventKey:
			return _format_key(event as InputEventKey)

	return String(action).capitalize()


func _format_key(event: InputEventKey) -> String:
	var parts: Array[String] = []

	if event.ctrl_pressed:
		parts.append("Ctrl")
	if event.alt_pressed:
		parts.append("Alt")
	if event.shift_pressed:
		parts.append("Shift")

	var key_name := OS.get_keycode_string(event.physical_keycode)
	match key_name:
		"Slash":
			key_name = "/"
		"Backslash":
			key_name = "\\"
		"Period":
			key_name = "."
		"Comma":
			key_name = ","
		"Semicolon":
			key_name = ";"
		"Apostrophe":
			key_name = "'"
		"BracketLeft":
			key_name = "["
		"BracketRight":
			key_name = "]"
		"Minus":
			key_name = "-"
		"Equal":
			key_name = "="
		"Backquote":
			key_name = "`"

	parts.append(key_name)
	return "+".join(parts)


func _on_say_requested(text: String, button_text: String) -> void:
	_show_text(text)
	_make_buttons([
		{"text": button_text, "callback": _on_continue_pressed},
	])
	consul.bounce(3.0, 0.3)


func _on_choice_requested(prompt: String, options: Array) -> void:
	var entries: Array = []

	for option_index in options.size():
		var option: Dictionary = options[option_index]
		entries.append({
			"text": "%d. %s" % [option_index + 1, String(option.get("text", "..."))],
			"callback": _on_choice_pressed.bind(option_index),
		})

	_show_text(prompt)
	_make_buttons(entries)
	consul.bounce(3.0, 0.3)


func _on_continue_pressed() -> void:
	# First press while the line is still typing reveals it; the next press
	# advances, matching the Undertale confirm behaviour.
	if _skip_typing():
		return

	_disable_buttons()
	dialogue_manager.advance()


func _on_choice_pressed(option_index: int) -> void:
	_disable_buttons()
	dialogue_manager.choose(option_index)


func _on_emote_requested(emote: String) -> void:
	consul.emotion = EMOTE_BY_NAME.get(
		emote,
		ConsulCharacter.Emotion.NEUTRAL
	)


func _on_gesture_requested(gesture: String, hand: int) -> void:
	var value = GESTURE_BY_NAME.get(
		gesture,
		ConsulCharacter.HandGesture.FIST_REST
	)

	if hand == 0:
		consul.left_hand_gesture = value
	elif hand == 1:
		consul.right_hand_gesture = value
	else:
		consul.set_hand_gestures(value, value)


func _on_gaze_requested(mode: String, target: Variant, radius: float) -> void:
	_gaze_set_for_line = true
	var resolved: Variant = _resolve_gaze_target(target)

	match mode:
		"auto":
			consul.set_gaze_auto()
		"random":
			consul.set_gaze_random()
		"cursor":
			_apply_gaze_default(resolved)
			consul.set_gaze_cursor(radius)
		"player":
			consul.set_gaze_default_position(get_viewport_rect().size * 0.5)
			consul.set_gaze_default_mode()
		"default":
			_apply_gaze_default(resolved)
			consul.set_gaze_default_mode()
		"target":
			if resolved is Node:
				consul.set_gaze_target_node(resolved)
			elif resolved is Vector2:
				consul.set_gaze_target_position(resolved)


## Picks a natural eye target for a line: mostly straight at the player, with
## occasional glances at the cursor, the textbox, or somewhere random.
func _apply_line_gaze() -> void:
	if not is_instance_valid(consul):
		return

	var view := get_viewport_rect().size
	var roll := randf()

	if roll < 0.6:
		consul.set_gaze_default_position(view * 0.5)
		consul.set_gaze_default_mode()
	elif roll < 0.78:
		consul.set_gaze_cursor(950.0)
	elif roll < 0.9 and textbox != null:
		consul.set_gaze_target_position(
			textbox.global_position + Vector2(187.0, 117.0)
		)
	else:
		consul.set_gaze_random()


func _on_action_requested(action: String, args: Dictionary) -> void:
	if _execute_action(action, args):
		dialogue_manager.advance()


## Performs a tutorial action. Returns true when the dialogue should advance;
## the ask action returns false because the player is typing.
func _execute_action(action: String, args: Dictionary) -> bool:
	if action == "demo_point":
		var host := _demo_host()
		var target_name := String(args.get("target", ""))

		if host != null and host.has_method("get_consul_target"):
			var target: Node = host.call("get_consul_target", target_name)

			if target != null and is_instance_valid(target):
				consul.clear_point()
				consul.move_toward_node(target, Vector2(-260.0, -40.0), 0.45)
				consul.point_at_node(target)
				consul.bounce(2.0, 0.25)
				_gaze_set_for_line = true
		return true

	var bridge := get_tree().get_first_node_in_group("optimizer_bridge")
	var parent := get_parent()

	match action:
		"tutorial_fixture":
			var fixture := get_node_or_null("/root/ExperimentFixture")

			if fixture != null:
				if fixture.has_method("clear_experiment_placeables"):
					fixture.call("clear_experiment_placeables")
				GlobalData.kill_all_npcs()
				fixture.call("build_preset", "tutorial")
				var fixture_bridge := get_tree().get_first_node_in_group("optimizer_bridge")

				if fixture_bridge != null and fixture_bridge.has_method("refresh_grid_reference"):
					fixture_bridge.call("refresh_grid_reference")
			return true

		"start_run":
			GlobalData.start_spawning()
			SimRecorder.set_recording_enabled(true)
			return true

		"reset_run":
			GlobalData.reset_spawning()
			return true

		"enable_optimizer":
			if bridge == null:
				return true

			bridge.call("set_enabled", true)
			bridge.call("set_algorithm", "greedy_congestion")
			bridge.call("set_auto_solve", false)
			var panel := parent.get_node_or_null("Inventory/OptimizerPanel")

			if panel != null and panel.has_method("open_panel"):
				panel.call("open_panel")
			return true

		"solve_once":
			if bridge != null:
				bridge.call("request_solve")
			return true

		"export_last":
			var demo_id := SimRecorder.get_demo_id()

			if not demo_id.is_empty():
				var export := ExperimentExporter.export_demo(demo_id)
				_last_query = {
					"text": "Exported %d run(s) to %s" % [
						int(export.get("runs", 0)),
						String(export.get("output_display", "")),
					],
				}
			else:
				_last_query = {"text": "No recorded demo yet. Start a run first."}
			return true

		"run_paper":
			ExperimentRunner.call_deferred(
				"start_paper_experiment",
				{"resume": true}
			)
			return true

		"show_results":
			if parent != null:
				var results := parent.get_node_or_null("EvacuationResults") as CanvasItem
				var statistics := parent.get_node_or_null("Statistics_Hud") as CanvasItem

				if results != null:
					results.visible = true
				if statistics != null:
					statistics.visible = false
			return true

		"open_inventory":
			if parent != null:
				var inventory := parent.get_node_or_null("Inventory") as CanvasItem

				if inventory != null:
					inventory.visible = true
			return true

		"ask_mode":
			_show_ask_mode()
			return false

	return true


func _show_ask_mode() -> void:
	if _ask_row == null:
		return

	_ask_row.visible = true
	_ask_input.text = ""
	_show_text("Type a keyword and I will answer. Try inventory, simulation, exit, optimizer, plan, export, experiment, seed, statistics, or paper.", func() -> void: _ask_input.grab_focus())
	call_deferred("_fit_textbox")


func _on_ask_submitted(text: String) -> void:
	var query := text.strip_edges()

	if query.is_empty():
		return

	_ask_row.visible = false
	_ask_input.release_focus()
	_last_query = _find_query(query)
	_show_text(String(_last_query.get("text", "I do not know that one.")))
	_make_buttons(_query_action_entries())
	call_deferred("_fit_textbox")


func _query_action_entries() -> Array:
	var entries: Array = [
		{"text": "Ask another", "callback": _show_ask_mode},
	]

	if not String(_last_query.get("action", "")).is_empty():
		entries.append({
			"text": "Do it",
			"callback": _on_query_action_pressed,
		})

	entries.append({"text": "Back", "callback": _on_ask_back})
	return entries


func _on_query_action_pressed() -> void:
	var action := String(_last_query.get("action", ""))

	if action.is_empty():
		_on_ask_back()
		return

	_execute_action(action, {})
	_show_text(String(_last_query.get("result", "Done. Check the console.")), _on_ask_back)


func _on_ask_back() -> void:
	if _ask_row != null:
		_ask_row.visible = false
	if _ask_input != null:
		_ask_input.release_focus()
	call_deferred("_fit_textbox")
	dialogue_manager.advance()


func _random_tip() -> String:
	return RANDOM_TIPS[randi() % RANDOM_TIPS.size()]


func _summon_line() -> String:
	var now := Time.get_ticks_msec()
	var rapid := _last_summon_ms > 0 and now - _last_summon_ms < 8000
	_summon_count = _summon_count + 1 if rapid else 1
	_last_summon_ms = now

	if rapid:
		if _summon_count % 4 == 0:
			return EASTER_EGGS[randi() % EASTER_EGGS.size()]
		return ANNOYED_LINES[randi() % ANNOYED_LINES.size()]

	var greeting := GREETINGS[randi() % GREETINGS.size()]

	if randf() < 0.58:
		var lead := TIP_LEADS[randi() % TIP_LEADS.size()]
		return "%s %s%s" % [greeting, lead, _random_tip()]

	return greeting


func _find_query(text: String) -> Dictionary:
	var query := text.to_lower().strip_edges()

	for entry_value: Variant in QUERY_ENTRIES:
		var entry: Dictionary = entry_value

		for keyword_value: Variant in entry.get("keywords", []):
			if query.contains(String(keyword_value).to_lower()):
				return entry.duplicate(true)

	return {
		"text": (
			"I do not have an answer for that keyword. Ask about inventory, "
			+ "simulation, exit, spawner, optimizer, cohort, plan, route, export, "
			+ "experiment, paper, seed, statistics, results, water or hazard."
		),
	}


func _apply_gaze_default(value: Variant) -> void:
	if value is Node:
		consul.set_gaze_default_node(value)
	elif value is Vector2:
		consul.set_gaze_default_position(value)


func _resolve_gaze_target(value: Variant) -> Variant:
	if value == null:
		return null
	if value is NodePath:
		return _resolve_node(value)
	if value is Node or value is Vector2:
		return value
	return null


func _on_move_requested(target: NodePath, offset: Vector2) -> void:
	var node := _resolve_node(target)
	if node == null:
		dialogue_manager.advance()
		return

	consul.move_toward_node(node, offset, 0.55)
	await get_tree().create_timer(0.6).timeout
	dialogue_manager.advance()


func _on_point_requested(target: NodePath) -> void:
	var node := _resolve_node(target)
	if node == null:
		dialogue_manager.advance()
		return

	consul.point_at_node(node)
	await get_tree().create_timer(0.7).timeout
	consul.clear_point()
	dialogue_manager.advance()


func _on_wave_requested() -> void:
	_waving = true
	consul.wave_goodbye(0.9)


func _on_finished() -> void:
	if _waving:
		_waving = false
		await get_tree().create_timer(0.9).timeout

	_pop_out()


func _pop_out() -> void:
	_active = false

	if _pop_tween != null and _pop_tween.is_valid():
		_pop_tween.kill()
	if _box_tween != null and _box_tween.is_valid():
		_box_tween.kill()

	_stop_typing()
	_stop_voices()
	_play_sound(EXIT_SOUND, -8.0)
	_clear_buttons()
	if _ask_row != null:
		_ask_row.visible = false

	_collapse_textbox()

	if _exit_tween != null and _exit_tween.is_valid():
		_exit_tween.kill()

	_exit_tween = create_tween()
	_exit_tween.set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_IN)
	_exit_tween.tween_property(consul, "position", _offscreen, 0.36)
	_exit_tween.tween_callback(_finish_pop_out)


## Shrinks the middle of the panel horizontally first, then fades it out, so
## leaving feels like the box folds back toward Consul instead of vanishing.
func _collapse_textbox() -> void:
	if textbox == null or _box_margin == null:
		return

	_fit_signature = Vector4(-1.0, -1.0, -1.0, -1.0)

	if _text != null:
		_text.text = ""
		_text.visible_characters = 0

	var target_width := 120.0
	var body_width := target_width + 17.0
	var side_offset := body_width * 0.5 + 14.0
	var duration := 0.22

	if _box_tween != null and _box_tween.is_valid():
		_box_tween.kill()

	_box_tween = create_tween().set_parallel(true)
	_box_tween.set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_IN)
	_box_tween.tween_property(
		_box_margin,
		"size",
		Vector2(target_width, _box_margin.size.y),
		duration
	)
	_box_tween.tween_property(
		_box_margin,
		"position",
		Vector2(187.0 - target_width * 0.5, _box_margin.position.y),
		duration
	)

	if _box_body != null:
		_box_tween.tween_property(
			_box_body,
			"scale",
			Vector2(body_width / 178.0, _body_scale_y),
			duration
		)
	if _box_left != null:
		_box_tween.tween_property(
			_box_left,
			"position",
			Vector2(187.0 - side_offset, 117.0),
			duration
		)
	if _box_right != null:
		_box_tween.tween_property(
			_box_right,
			"position",
			Vector2(187.0 + side_offset, 117.0),
			duration
		)

	_box_tween.tween_property(
		textbox,
		"size",
		Vector2(375.0, textbox.size.y),
		duration
	)
	_box_tween.tween_property(
		textbox,
		"position",
		Vector2(_textbox_base_x, textbox.position.y),
		duration
	)
	_box_tween.tween_property(
		textbox,
		"modulate:a",
		0.0,
		0.14
	).set_delay(0.08)


func _finish_pop_out() -> void:
	if _active:
		return

	consul.visible = false
	consul.set_process(false)
	consul.position = _offscreen

	if textbox != null:
		textbox.visible = false
		textbox.modulate.a = 1.0

	visible = false
	mouse_filter = Control.MOUSE_FILTER_IGNORE


func _dismiss() -> void:
	dialogue_manager.stop()
	_pop_out()


func _show_text(text: String, on_done: Callable = Callable()) -> void:
	if not _gaze_set_for_line:
		_apply_line_gaze()
	_gaze_set_for_line = false

	var formatted := text
	formatted = formatted.replace(
		"{console}",
		_action_key("ui_console_toggle")
	)
	formatted = formatted.replace(
		"{statistics}",
		_action_key("ui_statistics_toggle")
	)
	formatted = formatted.replace(
		"{results}",
		_action_key("ui_results_toggle")
	)

	if _text != null:
		_clear_buttons()
		_text.text = formatted
		_text.visible_characters = 0

	if textbox != null:
		textbox.visible = true

	if consul.visible:
		consul.bounce(1.6, 0.22)
		if randf() < 0.3:
			consul.blink()
	if _box_arrow != null:
		_box_arrow.scale = Vector2(1.22, 1.22)
		if _arrow_tween != null and _arrow_tween.is_valid():
			_arrow_tween.kill()
		_arrow_tween = create_tween()
		_arrow_tween.tween_property(
			_box_arrow,
			"scale",
			Vector2.ONE,
			0.22
		).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)

	_reveal_chars = 0.0
	_reveal_target = _text.get_total_character_count() if _text != null else 0
	_reveal_delay = 0.0
	_blip_cooldown = 0.0
	_on_reveal_done = on_done
	_typing = _reveal_target > 0

	_fit_textbox()
	call_deferred("_fit_textbox")

	if not _typing:
		_finish_reveal()


func _fit_textbox() -> void:
	if _text == null or _box_margin == null or textbox == null:
		return

	var view_width := get_viewport_rect().size.x
	var visible_chars := _text.visible_characters
	var chars := (
		maxi(1, visible_chars)
		if visible_chars >= 0
		else _text.get_total_character_count()
	)

	# Grow with the visible line, but never further than the buttons need.
	var text_width := 250.0 + float(chars) * 2.2
	var max_width := minf(620.0, maxf(260.0, view_width - 96.0))
	var content_width := ceilf(clampf(
		maxf(250.0, maxf(text_width, _grid_width_need())),
		250.0,
		max_width
	))

	# The text is allowed to fill the container, so its own width never forces
	# the panel to snap. That lets the whole box tween instead of jumping.
	_text.custom_minimum_size = Vector2.ZERO

	var content_height := 80.0

	if _typing and visible_chars >= 0:
		# Size to the part of the line that is actually visible, not to the
		# whole paragraph, so a long line does not make the box pulse at the
		# start before its width has grown.
		var usable := maxf(80.0, _box_margin.size.x - 16.0)
		var per_line := maxf(8.0, usable / 7.0)
		var lines := maxi(1, ceili(float(maxi(chars, 1)) / per_line))
		content_height = maxf(20.0, minf(180.0, float(lines) * 20.0))
	else:
		content_height = maxf(20.0, _text.get_content_height())
	var grid_height := 0.0
	var ask_height := 0.0

	if _buttons != null:
		grid_height = _buttons.get_combined_minimum_size().y
	if _ask_row != null and _ask_row.visible:
		ask_height = _ask_row.get_combined_minimum_size().y

	var extra_height := 0.0
	if grid_height > 0.0:
		extra_height += 6.0 + grid_height
	if ask_height > 0.0:
		extra_height += 6.0 + ask_height

	var margin_height := maxf(156.0, content_height + 12.0 + extra_height)
	var body_width := content_width + 17.0
	var box_width := maxf(375.0, body_width + 30.0)
	var box_height := maxf(234.0, 39.0 + margin_height + 8.0)

	# Keep the whole panel on screen: slide it inward instead of clipping.
	var base_center := (
		textbox.global_position.x - textbox.position.x + _textbox_base_x + 187.0
	)
	var half_width := body_width * 0.5 + 28.0
	var box_x := _textbox_base_x

	if base_center + half_width > view_width - 8.0:
		box_x -= base_center + half_width - (view_width - 8.0)
	elif base_center - half_width < 8.0:
		box_x += 8.0 - (base_center - half_width)

	var signature := Vector4(content_width, margin_height, box_width, box_x)

	if _same_fit(signature):
		return

	_fit_signature = signature
	_tween_textbox(content_width, margin_height, body_width, box_width, box_height, box_x)


## True when the last fit already targets these values, so we do not restart a
## tween for every revealed character.
func _same_fit(signature: Vector4) -> bool:
	return (
		absf(signature.x - _fit_signature.x) < 0.6
		and absf(signature.y - _fit_signature.y) < 0.6
		and absf(signature.z - _fit_signature.z) < 0.6
		and absf(signature.w - _fit_signature.w) < 0.6
	)


## Tween every part of the panel together so width and height ease instead of
## snapping when a line starts, finishes, or gains a new row of buttons.
func _tween_textbox(
	content_width: float,
	margin_height: float,
	body_width: float,
	box_width: float,
	box_height: float,
	box_x: float
) -> void:
	if _box_tween != null and _box_tween.is_valid():
		_box_tween.kill()

	_box_tween = create_tween().set_parallel(true)
	_box_tween.set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)

	var duration := 0.16 if _typing else 0.24
	var margin_position := Vector2(187.0 - content_width * 0.5, 39.0)

	_box_tween.tween_property(_box_margin, "size", Vector2(content_width, margin_height), duration)
	_box_tween.tween_property(_box_margin, "position", margin_position, duration)

	if _box_body != null:
		_box_tween.tween_property(
			_box_body,
			"scale",
			Vector2(body_width / 178.0, _body_scale_y),
			duration
		)

	var side_offset := body_width * 0.5 + 14.0

	if _box_left != null:
		_box_tween.tween_property(
			_box_left,
			"position",
			Vector2(187.0 - side_offset, 117.0),
			duration
		)
	if _box_right != null:
		_box_tween.tween_property(
			_box_right,
			"position",
			Vector2(187.0 + side_offset, 117.0),
			duration
		)

	_box_tween.tween_property(
		textbox,
		"size",
		Vector2(box_width, box_height),
		duration
	)
	_box_tween.tween_property(
		textbox,
		"position",
		Vector2(box_x, textbox.position.y),
		duration
	)

	_box_tween.chain().tween_callback(func() -> void: _fit_textbox())


## Width the button grid wants with its current labels, so the box only widens
## enough to fit the choices instead of jumping to its maximum.
func _grid_width_need() -> float:
	if _buttons == null or _buttons.get_child_count() == 0:
		return 0.0

	var columns := maxi(1, _buttons.columns)
	var widths: Array[float] = []

	for child: Node in _buttons.get_children():
		if child is not Button:
			continue

		var button := child as Button
		widths.append(_button_natural_width(button.text))

	if widths.is_empty():
		return 0.0

	var total := float(columns - 1) * 6.0

	for column in columns:
		var column_width := 0.0
		var index := column

		while index < widths.size():
			column_width = maxf(column_width, widths[index])
			index += columns

		total += column_width

	return total + 16.0


func _button_natural_width(label: String) -> float:
	var label_width := DIALOGUE_FONT.get_string_size(
		label,
		HORIZONTAL_ALIGNMENT_LEFT,
		-1,
		15
	).x

	return clampf(label_width + 28.0, 72.0, 300.0)


func _make_buttons(entries: Array) -> void:
	if _buttons == null:
		return

	_clear_buttons()

	var single := entries.size() <= 1
	_buttons.columns = 1 if single else 2

	for entry: Dictionary in entries:
		var button := Button.new()
		button.text = String(entry["text"])
		button.custom_minimum_size = Vector2(_button_natural_width(button.text), 30.0)
		button.size_flags_horizontal = (
			Control.SIZE_SHRINK_BEGIN if single else Control.SIZE_EXPAND_FILL
		)
		button.alignment = (
			HORIZONTAL_ALIGNMENT_CENTER if single else HORIZONTAL_ALIGNMENT_LEFT
		)
		button.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		button.add_theme_font_size_override("font_size", 15)
		button.add_theme_font_override("font", DIALOGUE_FONT)
		var callback: Callable = entry["callback"]
		button.pressed.connect(callback)
		_buttons.add_child(button)

	_animate_buttons()
	call_deferred("_fit_textbox")


## Buttons squash in from a thin horizontal bar while the line is still typing,
## one after another. They start on Consul's side of the panel so they do not
## creep away from where the player is already looking.
func _animate_buttons() -> void:
	if _buttons == null:
		return

	_kill_button_tweens()
	var count := _buttons.get_child_count()
	var columns := maxi(1, _buttons.columns)
	var rows := maxi(1, ceili(float(count) / float(columns)))
	var from_right := _consul_on_right()
	var index := 0

	for child: Node in _buttons.get_children():
		if child is not Control:
			continue

		var control := child as Control
		var button_index := index
		var slot := index

		if from_right:
			if columns <= 1:
				slot = count - 1 - index
			else:
				var column := index % columns
				var row := int(float(index) / float(columns))
				slot = (columns - 1 - column) * rows + row

		control.visible = false
		control.modulate.a = 0.0
		control.scale = Vector2(0.18, 1.0)
		control.resized.connect(func() -> void:
			if is_instance_valid(control):
				control.pivot_offset = control.size * 0.5
		)

		var tween := create_tween()
		_button_tweens.append(tween)
		tween.tween_interval(0.03 + float(slot) * 0.09)
		tween.tween_callback(func() -> void:
			if not is_instance_valid(control):
				return

			control.visible = true
			control.pivot_offset = control.get_combined_minimum_size() * 0.5
			control.scale = Vector2(0.18, 1.0)
			control.modulate.a = 0.0

			if button_index == 0 and control is Button:
				(control as Button).grab_focus()

			_fit_textbox()
		)
		tween.tween_property(control, "scale:x", 1.14, 0.18).set_trans(
			Tween.TRANS_BACK
		).set_ease(Tween.EASE_OUT)
		tween.parallel().tween_property(control, "modulate:a", 1.0, 0.12)
		tween.tween_property(control, "scale:x", 0.95, 0.08).set_trans(
			Tween.TRANS_SINE
		).set_ease(Tween.EASE_IN_OUT)
		tween.tween_property(control, "scale:x", 1.0, 0.08).set_trans(
			Tween.TRANS_SINE
		).set_ease(Tween.EASE_OUT)

		index += 1


func _consul_on_right() -> bool:
	if consul == null or textbox == null:
		return true

	var box_center := textbox.global_position.x + 187.0
	return consul.global_position.x >= box_center


func _kill_button_tweens() -> void:
	for tween: Tween in _button_tweens:
		if tween != null and tween.is_valid():
			tween.kill()

	_button_tweens.clear()


func _clear_buttons() -> void:
	if _buttons == null:
		return

	_kill_button_tweens()

	for child in _buttons.get_children():
		_buttons.remove_child(child)
		child.queue_free()


func _disable_buttons() -> void:
	if _buttons == null:
		return

	for child in _buttons.get_children():
		if child is Button:
			(child as Button).disabled = true


func _resolve_node(path: NodePath) -> Node:
	var node := get_node_or_null(path)
	if node != null:
		return node

	var scene := get_tree().current_scene
	if scene != null:
		return scene.get_node_or_null(path)

	return null
