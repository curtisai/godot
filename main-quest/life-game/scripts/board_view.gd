extends Node2D
# The infinite Life board view.
#
# Node2D transform instead of moving each cell: this node's `scale` is pixels
# per cell (`view.zoom`) and its `position` is the screen pixel of a nearby
# "origin cell" (`_origin_cell`), so local coordinates inside the node are
# (world cell - origin cell). That local-origin trick keeps local numbers small
# even when the view is zoomed in around cells millions of cells from (0,0);
# direct 32-bit world coordinates would make adjacent distant cells collapse.
# Godot applies the Node2D transform when drawing; hit-testing uses ViewState's
# double-precision screen<->cell math instead.
#
# Custom drawing: we do not create thousands of cell nodes. `_draw()` runs when
# Godot asks the canvas item to repaint (triggered by `queue_redraw()`), and we
# draw directly in local/origin-relative coordinates. Only cells intersecting
# the visible viewport are drawn (culling), so far-away live cells cost nothing.

const ViewState = preload("res://scripts/view_state.gd")
const NestedPattern = preload("res://scripts/nested/nested_pattern.gd")
const NestedRenderer = preload("res://scripts/nested/nested_renderer.gd")
const NestedEngine = preload("res://scripts/nested/nested_engine.gd")

const CLICK_MAX_DISTANCE := 5.0
const KEY_PAN_SPEED := 400.0
const WHEEL_ZOOM_FACTOR := 1.1
# macOS trackpads report two-finger scroll as InputEventPanGesture. Scale its
# pixel delta if playtesting shows it too fast/slow (1.0 = direct mapping).
const TRACKPAD_PAN_SCALE := 1.0
# Shift + left-drag marquee must be at least this many screen pixels in both
# axes to trigger zoom-to-selection (smaller drags are ignored).
const SELECTION_MIN_SIZE := 5.0
const FIT_MARGIN := 0.9
const GRID_MIN_ZOOM := 8.0
const GRID_COLOR := Color(0.18, 0.22, 0.27)
const CELL_COLOR := Color(0.45, 0.85, 0.55)
const SELECTION_FILL := Color(0.45, 0.85, 0.55, 0.16)
const SELECTION_BORDER := Color(0.45, 0.85, 0.55, 0.9)

# Emitted on a clean left click (not a drag). The controller listens and asks
# the model to toggle that cell; BoardView knows nothing about game rules.
signal cell_clicked(cell: Vector2i)
signal crop_confirmed(origin: Vector2i)
signal crop_cancelled

var _crop_n := 0
var _frozen_crop: Rect2i
var _pointer := Vector2.ZERO
var _renderer: NestedRenderer
var _field_view: ViewState
var _field_size: Vector2
var _pitch: int
var _first_tile: Vector2i
var _panel_right: float
var _transition := false
var _field_alpha := 0.0

var view: ViewState = ViewState.new()
var _live_cells: Array[Vector2i] = []
# World cell at this node's local (0,0), chosen near the viewport center each
# time the view changes (see _apply_view).
var _origin_cell: Vector2i = Vector2i.ZERO

# Input state for click-vs-drag and panning. A left gesture starts as a
# potential cell click; once it moves past CLICK_MAX_DISTANCE it becomes a pan
# (click-drag panning) and can no longer toggle a cell.
var _left_pressed := false
var _left_press_position := Vector2.ZERO
var _left_drag_exceeded := false
var _pan_button := 0

# Shift + left-drag selection rectangle (screen pixels) for zoom-to-selection.
var _selecting_zoom := false
var _selection_start_screen := Vector2.ZERO
var _selection_end_screen := Vector2.ZERO


func _ready() -> void:
	# Start with world origin at the center of the viewport.
	view.pan = get_viewport_rect().size * 0.5
	# Custom drawing is cached; when the window resizes, the visible world
	# area changes, so request a repaint to draw newly exposed grid/cells.
	var viewport := get_viewport()
	if viewport != null and not viewport.size_changed.is_connected(queue_redraw):
		viewport.size_changed.connect(queue_redraw)
	_apply_view()


func _apply_view() -> void:
	# Pick a local origin near what's on screen, then place this Node2D at
	# that cell's screen position. Everything drawn in _draw() uses local
	# coordinates relative to this origin.
	var viewport_size := Vector2.ZERO
	if is_inside_tree():
		viewport_size = get_viewport_rect().size
	if viewport_size.x > 0.0 and viewport_size.y > 0.0:
		_origin_cell = view.cell_at_screen(viewport_size * 0.5)
	else:
		_origin_cell = Vector2i.ZERO
	position = view.cell_top_left_screen(_origin_cell)
	scale = Vector2(view.zoom, view.zoom)
	queue_redraw()


func _process(delta: float) -> void:
	if _transition:
		return
	# Keyboard panning: camera moves in the held direction. Moving the camera
	# right/down means the world origin shifts left/up, hence the minus sign.
	var direction := Vector2.ZERO
	if Input.is_key_pressed(KEY_A) or Input.is_key_pressed(KEY_LEFT):
		direction.x -= 1.0
	if Input.is_key_pressed(KEY_D) or Input.is_key_pressed(KEY_RIGHT):
		direction.x += 1.0
	if Input.is_key_pressed(KEY_W) or Input.is_key_pressed(KEY_UP):
		direction.y -= 1.0
	if Input.is_key_pressed(KEY_S) or Input.is_key_pressed(KEY_DOWN):
		direction.y += 1.0
	if direction == Vector2.ZERO:
		return
	view.pan_by_screen_delta(-direction.normalized() * KEY_PAN_SPEED * delta)
	_apply_view()


# Use `_unhandled_input` (not `_input`) so GUI Controls on the HUD get first
# chance to consume clicks/wheel events; clicks over the control panel never
# reach the board.
func _unhandled_input(event: InputEvent) -> void:
	if _transition:
		return
	if _crop_n > 0:
		if event is InputEventMouse:
			_pointer = event.position
			queue_redraw()
		if event is InputEventKey and event.pressed and not event.echo:
			if event.keycode == KEY_ESCAPE:
				crop_cancelled.emit()
			elif event.keycode in [KEY_ENTER, KEY_KP_ENTER]:
				crop_confirmed.emit(crop_rect().position)
			return
		if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_RIGHT:
			if event.pressed:
				crop_cancelled.emit()
			return
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_LEFT:
			if mb.pressed:
				if mb.shift_pressed:
					# Shift+left starts a zoom marquee, not a cell click or pan.
					_selecting_zoom = true
					_selection_start_screen = mb.position
					_selection_end_screen = mb.position
					_left_pressed = false
					_left_drag_exceeded = false
					queue_redraw()
				else:
					_left_pressed = true
					_left_drag_exceeded = false
					_left_press_position = mb.position
			elif _selecting_zoom:
				_selecting_zoom = false
				_selection_end_screen = mb.position
				_finish_selection_zoom()
			elif _left_pressed:
				_left_pressed = false
				# A left gesture is a click only if it never passed the drag
				# threshold (and the release is still near the press). Once it
				# panned, the dust clears without editing a cell, even if the
				# pointer returned to where it started before release.
				if not _left_drag_exceeded and mb.position.distance_to(_left_press_position) <= CLICK_MAX_DISTANCE:
					if _crop_n > 0:
						crop_confirmed.emit(crop_rect().position)
					elif _renderer == null:
						cell_clicked.emit(view.cell_at_screen(mb.position))
		elif mb.button_index == MOUSE_BUTTON_RIGHT or mb.button_index == MOUSE_BUTTON_MIDDLE:
			if mb.pressed:
				_pan_button = mb.button_index
			elif _pan_button == mb.button_index:
				_pan_button = 0
		elif mb.pressed and mb.button_index == MOUSE_BUTTON_WHEEL_UP:
			view.zoom_at(mb.position, WHEEL_ZOOM_FACTOR)
			_apply_view()
		elif mb.pressed and mb.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			view.zoom_at(mb.position, 1.0 / WHEEL_ZOOM_FACTOR)
			_apply_view()
	elif event is InputEventMouseMotion:
		var mm := event as InputEventMouseMotion
		if _selecting_zoom:
			_selection_end_screen = mm.position
			queue_redraw()
			return
		if _left_pressed and not _left_drag_exceeded:
			if mm.position.distance_to(_left_press_position) > CLICK_MAX_DISTANCE:
				_left_drag_exceeded = true
		# Pan once per motion event, whether from left click-drag or
		# right/middle drag (including simultaneous buttons). Left-button
		# drag pans once the click threshold is crossed; panning from the
		# crossing motion too avoids a jump on the first panned frame.
		if _pan_button != 0 or (_left_pressed and _left_drag_exceeded):
			view.pan_by_screen_delta(mm.relative)
			_apply_view()
	elif event is InputEventPanGesture:
		# macOS trackpad two-finger scroll arrives as its own gesture event
		# (not mouse wheel events). Pan the board directly; no cell edit.
		var pan_gesture := event as InputEventPanGesture
		view.pan_by_screen_delta(pan_gesture.delta * TRACKPAD_PAN_SCALE)
		_apply_view()
	elif event is InputEventMagnifyGesture:
		# macOS pinch arrives as a magnify gesture. Its `factor` is ~1.0 and
		# multiplies zoom; keep the gesture's position fixed under the fingers.
		var magnify_gesture := event as InputEventMagnifyGesture
		view.zoom_at(magnify_gesture.position, magnify_gesture.factor)
		_apply_view()


func _draw() -> void:
	var viewport_size := get_viewport_rect().size
	if viewport_size.x <= 0.0 or viewport_size.y <= 0.0:
		return
	if _field_alpha < 1.0:
		_draw_regular(viewport_size)
	if _field_alpha > 0.0:
		var texture := _renderer.render_view(_field_view, viewport_size)
		if texture != null:
			# The renderer already projects into viewport pixels.
			draw_set_transform_matrix(transform.affine_inverse())
			draw_texture(texture, Vector2.ZERO, Color(Color.WHITE, _field_alpha))
			draw_set_transform_matrix(Transform2D.IDENTITY)
	if _selecting_zoom:
		var screen_rect := _selection_screen_rect()
		if screen_rect.has_area():
			var local_rect := view.screen_rect_to_local_rect(screen_rect, _origin_cell)
			draw_rect(local_rect, SELECTION_FILL, true)
			draw_rect(local_rect, SELECTION_BORDER, false, 2.0 / view.zoom)


func _draw_regular(viewport_size: Vector2) -> void:
	# Visible cell bounds computed with double-precision screen->cell math;
	# pad by one cell so partially visible cells/grid lines aren't clipped.
	var first_cell := view.cell_at_screen(Vector2.ZERO)
	var last_cell := view.cell_at_screen(viewport_size)
	var min_cell := Vector2i(first_cell.x - 1, first_cell.y - 1)
	var max_cell := Vector2i(last_cell.x + 2, last_cell.y + 2)
	var local_min := Vector2(min_cell.x - _origin_cell.x, min_cell.y - _origin_cell.y)
	var local_max := Vector2(max_cell.x - _origin_cell.x, max_cell.y - _origin_cell.y)

	# Grid lines fade out at low zoom: drawing hundreds of nearly overlapping
	# lines per frame is both noisy and expensive. Lines are drawn in local
	# origin-relative units; line width 1/zoom gives a crisp 1-pixel screen line.
	if view.zoom >= GRID_MIN_ZOOM:
		var line_width := 1.0 / view.zoom
		for lx in range(min_cell.x - _origin_cell.x, max_cell.x - _origin_cell.x + 1):
			draw_line(Vector2(lx, local_min.y), Vector2(lx, local_max.y), GRID_COLOR, line_width)
		for ly in range(min_cell.y - _origin_cell.y, max_cell.y - _origin_cell.y + 1):
			draw_line(Vector2(local_min.x, ly), Vector2(local_max.x, ly), GRID_COLOR, line_width)

	# Cull: only draw live cells inside the visible cell bounds. Local
	# coordinates subtract the origin cell so nearby distant cells stay small.
	var crop := crop_rect()
	for cell in _live_cells:
		if cell.x < min_cell.x or cell.x > max_cell.x or cell.y < min_cell.y or cell.y > max_cell.y:
			continue
		var local_cell := Vector2(cell.x - _origin_cell.x, cell.y - _origin_cell.y)
		var dim := _crop_n > 0 and not crop.has_point(cell)
		draw_rect(Rect2(local_cell, Vector2.ONE), Color(CELL_COLOR, 0.25) if dim else CELL_COLOR)
	if _crop_n > 0:
		var rect := Rect2(Vector2(crop.position - _origin_cell), Vector2(crop.size))
		draw_rect(rect, SELECTION_FILL)
		draw_rect(rect, SELECTION_BORDER, false, 2.0 / view.zoom)


func _reset_gesture() -> void:
	_left_pressed = false
	_pan_button = 0
	_selecting_zoom = false
	get_viewport().gui_release_focus()


func begin_crop(n: int) -> void:
	_reset_gesture()
	_crop_n = n
	_pointer = get_viewport().get_mouse_position()
	queue_redraw()


func crop_rect() -> Rect2i:
	if _transition:
		return _frozen_crop
	var origin := NestedPattern.crop_origin_for_center(view.cell_at_screen(_pointer), _crop_n)
	return Rect2i(origin, Vector2i.ONE * _crop_n)


func end_crop() -> void:
	_reset_gesture()
	_crop_n = 0
	queue_redraw()


func _selection_screen_rect() -> Rect2:
	var top_left := Vector2(
		minf(_selection_start_screen.x, _selection_end_screen.x),
		minf(_selection_start_screen.y, _selection_end_screen.y)
	)
	var bottom_right := Vector2(
		maxf(_selection_start_screen.x, _selection_end_screen.x),
		maxf(_selection_start_screen.y, _selection_end_screen.y)
	)
	return Rect2(top_left, bottom_right - top_left)


func _finish_selection_zoom() -> void:
	var screen_rect := _selection_screen_rect()
	if screen_rect.size.x >= SELECTION_MIN_SIZE and screen_rect.size.y >= SELECTION_MIN_SIZE:
		view.fit_screen_rect(screen_rect, get_viewport_rect().size, FIT_MARGIN)
		_apply_view()
	else:
		queue_redraw()


func view_all() -> void:
	if _transition:
		return
	if _crop_n > 0:
		get_viewport().gui_release_focus()
	if _renderer != null:
		_fit_field(view)
		_apply_view()
		return
	if _live_cells.is_empty():
		return
	var min_x: int = _live_cells[0].x
	var max_x: int = _live_cells[0].x
	var min_y: int = _live_cells[0].y
	var max_y: int = _live_cells[0].y
	for cell in _live_cells:
		min_x = mini(min_x, cell.x)
		max_x = maxi(max_x, cell.x)
		min_y = mini(min_y, cell.y)
		max_y = maxi(max_y, cell.y)
	# Cells occupy [x, x+1): include the far edge of the max cell. Pass integer
	# bounds directly (double precision) so far-away cells don't go through a
	# 32-bit Vector2 first.
	view.fit_bounds(
		float(min_x),
		float(min_y),
		float(max_x - min_x + 1),
		float(max_y - min_y + 1),
		get_viewport_rect().size,
		FIT_MARGIN
	)
	_apply_view()


func set_live_cells(cells: Array[Vector2i]) -> void:
	_live_cells.clear()
	for cell in cells:
		_live_cells.append(cell)
	queue_redraw()


func view_center_cell() -> Vector2i:
	return view.cell_at_screen(get_viewport_rect().size * 0.5)


func _fit_field(camera: ViewState) -> void:
	var size := get_viewport_rect().size
	var inset := _panel_right if size.x > _panel_right + 200 else 0.0
	size.x -= inset
	if _pitch == 1:
		# Fast camera units are whole tiles. Never multiply a signed world
		# coordinate by 2048; only the shader needs local microcell offsets.
		camera.min_zoom = 1e-9
		camera.max_zoom = ViewState.MAX_ZOOM * NestedEngine.PITCH
		var a := _renderer.first
		var b := _renderer.last
		camera.fit_bounds(a.x, a.y, b.x - a.x + 1, b.y - a.y + 1, size, FIT_MARGIN)
	else:
		camera.fit_rect(Rect2(Vector2.ZERO, _field_size), size, FIT_MARGIN)
	camera.pan_by_screen_delta(Vector2(inset, 0))


func enter_nested(renderer: NestedRenderer, info: Dictionary, origin: Vector2i, panel_right: float) -> void:
	_reset_gesture()
	_frozen_crop = crop_rect()
	_transition = true
	_renderer = renderer
	if info.is_empty():
		_pitch = 1
		_first_tile = renderer.first
	else:
		_pitch = info.pitch
		_first_tile = info.field_bounds.position
		_field_size = Vector2(info.padded_size)
	_panel_right = panel_right
	_field_view = ViewState.new()
	_fit_field(_field_view)
	await _blend_views(origin, true)
	_crop_n = 0
	view = _field_view
	_transition = false
	_apply_view()


func update_nested_meta(cells: Array[Vector2i]) -> bool:
	if not _renderer.set_meta_cells(cells):
		return false
	_first_tile = _renderer.first
	queue_redraw()
	return true


func update_nested_field(packed: PackedByteArray, info: Dictionary) -> bool:
	if not _renderer.set_field(packed, info):
		return false
	queue_redraw()
	return true


func leave_nested(origin: Vector2i) -> void:
	_reset_gesture()
	_transition = true
	# Pull back from a microscopic view before showing the regular grid.
	# Interpolate scale logarithmically around the initial focal point.
	var fit := ViewState.new()
	_fit_field(fit)
	var start_zoom := view.zoom
	var center := get_viewport_rect().size * 0.5
	var focus := view.cell_at_screen(center)
	var start := view.cell_top_left_screen(focus)
	var target := fit.cell_top_left_screen(focus)
	if not is_equal_approx(start_zoom, fit.zoom) or not start.is_equal_approx(target):
		var pull_back := func(t: float):
			view.zoom = exp(lerpf(log(start_zoom), log(fit.zoom), t))
			view.place_cell(focus, start.lerp(target, t))
			_apply_view()
		await create_tween().tween_method(pull_back, 0.0, 1.0, 0.4).set_trans(Tween.TRANS_SINE).finished
	view = ViewState.new()
	view.pan = get_viewport_rect().size * 0.5
	if _pitch == 1 and fit.zoom < view.zoom:
		# Keep widely separated islands framed after recentering. The regular
		# camera retains its usual zoom limits and pixels-per-cell units.
		view.zoom = maxf(view.min_zoom, fit.zoom)
		if view.zoom == fit.zoom:
			view.place_cell(origin, fit.cell_top_left_screen(_first_tile))
	await _blend_views(origin, false)
	_renderer = null
	_field_view = null
	_transition = false
	_apply_view()


func _blend_views(origin: Vector2i, entering: bool) -> void:
	var fit := ViewState.new()
	_fit_field(fit)
	var regular_zoom := view.zoom
	var regular_corner := view.cell_top_left_screen(origin)
	var field_corner := fit.cell_top_left_screen(_first_tile)
	# One regular square spans one pitch, excluding the outer guard cells.
	# Both projections use the same moving corner throughout the dissolve.
	var blend := func(t: float):
		var corner := field_corner if t == 1.0 else regular_corner.lerp(field_corner, t)
		view.zoom = lerpf(regular_zoom, fit.zoom * _pitch, t)
		view.place_cell(origin, corner)
		_field_view.zoom = view.zoom / _pitch
		_field_view.place_cell(_first_tile, corner)
		_field_alpha = smoothstep(0.2, 1.0, t)
		_apply_view()
	var start := 0.0 if entering else 1.0
	blend.call(start)
	var tween := create_tween().set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
	tween.tween_method(blend, start, 1.0 - start, 0.75)
	await tween.finished
