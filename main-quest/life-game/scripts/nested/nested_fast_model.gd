extends RefCounted

signal changed

const Pattern = preload("res://scripts/nested/nested_pattern.gd")
const PlayMode = preload("res://scripts/life_model.gd").PlayMode

var _n := 0
var _initial: Array[bool] = []
var _timeline: Array[Array] = []
var _cursor := 0
var _mode := PlayMode.STOPPED


func load_bits(bits: Array[bool], n: int) -> void:
	if n <= 0 or bits.size() != n * n:
		return
	_n = n
	_initial = bits.duplicate()
	reset()


# Only a regular run already reverting needs pre-entry history. Keep the
# entry snapshot as Reset's target even when replaying that cropped past.
func resume_reverse(past: Array[Array]) -> void:
	if past.is_empty() or _n == 0:
		return
	_timeline = past.duplicate(true)
	_cursor = _timeline.size()
	_timeline.append(_initial)
	start_backward()


func get_bits() -> Array[bool]:
	if _timeline.is_empty():
		return []
	return _timeline[_cursor].duplicate()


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
	if _n == 0 or _cursor + direction < 0:
		return false
	if _cursor + direction == _timeline.size():
		_timeline.append(Pattern.next_meta_bits(_timeline[_cursor], _n))
	_cursor += direction
	if _cursor == 0:
		_mode = PlayMode.STOPPED
	changed.emit()
	return true


func _set_mode(mode: PlayMode) -> void:
	if _n > 0 and _mode != mode:
		_mode = mode
		changed.emit()


func start_forward() -> void:
	_set_mode(PlayMode.FORWARD)


func start_backward() -> void:
	_set_mode(PlayMode.BACKWARD if can_step_backward() else PlayMode.STOPPED)


func stop() -> void:
	_set_mode(PlayMode.STOPPED)


func reset() -> void:
	if _n == 0:
		return
	_mode = PlayMode.STOPPED
	_cursor = 0
	_timeline = [_initial]
	changed.emit()


func tick() -> bool:
	return _mode != PlayMode.STOPPED and _move(1 if _mode == PlayMode.FORWARD else -1)
