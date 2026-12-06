extends Node

# DefiladeSE mod: removes FOB/base count limits and spacing restrictions.

var _api = null
var _accum = 0.0
var _cap_value = 1000000
var _originals = {}
var _warned_conflict = false

func _mod_init(api) -> void:
	_api = api
	process_mode = Node.PROCESS_MODE_ALWAYS
	_api.register_setting("enabled", {
		"type": "bool",
		"label": "Infinite Forward Bases",
		"description": "Removes FOB count limits and minimum spacing rules.",
		"default": true
	})
	_api.register_setting("cap_value", {
		"type": "int",
		"label": "Replacement Base Cap",
		"description": "Value returned by base_cap() and _zone_limit().",
		"default": 1000000,
		"min": 1,
		"max": 1000000000,
		"step": 1000
	})
	_api.on("match_started", func(_g): apply_all())
	_api.log_info("INFINITE FORWARD BASES v1.0.0: Loaded")

func _mod_ready(_api_passed) -> void:
	apply_all()

func _mod_unload() -> void:
	_restore_all()
	if _api:
		_api.log_info("INFINITE FORWARD BASES: Unloaded and original script restored.")

func _process(delta: float) -> void:
	if _api == null or not bool(_api.get_setting("enabled", true)):
		return
	_accum += delta
	if _accum < 1.0:
		return
	_accum = 0.0
	apply_all()

func apply_all() -> void:
	if _api == null or not bool(_api.get_setting("enabled", true)):
		return
	_cap_value = int(_api.get_setting("cap_value", 1000000))
	if _cap_value < 1 or _cap_value > 1000000000:
		_cap_value = 1000000
	var g = _api.get_game()
	if g == null or not is_instance_valid(g):
		return
	var sup = g.get("supply")
	if sup == null or not is_instance_valid(sup):
		return
	if sup.has_meta("no_cap_force_patched") or sup.has_meta("no_cap_force_patched_v2") or sup.has_meta("no_cap_force_patched_v3"):
		if not _warned_conflict:
			_warned_conflict = true
			_api.log_warn("INFINITE FORWARD BASES: infinite_unit_cap already patched Supply. Disable it to use this mod.")
		return
	_patch_supply(sup)

func _patch_supply(sup) -> void:
	if sup.has_meta("no_fob_cap_patched_v1"):
		return
	var base_script = sup.get_script()
	if base_script == null or str(base_script.resource_path).is_empty():
		return
	var saved = {}
	for p in sup.get_property_list():
		var prop = str(p.get("name", ""))
		if prop.is_empty() or prop == "script":
			continue
		saved[prop] = sup.get(prop)
	var src = "extends \"" + str(base_script.resource_path) + "\"\n"
	src += "func placement_error(at, team, own_rule, ignore_cap):\n\treturn \"\"\n"
	src += "func outpost_error(at, team):\n\treturn \"\"\n"
	src += "func own_base_error(team, f, force):\n\treturn \"\"\n"
	src += "func base_cap():\n\treturn " + str(float(_cap_value)) + "\n"
	src += "func _zone_limit():\n\treturn " + str(float(_cap_value)) + "\n"
	src += "func at_base_cap(team):\n\treturn false\n"
	var derived = GDScript.new()
	derived.source_code = src
	if derived.reload(false) != OK:
		_api.log_warn("INFINITE FORWARD BASES: derived script failed to compile.")
		return
	_remember(sup, "script", base_script)
	sup.set_script(derived)
	for prop in saved.keys():
		if _api.has_prop(sup, prop):
			sup.set(prop, saved[prop])
	sup.set_meta("no_fob_cap_patched_v1", true)
	_api.log_info("INFINITE FORWARD BASES: FOB placement/cap overrides applied.")

func _remember(obj, prop: String, value) -> void:
	var key = str(obj.get_instance_id()) + ":" + prop
	if _originals.has(key):
		return
	var saved = value
	if value is Array or value is Dictionary:
		saved = value.duplicate(true)
	_originals[key] = {"obj": obj, "prop": prop, "value": saved}

func _restore_all() -> void:
	for key in _originals.keys():
		var record = _originals[key]
		var obj = record.get("obj")
		if obj != null and is_instance_valid(obj):
			obj.set(str(record.get("prop", "")), record.get("value"))
	_originals.clear()
	var g = _api.get_game() if _api else null
	if g == null or not is_instance_valid(g):
		return
	var sup = g.get("supply")
	if sup == null or not is_instance_valid(sup) or not sup.has_meta("no_fob_cap_patched_v1"):
		return
	var saved = {}
	for p in sup.get_property_list():
		var prop = str(p.get("name", ""))
		if prop.is_empty() or prop == "script":
			continue
		saved[prop] = sup.get(prop)
	var original = load("res://scripts/logistics/supply_net.gd")
	if original != null:
		sup.set_script(original)
		for prop in saved.keys():
			if _api.has_prop(sup, prop):
				sup.set(prop, saved[prop])
		sup.remove_meta("no_fob_cap_patched_v1")
