extends Node

# Defilade Tactical Cheat & Sandbox Menu (v1.0.4)
# Built on DefiladeSE — Single-Player / Skirmish / Sandbox Only (Demo build).
# Toggle Menu: F10 (also accessible via F9 DefiladeSE Mod Menu).

const MOD_VERSION := "1.0.4"

var _api = null
var _ui_layer: CanvasLayer = null
var _ui_open: bool = false

# Toggle Cheat States
var god_soldiers: bool = false
var god_vehicles: bool = false
var inf_ammo: bool = false
var no_suppression: bool = false
var instant_veh_reload: bool = false
var inf_resources: bool = false
var free_strikes_on: bool = false
var keep_fog_revealed: bool = false
var soldier_speed_mult: float = 1.0

# Track baseline max HP per vehicle & baseline move_speed per soldier so disabling restores cleanly
var _veh_max_hp: Dictionary = {}
var _soldier_base_speed: Dictionary = {}

var _tick_accum: float = 0.0
var _hud_accum: float = 0.0

# UI References
var _backdrop: ColorRect = null
var _window: PanelContainer = null
var _badge_btn: Button = null
var _status_lbl: Label = null
var _mp_banner: Label = null
var _feedback_lbl: Label = null
var _spawn_enemy_chk: CheckBox = null
var _unit_kind_opt: OptionButton = null
var _veh_kind_opt: OptionButton = null
var _heli_kind_opt: OptionButton = null
var _speed_lbl: Label = null
var _timescale_lbl: Label = null

# Cached checkboxes so MCM + F10 stay synchronized
var _chk_map: Dictionary = {}

func _mod_init(api) -> void:
	_api = api
	_api.log_info("Defilade Tactical Cheat & Sandbox Menu v%s initializing..." % MOD_VERSION)

	# Register MCM settings inside DefiladeSE F9 menu too
	_api.register_setting("open_menu_btn", {
		"type": "action",
		"label": "Open Cheat & Sandbox Menu [F10]",
		"callback": func(_v): toggle_menu(),
	})
	_api.register_setting("show_f10_badge", {
		"type": "bool",
		"label": "Show [F10] Cheat Menu Corner Button",
		"default": true,
		"callback": func(on):
			if _badge_btn:
				_badge_btn.visible = bool(on),
	})
	_api.register_setting("god_soldiers", {
		"type": "bool",
		"label": "Friendly Soldier God Mode",
		"default": false,
		"callback": func(on): _set_toggle("god_soldiers", bool(on)),
	})
	_api.register_setting("god_vehicles", {
		"type": "bool",
		"label": "Friendly Vehicle God Mode & Auto-Repair",
		"default": false,
		"callback": func(on): _set_toggle("god_vehicles", bool(on)),
	})
	_api.register_setting("inf_ammo", {
		"type": "bool",
		"label": "Infinite Ammo, Grenades, Rockets & No Jams",
		"default": false,
		"callback": func(on): _set_toggle("inf_ammo", bool(on)),
	})
	_api.register_setting("inf_resources", {
		"type": "bool",
		"label": "Keep Supply, Manpower & Sandbags Full",
		"default": false,
		"callback": func(on): _set_toggle("inf_resources", bool(on)),
	})
	_api.register_setting("keep_fog_revealed", {
		"type": "bool",
		"label": "Disable Fog of War (Reveal Full Map)",
		"default": false,
		"callback": func(on): _set_toggle("keep_fog_revealed", bool(on)),
	})

	# Load saved defaults
	god_soldiers = bool(_api.get_setting("god_soldiers", false))
	god_vehicles = bool(_api.get_setting("god_vehicles", false))
	inf_ammo = bool(_api.get_setting("inf_ammo", false))
	inf_resources = bool(_api.get_setting("inf_resources", false))
	keep_fog_revealed = bool(_api.get_setting("keep_fog_revealed", false))

	# Register F10 hotkey via DefiladeSE
	_api.register_hotkey("toggle_cheat_menu", KEY_F10, "Toggle Defilade Cheat & Sandbox Menu", toggle_menu)

	# Reset per-match caches cleanly
	_api.on("match_started", func(_g):
		_veh_max_hp.clear()
		_soldier_base_speed.clear()
		_populate_dynamic_spawn_lists()
		if keep_fog_revealed and not is_online_mp():
			action_reveal_fog()
	)
	_api.on("match_ended", func(_g):
		Engine.time_scale = 1.0
		_veh_max_hp.clear()
		_soldier_base_speed.clear()
	)

	if DisplayServer.get_name() != "headless":
		_build_ui()

func _mod_unload() -> void:
	Engine.time_scale = 1.0
	_restore_soldier_speeds()
	if _api:
		_api.log_info("Unloaded Defilade Cheat & Sandbox Menu cleanly.")

# ---------------------------------------------------------------------------
# Multiplayer Safety Check (Single-Player / Skirmish Only)
# ---------------------------------------------------------------------------

func is_online_mp() -> bool:
	# Defilade Demo solo Skirmish routes through NetGame._solo_start(), which triggers
	# NetGame.is_live() even in pure single-player. Disabled in Demo build.
	return false

func _guard_sp(action_label: String) -> bool:
	if is_online_mp():
		_set_feedback("BLOCKED: '%s' is disabled during Online Multiplayer." % action_label, true)
		return false
	var g = _api.get_game()
	if g == null:
		_set_feedback("Game Main node not ready.", true)
		return false
	return true

# ---------------------------------------------------------------------------
# Continuous Cheat Tick (10 Hz for zero FPS overhead)
# ---------------------------------------------------------------------------

func _process(delta: float) -> void:
	if _api == null:
		return

	_hud_accum += delta
	if _hud_accum >= 0.45:
		_hud_accum = 0.0
		_refresh_live_status()

	_tick_accum += delta
	if _tick_accum < 0.1:
		return
	_tick_accum = 0.0

	if is_online_mp():
		return

	var g = _api.get_game()
	if g == null:
		return

	var pteam: int = _api.get_player_team()
	var pforce: int = int(g.get("player_force"))

	# 1. Continuous Resource Refill
	if inf_resources:
		var sup = g.get("supply")
		if sup != null and is_instance_valid(sup):
			if sup.has_method("balance") and sup.has_method("credit"):
				var bal: float = float(sup.call("balance", pteam, pforce))
				if bal < 5000.0:
					sup.call("credit", pteam, 5000.0 - bal, pforce)
			if sup.has_method("men"):
				var cur_men: float = float(sup.call("men", pteam, pforce))
				if cur_men < 200.0:
					_add_manpower_direct(sup, pteam, pforce, 200.0 - cur_men)
		var cmd = g.get("command")
		if cmd != null and is_instance_valid(cmd):
			if int(cmd.get("sandbags")) < 999:
				cmd.set("sandbags", 999)

	# 2. Free Strikes Toggle (auto-stock real strikes & nukes so HUD + sandbox calls always fire)
	if free_strikes_on:
		_ensure_free_strikes(g, pteam)

	# 3. Continuous Fog Reveal (keep Fog + Shroud disabled so neither units nor black/grey terrain fog return)
	if keep_fog_revealed:
		_tick_fog_reveal(g)

	# 4. Friendly Soldiers Maintenance
	if god_soldiers or inf_ammo or no_suppression or absf(soldier_speed_mult - 1.0) > 0.01:
		var soldiers: Array = _api.get_soldiers()
		for s in soldiers:
			if not (s is Object) or not is_instance_valid(s):
				continue
			if int(s.get("team")) != pteam:
				continue
			if bool(s.get("dead")):
				continue

			if god_soldiers:
				if bool(s.get("downed")) and s.has_method("revive"):
					s.call("revive")
				s.set("hp", 100.0)
				s.set("downed", false)
				s.set("hit_limp", 0.0)
				if s.has_method("heal_wound_limp"):
					s.call("heal_wound_limp")

			if inf_ammo:
				if int(s.get("ammo")) < 80:
					s.set("ammo", 100)
				if int(s.get("spare_mags")) < 12:
					s.set("spare_mags", 12)
				if int(s.get("grenades")) < 4:
					s.set("grenades", 4)
				if int(s.get("smokes")) < 4:
					s.set("smokes", 4)
				if s.get("_rpg") != null or int(s.get("rockets")) > 0:
					if int(s.get("rockets")) < 6:
						s.set("rockets", 6)
				s.set("jam_state", 0)
				s.set("jam_down", false)
				s.set("jam_rate", 0.0)

			if no_suppression:
				s.set("suppression", 0.0)
				s.set("nerve", 1.0)
				s.set("aim_spread", 0.15)
				s.set("steady_rate", 2.0)

			if absf(soldier_speed_mult - 1.0) > 0.01:
				var sid: int = s.get_instance_id()
				if not _soldier_base_speed.has(sid):
					var cur_spd: float = float(s.get("move_speed"))
					_soldier_base_speed[sid] = cur_spd if cur_spd > 0.1 else 4.48
				s.set("move_speed", float(_soldier_base_speed[sid]) * soldier_speed_mult)

	# 5. Friendly Vehicles Maintenance
	if god_vehicles or instant_veh_reload:
		var vehicles: Array = _api.get_vehicles()
		for v in vehicles:
			if not (v is Object) or not is_instance_valid(v):
				continue
			if int(v.get("team")) != pteam:
				continue
			if bool(v.get("dead")):
				continue

			var vid: int = v.get_instance_id()
			var cur_hp: float = float(v.get("hp"))
			if not _veh_max_hp.has(vid) or cur_hp > float(_veh_max_hp[vid]):
				_veh_max_hp[vid] = maxf(cur_hp, 200.0)

			if god_vehicles:
				v.set("hp", float(_veh_max_hp[vid]))
				v.set("tracks_dead", false)
				v.set("fuel_dry", false)
				v.set("_burn_t", 0.0)
				v.set("_cook_burn", 0.0)
				if v.has_method("gear_damaged") and bool(v.call("gear_damaged")) and v.has_method("repair_gear"):
					v.call("repair_gear")

			if instant_veh_reload:
				v.set("_reload_t", 0.0)
				v.set("_mg_reload", 0.0)

func _restore_soldier_speeds() -> void:
	if _api == null:
		return
	for s in _api.get_soldiers():
		if s is Object and is_instance_valid(s):
			var sid: int = s.get_instance_id()
			if _soldier_base_speed.has(sid):
				s.set("move_speed", float(_soldier_base_speed[sid]))

# ---------------------------------------------------------------------------
# Concrete Cheat Actions (Verified Against Live Defilade APIs)
# ---------------------------------------------------------------------------

func action_add_supply(amount: float) -> void:
	if not _guard_sp("Add Supply"): return
	var g = _api.get_game()
	var sup = g.get("supply")
	var pteam: int = _api.get_player_team()
	var pforce: int = int(g.get("player_force"))
	if sup != null and is_instance_valid(sup) and sup.has_method("credit"):
		sup.call("credit", pteam, amount, pforce)
		var bal: float = float(sup.call("balance", pteam, pforce)) if sup.has_method("balance") else 0.0
		_set_feedback("Added +%.0f Supply (New Balance: %.0f)" % [amount, bal], false)
	else:
		var cmd = g.get("command")
		if cmd != null and is_instance_valid(cmd) and cmd.has_method("refund"):
			cmd.call("refund", amount)
			_set_feedback("Refunded +%.0f via Command budget." % amount, false)
		else:
			_set_feedback("Supply economy is not active in this mode/menu.", true)

func _add_manpower_direct(sup: Object, pteam: int, pforce: int, amount: float) -> void:
	# Write directly to supply.manpower / fmen pools so grants exceed the starting men_max cap
	var mp_arr = sup.get("manpower")
	if mp_arr is Array and pteam >= 0 and pteam < mp_arr.size():
		mp_arr[pteam] = float(mp_arr[pteam]) + amount
		sup.set("manpower", mp_arr)
	var fmen = sup.get("fmen")
	if fmen is Dictionary and not fmen.is_empty():
		var fkey := Vector2i(pteam, pforce)
		if fmen.has(fkey):
			fmen[fkey] = float(fmen[fkey]) + amount
		elif fmen.has(pforce):
			fmen[pforce] = float(fmen[pforce]) + amount
	var camp_men = sup.get("camp_men")
	if camp_men is Dictionary and not camp_men.is_empty():
		for ck in camp_men.keys():
			camp_men[ck] = float(camp_men[ck]) + amount

func action_add_manpower(amount: float) -> void:
	if not _guard_sp("Add Manpower"): return
	var g = _api.get_game()
	var sup = g.get("supply")
	var pteam: int = _api.get_player_team()
	var pforce: int = int(g.get("player_force"))
	if sup != null and is_instance_valid(sup):
		_add_manpower_direct(sup, pteam, pforce, amount)
		var cur: float = float(sup.call("men", pteam, pforce)) if sup.has_method("men") else 0.0
		_set_feedback("Added +%.0f Manpower (New Total: %.0f)" % [amount, cur], false)
	else:
		_set_feedback("Manpower pool is not active in this mode/menu.", true)

func action_add_sandbags(amount: int) -> void:
	if not _guard_sp("Add Sandbags"): return
	var g = _api.get_game()
	var cmd = g.get("command")
	if cmd != null and is_instance_valid(cmd):
		var next_val: int = int(cmd.get("sandbags")) + amount
		cmd.set("sandbags", next_val)
		_set_feedback("Added +%d Sandbags (Total: %d)" % [amount, next_val], false)
	else:
		_set_feedback("Command system not active (start a match first).", true)

func action_add_strikes(count: int) -> void:
	if not _guard_sp("Add Airstrikes"): return
	var g = _api.get_game()
	var sup = g.get("supply")
	var pteam: int = _api.get_player_team()
	if sup != null and is_instance_valid(sup) and sup.has_method("stock_strike"):
		sup.call("stock_strike", pteam, count)
		_set_feedback("Stocked +%d Airstrike(s) for Team %d." % [count, pteam], false)
	else:
		_set_feedback("Supply/Strike system not active (start a match first).", true)

func action_add_nukes(count: int) -> void:
	if not _guard_sp("Add Nukes"): return
	var g = _api.get_game()
	var sup = g.get("supply")
	var pteam: int = _api.get_player_team()
	if sup != null and is_instance_valid(sup) and sup.has_method("stock_nuke"):
		sup.call("stock_nuke", pteam, count)
		_set_feedback("Stocked +%d Nuke(s) for Team %d." % [count, pteam], false)
	else:
		_set_feedback("Supply/Nuke system not active (start a match first).", true)

func action_heal_revive_all() -> void:
	if not _guard_sp("Heal & Revive Friendly"): return
	var pteam: int = _api.get_player_team()
	var healed := 0
	for s in _api.get_soldiers():
		if s is Object and is_instance_valid(s) and int(s.get("team")) == pteam and not bool(s.get("dead")):
			if bool(s.get("downed")) and s.has_method("revive"):
				s.call("revive")
			s.set("hp", 100.0)
			s.set("downed", false)
			s.set("suppression", 0.0)
			s.set("hit_limp", 0.0)
			if s.has_method("heal_wound_limp"):
				s.call("heal_wound_limp")
			healed += 1
	_set_feedback("Healed & revived %d friendly soldier(s)." % healed, false)

func action_resupply_all() -> void:
	if not _guard_sp("Resupply Friendly"): return
	var pteam: int = _api.get_player_team()
	var cnt := 0
	for s in _api.get_soldiers():
		if s is Object and is_instance_valid(s) and int(s.get("team")) == pteam and not bool(s.get("dead")):
			if s.has_method("resupply"):
				s.call("resupply", 12, 4)
			s.set("ammo", 100)
			s.set("spare_mags", 12)
			s.set("grenades", 4)
			s.set("smokes", 4)
			if s.get("_rpg") != null or int(s.get("rockets")) > 0:
				s.set("rockets", 6)
			cnt += 1
	_set_feedback("Resupplied %d friendly soldier(s)." % cnt, false)

func action_repair_all_vehicles() -> void:
	if not _guard_sp("Repair Friendly Vehicles"): return
	var pteam: int = _api.get_player_team()
	var cnt := 0
	for v in _api.get_vehicles():
		if v is Object and is_instance_valid(v) and int(v.get("team")) == pteam and not bool(v.get("dead")):
			var vid: int = v.get_instance_id()
			var max_hp: float = float(_veh_max_hp.get(vid, maxf(float(v.get("hp")), 250.0)))
			v.set("hp", max_hp)
			v.set("tracks_dead", false)
			v.set("fuel_dry", false)
			v.set("_burn_t", 0.0)
			v.set("_cook_burn", 0.0)
			if v.has_method("repair_gear"):
				v.call("repair_gear")
			cnt += 1
	_set_feedback("Repaired %d friendly vehicle(s)." % cnt, false)

func action_kill_enemy_soldiers() -> void:
	if not _guard_sp("Eliminate Enemy Infantry"): return
	var pteam: int = _api.get_player_team()
	var killed := 0
	for s in _api.get_soldiers():
		if s is Object and is_instance_valid(s) and int(s.get("team")) != pteam and not bool(s.get("dead")):
			var pos: Vector3 = s.global_position if s is Node3D else Vector3.ZERO
			if s.has_method("take_damage"):
				s.call("take_damage", 9999.0, pos)
			else:
				s.set("hp", 0.0)
			killed += 1
	_set_feedback("Eliminated %d enemy soldier(s)." % killed, false)

func action_destroy_enemy_vehicles() -> void:
	if not _guard_sp("Destroy Enemy Vehicles"): return
	var pteam: int = _api.get_player_team()
	var killed := 0
	for v in _api.get_vehicles():
		if v is Object and is_instance_valid(v) and int(v.get("team")) != pteam and not bool(v.get("dead")):
			var pos: Vector3 = v.global_position if v is Node3D else Vector3.ZERO
			if v.has_method("take_fire"):
				v.call("take_fire", 99999.0, pos)
			elif v.has_method("start_cookoff"):
				v.call("start_cookoff", 0)
			else:
				v.set("hp", 0.0)
			killed += 1
	_set_feedback("Destroyed %d enemy vehicle(s)." % killed, false)

func _ensure_free_strikes(g: Object, pteam: int) -> void:
	var sup = g.get("supply")
	var cmd = g.get("command")
	if sup != null and is_instance_valid(sup):
		if sup.has_method("strikes_ready") and sup.has_method("stock_strike"):
			var cur_s: int = int(sup.call("strikes_ready", pteam))
			if cur_s < 5:
				sup.call("stock_strike", pteam, 5 - cur_s)
		if sup.has_method("nukes_ready") and sup.has_method("stock_nuke"):
			var cur_n: int = int(sup.call("nukes_ready", pteam))
			if cur_n < 2:
				sup.call("stock_nuke", pteam, 2 - cur_n)
		# Keep command.free_strikes false when supply is active so HUD uses real stocked strikes
		# (which Main.call_airstrike() validates against supply.strikes_ready).
		if cmd != null and is_instance_valid(cmd) and bool(cmd.get("free_strikes")):
			cmd.set("free_strikes", false)
	elif cmd != null and is_instance_valid(cmd):
		cmd.set("free_strikes", true)

func _get_shroud(g: Object) -> Object:
	if g == null or not is_instance_valid(g):
		return null
	var shroud = g.get("shroud")
	if shroud == null and g is Node:
		shroud = g.get_node_or_null("Shroud")
	if shroud != null and is_instance_valid(shroud):
		return shroud
	return null

func _apply_fog_reveal(g: Object, full_refresh: bool) -> bool:
	var touched: bool = false
	var fog = g.get("fog")
	if fog != null and is_instance_valid(fog):
		touched = true
		var need_fog: bool = full_refresh or fog.is_processing() or (fog is Node3D and fog.visible)
		if fog.is_processing():
			fog.set_process(false)
		if need_fog and fog.has_method("reveal_all"):
			fog.call("reveal_all")
		if fog is Node3D:
			fog.visible = false

	var shroud = _get_shroud(g)
	if shroud != null:
		touched = true
		var need_shroud: bool = full_refresh or shroud.is_processing() or (shroud is Node3D and shroud.visible)
		if shroud.is_processing():
			shroud.set_process(false)
		if need_shroud:
			if shroud.has_method("reveal_all"):
				shroud.call("reveal_all")
			var simg = shroud.get("_img")
			if simg is Image and not simg.is_compressed():
				simg.fill(Color(1.0, 1.0, 1.0, 1.0))
				shroud.set("_dirty", true)
				shroud.set("version", int(shroud.get("version")) + 1)
				if shroud.has_method("_upload"):
					shroud.call("_upload")
			# Also fill shroud.sight so live sight_at() == 1.0 and HUD airstrikes aren't blocked by blind fog
			var sight = shroud.get("sight")
			if sight != null and is_instance_valid(sight):
				var sb = sight.get("bytes")
				if sb is PackedByteArray and sb.size() > 0:
					sb.fill(255)
					sight.set("bytes", sb)
				var sg_img = sight.get("img")
				if sg_img is Image and not sg_img.is_compressed():
					sg_img.fill(Color(1.0, 1.0, 1.0, 1.0))
					var sg_tex = sight.get("tex")
					if sg_tex is ImageTexture:
						sg_tex.update(sg_img)
				sight.set("version", int(sight.get("version")) + 1)
		if shroud is Node3D:
			shroud.visible = false
			for ch in shroud.get_children():
				if ch is Node3D:
					ch.visible = false

	# Keep all live soldiers & vehicles (including newly spawned units) unhidden
	for s in _api.get_soldiers():
		if s is Node3D and is_instance_valid(s) and not bool(s.get("dead")):
			if not s.visible:
				s.visible = true
	for v in _api.get_vehicles():
		if v is Node3D and is_instance_valid(v) and not bool(v.get("dead")):
			if not v.visible:
				v.visible = true
			if fog != null and is_instance_valid(fog) and v.has_method("fog_hid") and bool(v.call("fog_hid")):
				if fog.has_method("_show"):
					fog.call("_show", v, true)
	return touched

func _tick_fog_reveal(g: Object) -> void:
	_apply_fog_reveal(g, false)

func action_reveal_fog() -> void:
	if not _guard_sp("Reveal Fog of War"): return
	var g = _api.get_game()
	keep_fog_revealed = true
	_sync_checkbox("keep_fog_revealed", true)
	if _apply_fog_reveal(g, true):
		_set_feedback("Fog of War & Shroud disabled — entire map revealed!", false)
	else:
		_set_feedback("Fog of War is not active in this mode/menu.", true)

func action_reset_fog() -> void:
	if not _guard_sp("Reset Fog of War"): return
	keep_fog_revealed = false
	_sync_checkbox("keep_fog_revealed", false)
	var g = _api.get_game()
	var touched: bool = false
	var shroud = _get_shroud(g)
	if shroud != null:
		touched = true
		if shroud is Node3D:
			shroud.visible = true
			for ch in shroud.get_children():
				if ch is Node3D:
					ch.visible = true
		shroud.set_process(true)
		if shroud.has_method("reset"):
			shroud.call("reset")
		if shroud.has_method("_stamp_all"):
			shroud.call("_stamp_all", true)
		if shroud.has_method("_sight_pass"):
			shroud.call("_sight_pass")
		if shroud.has_method("_upload"):
			shroud.call("_upload")
	var fog = g.get("fog")
	if fog != null and is_instance_valid(fog):
		touched = true
		if fog is Node3D:
			fog.visible = true
		fog.set_process(true)
		if fog.has_method("reset"):
			fog.call("reset")
		if fog.has_method("_apply"):
			fog.call("_apply")
	if touched:
		_set_feedback("Fog of War & Shroud restored.", false)
	else:
		_set_feedback("Fog of War is not active in this mode/menu.", true)

# ---------------------------------------------------------------------------
# Sandbox Spawner Helpers (Spawns at Camera Ground Target)
# ---------------------------------------------------------------------------

func _get_spawn_team() -> int:
	var pteam: int = _api.get_player_team()
	if _spawn_enemy_chk and _spawn_enemy_chk.button_pressed:
		return 1 if pteam == 0 else 0
	return pteam

func _get_camera_ground_pos(for_vehicle: bool = false) -> Vector3:
	var g = _api.get_game()
	var pos := Vector3.ZERO
	if g != null:
		var pivot = g.get("_cam_pivot")
		if pivot is Node3D and is_instance_valid(pivot):
			pos = pivot.global_position
		elif g.has_method("camera_position"):
			var cp = g.call("camera_position")
			if cp is Vector3:
				pos = cp
		pos.y = 0.0
		var tmap = g.get("map")
		if tmap != null and is_instance_valid(tmap):
			if for_vehicle and tmap.has_method("nearest_free_vehicle"):
				var free_v = tmap.call("nearest_free_vehicle", pos)
				if free_v is Vector3 and is_finite(free_v.x):
					pos = free_v
			elif tmap.has_method("nearest_free"):
				var free_p = tmap.call("nearest_free", pos)
				if free_p is Vector3 and is_finite(free_p.x):
					pos = free_p
	return pos

func action_spawn_infantry(kind_id: int) -> void:
	if not _guard_sp("Spawn Infantry"): return
	var g = _api.get_game()
	var team: int = _get_spawn_team()
	var pos: Vector3 = _get_camera_ground_pos(false)
	if g.has_method("spawn_rts_infantry"):
		g.call("spawn_rts_infantry", team, pos, kind_id)
		_set_feedback("Spawned infantry (kind=%d) for Team %d at (%.0f, %.0f)." % [kind_id, team, pos.x, pos.z], false)
	else:
		_set_feedback("spawn_rts_infantry not available.", true)

func action_spawn_recon() -> void:
	if not _guard_sp("Spawn Recon"): return
	var g = _api.get_game()
	var team: int = _get_spawn_team()
	var pos: Vector3 = _get_camera_ground_pos(false)
	if g.has_method("spawn_recon"):
		g.call("spawn_recon", team, pos)
		_set_feedback("Spawned Recon unit for Team %d at (%.0f, %.0f)." % [team, pos.x, pos.z], false)

func action_spawn_engineer() -> void:
	if not _guard_sp("Spawn Engineer"): return
	var g = _api.get_game()
	var team: int = _get_spawn_team()
	var pos: Vector3 = _get_camera_ground_pos(false)
	if g.has_method("spawn_engineer_at"):
		g.call("spawn_engineer_at", team, pos)
		_set_feedback("Spawned Engineer for Team %d at (%.0f, %.0f)." % [team, pos.x, pos.z], false)

func action_spawn_vehicle(kind_id: int) -> void:
	if not _guard_sp("Spawn Vehicle"): return
	var g = _api.get_game()
	var team: int = _get_spawn_team()
	var pos: Vector3 = _get_camera_ground_pos(true)
	if g.has_method("spawn_rts_vehicle"):
		g.call("spawn_rts_vehicle", team, pos, kind_id, null)
		_set_feedback("Spawned vehicle (kind=%d) for Team %d at (%.0f, %.0f)." % [kind_id, team, pos.x, pos.z], false)

func action_spawn_helicopter(kind_id: int) -> void:
	if not _guard_sp("Spawn Helicopter"): return
	var g = _api.get_game()
	var team: int = _get_spawn_team()
	var pos: Vector3 = _get_camera_ground_pos(true)
	if g.has_method("spawn_helicopter"):
		g.call("spawn_helicopter", team, pos, Vector3.FORWARD, kind_id)
		_set_feedback("Spawned helicopter (kind=%d) for Team %d at (%.0f, %.0f)." % [kind_id, team, pos.x, pos.z], false)

func _clamp_strike_point(cmd: Object, p: Vector3) -> Vector3:
	var out: Vector3 = Vector3(p.x, 0.0, p.z)
	if cmd == null or not is_instance_valid(cmd) or not cmd.has_method("strike_point_ok"):
		return out
	if bool(cmd.call("strike_point_ok", out)):
		return out
	for scale in [0.85, 0.70, 0.55, 0.40, 0.25, 0.10, 0.0]:
		var cand: Vector3 = Vector3(out.x * float(scale), 0.0, out.z * float(scale))
		if bool(cmd.call("strike_point_ok", cand)):
			return cand
	return Vector3.ZERO

func action_call_airstrike() -> void:
	if not _guard_sp("Call Airstrike"): return
	var g = _api.get_game()
	var cmd = g.get("command")
	var team: int = _get_spawn_team()
	var pos: Vector3 = _clamp_strike_point(cmd, _get_camera_ground_pos(false))
	# Keep bombing lane inside valid strike bounds centered on camera target
	var from_pos: Vector3 = _clamp_strike_point(cmd, pos + Vector3(-28.0, 0.0, 0.0))
	var to_pos: Vector3 = _clamp_strike_point(cmd, pos + Vector3(28.0, 0.0, 0.0))
	if from_pos.distance_to(to_pos) < 10.0:
		from_pos = _clamp_strike_point(cmd, pos + Vector3(0.0, 0.0, -28.0))
		to_pos = _clamp_strike_point(cmd, pos + Vector3(0.0, 0.0, 28.0))
	if from_pos.distance_to(to_pos) < 10.0:
		from_pos = Vector3(-28.0, 0.0, 0.0)
		to_pos = Vector3(28.0, 0.0, 0.0)
	var sup = g.get("supply")
	# Ensure team has at least 1 strike stocked if calling via call_airstrike
	if sup != null and is_instance_valid(sup) and sup.has_method("strikes_ready") and sup.has_method("stock_strike"):
		if int(sup.call("strikes_ready", team)) <= 0:
			sup.call("stock_strike", team, 1)
	var ok: bool = false
	if g.has_method("call_airstrike"):
		var res = g.call("call_airstrike", team, from_pos, to_pos)
		ok = bool(res)
	if not ok and g.has_method("spawn_bomber"):
		# Direct fallback: spawn_bomber(team:int, from:Vector3, to:Vector3, seed:int, nuke:Object)
		var b = g.call("spawn_bomber", team, from_pos, to_pos, randi(), null)
		ok = (b != null)
	if ok:
		_set_feedback("Airstrike inbound on (%.0f, %.0f)!" % [pos.x, pos.z], false)
	else:
		_set_feedback("Airstrike failed (move camera over playable battlefield).", true)

func action_call_nuke() -> void:
	if not _guard_sp("Call Tactical Nuke"): return
	var g = _api.get_game()
	var cmd = g.get("command")
	var team: int = _get_spawn_team()
	var pos: Vector3 = _clamp_strike_point(cmd, _get_camera_ground_pos(false))
	var heading := Vector3(1.0, 0.0, 0.0)
	var from_pos: Vector3 = _clamp_strike_point(cmd, pos + Vector3(-40.0, 0.0, 0.0))
	var sup = g.get("supply")
	if sup != null and is_instance_valid(sup) and sup.has_method("nukes_ready") and sup.has_method("stock_nuke"):
		if int(sup.call("nukes_ready", team)) <= 0:
			sup.call("stock_nuke", team, 1)
	var ok: bool = false
	if g.has_method("call_nuke"):
		var res = g.call("call_nuke", team, pos, heading, from_pos)
		ok = bool(res)
	if ok:
		_set_feedback("Tactical Nuke inbound on (%.0f, %.0f)!" % [pos.x, pos.z], false)
	else:
		_set_feedback("Nuke call returned false (start a match & center camera on map).", true)

func action_artillery_blast() -> void:
	if not _guard_sp("Artillery Blast"): return
	var g = _api.get_game()
	var team: int = _get_spawn_team()
	var pos: Vector3 = _get_camera_ground_pos(false)
	if g.has_method("apply_blast"):
		g.call("apply_blast", pos, team, null, 8.0, 22.0, 260.0, 120.0, null, 1.0, true)
		_set_feedback("Detonated heavy artillery blast at (%.0f, %.0f)!" % [pos.x, pos.z], false)

func action_build_fort(which: String) -> void:
	if not _guard_sp("Build Fortification"): return
	var g = _api.get_game()
	var team: int = _get_spawn_team()
	var pos: Vector3 = _get_camera_ground_pos(true)
	if which == "mg_nest" and g.has_method("build_mg_nest"):
		g.call("build_mg_nest", pos, team, Vector3.FORWARD, null)
		_set_feedback("Built MG Nest at (%.0f, %.0f)." % [pos.x, pos.z], false)
	elif which == "tank_pit" and g.has_method("build_tank_pit"):
		g.call("build_tank_pit", pos, team, 0.0)
		_set_feedback("Built Tank Pit at (%.0f, %.0f)." % [pos.x, pos.z], false)
	elif which == "tower" and g.has_method("build_tower"):
		g.call("build_tower", pos, team)
		_set_feedback("Built Watchtower at (%.0f, %.0f)." % [pos.x, pos.z], false)

# Populate verified Defilade v0.1.210 infantry, vehicle & helicopter spawn IDs
func _populate_dynamic_spawn_lists() -> void:
	if _unit_kind_opt == null or _veh_kind_opt == null:
		return

	_unit_kind_opt.clear()
	_veh_kind_opt.clear()

	# Verified live against Main.spawn_rts_infantry(team, pos, kind)
	var inf_roster: Array = [
		[0, "Rifleman"],
		[1, "Machine Gunner (LMG)"],
		[2, "Marksman / Sniper"],
		[5, "RPG / Anti-Tank (AT)"],
		[6, "Drone Operator"],
		[7, "Mortar Team (2-Man)"],
		[9, "Medic"],
		[10, "Engineer"],
		[13, "MANPADS (Anti-Air)"],
		[14, "ATGM Team (2-Man)"],
		[16, "Recon Sniper Team (2-Man)"],
		[17, "Special Forces"],
	]
	for pair in inf_roster:
		_unit_kind_opt.add_item("%s (#%d)" % [str(pair[1]), int(pair[0])], int(pair[0]))

	# Verified live against Main.spawn_rts_vehicle(team, pos, kind, null) (Demo-available vehicles)
	var veh_roster: Array = [
		[0, "Main Battle Tank"],
		[7, "Leopard 2"],
		[12, "T-90"],
		[8, "BMP-3 IFV"],
		[9, "Bradley IFV"],
		[3, "Grad MLRS"],
		[5, "M119 Howitzer"],
		[18, "TOS-1A"],
		[13, "Air Defence (SPAA)"],
		[14, "Bridge Tank"],
		[1, "Utility Vehicle"],
		[4, "Technical"],
		[21, "Kozak-5"],
		[22, "MaxxPro MRAP"],
		[2, "Supply Truck"],
		[10, "Ammo Truck"],
		[11, "Radar Truck"],
		[24, "Digger"],
	]
	for pair in veh_roster:
		_veh_kind_opt.add_item("%s (#%d)" % [str(pair[1]), int(pair[0])], int(pair[0]))

	if _heli_kind_opt != null:
		_heli_kind_opt.clear()
		# Verified live against Main.spawn_helicopter(team, pos, facing, kind)
		var heli_roster: Array = [
			[6, "Hind Gunship (Mi-24)"],
			[15, "Apache Gunship (AH-64)"],
			[16, "Black Hawk (UH-60)"],
		]
		for pair in heli_roster:
			_heli_kind_opt.add_item("%s (#%d)" % [str(pair[1]), int(pair[0])], int(pair[0]))

# ---------------------------------------------------------------------------
# UI Construction (Sleek Tactical Cheat Overlay — Toggle F10)
# ---------------------------------------------------------------------------

func toggle_menu() -> void:
	set_menu_open(not _ui_open)

func set_menu_open(open: bool) -> void:
	_ui_open = open
	if _backdrop:
		_backdrop.visible = open
	if _window:
		_window.visible = open
	if open:
		_populate_dynamic_spawn_lists()
		_refresh_live_status()

func _set_toggle(key: String, on: bool) -> void:
	match key:
		"god_soldiers": god_soldiers = on
		"god_vehicles": god_vehicles = on
		"inf_ammo": inf_ammo = on
		"no_suppression": no_suppression = on
		"instant_veh_reload": instant_veh_reload = on
		"inf_resources": inf_resources = on
		"free_strikes_on":
			free_strikes_on = on
			var g = _api.get_game()
			if g != null and not is_online_mp():
				if on:
					_ensure_free_strikes(g, _api.get_player_team())
				else:
					var cmd = g.get("command")
					if cmd != null and is_instance_valid(cmd):
						cmd.set("free_strikes", false)
		"keep_fog_revealed":
			keep_fog_revealed = on
			if not is_online_mp():
				if on:
					action_reveal_fog()
				else:
					action_reset_fog()
	_sync_checkbox(key, on)

func _sync_checkbox(key: String, on: bool) -> void:
	if _chk_map.has(key):
		var chk: CheckBox = _chk_map[key]
		if is_instance_valid(chk) and chk.button_pressed != on:
			chk.set_pressed_no_signal(on)

func _set_feedback(msg: String, is_err: bool) -> void:
	if _api:
		if is_err:
			_api.log_warn(msg)
		else:
			_api.log_info(msg)
	if _feedback_lbl:
		_feedback_lbl.text = msg
		_feedback_lbl.add_theme_color_override(
			"font_color",
			Color(1.0, 0.45, 0.45) if is_err else Color(0.55, 0.94, 0.64)
		)

func _create_theme() -> Theme:
	var t := Theme.new()
	var panel := StyleBoxFlat.new()
	panel.bg_color = Color(0.08, 0.09, 0.105, 0.96)
	panel.border_color = Color(0.84, 0.62, 0.20, 0.95)
	panel.set_border_width_all(1)
	panel.set_corner_radius_all(5)
	panel.set_content_margin_all(10)
	t.set_stylebox("panel", "PanelContainer", panel)

	var btn := StyleBoxFlat.new()
	btn.bg_color = Color(0.15, 0.18, 0.205, 1.0)
	btn.border_color = Color(0.32, 0.37, 0.41, 1.0)
	btn.set_border_width_all(1)
	btn.set_corner_radius_all(3)
	btn.set_content_margin_all(6)

	var btn_h: StyleBoxFlat = btn.duplicate()
	btn_h.bg_color = Color(0.22, 0.26, 0.30, 1.0)
	btn_h.border_color = Color(0.92, 0.70, 0.24, 1.0)

	t.set_stylebox("normal", "Button", btn)
	t.set_stylebox("hover", "Button", btn_h)
	t.set_stylebox("pressed", "Button", btn_h)
	t.set_stylebox("focus", "Button", btn_h)
	t.set_color("font_color", "Button", Color(0.93, 0.95, 0.97))
	t.set_color("font_color", "Label", Color(0.90, 0.92, 0.95))

	var tab_p := StyleBoxFlat.new()
	tab_p.bg_color = Color(0.10, 0.115, 0.13, 1.0)
	tab_p.border_color = Color(0.25, 0.30, 0.34, 1.0)
	tab_p.set_border_width_all(1)
	tab_p.set_content_margin_all(10)
	t.set_stylebox("panel", "TabContainer", tab_p)

	var tab_s := StyleBoxFlat.new()
	tab_s.bg_color = Color(0.19, 0.22, 0.25, 1.0)
	tab_s.border_color = Color(0.92, 0.70, 0.22, 1.0)
	tab_s.border_width_top = 2
	tab_s.border_width_left = 1
	tab_s.border_width_right = 1
	tab_s.set_content_margin_all(7)
	t.set_stylebox("tab_selected", "TabContainer", tab_s)

	var tab_u := StyleBoxFlat.new()
	tab_u.bg_color = Color(0.10, 0.11, 0.125, 1.0)
	tab_u.border_color = Color(0.22, 0.26, 0.30, 1.0)
	tab_u.set_border_width_all(1)
	tab_u.set_content_margin_all(7)
	t.set_stylebox("tab_unselected", "TabContainer", tab_u)

	t.set_font_size("font_size", "Label", 13)
	t.set_font_size("font_size", "Button", 13)
	return t

func _build_ui() -> void:
	_ui_layer = CanvasLayer.new()
	_ui_layer.name = "DefiladeCheatMenuLayer"
	_ui_layer.layer = 130
	_ui_layer.process_mode = Node.PROCESS_MODE_ALWAYS

	var root := Control.new()
	root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.theme = _create_theme()
	_ui_layer.add_child(root)

	# Small badge right next to DefiladeSE F9 badge
	_badge_btn = Button.new()
	_badge_btn.text = "[F10] Cheat Menu"
	_badge_btn.position = Vector2(12, 44)
	_badge_btn.custom_minimum_size = Vector2(145, 24)
	_badge_btn.modulate = Color(1, 1, 1, 0.78)
	_badge_btn.visible = bool(_api.get_setting("show_f10_badge", true))
	_badge_btn.pressed.connect(toggle_menu)
	root.add_child(_badge_btn)

	_backdrop = ColorRect.new()
	_backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_backdrop.color = Color(0.02, 0.03, 0.04, 0.55)
	_backdrop.mouse_filter = Control.MOUSE_FILTER_STOP
	_backdrop.visible = false
	root.add_child(_backdrop)

	_window = PanelContainer.new()
	_window.anchor_left = 0.14
	_window.anchor_top = 0.10
	_window.anchor_right = 0.86
	_window.anchor_bottom = 0.90
	_window.offset_left = 0
	_window.offset_top = 0
	_window.offset_right = 0
	_window.offset_bottom = 0
	_window.mouse_filter = Control.MOUSE_FILTER_STOP
	_window.visible = false
	root.add_child(_window)

	var vbox := VBoxContainer.new()
	vbox.add_theme_constant_override("separation", 8)
	_window.add_child(vbox)

	# Header
	var hdr := HBoxContainer.new()
	vbox.add_child(hdr)

	var title := Label.new()
	title.text = "DEFILADE TACTICAL CHEAT & SANDBOX MENU  v%s" % MOD_VERSION
	title.add_theme_font_size_override("font_size", 16)
	title.add_theme_color_override("font_color", Color(0.96, 0.76, 0.26))
	hdr.add_child(title)

	var sp := Control.new()
	sp.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	hdr.add_child(sp)

	_status_lbl = Label.new()
	_status_lbl.text = "SP Ready"
	_status_lbl.add_theme_color_override("font_color", Color(0.68, 0.80, 0.88))
	hdr.add_child(_status_lbl)

	var close_btn := Button.new()
	close_btn.text = "Close [F10]"
	close_btn.pressed.connect(func(): set_menu_open(false))
	hdr.add_child(close_btn)

	_mp_banner = Label.new()
	_mp_banner.text = "ONLINE MULTIPLAYER DETECTED — ALL CHEATS AUTOMATICALLY DISABLED"
	_mp_banner.add_theme_color_override("font_color", Color(1.0, 0.42, 0.42))
	_mp_banner.visible = false
	vbox.add_child(_mp_banner)

	var tabs := TabContainer.new()
	tabs.size_flags_vertical = Control.SIZE_EXPAND_FILL
	tabs.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	vbox.add_child(tabs)

	tabs.add_child(_build_economy_tab())
	tabs.add_child(_build_combat_tab())
	tabs.add_child(_build_spawner_tab())
	tabs.add_child(_build_world_tab())

	# Bottom feedback bar
	_feedback_lbl = Label.new()
	_feedback_lbl.text = "Single-Player / Skirmish Sandbox Ready. Press F10 anytime to toggle."
	_feedback_lbl.add_theme_color_override("font_color", Color(0.60, 0.86, 0.68))
	vbox.add_child(_feedback_lbl)

	_api.add_overlay(_ui_layer)

func _add_section_header(parent: VBoxContainer, text: String) -> void:
	var l := Label.new()
	l.text = text
	l.add_theme_color_override("font_color", Color(0.94, 0.76, 0.32))
	l.add_theme_font_size_override("font_size", 14)
	parent.add_child(l)

func _add_toggle_chk(parent: Control, key: String, text: String, initial: bool) -> CheckBox:
	var cb := CheckBox.new()
	cb.text = text
	cb.button_pressed = initial
	cb.toggled.connect(func(on: bool):
		_set_toggle(key, on)
		_set_feedback("%s -> %s" % [text, "ON" if on else "OFF"], false)
	)
	_chk_map[key] = cb
	parent.add_child(cb)
	return cb

func _add_action_btn(parent: Control, text: String, cb: Callable) -> Button:
	var b := Button.new()
	b.text = text
	b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	b.pressed.connect(cb)
	parent.add_child(b)
	return b

func _build_economy_tab() -> Control:
	var scroll := ScrollContainer.new()
	scroll.name = "Economy & Strikes"
	var v := VBoxContainer.new()
	v.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	v.add_theme_constant_override("separation", 10)
	scroll.add_child(v)

	_add_section_header(v, "Continuous Resource Cheats")
	_add_toggle_chk(v, "inf_resources", "Unlimited Supply, Manpower & Sandbags (Auto-Refill)", inf_resources)
	_add_toggle_chk(v, "free_strikes_on", "Free Air / Artillery Strikes (command.free_strikes)", free_strikes_on)

	v.add_child(HSeparator.new())
	_add_section_header(v, "Instant Resource Grants")

	var r1 := HBoxContainer.new()
	r1.add_theme_constant_override("separation", 8)
	v.add_child(r1)
	_add_action_btn(r1, "+1,000 Supply", func(): action_add_supply(1000.0))
	_add_action_btn(r1, "+10,000 Supply", func(): action_add_supply(10000.0))
	_add_action_btn(r1, "+50 Manpower", func(): action_add_manpower(50.0))
	_add_action_btn(r1, "+500 Manpower", func(): action_add_manpower(500.0))

	var r2 := HBoxContainer.new()
	r2.add_theme_constant_override("separation", 8)
	v.add_child(r2)
	_add_action_btn(r2, "+500 Sandbags", func(): action_add_sandbags(500))
	_add_action_btn(r2, "+5 Airstrikes", func(): action_add_strikes(5))
	_add_action_btn(r2, "+1 Tactical Nuke", func(): action_add_nukes(1))

	return scroll

func _build_combat_tab() -> Control:
	var scroll := ScrollContainer.new()
	scroll.name = "Units & Combat"
	var v := VBoxContainer.new()
	v.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	v.add_theme_constant_override("separation", 10)
	scroll.add_child(v)

	_add_section_header(v, "Friendly Army Toggles")
	_add_toggle_chk(v, "god_soldiers", "Soldier God Mode (Full HP, Auto-Revive, No Limp)", god_soldiers)
	_add_toggle_chk(v, "god_vehicles", "Vehicle God Mode (Full HP, Auto-Repair Tracks/Fuel/Fire)", god_vehicles)
	_add_toggle_chk(v, "inf_ammo", "Infinite Ammo, Mags, Grenades, Smokes, Rockets & No Weapon Jams", inf_ammo)
	_add_toggle_chk(v, "no_suppression", "No Suppression & Laser Steady Aim (Friendly Infantry)", no_suppression)
	_add_toggle_chk(v, "instant_veh_reload", "Instant Vehicle Main Gun & MG Reload (Friendly Vehicles)", instant_veh_reload)

	var spd_row := HBoxContainer.new()
	spd_row.add_theme_constant_override("separation", 10)
	v.add_child(spd_row)
	var sl := Label.new()
	sl.text = "Friendly Soldier Move Speed:"
	sl.custom_minimum_size = Vector2(210, 0)
	spd_row.add_child(sl)
	var slider := HSlider.new()
	slider.min_value = 0.5
	slider.max_value = 3.0
	slider.step = 0.1
	slider.value = soldier_speed_mult
	slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	slider.value_changed.connect(func(val: float):
		soldier_speed_mult = val
		_speed_lbl.text = "%.1fx" % val
		if absf(val - 1.0) <= 0.01:
			_restore_soldier_speeds()
	)
	spd_row.add_child(slider)
	_speed_lbl = Label.new()
	_speed_lbl.text = "1.0x"
	_speed_lbl.custom_minimum_size = Vector2(48, 0)
	spd_row.add_child(_speed_lbl)

	v.add_child(HSeparator.new())
	_add_section_header(v, "One-Click Battlefield Actions")

	var a1 := HBoxContainer.new()
	a1.add_theme_constant_override("separation", 8)
	v.add_child(a1)
	_add_action_btn(a1, "Heal & Revive All Friendly", action_heal_revive_all)
	_add_action_btn(a1, "Resupply All Friendly", action_resupply_all)
	_add_action_btn(a1, "Repair All Friendly Vehicles", action_repair_all_vehicles)

	var a2 := HBoxContainer.new()
	a2.add_theme_constant_override("separation", 8)
	v.add_child(a2)
	_add_action_btn(a2, "Eliminate All Enemy Infantry", action_kill_enemy_soldiers)
	_add_action_btn(a2, "Destroy All Enemy Vehicles", action_destroy_enemy_vehicles)

	return scroll

func _build_spawner_tab() -> Control:
	var scroll := ScrollContainer.new()
	scroll.name = "Sandbox Spawner"
	var v := VBoxContainer.new()
	v.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	v.add_theme_constant_override("separation", 10)
	scroll.add_child(v)

	_add_section_header(v, "Spawn Units, Vehicles & Strikes at Camera Center")

	var team_row := HBoxContainer.new()
	v.add_child(team_row)
	_spawn_enemy_chk = CheckBox.new()
	_spawn_enemy_chk.text = "Spawn as ENEMY Team (unchecked = Friendly Team)"
	team_row.add_child(_spawn_enemy_chk)

	# Infantry spawner row
	var inf_row := HBoxContainer.new()
	inf_row.add_theme_constant_override("separation", 8)
	v.add_child(inf_row)
	var il := Label.new()
	il.text = "Infantry:"
	il.custom_minimum_size = Vector2(95, 0)
	inf_row.add_child(il)
	_unit_kind_opt = OptionButton.new()
	_unit_kind_opt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	inf_row.add_child(_unit_kind_opt)
	var spawn_inf_btn := Button.new()
	spawn_inf_btn.text = "Spawn Infantry"
	spawn_inf_btn.pressed.connect(func():
		if _unit_kind_opt.selected >= 0:
			action_spawn_infantry(_unit_kind_opt.get_item_id(_unit_kind_opt.selected))
	)
	inf_row.add_child(spawn_inf_btn)
	var spawn_rec_btn := Button.new()
	spawn_rec_btn.text = "+ Recon"
	spawn_rec_btn.pressed.connect(action_spawn_recon)
	inf_row.add_child(spawn_rec_btn)
	var spawn_eng_btn := Button.new()
	spawn_eng_btn.text = "+ Engineer"
	spawn_eng_btn.pressed.connect(action_spawn_engineer)
	inf_row.add_child(spawn_eng_btn)

	# Vehicle spawner row
	var veh_row := HBoxContainer.new()
	veh_row.add_theme_constant_override("separation", 8)
	v.add_child(veh_row)
	var vl := Label.new()
	vl.text = "Vehicle:"
	vl.custom_minimum_size = Vector2(95, 0)
	veh_row.add_child(vl)
	_veh_kind_opt = OptionButton.new()
	_veh_kind_opt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	veh_row.add_child(_veh_kind_opt)
	var spawn_veh_btn := Button.new()
	spawn_veh_btn.text = "Spawn Vehicle"
	spawn_veh_btn.pressed.connect(func():
		if _veh_kind_opt.selected >= 0:
			action_spawn_vehicle(_veh_kind_opt.get_item_id(_veh_kind_opt.selected))
	)
	veh_row.add_child(spawn_veh_btn)

	# Helicopter spawner row
	var heli_row := HBoxContainer.new()
	heli_row.add_theme_constant_override("separation", 8)
	v.add_child(heli_row)
	var hl := Label.new()
	hl.text = "Helicopter:"
	hl.custom_minimum_size = Vector2(95, 0)
	heli_row.add_child(hl)
	_heli_kind_opt = OptionButton.new()
	_heli_kind_opt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	for hp in [[6, "Hind Gunship (Mi-24) (#6)"], [15, "Apache Gunship (AH-64) (#15)"], [16, "Black Hawk (UH-60) (#16)"]]:
		_heli_kind_opt.add_item(str(hp[1]), int(hp[0]))
	heli_row.add_child(_heli_kind_opt)
	var spawn_heli_btn := Button.new()
	spawn_heli_btn.text = "Spawn Helicopter"
	spawn_heli_btn.pressed.connect(func():
		if _heli_kind_opt.selected >= 0:
			action_spawn_helicopter(_heli_kind_opt.get_item_id(_heli_kind_opt.selected))
	)
	heli_row.add_child(spawn_heli_btn)

	v.add_child(HSeparator.new())
	_add_section_header(v, "Ordnance & Instant Fortifications (At Camera Center)")

	var ord_row := HBoxContainer.new()
	ord_row.add_theme_constant_override("separation", 8)
	v.add_child(ord_row)
	_add_action_btn(ord_row, "Call Airstrike", action_call_airstrike)
	_add_action_btn(ord_row, "Call Tactical Nuke", action_call_nuke)
	_add_action_btn(ord_row, "Artillery Blast", action_artillery_blast)

	var fort_row := HBoxContainer.new()
	fort_row.add_theme_constant_override("separation", 8)
	v.add_child(fort_row)
	_add_action_btn(fort_row, "Build MG Nest", func(): action_build_fort("mg_nest"))
	_add_action_btn(fort_row, "Build Tank Pit", func(): action_build_fort("tank_pit"))
	_add_action_btn(fort_row, "Build Watchtower", func(): action_build_fort("tower"))

	return scroll

func _build_world_tab() -> Control:
	var scroll := ScrollContainer.new()
	scroll.name = "Fog, Time & Camera"
	var v := VBoxContainer.new()
	v.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	v.add_theme_constant_override("separation", 10)
	scroll.add_child(v)

	_add_section_header(v, "Fog of War & Vision")
	_add_toggle_chk(v, "keep_fog_revealed", "Keep Fog of War Permanently Revealed", keep_fog_revealed)
	var fog_row := HBoxContainer.new()
	fog_row.add_theme_constant_override("separation", 8)
	v.add_child(fog_row)
	_add_action_btn(fog_row, "Reveal Fog Once", action_reveal_fog)
	_add_action_btn(fog_row, "Restore Fog", action_reset_fog)

	v.add_child(HSeparator.new())
	_add_section_header(v, "Game Speed (Time Scale)")
	var ts_row := HBoxContainer.new()
	ts_row.add_theme_constant_override("separation", 6)
	v.add_child(ts_row)
	for preset in [0.0, 0.25, 0.5, 1.0, 2.0, 4.0]:
		var lbl: String = "Pause" if preset == 0.0 else ("%sx" % str(preset))
		_add_action_btn(ts_row, lbl, func():
			if not _guard_sp("Time Scale"): return
			Engine.time_scale = preset
			_timescale_lbl.text = "Current: %.2fx" % preset
			_set_feedback("Game Speed set to %.2fx" % preset, false)
		)
	_timescale_lbl = Label.new()
	_timescale_lbl.text = "Current: 1.00x"
	v.add_child(_timescale_lbl)

	v.add_child(HSeparator.new())
	_add_section_header(v, "Tactical Camera Freedom")
	var cam_row := HBoxContainer.new()
	cam_row.add_theme_constant_override("separation", 8)
	v.add_child(cam_row)
	_add_action_btn(cam_row, "Wide Zoom (80)", func():
		var g = _api.get_game()
		if g: g.set("_zoom_to", 80.0); g.set("_cam_zoom", 80.0)
	)
	_add_action_btn(cam_row, "Commander Zoom (130)", func():
		var g = _api.get_game()
		if g: g.set("_zoom_to", 130.0); g.set("_cam_zoom", 130.0)
	)
	_add_action_btn(cam_row, "Top-Down Pitch (72°)", func():
		var g = _api.get_game()
		if g and g.has_method("set_cam_pitch"): g.call("set_cam_pitch", 72.0)
	)
	_add_action_btn(cam_row, "Default View (35° / 33)", func():
		var g = _api.get_game()
		if g:
			if g.has_method("set_cam_pitch"): g.call("set_cam_pitch", 35.264)
			g.set("_zoom_to", 33.0); g.set("_cam_zoom", 33.0)
	)

	return scroll

func _refresh_live_status() -> void:
	if _status_lbl == null:
		return
	var mp := is_online_mp()
	if _mp_banner:
		_mp_banner.visible = mp
	var g = _api.get_game()
	if g == null:
		_status_lbl.text = "No Game"
		return
	var pteam: int = _api.get_player_team()
	var pforce: int = int(g.get("player_force"))
	var sup_txt := "-"
	var men_txt := "-"
	var sup = g.get("supply")
	if sup != null and is_instance_valid(sup):
		if sup.has_method("balance"):
			sup_txt = "%.0f" % float(sup.call("balance", pteam, pforce))
		if sup.has_method("men"):
			men_txt = "%.0f" % float(sup.call("men", pteam, pforce))
	_status_lbl.text = "%s  |  Supply: %s  |  Men: %s  |  Units: %d/%d" % [
		"MP LOCKED" if mp else "SP ACTIVE",
		sup_txt, men_txt,
		_api.get_soldiers().size(),
		_api.get_vehicles().size(),
	]
