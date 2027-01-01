extends SceneTree

const Field = preload("res://scripts/nested/nested_engine.gd")
const Renderer = preload("res://scripts/nested/nested_renderer.gd")
const View = preload("res://scripts/view_state.gd")
const Pattern = preload("res://scripts/nested/nested_pattern.gd")
const SIZE := Vector2(1280, 720)
var failed := false


func _initialize() -> void:
	_run.call_deferred()


func _check(ok: bool, message: String) -> bool:
	if not ok:
		printerr("FAIL: ", message)
		failed = true
	return ok


func _run() -> void:
	root.mode = Window.MODE_WINDOWED
	root.size = Vector2i(SIZE)
	var game = preload("res://scenes/main.tscn").instantiate()
	root.add_child(game)
	await process_frame
	for n: int in [4, 6, 8]:
		await _translation(n)
		if failed:
			break
		await _scene(game, n)
		if failed:
			break
	game.free()
	print("Nested Fast: ", "FAIL" if failed else "PASS")
	quit(1 if failed else 0)


func _translation(n: int) -> void:
	var bits: Array[bool] = []
	for i in n * n:
		bits.append((i + i / n) % 2 == 0)
	var fast := Renderer.new()
	var genuine := Renderer.new()
	var engine := Field.new()
	var loaded := engine.load_meta_bits(bits, n)
	var info := engine.get_field_info()
	var packed := engine.get_packed_field_copy()
	engine.free()
	if not _check(loaded and genuine.set_field(packed, info), "genuine reference"):
		return
	var start := Time.get_ticks_usec()
	if not _check(fast.set_meta_bits(bits, n), "translation"):
		return
	print("N=%d first translation %.2f ms, %d bytes" % [n, (Time.get_ticks_usec() - start) / 1e3, packed.size()])
	_check(fast._rd.buffer_get_data(fast._field) == packed, "every field bit including seams")
	var view := View.new()
	for center in [Vector2(1088,1088), Vector2(3136,1088), Vector2(2112,2112)]:
		view.zoom = 3.25
		view.pan = SIZE / 2 - center * view.zoom
		_check(fast.render_view(view, SIZE).get_image().get_data() ==
			genuine.render_view(view, SIZE).get_image().get_data(), "high zoom ON/OFF/seam")
	view.fit_rect(Rect2(Vector2.ZERO, Vector2(info.padded_size)), SIZE)
	var image := fast.render_view(view, SIZE).get_image()
	_check(image.get_data() == genuine.render_view(view, SIZE).get_image().get_data(), "fitted LOD")
	var contrast := 0.0
	var on := Vector2i(view.world_to_screen(Vector2(1088,1088)))
	var off := Vector2i(view.world_to_screen(Vector2(3136,1088)))
	for x in range(-6,6):
		for y in range(-6,6):
			var p := Vector2i(x,y)
			contrast += (image.get_pixelv(on + p).g - image.get_pixelv(off + p).g) / 144
	_check(contrast > 0.25, "fitted ON/OFF contrast")
	var times: Array[float] = []
	var update := 0.0
	var elapsed := 0.0
	for frame in 60:
		await process_frame
		for i in bits.size():
			bits[i] = not bits[i]
		start = Time.get_ticks_usec()
		_check(fast.set_meta_bits(bits, n), "flip all tiles")
		update += (Time.get_ticks_usec() - start) / 1e3
		_check(fast.render_view(view, SIZE) != null, "render")
		times.append((Time.get_ticks_usec() - start) / 1e3)
		elapsed += times.back()
		if frame == 0:
			_check(fast.render_view(view, SIZE).get_image().get_data() != image.get_data(), "LOD changed")
	times.sort()
	print("N=%d contrast %.3f update %.2f ms, with render mean %.2f p95 %.2f max %.2f ms" %
		[n, contrast, update / 60, elapsed / 60, times[56], times.back()])
	_check(fast._rd.buffer_get_data(fast._field) == packed, "exact after updates")


func _scene(game, n: int) -> void:
	var hud = game.hud
	var board = game.board_view
	var index := (n - 4) / 2
	hud._grid.select(index)
	hud._grid.item_selected.emit(index)
	hud._speed_slider.value = 1
	var cells: Array[Vector2i] = [Vector2i.LEFT, Vector2i.ZERO, Vector2i.RIGHT]
	if n == 4:
		cells.append(Vector2i(20,20))
	game.model.load_pattern(cells)
	if n == 6:
		hud._start_button.pressed.emit()
	if n == 8:
		hud._step_forward_button.pressed.emit()
		hud._step_forward_button.pressed.emit()
		hud._revert_button.pressed.emit()
	hud._nested_button.pressed.emit()
	if n == 4:
		_check(board._crop_n == 4 and hud._nested_type_selector.disabled, "crop")
		board.crop_confirmed.emit(Vector2i(-2,-2))
	_check(hud._nested_button.disabled and game.timer.is_stopped(), "entry lock")
	await create_timer(0.4).timeout
	_check(board._field_alpha > 0 and board._field_alpha < 1, "entry blend")
	await create_timer(0.5).timeout
	if not _check(game._fast != null and game._engine == null, "Fast without Life engine"):
		return
	var m = game._fast
	_check(hud._grid.disabled and hud._pattern_buttons[0].disabled and hud._nested_type_selector.disabled
		and hud._speed_slider.editable and not hud._view_all_button.disabled, "Fast controls")
	_check(board._field_size == Vector2.ONE * (2048*n + 128) and board.view.zoom < 1, "fit geometry")
	if n == 6:
		_check("Playing forward" in hud._state_label.text, "forward preserved")
	if n == 8:
		_check("Reverting" in hud._state_label.text and m.generation() == 2, "reverse preserved")
		game.timer.timeout.emit()
		_check(m.generation() == 1, "reverse uses cropped past")
	hud._reset_button.pressed.emit()
	var initial: Array[bool] = m.get_bits()
	_check(initial.count(true) == 3 and m.generation() == 0, "entry snapshot")
	hud._step_forward_button.pressed.emit()
	_check(m.get_bits() == Pattern.next_meta_bits(initial, n) and board._renderer._meta == m.get_bits()
		and not hud._step_backward_button.disabled, "step updates translated source")
	hud._step_backward_button.pressed.emit()
	_check(m.get_bits() == initial and m.generation() == 0, "step back")
	hud._speed_slider.value = 30
	hud._start_button.pressed.emit()
	await create_timer(0.25).timeout
	hud._stop_button.pressed.emit()
	_check(m.generation() >= 4 and game.timer.is_stopped() and is_equal_approx(game.timer.wait_time, 1.0/30), "30 gen/s clock")
	hud._revert_button.pressed.emit()
	await create_timer(0.45).timeout
	_check(m.generation() == 0 and game.timer.is_stopped(), "reverse auto-stop")
	hud._step_forward_button.pressed.emit()
	var expected: Array[Vector2i] = game.regular_cells(m.get_bits())
	hud._start_button.pressed.emit()
	hud._nested_button.pressed.emit()
	_check(game.timer.is_stopped() and hud._nested_button.disabled, "exit stops clock")
	await create_timer(0.4).timeout
	_check(board._field_alpha > 0 and board._field_alpha < 1, "exit blend")
	await create_timer(0.5).timeout
	_check(game._fast == null and board._renderer == null and hud._grid.disabled and not hud._nested_type_selector.disabled
		and hud._speed_label.text == "Speed: 30 gen/s", "release and restore")
	_check(game.model.get_live_cells() == expected and game.model.history_length() == 1, "fresh latest run")
