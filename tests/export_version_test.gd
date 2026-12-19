extends SceneTree

const AndroidPlugin = preload("res://addons/godotx_revenue_cat/export_plugin.gd").AndroidExportPlugin


func _init() -> void:
	var failed := false
	for pair in [
		["11.9.0", "11.9.0", false],
		["11.10.0", "11.10.0", false],
		["11.9.0", "11.10.0", true],
		["10.14.1", "10.14.1", true],
		["11.8.99", "11.8.99", true],
		["11.9.0-beta", "11.9.0-beta", true],
		["12.0.0", "12.0.0", true],
		["latest", "latest", true],
		["", "", true],
	]:
		var warning := AndroidPlugin.version_warning(pair[0], pair[1])
		if (not warning.is_empty()) != pair[2]:
			push_error("Unexpected RevenueCat version warning for %s and %s" % [pair[0], pair[1]])
			failed = true
	quit(1 if failed else 0)
