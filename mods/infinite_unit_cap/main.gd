extends Node

var _api = null
var _accum = 0.0
var _cap_value = 100000
var _originals = {}
var _last_enabled = true
var _diag_done = false
var _ui_diag_done = false
var _methods_diag_done = false
var _force_probe_done = false
var _cap_ui_diag_done = false

func _mod_init(api) -> void:
	_api = api
	process_mode = Node.PROCESS_MODE_ALWAYS

	_api.register_setting("enabled", {
		"type": "bool",
		"label": "Remove Unit Cap",
		"description": "Raise men/unit/squad limits for both teams.",
		"default": true
	})

	_api.register_setting("cap_value", {
		"type": "int",
		"label": "Replacement Cap Value",
		"description": "Value used instead of the vanilla per-side unit cap.",
		"default": 100000,
		"min": 1,
		"max": 2147483647,
		"step": 1000
	})

	_api.register_setting("unlock_ui_perf", {
		"type": "bool",
		"label": "Also Raise Unit Sliders in Menus",
		"description": "Scans menu sliders. Off by default because it is expensive.",
		"default": false
	})

	_api.register_setting("raise_120_sliders", {
		"type": "bool",
		"label": "Raise Any Slider Capped at 120",
		"description": "Catches setup sliders whose label text is not readable by the mod.",
		"default": true
	})

	_api.register_setting("scan_all_nodes_perf", {
		"type": "bool",
		"label": "Scan All Scene Nodes for Cap Properties",
		"description": "Very expensive. Enable only briefly for diagnostics.",
		"default": false
	})

	_api.register_setting("ui_diagnostics", {
		"type": "bool",
		"label": "Log All Menu Sliders Once",
		"description": "Lists slider names and max values so the exact setup cap can be found.",
		"default": false
	})

	_api.register_setting("log_cap_methods", {
		"type": "bool",
		"label": "Log Cap-Related Methods Once",
		"description": "Lists men/unit/cap/max methods. Use during a match when 116/120 appears.",
		"default": false
	})

	_api.register_setting("disable_master_limiter", {
		"type": "bool",
		"label": "Disable Main.master_limiter (Infantry Cap)",
		"description": "Turns off the vanilla master limiter that caps infantry per team.",
		"default": true
	})

	_api.register_setting("reset_men_bought_v2", {
		"type": "bool",
		"label": "Reset Supply.men_bought Counters",
		"description": "Zeros the per-team infantry purchase counter that drives the 120 cap.",
		"default": true
	})

	_api.register_setting("probe_force_cap_v1", {
		"type": "bool",
		"label": "Find and Raise the force_cap Source",
		"description": "Probes cap-related properties once, then keeps the one that controls force_cap.",
		"default": true
	})

	_api.register_setting("force_cap_copy_v1", {
		"type": "bool",
		"label": "Override force_cap (State-Preserving)",
		"description": "Overrides the hardcoded 120 and restores all Supply variables after the swap.",
		"default": true
	})

	_api.register_setting("cap_weight_copy_v1", {
		"type": "bool",
		"label": "Override Command._cap_weight()",
		"description": "Forces the purchase UI weight to zero so infantry can keep being bought.",
		"default": true
	})

	_api.register_setting("log_cap_ui_v1", {
		"type": "bool",
		"label": "Log Live Unit-Cap UI Text Once",
		"description": "Enable while the unit is grayed out to capture the exact cap tooltip node.",
		"default": false
	})

	_api.register_setting("patch_rts_settings_v1", {
		"type": "bool",
		"label": "Raise RtsSettings Unit Cap",
		"description": "Sets RtsSettings.unit_cap_base and unit_cap_per_fob to the replacement value.",
		"default": true
	})

	_api.register_setting("log_changes", {
		"type": "bool",
		"label": "Log Every Cap Change",
		"description": "Writes a log line when a cap property or slider is raised.",
		"default": false
	})

	_api.register_setting("diagnostics", {
		"type": "bool",
		"label": "Log Cap-Related Game Properties Once",
		"description": "Lists matching properties in the DefiladeSE log.",
		"default": false
	})

	_api.on("match_started", func(_g): apply_all())
	_api.register_hotkey("log_cap_ui_hotkey", KEY_F7, "Log Unit-Cap UI Text (while hovering)", _log_cap_ui)
	_api.register_hotkey("dump_scripts_hotkey", KEY_F6, "Dump Game Script Sources", _dump_script_sources)
	_api.log_info("INFINITE UNIT CAP v1.2.1: Loaded")

func _mod_ready(_api_passed) -> void:
	_restore_force_cap_if_needed(_collect_objects())
	_log_rts_constants()
	apply_all()

func _mod_unload() -> void:
	restore_all()
	if _api:
		_api.log_info("INFINITE UNIT CAP: Unloaded and caps restored.")

func _process(delta: float) -> void:
	if _api == null:
		return

	var enabled = bool(_api.get_setting("enabled", true))
	if enabled != _last_enabled:
		_last_enabled = enabled
		if not enabled:
			restore_all()
	if not enabled:
		return

	_accum += delta
	if _accum < 1.0:
		return
	_accum = 0.0
	apply_all()

func apply_all() -> void:
	if _api == null or not bool(_api.get_setting("enabled", true)):
		return

	_cap_value = int(_api.get_setting("cap_value", 100000))
	var objects = _collect_objects()

	for obj in objects:
		_patch_object(obj)

	_patch_limiter(objects)
	_reset_men_bought(objects)

	if bool(_api.get_setting("probe_force_cap_v1", true)) and not _force_probe_done:
		if _probe_force_cap(objects):
			_force_probe_done = true

	_patch_force_cap_safe(objects)
	_patch_cap_weight_safe(objects)
	_patch_rts_settings_file()

	if bool(_api.get_setting("scan_all_nodes_perf", false)):
		for node in _api.find_nodes("*", ""):
			if is_instance_valid(node) and str(node.get_path()).find("DefiladeSE") < 0:
				_patch_object(node)

	if bool(_api.get_setting("unlock_ui_perf", false)):
		_patch_ui()

	if bool(_api.get_setting("diagnostics", false)) and not _diag_done:
		_log_diagnostics(objects)

	if bool(_api.get_setting("log_cap_ui_v1", false)) and not _cap_ui_diag_done:
		_log_cap_ui()
		_cap_ui_diag_done = true

	if bool(_api.get_setting("ui_diagnostics", false)) and not _ui_diag_done:
		_log_ui_ranges()
		_log_setup_candidates()
		_ui_diag_done = true

	if bool(_api.get_setting("log_cap_methods", false)) and not _methods_diag_done:
		_log_cap_methods(objects)
		_log_cap_values(objects)
		_methods_diag_done = true

func _collect_objects() -> Array:
	var out = []
	var g = _api.get_game()
	if g == null or not is_instance_valid(g):
		return out

	out.append(g)

	var sup = g.get("supply")
	if sup != null and is_instance_valid(sup):
		out.append(sup)
		var cfg = sup.get("cfg")
		if cfg != null and is_instance_valid(cfg):
			out.append(cfg)

	var cmd = g.get("command")
	if cmd != null and is_instance_valid(cmd):
		out.append(cmd)

	var sup_node = g.get_node_or_null("Supply")
	if sup_node != null and is_instance_valid(sup_node):
		out.append(sup_node)

	var con = g.get_node_or_null("Supply/RtsConquest")
	if con != null and is_instance_valid(con):
		out.append(con)

	return out

func _patch_object(obj) -> void:
	for p in obj.get_property_list():
		var prop = str(p.get("name", ""))
		if prop.is_empty() or not _is_cap_name(prop, obj):
			continue

		var current = obj.get(prop)
		var result = _raise_value(current, _cap_value)
		if bool(result.get("changed", false)):
			_remember(obj, prop, current)
			obj.set(prop, result.get("value"))
			if bool(_api.get_setting("log_changes", false)):
				_api.log_info("INFINITE UNIT CAP: " + str(obj.name) + "." + prop + " -> " + str(result.get("value")))

func _patch_ui() -> void:
	for node in _api.find_nodes("*", "Range"):
		_raise_range(node)

	for label in _api.find_nodes("*", "Label"):
		if not is_instance_valid(label):
			continue
		if not _is_unit_text(str(label.get("text"))):
			continue
		var parent = label.get_parent()
		if parent == null:
			continue
		for sibling in parent.get_children():
			if sibling is Range:
				_raise_range(sibling)

func _raise_range(node) -> void:
	if not is_instance_valid(node):
		return
	if str(node.get_path()).find("DefiladeSE") >= 0:
		return
	if not _api.has_prop(node, "max_value"):
		return

	var current = node.get("max_value")
	var related = _is_unit_text(str(node.name))
	if not related:
		var check_props = ["tooltip_text", "prefix", "suffix"]
		for prop in check_props:
			if _api.has_prop(node, prop) and _is_unit_text(str(node.get(prop))):
				related = true
				break
	if not related and bool(_api.get_setting("raise_120_sliders", true)):
		if absf(float(current) - 120.0) < 0.5:
			related = true
	if not related:
		return

	var result = _raise_value(current, _cap_value)
	if bool(result.get("changed", false)):
		_remember(node, "max_value", current)
		node.set("max_value", result.get("value"))
		if bool(_api.get_setting("log_changes", false)):
			_api.log_info("INFINITE UNIT CAP: " + str(node.name) + ".max_value -> " + str(result.get("value")))

func _is_unit_text(text: String) -> bool:
	var lower = " " + text.to_lower().replace("_", " ").replace("-", " ") + " "
	if lower.contains(" unit"):
		return true
	if lower.contains(" men "):
		return true
	if lower.contains(" squad"):
		return true
	if lower.contains(" soldier"):
		return true
	if lower.contains(" troop"):
		return true
	if lower.contains(" manpower"):
		return true
	return false

func _is_cap_name(prop: String, obj) -> bool:
	var lower = " " + prop.to_lower().replace("_", " ") + " "
	if lower.contains(" max ") and obj.has_method("men"):
		return true
	var subject = lower.contains(" men ") or lower.contains(" unit") or lower.contains(" squad") or lower.contains(" soldier") or lower.contains(" troop") or lower.contains(" manpower")
	var capword = lower.contains(" max") or lower.contains(" cap") or lower.contains(" limit")
	return subject and capword

func _raise_value(v, cap: int):
	if v is int:
		if v < cap:
			return {"changed": true, "value": cap}
		return {"changed": false, "value": v}
	if v is float:
		if v < float(cap):
			return {"changed": true, "value": float(cap)}
		return {"changed": false, "value": v}
	if v is Array:
		var out = []
		var changed = false
		for item in v:
			var result = _raise_value(item, cap)
			out.append(result.get("value"))
			if bool(result.get("changed", false)):
				changed = true
		if changed:
			return {"changed": true, "value": out}
		return {"changed": false, "value": v}
	if v is Dictionary:
		var out = {}
		var changed = false
		for key in v.keys():
			var result = _raise_value(v[key], cap)
			out[key] = result.get("value")
			if bool(result.get("changed", false)):
				changed = true
		if changed:
			return {"changed": true, "value": out}
		return {"changed": false, "value": v}
	return {"changed": false, "value": v}

func _probe_force_cap(objects) -> bool:
	var sup = null
	for obj in objects:
		if obj != null and is_instance_valid(obj) and obj.has_method("force_cap"):
			sup = obj
			break
	if sup == null:
		return false
	var base := float(sup.call("force_cap", 0))
	var target := float(_cap_value)
	var words := ["cap", "force", "men", "unit", "limit", "max", "rule", "mode", "squad", "weight"]
	for obj in objects:
		if obj == null or not is_instance_valid(obj):
			continue
		for p in obj.get_property_list():
			var prop := str(p.get("name", ""))
			if prop.is_empty() or prop == "script":
				continue
			var lower := prop.to_lower()
			var relevant := false
			for w in words:
				if lower.contains(w):
					relevant = true
					break
			if not relevant:
				continue
			var current = obj.get(prop)
			if typeof(current) == TYPE_INT or typeof(current) == TYPE_FLOAT:
				obj.set(prop, target)
				var after := float(sup.call("force_cap", 0))
				if after > base + 0.5:
					_remember(obj, prop, current)
					_api.log_info("INFINITE UNIT CAP: force_cap controlled by " + str(obj.name) + "." + prop + " -> " + str(after))
					return true
				obj.set(prop, current)
			elif current is Dictionary:
				var original_dict: Dictionary = current.duplicate(true)
				for key in original_dict.keys():
					var val = original_dict[key]
					if typeof(val) == TYPE_INT or typeof(val) == TYPE_FLOAT:
						var trial: Dictionary = original_dict.duplicate(true)
						trial[key] = target
						obj.set(prop, trial)
						var after2 := float(sup.call("force_cap", 0))
						if after2 > base + 0.5:
							_remember(obj, prop, original_dict)
							_api.log_info("INFINITE UNIT CAP: force_cap controlled by " + str(obj.name) + "." + prop + "[" + str(key) + "] -> " + str(after2))
							return true
						obj.set(prop, original_dict)
	_api.log_info("INFINITE UNIT CAP: no property controlled force_cap (base=" + str(base) + ").")
	return true

func _patch_force_cap_safe(objects) -> void:
	if not bool(_api.get_setting("force_cap_copy_v1", true)):
		return
	var sup = null
	for obj in objects:
		if obj != null and is_instance_valid(obj) and obj.has_method("force_cap"):
			sup = obj
			break
	if sup == null or sup.has_meta("no_cap_force_patched_v3"):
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
	var override_value := float(_cap_value)
	if override_value < 1.0 or override_value > 10000000.0:
		override_value = 100000.0
	var src = "extends \"" + str(base_script.resource_path) + "\"\n"
	src += "func force_cap(team):\n\treturn " + str(override_value) + "\n"
	src += "func men_for(trainer, unit):\n\treturn 0\n"
	src += "func men_for_tool(t):\n\treturn 0\n"
	src += "func has_men(team, n, force):\n\treturn true\n"
	src += "func spend_men(team, n, force):\n\treturn true\n"
	var derived = GDScript.new()
	derived.source_code = src
	if derived.reload(false) != OK:
		_api.log_warn("INFINITE UNIT CAP: force_cap override failed to compile.")
		return
	_remember(sup, "script", base_script)
	sup.set_script(derived)
	for prop in saved.keys():
		if _api.has_prop(sup, prop):
			sup.set(prop, saved[prop])
	sup.set_meta("no_cap_force_patched_v3", true)
	_api.log_info("INFINITE UNIT CAP: force_cap/men_cost overridden -> " + str(override_value) + " (state restored)")

func _patch_cap_weight_safe(objects) -> void:
	if not bool(_api.get_setting("cap_weight_copy_v1", true)):
		return
	var cmd = null
	for obj in objects:
		if obj != null and is_instance_valid(obj) and obj.has_method("_cap_weight"):
			cmd = obj
			break
	if cmd == null or cmd.has_meta("no_cap_weight_patched_v2"):
		return
	var base_script = cmd.get_script()
	if base_script == null or str(base_script.resource_path).is_empty():
		return
	var saved = {}
	for p in cmd.get_property_list():
		var prop = str(p.get("name", ""))
		if prop.is_empty() or prop == "script":
			continue
		saved[prop] = cmd.get(prop)
	var src = "extends \"" + str(base_script.resource_path) + "\"\nfunc _cap_weight(t):\n\treturn 0.0\n"
	var derived = GDScript.new()
	derived.source_code = src
	if derived.reload(false) != OK:
		_api.log_warn("INFINITE UNIT CAP: _cap_weight override failed to compile.")
		return
	_remember(cmd, "script", base_script)
	cmd.set_script(derived)
	for prop in saved.keys():
		if _api.has_prop(cmd, prop):
			cmd.set(prop, saved[prop])
	cmd.set_meta("no_cap_weight_patched_v2", true)
	_api.log_info("INFINITE UNIT CAP: Command._cap_weight overridden -> 0.0 (state restored)")

func _log_rts_constants() -> void:
	var panel = get_tree().root.get_node_or_null("Main/RtsPanel")
	if panel == null or not is_instance_valid(panel):
		return
	var script = panel.get_script()
	if script == null:
		return
	var constants = script.get_script_constant_map()
	var message = ""
	for key in constants.keys():
		message += str(key) + "=" + str(constants[key]) + " | "
	_api.log_info("INFINITE UNIT CAP RTS CONSTANTS: " + message)

func _patch_rts_settings_file() -> void:
	if not bool(_api.get_setting("patch_rts_settings_v1", true)):
		return
	var path := "user://rts_settings.txt"
	if not FileAccess.file_exists(path):
		return
	var original := FileAccess.get_file_as_string(path)
	var value := int(_cap_value)
	if value < 1 or value > 10000000:
		value = 100000
	var lines := original.split("\n")
	var changed := false
	for i in range(lines.size()):
		var line := str(lines[i])
		var stripped := line.strip_edges()
		if stripped.begins_with("#") or not stripped.contains("unit cap"):
			continue
		var eq := line.find("=")
		if eq < 0:
			continue
		var prefix := line.substr(0, eq + 1)
		var rest := line.substr(eq + 1)
		var hashpos := rest.find("#")
		var comment := ""
		if hashpos >= 0:
			comment = rest.substr(hashpos)
		lines[i] = prefix + " " + str(value) + "    " + comment
		changed = true
	if not changed:
		return
	var updated := "\n".join(lines)
	if updated == original:
		return
	var file = FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		return
	file.store_string(updated)
	file.close()
	_api.log_info("INFINITE UNIT CAP: rts_settings.txt unit caps set to " + str(value))

func _restore_force_cap_if_needed(objects) -> void:
	for obj in objects:
		if obj == null or not is_instance_valid(obj):
			continue
		var script_path = ""
		if obj.has_meta("no_cap_force_patched") or obj.has_meta("no_cap_force_patched_v2") or obj.has_meta("no_cap_force_patched_v3"):
			script_path = "res://scripts/logistics/supply_net.gd"
		elif obj.has_meta("no_cap_weight_patched_v2"):
			script_path = "res://scripts/ui/command.gd"
		else:
			continue
		var saved = {}
		for p in obj.get_property_list():
			var prop = str(p.get("name", ""))
			if prop.is_empty() or prop == "script":
				continue
			saved[prop] = obj.get(prop)
		var original = load(script_path)
		if original != null:
			obj.set_script(original)
			for prop in saved.keys():
				if _api.has_prop(obj, prop):
					obj.set(prop, saved[prop])
			obj.remove_meta("no_cap_force_patched")
			obj.remove_meta("no_cap_force_patched_v2")
			obj.remove_meta("no_cap_force_patched_v3")
			obj.remove_meta("no_cap_weight_patched_v2")
			_api.log_info("INFINITE UNIT CAP: restored original script on " + str(obj.name) + ".")

func _remember(obj, prop: String, value) -> void:
	var key = str(obj.get_instance_id()) + ":" + prop
	if _originals.has(key):
		return
	var saved = value
	if value is Array or value is Dictionary:
		saved = value.duplicate(true)
	_originals[key] = {"obj": obj, "prop": prop, "value": saved}

func restore_all() -> void:
	for key in _originals.keys():
		var record = _originals[key]
		var obj = record.get("obj")
		if obj != null and is_instance_valid(obj):
			obj.set(str(record.get("prop", "")), record.get("value"))
	_originals.clear()

func _patch_limiter(objects) -> void:
	if not bool(_api.get_setting("disable_master_limiter", true)):
		return
	for obj in objects:
		if obj == null or not is_instance_valid(obj):
			continue
		if not _api.has_prop(obj, "master_limiter"):
			continue
		var current = obj.get("master_limiter")
		if bool(current):
			_remember(obj, "master_limiter", current)
			obj.set("master_limiter", false)
			if bool(_api.get_setting("log_changes", false)):
				_api.log_info("INFINITE UNIT CAP: " + str(obj.name) + ".master_limiter -> false")

func _reset_men_bought(objects) -> void:
	if not bool(_api.get_setting("reset_men_bought_v2", true)):
		return
	for obj in objects:
		if obj == null or not is_instance_valid(obj):
			continue
		if not _api.has_prop(obj, "men_bought"):
			continue
		var bought = obj.get("men_bought")
		if not (bought is Dictionary):
			continue
		var changed = false
		for key in bought.keys():
			if float(bought[key]) > 0.0:
				bought[key] = 0
				changed = true
		if changed:
			_remember(obj, "men_bought", bought)
			obj.set("men_bought", bought)

func _log_diagnostics(objects: Array) -> void:
	_diag_done = true
	var message = ""
	for obj in objects:
		for p in obj.get_property_list():
			var prop = str(p.get("name", ""))
			var lower = " " + prop.to_lower().replace("_", " ") + " "
			if lower.contains(" men ") or lower.contains(" unit") or lower.contains(" squad") or lower.contains(" cap") or lower.contains(" limit") or lower.contains(" limiter") or lower.contains(" max"):
				message += str(obj.name) + "." + prop + "=" + str(obj.get(prop)) + " | "
	_api.log_info("INFINITE UNIT CAP DIAG: " + message)

func _dump_script_sources() -> void:
	var folder := "user://defilade_script_dumps"
	DirAccess.make_dir_recursive_absolute(folder)
	var paths := [
		"res://scripts/logistics/supply_net.gd",
		"res://scripts/ui/command.gd",
		"res://scripts/ui/rts_panel.gd",
		"res://scripts/core/match_config.gd"
	]
	var written := []
	for path in paths:
		var script = load(path)
		if script == null or not (script is GDScript):
			continue
		var source := str(script.source_code)
		var file = FileAccess.open(folder + "/" + path.get_file(), FileAccess.WRITE)
		if file == null:
			continue
		file.store_string(source)
		file.close()
		written.append(path.get_file() + "(" + str(source.length()) + ")")
	_api.log_info("INFINITE UNIT CAP SCRIPT DUMP: " + ProjectSettings.globalize_path(folder) + " files=" + str(written))

func _log_cap_ui() -> void:
	var message = ""
	for node in _api.find_nodes("*", "Control"):
		if not is_instance_valid(node):
			continue
		if str(node.get_path()).find("DefiladeSE") >= 0:
			continue
		var info = ""
		for prop in ["text", "tooltip_text"]:
			if not _api.has_prop(node, prop):
				continue
			var text = str(node.get(prop))
			var lower = text.to_lower()
			if lower.contains("cap") or lower.contains("120") or _is_unit_text(text):
				info += " " + prop + "=" + text
		if info == "":
			continue
		var script_path = ""
		var script = node.get_script()
		if script != null:
			script_path = str(script.resource_path)
		message += str(node.get_path()) + " script=" + script_path + info + " | "
	_api.log_info("INFINITE UNIT CAP UI TEXT DIAG: " + message)

func _log_ui_ranges() -> void:
	_ui_diag_done = true
	var message = ""
	for node in _api.find_nodes("*", "Range"):
		if not is_instance_valid(node):
			continue
		if str(node.get_path()).find("DefiladeSE") >= 0:
			continue
		var parent_name = "?"
		var parent = node.get_parent()
		if parent != null:
			parent_name = str(parent.name)
		message += parent_name + "/" + str(node.name) + ".max=" + str(node.get("max_value")) + " | "
	_api.log_info("INFINITE UNIT CAP UI DIAG: " + message)

func _log_setup_candidates() -> void:
	var message = ""
	for node in _api.find_nodes("*", ""):
		if not is_instance_valid(node):
			continue
		if str(node.get_path()).find("DefiladeSE") >= 0:
			continue
		var info = ""
		if _api.has_prop(node, "text"):
			var text = str(node.get("text"))
			if text.find("120") >= 0 or _is_unit_text(text):
				info += " text=" + text
		for p in node.get_property_list():
			var prop = str(p.get("name", ""))
			if _is_cap_name(prop, node):
				info += " " + prop + "=" + str(node.get(prop))
		if info != "":
			var parent_name = "?"
			var parent = node.get_parent()
			if parent != null:
				parent_name = str(parent.name)
			message += str(node.get_class()) + ":" + parent_name + "/" + str(node.name) + info + " | "
	_api.log_info("INFINITE UNIT CAP SETUP DIAG: " + message)

func _log_cap_methods(objects) -> void:
	var message = ""
	for obj in objects:
		if obj == null or not is_instance_valid(obj):
			continue
		for method in obj.get_method_list():
			var name = str(method.get("name", ""))
			var lower = " " + name.to_lower().replace("_", " ") + " "
			if lower.contains(" men ") or lower.contains(" unit") or lower.contains(" squad") or lower.contains(" cap") or lower.contains(" limit") or lower.contains(" max"):
				message += str(obj.name) + "." + name + " | "
	_api.log_info("INFINITE UNIT CAP METHOD DIAG: " + message)

func _log_cap_values(objects) -> void:
	var sup = null
	for obj in objects:
		if obj != null and is_instance_valid(obj) and obj.has_method("men_max"):
			sup = obj
			break
	if sup == null:
		return
	var message = ""
	for team in range(2):
		for force in range(4):
			var cur = "?"
			var cap = "?"
			if sup.has_method("men"):
				cur = str(sup.call("men", team, force))
			if sup.has_method("men_max"):
				cap = str(sup.call("men_max", team, force))
			message += "t" + str(team) + "f" + str(force) + " men=" + cur + " max=" + cap + " | "
	if sup.has_method("cap_words"):
		message += "cap_words=" + str(sup.call("cap_words", 0)) + " | "
	if sup.has_method("no_men_words"):
		message += "no_men_words=" + str(sup.call("no_men_words", 0, 5)) + " | "
	if sup.has_method("base_cap"):
		message += "base_cap=" + str(sup.call("base_cap")) + " | "
	if sup.has_method("_zone_limit"):
		message += "zone_limit=" + str(sup.call("_zone_limit")) + " | "
	for team in range(2):
		if sup.has_method("at_base_cap"):
			message += "t" + str(team) + " at_base_cap=" + str(sup.call("at_base_cap", team)) + " | "
		if sup.has_method("force_cap"):
			message += "t" + str(team) + " force_cap=" + str(sup.call("force_cap", team)) + " | "
		if sup.has_method("truck_cap"):
			message += "t" + str(team) + " truck_cap=" + str(sup.call("truck_cap", team)) + " | "
	message += "men_bought=" + str(sup.get("men_bought")) + " men_lost=" + str(sup.get("men_lost")) + " | "
	for obj in objects:
		if obj != null and is_instance_valid(obj) and obj.has_method("_cap_weight"):
			message += "t0 cap_weight=" + str(obj.call("_cap_weight", 0)) + " t1 cap_weight=" + str(obj.call("_cap_weight", 1)) + " | "
			if obj.has_method("_men_gold"):
				message += "men_gold=" + str(obj.call("_men_gold")) + " | "
			break
	var cfg = sup.get("cfg")
	if cfg != null and is_instance_valid(cfg):
		for p in cfg.get_property_list():
			var prop = str(p.get("name", ""))
			message += "cfg." + prop + "=" + str(cfg.get(prop)) + " | "
	_api.log_info("INFINITE UNIT CAP VALUES DIAG: " + message)
