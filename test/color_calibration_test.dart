import 'dart:math' as math;

import 'package:coffe_class/services/color_calibration.dart';
import 'package:coffe_class/services/colorchecker_reference.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

const target = ColorCheckerReference.classic2014OrLater;
final colors = target.lab.map(referenceLinearRgb).toList();

List<Rgb> withCast([bool mix = false]) => colors.map((rgb) {
  final (r, g, b) = rgb;
  return (
    .85 * r + (mix ? .08 * g : 0),
    .96 * g,
    .77 * b + (mix ? .09 * r : 0),
  );
}).toList();

int srgb(double v) =>
    (255 * (v <= .0031308 ? 12.92 * v : 1.055 * math.pow(v, 1 / 2.4) - .055))
        .round();

void main() {
  test('Classic references follow the 24-patch layout and edition', () {
    for (final ref in ColorCheckerReference.values) {
      expect(ref.lab, hasLength(24));
      expect(ref.lab[0].$1, lessThan(ref.lab[1].$1));
      expect(ref.lab[18].$1, greaterThan(90));
      expect(ref.lab[23].$1, lessThan(22));
    }
    expect(
      target.lab[0],
      isNot(ColorCheckerReference.classicBefore2014.lab[0]),
    );
    final neutral = referenceLinearRgb((50, 0, 0));
    expect(neutral.$1, closeTo(.1842, .001));
    expect(neutral.$1, closeTo(neutral.$2, 1e-5));
    expect(neutral.$2, closeTo(neutral.$3, 1e-5));
  });

  test('white balance reduces a neutral cast with diagonal gains', () {
    final corrected = fitColorChecker(
      type: CalibrationType.whiteBalance,
      reference: target,
      light: ' LED ',
      measured: withCast(),
    );
    expect(corrected.errorAfter, lessThan(corrected.errorBefore / 4));
    expect(corrected.light, 'LED');
    expect(corrected.matrix[1], 0);
    expect(corrected.matrix[7], 0);
    expect(corrected.matrix[8], greaterThan(corrected.matrix[4]));
    final output = ChartCorrection.fromJson(corrected.toJson());
    expect(output.toJson(), corrected.toJson());
  });

  test('full color corrects cross-channel contamination', () {
    final corrected = fitColorChecker(
      type: CalibrationType.colorChecker,
      reference: target,
      light: 'LED',
      measured: withCast(true),
    );
    expect(corrected.errorAfter, lessThan(corrected.errorBefore / 5));
    expect(corrected.matrix[1], lessThan(-.04));
    expect(corrected.matrix[6], lessThan(-.06));
    final (r, g, b) = withCast(true)[14];
    final image = img.Image(width: 1, height: 1)
      ..setPixelRgb(0, 0, srgb(r), srgb(g), srgb(b));
    final repaired = corrected.apply(image).getPixel(0, 0);
    expect(repaired.r, closeTo(srgb(colors[14].$1), 3));
    expect(repaired.b, closeTo(srgb(colors[14].$3), 3));
    expect(image.getPixel(0, 0).r, srgb(r));
  });

  test(
    'samples interior points under perspective and rejects misplaced corners',
    () {
      const width = 650;
      const height = 460;
      final picture = img.Image(width: width, height: height);
      // A projective mapping with a horizontal vanishing point.
      ChartPoint center(int col, int row) {
        final den = 1 + .04 * col;
        return (
          x: (60 + 96 * col + 8 * row) / den,
          y: (60 + 3 * col + 96 * row) / den,
        );
      }

      ChartPoint norm(ChartPoint p) =>
          (x: p.x / (width - 1), y: p.y / (height - 1));
      for (var i = 0; i < 24; i++) {
        final p = center(i % 6, i ~/ 6);
        final (r, g, b) = colors[i];
        img.fillRect(
          picture,
          x1: p.x.round() - 21,
          y1: p.y.round() - 21,
          x2: p.x.round() + 21,
          y2: p.y.round() + 21,
          color: img.ColorRgb8(srgb(r), srgb(g), srgb(b)),
        );
      }
      final corners = [
        center(0, 0),
        center(5, 0),
        center(5, 3),
        center(0, 3),
      ].map(norm).toList();
      final sampled = sampleColorChecker(picture, corners);
      for (var i = 0; i < 24; i++) {
        expect(sampled[i].$1, closeTo(colors[i].$1, .005));
        expect(sampled[i].$2, closeTo(colors[i].$2, .005));
        expect(sampled[i].$3, closeTo(colors[i].$3, .005));
      }
      expect(
        () => sampleColorChecker(picture, corners.reversed.toList()),
        throwsFormatException,
      );
      expect(
        () => fitColorChecker(
          type: CalibrationType.colorChecker,
          reference: target,
          light: 'LED',
          measured: sampled.reversed.toList(),
        ),
        throwsFormatException,
      );
    },
  );

  test(
    'rejects a clipped or unreadable chart and malformed stored profile',
    () {
      final white = img.Image(width: 600, height: 400);
      img.fill(white, color: img.ColorRgb8(255, 255, 255));
      expect(
        () => sampleColorChecker(white, [
          (x: .1, y: .1),
          (x: .9, y: .1),
          (x: .9, y: .9),
          (x: .1, y: .9),
        ]),
        throwsFormatException,
      );
      final correction = fitColorChecker(
        type: CalibrationType.colorChecker,
        reference: target,
        light: 'LED',
        measured: withCast(),
      );
      expect(
        () => ChartCorrection.fromJson({
          ...correction.toJson(),
          'matrix': [1, double.nan],
        }),
        throwsFormatException,
      );
    },
  );
}
