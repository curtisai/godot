extends RefCounted
# Built-in library of classic Conway's Life patterns.
#
# Patterns are static constant data written as ASCII grids: `#` is a live cell
# and `.` is dead. A `const` Dictionary is read-only data shared by the whole
# script, and static functions let the HUD and controller ask for patterns
# without creating an object instance. Coordinates are relative (top-left of
# the pattern's bounding box is near (0, 0)).

const PATTERN_ROWS := {
	"Block": ["##", "##"],
	"Beehive": [".##.", "#..#", ".##."],
	"Loaf": [".##.", "#..#", ".#.#", "..#."],
	"Boat": ["##.", "#.#", ".#."],
	"Blinker": ["###"],
	"Toad": [".###", "###."],
	"Beacon": ["##..", "##..", "..##", "..##"],
	"Pulsar": [
		"..###...###..",
		".............",
		"#....#.#....#",
		"#....#.#....#",
		"#....#.#....#",
		"..###...###..",
		".............",
		"..###...###..",
		"#....#.#....#",
		"#....#.#....#",
		"#....#.#....#",
		".............",
		"..###...###..",
	],
	"Glider": [".#.", "..#", "###"],
	"Lightweight spaceship (LWSS)": [".#..#", "#....", "#...#", "####."],
	"R-pentomino": [".##", "##.", ".#."],
	"Gosper glider gun": [
		"........................#...........",
		"......................#.#...........",
		"............##......##............##",
		"...........#...#....##............##",
		"##........#.....#...##..............",
		"##........#...#.##....#.#...........",
		"..........#.....#.......#...........",
		"...........#...#....................",
		"............##......................",
	],
}


# Names in catalog display order (Dictionary preserves insertion order).
static func get_names() -> Array[String]:
	var result: Array[String] = []
	for name in PATTERN_ROWS.keys():
		result.append(name)
	return result


# Convert a pattern's ASCII rows to relative cell coordinates. Unknown names
# return an empty array so callers can safely treat them as "nothing".
static func get_cells(name: String) -> Array[Vector2i]:
	var result: Array[Vector2i] = []
	if not PATTERN_ROWS.has(name):
		return result
	var rows: Array = PATTERN_ROWS[name]
	for y in rows.size():
		var row: String = rows[y]
		for x in row.length():
			if row[x] == "#":
				result.append(Vector2i(x, y))
	return result


# Return pattern cells translated so the bounding-box center lands on `center`.
# floor((min + max) / 2) makes even-sized patterns pick the upper-left center.
static func get_centered_cells(name: String, center: Vector2i) -> Array[Vector2i]:
	var cells := get_cells(name)
	if cells.is_empty():
		return cells
	var min_x: int = cells[0].x
	var max_x: int = cells[0].x
	var min_y: int = cells[0].y
	var max_y: int = cells[0].y
	for cell in cells:
		min_x = mini(min_x, cell.x)
		max_x = maxi(max_x, cell.x)
		min_y = mini(min_y, cell.y)
		max_y = maxi(max_y, cell.y)
	var bounds_center := Vector2i(floori((min_x + max_x) / 2.0), floori((min_y + max_y) / 2.0))
	var offset := center - bounds_center
	var result: Array[Vector2i] = []
	for cell in cells:
		result.append(cell + offset)
	return result
