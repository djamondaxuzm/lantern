import 'dart:io';

import 'package:cashflow/local_files.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory directory;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp(
      'lantern-export-fixture-',
    );
  });
  tearDown(() async {
    await directory.delete(recursive: true);
  });

  test(
    'new exports publish complete bytes under unique app-generated filenames',
    () async {
      final firstName = uniqueExportName('Lantern-transactions.csv');
      final secondName = uniqueExportName('Lantern-transactions.csv');
      expect(firstName, isNot(secondName));
      final uri = await writeNewExportFile(
        directory: directory,
        name: firstName,
        content: Stream.fromIterable([
          [0, 1, 2],
          [253, 254, 255],
        ]),
      );
      expect(uri.scheme, 'file');
      expect(await File.fromUri(uri).readAsBytes(), [0, 1, 2, 253, 254, 255]);
      expect(directory.listSync(), hasLength(1));
    },
  );

  test(
    'existing export and protected app filenames are never overwritten',
    () async {
      final file = File(p.join(directory.path, 'existing.csv'));
      await file.writeAsString('Keep this original');
      await expectLater(
        writeNewExportFile(
          directory: directory,
          name: 'existing.csv',
          content: Stream.value([9]),
        ),
        throwsA(isA<FileSystemException>()),
      );
      expect(await file.readAsString(), 'Keep this original');
      for (final name in [
        'personal.sqlite',
        'flutter_secure_storage.dat',
        'preferences.json',
        '../outside.csv',
        r'folder\file.csv',
        'CON.csv',
        'file.csv:stream',
        '/absolute.csv',
      ]) {
        await expectLater(
          writeNewExportFile(
            directory: directory,
            name: name,
            content: Stream.value([9]),
          ),
          throwsFormatException,
        );
      }
      expect(directory.listSync(), hasLength(1));
    },
  );

  test('a destination created during streaming survives atomic publication failure', () async {
    final target = File(p.join(directory.path, 'collision.csv'));
    Stream<List<int>> racingSource() async* {
      yield [1, 2, 3];
      await target.writeAsString('Created by another exporter', flush: true);
      yield [4, 5, 6];
    }

    await expectLater(
      writeNewExportFile(
        directory: directory,
        name: 'collision.csv',
        content: racingSource(),
      ),
      throwsA(isA<FileSystemException>()),
    );
    expect(await target.readAsString(), 'Created by another exporter');
    expect(directory.listSync(), hasLength(1));
  });

  test(
    'failed or oversized source leaves no partial export or staging file',
    () async {
      Stream<List<int>> failedSource() async* {
        yield [1, 2];
        throw StateError('Synthetic read failure');
      }

      await expectLater(
        writeNewExportFile(
          directory: directory,
          name: 'partial.csv',
          content: failedSource(),
        ),
        throwsStateError,
      );
      expect(directory.listSync(), isEmpty);
      await expectLater(
        writeNewExportFile(
          directory: directory,
          name: 'large.csv',
          content: Stream.fromIterable([
            [1, 2],
            [3, 4],
          ]),
          maxBytes: 3,
        ),
        throwsFormatException,
      );
      expect(directory.listSync(), isEmpty);
    },
  );
  test(
    'publishing moves the source and preserves both files on collision',
    () async {
      final source = File(p.join(directory.path, 'source.csv'));
      final destination = File(p.join(directory.path, 'destination.csv'));
      await source.writeAsString('original backup');
      await publishNewFileWithoutReplacement(source.path, destination.path);
      expect(await source.exists(), false);
      expect(await destination.readAsString(), 'original backup');
      await source.writeAsString('new backup');
      await expectLater(
        publishNewFileWithoutReplacement(source.path, destination.path),
        throwsA(isA<FileSystemException>()),
      );
      expect(await source.readAsString(), 'new backup');
      expect(await destination.readAsString(), 'original backup');
    },
  );
}
