extends RefCounted

const LifeModel = preload("res://scripts/life_model.gd")
const NESTED_DEFAULT_N := 8


static func _bounds(live_cells: Array[Vector2i]) -> Rect2i:
	var first := live_cells[0]
	var last := first
	for cell in live_cells:
		first = first.min(cell)
		last = last.max(cell)
	return Rect2i(first, last - first + Vector2i.ONE)


static func bounds_fit(live_cells: Array[Vector2i], n: int = NESTED_DEFAULT_N) -> bool:
	if n <= 0:
		return false
	if live_cells.is_empty():
		return true
	# A nonempty span that overflows Rect2i has a nonpositive size.
	var size := _bounds(live_cells).size
	return size.x > 0 and size.y > 0 and size.x <= n and size.y <= n


static func centered_origin(live_cells: Array[Vector2i], n: int = NESTED_DEFAULT_N) -> Vector2i:
	if n <= 0 or live_cells.is_empty():
		return Vector2i.ZERO
	var bounds := _bounds(live_cells)
	var padding := Vector2i(floori((n - bounds.size.x) / 2.0), floori((n - bounds.size.y) / 2.0))
	return bounds.position - padding


static func crop_origin_for_center(center_cell: Vector2i, n: int = NESTED_DEFAULT_N) -> Vector2i:
	if n <= 0:
		return Vector2i.ZERO
	return center_cell - Vector2i(n, n) / 2


static func clip_to_meta_bits(live_cells: Array[Vector2i], origin_cell: Vector2i, n: int = NESTED_DEFAULT_N) -> Array[bool]:
	var bits: Array[bool] = []
	if n <= 0:
		return bits
	bits.resize(n * n)
	for cell in live_cells:
		var x := cell.x - origin_cell.x
		var y := cell.y - origin_cell.y
		if x >= 0 and x < n and y >= 0 and y < n:
			bits[y * n + x] = true
	return bits


static func meta_bits_to_regular_cells(meta_bits: Array[bool], n: int = NESTED_DEFAULT_N) -> Array[Vector2i]:
	var cells: Array[Vector2i] = []
	if n <= 0 or meta_bits.size() != n * n:
		return cells
	for y in n:
		for x in n:
			if meta_bits[y * n + x]:
				cells.append(Vector2i(x, y))
	return cells


static func next_meta_bits(meta_bits: Array[bool], n: int = NESTED_DEFAULT_N) -> Array[bool]:
	if n <= 0 or meta_bits.size() != n * n:
		return []
	var live := {}
	for cell in meta_bits_to_regular_cells(meta_bits, n):
		live[cell] = true
	# Discard births outside the grid before the next bounded step.
	var next_cells: Array[Vector2i] = []
	next_cells.assign(LifeModel.next_generation(live).keys())
	return clip_to_meta_bits(next_cells, Vector2i.ZERO, n)
