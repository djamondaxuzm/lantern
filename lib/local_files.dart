import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:file_picker/file_picker.dart';
import 'package:path/path.dart' as p;
import 'package:win32/win32.dart' as win32;

const maxExportBytes = 64 * 1024 * 1024;

class LocalFileData {
  const LocalFileData(this.name, this.bytes);
  final String name;
  final Uint8List bytes;
}

/// Native document pickers choose the destination. No network or arbitrary
/// directory scanning is involved, and reads stop at the stated size limit.
class LocalFiles {
  const LocalFiles();

  Future<String?> chooseDirectory({required String title}) async {
    final uri = await FilePicker.pickDirectory(dialogTitle: title);
    if (uri == null) return null;
    if (uri.scheme != 'file')
      throw const FormatException('Choose a local filesystem folder.');
    return Directory.fromUri(uri).path;
  }

  Future<LocalFileData?> open({
    required String title,
    required List<String> extensions,
    required int maxBytes,
  }) async {
    final selected = await FilePicker.pickFile(
      dialogTitle: title,
      type: FileType.custom,
      allowedExtensions: extensions,
    );
    if (selected == null) return null;
    final length = await selected.length();
    if (length != null && length > maxBytes) {
      throw FormatException(
        'Choose a file smaller than ${maxBytes ~/ (1024 * 1024)} MB.',
      );
    }
    final builder = BytesBuilder(copy: false);
    await for (final chunk in selected.readAsByteStream()) {
      if (builder.length + chunk.length > maxBytes) {
        throw FormatException(
          'Choose a file smaller than ${maxBytes ~/ (1024 * 1024)} MB.',
        );
      }
      builder.add(chunk);
    }
    return LocalFileData(selected.name, builder.takeBytes());
  }

  Future<Uri?> save({
    required String name,
    required Uint8List bytes,
    required String mimeType,
  }) async {
    validateExportName(name);
    if (bytes.length > maxExportBytes) {
      throw const FormatException(
        'This export exceeds the 64 MiB document limit.',
      );
    }
    if (Platform.isWindows || Platform.isMacOS || Platform.isLinux) {
      final folder = await FilePicker.pickDirectory(
        dialogTitle: 'Choose a folder for $name',
      );
      if (folder == null) return null;
      if (folder.scheme != 'file')
        throw const FormatException('Choose a local filesystem folder.');
      return writeNewExportFile(
        directory: Directory.fromUri(folder),
        name: uniqueExportName(name),
        content: Stream.value(bytes),
      );
    }
    // Mobile document providers cannot select this app's private database or
    // vault. Provider write errors propagate; a failed write is never success.
    return FilePicker.saveFile(
      dialogTitle: 'Save $name',
      fileName: uniqueExportName(name),
      bytes: bytes,
      mimeType: mimeType,
    );
  }
}

void validateExportName(String name) {
  final extension = p.extension(name).toLowerCase();
  if (name.isEmpty ||
      name.length > 240 ||
      name != name.trim() ||
      name.startsWith('.') ||
      p.windows.basename(name) != name ||
      p.posix.basename(name) != name ||
      RegExp(r'[\x00-\x1f<>:"|?*]').hasMatch(name) ||
      !{'.csv', '.lantern-backup'}.contains(extension) ||
      RegExp(
        r'^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(?:\.|$)',
        caseSensitive: false,
      ).hasMatch(name)) {
    throw const FormatException(
      'Choose a valid CSV or Lantern-backup export name. Database and app-storage filenames are not export destinations.',
    );
  }
}

String uniqueExportName(String name) {
  validateExportName(name);
  if (name.length > 180)
    throw const FormatException('The export filename is too long.');
  final now = DateTime.now().toUtc();
  String two(int value) => value.toString().padLeft(2, '0');
  final stamp =
      '${now.year}${two(now.month)}${two(now.day)}-${two(now.hour)}${two(now.minute)}${two(now.second)}';
  final random = Random.secure();
  final nonce = List.generate(
    8,
    (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
  final extension = p.extension(name);
  return '${p.basenameWithoutExtension(name)}-$stamp-$nonce$extension';
}

/// Stream into a new file only. The final filename is never opened for writing,
/// so a collision, source error or partial write cannot damage a previous file.
Future<Uri> writeNewExportFile({
  required Directory directory,
  required String name,
  required Stream<List<int>> content,
  int maxBytes = maxExportBytes,
}) async {
  validateExportName(name);
  if (maxBytes < 0 || maxBytes > maxExportBytes)
    throw ArgumentError('Invalid export size limit.');
  final folder = p.normalize(await directory.resolveSymbolicLinks());
  final target = File(p.join(folder, name));
  if (!p.isWithin(folder, target.path))
    throw const FormatException(
      'The export path is outside its selected folder.',
    );
  if (await FileSystemEntity.type(target.path, followLinks: false) !=
      FileSystemEntityType.notFound) {
    throw FileSystemException(
      'The export destination already exists. Existing files are never replaced.',
      target.path,
    );
  }
  final staged = File(
    p.join(folder, '.${uniqueExportName('Lantern-export.csv')}.tmp'),
  );
  var ownsStage = false;
  try {
    await staged.create(exclusive: true);
    ownsStage = true;
    final output = await staged.open(mode: FileMode.write);
    try {
      var written = 0;
      await for (final chunk in content) {
        written += chunk.length;
        if (written > maxBytes)
          throw const FormatException(
            'The export exceeds its document size limit.',
          );
        await output.writeFrom(chunk);
      }
      await output.flush();
    } finally {
      await output.close();
    }
    await publishNewFileWithoutReplacement(staged.path, target.path);
    return target.uri;
  } finally {
    if (ownsStage && await staged.exists()) await staged.delete();
  }
}

Future<void> publishNewFileWithoutReplacement(
  String source,
  String destination,
) async {
  if (Platform.isWindows) {
    // Only these two strings are captured by the worker, never the file bytes.
    await Isolate.run(() => _publishWindows(source, destination));
    return;
  }
  await Isolate.run(() => _publishPosix(source, destination));
}

typedef _RenameAtNative = ffi.Int32 Function(
  ffi.Int32,
  ffi.Pointer<Utf8>,
  ffi.Int32,
  ffi.Pointer<Utf8>,
  ffi.Uint32,
);
typedef _RenameAtDart = int Function(
  int,
  ffi.Pointer<Utf8>,
  int,
  ffi.Pointer<Utf8>,
  int,
);
typedef _RenameExclusiveNative = ffi.Int32 Function(
  ffi.Pointer<Utf8>,
  ffi.Pointer<Utf8>,
  ffi.Uint32,
);
typedef _RenameExclusiveDart = int Function(
  ffi.Pointer<Utf8>,
  ffi.Pointer<Utf8>,
  int,
);

void _publishPosix(String source, String destination) {
  // Move atomically without replacing the destination. link() alone leaves the
  // original backup in place; link/unlink introduces a source replacement race.
  // Missing kernel/filesystem support fails closed, preserving both files.
  final library = ffi.DynamicLibrary.process();
  final int result;
  try {
    result = using((arena) {
      final from = source.toNativeUtf8(allocator: arena);
      final to = destination.toNativeUtf8(allocator: arena);
      if (Platform.isMacOS || Platform.isIOS) {
        // Darwin sys/stdio.h: RENAME_EXCL = 0x4.
        return library
            .lookupFunction<_RenameExclusiveNative, _RenameExclusiveDart>(
              'renamex_np',
            )(from, to, 4);
      }
      // Linux fcntl.h: AT_FDCWD = -100; linux/fs.h: RENAME_NOREPLACE = 1.
      return library.lookupFunction<_RenameAtNative, _RenameAtDart>(
        'renameat2',
      )(-100, from, -100, to, 1);
    });
  } on ArgumentError {
    throw FileSystemException(
      'This device does not support safe file moves. Existing files were preserved.',
      destination,
    );
  }
  if (result != 0) {
    throw FileSystemException(
      'The export could not be published without replacing an existing file.',
      destination,
    );
  }
}

void _publishWindows(String source, String destination) {
  final result = using(
    (arena) => win32.MoveFileEx(
      win32.PCWSTR(source.toNativeUtf16(allocator: arena)),
      win32.PCWSTR(destination.toNativeUtf16(allocator: arena)),
      win32.MOVEFILE_WRITE_THROUGH,
    ),
  );
  // Deliberately no MOVEFILE_REPLACE_EXISTING or cross-volume copy fallback.
  if (!result.value) {
    throw FileSystemException(
      'The export could not be published. Existing files were preserved.',
      destination,
      OSError('Windows refused the new-file move', result.error),
    );
  }
}
