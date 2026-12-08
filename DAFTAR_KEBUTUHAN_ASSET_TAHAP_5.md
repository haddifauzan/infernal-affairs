# 🎨 DAFTAR KEBUTUHAN ASET TAHAP 5: LLM-POWERED MULTI-AGENT SYSTEM
## PANDUAN ASET VISUAL & AUDIO UNTUK ALLY AGENTS, MAS UI, & INTERAKSI OVERWORLD

Dokumen ini berisi daftar aset yang dibutuhkan khusus untuk **Tahap 5 (`draft-tahap-5`)** agar fitur **3 Ally Agents**, **Message Board**, **MCP + LLM Command**, dan **Skenario Perpisahan (*Farewell Sequence*)** tampil konsisten dengan gaya **2D Top-Down Pixel Art (32×32 px)** dan tidak terlihat seperti *placeholder* sementara.

---

## 📌 1. Standar Teknis Aset Tahap 5
- **Gaya Visual:** 2D Top-Down Pixel Art (perspektif 3/4 RPG) dengan outline gelap yang tegas.
- **Ukuran Grid:** Base **32×32 px** (filter *Nearest Neighbor* di Godot agar pixel tajam).
- **Format:** PNG transparan (RGBA), *spritesheet* horizontal/grid seragam untuk animasi.
- **Palet Warna Ally:** Nuansa **Cyan / Biru Langit / Perak** (kontras dengan **Merah/Oranye** milik Minion & Lava, serta **Emas/Merah Tua** milik Player agar mudah dibedakan di layar saat ramai).

---

## 🛡️ 2. Daftar Aset Utama Tahap 5

### 2.1. Karakter Ally Agents (`Ally-1`, `Ally-2`, `Ally-3`)
> *Catatan: Idealnya memiliki 3 variasi warna/aksesoris ringan (atau 1 base sprite dengan variasi tint/cape) agar `Ally-1`, `Ally-2`, dan `Ally-3` mudah dibedakan secara visual.*

| Kode | Nama Aset | Spesifikasi / Frame | Fungsi di Tahap 5 |
| :---: | :--- | :--- | :--- |
| **T5-A1** | **Ally Idle & Walk Spritesheet** | 32×32 px (atau 48×48 px), 4 arah (`down`, `up`, `left`, `right`), 4 frame/arah | Animasi bergerak & berjaga di Overworld untuk 3 Ally (mis. *Vanguard Knight*, *Scout Ranger*, *Arcane Sentinel*). |
| **T5-A2** | **Ally Recovering / Knocked-Down Pose** | 32×32 px (1–2 frame) | Ditampilkan saat HP Ally mencapai `0` dan masuk masa *Respawn Cooldown* **30 detik** di Sanctuary (atau efek roh/bayangan transparan saat menunggu bangkit). |
| **T5-A3** | **Ally Wing / Fly-Away Ascension VFX** | 32×48 px (4–6 frame animasi) | Efek sayap cahaya / teleportasi terbang ke atas setelah berdialog perpisahan ketika **Guard dikalahkan** (*tugas selesai / bubar*). |
| **T5-A4** | **Ally Aura / Selection Ring** | 32×16 px (PNG transparan) | Lingkaran pendaran biru/cyan di bawah kaki Ally (menggantikan atau membedakan dari `aura_player.png`). |

---

### 2.2. Emote & Indikator AI Multi-Agent (Overworld Feedback)
Agar koordinasi MAS & *Bayesian/LLM decision* terlihat langsung di kepala Ally tanpa harus selalu membuka panel debug:

| Kode | Nama Aset | Spesifikasi | Fungsi di Tahap 5 |
| :---: | :--- | :--- | :--- |
| **T5-B1** | **Pixel Emote Bubbles Pack** | 16×16 px per ikon (spritesheet) | Ikon gelembung di atas kepala Ally:<br/>• **`!` (Peringatan)**: Saat melihat `W=1` / Erupsi jembatan.<br/>• **`⚔` / Target**: Saat mengklaim tugas mencegat Minion di `TaskLedger`.<br/>• **`💬` / Radio**: Saat mengirim/menerima pesan di `AgentMessageBoard`.<br/>• **`✦` / Sparkle**: Saat memungut `DroppedShard` (+10 EXP Player, +15 HP Ally). |
| **T5-B2** | **Minion Stunned / Knockback Stars** | 16×16 px (3–4 frame loop) | Animasi bintang berputar di atas kepala Minion saat terkena *stun/knockback* **2.5 detik** oleh Ally. |
| **T5-B3** | **Ally Portrait (Command & Dialogue Box)** | 64×64 px (pixel art) | Potret wajah Ally untuk **Dialogue Box pesan terakhir** sebelum mereka terbang bubar, dan opsional di `CommandNoteHUD`. |
| **T5-B4** | **Shattered / Broken Shards (Flame, Shadow, Blood)** | 24×24 atau 32×32 px (3 varian) | Pecahan kristal retak/rusak yang tergeletak di tanah saat dijatuhkan/dirusak dari Minion, menandakan shard tersebut **rusak dan tidak bisa dipungut balik oleh Minion** (Minion wajib panen ulang di Altar). |

---

### 2.3. Aset UI Command, MCP, & MAS Debug HUD
| Kode | Nama Aset | Spesifikasi | Fungsi di Tahap 5 |
| :---: | :--- | :--- | :--- |
| **T5-C1** | **Command Note / Scroll Icon** | 24×24 atau 32×32 px | Ikon tombol/header untuk `CommandNoteHUD` (Briefing Awal & Live Re-Command). |
| **T5-C2** | **Mode Status Badges (LLM / Fallback)** | 16×16 px | Ikon kecil indikator koneksi: **Live Gemini**, **Live Groq**, atau **Offline Fallback**. |
| **T5-C3** | **Dialogue Box Frame (9-Slice Panel)** | 48×48 px (9-patch PNG) | Bingkai kotak dialog bergaya RPG klasik untuk **pesan perpisahan Ally** setelah Guard kalah. |

---

### 2.4. Efek Suara (Audio SFX) Tahap 5
| Kode | Nama Aset | Format | Fungsi |
| :---: | :--- | :--- | :--- |
| **T5-D1** | **Ally Intercept / Clash SFX** | `.wav` / `.ogg` | Suara benturan ringan saat Ally mencegat Minion (berbeda dari suara *duel* Player). |
| **T5-D2** | **Message Board Ping / Radio Chime** | `.wav` / `.ogg` | Suara halus saat Ally mengirim pesan koordinasi atau *handoff*. |
| **T5-D3** | **Ally Command Sent & Ascend/Fly-Away SFX** | `.wav` / `.ogg` | Suara konfirmasi saat Player mengirim catatan LLM, dan suara *whoosh/chime* saat Ally terbang pergi setelah Guard kalah. |

---

## 📋 3. Checklist Pengadaan Aset Tahap 5

| Kode | Nama Aset | Prioritas | Status | Catatan / Placeholder Sementara |
| :---: | :--- | :---: | :---: | :--- |
| `T5-A1` | Ally Idle & Walk Spritesheet | Tinggi | ⬜ Belum | Sementara bisa pakai `player_idle.png` / `player_run.png` dengan tint cyan/biru |
| `T5-A2` | Ally Recovering / Knocked-Down | Sedang | ⬜ Belum | Sementara bisa pakai modulasi transparan + timer teks |
| `T5-A3` | Ally Fly-Away / Ascension VFX | Tinggi | ⬜ Belum | Dibutuhkan untuk adegan bubar setelah Guard kalah |
| `T5-B1` | Pixel Emote Bubbles (`!`, `⚔`, `💬`, `✦`) | Tinggi | ⬜ Belum | Sangat membantu keterbacaan MAS di layar |
| `T5-B2` | Minion Stunned Stars | Sedang | ⬜ Belum | Efek visual stun 2.5 detik pada Minion |
| `T5-B3` | Ally Portrait (Dialogue Box) | Sedang | ⬜ Belum | Untuk Dialogue Box pesan terakhir Ally |
| `T5-B4` | Shattered / Broken Shards (3 Elemen) | Tinggi | ⬜ Belum | Pecahan shard rusak di tanah (tidak bisa diambil balik oleh Minion) |
| `T5-C3` | Dialogue Box 9-Slice Frame | Sedang | ⬜ Belum | Sementara bisa pakai `StyleBoxFlat` Godot |
| `T5-D1..D3` | Audio SFX Tahap 5 | Rendah | ⬜ Belum | Sementara bisa pakai ulang SFX yang ada di `assets/audio/` |

---

## 🌐 4. Kata Kunci Pencarian Disarankan
Jika mencari di **[Itch.io (Pixel Art)](https://itch.io/game-assets/free/tag-pixel-art)** atau **[OpenGameArt.org](https://opengameart.org/)**:
- **Karakter Ally:** `"top down rpg knight ally 32x32 pixel art"`, `"16x16 rpg hero spritesheet 4 direction"`
- **Emote & Stun:** `"pixel art emote bubbles 16x16"`, `"rpg status icons stun stars pixel"`
- **Efek Terbang / Cahaya:** `"pixel art holy light wing vfx spritesheet"`, `"teleportation beam pixel vfx"`
- **Shards Rusak / Pecah:** `"pixel art broken crystal shattered gem"`, `"cracked elemental shard rpg icon"`
- **Dialogue Box:** `"pixel art rpg ui dialogue box 9-slice"`
