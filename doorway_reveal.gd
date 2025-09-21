# res://scripts/doorway_reveal.gd
extends Area2D

@export var world_dimming_path: NodePath
@export var roof_path: NodePath
@export var dim_color: Color = Color(0.08, 0.08, 0.08, 1.0)  # приглушённый; поставь BLACK для «полностью чёрного»
@export var normal_color: Color = Color(1, 1, 1, 1)
@export var fade_time: float = 0.12

@export var interior_light_path: NodePath  # опционально (см. п.10)
var _inside_count: int = 0

@onready var world_dimming: CanvasModulate = get_node(world_dimming_path) as CanvasModulate
@onready var roof: Node = get_node_or_null(roof_path)
@onready var interior_light: Light2D = get_node_or_null(interior_light_path) as Light2D

func _ready() -> void:
	body_entered.connect(_on_enter)
	body_exited.connect(_on_exit)

func _on_enter(body: Node) -> void:
	if not body.is_in_group("player"):
		return
	_inside_count += 1
	_apply()

func _on_exit(body: Node) -> void:
	if not body.is_in_group("player"):
		return
	_inside_count = max(0, _inside_count - 1)
	_apply()

func _apply() -> void:
	var inside: bool = _inside_count > 0

	if world_dimming:
		if fade_time <= 0.0:
			world_dimming.color = dim_color if inside else normal_color
		else:
			var tw := create_tween()
			tw.tween_property(world_dimming, "color", dim_color if inside else normal_color, fade_time)

	if roof:
		roof.visible = not inside

	if interior_light:
		interior_light.enabled = inside
