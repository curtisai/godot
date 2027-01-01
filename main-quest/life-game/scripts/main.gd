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
const NestedFastModel = preload("res://scripts/nested/nested_fast_model.gd")

const DEFAULT_GENERATIONS_PER_SECOND := 8.0

@onready var board_view: BoardView = $BoardView
@onready var hud: HUD = $HUD
@onready var timer: Timer = $Timer
var model: LifeModel = LifeModel.new()
var _generations_per_second: float = DEFAULT_GENERATIONS_PER_SECOND
var _mode := HUD.Mode.REGULAR
var _grid_n := NestedPattern.NESTED_DEFAULT_N
var _nested_type := HUD.NestedType.FAST
var _fast: NestedFastModel
var _engine: NestedEngine
var _nested_playing := false
var _meta_generation := 0
var _progress_ratio := 0.0


func _ready() -> void:
    timer.wait_time = 1.0 / _generations_per_second
    model.changed.connect(_refresh)
    board_view.cell_clicked.connect(_on_cell_clicked)
    hud.start_requested.connect(_start)
    hud.stop_requested.connect(_stop)
    hud.revert_requested.connect(_revert)
    hud.step_forward_requested.connect(_step_forward)
    hud.step_backward_requested.connect(_step_backward)
    hud.reset_requested.connect(_reset)
    hud.pattern_selected.connect(_on_pattern_selected)
    hud.speed_changed.connect(_on_speed_changed)
    hud.view_all_requested.connect(board_view.view_all)
    hud.grid_selected.connect(func(n): _grid_n = n)
    hud.nested_type_selected.connect(func(type): _nested_type = type)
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
    var direction := model.get_play_mode()
    var renderer := NestedRenderer.new()
    if _nested_type == HUD.NestedType.FAST:
        if not renderer.set_meta_bits(bits, _grid_n):
            _cancel_crop()
            hud.show_nested_error()
            return
        _fast = NestedFastModel.new()
        _fast.load_bits(bits, _grid_n)
        if direction == LifeModel.PlayMode.FORWARD:
            _fast.start_forward()
        elif direction == LifeModel.PlayMode.BACKWARD:
            var past: Array[Array] = []
            for i in model.generation():
                past.append(NestedPattern.clip_to_meta_bits(model.cells_at_generation(i), origin, _grid_n))
            _fast.resume_reverse(past)
    elif not _load_slow(bits, renderer):
        _cancel_crop()
        hud.show_nested_error()
        return
    model.stop()
    await board_view.enter_nested(renderer, NestedEngine.field_info_for_grid(_grid_n), origin, hud.panel_right())
    _mode = HUD.Mode.NESTED
    if _fast != null:
        _fast.changed.connect(_refresh_fast)
        _refresh_fast()
    else:
        _nested_playing = direction != LifeModel.PlayMode.STOPPED
        _prime()


func _load_slow(bits: Array[bool], renderer: NestedRenderer) -> bool:
    _engine = NestedEngine.new()
    add_child(_engine)
    if not _engine.load_meta_bits(bits, _grid_n) or not renderer.set_field(
            _engine.get_packed_field_copy(), _engine.get_field_info()):
        _engine.free()
        _engine = null
        return false
    _engine.progress.connect(_on_progress)
    _engine.priming_completed.connect(_on_period_completed)
    _engine.meta_step_completed.connect(_on_meta_step_completed)
    _engine.job_cancelled.connect(_on_job_cancelled)
    return true


func _refresh_fast() -> void:
    if not board_view.update_nested_meta(_fast.get_bits(), _grid_n):
        _nested_error()
        return
    hud.update_nested_fast(_fast.get_play_mode(), _fast.generation(), _fast.can_step_backward())
    _sync_timer(_fast.get_play_mode() != LifeModel.PlayMode.STOPPED)


func _prime() -> void:
    _meta_generation = 0
    _progress_ratio = 0.0
    _engine.start_priming()
    if not _engine.is_busy():
        _nested_error()
        return
    _refresh_nested()


func _start() -> void:
    if _mode == HUD.Mode.REGULAR:
        model.start_forward()
    elif _mode == HUD.Mode.NESTED and _fast != null:
        _fast.start_forward()
    elif _mode == HUD.Mode.NESTED and _engine.is_primed():
        if _engine.is_paused():
            _nested_playing = true
            _engine.resume()
            _refresh_nested()
        elif not _engine.is_busy():
            _nested_playing = true
            _begin_step()


func _stop() -> void:
    if _mode == HUD.Mode.REGULAR:
        model.stop()
    elif _mode == HUD.Mode.NESTED and _fast != null:
        _fast.stop()
    elif _mode == HUD.Mode.NESTED and _engine.is_primed():
        _nested_playing = false
        _engine.pause()
        _refresh_nested()


func _revert() -> void:
    if _mode == HUD.Mode.REGULAR:
        model.start_backward()
    elif _mode == HUD.Mode.NESTED and _fast != null:
        _fast.start_backward()


func _step_backward() -> void:
    if _mode == HUD.Mode.REGULAR:
        model.step_backward()
    elif _mode == HUD.Mode.NESTED and _fast != null:
        _fast.step_backward()


func _step_forward() -> void:
    if _mode == HUD.Mode.REGULAR:
        model.step_forward()
    elif _mode == HUD.Mode.NESTED and _fast != null:
        _fast.step_forward()
    elif _mode == HUD.Mode.NESTED and _engine.is_primed() and not _engine.is_busy():
        _begin_step()


func _begin_step() -> void:
    _progress_ratio = 0.0
    _engine.start_step_meta()
    _refresh_nested()


func _reset() -> void:
    if _mode == HUD.Mode.REGULAR:
        model.reset()
    elif _mode == HUD.Mode.NESTED and _fast != null:
        _fast.reset()
    elif _mode == HUD.Mode.NESTED:
        _nested_playing = false
        _engine.reset()
        if _refresh_field():
            _prime()


func _refresh_field() -> bool:
    if board_view.update_nested_field(_engine.get_packed_field_copy(), _engine.get_field_info()):
        return true
    _nested_error()
    return false


func _on_progress(done: int, total: int) -> void:
    _progress_ratio = float(done) / total
    _refresh_nested()


func _on_meta_step_completed(_bits: Array[bool]) -> void:
    _meta_generation += 1
    _on_period_completed()


func _on_period_completed() -> void:
    # Priming also changes the circuitry, but leaves the display at gen 0.
    if not _refresh_field():
        return
    if _nested_playing:
        _begin_step()
    else:
        _refresh_nested()


func _on_job_cancelled() -> void:
    _nested_playing = false
    # Reset re-primes synchronously. A cancelled job still idle next frame
    # indicates a decode failure. Never free the engine inside its callback.
    if _mode == HUD.Mode.NESTED:
        _check_cancelled.call_deferred()


func _check_cancelled() -> void:
    if _mode == HUD.Mode.NESTED and not _engine.is_busy() and not _engine.is_primed():
        _nested_error()


func _nested_error() -> void:
    _leave_nested()
    hud.show_nested_error()


func _refresh_nested() -> void:
    var percent := floori(_progress_ratio * 100)
    var primed := _engine.is_primed()
    var ready := primed and not _engine.is_busy()
    var paused := _engine.is_paused()
    var status := "Nested: priming %d%%" % percent
    if ready:
        status = "Nested: ready meta-gen %d" % _meta_generation
    elif primed:
        var action := "playing" if _nested_playing else "stepping"
        if paused:
            action = "paused"
        status = "Nested: %s meta-gen %d (%d%%)" % [action, _meta_generation, percent]
    hud.update_nested_playback(status, _progress_ratio, ready or paused,
            primed and not ready and not paused, ready, true)


func regular_cells(bits: Array[bool]) -> Array[Vector2i]:
    var cells := NestedPattern.meta_bits_to_regular_cells(bits, _grid_n)
    var origin := NestedPattern.crop_origin_for_center(Vector2i.ZERO, _grid_n)
    for i in cells.size():
        cells[i] += origin
    return cells


func _leave_nested() -> void:
    _mode = HUD.Mode.EXITING
    _nested_playing = false
    # Cancellation resets the display, so copy the last complete step first.
    var bits := _fast.get_bits() if _fast != null else _engine.get_meta_bits()
    _fast = null
    model.load_pattern(regular_cells(bits))
    if _engine != null:
        _engine.cancel()
        _engine.queue_free()
        _engine = null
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
    if _mode == HUD.Mode.REGULAR:
        model.tick()
    elif _mode == HUD.Mode.NESTED and _fast != null:
        _fast.tick()


func _refresh() -> void:
    board_view.set_live_cells(model.get_live_cells())
    var play_mode: int = model.get_play_mode()
    var is_playing: bool = play_mode != LifeModel.PlayMode.STOPPED
    hud.update_state(play_mode, model.generation(), model.can_step_backward(), _mode)
    _sync_timer(is_playing and _mode == HUD.Mode.REGULAR)


func _sync_timer(running: bool) -> void:
    # A Timer node emits `timeout` repeatedly once started. Switching between
    # forward and backward keeps it running; stopping pauses it.
    # Suspend the clock during placement so cancelling retains even the
    # original playback direction, cursor and forward history.
    if running:
        if timer.is_stopped():
            timer.start()
    else:
        timer.stop()
