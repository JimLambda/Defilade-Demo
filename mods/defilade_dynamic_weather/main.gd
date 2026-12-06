extends Node

# Defilade: Dynamic Weather & Drone-Blocking Storms (v1.0.1)
# Built on DefiladeSE — Dynamic Blizzards, Sandstorms, Dense Fog & Rainstorms.
# Features crisp explosion-safe visuals (no 3D fog artifact on FX quads), zero permanent HUD
# clutter, 5-minute default clear-sky intervals, reversible ground-unit vision reduction only
# (zero movement speed penalty), and full FPV drone / helicopter / airstrike grounding.
# Hotkey: F8 (Toggle / Cycle Weather) | Settings: F9 -> Mods & Settings.

const MOD_VERSION := "1.0.1"

enum WeatherState {
	CLEAR,
	WARNING,
	RAMP_UP,
	ACTIVE,
	CLEARING,
}

# Configurable MCM Settings (F9 -> Mods & Settings)
var mod_enabled: bool = true
var weather_mode: String = "Auto (Match Biome)"
var cycle_interval_sec: int = 300
var storm_duration_sec: int = 75
var warning_lead_sec: int = 20
var storm_visual_intensity: float = 1.0
var storm_fog_opacity: float = 0.60
var reduce_ground_vision: bool = true
var storm_vision_mult: float = 0.65
var block_drones: bool = true
var block_helicopters: bool = true
var block_airstrikes: bool = true
var fog_grounds_helis: bool = false
var show_weather_alerts: bool = true

var _api = null
var _rng: RandomNumberGenerator = RandomNumberGenerator.new()

# Storm State Machine
var state: int = WeatherState.CLEAR
var current_weather: String = "blizzard"  # "blizzard" | "sandstorm" | "fog" | "rainstorm"
var storm_intensity: float = 0.0
var _state_timer: float = 0.0
var _cycle_idx: int = 0
var _cycle_order: Array = ["blizzard", "sandstorm", "fog", "rainstorm"]
var _air_grounded_now: bool = false
var _drones_grounded_now: bool = false

# Snapshotted Baseline Environment / Sun / Wind (restored cleanly on clear/unload)
var _baseline_captured: bool = false
var _base_ambient_energy: float = 0.52
var _base_sun_energy: float = 2.87
var _base_sun_color: Color = Color(1.0, 0.945, 0.855, 1.0)
var _base_wind_want: float = 0.0
var _saved_drone_auto: Dictionary = {}  # int(soldier_id) -> bool

# Ground Unit Vision Debuff Snapshot (vision only — movement speed is NEVER modified)
var _saved_uc_sight: Dictionary = {}    # String("obj_id:prop") -> { "obj": Object, "prop": String, "base": float }
var _vision_debuff_active: bool = false

# Periodic Timers & Counters
var _gameplay_accum: float = 0.0
var _lightning_timer: float = 6.0
var _lightning_flash: float = 0.0
var _toast_timer: float = 0.0
var _toast_msg: String = ""

var stat_drones_blocked: int = 0
var stat_helis_grounded: int = 0
var stat_airstrikes_blocked: int = 0

# Full-Screen 3-Layer GPU Precipitation + Drifting Fog Veil & Transition Alerts (zero permanent HUD clutter)
var _vignette_layer: CanvasLayer = null
var _vignette_rect: ColorRect = null
var _vignette_mat: ShaderMaterial = null
var _alert_layer: CanvasLayer = null
var _toast_lbl: Label = null

func _mod_init(api) -> void:
	_api = api
	_rng.randomize()
	_api.log_info("Dynamic Weather & Drone-Blocking Storms v%s initializing..." % MOD_VERSION)

	_register_mcm_settings()
	_load_saved_settings()
	_api.register_hotkey("toggle_weather_storm", KEY_F8, "Trigger / Clear Dynamic Storm", toggle_storm_hotkey)

	if DisplayServer.get_name() != "headless":
		_build_visual_layers()

	_api.on("match_started", func(g):
		_on_match_started(g)
	)
	_api.on("match_ended", func(_g):
		_on_match_ended()
	)

	if _is_match_active(_api.get_game()):
		_on_match_started(_api.get_game())

func _mod_unload() -> void:
	_restore_baseline_environment()
	_restore_drone_operators()
	_restore_ground_vision()
	if _vignette_layer != null and is_instance_valid(_vignette_layer):
		_vignette_layer.queue_free()
	_vignette_layer = null
	_vignette_rect = null
	_vignette_mat = null
	if _alert_layer != null and is_instance_valid(_alert_layer):
		_alert_layer.queue_free()
	_alert_layer = null
	_toast_lbl = null
	if _api:
		_api.log_info("Unloaded Dynamic Weather & Drone-Blocking Storms cleanly.")

# ---------------------------------------------------------------------------
# MCM Registration (F9 -> Mods & Settings)
# ---------------------------------------------------------------------------

func _register_mcm_settings() -> void:
	_api.register_setting("enabled", {
		"type": "bool",
		"label": "Enable Dynamic Weather & Storms",
		"default": true,
		"callback": func(v):
			mod_enabled = bool(v)
			if not mod_enabled:
				clear_weather_now(true)
			_update_ui_visibility(),
	})
	_api.register_setting("weather_mode", {
		"type": "choice",
		"label": "Storm Type / Biome Mode",
		"options": ["Auto (Match Biome)", "Blizzard", "Sandstorm", "Dense Fog", "Rainstorm", "Cycle All"],
		"default": "Auto (Match Biome)",
		"callback": func(v):
			weather_mode = str(v)
			if _is_match_active(_api.get_game()) and state == WeatherState.CLEAR:
				current_weather = _resolve_next_weather(_api.get_game()),
	})
	_api.register_setting("cycle_interval_sec", {
		"type": "int",
		"label": "Clear Sky Interval Between Storms (sec)",
		"min": 60,
		"max": 900,
		"step": 15,
		"default": 300,
		"callback": func(v): cycle_interval_sec = clampi(int(v), 60, 900),
	})
	_api.register_setting("storm_duration_sec", {
		"type": "int",
		"label": "Active Storm Duration (sec)",
		"min": 30,
		"max": 240,
		"step": 15,
		"default": 75,
		"callback": func(v): storm_duration_sec = clampi(int(v), 30, 240),
	})
	_api.register_setting("warning_lead_sec", {
		"type": "int",
		"label": "Storm Front Warning Lead Time (sec)",
		"min": 10,
		"max": 45,
		"step": 5,
		"default": 20,
		"callback": func(v): warning_lead_sec = clampi(int(v), 10, 45),
	})
	_api.register_setting("storm_visual_intensity", {
		"type": "float",
		"label": "Storm Particle & Lighting Intensity",
		"min": 0.5,
		"max": 1.8,
		"step": 0.1,
		"default": 1.0,
		"callback": func(v): storm_visual_intensity = clampf(float(v), 0.5, 1.8),
	})
	_api.register_setting("storm_fog_opacity", {
		"type": "float",
		"label": "Storm Fog / Mist Density",
		"min": 0.0,
		"max": 1.0,
		"step": 0.05,
		"default": 0.60,
		"callback": func(v): storm_fog_opacity = clampf(float(v), 0.0, 1.0),
	})
	_api.register_setting("reduce_ground_vision", {
		"type": "bool",
		"label": "Storms Reduce Ground Unit Vision Range",
		"default": true,
		"callback": func(v):
			reduce_ground_vision = bool(v)
			if not reduce_ground_vision:
				_restore_ground_vision(),
	})
	_api.register_setting("storm_vision_mult", {
		"type": "float",
		"label": "Storm Ground Vision Multiplier",
		"min": 0.40,
		"max": 1.00,
		"step": 0.05,
		"default": 0.65,
		"callback": func(v): storm_vision_mult = clampf(float(v), 0.40, 1.00),
	})
	_api.register_setting("block_drones", {
		"type": "bool",
		"label": "Storms Block / Jam FPV Drones",
		"default": true,
		"callback": func(v):
			block_drones = bool(v)
			if not block_drones:
				_restore_drone_operators(),
	})
	_api.register_setting("block_helicopters", {
		"type": "bool",
		"label": "Severe Storms Ground Helicopters Safely",
		"default": true,
		"callback": func(v): block_helicopters = bool(v),
	})
	_api.register_setting("block_airstrikes", {
		"type": "bool",
		"label": "Severe Storms Suspend Airstrike Call-Ins",
		"default": true,
		"callback": func(v): block_airstrikes = bool(v),
	})
	_api.register_setting("fog_grounds_helis", {
		"type": "bool",
		"label": "Dense Fog Also Grounds Helicopters & Airstrikes",
		"default": false,
		"callback": func(v): fog_grounds_helis = bool(v),
	})
	_api.register_setting("show_weather_alerts", {
		"type": "bool",
		"label": "Show Brief Storm Transition Alerts",
		"default": true,
		"callback": func(v):
			show_weather_alerts = bool(v)
			_update_ui_visibility(),
	})
	_api.register_setting("trigger_biome_btn", {
		"type": "action",
		"label": "Trigger Biome Storm Now [F8]",
		"callback": func(_v): trigger_storm(""),
	})
	_api.register_setting("trigger_blizzard_btn", {
		"type": "action",
		"label": "Force Blizzard Now",
		"callback": func(_v): trigger_storm("blizzard"),
	})
	_api.register_setting("trigger_sandstorm_btn", {
		"type": "action",
		"label": "Force Sandstorm Now",
		"callback": func(_v): trigger_storm("sandstorm"),
	})
	_api.register_setting("trigger_fog_btn", {
		"type": "action",
		"label": "Force Dense Fog Now",
		"callback": func(_v): trigger_storm("fog"),
	})
	_api.register_setting("trigger_rain_btn", {
		"type": "action",
		"label": "Force Rainstorm Now",
		"callback": func(_v): trigger_storm("rainstorm"),
	})
	_api.register_setting("clear_weather_btn", {
		"type": "action",
		"label": "Clear Skies Now",
		"callback": func(_v): clear_weather_now(false),
	})

func _load_saved_settings() -> void:
	mod_enabled = bool(_api.get_setting("enabled", true))
	weather_mode = str(_api.get_setting("weather_mode", "Auto (Match Biome)"))
	cycle_interval_sec = clampi(int(_api.get_setting("cycle_interval_sec", 300)), 60, 900)
	storm_duration_sec = clampi(int(_api.get_setting("storm_duration_sec", 75)), 30, 240)
	warning_lead_sec = clampi(int(_api.get_setting("warning_lead_sec", 20)), 10, 45)
	storm_visual_intensity = clampf(float(_api.get_setting("storm_visual_intensity", 1.0)), 0.5, 1.8)
	storm_fog_opacity = clampf(float(_api.get_setting("storm_fog_opacity", 0.60)), 0.0, 1.0)
	reduce_ground_vision = bool(_api.get_setting("reduce_ground_vision", true))
	storm_vision_mult = clampf(float(_api.get_setting("storm_vision_mult", 0.65)), 0.40, 1.00)
	block_drones = bool(_api.get_setting("block_drones", true))
	block_helicopters = bool(_api.get_setting("block_helicopters", true))
	block_airstrikes = bool(_api.get_setting("block_airstrikes", true))
	fog_grounds_helis = bool(_api.get_setting("fog_grounds_helis", false))
	show_weather_alerts = bool(_api.get_setting("show_weather_alerts", true))

# ---------------------------------------------------------------------------
# Match Lifecycle & Baseline Environment Capture
# ---------------------------------------------------------------------------

func _is_match_active(g: Object) -> bool:
	if g == null or not is_instance_valid(g):
		return false
	if bool(g.get("_menu_in_match")):
		return true
	var cfg = g.get("cfg")
	if cfg != null and is_instance_valid(cfg) and bool(cfg.get("backdrop")):
		return false
	return g.get("arena") != null

func _get_env(g: Object) -> Environment:
	if g == null or not is_instance_valid(g):
		return null
	var ge = g.get("_env")
	if ge is Environment:
		return ge
	if g is Node:
		for c in g.get_children():
			if c is WorldEnvironment and c.environment != null:
				return c.environment
	var vp = get_viewport()
	if vp != null and vp.world_3d != null:
		return vp.world_3d.environment
	return null

func _get_sun(g: Object) -> DirectionalLight3D:
	if g == null or not is_instance_valid(g):
		return null
	var sun = g.get("_sun")
	if sun is DirectionalLight3D:
		return sun
	if g is Node:
		for c in g.get_children():
			if c is DirectionalLight3D:
				return c
	return null

func _capture_baseline(g: Object) -> void:
	var env: Environment = _get_env(g)
	if env != null:
		_base_ambient_energy = env.ambient_light_energy
	var sun: DirectionalLight3D = _get_sun(g)
	if sun != null:
		_base_sun_energy = sun.light_energy
		_base_sun_color = sun.light_color
	var wind = g.get("wind")
	if wind == null and g is Node:
		wind = g.get_node_or_null("WindAmbience")
	if wind != null and is_instance_valid(wind):
		_base_wind_want = float(wind.get("want"))
	_baseline_captured = true

func _restore_baseline_environment() -> void:
	if _vignette_mat != null and is_instance_valid(_vignette_mat):
		_vignette_mat.set_shader_parameter("u_fog_strength", 0.0)
		_vignette_mat.set_shader_parameter("u_precip_strength", 0.0)
	if _vignette_layer != null and is_instance_valid(_vignette_layer):
		_vignette_layer.visible = false
	if not _baseline_captured or _api == null:
		return
	var g = _api.get_game()
	if g == null or not is_instance_valid(g):
		return
	var env: Environment = _get_env(g)
	if env != null:
		env.ambient_light_energy = _base_ambient_energy
	var sun: DirectionalLight3D = _get_sun(g)
	if sun != null:
		sun.light_energy = _base_sun_energy
		sun.light_color = _base_sun_color
	var wind = g.get("wind")
	if wind == null and g is Node:
		wind = g.get_node_or_null("WindAmbience")
	if wind != null and is_instance_valid(wind):
		wind.set("want", _base_wind_want)

func _on_match_started(g: Object) -> void:
	_saved_drone_auto.clear()
	_restore_ground_vision()
	_baseline_captured = false
	storm_intensity = 0.0
	state = WeatherState.CLEAR
	_state_timer = float(cycle_interval_sec)
	_air_grounded_now = false
	_drones_grounded_now = false
	_lightning_flash = 0.0
	_toast_timer = 0.0
	if _toast_lbl != null and is_instance_valid(_toast_lbl):
		_toast_lbl.visible = false
	_capture_baseline(g)
	current_weather = _resolve_next_weather(g)
	_update_ui_visibility()

func _on_match_ended() -> void:
	storm_intensity = 0.0
	state = WeatherState.CLEAR
	_air_grounded_now = false
	_drones_grounded_now = false
	_toast_timer = 0.0
	if _toast_lbl != null and is_instance_valid(_toast_lbl):
		_toast_lbl.visible = false
	_restore_baseline_environment()
	_restore_drone_operators()
	_restore_ground_vision()
	_update_ui_visibility()

# ---------------------------------------------------------------------------
# Weather Type Resolution & Public Controls (F8 / F9 / Scripts)
# ---------------------------------------------------------------------------

func _detect_biome_weather(g: Object) -> String:
	if g == null or not is_instance_valid(g):
		return "rainstorm"
	if g.get("snowfall") != null:
		return "blizzard"
	var cfg = g.get("cfg")
	if cfg != null and is_instance_valid(cfg):
		if bool(cfg.get("desert_map")):
			return "sandstorm"
		var cstyle: int = int(cfg.get("style"))
		if cstyle == 0:
			return "blizzard"
		if cstyle == 1:
			return "sandstorm"
		if bool(cfg.get("autumn")):
			return "fog"
	var arena = g.get("arena")
	if arena != null and is_instance_valid(arena):
		var astyle: int = int(arena.get("style"))
		if astyle == 0:
			return "blizzard"
		if astyle == 1:
			return "sandstorm"
	return "rainstorm"

func _resolve_next_weather(g: Object) -> String:
	match weather_mode:
		"Blizzard": return "blizzard"
		"Sandstorm": return "sandstorm"
		"Dense Fog": return "fog"
		"Rainstorm": return "rainstorm"
		"Cycle All":
			var w: String = str(_cycle_order[_cycle_idx % _cycle_order.size()])
			_cycle_idx += 1
			return w
	return _detect_biome_weather(g)

func _weather_label(w: String) -> String:
	match w:
		"blizzard": return "BLIZZARD"
		"sandstorm": return "SANDSTORM"
		"fog": return "DENSE FOG"
		"rainstorm": return "RAINSTORM"
	return w.to_upper()

func toggle_storm_hotkey() -> void:
	if not mod_enabled:
		mod_enabled = true
		_api.set_setting("enabled", true)
	if state == WeatherState.CLEAR or state == WeatherState.CLEARING:
		trigger_storm("")
	else:
		clear_weather_now(false)

func trigger_storm(forced_weather: String = "") -> void:
	var g = _api.get_game()
	if g == null or not is_instance_valid(g):
		return
	if not _baseline_captured:
		_capture_baseline(g)
	if forced_weather != "":
		current_weather = forced_weather
	else:
		current_weather = _resolve_next_weather(g)
	mod_enabled = true
	state = WeatherState.RAMP_UP
	_state_timer = 10.0
	_lightning_timer = _rng.randf_range(3.0, 8.0)
	_show_toast("%s FRONT INBOUND — AIR & DRONES AT RISK!" % _weather_label(current_weather))
	_api.log_info("Triggered %s storm." % _weather_label(current_weather))

func clear_weather_now(instant: bool = false) -> void:
	if instant:
		storm_intensity = 0.0
		state = WeatherState.CLEAR
		_state_timer = float(cycle_interval_sec)
		_air_grounded_now = false
		_drones_grounded_now = false
		_restore_baseline_environment()
		_restore_drone_operators()
		_restore_ground_vision()
	else:
		if state != WeatherState.CLEAR:
			state = WeatherState.CLEARING
			_state_timer = 8.0
			_show_toast("SKIES CLEARING — AIR OPERATIONS RESUMING")
	_api.log_info("Weather clearing initiated (instant=%s)." % str(instant))

# ---------------------------------------------------------------------------
# Explosion-Safe Atmosphere (Moderate Sun/Ambient Tint, Full-Screen Mist & Precipitation)
# Note: Never sets env.fog_enabled = true so explosion/smoke quads stay crisp.
# ---------------------------------------------------------------------------

func _apply_atmosphere(delta: float, g: Object) -> void:
	if not _baseline_captured:
		_capture_baseline(g)
	var env: Environment = _get_env(g)
	var sun: DirectionalLight3D = _get_sun(g)
	var wind = g.get("wind")
	if wind == null and g is Node:
		wind = g.get_node_or_null("WindAmbience")

	var vig_col := Color(0.80, 0.86, 0.94, 1.0)
	var precip_col := Color(0.95, 0.98, 1.0, 1.0)
	var weather_idx: int = 0
	var base_fog: float = 0.13
	var edge_fog: float = 0.15
	var wisp_fog: float = 0.11
	var wind_dir := Vector2(0.24, 0.09)
	var target_sun_e: float = _base_sun_energy
	var target_sun_c: Color = _base_sun_color
	var target_amb: float = _base_ambient_energy
	var target_wind: float = _base_wind_want

	match current_weather:
		"blizzard":
			weather_idx = 0
			vig_col = Color(0.80, 0.86, 0.94, 1.0)
			precip_col = Color(0.95, 0.98, 1.0, 1.0)
			base_fog = 0.13
			edge_fog = 0.15
			wisp_fog = 0.11
			wind_dir = Vector2(0.24, 0.09)
			target_sun_e = _base_sun_energy * 0.72
			target_sun_c = Color(0.80, 0.88, 1.0, 1.0)
			target_amb = _base_ambient_energy * 0.90
			target_wind = 0.95
		"sandstorm":
			weather_idx = 1
			vig_col = Color(0.82, 0.65, 0.43, 1.0)
			precip_col = Color(0.92, 0.77, 0.54, 1.0)
			base_fog = 0.15
			edge_fog = 0.16
			wisp_fog = 0.12
			wind_dir = Vector2(0.32, 0.06)
			target_sun_e = _base_sun_energy * 0.76
			target_sun_c = Color(1.0, 0.82, 0.58, 1.0)
			target_amb = _base_ambient_energy * 0.88
			target_wind = 0.95
		"fog":
			weather_idx = 2
			vig_col = Color(0.75, 0.79, 0.84, 1.0)
			precip_col = Color(0.84, 0.88, 0.92, 1.0)
			base_fog = 0.20
			edge_fog = 0.16
			wisp_fog = 0.12
			wind_dir = Vector2(0.06, 0.03)
			target_sun_e = _base_sun_energy * 0.80
			target_sun_c = Color(0.88, 0.90, 0.94, 1.0)
			target_amb = _base_ambient_energy * 0.92
			target_wind = maxf(_base_wind_want, 0.35)
		"rainstorm":
			weather_idx = 3
			vig_col = Color(0.45, 0.54, 0.66, 1.0)
			precip_col = Color(0.78, 0.88, 0.98, 1.0)
			base_fog = 0.09
			edge_fog = 0.13
			wisp_fog = 0.08
			wind_dir = Vector2(0.14, 0.22)
			target_sun_e = _base_sun_energy * 0.62
			target_sun_c = Color(0.74, 0.84, 0.96, 1.0)
			target_amb = _base_ambient_energy * 0.84
			target_wind = 0.88
			if storm_intensity >= 0.65:
				_lightning_timer -= delta
				if _lightning_timer <= 0.0:
					_lightning_timer = _rng.randf_range(5.5, 14.0)
					_lightning_flash = 1.0

	if _lightning_flash > 0.0:
		_lightning_flash = maxf(0.0, _lightning_flash - delta * 5.5)

	var blend: float = clampf(storm_intensity * minf(storm_visual_intensity, 1.35), 0.0, 1.0)
	if env != null:
		if blend <= 0.005:
			env.ambient_light_energy = _base_ambient_energy
		else:
			env.ambient_light_energy = lerpf(_base_ambient_energy, target_amb, blend)

	if sun != null:
		var flash_boost: float = _lightning_flash * 1.25
		sun.light_energy = lerpf(_base_sun_energy, target_sun_e, blend) + flash_boost
		sun.light_color = _base_sun_color.lerp(target_sun_c, blend)

	if wind != null and is_instance_valid(wind):
		wind.set("want", lerpf(_base_wind_want, target_wind, blend))

	var cam_offset := Vector2.ZERO
	var pivot = g.get("_cam_pivot")
	if pivot is Node3D and is_instance_valid(pivot):
		cam_offset = Vector2(pivot.global_position.x, pivot.global_position.z) * 0.008

	var fog_strength: float = blend * clampf(storm_fog_opacity * 1.65, 0.0, 1.65)
	var precip_strength: float = clampf(storm_intensity * storm_visual_intensity, 0.0, 1.5)
	if _vignette_mat != null and is_instance_valid(_vignette_mat):
		_vignette_mat.set_shader_parameter("u_color", vig_col)
		_vignette_mat.set_shader_parameter("u_precip_color", precip_col)
		_vignette_mat.set_shader_parameter("u_weather_type", weather_idx)
		_vignette_mat.set_shader_parameter("u_fog_strength", fog_strength)
		_vignette_mat.set_shader_parameter("u_precip_strength", precip_strength)
		_vignette_mat.set_shader_parameter("u_base_fog", base_fog)
		_vignette_mat.set_shader_parameter("u_edge_fog", edge_fog)
		_vignette_mat.set_shader_parameter("u_wisp_fog", wisp_fog)
		_vignette_mat.set_shader_parameter("u_wind_dir", wind_dir)
		_vignette_mat.set_shader_parameter("u_cam_offset", cam_offset)
	if _vignette_layer != null and is_instance_valid(_vignette_layer):
		_vignette_layer.visible = mod_enabled and _is_match_active(g) and blend > 0.005

# ---------------------------------------------------------------------------
# Gameplay Mechanics: Vision-Only Ground Debuff + Air/Drone Grounding
# ---------------------------------------------------------------------------

func _should_ground_air_units() -> bool:
	if current_weather == "fog" and not fog_grounds_helis:
		return false
	return storm_intensity >= 0.50

func _should_ground_drones() -> bool:
	return block_drones and storm_intensity >= 0.45

func _restore_drone_operators() -> void:
	if _saved_drone_auto.is_empty():
		return
	for s in _api.get_soldiers():
		if not (s is Object) or not is_instance_valid(s):
			continue
		var sid: int = s.get_instance_id()
		if _saved_drone_auto.has(sid):
			var dop = s.get("drone_op")
			if dop != null and is_instance_valid(dop):
				dop.set("auto_enabled", bool(_saved_drone_auto[sid]))
	_saved_drone_auto.clear()

func _apply_vision_scale_to_obj(obj: Object, prop: String, mult: float) -> void:
	if obj == null or not is_instance_valid(obj):
		return
	var raw = obj.get(prop)
	if not (raw is float or raw is int):
		return
	var key: String = "%d:%s" % [obj.get_instance_id(), prop]
	if not _saved_uc_sight.has(key):
		var base_val: float = float(raw)
		if base_val <= 1.0:
			return
		_saved_uc_sight[key] = {
			"obj": obj,
			"prop": prop,
			"base": base_val,
		}
	var entry: Dictionary = _saved_uc_sight[key]
	obj.set(prop, float(entry["base"]) * mult)

func _get_unit_class(obj: Object) -> Object:
	if obj == null or not is_instance_valid(obj):
		return null
	var uc = obj.get("cls")
	if uc is Object and is_instance_valid(uc):
		return uc
	uc = obj.get("unit_class")
	if uc is Object and is_instance_valid(uc):
		return uc
	uc = obj.get("soldier_class")
	if uc is Object and is_instance_valid(uc):
		return uc
	return null

func _apply_ground_vision_debuff() -> void:
	var mult: float = clampf(storm_vision_mult, 0.40, 1.00)
	for s in _api.get_soldiers():
		if not (s is Object) or not is_instance_valid(s) or bool(s.get("dead")):
			continue
		var uc: Object = _get_unit_class(s)
		if uc != null:
			_apply_vision_scale_to_obj(uc, "sight_range", mult)
		_apply_vision_scale_to_obj(s, "sight_range", mult)

	for v in _api.get_vehicles():
		if not (v is Object) or not is_instance_valid(v) or bool(v.get("dead")):
			continue
		if v.get("heli") != null:
			continue
		var vuc: Object = _get_unit_class(v)
		if vuc != null:
			_apply_vision_scale_to_obj(vuc, "sight_range", mult)
		_apply_vision_scale_to_obj(v, "sight_range", mult)
		_apply_vision_scale_to_obj(v, "search_r", mult)

func _restore_ground_vision() -> void:
	if _saved_uc_sight.is_empty():
		_vision_debuff_active = false
		return
	for entry_var in _saved_uc_sight.values():
		if entry_var is Dictionary:
			var obj = entry_var.get("obj")
			if obj is Object and is_instance_valid(obj):
				obj.set(str(entry_var.get("prop", "sight_range")), float(entry_var.get("base", 60.0)))
	_saved_uc_sight.clear()
	_vision_debuff_active = false

func _enforce_storm_grounding(g: Object) -> void:
	# 0. Ground unit vision-only debuff (movement speed is NEVER modified)
	if reduce_ground_vision and storm_intensity >= 0.45:
		_vision_debuff_active = true
		_apply_ground_vision_debuff()
	elif _vision_debuff_active:
		_restore_ground_vision()

	var drones_blocked_now: bool = _should_ground_drones()
	var air_blocked_now: bool = _should_ground_air_units()

	# 1. Jam / ground active FPV drones & stand down drone operators
	if drones_blocked_now:
		if not _drones_grounded_now:
			_drones_grounded_now = true
			_show_toast("STORM INTERFERENCE — FPV DRONES LOST LINK!")
		var d_arr = g.get("drones")
		if d_arr is Array:
			for d in d_arr:
				if d is Object and is_instance_valid(d) and bool(d.get("live")):
					if not bool(d.get("_crash")):
						stat_drones_blocked += 1
						if d.has_method("lose_link"):
							d.call("lose_link")
						elif d.has_method("jam"):
							d.call("jam")
						elif d.has_method("_ditch"):
							d.call("_ditch")
		for s in _api.get_soldiers():
			if not (s is Object) or not is_instance_valid(s) or bool(s.get("dead")):
				continue
			var dop = s.get("drone_op")
			if dop != null and is_instance_valid(dop):
				var sid: int = s.get_instance_id()
				if not _saved_drone_auto.has(sid):
					_saved_drone_auto[sid] = bool(dop.get("auto_enabled"))
				if bool(dop.get("auto_enabled")):
					dop.set("auto_enabled", false)
				if int(dop.get("state")) != 0 and dop.has_method("stand_down"):
					dop.call("stand_down")
	elif _drones_grounded_now:
		_drones_grounded_now = false
		_restore_drone_operators()

	# 2. Safely land & ground airborne helicopters (Hind / Apache / Black Hawk)
	if block_helicopters and air_blocked_now:
		if not _air_grounded_now:
			_air_grounded_now = true
			_show_toast("HIGH WINDS — HELICOPTERS & AIRSTRIKES GROUNDED!")
		var cmd = g.get("command")
		for v in _api.get_vehicles():
			if not (v is Object) or not is_instance_valid(v) or bool(v.get("dead")):
				continue
			var hnode = v.get("heli")
			if hnode == null or not is_instance_valid(hnode):
				continue
			var is_air: bool = bool(hnode.call("airborne")) if hnode.has_method("airborne") else (int(hnode.get("state")) > 0)
			var h_state: int = int(hnode.get("state"))
			if is_air or h_state > 0:
				var land_at: Vector3 = v.global_position if v is Node3D else Vector3.ZERO
				var pad = hnode.get("pad")
				if pad is Vector3 and is_finite(pad.x):
					land_at = pad
				if hnode.has_method("cancel_orders"):
					hnode.call("cancel_orders")
				if cmd != null and is_instance_valid(cmd) and cmd.has_method("land_hull"):
					cmd.call("land_hull", v)
				elif hnode.has_method("land"):
					hnode.call("land", land_at)
				stat_helis_grounded += 1
	elif _air_grounded_now and not air_blocked_now:
		_air_grounded_now = false

	# 3. Cancel active player airstrike targeting lane so strikes are not wasted
	if block_airstrikes and air_blocked_now:
		var cmd2 = g.get("command")
		if cmd2 != null and is_instance_valid(cmd2):
			if cmd2.has_method("airstrike_active") and bool(cmd2.call("airstrike_active")):
				if cmd2.has_method("_end_airstrike"):
					cmd2.call("_end_airstrike")
				stat_airstrikes_blocked += 1
				_show_toast("AIRSTRIKE GROUNDED — SEVERE STORM ACTIVE!")

# ---------------------------------------------------------------------------
# Main Update Loop
# ---------------------------------------------------------------------------

func _process(delta: float) -> void:
	if _api == null or not mod_enabled:
		return
	var g = _api.get_game()
	if g == null or not is_instance_valid(g) or not _is_match_active(g):
		return

	# Advance storm state machine
	_state_timer -= delta
	match state:
		WeatherState.CLEAR:
			storm_intensity = maxf(0.0, storm_intensity - delta * 0.2)
			if _state_timer <= 0.0:
				current_weather = _resolve_next_weather(g)
				state = WeatherState.WARNING
				_state_timer = float(warning_lead_sec)
				_show_toast("WEATHER ALERT: %s APPROACHING IN %ds" % [_weather_label(current_weather), warning_lead_sec])
		WeatherState.WARNING:
			storm_intensity = lerpf(storm_intensity, 0.14, clampf(delta * 0.4, 0.0, 1.0))
			if _state_timer <= 0.0:
				state = WeatherState.RAMP_UP
				_state_timer = 12.0
				_lightning_timer = _rng.randf_range(3.0, 8.0)
				_show_toast("%s HIT THE BATTLEFIELD!" % _weather_label(current_weather))
		WeatherState.RAMP_UP:
			storm_intensity = minf(1.0, storm_intensity + delta / 12.0)
			if storm_intensity >= 0.99 or _state_timer <= 0.0:
				storm_intensity = 1.0
				state = WeatherState.ACTIVE
				_state_timer = float(storm_duration_sec)
		WeatherState.ACTIVE:
			storm_intensity = 1.0
			if _state_timer <= 0.0:
				state = WeatherState.CLEARING
				_state_timer = 12.0
				_show_toast("%s PASSING — VISIBILITY IMPROVING" % _weather_label(current_weather))
		WeatherState.CLEARING:
			storm_intensity = maxf(0.0, storm_intensity - delta / 12.0)
			if storm_intensity <= 0.01 or _state_timer <= 0.0:
				storm_intensity = 0.0
				state = WeatherState.CLEAR
				_state_timer = float(cycle_interval_sec)
				_restore_baseline_environment()
				_restore_drone_operators()
				_restore_ground_vision()
				_show_toast("SKIES CLEAR — DRONES & AIR SUPPORT ONLINE")

	_apply_atmosphere(delta, g)

	# Run vision debuff + drone/heli/airstrike enforcement at 4 Hz
	_gameplay_accum += delta
	if _gameplay_accum >= 0.25:
		_gameplay_accum = 0.0
		_enforce_storm_grounding(g)

	if _toast_timer > 0.0:
		_toast_timer -= delta
		if _toast_lbl != null and is_instance_valid(_toast_lbl):
			if _toast_timer <= 0.0:
				_toast_lbl.visible = false
				_toast_lbl.modulate.a = 1.0
			else:
				_toast_lbl.modulate.a = clampf(_toast_timer, 0.0, 1.0)

# ---------------------------------------------------------------------------
# Edge-Only Screen Vignette & Brief Auto-Fading Transition Alert
# ---------------------------------------------------------------------------

func _build_visual_layers() -> void:
	# 1. Explosion-safe full-screen 3-layer parallax precipitation + drifting storm fog overlay (layer 0 = above 3D world, below game HUD)
	_vignette_layer = CanvasLayer.new()
	_vignette_layer.name = "DynamicWeatherVignette"
	_vignette_layer.layer = 0
	_vignette_layer.visible = false

	_vignette_rect = ColorRect.new()
	_vignette_rect.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_vignette_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE

	var sh := Shader.new()
	sh.code = """shader_type canvas_item;
uniform vec4 u_color : source_color = vec4(0.80, 0.86, 0.94, 1.0);
uniform vec4 u_precip_color : source_color = vec4(0.95, 0.98, 1.0, 1.0);
uniform int u_weather_type = 0;
uniform float u_fog_strength = 0.0;
uniform float u_precip_strength = 0.0;
uniform float u_base_fog = 0.13;
uniform float u_edge_fog = 0.15;
uniform float u_wisp_fog = 0.11;
uniform vec2 u_wind_dir = vec2(0.24, 0.09);
uniform vec2 u_cam_offset = vec2(0.0, 0.0);

float hash21(vec2 p) {
	return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453123);
}

vec2 hash22(vec2 p) {
	vec3 a = fract(p.xyx * vec3(123.34, 456.21, 789.18));
	a += dot(a, a + 45.32);
	return fract(vec2(a.x * a.y, a.y * a.z));
}

float noise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	vec2 u = f * f * (3.0 - 2.0 * f);
	float a = hash21(i);
	float b = hash21(i + vec2(1.0, 0.0));
	float c = hash21(i + vec2(0.0, 1.0));
	float d = hash21(i + vec2(1.0, 1.0));
	return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

float fbm(vec2 p) {
	float v = 0.0;
	float amp = 0.5;
	for (int i = 0; i < 3; i++) {
		v += amp * noise(p);
		p *= 2.03;
		amp *= 0.5;
	}
	return v;
}

float precip_layer(vec2 suv, vec2 dir, vec2 grid_scale, float speed, float density, float size_x, float size_y, float flutter, float seed) {
	vec2 perp = vec2(-dir.y, dir.x);
	vec2 p = vec2(dot(suv, perp), dot(suv, dir)) * grid_scale;
	p.y -= TIME * speed;
	p.x += sin(p.y * 1.15 + TIME * 1.7 + seed) * flutter;

	vec2 cid = floor(p);
	vec2 f = fract(p) - vec2(0.5);

	vec2 rnd = hash22(cid + vec2(seed, seed * 0.37));
	float alive = step(1.0 - density, rnd.x);
	vec2 center = (hash22(cid * 1.73 + vec2(seed * 2.1, 4.3)) - vec2(0.5)) * 0.54;
	vec2 d = (f - center) / vec2(size_x, size_y);
	float dd = dot(d, d);
	return alive * smoothstep(1.0, 0.22, dd) * (0.55 + 0.45 * rnd.y);
}

void fragment() {
	float aspect = SCREEN_PIXEL_SIZE.y / max(SCREEN_PIXEL_SIZE.x, 0.000001);
	vec2 aspect_uv = vec2(UV.x * aspect, UV.y);

	float dist = length((UV - vec2(0.5)) * vec2(1.0, 0.85));
	float edge = smoothstep(0.24, 0.85, dist);
	vec2 uv1 = (aspect_uv + u_cam_offset * 0.4) * vec2(2.6, 2.6) - TIME * u_wind_dir;
	vec2 uv2 = (aspect_uv + u_cam_offset * 0.8) * vec2(4.6, 4.6) - TIME * u_wind_dir * 1.45 + vec2(3.7, 1.9);
	float wisps = 0.6 * fbm(uv1) + 0.4 * fbm(uv2);

	float precip = 0.0;
	if (u_weather_type == 0) {
		vec2 dir = normalize(vec2(0.58, 0.81));
		float l1 = precip_layer(aspect_uv + u_cam_offset * 0.35, dir, vec2(34.0, 34.0), 6.5, 0.42, 0.11, 0.15, 0.18, 11.3);
		float l2 = precip_layer(aspect_uv + u_cam_offset * 0.65, dir, vec2(21.0, 21.0), 9.5, 0.32, 0.12, 0.17, 0.22, 27.9);
		float l3 = precip_layer(aspect_uv + u_cam_offset * 1.00, dir, vec2(12.0, 12.0), 13.5, 0.22, 0.13, 0.19, 0.25, 43.7);
		precip = clamp(l1 * 0.48 + l2 * 0.68 + l3 * 0.85, 0.0, 1.0) * 0.78;
	} else if (u_weather_type == 1) {
		vec2 dir = normalize(vec2(0.96, 0.28));
		float l1 = precip_layer(aspect_uv + u_cam_offset * 0.35, dir, vec2(42.0, 14.0), 13.0, 0.44, 0.10, 0.20, 0.08, 17.1);
		float l2 = precip_layer(aspect_uv + u_cam_offset * 0.65, dir, vec2(28.0, 9.5), 18.0, 0.34, 0.10, 0.21, 0.10, 31.4);
		float l3 = precip_layer(aspect_uv + u_cam_offset * 1.00, dir, vec2(17.0, 6.0), 23.0, 0.24, 0.11, 0.21, 0.12, 53.2);
		precip = clamp(l1 * 0.45 + l2 * 0.62 + l3 * 0.78, 0.0, 1.0) * 0.56;
	} else if (u_weather_type == 2) {
		vec2 dir = normalize(vec2(0.88, 0.47));
		float l1 = precip_layer(aspect_uv + u_cam_offset * 0.50, dir, vec2(16.0, 16.0), 1.6, 0.24, 0.16, 0.16, 0.28, 71.5);
		precip = l1 * 0.22;
	} else {
		vec2 dir = normalize(vec2(0.24, 0.97));
		float l1 = precip_layer(aspect_uv + u_cam_offset * 0.35, dir, vec2(52.0, 11.0), 18.0, 0.45, 0.09, 0.21, 0.0, 5.7);
		float l2 = precip_layer(aspect_uv + u_cam_offset * 0.65, dir, vec2(34.0, 7.5), 24.0, 0.36, 0.09, 0.22, 0.0, 19.3);
		float l3 = precip_layer(aspect_uv + u_cam_offset * 1.00, dir, vec2(20.0, 5.0), 30.0, 0.24, 0.09, 0.22, 0.0, 37.9);
		precip = clamp(l1 * 0.46 + l2 * 0.68 + l3 * 0.85, 0.0, 1.0) * 0.72;
	}

	float fog_alpha = clamp((u_base_fog + edge * u_edge_fog + wisps * u_wisp_fog) * u_fog_strength, 0.0, 0.40);
	float precip_alpha = clamp(precip * u_precip_strength, 0.0, 0.85);
	float out_alpha = clamp(fog_alpha + precip_alpha * (1.0 - fog_alpha * 0.5), 0.0, 0.88);
	vec3 out_rgb = mix(u_color.rgb, u_precip_color.rgb, clamp(precip_alpha / max(out_alpha, 0.001), 0.0, 1.0));
	COLOR = vec4(out_rgb, out_alpha);
}
"""
	_vignette_mat = ShaderMaterial.new()
	_vignette_mat.shader = sh
	_vignette_rect.material = _vignette_mat
	_vignette_layer.add_child(_vignette_rect)
	_api.add_overlay(_vignette_layer)

	# 2. Brief borderless alert label (top-left below F9/F10 badges; auto-fades in 3.5s)
	_alert_layer = CanvasLayer.new()
	_alert_layer.name = "DynamicWeatherAlerts"
	_alert_layer.layer = 115

	_toast_lbl = Label.new()
	_toast_lbl.anchor_left = 0.0
	_toast_lbl.anchor_top = 0.0
	_toast_lbl.offset_left = 14.0
	_toast_lbl.offset_top = 82.0
	_toast_lbl.offset_right = 520.0
	_toast_lbl.offset_bottom = 114.0
	_toast_lbl.add_theme_font_size_override("font_size", 13)
	_toast_lbl.add_theme_color_override("font_color", Color(0.95, 0.85, 0.45))
	_toast_lbl.add_theme_color_override("font_shadow_color", Color(0.0, 0.0, 0.0, 0.85))
	_toast_lbl.add_theme_constant_override("shadow_offset_x", 1)
	_toast_lbl.add_theme_constant_override("shadow_offset_y", 1)
	_toast_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_toast_lbl.visible = false
	_alert_layer.add_child(_toast_lbl)

	_api.add_overlay(_alert_layer)
	_update_ui_visibility()

func _show_toast(msg: String) -> void:
	_toast_msg = msg
	_toast_timer = 3.5
	if _toast_lbl != null and is_instance_valid(_toast_lbl):
		_toast_lbl.text = msg
		_toast_lbl.modulate.a = 1.0
		_toast_lbl.visible = mod_enabled and show_weather_alerts and _is_match_active(_api.get_game())

func _update_ui_visibility() -> void:
	var active: bool = mod_enabled and _is_match_active(_api.get_game())
	if _alert_layer != null and is_instance_valid(_alert_layer):
		_alert_layer.visible = active and show_weather_alerts
	if _vignette_layer != null and is_instance_valid(_vignette_layer):
		_vignette_layer.visible = active and storm_intensity > 0.005
