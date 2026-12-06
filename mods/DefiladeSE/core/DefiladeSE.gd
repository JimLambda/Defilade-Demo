extends Node

# DefiladeSE — Defilade Script Extender Core Runtime (v1.0.0)
# Mounted at /root/DefiladeSE by the native GDExtension bootstrap.

const SE_VERSION := "1.0.0"
const API_VERSION := 1
const CONFIG_PATH := "user://defiladese_config.json"

var exe_dir: String = ""
var se_dir: String = ""
var mod_search_dirs: Array = []

var _api_script: GDScript = null
var _ui_script: GDScript = null
var _mod_menu: CanvasLayer = null

var config: Dictionary = {
	"menu_hotkey": KEY_F9,
	"show_corner_badge": true,
	"disabled_mods": [],
	"mod_settings": {},
}

# Discovered & loaded mods
# id -> { manifest, dir, status ("loaded"|"disabled"|"error"), error, script, instance, api, nodes }
var mods: Dictionary = {}
var mod_order: Array = []

# Event Bus: event_name -> Array[{ mod_id, callable }]
var _events: Dictionary = {}
# Node watchers: Array[{ mod_id, pattern, callable }]
var _watchers: Array = []
# MCM Settings: mod_id -> Array[Dictionary]
var registered_settings: Dictionary = {}
# Hotkeys: Array[{ mod_id, action_id, keycode, description, callable }]
var registered_hotkeys: Array = []

# Ring-buffer runtime log
var log_lines: Array = []
const MAX_LOG_LINES := 400
var _log_file_path: String = ""

# Live game tracking state (for automatic high-level events)
var _was_in_match: bool = false
var _was_match_over: bool = false
var _seen_soldiers: Dictionary = {}
var _seen_squads: Dictionary = {}
var _seen_vehicles: Dictionary = {}
var _poll_accum: float = 0.0

signal log_added(entry: String)
signal mods_changed()

func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	exe_dir = OS.get_executable_path().get_base_dir()
	se_dir = _locate_se_dir()
	_log_file_path = se_dir.path_join("defiladese_runtime.log")
	_truncate_log_file()

	mod_search_dirs = [
		exe_dir.path_join("mods"),
		OS.get_user_data_dir().path_join("mods"),
	]
	for d in mod_search_dirs:
		DirAccess.make_dir_recursive_absolute(d)

	_load_config()
	log_msg("INFO", "DefiladeSE", "Initialized v%s on Godot %s" % [SE_VERSION, Engine.get_version_info().get("string", "?")])

	# Compile sibling core scripts
	_api_script = compile_script_file(se_dir.path_join("core/DefiladeAPI.gd"))
	if _api_script == null:
		log_msg("ERROR", "DefiladeSE", "Failed to compile DefiladeAPI.gd — mods cannot load.")
		return

	# Hook SceneTree node lifecycle
	var tree := get_tree()
	tree.node_added.connect(_on_tree_node_added)
	tree.node_removed.connect(_on_tree_node_removed)

	# Discover and load user mods
	discover_and_load_mods()

	# Mount In-Game Mod Menu UI (unless headless)
	if DisplayServer.get_name() != "headless":
		_mount_mod_menu()
	else:
		log_msg("INFO", "DefiladeSE", "Headless mode detected — Mod Menu UI skipped.")

	# Optional CLI verification flag for automated testing
	var uargs := OS.get_cmdline_user_args()
	if "--defiladese-self-test" in uargs:
		call_deferred("_run_self_test")

func _process(delta: float) -> void:
	# Per-frame tick event
	if _events.has("tick"):
		emit_event("tick", delta)

	# Poll Defilade Main state ~5x/sec for match & entity spawn events
	_poll_accum += delta
	if _poll_accum >= 0.2:
		_poll_accum = 0.0
		_poll_game_state()

func _input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo:
		var kc: int = event.keycode
		if kc == int(config.get("menu_hotkey", KEY_F9)):
			toggle_mod_menu()
			get_viewport().set_input_as_handled()
			return

		# Don't trigger gameplay mod hotkeys while typing inside a UI text field
		var focus := get_viewport().gui_get_focus_owner()
		if focus is LineEdit or focus is TextEdit:
			return

		for hk in registered_hotkeys:
			if int(hk["keycode"]) == kc:
				var cb: Callable = hk["callable"]
				if cb.is_valid():
					cb.call()
					get_viewport().set_input_as_handled()
					return

# ---------------------------------------------------------------------------
# Path & Config Helpers
# ---------------------------------------------------------------------------

func _locate_se_dir() -> String:
	var candidate := exe_dir.path_join("mods/DefiladeSE")
	if FileAccess.file_exists(candidate.path_join("core/DefiladeSE.gd")):
		return candidate
	var user_cand := OS.get_user_data_dir().path_join("mods/DefiladeSE")
	if FileAccess.file_exists(user_cand.path_join("core/DefiladeSE.gd")):
		return user_cand
	return candidate

func _load_config() -> void:
	if not FileAccess.file_exists(CONFIG_PATH):
		return
	var txt := FileAccess.get_file_as_string(CONFIG_PATH)
	var parsed = JSON.parse_string(txt)
	if parsed is Dictionary:
		for k in parsed.keys():
			config[k] = parsed[k]

func save_config() -> void:
	var f := FileAccess.open(CONFIG_PATH, FileAccess.WRITE)
	if f:
		f.store_string(JSON.stringify(config, "\t"))
		f.close()

func _truncate_log_file() -> void:
	DirAccess.make_dir_recursive_absolute(_log_file_path.get_base_dir())
	var f := FileAccess.open(_log_file_path, FileAccess.WRITE)
	if f:
		f.close()

func log_msg(level: String, source: String, msg: String) -> void:
	var ts := Time.get_time_string_from_system()
	var line := "[%s] [%s] [%s] %s" % [ts, level, source, msg]
	log_lines.append(line)
	if log_lines.size() > MAX_LOG_LINES:
		log_lines.pop_front()
	print(line)
	if _log_file_path != "":
		var f := FileAccess.open(_log_file_path, FileAccess.READ_WRITE)
		if f:
			f.seek_end()
			f.store_line(line)
			f.close()
	log_added.emit(line)

# ---------------------------------------------------------------------------
# Dynamic GDScript Compiler
# ---------------------------------------------------------------------------

func compile_script_file(abs_path: String) -> GDScript:
	if not FileAccess.file_exists(abs_path):
		log_msg("ERROR", "DefiladeSE", "Script file not found: " + abs_path)
		return null
	var f := FileAccess.open(abs_path, FileAccess.READ)
	if f == null:
		log_msg("ERROR", "DefiladeSE", "Unable to open script: " + abs_path)
		return null
	var src := f.get_as_text()
	f.close()

	var scr := GDScript.new()
	scr.source_code = src
	var err := scr.reload(false)
	if err != OK:
		log_msg("ERROR", "DefiladeSE", "Compile error (%d) in: %s" % [err, abs_path])
		return null
	return scr

# ---------------------------------------------------------------------------
# Mod Discovery, Loading & Hot-Reload
# ---------------------------------------------------------------------------

func discover_and_load_mods() -> void:
	var discovered := []
	var seen_ids := {}

	for base_dir_v in mod_search_dirs:
		var base_dir: String = str(base_dir_v)
		if not DirAccess.dir_exists_absolute(base_dir):
			continue
		var dir := DirAccess.open(base_dir)
		if dir == null:
			continue
		dir.list_dir_begin()
		var entry := dir.get_next()
		while entry != "":
			if dir.current_is_dir() and not entry.begins_with(".") and entry != "DefiladeSE":
				var mod_dir: String = base_dir.path_join(entry)
				var manifest_path: String = mod_dir.path_join("mod.json")
				if FileAccess.file_exists(manifest_path):
					var m_txt := FileAccess.get_file_as_string(manifest_path)
					var m = JSON.parse_string(m_txt)
					if m is Dictionary:
						var mid := str(m.get("id", entry))
						if not seen_ids.has(mid):
							seen_ids[mid] = true
							m["id"] = mid
							if not m.has("name"): m["name"] = mid
							if not m.has("version"): m["version"] = "0.1.0"
							if not m.has("author"): m["author"] = "Unknown"
							if not m.has("description"): m["description"] = ""
							if not m.has("priority"): m["priority"] = 100
							if not m.has("depends"): m["depends"] = []
							if not m.has("entry"): m["entry"] = "main.gd"
							discovered.append({ "id": mid, "dir": mod_dir, "manifest": m })
					else:
						log_msg("ERROR", "DefiladeSE", "Invalid JSON in: " + manifest_path)
			entry = dir.get_next()
		dir.list_dir_end()

	# Sort by priority ascending, then id
	discovered.sort_custom(func(a, b):
		var pa := int(a["manifest"].get("priority", 100))
		var pb := int(b["manifest"].get("priority", 100))
		if pa != pb:
			return pa < pb
		return str(a["id"]) < str(b["id"])
	)

	# Topological dependency pass
	var ordered := _sort_by_dependencies(discovered)
	mod_order.clear()
	mods.clear()

	var disabled_list: Array = config.get("disabled_mods", [])

	for item in ordered:
		var mid: String = item["id"]
		var mdir: String = item["dir"]
		var m: Dictionary = item["manifest"]
		mod_order.append(mid)

		var rec := {
			"id": mid,
			"dir": mdir,
			"manifest": m,
			"status": "pending",
			"error": "",
			"script": null,
			"instance": null,
			"api": null,
			"nodes": [],
		}
		mods[mid] = rec

		if mid in disabled_list:
			rec["status"] = "disabled"
			log_msg("INFO", "DefiladeSE", "Skipping disabled mod: %s (%s)" % [m["name"], mid])
			continue

		_load_single_mod(rec)

	mods_changed.emit()

func _sort_by_dependencies(items: Array) -> Array:
	var by_id := {}
	for it in items:
		by_id[it["id"]] = it
	var visited := {}
	var result := []

	var visit := func(it: Dictionary, self_fn: Callable) -> void:
		var mid: String = it["id"]
		if visited.has(mid):
			return
		visited[mid] = true
		for dep in it["manifest"].get("depends", []):
			var ds := str(dep)
			if by_id.has(ds):
				self_fn.call(by_id[ds], self_fn)
		result.append(it)

	for it in items:
		visit.call(it, visit)
	return result

func _load_single_mod(rec: Dictionary) -> void:
	var mid: String = rec["id"]
	var mdir: String = rec["dir"]
	var m: Dictionary = rec["manifest"]

	# Check dependencies
	for dep in m.get("depends", []):
		var ds := str(dep)
		if not mods.has(ds) or mods[ds]["status"] != "loaded":
			rec["status"] = "error"
			rec["error"] = "Missing or inactive dependency: " + ds
			log_msg("ERROR", mid, rec["error"])
			return

	var api = _api_script.new(self, mid, mdir, m)
	rec["api"] = api

	# 1. Mount any declared .pck / .zip resource packs
	for pack_rel in m.get("packs", []):
		var ok: bool = api.mount_pack(str(pack_rel), true)
		if not ok:
			rec["status"] = "error"
			rec["error"] = "Failed to mount pack: " + str(pack_rel)
			return

	# 2. Apply any declarative JSON property patches (if present)
	var patches_rel := str(m.get("patches", ""))
	if patches_rel != "":
		_apply_declarative_patches(api, patches_rel)

	# 3. Compile & instantiate GDScript entry point if present
	var entry_rel := str(m.get("entry", "main.gd"))
	var entry_abs := mdir.path_join(entry_rel)
	if entry_rel != "" and FileAccess.file_exists(entry_abs):
		var scr := compile_script_file(entry_abs)
		if scr == null:
			rec["status"] = "error"
			rec["error"] = "Failed to compile " + entry_rel
			return
		rec["script"] = scr
		var inst = scr.new()
		if inst == null:
			rec["status"] = "error"
			rec["error"] = "Failed to instantiate " + entry_rel
			return
		rec["instance"] = inst
		if inst is Node:
			inst.name = "Mod_" + mid
			add_child(inst)
			rec["nodes"].append(inst)
		if inst.has_method("_mod_init"):
			inst.call("_mod_init", api)
		if inst.has_method("_mod_ready"):
			inst.call_deferred("_mod_ready", api)

	rec["status"] = "loaded"
	rec["error"] = ""
	log_msg("INFO", "DefiladeSE", "Loaded mod: %s v%s by %s" % [m["name"], m["version"], m["author"]])

func _apply_declarative_patches(api: Object, patches_rel: String) -> void:
	var data = api.load_json(patches_rel, null)
	if not (data is Dictionary):
		return
	var game_patches = data.get("game_properties", {})
	if game_patches is Dictionary and not game_patches.is_empty():
		var apply_fn := func(_g):
			for k in game_patches.keys():
				api.set_game_prop(str(k), game_patches[k])
		apply_fn.call(get_game())
		api.on("match_started", apply_fn)
		api.log_info("Applied %d declarative game_properties patches." % game_patches.size())

func unload_mod(mid: String) -> void:
	if not mods.has(mid):
		return
	var rec: Dictionary = mods[mid]
	var inst = rec.get("instance")
	if inst != null and is_instance_valid(inst) and inst.has_method("_mod_unload"):
		inst.call("_mod_unload")
	for n in rec.get("nodes", []):
		if is_instance_valid(n):
			n.queue_free()
	rec["nodes"] = []
	rec["instance"] = null
	rec["script"] = null

	# Remove event listeners, watchers, settings, hotkeys owned by this mod
	for ev_name in _events.keys():
		_events[ev_name] = _events[ev_name].filter(func(e): return e["mod_id"] != mid)
	_watchers = _watchers.filter(func(w): return w["mod_id"] != mid)
	registered_settings.erase(mid)
	registered_hotkeys = registered_hotkeys.filter(func(h): return h["mod_id"] != mid)

func reload_all_mods() -> void:
	log_msg("INFO", "DefiladeSE", "Hot-reloading all mods...")
	for mid in mod_order:
		unload_mod(mid)
	discover_and_load_mods()
	if _mod_menu and _mod_menu.has_method("refresh_all"):
		_mod_menu.call("refresh_all")

func set_mod_enabled(mid: String, enabled: bool) -> void:
	var disabled_list: Array = config.get("disabled_mods", [])
	if enabled:
		disabled_list.erase(mid)
	else:
		if not (mid in disabled_list):
			disabled_list.append(mid)
	config["disabled_mods"] = disabled_list
	save_config()

	if mods.has(mid):
		if enabled:
			_load_single_mod(mods[mid])
		else:
			unload_mod(mid)
			mods[mid]["status"] = "disabled"
			mods[mid]["error"] = ""
			log_msg("INFO", "DefiladeSE", "Disabled mod: " + mid)
	mods_changed.emit()

func add_mod_node(mid: String, node: Node) -> void:
	add_child(node)
	if mods.has(mid):
		mods[mid]["nodes"].append(node)

# ---------------------------------------------------------------------------
# Event Bus & Node Watchers
# ---------------------------------------------------------------------------

func subscribe_event(mid: String, event_name: String, callback: Callable) -> void:
	if not _events.has(event_name):
		_events[event_name] = []
	_events[event_name].append({ "mod_id": mid, "callable": callback })

func emit_event(event_name: String, payload: Variant = null) -> void:
	if not _events.has(event_name):
		return
	for entry in _events[event_name]:
		var cb: Callable = entry["callable"]
		if cb.is_valid():
			if payload == null and cb.get_argument_count() == 0:
				cb.call()
			else:
				cb.call(payload)

func register_node_watcher(mid: String, pattern: String, callback: Callable) -> void:
	_watchers.append({ "mod_id": mid, "pattern": pattern.to_lower(), "callable": callback })

func _on_tree_node_added(node: Node) -> void:
	if _events.has("node_added"):
		emit_event("node_added", node)
	if _watchers.is_empty():
		return
	var cls := node.get_class().to_lower()
	var nm := str(node.name).to_lower()
	var scr: Script = node.get_script()
	var sp := scr.resource_path.to_lower() if scr != null else ""
	for w in _watchers:
		var pat: String = w["pattern"]
		if pat in cls or pat in nm or (sp != "" and pat in sp):
			var cb: Callable = w["callable"]
			if cb.is_valid():
				cb.call(node)

func _on_tree_node_removed(node: Node) -> void:
	if _events.has("node_removed"):
		emit_event("node_removed", node)

# ---------------------------------------------------------------------------
# Live Defilade Game Tracking
# ---------------------------------------------------------------------------

func get_game() -> Node:
	var root := get_tree().root
	if root.has_node("Main"):
		return root.get_node("Main")
	return get_tree().current_scene

func _poll_game_state() -> void:
	var g := get_game()
	if g == null or not is_instance_valid(g):
		return

	var in_match := bool(g.get("_menu_in_match"))
	var match_over := bool(g.get("match_over"))

	if in_match and not _was_in_match:
		_was_in_match = true
		_was_match_over = false
		_seen_soldiers.clear()
		_seen_squads.clear()
		_seen_vehicles.clear()
		log_msg("INFO", "DefiladeSE", "Match started — notifying mods.")
		emit_event("match_started", g)
	elif (not in_match and _was_in_match) or (match_over and not _was_match_over):
		_was_in_match = in_match
		_was_match_over = match_over
		emit_event("match_ended", g)

	if not in_match:
		return

	if _events.has("soldier_spawned"):
		_track_entities(g.get("soldiers"), _seen_soldiers, "soldier_spawned")
	if _events.has("squad_spawned"):
		_track_entities(g.get("squads"), _seen_squads, "squad_spawned")
	if _events.has("vehicle_spawned"):
		_track_entities(g.get("vehicles"), _seen_vehicles, "vehicle_spawned")

func _track_entities(arr: Variant, seen: Dictionary, event_name: String) -> void:
	if not (arr is Array):
		return
	for item in arr:
		if item is Object and is_instance_valid(item):
			var iid: int = (item as Object).get_instance_id()
			if not seen.has(iid):
				seen[iid] = true
				emit_event(event_name, item)

# ---------------------------------------------------------------------------
# MCM Settings & Hotkeys
# ---------------------------------------------------------------------------

func register_setting(mid: String, key: String, spec: Dictionary) -> Variant:
	if not registered_settings.has(mid):
		registered_settings[mid] = []
	var s := spec.duplicate(true)
	s["key"] = key
	if not s.has("label"): s["label"] = key
	if not s.has("type"): s["type"] = "bool"
	if not s.has("default"): s["default"] = false
	registered_settings[mid].append(s)

	var all_saved: Dictionary = config.get("mod_settings", {})
	if not all_saved.has(mid):
		all_saved[mid] = {}
	if not all_saved[mid].has(key):
		all_saved[mid][key] = s["default"]
		config["mod_settings"] = all_saved
	return all_saved[mid][key]

func get_setting(mid: String, key: String, default_val: Variant = null) -> Variant:
	var all_saved: Dictionary = config.get("mod_settings", {})
	if all_saved.has(mid) and all_saved[mid].has(key):
		return all_saved[mid][key]
	return default_val

func set_setting(mid: String, key: String, value: Variant) -> void:
	var all_saved: Dictionary = config.get("mod_settings", {})
	if not all_saved.has(mid):
		all_saved[mid] = {}
	all_saved[mid][key] = value
	config["mod_settings"] = all_saved
	save_config()

	# Invoke registered setting callback if any
	if registered_settings.has(mid):
		for s in registered_settings[mid]:
			if s["key"] == key and s.has("callback"):
				var cb = s["callback"]
				if cb is Callable and cb.is_valid():
					cb.call(value)
	emit_event("setting_changed", { "mod_id": mid, "key": key, "value": value })

func register_hotkey(mid: String, action_id: String, keycode: int, description: String, callback: Callable) -> void:
	registered_hotkeys.append({
		"mod_id": mid,
		"action_id": action_id,
		"keycode": keycode,
		"description": description,
		"callable": callback,
	})

# ---------------------------------------------------------------------------
# Node Search & API Dumper
# ---------------------------------------------------------------------------

func find_nodes(name_pattern: String = "*", class_filter: String = "") -> Array:
	var out := []
	_walk_nodes(get_tree().root, name_pattern, class_filter, out)
	return out

func _walk_nodes(node: Node, name_pattern: String, class_filter: String, out: Array) -> void:
	if node.name.matchn(name_pattern):
		if class_filter == "" or node.is_class(class_filter):
			out.append(node)
	for c in node.get_children():
		_walk_nodes(c, name_pattern, class_filter, out)

func find_nodes_by_script(fragment: String) -> Array:
	var out := []
	var frag := fragment.to_lower()
	_walk_script_nodes(get_tree().root, frag, out)
	return out

func _walk_script_nodes(node: Node, frag: String, out: Array) -> void:
	var scr: Script = node.get_script()
	if scr != null and frag in scr.resource_path.to_lower():
		out.append(node)
	for c in node.get_children():
		_walk_script_nodes(c, frag, out)

func dump_game_api(filename: String = "defilade_api_dump.json") -> String:
	var dump_dir := se_dir.path_join("dumps")
	DirAccess.make_dir_recursive_absolute(dump_dir)
	var out_path := dump_dir.path_join(filename)

	var dump := {
		"defiladese_version": SE_VERSION,
		"godot_version": Engine.get_version_info(),
		"dumped_at": Time.get_datetime_string_from_system(),
		"singletons": Array(Engine.get_singleton_list()),
		"loaded_mods": mod_order,
		"scene_tree": [],
	}
	for child in get_tree().root.get_children():
		dump["scene_tree"].append(_serialize_node_api(child, 4))

	var f := FileAccess.open(out_path, FileAccess.WRITE)
	if f:
		f.store_string(JSON.stringify(dump, "\t"))
		f.close()
		log_msg("INFO", "DefiladeSE", "Dumped live Game API to: " + out_path)
		return out_path
	log_msg("ERROR", "DefiladeSE", "Failed to write dump: " + out_path)
	return ""

func _serialize_node_api(node: Node, max_depth: int, depth: int = 0) -> Dictionary:
	var info := {
		"name": str(node.name),
		"class": node.get_class(),
		"path": str(node.get_path()),
		"script": "",
		"properties": [],
		"methods": [],
		"signals": [],
		"children": [],
	}
	var scr: Script = node.get_script()
	if scr != null:
		info["script"] = scr.resource_path
		for p in scr.get_script_property_list():
			var pn := str(p.get("name", ""))
			if pn == "" or pn.ends_with(".gd") or pn.ends_with(".gdc"):
				continue
			var v = node.get(pn)
			var vstr := "<%s>" % v.get_class() if v is Object else (
				"Array[%d]" % v.size() if v is Array else (
					"Dict[%d]" % v.size() if v is Dictionary else str(v).substr(0, 80)
				)
			)
			info["properties"].append({ "name": pn, "type": int(p.get("type", 0)), "sample": vstr })
		for m in scr.get_script_method_list():
			var args := []
			for a in m.get("args", []):
				args.append(str(a.get("name", "")))
			info["methods"].append("%s(%s)" % [str(m.get("name", "")), ", ".join(args)])
		for s in scr.get_script_signal_list():
			info["signals"].append(str(s.get("name", "")))

	if depth < max_depth:
		var count := 0
		for c in node.get_children():
			if count >= 50:
				info["children"].append({ "truncated": node.get_child_count() - count })
				break
			info["children"].append(_serialize_node_api(c, max_depth, depth + 1))
			count += 1
	else:
		info["child_count"] = node.get_child_count()
	return info

# ---------------------------------------------------------------------------
# Console Expression Evaluator (for Mod Menu Console Tab)
# ---------------------------------------------------------------------------

func eval_expression(code: String, selected_node: Node = null) -> Dictionary:
	var expr := Expression.new()
	var names := PackedStringArray(["se", "game", "root", "tree", "selected", "engine"])
	var values := [self, get_game(), get_tree().root, get_tree(), selected_node, Engine]
	var parse_err := expr.parse(code, names)
	if parse_err != OK:
		return { "ok": false, "text": "Parse error: " + expr.get_error_text() }
	var res = expr.execute(values, self, false)
	if expr.has_execute_failed():
		return { "ok": false, "text": "Eval error: " + expr.get_error_text() }
	return { "ok": true, "text": str(res), "value": res }

# ---------------------------------------------------------------------------
# In-Game Mod Menu Lifecycle
# ---------------------------------------------------------------------------

func _mount_mod_menu() -> void:
	var ui_path := se_dir.path_join("ui/ModMenu.gd")
	_ui_script = compile_script_file(ui_path)
	if _ui_script == null:
		log_msg("WARN", "DefiladeSE", "ModMenu.gd could not be loaded from: " + ui_path)
		return
	var ui_node = _ui_script.new()
	if ui_node is CanvasLayer:
		ui_node.name = "DefiladeSE_ModMenu"
		add_child(ui_node)
		_mod_menu = ui_node
		if _mod_menu.has_method("setup"):
			_mod_menu.call("setup", self)
		log_msg("INFO", "DefiladeSE", "In-Game Mod Menu mounted (Press F9 to toggle).")

func toggle_mod_menu() -> void:
	if _mod_menu and _mod_menu.has_method("toggle_menu"):
		_mod_menu.call("toggle_menu")

# ---------------------------------------------------------------------------
# Automated Self-Test (triggered only via -- --defiladese-self-test)
# ---------------------------------------------------------------------------

func _run_self_test() -> void:
	await get_tree().create_timer(0.5).timeout
	var ui_opened := false
	if _mod_menu != null and _mod_menu.has_method("set_menu_open"):
		_mod_menu.call("set_menu_open", true)
		await get_tree().process_frame
		await get_tree().process_frame
		var g := get_game()
		if g and _mod_menu.has_method("_inspect_node"):
			_mod_menu.call("_inspect_node", g)
			await get_tree().process_frame
			await get_tree().process_frame
		var vp_tex := get_viewport().get_texture()
		if vp_tex != null:
			var img := vp_tex.get_image()
			if img != null and not img.is_empty():
				DirAccess.make_dir_recursive_absolute(se_dir.path_join("dumps"))
				img.save_png(se_dir.path_join("dumps/modmenu_preview.png"))
		ui_opened = true
	var report := {
		"se_version": SE_VERSION,
		"game_found": get_game() != null,
		"game_name": get_game().name if get_game() else "",
		"mods_discovered": mod_order.size(),
		"mods_status": {},
		"settings_count": 0,
		"hotkeys_count": registered_hotkeys.size(),
		"console_test": eval_expression("game.name + ':' + str(game.cam_pitch)"),
		"dump_path": dump_game_api("selftest_api_dump.json"),
		"ui_mounted": _mod_menu != null,
		"ui_menu_opened": ui_opened,
	}
	for mid in mod_order:
		report["mods_status"][mid] = { "status": mods[mid]["status"], "error": mods[mid]["error"] }
	for mid in registered_settings.keys():
		report["settings_count"] += registered_settings[mid].size()

	var out_path := se_dir.path_join("dumps/selftest_report.json")
	var f := FileAccess.open(out_path, FileAccess.WRITE)
	if f:
		f.store_string(JSON.stringify(report, "\t"))
		f.close()
	log_msg("INFO", "DefiladeSE", "Self-test completed -> " + out_path)
	get_tree().quit(0)
