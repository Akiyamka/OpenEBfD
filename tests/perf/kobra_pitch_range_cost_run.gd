extends SceneTree

const LegacyRulesFixture := preload("res://tests/support/legacy_rules_fixture.gd")
const Doubles := preload("res://tests/combat/support/combat_doubles.gd")
const UnitScene := preload("res://scenes/units/unit.tscn")
const NAMES := {0: "INVALID", 1: "TOO_CLOSE", 2: "IN_RANGE", 3: "TOO_FAR"}
const MODELS := {
	&"ORKobra": "res://assets/converted/models/OR_Kobra_H0/OR_Kobra_H0.scn",
	&"ATMongoose": "res://assets/converted/models/AT_mongoose_H0/AT_mongoose_H0.scn",
	&"ATMinotaurus": "res://assets/converted/models/AT_minotaurus_H0/AT_minotaurus_H0.scn",
	&"ORLaserTank": "res://assets/converted/models/OR_Lasertank_H0/OR_Lasertank_H0.scn",
	&"ATAPC": "res://assets/converted/models/AT_APC_H0/AT_APC_H0.scn",
}

const ORKobraModelScene := preload("res://assets/converted/models/OR_Kobra_H0/OR_Kobra_H0.scn")
const CALLS := 2000
const SUBS := 9
const PAIRS := 7

var _label := ""
var _sub := 300


class Arm:
	var owner
	var module
	var target
	var radial: Vector3
	var lateral: Vector3
	var origin: Vector3
	var r0 := 0.0
	var moving := false
	var n := 0

	func step() -> void:
		if moving:
			var phase := n % 40
			var s := float(phase if phase <= 20 else 40 - phase)
			target.global_position = origin + radial * (r0 + 0.02 * s) + lateral * (0.01 * s)
		n += 1
		module.advance(0.04)


func _initialize() -> void:
	LegacyRulesFixture.install(root)
	await process_frame
	_assert_instrumented_servo_pair()
	_assert_single_pass_servo_shape()
	_label = OS.get_environment("AP14_LABEL")
	var mode := OS.get_environment("AP14_MODE")
	if mode == "classification":
		_classification()
		quit()
		return
	var head := _script("/ap14_head/unit_combat.gd")
	var tree := _script("res://scripts/units/unit_combat.gd")
	if mode == "single":
		_single(head, tree)
	elif mode == "k20":
		_group(head, tree, "K20", [[&"ORKobra", 20]], 1.3, 20.0, 800.0)
	elif mode == "mix100":
		_group(head, tree, "MIX100", [[&"ATMongoose", 25], [&"ATMinotaurus", 25], [&"ORLaserTank", 25], [&"ATAPC", 25]], 45.0, 30.0, 5500.0)
	quit()


func _assert_single_pass_servo_shape() -> void:
	var source := FileAccess.get_file_as_string("res://scripts/combat/combat_turret.gd")
	var prepare := source.split("func ordered_tracking_yaw(", 1)[1].split(
		"\nfunc track_ordered_yaw(", 1
	)[0]
	var servo := source.split("func track_ordered_yaw(", 1)[1].split(
		"\nfunc _turn_yaw_toward(", 1
	)[0]
	assert(prepare.count("peek_emission()") == 1,
		"tracking preparation must read one tick-owned emission")
	assert(servo.count("peek_emission()") == 0 and servo.count("atan2(") == 0,
		"the prepared-yaw servo must not recompute a bearing")
	assert(servo.count("_apply_aim_transforms()") == 1,
		"the prepared-yaw servo must repaint exactly once after its step")
	assert(servo.find("_turn_axis(") < servo.find("_apply_aim_transforms()"),
		"the one repaint must follow the authored yaw step")


func _assert_instrumented_servo_pair() -> void:
	var instrumented := GDScript.new()
	instrumented.source_code = """
extends "res://scripts/combat/combat_turret.gd"
var emission_reads := 0
var repaint_calls := 0
func peek_emission() -> Dictionary:
	emission_reads += 1
	return super.peek_emission()
func _apply_aim_transforms() -> void:
	repaint_calls += 1
	super._apply_aim_transforms()
"""
	assert(instrumented.reload() == OK,
		"the instrumented turret must compile before its count is trusted")
	var owner = _make_kobra(Vector3(-500.0, 0.0, 0.0))
	var original = owner.combat()._active_turrets()[0]
	var counted = instrumented.new()
	assert(counted.configure(&"ORKobraDeployedGun"),
		"the count control needs a real deployed Kobra weapon definition")
	assert(counted.bind_model(original._model_root, original.weapon_index()),
		"the count control needs a bound real Kobra pivot")
	var forward: Vector3 = original.peek_emission()["direction"]
	forward.y = 0.0
	var point: Vector3 = owner.simulation_position() \
		+ forward.normalized().rotated(Vector3.UP, deg_to_rad(20.0)) * 1.5
	counted.emission_reads = 0
	counted.repaint_calls = 0
	var yaw: float = counted.ordered_tracking_yaw(point)
	assert(not is_inf(yaw) and counted.emission_reads == 1 \
		and counted.repaint_calls == 0,
		"one admitted candidate must prepare yaw from one emission and no repaint")
	counted.track_ordered_yaw(yaw, 0.04)
	assert(counted.emission_reads == 1 and counted.repaint_calls == 1,
		"the prepared-yaw servo must read no extra emission and repaint exactly once")
	counted.unbind_model()
	owner.free()


func _script(path: String) -> GDScript:
	var s := GDScript.new()
	s.source_code = FileAccess.get_file_as_string(path)
	if s.reload() != OK:
		push_error("reload failed " + path)
	return s


func _arm(script: GDScript, id: StringName, pos: Vector3, r0: float, bearing: float, moving: bool) -> Arm:
	var a := Arm.new()
	var u = UnitScene.instantiate()
	u.config_id = id
	u.position = pos
	root.add_child(u)
	u.replace_visual_scene(load(MODELS[id]))
	if id == &"ORKobra":
		u.deploy()
		u.finish_deployment(true)
	a.owner = u
	a.module = script.new()
	a.module.configure(u)
	var tur = u.combat()._active_turrets()[0]
	tur.reset_aim()
	var f := Vector3(tur.peek_emission()["direction"])
	f.y = 0.0
	f = f.normalized()
	a.radial = f.rotated(Vector3.UP, deg_to_rad(bearing))
	a.lateral = a.radial.rotated(Vector3.UP, PI * 0.5)
	a.origin = u.simulation_position()
	a.r0 = r0
	a.moving = moving
	a.target = Doubles.PhysicsCombatTarget.new(a.origin + a.radial * r0)
	a.target.owner_player_id = 2
	root.add_child(a.target)
	if not a.module.command_attack(a.target):
		push_error("command_attack failed")
	if tur._unit_geometry == null or not tur.has_independent_yaw() \
	or is_inf(tur.ordered_tracking_yaw(a.target.global_position)):
		push_error("measured arm has no eligible tracking weapon")
	return a


func _batch(arms: Array, n: int) -> float:
	var start := Time.get_ticks_usec()
	for i in n:
		for a in arms:
			a.step()
	return float(Time.get_ticks_usec() - start) / float(n)


func _assert_pair(head: Arm, tree: Arm) -> void:
	var htur = head.owner.combat()._active_turrets()[0]
	var ttur = tree.owner.combat()._active_turrets()[0]
	var he: Vector3 = htur.peek_emission()["position"] - head.owner.simulation_position()
	var te: Vector3 = ttur.peek_emission()["position"] - tree.owner.simulation_position()
	var target_delta: float = head.target.global_position.distance_to(tree.target.global_position) \
		if head.owner.simulation_position() == tree.owner.simulation_position() \
		else (head.target.global_position - head.owner.simulation_position()).distance_to(
			tree.target.global_position - tree.owner.simulation_position()
		)
	var selected_yaw: float = ttur.ordered_tracking_yaw(tree.target.global_position)
	if he.distance_to(te) > 0.00001 or target_delta > 0.0001 \
	or is_inf(selected_yaw):
		push_error("paired owners differ or no leader: emission %.8f target %.8f yaw %s" % [
			he.distance_to(te), target_delta, selected_yaw
		])


func _vote(name: String, h: Array, t: Array, sub: int, ceiling: float) -> void:
	var lines := []
	var deltas: Array[float] = []
	for p in 7:
		var hv: Array[float] = []
		var tv: Array[float] = []
		for s in 9:
			if (p + s) % 2 == 0:
				hv.append(_batch(h, sub))
				tv.append(_batch(t, sub))
			else:
				tv.append(_batch(t, sub))
				hv.append(_batch(h, sub))
		hv.sort()
		tv.sort()
		deltas.append(tv[4] - hv[4])
		lines.append("%.1f/%.1f/%+.1f" % [hv[4], tv[4], tv[4] - hv[4]])
	var within := 0
	for d in deltas:
		if d <= ceiling:
			within += 1
	var sorted := deltas.duplicate()
	sorted.sort()
	print("%s %s H/T/d: %s | median %+.1f min %+.1f max %+.1f <=%.0f: %d/7" % [
		_label, name, " ".join(lines), sorted[3], sorted[0], sorted[6], ceiling, within])


func _state(a: Arm) -> String:
	var tur = a.owner.combat()._active_turrets()[0]
	var d := Vector3(tur.peek_emission()["direction"])
	var to: Vector3 = a.target.global_position - tur._aim_origin()
	return "%s scan_active=%s herr=%+.2f" % [NAMES[tur.target_range(a.target)], tur._idle_scan_active,
		rad_to_deg(angle_difference(atan2(d.x, d.z), atan2(to.x, to.z)))]


func _single(head: GDScript, tree: GDScript) -> void:
	var x := 0.0
	var specs := [
		["kobra-fixed2.5", &"ORKobra", 2.5, 0.0, false, 40.0],
		["kobra-fixed1.5", &"ORKobra", 1.5, 0.0, false, 40.0],
		["kobra-moving", &"ORKobra", 1.3, 20.0, true, 40.0],
		["mongoose-moving", &"ATMongoose", 45.0, 30.0, true, 75.0],
		["minotaurus-moving", &"ATMinotaurus", 45.0, 30.0, true, 75.0],
		["lasertank-moving", &"ORLaserTank", 45.0, 30.0, true, 75.0],
		["atapc-moving", &"ATAPC", 45.0, 30.0, true, 75.0],
	]
	for spec in specs:
		var h := _arm(head, spec[1], Vector3(x, 0, 0), spec[2], spec[3], spec[4])
		var t := _arm(tree, spec[1], Vector3(x, 0, 60.0), spec[2], spec[3], spec[4])
		_assert_pair(h, t)
		_batch([h], 2000)
		_batch([t], 2000)
		print("%s %s warm: H %s | T %s" % [_label, spec[0], _state(h), _state(t)])
		if _label != "warm":
			_vote(spec[0], [h], [t], _sub, spec[5])
		x += 120.0
	if _label == "warm":
		return
	var h1 := _arm(head, &"ORKobra", Vector3(x, 0, 0), 1.3, 20.0, true)
	var h2 := _arm(head, &"ORKobra", Vector3(x, 0, 60.0), 1.3, 20.0, true)
	_batch([h1], 2000)
	_batch([h2], 2000)
	_vote("HH-kobra-moving", [h1], [h2], _sub, 20.0)
	var m1 := _arm(head, &"ATMongoose", Vector3(x + 120.0, 0, 0), 45.0, 60.0, true)
	var m2 := _arm(head, &"ATMongoose", Vector3(x + 120.0, 0, 60.0), 45.0, 60.0, true)
	_batch([m1], 2000)
	_batch([m2], 2000)
	_vote("HH-mongoose-moving", [m1], [m2], _sub, 20.0)


func _group(head: GDScript, tree: GDScript, name: String, counts: Array, r0: float, bearing: float, ceiling: float) -> void:
	var hs: Array = []
	var ts: Array = []
	var i := 0
	for spec in counts:
		for c in int(spec[1]):
			var owner_position := Vector3((i % 20) * 120.0, 0, floor(i / 20.0) * 120.0)
			var h := _arm(head, spec[0], owner_position, r0, bearing, true)
			var t := _arm(tree, spec[0], owner_position, r0, bearing, true)
			_assert_pair(h, t)
			hs.append(h)
			ts.append(t)
			i += 1
	var start := Time.get_ticks_usec()
	_batch(hs, 2000)
	_batch(ts, 2000)
	var tracked := 0
	for a in ts:
		if not a.owner.combat()._active_turrets()[0]._idle_scan_active:
			tracked += 1
	print("%s %s units=%d warm %.1fs tree_selected_not_scanning=%d sample H %s | T %s" % [
		_label, name, hs.size(), float(Time.get_ticks_usec() - start) / 1e6, tracked, _state(hs[0]), _state(ts[0])])
	if tracked != ts.size():
		push_error("measured group contains a nontracking tree unit")
	if _label != "warm":
		_vote(name + "-per-tick-us", hs, ts, 300, ceiling)


func _make_kobra(pos: Vector3):
	var kobra = UnitScene.instantiate()
	kobra.config_id = &"ORKobra"
	kobra.position = pos
	root.add_child(kobra)
	kobra.replace_visual_scene(ORKobraModelScene)
	kobra.deploy()
	kobra.finish_deployment(true)
	return kobra


func _class_batch(turret, target) -> float:
	var start := Time.get_ticks_usec()
	for i in CALLS:
		turret.target_range(target)
	return float(Time.get_ticks_usec() - start) / float(CALLS)


func _class_arm(turret, target) -> float:
	var samples: Array[float] = []
	for s in SUBS:
		samples.append(_class_batch(turret, target))
	samples.sort()
	return samples[SUBS / 2]


func _classification() -> void:
	var label := OS.get_environment("AP14_LABEL")
	var src := FileAccess.get_file_as_string("/ap14_head/combat_turret.gd")
	var stripped := src.replace("class_name CombatTurret\n", "")
	if stripped == src:
		push_error("class_name not stripped")
		return
	var head_script := GDScript.new()
	head_script.source_code = stripped
	var err := head_script.reload()
	if err != OK:
		push_error("head reload failed %d" % err)
		return
	var ka = _make_kobra(Vector3.ZERO)
	var tree_turret = ka.combat()._active_turrets()[0]
	var kb = _make_kobra(Vector3(20, 0, 0))
	var b_turret = kb.combat()._active_turrets()[0]
	var head_turret = head_script.new()
	head_turret.configure(&"ORKobraDeployedGun")
	head_turret.bind_model(b_turret._model_root, b_turret.weapon_index())
	tree_turret.reset_aim()
	var fwd := Vector3(tree_turret.peek_emission()["direction"])
	fwd.y = 0.0
	fwd = fwd.normalized()
	var ta := Doubles.FakeCombatTarget.new(&"Heavy")
	ta.position = ka.simulation_position() + fwd * 2.5
	var tb := Doubles.FakeCombatTarget.new(&"Heavy")
	tb.position = kb.simulation_position() + fwd * 2.5
	var ea: Vector3 = Vector3(tree_turret.peek_emission()["position"]) - ka.simulation_position()
	var eb: Vector3 = Vector3(head_turret.peek_emission()["position"]) - kb.simulation_position()
	print("%s equal-start: tree_geom=%s head_geom=%s emission_delta=%s tree=%s head=%s" % [
		label, tree_turret._unit_geometry != null, head_turret._unit_geometry != null, (ea - eb).length(),
		NAMES[tree_turret.target_range(ta)], NAMES[head_turret.target_range(tb)]])
	if tree_turret._unit_geometry == null or head_turret._unit_geometry == null \
	or (ea - eb).length() > 0.00001 \
	or tree_turret.target_range(ta) != 1 or head_turret.target_range(tb) != 2:
		push_error("classification positive control failed")
		return
	for i in CALLS:
		tree_turret.target_range(ta)
		head_turret.target_range(tb)
	var deltas: Array[float] = []
	var lines := []
	for p in PAIRS:
		var h := 0.0
		var t := 0.0
		if p % 2 == 0:
			h = _class_arm(head_turret, tb)
			t = _class_arm(tree_turret, ta)
		else:
			t = _class_arm(tree_turret, ta)
			h = _class_arm(head_turret, tb)
		deltas.append(t - h)
		lines.append("H=%.2f T=%.2f d=%+.2f" % [h, t, t - h])
	var within := 0
	for d in deltas:
		if d <= 5.0:
			within += 1
	print("%s pairs: %s" % [label, " | ".join(lines)])
	print("%s within+5us: %d/7" % [label, within])
	var kc = _make_kobra(Vector3(40, 0, 0))
	var c_turret = kc.combat()._active_turrets()[0]
	var head_control = head_script.new()
	head_control.configure(&"ORKobraDeployedGun")
	head_control.bind_model(c_turret._model_root, c_turret.weapon_index())
	var tc := Doubles.FakeCombatTarget.new(&"Heavy")
	tc.position = kc.simulation_position() + fwd * 2.5
	for i in CALLS:
		head_control.target_range(tc)
	var control_deltas: Array[float] = []
	for p in PAIRS:
		var first: float = _class_arm(head_turret, tb) if p % 2 == 0 \
			else _class_arm(head_control, tc)
		var second: float = _class_arm(head_control, tc) if p % 2 == 0 \
			else _class_arm(head_turret, tb)
		control_deltas.append(second - first)
	control_deltas.sort()
	print("%s head/head median delta: %+.2f us" % [label, control_deltas[3]])
	if absf(control_deltas[3]) > 3.0:
		push_error("classification HEAD/HEAD control exceeds 3 us")
	head_control.unbind_model()
	kc.free()
	head_turret.unbind_model()
	ka.free()
	kb.free()
