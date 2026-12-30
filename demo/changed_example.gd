extends RefCounted
## Open this sample in the Script workspace to try the Git gutter.
## It has deliberately added, modified, and deleted lines.

var player_name: String = "Knight"
var max_health: int = 100
var movement_speed: float = 240.0
var inventory: Array[String] = ["sword", "shield"]


func describe_player() -> String:
	return "%s has %d health" % [player_name, max_health]


func can_move() -> bool:
	return max_health > 0


func heal(amount: int) -> void:
	max_health = mini(max_health + amount, 100)


func temporary_debug() -> void:
	print("debug:", player_name)
