# Rancangan Implementasi Tahap 5: LLM-Powered Multi-Agent System (`Infernal Affairs`)

> **Branch:** `draft-tahap-5`  
> **Acuan Kurikulum:**  
> - **Modul 10 (`10_LLM sebagai Agent.pdf`):** *LLM Agent Loop, Chain-of-Thought (CoT), Self-Critique & Reflection, 4-Tier Memory + Mini-RAG, Tool Calling, Pre-Action & In-Loop Verification (Guardrails), serta Model Context Protocol (MCP).*  
> - **Modul 11 (`11_AI_MultiAgent.pdf`):** *Hybrid Multi-Agent System (MAS), Message Board (pola MetaGPT), Task Ledger, Shared Memory, Role & Resource Division, Handoff, dan Coordination Game.*

---

## 1. Visi & Konsep Utama Tahap 5

Pada Tahap 4, Player bertindak sendirian di Overworld sementara Minion kurir musuh bekerja secara independen menggunakan STRIPS (`PlanSolver.gd`) dan MDP (`MDPSolver.gd`).  

Pada **Tahap 5**, Player kini didampingi oleh **3 Agen Sekutu (*Ally Agents*: `Ally-1`, `Ally-2`, `Ally-3`)** yang dapat diperintah menggunakan **catatan bahasa alami (*natural language notes*)** (misalnya: *"Cegat kurir pembawa kristal di jalur timur, kalau jembatan erupsi mundur dulu"*).  

Sistem memadukan dua pilar utama:
1. **Modul 10 (LLM + MCP + Memory + Reasoning):** Menerjemahkan catatan bebas Player + kondisi arena menjadi *Chain-of-Thought (CoT)* dan pemanggilan *tool* terstandar melalui **MCP (`MCPGameBridge.gd`)** lengkap dengan **Guardrails** dan **Episodic Reflection**.
2. **Modul 11 (Multi-Agent System):** Ketiga Ally berkoordinasi secara otonom melalui **Message Board (`AgentMessageBoard.gd`)** dan **Task Ledger** agar tidak berebut target yang sama, saling memperingatkan bahaya erupsi ($W=1$), dan melakukan estafet tugas (*Handoff*).

---

## 2. Mekanik Gameplay & Aturan Keseimbangan (*Anti-OP Balancing*)

Agar kehadiran 3 Ally tidak merusak tantangan permainan, diterapkan batasan mekanik berikut:

| Aspek | Aturan Implementasi | Tujuan / Justifikasi |
| :--- | :--- | :--- |
| **Jumlah Agen** | Maksimal **3 Ally Agents** (`Ally-1`, `Ally-2`, `Ally-3`). | Mudah dipantau di layar dan ideal untuk demonstrasi koordinasi 3-arah. |
| **Pola Perintah** | **Briefing Awal** (sebelum/saat spawn di Sanctuary) + **Live Re-Command** (ubah catatan kapan saja ke **1 agen spesifik** `Ally-1/2/3` atau **seluruh agen** `All`). | Mendukung *micro-command* per agen sekaligus *orchestration* (pemecahan 1 tugas umum menjadi 3 peran berbeda). |
| **Cooldown Perintah** | Cooldown ganti catatan **15 detik per agen** (tidak berlaku pada Briefing Awal). | Memaksa agen mengandalkan Memory & koordinasi MAS di sela jeda, anti-OP, serta sangat hemat kuota API LLM. |
| **Ally vs Minion (Skirmish)** | Saat Ally menyentuh Minion kurir: **Minion terkena *stun/knockback* (2.5s) & menjatuhkan `DroppedShard`**, namun **Minion tidak mati permanen**. Ally menerima **-25 HP** (dari total **100 HP**). | Menjaga ekosistem STRIPS+MDP Tahap 4 tetap berjalan, sekaligus membuat Ally punya batas ketahanan (~3–4 kali cegatan). |
| **Batasan Anti-OP** | Ally **tidak dapat menyerang/membunuh `Guard` atau `Demon` Boss**, dan tidak ikut masuk duel *Turn-Based*. | Duel tetap menjadi tanggung jawab Player; Ally hanya membantu di Overworld. |
| **Hazard Lahar** | Jika Ally berada di `bridge_mid` saat `ERUPTION`, Ally menerima **-50 HP** + *knockback*. | Membuat fitur *Episodic Memory & Reflection* dan instruksi keamanan benar-benar bermakna. |
| **Respawn Cooldown** | Jika HP Ally mencapai `0`, Ally tumbang (*Recovering*) selama **30 detik**, lalu hidup kembali di Sanctuary. **Episodic Memory tetap tersimpan!** | Menghindari *soft-lock* saat demo sekaligus membuktikan agen "belajar" dari kematian sebelumnya saat bangkit kembali. |

---

## 3. Arsitektur Modul 10: LLM sebagai Agent & MCP

### 3.1 `MCPGameBridge.gd` (Pola *Model Context Protocol*)
Membungkus seluruh data dunia dan aksi Ally dalam kontrak standar **MCP** berbasis JSON-RPC internal:
- **`resources/list` & `resources/read`:**
  - `arena://world_state` — posisi Player, HP tiap Ally, status bahaya jembatan ($W \in \{0,1\}$ / fase `StochasticHazardManager`), daftar Minion pembawa shard, dan `DroppedShard` aktif.
  - `arena://message_board` — 10 pesan terbaru dari `AgentMessageBoard`.
  - `arena://task_ledger` — daftar klaim tugas aktif antar-Ally.
- **`tools/list`:** Mengembalikan skema 5 *Atomic Tools* yang legal untuk Ally:
  1. `move_to_zone(zone_name)` — Bergerak ke salah satu dari 6 zona (`bridge_mid`, `detour_east`, `altar_ignis`, `altar_sanguine`, `altar_abyssal`, `guard_post`).
  2. `intercept_courier(target_filter)` — Mengejar & mencegat Minion kurir musuh terdekat (menjatuhkan kristal).
  3. `patrol_and_scout(zone_name)` — Berpatroli di zona target dan mem-posting laporan posisi Minion/Player/Hazard ke *Message Board*.
  4. `collect_dropped_shards()` — Memungut `DroppedShard` yang jatuh di tanah agar tidak diambil kembali oleh musuh dan memberi bonus progres kecil.
  5. `retreat_to_player()` — Mundur ke posisi aman di dekat Player/Sanctuary (misal saat HP kritis $\le 25$).
- **`tools/call` + Pre-Action Verification (*Guardrails*):**
  - Memvalidasi nama *tool*, tipe parameter, validitas `zone_name`, dan menolak aksi ilegal (mis. catatan *"bunuh Guard"* diblokir atau diarahkan ke `intercept_courier` / `move_to_zone("guard_post")`).

### 3.2 `AgentMemory.gd` (4 Lapisan Memori + Mini-RAG)
1. **Short-Term Memory:** *Sliding window* berisi catatan aktif Player + 5–6 interaksi/observasi terbaru (mencegah *Context Bloat*).
2. **Episodic Memory (+ Reflection):** Log kejadian nyata selama sesi (mis. `"[01:12] Ally-1 tumbang di bridge_mid karena Erupsi"`), disertai **1 kalimat refleksi otomatis** ketika aksi gagal/mati (mis. `"Pelajaran: Hindari bridge_mid saat W=1"`).
3. **Semantic Memory (+ Mini-RAG):** *Knowledge base* statis berisi deskripsi 6 zona, aturan anti-OP, dan mekanik shard. Saat Player memberi catatan, sistem melakukan *keyword retrieval* ringan agar hanya potongan pengetahuan yang relevan yang masuk ke prompt.
4. **Procedural Memory:** Daftar SOP/Skill eksekusi (mis. SOP *Safe Interception*: cek `W=1` sebelum melewati `bridge_mid`).

### 3.3 `LLMAgentController.gd` (CoT, Self-Critique, & Dual-Mode)
- **Chain-of-Thought (CoT) + Self-Critique:** LLM diwajibkan merespons dalam format JSON terstruktur:
  ```json
  {
    "reasoning_steps": [
      "Step 1 (Intent): Player meminta pencegatan kurir tanpa mati terkena erupsi.",
      "Step 2 (Memory & Percept): Hazard bridge_mid sedang WARNING (W=1) dan Ally-2 sudah klaim Minion-0.",
      "Step 3 (Self-Critique): Jangan lewat bridge_mid; ambil target Minion-1 lewat jalur timur."
    ],
    "mcp_tool": "intercept_courier",
    "arguments": { "target_filter": "avoid_bridge_when_warning" },
    "board_message": "Saya menuju jalur timur mencegat Minion-1, bridge_mid sedang bahaya."
  }
  ```
- **In-Loop Verification (Self-Correction):** Jika `MCPGameBridge.tools_call()` mengembalikan error validasi, error tersebut dikirim balik ke LLM (maksimal **1x retry**) untuk koreksi otomatis sebelum fallback.
- **Event-Driven + 60 FPS Lokal:** LLM **tidak dipanggil setiap frame**—hanya dipanggil saat Player memberi/mengubah catatan, atau *re-plan* tiap ~6–8 detik jika kondisi berubah besar. Pergerakan tiap frame tetap dieksekusi oleh `AStar.gd` di Godot.
- **Dual-Mode & Arsitektur Failover 3-Lapis (`Gemini → Groq → Offline Fallback`):**
  - **Lapis 1 — Primary Cloud LLM:** **Google Gemini API (`gemini-2.5-flash`)** — cepat (~0.5–1.5s), gratis (Free Tier), dan akurat menghasilkan JSON CoT + MCP `tools/call`.
  - **Lapis 2 — Secondary Cloud Failover:** **Groq API (`llama-3.3-70b-versatile`)** — otomatis mengambil alih jika Gemini mengalami *rate limit*, timeout, atau error jaringan.
  - **Lapis 3 — Offline Fallback Mode (*Graceful Degradation*):** Jika kedua API Key kosong atau tidak ada koneksi internet saat pengujian dosen, *Rule-Based Keyword Parser* lokal otomatis menghasilkan struktur CoT + MCP `tools/call` agar game tidak *crash*. *(Catatan: Offline Fallback memiliki keterbatasan pada kalimat negasi, instruksi kompleks `All`, dan penalaran memori mendalam—sehingga sekaligus menjadi pembanding nyata keunggulan Live LLM saat demo).*
  - **Keamanan API Key:** Kedua API Key (Gemini & Groq) disimpan di file lokal `llm_config.json` (masuk `.gitignore`, **tidak pernah di-commit ke GitHub**) atau diisi lewat UI Settings game (`user://llm_config.cfg`). Status mode aktif (`LIVE GEMINI`, `LIVE GROQ`, atau `OFFLINE FALLBACK`) ditampilkan jelas di HUD.

---

## 4. Arsitektur Modul 11: Multi-Agent System (MAS)

### 4.1 `AgentMessageBoard.gd` (*Shared Memory & Message Board*)
Papan pesan bersama tempat `Ally-1`, `Ally-2`, dan `Ally-3` saling bertukar informasi tanpa perlu perintah ulang dari Player:
- **Early Warning:** Ketika agen yang berpatroli melihat `W=1` atau `ERUPTION` di `bridge_mid`, ia mem-posting `[WARN] bridge_mid berbahaya!`, sehingga agen lain otomatis menghindari jembatan.
- **Handoff Notification:** Ketika `Ally-1` berhasil mencegat Minion dan kristal jatuh (`DroppedShard`), ia mem-posting `[HANDOFF] Shard jatuh di (x, y)`, sehingga Ally lain yang terdekat/idle langsung memanggil `collect_dropped_shards()`.

### 4.2 `TaskLedger.gd` (*Task Ledger & Role Division*)
Menyimpan daftar tugas aktif (`claim_task(agent_id, target_id, task_type)`):
- **Anti-Redundansi:** Jika `Ally-1` sudah mengklaim pencegatan `Minion_0`, maka `Ally-2` otomatis memilih `Minion_1` atau berjaga di `detour_east` (*Resource & Role Division*).
- **Mode Pembanding (Tahap 4/Unorganized vs Tahap 5/Coordinated):** Disediakan toggle **`MAS Coordination: ON/OFF`** di Debug HUD untuk mendemonstrasikan perbedaan antara 3 agen tanpa koordinasi (menumpuk mengejar 1 target) vs dengan *Task Ledger + Message Board*.

---

## 5. Penyesuaian File Lama & File Baru

### File Baru yang Akan Dibuat:
1. `scripts/core/AgentMessageBoard.gd` — *Message Board* + *Task Ledger* + metrik MAS (jumlah pesan, konflik terhindari, *handoff* berhasil).
2. `scripts/core/AgentMemory.gd` — Pengelola *Short-Term*, *Episodic (+ Reflection)*, *Semantic (Mini-RAG)*, dan *Procedural Memory*.
3. `scripts/core/MCPGameBridge.gd` — Implementasi kontrak MCP (`resources/read`, `tools/list`, `tools/call`) + *Guardrails*.
4. `scripts/core/LLMAgentController.gd` — Klien `HTTPRequest` LLM + CoT Parser + Self-Correction + Offline Fallback.
5. `scripts/entities/AllyAgent.gd` & `scenes/AllyAgent.tscn` — Entitas agen sekutu (100 HP, Cooldown Respawn 30s, *A\* movement*, visualisasi cyan/biru + badge `Ally-1..3` + *status emote*).
6. `scripts/UI/CommandNoteHUD.gd` — UI Briefing Awal (sebelum/saat spawn) & Live Re-Command (pilih target `Ally-1` / `Ally-2` / `Ally-3` / `All`, input catatan, 3 preset demo cepat, timer cooldown perintah **15 detik** per agen, dan timer respawn **30 detik** saat mati).
7. `scripts/UI/MASDebugHUD.gd` — Panel debug Tahap 5 (toggle tombol **`[N]`**): menampilkan tab/kolom *CoT Reasoning*, *MCP Tool Calls*, *Memory & Reflection*, *Task Ledger*, *Live Message Board*, serta toggle pembanding koordinasi.

### File Eksisting yang Disesuaikan:
1. `scripts/entities/Minion.gd` — Tambahkan fungsi `on_intercepted_by_ally(ally)` (mirip `on_intercepted_by_player()`, menjatuhkan `DroppedShard`, stun/recoil 2.5s, lalu *re-plan* STRIPS).
2. `scripts/core/StochasticHazardManager.gd` — Daftarkan `AllyAgent` ke pengecekan bahaya jembatan (terkena -50 HP + *knockback* saat `ERUPTION`).
3. `scripts/Main.gd` — Inisialisasi *Briefing Awal*, spawn 3 `AllyAgent` di Sanctuary, hubungkan sinyal *Message Board*, `MCPGameBridge`, `CommandNoteHUD`, dan `MASDebugHUD`.

---

## 6. Roadmap Pengerjaan Bertahap

1. **Fase 1 — Infrastruktur MAS & Entitas Ally:**
   Buat `AgentMessageBoard.gd` (termasuk *Task Ledger*), `AllyAgent.gd` + `AllyAgent.tscn`, serta integrasikan interaksi cegat dengan `Minion.gd` dan hazard dengan `StochasticHazardManager.gd`.
2. **Fase 2 — Memori, MCP Bridge, & LLM Controller:**
   Buat `AgentMemory.gd` (4 jenis memory + Mini-RAG + Reflection), `MCPGameBridge.gd` (`tools/list`, `tools/call`, `resources/read`, Guardrails), dan `LLMAgentController.gd` (CoT + Live API + Offline Fallback).
3. **Fase 3 — UI Perintah & Briefing Awal:**
   Buat `CommandNoteHUD.gd` untuk briefing awal sebelum spawn, *live re-command* (`Ally-1/2/3/All`) dengan cooldown **15 detik** per agen, dan indikator *respawn cooldown* **30 detik**.
4. **Fase 4 — Visualisasi Debug & Mode Pembanding:**
   Buat `MASDebugHUD.gd` (tombol `[N]`) untuk memantau CoT, MCP, Memory, Message Board, dan toggle perbandingan *MAS ON/OFF*.
5. **Fase 5 — Pengujian & Dokumentasi:**
   Uji skenario demo (Briefing Awal → Live Re-Command → Erupsi & Respawn 30s + Reflection → Kerja sama Handoff 3 Ally), lalu perbarui `README.md` jika sudah siap.
