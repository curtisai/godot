extends SceneTree
# Run windowed. Drive chunks directly after checking automatic frame processing
# so benchmark times include submit/sync and decode, without frame pacing.

const Pattern = preload("res://scripts/nested/nested_pattern.gd")
const NestedEngine = preload("res://scripts/nested/nested_engine.gd")
const Life = preload("res://scripts/life_model.gd")
const PERIOD := 35328

var engine := NestedEngine.new()
var failed := false
var done := 0
var total := 0
var primes := 0
var cancellations := 0
var steps: Array = []


func _initialize() -> void:
	_run.call_deferred()


func _check(ok: bool, label: String) -> bool:
	if not ok:
		printerr("FAIL: ", label)
		failed = true
	return ok


func _run() -> void:
	root.add_child(engine)
	if DisplayServer.get_name() == "headless":
		var initial: Array[bool] = [true]
		_check(not engine.load_meta_bits(initial, 1), "unavailable device rejected")
		engine.start_step_meta()
		_check(not engine.is_busy(), "cannot start after failed load")
		engine.free()
		print("Headless device rejection: ", "FAIL" if failed else "PASS")
		quit(1 if failed else 0)
		return
	engine.progress.connect(_progress)
	engine.priming_completed.connect(func(): primes += 1)
	engine.job_cancelled.connect(func(): cancellations += 1)
	engine.meta_step_completed.connect(func(bits): steps.append(bits))
	print("GPU: ", RenderingServer.get_video_adapter_name(), ", 64 gens/chunk")
	if _kernel():
		await _jobs()
	if not failed:
		_blinker(4)
		_blinker(6)
		_blinker(8)
	engine.free()
	print("Nested engine: ", "FAIL" if failed else "PASS")
	quit(1 if failed else 0)


func _kernel() -> bool:
	# Partial workgroups in both axes, including word and workgroup crossings.
	const WORDS := 19
	const ROWS := 133
	var rng := RandomNumberGenerator.new()
	rng.seed = 42
	var live := {}
	for y in range(1, 45):
		for x in range(32, (WORDS - 1) * 32):
			if rng.randf() < 0.35:
				live[Vector2i(x, y)] = true
	# Cross word and row-block edges. An isolated cell must also stay
	# dead when its quiet block reuses the older ping-pong buffer.
	for x in range(255, 258):
		live[Vector2i(x, 96)] = true
	live[Vector2i(330, 117)] = true
	# A glider enters a previously quiet block across the corner at (128, 81).
	for cell in [Vector2i(1, 0), Vector2i(2, 1), Vector2i(0, 2), Vector2i(1, 2), Vector2i(2, 2)]:
		live[Vector2i(125, 78) + cell] = true
	for x in range(411, 414):
		live[Vector2i(x, ROWS - 2)] = true
	if not _check(engine._init_gpu(_pack(live, WORDS, ROWS), WORDS, ROWS), "GPU setup"):
		return false
	for generation in range(1, 7):
		live = Life.next_generation(live)
		for cell in live.keys():
			if cell.y < 1 or cell.y >= ROWS - 1 or cell.x < 32 or cell.x >= (WORDS - 1) * 32:
				live.erase(cell)
		engine._dispatch(1)
		if not _check(engine._read_current() == _pack(live, WORDS, ROWS), "CPU/GPU gen %d" % generation):
			return false
	print("GPU vs CPU: PASS (6 generations)")
	return true


func _pack(live: Dictionary, words: int, rows: int) -> PackedByteArray:
	var bytes := PackedByteArray()
	bytes.resize(words * rows * 4)
	for cell: Vector2i in live:
		bytes[cell.y * words * 4 + (cell.x >> 3)] |= 1 << (cell.x & 7)
	return bytes


func _progress(current: int, target: int) -> void:
	_check(current == done + 64 and target == total and current <= target, "job progress")
	done = current


func _finish(n: int) -> void:
	var remaining := total - done
	var start := Time.get_ticks_usec()
	var halfway := start
	for i in remaining / 64:
		engine.process_chunk()
		if done == PERIOD:
			halfway = Time.get_ticks_usec()
	var end := Time.get_ticks_usec()
	_check(done == total and not engine.is_busy(), "exact job completion")
	if remaining != total:
		return
	print("N=%d gens=%d %.3f s, %.5f ms/gen, last period %.3f s" % [
		n, total, (end - start) / 1e6, (end - start) / 1e3 / total,
		(end - (halfway if total == PERIOD * 2 else start)) / 1e6])


func _restored(count: int) -> void:
	_check(cancellations == count and not engine.is_busy() and not engine.is_paused(), "cancel signal/state")
	_check(not engine.is_primed() and engine.get_micro_generation() == 0, "reset generation")
	_check(engine.get_meta_bits() == [true], "reset display")


func _jobs() -> void:
	var initial: Array[bool] = [true]
	_check(not engine.load_meta_bits(initial, 0) and not engine.load_meta_bits(initial, 2), "invalid grids")
	if not _check(engine.load_meta_bits(initial, 1), "N=1 load"):
		return
	initial[0] = false
	_restored(0)
	total = PERIOD * 2
	engine.start_step_meta()
	await process_frame
	await process_frame
	engine.auto_process = false
	_check(done > 0 and engine.is_busy(), "automatic chunk")
	engine.pause()
	engine.cancel()
	_restored(1)
	done = 0
	total = PERIOD
	engine.start_priming()
	engine.process_chunk()
	engine.pause()
	engine.process_chunk()
	_check(engine.is_paused() and engine.is_busy() and done == 64 and engine.get_micro_generation() == 64, "pause")
	engine.resume()
	_finish(1)
	_check(primes == 1 and engine.is_primed() and engine.get_meta_bits() == [true], "prime display")
	done = 0
	engine.start_step_meta()
	_finish(1)
	_check(engine.get_micro_generation() == PERIOD * 2 and steps == [[false]], "primed step")
	_check(engine.get_meta_bits() == [false], "isolated death")
	engine.reset()
	_restored(1)
	done = 0
	total = PERIOD * 2
	engine.start_step_meta()
	engine.process_chunk()
	engine.reset()
	_restored(2)
	done = 0
	engine.start_step_meta()
	engine.process_chunk()
	engine.job_cancelled.connect(func(): engine.start_step_meta(), CONNECT_ONE_SHOT)
	_check(engine.load_meta_bits(initial, 1), "replace active field")
	_check(not engine.is_busy() and engine.get_meta_bits() == [false], "replacement starts idle")
	engine.progress.disconnect(_progress)
	var ticks := []
	engine.sub_tick_completed.connect(func(gen): ticks.append(gen))
	engine.start_micro_step(3)
	engine.process_chunk()
	engine.pause()
	engine.process_chunk()
	_check(ticks == [1] and engine.is_paused(), "micro job pauses after one tick")
	engine.resume()
	engine.process_chunk()
	engine.process_chunk()
	_check(ticks == [1, 2, 3] and not engine.is_busy() and not engine.is_primed(), "micro job completion")
	engine.progress.connect(_progress)


func _blinker(n: int) -> void:
	var c := n / 2 - 1
	var cells: Array[Vector2i] = [Vector2i(c - 1, c), Vector2i(c, c), Vector2i(c + 1, c)]
	var initial := Pattern.clip_to_meta_bits(cells, Vector2i.ZERO, n)
	var expected := Pattern.next_meta_bits(initial, n)
	var loaded: bool = engine.load_meta_bits(initial) if n == 8 else engine.load_meta_bits(initial, n)
	if not _check(loaded, "blinker load"):
		return
	steps.clear()
	done = 0
	total = PERIOD * 2
	engine.start_step_meta()
	_finish(n)
	_check(engine.is_primed() and engine.get_micro_generation() == total, "combined job")
	_check(steps == [expected] and engine.get_meta_bits() == expected, "decoded blinker")
	print("N=", n, " gen ", engine.get_micro_generation(), " live: ",
		Pattern.meta_bits_to_regular_cells(engine.get_meta_bits(), n))
	if "--bench-chunks" in OS.get_cmdline_user_args():
		# Continue the same field, timing submit/sync without another decode.
		for chunk in [64, 128, 256]:
			var start := Time.get_ticks_usec()
			for j in 2048 / chunk:
				engine._dispatch(chunk)
			var ms := (Time.get_ticks_usec() - start) / 1e3 / 2048
			print("N=%d chunk=%d %.5f ms/gen %.2f ms/chunk" % [n, chunk, ms, ms * chunk])
