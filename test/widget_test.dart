import 'package:flutter_test/flutter_test.dart';
import 'package:coffe_class/services/classifier_service.dart';
import 'package:coffe_class/services/image_pipeline.dart';
import 'package:image/image.dart' as img;

const FrameQuality nominalQuality = FrameQuality(
  width: 256,
  height: 256,
  meanLuminance: 124,
  meanSaturation: .4,
  clippedFraction: 0,
  laplacianVariance: 200,
  warnings: <String>[],
);

FrameInference frame(
  List<double> baseline, {
  List<double>? enhanced,
  FrameQuality quality = nominalQuality,
}) => FrameInference(
  baseline: baseline,
  enhanced: enhanced ?? baseline,
  quality: quality,
  baselineInferenceMs: 6,
  enhancedInferenceMs: 6,
  imageBytes: 1000,
);

void main() {
  test('the five indexes match the author-supplied training map', () {
    expect(ClassifierService.expectedClassNames, <String>[
      'Duro',
      'Mole',
      'RioZona',
      'Riado',
      'Rio',
    ]);
  });

  test('full-probability fusion is not top-1-only fusion', () {
    final frames = <FrameInference>[
      frame(<double>[.90, .02, .03, .03, .02]),
      frame(<double>[.10, .80, .04, .03, .03]),
      frame(<double>[.10, .80, .04, .03, .03]),
    ];
    final uniform = ClassifierService.fuse(
      frames,
      ProcessingProfile.baseline,
      FusionMethod.uniform,
    );
    final high = ClassifierService.fuse(
      frames,
      ProcessingProfile.baseline,
      FusionMethod.highestConfidence,
    );
    expect(uniform!.classIndex, 1);
    expect(uniform.probability, closeTo(1.62 / 3, 1e-7));
    expect(high!.classIndex, 0);
    expect(high.label, 'Duro');
  });

  test(
    'majority vote gives each photo one vote and reports mean class score',
    () {
      final frames = [
        frame([.51, .49, 0, 0, 0]),
        frame([.51, .49, 0, 0, 0]),
        frame([0, 1, 0, 0, 0]),
      ];
      final result = ClassifierService.fuse(
        frames,
        ProcessingProfile.baseline,
        FusionMethod.majorityVote,
      )!;
      expect(result.label, 'Duro');
      expect(result.probability, closeTo(.34, 1e-7));
      expect(result.toJson()['method'], 'majorityVote');
      expect(
        ClassifierService.fuse(
          frames,
          ProcessingProfile.baseline,
          FusionMethod.uniform,
        )!.label,
        'Mole',
      );
    },
  );

  test('majority vote falls back to the full probability mean on a tie', () {
    final frames = [
      frame([.51, 0, 0, .49, 0]),
      frame([0, .51, 0, .49, 0]),
      frame([0, 0, .51, .49, 0]),
    ];
    final result = ClassifierService.fuse(
      frames,
      ProcessingProfile.baseline,
      FusionMethod.majorityVote,
    )!;
    expect(result.label, 'Riado');
    expect(result.probability, closeTo(.49, 1e-7));
  });

  test('quality weighting halves the weight of a warned photo', () {
    const warned = FrameQuality(
      width: 256,
      height: 256,
      meanLuminance: 10,
      meanSaturation: .4,
      clippedFraction: 0,
      laplacianVariance: 200,
      warnings: ['underexposed_mean'],
    );
    final frames = [
      frame([.20, .80, 0, 0, 0], quality: warned),
      frame([.61, .39, 0, 0, 0]),
      frame([.61, .39, 0, 0, 0]),
    ];
    expect(
      ClassifierService.fuse(
        frames,
        ProcessingProfile.baseline,
        FusionMethod.uniform,
      )!.label,
      'Mole',
    );
    final result = ClassifierService.fuse(
      frames,
      ProcessingProfile.baseline,
      FusionMethod.qualityWeighted,
    )!;
    expect(result.label, 'Duro');
    expect(result.probability, closeTo(.528, 1e-7));
    expect(result.toJson()['method'], 'qualityWeighted');
  });

  test('one set of frames can be scored under two profiles', () {
    final frames = <FrameInference>[
      frame(
        <double>[.8, .1, .04, .03, .03],
        enhanced: <double>[.1, .7, .1, .05, .05],
      ),
    ];
    expect(
      ClassifierService.fuse(
        frames,
        ProcessingProfile.baseline,
        FusionMethod.uniform,
      )!.label,
      'Duro',
    );
    expect(
      ClassifierService.fuse(
        frames,
        ProcessingProfile.enhanced,
        FusionMethod.uniform,
      )!.label,
      'Mole',
    );
  });

  test('a missing Enhanced result does not enter any paired fusion', () {
    const baselineOnly = FrameInference(
      baseline: [.80, .10, .04, .03, .03],
      quality: nominalQuality,
      baselineInferenceMs: 6,
      imageBytes: 1000,
    );
    final frames = [
      baselineOnly,
      frame([.8, .1, .04, .03, .03]),
    ];
    for (final method in FusionMethod.values) {
      expect(
        ClassifierService.fuse(
          frames,
          ProcessingProfile.baseline,
          method,
        )?.label,
        'Duro',
      );
      expect(
        ClassifierService.fuse(frames, ProcessingProfile.enhanced, method),
        isNull,
      );
    }
    expect(baselineOnly.toJson()['enhanced_inference_ms'], isNull);
  });

  test('image normalization is global and bounded', () {
    final image = img.Image(width: 24, height: 24, numChannels: 3);
    for (var y = 0; y < image.height; y++) {
      for (var x = 0; x < image.width; x++) {
        image.setPixelRgb(x, y, 60, 50, 40);
      }
    }
    final quality = ImagePipeline.measure(image);
    expect(quality.meanLuminance, inInclusiveRange(0, 255));
    final adjusted = ImagePipeline.normalizeConservative(image, quality);
    expect(adjusted.getPixel(0, 0).r, greaterThanOrEqualTo(60));
    expect(adjusted.getPixel(0, 0).r, lessThanOrEqualTo(68));
    expect(adjusted.getPixel(0, 0).b, greaterThanOrEqualTo(40));
  });

  test('NCHW Float32 tensor order is channel-first', () {
    final image = img.Image(width: 2, height: 1, numChannels: 3);
    image.setPixelRgb(0, 0, 255, 0, 64);
    image.setPixelRgb(1, 0, 128, 128, 255);
    final values = ImagePipeline.encodeFloat32(image, nchw: true);
    expect(values.length, 6);
    expect(values[0], closeTo(1.0, 1e-7));
    expect(values[1], closeTo(128 / 255, 1e-7));
    expect(values[2], closeTo(0.0, 1e-7));
    expect(values[3], closeTo(128 / 255, 1e-7));
    expect(values[4], closeTo(64 / 255, 1e-7));
    expect(values[5], closeTo(1.0, 1e-7));
  });
}
