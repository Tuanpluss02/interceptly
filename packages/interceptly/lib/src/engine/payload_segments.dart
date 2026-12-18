import 'dart:io';
import 'dart:typed_data';

/// A session starts in the base file. Once it reaches the target size,
/// spill to numbered append-only files. Offsets are logical addresses:
/// the high bits select a segment, the low bits are a byte position.
/// Evicted addresses are never reused within a generation.
class PayloadSegments {
  PayloadSegments(this.base, this.budget, this.target);

  final File base;
  final int budget;
  final int target;
  static const stride = 1 << 32;
  final Map<int, int> _sizes = {};
  int? _baseLength;
  int _last = 0;
  int _total = 0;
  RandomAccessFile? _writer;

  static String path(String basePath, int address) {
    final id = address ~/ stride;
    return id == 0 ? basePath : '$basePath.$id.tmp';
  }

  static Stream<(int, File)> _parts(File base) async* {
    final prefix = '${base.path}.';
    await for (final file in base.parent.list(followLinks: false)) {
      if (file is! File ||
          !file.path.startsWith(prefix) ||
          !file.path.endsWith('.tmp')) {
        continue;
      }
      if (file.path.length <= prefix.length + 4) continue;
      final id = int.tryParse(
          file.path.substring(prefix.length, file.path.length - 4));
      if (id != null && id > 0) yield (id, file);
    }
  }

  static Future<void> purge(File base) async {
    await for (final (_, file) in _parts(base)) {
      await file.delete();
    }
  }

  // Partition the positive segment ID space by writer lifetime. The owner
  // survives isolate restarts, unlike the temporary files it references.
  static const _block = 1 << 20;
  int _limit = _block;

  Future<void> resume(int epoch) async {
    final parts = await _parts(base).toList();
    parts.sort((a, b) => a.$1.compareTo(b.$1));
    for (final (id, file) in parts) {
      if (id >= epoch * _block) {
        throw const FileSystemException('Segment epoch already in use');
      }
      final length = await file.length();
      _sizes[id] = length;
      _total += length;
    }
    _last = epoch * _block;
    _limit = _last + _block;
  }

  bool shouldSpill(int baseLength, int length) =>
      _last > 0 || (baseLength > 0 && baseLength + length > target);

  Future<int> append(Uint8List bytes, RandomAccessFile first) async {
    final size = bytes.length;
    if (size > budget) {
      throw const FileSystemException('Payload exceeds disk budget');
    }
    if (!_sizes.containsKey(_last) || _sizes[_last]! + size > target) {
      await close();
      if (_last + 1 >= _limit || _last >= 0x7ffffffe) {
        throw const FileSystemException('Segment address space exhausted');
      }
      _last++;
      _sizes[_last] = 0;
    }
    final file = File(path(base.path, _last * stride));
    // Reserve the next id before evicting anything, including across writer restarts.
    _writer ??= await file.open(mode: FileMode.writeOnlyAppend);
    // No more bytes are appended to the base once a segment exists.
    final baseLength = _baseLength ??= await first.length();
    if (baseLength + _total + size > budget && baseLength > 0) {
      await first.truncate(0);
      _baseLength = 0;
    }
    while (_total + size > budget) {
      final oldest = _sizes.keys.first;
      await File(path(base.path, oldest * stride)).delete();
      _total -= _sizes.remove(oldest)!;
    }
    final offset = _sizes[_last]!;
    try {
      await _writer!.writeFrom(bytes);
    } catch (_) {
      await close();
      final actual = await file.length();
      _sizes[_last] = actual;
      _total += actual - offset;
      rethrow;
    }
    _sizes[_last] = offset + size;
    _total += size;
    return _last * stride + offset;
  }

  Future<void> close() async {
    await _writer?.close();
    _writer = null;
  }

  Future<void> clear() async {
    await close();
    for (final id in _sizes.keys) {
      final file = File(path(base.path, id * stride));
      if (await file.exists()) await file.delete();
    }
    _baseLength = null;
    _sizes.clear();
    _total = 0;
    _last = 0;
  }
}
