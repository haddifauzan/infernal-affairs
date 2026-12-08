class_name MASDebugHUD
extends PanelContainer

## MASDebugHUD.gd
## Academic Transparency & Debug Panel for Tahap 5 (Toggle with [N]).
## Displays 4 live views:
##   1. CoT Reasoning (Chain-of-Thought + Self-Critique + Mode)
##   2. MCP Tool Calls (tools/call + Guardrail BLOCKED/OK logs)
##   3. Memory & Reflection (Short-Term & Episodic Reflections per Ally)
##   4. Task Ledger & Message Board (Coordination claims & live messages)
## Includes live toggle [MAS Coordination: ON/OFF] for Tahap 4 vs Tahap 5 demo.

var message_board: AgentMessageBoard = null
var mcp_bridge: MCPGameBridge = null
var llm_controller: LLMAgentController = null

var current_tab: String = "cot"
var _refresh_timer: float = 0.0

var title_label: Label
var metrics_label: Label
var btn_mas_toggle: Button
var tab_buttons: Dictionary = {}
var content_rtl: RichTextLabel

func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	custom_minimum_size = Vector2(560, 410)
	_setup_styles()
	_build_ui()

func initialize(mb: AgentMessageBoard, bridge: MCPGameBridge, ctrl: LLMAgentController) -> void:
	message_board = mb
	mcp_bridge = bridge
	llm_controller = ctrl
	refresh_display()

func _process(delta: float) -> void:
	if not visible:
		return
	_refresh_timer += delta
	if _refresh_timer >= 0.4:
		_refresh_timer = 0.0
		refresh_display()

func _setup_styles() -> void:
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.06, 0.08, 0.12, 0.94)
	sb.border_width_left = 2
	sb.border_width_top = 2
	sb.border_width_right = 2
	sb.border_width_bottom = 2
	sb.border_color = Color(0.35, 0.90, 1.0, 0.85)
	sb.corner_radius_top_left = 8
	sb.corner_radius_top_right = 8
	sb.corner_radius_bottom_left = 8
	sb.corner_radius_bottom_right = 8
	sb.content_margin_left = 12
	sb.content_margin_top = 10
	sb.content_margin_right = 12
	sb.content_margin_bottom = 10
	add_theme_stylebox_override("panel", sb)

func _build_ui() -> void:
	var vbox := VBoxContainer.new()
	vbox.add_theme_constant_override("separation", 8)
	add_child(vbox)

	# --- Header ---
	var header := HBoxContainer.new()
	header.add_theme_constant_override("separation", 6)
	vbox.add_child(header)

	title_label = Label.new()
	title_label.text = "✦ TAHAP 5: MAS, MCP & LLM DEBUG HUD [N] ✦"
	title_label.add_theme_color_override("font_color", Color(0.35, 0.92, 1.0))
	title_label.add_theme_font_size_override("font_size", 12)
	title_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	header.add_child(title_label)

	btn_mas_toggle = Button.new()
	btn_mas_toggle.text = "MAS Coordination: ON"
	btn_mas_toggle.add_theme_font_size_override("font_size", 10)
	btn_mas_toggle.pressed.connect(_on_toggle_mas_pressed)
	header.add_child(btn_mas_toggle)

	var btn_close := Button.new()
	btn_close.text = " [X] "
	btn_close.flat = true
	btn_close.pressed.connect(func(): visible = false)
	header.add_child(btn_close)

	# --- Metrics Bar ---
	metrics_label = Label.new()
	metrics_label.text = "Msgs: 0 | Conflicts Avoided: 0 | Handoffs: 0 | Shards Secured: 0"
	metrics_label.add_theme_font_size_override("font_size", 10)
	metrics_label.add_theme_color_override("font_color", Color(0.75, 0.95, 0.80))
	vbox.add_child(metrics_label)

	# --- Tabs ---
	var tab_row := HBoxContainer.new()
	tab_row.add_theme_constant_override("separation", 6)
	vbox.add_child(tab_row)

	var tabs := [
		{"id": "cot", "label": "CoT Reasoning"},
		{"id": "mcp", "label": "MCP Tool Calls"},
		{"id": "memory", "label": "Memory & Reflection"},
		{"id": "board", "label": "Ledger & Board"}
	]
	for t in tabs:
		var tb := Button.new()
		tb.text = t["label"]
		tb.toggle_mode = true
		tb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		tb.add_theme_font_size_override("font_size", 10)
		tb.pressed.connect(func():
			current_tab = t["id"]
			_refresh_tab_buttons()
			refresh_display()
		)
		tab_row.add_child(tb)
		tab_buttons[t["id"]] = tb
	_refresh_tab_buttons()

	# --- Content RichTextLabel ---
	content_rtl = RichTextLabel.new()
	content_rtl.bbcode_enabled = true
	content_rtl.custom_minimum_size = Vector2(530, 290)
	content_rtl.scroll_following = true
	content_rtl.add_theme_font_size_override("normal_font_size", 11)
	vbox.add_child(content_rtl)

func _refresh_tab_buttons() -> void:
	for k in tab_buttons.keys():
		var b: Button = tab_buttons[k]
		b.button_pressed = (k == current_tab)

func _on_toggle_mas_pressed() -> void:
	if not message_board:
		return
	var next_state := not message_board.mas_coordination_enabled
	message_board.set_coordination_enabled(next_state)
	refresh_display()

func refresh_display() -> void:
	if message_board:
		var m := message_board.get_metrics_snapshot()
		var enabled: bool = bool(m.get("mas_enabled", true))
		btn_mas_toggle.text = "MAS Coordination: ON" if enabled else "MAS Coordination: OFF"
		btn_mas_toggle.add_theme_color_override("font_color", Color(0.35, 1.0, 0.55) if enabled else Color(1.0, 0.45, 0.35))
		metrics_label.text = "Msgs: %d | Conflicts Avoided: %d | Handoffs: %d | Intercepts: %d | Shards Secured: %d" % [
			int(m.get("total_messages", 0)),
			int(m.get("conflicts_avoided", 0)),
			int(m.get("handoffs", 0)),
			int(m.get("intercepts", 0)),
			int(m.get("shards_secured", 0))
		]

	match current_tab:
		"cot":
			_render_cot_tab()
		"mcp":
			_render_mcp_tab()
		"memory":
			_render_memory_tab()
		"board":
			_render_board_tab()

func _render_cot_tab() -> void:
	if not llm_controller or llm_controller.cot_history.is_empty():
		content_rtl.text = "[color=#9ca3af]Belum ada log Chain-of-Thought. Kirim catatan lewat Command HUD [T] untuk melihat penalaran agen.[/color]"
		return

	var lines: Array[String] = []
	var start_idx := maxi(0, llm_controller.cot_history.size() - 6)
	for i in range(llm_controller.cot_history.size() - 1, start_idx - 1, -1):
		var c: Dictionary = llm_controller.cot_history[i]
		var st_col := "#4ade80" if str(c.get("status", "")) == "OK" else "#f87171"
		lines.append("[color=#38bdf8][b]%s[/b][/color] [color=#facc15](%s)[/color] -> [color=%s]%s (%s)[/color]" % [
			str(c.get("agent_id", "")),
			str(c.get("mode", "")),
			st_col,
			str(c.get("mcp_tool", "")),
			str(c.get("status", ""))
		])
		lines.append("[color=#cbd5e1]Note: \"%s\"[/color]" % str(c.get("note", "")))
		for step in c.get("reasoning_steps", []):
			lines.append("  • %s" % str(step))
		if str(c.get("error", "")) != "":
			lines.append("[color=#f87171]  ⚠ Guardrail: %s[/color]" % str(c["error"]))
		lines.append("")
	content_rtl.text = "\n".join(lines)

func _render_mcp_tab() -> void:
	if not mcp_bridge or mcp_bridge.mcp_call_history.is_empty():
		content_rtl.text = "[color=#9ca3af]Belum ada pemanggilan MCP tools/call.[/color]"
		return

	var lines: Array[String] = []
	for i in range(mcp_bridge.mcp_call_history.size() - 1, -1, -1):
		var entry: Dictionary = mcp_bridge.mcp_call_history[i]
		var is_ok := str(entry.get("status", "")) == "OK"
		var col := "#4ade80" if is_ok else "#f87171"
		lines.append("[color=%s][%s][/color] [b]%s[/b] -> %s(%s)" % [
			col,
			str(entry.get("status", "")),
			str(entry.get("agent_id", "")),
			str(entry.get("tool", "")),
			JSON.stringify(entry.get("args", {}))
		])
		if not is_ok:
			lines.append("   [color=#fca5a5]Reason: %s[/color]" % str(entry.get("error", "")))
	content_rtl.text = "\n".join(lines)

func _render_memory_tab() -> void:
	if not llm_controller:
		content_rtl.text = "[color=#9ca3af]Memory controller belum diinisialisasi.[/color]"
		return

	var lines: Array[String] = []
	for aid in ["Ally-1", "Ally-2", "Ally-3"]:
		lines.append("[color=#38bdf8][b]=== %s ===[/b][/color]" % aid)
		var ep: Array = llm_controller.memory.get_episodic_list(aid)
		if ep.is_empty():
			lines.append("  [color=#9ca3af]Belum ada Episodic Reflection.[/color]")
		else:
			for e in ep:
				lines.append("  [%s] %s" % [str(e.get("time", "")), str(e.get("event", ""))])
				if str(e.get("reflection", "")) != "":
					lines.append("    [color=#facc15]↳ %s[/color]" % str(e.get("reflection", "")))
		var st: Array = llm_controller.memory.get_short_term(aid)
		if not st.is_empty():
			lines.append("  [color=#cbd5e1]Short-Term (%d): %s[/color]" % [st.size(), str(st[st.size() - 1])])
		lines.append("")
	content_rtl.text = "\n".join(lines)

func _render_board_tab() -> void:
	if not message_board:
		content_rtl.text = "[color=#9ca3af]Message Board belum tersedia.[/color]"
		return

	var lines: Array[String] = []
	lines.append("[color=#facc15][b]--- ACTIVE TASK LEDGER ---[/b][/color]")
	var ledger := message_board.get_task_ledger_snapshot()
	if ledger.is_empty():
		lines.append("  [color=#9ca3af](Kosong)[/color]")
	else:
		for tid in ledger.keys():
			var item: Dictionary = ledger[tid]
			lines.append("  • [b]%s[/b] diklaim oleh [color=#38bdf8]%s[/color] (%s)" % [
				str(tid), str(item.get("agent_id", "")), str(item.get("task_type", ""))
			])

	lines.append("")
	lines.append("[color=#38bdf8][b]--- LIVE MESSAGE BOARD (Terbaru) ---[/b][/color]")
	var msgs := message_board.get_recent_messages(15)
	if msgs.is_empty():
		lines.append("  [color=#9ca3af](Belum ada pesan)[/color]")
	else:
		for i in range(msgs.size() - 1, -1, -1):
			var m: Dictionary = msgs[i]
			var t_lbl := str(m.get("type_label", "INFO"))
			var col := "#94a3b8"
			if t_lbl == "WARN": col = "#f87171"
			elif t_lbl == "HANDOFF": col = "#facc15"
			elif t_lbl == "CLAIM": col = "#38bdf8"
			elif t_lbl == "REPORT": col = "#4ade80"
			lines.append("[%s] [color=%s][%s][/color] [b]%s[/b]: %s" % [
				str(m.get("time_str", "")), col, t_lbl, str(m.get("sender", "")), str(m.get("text", ""))
			])
	content_rtl.text = "\n".join(lines)
