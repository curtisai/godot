extends RefCounted
# Pure pan/zoom math for the infinite board view.
#
# Two coordinate spaces are involved:
# - World space: 1 unit = 1 cell; a cell (x, y) owns the square [x,x+1) x [y,y+1).
# - Screen space: pixels in the viewport (origin top-left, +y down).
#
# `pan` is the screen position of the world origin, and `zoom` is pixels per
# cell. Keeping this math in a plain RefCounted (no Node2D) lets headless tests
# verify mapping and clamping without rendering.

# 0.000001 px/cell lets View All frame extremely distant live cells; below
# GRID_MIN_ZOOM the grid is hidden and cells can be sub-pixel ("too tiny").
const MIN_ZOOM := 0.000001
const MAX_ZOOM := 128.0
const DEFAULT_ZOOM := 32.0

var zoom: float = DEFAULT_ZOOM
var min_zoom := MIN_ZOOM
var max_zoom := MAX_ZOOM

# Store pan as two full-precision scalar floats (64-bit in GDScript) rather
# than inside a Vector2 (32-bit components). At extreme zoom-out a far cell can
# be tens of millions of cells away; 32-bit math would round adjacent cells
# together when zooming back in. The `pan` property still offers the convenient
# Vector2 API for normal coordinates and tests.
var _pan_x: float = 0.0
var _pan_y: float = 0.0

var pan: Vector2:
	get:
		return Vector2(_pan_x, _pan_y)
	set(value):
		_pan_x = value.x
		_pan_y = value.y


func world_to_screen(world: Vector2) -> Vector2:
	return Vector2(_pan_x + float(world.x) * zoom, _pan_y + float(world.y) * zoom)


func screen_to_world(screen: Vector2) -> Vector2:
	return Vector2((float(screen.x) - _pan_x) / zoom, (float(screen.y) - _pan_y) / zoom)


# Screen position of a cell's top-left corner, computed with double-precision
# scalars so vast world cell coordinates stay distinguishable.
func cell_top_left_screen(cell: Vector2i) -> Vector2:
	return Vector2(_pan_x + float(cell.x) * zoom, _pan_y + float(cell.y) * zoom)


# Floor (not truncate) so negative world coordinates map to the correct cell.
# Example: world x in [-1, 0) belongs to cell -1.
func cell_at_screen(screen: Vector2) -> Vector2i:
	var world_x := (float(screen.x) - _pan_x) / zoom
	var world_y := (float(screen.y) - _pan_y) / zoom
	return Vector2i(floori(world_x), floori(world_y))


# The viewport corner can fall outside Vector2i even with a visible live
# cell in range. Keep the projection origin in 64-bit scalar coordinates.
func left_column() -> int:
	return floori(-_pan_x / zoom)


func top_row() -> int:
	return floori(-_pan_y / zoom)


func corner_offset() -> Vector2:
	return Vector2(_pan_x + left_column() * zoom, _pan_y + top_row() * zoom)


func pan_by_screen_delta(delta: Vector2) -> void:
	_pan_x += delta.x
	_pan_y += delta.y


func place_cell(cell: Vector2i, screen: Vector2) -> void:
	_pan_x = float(screen.x) - cell.x * zoom
	_pan_y = float(screen.y) - cell.y * zoom


# Zoom around a screen point (usually the mouse cursor): find the world point
# under that pixel first (in double precision), then move `pan` so the same
# world point stays under the same pixel after the zoom changes. The clamp
# keeps zoom within 0.000001..128 pixels per cell while preserving the anchor.
func zoom_at(screen_point: Vector2, factor: float) -> void:
	var anchor_world_x := (float(screen_point.x) - _pan_x) / zoom
	var anchor_world_y := (float(screen_point.y) - _pan_y) / zoom
	zoom = clampf(zoom * factor, min_zoom, max_zoom)
	_pan_x = float(screen_point.x) - anchor_world_x * zoom
	_pan_y = float(screen_point.y) - anchor_world_y * zoom


# Frame a world-space rectangle centered in the viewport. `margin` < 1 leaves
# breathing room (0.9 = fills at most 90% of the viewport on the tighter axis).
func fit_rect(world_rect: Rect2, viewport_size: Vector2, margin: float = 0.9) -> void:
	fit_bounds(
		float(world_rect.position.x),
		float(world_rect.position.y),
		float(world_rect.size.x),
		float(world_rect.size.y),
		viewport_size,
		margin
	)


# Double-precision variant of fit_rect for integer cell bounds: avoids turning
# far-away cell coordinates into 32-bit Vector2 values before fitting.
func fit_bounds(min_x: float, min_y: float, width: float, height: float, viewport_size: Vector2, margin: float = 0.9) -> void:
	if width <= 0.0 or height <= 0.0:
		return
	if viewport_size.x <= 0.0 or viewport_size.y <= 0.0:
		return
	var fit_zoom: float = min(float(viewport_size.x) / width, float(viewport_size.y) / height) * margin
	zoom = clampf(fit_zoom, min_zoom, max_zoom)
	var center_x := min_x + width * 0.5
	var center_y := min_y + height * 0.5
	_pan_x = float(viewport_size.x) * 0.5 - center_x * zoom
	_pan_y = float(viewport_size.y) * 0.5 - center_y * zoom


# Zoom to the world rectangle currently under a screen rectangle (used by
# Shift-drag select-to-zoom). Computed in double precision so selections at
# far-away coordinates don't lose cells.
func fit_screen_rect(screen_rect: Rect2, viewport_size: Vector2, margin: float = 0.9) -> void:
	if screen_rect.size.x <= 0.0 or screen_rect.size.y <= 0.0:
		return
	if viewport_size.x <= 0.0 or viewport_size.y <= 0.0:
		return
	var left := (float(screen_rect.position.x) - _pan_x) / zoom
	var top := (float(screen_rect.position.y) - _pan_y) / zoom
	var right := (float(screen_rect.end.x) - _pan_x) / zoom
	var bottom := (float(screen_rect.end.y) - _pan_y) / zoom
	fit_bounds(left, top, right - left, bottom - top, viewport_size, margin)


# Convert a screen rectangle to the BoardView node's local drawing space
# (world cells minus the local origin cell) for drawing overlays.
func screen_rect_to_local_rect(screen_rect: Rect2, origin_cell: Vector2i) -> Rect2:
	var left := (float(screen_rect.position.x) - _pan_x) / zoom - float(origin_cell.x)
	var top := (float(screen_rect.position.y) - _pan_y) / zoom - float(origin_cell.y)
	var right := (float(screen_rect.end.x) - _pan_x) / zoom - float(origin_cell.x)
	var bottom := (float(screen_rect.end.y) - _pan_y) / zoom - float(origin_cell.y)
	return Rect2(left, top, right - left, bottom - top)
