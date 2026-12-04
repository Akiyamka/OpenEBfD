extends SceneTree

const UnitCommandControllerScript := preload("res://scripts/match/unit_command_controller.gd")
const NavConstantsScript := preload("res://scripts/units/navigation/shared/nav_constants.gd")
const CursorManagerScript := preload("res://scripts/ui/cursor_manager.gd")
const CommandPumpScript := preload("res://tests/match/support/command_pump.gd")
const SimEntityRegistryScript := preload("res://scripts/sim/entity_registry.gd")
const SimAttackCommandScript := preload("res://scripts/sim/commands/attack_command.gd")
const SimStopCommandScript := preload("res://scripts/sim/commands/stop_command.gd")
const LegacyRulesFixture := preload("res://tests/support/legacy_rules_fixture.gd")
const Doubles := preload("res://tests/combat/support/combat_doubles.gd")
const CombatTurretScript := preload("res://scripts/combat/combat_turret.gd")
const UnitScene := preload("res://scenes/units/unit.tscn")
const ORKobraModelScene := preload(
	"res://assets/converted/models/OR_Kobra_H0/OR_Kobra_H0.scn"
)

var _assertions := 0
var _failures := 0
var _current_case := ""
var _completion_token := 1000


class OrderedEnemy extends Doubles.PhysicsCombatTarget:
	var entity_id := 0


class FakeUnit extends Node3D:
	var player = null
	var config_id: StringName
	var selected := false
	var move_targets: Array[Vector3] = []
	var attack_targets: Array = []
	var rejected_attack_targets: Array = []
	var attack_capable := true
	var active_order := false
	var stop_commands := 0
	## 0 until a case registers this fixture with a CommandPump (see
	## tests/match/support/command_pump.gd) -- the id the real
	## EntityNodeIndex allocated, never one this fixture invents. Present on
	## every FakeUnit, not just the ones a case registers, so
	## UnitCommandController's `&"entity_id" in entity` duck-typing check
	## behaves the same as it does against a real Unit.
	var entity_id: int = 0

	func set_selected(active: bool) -> void:
		selected = active

	func move_to(target: Vector3) -> void:
		move_targets.append(target)
		active_order = true

	func has_active_order() -> bool:
		return active_order

	func can_attack(target_or_position: Variant) -> bool:
		return attack_capable and target_or_position not in rejected_attack_targets

	func command_attack(target_or_position: Variant) -> bool:
		if not can_attack(target_or_position):
			return false
		attack_targets.append(target_or_position)
		active_order = true
		return true

	func cancel_all_orders() -> bool:
		if not active_order:
			return false
		stop_commands += 1
		active_order = false
		return true

	func is_owned_by(player_id: int) -> bool:
		return player != null and player.player_id == player_id

	func owner_player():
		return player


class FakeHarvester extends FakeUnit:
	var harvest_commands: Array[Dictionary] = []
	var unload_commands: Array[Dictionary] = []
	var cancelled_harvest_orders := 0
	var defer_navigation_orders := false
	var prepared_move_targets: Array[Vector3] = []

	func _init() -> void:
		attack_capable = false

	func can_harvest_spice() -> bool:
		return true


	func command_harvest(spice_layer, navigation_grid, cell: Vector2i) -> bool:
		harvest_commands.append({"spice_layer": spice_layer, "grid": navigation_grid, "cell": cell})
		return true

	func cancel_harvest_order() -> void:
		cancelled_harvest_orders += 1

	func can_unload_at(refinery: Node) -> bool:
		return refinery.has_method("is_refinery") and bool(refinery.call("is_refinery")) \
			and refinery.is_owned_by(player.player_id)

	func command_unload(refinery: Node, navigation_grid, spice_layer = null) -> bool:
		unload_commands.append({
			"refinery": refinery, "grid": navigation_grid, "spice_layer": spice_layer
		})
		return true

	func prepare_navigation_order(target: Vector3, _exit_point := Vector3.INF, _move_mode := 0) -> bool:
		prepared_move_targets.append(target)
		if defer_navigation_orders:
			return false
		cancel_harvest_order()
		return true


class FakeCarriedCargo extends FakeUnit:
	func can_receive_commands() -> bool:
		return false

	func can_remain_selected() -> bool:
		return false


class FakeLockedCarrier extends FakeUnit:
	func can_receive_commands() -> bool:
		return false

	func can_remain_selected() -> bool:
		return true


class FakeBuilding extends Node3D:
	## Slice R7 migrated this stand-in's consumers onto simulation_position().
	## No Match and no store exist in this suite, so it answers the way
	## Unit.simulation_position() does with nothing to ask -- with the node.
	func simulation_position() -> Vector3:
		return global_position


	var player = null
	var selected := false
	var rally_points: Array[Vector3] = []
	var refinery := false
	var ai_manufacturing := true
	var attack_capable := false
	var attack_targets: Array = []
	var active_order := false
	var stop_commands := 0
	## See FakeUnit.entity_id -- same contract, same reason.
	var entity_id: int = 0

	func set_selected(active: bool) -> void:
		selected = active

	func is_owned_by(player_id: int) -> bool:
		return player != null and player.player_id == player_id

	func owner_player():
		return player

	func set_rally_point(target: Vector3) -> void:
		rally_points.append(target)

	func can_set_rally_point() -> bool:
		return ai_manufacturing

	func is_refinery() -> bool:
		return refinery

	func can_attack(_target_or_position: Variant) -> bool:
		return attack_capable

	func command_attack(target_or_position: Variant) -> bool:
		if not can_attack(target_or_position):
			return false
		attack_targets.append(target_or_position)
		active_order = true
		return true

	func has_active_order() -> bool:
		return active_order

	func cancel_all_orders() -> bool:
		if not active_order:
			return false
		stop_commands += 1
		active_order = false
		return true


class FakeUnitCommandController extends UnitCommandController:
	var raycast_hits: Array[Dictionary] = []
	var raycast_masks: Array[int] = []
	var screen_positions: Dictionary = {}
	var cursor_time_msec := 0

	func _raycast(_screen_position: Vector2, collision_mask: int = 0xffffffff) -> Dictionary:
		raycast_masks.append(collision_mask)
		return raycast_hits.pop_front() if not raycast_hits.is_empty() else {}

	func _screen_position_for_entity(entity):
		return screen_positions.get(entity, null)

	func _cursor_time_msec() -> int:
		return cursor_time_msec


class FakeNavigation extends RefCounted:
	var commands: Array[Dictionary] = []
	var move_allowed := true
	var move_queries: Array[Dictionary] = []

	func can_move_to(units: Array, target: Vector3) -> bool:
		move_queries.append({"units": units.duplicate(), "target": target})
		return move_allowed

	func command_move(units: Array, target: Vector3, mode: int, exit_point := Vector3.INF) -> Array:
		var accepted := []
		for unit in units:
			if unit.has_method("prepare_navigation_order") \
			and not bool(unit.call("prepare_navigation_order", target, exit_point, mode)):
				continue
			accepted.append(unit)
		if not accepted.is_empty():
			commands.append({"units": accepted, "target": target, "mode": mode})
		return accepted


class FakeTargetAbility extends RefCounted:
	## Recorded once per execute() call -- see _test_target_ability_execution(),
	## which uses this to prove CommandExecutor._execute_target_ability() hands
	## the handler the command's own snapshotted acting selection, not
	## whatever UnitCommandController's live selection has become by the
	## execution tick.
	var executions: Array[Dictionary] = []
	var result_ok := true
	var result_message := "done"

	func definitions(_selection: Array[Node]) -> Array[Dictionary]:
		return [{"id": &"test_target", "slot": &"pickup", "keycode": KEY_F, "enabled": true}]

	func cursor_for(_id: StringName, _selection: Array[Node], _target, _position: Vector3) -> int:
		return CursorManagerScript.CursorType.DN5

	func execute(id: StringName, selection: Array[Node], target, position: Vector3) -> Dictionary:
		executions.append({
			"id": id, "selection": selection.duplicate(), "target": target, "position": position
		})
		return {"ok": result_ok, "message": result_message}


## A combat-deploy-style unit (Kindjal/Mortar/Kobra): unlike the MCV, `D` or a
## repeated left-click on the same selected unit must toggle both directions
## through one entry point, and the unit itself (not a separate building)
## stays immobile while `deployed`.
class FakeToggleUnit extends FakeUnit:
	var deployed := false
	var deploying := false

	func is_deployed() -> bool:
		return deployed

	func is_deploying() -> bool:
		return deploying

	func set_deployed_for_test(value: bool) -> void:
		deployed = value


class FakeDeploymentController extends RefCounted:
	var calls: Array[Node] = []
	var undeployment_calls: Array[Dictionary] = []
	var deployment_entities: Array[Node] = []
	var deployable_entities: Array[Node] = []
	var undeployable_entities: Array[Node] = []
	var availability_queries := 0
	var result := {
		"handled": true,
		"started": true,
		"message": "ATConYard deployment started",
	}
	var undeployment_result := {
		"handled": true,
		"started": true,
		"message": "ATConYard packing into ATMCV",
	}

	## Mirrors UnitDeploymentController.try_deploy's real contract: one entry
	## point that routes to undeploy when the unit reports itself deployed.
	func try_deploy(unit: Node) -> Dictionary:
		calls.append(unit)
		if unit.has_method("is_deployed") and unit.has_method("set_deployed_for_test"):
			var now_deployed := not bool(unit.call("is_deployed"))
			unit.call("set_deployed_for_test", now_deployed)
			return {
				"handled": true,
				"started": true,
				"message": "%s %s" % [String(unit.name), "deployed" if now_deployed else "undeployed"],
			}
		return result

	func can_issue_deploy(unit: Node3D) -> bool:
		availability_queries += 1
		return unit in deployable_entities

	func can_handle(unit: Node3D) -> bool:
		return unit in deployment_entities

	func try_undeploy(building: Node, target: Vector3, move_mode: int) -> Dictionary:
		undeployment_calls.append({
			"building": building, "target": target, "move_mode": move_mode
		})
		return undeployment_result

	func can_undeploy(building: Node) -> bool:
		return building in undeployable_entities


class FakeNavigationGrid extends MapNavigationGrid:
	func is_loaded() -> bool:
		return true

	func world_to_grid(world_position: Vector3) -> Vector2i:
		return Vector2i(floori(world_position.x), floori(world_position.z))

	func cell_debug(grid_position: Vector2i) -> Dictionary:
		return {"source_tile": grid_position, "terrain_name": "sand"}


class FakeSpiceLayer extends RefCounted:
	var spice_cells: Dictionary = {}

	func has_spice(cell: Vector2i) -> bool:
		return int(spice_cells.get(cell, 0)) > 0


func _initialize() -> void:
	await process_frame
	var players = root.get_node("Players")
	players.reset_for_match()
	var local_player = players.create_player(1, "Atreides Commander", Color.BLUE, &"Atreides", [&"Fremen"])
	var enemy_player = players.create_player(2, "Ordos Rival", Color.GREEN, &"Ordos")
	var neutral_player = players.neutral_player()
	players.local_player_id = 1
	players.set_relation(1, 2, PlayerData.Relation.ENEMY)

	_run_case("selection ownership and movement", _test_selection_ownership_and_movement.bind(local_player, enemy_player))
	_run_case("carried cargo remains attackable but cannot be selected", _test_carried_cargo_targeting.bind(local_player, enemy_player))
	_run_case("locked transport remains selected while cargo is pruned", _test_transport_selection_lock.bind(local_player))
	_run_case("targeting right-click cancels and D keeps deployment", _test_target_mode_input_priority.bind(local_player))
	_run_case(
		"a target ability executes on its scheduled tick with the acting selection snapshotted at click time",
		_test_target_ability_execution.bind(local_player, enemy_player)
	)
	await _test_target_hotkey_input_dispatch(local_player)
	_run_case("right click and Ctrl route target-specific attack orders", _test_attack_orders.bind(local_player, enemy_player, neutral_player))
	_run_case("clicking the selected unit again requests deployment", _test_repeated_click_deployment.bind(local_player))
	_run_case("rectangle unit selection", _test_rectangle_unit_selection.bind(local_player, enemy_player))
	_run_case("J modifies movement formation", _test_formation_modifier.bind(local_player))
	_run_case("S stops all selected units", _test_stop_shortcut.bind(local_player))
	_run_case(
		"a selection this player cannot command explains itself instead of going silent",
		_test_uncommandable_selection_explains_itself.bind(enemy_player)
	)
	_run_case("spice click issues harvester order", _test_harvester_order.bind(local_player))
	_run_case("owned refinery click issues unload order", _test_unload_order.bind(local_player, enemy_player))
	_run_case("building selection", _test_building_selection.bind(local_player))
	_run_case(
		"selected defensive buildings receive attack orders",
		_test_building_attack_order.bind(local_player, enemy_player)
	)
	_run_case("Construction Yard move command requests undeployment", _test_building_move_undeployment.bind(local_player))
	_run_case("command and selection cursors follow pointer context", _test_context_cursors.bind(local_player, enemy_player))
	_run_case("D toggles deploy and undeploy", _test_deploy_key_toggles.bind(local_player))
	_run_case("a repeated left-click on a deployed unit requests undeploy", _test_repeated_click_undeploy.bind(local_player))
	_run_case("a deployed unit rejects move orders with a generic status", _test_deployed_unit_move_rejected.bind(local_player))
	_run_case("a scheduled Kobra order tracks through the close wedge and stops on S",
		_test_scheduled_kobra_tracking.bind(local_player))
	players.reset_for_match()
	if _failures > 0:
		printerr("UnitCommandController tests: %d failures after %d assertions" % [_failures, _assertions])
		quit(1)
		return
	print("UnitCommandController tests: %d assertions passed" % _assertions)
	quit(0)


func _run_case(case_name: String, test: Callable) -> void:
	_current_case = case_name
	_completion_token += 1
	var token := _completion_token
	var failures_before := _failures
	var completed: Variant = test.call(token)
	if completed != token:
		_failures += 1
		printerr("FAIL: %s: case did not return its completion token" % case_name)
		return
	if _failures == failures_before:
		print("PASS: %s" % case_name)


func _test_selection_ownership_and_movement(token: int, local_player, enemy_player) -> int:
	# Movement is issued through the real command bus, via CommandPump -- see
	# tests/match/support/command_pump.gd and _test_stop_shortcut(). Fixtures'
	# entity_id is whatever the pump's own registry allocated.
	var pump := CommandPumpScript.new()
	var commands := FakeUnitCommandController.new()
	commands.setup(
		null, null, null, null, null, null, [], pump.turn_scheduler(), Callable(pump, "next_orderable_tick")
	)
	var statuses: Array[String] = []
	commands.status_changed.connect(func(status: String) -> void: statuses.append(status))
	root.add_child(commands)

	var local_unit := _make_unit("Scout", local_player)
	var enemy_unit := _make_unit("Raider", enemy_player)
	root.add_child(local_unit)
	root.add_child(enemy_unit)
	local_unit.entity_id = pump.register(local_unit, SimEntityRegistryScript.Kind.UNIT)
	var local_collider := Node.new()
	local_unit.add_child(local_collider)
	var enemy_collider := Node.new()
	enemy_unit.add_child(enemy_collider)

	commands.raycast_hits.append({"collider": local_collider})
	_expect(commands.handle_unhandled_input(_mouse_event(MOUSE_BUTTON_LEFT)), "left click must be handled")
	_expect(local_unit.selected, "ancestor group unit must be selected")
	_expect(commands.selection_text() == "Scout selected | owner: Atreides Commander (Atreides/Fremen, ally)", "selected owner text must match legacy format")
	_expect(statuses.back().is_empty() and commands.raycast_masks == [0xffffffff], "selection uses the all-layers raycast")

	commands.raycast_hits.append({"collider": enemy_collider})
	commands.handle_unhandled_input(_mouse_event(MOUSE_BUTTON_LEFT))
	_expect(not local_unit.selected and not enemy_unit.selected, "enemy units must not become selected")
	_expect(commands.handle_unhandled_input(_mouse_event(MOUSE_BUTTON_RIGHT)), "enemy move click must still be handled")
	_expect(enemy_unit.move_targets.is_empty() and commands.selection_text() == "No entity selected", "enemy click leaves no commandable selection")
	_expect(commands.raycast_masks == [0xffffffff, 0xffffffff], "enemy move must not issue a terrain raycast")

	commands.raycast_hits.append({"collider": local_collider})
	commands.handle_unhandled_input(_mouse_event(MOUSE_BUTTON_LEFT))
	commands.raycast_hits.append({})
	commands.raycast_hits.append({"position": Vector3(3.0, 7.0, 4.0)})
	commands.handle_unhandled_input(_mouse_event(MOUSE_BUTTON_RIGHT))
	_expect(commands.raycast_masks.back() == 1, "movement uses terrain mask one")
	_expect(
		local_unit.move_targets.is_empty(),
		"movement must not happen before its scheduled tick is pumped"
	)
	pump.pump(commands)
	_expect(enemy_unit.selected == false and local_unit.move_targets == [Vector3(3.0, 7.0, 4.0)], "owned unit moves to terrain hit")
	_expect(statuses.back() == "Moving to 3.0, 4.0", "movement status keeps legacy text without nav grid")
	commands._refresh_idle_status()
	_expect(statuses.back() == "Moving to 3.0, 4.0", "movement status remains while the order is active")
	local_unit.active_order = false
	commands._refresh_idle_status()
	_expect(statuses.back() == "Idle", "finishing the selected unit's order reports Idle")

	commands.raycast_hits.append({})
	commands.handle_unhandled_input(_mouse_event(MOUSE_BUTTON_LEFT))
	_expect(commands.selection_text() == "No entity selected", "selection miss clears selection")
	_expect(commands.handle_unhandled_input(_mouse_event(MOUSE_BUTTON_RIGHT)), "right click with no selection is handled")

	commands.queue_free()
	local_unit.queue_free()
	enemy_unit.queue_free()
	return token


func _test_carried_cargo_targeting(token: int, local_player, enemy_player) -> int:
	# Attack is issued through the real command bus, via CommandPump -- see
	# tests/match/support/command_pump.gd and _test_stop_shortcut(). Cargo
	# itself must be registered too, not just attacker: target_entity_id has
	# to resolve back to the cargo Node at execution time, or the attack
	# order falls through to attack-ground at the recorded (zero) position
	# instead -- see SimAttackCommand.target_entity_id's doc comment.
	var pump := CommandPumpScript.new()
	var commands := FakeUnitCommandController.new()
	commands.setup(
		null, null, null, null, null, null, [], pump.turn_scheduler(), Callable(pump, "next_orderable_tick")
	)
	root.add_child(commands)
	var attacker := _make_unit("Attacker", local_player)
	var cargo := FakeCarriedCargo.new()
	cargo.name = "CarriedCargo"
	cargo.player = enemy_player
	cargo.add_to_group("units")
	root.add_child(attacker)
	root.add_child(cargo)
	attacker.entity_id = pump.register(attacker, SimEntityRegistryScript.Kind.UNIT)
	cargo.entity_id = pump.register(cargo, SimEntityRegistryScript.Kind.UNIT)
	var collider := Node.new()
	cargo.add_child(collider)
	_expect(commands._find_selectable_entity(collider) == cargo,
		"resolver must retain carried cargo as a damageable target")
	commands.raycast_hits.append({"collider": collider})
	commands.handle_unhandled_input(_mouse_event(MOUSE_BUTTON_LEFT))
	_expect(not cargo.selected and commands.selection_text() == "No entity selected",
		"command-locked cargo must not become a player selection")
	commands._set_selection([attacker])
	commands.raycast_hits.append({"collider": collider})
	commands.handle_unhandled_input(_mouse_event(MOUSE_BUTTON_RIGHT))
	_expect(
		attacker.attack_targets.is_empty(),
		"the attack on carried cargo must not happen before its scheduled tick is pumped"
	)
	pump.pump(commands)
	_expect(attacker.attack_targets == [cargo], "carried cargo must remain independently attackable")
	commands.queue_free()
	attacker.queue_free()
	cargo.queue_free()
	return token


func _test_transport_selection_lock(token: int, local_player) -> int:
	var commands := FakeUnitCommandController.new()
	root.add_child(commands)
	var carrier := FakeLockedCarrier.new()
	carrier.name = "DockingCarryall"
	carrier.player = local_player
	carrier.add_to_group("units")
	root.add_child(carrier)
	commands._set_selection([carrier])
	commands._prune_uncommandable_selection()
	_expect(carrier.selected and commands.selection_text().begins_with("DockingCarryall selected"),
		"a command-locked carrier must remain selected throughout docking animation")
	commands.queue_free()
	carrier.queue_free()
	return token


func _test_target_mode_input_priority(token: int, local_player) -> int:
	# D's deploy order is issued through the real command bus, via the same
	# CommandPump every command-issuing case wires in -- see
	# tests/match/support/command_pump.gd and _test_stop_shortcut().
	var deployment := FakeDeploymentController.new()
	var pump := CommandPumpScript.new()
	pump.configure_move(null, deployment)
	var commands := FakeUnitCommandController.new()
	commands.setup(
		null, null, null, null, deployment, null, [], pump.turn_scheduler(), Callable(pump, "next_orderable_tick")
	)
	root.add_child(commands)
	var unit := FakeToggleUnit.new()
	unit.name = "Deployable"
	unit.player = local_player
	unit.add_to_group("units")
	root.add_child(unit)
	unit.entity_id = pump.register(unit, SimEntityRegistryScript.Kind.UNIT)
	commands._set_selection([unit])
	commands._target_abilities.configure(null, [FakeTargetAbility.new()])
	commands._target_abilities.selection_changed([unit])
	commands.handle_unhandled_input(_key_event(KEY_F, true))
	_expect(commands.has_active_target_ability(), "F must enter target mode before input-priority checks")
	commands.handle_unhandled_input(_mouse_event(MOUSE_BUTTON_RIGHT))
	_expect(not commands.has_active_target_ability() and unit.move_targets.is_empty(),
		"right click in target mode must only cancel and never issue a normal order")
	deployment.deployment_entities.append(unit)
	commands.handle_unhandled_input(_key_event(KEY_F, true))
	commands.handle_unhandled_input(_key_event(KEY_D, true))
	_expect(
		not commands.has_active_target_ability() and deployment.calls.is_empty(),
		"D must cancel target mode; its deploy order must not happen before its scheduled tick is pumped"
	)
	pump.pump(commands)
	_expect(deployment.calls == [unit], "D must retain its ordinary deployment behavior once pumped")
	commands.queue_free()
	unit.queue_free()
	return token


func _test_target_ability_execution(token: int, local_player, enemy_player) -> int:
	# A target ability is issued through the real command bus, via the same
	# CommandPump every command-issuing case wires in -- see
	# tests/match/support/command_pump.gd and _test_stop_shortcut(). The
	# handler is registered on both sides of the bus, exactly as Match wires
	# one shared handler list into UnitCommandController and CommandExecutor
	# (see Match._target_ability_handlers) -- a fixture that only configured
	# one side would test a handler resolution CommandExecutor never actually
	# exercises.
	var handler := FakeTargetAbility.new()
	var pump := CommandPumpScript.new()
	pump.configure_move(null, null, null, [handler])
	var commands := FakeUnitCommandController.new()
	commands.setup(
		null, null, null, null, null, null, [handler], pump.turn_scheduler(), Callable(pump, "next_orderable_tick")
	)
	var statuses: Array[String] = []
	commands.status_changed.connect(func(status: String) -> void: statuses.append(status))
	root.add_child(commands)

	var carrier := _make_unit("Carryall", local_player)
	var escort := _make_unit("Escort", local_player)
	var cargo := _make_unit("Cargo", enemy_player)
	root.add_child(carrier)
	root.add_child(escort)
	root.add_child(cargo)
	carrier.entity_id = pump.register(carrier, SimEntityRegistryScript.Kind.UNIT)
	escort.entity_id = pump.register(escort, SimEntityRegistryScript.Kind.UNIT)
	cargo.entity_id = pump.register(cargo, SimEntityRegistryScript.Kind.UNIT)
	var cargo_collider := Node.new()
	cargo.add_child(cargo_collider)

	commands._set_selection([carrier, escort])
	commands.handle_unhandled_input(_key_event(KEY_F, true))
	_expect(commands.has_active_target_ability(), "F must arm the fake target ability")

	# _execute_target_ability() raycasts entities first, then terrain -- the
	# same order _update_target_ability_cursor()'s preview already uses.
	commands.raycast_hits.append({"collider": cargo_collider})
	commands.raycast_hits.append({"position": Vector3(5.0, 0.0, 9.0)})
	commands.handle_unhandled_input(_mouse_event(MOUSE_BUTTON_LEFT))
	_expect(
		not commands.has_active_target_ability(),
		"a click always exits target mode immediately, before its command is even pumped"
	)
	_expect(
		handler.executions.is_empty(),
		"the ability must not execute before its scheduled tick is pumped"
	)
	pump.pump(commands)
	_expect(handler.executions.size() == 1, "the pumped tick must execute the ability exactly once")
	var execution: Dictionary = handler.executions[0]
	_expect(execution["id"] == &"test_target", "the executed ability id must match what was armed")
	_expect(
		execution["selection"] == [carrier, escort],
		"the executed selection must be the acting entities snapshotted at click time, not a live re-read"
	)
	_expect(execution["target"] == cargo, "the entity under the cursor must resolve to the live Node")
	_expect(
		execution["position"] == Vector3(5.0, 0.0, 9.0),
		"the terrain position must be the one recorded at click time"
	)
	_expect(statuses.back() == "done", "a successful ability must report its handler's own message")

	handler.result_ok = false
	handler.result_message = "Select eligible ground vehicle"
	commands.handle_unhandled_input(_key_event(KEY_F, true))
	_expect(commands.has_active_target_ability(), "F must re-arm the ability for a second attempt")
	commands.raycast_hits.append({})
	commands.raycast_hits.append({"position": Vector3(1.0, 0.0, 1.0)})
	commands.handle_unhandled_input(_mouse_event(MOUSE_BUTTON_LEFT))
	_expect(
		not commands.has_active_target_ability(),
		"an invalid target still exits target mode immediately at click time"
	)
	_expect(
		handler.executions.size() == 1,
		"the rejected ability must not execute before its scheduled tick is pumped"
	)
	pump.pump(commands)
	_expect(handler.executions.size() == 2, "the pumped tick must still ask the handler, even for a rejection")
	_expect(
		statuses.back() == "Select eligible ground vehicle",
		"a rejected ability must report the handler's own validation message, not a generic one"
	)

	commands.queue_free()
	carrier.queue_free()
	escort.queue_free()
	cargo.queue_free()
	return token


func _test_target_hotkey_input_dispatch(local_player) -> void:
	_current_case = "target ability hotkey precedes focused GUI input"
	var failures_before := _failures
	var commands := FakeUnitCommandController.new()
	commands.setup(null, null, null, null, null, null, [FakeTargetAbility.new()])
	root.add_child(commands)
	var unit := FakeToggleUnit.new()
	unit.name = "Carryall"
	unit.player = local_player
	unit.add_to_group("units")
	root.add_child(unit)
	commands._set_selection([unit])
	var focused_edit := LineEdit.new()
	root.add_child(focused_edit)
	focused_edit.grab_focus()
	await process_frame
	var event := InputEventKey.new()
	event.pressed = true
	event.physical_keycode = KEY_F
	Input.parse_input_event(event)
	await process_frame
	_expect(
		commands.has_active_target_ability(),
		"physical F must enter target mode through Godot input even while GUI owns keyboard focus"
	)
	commands.cancel_target_ability()
	focused_edit.queue_free()
	commands.queue_free()
	unit.queue_free()
	await process_frame
	if failures_before == _failures:
		print("PASS: %s" % _current_case)


func _test_attack_orders(token: int, local_player, enemy_player, neutral_player) -> int:
	# Attack is issued through the real command bus, via the same CommandPump
	# every command-issuing case wires in -- see
	# tests/match/support/command_pump.gd and _test_stop_shortcut(). Every
	# entity this case names as an attack target (not only the acting units)
	# must be registered too: target_entity_id has to resolve back to the
	# actual Node at execution time, or the order falls through to
	# attack-ground at the recorded (zero, here) position instead -- see
	# SimAttackCommand.target_entity_id's doc comment.
	var pump := CommandPumpScript.new()
	var commands := FakeUnitCommandController.new()
	commands.setup(
		null, null, null, null, null, null, [], pump.turn_scheduler(), Callable(pump, "next_orderable_tick")
	)
	var statuses: Array[String] = []
	commands.status_changed.connect(func(status: String) -> void: statuses.append(status))
	root.add_child(commands)

	var attacker := _make_unit("Trooper", local_player)
	var unable := _make_unit("Harvester", local_player)
	unable.attack_capable = false
	var ally := _make_unit("Ally", local_player)
	ally.config_id = &"ATAPC"
	var enemy := _make_unit("Enemy", enemy_player)
	var neutral := _make_unit("Neutral", neutral_player)
	for unit in [attacker, unable, ally, enemy, neutral]:
		root.add_child(unit)
	attacker.entity_id = pump.register(attacker, SimEntityRegistryScript.Kind.UNIT)
	unable.entity_id = pump.register(unable, SimEntityRegistryScript.Kind.UNIT)
	ally.entity_id = pump.register(ally, SimEntityRegistryScript.Kind.UNIT)
	enemy.entity_id = pump.register(enemy, SimEntityRegistryScript.Kind.UNIT)
	neutral.entity_id = pump.register(neutral, SimEntityRegistryScript.Kind.UNIT)
	var ally_collider := Node.new()
	var enemy_collider := Node.new()
	var neutral_collider := Node.new()
	ally.add_child(ally_collider)
	enemy.add_child(enemy_collider)
	neutral.add_child(neutral_collider)
	commands._set_selection([attacker, unable])

	commands.raycast_hits.append({"collider": enemy_collider})
	commands.handle_unhandled_input(_mouse_event(MOUSE_BUTTON_RIGHT))
	_expect(
		attacker.attack_targets.is_empty() and unable.attack_targets.is_empty(),
		"the enemy click's attack must not happen before its scheduled tick is pumped"
	)
	pump.pump(commands)
	_expect(attacker.attack_targets == [enemy], "ordinary right click must attack an enemy entity")
	_expect(unable.attack_targets.is_empty(), "a mixed selection must omit units unable to attack the target")
	_expect(attacker.move_targets.is_empty(), "an enemy attack click must not also become movement")
	_expect(statuses.back() == "Attacking Enemy", "a single capable unit must produce an attack status")

	commands.raycast_hits.append({"collider": ally_collider})
	commands.raycast_hits.append({"position": Vector3(4.0, 0.0, 6.0)})
	commands.handle_unhandled_input(_mouse_event(MOUSE_BUTTON_RIGHT))
	_expect(attacker.attack_targets == [enemy], "ordinary right click must not attack an allied entity")
	_expect(
		attacker.move_targets.is_empty(),
		"the allied click's movement must not happen before its scheduled tick is pumped"
	)
	pump.pump(commands)
	_expect(attacker.move_targets.back() == Vector3(4.0, 0.0, 6.0), "an allied click without Ctrl remains movement")

	commands.raycast_hits.append({"collider": neutral_collider})
	commands.raycast_hits.append({"position": Vector3(8.0, 0.0, 10.0)})
	commands.handle_unhandled_input(_mouse_event(MOUSE_BUTTON_RIGHT))
	_expect(attacker.attack_targets == [enemy], "ordinary right click must not attack a neutral entity")
	_expect(
		attacker.move_targets.size() == 1,
		"the neutral click's movement must not happen before its scheduled tick is pumped"
	)
	pump.pump(commands)
	_expect(attacker.move_targets.back() == Vector3(8.0, 0.0, 10.0), "a neutral click without Ctrl remains movement")

	commands.raycast_hits.append({"collider": ally_collider})
	commands.handle_unhandled_input(_mouse_event(MOUSE_BUTTON_RIGHT, true, Vector2.ZERO, true))
	_expect(
		attacker.attack_targets == [enemy],
		"the allied Ctrl-click's attack must not happen before its scheduled tick is pumped"
	)
	pump.pump(commands)
	_expect(
		statuses.back() == "Attacking ATAPC",
		"attack status must prefer the rules id over an autogenerated node name"
	)

	commands.raycast_hits.append({"collider": neutral_collider})
	commands.handle_unhandled_input(_mouse_event(MOUSE_BUTTON_RIGHT, true, Vector2.ZERO, true))
	var ground_target := Vector3(12.0, 0.0, 14.0)
	commands.raycast_hits.append({})
	commands.raycast_hits.append({"position": ground_target})
	commands.handle_unhandled_input(_mouse_event(MOUSE_BUTTON_RIGHT, true, Vector2.ZERO, true))
	_expect(
		attacker.attack_targets == [enemy, ally],
		"the neutral and ground Ctrl-clicks must not happen before their scheduled tick is pumped"
	)
	pump.pump(commands)
	_expect(
		attacker.attack_targets == [enemy, ally, neutral, ground_target],
		"Ctrl+right click must force allied, neutral, and attack-ground targets"
	)

	attacker.rejected_attack_targets.append(enemy)
	commands.raycast_hits.append({"collider": enemy_collider})
	commands.handle_unhandled_input(_mouse_event(MOUSE_BUTTON_RIGHT))
	_expect(
		statuses.back() != "Selected units cannot attack this target",
		"the incompatible click's rejection must not be reported before its scheduled tick is pumped"
	)
	pump.pump(commands)
	_expect(attacker.attack_targets.size() == 4, "an incompatible target must not receive an attack order")
	_expect(statuses.back() == "Selected units cannot attack this target", "an incompatible attack click must explain the rejection")
	commands.raycast_hits.append({"collider": enemy_collider})
	_expect(
		commands._command_cursor_at(Vector2.ZERO) == UnitCommandControllerScript.NO_CURSOR_OVERRIDE,
		"an enemy that no selected unit can attack must not show the attack cursor"
	)
	attacker.rejected_attack_targets.erase(enemy)
	commands.raycast_hits.append({"collider": enemy_collider})
	_expect(
		commands._command_cursor_at(Vector2.ZERO) == CursorManagerScript.CursorType.ATTACK,
		"an attackable enemy must use the dedicated attack cursor"
	)
	commands.handle_unhandled_input(_key_event(KEY_CTRL, true))
	commands.raycast_hits.append({"collider": ally_collider})
	_expect(
		commands._command_cursor_at(Vector2.ZERO) == CursorManagerScript.CursorType.ATTACK,
		"held Ctrl must show the attack cursor over an attackable ally"
	)
	commands.raycast_hits.append({})
	commands.raycast_hits.append({"position": ground_target})
	_expect(
		commands._command_cursor_at(Vector2.ZERO) == CursorManagerScript.CursorType.ATTACK,
		"held Ctrl must show the attack cursor over attackable ground"
	)
	commands.handle_unhandled_input(_key_event(KEY_CTRL, false))

	commands.queue_free()
	for unit in [attacker, unable, ally, enemy, neutral]:
		unit.queue_free()
	return token


func _test_repeated_click_deployment(token: int, local_player) -> int:
	# Deploy is issued through the real command bus, via the same CommandPump
	# every command-issuing case wires in -- see
	# tests/match/support/command_pump.gd and _test_stop_shortcut().
	var deployment := FakeDeploymentController.new()
	var pump := CommandPumpScript.new()
	pump.configure_move(null, deployment)
	var commands := FakeUnitCommandController.new()
	commands.setup(
		null, null, null, null, deployment, null, [], pump.turn_scheduler(), Callable(pump, "next_orderable_tick")
	)
	var statuses: Array[String] = []
	commands.status_changed.connect(func(status: String) -> void: statuses.append(status))
	root.add_child(commands)

	var mcv := _make_unit("ATMCV", local_player)
	root.add_child(mcv)
	mcv.entity_id = pump.register(mcv, SimEntityRegistryScript.Kind.UNIT)
	var collider := Node.new()
	mcv.add_child(collider)
	commands.raycast_hits.append({"collider": collider})
	commands.handle_unhandled_input(_mouse_event(MOUSE_BUTTON_LEFT))
	_expect(deployment.calls.is_empty(), "the first click must only select the MCV")

	deployment.deployment_entities.append(mcv)
	commands.raycast_hits.append({"collider": collider})
	commands.handle_unhandled_input(_mouse_event(MOUSE_BUTTON_LEFT))
	_expect(
		deployment.calls.is_empty(),
		"the deploy order must not happen before its scheduled tick is pumped"
	)
	pump.pump(commands)
	_expect(deployment.calls == [mcv], "the next click on the same selected unit must request deploy")
	_expect(mcv.selected, "the MCV must remain selected during its deployment animation")
	_expect(statuses.back() == "ATConYard deployment started", "deployment status must reach the shared selection label")

	commands.queue_free()
	mcv.queue_free()
	return token


func _test_building_selection(token: int, local_player) -> int:
	var pump := CommandPumpScript.new()
	var commands := FakeUnitCommandController.new()
	commands.setup(
		null, null, null, null, null, null, [], pump.turn_scheduler(), Callable(pump, "next_orderable_tick")
	)
	root.add_child(commands)

	var building := FakeBuilding.new()
	building.name = "Construction Yard"
	building.player = local_player
	building.add_to_group("buildings")
	root.add_child(building)
	building.entity_id = pump.register(building, SimEntityRegistryScript.Kind.BUILDING)
	var collider := Node.new()
	building.add_child(collider)

	commands.raycast_hits.append({"collider": collider})
	_expect(commands.handle_unhandled_input(_mouse_event(MOUSE_BUTTON_LEFT)), "building click must be handled")
	_expect(building.selected, "owned building must use the shared selection flow")
	_expect(commands.selection_text() == "Construction Yard selected | owner: Atreides Commander (Atreides/Fremen, ally)", "building selection must include ownership")

	commands.raycast_hits.append({})
	commands.raycast_hits.append({"position": Vector3(6.0, 0.0, 9.0)})
	commands.handle_unhandled_input(_mouse_event(MOUSE_BUTTON_RIGHT))
	_expect(building.selected, "right click must not clear a stationary building selection")
	_expect(commands.raycast_masks == [0xffffffff, 2, 1], "building rally points must separate entity and terrain raycasts")
	_expect(
		building.rally_points.is_empty(),
		"the rally point must not be set before its scheduled tick is pumped"
	)
	pump.pump(commands)
	_expect(building.rally_points == [Vector3(6.0, 0.0, 9.0)], "right click on a building must set its rally point")

	commands.queue_free()
	building.queue_free()
	return token


func _test_building_attack_order(
	token: int, local_player, enemy_player
	) -> int:
	# Attack is issued through the real command bus, via CommandPump -- see
	# tests/match/support/command_pump.gd and _test_stop_shortcut(). Both
	# turret and enemy must be registered: target_entity_id has to resolve
	# back to the enemy Node at execution time, or the order falls through to
	# attack-ground at the recorded (zero, here) position instead -- see
	# SimAttackCommand.target_entity_id's doc comment.
	var pump := CommandPumpScript.new()
	var commands := FakeUnitCommandController.new()
	commands.setup(
		null, null, null, null, null, null, [], pump.turn_scheduler(), Callable(pump, "next_orderable_tick")
	)
	var statuses: Array[String] = []
	commands.status_changed.connect(
		func(status: String) -> void: statuses.append(status)
	)
	root.add_child(commands)
	var turret := FakeBuilding.new()
	turret.name = "ATRocketTurret"
	turret.player = local_player
	turret.ai_manufacturing = false
	turret.attack_capable = true
	turret.add_to_group("buildings")
	root.add_child(turret)
	var enemy := _make_unit("Enemy", enemy_player)
	enemy.config_id = &"Enemy"
	root.add_child(enemy)
	turret.entity_id = pump.register(turret, SimEntityRegistryScript.Kind.BUILDING)
	enemy.entity_id = pump.register(enemy, SimEntityRegistryScript.Kind.UNIT)
	var enemy_collider := Node.new()
	enemy.add_child(enemy_collider)
	commands._set_selection([turret])
	commands.raycast_hits.append({"collider": enemy_collider})
	commands.handle_unhandled_input(
		_mouse_event(MOUSE_BUTTON_RIGHT)
	)
	_expect(
		turret.attack_targets.is_empty(),
		"the turret's attack must not happen before its scheduled tick is pumped"
	)
	pump.pump(commands)
	_expect(
		turret.attack_targets == [enemy],
		"right click on an enemy must route through the building combat API"
	)
	_expect(
		statuses.back() == "Attacking Enemy",
		"a single selected turret must report the shared attack status"
	)
	commands.raycast_hits.append({"collider": enemy_collider})
	_expect(
		commands._command_cursor_at(Vector2.ZERO) \
			== CursorManagerScript.CursorType.ATTACK,
		"an attackable enemy must expose the turret's attack cursor"
	)
	var ground_target := Vector3(12.0, 0.0, 14.0)
	commands.handle_unhandled_input(_key_event(KEY_CTRL, true))
	commands.raycast_hits.append({})
	commands.raycast_hits.append({"position": ground_target})
	_expect(
		commands._command_cursor_at(Vector2.ZERO) \
			== CursorManagerScript.CursorType.ATTACK,
		"a stationary turret's attack-ground command must expose its attack cursor"
	)
	commands.handle_unhandled_input(_key_event(KEY_CTRL, false))
	commands._refresh_idle_status()
	_expect(
		statuses.back() == "Attacking Enemy",
		"the building's active attack order must keep the status non-idle"
	)
	turret.active_order = false
	commands._refresh_idle_status()
	_expect(
		statuses.back() == "Idle",
		"finishing a building attack order must report Idle"
	)
	commands.queue_free()
	turret.queue_free()
	enemy.queue_free()
	return token


func _test_building_move_undeployment(token: int, local_player) -> int:
	var deployment := FakeDeploymentController.new()
	var pump := CommandPumpScript.new()
	pump.configure_move(null, deployment)
	var commands := FakeUnitCommandController.new()
	commands.setup(
		null, null, null, null, deployment, null, [], pump.turn_scheduler(), Callable(pump, "next_orderable_tick")
	)
	var statuses: Array[String] = []
	commands.status_changed.connect(func(status: String) -> void: statuses.append(status))
	root.add_child(commands)

	var con_yard := FakeBuilding.new()
	con_yard.name = "ATConYard"
	con_yard.player = local_player
	# Real Construction Yards never carry Rules.txt's AiManufacturing flag;
	# undeployment must not depend on the ordinary rally-point capability.
	con_yard.ai_manufacturing = false
	con_yard.add_to_group("buildings")
	root.add_child(con_yard)
	con_yard.entity_id = pump.register(con_yard, SimEntityRegistryScript.Kind.BUILDING)
	deployment.undeployable_entities.append(con_yard)
	var collider := Node.new()
	con_yard.add_child(collider)

	commands.raycast_hits.append({"collider": collider})
	commands.handle_unhandled_input(_mouse_event(MOUSE_BUTTON_LEFT))
	commands.raycast_hits.append({})
	commands.raycast_hits.append({"position": Vector3(24.0, 0.0, 30.0)})
	commands.handle_unhandled_input(_mouse_event(MOUSE_BUTTON_RIGHT))

	_expect(
		deployment.undeployment_calls.is_empty(),
		"the undeployment request must not happen before its scheduled tick is pumped"
	)
	pump.pump(commands)
	_expect(deployment.undeployment_calls.size() == 1, "a selected Construction Yard must route its move command through undeployment")
	if not deployment.undeployment_calls.is_empty():
		var request: Dictionary = deployment.undeployment_calls[0]
		_expect(request["building"] == con_yard, "the undeployment request must retain the selected building")
		_expect(request["target"] == Vector3(24.0, 0.0, 30.0), "the undeployment request must retain the clicked move target")
		_expect(request["move_mode"] == NavConstantsScript.MoveMode.FREE, "the undeployment request must retain the movement mode")
	_expect(con_yard.rally_points.is_empty(), "a handled Construction Yard move must not become a rally point")
	_expect(statuses.back() == "ATConYard packing into ATMCV", "the packing status must reach the shared selection label")

	commands.queue_free()
	con_yard.queue_free()
	return token


func _test_context_cursors(token: int, local_player, enemy_player) -> int:
	var navigation := FakeNavigation.new()
	var deployment := FakeDeploymentController.new()
	var terrain := MapLoader.new()
	terrain.navigation_grid = FakeNavigationGrid.new()
	terrain.spice_layer = FakeSpiceLayer.new()
	# This case is almost entirely cursor probing (_command_cursor_at()),
	# which _command_move() never touches -- but its last two right-clicks
	# still route through _command_move(), which now refuses to issue
	# anything without a wired command bus (see that method's guard).
	var pump := CommandPumpScript.new()
	pump.configure_move(navigation, deployment, terrain)
	var commands := FakeUnitCommandController.new()
	commands.setup(
		null, terrain, navigation, null, deployment, null, [],
		pump.turn_scheduler(), Callable(pump, "next_orderable_tick")
	)
	root.add_child(commands)

	var scout := _make_unit("Scout", local_player)
	var tank := _make_unit("Tank", local_player)
	var mcv := _make_unit("ATMCV", local_player)
	var enemy := _make_unit("Raider", enemy_player)
	root.add_child(scout)
	root.add_child(tank)
	root.add_child(mcv)
	root.add_child(enemy)
	# Only scout's move actually reaches CommandExecutor below (the row-four
	# rejection case at the very end); every other selection here only ever
	# drives cursor probes, which never submit a command.
	scout.entity_id = pump.register(scout, SimEntityRegistryScript.Kind.UNIT)
	var scout_collider := Node.new()
	var tank_collider := Node.new()
	var mcv_collider := Node.new()
	var enemy_collider := Node.new()
	scout.add_child(scout_collider)
	tank.add_child(tank_collider)
	mcv.add_child(mcv_collider)
	enemy.add_child(enemy_collider)

	var barracks := FakeBuilding.new()
	barracks.name = "ATBarracks"
	barracks.player = local_player
	barracks.add_to_group("buildings")
	root.add_child(barracks)
	commands._set_selection([barracks])
	commands.raycast_hits.append({})
	commands.raycast_hits.append({"position": Vector3(8.0, 0.0, 10.0)})
	_expect(
		commands._command_cursor_at(Vector2.ZERO) == CursorManagerScript.CursorType.PLACE_FLAG,
		"a valid building rally point must use the place-flag cursor"
	)
	commands.raycast_hits.append({})
	commands.raycast_hits.append({})
	_expect(
		commands._command_cursor_at(Vector2.ZERO) == CursorManagerScript.CursorType.CANT_PLACE_FLAG,
		"a rally point outside terrain must use the cant-place-flag cursor"
	)
	var windtrap := FakeBuilding.new()
	windtrap.name = "ATSmWindtrap"
	windtrap.player = local_player
	windtrap.ai_manufacturing = false
	windtrap.add_to_group("buildings")
	root.add_child(windtrap)
	commands._set_selection([windtrap])
	commands.raycast_hits.append({})
	_expect(
		commands._command_cursor_at(Vector2.ZERO) == UnitCommandControllerScript.NO_CURSOR_OVERRIDE,
		"a building without AiManufacturing must not expose a rally-point cursor"
	)
	# windtrap is never registered with the pump, so _command_move()'s
	# entity_ids ends up empty and no command is ever submitted -- but not
	# before it raycasts terrain unconditionally first (see that method's doc
	# comment on why the raycast no longer waits on a partition result), one
	# more raycast than the old partition-gated code ever issued here. That
	# extra "1" is why the mask list below has 27 entries where the pre-Move
	# conversion test had 26.
	commands.raycast_hits.append({})
	commands.handle_unhandled_input(_mouse_event(MOUSE_BUTTON_RIGHT))
	_expect(
		windtrap.rally_points.is_empty(),
		"a building without AiManufacturing must reject right-click rally points"
	)

	commands._set_selection([])
	commands.raycast_hits.append({"collider": scout_collider})
	_expect(
		commands._command_cursor_at(Vector2.ZERO) == CursorManagerScript.CursorType.OVER_UNIT,
		"an unselected owned unit must use the row-six selection cursor"
	)
	deployment.deployment_entities.append(mcv)
	deployment.deployable_entities.append(mcv)
	commands.raycast_hits.append({"collider": mcv_collider})
	_expect(
		commands._command_cursor_at(Vector2.ZERO) == CursorManagerScript.CursorType.OVER_UNIT,
		"an unselected deploy-capable MCV must still use the selection cursor"
	)
	_expect(
		deployment.availability_queries == 0,
		"deployment availability must not be checked before the selected MCV is hovered"
	)
	commands._set_selection([mcv])
	commands.raycast_hits.append({"collider": mcv_collider})
	_expect(
		commands._command_cursor_at(Vector2.ZERO) == CursorManagerScript.CursorType.DEPLOY,
		"a selected MCV at a valid site must use the deploy cursor"
	)
	_expect(deployment.availability_queries == 1, "the first selected-MCV hover must check deployment")
	deployment.deployable_entities.erase(mcv)
	mcv.position.x += 4.0
	commands.raycast_hits.append({"collider": mcv_collider})
	_expect(
		commands._command_cursor_at(Vector2.ZERO) == CursorManagerScript.CursorType.DEPLOY,
		"deployment cursor checks must retain their result during the one-second interval"
	)
	_expect(
		deployment.availability_queries == 1,
		"a moving selected MCV must not trigger another deployment check in the same second"
	)
	commands.cursor_time_msec += UnitCommandControllerScript.DEPLOYMENT_CURSOR_CHECK_INTERVAL_MSEC
	commands.raycast_hits.append({"collider": mcv_collider})
	_expect(
		commands._command_cursor_at(Vector2.ZERO) == CursorManagerScript.CursorType.CANT_DEPLOY,
		"an invalid site must use Cant Deploy at the next one-second check"
	)
	_expect(deployment.availability_queries == 2, "deployment availability must update once per second")
	commands._set_selection([scout])
	commands.raycast_hits.append({"collider": scout_collider})
	commands.raycast_hits.append({"position": Vector3(12.0, 0.0, 14.0)})
	_expect(
		commands._command_cursor_at(Vector2.ZERO) == CursorManagerScript.CursorType.MOVE,
		"the selected unit itself must not use the row-six cursor"
	)

	commands.raycast_hits.append({"collider": tank_collider})
	_expect(
		commands._command_cursor_at(Vector2.ZERO) == CursorManagerScript.CursorType.OVER_UNIT,
		"another selectable unit must keep the row-six cursor"
	)
	commands.raycast_hits.append({})
	commands.raycast_hits.append({"position": Vector3(20.0, 0.0, 22.0)})
	_expect(
		commands._command_cursor_at(Vector2.ZERO) == CursorManagerScript.CursorType.MOVE,
		"a valid movement point must use the row-two cursor"
	)
	_expect(
		navigation.move_queries.back()["units"] == [scout],
		"movement cursor validation must use the selected movable units"
	)
	navigation.move_allowed = false
	commands.raycast_hits.append({})
	commands.raycast_hits.append({"position": Vector3(30.0, 0.0, 32.0)})
	_expect(
		commands._command_cursor_at(Vector2.ZERO) == CursorManagerScript.CursorType.CANT_MOVE,
		"an invalid movement point must use the row-four cursor"
	)
	commands.raycast_hits.append({})
	commands.raycast_hits.append({})
	_expect(
		commands._command_cursor_at(Vector2.ZERO) == CursorManagerScript.CursorType.CANT_MOVE,
		"missing terrain must use the row-four cursor while a movable unit is selected"
	)

	var harvester := FakeHarvester.new()
	harvester.name = "Harvester"
	harvester.player = local_player
	harvester.add_to_group("units")
	root.add_child(harvester)
	var refinery := FakeBuilding.new()
	refinery.name = "ATRefinery"
	refinery.player = local_player
	refinery.refinery = true
	refinery.add_to_group("buildings")
	root.add_child(refinery)
	var refinery_collider := Node.new()
	refinery.add_child(refinery_collider)
	commands._set_selection([harvester])
	commands.raycast_hits.append({"collider": refinery_collider})
	_expect(
		commands._command_cursor_at(Vector2.ZERO) == CursorManagerScript.CursorType.ENTER,
		"a selected harvester over its refinery must use the row-five interaction cursor"
	)
	navigation.move_allowed = true
	terrain.spice_layer.spice_cells[Vector2i(50, 52)] = 100
	commands.raycast_hits.append({})
	commands.raycast_hits.append({"position": Vector3(50.2, 0.0, 52.7)})
	_expect(
		commands._command_cursor_at(Vector2.ZERO) == CursorManagerScript.CursorType.ATTACK,
		"a harvester over spice must use the Attack cursor for its gather order"
	)

	commands._set_selection([])
	commands.raycast_hits.append({"collider": enemy_collider})
	_expect(
		commands._command_cursor_at(Vector2.ZERO) == UnitCommandControllerScript.NO_CURSOR_OVERRIDE,
		"an entity that cannot be selected must leave the pointer cursor unchanged"
	)
	navigation.move_allowed = false
	commands._set_selection([scout])
	commands.raycast_hits.append({})
	commands.raycast_hits.append({"position": Vector3(40.0, 0.0, 42.0)})
	commands.handle_unhandled_input(_mouse_event(MOUSE_BUTTON_RIGHT))
	_expect(
		navigation.commands.is_empty(),
		"the row-four destination's rejection must not need its scheduled tick pumped to be silent"
	)
	pump.pump(commands)
	_expect(
		navigation.commands.is_empty(),
		"a row-four destination must reject the movement order itself"
	)
	_expect(
		commands.raycast_masks == [
			2, 1, 2, 1, 2, 2, 1, 2, 2, 2, 2, 2, 2, 1, 2, 2, 1, 2, 1, 2, 1, 2, 2, 1, 2, 2, 1
		],
		"cursor context must keep entity and terrain raycasts on their dedicated layers"
	)

	commands.queue_free()
	scout.queue_free()
	tank.queue_free()
	mcv.queue_free()
	enemy.queue_free()
	harvester.queue_free()
	refinery.queue_free()
	barracks.queue_free()
	windtrap.queue_free()
	terrain.free()
	return token


func _test_rectangle_unit_selection(token: int, local_player, enemy_player) -> int:
	var pump := CommandPumpScript.new()
	var commands := FakeUnitCommandController.new()
	commands.setup(
		null, null, null, null, null, null, [], pump.turn_scheduler(), Callable(pump, "next_orderable_tick")
	)
	root.add_child(commands)
	var scout := _make_unit("Scout", local_player)
	var tank := _make_unit("Tank", local_player)
	var enemy := _make_unit("Raider", enemy_player)
	root.add_child(scout)
	root.add_child(tank)
	root.add_child(enemy)
	scout.entity_id = pump.register(scout, SimEntityRegistryScript.Kind.UNIT)
	tank.entity_id = pump.register(tank, SimEntityRegistryScript.Kind.UNIT)
	commands.screen_positions = {
		scout: Vector2(20.0, 20.0),
		tank: Vector2(70.0, 60.0),
		enemy: Vector2(50.0, 50.0),
	}

	_expect(commands.handle_unhandled_input(_mouse_event(MOUSE_BUTTON_LEFT, true, Vector2(10.0, 10.0))), "drag start must be handled")
	_expect(commands.handle_unhandled_input(_mouse_event(MOUSE_BUTTON_LEFT, false, Vector2(100.0, 100.0))), "drag release must be handled")
	_expect(scout.selected and tank.selected and not enemy.selected, "rectangle selects only owned units inside it")
	_expect(commands.selection_text() == "2 units selected", "rectangle selection must describe the group")

	commands.raycast_hits.append({})
	commands.raycast_hits.append({"position": Vector3(4.0, 5.0, 6.0)})
	commands.handle_unhandled_input(_mouse_event(MOUSE_BUTTON_RIGHT))
	_expect(
		scout.move_targets.is_empty() and tank.move_targets.is_empty(),
		"the rectangle's movement must not happen before its scheduled tick is pumped"
	)
	pump.pump(commands)
	_expect(scout.move_targets == [Vector3(4.0, 5.0, 6.0)] and tank.move_targets == [Vector3(4.0, 5.0, 6.0)], "right click commands every selected unit")

	commands.queue_free()
	scout.queue_free()
	tank.queue_free()
	enemy.queue_free()
	return token


func _test_formation_modifier(token: int, local_player) -> int:
	var navigation := FakeNavigation.new()
	var pump := CommandPumpScript.new()
	# The same FakeNavigation instance goes to both: UnitCommandController's
	# copy is unused by the move path now (it only ever read the formation
	# modifier), but CommandExecutor's is what actually calls command_move().
	pump.configure_move(navigation)
	var commands := FakeUnitCommandController.new()
	commands.setup(
		null, null, navigation, null, null, null, [], pump.turn_scheduler(), Callable(pump, "next_orderable_tick")
	)
	root.add_child(commands)
	var unit := _make_unit("FormationScout", local_player)
	root.add_child(unit)
	unit.entity_id = pump.register(unit, SimEntityRegistryScript.Kind.UNIT)
	var collider := Node.new()
	unit.add_child(collider)

	commands.raycast_hits.append({"collider": collider})
	commands.handle_unhandled_input(_mouse_event(MOUSE_BUTTON_LEFT))
	_expect(not commands.handle_unhandled_input(_key_event(KEY_J, true)), "J press must not consume unrelated input")
	commands.raycast_hits.append({})
	commands.raycast_hits.append({"position": Vector3(12.0, 0.0, 14.0)})
	commands.handle_unhandled_input(_mouse_event(MOUSE_BUTTON_RIGHT))
	_expect(
		navigation.commands.is_empty(),
		"J plus right click's navigation command must not happen before its scheduled tick is pumped"
	)
	pump.pump(commands)
	_expect(navigation.commands.size() == 1, "J plus right click must issue one navigation command")
	_expect(navigation.commands[0]["mode"] == NavConstantsScript.MoveMode.FORMATION, "held J must select formation movement")

	commands.handle_unhandled_input(_key_event(KEY_J, false))
	commands.raycast_hits.append({})
	commands.raycast_hits.append({"position": Vector3(16.0, 0.0, 18.0)})
	commands.handle_unhandled_input(_mouse_event(MOUSE_BUTTON_RIGHT))
	_expect(
		navigation.commands.size() == 1,
		"releasing J's navigation command must not happen before its scheduled tick is pumped"
	)
	pump.pump(commands)
	_expect(navigation.commands[1]["mode"] == NavConstantsScript.MoveMode.FREE, "releasing J must restore free movement")

	commands.queue_free()
	unit.queue_free()
	return token


## Regression test for feedback that went missing without a single assertion
## noticing. Before the move and attack orders went onto the command bus,
## both aborted with "Cannot command this player" when the selection held an
## entity this player does not control; both guards disappeared in that
## conversion, leaving a selected enemy unit answering a right-click with
## complete silence. The string was never asserted anywhere, so the suite
## stayed green through the loss -- which is the whole reason this case
## exists rather than a comment.
func _test_uncommandable_selection_explains_itself(token: int, enemy_player) -> int:
	var pump := CommandPumpScript.new()
	var commands := FakeUnitCommandController.new()
	commands.setup(
		null, null, null, null, null, null, [], pump.turn_scheduler(), Callable(pump, "next_orderable_tick")
	)
	var statuses: Array[String] = []
	commands.status_changed.connect(func(status: String) -> void: statuses.append(status))
	root.add_child(commands)
	var hostile := _make_unit("HostileScout", enemy_player)
	root.add_child(hostile)
	hostile.entity_id = pump.register(hostile, SimEntityRegistryScript.Kind.UNIT)
	commands._set_selection([hostile])

	# _command_at() raycasts twice per click -- entities first, then terrain --
	# so the empty hit here is the "clicked nothing selectable" answer and the
	# second is the ground the click landed on.
	commands.raycast_hits.append({})
	commands.raycast_hits.append({"position": Vector3(4.0, 0.0, 4.0)})
	commands.handle_unhandled_input(_mouse_event(MOUSE_BUTTON_RIGHT, true, Vector2(10.0, 10.0)))
	_expect(
		statuses.has("Cannot command this player"),
		"a move click on a selection this player does not control must say so"
	)
	_expect(
		hostile.move_targets.is_empty(),
		"the uncommandable entity must not receive an order either"
	)

	statuses.clear()
	commands.handle_unhandled_input(_key_event(KEY_S, true))
	_expect(
		statuses.has("Cannot command this player"),
		"Stop must explain itself the same way rather than doing nothing in silence"
	)

	statuses.clear()
	commands.handle_unhandled_input(_key_event(KEY_D, true))
	_expect(
		statuses.has("Cannot command this player"),
		"D must explain itself the same way rather than doing nothing in silence"
	)

	statuses.clear()
	var fake_ability := FakeTargetAbility.new()
	commands._target_abilities.configure(null, [fake_ability])
	commands.handle_unhandled_input(_key_event(KEY_F, true))
	_expect(
		commands.has_active_target_ability(),
		"the fake ability must arm even for a selection this player does not control"
	)
	commands.raycast_hits.append({})
	commands.raycast_hits.append({"position": Vector3(6.0, 0.0, 6.0)})
	commands.handle_unhandled_input(_mouse_event(MOUSE_BUTTON_LEFT))
	_expect(
		not commands.has_active_target_ability(),
		"the click must still exit target mode even though nothing could be commanded"
	)
	_expect(
		statuses.has("Cannot command this player"),
		"a target ability click on a selection this player does not control must say so"
	)

	pump.pump(commands)
	_expect(
		hostile.move_targets.is_empty() and hostile.stop_commands == 0
			and fake_ability.executions.is_empty(),
		"nothing must reach the entity on the tick either -- no command was ever submitted"
	)

	hostile.queue_free()
	commands.queue_free()
	return token


func _test_stop_shortcut(token: int, local_player) -> int:
	# Stop is issued through the real command bus, via the same CommandPump
	# every future command-issuing case wires in -- see
	# tests/match/support/command_pump.gd. Fixtures' entity_id is whatever
	# the pump's own registry allocated, never a number this case invents.
	var pump := CommandPumpScript.new()
	var commands := FakeUnitCommandController.new()
	commands.setup(
		null, null, null, null, null, null, [], pump.turn_scheduler(), Callable(pump, "next_orderable_tick")
	)
	var statuses: Array[String] = []
	commands.status_changed.connect(func(status: String) -> void: statuses.append(status))
	root.add_child(commands)
	var scout := _make_unit("StopScout", local_player)
	var tank := _make_unit("StopTank", local_player)
	root.add_child(scout)
	root.add_child(tank)
	scout.entity_id = pump.register(scout, SimEntityRegistryScript.Kind.UNIT)
	tank.entity_id = pump.register(tank, SimEntityRegistryScript.Kind.UNIT)
	scout.active_order = true
	tank.active_order = true
	commands._set_selection([scout, tank])

	var stop_event := _key_event(KEY_S, true)
	_expect(commands.handle_unhandled_input(stop_event), "S press must be consumed as a unit command")
	_expect(
		scout.stop_commands == 0 and tank.stop_commands == 0,
		"Stop must not cancel orders before its scheduled tick is pumped"
	)
	pump.pump(commands)
	_expect(
		scout.stop_commands == 1 and tank.stop_commands == 1,
		"S must cancel every selected unit's orders"
	)
	_expect(not scout.active_order and not tank.active_order, "S must leave all selected units idle")
	_expect(statuses.back() == "2 orders stopped", "group Stop must report how many orders stopped")

	stop_event.echo = true
	commands.handle_unhandled_input(stop_event)
	commands.handle_unhandled_input(_key_event(KEY_S, false))
	_expect(
		scout.stop_commands == 1 and tank.stop_commands == 1,
		"key echo and release must not repeat the Stop command"
	)

	scout.active_order = true
	tank.active_order = true
	var physical_stop := _key_event(KEY_NONE, true)
	physical_stop.physical_keycode = KEY_S
	commands.handle_unhandled_input(physical_stop)
	_expect(
		scout.stop_commands == 1 and tank.stop_commands == 1,
		"the physical S press must not cancel orders before its scheduled tick is pumped"
	)
	pump.pump(commands)
	_expect(
		scout.stop_commands == 2 and tank.stop_commands == 2,
		"the physical S key must work independently of the keyboard layout"
	)
	var status_count := statuses.size()
	commands.handle_unhandled_input(physical_stop)
	pump.pump(commands)
	_expect(
		scout.stop_commands == 2 and tank.stop_commands == 2 \
		and statuses.size() == status_count,
		"Stop must ignore selected entities that no longer have an active order"
	)

	var building := FakeBuilding.new()
	building.player = local_player
	building.attack_capable = true
	building.active_order = true
	building.rally_points.append(Vector3(9.0, 0.0, 12.0))
	building.add_to_group("buildings")
	root.add_child(building)
	building.entity_id = pump.register(building, SimEntityRegistryScript.Kind.BUILDING)
	commands._set_selection([building])
	commands.handle_unhandled_input(_key_event(KEY_S, true))
	_expect(
		building.stop_commands == 0 and building.active_order,
		"a building Stop must not cancel its order before its scheduled tick is pumped"
	)
	pump.pump(commands)
	_expect(
		building.stop_commands == 1 and not building.active_order,
		"Stop must cancel a selected building's attack order"
	)
	_expect(
		building.rally_points == [Vector3(9.0, 0.0, 12.0)],
		"Stop must preserve a selected building's rally point"
	)
	_expect(statuses.back() == "Stopped", "a stopped building attack must report status")

	commands.queue_free()
	scout.queue_free()
	tank.queue_free()
	building.queue_free()
	return token


func _test_harvester_order(token: int, local_player) -> int:
	var navigation := FakeNavigation.new()
	var terrain := MapLoader.new()
	terrain.navigation_grid = FakeNavigationGrid.new()
	terrain.spice_layer = FakeSpiceLayer.new()
	terrain.spice_layer.spice_cells[Vector2i(12, 14)] = 200
	var pump := CommandPumpScript.new()
	pump.configure_move(navigation, null, terrain)
	var commands := FakeUnitCommandController.new()
	commands.setup(
		null, terrain, navigation, null, null, null, [], pump.turn_scheduler(), Callable(pump, "next_orderable_tick")
	)
	var statuses: Array[String] = []
	commands.status_changed.connect(func(status: String) -> void: statuses.append(status))
	root.add_child(commands)

	var harvester := FakeHarvester.new()
	harvester.name = "Harvester"
	harvester.player = local_player
	harvester.add_to_group("units")
	root.add_child(harvester)
	harvester.entity_id = pump.register(harvester, SimEntityRegistryScript.Kind.UNIT)
	var collider := Node.new()
	harvester.add_child(collider)
	commands.raycast_hits.append({"collider": collider})
	commands.handle_unhandled_input(_mouse_event(MOUSE_BUTTON_LEFT))

	commands.raycast_hits.append({})
	commands.raycast_hits.append({"position": Vector3(12.4, 0.0, 14.8)})
	commands.handle_unhandled_input(_mouse_event(MOUSE_BUTTON_RIGHT))
	_expect(
		harvester.harvest_commands.is_empty(),
		"the harvesting order must not happen before its scheduled tick is pumped"
	)
	pump.pump(commands)
	_expect(harvester.harvest_commands.size() == 1, "a spice-cell click must issue the dedicated harvesting order")
	_expect(harvester.harvest_commands[0]["cell"] == Vector2i(12, 14), "the harvesting order must retain the clicked navigation cell")
	_expect(navigation.commands.is_empty() and harvester.move_targets.is_empty(), "a harvester spice order must not also become a generic move")
	_expect(statuses.back().begins_with("Harvesting spice at 12.4, 14.8"), "the command status must identify resource collection")

	commands.raycast_hits.append({})
	commands.raycast_hits.append({"position": Vector3(20.0, 0.0, 21.0)})
	commands.handle_unhandled_input(_mouse_event(MOUSE_BUTTON_RIGHT))
	_expect(
		harvester.cancelled_harvest_orders == 0,
		"the later ordinary move must not cancel the harvesting order before its scheduled tick is pumped"
	)
	pump.pump(commands)
	_expect(harvester.cancelled_harvest_orders == 1, "a later ordinary move must cancel the harvesting order")
	_expect(navigation.commands.size() == 1 and navigation.commands[0]["units"] == [harvester], "an empty-cell click must retain ordinary movement")

	commands.queue_free()
	harvester.queue_free()
	terrain.free()
	return token


func _test_unload_order(token: int, local_player, enemy_player) -> int:
	var navigation := FakeNavigation.new()
	var terrain := MapLoader.new()
	terrain.navigation_grid = FakeNavigationGrid.new()
	terrain.spice_layer = FakeSpiceLayer.new()
	var pump := CommandPumpScript.new()
	pump.configure_move(navigation, null, terrain)
	var commands := FakeUnitCommandController.new()
	commands.setup(
		null, terrain, navigation, null, null, null, [], pump.turn_scheduler(), Callable(pump, "next_orderable_tick")
	)
	var statuses: Array[String] = []
	commands.status_changed.connect(func(status: String) -> void: statuses.append(status))
	root.add_child(commands)

	var harvester := FakeHarvester.new()
	harvester.name = "Harvester"
	harvester.player = local_player
	harvester.add_to_group("units")
	root.add_child(harvester)
	harvester.entity_id = pump.register(harvester, SimEntityRegistryScript.Kind.UNIT)
	var harvester_collider := Node.new()
	harvester.add_child(harvester_collider)
	commands.raycast_hits.append({"collider": harvester_collider})
	commands.handle_unhandled_input(_mouse_event(MOUSE_BUTTON_LEFT))

	var owned_refinery := FakeBuilding.new()
	owned_refinery.name = "ATRefinery"
	owned_refinery.player = local_player
	owned_refinery.refinery = true
	owned_refinery.add_to_group("buildings")
	root.add_child(owned_refinery)
	owned_refinery.entity_id = pump.register(owned_refinery, SimEntityRegistryScript.Kind.BUILDING)
	var owned_collider := Node.new()
	owned_refinery.add_child(owned_collider)
	commands.raycast_hits.append({"collider": owned_collider})
	commands.raycast_hits.append({"position": Vector3(8.0, 0.0, 9.0)})
	commands.handle_unhandled_input(_mouse_event(MOUSE_BUTTON_RIGHT))
	_expect(commands.raycast_masks.slice(-2) == [2, 1], "an unload click must resolve the layer-two refinery separately from layer-one terrain")
	_expect(
		harvester.unload_commands.is_empty(),
		"the unloading order must not happen before its scheduled tick is pumped"
	)
	pump.pump(commands)
	_expect(harvester.unload_commands.size() == 1, "an owned refinery click must issue the dedicated unloading order")
	_expect(harvester.unload_commands[0]["refinery"] == owned_refinery, "the unloading order must retain the clicked refinery")
	_expect(harvester.unload_commands[0]["spice_layer"] == terrain.spice_layer, "manual unloading must retain the spice layer needed to resume the cycle")
	_expect(navigation.commands.is_empty(), "a valid unloading click must not also become generic movement")
	_expect(statuses.back().begins_with("Unloading at ATRefinery"), "the command status must identify the refinery")

	harvester.defer_navigation_orders = true
	commands.raycast_hits.append({})
	commands.raycast_hits.append({"position": Vector3(12.0, 0.0, 13.0)})
	commands.handle_unhandled_input(_mouse_event(MOUSE_BUTTON_RIGHT))
	_expect(
		harvester.prepared_move_targets.is_empty(),
		"the deferred move must not be prepared before its scheduled tick is pumped"
	)
	pump.pump(commands)
	_expect(harvester.prepared_move_targets.back() == Vector3(12.0, 0.0, 13.0), "navigation must prepare the direct move through the unit API")
	_expect(navigation.commands.is_empty(), "a move deferred until UnloadEnd must not reach navigation immediately")
	harvester.defer_navigation_orders = false

	var enemy_refinery := FakeBuilding.new()
	enemy_refinery.name = "ORRefinery"
	enemy_refinery.player = enemy_player
	enemy_refinery.refinery = true
	enemy_refinery.add_to_group("buildings")
	root.add_child(enemy_refinery)
	var enemy_collider := Node.new()
	enemy_refinery.add_child(enemy_collider)
	commands.raycast_hits.append({"collider": enemy_collider})
	commands.handle_unhandled_input(_mouse_event(MOUSE_BUTTON_RIGHT))
	_expect(harvester.unload_commands.size() == 1, "an enemy refinery must not accept an unloading order")
	_expect(navigation.commands.is_empty(), "an unarmed harvester must not turn an enemy attack click into movement")

	commands.queue_free()
	harvester.queue_free()
	owned_refinery.queue_free()
	enemy_refinery.queue_free()
	terrain.free()
	return token


func _make_unit(unit_name: String, player) -> FakeUnit:
	var unit := FakeUnit.new()
	unit.name = unit_name
	unit.player = player
	unit.add_to_group("units")
	return unit


func _mouse_event(
		button_index: int,
		pressed := true,
		position := Vector2(10.0, 10.0),
		ctrl_pressed := false
	) -> InputEventMouseButton:
	var event := InputEventMouseButton.new()
	event.button_index = button_index
	event.pressed = pressed
	event.position = position
	event.ctrl_pressed = ctrl_pressed
	return event


func _key_event(keycode: Key, pressed: bool) -> InputEventKey:
	var event := InputEventKey.new()
	event.keycode = keycode
	event.pressed = pressed
	return event


func _test_deploy_key_toggles(token: int, local_player) -> int:
	# Deploy is issued through the real command bus, via the same CommandPump
	# every command-issuing case wires in -- see
	# tests/match/support/command_pump.gd and _test_stop_shortcut().
	var deployment := FakeDeploymentController.new()
	var pump := CommandPumpScript.new()
	pump.configure_move(null, deployment)
	var commands := FakeUnitCommandController.new()
	commands.setup(
		null, null, null, null, deployment, null, [], pump.turn_scheduler(), Callable(pump, "next_orderable_tick")
	)
	var statuses: Array[String] = []
	commands.status_changed.connect(func(status: String) -> void: statuses.append(status))
	root.add_child(commands)

	var unit := FakeToggleUnit.new()
	unit.name = "ATKindjal"
	unit.player = local_player
	unit.add_to_group("units")
	root.add_child(unit)
	unit.entity_id = pump.register(unit, SimEntityRegistryScript.Kind.UNIT)
	deployment.deployment_entities.append(unit)
	commands._set_selection([unit])

	_expect(
		commands.handle_unhandled_input(_key_event(KEY_D, true)),
		"D must be handled as a command input"
	)
	_expect(
		deployment.calls.is_empty(),
		"the deploy order must not happen before its scheduled tick is pumped"
	)
	pump.pump(commands)
	_expect(deployment.calls == [unit], "D must issue a deploy command to the selected unit")
	_expect(unit.is_deployed(), "D must deploy a travel-mode unit")
	_expect(statuses.back() == "ATKindjal deployed", "the deploy status must reach the selection label")

	commands.handle_unhandled_input(_key_event(KEY_D, true))
	_expect(
		deployment.calls.size() == 1,
		"the second D press's undeploy order must not happen before its scheduled tick is pumped"
	)
	pump.pump(commands)
	_expect(deployment.calls.size() == 2, "a second D press must issue another deploy command")
	_expect(not unit.is_deployed(), "D must undeploy an already-deployed unit")
	_expect(statuses.back() == "ATKindjal undeployed", "the undeploy status must reach the selection label")

	commands.queue_free()
	unit.queue_free()
	return token


func _test_repeated_click_undeploy(token: int, local_player) -> int:
	# Deploy is issued through the real command bus, via the same CommandPump
	# every command-issuing case wires in -- see
	# tests/match/support/command_pump.gd and _test_stop_shortcut().
	var deployment := FakeDeploymentController.new()
	var pump := CommandPumpScript.new()
	pump.configure_move(null, deployment)
	var commands := FakeUnitCommandController.new()
	commands.setup(
		null, null, null, null, deployment, null, [], pump.turn_scheduler(), Callable(pump, "next_orderable_tick")
	)
	var statuses: Array[String] = []
	commands.status_changed.connect(func(status: String) -> void: statuses.append(status))
	root.add_child(commands)

	var unit := FakeToggleUnit.new()
	unit.name = "ORKobra"
	unit.player = local_player
	unit.add_to_group("units")
	unit.deployed = true
	root.add_child(unit)
	unit.entity_id = pump.register(unit, SimEntityRegistryScript.Kind.UNIT)
	deployment.deployment_entities.append(unit)
	var collider := Node.new()
	unit.add_child(collider)

	commands.raycast_hits.append({"collider": collider})
	commands.handle_unhandled_input(_mouse_event(MOUSE_BUTTON_LEFT))
	_expect(deployment.calls.is_empty(), "the first click must only select the deployed unit")

	commands.raycast_hits.append({"collider": collider})
	commands.handle_unhandled_input(_mouse_event(MOUSE_BUTTON_LEFT))
	_expect(
		deployment.calls.is_empty(),
		"the undeploy order must not happen before its scheduled tick is pumped"
	)
	pump.pump(commands)
	_expect(deployment.calls == [unit], "the repeated click on a deployed unit must request undeploy")
	_expect(not unit.is_deployed(), "the repeated click must undeploy the unit")
	_expect(statuses.back() == "ORKobra undeployed", "the undeploy status must reach the selection label")

	commands.queue_free()
	unit.queue_free()
	return token


func _test_deployed_unit_move_rejected(token: int, local_player) -> int:
	var navigation := FakeNavigation.new()
	var pump := CommandPumpScript.new()
	pump.configure_move(navigation)
	var commands := FakeUnitCommandController.new()
	commands.setup(
		null, null, navigation, null, null, null, [], pump.turn_scheduler(), Callable(pump, "next_orderable_tick")
	)
	var statuses: Array[String] = []
	commands.status_changed.connect(func(status: String) -> void: statuses.append(status))
	root.add_child(commands)

	var unit := FakeToggleUnit.new()
	unit.name = "ORMortar"
	unit.player = local_player
	unit.add_to_group("units")
	unit.deployed = true
	root.add_child(unit)
	unit.entity_id = pump.register(unit, SimEntityRegistryScript.Kind.UNIT)
	commands._set_selection([unit])

	commands.raycast_hits.append({})
	commands.raycast_hits.append({"position": Vector3(12.0, 0.0, 8.0)})
	commands.handle_unhandled_input(_mouse_event(MOUSE_BUTTON_RIGHT))
	_expect(
		statuses.is_empty(),
		"the rejection status must not appear before its scheduled tick is pumped"
	)
	pump.pump(commands)

	_expect(navigation.commands.is_empty(), "a deployed unit must issue no navigation command")
	_expect(unit.move_targets.is_empty(), "a deployed unit must not receive a direct move order")
	_expect(
		statuses.back() == "Unit cannot move while deployed",
		"the rejection status must be generic, not MCV-specific"
	)

	commands.queue_free()
	unit.queue_free()
	return token


func _test_scheduled_kobra_tracking(token: int, _local_player) -> int:
	LegacyRulesFixture.install(root)
	var pump := CommandPumpScript.new()
	pump.install_match_lookup_stub(root)
	var commands := FakeUnitCommandController.new()
	commands.setup(
		null, null, null, null, null, null, [], pump.turn_scheduler(),
		Callable(pump, "next_orderable_tick")
	)
	var statuses: Array[String] = []
	commands.status_changed.connect(func(status: String) -> void: statuses.append(status))
	root.add_child(commands)
	var kobra = UnitScene.instantiate()
	kobra.config_id = &"ORKobra"
	kobra.owner_player_id = 1
	root.add_child(kobra)
	kobra.replace_visual_scene(ORKobraModelScene)
	_expect(kobra.entity_id > 0 and kobra.deploy(),
		"the real Kobra must register before a scheduled order")
	kobra.finish_deployment(true)
	var turret = kobra.combat()._active_turrets()[0]
	turret.idle_scan(0.0)
	var next_scan_cycle: int = turret._idle_scan_next_cycle
	var scan_draws: int = turret._idle_scan_rng.draw_count
	_expect(next_scan_cycle > 0 and scan_draws > 0,
		"the no-order positive control must start a keyed scan interval")
	var emission: Dictionary = turret.peek_emission()
	var forward: Vector3 = emission["direction"]
	forward.y = 0.0
	forward = forward.normalized()
	var near_point: Vector3 = kobra.combat_range_origin() \
		+ forward.rotated(Vector3.UP, deg_to_rad(15.0)) * 2.5
	var enemy := OrderedEnemy.new(near_point, 0.1)
	enemy.name = "NearEnemy"
	enemy.owner_player_id = 2
	root.add_child(enemy)
	enemy.add_to_group(&"units")
	enemy.entity_id = pump.register(enemy, SimEntityRegistryScript.Kind.UNIT)
	_expect(enemy.entity_id > 0 and kobra.can_attack(enemy) \
		and turret.target_range(enemy) == CombatTurretScript.TargetRange.TOO_CLOSE,
		"the registered close target must be attackable but unalignable")
	commands._set_selection([kobra])
	commands.raycast_hits.append({"collider": enemy})
	_expect(commands._command_cursor_at(Vector2.ZERO) == CursorManagerScript.CursorType.ATTACK,
		"the close direct target must show the Attack cursor")
	var shots: Array = []
	kobra.weapon_fired.connect(func(projectiles: Array, _target: Variant, _index: int) -> void:
		shots.append_array(projectiles)
	)
	var order := SimAttackCommandScript.new()
	order.player_id = 1
	order.entity_ids = PackedInt32Array([kobra.entity_id])
	order.target_entity_id = enemy.entity_id
	order.target = near_point
	pump.bus().submit_at(order, pump.next_orderable_tick())
	_expect(not kobra.has_attack_order(),
		"the attack click must not act before its scheduled tick")
	pump.pump(commands)
	_expect(kobra.has_attack_order() and kobra.combat().attack_order_target() == enemy,
		"the scheduled command must retain the live target")
	_expect(not statuses.is_empty() and statuses.back() == "Attacking NearEnemy",
		"the scheduled direct order must publish the target's Attack status")
	var initial_root: Vector3 = kobra.simulation_position()
	for tick in 100:
		kobra.sim_tick()
		kobra.sim_tick_combat()
		kobra._process(0.04)
	_expect(kobra.has_attack_order() and shots.is_empty() and kobra.is_deployed() \
		and kobra.simulation_position().distance_to(initial_root) < 0.0001,
		"the close order must hold without shooting, moving or undeploying")
	_expect(turret._idle_scan_next_cycle == next_scan_cycle \
		and turret._idle_scan_rng.draw_count == scan_draws,
		"the selected direct-order gun must make no idle-scan cycle or draw")
	var current: Vector3 = turret.peek_emission()["direction"]
	var bearing: Vector3 = enemy.combat_aim_position() - turret._aim_origin()
	_expect(absf(rad_to_deg(angle_difference(
		atan2(current.x, current.z), atan2(bearing.x, bearing.z)
	))) <= rad_to_deg(turret._acceptable_yaw()),
		"the selected gun must hold the close target's world bearing")
	enemy.global_position = kobra.combat_range_origin() \
		+ forward.rotated(Vector3.UP, deg_to_rad(15.0)) * 3.2
	for tick in 40:
		kobra.sim_tick()
		kobra.sim_tick_combat()
		if not shots.is_empty():
			break
	_expect(not shots.is_empty(),
		"the tracked Kobra must eventually fire after the target leaves the wedge")
	var far_point: Vector3 = kobra.combat_range_origin() \
		+ forward.rotated(Vector3.UP, deg_to_rad(40.0)) * 1.5
	var replacement := OrderedEnemy.new(far_point, 0.1)
	replacement.name = "FarEnemy"
	replacement.owner_player_id = 2
	root.add_child(replacement)
	replacement.entity_id = pump.register(replacement, SimEntityRegistryScript.Kind.UNIT)
	var replace_order := SimAttackCommandScript.new()
	replace_order.player_id = 1
	replace_order.entity_ids = PackedInt32Array([kobra.entity_id])
	replace_order.target_entity_id = replacement.entity_id
	replace_order.target = far_point
	pump.bus().submit_at(replace_order, pump.next_orderable_tick())
	_expect(kobra.combat().attack_order_target() == enemy,
		"replacement must wait for its scheduled tick")
	pump.pump(commands)
	_expect(kobra.combat().attack_order_target() == replacement \
		and turret.target_range(replacement) == CombatTurretScript.TargetRange.TOO_FAR,
		"replacement must retarget the selected gun onto the far bearing")
	turret.reset_aim()
	kobra.sim_tick()
	kobra.sim_tick_combat()
	_expect(absf(rad_to_deg(turret.current_yaw)) >= 3.15 \
		and absf(rad_to_deg(turret.current_yaw)) <= 3.25,
		"the first far tracking tick must make exactly one 3.2-degree servo step")
	for tick in 100:
		kobra.sim_tick()
		kobra.sim_tick_combat()
	var far_direction: Vector3 = turret.peek_emission()["direction"]
	var far_bearing: Vector3 = replacement.combat_aim_position() - turret._aim_origin()
	_expect(absf(rad_to_deg(angle_difference(
		atan2(far_direction.x, far_direction.z), atan2(far_bearing.x, far_bearing.z)
	))) <= rad_to_deg(turret._acceptable_yaw()) \
		and turret._idle_scan_next_cycle == next_scan_cycle,
		"the far direct order must track world heading without scanning")
	var radial: Vector3 = forward.rotated(Vector3.UP, deg_to_rad(20.0))
	var lateral: Vector3 = radial.rotated(Vector3.UP, PI * 0.5)
	replacement.global_position = kobra.combat_range_origin() + radial * 1.3
	for settle_tick in 100:
		kobra.sim_tick()
		kobra.sim_tick_combat()
	var worst_walk_error := 0.0
	for tick in 300:
		var phase := tick % 40
		var step: float = float(phase if phase <= 20 else 40 - phase)
		replacement.global_position = kobra.combat_range_origin() \
			+ radial * (1.3 + 0.02 * step) + lateral * (0.01 * step)
		kobra.sim_tick()
		kobra.sim_tick_combat()
		var heading: Vector3 = turret.peek_emission()["direction"]
		var toward: Vector3 = replacement.combat_aim_position() - turret._aim_origin()
		worst_walk_error = maxf(worst_walk_error, absf(rad_to_deg(angle_difference(
			atan2(heading.x, heading.z), atan2(toward.x, toward.z)
		))))
	_expect(worst_walk_error <= 2.0,
		"the moving near target must stay within two degrees of its current bearing (%.2f)" \
			% worst_walk_error)
	var stop := SimStopCommandScript.new()
	stop.player_id = 1
	stop.entity_ids = PackedInt32Array([kobra.entity_id])
	pump.bus().submit_at(stop, pump.next_orderable_tick())
	_expect(kobra.has_attack_order(), "S must also wait for its scheduled tick")
	pump.pump(commands)
	_expect(not kobra.has_attack_order(), "S must clear the direct attack order")
	kobra.sim_tick()
	kobra.sim_tick_combat()
	_expect(turret._idle_scan_next_cycle == next_scan_cycle + 1 \
		and turret._idle_scan_rng.draw_count == scan_draws + 1,
		"the first post-S auto tick must start one fresh keyed interval")
	for projectile in shots:
		if is_instance_valid(projectile):
			projectile.free()
	enemy.free()
	replacement.free()
	kobra.free()
	commands.free()
	pump.uninstall_match_lookup_stub()
	return token


func _expect(condition: bool, message: String) -> void:
	_assertions += 1
	if condition:
		return
	_failures += 1
	printerr("FAIL: %s: %s" % [_current_case, message])
