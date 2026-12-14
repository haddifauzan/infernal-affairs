class_name AgentMemory
extends RefCounted

## AgentMemory.gd
## 4-Tier Cognitive Memory + Mini-RAG for Tahap 5 Ally Agents (Modul 10):
##   1. Short-Term Memory: Sliding window of active Player note + recent 6 observations.
##   2. Episodic Memory (+ Reflection): Timestamped session events & auto-reflection on failure/death.
##   3. Semantic Memory (+ Mini-RAG): Static world/zone knowledge retrieved by keyword relevance.
##   4. Procedural Memory: Execution SOPs (e.g., Safe Interception, Handoff, Retreat).

const SHORT_TERM_LIMIT: int = 6
const EPISODIC_LIMIT: int = 25

# 1. Short-Term Memory (per agent_id -> Array[String])
var short_term: Dictionary = {}

# 2. Episodic Memory + Reflection (per agent_id -> Array[Dictionary])
#    Each entry: { "time": String, "event": String, "reflection": String, "severity": String }
var episodic: Dictionary = {}

# 3. Semantic Memory (Knowledge Base chunks for Mini-RAG)
var semantic_kb: Array[Dictionary] = [
	{
		"id": "zone_bridge_mid",
		"keywords": ["jembatan", "tengah", "bridge", "bridge_mid", "erupsi", "magma", "lahar", "w=1", "bahaya", "pintas"],
		"fact": "bridge_mid (x=24..27, y=29..34) adalah jembatan pintas di tengah sungai lahar. Memiliki hazard magma stokastik (ERUPTION memberi -50 HP + knockback). Hindari saat W=1 atau ERUPTION!"
	},
	{
		"id": "zone_detours",
		"keywords": ["barat", "timur", "memutar", "aman", "detour", "west", "east", "viaduct", "jalur"],
		"fact": "detour_west (x=6..9, y=29..34) dan detour_east (x=42..45, y=29..34) adalah jembatan batu yang 100% aman dari magma. Gunakan jalur ini saat bridge_mid berbahaya."
	},
	{
		"id": "zone_altars",
		"keywords": ["altar", "ignis", "abyssal", "sanguine", "sanctuary", "resource", "kristal", "panen", "selatan"],
		"fact": "Sanctuary Selatan memiliki 3 Altar: altar_ignis (17,47 - Flame), altar_sanguine (25,48 - Blood), dan altar_abyssal (33,47 - Shadow). Minion kurir selalu memulai panen dari sini."
	},
	{
		"id": "zone_guard_post",
		"keywords": ["guard", "penjaga", "gerbang", "utara", "serang", "bunuh", "boss", "demon"],
		"fact": "guard_post (25,22) berada di depan gerbang istana. ATURAN ANTI-OP: Ally TIDAK BISA menyerang/membunuh Guard atau Demon Boss. Tugas Ally hanya mencegat Minion kurir di Overworld."
	},
	{
		"id": "mechanic_skirmish_shard",
		"keywords": ["cegat", "kurir", "minion", "shard", "kristal", "rusak", "jatuh", "handoff", "hp", "exp"],
		"fact": "Mencegat Minion memberi Ally -25 HP dan membuat Minion stun 2.5s lalu menjatuhkan shard rusak (Minion tidak bisa ambil balik). Ally yang mengamankan shard rusak memulihkan +15 HP dan memberi +10 EXP ke Player."
	},
	{
		"id": "mechanic_respawn",
		"keywords": ["mati", "tumbang", "hp", "kritis", "mundur", "retreat", "respawn", "pulih", "sanctuary"],
		"fact": "HP maksimal Ally adalah 100. Jika HP <= 25 sebaiknya retreat_to_player. Jika HP mencapai 0, Ally tumbang (Recovering) 30 detik di Sanctuary namun Episodic Memory tetap tersimpan."
	}
]

# 4. Procedural Memory (Standard Operating Procedures)
var procedural_sops: Array[String] = [
	"SOP-1 (Safe Interception): Selalu cek status W/ERUPTION di bridge_mid. Jika bahaya aktif, set target_filter='avoid_bridge_when_warning' dan lewat detour_west/detour_east.",
	"SOP-2 (Anti-Redundancy): Cek Task Ledger sebelum mengejar Minion. Jangan mengejar Minion yang sudah diklaim Ally lain.",
	"SOP-3 (Shard Handoff): Jika melihat pesan [HANDOFF] shard jatuh di dekat posisi, prioritaskan collect_dropped_shards() untuk mengamankannya.",
	"SOP-4 (Survival): Jika HP <= 25 atau baru saja terkena Erupsi, panggil retreat_to_player()."
]

## Memastikan slot Short-Term dan Episodic sudah tersedia untuk agent_id tertentu.
func ensure_agent(agent_id: String) -> void:
	if not short_term.has(agent_id):
		short_term[agent_id] = []
	if not episodic.has(agent_id):
		episodic[agent_id] = []

## Menghapus seluruh isi Short-Term dan Episodic Memory (saat game di-reset).
func clear_all() -> void:
	short_term.clear()
	episodic.clear()

# --- Short-Term Memory ---
## Menambah observasi/catatan terbaru ke Short-Term Memory (sliding window maks 6 item).
func add_short_term(agent_id: String, observation: String) -> void:
	ensure_agent(agent_id)
	var list: Array = short_term[agent_id]
	list.append(observation)
	if list.size() > SHORT_TERM_LIMIT:
		list.pop_front()

## Mengambil daftar Short-Term Memory milik agent_id.
func get_short_term(agent_id: String) -> Array:
	ensure_agent(agent_id)
	return short_term[agent_id]

# --- Episodic Memory + Auto-Reflection ---
## Mencatat kejadian penting ber-timestamp ke Episodic Memory (maks 25 kejadian).
func add_episodic_event(agent_id: String, event_text: String, reflection_text: String = "", severity: String = "INFO") -> void:
	ensure_agent(agent_id)
	var secs := int(Time.get_ticks_msec() / 1000.0)
	var time_str := "%02d:%02d" % [secs / 60, secs % 60]
	var entry := {
		"time": time_str,
		"event": event_text,
		"reflection": reflection_text,
		"severity": severity
	}
	var list: Array = episodic[agent_id]
	list.append(entry)
	if list.size() > EPISODIC_LIMIT:
		list.pop_front()

## Membuat pelajaran (refleksi) otomatis saat Ally gagal/kena bahaya lalu menyimpannya ke Episodic & Short-Term.
func record_failure_reflection(agent_id: String, failure_reason: String) -> String:
	var reflection := ""
	var low := failure_reason.to_lower()
	if low.find("erupsi") != -1 or low.find("magma") != -1 or low.find("bridge") != -1:
		reflection = "Pelajaran: Hindari bridge_mid saat W=1 atau ERUPTION; gunakan detour_west/detour_east."
	elif low.find("skirmish") != -1 or low.find("minion") != -1:
		reflection = "Pelajaran: Cek HP sebelum skirmish (-25 HP); retreat atau ambil shard rusak (+15 HP) saat HP rendah."
	else:
		reflection = "Pelajaran: Evaluasi risiko bahaya dan koordinasi Task Ledger sebelum bertindak."

	add_episodic_event(agent_id, failure_reason, reflection, "WARN")
	add_short_term(agent_id, "[REFLECTION] %s" % reflection)
	return reflection

## Mengambil daftar riwayat Episodic Memory milik agent_id.
func get_episodic_list(agent_id: String) -> Array:
	ensure_agent(agent_id)
	return episodic[agent_id]

# --- Semantic Memory (Mini-RAG Keyword Retrieval) ---
## Mini-RAG: menyaring semantic_kb berdasarkan skor kata kunci dan mengambil maks 3 fakta paling relevan.
func retrieve_semantic_rag(query_text: String, max_chunks: int = 3) -> Array[String]:
	var q_low := query_text.to_lower()
	var scored: Array[Dictionary] = []

	for chunk in semantic_kb:
		var score := 0
		for kw in chunk.get("keywords", []):
			if q_low.find(str(kw)) != -1:
				score += 1
		if score > 0:
			scored.append({"score": score, "fact": chunk["fact"]})

	scored.sort_custom(func(a, b): return a["score"] > b["score"])

	var results: Array[String] = []
	for i in range(mini(max_chunks, scored.size())):
		results.append(str(scored[i]["fact"]))

	# Always include core Anti-OP / Skirmish context if query had no specific keyword matches
	if results.is_empty():
		results.append(semantic_kb[0]["fact"])
		results.append(semantic_kb[4]["fact"])

	return results

# --- Build Compact Context Block for LLM Prompt ---
## Menggabungkan 4 lapis memori (Semantic, Procedural, Episodic, Short-Term) menjadi blok teks untuk prompt LLM.
func build_prompt_context(agent_id: String, player_note: String) -> String:
	ensure_agent(agent_id)
	var lines: Array[String] = []

	var rag_facts := retrieve_semantic_rag(player_note, 3)
	lines.append("SEMANTIC MEMORY (Mini-RAG):")
	for f in rag_facts:
		lines.append("- " + f)

	lines.append("PROCEDURAL SOP:")
	for sop in procedural_sops:
		lines.append("- " + sop)

	var ep_list: Array = episodic[agent_id]
	if not ep_list.is_empty():
		lines.append("EPISODIC MEMORY & REFLECTION (Terbaru):")
		var start_idx := maxi(0, ep_list.size() - 4)
		for i in range(start_idx, ep_list.size()):
			var e: Dictionary = ep_list[i]
			var line := "- [%s] %s" % [e["time"], e["event"]]
			if str(e["reflection"]) != "":
				line += " => " + str(e["reflection"])
			lines.append(line)

	var st_list: Array = short_term[agent_id]
	if not st_list.is_empty():
		lines.append("SHORT-TERM OBSERVATIONS:")
		for s in st_list:
			lines.append("- " + str(s))

	return "\n".join(lines)
