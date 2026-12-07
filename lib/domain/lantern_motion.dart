import 'dart:math' as math;

/// Bounded decorative pendulum; independent of financial data and wall clocks.
class LanternMotion {
  static const maxAngle = .5;
  double angle = 0, velocity = 0, phase = 0;

  bool get isMoving => angle.abs() > .0005 || velocity.abs() > .0005;

  void drag(double horizontalDelta, double extent) {
    if (!horizontalDelta.isFinite || !extent.isFinite || extent <= 0) return;
    angle = (angle - horizontalDelta / extent).clamp(-maxAngle, maxAngle);
    velocity = 0;
  }

  void release(double pixelsPerSecond, double extent) {
    if (!pixelsPerSecond.isFinite || !extent.isFinite || extent <= 0) return;
    velocity = (-pixelsPerSecond / extent).clamp(-3.0, 3.0);
  }

  void nudge(double amount) {
    if (amount.isFinite) velocity = (velocity + amount).clamp(-3.0, 3.0);
  }

  void reset() {
    angle = 0;
    velocity = 0;
    phase = 0;
  }

  void advance(double seconds, double wind) {
    if (!seconds.isFinite || seconds <= 0 || !wind.isFinite) return;
    // Never simulate a long suspension as a sudden motion on return.
    final duration = seconds.clamp(0.0, 1 / 15);
    final steps = (duration * 240).ceil();
    if (steps == 0) return;
    final dt = duration / steps, gust = wind.clamp(0.0, 1.0);
    for (var i = 0; i < steps; i++) {
      phase = (phase + dt) % (math.pi * 20);
      final force = math.sin(phase * 2.1) * gust * 1.8;
      velocity += (-9 * math.sin(angle) - 1.25 * velocity + force) * dt;
      angle += velocity * dt;
      if (angle.abs() > maxAngle) {
        angle = angle.clamp(-maxAngle, maxAngle);
        velocity = -velocity * .15;
      }
    }
    if (gust == 0 && !isMoving) {
      angle = 0;
      velocity = 0;
    }
  }
}
