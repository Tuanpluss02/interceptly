import 'dart:io';
import 'dart:typed_data';

import 'payload_segments.dart';

/// Append-only binary store with session-scoped temporary files.
///
/// **Important:** [initForWrite] must be called from the WRITER ISOLATE with
/// a pre-resolved [dirPath] — do NOT call [getTemporaryDirectory] inside
/// the isolate (platform channel not available).
///
/// Reading is done exclusively from the main isolate via the static
/// [readBytes] helper, which never modifies the file.
class BodyStore {
  static int _localEpoch = 0;
  static const kFileName = 'interceptly_session.tmp';

  /// Maximum temporary file size in bytes before automatic rotation occurs.
  /// Defaults to 100 MB.
  static const int kMaxFileBytes = 100 * 1024 * 1024;

  BodyStore({
    int maxFileBytes = kMaxFileBytes,
    this.onRotate,
    this.segmentBytes,
  }) : _maxFileBytes = maxFileBytes;

  final int _maxFileBytes;
  final int? segmentBytes;
  PayloadSegments? _segments;

  /// Optional callback invoked synchronously whenever [_rotationCount] increments.
  final void Function(int rotationCount)? onRotate;
  late File _file;
  RandomAccessFile? _raf;
  int _currentOffset = 0;
  int _rotationCount = 0;

  /// Current byte offset in the active file.
  int get currentOffset => _currentOffset;

  /// Whether the store currently holds an open, writable file handle.
  bool get isWritable => _raf != null;

  /// Maximum byte capacity before rotation occurs.
  int get maxFileBytes => _maxFileBytes;

  /// Number of times the file has rotated due to exceeding [maxFileBytes].
  int get rotationCount => _rotationCount;

  /// Opens (or recreates) the temp file for writing.
  ///
  /// [dirPath] must be resolved on the **main isolate** before the
  /// WriterIsolate is spawned, then passed in via the init message.
  ///
  /// When [preserveExisting] is `true` and the backing file already exists,
  /// writing resumes at the current end-of-file so previously committed byte
  /// ranges remain valid across isolate restarts.
  Future<void> initForWrite(
    String dirPath, {
    String fileName = kFileName,
    bool preserveExisting = false,
    int initialRotationCount = 0,
    int? writerEpoch,
  }) async {
    _file = File('$dirPath/$fileName');
    final target = segmentBytes;
    if (target != null) {
      _segments = PayloadSegments(_file, _maxFileBytes, target);
      if (preserveExisting) {
        await _segments!.resume(writerEpoch ?? ++_localEpoch);
      }
    }
    if (preserveExisting && await _file.exists()) {
      final existingLength = await _file.length();
      _raf = await _file.open(mode: FileMode.writeOnlyAppend);
      _currentOffset = existingLength;
      _rotationCount = initialRotationCount;
      return;
    }
    if (await _file.exists()) await _file.delete();
    await _file.create(recursive: true);
    _raf = await _file.open(mode: FileMode.writeOnlyAppend);
    _currentOffset = 0;
    _rotationCount =
        preserveExisting ? initialRotationCount + 1 : initialRotationCount;
    if (preserveExisting) {
      onRotate?.call(_rotationCount);
    }
  }

  /// Appends [bytes] to the file.
  ///
  /// If appending [bytes] causes the file size to exceed [maxFileBytes],
  /// the file is automatically rotated (truncated to 0 bytes) and the offset resets to 0.
  /// Returns the (offset, length) needed to read the data back later.
  Future<(int, int)> append(Uint8List bytes) async {
    if (_raf == null) {
      throw const FileSystemException('BodyStore has no open file handle');
    }
    final segments = _segments;
    if (segments != null) {
      if (bytes.length > _maxFileBytes) {
        throw const FileSystemException('Payload exceeds disk budget');
      }
      if (segments.shouldSpill(_currentOffset, bytes.length)) {
        final address = await segments.append(bytes, _raf!);
        return (address, bytes.length);
      }
    }
    if (_currentOffset + bytes.length > _maxFileBytes) {
      final ok = await rotate();
      if (!ok) {
        throw const FileSystemException('Failed to rotate BodyStore');
      }
    }
    final raf = _raf;
    if (raf == null) {
      throw const FileSystemException('BodyStore has no open file handle');
    }
    final offset = _currentOffset;
    final length = bytes.length;
    await raf.writeFrom(bytes);
    _currentOffset += length;
    return (offset, length);
  }

  /// Closes the current file and recreates it empty at offset 0.
  ///
  /// Returns `true` when the file was recreated and the rotation counter
  /// advanced, `false` when recreation failed and the previous dead-handle
  /// state was left untouched.
  ///
  /// When this returns `false` the store is left unusable (no open handle)
  /// until [resetFile] or [initForWrite] reopens it.
  Future<bool> rotate() async {
    await _segments?.clear();
    try {
      await _raf?.flush();
    } catch (_) {}
    await _raf?.close();
    _raf = null;
    try {
      if (await _file.exists()) {
        await _file.delete();
      }
      await _file.create(recursive: true);
      _raf = await _file.open(mode: FileMode.writeOnlyAppend);
    } catch (_) {
      return false;
    }
    _currentOffset = 0;
    _rotationCount++;
    onRotate?.call(_rotationCount);
    return true;
  }

  /// Resets the file: deletes and recreates it at [dirPath]/[fileName].
  ///
  /// Returns `true` when the file was recreated and the rotation counter
  /// advanced, `false` when recreation failed.
  ///
  /// When recreation fails, if the failure was non-destructive (e.g. attempting
  /// to switch to an invalid directory while the old file remains intact at its
  /// current length), the previous handle is restored and the store remains writable.
  ///
  /// If the failure was destructive (e.g. same-path deletion succeeded or old
  /// file was modified/missing), the store enters a degraded state with rotation
  /// advanced to invalidate stale offsets.
  Future<bool> resetFile(String dirPath, {String fileName = kFileName}) async {
    File? oldFile;
    final oldOffset = _currentOffset;
    try {
      oldFile = _file;
    } catch (_) {
      oldFile = null;
    }
    final targetPath = '$dirPath/$fileName';
    final isSamePath = oldFile != null && oldFile.path == targetPath;

    try {
      await _raf?.flush();
    } catch (_) {}
    await _raf?.close();
    _raf = null;

    final targetFile = File(targetPath);
    try {
      if (await targetFile.exists()) {
        await targetFile.delete();
      }
      await targetFile.create(recursive: true);
      _raf = await targetFile.open(mode: FileMode.writeOnlyAppend);
      await _segments?.clear();
      _file = targetFile;
      if (segmentBytes != null) {
        _segments = PayloadSegments(_file, _maxFileBytes, segmentBytes!);
      }
      _currentOffset = 0;
      _rotationCount++;
      onRotate?.call(_rotationCount);
      return true;
    } catch (_) {
      if (oldFile == null) {
        return false;
      }

      // Attempt rollback to intact previous file if path was different
      if (!isSamePath) {
        try {
          if (await oldFile.exists()) {
            final oldLen = await oldFile.length();
            if (oldLen == oldOffset) {
              _raf = await oldFile.open(mode: FileMode.writeOnlyAppend);
              _file = oldFile;
              _currentOffset = oldOffset;
              return false;
            }
          }
        } catch (_) {}
      }

      // Destructive or unrecoverable failure: advance rotation to invalidate
      // stale offsets and remain in degraded state (no open RAF).
      _currentOffset = 0;
      _rotationCount++;
      onRotate?.call(_rotationCount);
      return false;
    }
  }

  /// Flushes and closes the open file handle without deleting the backing file.
  Future<void> close() async {
    await _segments?.close();
    try {
      await _raf?.flush();
    } catch (_) {}
    await _raf?.close();
    _raf = null;
  }

  Future<void> dispose() async {
    await _segments?.clear();
    await _raf?.close();
    _raf = null;
    try {
      if (await _file.exists()) await _file.delete();
    } catch (_) {}
  }

  /// Opens a file for reading and returns an open [RandomAccessFile] handle.
  static Future<RandomAccessFile> openReadHandle(String filePath) async {
    return File(filePath).open(mode: FileMode.read);
  }

  /// Reads [length] bytes starting at [offset] from the open [raf] handle.
  static Future<Uint8List> readWithHandle(
    RandomAccessFile raf,
    int offset,
    int length,
  ) async {
    await raf.setPosition(offset);
    return raf.read(length);
  }

  /// Reads [length] bytes starting at [offset] from [filePath].
  ///
  /// Called by [InterceptlyEngine.loadDetail] on the main isolate.
  /// Creates a read-only handle and closes it immediately after.
  static Future<Uint8List> readBytes(
    String filePath,
    int offset,
    int length,
  ) async {
    final raf = await openReadHandle(PayloadSegments.path(filePath, offset));
    try {
      return await readWithHandle(raf, offset % PayloadSegments.stride, length);
    } finally {
      await raf.close();
    }
  }

  /// Detects and purges orphaned temporary session files in [dirPath].
  ///
  /// Removes files prefixed with `interceptly_` and ending with `.tmp`,
  /// excluding [currentFileName]. If [maxAge] is provided, only files
  /// whose last modified time is older than [maxAge] are deleted.
  /// Gracefully handles [FileSystemException] and returns the count of purged files.
  static Future<int> purgeOrphanedTempFiles(
    String dirPath, {
    String? currentFileName,
    Duration? maxAge,
  }) async {
    var purgedCount = 0;
    try {
      final dir = Directory(dirPath);
      if (!await dir.exists()) return 0;

      final entities = await dir.list().toList();
      final activeBaseName = currentFileName?.split(RegExp(r'[/\\]')).last;
      final threshold = maxAge != null ? DateTime.now().subtract(maxAge) : null;

      for (final entity in entities) {
        if (entity is File) {
          final fileName = entity.path.split(RegExp(r'[/\\]')).last;
          if (fileName.startsWith('interceptly_') &&
              fileName.endsWith('.tmp') &&
              (activeBaseName == null ||
                  (fileName != activeBaseName &&
                      !fileName.startsWith('$activeBaseName.')))) {
            try {
              if (threshold != null) {
                final lastModified = entity.lastModifiedSync();
                if (!lastModified.isBefore(threshold)) {
                  continue;
                }
              }
              await entity.delete();
              purgedCount++;
            } on FileSystemException {
              continue;
            } catch (_) {
              continue;
            }
          }
        }
      }
    } on FileSystemException {
      return purgedCount;
    } catch (_) {
      return purgedCount;
    }
    return purgedCount;
  }
}
