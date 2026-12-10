import 'dart:math' as math;

import 'package:cashflow/domain/lantern_motion.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'integrated wind travel stays continuous after long-running wind changes',
    () {
      final motion = LanternMotion();
      for (var i = 0; i < 7200; i++) {
        motion.advance(1 / 60, .25, held: true);
      }
      final before = motion.windTravel;
      motion.advance(1 / 60, 1, held: true);
      expect(motion.windTravel - before, greaterThan(0));
      expect(motion.windTravel - before, lessThan(1 / 60));
      final changed = motion.windTravel;
      motion.advance(1 / 60, 0, held: true);
      expect(motion.windTravel - changed, inInclusiveRange(0, 1 / 60));
      expect(motion.windTravel, greaterThan(before));
      motion.reset();
      expect(motion.windTravel, 0);
    },
  );

  test('wind travel integrates the same air across display frame rates', () {
    for (final fps in [30, 60, 120]) {
      final motion = LanternMotion();
      for (var i = 0; i < fps * 4; i++) {
        motion.advance(1 / fps, .65);
      }
      final expected = .65 * (4 - (1 - math.exp(-3.4 * 4)) / 3.4);
      expect(motion.windTravel, closeTo(expected, 1e-10));
    }
  });

  test('drag follows pointer, clamps angle, and rejects invalid input', () {
    final motion = LanternMotion();
    motion.drag(20, 200);
    expect(motion.angle, closeTo(-.1, 1e-12));
    motion.drag(1000000, 200);
    expect(motion.angle, -LanternMotion.maxAngle);
    motion.drag(-1000000, 200);
    expect(motion.angle, LanternMotion.maxAngle);
    motion.drag(double.nan, 200);
    motion.drag(10, 0);
    expect(motion.angle, LanternMotion.maxAngle);
    motion.release(100000, 200);
    expect(motion.velocity, -LanternMotion.maxVelocity);
  });

  test('fling strength saturates smoothly and yields at the outward stop', () {
    final slow = LanternMotion()..release(100, 200);
    final medium = LanternMotion()..release(400, 200);
    final fast = LanternMotion()..release(800, 200);
    expect(slow.velocity, lessThan(0));
    expect(slow.velocity.abs(), lessThan(medium.velocity.abs()));
    expect(medium.velocity.abs(), lessThan(fast.velocity.abs()));
    expect(fast.velocity.abs(), lessThan(LanternMotion.maxVelocity));

    final edge = LanternMotion()..angle = LanternMotion.maxAngle;
    edge.release(-800, 200);
    expect(edge.velocity, 0, reason: 'An outward fling cannot pass the stop.');
    edge.release(800, 200);
    expect(
      edge.velocity.abs(),
      closeTo(fast.velocity.abs(), 1e-12),
      reason: 'An inward release stays responsive.',
    );
  });

  test('soft stop reverses gradually before the hard angle limit', () {
    final motion = LanternMotion()..angle = .3;
    motion.release(-1200, 400);
    var reversed = false, largestAngle = motion.angle;
    for (var i = 0; i < 1000; i++) {
      final before = motion.velocity;
      motion.advance(1 / 240, 0);
      largestAngle = math.max(largestAngle, motion.angle);
      if (before > 0 && motion.velocity <= 0) {
        expect(motion.velocity.abs(), lessThan(.12));
        expect(before, lessThan(.12));
        reversed = true;
        break;
      }
    }
    expect(reversed, true);
    expect(largestAngle, lessThan(LanternMotion.maxAngle));
  });

  test(
    'wind and releases stay finite and bounded over variable frame sequences',
    () {
      final motion = LanternMotion()..release(-9999, 200);
      final random = math.Random(42);
      for (var i = 0; i < 20000; i++) {
        if (i % 100 == 0) motion.nudge(random.nextBool() ? 10 : -10);
        motion.advance(random.nextDouble() / 20, random.nextDouble());
        expect(motion.angle.isFinite && motion.velocity.isFinite, true);
        expect(motion.angle.abs(), lessThanOrEqualTo(LanternMotion.maxAngle));
        expect(
          motion.velocity.abs(),
          lessThanOrEqualTo(LanternMotion.maxVelocity),
        );
      }
      final state = [
        motion.angle,
        motion.velocity,
        motion.phase,
        motion.smoothedWind,
      ];
      motion.advance(double.infinity, 1);
      motion.advance(-1, 1);
      motion.advance(1 / 60, double.nan);
      expect([
        motion.angle,
        motion.velocity,
        motion.phase,
        motion.smoothedWind,
      ], state);
    },
  );

  test(
    'held motion keeps its exact pose while air and flame clocks continue',
    () {
      final motion = LanternMotion()
        ..drag(50, 200)
        ..release(80, 200);
      final angle = motion.angle, velocity = motion.velocity;
      final firstFlame = motion.flicker;
      for (var i = 0; i < 30; i++) {
        motion.advance(1 / 60, 1, held: true);
      }
      expect(motion.angle, angle);
      expect(motion.velocity, velocity);
      expect(motion.phase, closeTo(.5, 1e-12));
      expect(motion.smoothedWind, closeTo(1 - math.exp(-3.4 * .5), 1e-12));
      expect(motion.flicker, isNot(firstFlame));
    },
  );

  test('visual signals are continuous, bounded, and frozen without a tick', () {
    final motion = LanternMotion();
    var previousFlicker = motion.flicker, previousGlow = motion.glowPulse;
    for (var i = 0; i < 10000; i++) {
      motion.advance(1 / 120, 1);
      expect(motion.gust, inInclusiveRange(-1, 1));
      expect(motion.smoothedWind, inInclusiveRange(0, 1));
      expect(motion.flicker, inInclusiveRange(.843, 1.157));
      expect(motion.glowPulse, inInclusiveRange(.94, 1.06));
      expect(motion.flameLean, inInclusiveRange(-1, 1));
      expect((motion.flicker - previousFlicker).abs(), lessThan(.04));
      expect((motion.glowPulse - previousGlow).abs(), lessThan(.003));
      previousFlicker = motion.flicker;
      previousGlow = motion.glowPulse;
    }
    // This crosses the old phase wrap; the new clock must remain monotonic.
    expect(motion.phase, greaterThan(80));
    final frozen = [
      motion.phase,
      motion.gust,
      motion.flicker,
      motion.glowPulse,
      motion.flameLean,
    ];
    expect([
      motion.phase,
      motion.gust,
      motion.flicker,
      motion.glowPulse,
      motion.flameLean,
    ], frozen);
  });

  test('motion is consistent across 30, 60 and 120Hz display frames', () {
    LanternMotion simulate(int fps) {
      final motion = LanternMotion()..release(-240, 200);
      for (var i = 0; i < fps * 4; i++) {
        motion.advance(1 / fps, .65);
      }
      return motion;
    }

    final reference = simulate(120);
    for (final fps in [30, 60]) {
      final result = simulate(fps);
      expect(result.phase, closeTo(reference.phase, 1e-10));
      expect(result.angle, closeTo(reference.angle, .0002));
      expect(result.velocity, closeTo(reference.velocity, .0002));
      expect(result.smoothedWind, closeTo(reference.smoothedWind, 1e-10));
      expect(result.flicker, closeTo(reference.flicker, 1e-9));
    }
  });

  test('flame inertia opposes body travel in either direction', () {
    final left = LanternMotion()..release(-200, 200);
    final right = LanternMotion()..release(200, 200);
    expect(left.velocity, greaterThan(0));
    expect(left.flameLean, greaterThan(0));
    expect(right.flameLean, lessThan(0));
    expect(left.flameLean, closeTo(-right.flameLean, 1e-12));
  });

  test(
    'calm settles, suspension catch-up is capped and reset clears the air',
    () {
      final motion = LanternMotion()..nudge(2);
      for (var i = 0; i < 120; i++) {
        motion.advance(1 / 60, .5);
      }
      expect(motion.smoothedWind, greaterThan(0));
      for (var i = 0; i < 3600; i++) {
        motion.advance(1 / 60, 0);
      }
      expect(motion.isMoving, false);
      expect(motion.angle, 0);
      expect(motion.smoothedWind, 0);
      motion.reset();
      motion.advance(3600, 1);
      expect(motion.phase, closeTo(1 / 15, 1e-10));
      motion.reset();
      expect(
        [motion.angle, motion.velocity, motion.phase, motion.smoothedWind],
        [0, 0, 0, 0],
      );
    },
  );
}
