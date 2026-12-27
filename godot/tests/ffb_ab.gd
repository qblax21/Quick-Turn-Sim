# SPDX-License-Identifier: Apache-2.0
# D-201: the blind A/B test's plan. Every variant appears once, the changed
# value differs from the preset's, the order and the sides depend on the
# seed (so they are not the same every time), and gain goes both ways.
#   godot --headless --path godot --script res://tests/ffb_ab.gd
extends SceneTree

const FfbAb := preload("res://scripts/ffb_ab.gd")


func _initialize() -> void:
	var fails := PackedStringArray()
	var base := {"gain": 0.26, "damping_nm_s_per_rad": 0.03, "lowpass_cutoff_hz": 60.0, "road_feel": 1.0, "friction_nm": 0.0}
	var a: Array = FfbAb.plan(base, 1)
	if a.size() != FfbAb.VARIANTS.size():
		fails.append("trials %d, expected %d" % [a.size(), FfbAb.VARIANTS.size()])
	var gains := []
	for t in a:
		if absf(t.variant - t.base) < 1e-6:
			fails.append("%s %s does not change the value" % [t.param, t.change])
		if t.param == "gain":
			gains.append(t.variant)
	if gains.size() != 2 or not (gains.min() < 0.26 and gains.max() > 0.26):
		fails.append("gain should go up once and down once: %s" % [gains])
	# Over many seeds both sides and several orders appear.
	var firsts := 0
	var orders := {}
	for seed in 50:
		var p: Array = FfbAb.plan(base, seed)
		for t in p:
			firsts += int(t.variant_first)
		orders[str(p.map(func(t): return t.param + t.change))] = true
	if firsts < 100 or firsts > 200:
		fails.append("variant first %d of 300 times: not blind" % firsts)
	if orders.size() < 10:
		fails.append("only %d orders in 50 seeds" % orders.size())
	if FfbAb.plan(base, 7) != FfbAb.plan(base, 7):
		fails.append("the same seed should give the same plan")
	if fails.is_empty():
		print("ffb ab: PASS (%d trials, %d orders in 50 seeds)" % [a.size(), orders.size()])
	else:
		for f in fails:
			print("ffb ab: FAIL ", f)
	quit(0 if fails.is_empty() else 1)
