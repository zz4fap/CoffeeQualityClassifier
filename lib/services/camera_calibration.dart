import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'color_calibration.dart';
import 'image_pipeline.dart';

const calibrationStrengths = [
  0.0,
  .25,
  ImagePipeline.correctionStrength,
  .75,
  1.0,
];
const calibrationClasses = 5;
const minimumLotsPerClass = 5;

typedef Scores = List<double>;

String normalizeLotId(String id) =>
    id.trim().replaceAll(RegExp(r'\s+'), ' ').toLowerCase();

List<Scores> averageCalibrationScores(List<List<Scores>> frames) {
  if (frames.length != 3) throw ArgumentError('Expected three frames');
  return List.generate(
    frames.first.length,
    (candidate) => List.generate(
      calibrationClasses,
      (label) =>
          frames.fold<double>(
            0,
            (sum, frame) => sum + frame[candidate][label],
          ) /
          3,
    ),
  );
}

class CalibrationLot {
  CalibrationLot(this.id, this.label, List<Scores> predictions)
    : scores = List.unmodifiable(predictions.map(List<double>.unmodifiable)) {
    if (id.isEmpty ||
        id != normalizeLotId(id) ||
        label < 0 ||
        label >= calibrationClasses ||
        scores.isEmpty ||
        scores.any(
          (row) =>
              row.length != calibrationClasses ||
              row.any((p) => !p.isFinite || p < 0 || p > 1) ||
              (row.reduce((a, b) => a + b) - 1).abs() > .02,
        )) {
      throw const FormatException('Dados inválidos do lote');
    }
  }

  factory CalibrationLot.fromJson(Map<String, dynamic> json) => CalibrationLot(
    json['id'] as String,
    json['label'] as int,
    (json['scores'] as List)
        .map((row) => (row as List).map((p) => (p as num).toDouble()).toList())
        .toList(),
  );

  final String id;
  final int label;
  final List<Scores> scores;

  Map<String, Object> toJson() => {'id': id, 'label': label, 'scores': scores};
}

class CalibrationMetrics {
  CalibrationMetrics(List<CalibrationLot> lots, int candidate)
    : confusion = List.generate(
        calibrationClasses,
        (_) => List.filled(calibrationClasses, 0),
      ) {
    for (final lot in lots) {
      final prediction = _top(lot.scores[candidate]);
      confusion[lot.label][prediction]++;
    }
  }

  final List<List<int>> confusion;
  List<int> get _support =>
      confusion.map((row) => row.reduce((a, b) => a + b)).toList();
  List<double> get recall =>
      List.generate(calibrationClasses, (i) => confusion[i][i] / _support[i]);
  double get accuracy =>
      List.generate(
        calibrationClasses,
        (i) => confusion[i][i],
      ).reduce((a, b) => a + b) /
      _support.reduce((a, b) => a + b);
  double get macroF1 =>
      List.generate(calibrationClasses, (i) {
        final predicted = confusion.fold<int>(0, (sum, row) => sum + row[i]);
        return 2 * confusion[i][i] / (_support[i] + predicted);
      }).reduce((a, b) => a + b) /
      calibrationClasses;

  Map<String, Object> toJson() => {
    'macro_f1': macroF1,
    'accuracy': accuracy,
    'recall': recall,
    'confusion': confusion,
  };
}

int _top(Scores scores) {
  var best = 0;
  for (var i = 1; i < scores.length; i++) {
    if (scores[i] > scores[best]) best = i;
  }
  return best;
}

// One-sided exact paired McNemar p-value. Sum binomial terms in log space
// so large validation sets do not overflow or underflow near the center.
double _pairedPValue(List<CalibrationLot> lots, int reference) {
  var wins = 0;
  var losses = 0;
  for (final lot in lots) {
    final better = _top(lot.scores[2]) == lot.label;
    final original = _top(lot.scores[reference]) == lot.label;
    if (better && !original) wins++;
    if (!better && original) losses++;
  }
  final total = wins + losses;
  var logTerm = -total * math.ln2;
  var sum = math.exp(logTerm);
  for (var i = 1; i <= losses; i++) {
    logTerm += math.log(total - i + 1) - math.log(i);
    sum += math.exp(logTerm);
  }
  return math.min(1, sum);
}

class CalibrationReport {
  CalibrationReport(List<CalibrationLot> lots)
    : baseline = CalibrationMetrics(lots, 0),
      enhanced = CalibrationMetrics(lots, 1),
      calibrated = CalibrationMetrics(lots, 2),
      baselineP = _pairedPValue(lots, 0),
      enhancedP = _pairedPValue(lots, 1);

  final CalibrationMetrics baseline;
  final CalibrationMetrics enhanced;
  final CalibrationMetrics calibrated;
  final double baselineP;
  final double enhancedP;

  bool get approved =>
      baselineP <= .025 &&
      enhancedP <= .025 &&
      [baseline, enhanced].every(
        (reference) =>
            calibrated.macroF1 > reference.macroF1 &&
            calibrated.accuracy >= reference.accuracy &&
            List.generate(
              calibrationClasses,
              (i) => i,
            ).every((i) => calibrated.recall[i] >= reference.recall[i]),
      );

  Map<String, Object> toJson() => {
    'baseline': baseline.toJson(),
    'enhanced': enhanced.toJson(),
    'calibrated': calibrated.toJson(),
    'baseline_p_value': baselineP,
    'enhanced_p_value': enhancedP,
    'approved': approved,
  };
}

class CameraCalibration {
  CameraCalibration({
    List<CalibrationLot> fit = const [],
    List<CalibrationLot> validation = const [],
    this.type = CalibrationType.luminance,
    this.chart,
    this.candidate,
    this.finishedAt,
  }) : fit = List.unmodifiable(fit),
       validation = List.unmodifiable(validation) {
    final ids = {
      ...fit.map((lot) => lot.id),
      ...validation.map((lot) => lot.id),
    };
    final invalidAdjustment = type == CalibrationType.luminance
        ? chart != null ||
              fit.any(
                (lot) => lot.scores.length != calibrationStrengths.length,
              ) ||
              (candidate != null &&
                  (!canFreeze ||
                      candidate! < 0 ||
                      candidate! >= calibrationStrengths.length))
        : fit.isNotEmpty ||
              candidate != null ||
              (chart != null && chart!.type != type);
    if (ids.length != fit.length + validation.length ||
        invalidAdjustment ||
        validation.any((lot) => lot.scores.length != 3) ||
        (!hasAdjustment && validation.isNotEmpty) ||
        (finishedAt != null && !canFinish)) {
      throw const FormatException('Protocolo de calibração inválido');
    }
  }

  factory CameraCalibration.fromJson(Map<String, dynamic> json) =>
      CameraCalibration(
        type: CalibrationType.values.byName(
          (json['type'] as String?) ?? CalibrationType.luminance.name,
        ),
        chart: json['chart'] == null
            ? null
            : ChartCorrection.fromJson(json['chart'] as Map<String, dynamic>),
        fit: _readLots(json['fit'] as List),
        validation: _readLots(json['validation'] as List),
        candidate: json['candidate'] as int?,
        finishedAt: json['finished_at'] as String?,
      );

  static List<CalibrationLot> _readLots(List raw) => raw
      .map((item) => CalibrationLot.fromJson(item as Map<String, dynamic>))
      .toList();

  final CalibrationType type;
  final ChartCorrection? chart;
  final List<CalibrationLot> fit;
  final List<CalibrationLot> validation;
  final int? candidate;
  final String? finishedAt;

  List<int> counts(List<CalibrationLot> lots) {
    final counts = List.filled(calibrationClasses, 0);
    for (final lot in lots) {
      counts[lot.label]++;
    }
    return counts;
  }

  bool get isFitting => type == CalibrationType.luminance && candidate == null;
  bool get hasAdjustment => candidate != null || chart != null;
  bool get canRegister => finishedAt == null && (isFitting || hasAdjustment);
  bool get canFreeze =>
      type == CalibrationType.luminance &&
      counts(fit).every((n) => n >= minimumLotsPerClass);
  bool get canFinish =>
      hasAdjustment &&
      counts(validation).every((n) => n >= minimumLotsPerClass);
  bool contains(String id) =>
      [...fit, ...validation].any((lot) => lot.id == id);
  CalibrationReport? get report =>
      finishedAt == null ? null : CalibrationReport(validation);

  CameraCalibration add(CalibrationLot lot) {
    if (!canRegister || contains(lot.id)) {
      throw StateError('Este lote já foi usado ou a calibração foi concluída');
    }
    return CameraCalibration(
      type: type,
      chart: chart,
      fit: isFitting ? [...fit, lot] : fit,
      validation: isFitting ? validation : [...validation, lot],
      candidate: candidate,
    );
  }

  double balancedLoss(int index) {
    final totals = List.filled(calibrationClasses, 0.0);
    for (final lot in fit) {
      totals[lot.label] -= math.log(
        math.max(1e-9, lot.scores[index][lot.label]),
      );
    }
    final support = counts(fit);
    return List.generate(
          calibrationClasses,
          (i) => totals[i] / support[i],
        ).reduce((a, b) => a + b) /
        calibrationClasses;
  }

  CameraCalibration freeze() {
    if (candidate != null || !canFreeze) {
      throw StateError('Ajuste indisponível');
    }
    // Prefer the existing Enhanced in a tie, then the nearest strengths.
    const order = [2, 1, 3, 0, 4];
    var winner = order.first;
    var loss = balancedLoss(winner);
    for (final index in order.skip(1)) {
      final current = balancedLoss(index);
      if (current < loss - 1e-9) {
        winner = index;
        loss = current;
      }
    }
    return CameraCalibration(fit: fit, candidate: winner);
  }

  CameraCalibration finish() {
    if (!canFinish || finishedAt != null) {
      throw StateError('Validação indisponível');
    }
    return CameraCalibration(
      type: type,
      chart: chart,
      fit: fit,
      validation: validation,
      candidate: candidate,
      finishedAt: DateTime.now().toUtc().toIso8601String(),
    );
  }

  Map<String, Object?> toJson() => {
    if (type != CalibrationType.luminance) 'type': type.name,
    if (chart != null) 'chart': chart!.toJson(),
    'fit': fit.map((lot) => lot.toJson()).toList(),
    'validation': validation.map((lot) => lot.toJson()).toList(),
    'candidate': candidate,
    'finished_at': finishedAt,
  };
}

class CalibrationProfile {
  const CalibrationProfile(
    this.cameraId,
    this.model,
    this.strength,
    this.validatedAt,
    this.report, {
    this.chart,
  });

  final String cameraId;
  final String model;
  final double? strength;
  final ChartCorrection? chart;
  CalibrationType get type => chart?.type ?? CalibrationType.luminance;
  final String validatedAt;
  final CalibrationReport report;

  Map<String, Object> toJson() => {
    'id': '$cameraId:$model:${type.protocol}:$validatedAt',
    'camera_id': cameraId,
    'model_sha256': model,
    'protocol': type.protocol,
    'type': type.name,
    if (strength != null) 'strength': strength!,
    if (chart != null) 'chart': chart!.toJson(),
    'validated_at_utc': validatedAt,
    'validation': report.toJson(),
  };
}

class CalibrationStore {
  CalibrationStore._(this.file, this.model, this._records);

  static const filename = 'coffee_camera_calibration.json';
  final File file;
  final String model;
  Map<String, dynamic> _records;

  static Future<CalibrationStore> open(
    Directory directory,
    String model,
  ) async {
    final file = File('${directory.path}/$filename');
    final records = await file.exists()
        ? jsonDecode(await file.readAsString()) as Map<String, dynamic>
        : <String, dynamic>{};
    return CalibrationStore._(file, model, records);
  }

  String _key(String cameraId, CalibrationType type) =>
      '${type.protocol}:$model:$cameraId';

  CameraCalibration session(
    String cameraId, [
    CalibrationType type = CalibrationType.luminance,
  ]) {
    final record = _records[_key(cameraId, type)];
    if (record == null) return CameraCalibration(type: type);
    final session = CameraCalibration.fromJson(record as Map<String, dynamic>);
    if (session.type != type) {
      throw const FormatException('Tipo de calibração incompatível.');
    }
    return session;
  }

  CalibrationProfile? profile(
    String cameraId, [
    CalibrationType type = CalibrationType.luminance,
  ]) {
    final current = session(cameraId, type);
    final report = current.report;
    if (report == null || !report.approved) return null;
    return CalibrationProfile(
      cameraId,
      model,
      current.candidate == null
          ? null
          : calibrationStrengths[current.candidate!],
      current.finishedAt!,
      report,
      chart: current.chart,
    );
  }

  Future<void> save(
    String cameraId,
    CameraCalibration? session, {
    CalibrationType type = CalibrationType.luminance,
  }) async {
    if (session != null && session.type != type) {
      throw ArgumentError('Tipo de calibração incompatível.');
    }
    final updated = {..._records};
    final key = _key(cameraId, type);
    if (session == null) {
      updated.remove(key);
    } else {
      updated[key] = session.toJson();
    }
    final temp = File('${file.path}.tmp');
    await temp.writeAsString(jsonEncode(updated), flush: true);
    await temp.rename(file.path);
    _records = updated;
  }
}
