import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'quality_policy.dart';

enum ProcessingProfile { baseline, enhanced, calibrated }

/// Quality statistics are computed on a fixed larger analysis image taken
/// BEFORE the 256x256 classifier resize. The source dimensions are retained.
/// Laplacian variance is resolution- and content-dependent; do not claim
/// thresholds are validated until independent images have been annotated.
class FrameQuality {
  const FrameQuality({
    required this.width,
    required this.height,
    required this.meanLuminance,
    required this.meanSaturation,
    required this.clippedFraction,
    required this.laplacianVariance,
    required this.warnings,
    this.metricWidth = 0,
    this.metricHeight = 0,
    this.darkFraction = 0,
    this.brightFraction = 0,
    this.channelClipFraction = 0,
    this.saturationClipFraction = 0,
  });

  final int width, height, metricWidth, metricHeight;
  final double meanLuminance, meanSaturation, clippedFraction;
  final double laplacianVariance, darkFraction, brightFraction;
  final double channelClipFraction, saturationClipFraction;
  final List<String> warnings;

  bool get passesHeuristicCheck => warnings.isEmpty;

  List<String> evaluate(QualityPolicy policy) {
    final issues = <String>[];
    if (meanLuminance < policy.minMeanY) issues.add('underexposed_mean');
    if (meanLuminance > policy.maxMeanY) issues.add('overexposed_mean');
    if (darkFraction > policy.maxDarkFraction) issues.add('shadow_clipping');
    if (brightFraction > policy.maxBrightFraction) {
      issues.add('highlight_clipping');
    }
    if (channelClipFraction > policy.maxChannelClipFraction) {
      issues.add('rgb_channel_clipping');
    }
    if (saturationClipFraction > policy.maxSaturationClipFraction) {
      issues.add('color_saturation_clipping');
    }
    if (laplacianVariance < policy.minLaplacianVariance) {
      issues.add('low_sharpness');
    }
    return issues;
  }

  Map<String, Object> toJson() => <String, Object>{
    'source_width': width,
    'source_height': height,
    'metric_width': metricWidth,
    'metric_height': metricHeight,
    'luminance_0_255': meanLuminance,
    'mean_saturation_0_1': meanSaturation,
    'clipped_fraction': clippedFraction,
    'dark_fraction': darkFraction,
    'bright_fraction': brightFraction,
    'rgb_channel_clipped_fraction': channelClipFraction,
    'color_saturation_clipped_fraction': saturationClipFraction,
    'laplacian_variance': laplacianVariance,
    'warnings': warnings,
    'measurement_stage': 'oriented_photo_before_classifier_resize',
  };
}

class ImagePipeline {
  static const double referenceLuminance = 125.0;
  static const double correctionStrength = 0.5;
  static const double minGain = 0.88;
  static const double maxGain = 1.12;
  static const int qualityMeasurementWidth = 768;

  static img.Image prepareBaseline(img.Image decoded, int width, int height) {
    final oriented = img.bakeOrientation(decoded);
    return img.copyResize(oriented, width: width, height: height);
  }

  /// This downsampling standardizes the sharpness diagnostic across phones,
  /// without first destroying the optical information via a 256x256 resize.
  /// Aspect ratio is preserved and native captured dimensions are reported.
  static FrameQuality measureBeforeResize(img.Image oriented) {
    final sourceWidth = oriented.width;
    final sourceHeight = oriented.height;
    final diagnostic = oriented.width > qualityMeasurementWidth
        ? img.copyResize(
            oriented,
            width: qualityMeasurementWidth,
            interpolation: img.Interpolation.average,
          )
        : oriented;
    return measure(
      diagnostic,
      originalWidth: sourceWidth,
      originalHeight: sourceHeight,
    );
  }

  static FrameQuality measure(
    img.Image image, {
    int? originalWidth,
    int? originalHeight,
  }) {
    final width = image.width;
    final height = image.height;
    final lumas = Float32List(width * height);
    double totalY = 0;
    double totalSat = 0;
    var dark = 0, bright = 0, channelsClipped = 0, colorClipped = 0;

    for (var y = 0; y < height; y++) {
      for (var x = 0; x < width; x++) {
        final p = image.getPixel(x, y);
        final r = p.r.toDouble();
        final g = p.g.toDouble();
        final b = p.b.toDouble();
        final luminosity = 0.299 * r + 0.587 * g + 0.114 * b;
        final hi = math.max(r, math.max(g, b));
        final lo = math.min(r, math.min(g, b));
        final sat = hi < 1 ? 0.0 : (hi - lo) / hi;
        totalY += luminosity;
        totalSat += sat;
        if (luminosity <= 8) dark++;
        if (luminosity >= 247) bright++;
        if (hi >= 250 || lo <= 5) channelsClipped++;
        if (hi >= 250 && sat >= 0.90) colorClipped++;
        lumas[y * width + x] = luminosity;
      }
    }
    var count = 0;
    double sum = 0, sumSquares = 0;
    for (var y = 1; y < height - 1; y += 2) {
      for (var x = 1; x < width - 1; x += 2) {
        final i = y * width + x;
        final lap =
            4 * lumas[i] -
            lumas[i - 1] -
            lumas[i + 1] -
            lumas[i - width] -
            lumas[i + width];
        sum += lap;
        sumSquares += lap * lap;
        count++;
      }
    }
    final variance = count == 0
        ? 0.0
        : math.max(
            0.0,
            sumSquares / count - math.pow(sum / count, 2).toDouble(),
          );
    final meanY = totalY / (width * height);
    final darkRate = dark / (width * height);
    final brightRate = bright / (width * height);
    final channelRate = channelsClipped / (width * height);
    final colorRate = colorClipped / (width * height);
    final warnings = <String>[];
    // Diagnostic-only, deliberately NOT described as empirical validation.
    if (meanY < 45) warnings.add('underexposed_mean');
    if (meanY > 215) warnings.add('overexposed_mean');
    if (darkRate > .20) warnings.add('shadow_clipping');
    if (brightRate > .20) warnings.add('highlight_clipping');
    if (channelRate > .20) warnings.add('rgb_channel_clipping');
    if (colorRate > .20) warnings.add('color_saturation_clipping');
    if (variance < 15) warnings.add('low_sharpness');
    return FrameQuality(
      width: originalWidth ?? width,
      height: originalHeight ?? height,
      metricWidth: width,
      metricHeight: height,
      meanLuminance: meanY,
      meanSaturation: totalSat / (width * height),
      clippedFraction: darkRate + brightRate,
      darkFraction: darkRate,
      brightFraction: brightRate,
      channelClipFraction: channelRate,
      saturationClipFraction: colorRate,
      laplacianVariance: variance,
      warnings: List<String>.unmodifiable(warnings),
    );
  }

  static img.Image normalizeConservative(
    img.Image baseline,
    FrameQuality quality, {
    double strength = correctionStrength,
  }) {
    final current = math.max(1.0, quality.meanLuminance);
    final proposed = 1 + strength * (referenceLuminance / current - 1);
    final gain = proposed.clamp(minGain, maxGain).toDouble();
    final out = img.Image(
      width: baseline.width,
      height: baseline.height,
      numChannels: 3,
    );
    for (var y = 0; y < baseline.height; y++) {
      for (var x = 0; x < baseline.width; x++) {
        final p = baseline.getPixel(x, y);
        out.setPixelRgb(
          x,
          y,
          (p.r * gain).round().clamp(0, 255).toInt(),
          (p.g * gain).round().clamp(0, 255).toInt(),
          (p.b * gain).round().clamp(0, 255).toInt(),
        );
      }
    }
    return out;
  }

  static Float32List encodeFloat32(img.Image image, {required bool nchw}) {
    final tensor = Float32List(image.height * image.width * 3);
    var pos = 0;
    if (nchw) {
      for (var c = 0; c < 3; c++) {
        for (var y = 0; y < image.height; y++) {
          for (var x = 0; x < image.width; x++) {
            final pixel = image.getPixel(x, y);
            tensor[pos++] =
                (c == 0
                    ? pixel.r
                    : c == 1
                    ? pixel.g
                    : pixel.b) /
                255.0;
          }
        }
      }
    } else {
      for (var y = 0; y < image.height; y++) {
        for (var x = 0; x < image.width; x++) {
          final p = image.getPixel(x, y);
          tensor[pos++] = p.r / 255.0;
          tensor[pos++] = p.g / 255.0;
          tensor[pos++] = p.b / 255.0;
        }
      }
    }
    return tensor;
  }
}
