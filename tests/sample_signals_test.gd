extends SceneTree

# Exercise the sample's signal connections without a store or a native singleton.
class FakePlugin:
	signal initialization_warning(message: String)
	signal customer_request_cancelled(method: String, entitlement_id: String, reason: String)
	signal customer_info_changed(data: Dictionary)
	signal customer_info(data: Dictionary)
	signal purchase_result(data: Dictionary)
	signal offerings(data: Dictionary)
	signal products(data: Dictionary)
	signal login_finished(data: Dictionary)
	signal logout_finished(data: Dictionary)
	signal subscriber(value: bool)
	signal entitlement(id: String, active: bool)
	signal verified_entitlement(id: String, active: bool, verification: String)
	signal paywall_result(data: Dictionary)
	signal restore_finished(data: Dictionary)
	signal ad_tracking_error(data: Dictionary)


func _init() -> void:
	call_deferred("_run")


func _run() -> void:
	var sample = load("res://scenes/Main.tscn").instantiate()
	root.add_child(sample)
	var plugin := FakePlugin.new()
	sample.revenuecat = plugin
	sample.connect_signals()
	plugin.emit_signal("initialization_warning", "Simulated manual collection warning")
	plugin.emit_signal("customer_request_cancelled", "check_verified_entitlement", "premium", "account_changed")
	plugin.emit_signal("purchase_result", {
		"error": "account_changed", "product_id": "coins", "transaction_id": "order-42"
	})
	plugin.emit_signal("purchase_result", {"error": "", "cancelled": false})
	var output: String = sample.log_output.text
	var failed := false
	for expected in [
		"Simulated manual collection warning", "check_verified_entitlement(premium)",
		"Error: account_changed", "coins", "order-42", "Purchase OK",
	]:
		if output.count(expected) != 1:
			push_error("Expected one occurrence of %s in the sample log" % expected)
			failed = true
	sample.free()
	quit(1 if failed else 0)
