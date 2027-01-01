extends SceneTree
# Phase 0 feasibility spike for genuine Life-in-Life (OTCA metapixel) on GPU.
#
# Run from repo root:
#   "/Applications/Godot.app/Contents/MacOS/Godot" \
#     --path main-quest/life-game --script res://spike/phase0_spike.gd -- <mode>
# Modes: selftest | bench | validate4 [meta_generations]
#
# A local RenderingDevice requires a windowed Forward+/Mobile run here. The
# shader packs 32 cells per uint32 word and runs exact B3/S23 with bitwise
# operations; host script supplies 4x4 / 1x1 meta-grids of OTCA metapixel tiles.

const PITCH := 2048
const PAD := 64
const OVERHANG := 5
const CENTER_MIN := 768
const CENTER_SIZE := 512
const CHUNK := 64
const GENS_PER_META_GEN := 35328

var _ran := false
var _rd: RenderingDevice
var _shader_rid: RID
var _pipeline: RID
var _buf_a: RID
var _buf_b: RID
var _params_rid: RID
var _set_ab: RID
var _set_ba: RID
var _words_x := 0
var _rows_y := 0
var _current := 0
var _groups_x := 0
var _groups_y := 0
var _on_cells: Array[Vector2i] = []
var _off_cells: Array[Vector2i] = []


func _process(_delta: float) -> bool:
    if _ran:
        return true
    _ran = true
    var args := OS.get_cmdline_user_args()
    var mode := "selftest"
    if args.size() > 0:
        mode = args[0]
    var code := 1
    match mode:
        "selftest":
            code = _run_selftest()
        "bench":
            code = _run_bench()
        "validate4":
            var meta_gens := 2
            if args.size() > 1:
                meta_gens = int(args[1])
            code = _run_validate4(meta_gens)
        _:
            printerr("unknown mode: ", mode)
            code = 2
    quit(code)
    return true


# --- GPU setup / buffers ----------------------------------------------------

func _init_gpu() -> bool:
    _rd = RenderingServer.create_local_rendering_device()
    if _rd == null:
        printerr("Could not create local RenderingDevice (need Forward+/Mobile renderer).")
        return false
    var shader_text := FileAccess.get_file_as_string("res://spike/life_step.glsl")
    var lines := shader_text.split("\n")
    while lines.size() > 0 and lines[0].strip_edges() == "#[compute]":
        lines.remove_at(0)
    var source := RDShaderSource.new()
    source.source_compute = "\n".join(lines)
    var spirv := _rd.shader_compile_spirv_from_source(source)
    if spirv.compile_error_compute != "":
        printerr("compute shader compile error:\n", spirv.compile_error_compute)
        return false
    _shader_rid = _rd.shader_create_from_spirv(spirv)
    _pipeline = _rd.compute_pipeline_create(_shader_rid)
    return true


func _shutdown_gpu() -> void:
    _free_buffers()
    if _pipeline.is_valid():
        _rd.free_rid(_pipeline)
        _pipeline = RID()
    if _shader_rid.is_valid():
        _rd.free_rid(_shader_rid)
        _shader_rid = RID()
    if _rd != null:
        _rd.free()
        _rd = null


func _free_buffers() -> void:
    if _rd == null:
        return
    for rid in [_set_ab, _set_ba, _params_rid, _buf_a, _buf_b]:
        if rid.is_valid():
            _rd.free_rid(rid)
    _set_ab = RID()
    _set_ba = RID()
    _params_rid = RID()
    _buf_a = RID()
    _buf_b = RID()


func _make_uniform_set(src_rid: RID, dst_rid: RID) -> RID:
    var u_src := RDUniform.new()
    u_src.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER
    u_src.binding = 0
    u_src.add_id(src_rid)
    var u_dst := RDUniform.new()
    u_dst.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER
    u_dst.binding = 1
    u_dst.add_id(dst_rid)
    var u_params := RDUniform.new()
    u_params.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER
    u_params.binding = 2
    u_params.add_id(_params_rid)
    return _rd.uniform_set_create([u_src, u_dst, u_params], _shader_rid, 0)


func _put_u32_le(bytes: PackedByteArray, offset: int, value: int) -> void:
    bytes[offset] = value & 0xff
    bytes[offset + 1] = (value >> 8) & 0xff
    bytes[offset + 2] = (value >> 16) & 0xff
    bytes[offset + 3] = (value >> 24) & 0xff


func _setup_buffers(initial: PackedByteArray, words_x: int, rows_y: int) -> void:
    _free_buffers()
    _words_x = words_x
    _rows_y = rows_y
    _current = 0
    _groups_x = int((words_x + 7) / 8)
    _groups_y = int((rows_y + 7) / 8)
    _buf_a = _rd.storage_buffer_create(initial.size(), initial)
    var zeros := PackedByteArray()
    zeros.resize(initial.size())
    _buf_b = _rd.storage_buffer_create(zeros.size(), zeros)
    var params_bytes := PackedByteArray()
    params_bytes.resize(8)
    _put_u32_le(params_bytes, 0, words_x)
    _put_u32_le(params_bytes, 4, rows_y)
    _params_rid = _rd.storage_buffer_create(8, params_bytes)
    _set_ab = _make_uniform_set(_buf_a, _buf_b)
    _set_ba = _make_uniform_set(_buf_b, _buf_a)


func _step_generations(count: int, chunk: int = CHUNK) -> int:
    var start := Time.get_ticks_usec()
    var remaining := count
    while remaining > 0:
        var n: int = mini(chunk, remaining)
        var cl := _rd.compute_list_begin()
        _rd.compute_list_bind_compute_pipeline(cl, _pipeline)
        for _i in n:
            if _current == 0:
                _rd.compute_list_bind_uniform_set(cl, _set_ab, 0)
            else:
                _rd.compute_list_bind_uniform_set(cl, _set_ba, 0)
            _rd.compute_list_dispatch(cl, _groups_x, _groups_y, 1)
            _rd.compute_list_add_barrier(cl)
            _current = 1 - _current
        _rd.compute_list_end()
        _rd.submit()
        _rd.sync()
        remaining -= n
    return Time.get_ticks_usec() - start


func _read_current() -> PackedByteArray:
    return _rd.buffer_get_data(_buf_a if _current == 0 else _buf_b)


# --- Bits / RLE / OTCA field ------------------------------------------------

func _set_bit(bytes: PackedByteArray, x: int, y: int, words_x: int) -> void:
    var word_idx := y * words_x + (x >> 5)
    var bit := x & 31
    var byte_idx := word_idx * 4 + (bit >> 3)
    bytes[byte_idx] = bytes[byte_idx] | (1 << (bit & 7))


func _get_bit(bytes: PackedByteArray, x: int, y: int, words_x: int) -> bool:
    var word_idx := y * words_x + (x >> 5)
    var bit := x & 31
    var byte_idx := word_idx * 4 + (bit >> 3)
    return (bytes[byte_idx] & (1 << (bit & 7))) != 0


func _load_rle(path: String) -> Array[Vector2i]:
    var text := FileAccess.get_file_as_string(path)
    var cells: Array[Vector2i] = []
    var x := 0
    var y := 0
    var num := 0
    var has_num := false
    for raw_line in text.split("\n"):
        var line := raw_line.strip_edges()
        if line.is_empty() or line.begins_with("#"):
            continue
        for ch in line:
            if ch == "b" or ch == "o" or ch == "$" or ch == "!":
                var n := num if has_num else 1
                num = 0
                has_num = false
                if ch == "b":
                    x += n
                elif ch == "o":
                    for k in n:
                        cells.append(Vector2i(x + k, y))
                    x += n
                elif ch == "$":
                    y += n
                    x = 0
                else:
                    return cells
            elif ch >= "0" and ch <= "9":
                num = num * 10 + (ch.unicode_at(0) - 48)
                has_num = true
    return cells


func _load_tiles() -> void:
    if _on_cells.is_empty():
        _on_cells = _load_rle("res://spike/data/otca_on.rle")
        _off_cells = _load_rle("res://spike/data/otca_off.rle")
        print("Loaded OTCA templates: ON=", _on_cells.size(), " OFF=", _off_cells.size())


func _build_otca_field(n: int, meta_bits: Dictionary) -> Dictionary:
    _load_tiles()
    var t := PITCH * n + 2 * PAD
    var words_x := t / 32
    var rows_y := t
    var bytes := PackedByteArray()
    bytes.resize(words_x * rows_y * 4)
    for j in n:
        for i in n:
            var cells: Array[Vector2i] = _on_cells if meta_bits.get(Vector2i(i, j), false) else _off_cells
            # OR the overlap at interior seams. Outside the aligned patch the
            # template includes pieces of absent neighbours; discard those.
            var base_x := PAD + PITCH * i - OVERHANG
            var base_y := PAD + PITCH * j - OVERHANG
            for c in cells:
                var x := base_x + c.x
                var y := base_y + c.y
                if x >= PAD and x < t - PAD and y >= PAD and y < t - PAD:
                    _set_bit(bytes, x, y, words_x)
    return {"bytes": bytes, "words_x": words_x, "rows_y": rows_y}


func _center(bytes: PackedByteArray, i: int, j: int) -> PackedByteArray:
    var x := PAD + PITCH * i + CENTER_MIN
    var y := PAD + PITCH * j + CENTER_MIN
    var result := PackedByteArray()
    for row in CENTER_SIZE:
        var start := (y + row) * _words_x * 4 + (x >> 3)
        result.append_array(bytes.slice(start, start + (CENTER_SIZE >> 3)))
    return result


func _decode4(bytes: PackedByteArray, on: PackedByteArray) -> String:
    # Compare every display bit at this phase. A damaged tile is neither state.
    var off := PackedByteArray()
    off.resize(CENTER_SIZE * CENTER_SIZE >> 3)
    var rows := PackedStringArray()
    for j in 4:
        var row := ""
        for i in 4:
            var display := _center(bytes, i, j)
            row += "." if display == off else ("O" if display == on else "?")
        rows.append(row)
    return "/".join(rows)


# --- Modes ------------------------------------------------------------------

func _cpu_step(prev: PackedByteArray, words_x: int, rows_y: int) -> PackedByteArray:
    var nxt := PackedByteArray()
    nxt.resize(prev.size())
    var x_begin := 32
    var x_end := (words_x - 1) * 32
    for y in range(1, rows_y - 1):
        for x in range(x_begin, x_end):
            var live_neighbors := 0
            for dy in [-1, 0, 1]:
                for dx in [-1, 0, 1]:
                    if dx == 0 and dy == 0:
                        continue
                    if _get_bit(prev, x + dx, y + dy, words_x):
                        live_neighbors += 1
            var alive := _get_bit(prev, x, y, words_x)
            if live_neighbors == 3 or (live_neighbors == 2 and alive):
                _set_bit(nxt, x, y, words_x)
    return nxt


func _run_selftest() -> int:
    if not _init_gpu():
        return 1
    var words_x := 69
    var rows_y := 91
    var cells_x := words_x * 32
    var initial := PackedByteArray()
    initial.resize(words_x * rows_y * 4)
    var rng := RandomNumberGenerator.new()
    rng.seed = 42
    for y in range(1, rows_y - 1):
        for x in range(32, cells_x - 32):
            if rng.randf() < 0.35:
                _set_bit(initial, x, y, words_x)
    _setup_buffers(initial, words_x, rows_y)
    var gpu_usec := _step_generations(6, 6)
    var gpu_bytes := _read_current()
    var cpu_bytes := initial
    for _g in 6:
        cpu_bytes = _cpu_step(cpu_bytes, words_x, rows_y)
    var equal := gpu_bytes == cpu_bytes
    print("Selftest GPU vs CPU 6 gens on ", cells_x, "x", rows_y, ": ", "PASS" if equal else "FAIL", " (", gpu_usec / 1000.0, " ms)")
    if not equal:
        var diffs := 0
        for i in mini(gpu_bytes.size(), cpu_bytes.size()):
            if gpu_bytes[i] != cpu_bytes[i]:
                diffs += 1
        print("  differing bytes: ", diffs)
    _shutdown_gpu()
    return 0 if equal else 1


func _run_bench() -> int:
    if not _init_gpu():
        return 1
    print("GPU: ", RenderingServer.get_video_adapter_name(), " CPU: ", OS.get_processor_name())
    print("Chunk: ", CHUNK, " generations per submit/sync")
    for n in [1, 4]:
        var field := _build_otca_field(n, {})
        _setup_buffers(field["bytes"], field["words_x"], field["rows_y"])
        print("N=", n, " grid=", field["words_x"] * 32, "x", field["rows_y"],
            " MiB per buffer=", field["bytes"].size() / 1048576.0)
        for gens: int in [300, GENS_PER_META_GEN]:
            var usec := _step_generations(gens)
            var ms_per_gen := usec / 1000.0 / gens
            print("  ", gens, " gens=", usec / 1000.0, " ms -> %.4f ms/gen" % ms_per_gen,
                " projected meta-tick=" if gens == 300 else " measured meta-tick=",
                "%.3f s" % (ms_per_gen * GENS_PER_META_GEN / 1000.0))
        _free_buffers()
    _shutdown_gpu()
    return 0


func _run_validate4(meta_gens: int) -> int:
    if meta_gens < 1:
        printerr("Expected a positive number of meta-generations")
        return 2
    if not _init_gpu():
        return 1
    # Blinker: exercise births, deaths and survival at the top and left edges.
    const HORIZONTAL := "..../OOO./..../...."
    const VERTICAL := ".O../.O../.O../...."
    var meta_bits := {
        Vector2i(0, 1): true,
        Vector2i(1, 1): true,
        Vector2i(2, 1): true,
    }
    var field := _build_otca_field(4, meta_bits)
    _setup_buffers(field["bytes"], field["words_x"], field["rows_y"])
    var on := _center(field["bytes"], 1, 1)
    var valid := true
    # Golly metafier's first period primes communication. Display k is
    # visible at (k + 1) periods. Never re-seed the buffers between samples.
    for period in range(meta_gens + 2):
        var usec := 0 if period == 0 else _step_generations(GENS_PER_META_GEN)
        var meta := maxi(0, period - 1)
        var expected := HORIZONTAL if meta % 2 == 0 else VERTICAL
        var actual := _decode4(_read_current(), on)
        print("gen ", period * GENS_PER_META_GEN, " meta ", meta, " ", actual,
            " (%.3f s)" % (usec / 1000000.0))
        if actual != expected:
            printerr("Expected ", expected, " (? = unmatched display)")
            valid = false
            break
    print("Blinker: ", "PASS" if valid else "FAIL")
    _shutdown_gpu()
    return 0 if valid else 1
