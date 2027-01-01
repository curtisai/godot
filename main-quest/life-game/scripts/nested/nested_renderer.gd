extends RefCounted

const ViewState = preload("res://scripts/view_state.gd")
const EngineField = preload("res://scripts/nested/nested_engine.gd")

var _rd: RenderingDevice
var _density_pipeline: RID
var _density_set: RID
var _translate_pipeline: RID
var _translate_set: RID
var _meta: Array[bool] = []
var _view_pipeline: RID
var _view_shader: RID
var _field: RID
var _counts: RID
var _pixels: RID
var _view_set: RID
var _resources: Array[RID] = []
var _levels: Array[Vector2i] = []
var _size := Vector2i.ZERO
var _texture: ImageTexture
var _last_ms := 0.0


func set_meta_bits(bits: Array[bool], grid_n: int) -> bool:
	if grid_n < 1 or grid_n > 8 or bits.size() != grid_n * grid_n:
		return false
	if bits == _meta:
		return true
	if bits.size() != _meta.size():
		var side := grid_n * EngineField.PITCH + 2 * EngineField.PAD
		var zeros := PackedByteArray()
		if zeros.resize(side * side >> 3) != OK or not _setup(zeros, side):
			return false
		if not _cache_tiles():
			_release()
			return false
	# Two 64-bit masks cover all presets. Refresh neighboring tiles too:
	# the RLE patterns can extend five cells past their nominal edges.
	var params := PackedInt32Array([grid_n, _levels[0].y >> 5, EngineField.PAD,
		EngineField.OVERHANG, 0, 0, 0, 0])
	for i in bits.size():
		if bits[i]:
			params[4 + (i >> 5)] |= 1 << (i & 31)
		if _meta.is_empty() or bits[i] != _meta[i]:
			var x := i % grid_n
			var y := i / grid_n
			for row in range(maxi(0, y - 1), mini(grid_n, y + 2)):
				for col in range(maxi(0, x - 1), mini(grid_n, x + 2)):
					var j := row * grid_n + col
					params[6 + (j >> 5)] |= 1 << (j & 31)
	var list := _rd.compute_list_begin()
	_rd.compute_list_bind_compute_pipeline(list, _translate_pipeline)
	_rd.compute_list_bind_uniform_set(list, _translate_set, 0)
	_rd.compute_list_set_push_constant(list, params.to_byte_array(), params.size() * 4)
	_rd.compute_list_dispatch(list, 1, EngineField.PITCH, bits.size())
	_rd.compute_list_add_barrier(list)
	_build_density(list)
	_meta = bits.duplicate()
	return true


func _cache_tiles() -> bool:
	var shader := _compile("res://scripts/nested/nested_translate.glsl")
	if not shader.is_valid():
		return false
	_translate_pipeline = _track(_rd.compute_pipeline_create(shader))
	var width := EngineField.PITCH + 64
	var height := EngineField.PITCH + 2 * EngineField.OVERHANG
	var packed := PackedByteArray()
	packed.resize(width * height * 2 >> 3)
	for bank in 2:
		var cells := EngineField.tile(bank == 1)
		if cells.is_empty():
			return false
		for cell in cells:
			var x := cell.x + 32 - EngineField.OVERHANG
			packed[((cell.y + bank * height) * width + x) >> 3] |= 1 << (x & 7)
	var tiles := _track(_rd.storage_buffer_create(packed.size(), packed))
	if not tiles.is_valid() or not _translate_pipeline.is_valid():
		return false
	_translate_set = _track(_bind(shader, [tiles, _field]))
	return _translate_set.is_valid()


func set_field(packed_bytes: PackedByteArray, field_info: Dictionary) -> bool:
	var side: int = field_info.get("rows_y", 0)
	if side <= 0 or side % 32 != 0 or field_info.get("words_x") != side >> 5 \
			or packed_bytes.size() != (side * side) >> 3:
		return false
	# Consecutive genuine snapshots share pipelines, storage and viewport.
	if _rd != null and _meta.is_empty() and _levels[0].y == side:
		if _rd.buffer_update(_field, 0, packed_bytes.size(), packed_bytes) != OK:
			return false
	elif not _setup(packed_bytes, side):
		return false
	_build_density(_rd.compute_list_begin())
	return true


func _setup(packed_bytes: PackedByteArray, side: int) -> bool:
	_release()
	_rd = RenderingServer.create_local_rendering_device()
	if _rd == null:
		return false
	var density_shader := _compile("res://scripts/nested/nested_density.glsl")
	_view_shader = _compile("res://scripts/nested/nested_view.glsl")
	if not density_shader.is_valid() or not _view_shader.is_valid():
		_release()
		return false
	_density_pipeline = _track(_rd.compute_pipeline_create(density_shader))
	_view_pipeline = _track(_rd.compute_pipeline_create(_view_shader))

	# Level k covers 2^k cells per axis. The first two levels use the
	# original bits; all remaining levels share a single population buffer.
	_levels = [Vector2i(0, side), Vector2i(0, side >> 1)]
	var width := side >> 2
	var count := 0
	while true:
		_levels.append(Vector2i(count, width))
		count += width * width
		if width == 1:
			break
		width = (width + 1) >> 1
	_field = _track(_rd.storage_buffer_create(packed_bytes.size(), packed_bytes))
	_counts = _track(_rd.storage_buffer_create(count * 4))
	if not _field.is_valid() or not _counts.is_valid() \
			or not _density_pipeline.is_valid() or not _view_pipeline.is_valid():
		_release()
		return false
	_density_set = _track(_bind(density_shader, [_field, _counts]))
	if not _density_set.is_valid():
		_release()
		return false
	return true


func _build_density(list: int) -> void:
	_rd.compute_list_bind_compute_pipeline(list, _density_pipeline)
	_rd.compute_list_bind_uniform_set(list, _density_set, 0)
	var src := Vector2i(0, _levels[0].y >> 5)
	for i in range(2, _levels.size()):
		var dst := _levels[i]
		var params := PackedInt32Array([src.x, src.y, dst.x, dst.y]).to_byte_array()
		_rd.compute_list_set_push_constant(list, params, params.size())
		var groups := (dst.y + 7) >> 3
		_rd.compute_list_dispatch(list, groups, groups, 1)
		_rd.compute_list_add_barrier(list)
		src = dst
	_rd.compute_list_end()
	_rd.submit()
	_rd.sync()


func render_view(view: ViewState, viewport_size: Vector2) -> Texture2D:
	var start := Time.get_ticks_usec()
	var size := Vector2i(viewport_size.ceil())
	if _rd == null or size.x <= 0 or size.y <= 0 or view.zoom <= 0:
		return null
	if size != _size:
		_free_view()
		_pixels = _rd.storage_buffer_create(size.x * size.y * 4)
		if not _pixels.is_valid():
			return null
		_view_set = _bind(_view_shader, [_field, _counts, _pixels])
		if not _view_set.is_valid():
			_free_view()
			return null
		_size = size
	var lod := clampf(-log(view.zoom) / log(2.0), 0, _levels.size() - 1)
	var k := mini(floori(lod), _levels.size() - 2)
	var fine := _levels[k]
	var coarse := _levels[k + 1]
	var params := PackedInt32Array([size.x, size.y, _levels[0].y, 1 << k,
		fine.x, fine.y, coarse.x, coarse.y]).to_byte_array()
	params.append_array(PackedFloat32Array([view.pan.x, view.pan.y, view.zoom, lod - k]).to_byte_array())
	var list := _rd.compute_list_begin()
	_rd.compute_list_bind_compute_pipeline(list, _view_pipeline)
	_rd.compute_list_bind_uniform_set(list, _view_set, 0)
	_rd.compute_list_set_push_constant(list, params, params.size())
	_rd.compute_list_dispatch(list, (size.x + 7) >> 3, (size.y + 7) >> 3, 1)
	_rd.compute_list_end()
	_rd.submit()
	_rd.sync()
	# Local device RIDs cannot be drawn by the main canvas. Transfer only
	# the viewport RGBA pixels, reusing its CanvasItem texture across pans.
	var image := Image.create_from_data(size.x, size.y, false, Image.FORMAT_RGBA8, _rd.buffer_get_data(_pixels))
	if _texture == null:
		_texture = ImageTexture.create_from_image(image)
	else:
		_texture.update(image)
	_last_ms = (Time.get_ticks_usec() - start) / 1e3
	return _texture


func get_last_render_ms() -> float:
	return _last_ms


func _track(rid: RID) -> RID:
	if rid.is_valid():
		_resources.append(rid)
	return rid


func _compile(path: String) -> RID:
	var source := RDShaderSource.new()
	source.source_compute = FileAccess.get_file_as_string(path).trim_prefix("#[compute]")
	var spirv := _rd.shader_compile_spirv_from_source(source)
	if not spirv.compile_error_compute.is_empty():
		push_error(spirv.compile_error_compute)
		return RID()
	return _track(_rd.shader_create_from_spirv(spirv))


func _bind(shader: RID, buffers: Array[RID]) -> RID:
	var uniforms: Array[RDUniform] = []
	for buffer in buffers:
		var uniform := RDUniform.new()
		uniform.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER
		uniform.binding = uniforms.size()
		uniform.add_id(buffer)
		uniforms.append(uniform)
	return _rd.uniform_set_create(uniforms, shader, 0)


func _free_view() -> void:
	if _view_set.is_valid():
		_rd.free_rid(_view_set)
	if _pixels.is_valid():
		_rd.free_rid(_pixels)
	_view_set = RID()
	_pixels = RID()
	_texture = null
	_size = Vector2i.ZERO


func _release() -> void:
	_meta.clear()
	if _rd == null:
		return
	_free_view()
	_destroy(_rd, _resources)
	_rd = null


static func _destroy(device: RenderingDevice, resources: Array[RID]) -> void:
	while not resources.is_empty():
		device.free_rid(resources.pop_back())
	device.free()


func _notification(what: int) -> void:
	# At refcount zero Godot can no longer call methods on self.
	if what == NOTIFICATION_PREDELETE and _rd != null:
		if _pixels.is_valid():
			_resources.append(_pixels)
		if _view_set.is_valid():
			_resources.append(_view_set)
		_destroy(_rd, _resources)
