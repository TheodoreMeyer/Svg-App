import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:simple_voice_app/src/ui/voice_widgets.dart';

void main() {
  test('level bars are lit by loudness and never zero while speaking', () {
    expect(litBars(0, 5), 0);
    expect(litBars(0.001, 5), 1);
    expect(litBars(0.1, 5), 2);
    expect(litBars(0.5, 5), 4);
    expect(litBars(1, 5), 5);
    expect(litBars(1, 3), 3);
  });

  test('pan maps onto five direction cells', () {
    expect(
      [
        for (final p in [-1.0, -0.5, 0.0, 0.5, 1.0]) panCell(p),
      ],
      [0, 1, 2, 3, 4],
    );
    expect(panCell(-3), 0);
    expect(panCell(3), 4);
  });

  test('distance is recovered from the plugin cos-squared gain', () {
    double gainAt(double f) =>
        math.pow(math.cos(math.pi / 2 * f), 2).toDouble();
    expect(distanceFraction(1), closeTo(0, 1e-9));
    expect(distanceFraction(gainAt(0.25)), closeTo(0.25, 1e-9));
    expect(distanceFraction(gainAt(0.5)), closeTo(0.5, 1e-9));
    expect(distanceFraction(0), closeTo(1, 1e-9));
    expect(proximityCells(1), 5);
    expect(proximityCells(gainAt(0.5)), 3);
    expect(proximityCells(0), 1);
  });
}
