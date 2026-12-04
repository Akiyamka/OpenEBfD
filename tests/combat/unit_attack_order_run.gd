extends "res://tests/support/suite.gd"

const LegacyRulesFixture := preload("res://tests/support/legacy_rules_fixture.gd")
const MatchClockScript := preload("res://scripts/sim/match_clock.gd")
const FrameTickDriverScript := preload("res://scripts/match/frame_tick_driver.gd")
const CombatTurretScript := preload("res://scripts/combat/combat_turret.gd")
const BallisticsScript := preload("res://scripts/combat/ballistics.gd")
const FireRequestScript := preload("res://scripts/combat/fire_request.gd")
const SimTickPumpScript := preload("res://tests/combat/support/sim_tick_pump.gd")
const Doubles := preload("res://tests/combat/support/combat_doubles.gd")
const FriendlyLineOracle := preload("res://tests/combat/support/friendly_line_oracle.gd")
const CombatLineOfFireScript := preload("res://scripts/combat/combat_line_of_fire.gd")
const CombatLineGridScript := preload("res://scripts/sim/combat_line_grid.gd")
const EntityNodeIndexScript := preload("res://scripts/match/entity_node_index.gd")
const SimEntityStateScript := preload("res://scripts/sim/entity_state.gd")
const Assertions := preload("res://tests/combat/support/combat_assertions.gd")
const UnitScript := preload("res://scripts/units/unit.gd")
const UnitScene := preload("res://scenes/units/unit.tscn")
const ATAPCScene := preload("res://scenes/units/atapc.tscn")
const ATOrniScene := preload("res://scenes/units/at_orni.tscn")
const ATAPCModelScene := preload("res://assets/converted/models/AT_APC_H0/AT_APC_H0.scn")
const ATInfantryModelScene := preload("res://assets/converted/models/AT_inf_H0/AT_inf_H0.scn")
const ATMongooseModelScene := preload("res://assets/converted/models/AT_mongoose_H0/AT_mongoose_H0.scn")
const ATMinotaurusModelScene := preload("res://assets/converted/models/AT_minotaurus_H0/AT_minotaurus_H0.scn")
const HKInkVineModelScene := preload("res://assets/converted/models/HK_Inkvine_H0/HK_Inkvine_H0.scn")
const HKBuzzsawModelScene := preload("res://assets/converted/models/HK_buzzsaw_H0/HK_buzzsaw_H0.scn")
const HKFlameModelScene := preload("res://assets/converted/models/HK_flame_H0/HK_flame_H0.scn")
const HKDevastatorModelScene := preload(
	"res://assets/converted/models/HK_devastator_H0/HK_devastator_H0.scn"
)

var _frozen_head_combat: GDScript


class OrderedAirTarget extends Doubles.PhysicsCombatTarget:
	func combat_armour_type() -> StringName:
		return &"Aircraft"

	func combat_is_airborne() -> bool:
		return true


## Stands in for a cliff face or rock shoulder: static geometry on the terrain
## collision layer between a shooter and its target.
class PhysicsCliff extends StaticBody3D:
	func _init(world_position: Vector3, size: Vector3) -> void:
		position = world_position
		collision_layer = 1
		collision_mask = 0
		var collision := CollisionShape3D.new()
		var box := BoxShape3D.new()
		box.size = size
		collision.shape = box
		add_child(collision)


## Small real-Match seam for AO1's Match-only path: it owns the same index and
## store interfaces as Match without running the unrelated command systems.
class FriendlyLineMatch extends Node:
	var index := EntityNodeIndexScript.new()
	var state := SimEntityStateScript.new(index.registry())

	func _ready() -> void:
		add_to_group(&"match_root")

	func current_tick() -> int:
		return 1

	func entity_index():
		return index

	func entity_state():
		return state


class PositionErrorLogger extends Logger:
	var saw_unwritten_position := false

	func _log_error(_function, _file, _line, code, rationale, _editor_notify, _error_type, _script_backtraces) -> void:
		saw_unwritten_position = saw_unwritten_position or ("has no position" in str(code)) or ("has no position" in str(rationale))


class ProxyStartTarget extends Doubles.PhysicsCombatTarget:
	func combat_line_bounds() -> Dictionary:
		return {"radius": 3.0, "min_y": -1.0, "max_y": 1.0}

	func combat_line_entry_distance(from: Vector3, to: Vector3, _stored_position: Vector3) -> float:
		# The away ray exits the proxy without touching the narrow hull; the
		# toward ray reaches it. This is the public start-inside seam Units use.
		return INF if to.z > from.z else from.distance_to(to) * 0.25


class AlliedShooter extends Doubles.PhysicsCombatTarget:
	func is_allied_with(player_id: int) -> bool:
		return player_id == 2


class AirTarget extends Doubles.PhysicsCombatTarget:
	func combat_is_airborne() -> bool:
		return true

## Same collider and layer as Doubles.PhysicsCombatTarget, but exposing the footprint
## hull that identifies a building rather than a unit.
class RejectingAttackNavigation extends RefCounted:
	var destinations: Array[Vector3] = []

	func command_move(units: Array, target: Vector3, _mode: int) -> Array:
		destinations.append(target)
		if destinations.size() <= 2:
			return []
		for unit in units:
			unit.set_navigation_destination(target)
		return [{"unit": units.front(), "position": target}]

	func route_is_unreachable(_unit: Node3D) -> bool:
		return false

	func arrival_tolerance(_unit: Node3D) -> float:
		return 0.2

	func stop(_unit: Node3D) -> void:
		pass


## Mirrors CombatTurret.friendly_blocks_fire()'s exact flown segment for the
## old-ray oracle. Stationary characterization must not compare its result to
## the ideal muzzle-to-aim line when the turret actually fires elsewhere.
func _old_ray_turret_blocks(turret, target_or_position: Variant, shooter: Object) -> bool:
	var emission: Dictionary = turret.peek_emission()
	var origin := Vector3(emission["position"])
	var aim := Vector3(target_or_position) if target_or_position is Vector3 else Vector3.ZERO
	if not (target_or_position is Vector3):
		var target := target_or_position as Object
		if target == null or not target.has_method("combat_aim_position"):
			return false
		aim = target.call("combat_aim_position")
	var flight_target := BallisticsScript.parallel_impact_position(
		origin, aim, Vector3(emission["direction"])
	)
	var ignored: Array = [shooter]
	if target_or_position is Object:
		ignored.append(target_or_position as Object)
	return FriendlyLineOracle.friendly_on_line(
		root.get_world_3d(), origin, flight_target, shooter, ignored
	)


func _initialize() -> void:
	LegacyRulesFixture.install(root)
	await process_frame
	await physics_frame
	_run_case("unit attack orders validate targets, fire, and pursue", _test_unit_attack_order)
	_run_case("ordered side guns use the stored hull root and fixed sector tolerance",
		_test_ordered_side_sector_selection)
	_run_case("ordered side guns leave the other weapon's nearby target intact",
		_test_ordered_secondary_fire)
	_run_case("a close seam order owns the selected gun ahead of nearby acquisition",
		_test_close_seam_selected_target)
	_run_case("ordered leader filters and authored-index ties are deterministic",
		_test_ordered_synthetic_selection)
	_run_case("far dead-ahead orders hold their selected side gun through approach",
		_test_far_dead_ahead_tracking)
	_run_case("a Mongoose side order turns its gun with the hull held",
		_test_mongoose_side_tracking)
	_run_case("Ink Vine repeats fire while its attack order remains active", _test_ink_vine_refire)
	_run_case("attack pursuit backs rejected firing positions toward the unit", _test_rejected_attack_perch)
	_run_case("pursuit enters a stable firing range", _test_far_attack_pursuit)
	await _run_async_case(
		"an obstructed in-range order repositions instead of shooting the obstacle",
		_test_obstructed_attack_order
	)
	await _run_async_case(
		"a squadmate on the muzzle line holds the shot and moves the unit off it",
		_test_friendly_on_the_line_holds_fire
	)
	await _run_async_case(
		"a squadmate arriving mid-clip cancels the shot at the muzzle",
		_test_friendly_arriving_mid_clip_cancels_the_shot
	)
	await _run_async_case(
		"the muzzle gate checks the line the round actually flies",
		_test_friendly_on_the_flown_line_holds_fire
	)
	await _run_async_case(
		"friendly firing lines use simulation convex hulls instead of stale bodies",
		_test_simulation_friendly_line_geometry
	)
	await _run_async_case(
		"friendly firing-line acceptance uses real hulls and static ordering",
		_test_friendly_line_acceptance_cases
	)
	await _run_async_case("proxy-start hull entries retain both directions", _test_proxy_start_entries)
	await _run_async_case("stale body crowds pierce to the static blocker", _test_stale_decoy_pierces)
	await _run_async_case("Match line follows stored normal candidates", _test_match_normal_line_cases)
	_run_case("Match snapshot changes with Match identity", _test_sequential_match_snapshot)
	await _run_async_case("real Unit publishes its Match line profile and carried bit", _test_match_unit_line_publication)
	await _run_async_case("carried cargo keeps its no-Match ray", _test_no_match_carried_line)
	await _run_async_case("Match skips live candidates with no stored position", _test_no_position_candidate_skip)
	_run_case(
		"an intermittently blocked line still reaches the reposition",
		_test_flickering_block_still_repositions
	)
	_run_case("combat line grid returns stable local ids across cells", _test_combat_line_grid)
	_run_case("combat line grid closed rectangles cover rounded lower edges", _test_combat_line_rect)
	_run_case("combat line grid walk terminates and covers boundary strips", _test_combat_line_grid_boundaries)
	_finish("Unit attack order tests")


func _sector_oracle(turret, point: Vector3, origin: Vector3, tolerance: float) -> bool:
	var emission: Dictionary = turret.peek_emission()
	var forward: Vector3 = emission["direction"]
	var to_point := point - origin
	var target_yaw: float = turret.current_yaw + angle_difference(
		atan2(forward.x, forward.z), atan2(to_point.x, to_point.z)
	)
	var allowed: float = turret._clamp_rule_angle(
		target_yaw, turret._yaw_config(), &"minimum_yaw", &"maximum_yaw"
	)
	return absf(angle_difference(target_yaw, allowed)) <= tolerance


func _install_frozen_head_combat(unit) -> RefCounted:
	if _frozen_head_combat == null:
		_frozen_head_combat = GDScript.new()
		_frozen_head_combat.source_code = FileAccess.get_file_as_string(
			"res://tests/combat/support/ap14_head_unit_combat.gd.txt"
		)
		_expect(_frozen_head_combat.reload() == OK,
			"the frozen pre-AP14 combat module must compile as the positive control")
	var baseline = _frozen_head_combat.new()
	baseline.configure(unit)
	return baseline


func _pivot_clamp_error(turret, point: Vector3) -> float:
	var emission: Dictionary = turret.peek_emission()
	var forward: Vector3 = emission["direction"]
	var to_point: Vector3 = point - turret._aim_origin()
	var wanted: float = turret.current_yaw + angle_difference(
		atan2(forward.x, forward.z), atan2(to_point.x, to_point.z)
	)
	var allowed: float = turret._clamp_rule_angle(
		wanted, turret._yaw_config(), &"minimum_yaw", &"maximum_yaw"
	)
	return absf(rad_to_deg(angle_difference(wanted, allowed)))


func _test_ordered_side_sector_selection() -> void:
	for spec in [
		[&"HKBuzzsaw", HKBuzzsawModelScene],
		[&"HKFlame", HKFlameModelScene],
	]:
		var unit = UnitScene.instantiate()
		unit.config_id = spec[0]
		root.add_child(unit)
		unit.replace_visual_scene(spec[1])
		var turrets: Array = unit.combat_turrets.duplicate()
		turrets.sort_custom(func(a, b): return a.weapon_index() < b.weapon_index())
		_expect(turrets.size() == 2, "the side-sector fixture must have two guns")
		var root_position: Vector3 = unit.combat_range_origin()
		_expect(root_position.distance_to(unit.simulation_position()) < 0.00001,
			"the selection oracle must use the stored unit root")
		var expected_offset := 1.0 if spec[0] == &"HKBuzzsaw" else 1.35
		for turret in turrets:
			var pivot: Vector3 = turret._aim_origin() - root_position
			_expect(absf(Vector2(pivot.x, pivot.z).length() - expected_offset) < 0.35,
				"side-gun pivots must have the authored lateral offset")
			_expect(turret.has_independent_yaw(), "both side guns need authored yaw travel")
		var forward: Vector3 = -unit.global_basis.z
		forward.y = 0.0
		forward = forward.normalized()
		for distance in [3.0, 6.0, 12.0, 40.0]:
			var point: Vector3 = root_position + forward * distance
			var chosen := -1
			for turret in turrets:
				if not is_inf(turret.ordered_tracking_yaw(point)) and chosen < 0:
					chosen = turret.weapon_index()
			_expect(chosen == 0, "dead ahead must select authored gun zero")
			if distance == 6.0:
				for turret in turrets:
					_expect(turret.can_target(point),
						"both side guns must accept a ground target type")
					_expect(not _sector_oracle(turret, point, turret._aim_origin(), 0.00001),
						"the old pivot and near-zero tolerance must reject dead ahead")
					_expect(not _sector_oracle(turret, point, turret._aim_origin(), deg_to_rad(1.0)),
						"the old offset-pivot rule must reject both guns at six units")
				_expect(_pivot_clamp_error(turrets[0], point) > 5.0,
					"one-degree selection may still clamp pivot-relative yaw at the authored stop")
		if spec[0] == &"HKBuzzsaw":
			var seam: Vector3 = root_position \
				+ forward.rotated(Vector3.UP, deg_to_rad(0.75)) * 6.0
			_expect(not _sector_oracle(turrets[0], seam, root_position, 0.00001) \
				and not _sector_oracle(turrets[1], seam, root_position, 0.00001),
				"the measured +0.75-degree point must lie in the zero-tolerance seam")
			_expect(not is_inf(turrets[0].ordered_tracking_yaw(seam)),
				"fixed one-degree tolerance must close the Buzzsaw seam")
			var left: Vector3 = root_position \
				+ forward.rotated(Vector3.UP, deg_to_rad(4.0)) * 40.0
			_expect(not _sector_oracle(turrets[0], left, root_position, deg_to_rad(1.0)) \
				and _sector_oracle(turrets[0], left, root_position, deg_to_rad(5.0)) \
				and not is_inf(turrets[1].ordered_tracking_yaw(left)),
				"one degree must select Left where five degrees would select clamped Right")
			var selected_left := -1
			for turret in turrets:
				if selected_left < 0 and not is_inf(turret.ordered_tracking_yaw(left)):
					selected_left = turret.weapon_index()
			_expect(selected_left == 1,
				"production must choose Left at +4 degrees, ahead of the 5-degree Right")
			_expect(_pivot_clamp_error(turrets[1], left) \
				< _pivot_clamp_error(turrets[0], left),
				"the selected Left gun must have less pivot clamp error than Right")
		unit.free()


func _secondary_arm(
		unit_id: StringName, model: PackedScene, ordered_local: Vector3,
		other_local: Vector3, airborne: bool, reversed_array: bool, with_order: bool,
		control_weapon_index := -1, tick_count := 200, head_control := false,
		move_after125 := false, freeze_hull := false
	) -> Dictionary:
	var unit = UnitScene.instantiate()
	unit.config_id = unit_id
	unit.owner_player_id = 1
	root.add_child(unit)
	var baseline = _install_frozen_head_combat(unit) if head_control else null
	unit.replace_visual_scene(model)
	if freeze_hull:
		unit.turn_rate = 0.0
	if reversed_array:
		unit.combat_turrets.reverse()
	var turrets: Array = unit.combat_turrets.duplicate()
	turrets.sort_custom(func(a, b): return a.weapon_index() < b.weapon_index())
	var emission: Dictionary = turrets[0].peek_emission()
	var direction: Vector3 = emission["direction"]
	var basis := Basis(Vector3.UP, atan2(direction.x, direction.z))
	var order_point: Vector3 = unit.simulation_position() + basis * ordered_local
	var other_point: Vector3 = unit.simulation_position() + basis * other_local
	var ordered = OrderedAirTarget.new(order_point) if airborne \
		else Doubles.PhysicsCombatTarget.new(order_point)
	ordered.owner_player_id = 2
	root.add_child(ordered)
	var other := Doubles.PhysicsCombatTarget.new(other_point)
	other.owner_player_id = 2
	root.add_child(other)
	other.add_to_group(&"sim_units")
	var shots: Dictionary = {}
	unit.weapon_fired.connect(func(projectiles: Array, target: Variant, weapon_index: int) -> void:
		var key := "%d:%s" % [weapon_index, "ordered" if target == ordered else \
			"other" if target == other else "unknown"]
		shots[key] = int(shots.get(key, 0)) + 1
		for projectile in projectiles:
			if is_instance_valid(projectile):
				projectile.free()
	)
	var initial_cycle: Dictionary = {}
	var initial_draws: Dictionary = {}
	var initial_range: Dictionary = {}
	var initial_direct: Dictionary = {}
	var initial_sector: Dictionary = {}
	var initial_adjustment: Dictionary = {}
	var initial_other_sector: Dictionary = {}
	var initial_other_range: Dictionary = {}
	for turret in turrets:
		initial_cycle[turret.weapon_index()] = turret._idle_scan_next_cycle
		initial_draws[turret.weapon_index()] = turret._idle_scan_rng.draw_count
		initial_range[turret.weapon_index()] = turret.target_range(ordered)
		initial_direct[turret.weapon_index()] = not turret.requires_hull_turn_for(order_point)
		initial_sector[turret.weapon_index()] = not is_inf(
			turret.ordered_tracking_yaw(order_point))
		initial_adjustment[turret.weapon_index()] = absf(
			turret.hull_yaw_adjustment_for(order_point))
		initial_other_sector[turret.weapon_index()] = not is_inf(
			turret.ordered_tracking_yaw(other_point))
		initial_other_range[turret.weapon_index()] = turret.target_range(other)
	if with_order:
		_expect(baseline.command_attack(ordered) if head_control else unit.command_attack(ordered),
			"the real secondary-fire order must be accepted")
	elif control_weapon_index >= 0:
		unit.combat()._set_weapon_target(control_weapon_index, other)
	var midpoint: Dictionary = {}
	var first_yaw: Dictionary = {}
	for tick in tick_count:
		if move_after125 and tick == 125:
			var toward_order: Vector3 = order_point - unit.simulation_position()
			unit.set_simulation_position(
				unit.simulation_position() + toward_order.normalized() * 8.0
			)
		unit.sim_tick()
		if head_control:
			baseline.advance(0.04)
		else:
			unit.sim_tick_combat()
		unit._process(0.04)
		if tick == 0:
			for turret in turrets:
				first_yaw[turret.weapon_index()] = turret.current_yaw
		if tick == 124:
			var missile_direction: Vector3 = turrets[1].peek_emission()["direction"]
			var to_order: Vector3 = order_point - turrets[1]._aim_origin()
			midpoint = {
				"error": absf(rad_to_deg(angle_difference(
					atan2(missile_direction.x, missile_direction.z),
					atan2(to_order.x, to_order.z)
				))),
				"cycle": turrets[1]._idle_scan_next_cycle - int(initial_cycle[1]),
				"draws": turrets[1]._idle_scan_rng.draw_count - int(initial_draws[1]),
			}
	var states: Dictionary = {}
	for turret in turrets:
		var index: int = turret.weapon_index()
		states[index] = {
			"can": turret.can_target(ordered),
			"range": turret.target_range(ordered),
			"turns": turret.has_independent_yaw(),
			"sector": not is_inf(turret.ordered_tracking_yaw(order_point)),
			"cycle": turret._idle_scan_next_cycle - int(initial_cycle[index]),
			"draws": turret._idle_scan_rng.draw_count - int(initial_draws[index]),
			"yaw": turret.current_yaw,
		}
	var result := {"states": states, "shots": shots.duplicate(),
		"initial_range": initial_range, "initial_direct": initial_direct,
		"initial_sector": initial_sector, "initial_adjustment": initial_adjustment,
		"initial_other_sector": initial_other_sector,
		"initial_other_range": initial_other_range,
		"hull": unit.global_rotation.y, "midpoint": midpoint, "first_yaw": first_yaw}
	ordered.free()
	other.free()
	if head_control:
		baseline.dispose()
	unit.free()
	return result


func _test_ordered_secondary_fire() -> void:
	for layout in [
		[Vector3(-5.0, 0.0, 5.0), Vector3(5.0, 0.0, 5.0), 0, 1],
		[Vector3(5.0, 0.0, 5.0), Vector3(-5.0, 0.0, 5.0), 1, 0],
	]:
		var normal := _secondary_arm(
			&"HKBuzzsaw", HKBuzzsawModelScene, layout[0], layout[1], false, false, true
		)
		var reverse := _secondary_arm(
			&"HKBuzzsaw", HKBuzzsawModelScene, layout[0], layout[1], false, true, true
		)
		var no_order := _secondary_arm(
			&"HKBuzzsaw", HKBuzzsawModelScene, layout[0], layout[1], false, false, false,
			layout[3]
		)
		var leader: int = layout[2]
		var secondary: int = layout[3]
		_expect(bool(normal["states"][leader]["can"]) \
			and bool(normal["states"][secondary]["can"]),
			"both Buzzsaw guns must be type-compatible with the ordered ground target")
		_expect(bool(normal["states"][leader]["sector"]) \
			and not bool(normal["states"][secondary]["sector"]),
			"only the ordered-sector Buzzsaw gun may lead")
		_expect(int(normal["states"][leader]["cycle"]) == 0 \
			and int(normal["states"][leader]["draws"]) == 0,
			"the selected Buzzsaw gun must not idle scan")
		_expect(int(no_order["shots"].get("%d:other" % secondary, 0)) == 5 \
			and int(normal["shots"].get("%d:other" % secondary, 0)) == 5,
			"the other Buzzsaw gun must retain five shots; HEAD-style=%s order=%s" \
				% [no_order["shots"], normal["shots"]])
		_expect(normal == reverse,
			"reversing the turret array must preserve per-weapon pose, shots and scan state")
	var air := _secondary_arm(
		&"HKDevastator", HKDevastatorModelScene,
		Vector3(0.0, 3.0, 12.0), Vector3(2.0, 0.0, 10.0), true, false, true
	)
	var air_control := _secondary_arm(
		&"HKDevastator", HKDevastatorModelScene,
		Vector3(0.0, 3.0, 12.0), Vector3(2.0, 0.0, 10.0), true, false, false, 0
	)
	_expect(not bool(air["states"][0]["can"]) \
		and bool(air["states"][1]["can"]) and bool(air["states"][1]["sector"]),
		"Devastator air order must select turning missile, not ground plasma")
	_expect(int(air["states"][1]["cycle"]) == 0 \
		and int(air["states"][1]["draws"]) == 0,
		"the ordered Devastator missile must not scan")
	_expect(int(air_control["shots"].get("0:other", 0)) == 8 \
		and int(air["shots"].get("0:other", 0)) == 8,
		"fixed plasma must retain eight nearby-ground shots; control=%s order=%s" \
			% [air_control["shots"], air["shots"]])
	var ground := _secondary_arm(
		&"HKDevastator", HKDevastatorModelScene,
		Vector3(17.0, 0.0, 17.0), Vector3(2.0, 0.0, 10.0),
		false, false, true, -1, 200, false, true
	)
	var ground_head := _secondary_arm(
		&"HKDevastator", HKDevastatorModelScene,
		Vector3(17.0, 0.0, 17.0), Vector3(2.0, 0.0, 10.0),
		false, false, true, -1, 200, true, true
	)
	_expect(bool(ground["states"][0]["can"]) and bool(ground["states"][1]["can"]) \
		and not bool(ground["states"][0]["turns"]) \
		and bool(ground["states"][1]["turns"]),
		"both Devastator weapons hit ground, but only the missile turns independently")
	_expect(int(ground["initial_range"][0]) == CombatTurretScript.TargetRange.TOO_FAR \
		and int(ground["initial_range"][1]) == CombatTurretScript.TargetRange.TOO_FAR,
		"the ground order must begin beyond both weapons' reach")
	_expect(bool(ground["states"][1]["sector"]) and ground["midpoint"]["error"] < 3.0,
		"the turning missile must follow a distant ground order by tick 125")
	_expect(int(ground["midpoint"]["cycle"]) == 0 \
		and int(ground["midpoint"]["draws"]) == 0,
		"the selected ground-order missile must not idle scan")
	_expect(float(ground_head["midpoint"]["error"]) > 35.0 \
		and float(ground_head["midpoint"]["error"]) < 50.0 \
		and int(ground_head["midpoint"]["cycle"]) == 2 \
		and int(ground_head["midpoint"]["draws"]) == 3,
		"frozen HEAD missile must be about 41 degrees off with two cycles/three draws")
	_expect(int(ground_head["shots"].get("0:ordered", 0)) == 4 \
		and int(ground["shots"].get("0:ordered", 0)) == 4 \
		and is_equal_approx(float(ground_head["hull"]), float(ground["hull"])),
		"fixed plasma must retain HEAD's nonzero ground shots, target and hull")


func _test_close_seam_selected_target() -> void:
	var seam_x := 6.0 * tan(deg_to_rad(0.75))
	var result := _secondary_arm(
		&"HKBuzzsaw", HKBuzzsawModelScene,
		Vector3(seam_x, 0.0, 6.0), Vector3(-5.0, 0.0, 5.0),
		false, false, true, -1, 200, false, false, true
	)
	_expect(bool(result["initial_sector"][0]) \
		and result["initial_range"][0] == CombatTurretScript.TargetRange.IN_RANGE \
		and not bool(result["initial_direct"][0]) \
		and float(result["initial_adjustment"][1]) \
		< float(result["initial_adjustment"][0]) \
		and bool(result["initial_other_sector"][0]) \
		and result["initial_other_range"][0] == CombatTurretScript.TargetRange.IN_RANGE,
		"close seam must select index zero while index one owns the hull correction: %s" \
		% result)
	_expect(int(result["shots"].get("0:other", 0)) == 0,
		"selected close-seam gun must hold the order ahead of nearby acquisition: %s" \
		% result)


func _synthetic_selection_arm(mode: String, reverse_array: bool) -> Dictionary:
	var unit = UnitScene.instantiate()
	unit.config_id = &"HKBuzzsaw"
	unit.owner_player_id = 1
	root.add_child(unit)
	unit.replace_visual_scene(HKBuzzsawModelScene)
	var turrets: Array = unit.combat_turrets.duplicate()
	turrets.sort_custom(func(a, b): return a.weapon_index() < b.weapon_index())
	_expect(turrets.size() == 2, "synthetic selection needs both real bound side guns")
	for turret in turrets:
		var copies: Array[Resource] = []
		for authored in turret.joint_configs:
			copies.append(authored.duplicate(true))
		turret.joint_configs = copies
		var yaw_config: Resource = turret._yaw_config()
		_expect(yaw_config != null, "synthetic side gun needs an authored yaw servo")
		yaw_config.minimum_yaw = deg_to_rad(-90.0)
		yaw_config.maximum_yaw = deg_to_rad(90.0)
		if mode in ["fixed0", "fixed_only"] and (turret.weapon_index() == 0 \
			or mode == "fixed_only"):
			yaw_config.yaw_speed = 0.0
		if mode in ["sector0", "sector_only"] and (turret.weapon_index() == 0 \
			or mode == "sector_only"):
			yaw_config.maximum_yaw = deg_to_rad(-10.0)
		if mode == "type0" and turret.weapon_index() == 0:
			turret.bullet_config = turret.bullet_config.duplicate(true)
			turret.bullet_config.anti_ground = false
			turret._definition_bullet = null
	if reverse_array:
		unit.combat_turrets.reverse()
		var model_root: Node = unit.visual_root.get_child(0)
		var children: Array[Node] = model_root.get_children()
		for child in children:
			model_root.move_child(child, 0)
	var facing: Vector3 = turrets[0].peek_emission()["direction"]
	facing.y = 0.0
	var order_point: Vector3 = unit.simulation_position() \
		+ facing.normalized().rotated(Vector3.UP, deg_to_rad(20.0)) * 40.0
	var ordered := Doubles.PhysicsCombatTarget.new(order_point)
	ordered.owner_player_id = 2
	root.add_child(ordered)
	var initial: Dictionary = {}
	for turret in turrets:
		var index: int = turret.weapon_index()
		initial[index] = {
			"emission": turret.peek_emission()["position"] - unit.simulation_position(),
			"type": turret.can_target(ordered),
			"turns": turret.has_independent_yaw(),
			"sector": not is_inf(turret.ordered_tracking_yaw(order_point)),
			"range": turret.target_range(ordered),
		}
	_expect(unit.command_attack(ordered), "synthetic direct order must be accepted")
	unit.sim_tick_combat()
	var state: Dictionary = {}
	for turret in turrets:
		state[turret.weapon_index()] = {
			"yaw": turret.current_yaw,
			"cycle": turret._idle_scan_next_cycle,
			"draws": turret._idle_scan_rng.draw_count,
		}
	var result := {"initial": initial, "state": state, "order": unit.has_attack_order()}
	ordered.free()
	unit.free()
	return result


func _test_ordered_synthetic_selection() -> void:
	for mode in ["overlap", "type0", "fixed0", "sector0", "fixed_only", "sector_only"]:
		var normal := _synthetic_selection_arm(mode, false)
		var reverse := _synthetic_selection_arm(mode, true)
		_expect(normal == reverse,
			"reversing array and bound model children must preserve per-gun state in %s" % mode)
		_expect(bool(normal["order"]), "a synthetic no-leader arm must retain its order")
		var first: Dictionary = normal["initial"][0]
		var second: Dictionary = normal["initial"][1]
		_expect(first["range"] != CombatTurretScript.TargetRange.IN_RANGE \
			and second["range"] != CombatTurretScript.TargetRange.IN_RANGE,
			"synthetic selection must use the unfireable direct-order route")
		if mode == "overlap":
			_expect(bool(first["type"]) and bool(second["type"]) \
				and bool(first["turns"]) and bool(second["turns"]) \
				and bool(first["sector"]) and bool(second["sector"]),
				"both overlapping guns must independently qualify")
		if mode == "type0":
			_expect(not bool(first["type"]) and bool(second["type"]),
				"index zero must be type-incompatible while index one stays compatible")
		if mode == "fixed0":
			_expect(not bool(first["turns"]) and bool(second["turns"]),
				"index zero must be fixed while index one has an authored servo")
		if mode == "sector0":
			_expect(not bool(first["sector"]) and bool(second["sector"]),
				"index zero must miss the ordered sector")
		var selected := 0 if mode == "overlap" else -1 \
			if mode in ["fixed_only", "sector_only"] else 1
		for index in [0, 1]:
			var state: Dictionary = normal["state"][index]
			_expect(absf(float(state["yaw"])) > 0.001 if index == selected \
				else int(state["cycle"]) == 1 if bool(normal["initial"][index]["turns"]) \
				else is_zero_approx(float(state["yaw"])),
				"only the selected authored gun may take the ordered yaw in %s" % mode)


func _far_dead_ahead_arm(unit_id: StringName, model: PackedScene,
		render_frames: int, with_order: bool, head_control := false) -> Dictionary:
	var unit = UnitScene.instantiate()
	unit.config_id = unit_id
	unit.owner_player_id = 1
	root.add_child(unit)
	var baseline = _install_frozen_head_combat(unit) if head_control else null
	unit.replace_visual_scene(model)
	var turrets: Array = unit.combat_turrets.duplicate()
	turrets.sort_custom(func(a, b): return a.weapon_index() < b.weapon_index())
	var forward: Vector3 = turrets[0].peek_emission()["direction"]
	forward.y = 0.0
	var point: Vector3 = unit.simulation_position() + forward.normalized() * 40.0
	var target := Doubles.PhysicsCombatTarget.new(point)
	target.owner_player_id = 2
	root.add_child(target)
	unit.weapon_fired.connect(func(projectiles: Array, _target: Variant,
			_weapon_index: int) -> void:
		for projectile in projectiles:
			if is_instance_valid(projectile):
				projectile.free()
	)
	_expect(unit.combat_range_origin().distance_to(unit.simulation_position()) < 0.00001,
		"the far selection root must be the stored hull position")
	_expect(turrets[0].target_range(target) == CombatTurretScript.TargetRange.TOO_FAR,
		"the far side-gun arm must begin beyond weapon range")
	if with_order:
		_expect(baseline.command_attack(target) if head_control else unit.command_attack(target),
			"the far side-gun direct order must be accepted")
	var initial_cycle: int = turrets[0]._idle_scan_next_cycle
	var initial_draws: int = turrets[0]._idle_scan_rng.draw_count
	var far_ticks := 0
	var leader_ticks := 0
	var old_pivot_leader_ticks := 0
	var max_error := 0.0
	for tick in 250:
		unit.sim_tick()
		if head_control:
			baseline.advance(0.04)
		else:
			unit.sim_tick_combat()
		for frame in render_frames:
			unit._process(0.04 / float(render_frames))
		if with_order:
			var chosen := -1
			for turret in turrets:
				if chosen < 0 and not is_inf(turret.ordered_tracking_yaw(point)):
					chosen = turret.weapon_index()
				if _sector_oracle(turret, point, turret._aim_origin(), 0.00001):
					old_pivot_leader_ticks += 1
			if chosen == 0:
				leader_ticks += 1
			if turrets[0].target_range(target) == CombatTurretScript.TargetRange.TOO_FAR:
				far_ticks += 1
				var direction: Vector3 = turrets[0].peek_emission()["direction"]
				var bearing: Vector3 = point - unit.combat_range_origin()
				max_error = maxf(max_error, absf(rad_to_deg(angle_difference(
					atan2(direction.x, direction.z), atan2(bearing.x, bearing.z)
				))))
	var states: Dictionary = {}
	for turret in turrets:
		states[turret.weapon_index()] = {
			"yaw": turret.current_yaw,
			"cycle": turret._idle_scan_next_cycle,
			"draws": turret._idle_scan_rng.draw_count,
		}
	var result := {"far": far_ticks, "leaders": leader_ticks,
		"old_pivot_leaders": old_pivot_leader_ticks, "error": max_error,
		"cycle": turrets[0]._idle_scan_next_cycle - initial_cycle,
		"draws": turrets[0]._idle_scan_rng.draw_count - initial_draws,
		"states": states}
	target.free()
	if head_control:
		baseline.dispose()
	unit.free()
	return result


func _test_far_dead_ahead_tracking() -> void:
	for spec in [[&"HKBuzzsaw", HKBuzzsawModelScene], [&"HKFlame", HKFlameModelScene]]:
		var one := _far_dead_ahead_arm(spec[0], spec[1], 1, true)
		var three := _far_dead_ahead_arm(spec[0], spec[1], 3, true)
		var scan := _far_dead_ahead_arm(spec[0], spec[1], 1, false)
		var head := _far_dead_ahead_arm(spec[0], spec[1], 1, true, true)
		_expect(int(one["far"]) > 0 and int(one["leaders"]) == 250 \
			and int(one["old_pivot_leaders"]) == 0,
			"the stored-root side gun must lead on all 250 approach ticks")
		_expect(int(one["cycle"]) == 0 and int(one["draws"]) == 0,
			"the far direct-order leader must never make an idle-scan draw")
		_expect(int(scan["cycle"]) > 0 and int(scan["draws"]) > 0,
			"the same gun must draw in automatic search mode")
		var expected_head_cycles := 1 if spec[0] == &"HKBuzzsaw" else 2
		var expected_head_draws := 1 if spec[0] == &"HKBuzzsaw" else 3
		_expect(int(head["cycle"]) == expected_head_cycles \
			and int(head["draws"]) == expected_head_draws,
			"frozen HEAD must make its measured far-order scan cycles and draws")
		_expect(head["states"][1] == one["states"][1],
			"the nonselected side gun must retain HEAD's pose and scan audit")
		_expect(one == three,
			"one and three render frames per tick must preserve each gun's tick state")
		if spec[0] == &"HKBuzzsaw":
			_expect(float(one["error"]) <= 4.7,
				"Buzzsaw world heading must track on TOO_FAR approach ticks")


func _mongoose_side_arm(with_order: bool, head_control := false) -> Dictionary:
	var unit = UnitScene.instantiate()
	unit.config_id = &"ATMongoose"
	unit.owner_player_id = 1
	root.add_child(unit)
	var baseline = _install_frozen_head_combat(unit) if head_control else null
	unit.replace_visual_scene(ATMongooseModelScene)
	unit.turn_rate = 0.0
	unit.sync_active_turret_weapons()
	var turret = unit.combat_turrets[0]
	_expect(turret.has_independent_yaw(), "the Mongoose needs its real independent gun")
	var forward: Vector3 = turret.peek_emission()["direction"]
	forward.y = 0.0
	var point: Vector3 = unit.simulation_position() \
		+ forward.normalized().rotated(Vector3.UP, deg_to_rad(60.0)) * 25.0
	var target := Doubles.PhysicsCombatTarget.new(point)
	target.owner_player_id = 2
	root.add_child(target)
	_expect(turret.target_range(target) == CombatTurretScript.TargetRange.TOO_FAR,
		"the Mongoose side target must begin beyond gun range")
	var initial_hull: float = unit.global_rotation.y
	if with_order:
		_expect(baseline.command_attack(target) if head_control else unit.command_attack(target),
			"the Mongoose must accept the side order")
	var snapshots: Dictionary = {}
	for tick in 100:
		unit.sim_tick()
		if head_control:
			baseline.advance(0.04)
		else:
			unit.sim_tick_combat()
		unit._process(0.04)
		if tick in [74, 99]:
			var direction: Vector3 = turret.peek_emission()["direction"]
			var bearing: Vector3 = point - turret._aim_origin()
			snapshots[tick + 1] = {
				"error": absf(rad_to_deg(angle_difference(
					atan2(direction.x, direction.z), atan2(bearing.x, bearing.z)
				))),
				"hull": unit.global_rotation.y,
				"cycle": turret._idle_scan_next_cycle,
				"draws": turret._idle_scan_rng.draw_count,
			}
	var result := {"initial_hull": initial_hull, "snapshots": snapshots}
	target.free()
	if head_control:
		baseline.dispose()
	unit.free()
	return result


func _test_mongoose_side_tracking() -> void:
	var ordered := _mongoose_side_arm(true)
	var scan := _mongoose_side_arm(false)
	var head := _mongoose_side_arm(true, true)
	for tick in [75, 100]:
		var tracked: Dictionary = ordered["snapshots"][tick]
		var idle: Dictionary = scan["snapshots"][tick]
		_expect(absf(angle_difference(float(tracked["hull"]),
			float(ordered["initial_hull"]))) < 0.00001,
			"the Mongoose hull must stay fixed with zero local turn rate")
		_expect(float(tracked["error"]) < 5.0 and float(idle["error"]) > 30.0,
			"the ordered gun must approach +60 degrees by tick %d; auto-search must differ" % tick)
		_expect(float(head["snapshots"][tick]["error"]) > \
			(55.0 if tick == 75 else 50.0),
			"frozen HEAD must remain well off the side order at tick %d" % tick)
		_expect(int(tracked["cycle"]) == 0 and int(tracked["draws"]) == 0,
			"the selected Mongoose gun must not start an idle interval")
	_expect(int(scan["snapshots"][100]["draws"]) > 0,
		"the same Mongoose gun must draw while automatically searching")


func _test_combat_line_grid() -> void:
	var grid = CombatLineGridScript.new()
	# Insert in reverse stable-id order: query ordering must not depend on it.
	grid.insert(42, Vector3(14.0, 0.0, 14.0), 0.5)
	grid.insert(7, Vector3(2.0, 0.0, 2.0), 0.5)
	grid.insert(11, Vector3(-2.0, 0.0, -2.0), 4.58)
	_expect(grid.query_segment(Vector3(0.1, 0.0, 0.1), Vector3(16.0, 0.0, 16.0)) == PackedInt32Array([7, 11, 42]), "the long diagonal must return far and near ids ascending")
	_expect(grid.query_segment(Vector3(-8.0, 0.0, -8.0), Vector3.ZERO).has(11), "a Minotaurus-scale radius must reach an adjacent negative cell")
	var corner = CombatLineGridScript.new()
	corner.insert(9, Vector3(4.1, 0.0, -0.1), 0.2)
	_expect(corner.query_segment(Vector3.ZERO, Vector3(8.0, 0.0, 8.0)).has(9), "corner supercover must include side cells")
	var exact_tie = CombatLineGridScript.new()
	exact_tie.insert(12, Vector3(4.1, 0.0, 0.1), 0.0)
	_expect(exact_tie.query_segment(Vector3.ZERO, Vector3(8.0, 0.0, 8.0)).has(12), "an exact cell-corner crossing must include its side cell")
	var reversed = CombatLineGridScript.new()
	reversed.insert(9, Vector3(1.0, 0.0, 1.0), 0.1)
	reversed.insert(3, Vector3(1.5, 0.0, 1.5), 0.1)
	_expect(reversed.query_segment(Vector3.ZERO, Vector3(3.0, 0.0, 3.0)) == PackedInt32Array([3, 9]), "reversed insertion must still return ascending ids")
	var multi_cell = CombatLineGridScript.new()
	multi_cell.insert(17, Vector3(4.0, 0.0, 4.0), 4.58)
	_expect(multi_cell.query_segment(Vector3.ZERO, Vector3(8.0, 0.0, 8.0)) == PackedInt32Array([17]), "a large-radius candidate must appear only once")
	# AO1's vertical branch has no horizontal quadratic.  Keep both arms here so
	# a future refactor cannot silently turn a finite cylinder into a column.
	_expect(
		is_finite(CombatLineOfFireScript._cylinder_entry_distance(
			Vector3(0.0, -2.0, 0.0), Vector3(0.0, 2.0, 0.0), Vector3.ZERO, 1.0, -1.0, 1.0
		)),
		"a vertical segment through a finite cylinder must enter it"
	)
	_expect(
		is_inf(CombatLineOfFireScript._cylinder_entry_distance(
			Vector3(3.0, -2.0, 0.0), Vector3(3.0, 2.0, 0.0), Vector3.ZERO, 1.0, -1.0, 1.0
		)),
		"a vertical segment outside a finite cylinder must remain clear"
	)


func _test_combat_line_rect() -> void:
	var grid = CombatLineGridScript.new()
	grid.insert(30, Vector3(4.0, 0.0, 4.0), 5.0)
	grid.insert(7, Vector3(-0.1, 0.0, -0.1), 0.1)
	grid.insert(19, Vector3(8.1, 0.0, 8.1), 0.1)
	_expect(grid.query_rect(Vector2.ZERO, Vector2(8.0, 8.0)) == PackedInt32Array([7, 19, 30]), "closed upper and lower edges, negative cells, dedup and ascending ids")
	var rounded_x = CombatLineGridScript.new()
	var true_min := 4.0 - 1e-7
	var packed_x := Vector2(true_min, 0.0)
	rounded_x.insert(5, Vector3(3.99999976, 0.0, 1.0), 1.8e-7)
	_expect(packed_x.x == 4.0 and rounded_x.query_rect(packed_x, Vector2(6.0, 2.0)).has(5), "rounded X lower bound visits cell below grid line")
	var rounded_z = CombatLineGridScript.new()
	var packed_z := Vector2(0.0, true_min)
	rounded_z.insert(6, Vector3(1.0, 0.0, 3.99999976), 1.8e-7)
	_expect(packed_z.y == 4.0 and rounded_z.query_rect(packed_z, Vector2(2.0, 6.0)).has(6), "rounded Z lower bound visits cell below grid line")
	var false_positive = CombatLineGridScript.new()
	false_positive.insert(9, Vector3(3.9, 0.0, 3.9), 0.0)
	_expect(false_positive.query_rect(Vector2.ZERO, Vector2(2.0, 2.0)).has(9), "same-cell broadphase retains a precise-geometry false positive")


func _test_combat_line_grid_boundaries() -> void:
	var cases: Array = [
		[Vector3(1, 0, 1), Vector3(7.99999, 0, 8.00001)],
		[Vector3(-0.000000001, 0, -0.000000001), Vector3(0.000000001, 0, 0.000000001)],
		[Vector3(1, 0, 1), Vector3(7.99999, 0, 7.99999)],
		[Vector3(1, 0, 1), Vector3(8.00001, 0, 8.00001)],
		[Vector3(1, 0, 1), Vector3(8, 0, 8)],
		[Vector3(1, 0, 1), Vector3(7.99999, 0, 8)],
		[Vector3(1, 0, 1), Vector3(8, 0, 7.99999)],
		[Vector3(1, 0, 1), Vector3(8, 0, 8.00001)],
		[Vector3(1, 0, 1), Vector3(8.00001, 0, 8)],
		[Vector3(1, 0, 1), Vector3(1, 0, 1)],
		[Vector3(4, 0, 4), Vector3(4, 0, 4)],
		[Vector3(4, 0, -8), Vector3(4, 0, 8)],
		[Vector3(-8, 0, 4), Vector3(8, 0, 4)],
		[Vector3(1, 0, 1), Vector3(9, 0, 1)],
		[Vector3(1, 0, 1), Vector3(1, 0, 9)],
	]
	for x_sign in [-1.0, 1.0]:
		for z_sign in [-1.0, 1.0]:
			cases.append([
				Vector3(x_sign, 0, z_sign),
				Vector3(x_sign * 7.99999, 0, z_sign * 8.00001),
			])
	for case_index in cases.size():
		_expect_grid_matches_reference(cases[case_index][0], cases[case_index][1], "boundary %d" % case_index)
	var random := RandomNumberGenerator.new()
	random.seed = 20001023
	var jitter := [-0.00001, 0.0, 0.00001]
	for sample in 2000:
		var from := Vector3(
			float(random.randi_range(-4, 4)) * 4.0 + jitter[random.randi_range(0, 2)], 0,
			float(random.randi_range(-4, 4)) * 4.0 + jitter[random.randi_range(0, 2)]
		)
		var to := Vector3(
			float(random.randi_range(-4, 4)) * 4.0 + jitter[random.randi_range(0, 2)], 0,
			float(random.randi_range(-4, 4)) * 4.0 + jitter[random.randi_range(0, 2)]
		)
		_expect_grid_matches_reference(from, to, "seeded segment %d" % sample)


func _expect_grid_matches_reference(from: Vector3, to: Vector3, label: String) -> void:
	var grid = CombatLineGridScript.new()
	var expected := PackedInt32Array()
	var min_x := floori(minf(from.x, to.x) / 4.0) - 1
	var max_x := floori(maxf(from.x, to.x) / 4.0) + 1
	var min_z := floori(minf(from.z, to.z) / 4.0) - 1
	var max_z := floori(maxf(from.z, to.z) / 4.0) + 1
	for cell_x in range(min_x, max_x + 1):
		for cell_z in range(min_z, max_z + 1):
			var id := (cell_x + 6) * 100 + cell_z + 7
			grid.insert(id, Vector3((float(cell_x) + 0.5) * 4.0, 0, (float(cell_z) + 0.5) * 4.0), 0)
			if _segment_touches_closed_cell(from, to, cell_x, cell_z):
				expected.append(id)
	expected.sort()
	var actual: PackedInt32Array = grid.query_segment(from, to)
	_expect(grid.step_cap_hits() == 0, "%s: grid step cap must not be reached" % label)
	for id in expected:
		_expect(actual.has(id), "%s (%s -> %s): missed touched cell id %d; got %s" % [label, from, to, id, actual])


func _segment_touches_closed_cell(from: Vector3, to: Vector3, cell_x: int, cell_z: int) -> bool:
	var low := Vector2(float(cell_x) * 4.0, float(cell_z) * 4.0)
	var high := low + Vector2(4.0, 4.0)
	var start := Vector2(from.x, from.z)
	var delta := Vector2(to.x - from.x, to.z - from.z)
	var enter := 0.0
	var leave := 1.0
	for axis in 2:
		var value := start[axis]
		var direction := delta[axis]
		if direction == 0.0:
			if value < low[axis] or value > high[axis]:
				return false
			continue
		var first := (low[axis] - value) / direction
		var last := (high[axis] - value) / direction
		enter = maxf(enter, minf(first, last))
		leave = minf(leave, maxf(first, last))
	return enter <= leave

func _test_unit_attack_order() -> void:
	var unit = UnitScene.instantiate()
	unit.config_id = &"ATAPC"
	root.add_child(unit)
	unit.replace_visual_scene(ATAPCModelScene)
	var emission: Dictionary = unit.turret_emission_points()[0]
	var direction: Vector3 = emission["direction"]
	var target := Doubles.FakeCombatTarget.new(&"None")
	target.position = Vector3(emission["position"]) + direction * 5.0
	var aircraft := Doubles.FakeCombatTarget.new(&"Aircraft", true)
	aircraft.position = target.position
	_expect(unit.can_attack(target), "an armed APC must accept a compatible ground target")
	_expect(not unit.can_attack(aircraft), "the APC must reject a target its bullet cannot hit")
	_expect(not unit.command_attack(aircraft), "an incompatible target must not create an attack order")
	_expect(
		unit.combat_turrets[0].target_range(target) == CombatTurretScript.TargetRange.IN_RANGE,
		"the compatible target must start inside the APC weapon range"
	)

	var fired_batches: Array = []
	unit.weapon_fired.connect(func(projectiles: Array, fired_target: Variant, weapon_index: int) -> void:
		fired_batches.append({
			"projectiles": projectiles,
			"target": fired_target,
			"weapon_index": weapon_index,
		})
	)
	_expect(unit.command_attack(target), "a compatible target must create an attack order")
	_expect(unit.has_attack_order() and unit.attack_order_target() == target, "the live target must remain attached to the order")
	for frame in 240:
		unit._process(1.0 / 60.0)
		# Unit._process() no longer advances target acquisition, attack
		# orders or fire sequences -- B3c moved that onto
		# Unit.sim_tick_combat(), Match's second pass over the "units" group.
		# No Match here, so drive it by hand.
		unit.sim_tick_combat()
		if not fired_batches.is_empty():
			break
	_expect(fired_batches.size() == 1, "an aimed in-range order must fire the compatible weapon")
	if not fired_batches.is_empty():
		_expect(fired_batches[0]["target"] == target, "the fired batch must retain the ordered target")
		_expect(fired_batches[0]["weapon_index"] == 0, "the primary APC weapon must execute the order")

	unit.cancel_attack_order()
	var far_ground := Vector3(emission["position"]) + direction * 30.0
	_expect(unit.command_attack(far_ground), "attack-ground validity must not depend on current range")
	# Attack pursuit is simulation state advanced by Unit.sim_tick_combat()
	# (B3c), not by _process() -- one tick is enough to prove partial
	# progress toward the far perch.
	unit.sim_tick_combat()
	var original_distance := Vector2(
		far_ground.x - unit.global_position.x,
		far_ground.z - unit.global_position.z
	).length()
	var pursuit_distance := Vector2(
		far_ground.x - unit.target_position.x,
		far_ground.z - unit.target_position.z
	).length()
	_expect(
		pursuit_distance > 0.0 and pursuit_distance < original_distance,
		"an out-of-range attack order must pursue a firing position before its target"
	)
	unit.move_to(unit.global_position + Vector3.RIGHT)
	_expect(not unit.has_attack_order(), "a later ordinary movement order must cancel attack")

	var mongoose = UnitScene.instantiate()
	mongoose.config_id = &"ATMongoose"
	root.add_child(mongoose)
	mongoose.replace_visual_scene(ATMongooseModelScene)
	var mongoose_emission: Dictionary = mongoose.turret_emission_points()[0]
	var mongoose_forward: Vector3 = Vector3(mongoose_emission["direction"])
	mongoose_forward.y = 0.0
	var mongoose_side := mongoose_forward.normalized().rotated(Vector3.UP, PI * 0.5)
	unit.global_position = mongoose.global_position + mongoose_side * 25.0
	_expect(
		unit.combat_aim_position().y > unit.global_position.y,
		"a real unit target must expose an aim point inside its body rather than at ground level"
	)
	var mongoose_fired: Array = []
	mongoose.weapon_fired.connect(func(projectiles: Array, _target: Variant, _weapon_index: int) -> void:
		mongoose_fired.append_array(projectiles)
	)
	_expect(mongoose.command_attack(unit), "a Mongoose must accept a real allied ground unit as a forced target")
	_expect(
		mongoose.combat_turrets[0].target_range(unit) == CombatTurretScript.TargetRange.TOO_FAR,
		"the real-unit regression must begin outside the Mongoose weapon range"
	)
	var mongoose_pump := SimTickPumpScript.new()
	for frame in 240:
		mongoose_pump.advance(mongoose, 1.0 / 60.0)
		if not mongoose_fired.is_empty():
			break
	_expect(
		not mongoose_fired.is_empty(),
		"a pursuing Mongoose must stop at range and fire its yaw-only turret at a real unit"
	)
	var mongoose_player := mongoose.get_node("VisualRoot").find_child(
		"AnimationPlayer", true, false
	) as AnimationPlayer
	var mongoose_fire_overlay := mongoose.combat()._fire_overlay.player_for(0) \
		as AnimationPlayer
	_expect(
		mongoose_player != null
		and mongoose_fire_overlay != null
		and mongoose_fire_overlay.current_animation == &"Fire_0",
		"the Mongoose shot must occur inside its turret-local Fire_0 overlay"
	)
	# begin_reload() and this weapon's first shot event now both land inside
	# the same simulation tick (Mongoose's Fire_0 shot event is authored
	# within its first baked frame, and B3c moved fire-sequence progression
	# onto the tick, which advances the clip by exactly one baked frame per
	# tick -- see FIRE_ANIMATION_SPEED_SCALE), so reload_ticks_remaining reads
	# a freshly-set 30.0 at the exact instant of the shot, before
	# CombatTurret.advance_tick() gets another chance to decrement it. That is
	# not "reload deferred" (see the un-concurrent ATInfantry case below, where
	# reload stays at exactly 0.0 through the whole clip instead) -- it is
	# simply that no tick has elapsed yet since the countdown began this same
	# tick. One more simulation tick, still well inside the clip, is enough to
	# observe the countdown actually running.
	mongoose.sim_tick()
	_expect(
		mongoose.combat_turrets[0].reload_ticks_remaining > 0.0
		and mongoose.combat_turrets[0].reload_ticks_remaining < 30.0,
		"Mongoose ReloadCount must advance alongside Fire_0"
	)
	var mongoose_refire_elapsed := 0.0
	for frame in 60:
		mongoose_pump.advance(mongoose, 1.0 / 60.0)
		mongoose_refire_elapsed += 1.0 / 60.0
	_expect(
		mongoose_fired.size() == 1,
		"the Mongoose must not fire again while its first Fire_0 animation is active"
	)
	for frame in 60:
		mongoose_pump.advance(mongoose, 1.0 / 60.0)
		mongoose_refire_elapsed += 1.0 / 60.0
		if mongoose_fired.size() >= 2:
			break
	_expect(
		mongoose_fired.size() == 2
		and absf(mongoose_refire_elapsed - 30.0 / UnitScript.RULE_COMBAT_TICKS_PER_SECOND) \
			<= 1.0 / 30.0,
		"Mongoose shots must be separated by ReloadCount, not Fire_0 plus ReloadCount"
	)

	var infantry = UnitScene.instantiate()
	infantry.config_id = &"ATInfantry"
	root.add_child(infantry)
	infantry.replace_visual_scene(ATInfantryModelScene)
	var infantry_emission: Dictionary = infantry.turret_emission_points()[0]
	var infantry_forward: Vector3 = Vector3(infantry_emission["direction"])
	var infantry_target: Vector3 = Vector3(infantry_emission["position"]) \
		+ infantry_forward.normalized() * 5.0
	var infantry_fired: Array = []
	infantry.weapon_fired.connect(func(projectiles: Array, _target: Variant, _weapon_index: int) -> void:
		infantry_fired.append_array(projectiles)
	)
	_expect(
		infantry.command_attack(infantry_target),
		"Atreides Infantry must accept an in-range ground target"
	)
	var infantry_pump := SimTickPumpScript.new()
	for frame in 240:
		infantry_pump.advance(infantry, 1.0 / 60.0)
		if not infantry_fired.is_empty():
			break
	_expect(not infantry_fired.is_empty(), "Atreides Infantry must emit its authored shot")
	_expect(
		infantry.combat_turrets[0].has_authored_fire_fx(),
		"Fire_0 must start its casing timeline even with an embedded muzzle flash"
	)
	_expect(
		is_zero_approx(infantry.combat_turrets[0].reload_ticks_remaining),
		"infantry ReloadCount must remain deferred during its full-body Fire_0 action"
	)
	var infantry_refire_elapsed := 0.0
	for frame in 240:
		infantry_pump.advance(infantry, 1.0 / 60.0)
		infantry_refire_elapsed += 1.0 / 60.0
		if not infantry._fire_sequence_active:
			break
	_expect(
		is_equal_approx(infantry.combat_turrets[0].reload_ticks_remaining, 30.0),
		"infantry ReloadCount must begin after its full-body Fire_0 action"
	)
	for frame in 120:
		infantry_pump.advance(infantry, 1.0 / 60.0)
		infantry_refire_elapsed += 1.0 / 60.0
		if infantry_fired.size() >= 2:
			break
	# infantry_refire_elapsed is measured by counting rendered frames
	# (1/60s each) across two loops, each of which breaks the instant it
	# observes a state change (clip finished, second shot fired) -- but B3c
	# moved both the clip's own progress and the reload countdown onto the
	# 25 Hz simulation tick, so each of those two state changes can now only
	# actually happen on a tick boundary (0.04s apart) rather than smoothly
	# within whichever 1/60s frame used to observe it continuously. The old
	# tolerance (1/30s, about three quarters of one tick) covered one
	# frame-granularity observation; two tick-granularity transitions are
	# summed here, so the bound is two ticks now, not one frame -- measured at
	# 0.05s against the old 0.0333s bound.
	_expect(
		infantry_fired.size() == 2
		and absf(
			infantry_refire_elapsed
			- (45.0 + 30.0) / UnitScript.RULE_COMBAT_TICKS_PER_SECOND
		) <= 2.0 * MatchClockScript.SECONDS_PER_TICK,
		"Atreides Infantry shots must combine its 45-frame action and 30-tick reload"
	)

	var minotaurus = UnitScene.instantiate()
	minotaurus.config_id = &"ATMinotaurus"
	root.add_child(minotaurus)
	minotaurus.replace_visual_scene(ATMinotaurusModelScene)
	var minotaurus_emission: Dictionary = minotaurus.turret_emission_points()[0]
	var minotaurus_forward: Vector3 = Vector3(minotaurus_emission["direction"])
	minotaurus_forward.y = 0.0
	unit.global_position = minotaurus.global_position \
		+ minotaurus_forward.normalized().rotated(Vector3.UP, deg_to_rad(30.0)) * 10.0
	var minotaurus_fired: Array = []
	var minotaurus_fire_animations: Array[StringName] = []
	var minotaurus_player := minotaurus.get_node("VisualRoot").find_child(
		"AnimationPlayer", true, false
	) as AnimationPlayer
	minotaurus.weapon_fired.connect(func(projectiles: Array, _target: Variant, _weapon_index: int) -> void:
		minotaurus_fired.append_array(projectiles)
		minotaurus_fire_animations.append(minotaurus_player.current_animation)
	)
	_expect(
		minotaurus.command_attack(unit),
		"a Minotaurus must accept a real allied ground unit as a forced target"
	)
	var minotaurus_pump := SimTickPumpScript.new()
	for frame in 240:
		minotaurus_pump.advance(minotaurus, 1.0 / 60.0)
		if not minotaurus_fired.is_empty():
			break
	_expect(
		absf(minotaurus.combat_turrets[0].current_yaw_degrees()) > 1.0,
		"a Minotaurus attack order against a real unit must turn its compound turret"
	)
	_expect(
		not minotaurus_fired.is_empty(),
		"a compound Minotaurus turret must fire at a real unit after completing its aim"
	)
	var minotaurus_visible_yaw := rad_to_deg(Assertions.horizontal_angle_between(
		minotaurus_forward,
		Vector3(minotaurus.combat_turrets[0].peek_emission()["direction"])
	))
	_expect(
		absf(minotaurus_visible_yaw - absf(
			minotaurus.combat_turrets[0].current_yaw_degrees()
		)) < 0.1,
		"starting Fire_0 must preserve the Minotaurus visual turret yaw"
	)
	# Same reasoning as the identical Mongoose comment above: begin_reload()
	# and this weapon's first shot event land on the same simulation tick, so
	# reload_ticks_remaining reads a freshly-set 120.0 at the exact instant of
	# the shot. One more tick, still well inside the four-shot clip, is
	# enough to observe the countdown actually running.
	minotaurus.sim_tick()
	_expect(
		minotaurus.combat_turrets[0].reload_ticks_remaining > 0.0
		and minotaurus.combat_turrets[0].reload_ticks_remaining < 120.0,
		"Minotaurus ReloadCount must advance during its four-shot Fire_0 animation"
	)
	for frame in 120:
		minotaurus_pump.advance(minotaurus, 1.0 / 60.0)
		if not minotaurus._fire_sequence_active:
			break
	_expect(
		minotaurus_fired.size() == 4,
		"the Minotaurus Fire_0 animation must emit one shell from each of its four muzzles"
	)
	_expect(
		minotaurus_fire_animations == [&"Fire_0", &"Fire_0", &"Fire_0", &"Fire_0"],
		"all four Minotaurus shells must belong to one authored firing animation"
	)
	_expect(
		absf(
			minotaurus.combat_turrets[0].reload_ticks_remaining
			- (120.0 - minotaurus_player.get_animation(&"Fire_0").length \
				* UnitScript.BAKED_MODEL_FRAMES_PER_SECOND)
		) <= 0.5,
		"the Minotaurus salvo animation must consume the matching part of ReloadCount"
	)
	minotaurus_visible_yaw = rad_to_deg(Assertions.horizontal_angle_between(
		minotaurus_forward,
		Vector3(minotaurus.combat_turrets[0].peek_emission()["direction"])
	))
	_expect(
		absf(minotaurus_visible_yaw - absf(
			minotaurus.combat_turrets[0].current_yaw_degrees()
		)) < 0.1,
		"returning to Stationary after Fire_0 must preserve the Minotaurus visual turret yaw"
	)

	for batch in fired_batches:
		for projectile in batch["projectiles"]:
			if is_instance_valid(projectile) and not projectile.is_queued_for_deletion():
				projectile.free()
	for projectile in mongoose_fired:
		if is_instance_valid(projectile) and not projectile.is_queued_for_deletion():
			projectile.free()
	for projectile in infantry_fired:
		if is_instance_valid(projectile) and not projectile.is_queued_for_deletion():
			projectile.free()
	for projectile in minotaurus_fired:
		if is_instance_valid(projectile) and not projectile.is_queued_for_deletion():
			projectile.free()
	mongoose.free()
	infantry.free()
	minotaurus.free()
	unit.free()


func _test_ink_vine_refire() -> void:
	var ink_vine = UnitScene.instantiate()
	ink_vine.config_id = &"HKInkVine"
	root.add_child(ink_vine)
	ink_vine.replace_visual_scene(HKInkVineModelScene)
	var emission: Dictionary = ink_vine.turret_emission_points()[0]
	var forward: Vector3 = emission["direction"]
	forward.y = 0.0
	var target: Vector3 = ink_vine.global_position + forward.normalized() * 60.0
	target.y += 20.0
	var fired: Array = []
	ink_vine.weapon_fired.connect(
		func(projectiles: Array, _target: Variant, _weapon_index: int) -> void:
			fired.append_array(projectiles)
	)

	_expect(ink_vine.command_attack(target), "the Ink Vine must accept an in-range target")
	var ink_vine_pump := SimTickPumpScript.new()
	for frame in 1200:
		ink_vine_pump.advance(ink_vine, 1.0 / 60.0)
		if fired.size() >= 2:
			break
	_expect(
		fired.size() >= 2,
		"the Ink Vine must fire again after ReloadCount without a new attack order"
	)

	for projectile in fired:
		if is_instance_valid(projectile) and not projectile.is_queued_for_deletion():
			projectile.free()
	ink_vine.free()


func _test_rejected_attack_perch() -> void:
	var ink_vine = UnitScene.instantiate()
	ink_vine.config_id = &"HKInkVine"
	root.add_child(ink_vine)
	ink_vine.replace_visual_scene(HKInkVineModelScene)
	var navigation := RejectingAttackNavigation.new()
	ink_vine.set_navigation_controller(navigation)
	ink_vine.set_navigation_managed(true)
	var emission: Dictionary = ink_vine.turret_emission_points()[0]
	var forward: Vector3 = emission["direction"]
	forward.y = 0.0
	var target: Vector3 = ink_vine.global_position + forward.normalized() * 60.0

	_expect(ink_vine.command_attack(target), "the Ink Vine must accept the distant ground point")
	# UnitAttackOrder.advance_pursuit()'s own repath gate (0.25s) is what this
	# regression exercises, not tick timing -- call the simulation function
	# directly with a delta safely past that interval, the same way
	# _test_flickering_block_still_repositions below calls
	# hold_firing_position() directly rather than through a tick loop.
	for attempt in 3:
		ink_vine.combat().advance(0.3)
	_expect(
		navigation.destinations.size() == 3,
		"rejected firing positions must be retried instead of leaving pursuit inert"
	)
	if navigation.destinations.size() == 3:
		var first_distance: float = ink_vine.global_position.distance_to(
			navigation.destinations[0]
		)
		var second_distance: float = ink_vine.global_position.distance_to(
			navigation.destinations[1]
		)
		var third_distance: float = ink_vine.global_position.distance_to(
			navigation.destinations[2]
		)
		_expect(
			first_distance > second_distance and second_distance > third_distance,
			"each rejected perch must move back toward the unit's connected region"
		)
	ink_vine.free()








func _test_far_attack_pursuit() -> void:
	var attacker = UnitScene.instantiate()
	attacker.config_id = &"ATMinotaurus"
	root.add_child(attacker)
	attacker.replace_visual_scene(ATMinotaurusModelScene)
	var target = UnitScene.instantiate()
	target.config_id = &"ATAPC"
	root.add_child(target)
	target.replace_visual_scene(ATAPCModelScene)
	var emission: Dictionary = attacker.combat_turrets[0].peek_emission()
	var forward: Vector3 = Vector3(emission["direction"])
	forward.y = 0.0
	target.global_position = attacker.global_position + forward.normalized() * 45.0

	var fired: Array = []
	attacker.weapon_fired.connect(func(projectiles: Array, _target: Variant, _weapon_index: int) -> void:
		fired.append_array(projectiles)
	)
	_expect(
		attacker.combat_turrets[0].target_range(target)
			== CombatTurretScript.TargetRange.TOO_FAR,
		"the pursuit regression must begin beyond the Minotaurus maximum range"
	)
	_expect(attacker.command_attack(target), "the Minotaurus must accept the distant target")
	for frame in 1200:
		attacker._process(1.0 / 60.0)
		attacker.sim_tick()
		# See _test_unit_attack_order's identical comment above.
		attacker.sim_tick_combat()
		if not fired.is_empty():
			break
	_expect(
		not fired.is_empty(),
		"a Minotaurus that pursued a distant target must eventually emit its salvo"
	)

	for projectile in fired:
		if is_instance_valid(projectile) and not projectile.is_queued_for_deletion():
			projectile.free()
	attacker.free()
	target.free()


func _test_obstructed_attack_order() -> void:
	var attacker = UnitScene.instantiate()
	attacker.config_id = &"ATAPC"
	root.add_child(attacker)
	attacker.replace_visual_scene(ATAPCModelScene)
	var target = UnitScene.instantiate()
	target.config_id = &"ATAPC"
	root.add_child(target)
	target.replace_visual_scene(ATAPCModelScene)
	var turret = attacker.combat_turrets[0]
	var forward: Vector3 = Vector3(turret.peek_emission()["direction"])
	forward.y = 0.0
	forward = forward.normalized()
	target.global_position = attacker.global_position + forward * 8.0
	var midpoint: Vector3 = attacker.global_position + forward * 4.0
	var cliff := PhysicsCliff.new(
		midpoint + Vector3.UP * 3.0, Vector3(12.0, 6.0, 1.0)
	)
	root.add_child(cliff)
	await physics_frame

	_expect(
		turret.target_range(target) == CombatTurretScript.TargetRange.IN_RANGE,
		"the obstruction regression must begin with the target inside weapon range"
	)
	_expect(
		not turret.has_line_of_fire(target, attacker),
		"a rock face between the muzzle and the target must break the line of fire"
	)

	var fired: Array = []
	attacker.weapon_fired.connect(
		func(projectiles: Array, _target: Variant, _weapon_index: int) -> void:
			fired.append_array(projectiles)
	)
	_expect(attacker.command_attack(target), "the blocked target must still accept an order")
	for frame in 120:
		attacker._process(1.0 / 60.0)
		# See _test_unit_attack_order's identical comment above.
		attacker.sim_tick_combat()
	_expect(
		fired.is_empty(),
		"an in-range unit without a line of fire must not shoot into the obstacle"
	)
	_expect(
		attacker.has_attack_order(),
		"a blocked order must stay active while the unit looks for a firing position"
	)
	_expect(
		Vector2(
			attacker.target_position.x - attacker.global_position.x,
			attacker.target_position.z - attacker.global_position.z
		).length() > 0.0,
		"a blocked order must send the unit toward a position that can fire"
	)
	cliff.free()

	var wall := Doubles.PhysicsBuildingBlocker.new(midpoint, 2.5)
	root.add_child(wall)
	await physics_frame
	_expect(
		not turret.has_line_of_fire(target, attacker),
		"a building footprint between the muzzle and the target must break the line of fire"
	)
	wall.free()

	var passer_by := Doubles.PhysicsCombatTarget.new(midpoint, 2.5)
	root.add_child(passer_by)
	await physics_frame
	_expect(
		turret.has_line_of_fire(target, attacker),
		"another unit crossing the line must not obstruct the shot"
	)
	for frame in 240:
		attacker._process(1.0 / 60.0)
		# See _test_unit_attack_order's identical comment above.
		attacker.sim_tick_combat()
		if not fired.is_empty():
			break
	_expect(
		not fired.is_empty(),
		"a cleared line of fire must let the standing order execute from where it is"
	)

	for projectile in fired:
		if is_instance_valid(projectile) and not projectile.is_queued_for_deletion():
			projectile.free()
	passer_by.free()
	attacker.free()
	target.free()



## CombatLineOfFire deliberately pierces units, so nothing used to stop a rear
## rank from firing through its own front rank -- and CombatImpactResolver then
## billed the front rank the warhead's FriendlyDamageAmount share. The blocked
## unit now holds the shot and, if the line stays blocked, walks off it.
func _test_friendly_on_the_line_holds_fire() -> void:
	var attacker = UnitScene.instantiate()
	attacker.config_id = &"ATAPC"
	root.add_child(attacker)
	attacker.replace_visual_scene(ATAPCModelScene)
	attacker.owner_player_id = 1
	var target = UnitScene.instantiate()
	target.config_id = &"ATAPC"
	root.add_child(target)
	target.replace_visual_scene(ATAPCModelScene)
	target.owner_player_id = 2
	var turret = attacker.combat_turrets[0]
	var forward: Vector3 = Vector3(turret.peek_emission()["direction"])
	forward.y = 0.0
	forward = forward.normalized()
	target.global_position = attacker.global_position + forward * 8.0
	var midpoint: Vector3 = attacker.global_position + forward * 4.0
	await physics_frame

	_expect(
		turret.target_range(target) == CombatTurretScript.TargetRange.IN_RANGE,
		"the friendly-fire regression must begin with the target inside weapon range"
	)
	_expect(
		not _old_ray_turret_blocks(turret, target, attacker),
		"the open muzzle-line old-ray oracle must stay clear"
	)
	_expect(
		not turret.friendly_blocks_fire(target, attacker),
		"an open muzzle line must not be reported as friendly-blocked"
	)

	var squadmate := Doubles.PhysicsCombatTarget.new(midpoint, 2.5)
	squadmate.owner_player_id = attacker.owner_player_id
	squadmate.add_to_group(&"sim_units")
	root.add_child(squadmate)
	await physics_frame
	_expect(
		_old_ray_turret_blocks(turret, target, attacker),
		"the stationary friendly muzzle-line old-ray oracle must hit the squadmate"
	)
	_expect(
		turret.has_line_of_fire(target, attacker),
		"a squadmate must not count as an obstruction: the shell would still arrive"
	)
	_expect(
		turret.friendly_blocks_fire(target, attacker),
		"a squadmate on the muzzle line must be reported as friendly-blocking"
	)

	var enemy_blocker := Doubles.PhysicsCombatTarget.new(midpoint, 2.5)
	enemy_blocker.owner_player_id = target.owner_player_id
	squadmate.get_parent().remove_child(squadmate)
	root.add_child(enemy_blocker)
	await physics_frame
	_expect(
		not _old_ray_turret_blocks(turret, target, attacker),
		"the enemy-body muzzle-line old-ray oracle must stay clear"
	)
	_expect(
		not turret.friendly_blocks_fire(target, attacker),
		"an enemy body on the line is a target, not a reason to hold the shot"
	)
	enemy_blocker.get_parent().remove_child(enemy_blocker)
	root.add_child(squadmate)
	await physics_frame

	var fired: Array = []
	attacker.weapon_fired.connect(
		func(projectiles: Array, _target: Variant, _weapon_index: int) -> void:
			fired.append_array(projectiles)
	)
	_expect(attacker.command_attack(target), "a blocked line must still accept the order")
	# Pinned in place so the reposition below cannot silently walk the unit off
	# the line and turn this into a test of movement rather than of holding fire.
	var home: Vector3 = attacker.global_position
	for frame in 240:
		attacker._process(1.0 / 60.0)
		# See _test_unit_attack_order's identical comment above.
		attacker.sim_tick_combat()
		attacker.global_position = home
	_expect(fired.is_empty(), "a unit must not put its shot through a squadmate")
	_expect(
		attacker.has_attack_order(),
		"holding the shot must not drop the order -- the blocker is transient"
	)
	_expect(
		Vector2(
			attacker.target_position.x - home.x, attacker.target_position.z - home.z
		).length() > 0.0,
		"a line that stays blocked must send the unit to a clear firing position"
	)

	squadmate.free()
	await physics_frame
	_expect(
		not _old_ray_turret_blocks(turret, target, attacker),
		"the removed-squadmate muzzle-line old-ray oracle must clear"
	)
	_expect(
		not turret.friendly_blocks_fire(target, attacker),
		"removing the squadmate must clear the friendly block"
	)
	for frame in 240:
		attacker._process(1.0 / 60.0)
		# See _test_unit_attack_order's identical comment above.
		attacker.sim_tick_combat()
		if not fired.is_empty():
			break
	_expect(
		not fired.is_empty(),
		"the held shot must resume once the squadmate is off the line"
	)

	for projectile in fired:
		if is_instance_valid(projectile) and not projectile.is_queued_for_deletion():
			projectile.free()
	enemy_blocker.free()
	attacker.free()
	target.free()


## Deciding to engage and actually launching the round are separated by the
## whole authored Fire clip -- a second or more, during which a squadmate can
## walk into a line that was clear when the sequence started. Measured on ten
## HKTroopers ordered onto a flank target, 14 of 30 rounds left the muzzle that
## way. The muzzle asks the question again for itself.
func _test_friendly_arriving_mid_clip_cancels_the_shot() -> void:
	var attacker = UnitScene.instantiate()
	attacker.config_id = &"ATAPC"
	root.add_child(attacker)
	attacker.replace_visual_scene(ATAPCModelScene)
	attacker.owner_player_id = 1
	var target = UnitScene.instantiate()
	target.config_id = &"ATAPC"
	root.add_child(target)
	target.replace_visual_scene(ATAPCModelScene)
	target.owner_player_id = 2
	var turret = attacker.combat_turrets[0]
	var forward: Vector3 = Vector3(turret.peek_emission()["direction"])
	forward.y = 0.0
	forward = forward.normalized()
	target.global_position = attacker.global_position + forward * 8.0
	var midpoint: Vector3 = attacker.global_position + forward * 4.0
	await physics_frame

	var fired: Array = []
	attacker.weapon_fired.connect(
		func(projectiles: Array, _target: Variant, _weapon_index: int) -> void:
			fired.append_array(projectiles)
	)
	var home: Vector3 = attacker.global_position
	# ATAPC's LMG_B Fire_0 has exactly one shot event, authored at baked frame
	# 1 (elapsed 0.05s -- see AuthoredFireController/FIRE_ANIMATION_SPEED_SCALE):
	# checked directly, its shot_times is [{"time": 0.05, ...}]. One
	# simulation tick's own fire-sequence advance (SECONDS_PER_TICK *
	# FIRE_ANIMATION_SPEED_SCALE = 0.04 * 1.25 = 0.05, by the same design that
	# makes one tick exactly one baked frame) already reaches that shot
	# exactly, so a tick-quantized Unit.sim_tick_combat() call cannot ever
	# observe "the clip started but has not yet reached its shot" for this
	# weapon -- both happen inside the very first tick, deterministically,
	# every run. That collapsed window is specific to firing on a tick clock;
	# it was not collapsed when fire-sequence progress ran on the render frame
	# (B3c moved it), because a single frame's smaller advance (delta *
	# FIRE_ANIMATION_SPEED_SCALE at 1/60s ~= 0.021) undershot 0.05 and left a
	# real intermediate frame to observe. Locomotion (pursuit) still has to
	# run on the tick -- Unit.sim_tick() integrates global_position, and nothing
	# here needs frame-granular movement -- so only the combat half is driven
	# at frame granularity here, directly through UnitCombat.advance(), the
	# same "call the simulation function directly for a precise-delta
	# regression" idiom _test_rejected_attack_perch uses above.
	var tick_driver := FrameTickDriverScript.new()
	var advance_pursuit_and_combat := func(delta: float) -> void:
		for _tick in tick_driver.pending_ticks(delta):
			attacker.sim_tick()
		attacker.combat().advance(delta)
		attacker._process(delta)
	_expect(attacker.command_attack(target), "a clear line must accept the order")
	# Run until the clip is under way but before its shot event, so the engage
	# decision is already made and only the muzzle can still refuse.
	var sequence_started := false
	for frame in 240:
		advance_pursuit_and_combat.call(1.0 / 60.0)
		attacker.global_position = home
		if attacker._fire_sequence_active:
			sequence_started = true
			break
		if not fired.is_empty():
			break
	_expect(
		sequence_started and fired.is_empty(),
		"the clip must start before its shot event for this regression to mean anything"
	)

	var squadmate := Doubles.PhysicsCombatTarget.new(midpoint, 2.5)
	squadmate.owner_player_id = attacker.owner_player_id
	squadmate.add_to_group(&"sim_units")
	root.add_child(squadmate)
	await physics_frame
	_expect(
		_old_ray_turret_blocks(turret, target, attacker),
		"the arriving-mid-clip old-ray oracle must hit the squadmate on the flown line"
	)
	_expect(
		turret.friendly_blocks_fire(target, attacker),
		"the arriving squadmate must land on the muzzle line"
	)
	for frame in 240:
		advance_pursuit_and_combat.call(1.0 / 60.0)
		attacker.global_position = home
	_expect(
		fired.is_empty(),
		"a squadmate that arrives mid-clip must still cancel the round at the muzzle"
	)

	squadmate.free()
	await physics_frame
	for frame in 480:
		advance_pursuit_and_combat.call(1.0 / 60.0)
		attacker.global_position = home
		if not fired.is_empty():
			break
	_expect(not fired.is_empty(), "the shot must resume once the line clears again")

	for projectile in fired:
		if is_instance_valid(projectile) and not projectile.is_queued_for_deletion():
			projectile.free()
	attacker.free()
	target.free()


## A round does not fly the ideal muzzle-to-target line: it leaves along the
## muzzle's current heading (see parallel_impact_position), which an authored
## Fire clip poses degrees off the ordered bearing. Checking only the ideal
## line let a stationary rear rank fire through a squadmate standing on the
## muzzle's actual heading while the ideal line passed cleanly beside it. The
## gate must ask along the flown line.
func _test_friendly_on_the_flown_line_holds_fire() -> void:
	var attacker = UnitScene.instantiate()
	attacker.config_id = &"ATAPC"
	root.add_child(attacker)
	attacker.replace_visual_scene(ATAPCModelScene)
	attacker.owner_player_id = 1
	var turret = attacker.combat_turrets[0]
	var muzzle: Vector3 = Vector3(turret.peek_emission()["position"])
	var heading: Vector3 = Vector3(turret.peek_emission()["direction"])
	heading.y = 0.0
	heading = heading.normalized()
	# The ordered point sits well off the muzzle's current heading; the muzzle
	# has not been servo-aimed onto it (an authored clip fires regardless). The
	# squadmate stands on the heading, 2.0 laterally off the ideal line -- a
	# body its 0.9 radius keeps well clear of, so only the flown line crosses it.
	var ground: Vector3 = attacker.global_position \
		+ heading.rotated(Vector3.UP, deg_to_rad(30.0)) * 8.0
	var on_heading := muzzle + heading * 4.0
	on_heading.y = muzzle.y * 0.5
	var squadmate := Doubles.PhysicsCombatTarget.new(on_heading, 0.9)
	squadmate.owner_player_id = attacker.owner_player_id
	squadmate.add_to_group(&"sim_units")
	root.add_child(squadmate)
	await physics_frame

	var current_emission: Dictionary = turret.peek_emission()
	var current_origin := Vector3(current_emission["position"])
	var flown_target := BallisticsScript.parallel_impact_position(
		current_origin, ground, Vector3(current_emission["direction"])
	)
	_expect(
		FriendlyLineOracle.friendly_on_line(
			root.get_world_3d(), current_origin, flown_target, attacker
		),
		"the flown-line stationary old-ray oracle must hit the squadmate"
	)
	_expect(
		turret.friendly_blocks_fire(ground, attacker),
		"a squadmate on the muzzle's actual heading must read as friendly-blocking"
	)
	var held: Array = turret.try_fire_at(FireRequestScript.authored(ground, attacker))
	_expect(
		held.is_empty(),
		"the muzzle gate must hold a shot whose flown line crosses the squadmate"
	)

	squadmate.get_parent().remove_child(squadmate)
	await physics_frame
	turret.reload_ticks_remaining = 0.0
	var released: Array = turret.try_fire_at(FireRequestScript.authored(ground, attacker))
	_expect(
		not released.is_empty(),
		"clearing the flown line must release the same shot"
	)

	for projectile in released:
		if is_instance_valid(projectile) and not projectile.is_queued_for_deletion():
			projectile.free()
	squadmate.free()
	attacker.free()


func _test_no_position_candidate_skip() -> void:
	var line_match := FriendlyLineMatch.new()
	root.add_child(line_match)
	var shooter := Doubles.PhysicsCombatTarget.new(Vector3(-1.0, 0.0, 0.0), 0.1)
	shooter.owner_player_id = 1
	root.add_child(shooter)
	var unwritten := Doubles.PhysicsCombatTarget.new(Vector3(5.0, 0.0, 0.0), 0.5)
	unwritten.owner_player_id = 1
	unwritten.add_to_group(&"sim_units")
	root.add_child(unwritten)
	var unwritten_id: int = line_match.index.register(unwritten, 1)
	line_match.state.set_combat_line_bounds(unwritten_id, 0.51, -0.51, 0.51)
	line_match.state.set_combat_line_carried(unwritten_id, false)
	var logger := PositionErrorLogger.new()
	OS.add_logger(logger)
	var result := CombatLineOfFireScript.friendly_on_line(root.get_world_3d(), Vector3.ZERO, Vector3(10.0, 0.0, 0.0), shooter)
	OS.remove_logger(logger)
	_expect(not result and not logger.saw_unwritten_position, "a live candidate without a stored position must be skipped without a SimEntityState.position error")
	unwritten.free()
	shooter.free()
	line_match.free()


func _test_stale_decoy_pierces() -> void:
	for count in [9, 64, 1000]:
		var line_match := FriendlyLineMatch.new()
		root.add_child(line_match)
		var shooter := Doubles.PhysicsCombatTarget.new(Vector3(-1.0, 0.0, 0.0), 0.05)
		shooter.owner_player_id = 1
		root.add_child(shooter)
		var decoys: Array[Node] = []
		var excludes: Array[RID] = [shooter.get_rid()]
		for index in count:
			var decoy := Doubles.PhysicsCombatTarget.new(Vector3(0.5 + float(index) * 7.0 / float(count), 0.0, 0.0), 0.01)
			decoy.owner_player_id = 2
			decoy.add_to_group(&"sim_units")
			root.add_child(decoy)
			var decoy_id: int = line_match.index.register(decoy, 1)
			line_match.state.set_position(decoy_id, Vector3(100.0 + index, 0.0, 0.0))
			line_match.state.set_combat_line_bounds(decoy_id, 0.02, -0.02, 0.02)
			line_match.state.set_combat_line_carried(decoy_id, false)
			excludes.append(decoy.get_rid())
			decoys.append(decoy)
		var friend := Doubles.PhysicsCombatTarget.new(Vector3(10.0, 0.0, 0.0), 0.5)
		friend.owner_player_id = 1
		friend.add_to_group(&"sim_units")
		root.add_child(friend)
		var friend_id: int = line_match.index.register(friend, 1)
		line_match.state.set_position(friend_id, friend.global_position)
		line_match.state.set_combat_line_bounds(friend_id, 0.51, -0.51, 0.51)
		line_match.state.set_combat_line_carried(friend_id, false)
		excludes.append(friend.get_rid())
		var blocker := PhysicsCliff.new(Vector3(8.0, 0.0, 0.0), Vector3(0.3, 2.0, 2.0))
		root.add_child(blocker)
		await physics_frame
		var world := root.get_world_3d()
		_expect(CombatLineOfFireScript._first_obstruction_distance(world, Vector3.ZERO, Vector3(12.0, 0.0, 0.0), excludes) < INF, "the %d-decoy all-RID reference must reach terrain" % count)
		_expect(not CombatLineOfFireScript.friendly_on_line(world, Vector3.ZERO, Vector3(12.0, 0.0, 0.0), shooter), "the %d stale decoys must not hide the static blocker" % count)
		blocker.free()
		friend.free()
		var cargo := Doubles.PhysicsCombatTarget.new(Vector3(10.0, 0.0, 0.0), 0.25)
		cargo.owner_player_id = 1
		cargo.carried = true
		cargo.add_to_group(&"sim_units")
		root.add_child(cargo)
		var cargo_id: int = line_match.index.register(cargo, 1)
		line_match.state.set_position(cargo_id, Vector3(50.0, 0.0, 0.0))
		line_match.state.set_combat_line_bounds(cargo_id, 0.26, -0.26, 0.26)
		line_match.state.set_combat_line_carried(cargo_id, true)
		await physics_frame
		var reference_query := PhysicsRayQueryParameters3D.create(
			Vector3.ZERO, Vector3(11.5, 0.0, 0.0), 3, excludes
		)
		var reference_hit := world.direct_space_state.intersect_ray(reference_query)
		_expect(reference_hit.get("collider") == cargo, "the %d-decoy all-RID reference must reach carried cargo" % count)
		_expect(CombatLineOfFireScript.friendly_on_line(world, Vector3.ZERO, Vector3(12.0, 0.0, 0.0), shooter), "the %d stale decoys must not hide carried cargo" % count)
		cargo.free()
		for decoy in decoys:
			decoy.free()
		shooter.free()
		line_match.free()
		await process_frame


func _test_match_normal_line_cases() -> void:
	var line_match := FriendlyLineMatch.new()
	root.add_child(line_match)
	var shooter := Doubles.PhysicsCombatTarget.new(Vector3(-2.0, 0.0, 0.0), 0.1)
	shooter.owner_player_id = 1
	root.add_child(shooter)
	var friend := Doubles.PhysicsCombatTarget.new(Vector3(5.0, 0.0, 0.0), 0.4)
	friend.owner_player_id = 1
	friend.add_to_group(&"sim_units")
	root.add_child(friend)
	var id: int = line_match.index.register(friend, 1)
	line_match.state.set_position(id, Vector3(5.0, 0.0, 8.0))
	line_match.state.set_combat_line_bounds(id, 0.41, -0.41, 0.41)
	line_match.state.set_combat_line_carried(id, false)
	var world := root.get_world_3d()
	var from := Vector3.ZERO
	var to := Vector3(12.0, 0.0, 0.0)
	line_match.state.begin_tick()
	line_match.state.set_position(id, Vector3(5.0, 0.0, 0.0))
	_expect(CombatLineOfFireScript.friendly_on_line(world, from, to, shooter), "post-navigation movement into the line must build the Match grid from current store position")
	line_match.state.set_position(id, Vector3(5.0, 0.0, 8.0))
	_expect(not CombatLineOfFireScript.friendly_on_line(world, from, to, shooter), "a same-tick cross-cell exit must clear the Match line")
	line_match.state.set_position(id, Vector3(8.0, 0.0, 0.0))
	_expect(CombatLineOfFireScript.friendly_on_line(world, from, to, shooter), "a same-tick cross-cell entry must block the Match line")
	friend.set_meta("combat_ignore", true)
	_expect(not CombatLineOfFireScript.friendly_on_line(world, from, to, shooter), "a Match combat-ignore friendly must not block")
	friend.remove_meta("combat_ignore")
	line_match.state.set_position(id, Vector3(6.2, 0.0, 0.0))
	line_match.state.set_combat_line_bounds(id, 0.81, -0.41, 0.41)
	var near_blocker := Doubles.PhysicsBuildingBlocker.new(Vector3(5.7, 0.0, 0.0), 0.1)
	root.add_child(near_blocker)
	await physics_frame
	_expect(CombatLineOfFireScript.friendly_on_line(world, from, to, shooter), "a Match cylinder entry before a blocker wins when its centre lies behind")
	near_blocker.free()
	var ally_shooter := AlliedShooter.new(Vector3(-2.0, 0.0, 0.0), 0.1)
	ally_shooter.owner_player_id = 1
	root.add_child(ally_shooter)
	friend.owner_player_id = 2
	_expect(CombatLineOfFireScript.friendly_on_line(world, from, to, ally_shooter), "different-owner allies must block a Match firing line")
	ally_shooter.free()
	var aircraft := AirTarget.new(Vector3(5.0, 3.0, 0.0), 0.4)
	aircraft.owner_player_id = 1
	aircraft.add_to_group(&"sim_units")
	root.add_child(aircraft)
	var air_id: int = line_match.index.register(aircraft, 1)
	line_match.state.set_position(air_id, aircraft.global_position)
	line_match.state.set_combat_line_bounds(air_id, 0.41, -0.41, 0.41)
	line_match.state.set_combat_line_carried(air_id, false)
	_expect(CombatLineOfFireScript.friendly_on_line(world, Vector3(0.0, 3.0, 0.0), Vector3(12.0, 3.0, 0.0), shooter), "an admitted Match aircraft must block its airborne line")
	aircraft.free()
	friend.free()
	shooter.free()
	line_match.free()


func _test_sequential_match_snapshot() -> void:
	var world := root.get_world_3d()
	var from := Vector3.ZERO
	var to := Vector3(12.0, 0.0, 0.0)
	for match_number in 2:
		var line_match := FriendlyLineMatch.new()
		root.add_child(line_match)
		var shooter := Doubles.PhysicsCombatTarget.new(Vector3(-2.0, 0.0, 0.0), 0.1)
		shooter.owner_player_id = 1
		root.add_child(shooter)
		var friend_position := Vector3(5.0, 0.0, 8.0) if match_number == 0 else Vector3(5.0, 0.0, 0.0)
		var friend := Doubles.PhysicsCombatTarget.new(friend_position, 0.4)
		friend.owner_player_id = 1
		friend.add_to_group(&"sim_units")
		root.add_child(friend)
		var id: int = line_match.index.register(friend, 1)
		line_match.state.set_position(id, friend_position)
		line_match.state.set_combat_line_bounds(id, 0.41, -0.41, 0.41)
		line_match.state.set_combat_line_carried(id, false)
		var verdict := CombatLineOfFireScript.friendly_on_line(world, from, to, shooter)
		_expect(verdict == (match_number == 1), "sequential Match %d must use its own grid at the same tick and revision" % match_number)
		friend.free()
		shooter.free()
		line_match.free()


func _test_match_unit_line_publication() -> void:
	var line_match := FriendlyLineMatch.new()
	root.add_child(line_match)
	var shooter := Doubles.PhysicsCombatTarget.new(Vector3(-3.0, 1.0, 0.75), 0.1)
	shooter.owner_player_id = 1
	root.add_child(shooter)
	var apc := ATAPCScene.instantiate()
	apc.owner_player_id = 1
	apc.position = Vector3(5.0, 0.0, 0.0)
	line_match.add_child(apc)
	apc.set_simulation_position(Vector3(5.0, 0.0, 0.0))
	await process_frame
	await physics_frame
	var id: int = apc.entity_id
	var state = line_match.state
	_expect(id != 0 and state.has_combat_line_bounds(id), "a real Match APC must publish its installed hull profile")
	if id != 0 and state.has_combat_line_bounds(id):
		_expect(state.combat_line_radius(id) > 1.8, "the real APC stored profile must enclose its authored hull")
		_expect(CombatLineOfFireScript.friendly_on_line(root.get_world_3d(), Vector3(0.0, 1.0, 0.75), Vector3(10.0, 1.0, 0.75), shooter), "a real Match APC must block an off-centre authored-hull line")
		var carrier := Node3D.new()
		line_match.add_child(carrier)
		apc._set_transport_carrier(carrier)
		_expect(state.combat_line_carried(id), "a real Unit carrier setter must publish the Match carried bit")
		carrier.free()
	apc.free()
	shooter.free()
	line_match.free()


func _test_no_match_carried_line() -> void:
	var shooter := Doubles.PhysicsCombatTarget.new(Vector3(-2.0, 0.0, 0.0), 0.1)
	shooter.owner_player_id = 1
	root.add_child(shooter)
	var cargo := Doubles.PhysicsCombatTarget.new(Vector3(5.0, 0.0, 0.0), 0.4)
	cargo.owner_player_id = 1
	cargo.carried = true
	cargo.add_to_group(&"sim_units")
	root.add_child(cargo)
	await physics_frame
	_expect(CombatLineOfFireScript.friendly_on_line(root.get_world_3d(), Vector3.ZERO, Vector3(10.0, 0.0, 0.0), shooter), "no-Match carried cargo must remain on the legacy ray")
	cargo.free()
	shooter.free()


func _test_proxy_start_entries() -> void:
	var line_match := FriendlyLineMatch.new()
	root.add_child(line_match)
	var shooter := Doubles.PhysicsCombatTarget.new(Vector3(-5.0, 0.0, 0.0), 0.1)
	shooter.owner_player_id = 1
	root.add_child(shooter)
	var candidate := ProxyStartTarget.new(Vector3.ZERO, 0.1)
	candidate.owner_player_id = 1
	candidate.add_to_group(&"sim_units")
	root.add_child(candidate)
	var id: int = line_match.index.register(candidate, 1)
	line_match.state.set_position(id, Vector3.ZERO)
	line_match.state.set_combat_line_bounds(id, 3.0, -1.0, 1.0)
	line_match.state.set_combat_line_carried(id, false)
	await physics_frame
	var world := root.get_world_3d()
	var start := Vector3(1.0, 0.0, 0.6)
	_expect(
		not CombatLineOfFireScript.friendly_on_line(world, start, Vector3(3.0, 0.0, 1.6), shooter),
		"a muzzle inside only the proxy must remain clear when aimed away from the hull"
	)
	_expect(
		CombatLineOfFireScript.friendly_on_line(world, start, Vector3(1.0, 0.0, -2.0), shooter),
		"a muzzle inside the proxy must block when its narrow hull entry lies ahead"
	)
	_expect(
		CombatLineOfFireScript.friendly_on_line(world, start, Vector3(1.6, 0.0, -0.2), shooter),
		"a tangent-forward proxy start must still reach its narrow hull entry"
	)
	candidate.free()
	shooter.free()
	line_match.free()


## AO1 keeps this deliberately close to the physics oracle: a body begins
## settled, then the two immediate moves prove the new answer follows the
## tick-owned position rather than the delayed broadphase snapshot.
func _test_simulation_friendly_line_geometry() -> void:
	var line_match := FriendlyLineMatch.new()
	root.add_child(line_match)
	var shooter := Doubles.PhysicsCombatTarget.new(Vector3(-2.0, 0.0, 0.0), 0.25)
	shooter.owner_player_id = 1
	root.add_child(shooter)
	var squadmate := Doubles.PhysicsCombatTarget.new(Vector3(5.0, 0.0, 0.0), 1.0)
	squadmate.owner_player_id = 1
	squadmate.add_to_group(&"sim_units")
	root.add_child(squadmate)
	var squadmate_id: int = line_match.index.register(squadmate, 1)
	line_match.state.set_position(squadmate_id, squadmate.global_position)
	line_match.state.set_combat_line_bounds(squadmate_id, 1.01, -1.01, 1.01)
	line_match.state.set_combat_line_carried(squadmate_id, false)
	var from := Vector3.ZERO
	var to := Vector3(10.0, 0.0, 0.0)
	# Exercise the public perch route as well as the helper below.  Its own
	# collider is well away from the deliberately fixed probe segment.
	var route_attacker := UnitScene.instantiate()
	route_attacker.config_id = &"ATAPC"
	root.add_child(route_attacker)
	route_attacker.replace_visual_scene(ATAPCModelScene)
	route_attacker.owner_player_id = 1
	route_attacker.global_position = Vector3(-10.0, 0.0, -10.0)
	var route_turret = route_attacker.combat_turrets[0]
	await physics_frame
	var world := root.get_world_3d()
	_expect(
		FriendlyLineOracle.friendly_on_line(world, from, to, shooter),
		"the stationary friendly-line geometry case must begin with the old-ray hit"
	)
	_expect(
		CombatLineOfFireScript.friendly_on_line(world, from, to, shooter),
		"a stationary convex hull must agree with the old body ray"
	)

	# The node has settled off the line, then the tick state moves onto it before
	# another physics frame. The oracle must still see the old body position.
	squadmate.global_position = Vector3(5.0, 0.0, 3.0)
	squadmate.has_authoritative_position = true
	squadmate.authoritative_position = squadmate.global_position
	await physics_frame
	squadmate.global_position = Vector3(5.0, 0.0, 0.0)
	squadmate.authoritative_position = squadmate.global_position
	line_match.state.set_position(squadmate_id, squadmate.authoritative_position)
	_expect(
		not FriendlyLineOracle.friendly_on_line(world, from, to, shooter),
		"the immediate-entry old-ray precondition must still see the off-line body"
	)
	_expect(
		CombatLineOfFireScript.friendly_on_line(world, from, to, shooter),
		"an immediate entry must use the tick position before physics catches up"
	)
	_expect(
		not FriendlyLineOracle.friendly_on_line(world, from, to, route_attacker),
		"the public immediate-entry old-ray precondition must still see the off-line body"
	)
	_expect(
		route_turret.friendly_blocks_fire_from(from, to, route_attacker),
		"the public perch route must use the tick position on immediate entry"
	)
	await physics_frame
	squadmate.global_position = Vector3(5.0, 0.0, 3.0)
	squadmate.authoritative_position = squadmate.global_position
	line_match.state.set_position(squadmate_id, squadmate.authoritative_position)
	_expect(
		FriendlyLineOracle.friendly_on_line(world, from, to, shooter),
		"the immediate-exit old-ray precondition must still see the prior on-line body"
	)
	_expect(
		not CombatLineOfFireScript.friendly_on_line(world, from, to, shooter),
		"an immediate exit must stop using the stale broadphase body"
	)
	_expect(
		FriendlyLineOracle.friendly_on_line(world, from, to, route_attacker),
		"the public immediate-exit old-ray precondition must see the prior body"
	)
	_expect(
		not route_turret.friendly_blocks_fire_from(from, to, route_attacker),
		"the public perch route must ignore the stale body on immediate exit"
	)

	# Node and store can disagree without any pending physics move; this pins the
	# accessor rather than relying on the immediate-move setup above.
	await physics_frame
	squadmate.authoritative_position = Vector3(5.0, 0.0, 0.0)
	line_match.state.set_position(squadmate_id, squadmate.authoritative_position)
	_expect(
		not FriendlyLineOracle.friendly_on_line(world, from, to, shooter),
		"the store/node disagreement oracle must remain visibly off-line"
	)
	_expect(
		CombatLineOfFireScript.friendly_on_line(world, from, to, shooter),
		"the convex query must read simulation_position rather than global_position"
	)
	_expect(
		not FriendlyLineOracle.friendly_on_line(world, from, to, route_attacker),
		"the public store/node oracle must remain visibly off-line"
	)
	_expect(
		route_turret.friendly_blocks_fire_from(from, to, route_attacker),
		"the public perch route must read simulation_position rather than global_position"
	)

	# A segment beginning inside a hull is not a friendly hit, matching the
	# physics query's documented hit_from_inside=false default.
	squadmate.global_position = from
	squadmate.authoritative_position = from
	line_match.state.set_position(squadmate_id, squadmate.authoritative_position)
	await process_frame
	await physics_frame
	_expect(
		not FriendlyLineOracle.friendly_on_line(world, from, to, shooter),
		"the muzzle-start-inside old-ray oracle must stay clear"
	)
	_expect(
		not CombatLineOfFireScript.friendly_on_line(world, from, to, shooter),
		"a muzzle beginning inside a convex friendly hull must not self-block"
	)

	# The full 3D segment, not a horizontal column, decides these two cases.
	squadmate.global_position = Vector3(5.0, 3.0, 0.0)
	squadmate.authoritative_position = squadmate.global_position
	line_match.state.set_position(squadmate_id, squadmate.authoritative_position)
	await physics_frame
	_expect(
		not FriendlyLineOracle.friendly_on_line(world, from, to, shooter),
		"the hull-above-ground old-ray oracle must stay clear"
	)
	_expect(
		not CombatLineOfFireScript.friendly_on_line(world, from, to, shooter),
		"a friendly hull above a ground line must not form an infinite column"
	)
	squadmate.global_position = Vector3(5.0, 0.0, 0.0)
	squadmate.authoritative_position = squadmate.global_position
	line_match.state.set_position(squadmate_id, squadmate.authoritative_position)
	await physics_frame
	_expect(
		not FriendlyLineOracle.friendly_on_line(
			world, from, Vector3(10.0, 5.0, 0.0), shooter
		),
		"the climbing-line old-ray oracle must stay clear"
	)
	_expect(
		not CombatLineOfFireScript.friendly_on_line(
			world, from, Vector3(10.0, 5.0, 0.0), shooter
		),
		"a climbing line above a ground hull must not be horizontally blocked"
	)

	# Static terrain/building entry distance limits the geometric result. The
	# friendly's centre is beyond the blocker, but its leading face can be before
	# it in the first case.
	squadmate.global_position = Vector3(7.0, 0.0, 0.0)
	squadmate.authoritative_position = squadmate.global_position
	line_match.state.set_position(squadmate_id, squadmate.authoritative_position)
	var wall := Doubles.PhysicsBuildingBlocker.new(Vector3(5.0, 0.0, 0.0), 0.5)
	root.add_child(wall)
	await physics_frame
	_expect(
		not FriendlyLineOracle.friendly_on_line(world, from, to, shooter),
		"the wholly-behind-building old-ray oracle must stay clear"
	)
	_expect(
		not CombatLineOfFireScript.friendly_on_line(world, from, to, shooter),
		"a friendly wholly behind a building must not block the line"
	)
	wall.free()
	var cliff := PhysicsCliff.new(Vector3(5.0, 0.0, 0.0), Vector3(1.0, 3.0, 3.0))
	root.add_child(cliff)
	await physics_frame
	_expect(
		not FriendlyLineOracle.friendly_on_line(world, from, to, shooter),
		"the wholly-behind-terrain old-ray oracle must stay clear"
	)
	_expect(
		not CombatLineOfFireScript.friendly_on_line(world, from, to, shooter),
		"a friendly wholly behind terrain must not block the line"
	)
	cliff.free()

	# Carried cargo intentionally remains a ray exception: its store says pickup
	# while its collider follows the carrier visual pose.
	squadmate.carried = true
	squadmate.global_position = Vector3(5.0, 0.0, 0.0)
	squadmate.authoritative_position = Vector3(50.0, 0.0, 0.0)
	line_match.state.set_position(squadmate_id, squadmate.authoritative_position)
	line_match.state.set_combat_line_carried(squadmate_id, true)
	await physics_frame
	_expect(
		FriendlyLineOracle.friendly_on_line(world, from, to, shooter),
		"the carried-cargo case must begin with the retained old-ray hit"
	)
	_expect(
		CombatLineOfFireScript.friendly_on_line(world, from, to, shooter),
		"carried cargo must retain the legacy physics-ray behavior"
	)

	squadmate.free()
	shooter.free()
	route_attacker.free()
	line_match.free()


func _test_friendly_line_acceptance_cases() -> void:
	var shooter := Doubles.PhysicsCombatTarget.new(Vector3(-2.0, 1.0, 0.0), 0.25)
	shooter.owner_player_id = 1
	root.add_child(shooter)
	var world := root.get_world_3d()
	var from := Vector3(0.0, 1.0, 0.75)
	var to := Vector3(10.0, 1.0, 0.75)

	# This must be the authored scene, not UnitScene plus replace_visual_scene:
	# _ready has already installed its first body's collision shapes by then.
	var apc := ATAPCScene.instantiate()
	root.add_child(apc)
	apc.owner_player_id = 1
	apc.global_position = Vector3(5.0, 0.0, 0.0)
	await physics_frame
	_expect(
		absf(from.z - apc.global_position.z) >= 0.5,
		"the real APC line must remain at least 0.5 world units off its centre"
	)
	_expect(
		FriendlyLineOracle.friendly_on_line(world, from, to, shooter),
		"the off-centre real APC line must begin with an authored-body ray hit"
	)
	_expect(
		CombatLineOfFireScript.friendly_on_line(world, from, to, shooter),
		"the off-centre real APC authored hull must block beyond combat_hit_radius"
	)
	apc.free()

	var aircraft := ATOrniScene.instantiate()
	root.add_child(aircraft)
	aircraft.owner_player_id = 1
	aircraft.global_position = Vector3(5.0, 4.0, 0.0)
	await physics_frame
	_expect(
		not FriendlyLineOracle.friendly_on_line(
			world, Vector3(0.0, 1.0, 0.0), Vector3(10.0, 1.0, 0.0), shooter
		),
		"the aircraft-above-ground old-ray precondition must be clear"
	)
	_expect(
		not FriendlyLineOracle.friendly_on_line(
			world, Vector3(0.0, 0.0, 0.0), Vector3(10.0, 5.0, 0.0), shooter
		),
		"the ground-friendly climbing old-ray oracle must stay clear"
	)
	_expect(
		not CombatLineOfFireScript.friendly_on_line(
			world, Vector3(0.0, 1.0, 0.0), Vector3(10.0, 1.0, 0.0), shooter
		),
		"a real aircraft above a ground line must not form an infinite column"
	)
	aircraft.global_position = Vector3(5.0, 2.5, 0.0)
	await physics_frame
	_expect(
		FriendlyLineOracle.friendly_on_line(
			world, Vector3(0.0, 2.5, 0.0), Vector3(10.0, 2.5, 0.0), shooter
		),
		"the actual-aircraft-hit line must begin with a real collider hit"
	)
	_expect(
		CombatLineOfFireScript.friendly_on_line(
			world, Vector3(0.0, 2.5, 0.0), Vector3(10.0, 2.5, 0.0), shooter
		),
		"a line through the real aircraft hull centre must block"
	)
	aircraft.free()

	var ground_friend := Doubles.PhysicsCombatTarget.new(Vector3(5.0, 0.0, 0.0), 1.0)
	ground_friend.owner_player_id = 1
	ground_friend.add_to_group(&"sim_units")
	root.add_child(ground_friend)
	await physics_frame
	_expect(
		not FriendlyLineOracle.friendly_on_line(
			world, Vector3(0.0, 0.0, 0.0), Vector3(10.0, 5.0, 0.0), shooter
		),
		"the ground-friendly climbing old-ray oracle must stay clear"
	)
	_expect(
		not CombatLineOfFireScript.friendly_on_line(
			world, Vector3(0.0, 0.0, 0.0), Vector3(10.0, 5.0, 0.0), shooter
		),
		"a real 3D climb over a ground friendly must not be horizontally blocked"
	)

	var blocker := Doubles.PhysicsBuildingBlocker.new(Vector3(5.7, 0.0, 0.0), 0.3)
	root.add_child(blocker)
	ground_friend.global_position = Vector3(6.2, 0.0, 0.0)
	ground_friend.authoritative_position = ground_friend.global_position
	await physics_frame
	_expect(
		FriendlyLineOracle.friendly_on_line(
			world, Vector3.ZERO, Vector3(10.0, 0.0, 0.0), shooter
		),
		"the entry-before-blocker old-ray oracle must hit the friendly first"
	)
	_expect(
		CombatLineOfFireScript.friendly_on_line(
			world, Vector3.ZERO, Vector3(10.0, 0.0, 0.0), shooter
		),
		"a friendly hull entry before a blocker must win even when its centre is behind it"
	)
	blocker.free()
	var before_building := Doubles.PhysicsBuildingBlocker.new(Vector3(6.0, 0.0, 0.0), 0.5)
	ground_friend.global_position = Vector3(3.0, 0.0, 0.0)
	ground_friend.authoritative_position = ground_friend.global_position
	root.add_child(before_building)
	await physics_frame
	_expect(
		FriendlyLineOracle.friendly_on_line(world, Vector3.ZERO, Vector3(10.0, 0.0, 0.0), shooter),
		"the friendly-before-building old-ray oracle must hit the friendly first"
	)
	_expect(
		CombatLineOfFireScript.friendly_on_line(world, Vector3.ZERO, Vector3(10.0, 0.0, 0.0), shooter),
		"a friendly wholly before a building must still block"
	)
	before_building.free()
	var before_terrain := PhysicsCliff.new(Vector3(6.0, 0.0, 0.0), Vector3(1.0, 3.0, 3.0))
	root.add_child(before_terrain)
	await physics_frame
	_expect(
		FriendlyLineOracle.friendly_on_line(world, Vector3.ZERO, Vector3(10.0, 0.0, 0.0), shooter),
		"the friendly-before-terrain old-ray oracle must hit the friendly first"
	)
	_expect(
		CombatLineOfFireScript.friendly_on_line(world, Vector3.ZERO, Vector3(10.0, 0.0, 0.0), shooter),
		"a friendly wholly before terrain must still block"
	)
	before_terrain.free()

	# A combat-ignore building is pierced by both the independent old ray and
	# the static-limit ray, so the friendly behind it remains a real blocker.
	var ignored_building := Doubles.PhysicsBuildingBlocker.new(Vector3(4.0, 0.0, 0.0), 0.5)
	ignored_building.set_meta("combat_ignore", true)
	root.add_child(ignored_building)
	ground_friend.global_position = Vector3(7.0, 0.0, 0.0)
	ground_friend.authoritative_position = ground_friend.global_position
	await physics_frame
	_expect(
		FriendlyLineOracle.friendly_on_line(world, Vector3.ZERO, Vector3(10.0, 0.0, 0.0), shooter),
		"the combat-ignore building oracle must pierce to the friendly"
	)
	_expect(
		CombatLineOfFireScript.friendly_on_line(world, Vector3.ZERO, Vector3(10.0, 0.0, 0.0), shooter),
		"a combat-ignore blocker before a friendly must not limit the hull verdict"
	)
	ignored_building.free()
	ground_friend.free()

	var crowd_blocker := PhysicsCliff.new(Vector3(5.5, 0.0, 0.0), Vector3(0.5, 3.0, 3.0))
	root.add_child(crowd_blocker)
	var enemies: Array[Node] = []
	for index in 9:
		var enemy := Doubles.PhysicsCombatTarget.new(Vector3(0.8 + index * 0.5, 0.0, 0.0), 0.2)
		enemy.owner_player_id = 2
		enemy.add_to_group(&"sim_units")
		root.add_child(enemy)
		enemies.append(enemy)
	var rear_friend := Doubles.PhysicsCombatTarget.new(Vector3(7.0, 0.0, 0.0), 0.8)
	rear_friend.owner_player_id = 1
	rear_friend.add_to_group(&"sim_units")
	root.add_child(rear_friend)
	await physics_frame
	await physics_frame
	var crowd_excludes: Array[RID] = [shooter.get_rid(), rear_friend.get_rid()]
	for enemy in enemies:
		crowd_excludes.append((enemy as CollisionObject3D).get_rid())
	_expect(
		CombatLineOfFireScript._first_obstruction_distance(
			world, Vector3.ZERO, Vector3(9.5, 0.0, 0.0), crowd_excludes
		) < INF,
		"the crowd setup must leave the terrain blocker visible after normal body RID exclusion"
	)
	_expect(
		not FriendlyLineOracle.friendly_on_line(
			world, Vector3.ZERO, Vector3(10.0, 0.0, 0.0), shooter
		),
		"the nine-enemy crowd old-ray oracle must exhaust without a friendly hit"
	)
	_expect(
		not CombatLineOfFireScript.friendly_on_line(world, Vector3.ZERO, Vector3(10.0, 0.0, 0.0), shooter),
		"nine enemy bodies cannot consume the static ray's eight pierces before its blocker"
	)
	for enemy in enemies:
		enemy.free()
	rear_friend.free()
	crowd_blocker.free()

	# Both public turret routes pass ignored target identity down to the helper.
	var attacker = UnitScene.instantiate()
	attacker.config_id = &"ATAPC"
	root.add_child(attacker)
	attacker.replace_visual_scene(ATAPCModelScene)
	attacker.owner_player_id = 1
	var ignored_target := Doubles.PhysicsCombatTarget.new(
		Vector3(attacker.combat_turrets[0].peek_emission()["position"]) \
		+ Vector3(attacker.combat_turrets[0].peek_emission()["direction"]) * 3.0, 1.0
	)
	ignored_target.owner_player_id = 1
	ignored_target.add_to_group(&"sim_units")
	root.add_child(ignored_target)
	await physics_frame
	var turret = attacker.combat_turrets[0]
	var ignored_origin: Vector3 = turret.peek_emission()["position"]
	_expect(
		not FriendlyLineOracle.friendly_on_line(
			world, ignored_origin, ignored_target.combat_aim_position(), attacker, [ignored_target]
		),
		"the ignored-friendly-target old-ray oracle must exclude the deliberately attacked body"
	)
	_expect(
		not turret.friendly_blocks_fire(ignored_target, attacker),
		"friendly_blocks_fire must ignore an intentionally attacked friendly target"
	)
	_expect(
		not turret.friendly_blocks_fire_from(
			Vector3(turret.peek_emission()["position"]), ignored_target, attacker
		),
		"friendly_blocks_fire_from must ignore the same friendly target"
	)
	ignored_target.free()
	attacker.free()
	shooter.free()


## The reposition used to require the line to stay blocked for a whole
## uninterrupted second. In a real crowd it never does: ten soldiers shuffling
## shoulder to shoulder clear and re-block the same line several times a second,
## which pinned the counter at zero and left everyone standing in a formation
## built for the previous target.
func _test_flickering_block_still_repositions() -> void:
	var attacker = UnitScene.instantiate()
	attacker.config_id = &"ATAPC"
	root.add_child(attacker)
	attacker.replace_visual_scene(ATAPCModelScene)
	attacker.owner_player_id = 1
	var turret = attacker.combat_turrets[0]
	var forward: Vector3 = Vector3(turret.peek_emission()["direction"])
	forward.y = 0.0
	forward = forward.normalized()
	var ground: Vector3 = attacker.global_position + forward * 8.0
	_expect(attacker.command_attack(ground), "the attack-ground order must be accepted")
	var order = attacker.combat()._attack_order
	var home: Vector3 = attacker.global_position

	var delta := 1.0 / 60.0
	for frame in 600:
		# Blocked on two frames out of three: never a full second in a row, but
		# unmistakably a line this unit cannot shoot along.
		order.hold_firing_position(frame % 3 != 0, ground, turret, delta)
		attacker.global_position = home
		if attacker.has_active_move_order():
			break
	_expect(
		attacker.has_active_move_order(),
		"an intermittently blocked line must still send the unit to a clear slot"
	)

	attacker.free()
