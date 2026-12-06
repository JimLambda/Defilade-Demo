extends Node

var _api = null
var _elapsed: float = 0.0
var _menu: Node = null
var _button: Button = null
var _old_lock = null
var _old_mouse_filter: int = -1
var _old_modulate: Color = Color.WHITE
var _old_self_modulate: Color = Color.WHITE
var _removed_lock: bool = false
var _added_connection: bool = false
var _launch: Callable
var _old_font_override: bool = false
var _old_font_color: Color = Color.WHITE
var _old_style_override: bool = false
var _old_style: StyleBox = null

func _mod_init(api) -> void:
	_api = api
	set_process(true)

func _process(delta: float) -> void:
	_elapsed += delta
	if _elapsed < 0.25:
		return
	_elapsed = 0.0
	var game = get_node_or_null("/root/Main")
	if not is_instance_valid(game):
		_restore()
		return
	var menu = game.get_node_or_null("TesterMenu")
	if not is_instance_valid(menu):
		_restore()
		return
	if menu != _menu:
		_restore()
		_menu = menu
	if not game.has_method("_on_tester_auto_battle") or not menu.has_signal("auto_battle_pressed"):
		return
	var button = menu.get("_auto_btn")
	if not (button is Button) or button.text.strip_edges().to_upper() != "SANDBOX":
		var page = menu.get("_single_page")
		if not is_instance_valid(page):
			return
		button = null
		for candidate in page.find_children("*", "Button", true, false):
			if candidate.text.strip_edges().to_upper() == "SANDBOX":
				button = candidate
				break
		if not is_instance_valid(button):
			return
	_launch = Callable(game, "_on_tester_auto_battle")
	if not menu.is_connected("auto_battle_pressed", _launch):
		if not menu.get_signal_connection_list("auto_battle_pressed").is_empty():
			return
		if menu.connect("auto_battle_pressed", _launch) != OK:
			return
		_added_connection = true
		_api.log_info("Sandbox launch connection restored.")
	if button != _button:
		_restore_button()
		_button = button
		_old_mouse_filter = button.mouse_filter
		_old_modulate = button.modulate
		_old_self_modulate = button.self_modulate
		_old_font_override = button.has_theme_color_override("font_color")
		_old_font_color = button.get_theme_color("font_color")
		_old_style_override = button.has_theme_stylebox_override("normal")
		_old_style = button.get_theme_stylebox("normal")
	var single_page = menu.get("_single_page")
	if is_instance_valid(single_page):
		for reference in single_page.find_children("*", "Button", true, false):
			if reference.text.strip_edges().to_upper() == "DEMO SKIRMISH":
				var font: Color = reference.get_theme_color("font_color")
				var style: StyleBox = reference.get_theme_stylebox("normal")
				if not button.has_theme_color_override("font_color") or button.get_theme_color("font_color") != font:
					button.add_theme_color_override("font_color", font)
				if style != null and (not button.has_theme_stylebox_override("normal") or button.get_theme_stylebox("normal") != style):
					button.add_theme_stylebox_override("normal", style)
				break
	button.mouse_filter = Control.MOUSE_FILTER_STOP
	button.modulate = Color.WHITE
	button.self_modulate = Color.WHITE
	if button.has_meta("coming_soon"):
		_button = button
		_old_lock = button.get_meta("coming_soon")
		_removed_lock = true
		button.remove_meta("coming_soon")
		_api.log_info("Sandbox menu unlocked.")

func _restore_button() -> void:
	if is_instance_valid(_button):
		if _removed_lock:
			_button.set_meta("coming_soon", _old_lock)
		if _old_mouse_filter >= 0:
			_button.mouse_filter = _old_mouse_filter
			_button.modulate = _old_modulate
			_button.self_modulate = _old_self_modulate
			if _old_font_override:
				_button.add_theme_color_override("font_color", _old_font_color)
			else:
				_button.remove_theme_color_override("font_color")
			if _old_style_override and _old_style != null:
				_button.add_theme_stylebox_override("normal", _old_style)
			else:
				_button.remove_theme_stylebox_override("normal")
	_button = null
	_removed_lock = false
	_old_mouse_filter = -1

func _restore() -> void:
	_restore_button()
	if is_instance_valid(_menu) and _added_connection and _launch.is_valid():
		if _menu.is_connected("auto_battle_pressed", _launch):
			_menu.disconnect("auto_battle_pressed", _launch)
	_menu = null
	_button = null
	_removed_lock = false
	_added_connection = false

func _mod_unload() -> void:
	set_process(false)
	_restore()
