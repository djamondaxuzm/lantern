import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import '../domain/lantern_motion.dart';
import 'ui_components.dart';

Future<void> showStormLanternDialog(BuildContext context) =>
    showDialog<void>(context: context, builder: (_) => const StormLantern());

/// A self-contained diversion: no persistence, network calls, or app controller.
class StormLantern extends StatefulWidget {
  const StormLantern({super.key});
  @override
  State<StormLantern> createState() => _StormLanternState();
}

class _StormLanternState extends State<StormLantern>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  final _motion = LanternMotion();
  final _paint = ValueNotifier<int>(0);
  late final Ticker _ticker;
  Duration? _lastFrame;
  double _brightness = .8, _wind = .2;
  bool _lit = true, _dragging = false, _reducedMotion = false;
  bool _visible = true, _foreground = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _foreground =
        WidgetsBinding.instance.lifecycleState == null ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    _ticker = createTicker(_tick);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reducedMotion = MediaQuery.disableAnimationsOf(context);
    _visible = TickerMode.of(context);
    _reconcileTicker();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _reconcileTicker();
  }

  void _reconcileTicker() {
    final active =
        _foreground &&
        _visible &&
        !_reducedMotion &&
        !_dragging &&
        (_wind > 0 || _motion.isMoving);
    if (active && !_ticker.isActive) {
      _lastFrame = null;
      _ticker.start();
    } else if (!active && _ticker.isActive) {
      _ticker.stop();
      _lastFrame = null;
    }
  }

  void _tick(Duration elapsed) {
    final previous = _lastFrame;
    _lastFrame = elapsed;
    if (previous == null) return;
    _motion.advance((elapsed - previous).inMicroseconds / 1000000, _wind);
    _paint.value++;
    _reconcileTicker();
  }

  void _nudge(double direction) {
    if (_reducedMotion) {
      _motion.drag(direction * 30, 180);
    } else {
      _motion.nudge(-direction * 1.1);
    }
    _paint.value++;
    _reconcileTicker();
  }

  void _reset() {
    _motion.reset();
    setState(() {
      _brightness = .8;
      _wind = .2;
      _lit = true;
    });
    _paint.value++;
    _reconcileTicker();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _ticker.dispose();
    _paint.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Dialog(
    backgroundColor: canvas,
    insetPadding: const EdgeInsets.all(16),
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 780, maxHeight: 810),
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(22),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Expanded(
                  child: Text(
                    'Storm lantern',
                    style: TextStyle(
                      color: ink,
                      fontSize: 23,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                IconButton(
                  key: const ValueKey('close-storm-lantern'),
                  tooltip: 'Close lantern',
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
            const Text(
              'A small light. A moment to play.',
              style: TextStyle(color: muted, fontSize: 13),
            ),
            const SizedBox(height: 18),
            LayoutBuilder(
              builder: (context, constraints) {
                final wide = constraints.maxWidth >= 620;
                final scene = _scene(wide ? 385 : 300);
                final controls = _controls();
                return wide
                    ? Row(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          Expanded(flex: 6, child: scene),
                          const SizedBox(width: 24),
                          Expanded(flex: 4, child: controls),
                        ],
                      )
                    : Column(
                        children: [scene, const SizedBox(height: 18), controls],
                      );
              },
            ),
          ],
        ),
      ),
    ),
  );

  Widget _scene(double height) => Column(
    children: [
      ClipRRect(
        borderRadius: BorderRadius.circular(20),
        child: SizedBox(
          height: height,
          width: double.infinity,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final extent = height * .65;
              return Semantics(
                label: 'Interactive storm lantern. Drag sideways to swing.',
                onIncrease: () => _nudge(1),
                onDecrease: () => _nudge(-1),
                child: GestureDetector(
                  key: const ValueKey('storm-lantern-scene'),
                  behavior: HitTestBehavior.opaque,
                  onPanStart: (_) {
                    _dragging = true;
                    _reconcileTicker();
                  },
                  onPanUpdate: (details) {
                    _motion.drag(details.delta.dx, extent);
                    _paint.value++;
                  },
                  onPanEnd: (details) {
                    _dragging = false;
                    _motion.release(
                      _reducedMotion ? 0 : details.velocity.pixelsPerSecond.dx,
                      extent,
                    );
                    _reconcileTicker();
                  },
                  onPanCancel: () {
                    _dragging = false;
                    _reconcileTicker();
                  },
                  child: CustomPaint(
                    painter: StormLanternPainter(
                      motion: _motion,
                      repaint: _paint,
                      brightness: _lit ? _brightness : 0,
                      wind: _reducedMotion ? 0 : _wind,
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
      const SizedBox(height: 10),
      Text(
        _reducedMotion
            ? 'Drag to position · Motion effects are paused'
            : 'Drag to swing · Try a little wind',
        textAlign: TextAlign.center,
        style: const TextStyle(color: muted, fontSize: 12),
      ),
    ],
  );

  Widget _controls() => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      SwitchListTile.adaptive(
        key: const ValueKey('storm-lantern-power'),
        contentPadding: EdgeInsets.zero,
        title: const Text('Light'),
        subtitle: Text(_lit ? 'Lit' : 'Unlit'),
        value: _lit,
        onChanged: (value) => setState(() => _lit = value),
      ),
      const SizedBox(height: 6),
      Row(
        children: [
          const Expanded(child: Text('Brightness')),
          Text(
            '${(_brightness * 100).round()}%',
            style: const TextStyle(color: muted),
          ),
        ],
      ),
      Slider(
        key: const ValueKey('storm-lantern-brightness'),
        value: _brightness,
        min: .1,
        max: 1,
        label: '${(_brightness * 100).round()}%',
        onChanged: (value) => setState(() => _brightness = value),
      ),
      const SizedBox(height: 8),
      Row(
        children: [
          const Expanded(child: Text('Wind')),
          Text(
            _reducedMotion ? 'Paused' : '${(_wind * 100).round()}%',
            style: const TextStyle(color: muted),
          ),
        ],
      ),
      Slider(
        key: const ValueKey('storm-lantern-wind'),
        value: _wind,
        label: '${(_wind * 100).round()}%',
        onChanged: _reducedMotion
            ? null
            : (value) {
                setState(() => _wind = value);
                _reconcileTicker();
              },
      ),
      const SizedBox(height: 8),
      Wrap(
        alignment: WrapAlignment.center,
        spacing: 8,
        runSpacing: 8,
        children: [
          IconButton.outlined(
            key: const ValueKey('storm-lantern-left'),
            tooltip: 'Swing left',
            onPressed: () => _nudge(-1),
            icon: const Icon(Icons.west, size: 19),
          ),
          IconButton.outlined(
            key: const ValueKey('storm-lantern-right'),
            tooltip: 'Swing right',
            onPressed: () => _nudge(1),
            icon: const Icon(Icons.east, size: 19),
          ),
          TextButton.icon(
            key: const ValueKey('storm-lantern-reset'),
            onPressed: _reset,
            icon: const Icon(Icons.restart_alt, size: 19),
            label: const Text('Reset'),
          ),
        ],
      ),
    ],
  );
}

/// Repaints directly on motion ticks; the surrounding dialog is not rebuilt.
class StormLanternPainter extends CustomPainter {
  StormLanternPainter({
    required this.motion,
    required Listenable repaint,
    required this.brightness,
    required this.wind,
  }) : super(repaint: repaint);
  final LanternMotion motion;
  final double brightness, wind;

  @override
  void paint(Canvas canvas, Size size) {
    final background = Offset.zero & size;
    canvas.drawRect(
      background,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFF122C37), Color(0xFF07161F)],
        ).createShader(background),
    );
    // Fixed specks give the scene depth without another animation or asset.
    for (var i = 0; i < 22; i++) {
      final x = ((i * 73 + 19) % 277) / 277 * size.width;
      final y = ((i * 47 + 13) % 173) / 210 * size.height;
      canvas.drawCircle(
        Offset(x, y),
        i % 3 == 0 ? 1 : .5,
        Paint()..color = const Color(0xFFB7CDC8).withValues(alpha: .16),
      );
    }
    final scale = math.min(size.width / 420, size.height / 365);
    if (brightness > 0) {
      final glow = Rect.fromCenter(
        center: Offset(
          size.width / 2 - math.sin(motion.angle) * 160 * scale,
          size.height * .88,
        ),
        width: 260 * scale,
        height: 50 * scale,
      );
      canvas.drawOval(
        glow,
        Paint()
          ..shader = RadialGradient(
            colors: [
              const Color(0xFFFFCF72).withValues(alpha: .13 * brightness),
              const Color(0x00FFCF72),
            ],
          ).createShader(glow),
      );
    }
    canvas.save();
    canvas.translate(size.width / 2, 25 * scale);
    canvas.scale(scale);
    canvas.rotate(motion.angle);
    final metal = Paint()..color = const Color(0xFF264751);
    final edge = Paint()
      ..color = const Color(0xFF779399)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3;
    final dark = Paint()..color = const Color(0xFF10252F);
    // Hanging ring and bail.
    canvas.drawCircle(
      Offset.zero,
      7,
      Paint()
        ..color = const Color(0xFF8AA2A5)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3,
    );
    final handle = Path()
      ..moveTo(-48, 128)
      ..cubicTo(-86, 64, -43, 4, 0, 8)
      ..cubicTo(43, 4, 86, 64, 48, 128);
    canvas.drawPath(
      handle,
      Paint()
        ..color = const Color(0xFF10232C)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 9,
    );
    canvas.drawPath(handle, edge..strokeWidth = 3);
    // Warm halo belongs to the lamp, so it follows the swing.
    if (brightness > 0) {
      final halo = Rect.fromCircle(center: const Offset(0, 193), radius: 128);
      canvas.drawCircle(
        const Offset(0, 193),
        128,
        Paint()
          ..shader = RadialGradient(
            colors: [
              const Color(0xFFFFC45B).withValues(alpha: .22 * brightness),
              const Color(0x00FFB847),
            ],
          ).createShader(halo),
      );
    }
    final glass = Path()
      ..moveTo(-29, 116)
      ..cubicTo(-30, 141, -50, 161, -49, 212)
      ..quadraticBezierTo(-46, 245, -35, 248)
      ..lineTo(35, 248)
      ..quadraticBezierTo(46, 245, 49, 212)
      ..cubicTo(50, 161, 30, 141, 29, 116)
      ..close();
    final glassRect = const Rect.fromLTRB(-52, 112, 52, 250);
    canvas.drawPath(
      glass,
      Paint()
        ..shader = LinearGradient(
          colors: [
            const Color(0xFF42636A).withValues(alpha: .55),
            Color.lerp(
              const Color(0xFF243D43),
              const Color(0xFFA57A3E),
              brightness,
            )!.withValues(alpha: .5),
            const Color(0xFF15313B).withValues(alpha: .8),
          ],
        ).createShader(glassRect),
    );
    canvas.drawPath(
      glass,
      Paint()
        ..color = const Color(0xFFB9D3CA).withValues(alpha: .35)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.3,
    );
    canvas.drawPath(
      Path()
        ..moveTo(-22, 137)
        ..quadraticBezierTo(-40, 176, -36, 218),
      Paint()
        ..color = const Color(0xFFDAEAE0).withValues(alpha: .22)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 5
        ..strokeCap = StrokeCap.round,
    );
    // Burner, wick and small layered flame.
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTRB(-21, 231, 21, 242),
        const Radius.circular(4),
      ),
      Paint()..color = const Color(0xFFBC985C),
    );
    canvas.drawRect(const Rect.fromLTRB(-4, 220, 4, 234), dark);
    if (brightness > 0) {
      final flicker = math.sin(motion.phase * 8) * wind * 3;
      final top = 190 - brightness * 26;
      final flame = Path()
        ..moveTo(0, 230)
        ..cubicTo(-25, 219, -17, 201, flicker, top)
        ..cubicTo(4 + flicker, 198, 25, 213, 0, 230)
        ..close();
      canvas.drawPath(
        flame,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [const Color(0xFFFFD880), const Color(0xFFF48F37)],
          ).createShader(Rect.fromLTRB(-23, top, 23, 231)),
      );
      canvas.drawPath(
        Path()
          ..moveTo(0, 228)
          ..quadraticBezierTo(-10, 220, 0, 202)
          ..quadraticBezierTo(11, 220, 0, 228),
        Paint()..color = const Color(0xFFFFF3C5),
      );
    }
    // Outer protective frame and collar.
    for (final side in [-1.0, 1.0]) {
      final frame = Path()
        ..moveTo(side * 40, 116)
        ..cubicTo(side * 75, 157, side * 66, 220, side * 47, 252);
      canvas.drawPath(
        frame,
        Paint()
          ..color = const Color(0xFF142C36)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 13
          ..strokeCap = StrokeCap.round,
      );
      canvas.drawPath(
        frame,
        Paint()
          ..color = const Color(0xFF57767C)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3
          ..strokeCap = StrokeCap.round,
      );
    }
    final cap = Path()
      ..moveTo(-50, 119)
      ..lineTo(-43, 105)
      ..lineTo(-25, 96)
      ..lineTo(-21, 80)
      ..lineTo(21, 80)
      ..lineTo(25, 96)
      ..lineTo(43, 105)
      ..lineTo(50, 119)
      ..close();
    canvas.drawPath(cap, metal);
    canvas.drawPath(cap, edge..strokeWidth = 2);
    for (var x = -13.0; x <= 13; x += 13) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(x - 2, 84, 4, 10),
          const Radius.circular(2),
        ),
        dark,
      );
    }
    canvas.drawLine(
      const Offset(-38, 107),
      const Offset(38, 107),
      edge..strokeWidth = 1,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTRB(-54, 245, 54, 262),
        const Radius.circular(7),
      ),
      metal,
    );
    final tank = Path()
      ..moveTo(-45, 260)
      ..quadraticBezierTo(-65, 276, -57, 291)
      ..lineTo(57, 291)
      ..quadraticBezierTo(65, 276, 45, 260)
      ..close();
    canvas.drawPath(
      tank,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF42636B), Color(0xFF203E48), Color(0xFF122B36)],
        ).createShader(const Rect.fromLTRB(-60, 260, 60, 295)),
    );
    canvas.drawPath(tank, edge..strokeWidth = 2);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTRB(-63, 289, 63, 300),
        const Radius.circular(5),
      ),
      metal,
    );
    canvas.drawLine(
      const Offset(-53, 294),
      const Offset(53, 294),
      edge..strokeWidth = 1,
    );
    canvas.drawCircle(
      const Offset(52, 269),
      8,
      Paint()..color = const Color(0xFF80918A),
    );
    canvas.drawCircle(const Offset(52, 269), 3, dark);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTRB(-17, 270, 17, 283),
        const Radius.circular(3),
      ),
      Paint()..color = const Color(0xFFB89A63),
    );
    canvas.drawLine(
      const Offset(-10, 276),
      const Offset(10, 276),
      Paint()
        ..color = const Color(0xFF6C603F)
        ..strokeWidth = 1.5,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(StormLanternPainter oldDelegate) =>
      oldDelegate.motion != motion ||
      oldDelegate.brightness != brightness ||
      oldDelegate.wind != wind;
}
