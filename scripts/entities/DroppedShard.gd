class_name DroppedShardEntity
extends Node2D

## DroppedShardEntity.gd
## Represents an elemental crystal dropped on the overworld ground
## when a courier minion is intercepted by the player or scorched by magma fissures (Tahap 4).

signal collected(shard: DroppedShardEntity, element: String)

var grid_manager: GridManager = null
var grid_pos: Vector2i = Vector2i.ZERO
var element_type: String = "Flame"
var is_collected: bool = false
var is_shattered: bool = false

var sprite: Sprite2D
var shadow: Sprite2D
var float_time: float = 0.0

func initialize(gm: GridManager, pos: Vector2i, elem: String, shattered: bool = false) -> void:
	grid_manager = gm
	grid_pos = pos
	element_type = elem
	is_shattered = shattered
	z_index = 6

	if grid_manager:
		position = grid_manager.grid_to_world(grid_pos)
	else:
		position = Vector2(pos.x * 32 + 16, pos.y * 32 + 16)

	_setup_visuals()

func _setup_visuals() -> void:
	# Subtle ground shadow
	shadow = Sprite2D.new()
	shadow.name = "Shadow"
	var sh_tex = load("res://assets/sprites/map/obstacles/shadow_oval.png")
	if sh_tex:
		shadow.texture = sh_tex
		shadow.scale = Vector2(0.22, 0.12)
		shadow.modulate = Color(0.0, 0.0, 0.0, 0.45)
		shadow.position = Vector2(0, 8)
		add_child(shadow)

	# Floating crystal sprite
	sprite = Sprite2D.new()
	sprite.name = "CrystalSprite"
	var shard_tex: Texture2D = null
	var is_spinning_sheet: bool = false
	var shard_row: int = 0
	var broken_col: int = 0

	if is_shattered:
		var broken_sheet = load("res://assets/sprites/map/obstacles/shards_broken_sheet.png")
		if broken_sheet:
			shard_tex = broken_sheet
			match element_type.to_lower():
				"shadow", "void":
					broken_col = 1
				"blood", "earth", "sanguine":
					broken_col = 2
				_:
					broken_col = 0

	var spinning_sheet = load("res://assets/sprites/map/obstacles/shards_spinning_sheet.png") if shard_tex == null else null
	if shard_tex != null and is_shattered:
		sprite.texture = shard_tex
		sprite.region_enabled = true
		sprite.region_rect = Rect2(broken_col * 32, 0, 32, 32)
		sprite.scale = Vector2(0.95, 0.95)
		sprite.position.y = 2.0
		add_child(sprite)
		return
	elif spinning_sheet:
		shard_tex = spinning_sheet
		is_spinning_sheet = true
		match element_type.to_lower():
			"shadow", "void":
				shard_row = 1
			"blood", "earth", "sanguine":
				shard_row = 2
			_:
				shard_row = 0
	else:
		match element_type.to_lower():
			"shadow", "void":
				shard_tex = load("res://assets/sprites/map/obstacles/shard_shadow.png")
			"blood", "earth", "sanguine":
				shard_tex = load("res://assets/sprites/map/obstacles/shard_blood.png")
			_:
				shard_tex = load("res://assets/sprites/map/obstacles/shard_flame.png")

	if shard_tex:
		sprite.texture = shard_tex
		if is_spinning_sheet:
			sprite.region_enabled = true
			sprite.region_rect = Rect2(0, shard_row * 32, 32, 32)
			sprite.scale = Vector2(1.0, 1.0)
		else:
			sprite.scale = Vector2(0.35, 0.35)
	else:
		var fallback_tex = load("res://assets/sprites/map/obstacles/crystal_dropped.png")
		if not fallback_tex:
			fallback_tex = load("res://assets/sprites/map/obstacles/crystal_small.png")
		if fallback_tex:
			sprite.texture = fallback_tex
			sprite.scale = Vector2(0.7, 0.7)
			match element_type.to_lower():
				"shadow": sprite.modulate = Color(0.7, 0.2, 1.0)
				"blood":  sprite.modulate = Color(1.0, 0.2, 0.2)
				_:        sprite.modulate = Color(1.0, 0.6, 0.1)

	add_child(sprite)

func _process(delta: float) -> void:
	if is_collected:
		return
	float_time += delta * 4.0
	if is_shattered:
		if sprite:
			sprite.position.y = 2.0 + sin(float_time * 0.8) * 1.0
		return
	if sprite:
		sprite.position.y = -6.0 + sin(float_time) * 4.0
		if sprite.region_enabled:
			# Animate 4 frames of spinning shard
			var frame_idx = int(fmod(float_time * 1.5, 4.0))
			var row_y = sprite.region_rect.position.y
			sprite.region_rect = Rect2(frame_idx * 32, row_y, 32, 32)
		else:
			sprite.rotation = sin(float_time * 0.5) * 0.12

func collect() -> void:
	if is_collected:
		return
	is_collected = true
	var tw = create_tween()
	tw.set_parallel(true)
	tw.tween_property(sprite, "scale", Vector2(0.6, 0.6), 0.2)
	tw.tween_property(sprite, "position:y", sprite.position.y - 20.0, 0.25)
	tw.tween_property(sprite, "modulate:a", 0.0, 0.25)
	tw.chain().tween_callback(queue_free)
	collected.emit(self, element_type)

