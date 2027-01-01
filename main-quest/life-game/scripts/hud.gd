extends CanvasLayer
# On-screen control panel.
#
# CanvasLayer puts UI on its own layer independent of the board's Node2D
# transform (pan/zoom never moves the HUD). Controls are built in code here:
# Control nodes use anchors/containers to lay themselves out, so containers
# (VBoxContainer, GridContainer, PanelContainer) handle sizing and spacing.
#
# The HUD only emits intent signals ("start requested", "pattern selected");
# main.gd connects them to the model. This keeps UI separate from rules.
# Controls consume mouse events before BoardView's `_unhandled_input` sees
# them, and the panel explicitly stops mouse events so clicks over the panel
# never toggle cells behind it.

signal start_requested
signal stop_requested
signal revert_requested
signal step_forward_requested
signal step_backward_requested
signal reset_requested
signal pattern_selected(pattern_name: String)
signal speed_changed(speed: float)
signal view_all_requested
signal nested_requested
signal grid_selected(n: int)
signal nested_type_selected(nested_type: int)

enum Mode { REGULAR, CROP, ENTERING, NESTED, EXITING }
enum NestedType { FAST, SLOW }

const PatternCatalog = preload("res://scripts/pattern_catalog.gd")
const LifeModel = preload("res://scripts/life_model.gd")

var _generation_label: Label
var _state_label: Label
var _nested_progress: ProgressBar
var _speed_label: Label
var _speed_slider: HSlider
var _start_button: Button
var _stop_button: Button
var _revert_button: Button
var _step_forward_button: Button
var _step_backward_button: Button
var _reset_button: Button
var _view_all_button: Button
var _nested_button: Button
var _grid: OptionButton
var _grid_index := 2
var _nested_type_selector: OptionButton
var _nested_type := NestedType.FAST
var _panel: PanelContainer
var _pattern_buttons: Array[Button] = []


func _ready() -> void:
	var panel := PanelContainer.new()
	_panel = panel
	panel.position = Vector2(12, 12)
	# STOP makes this Control consume mouse clicks on its whole rectangle,
	# including empty padding, so BoardView (which listens in `_unhandled_input`)
	# never sees them.
	panel.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(panel)

	var margin := MarginContainer.new()
	margin.add_theme_constant_override("margin_left", 12)
	margin.add_theme_constant_override("margin_top", 12)
	margin.add_theme_constant_override("margin_right", 12)
	margin.add_theme_constant_override("margin_bottom", 12)
	panel.add_child(margin)

	var vbox := VBoxContainer.new()
	margin.add_child(vbox)

	_generation_label = Label.new()
	_generation_label.text = "Generation: 0"
	vbox.add_child(_generation_label)

	_state_label = Label.new()
	_state_label.text = "Stopped"
	vbox.add_child(_state_label)

	_nested_progress = ProgressBar.new()
	_nested_progress.show_percentage = false
	_nested_progress.step = 0.0
	_nested_progress.custom_minimum_size.y = 10
	_nested_progress.hide()
	vbox.add_child(_nested_progress)

	# HSlider is a Control for picking a number in a range. Range supplies
	# min_value/max_value/step/value; `value_changed` fires continuously while
	# dragging, so the main controller can adjust playback speed live.
	_speed_label = Label.new()
	_speed_label.text = "Speed: 8 gen/s"
	vbox.add_child(_speed_label)
	_speed_slider = HSlider.new()
	_speed_slider.min_value = 1.0
	_speed_slider.max_value = 30.0
	_speed_slider.step = 1.0
	_speed_slider.value = 8.0
	_speed_slider.custom_minimum_size = Vector2(220, 0)
	_speed_slider.value_changed.connect(_on_speed_slider_changed)
	vbox.add_child(_speed_slider)

	var patterns_title := Label.new()
	patterns_title.text = "Patterns"
	vbox.add_child(patterns_title)

	var pattern_grid := GridContainer.new()
	pattern_grid.columns = 2
	vbox.add_child(pattern_grid)
	for pattern_name in PatternCatalog.get_names():
		var button := Button.new()
		button.text = pattern_name
		# `bind` attaches the name to the callable; `pressed` emits no args.
		button.pressed.connect(_on_pattern_button_pressed.bind(pattern_name))
		pattern_grid.add_child(button)
		_pattern_buttons.append(button)

	vbox.add_child(HSeparator.new())

	var controls := GridContainer.new()
	controls.columns = 2
	vbox.add_child(controls)

	_start_button = _add_control_button(controls, "Start")
	_start_button.pressed.connect(func(): start_requested.emit())
	_stop_button = _add_control_button(controls, "Stop")
	_stop_button.pressed.connect(func(): stop_requested.emit())
	_revert_button = _add_control_button(controls, "Revert")
	_revert_button.pressed.connect(func(): revert_requested.emit())
	_step_backward_button = _add_control_button(controls, "Step Back")
	_step_backward_button.pressed.connect(func(): step_backward_requested.emit())
	_step_forward_button = _add_control_button(controls, "Step Forward")
	_step_forward_button.pressed.connect(func(): step_forward_requested.emit())
	_reset_button = _add_control_button(controls, "Reset")
	_reset_button.pressed.connect(func(): reset_requested.emit())
	_view_all_button = _add_control_button(controls, "View All")
	_view_all_button.pressed.connect(func(): view_all_requested.emit())
	_nested_button = _add_control_button(controls, "Enter Nested")
	_nested_button.pressed.connect(func(): nested_requested.emit())
	var label := Label.new()
	label.text = "Grid"
	controls.add_child(label)
	_grid = OptionButton.new()
	_grid.add_item("4×4 (fast)", 4)
	_grid.add_item("6×6 (medium)", 6)
	_grid.add_item("8×8 (slow)", 8)
	_grid.select(_grid_index)
	_grid.item_selected.connect(_on_grid_selected)
	controls.add_child(_grid)
	var type_label := Label.new()
	type_label.text = "Nested type"
	controls.add_child(type_label)
	_nested_type_selector = OptionButton.new()
	_nested_type_selector.add_item("Fast (for fun)", NestedType.FAST)
	_nested_type_selector.add_item("Slow-motion (genuine)", NestedType.SLOW)
	_nested_type_selector.select(0)
	_nested_type_selector.item_selected.connect(_on_nested_type_selected)
	controls.add_child(_nested_type_selector)
	_update_selectors(false)


func _update_selectors(locked: bool) -> void:
	_nested_type_selector.disabled = locked
	_grid.disabled = locked or _nested_type == NestedType.FAST


func _on_grid_selected(index: int) -> void:
	if _grid.disabled:
		_grid.select(_grid_index)
		return
	_grid_index = index
	grid_selected.emit(_grid.get_item_id(index))


func _on_nested_type_selected(index: int) -> void:
	if _nested_type_selector.disabled:
		_nested_type_selector.select(_nested_type_selector.get_item_index(_nested_type))
		return
	_nested_type = _nested_type_selector.get_item_id(index)
	_update_selectors(false)
	nested_type_selected.emit(_nested_type)


func panel_right() -> float:
	return _panel.get_rect().end.x


func show_nested_error() -> void:
	var dialog := AcceptDialog.new()
	dialog.dialog_text = "Nested mode requires GPU compute support.\nCould not load the nested field."
	dialog.close_requested.connect(dialog.queue_free)
	dialog.confirmed.connect(dialog.queue_free)
	add_child(dialog)
	dialog.popup_centered()


func _add_control_button(parent: Control, label_text: String) -> Button:
	var button := Button.new()
	button.text = label_text
	parent.add_child(button)
	return button


func _on_pattern_button_pressed(pattern_name: String) -> void:
	pattern_selected.emit(pattern_name)


func _on_speed_slider_changed(value: float) -> void:
	var speed := int(round(value))
	_speed_label.text = "Speed: %d gen/s" % speed
	speed_changed.emit(float(speed))


# Called by main.gd whenever the model changes. Enforces which controls are
# valid in each state (e.g. no stepping/editing while auto-playing) and shows
# the current playback direction.
func update_state(play_mode: int, generation: int, can_step_backward: bool, mode := Mode.REGULAR) -> void:
	if mode == Mode.NESTED:
		update_nested_playback("Stopped", 0.0, false, false, false, false)
		return
	_update_timeline(play_mode, can_step_backward, mode)
	_generation_label.text = "Generation: %d" % generation if mode == Mode.REGULAR else "Nested Life"


func update_nested_fast(play_mode: int, meta_generation: int, can_step_backward: bool) -> void:
	_update_timeline(play_mode, can_step_backward, Mode.NESTED)
	_generation_label.text = "Nested (Fast): gen %d" % meta_generation
	_state_label.text = "Fast: " + _state_label.text


func _update_timeline(play_mode: int, can_step_backward: bool, mode: Mode) -> void:
	var locked := mode in [Mode.CROP, Mode.ENTERING, Mode.EXITING]
	_nested_progress.hide()
	_speed_label.text = "Speed: %d gen/s" % int(_speed_slider.value)
	if mode == Mode.CROP:
		_state_label.text = "Crop: click or Enter to keep · Esc to cancel"
	elif locked:
		_state_label.text = "Switching view…"
	elif play_mode == LifeModel.PlayMode.FORWARD:
		_state_label.text = "Playing forward"
	elif play_mode == LifeModel.PlayMode.BACKWARD:
		_state_label.text = "Reverting backward"
	else:
		_state_label.text = "Stopped"
	var is_playing := play_mode != LifeModel.PlayMode.STOPPED
	_update_shared_controls(mode, is_playing, not locked, can_step_backward)
	_start_button.disabled = locked
	_reset_button.disabled = locked
	_stop_button.disabled = locked or not is_playing
	_step_forward_button.disabled = locked or is_playing


# Slow-motion has no timeline history. The controller supplies progress and actions.
func update_nested_playback(status_text: String, progress_ratio: float, can_start: bool,
		can_stop: bool, can_step_forward: bool, can_reset: bool, meta_generation: int = 0) -> void:
	_generation_label.text = "Slow-motion · meta-gen %d" % meta_generation
	_state_label.text = status_text
	_nested_progress.value = progress_ratio * 100.0
	_nested_progress.show()
	_speed_label.text = "Speed: N/A (slow-motion)"
	_update_shared_controls(Mode.NESTED, false, false, false)
	_start_button.disabled = not can_start
	_stop_button.disabled = not can_stop
	_step_forward_button.disabled = not can_step_forward
	_reset_button.disabled = not can_reset


func _update_shared_controls(mode: Mode, is_playing: bool, timeline_enabled: bool, can_step_backward: bool) -> void:
	var locked := mode != Mode.REGULAR
	var transition := mode == Mode.ENTERING or mode == Mode.EXITING
	_update_selectors(locked)
	_nested_button.disabled = transition or mode == Mode.CROP
	_nested_button.text = "Exit Nested" if mode in [Mode.NESTED, Mode.EXITING] else "Enter Nested"
	_speed_slider.editable = timeline_enabled
	_view_all_button.disabled = transition
	_revert_button.disabled = not timeline_enabled or not can_step_backward
	_step_backward_button.disabled = is_playing or _revert_button.disabled
	for button in _pattern_buttons:
		button.disabled = locked or is_playing
