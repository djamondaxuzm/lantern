// Synthetic byte accumulation/decode comparison. No bank or financial data.
// Each method runs in a fresh child process so peak RSS is not cumulative.
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

Future<void> main(List<String> args) async {
  if (args.length == 3 && args.first == '--child') {
    final method = args[1], size = int.parse(args[2]) * 1024 * 1024;
    final prefix = utf8.encode('{"fixture":true}');
    final padding = Uint8List(64 * 1024)..fillRange(0, 64 * 1024, 32);
    final baseRss = ProcessInfo.currentRss;
    final timer = Stopwatch()..start();
    dynamic decoded;
    if (method == 'generic') {
      final body = <int>[...prefix];
      while (body.length < size) {
        final remaining = size - body.length;
        body.addAll(
          remaining >= padding.length
              ? padding
              : Uint8List.sublistView(padding, 0, remaining),
        );
      }
      decoded = await Isolate.run(() => jsonDecode(utf8.decode(body)));
    } else {
      final body = BytesBuilder()..add(prefix);
      while (body.length < size) {
        final remaining = size - body.length;
        body.add(
          remaining >= padding.length
              ? padding
              : Uint8List.sublistView(padding, 0, remaining),
        );
      }
      final transfer = TransferableTypedData.fromList([body.takeBytes()]);
      decoded = await Isolate.run(
        () => jsonDecode(utf8.decode(transfer.materialize().asUint8List())),
      );
    }
    timer.stop();
    if (decoded is! Map || decoded['fixture'] != true)
      throw StateError('Wrong decoded fixture.');
    stdout.writeln(
      jsonEncode({
        'method': method,
        'mib': size ~/ (1024 * 1024),
        'milliseconds': timer.elapsedMicroseconds / 1000,
        'baselineRss': baseRss,
        'peakRss': ProcessInfo.maxRss,
        'currentRss': ProcessInfo.currentRss,
      }),
    );
    return;
  }
  final results = <Object>[];
  for (final mib in [8, 32]) {
    for (var trial = 0; trial < 3; trial++) {
      for (final method in ['generic', 'typed-transfer']) {
        final result = await Process.run(Platform.resolvedExecutable, [
          Platform.script.toFilePath(),
          '--child',
          method,
          mib.toString(),
        ]);
        if (result.exitCode != 0)
          throw StateError(
            'Synthetic buffer benchmark failed: ' + result.stderr.toString(),
          );
        results.add(jsonDecode(result.stdout.toString().trim()));
      }
    }
  }
  final report = {
    'fixture': 'Valid tiny JSON object padded with ASCII whitespace to 8/32 MiB; 64 KiB chunks',
    'scope': 'Synthetic accumulation + isolate JSON decode only; no network, real records or UI',
    'runtime': Platform.version,
    'results': results,
  };
  final output = File('outputs/validation/bank-buffer-performance.json');
  await output.parent.create(recursive: true);
  await output.writeAsString(
    const JsonEncoder.withIndent('  ').convert(report),
  );
  stdout.writeln('Saved ' + output.path);
}
