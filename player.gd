extends CharacterBody2D

@export var move_speed: float = 64.0
@export var meow_radius: float = 128.0

# Параметры покачивания
@export var wobble_amplitude: float = 0.10
@export var wobble_speed_factor: float = 0.010

# БОЙ (баланс)
@export var attack_damage: int = 22
@export var attack_range: float = 40.0
@export var attack_angle_deg: float = 70.0        # фронт игрока (±35°)
@export var backstab_angle_deg: float = 110.0     # «сзади» врага для стелс-КО
@export var attack_cooldown: float = 0.45
@export var lunge_pixels: float = 12.0
@export var lunge_time: float = 0.08

# Hitstop / flash
@export var hitstop_on_hit: float = 0.06          # у получившего урон
@export var hitstop_on_attack_success: float = 0.045  # у атакующего (приятный «клик»)
@export var flash_time: float = 0.08

@onready var meow_area: Area2D = $MeowArea
@onready var health: Health = $Health as Health

@onready var sprite_front: Sprite2D = $SpriteFront as Sprite2D
@onready var sprite_back:  Sprite2D = $SpriteBack  as Sprite2D
@onready var sprite_left:  Sprite2D = $SpriteLeft  as Sprite2D
@onready var sprite_right: Sprite2D = $SpriteRight as Sprite2D
@onready var meow_text: Node = $"Meow"

# --- Sounds ---
@onready var steps_player: AudioStreamPlayer2D = $Footsteps as AudioStreamPlayer2D
@onready var sfx_player:   AudioStreamPlayer2D = $SFX as AudioStreamPlayer2D

@export var footstep_streams: Array[AudioStream] = []   # набор коротких шагов
@export var step_pitch_rand: float = 0.06               # ±6% питч-рандом
@export var step_vol_rand_db: float = 1.5               # ±1.5 dB рандом громкости
@export var step_interval_walk: float = 0.33
@export var step_interval_sneak: float = 0.50

@export var sfx_swing: AudioStream      # звук удара (взмаха)
@export var sfx_hit:   AudioStream      # звук попадания по игроку (когда игрок получает урон)
@export var sfx_ko:    AudioStream      # при стелс-KO (можно пусто)
@export var sfx_meow: AudioStream

# --- шаги (дистанционно) ---
@export var step_dist_walk: float = 32.0   # пикселей на «шаг»
@export var step_dist_sneak: float = 32.0  # реже при крадущемся

var _step_accum: float = 0.0
var _prev_pos: Vector2

var _step_timer: float = 0.0

var sprites: Dictionary[String, Sprite2D]
var facing: String = "front"                 # front/back/left/right
var last_move_dir: Vector2 = Vector2.DOWN
var _can_attack: bool = true

# hitstop локально
var _hitstop_timer: float = 0.0

# flash (шейдер)
var _flash_mats: Array[ShaderMaterial] = []
var _flash_shader: Shader

func _ready() -> void:
	add_to_group("player")
	_prev_pos = global_position
	if steps_player:
		steps_player.max_polyphony = 4

	sprites = {
		"front": sprite_front,
		"back":  sprite_back,
		"left":  sprite_left,
		"right": sprite_right
	}
	_show_sprite(facing)
	_setup_flash_materials()

	if health:
		health.died.connect(_on_player_died)
		health.damaged.connect(_on_player_damaged)

func _physics_process(delta: float) -> void:
	if _hitstop_timer > 0.0:
		_hitstop_timer = max(0.0, _hitstop_timer - delta)
		velocity = Vector2.ZERO
		move_and_slide()
		_apply_wobble(Vector2.ZERO)
		return

	var dir := Vector2(
		Input.get_action_strength("move_right") - Input.get_action_strength("move_left"),
		Input.get_action_strength("move_down")  - Input.get_action_strength("move_up")
	)

	if dir.length_squared() > 0.0:
		dir = dir.normalized()
		last_move_dir = dir
		var new_facing: String = _dir_to_facing(dir)
		if new_facing != facing:
			facing = new_facing
			_show_sprite(facing)

	velocity = dir * move_speed
	move_and_slide()

	_apply_wobble(dir)

	# после move_and_slide()...
	var moved: float = (global_position - _prev_pos).length()
	#print("Player moved = ", moved)
	_prev_pos = global_position

	var is_moving: bool = velocity.length() > 1.0
	if is_moving:
		# если у тебя есть флаг sneaking — подставь его; иначе false
		var sneaking := false
		var step_dist := step_dist_sneak if sneaking else step_dist_walk
		_step_accum += moved
		if _step_accum >= step_dist:
			_step_accum -= step_dist + randf_range(-1.0, 1.0) # чуть‑чуть разброса
			_play_footstep()
			_step_accum = 0.0
	else:
		_step_accum = 0.0

	if Input.is_action_just_pressed("meow"):
		meow()
	if Input.is_action_just_pressed("attack"):
		_attack()

func _play_footstep() -> void:
	if footstep_streams.is_empty() or steps_player == null:
		return
	#print("Playing Player footstep audio")
	var idx := randi() % footstep_streams.size()
	steps_player.stream = footstep_streams[idx]
	steps_player.pitch_scale = 1.0 + randf_range(-step_pitch_rand, step_pitch_rand)
	steps_player.volume_db = randf_range(-step_vol_rand_db, step_vol_rand_db)
	steps_player.play() # не останавливаем предыдущий — пусть доигрывает

func _dir_to_facing(dir: Vector2) -> String:
	if absf(dir.x) > absf(dir.y):
		return "right" if dir.x > 0.0 else "left"
	else:
		return "front" if dir.y > 0.0 else "back"

func _facing_vector() -> Vector2:
	match facing:
		"right": return Vector2.RIGHT
		"left":  return Vector2.LEFT
		"front": return Vector2.DOWN
		"back":  return Vector2.UP
		_:
			return Vector2.DOWN

func _show_sprite(name: String) -> void:
	for k: String in sprites.keys():
		var s: Sprite2D = sprites[k]
		s.visible = (k == name)
		if not s.visible:
			s.rotation = 0.0
			s.position = Vector2.ZERO

func _apply_wobble(move_dir: Vector2) -> void:
	for s: Sprite2D in sprites.values():
		s.rotation = 0.0
	var active: Sprite2D = sprites[facing]
	if move_dir.length_squared() > 0.0:
		active.rotation = sin(Time.get_ticks_msec() * wobble_speed_factor) * wobble_amplitude
	else:
		active.rotation = 0.0

func _attack() -> void:
	if not _can_attack:
		return
	_can_attack = false
	
	if sfx_swing and sfx_player:
		sfx_player.stop()
		sfx_player.stream = sfx_swing
		sfx_player.pitch_scale = randf_range(0.97, 1.03)
		sfx_player.volume_db = 0.0
		sfx_player.play()

	# 1) Визуальный "дёрг"
	var active: Sprite2D = sprites[facing]
	# Диагональ: если есть last_move_dir, использовать её как направление удара
	var attack_dir: Vector2
	if last_move_dir.length_squared() > 0.0:
		attack_dir = last_move_dir.normalized()
	else:
		attack_dir = _facing_vector()
	
	var offset: Vector2 = attack_dir * lunge_pixels
	active.position += offset

	# 2) Хитскан-удар: сектор по attack_dir
	var cos_front: float = cos(deg_to_rad(attack_angle_deg * 0.5))
	var cos_back: float = cos(deg_to_rad(backstab_angle_deg * 0.5))
	var hit_success: bool = false

	for dog in get_tree().get_nodes_in_group("dogs"):
		if not (dog is Node2D):
			continue
		var enemy: Node2D = dog as Node2D
		if enemy.has_method("is_active") and not enemy.is_active():
			continue

		var to_enemy: Vector2 = (enemy.global_position - global_position)
		var dist: float = to_enemy.length()
		if dist <= attack_range and dist > 0.001:
			var dir_to_enemy: Vector2 = to_enemy / dist

			# Попадание по фронту (относительно attack_dir — поддерживает диагональ)
			var front_hit: bool = attack_dir.dot(dir_to_enemy) >= cos_front

			# Стелс-КО: враг не видит и игрок "сзади" врага
			var stealth_ko: bool = false
			if dog.has_method("_can_see_player") and dog.has_method("get_facing_vector"):
				var enemy_sees: bool = dog._can_see_player()
				var enemy_facing: Vector2 = dog.get_facing_vector()
				var behind: bool = enemy_facing.dot((global_position - enemy.global_position).normalized()) <= -cos_back
				stealth_ko = (not enemy_sees) and behind

			if front_hit or stealth_ko:
				var h: Health = enemy.get_node_or_null("Health") as Health
				if h:
					if not h.is_invulnerable():
						hit_success = true
					if stealth_ko:
						if dog.has_method("on_backstabbed"):
							dog.on_backstabbed()
						h.take_damage(h.hp) # нокаут
					else:
						h.take_damage(attack_damage)

	# 3) Вернуть "дёрг"
	await get_tree().create_timer(lunge_time).timeout
	active.position -= offset

	# 4) Hitstop атакующему, если реально попал
	if hit_success:
		_apply_hitstop(hitstop_on_attack_success)

	# КД атаки
	await get_tree().create_timer(attack_cooldown).timeout
	_can_attack = true

func meow() -> void:
	print("Мяу!")
	
	sfx_player.stop()
	sfx_player.stream = sfx_meow
	sfx_player.pitch_scale = randf_range(0.97, 1.03)
	sfx_player.volume_db = -6.0
	sfx_player.play()
	
	meow_text.visible = true
	meow_area.monitoring = true
	for dog in get_tree().get_nodes_in_group("dogs"):
		if dog.has_method("hear_sound"):
			dog.hear_sound(global_position)
	await get_tree().create_timer(0.2).timeout
	meow_area.monitoring = false
	meow_text.visible = false

# --- Hitstop / Flash ---
func _apply_hitstop(duration: float) -> void:
	_hitstop_timer = max(_hitstop_timer, duration)

func _on_player_damaged(amount: int, new_hp: int) -> void:
	_apply_hitstop(hitstop_on_hit)
	_flash_all(flash_time)
	
	if sfx_hit and sfx_player:
		sfx_player.stop()
		sfx_player.stream = sfx_hit
		sfx_player.pitch_scale = randf_range(0.98, 1.02)
		sfx_player.play()

func _setup_flash_materials() -> void:
	_flash_mats.clear()
	_flash_shader = Shader.new()
	_flash_shader.code = """
		shader_type canvas_item;
		uniform float flash = 0.0; // 0..1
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

func _on_player_died() -> void:
	velocity = Vector2.ZERO
	set_physics_process(false)
	print("Игрок вырублен. Перезапуск…")
	await get_tree().create_timer(1.0).timeout
	get_tree().reload_current_scene()




## player.gd
#extends CharacterBody2D
#
#@export var move_speed: float = 64.0
#@export var meow_radius: float = 128.0
#
## Параметры покачивания
#@export var wobble_amplitude: float = 0.10
#@export var wobble_speed_factor: float = 0.010
#
## БОЙ (настройка баланса)
#@export var attack_damage: int = 26
#@export var attack_range: float = 32.0
#@export var attack_angle_deg: float = 60.0          # сектор удара спереди
#@export var backstab_angle_deg: float = 110.0       # сектор "сзади" врага для стелс-ударов
#@export var attack_cooldown: float = 0.45
#@export var lunge_pixels: float = 8.0               # "дёрг" спрайта вперёд
#@export var lunge_time: float = 0.08
#
#@onready var meow_area: Area2D = $MeowArea
#@onready var health: Health = $Health as Health
#
#@onready var sprite_front: Sprite2D = $SpriteFront as Sprite2D
#@onready var sprite_back:  Sprite2D = $SpriteBack  as Sprite2D
#@onready var sprite_left:  Sprite2D = $SpriteLeft  as Sprite2D
#@onready var sprite_right: Sprite2D = $SpriteRight as Sprite2D
#
#var sprites: Dictionary[String, Sprite2D]
#var facing: String = "front"                 # front/back/left/right
#var last_move_dir: Vector2 = Vector2.DOWN
#var _can_attack: bool = true
#
#func _ready() -> void:
	#add_to_group("player")
	#sprites = {
		#"front": sprite_front,
		#"back":  sprite_back,
		#"left":  sprite_left,
		#"right": sprite_right
	#}
	#_show_sprite(facing)
#
	## Смерть игрока — перезапуск сцены
	#if health:
		#health.died.connect(_on_player_died)
#
#func _physics_process(delta: float) -> void:
	#var dir := Vector2(
		#Input.get_action_strength("move_right") - Input.get_action_strength("move_left"),
		#Input.get_action_strength("move_down")  - Input.get_action_strength("move_up")
	#)
	#if dir.length_squared() > 0.0:
		#dir = dir.normalized()
		#last_move_dir = dir
		#var new_facing: String = _dir_to_facing(dir)
		#if new_facing != facing:
			#facing = new_facing
			#_show_sprite(facing)
#
	#velocity = dir * move_speed
	#move_and_slide()
#
	#_apply_wobble(dir)
#
	#if Input.is_action_just_pressed("meow"):
		#meow()
	#if Input.is_action_just_pressed("attack"):
		#_attack()
#
#func _dir_to_facing(dir: Vector2) -> String:
	#if absf(dir.x) > absf(dir.y):
		#return "right" if dir.x > 0.0 else "left"
	#else:
		#return "front" if dir.y > 0.0 else "back"
#
#func _facing_vector() -> Vector2:
	#match facing:
		#"right": return Vector2.RIGHT
		#"left":  return Vector2.LEFT
		#"front": return Vector2.DOWN
		#"back":  return Vector2.UP
		#_:
			#return Vector2.DOWN
#
#func _show_sprite(name: String) -> void:
	#for k: String in sprites.keys():
		#var s: Sprite2D = sprites[k]
		#s.visible = (k == name)
		#if not s.visible:
			#s.rotation = 0.0
			#s.position = Vector2.ZERO   # на всякий случай вернуть оффсеты
#
#func _apply_wobble(move_dir: Vector2) -> void:
	#for s: Sprite2D in sprites.values():
		#s.rotation = 0.0
	#var active: Sprite2D = sprites[facing]
	#if move_dir.length_squared() > 0.0:
		#active.rotation = sin(Time.get_ticks_msec() * wobble_speed_factor) * wobble_amplitude
	#else:
		#active.rotation = 0.0
#
#func _attack() -> void:
	#if not _can_attack:
		#return
	#_can_attack = false
	## 1) Визуальный "дёрг" активного спрайта
	#var active: Sprite2D = sprites[facing]
	#var dir: Vector2 = _facing_vector()
	#var offset: Vector2 = dir * lunge_pixels
	#active.position += offset
#
	## 2) Хитскан-удар: ищем врагов в секторе спереди
	#var cos_front: float = cos(deg_to_rad(attack_angle_deg * 0.5))
	#var cos_back: float = cos(deg_to_rad(backstab_angle_deg * 0.5))
	#for dog in get_tree().get_nodes_in_group("dogs"):
		#if not (dog is Node2D): 
			#continue
		#var enemy: Node2D = dog as Node2D
		## Пропускаем "вырубленных"
		#if enemy.has_method("is_active") and not enemy.is_active():
			#continue
#
		#var to_enemy: Vector2 = (enemy.global_position - global_position)
		#var dist: float = to_enemy.length()
		##print("Distance to enemy ", dist)
		#if dist <= attack_range and dist > 0.001:
			#var dir_to_enemy: Vector2 = to_enemy / dist
#
			## Попадание по фронту игрока?
			#var front_hit: bool = dir.dot(dir_to_enemy) >= cos_front
#
			## Проверка на стелс-нокаут: враг НЕ видит И игрок находится "сзади" врага
			#var stealth_ko: bool = false
			#if dog.has_method("_can_see_player") and dog.has_method("get_facing_vector"):
				#var enemy_sees: bool = dog._can_see_player()
				#var enemy_facing: Vector2 = dog.get_facing_vector()
				## Вектор от врага к игроку должен совпадать с его спиной (-facing)
				#var dir_e2p: Vector2 = - (enemy.global_position - global_position).normalized()
				## То же: enemy_facing.dot(player - enemy) <= -cos
				#var behind: bool = enemy_facing.dot((global_position - enemy.global_position).normalized()) <= -cos_back
				#stealth_ko = (not enemy_sees) and behind
			## Обработка урона
			#if front_hit or stealth_ko:
				## Достаём компонент Health
				#var h: Health = enemy.get_node_or_null("Health") as Health
				#if h:
					#if stealth_ko:
						#h.take_damage(h.hp) # мгновенный нокаут
						#print("Stealth KO")
					#else:
						#h.take_damage(attack_damage)
						#print("Anamy took damage")
#
	## вернуть дёрг
	#await get_tree().create_timer(lunge_time).timeout
	#active.position -= offset
#
	## КД атаки
	#await get_tree().create_timer(attack_cooldown).timeout
	#_can_attack = true
#
#func meow() -> void:
	#print("Мяу!")
	#meow_area.monitoring = true
	#for dog in get_tree().get_nodes_in_group("dogs"):
		#if dog.has_method("hear_sound"):
			#dog.hear_sound(global_position)
	#await get_tree().create_timer(0.2).timeout
	#meow_area.monitoring = false
#
#func _on_player_died() -> void:
	#velocity = Vector2.ZERO
	#set_physics_process(false)
	#print("Игрок вырублен. Перезапуск…")
	#await get_tree().create_timer(1.0).timeout
	#get_tree().reload_current_scene()



#extends CharacterBody2D
#
#@export var move_speed: float = 64.0
#@export var meow_radius: float = 128.0
#
## Параметры «покачивания»
#@export var wobble_amplitude: float = 0.10        # радианы (~5.7°)
#@export var wobble_speed_factor: float = 0.010    # множитель для Time.get_ticks_msec()
#
#@onready var meow_area: Area2D = $MeowArea
#
## Если у тебя другие имена узлов, поправь эти onready-переменные.
#@onready var sprite_front: Sprite2D = $SpriteFront as Sprite2D
#@onready var sprite_back:  Sprite2D = $SpriteBack  as Sprite2D
#@onready var sprite_left:  Sprite2D = $SpriteLeft  as Sprite2D
#@onready var sprite_right: Sprite2D = $SpriteRight as Sprite2D
#
## Строго типизированный словарь: ключ = String, значение = Sprite2D
#var sprites: Dictionary[String, Sprite2D]
#
#var facing: String = "front"                 # "front" | "back" | "left" | "right"
#var last_move_dir: Vector2 = Vector2.DOWN
#
#func _ready() -> void:
	#add_to_group("player")
#
	## Если используешь физический радиус звука:
	## var shape := ($MeowArea/CollisionShape2D).shape as CircleShape2D
	## if shape: shape.radius = meow_radius
#
	## Инициализируем словарь после готовности узлов
	#sprites = {
		#"front": sprite_front,
		#"back":  sprite_back,
		#"left":  sprite_left,
		#"right": sprite_right
	#}
#
	#_show_sprite(facing)
#
#func _physics_process(delta: float) -> void:
	#var dir := Vector2(
		#Input.get_action_strength("move_right") - Input.get_action_strength("move_left"),
		#Input.get_action_strength("move_down")  - Input.get_action_strength("move_up")
	#)
#
	#if dir.length_squared() > 0.0:
		#dir = dir.normalized()
		#last_move_dir = dir
		#var new_facing: String = _dir_to_facing(dir)
		#if new_facing != facing:
			#facing = new_facing
			#_show_sprite(facing)
#
	#velocity = dir * move_speed
	#move_and_slide()
#
	#_apply_wobble(dir)
#
	#if Input.is_action_just_pressed("meow"):
		#meow()
#
#
#func _dir_to_facing(dir: Vector2) -> String:
	#if absf(dir.x) > absf(dir.y):
		#return "right" if dir.x > 0.0 else "left"
	#else:
		#return "front" if dir.y > 0.0 else "back"
#
#func _show_sprite(name: String) -> void:
	## Важно: типизируем переменные цикла и локальные переменные
	#for k: String in sprites.keys():
		#var s: Sprite2D = sprites[k]
		#s.visible = (k == name)
		#if not s.visible:
			#s.rotation = 0.0
#
#func _apply_wobble(move_dir: Vector2) -> void:
	## Сброс поворота у всех (тип в for)
	#for s: Sprite2D in sprites.values():
		#s.rotation = 0.0
#
	#var active: Sprite2D = sprites[facing]  # строго типизировано
	#if move_dir.length_squared() > 0.0:
		#active.rotation = sin(Time.get_ticks_msec() * wobble_speed_factor) * wobble_amplitude
	#else:
		#active.rotation = 0.0
#
#func meow() -> void:
	#print("Мяу!")
	#meow_area.monitoring = true
	## рассылка собакам
	#for dog in get_tree().get_nodes_in_group("dogs"):
		#if dog.has_method("hear_sound"):
			#dog.hear_sound(global_position)
	#await get_tree().create_timer(0.2).timeout
	#meow_area.monitoring = false




#func on_caught() -> void:
	#velocity = Vector2.ZERO
	#set_physics_process(false)
	#print("Игрок пойман! Перезапуск через 3 сек.")
	#await get_tree().create_timer(3.0).timeout
	#get_tree().reload_current_scene()


#extends CharacterBody2D
#
#@export var move_speed := 64
#@export var meow_radius := 128
#@onready var meow_area: Area2D = $MeowArea
##@onready var meow_area_collision: CollisionShape2D = $MeowArea/CollisionShape2D
#@onready var sprite: Sprite2D = $Sprite2D
#
#func _ready():
	#add_to_group("player")
	#meow_area.monitoring = false
	#meow_area.scale = Vector2.ONE * (meow_radius / 16.0)
#
##func _ready():
	##add_to_group("player")
	##meow_area.monitoring = false
	###meow_area_collision.disabled = true
	##meow_area.scale = Vector2.ONE * (meow_radius / 32.0) # подгони по размеру
	#
#
#func _physics_process(delta):
	#var input_vector = Vector2.ZERO
	#input_vector.x = Input.get_action_strength("move_right") - Input.get_action_strength("move_left")
	#input_vector.y = Input.get_action_strength("move_down") - Input.get_action_strength("move_up")
	#input_vector = input_vector.normalized()
#
	#velocity = input_vector * move_speed
	#move_and_slide()
#
	#if input_vector != Vector2.ZERO:
		## Наклон вбок при движении (простая "анимация")
		#sprite.rotation = sin(Time.get_ticks_msec() * 0.01) * 0.1
	#else:
		#sprite.rotation = 0
#
	#if Input.is_action_just_pressed("meow"):
		#meow()
#
#
#func meow():
	#print("Мяу!")
	#meow_area.monitoring = true   # если хочешь ещё и визуально/коллизией работать
	## оповестим всех собак в группе
	#for dog in get_tree().get_nodes_in_group("dogs"):
		#if dog.has_method("hear_sound"):
			#dog.hear_sound(global_position)
	#await get_tree().create_timer(0.2).timeout
	#meow_area.monitoring = false
#
#
##func meow():
	##print("Meow!")
	##meow_area.monitoring = true
	###meow_area_collision.disabled = false # check if works
	##await get_tree().create_timer(0.2).timeout
	##meow_area.monitoring = false
	###meow_area_collision.disabled = true # check if works
