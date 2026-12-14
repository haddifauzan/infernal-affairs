class_name CommandNoteHUD
extends PanelContainer

## CommandNoteHUD.gd
## Tactical Natural-Language Command UI for Tahap 5 (Modul 10 & 11).
## Supports:
##   - Briefing Awal (before/at spawn, no cooldown, auto-pause)
##   - Live Re-Command (Ally-1 / Ally-2 / Ally-3 / All, 15s cooldown per agent, auto-pause)
##   - 3 Quick Demo Presets
##   - Live 30s Respawn & 15s Command Cooldown indicators
##   - [API Key] Settings panel (saves to user://llm_config.cfg)

signal command_submitted(target: String, note: String)
signal briefing_completed()
signal pause_state_requested(should_pause: bool)

const COMMAND_COOLDOWN_SEC: float = 15.0

var llm_controller: LLMAgentController = null
var allies_ref: Array = []

var is_initial_briefing: bool = false
var _last_was_initial_briefing: bool = false
var selected_target: String = "All"
var agent_cooldowns: Dictionary = {
	"Ally-1": 0.0,
	"Ally-2": 0.0,
	"Ally-3": 0.0
}

# --- UI Nodes ---
var title_label: Label
var mode_icon_rect: TextureRect
var mode_badge: Label
var conn_banner_panel: PanelContainer
var conn_banner_label: Label
var btn_test_conn: Button
var btn_api_settings: Button
var api_settings_box: VBoxContainer
var gemini_input: LineEdit
var groq_input: LineEdit

var ally_status_labels: Dictionary = {}
var target_buttons: Dictionary = {}
var note_input: TextEdit
var cooldown_label: Label
var error_alert_panel: PanelContainer
var error_alert_label: Label
var btn_send: Button
var btn_close_or_skip: Button

func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	anchor_left = 0.0
	anchor_top = 0.0
	anchor_right = 0.0
	anchor_bottom = 0.0
	custom_minimum_size = Vector2(560, 0)
	_setup_panel_style()
	_build_ui()
	call_deferred("_recenter_in_viewport")

func initialize(controller: LLMAgentController, allies: Array) -> void:
	llm_controller = controller
	allies_ref = allies
	if llm_controller:
		if not llm_controller.mode_changed.is_connected(_on_llm_mode_changed):
			llm_controller.mode_changed.connect(_on_llm_mode_changed)
		if not llm_controller.connection_status_updated.is_connected(_on_connection_status_updated):
			llm_controller.connection_status_updated.connect(_on_connection_status_updated)
		if not llm_controller.command_completed.is_connected(_on_llm_command_completed):
			llm_controller.command_completed.connect(_on_llm_command_completed)
		if not llm_controller.command_rejected.is_connected(_on_llm_command_rejected):
			llm_controller.command_rejected.connect(_on_llm_command_rejected)
		_on_connection_status_updated(
			llm_controller.get_active_mode_label(),
			llm_controller.connection_state,
			llm_controller.connection_detail
		)

func open_initial_briefing() -> void:
	is_initial_briefing = true
	_last_was_initial_briefing = true
	selected_target = "Ally-1"
	_refresh_target_buttons()
	if error_alert_panel:
		error_alert_panel.visible = false
	title_label.text = "✦ BRIEFING AWAL ALLY SQUAD (TAHAP 5) ✦"
	btn_send.text = "Spawn & Kirim Perintah"
	btn_close_or_skip.text = "Lewati (Belum Spawn)"
	note_input.text = "Cegat kurir pembawa kristal di jalur barat secara aman, hindari jembatan tengah saat bahaya."
	visible = true
	pause_state_requested.emit(true)
	call_deferred("_recenter_in_viewport")
	note_input.grab_focus()

func open_live_command() -> void:
	is_initial_briefing = false
	_last_was_initial_briefing = false
	_refresh_target_buttons()
	if error_alert_panel:
		error_alert_panel.visible = false
	title_label.text = "✦ LIVE RE-COMMAND (CATATAN TAKTIS ALLY) ✦"
	btn_send.text = "Kirim Catatan ke LLM"
	btn_close_or_skip.text = "Tutup [ESC]"
	visible = true
	pause_state_requested.emit(true)
	if llm_controller and llm_controller.connection_state == "DISCONNECTED" and (llm_controller.gemini_api_key != "" or llm_controller.groq_api_key != ""):
		llm_controller.test_api_connection()
	call_deferred("_recenter_in_viewport")
	note_input.grab_focus()

func _recenter_in_viewport() -> void:
	custom_minimum_size = Vector2(560, 0)
	reset_size()
	var vp := get_viewport()
	if not vp:
		return
	var vp_size := vp.get_visible_rect().size
	var panel_size := size
	if panel_size.x < 100.0:
		panel_size = get_combined_minimum_size()
	position = Vector2(
		maxf(16.0, (vp_size.x - panel_size.x) * 0.5),
		maxf(16.0, (vp_size.y - panel_size.y) * 0.5)
	)

func close_panel() -> void:
	visible = false
	api_settings_box.visible = false
	if is_initial_briefing:
		is_initial_briefing = false
		briefing_completed.emit()
	pause_state_requested.emit(false)

func is_typing_note() -> bool:
	if not visible:
		return false
	return note_input.has_focus() or gemini_input.has_focus() or groq_input.has_focus()

func _process(delta: float) -> void:
	# Command cooldowns tick only when game is unpaused
	if not get_tree().paused:
		for aid in agent_cooldowns.keys():
			if agent_cooldowns[aid] > 0.0:
				agent_cooldowns[aid] = maxf(0.0, agent_cooldowns[aid] - delta)

	if visible:
		_refresh_ally_status_strip()
		_refresh_cooldown_and_send_btn()

func _setup_panel_style() -> void:
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.07, 0.09, 0.14, 0.96)
	sb.border_width_left = 2
	sb.border_width_top = 2
	sb.border_width_right = 2
	sb.border_width_bottom = 2
	sb.border_color = Color(0.25, 0.80, 1.0, 0.85)
	sb.corner_radius_top_left = 10
	sb.corner_radius_top_right = 10
	sb.corner_radius_bottom_left = 10
	sb.corner_radius_bottom_right = 10
	sb.content_margin_left = 14
	sb.content_margin_top = 12
	sb.content_margin_right = 14
	sb.content_margin_bottom = 12
	add_theme_stylebox_override("panel", sb)

func _build_ui() -> void:
	var vbox := VBoxContainer.new()
	vbox.add_theme_constant_override("separation", 8)
	add_child(vbox)

	# --- Header ---
	var header := HBoxContainer.new()
	header.add_theme_constant_override("separation", 6)
	vbox.add_child(header)

	var scroll_tex: Texture2D = load("res://assets/sprites/ui/skills/icon_command_scroll.png")
	if scroll_tex:
		var scroll_icon := TextureRect.new()
		scroll_icon.texture = scroll_tex
		scroll_icon.custom_minimum_size = Vector2(22, 22)
		scroll_icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		scroll_icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		header.add_child(scroll_icon)

	title_label = Label.new()
	title_label.text = "✦ LIVE RE-COMMAND (CATATAN TAKTIS ALLY) ✦"
	title_label.add_theme_color_override("font_color", Color(0.35, 0.90, 1.0))
	title_label.add_theme_font_size_override("font_size", 13)
	title_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	header.add_child(title_label)

	var modes_tex: Texture2D = load("res://assets/sprites/ui/skills/icon_llm_modes.png")
	if modes_tex:
		mode_icon_rect = TextureRect.new()
		var atlas := AtlasTexture.new()
		atlas.atlas = modes_tex
		atlas.region = Rect2(32, 0, 16, 16)
		mode_icon_rect.texture = atlas
		mode_icon_rect.custom_minimum_size = Vector2(16, 16)
		mode_icon_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		mode_icon_rect.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		header.add_child(mode_icon_rect)

	mode_badge = Label.new()
	mode_badge.text = "OFFLINE FALLBACK"
	mode_badge.add_theme_font_size_override("font_size", 10)
	mode_badge.add_theme_color_override("font_color", Color(1.0, 0.75, 0.25))
	header.add_child(mode_badge)

	btn_test_conn = Button.new()
	btn_test_conn.text = "↻ Cek API"
	btn_test_conn.tooltip_text = "Cek koneksi Gemini / Groq API"
	btn_test_conn.add_theme_font_size_override("font_size", 11)
	_style_button(btn_test_conn, Color(0.12, 0.28, 0.42, 0.98), Color(0.35, 0.80, 1.0, 0.92), Color(0.18, 0.40, 0.58, 1.0), Color(0.95, 0.99, 1.0))
	btn_test_conn.pressed.connect(func():
		if llm_controller:
			llm_controller.test_api_connection()
	)
	header.add_child(btn_test_conn)

	btn_api_settings = Button.new()
	btn_api_settings.text = "⚙ API Key"
	_style_button(btn_api_settings, Color(0.18, 0.16, 0.30, 0.95), Color(0.55, 0.48, 0.88, 0.9), Color(0.26, 0.22, 0.42, 1.0))
	btn_api_settings.pressed.connect(func():
		api_settings_box.visible = not api_settings_box.visible
		call_deferred("_recenter_in_viewport")
	)
	header.add_child(btn_api_settings)

	# --- Connection Status Banner (Shows OFFLINE / DISCONNECTED / CONNECTED clearly) ---
	conn_banner_panel = PanelContainer.new()
	var cb_sb := StyleBoxFlat.new()
	cb_sb.bg_color = Color(0.16, 0.13, 0.08, 0.92)
	cb_sb.border_color = Color(0.95, 0.70, 0.22, 0.85)
	cb_sb.set_border_width_all(1)
	cb_sb.set_corner_radius_all(5)
	cb_sb.content_margin_left = 8
	cb_sb.content_margin_right = 8
	cb_sb.content_margin_top = 4
	cb_sb.content_margin_bottom = 4
	conn_banner_panel.add_theme_stylebox_override("panel", cb_sb)
	vbox.add_child(conn_banner_panel)

	conn_banner_label = Label.new()
	conn_banner_label.text = "⚠ MODE OFFLINE: Mengecek konfigurasi API Key..."
	conn_banner_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	conn_banner_label.add_theme_font_size_override("font_size", 10)
	conn_banner_label.add_theme_color_override("font_color", Color(1.0, 0.82, 0.35))
	conn_banner_panel.add_child(conn_banner_label)

	# --- Collapsible API Key Settings ---
	api_settings_box = VBoxContainer.new()
	api_settings_box.visible = false
	api_settings_box.add_theme_constant_override("separation", 4)
	vbox.add_child(api_settings_box)

	var api_hint := Label.new()
	api_hint.text = "Opsional: Isi API Key (tersimpan lokal di user://llm_config.cfg). Kosong = Offline Fallback."
	api_hint.add_theme_font_size_override("font_size", 10)
	api_hint.add_theme_color_override("font_color", Color(0.75, 0.80, 0.88))
	api_settings_box.add_child(api_hint)

	var gem_row := HBoxContainer.new()
	api_settings_box.add_child(gem_row)
	var gem_lbl := Label.new()
	gem_lbl.text = "Gemini Key:"
	gem_lbl.custom_minimum_size = Vector2(82, 0)
	gem_lbl.add_theme_font_size_override("font_size", 11)
	gem_row.add_child(gem_lbl)
	gemini_input = LineEdit.new()
	gemini_input.secret = true
	gemini_input.placeholder_text = "AIza... (Primary)"
	gemini_input.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	gem_row.add_child(gemini_input)

	var groq_row := HBoxContainer.new()
	api_settings_box.add_child(groq_row)
	var groq_lbl := Label.new()
	groq_lbl.text = "Groq Key:"
	groq_lbl.custom_minimum_size = Vector2(82, 0)
	groq_lbl.add_theme_font_size_override("font_size", 11)
	groq_row.add_child(groq_lbl)
	groq_input = LineEdit.new()
	groq_input.secret = true
	groq_input.placeholder_text = "gsk_... (Failover)"
	groq_input.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	groq_row.add_child(groq_input)

	var btn_save_api := Button.new()
	btn_save_api.text = "Simpan API Key"
	_style_button(btn_save_api, Color(0.10, 0.36, 0.52, 0.98), Color(0.35, 0.85, 1.0, 0.95), Color(0.15, 0.48, 0.68, 1.0))
	btn_save_api.pressed.connect(_on_save_api_pressed)
	api_settings_box.add_child(btn_save_api)

	# --- Ally Status Strip (HP & 30s Respawn Timer) ---
	var status_panel := PanelContainer.new()
	var sp_style := StyleBoxFlat.new()
	sp_style.bg_color = Color(0.11, 0.14, 0.21, 0.9)
	sp_style.corner_radius_top_left = 6
	sp_style.corner_radius_top_right = 6
	sp_style.corner_radius_bottom_left = 6
	sp_style.corner_radius_bottom_right = 6
	sp_style.content_margin_left = 8
	sp_style.content_margin_top = 6
	sp_style.content_margin_right = 8
	sp_style.content_margin_bottom = 6
	status_panel.add_theme_stylebox_override("panel", sp_style)
	vbox.add_child(status_panel)

	var status_hbox := HBoxContainer.new()
	status_hbox.add_theme_constant_override("separation", 10)
	status_panel.add_child(status_hbox)

	for aid in ["Ally-1", "Ally-2", "Ally-3"]:
		var lbl := Label.new()
		lbl.text = "%s: 100 HP" % aid
		lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		lbl.add_theme_font_size_override("font_size", 10)
		lbl.add_theme_color_override("font_color", Color(0.7, 0.95, 1.0))
		status_hbox.add_child(lbl)
		ally_status_labels[aid] = lbl

	# --- Target Selector ---
	var target_row := HBoxContainer.new()
	target_row.add_theme_constant_override("separation", 6)
	vbox.add_child(target_row)

	var t_lbl := Label.new()
	t_lbl.text = "Target:"
	t_lbl.add_theme_font_size_override("font_size", 11)
	target_row.add_child(t_lbl)

	for t_name in ["All", "Ally-1", "Ally-2", "Ally-3"]:
		var b := Button.new()
		b.text = t_name
		b.toggle_mode = true
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		b.custom_minimum_size = Vector2(0, 28)
		b.add_theme_font_size_override("font_size", 11)
		_style_target_button(b, false)
		b.pressed.connect(func(): _select_target(t_name))
		target_row.add_child(b)
		target_buttons[t_name] = b

	# --- 3 Quick Demo Presets ---
	var preset_row := HBoxContainer.new()
	preset_row.add_theme_constant_override("separation", 6)
	vbox.add_child(preset_row)

	var p_lbl := Label.new()
	p_lbl.text = "Preset:"
	p_lbl.add_theme_font_size_override("font_size", 10)
	p_lbl.add_theme_color_override("font_color", Color(0.8, 0.85, 0.9))
	preset_row.add_child(p_lbl)

	var presets := [
		{"label": "1. Bagi 3 Sektor (All)", "target": "All", "text": "Amankan jalur barat & timur, hindari jembatan tengah saat bahaya, dan amankan shard."},
		{"label": "2. Cegat Timur Aman", "target": "Ally-2", "text": "Cegat kurir pembawa kristal di jalur timur, kalau jembatan erupsi mundur dulu."},
		{"label": "3. Jaga Shard Selatan", "target": "Ally-3", "text": "Patroli di sekitar Sanguine Well dan amankan shard rusak yang jatuh."}
	]
	for p in presets:
		var pb := Button.new()
		pb.text = p["label"]
		pb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		pb.custom_minimum_size = Vector2(0, 24)
		pb.add_theme_font_size_override("font_size", 10)
		_style_button(pb, Color(0.14, 0.17, 0.28, 0.95), Color(0.42, 0.52, 0.85, 0.85), Color(0.22, 0.27, 0.44, 1.0), Color(0.88, 0.93, 1.0))
		pb.pressed.connect(func():
			_select_target(p["target"])
			note_input.text = p["text"]
		)
		preset_row.add_child(pb)

	# --- Natural Language Input ---
	note_input = TextEdit.new()
	note_input.custom_minimum_size = Vector2(520, 62)
	note_input.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
	note_input.placeholder_text = "Tulis catatan bahasa alami untuk Ally (misal: 'Cegat kurir di jalur timur, hindari jembatan tengah saat bahaya')..."
	var ni_sb := StyleBoxFlat.new()
	ni_sb.bg_color = Color(0.05, 0.07, 0.11, 0.98)
	ni_sb.border_color = Color(0.28, 0.55, 0.72, 0.85)
	ni_sb.set_border_width_all(1)
	ni_sb.set_corner_radius_all(5)
	ni_sb.set_content_margin_all(8)
	note_input.add_theme_stylebox_override("normal", ni_sb)
	vbox.add_child(note_input)

	# --- Cooldown & Error Alert & Action Buttons ---
	cooldown_label = Label.new()
	cooldown_label.text = "Siap menerima perintah (Cooldown: 15s per agen saat live)."
	cooldown_label.add_theme_font_size_override("font_size", 10)
	cooldown_label.add_theme_color_override("font_color", Color(0.4, 1.0, 0.65))
	vbox.add_child(cooldown_label)

	error_alert_panel = PanelContainer.new()
	error_alert_panel.visible = false
	var ea_sb := StyleBoxFlat.new()
	ea_sb.bg_color = Color(0.28, 0.07, 0.09, 0.96)
	ea_sb.border_color = Color(1.0, 0.36, 0.36, 0.95)
	ea_sb.set_border_width_all(1)
	ea_sb.set_corner_radius_all(5)
	ea_sb.content_margin_left = 8
	ea_sb.content_margin_right = 8
	ea_sb.content_margin_top = 6
	ea_sb.content_margin_bottom = 6
	error_alert_panel.add_theme_stylebox_override("panel", ea_sb)
	vbox.add_child(error_alert_panel)

	error_alert_label = Label.new()
	error_alert_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	error_alert_label.add_theme_font_size_override("font_size", 10)
	error_alert_label.add_theme_color_override("font_color", Color(1.0, 0.72, 0.72))
	error_alert_panel.add_child(error_alert_label)

	var btn_row := HBoxContainer.new()
	btn_row.add_theme_constant_override("separation", 8)
	vbox.add_child(btn_row)

	btn_send = Button.new()
	btn_send.text = "Kirim Catatan ke LLM"
	btn_send.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	btn_send.custom_minimum_size = Vector2(0, 32)
	btn_send.add_theme_font_size_override("font_size", 12)
	_style_button(btn_send, Color(0.06, 0.44, 0.32, 0.98), Color(0.25, 0.95, 0.65, 1.0), Color(0.10, 0.56, 0.40, 1.0), Color(0.95, 1.0, 0.98))
	btn_send.pressed.connect(_on_send_pressed)
	btn_row.add_child(btn_send)

	btn_close_or_skip = Button.new()
	btn_close_or_skip.text = "Tutup [ESC]"
	btn_close_or_skip.custom_minimum_size = Vector2(150, 32)
	btn_close_or_skip.add_theme_font_size_override("font_size", 11)
	_style_button(btn_close_or_skip, Color(0.28, 0.13, 0.16, 0.95), Color(0.80, 0.38, 0.42, 0.90), Color(0.40, 0.18, 0.22, 1.0), Color(1.0, 0.90, 0.92))
	btn_close_or_skip.pressed.connect(close_panel)
	btn_row.add_child(btn_close_or_skip)

func _style_button(
	btn: Button,
	bg_col: Color,
	border_col: Color,
	hover_col: Color,
	font_col: Color = Color(0.95, 0.97, 1.0)
) -> void:
	var n_sb := StyleBoxFlat.new()
	n_sb.bg_color = bg_col
	n_sb.border_color = border_col
	n_sb.set_border_width_all(1)
	n_sb.set_corner_radius_all(5)
	n_sb.set_content_margin_all(5)
	btn.add_theme_stylebox_override("normal", n_sb)

	var h_sb := n_sb.duplicate()
	h_sb.bg_color = hover_col
	h_sb.border_color = border_col.lightened(0.2)
	btn.add_theme_stylebox_override("hover", h_sb)

	var p_sb := n_sb.duplicate()
	p_sb.bg_color = bg_col.darkened(0.15)
	btn.add_theme_stylebox_override("pressed", p_sb)

	var d_sb := n_sb.duplicate()
	d_sb.bg_color = Color(0.16, 0.18, 0.22, 0.75)
	d_sb.border_color = Color(0.30, 0.34, 0.40, 0.5)
	btn.add_theme_stylebox_override("disabled", d_sb)

	btn.add_theme_color_override("font_color", font_col)
	btn.add_theme_color_override("font_hover_color", Color(1.0, 1.0, 1.0))
	btn.add_theme_color_override("font_disabled_color", Color(0.55, 0.60, 0.68))

func _style_target_button(btn: Button, is_selected: bool) -> void:
	var sb := StyleBoxFlat.new()
	sb.set_corner_radius_all(5)
	sb.set_content_margin_all(5)
	if is_selected:
		sb.bg_color = Color(0.08, 0.42, 0.58, 1.0)
		sb.border_color = Color(0.35, 0.95, 1.0, 1.0)
		sb.set_border_width_all(2)
		btn.add_theme_color_override("font_color", Color(1.0, 1.0, 1.0))
		btn.add_theme_color_override("font_pressed_color", Color(1.0, 1.0, 1.0))
	else:
		sb.bg_color = Color(0.12, 0.16, 0.24, 0.95)
		sb.border_color = Color(0.32, 0.42, 0.58, 0.80)
		sb.set_border_width_all(1)
		btn.add_theme_color_override("font_color", Color(0.75, 0.84, 0.94))
		btn.add_theme_color_override("font_pressed_color", Color(1.0, 1.0, 1.0))

	btn.add_theme_stylebox_override("normal", sb)
	btn.add_theme_stylebox_override("pressed", sb)
	var h_sb := sb.duplicate()
	h_sb.bg_color = Color(0.18, 0.30, 0.44, 0.98) if not is_selected else Color(0.12, 0.50, 0.68, 1.0)
	btn.add_theme_stylebox_override("hover", h_sb)

func _select_target(t_name: String) -> void:
	selected_target = t_name
	_refresh_target_buttons()

func _refresh_target_buttons() -> void:
	for k in target_buttons.keys():
		var b: Button = target_buttons[k]
		var active: bool = (str(k) == selected_target)
		b.button_pressed = active
		_style_target_button(b, active)

func _refresh_ally_status_strip() -> void:
	for a in allies_ref:
		if not is_instance_valid(a) or not (a is AllyAgent):
			continue
		var lbl: Label = ally_status_labels.get(a.agent_id)
		if lbl == null:
			continue
		if not a.is_deployed:
			lbl.text = "%s: BELUM SPAWN" % a.agent_id
			lbl.add_theme_color_override("font_color", Color(0.58, 0.68, 0.80))
		elif a.is_recovering:
			lbl.text = "%s: RECOVERING %ds" % [a.agent_id, ceili(maxf(0.0, a.respawn_timer))]
			lbl.add_theme_color_override("font_color", Color(1.0, 0.45, 0.35))
		else:
			var cd: float = float(agent_cooldowns.get(a.agent_id, 0.0))
			var cd_txt := " | CD:%ds" % ceili(cd) if cd > 0.0 else ""
			lbl.text = "%s: %d HP (%s)%s" % [a.agent_id, a.current_hp, a.current_action.substr(0, 8), cd_txt]
			lbl.add_theme_color_override("font_color", Color(0.55, 0.95, 1.0))

func _refresh_cooldown_and_send_btn() -> void:
	if llm_controller and llm_controller.is_busy:
		btn_send.disabled = true
		cooldown_label.text = "⏳ Menghubungi LLM Agent..."
		cooldown_label.add_theme_color_override("font_color", Color(1.0, 0.85, 0.3))
		return

	if is_initial_briefing:
		btn_send.disabled = false
		cooldown_label.text = "Briefing Awal: Tidak ada cooldown. Game otomatis berjalan setelah dikirim."
		cooldown_label.add_theme_color_override("font_color", Color(0.4, 1.0, 0.65))
		return

	var rem_cd := _get_target_cooldown(selected_target)
	if rem_cd > 0.0:
		btn_send.disabled = true
		cooldown_label.text = "⏳ Cooldown %s: %d detik tersisa (MAS & Memory berjalan otomatis)." % [selected_target, ceili(rem_cd)]
		cooldown_label.add_theme_color_override("font_color", Color(1.0, 0.55, 0.25))
	else:
		btn_send.disabled = false
		cooldown_label.text = "✓ %s siap menerima catatan baru (Auto-resume setelah dikirim)." % selected_target
		cooldown_label.add_theme_color_override("font_color", Color(0.4, 1.0, 0.65))

func _get_target_cooldown(target: String) -> float:
	if target == "All":
		var max_cd := 0.0
		for aid in agent_cooldowns.keys():
			max_cd = maxf(max_cd, float(agent_cooldowns[aid]))
		return max_cd
	return float(agent_cooldowns.get(target, 0.0))

func _on_send_pressed() -> void:
	if llm_controller == null:
		show_error_alert("GAGAL: LLMAgentController tidak ditemukan (null)!")
		return
	if llm_controller.is_busy:
		show_error_alert("GAGAL: Request LLM sebelumnya masih berjalan, tunggu sebentar.")
		return

	if error_alert_panel:
		error_alert_panel.visible = false

	var txt := note_input.text.strip_edges()
	if txt == "":
		show_error_alert("Perintah ditolak: Catatan tidak boleh kosong! Tulis instruksi taktis untuk Ally.")
		return

	_last_was_initial_briefing = is_initial_briefing
	if not is_initial_briefing:
		if selected_target == "All":
			for aid in agent_cooldowns.keys():
				agent_cooldowns[aid] = COMMAND_COOLDOWN_SEC
		else:
			agent_cooldowns[selected_target] = COMMAND_COOLDOWN_SEC

	command_submitted.emit(selected_target, txt)
	llm_controller.submit_player_note(selected_target, txt)

	close_panel()

func _on_llm_command_rejected(target: String, reason: String) -> void:
	# Refund cooldown so Player can immediately enter a valid command
	if target == "All":
		for aid in agent_cooldowns.keys():
			agent_cooldowns[aid] = 0.0
	elif agent_cooldowns.has(target):
		agent_cooldowns[target] = 0.0

	is_initial_briefing = _last_was_initial_briefing
	if is_initial_briefing:
		title_label.text = "✦ BRIEFING AWAL ALLY SQUAD (TAHAP 5) ✦"
		btn_send.text = "Spawn & Kirim Perintah"
		btn_close_or_skip.text = "Lewati (Belum Spawn)"
	else:
		title_label.text = "✦ LIVE RE-COMMAND (CATATAN TAKTIS ALLY) ✦"
		btn_send.text = "Kirim Catatan ke LLM"
		btn_close_or_skip.text = "Tutup [ESC]"

	visible = true
	move_to_front()
	pause_state_requested.emit(true)
	show_error_alert("PERINTAH DITOLAK (%s): %s\n(Ally tidak di-spawn / tugas tidak diubah — silakan perbaiki instruksi.)" % [target, reason])
	note_input.grab_focus()

func show_error_alert(msg: String) -> void:
	if error_alert_panel and error_alert_label:
		error_alert_label.text = "✖ " + msg
		error_alert_panel.visible = true
		call_deferred("_recenter_in_viewport")

func _on_save_api_pressed() -> void:
	if llm_controller:
		llm_controller.save_api_keys_to_user_cfg(gemini_input.text, groq_input.text)
	api_settings_box.visible = false
	call_deferred("_recenter_in_viewport")

func _on_connection_status_updated(mode_label_str: String, status_state: String, detail_text: String) -> void:
	_on_llm_mode_changed(mode_label_str)
	if not conn_banner_panel or not conn_banner_label:
		return

	var sb := StyleBoxFlat.new()
	sb.set_border_width_all(1)
	sb.set_corner_radius_all(5)
	sb.content_margin_left = 8
	sb.content_margin_right = 8
	sb.content_margin_top = 4
	sb.content_margin_bottom = 4

	match status_state:
		"CONNECTED":
			sb.bg_color = Color(0.06, 0.20, 0.14, 0.92)
			sb.border_color = Color(0.25, 0.92, 0.55, 0.85)
			conn_banner_label.text = "● TERHUBUNG: %s" % detail_text
			conn_banner_label.add_theme_color_override("font_color", Color(0.45, 1.0, 0.68))
		"CHECKING":
			sb.bg_color = Color(0.08, 0.16, 0.24, 0.92)
			sb.border_color = Color(0.35, 0.82, 1.0, 0.85)
			conn_banner_label.text = "⏳ CEK KONEKSI: %s" % detail_text
			conn_banner_label.add_theme_color_override("font_color", Color(0.55, 0.90, 1.0))
		"DISCONNECTED":
			sb.bg_color = Color(0.25, 0.08, 0.10, 0.95)
			sb.border_color = Color(1.0, 0.35, 0.35, 0.95)
			conn_banner_label.text = "✖ TIDAK TERSAMBUNG: %s" % detail_text
			conn_banner_label.add_theme_color_override("font_color", Color(1.0, 0.55, 0.55))
			if mode_badge:
				mode_badge.text = "TIDAK TERSAMBUNG"
				mode_badge.add_theme_color_override("font_color", Color(1.0, 0.40, 0.40))
		_:
			sb.bg_color = Color(0.20, 0.15, 0.06, 0.94)
			sb.border_color = Color(1.0, 0.72, 0.22, 0.90)
			conn_banner_label.text = "⚠ MODE OFFLINE: %s" % detail_text
			conn_banner_label.add_theme_color_override("font_color", Color(1.0, 0.82, 0.38))
			if mode_badge:
				mode_badge.text = "OFFLINE (NO KEY)"
				mode_badge.add_theme_color_override("font_color", Color(1.0, 0.75, 0.25))

	conn_banner_panel.add_theme_stylebox_override("panel", sb)

func _on_llm_mode_changed(mode_label_str: String) -> void:
	if not mode_badge:
		return
	mode_badge.text = mode_label_str
	var badge_col_idx := 2
	if mode_label_str == "LIVE GEMINI":
		mode_badge.add_theme_color_override("font_color", Color(0.35, 1.0, 0.55))
		badge_col_idx = 0
	elif mode_label_str == "LIVE GROQ":
		mode_badge.add_theme_color_override("font_color", Color(0.35, 0.90, 1.0))
		badge_col_idx = 1
	else:
		if llm_controller and llm_controller.connection_state == "DISCONNECTED":
			mode_badge.text = "TIDAK TERSAMBUNG"
			mode_badge.add_theme_color_override("font_color", Color(1.0, 0.40, 0.40))
		else:
			mode_badge.text = "OFFLINE (NO KEY)"
			mode_badge.add_theme_color_override("font_color", Color(1.0, 0.75, 0.25))
		badge_col_idx = 2

	if is_instance_valid(mode_icon_rect) and mode_icon_rect.texture is AtlasTexture:
		var atlas := mode_icon_rect.texture as AtlasTexture
		atlas.region = Rect2(badge_col_idx * 16, 0, 16, 16)

func _on_llm_command_completed(_target: String, _success: bool, _mode_used: String) -> void:
	_refresh_ally_status_strip()
