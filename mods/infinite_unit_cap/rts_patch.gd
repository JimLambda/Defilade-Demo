extends RefCounted

func apply(value: int) -> void:
	RtsSettings.unit_cap_base = value
	RtsSettings.unit_cap_per_fob = value
