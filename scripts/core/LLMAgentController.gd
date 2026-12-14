class_name LLMAgentController
extends Node

## LLMAgentController.gd
## LLM Agent Loop for Tahap 5 (Modul 10):
##   - Chain-of-Thought (CoT) + Self-Critique JSON Output
##   - In-Loop Verification (max 1x retry on MCP Guardrail error)
##   - 3-Layer Failover: Gemini API (gemma-4-26b-a4b-it) -> Groq (openai/gpt-oss-20b) -> Offline Fallback
##   - Supports Single Agent ("Ally-1/2/3") & 1x Orchestrator ("All")

signal mode_changed(mode_label: String)
signal connection_status_updated(mode_label: String, status_state: String, detail_text: String)
signal reasoning_updated(agent_id: String, cot_entry: Dictionary)
signal command_started(target: String, provider_label: String)
signal command_completed(target: String, success: bool, mode_used: String)
signal command_failed(target: String, reason: String)
signal command_rejected(target: String, reason: String)
signal api_config_updated()

const USER_CFG_PATH: String = "user://llm_config.cfg"
const LOCAL_JSON_PATH: String = "res://llm_config.json"

const GEMINI_ENDPOINT: String = "https://generativelanguage.googleapis.com/v1beta/models/gemma-4-26b-a4b-it:generateContent"
const GEMINI_MODELS_ENDPOINT: String = "https://generativelanguage.googleapis.com/v1beta/models"
const GROQ_ENDPOINT: String = "https://api.groq.com/openai/v1/chat/completions"
const GROQ_MODELS_ENDPOINT: String = "https://api.groq.com/openai/v1/models"
const HTTP_TIMEOUT_SEC: float = 24.0
const PING_TIMEOUT_SEC: float = 6.0

var memory: AgentMemory = AgentMemory.new()
var mcp_bridge: MCPGameBridge = null
var message_board: AgentMessageBoard = null

var gemini_api_key: String = ""
var groq_api_key: String = ""
var active_mode_label: String = "OFFLINE FALLBACK"
var connection_state: String = "OFFLINE_NO_KEY"  # CONNECTED | CHECKING | OFFLINE_NO_KEY | DISCONNECTED
var connection_detail: String = "API Key belum diisi — memakai Mode Offline Fallback."
var last_error_reason: String = ""

var http_request: HTTPRequest = null
var ping_request: HTTPRequest = null
var is_busy: bool = false
var is_testing_connection: bool = false
var _pending_ctx: Dictionary = {}
var _ping_queue: Array[String] = []
var _current_ping_provider: String = ""
var _ping_errors: Array[String] = []

# History for MASDebugHUD
const MAX_COT_HISTORY: int = 20
var cot_history: Array[Dictionary] = []

## Menyiapkan dua node HTTPRequest (untuk eksekusi prompt LLM dan ping cek koneksi).
func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	http_request = HTTPRequest.new()
	http_request.name = "LLMHttpRequest"
	http_request.timeout = HTTP_TIMEOUT_SEC
	http_request.process_mode = Node.PROCESS_MODE_ALWAYS
	add_child(http_request)
	http_request.request_completed.connect(_on_http_request_completed)

	ping_request = HTTPRequest.new()
	ping_request.name = "LLMPingRequest"
	ping_request.timeout = PING_TIMEOUT_SEC
	ping_request.process_mode = Node.PROCESS_MODE_ALWAYS
	add_child(ping_request)
	ping_request.request_completed.connect(_on_ping_request_completed)

	reload_api_keys(false)

## Menghubungkan controller dengan MCPGameBridge dan AgentMessageBoard.
func initialize(bridge: MCPGameBridge, board: AgentMessageBoard) -> void:
	mcp_bridge = bridge
	message_board = board
	reload_api_keys(true)

## Memuat API Key dari user://llm_config.cfg atau res://llm_config.json lalu mengecek koneksi bila diminta.
func reload_api_keys(auto_test: bool = true) -> void:
	gemini_api_key = ""
	groq_api_key = ""

	# 1. Try local project llm_config.json first as base
	if FileAccess.file_exists(LOCAL_JSON_PATH):
		var f := FileAccess.open(LOCAL_JSON_PATH, FileAccess.READ)
		if f:
			var parsed = JSON.parse_string(f.get_as_text())
			if parsed is Dictionary:
				gemini_api_key = str(parsed.get("gemini_api_key", "")).strip_edges()
				groq_api_key = str(parsed.get("groq_api_key", "")).strip_edges()

	# 2. Override with user://llm_config.cfg if configured via in-game UI
	var cfg := ConfigFile.new()
	if cfg.load(USER_CFG_PATH) == OK:
		var u_gem := str(cfg.get_value("llm", "gemini_api_key", "")).strip_edges()
		var u_groq := str(cfg.get_value("llm", "groq_api_key", "")).strip_edges()
		if u_gem != "":
			gemini_api_key = u_gem
		if u_groq != "":
			groq_api_key = u_groq

	_refresh_active_mode_label()
	if gemini_api_key == "" and groq_api_key == "":
		_set_connection_status("OFFLINE FALLBACK", "OFFLINE_NO_KEY", "API Key Gemini & Groq belum diisi — memakai Offline Fallback.")
	elif auto_test:
		test_api_connection()

## Memperbarui status koneksi & mode aktif lalu memancarkan sinyal ke HUD.
func _set_connection_status(mode_lbl: String, state: String, detail: String) -> void:
	var mode_changed_flag := (active_mode_label != mode_lbl)
	active_mode_label = mode_lbl
	connection_state = state
	connection_detail = detail
	if mode_changed_flag:
		mode_changed.emit(active_mode_label)
	connection_status_updated.emit(active_mode_label, connection_state, connection_detail)

## Menguji koneksi Gemini / Groq API secara 0-token (HTTP GET ke daftar model).
func test_api_connection() -> void:
	if not is_instance_valid(ping_request):
		return
	if gemini_api_key == "" and groq_api_key == "":
		_set_connection_status("OFFLINE FALLBACK", "OFFLINE_NO_KEY", "API Key belum diisi — sistem berjalan dengan Offline Fallback.")
		return

	if is_testing_connection:
		ping_request.cancel_request()

	_ping_queue.clear()
	_ping_errors.clear()
	if gemini_api_key != "":
		_ping_queue.append("gemini")
	if groq_api_key != "":
		_ping_queue.append("groq")

	is_testing_connection = true
	_set_connection_status(active_mode_label, "CHECKING", "Mengecek koneksi ke server API LLM...")
	_dispatch_next_ping()

## Mengirim ping HTTP GET ke provider berikutnya di antrean _ping_queue.
func _dispatch_next_ping() -> void:
	if _ping_queue.is_empty():
		is_testing_connection = false
		var err_summary := "; ".join(_ping_errors) if not _ping_errors.is_empty() else "Tidak dapat menjangkau server"
		last_error_reason = err_summary
		_set_connection_status(
			"OFFLINE FALLBACK",
			"DISCONNECTED",
			"Tidak tersambung (%s) — dialihkan ke Offline Fallback." % err_summary
		)
		return

	_current_ping_provider = str(_ping_queue.pop_front())
	var err := OK
	if _current_ping_provider == "gemini":
		var url := "%s?key=%s" % [GEMINI_MODELS_ENDPOINT, gemini_api_key]
		err = ping_request.request(url, [], HTTPClient.METHOD_GET)
	elif _current_ping_provider == "groq":
		var headers := ["Authorization: Bearer %s" % groq_api_key]
		err = ping_request.request(GROQ_MODELS_ENDPOINT, headers, HTTPClient.METHOD_GET)

	if err != OK:
		_ping_errors.append("%s: gagal kirim HTTP (%d)" % [_current_ping_provider.capitalize(), err])
		_dispatch_next_ping()

## Menangani hasil ping koneksi API dan memperbarui banner status TERHUBUNG / DISCONNECTED.
func _on_ping_request_completed(result: int, response_code: int, _headers: PackedStringArray, _body: PackedByteArray) -> void:
	if result == HTTPRequest.RESULT_SUCCESS and response_code >= 200 and response_code < 300:
		is_testing_connection = false
		last_error_reason = ""
		if _current_ping_provider == "gemini":
			_set_connection_status("LIVE GEMINI", "CONNECTED", "Terhubung ke Gemini API (gemma-4-26b-a4b-it) — Siap digunakan.")
		else:
			var note_extra := " (%s)" % "; ".join(_ping_errors) if not _ping_errors.is_empty() else ""
			_set_connection_status("LIVE GROQ", "CONNECTED", "Terhubung via Groq API (openai/gpt-oss-20b)%s — Siap digunakan." % note_extra)
		return

	var reason := _describe_http_failure(result, response_code)
	_ping_errors.append("%s: %s" % [_current_ping_provider.capitalize(), reason])
	_dispatch_next_ping()

## Menerjemahkan kode kegagalan HTTP/jaringan menjadi pesan error Bahasa Indonesia yang jelas.
func _describe_http_failure(result: int, response_code: int) -> String:
	if result != HTTPRequest.RESULT_SUCCESS:
		if result == HTTPRequest.RESULT_TIMEOUT:
			return "Timeout (tidak ada respons)"
		return "Tidak ada internet / gagal koneksi"
	if response_code == 400 or response_code == 401 or response_code == 403:
		return "API Key tidak valid / ditolak (HTTP %d)" % response_code
	if response_code == 429:
		return "Kuota / Rate limit habis (HTTP 429)"
	if response_code == 503 or response_code == 500:
		return "Server model sedang sibuk (HTTP %d)" % response_code
	return "Error HTTP %d" % response_code

## Menyimpan API Key Gemini & Groq yang diinput user ke user://llm_config.cfg.
func save_api_keys_to_user_cfg(gem_key: String, grq_key: String) -> void:
	var cfg := ConfigFile.new()
	cfg.load(USER_CFG_PATH)
	cfg.set_value("llm", "gemini_api_key", gem_key.strip_edges())
	cfg.set_value("llm", "groq_api_key", grq_key.strip_edges())
	cfg.save(USER_CFG_PATH)
	reload_api_keys()
	api_config_updated.emit()

## Menyegarkan label mode aktif (LIVE GEMINI / LIVE GROQ / OFFLINE FALLBACK) berdasarkan ketersediaan key.
func _refresh_active_mode_label() -> void:
	var prev := active_mode_label
	if gemini_api_key != "":
		active_mode_label = "LIVE GEMINI"
	elif groq_api_key != "":
		active_mode_label = "LIVE GROQ"
	else:
		active_mode_label = "OFFLINE FALLBACK"
	if prev != active_mode_label:
		mode_changed.emit(active_mode_label)

## Mengembalikan label mode LLM yang sedang aktif saat ini.
func get_active_mode_label() -> String:
	return active_mode_label

# -------------------------------------------------------------
# MAIN ENTRYPOINT: Issue Player Note to Single Ally or "All"
# -------------------------------------------------------------
## Pintu masuk utama saat Player mengirim catatan perintah untuk 1 Ally atau "All".
func submit_player_note(target: String, note_text: String) -> void:
	if is_busy:
		var busy_msg := "Permintaan LLM sebelumnya masih berjalan, tunggu sebentar lalu coba lagi."
		push_warning("[LLMAgentController] submit_player_note rejected: " + busy_msg)
		command_failed.emit(target, busy_msg)
		command_completed.emit(target, false, active_mode_label)
		return

	var clean_note := note_text.strip_edges()
	if clean_note == "":
		clean_note = "Patroli dan cegat kurir kristal di jalur aman."

	if target == "All":
		for aid in ["Ally-1", "Ally-2", "Ally-3"]:
			memory.add_short_term(aid, "Player note (All): %s" % clean_note)
	else:
		memory.add_short_term(target, "Player note: %s" % clean_note)

	last_error_reason = ""
	_pending_ctx = {
		"target": target,
		"note": clean_note,
		"retry_count": 0,
		"http_retry_count": 0,
		"provider_errors": [],
		"guardrail_feedback": "",
		"provider_queue": _build_provider_queue()
	}
	command_started.emit(target, active_mode_label)
	_dispatch_next_provider()

## Menyusun urutan failover provider: Gemini -> Groq -> Offline Fallback.
func _build_provider_queue() -> Array[String]:
	var q: Array[String] = []
	if gemini_api_key != "":
		q.append("gemini")
	if groq_api_key != "":
		q.append("groq")
	q.append("offline")
	return q

## Mengambil provider berikutnya dari antrean failover dan mengirim prompt (atau masuk ke Offline).
func _dispatch_next_provider() -> void:
	var queue: Array = _pending_ctx.get("provider_queue", ["offline"])
	if queue.is_empty():
		_execute_offline_fallback()
		return

	var provider: String = str(queue.pop_front())
	_pending_ctx["current_provider"] = provider

	if provider == "offline":
		_execute_offline_fallback()
		return

	var prompt := _build_system_and_user_prompt(
		str(_pending_ctx["target"]),
		str(_pending_ctx["note"]),
		str(_pending_ctx.get("guardrail_feedback", ""))
	)

	is_busy = true
	if provider == "gemini":
		active_mode_label = "LIVE GEMINI"
		mode_changed.emit(active_mode_label)
		_send_gemini_request(prompt)
	elif provider == "groq":
		active_mode_label = "LIVE GROQ"
		mode_changed.emit(active_mode_label)
		_send_groq_request(prompt)

## Mengirim HTTP POST prompt taktis ke Gemini API (gemma-4-26b-a4b-it) dengan thinkingLevel MINIMAL.
func _send_gemini_request(prompt: String) -> void:
	var url := "%s?key=%s" % [GEMINI_ENDPOINT, gemini_api_key]
	var headers := ["Content-Type: application/json"]
	var body := {
		"contents": [{"parts": [{"text": prompt}]}],
		"generationConfig": {
			"temperature": 0.2,
			"responseMimeType": "application/json",
			"thinkingConfig": {"thinkingLevel": "MINIMAL"}
		}
	}
	var err := http_request.request(url, headers, HTTPClient.METHOD_POST, JSON.stringify(body))
	if err != OK:
		is_busy = false
		_record_provider_error("Gemini", "gagal kirim request (%d)" % err)
		_dispatch_next_provider()

## Mencatat error dari tiap provider secara berurutan agar pesan error tidak tertimpa saat failover.
func _record_provider_error(provider_label: String, reason: String) -> void:
	var msg := "%s: %s" % [provider_label, reason]
	var errs: Array = _pending_ctx.get("provider_errors", [])
	errs.append(msg)
	_pending_ctx["provider_errors"] = errs
	last_error_reason = " | ".join(errs)

## Mencoba ulang request Gemini 1x setelah jeda 0.6s jika terjadi lonjakan sibuk sementara (503/429/Timeout).
func _retry_gemini_once_after_delay() -> void:
	is_busy = true
	await get_tree().create_timer(0.6).timeout
	if not is_inside_tree():
		is_busy = false
		return
	var prompt := _build_system_and_user_prompt(
		str(_pending_ctx.get("target", "Ally-1")),
		str(_pending_ctx.get("note", "")),
		str(_pending_ctx.get("guardrail_feedback", ""))
	)
	_send_gemini_request(prompt)

## Mengirim HTTP POST prompt taktis ke Groq API (openai/gpt-oss-20b) sebagai cadangan Lapis 2.
func _send_groq_request(prompt: String) -> void:
	var headers := [
		"Content-Type: application/json",
		"Authorization: Bearer %s" % groq_api_key
	]
	var body := {
		"model": "openai/gpt-oss-20b",
		"temperature": 0.2,
		"response_format": {"type": "json_object"},
		"messages": [
			{"role": "system", "content": "Kamu adalah Tactical Multi-Agent AI Planner untuk game Infernal Affairs. Balas HANYA dalam JSON valid."},
			{"role": "user", "content": prompt}
		]
	}
	var err := http_request.request(GROQ_ENDPOINT, headers, HTTPClient.METHOD_POST, JSON.stringify(body))
	if err != OK:
		is_busy = false
		_record_provider_error("Groq", "gagal kirim request (%d)" % err)
		_dispatch_next_provider()

## Memproses respons JSON dari Gemini/Groq (melewati part "thought": true) atau melakukan failover bila gagal.
func _on_http_request_completed(result: int, response_code: int, _headers: PackedStringArray, body: PackedByteArray) -> void:
	is_busy = false
	var provider := str(_pending_ctx.get("current_provider", "offline"))

	if result != HTTPRequest.RESULT_SUCCESS or response_code < 200 or response_code >= 300:
		# Auto-retry Gemini once on transient server spike (500/503/429) or timeout
		var is_transient := (result == HTTPRequest.RESULT_TIMEOUT or response_code == 503 or response_code == 500 or response_code == 429)
		var http_retries := int(_pending_ctx.get("http_retry_count", 0))
		if provider == "gemini" and is_transient and http_retries < 1:
			_pending_ctx["http_retry_count"] = http_retries + 1
			push_warning("[LLMAgentController] Gemini transient error (code=%d), retrying once..." % response_code)
			_retry_gemini_once_after_delay()
			return

		var err_txt := _describe_http_failure(result, response_code)
		_record_provider_error(provider.capitalize(), err_txt)
		push_warning("[LLMAgentController] HTTP error: " + last_error_reason)
		_dispatch_next_provider()
		return

	var raw_text := body.get_string_from_utf8()
	var parsed = JSON.parse_string(raw_text)
	if not (parsed is Dictionary):
		_record_provider_error(provider.capitalize(), "respons JSON tidak valid")
		push_warning("[LLMAgentController] " + last_error_reason)
		_dispatch_next_provider()
		return

	var model_json_text := ""
	if provider == "gemini":
		var cands: Array = parsed.get("candidates", [])
		if not cands.is_empty():
			var parts: Array = cands[0].get("content", {}).get("parts", [])
			# Thinking models (e.g. gemma-4-26b-a4b-it) emit {"thought": true, "text": "..."} in parts[0]
			# and put the actual JSON answer in subsequent non-thought part(s).
			for p_idx in range(parts.size() - 1, -1, -1):
				var part_dict = parts[p_idx]
				if part_dict is Dictionary and not bool(part_dict.get("thought", false)):
					var candidate_txt := str(part_dict.get("text", "")).strip_edges()
					if candidate_txt != "":
						model_json_text = candidate_txt
						break
			if model_json_text == "" and not parts.is_empty():
				model_json_text = str(parts[parts.size() - 1].get("text", ""))
	elif provider == "groq":
		var choices: Array = parsed.get("choices", [])
		if not choices.is_empty():
			model_json_text = str(choices[0].get("message", {}).get("content", ""))

	var decision = _extract_json_dict(model_json_text)
	if decision.is_empty():
		_record_provider_error(provider.capitalize(), "format JSON keputusan kosong")
		push_warning("[LLMAgentController] " + last_error_reason + " raw=" + model_json_text.substr(0, 200))
		_dispatch_next_provider()
		return

	last_error_reason = ""
	var mode_tag := "LIVE GEMINI" if provider == "gemini" else "LIVE GROQ"
	if provider == "gemini":
		_set_connection_status("LIVE GEMINI", "CONNECTED", "Terhubung ke Gemini API (gemma-4-26b-a4b-it) — respons berhasil.")
	else:
		_set_connection_status("LIVE GROQ", "CONNECTED", "Terhubung via Groq API (openai/gpt-oss-20b) — respons berhasil.")
	_process_llm_decision(decision, mode_tag)

# -------------------------------------------------------------
# DECISION EXECUTION & IN-LOOP VERIFICATION (Max 1x Retry)
# -------------------------------------------------------------
## Menormalkan penulisan ID agen dari LLM (misal "ally 1") menjadi format baku ("Ally-1").
func _normalize_agent_id(raw_id: String, fallback_id: String) -> String:
	var low := raw_id.strip_edges().to_lower()
	if low.find("1") != -1:
		return "Ally-1"
	if low.find("2") != -1:
		return "Ally-2"
	if low.find("3") != -1:
		return "Ally-3"
	return fallback_id

## Mengecek apakah respons keputusan menandakan perintah ditolak karena di luar konteks game.
func _is_decision_rejected(data: Dictionary) -> bool:
	if bool(data.get("rejected", false)):
		return true
	var tool_str := str(data.get("mcp_tool", "")).strip_edges().to_lower()
	return tool_str == "reject_command" or tool_str == "reject"

## Menangani perintah yang ditolak: catat ke CoT & Message Board, kirim sinyal error, tanpa men-spawn Ally.
func _handle_rejected_command(target: String, note: String, reason: String, steps: Array, mode_used: String) -> void:
	var clean_reason := reason.strip_edges()
	if clean_reason == "":
		clean_reason = "Instruksi tidak dipahami atau di luar konteks taktis arena Infernal Affairs."

	var cot_entry := {
		"agent_id": target,
		"mode": mode_used,
		"note": note,
		"reasoning_steps": steps if not steps.is_empty() else ["Perintah ditolak karena di luar konteks taktis game."],
		"mcp_tool": "REJECTED",
		"arguments": {},
		"status": "BLOCKED",
		"error": clean_reason
	}
	_push_cot_history(cot_entry)
	reasoning_updated.emit(target, cot_entry)

	if message_board:
		message_board.post_message("SYSTEM", "[DITOLAK] Perintah untuk %s ditolak: %s" % [target, clean_reason], AgentMessageBoard.MsgType.WARN)

	_pending_ctx["guardrail_feedback"] = clean_reason
	command_rejected.emit(target, clean_reason)
	command_failed.emit(target, clean_reason)
	command_completed.emit(target, false, mode_used)

## Mendistribusikan keputusan JSON dari LLM/Offline ke 1 Ally atau "All", serta melakukan 1x retry jika diblokir Guardrail.
func _process_llm_decision(decision: Dictionary, mode_used: String) -> void:
	var target := str(_pending_ctx.get("target", "Ally-1"))
	var note := str(_pending_ctx.get("note", ""))

	if _is_decision_rejected(decision):
		var r_steps: Array = decision.get("reasoning_steps", []) if decision.get("reasoning_steps", []) is Array else []
		_handle_rejected_command(target, note, str(decision.get("reject_reason", "")), r_steps, mode_used)
		return

	if target == "All":
		if decision.has("assignments") and decision["assignments"] is Array:
			var arr_all: Array = decision["assignments"]
			if not arr_all.is_empty() and arr_all[0] is Dictionary and _is_decision_rejected(arr_all[0]):
				var first_d: Dictionary = arr_all[0]
				var r_steps_a: Array = first_d.get("reasoning_steps", []) if first_d.get("reasoning_steps", []) is Array else []
				_handle_rejected_command("All", note, str(first_d.get("reject_reason", "")), r_steps_a, mode_used)
				return
			var any_ok := false
			var err_reasons: Array[String] = []
			for item in decision["assignments"]:
				if item is Dictionary:
					var aid := _normalize_agent_id(str(item.get("agent_id", "Ally-1")), "Ally-1")
					var ok := _execute_single_assignment(aid, item, note, mode_used)
					if ok:
						any_ok = true
					elif _pending_ctx.get("guardrail_feedback", "") != "":
						err_reasons.append("%s: %s" % [aid, str(_pending_ctx["guardrail_feedback"])])
			if not any_ok:
				var fail_txt := "; ".join(err_reasons) if not err_reasons.is_empty() else "Semua assignment Ally ditolak/kosong."
				command_failed.emit("All", fail_txt)
			command_completed.emit("All", any_ok, mode_used)
			return
		elif decision.has("mcp_tool"):
			# Model returned single-object decision for 'All' -> broadcast cleanly to all 3 allies
			var any_ok := false
			for aid in ["Ally-1", "Ally-2", "Ally-3"]:
				if _execute_single_assignment(aid, decision, note, mode_used):
					any_ok = true
			if not any_ok:
				command_failed.emit("All", str(_pending_ctx.get("guardrail_feedback", "Gagal mengeksekusi perintah All.")))
			command_completed.emit("All", any_ok, mode_used)
			return

	# Unwrap if model wrapped a single-agent response inside assignments[]
	var effective_decision: Dictionary = decision
	if target != "All" and not decision.has("mcp_tool") and decision.has("assignments") and decision["assignments"] is Array:
		var arr: Array = decision["assignments"]
		if not arr.is_empty() and arr[0] is Dictionary:
			effective_decision = arr[0]

	# Single agent response
	var single_ok := _execute_single_assignment(target, effective_decision, note, mode_used)
	if not single_ok and int(_pending_ctx.get("retry_count", 0)) < 1 and mode_used != "OFFLINE FALLBACK":
		# In-Loop Verification: send guardrail error back to LLM once
		_pending_ctx["retry_count"] = int(_pending_ctx.get("retry_count", 0)) + 1
		_pending_ctx["provider_queue"] = _build_provider_queue()
		_dispatch_next_provider()
		return

	if not single_ok:
		command_failed.emit(target, str(_pending_ctx.get("guardrail_feedback", "Gagal menjalankan tool untuk %s." % target)))
	command_completed.emit(target, single_ok, mode_used)

## Mengeksekusi satu penugasan MCP Tool untuk satu Ally, mencatat CoT ke riwayat, dan memposting pesan ke board.
func _execute_single_assignment(agent_id: String, data: Dictionary, note: String, mode_used: String) -> bool:
	var tool_name := str(data.get("mcp_tool", "patrol_and_scout"))
	var args: Dictionary = data.get("arguments", {}) if data.get("arguments", {}) is Dictionary else {}
	var steps: Array = data.get("reasoning_steps", []) if data.get("reasoning_steps", []) is Array else []
	var board_msg := str(data.get("board_message", ""))

	var call_res: Dictionary = {"status": "OK"}
	if mcp_bridge:
		call_res = mcp_bridge.tools_call(agent_id, tool_name, args, note)

	var cot_entry := {
		"agent_id": agent_id,
		"mode": mode_used,
		"note": note,
		"reasoning_steps": steps,
		"mcp_tool": tool_name,
		"arguments": args,
		"status": str(call_res.get("status", "OK")),
		"error": str(call_res.get("error", ""))
	}
	_push_cot_history(cot_entry)
	reasoning_updated.emit(agent_id, cot_entry)

	if str(call_res.get("status", "")) == "BLOCKED":
		_pending_ctx["guardrail_feedback"] = str(call_res.get("error", "Tool blocked by Guardrail"))
		return false

	if message_board and board_msg != "":
		message_board.post_message(agent_id, board_msg, AgentMessageBoard.MsgType.INFO)
	return true

# -------------------------------------------------------------
# LAPIS 3: OFFLINE RULE-BASED FALLBACK (Graceful Degradation)
# -------------------------------------------------------------
## Lapis 3 (Offline Fallback): memproses perintah berbasis aturan kata kunci saat tidak terhubung ke API LLM.
func _execute_offline_fallback() -> void:
	if gemini_api_key == "" and groq_api_key == "":
		_set_connection_status("OFFLINE FALLBACK", "OFFLINE_NO_KEY", "API Key kosong — perintah diproses via Offline Fallback.")
	else:
		var reason_txt := last_error_reason if last_error_reason != "" else "Gagal terhubung ke server API"
		_set_connection_status("OFFLINE FALLBACK", "DISCONNECTED", "Tidak tersambung (%s) — dialihkan ke Offline Fallback." % reason_txt)

	var target := str(_pending_ctx.get("target", "Ally-1"))
	var note := str(_pending_ctx.get("note", ""))

	if not _is_instruction_relevant_offline(note):
		_process_llm_decision({
			"rejected": true,
			"reject_reason": "Instruksi tidak dimengerti / di luar konteks taktis arena (contoh: 'cegat kurir di timur', 'patroli barat', 'ambil shard').",
			"reasoning_steps": [
				"Step 1 (Intent): Parser Offline memeriksa perintah '%s'." % note,
				"Step 2 (Validation): Tidak ditemukan kata kunci taktis arena yang valid.",
				"Step 3 (Decision): Perintah ditolak — Ally tidak di-spawn / tidak bergerak."
			]
		}, "OFFLINE FALLBACK")
		return

	if target == "All":
		var low := note.to_lower()
		var world := mcp_bridge.resources_read("arena://world_state") if mcp_bridge else {}
		var w_active: bool = int(world.get("bridge_mid_hazard", {}).get("W", 0)) == 1
		var filter := "avoid_bridge_when_warning" if w_active else "nearest"

		# If Player gave a single explicit direction for All (e.g., "ke arah timur" or "ke arah barat")
		var has_east := (low.find("timur") != -1 or low.find("east") != -1)
		var has_west := (low.find("barat") != -1 or low.find("west") != -1)
		if has_east != has_west:
			var target_z := "detour_east" if has_east else "detour_west"
			var dir_assignments: Array = []
			for aid in ["Ally-1", "Ally-2", "Ally-3"]:
				dir_assignments.append({
					"agent_id": aid,
					"reasoning_steps": [
						"Step 1 (Intent): Perintah All menuju %s." % target_z,
						"Step 2 (Percept): bridge_mid W=%d, hindari jembatan tengah jika berbahaya." % (1 if w_active else 0),
						"Step 3 (Self-Critique): Bergerak ke %s sesuai instruksi Player." % target_z
					],
					"mcp_tool": "move_to_zone",
					"arguments": {"zone_name": target_z},
					"board_message": "Saya (%s) bergerak menuju sektor %s." % [aid, target_z]
				})
			_process_llm_decision({"assignments": dir_assignments}, "OFFLINE FALLBACK")
			return

		var assignments := [
			{
				"agent_id": "Ally-1",
				"reasoning_steps": [
					"Step 1 (Intent): Mode Offline Orchestrator membagi peran 3 Ally.",
					"Step 2 (Percept): bridge_mid W=%d. Ally-1 ditugaskan ke jalur barat." % (1 if w_active else 0),
					"Step 3 (Self-Critique): Cegat kurir dengan aman tanpa menabrak target Ally lain."
				],
				"mcp_tool": "intercept_courier",
				"arguments": {"target_filter": filter, "zone_name": "detour_west"},
				"board_message": "Saya (Ally-1) menjaga & mencegat kurir di sektor barat (detour_west)."
			},
			{
				"agent_id": "Ally-2",
				"reasoning_steps": [
					"Step 1 (Intent): Pembagian tugas ke sektor timur (Role Division).",
					"Step 2 (Percept): Hindari bridge_mid saat W=1, jaga viaduct timur.",
					"Step 3 (Self-Critique): Panggil intercept_courier di sektor timur."
				],
				"mcp_tool": "intercept_courier",
				"arguments": {"target_filter": filter, "zone_name": "detour_east"},
				"board_message": "Saya (Ally-2) mencegat kurir di sektor timur (detour_east)."
			},
			{
				"agent_id": "Ally-3",
				"reasoning_steps": [
					"Step 1 (Intent): Pengamanan shard rusak & area Sanctuary selatan.",
					"Step 2 (Percept): Cek DroppedShard atau patroli sekitar Sanguine Well.",
					"Step 3 (Self-Critique): Siap menerima handoff shard dari Ally-1/2."
				],
				"mcp_tool": "collect_dropped_shards",
				"arguments": {"zone_name": "altar_sanguine"},
				"board_message": "Saya (Ally-3) berjaga di selatan & siap mengamankan shard rusak [HANDOFF]."
			}
		]
		_process_llm_decision({"assignments": assignments}, "OFFLINE FALLBACK")
		return

	var single := _offline_parse_single_note(target, note)
	_process_llm_decision(single, "OFFLINE FALLBACK")

## Memvalidasi apakah teks perintah mengandung minimal satu kata kunci taktis arena untuk mode Offline.
func _is_instruction_relevant_offline(note: String) -> bool:
	var low := note.to_lower().strip_edges()
	if low == "":
		return false
	var tactical_keywords: Array[String] = [
		"timur", "east", "barat", "west", "tengah", "bridge", "jembatan",
		"ignis", "abyssal", "sanguine", "guard", "gerbang", "altar", "sanctuary",
		"cegat", "tangkap", "hadang", "halangi", "tahan", "kurir", "minion", "musuh",
		"shard", "kristal", "pungut", "ambil", "amankan", "patroli", "jaga", "pantau",
		"scout", "pergi", "pindah", "menuju", "jalan", "ke ", "mundur", "retreat",
		"pulang", "ikut", "follow", "kawal", "aman", "hindari", "magma", "erupsi",
		"bagi", "sektor", "serang", "bunuh", "ally", "selatan", "utara"
	]
	for kw in tactical_keywords:
		if low.find(kw) != -1:
			return true
	return false

## Parser kata kunci mode Offline untuk menerjemahkan catatan 1 Ally menjadi tool & zona yang sesuai.
func _offline_parse_single_note(agent_id: String, note: String) -> Dictionary:
	var low := note.to_lower()
	var world := mcp_bridge.resources_read("arena://world_state") if mcp_bridge else {}
	var w_active: bool = int(world.get("bridge_mid_hazard", {}).get("W", 0)) == 1

	var tool := "intercept_courier"
	var args: Dictionary = {"target_filter": "avoid_bridge_when_warning"}
	var zone := "detour_west" if agent_id == "Ally-1" else ("detour_east" if agent_id == "Ally-2" else "altar_sanguine")
	var msg := ""

	if low.find("timur") != -1 or low.find("east") != -1:
		zone = "detour_east"
	elif low.find("barat") != -1 or low.find("west") != -1:
		zone = "detour_west"
	elif low.find("ignis") != -1:
		zone = "altar_ignis"
	elif low.find("abyssal") != -1:
		zone = "altar_abyssal"
	elif low.find("sanguine") != -1:
		zone = "altar_sanguine"
	elif low.find("guard") != -1 or low.find("gerbang") != -1:
		zone = "guard_post"
	elif low.find("tengah") != -1 or low.find("bridge") != -1:
		zone = "bridge_mid"

	if low.find("mundur") != -1 or low.find("retreat") != -1 or low.find("pulang") != -1:
		tool = "retreat_to_player"
		args = {}
		msg = "Mundur ke posisi aman dekat Player/Sanctuary."
	elif low.find("shard") != -1 or low.find("kristal") != -1 or low.find("pungut") != -1 or low.find("ambil") != -1:
		tool = "collect_dropped_shards"
		args = {"zone_name": zone}
		msg = "Mengamankan shard rusak di sekitar %s." % zone
	elif low.find("patroli") != -1 or low.find("jaga") != -1 or low.find("pantau") != -1:
		tool = "patrol_and_scout"
		args = {"zone_name": zone}
		msg = "Berpatroli & memantau bahaya di %s." % zone
	elif low.find("pergi") != -1 or low.find("pindah") != -1 or low.find("menuju") != -1 or (low.find("ke ") != -1 and low.find("cegat") == -1 and low.find("tangkap") == -1 and low.find("serang") == -1):
		tool = "move_to_zone"
		args = {"zone_name": zone}
		msg = "Bergerak menuju %s." % zone
	else:
		tool = "intercept_courier"
		args = {"target_filter": "avoid_bridge_when_warning", "zone_name": zone}
		msg = "Mengejar & mencegat Minion kurir di sektor %s." % zone

	var steps := [
		"Step 1 (Intent): Parser Offline membaca instruksi: '%s'." % note,
		"Step 2 (Percept): Status bridge_mid W=%d, target zona=%s." % [1 if w_active else 0, zone],
		"Step 3 (Self-Critique): Memilih tool %s dengan aturan aman anti-OP." % tool
	]
	return {
		"reasoning_steps": steps,
		"mcp_tool": tool,
		"arguments": args,
		"board_message": msg
	}

# -------------------------------------------------------------
# PROMPT BUILDER & JSON HELPER
# -------------------------------------------------------------
## Merakit prompt lengkap berisi catatan Player, 4-Tier Memory + Mini-RAG, 3 MCP Resources, 5 Tools, dan skema JSON.
func _build_system_and_user_prompt(target: String, note: String, guardrail_err: String) -> String:
	var world := mcp_bridge.resources_read("arena://world_state") if mcp_bridge else {}
	var board := mcp_bridge.resources_read("arena://message_board") if mcp_bridge else {}
	var ledger := mcp_bridge.resources_read("arena://task_ledger") if mcp_bridge else {}
	var tools := mcp_bridge.tools_list() if mcp_bridge else []

	var mem_ctx := ""
	if target == "All":
		mem_ctx = memory.build_prompt_context("Ally-1", note)
	else:
		mem_ctx = memory.build_prompt_context(target, note)

	var retry_note := ""
	if guardrail_err != "":
		retry_note = "\n[PERINGATAN KOREKSI GUARDRAIL SEBELUMNYA]: %s. Perbaiki pilihan tool/argumen!\n" % guardrail_err

	var schema_hint := ""
	if target == "All":
		schema_hint = """Format JSON WAJIB untuk target 'All' (Orchestrator membagi 3 peran berbeda untuk Ally-1, Ally-2, Ally-3):
{
  "assignments": [
    {
      "agent_id": "Ally-1",
      "reasoning_steps": ["Step 1 (Intent): ...", "Step 2 (Percept): ...", "Step 3 (Self-Critique): ..."],
      "mcp_tool": "intercept_courier|move_to_zone|patrol_and_scout|collect_dropped_shards|retreat_to_player",
      "arguments": {"zone_name": "...", "target_filter": "avoid_bridge_when_warning"},
      "board_message": "..."
    }
  ]
}"""
	else:
		schema_hint = """Format JSON WAJIB untuk target '%s':
{
  "reasoning_steps": ["Step 1 (Intent): ...", "Step 2 (Percept): ...", "Step 3 (Self-Critique): ..."],
  "mcp_tool": "intercept_courier|move_to_zone|patrol_and_scout|collect_dropped_shards|retreat_to_player",
  "arguments": {"zone_name": "...", "target_filter": "avoid_bridge_when_warning"},
  "board_message": "..."
}""" % target

	return """Kamu adalah Tactical AI Agent di game Infernal Affairs.
CATATAN PLAYER UNTUK %s: "%s"
%s
%s
ATURAN KEPUTUSAN PENTING:
- PENOLAKAN INSTRUKSI ANEH / DI LUAR KONTEKS GAME: Jika catatan Player aneh, teks acak, atau pertanyaan/obrolan umum di luar konteks game taktis Infernal Affairs (misalnya "siapa presiden", "masak nasi", "buat puisi", "halo apa kabar", "asdfgh"), TOLAK perintah tersebut dengan mengembalikan JSON: {"rejected": true, "reject_reason": "<alasan singkat Bahasa Indonesia>", "reasoning_steps": ["Step 1...", "Step 2..."]}. JANGAN memaksakan tool atau men-spawn Ally untuk instruksi yang tidak relevan!
- VALID_ZONES HANYA BOLEH SALAH SATU DARI 8 STRING INI: ["bridge_mid", "detour_west", "detour_east", "altar_ignis", "altar_abyssal", "altar_sanguine", "guard_post", "sanctuary"]. JANGAN pernah menulis "bridge_mid_hazard" sebagai zone_name (gunakan "bridge_mid").
- Jika catatan Player menyebut arah/zona (misal "ke timur", "ke arah timur", "jaga barat", "ke altar"), WAJIB gunakan move_to_zone atau patrol_and_scout dengan arguments.zone_name yang tepat (timur="detour_east", barat="detour_west", tengah="bridge_mid", gerbang="guard_post", ignis="altar_ignis", abyssal="altar_abyssal", sanguine="altar_sanguine").
- Prioritaskan perintah arah/zona terbaru dari Player di atas SOP lainnya! Jangan pernah menggantinya dengan retreat_to_player saat Player menyuruh ke barat/timur/zona tertentu.
- retreat_to_player HANYA boleh dipakai jika Player eksplisit menyuruh mundur/pulang/ikuti.
- Jika target adalah 'All' dan Player memberi perintah arah tertentu (misal "ke arah timur"), arahkan semua Ally (Ally-1, Ally-2, Ally-3) ke zona tersebut.

MCP RESOURCE arena://world_state:
%s

MCP RESOURCE arena://message_board:
%s

MCP RESOURCE arena://task_ledger:
%s

MCP TOOLS YANG SAH (DILARANG menyerang Guard/Demon):
%s

%s""" % [
		target,
		note,
		retry_note,
		mem_ctx,
		JSON.stringify(world),
		JSON.stringify(board),
		JSON.stringify(ledger),
		JSON.stringify(tools),
		schema_hint
	]

## Mengekstrak Dictionary JSON valid dari teks mentah balasan model (termasuk menghapus markdown fence / array wrapper).
func _extract_json_dict(raw: String) -> Dictionary:
	var txt := raw.strip_edges()
	if txt.begins_with("```"):
		var first_nl := txt.find("\n")
		if first_nl != -1:
			txt = txt.substr(first_nl + 1)
		if txt.ends_with("```"):
			txt = txt.substr(0, txt.length() - 3).strip_edges()

	var parsed = JSON.parse_string(txt)
	if parsed is Dictionary:
		return parsed
	if parsed is Array and not parsed.is_empty():
		if parsed.size() == 1 and parsed[0] is Dictionary:
			return parsed[0]
		return {"assignments": parsed}

	# Fallback: extract outermost JSON object or array if model emitted extra text
	var first_arr := txt.find("[")
	var last_arr := txt.rfind("]")
	var first_brace := txt.find("{")
	var last_brace := txt.rfind("}")
	if first_arr != -1 and last_arr > first_arr and (first_brace == -1 or first_arr < first_brace):
		var sliced_arr := txt.substr(first_arr, last_arr - first_arr + 1)
		var parsed_arr = JSON.parse_string(sliced_arr)
		if parsed_arr is Array and not parsed_arr.is_empty():
			if parsed_arr.size() == 1 and parsed_arr[0] is Dictionary:
				return parsed_arr[0]
			return {"assignments": parsed_arr}
	if first_brace != -1 and last_brace > first_brace:
		var sliced := txt.substr(first_brace, last_brace - first_brace + 1)
		var parsed2 = JSON.parse_string(sliced)
		if parsed2 is Dictionary:
			return parsed2
	return {}

## Menyimpan catatan penalaran Chain-of-Thought ke cot_history (maks MAX_COT_HISTORY) untuk ditampilkan di MASDebugHUD.
func _push_cot_history(entry: Dictionary) -> void:
	cot_history.append(entry)
	if cot_history.size() > MAX_COT_HISTORY:
		cot_history.pop_front()
