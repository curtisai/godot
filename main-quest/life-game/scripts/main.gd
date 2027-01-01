extends Node2D
# Main scene controller: owns the LifeModel and wires the board view, HUD,
# pattern library and playback Timer together via signals.

const LifeModel = preload("res://scripts/life_model.gd")
const PatternCatalog = preload("res://scripts/pattern_catalog.gd")
const BoardView = preload("res://scripts/board_view.gd")
const HUD = preload("res://scripts/hud.gd")
const NestedPattern = preload("res://scripts/nested/nested_pattern.gd")
const NestedEngine = preload("res://scripts/nested/nested_engine.gd")
const NestedRenderer = preload("res://scripts/nested/nested_renderer.gd")

const DEFAULT_GENERATIONS_PER_SECOND := 8.0

@onready var board_view: BoardView = $BoardView
@onready var hud: HUD = $HUD
@onready var timer: Timer = $Timer
var model: LifeModel = LifeModel.new()
var _generations_per_second: float = DEFAULT_GENERATIONS_PER_SECOND
var _mode := HUD.Mode.REGULAR
var _grid_n := NestedPattern.NESTED_DEFAULT_N
var _engine: NestedEngine


func _ready() -> void:
    timer.wait_time = 1.0 / _generations_per_second
    model.changed.connect(_refresh)
    board_view.cell_clicked.connect(_on_cell_clicked)
    hud.start_requested.connect(model.start_forward)
    hud.stop_requested.connect(model.stop)
    hud.revert_requested.connect(model.start_backward)
    hud.step_forward_requested.connect(model.step_forward)
    hud.step_backward_requested.connect(model.step_backward)
    hud.reset_requested.connect(model.reset)
    hud.pattern_selected.connect(_on_pattern_selected)
    hud.speed_changed.connect(_on_speed_changed)
    hud.view_all_requested.connect(board_view.view_all)
    hud.grid_selected.connect(func(n): _grid_n = n)
    hud.nested_requested.connect(_toggle_nested)
    board_view.crop_confirmed.connect(_enter_nested)
    board_view.crop_cancelled.connect(_cancel_crop)
    timer.timeout.connect(_on_tick_timeout)
    _refresh()


func _toggle_nested() -> void:
    if _mode == HUD.Mode.NESTED:
        _leave_nested()
    elif _mode == HUD.Mode.REGULAR:
        var cells := model.get_live_cells()
        if NestedPattern.bounds_fit(cells, _grid_n):
            _enter_nested(NestedPattern.centered_origin(cells, _grid_n))
        else:
            _mode = HUD.Mode.CROP
            board_view.begin_crop(_grid_n)
            _refresh()


func _cancel_crop() -> void:
    board_view.end_crop()
    _mode = HUD.Mode.REGULAR
    _refresh()


func _enter_nested(origin: Vector2i) -> void:
    _mode = HUD.Mode.ENTERING
    _refresh()
    var bits := NestedPattern.clip_to_meta_bits(model.get_live_cells(), origin, _grid_n)
    _engine = NestedEngine.new()
    add_child(_engine)
    var renderer := NestedRenderer.new()
    if not _engine.load_meta_bits(bits, _grid_n) or not renderer.set_field(
            _engine.get_packed_field_copy(), _engine.get_field_info()):
        _engine.free()
        _cancel_crop()
        hud.show_nested_error()
        return
    model.stop()
    await board_view.enter_nested(renderer, _engine.get_field_info(), origin, hud.panel_right())
    _mode = HUD.Mode.NESTED
    _refresh()


func regular_cells(bits: Array[bool]) -> Array[Vector2i]:
    var cells := NestedPattern.meta_bits_to_regular_cells(bits, _grid_n)
    var origin := NestedPattern.crop_origin_for_center(Vector2i.ZERO, _grid_n)
    for i in cells.size():
        cells[i] += origin
    return cells


func _leave_nested() -> void:
    _mode = HUD.Mode.EXITING
    model.load_pattern(regular_cells(_engine.get_meta_bits()))
    _engine.free()
    await board_view.leave_nested(NestedPattern.crop_origin_for_center(Vector2i.ZERO, _grid_n))
    _mode = HUD.Mode.REGULAR
    _refresh()


func _on_cell_clicked(cell: Vector2i) -> void:
    model.toggle_cell(cell)


func _on_pattern_selected(pattern_name: String) -> void:
    var center := board_view.view_center_cell()
    model.load_pattern(PatternCatalog.get_centered_cells(pattern_name, center))


func _on_speed_changed(speed: float) -> void:
    # Timer.wait_time is seconds between timeout signals; speed is
    # generations/second. Changing it while the Timer runs adjusts the live
    # cadence for the next generation.
    _generations_per_second = clampf(speed, 1.0, 30.0)
    timer.wait_time = 1.0 / _generations_per_second


func _on_tick_timeout() -> void:
    model.tick()


func _refresh() -> void:
    board_view.set_live_cells(model.get_live_cells())
    var play_mode: int = model.get_play_mode()
    var is_playing: bool = play_mode != LifeModel.PlayMode.STOPPED
    hud.update_state(play_mode, model.generation(), model.can_step_backward(), _mode)
    # A Timer node emits `timeout` repeatedly once started. Switching between
    # forward and backward keeps it running; stopping pauses it.
    # Suspend the clock during placement so cancelling retains even the
    # original playback direction, cursor and forward history.
    if is_playing and _mode == HUD.Mode.REGULAR:
        if timer.is_stopped():
            timer.start()
    else:
        timer.stop()
