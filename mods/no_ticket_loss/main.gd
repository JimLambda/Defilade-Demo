extends Node

# DefiladeSE mod: freezes Conquest tickets for both teams.
# Ticket bleed from flag captures (and any other source) is undone every frame.

const MOD_VERSION := "1.0.0"

var _api = null
var _conquest = null
var _frozen: Array = []
var _frozen_valid: bool = false
var _settle_timer: float = 0.0
var _diag_done: bool = false
var _warned_mp: bool = false

func _mod_init(api) -> void:
	_api = api
	process_mode = Node.PROCESS_MODE_ALWAYS

	_api.register_setting("enabled", {
		"type": "bool",
		"label": "Freeze Tickets (Both Teams)",
		"description": "When on, Conquest tickets never decrease for either team.",
		"default": true,
		"callback": func(on):
			if bool(on):
				_frozen_valid = false
				_settle_timer = 0.0
			else:
				_clear_match()
	})

	_api.register_setting("ticket_floor", {
		"type": "int",
		"label": "Minimum Frozen Ticket Value",
		"description": "If tickets are already below this when the lock starts, they are raised to it.",
		"default": 150,
		"min": 1,
		"max": 1000000000,
		"step": 50,
	})

	_api.register_setting("settle_delay", {
		"type": "float",
		"label": "Match Start Settle Delay (seconds)",
		"description": "Waits this long before locking, so other ticket mods can initialize first.",
		"default": 0.35,
		"min": 0.0,
		"max": 5.0,
		"step": 0.05,
	})

	_api.register_setting("log_restores", {
		"type": "bool",
		"label": "Log Every Ticket Restore",
		"description": "Verbose: writes a log line each time the mod cancels a ticket change.",
		"default": false,
	})

	_api.register_setting("log_diagnostics", {
		"type": "bool",
		"label": "Log Ticket-Related Game Properties Once",
		"description": "Useful if ticket loss still happens; sends names/values to the DefiladeSE log.",
		"default": false,
	})

	_api.on("match_started", func(_g): _reset_match())
	_api.on("match_ended", func(_g): _clear_match())
	_api.log_info("NO TICKET LOSS v%s: Loaded" % MOD_VERSION)

func _mod_unload() -> void:
	_clear_match()
	if _api:
		_api.log_info("NO TICKET LOSS: Unloaded cleanly.")

func _reset_match() -> void:
	_conquest = null
	_frozen.clear()
	_frozen_valid = false
	_diag_done = false
	_settle_timer = float(_api.get_setting("settle_delay", 0.35)) if _api else 0.35

func _clear_match() -> void:
	_conquest = null
	_frozen.clear()
	_frozen_valid = false
	_diag_done = false

func _process(delta: float) -> void:
	if _api == null:
		return
	if not bool(_api.get_setting("enabled", true)):
		if _frozen_valid:
			_clear_match()
		return

	var mp = multiplayer
	var peer = mp.multiplayer_peer if mp else null
	if peer != null and not peer is OfflineMultiplayerPeer:
		if not _warned_mp:
			_warned_mp = true
			_api.log_warn("NO TICKET LOSS: online multiplayer detected; skipped to avoid desync.")
		return

	if _settle_timer > 0.0:
		_settle_timer -= delta
		return

	var g = _api.get_game()
	if g == null or not is_instance_valid(g):
		return

	var con = g.get_node_or_null("Supply/RtsConquest")
	if con == null or not is_instance_valid(con):
		if _conquest != null:
			_clear_match()
		return

	if con != _conquest:
		_conquest = con
		_frozen_valid = false
		_diag_done = false

	var tickets = con.get("tickets")
	if not _is_number_array(tickets):
		return

	if not _frozen_valid:
		_capture_tickets(con, tickets)
	_enforce_tickets(tickets)

	if bool(_api.get_setting("log_diagnostics", false)) and not _diag_done:
		_log_diagnostics(g, con)

func _is_number_array(v) -> bool:
	return v is Array or v is PackedFloat32Array or v is PackedFloat64Array or v is PackedInt32Array or v is PackedInt64Array

func _capture_tickets(con, tickets) -> void:
	_frozen.clear()
	var floor_value := float(_api.get_setting("ticket_floor", 150))
	var count: int = min(tickets.size(), 2)
	for i in range(count):
		var value := float(tickets[i])
		if value < floor_value:
			value = floor_value
		_frozen.append(value)
	if _frozen.is_empty():
		return

	_frozen_valid = true
	var highest := float(_frozen[0])
	if _frozen.size() > 1:
		highest = max(highest, float(_frozen[1]))
	if _api.has_prop(con, "start"):
		var start_value = con.get("start")
		con.set("start", _typed_value(start_value, max(float(start_value), highest)))
	_api.log_info("NO TICKET LOSS: locked tickets at %s" % str(_frozen))

func _enforce_tickets(tickets) -> void:
	if not _frozen_valid:
		return
	var count: int = min(tickets.size(), _frozen.size())
	var changed := false
	for i in range(count):
		var current = tickets[i]
		var target := float(_frozen[i])
		if absf(float(current) - target) > 0.0001:
			tickets[i] = _typed_value(current, target)
			changed = true
	if changed and bool(_api.get_setting("log_restores", false)):
		_api.log_info("NO TICKET LOSS: restored tickets to %s" % str(_frozen))

func _typed_value(current, value: float):
	if typeof(current) == TYPE_INT:
		return int(round(value))
	return value

func _log_diagnostics(g, con) -> void:
	_diag_done = true
	var parts: Array[String] = []
	for obj in [g, con]:
		if obj == null or not is_instance_valid(obj):
			continue
		for p in obj.get_property_list():
			var name := str(p.get("name", ""))
			var lower := name.to_lower()
			if lower.contains("ticket") or lower.contains("bleed") or lower.contains("drain"):
				parts.append("%s.%s=%s" % [str(obj.name), name, str(obj.get(name))])
	_api.log_info("NO TICKET LOSS DIAG: " + (" | ".join(parts) if not parts.is_empty() else "no ticket-named properties found"))
