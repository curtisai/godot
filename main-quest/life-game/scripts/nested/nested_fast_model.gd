extends RefCounted

signal changed

const Pattern = preload("res://scripts/nested/nested_pattern.gd")
const LifeModel = preload("res://scripts/life_model.gd")
const PlayMode = LifeModel.PlayMode

var _legacy_n := 0
var _initial: Dictionary
var _timeline: Array[Dictionary] = []
var _cursor := 0
var _mode := PlayMode.STOPPED


func load_cells(cells: Array[Vector2i]) -> void:
	_load(cells, 0)


func _live_set(cells: Array[Vector2i]) -> Dictionary:
	var live := {}
	for cell in cells:
		live[cell] = true
	return live


func _load(cells: Array[Vector2i], legacy_n: int) -> void:
	_legacy_n = legacy_n
	_initial = _live_set(cells)
	_reset_to_entry()


func get_cells() -> Array[Vector2i]:
	var cells: Array[Vector2i] = []
	if not _timeline.is_empty():
		cells.assign(_timeline[_cursor].keys())
	return cells


# Temporary adapter for the bounded renderer. Only the returned view is
# clipped to [0, n) on each axis; outside births still affect future steps.
func load_bits(bits: Array[bool], n: int) -> void:
	if n <= 0 or bits.size() != n * n:
		return
	_load(Pattern.meta_bits_to_regular_cells(bits, n), n)


func get_bits() -> Array[bool]:
	return Pattern.clip_to_meta_bits(get_cells(), Vector2i.ZERO, _legacy_n)


# Only a regular run already reverting needs pre-entry history. Keep the
# entry snapshot as Reset's target. History uses the same format as the load.
func resume_reverse(past: Array[Array]) -> void:
	if past.is_empty() or _timeline.is_empty():
		return
	_timeline.clear()
	for snapshot in past:
		if _legacy_n > 0:
			snapshot = Pattern.meta_bits_to_regular_cells(snapshot, _legacy_n)
		_timeline.append(_live_set(snapshot))
	_cursor = _timeline.size()
	_timeline.append(_initial)
	start_backward()


func generation() -> int:
	return _cursor


func history_length() -> int:
	return _timeline.size()


func get_play_mode() -> int:
	return _mode


func can_step_backward() -> bool:
	return _cursor > 0


func step_forward() -> bool:
	return _mode == PlayMode.STOPPED and _move(1)


func step_backward() -> bool:
	return _mode == PlayMode.STOPPED and _move(-1)


func _move(direction: int) -> bool:
	if _timeline.is_empty() or _cursor + direction < 0:
		return false
	if _cursor + direction == _timeline.size():
		_timeline.append(LifeModel.next_generation(_timeline[_cursor]))
	_cursor += direction
	if _cursor == 0:
		_mode = PlayMode.STOPPED
	changed.emit()
	return true


func _set_mode(mode: PlayMode) -> void:
	if not _timeline.is_empty() and _mode != mode:
		_mode = mode
		changed.emit()


func start_forward() -> void:
	_set_mode(PlayMode.FORWARD)


func start_backward() -> void:
	_set_mode(PlayMode.BACKWARD if can_step_backward() else PlayMode.STOPPED)


func stop() -> void:
	_set_mode(PlayMode.STOPPED)


func reset() -> void:
	if not _timeline.is_empty():
		_reset_to_entry()


func _reset_to_entry() -> void:
	_mode = PlayMode.STOPPED
	_cursor = 0
	_timeline = [_initial]
	changed.emit()


func tick() -> bool:
	return _mode != PlayMode.STOPPED and _move(1 if _mode == PlayMode.FORWARD else -1)
