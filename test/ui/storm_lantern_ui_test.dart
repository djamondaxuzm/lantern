import 'dart:io';
import 'dart:ui' as ui;

import 'package:cashflow/domain/lantern_motion.dart';
import 'package:cashflow/ui/storm_lantern.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'preview_fonts.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadPreviewFonts);

  final scene = find.byKey(const ValueKey('storm-lantern-scene'));
  HighFidelityLanternPainter painter(WidgetTester tester) => tester
      .widgetList<CustomPaint>(find.byType(CustomPaint))
      .map((widget) => widget.painter)
      .whereType<HighFidelityLanternPainter>()
      .single;

  Future<GlobalKey> open(
    WidgetTester tester,
    double width, {
    double height = 900,
    bool reduced = false,
    ValueNotifier<bool>? visibility,
  }) async {
    tester.view.physicalSize = Size(width, height);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final visible = visibility ?? ValueNotifier(true);
    if (visibility == null) addTearDown(visible.dispose);
    final capture = GlobalKey();
    await tester.pumpWidget(
      RepaintBoundary(
        key: capture,
        child: ValueListenableBuilder<bool>(
          valueListenable: visible,
          builder: (_, value, child) =>
              TickerMode(enabled: value, child: child!),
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

  Offset point(WidgetTester tester, Offset logical) =>
      tester.getTopLeft(scene) +
      LanternSceneGeometry.sceneToLocal(
        logical,
        tester.getSize(scene),
        angle: painter(tester).motion.angle,
      );

  Future<void> dragControl(
    WidgetTester tester,
    Offset logical,
    Offset delta,
  ) async {
    final start = point(tester, logical);
    final end = point(tester, logical + delta);
    final gesture = await tester.startGesture(start);
    await gesture.moveTo(end, timeStamp: const Duration(milliseconds: 100));
    await tester.pump();
    await gesture.up(timeStamp: const Duration(milliseconds: 120));
    await tester.pump();
  }

  Future<void> capture(WidgetTester tester, GlobalKey key, String name) =>
      tester.runAsync(() async {
        final boundary =
            key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        final image = await boundary.toImage(pixelRatio: 1);
        try {
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          final file = File('outputs/previews/$name.png');
          await file.parent.create(recursive: true);
          await file.writeAsBytes(bytes!.buffer.asUint8List());
        } finally {
          image.dispose();
        }
      });

  Future<void> close(WidgetTester tester) async {
    final close = find.byKey(const ValueKey('close-storm-lantern'));
    await tester.ensureVisible(close);
    await tester.tap(close);
    await tester.pumpAndSettle();
    expect(find.byType(StormLantern), findsNothing);
    expect(tester.binding.transientCallbackCount, 0);
    await tester.pumpWidget(const SizedBox());
  }

  test(
    'glass brush memory is bounded and invalid gestures cannot alter it',
    () {
      final visual = LanternVisualState();
      for (var i = 0; i < 3000; i++) {
        visual.wipeGlass(
          Offset(220, 290 + (i % 150).toDouble()),
          Offset(340, 300 + (i % 140).toDouble()),
        );
        expect(
          visual.glassWipeCount,
          lessThanOrEqualTo(LanternVisualState.maximumWipeSamples),
        );
      }
      expect(visual.glassWipeCount, greaterThan(0));
      final count = visual.glassWipeCount, revision = visual.glassRevision;
      visual.wipeGlass(const Offset(double.nan, 0), const Offset(280, 360));
      visual.wipeGlass(
        const Offset(280, 360),
        const Offset(double.infinity, 0),
      );
      expect(visual.glassWipeCount, count);
      expect(visual.glassRevision, revision);
      expect(visual.brightness, .72);
      expect(visual.wind, .2);
      visual.clearGlass();
      expect(visual.glassCleared, true);
      expect(visual.glassWipeCount, 0);
      visual.mistGlass();
      expect(visual.glassCleared, false);
      expect(visual.glassWipeCount, 0);
    },
  );

  for (final width in [390.0, 1280.0]) {
    testWidgets(
      'glass wipe follows the rotated chimney with keyboard access at ${width.toInt()}px',
      (tester) async {
        final screenshot = await open(tester, width, reduced: true);
        await dragControl(tester, const Offset(280, 148), const Offset(65, 0));
        final render = painter(tester);
        final angle = render.motion.angle,
            wick = render.visual.brightness,
            wind = render.visual.wind;
        expect(angle.abs(), greaterThan(.05));
        expect(
          (tester.getCenter(find.byKey(const ValueKey('lantern-part-wick'))) -
                  point(tester, LanternSceneGeometry.wickCenter))
              .distance,
          lessThan(.01),
        );
        await dragControl(tester, const Offset(250, 315), const Offset(60, 95));
        expect(render.visual.glassWipeCount, greaterThan(0));
        expect(render.motion.angle, angle);
        expect(render.visual.brightness, wick);
        expect(render.visual.wind, wind);
        await tester.pumpAndSettle();
        expect(render.motion.phase, 0);
        expect(render.visual.elapsed, 0);
        expect(tester.binding.transientCallbackCount, 0);
        await capture(
          tester,
          screenshot,
          'storm-lantern-wiped-${width.toInt()}',
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        expect(render.visual.glassCleared, true);
        expect(render.visual.glassWipeCount, 0);
        expect(
          find.text('GLASS CLEAR · Left arrow restores mist'),
          findsOneWidget,
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
        await tester.pump();
        expect(render.visual.glassCleared, false);
        await tester.tap(find.byKey(const ValueKey('storm-lantern-reset')));
        await tester.pump();
        expect(render.visual.glassWipeCount, 0);
        expect(render.visual.glassCleared, false);
        expect(tester.takeException(), isNull);
        await close(tester);
      },
    );
  }

  testWidgets(
    'extinguishing smoke is finite, pauses in background, and ignition grows gradually',
    (tester) async {
      await open(tester, 1280);
      await tester.tapAt(point(tester, LanternSceneGeometry.ignitionCenter));
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 16));
      final render = painter(tester);
      expect(render.visual.hasSmoke, true);
      expect(render.visual.lightLevel, lessThan(1));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      final age = render.visual.smokeAge, light = render.visual.lightLevel;
      await tester.pump(const Duration(seconds: 20));
      expect(render.visual.smokeAge, age);
      expect(render.visual.lightLevel, light);
      expect(tester.binding.transientCallbackCount, 0);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      for (var i = 0; i < 120; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(render.visual.hasSmoke, false);
      expect(render.visual.lightLevel, 0);
      await tester.tapAt(point(tester, LanternSceneGeometry.ignitionCenter));
      await tester.pump(const Duration(milliseconds: 16));
      expect(render.visual.lightLevel, greaterThan(0));
      expect(render.visual.lightLevel, lessThan(.5));
      expect(render.visual.hasSmoke, false);
      expect(tester.takeException(), isNull);
      await close(tester);
    },
  );

  test(
    'control geometry remains invertible and in the viewport while swinging',
    () {
      final controls = [
        LanternSceneGeometry.wickCenter,
        LanternSceneGeometry.crownBounds.center,
        LanternSceneGeometry.ignitionCenter,
        const Offset(280, 148),
      ];
      for (final size in [const Size(358, 594), const Size(850, 620)]) {
        for (final angle in [
          -LanternMotion.maxAngle,
          0.0,
          LanternMotion.maxAngle,
        ]) {
          for (final control in controls) {
            final local = LanternSceneGeometry.sceneToLocal(
              control,
              size,
              angle: angle,
            );
            expect((Offset.zero & size).contains(local), true);
            expect(
              (LanternSceneGeometry.localToScene(local, size, angle: angle) -
                      control)
                  .distance,
              lessThan(1e-9),
            );
          }
        }
      }
    },
  );

  for (final width in [390.0, 1280.0]) {
    testWidgets(
      'physical controls and rotated hit regions work at ${width.toInt()}px',
      (tester) async {
        final key = await open(tester, width, reduced: true);
        expect(find.text('Storm lantern'), findsOneWidget);
        expect(find.byType(Slider), findsNothing);
        expect(painter(tester).visual.brightness, .72);
        expect(tester.takeException(), isNull);
        await capture(tester, key, 'storm-lantern-${width.toInt()}');
        await capture(tester, key, 'storm-lantern-detailed-${width.toInt()}');

        // Center drag adjusts the actual wick; it must not fling the body.
        await dragControl(
          tester,
          LanternSceneGeometry.wickCenter,
          const Offset(0, 60),
        );
        expect(painter(tester).visual.brightness, closeTo(.32, .001));
        expect(painter(tester).motion.angle, 0);
        await dragControl(
          tester,
          LanternSceneGeometry.crownBounds.center,
          const Offset(60, 0),
        );
        expect(painter(tester).visual.wind, closeTo(.6, .001));
        await tester.tapAt(point(tester, LanternSceneGeometry.ignitionCenter));
        await tester.pump();
        expect(painter(tester).visual.lightLevel, 0);

        // Tilt the body, then use the transformed control positions.
        final gesture = await tester.startGesture(
          point(tester, const Offset(280, 148)),
        );
        await gesture.moveBy(const Offset(48, 0));
        await tester.pump();
        await gesture.up();
        await tester.pump();
        final angle = painter(tester).motion.angle;
        expect(angle, lessThan(-.05));
        expect(angle.abs(), lessThanOrEqualTo(LanternMotion.maxAngle));
        final before = painter(tester).visual.brightness;
        await tester.tapAt(point(tester, LanternSceneGeometry.wickCenter));
        await tester.pump();
        expect(painter(tester).visual.brightness, closeTo(before + .15, .001));
        expect(painter(tester).motion.angle, angle);
        await tester.tapAt(point(tester, LanternSceneGeometry.ignitionCenter));
        await tester.pump();
        expect(painter(tester).visual.lightLevel, 1);
        await tester.tapAt(
          point(tester, LanternSceneGeometry.crownBounds.center),
        );
        await tester.pump();
        expect(painter(tester).visual.wind, closeTo(.85, .001));
        expect(painter(tester).motion.angle, angle);
        expect(tester.takeException(), isNull);

        await tester.tap(find.byKey(const ValueKey('storm-lantern-reset')));
        await tester.pump();
        expect(painter(tester).motion.angle, 0);
        expect(painter(tester).visual.brightness, .72);
        expect(painter(tester).visual.wind, .2);
        await close(tester);
      },
    );
  }

  testWidgets(
    'round wick turning, wheel and keyboard adjust the focused control',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        await open(tester, 1280, reduced: true);
        // Quarter turn clockwise around the drawn wheel, without a slider.
        final center = LanternSceneGeometry.wickCenter;
        final turn = await tester.startGesture(
          point(tester, center + const Offset(24, 0)),
        );
        await turn.moveTo(point(tester, center + const Offset(17, 17)));
        await turn.moveTo(point(tester, center + const Offset(0, 24)));
        await tester.pump();
        await turn.up();
        await tester.pump();
        expect(painter(tester).visual.brightness, 1);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
        await tester.pump();
        expect(painter(tester).visual.brightness, closeTo(.92, .001));
        await tester.sendEventToBinding(
          PointerScrollEvent(
            position: point(tester, center),
            scrollDelta: const Offset(0, 100),
            kind: ui.PointerDeviceKind.mouse,
          ),
        );
        await tester.pump();
        expect(painter(tester).visual.brightness, closeTo(.72, .001));
        final wickNode = tester.getSemantics(
          find.byKey(const ValueKey('lantern-part-wick')),
        );
        wickNode.owner!.performAction(wickNode.id, ui.SemanticsAction.increase);
        await tester.pump();
        expect(painter(tester).visual.brightness, closeTo(.8, .001));
        final leverNode = tester.getSemantics(
          find.byKey(const ValueKey('lantern-part-ignition')),
        );
        leverNode.owner!.performAction(leverNode.id, ui.SemanticsAction.tap);
        await tester.pump();
        expect(painter(tester).visual.lightLevel, 0);
        expect(tester.takeException(), isNull);
        await close(tester);
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets(
    'one active pointer and cancellation cannot leave a stuck control',
    (tester) async {
      await open(tester, 390, reduced: true);
      final first = await tester.startGesture(
        point(tester, const Offset(280, 148)),
        pointer: 7,
      );
      await first.moveBy(const Offset(30, 0));
      await tester.pump();
      expect(painter(tester).visual.activePart, 'handle');
      final brightness = painter(tester).visual.brightness;
      final other = await tester.startGesture(
        point(tester, LanternSceneGeometry.wickCenter),
        pointer: 8,
      );
      await other.up();
      await tester.pump();
      expect(painter(tester).visual.brightness, brightness);
      expect(painter(tester).visual.activePart, 'handle');
      await first.cancel();
      await tester.pump();
      expect(painter(tester).visual.activePart, isNull);
      expect(painter(tester).motion.velocity, 0);
      await tester.tapAt(point(tester, LanternSceneGeometry.wickCenter));
      await tester.pump();
      expect(
        painter(tester).visual.brightness,
        closeTo(brightness + .15, .001),
      );
      await close(tester);
    },
  );

  testWidgets('wick dragging does not scroll a short dialog', (tester) async {
    await open(tester, 390, height: 500, reduced: true);
    final scrollable = find
        .ancestor(of: scene, matching: find.byType(Scrollable))
        .first;
    final state = tester.state<ScrollableState>(scrollable);
    final offset = state.position.pixels;
    await dragControl(
      tester,
      LanternSceneGeometry.wickCenter,
      const Offset(0, -80),
    );
    expect(painter(tester).visual.brightness, 1);
    expect(state.position.pixels, offset);
    expect(tester.takeException(), isNull);
    await close(tester);
  });

  testWidgets(
    'background cancels held input and pauses motion without catch-up',
    (tester) async {
      await open(tester, 390);
      addTearDown(
        () => tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        ),
      );
      await tester.pump(const Duration(milliseconds: 16));
      final held = await tester.startGesture(
        point(tester, const Offset(280, 148)),
      );
      await held.moveBy(const Offset(20, 0));
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      final render = painter(tester);
      final phase = render.motion.phase,
          elapsed = render.visual.elapsed,
          angle = render.motion.angle;
      expect(render.visual.activePart, isNull);
      await tester.pump(const Duration(seconds: 30));
      expect(render.motion.phase, phase);
      expect(render.visual.elapsed, elapsed);
      expect(render.motion.angle, angle);
      expect(tester.binding.transientCallbackCount, 0);
      await held.up();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 16));
      expect(render.motion.phase - phase, closeTo(.016, .001));
      expect(render.visual.elapsed - elapsed, closeTo(.016, .001));
      await close(tester);
    },
  );

  testWidgets('hidden route and reduced motion do not run animation ticks', (
    tester,
  ) async {
    final visible = ValueNotifier(true);
    addTearDown(visible.dispose);
    await open(tester, 390, visibility: visible);
    visible.value = false;
    await tester.pump();
    final render = painter(tester);
    final phase = render.motion.phase, elapsed = render.visual.elapsed;
    await tester.pump(const Duration(seconds: 20));
    expect(render.motion.phase, phase);
    expect(render.visual.elapsed, elapsed);
    expect(tester.binding.transientCallbackCount, 0);
    await tester.pumpWidget(const SizedBox());
    await open(tester, 390, reduced: true);
    final reduced = painter(tester);
    await dragControl(
      tester,
      LanternSceneGeometry.crownBounds.center,
      const Offset(75, 0),
    );
    expect(reduced.visual.wind, closeTo(.7, .001));
    await tester.pump(const Duration(seconds: 20));
    expect(reduced.motion.phase, 0);
    expect(reduced.visual.elapsed, 0);
    expect(tester.binding.transientCallbackCount, 0);
    await close(tester);
  });

  testWidgets(
    'idle lantern restarts wind animation while the crown is still held',
    (tester) async {
      await open(tester, 1280);
      await dragControl(
        tester,
        LanternSceneGeometry.crownBounds.center,
        const Offset(-150, 0),
      );
      expect(painter(tester).visual.wind, 0);
      final phase = painter(tester).motion.phase;
      await tester.pump(const Duration(milliseconds: 16));
      expect(painter(tester).motion.phase, greaterThan(phase));
      await tester.tapAt(point(tester, LanternSceneGeometry.ignitionCenter));
      await tester.pump();
      for (
        var i = 0;
        i < 1200 && tester.binding.transientCallbackCount > 0;
        i++
      ) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(painter(tester).visual.lightLevel, 0);
      expect(painter(tester).motion.isMoving, false);
      expect(tester.binding.transientCallbackCount, 0);
      final start = point(tester, LanternSceneGeometry.crownBounds.center);
      final end = point(
        tester,
        LanternSceneGeometry.crownBounds.center + const Offset(60, 0),
      );
      final held = await tester.startGesture(start);
      try {
        await held.moveTo(end, timeStamp: const Duration(milliseconds: 100));
        await tester.pump();
        expect(painter(tester).visual.wind, closeTo(.4, .001));
        expect(painter(tester).visual.activePart, 'crown');
        final idlePhase = painter(tester).motion.phase;
        final heldAngle = painter(tester).motion.angle;
        await tester.pump(const Duration(milliseconds: 16));
        await tester.pump(const Duration(milliseconds: 16));
        expect(
          painter(tester).motion.phase,
          greaterThan(idlePhase),
          reason: 'Wind must animate immediately while adjusting the crown, not only after releasing it.',
        );
        expect(
          painter(tester).motion.angle,
          heldAngle,
          reason: 'The user still holds the lamp while the air clock resumes.',
        );
      } finally {
        await held.up();
      }
      await close(tester);
    },
  );

  testWidgets('detailed metal glass flame renderer produces a stable preview', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final repaint = ValueNotifier(0);
    addTearDown(repaint.dispose);
    final key = GlobalKey();
    final motion = LanternMotion();
    final visual = LanternVisualState()..reducedMotion = true;
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        home: Scaffold(
          body: Center(
            child: RepaintBoundary(
              key: key,
              child: SizedBox(
                width: 560,
                height: 640,
                child: CustomPaint(
                  painter: HighFidelityLanternPainter(
                    motion: motion,
                    visual: visual,
                    repaint: repaint,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    await capture(tester, key, 'storm-lantern-detailed');
    visual.reducedMotion = false;
    visual.wind = .85;
    motion.nudge(1.4);
    for (var frame = 0; frame < 20; frame++) {
      motion.advance(1 / 24, visual.wind);
      visual.elapsed = motion.phase;
      visual.brightness = .35 + frame / 40;
      repaint.value++;
      await tester.pump();
      expect(tester.takeException(), isNull);
      await capture(
        tester,
        key,
        'lantern-motion/frame-${frame.toString().padLeft(3, '0')}',
      );
    }
    visual.clearGlass();
    visual.brightness = .72;
    visual.lightLevel = .15;
    visual.smokeAge = double.infinity;
    motion.angle = .16;
    repaint.value++;
    await tester.pump();
    await capture(tester, key, 'storm-lantern-igniting');
    visual.lightLevel = .025;
    visual.smokeAge = .36;
    repaint.value++;
    await tester.pump();
    await capture(tester, key, 'storm-lantern-extinguishing');
    visual.lightLevel = 1;
    visual.smokeAge = double.infinity;
    visual.mistGlass();
    visual.wipeGlass(const Offset(250, 310), const Offset(305, 420));
    repaint.value++;
    await tester.pump();
    await capture(tester, key, 'storm-lantern-glass-detail');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
