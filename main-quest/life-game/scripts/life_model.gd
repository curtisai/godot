extends RefCounted
# Pure simulation logic for Conway's Game of Life.
#
# `RefCounted` gives us a plain object managed by reference counting, not a
# scene node. Keeping rules in a plain object (no rendering, no input, no scene
# tree) means tests can run headless and the same model can later be reused by
# the C# port as a specification.

# Signals are Godot's observer pattern: when our state changes we emit
# `changed`, and the scene (view + HUD) listens and refreshes itself. The model
# never needs to know that rendering or UI exists.
signal changed

# Playback state machine: stopped/paused, auto-playing forward, or auto-playing
# backward ("revert"). Rendering never drives time; a scene Timer calls tick().
enum PlayMode { STOPPED, FORWARD, BACKWARD }

# A run is a linear timeline of generation snapshots. `_cursor` is the current
# generation index; index 0 is the run's initial pattern. We keep every
# snapshot so Revert can show exact past states (Conway's Life cannot be
# inverted mathematically). Each snapshot is a set: Dictionary mapping Vector2i
# cell -> true. Never mutate a stored snapshot in place — copy before editing.
var _timeline: Array[Dictionary] = []
var _cursor: int = 0
var _play_mode: int = PlayMode.STOPPED


func _init() -> void:
	_timeline.append({})


# --- Read-only state -------------------------------------------------------

func get_live_cells() -> Array[Vector2i]:
	return cells_at_generation(_cursor)


func cells_at_generation(index: int) -> Array[Vector2i]:
	var result: Array[Vector2i] = []
	for cell in _timeline[index]:
		result.append(cell)
	return result


func is_alive(cell: Vector2i) -> bool:
	return _timeline[_cursor].has(cell)


func generation() -> int:
	return _cursor


func history_length() -> int:
	return _timeline.size()


func get_play_mode() -> int:
	return _play_mode


func can_step_backward() -> bool:
	return _cursor > 0


# --- Editing (only while stopped) ------------------------------------------

func toggle_cell(cell: Vector2i) -> bool:
	if _play_mode != PlayMode.STOPPED:
		return false
	# Duplicate the current snapshot so we never mutate a snapshot that may be
	# shared with the timeline. Editing starts a fresh run: discard all history
	# and make this edited grid generation 0.
	var snapshot: Dictionary = _timeline[_cursor].duplicate()
	if snapshot.has(cell):
		snapshot.erase(cell)
	else:
		snapshot[cell] = true
	_timeline.clear()
	_timeline.append(snapshot)
	_cursor = 0
	changed.emit()
	return true


func load_pattern(cells: Array[Vector2i]) -> bool:
	if _play_mode != PlayMode.STOPPED:
		return false
	var snapshot: Dictionary = {}
	for cell in cells:
		snapshot[cell] = true
	_timeline.clear()
	_timeline.append(snapshot)
	_cursor = 0
	changed.emit()
	return true


# --- Single-step movement (only while stopped) -----------------------------

func step_forward() -> bool:
	if _play_mode != PlayMode.STOPPED:
		return false
	_advance_forward()
	changed.emit()
	return true


func step_backward() -> bool:
	if _play_mode != PlayMode.STOPPED or _cursor == 0:
		return false
	_cursor -= 1
	changed.emit()
	return true


func _advance_forward() -> void:
	if _cursor < _timeline.size() - 1:
		# We already saved this generation earlier (e.g. after reverting);
		# reuse the exact snapshot instead of recomputing it.
		_cursor += 1
	else:
		var next_cells: Dictionary = next_generation(_timeline[_cursor])
		_timeline.append(next_cells)
		_cursor += 1


# --- Playback control -------------------------------------------------------

func start_forward() -> void:
	if _play_mode == PlayMode.FORWARD:
		return
	_play_mode = PlayMode.FORWARD
	changed.emit()


func start_backward() -> void:
	if not can_step_backward():
		stop()
		return
	if _play_mode == PlayMode.BACKWARD:
		return
	_play_mode = PlayMode.BACKWARD
	changed.emit()


func stop() -> void:
	if _play_mode == PlayMode.STOPPED:
		return
	_play_mode = PlayMode.STOPPED
	changed.emit()


func reset() -> void:
	# Reset always works (even while playing): stop, discard all later
	# snapshots, and restore the run's initial pattern as generation 0.
	_play_mode = PlayMode.STOPPED
	var initial: Dictionary = _timeline[0].duplicate()
	_timeline.clear()
	_timeline.append(initial)
	_cursor = 0
	changed.emit()


# Called by the scene's Timer while auto-playing. Returns true if it advanced.
func tick() -> bool:
	if _play_mode == PlayMode.STOPPED:
		return false
	if _play_mode == PlayMode.FORWARD:
		_advance_forward()
		changed.emit()
		return true
	# BACKWARD: walk over stored snapshots; never recompute old states.
	if _cursor > 0:
		_cursor -= 1
		if _cursor == 0:
			_play_mode = PlayMode.STOPPED
		changed.emit()
		return true
	_play_mode = PlayMode.STOPPED
	changed.emit()
	return false


# --- Conway's Game of Life rules -------------------------------------------

# Compute one synchronous generation from a set of live cells.
#
# A live-cell set is a Dictionary used as a hash set: keys are Vector2i cell
# coordinates and values are always true. (Dictionary lookup is O(1), and an
# unbounded grid needs only the cells that actually exist.)
#
# Life is synchronous: every cell's fate is decided from the *same* snapshot,
# so we first count neighbors, then build a brand-new set for the next
# generation without mutating the input set.
static func next_generation(live_cells: Dictionary) -> Dictionary:
	# Count how many live neighbors touch every position around live cells.
	# We only need to consider positions adjacent to live cells: any cell with
	# no live neighbors stays dead (dead cells need exactly 3 to be born).
	var neighbor_counts: Dictionary = {}
	for cell in live_cells:
		var pos: Vector2i = cell
		for dx in [-1, 0, 1]:
			for dy in [-1, 0, 1]:
				if dx == 0 and dy == 0:
					continue
				var neighbor := pos + Vector2i(dx, dy)
				neighbor_counts[neighbor] = neighbor_counts.get(neighbor, 0) + 1

	var next_live: Dictionary = {}
	for cell in neighbor_counts:
		var count: int = neighbor_counts[cell]
		# B3/S23 rules:
		# - a dead cell with exactly 3 live neighbors is born;
		# - a live cell with 2 or 3 live neighbors survives;
		# - all other live cells die (under/overpopulation).
		# A live cell with 0 neighbors is absent from neighbor_counts, so it
		# naturally dies too.
		if count == 3 or (count == 2 and live_cells.has(cell)):
			next_live[cell] = true
	return next_live
