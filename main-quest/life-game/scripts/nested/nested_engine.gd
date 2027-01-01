extends Node

signal progress(micro_done: int, micro_total: int)
signal sub_tick_completed(micro_generation: int)
signal priming_completed()
signal meta_step_completed(bits: Array[bool])
signal job_cancelled()
signal decode_failed()

const Pattern = preload("res://scripts/nested/nested_pattern.gd")
const GENS_PER_META_GEN := 35328
const CHUNK := 64
const PITCH := 2048
const PAD := 64
const OVERHANG := 5
const CENTER_MIN := 768
const CENTER_SIZE := 512

enum Job { IDLE, PRIME, STEP, MICRO }

var auto_process := true
var _job := Job.IDLE
var _releasing := false
var _paused := false
var _primed := false
var _generation := 0
var _done := 0
var _total := 0
var _initial: Array[bool] = []
var _display: Array[bool] = []
var _n := 0
var _side := 0
var _field := PackedByteArray()
var _on := PackedByteArray()
var _off := PackedByteArray()

var _rd: RenderingDevice
var _shader: RID
var _pipeline: RID
var _params: RID
var _buffers: Array[RID] = []
var _flags: Array[RID] = []
var _sets: Array[RID] = []
var _current := 0
var _groups: Vector2i


func load_meta_bits(initial_bits: Array[bool], grid_n: int = Pattern.NESTED_DEFAULT_N) -> bool:
	# Buffer sizes are unsigned 32-bit byte counts in RenderingDevice.
	if _releasing or grid_n <= 0 or grid_n > 90 or initial_bits.size() != grid_n * grid_n:
		return false
	_release()
	_initial.clear()
	_display.clear()
	_n = grid_n
	_side = PITCH * _n + 2 * PAD
	if not _build_field(initial_bits):
		_field.clear()
		return false
	if not _upload():
		return false
	_initial = initial_bits.duplicate()
	_display = _initial.duplicate()
	return true


func is_busy() -> bool:
	return _job != Job.IDLE


func is_paused() -> bool:
	return _paused


func is_primed() -> bool:
	return _primed


func get_micro_generation() -> int:
	return _generation


func get_meta_bits() -> Array[bool]:
	return _display.duplicate()


func get_field_info() -> Dictionary:
	if _field.is_empty():
		return {}
	return field_info_for_grid(_n)


static func field_info_for_grid(n: int) -> Dictionary:
	var side := PITCH * n + 2 * PAD
	return {
		"grid_n": n, "words_x": side >> 5, "rows_y": side,
		"padded_size": Vector2i(side, side), "total_cells": side * side,
		"pitch": PITCH, "left_pad": PAD, "overhang": OVERHANG,
		"field_bounds": Rect2i(PAD, PAD, PITCH * n, PITCH * n),
	}


func get_packed_field_copy() -> PackedByteArray:
	# Only snapshot on field changes. The host template remains valid at
	# generation zero, including after reset or an unavailable GPU.
	if _rd != null and _generation > 0:
		return _read_current()
	return _field.duplicate()


func start_priming() -> void:
	if not _primed:
		_start(Job.PRIME, GENS_PER_META_GEN - _generation)


func start_step_meta() -> void:
	# The raw OTCA templates need one period to prime communication.
	var remaining := GENS_PER_META_GEN - _generation % GENS_PER_META_GEN
	_start(Job.STEP, remaining if _primed else remaining + GENS_PER_META_GEN)


func start_micro_step(count: int = 1) -> void:
	if count > 0:
		_start(Job.MICRO, count)


func _start(job: Job, total: int) -> void:
	if _releasing:
		return
	if is_busy():
		if _job == job:
			resume()
		return
	if _initial.is_empty() or (_rd == null and not _upload()):
		return
	_job = job
	_done = 0
	_total = total


func pause() -> void:
	_paused = is_busy()


func resume() -> void:
	_paused = false


func cancel() -> void:
	reset()


func reset() -> void:
	var active := is_busy()
	# Keep the exact initial host field; re-upload only on the next start.
	_shutdown_gpu()
	_job = Job.IDLE
	_paused = false
	_primed = false
	_generation = 0
	_done = 0
	_display = _initial.duplicate()
	if active:
		job_cancelled.emit()


func _process(_delta: float) -> void:
	if auto_process:
		process_chunk()


func process_chunk() -> void:
	if not is_busy() or _paused or _done == _total:
		return
	var micro := _job == Job.MICRO
	var count := 1 if micro else mini(CHUNK, _total - _done)
	_dispatch(count)
	_generation += count
	_done += count
	progress.emit(_done, _total)
	# A progress listener can cancel or reset synchronously.
	if not is_busy() or _done == 0:
		return
	if _done == _total:
		_job = Job.IDLE
		_paused = false
	elif not micro:
		return
	var generation := _generation
	if _generation % GENS_PER_META_GEN == 0:
		_complete_period()
	if micro and _generation == generation:
		sub_tick_completed.emit(generation)


func _complete_period() -> void:
	var decoded := _decode(_read_current())
	if decoded.is_empty():
		push_error("Unrecognized OTCA display at generation %d" % _generation)
		_job = Job.IDLE
		reset()
		job_cancelled.emit()
		decode_failed.emit()
		return
	# The first period synchronizes communication; its display is still gen 0.
	var first := _generation == GENS_PER_META_GEN
	if decoded != (_initial if first else Pattern.next_meta_bits(_display, _n)):
		push_error("OTCA display differs from bounded Life at generation %d" % _generation)
	_display = decoded
	_primed = true
	if first:
		priming_completed.emit()
	else:
		meta_step_completed.emit(get_meta_bits())


func _exit_tree() -> void:
	_release()


func _release() -> void:
	# Synchronous cancellation listeners must not re-upload the old field
	# while its device is being replaced or the node is leaving the tree.
	_releasing = true
	reset()
	_releasing = false


func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE:
		_shutdown_gpu()


# The two bundled RLE files contain comments followed by runs (no header).
static func tile(on: bool) -> Array[Vector2i]:
	var path := "res://spike/data/otca_on.rle" if on else "res://spike/data/otca_off.rle"
	var cells: Array[Vector2i] = []
	var x := 0
	var y := 0
	var count := 0
	for line in FileAccess.get_file_as_string(path).split("\n"):
		if line.begins_with("#"):
			continue
		for ch in line:
			if ch >= "0" and ch <= "9":
				count = count * 10 + ch.unicode_at(0) - 48
				continue
			var run := maxi(count, 1)
			match ch:
				"!":
					return cells
				"$":
					y += run
					x = 0
				"o", "b":
					if ch == "o":
						for k in run:
							cells.append(Vector2i(x + k, y))
					x += run
				_:
					continue
			count = 0
	return []


func _build_field(bits: Array[bool]) -> bool:
	var on := tile(true)
	var off := tile(false)
	if on.is_empty() or off.is_empty():
		push_error("Missing or incomplete OTCA templates")
		return false
	_field = PackedByteArray()
	if _field.resize((_side * _side) >> 3) != OK:
		return false
	# Derive the ON signature even for a completely dead initial grid.
	_on = PackedByteArray()
	_on.resize(CENTER_SIZE * CENTER_SIZE >> 3)
	_off.resize(_on.size())
	for cell in on:
		var local := cell - Vector2i.ONE * (CENTER_MIN + OVERHANG)
		if local.x >= 0 and local.x < CENTER_SIZE and local.y >= 0 and local.y < CENTER_SIZE:
			_on[(local.y * CENTER_SIZE + local.x) >> 3] |= 1 << (local.x & 7)
	for j in _n:
		for i in _n:
			var cells := on if bits[j * _n + i] else off
			var base := Vector2i(i, j) * PITCH + Vector2i.ONE * (PAD - OVERHANG)
			# OR interior seams. Only outer overhangs belong to absent neighbors.
			for cell in cells:
				var x := base.x + cell.x
				var y := base.y + cell.y
				if x >= PAD and x < _side - PAD and y >= PAD and y < _side - PAD:
					_field[(y * _side + x) >> 3] |= 1 << (x & 7)
	return true


func _decode(bytes: PackedByteArray) -> Array[bool]:
	var bits: Array[bool] = []
	for j in _n:
		for i in _n:
			var x := PAD + PITCH * i + CENTER_MIN
			var y := PAD + PITCH * j + CENTER_MIN
			var center := PackedByteArray()
			for row in CENTER_SIZE:
				var start := ((y + row) * _side + x) >> 3
				center.append_array(bytes.slice(start, start + (CENTER_SIZE >> 3)))
			if center != _off and center != _on:
				return []
			bits.append(center == _on)
	return bits


func _upload() -> bool:
	return _init_gpu(_field, _side >> 5, _side)


func _init_gpu(initial: PackedByteArray, words: int, rows: int) -> bool:
	_rd = RenderingServer.create_local_rendering_device()
	if _rd == null:
		printerr("Nested Life requires a local RenderingDevice (windowed Forward+/Mobile).")
		return false
	var source := RDShaderSource.new()
	source.source_compute = FileAccess.get_file_as_string("res://scripts/nested/life_step_rows.glsl").trim_prefix("#[compute]")
	var spirv := _rd.shader_compile_spirv_from_source(source)
	if not spirv.compile_error_compute.is_empty():
		push_error(spirv.compile_error_compute)
		_shutdown_gpu()
		return false
	_shader = _rd.shader_create_from_spirv(spirv)
	if _shader.is_valid():
		_pipeline = _rd.compute_pipeline_create(_shader)
	if not _pipeline.is_valid() or not _create_buffers(initial, words, rows):
		push_error("Failed to allocate nested compute resources")
		_shutdown_gpu()
		return false
	return true


func _create_buffers(initial: PackedByteArray, words: int, rows: int) -> bool:
	_current = 0
	# Each 4x8 group covers four words across and 8 * 16 rows.
	_groups = Vector2i((words + 3) >> 2, (rows + 127) >> 7)
	_params = _rd.storage_buffer_create(8, PackedInt32Array([words, rows]).to_byte_array())
	var zeros := PackedByteArray()
	if not _params.is_valid() or zeros.resize(initial.size()) != OK:
		return false
	_buffers = [_rd.storage_buffer_create(initial.size(), initial), _rd.storage_buffer_create(zeros.size(), zeros)]
	if not _buffers[0].is_valid() or not _buffers[1].is_valid():
		return false
	# One change mask per 16-row word column, plus two guard rows.
	# Force a full first pass: there is no preceding generation to compare.
	var flags := PackedByteArray()
	if flags.resize(words * (((rows + 15) >> 4) + 2) * 4) != OK:
		return false
	var second := _rd.storage_buffer_create(flags.size(), flags)
	flags.fill(255)
	# The field guards never change. Clear their flags too, so they don't
	# keep the outer blocks active on every other generation.
	var stride := words * 4
	for offset in range(0, flags.size(), stride):
		flags.encode_u32(offset, 0)
		flags.encode_u32(offset + stride - 4, 0)
	for offset in range(0, stride, 4):
		flags.encode_u32(offset, 0)
		flags.encode_u32(flags.size() - stride + offset, 0)
	_flags = [_rd.storage_buffer_create(flags.size(), flags), second]
	if not _flags[0].is_valid() or not _flags[1].is_valid():
		return false
	for i in 2:
		var uniforms: Array[RDUniform] = []
		for rid in [_buffers[i], _buffers[1 - i], _params, _flags[i], _flags[1 - i]]:
			var uniform := RDUniform.new()
			uniform.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER
			uniform.binding = uniforms.size()
			uniform.add_id(rid)
			uniforms.append(uniform)
		var binding := _rd.uniform_set_create(uniforms, _shader, 0)
		if not binding.is_valid():
			return false
		_sets.append(binding)
	return true


func _dispatch(count: int) -> void:
	var list := _rd.compute_list_begin()
	_rd.compute_list_bind_compute_pipeline(list, _pipeline)
	for i in count:
		_rd.compute_list_bind_uniform_set(list, _sets[_current], 0)
		_rd.compute_list_dispatch(list, _groups.x, _groups.y, 1)
		_rd.compute_list_add_barrier(list)
		_current = 1 - _current
	_rd.compute_list_end()
	_rd.submit()
	_rd.sync()


func _read_current() -> PackedByteArray:
	return _rd.buffer_get_data(_buffers[_current])


func _shutdown_gpu() -> void:
	if _rd == null:
		return
	for rid in _sets + _buffers + _flags + [_params, _pipeline, _shader]:
		if rid.is_valid():
			_rd.free_rid(rid)
	_sets.clear()
	_buffers.clear()
	_flags.clear()
	_params = RID()
	_pipeline = RID()
	_shader = RID()
	_rd.free()
	_rd = null
