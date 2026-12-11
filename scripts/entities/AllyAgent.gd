class_name AllyAgent
extends Node2D

## AllyAgent.gd
## Allied Overworld Agent for Tahap 5 (LLM-Powered Multi-Agent System).
## Executes 60 FPS A* navigation, skirmishes Minion couriers (-25 HP, stuns Minion 2.5s),
## secures shattered DroppedShards (+10 EXP Player, +15 HP Ally),
## takes -50 HP + knockback from bridge eruption, and respawns after 30s at Sanctuary.

signal hp_changed(ally: AllyAgent, current_hp: int, max_hp: int)
signal knocked_out(ally: AllyAgent, reason: String)
signal respawned(ally: AllyAgent)
signal intercepted_minion(ally: AllyAgent, minion: Node2D, elem: String)
signal collected_shard(ally: AllyAgent, elem: String)
signal hazard_damaged(ally: AllyAgent, damage: int, tile: Vector2i)
signal action_changed(ally: AllyAgent, action_name: String, zone_name: String)

const MAX_HP: int = 100
const SKIRMISH_DAMAGE: int = 25
const HAZARD_DAMAGE: int = 50
const SHARD_HEAL_AMOUNT: int = 15
const RESPAWN_COOLDOWN: float = 30.0
const SKIRMISH_COOLDOWN: float = 1.2
const HAZARD_COOLDOWN: float = 1.0

# --- Identity & State ---
var agent_id: String = "Ally-1"
var agent_role: String = "Vanguard"
var ally_index: int = 0
var current_hp: int = MAX_HP
var is_deployed: bool = false
var is_recovering: bool = false
var is_disbanding: bool = false
var respawn_timer: float = 0.0

# --- Grid & Navigation ---
var grid_manager: GridManager = null
var astar_solver: AStarSearch = AStarSearch.new()
var grid_pos: Vector2i = Vector2i.ZERO
var sanctuary_pos: Vector2i = Vector2i(21, 45)
var target_world_pos: Vector2 = Vector2.ZERO
var last_dir: Vector2i = Vector2i(0, 1)
var move_speed: float = 155.0
var ai_tick_interval: float = 0.30
var ai_tick_timer: float = 0.0

# --- World References ---
var player: Node2D = null
var hazard_manager: StochasticHazardManager = null
var message_board: AgentMessageBoard = null
var minions_ref: Array = []
var dropped_shards_ref: Array = []

# --- Current Task / MCP Command State ---
var active_note: String = "Menunggu perintah Player."
var current_action: String = "idle"
var current_target_zone: String = "sanctuary"
var explicit_zone_assigned: bool = false
var has_reached_assigned_zone: bool = false
var avoid_bridge_when_warning: bool = true
var claimed_target_id: String = ""
var current_target_minion: Node2D = null
var current_target_shard: Node2D = null

# --- Cooldowns & Timers ---
var skirmish_cooldown: float = 0.0
var hazard_cooldown: float = 0.0
var scout_report_timer: float = 0.0
var pulse_time: float = 0.0

# --- Visuals ---
@onready var anim_sprite: AnimatedSprite2D = $AnimatedSprite2D
@onready var aura_sprite: Sprite2D = $AuraSprite

var name_label: Label
var hp_bar_bg: ColorRect
var hp_bar_fill: ColorRect
var emote_sprite: Sprite2D
var emote_label: Label
var recover_label: Label
var emote_timer: float = 0.0

const ALLY_COLORS: Array[Color] = [
	Color(0.80, 0.98, 1.0),  # Ally-1: Bright Ice Cyan
	Color(0.65, 1.0, 0.88),  # Ally-2: Aqua Mint
	Color(0.78, 0.84, 1.0)   # Ally-3: Sky Indigo
]

const ZONE_COORDS: Dictionary = {
	"bridge_mid": Vector2i(25, 31),
	"detour_west": Vector2i(7, 31),
	"detour_east": Vector2i(43, 31),
	"altar_ignis": Vector2i(17, 47),
	"altar_abyssal": Vector2i(33, 47),
	"altar_sanguine": Vector2i(25, 48),
	"guard_post": Vector2i(25, 22),
	"sanctuary": Vector2i(25, 45)
}

func _ready() -> void:
	process_mode = Node.PROCESS_MODE_PAUSABLE
	_setup_animations()
	_setup_aura()
	_setup_overlay_ui()
	_update_hp_ui()

func initialize(
	id: String,
	idx: int,
	gm: GridManager,
	start_pos: Vector2i,
	p: Node2D = null,
	hm: StochasticHazardManager = null,
	mb: AgentMessageBoard = null
) -> void:
	agent_id = id
	ally_index = idx
	grid_manager = gm
	sanctuary_pos = start_pos
	player = p
	hazard_manager = hm
	message_board = mb

	match idx:
		0:
			agent_role = "Vanguard"
			current_target_zone = "detour_west"
		1:
			agent_role = "Interceptor"
			current_target_zone = "detour_east"
		_:
			agent_role = "Sentinel"
			current_target_zone = "altar_sanguine"

	if hazard_manager and hazard_manager.has_method("register_ally"):
		hazard_manager.register_ally(self)

	is_deployed = false
	visible = false
	current_action = "idle"
	set_grid_position(start_pos)
	_apply_ally_tint()
	if name_label:
		name_label.text = agent_id

func deploy_if_needed() -> void:
	if is_deployed:
		return
	is_deployed = true
	is_recovering = false
	current_hp = MAX_HP
	visible = true
	set_grid_position(sanctuary_pos)
	_apply_ally_tint()
	_update_hp_ui()
	if aura_sprite:
		aura_sprite.visible = true
	if recover_label:
		recover_label.visible = false
	if message_board:
		message_board.post_message(agent_id, "[SPAWN] %s diterjunkan ke Sanctuary dan siap bertugas!" % agent_id, AgentMessageBoard.MsgType.INFO)
	show_emote("✦", Color(0.35, 0.95, 1.0), 1.8)
	hp_changed.emit(self, current_hp, MAX_HP)

func set_world_arrays(minions: Array, shards: Array) -> void:
	minions_ref = minions
	dropped_shards_ref = shards

func set_grid_position(new_pos: Vector2i) -> void:
	grid_pos = new_pos
	if grid_manager:
		target_world_pos = grid_manager.grid_to_world(grid_pos)
	else:
		target_world_pos = Vector2(grid_pos.x * 32 + 16, grid_pos.y * 32 + 16)
	position = target_world_pos

func apply_mcp_command(action_name: String, args: Dictionary, note_text: String = "") -> void:
	deploy_if_needed()

	if note_text != "":
		active_note = note_text

	current_action = action_name
	var zone_arg := str(args.get("zone_name", "")).strip_edges()
	if zone_arg != "" and ZONE_COORDS.has(zone_arg):
		current_target_zone = zone_arg
		explicit_zone_assigned = true
		has_reached_assigned_zone = false
	else:
		explicit_zone_assigned = false
		has_reached_assigned_zone = true
	if args.has("target_filter"):
		var tf := str(args.get("target_filter", ""))
		avoid_bridge_when_warning = (tf.find("avoid_bridge") != -1 or tf.find("safe") != -1)

	# Release stale claim when switching tasks
	if message_board and claimed_target_id != "":
		message_board.release_task(agent_id, claimed_target_id)
		claimed_target_id = ""
	current_target_minion = null
	current_target_shard = null

	show_emote("💬", Color(0.4, 0.95, 1.0), 2.0)
	action_changed.emit(self, current_action, current_target_zone)

func _physics_process(delta: float) -> void:
	if not is_deployed or is_disbanding:
		return

	pulse_time += delta
	if skirmish_cooldown > 0.0:
		skirmish_cooldown -= delta
	if hazard_cooldown > 0.0:
		hazard_cooldown -= delta
	if emote_timer > 0.0:
		emote_timer -= delta
		if emote_timer <= 0.0:
			if emote_label:
				emote_label.visible = false
			if emote_sprite:
				emote_sprite.visible = false

	# Recovering / Respawn Cooldown state (30 seconds at Sanctuary)
	if is_recovering:
		respawn_timer -= delta
		if anim_sprite and anim_sprite.sprite_frames and anim_sprite.sprite_frames.has_animation("recover"):
			if anim_sprite.animation != "recover":
				anim_sprite.play("recover")
		if recover_label:
			recover_label.visible = true
			recover_label.text = "RECOVERING %ds" % ceili(maxf(0.0, respawn_timer))
		if respawn_timer <= 0.0:
			_complete_respawn()
		return

	z_index = int(position.y + 10.0)
	position = position.move_toward(target_world_pos, move_speed * delta)
	var is_moving := position.distance_to(target_world_pos) > 1.5

	if is_moving:
		_play_anim("run", last_dir)
	else:
		_play_anim("idle", last_dir)

	if aura_sprite:
		var pulse := 1.0 + sin(pulse_time * 3.5) * 0.06
		aura_sprite.scale = Vector2(0.28, 0.28) * pulse

	if not grid_manager:
		return

	# Check immediate overworld interactions
	_check_shard_collection()
	_check_minion_skirmish()
	_check_hazard_observation(delta)

	# AI Navigation Tick
	ai_tick_timer += delta
	if ai_tick_timer >= ai_tick_interval:
		ai_tick_timer = 0.0
		_step_ai_movement()

func _step_ai_movement() -> void:
	var dest: Vector2i = _resolve_action_destination()
	dest = _apply_bridge_safety_detour(dest)

	if dest == grid_pos:
		return

	var res: Dictionary = astar_solver.search(grid_manager, grid_pos, dest)
	var path: Array = res.get("path", [])
	if path.size() > 1:
		var next_tile: Vector2i = path[1]
		last_dir = next_tile - grid_pos
		grid_pos = next_tile
		target_world_pos = grid_manager.grid_to_world(grid_pos)

func _resolve_action_destination() -> Vector2i:
	# Priority 1: If HP is critical and command is retreat_to_player
	if current_action == "retreat_to_player":
		return _get_safe_player_or_sanctuary_pos()

	# Priority 2: Handoff opportunistic shard pickup when nearby or explicitly requested
	if current_action == "collect_dropped_shards":
		var shard := _find_best_dropped_shard()
		if shard != null:
			current_target_shard = shard
			return shard.grid_pos
		# If no dropped shards right now, fallback to patrolling near assigned zone
		return _get_zone_pos(current_target_zone)

	# Priority 3: Intercept Minion courier
	if current_action == "intercept_courier":
		# Step 1: Go to the instructed sector/zone FIRST before hunting couriers
		if explicit_zone_assigned and not has_reached_assigned_zone:
			var z_pos := _get_zone_pos(current_target_zone)
			var dist_to_z: int = absi(grid_pos.x - z_pos.x) + absi(grid_pos.y - z_pos.y)
			if dist_to_z <= 4:
				has_reached_assigned_zone = true
			else:
				return z_pos

		# Check if a handoff shard appeared very close (<= 4 tiles)
		var near_shard := _find_best_dropped_shard(4)
		if near_shard != null:
			return near_shard.grid_pos

		var target_m := _find_best_minion_to_intercept()
		if target_m != null:
			current_target_minion = target_m
			return target_m.grid_pos
		return _get_zone_pos(current_target_zone)

	# Priority 4: Patrol & Scout
	if current_action == "patrol_and_scout":
		# SOP-3 Handoff: Pick up nearby shattered shard if coordination is enabled
		if message_board and message_board.mas_coordination_enabled:
			var near_shard := _find_best_dropped_shard(5)
			if near_shard != null:
				return near_shard.grid_pos
		var zone_center := _get_zone_pos(current_target_zone)
		var patrol_offset := Vector2i(int(round(cos(pulse_time * 0.7 + ally_index) * 2.0)), int(round(sin(pulse_time * 0.7 + ally_index) * 2.0)))
		var candidate := zone_center + patrol_offset
		if grid_manager and grid_manager.is_valid(candidate.x, candidate.y):
			return candidate
		return zone_center

	# Priority 5: Explicit move_to_zone
	if current_action == "move_to_zone":
		return _get_zone_pos(current_target_zone)

	# Idle / undeployed: stay at current position
	return grid_pos

func _apply_bridge_safety_detour(dest: Vector2i) -> Vector2i:
	if not avoid_bridge_when_warning:
		return dest

	var bridge_dangerous := false
	if hazard_manager and hazard_manager.is_hazard_signal_active():
		bridge_dangerous = true
	elif message_board and message_board.bridge_mid_danger:
		bridge_dangerous = true

	if not bridge_dangerous:
		return dest

	# If destination is on bridge_mid itself, wait just outside the bridge safely
	if dest.x >= 24 and dest.x <= 27 and dest.y >= 29 and dest.y <= 34:
		return Vector2i(25, 36) if grid_pos.y >= 34 else Vector2i(25, 27)

	# If crossing the river (y=29..34), route through West or East Safe Bridge instead of bridge_mid
	var crossing_north := (grid_pos.y > 34 and dest.y < 29)
	var crossing_south := (grid_pos.y < 29 and dest.y > 34)
	if crossing_north or crossing_south:
		var dist_west: int = absi(grid_pos.x - 7)
		var dist_east: int = absi(grid_pos.x - 43)
		var safe_bridge_x := 7 if dist_west <= dist_east else 43
		var target_y := 27 if crossing_north else 36
		if abs(grid_pos.x - safe_bridge_x) > 3:
			return Vector2i(safe_bridge_x, target_y)

	return dest

func _find_best_minion_to_intercept() -> Node2D:
	var best_m: Node2D = null
	var best_score: float = 999999.0

	for m in minions_ref:
		if not is_instance_valid(m) or ("is_defeated" in m and m.is_defeated):
			continue
		if "is_carrier" in m and not m.is_carrier:
			continue

		var m_id: String = m.name
		if message_board and message_board.is_target_claimed_by_other(agent_id, m_id):
			continue

		var dist: float = float(abs(grid_pos.x - m.grid_pos.x) + abs(grid_pos.y - m.grid_pos.y))
		# Keep Ally anchored to its explicitly assigned sector (e.g., detour_east)
		var zone_penalty: float = 0.0
		if explicit_zone_assigned:
			var z_pos := _get_zone_pos(current_target_zone)
			var dist_to_zone: float = float(abs(m.grid_pos.x - z_pos.x) + abs(m.grid_pos.y - z_pos.y))
			if dist_to_zone > 16.0:
				continue
			zone_penalty = dist_to_zone * 1.5
		# Prefer minions actually carrying a shard
		var carrying_bonus: float = -15.0 if ("carried_element" in m and m.carried_element != "") else 0.0
		var score: float = dist + zone_penalty + carrying_bonus
		if score < best_score:
			best_score = score
			best_m = m

	if best_m != null and message_board:
		var m_id := best_m.name
		if claimed_target_id != m_id:
			if message_board.claim_task(agent_id, m_id, "INTERCEPT"):
				claimed_target_id = m_id
				show_emote("⚔", Color(1.0, 0.75, 0.25), 1.6)
	return best_m

func _find_best_dropped_shard(max_range: int = 999) -> Node2D:
	var best_s: Node2D = null
	var best_dist: int = 999999
	for s in dropped_shards_ref:
		if not is_instance_valid(s) or ("is_collected" in s and s.is_collected):
			continue
		var d: int = abs(grid_pos.x - s.grid_pos.x) + abs(grid_pos.y - s.grid_pos.y)
		if d <= max_range and d < best_dist:
			best_dist = d
			best_s = s
	return best_s

func _check_shard_collection() -> void:
	for s in dropped_shards_ref:
		if not is_instance_valid(s) or ("is_collected" in s and s.is_collected):
			continue
		var dist: int = abs(grid_pos.x - s.grid_pos.x) + abs(grid_pos.y - s.grid_pos.y)
		if dist <= 1:
			var elem: String = s.element_type if "element_type" in s else "Flame"
			s.is_collected = true
			if s.has_method("queue_free"):
				s.queue_free()
			dropped_shards_ref.erase(s)

			heal_hp(SHARD_HEAL_AMOUNT)
			show_emote("✦", Color(0.4, 1.0, 0.6), 1.8)
			if message_board:
				message_board.notify_shard_secured(agent_id, elem)
			collected_shard.emit(self, elem)
			break

func _check_minion_skirmish() -> void:
	if skirmish_cooldown > 0.0:
		return

	for m in minions_ref:
		if not is_instance_valid(m) or ("is_defeated" in m and m.is_defeated):
			continue
		var dist: int = abs(grid_pos.x - m.grid_pos.x) + abs(grid_pos.y - m.grid_pos.y)
		if dist <= 1:
			var has_shard: bool = ("carried_element" in m and m.carried_element != "")
			var stunned_already: bool = ("wait_timer" in m and m.wait_timer > 0.2)
			if has_shard and not stunned_already:
				skirmish_cooldown = SKIRMISH_COOLDOWN
				var dropped_elem: String = m.carried_element
				if m.has_method("on_intercepted_by_ally"):
					m.on_intercepted_by_ally(self)
				take_damage(SKIRMISH_DAMAGE, "Skirmish vs %s" % m.name)
				show_emote("⚔", Color(1.0, 0.55, 0.2), 1.5)
				if message_board:
					message_board.release_task(agent_id, m.name)
					message_board.notify_handoff_shard(agent_id, m.grid_pos, dropped_elem)
				claimed_target_id = ""
				intercepted_minion.emit(self, m, dropped_elem)
				break

func _check_hazard_observation(delta: float) -> void:
	if not hazard_manager or not message_board:
		return
	scout_report_timer -= delta
	if scout_report_timer > 0.0:
		return

	var dist_to_bridge: int = absi(grid_pos.x - 25) + absi(grid_pos.y - 31)
	if dist_to_bridge <= 10:
		if hazard_manager.current_phase != StochasticHazardManager.HazardPhase.DORMANT:
			if not message_board.bridge_mid_danger:
				scout_report_timer = 2.0
				show_emote("!", Color(1.0, 0.4, 0.1), 2.0)
				message_board.post_message(
					agent_id,
					"[WARN] bridge_mid terdeteksi WARNING/ERUPTION (W=1)! Gunakan jalur memutar.",
					AgentMessageBoard.MsgType.WARN
				)
		elif message_board.bridge_mid_danger and hazard_manager.current_phase == StochasticHazardManager.HazardPhase.DORMANT:
			scout_report_timer = 2.0
			message_board.clear_bridge_danger(agent_id)

func on_hazard_eruption_hit(tile: Vector2i) -> void:
	if not is_deployed or is_recovering or is_disbanding or hazard_cooldown > 0.0:
		return
	hazard_cooldown = HAZARD_COOLDOWN
	show_emote("!", Color(1.0, 0.2, 0.1), 2.0)

	# Knockback off the bridge to nearest safe bank
	var safe_y: int = 35 if grid_pos.y >= 32 else 28
	if grid_manager and grid_manager.is_valid(grid_pos.x, safe_y):
		set_grid_position(Vector2i(grid_pos.x, safe_y))

	hazard_damaged.emit(self, HAZARD_DAMAGE, tile)
	take_damage(HAZARD_DAMAGE, "Erupsi Magma di bridge_mid")

func take_damage(amount: int, reason: String = "Combat") -> void:
	if not is_deployed or is_recovering or is_disbanding:
		return
	current_hp = maxi(0, current_hp - amount)
	_update_hp_ui()
	hp_changed.emit(self, current_hp, MAX_HP)

	# Brief red flash
	if anim_sprite:
		anim_sprite.modulate = Color(1.0, 0.35, 0.35)
		var tw := create_tween()
		tw.tween_property(anim_sprite, "modulate", ALLY_COLORS[ally_index % ALLY_COLORS.size()], 0.25)

	if current_hp <= 0:
		_enter_recovering_state(reason)

func heal_hp(amount: int) -> void:
	if is_recovering or is_disbanding:
		return
	current_hp = mini(MAX_HP, current_hp + amount)
	_update_hp_ui()
	hp_changed.emit(self, current_hp, MAX_HP)

func _enter_recovering_state(reason: String) -> void:
	is_recovering = true
	respawn_timer = RESPAWN_COOLDOWN
	if message_board:
		message_board.release_agent_tasks(agent_id)
		message_board.post_message(
			agent_id,
			"Tumbang (%s)! Memulihkan diri di Sanctuary selama %ds." % [reason, int(RESPAWN_COOLDOWN)],
			AgentMessageBoard.MsgType.WARN
		)
	claimed_target_id = ""
	set_grid_position(sanctuary_pos)
	if anim_sprite:
		if anim_sprite.sprite_frames and anim_sprite.sprite_frames.has_animation("recover"):
			anim_sprite.play("recover")
			anim_sprite.modulate.a = 0.90
		else:
			anim_sprite.modulate.a = 0.35
	if aura_sprite:
		aura_sprite.visible = false
	if recover_label:
		recover_label.visible = true
	knocked_out.emit(self, reason)

func _complete_respawn() -> void:
	is_recovering = false
	current_hp = MAX_HP
	_update_hp_ui()
	_apply_ally_tint()
	if anim_sprite:
		anim_sprite.play("idle_down")
	if aura_sprite:
		aura_sprite.visible = true
	if recover_label:
		recover_label.visible = false
	if message_board:
		message_board.post_message(agent_id, "Pulih kembali di Sanctuary (100 HP) dan siap bertugas!", AgentMessageBoard.MsgType.INFO)
	show_emote("✚", Color(0.3, 1.0, 0.5), 2.0)
	hp_changed.emit(self, current_hp, MAX_HP)
	respawned.emit(self)

func start_farewell_fly_away() -> void:
	is_disbanding = true
	process_mode = Node.PROCESS_MODE_ALWAYS
	if message_board:
		message_board.release_agent_tasks(agent_id)
	if recover_label:
		recover_label.visible = false
	show_emote("✦", Color(1.0, 0.9, 0.3), 2.5)

	# T5-A3: Spawn radiant spectral wings ascension VFX behind Ally
	var wings_tex: Texture2D = load("res://assets/sprites/effects/vfx_ally_ascend.png")
	if wings_tex:
		var wings := AnimatedSprite2D.new()
		wings.name = "AscendWingsVFX"
		var wframes := SpriteFrames.new()
		wframes.add_animation("ascend")
		wframes.set_animation_loop("ascend", true)
		wframes.set_animation_speed("ascend", 8.0)
		for col in range(4):
			wframes.add_frame("ascend", _slice_texture(wings_tex, col, 0, 4, 1))
		wings.sprite_frames = wframes
		wings.scale = Vector2(0.95, 0.95)
		wings.position = Vector2(0, -10)
		wings.z_index = -1
		add_child(wings)
		wings.play("ascend")

	var tw := create_tween()
	tw.set_parallel(true)
	tw.tween_property(self, "position:y", position.y - 160.0, 1.3).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_IN)
	tw.tween_property(self, "modulate:a", 0.0, 1.3)
	tw.chain().tween_callback(queue_free)

func show_emote(symbol: String, color: Color, duration: float = 1.5) -> void:
	emote_timer = duration
	var frame_idx := -1
	match symbol:
		"!":
			frame_idx = 0
		"⚔":
			frame_idx = 1
		"💬":
			frame_idx = 2
		"✦":
			frame_idx = 3

	if emote_sprite and emote_sprite.texture and frame_idx >= 0:
		emote_sprite.region_rect = Rect2(frame_idx * 32, 0, 32, 32)
		emote_sprite.visible = true
		if emote_label:
			emote_label.visible = false
	elif emote_label:
		emote_label.text = symbol
		emote_label.add_theme_color_override("font_color", color)
		emote_label.visible = true
		if emote_sprite:
			emote_sprite.visible = false

func _get_zone_pos(zone_name: String) -> Vector2i:
	if zone_name == "sanctuary":
		return sanctuary_pos
	if ZONE_COORDS.has(zone_name):
		return ZONE_COORDS[zone_name]
	return sanctuary_pos

func _get_safe_player_or_sanctuary_pos() -> Vector2i:
	# Only follow Player's live position if Player explicitly asked to follow/escort
	var low_note := active_note.to_lower()
	if low_note.find("ikut") != -1 or low_note.find("follow") != -1 or low_note.find("kawal") != -1:
		if is_instance_valid(player) and ("grid_pos" in player):
			var p_pos: Vector2i = player.grid_pos
			if p_pos.y > 34:
				return p_pos
	return sanctuary_pos

func _setup_animations() -> void:
	if not anim_sprite:
		return
	var frames := SpriteFrames.new()
	for dir_name in ["down", "up", "left"]:
		frames.add_animation("idle_" + dir_name)
		frames.set_animation_loop("idle_" + dir_name, true)
		frames.set_animation_speed("idle_" + dir_name, 6.0)

		frames.add_animation("run_" + dir_name)
		frames.set_animation_loop("run_" + dir_name, true)
		frames.set_animation_speed("run_" + dir_name, 9.0)

	var idle_tex: Texture2D = load("res://assets/sprites/characters/ally/ally_idle.png")
	var run_tex: Texture2D = load("res://assets/sprites/characters/ally/ally_run.png")
	if not idle_tex:
		idle_tex = load("res://assets/sprites/characters/player/player_idle.png")
	if not run_tex:
		run_tex = load("res://assets/sprites/characters/player/player_run.png")
	if idle_tex and run_tex:
		var dirs_order := ["down", "up", "left"]
		for row in range(3):
			for col in range(4):
				frames.add_frame("idle_" + dirs_order[row], _slice_texture(idle_tex, col, row, 4, 4))
				frames.add_frame("run_" + dirs_order[row], _slice_texture(run_tex, col, row, 4, 4))

	var rec_tex: Texture2D = load("res://assets/sprites/characters/ally/ally_recover.png")
	if rec_tex:
		frames.add_animation("recover")
		frames.set_animation_loop("recover", true)
		frames.set_animation_speed("recover", 2.0)
		frames.add_frame("recover", rec_tex)

	anim_sprite.sprite_frames = frames
	anim_sprite.play("idle_down")
	anim_sprite.scale = Vector2(0.42, 0.42)
	_apply_ally_tint()

func _apply_ally_tint() -> void:
	if anim_sprite:
		anim_sprite.modulate = ALLY_COLORS[ally_index % ALLY_COLORS.size()]
		anim_sprite.modulate.a = 1.0

func _setup_aura() -> void:
	if not aura_sprite:
		return
	var aura_tex: Texture2D = load("res://assets/sprites/ui/effects/aura_ally.png")
	if not aura_tex:
		aura_tex = load("res://assets/sprites/ui/effects/aura_player.png")
	if aura_tex:
		aura_sprite.texture = aura_tex
	var c := ALLY_COLORS[ally_index % ALLY_COLORS.size()]
	aura_sprite.modulate = Color(c.r, c.g, c.b, 0.72)
	aura_sprite.scale = Vector2(0.28, 0.28)
	aura_sprite.position = Vector2(0, 8)
	aura_sprite.z_index = -1

func _setup_overlay_ui() -> void:
	name_label = Label.new()
	name_label.text = agent_id
	name_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	name_label.position = Vector2(-24, -34)
	name_label.size = Vector2(48, 12)
	name_label.add_theme_font_size_override("font_size", 8)
	name_label.add_theme_color_override("font_color", ALLY_COLORS[ally_index % ALLY_COLORS.size()])
	name_label.add_theme_color_override("font_shadow_color", Color(0, 0, 0, 0.95))
	name_label.add_theme_constant_override("shadow_offset_x", 1)
	name_label.add_theme_constant_override("shadow_offset_y", 1)
	name_label.z_index = 10
	add_child(name_label)

	hp_bar_bg = ColorRect.new()
	hp_bar_bg.color = Color(0.1, 0.1, 0.14, 0.85)
	hp_bar_bg.position = Vector2(-14, -22)
	hp_bar_bg.size = Vector2(28, 4)
	hp_bar_bg.z_index = 10
	add_child(hp_bar_bg)

	hp_bar_fill = ColorRect.new()
	hp_bar_fill.color = Color(0.2, 0.9, 1.0, 0.95)
	hp_bar_fill.position = Vector2(-13, -21)
	hp_bar_fill.size = Vector2(26, 2)
	hp_bar_fill.z_index = 11
	add_child(hp_bar_fill)

	emote_sprite = Sprite2D.new()
	emote_sprite.name = "EmoteBubbleSprite"
	var bubbles_tex: Texture2D = load("res://assets/sprites/ui/effects/ally_emote_bubbles.png")
	if bubbles_tex:
		emote_sprite.texture = bubbles_tex
		emote_sprite.region_enabled = true
		emote_sprite.region_rect = Rect2(0, 0, 32, 32)
	emote_sprite.position = Vector2(15, -31)
	emote_sprite.scale = Vector2(0.65, 0.65)
	emote_sprite.visible = false
	emote_sprite.z_index = 12
	add_child(emote_sprite)

	emote_label = Label.new()
	emote_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	emote_label.position = Vector2(10, -34)
	emote_label.size = Vector2(20, 16)
	emote_label.add_theme_font_size_override("font_size", 11)
	emote_label.visible = false
	emote_label.z_index = 12
	add_child(emote_label)

	recover_label = Label.new()
	recover_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	recover_label.position = Vector2(-36, -46)
	recover_label.size = Vector2(72, 12)
	recover_label.add_theme_font_size_override("font_size", 8)
	recover_label.add_theme_color_override("font_color", Color(1.0, 0.45, 0.35))
	recover_label.add_theme_color_override("font_shadow_color", Color(0, 0, 0, 0.95))
	recover_label.add_theme_constant_override("shadow_offset_x", 1)
	recover_label.add_theme_constant_override("shadow_offset_y", 1)
	recover_label.visible = false
	recover_label.z_index = 12
	add_child(recover_label)

func _update_hp_ui() -> void:
	if not hp_bar_fill:
		return
	var ratio := clampf(float(current_hp) / float(MAX_HP), 0.0, 1.0)
	hp_bar_fill.size.x = 26.0 * ratio
	if ratio > 0.5:
		hp_bar_fill.color = Color(0.2, 0.9, 1.0, 0.95)
	elif ratio > 0.25:
		hp_bar_fill.color = Color(1.0, 0.78, 0.2, 0.95)
	else:
		hp_bar_fill.color = Color(1.0, 0.25, 0.25, 0.95)

func _slice_texture(tex: Texture2D, col: int, row: int, total_cols: int, total_rows: int) -> AtlasTexture:
	var atlas := AtlasTexture.new()
	atlas.atlas = tex
	var frame_w := tex.get_width() / float(total_cols)
	var frame_h := tex.get_height() / float(total_rows)
	atlas.region = Rect2(col * frame_w, row * frame_h, frame_w, frame_h)
	return atlas

func _play_anim(state: String, dir: Vector2i) -> void:
	if not anim_sprite:
		return
	var anim_name := "idle_down"
	if dir.y < 0:
		anim_name = state + "_up"
		anim_sprite.flip_h = false
	elif dir.y > 0:
		anim_name = state + "_down"
		anim_sprite.flip_h = false
	elif dir.x < 0:
		anim_name = state + "_left"
		anim_sprite.flip_h = false
	elif dir.x > 0:
		anim_name = state + "_left"
		anim_sprite.flip_h = true

	if anim_sprite.animation != anim_name:
		anim_sprite.play(anim_name)
