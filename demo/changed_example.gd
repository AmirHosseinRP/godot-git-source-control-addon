extends RefCounted
## Open this sample in the Script workspace to try the Git gutter.
## Green lines were added, blue lines changed, and the debug function was removed.

var player_name: String = "Ranger"
var max_health: int = 100
var movement_speed: float = 265.0
var inventory: Array[String] = ["sword", "shield", "potion"]


func is_alive() -> bool:
	return max_health > 0


func describe_player() -> String:
	return "%s has %d health and moves at %.0f" % [player_name, max_health, movement_speed]


func can_move() -> bool:
	return max_health > 0 and movement_speed > 0


func heal(amount: int) -> void:
	max_health = mini(max_health + amount, 100)
