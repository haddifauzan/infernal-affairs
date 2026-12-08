class_name AgentMessageBoard
extends Node

## AgentMessageBoard.gd
## Shared Memory, Message Board (MetaGPT pattern), & Task Ledger for Tahap 5 Multi-Agent System.
## Coordinates Ally-1, Ally-2, and Ally-3 to prevent redundant targeting,
## share early hazard warnings (W=1 / ERUPTION), and execute shard handoffs.

signal message_posted(entry: Dictionary)
signal task_claimed(agent_id: String, target_id: String, task_type: String)
signal task_released(agent_id: String, target_id: String)
signal coordination_mode_changed(enabled: bool)

enum MsgType {
	INFO = 0,
	WARN = 1,
	CLAIM = 2,
	HANDOFF = 3,
	REPORT = 4
}

# --- Shared Message Board ---
const MAX_MESSAGES: int = 40
var messages: Array[Dictionary] = []

# --- Task Ledger: { target_id: { "agent_id": String, "task_type": String, "timestamp": float } } ---
var task_ledger: Dictionary = {}

# --- Shared Hazard Blackboard ---
var bridge_mid_danger: bool = false
var bridge_mid_reporter: String = ""
var last_danger_report_time: float = -999.0

# --- MAS Coordination Toggle (For Tahap 4/Unorganized vs Tahap 5/Coordinated Demo) ---
var mas_coordination_enabled: bool = true

# --- MAS Metrics for MASDebugHUD ---
var total_messages_posted: int = 0
var conflicts_avoided: int = 0
var handoffs_completed: int = 0
var total_intercepts: int = 0
var total_shards_secured: int = 0

var _elapsed_time: float = 0.0

func _process(delta: float) -> void:
	_elapsed_time += delta

func reset_board() -> void:
	messages.clear()
	task_ledger.clear()
	bridge_mid_danger = false
	bridge_mid_reporter = ""
	last_danger_report_time = -999.0
	total_messages_posted = 0
	conflicts_avoided = 0
	handoffs_completed = 0
	total_intercepts = 0
	total_shards_secured = 0
	_elapsed_time = 0.0

func set_coordination_enabled(enabled: bool) -> void:
	if mas_coordination_enabled == enabled:
		return
	mas_coordination_enabled = enabled
	var mode_str := "ON (Coordinated)" if enabled else "OFF (Unorganized)"
	post_message("SYSTEM", "MAS Coordination set to %s" % mode_str, MsgType.INFO)
	coordination_mode_changed.emit(enabled)

func post_message(sender: String, text: String, msg_type: int = MsgType.INFO, metadata: Dictionary = {}) -> void:
	var entry := {
		"id": total_messages_posted + 1,
		"time": _elapsed_time,
		"time_str": _format_time(_elapsed_time),
		"sender": sender,
		"type": msg_type,
		"type_label": _msg_type_label(msg_type),
		"text": text,
		"metadata": metadata
	}
	messages.append(entry)
	total_messages_posted += 1

	if messages.size() > MAX_MESSAGES:
		messages.pop_front()

	# Auto-update shared hazard blackboard on WARN messages
	if msg_type == MsgType.WARN and text.to_lower().find("bridge") != -1:
		bridge_mid_danger = true
		bridge_mid_reporter = sender
		last_danger_report_time = _elapsed_time

	message_posted.emit(entry)

func get_recent_messages(limit: int = 10) -> Array[Dictionary]:
	if messages.is_empty():
		return []
	var start_idx: int = maxi(0, messages.size() - limit)
	var recent: Array[Dictionary] = []
	for i in range(start_idx, messages.size()):
		recent.append(messages[i])
	return recent

func clear_bridge_danger(reporter: String = "SYSTEM") -> void:
	if bridge_mid_danger:
		bridge_mid_danger = false
		post_message(reporter, "Jembatan tengah (bridge_mid) kembali aman.", MsgType.INFO)

# -------------------------------------------------------------
# TASK LEDGER (Anti-Redundansi & Role Division)
# -------------------------------------------------------------
func claim_task(agent_id: String, target_id: String, task_type: String) -> bool:
	if target_id == "":
		return false

	# When MAS Coordination is OFF, agents ignore existing claims (demonstrates overlap/conflict!)
	if not mas_coordination_enabled:
		task_ledger[target_id] = {
			"agent_id": agent_id,
			"task_type": task_type,
			"timestamp": _elapsed_time
		}
		task_claimed.emit(agent_id, target_id, task_type)
		return true

	if task_ledger.has(target_id):
		var existing: Dictionary = task_ledger[target_id]
		var owner: String = str(existing.get("agent_id", ""))
		if owner != "" and owner != agent_id:
			conflicts_avoided += 1
			return false

	# Release any previous claim by this agent on other targets of the same type
	release_agent_tasks(agent_id, task_type)

	task_ledger[target_id] = {
		"agent_id": agent_id,
		"task_type": task_type,
		"timestamp": _elapsed_time
	}
	task_claimed.emit(agent_id, target_id, task_type)
	post_message(agent_id, "[CLAIM] Mengambil tugas %s -> %s" % [task_type, target_id], MsgType.CLAIM, {
		"target_id": target_id,
		"task_type": task_type
	})
	return true

func release_task(agent_id: String, target_id: String) -> void:
	if not task_ledger.has(target_id):
		return
	var owner: String = str(task_ledger[target_id].get("agent_id", ""))
	if owner == agent_id or agent_id == "SYSTEM":
		task_ledger.erase(target_id)
		task_released.emit(agent_id, target_id)

func release_agent_tasks(agent_id: String, task_type_filter: String = "") -> void:
	var to_remove: Array[String] = []
	for tid in task_ledger.keys():
		var entry: Dictionary = task_ledger[tid]
		if str(entry.get("agent_id", "")) == agent_id:
			if task_type_filter == "" or str(entry.get("task_type", "")) == task_type_filter:
				to_remove.append(tid)
	for tid in to_remove:
		task_ledger.erase(tid)
		task_released.emit(agent_id, tid)

func is_target_claimed_by_other(agent_id: String, target_id: String) -> bool:
	if not mas_coordination_enabled:
		return false
	if not task_ledger.has(target_id):
		return false
	var owner: String = str(task_ledger[target_id].get("agent_id", ""))
	return owner != "" and owner != agent_id

func get_task_ledger_snapshot() -> Dictionary:
	return task_ledger.duplicate(true)

func notify_handoff_shard(sender_id: String, shard_pos: Vector2i, elem: String) -> void:
	handoffs_completed += 1
	total_intercepts += 1
	post_message(
		sender_id,
		"[HANDOFF] Minion dicegat! Shard %s pecah di (%d, %d), butuh diamankan!" % [elem, shard_pos.x, shard_pos.y],
		MsgType.HANDOFF,
		{"pos": shard_pos, "element": elem}
	)

func notify_shard_secured(collector_id: String, elem: String) -> void:
	total_shards_secured += 1
	post_message(
		collector_id,
		"Shard %s rusak berhasil diamankan (+10 EXP Player, +15 HP %s)." % [elem, collector_id],
		MsgType.REPORT
	)

func get_metrics_snapshot() -> Dictionary:
	return {
		"mas_enabled": mas_coordination_enabled,
		"total_messages": total_messages_posted,
		"conflicts_avoided": conflicts_avoided,
		"handoffs": handoffs_completed,
		"intercepts": total_intercepts,
		"shards_secured": total_shards_secured,
		"active_claims": task_ledger.size(),
		"bridge_danger": bridge_mid_danger
	}

func _msg_type_label(t: int) -> String:
	match t:
		MsgType.WARN:    return "WARN"
		MsgType.CLAIM:   return "CLAIM"
		MsgType.HANDOFF: return "HANDOFF"
		MsgType.REPORT:  return "REPORT"
		_:               return "INFO"

func _format_time(sec: float) -> String:
	var mins := int(sec) / 60
	var secs := int(sec) % 60
	return "%02d:%02d" % [mins, secs]
