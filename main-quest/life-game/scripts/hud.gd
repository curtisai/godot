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

const PatternCatalog = preload("res://scripts/pattern_catalog.gd")
const LifeModel = preload("res://scripts/life_model.gd")

var _generation_label: Label
var _state_label: Label
var _speed_label: Label
var _speed_slider: HSlider
var _start_button: Button
var _stop_button: Button
var _revert_button: Button
var _step_forward_button: Button
var _step_backward_button: Button
var _reset_button: Button
var _view_all_button: Button
var _pattern_buttons: Array[Button] = []


func _ready() -> void:
	var panel := PanelContainer.new()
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
func update_state(play_mode: int, generation: int, can_step_backward: bool) -> void:
	var is_playing: bool = play_mode != LifeModel.PlayMode.STOPPED
	_generation_label.text = "Generation: %d" % generation
	if play_mode == LifeModel.PlayMode.FORWARD:
		_state_label.text = "Playing forward"
	elif play_mode == LifeModel.PlayMode.BACKWARD:
		_state_label.text = "Reverting backward"
	else:
		_state_label.text = "Stopped"
	_start_button.disabled = false
	_reset_button.disabled = false
	_view_all_button.disabled = false
	_stop_button.disabled = not is_playing
	_revert_button.disabled = not can_step_backward
	_step_backward_button.disabled = is_playing or not can_step_backward
	_step_forward_button.disabled = is_playing
	for button in _pattern_buttons:
		button.disabled = is_playing
