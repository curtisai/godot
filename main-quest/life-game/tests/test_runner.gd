extends SceneTree
# Headless test runner. In Godot, a script extending SceneTree is a main loop:
# `--script res://tests/test_runner.gd` runs this instead of the main scene.
# `_initialize()` runs once at startup; `quit(code)` ends the process with an
# exit code (0 = all passed), which is how CI/headless checks read the result.

const LifeModel = preload("res://scripts/life_model.gd")
const NestedPattern = preload("res://scripts/nested/nested_pattern.gd")
const PatternCatalog = preload("res://scripts/pattern_catalog.gd")
const ViewState = preload("res://scripts/view_state.gd")
const BoardView = preload("res://scripts/board_view.gd")
const HUD = preload("res://scripts/hud.gd")

var _checks := 0
var _failures := 0
var _clicked_cells: Array[Vector2i] = []
var _reported_speed := 0.0
var _view_all_requested := false
var _ran := false

func _process(_delta: float) -> bool:
    if _ran:
        return true
    _ran = true
    _test_block_still_life()
    _test_blinker_period_two()
    _test_glider_translates()
    _test_negative_coordinates()
    _test_timeline_editing_and_reset()
    _test_playback_and_revert()
    _test_pattern_catalog()
    _test_nested_bounds()
    _test_nested_crop()
    _test_nested_generation()
    _test_fast_timeline()
    _test_fast_sparse()
    _test_nested_invalid_sizes()
    _test_view_state()
    _test_view_fit()
    _test_distant_zoom_precision()
    _test_board_view_input()
    _test_trackpad_and_left_drag()
    _test_view_all_and_select_zoom()
    _test_board_view_redraws_on_resize()
    _test_hud_direction_state()
    _test_hud_speed_slider()
    _test_hud_nested_type()
    _test_hud_nested_fast()
    _test_hud_nested_playback()
    _test_nested_ui()
    print("%d checks, %d failures" % [_checks, _failures])
    quit(1 if _failures > 0 else 0)
    return true

func check(condition: bool, message: String) -> void:
    _checks += 1
    if not condition:
        _failures += 1
        push_error("FAIL: " + message)

func _test_nested_ui() -> void:
    var game = preload("res://scenes/main.tscn").instantiate()
    root.add_child(game)
    var hud = game.hud
    var board = game.board_view
    check(hud.has_signal("nested_requested") and hud.has_signal("grid_selected"), "nested HUD signals")
    check(hud._grid.get_selected_id() == 8 and hud._grid.disabled, "Fast disables default grid of 8")
    hud._grid.select(0)
    hud._grid.item_selected.emit(0)
    check(hud._grid.get_selected_id() == 8 and game._grid_n == 8, "Fast ignores grid changes")
    hud._nested_type_selector.select(1)
    hud._nested_type_selector.item_selected.emit(1)
    check(not hud._grid.disabled, "Slow-motion enables crop grid")
    hud._grid.select(1)
    hud._grid.item_selected.emit(1)
    var cells: Array[Vector2i] = [Vector2i.ZERO, Vector2i.RIGHT, Vector2i.DOWN, Vector2i.ONE,
        Vector2i(10,0), Vector2i(11,0), Vector2i(10,1), Vector2i(11,1)]
    game.model.load_pattern(cells)
    game.model.step_forward()
    game.model.start_forward()
    hud._nested_button.pressed.emit()
    check(game.timer.is_stopped() and hud._grid.disabled and not hud._speed_slider.editable, "crop freezes playback and locks grid")
    hud._grid.select(0)
    hud._grid.item_selected.emit(0)
    check(hud._grid.get_selected_id() == 6 and game._grid_n == 6, "crop preserves Slow grid")
    var motion := InputEventMouseMotion.new()
    motion.position = board.view.cell_top_left_screen(Vector2i(-1,2)) + Vector2.ONE
    board._unhandled_input(motion)
    check(board.crop_rect() == Rect2i(-4,-1,6,6), "selected 6x6 crop follows pointer")
    var pan := InputEventPanGesture.new()
    pan.delta = Vector2(32,0)
    board._unhandled_input(pan)
    check(board.crop_rect() == Rect2i(-5,-1,6,6), "stationary pointer follows pan")
    var esc := InputEventKey.new()
    esc.keycode = KEY_ESCAPE
    esc.pressed = true
    board._unhandled_input(esc)
    check(not game.timer.is_stopped() and game.model.generation() == 1 and game.model.history_length() == 2, "cancel resumes timeline")
    check_set_eq(game.model.get_live_cells(), cells, "crop cancel preserves cells")
    game.model.stop()
    if DisplayServer.get_name() == "headless":
        hud._nested_button.pressed.emit()
        _send_left_click(board, motion.position, motion.position)
        check(not hud._grid.disabled and not hud._start_button.disabled and hud._speed_slider.editable, "unavailable GPU unlocks controls")
        check(game.model.generation() == 1 and game.model.history_length() == 2, "failed crop entry never edits")
    check_set_eq(game.regular_cells(_meta_bits(6, [0,14,35])), [Vector2i(-3,-3), Vector2i(-1,-1), Vector2i(2,2)], "return centers latest six-grid around origin")
    var sparse: Array[Vector2i] = [Vector2i(-20000001,30000000), Vector2i(-19999980,29999990)]
    check(game.center_fast_cells(sparse) == Vector2i(-11,-5), "Fast exit alignment")
    check_set_eq(sparse, [Vector2i(-11,5), Vector2i(10,-5)], "Fast centers latest sparse cells")
    sparse.clear()
    check(game.center_fast_cells(sparse) == Vector2i.ZERO, "empty Fast exit")
    game.free()

func _sets_equal(a: Array, b: Array) -> bool:
    if a.size() != b.size():
        return false
    for item in a:
        if not b.has(item):
            return false
    return true

func check_set_eq(actual: Array, expected: Array, message: String) -> void:
    check(_sets_equal(actual, expected), message)

func _live_dict(cells: Array[Vector2i]) -> Dictionary:
    var result := {}
    for cell in cells:
        result[cell] = true
    return result

func _keys(dict: Dictionary) -> Array[Vector2i]:
    var result: Array[Vector2i] = []
    for key in dict:
        result.append(key)
    return result

func _evolve(cells: Array[Vector2i], generations: int) -> Array[Vector2i]:
    var live := _live_dict(cells)
    for i in generations:
        live = LifeModel.next_generation(live)
    return _keys(live)

func _test_block_still_life() -> void:
    var block: Array[Vector2i] = [Vector2i(0,0), Vector2i(1,0), Vector2i(0,1), Vector2i(1,1)]
    check_set_eq(_evolve(block, 1), block, "block stays unchanged")

func _test_blinker_period_two() -> void:
    var horizontal: Array[Vector2i] = [Vector2i(0,0), Vector2i(1,0), Vector2i(2,0)]
    var vertical: Array[Vector2i] = [Vector2i(1,-1), Vector2i(1,0), Vector2i(1,1)]
    check_set_eq(_evolve(horizontal, 1), vertical, "blinker becomes vertical")
    check_set_eq(_evolve(horizontal, 2), horizontal, "blinker period 2")

func _test_glider_translates() -> void:
    var start: Array[Vector2i] = [Vector2i(1,0), Vector2i(2,1), Vector2i(0,2), Vector2i(1,2), Vector2i(2,2)]
    var expected: Array[Vector2i] = []
    for c in start:
        expected.append(c + Vector2i(1,1))
    check_set_eq(_evolve(start, 4), expected, "glider translates (+1,+1) after 4 gens")

func _test_negative_coordinates() -> void:
    var offset := Vector2i(-10, -20)
    var start: Array[Vector2i] = [Vector2i(1,0), Vector2i(2,1), Vector2i(0,2), Vector2i(1,2), Vector2i(2,2)]
    var offset_start: Array[Vector2i] = []
    var expected: Array[Vector2i] = []
    for c in start:
        offset_start.append(c + offset)
        expected.append(c + offset + Vector2i(1,1))
    check_set_eq(_evolve(offset_start, 4), expected, "glider works at negative coordinates")

func _test_timeline_editing_and_reset() -> void:
    var m := LifeModel.new()
    check(m.generation() == 0 and m.history_length() == 1, "initial gen 0 single snapshot")
    check(m.get_play_mode() == LifeModel.PlayMode.STOPPED, "initial stopped")
    check(not m.can_step_backward(), "cannot step back at start")
    check(not m.step_backward(), "step backward at 0 returns false")

    check(m.toggle_cell(Vector2i(0,0)), "toggle applies")
    check(m.is_alive(Vector2i(0,0)) and not m.is_alive(Vector2i(1,0)), "toggle sets cell")
    check(m.step_forward(), "step forward applies")
    check(m.generation() == 1 and m.history_length() == 2, "step appends snapshot")
    check(m.get_live_cells().is_empty(), "isolated cell dies")
    check(m.step_backward(), "step backward applies")
    check(m.generation() == 0 and m.is_alive(Vector2i(0,0)), "step backward restores exact snapshot")

    check(m.step_forward(), "step forward again")
    check(m.toggle_cell(Vector2i(1,0)), "edit applies")
    check(m.generation() == 0 and m.history_length() == 1, "edit starts a fresh run")
    check(m.is_alive(Vector2i(1,0)) and not m.is_alive(Vector2i(0,0)), "edit applied to current state")

    var cells: Array[Vector2i] = [Vector2i(5,5), Vector2i(6,5)]
    check(m.load_pattern(cells), "load pattern applies")
    check(m.get_live_cells().size() == 2 and m.generation() == 0 and m.history_length() == 1, "load replaces grid and history")

func _test_playback_and_revert() -> void:
    var blinker: Array[Vector2i] = [Vector2i(0,0), Vector2i(1,0), Vector2i(2,0)]
    var m := LifeModel.new()
    m.load_pattern(blinker)

    m.start_forward()
    check(m.get_play_mode() == LifeModel.PlayMode.FORWARD, "start enters forward mode")
    check(m.tick() and m.generation() == 1, "tick advances generation")
    check(not m.toggle_cell(Vector2i(9,9)), "toggle rejected while playing")
    var reject_cells: Array[Vector2i] = [Vector2i(9,9)]
    check(not m.load_pattern(reject_cells), "pattern rejected while playing")
    check(not m.step_forward() and not m.step_backward(), "stepping disabled while playing")
    check(m.get_live_cells().size() == 3, "editing while playing changed nothing")
    m.stop()
    check(m.get_play_mode() == LifeModel.PlayMode.STOPPED, "stop pauses")

    m.start_forward()
    m.tick()
    check(m.generation() == 2 and m.history_length() == 3, "forward appends past stored")
    m.stop()
    check(m.step_backward() and m.generation() == 1, "step back to stored snapshot")
    m.start_forward()
    m.tick()
    check(m.generation() == 2 and m.history_length() == 3, "forward replay reuses stored snapshot")
    m.tick()
    check(m.generation() == 3 and m.history_length() == 4, "past end computes new snapshot")
    m.stop()

    m.start_backward()
    check(m.get_play_mode() == LifeModel.PlayMode.BACKWARD, "revert enters backward mode")
    m.tick()
    check(m.generation() == 2, "backward tick steps back")
    m.tick()
    m.tick()
    check(m.generation() == 0 and m.get_play_mode() == LifeModel.PlayMode.STOPPED, "backward stops at gen 0")
    check(not m.tick(), "tick after stop returns false")
    m.start_backward()
    check(m.get_play_mode() == LifeModel.PlayMode.STOPPED, "backward at gen 0 stays stopped")

    m.start_forward()
    m.tick()
    m.tick()
    m.reset()
    check(m.generation() == 0 and m.history_length() == 1, "reset truncates history")
    check(m.get_play_mode() == LifeModel.PlayMode.STOPPED, "reset stops playback")
    check_set_eq(m.get_live_cells(), blinker, "reset restores initial pattern")

func _test_pattern_catalog() -> void:
    var names := PatternCatalog.get_names()
    check(names.size() == 12, "catalog has 12 patterns")
    for expected in ["Block", "Beehive", "Loaf", "Boat", "Blinker", "Toad", "Beacon", "Pulsar", "Glider", "Lightweight spaceship (LWSS)", "R-pentomino", "Gosper glider gun"]:
        check(expected in names, "catalog contains " + expected)
    var counts := {"Block": 4, "Beehive": 6, "Loaf": 7, "Boat": 5, "Blinker": 3, "Toad": 6, "Beacon": 8, "Pulsar": 48, "Glider": 5, "Lightweight spaceship (LWSS)": 9, "R-pentomino": 5, "Gosper glider gun": 36}
    for name in counts:
        check(PatternCatalog.get_cells(name).size() == counts[name], name + " cell count")
    for name in ["Block", "Beehive", "Loaf", "Boat"]:
        var cells := PatternCatalog.get_cells(name)
        check_set_eq(_evolve(cells, 1), cells, name + " is still life")
    var periods := {"Blinker": 2, "Toad": 2, "Beacon": 2, "Pulsar": 3}
    for name in periods:
        var cells := PatternCatalog.get_cells(name)
        var period: int = periods[name]
        check_set_eq(_evolve(cells, period), cells, name + " period " + str(period))
        check(not _sets_equal(_evolve(cells, 1), cells), name + " is not static")
    var glider := PatternCatalog.get_cells("Glider")
    var glider_moved: Array[Vector2i] = []
    for c in glider:
        glider_moved.append(c + Vector2i(1,1))
    check_set_eq(_evolve(glider, 4), glider_moved, "glider translates (+1,+1) in 4 gens")
    var lwss := PatternCatalog.get_cells("Lightweight spaceship (LWSS)")
    var lwss_moved: Array[Vector2i] = []
    for c in lwss:
        lwss_moved.append(c + Vector2i(-2,0))
    check_set_eq(_evolve(lwss, 4), lwss_moved, "LWSS translates (-2,0) in 4 gens")
    check(_evolve(PatternCatalog.get_cells("Gosper glider gun"), 30).size() == 41, "Gosper gun grows to 41 cells at gen 30")
    check(PatternCatalog.get_cells("Unknown").is_empty(), "unknown pattern returns empty")
    check_set_eq(PatternCatalog.get_centered_cells("Blinker", Vector2i(0,0)), [Vector2i(-1,0), Vector2i(0,0), Vector2i(1,0)], "blinker centered at origin")
    check_set_eq(PatternCatalog.get_centered_cells("Block", Vector2i(-100,-200)), [Vector2i(-100,-200), Vector2i(-99,-200), Vector2i(-100,-199), Vector2i(-99,-199)], "block centered far negative")

func _test_nested_bounds() -> void:
    check(NestedPattern.bounds_fit([]), "empty pattern fits")
    check(not NestedPattern.bounds_fit([Vector2i.MIN, Vector2i.MAX]), "full coordinate span cannot fit")
    check(NestedPattern.centered_origin([]) == Vector2i.ZERO, "empty pattern centers at zero")
    var line: Array[Vector2i] = [Vector2i(-3,7), Vector2i(-5,7)]
    check(NestedPattern.centered_origin(line) == Vector2i(-7,4), "default crop centers 3x1 in 8x8")
    check(NestedPattern.centered_origin(line, 4) == Vector2i(-5,6), "4x4 crop floors odd padding")
    check(NestedPattern.crop_origin_for_center(Vector2i(-2,9)) == Vector2i(-6,5), "default pointer at (4,4)")
    check(NestedPattern.crop_origin_for_center(Vector2i(-2,9), 4) == Vector2i(-4,7), "4x4 pointer at (2,2)")
    for n: int in [4, 8]:
        var start := Vector2i(-10,2)
        check(NestedPattern.bounds_fit([start, start + Vector2i(n-1,n-1)], n), "exact fit n=%d" % n)
        check(not NestedPattern.bounds_fit([start, start + Vector2i(n,0)], n), "too wide n=%d" % n)
        check(not NestedPattern.bounds_fit([start, start + Vector2i(0,n)], n), "too tall n=%d" % n)

func _meta_bits(n: int, indices: Array[int]) -> Array[bool]:
    var bits: Array[bool] = []
    bits.resize(n * n)
    for index in indices:
        bits[index] = true
    return bits

func _test_nested_crop() -> void:
    var origin := Vector2i(-3,5)
    var cells: Array[Vector2i] = [
        Vector2i(0,8), Vector2i(-1,6), origin, origin,
        Vector2i(-4,6), Vector2i(-2,4), Vector2i(1,6), Vector2i(-2,9),
    ]
    var expected := _meta_bits(4, [0,6,15])
    check(NestedPattern.clip_to_meta_bits(cells, origin, 4) == expected, "4x4 clips all four edges and merges duplicates")
    check(NestedPattern.meta_bits_to_regular_cells(expected, 4) == [Vector2i.ZERO, Vector2i(2,1), Vector2i(3,3)], "restore in relative row-major order")
    var corners := _meta_bits(8, [7,56])
    check(NestedPattern.clip_to_meta_bits([Vector2i(4,5), Vector2i(-3,12), Vector2i(5,5)], origin) == corners, "default crop spans eight columns")
    check(NestedPattern.meta_bits_to_regular_cells(corners) == [Vector2i(7,0), Vector2i(0,7)], "restore default crop corners")

func _test_nested_generation() -> void:
    for n: int in [4, 8]:
        var block := _meta_bits(n, [0,1,n,n+1])
        check(NestedPattern.next_meta_bits(block.duplicate(), n) == block, "corner block stable n=%d" % n)
        check(NestedPattern.next_meta_bits(_meta_bits(n, [0,1,n]), n) == block, "L births fourth cell n=%d" % n)
        var horizontal := _meta_bits(n, [n,n+1,n+2])
        var vertical := _meta_bits(n, [1,n+1,2*n+1])
        check(NestedPattern.next_meta_bits(horizontal, n) == vertical, "blinker rotates n=%d" % n)
        check(horizontal == _meta_bits(n, [n,n+1,n+2]), "step preserves input n=%d" % n)
        check(NestedPattern.next_meta_bits(_meta_bits(n, [0,1,2]), n) == _meta_bits(n, [1,n+1]), "edge births never wrap n=%d" % n)
    check(NestedPattern.next_meta_bits([true], 1) == [false], "isolated cell dies on 1x1 grid")

func _test_fast_timeline() -> void:
    var m := preload("res://scripts/nested/nested_fast_model.gd").new()
    var changes := []
    var record := func(): changes.append(m.generation())
    m.changed.connect(record)
    var edge := _meta_bits(4, [0,1,2])
    m.load_bits(edge, 4)
    edge[0] = false
    m.get_bits().clear()
    check(m.get_bits() == _meta_bits(4, [0,1,2]), "Fast snapshots isolated")
    check(not m.step_backward() and not m.tick(), "Fast stopped at zero")
    m.start_backward()
    check(m.get_play_mode() == LifeModel.PlayMode.STOPPED, "Fast cannot reverse at zero")
    check(m.step_forward() and m.get_bits() == _meta_bits(4, [1,5]), "Fast bit view hides outside births")
    check(m.can_step_backward() and m.step_backward() and m.generation() == 0, "Fast step back")
    m.start_forward()
    check(m.tick() and m.history_length() == 2 and m.generation() == 1, "Fast replay reuses snapshot")
    check(not m.step_forward() and not m.step_backward(), "Fast locks steps during playback")
    check(m.tick() and m.get_bits() == _meta_bits(4, [0,1,2]), "outside birth sustains Fast edge blinker")
    m.start_backward()
    check(m.get_play_mode() == LifeModel.PlayMode.BACKWARD and m.tick() and m.get_bits() == _meta_bits(4, [1,5]), "Fast reverse tick")
    check(m.tick() and not m.tick() and m.generation() == 0, "Fast reverse auto-stops")
    check(changes == [0,1,0,0,1,2,2,1,0], "Fast signals actual changes")
    m.start_forward()
    m.tick()
    m.reset()
    check(m.history_length() == 1 and not m.tick() and m.get_bits() == _meta_bits(4, [0,1,2]), "Fast reset stops and restores")
    m.start_forward()
    m.tick()
    m.load_bits(_meta_bits(6, [35]), 6)
    check(m.history_length() == 1 and not m.tick() and m.get_bits() == _meta_bits(6, [35]), "Fast reload replaces history")
    m.load_bits(edge, 0)
    m.load_bits(edge, 6)
    check(m.get_bits() == _meta_bits(6, [35]), "Fast invalid load leaves run intact")
    m.start_forward()
    m.stop()
    check(not m.tick() and m.step_forward() and m.get_bits() == _meta_bits(6, []), "Fast stop and new bounds")
    m.changed.disconnect(record)
    m.resume_reverse([_meta_bits(6, [0,1])])
    check(m.tick() and m.get_bits() == _meta_bits(6, [0,1]), "Fast accepts legacy reverse history")

func _test_fast_sparse() -> void:
    var m := preload("res://scripts/nested/nested_fast_model.gd").new()
    m.load_cells([])
    check(m.step_forward() and m.get_cells().is_empty(), "empty Fast run can advance")
    var offset := Vector2i(-20000001, 30000000)
    var horizontal: Array[Vector2i] = [offset + Vector2i.LEFT, offset, offset + Vector2i.RIGHT]
    var vertical: Array[Vector2i] = [offset + Vector2i.UP, offset, offset + Vector2i.DOWN]
    var input := horizontal.duplicate()
    input.append(offset)
    m.load_cells(input)
    input.clear()
    m.get_cells().clear()
    check_set_eq(m.get_cells(), horizontal, "Fast isolates and deduplicates sparse input")
    check(m.step_forward() and m.can_step_backward(), "Fast sparse step creates history")
    check_set_eq(m.get_cells(), vertical, "distant signed Fast blinker rotates")
    check(m.step_backward() and m.generation() == 0, "Fast sparse step back")
    check_set_eq(m.get_cells(), horizontal, "Fast restores exact distant snapshot")
    m.start_forward()
    check(m.tick() and m.history_length() == 2, "Fast replays sparse future")
    m.start_backward()
    check(m.tick() and not m.tick() and m.generation() == 0, "Fast sparse revert stops at entry")
    var glider := PatternCatalog.get_cells("Glider")
    var moved: Array[Vector2i] = []
    for cell in glider:
        moved.append(cell + Vector2i.ONE)
    var entry := glider + horizontal
    m.load_cells(entry)
    check(m.history_length() == 1 and m.generation() == 0, "Fast sparse load clears history")
    m.start_forward()
    for i in 4:
        m.tick()
    check_set_eq(m.get_cells(), moved + horizontal, "Fast glider moves independently of distant blinker")
    var past := horizontal.duplicate()
    m.resume_reverse([past, vertical])
    past.clear()
    check(m.tick() and m.tick() and not m.tick(), "Fast resumes sparse reverse history")
    check_set_eq(m.get_cells(), horizontal, "Fast owns past snapshots")
    m.reset()
    check(m.generation() == 0 and m.history_length() == 1 and not m.tick(), "Fast reset clears imported history")
    check_set_eq(m.get_cells(), entry, "Fast reset restores entry")

func _test_nested_invalid_sizes() -> void:
    for n: int in [0, -1]:
        check(not NestedPattern.bounds_fit([], n), "invalid grid cannot fit n=%d" % n)
        check(NestedPattern.centered_origin([Vector2i.ONE], n) == Vector2i.ZERO, "invalid center n=%d" % n)
        check(NestedPattern.crop_origin_for_center(Vector2i.ONE, n) == Vector2i.ZERO, "invalid pointer n=%d" % n)
        check(NestedPattern.clip_to_meta_bits([], Vector2i.ZERO, n).is_empty(), "invalid clip n=%d" % n)
        check(NestedPattern.meta_bits_to_regular_cells([true], n).is_empty(), "invalid restore n=%d" % n)
        check(NestedPattern.next_meta_bits([true], n).is_empty(), "invalid generation n=%d" % n)
    check(NestedPattern.meta_bits_to_regular_cells([true], 4).is_empty(), "reject short bit array")
    check(NestedPattern.next_meta_bits([true, false], 1).is_empty(), "reject long bit array")

func _test_view_state() -> void:
    var v := ViewState.new()
    check(v.zoom == ViewState.DEFAULT_ZOOM, "default zoom 32")
    check(v.world_to_screen(Vector2(2,3)) == Vector2(64,96), "world to screen at default")
    v.pan = Vector2(100,50)
    var screen_point := Vector2(300,200)
    var world_point := v.screen_to_world(screen_point)
    check(v.world_to_screen(world_point).is_equal_approx(screen_point), "round trip")
    v.pan_by_screen_delta(Vector2(10,-5))
    check(v.pan == Vector2(110,45), "pan adds screen delta")
    var origin := ViewState.new()
    check(origin.cell_at_screen(Vector2(-1,-1)) == Vector2i(-1,-1), "negative screen maps to negative cell")
    check(origin.cell_at_screen(Vector2(128,63)) == Vector2i(4,1), "cell floor boundaries")
    var anchor := Vector2(400,300)
    var anchor_world := v.screen_to_world(anchor)
    v.zoom_at(anchor, 1.1)
    check(is_equal_approx(v.zoom, 35.2), "zoom multiplies by factor")
    check(v.screen_to_world(anchor).is_equal_approx(anchor_world), "zoom keeps cursor anchor fixed")
    v.zoom_at(anchor, 1000000.0)
    check(v.zoom == ViewState.MAX_ZOOM, "zoom clamps to max 128")
    check(v.screen_to_world(anchor).is_equal_approx(anchor_world), "anchor fixed at max clamp")
    v.zoom_at(anchor, 0.0000000001)
    check(v.zoom == ViewState.MIN_ZOOM, "zoom clamps to new minimum")
    check(v.world_to_screen(anchor_world).distance_to(anchor) < 0.01, "anchor fixed at min clamp in screen space")

func _test_view_fit() -> void:
    var v := ViewState.new()
    v.fit_rect(Rect2(Vector2(0,0), Vector2(10,10)), Vector2(1280,720), 0.9)
    check(is_equal_approx(v.zoom, 64.8), "fit rect uses tighter axis with margin")
    check(is_equal_approx(v.pan.x, 640.0 - 5.0 * 64.8), "fit rect centers horizontally")
    check(is_equal_approx(v.pan.y, 360.0 - 5.0 * 64.8), "fit rect centers vertically")
    var wide := ViewState.new()
    wide.fit_rect(Rect2(Vector2(0,0), Vector2(200000, 100)), Vector2(1280,720), 0.9)
    check(is_equal_approx(wide.zoom, 1280.0 / 200000.0 * 0.9), "fit rect computes tiny zoom")
    check(wide.zoom < 2.0, "fit rect allows zoom below old minimum")
    check(wide.zoom >= ViewState.MIN_ZOOM, "fit rect respects new minimum")
    var tiny := ViewState.new()
    tiny.fit_rect(Rect2(Vector2(0,0), Vector2(1,1)), Vector2(1280,720), 0.9)
    check(tiny.zoom == ViewState.MAX_ZOOM, "fit rect clamps to max zoom")
    var unchanged := ViewState.new()
    unchanged.pan = Vector2(12,34)
    unchanged.zoom = 32.0
    unchanged.fit_rect(Rect2(Vector2.ZERO, Vector2.ZERO), Vector2(1280,720), 0.9)
    check(unchanged.pan == Vector2(12,34) and unchanged.zoom == 32.0, "fit rect ignores degenerate rect")

func _test_distant_zoom_precision() -> void:
    var v := ViewState.new()
    var vp := Vector2(1280,720)
    v.fit_bounds(-20000000.0, 0.0, 40000003.0, 1.0, vp, 0.9)
    check(v.zoom < 0.001, "far fit zooms tiny")
    var far_cell := Vector2i(20000001, 0)
    var far_screen: Vector2 = v.cell_top_left_screen(far_cell)
    for i in 140:
        v.zoom_at(far_screen, 1.2)
        if v.zoom >= 32.0:
            break
    check(v.zoom >= 32.0, "zoomed in around distant cell")
    var far_now: Vector2 = v.cell_top_left_screen(far_cell)
    check(far_now.x >= 0.0 and far_now.x <= vp.x and far_now.y >= 0.0 and far_now.y <= vp.y, "zoom recovery keeps distant cell on screen")
    check(v.cell_at_screen(far_now + Vector2(16,16)) == far_cell, "hit-testing recovers distant cell")
    check(v.cell_at_screen(far_now + Vector2(48,16)) == Vector2i(20000002, 0), "distant adjacent cell distinguishable")
    var board = BoardView.new()
    root.add_child(board)
    board.view.fit_bounds(20000000.0, 0.0, 2.0, 1.0, board.get_viewport_rect().size, 0.9)
    board._apply_view()
    check(board._origin_cell.x >= 19999999 and board._origin_cell.x <= 20000002, "view origin near distant cells")
    board.free()

func _send_left_click(board, press_pos: Vector2, release_pos: Vector2) -> void:
    var press := InputEventMouseButton.new()
    press.button_index = MOUSE_BUTTON_LEFT
    press.pressed = true
    press.position = press_pos
    board._unhandled_input(press)
    var release := InputEventMouseButton.new()
    release.button_index = MOUSE_BUTTON_LEFT
    release.pressed = false
    release.position = release_pos
    board._unhandled_input(release)

func _record_click(cell: Vector2i) -> void:
    _clicked_cells.append(cell)

func _test_board_view_input() -> void:
    var board = BoardView.new()
    board.view.pan = Vector2.ZERO
    board.view.zoom = 32.0
    _clicked_cells.clear()
    board.cell_clicked.connect(_record_click)
    _send_left_click(board, Vector2(48,16), Vector2(48,16))
    check(_clicked_cells.size() == 1 and _clicked_cells[0] == Vector2i(1,0), "left click emits cell")
    _send_left_click(board, Vector2(48,16), Vector2(60,16))
    check(_clicked_cells.size() == 1, "left drag does not emit cell")
    var press := InputEventMouseButton.new()
    press.button_index = MOUSE_BUTTON_RIGHT
    press.pressed = true
    press.position = Vector2(10,10)
    board._unhandled_input(press)
    var motion := InputEventMouseMotion.new()
    motion.position = Vector2(20,30)
    motion.relative = Vector2(10,20)
    board._unhandled_input(motion)
    var release := InputEventMouseButton.new()
    release.button_index = MOUSE_BUTTON_RIGHT
    release.pressed = false
    release.position = Vector2(20,30)
    board._unhandled_input(release)
    check(board.view.pan == Vector2(10,20), "right drag pans view")
    check(_clicked_cells.size() == 1, "right drag does not emit cell")

    var press_out := InputEventMouseButton.new()
    press_out.button_index = MOUSE_BUTTON_LEFT
    press_out.pressed = true
    press_out.position = Vector2(48,16)
    board._unhandled_input(press_out)
    var move_out := InputEventMouseMotion.new()
    move_out.position = Vector2(200,16)
    move_out.relative = Vector2(152,0)
    board._unhandled_input(move_out)
    var move_back := InputEventMouseMotion.new()
    move_back.position = Vector2(48,16)
    move_back.relative = Vector2(-152,0)
    board._unhandled_input(move_back)
    var release_out := InputEventMouseButton.new()
    release_out.button_index = MOUSE_BUTTON_LEFT
    release_out.pressed = false
    release_out.position = Vector2(48,16)
    board._unhandled_input(release_out)
    check(_clicked_cells.size() == 1, "left drag out and back does not emit cell")
    board.free()

func _test_trackpad_and_left_drag() -> void:
    var board = BoardView.new()
    board.view.pan = Vector2.ZERO
    board.view.zoom = 32.0
    _clicked_cells.clear()
    board.cell_clicked.connect(_record_click)

    # Left-button drag pans by mouse motion relative and never toggles.
    var press := InputEventMouseButton.new()
    press.button_index = MOUSE_BUTTON_LEFT
    press.pressed = true
    press.position = Vector2(100,100)
    board._unhandled_input(press)
    var motion := InputEventMouseMotion.new()
    motion.position = Vector2(120,130)
    motion.relative = Vector2(20,30)
    board._unhandled_input(motion)
    check(board.view.pan == Vector2(20,30), "left drag pans by motion relative")
    var release := InputEventMouseButton.new()
    release.button_index = MOUSE_BUTTON_LEFT
    release.pressed = false
    release.position = Vector2(120,130)
    board._unhandled_input(release)
    check(_clicked_cells.is_empty(), "left drag does not emit cell")

    # Out-and-back drag still pans and never toggles.
    board.view.pan = Vector2.ZERO
    var press2 := InputEventMouseButton.new()
    press2.button_index = MOUSE_BUTTON_LEFT
    press2.pressed = true
    press2.position = Vector2(100,100)
    board._unhandled_input(press2)
    var out := InputEventMouseMotion.new()
    out.position = Vector2(200,100)
    out.relative = Vector2(100,0)
    board._unhandled_input(out)
    check(board.view.pan == Vector2(100,0), "out-and-back drag pans on outward motion")
    var back := InputEventMouseMotion.new()
    back.position = Vector2(100,100)
    back.relative = Vector2(-100,0)
    board._unhandled_input(back)
    var release2 := InputEventMouseButton.new()
    release2.button_index = MOUSE_BUTTON_LEFT
    release2.pressed = false
    release2.position = Vector2(100,100)
    board._unhandled_input(release2)
    check(board.view.pan == Vector2(0,0), "out-and-back drag pans back")
    check(_clicked_cells.is_empty(), "out-and-back left drag does not emit cell")

    # Two-finger pan gesture pans by delta.
    board.view.pan = Vector2.ZERO
    var pan_event := InputEventPanGesture.new()
    pan_event.position = Vector2(200,200)
    pan_event.delta = Vector2(-12, 7)
    board._unhandled_input(pan_event)
    check(board.view.pan == Vector2(-12, 7), "pan gesture pans by delta")
    check(_clicked_cells.is_empty(), "pan gesture does not emit cell")

    # Pinch magnify gesture zooms around the gesture position.
    board.view.pan = Vector2(100,50)
    board.view.zoom = 32.0
    var anchor := Vector2(400,300)
    var anchor_world: Vector2 = board.view.screen_to_world(anchor)
    var magnify := InputEventMagnifyGesture.new()
    magnify.position = anchor
    magnify.factor = 1.5
    board._unhandled_input(magnify)
    check(is_equal_approx(board.view.zoom, 48.0), "magnify gesture multiplies zoom")
    check(board.view.screen_to_world(anchor).is_equal_approx(anchor_world), "magnify gesture keeps pointer anchored")
    check(_clicked_cells.is_empty(), "magnify gesture does not emit cell")
    magnify.factor = 1000000.0
    board._unhandled_input(magnify)
    check(board.view.zoom == ViewState.MAX_ZOOM, "magnify gesture clamps zoom")

    # Simultaneous left + right/middle button drags pan only once per motion.
    board.view.pan = Vector2.ZERO
    board.view.zoom = 32.0
    var left_down := InputEventMouseButton.new()
    left_down.button_index = MOUSE_BUTTON_LEFT
    left_down.pressed = true
    left_down.position = Vector2(100,100)
    board._unhandled_input(left_down)
    var right_down := InputEventMouseButton.new()
    right_down.button_index = MOUSE_BUTTON_RIGHT
    right_down.pressed = true
    right_down.position = Vector2(100,100)
    board._unhandled_input(right_down)
    var both_motion := InputEventMouseMotion.new()
    both_motion.position = Vector2(120,130)
    both_motion.relative = Vector2(20,30)
    board._unhandled_input(both_motion)
    check(board.view.pan == Vector2(20,30), "simultaneous left and right drag pans once")
    var right_up := InputEventMouseButton.new()
    right_up.button_index = MOUSE_BUTTON_RIGHT
    right_up.pressed = false
    right_up.position = Vector2(120,130)
    board._unhandled_input(right_up)
    var left_up := InputEventMouseButton.new()
    left_up.button_index = MOUSE_BUTTON_LEFT
    left_up.pressed = false
    left_up.position = Vector2(120,130)
    board._unhandled_input(left_up)

    # A clean click still toggles.
    board.view.pan = Vector2.ZERO
    board.view.zoom = 32.0
    _send_left_click(board, Vector2(48,16), Vector2(48,16))
    check(_clicked_cells.size() == 1, "clean left click still toggles after drag support")
    board.free()

func _test_view_all_and_select_zoom() -> void:
    var board = BoardView.new()
    root.add_child(board)
    board.view.pan = Vector2.ZERO
    board.view.zoom = 32.0
    var far: Array[Vector2i] = [Vector2i(-100000, 0), Vector2i(100000, 0)]
    board.set_live_cells(far)
    board.view_all()
    check(board.view.zoom < 2.0, "view all allows sub-render zoom")
    check(board.view.zoom >= ViewState.MIN_ZOOM, "view all respects new min zoom")
    var viewport_size: Vector2 = board.get_viewport_rect().size
    for cell in far:
        var screen_pos: Vector2 = board.view.world_to_screen(Vector2(cell) + Vector2(0.5, 0.5))
        check(screen_pos.x >= 0.0 and screen_pos.x <= viewport_size.x and screen_pos.y >= 0.0 and screen_pos.y <= viewport_size.y, "view all includes far cell")
    var before_pan: Vector2 = board.view.pan
    var before_zoom: float = board.view.zoom
    board.set_live_cells([])
    board.view_all()
    check(board.view.pan == before_pan and board.view.zoom == before_zoom, "view all no-op on empty grid")

    board.set_live_cells([])
    board.view.pan = Vector2.ZERO
    board.view.zoom = 32.0
    _clicked_cells.clear()
    board.cell_clicked.connect(_record_click)
    var expected_view := ViewState.new()
    expected_view.zoom = 32.0
    expected_view.pan = Vector2.ZERO
    var world_tl := expected_view.screen_to_world(Vector2(100,100))
    var world_br := expected_view.screen_to_world(Vector2(500,400))
    expected_view.fit_rect(Rect2(world_tl, world_br - world_tl), board.get_viewport_rect().size, 0.9)
    var shift_press := InputEventMouseButton.new()
    shift_press.button_index = MOUSE_BUTTON_LEFT
    shift_press.pressed = true
    shift_press.shift_pressed = true
    shift_press.position = Vector2(100,100)
    board._unhandled_input(shift_press)
    var shift_motion := InputEventMouseMotion.new()
    shift_motion.position = Vector2(500,400)
    shift_motion.relative = Vector2(400,300)
    shift_motion.shift_pressed = true
    board._unhandled_input(shift_motion)
    var shift_release := InputEventMouseButton.new()
    shift_release.button_index = MOUSE_BUTTON_LEFT
    shift_release.pressed = false
    shift_release.shift_pressed = true
    shift_release.position = Vector2(500,400)
    board._unhandled_input(shift_release)
    check(is_equal_approx(board.view.zoom, expected_view.zoom), "shift drag zooms to selection")
    check(board.view.pan.is_equal_approx(expected_view.pan), "shift drag centers selection")
    check(_clicked_cells.is_empty(), "shift drag emits no cell")

    board.view.pan = Vector2(5,7)
    board.view.zoom = 32.0
    var tiny_press := InputEventMouseButton.new()
    tiny_press.button_index = MOUSE_BUTTON_LEFT
    tiny_press.pressed = true
    tiny_press.shift_pressed = true
    tiny_press.position = Vector2(100,100)
    board._unhandled_input(tiny_press)
    var tiny_release := InputEventMouseButton.new()
    tiny_release.button_index = MOUSE_BUTTON_LEFT
    tiny_release.pressed = false
    tiny_release.shift_pressed = true
    tiny_release.position = Vector2(102,102)
    board._unhandled_input(tiny_release)
    check(board.view.pan == Vector2(5,7) and board.view.zoom == 32.0, "tiny shift drag ignored")
    check(_clicked_cells.is_empty(), "tiny shift drag emits no cell")

    board.view.pan = Vector2.ZERO
    board.view.zoom = 32.0
    _send_left_click(board, Vector2(48,16), Vector2(48,16))
    check(_clicked_cells.size() == 1, "normal left click still toggles after select zoom")
    board.free()

func _test_board_view_redraws_on_resize() -> void:
    var board = BoardView.new()
    root.add_child(board)
    check(board.get_viewport().size_changed.is_connected(Callable(board, "queue_redraw")), "board redraws on viewport resize")
    board.free()

func _test_hud_direction_state() -> void:
    var hud = HUD.new()
    hud._ready()
    hud.update_state(LifeModel.PlayMode.FORWARD, 3, true)
    check(hud._state_label.text == "Playing forward", "hud shows forward playback")
    hud.update_state(LifeModel.PlayMode.BACKWARD, 2, true)
    check(hud._state_label.text == "Reverting backward", "hud shows backward playback")
    hud.update_state(LifeModel.PlayMode.STOPPED, 0, false)
    check(hud._state_label.text == "Stopped", "hud shows stopped state")
    hud.free()

func _record_speed(speed: float) -> void:
    _reported_speed = speed

func _record_view_all() -> void:
    _view_all_requested = true

func _test_hud_speed_slider() -> void:
    var hud = HUD.new()
    # Range/HSlider only emits value_changed while inside the scene tree, so
    # attach HUD to the live test root (this also runs its _ready automatically).
    root.add_child(hud)
    check(hud._speed_slider.min_value == 1.0, "speed slider min 1")
    check(hud._speed_slider.max_value == 30.0, "speed slider max 30")
    check(hud._speed_slider.step == 1.0, "speed slider step 1")
    check(hud._speed_slider.value == 8.0, "speed slider default 8")
    check(hud._speed_label.text == "Speed: 8 gen/s", "speed label default")
    _reported_speed = 0.0
    hud.speed_changed.connect(_record_speed)
    hud._speed_slider.value = 12.0
    check(is_equal_approx(_reported_speed, 12.0), "speed slider emits speed_changed")
    check(hud._speed_label.text == "Speed: 12 gen/s", "speed label updates")
    hud.update_state(LifeModel.PlayMode.FORWARD, 2, true)
    check(hud._speed_slider.editable, "speed slider stays editable while playing")
    check(not hud._view_all_button.disabled, "view all button stays enabled while playing")
    _view_all_requested = false
    hud.view_all_requested.connect(_record_view_all)
    hud._view_all_button.pressed.emit()
    check(_view_all_requested, "view all button emits request")
    hud.free()

func _test_hud_nested_type() -> void:
    var hud = HUD.new()
    root.add_child(hud)
    check(hud.has_signal("nested_type_selected"), "HUD reports nested type selections")
    if not hud.has_signal("nested_type_selected"):
        hud.free()
        return
    var selector = hud._nested_type_selector
    check(hud._grid.disabled, "Fast starts with grid disabled")
    check(not selector.disabled and selector.get_selected_id() == 0 and hud._nested_type == 0, "default nested type is Fast")
    check(selector.item_count == 2 and selector.get_item_text(0) == "Fast (for fun)" and selector.get_item_text(1) == "Slow-motion (genuine)", "nested type choices")
    var selections := []
    hud.nested_type_selected.connect(func(id): selections.append(id))
    selector.select(1)
    selector.item_selected.emit(1)
    check(selections == [1] and hud._nested_type == 1, "selecting Slow-motion stores and emits ID 1")
    check(not hud._grid.disabled, "Slow enables grid immediately")
    for mode in [HUD.Mode.CROP, HUD.Mode.ENTERING, HUD.Mode.NESTED, HUD.Mode.EXITING]:
        hud.update_state(LifeModel.PlayMode.STOPPED, 0, false, mode)
        check(selector.disabled, "nested type locked in mode %d" % mode)
        check(hud._grid.disabled, "grid locked in mode %d" % mode)
        selector.select(0)
        selector.item_selected.emit(0)
        check(selections == [1] and selector.get_selected_id() == 1, "ignore locked switch in mode %d" % mode)
    hud.update_state(LifeModel.PlayMode.STOPPED, 0, false)
    check(not selector.disabled and selector.get_selected_id() == 1, "regular restores selector and keeps choice")
    selector.select(0)
    selector.item_selected.emit(0)
    check(selections == [1, 0] and hud._nested_type == 0, "selecting Fast stores and emits ID 0")
    check(hud._grid.disabled, "Fast disables grid immediately")
    hud.update_state(LifeModel.PlayMode.FORWARD, 1, true)
    check(hud._grid.disabled and not selector.disabled, "Fast regular refresh keeps grid disabled")
    hud.free()

func _test_hud_nested_fast() -> void:
    var hud = HUD.new()
    root.add_child(hud)
    check(hud.has_method("update_nested_fast"), "HUD accepts Fast playback updates")
    if not hud.has_method("update_nested_fast"):
        hud.free()
        return
    hud._speed_slider.value = 19
    hud.update_nested_playback("Slow-motion", 0.5, false, true, false, false)
    hud.update_nested_fast(LifeModel.PlayMode.STOPPED, 0, false)
    check(hud._revert_button.disabled and hud._step_backward_button.disabled, "Fast starts without history")
    check(not hud._nested_progress.visible and hud._state_label.text == "Fast: Stopped", "Fast hides slow progress")
    check(hud._speed_slider.editable and hud._speed_label.text == "Speed: 19 gen/s", "Fast restores selected speed")
    check(not hud._start_button.disabled and hud._stop_button.disabled and not hud._step_forward_button.disabled, "Fast stopped allows start and step")
    check(not hud._reset_button.disabled and not hud._view_all_button.disabled, "Fast allows reset and view all")
    check(not hud._nested_button.disabled and hud._nested_button.text == "Exit Nested", "Fast allows exit")
    check(hud._nested_type_selector.disabled and hud._grid.disabled and hud._pattern_buttons.all(func(b): return b.disabled), "Fast locks selectors and patterns")
    hud.update_nested_fast(LifeModel.PlayMode.STOPPED, 5, true)
    check(hud._generation_label.text == "Nested (Fast): gen 5", "Fast shows meta-generation")
    check(not hud._revert_button.disabled and not hud._step_backward_button.disabled, "Fast unlocks history")
    hud.update_nested_fast(LifeModel.PlayMode.FORWARD, 6, true)
    check(hud._state_label.text == "Fast: Playing forward" and not hud._stop_button.disabled, "Fast forward allows stop")
    check(hud._step_forward_button.disabled and hud._step_backward_button.disabled and not hud._revert_button.disabled, "Fast playing allows reversal but locks stepping")
    hud.update_nested_fast(LifeModel.PlayMode.BACKWARD, 5, true)
    check(hud._state_label.text == "Fast: Reverting backward" and not hud._start_button.disabled, "Fast backward allows start")
    check(hud._panel.position.y + hud._panel.get_combined_minimum_size().y <= 720, "Fast controls fit 720p")
    hud.free()

func _test_hud_nested_playback() -> void:
    var hud = HUD.new()
    root.add_child(hud)
    hud._speed_slider.value = 17
    hud._nested_type_selector.select(1)
    hud._nested_type_selector.item_selected.emit(1)
    hud.update_state(LifeModel.PlayMode.STOPPED, 3, true, HUD.Mode.NESTED)
    check(hud._start_button.disabled and hud._step_forward_button.disabled, "nested waits for playback flags")
    check(hud._speed_label.text == "Speed: N/A (slow-motion)", "slow-motion replaces regular speed")
    check(hud.has_method("update_nested_playback"), "HUD accepts nested playback updates")
    if not hud.has_method("update_nested_playback"):
        hud.free()
        return

    hud.update_nested_playback("sub-tick 1 / 35,328", 1.0 / 35328, false, false, false, true, 2)
    check(hud._state_label.text == "sub-tick 1 / 35,328" and hud._generation_label.text == "Slow-motion · meta-gen 2", "slow status")
    check(hud._nested_progress.visible and is_equal_approx(hud._nested_progress.value, 100.0 / 35328), "first sub-tick progress")
    check(hud._start_button.disabled and hud._stop_button.disabled and hud._step_forward_button.disabled, "single step locks playback")
    check(not hud._reset_button.disabled and not hud._view_all_button.disabled, "single step allows reset and view all")
    check(not hud._nested_button.disabled and hud._nested_button.text == "Exit Nested", "single step allows exit")

    hud.update_nested_playback("Nested: ready", 1.0, true, false, true, true)
    check(not hud._start_button.disabled and hud._stop_button.disabled and not hud._step_forward_button.disabled, "ready allows start and step")
    check(hud._nested_progress.value == 100.0, "ready shows completed progress")
    hud.update_nested_playback("Nested: playing meta-gen 3 (25%)", 0.25, false, true, false, true)
    check(hud._state_label.text == "Nested: playing meta-gen 3 (25%)", "playing shows meta-generation")
    check(hud._start_button.disabled and not hud._stop_button.disabled and hud._step_forward_button.disabled, "playing allows stop")
    check(hud._panel.position.y + hud._panel.get_combined_minimum_size().y <= 720, "nested controls fit 720p")
    hud.update_nested_playback("Nested: paused meta-gen 3 (25%)", 0.25, true, false, false, false)
    check(not hud._start_button.disabled and hud._stop_button.disabled and hud._step_forward_button.disabled, "paused allows resume only")
    check(hud._reset_button.disabled, "nested respects disabled reset flag")
    check(hud._revert_button.disabled and hud._step_backward_button.disabled, "nested locks history")
    check(not hud._speed_slider.editable and hud._speed_label.text == "Speed: N/A (slow-motion)", "slow-motion locks speed")
    check(hud._grid.disabled and hud._pattern_buttons.all(func(b): return b.disabled), "nested locks grid and patterns")

    hud.update_state(LifeModel.PlayMode.STOPPED, 3, true, HUD.Mode.EXITING)
    check(hud._view_all_button.disabled and hud._nested_button.disabled and not hud._nested_progress.visible, "transition locks view and hides progress")
    hud.update_state(LifeModel.PlayMode.STOPPED, 3, true)
    check(not hud._nested_progress.visible and hud._state_label.text == "Stopped", "regular hides nested status")
    check(hud._speed_slider.editable and hud._speed_label.text == "Speed: 17 gen/s", "regular restores selected speed")
    check(not hud._grid.disabled and hud._pattern_buttons.all(func(b): return not b.disabled), "regular restores grid and patterns")
    check(not hud._revert_button.disabled and not hud._step_backward_button.disabled, "regular restores history controls")
    hud.update_state(LifeModel.PlayMode.STOPPED, 0, false)
    check(hud._revert_button.disabled and hud._step_backward_button.disabled, "fresh regular run locks history")
    hud.free()
