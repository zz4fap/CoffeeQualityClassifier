import 'package:coffe_class/services/image_pipeline.dart';
import 'package:coffe_class/services/quality_policy.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

void main() {
  test('unvalidated policy NEVER enables strict quality rejection', () {
    final p = QualityPolicy.fromJson(<String, dynamic>{
      'validated': false,
      'thresholds': <String, dynamic>{'min_mean_y': 35},
      'validation': <String, dynamic>{'id': 'unverified', 'independent_sample_count': 90},
    });
    expect(p.allowsStrictRejection, false);
  });

  test('missing validation provenance cannot turn on strict rejection', () {
    final p = QualityPolicy.fromJson(<String, dynamic>{
      'validated': true,
      'validation': <String, dynamic>{'id': '', 'independent_sample_count': 300},
    });
    expect(p.allowsStrictRejection, false);
  });

  test('quality diagnostics run BEFORE the 256x256 resize', () {
    final full = img.Image(width: 1000, height: 600, numChannels: 3);
    img.fill(full, color: img.ColorRgb8(100, 100, 100));
    final quality = ImagePipeline.measureBeforeResize(full);
    expect(quality.width, 1000);
    expect(quality.height, 600);
    expect(quality.metricWidth, 768);
    expect(quality.metricHeight, greaterThan(256));
  });

  test('separate clipping and shadow statistics are available', () {
    final image = img.Image(width: 16, height: 16, numChannels: 3);
    img.fill(image, color: img.ColorRgb8(0, 0, 0));
    final q = ImagePipeline.measure(image);
    expect(q.darkFraction, closeTo(1, .001));
    expect(q.brightFraction, 0);
    expect(q.clippedFraction, closeTo(1, .001));
    expect(q.channelClipFraction, closeTo(1, .001));
  });
}
