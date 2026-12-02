class_name VoxelLodCache
extends RefCounted

## Persistent disk cache for downsampled 3D voxel LOD mips (LOD1 2x2x2 and
## LOD2 4x4x4). Stored as ZSTD-compressed binary blobs at:
##   <directory>/<chunk_x>_<chunk_z>.lod
## This allows ChunkMesher to render far super-chunks directly from disk
## without keeping distant chunks loaded in NavGridMap.

const LOD_EXTENSION: String = ".lod"
const MAGIC: int = 0x564C4F44 # "VLOD"
const FORMAT_VERSION: int = 1

var directory: String


func _init(cache_directory: String) -> void:
	directory = cache_directory.rstrip("/")
	DirAccess.make_dir_recursive_absolute(
		ProjectSettings.globalize_path(directory)
	)


func lod_path(chunk: Vector2i) -> String:
	return "%s/%d_%d%s" % [
		directory,
		chunk.x,
		chunk.y,
		LOD_EXTENSION,
	]


func has_chunk(chunk: Vector2i) -> bool:
	return FileAccess.file_exists(lod_path(chunk))


func list_chunks() -> Dictionary:
	var result: Dictionary = {}
	var dir := DirAccess.open(directory)
	if dir == null:
		return result

	dir.list_dir_begin()
	var file_name: String = dir.get_next()
	while not file_name.is_empty():
		if not dir.current_is_dir() and file_name.ends_with(LOD_EXTENSION):
			var stem: String = file_name.get_basename()
			var parts: PackedStringArray = stem.split("_")
			if parts.size() == 2:
				result[Vector2i(parts[0].to_int(), parts[1].to_int())] = true
		file_name = dir.get_next()
	dir.list_dir_end()
	return result


func save_chunk_mips(chunk: Vector2i, mip1: Dictionary, mip2: Dictionary) -> bool:
	if mip1.is_empty() and mip2.is_empty():
		delete_chunk(chunk)
		return false

	var buf := StreamPeerBuffer.new()
	buf.put_u32(MAGIC)
	buf.put_u16(FORMAT_VERSION)
	_write_mip_map(buf, mip1)
	_write_mip_map(buf, mip2)

	var raw: PackedByteArray = buf.data_array
	var compressed: PackedByteArray = raw.compress(FileAccess.COMPRESSION_ZSTD)

	var path: String = lod_path(chunk)
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		push_warning("VoxelLodCache: could not write %s" % path)
		return false

	file.store_32(raw.size())
	file.store_buffer(compressed)
	file.close()
	return true


func load_chunk_mips(chunk: Vector2i) -> Dictionary:
	var path: String = lod_path(chunk)
	if not FileAccess.file_exists(path):
		return {}

	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return {}

	if file.get_length() < 4:
		file.close()
		return {}

	var raw_size: int = file.get_32()
	var remaining: int = file.get_length() - file.get_position()
	if raw_size <= 0 or remaining <= 0:
		file.close()
		return {}

	var compressed: PackedByteArray = file.get_buffer(remaining)
	file.close()

	var raw: PackedByteArray = compressed.decompress(raw_size, FileAccess.COMPRESSION_ZSTD)
	if raw.size() != raw_size:
		push_warning("VoxelLodCache: corrupt blob in %s" % path)
		return {}

	var buf := StreamPeerBuffer.new()
	buf.data_array = raw
	if buf.get_available_bytes() < 14:
		return {}

	if buf.get_u32() != MAGIC or buf.get_u16() != FORMAT_VERSION:
		return {}

	var mip1: Dictionary = _read_mip_map(buf)
	var mip2: Dictionary = _read_mip_map(buf)
	return {"mip1": mip1, "mip2": mip2}


func delete_chunk(chunk: Vector2i) -> void:
	var path: String = lod_path(chunk)
	if FileAccess.file_exists(path):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(path))


static func _write_mip_map(buf: StreamPeerBuffer, mip: Dictionary) -> void:
	buf.put_u32(mip.size())
	for pos: Vector3i in mip:
		buf.put_32(pos.x)
		buf.put_32(pos.y)
		buf.put_32(pos.z)
		buf.put_32(int(mip[pos]))


static func _read_mip_map(buf: StreamPeerBuffer) -> Dictionary:
	var out: Dictionary = {}
	if buf.get_available_bytes() < 4:
		return out
	var count: int = buf.get_u32()
	for _i: int in count:
		if buf.get_available_bytes() < 16:
			break
		var x: int = buf.get_32()
		var y: int = buf.get_32()
		var z: int = buf.get_32()
		var item: int = buf.get_32()
		out[Vector3i(x, y, z)] = item
	return out
