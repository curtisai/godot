extends SceneTree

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


func _run() -> void:
	root.mode = Window.MODE_WINDOWED
	root.size = Vector2i(1280, 720)
	game = preload("res://scenes/main.tscn").instantiate()
	root.add_child(game)
	hud = game.hud
	hud._nested_type_selector.select(1)
	hud._nested_type_selector.item_selected.emit(1)
	hud._speed_slider.value = 13
	await process_frame
	for index in 3:
		await _playback(index)
		if failed:
			break
	game.free()
	print("Nested playback: ", "FAIL" if failed else "PASS")
	quit(1 if failed else 0)


func _playback(index: int) -> void:
	var n := 4 + 2 * index
	hud._grid.select(index)
	hud._grid.item_selected.emit(index)
	var cells: Array[Vector2i] = [Vector2i.LEFT, Vector2i.ZERO, Vector2i.RIGHT]
	game.model.load_pattern(cells)
	if index == 1:
		hud._start_button.pressed.emit()
	elif index == 2:
		hud._step_forward_button.pressed.emit()
		hud._revert_button.pressed.emit()
	hud._nested_button.pressed.emit()
	engine = game._engine
	_check(not engine.is_busy() and game.timer.is_stopped(), "transition suspends both clocks")
	await create_timer(1.0).timeout
	if index > 0:
		_check(engine.get_micro_generation() > 0 and not hud._stop_button.disabled, "playing entry")
		hud._reset_button.pressed.emit()
		await process_frame
	_check(engine.get_micro_generation() == 0 and not engine.is_busy()
		and not hud._start_button.disabled and not hud._step_forward_button.disabled, "ready without priming")
	_check(hud._revert_button.disabled and hud._step_backward_button.disabled and not hud._speed_slider.editable, "history and speed locked")
	if failed:
		return
	var initial: Array[bool] = engine.get_meta_bits()
	var raw := _snapshot()
	var previous := raw
	var texture = game.board_view._renderer._texture
	var image: PackedByteArray = texture.get_image().get_data()
	for tick in range(1, 4):
		hud._step_forward_button.pressed.emit()
		await RenderingServer.frame_post_draw
		await RenderingServer.frame_post_draw
		_check(engine.get_micro_generation() == tick and not engine.is_busy(), "exact single step")
		var current := _snapshot()
		_check(current != previous and current == engine.get_packed_field_copy(), "fresh GPU snapshot")
		previous = current
		var next: PackedByteArray = game.board_view._renderer._texture.get_image().get_data()
		_check(next != image, "displayed pixels changed")
		image = next
		_check(("sub-tick %d / 35,328" % tick) in hud._state_label.text
			and is_equal_approx(hud._nested_progress.value, tick * 100.0 / PERIOD), "sub-tick progress")
	hud._start_button.pressed.emit()
	_check(not hud._stop_button.disabled and hud._step_forward_button.disabled, "playing controls")
	await RenderingServer.frame_post_draw
	var start := Time.get_ticks_usec()
	var gen: int = engine.get_micro_generation()
	for frame in 30:
		await RenderingServer.frame_post_draw
		_check(engine.get_micro_generation() == gen + frame + 1, "one tick per drawn frame")
	print("N=%d 30 drawn frames %.2f ms/sub-tick" % [n, (Time.get_ticks_usec() - start) / 30000.0])
	hud._stop_button.pressed.emit()
	gen = engine.get_micro_generation()
	await process_frame
	await process_frame
	_check(engine.get_micro_generation() == gen and not hud._step_forward_button.disabled
		and _snapshot() == engine.get_packed_field_copy(), "stop preserves displayed tick")
	hud._start_button.pressed.emit()
	await RenderingServer.frame_post_draw
	hud._reset_button.pressed.emit()
	await process_frame
	await process_frame
	_check(engine.get_micro_generation() == 0 and engine.get_meta_bits() == initial and _snapshot() == raw
		and not engine.is_busy() and not engine.is_primed() and hud._nested_progress.value == 0, "reset stops at raw field")
	var expected: Array = game.regular_cells(initial)
	if n == 4:
		# Run the real GPU without drawing intermediate frames, then use the
		# UI for the last tick of each period, including the communication delay.
		for period in [1, 2]:
			hud._step_forward_button.pressed.emit()
			for chunk in PERIOD / 64 - 1:
				engine._dispatch(64)
			engine._dispatch(63)
			engine._generation += PERIOD - 1
			await process_frame
			await process_frame
			_check(engine.is_primed() and engine.get_micro_generation() == period * PERIOD
				and _snapshot() == engine.get_packed_field_copy(), "boundary snapshot")
			_check(("meta-gen %d" % (period - 1)) in hud._generation_label.text, "decoded generation")
		expected = [Vector2i(-1,-2), Vector2i(-1,-1), Vector2i(-1,0)]
	hud._start_button.pressed.emit()
	await RenderingServer.frame_post_draw
	hud._nested_button.pressed.emit()
	await create_timer(1.0).timeout
	_check(not is_instance_valid(engine) and game.model.get_live_cells() == expected, "exit keeps latest display")
	_check(game.model.generation() == 0 and game.model.history_length() == 1 and game.timer.is_stopped(), "fresh timeline")
	_check(hud._speed_slider.editable and hud._speed_label.text == "Speed: 13 gen/s"
		and not hud._nested_progress.visible and not hud._grid.disabled and not hud._pattern_buttons[0].disabled, "regular HUD")
