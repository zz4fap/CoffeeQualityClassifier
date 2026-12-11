import 'dart:async';
import 'dart:math' as math;

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;
import 'package:tflite_flutter/tflite_flutter.dart';

import 'color_calibration.dart';
import 'image_pipeline.dart';

/// Tensor contract established from the supplied model FlatBuffer:
/// NCHW float32 [1,3,256,256] -> softmax float32 [1,5].
/// Class order was supplied by the author, not by the numeric-only metadata.
class FrameInference {
  const FrameInference({
    required this.baseline,
    this.enhanced,
    this.calibrated,
    this.calibratedInferenceMs,
    required this.quality,
    required this.baselineInferenceMs,
    this.enhancedInferenceMs,
    required this.imageBytes,
    img.Image? baselineInput,
  }) : _baselineInput = baselineInput;

  final List<double> baseline;
  final List<double>? enhanced;
  final List<double>? calibrated;
  final int? calibratedInferenceMs;
  final img.Image? _baselineInput;
  final FrameQuality quality;
  final int baselineInferenceMs;
  final int? enhancedInferenceMs;
  final int imageBytes;

  List<double>? probabilities(ProcessingProfile profile) => switch (profile) {
    ProcessingProfile.baseline => baseline,
    ProcessingProfile.enhanced => enhanced,
    ProcessingProfile.calibrated => calibrated,
  };

  Map<String, Object?> toJson() => <String, Object?>{
    'baseline': baseline,
    'enhanced': enhanced,
    if (calibrated != null) 'calibrated': calibrated,
    if (calibratedInferenceMs != null)
      'calibrated_inference_ms': calibratedInferenceMs,
    'baseline_inference_ms': baselineInferenceMs,
    'enhanced_inference_ms': enhancedInferenceMs,
    'jpeg_size_bytes': imageBytes,
    'quality': quality.toJson(),
  };
}

enum FusionMethod {
  uniform,
  highestConfidence,
  entropyWeighted,
  majorityVote,
  qualityWeighted,
}

class FusionDecision {
  const FusionDecision(this.classIndex, this.probability, this.method);
  final int classIndex;
  final double probability;
  final FusionMethod method;
  String get label => ClassifierService.expectedClassNames[classIndex];
  Map<String, Object> toJson() => <String, Object>{
    'class_index': classIndex,
    'label': label,
    'score': probability,
    'method': method.name,
    'is_calibrated': false,
  };
}

class ClassifierService {
  Interpreter? _interpreter;
  Future<void> _predictionDone = Future<void>.value();
  List<int> _inputShape = const [];
  int _height = 0;
  int _width = 0;
  bool _nchw = true;
  List<String> _labels = const [];

  static const List<String> expectedClassNames = <String>[
    'Duro',
    'Mole',
    'RioZona',
    'Riado',
    'Rio',
  ];
  static const String modelSha256 =
      '734375ec6655d4e2cf702381c42b8908838fa5012cda6848e7c9b362d7962d6b';

  bool get isLoaded => _interpreter != null;
  bool get isClassMappingVerified =>
      _labels.length == 5 &&
      List<bool>.generate(
        5,
        (i) => _labels[i] == expectedClassNames[i],
      ).every((correct) => correct);

  Future<void> loadModel() async {
    final previous = _interpreter;
    _interpreter = null;
    await _predictionDone;
    previous?.close();
    final interpreter = await Interpreter.fromAsset('assets/model.tflite');
    try {
      final input = interpreter.getInputTensor(0);
      final output = interpreter.getOutputTensor(0);
      final shape = List<int>.from(input.shape);
      final outShape = output.shape;
      if (input.type != TensorType.float32 ||
          output.type != TensorType.float32 ||
          shape.length != 4 ||
          shape[0] != 1 ||
          outShape.length != 2 ||
          outShape[0] != 1 ||
          outShape[1] != 5) {
        throw StateError('Unexpected tensor contract: $shape -> $outShape');
      }
      if (shape[1] == 3 && shape[3] != 3) {
        _nchw = true;
        _height = shape[2];
        _width = shape[3];
      } else if (shape[3] == 3 && shape[1] != 3) {
        _nchw = false;
        _height = shape[1];
        _width = shape[2];
      } else {
        throw StateError('Ambiguous channel layout $shape');
      }
      if (shape.join(',') != '1,3,256,256') {
        throw StateError(
          'This build must use original NCHW model [1,3,256,256]',
        );
      }
      final text = await rootBundle.loadString('assets/labels.txt');
      _labels = text
          .split('\n')
          .map((s) => s.trim())
          .where((s) => s.isNotEmpty)
          .toList();
      if (!isClassMappingVerified) {
        throw StateError('Unexpected class order: $_labels');
      }
      _inputShape = shape;
      _interpreter = interpreter;
      debugPrint('CoffeeClass v2 model loaded: $shape -> $outShape');
    } catch (_) {
      interpreter.close();
      rethrow;
    }
  }

  Future<(List<double>, int)> _predict(
    img.Image prepared, {
    FrameQuality? quality,
    double strength = 0,
    ChartCorrection? chart,
  }) {
    final interpreter = _interpreter;
    if (interpreter == null) throw StateError('Model not loaded');
    final request = (
      interpreter.address,
      _inputShape,
      _nchw,
      prepared,
      quality,
      strength,
      chart,
    );
    // A lifecycle cancellation can outlive its UI request. The native
    // interpreter must only be used by one inference at a time.
    final prediction = _predictionDone.then(
      (_) => compute(_runPrediction, request, debugLabel: 'coffee-tflite'),
    );
    _predictionDone = prediction.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return prediction;
  }

  static (List<double>, int) _runPrediction(
    (int, List<int>, bool, img.Image, FrameQuality?, double, ChartCorrection?)
    request,
  ) {
    final (address, shape, nchw, prepared, quality, strength, chart) = request;
    final pixels = chart != null
        ? chart.apply(prepared)
        : quality == null
        ? prepared
        : ImagePipeline.normalizeConservative(
            prepared,
            quality,
            strength: strength,
          );
    final stopwatch = Stopwatch()..start();
    final interpreter = Interpreter.fromAddress(address, allocated: true);
    final tensor = ImagePipeline.encodeFloat32(
      pixels,
      nchw: nchw,
    ).reshape(shape);
    final output = <List<double>>[List<double>.filled(5, 0)];
    interpreter.run(tensor, output);
    final values = List<double>.from(output.single);
    final sum = values.fold<double>(0.0, (a, b) => a + b);
    if (values.any((v) => !v.isFinite || v < -1e-5 || v > 1 + 1e-5) ||
        !sum.isFinite ||
        (sum - 1.0).abs() > 0.02) {
      throw StateError('Invalid SOFTMAX output: $values');
    }
    return (List<double>.unmodifiable(values), stopwatch.elapsedMilliseconds);
  }

  /// Both profiles use the same oriented and resized photograph.
  Future<FrameInference> analyzeImage(
    XFile file, {
    required bool runEnhanced,
    double? calibrationStrength,
    ChartCorrection? chart,
  }) async {
    if (!isLoaded) throw StateError('Model not loaded');
    final bytes = await file.readAsBytes();
    final (baseline, quality) = await compute(_prepareImage, (
      bytes,
      _width,
      _height,
    ), debugLabel: 'coffee-jpeg');
    final prediction = await _predict(baseline);
    final frame = FrameInference(
      baseline: prediction.$1,
      quality: quality,
      baselineInferenceMs: prediction.$2,
      imageBytes: bytes.length,
      baselineInput: baseline,
    );
    if (calibrationStrength == null && chart == null) {
      return runEnhanced ? await addEnhanced(frame) : frame;
    }
    final calibrated = chart != null
        ? await predictChart(frame, chart)
        : await predictStrength(frame, calibrationStrength!);
    final adjusted = FrameInference(
      baseline: frame.baseline,
      calibrated: calibrated.$1,
      calibratedInferenceMs: calibrated.$2,
      quality: frame.quality,
      baselineInferenceMs: frame.baselineInferenceMs,
      imageBytes: frame.imageBytes,
      baselineInput: baseline,
    );
    return runEnhanced ? await addEnhanced(adjusted) : adjusted;
  }

  static (img.Image, FrameQuality) _prepareImage(
    (Uint8List, int, int) request,
  ) {
    final (bytes, width, height) = request;
    final decoded = img.decodeImage(bytes);
    if (decoded == null) throw StateError('Image decoding failed');
    final oriented = img.bakeOrientation(decoded);
    final quality = ImagePipeline.measureBeforeResize(oriented);
    final baseline = img.copyResize(
      oriented,
      width: width,
      height: height,
      interpolation: img.Interpolation.nearest,
    );
    return (baseline, quality);
  }

  Future<(List<double>, int)> predictStrength(
    FrameInference frame,
    double strength,
  ) async {
    if (strength == 0) return (frame.baseline, 0);
    final baseline = frame._baselineInput;
    if (baseline == null) throw StateError('Entrada Baseline indisponível');
    return _predict(baseline, quality: frame.quality, strength: strength);
  }

  Future<(List<double>, int)> predictChart(
    FrameInference frame,
    ChartCorrection chart,
  ) {
    final baseline = frame._baselineInput;
    if (baseline == null) throw StateError('Entrada Baseline indisponível');
    return _predict(baseline, chart: chart);
  }

  /// Runs Enhanced on the saved RGB input, without re-running Baseline.
  Future<FrameInference> addEnhanced(FrameInference frame) async {
    if (frame.enhanced != null) return frame;
    final enhanced = await predictStrength(
      frame,
      ImagePipeline.correctionStrength,
    );
    return FrameInference(
      baseline: frame.baseline,
      enhanced: enhanced.$1,
      calibrated: frame.calibrated,
      calibratedInferenceMs: frame.calibratedInferenceMs,
      quality: frame.quality,
      baselineInferenceMs: frame.baselineInferenceMs,
      enhancedInferenceMs: enhanced.$2,
      imageBytes: frame.imageBytes,
    );
  }

  static FusionDecision? fuse(
    List<FrameInference> frames,
    ProcessingProfile profile,
    FusionMethod strategy,
  ) {
    if (frames.isEmpty) return null;
    const classes = 5;
    final predictions = <List<double>>[];
    for (final frame in frames) {
      final scores = frame.probabilities(profile);
      if (scores == null) return null;
      if (scores.length != classes) throw StateError('Expected 5 class scores');
      predictions.add(scores);
    }
    final sums = List<double>.filled(classes, 0.0);
    final weights = List<double>.filled(frames.length, 1.0 / frames.length);
    if (strategy == FusionMethod.entropyWeighted ||
        strategy == FusionMethod.qualityWeighted) {
      final rawWeights = <double>[];
      for (var i = 0; i < frames.length; i++) {
        // The existing image-quality warnings are a heuristic.
        final qualityFactor = frames[i].quality.passesHeuristicCheck
            ? 1.0
            : 0.5;
        if (strategy == FusionMethod.qualityWeighted) {
          rawWeights.add(qualityFactor);
          continue;
        }
        const tau = 0.5;
        var entropy = 0.0;
        for (final v in predictions[i]) {
          if (v > 0) entropy -= v * math.log(v);
        }
        rawWeights.add(math.exp(-entropy / tau) * qualityFactor);
      }
      final total = rawWeights.reduce((a, b) => a + b);
      if (total > 0) {
        for (var i = 0; i < weights.length; i++) {
          weights[i] = rawWeights[i] / total;
        }
      }
    }
    if (strategy == FusionMethod.highestConfidence) {
      var bestIdx = 0;
      var bestScore = -1.0;
      for (final p in predictions) {
        for (var i = 0; i < classes; i++) {
          if (p[i] > bestScore) {
            bestScore = p[i];
            bestIdx = i;
          }
        }
      }
      return FusionDecision(bestIdx, bestScore, strategy);
    }
    for (var f = 0; f < frames.length; f++) {
      final p = predictions[f];
      for (var i = 0; i < classes; i++) {
        sums[i] += weights[f] * p[i];
      }
    }
    var best = _topClass(sums);
    if (strategy == FusionMethod.majorityVote) {
      final votes = List<int>.filled(classes, 0);
      for (final scores in predictions) {
        votes[_topClass(scores)]++;
      }
      final winner = _topClass(votes);
      if (votes[winner] * 2 > predictions.length) {
        best = winner;
      }
      // With no strict majority, use the full probability mean. The displayed
      // score is always the mean probability for the selected class.
    }
    return FusionDecision(best, sums[best], strategy);
  }

  static int _topClass(List<num> scores) {
    var best = 0;
    for (var i = 1; i < scores.length; i++) {
      if (scores[i] > scores[best]) best = i;
    }
    return best;
  }

  void dispose() {
    final interpreter = _interpreter;
    _interpreter = null;
    if (interpreter != null) {
      unawaited(_predictionDone.then((_) => interpreter.close()));
    }
  }
}
