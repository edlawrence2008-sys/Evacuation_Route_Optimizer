class_name DebugOverlayTheme
extends RefCounted

## Shared visual theme and BBCode formatting helpers for the unified F3 (Stats),
## F4 (Evacuation Results), and F9 (Movement Debug) HUD overlays.

const BG_COLOR := Color(0.035, 0.045, 0.070, 0.84)
const BORDER_COLOR := Color(0.32, 0.56, 0.72, 0.55)
const TEXT_COLOR := Color(0.92, 0.95, 0.98, 1.0)
const FONT_SIZE: int = 13

const COLOR_HEADER := "#7dd3fc"
const COLOR_SECTION := "#ffd666"
const COLOR_LABEL := "#94a3b8"
const COLOR_VALUE := "#f8fafc"
const COLOR_GOOD := "#4ade80"
const COLOR_WARN := "#fbbf24"
const COLOR_BAD := "#f87171"
const COLOR_MUTED := "#64748b"

const FOOTER_TEXT := "[color=#64748b]F3 Stats · F4 Results · F9 Movement[/color]"


static func make_panel_style(accent_border: Color = BORDER_COLOR) -> StyleBoxFlat:
	var style := StyleBoxFlat.new()
	style.bg_color = BG_COLOR
	style.border_color = accent_border
	style.set_border_width_all(1)
	style.border_width_left = 3
	style.set_corner_radius_all(4)
	style.content_margin_left = 10.0
	style.content_margin_right = 10.0
	style.content_margin_top = 8.0
	style.content_margin_bottom = 8.0
	return style


static func apply_to_rich_text(rtl: RichTextLabel, accent_border: Color = BORDER_COLOR) -> void:
	if rtl == null:
		return
	rtl.bbcode_enabled = true
	rtl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	rtl.add_theme_stylebox_override("normal", make_panel_style(accent_border))
	rtl.add_theme_color_override("default_color", TEXT_COLOR)
	for key: String in [
		"normal_font_size",
		"bold_font_size",
		"italics_font_size",
		"bold_italics_font_size",
		"mono_font_size",
	]:
		rtl.add_theme_font_size_override(key, FONT_SIZE)


static func header(title: String, hotkey: String) -> String:
	return "[b][color=%s]%s[/color][/b]  [color=%s][%s][/color]" % [
		COLOR_HEADER, title, COLOR_MUTED, hotkey
	]


static func section(title: String) -> String:
	return "[b][color=%s]%s[/color][/b]" % [COLOR_SECTION, title]


static func kv(label: String, value: String) -> String:
	return "[color=%s]%s[/color] [color=%s]%s[/color]" % [
		COLOR_LABEL, label, COLOR_VALUE, value
	]


static func badge(text: String, active: bool) -> String:
	if active:
		return "[b][color=%s]%s[/color][/b]" % [COLOR_GOOD, text]
	return "[color=%s]%s[/color]" % [COLOR_MUTED, text]
