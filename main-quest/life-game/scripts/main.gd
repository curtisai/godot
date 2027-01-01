extends Node2D
# Main scene controller: owns the LifeModel and wires the board view, HUD,
# pattern library and playback Timer together via signals.

const LifeModel = preload("res://scripts/life_model.gd")
const PatternCatalog = preload("res://scripts/pattern_catalog.gd")
const BoardView = preload("res://scripts/board_view.gd")
const HUD = preload("res://scripts/hud.gd")

const DEFAULT_GENERATIONS_PER_SECOND := 8.0

@onready var board_view: BoardView = $BoardView
@onready var hud: HUD = $HUD
@onready var timer: Timer = $Timer
var model: LifeModel = LifeModel.new()
var _generations_per_second: float = DEFAULT_GENERATIONS_PER_SECOND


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
    timer.timeout.connect(_on_tick_timeout)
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
    hud.update_state(play_mode, model.generation(), model.can_step_backward())
    # A Timer node emits `timeout` repeatedly once started. Switching between
    # forward and backward keeps it running; stopping pauses it.
    if is_playing:
        if timer.is_stopped():
            timer.start()
    else:
        timer.stop()
