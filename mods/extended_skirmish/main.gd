extends Node

var _api
var _elapsed = 0.0

func _mod_init(api):
    _api = api
    process_mode = Node.PROCESS_MODE_ALWAYS
    _api.register_setting("starting_tickets", {
        "type": "int",
        "label": "Starting Conquest Tickets",
        "description": "Starting tickets per faction. Applies to new conquest matches.",
        "default": 1000,
        "min": 150,
        "max": 10000000000,
        "step": 50000
    })
    _api.log_info("EXTENDED SKIRMISH v1.0.2: Loaded")

func _process(delta):
    _elapsed += delta
    if _elapsed < 0.1:
        return
    _elapsed = 0.0
    var peer = multiplayer.multiplayer_peer
    if peer != null and not peer is OfflineMultiplayerPeer:
        return
    var game = get_tree().root.get_node_or_null("Main")
    if not is_instance_valid(game):
        return
    var conquest = game.get_node_or_null("Supply/RtsConquest")
    if not is_instance_valid(conquest):
        return
    if not bool(conquest.get("_classic")):
        return
    if float(conquest.get("start")) != 150.0:
        return
    var tickets = conquest.get("tickets")
    if not tickets is Array:
        return
    if tickets.size() != 2:
        return
    if float(tickets[0]) != 150.0 or float(tickets[1]) != 150.0:
        return
    var amount = clampf(float(_api.get_setting("starting_tickets", 1000)), 150.0, 10000.0)
    if amount == 150.0:
        return
    conquest.set("start", amount)
    conquest.get("tickets").fill(amount)
    _api.log_info("EXTENDED SKIRMISH: " + str(int(amount)) + " tickets applied to both factions")

func _mod_unload():
    pass
