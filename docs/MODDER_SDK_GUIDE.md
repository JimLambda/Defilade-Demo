# DefiladeSE — Modder SDK Guide (v1.0.0)

Build GDScript, data-patch, and resource-pack mods for **Defilade** without modifying `Defilade.exe`, unpacking `Defilade.pck`, or even needing Godot Editor.

---

## 1. Quick Start: Create a Mod in 2 Minutes

Create a folder inside `<DefiladeDir>\mods\my_first_mod\` (or `%APPDATA%\Godot\app_userdata\Defilade\mods\my_first_mod\`) with two files:

### `mod.json`
```json
{
  "id": "my_first_mod",
  "name": "My First Defilade Mod",
  "version": "1.0.0",
  "author": "YourName",
  "description": "Short summary shown inside the F9 Mod Menu.",
  "priority": 100,
  "depends": [],
  "entry": "main.gd",
  "packs": [],
  "patches": ""
}
```

### `main.gd`
```gdscript
extends Node

var _api = null

func _mod_init(api) -> void:
	_api = api
	_api.log_info("Hello from my_first_mod!")

	# Register an MCM slider that appears automatically in the F9 Mod Menu
	_api.register_setting("pitch", {
		"type": "float",
		"label": "Camera Pitch",
		"default": 35.3,
		"min": 20.0,
		"max": 75.0,
		"step": 0.5,
		"callback": func(v):
			var g = _api.get_game()
			if g: g.call("set_cam_pitch", float(v))
	})

	# Listen to match & unit spawn events
	_api.on("match_started", func(game):
		_api.log_info("Match started on team: %d" % _api.get_player_team())
	)

	_api.on("vehicle_spawned", func(veh):
		_api.log_info("New vehicle spawned: %s" % str(veh))
	)

func _mod_unload() -> void:
	# Clean up any global state here so Hot-Reload works cleanly!
	pass
```

Save the file, press **`F9`** in-game, and click **Reload Mods** — your changes compile and run live without restarting Defilade.

---

## 2. Manifest (`mod.json`) Reference

| Field | Required | Description |
| --- | :---: | --- |
| `id` | Yes | Unique snake_case identifier (matches folder name). |
| `name` | Yes | Display name in the F9 Mod Menu. |
| `version` | Yes | Semantic version string (e.g. `"1.0.0"`). |
| `author` | No | Mod author name. |
| `description` | No | Shown in the Mod Menu detail pane. |
| `priority` | No | Lower loads earlier (default `100`). |
| `depends` | No | Array of mod IDs that must load before this mod. |
| `entry` | No | Entry GDScript path relative to mod folder (default `"main.gd"`). Can be `""` for pack/data-only mods. |
| `packs` | No | Array of `.pck` or `.zip` files relative to mod folder mounted via `ProjectSettings.load_resource_pack()`. |
| `patches` | No | Optional JSON file path (e.g. `"patches.json"`) with `{ "game_properties": { ... } }` applied automatically on load & match start. |

---

## 3. `DefiladeAPI` Reference

Every mod's `_mod_init(api)` and `_mod_ready(api)` receives a scoped `api` instance:

### Game & Entity Accessors
- `api.get_game() -> Node` — Returns `/root/Main` (`res://scripts/core/game.gd`).
- `api.get_camera() -> Camera3D` — Active 3D camera.
- `api.is_in_match() -> bool` — Whether the player is currently in an active match.
- `api.get_soldiers() -> Array` — Live array of soldier instances (`Main.soldiers`).
- `api.get_squads() -> Array` — Live array of squad instances (`Main.squads`).
- `api.get_vehicles() -> Array` — Live array of vehicle instances (`Main.vehicles`).
- `api.get_player_team() -> int` — Local player's team index.
- `api.get_game_prop(name, default)` / `api.set_game_prop(name, value)` — Safe property read/write on `Main`.

### Safe Reflection & Scene Queries
- `api.has_prop(obj, name) -> bool`
- `api.get_prop(obj, name, default)` / `api.set_prop(obj, name, value) -> bool`
- `api.scale_prop(obj, name, multiplier: float) -> bool` — Scales an `int` or `float` property safely.
- `api.find_nodes(name_pattern := "*", class_filter := "") -> Array`
- `api.find_nodes_by_script(path_fragment: String) -> Array`
- `api.add_overlay(node: Node)` — Attaches a child node (e.g. `CanvasLayer` HUD) managed & auto-freed on unload/hot-reload.

### Event Bus & Node Watchers
- `api.on(event_name: String, callback: Callable)`
- `api.emit(event_name: String, payload := null)`
- `api.watch_nodes(class_or_script_match: String, callback: Callable)` — Fires whenever a matching node enters `SceneTree`.

Built-in events:
- `match_started(game)` / `match_ended(game)`
- `soldier_spawned(soldier)` / `squad_spawned(squad)` / `vehicle_spawned(vehicle)`
- `node_added(node)` / `node_removed(node)`
- `tick(delta)`
- `setting_changed({ mod_id, key, value })`

### MCM (Mod Configuration Menu)
- `api.register_setting(key, spec) -> Variant` — Registers a persistent setting automatically rendered in `F9 -> Mods & Settings`.
  - Supported `type` values: `"bool"`, `"float"`, `"int"`, `"choice"` (`options: [...]`), `"string"`, `"action"` (button).
- `api.get_setting(key, default)` / `api.set_setting(key, value)`

### Hotkeys & External Assets
- `api.register_hotkey(action_id, keycode, description, callback)`
- `api.load_script(rel_path) -> GDScript` — Compiles additional `.gd` helper modules from your mod folder.
- `api.load_json(rel_path, default)` / `api.save_json(rel_path, data)`
- `api.load_texture(rel_path) -> Texture2D` (PNG/JPG/WEBP)
- `api.load_audio(rel_path) -> AudioStream` (OGG/WAV/MP3)
- `api.load_gltf(rel_path) -> Node3D` (glTF/GLB)
- `api.mount_pack(rel_path, replace_files := true) -> bool`
- `api.dump_game_api(filename) -> String` — Exports live SceneTree properties/methods/signals to `mods/DefiladeSE/dumps/`.

---

## 4. Discovering Live Defilade Internals

1. Launch Defilade and press **`F9`**.
2. Open **Live Inspector** to browse every node in `/root` (click **Main** to inspect `game.gd`'s 950+ live properties and 760+ methods), edit values live, and double-click any method to test it in the **Console** tab.
3. Click **Dump API** in the header bar to export a full JSON snapshot of the active scene (`mods/DefiladeSE/dumps/defilade_api_dump.json`), including in-match unit/vehicle/squad classes once a battle is running!

---

## 5. Important Notes for Modders
- Do **not** use `class_name` in dynamically loaded mod scripts (use `api.load_script("helper.gd")` instead).
- Always revert global changes (`Engine.time_scale`, overrides) in `_mod_unload()` so **Reload Mods** stays clean.
- Keep gameplay/balance mods to single-player skirmish or private co-op sessions where all players agree.
