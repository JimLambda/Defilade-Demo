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