import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:simple_voice_app/src/ui/voice_widgets.dart';

void main() {
  testWidgets('skin head draws the face and transparent hat layer', (
    tester,
  ) async {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.drawRect(
      const Rect.fromLTWH(8, 8, 8, 8),
      Paint()..color = const Color(0xffff0000),
    );
    canvas.drawRect(
      const Rect.fromLTWH(40, 8, 4, 4),
      Paint()..color = const Color(0xff0000ff),
    );
    final texture = (await tester.runAsync(
      () => recorder.endRecording().toImage(64, 64),
    ))!;
    final boundaryKey = GlobalKey();
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: RepaintBoundary(
            key: boundaryKey,
            child: PixelHead(
              uuid: 'player',
              size: 8,
              skin: '1234567890abcdef',
              textureLoader: (_) async => texture,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    final boundary =
        boundaryKey.currentContext!.findRenderObject()!
            as RenderRepaintBoundary;
    final image = (await tester.runAsync(() => boundary.toImage()))!;
    final bytes = (await tester.runAsync(
      () => image.toByteData(format: ui.ImageByteFormat.rawRgba),
    ))!;
    expect(
      [bytes.getUint8(0), bytes.getUint8(1), bytes.getUint8(2)],
      [0, 0, 255],
    );
    final bottomRight = (7 * 8 + 7) * 4;
    expect(
      [
        bytes.getUint8(bottomRight),
        bytes.getUint8(bottomRight + 1),
        bytes.getUint8(bottomRight + 2),
      ],
      [255, 0, 0],
    );
    image.dispose();
    texture.dispose();
  });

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
