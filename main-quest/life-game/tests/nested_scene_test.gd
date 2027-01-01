extends SceneTree
# Windowed: exercise the real HUD, engine, board canvas and transition tweens.

var failed := false
var game
var board
var hud


func _initialize() -> void:
	_run.call_deferred()


func _check(ok: bool, message: String) -> void:
	if not ok:
		printerr("FAIL: ", message)
		failed = true


func _mouse(button: int, pos: Vector2, pressed: bool, shift := false) -> void:
	var event := InputEventMouseButton.new()
	event.position = pos
	event.button_index = button
	event.pressed = pressed
	event.shift_pressed = shift
	board._unhandled_input(event)


func _run() -> void:
	game = preload("res://scenes/main.tscn").instantiate()
	if "--720p" in OS.get_cmdline_user_args():
		root.mode = Window.MODE_WINDOWED
		root.size = Vector2i(1280,720)
	root.add_child(game)
	board = game.board_view
	hud = game.hud
	hud._nested_type_selector.select(1)
	hud._nested_type_selector.item_selected.emit(1)
	await process_frame
	_check(hud.has_signal("nested_requested"), "scene supports nested entry")
	if not failed:
		for i in 3:
			await _round_trip(i)
			if failed:
				break
	game.free()
	print("Nested scene: ", "FAIL" if failed else "PASS")
	quit(1 if failed else 0)


func _round_trip(index: int) -> void:
	var n := 4 + 2 * index
	hud._grid.select(index)
	hud._grid.item_selected.emit(index)
	var cells: Array[Vector2i] = [Vector2i.ZERO, Vector2i.RIGHT, Vector2i.DOWN, Vector2i.ONE]
	if index == 0:
		cells.append_array([Vector2i(10,0), Vector2i(11,0), Vector2i(10,1), Vector2i(11,1)])
	game.model.load_pattern(cells)
	game.model.step_forward()
	hud._nested_button.pressed.emit()
	if index == 0:
		_locked(n)
		var pos: Vector2 = board.view.cell_top_left_screen(Vector2i.ONE) + Vector2.ONE
		_mouse(MOUSE_BUTTON_RIGHT, pos, true)
		_check(game.model.generation() == 1 and not hud._grid.disabled, "right click cancels")
		hud._nested_button.pressed.emit()
		var motion := InputEventMouseMotion.new()
		motion.position = pos
		board._unhandled_input(motion)
		var enter := InputEventKey.new()
		enter.keycode = KEY_ENTER
		enter.pressed = true
		board._unhandled_input(enter)
	_check(hud._nested_button.disabled and hud._view_all_button.disabled, "entry locked")
	_locked(n)
	await create_timer(0.4).timeout
	_check(board._field_alpha > 0 and board._field_alpha < 1, "entry blends both views")
	_check(is_equal_approx(board.view.zoom, board._field_view.zoom * 2048), "regular square spans one metapixel")
	await create_timer(0.85).timeout
	_check(hud._nested_button.text == "Exit Nested" and not hud._nested_button.disabled, "entry finished")
	if failed:
		return
	_locked(n)
	_check(hud._grid.disabled and not hud._speed_slider.editable and hud._pattern_buttons[0].disabled
		and not hud._start_button.disabled and not hud._reset_button.disabled and not hud._view_all_button.disabled, "nested controls")
	var center: Vector2 = board.view.world_to_screen(Vector2.ONE * (1024 * n + 64))
	var zoom: float = board.view.zoom
	_check(zoom < 1 and root.get_visible_rect().has_point(center), "whole field visible")
	var image := root.get_texture().get_image()
	var display := Vector2i(center + Vector2.ONE * 1024 * zoom)
	# A single pixel can land in a gap between the real display's stripes.
	var green := 0.0
	for x in range(-6,6):
		for y in range(-6,6):
			green += image.get_pixelv(display + Vector2i(x,y)).g / 144.0
	_check(green > 0.15, "real ON display drawn on canvas")
	_mouse(MOUSE_BUTTON_LEFT, center, true)
	_mouse(MOUSE_BUTTON_LEFT, center, false)
	_check(game.model.generation() == 1, "nested click never edits")
	var drag := InputEventMouseMotion.new()
	drag.relative = Vector2(42, 16)
	drag.position = center + drag.relative
	var pan: Vector2 = board.view.pan
	_mouse(MOUSE_BUTTON_LEFT, center, true)
	board._unhandled_input(drag)
	_mouse(MOUSE_BUTTON_LEFT, drag.position, false)
	_check(board.view.pan.is_equal_approx(pan + drag.relative), "nested drag pans")
	var pinch := InputEventMagnifyGesture.new()
	pinch.position = center
	pinch.factor = 1.5
	board._unhandled_input(pinch)
	_check(is_equal_approx(board.view.zoom, zoom * 1.5), "nested pinch")
	_mouse(MOUSE_BUTTON_LEFT, center, true, true)
	_mouse(MOUSE_BUTTON_LEFT, center + Vector2(50,50), false, true)
	_check(board.view.zoom > zoom * 2, "nested select zoom")
	hud._view_all_button.pressed.emit()
	_check(is_equal_approx(board.view.zoom, zoom), "nested View All")
	var start := Time.get_ticks_usec()
	for frame in 60:
		_mouse(MOUSE_BUTTON_WHEEL_UP, center, true)
		await process_frame
	print("N=%d viewport=%s zoom frame mean %.2f ms" % [n, root.size, (Time.get_ticks_usec() - start) / 60000.0])
	_check(board.view.zoom > 1, "zoom to real cells")
	if index == 1:
		hud._view_all_button.pressed.emit()
	hud._nested_button.pressed.emit()
	_check(hud._nested_button.disabled and hud._grid.disabled, "exit locked")
	_locked(n)
	await create_timer(0.6 if index == 1 else 0.85).timeout
	_check(board._field_alpha < 1 and hud._start_button.disabled, "exit fades to locked regular view")
	await create_timer(0.6).timeout
	_check(not hud._grid.disabled and hud._grid.get_selected_id() == n and not hud._start_button.disabled, "regular controls restored")
	_check(game.model.generation() == 0 and game.model.history_length() == 1, "fresh history")
	_check(game.model.get_live_cells() == [Vector2i(-1,-1), Vector2i(0,-1), Vector2i(-1,0), Vector2i.ZERO], "only centered block survives")


func _locked(n: int) -> void:
	hud.nested_type_selected.emit(0)
	hud.grid_selected.emit(6 if n == 4 else 4)
	_check(game._nested_type == 1 and game._grid_n == n, "Slow rejects direct switch and grid change")
