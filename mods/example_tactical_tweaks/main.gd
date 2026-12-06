extends Node

# DefiladeSE Example Mod — Tactical Camera, Slow-Mo Hotkey & Live Unit Counter
# Demonstrates: MCM settings, hotkeys, event bus hooks, custom HUD overlay, hot-reload cleanup.

var _api = null
var _hud_layer: CanvasLayer = null
var _hud_label: Label = null
var _slowmo_active: bool = false
var _hud_timer: float = 0.0

func _mod_init(api) -> void:
	_api = api
	_api.log_info("Initializing Tactical Camera & Battlefield HUD example mod...")

	# 1. Register MCM Settings (auto-rendered inside the F9 Mod Menu!)
	_api.register_setting("camera_pitch", {
		"type": "float",
		"label": "Tactical Camera Pitch (deg)",
		"description": "Adjusts Defilade isometric camera angle (default ~35.3 deg).",
		"default": 35.3,
		"min": 20.0,
		"max": 75.0,
		"step": 0.5,
		"callback": func(v): _apply_camera_pitch(float(v)),
	})

	_api.register_setting("slowmo_scale", {
		"type": "float",
		"label": "Tactical Slow-Mo Speed (F8)",
		"description": "Game speed when F8 Tactical Slow-Mo is toggled on.",
		"default": 0.4,
		"min": 0.1,
		"max": 0.9,
		"step": 0.05,
		"callback": func(v):
			if _slowmo_active:
				Engine.time_scale = float(v),
	})

	_api.register_setting("show_unit_hud", {
		"type": "bool",
		"label": "Show Live Unit Counter HUD",
		"description": "Displays live Soldier / Squad / Vehicle counts during matches.",
		"default": true,
		"callback": func(on):
			if _hud_layer:
				_hud_layer.visible = bool(on) and _api.is_in_match(),
	})

	_api.register_setting("log_spawns", {
		"type": "bool",
		"label": "Log New Squads & Vehicles",
		"description": "Logs spawn events to DefiladeSE Logs tab (great for modders testing hooks).",
		"default": false,
	})

	_api.register_setting("reset_camera_btn", {
		"type": "action",
		"label": "Reset Camera Pitch to Default (35.3°)",
		"callback": func(_v):
			_api.set_setting("camera_pitch", 35.3)
			_apply_camera_pitch(35.3),
	})

	# 2. Register Hotkey (F8 -> Toggle Tactical Slow-Mo)
	_api.register_hotkey("toggle_slowmo", KEY_F8, "Toggle Tactical Slow-Mo", _toggle_slowmo)

	# 3. Subscribe to DefiladeSE Lifecycle & Entity Events
	_api.on("match_started", func(_game):
		_api.log_info("Match started — applying tactical camera pitch.")
		_apply_camera_pitch(float(_api.get_setting("camera_pitch", 35.3)))
	)

	_api.on("match_ended", func(_game):
		if _slowmo_active:
			_slowmo_active = false
			Engine.time_scale = 1.0
	)

	_api.on("squad_spawned", func(sq):
		if bool(_api.get_setting("log_spawns", false)):
			_api.log_info("Squad spawned: " + str(sq))
	)

	_api.on("vehicle_spawned", func(veh):
		if bool(_api.get_setting("log_spawns", false)):
			_api.log_info("Vehicle spawned: " + str(veh))
	)

	# 4. Build lightweight in-match HUD overlay (only if not headless)
	if DisplayServer.get_name() != "headless":
		_build_hud()

func _process(delta: float) -> void:
	if _api == null or _hud_layer == null:
		return
	_hud_timer += delta
	if _hud_timer < 0.35:
		return
	_hud_timer = 0.0

	var show_hud: bool = bool(_api.get_setting("show_unit_hud", true)) and bool(_api.is_in_match())
	_hud_layer.visible = show_hud
	if show_hud and _hud_label:
		var slow_tag: String = "  [SLOW-MO %.2fx]" % Engine.time_scale if _slowmo_active else ""
		_hud_label.text = "MEN: %d  |  SQUADS: %d  |  VEH: %d%s" % [
			_api.get_soldiers().size(),
			_api.get_squads().size(),
			_api.get_vehicles().size(),
			slow_tag,
		]

func _apply_camera_pitch(deg: float) -> void:
	var g = _api.get_game()
	if g and g.has_method("set_cam_pitch"):
		g.call("set_cam_pitch", deg)

func _toggle_slowmo() -> void:
	_slowmo_active = not _slowmo_active
	var scale: float = float(_api.get_setting("slowmo_scale", 0.4)) if _slowmo_active else 1.0
	Engine.time_scale = scale
	_api.log_info("Tactical Slow-Mo -> %s (%.2fx)" % ["ON" if _slowmo_active else "OFF", scale])

func _build_hud() -> void:
	_hud_layer = CanvasLayer.new()
	_hud_layer.name = "TacticalHudOverlay"
	_hud_layer.layer = 64
	_hud_layer.visible = false

	var panel := PanelContainer.new()
	panel.position = Vector2(252, 12)
	panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.08, 0.09, 0.10, 0.78)
	sb.border_color = Color(0.75, 0.58, 0.22, 0.85)
	sb.set_border_width_all(1)
	sb.set_corner_radius_all(3)
	sb.set_content_margin_all(5)
	panel.add_theme_stylebox_override("panel", sb)

	_hud_label = Label.new()
	_hud_label.text = "MEN: 0  |  SQUADS: 0  |  VEH: 0"
	_hud_label.add_theme_font_size_override("font_size", 12)
	_hud_label.add_theme_color_override("font_color", Color(0.95, 0.90, 0.72))
	panel.add_child(_hud_label)

	_hud_layer.add_child(panel)
	_api.add_overlay(_hud_layer)

func _mod_unload() -> void:
	if _slowmo_active:
		Engine.time_scale = 1.0
		_slowmo_active = false
	if _api:
		_api.log_info("Unloaded Tactical Camera & Battlefield HUD mod cleanly.")
