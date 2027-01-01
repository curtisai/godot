extends SceneTree
# Windowed N=4. Let the scene start processing, then drive real GPU chunks
# directly so each job can be checked at precise boundaries without vsync.

const Pattern = preload("res://scripts/nested/nested_pattern.gd")
const PERIOD := 35328
var game
var hud
var engine
var failed := false


func _initialize() -> void:
	_run.call_deferred()


func _check(ok: bool, label: String) -> void:
	if not ok:
		printerr("FAIL: ", label)
		failed = true


func _snapshot() -> PackedByteArray:
	var renderer = game.board_view._renderer
	return renderer._rd.buffer_get_data(renderer._field)


func _finish() -> void:
	var start := Time.get_ticks_msec()
	var remaining := PERIOD - int(engine.get_micro_generation()) % PERIOD
	for i in remaining / 64:
		engine.process_chunk()
	print("Ran %d micro-generations in %d ms: " % [remaining, Time.get_ticks_msec() - start], hud._state_label.text)
	_check(_snapshot() == engine.get_packed_field_copy(), "renderer matches completed GPU field")


func _enter() -> void:
	hud._nested_button.pressed.emit()
	engine = game._engine
	_check(not engine.is_busy() and game.timer.is_stopped(), "transition suspends both clocks")
	await create_timer(1.0).timeout
	_check(engine.is_busy() and engine.get_micro_generation() > 0, "automatic priming")
	engine.auto_process = false
	_check(hud._nested_progress.visible and hud._nested_progress.value > 0 and "priming" in hud._state_label.text, "prime progress")
	_check(hud._start_button.disabled and hud._stop_button.disabled and hud._step_forward_button.disabled
		and not hud._reset_button.disabled and not hud._nested_button.disabled, "prime controls")
	_check(hud._revert_button.disabled and hud._step_backward_button.disabled and not hud._speed_slider.editable, "history and speed locked")


func _run() -> void:
	game = preload("res://scenes/main.tscn").instantiate()
	root.add_child(game)
	hud = game.hud
	hud._nested_type_selector.select(1)
	hud._nested_type_selector.item_selected.emit(1)
	await process_frame
	hud._grid.select(0)
	hud._grid.item_selected.emit(0)
	hud._speed_slider.value = 13
	var cells: Array[Vector2i] = [Vector2i.LEFT, Vector2i.ZERO, Vector2i.RIGHT]
	game.model.load_pattern(cells)
	await _enter()
	if not failed:
		_playback()
		hud._nested_button.pressed.emit()
		await create_timer(1.0).timeout
		_check(game.model.get_live_cells() == [Vector2i(-1,-2), Vector2i(-1,-1), Vector2i(-1,0)], "exit keeps last vertical blinker")
		_check(game.model.generation() == 0 and game.model.history_length() == 1 and game.timer.is_stopped(), "fresh timeline")
		_check(hud._speed_slider.editable and hud._speed_label.text == "Speed: 13 gen/s"
			and not hud._nested_progress.visible and not hud._grid.disabled and not hud._pattern_buttons[0].disabled, "regular HUD")
		hud._step_forward_button.pressed.emit()
		hud._revert_button.pressed.emit()
		_check(not game.timer.is_stopped(), "regular reverse started")
		await _enter()
		_finish()
		_check(engine.is_primed() and engine.is_busy() and not hud._stop_button.disabled
			and "playing" in hud._state_label.text, "reverse enters forward playback")
		hud._reset_button.pressed.emit()
		hud._nested_button.pressed.emit()
		await create_timer(1.0).timeout
		_check(not hud._start_button.disabled and not is_instance_valid(engine), "exit while re-priming")
	game.free()
	print("Nested playback: ", "FAIL" if failed else "PASS")
	quit(1 if failed else 0)


func _playback() -> void:
	var initial: Array[bool] = engine.get_meta_bits()
	var vertical := Pattern.next_meta_bits(initial, 4)
	var raw := _snapshot()
	_finish()
	_check(engine.is_primed() and not engine.is_busy() and not hud._start_button.disabled
		and not hud._step_forward_button.disabled and "ready" in hud._state_label.text, "ready after priming")
	hud._step_forward_button.pressed.emit()
	_check(hud._step_forward_button.disabled and hud._start_button.disabled, "single step in flight")
	_finish()
	_check(engine.get_meta_bits() == vertical and not engine.is_busy() and "meta-gen 1" in hud._state_label.text, "single step rotates once")
	var completed := _snapshot()
	hud._start_button.pressed.emit()
	for i in 138:
		engine.process_chunk()
	hud._stop_button.pressed.emit()
	engine.process_chunk()
	_check(engine.is_paused() and engine.get_micro_generation() == 2 * PERIOD + PERIOD / 4
		and hud._nested_progress.value == 25 and "paused" in hud._state_label.text, "pause preserves quarter step")
	_check(not hud._start_button.disabled and hud._step_forward_button.disabled and _snapshot() == completed, "partial field hidden")
	hud._start_button.pressed.emit()
	_finish()
	_check(engine.get_meta_bits() == initial and engine.is_busy() and "meta-gen 2" in hud._state_label.text, "resume chains next step")
	_finish()
	_check(engine.get_meta_bits() == vertical and engine.is_busy(), "continuous playback")
	engine.process_chunk()
	hud._reset_button.pressed.emit()
	_check(engine.get_micro_generation() == 0 and engine.get_meta_bits() == initial and _snapshot() == raw
		and engine.is_busy() and not engine.is_primed() and hud._nested_progress.value == 0, "reset restores raw field and re-primes")
	_finish()
	_check(not engine.is_busy() and not hud._start_button.disabled and "meta-gen 0" in hud._state_label.text, "reset clears autoplay")
	hud._start_button.pressed.emit()
	_finish()
	engine.process_chunk()
