class_name VoxelSectionStore
extends RefCounted

## Sparse 3D section storage for the voxel world.
##
## A chunk column (one `Vector2i` key) owns a sparse map of 16x16x16 vertical
## sections keyed by their section-Y. A one-storey floor costs one section per
## column; a ten-storey building costs ten; empty sections cost nothing. That is
## the whole point: cost follows content volume, not the height of the build
## range.
##
## Each section picks one of two encodings automatically:
##
##   SPARSE - sorted parallel arrays, 8 bytes per solid cell. Best below ~64 cells.
##   DENSE  - palette + bit-packed indices (1/2/4/8 bits). A full 16x16 layer at
##            one bit is 512 bytes, so floors and walls stay around 2 bytes/cell.
##
## This is the runtime cell index and the on-disk format. It is deliberately
## independent of Godot's GridMap: GridMap can keep acting as the physics mirror
## today and be dropped later without changing the file format.
##
## Determinism: sections are encoded in first-seen palette order and sections are
## written sorted by section-Y, so the same edit sequence always produces the same
## bytes. Decoding does not depend on palette order.

const SIZE: int = 16
const VOLUME: int = 4096
const MAGIC: int = 0x56584C31  # "VXL1"
const FORMAT_VERSION: int = 1
const INVALID: int = -1
const NO_HEIGHT: int = 2147483647

const ORIENT_MASK: int = 0xFF
const ITEM_SHIFT: int = 8
const ITEM_MASK: int = 0xFFFF
const COLOR_SHIFT: int = 24
const COLOR_MASK: int = 0x7F  # 0 = uncolored, 1..127 = palette index + 1


static func pack_cell(item: int, orientation: int = 0, color_index: int = -1) -> int:
	var color_code: int = 0 if color_index < 0 else clampi(color_index + 1, 1, COLOR_MASK)
	return (
		(color_code << COLOR_SHIFT)
		| ((item & ITEM_MASK) << ITEM_SHIFT)
		| (orientation & ORIENT_MASK)
	)


static func unpack_item(value: int) -> int:
	return INVALID if value < 0 else ((value >> ITEM_SHIFT) & ITEM_MASK)


static func unpack_orientation(value: int) -> int:
	return 0 if value < 0 else (value & ORIENT_MASK)


static func unpack_color_code(value: int) -> int:
	return 0 if value < 0 else ((value >> COLOR_SHIFT) & COLOR_MASK)


static func unpack_color_index(value: int) -> int:
	var code: int = unpack_color_code(value)
	return -1 if code <= 0 else (code - 1)


## One 16x16x16 cuboid. Modes are private to the store; use the store API.
class Section:
	const MODE_EMPTY: int = 0
	const MODE_SPARSE: int = 1
	const MODE_DENSE: int = 2
	const MODE_UNIFORM: int = 3

	# Sparse -> dense at 96 cells, dense -> sparse at 32. The gap is hysteresis:
	# an edit that crosses one boundary does not immediately cross back.
	const SPARSE_TO_DENSE: int = 96
	const DENSE_TO_SPARSE: int = 32

	var mode: int = MODE_EMPTY
	var count: int = 0
	var bits: int = 1
	var uniform_cell: int = INVALID
	# Set when the section has more distinct values than 8 bits can index.
	# Sparse stays authoritative from then on; prevents convert-loop recursion.
	var dense_disabled: bool = false

	# Dense: palette[0] is the air sentinel.
	var palette: PackedInt32Array = PackedInt32Array()
	var palette_lookup: Dictionary = {}
	var indices: PackedByteArray = PackedByteArray()

	# Sparse: parallel sorted arrays. Values are (item << 8) | orientation.
	var sparse_indices: PackedInt32Array = PackedInt32Array()
	var sparse_values: PackedInt32Array = PackedInt32Array()

	func is_empty() -> bool:
		return mode == MODE_EMPTY or count == 0

	func is_uniform_solid() -> bool:
		return mode == MODE_UNIFORM or (mode == MODE_DENSE and count == VOLUME and palette.size() == 2)

	func uniform_value() -> int:
		if mode == MODE_UNIFORM:
			return uniform_cell
		if mode == MODE_DENSE and count == VOLUME and palette.size() == 2:
			return palette[1]
		return -1

	func uniform_item() -> int:
		var v: int = uniform_value()
		if v < 0:
			return -1
		return (v >> ITEM_SHIFT) & ITEM_MASK

	## Creates an independent copy safe to read from a worker thread.
	func clone_immutable() -> Section:
		var copy := Section.new()
		copy.mode = mode
		copy.count = count
		copy.bits = bits
		copy.uniform_cell = uniform_cell
		copy.dense_disabled = dense_disabled
		if mode == MODE_DENSE:
			copy.palette = palette.duplicate()
			copy.indices = indices.duplicate()
		elif mode == MODE_SPARSE:
			copy.sparse_indices = sparse_indices.duplicate()
			copy.sparse_values = sparse_values.duplicate()
		return copy

	## Collects distinct non-air packed values into `out_seen` (int -> true).
	## O(palette.size()) for dense sections instead of scanning all 4096 cells.
	func collect_distinct_values(out_seen: Dictionary) -> void:
		if mode == MODE_UNIFORM:
			if uniform_cell >= 0:
				out_seen[uniform_cell] = true
		elif mode == MODE_DENSE:
			for i in range(1, palette.size()):
				var val: int = palette[i]
				if val >= 0:
					out_seen[val] = true
		elif mode == MODE_SPARSE:
			for i in sparse_values.size():
				var val: int = sparse_values[i]
				if val >= 0:
					out_seen[val] = true

	func fill_uniform(value: int) -> void:
		if value < 0:
			_reset()
			return
		mode = MODE_UNIFORM
		count = VOLUME
		bits = 0
		uniform_cell = value
		dense_disabled = false
		palette = PackedInt32Array()
		palette_lookup.clear()
		indices = PackedByteArray()
		sparse_indices = PackedInt32Array()
		sparse_values = PackedInt32Array()

	func _materialize_uniform_to_dense() -> void:
		if mode != MODE_UNIFORM:
			return
		var val: int = uniform_cell
		mode = MODE_DENSE
		count = VOLUME
		bits = 1
		uniform_cell = INVALID
		dense_disabled = false
		palette = PackedInt32Array([-1, val])
		palette_lookup = {-1: 0, val: 1}
		indices = PackedByteArray()
		indices.resize(VOLUME >> 3)
		indices.fill(0xFF)

	func _try_collapse_uniform() -> void:
		if mode == MODE_DENSE and count == VOLUME and palette.size() == 2:
			fill_uniform(palette[1])

	func fill_local_y_range(
		lx: int,
		lz: int,
		ly_from: int,
		ly_to: int,
		value: int
	) -> void:
		if ly_from > ly_to:
			return
		var base_xz: int = lx + lz * SIZE
		if value < 0:
			for ly in range(ly_from, ly_to + 1):
				remove_value(base_xz + (ly << 8))
			return
		if is_uniform_solid() and uniform_value() == value:
			return
		if mode == MODE_UNIFORM:
			_materialize_uniform_to_dense()
		var ly: int = ly_from
		if mode == MODE_EMPTY:
			if (ly_to - ly_from + 1) >= 4 and not dense_disabled:
				mode = MODE_DENSE
				count = 0
				bits = 1
				palette = PackedInt32Array([INVALID])
				palette_lookup = {INVALID: 0}
				indices.resize(512)
				indices.fill(0)
			else:
				_begin_sparse()
		if mode == MODE_SPARSE:
			while ly <= ly_to and mode == MODE_SPARSE:
				_sparse_set(base_xz + (ly << 8), value)
				ly += 1
			if ly > ly_to:
				return
		var palette_index: int = _find_or_add(value)
		if palette_index >= (1 << bits):
			if not _ensure_capacity(palette_index + 1):
				while ly <= ly_to:
					_sparse_set(base_xz + (ly << 8), value)
					ly += 1
				return
		while ly <= ly_to:
			var local: int = base_xz + (ly << 8)
			if _read_index(local) == 0:
				count += 1
			_write_index(local, palette_index)
			ly += 1
		_try_collapse_uniform()

	func get_value(local: int) -> int:
		match mode:
			MODE_UNIFORM:
				return uniform_cell
			MODE_SPARSE:
				var at: int = _sparse_find(local)
				if at >= 0:
					return sparse_values[at]
				return -1
			MODE_DENSE:
				var palette_index: int = _read_index(local)
				if palette_index == 0:
					return -1
				return palette[palette_index]
			_:
				return -1

	func set_value(local: int, value: int) -> void:
		if value < 0:
			remove_value(local)
			return

		match mode:
			MODE_EMPTY:
				_begin_sparse()
				_sparse_set(local, value)
			MODE_UNIFORM:
				if value == uniform_cell:
					return
				_materialize_uniform_to_dense()
				_dense_set(local, value)
			MODE_SPARSE:
				_sparse_set(local, value)
			MODE_DENSE:
				_dense_set(local, value)

	func remove_value(local: int) -> void:
		if mode == MODE_UNIFORM:
			_materialize_uniform_to_dense()
		match mode:
			MODE_SPARSE:
				var at: int = _sparse_find(local)
				if at < 0:
					return
				sparse_indices.remove_at(at)
				sparse_values.remove_at(at)
				count -= 1
				if count == 0:
					_reset()
			MODE_DENSE:
				if _read_index(local) == 0:
					return
				_write_index(local, 0)
				count -= 1
				if count == 0:
					_reset()
				elif count < DENSE_TO_SPARSE:
					_to_sparse()

	func append_cells(out: Array, base_x: int, base_y: int, base_z: int) -> void:
		if mode == MODE_UNIFORM:
			for ly in SIZE:
				var wy: int = base_y + ly
				for lz in SIZE:
					var wz: int = base_z + lz
					for lx in SIZE:
						out.append(Vector3i(base_x + lx, wy, wz))
		elif mode == MODE_SPARSE:
			for i in sparse_indices.size():
				var local: int = sparse_indices[i]
				out.append(Vector3i(
					base_x + (local & 15),
					base_y + (local >> 8),
					base_z + ((local >> 4) & 15)
				))
		elif mode == MODE_DENSE:
			for local in VOLUME:
				if _read_index(local) != 0:
					out.append(Vector3i(
						base_x + (local & 15),
						base_y + (local >> 8),
						base_z + ((local >> 4) & 15)
					))

	func append_entries(out: Array, base_x: int, base_y: int, base_z: int) -> void:
		if mode == MODE_UNIFORM:
			var item: int = (uniform_cell >> ITEM_SHIFT) & ITEM_MASK
			var ori: int = uniform_cell & ORIENT_MASK
			var col: int = ((uniform_cell >> COLOR_SHIFT) & COLOR_MASK) - 1
			for ly in SIZE:
				var wy: int = base_y + ly
				for lz in SIZE:
					var wz: int = base_z + lz
					for lx in SIZE:
						out.append({
							"position": Vector3i(base_x + lx, wy, wz),
							"item": item,
							"orientation": ori,
							"color": col,
						})
		elif mode == MODE_SPARSE:
			for i in sparse_indices.size():
				var local: int = sparse_indices[i]
				var value: int = sparse_values[i]
				out.append({
					"position": Vector3i(
						base_x + (local & 15),
						base_y + (local >> 8),
						base_z + ((local >> 4) & 15)
					),
					"item": (value >> ITEM_SHIFT) & ITEM_MASK,
					"orientation": value & ORIENT_MASK,
					"color": ((value >> COLOR_SHIFT) & COLOR_MASK) - 1,
				})
		elif mode == MODE_DENSE:
			for local in VOLUME:
				var palette_index: int = _read_index(local)
				if palette_index == 0:
					continue
				var value: int = palette[palette_index]
				out.append({
					"position": Vector3i(
						base_x + (local & 15),
						base_y + (local >> 8),
						base_z + ((local >> 4) & 15)
					),
					"item": (value >> ITEM_SHIFT) & ITEM_MASK,
					"orientation": value & ORIENT_MASK,
					"color": ((value >> COLOR_SHIFT) & COLOR_MASK) - 1,
				})

	## Appends cells and their item ids in one pass, avoiding a second
	## `get_cell_item()` lookup per cell. Used by the chunk mesher snapshot.
	func append_cells_and_items(
		out_cells: Array,
		out_items: Array,
		base_x: int,
		base_y: int,
		base_z: int
	) -> void:
		if mode == MODE_UNIFORM:
			var item: int = (uniform_cell >> ITEM_SHIFT) & ITEM_MASK
			for ly in SIZE:
				var wy: int = base_y + ly
				for lz in SIZE:
					var wz: int = base_z + lz
					for lx in SIZE:
						out_cells.append(Vector3i(base_x + lx, wy, wz))
						out_items.append(item)
		elif mode == MODE_SPARSE:
			for i in sparse_indices.size():
				var local: int = sparse_indices[i]
				out_cells.append(Vector3i(
					base_x + (local & 15),
					base_y + (local >> 8),
					base_z + ((local >> 4) & 15)
				))
				out_items.append((sparse_values[i] >> ITEM_SHIFT) & ITEM_MASK)
		elif mode == MODE_DENSE:
			for local in VOLUME:
				var palette_index: int = _read_index(local)
				if palette_index == 0:
					continue
				out_cells.append(Vector3i(
					base_x + (local & 15),
					base_y + (local >> 8),
					base_z + ((local >> 4) & 15)
				))
				out_items.append((palette[palette_index] >> ITEM_SHIFT) & ITEM_MASK)

	## Appends cells and their raw packed 32-bit values in one pass.
	func append_cells_and_values(
		out_cells: Array,
		out_values: Array,
		base_x: int,
		base_y: int,
		base_z: int
	) -> void:
		if mode == MODE_UNIFORM or (mode == MODE_DENSE and is_uniform_solid()):
			var uniform_val: int = uniform_value()
			for ly in SIZE:
				var wy: int = base_y + ly
				for lz in SIZE:
					var wz: int = base_z + lz
					for lx in SIZE:
						out_cells.append(Vector3i(base_x + lx, wy, wz))
						out_values.append(uniform_val)
			return
		if mode == MODE_SPARSE:
			for i in sparse_indices.size():
				var local: int = sparse_indices[i]
				out_cells.append(Vector3i(
					base_x + (local & 15),
					base_y + (local >> 8),
					base_z + ((local >> 4) & 15)
				))
				out_values.append(sparse_values[i])
		elif mode == MODE_DENSE:
			for local in VOLUME:
				var palette_index: int = _read_index(local)
				if palette_index == 0:
					continue
				out_cells.append(Vector3i(
					base_x + (local & 15),
					base_y + (local >> 8),
					base_z + ((local >> 4) & 15)
				))
				out_values.append(palette[palette_index])

	## Appends cells on one 16x16 face slice of this section.
	## When `axis_x` is true, `fixed_coord` is `lx` (0 or 15) and `out_other` is `lz`.
	## When `axis_x` is false, `fixed_coord` is `lz` (0 or 15) and `out_other` is `lx`.
	func append_border_strip(
		axis_x: bool,
		fixed_coord: int,
		out_y: Array,
		out_other: Array,
		out_values: Array,
		base_y: int
	) -> void:
		if mode == MODE_SPARSE:
			for i in sparse_indices.size():
				var local: int = sparse_indices[i]
				if axis_x:
					if (local & 15) != fixed_coord:
						continue
					out_y.append(base_y + (local >> 8))
					out_other.append((local >> 4) & 15)
					out_values.append(sparse_values[i])
				else:
					if ((local >> 4) & 15) != fixed_coord:
						continue
					out_y.append(base_y + (local >> 8))
					out_other.append(local & 15)
					out_values.append(sparse_values[i])
		elif mode == MODE_DENSE or mode == MODE_UNIFORM:
			var uniform: bool = is_uniform_solid()
			var uniform_val: int = uniform_value() if uniform else -1
			for ly in SIZE:
				var wy: int = base_y + ly
				var y_off: int = ly << 8
				if axis_x:
					var row_base: int = fixed_coord + y_off
					for lz in SIZE:
						var val: int = uniform_val
						if not uniform:
							var pidx: int = _read_index(row_base + (lz << 4))
							if pidx == 0:
								continue
							val = palette[pidx]
						out_y.append(wy)
						out_other.append(lz)
						out_values.append(val)
				else:
					var row_base: int = (fixed_coord << 4) + y_off
					for lx in SIZE:
						var val: int = uniform_val
						if not uniform:
							var pidx: int = _read_index(row_base + lx)
							if pidx == 0:
								continue
							val = palette[pidx]
						out_y.append(wy)
						out_other.append(lx)
						out_values.append(val)

	func get_min_local_y() -> int:
		if mode == MODE_UNIFORM:
			return 0
		var lowest: int = 16
		if mode == MODE_SPARSE:
			for local in sparse_indices:
				lowest = mini(lowest, local >> 8)
		elif mode == MODE_DENSE:
			for local in VOLUME:
				if _read_index(local) != 0:
					lowest = mini(lowest, local >> 8)
		return lowest

	func get_max_local_y() -> int:
		if mode == MODE_UNIFORM:
			return 15
		var highest: int = -1
		if mode == MODE_SPARSE:
			for local in sparse_indices:
				highest = maxi(highest, local >> 8)
		elif mode == MODE_DENSE:
			for local in VOLUME:
				if _read_index(local) != 0:
					highest = maxi(highest, local >> 8)
		return highest

	func fill_top_y(
		base_y: int,
		out_top_y: PackedInt32Array,
		empty_sentinel: int,
		non_solid_items: Dictionary,
		remaining: int
	) -> int:
		if mode == MODE_EMPTY or count == 0 or remaining <= 0:
			return remaining
		if mode == MODE_UNIFORM:
			var u_item: int = (uniform_cell >> ITEM_SHIFT) & ITEM_MASK
			if non_solid_items.has(u_item):
				return remaining
			var top_val: int = base_y + 15
			for col_idx in 256:
				if out_top_y[col_idx] == empty_sentinel:
					out_top_y[col_idx] = top_val
					remaining -= 1
					if remaining <= 0:
						return 0
			return remaining
		if mode == MODE_SPARSE:
			for i in range(sparse_indices.size() - 1, -1, -1):
				var local: int = sparse_indices[i]
				var col_idx: int = local & 0xFF
				if out_top_y[col_idx] != empty_sentinel:
					continue
				var item: int = (sparse_values[i] >> ITEM_SHIFT) & ITEM_MASK
				if non_solid_items.has(item):
					continue
				out_top_y[col_idx] = base_y + (local >> 8)
				remaining -= 1
				if remaining <= 0:
					return 0
			return remaining
		if mode == MODE_DENSE:
			var p_size: int = palette.size()
			var p_solid := PackedByteArray()
			p_solid.resize(p_size)
			p_solid[0] = 0
			for pi in range(1, p_size):
				var item: int = (palette[pi] >> ITEM_SHIFT) & ITEM_MASK
				p_solid[pi] = 0 if non_solid_items.has(item) else 1
			for ly in range(15, -1, -1):
				var layer_base: int = ly << 8
				var world_y: int = base_y + ly
				for col_idx in 256:
					if out_top_y[col_idx] != empty_sentinel:
						continue
					var pidx: int = _read_index(layer_base | col_idx)
					if pidx != 0 and p_solid[pidx] != 0:
						out_top_y[col_idx] = world_y
						remaining -= 1
						if remaining <= 0:
							return 0
			return remaining
		return remaining

	func memory_bytes() -> int:
		var total: int = 64  # object + dictionary entry estimate
		total += palette.size() * 4
		total += indices.size()
		total += sparse_indices.size() * 4
		total += sparse_values.size() * 4
		return total

	# ------------------------------------------------------------------
	# Sparse encoding
	# ------------------------------------------------------------------

	func _begin_sparse() -> void:
		mode = MODE_SPARSE
		count = 0
		dense_disabled = false
		sparse_indices = PackedInt32Array()
		sparse_values = PackedInt32Array()

	func _reset() -> void:
		mode = MODE_EMPTY
		count = 0
		uniform_cell = INVALID
		dense_disabled = false
		palette = PackedInt32Array()
		palette_lookup.clear()
		indices = PackedByteArray()
		sparse_indices = PackedInt32Array()
		sparse_values = PackedInt32Array()

	# Returns the index of `local`, or -(insertion_point + 1).
	func _sparse_find(local: int) -> int:
		var low: int = 0
		var high: int = sparse_indices.size() - 1

		while low <= high:
			var mid: int = (low + high) >> 1
			var value: int = sparse_indices[mid]

			if value == local:
				return mid
			if value < local:
				low = mid + 1
			else:
				high = mid - 1

		return -(low + 1)

	func _sparse_set(local: int, value: int) -> void:
		var at: int = _sparse_find(local)

		if at >= 0:
			sparse_values[at] = value
			return

		var insert_at: int = -(at + 1)
		sparse_indices.insert(insert_at, local)
		sparse_values.insert(insert_at, value)
		count += 1

		if count > SPARSE_TO_DENSE and not dense_disabled:
			_to_dense()

	# ------------------------------------------------------------------
	# Dense palette encoding
	# ------------------------------------------------------------------

	func _to_dense() -> void:
		if mode == MODE_DENSE:
			return

		# 8 bits index at most 256 palette entries. A section above that must
		# stay sparse forever, or the two encodings bounce off each other.
		var distinct: Dictionary = {}

		for value in sparse_values:
			distinct[value] = true

			if distinct.size() > 256:
				dense_disabled = true
				return

		dense_disabled = false
		palette = PackedInt32Array([-1])
		palette_lookup = {-1: 0}
		bits = 1
		indices = PackedByteArray()
		indices.resize(VOLUME >> 3)
		indices.fill(0)

		var old_indices: PackedInt32Array = sparse_indices
		var old_values: PackedInt32Array = sparse_values

		mode = MODE_DENSE
		count = 0

		for i in old_indices.size():
			_dense_set(old_indices[i], old_values[i])

		sparse_indices = PackedInt32Array()
		sparse_values = PackedInt32Array()

	func _to_sparse() -> void:
		if mode == MODE_SPARSE:
			return

		var new_indices: PackedInt32Array = PackedInt32Array()
		var new_values: PackedInt32Array = PackedInt32Array()

		for local in VOLUME:
			var palette_index: int = _read_index(local)
			if palette_index == 0:
				continue
			new_indices.append(local)
			new_values.append(palette[palette_index])

		sparse_indices = new_indices
		sparse_values = new_values
		count = new_indices.size()
		mode = MODE_SPARSE
		palette = PackedInt32Array()
		palette_lookup.clear()
		indices = PackedByteArray()

	func _read_index(local: int) -> int:
		match bits:
			1:
				return (indices[local >> 3] >> (local & 7)) & 0x1
			2:
				return (indices[local >> 2] >> ((local & 3) << 1)) & 0x3
			4:
				return (indices[local >> 1] >> ((local & 1) << 2)) & 0xF
			8:
				return indices[local]
			_:
				return 0

	func _write_index(local: int, value: int) -> void:
		match bits:
			1:
				var byte_index: int = local >> 3
				var shift: int = local & 7
				indices[byte_index] = (
					(indices[byte_index] & ~(1 << shift)) | ((value & 0x1) << shift)
				)
			2:
				var byte_index: int = local >> 2
				var shift: int = (local & 3) << 1
				indices[byte_index] = (
					(indices[byte_index] & ~(0x3 << shift)) | ((value & 0x3) << shift)
				)
			4:
				var byte_index: int = local >> 1
				var shift: int = (local & 1) << 2
				indices[byte_index] = (
					(indices[byte_index] & ~(0xF << shift)) | ((value & 0xF) << shift)
				)
			8:
				indices[local] = value & 0xFF

	func _find_or_add(value: int) -> int:
		if palette_lookup.has(value):
			return int(palette_lookup[value])

		var index: int = palette.size()
		palette.append(value)
		palette_lookup[value] = index
		return index

	# Grows the bit width, or converts to sparse when the palette is too large.
	# Returns false when the section became sparse, in which case the caller
	# writes through the sparse path instead.
	func _ensure_capacity(needed: int) -> bool:
		var required: int = bits

		while required < 8 and (1 << required) < needed:
			required <<= 1

		if (1 << required) < needed:
			dense_disabled = true
			_to_sparse()
			return false

		if required > bits:
			_reencode(required)

		return true

	func _reencode(new_bits: int) -> void:
		var old_indices: PackedByteArray = indices
		var old_bits: int = bits

		bits = new_bits
		indices = PackedByteArray()
		indices.resize((VOLUME * new_bits) >> 3)
		indices.fill(0)

		for local in VOLUME:
			var value: int
			match old_bits:
				1:
					value = (old_indices[local >> 3] >> (local & 7)) & 0x1
				2:
					value = (old_indices[local >> 2] >> ((local & 3) << 1)) & 0x3
				4:
					value = (old_indices[local >> 1] >> ((local & 1) << 2)) & 0xF
				8:
					value = old_indices[local]
				_:
					value = 0
			if value != 0:
				_write_index(local, value)

	func _dense_set(local: int, value: int) -> void:
		var was_air: bool = _read_index(local) == 0
		var palette_index: int = _find_or_add(value)

		if palette_index >= (1 << bits):
			if not _ensure_capacity(palette_index + 1):
				_sparse_set(local, value)
				return

		_write_index(local, palette_index)

		if was_air:
			count += 1
		_try_collapse_uniform()


## Column key from a world cell.
static func column_of(cell: Vector3i) -> Vector2i:
	return Vector2i(
		floori(float(cell.x) / float(SIZE)),
		floori(float(cell.z) / float(SIZE))
	)


## Section-Y from a world Y.
static func section_y(y: int) -> int:
	return floori(float(y) / float(SIZE))


## Local index inside a section: x + z * 16 + y * 256.
static func local_index(cell: Vector3i, column: Vector2i, sy: int) -> int:
	var local_x: int = cell.x - column.x * SIZE
	var local_z: int = cell.z - column.y * SIZE
	var local_y: int = cell.y - sy * SIZE
	return local_x + local_z * SIZE + local_y * SIZE * SIZE


var _columns: Dictionary = {}  # Vector2i -> {int section_y: Section}

# Last column/section touched by `set_cell`. Generated terrain writes several
# consecutive cells in the same column, so this avoids repeating the column
# dictionary lookup for every cell.
var _cache_valid: bool = false
var _cached_column: Vector2i = Vector2i.ZERO
var _cached_sy: int = 0
var _cached_sections: Dictionary = {}
var _cached_section: Section = null


func clear() -> void:
	_columns.clear()
	_cache_valid = false
	_cached_sections = {}
	_cached_section = null


func set_cell(
	cell: Vector3i,
	item: int,
	orientation: int = 0,
	color_index: int = -1
) -> void:
	if item < 0:
		remove_cell(cell)
		return

	var column: Vector2i = column_of(cell)
	var sy: int = section_y(cell.y)

	if not _cache_valid or column != _cached_column:
		_cached_sections = _columns.get(column, {})
		_cached_column = column
		_cached_sy = -2147483648
		_cached_section = null
		_cache_valid = true

	if sy != _cached_sy:
		_cached_section = _cached_sections.get(sy)

		if _cached_section == null:
			_cached_section = Section.new()
			_cached_sections[sy] = _cached_section
			_columns[column] = _cached_sections

		_cached_sy = sy

	_cached_section.set_value(
		local_index(cell, column, sy),
		pack_cell(item, orientation, color_index)
	)


## Fills a vertical slice `[y_from, y_to]` at local `(lx, lz)` inside `column`
## directly in the underlying sections without per-cell coordinate conversions.
func fill_column_range(
	column: Vector2i,
	lx: int,
	lz: int,
	y_from: int,
	y_to: int,
	item: int,
	orientation: int = 0,
	color_index: int = -1
) -> void:
	if y_from > y_to:
		return

	var packed: int = pack_cell(item, orientation, color_index)

	if not _cache_valid or column != _cached_column:
		_cached_sections = _columns.get(column, {})
		_cached_column = column
		_cached_sy = -2147483648
		_cached_section = null
		_cache_valid = true

	var sy_start: int = section_y(y_from)
	var sy_end: int = section_y(y_to)

	for sy in range(sy_start, sy_end + 1):
		var sec_base_y: int = sy * SIZE
		var ly_from: int = clampi(y_from - sec_base_y, 0, SIZE - 1)
		var ly_to: int = clampi(y_to - sec_base_y, 0, SIZE - 1)
		var section: Section = _cached_sections.get(sy)

		if section == null:
			if packed < 0:
				continue
			section = Section.new()
			_cached_sections[sy] = section
			_columns[column] = _cached_sections

		section.fill_local_y_range(lx, lz, ly_from, ly_to, packed)
		_cached_sy = sy
		_cached_section = section

		if packed < 0 and section.is_empty():
			_cached_sections.erase(sy)
			if _cached_sections.is_empty():
				_columns.erase(column)
			_cache_valid = false
			_cached_sy = -2147483648
			_cached_section = null


func fill_section_uniform(
	column: Vector2i,
	sy: int,
	item: int,
	orientation: int = 0,
	color_index: int = -1
) -> void:
	var packed: int = pack_cell(item, orientation, color_index)
	if not _cache_valid or column != _cached_column:
		_cached_sections = _columns.get(column, {})
		_cached_column = column
		_cached_sy = -2147483648
		_cached_section = null
		_cache_valid = true
	var section: Section = _cached_sections.get(sy)
	if section == null:
		if packed < 0:
			return
		section = Section.new()
		_cached_sections[sy] = section
		_columns[column] = _cached_sections
	section.fill_uniform(packed)
	_cached_sy = sy
	_cached_section = section


func set_dense_section_raw(
	column: Vector2i,
	sy: int,
	bits: int,
	count: int,
	palette: PackedInt32Array,
	indices: PackedByteArray
) -> void:
	if count <= 0:
		return
	var section := Section.new()
	section.mode = Section.MODE_DENSE
	section.bits = bits
	section.count = count
	section.dense_disabled = false
	section.palette = palette
	section.palette_lookup = {}
	for i in palette.size():
		section.palette_lookup[palette[i]] = i
	section.indices = indices
	section._try_collapse_uniform()
	if not _cache_valid or column != _cached_column:
		_cached_sections = _columns.get(column, {})
		_cached_column = column
		_cache_valid = true
	_cached_sections[sy] = section
	_columns[column] = _cached_sections
	_cached_sy = sy
	_cached_section = section


func remove_cell(cell: Vector3i) -> void:
	_cache_valid = false
	var column: Vector2i = column_of(cell)
	var sections: Dictionary = _columns.get(column, {})
	var sy: int = section_y(cell.y)
	var section: Section = sections.get(sy)

	if section == null:
		return

	section.remove_value(local_index(cell, column, sy))

	if section.is_empty():
		sections.erase(sy)
		if sections.is_empty():
			_columns.erase(column)


func get_value(cell: Vector3i) -> int:
	var column: Vector2i = column_of(cell)
	var sections: Dictionary = _columns.get(column, {})
	var sy: int = section_y(cell.y)
	var section: Section = sections.get(sy)

	if section == null:
		return -1

	return section.get_value(local_index(cell, column, sy))


func get_cell_item(cell: Vector3i) -> int:
	return unpack_item(get_value(cell))


func get_cell_orientation(cell: Vector3i) -> int:
	return unpack_orientation(get_value(cell))


func get_cell_color_code(cell: Vector3i) -> int:
	return unpack_color_code(get_value(cell))


func get_cell_color(cell: Vector3i) -> int:
	return unpack_color_index(get_value(cell))


func has_cell(cell: Vector3i) -> bool:
	return get_value(cell) >= 0


func has_column(column: Vector2i) -> bool:
	return _columns.has(column)


func get_column_chunks() -> Array[Vector2i]:
	var result: Array[Vector2i] = []

	for column: Vector2i in _columns:
		result.append(column)

	return result


func get_column_section_count(column: Vector2i) -> int:
	var sections: Dictionary = _columns.get(column, {})
	return sections.size()


func get_column_cell_count(column: Vector2i) -> int:
	var total: int = 0
	var sections: Dictionary = _columns.get(column, {})

	for sy: int in sections:
		total += (sections[sy] as Section).count

	return total


func get_column_cell_list(column: Vector2i) -> Array[Vector3i]:
	var result: Array[Vector3i] = []
	var sections: Dictionary = _columns.get(column, {})
	var base_x: int = column.x * SIZE
	var base_z: int = column.y * SIZE

	for sy: int in sections:
		(sections[sy] as Section).append_cells(
			result,
			base_x,
			sy * SIZE,
			base_z
		)

	return result


## Cells and item ids in one pass. `out_items` is parallel to `out_cells`.
func get_column_cells_and_items(
	column: Vector2i,
	out_cells: Array,
	out_items: Array
) -> void:
	var sections: Dictionary = _columns.get(column, {})
	var base_x: int = column.x * SIZE
	var base_z: int = column.y * SIZE

	for sy: int in sections:
		(sections[sy] as Section).append_cells_and_items(
			out_cells,
			out_items,
			base_x,
			sy * SIZE,
			base_z
		)


func get_column_section_ys(column: Vector2i) -> PackedInt32Array:
	var result := PackedInt32Array()
	var sections: Dictionary = _columns.get(column, {})
	for sy: int in sections:
		result.append(sy)
	result.sort()
	return result


func get_section_uniform_item(column: Vector2i, sy: int) -> int:
	var sections: Dictionary = _columns.get(column, {})
	var section: Section = sections.get(sy)
	if section == null:
		return -1
	return section.uniform_item()


func get_section_uniform_value(column: Vector2i, sy: int) -> int:
	var sections: Dictionary = _columns.get(column, {})
	var section: Section = sections.get(sy)
	if section == null:
		return -1
	return section.uniform_value()


func get_section_cells_and_values(
	column: Vector2i,
	sy: int,
	out_cells: Array,
	out_values: Array
) -> void:
	var sections: Dictionary = _columns.get(column, {})
	var section: Section = sections.get(sy)
	if section == null:
		return
	section.append_cells_and_values(
		out_cells,
		out_values,
		column.x * SIZE,
		sy * SIZE,
		column.y * SIZE
	)


func get_column_cells_and_values(
	column: Vector2i,
	out_cells: Array,
	out_values: Array
) -> void:
	var sections: Dictionary = _columns.get(column, {})
	var base_x: int = column.x * SIZE
	var base_z: int = column.y * SIZE

	for sy: int in sections:
		(sections[sy] as Section).append_cells_and_values(
			out_cells,
			out_values,
			base_x,
			sy * SIZE,
			base_z
		)


func get_column_border_strip(
	column: Vector2i,
	axis_x: bool,
	fixed_coord: int,
	out_y: Array,
	out_other: Array,
	out_values: Array
) -> void:
	var sections: Dictionary = _columns.get(column, {})
	for sy: int in sections:
		(sections[sy] as Section).append_border_strip(
			axis_x,
			fixed_coord,
			out_y,
			out_other,
			out_values,
			sy * SIZE
		)


## Returns an immutable clone of `{sy: Section}` for safe worker-thread reading.
func clone_column_sections(column: Vector2i) -> Dictionary:
	var sections: Dictionary = _columns.get(column, {})
	if sections.is_empty():
		return {}
	var result: Dictionary = {}
	for sy: int in sections:
		result[sy] = (sections[sy] as Section).clone_immutable()
	return result


## Clones one section for safe worker-thread reading, or null if absent.
func clone_section(column: Vector2i, sy: int) -> Section:
	var sections: Dictionary = _columns.get(column, {})
	var section: Section = sections.get(sy)
	if section == null:
		return null
	return section.clone_immutable()


## Collects distinct non-air packed values in `column` into `out_seen`.
func collect_column_distinct_values(column: Vector2i, out_seen: Dictionary) -> void:
	var sections: Dictionary = _columns.get(column, {})
	for sy: int in sections:
		(sections[sy] as Section).collect_distinct_values(out_seen)


## Transfers ownership of `{sy: Section}` out of a temporary store.
func extract_column_sections(column: Vector2i) -> Dictionary:
	var sections: Dictionary = _columns.get(column, {})
	if sections.is_empty():
		return {}
	_cache_valid = false
	_columns.erase(column)
	return sections


## Replaces a column's section dictionary directly in O(1).
func set_column_sections(column: Vector2i, sections: Dictionary) -> void:
	_cache_valid = false
	if sections.is_empty():
		_columns.erase(column)
	else:
		_columns[column] = sections


## Strips cells whose item id is not in `valid_item_set` or whose y is outside
## `[min_y, max_y]`. Used by worker-thread chunk preparation before O(1) swap.
static func filter_sections_in_place(
	sections: Dictionary,
	valid_item_set: Dictionary,
	min_y: int,
	max_y: int
) -> int:
	var skipped: int = 0
	for sy: int in sections.keys():
		var section: Section = sections[sy]
		var base_y: int = sy * SIZE
		var fully_inside_y: bool = base_y >= min_y and base_y + SIZE - 1 <= max_y
		if section.mode == Section.MODE_UNIFORM:
			var item: int = unpack_item(section.uniform_cell)
			if fully_inside_y and valid_item_set.has(item):
				continue
			if not valid_item_set.has(item):
				sections.erase(sy)
				skipped += section.count
				continue
			section._materialize_uniform_to_dense()
		if section.mode == Section.MODE_DENSE:
			var all_valid: bool = fully_inside_y
			if all_valid:
				for i in range(1, section.palette.size()):
					var item: int = unpack_item(section.palette[i])
					if not valid_item_set.has(item):
						all_valid = false
						break
			if all_valid:
				continue
			var to_remove_dense: PackedInt32Array = PackedInt32Array()
			for local in VOLUME:
				var pidx: int = section._read_index(local)
				if pidx == 0:
					continue
				var wy: int = base_y + (local >> 8)
				var item: int = unpack_item(section.palette[pidx])
				if wy < min_y or wy > max_y or not valid_item_set.has(item):
					to_remove_dense.append(local)
			for local in to_remove_dense:
				section.remove_value(local)
				skipped += 1
		elif section.mode == Section.MODE_SPARSE:
			var to_remove: PackedInt32Array = PackedInt32Array()
			for i in section.sparse_indices.size():
				var local: int = section.sparse_indices[i]
				var wy: int = base_y + (local >> 8)
				var item: int = unpack_item(section.sparse_values[i])
				if wy < min_y or wy > max_y or not valid_item_set.has(item):
					to_remove.append(local)
			for local in to_remove:
				section.remove_value(local)
				skipped += 1
		if section.is_empty():
			sections.erase(sy)
	return skipped


## Cell entries with item and orientation. Used by chunk loading and tooling.
func get_column_entries(column: Vector2i) -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	var sections: Dictionary = _columns.get(column, {})
	var base_x: int = column.x * SIZE
	var base_z: int = column.y * SIZE

	for sy: int in sections:
		(sections[sy] as Section).append_entries(
			result,
			base_x,
			sy * SIZE,
			base_z
		)

	return result


func get_column_min_y(column: Vector2i) -> int:
	var sections: Dictionary = _columns.get(column, {})
	var lowest: int = NO_HEIGHT

	for sy: int in sections:
		lowest = mini(
			lowest,
			sy * SIZE + (sections[sy] as Section).get_min_local_y()
		)

	return lowest


func get_column_max_y(column: Vector2i) -> int:
	var sections: Dictionary = _columns.get(column, {})
	var highest: int = -NO_HEIGHT - 1

	for sy: int in sections:
		highest = maxi(
			highest,
			sy * SIZE + (sections[sy] as Section).get_max_local_y()
		)

	return highest


func fill_column_top_y(
	column: Vector2i,
	out_top_y: PackedInt32Array,
	empty_sentinel: int,
	non_solid_items: Dictionary
) -> void:
	out_top_y.fill(empty_sentinel)
	var sections: Dictionary = _columns.get(column, {})
	if sections.is_empty():
		return
	var sys: Array = sections.keys()
	sys.sort()
	var remaining: int = 256
	for i in range(sys.size() - 1, -1, -1):
		var sy: int = int(sys[i])
		var sec := sections[sy] as Section
		remaining = sec.fill_top_y(
			sy * SIZE,
			out_top_y,
			empty_sentinel,
			non_solid_items,
			remaining
		)
		if remaining <= 0:
			return


func clear_column(column: Vector2i) -> void:
	_cache_valid = false
	_columns.erase(column)


func cell_count() -> int:
	var total: int = 0

	for column: Vector2i in _columns:
		total += get_column_cell_count(column)

	return total


func section_count() -> int:
	var total: int = 0

	for column: Vector2i in _columns:
		total += (_columns[column] as Dictionary).size()

	return total


## Conservative in-memory estimate. Includes per-dictionary overhead so sparse
## sections are not flattered.
func memory_bytes() -> int:
	var total: int = 64

	for column: Vector2i in _columns:
		var sections: Dictionary = _columns[column]
		total += 96

		for sy: int in sections:
			total += 96
			total += (sections[sy] as Section).memory_bytes()

	return total


# ---------------------------------------------------------------------------
# Column serialization
# ---------------------------------------------------------------------------

## Encodes every non-empty section in a column. Sections are sorted by
## section-Y so the bytes are deterministic for a given edit sequence.
static func _write_u8(out: PackedByteArray, value: int) -> void:
	out.append(value & 0xFF)


static func _write_u16(out: PackedByteArray, value: int) -> void:
	out.append(value & 0xFF)
	out.append((value >> 8) & 0xFF)


static func _write_s16(out: PackedByteArray, value: int) -> void:
	_write_u16(out, value & 0xFFFF)


static func _write_u32(out: PackedByteArray, value: int) -> void:
	_write_u16(out, value & 0xFFFF)
	_write_u16(out, (value >> 16) & 0xFFFF)


func serialize_column(column: Vector2i) -> PackedByteArray:
	var out := PackedByteArray()
	_write_u32(out, MAGIC)
	_write_u8(out, FORMAT_VERSION)

	var sections: Dictionary = _columns.get(column, {})
	var section_ys: Array = sections.keys()
	section_ys.sort()

	_write_u16(out, section_ys.size())

	for sy: int in section_ys:
		var section: Section = sections[sy]
		_write_s16(out, sy)
		_write_u8(out, section.mode)
		_write_u8(out, section.bits)

		if section.mode == Section.MODE_UNIFORM:
			_write_u16(out, 1)
			_write_u32(out, section.uniform_cell)
			_write_u32(out, section.count)
			continue

		_write_u16(out, section.palette.size())

		for value in section.palette:
			_write_u32(out, value)

		_write_u32(out, section.count)

		if section.mode == Section.MODE_DENSE:
			out.append_array(section.indices)
		elif section.mode == Section.MODE_SPARSE:
			_write_u32(out, section.sparse_indices.size())

			for local in section.sparse_indices:
				_write_u16(out, local)

			for value in section.sparse_values:
				_write_u32(out, value)

	return out


func serialize_column_compressed(column: Vector2i) -> PackedByteArray:
	return compress_blob(serialize_column(column))


## Little-endian reader with bounds checks. Corrupt blobs return short reads
## rather than crashing the game.
class Cursor:
	var data: PackedByteArray
	var offset: int = 0

	func remaining() -> int:
		return data.size() - offset

	func u8() -> int:
		var value: int = data[offset]
		offset += 1
		return value

	func u16() -> int:
		var value: int = data[offset] | (data[offset + 1] << 8)
		offset += 2
		return value

	func s16() -> int:
		var value: int = u16()
		return value - 65536 if value >= 32768 else value

	func u32() -> int:
		var value: int = (
			data[offset]
			| (data[offset + 1] << 8)
			| (data[offset + 2] << 16)
			| (data[offset + 3] << 24)
		)
		offset += 4
		return value

	func take(count: int) -> PackedByteArray:
		var value: PackedByteArray = data.slice(offset, offset + count)
		offset += count
		return value


func import_column_compressed(
	column: Vector2i,
	data: PackedByteArray,
	valid_items: PackedInt32Array,
	min_y: int,
	max_y: int
) -> bool:
	return import_column(
		column,
		decompress_blob(data),
		valid_items,
		min_y,
		max_y
	)


## Imports a serialized column directly into packed sections. Returns false
## without changing the store when a section is malformed, contains an item not
## in `valid_items`, or lies outside [min_y, max_y]; callers then fall back to
## the per-cell decoder.
func import_column(
	column: Vector2i,
	blob: PackedByteArray,
	valid_items: PackedInt32Array,
	min_y: int,
	max_y: int
) -> bool:
	_cache_valid = false

	if blob.size() < 7:
		return false

	var cursor := Cursor.new()
	cursor.data = blob

	if cursor.u32() != MAGIC or cursor.u8() != FORMAT_VERSION:
		return false

	var section_total: int = cursor.u16()
	var sections: Dictionary = {}

	for _index in section_total:
		if cursor.remaining() < 9:
			return false

		var sy: int = cursor.s16()
		var mode: int = cursor.u8()
		var bits: int = cursor.u8()
		var palette_size: int = cursor.u16()

		# Sparse sections carry their values inline and serialize palette_size 0;
		# dense sections always have at least the air sentinel.
		if palette_size < 0 or cursor.remaining() < palette_size * 4 + 4:
			return false

		if mode == Section.MODE_DENSE and palette_size < 1:
			return false
		if mode == Section.MODE_UNIFORM and palette_size != 1:
			return false

		if mode != Section.MODE_SPARSE and mode != Section.MODE_DENSE and mode != Section.MODE_UNIFORM:
			return false

		if sy * SIZE + SIZE - 1 < min_y or sy * SIZE > max_y:
			return false

		var palette: PackedInt32Array = PackedInt32Array()
		palette.resize(palette_size)

		for i in palette_size:
			var raw: int = cursor.u32()
			# Dense palettes reserve index 0 for air and serialize it as -1.
			# `u32()` reads that as 0xFFFFFFFF; keep it as the signed sentinel
			# instead of validating it as an item id.
			if raw == 4294967295:
				palette[i] = -1
				continue

			palette[i] = raw
			var item: int = unpack_item(raw)

			if not valid_items.has(item):
				return false

		var count: int = cursor.u32()
		var section := Section.new()

		if mode == Section.MODE_UNIFORM:
			if palette[0] < 0 or count != VOLUME:
				return false
			section.fill_uniform(palette[0])
		elif mode == Section.MODE_DENSE:
			if bits != 1 and bits != 2 and bits != 4 and bits != 8:
				return false

			var byte_count: int = (VOLUME * bits) >> 3

			if cursor.remaining() < byte_count:
				return false

			section.mode = Section.MODE_DENSE
			section.bits = bits
			section.palette = palette
			section.palette_lookup = {}

			for i in palette_size:
				section.palette_lookup[palette[i]] = i

			section.indices = cursor.take(byte_count)
			section.count = count
			section._try_collapse_uniform()
		elif mode == Section.MODE_SPARSE:
			if cursor.remaining() < 4:
				return false

			var sparse_count: int = cursor.u32()

			if sparse_count > VOLUME or cursor.remaining() < sparse_count * 6:
				return false

			var indices: PackedInt32Array = PackedInt32Array()
			indices.resize(sparse_count)

			for i in sparse_count:
				indices[i] = cursor.u16()

			var values: PackedInt32Array = PackedInt32Array()
			values.resize(sparse_count)

			for i in sparse_count:
				values[i] = cursor.u32()

				if not valid_items.has(unpack_item(values[i])):
					return false

			section.mode = Section.MODE_SPARSE
			section.sparse_indices = indices
			section.sparse_values = values
			section.count = sparse_count
		else:
			return false

		if section.count <= 0:
			continue

		sections[sy] = section

	if sections.is_empty():
		_columns.erase(column)
	else:
		_columns[column] = sections

	return true


## Decodes a column blob into cell entries. Returns an empty array on a
## malformed or unsupported blob.
static func decode_column(
	column: Vector2i,
	blob: PackedByteArray
) -> Array[Dictionary]:
	var result: Array[Dictionary] = []

	# header + section count
	if blob.size() < 7:
		return result

	var cursor := Cursor.new()
	cursor.data = blob

	if cursor.u32() != MAGIC:
		push_error("VoxelSectionStore: bad column magic for %s." % column)
		return result

	if cursor.u8() != FORMAT_VERSION:
		push_error("VoxelSectionStore: unsupported column format for %s." % column)
		return result

	var section_total: int = cursor.u16()
	var base_x: int = column.x * SIZE
	var base_z: int = column.y * SIZE

	for _index in section_total:
		# sy + mode + bits + palette size + count
		if cursor.remaining() < 9:
			return result

		var sy: int = cursor.s16()
		var mode: int = cursor.u8()
		var bits: int = cursor.u8()
		var palette_size: int = cursor.u16()

		if cursor.remaining() < palette_size * 4 + 4:
			return result

		var palette: PackedInt32Array = PackedInt32Array()
		palette.resize(palette_size)

		for i in palette_size:
			palette[i] = cursor.u32()

		var _count: int = cursor.u32()
		var base_y: int = sy * SIZE

		if mode == Section.MODE_UNIFORM:
			if palette.size() < 1:
				return result
			var value: int = palette[0]
			var item: int = unpack_item(value)
			var ori: int = unpack_orientation(value)
			var col: int = unpack_color_index(value)
			for ly in SIZE:
				var wy: int = base_y + ly
				for lz in SIZE:
					var wz: int = base_z + lz
					for lx in SIZE:
						result.append({
							"position": Vector3i(base_x + lx, wy, wz),
							"item": item,
							"orientation": ori,
							"color": col,
						})
		elif mode == Section.MODE_DENSE:
			if bits != 1 and bits != 2 and bits != 4 and bits != 8:
				return result

			var byte_count: int = (VOLUME * bits) >> 3

			if cursor.remaining() < byte_count:
				return result

			var data: PackedByteArray = cursor.take(byte_count)

			for local in VOLUME:
				var palette_index: int = _read_dense_index(data, bits, local)

				if palette_index == 0 or palette_index >= palette.size():
					continue

				var value: int = palette[palette_index]
				result.append({
					"position": Vector3i(
						base_x + (local & 15),
						base_y + (local >> 8),
						base_z + ((local >> 4) & 15)
					),
					"item": unpack_item(value),
					"orientation": unpack_orientation(value),
					"color": unpack_color_index(value),
				})
		elif mode == Section.MODE_SPARSE:
			if cursor.remaining() < 4:
				return result

			var sparse_count: int = cursor.u32()

			if sparse_count > VOLUME:
				return result

			if cursor.remaining() < sparse_count * 6:
				return result

			var locals: PackedInt32Array = PackedInt32Array()
			locals.resize(sparse_count)

			for i in sparse_count:
				locals[i] = cursor.u16()

			for i in sparse_count:
				var value: int = cursor.u32()
				var local: int = locals[i]
				result.append({
					"position": Vector3i(
						base_x + (local & 15),
						base_y + (local >> 8),
						base_z + ((local >> 4) & 15)
					),
					"item": unpack_item(value),
					"orientation": unpack_orientation(value),
					"color": unpack_color_index(value),
				})

	return result


static func decode_column_compressed(
	column: Vector2i,
	data: PackedByteArray
) -> Array[Dictionary]:
	return decode_column(column, decompress_blob(data))


static func _read_dense_index(
	data: PackedByteArray,
	bits: int,
	local: int
) -> int:
	match bits:
		1:
			return (data[local >> 3] >> (local & 7)) & 0x1
		2:
			return (data[local >> 2] >> ((local & 3) << 1)) & 0x3
		4:
			return (data[local >> 1] >> ((local & 1) << 2)) & 0xF
		8:
			return data[local]
		_:
			return 0


## Prefixes the uncompressed size so `decompress_dynamic` does not need a guess.
static func compress_blob(blob: PackedByteArray) -> PackedByteArray:
	var head := PackedByteArray()
	head.resize(4)
	head.encode_u32(0, blob.size())

	if blob.is_empty():
		return head

	return head + blob.compress(FileAccess.COMPRESSION_ZSTD)


static func decompress_blob(data: PackedByteArray) -> PackedByteArray:
	if data.size() < 4:
		return PackedByteArray()

	var size: int = data.decode_u32(0)

	if size == 0 or size > 64 * 1024 * 1024:
		return PackedByteArray()

	return data.slice(4).decompress(size, FileAccess.COMPRESSION_ZSTD)


## Returns every occupied cell across all columns in the store.
func get_all_cells() -> Array[Vector3i]:
	var result: Array[Vector3i] = []
	for column: Vector2i in get_column_chunks():
		result.append_array(get_column_cell_list(column))
	return result


## Populates the store from a legacy `{Vector3i: {"item", "orientation", "color"}}`
## dictionary, clearing any previous contents.
func from_cell_dict(data: Dictionary) -> void:
	clear()
	for cell_value: Variant in data:
		var cell: Vector3i = cell_value
		var entry: Dictionary = data[cell]
		var item: int = int(entry.get("item", INVALID))
		if item < 0:
			continue
		set_cell(
			cell,
			item,
			int(entry.get("orientation", 0)),
			int(entry.get("color", -1))
		)


## Exports all occupied cells as `{Vector3i: {"item", "orientation", "color"}}`.
func to_cell_dict() -> Dictionary:
	var result: Dictionary = {}
	for column: Vector2i in get_column_chunks():
		for entry: Dictionary in get_column_entries(column):
			var pos: Vector3i = entry["position"]
			result[pos] = {
				"item": int(entry["item"]),
				"orientation": int(entry["orientation"]),
				"color": int(entry.get("color", -1)),
			}
	return result


## JSON-safe section-based snapshot: one ZSTD-compressed VXL1 blob per column.
func serialize_store() -> Array:
	var out: Array = []
	var columns: Array[Vector2i] = get_column_chunks()
	columns.sort_custom(func(a: Vector2i, b: Vector2i) -> bool:
		return a.x < b.x if a.x != b.x else a.y < b.y
	)
	for column: Vector2i in columns:
		var blob: PackedByteArray = serialize_column_compressed(column)
		if blob.is_empty():
			continue
		out.append({
			"col": [column.x, column.y],
			"blob": Marshalls.raw_to_base64(blob),
		})
	return out


## Imports a snapshot produced by `serialize_store()`, replacing current contents.
func import_store(entries: Array) -> int:
	clear()
	var total: int = 0
	for entry_value: Variant in entries:
		if not entry_value is Dictionary:
			continue
		var entry: Dictionary = entry_value
		var col_raw: Variant = entry.get("col", [])
		var blob_b64: String = String(entry.get("blob", ""))
		if not (col_raw is Array) or (col_raw as Array).size() < 2 or blob_b64.is_empty():
			continue
		var col_arr: Array = col_raw
		var column := Vector2i(int(col_arr[0]), int(col_arr[1]))
		var blob: PackedByteArray = Marshalls.base64_to_raw(blob_b64)
		if blob.is_empty():
			continue
		var decoded: Array[Dictionary] = decode_column_compressed(column, blob)
		for row: Dictionary in decoded:
			var cell: Vector3i = row["position"]
			var item: int = int(row.get("item", INVALID))
			if item < 0:
				continue
			set_cell(
				cell,
				item,
				int(row.get("orientation", 0)),
				int(row.get("color", -1))
			)
			total += 1
	return total
