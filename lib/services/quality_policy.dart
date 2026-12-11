import 'dart:convert';

import 'package:flutter/services.dart';

/// Thresholds are research parameters, not proof that a camera is calibrated.
/// A validation record must be supplied before strict reject mode is enabled.
class QualityPolicy {
  const QualityPolicy({
    required this.minMeanY,
    required this.maxMeanY,
    required this.maxDarkFraction,
    required this.maxBrightFraction,
    required this.maxChannelClipFraction,
    required this.maxSaturationClipFraction,
    required this.minLaplacianVariance,
    required this.validationId,
    required this.validationCount,
    required this.validated,
    required this.calibrationSource,
    required this.validationFalseRejectRate,
    required this.validationBadDetectionRate,
  });

  final double minMeanY;
  final double maxMeanY;
  final double maxDarkFraction;
  final double maxBrightFraction;
  final double maxChannelClipFraction;
  final double maxSaturationClipFraction;
  final double minLaplacianVariance;
  final String validationId;
  final int validationCount;
  final bool validated;
  final String calibrationSource;
  final double? validationFalseRejectRate;
  final double? validationBadDetectionRate;

  bool get allowsStrictRejection =>
      validated && validationId.isNotEmpty && validationCount >= 60 &&
      validationFalseRejectRate != null && validationFalseRejectRate! <= 0.10 &&
      validationBadDetectionRate != null && validationBadDetectionRate! >= 0.40;

  static QualityPolicy fromJson(Map<String, dynamic> json) {
    final t = (json['thresholds'] as Map?)?.cast<String, dynamic>() ?? <String, dynamic>{};
    final record = (json['validation'] as Map?)?.cast<String, dynamic>() ?? <String, dynamic>{};
    final metrics = (record['independent_metrics'] as Map?)?.cast<String, dynamic>() ?? <String, dynamic>{};
    double value(String name, double fallback) =>
        (t[name] as num?)?.toDouble() ?? fallback;
    return QualityPolicy(
      minMeanY: value('min_mean_y', 45),
      maxMeanY: value('max_mean_y', 215),
      maxDarkFraction: value('max_dark_fraction', 0.20),
      maxBrightFraction: value('max_bright_fraction', 0.20),
      maxChannelClipFraction: value('max_channel_clip_fraction', 0.20),
      maxSaturationClipFraction: value('max_saturation_clip_fraction', 0.20),
      minLaplacianVariance: value('min_laplacian_variance', 15),
      validationId: record['id']?.toString() ?? '',
      validationCount: (record['independent_sample_count'] as num?)?.toInt() ?? 0,
      validated: json['validated'] == true,
      calibrationSource: json['calibration_source']?.toString() ?? 'unvalidated_default',
      validationFalseRejectRate: (metrics['false_reject_rate'] as num?)?.toDouble(),
      validationBadDetectionRate: (metrics['bad_image_detection_rate'] as num?)?.toDouble(),
    );
  }

  static Future<QualityPolicy> fromAsset() async {
    final json = jsonDecode(await rootBundle.loadString('assets/quality_policy.json'))
        as Map<String, dynamic>;
    return QualityPolicy.fromJson(json);
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'thresholds': <String, double>{
      'min_mean_y': minMeanY,
      'max_mean_y': maxMeanY,
      'max_dark_fraction': maxDarkFraction,
      'max_bright_fraction': maxBrightFraction,
      'max_channel_clip_fraction': maxChannelClipFraction,
      'max_saturation_clip_fraction': maxSaturationClipFraction,
      'min_laplacian_variance': minLaplacianVariance,
    },
    'validation': <String, Object?>{
      'id': validationId,
      'independent_sample_count': validationCount,
      'validated': allowsStrictRejection,
      'false_reject_rate': validationFalseRejectRate,
      'bad_image_detection_rate': validationBadDetectionRate,
    },
    'calibration_source': calibrationSource,
  };
}
