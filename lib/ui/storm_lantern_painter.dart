import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../domain/lantern_motion.dart';

/// Updated by controls and the frame ticker, without rebuilding the dialog.
class LanternVisualState {
  double brightness = .72, wind = .2, lightLevel = 1, elapsed = 0;
  bool reducedMotion = false;
  String? activePart, hoverPart, focusPart;
  static const smokeDuration = 1.6;
  static const maximumWipeSamples = 48;
  static const glassBrushRadius = 23.0;
  double smokeAge = double.infinity;
  bool get hasSmoke => smokeAge >= 0 && smokeAge < smokeDuration;
  final List<Offset> _glassWipes = [];
  bool glassCleared = false;
  int glassRevision = 0;
  int get glassWipeCount => _glassWipes.length;
  Iterable<Offset> get glassWipes => _glassWipes;

  void wipeGlass(Offset from, Offset to) {
    if (glassCleared ||
        !from.dx.isFinite ||
        !from.dy.isFinite ||
        !to.dx.isFinite ||
        !to.dy.isFinite)
      return;
    final distance = (to - from).distance;
    if (!distance.isFinite) return;
    final steps = (distance / 12).ceil().clamp(1, 24);
    var added = false;
    final bounds = LanternSceneGeometry.glassBounds.inflate(glassBrushRadius);
    for (var i = 0; i <= steps; i++) {
      final point = Offset.lerp(from, to, i / steps)!;
      if (!bounds.contains(point)) continue;
      if (_glassWipes.isNotEmpty &&
          (point - _glassWipes.last).distanceSquared < 16)
        continue;
      _glassWipes.add(point);
      added = true;
    }
    if (_glassWipes.length > maximumWipeSamples) {
      _glassWipes.removeRange(0, _glassWipes.length - maximumWipeSamples);
    }
    if (added) glassRevision++;
  }

  void clearGlass() {
    _glassWipes.clear();
    glassCleared = true;
    glassRevision++;
  }

  void mistGlass() {
    _glassWipes.clear();
    glassCleared = false;
    glassRevision++;
  }
}

abstract final class LanternSceneGeometry {
  static const logicalSize = Size(560, 640);
  static const pivot = Offset(280, 74);
  static const wickCenter = Offset(366, 470);
  static const crownBounds = Rect.fromLTWH(230, 195.5, 100, 45);
  static const ignitionCenter = Offset(210, 490);
  static const glassBounds = Rect.fromLTRB(202, 274, 358, 458);
  static const bodyBounds = Rect.fromLTRB(180, 75, 385, 550);
  static const handleBounds = Rect.fromLTRB(180, 75, 380, 270);
  // Extra room retains the complete body and controls at maximum swing.
  static double scaleFor(Size viewport) =>
      math.max(0, math.min(viewport.width / 680, viewport.height / 690));
  static Offset _origin(Size size) {
    final s = scaleFor(size);
    return Offset((size.width - 560 * s) / 2, (size.height - 640 * s) / 2);
  }

  static Offset _rotate(Offset v, double angle) {
    final c = math.cos(angle), s = math.sin(angle);
    return Offset(v.dx * c - v.dy * s, v.dx * s + v.dy * c);
  }

  static Offset sceneToLocal(Offset scene, Size viewport, {double angle = 0}) =>
      _origin(viewport) +
      (pivot + _rotate(scene - pivot, angle)) * scaleFor(viewport);
  static Offset localToScene(Offset local, Size viewport, {double angle = 0}) {
    final s = scaleFor(viewport);
    if (s <= 0) return pivot;
    return pivot + _rotate((local - _origin(viewport)) / s - pivot, -angle);
  }
}

class HighFidelityLanternPainter extends CustomPainter {
  HighFidelityLanternPainter({
    required this.motion,
    required this.visual,
    required Listenable repaint,
  }) : super(repaint: repaint);
  final LanternMotion motion;
  final LanternVisualState visual;
  static const _dark = Color(0xFF101C21), _pale = Color(0xFFCFD5C7);
  static const _gold = Color(0xFFE7BB70), _amber = Color(0xFFFFAD42);
  static const _glassBounds = LanternSceneGeometry.glassBounds;
  static final _handle = Path()
    ..moveTo(197, 274)
    ..cubicTo(175, 239, 178, 179, 185, 134)
    ..cubicTo(191, 94, 223, 77, 280, 74)
    ..cubicTo(337, 77, 369, 94, 375, 134)
    ..cubicTo(382, 179, 385, 239, 363, 274);
  static final _glass = Path()
    ..moveTo(222, 276)
    ..cubicTo(219, 310, 200, 331, 203, 371)
    ..cubicTo(203, 416, 218, 445, 241, 452)
    ..quadraticBezierTo(280, 463, 319, 452)
    ..cubicTo(342, 445, 357, 416, 357, 371)
    ..cubicTo(360, 331, 341, 310, 338, 276)
    ..close();
  static final _roof = Path()
    ..moveTo(189, 270)
    ..cubicTo(206, 260, 209, 247, 230, 239)
    ..quadraticBezierTo(280, 226, 330, 239)
    ..cubicTo(351, 247, 354, 260, 371, 270)
    ..lineTo(370, 280)
    ..quadraticBezierTo(280, 295, 190, 280)
    ..close();
  static final _tank = Path()
    ..moveTo(196, 482)
    ..cubicTo(196, 461, 222, 453, 280, 453)
    ..cubicTo(338, 453, 364, 461, 364, 482)
    ..lineTo(359, 524)
    ..cubicTo(355, 544, 324, 551, 280, 552)
    ..cubicTo(236, 551, 205, 544, 201, 524)
    ..close();

  static final _rearBars = Path()
    ..moveTo(228, 272)
    ..lineTo(215, 426)
    ..quadraticBezierTo(222, 457, 242, 468)
    ..moveTo(332, 272)
    ..lineTo(345, 426)
    ..quadraticBezierTo(338, 457, 318, 468);
  static final _glassLeft = Path()
    ..moveTo(229, 291)
    ..cubicTo(225, 320, 213, 341, 216, 374)
    ..cubicTo(216, 405, 223, 423, 229, 431);
  static final _glassRight = Path()
    ..moveTo(332, 302)
    ..cubicTo(342, 331, 347, 351, 345, 381)
    ..quadraticBezierTo(345, 412, 335, 429);
  static final _burnerFrame = Path()
    ..moveTo(252, 447)
    ..lineTo(261, 433)
    ..lineTo(270, 430)
    ..lineTo(290, 430)
    ..lineTo(299, 433)
    ..lineTo(308, 447)
    ..close();
  static final _tankShine = Path()
    ..moveTo(237, 468)
    ..cubicTo(226, 493, 229, 524, 243, 540);
  static final _frontBars = Path()
    ..moveTo(207, 267)
    ..cubicTo(195, 300, 191, 338, 191, 388)
    ..cubicTo(192, 421, 203, 450, 218, 474)
    ..moveTo(353, 267)
    ..cubicTo(365, 300, 369, 338, 369, 388)
    ..cubicTo(368, 421, 357, 450, 342, 474);
  static final _warmCage = Path()
    ..moveTo(199, 354)
    ..quadraticBezierTo(195, 417, 220, 464)
    ..moveTo(361, 354)
    ..quadraticBezierTo(365, 417, 340, 464);
  static final _guard = Path()
    ..moveTo(195, 385)
    ..cubicTo(239, 414, 321, 414, 365, 385);
  static final _glassLeftSoft = _glassLeft.shift(const Offset(7, 0));
  static final _frontBarsSheen = _frontBars.shift(const Offset(-1.2, 0));
  static final _guardSheen = _guard.shift(const Offset(0, -.6));
  static Path _machining(bool light) {
    final path = Path();
    for (var i = 0; i < 21; i++) {
      if (i.isEven != light) continue;
      final y = 484 + i * 2.5;
      path.moveTo(205, y);
      path.lineTo(356, y + .6);
    }
    return path;
  }

  static final _machiningLight = _machining(true);
  static final _machiningDark = _machining(false);
  static final _roofRidges = () {
    final path = Path();
    for (var i = 0; i < 9; i++) {
      path.addArc(
        Rect.fromLTWH(198 + i * 2.5, 239 + i * 3.8, 164 - i * 5, 30),
        0,
        math.pi,
      );
    }
    return path;
  }();
  static final _dialTeeth = () {
    final path = Path();
    for (var i = 0; i < 32; i++) {
      final a = i * math.pi * 2 / 32, d = Offset(math.cos(a), math.sin(a));
      path.moveTo(d.dx * 18.5, d.dy * 18.5);
      path.lineTo(d.dx * 21, d.dy * 21);
    }
    return path;
  }();
  static final _dialTicks = () {
    final path = Path();
    for (var i = 0; i <= 6; i++) {
      final a = -math.pi * .75 + i * math.pi * 1.5 / 6 - math.pi / 2,
          d = Offset(math.cos(a), math.sin(a));
      final start = LanternSceneGeometry.wickCenter + d * 25.5;
      final end = LanternSceneGeometry.wickCenter + d * 28;
      path.moveTo(start.dx, start.dy);
      path.lineTo(end.dx, end.dy);
    }
    return path;
  }();
  static final _crownTeeth = () {
    final path = Path();
    for (var i = 0; i < 15; i++) {
      final a = .15 + i / 14 * (math.pi - .3),
          x = 280 + math.cos(a) * 48,
          y = 208 + math.sin(a) * 12;
      path.moveTo(x, y - 2);
      path.lineTo(x, y + 1.5);
    }
    return path;
  }();

  int _maskRevision = -1;
  Path _condensationMask = Path();
  Path get _fogMask {
    if (_maskRevision == visual.glassRevision) return _condensationMask;
    _maskRevision = visual.glassRevision;
    if (visual.glassCleared) {
      _condensationMask = Path();
    } else if (visual.glassWipeCount == 0) {
      _condensationMask = _glass;
    } else {
      final cleared = Path();
      for (final point in visual.glassWipes) {
        cleared.addOval(
          Rect.fromCircle(
            center: point,
            radius: LanternVisualState.glassBrushRadius,
          ),
        );
      }
      // Rebuild the bounded wipe mask only when the finger actually moves.
      _condensationMask = Path.combine(
        PathOperation.difference,
        _glass,
        cleared,
      );
    }
    return _condensationMask;
  }

  Offset get _lightPosition {
    const distance = 410.0 - 74;
    return Offset(
      280 - math.sin(motion.angle) * distance,
      74 + math.cos(motion.angle) * distance,
    );
  }

  double get _time => visual.reducedMotion ? 0 : visual.elapsed;
  double get _level => visual.lightLevel.clamp(0.0, 1.0);
  double get _wick => visual.brightness.clamp(0.0, 1.0);
  double get _power => _level * (.14 + _wick * .86);
  double get _wind =>
      visual.reducedMotion ? 0 : motion.smoothedWind.clamp(0.0, 1.0);
  Color _alpha(Color color, double value) =>
      color.withValues(alpha: value.clamp(0.0, 1.0));
  Paint _fill(Color color) => Paint()..color = color;
  Paint _line(Color color, double width) => Paint()
    ..color = color
    ..style = PaintingStyle.stroke
    ..strokeWidth = width
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round;
  static final Map<int, List<double>> _evenStops = {};

  // Explicitly opt in only immutable palettes. Resize variants are bounded;
  // flame/light gradients keep their per-frame colors and never enter this cache.
  static final Map<(Rect, bool, List<Color>, List<double>?), ui.Shader>
  _fixedLinearShaders = {};
  static final _vignetteShader = ui.Gradient.radial(
    const Offset(280, 330),
    390,
    const [Color(0x00000000), Color(0x00000000), Color(0xAB03090E)],
    const [0, .52, 1],
  );

  Paint _linear(
    Rect r,
    List<Color> colors, {
    bool vertical = false,
    List<double>? stops,
    bool cache = false,
  }) {
    final key = (r, vertical, colors, stops);
    var shader = cache ? _fixedLinearShaders[key] : null;
    if (shader == null) {
      shader = ui.Gradient.linear(
        vertical ? r.topCenter : r.centerLeft,
        vertical ? r.bottomCenter : r.centerRight,
        colors,
        stops ??
            _evenStops.putIfAbsent(
              colors.length,
              () => List<double>.generate(
                colors.length,
                (index) => index / (colors.length - 1),
                growable: false,
              ),
            ),
      );
      if (cache && _fixedLinearShaders.length < 24) {
        _fixedLinearShaders[key] = shader;
      }
    }
    return Paint()..shader = shader;
  }

  // Immutable shaders can be shared, but callers get a fresh Paint because
  // stroke/fill state is changed for cage bars. The cap prevents accidental
  // growth if a future detail introduces continuously varying rectangles.
  static final Map<(Rect, bool), ui.Shader> _metalShaders = {};
  Paint _metal(Rect r, {bool brass = false}) {
    final key = (r, brass);
    var shader = _metalShaders[key];
    if (shader == null) {
      shader = ui.Gradient.linear(
        r.centerLeft,
        r.centerRight,
        brass
            ? const [
                Color(0xFF382A20),
                Color(0xFF9E7846),
                Color(0xFFF0D898),
                Color(0xFF987344),
                Color(0xFF3E2D20),
              ]
            : const [
                Color(0xFF101C21),
                Color(0xFF435A60),
                Color(0xFFAFBDB8),
                Color(0xFF4C6367),
                Color(0xFF17262B),
              ],
        const [0, .23, .43, .64, 1],
      );
      if (_metalShaders.length < 96) _metalShaders[key] = shader;
    }
    return Paint()..shader = shader;
  }

  void _blur(
    Canvas c,
    Offset center,
    double radius,
    Color color,
    double opacity,
    double sigma,
  ) {
    if (opacity <= .001) return;
    c.drawCircle(
      center,
      radius,
      _fill(_alpha(color, opacity))
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, sigma),
    );
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty || !size.width.isFinite || !size.height.isFinite) return;
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    canvas.drawRect(Offset.zero & size, _fill(const Color(0xFF080F16)));
    final scale = LanternSceneGeometry.scaleFor(size);
    if (scale <= 0) {
      canvas.restore();
      return;
    }
    final origin = Offset(
      (size.width - 560 * scale) / 2,
      (size.height - 640 * scale) / 2,
    );
    // Fill the complete visible area in scene coordinates, including the
    // extra room on wide/tall windows. Object geometry stays unchanged.
    final viewport = Rect.fromLTWH(
      -origin.dx / scale,
      -origin.dy / scale,
      size.width / scale,
      size.height / scale,
    );
    canvas.translate(origin.dx, origin.dy);
    canvas.scale(scale);
    _weather(canvas, viewport);
    _floor(canvas, viewport);
    canvas.drawLine(
      Offset(280, viewport.top - 2),
      const Offset(280, 55),
      _line(const Color(0xFF111B22), 4),
    );
    canvas.drawLine(
      Offset(279, viewport.top - 2),
      const Offset(279, 55),
      _line(const Color(0xFF62717B), 1),
    );
    canvas.drawArc(
      const Rect.fromLTWH(272, 49, 16, 23),
      -.7,
      5.1,
      false,
      _line(const Color(0xFF82908C), 3),
    );
    canvas.save();
    canvas.translate(280, 74);
    canvas.rotate(motion.angle);
    canvas.translate(-280, -74);
    _rearFrame(canvas);
    _glassAndFire(canvas);
    _burner(canvas);
    _tankAndFeet(canvas);
    _cage(canvas);
    _capAndCrown(canvas);
    _wickDial(canvas);
    _ignition(canvas);
    _interactionHighlight(canvas);
    canvas.restore();
    _foregroundWeather(canvas, viewport);
    canvas.restore();
  }

  void _weather(Canvas c, Rect viewport) {
    final rect = viewport.inflate(.5);
    c.drawRect(
      rect,
      _linear(
        rect,
        const [Color(0xFF101B28), Color(0xFF182A36), Color(0xFF0A161E)],
        vertical: true,
        cache: true,
      ),
    );
    final cloudPaint = _fill(const Color(0x0B677B86))
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 24);
    for (var i = 0; i < 4; i++) {
      final drift = math.sin(_time * .025 + i * 1.7) * 16;
      c.drawOval(
        Rect.fromCenter(
          center: Offset(90 + i * 133 + drift, 144 + math.sin(i * 2.2) * 58),
          width: 255,
          height: 128,
        ),
        cloudPaint,
      );
    }
    _blur(c, _lightPosition, 115, _amber, _power * .10, 64);
    final rainBounds = viewport.inflate(60);
    final rainPaint = _line(
      _alpha(const Color(0xFFBAD4DD), .018 + _wind * .075),
      .65,
    );
    for (var i = 0; i < 42; i++) {
      final y =
          ((i * 79.7 + _time * (80 + (i % 7) * 13)) % rainBounds.height) +
          rainBounds.top;
      final x =
          ((i * 137.9 +
                  17 -
                  (visual.reducedMotion ? 0 : motion.windTravel) * 17) %
              rainBounds.width) +
          rainBounds.left;
      c.drawLine(
        Offset(x, y),
        Offset(x - 3 - _wind * 11, y + 9 + (i % 5) * 4),
        rainPaint,
      );
    }
    c.drawRect(rect, Paint()..shader = _vignetteShader);
  }

  void _floor(Canvas c, Rect viewport) {
    c.drawRect(
      Rect.fromLTRB(
        viewport.left - .5,
        555,
        viewport.right + .5,
        math.max(665, viewport.bottom + .5),
      ),
      _linear(
        const Rect.fromLTWH(0, 555, 560, 110),
        const [Color(0x000A1319), Color(0xFF060E14)],
        vertical: true,
        cache: true,
      ),
    );
    c.drawOval(
      const Rect.fromLTWH(150, 550, 260, 37),
      _fill(const Color(0xA8000408))
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 12),
    );
    final reflectedX = _lightPosition.dx;
    c.drawOval(
      Rect.fromCenter(center: Offset(reflectedX, 570), width: 204, height: 22),
      _fill(_alpha(_amber, _power * .11))
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 15),
    );
    for (var i = 0; i < 8; i++) {
      final width = 95.0 - i * 8;
      c.drawLine(
        Offset(reflectedX - width, 577 + i * 4.2),
        Offset(reflectedX + width, 577 + i * 4.2),
        _line(_alpha(_gold, _power * .025 * (1 - i / 9)), .7),
      );
    }
  }

  void _rearFrame(Canvas c) {
    c.drawPath(_handle, _line(const Color(0xFF050C12), 10));
    c.drawPath(
      _handle,
      _metal(const Rect.fromLTRB(178, 74, 382, 275))
        ..style = PaintingStyle.stroke
        ..strokeWidth = 5.5
        ..strokeCap = StrokeCap.round,
    );
    c.drawPath(_handle, _line(_alpha(_pale, .16), 1));
    c.drawCircle(
      const Offset(280, 76),
      4.5,
      _metal(const Rect.fromLTWH(275, 71, 10, 10)),
    );
    final bars = _rearBars;
    c.drawPath(bars, _line(const Color(0xFF19292D), 7));
    c.drawOval(
      const Rect.fromLTWH(215, 440, 130, 25),
      _fill(const Color(0xFF0B171A)),
    );
  }

  void _glassAndFire(Canvas c) {
    c.drawPath(
      _glass,
      _linear(
        _glassBounds,
        const [
          Color(0xA6163035),
          Color(0x5C789085),
          Color(0x292D3B32),
          Color(0x70121E22),
          Color(0xB53F5556),
        ],
        stops: const [0, .13, .34, .75, 1],
        cache: true,
      ),
    );
    c.save();
    c.clipPath(_glass);
    if (_level > .002) {
      final pulse = visual.reducedMotion ? 1.0 : motion.glowPulse;
      c.drawRect(
        _glassBounds,
        Paint()
          ..shader = ui.Gradient.radial(
            const Offset(280, 410),
            142,
            [
              _alpha(const Color(0xFFFFCB72), _power * .48 * pulse),
              _alpha(const Color(0xFFCE721D), _power * .20),
              const Color(0x004D2410),
            ],
            const [0, .48, 1],
          ),
      );
      _blur(c, const Offset(280, 402), 29, _amber, _power * .40, 23);
      _flame(c);
      if (!visual.reducedMotion) {
        for (var i = 0; i < 5; i++) {
          final age = (_time * (.18 + i * .016) + i * .19) % 1;
          final x =
              280 + math.sin(age * 5 + i) * 14 + motion.flameLean * age * 16;
          c.drawCircle(
            Offset(x, 426 - age * 89),
            .6 + (1 - age) * .4,
            _fill(_alpha(_gold, _power * (1 - age) * .27)),
          );
        }
      }
    }
    _smoke(c);
    final left = _glassLeft;
    c.drawPath(left, _line(const Color(0x3BD9EEEB), 5));
    c.drawPath(_glassLeftSoft, _line(const Color(0x13DEECE3), 9));
    final right = _glassRight;
    c.drawPath(right, _line(const Color(0x24DFEAE2), 2.4));
    c.drawOval(
      const Rect.fromLTWH(234, 437, 92, 11),
      _line(_alpha(_gold, .1 + _power * .18), 1.4),
    );
    if (!visual.glassCleared) {
      c.save();
      c.clipPath(_fogMask);
      c.drawRect(
        _glassBounds,
        _linear(_glassBounds, const [
          Color(0x24577578),
          Color(0x163E5A5C),
          Color(0x315C7777),
        ], cache: true),
      );
      final beadPaint = _fill(const Color(0x2313262C));
      final beadEdge = _line(const Color(0x5DDAE5DC), .7);
      for (var i = 0; i < 9; i++) {
        final age = (_time * .012 + i * .117) % 1;
        final x = i.isEven ? 226.0 + (i % 3) * 5 : 331.0 + (i % 3) * 3;
        final bead = Rect.fromCenter(
          center: Offset(x, 293 + age * 137),
          width: 2.1 + (i % 3),
          height: 4 + (i % 3) * 1.3,
        );
        c.drawOval(bead, beadPaint);
        c.drawArc(bead, 3.3, 2, false, beadEdge);
      }
      c.restore();
    }
    c.restore();
    c.drawPath(_glass, _line(const Color(0x754E6665), 1.5));
    c.drawPath(_glass, _line(_alpha(_gold, _power * .10), .6));
  }

  void _flame(Canvas c) {
    final flicker = visual.reducedMotion ? 1.0 : motion.flicker;
    final lean = visual.reducedMotion ? 0.0 : motion.flameLean;
    final tip = Offset(280 + lean * 23, 431 - (66 + _wick * 55) * flicker);
    final sway = visual.reducedMotion ? 0.0 : math.sin(_time * 2.6) * 2.4;
    c.save();
    c.translate(280, 434);
    final growth = math.sqrt(_level);
    c.scale(.45 + .55 * growth, .08 + .92 * growth);
    c.translate(-280, -434);
    final flame = Path()
      ..moveTo(280, 434)
      ..cubicTo(251, 432, 256, 405, 268 + lean * 8, 387)
      ..cubicTo(278 + sway, 370, tip.dx - 10, tip.dy + 24, tip.dx, tip.dy)
      ..cubicTo(tip.dx + 2, tip.dy + 30, 305 + lean * 10, 388, 302, 411)
      ..cubicTo(301, 427, 292, 434, 280, 434)
      ..close();
    c.drawPath(
      flame,
      _fill(_alpha(const Color(0xFFFF8C25), .38 * _level))
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5),
    );
    c.drawPath(
      flame,
      _linear(
        Rect.fromLTRB(255, tip.dy, 308, 436),
        [
          _alpha(const Color(0xFFFF8B24), _level * .15),
          _alpha(const Color(0xFFFFBF50), _level * .92),
          _alpha(const Color(0xFFFFE29B), _level),
          _alpha(const Color(0xFFCE612C), _level * .75),
        ],
        vertical: true,
        stops: const [0, .32, .76, 1],
      ),
    );
    final core = Path()
      ..moveTo(279, 432)
      ..cubicTo(267, 432, 267, 418, 274, 405)
      ..quadraticBezierTo(283 + lean * 7, 388, 280 + lean * 8, 376 - _wick * 10)
      ..cubicTo(283, 397, 295, 413, 292, 424)
      ..quadraticBezierTo(288, 433, 279, 432)
      ..close();
    c.drawPath(
      core,
      _linear(const Rect.fromLTWH(268, 360, 28, 75), [
        _alpha(const Color(0xFFFFD16A), .2 * _level),
        _alpha(const Color(0xFFFFFFD3), .98 * _level),
      ], vertical: true),
    );
    c.drawOval(
      const Rect.fromLTWH(270, 427, 21, 6),
      _fill(_alpha(const Color(0xFF6F9FD0), _level * .56)),
    );
    _blur(
      c,
      const Offset(280, 422),
      9,
      const Color(0xFFFFFFC9),
      _level * .42,
      5,
    );
    c.restore();
  }

  void _smoke(Canvas c) {
    if (visual.reducedMotion || !visual.hasSmoke) return;
    final age = visual.smokeAge / LanternVisualState.smokeDuration;
    for (var i = 0; i < 4; i++) {
      final progress = (age * 1.1 - i * .07).clamp(0.0, 1.0);
      final opacity = (1 - age) * math.sin(progress * math.pi) * .16;
      if (opacity <= .001) continue;
      final y = 424 - progress * 95;
      final x =
          280 +
          math.sin(progress * 7 + i) * (4 + progress * 8) +
          motion.flameLean * progress * 16;
      final wisp = Path()
        ..moveTo(x - 5, y + 13)
        ..cubicTo(x + 10, y + 5, x - 12, y - 5, x + 3, y - 17);
      c.drawPath(
        wisp,
        _line(_alpha(const Color(0xFFB6B5A6), opacity), 3 + progress * 5)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3),
      );
    }
    c.drawOval(
      const Rect.fromLTWH(273, 428, 14, 3),
      _fill(_alpha(const Color(0xFFFF7E27), (1 - age) * .7)),
    );
  }

  void _burner(Canvas c) {
    c.drawOval(
      const Rect.fromLTWH(246, 436, 68, 22),
      _metal(const Rect.fromLTWH(246, 436, 68, 22), brass: true),
    );
    final p = _burnerFrame;
    c.drawPath(p, _metal(const Rect.fromLTWH(250, 430, 60, 18), brass: true));
    c.drawOval(
      const Rect.fromLTWH(268, 426, 24, 9),
      _fill(const Color(0xFF242221)),
    );
    c.drawLine(
      const Offset(273, 430),
      const Offset(287, 430),
      _line(_alpha(_gold, .25 + _power * .7), 2),
    );
    for (var i = 0; i < 9; i++) {
      c.drawLine(
        Offset(258 + i * 5.5, 441),
        Offset(260 + i * 5.2, 446),
        _line(const Color(0xA420211E), 1.2),
      );
    }
    c.drawOval(
      const Rect.fromLTWH(232, 453, 96, 15),
      _metal(const Rect.fromLTWH(232, 453, 96, 15), brass: true),
    );
  }

  void _tankAndFeet(Canvas c) {
    c.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(214, 539, 132, 17),
        const Radius.circular(6),
      ),
      _fill(const Color(0xFF0A1418)),
    );
    c.drawPath(_tank, _metal(const Rect.fromLTRB(196, 453, 364, 553)));
    c.save();
    c.clipPath(_tank);
    c.drawRect(
      const Rect.fromLTWH(190, 455, 180, 100),
      _linear(
        const Rect.fromLTWH(190, 455, 180, 100),
        const [Color(0x353C595F), Color(0x00000000), Color(0xA0030C10)],
        vertical: true,
        cache: true,
      ),
    );
    c.drawOval(
      const Rect.fromLTWH(202, 459, 154, 27),
      _line(const Color(0x805E7676), 1.4),
    );
    c.drawOval(
      const Rect.fromLTWH(204, 459, 152, 15),
      _line(_alpha(_gold, .08 + _power * .22), 1),
    );
    c.drawPath(_machiningLight, _line(_alpha(_pale, .018), .65));
    c.drawPath(_machiningDark, _line(_alpha(_dark, .018), .65));
    final shine = _tankShine;
    c.drawPath(shine, _line(const Color(0x195F9995), 15));
    c.restore();
    c.drawPath(_tank, _line(const Color(0xFF071114), 1.5));
    c.drawOval(
      const Rect.fromLTWH(203, 526, 154, 23),
      _line(const Color(0xFF17292C), 5),
    );
    c.drawArc(
      const Rect.fromLTWH(203, 526, 154, 23),
      0,
      math.pi,
      false,
      _line(const Color(0xFF627B76), 1.5),
    );
    final plaque = RRect.fromRectAndRadius(
      const Rect.fromLTWH(249, 493, 62, 24),
      const Radius.circular(4),
    );
    c.drawRRect(plaque, _metal(plaque.outerRect, brass: true));
    c.drawRRect(plaque, _line(const Color(0xFF30271E), 1));
    _paintBrand(c);
    _screw(c, const Offset(255, 505), 1.5);
    _screw(c, const Offset(305, 505), 1.5);
    c.drawOval(
      const Rect.fromLTWH(216, 460, 26, 12),
      _metal(const Rect.fromLTWH(216, 460, 26, 12), brass: true),
    );
    for (var i = 0; i < 7; i++) {
      c.drawLine(
        Offset(219 + i * 3.3, 465),
        Offset(219 + i * 3.3, 468),
        _line(const Color(0x66422E1B), .8),
      );
    }
  }

  void _cage(Canvas c) {
    final bars = _frontBars;
    c.drawPath(bars, _line(const Color(0xFF071218), 12));
    c.drawPath(
      bars,
      _metal(const Rect.fromLTRB(187, 268, 373, 476))
        ..style = PaintingStyle.stroke
        ..strokeWidth = 8.5
        ..strokeCap = StrokeCap.round,
    );
    c.drawPath(_frontBarsSheen, _line(const Color(0x556D8D8D), 1.7));
    final warm = _warmCage;
    c.drawPath(warm, _line(_alpha(_amber, _power * .21), 1.3));
    final guard = _guard;
    c.drawPath(guard, _line(const Color(0xFF071319), 6));
    c.drawPath(
      guard,
      _metal(const Rect.fromLTWH(192, 385, 176, 22))
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3
        ..strokeCap = StrokeCap.round,
    );
    c.drawPath(_guardSheen, _line(_alpha(_gold, _power * .2), .7));
    for (final p in const [
      Offset(207, 272),
      Offset(353, 272),
      Offset(218, 474),
      Offset(342, 474),
    ]) {
      c.drawCircle(p, 6, _metal(Rect.fromCircle(center: p, radius: 6)));
      _screw(c, p, 2.4);
    }
  }

  void _capAndCrown(Canvas c) {
    c.drawPath(_roof, _metal(const Rect.fromLTRB(188, 233, 372, 291)));
    c.drawPath(_roof, _line(const Color(0xFF071115), 1.5));
    c.save();
    c.clipPath(_roof);
    c.drawPath(_roofRidges, _line(const Color(0x227D9690), .8));
    c.drawOval(
      const Rect.fromLTWH(215, 235, 126, 29),
      _fill(_alpha(_pale, .08)),
    );
    c.restore();
    c.drawArc(
      const Rect.fromLTWH(188, 259, 184, 29),
      0,
      math.pi,
      false,
      _line(const Color(0xFF718B83), 2),
    );
    c.drawArc(
      const Rect.fromLTWH(200, 268, 160, 22),
      0,
      math.pi,
      false,
      _line(_alpha(_gold, _power * .16), 1),
    );
    c.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(237, 210, 86, 36),
        const Radius.circular(9),
      ),
      _metal(const Rect.fromLTWH(237, 210, 86, 36)),
    );
    final twist = visual.wind.clamp(0.0, 1.0) * 6;
    c.save();
    c.clipRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(240, 212, 80, 28),
        const Radius.circular(6),
      ),
    );
    for (var i = -1; i < 9; i++) {
      final x = 244 + i * 10.5 + twist;
      c.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(x, 219, 5, 13),
          const Radius.circular(2),
        ),
        _fill(const Color(0xFF0A171C)),
      );
      c.drawLine(
        Offset(x + 5.6, 220),
        Offset(x + 5.6, 230),
        _line(const Color(0x806E847C), .8),
      );
    }
    c.restore();
    c.drawOval(
      const Rect.fromLTWH(230, 196, 100, 25),
      _metal(const Rect.fromLTWH(230, 196, 100, 25)),
    );
    c.drawOval(
      const Rect.fromLTWH(234, 196, 92, 16),
      _linear(const Rect.fromLTWH(234, 196, 92, 16), const [
        Color(0xFF2D4247),
        Color(0xFF81978E),
        Color(0xFF263A40),
      ], cache: true),
    );
    c.drawArc(
      const Rect.fromLTWH(230, 196, 100, 25),
      0,
      math.pi,
      false,
      _line(const Color(0xFFBDCAA9), 1.3),
    );
    c.drawPath(_crownTeeth, _line(const Color(0x80546259), .9));
    final mark = 250 + visual.wind.clamp(0.0, 1.0) * 60;
    c.drawLine(Offset(mark, 202), Offset(mark, 207), _line(_gold, 2));
    c.drawOval(
      const Rect.fromLTWH(263, 187, 34, 14),
      _metal(const Rect.fromLTWH(263, 187, 34, 14), brass: true),
    );
    c.drawOval(
      const Rect.fromLTWH(268, 185, 24, 9),
      _metal(const Rect.fromLTWH(268, 185, 24, 9)),
    );
  }

  void _wickDial(Canvas c) {
    const center = LanternSceneGeometry.wickCenter;
    c.drawLine(
      const Offset(319, 458),
      const Offset(351, 467),
      _line(const Color(0xFF101C1D), 9),
    );
    c.drawLine(
      const Offset(319, 457),
      const Offset(351, 466),
      _line(const Color(0xFF8A7952), 4),
    );
    c.drawCircle(
      center.translate(1.5, 2.3),
      22,
      _fill(const Color(0x66000000))
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3),
    );
    c.drawCircle(
      center,
      21,
      _metal(Rect.fromCircle(center: center, radius: 21), brass: true),
    );
    c.save();
    c.translate(center.dx, center.dy);
    c.rotate(-math.pi * .75 + _wick * math.pi * 1.5);
    c.drawPath(_dialTeeth, _line(const Color(0xFF3D3024), .85));
    c.drawCircle(
      Offset.zero,
      15.5,
      _metal(const Rect.fromLTWH(-16, -16, 32, 32), brass: true),
    );
    c.drawCircle(Offset.zero, 12.5, _line(const Color(0x5CE8CB8E), .65));
    c.drawLine(
      const Offset(0, -7),
      const Offset(0, -12),
      _line(const Color(0xFFFFE6AA), 2.1),
    );
    c.restore();
    _screw(c, center, 3.2);
    c.drawPath(_dialTicks, _line(_alpha(_pale, .32), .9));
  }

  void _ignition(Canvas c) {
    final plate = RRect.fromRectAndRadius(
      const Rect.fromLTWH(186, 476, 48, 28),
      const Radius.circular(6),
    );
    c.drawRRect(plate, _metal(plate.outerRect, brass: true));
    c.drawRRect(plate, _line(const Color(0xFF382B1D), 1.1));
    _screw(c, const Offset(191, 481), 1.7);
    _screw(c, const Offset(229, 499), 1.7);
    c.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(196, 486, 25, 8),
        const Radius.circular(4),
      ),
      _fill(const Color(0xFF192124)),
    );
    final grip = Offset(210 + (_level * 2 - 1) * 5, 490);
    c.drawLine(
      const Offset(201, 490),
      grip,
      _line(const Color(0xFFD5B772), 4.8),
    );
    final handle = RRect.fromRectAndRadius(
      Rect.fromCenter(center: grip, width: 13, height: 20),
      const Radius.circular(3),
    );
    c.drawRRect(
      handle,
      _linear(handle.outerRect, const [
        Color(0xFF55362B),
        Color(0xFFC5885B),
        Color(0xFF784C33),
      ]),
    );
    c.drawLine(
      grip + const Offset(-2, -6),
      grip + const Offset(-2, 6),
      _line(const Color(0xB5E8BA86), 1),
    );
    c.drawCircle(
      const Offset(230, 481),
      2.2,
      _fill(_level > .5 ? const Color(0xFFC8BC79) : const Color(0xFF302E25)),
    );
  }

  void _interactionHighlight(Canvas c) {
    final part = visual.activePart ?? visual.hoverPart ?? visual.focusPart;
    if (part == null) return;
    final opacity = visual.activePart != null ? .65 : .32;
    final color = _alpha(const Color(0xFFFFD58F), opacity);
    if (part == 'glass') {
      c.drawPath(_glass, _line(color, 1.2));
    } else if (part == 'wick') {
      c.drawCircle(LanternSceneGeometry.wickCenter, 30, _line(color, 1.3));
    } else if (part == 'crown') {
      c.drawRRect(
        RRect.fromRectAndRadius(
          LanternSceneGeometry.crownBounds.inflate(7),
          const Radius.circular(17),
        ),
        _line(color, 1.2),
      );
    } else if (part == 'ignition') {
      c.drawRRect(
        RRect.fromRectAndRadius(
          const Rect.fromLTWH(181, 471, 58, 38),
          const Radius.circular(9),
        ),
        _line(color, 1.2),
      );
    } else if (part == 'handle') {
      c.drawPath(
        _handle,
        _line(_alpha(color, opacity * .32), 12)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3),
      );
      c.drawPath(_handle, _line(color, 1.1));
    }
  }

  void _foregroundWeather(Canvas c, Rect viewport) {
    if (_wind < .05) return;
    final rainBounds = viewport.inflate(70);
    final rainPaint = _line(_alpha(const Color(0xFFC6DADE), _wind * .06), 1);
    for (var i = 0; i < 8; i++) {
      final y =
          ((i * 133 + _time * (155 + i * 9)) % rainBounds.height) +
          rainBounds.top;
      final x =
          ((i * 183.7 +
                  45 -
                  (visual.reducedMotion ? 0 : motion.windTravel) * 24) %
              rainBounds.width) +
          rainBounds.left;
      c.drawLine(Offset(x, y), Offset(x - 5 - _wind * 13, y + 27), rainPaint);
    }
  }

  void _screw(Canvas c, Offset center, double radius) {
    c.drawCircle(
      center,
      radius,
      _metal(Rect.fromCircle(center: center, radius: radius)),
    );
    c.drawCircle(center, radius, _line(const Color(0x7D0C1517), .65));
    c.drawLine(
      center + Offset(-radius * .55, -radius * .3),
      center + Offset(radius * .55, radius * .3),
      _line(const Color(0xA01C292A), .7),
    );
  }

  // The engraved label is part of the illustration: one fixed layout shared
  // across frames and dialog openings, independent of widget text scaling.
  static final TextPainter _brandLabel = TextPainter(
    text: const TextSpan(
      text: 'LANTERN',
      style: TextStyle(
        color: Color(0xFF382B22),
        fontSize: 7.5,
        fontFamily: 'Roboto',
        fontWeight: FontWeight.w700,
        letterSpacing: 1.25,
      ),
    ),
    textDirection: TextDirection.ltr,
  )..layout();

  void _paintBrand(Canvas canvas) => _brandLabel.paint(
    canvas,
    const Offset(280, 504) -
        Offset(_brandLabel.width / 2, _brandLabel.height / 2),
  );

  @override
  bool shouldRepaint(covariant HighFidelityLanternPainter oldDelegate) =>
      oldDelegate.motion != motion || oldDelegate.visual != visual;
}
