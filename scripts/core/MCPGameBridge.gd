class_name MCPGameBridge
extends Node

## MCPGameBridge.gd
## Model Context Protocol (MCP) internal JSON-RPC bridge for Tahap 5 (Modul 10).
## Exposes standardized Resources (arena://world_state, arena://message_board, arena://task_ledger),
## 5 Atomic Tools, and Pre-Action Verification Guardrails.

signal mcp_tool_executed(log_entry: Dictionary)
signal guardrail_blocked(agent_id: String, tool_name: String, reason: String)

const VALID_ZONES: Array[String] = [
	"bridge_mid",
	"detour_west",
	"detour_east",
	"altar_ignis",
	"altar_abyssal",
	"altar_sanguine",
	"guard_post",
	"sanctuary"
]

const VALID_TOOLS: Array[String] = [
	"move_to_zone",
	"intercept_courier",
	"patrol_and_scout",
	"collect_dropped_shards",
	"retreat_to_player"
]

const MAX_CALL_HISTORY: int = 30

# World References
var player: Node2D = null
var hazard_manager: StochasticHazardManager = null
var message_board: AgentMessageBoard = null
var allies_ref: Array = []
var minions_ref: Array = []
var dropped_shards_ref: Array = []

var mcp_call_history: Array[Dictionary] = []

## Menghubungkan MCP Bridge dengan referensi Player, Hazard, Message Board, Ally, Minion, dan Shard.
func initialize(
	p: Node2D,
	hm: StochasticHazardManager,
	mb: AgentMessageBoard,
	allies: Array,
	minions: Array,
	shards: Array
) -> void:
	player = p
	hazard_manager = hm
	message_board = mb
	allies_ref = allies
	minions_ref = minions
	dropped_shards_ref = shards
	mcp_call_history.clear()

# -------------------------------------------------------------
# MCP: resources/list & resources/read
# -------------------------------------------------------------
## Mengembalikan daftar 3 MCP Resources (sensor baca-saja) yang tersedia untuk LLM.
func resources_list() -> Array[Dictionary]:
	return [
		{
			"uri": "arena://world_state",
			"name": "Overworld Tactical State",
			"mimeType": "application/json",
			"description": "Posisi Player, status HP/zona 3 Ally, fase bahaya bridge_mid (W), Minion pembawa shard, dan DroppedShard."
		},
		{
			"uri": "arena://message_board",
			"name": "MAS Message Board",
			"mimeType": "application/json",
			"description": "10 pesan terbaru antar-Ally (peringatan bahaya, klaim, handoff)."
		},
		{
			"uri": "arena://task_ledger",
			"name": "MAS Task Ledger",
			"mimeType": "application/json",
			"description": "Daftar klaim tugas aktif untuk mencegah redundansi antar-Ally."
		}
	]

## Membaca isi MCP Resource tertentu berdasarkan URI (world_state, message_board, atau task_ledger).
func resources_read(uri: String) -> Dictionary:
	match uri:
		"arena://world_state":
			return _build_world_state_resource()
		"arena://message_board":
			var msgs: Array = message_board.get_recent_messages(10) if message_board else []
			return {"uri": uri, "messages": msgs}
		"arena://task_ledger":
			var ledger: Dictionary = message_board.get_task_ledger_snapshot() if message_board else {}
			return {"uri": uri, "task_ledger": ledger}
		_:
			return {"error": "Unknown MCP resource URI: %s" % uri}

## Menyusun snapshot kondisi arena saat ini (posisi Player, status W jembatan, Ally, Minion, Shard) sebagai sensor.
func _build_world_state_resource() -> Dictionary:
	var p_pos := Vector2i.ZERO
	if is_instance_valid(player) and ("grid_pos" in player):
		p_pos = player.grid_pos

	var hazard_phase_name := "DORMANT"
	var w_signal := 0
	if hazard_manager:
		match hazard_manager.current_phase:
			StochasticHazardManager.HazardPhase.WARNING:
				hazard_phase_name = "WARNING"
				w_signal = 1
			StochasticHazardManager.HazardPhase.ERUPTION:
				hazard_phase_name = "ERUPTION"
				w_signal = 1
			_:
				hazard_phase_name = "DORMANT"
				w_signal = 1 if hazard_manager.is_hazard_signal_active() else 0

	var allies_state: Array[Dictionary] = []
	for a in allies_ref:
		if is_instance_valid(a):
			allies_state.append({
				"id": a.agent_id,
				"role": a.agent_role,
				"deployed": a.is_deployed,
				"hp": a.current_hp,
				"recovering": a.is_recovering,
				"respawn_left": snappedf(a.respawn_timer, 0.1),
				"pos": [a.grid_pos.x, a.grid_pos.y],
				"action": a.current_action,
				"zone": a.current_target_zone
			})

	var carriers_state: Array[Dictionary] = []
	for m in minions_ref:
		if is_instance_valid(m) and ("is_defeated" in m) and not m.is_defeated:
			if "is_carrier" in m and m.is_carrier:
				carriers_state.append({
					"id": m.name,
					"pos": [m.grid_pos.x, m.grid_pos.y],
					"carrying": m.carried_element if "carried_element" in m else ""
				})

	var shards_state: Array[Dictionary] = []
	for s in dropped_shards_ref:
		if is_instance_valid(s) and not s.is_collected:
			shards_state.append({
				"pos": [s.grid_pos.x, s.grid_pos.y],
				"element": s.element_type
			})

	return {
		"uri": "arena://world_state",
		"player_pos": [p_pos.x, p_pos.y],
		"bridge_mid_hazard": {
			"phase": hazard_phase_name,
			"W": w_signal
		},
		"allies": allies_state,
		"minions": carriers_state,
		"dropped_shards": shards_state
	}

# -------------------------------------------------------------
# MCP: tools/list
# -------------------------------------------------------------
## Mengembalikan daftar 5 MCP Tools legal yang boleh dipilih oleh LLM (Anti-OP).
func tools_list() -> Array[Dictionary]:
	return [
		{
			"name": "move_to_zone",
			"description": "Gerakkan Ally ke salah satu zona aman/taktis di Overworld.",
			"parameters": {"zone_name": VALID_ZONES}
		},
		{
			"name": "intercept_courier",
			"description": "Menuju zona target (jika diberikan) lalu mengejar dan mencegat Minion kurir musuh terdekat di sektor tersebut (menjatuhkan shard rusak, Ally -25 HP).",
			"parameters": {"zone_name": VALID_ZONES, "target_filter": ["nearest", "avoid_bridge_when_warning", "carrying_only"]}
		},
		{
			"name": "patrol_and_scout",
			"description": "Patroli di zona target dan laporkan bahaya W=1 atau posisi Minion ke Message Board.",
			"parameters": {"zone_name": VALID_ZONES}
		},
		{
			"name": "collect_dropped_shards",
			"description": "Amankan shard rusak yang jatuh di tanah (+10 EXP Player, +15 HP Ally).",
			"parameters": {}
		},
		{
			"name": "retreat_to_player",
			"description": "Mundur ke posisi aman di Sanctuary/dekat Player (disarankan saat HP <= 25).",
			"parameters": {}
		}
	]

# -------------------------------------------------------------
# MCP: tools/call + Pre-Action Verification (Guardrails)
# -------------------------------------------------------------
## Memvalidasi perintah tool lewat Guardrails lalu mengeksekusinya pada AllyAgent yang dituju.
func tools_call(agent_id: String, tool_name: String, args: Dictionary, note_text: String = "") -> Dictionary:
	# 1. Validate Agent exists
	var ally: AllyAgent = _find_ally(agent_id)
	if ally == null:
		return _record_and_fail(agent_id, tool_name, args, "Agent '%s' tidak ditemukan." % agent_id)

	if ally.is_recovering:
		return _record_and_fail(agent_id, tool_name, args, "Agent '%s' sedang Recovering (%.0fs tersisa)." % [agent_id, ally.respawn_timer])

	# 2. Guardrail: Tool whitelist check (Anti-OP / Anti-Hallucination)
	if not VALID_TOOLS.has(tool_name):
		var err := "Tool '%s' ilegal! Ally hanya boleh memakai: %s (DILARANG menyerang Guard/Demon)." % [tool_name, ", ".join(VALID_TOOLS)]
		guardrail_blocked.emit(agent_id, tool_name, err)
		return _record_and_fail(agent_id, tool_name, args, err)

	# 3. Guardrail: Validate parameters for zone-based tools
	if tool_name in ["move_to_zone", "patrol_and_scout"]:
		var z := str(args.get("zone_name", ""))
		if not VALID_ZONES.has(z):
			var err := "Parameter zone_name '%s' tidak valid! Pilihan sah: %s." % [z, ", ".join(VALID_ZONES)]
			guardrail_blocked.emit(agent_id, tool_name, err)
			return _record_and_fail(agent_id, tool_name, args, err)
	elif tool_name == "intercept_courier" and args.has("zone_name") and str(args.get("zone_name", "")) != "":
		var iz := str(args.get("zone_name", ""))
		if not VALID_ZONES.has(iz):
			var err := "Parameter zone_name '%s' tidak valid untuk intercept_courier! Pilihan sah: %s." % [iz, ", ".join(VALID_ZONES)]
			guardrail_blocked.emit(agent_id, tool_name, err)
			return _record_and_fail(agent_id, tool_name, args, err)

	# 4. Execute validated command on AllyAgent
	ally.apply_mcp_command(tool_name, args, note_text)

	var ok_entry := {
		"status": "OK",
		"agent_id": agent_id,
		"tool": tool_name,
		"args": args.duplicate(true),
		"message": "Executed %s(%s)" % [tool_name, JSON.stringify(args)]
	}
	_push_history(ok_entry)
	mcp_tool_executed.emit(ok_entry)
	return ok_entry

## Mencatat log kegagalan/pemblokiran Guardrail (BLOCKED) dan mengembalikan detail error-nya.
func _record_and_fail(agent_id: String, tool_name: String, args: Dictionary, reason: String) -> Dictionary:
	var fail_entry := {
		"status": "BLOCKED",
		"agent_id": agent_id,
		"tool": tool_name,
		"args": args.duplicate(true),
		"error": reason
	}
	_push_history(fail_entry)
	mcp_tool_executed.emit(fail_entry)
	return fail_entry

## Menyimpan riwayat pemanggilan MCP Tool ke mcp_call_history (maks MAX_CALL_HISTORY).
func _push_history(entry: Dictionary) -> void:
	mcp_call_history.append(entry)
	if mcp_call_history.size() > MAX_CALL_HISTORY:
		mcp_call_history.pop_front()

## Mencari instance AllyAgent di dalam daftar allies_ref berdasarkan agent_id.
func _find_ally(agent_id: String) -> AllyAgent:
	for a in allies_ref:
		if is_instance_valid(a) and a is AllyAgent and a.agent_id == agent_id:
			return a
	return null
