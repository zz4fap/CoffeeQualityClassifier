import 'dart:math' as math;

import 'package:image/image.dart' as img;

import 'colorchecker_reference.dart';

enum CalibrationType {
  luminance('Luminosidade', 'luminance_v1'),
  whiteBalance('Balanço de branco', 'white_balance_v1'),
  colorChecker('Cores com ColorChecker', 'colorchecker_v1');

  const CalibrationType(this.label, this.protocol);
  final String label;
  final String protocol;
}

typedef ChartPoint = ({double x, double y});
typedef Rgb = (double, double, double);

double _linearize(double channel) => channel <= .04045
    ? channel / 12.92
    : math.pow((channel + .055) / 1.055, 2.4).toDouble();

int _encode(double channel) {
  final v = channel.clamp(0.0, 1.0);
  final srgb = v <= .0031308 ? 12.92 * v : 1.055 * math.pow(v, 1 / 2.4) - .055;
  return (255 * srgb).round();
}

final _linearPixels = List.generate(256, (value) => _linearize(value / 255));

Rgb _multiply(List<double> m, Rgb input) {
  final (r, g, b) = input;
  return (
    m[0] * r + m[1] * g + m[2] * b,
    m[3] * r + m[4] * g + m[5] * b,
    m[6] * r + m[7] * g + m[8] * b,
  );
}

class ChartCorrection {
  ChartCorrection({
    required this.type,
    required this.reference,
    required String light,
    required List<double> matrix,
    required this.errorBefore,
    required this.errorAfter,
  }) : light = light.trim(),
       matrix = List.unmodifiable(matrix) {
    if (type == CalibrationType.luminance ||
        this.light.isEmpty ||
        this.light.length > 80 ||
        matrix.length != 9 ||
        matrix.any((n) => !n.isFinite || n.abs() > 3) ||
        !errorBefore.isFinite ||
        !errorAfter.isFinite ||
        errorBefore < 0 ||
        errorAfter < 0) {
      throw const FormatException('Perfil de cor inválido.');
    }
  }

  final CalibrationType type;
  final ColorCheckerReference reference;
  final String light;
  final List<double> matrix;
  final double errorBefore;
  final double errorAfter;

  factory ChartCorrection.fromJson(
    Map<String, dynamic> data,
  ) => ChartCorrection(
    type: CalibrationType.values.byName(data['type'] as String),
    reference: ColorCheckerReference.values.byName(data['reference'] as String),
    light: data['light'] as String,
    matrix: (data['matrix'] as List).map((n) => (n as num).toDouble()).toList(),
    errorBefore: (data['chart_rgb_rmse_before'] as num).toDouble(),
    errorAfter: (data['chart_rgb_rmse_after'] as num).toDouble(),
  );

  Map<String, Object> toJson() => {
    'type': type.name,
    'reference': reference.name,
    'light': light,
    'matrix': matrix,
    'chart_rgb_rmse_before': errorBefore,
    'chart_rgb_rmse_after': errorAfter,
  };

  img.Image apply(img.Image source) {
    final corrected = img.Image(
      width: source.width,
      height: source.height,
      numChannels: 3,
    );
    for (final pixel in source) {
      final (r, g, b) = _multiply(matrix, (
        _linearPixels[pixel.r.toInt()],
        _linearPixels[pixel.g.toInt()],
        _linearPixels[pixel.b.toInt()],
      ));
      corrected.setPixelRgb(
        pixel.x,
        pixel.y,
        _encode(r),
        _encode(g),
        _encode(b),
      );
    }
    return corrected;
  }
}

// Convert D50 Lab to XYZ, adapt to D65 with Bradford, then convert to linear
// sRGB. Patch values outside the JPEG gamut use the nearest channel limits.
Rgb referenceLinearRgb(Rgb lab) {
  final (l, a, b) = lab;
  final fy = (l + 16) / 116;
  double inverseLab(double t) =>
      t > 6 / 29 ? t * t * t : 3 * (6 / 29) * (6 / 29) * (t - 4 / 29);
  final xyz = _multiply(
    const [
      .9555766,
      -.0230393,
      .0631636,
      -.0282895,
      1.0099416,
      .0210077,
      .0122982,
      -.0204830,
      1.3299098,
    ],
    (
      .96422 * inverseLab(fy + a / 500),
      inverseLab(fy),
      .82521 * inverseLab(fy - b / 200),
    ),
  );
  final (r, g, blue) = _multiply(const [
    3.2404542,
    -1.5371385,
    -.4985314,
    -.9692660,
    1.8760108,
    .0415560,
    .0556434,
    -.2040259,
    1.0572252,
  ], xyz);
  return (r.clamp(0.0, 1.0), g.clamp(0.0, 1.0), blue.clamp(0.0, 1.0));
}

// Four centers in clockwise order define a projective map. The inner sample
// stays clear of patch edges, even when the chart is slightly tilted.
List<Rgb> sampleColorChecker(img.Image image, List<ChartPoint> corners) {
  if (corners.length != 4 ||
      corners.any(
        (p) =>
            !p.x.isFinite ||
            !p.y.isFinite ||
            p.x < 0 ||
            p.x > 1 ||
            p.y < 0 ||
            p.y > 1,
      )) {
    throw const FormatException(
      'Marque os quatro centros dos cantos do cartão.',
    );
  }
  for (var i = 0; i < 4; i++) {
    final a = corners[i], b = corners[(i + 1) % 4], c = corners[(i + 2) % 4];
    final cross = (b.x - a.x) * (c.y - b.y) - (b.y - a.y) * (c.x - b.x);
    if (cross <= .01) {
      throw const FormatException(
        'Confira a ordem dos cantos e aproxime o cartão da câmera.',
      );
    }
  }
  final [tl, tr, br, bl] = corners;
  final a = tr.x - br.x, b = bl.x - br.x;
  final d = tr.y - br.y, e = bl.y - br.y;
  final c = tl.x - tr.x + br.x - bl.x, f = tl.y - tr.y + br.y - bl.y;
  final g = (c * e - b * f) / (a * e - b * d);
  final h = (a * f - c * d) / (a * e - b * d);

  ChartPoint locate(double u, double v) {
    final denominator = 1 + g * u + h * v;
    if (!denominator.isFinite || denominator <= .05) {
      throw const FormatException(
        'Posicione o cartão mais de frente para a câmera.',
      );
    }
    return (
      x:
          (tl.x + ((1 + g) * tr.x - tl.x) * u + ((1 + h) * bl.x - tl.x) * v) /
          denominator,
      y:
          (tl.y + ((1 + g) * tr.y - tl.y) * u + ((1 + h) * bl.y - tl.y) * v) /
          denominator,
    );
  }

  return List.generate(24, (patch) {
    final col = patch % 6;
    final row = patch ~/ 6;
    final samples = List.generate(3, (_) => <int>[]);
    final positions = <(int, int)>{};
    for (var dy = -2; dy <= 2; dy++) {
      for (var dx = -2; dx <= 2; dx++) {
        final p = locate((col + dx * .07) / 5, (row + dy * .07) / 3);
        final x = (p.x * (image.width - 1)).round();
        final y = (p.y * (image.height - 1)).round();
        if (!image.isBoundsSafe(x, y)) {
          throw const FormatException(
            'Deixe uma margem visível ao redor do cartão.',
          );
        }
        positions.add((x, y));
        final pixel = image.getPixel(x, y);
        samples[0].add(pixel.r.toInt());
        samples[1].add(pixel.g.toInt());
        samples[2].add(pixel.b.toInt());
      }
    }
    if (positions.length < 9) {
      throw const FormatException(
        'Aproxime o cartão para aumentar os quadrados na foto.',
      );
    }
    for (final channel in samples) {
      channel.sort();
      if (channel[21] - channel[3] > 32 ||
          (patch >= 19 &&
              patch <= 22 &&
              (channel[12] < 10 || channel[12] > 245))) {
        throw const FormatException(
          'Confira as marcações e fotografe o cartão sem reflexos ou sombras.',
        );
      }
    }
    return (
      _linearPixels[samples[0][12]],
      _linearPixels[samples[1][12]],
      _linearPixels[samples[2][12]],
    );
  });
}

double _rgbError(Rgb observed, Rgb target) {
  final (r, g, b) = observed;
  final (tr, tg, tb) = target;
  return (r - tr) * (r - tr) + (g - tg) * (g - tg) + (b - tb) * (b - tb);
}

double _luminance(Rgb rgb) => .2126 * rgb.$1 + .7152 * rgb.$2 + .0722 * rgb.$3;

ChartCorrection fitColorChecker({
  required CalibrationType type,
  required ColorCheckerReference reference,
  required String light,
  required List<Rgb> measured,
}) {
  if (type == CalibrationType.luminance || measured.length != 24) {
    throw const FormatException(
      'Selecione um ColorChecker Classic de 24 quadrados.',
    );
  }
  final target = reference.lab.map(referenceLinearRgb).toList();
  // The expected neutral row must progress from white to black. These checks
  // catch flipped charts and most incorrect corner selections.
  for (var i = 18; i < 23; i++) {
    if (_luminance(measured[i]) <= _luminance(measured[i + 1]) + .008) {
      throw const FormatException(
        'Posicione a fileira de cinzas embaixo, do branco à esquerda ao preto à direita.',
      );
    }
  }
  final blue = measured[12], green = measured[13], red = measured[14];
  if (blue.$3 <= blue.$1 || green.$2 <= green.$1 || red.$1 <= red.$2) {
    throw const FormatException(
      'Confira a posição do cartão Classic e os quatro centros marcados.',
    );
  }

  final indices = type == CalibrationType.whiteBalance
      ? [19, 20, 21, 22]
      : List.generate(24, (i) => i);
  final matrix = type == CalibrationType.whiteBalance
      ? _whiteBalance(measured, indices)
      : _fitMatrix(measured, target, indices);
  // Measure neutral channel spread for white balance and RGB reference error
  // for full color. Both diagnostics are in linear sRGB on the same patches.
  double error(List<double>? transform) {
    var total = 0.0;
    for (final i in indices) {
      final input = measured[i];
      final corrected = transform == null ? input : _multiply(transform, input);
      final gray = _luminance(input);
      final expected = type == CalibrationType.whiteBalance
          ? (gray, gray, gray)
          : target[i];
      total += _rgbError(corrected, expected);
    }
    return math.sqrt(total / (indices.length * 3));
  }

  final before = error(null);
  final after = error(matrix);
  if (after > before + .005 || after > .18) {
    throw const FormatException(
      'A correção ficou instável. Confira a edição do cartão, a luz e as marcações.',
    );
  }
  return ChartCorrection(
    type: type,
    reference: reference,
    light: light,
    matrix: matrix,
    errorBefore: before,
    errorAfter: after,
  );
}

List<double> _whiteBalance(List<Rgb> measured, List<int> indices) {
  final gains = List.generate(3, (_) => <double>[]);
  for (final i in indices) {
    final rgb = measured[i];
    final gray = _luminance(rgb);
    gains[0].add(gray / rgb.$1);
    gains[1].add(gray / rgb.$2);
    gains[2].add(gray / rgb.$3);
  }
  final medians = gains.map((values) {
    values.sort();
    final middle = values.length ~/ 2;
    return (values[middle - 1] + values[middle]) / 2;
  }).toList();
  if (medians.any((gain) => !gain.isFinite || gain < .5 || gain > 2)) {
    throw const FormatException(
      'Desvio de cor muito forte. Use luz difusa e refaça a foto do cartão.',
    );
  }
  return [medians[0], 0, 0, 0, medians[1], 0, 0, 0, medians[2]];
}

List<double> _fitMatrix(
  List<Rgb> measured,
  List<Rgb> target,
  List<int> indices,
) {
  // Regularize toward the identity for stable behavior on a small chart.
  const ridge = .01;
  final system = List.generate(
    3,
    (row) => List.generate(6, (col) => row == col % 3 ? ridge : 0.0),
  );
  for (final i in indices) {
    final (r, g, b) = measured[i];
    final (tr, tg, tb) = target[i];
    final x = [r, g, b];
    final y = [r, g, b, tr, tg, tb];
    for (var row = 0; row < 3; row++) {
      for (var col = 0; col < 6; col++) {
        system[row][col] += x[row] * y[col];
      }
    }
  }
  for (var pivot = 0; pivot < 3; pivot++) {
    final axis = system[pivot];
    final scale = axis[pivot];
    for (var col = pivot; col < 6; col++) {
      axis[col] /= scale;
    }
    for (var row = 0; row < 3; row++) {
      if (row == pivot) continue;
      final amount = system[row][pivot];
      for (var col = pivot; col < 6; col++) {
        system[row][col] -= amount * axis[col];
      }
    }
  }
  return [
    for (var output = 0; output < 3; output++)
      for (var input = 0; input < 3; input++) system[input][output + 3],
  ];
}
