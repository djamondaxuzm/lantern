import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:cashflow/ui/storm_lantern.dart';
import 'package:flutter/widgets.dart' show debugOnRebuildDirtyWidget;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'preview_fonts.dart';

/// Reproduce with the project Dart MCP --test-path for this file. Set
/// LANTERN_BENCHMARK_LABEL=before or after to retain both receipts.
/// These are debug-build UI rebuild counts and CPU picture-recording proxies,
/// not screen-present times, GPU raster times, or native desktop frame rates.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadPreviewFonts);

  testWidgets('measure bounded lantern UI and vector recording work', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      const MaterialApp(
        debugShowCheckedModeBanner: false,
        home: Scaffold(body: StormLantern()),
      ),
    );
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(microseconds: 16667));
    }

    final counts = <String, int>{
      'controlFocus': 0,
      'readoutText': 0,
      'allWidgets': 0,
    };
    final previous = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (element, builtOnce) {
      previous?.call(element, builtOnce);
      counts['allWidgets'] = counts['allWidgets']! + 1;
      final widget = element.widget;
      if (widget is Focus &&
          widget.key is ValueKey<String> &&
          (widget.key! as ValueKey<String>).value.startsWith(
            'lantern-focus-',
          )) {
        counts['controlFocus'] = counts['controlFocus']! + 1;
      }
      if (widget is Text && (widget.data?.startsWith('WICK ') ?? false)) {
        counts['readoutText'] = counts['readoutText']! + 1;
      }
    };
    final uiTime = Stopwatch()..start();
    try {
      for (var i = 0; i < 240; i++) {
        await tester.pump(const Duration(microseconds: 16667));
      }
    } finally {
      uiTime.stop();
      debugOnRebuildDirtyWidget = previous;
    }
    final render = tester
        .widgetList<CustomPaint>(find.byType(CustomPaint))
        .map((widget) => widget.painter)
        .whereType<HighFidelityLanternPainter>()
        .single;
    final motion = render.motion;
    final visual = render.visual;
    final paintSignal = ValueNotifier(0);
    addTearDown(paintSignal.dispose);
    final painting = HighFidelityLanternPainter(
      motion: motion,
      visual: visual,
      repaint: paintSignal,
    );
    // No frame ticker or unrelated widget work runs in the recording loop.
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.binding.transientCallbackCount, 0);
    visual.wind = .65;
    visual.brightness = .72;
    visual.lightLevel = 1;
    visual.reducedMotion = false;
    motion.reset();

    int recordFrame() {
      motion.advance(1 / 60, visual.wind);
      visual.elapsed = motion.phase;
      final recorder = ui.PictureRecorder();
      painting.paint(ui.Canvas(recorder), const Size(850, 620));
      final picture = recorder.endRecording();
      try {
        return picture.approximateBytesUsed;
      } finally {
        picture.dispose();
      }
    }

    for (var i = 0; i < 50; i++) {
      recordFrame();
    }
    final rounds = <Map<String, num>>[];
    for (var round = 0; round < 3; round++) {
      var bytes = 0;
      final clock = Stopwatch()..start();
      for (var frame = 0; frame < 300; frame++) {
        bytes += recordFrame();
      }
      clock.stop();
      rounds.add({
        'frames': 300,
        'microsecondsPerFrame': clock.elapsedMicroseconds / 300,
        'meanRecordedPictureBytes': bytes / 300,
      });
    }
    final times = rounds.map((round) => round['microsecondsPerFrame']!).toList()
      ..sort();
    final label = Platform.environment['LANTERN_BENCHMARK_LABEL'] ?? 'suite';
    expect(RegExp(r'^[a-z0-9_-]+$').hasMatch(label), isTrue);
    if (label != 'before') {
      expect(
        counts['controlFocus'],
        0,
        reason: 'Ambient motion must reuse the unchanged control widgets.',
      );
      expect(
        counts['readoutText'],
        0,
        reason: 'The readout only changes in response to input or focus.',
      );
    }
    final result = {
      'label': label,
      'mode': 'Flutter debug widget test, Linux headless',
      'note': 'CPU command recording and widget rebuild counts only; not raster cost, GPU performance, or native desktop FPS.',
      'viewport': {'width': 850, 'height': 620},
      'uiFrames': 240,
      'uiPumpElapsedMicroseconds': uiTime.elapsedMicroseconds,
      'rebuilds': counts,
      'recording': {
        'warmupFrames': 50,
        'rounds': rounds,
        'medianMicrosecondsPerFrame': times[1],
      },
    };
    await tester.runAsync(() async {
      final file = File('outputs/validation/lantern-frame-work-$label.json');
      await file.parent.create(recursive: true);
      await file.writeAsString(
        const JsonEncoder.withIndent('  ').convert(result),
      );
    });
    expect(
      rounds.every((round) => round['meanRecordedPictureBytes']! > 0),
      true,
    );
    expect(tester.takeException(), isNull);
  });
}
