extends Node


func _ready() -> void:
	RandomNumberGenerator.new().randomize() # или просто randomize() если используешь глобальные функции

func _physics_process(delta: float) -> void:
	# restart
	if Input.is_action_just_pressed("restart"):
		restart()
		

func restart()-> void:
	#velocity = Vector2.ZERO
	#set_physics_process(false)
	#print("Игрок пойман! Перезапуск через 3 сек.")
	#await get_tree().create_timer(3.0).timeout
	get_tree().reload_current_scene()
