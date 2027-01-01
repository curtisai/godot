extends SceneTree
# Run windowed: both the simulation and the renderer need a local device.

const NestedEngine = preload("res://scripts/nested/nested_engine.gd")
const NestedRenderer = preload("res://scripts/nested/nested_renderer.gd")
const ViewState = preload("res://scripts/view_state.gd")
const SIZE := Vector2(1280, 720)

var renderer := NestedRenderer.new()
var failed := false


func _initialize() -> void:
	_run.call_deferred()


func _check(ok: bool, label: String) -> bool:
	if not ok:
		printerr("FAIL: ", label)
		failed = true
	return ok


func _run() -> void:
	var engine := NestedEngine.new()
	for n in [4, 6, 8]:
		await _grid(engine, n)
	engine.free()
	renderer = null
	print("Nested renderer: ", "FAIL" if failed else "PASS")
	quit(1 if failed else 0)


func _grid(engine: NestedEngine, n: int) -> void:
	var bits: Array[bool] = []
	for y in n:
		for x in n:
			bits.append((x + y) % 2 == 0)
	if not _check(engine.load_meta_bits(bits, n), "load"):
		return
	var side := 2048 * n + 128
	var info := engine.get_field_info()
	_check(info.grid_n == n and info.rows_y == side and info.words_x * 32 == side
		and info.padded_size == Vector2i(side, side) and info.pitch == 2048
		and info.field_bounds == Rect2i(64, 64, side - 128, side - 128), "geometry")
	var packed := engine.get_packed_field_copy()
	_check(packed.size() == side * side / 8, "snapshot size")
	engine.start_priming()
	engine.process_chunk()
	_check(engine.get_packed_field_copy() != packed, "advanced GPU snapshot")
	engine.reset()
	_check(engine.get_packed_field_copy() == packed, "reset host snapshot")
	var start := Time.get_ticks_usec()
	if not _check(renderer.set_field(packed, info), "upload"):
		return
	print("N=%d set_field %.2f ms" % [n, (Time.get_ticks_usec() - start) / 1e3])
	_exact(packed, side)
	var view := ViewState.new()
	view.fit_rect(Rect2(0, 0, side, side), SIZE)
	var texture := renderer.render_view(view, SIZE)
	if not _check(texture != null and texture.get_size() == SIZE, "viewport"):
		return
	var image := texture.get_image()
	var dimmest_on := 1.0
	var brightest_off := 0.0
	for y in n:
		for x in n:
			var center := view.world_to_screen(Vector2(x, y) * 2048 + Vector2.ONE * 1088)
			var mean := 0.0
			for j in range(-6, 6):
				for i in range(-6, 6):
					mean += image.get_pixel(int(center.x) + i, int(center.y) + j).g / 144
			if bits[y * n + x]:
				dimmest_on = minf(dimmest_on, mean)
			else:
				brightest_off = maxf(brightest_off, mean)
	print("N=%d center green: min ON %.3f max OFF %.3f" % [n, dimmest_on, brightest_off])
	_check(dimmest_on > brightest_off + 0.25, "whole-field contrast")
	_continuity()
	await _bench(view, n)


func _continuity() -> void:
	# Cross power-of-two LOD boundaries while anchored on the ON display.
	var view := ViewState.new()
	var jump := 0.0
	for k in range(1, 7):
		var before: Image
		for factor in [0.99999, 1.00001]:
			view.zoom = factor / (1 << k)
			view.pan = Vector2.ONE * (16.0 - 1088.0 * view.zoom)
			var image := renderer.render_view(view, Vector2(32, 32)).get_image()
			if before == null:
				before = image
				continue
			var peak := 0.0
			for y in 32:
				for x in 32:
					var green := image.get_pixel(x, y).g
					peak = maxf(peak, green)
					jump = maxf(jump, absf(green - before.get_pixel(x, y).g))
			_check(peak > 0.2, "nonempty LOD %d" % k)
	print("Max green change across LOD boundaries: %.4f" % jump)
	_check(jump < 0.02, "continuous LOD")


func _exact(packed: PackedByteArray, side: int) -> void:
	var view := ViewState.new()
	const PATCH := Vector2(301, 217)
	var live := 0
	var mismatches := 0
	for origin: Vector2 in [Vector2(-16, -16), Vector2(960, 960), Vector2(2080, 2080),
			Vector2.ONE * (side - 128)]:
		for zoom in [1.0, 3.25, 10.0]:
			view.zoom = zoom
			view.pan = -origin * zoom + Vector2(0.125, 0.375)
			var texture := renderer.render_view(view, PATCH)
			if not _check(texture != null, "exact render"):
				return
			var image := texture.get_image()
			if origin.x < 0 and zoom == 10.0:
				_check(absf(image.get_pixel(0, 0).g - 0.22) < 0.005
					and absf(image.get_pixel(5, 5).g - 0.07) < 0.005, "grid outside field")
			for y in int(PATCH.y):
				for x in int(PATCH.x):
					var cell := view.cell_at_screen(Vector2(x + 0.5, y + 0.5))
					var alive := cell.x >= 0 and cell.y >= 0 and cell.x < side and cell.y < side \
						and (packed[(cell.y * side + cell.x) >> 3] & (1 << (cell.x & 7))) != 0
					live += int(alive)
					mismatches += int((image.get_pixel(x, y).g > 0.5) != alive)
	print("Exact: %d pixels, %d live, %d mismatches" % [301 * 217 * 12, live, mismatches])
	_check(live > 0 and mismatches == 0, "pixel centers vs packed bits")


func _bench(view: ViewState, n: int) -> void:
	var times: Array[float] = []
	var elapsed := 0
	for i in 60:
		await process_frame
		view.pan_by_screen_delta(Vector2(1.25, -0.5))
		view.zoom_at(SIZE * 0.5, 1.09)
		var start := Time.get_ticks_usec()
		_check(renderer.render_view(view, SIZE) != null, "pan/zoom")
		elapsed += Time.get_ticks_usec() - start
		times.append(renderer.get_last_render_ms())
	var mean := elapsed / 60000.0
	times.sort()
	print("N=%d 1280x720 60 frames mean %.2f ms, p95 %.2f ms, max %.2f ms" % [
		n, mean, times[56], times.back()])
