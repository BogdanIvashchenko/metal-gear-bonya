# scripts/health.gd
class_name Health
extends Node

signal damaged(amount: int, new_hp: int)
signal died

@export var max_hp: int = 100
@export var invuln_time: float = 0.25   # 0.2–0.3 c: окно неуязвимости после удара

var hp: int
var _invuln_timer: float = 0.0

func _ready() -> void:
	hp = max_hp
	set_process(true)

func _process(delta: float) -> void:
	if _invuln_timer > 0.0:
		_invuln_timer = max(0.0, _invuln_timer - delta)

func is_invulnerable() -> bool:
	return _invuln_timer > 0.0

func take_damage(amount: int) -> void:
	if hp <= 0:
		return
	if is_invulnerable():
		return

	var dmg: int = max(0, amount)
	if dmg <= 0:
		return

	hp = max(0, hp - dmg)
	_invuln_timer = invuln_time
	emit_signal("damaged", dmg, hp)

	if hp == 0:
		emit_signal("died")

func heal(amount: int) -> void:
	if hp <= 0:
		return
	hp = min(max_hp, hp + max(0, amount))
