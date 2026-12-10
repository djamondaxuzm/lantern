import 'dart:math' as math;

/// Decorative motion only: deterministic, bounded, and independent of wall
/// clocks, widget state, financial data, and storage.
class LanternMotion {
  static const maxAngle = .5;
  static const maxVelocity = 3.0;
  static const _softLimit = .32;
  static const _maximumStep = 1 / 240;
  static const _maximumCatchUp = 1 / 15;

  /// Positive angles move the hanging lamp to screen-left.
  double angle = 0, velocity = 0;

  /// Monotonic simulation seconds. Pausing advance also pauses all air/flame
  /// signals; there is no periodic reset that could make weather jump.
  double phase = 0;

  /// Integrated air travel keeps rain continuous when wind changes, instead of
  /// multiplying the entire elapsed time by the latest wind setting.
  double windTravel = 0;
  double _wind = 0;

  double get smoothedWind => _wind;

  bool get isMoving =>
      angle.abs() > .0005 || velocity.abs() > .0005 || _wind > .0005;

  /// Signed air movement. Several slow, deterministic frequencies avoid a
  /// repeating metronome-like gust and never introduce per-frame randomness.
  double get gust =>
      _wind *
      (.56 * math.sin(phase * .73 + .4) +
          .28 * math.sin(phase * 1.91 - 1.1) +
          .16 * math.sin(phase * .23));

  /// Flame length/width variation, bounded to approximately 0.84..1.16.
  double get flicker =>
      1 +
      .065 * math.sin(phase * 9.7) +
      .035 * math.sin(phase * 17.3 + 1.4) +
      .022 * math.sin(phase * 29.1 + .2) +
      .035 * _wind * math.sin(phase * 13.9);

  /// Slower, subtler modulation for reflected light rather than a strobe.
  double get glowPulse =>
      1 + .035 * math.sin(phase * 2.7) + .025 * math.sin(phase * 6.1 + .8);

  /// Positive leans to the right in the lamp's local coordinate system.
  /// Angular velocity is opposite the body's horizontal travel, so this leans
  /// against motion; the tilt term tends to keep the flame upright in the world.
  double get flameLean =>
      (gust * .48 + velocity * .18 - angle * .7).clamp(-1.0, 1.0);

  void drag(double horizontalDelta, double extent) {
    if (!horizontalDelta.isFinite || !extent.isFinite || extent <= 0) return;
    angle = (angle - horizontalDelta / extent).clamp(-maxAngle, maxAngle);
    velocity = 0;
  }

  void release(double pixelsPerSecond, double extent) {
    if (!pixelsPerSecond.isFinite || !extent.isFinite || extent <= 0) return;
    velocity = _outwardLimited(_smoothVelocity(-pixelsPerSecond / extent));
  }

  void nudge(double amount) {
    if (!amount.isFinite) return;
    velocity = _outwardLimited(_smoothVelocity(velocity + amount));
  }

  /// A smooth saturation keeps ordinary flings proportional without a hard
  /// speed jump. The guard also handles finite inputs whose division overflows.
  double _smoothVelocity(double value) {
    final scaled = value / maxVelocity;
    if (scaled >= 12) return maxVelocity;
    if (scaled <= -12) return -maxVelocity;
    final exponential = math.exp(2 * scaled);
    return maxVelocity * (exponential - 1) / (exponential + 1);
  }

  double _outwardLimited(double candidate) {
    if (candidate * angle <= 0) return candidate;
    final distance = ((maxAngle - angle.abs()) / (maxAngle - _softLimit)).clamp(
      0.0,
      1.0,
    );
    // Smoothstep retains a crisp inward release, but an outward fling at the
    // rubber stop cannot inject energy that would require an abrupt bounce.
    return candidate * distance * distance * (3 - 2 * distance);
  }

  void reset() {
    angle = 0;
    velocity = 0;
    phase = 0;
    windTravel = 0;
    _wind = 0;
  }

  double _acceleration(double position, double speed, double air) {
    final penetration =
        ((position.abs() - _softLimit) / (maxAngle - _softLimit)).clamp(
          0.0,
          1.0,
        );
    final spring = 64 * penetration * penetration * position.sign;
    final outwardDamping = position * speed > 0
        ? 4 * penetration * penetration * speed
        : 0.0;
    return -8.4 * math.sin(position) -
        (.78 + .25 * _wind) * speed -
        spring -
        outwardDamping +
        air;
  }

  /// Tick only while visible/active. Held mode keeps the flame/weather clock
  /// alive during a drag without moving the angle away from the user's hand.
  void advance(double seconds, double wind, {bool held = false}) {
    if (!seconds.isFinite || seconds <= 0 || !wind.isFinite) return;
    // An app resume or stalled frame must not become a large catch-up impulse.
    final duration = seconds.clamp(0.0, _maximumCatchUp);
    final steps = (duration / _maximumStep).ceil();
    if (steps == 0) return;
    final dt = duration / steps, target = wind.clamp(0.0, 1.0);
    final response = 1 - math.exp(-3.4 * dt);
    for (var i = 0; i < steps; i++) {
      phase += dt;
      final previousWind = _wind;
      _wind += (target - _wind) * response;
      // Exact integral of this exponential wind response over the substep.
      windTravel += target * dt + (previousWind - target) * response / 3.4;
      if (target == 0 && _wind < .00001) _wind = 0;
      if (held) continue;
      final air = gust * 1.7;
      // Midpoint integration is smooth across common display refresh rates
      // while retaining bounded work (at most 16 small steps per frame).
      final acceleration = _acceleration(angle, velocity, air);
      final midpointSpeed = velocity + acceleration * dt / 2;
      final midpointAngle = angle + velocity * dt / 2;
      angle += midpointSpeed * dt;
      velocity =
          (velocity + _acceleration(midpointAngle, midpointSpeed, air) * dt)
              .clamp(-maxVelocity, maxVelocity);
      if (angle.abs() > maxAngle) {
        angle = angle.clamp(-maxAngle, maxAngle);
        if (angle * velocity > 0) velocity = 0;
      }
    }
    if (!held && target == 0 && !isMoving) {
      angle = 0;
      velocity = 0;
      _wind = 0;
    }
  }
}
