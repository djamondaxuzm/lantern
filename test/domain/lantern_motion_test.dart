import 'dart:math' as math;

import 'package:cashflow/domain/lantern_motion.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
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
    expect(motion.velocity, -3);
  });
  test(
    'wind and releases remain bounded over long variable frame sequences',
    () {
      final motion = LanternMotion()..release(-9999, 200);
      final random = math.Random(42);
      for (var i = 0; i < 20000; i++) {
        if (i % 100 == 0) motion.nudge(random.nextBool() ? 10 : -10);
        motion.advance(random.nextDouble() / 20, random.nextDouble());
        expect(motion.angle.isFinite && motion.velocity.isFinite, true);
        expect(motion.angle.abs(), lessThanOrEqualTo(LanternMotion.maxAngle));
      }
      final phase = motion.phase;
      motion.advance(double.infinity, 1);
      motion.advance(-1, 1);
      expect(motion.phase, phase);
    },
  );
  test('no wind settles; suspension catch-up and reset are bounded', () {
    final motion = LanternMotion()..nudge(2);
    for (var i = 0; i < 3600; i++) {
      motion.advance(1 / 60, 0);
    }
    expect(motion.isMoving, false);
    expect(motion.angle, 0);
    motion.reset();
    motion.advance(3600, 1);
    expect(motion.phase, closeTo(1 / 15, 1e-10));
    motion.reset();
    expect([motion.angle, motion.velocity, motion.phase], [0, 0, 0]);
  });
}
