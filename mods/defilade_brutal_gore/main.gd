extends Node

# Defilade: Brutal Gore & Persistent Battlefield (v1.0.0)
# Built on DefiladeSE — Hooks Defilade's native GPU BloodMist, BloodBurst, BloodDust,
# arena.blood terrain shader (2048 slots, 0 extra draw calls), soldier.blood uniform
# soaking, vehicle cookoffs/hull parts, and adds FPS-optimized corpse/wreck persistence
# + single-draw-call GPU MultiMesh explosive trauma debris.

const MOD_VERSION := "1.0.0"

var _api = null

# Configurable Settings (Live-editable via F9 -> Mods & Settings)
var mod_enabled: bool = true
var preset_name: String = "Brutal"
var blood_intensity: float = 2.5
var bleed_trails: bool = true
var explosive_trauma: bool = true
var persistent_corpses: bool = true
var max_corpses: int = 200
var optimize_corpses: bool = true
var disable_old_corpse_shadows: bool = true
var persistent_wrecks: bool = true
var max_wrecks: int = 50
var brutal_cookoffs: bool = true

# Runtime Tracking State (cleared on match_started / match_ended)
var _soldier_state: Dictionary = {}   # int(instance_id) -> Dictionary
var _vehicle_state: Dictionary = {}   # int(instance_id) -> Dictionary
var _corpse_order: Array = []         # Array[int] FIFO of dead soldier instance IDs
var _corpse_refs: Dictionary = {}     # int(sid) -> Soldier Node
var _wreck_order: Array = []          # Array[int] FIFO of dead vehicle instance IDs
var _wreck_refs: Dictionary = {}      # int(vid) -> Vehicle Node

var _tick_accum: float = 0.0
var _maint_accum: float = 0.0
var _rng: RandomNumberGenerator = RandomNumberGenerator.new()

# Single-Draw-Call GPU MultiMesh Pool for Explosive Trauma / Shrapnel Gore Debris
const DEBRIS_MAX := 160
var _debris_mmi: MultiMeshInstance3D = null
var _debris_mm: MultiMesh = null
var _debris_pos: PackedVector3Array = PackedVector3Array()
var _debris_vel: PackedVector3Array = PackedVector3Array()
var _debris_rot: PackedVector3Array = PackedVector3Array()
var _debris_spin: PackedVector3Array = PackedVector3Array()
var _debris_scale: PackedVector3Array = PackedVector3Array()
var _debris_active: PackedByteArray = PackedByteArray()  # 0=unused, 1=flying, 2=settled
var _debris_splatted: PackedByteArray = PackedByteArray()
var _debris_floor_y: PackedFloat32Array = PackedFloat32Array()
var _debris_cursor: int = 0
var _debris_flying_count: int = 0

# Counters (exposed for diagnostics / verification)
var stat_wounds_enhanced: int = 0
var stat_deaths_enhanced: int = 0
var stat_trails_added: int = 0
var stat_corpses_frozen: int = 0
var stat_shadows_culled: int = 0
var stat_wrecks_enhanced: int = 0
var stat_debris_spawned: int = 0

func _mod_init(api) -> void:
	_api = api
	_rng.randomize()
	_api.log_info("Brutal Gore & Persistent Battlefield v%s initializing..." % MOD_VERSION)

	_register_mcm_settings()
	_load_saved_settings()

	_api.on("match_started", func(g):
		_reset_match_state()
		_on_match_ready(g)
	)
	_api.on("match_ended", func(_g):
		_reset_match_state()
	)

	# If loaded mid-match via hot-reload, initialize immediately
	if _api.is_in_match():
		_on_match_ready(_api.get_game())

func _mod_unload() -> void:
	_destroy_debris_pool()
	_reset_match_state()
	if _api:
		_api.log_info("Unloaded Brutal Gore & Persistent Battlefield cleanly.")

# ---------------------------------------------------------------------------
# MCM Registration (F9 -> Mods & Settings)
# ---------------------------------------------------------------------------

func _register_mcm_settings() -> void:
	_api.register_setting("enabled", {
		"type": "bool",
		"label": "Enable Brutal Gore & Persistent Battlefield",
		"default": true,
		"callback": func(v): mod_enabled = bool(v),
	})
	_api.register_setting("preset", {
		"type": "choice",
		"label": "Quick Preset (Updates Intensity & Limits)",
		"options": ["Realistic", "Brutal", "Extreme", "Performance"],
		"default": "Brutal",
		"callback": func(v): _apply_preset(str(v)),
	})
	_api.register_setting("blood_intensity", {
		"type": "float",
		"label": "Blood & Arterial Burst Intensity",
		"min": 0.5,
		"max": 4.0,
		"step": 0.25,
		"default": 2.5,
		"callback": func(v): blood_intensity = clampf(float(v), 0.5, 4.0),
	})
	_api.register_setting("bleed_trails", {
		"type": "bool",
		"label": "Wounded & Downed Bleed Trails",
		"default": true,
		"callback": func(v): bleed_trails = bool(v),
	})
	_api.register_setting("explosive_trauma", {
		"type": "bool",
		"label": "Explosive Blast Trauma & GPU Gore Debris",
		"default": true,
		"callback": func(v): explosive_trauma = bool(v),
	})
	_api.register_setting("persistent_corpses", {
		"type": "bool",
		"label": "Persistent Corpses (Disable Early Despawn)",
		"default": true,
		"callback": func(v): persistent_corpses = bool(v),
	})
	_api.register_setting("max_corpses", {
		"type": "int",
		"label": "Max Persistent Corpses (FPS Guard FIFO)",
		"min": 50,
		"max": 500,
		"step": 25,
		"default": 200,
		"callback": func(v): max_corpses = clampi(int(v), 50, 500),
	})
	_api.register_setting("optimize_corpses", {
		"type": "bool",
		"label": "Freeze Settled Corpses (Save CPU / Physics)",
		"default": true,
		"callback": func(v): optimize_corpses = bool(v),
	})
	_api.register_setting("disable_old_corpse_shadows", {
		"type": "bool",
		"label": "Cull Dynamic Shadows on Old Corpses (Save GPU)",
		"default": true,
		"callback": func(v): disable_old_corpse_shadows = bool(v),
	})
	_api.register_setting("persistent_wrecks", {
		"type": "bool",
		"label": "Persistent Vehicle Wrecks",
		"default": true,
		"callback": func(v): persistent_wrecks = bool(v),
	})
	_api.register_setting("max_wrecks", {
		"type": "int",
		"label": "Max Persistent Vehicle Wrecks",
		"min": 10,
		"max": 120,
		"step": 10,
		"default": 50,
		"callback": func(v): max_wrecks = clampi(int(v), 10, 120),
	})
	_api.register_setting("brutal_cookoffs", {
		"type": "bool",
		"label": "Enhanced Tank Cookoffs, Flying Parts & Turret Toss",
		"default": true,
		"callback": func(v): brutal_cookoffs = bool(v),
	})
	_api.register_setting("clear_battlefield_btn", {
		"type": "action",
		"label": "Clear All Corpses & Gore Debris Now",
		"callback": func(_v): action_clear_battlefield(),
	})

func _load_saved_settings() -> void:
	mod_enabled = bool(_api.get_setting("enabled", true))
	preset_name = str(_api.get_setting("preset", "Brutal"))
	blood_intensity = clampf(float(_api.get_setting("blood_intensity", 2.5)), 0.5, 4.0)
	bleed_trails = bool(_api.get_setting("bleed_trails", true))
	explosive_trauma = bool(_api.get_setting("explosive_trauma", true))
	persistent_corpses = bool(_api.get_setting("persistent_corpses", true))
	max_corpses = clampi(int(_api.get_setting("max_corpses", 200)), 50, 500)
	optimize_corpses = bool(_api.get_setting("optimize_corpses", true))
	disable_old_corpse_shadows = bool(_api.get_setting("disable_old_corpse_shadows", true))
	persistent_wrecks = bool(_api.get_setting("persistent_wrecks", true))
	max_wrecks = clampi(int(_api.get_setting("max_wrecks", 50)), 10, 120)
	brutal_cookoffs = bool(_api.get_setting("brutal_cookoffs", true))

func _apply_preset(p: String) -> void:
	preset_name = p
	match p:
		"Realistic":
			blood_intensity = 1.75
			max_corpses = 150
			max_wrecks = 40
			explosive_trauma = true
			optimize_corpses = true
			disable_old_corpse_shadows = true
		"Brutal":
			blood_intensity = 2.5
			max_corpses = 200
			max_wrecks = 50
			explosive_trauma = true
			optimize_corpses = true
			disable_old_corpse_shadows = true
		"Extreme":
			blood_intensity = 3.75
			max_corpses = 350
			max_wrecks = 80
			explosive_trauma = true
			optimize_corpses = true
			disable_old_corpse_shadows = true
		"Performance":
			blood_intensity = 2.0
			max_corpses = 80
			max_wrecks = 25
			explosive_trauma = false
			optimize_corpses = true
			disable_old_corpse_shadows = true
	_api.set_setting("blood_intensity", blood_intensity)
	_api.set_setting("max_corpses", max_corpses)
	_api.set_setting("max_wrecks", max_wrecks)
	_api.set_setting("explosive_trauma", explosive_trauma)
	_api.log_info("Applied preset '%s' (intensity=%.2fx, max_corpses=%d)" % [p, blood_intensity, max_corpses])

# ---------------------------------------------------------------------------
# Helpers & Match Lifecycle
# ---------------------------------------------------------------------------

func _now_sec() -> float:
	return float(Time.get_ticks_msec()) * 0.001

func is_online_mp() -> bool:
	var g = _api.get_game()
	if g == null:
		return false
	var ng = g.get("net_game")
	if ng != null and is_instance_valid(ng):
		if ng.has_method("is_live") and bool(ng.call("is_live")):
			return true
		if bool(ng.get("_in_net_match")):
			return true
	return false

func _reset_match_state() -> void:
	_soldier_state.clear()
	_vehicle_state.clear()
	_corpse_order.clear()
	_corpse_refs.clear()
	_wreck_order.clear()
	_wreck_refs.clear()
	_clear_debris_pool()

func _on_match_ready(g: Object) -> void:
	if g == null or not is_instance_valid(g):
		return
	if g.has_method("blood_on") and g.has_method("set_blood"):
		if not bool(g.call("blood_on")):
			g.call("set_blood", true)
	var arena = g.get("arena")
	if arena != null and is_instance_valid(arena):
		var ablood = arena.get("blood")
		if ablood != null and is_instance_valid(ablood) and ablood.has_method("set_shown"):
			ablood.call("set_shown", true)
	# Use maximum native cleanup interval (300s) as a safe baseline when persistence is on
	if persistent_corpses and g.has_method("set_cleanup"):
		if int(g.get("cleanup_idx")) < 3:
			g.call("set_cleanup", 3)
	_ensure_debris_pool(g)

# ---------------------------------------------------------------------------
# Single-Draw-Call GPU MultiMesh Pool for Ballistic Explosive Gore Debris
# ---------------------------------------------------------------------------

func _ensure_debris_pool(g: Object) -> void:
	if _debris_mmi != null and is_instance_valid(_debris_mmi):
		if _debris_mmi.get_parent() != g and g is Node:
			_debris_mmi.reparent(g)
		return
	if not (g is Node):
		return

	_debris_pos.resize(DEBRIS_MAX)
	_debris_vel.resize(DEBRIS_MAX)
	_debris_rot.resize(DEBRIS_MAX)
	_debris_spin.resize(DEBRIS_MAX)
	_debris_scale.resize(DEBRIS_MAX)
	_debris_active.resize(DEBRIS_MAX)
	_debris_splatted.resize(DEBRIS_MAX)
	_debris_floor_y.resize(DEBRIS_MAX)
	_debris_active.fill(0)
	_debris_splatted.fill(0)
	_debris_floor_y.fill(0.03)
	_debris_cursor = 0
	_debris_flying_count = 0

	var mesh := BoxMesh.new()
	mesh.size = Vector3(0.14, 0.09, 0.16)

	var mat := StandardMaterial3D.new()
	mat.albedo_color = Color(0.32, 0.03, 0.025, 1.0)
	mat.roughness = 0.35
	mat.metallic = 0.05
	mat.vertex_color_use_as_albedo = true
	mesh.material = mat

	_debris_mm = MultiMesh.new()
	_debris_mm.transform_format = MultiMesh.TRANSFORM_3D
	_debris_mm.use_colors = true
	_debris_mm.mesh = mesh
	_debris_mm.instance_count = DEBRIS_MAX

	var hidden_xf := Transform3D(Basis.IDENTITY.scaled(Vector3.ZERO), Vector3(0.0, -500.0, 0.0))
	for i in range(DEBRIS_MAX):
		_debris_mm.set_instance_transform(i, hidden_xf)
		_debris_mm.set_instance_color(i, Color(1.0, 1.0, 1.0, 1.0))

	_debris_mmi = MultiMeshInstance3D.new()
	_debris_mmi.name = "BrutalGoreDebrisPool"
	_debris_mmi.multimesh = _debris_mm
	_debris_mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_debris_mmi.extra_cull_margin = 1024.0
	g.add_child(_debris_mmi)

func _clear_debris_pool() -> void:
	_debris_flying_count = 0
	if _debris_active.size() == DEBRIS_MAX:
		_debris_active.fill(0)
		_debris_splatted.fill(0)
	if _debris_mm != null and is_instance_valid(_debris_mm):
		var hidden_xf := Transform3D(Basis.IDENTITY.scaled(Vector3.ZERO), Vector3(0.0, -500.0, 0.0))
		for i in range(DEBRIS_MAX):
			_debris_mm.set_instance_transform(i, hidden_xf)

func _destroy_debris_pool() -> void:
	if _debris_mmi != null and is_instance_valid(_debris_mmi):
		_debris_mmi.queue_free()
	_debris_mmi = null
	_debris_mm = null
	_debris_flying_count = 0

func _spawn_trauma_debris(g: Object, origin: Vector3, count: int) -> void:
	_ensure_debris_pool(g)
	if _debris_mm == null or not is_instance_valid(_debris_mm):
		return
	for _k in range(count):
		var idx: int = _debris_cursor
		_debris_cursor = (_debris_cursor + 1) % DEBRIS_MAX
		if _debris_active[idx] != 1:
			_debris_flying_count += 1
		_debris_active[idx] = 1
		_debris_splatted[idx] = 0
		_debris_floor_y[idx] = origin.y + 0.03

		var ang: float = _rng.randf_range(0.0, TAU)
		var spd: float = _rng.randf_range(2.8, 9.5)
		var vy: float = _rng.randf_range(3.2, 8.2)
		_debris_pos[idx] = origin + Vector3(_rng.randf_range(-0.25, 0.25), _rng.randf_range(0.35, 1.15), _rng.randf_range(-0.25, 0.25))
		_debris_vel[idx] = Vector3(cos(ang) * spd, vy, sin(ang) * spd)
		_debris_rot[idx] = Vector3(_rng.randf_range(0.0, TAU), _rng.randf_range(0.0, TAU), _rng.randf_range(0.0, TAU))
		_debris_spin[idx] = Vector3(_rng.randf_range(-9.0, 9.0), _rng.randf_range(-9.0, 9.0), _rng.randf_range(-9.0, 9.0))
		var sx: float = _rng.randf_range(0.55, 1.55)
		var sy: float = _rng.randf_range(0.45, 1.25)
		var sz: float = _rng.randf_range(0.55, 1.55)
		_debris_scale[idx] = Vector3(sx, sy, sz)

		# Mix deep crimson trauma chunks with dark charred cloth/gear fragments
		var col: Color
		if _rng.randf() < 0.72:
			var r: float = _rng.randf_range(0.65, 1.0)
			col = Color(r, _rng.randf_range(0.08, 0.16), _rng.randf_range(0.06, 0.12), 1.0)
		else:
			var d: float = _rng.randf_range(0.18, 0.34)
			col = Color(d, d * 0.65, d * 0.55, 1.0)
		_debris_mm.set_instance_color(idx, col)
		stat_debris_spawned += 1

func _tick_debris(delta: float, g: Object) -> void:
	if _debris_flying_count <= 0 or _debris_mm == null or not is_instance_valid(_debris_mm):
		return
	var arena = g.get("arena") if g != null else null
	var ablood = arena.get("blood") if arena != null and is_instance_valid(arena) else null
	var now_s: float = _now_sec()
	var active_flyers: int = 0

	for i in range(DEBRIS_MAX):
		if _debris_active[i] != 1:
			continue
		var v: Vector3 = _debris_vel[i]
		v.y -= 17.5 * delta
		var p: Vector3 = _debris_pos[i] + v * delta
		var r: Vector3 = _debris_rot[i] + _debris_spin[i] * delta

		var ground_y: float = _debris_floor_y[i]
		if p.y <= ground_y:
			p.y = ground_y
			# Paint a micro blood spatter on first ground impact
			if _debris_splatted[i] == 0 and ablood != null and is_instance_valid(ablood) and ablood.has_method("add_spatter"):
				_debris_splatted[i] = 1
				var dir2 := Vector2(v.x, v.z)
				if dir2.length_squared() < 0.01:
					dir2 = Vector2(1.0, 0.0)
				else:
					dir2 = dir2.normalized()
				ablood.call("add_spatter", Vector3(p.x, ground_y - 0.03, p.z), dir2, _rng.randf_range(0.45, 1.15), clampf(0.32 * blood_intensity, 0.25, 0.95), now_s)

			v.y = -v.y * 0.28
			v.x *= 0.45
			v.z *= 0.45
			_debris_spin[i] *= 0.45
			if absf(v.y) < 0.45 and (v.x * v.x + v.z * v.z) < 0.25:
				_debris_active[i] = 2
				v = Vector3.ZERO
				# Flatten slightly when resting on ground
				_debris_scale[i].y *= 0.65
		else:
			active_flyers += 1

		_debris_pos[i] = p
		_debris_vel[i] = v
		_debris_rot[i] = r

		var b := Basis.from_euler(r).scaled(_debris_scale[i])
		_debris_mm.set_instance_transform(i, Transform3D(b, p))

	_debris_flying_count = active_flyers

# ---------------------------------------------------------------------------
# Main Loop (20 Hz Combat Trauma Detection + 1 Hz FPS-Safe Persistence Maintenance)
# ---------------------------------------------------------------------------

func _process(delta: float) -> void:
	if _api == null or not mod_enabled:
		return

	var g = _api.get_game()
	if g == null or not is_instance_valid(g):
		return

	if _debris_flying_count > 0:
		_tick_debris(delta, g)

	_tick_accum += delta
	if _tick_accum >= 0.05:
		_tick_accum = 0.0
		_scan_soldiers(g)
		_scan_vehicles(g)

	_maint_accum += delta
	if _maint_accum >= 1.0:
		_maint_accum = 0.0
		_maintain_persistence(g)

# ---------------------------------------------------------------------------
# Soldier Wound, Bleed Trail & Death Detection
# ---------------------------------------------------------------------------

func _get_spray_dir(s: Object) -> Vector3:
	var bv = s.get("_hit_bv")
	if bv is Vector3 and is_finite(bv.x) and bv.length_squared() > 0.25:
		var d: Vector3 = bv.normalized()
		d.y = clampf(d.y, 0.05, 0.65)
		return d.normalized()
	var df = s.get("downed_from")
	if df is Vector3 and is_finite(df.x) and s is Node3D:
		var away: Vector3 = s.global_position - df
		away.y = 0.25
		if away.length_squared() > 0.05:
			return away.normalized()
	var ang: float = _rng.randf_range(0.0, TAU)
	return Vector3(cos(ang), _rng.randf_range(0.15, 0.45), sin(ang)).normalized()

func _scan_soldiers(g: Object) -> void:
	var soldiers: Array = _api.get_soldiers()
	if soldiers.is_empty():
		return

	var now_s: float = _now_sec()
	var arena = g.get("arena")
	var ablood = arena.get("blood") if arena != null and is_instance_valid(arena) else null
	var bmist = g.get_node_or_null("BloodMist")
	var fx_node = g.get_node_or_null("FX")
	var bburst = fx_node.get_node_or_null("BloodBurst") if fx_node != null else null
	var bdust = fx_node.get_node_or_null("BloodDust") if fx_node != null else null

	for s in soldiers:
		if not (s is Node3D) or not is_instance_valid(s):
			continue
		var sid: int = s.get_instance_id()
		var cur_hp: float = float(s.get("hp"))
		var is_downed: bool = bool(s.get("downed"))
		var is_dead: bool = bool(s.get("dead"))
		var pos: Vector3 = s.global_position

		if not _soldier_state.has(sid):
			_soldier_state[sid] = {
				"hp": cur_hp,
				"downed": is_downed,
				"dead": is_dead,
				"pos": pos,
				"last_trail_pos": pos,
				"died_t": now_s if is_dead else -1.0,
				"frozen": false,
				"shadow_off": false,
			}
			if is_dead:
				_track_corpse(sid, s)
			continue

		var st: Dictionary = _soldier_state[sid]
		var prev_hp: float = float(st["hp"])
		var prev_downed: bool = bool(st["downed"])
		var prev_dead: bool = bool(st["dead"])

		# 1. Detect gunshot / frag wound before death
		if not prev_dead and not is_dead and (prev_hp - cur_hp) >= 4.0:
			var dmg: float = prev_hp - cur_hp
			_on_soldier_wounded(g, s, pos, dmg, now_s, ablood, bmist, bburst)

		# 2. Detect newly downed soldier (heavy arterial hit + initial blood puddle)
		if not prev_downed and is_downed and not is_dead:
			_on_soldier_downed(g, s, pos, now_s, ablood, bmist, bburst)

		# 3. Wounded / Downed continuous bleed trails while moving or dragged
		if bleed_trails and not is_dead and (is_downed or cur_hp < 55.0):
			var last_tp: Vector3 = st["last_trail_pos"]
			var moved_sq: float = Vector2(pos.x - last_tp.x, pos.z - last_tp.z).length_squared()
			if moved_sq >= 0.36 and moved_sq <= 100.0:
				if ablood != null and is_instance_valid(ablood) and ablood.has_method("add_trail"):
					var w: float = clampf((0.30 if is_downed else 0.18) * sqrt(blood_intensity), 0.15, 0.75)
					var amt: float = clampf((0.85 if is_downed else 0.55) * sqrt(blood_intensity), 0.35, 1.35)
					ablood.call("add_trail", 0, Vector3(last_tp.x, 0.0, last_tp.z), Vector3(pos.x, 0.0, pos.z), w, amt, amt * 0.9, now_s, 0.0, _rng.randf() * 100.0)
					stat_trails_added += 1
				st["last_trail_pos"] = pos

		# 4. Detect soldier death transition
		if not prev_dead and is_dead:
			var fatal_drop: float = maxf(prev_hp - cur_hp, 25.0)
			st["died_t"] = now_s
			_track_corpse(sid, s)
			_on_soldier_killed(g, s, pos, fatal_drop, now_s, ablood, bmist, bburst, bdust)

		st["hp"] = cur_hp
		st["downed"] = is_downed
		st["dead"] = is_dead
		st["pos"] = pos

func _on_soldier_wounded(g: Object, s: Object, pos: Vector3, dmg: float, now_s: float, ablood: Object, bmist: Object, bburst: Object) -> void:
	stat_wounds_enhanced += 1
	var spray_dir: Vector3 = _get_spray_dir(s)
	var hit_pos: Vector3 = pos + Vector3(0.0, 1.05, 0.0)
	var scaled_dmg: float = clampf(dmg * blood_intensity, 12.0, 220.0)

	if bmist != null and is_instance_valid(bmist) and bmist.has_method("spray"):
		bmist.call("spray", g, hit_pos, spray_dir, scaled_dmg, s)

	if dmg >= 16.0 and bburst != null and is_instance_valid(bburst) and bburst.has_method("fire"):
		var bscale: float = clampf((0.65 + dmg * 0.01) * blood_intensity, 0.65, 2.8)
		bburst.call("fire", hit_pos, spray_dir, bscale, Color(0.55, 0.035, 0.025, 1.0))

	if ablood != null and is_instance_valid(ablood) and ablood.has_method("add_spatter"):
		var dir2 := Vector2(spray_dir.x, spray_dir.z)
		if dir2.length_squared() < 0.01:
			dir2 = Vector2(1.0, 0.0)
		else:
			dir2 = dir2.normalized()
		var reach: float = clampf((0.95 + dmg * 0.02) * sqrt(blood_intensity), 0.85, 3.8)
		var amount: float = clampf(0.45 * blood_intensity, 0.35, 1.65)
		ablood.call("add_spatter", Vector3(pos.x, 0.0, pos.z), dir2, reach, amount, now_s)

	var sblood = s.get("blood")
	if sblood != null and is_instance_valid(sblood) and sblood.has_method("wound"):
		sblood.call("wound", hit_pos, spray_dir, scaled_dmg, now_s)

func _on_soldier_downed(g: Object, s: Object, pos: Vector3, now_s: float, ablood: Object, bmist: Object, bburst: Object) -> void:
	var spray_dir: Vector3 = _get_spray_dir(s)
	var hit_pos: Vector3 = pos + Vector3(0.0, 0.75, 0.0)
	if bmist != null and is_instance_valid(bmist) and bmist.has_method("spray"):
		bmist.call("spray", g, hit_pos, spray_dir, 55.0 * blood_intensity, s)
	if bburst != null and is_instance_valid(bburst) and bburst.has_method("fire"):
		bburst.call("fire", hit_pos, spray_dir, clampf(0.95 * blood_intensity, 0.8, 2.5), Color(0.52, 0.03, 0.02, 1.0))
	if ablood != null and is_instance_valid(ablood) and ablood.has_method("add_pool"):
		var ang: float = _rng.randf_range(0.0, TAU)
		var rmax: float = clampf(0.65 * sqrt(blood_intensity), 0.50, 1.50)
		ablood.call("add_pool", Vector3(pos.x, 0.0, pos.z), Vector2(cos(ang), sin(ang)), _rng.randf_range(0.8, 1.25), rmax, now_s, 0.18, Vector2.ZERO)

func _on_soldier_killed(g: Object, s: Object, pos: Vector3, fatal_drop: float, now_s: float, ablood: Object, bmist: Object, bburst: Object, bdust: Object) -> void:
	stat_deaths_enhanced += 1
	var is_blast: bool = bool(s.get("frag_down")) or (fatal_drop >= 58.0)
	var spray_dir: Vector3 = _get_spray_dir(s)
	var chest_pos: Vector3 = pos + Vector3(0.0, 0.95, 0.0)

	# 1. Arterial Blood Mist + 3D Animated Blood Bursts
	if bmist != null and is_instance_valid(bmist) and bmist.has_method("spray"):
		var mist_dmg: float = (110.0 if is_blast else 55.0) * blood_intensity
		bmist.call("spray", g, chest_pos, spray_dir, mist_dmg, s)
		if is_blast and explosive_trauma:
			var opp_dir := Vector3(-spray_dir.x, 0.55, -spray_dir.z).normalized()
			bmist.call("spray", g, chest_pos, opp_dir, 85.0 * blood_intensity, s)

	if bburst != null and is_instance_valid(bburst) and bburst.has_method("fire"):
		var bscale: float = clampf((1.35 if is_blast else 0.95) * blood_intensity, 0.8, 3.4)
		bburst.call("fire", chest_pos, spray_dir, bscale, Color(0.54, 0.03, 0.02, 1.0))
		if is_blast and explosive_trauma:
			bburst.call("fire", pos + Vector3(0.0, 0.65, 0.0), Vector3.UP, bscale * 1.15, Color(0.46, 0.025, 0.02, 1.0))

	if is_blast and explosive_trauma and bdust != null and is_instance_valid(bdust) and bdust.has_method("fire"):
		bdust.call("fire", pos + Vector3(0.0, 0.7, 0.0), Vector3.UP, clampf(1.15 * blood_intensity, 0.85, 2.6), Color(0.40, 0.03, 0.02, 1.0))

	# 2. Permanent Expanding Ground Blood Pool + Radial Arterial Spatters (0 extra draw calls!)
	var pool_rmax: float = clampf((1.35 if is_blast else 0.92) * sqrt(blood_intensity), 0.75, 2.35)
	if ablood != null and is_instance_valid(ablood):
		var gpos := Vector3(pos.x, 0.0, pos.z)
		if ablood.has_method("add_pool"):
			var ang: float = _rng.randf_range(0.0, TAU)
			ablood.call("add_pool", gpos, Vector2(cos(ang), sin(ang)), _rng.randf_range(0.75, 1.35), pool_rmax, now_s, 0.24, Vector2.ZERO)
		if ablood.has_method("add_spatter"):
			var spatter_n: int = int(clampf(round((4.0 if is_blast else 2.0) * sqrt(blood_intensity)), 2.0, 6.0))
			for _i in range(spatter_n):
				var sa: float = _rng.randf_range(0.0, TAU)
				var sdir := Vector2(cos(sa), sin(sa))
				var sreach: float = _rng.randf_range(1.1, 2.9 if is_blast else 2.1) * sqrt(blood_intensity)
				var samt: float = clampf((0.85 if is_blast else 0.55) * blood_intensity, 0.4, 1.75)
				ablood.call("add_spatter", gpos, sdir, minf(sreach, 4.5), samt, now_s)

	# 3. Uniform Soaking via Native soldier.blood
	var sblood = s.get("blood")
	if sblood != null and is_instance_valid(sblood):
		if sblood.has_method("wound"):
			sblood.call("wound", chest_pos, spray_dir, (95.0 if is_blast else 45.0) * blood_intensity, now_s)
		if sblood.has_method("lie_in"):
			sblood.call("lie_in", pos, pool_rmax, now_s, 0.9)

	# 4. Explosive Trauma Ballistic Debris (Single GPU MultiMesh) + SP Ragdoll Impulse
	if explosive_trauma and is_blast:
		var chunk_n: int = int(clampf(round(6.0 * blood_intensity), 4.0, 14.0))
		_spawn_trauma_debris(g, pos, chunk_n)
		if not is_online_mp() and s.has_method("_start_ragdoll"):
			var already_rag: bool = bool(s.call("ragdoll_driving")) if s.has_method("ragdoll_driving") else false
			if not already_rag:
				var away := Vector3(spray_dir.x, 0.45, spray_dir.z).normalized()
				s.call("_start_ragdoll", away, clampf(4.2 * sqrt(blood_intensity), 3.0, 7.5), _rng.randf_range(-3.0, 3.0))

# ---------------------------------------------------------------------------
# Vehicle Destruction & Brutal Cookoffs
# ---------------------------------------------------------------------------

func _scan_vehicles(g: Object) -> void:
	var vehicles: Array = _api.get_vehicles()
	if vehicles.is_empty():
		return

	var now_s: float = _now_sec()
	for v in vehicles:
		if not (v is Node3D) or not is_instance_valid(v):
			continue
		var vid: int = v.get_instance_id()
		var is_dead: bool = bool(v.get("dead"))
		var pos: Vector3 = v.global_position

		if not _vehicle_state.has(vid):
			_vehicle_state[vid] = {"dead": is_dead, "pos": pos, "died_t": now_s if is_dead else -1.0}
			if is_dead:
				_track_wreck(vid, v)
			continue

		var st: Dictionary = _vehicle_state[vid]
		if not bool(st["dead"]) and is_dead:
			st["dead"] = true
			st["died_t"] = now_s
			_track_wreck(vid, v)
			if brutal_cookoffs:
				_on_vehicle_destroyed(g, v, pos)
		st["pos"] = pos

func _on_vehicle_destroyed(g: Object, v: Object, pos: Vector3) -> void:
	stat_wrecks_enhanced += 1
	# Extra flying hull armor plates & steel fragments
	if g.has_method("spawn_hull_parts"):
		for _i in range(2):
			var ang: float = _rng.randf_range(0.0, TAU)
			var out_dir := Vector3(cos(ang), _rng.randf_range(0.8, 1.5), sin(ang)).normalized()
			g.call("spawn_hull_parts", v, pos + Vector3(0.0, 1.2, 0.0), out_dir, 1.35, 0)

	# Towering cookoff flame jet & thick black turret plume
	if g.has_method("spawn_cookoff_jet"):
		var axis := Vector3(_rng.randf_range(-0.16, 0.16), 1.0, _rng.randf_range(-0.16, 0.16)).normalized()
		g.call("spawn_cookoff_jet", pos + Vector3(0.0, 1.45, 0.0), axis, 1.35, 1.65)
	if g.has_method("spawn_turret_plume"):
		g.call("spawn_turret_plume", pos + Vector3(0.0, 1.35, 0.0), Vector3.UP, 1.3, true)
	if g.has_method("spawn_engine_smoke"):
		g.call("spawn_engine_smoke", pos + Vector3(0.0, 0.9, 0.0))

	# Scorched impact crater beneath the wreck
	var arena = g.get("arena")
	if arena != null and is_instance_valid(arena):
		var craters = arena.get("craters")
		if craters != null and is_instance_valid(craters) and craters.has_method("stamp"):
			craters.call("stamp", Vector3(pos.x, 0.0, pos.z), 3.2, 1.0)

	# Higher catastrophic turret-toss chance in Single-Player
	if not is_online_mp() and v.has_method("_throw_turret"):
		var flying: bool = bool(v.get("_turret_flying"))
		var turret = v.get("_turret")
		if not flying and turret != null and is_instance_valid(turret) and _rng.randf() < 0.65:
			v.call("_throw_turret")

# ---------------------------------------------------------------------------
# FPS-Safe Persistence & Corpse/Wreck Optimization (1 Hz)
# ---------------------------------------------------------------------------

func _track_corpse(sid: int, s: Object) -> void:
	if not _corpse_refs.has(sid):
		_corpse_order.append(sid)
		_corpse_refs[sid] = s

func _track_wreck(vid: int, v: Object) -> void:
	if not _wreck_refs.has(vid):
		_wreck_order.append(vid)
		_wreck_refs[vid] = v

func _freeze_corpse(s: Object) -> void:
	if s.is_processing():
		s.set_process(false)
	if s.is_physics_processing():
		s.set_physics_process(false)
	if s is Node:
		for c in s.get_children():
			if c is CollisionShape3D:
				c.disabled = true
			elif c is AnimationTree:
				c.active = false
				c.set_process(false)
	stat_corpses_frozen += 1

func _cull_corpse_shadows(s: Object) -> void:
	if not (s is Node):
		return
	var stack: Array = [s]
	while stack.size() > 0:
		var n: Node = stack.pop_back()
		if n is GeometryInstance3D:
			n.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		for ch in n.get_children():
			stack.append(ch)
	s.set("_casts_shadow", false)
	stat_shadows_culled += 1

func _maintain_persistence(g: Object) -> void:
	var now_s: float = _now_sec()

	# 1. Prune invalid entries from corpse FIFO
	var live_corpses: Array = []
	for sid_v in _corpse_order:
		var sid: int = int(sid_v)
		var s = _corpse_refs.get(sid, null)
		if s != null and is_instance_valid(s) and bool(s.get("dead")):
			live_corpses.append(sid)
		else:
			_corpse_refs.erase(sid)
			_soldier_state.erase(sid)
	_corpse_order = live_corpses

	# 2. Enforce FIFO Max Corpses cap (removes oldest smoothly)
	while _corpse_order.size() > max_corpses:
		var old_sid: int = int(_corpse_order.pop_front())
		var old_s = _corpse_refs.get(old_sid, null)
		_corpse_refs.erase(old_sid)
		_soldier_state.erase(old_sid)
		if old_s != null and is_instance_valid(old_s):
			if g.has_method("remove_body"):
				g.call("remove_body", old_s)
			elif old_s is Node:
				old_s.queue_free()

	# 3. Keep tracked corpses alive against vanilla cleanup + optimize settled ones
	var corpse_at = g.get("_corpse_at")
	var total_c: int = _corpse_order.size()
	var shadow_keep_from: int = maxi(0, total_c - 40)

	for idx in range(total_c):
		var sid: int = int(_corpse_order[idx])
		var s = _corpse_refs.get(sid, null)
		if s == null or not is_instance_valid(s):
			continue
		var st: Dictionary = _soldier_state.get(sid, {})
		var died_t: float = float(st.get("died_t", now_s))
		var age: float = now_s - died_t

		# Prevent vanilla cleanup from expiring corpses inside our FIFO budget
		if persistent_corpses:
			if float(s.get("_dead_t")) > 25.0:
				s.set("_dead_t", 10.0)
			if corpse_at is Dictionary:
				if corpse_at.has(sid) and (corpse_at[sid] is float or corpse_at[sid] is int):
					corpse_at[sid] = now_s
				elif corpse_at.has(s) and (corpse_at[s] is float or corpse_at[s] is int):
					corpse_at[s] = now_s

		# Freeze CPU/physics once death fall / ragdoll finishes (age >= 8s)
		var rag_active: bool = bool(s.call("ragdoll_driving")) if s.has_method("ragdoll_driving") else false
		if optimize_corpses and not bool(st.get("frozen", false)):
			if age >= 8.0 and not rag_active:
				_freeze_corpse(s)
				st["frozen"] = true

		# Cull dynamic sun shadows on older corpses (keeps newest 40 with full shadows)
		if disable_old_corpse_shadows and idx < shadow_keep_from and not bool(st.get("shadow_off", false)):
			if age >= 8.0 and not rag_active:
				_cull_corpse_shadows(s)
				st["shadow_off"] = true

	# 4. Prune & enforce FIFO Max Vehicle Wrecks
	var live_wrecks: Array = []
	for vid_v in _wreck_order:
		var vid: int = int(vid_v)
		var v = _wreck_refs.get(vid, null)
		if v != null and is_instance_valid(v) and bool(v.get("dead")):
			live_wrecks.append(vid)
		else:
			_wreck_refs.erase(vid)
			_vehicle_state.erase(vid)
	_wreck_order = live_wrecks

	while _wreck_order.size() > max_wrecks:
		var old_vid: int = int(_wreck_order.pop_front())
		var old_v = _wreck_refs.get(old_vid, null)
		_wreck_refs.erase(old_vid)
		_vehicle_state.erase(old_vid)
		if old_v != null and is_instance_valid(old_v):
			if g.has_method("expire_wreck"):
				g.call("expire_wreck", old_v)
			elif old_v is Node:
				old_v.queue_free()

	# Keep tracked wrecks out of vanilla auto-expiry queue while under max_wrecks
	if persistent_wrecks:
		var wq = g.get("_wreck_q")
		if wq is Array and not wq.is_empty():
			for vid_v in _wreck_order:
				var v = _wreck_refs.get(int(vid_v), null)
				if v != null and wq.has(v):
					wq.erase(v)

# ---------------------------------------------------------------------------
# Manual Cleanup Action (F9 MCM Button)
# ---------------------------------------------------------------------------

func action_clear_battlefield() -> void:
	var g = _api.get_game()
	var cleared_c: int = 0
	for sid_v in _corpse_order:
		var s = _corpse_refs.get(int(sid_v), null)
		if s != null and is_instance_valid(s):
			if g != null and g.has_method("remove_body"):
				g.call("remove_body", s)
			elif s is Node:
				s.queue_free()
			cleared_c += 1
	_corpse_order.clear()
	_corpse_refs.clear()
	_clear_debris_pool()
	_api.log_info("Cleared %d persistent corpse(s) and all gore debris." % cleared_c)
