extends Control
## project.godotのboot splashを実起動で表示させるための短時間保持scene。

func _ready() -> void:
	var configured_image := String(ProjectSettings.get_setting("application/boot_splash/image", ""))
	if configured_image != "res://assets/product/tsuri_quest_product_splash.png":
		push_error("boot splash image is not the U-04 product asset")
		get_tree().quit(1)
		return
	print("title_exterior_boot_capture: configured product splash loaded")
	await get_tree().create_timer(2.0).timeout
	get_tree().quit(0)
