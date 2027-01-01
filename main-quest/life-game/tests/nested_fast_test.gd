extends SceneTree

const Field = preload("res://scripts/nested/nested_engine.gd")
const Renderer = preload("res://scripts/nested/nested_renderer.gd")
const View = preload("res://scripts/view_state.gd")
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
	await _translation()
	for n: int in [4, 6, 8]:
		if failed:
			break
		await _scene(game, n)
		if failed:
			break
	if not failed:
		await _distant(game)
	game.free()
	print("Nested Fast: ", "FAIL" if failed else "PASS")
	quit(1 if failed else 0)


func _translation() -> void:
	const n := 4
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
	var cells: Array[Vector2i] = []
	var inverted: Array[Vector2i] = []
	for offset: Vector2i in [Vector2i(-20000001,30000000), Vector2i(500000,-900000)]:
		for i in bits.size():
			var cell := offset + Vector2i(i % n, i / n)
			if bits[i]:
				cells.append(cell)
			else:
				inverted.append(cell)
	var start := Time.get_ticks_usec()
	if not _check(fast.set_meta_cells(cells), "translation"):
		return
	print("First template setup %.2f ms" % ((Time.get_ticks_usec() - start) / 1e3))
	var view := View.new()
	var reference := View.new()
	for center: Vector2 in [Vector2(3072,3072), Vector2(5120,3072), Vector2(4096,4096), Vector2(4096,3072)]:
		for zoom: float in [1.0, 3.25, 10.0]:
			reference.zoom = zoom
			reference.pan = SIZE / 2 - (center + Vector2.ONE * 64) * zoom
			var expected := genuine.render_view(reference, SIZE).get_image().get_data()
			for offset: Vector2i in [cells[0], cells[8]]:
				view.zoom = zoom * 2048
				view.place_cell(offset, SIZE / 2 - center * zoom)
				_check(fast.render_view(view, SIZE).get_image().get_data() == expected,
					"high zoom ON/OFF/seam %s at %s zoom %s" % [center, offset, zoom])
	view.zoom = 128
	view.place_cell(cells[0], Vector2(128,128))
	var image := fast.render_view(view, SIZE).get_image()
	var contrast := 0.0
	var on := Vector2i(192,192)
	var off := Vector2i(320,192)
	for x in range(-6,6):
		for y in range(-6,6):
			var p := Vector2i(x,y)
			contrast += (image.get_pixelv(on + p).g - image.get_pixelv(off + p).g) / 144
	_check(contrast > 0.25, "fitted ON/OFF contrast")
	view.place_cell(Vector2i(-999999,999999), Vector2(128,128))
	var empty := fast.render_view(view, SIZE).get_image().get_data()
	view.place_cell(Vector2i(999999,-999999), Vector2(128,128))
	_check(empty == fast.render_view(view, SIZE).get_image().get_data() and empty != image.get_data(), "periodic OFF plane")
	view.place_cell(cells[0], Vector2(128,128))
	var times: Array[float] = []
	var update := 0.0
	var elapsed := 0.0
	for frame in 60:
		await process_frame
		start = Time.get_ticks_usec()
		_check(fast.set_meta_cells(inverted if frame % 2 == 0 else cells), "flip all tiles")
		update += (Time.get_ticks_usec() - start) / 1e3
		_check(fast.render_view(view, SIZE) != null, "render")
		times.append((Time.get_ticks_usec() - start) / 1e3)
		elapsed += times.back()
		if frame == 0:
			_check(fast.render_view(view, SIZE).get_image().get_data() != image.get_data(), "LOD changed")
	times.sort()
	print("1280x720 contrast %.3f update %.3f ms, with render mean %.2f p95 %.2f max %.2f ms" %
		[contrast, update / 60, elapsed / 60, times[56], times.back()])
	_check(fast.render_view(view, SIZE).get_image().get_data() == image.get_data(), "exact after updates")
	var jump := 0.0
	for k in range(1, 12):
		var before: Image
		for factor: float in [0.99999, 1.00001]:
			view.zoom = 2048.0 * factor / (1 << k)
			view.place_cell(cells[0], Vector2.ONE * (16.25 - view.zoom / 2))
			var patch := fast.render_view(view, Vector2(32,32)).get_image()
			if before == null:
				before = patch
				continue
			for y in 32:
				for x in 32:
					jump = maxf(jump, absf(before.get_pixel(x,y).g - patch.get_pixel(x,y).g))
	print("Fast LOD max green change %.4f" % jump)
	_check(jump < 0.02, "Fast continuous LOD")
	view.zoom = 0.00001
	view.place_cell(cells[0], Vector2(50.25,400.25))
	var sparse := fast.render_view(view, SIZE).get_image()
	_check(sparse.get_pixel(50,400).g > 0.8 and sparse.get_pixel(255,91).g > 0.8, "subpixel islands stay visible")
	_check(fast.set_meta_cells([]), "empty plane")
	view.zoom = 128
	view.place_cell(Vector2i.ZERO, Vector2(128,128))
	_check(fast.render_view(view, SIZE).get_image().get_data() == empty, "empty uses periodic OFF")
	var edge := Vector2i(-2147483648,2147483647)
	_check(fast.set_meta_cells([edge]), "signed limits")
	view.place_cell(edge, Vector2(128,128))
	var edge_image := fast.render_view(view, SIZE).get_image()
	_check(edge_image.get_region(Rect2i(150,150,80,80)).get_data() ==
		image.get_region(Rect2i(150,150,80,80)).get_data(), "viewport crosses signed limits")


func _locked(game) -> void:
	game.hud.nested_type_selected.emit(1)
	game.hud.grid_selected.emit(4)
	_check(game._nested_type == 0 and game._grid_n == 8, "Fast rejects direct switch and grid change")


func _distant(game) -> void:
	var board = game.board_view
	var cells: Array[Vector2i] = [Vector2i(-20000001,30000000), Vector2i(500000,-900000)]
	game.model.load_pattern(cells)
	game.hud._nested_button.pressed.emit()
	await create_timer(1.0).timeout
	var fit: float = board.view.zoom
	_check(fit < 0.0001, "View All spans distant islands")
	for cell in cells:
		var pixel := Vector2i(board.view.cell_top_left_screen(cell))
		_check(root.get_texture().get_image().get_pixelv(pixel).g > 0.7, "island visible on canvas")
		board.view.zoom_at(board.view.cell_top_left_screen(cell), 1e10)
		board._apply_view()
		await RenderingServer.frame_post_draw
		_check(board.view.zoom > 2048, "zoom to microcells")
		game.hud._view_all_button.pressed.emit()
		_check(is_equal_approx(board.view.zoom, fit), "refit distant islands")
		await RenderingServer.frame_post_draw
	game.hud._nested_button.pressed.emit()
	await create_timer(1.3).timeout
	_check(game.model.get_live_cells() == [Vector2i(-10250001,15450000), Vector2i(10250000,-15450000)], "distant layout on exit")
	_check(board.view.zoom < 0.0001, "regular return frames distant islands")
	game.hud._nested_type_selector.select(1)
	game.hud._nested_type_selector.item_selected.emit(1)
	game.hud._nested_button.pressed.emit()
	_check(board._crop_n == 8, "Slow crop available after Exit")
	board.crop_cancelled.emit()


func _scene(game, n: int) -> void:
	var hud = game.hud
	var board = game.board_view
	var index := (n - 4) / 2
	hud._grid.select(index)
	hud._grid.item_selected.emit(index)
	hud._speed_slider.value = 1
	var base := Vector2i(-20000001,30000000)
	var cells: Array[Vector2i] = [base + Vector2i.LEFT, base, base + Vector2i.RIGHT]
	for p in [Vector2i.ZERO, Vector2i.RIGHT, Vector2i.ONE, Vector2i.DOWN]:
		cells.append(base + Vector2i(20,10) + p)
	game.model.load_pattern(cells)
	board.view_all()
	if n == 6:
		hud._start_button.pressed.emit()
	if n == 8:
		hud._step_forward_button.pressed.emit()
		hud._step_forward_button.pressed.emit()
		hud._revert_button.pressed.emit()
	hud._nested_button.pressed.emit()
	if not _check(board._crop_n == 0 and game._grid_n == 8 and game._fast != null, "Fast ignores grid and skips crop"):
		return
	_locked(game)
	_check(hud._nested_button.disabled and game.timer.is_stopped(), "entry lock")
	await create_timer(0.4).timeout
	_check(board._field_alpha > 0 and board._field_alpha < 1, "entry blend")
	await create_timer(0.5).timeout
	if not _check(game._fast != null and game._engine == null, "Fast without Life engine"):
		return
	var m = game._fast
	_check(hud._grid.disabled and hud._pattern_buttons[0].disabled and hud._nested_type_selector.disabled
		and hud._speed_slider.editable and not hud._view_all_button.disabled, "Fast controls")
	_locked(game)
	var zoom: float = board.view.zoom
	_check(zoom > 30 and zoom < 51 and board.view.cell_top_left_screen(base + Vector2i.LEFT).x > hud.panel_right()
		and board.view.cell_top_left_screen(base + Vector2i(22,12)).x < SIZE.x, "fit sparse extents")
	for pressed in [true, false]:
		var event := InputEventMouseButton.new()
		event.button_index = MOUSE_BUTTON_LEFT
		event.shift_pressed = true
		event.pressed = pressed
		event.position = Vector2(500,250) if pressed else Vector2(600,350)
		board._unhandled_input(event)
	_check(board.view.zoom > zoom * 5, "Shift zoom")
	hud._view_all_button.pressed.emit()
	_check(is_equal_approx(board.view.zoom, zoom), "View All")
	if n == 6:
		_check("Playing forward" in hud._state_label.text, "forward preserved")
	if n == 8:
		_check("Reverting" in hud._state_label.text and m.generation() == 2, "reverse preserved")
		game.timer.timeout.emit()
		_check(m.generation() == 1 and base + Vector2i.UP in m.get_cells(), "reverse uses sparse past")
	hud._reset_button.pressed.emit()
	var initial: Array[Vector2i] = m.get_cells()
	_check(initial.size() == 7 and cells.all(func(p): return p in initial) and m.generation() == 0, "entry snapshot")
	hud._step_forward_button.pressed.emit()
	_check(base + Vector2i.UP in m.get_cells() and board._renderer._meta == m.get_cells()
		and not hud._step_backward_button.disabled, "step updates translated source")
	hud._step_backward_button.pressed.emit()
	_check(m.get_cells() == initial and m.generation() == 0, "step back")
	hud._speed_slider.value = 30
	hud._start_button.pressed.emit()
	await create_timer(0.25).timeout
	hud._stop_button.pressed.emit()
	_check(m.generation() >= 4 and game.timer.is_stopped() and is_equal_approx(game.timer.wait_time, 1.0/30), "30 gen/s clock")
	hud._revert_button.pressed.emit()
	await create_timer(0.45).timeout
	_check(m.generation() == 0 and game.timer.is_stopped(), "reverse auto-stop")
	hud._step_forward_button.pressed.emit()
	var expected := [Vector2i(-11,-6), Vector2i(-11,-5), Vector2i(-11,-4),
		Vector2i(9,5), Vector2i(10,5), Vector2i(9,6), Vector2i(10,6)]
	hud._start_button.pressed.emit()
	hud._nested_button.pressed.emit()
	_check(game.timer.is_stopped() and hud._nested_button.disabled, "exit stops clock")
	_locked(game)
	await create_timer(0.8).timeout
	_check(board._field_alpha > 0 and board._field_alpha < 1, "exit blend")
	await create_timer(0.5).timeout
	_check(game._fast == null and board._renderer == null and hud._grid.disabled and not hud._nested_type_selector.disabled
		and hud._speed_label.text == "Speed: 30 gen/s", "release and restore")
	var actual: Array = game.model.get_live_cells()
	_check(actual.size() == 7 and expected.all(func(p): return p in actual) and game.model.history_length() == 1, "fresh latest run")
