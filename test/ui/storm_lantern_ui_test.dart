import 'dart:io';
import 'dart:ui' as ui;

import 'package:cashflow/domain/lantern_motion.dart';
import 'package:cashflow/ui/storm_lantern.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'preview_fonts.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadPreviewFonts);
  StormLanternPainter painter(WidgetTester tester) => tester
      .widgetList<CustomPaint>(find.byType(CustomPaint))
      .map((w) => w.painter)
      .whereType<StormLanternPainter>()
      .single;

  Future<GlobalKey> open(
    WidgetTester tester,
    double width, {
    bool reduced = false,
    bool visible = true,
  }) async {
    tester.view.physicalSize = Size(width, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final capture = GlobalKey();
    await tester.pumpWidget(
      RepaintBoundary(
        key: capture,
        child: TickerMode(
          enabled: visible,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(disableAnimations: reduced),
              child: child!,
            ),
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: FilledButton(
                    onPressed: () => showStormLanternDialog(context),
                    child: const Text('Open lantern'),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open lantern'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    return capture;
  }

  for (final width in [390.0, 1280.0]) {
    testWidgets('lantern gestures and controls fit ${width.toInt()}px', (
      tester,
    ) async {
      final capture = await open(tester, width);
      expect(find.text('Storm lantern'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.runAsync(() async {
        final boundary =
            capture.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        final image = await boundary.toImage(pixelRatio: 1);
        try {
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          final file = File(
            'outputs/previews/storm-lantern-${width.toInt()}.png',
          );
          await file.parent.create(recursive: true);
          await file.writeAsBytes(bytes!.buffer.asUint8List());
        } finally {
          image.dispose();
        }
      });
      final scene = find.byKey(const ValueKey('storm-lantern-scene'));
      final gesture = await tester.startGesture(tester.getCenter(scene));
      await gesture.moveBy(const Offset(1000, 0));
      await tester.pump();
      expect(painter(tester).motion.angle, -LanternMotion.maxAngle);
      await gesture.up();
      await tester.pump(const Duration(milliseconds: 16));
      expect(
        painter(tester).motion.angle.abs(),
        lessThanOrEqualTo(LanternMotion.maxAngle),
      );
      final brightness = find.byKey(const ValueKey('storm-lantern-brightness'));
      await tester.ensureVisible(brightness);
      await tester.tapAt(tester.getTopLeft(brightness) + const Offset(35, 24));
      await tester.pump();
      expect(painter(tester).brightness, lessThan(.8));
      final power = find.byKey(const ValueKey('storm-lantern-power'));
      await tester.ensureVisible(power);
      await tester.tap(power);
      await tester.pump();
      expect(painter(tester).brightness, 0);
      final reset = find.byKey(const ValueKey('storm-lantern-reset'));
      await tester.ensureVisible(reset);
      await tester.tap(reset);
      await tester.pump();
      expect(painter(tester).brightness, .8);
      expect(painter(tester).motion.angle, 0);
      expect(
        tester
            .widget<Slider>(find.byKey(const ValueKey('storm-lantern-wind')))
            .value,
        .2,
      );
      expect(tester.takeException(), isNull);
      await tester.ensureVisible(
        find.byKey(const ValueKey('close-storm-lantern')),
      );
      await tester.tap(find.byKey(const ValueKey('close-storm-lantern')));
      await tester.pumpAndSettle();
      expect(find.byType(StormLantern), findsNothing);
      expect(tester.binding.transientCallbackCount, 0);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('background pauses motion without a catch-up jump', (
    tester,
  ) async {
    await open(tester, 390);
    await tester.pump(const Duration(milliseconds: 16));
    final motion = painter(tester).motion;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    final phase = motion.phase, angle = motion.angle;
    await tester.pump(const Duration(seconds: 30));
    expect(motion.phase, phase);
    expect(motion.angle, angle);
    expect(tester.binding.transientCallbackCount, 0);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pump(const Duration(milliseconds: 16));
    expect(motion.phase - phase, closeTo(.016, .001));
    await tester.pumpWidget(const SizedBox());
    expect(tester.binding.transientCallbackCount, 0);
  });

  testWidgets('reduced motion permits positioning without automatic movement', (
    tester,
  ) async {
    await open(tester, 390, reduced: true);
    expect(
      tester
          .widget<Slider>(find.byKey(const ValueKey('storm-lantern-wind')))
          .onChanged,
      isNull,
    );
    final scene = find.byKey(const ValueKey('storm-lantern-scene'));
    await tester.drag(scene, const Offset(35, 0));
    await tester.pump();
    final motion = painter(tester).motion;
    final angle = motion.angle, phase = motion.phase;
    expect(angle, lessThan(0));
    await tester.pump(const Duration(seconds: 10));
    expect(motion.angle, angle);
    expect(motion.phase, phase);
    expect(tester.binding.transientCallbackCount, 0);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('hidden ticker mode does not run the toy', (tester) async {
    await open(tester, 390, visible: false);
    final motion = painter(tester).motion;
    final phase = motion.phase;
    await tester.pump(const Duration(seconds: 10));
    expect(motion.phase, phase);
    expect(tester.binding.transientCallbackCount, 0);
    await tester.pumpWidget(const SizedBox());
  });
}
