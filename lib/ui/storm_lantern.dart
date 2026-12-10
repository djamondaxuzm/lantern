import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../domain/lantern_motion.dart';
import 'storm_lantern_painter.dart';

export 'storm_lantern_painter.dart';

Future<void> showStormLanternDialog(BuildContext context) =>
    showDialog<void>(context: context, builder: (_) => const StormLantern());

/// A local, decorative scene. Nothing here reads financial data or the network.
class StormLantern extends StatefulWidget {
  const StormLantern({super.key});
  @override
  State<StormLantern> createState() => _StormLanternState();
}

class _StormLanternState extends State<StormLantern>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  final _motion = LanternMotion();
  final _visual = LanternVisualState();
  final _paint = ValueNotifier<int>(0);
  final _controls = ValueNotifier<int>(0);
  final _focus = <String, FocusNode>{
    for (final part in ['handle', 'wick', 'ignition', 'crown', 'glass'])
      part: FocusNode(debugLabel: 'lantern-$part'),
  };
  late final Ticker _ticker;
  Duration? _lastFrame;
  bool _lit = true, _visible = true, _foreground = true;
  int? _pointer;
  String? _part;
  Offset? _start, _lastWipe;
  double _startBrightness = .72, _startWind = .2;
  double _knobRotation = 0, _previousKnobAngle = 0;
  bool _turningKnob = false, _moved = false;
  VelocityTracker? _velocity;
  Size _viewport = Size.zero;

  bool get _reducedMotion => _visual.reducedMotion;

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
    _visual.reducedMotion = MediaQuery.disableAnimationsOf(context);
    _visible = TickerMode.of(context);
    if (_reducedMotion) {
      _visual.lightLevel = _lit ? 1 : 0;
      _visual.smokeAge = double.infinity;
    }
    if (!_visible) _cancelInteraction();
    _reconcileTicker();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (!_foreground) _cancelInteraction();
    _reconcileTicker();
  }

  void _reconcileTicker() {
    final active =
        _foreground &&
        _visible &&
        !_reducedMotion &&
        (_lit ||
            _visual.lightLevel > .001 ||
            _visual.wind > 0 ||
            _visual.hasSmoke ||
            _motion.isMoving);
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
    final dt = ((elapsed - previous).inMicroseconds / 1000000).clamp(
      0.0,
      1 / 15,
    );
    _visual.elapsed += dt;
    if (_visual.hasSmoke) {
      _visual.smokeAge += dt;
      if (!_visual.hasSmoke) _visual.smokeAge = double.infinity;
    }
    _motion.advance(dt, _visual.wind, held: _pointer != null);
    final target = _lit ? 1.0 : 0.0;
    _visual.lightLevel +=
        (target - _visual.lightLevel) * (1 - math.exp(-dt * (_lit ? 9 : 6)));
    if ((_visual.lightLevel - target).abs() < .001) _visual.lightLevel = target;
    _paint.value++;
    _reconcileTicker();
  }

  Offset _scenePoint(Offset local) =>
      LanternSceneGeometry.localToScene(local, _viewport, angle: _motion.angle);

  String? _hit(Offset local) {
    if (_viewport.isEmpty) return null;
    final point = _scenePoint(local);
    // Minimum touch targets stay usable on a narrow screen, while the drawn
    // parts and hit tests share exactly the same inverse transform.
    final radius = math.max(
      27.0,
      23 / LanternSceneGeometry.scaleFor(_viewport),
    );
    if ((point - LanternSceneGeometry.wickCenter).distance <= radius)
      return 'wick';
    if ((point - LanternSceneGeometry.ignitionCenter).distance <= radius)
      return 'ignition';
    final crown = LanternSceneGeometry.crownBounds;
    final minimum = 46 / LanternSceneGeometry.scaleFor(_viewport);
    if (Rect.fromCenter(
      center: crown.center,
      width: math.max(crown.width, minimum),
      height: math.max(crown.height, minimum),
    ).contains(point))
      return 'crown';
    if (LanternSceneGeometry.glassBounds.deflate(10).contains(point))
      return 'glass';
    if (const Rect.fromLTRB(180, 62, 385, 556).contains(point)) return 'handle';
    return null;
  }

  void _down(PointerDownEvent event) {
    if (_pointer != null || !_foreground || !_visible) return;
    final part = _hit(event.localPosition);
    if (part == null) return;
    _pointer = event.pointer;
    _part = part;
    _start = _scenePoint(event.localPosition);
    _lastWipe = _start;
    _startBrightness = _visual.brightness;
    _startWind = _visual.wind;
    _moved = false;
    _velocity = VelocityTracker.withKind(event.kind)
      ..addPosition(event.timeStamp, event.localPosition);
    final knob = _start! - LanternSceneGeometry.wickCenter;
    _previousKnobAngle = math.atan2(knob.dy, knob.dx);
    _knobRotation = 0;
    _turningKnob = knob.distance > 12;
    _motion.velocity = 0;
    _visual.activePart = part;
    _focus[part]!.requestFocus();
    _paint.value++;
    _controls.value++;
    _reconcileTicker();
  }

  void _move(PointerMoveEvent event) {
    if (event.pointer != _pointer) return;
    _velocity?.addPosition(event.timeStamp, event.localPosition);
    final point = _scenePoint(event.localPosition);
    final delta = point - _start!;
    _moved = _moved || delta.distance > 5;
    switch (_part) {
      case 'glass':
        _visual.wipeGlass(_lastWipe ?? _start!, point);
        _lastWipe = point;
      case 'handle':
        final extent = math.max(
          100.0,
          380 * LanternSceneGeometry.scaleFor(_viewport),
        );
        _motion.drag(event.delta.dx, extent);
      case 'wick':
        if (_turningKnob) {
          final vector = point - LanternSceneGeometry.wickCenter;
          // Ignore unstable angles at the center rather than jumping the wick.
          if (vector.distance > 9) {
            final next = math.atan2(vector.dy, vector.dx);
            final difference = math.atan2(
              math.sin(next - _previousKnobAngle),
              math.cos(next - _previousKnobAngle),
            );
            _knobRotation += difference;
            _previousKnobAngle = next;
            _visual.brightness =
                (_startBrightness + _knobRotation / (math.pi * 1.5)).clamp(
                  .08,
                  1.0,
                );
          }
        } else {
          _visual.brightness =
              (_startBrightness - delta.dy / 150 + delta.dx / 300).clamp(
                .08,
                1.0,
              );
        }
      case 'crown':
        _visual.wind = (_startWind + delta.dx / 150 - delta.dy / 300).clamp(
          0.0,
          1.0,
        );
      case 'ignition':
        if (delta.dy.abs() > 9) _setLit(delta.dy < 0);
    }
    _paint.value++;
    _controls.value++;
    _reconcileTicker();
  }

  void _up(PointerUpEvent event) {
    if (event.pointer != _pointer) return;
    final part = _part;
    if (part == 'handle') {
      final extent = math.max(
        100.0,
        380 * LanternSceneGeometry.scaleFor(_viewport),
      );
      _motion.release(
        _reducedMotion ? 0 : (_velocity?.getVelocity().pixelsPerSecond.dx ?? 0),
        extent,
      );
    } else if (!_moved) {
      switch (part) {
        case 'glass':
          _visual.wipeGlass(_start!, _start!);
        case 'ignition':
          _setLit(!_lit);
        case 'wick':
          _visual.brightness = _visual.brightness >= .95
              ? .2
              : (_visual.brightness + .15).clamp(.08, 1.0);
        case 'crown':
          _visual.wind = _visual.wind >= .95
              ? 0
              : (_visual.wind + .25).clamp(0.0, 1.0);
      }
    }
    _pointer = null;
    _part = null;
    _start = null;
    _lastWipe = null;
    _velocity = null;
    _visual.activePart = null;
    _paint.value++;
    _controls.value++;
    _reconcileTicker();
  }

  void _cancelInteraction() {
    if (_pointer != null) _motion.velocity = 0;
    _pointer = null;
    _part = null;
    _start = null;
    _lastWipe = null;
    _velocity = null;
    _visual.activePart = null;
    _controls.value++;
  }

  void _cancel(PointerCancelEvent event) {
    if (event.pointer != _pointer) return;
    _cancelInteraction();
    _paint.value++;
    _controls.value++;
    _reconcileTicker();
  }

  void _setLit(bool value) {
    if (value == _lit) return;
    _visual.smokeAge = !value && !_reducedMotion && _visual.lightLevel > .02
        ? 0
        : double.infinity;
    _lit = value;
    if (_reducedMotion) _visual.lightLevel = value ? 1 : 0;
    _paint.value++;
    _controls.value++;
    _reconcileTicker();
  }

  void _adjust(String part, double direction) {
    switch (part) {
      case 'glass':
        if (direction > 0) {
          _visual.clearGlass();
        } else {
          _visual.mistGlass();
        }
      case 'wick':
        _visual.brightness = (_visual.brightness + direction * .08).clamp(
          .08,
          1.0,
        );
      case 'crown':
        _visual.wind = (_visual.wind + direction * .1).clamp(0.0, 1.0);
      case 'ignition':
        _setLit(direction > 0);
      case 'handle':
        if (_reducedMotion) {
          _motion.drag(direction * 30, 380);
        } else {
          _motion.nudge(-direction * .8);
        }
    }
    _paint.value++;
    _controls.value++;
    _reconcileTicker();
  }

  KeyEventResult _key(String part, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent)
      return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowRight ||
        key == LogicalKeyboardKey.arrowUp) {
      _adjust(part, 1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft ||
        key == LogicalKeyboardKey.arrowDown) {
      _adjust(part, -1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.space) {
      if (event is KeyDownEvent) {
        if (part == 'ignition') {
          _setLit(!_lit);
        } else {
          _adjust(part, 1);
        }
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _scroll(PointerSignalEvent event) {
    if (event is! PointerScrollEvent || !_foreground) return;
    final part = _hit(event.localPosition);
    if (part != 'wick' && part != 'crown') return;
    GestureBinding.instance.pointerSignalResolver.register(event, (_) {
      final change = (-event.scrollDelta.dy / 500).clamp(-.2, .2);
      if (part == 'wick') {
        _visual.brightness = (_visual.brightness + change).clamp(.08, 1.0);
      } else {
        _visual.wind = (_visual.wind + change).clamp(0.0, 1.0);
      }
      _paint.value++;
      _controls.value++;
      _reconcileTicker();
    });
  }

  void _reset() {
    _cancelInteraction();
    _motion.reset();
    _visual.brightness = .72;
    _visual.wind = .2;
    _visual.lightLevel = 1;
    _visual.elapsed = 0;
    _visual.smokeAge = double.infinity;
    _visual.mistGlass();
    _lit = true;
    _paint.value++;
    _controls.value++;
    _reconcileTicker();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _ticker.dispose();
    _paint.dispose();
    _controls.dispose();
    for (final node in _focus.values) {
      node.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final screen = MediaQuery.sizeOf(context);
    final sceneHeight = (screen.height - 250).clamp(320.0, 620.0);
    return Dialog(
      backgroundColor: const Color(0xFF0D1D26),
      insetPadding: const EdgeInsets.all(16),
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(26)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 850, maxHeight: 850),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(22, 14, 10, 0),
                child: Row(
                  children: [
                    const Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Storm lantern',
                            style: TextStyle(
                              color: Color(0xFFF1E6D2),
                              fontSize: 23,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          SizedBox(height: 3),
                          Text(
                            'A little light in wild weather.',
                            style: TextStyle(
                              color: Color(0xFFA0B4BA),
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      key: const ValueKey('storm-lantern-reset'),
                      tooltip: 'Reset lantern',
                      onPressed: _reset,
                      icon: const Icon(
                        Icons.restart_alt,
                        color: Color(0xFFCEB88D),
                      ),
                    ),
                    IconButton(
                      key: const ValueKey('close-storm-lantern'),
                      tooltip: 'Close lantern',
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close, color: Color(0xFFB4C4C8)),
                    ),
                  ],
                ),
              ),
              SizedBox(
                height: sceneHeight,
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    _viewport = Size(
                      constraints.maxWidth,
                      constraints.maxHeight,
                    );
                    return MouseRegion(
                      cursor: SystemMouseCursors.grab,
                      onHover: (event) {
                        final part = _hit(event.localPosition);
                        if (_visual.hoverPart != part) {
                          _visual.hoverPart = part;
                          _paint.value++;
                          _controls.value++;
                        }
                      },
                      onExit: (_) {
                        _visual.hoverPart = null;
                        _paint.value++;
                        _controls.value++;
                      },
                      child: Listener(
                        onPointerDown: _down,
                        onPointerMove: _move,
                        onPointerUp: _up,
                        onPointerCancel: _cancel,
                        onPointerSignal: _scroll,
                        child: GestureDetector(
                          key: const ValueKey('storm-lantern-scene'),
                          behavior: HitTestBehavior.opaque,
                          // Claim scene drags so a wick turn never scrolls the dialog.
                          onPanStart: (_) {},
                          onPanUpdate: (_) {},
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              RepaintBoundary(
                                child: CustomPaint(
                                  painter: HighFidelityLanternPainter(
                                    motion: _motion,
                                    visual: _visual,
                                    repaint: _paint,
                                  ),
                                ),
                              ),
                              AnimatedBuilder(
                                animation: _paint,
                                builder: (_, child) => Transform.rotate(
                                  angle: _motion.angle,
                                  alignment: Alignment.topLeft,
                                  origin: LanternSceneGeometry.sceneToLocal(
                                    LanternSceneGeometry.pivot,
                                    _viewport,
                                  ),
                                  child: child,
                                ),
                                child: AnimatedBuilder(
                                  animation: _controls,
                                  builder: (_, _) => _accessibleParts(),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(22, 0, 22, 18),
                child: Column(
                  children: [
                    AnimatedBuilder(
                      animation: _controls,
                      builder: (_, _) => Text(
                        _readout(),
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: Color(0xFFEBC989),
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    const Text(
                      'Drag handle · Wipe glass · Turn wick\nFlick lever · Twist crown for wind',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: Color(0xFF99B0B8),
                        fontSize: 12,
                        height: 1.6,
                      ),
                    ),
                    if (_reducedMotion)
                      const Padding(
                        padding: EdgeInsets.only(top: 8),
                        child: Text(
                          'Reduced motion · Position and adjust the lantern freely.',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: Color(0xFFB6C9CE),
                            fontSize: 11,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _readout() {
    final part =
        _visual.activePart ??
        _visual.hoverPart ??
        _focus.entries.where((entry) => entry.value.hasFocus).firstOrNull?.key;
    return switch (part) {
      'glass' =>
        _visual.glassCleared
            ? 'GLASS CLEAR · Left arrow restores mist'
            : 'GLASS · Wipe condensation, or press Enter to clear',
      'wick' =>
        'WICK  ${(_visual.brightness * 100).round()}%  ·  Turn, drag or scroll',
      'crown' =>
        'WIND  ${(_visual.wind * 100).round()}%  ·  Twist or scroll the crown',
      'ignition' =>
        _lit
            ? 'FLAME LIT  ·  Flick down to extinguish'
            : 'FLAME OUT  ·  Flick up to ignite',
      'handle' => 'Hold, pull, release',
      _ =>
        'WICK  ${(_visual.brightness * 100).round()}%     /     WIND  ${(_visual.wind * 100).round()}%',
    };
  }

  Widget _accessibleParts() =>
      Stack(children: [for (final part in _focus.keys) _accessiblePart(part)]);

  Widget _accessiblePart(String part) {
    final anchor = switch (part) {
      'glass' => LanternSceneGeometry.glassBounds.center,
      'wick' => LanternSceneGeometry.wickCenter,
      'ignition' => LanternSceneGeometry.ignitionCenter,
      'crown' => LanternSceneGeometry.crownBounds.center,
      _ => const Offset(280, 148),
    };
    final point = LanternSceneGeometry.sceneToLocal(anchor, _viewport);
    final label = switch (part) {
      'glass' => 'Glass chimney. Wipe to clear condensation',
      'wick' => 'Wick wheel. Turn to adjust brightness',
      'ignition' => 'Ignition lever',
      'crown' => 'Crown. Twist to adjust wind',
      _ => 'Lantern handle. Drag to swing',
    };
    return Positioned(
      left: point.dx - 24,
      top: point.dy - 24,
      width: 48,
      height: 48,
      child: Focus(
        key: ValueKey('lantern-focus-$part'),
        focusNode: _focus[part],
        onKeyEvent: (_, event) => _key(part, event),
        onFocusChange: (focused) {
          if (focused) {
            _visual.focusPart = part;
          } else if (_visual.focusPart == part) {
            _visual.focusPart = null;
          }
          _paint.value++;
          _controls.value++;
        },
        child: Semantics(
          key: ValueKey('lantern-part-$part'),
          label: label,
          value: switch (part) {
            'glass' =>
              _visual.glassCleared
                  ? 'Clear'
                  : _visual.glassWipeCount > 0
                  ? 'Partly clear'
                  : 'Misted',
            'wick' => '${(_visual.brightness * 100).round()}%',
            'crown' => '${(_visual.wind * 100).round()}%',
            'ignition' => _lit ? 'Lit' : 'Unlit',
            _ => 'Swing',
          },
          increasedValue: switch (part) {
            'glass' => 'Clear',
            'wick' =>
              '${((_visual.brightness + .08).clamp(.08, 1.0) * 100).round()}%',
            'crown' =>
              '${((_visual.wind + .1).clamp(0.0, 1.0) * 100).round()}%',
            'handle' => 'Swing right',
            _ => null,
          },
          decreasedValue: switch (part) {
            'glass' => 'Misted',
            'wick' =>
              '${((_visual.brightness - .08).clamp(.08, 1.0) * 100).round()}%',
            'crown' =>
              '${((_visual.wind - .1).clamp(0.0, 1.0) * 100).round()}%',
            'handle' => 'Swing left',
            _ => null,
          },
          button: part == 'ignition' || part == 'glass',
          toggled: part == 'ignition' ? _lit : null,
          onTap: () {
            if (part == 'ignition') {
              _setLit(!_lit);
            } else {
              _adjust(part, 1);
            }
          },
          onIncrease: part == 'ignition' ? null : () => _adjust(part, 1),
          onDecrease: part == 'ignition' ? null : () => _adjust(part, -1),
          child: const SizedBox.expand(),
        ),
      ),
    );
  }
}
