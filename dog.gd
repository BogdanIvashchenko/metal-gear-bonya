# dog.gd
extends CharacterBody2D

enum State { SLEEP, PATROL, SUSPICIOUS, ALERT, CHASE, SEARCH }

@export var initial_state: State = State.PATROL
@export var patrol_speed: float = 50.0
@export var chase_speed: float = 85.0
@export var sleep_time: float = 3.0
@export var patrol_path: NodePath
@export var view_distance: float = 160.0
@export var view_angle_deg: float = 90.0
@export var hearing_radius: float = 140.0
@export var suspicion_time: float = 1.5
@export var search_time: float = 3.0

# Паузы
@export var patrol_wait_min: float = 0.4
@export var patrol_wait_max: float = 1.2
@export var alert_pause: float = 0.35
@export var lost_pause: float = 0.5
@export var attack_pause: float = 0.2

# Ближний бой (врага)
@export var melee_range: float = 32.0
@export var melee_angle_deg: float = 70.0
@export var attack_damage: int = 26
@export var attack_cooldown: float = 0.90
@export var lunge_pixels: float = 12.0
@export var lunge_time: float = 0.08

# hitstop
@export var hitstop_on_hit: float = 0.06
@export var flash_time: float = 0.08

# Покачивание
@export var wobble_amplitude: float = 0.10
@export var wobble_speed_factor: float = 0.010

var current_state: State
var current_patrol_index: int = 0
var patrol_points: Array[Node] = []
var facing: Vector2 = Vector2.RIGHT
var investigate_point: Vector2 = Vector2.ZERO
var suspicion_timer: float = 0.0
var last_known_player_pos: Vector2 = Vector2.ZERO
var lost_vision_timer: float = 0.0

# Паузы
var _wait_timer: float = 0.0
var _state_pause: float = 0.0
var _attack_cd: float = 0.0

var _hitstop_timer: float = 0.0
var _flash_mats: Array[ShaderMaterial] = []
var _flash_shader: Shader

# Спрайты-направления
@onready var sprite_front: Sprite2D = $SpriteFront as Sprite2D
@onready var sprite_back:  Sprite2D = $SpriteBack  as Sprite2D
@onready var sprite_left:  Sprite2D = $SpriteLeft  as Sprite2D
@onready var sprite_right: Sprite2D = $SpriteRight as Sprite2D
var sprites: Dictionary[String, Sprite2D]
var facing_label: String = "right"

@onready var ray: RayCast2D = $SightRay as RayCast2D
@onready var ex_orange: Node = $"ExclaOrange"
@onready var ex_red: Node = $"ExclaRed"
@onready var health: Health = $Health as Health
@onready var colshape: CollisionShape2D = $CollisionShape2D as CollisionShape2D

# Sounds
@onready var steps_player: AudioStreamPlayer2D = $Footsteps as AudioStreamPlayer2D
@onready var sfx_player:   AudioStreamPlayer2D = $SFX as AudioStreamPlayer2D

@export var footstep_streams: Array[AudioStream] = []
@export var step_pitch_rand: float = 0.06
@export var step_vol_rand_db: float = 1.5
@export var step_interval_patrol: float = 0.38
@export var step_interval_chase: float = 0.28
@export var step_vol_db_initial: float = -8.0

@export var sfx_hit: AudioStream   # по врагу попали (когда он получил урон)
@export var sfx_ko:  AudioStream   # оглушение сзади
var _step_timer: float = 0.0
var _was_backstabbed: bool = false

@export var step_dist_patrol: float = 20.0
@export var step_dist_chase:  float = 16.0

var _step_accum: float = 0.0
var _prev_pos: Vector2

var player: Node2D = null
var _active: bool = true

func _ready() -> void:
	add_to_group("dogs")
	current_state = initial_state
	_prev_pos = global_position
	if steps_player:
		steps_player.max_polyphony = 4

	# Патрульные точки
	if patrol_path != NodePath():
		var node: Node = get_node_or_null(patrol_path)
		if node:
			patrol_points = node.get_children()
		else:
			push_error("Не найден patrol_path: %s" % String(patrol_path))
	else:
		push_warning("patrol_path не задан")

	player = get_tree().get_first_node_in_group("player") as Node2D

	sprites = {
		"front": sprite_front,
		"back":  sprite_back,
		"left":  sprite_left,
		"right": sprite_right
	}
	_show_sprite(facing_label)
	_set_icons(false, false)

	
	_setup_flash_materials()
	if health:
		health.died.connect(_on_died)
		health.damaged.connect(_on_damaged)

	match current_state:
		State.SLEEP:
			velocity = Vector2.ZERO
			_set_sprites_modulate(Color.GRAY)
			await get_tree().create_timer(sleep_time).timeout
			wake_up()
		State.PATROL:
			if patrol_points.size() > 0:
				global_position = (patrol_points[0] as Node2D).global_position

func is_active() -> bool:
	return _active

func get_facing_vector() -> Vector2:
	return facing.normalized()

func wake_up() -> void:
	_set_sprites_modulate(Color.WHITE)
	current_state = State.PATROL

func _physics_process(delta: float) -> void:
	if not _active:
		return
	
	# HITSTOP: локальная «заморозка»
	if _hitstop_timer > 0.0:
		_hitstop_timer = max(0.0, _hitstop_timer - delta)
		velocity = Vector2.ZERO
		move_and_slide()
		_update_visuals(false)
		return

	# таймеры
	if _attack_cd > 0.0: _attack_cd = max(0.0, _attack_cd - delta)
	if _state_pause > 0.0: _state_pause = max(0.0, _state_pause - delta)
	if _wait_timer > 0.0: _wait_timer = max(0.0, _wait_timer - delta)

	var moved: float = (global_position - _prev_pos).length()
	_prev_pos = global_position

	var moving := velocity.length() > 1.0
	if moving:
		var step_dist := step_dist_chase if (current_state == State.CHASE) else step_dist_patrol
		_step_accum += moved
		if _step_accum >= step_dist:
			_step_accum -= step_dist + randf_range(-1.0, 1.0)
			_play_footstep()
			_step_accum = 0.0
	else:
		_step_accum = 0.0

	match current_state:
		State.SLEEP:
			_update_visuals(false)
			return

		State.PATROL:
			_do_patrol(delta)
			_sense_perception(delta)

		State.SUSPICIOUS:
			_do_suspicious(delta)
			_sense_perception(delta)

		State.ALERT:
			if _state_pause > 0.0:
				velocity = Vector2.ZERO
				move_and_slide()
				_update_visuals(false)
			else:
				current_state = State.CHASE

		State.CHASE:
			_do_chase(delta)
			_sense_perception(delta)

		State.SEARCH:
			_do_search(delta)
			_sense_perception(delta)

	_update_visuals(velocity.length_squared() > 0.01)

func _play_footstep() -> void:
	if footstep_streams.is_empty() or steps_player == null:
		return
	var idx := randi() % footstep_streams.size()
	steps_player.stream = footstep_streams[idx]
	steps_player.pitch_scale = 1.0 + randf_range(-step_pitch_rand, step_pitch_rand)
	steps_player.volume_db = step_vol_db_initial + randf_range(-step_vol_rand_db, step_vol_rand_db)
	steps_player.play()

# -------- Поведения --------
func _do_patrol(delta: float) -> void:
	if patrol_points.size() == 0:
		velocity = Vector2.ZERO
		move_and_slide()
		return

	if _wait_timer > 0.0:
		velocity = Vector2.ZERO
		move_and_slide()
		return

	var target_point: Vector2 = (patrol_points[current_patrol_index] as Node2D).global_position
	var dir: Vector2 = (target_point - global_position)
	var dist: float = dir.length()
	if dist > 0.001:
		dir /= dist
		velocity = dir * patrol_speed
		move_and_slide()
		if dir.length() > 0.1:
			facing = dir

	if dist <= 4.0:
		# пауза на точке
		_wait_timer = randf_range(patrol_wait_min, patrol_wait_max)
		current_patrol_index = (current_patrol_index + 1) % patrol_points.size()

func _do_suspicious(delta: float) -> void:
	var dir: Vector2 = (investigate_point - global_position)
	var dist: float = dir.length()
	if dist > 0.001:
		dir /= dist
		velocity = dir * patrol_speed
		move_and_slide()
		if dir.length() > 0.1:
			facing = dir

	_set_icons(true, false)
	if dist <= 6.0:
		suspicion_timer += delta
		if suspicion_timer >= suspicion_time:
			suspicion_timer = 0.0
			_set_icons(false, false)
			current_state = State.PATROL

func _do_chase(delta: float) -> void:
	if not is_instance_valid(player):
		current_state = State.SEARCH
		_state_pause = lost_pause   # пауза при внезапной потере
		return

	var vec: Vector2 = (player.global_position - global_position)
	var dist: float = vec.length()
	if dist > 0.001:
		var dir: Vector2 = vec / dist
		# попытка удара вблизи
		if dist <= melee_range and _attack_cd <= 0.0:
			var cos_half: float = cos(deg_to_rad(melee_angle_deg * 0.5))
			if facing.normalized().dot(dir) >= cos_half:
				_attack_player()
				return

		velocity = dir * chase_speed
		move_and_slide()
		if dir.length() > 0.1:
			facing = dir

func _do_search(delta: float) -> void:
	if _state_pause > 0.0:
		velocity = Vector2.ZERO
		move_and_slide()
		return

	var dir: Vector2 = (last_known_player_pos - global_position)
	var dist: float = dir.length()
	if dist > 0.001:
		dir /= dist
		velocity = dir * patrol_speed
		move_and_slide()
		if dir.length() > 0.1:
			facing = dir

	lost_vision_timer += delta
	if lost_vision_timer >= search_time:
		lost_vision_timer = 0.0
		_set_icons(false, false)
		current_state = State.PATROL

# -------- Восприятие --------
func _sense_perception(delta: float) -> void:
	if not is_instance_valid(player):
		return

	if _can_see_player():
		last_known_player_pos = player.global_position
		lost_vision_timer = 0.0
		if current_state in [State.PATROL, State.SUSPICIOUS, State.SEARCH]:
			current_state = State.ALERT
			_state_pause = alert_pause     # пауза на "!"
			_set_icons(false, true)
		return
	else:
		if current_state == State.CHASE:
			lost_vision_timer += delta
			if lost_vision_timer >= 0.6:
				current_state = State.SEARCH
				_set_icons(true, false)    # оранжевый во время поиска
				_state_pause = lost_pause
				lost_vision_timer = 0.0

func _can_see_player() -> bool:
	var to_player: Vector2 = player.global_position - global_position
	var dist: float = to_player.length()
	if dist > view_distance:
		return false
	if dist > 0.001:
		var dir: Vector2 = to_player / dist
		var half_angle: float = deg_to_rad(view_angle_deg * 0.5)
		var cos_threshold: float = cos(half_angle)
		var dotp: float = facing.normalized().dot(dir)
		if dotp < cos_threshold:
			return false
	ray.enabled = true
	ray.target_position = to_player
	ray.force_raycast_update()
	var seen: bool = false
	if ray.is_colliding():
		var col: Object = ray.get_collider()
		if col == player:
			seen = true
	ray.enabled = false
	return seen

# -------- Удары врага --------
func _attack_player() -> void:
	_attack_cd = attack_cooldown
	_state_pause = attack_pause

	# "дёрг" активного спрайта
	var label: String = _dir_to_facing_label(facing)
	var active: Sprite2D = sprites[label]
	var offset: Vector2 = facing.normalized() * lunge_pixels
	active.position += offset

	# урон игроку, если рядом
	if is_instance_valid(player):
		var dist: float = (player.global_position - global_position).length()
		if dist <= melee_range + 2.0:
			var ph: Health = player.get_node_or_null("Health") as Health
			if ph:
				ph.take_damage(attack_damage)
				print("Player took damage")

	await get_tree().create_timer(lunge_time).timeout
	active.position -= offset

# -------- Слух --------
func hear_sound(origin: Vector2) -> void:
	if global_position.distance_to(origin) <= hearing_radius:
		if current_state in [State.PATROL, State.SLEEP, State.SEARCH]:
			investigate_point = origin
			suspicion_timer = 0.0
			current_state = State.SUSPICIOUS

# -------- Индикация и финал --------
func _on_died() -> void:
	_active = false
	velocity = Vector2.ZERO
	_set_icons(false, false)
	if colshape: colshape.disabled = true
	_set_sprites_modulate(Color(0.7, 0.7, 0.7, 1.0))
	set_physics_process(false)

	if _was_backstabbed and sfx_ko and sfx_player:
		sfx_player.stop()
		sfx_player.stream = sfx_ko
		sfx_player.play()
		
	_set_sprite_lay()
#func _on_died() -> void:
	## "вырублен": останавливаем, отключаем коллизию, делаем серым
	#_active = false
	#velocity = Vector2.ZERO
	#_set_icons(false, false)
	#if colshape: colshape.disabled = true
	##_set_sprites_modulate(Color(0.7, 0.7, 0.7, 1.0))
	##_set_sprites_modulate(Color(0.7, 0.7, 0.7, 0.1))
	#_set_sprite_lay()
	#set_physics_process(false)
	##delete perm?
	##queue_free()

func _set_icons(orange: bool, red: bool) -> void:
	if ex_orange: ex_orange.visible = orange
	if ex_red:    ex_red.visible = red

# -------- Визуал --------
func _dir_to_facing_label(dir: Vector2) -> String:
	if absf(dir.x) > absf(dir.y):
		return "right" if dir.x > 0.0 else "left"
	else:
		return "front" if dir.y > 0.0 else "back"

func _show_sprite(name: String) -> void:
	for k: String in sprites.keys():
		var s: Sprite2D = sprites[k]
		s.visible = (k == name)
		if not s.visible:
			s.rotation = 0.0
			s.position = Vector2.ZERO

func _apply_wobble(moving: bool) -> void:
	for s: Sprite2D in sprites.values():
		s.rotation = 0.0
	var active: Sprite2D = sprites[facing_label]
	if moving:
		active.rotation = sin(Time.get_ticks_msec() * wobble_speed_factor) * wobble_amplitude
	else:
		active.rotation = 0.0

func _set_sprites_modulate(color: Color) -> void:
	for s: Sprite2D in sprites.values():
		s.modulate = color

func _set_sprite_lay() -> void:
	for s: Sprite2D in sprites.values():
		s.rotate(1.57)

func _update_visuals(moving: bool) -> void:
	if facing.length_squared() > 0.0:
		var new_label: String = _dir_to_facing_label(facing)
		if new_label != facing_label:
			facing_label = new_label
			_show_sprite(facing_label)
	_apply_wobble(moving)


# Обработчик урона:
func _on_damaged(amount: int, new_hp: int) -> void:
	_apply_hitstop(hitstop_on_hit)
	_flash_all(flash_time)
	if sfx_hit and sfx_player:
		sfx_player.stop()
		sfx_player.stream = sfx_hit
		sfx_player.pitch_scale = randf_range(0.98, 1.02)
		sfx_player.play()

func on_backstabbed() -> void:
	_was_backstabbed = true

func _apply_hitstop(duration: float) -> void:
	_hitstop_timer = max(_hitstop_timer, duration)

# Flash-шейдер (аналогично игроку):
func _setup_flash_materials() -> void:
	_flash_mats.clear()
	_flash_shader = Shader.new()
	_flash_shader.code = """
		shader_type canvas_item;
		uniform float flash = 0.0;
		void fragment() {
			vec4 c = texture(TEXTURE, UV);
			COLOR = mix(c, vec4(1.0, 1.0, 1.0, c.a), clamp(flash, 0.0, 1.0));
		}
	"""
	for s: Sprite2D in sprites.values():
		var m := ShaderMaterial.new()
		m.shader = _flash_shader
		s.material = m
		_flash_mats.append(m)

func _flash_all(duration: float) -> void:
	var tw: Tween = create_tween().set_parallel(true)
	for m: ShaderMaterial in _flash_mats:
		m.set_shader_parameter("flash", 1.0)
		tw.tween_property(m, "shader_parameter/flash", 0.0, duration)




#extends CharacterBody2D
#
#enum State { SLEEP, PATROL, SUSPICIOUS, ALERT, CHASE, SEARCH }
#
#@export var initial_state: State = State.PATROL
#@export var patrol_speed: float = 50.0
#@export var chase_speed: float = 85.0
#@export var sleep_time: float = 3.0
#@export var patrol_path: NodePath
#@export var view_distance: float = 160.0
#@export var view_angle_deg: float = 90.0   # ширина конуса
#@export var hearing_radius: float = 140.0
#@export var suspicion_time: float = 1.5
#@export var search_time: float = 3.0
#
## Параметры «покачивания» активного спрайта
#@export var wobble_amplitude: float = 0.10       # радианы (~5.7°)
#@export var wobble_speed_factor: float = 0.010   # множитель для Time.get_ticks_msec()
#
#var current_state: State
#var current_patrol_index: int = 0
#var patrol_points: Array[Node] = []    # внешние Marker2D
#var facing: Vector2 = Vector2.RIGHT    # направление взгляда (вектор)
#var investigate_point: Vector2 = Vector2.ZERO
#var suspicion_timer: float = 0.0
#var last_known_player_pos: Vector2 = Vector2.ZERO
#var lost_vision_timer: float = 0.0
#
## --- Спрайты по направлениям ---
#@onready var sprite_front: Sprite2D = $SpriteFront as Sprite2D
#@onready var sprite_back:  Sprite2D = $SpriteBack  as Sprite2D
#@onready var sprite_left:  Sprite2D = $SpriteLeft  as Sprite2D
#@onready var sprite_right: Sprite2D = $SpriteRight as Sprite2D
#var sprites: Dictionary[String, Sprite2D]
#var facing_label: String = "right"  # "front" | "back" | "left" | "right"
#
## Прочее
#@onready var ray: RayCast2D = $SightRay as RayCast2D
#@onready var ex_orange: Node = $"ExclaOrange"
#@onready var ex_red: Node = $"ExclaRed"
#var player: Node2D = null
#
#func _ready() -> void:
	#add_to_group("dogs")
	#current_state = initial_state
#
	## Точки патруля (внешний контейнер с Marker2D)
	#if patrol_path != NodePath():
		#var node: Node = get_node_or_null(patrol_path)
		#if node:
			#patrol_points = node.get_children()
		#else:
			#push_error("Не найден patrol_path: %s" % String(patrol_path))
	#else:
		#push_warning("patrol_path не задан")
#
	## Игрок
	#player = get_tree().get_first_node_in_group("player") as Node2D
#
	## Словарь спрайтов
	#sprites = {
		#"front": sprite_front,
		#"back":  sprite_back,
		#"left":  sprite_left,
		#"right": sprite_right
	#}
	#_show_sprite(facing_label)
	#_set_sprites_modulate(Color.WHITE)
	#_set_icons(false, false)
#
	#match current_state:
		#State.SLEEP:
			#velocity = Vector2.ZERO
			#_set_sprites_modulate(Color.GRAY)
			#await get_tree().create_timer(sleep_time).timeout
			#wake_up()
		#State.PATROL:
			#if patrol_points.size() > 0:
				#global_position = (patrol_points[0] as Node2D).global_position
#
#func wake_up() -> void:
	#_set_sprites_modulate(Color.WHITE)
	#current_state = State.PATROL
#
#func _physics_process(delta: float) -> void:
	#match current_state:
		#State.SLEEP:
			#_update_visuals(false) # стоим, но обновим спрайт/качание
			#return
#
		#State.PATROL:
			#_do_patrol(delta)
			#_sense_perception(delta)
#
		#State.SUSPICIOUS:
			#_do_suspicious(delta)
			#_sense_perception(delta)
#
		#State.ALERT:
			## краткая фаза для показа красного «!», затем погоня
			#_set_icons(false, true)
			#current_state = State.CHASE
#
		#State.CHASE:
			#_do_chase(delta)
			#_sense_perception(delta)
#
		#State.SEARCH:
			#_do_search(delta)
			#_sense_perception(delta)
#
	#_update_visuals(velocity.length_squared() > 0.01)
#
## ----------------- Поведения -----------------
#func _do_patrol(delta: float) -> void:
	#if patrol_points.size() == 0:
		#velocity = Vector2.ZERO
		#move_and_slide()
		#return
#
	#var target_point: Vector2 = (patrol_points[current_patrol_index] as Node2D).global_position
	#var dir: Vector2 = (target_point - global_position)
	#var dist: float = dir.length()
	#if dist > 0.001:
		#dir /= dist
		#velocity = dir * patrol_speed
		#move_and_slide()
		#if dir.length() > 0.1:
			#facing = dir
#
	#if dist <= 4.0:
		#current_patrol_index = (current_patrol_index + 1) % patrol_points.size()
#
#func _do_suspicious(delta: float) -> void:
	#var dir: Vector2 = (investigate_point - global_position)
	#var dist: float = dir.length()
	#if dist > 0.001:
		#dir /= dist
		#velocity = dir * patrol_speed
		#move_and_slide()
		#if dir.length() > 0.1:
			#facing = dir
#
	#_set_icons(true, false) # оранжевый
	#if dist <= 6.0:
		#suspicion_timer += delta
		#if suspicion_timer >= suspicion_time:
			#suspicion_timer = 0.0
			#_set_icons(false, false)
			#current_state = State.PATROL
#
#func _do_chase(delta: float) -> void:
	#if not is_instance_valid(player):
		#current_state = State.SEARCH
		#return
#
	#var dir: Vector2 = (player.global_position - global_position)
	#var dist: float = dir.length()
	#if dist > 0.001:
		#dir /= dist
		#velocity = dir * chase_speed
		#move_and_slide()
		#if dir.length() > 0.1:
			#facing = dir
#
	#if dist <= 12.0:
		#_catch_player()
#
#func _do_search(delta: float) -> void:
	#var dir: Vector2 = (last_known_player_pos - global_position)
	#var dist: float = dir.length()
	#if dist > 0.001:
		#dir /= dist
		#velocity = dir * patrol_speed
		#move_and_slide()
		#if dir.length() > 0.1:
			#facing = dir
#
	#lost_vision_timer += delta
	#if lost_vision_timer >= search_time:
		#lost_vision_timer = 0.0
		#_set_icons(false, false)
		#current_state = State.PATROL
#
## ----------------- Восприятие -----------------
#func _sense_perception(delta: float) -> void:
	#if not is_instance_valid(player):
		#return
#
	#if _can_see_player():
		#last_known_player_pos = player.global_position
		#lost_vision_timer = 0.0
		#if current_state in [State.PATROL, State.SUSPICIOUS, State.SEARCH]:
			#current_state = State.ALERT
		#return
	#else:
		#if current_state == State.CHASE:
			#lost_vision_timer += delta
			#if lost_vision_timer >= 0.6:
				#current_state = State.SEARCH
				#_set_icons(true, false) # оранжевый во время поиска
				#lost_vision_timer = 0.0
#
#func _can_see_player() -> bool:
	#var to_player: Vector2 = player.global_position - global_position
#
	## 1) Дистанция
	#var dist: float = to_player.length()
	#if dist > view_distance:
		#return false
#
	## 2) Угол (конус)
	#if dist > 0.001:
		#var dir: Vector2 = to_player / dist
		#var half_angle: float = deg_to_rad(view_angle_deg * 0.5)
		#var cos_threshold: float = cos(half_angle)
		#var dotp: float = facing.normalized().dot(dir)
		#if dotp < cos_threshold:
			#return false
	## если очень близко, угол не отсекаем
#
	## 3) Линия видимости (RayCast2D)
	#ray.enabled = true
	#ray.target_position = to_player              # локально от позиции собаки
	#ray.force_raycast_update()
	#var seen: bool = false
	#if ray.is_colliding():
		#var col: Object = ray.get_collider()
		#if col == player:
			#seen = true
	#ray.enabled = false
	#return seen
#
## ----------------- Слух -----------------
#func hear_sound(origin: Vector2) -> void:
	#if global_position.distance_to(origin) <= hearing_radius:
		#if current_state in [State.PATROL, State.SLEEP, State.SEARCH]:
			#investigate_point = origin
			#suspicion_timer = 0.0
			#current_state = State.SUSPICIOUS
#
## ----------------- Индикация/действия -----------------
#func _catch_player() -> void:
	#print("Кот пойман!")
	#if is_instance_valid(player) and player.has_method("on_caught"):
		#player.on_caught()
#
#func _set_icons(orange: bool, red: bool) -> void:
	#if ex_orange: ex_orange.visible = orange
	#if ex_red:    ex_red.visible = red
#
## ----------------- Визуал (спрайты/качание) -----------------
#func _dir_to_facing_label(dir: Vector2) -> String:
	#if absf(dir.x) > absf(dir.y):
		#return "right" if dir.x > 0.0 else "left"
	#else:
		#return "front" if dir.y > 0.0 else "back"
#
#func _show_sprite(name: String) -> void:
	#for k: String in sprites.keys():
		#var s: Sprite2D = sprites[k]
		#s.visible = (k == name)
		#if not s.visible:
			#s.rotation = 0.0
#
#func _apply_wobble(moving: bool) -> void:
	## Сброс поворота у всех
	#for s: Sprite2D in sprites.values():
		#s.rotation = 0.0
	## Качаем только активный
	#var active: Sprite2D = sprites[facing_label]
	#if moving:
		#active.rotation = sin(Time.get_ticks_msec() * wobble_speed_factor) * wobble_amplitude
	#else:
		#active.rotation = 0.0
#
#func _set_sprites_modulate(color: Color) -> void:
	#for s: Sprite2D in sprites.values():
		#s.modulate = color
#
#func _update_visuals(moving: bool) -> void:
	## Обновить ярлык направления из текущего facing
	#if facing.length_squared() > 0.0:
		#var new_label: String = _dir_to_facing_label(facing)
		#if new_label != facing_label:
			#facing_label = new_label
			#_show_sprite(facing_label)
	#_apply_wobble(moving)




#extends CharacterBody2D
#
#enum State { SLEEP, PATROL, SUSPICIOUS, ALERT, CHASE, SEARCH }
#
#@export var initial_state: State = State.PATROL
#@export var patrol_speed := 50.0
#@export var chase_speed := 85.0
#@export var sleep_time := 3.0
#
#@export var patrol_path: NodePath      # внешний контейнер с Marker2D
#@export var view_distance := 160.0
#@export var view_angle_deg := 90.0     # ширина конуса обзора
#@export var hearing_radius := 140.0
#
#@export var suspicion_time := 1.5      # «задержка» у точки проверки
#@export var search_time := 3.0         # время поиска после потери цели
#
#var current_state: State
#var current_patrol_index := 0
#var patrol_points = []                 # сюда сложим Marker2D (внешние)
#var facing := Vector2.RIGHT            # единичный вектор «взгляда»
#
#var investigate_point := Vector2.ZERO
#var suspicion_timer := 0.0
#
#var last_known_player_pos := Vector2.ZERO
#var lost_vision_timer := 0.0
#
#@onready var sprite: Sprite2D = $Sprite2D
#@onready var ray: RayCast2D = $SightRay
#@onready var ex_orange: Node = $"ExclaOrange"
#@onready var ex_red: Node    = $"ExclaRed"
#
#var player: Node2D = null
#
#func _ready():
	#add_to_group("dogs")
	#current_state = initial_state
#
	## Точки патруля (внешний узел с Marker2D)
	#if patrol_path != null:
		#var node = get_node_or_null(patrol_path)
		#if node:
			#patrol_points = node.get_children()
		#else:
			#push_error("Не найден patrol_path: %s" % patrol_path)
	#else:
		#push_warning("patrol_path не задан")
#
	## Игрок через группу
	#player = get_tree().get_first_node_in_group("player") as Node2D
#
	#_set_icons(false, false)
#
	#match current_state:
		#State.SLEEP:
			#velocity = Vector2.ZERO
			#sprite.modulate = Color.GRAY
			#await get_tree().create_timer(sleep_time).timeout
			#wake_up()
		#State.PATROL:
			#if patrol_points.size() > 0:
				#global_position = patrol_points[0].global_position
#
#func wake_up():
	#sprite.modulate = Color.WHITE
	#current_state = State.PATROL
#
#func _physics_process(delta):
	#match current_state:
		#State.SLEEP:
			#return
#
		#State.PATROL:
			#_do_patrol(delta)
			#_sense_perception(delta)
#
		#State.SUSPICIOUS:
			#_do_suspicious(delta)
			#_sense_perception(delta)
#
		#State.ALERT:
			## краткая фаза для показа красного «!», затем погоня
			#_set_icons(false, true)
			#current_state = State.CHASE
#
		#State.CHASE:
			#_do_chase(delta)
			#_sense_perception(delta)
#
		#State.SEARCH:
			#_do_search(delta)
			#_sense_perception(delta)
#
## ---------- Поведения ----------
#
#func _do_patrol(delta):
	#if patrol_points.size() == 0:
		#velocity = Vector2.ZERO
		#move_and_slide()
		#return
#
	#var target_point: Vector2 = patrol_points[current_patrol_index].global_position
	#var dir := (target_point - global_position)
	#var dist := dir.length()
	#if dist > 0.001:
		#dir /= dist
#
	#velocity = dir * patrol_speed
	#move_and_slide()
#
	#if dir.length() > 0.1:
		#facing = dir
		#sprite.rotation = sin(Time.get_ticks_msec() * 0.01) * 0.1
	#else:
		#sprite.rotation = 0.0
#
	#if dist <= 4.0:
		#current_patrol_index = (current_patrol_index + 1) % patrol_points.size()
#
#func _do_suspicious(delta):
	#var dir := (investigate_point - global_position)
	#var dist := dir.length()
	#if dist > 0.001:
		#dir /= dist
#
	#velocity = dir * patrol_speed
	#move_and_slide()
#
	#if dir.length() > 0.1:
		#facing = dir
		#sprite.rotation = sin(Time.get_ticks_msec() * 0.01) * 0.1
	#else:
		#sprite.rotation = 0.0
#
	#_set_icons(true, false)
#
	#if dist <= 6.0:
		#suspicion_timer += delta
		#if suspicion_timer >= suspicion_time:
			#suspicion_timer = 0.0
			#_set_icons(false, false)
			#current_state = State.PATROL
#
#func _do_chase(delta):
	#if not is_instance_valid(player):
		#current_state = State.SEARCH
		#return
#
	#var dir := (player.global_position - global_position)
	#var dist := dir.length()
	#if dist > 0.001:
		#dir /= dist
#
	#velocity = dir * chase_speed
	#move_and_slide()
#
	#if dir.length() > 0.1:
		#facing = dir
		#sprite.rotation = sin(Time.get_ticks_msec() * 0.01) * 0.1
	#else:
		#sprite.rotation = 0.0
#
	#if dist <= 12.0:
		#_catch_player()
#
#func _do_search(delta):
	#var dir := (last_known_player_pos - global_position)
	#var dist := dir.length()
	#if dist > 0.001:
		#dir /= dist
#
	#velocity = dir * patrol_speed
	#move_and_slide()
#
	#if dir.length() > 0.1:
		#facing = dir
		#sprite.rotation = sin(Time.get_ticks_msec() * 0.01) * 0.1
	#else:
		#sprite.rotation = 0.0
#
	#lost_vision_timer += delta
	#if lost_vision_timer >= search_time:
		#lost_vision_timer = 0.0
		#_set_icons(false, false)
		#current_state = State.PATROL
#
## ---------- Восприятие ----------
#
#func _sense_perception(delta):
	#if not is_instance_valid(player):
		#return
#
	#if _can_see_player():
		#last_known_player_pos = player.global_position
		#lost_vision_timer = 0.0
		#if current_state in [State.PATROL, State.SUSPICIOUS, State.SEARCH]:
			#current_state = State.ALERT
		#return
	#else:
		#if current_state == State.CHASE:
			#lost_vision_timer += delta
			#if lost_vision_timer >= 0.6:
				#current_state = State.SEARCH
				#_set_icons(true, false) # оранжевый во время поиска
				#lost_vision_timer = 0.0
#
#func _can_see_player() -> bool:
	#var to_player := player.global_position - global_position
#
	## 1) Дистанция
	#var dist := to_player.length()
	#if dist > view_distance:
		#return false
#
	## 2) Угол (конус)
	#if dist > 0.001:
		#var dir := to_player / dist
		#var half_angle := deg_to_rad(view_angle_deg * 0.5)
		#var cos_threshold := cos(half_angle)
		#var dot := facing.normalized().dot(dir)
		#if dot < cos_threshold:
			#return false
	#else:
		#return true
#
	## 3) Линия видимости (RayCast2D)
	#ray.enabled = true
	#ray.target_position = to_player   # локально от позиции собаки
	#ray.force_raycast_update()
#
	#var seen := false
	#if ray.is_colliding():
		#var col := ray.get_collider()
		#if col == player:
			#seen = true
#
	#ray.enabled = false
	#return seen
#
## ---------- Слух ----------
#
#func hear_sound(origin: Vector2):
	#if global_position.distance_to(origin) <= hearing_radius:
		#if current_state in [State.PATROL, State.SLEEP, State.SEARCH]:
			#investigate_point = origin
			#suspicion_timer = 0.0
			#current_state = State.SUSPICIOUS
#
## ---------- Действия/индикация ----------
#
#func _catch_player():
	#print("Кот пойман!")
	#if is_instance_valid(player) and player.has_method("on_caught"):
		#player.on_caught()
#
#func _set_icons(orange: bool, red: bool):
	#if ex_orange:
		#ex_orange.visible = orange
	#if ex_red:
		#ex_red.visible = red






#extends CharacterBody2D
#
#enum State { SLEEP, PATROL }
#
#@export var initial_state: State = State.PATROL
#@export var patrol_speed := 50.0
#@export var sleep_time := 3.0
#
#@export var patrol_path: NodePath  # путь к внешнему узлу с патрульными точками
#
#var current_state: State
#var current_patrol_index := 0
#var patrol_points = []
#
#@onready var sprite: Sprite2D = $Sprite2D
#
#func _ready():
	#add_to_group("dogs")
	#current_state = initial_state
#
	## Получаем точки патруля
	#if patrol_path != null:
		#var node = get_node_or_null(patrol_path)
		#if node:
			#patrol_points = node.get_children()
		#else:
			#push_error("Не удалось найти patrol_path: %s" % patrol_path)
	#else:
		#push_warning("patrol_path не задан")
#
	#match current_state:
		#State.SLEEP:
			#velocity = Vector2.ZERO
			#sprite.modulate = Color.GRAY
			#await get_tree().create_timer(sleep_time).timeout
			#wake_up()
		#State.PATROL:
			#if patrol_points.size() > 0:
				#position = patrol_points[0].global_position
#
#func wake_up():
	#print("Собака проснулась")
	#sprite.modulate = Color.WHITE
	#current_state = State.PATROL
#
#func _physics_process(delta):
	#if current_state != State.PATROL:
		#return
#
	#if patrol_points.size() == 0:
		#return
#
	#var target_point: Vector2 = patrol_points[current_patrol_index].global_position
	#var direction = (target_point - global_position).normalized()
#
	#velocity = direction * patrol_speed
	#move_and_slide()
#
	#if direction.length() > 0.1:
		#sprite.rotation = sin(Time.get_ticks_msec() * 0.01) * 0.1
	#else:
		#sprite.rotation = 0
#
	#if global_position.distance_to(target_point) <= 4.0:
		#current_patrol_index = (current_patrol_index + 1) % patrol_points.size()
#
#
#
##extends CharacterBody2D
##
##enum State { SLEEP, PATROL }
##
##@export var initial_state: State = State.PATROL
##@export var patrol_speed := 50.0
##@export var sleep_time := 3.0
##
##var current_state: State
##var current_patrol_index := 0
##
##@onready var patrol_points := $PatrolPoints.get_children()
##@onready var sprite: Sprite2D = $Sprite2D
##
##func _ready():
	##current_state = initial_state
##
	##match current_state:
		##State.SLEEP:
			##velocity = Vector2.ZERO
			##sprite.modulate = Color.GRAY
			##await get_tree().create_timer(sleep_time).timeout
			##wake_up()
		##State.PATROL:
			##if patrol_points.size() > 0:
				##position = patrol_points[0].global_position
##
##func wake_up():
	##print("Собака проснулась")
	##sprite.modulate = Color.WHITE
	##current_state = State.PATROL
##
##func _physics_process(delta):
	##if current_state != State.PATROL:
		##return
##
	##if patrol_points.size() == 0:
		##return
##
	##var target_point: Vector2 = patrol_points[current_patrol_index].global_position
	##var direction = (target_point - global_position).normalized()
##
	##velocity = direction * patrol_speed
	##move_and_slide()
##
	### Покачивание вместо поворота
	##if direction.length() > 0.1:
		##sprite.rotation = sin(Time.get_ticks_msec() * 0.01) * 0.1
	##else:
		##sprite.rotation = 0
##
	### Проверка достижения точки
	##var distance_to_target = global_position.distance_to(target_point)
	##print(global_position)
	##print(target_point)
	##print(distance_to_target)
	##if global_position.distance_to(target_point) <= 32.0:
	###if position.distance_to(target_point) <= 4.0:
		##current_patrol_index = (current_patrol_index + 1) % patrol_points.size()
##
#
#
##extends CharacterBody2D
##
##enum State { SLEEP, PATROL }
##
##@export var initial_state: State = State.PATROL
##@export var patrol_speed := 50.0
##@export var sleep_time := 3.0  # сколько спит, если state = SLEEP
##
##var current_state: State
##var current_patrol_index := 0
##
##@onready var patrol_points := $PatrolPoints.get_children()
##@onready var sprite: Sprite2D = $Sprite2D
##
##func _ready():
	##current_state = initial_state
##
	##match current_state:
		##State.SLEEP:
			##velocity = Vector2.ZERO
			##sprite.modulate = Color.GRAY  # визуальный индикатор сна
			##await get_tree().create_timer(sleep_time).timeout
			##wake_up()
		##State.PATROL:
			##if patrol_points.size() > 0:
				##position = patrol_points[0].global_position
##
##func wake_up():
	##print("Dog wakes up")
	##sprite.modulate = Color.WHITE
	##current_state = State.PATROL
##
##func _physics_process(delta):
	##if current_state != State.PATROL:
		##return
##
	##if patrol_points.size() == 0:
		##return
##
	##var target_point: Vector2 = patrol_points[current_patrol_index].global_position
	##var direction = (target_point - global_position).normalized()
##
	##velocity = direction * patrol_speed
	##move_and_slide()
##
	##if direction.length() > 0.1:
		##sprite.rotation = direction.angle()
##
	##if global_position.distance_to(target_point) < 5:
		##current_patrol_index = (current_patrol_index + 1) % patrol_points.size()
